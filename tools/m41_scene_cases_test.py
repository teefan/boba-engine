#!/usr/bin/env python3
"""M4.1 scene composition behavior cases and regressions (fresh workspaces)."""

import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
BOBA = ROOT / "build" / "boba"


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def toolchain_env():
    values = {}
    for line in (ROOT / "toolchain.env").read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip('"')
    env = os.environ.copy()
    env["MT_LANG_VERSION"] = values["MT_LANG_VERSION"]
    env["MT_LANG_COMMIT"] = values["MT_LANG_COMMIT"]
    env["MT_LANG_TARGET"] = values["MT_LANG_TARGET"]
    env["MTC_BIN"] = os.environ.get(
        "MTC_BIN", str(pathlib.Path.home() / ".local/opt/mtc/0.41.0/bin/mtc")
    )
    return env


ENV = toolchain_env()


def code_of(data):
    diags = data.get("diagnostics") or []
    return diags[0].get("code") if diags else None


def msg_of(data):
    diags = data.get("diagnostics") or []
    return diags[0].get("message") if diags else ""


def raw_request(project, payload, extra_env=None):
    run_env = ENV.copy()
    if extra_env:
        run_env.update(extra_env)
    return subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=run_env,
    )


def request(project, op, args=None, extra_env=None, **extra):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    proc = raw_request(project, payload, extra_env)
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"non-JSON output for {op}: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def fresh_project(prefix, install_composition=True):
    (ROOT / "tmp").mkdir(exist_ok=True)
    workspace = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(
        ROOT / "packages/runtime",
        workspace / "packages/runtime",
        ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
    )
    project = workspace / "examples/lantern"
    shutil.copytree(
        ROOT / "examples/lantern",
        project,
        ignore=shutil.ignore_patterns(".boba", "*.tmp.*"),
    )
    if install_composition:
        for fixture in sorted((project / "composition").glob("*.scene.json")):
            shutil.copy2(fixture, project / "content" / "scenes" / fixture.name)
        config_path = project / "boba.project.json"
        config = json.loads(config_path.read_text())
        config["playable_scenes"] = ["scene.lantern", "scene.arena"]
        config_path.write_text(json.dumps(config, indent=2, sort_keys=True) + "\n")
    return workspace, project


def write_scene(project, rel_name, obj):
    path = project / "content" / "scenes" / rel_name
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(obj, str):
        path.write_text(obj)
    else:
        path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
    return path


def draft_begin(project, revision="r1"):
    rc, begin = request(project, "draft.begin", expected_revision=revision)
    require(rc == 0 and begin.get("ok"), f"draft.begin failed: {begin}")
    return begin["result"]["transaction"]


def prop_inspect(project, path, node, component, field, **extra):
    args = {
        "scene": "scene.arena",
        "path": path,
        "node": node,
        "component": component,
        "field": field,
    }
    return request(project, "property.inspect", args, **extra)


def prop_set(
    project,
    draft,
    revision,
    version,
    scene,
    path,
    node,
    component,
    field,
    value,
    **extra,
):
    return request(
        project,
        "property.set",
        {
            "scene": scene,
            "path": path,
            "node": node,
            "component": component,
            "field": field,
            "value": value,
        },
        transaction=draft,
        expected_revision=revision,
        expected_draft_version=version,
        **extra,
    )


def scene_field_value(inspect_result, path, node, component, field):
    for n in inspect_result["result"]["resolved"]["nodes"]:
        addr = n["address"]
        if addr["path"] == path and addr["node"] == node:
            for c in n.get("components", []):
                if c["id"] == component:
                    return c["fields"].get(field)
    return None


def sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def case_revert_and_masking():
    ws, project = fresh_project("m41-revert-")
    try:
        draft = draft_begin(project)
        rc, reverted = request(
            project,
            "scene.override.revert",
            {
                "scene": "scene.arena",
                "path": ["east", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(rc == 0 and reverted.get("ok"), f"revert failed: {reverted}")
        require(
            reverted["result"]["before"] == 45 and reverted["result"]["after"] == 35,
            "revert effective values mismatch",
        )
        rc, doc = request(
            project, "scene.inspect", {"scene": "scene.arena"}, transaction=draft
        )
        require(
            rc == 0 and doc["result"]["document"]["overrides"] == [],
            "revert fabricated or kept local override",
        )
        rc, prov = prop_inspect(
            project,
            ["east", "guard"],
            "body",
            "vitals",
            "hp.current",
            transaction=draft,
        )
        require(
            rc == 0 and prov["result"]["value"] == 35, "reverted east not inherited 35"
        )
        owners = [layer["owner"] for layer in prov["result"]["provenance"]]
        require(
            owners == ["scene.target", "scene.veteran"],
            f"reverted provenance owners mismatch: {owners}",
        )
        require(
            all(
                layer["kind"] != "authored" or layer["owner"] == "scene.target"
                for layer in prov["result"]["provenance"]
            ),
            "revert fabricated local authored value",
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r2",
            f"revert commit failed: {commit}",
        )
        draft = draft_begin(project, "r2")
        rc, set_resp = prop_set(
            project,
            draft,
            "r2",
            0,
            "scene.veteran",
            [],
            "body",
            "vitals",
            "hp.current",
            40,
        )
        require(rc == 0 and set_resp.get("ok"), f"veteran set failed: {set_resp}")
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r2",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r3",
            "veteran commit failed",
        )
        rc, east_after = prop_inspect(
            project, ["east", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and east_after["result"]["value"] == 40,
            "veteran change did not propagate to reverted east",
        )
        print(
            "ok   - revert east reveals inherited 35 and later veteran change propagates"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    ws, project = fresh_project("m41-mask-")
    try:
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.veteran",
            [],
            "body",
            "vitals",
            "hp.current",
            40,
        )
        require(rc == 0 and set_resp.get("ok"), f"mask edit failed: {set_resp}")
        rc, w = prop_inspect(
            project,
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            transaction=draft,
        )
        require(rc == 0 and w["result"]["value"] == 40, "west did not become 40")
        rc, e = prop_inspect(
            project,
            ["east", "guard"],
            "body",
            "vitals",
            "hp.current",
            transaction=draft,
        )
        require(rc == 0 and e["result"]["value"] == 45, "masked east changed")
        rc, w_committed = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and w_committed["result"]["value"] == 35,
            "committed west changed without commit",
        )
        rc, impact = request(
            project,
            "scene.impact",
            {
                "scene": "scene.veteran",
                "path": [],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
            transaction=draft,
        )
        require(rc == 0 and impact.get("ok"), f"draft impact failed: {impact}")
        changed_paths = [x["path"] for x in impact["result"]["changed"]]
        masked_paths = [x["path"] for x in impact["result"]["masked"]]
        require(
            ["west", "guard"] in changed_paths, f"impact missing changed west: {impact}"
        )
        require(
            ["east", "guard"] in masked_paths, f"impact missing masked east: {impact}"
        )
        require(
            impact["result"]["changed"][0]["before"] == 35
            and impact["result"]["changed"][0]["after"] == 40,
            "impact before/after mismatch",
        )
        require(
            impact["result"]["masked"][0]["before"] == 45
            and impact["result"]["masked"][0]["after"] == 45,
            "masked effective value changed",
        )
        require(
            impact["result"]["masked"][0]["masked_by"]["owner"] == "scene.arena",
            "masked_by owner mismatch",
        )
        require(
            "scene.arena" in impact["result"]["dependents"], "dependents missing arena"
        )
        rc, preview = request(
            project,
            "scene.impact",
            {
                "scene": "scene.veteran",
                "path": [],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
                "value": 40,
            },
        )
        require(rc == 0 and preview.get("ok"), f"value impact failed: {preview}")
        require(
            [x["path"] for x in preview["result"]["changed"]] == [["west", "guard"]],
            "value impact changed mismatch",
        )
        require(
            [x["path"] for x in preview["result"]["masked"]] == [["east", "guard"]],
            "value impact masked mismatch",
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0 and len(diff["result"]["source_changes"]) == 1,
            "masking diff source change mismatch",
        )
        print(
            "ok   - masking change veteran 35 -> 40 changes west, masks east, preview identifies east branch"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_explicit_equal_and_idempotency():
    ws, project = fresh_project("m41-equal-")
    try:
        draft = draft_begin(project)
        rc, wrong_owner = request(
            project,
            "scene.override.revert",
            {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(
            rc == 1 and code_of(wrong_owner) == "BOBA_NOT_OWNER",
            f"revert accepted assignment in another owner: {wrong_owner}",
        )
        rc, set_resp = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            35,
        )
        require(
            rc == 0 and set_resp.get("ok"), f"explicit equal set failed: {set_resp}"
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0 and diff["result"]["change_count"] == 1,
            "explicit equal diff count mismatch",
        )
        require(
            diff["result"]["source_changes"][0]["after"] == 35
            and diff["result"]["source_changes"][0]["kind"] == "property.set",
            "explicit equal source mismatch",
        )
        rc, direct_doc = request(
            project, "scene.inspect", {"scene": "scene.arena"}, transaction=draft
        )
        require(
            len(direct_doc["result"]["document"]["overrides"]) == 2,
            "explicit equal override not authored",
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r2",
            f"explicit equal commit failed: {commit}",
        )
        rc, worn = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and len(worn["result"]["provenance"]) == 3,
            "explicit equal provenance layer missing",
        )
        require(
            worn["result"]["provenance"][2]["owner"] == "scene.arena"
            and worn["result"]["provenance"][2]["value"] == 35,
            "explicit equal winning owner mismatch",
        )
        draft = draft_begin(project, "r2")
        rc, set_resp = prop_set(
            project,
            draft,
            "r2",
            0,
            "scene.veteran",
            [],
            "body",
            "vitals",
            "hp.current",
            40,
        )
        require(rc == 0 and set_resp.get("ok"), "veteran 40 set failed")
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r2",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r3",
            "veteran 40 commit failed",
        )
        rc, west_still = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and west_still["result"]["value"] == 35,
            "explicit equal override stopped masking veteran",
        )
        rc, east_45 = prop_inspect(
            project, ["east", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and east_45["result"]["value"] == 45, "east unmasked unexpectedly"
        )
        draft = draft_begin(project, "r3")
        rc, revert = request(
            project,
            "scene.override.revert",
            {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
            transaction=draft,
            expected_revision="r3",
            expected_draft_version=0,
        )
        require(
            rc == 0 and revert.get("ok") and revert["result"]["after"] == 40,
            f"explicit equal revert failed: {revert}",
        )
        print("ok   - explicit equal 35 survives veteran change until override removed")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    ws, project = fresh_project("m41-idem-")
    try:
        draft = draft_begin(project)
        payload = {
            "protocol": "boba.v1",
            "id": "set-west",
            "op": "property.set",
            "transaction": draft,
            "expected_revision": "r1",
            "expected_draft_version": 0,
            "idempotency_key": "same-key",
            "args": {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
                "value": 60,
            },
        }
        proc = raw_request(project, payload)
        first = json.loads(proc.stdout)
        require(
            proc.returncode == 0 and first.get("ok") and first["draft_version"] == 1,
            f"idempotent set failed: {first}",
        )
        proc = raw_request(project, payload)
        repeat = json.loads(proc.stdout)
        require(
            proc.returncode == 0 and repeat.get("ok") and repeat["draft_version"] == 1,
            f"idempotent repeat failed: {repeat}",
        )
        rc, doc = request(
            project, "scene.inspect", {"scene": "scene.arena"}, transaction=draft
        )
        west_overrides = [
            o
            for o in doc["result"]["document"]["overrides"]
            if o["path"] == ["west", "guard"]
        ]
        require(
            len(west_overrides) == 1 and west_overrides[0]["value"] == 60,
            "idempotent repeat duplicated override",
        )
        conflict_payload = json.loads(json.dumps(payload))
        conflict_payload["args"]["path"] = ["east", "guard"]
        conflict_payload["args"]["value"] = 50
        proc = raw_request(project, conflict_payload)
        conflict = json.loads(proc.stdout)
        require(
            proc.returncode == 1 and code_of(conflict) == "BOBA_IDEMPOTENCY_CONFLICT",
            f"idempotency key reused with different path accepted: {conflict}",
        )
        rc, second = prop_set(
            project,
            draft,
            "r1",
            1,
            "scene.arena",
            ["east", "guard"],
            "body",
            "vitals",
            "hp.current",
            50,
            idempotency_key="other-key",
        )
        require(
            rc == 0 and second.get("ok") and second["draft_version"] == 2,
            "second path edit failed",
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0 and len(diff["result"]["source_changes"]) == 2,
            "two distinct paths not two source changes",
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=2,
        )
        require(
            rc == 1 and code_of(commit) == "BOBA_MULTI_CHANGE_UNSUPPORTED",
            f"independent multi-change guard lost: {commit}",
        )
        print(
            "ok   - structured addresses in idempotency identity; one-change guard preserved"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_structural_identity_and_invalid():
    ws, project = fresh_project("m41-identity-")
    try:
        target_path = project / "content/scenes/target.scene.json"
        target = json.loads(target_path.read_text())
        target["nodes"][0]["name"] = "Target Renamed"
        nested = project / "content/scenes/nested/target_moved.scene.json"
        nested.parent.mkdir(parents=True, exist_ok=True)
        nested.write_text(json.dumps(target, indent=2, sort_keys=True) + "\n")
        target_path.unlink()
        arena_path = project / "content/scenes/arena.scene.json"
        arena = json.loads(arena_path.read_text())
        arena["nodes"] = list(reversed(arena["nodes"]))
        arena["nodes"].append(
            {
                "components": [],
                "enabled": True,
                "id": "stage",
                "name": "Stage",
                "parent": None,
            }
        )
        arena["instances"] = list(reversed(arena["instances"]))
        for inst in arena["instances"]:
            inst["parent"] = "stage"
        arena_path.write_text(json.dumps(arena, indent=2, sort_keys=True) + "\n")
        rc, inspect = request(project, "scene.inspect", {"scene": "scene.arena"})
        require(
            rc == 0 and inspect.get("ok"),
            f"structural identity inspect failed: {inspect}",
        )
        require(
            inspect["result"]["resolved"]["node_count"] == 7,
            "moved/reordered/reparented node count mismatch",
        )
        require(
            scene_field_value(
                inspect, ["west", "guard"], "body", "vitals", "hp.current"
            )
            == 35,
            "west override lost after structural edits",
        )
        require(
            scene_field_value(
                inspect, ["east", "guard"], "body", "vitals", "hp.current"
            )
            == 45,
            "east override lost after structural edits",
        )
        rc, prov = prop_inspect(
            project, ["east", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0
            and [l["value"] for l in prov["result"]["provenance"]] == [20, 35, 45],
            "provenance lost after move/reorder",
        )
        # anchor root attached to new stage; body parent remains its own anchor
        nodes = {
            n["address"]["node"]: n
            for n in inspect["result"]["resolved"]["nodes"]
            if n["address"]["path"] == ["west"]
        }
        anchor = nodes["anchor"]
        stage = [
            n
            for n in inspect["result"]["resolved"]["nodes"]
            if n["address"]["path"] == [] and n["address"]["node"] == "stage"
        ][0]
        require(anchor["parent"] == stage["id"], "instance anchor reparent mismatch")
        print(
            "ok   - stable identity survives rename, file move, sibling reorder and legal reparent"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    ws, project = fresh_project("m41-invalid-")
    try:
        draft = draft_begin(project)
        cases = [
            (101, "BOBA_RANGE"),
            ("50", "BOBA_TYPE"),
        ]
        for value, expected_code in cases:
            rc, resp = prop_set(
                project,
                draft,
                "r1",
                0,
                "scene.arena",
                ["west", "guard"],
                "body",
                "vitals",
                "hp.current",
                value,
            )
            require(
                rc == 1 and code_of(resp) == expected_code,
                f"invalid {value!r} mismatch: {resp}",
            )
            require(resp.get("draft_version") == 0, "invalid edit bumped draft version")
        rc, missing = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["west", "guard"],
            "body",
            "vitals",
            "hp.nope",
            40,
        )
        require(
            rc == 1 and code_of(missing) == "BOBA_MISSING_TARGET",
            f"missing field mismatch: {missing}",
        )
        rc, badpath = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["south", "guard"],
            "body",
            "vitals",
            "hp.current",
            40,
        )
        require(
            rc == 1 and code_of(badpath) == "BOBA_MISSING_TARGET",
            f"wrong path mismatch: {badpath}",
        )
        rc, val = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and val["result"]["value"] == 35,
            "invalid edit changed committed value",
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0
            and diff["result"]["change_count"] == 0
            and diff["result"]["draft_version"] == 0,
            "invalid edits mutated draft/history",
        )
        rc, summary = request(project, "project.summary")
        require(summary["revision"] == "r1", "invalid edit advanced history")
        rc, valid = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            60,
        )
        require(rc == 0 and valid.get("ok"), "valid edit after invalid failed")
        print(
            "ok   - invalid edits reject atomically; value, draft version and history unchanged"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_concurrent_edits():
    ws, project = fresh_project("m41-concurrent-")
    try:
        arena_path = project / "content/scenes/arena.scene.json"
        original_arena = arena_path.read_bytes()
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            60,
        )
        require(rc == 0 and set_resp.get("ok"), "concurrent setup set failed")
        rc, validate = request(project, "draft.validate", transaction=draft)
        require(
            rc == 0 and validate.get("ok") and validate["result"]["valid"],
            f"pre-external validate failed: {validate}",
        )
        ev = validate["result"].get("evidence") or {}
        require(
            ev.get("schema_fingerprint")
            and ev.get("runner_fingerprint")
            and ev.get("documents")
            and ev.get("roots"),
            f"validation evidence incomplete: {validate}",
        )
        veteran_path = project / "content/scenes/veteran.scene.json"
        veteran = json.loads(veteran_path.read_text())
        veteran["overrides"][0]["value"] = 40
        veteran_path.write_text(json.dumps(veteran, indent=2, sort_keys=True) + "\n")
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 1 and code_of(commit) == "BOBA_STALE_DEPENDENCY",
            f"external dependency edit not rejected: {commit}",
        )
        require(
            arena_path.read_bytes() == original_arena,
            "stale commit partially wrote arena",
        )
        rc, summary = request(project, "project.summary")
        require(summary["revision"] == "r1", "stale commit advanced revision")
        request(project, "draft.discard", transaction=draft)
        # Added dependent after validation also invalidates.
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            60,
        )
        require(rc == 0 and set_resp.get("ok"), "second setup set failed")
        rc, validate = request(project, "draft.validate", transaction=draft)
        require(
            rc == 0 and validate["result"]["valid"], "second pre-add validate failed"
        )
        write_scene(
            project,
            "zz_added.scene.json",
            {
                "format": "boba.scene.v2",
                "id": "scene.added",
                "nodes": [],
                "instances": [{"id": "arena", "scene": "scene.arena", "parent": None}],
                "overrides": [],
            },
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 1 and code_of(commit) == "BOBA_STALE_DEPENDENCY",
            f"added dependent not rejected: {commit}",
        )
        require(
            arena_path.read_bytes() == original_arena,
            "added dependent commit partially wrote arena",
        )
        (project / "content/scenes/zz_added.scene.json").unlink()
        request(project, "draft.discard", transaction=draft)
        # Reload/new draft succeeds.
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            60,
        )
        require(rc == 0 and set_resp.get("ok"), "reloaded set failed")
        rc, validate = request(project, "draft.validate", transaction=draft)
        require(
            rc == 0 and validate["result"]["valid"],
            f"reloaded validate failed: {validate}",
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r2",
            f"reloaded commit failed: {commit}",
        )
        rc, west = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and west["result"]["value"] == 60, "reloaded commit value mismatch"
        )
        print(
            "ok   - stale dependency and added dependent reject commit without partial write; reload succeeds"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_recovery():
    points = [
        ("after_recovery", 86, False),
        ("after_temp_write", 84, False),
        ("after_rename", 87, True),
        ("after_state_save", 85, True),
        ("after_draft_remove", 88, True),
    ]
    for point, expected_exit, new_state in points:
        ws, project = fresh_project(f"m41-rec-ovr-{point}-")
        try:
            original = (project / "content/scenes/arena.scene.json").read_bytes()
            draft = draft_begin(project)
            rc, set_resp = prop_set(
                project,
                draft,
                "r1",
                0,
                "scene.arena",
                ["west", "guard"],
                "body",
                "vitals",
                "hp.current",
                60,
            )
            require(rc == 0 and set_resp.get("ok"), "recovery override setup failed")
            payload = {
                "protocol": "boba.v1",
                "id": "c",
                "op": "draft.commit",
                "transaction": draft,
                "expected_revision": "r1",
                "expected_draft_version": 1,
            }
            proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": point})
            require(
                proc.returncode == expected_exit,
                f"override {point}: expected exit {expected_exit}, got {proc.returncode} {proc.stderr}",
            )
            require(
                (project / ".boba/recovery.json").exists(),
                f"override {point}: recovery record missing",
            )
            arena_path = project / "content/scenes/arena.scene.json"
            if new_state:
                require(
                    arena_path.read_bytes() != original,
                    f"override {point}: target not updated",
                )
            else:
                require(
                    arena_path.read_bytes() == original,
                    f"override {point}: target changed early",
                )
            rc, summary = request(project, "project.summary")
            require(
                rc == 0 and summary.get("ok"),
                f"override {point}: recovery summary failed: {summary}",
            )
            require(
                summary["revision"] == ("r2" if new_state else "r1"),
                f"override {point}: revision mismatch",
            )
            rc, val = prop_inspect(
                project, ["west", "guard"], "body", "vitals", "hp.current"
            )
            require(
                rc == 0 and val["result"]["value"] == (60 if new_state else 35),
                f"override {point}: value mismatch",
            )
            require(
                not (project / ".boba/recovery.json").exists(),
                f"override {point}: recovery not cleared",
            )
            require(
                not list(project.rglob("*.tmp.*")),
                f"override {point}: temp files remain",
            )
            state = json.loads((project / ".boba/state.json").read_text())
            require(
                len(state["history"]) == (1 if new_state else 0),
                f"override {point}: history length mismatch",
            )
            if new_state:
                require(
                    state["history"][0].get("edit_kind") == "property.set",
                    "override recovery history kind missing",
                )
                rc, gone = request(project, "draft.diff", transaction=draft)
                require(
                    rc != 0 and not gone.get("ok"),
                    f"override {point}: draft should be removed",
                )
            else:
                rc, retry = request(
                    project,
                    "draft.commit",
                    transaction=draft,
                    expected_revision="r1",
                    expected_draft_version=1,
                )
                require(
                    rc == 0 and retry.get("ok") and retry["revision"] == "r2",
                    f"override {point}: retry failed",
                )
        finally:
            shutil.rmtree(ws, ignore_errors=True)

    for point, expected_exit, new_state in points:
        ws, project = fresh_project(f"m41-rec-unpack-{point}-")
        try:
            original = (project / "content/scenes/arena.scene.json").read_bytes()
            draft = draft_begin(project)
            rc, unpack = request(
                project,
                "scene.instance.unpack",
                {"scene": "scene.arena", "path": ["east"]},
                transaction=draft,
                expected_revision="r1",
                expected_draft_version=0,
            )
            require(
                rc == 0 and unpack.get("ok"), f"unpack recovery setup failed: {unpack}"
            )
            payload = {
                "protocol": "boba.v1",
                "id": "c",
                "op": "draft.commit",
                "transaction": draft,
                "expected_revision": "r1",
                "expected_draft_version": 1,
            }
            proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": point})
            require(
                proc.returncode == expected_exit,
                f"unpack {point}: expected exit {expected_exit}, got {proc.returncode}",
            )
            require(
                (project / ".boba/recovery.json").exists(),
                f"unpack {point}: recovery record missing",
            )
            arena_path = project / "content/scenes/arena.scene.json"
            if new_state:
                require(
                    arena_path.read_bytes() != original,
                    f"unpack {point}: target not updated",
                )
            else:
                require(
                    arena_path.read_bytes() == original,
                    f"unpack {point}: target changed early",
                )
            rc, summary = request(project, "project.summary")
            require(
                rc == 0 and summary["revision"] == ("r2" if new_state else "r1"),
                f"unpack {point}: revision mismatch",
            )
            rc, ins = request(project, "scene.inspect", {"scene": "scene.arena"})
            require(rc == 0 and ins.get("ok"), f"unpack {point}: inspect failed")
            ids = [i["id"] for i in ins["result"]["document"]["instances"]]
            if new_state:
                require(
                    "east" not in ids, f"unpack {point}: east instance still present"
                )
            else:
                require("east" in ids, f"unpack {point}: east instance lost")
            state = json.loads((project / ".boba/state.json").read_text())
            require(
                len(state["history"]) == (1 if new_state else 0),
                f"unpack {point}: history mismatched",
            )
            if new_state:
                require(
                    state["history"][0].get("edit_kind") == "scene.instance.unpack",
                    "unpack history kind missing",
                )
                rc, undo = request(project, "history.undo", expected_revision="r2")
                require(
                    rc == 0 and undo.get("ok") and undo["revision"] == "r3",
                    f"unpack {point}: undo failed",
                )
                require(
                    arena_path.read_bytes() == original,
                    f"unpack {point}: undo did not restore authored instance",
                )
            else:
                rc, retry = request(
                    project,
                    "draft.commit",
                    transaction=draft,
                    expected_revision="r1",
                    expected_draft_version=1,
                )
                require(
                    rc == 0 and retry.get("ok") and retry["revision"] == "r2",
                    f"unpack {point}: retry failed",
                )
        finally:
            shutil.rmtree(ws, ignore_errors=True)
    print(
        "ok   - crash injection on override and unpack yields consistent old/new document and history"
    )


def case_base_overlay():
    ws, project = fresh_project("m41-overlay-")
    try:
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project, draft, "r1", 0, "scene.target", [], "body", "vitals", "hp.maximum", 90
        )
        require(rc == 0 and set_resp.get("ok"), f"base edit failed: {set_resp}")
        rc, draft_inspect = request(project, "scene.inspect", {"scene": "scene.arena"}, transaction=draft)
        require(rc == 0 and draft_inspect.get("ok"), f"draft inspect failed: {draft_inspect}")
        require(scene_field_value(draft_inspect, ["west", "guard"], "body", "vitals", "hp.current") == 35, "draft masked west HP changed")
        require(scene_field_value(draft_inspect, ["east", "guard"], "body", "vitals", "hp.current") == 45, "draft masked east HP changed")
        require(scene_field_value(draft_inspect, ["west", "guard"], "body", "vitals", "hp.maximum") == 90, "base edit did not propagate to draft west")
        require(scene_field_value(draft_inspect, ["east", "guard"], "body", "vitals", "hp.maximum") == 90, "base edit did not propagate to draft east")
        rc, committed = request(project, "scene.inspect", {"scene": "scene.arena"})
        require(scene_field_value(committed, ["west", "guard"], "body", "vitals", "hp.maximum") == 100, "committed view leaked draft base edit")
        target_path = project / "content/scenes/target.scene.json"
        before_target = target_path.read_bytes()
        rc, commit = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and commit.get("ok") and commit["revision"] == "r2", f"base commit failed: {commit}")
        require(target_path.read_bytes() != before_target, "base commit did not change target source")
        rc, committed2 = request(project, "scene.inspect", {"scene": "scene.arena"})
        require(scene_field_value(committed2, ["east", "guard"], "body", "vitals", "hp.maximum") == 90, "base commit did not propagate")
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(rc == 0 and undo.get("ok") and undo["revision"] == "r3", f"base undo failed: {undo}")
        require(target_path.read_bytes() == before_target, "base undo did not restore source")
        print("ok   - draft overlay propagates base edits to untouched dependents; committed view stays isolated")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_apply_preview():
    ws, project = fresh_project("m41-preview-")
    try:
        paths = [
            "content/scenes/arena.scene.json",
            "content/scenes/veteran.scene.json",
            "content/scenes/group.scene.json",
            "content/scenes/target.scene.json",
        ]
        before = {p: (project / p).read_bytes() for p in paths}
        rc, preview = request(project, "scene.override.apply_preview", {
            "scene": "scene.arena",
            "path": ["east", "guard"],
            "node": "body",
            "component": "vitals",
            "field": "hp.current",
            "value": 40,
            "target_document": "scene.veteran",
        })
        require(rc == 0 and preview.get("ok"), f"apply preview failed: {preview}")
        result = preview["result"]
        require(result["preview_only"] is True and result["applied"] is False, "apply preview claimed apply")
        require(result["cross_document"] is True and "M4.3" in result["requires"], "cross-document preview requirement missing")
        require(result["destination"]["scene"] == "scene.veteran", "preview destination mismatch")
        require(result["destination"]["document_path"] == "content/scenes/veteran.scene.json", "preview destination path mismatch")
        require(result["destination"]["path"] == [], "preview destination override path mismatch")
        require(result["override_to_remove"]["value"] == 35, f"override to remove missing: {result}")
        require(any(x["path"] == ["west", "guard"] and x["after"] == 40 for x in result["affected_fields"]), "preview affected field missing")
        require(any(x["path"] == ["east", "guard"] and x["masked"] for x in result["masked_instances"]), "preview masked instance missing")
        require(len(result["dependent_instances"]) == 2, "preview dependent instances mismatch")
        for path, content in before.items():
            require((project / path).read_bytes() == content, f"preview modified {path}")
        rc, same = request(project, "scene.override.apply_preview", {
            "scene": "scene.arena",
            "path": ["west", "guard"],
            "node": "body",
            "component": "vitals",
            "field": "hp.current",
            "value": 60,
        })
        require(rc == 0 and same.get("ok") and same["result"]["applied"] is False, "same-document preview failed")
        require(same["result"]["cross_document"] is False, "same-document preview flagged cross-document")
        require(same["result"]["override_to_remove"] is None, "same-document preview invented override removal")
        for path, content in before.items():
            require((project / path).read_bytes() == content, f"preview modified {path}")
        print("ok   - apply_preview reports destination, affected/masked fields and removed override without writes")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_bounded_inspect():
    ws, project = fresh_project("m41-bounded-")
    try:
        rc, inspect = request(project, "scene.inspect", {"scene": "scene.arena", "limit": 2})
        require(rc == 0 and inspect.get("ok"), f"bounded inspect failed: {inspect}")
        res = inspect["result"]
        require(len(res["resolved"]["nodes"]) == 2 and res["resolved"]["truncated"] is True, "resolved node limit mismatch")
        require(res["resolved"]["node_count"] == 6, "resolved total node count missing")
        require(len(res["provenance"]) == 2 and res["provenance_truncated"] is True, "provenance limit mismatch")
        require(res["provenance_count"] > 2, "provenance total count missing")
        print("ok   - scene.inspect bounded limit reports truncation and totals")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def no_external_scene_keys(instance):
    require(
        "scene" not in instance,
        f"inline snapshot still references external scene: {instance}",
    )
    if "inline" in instance:
        inline = instance["inline"]
        for node in inline.get("nodes", []):
            pass
        for child in inline.get("instances", []):
            no_external_scene_keys(child)


