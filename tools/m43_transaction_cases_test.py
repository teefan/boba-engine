#!/usr/bin/env python3
"""M4.3 atomic authoring behavior, recovery, history and compatibility cases."""

import hashlib
import json
import os
import pathlib
import shutil
import stat
import subprocess
import tempfile
import time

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
        "MTC_BIN", str(pathlib.Path.home() / ".local/opt/mtc/0.39.1/bin/mtc")
    )
    return env


ENV = toolchain_env()


def code_of(data):
    diags = data.get("diagnostics") or []
    return diags[0].get("code") if diags else None


def msg_of(data):
    diags = data.get("diagnostics") or []
    return diags[0].get("message") if diags else ""


def raw_request(project, payload, extra_env=None, read_only=False):
    env = ENV.copy()
    if extra_env:
        env.update(extra_env)
    cmd = [str(BOBA), "request", "--project", str(project)]
    if read_only:
        cmd.append("--read-only")
    return subprocess.run(
        cmd, input=json.dumps(payload), text=True, capture_output=True, cwd=str(ROOT), env=env,
    )


def request(project, op, args=None, extra_env=None, read_only=False, **extra):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    proc = raw_request(project, payload, extra_env, read_only)
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"non-JSON {op}: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def workspace_temp(prefix, project_rel):
    (ROOT / "tmp").mkdir(exist_ok=True)
    ws = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(
        ROOT / "packages/runtime", ws / "packages/runtime",
        ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
    )
    project = ws / project_rel
    shutil.copytree(
        ROOT / project_rel, project,
        ignore=shutil.ignore_patterns(".boba", "*.tmp.*"),
    )
    return ws, project


def fresh_workshop(prefix):
    ws, project = workspace_temp(prefix, "examples/workshop")
    (project / "content/resources").mkdir(parents=True, exist_ok=True)
    for fixture in sorted((project / "m42/resources").glob("*.resource.json")):
        shutil.copy2(fixture, project / "content/resources" / fixture.name)
    for fixture in sorted((project / "m42/scenes").glob("*.scene.json")):
        shutil.copy2(fixture, project / "content/scenes" / fixture.name)
    for suffix in ("a", "b", "c"):
        scenario = {
            "format": "boba.scenario.v1", "id": f"scenario.m43_{suffix}",
            "scene": f"scene.workshop_{suffix}", "seed": 0, "tick_limit": 10,
            "actions": [{"action": "StartCraft"}, {"action": "AdvanceTick"}, {"action": "AdvanceTick"}],
        }
        (project / "content/scenarios" / f"m43_{suffix}.scenario.json").write_text(
            json.dumps(scenario, indent=2, sort_keys=True) + "\n"
        )
    cfg_path = project / "boba.project.json"
    cfg = json.loads(cfg_path.read_text())
    cfg["playable_scenes"] = ["scene.workshop", "scene.workshop_a", "scene.workshop_b", "scene.workshop_c"]
    cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
    return ws, project


def fresh_lantern(prefix):
    ws, project = workspace_temp(prefix, "examples/lantern")
    for fixture in sorted((project / "composition").glob("*.scene.json")):
        shutil.copy2(fixture, project / "content/scenes" / fixture.name)
    cfg_path = project / "boba.project.json"
    cfg = json.loads(cfg_path.read_text())
    cfg["playable_scenes"] = ["scene.lantern", "scene.arena"]
    cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
    return ws, project


def make_generic_loop_project(prefix):
    ws = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    project = ws / "project"
    (project / "content").mkdir(parents=True)
    descriptor = {
        "format": "boba.descriptor.v1",
        "compiler": {"version": "0.39.1", "commit": "test", "target": "linux-x86_64", "inspection": "fallback-descriptor"},
        "generator": {"version": "1"},
        "components": [],
        "resources": [
            {"id": "test.loop", "name": "Loop", "fields": [
                {"id": "loop.next", "name": "next", "kind": "reference", "reference_type": "test.loop", "editable": True},
                {"id": "loop.value", "name": "value", "kind": "integer", "min": 0, "max": 100, "default": 0, "editable": True},
            ]},
        ],
        "actions": [],
    }
    (project / "schemas").mkdir()
    (project / "schemas/test.descriptor.json").write_text(json.dumps(descriptor, indent=2, sort_keys=True) + "\n")
    (project / "src").mkdir()
    (project / "src/schema.mt").write_text("public struct Placeholder:\n    value: int\n")
    cfg = {
        "format": "boba.project.v1", "id": "loop_test", "name": "Loop Test",
        "descriptor": "schemas/test.descriptor.json", "analysis_entry": "src/schema.mt",
        "schema_module": "loop_test.schema", "adapter_module": "loop_test.generated_adapter",
        "metadata_source": "legacy-descriptor", "content_roots": ["content"],
        "playable_scenes": [], "startup_scene": "scene.none", "dependencies": [],
        "runner": {"binary": "build/runner", "generated_adapter": "src/generated_adapter.mt", "manifest": "generated/adapter_manifest.json"},
    }
    (project / "boba.project.json").write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
    return ws, project


def write_content(project, rel, obj):
    path = project / "content" / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(obj, str):
        path.write_text(obj)
    else:
        path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
    return path


def begin(project, revision="r1", mode=None):
    args = {"mode": mode} if mode is not None else None
    rc, resp = request(project, "draft.begin", args, expected_revision=revision)
    require(rc == 0 and resp.get("ok"), f"draft.begin failed: {resp}")
    return resp["result"]


def batch(project, draft, revision, version, operations, key=None):
    extra = {"idempotency_key": key} if key else {}
    return request(
        project, "draft.batch", {"operations": operations},
        transaction=draft, expected_revision=revision, expected_draft_version=version, **extra,
    )


def rset_op(resource, field, value):
    return {"op": "resource.field.set", "args": {"resource": resource, "field": field, "value": value}}


def pset_op(scene, path, node, component, field, value):
    return {"op": "property.set", "args": {
        "scene": scene, "path": path, "node": node, "component": component, "field": field, "value": value,
    }}


def scenario_result(project, scenario, transaction=None):
    extra = {"transaction": transaction} if transaction else {}
    rc, resp = request(project, "scenario.run", {"scenario": scenario}, **extra)
    require(rc == 0 and resp.get("ok"), f"scenario.run failed: {resp}")
    report = resp["result"]
    turns = report["turns"]
    station = [n for n in report["final_state"]["nodes"] if n["id"] == "station"][0]
    fields = {}
    for comp in station["components"]:
        fields.update(comp["fields"])
    return report, turns, fields


def legal_actions(project, scene, transaction=None):
    extra = {"transaction": transaction} if transaction else {}
    rc, resp = request(project, "runtime.legal_actions", {"scene": scene}, **extra)
    require(rc == 0 and resp.get("ok"), f"runtime.legal_actions failed: {resp}")
    return resp["result"]["actions"]


def workshop_ops():
    return [
        rset_op("recipe.plank", "recipe.wood_cost", 4),
        {"op": "resource.variant.create", "args": {
            "id": "recipe.apprentice", "base": "recipe.plank",
            "path": "content/resources/apprentice.resource.json",
            "fields": {"recipe.wood_cost": 1},
        }},
        pset_op("scene.workshop_b", [], "station", "crafting", "binding.recipe", {"$asset": "recipe.apprentice"}),
    ]