def case_make_unique():
    ws, project = fresh_project("m41-unique-")
    try:
        original = (project / "content/scenes/arena.scene.json").read_bytes()
        draft = draft_begin(project)
        rc, unique = request(
            project,
            "scene.instance.make_unique",
            {"scene": "scene.arena", "path": ["west"]},
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(
            rc == 0 and unique.get("ok") and unique["result"]["unique"],
            f"make_unique failed: {unique}",
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0
            and diff["result"]["change_count"] == 1
            and diff["result"]["source_changes"][0]["kind"]
            == "scene.instance.make_unique",
            "make_unique source change mismatch",
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r2",
            f"make_unique commit failed: {commit}",
        )
        rc, ins = request(project, "scene.inspect", {"scene": "scene.arena"})
        west = [i for i in ins["result"]["document"]["instances"] if i["id"] == "west"][
            0
        ]
        no_external_scene_keys(west)
        require(west.get("parent") is None, "make_unique changed outer parent")
        rc, prov = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and prov["result"]["value"] == 35,
            "detached west path/value mismatch",
        )
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(
            rc == 0 and undo.get("ok") and undo["revision"] == "r3",
            f"make_unique undo failed: {undo}",
        )
        require(
            (project / "content/scenes/arena.scene.json").read_bytes() == original,
            "make_unique undo did not restore source",
        )
        # Detach west again, then edit the former shared definition: west keeps snapshot,
        # linked east still inherits an unmasked field.
        draft = draft_begin(project, "r3")
        rc, unique = request(
            project,
            "scene.instance.make_unique",
            {"scene": "scene.arena", "path": ["west"]},
            transaction=draft,
            expected_revision="r3",
            expected_draft_version=0,
        )
        require(rc == 0 and unique.get("ok"), "second make_unique failed")
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r3",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r4",
            "second make_unique commit failed",
        )
        draft = draft_begin(project, "r4")
        rc, max_set = prop_set(
            project,
            draft,
            "r4",
            0,
            "scene.veteran",
            [],
            "body",
            "vitals",
            "hp.maximum",
            90,
        )
        require(rc == 0 and max_set.get("ok"), "veteran max edit failed")
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r4",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r5",
            "veteran max commit failed",
        )
        rc, west_hp = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and west_hp["result"]["value"] == 35,
            "detached west changed with source",
        )
        rc, west_max = prop_inspect(
            project, ["west", "guard"], "body", "vitals", "hp.maximum"
        )
        require(
            rc == 0 and west_max["result"]["value"] == 100,
            "detached west max changed with source",
        )
        rc, east_max = prop_inspect(
            project, ["east", "guard"], "body", "vitals", "hp.maximum"
        )
        require(
            rc == 0 and east_max["result"]["value"] == 90,
            "linked east did not inherit unmasked max field",
        )
        rc, east_hp = prop_inspect(
            project, ["east", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and east_hp["result"]["value"] == 45,
            "linked east masked hp changed",
        )
        print(
            "ok   - make-unique detaches private inline copy; undo restores; linked copy still inherits"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_unpack():
    ws, project = fresh_project("m41-unpack-")
    try:
        original = (project / "content/scenes/arena.scene.json").read_bytes()
        draft = draft_begin(project)
        rc, unpack = request(
            project,
            "scene.instance.unpack",
            {"scene": "scene.arena", "path": ["east"]},
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(rc == 0 and unpack.get("ok"), f"unpack failed: {unpack}")
        result = unpack["result"]
        require(
            result["node_count"] == 2 and result["remapped_overrides"] == 1,
            "unpack counts mismatch",
        )
        require(result["dependent_documents"] == [], "unexpected dependent documents")
        addr_map = result["address_map"]
        require(len(addr_map) == 2, "address map length mismatch")
        for entry in addr_map:
            require(
                entry["old_flat_id"] != entry["new_flat_id"],
                "address map did not remap flat id",
            )
            require(entry["new_address"]["path"] == [], "unpacked node path not local")
            require(
                not entry["new_address"]["node"].startswith("@boba:"),
                "unpacked id used reserved prefix",
            )
        new_body_id = [
            e["new_flat_id"] for e in addr_map if e["old_address"]["node"] == "body"
        ][0]
        new_anchor_id = [
            e["new_flat_id"] for e in addr_map if e["old_address"]["node"] == "anchor"
        ][0]
        rc, ins = request(
            project, "scene.inspect", {"scene": "scene.arena"}, transaction=draft
        )
        ids = [i["id"] for i in ins["result"]["document"]["instances"]]
        require("east" not in ids, "unpack kept authored east instance")
        require(
            any(n["id"] == new_body_id for n in ins["result"]["document"]["nodes"]),
            "unpacked body node not local",
        )
        nodes = {n["local_id"]: n for n in ins["result"]["resolved"]["nodes"]}
        require(
            new_body_id in nodes and new_anchor_id in nodes,
            "resolved unpacked nodes missing",
        )
        require(
            nodes[new_body_id]["parent"] == new_anchor_id,
            "unpacked parent link not preserved/remapped",
        )
        require(
            scene_field_value(ins, [], new_body_id, "vitals", "hp.current") == 45,
            "unpacked effective value lost",
        )
        rc, old_path = prop_inspect(
            project,
            ["east", "guard"],
            "body",
            "vitals",
            "hp.current",
            transaction=draft,
        )
        require(
            rc == 1 and code_of(old_path) == "BOBA_MISSING_TARGET",
            "old instance path still resolved after unpack",
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0
            and diff["result"]["change_count"] == 1
            and diff["result"]["source_changes"][0]["kind"] == "scene.instance.unpack",
            "unpack source change mismatch",
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r2",
            f"unpack commit failed: {commit}",
        )
        rc, ins2 = request(project, "scene.inspect", {"scene": "scene.arena"})
        require(
            all(i["id"] != "east" for i in ins2["result"]["document"]["instances"]),
            "unpack not persisted",
        )
        require(
            scene_field_value(ins2, [], new_body_id, "vitals", "hp.current") == 45,
            "unpack committed value lost",
        )
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(
            rc == 0 and undo.get("ok") and undo["revision"] == "r3",
            f"unpack undo failed: {undo}",
        )
        require(
            (project / "content/scenes/arena.scene.json").read_bytes() == original,
            "unpack undo did not restore exact authored instance",
        )
        print(
            "ok   - unpack materializes local nodes with address/parent/override remap; undo restores exact instance"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    ws, project = fresh_project("m41-outside-ref-")
    try:
        write_scene(
            project,
            "spectator.scene.json",
            {
                "format": "boba.scene.v2",
                "id": "scene.spectator",
                "nodes": [],
                "instances": [{"id": "arena", "scene": "scene.arena", "parent": None}],
                "overrides": [
                    {
                        "path": ["arena", "east", "guard"],
                        "node": "body",
                        "component": "vitals",
                        "field": "hp.current",
                        "value": 50,
                    }
                ],
            },
        )
        draft = draft_begin(project)
        arena_before = (project / "content/scenes/arena.scene.json").read_bytes()
        rc, rejected = request(
            project,
            "scene.instance.unpack",
            {"scene": "scene.arena", "path": ["east"]},
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(
            rc == 1 and code_of(rejected) == "BOBA_OUTSIDE_REFERENCE",
            f"outside authored reference not rejected: {rejected}",
        )
        diag = rejected["diagnostics"][0]
        require(
            "scene.spectator" in diag.get("dependent_documents", []),
            f"dependent documents missing from diagnostic: {diag}",
        )
        require(
            diag.get("conflicting_documents") == ["scene.spectator"],
            f"conflicting docs mismatch: {diag}",
        )
        require(
            (project / "content/scenes/arena.scene.json").read_bytes() == arena_before,
            "rejected unpack modified authored file",
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0
            and diff["result"]["change_count"] == 0
            and diff["result"]["draft_version"] == 0,
            "rejected unpack mutated draft",
        )
        print(
            "ok   - unpack rejects outside authored reference with all dependent documents reported"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_cycles_limits_and_diagnostics():
    def expect_failure(
        prefix,
        extra_files,
        expected_code,
        message_contains="",
        op="project.summary",
        args=None,
    ):
        ws, project = fresh_project(prefix)
        try:
            for name, content in extra_files.items():
                write_scene(project, name, content)
            rc, data = request(project, op, args)
            require(
                rc != 0 and not data.get("ok"),
                f"{prefix}: invalid document accepted: {data}",
            )
            require(
                code_of(data) == expected_code,
                f"{prefix}: expected {expected_code}, got {data}",
            )
            if message_contains:
                require(
                    message_contains in msg_of(data),
                    f"{prefix}: message missing {message_contains!r}: {data}",
                )
            return data
        finally:
            shutil.rmtree(ws, ignore_errors=True)

    expect_failure(
        "m41-cycle-base-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.a",
                "base": "scene.a",
                "nodes": [],
                "instances": [],
                "overrides": [],
            },
        },
        "BOBA_INHERITANCE_CYCLE",
        "scene.a --base--> scene.a",
        op="scene.inspect",
        args={"scene": "scene.a"},
    )
    expect_failure(
        "m41-cycle-indirect-",
        {
            "z8.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.a",
                "base": "scene.b",
                "nodes": [],
                "instances": [],
                "overrides": [],
            },
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.b",
                "base": "scene.a",
                "nodes": [],
                "instances": [],
                "overrides": [],
            },
        },
        "BOBA_INHERITANCE_CYCLE",
        "scene.a --base--> scene.b --base--> scene.a",
    )
    expect_failure(
        "m41-cycle-mixed-",
        {
            "z8.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.a",
                "base": "scene.b",
                "nodes": [],
                "instances": [],
                "overrides": [],
            },
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.b",
                "nodes": [],
                "instances": [{"id": "back", "scene": "scene.a", "parent": None}],
                "overrides": [],
            },
        },
        "BOBA_INSTANCE_CYCLE",
        "scene.a --base--> scene.b --instance--> scene.a",
    )
    expect_failure(
        "m41-dup-node-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.dup",
                "nodes": [
                    {
                        "id": "n",
                        "parent": None,
                        "name": "A",
                        "enabled": True,
                        "components": [],
                    },
                    {
                        "id": "n",
                        "parent": None,
                        "name": "B",
                        "enabled": True,
                        "components": [],
                    },
                ],
                "instances": [],
                "overrides": [],
            },
        },
        "BOBA_DUPLICATE_ID",
        "z9.scene.json",
    )
    expect_failure(
        "m41-dup-override-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.dupov",
                "base": "scene.target",
                "nodes": [],
                "instances": [],
                "overrides": [
                    {
                        "path": [],
                        "node": "body",
                        "component": "vitals",
                        "field": "hp.current",
                        "value": 30,
                    },
                    {
                        "path": [],
                        "node": "body",
                        "component": "vitals",
                        "field": "hp.current",
                        "value": 31,
                    },
                ],
            },
        },
        "BOBA_OVERRIDE_CONFLICT",
        "duplicate override target",
    )
    expect_failure(
        "m41-invalid-parent-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.badparent",
                "nodes": [
                    {
                        "id": "child",
                        "parent": "missing_parent",
                        "name": "C",
                        "enabled": True,
                        "components": [],
                    },
                ],
                "instances": [],
                "overrides": [],
            },
        },
        "BOBA_INVALID_PARENT",
        "missing_parent",
    )
    expect_failure(
        "m41-missing-ref-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.missingref",
                "nodes": [],
                "instances": [{"id": "x", "scene": "scene.nope", "parent": None}],
                "overrides": [],
            },
        },
        "BOBA_MISSING_REFERENCE",
        "scene.nope",
    )
    arena_obj = json.loads(
        (ROOT / "examples/lantern/composition/arena.scene.json").read_text()
    )
    readonly = json.loads(json.dumps(arena_obj))
    readonly["id"] = "scene.readonly"
    readonly["overrides"] = [
        {
            "path": [],
            "node": "hero",
            "component": "encounter",
            "field": "encounter.heavy_strike_available",
            "value": False,
        }
    ]
    expect_failure(
        "m41-readonly-",
        {"z9.scene.json": readonly},
        "BOBA_READ_ONLY_FIELD",
        "",
        op="scene.inspect",
        args={"scene": "scene.readonly"},
    )
    expect_failure(
        "m41-range-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.badrange",
                "base": "scene.target",
                "nodes": [],
                "instances": [],
                "overrides": [
                    {
                        "path": [],
                        "node": "body",
                        "component": "vitals",
                        "field": "hp.current",
                        "value": 101,
                    },
                ],
            },
        },
        "BOBA_RANGE",
        "",
        op="scene.inspect",
        args={"scene": "scene.badrange"},
    )
    expect_failure(
        "m41-type-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.badtype",
                "base": "scene.target",
                "nodes": [],
                "instances": [],
                "overrides": [
                    {
                        "path": [],
                        "node": "body",
                        "component": "vitals",
                        "field": "hp.current",
                        "value": "50",
                    },
                ],
            },
        },
        "BOBA_TYPE",
        "",
        op="scene.inspect",
        args={"scene": "scene.badtype"},
    )
    expect_failure(
        "m41-unknown-field-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.badfield",
                "base": "scene.target",
                "nodes": [],
                "instances": [],
                "overrides": [
                    {
                        "path": [],
                        "node": "body",
                        "component": "vitals",
                        "field": "hp.nope",
                        "value": 40,
                    },
                ],
            },
        },
        "BOBA_UNKNOWN_FIELD",
        "hp.nope",
        op="scene.inspect",
        args={"scene": "scene.badfield"},
    )
    expect_failure(
        "m41-bad-path-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.badpath",
                "base": "scene.target",
                "nodes": [],
                "instances": [],
                "overrides": [
                    {
                        "path": ["nope"],
                        "node": "body",
                        "component": "vitals",
                        "field": "hp.current",
                        "value": 40,
                    },
                ],
            },
        },
        "BOBA_MISSING_TARGET",
        "nope",
        op="scene.inspect",
        args={"scene": "scene.badpath"},
    )
    expect_failure(
        "m41-reserved-",
        {
            "z9.scene.json": {
                "format": "boba.scene.v2",
                "id": "scene.reserved",
                "nodes": [
                    {
                        "id": "@boba:bad",
                        "parent": None,
                        "name": "X",
                        "enabled": True,
                        "components": [],
                    },
                ],
                "instances": [],
                "overrides": [],
            },
        },
        "BOBA_RESERVED_ID",
        "@boba:",
    )
    expect_failure(
        "m41-malformed-json-",
        {
            "a_bad.scene.json": "{not json",
        },
        "BOBA_JSON_SYNTAX",
        "content/scenes/a_bad.scene.json",
    )
    # Depth exhaustion.
    ws, project = fresh_project("m41-depth-")
    try:
        write_scene(
            project,
            "depth0.scene.json",
            {
                "format": "boba.scene.v2",
                "id": "scene.d0",
                "nodes": [
                    {
                        "id": "n0",
                        "parent": None,
                        "name": "N",
                        "enabled": True,
                        "components": [],
                    },
                ],
                "instances": [],
                "overrides": [],
            },
        )
        for level in range(1, 27):
            write_scene(
                project,
                f"depth{level}.scene.json",
                {
                    "format": "boba.scene.v2",
                    "id": f"scene.d{level}",
                    "base": f"scene.d{level - 1}",
                    "nodes": [],
                    "instances": [],
                    "overrides": [],
                },
            )
        rc, depth = request(project, "project.summary")
        require(
            rc != 0 and code_of(depth) == "BOBA_EXPANSION_LIMIT",
            f"depth exhaustion not bounded: {depth}",
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    expect_failure("m41-inline-both-", {
        "z9.scene.json": {
            "format": "boba.scene.v2",
            "id": "scene.both",
            "nodes": [],
            "instances": [{
                "id": "x",
                "scene": "scene.group",
                "inline": {"nodes": [], "instances": [], "overrides": []},
            }],
            "overrides": [],
        },
    }, "BOBA_DOCUMENT_FIELD", "both scene and inline")
    ws_deep, project_deep = fresh_project("m41-inline-depth-")
    try:
        inline = {"nodes": [], "instances": [], "overrides": []}
        for depth_index in range(18):
            inline = {
                "nodes": [],
                "instances": [{"id": f"i{depth_index}", "inline": inline}],
                "overrides": [],
            }
        write_scene(project_deep, "z9.scene.json", {
            "format": "boba.scene.v2",
            "id": "scene.deepinline",
            "nodes": [],
            "instances": [{"id": "root", "inline": inline}],
            "overrides": [],
        })
        rc, deep = request(project_deep, "scene.inspect", {"scene": "scene.deepinline"})
        require(rc != 0 and not deep.get("ok") and code_of(deep) == "BOBA_EXPANSION_LIMIT",
                f"deep inline nesting not bounded: {deep}")
    finally:
        shutil.rmtree(ws_deep, ignore_errors=True)
    expect_failure("m41-shadow-dup-", {
        "z9.scene.json": {
            "format": "boba.scene.v2",
            "id": "scene.shadowdup",
            "base": "scene.target",
            "nodes": [{"id": "body", "parent": None, "name": "Dup", "enabled": True, "components": []}],
            "instances": [],
            "overrides": [],
        },
    }, "BOBA_DUPLICATE_ID", "shadowing", op="scene.inspect", args={"scene": "scene.shadowdup"})
    # Valid punctuation/unicode identity and multiple roots.
    ws, project = fresh_project("m41-punct-")
    try:
        write_scene(
            project,
            "weird.scene.json",
            {
                "format": "boba.scene.v2",
                "id": "scene.weird",
                "nodes": [
                    {
                        "id": "rüt|:#a",
                        "parent": None,
                        "name": "Root",
                        "enabled": True,
                        "components": [],
                    },
                ],
                "instances": [
                    {"id": "inst|:#é", "scene": "scene.group", "parent": "rüt|:#a"},
                ],
                "overrides": [],
            },
        )
        rc, inspect = request(project, "scene.inspect", {"scene": "scene.weird"})
        require(
            rc == 0 and inspect.get("ok"),
            f"unicode/punctuation scene failed: {inspect}",
        )
        flat_ids = [n["id"] for n in inspect["result"]["resolved"]["nodes"]]
        require(
            len(flat_ids) == 3 and len(set(flat_ids)) == 3,
            f"injective encoding failed: {flat_ids}",
        )
        require("rüt|:#a" in flat_ids, "root flat id not preserved")
        require(
            any(fid.startswith("@boba:") for fid in flat_ids),
            "instance flat id did not use reserved namespace",
        )
        print(
            "ok   - cycles, duplicate IDs/targets, invalid parents, limits, reserved IDs and malformed files diagnosed"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_discovery_simulation():
    ws, project = fresh_project("m41-discovery-")
    try:
        runner = project / "build/lantern-runner"
        hidden = project / "build/lantern-runner.hidden"
        runner.rename(hidden)
        rc, summary = request(project, "project.summary")
        require(
            rc == 0 and summary.get("ok"),
            f"summary with runner disabled failed: {summary}",
        )
        rc, inspect = request(project, "scene.inspect", {"scene": "scene.arena"})
        require(
            rc == 0
            and inspect.get("ok")
            and inspect["result"]["resolved"]["node_count"] == 6,
            "scene.inspect with runner disabled failed",
        )
        rc, prov = prop_inspect(
            project, ["east", "guard"], "body", "vitals", "hp.current"
        )
        require(
            rc == 0 and prov["result"]["value"] == 45,
            "property.inspect with runner disabled failed",
        )
        rc, impact = request(
            project,
            "scene.impact",
            {
                "scene": "scene.veteran",
                "path": [],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
                "value": 40,
            },
        )
        require(
            rc == 0 and impact.get("ok") and impact["result"]["masked_count"] == 1,
            "scene.impact with runner disabled failed",
        )
        rc, preview = request(
            project,
            "scene.override.apply_preview",
            {
                "scene": "scene.arena",
                "path": ["east", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
                "value": 40,
                "target_document": "scene.veteran",
            },
        )
        require(
            rc == 0
            and preview.get("ok")
            and preview["result"]["preview_only"]
            and preview["result"]["applied"] is False,
            "apply_preview with runner disabled failed",
        )
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            60,
        )
        require(
            rc == 0 and set_resp.get("ok"), "draft edit with runner disabled failed"
        )
        rc, draft_prov = prop_inspect(
            project,
            ["west", "guard"],
            "body",
            "vitals",
            "hp.current",
            transaction=draft,
        )
        require(
            rc == 0 and draft_prov["result"]["value"] == 60,
            "draft property.inspect with runner disabled failed",
        )
        rc, scenario = request(
            project, "scenario.run", {"scenario": "scenario.baseline"}
        )
        require(
            rc != 0
            and code_of(scenario) in ("BOBA_RUNNER_MISSING", "BOBA_RUNNER_MISMATCH"),
            f"runner boundary not enforced: {scenario}",
        )
        hidden.rename(runner)
        print(
            "ok   - query/preview/edit paths work with runner disabled; no game code executes"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    ws, project = fresh_project("m41-sim-")
    try:
        rc, inspect = request(project, "scene.inspect", {"scene": "scene.arena"})
        flat_west = None
        flat_east = None
        for node in inspect["result"]["resolved"]["nodes"]:
            addr = node["address"]
            if addr["path"] == ["west", "guard"] and addr["node"] == "body":
                flat_west = node["id"]
            if addr["path"] == ["east", "guard"] and addr["node"] == "body":
                flat_east = node["id"]
        require(flat_west and flat_east, "resolved flat ids missing")
        rc, runtime = request(
            project, "runtime.inspect", {"scene": "scene.arena", "seed": 0}
        )
        require(
            rc == 0 and runtime.get("ok"), f"runtime.inspect arena failed: {runtime}"
        )
        snapshot = {n["id"]: n for n in runtime["result"]["final_state"]["nodes"]}
        require(
            flat_west in snapshot and flat_east in snapshot,
            "nested instance nodes missing from real World snapshot",
        )

        def node_hp(node):
            for comp in node.get("components", []):
                if comp["type"] == "demo.health":
                    return comp["fields"]["hp.current"], comp["fields"]["hp.maximum"]
            return None, None

        require(
            node_hp(snapshot[flat_west]) == (35, 100),
            f"west world values mismatch: {snapshot[flat_west]}",
        )
        require(
            node_hp(snapshot[flat_east]) == (45, 100),
            f"east world values mismatch: {snapshot[flat_east]}",
        )
        actions = [{"action": "strike"}, {"action": "strike"}, {"action": "strike"}]
        rc, base = request(
            project,
            "runtime.replay",
            {"scene": "scene.arena", "seed": 0, "actions": actions},
        )
        require(
            rc == 0 and base.get("ok") and base["result"]["outcome"] == "defeat",
            f"composed arena baseline not defeat: {base}",
        )
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project,
            draft,
            "r1",
            0,
            "scene.arena",
            [],
            "hero",
            "vitals",
            "hp.current",
            75,
        )
        require(rc == 0 and set_resp.get("ok"), "hero HP set failed")
        rc, edited = request(
            project,
            "runtime.replay",
            {"scene": "scene.arena", "seed": 0, "actions": actions},
            transaction=draft,
        )
        require(
            rc == 0 and edited.get("ok") and edited["result"]["outcome"] == "victory",
            f"hero 75 strike sequence not victory: {edited}",
        )
        print(
            "ok   - nested values reach World snapshot; local hero 50->75 changes strike sequence defeat to victory"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_compatibility_old_stores():
    ws, project = fresh_project("m41-old-draft-", install_composition=False)
    try:
        scene_path = project / "content/scenes/lantern.scene.json"
        original_bytes = scene_path.read_bytes()
        base_doc = json.loads(original_bytes)
        current_doc = json.loads(json.dumps(base_doc))
        for node in current_doc["nodes"]:
            if node["id"] == "hero":
                for comp in node["components"]:
                    if comp["id"] == "vitals":
                        comp["fields"]["hp.current"] = 60
        rc, summary = request(project, "project.summary")
        require(rc == 0 and summary.get("ok"), "old draft summary failed")
        fps = summary["result"]["fingerprints"]
        drafts_payload = {
            "format": "boba.drafts.v1",
            "drafts": [
                {
                    "id": "draft-1",
                    "owner": "local",
                    "base_revision": "r1",
                    "base_schema_fingerprint": fps["schema"],
                    "base_runner_fingerprint": fps["runner"],
                    "version": 1,
                    "documents": [
                        {
                            "path": "content/scenes/lantern.scene.json",
                            "scene_id": "scene.lantern",
                            "base_hash": hashlib.sha256(original_bytes).hexdigest(),
                            "base": base_doc,
                            "current": current_doc,
                        }
                    ],
                }
            ],
        }
        boba_dir = project / ".boba"
        boba_dir.mkdir(exist_ok=True)
        (boba_dir / "drafts.json").write_text(
            json.dumps(drafts_payload, indent=2, sort_keys=True) + "\n"
        )
        rc, val = request(
            project,
            "property.inspect",
            {
                "scene": "scene.lantern",
                "node": "hero",
                "component": "vitals",
                "field": "hp.current",
            },
            transaction="draft-1",
        )
        require(
            rc == 0 and val["result"]["value"] == 60, f"old v1 draft unreadable: {val}"
        )
        rc, diff = request(project, "draft.diff", transaction="draft-1")
        require(
            rc == 0 and diff["result"]["change_count"] == 1,
            f"old v1 draft diff failed: {diff}",
        )
        rc, commit = request(
            project,
            "draft.commit",
            transaction="draft-1",
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit.get("ok") and commit["revision"] == "r2",
            f"old v1 draft commit failed: {commit}",
        )
        rc, done = request(
            project,
            "property.inspect",
            {
                "scene": "scene.lantern",
                "node": "hero",
                "component": "vitals",
                "field": "hp.current",
            },
        )
        require(
            rc == 0 and done["result"]["value"] == 60, "old v1 commit value mismatch"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    ws, project = fresh_project("m41-old-history-")
    try:
        scene_path = project / "content/scenes/lantern.scene.json"
        original_bytes = scene_path.read_bytes()
        changed = json.loads(original_bytes)
        for node in changed["nodes"]:
            if node["id"] == "hero":
                for comp in node["components"]:
                    if comp["id"] == "vitals":
                        comp["fields"]["hp.current"] = 75
        changed_text = json.dumps(changed, indent=2, sort_keys=True) + "\n"
        scene_path.write_text(changed_text)
        boba_dir = project / ".boba"
        boba_dir.mkdir(exist_ok=True)
        old_state = {
            "format": "boba.state.v1",
            "revision": "r2",
            "next_revision": 3,
            "next_draft": 1,
            "next_report": 1,
            "history": [
                {
                    "revision": "r2",
                    "previous": "r1",
                    "kind": "commit",
                    "path": "content/scenes/lantern.scene.json",
                    "scene": "scene.lantern",
                    "node": "hero",
                    "component": "vitals",
                    "type_id": "demo.health",
                    "field": "hp.current",
                    "before": 50,
                    "after": 75,
                    "before_hash": hashlib.sha256(original_bytes).hexdigest(),
                    "after_hash": hashlib.sha256(changed_text.encode()).hexdigest(),
                    "undo_of": "",
                }
            ],
        }
        (boba_dir / "state.json").write_text(
            json.dumps(old_state, indent=2, sort_keys=True) + "\n"
        )
        rc, summary = request(project, "project.summary")
        require(
            rc == 0 and summary.get("revision") == "r2",
            f"old v1 history unreadable: {summary}",
        )
        rc, val = request(
            project,
            "property.inspect",
            {
                "scene": "scene.lantern",
                "node": "hero",
                "component": "vitals",
                "field": "hp.current",
            },
        )
        require(
            rc == 0 and val["result"]["value"] == 75, "old v1 history value mismatch"
        )
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(
            rc == 0 and undo.get("ok") and undo["revision"] == "r3",
            f"old v1 history undo failed: {undo}",
        )
        rc, reverted = request(
            project,
            "property.inspect",
            {
                "scene": "scene.lantern",
                "node": "hero",
                "component": "vitals",
                "field": "hp.current",
            },
        )
        require(
            rc == 0 and reverted["result"]["value"] == 50,
            "old v1 history undo did not restore 50",
        )
        print(
            "ok   - preserved v1 drafts.json and old state.json history fixtures remain readable"
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_preview_first_override():
    ws, project = fresh_project("m41-preview-first-")
    try:
        paths = [
            "content/scenes/arena.scene.json",
            "content/scenes/veteran.scene.json",
            "content/scenes/group.scene.json",
            "content/scenes/target.scene.json",
        ]
        before = {p: (project / p).read_bytes() for p in paths}
        args = {
            "scene": "scene.arena",
            "path": ["west", "guard"],
            "node": "body",
            "component": "vitals",
            "field": "hp.current",
        }
        rc, impact = request(project, "scene.impact", {**args, "value": 60})
        require(rc == 0 and impact.get("ok"), f"first override impact failed: {impact}")
        result = impact["result"]
        require(result.get("analysis_complete") is True, "impact not marked complete")
        require(
            len(result["changed"]) == 1
            and result["changed"][0]["path"] == ["west", "guard"]
            and result["changed"][0]["before"] == 35
            and result["changed"][0]["after"] == 60,
            f"first override impact changed mismatch: {result}",
        )
        require(result["masked"] == [], f"first override invented masked entries: {result}")
        require(
            result["assignment"]["document"] == "scene.arena"
            and result["assignment"]["path"] == ["west", "guard"]
            and result["assignment"]["replaced_existing"] is False
            and result["assignment"]["explicit_assignment"] is True,
            f"first override assignment metadata mismatch: {result}",
        )
        rc, preview = request(
            project, "scene.override.apply_preview", {**args, "value": 60}
        )
        require(rc == 0 and preview.get("ok"), f"first override apply_preview failed: {preview}")
        pv = preview["result"]
        require(pv["preview_only"] is True and pv["applied"] is False, "preview claimed apply")
        require(pv["cross_document"] is False, "same-document preview flagged cross-document")
        require(
            len(pv["affected_fields"]) == 1
            and pv["affected_fields"][0]["path"] == ["west", "guard"]
            and pv["affected_fields"][0]["before"] == 35
            and pv["affected_fields"][0]["after"] == 60,
            f"apply_preview affected_fields mismatch: {pv}",
        )
        require(pv["masked_instances"] == [], f"apply_preview masked mismatch: {pv}")
        require(pv["override_to_remove"] is None, "apply_preview invented removed override")
        require(
            pv["assignment"]["replaced_existing"] is False
            and pv["unchanged_assignments"] == [],
            f"apply_preview assignment metadata mismatch: {pv}",
        )
        # Explicit assignment equal to inherited value must be distinguished from no assignment.
        rc, equal_preview = request(
            project, "scene.override.apply_preview", {**args, "value": 35}
        )
        require(rc == 0 and equal_preview.get("ok"), f"equal preview failed: {equal_preview}")
        eq = equal_preview["result"]
        require(eq["affected_fields"] == [] and eq["masked_instances"] == [], "equal preview changed effective values")
        require(
            len(eq["unchanged_assignments"]) == 1
            and eq["unchanged_assignments"][0]["explicit_assignment"] is True
            and eq["unchanged_assignments"][0]["assignment_added"] is True
            and eq["unchanged_assignments"][0]["reason"] == "explicit_assignment_added"
            and eq["unchanged_assignments"][0]["before"] == 35
            and eq["unchanged_assignments"][0]["after"] == 35,
            f"explicit equal assignment was not distinguished: {eq}",
        )
        rc, dependents_only = request(project, "scene.impact", args)
        require(rc == 0 and dependents_only.get("ok"), f"dependents-only impact failed: {dependents_only}")
        require(
            dependents_only["result"]["changed"] == []
            and dependents_only["result"]["unchanged"] == []
            and dependents_only["result"]["assignment"] is None,
            "dependents-only impact invented an assignment",
        )
        # Actual edit and effective diff must match the preview.
        draft = draft_begin(project)
        rc, edited = prop_set(
            project, draft, "r1", 0, "scene.arena", ["west", "guard"], "body", "vitals", "hp.current", 60
        )
        require(rc == 0 and edited.get("ok"), f"first override edit failed: {edited}")
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff.get("ok"), f"draft diff failed: {diff}")
        effective = [
            e for e in diff["result"]["effective_changes"]
            if e["scene"] == "scene.arena" and e["path"] == ["west", "guard"]
        ]
        require(
            len(effective) == 1
            and effective[0]["node"] == "body"
            and effective[0]["component"] == "vitals"
            and effective[0]["field"] == "hp.current"
            and effective[0]["before"] == 35
            and effective[0]["after"] == 60,
            f"actual effective diff does not match preview: {diff}",
        )
        require(
            not any(e["path"] == ["east", "guard"] for e in diff["result"]["effective_changes"]),
            "actual diff touched east",
        )
        for path, content in before.items():
            require((project / path).read_bytes() == content, f"observe preview modified {path}")
        print("ok   - first override preview matches actual effective diff and explicit equal assignments are reported")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_impact_incomplete_failure():
    ws, project = fresh_project("m41-impact-incomplete-")
    try:
        write_scene(
            project,
            "broken.scene.json",
            {
                "format": "boba.scene.v2",
                "id": "scene.broken",
                "base": "scene.missing",
                "nodes": [],
                "instances": [],
                "overrides": [],
            },
        )
        cfg_path = project / "boba.project.json"
        cfg = json.loads(cfg_path.read_text())
        cfg["playable_scenes"] = ["scene.lantern", "scene.arena", "scene.broken"]
        cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
        args = {
            "scene": "scene.arena",
            "path": ["west", "guard"],
            "node": "body",
            "component": "vitals",
            "field": "hp.current",
            "value": 60,
        }
        rc, impact = request(project, "scene.impact", args)
        require(rc != 0 and impact.get("ok") is False, f"incomplete impact reported success: {impact}")
        diag = impact["diagnostics"][0]
        require(
            diag["code"] == "BOBA_IMPACT_INCOMPLETE"
            and diag.get("root") == "scene.broken"
            and diag.get("cause", {}).get("code") == "BOBA_MISSING_REFERENCE"
            and any(f.get("root") == "scene.broken" for f in diag.get("failures", [])),
            f"incomplete impact diagnostic missing root/cause: {diag}",
        )
        rc, preview = request(project, "scene.override.apply_preview", args)
        require(rc != 0 and preview.get("ok") is False, f"incomplete apply_preview reported success: {preview}")
        pdiag = preview["diagnostics"][0]
        require(
            pdiag["code"] == "BOBA_IMPACT_INCOMPLETE"
            and pdiag.get("root") == "scene.broken"
            and pdiag.get("cause", {}).get("code") == "BOBA_MISSING_REFERENCE",
            f"incomplete apply_preview diagnostic missing root/cause: {pdiag}",
        )
        rc, summary = request(project, "project.summary")
        require(rc != 0 and summary.get("ok") is False, f"loader accepted unresolvable root: {summary}")
        ldiag = summary["diagnostics"][0]
        require(
            ldiag["code"] == "BOBA_MISSING_REFERENCE" and "broken.scene.json" in ldiag["message"],
            f"public loader diagnostic mismatch: {ldiag}",
        )
        print("ok   - incomplete impact identifies failed root and cause; loader rejects unresolvable roots")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_undo_revalidates_dependent_roots():
    ws, project = fresh_project("m41-undo-dependent-")
    try:
        shared = {
            "format": "boba.scene.v1",
            "id": "scene.shared_base",
            "nodes": [
                {
                    "id": "hero",
                    "name": "Hero",
                    "enabled": True,
                    "parent": None,
                    "components": [
                        {"id": "vitals", "type": "demo.health", "fields": {"hp.current": 20, "hp.maximum": 50}},
                        {"id": "encounter", "type": "demo.encounter", "fields": {"encounter.heavy_strike_available": True}},
                    ],
                },
                {
                    "id": "beetle",
                    "name": "Cave Beetle",
                    "enabled": True,
                    "parent": None,
                    "components": [
                        {"id": "vitals", "type": "demo.health", "fields": {"hp.current": 30, "hp.maximum": 30}}
                    ],
                },
            ],
        }
        dependent = {
            "format": "boba.scene.v2",
            "id": "scene.dependent",
            "base": "scene.shared_base",
            "nodes": [],
            "instances": [],
            "overrides": [],
        }
        write_scene(project, "shared_base.scene.json", shared)
        dependent_path = write_scene(project, "dependent.scene.json", dependent)
        original_dependent = dependent_path.read_bytes()
        cfg_path = project / "boba.project.json"
        cfg = json.loads(cfg_path.read_text())
        cfg["playable_scenes"] = ["scene.lantern", "scene.dependent"]
        cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
        draft = draft_begin(project)
        rc, set_resp = prop_set(
            project, draft, "r1", 0, "scene.shared_base", [], "hero", "vitals", "hp.maximum", 80
        )
        require(rc == 0 and set_resp.get("ok"), f"max edit failed: {set_resp}")
        rc, commit = request(
            project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1
        )
        require(rc == 0 and commit.get("ok") and commit["revision"] == "r2", f"max commit failed: {commit}")
        shared_path = project / "content/scenes/shared_base.scene.json"
        committed_shared = shared_path.read_bytes()
        dependent["overrides"] = [
            {
                "path": [],
                "node": "hero",
                "component": "vitals",
                "field": "hp.current",
                "value": 70,
            }
        ]
        dependent_path.write_text(json.dumps(dependent, indent=2, sort_keys=True) + "\n")
        dependent_bytes = dependent_path.read_bytes()
        state_path = project / ".boba/state.json"
        state_before = state_path.read_bytes()
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(rc != 0 and undo.get("ok") is False, f"invalid dependent undo succeeded: {undo}")
        udiag = undo["diagnostics"][0]
        require(
            udiag["code"] == "BOBA_INVARIANT"
            and udiag.get("root") == "scene.dependent"
            and udiag.get("cause", {}).get("code") == "BOBA_INVARIANT",
            f"dependent undo diagnostic mismatch: {udiag}",
        )
        require(shared_path.read_bytes() == committed_shared, "rejected undo modified shared bytes")
        require(dependent_path.read_bytes() == dependent_bytes, "rejected undo modified dependent bytes")
        require(state_path.read_bytes() == state_before, "rejected undo modified revision/history state")
        rc, inspect = request(project, "scene.inspect", {"scene": "scene.dependent"})
        hero_current = scene_field_value(inspect, [], "hero", "vitals", "hp.current")
        require(rc == 0 and hero_current == 70, "rejected undo changed runtime view")
        dependent_path.write_bytes(original_dependent)
        rc, undo2 = request(project, "history.undo", expected_revision="r2")
        require(
            rc == 0 and undo2.get("ok") and undo2["revision"] == "r3" and undo2["result"]["undone_revision"] == "r2",
            f"valid dependent undo failed: {undo2}",
        )
        shared_obj = json.loads(shared_path.read_text())
        hero_max = None
        for node in shared_obj["nodes"]:
            if node["id"] == "hero":
                for comp in node["components"]:
                    if comp["id"] == "vitals":
                        hero_max = comp["fields"]["hp.maximum"]
        require(hero_max == 50, f"valid undo did not restore shared maximum: {shared_obj}")
        require(dependent_path.read_bytes() == original_dependent, "valid undo changed unrelated dependent file")
        print("ok   - undo revalidates dependent playable roots and preserves state on rejection")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def install_unpack_identity_fixtures(project, include_conflicts):
    core = {
        "format": "boba.scene.v1",
        "id": "scene.guard_core",
        "nodes": [
            {
                "id": "core",
                "name": "Core",
                "enabled": True,
                "parent": None,
                "components": [
                    {"id": "vitals", "type": "demo.health", "fields": {"hp.current": 10, "hp.maximum": 20}}
                ],
            }
        ],
    }
    unit = {
        "format": "boba.scene.v2",
        "id": "scene.guard_unit",
        "nodes": [],
        "instances": [{"id": "inner", "parent": None, "scene": "scene.guard_core"}],
        "overrides": [],
    }
    barracks = {
        "format": "boba.scene.v2",
        "id": "scene.barracks",
        "nodes": [],
        "instances": [{"id": "guard", "parent": None, "scene": "scene.guard_unit"}],
        "overrides": [],
    }
    castle = {
        "format": "boba.scene.v2",
        "id": "scene.castle",
        "nodes": [],
        "instances": [{"id": "guard", "parent": None, "scene": "scene.guard_unit"}],
        "overrides": [],
    }
    level = {
        "format": "boba.scene.v2",
        "id": "scene.level",
        "nodes": [],
        "instances": [
            {"id": "barracks", "parent": None, "scene": "scene.barracks"},
            {"id": "castle", "parent": None, "scene": "scene.castle"},
        ],
        "overrides": [
            {
                "path": ["castle", "guard", "inner"],
                "node": "core",
                "component": "vitals",
                "field": "hp.current",
                "value": 15,
            }
        ],
    }
    write_scene(project, "guard_core.scene.json", core)
    write_scene(project, "guard_unit.scene.json", unit)
    write_scene(project, "barracks.scene.json", barracks)
    write_scene(project, "castle.scene.json", castle)
    write_scene(project, "level.scene.json", level)
    if include_conflicts:
        inherited = {
            "format": "boba.scene.v2",
            "id": "scene.level_inherited",
            "base": "scene.level",
            "nodes": [],
            "instances": [],
            "overrides": [
                {
                    "path": ["barracks", "guard", "inner"],
                    "node": "core",
                    "component": "vitals",
                    "field": "hp.current",
                    "value": 14,
                }
            ],
        }
        outer = {
            "format": "boba.scene.v2",
            "id": "scene.outer",
            "nodes": [],
            "instances": [{"id": "level", "parent": None, "scene": "scene.level"}],
            "overrides": [
                {
                    "path": ["level", "barracks", "guard", "inner"],
                    "node": "core",
                    "component": "vitals",
                    "field": "hp.current",
                    "value": 13,
                }
            ],
        }
        write_scene(project, "level_inherited.scene.json", inherited)
        write_scene(project, "outer.scene.json", outer)


def case_unpack_reference_identity():
    ws, project = fresh_project("m41-unpack-identity-ok-")
    try:
        install_unpack_identity_fixtures(project, False)
        draft = draft_begin(project)
        rc, unpack = request(
            project,
            "scene.instance.unpack",
            {"scene": "scene.barracks", "path": ["guard"]},
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(
            rc == 0 and unpack.get("ok"),
            f"unpack blocked by unrelated same-named instance: {unpack}",
        )
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(
            rc == 0
            and diff["result"]["source_changes"][0]["path"] == "content/scenes/barracks.scene.json"
            and diff["result"]["source_changes"][0]["kind"] == "scene.instance.unpack",
            f"unpack changed wrong document: {diff}",
        )
        rc, level_doc = request(project, "scene.inspect", {"scene": "scene.level"})
        require(rc == 0 and level_doc.get("ok"), f"level inspect failed: {level_doc}")
        require(
            level_doc["result"]["document"]["overrides"][0]["path"] == ["castle", "guard", "inner"],
            "unrelated castle override was rewritten",
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    ws, project = fresh_project("m41-unpack-identity-conflict-")
    try:
        install_unpack_identity_fixtures(project, True)
        draft = draft_begin(project)
        barracks_before = (project / "content/scenes/barracks.scene.json").read_bytes()
        rc, unpack = request(
            project,
            "scene.instance.unpack",
            {"scene": "scene.barracks", "path": ["guard"]},
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(
            rc != 0 and unpack.get("ok") is False,
            f"unpack accepted real nested/inherited references: {unpack}",
        )
        diag = unpack["diagnostics"][0]
        require(diag["code"] == "BOBA_OUTSIDE_REFERENCE", f"unpack conflict code mismatch: {diag}")
        conflicts = diag.get("conflicting_references", [])
        owners = {c["owner"] for c in conflicts}
        docs = {c["document"] for c in conflicts}
        require(
            "scene.level_inherited" in owners
            and "scene.outer" in owners
            and "scene.level_inherited" in diag.get("conflicting_documents", [])
            and "scene.outer" in diag.get("conflicting_documents", []),
            f"nested/inherited conflicts missing owner identity: {diag}",
        )
        require(
            all(c["resolved_path"][0] != "castle" for c in conflicts)
            and any(c["resolved_path"] == ["barracks", "guard", "inner"] for c in conflicts if c["document"] == "scene.level_inherited")
            and any(c["resolved_path"] == ["level", "barracks", "guard", "inner"] for c in conflicts if c["document"] == "scene.outer"),
            f"conflict resolved paths mismatch: {conflicts}",
        )
        require(
            "scene.level_inherited" in docs and "scene.outer" in docs,
            f"conflict docs missing: {conflicts}",
        )
        require(
            (project / "content/scenes/barracks.scene.json").read_bytes() == barracks_before,
            "rejected unpack modified source bytes",
        )
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    print("ok   - unpack conflict checks use resolved owner-qualified identity for nested and inherited references")


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    require(
        (ROOT / "examples/lantern/build/lantern-runner").exists(),
        "lantern runner missing; run tools/build.sh",
    )
    case_revert_and_masking()
    case_explicit_equal_and_idempotency()
    case_structural_identity_and_invalid()
    case_concurrent_edits()
    case_recovery()
    case_base_overlay()
    case_apply_preview()
    case_bounded_inspect()
    case_make_unique()
    case_unpack()
    case_cycles_limits_and_diagnostics()
    case_discovery_simulation()
    case_compatibility_old_stores()
    case_preview_first_override()
    case_impact_incomplete_failure()
    case_undo_revalidates_dependent_roots()
    case_unpack_reference_identity()
    print("m41 scene cases OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