def case_workshop_atomic_story():
    ws, project = fresh_workshop("m43-workshop-")
    try:
        for suffix in ("a", "b", "c"):
            actions = legal_actions(project, f"scene.workshop_{suffix}")
            require("StartCraft" in actions, f"baseline StartCraft missing {suffix}")
            report, turns, fields = scenario_result(project, f"scenario.m43_{suffix}")
            require(all(t["accepted"] for t in turns), f"baseline rejected {suffix}")
            require(fields["inventory.planks"] == 1 and fields["inventory.wood"] == (0 if suffix == "c" else 1), f"baseline fields {suffix}: {fields}")
            if suffix == "a":
                baseline_report_id = report["id"]
        ws_paths = [
            "content/resources/recipe_plank.resource.json",
            "content/resources/apprentice.resource.json",
            "content/scenes/workshop_b.scene.json",
            "content/scenes/workshop_a.scene.json",
            "content/scenes/workshop_c.scene.json",
            "content/resources/recipe_premium.resource.json",
            "content/resources/catalog_plank_entry.resource.json",
        ]
        before = {p: (project / p).read_bytes() if (project / p).exists() else None for p in ws_paths}
        hashes = {
            "cli": sha(BOBA),
            "runner": sha(project / "build/workshop-runner"),
            "adapter": sha(project / "src/workshop/generated_adapter.mt"),
        }
        result = begin(project, "r1", "multi")
        draft = result["transaction"]
        require(result.get("mode") == "multi" and result.get("base_revision") == "r1", f"draft.begin fields mismatch: {result}")
        rc, resp = batch(project, draft, "r1", 0, workshop_ops(), key="workshop-rebalance-1")
        require(rc == 0 and resp.get("ok") and resp["draft_version"] == 1, f"workshop batch failed: {resp}")
        require(not (project / "content/resources/apprentice.resource.json").exists(), "draft created authored file before commit")
        for p in ws_paths[:1] + ws_paths[2:]:
            require((project / p).read_bytes() == before[p], f"draft changed committed file {p}")
        # Concurrent committed reader sees baseline.
        require("StartCraft" in legal_actions(project, "scene.workshop_a"), "draft leaked to committed reader")
        _, cturns, cfields = scenario_result(project, "scenario.m43_a")
        require(cturns[0]["accepted"] and cfields["inventory.wood"] == 1, "second client baseline changed")
        # Draft view and diff/validation evidence.
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff["ok"], f"draft.diff failed: {diff}")
        dres = diff["result"]
        require(dres["change_count"] == 3 and dres["changed_document_count"] == 3, f"workshop diff counts: {dres}")
        require(len(dres["documents"]) == 3 and {d["path"] for d in dres["documents"]} == {
            "content/resources/recipe_plank.resource.json",
            "content/resources/apprentice.resource.json",
            "content/scenes/workshop_b.scene.json",
        }, f"grouped diff documents mismatch: {dres.get('documents')}")
        require("indirect_effective_changes" in dres, "indirect effective consequences missing")
        rc, val = request(project, "draft.validate", transaction=draft)
        require(rc == 0 and val["ok"] and val["result"]["valid"] is True, f"workshop validate failed: {val}")
        vres = val["result"]
        require(vres.get("evidence_identity") and vres.get("coverage", {}).get("affected_playable_roots"), f"validate coverage/evidence missing: {vres}")
        # Draft gameplay table.
        require("StartCraft" not in legal_actions(project, "scene.workshop_a", draft), "draft A still allows StartCraft")
        _, aturns, afields = scenario_result(project, "scenario.m43_a", draft)
        require(not aturns[0]["accepted"] and aturns[0]["code"] == "BOBA_INSUFFICIENT_MATERIALS" and afields["inventory.wood"] == 3 and afields["inventory.planks"] == 0, f"draft A mismatch: {aturns[0]} {afields}")
        _, bturns, bfields = scenario_result(project, "scenario.m43_b", draft)
        require(all(t["accepted"] for t in bturns) and bfields["inventory.wood"] == 2 and bfields["inventory.planks"] == 1, f"draft B mismatch: {bturns} {bfields}")
        draft_b_report = None
        rc, br = request(project, "scenario.run", {"scenario": "scenario.m43_b"}, transaction=draft)
        require(rc == 0 and br["ok"], f"draft B report failed: {br}")
        draft_b_report = br["result"]["id"]
        _, cturns_d, cfields_d = scenario_result(project, "scenario.m43_c", draft)
        require(all(t["accepted"] for t in cturns_d) and cfields_d["inventory.wood"] == 0 and cfields_d["inventory.planks"] == 1, f"draft C mismatch: {cfields_d}")
        rc, com = request(
            project, "draft.commit", transaction=draft, expected_revision="r1",
            expected_draft_version=1, idempotency_key="workshop-commit-1",
        )
        require(rc == 0 and com["ok"] and com["revision"] == "r2", f"workshop commit failed: {com}")
        # Exactly three authored paths change; others retain bytes.
        after = {p: (project / p).read_bytes() if (project / p).exists() else None for p in ws_paths}
        changed_paths = [p for p in ws_paths if after[p] != before[p]]
        require(set(changed_paths) == {
            "content/resources/recipe_plank.resource.json",
            "content/resources/apprentice.resource.json",
            "content/scenes/workshop_b.scene.json",
        }, f"changed authored paths mismatch: {changed_paths}")
        for p in ("content/scenes/workshop_a.scene.json", "content/scenes/workshop_c.scene.json", "content/resources/recipe_premium.resource.json"):
            require(after[p] == before[p], f"unrelated authored file changed: {p}")
        apprentice = json.loads(after["content/resources/apprentice.resource.json"])
        require(apprentice.get("base") == "recipe.plank" and apprentice.get("id") == "recipe.apprentice" and apprentice.get("type") == "workshop.recipe_definition", f"variant document shape mismatch: {apprentice}")
        require(apprentice.get("fields") == {"recipe.wood_cost": 1}, f"variant flattened fields: {apprentice}")
        require(apprentice.get("format") == "boba.resource.v1" and set(apprentice.keys()) <= {"format", "id", "type", "base", "fields"}, f"variant extra metadata: {apprentice}")
        require(sha(BOBA) == hashes["cli"] and sha(project / "build/workshop-runner") == hashes["runner"] and sha(project / "src/workshop/generated_adapter.mt") == hashes["adapter"], "data-only commit changed executable/adapter hashes")
        rc, stale = request(project, "report.get", {"report": baseline_report_id})
        require(rc == 0 and stale["ok"] and stale["result"]["stale"] is True and "resource_changed" in stale["result"]["stale_reasons"], f"old report not stale: {stale}")
        rc, stale_draft_rep = request(project, "report.get", {"report": draft_b_report})
        require(rc == 0 and stale_draft_rep["ok"] and stale_draft_rep["result"]["stale"] is True, f"draft report not stale after commit: {stale_draft_rep}")
        # Restart after commit (fresh CLI processes).
        require("StartCraft" not in legal_actions(project, "scene.workshop_a"), "committed A allows StartCraft")
        _, aturns, afields = scenario_result(project, "scenario.m43_a")
        require(not aturns[0]["accepted"] and afields["inventory.wood"] == 3 and afields["inventory.planks"] == 0, "committed A table mismatch")
        _, bturns, bfields = scenario_result(project, "scenario.m43_b")
        require(all(t["accepted"] for t in bturns) and bfields["inventory.wood"] == 2 and bfields["inventory.planks"] == 1, "committed B table mismatch")
        _, cturns, cfields = scenario_result(project, "scenario.m43_c")
        require(all(t["accepted"] for t in cturns) and cfields["inventory.wood"] == 0 and cfields["inventory.planks"] == 1, "committed C table mismatch")
        # Undo removes created file and restores originals; restart.
        saved_after = after
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(rc == 0 and undo["ok"] and undo["revision"] == "r3", f"workshop undo failed: {undo}")
        require(not (project / "content/resources/apprentice.resource.json").exists(), "undo did not remove created file")
        for p in ("content/resources/recipe_plank.resource.json", "content/scenes/workshop_b.scene.json"):
            require((project / p).read_bytes() == before[p], f"undo did not restore {p}")
        for suffix in ("a", "b", "c"):
            _, turns, fields = scenario_result(project, f"scenario.m43_{suffix}")
            require(all(t["accepted"] for t in turns) and fields["inventory.planks"] == 1 and fields["inventory.wood"] == (0 if suffix == "c" else 1), f"undo table mismatch {suffix}")
        # Redo recreates identical ID and bytes.
        rc, redo = request(project, "history.redo", expected_revision="r3")
        require(rc == 0 and redo["ok"] and redo["revision"] == "r4", f"workshop redo failed: {redo}")
        for p in ws_paths:
            if p == "content/resources/apprentice.resource.json":
                require((project / p).exists() and (project / p).read_bytes() == saved_after[p], "redo apprentice bytes mismatch")
            elif p in ("content/resources/recipe_plank.resource.json", "content/scenes/workshop_b.scene.json"):
                require((project / p).read_bytes() == saved_after[p], f"redo bytes mismatch {p}")
        _, bturns, bfields = scenario_result(project, "scenario.m43_b")
        require(all(t["accepted"] for t in bturns) and bfields["inventory.wood"] == 2 and bfields["inventory.planks"] == 1, "redo B table mismatch")
        print("ok   - Workshop multi batch creates variant, commits atomically, restarts, undoes and redoes")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_lantern_promotion_oracle():
    ws, project = fresh_lantern("m43-lantern-")
    try:
        def inspect(scene, path, node="body", comp="vitals", field="hp.current", tx=None):
            extra = {"transaction": tx} if tx else {}
            rc, resp = request(project, "property.inspect", {
                "scene": scene, "path": path, "node": node, "component": comp, "field": field,
            }, **extra)
            require(rc == 0 and resp["ok"], f"property.inspect failed: {resp}")
            return resp["result"]["value"], [(l["owner"], l["value"]) for l in resp["result"]["provenance"]]
        require(inspect("scene.arena", ["west", "guard"])[0] == 35, "west baseline mismatch")
        require(inspect("scene.arena", ["east", "guard"])[0] == 45, "east baseline mismatch")
        require(inspect("scene.target", [])[0] == 20, "target baseline mismatch")
        paths_before = {p: (project / p).read_bytes() for p in (
            "content/scenes/arena.scene.json", "content/scenes/veteran.scene.json",
            "content/scenes/target.scene.json", "content/scenes/group.scene.json",
        )}
        rc, pv = request(project, "scene.override.apply_preview", {
            "scene": "scene.arena", "path": ["east", "guard"], "node": "body",
            "component": "vitals", "field": "hp.current", "value": 45,
            "target_document": "scene.veteran",
        })
        require(rc == 0 and pv["ok"], f"preview failed: {pv}")
        pres = pv["result"]
        require(pres["preview_only"] is True and pres["applied"] is False, "preview claimed apply")
        require(pres["destination_assignment"]["owner"] == "scene.veteran" and pres["destination_assignment"]["value"] == 35 and pres["destination_assignment"]["path"] == [], f"destination_assignment mismatch: {pres}")
        require(pres["source_override_to_remove"]["owner"] == "scene.arena" and pres["source_override_to_remove"]["value"] == 45 and pres["source_override_to_remove"]["path"] == ["east", "guard"], f"source_override_to_remove mismatch: {pres}")
        require(pres["override_to_remove"]["value"] == 35 and pres.get("compound_preview", {}).get("predicted_complete") is True, f"legacy/compound preview mismatch: {pres}")
        for p, content in paths_before.items():
            require((project / p).read_bytes() == content, f"preview wrote {p}")
        result = begin(project, "r1", "multi")
        draft = result["transaction"]
        apply_args = {
            "scene": "scene.arena", "path": ["east", "guard"], "node": "body",
            "component": "vitals", "field": "hp.current", "target_document": "scene.veteran",
        }
        # Rejections before valid apply.
        rc, miss = batch(project, draft, "r1", 0, [{"op": "scene.override.apply", "args": {**apply_args, "path": ["west", "guard"]}}])
        require(rc != 0 and code_of(miss) == "BOBA_OVERRIDE_NOT_FOUND", f"missing override apply not rejected: {miss}")
        rc, wrong_target = batch(project, draft, "r1", 0, [{"op": "scene.override.apply", "args": {**apply_args, "target_document": "scene.group"}}])
        require(rc != 0 and code_of(wrong_target) == "BOBA_MISSING_TARGET", f"unrelated target accepted: {wrong_target}")
        rc, stale_value = batch(project, draft, "r1", 0, [{"op": "scene.override.apply", "args": {**apply_args, "value": 40}}])
        require(rc != 0 and code_of(stale_value) == "BOBA_STALE_VALUE", f"stale preview value accepted: {stale_value}")
        rc, same_target = batch(project, draft, "r1", 0, [{"op": "scene.override.apply", "args": {**apply_args, "target_document": "scene.arena"}}])
        require(rc != 0 and code_of(same_target) == "BOBA_DOCUMENT_FIELD", f"same target accepted: {same_target}")
        # Valid promotion.
        rc, resp = batch(project, draft, "r1", 0, [{"op": "scene.override.apply", "args": apply_args}])
        require(rc == 0 and resp["ok"] and resp["draft_version"] == 1, f"promotion batch failed: {resp}")
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff["ok"], f"promotion diff failed: {diff}")
        dd = diff["result"]
        require(dd["change_count"] == 2 and dd["changed_document_count"] == 2, f"promotion diff counts mismatch: {dd}")
        require({c["path"] for c in dd["source_changes"]} == {"content/scenes/arena.scene.json", "content/scenes/veteran.scene.json"}, f"promotion diff paths mismatch: {dd}")
        require(inspect("scene.arena", ["west", "guard"], tx=draft)[0] == 45, "draft west not 45")
        require(inspect("scene.arena", ["east", "guard"], tx=draft) == (45, [("scene.target", 20), ("scene.veteran", 45)]), f"draft east provenance mismatch: {inspect('scene.arena', ['east', 'guard'], tx=draft)}")
        require(inspect("scene.target", [], tx=draft)[0] == 20, "draft target changed")
        rc, val = request(project, "draft.validate", transaction=draft)
        require(rc == 0 and val["ok"] and val["result"]["valid"] is True, f"promotion validate failed: {val}")
        rc, com = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and com["ok"] and com["revision"] == "r2", f"promotion commit failed: {com}")
        require(inspect("scene.arena", ["west", "guard"])[0] == 45 and inspect("scene.arena", ["east", "guard"]) == (45, [("scene.target", 20), ("scene.veteran", 45)]), "committed promotion values/provenance mismatch")
        require(inspect("scene.target", [])[0] == 20, "committed target changed")
        veteran_json = json.loads((project / "content/scenes/veteran.scene.json").read_text())
        require(veteran_json["overrides"][0]["value"] == 45, "veteran override not 45")
        arena_json = json.loads((project / "content/scenes/arena.scene.json").read_text())
        require(arena_json["overrides"] == [], "arena override not removed")
        require(inspect("scene.arena", ["east", "guard"])[1] == [("scene.target", 20), ("scene.veteran", 45)], "east retained arena layer")
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(rc == 0 and undo["ok"] and undo["revision"] == "r3", f"promotion undo failed: {undo}")
        require(inspect("scene.arena", ["west", "guard"])[0] == 35 and inspect("scene.arena", ["east", "guard"]) == (45, [("scene.target", 20), ("scene.veteran", 35), ("scene.arena", 45)]), "undo provenance/values mismatch")
        require(inspect("scene.target", [])[0] == 20, "undo target changed")
        for p, content in paths_before.items():
            require((project / p).read_bytes() == content, f"undo did not restore {p}")
        rc, redo = request(project, "history.redo", expected_revision="r3")
        require(rc == 0 and redo["ok"] and redo["revision"] == "r4", f"promotion redo failed: {redo}")
        require(inspect("scene.arena", ["west", "guard"])[0] == 45 and inspect("scene.arena", ["east", "guard"])[0] == 45, "redo values mismatch")
        require(inspect("scene.arena", ["east", "guard"])[1] == [("scene.target", 20), ("scene.veteran", 45)], "redo provenance mismatch")
        print("ok   - Lantern override promotion preview, draft, commit, provenance, undo and redo")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_batch_failure_validation_and_new_operations():
    ws, project = fresh_workshop("m43-batchfail-")
    try:
        draft = begin(project, "r1", "multi")["transaction"]
        rc, first = batch(project, draft, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)])
        require(rc == 0 and first["ok"] and first["draft_version"] == 1, f"setup batch failed: {first}")
        draft_bytes = (project / ".boba/drafts.json").read_bytes()
        state_bytes = (project / ".boba/state.json").read_bytes() if (project / ".boba/state.json").exists() else b""
        # Invalid first child.
        rc, bad_first = batch(project, draft, "r1", 1, [
            rset_op("recipe.plank", "recipe.wood_cost", 99),
            rset_op("recipe.plank", "recipe.duration_ticks", 3),
        ])
        diag = bad_first["diagnostics"][0]
        require(rc == 1 and code_of(bad_first) == "BOBA_RANGE" and diag["operation_index"] == 0 and diag["operation"] == "resource.field.set" and diag["address"].get("resource") == "recipe.plank" and diag["address"].get("field") == "recipe.wood_cost", f"invalid first child diagnostics mismatch: {bad_first}")
        require((project / ".boba/drafts.json").read_bytes() == draft_bytes, "failed first child changed draft bytes")
        # Invalid middle child (read-only inline recipe field); first child edit must not survive.
        rc, bad_mid = batch(project, draft, "r1", 1, [
            rset_op("recipe.plank", "recipe.wood_cost", 5),
            pset_op("scene.workshop", [], "station", "recipe", "recipe.wood_cost", 5),
            rset_op("recipe.plank", "recipe.wood_cost", 6),
        ])
        diag = bad_mid["diagnostics"][0]
        require(rc == 1 and code_of(bad_mid) == "BOBA_READ_ONLY_FIELD" and diag["operation_index"] == 1 and diag["operation"] == "property.set" and diag["address"].get("scene") == "scene.workshop" and diag["cause"]["code"] == "BOBA_READ_ONLY_FIELD", f"invalid middle child diagnostics mismatch: {bad_mid}")
        require((project / ".boba/drafts.json").read_bytes() == draft_bytes, "failed middle child changed draft bytes")
        # Invalid last child (malformed traversal destination path).
        rc, bad_last = batch(project, draft, "r1", 1, [
            rset_op("recipe.plank", "recipe.wood_cost", 5),
            {"op": "resource.variant.create", "args": {
                "id": "recipe.badpath", "base": "recipe.plank",
                "path": "content/resources/../escape.resource.json", "fields": {},
            }},
        ])
        diag = bad_last["diagnostics"][0]
        require(rc == 1 and code_of(bad_last) in ("BOBA_PATH", "BOBA_CHILD_OP_FORBIDDEN") and diag["operation_index"] == 1 and diag["operation"] == "resource.variant.create" and diag["address"].get("resource") == "recipe.badpath", f"invalid last child diagnostics mismatch: {bad_last}")
        require(not (project / "content/escape.resource.json").exists() and (project / ".boba/drafts.json").read_bytes() == draft_bytes, "failed last child left files/changed draft")
        if state_bytes:
            require((project / ".boba/state.json").read_bytes() == state_bytes, "failed batch changed state")
        # Existing edit survives failed batches.
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff["result"]["change_count"] == 1 and diff["result"]["changes"][0]["after"] == 4, f"existing draft edit lost after failed batches: {diff}")
        # No-op batch and coalesced writes restore no net change.
        draft2 = begin(project, "r1", "multi")["transaction"]
        rc, noop = batch(project, draft2, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 2)])
        require(rc == 0 and noop["ok"] and noop["result"]["changed"] is False and noop["draft_version"] == 0, f"no-op batch mismatch: {noop}")
        rc, coalesce = batch(project, draft2, "r1", 0, [
            rset_op("recipe.plank", "recipe.wood_cost", 4),
            rset_op("recipe.plank", "recipe.wood_cost", 2),
        ])
        require(rc == 0 and coalesce["ok"] and coalesce["result"]["changed"] is False and coalesce["draft_version"] == 0, f"coalesced restore mismatch: {coalesce}")
        # Retry identical batch returns original result; different payload under same key conflicts.
        draft3 = begin(project, "r1", "multi")["transaction"]
        rc, keyed = batch(project, draft3, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)], key="batch-key-1")
        require(rc == 0 and keyed["ok"], f"keyed batch failed: {keyed}")
        rc, again = batch(project, draft3, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)], key="batch-key-1")
        require(rc == 0 and again["ok"] and again["result"] == keyed["result"], f"batch retry mismatch: {again}")
        rc, conflict = batch(project, draft3, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 5)], key="batch-key-1")
        require(rc == 1 and code_of(conflict) == "BOBA_IDEMPOTENCY_CONFLICT", f"batch key conflict missing: {conflict}")
        # Resource create, duplicate, variant and scene variant.
        draft4 = begin(project, "r1", "multi")["transaction"]
        ops = [
            {"op": "resource.create", "args": {
                "id": "recipe.basic", "type": "workshop.recipe_definition",
                "path": "content/resources/basic.resource.json",
                "fields": {"recipe.wood_cost": 2, "recipe.duration_ticks": 1, "recipe.output_planks": 2},
            }},
            {"op": "resource.duplicate", "args": {
                "source": "recipe.plank", "id": "recipe.copy", "path": "content/resources/copy.resource.json",
            }},
            {"op": "resource.variant.create", "args": {
                "id": "recipe.copy_variant", "base": "recipe.copy",
                "path": "content/resources/copy_variant.resource.json",
                "fields": {"recipe.wood_cost": 1},
            }},
            {"op": "scene.variant.create", "args": {
                "id": "scene.workshop_b_variant", "base": "scene.workshop_b",
                "path": "content/scenes/workshop_b_variant.scene.json",
                "overrides": [{"path": [], "node": "station", "component": "crafting", "field": "binding.recipe", "value": {"$asset": "recipe.copy_variant"}}],
            }},
        ]
        rc, created = batch(project, draft4, "r1", 0, ops)
        require(rc == 0 and created["ok"] and created["draft_version"] == 1, f"creation batch failed: {created}")
        rc, val = request(project, "draft.validate", transaction=draft4)
        require(rc == 0 and val["ok"] and val["result"]["valid"] is True, f"creation validation failed: {val}")
        rc, com = request(project, "draft.commit", transaction=draft4, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and com["ok"] and com["revision"] == "r2", f"creation commit failed: {com}")
        # Duplicate is independent and preserves references; variant links and inherits.
        copy_path = project / "content/resources/copy.resource.json"
        copy_obj = json.loads(copy_path.read_text())
        require("base" not in copy_obj and copy_obj["fields"]["recipe.wood_cost"] == 2, f"duplicate flattened/incorrect: {copy_obj}")
        rc, set_orig = request(project, "resource.inspect", {"resource": "recipe.copy_variant"})
        require(set_orig["ok"] and set_orig["result"]["resolved"]["fields"]["recipe.wood_cost"] == 1 and set_orig["result"]["resolved"]["fields"]["recipe.duration_ticks"] == 2, f"variant inheritance mismatch: {set_orig}")
        rc, sc = request(project, "scene.inspect", {"scene": "scene.workshop_b_variant"})
        require(sc["ok"], f"scene variant inspect failed: {sc}")
        # Duplicate/rejections for bad destination/type/cycles.
        draft5 = begin(project, "r2", "multi")["transaction"]
        bad_creations = [
            ([{"op": "resource.create", "args": {"id": "recipe.basic", "type": "workshop.recipe_definition", "path": "content/resources/dup.resource.json", "fields": {}}}], "BOBA_DUPLICATE_ID"),
            ([{"op": "resource.create", "args": {"id": "recipe.nope", "type": "missing.type", "path": "content/resources/nope.resource.json", "fields": {}}}], "BOBA_RESOURCE_TYPE"),
            ([{"op": "resource.variant.create", "args": {"id": "recipe.self", "base": "recipe.self", "path": "content/resources/self.resource.json", "fields": {}}}], "BOBA_RESOURCE_CYCLE"),
            ([{"op": "scene.variant.create", "args": {"id": "scene.badbase", "base": "scene.nope", "path": "content/scenes/badbase.scene.json", "overrides": []}}], "BOBA_MISSING_REFERENCE"),
            ([{"op": "resource.create", "args": {"id": "recipe.abs", "type": "workshop.recipe_definition", "path": "/tmp/abs.resource.json", "fields": {}}}], "BOBA_PATH"),
            ([{"op": "resource.create", "args": {"id": "recipe.suffix", "type": "workshop.recipe_definition", "path": "content/resources/wrong.json", "fields": {}}}], "BOBA_DOCUMENT_FIELD"),
            ([{"op": "resource.create", "args": {"id": "recipe.outside", "type": "workshop.recipe_definition", "path": "docs/outside.resource.json", "fields": {}}}], "BOBA_PATH"),
            ([{"op": "resource.create", "args": {"id": "recipe.collide", "type": "workshop.recipe_definition", "path": "content/resources/recipe_plank.resource.json", "fields": {}}}], "BOBA_DUPLICATE_ID"),
        ]
        for ops_bad, expected in bad_creations:
            rc, resp_bad = batch(project, draft5, "r2", 0, ops_bad)
            require(rc == 1 and code_of(resp_bad) == expected, f"bad creation expected {expected}: {resp_bad}")
        require(not list((project / "content").rglob("*nope.resource.json"))
                and not (project / "content/resources/self.resource.json").exists(), "bad creations wrote files")
        # Symlink escape outside content root is rejected.
        outside = ws / "outside-dir"
        outside.mkdir(exist_ok=True)
        link = project / "content/link_out"
        try:
            link.symlink_to(outside)
        except FileExistsError:
            pass
        if link.is_symlink():
            rc, sym = batch(project, draft5, "r2", 0, [
                {"op": "resource.create", "args": {"id": "recipe.escape", "type": "workshop.recipe_definition", "path": "content/link_out/escape.resource.json", "fields": {}}},
            ])
            require(rc == 1 and code_of(sym) == "BOBA_PATH", f"symlink escape not rejected: {sym}")
        # Explicit equal override remains a meaningful authored change on a v2 scene.
        ws2, project2 = fresh_workshop("m43-equal-override-")
        try:
            d_eq = begin(project2, "r1", "multi")["transaction"]
            rc, v2 = batch(project2, d_eq, "r1", 0, [
                {"op": "scene.variant.create", "args": {
                    "id": "scene.v2test", "base": "scene.workshop_b",
                    "path": "content/scenes/v2test.scene.json", "overrides": [],
                }},
            ])
            require(rc == 0 and v2["ok"], f"v2 scene creation failed: {v2}")
            rc, cv = request(project2, "draft.commit", transaction=d_eq, expected_revision="r1", expected_draft_version=1)
            require(rc == 0 and cv["ok"] and cv["revision"] == "r2", f"v2 scene commit failed: {cv}")
            d_eq2 = begin(project2, "r2", "multi")["transaction"]
            rc, eq = batch(project2, d_eq2, "r2", 0, [
                pset_op("scene.v2test", [], "station", "crafting", "binding.recipe", {"$asset": "recipe.plank"}),
            ])
            require(rc == 0 and eq["ok"] and eq["result"]["changed"] is True and eq["draft_version"] == 1, f"explicit equal override not meaningful: {eq}")
            rc, diff_eq = request(project2, "draft.diff", transaction=d_eq2)
            require(rc == 0 and diff_eq["result"]["source_changes"][0]["kind"] == "property.set" and diff_eq["result"]["source_changes"][0]["after"] == {"$asset": "recipe.plank"}, f"explicit equal override diff missing: {diff_eq}")
        finally:
            shutil.rmtree(ws2, ignore_errors=True)
        print("ok   - batch failures stay atomic with precise diagnostics; no-op, retry, create, duplicate and variant operations work")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_final_cycle_and_batch_limits():
    ws, project = fresh_workshop("m43-limits-")
    try:
        draft = begin(project, "r1", "multi")["transaction"]
        draft_bytes = (project / ".boba/drafts.json").read_bytes()
        # Nested/forbidden/unknown operations are rejected with unchanged draft.
        forbidden = [
            ([{"op": "draft.batch", "args": {"operations": []}}], "BOBA_CHILD_OP_FORBIDDEN"),
            ([{"op": "draft.commit", "args": {}}], "BOBA_CHILD_OP_FORBIDDEN"),
            ([{"op": "history.undo", "args": {}}], "BOBA_CHILD_OP_FORBIDDEN"),
            ([{"op": "history.redo", "args": {}}], "BOBA_CHILD_OP_FORBIDDEN"),
            ([{"op": "runtime.replay", "args": {}}], "BOBA_CHILD_OP_FORBIDDEN"),
            ([{"op": "scenario.run", "args": {}}], "BOBA_CHILD_OP_FORBIDDEN"),
            ([{"op": "resource.list", "args": {}}], "BOBA_CHILD_OP_FORBIDDEN"),
            ([{"op": "unknown.op", "args": {}}], "BOBA_UNKNOWN_OP"),
            ([], "BOBA_MALFORMED"),
        ]
        for ops_bad, expected in forbidden:
            rc, f = batch(project, draft, "r1", 0, ops_bad)
            require(rc == 1 and code_of(f) == expected, f"forbidden batch expected {expected}: {f}")
            require(project.joinpath(".boba/drafts.json").read_bytes() == draft_bytes, "forbidden batch changed draft")
        # Old single mode draft rejects batch and new ops.
        single = begin(project, "r1")["transaction"]
        rc, single_mode = request(project, "draft.begin", {"mode": "bogus"}, expected_revision="r1")
        require(rc == 1 and code_of(single_mode) == "BOBA_DOCUMENT_FIELD", f"unknown mode accepted: {single_mode}")
        rc, rejected_batch = batch(project, single, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)])
        require(rc == 1 and code_of(rejected_batch) == "BOBA_DRAFT_MODE_REQUIRED", f"single mode batch accepted: {rejected_batch}")
        rc, rejected_create = request(project, "resource.create", {"id": "recipe.newx", "type": "workshop.recipe_definition", "path": "content/resources/newx.resource.json", "fields": {}}, transaction=single, expected_revision="r1", expected_draft_version=0)
        require(rc == 1 and code_of(rejected_create) == "BOBA_DRAFT_MODE_REQUIRED", f"single mode create accepted: {rejected_create}")
        rc, rejected_over = request(project, "scene.override.apply", {"scene": "scene.workshop_b", "path": [], "node": "station", "component": "crafting", "field": "binding.recipe", "target_document": "scene.workshop_a"}, transaction=single, expected_revision="r1", expected_draft_version=0)
        require(rc == 1 and code_of(rejected_over) == "BOBA_DRAFT_MODE_REQUIRED", f"single mode override apply accepted: {rejected_over}")
        # Read-only observe grant cannot edit/commit.
        rc, ro_batch = request(project, "draft.batch", {"operations": [rset_op("recipe.plank", "recipe.wood_cost", 4)]}, read_only=True, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 1 and code_of(ro_batch) == "BOBA_CAPABILITY", f"read-only batch accepted: {ro_batch}")
        rc, ro_begin = request(project, "draft.begin", {"mode": "multi"}, read_only=True, expected_revision="r1")
        require(rc == 1 and code_of(ro_begin) == "BOBA_CAPABILITY", f"read-only begin accepted: {ro_begin}")
        rc, ro_commit = request(project, "draft.commit", read_only=True, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 1 and code_of(ro_commit) == "BOBA_CAPABILITY", f"read-only commit accepted: {ro_commit}")
        # Observe/preview paths work while game runner is hidden; batch edit never executes gameplay.
        runner = project / "build/workshop-runner"
        hidden = project / "build/workshop-runner.hidden"
        runner.rename(hidden)
        try:
            rc, before_hidden = batch(project, draft, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)])
            require(rc == 0 and before_hidden["ok"], f"batch required runner: {before_hidden}")
            rc, inspect = request(project, "resource.inspect", {"resource": "recipe.plank"}, transaction=draft)
            require(rc == 0 and inspect["ok"] and inspect["result"]["resolved"]["fields"]["recipe.wood_cost"] == 4, f"inspect failed runner disabled: {inspect}")
        finally:
            hidden.rename(runner)
        # Capabilities registry advertises commit only for commit operations, edit for batch/children.
        rc, caps = request(project, "capabilities")
        ops = {o["id"]: o for o in caps["result"]["operations"]}
        require(ops["draft.batch"]["capability"] == "edit" and ops["draft.commit"]["capability"] == "commit", "capability registry mismatch")
        require(ops["history.redo"]["capability"] == "commit" and ops["resource.variant.create"]["capability"] == "edit", "new operation capability mismatch")
        print("ok   - final-state validation path, modes, permissions and batch allowlist enforced")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def commit_batch(project, revision, operations, mode="multi", key=None, version=0):
    draft = begin(project, revision, mode)["transaction"]
    rc, resp = batch(project, draft, revision, version, operations)
    require(rc == 0 and resp.get("ok"), f"setup batch failed: {resp}")
    rc, val = request(project, "draft.validate", transaction=draft)
    require(rc == 0 and val["ok"] and val["result"]["valid"], f"setup validate failed: {val}")
    extra = {"idempotency_key": key} if key else {}
    rc, com = request(
        project, "draft.commit", transaction=draft, expected_revision=revision,
        expected_draft_version=draft_version(project, draft), **extra,
    )
    require(rc == 0 and com["ok"], f"setup commit failed: {com}")
    return com


def draft_version(project, draft):
    drafts = json.loads((project / ".boba/drafts.json").read_text())
    for d in drafts["drafts"]:
        if d["id"] == draft:
            return d["version"]
    raise AssertionError(f"draft missing {draft}")


def case_retries_conflicts_and_stale_inputs():
    ws, project = fresh_workshop("m43-retry-")
    try:
        draft = begin(project, "r1", "multi")["transaction"]
        rc, b1 = batch(project, draft, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)], key="batch-retry-1")
        require(rc == 0 and b1["ok"] and b1["draft_version"] == 1, f"batch failed: {b1}")
        rc, b2 = batch(project, draft, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)], key="batch-retry-1")
        require(rc == 0 and b2["ok"] and b2["result"] == b1["result"] and b2["draft_version"] == 1, f"batch retry mismatch: {b2}")
        rc, bconf = batch(project, draft, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 5)], key="batch-retry-1")
        require(rc == 1 and code_of(bconf) == "BOBA_IDEMPOTENCY_CONFLICT", f"batch retry conflict missing: {bconf}")
        rc, c1 = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1, idempotency_key="commit-retry-1")
        require(rc == 0 and c1["ok"] and c1["revision"] == "r2", f"commit failed: {c1}")
        rc, c2 = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1, idempotency_key="commit-retry-1")
        require(rc == 0 and c2["ok"] and c2["result"] == c1["result"], f"commit retry mismatch: {c2}")
        rc, cconf = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=0, idempotency_key="commit-retry-1")
        require(rc == 1 and code_of(cconf) == "BOBA_IDEMPOTENCY_CONFLICT", f"commit retry conflict missing: {cconf}")
        rc, u1 = request(project, "history.undo", expected_revision="r2", idempotency_key="undo-retry-1")
        require(rc == 0 and u1["ok"] and u1["revision"] == "r3", f"undo failed: {u1}")
        rc, u2 = request(project, "history.undo", expected_revision="r2", idempotency_key="undo-retry-1")
        require(rc == 0 and u2["ok"] and u2["result"] == u1["result"] and u2["revision"] == "r3", f"undo retry mismatch: {u2}")
        rc, uconf = request(project, "history.undo", expected_revision="r3", idempotency_key="undo-retry-1")
        require(rc == 1 and code_of(uconf) == "BOBA_IDEMPOTENCY_CONFLICT", f"undo key conflict missing: {uconf}")
        rc, r1 = request(project, "history.redo", expected_revision="r3", idempotency_key="redo-retry-1")
        require(rc == 0 and r1["ok"] and r1["revision"] == "r4", f"redo failed: {r1}")
        rc, r2 = request(project, "history.redo", expected_revision="r3", idempotency_key="redo-retry-1")
        require(rc == 0 and r2["ok"] and r2["result"] == r1["result"] and r2["revision"] == "r4", f"redo retry mismatch: {r2}")
        rc, rconf = request(project, "history.redo", expected_revision="r4", idempotency_key="redo-retry-1")
        require(rc == 1 and code_of(rconf) == "BOBA_IDEMPOTENCY_CONFLICT", f"redo key conflict missing: {rconf}")
        state = json.loads((project / ".boba/state.json").read_text())
        require(state["revision"] == "r4" and len(state["history"]) == 3, f"retry duplicated history: {state['history']}")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Competing drafts and external changes.
    for kind, expected in [
        ("competing", "BOBA_STALE_REVISION"),
        ("own", "BOBA_CONFLICT"),
        ("dependency", "BOBA_STALE_DEPENDENCY"),
        ("added_resource", "BOBA_STALE_DEPENDENCY"),
        ("added_scene", "BOBA_STALE_DEPENDENCY"),
        ("scenario_change", "BOBA_STALE_DEPENDENCY"),
        ("destination_collision", "BOBA_CONFLICT"),
    ]:
        ws2, project2 = fresh_workshop(f"m43-conflict-{kind}-")
        try:
            draft_a = begin(project2, "r1", "multi")["transaction"]
            rc, ba = batch(project2, draft_a, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 4)])
            require(rc == 0 and ba["ok"], f"{kind}: setup batch failed: {ba}")
            if kind == "competing":
                draft_b = begin(project2, "r1", "multi")["transaction"]
                rc, bb = batch(project2, draft_b, "r1", 0, [rset_op("recipe.plank", "recipe.wood_cost", 5)])
                require(rc == 0 and bb["ok"], "competing setup failed")
                rc, ca = request(project2, "draft.commit", transaction=draft_a, expected_revision="r1", expected_draft_version=1)
                require(rc == 0 and ca["ok"] and ca["revision"] == "r2", "competing first commit failed")
                state_before = (project2 / ".boba/state.json").read_bytes()
                rc, cb = request(project2, "draft.commit", transaction=draft_b, expected_revision="r1", expected_draft_version=1)
                require(rc == 1 and code_of(cb) == expected, f"competing expected {expected}: {cb}")
                require((project2 / ".boba/state.json").read_bytes() == state_before, "competing commit changed state")
                continue
            if kind == "destination_collision":
                # Use a create op so we can collide its new destination after batch.
                draft_c = begin(project2, "r1", "multi")["transaction"]
                rc, bc = batch(project2, draft_c, "r1", 0, [{
                    "op": "resource.variant.create", "args": {
                        "id": "recipe.collide", "base": "recipe.plank",
                        "path": "content/resources/collide.resource.json", "fields": {"recipe.wood_cost": 1},
                    },
                }])
                require(rc == 0 and bc["ok"], f"collision setup batch failed: {bc}")
                (project2 / "content/resources/collide.resource.json").write_text(json.dumps({
                    "format": "boba.resource.v1", "id": "recipe.external_collision",
                    "type": "workshop.recipe_definition", "fields": {"recipe.wood_cost": 2, "recipe.duration_ticks": 2, "recipe.output_planks": 1},
                }, indent=2, sort_keys=True) + "\n")
                state_before = (project2 / ".boba/state.json").read_bytes() if (project2 / ".boba/state.json").exists() else b""
                rc, cc = request(project2, "draft.commit", transaction=draft_c, expected_revision="r1", expected_draft_version=1)
                require(rc == 1 and code_of(cc) == expected, f"collision expected {expected}: {cc}")
                require("recipe.external_collision" in (project2 / "content/resources/collide.resource.json").read_text(), "collision overwrote external file")
                require((project2 / ".boba/state.json").read_bytes() == state_before, "collision commit changed state")
                continue
            if kind == "scenario_change":
                rc, val = request(project2, "draft.validate", transaction=draft_a)
                require(rc == 0 and val["ok"] and val["result"]["valid"], "scenario stale setup validate failed")
                scen = project2 / "content/scenarios/m43_a.scenario.json"
                obj = json.loads(scen.read_text())
                obj["seed"] = 9
                scen.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
            elif kind == "own":
                plank = project2 / "content/resources/recipe_plank.resource.json"
                obj = json.loads(plank.read_text())
                obj["fields"]["recipe.output_planks"] = 2
                plank.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
            elif kind == "dependency":
                prem = project2 / "content/resources/recipe_premium.resource.json"
                obj = json.loads(prem.read_text())
                obj["fields"]["recipe.wood_cost"] = 5
                prem.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
            elif kind == "added_resource":
                write_content(project2, "resources/extra_catalog.resource.json", {
                    "format": "boba.resource.v1", "id": "catalog.extra", "type": "workshop.catalog_entry",
                    "fields": {"catalog.recipe": {"$asset": "recipe.plank"}},
                })
            elif kind == "added_scene":
                write_content(project2, "scenes/extra_consumer.scene.json", {
                    "format": "boba.scene.v1", "id": "scene.extra_consumer",
                    "nodes": [{"id": "station", "name": "Station", "enabled": True, "parent": None, "components": [
                        {"id": "crafting", "type": "workshop.recipe_binding", "fields": {"binding.recipe": {"$asset": "recipe.plank"}}},
                    ]}],
                })
            state_before = (project2 / ".boba/state.json").read_bytes() if (project2 / ".boba/state.json").exists() else b""
            rc, cc = request(project2, "draft.commit", transaction=draft_a, expected_revision="r1", expected_draft_version=1)
            require(rc == 1 and code_of(cc) == expected, f"{kind} expected {expected}: {cc}")
            if state_before:
                require((project2 / ".boba/state.json").read_bytes() == state_before, f"{kind} changed state on rejection")
            rc, insp = request(project2, "resource.inspect", {"resource": "recipe.plank"})
            require(insp["ok"] and insp["result"]["resolved"]["fields"]["recipe.wood_cost"] == 2, f"{kind} partially committed")
        finally:
            shutil.rmtree(ws2, ignore_errors=True)
    print("ok   - batch/commit/undo/redo retries are idempotent; conflicts and stale inputs stay atomic")


def case_undo_redo_history_and_external_edits():
    ws, project = fresh_workshop("m43-history-")
    try:
        r2 = commit_batch(project, "r1", [rset_op("recipe.plank", "recipe.wood_cost", 4)])["revision"]
        r3 = commit_batch(project, r2, [rset_op("recipe.plank", "recipe.duration_ticks", 3)])["revision"]
        require(r2 == "r2" and r3 == "r3", "history setup revisions mismatch")
        rc, u1 = request(project, "history.undo", expected_revision=r3)
        require(rc == 0 and u1["ok"] and u1["revision"] == "r4", f"undo B failed: {u1}")
        rc, u2 = request(project, "history.undo", expected_revision="r4")
        require(rc == 0 and u2["ok"] and u2["revision"] == "r5", f"undo A failed: {u2}")
        rc, r1 = request(project, "history.redo", expected_revision="r5")
        require(rc == 0 and r1["ok"] and r1["revision"] == "r6", f"redo A failed: {r1}")
        rc, r2r = request(project, "history.redo", expected_revision="r6")
        require(rc == 0 and r2r["ok"] and r2r["revision"] == "r7", f"redo B failed: {r2r}")
        state = json.loads((project / ".boba/state.json").read_text())
        require([h["revision"] for h in state["history"]] == ["r2", "r3", "r4", "r5", "r6", "r7"], "history revisions not monotonic")
        require([h["kind"] for h in state["history"]] == ["commit", "commit", "undo", "undo", "redo", "redo"], "history kinds mismatch")
        # Failed commit and discarded draft must not clear the redo branch.
        rc, u3 = request(project, "history.undo", expected_revision="r7")
        require(rc == 0 and u3["ok"] and u3["revision"] == "r8", f"undo B2 failed: {u3}")
        d_discard = begin(project, "r8", "multi")["transaction"]
        rc, b_discard = batch(project, d_discard, "r8", 0, [rset_op("recipe.plank", "recipe.wood_cost", 6)])
        require(rc == 0 and b_discard["ok"], "discard setup batch failed")
        rc, disc = request(project, "draft.discard", transaction=d_discard, expected_draft_version=1)
        require(rc == 0 and disc["ok"], "discard failed")
        rc, empty = request(project, "draft.begin", {"mode": "multi"}, expected_revision="r8")
        d_empty = empty["result"]["transaction"]
        rc, fail_empty = request(project, "draft.commit", transaction=d_empty, expected_revision="r8", expected_draft_version=0)
        require(rc == 1 and code_of(fail_empty) == "BOBA_EMPTY_TRANSACTION", "empty commit not rejected")
        rc, redo_b = request(project, "history.redo", expected_revision="r8")
        require(rc == 0 and redo_b["ok"] and redo_b["revision"] == "r9", f"redo after discard/failed commit failed: {redo_b}")
        rc, dur = request(project, "resource.inspect", {"resource": "recipe.plank"})
        require(dur["result"]["resolved"]["fields"]["recipe.duration_ticks"] == 3, "redo did not restore duration")
        # New normal commit clears redo branch.
        rc, u4 = request(project, "history.undo", expected_revision="r9")
        require(rc == 0 and u4["ok"] and u4["revision"] == "r10", "undo before branch clear failed")
        r11 = commit_batch(project, "r10", [rset_op("recipe.plank", "recipe.wood_cost", 7)])["revision"]
        require(r11 == "r11", "branch clear commit revision mismatch")
        rc, cleared = request(project, "history.redo", expected_revision=r11)
        require(rc == 1 and code_of(cleared) == "BOBA_NOTHING_TO_REDO", f"redo branch not cleared by commit: {cleared}")
        # Retry of a keyed undo must not undo the next transaction.
        r12 = commit_batch(project, r11, [rset_op("recipe.plank", "recipe.duration_ticks", 4)])["revision"]
        rc, uk = request(project, "history.undo", expected_revision=r12, idempotency_key="undo-once")
        require(rc == 0 and uk["ok"] and uk["revision"] == "r13", f"keyed undo failed: {uk}")
        rc, uk2 = request(project, "history.undo", expected_revision=r12, idempotency_key="undo-once")
        require(rc == 0 and uk2["ok"] and uk2["revision"] == "r13" and uk2["result"] == uk["result"], f"keyed undo retry re-ran: {uk2}")
        rc, val = request(project, "resource.inspect", {"resource": "recipe.plank"})
        require(val["result"]["resolved"]["fields"]["recipe.wood_cost"] == 7 and val["result"]["resolved"]["fields"]["recipe.duration_ticks"] == 2, f"undo retry undid next transaction: {val}")
        state = json.loads((project / ".boba/state.json").read_text())
        require(len(state["history"]) == 12, f"unexpected history length: {len(state['history'])}")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Undo of creation refuses externally modified or required files.
    ws2, project2 = fresh_workshop("m43-undo-create-")
    try:
        d = begin(project2, "r1", "multi")["transaction"]
        rc, b = batch(project2, d, "r1", 0, [{
            "op": "resource.variant.create", "args": {
                "id": "recipe.apprentice", "base": "recipe.plank",
                "path": "content/resources/apprentice.resource.json", "fields": {"recipe.wood_cost": 1},
            },
        }])
        require(rc == 0 and b["ok"], "creation batch failed")
        rc, c = request(project2, "draft.commit", transaction=d, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and c["ok"] and c["revision"] == "r2", f"creation commit failed: {c}")
        appr = project2 / "content/resources/apprentice.resource.json"
        original_bytes = appr.read_bytes()
        appr.write_text(original_bytes.decode() + "\n")
        state_before = (project2 / ".boba/state.json").read_bytes()
        rc, conflict = request(project2, "history.undo", expected_revision="r2")
        require(rc == 1 and code_of(conflict) == "BOBA_CONFLICT", f"undo external modification not rejected: {conflict}")
        require((project2 / ".boba/state.json").read_bytes() == state_before and appr.exists(), "rejected undo changed files/state")
        appr.write_bytes(original_bytes)
        rc, undo = request(project2, "history.undo", expected_revision="r2")
        require(rc == 0 and undo["ok"] and undo["revision"] == "r3" and not appr.exists(), f"undo creation failed: {undo}")
        appr.write_text('{"external": "reused"}\n')
        rc, redo_bad = request(project2, "history.redo", expected_revision="r3")
        require(rc == 1 and code_of(redo_bad) == "BOBA_CONFLICT", f"redo over reused path not rejected: {redo_bad}")
        require(appr.read_text() == '{"external": "reused"}\n', "rejected redo overwrote reused path")
        appr.unlink()
        rc, redo = request(project2, "history.redo", expected_revision="r3")
        require(rc == 0 and redo["ok"] and redo["revision"] == "r4" and appr.read_bytes() == original_bytes, f"redo after clearing reused path failed: {redo}")
    finally:
        shutil.rmtree(ws2, ignore_errors=True)

    # Undo deletion refuses when an outside consumer now requires the resource.
    ws3, project3 = fresh_workshop("m43-undo-consumer-")
    try:
        d = begin(project3, "r1", "multi")["transaction"]
        rc, b = batch(project3, d, "r1", 0, [{
            "op": "resource.create", "args": {
                "id": "recipe.basic", "type": "workshop.recipe_definition",
                "path": "content/resources/basic.resource.json",
                "fields": {"recipe.wood_cost": 2, "recipe.duration_ticks": 1, "recipe.output_planks": 1},
            },
        }])
        require(rc == 0 and b["ok"], "resource create failed")
        rc, c = request(project3, "draft.commit", transaction=d, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and c["ok"] and c["revision"] == "r2", f"resource commit failed: {c}")
        write_content(project3, "scenes/consumer.scene.json", {
            "format": "boba.scene.v1", "id": "scene.consumer",
            "nodes": [{"id": "station", "name": "Station", "enabled": True, "parent": None, "components": [
                {"id": "crafting", "type": "workshop.recipe_binding", "fields": {"binding.recipe": {"$asset": "recipe.basic"}}},
            ]}],
        })
        state_before = (project3 / ".boba/state.json").read_bytes()
        rc, blocked = request(project3, "history.undo", expected_revision="r2")
        require(rc == 1 and code_of(blocked) == "BOBA_INVARIANT", f"undo creation with outside consumer not rejected: {blocked}")
        require((project3 / ".boba/state.json").read_bytes() == state_before and (project3 / "content/resources/basic.resource.json").exists(), "blocked undo changed state/files")
        print("ok   - logical undo/redo sequence, branch clearing, retry protection and external-edit refusals")
    finally:
        shutil.rmtree(ws3, ignore_errors=True)


def prepare_multi_commit(project):
    draft = begin(project, "r1", "multi")["transaction"]
    rc, resp = batch(project, draft, "r1", 0, workshop_ops())
    require(rc == 0 and resp.get("ok") and resp["draft_version"] == 1, f"crash setup batch failed: {resp}")
    return draft


def assert_new_workshop_state(project):
    plank = json.loads((project / "content/resources/recipe_plank.resource.json").read_text())
    require(plank["fields"]["recipe.wood_cost"] == 4, f"committed plank cost not 4: {plank}")
    appr = project / "content/resources/apprentice.resource.json"
    require(appr.exists(), "committed apprentice missing")
    scene = json.loads((project / "content/scenes/workshop_b.scene.json").read_text())
    fields = {}
    for node in scene["nodes"]:
        for comp in node["components"]:
            if comp["id"] == "crafting":
                fields = comp["fields"]
    require(fields.get("binding.recipe") == {"$asset": "recipe.apprentice"}, f"committed binding wrong: {fields}")


def case_reader_race_crash_recovery_and_io_failures():
    # Reader synchronization barrier: reader must not observe a mixed state.
    ws, project = fresh_workshop("m43-race-")
    try:
        draft = prepare_multi_commit(project)
        barrier_dir = ws / "barrier"
        barrier_dir.mkdir()
        payload = {
            "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
            "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "race-commit",
        }
        env = ENV.copy()
        env["BOBA_TEST_BARRIER_POINT"] = "txn_after_publish_0"
        env["BOBA_TEST_BARRIER_DIR"] = str(barrier_dir)
        writer = subprocess.Popen(
            [str(BOBA), "request", "--project", str(project)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, cwd=str(ROOT), env=env,
        )
        writer.stdin.write(json.dumps(payload))
        writer.stdin.close()
        ready_file = barrier_dir / "ready-txn_after_publish_0"
        deadline = time.time() + 15
        while not ready_file.exists():
            require(time.time() < deadline, "writer did not reach publication barrier")
            require(writer.poll() is None, "writer exited before barrier")
            time.sleep(0.002)
        # Start reader while writer is paused after the first authored replacement.
        reader_payload = {
            "protocol": "boba.v1", "id": "reader", "op": "runtime.legal_actions",
            "args": {"scene": "scene.workshop_a"},
        }
        reader = subprocess.Popen(
            [str(BOBA), "request", "--project", str(project)],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, cwd=str(ROOT), env=ENV,
        )
        reader.stdin.write(json.dumps(reader_payload))
        reader.stdin.close()
        # Wait until the reader has started and is blocked on the project lock.
        wait_deadline = time.time() + 5
        saw_blocked = False
        while time.time() < wait_deadline:
            if reader.poll() is not None:
                break
            try:
                wchan = pathlib.Path(f"/proc/{reader.pid}/wchan").read_text().strip()
                stat_text = pathlib.Path(f"/proc/{reader.pid}/stat").read_text().split()
                if "flock" in wchan or "lock" in wchan or (len(stat_text) > 2 and stat_text[2] in ("D", "S")):
                    saw_blocked = True
                    break
            except FileNotFoundError:
                pass
            time.sleep(0.002)
        if not saw_blocked:
            saw_blocked = reader.poll() is None
        require(saw_blocked and reader.poll() is None, "reader was not blocked by publication lock")
        require(writer.poll() is None, "writer finished before reader release")
        # Release the writer barrier.
        (barrier_dir / "release-txn_after_publish_0").write_text("go\n")
        wout, werr = writer.communicate(timeout=15)
        require(writer.returncode == 0, f"writer failed: rc={writer.returncode} out={wout} err={werr}")
        rout, rerr = reader.communicate(timeout=15)
        require(reader.returncode == 0, f"reader failed: rc={reader.returncode} out={rout} err={rerr}")
        rdata = json.loads(rout)
        require(rdata.get("ok") and rdata.get("revision") == "r2", f"reader observed wrong revision: {rdata}")
        require("StartCraft" not in rdata["result"]["actions"], f"reader observed mixed/stale actions: {rdata}")
        assert_new_workshop_state(project)
        print("ok   - reader request blocks at the publication barrier and observes coherent new state")
    finally:
        for proc in list(locals().get("writer", []) if isinstance(locals().get("writer"), list) else []):
            pass
        shutil.rmtree(ws, ignore_errors=True)

    # Crash matrix for mixed update/create transaction.
    points = [
        ("txn_after_staging", 90, False),
        ("txn_after_decision", 91, True),
        ("txn_after_publish_0", 92, True),
        ("txn_after_publish_1", 93, True),
        ("txn_after_publish_2", 94, True),
        ("txn_after_state_save", 140, True),
        ("txn_after_draft_remove", 141, True),
        ("txn_after_receipt_save", 142, True),
        ("txn_before_cleanup", 143, True),
        ("txn_after_cleanup", 144, True),
    ]
    for point, exit_code, new_state in points:
        ws_p, project_p = fresh_workshop(f"m43-crash-{point}-")
        try:
            draft = prepare_multi_commit(project_p)
            payload = {
                "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
                "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "crash-commit",
            }
            proc = raw_request(project_p, payload, {"BOBA_TEST_CRASH_POINT": point})
            require(proc.returncode == exit_code, f"{point}: expected exit {exit_code}, got {proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}")
            rc, read_resp = request(project_p, "resource.inspect", {"resource": "recipe.plank"})
            require(rc == 0 and read_resp["ok"], f"{point}: recovery read failed: {read_resp}")
            require(read_resp["revision"] == ("r2" if new_state else "r1"), f"{point}: wrong revision after recovery: {read_resp}")
            state = json.loads((project_p / ".boba/state.json").read_text())
            require(state["revision"] == ("r2" if new_state else "r1"), f"{point}: state revision mismatch")
            require(len(state["history"]) == (1 if new_state else 0), f"{point}: history mismatch")
            if new_state:
                assert_new_workshop_state(project_p)
                drafts = json.loads((project_p / ".boba/drafts.json").read_text())
                require(drafts["drafts"] == [], f"{point}: committed draft not removed")
            else:
                plank = json.loads((project_p / "content/resources/recipe_plank.resource.json").read_text())
                require(plank["fields"]["recipe.wood_cost"] == 2 and not (project_p / "content/resources/apprentice.resource.json").exists(), f"{point}: pre-decision state changed")
                rc, diff = request(project_p, "draft.diff", transaction=draft)
                require(rc == 0 and diff["ok"] and diff["result"]["change_count"] == 3, f"{point}: draft not retryable: {diff}")
            txn_path = project_p / ".boba/txn/manifest.json"
            require(not txn_path.exists(), f"{point}: journal manifest left behind")
            stage_dir = project_p / ".boba/txn/stage"
            if stage_dir.exists():
                leftover_files = [p for p in stage_dir.rglob("*") if p.is_file()]
                require(not leftover_files, f"{point}: staging files left behind: {leftover_files}")
            require(not list(project_p.rglob("*.tmp.*")), f"{point}: temp file left behind")
            # Retry after losing the response returns one logical result and no duplicate history.
            rc, retry = raw_request(project_p, payload).returncode, None
            proc2 = raw_request(project_p, payload)
            require(proc2.returncode == 0, f"{point}: retry failed rc={proc2.returncode} out={proc2.stdout} err={proc2.stderr}")
            retry_data = json.loads(proc2.stdout)
            require(retry_data.get("ok") and retry_data.get("revision") == "r2", f"{point}: retry response mismatch: {retry_data}")
            state2 = json.loads((project_p / ".boba/state.json").read_text())
            require(len(state2["history"]) == 1, f"{point}: retry duplicated history")
            assert_new_workshop_state(project_p)
        finally:
            shutil.rmtree(ws_p, ignore_errors=True)

    # Recovery interrupted and fail-closed unknown/corrupt contents.
    ws_r, project_r = fresh_workshop("m43-recrec-")
    try:
        draft = prepare_multi_commit(project_r)
        payload = {
            "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
            "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "recovery-commit",
        }
        proc = raw_request(project_r, payload, {"BOBA_TEST_CRASH_POINT": "txn_after_decision"})
        require(proc.returncode == 91, f"recovery setup crash failed: {proc.returncode}")
        # Interrupt recovery itself after first replacement.
        proc2 = raw_request(project_r, {
            "protocol": "boba.v1", "id": "r", "op": "project.summary",
        }, {"BOBA_TEST_CRASH_POINT": "txn_recovery_after_publish_0"})
        require(proc2.returncode == 160, f"recovery interruption expected 160, got {proc2.returncode}")
        require((project_r / ".boba/txn/manifest.json").exists(), "interrupted recovery lost manifest")
        rc, ok_read = request(project_r, "project.summary")
        require(rc == 0 and ok_read["ok"] and ok_read["revision"] == "r2", f"second recovery failed: {ok_read}")
        require(not (project_r / ".boba/txn/manifest.json").exists(), "recovery completion left manifest")
        assert_new_workshop_state(project_r)
        state = json.loads((project_r / ".boba/state.json").read_text())
        require(len(state["history"]) == 1, "interrupted recovery duplicated history")
    finally:
        shutil.rmtree(ws_r, ignore_errors=True)

    for kind in ("corrupt_stage", "unknown_external"):
        ws_f, project_f = fresh_workshop(f"m43-failclosed-{kind}-")
        try:
            draft = prepare_multi_commit(project_f)
            payload = {
                "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
                "expected_revision": "r1", "expected_draft_version": 1,
            }
            proc = raw_request(project_f, payload, {"BOBA_TEST_CRASH_POINT": "txn_after_decision"})
            require(proc.returncode == 91, f"{kind}: crash setup failed: {proc.returncode}")
            if kind == "corrupt_stage":
                stage_files = sorted((project_f / ".boba/txn/stage").rglob("a*.bin"))
                require(stage_files, "no staged payload to corrupt")
                stage_files[0].write_text("corrupted staged bytes")
                rc, failed = request(project_f, "project.summary")
                require(rc == 3 and code_of(failed) == "BOBA_RECOVERY_CONFLICT", f"corrupt stage not fail-closed: {failed}")
            else:
                external_path = project_f / "content/resources/recipe_plank.resource.json"
                external_path.write_text('{"external": true}\n')
                rc, failed = request(project_f, "project.summary")
                require(rc == 3 and code_of(failed) == "BOBA_RECOVERY_CONFLICT", f"external contents not fail-closed: {failed}")
                require(external_path.read_text() == '{"external": true}\n', "recovery overwrote unknown external contents")
            require((project_f / ".boba/txn/manifest.json").exists(), f"{kind}: journal not preserved after fail-closed error")
        finally:
            shutil.rmtree(ws_f, ignore_errors=True)

    # Staging I/O failure before decision leaves old state retryable.
    ws_io, project_io = fresh_workshop("m43-io-pre-")
    try:
        draft = prepare_multi_commit(project_io)
        txn_path = project_io / ".boba/txn"
        if txn_path.exists():
            shutil.rmtree(txn_path)
        txn_path.write_text("not a directory\n")
        rc, failed = request(project_io, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 1 and code_of(failed) == "BOBA_IO", f"pre-decision I/O failure mismatch: {failed}")
        state = json.loads((project_io / ".boba/state.json").read_text())
        require(state["revision"] == "r1" and state["history"] == [], "pre-decision I/O failure changed state")
        plank = json.loads((project_io / "content/resources/recipe_plank.resource.json").read_text())
        require(plank["fields"]["recipe.wood_cost"] == 2, "pre-decision I/O failure changed source")
        txn_path.unlink()
        rc, retry_ok = request(project_io, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and retry_ok["ok"] and retry_ok["revision"] == "r2", f"retry after pre-decision I/O failure failed: {retry_ok}")
        assert_new_workshop_state(project_io)
    finally:
        shutil.rmtree(ws_io, ignore_errors=True)

    # Post-decision publication I/O failure returns recovery-required until completion is possible.
    ws_io2, project_io2 = fresh_workshop("m43-io-post-")
    resources_dir = project_io2 / "content/resources"
    try:
        draft = prepare_multi_commit(project_io2)
        original_mode = resources_dir.stat().st_mode
        os.chmod(resources_dir, 0o555)
        rc, failed = request(project_io2, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 3 and code_of(failed) == "BOBA_RECOVERY_REQUIRED", f"post-decision I/O failure mismatch: {failed}")
        require((project_io2 / ".boba/txn/manifest.json").exists(), "post-decision I/O failure lost manifest")
        rc, blocked = request(project_io2, "project.summary")
        require(rc == 3 and code_of(blocked) in ("BOBA_RECOVERY_REQUIRED", "BOBA_RECOVERY_CONFLICT"), f"blocked recovery did not fail closed: {blocked}")
        os.chmod(resources_dir, stat.S_IMODE(original_mode))
        rc, recovered = request(project_io2, "project.summary")
        require(rc == 0 and recovered["ok"] and recovered["revision"] == "r2", f"recovery after clearing I/O failure failed: {recovered}")
        assert_new_workshop_state(project_io2)
        require(not (project_io2 / ".boba/txn/manifest.json").exists(), "recovery left manifest after I/O fix")
    finally:
        try:
            os.chmod(resources_dir, stat.S_IMODE(resources_dir.stat().st_mode) | 0o700)
        except Exception:
            pass
        shutil.rmtree(ws_io2, ignore_errors=True)

    print("ok   - crash matrix, interrupted recovery, fail-closed conflicts and I/O failures converge atomically")


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    case_workshop_atomic_story()
    case_lantern_promotion_oracle()
    case_batch_failure_validation_and_new_operations()
    case_final_cycle_and_batch_limits()
    case_retries_conflicts_and_stale_inputs()
    case_undo_redo_history_and_external_edits()
    case_reader_race_crash_recovery_and_io_failures()
    print("m43 transaction cases OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
