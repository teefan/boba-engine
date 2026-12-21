#!/usr/bin/env python3
"""M4.3 atomic authoring behavior, recovery, history and compatibility cases."""

import hashlib
import json
import os
import pathlib
import shutil
import stat
import subprocess
import sys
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


def spawn_request(project, payload, extra_env=None):
    """Start a request process without closing a stream that communicate() flushes.

    The request is fed from a rewound temporary file; stdout/stderr stay piped
    for bounded communicate()/timeout diagnostics on Python 3.12+.
    """
    env = ENV.copy()
    if extra_env:
        env.update(extra_env)
    request_file = tempfile.TemporaryFile(mode="w+", encoding="utf-8")
    try:
        request_file.write(json.dumps(payload))
        request_file.flush()
        request_file.seek(0)
        return subprocess.Popen(
            [str(BOBA), "request", "--project", str(project)],
            stdin=request_file, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, cwd=str(ROOT), env=env,
        )
    finally:
        request_file.close()


def describe_process(proc):
    if proc is None:
        return "<none>"
    return f"pid={proc.pid} returncode={proc.poll()}"


def communicate_bounded(proc, timeout, label):
    try:
        out, err = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired as exc:
        partial_out = exc.stdout if exc.stdout is not None else ""
        partial_err = exc.stderr if exc.stderr is not None else ""
        raise AssertionError(
            f"{label} timed out after {timeout}s ({describe_process(proc)}); "
            f"stdout={partial_out!r} stderr={partial_err!r}"
        ) from exc
    return out, err


def wait_for_path(path, timeout, message, proc=None):
    deadline = time.monotonic() + timeout
    while not path.exists():
        if proc is not None and proc.poll() is not None:
            out, err = proc.communicate(timeout=2)
            raise AssertionError(
                f"{message}: process exited early rc={proc.returncode} stdout={out!r} stderr={err!r}"
            )
        if time.monotonic() >= deadline:
            raise AssertionError(f"{message}: timed out after {timeout}s ({describe_process(proc)})")
        time.sleep(0.002)


def release_barrier(barrier_dir, point):
    if barrier_dir is not None and point is not None:
        try:
            (barrier_dir / f"release-{point}").write_text("go\n")
        except OSError:
            pass


def terminate_and_reap(procs, grace=2.0):
    """Terminate, wait bounded grace, kill and reap every still-running child."""
    for proc in procs:
        if proc is not None and proc.poll() is None:
            try:
                proc.terminate()
            except ProcessLookupError:
                pass
    deadline = time.monotonic() + grace
    for proc in procs:
        if proc is not None and proc.poll() is None:
            remaining = max(0.0, deadline - time.monotonic())
            try:
                proc.wait(timeout=remaining)
            except subprocess.TimeoutExpired:
                pass
    for proc in procs:
        if proc is not None and proc.poll() is None:
            try:
                proc.kill()
            except ProcessLookupError:
                pass
    for proc in procs:
        if proc is not None and proc.poll() is None:
            try:
                proc.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass


def cleanup_race_processes(procs, barrier_dir=None, point=None, grace=2.0):
    """Always release the barrier, terminate/reap, kill/reap, then close pipes."""
    release_barrier(barrier_dir, point)
    terminate_and_reap(procs, grace=grace)
    for proc in procs:
        if proc is None:
            continue
        for stream in (proc.stdout, proc.stderr):
            if stream is not None:
                try:
                    stream.close()
                except OSError:
                    pass


def live_processes_matching(fragment):
    found = []
    for entry in pathlib.Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            cmdline = (entry / "cmdline").read_bytes().replace(b"\x00", b" ").decode("utf-8", "replace")
        except OSError:
            continue
        if fragment in cmdline:
            found.append(int(entry.name))
    return found


def capture_reference_content(prefix="m43-reference-"):
    ws, project = fresh_workshop(prefix)
    try:
        draft = prepare_multi_commit(project)
        proc = raw_request(project, {
            "protocol": "boba.v1", "id": "reference", "op": "draft.commit",
            "transaction": draft, "expected_revision": "r1", "expected_draft_version": 1,
        })
        require(proc.returncode == 0, f"reference commit failed rc={proc.returncode} out={proc.stdout!r} err={proc.stderr!r}")
        response = json.loads(proc.stdout)
        require(response.get("ok") and response.get("revision") == "r2", f"reference commit response mismatch: {response}")
        return {
            str(path.relative_to(project)): path.read_bytes()
            for path in sorted((project / "content").rglob("*")) if path.is_file()
        }
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def assert_content_matches(project, expected_content):
    actual = {
        str(path.relative_to(project)): path.read_bytes()
        for path in sorted((project / "content").rglob("*")) if path.is_file()
    }
    extra = sorted(set(actual) - set(expected_content))
    missing = sorted(set(expected_content) - set(actual))
    require(not extra and not missing, f"authored path set mismatch: extra={extra} missing={missing}")
    mismatched = [rel for rel in expected_content if actual[rel] != expected_content[rel]]
    require(not mismatched, f"authored bytes mismatch at {mismatched}")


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
        "compiler": {"version": "0.41.0", "commit": "test", "target": "linux-x86_64", "inspection": "fallback-descriptor"},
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


def run_reader_race_once(index, expected_content):
    ws, project = fresh_workshop(f"m43-race-{index}-")
    barrier_dir = ws / "barrier"
    barrier_dir.mkdir()
    point = "txn_after_publish_0"
    writer = None
    reader = None
    try:
        draft = prepare_multi_commit(project)
        payload = {
            "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
            "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "race-commit",
        }
        env = ENV.copy()
        env["BOBA_TEST_BARRIER_POINT"] = point
        env["BOBA_TEST_BARRIER_DIR"] = str(barrier_dir)
        writer = spawn_request(project, payload, env)
        wait_for_path(barrier_dir / f"ready-{point}", 15, "writer did not reach publication barrier", writer)
        # Start reader while writer is paused after the first authored replacement.
        probe_file = barrier_dir / "shared-lock-probe.log"
        reader_env = ENV.copy()
        reader_env["BOBA_TEST_SHARED_LOCK_PROBE"] = str(probe_file)
        reader_payload = {
            "protocol": "boba.v1", "id": "reader", "op": "runtime.legal_actions",
            "args": {"scene": "scene.workshop_a"},
        }
        reader = spawn_request(project, reader_payload, reader_env)
        # Deterministic evidence: the real shared lock path recorded would_block
        # before continuing into its normal blocking flock.
        wait_for_path(probe_file, 10, "reader did not probe the shared project lock", reader)
        probe_text = probe_file.read_text().strip()
        require(probe_text == "would_block", f"reader shared lock probe expected would_block, got {probe_text!r}")
        require(reader.poll() is None, f"reader returned before writer release: {describe_process(reader)}")
        require(writer.poll() is None, f"writer returned before barrier release: {describe_process(writer)}")
        (barrier_dir / f"release-{point}").write_text("go\n")
        wout, werr = communicate_bounded(writer, 15, "writer")
        require(writer.returncode == 0, f"writer failed: rc={writer.returncode} out={wout} err={werr}")
        rout, rerr = communicate_bounded(reader, 15, "reader")
        require(reader.returncode == 0, f"reader failed: rc={reader.returncode} out={rout} err={rerr}")
        rdata = json.loads(rout)
        require(rdata.get("ok") and rdata.get("revision") == "r2", f"reader observed wrong revision: {rdata}")
        require("StartCraft" not in rdata["result"]["actions"], f"reader observed mixed/stale actions: {rdata}")
        assert_new_workshop_state(project)
        assert_content_matches(project, expected_content)
        require(not (project / ".boba/txn/manifest.json").exists(), "successful commit left manifest")
        require(not list(project.rglob("*.tmp.*")), "successful commit left temp files")
    finally:
        cleanup_race_processes([writer, reader], barrier_dir, point)
        shutil.rmtree(ws, ignore_errors=True)


def case_reader_race_crash_recovery_and_io_failures():
    # Reader synchronization barrier: repeat isolated race and verify coherent reads.
    expected_content = capture_reference_content("m43-race-ref-")
    for race_index in range(10):
        run_reader_race_once(race_index, expected_content)
    print("ok   - reader shared lock would-block probe and coherent r2 read repeated 10 times")

    # Forced timeout and cleanup: a blocked reader triggers bounded timeout, then
    # barrier release + terminate/kill/reap leaves no children or workspace.
    ws_t, project_t = fresh_workshop("m43-race-timeout-")
    barrier_dir_t = ws_t / "barrier"
    barrier_dir_t.mkdir()
    point_t = "txn_after_publish_0"
    writer_t = None
    reader_t = None
    try:
        draft_t = prepare_multi_commit(project_t)
        payload_t = {
            "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft_t,
            "expected_revision": "r1", "expected_draft_version": 1,
        }
        env_t = ENV.copy()
        env_t["BOBA_TEST_BARRIER_POINT"] = point_t
        env_t["BOBA_TEST_BARRIER_DIR"] = str(barrier_dir_t)
        writer_t = spawn_request(project_t, payload_t, env_t)
        wait_for_path(barrier_dir_t / f"ready-{point_t}", 15, "timeout writer did not reach barrier", writer_t)
        probe_t = barrier_dir_t / "probe.log"
        reader_env_t = ENV.copy()
        reader_env_t["BOBA_TEST_SHARED_LOCK_PROBE"] = str(probe_t)
        reader_t = spawn_request(project_t, {
            "protocol": "boba.v1", "id": "blocked", "op": "runtime.legal_actions",
            "args": {"scene": "scene.workshop_a"},
        }, reader_env_t)
        wait_for_path(probe_t, 10, "timeout reader did not probe lock", reader_t)
        require(probe_t.read_text().strip() == "would_block", "timeout reader probe did not record contention")
        try:
            reader_t.communicate(timeout=0.2)
            raise AssertionError("blocked reader unexpectedly completed while writer held barrier")
        except subprocess.TimeoutExpired:
            pass
        require(reader_t.poll() is None and writer_t.poll() is None, "timeout scenario children exited early")
        cleanup_race_processes([writer_t, reader_t], barrier_dir_t, point_t, grace=1.0)
        require(writer_t.poll() is not None and reader_t.poll() is not None, "cleanup did not reap race children")
        leaked = live_processes_matching(str(project_t))
        require(not leaked, f"forced timeout cleanup leaked children: {leaked}")
        # Also prove the bounded grace escalation kills a SIGTERM-ignoring child.
        stubborn = subprocess.Popen(
            [sys.executable, "-c", "import signal,time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)"],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        require(stubborn.poll() is None, "stubborn helper exited early")
        cleanup_race_processes([stubborn], grace=0.2)
        require(stubborn.poll() is not None, "cleanup failed to kill stubborn child")
        require(not pathlib.Path(f"/proc/{stubborn.pid}").exists(), "stubborn child not reaped")
    finally:
        cleanup_race_processes([writer_t, reader_t], barrier_dir_t, point_t)
        shutil.rmtree(ws_t, ignore_errors=True)
    print("ok   - forced timeout cleanup reaps blocked and SIGTERM-ignoring children without leaks")

    # Interrupted writer: next reader must recover the pending transaction first.
    ws_i, project_i = fresh_workshop("m43-race-interrupted-")
    try:
        draft_i = prepare_multi_commit(project_i)
        payload_i = {
            "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft_i,
            "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "race-interrupted",
        }
        proc_i = raw_request(project_i, payload_i, {"BOBA_TEST_CRASH_POINT": "txn_after_publish_0"})
        require(proc_i.returncode == 92, f"interrupted writer expected exit 92, got {proc_i.returncode} stderr={proc_i.stderr!r}")
        require((project_i / ".boba/txn/manifest.json").exists(), "interrupted writer left no manifest")
        require((project_i / "content/resources/apprentice.resource.json").exists(), "interrupted writer published no file 0")
        plank_partial = json.loads((project_i / "content/resources/recipe_plank.resource.json").read_text())
        require(plank_partial["fields"]["recipe.wood_cost"] == 2, "interrupted writer unexpectedly published file 1")
        probe_i = ws_i / "interrupted-probe.log"
        rc_i, read_i = request(
            project_i, "runtime.legal_actions", {"scene": "scene.workshop_a"},
            extra_env={"BOBA_TEST_SHARED_LOCK_PROBE": str(probe_i)},
        )
        require(rc_i == 0 and read_i.get("ok") and read_i.get("revision") == "r2", f"next reader did not recover interrupted writer: {read_i}")
        require("StartCraft" not in read_i["result"]["actions"], "recovered actions stale")
        require(probe_i.exists() and probe_i.read_text().strip() in ("acquired", "would_block"), "interrupted reader lock probe missing")
        require(not (project_i / ".boba/txn/manifest.json").exists(), "next reader did not clear recovered manifest")
        assert_new_workshop_state(project_i)
        assert_content_matches(project_i, expected_content)
        state_i = json.loads((project_i / ".boba/state.json").read_text())
        require(state_i["revision"] == "r2" and len(state_i["history"]) == 1, f"interrupted recovery state mismatch: {state_i}")
        drafts_i = json.loads((project_i / ".boba/drafts.json").read_text())
        require(drafts_i["drafts"] == [], "interrupted recovery kept committed draft")
    finally:
        shutil.rmtree(ws_i, ignore_errors=True)
    print("ok   - next reader recovers interrupted writer before serving coherent state")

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


def content_snapshot(project):
    return {
        str(path.relative_to(project)): path.read_bytes()
        for path in sorted((project / "content").rglob("*")) if path.is_file()
    }


def assert_content_snapshot(project, expected, label):
    actual = content_snapshot(project)
    require(set(actual) == set(expected),
            f"{label}: content path set mismatch extra={sorted(set(actual)-set(expected))} missing={sorted(set(expected)-set(actual))}")
    mismatched = [rel for rel in expected if actual[rel] != expected[rel]]
    require(not mismatched, f"{label}: content bytes mismatch at {mismatched}")


def history_state(project):
    return json.loads((project / ".boba/state.json").read_text())


def multi_a_payload():
    return [
        {"op": "resource.variant.create", "args": {
            "id": "recipe.apprentice", "base": "recipe.plank",
            "path": "content/resources/apprentice.resource.json", "fields": {"recipe.wood_cost": 1},
        }},
        pset_op("scene.workshop_b", [], "station", "crafting", "binding.recipe", {"$asset": "recipe.apprentice"}),
    ]


def commit_multi_a(project, revision, commit_key=None):
    draft = begin(project, revision, "multi")["transaction"]
    rc, applied = batch(project, draft, revision, 0, multi_a_payload())
    require(rc == 0 and applied.get("ok") and applied["draft_version"] == 1, f"multi A batch failed: {applied}")
    rc, val = request(project, "draft.validate", transaction=draft)
    require(rc == 0 and val.get("ok") and val["result"]["valid"], f"multi A validate failed: {val}")
    extra = {"idempotency_key": commit_key} if commit_key else {}
    rc, committed = request(project, "draft.commit", transaction=draft, expected_revision=revision,
                            expected_draft_version=1, **extra)
    require(rc == 0 and committed.get("ok"), f"multi A commit failed: {committed}")
    return committed


def commit_single_edit(project, revision, op, args):
    draft = begin(project, revision)["transaction"]
    rc, edited = request(project, op, args, transaction=draft, expected_revision=revision,
                         expected_draft_version=0)
    require(rc == 0 and edited.get("ok") and edited["draft_version"] == 1, f"single edit {op} failed: {edited}")
    rc, committed = request(project, "draft.commit", transaction=draft, expected_revision=revision,
                            expected_draft_version=1)
    require(rc == 0 and committed.get("ok"), f"single commit {op} failed: {committed}")
    return committed


def single_b_plank(project, revision):
    return commit_single_edit(project, revision, "resource.field.set", {
        "resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4,
    })


def single_b_same_scene(project, revision):
    return commit_single_edit(project, revision, "property.set", {
        "scene": "scene.workshop_b", "node": "station", "component": "station",
        "field": "station.enabled", "value": False,
    })


def history_request(project, op, expected_revision, key=None):
    extra = {"idempotency_key": key} if key else {}
    return request(project, op, expected_revision=expected_revision, **extra)


def check_history_identity(project, expected_kinds, expected_txns, label):
    state = history_state(project)
    require([h["revision"] for h in state["history"]] == [f"r{i+2}" for i in range(len(expected_kinds))],
            f"{label}: non-monotonic history revisions {[h['revision'] for h in state['history']]}")
    require([h["kind"] for h in state["history"]] == expected_kinds,
            f"{label}: history kinds mismatch {[h['kind'] for h in state['history']]}")
    require([h.get("txn_id") for h in state["history"]] == expected_txns,
            f"{label}: history transaction ids mismatch {[h.get('txn_id') for h in state['history']]}")
    for h in state["history"]:
        require(isinstance(h.get("changes"), list) and len(h["changes"]) >= 1,
                f"{label}: history entry lacks explicit changes {h.get('revision')}")


def case_mixed_history_chronology_and_legacy():
    # Sequence 1: A multi then B single, undo undo redo redo.
    ws, project = fresh_workshop("m431-mixed-ab-")
    try:
        original = content_snapshot(project)
        a_commit = commit_multi_a(project, "r1")
        require(a_commit["revision"] == "r2", f"A revision mismatch: {a_commit}")
        a_only = content_snapshot(project)
        b_commit = single_b_plank(project, "r2")
        require(b_commit["revision"] == "r3", f"B revision mismatch: {b_commit}")
        a_plus_b = content_snapshot(project)
        require(a_plus_b != a_only and a_only != original, "A/B changes not distinct")
        # Keyed undo followed by an exact retry must return the same revision and not pop another item.
        rc, u1 = history_request(project, "history.undo", "r3", key="mixed-undo-once")
        require(rc == 0 and u1.get("ok") and u1["revision"] == "r4", f"A,B undo B failed: {u1}")
        require(u1.get("result", {}).get("transaction_id") == "r3", f"undo B txn id mismatch: {u1}")
        assert_content_snapshot(project, a_only, "A,B undo B")
        state_before_retry = (project / ".boba/state.json").read_bytes()
        rc, u1r = history_request(project, "history.undo", "r3", key="mixed-undo-once")
        require(rc == 0 and u1r.get("ok") and u1r["revision"] == "r4" and u1r["result"] == u1["result"],
                f"keyed undo retry mismatch: {u1r}")
        require((project / ".boba/state.json").read_bytes() == state_before_retry,
                "keyed undo retry mutated state")
        rc, u2 = history_request(project, "history.undo", "r4")
        require(rc == 0 and u2.get("ok") and u2["revision"] == "r5", f"A,B undo A failed: {u2}")
        require(u2.get("result", {}).get("transaction_id") == "r2", f"undo A txn id mismatch: {u2}")
        assert_content_snapshot(project, original, "A,B undo A")
        rc, r1 = history_request(project, "history.redo", "r5")
        require(rc == 0 and r1.get("ok") and r1["revision"] == "r6" and r1["result"].get("transaction_id") == "r2",
                f"A,B redo A failed: {r1}")
        assert_content_snapshot(project, a_only, "A,B redo A")
        rc, r2 = history_request(project, "history.redo", "r6")
        require(rc == 0 and r2.get("ok") and r2["revision"] == "r7" and r2["result"].get("transaction_id") == "r3",
                f"A,B redo B failed: {r2}")
        assert_content_snapshot(project, a_plus_b, "A,B redo B")
        state = history_state(project)
        require(state["revision"] == "r7" and state.get("redo_stack") == [], f"A,B final state mismatch: {state}")
        check_history_identity(project, ["commit", "commit", "undo", "undo", "redo", "redo"],
                               ["r2", "r3", "r3", "r2", "r2", "r3"], "A,B")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Sequence 2: B single then A multi, undo undo redo redo.
    ws, project = fresh_workshop("m431-mixed-ba-")
    try:
        original = content_snapshot(project)
        b_commit = single_b_plank(project, "r1")
        require(b_commit["revision"] == "r2", f"B first revision mismatch: {b_commit}")
        b_only = content_snapshot(project)
        a_commit = commit_multi_a(project, "r2")
        require(a_commit["revision"] == "r3", f"A second revision mismatch: {a_commit}")
        b_plus_a = content_snapshot(project)
        rc, u1 = history_request(project, "history.undo", "r3")
        require(rc == 0 and u1.get("ok") and u1["revision"] == "r4" and u1["result"].get("transaction_id") == "r3",
                f"B,A undo A failed: {u1}")
        assert_content_snapshot(project, b_only, "B,A undo A")
        rc, u2 = history_request(project, "history.undo", "r4")
        require(rc == 0 and u2.get("ok") and u2["revision"] == "r5" and u2["result"].get("transaction_id") == "r2",
                f"B,A undo B failed: {u2}")
        assert_content_snapshot(project, original, "B,A undo B")
        rc, r1 = history_request(project, "history.redo", "r5")
        require(rc == 0 and r1.get("ok") and r1["revision"] == "r6" and r1["result"].get("transaction_id") == "r2",
                f"B,A redo B failed: {r1}")
        assert_content_snapshot(project, b_only, "B,A redo B")
        rc, r2 = history_request(project, "history.redo", "r6")
        require(rc == 0 and r2.get("ok") and r2["revision"] == "r7" and r2["result"].get("transaction_id") == "r3",
                f"B,A redo A failed: {r2}")
        assert_content_snapshot(project, b_plus_a, "B,A redo A")
        require(history_state(project).get("redo_stack") == [], "B,A redo stack not empty")
        check_history_identity(project, ["commit", "commit", "undo", "undo", "redo", "redo"],
                               ["r2", "r3", "r3", "r2", "r2", "r3"], "B,A")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Sequence 3: A then B editing the same document.
    ws, project = fresh_workshop("m431-mixed-same-")
    try:
        original = content_snapshot(project)
        commit_multi_a(project, "r1")
        a_only = content_snapshot(project)
        b_commit = single_b_same_scene(project, "r2")
        require(b_commit["revision"] == "r3", f"same-document B revision mismatch: {b_commit}")
        b_bytes = content_snapshot(project)
        require(b_bytes["content/scenes/workshop_b.scene.json"] != a_only["content/scenes/workshop_b.scene.json"],
                "same-document B did not change scene bytes")
        rc, u1 = history_request(project, "history.undo", "r3")
        require(rc == 0 and u1.get("ok") and u1["revision"] == "r4", f"same-doc undo B failed: {u1}")
        assert_content_snapshot(project, a_only, "same-doc undo B restores A bytes")
        rc, u2 = history_request(project, "history.undo", "r4")
        require(rc == 0 and u2.get("ok") and u2["revision"] == "r5", f"same-doc undo A failed: {u2}")
        assert_content_snapshot(project, original, "same-doc undo A restores original")
        rc, r1 = history_request(project, "history.redo", "r5")
        require(rc == 0 and r1.get("ok") and r1["revision"] == "r6", "same-doc redo A failed")
        assert_content_snapshot(project, a_only, "same-doc redo A")
        rc, r2 = history_request(project, "history.redo", "r6")
        require(rc == 0 and r2.get("ok") and r2["revision"] == "r7", "same-doc redo B failed")
        assert_content_snapshot(project, b_bytes, "same-doc redo B")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Sequences 4/5: new single or multi commit clears the redo branch.
    for kind in ("single_after_a_undo", "multi_after_b_undo"):
        ws, project = fresh_workshop(f"m431-branch-{kind}-")
        try:
            if kind == "single_after_a_undo":
                commit_multi_a(project, "r1")
                rc, undo = history_request(project, "history.undo", "r2")
                require(rc == 0 and undo.get("ok") and undo["revision"] == "r3", "branch setup A undo failed")
                b_commit = single_b_plank(project, "r3")
                require(b_commit["revision"] == "r4", f"branch new single commit revision mismatch: {b_commit}")
                new_state = content_snapshot(project)
            else:
                single_b_plank(project, "r1")
                rc, undo = history_request(project, "history.undo", "r2")
                require(rc == 0 and undo.get("ok") and undo["revision"] == "r3", "branch setup B undo failed")
                a_commit = commit_multi_a(project, "r3")
                require(a_commit["revision"] == "r4", f"branch new multi commit revision mismatch: {a_commit}")
                new_state = content_snapshot(project)
            rc, cleared = history_request(project, "history.redo", "r4")
            require(rc == 1 and code_of(cleared) == "BOBA_NOTHING_TO_REDO", f"{kind}: redo branch not cleared: {cleared}")
            assert_content_snapshot(project, new_state, f"{kind} redo refused")
            state = history_state(project)
            require(state["revision"] == "r4" and state.get("redo_stack") == [] and len(state["history"]) == 3,
                    f"{kind}: branch state mismatch: {state}")
        finally:
            shutil.rmtree(ws, ignore_errors=True)

    # Sequence 6a: pre-upgrade single-history field-value fixture, then A.
    ws, project = fresh_workshop("m431-legacy-field-")
    try:
        original = content_snapshot(project)
        target = project / "content/scenes/workshop_b.scene.json"
        original_bytes = target.read_bytes()
        changed_obj = json.loads(original_bytes)
        for node in changed_obj["nodes"]:
            if node["id"] == "station":
                for comp in node["components"]:
                    if comp["id"] == "inventory":
                        comp["fields"]["inventory.wood"] = 4
        changed_bytes = (json.dumps(changed_obj, indent=2, sort_keys=True) + "\n").encode()
        target.write_bytes(changed_bytes)
        legacy_state = {
            "format": "boba.state.v1", "revision": "r2", "next_revision": 3, "next_draft": 1, "next_report": 1,
            "history": [{
                "revision": "r2", "previous": "r1", "kind": "commit",
                "path": "content/scenes/workshop_b.scene.json", "scene": "scene.workshop_b",
                "node": "station", "component": "inventory", "type_id": "workshop.inventory",
                "field": "inventory.wood", "before": 3, "after": 4,
                "before_hash": hashlib.sha256(original_bytes).hexdigest(),
                "after_hash": hashlib.sha256(changed_bytes).hexdigest(), "undo_of": "",
            }],
        }
        (project / ".boba").mkdir(exist_ok=True)
        (project / ".boba/state.json").write_text(json.dumps(legacy_state, indent=2, sort_keys=True) + "\n")
        legacy_applied = content_snapshot(project)
        a_commit = commit_multi_a(project, "r2")
        require(a_commit["revision"] == "r3", f"legacy field + A revision mismatch: {a_commit}")
        both = content_snapshot(project)
        rc, undo_a = history_request(project, "history.undo", "r3")
        require(rc == 0 and undo_a.get("ok") and undo_a["revision"] == "r4", f"legacy field undo A failed: {undo_a}")
        assert_content_snapshot(project, legacy_applied, "legacy field undo A")
        rc, undo_legacy = history_request(project, "history.undo", "r4")
        require(rc == 0 and undo_legacy.get("ok") and undo_legacy["revision"] == "r5",
                f"legacy field undo legacy commit failed: {undo_legacy}")
        assert_content_snapshot(project, original, "legacy field undo legacy commit")
        rc, redo_legacy = history_request(project, "history.redo", "r5")
        require(rc == 0 and redo_legacy.get("ok") and redo_legacy["revision"] == "r6",
                f"legacy field redo legacy commit failed: {redo_legacy}")
        assert_content_snapshot(project, legacy_applied, "legacy field redo legacy commit")
        rc, redo_a = history_request(project, "history.redo", "r6")
        require(rc == 0 and redo_a.get("ok") and redo_a["revision"] == "r7",
                f"legacy field redo A failed: {redo_a}")
        assert_content_snapshot(project, both, "legacy field redo A")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Sequence 6b: legacy document-form history (pre-upgrade shape) then A.
    ws, project = fresh_workshop("m431-legacy-doc-")
    try:
        original = content_snapshot(project)
        single_b_plank(project, "r1")
        legacy_applied = content_snapshot(project)
        state_path = project / ".boba/state.json"
        state_obj = json.loads(state_path.read_text())
        require(len(state_obj["history"]) == 1, "legacy doc fixture setup history mismatch")
        state_obj["history"][0].pop("changes", None)
        state_obj["history"][0].pop("txn_id", None)
        state_path.write_text(json.dumps(state_obj, indent=2, sort_keys=True) + "\n")
        a_commit = commit_multi_a(project, "r2")
        require(a_commit["revision"] == "r3", f"legacy doc + A revision mismatch: {a_commit}")
        both = content_snapshot(project)
        rc, undo_a = history_request(project, "history.undo", "r3")
        require(rc == 0 and undo_a.get("ok") and undo_a["revision"] == "r4", f"legacy doc undo A failed: {undo_a}")
        assert_content_snapshot(project, legacy_applied, "legacy doc undo A")
        rc, undo_legacy = history_request(project, "history.undo", "r4")
        require(rc == 0 and undo_legacy.get("ok") and undo_legacy["revision"] == "r5",
                f"legacy doc undo legacy commit failed: {undo_legacy}")
        assert_content_snapshot(project, original, "legacy doc undo legacy commit")
        rc, redo_legacy = history_request(project, "history.redo", "r5")
        require(rc == 0 and redo_legacy.get("ok") and redo_legacy["revision"] == "r6",
                f"legacy doc redo legacy commit failed: {redo_legacy}")
        assert_content_snapshot(project, legacy_applied, "legacy doc redo legacy commit")
        rc, redo_a = history_request(project, "history.redo", "r6")
        require(rc == 0 and redo_a.get("ok") and redo_a["revision"] == "r7", f"legacy doc redo A failed: {redo_a}")
        assert_content_snapshot(project, both, "legacy doc redo A")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Sequence 6c: preserved legacy undo record remains navigable with new transactions.
    ws, project = fresh_workshop("m431-legacy-undo-")
    try:
        original = content_snapshot(project)
        target = project / "content/scenes/workshop_b.scene.json"
        original_bytes = target.read_bytes()
        changed_obj = json.loads(original_bytes)
        for node in changed_obj["nodes"]:
            if node["id"] == "station":
                for comp in node["components"]:
                    if comp["id"] == "inventory":
                        comp["fields"]["inventory.wood"] = 4
        changed_bytes = (json.dumps(changed_obj, indent=2, sort_keys=True) + "\n").encode()
        target.write_bytes(original_bytes)
        legacy_state = {
            "format": "boba.state.v1", "revision": "r3", "next_revision": 4, "next_draft": 1, "next_report": 1,
            "history": [
                {
                    "revision": "r2", "previous": "r1", "kind": "commit",
                    "path": "content/scenes/workshop_b.scene.json", "scene": "scene.workshop_b",
                    "node": "station", "component": "inventory", "type_id": "workshop.inventory",
                    "field": "inventory.wood", "before": 3, "after": 4,
                    "before_hash": hashlib.sha256(original_bytes).hexdigest(),
                    "after_hash": hashlib.sha256(changed_bytes).hexdigest(), "undo_of": "",
                },
                {
                    "revision": "r3", "previous": "r2", "kind": "undo",
                    "path": "content/scenes/workshop_b.scene.json", "scene": "scene.workshop_b",
                    "node": "station", "component": "inventory", "type_id": "workshop.inventory",
                    "field": "inventory.wood", "before": 4, "after": 3,
                    "before_hash": hashlib.sha256(changed_bytes).hexdigest(),
                    "after_hash": hashlib.sha256(original_bytes).hexdigest(), "undo_of": "r2",
                },
            ],
        }
        (project / ".boba").mkdir(exist_ok=True)
        (project / ".boba/state.json").write_text(json.dumps(legacy_state, indent=2, sort_keys=True) + "\n")
        rc, summary = request(project, "project.summary")
        require(rc == 0 and summary.get("ok") and summary["revision"] == "r3", f"legacy undo fixture unreadable: {summary}")
        a_commit = commit_multi_a(project, "r3")
        require(a_commit["revision"] == "r4", f"legacy undo + A revision mismatch: {a_commit}")
        both = content_snapshot(project)
        rc, undo_a = history_request(project, "history.undo", "r4")
        require(rc == 0 and undo_a.get("ok") and undo_a["revision"] == "r5", f"legacy undo head undo A failed: {undo_a}")
        assert_content_snapshot(project, original, "legacy undo head undo A")
        rc, undo_legacy_undo = history_request(project, "history.undo", "r5")
        require(rc == 0 and undo_legacy_undo.get("ok") and undo_legacy_undo["revision"] == "r6",
                f"legacy undo record reversal failed: {undo_legacy_undo}")
        target_now = project / "content/scenes/workshop_b.scene.json"
        require(target_now.read_bytes() == changed_bytes, "legacy undo reversal did not restore committed legacy bytes")
        rc, redo_legacy_undo = history_request(project, "history.redo", "r6")
        require(rc == 0 and redo_legacy_undo.get("ok") and redo_legacy_undo["revision"] == "r7",
                f"legacy undo record redo failed: {redo_legacy_undo}")
        require(target_now.read_bytes() == original_bytes, "legacy undo redo did not restore post-undo bytes")
        rc, redo_a = history_request(project, "history.redo", "r7")
        require(rc == 0 and redo_a.get("ok") and redo_a["revision"] == "r8", f"legacy undo redo A failed: {redo_a}")
        assert_content_snapshot(project, both, "legacy undo redo A")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Sequence 6d: an old record that cannot be reconstructed reports explicitly
    # and never mutates state/files or silently skips to an older edit.
    ws, project = fresh_workshop("m431-legacy-insufficient-")
    try:
        target = project / "content/scenes/workshop_b.scene.json"
        original_bytes = target.read_bytes()
        wood4_obj = json.loads(original_bytes)
        wood5_obj = json.loads(original_bytes)
        for node in wood4_obj["nodes"]:
            if node["id"] == "station":
                for comp in node["components"]:
                    if comp["id"] == "inventory":
                        comp["fields"]["inventory.wood"] = 4
                        break
        for node in wood5_obj["nodes"]:
            if node["id"] == "station":
                for comp in node["components"]:
                    if comp["id"] == "inventory":
                        comp["fields"]["inventory.wood"] = 5
                        break
        wood4_bytes = (json.dumps(wood4_obj, indent=2, sort_keys=True) + "\n").encode()
        wood5_bytes = (json.dumps(wood5_obj, indent=2, sort_keys=True) + "\n").encode()
        target.write_bytes(wood5_bytes)
        bogus_hash = "0" * 64
        legacy_bad = {
            "format": "boba.state.v1", "revision": "r3", "next_revision": 4, "next_draft": 1, "next_report": 1,
            "history": [
                {
                    "revision": "r2", "previous": "r1", "kind": "commit",
                    "path": "content/scenes/workshop_b.scene.json", "scene": "scene.workshop_b",
                    "node": "station", "component": "inventory", "type_id": "workshop.inventory",
                    "field": "inventory.wood", "before": 3, "after": 4,
                    "before_hash": hashlib.sha256(original_bytes).hexdigest(),
                    "after_hash": hashlib.sha256(wood4_bytes).hexdigest(), "undo_of": "",
                },
                {
                    "revision": "r3", "previous": "r2", "kind": "commit",
                    "path": "content/scenes/workshop_b.scene.json", "scene": "scene.workshop_b",
                    "node": "station", "component": "inventory", "type_id": "workshop.inventory",
                    "field": "inventory.wood", "before": 4, "after": 5,
                    "before_hash": bogus_hash,
                    "after_hash": hashlib.sha256(wood5_bytes).hexdigest(), "undo_of": "",
                },
            ],
        }
        (project / ".boba").mkdir(exist_ok=True)
        state_path = project / ".boba/state.json"
        state_path.write_text(json.dumps(legacy_bad, indent=2, sort_keys=True) + "\n")
        state_before = state_path.read_bytes()
        content_before = content_snapshot(project)
        rc, broken = history_request(project, "history.undo", "r3")
        require(rc == 3 and code_of(broken) == "BOBA_HISTORY_CORRUPT",
                f"insufficient legacy record not reported explicitly: rc={rc} {broken}")
        require(state_path.read_bytes() == state_before, "insufficient legacy undo mutated state")
        assert_content_snapshot(project, content_before, "insufficient legacy undo left files untouched")
        require(json.loads(state_path.read_text())["revision"] == "r3", "insufficient legacy undo advanced revision")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Sequence 7: external edits before undo/redo refuse without overwriting or advancing history.
    ws, project = fresh_workshop("m431-external-conflict-")
    try:
        pristine_ws, pristine_project = fresh_workshop("m431-external-pristine-")
        try:
            original = content_snapshot(pristine_project)
        finally:
            shutil.rmtree(pristine_ws, ignore_errors=True)
        commit_multi_a(project, "r1")
        a_only = content_snapshot(project)
        single_b_plank(project, "r2")
        a_plus_b = content_snapshot(project)
        plank_path = project / "content/resources/recipe_plank.resource.json"
        external_bytes = b'{"external": "edited"}\n'
        plank_path.write_bytes(external_bytes)
        state_before = (project / ".boba/state.json").read_bytes()
        rc, refused = history_request(project, "history.undo", "r3")
        require(rc == 1 and code_of(refused) == "BOBA_CONFLICT", f"external undo not refused: {refused}")
        require(plank_path.read_bytes() == external_bytes, "refused undo overwrote external bytes")
        require((project / ".boba/state.json").read_bytes() == state_before, "refused undo advanced state")
        planks_a = a_only["content/resources/recipe_plank.resource.json"]
        planks_b = a_plus_b["content/resources/recipe_plank.resource.json"]
        plank_path.write_bytes(planks_b)
        rc, undo_b = history_request(project, "history.undo", "r3")
        require(rc == 0 and undo_b.get("ok") and undo_b["revision"] == "r4", f"restored undo B failed: {undo_b}")
        assert_content_snapshot(project, a_only, "undo B restores A-only snapshot")
        # External edit to B's target before redo B.
        plank_path.write_bytes(b'{"external": "redo blocked"}\n')
        state_before_redo = (project / ".boba/state.json").read_bytes()
        rc, refused_redo = history_request(project, "history.redo", "r4")
        require(rc == 1 and code_of(refused_redo) == "BOBA_CONFLICT", f"external redo not refused: {refused_redo}")
        require(plank_path.read_bytes() == b'{"external": "redo blocked"}\n', "refused redo overwrote external bytes")
        require((project / ".boba/state.json").read_bytes() == state_before_redo, "refused redo advanced state")
        plank_path.write_bytes(planks_a)
        rc, redo_b = history_request(project, "history.redo", "r4")
        require(rc == 0 and redo_b.get("ok") and redo_b["revision"] == "r5", f"redo B after clearing external edit failed: {redo_b}")
        assert_content_snapshot(project, a_plus_b, "redo B restores A+B snapshot")
        rc, undo_b2 = history_request(project, "history.undo", "r5")
        require(rc == 0 and undo_b2.get("ok") and undo_b2["revision"] == "r6", "undo B for external A test failed")
        # External edit to A's scene before undo A.
        target_scene = project / "content/scenes/workshop_b.scene.json"
        scene_a = a_only["content/scenes/workshop_b.scene.json"]
        target_scene.write_bytes(scene_a + b" ")
        state_before_a_undo = (project / ".boba/state.json").read_bytes()
        rc, refused_a = history_request(project, "history.undo", "r6")
        require(rc == 1 and code_of(refused_a) == "BOBA_CONFLICT", f"external A undo not refused: {refused_a}")
        require(target_scene.read_bytes() == scene_a + b" ", "refused A undo overwrote external scene")
        require((project / ".boba/state.json").read_bytes() == state_before_a_undo, "refused A undo advanced state")
        target_scene.write_bytes(scene_a)
        rc, undo_a = history_request(project, "history.undo", "r6")
        require(rc == 0 and undo_a.get("ok") and undo_a["revision"] == "r7", f"undo A after clearing external edit failed: {undo_a}")
        assert_content_snapshot(project, original, "undo A restores original snapshot")
        # Reused destination path before redo A.
        apprentice = project / "content/resources/apprentice.resource.json"
        require(not apprentice.exists(), "undo A left created apprentice file")
        reuse_bytes = b'{"external": "reused path"}\n'
        apprentice.write_bytes(reuse_bytes)
        state_before_reuse_redo = (project / ".boba/state.json").read_bytes()
        rc, refused_reuse = history_request(project, "history.redo", "r7")
        require(rc == 1 and code_of(refused_reuse) == "BOBA_CONFLICT", f"reused-path redo A not refused: {refused_reuse}")
        require(apprentice.read_bytes() == reuse_bytes, "refused redo A overwrote reused external file")
        require((project / ".boba/state.json").read_bytes() == state_before_reuse_redo, "refused redo A advanced state")
        apprentice.unlink()
        rc, redo_a = history_request(project, "history.redo", "r7")
        require(rc == 0 and redo_a.get("ok") and redo_a["revision"] == "r8", f"redo A after clearing reused path failed: {redo_a}")
        assert_content_snapshot(project, a_only, "redo A restores A-only snapshot")
        rc, redo_b_final = history_request(project, "history.redo", "r8")
        require(rc == 0 and redo_b_final.get("ok") and redo_b_final["revision"] == "r9", f"final redo B failed: {redo_b_final}")
        assert_content_snapshot(project, a_plus_b, "final redo B restores A+B snapshot")
        print("ok   - mixed single/multi history follows chronological edit order, legacy records remain navigable, external edits refuse")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def prepare_pending_after_decision(prefix, key="preflight-commit"):
    ws, project = fresh_workshop(prefix)
    draft = prepare_multi_commit(project)
    payload = {
        "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
        "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": key,
    }
    proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": "txn_after_decision"})
    require(proc.returncode == 91, f"preflight template crash expected 91, got {proc.returncode} stderr={proc.stderr!r}")
    require((project / ".boba/txn/manifest.json").exists(), "preflight template has no manifest")
    return ws, project


def clone_workspace(template_ws, template_project, prefix):
    (ROOT / "tmp").mkdir(exist_ok=True)
    ws = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(template_ws, ws, dirs_exist_ok=True)
    return ws, ws / template_project.relative_to(template_ws)


def recovery_fixture_snapshot(project):
    snapshot = {}
    for base in (project / "content", project / ".boba"):
        if not base.exists():
            continue
        for path in sorted(base.rglob("*")):
            if path.is_file():
                snapshot[str(path.relative_to(project))] = path.read_bytes()
    return snapshot


def assert_fixture_unchanged(project, before, label):
    after = recovery_fixture_snapshot(project)
    changed = [rel for rel in sorted(set(before) | set(after)) if before.get(rel) != after.get(rel)]
    require(not changed, f"{label}: recovery changed fixture paths {changed}")


def assert_preflight_conflict_repeatable(project, label):
    before = recovery_fixture_snapshot(project)
    rc, resp = request(project, "project.summary")
    require(rc == 3 and code_of(resp) == "BOBA_RECOVERY_CONFLICT",
            f"{label}: expected repeatable BOBA_RECOVERY_CONFLICT, got rc={rc} {resp}")
    assert_fixture_unchanged(project, before, label)
    require((project / ".boba/txn/manifest.json").exists(), f"{label}: manifest removed on conflict")
    rc2, resp2 = request(project, "project.summary")
    require(rc2 == 3 and code_of(resp2) == "BOBA_RECOVERY_CONFLICT",
            f"{label}: repeated recovery did not refuse: rc={rc2} {resp2}")
    assert_fixture_unchanged(project, before, f"{label} repeat")


def read_manifest_json(project):
    return json.loads((project / ".boba/txn/manifest.json").read_text())


def write_manifest_json(project, obj):
    (project / ".boba/txn/manifest.json").write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")


def case_journal_preflight_before_recovery_writes():
    expected_content = capture_reference_content("m431-preflight-ref-")
    template_ws, template_project = prepare_pending_after_decision("m431-preflight-template-")
    try:
        mutations = []
        def mutation(name):
            def register(fn):
                mutations.append((name, fn))
                return fn
            return register

        @mutation("remove_entry")
        def _(project):
            m = read_manifest_json(project)
            m["entries"] = m["entries"][:-1]
            write_manifest_json(project, m)

        @mutation("empty_entries")
        def _(project):
            m = read_manifest_json(project)
            m["entries"] = []
            write_manifest_json(project, m)

        @mutation("duplicate_index")
        def _(project):
            m = read_manifest_json(project)
            m["entries"][1]["index"] = m["entries"][0]["index"]
            write_manifest_json(project, m)

        @mutation("duplicate_path")
        def _(project):
            m = read_manifest_json(project)
            m["entries"][1]["path"] = m["entries"][0]["path"]
            write_manifest_json(project, m)

        @mutation("duplicate_entry")
        def _(project):
            m = read_manifest_json(project)
            m["entries"].append(dict(m["entries"][0]))
            write_manifest_json(project, m)

        @mutation("change_transaction_identity")
        def _(project):
            m = read_manifest_json(project)
            m["transaction_id"] = "txn-r99"
            write_manifest_json(project, m)

        @mutation("change_revision")
        def _(project):
            m = read_manifest_json(project)
            m["old_revision"] = "r9"
            write_manifest_json(project, m)

        @mutation("change_new_revision")
        def _(project):
            m = read_manifest_json(project)
            m["new_revision"] = "r9"
            write_manifest_json(project, m)

        @mutation("change_kind")
        def _(project):
            m = read_manifest_json(project)
            m["kind"] = "redo"
            write_manifest_json(project, m)

        @mutation("alter_entry_hash")
        def _(project):
            m = read_manifest_json(project)
            m["entries"][0]["after_hash"] = "0" * 64
            write_manifest_json(project, m)

        @mutation("tamper_history_change_hash")
        def _(project):
            m = read_manifest_json(project)
            m["new_state"]["history"][-1]["changes"][0]["after_hash"] = "0" * 64
            write_manifest_json(project, m)

        @mutation("damage_last_stage_after")
        def _(project):
            m = read_manifest_json(project)
            stage_rel = m["entries"][-1]["stage_after"]
            stage_path = project / stage_rel
            require(stage_path.exists(), "last entry stage_after missing before damage")
            stage_path.write_text("damaged staged payload")

        @mutation("damage_last_stage_before")
        def _(project):
            m = read_manifest_json(project)
            stage_rel = m["entries"][-1]["stage_before"]
            stage_path = project / stage_rel
            require(stage_path.exists(), "last entry stage_before missing before damage")
            stage_path.write_text("damaged previous payload")

        @mutation("unrelated_new_state")
        def _(project):
            m = read_manifest_json(project)
            new_state = m["new_state"]
            new_state["history"][-1]["edit_kind"] = "unrelated.tamper"
            (project / ".boba/state.json").write_text(json.dumps(new_state, indent=2, sort_keys=True) + "\n")

        @mutation("newer_state")
        def _(project):
            m = read_manifest_json(project)
            newer = m["new_state"]
            newer["revision"] = "r3"
            newer["next_revision"] = 4
            newer["history"].append({
                "revision": "r3", "previous": "r2", "kind": "commit",
                "path": "content/scenes/workshop_b.scene.json", "scene": "scene.workshop_b",
                "node": "station", "component": "crafting", "type_id": "workshop.recipe_binding",
                "field": "binding.recipe", "before": None, "after": None,
                "before_hash": "", "after_hash": "", "undo_of": "",
                "edit_kind": "property.set", "before_document": None, "after_document": None,
                "txn_id": "r3", "redo_of": "", "changes": [],
            })
            (project / ".boba/state.json").write_text(json.dumps(newer, indent=2, sort_keys=True) + "\n")

        for name, mutate in mutations:
            ws_m, project_m = clone_workspace(template_ws, template_project, f"m431-preflight-{name}-")
            try:
                mutate(project_m)
                assert_preflight_conflict_repeatable(project_m, name)
            finally:
                shutil.rmtree(ws_m, ignore_errors=True)
        print(f"ok   - journal preflight rejects {len(mutations)} corruptions before any recovery write, repeatably, preserving evidence")

        # Legitimate partial publication: first creation already published and its
        # staging consumed; remaining still-needed stages are verified and published.
        ws_p, project_p = clone_workspace(template_ws, template_project, "m431-preflight-partial-")
        try:
            m = read_manifest_json(project_p)
            first = m["entries"][0]
            stage_path = project_p / first["stage_after"]
            target_path = project_p / first["path"]
            require(stage_path.exists() and not target_path.exists(), "partial setup files mismatch")
            target_path.parent.mkdir(parents=True, exist_ok=True)
            os.replace(stage_path, target_path)
            require(not stage_path.exists() and target_path.exists(), "partial publication simulation failed")
            rc, resp = request(project_p, "project.summary")
            require(rc == 0 and resp.get("ok") and resp["revision"] == "r2", f"partial publication recovery failed: {resp}")
            require(not (project_p / ".boba/txn/manifest.json").exists(), "partial recovery left manifest")
            assert_content_matches(project_p, expected_content)
            state = history_state(project_p)
            require(len(state["history"]) == 1 and state["revision"] == "r2", f"partial recovery history mismatch: {state}")
            drafts = json.loads((project_p / ".boba/drafts.json").read_text())
            require(drafts["drafts"] == [], "partial recovery kept committed draft")
        finally:
            shutil.rmtree(ws_p, ignore_errors=True)

        # Already-persisted new state (crash after state save) and a repeated read.
        ws_s, project_s = fresh_workshop("m431-preflight-state-new-")
        try:
            draft = prepare_multi_commit(project_s)
            payload = {
                "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
                "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "state-new-commit",
            }
            proc = raw_request(project_s, payload, {"BOBA_TEST_CRASH_POINT": "txn_after_state_save"})
            require(proc.returncode == 140, f"state-new crash expected 140, got {proc.returncode} stderr={proc.stderr!r}")
            rc, resp = request(project_s, "project.summary")
            require(rc == 0 and resp.get("ok") and resp["revision"] == "r2", f"new-state recovery failed: {resp}")
            state_after_first = (project_s / ".boba/state.json").read_bytes()
            receipts_after_first = (project_s / ".boba/txn/receipts.json").read_bytes()
            require(not (project_s / ".boba/txn/manifest.json").exists(), "new-state recovery left manifest")
            assert_content_matches(project_s, expected_content)
            state = history_state(project_s)
            require(len(state["history"]) == 1, "new-state recovery duplicated history")
            rc, resp2 = request(project_s, "project.summary")
            require(rc == 0 and resp2.get("ok") and resp2["revision"] == "r2", "second read after recovery failed")
            require((project_s / ".boba/state.json").read_bytes() == state_after_first, "second read rewrote state")
            require((project_s / ".boba/txn/receipts.json").read_bytes() == receipts_after_first, "second read rewrote receipts")
            require(len(history_state(project_s)["history"]) == 1, "second read duplicated history")
        finally:
            shutil.rmtree(ws_s, ignore_errors=True)

        # Unrelated draft and receipt handling.
        ws_d, project_d = fresh_workshop("m431-preflight-otherdraft-")
        try:
            target_draft = begin(project_d, "r1", "multi")["transaction"]
            rc, b = batch(project_d, target_draft, "r1", 0, workshop_ops())
            require(rc == 0 and b.get("ok"), f"other-draft setup batch failed: {b}")
            unrelated_draft = begin(project_d, "r1", "multi")["transaction"]
            drafts_before = json.loads((project_d / ".boba/drafts.json").read_text())
            unrelated_obj = [d for d in drafts_before["drafts"] if d["id"] == unrelated_draft][0]
            payload = {
                "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": target_draft,
                "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "other-draft-commit",
            }
            proc = raw_request(project_d, payload, {"BOBA_TEST_CRASH_POINT": "txn_after_decision"})
            require(proc.returncode == 91, f"other-draft crash expected 91, got {proc.returncode}")
            # Cloning this pending fixture lets us tamper draft_id while keeping both drafts.
            ws_t, project_t = clone_workspace(ws_d, project_d, "m431-preflight-draft-tamper-")
            try:
                m = read_manifest_json(project_t)
                m["draft_id"] = unrelated_draft
                write_manifest_json(project_t, m)
                assert_preflight_conflict_repeatable(project_t, "unrelated_draft_id")
            finally:
                shutil.rmtree(ws_t, ignore_errors=True)
            rc, resp = request(project_d, "project.summary")
            require(rc == 0 and resp.get("ok") and resp["revision"] == "r2", f"unrelated draft recovery failed: {resp}")
            drafts_after = json.loads((project_d / ".boba/drafts.json").read_text())
            require([d["id"] for d in drafts_after["drafts"]] == [unrelated_draft], f"unrelated draft not preserved: {drafts_after}")
            require(drafts_after["drafts"][0] == unrelated_obj, "unrelated draft contents changed")
            assert_content_matches(project_d, expected_content)
        finally:
            shutil.rmtree(ws_d, ignore_errors=True)

        ws_r, project_r = clone_workspace(template_ws, template_project, "m431-preflight-receipts-")
        try:
            m = read_manifest_json(project_r)
            receipts_path = project_r / ".boba/txn/receipts.json"
            unrelated_entry = {
                "scope": "unrelated|scope", "transaction_id": "txn-other", "kind": "commit",
                "request_hash": "unrelatedhash", "response": {"ok": True, "revision": "r9", "result": {}},
            }
            receipts_path.write_text(json.dumps({"format": "boba.receipts.v1", "entries": [unrelated_entry]}, indent=2, sort_keys=True) + "\n")
            rc, resp = request(project_r, "project.summary")
            require(rc == 0 and resp.get("ok") and resp["revision"] == "r2", f"unrelated receipt recovery failed: {resp}")
            receipts_after = json.loads(receipts_path.read_text())
            scopes = [e["scope"] for e in receipts_after["entries"]]
            require("unrelated|scope" in scopes and m["receipt_scope"] in scopes, f"receipt scopes mismatch: {scopes}")
            preserved = [e for e in receipts_after["entries"] if e["scope"] == "unrelated|scope"][0]
            require(preserved == unrelated_entry, "unrelated receipt was modified")
            require(len(history_state(project_r)["history"]) == 1, "unrelated receipt recovery duplicated history")
        finally:
            shutil.rmtree(ws_r, ignore_errors=True)

        ws_bad, project_bad = clone_workspace(template_ws, template_project, "m431-preflight-badreceipt-")
        try:
            m = read_manifest_json(project_bad)
            receipts_path = project_bad / ".boba/txn/receipts.json"
            conflicting_entry = {
                "scope": m["receipt_scope"], "transaction_id": "txn-unrelated", "kind": m["kind"],
                "request_hash": m["request_hash"], "response": m["response"],
            }
            receipts_path.write_text(json.dumps({"format": "boba.receipts.v1", "entries": [conflicting_entry]}, indent=2, sort_keys=True) + "\n")
            assert_preflight_conflict_repeatable(project_bad, "unrelated_same_scope_receipt")
        finally:
            shutil.rmtree(ws_bad, ignore_errors=True)
    finally:
        shutil.rmtree(template_ws, ignore_errors=True)

def no_journal_leftovers(project):
    require(not (project / ".boba/txn/manifest.json").exists(), "journal manifest left behind")
    stage_files = []
    stage_dir = project / ".boba/txn/stage"
    if stage_dir.exists():
        stage_files = [str(p.relative_to(project)) for p in stage_dir.rglob("*") if p.is_file()]
    require(not stage_files, f"staging files left behind: {stage_files}")
    require(not list(project.rglob("*.tmp.*")), "temp files left behind")


def assert_receipt_saved(project, scope):
    receipts_path = project / ".boba/txn/receipts.json"
    require(receipts_path.exists(), "transaction receipts file missing")
    receipts = json.loads(receipts_path.read_text())
    require(any(e["scope"] == scope for e in receipts["entries"]), f"receipt scope missing: {scope}")


def case_io_fault_injection_and_recovery():
    expected_content = capture_reference_content("m431-io-ref-")
    predecision_points = [
        ("stage_write", "BOBA_IO", 1),
        ("stage_sync", "BOBA_IO", 1),
    ]
    postdecision_points = [
        ("decision_sync", "BOBA_RECOVERY_REQUIRED", 3),
        ("target_rename", "BOBA_RECOVERY_REQUIRED", 3),
        ("state_publish", "BOBA_RECOVERY_REQUIRED", 3),
        ("state_sync", "BOBA_RECOVERY_REQUIRED", 3),
        ("receipt_publish", "BOBA_RECOVERY_REQUIRED", 3),
        ("receipt_sync", "BOBA_RECOVERY_REQUIRED", 3),
    ]
    for point, expected_code, expected_rc in predecision_points + postdecision_points:
        ws, project = fresh_workshop(f"m431-io-{point}-")
        try:
            draft = prepare_multi_commit(project)
            baseline_content = content_snapshot(project)
            state_before = (project / ".boba/state.json").read_bytes() if (project / ".boba/state.json").exists() else b""
            drafts_before = (project / ".boba/drafts.json").read_bytes()
            payload = {
                "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
                "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": f"io-key-{point}",
            }
            proc = raw_request(project, payload, {"BOBA_TEST_IO_FAIL_POINT": point})
            require(proc.returncode == expected_rc, f"{point}: expected rc {expected_rc}, got {proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}")
            fail_resp = json.loads(proc.stdout)
            require(not fail_resp.get("ok") and code_of(fail_resp) == expected_code,
                    f"{point}: expected failure code {expected_code}, got {fail_resp}")
            manifest = project / ".boba/txn/manifest.json"
            if point in ("stage_write", "stage_sync"):
                require(not manifest.exists(), f"{point}: pre-decision failure left manifest")
                no_journal_leftovers(project)
                require((project / ".boba/drafts.json").read_bytes() == drafts_before, f"{point}: draft changed before decision failure")
                if state_before:
                    require((project / ".boba/state.json").read_bytes() == state_before, f"{point}: state changed before decision failure")
                assert_content_snapshot(project, baseline_content, f"{point} predecision files")
                rc, retry = request(project, "draft.commit", transaction=draft, expected_revision="r1",
                                    expected_draft_version=1, idempotency_key=f"io-key-{point}-retry")
                require(rc == 0 and retry.get("ok") and retry["revision"] == "r2", f"{point}: retry after clear failed: {retry}")
                assert_content_snapshot(project, expected_content, f"{point} retry files")
                state = history_state(project)
                require(state["revision"] == "r2" and len(state["history"]) == 1, f"{point}: retry state mismatch")
                no_journal_leftovers(project)
            else:
                require(manifest.exists(), f"{point}: post-decision failure removed manifest")
                manifest_obj = json.loads(manifest.read_text())
                require(manifest_obj.get("decision") is True, f"{point}: decision flag not durable true")
                stage_files = [p for p in (project / ".boba/txn/stage").rglob("*") if p.is_file()]
                require(stage_files, f"{point}: post-decision failure erased staging")
                if point == "decision_sync":
                    assert_content_snapshot(project, baseline_content, f"{point} files before recovery")
                    state_now = history_state(project)
                    require(state_now["revision"] == "r1" and len(state_now["history"]) == 0,
                            f"{point}: decision sync failure published state early")
                # Restart/next request clears the fault and rolls recovery forward.
                rc, recovered = request(project, "project.summary")
                require(rc == 0 and recovered.get("ok") and recovered["revision"] == "r2",
                        f"{point}: restart recovery failed: {recovered}")
                assert_content_snapshot(project, expected_content, f"{point} recovered files")
                state = history_state(project)
                require(state["revision"] == "r2" and len(state["history"]) == 1,
                        f"{point}: recovered history mismatch: {state}")
                drafts = json.loads((project / ".boba/drafts.json").read_text())
                require(drafts["drafts"] == [], f"{point}: committed draft not removed")
                no_journal_leftovers(project)
                assert_receipt_saved(project, manifest_obj["receipt_scope"])
                # Keyed retry after recovery returns the same accepted result.
                rc, retried = request(project, "draft.commit", transaction=draft, expected_revision="r1",
                                     expected_draft_version=1, idempotency_key=f"io-key-{point}")
                require(rc == 0 and retried.get("ok") and retried["revision"] == "r2",
                        f"{point}: keyed retry after recovery failed: {retried}")
                require(len(history_state(project)["history"]) == 1, f"{point}: keyed retry duplicated history")
        finally:
            shutil.rmtree(ws, ignore_errors=True)
    print(f"ok   - injected I/O faults ({len(predecision_points)} pre-decision, {len(postdecision_points)} post-decision) preserve evidence and recover on retry")

    # Undo removal fault: undo of a created variant fails at removal, preserves
    # the journal, and the next request converges to the original bytes.
    ws_u, project_u = fresh_workshop("m431-io-undo-remove-")
    try:
        original = content_snapshot(project_u)
        commit_multi_a(project_u, "r1")
        a_content = content_snapshot(project_u)
        undo_payload = {
            "protocol": "boba.v1", "id": "undo", "op": "history.undo",
            "expected_revision": "r2", "idempotency_key": "io-undo-key",
        }
        proc = raw_request(project_u, undo_payload, {"BOBA_TEST_IO_FAIL_POINT": "undo_remove"})
        require(proc.returncode == 3, f"undo_remove: expected rc 3, got {proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}")
        fail = json.loads(proc.stdout)
        require(not fail.get("ok") and code_of(fail) == "BOBA_RECOVERY_REQUIRED", f"undo_remove failure mismatch: {fail}")
        require((project_u / "content/resources/apprentice.resource.json").exists(), "undo_remove failure removed file before recovery")
        require(history_state(project_u)["revision"] == "r2", "undo_remove failure advanced state")
        manifest = project_u / ".boba/txn/manifest.json"
        require(manifest.exists(), "undo_remove failure lost manifest")
        scope = json.loads(manifest.read_text())["receipt_scope"]
        rc, recovered = request(project_u, "project.summary")
        require(rc == 0 and recovered.get("ok") and recovered["revision"] == "r3", f"undo_remove recovery failed: {recovered}")
        assert_content_snapshot(project_u, original, "undo_remove recovered files")
        state = history_state(project_u)
        require(state["revision"] == "r3" and len(state["history"]) == 2 and state.get("redo_stack") == ["r2"],
                f"undo_remove recovered state mismatch: {state}")
        no_journal_leftovers(project_u)
        assert_receipt_saved(project_u, scope)
        proc_retry = raw_request(project_u, undo_payload)
        require(proc_retry.returncode == 0, f"undo_remove keyed retry failed: rc={proc_retry.returncode} out={proc_retry.stdout!r}")
        retry_data = json.loads(proc_retry.stdout)
        require(retry_data.get("ok") and retry_data["revision"] == "r3" and len(history_state(project_u)["history"]) == 2,
                f"undo_remove keyed retry re-ran or duplicated history: {retry_data}")
        assert_content_snapshot(project_u, original, "undo_remove keyed retry files")
        rc, redo = request(project_u, "history.redo", expected_revision="r3")
        require(rc == 0 and redo.get("ok") and redo["revision"] == "r4", f"redo after undo_remove recovery failed: {redo}")
        assert_content_snapshot(project_u, a_content, "undo_remove redo files")
    finally:
        shutil.rmtree(ws_u, ignore_errors=True)

    # Faults during recovery itself: restart retries converge without duplicate history.
    ws_r, project_r = prepare_pending_after_decision("m431-io-recovery-fault-", key="io-recovery-key")
    try:
        manifest = project_r / ".boba/txn/manifest.json"
        manifest_obj = json.loads(manifest.read_text())
        rc, failed = request(project_r, "project.summary", extra_env={"BOBA_TEST_IO_FAIL_POINT": "target_rename"})
        require(rc == 3 and code_of(failed) == "BOBA_RECOVERY_REQUIRED", f"recovery target_rename fault mismatch: rc={rc} {failed}")
        require(manifest.exists(), "recovery target_rename fault lost manifest")
        require(history_state(project_r)["revision"] == "r1", "recovery target_rename fault saved state")
        rc, failed2 = request(project_r, "project.summary", extra_env={"BOBA_TEST_IO_FAIL_POINT": "state_publish"})
        require(rc == 3 and code_of(failed2) == "BOBA_RECOVERY_REQUIRED", f"recovery state_publish fault mismatch: rc={rc} {failed2}")
        require(manifest.exists(), "recovery state_publish fault lost manifest")
        require(history_state(project_r)["revision"] == "r1", "recovery state_publish fault saved state")
        rc, failed3 = request(project_r, "project.summary", extra_env={"BOBA_TEST_IO_FAIL_POINT": "receipt_publish"})
        require(rc == 3 and code_of(failed3) == "BOBA_RECOVERY_REQUIRED", f"recovery receipt_publish fault mismatch: rc={rc} {failed3}")
        require(manifest.exists(), "recovery receipt_publish fault lost manifest")
        require(history_state(project_r)["revision"] == "r2", "recovery receipt_publish fault did not persist state")
        rc, recovered = request(project_r, "project.summary")
        require(rc == 0 and recovered.get("ok") and recovered["revision"] == "r2", f"recovery after clearing faults failed: {recovered}")
        state = history_state(project_r)
        require(state["revision"] == "r2" and len(state["history"]) == 1, "recovery fault retry duplicated history")
        no_journal_leftovers(project_r)
        assert_receipt_saved(project_r, manifest_obj["receipt_scope"])
        assert_content_matches(project_r, expected_content)
    finally:
        shutil.rmtree(ws_r, ignore_errors=True)

    # Legacy single-document publication reports post-rename sync failures honestly.
    ws_l, project_l = fresh_workshop("m431-io-legacy-single-")
    try:
        draft_l = begin(project_l, "r1")["transaction"]
        rc, edited_l = request(project_l, "property.set", {
            "scene": "scene.workshop_b", "node": "station", "component": "station",
            "field": "station.enabled", "value": False,
        }, transaction=draft_l, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and edited_l.get("ok"), f"legacy single edit failed: {edited_l}")
        proc_l = raw_request(project_l, {
            "protocol": "boba.v1", "id": "sl", "op": "draft.commit", "transaction": draft_l,
            "expected_revision": "r1", "expected_draft_version": 1,
        }, {"BOBA_TEST_IO_FAIL_POINT": "state_sync"})
        require(proc_l.returncode == 3, f"legacy single state_sync expected rc 3, got {proc_l.returncode} out={proc_l.stdout!r} err={proc_l.stderr!r}")
        resp_l = json.loads(proc_l.stdout)
        require(not resp_l.get("ok") and code_of(resp_l) == "BOBA_RECOVERY_REQUIRED", f"legacy single sync failure mismatch: {resp_l}")
        require((project_l / ".boba/recovery.json").exists(), "legacy single sync failure erased recovery evidence")
        rc, rec_l = request(project_l, "project.summary")
        require(rc == 0 and rec_l.get("ok") and rec_l["revision"] == "r2", f"legacy single recovery after sync fault failed: {rec_l}")
        require(not (project_l / ".boba/recovery.json").exists(), "legacy single recovery did not clear recovery record")
        content_l = json.loads((project_l / "content/scenes/workshop_b.scene.json").read_text())
        station = [c for c in content_l["nodes"][0]["components"] if c["id"] == "station"][0]
        require(station["fields"]["station.enabled"] is False, "legacy single retry did not preserve edited value")
        require(len(history_state(project_l)["history"]) == 1, "legacy single recovery duplicated history")
    finally:
        shutil.rmtree(ws_l, ignore_errors=True)
    print("ok   - undo removal, recovery-time faults and legacy publication sync failure recover on retry")

def make_batch_request(draft, key, operations, req_id="batch", expected_revision="r1", expected_draft_version=0):
    return {
        "protocol": "boba.v1", "id": req_id, "op": "draft.batch", "transaction": draft,
        "expected_revision": expected_revision, "expected_draft_version": expected_draft_version,
        "idempotency_key": key, "args": {"operations": operations},
    }


def read_draft_store_json(project):
    return json.loads((project / ".boba/drafts.json").read_text())


def find_draft_json(project, draft_id):
    for item in read_draft_store_json(project)["drafts"]:
        if item["id"] == draft_id:
            return item
    return None


def batch_replay_scopes(project):
    return [r["scope"] for r in read_draft_store_json(project).get("replays", [])]


def case_draft_batch_retry_atomicity():
    # Changed batch: crash immediately before atomic draft+replay persistence.
    ws, project = fresh_workshop("m431-batch-before-persist-")
    try:
        baseline = content_snapshot(project)
        draft = begin(project, "r1", "multi")["transaction"]
        payload = make_batch_request(draft, "batch-before-key", [rset_op("recipe.plank", "recipe.wood_cost", 4)])
        before_drafts = (project / ".boba/drafts.json").read_bytes()
        proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": "draft_batch_before_persist"})
        require(proc.returncode == 100, f"before-persist crash expected 100, got {proc.returncode} stderr={proc.stderr!r}")
        require((project / ".boba/drafts.json").read_bytes() == before_drafts, "before-persist crash changed drafts bytes")
        require(find_draft_json(project, draft)["version"] == 0, "before-persist crash advanced draft version")
        require(batch_replay_scopes(project) == [], "before-persist crash persisted replay")
        assert_content_snapshot(project, baseline, "before-persist crash authored files")
        proc_retry = raw_request(project, payload)
        require(proc_retry.returncode == 0, f"retry after before-persist crash failed: rc={proc_retry.returncode} out={proc_retry.stdout!r} err={proc_retry.stderr!r}")
        first = json.loads(proc_retry.stdout)
        require(first.get("ok") and first["result"]["draft_version"] == 1 and first["result"]["changed"] is True,
                f"before-persist retry response mismatch: {first}")
        scope = f"draft.batch|{draft}|batch-before-key"
        require(batch_replay_scopes(project) == [scope], f"before-persist retry replay ledger mismatch: {batch_replay_scopes(project)}")
        require(find_draft_json(project, draft)["version"] == 1, "before-persist retry did not persist version 1 once")
        proc_again = raw_request(project, payload)
        require(proc_again.returncode == 0, f"second keyed retry failed: rc={proc_again.returncode}")
        again = json.loads(proc_again.stdout)
        require(again.get("ok") and again["result"] == first["result"], f"second keyed retry did not replay: {again}")
        require(find_draft_json(project, draft)["version"] == 1, "second keyed retry incremented draft version")
        require(len(batch_replay_scopes(project)) == 1, "second keyed retry duplicated replay ledger entry")
        assert_content_snapshot(project, baseline, "before-persist retry authored files")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Changed batch: crash after durable draft+replay persistence, before response delivery.
    ws, project = fresh_workshop("m431-batch-after-persist-")
    try:
        baseline = content_snapshot(project)
        draft = begin(project, "r1", "multi")["transaction"]
        payload = make_batch_request(draft, "batch-after-key", [rset_op("recipe.plank", "recipe.wood_cost", 4)])
        proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": "draft_batch_after_persist"})
        require(proc.returncode == 101, f"after-persist crash expected 101, got {proc.returncode} stderr={proc.stderr!r}")
        require(find_draft_json(project, draft)["version"] == 1, "after-persist crash did not persist draft version")
        scope = f"draft.batch|{draft}|batch-after-key"
        require(batch_replay_scopes(project) == [scope], f"after-persist replay missing: {batch_replay_scopes(project)}")
        require((project / ".boba/idempotency.json").exists() is False, "after-persist crash unexpectedly saved generic idempotency store")
        assert_content_snapshot(project, baseline, "after-persist crash authored files")
        proc_retry = raw_request(project, payload)
        require(proc_retry.returncode == 0, f"retry after after-persist crash failed: rc={proc_retry.returncode} out={proc_retry.stdout!r} err={proc_retry.stderr!r}")
        retried = json.loads(proc_retry.stdout)
        require(retried.get("ok") and retried["result"]["draft_version"] == 1 and retried["result"]["changed"] is True,
                f"after-persist retry response mismatch: {retried}")
        require(find_draft_json(project, draft)["version"] == 1 and batch_replay_scopes(project) == [scope],
                "after-persist retry duplicated persistence")
        assert_content_snapshot(project, baseline, "after-persist retry authored files")
        # Remove the draft; its accepted replay remains retained in drafts.json.
        rc, discarded = request(project, "draft.discard", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and discarded.get("ok"), f"discard after keyed batch failed: {discarded}")
        require(read_draft_store_json(project)["drafts"] == [], "discard kept draft")
        require(batch_replay_scopes(project) == [scope], "discard erased retained replay ledger")
        proc_after_remove = raw_request(project, payload)
        require(proc_after_remove.returncode == 0, f"retry after draft removal failed: rc={proc_after_remove.returncode} out={proc_after_remove.stdout!r}")
        after_remove = json.loads(proc_after_remove.stdout)
        require(after_remove.get("ok") and after_remove["result"] == retried["result"],
                f"retry after draft removal did not replay: {after_remove}")
        require(read_draft_store_json(project)["drafts"] == [] and batch_replay_scopes(project) == [scope],
                "retry after draft removal mutated draft/replay store")
        assert_content_snapshot(project, baseline, "after draft removal replay authored files")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # No-op batches persist replay info without bumping version, before and after crash points.
    ws, project = fresh_workshop("m431-batch-noop-")
    try:
        baseline = content_snapshot(project)
        draft = begin(project, "r1", "multi")["transaction"]
        noop_ops = [rset_op("recipe.plank", "recipe.wood_cost", 2)]
        payload_before = make_batch_request(draft, "noop-before-key", noop_ops)
        before_drafts = (project / ".boba/drafts.json").read_bytes()
        proc = raw_request(project, payload_before, {"BOBA_TEST_CRASH_POINT": "draft_batch_before_persist"})
        require(proc.returncode == 100, f"no-op before-persist crash expected 100, got {proc.returncode}")
        require((project / ".boba/drafts.json").read_bytes() == before_drafts, "no-op before-persist crash changed drafts")
        proc_retry = raw_request(project, payload_before)
        require(proc_retry.returncode == 0, f"no-op before-persist retry failed: {proc_retry.stdout!r}")
        noop_before_resp = json.loads(proc_retry.stdout)
        require(noop_before_resp.get("ok") and noop_before_resp["result"]["changed"] is False and noop_before_resp["result"]["draft_version"] == 0,
                f"no-op retry response mismatch: {noop_before_resp}")
        require(find_draft_json(project, draft)["version"] == 0, "no-op retry bumped version")
        require(f"draft.batch|{draft}|noop-before-key" in batch_replay_scopes(project), "no-op replay not persisted")
        payload_after = make_batch_request(draft, "noop-after-key", noop_ops)
        proc_after = raw_request(project, payload_after, {"BOBA_TEST_CRASH_POINT": "draft_batch_after_persist"})
        require(proc_after.returncode == 101, f"no-op after-persist crash expected 101, got {proc_after.returncode}")
        require(find_draft_json(project, draft)["version"] == 0, "no-op after-persist crash bumped version")
        require(batch_replay_scopes(project) == [f"draft.batch|{draft}|noop-before-key", f"draft.batch|{draft}|noop-after-key"],
                f"no-op replay ledger mismatch: {batch_replay_scopes(project)}")
        proc_after_retry = raw_request(project, payload_after)
        require(proc_after_retry.returncode == 0, f"no-op after-persist retry failed: {proc_after_retry.stdout!r}")
        noop_after_resp = json.loads(proc_after_retry.stdout)
        require(noop_after_resp.get("ok") and noop_after_resp["result"]["changed"] is False and noop_after_resp["result"]["draft_version"] == 0,
                f"no-op after-persist retry mismatch: {noop_after_resp}")
        require(len(batch_replay_scopes(project)) == 2, "no-op after-persist retry duplicated replay")
        assert_content_snapshot(project, baseline, "no-op authored files")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Replay ledger survives later draft edits; different payload under same key conflicts.
    ws, project = fresh_workshop("m431-batch-later-edit-")
    try:
        baseline = content_snapshot(project)
        draft = begin(project, "r1", "multi")["transaction"]
        payload = make_batch_request(draft, "later-key", [rset_op("recipe.plank", "recipe.wood_cost", 4)])
        proc = raw_request(project, payload)
        require(proc.returncode == 0, "later-edit keyed batch failed")
        first = json.loads(proc.stdout)
        require(first.get("ok") and first["result"]["draft_version"] == 1, f"later-edit first response mismatch: {first}")
        rc, second = batch(project, draft, "r1", 1, [rset_op("recipe.plank", "recipe.duration_ticks", 3)])
        require(rc == 0 and second.get("ok") and second["draft_version"] == 2, f"later unkeyed edit failed: {second}")
        # Drop generic idempotency store to prove drafts.json replay ledger is sufficient.
        idem_path = project / ".boba/idempotency.json"
        if idem_path.exists():
            idem_path.unlink()
        assert_content_snapshot(project, baseline, "later-edit authored files")
        proc_replay = raw_request(project, payload)
        require(proc_replay.returncode == 0, f"later-edit replay failed: {proc_replay.stdout!r}")
        replayed = json.loads(proc_replay.stdout)
        require(replayed.get("ok") and replayed["result"] == first["result"],
                f"later-edit replay result mismatch: {replayed}")
        current = find_draft_json(project, draft)
        require(current["version"] == 2, f"later-edit replay changed current version: {current['version']}")
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff.get("ok") and diff["result"]["change_count"] == 2, f"later-edit replay changed draft: {diff}")
        conflict_payload = make_batch_request(draft, "later-key", [rset_op("recipe.plank", "recipe.wood_cost", 5)])
        proc_conflict = raw_request(project, conflict_payload)
        conflict = json.loads(proc_conflict.stdout)
        require(proc_conflict.returncode == 1 and code_of(conflict) == "BOBA_IDEMPOTENCY_CONFLICT",
                f"later-edit same-key different payload not rejected: {conflict}")
        require(find_draft_json(project, draft)["version"] == 2, "later-edit conflict mutated draft version")
        assert_content_snapshot(project, baseline, "later-edit conflict authored files")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Storage failures: draft persistence, generic idempotency publish, and post-rename sync.
    ws, project = fresh_workshop("m431-batch-storage-fail-")
    try:
        baseline = content_snapshot(project)
        draft = begin(project, "r1", "multi")["transaction"]
        payload = make_batch_request(draft, "storage-draft-key", [rset_op("recipe.plank", "recipe.wood_cost", 4)])
        before_drafts = (project / ".boba/drafts.json").read_bytes()
        proc_fail = raw_request(project, payload, {"BOBA_TEST_IO_FAIL_POINT": "draft_batch_save"})
        fail_resp = json.loads(proc_fail.stdout)
        require(proc_fail.returncode == 1 and code_of(fail_resp) == "BOBA_IO",
                f"draft-batch save failure mismatch: rc={proc_fail.returncode} {fail_resp}")
        require((project / ".boba/drafts.json").read_bytes() == before_drafts, "draft-batch save failure mutated drafts")
        assert_content_snapshot(project, baseline, "draft-batch save failure files")
        proc_retry = raw_request(project, payload)
        require(proc_retry.returncode == 0 and json.loads(proc_retry.stdout).get("ok"), "draft-batch retry after save failure failed")
        require(find_draft_json(project, draft)["version"] == 1, "draft-batch retry after save failure version mismatch")

        idem_existing = project / ".boba/idempotency.json"
        if idem_existing.exists():
            idem_existing.unlink()
        noop_draft = begin(project, "r1", "multi")["transaction"]
        noop_payload = make_batch_request(
            noop_draft, "storage-idem-key", [rset_op("recipe.plank", "recipe.wood_cost", 2)],
            expected_draft_version=0,
        )
        proc_idem_fail = raw_request(project, noop_payload, {"BOBA_TEST_IO_FAIL_POINT": "idempotency_publish"})
        idem_fail = json.loads(proc_idem_fail.stdout)
        require(proc_idem_fail.returncode == 1 and not idem_fail.get("ok") and code_of(idem_fail) == "BOBA_IO",
                f"idempotency publish failure returned success or wrong code: rc={proc_idem_fail.returncode} {idem_fail}")
        require(find_draft_json(project, noop_draft)["version"] == 0, "idempotency publish failure changed no-op draft version")
        require(len(batch_replay_scopes(project)) == 2, f"idempotency publish failure lost draft replay: {batch_replay_scopes(project)}")
        require(not (project / ".boba/idempotency.json").exists(), "idempotency publish failure unexpectedly wrote generic store")
        assert_content_snapshot(project, baseline, "idempotency publish failure files")
        proc_idem_retry = raw_request(project, noop_payload)
        require(proc_idem_retry.returncode == 0, f"retry after idempotency publish failure failed: {proc_idem_retry.stdout!r}")
        idem_retry = json.loads(proc_idem_retry.stdout)
        require(idem_retry.get("ok") and idem_retry["result"]["changed"] is False and idem_retry["result"]["draft_version"] == 0,
                f"retry after idempotency failure mismatch: {idem_retry}")
        require(find_draft_json(project, noop_draft)["version"] == 0 and len(batch_replay_scopes(project)) == 2,
                "retry after idempotency failure duplicated mutation/replay")
        require((project / ".boba/idempotency.json").exists(), "successful retry did not persist generic idempotency store")

        # Post-rename directory-sync failure at drafts.json: operation reports failure,
        # durable draft/replay survives, identical retry replays without double bump.
        sync_payload = make_batch_request(draft, "storage-sync-key", [rset_op("recipe.plank", "recipe.wood_cost", 5)], expected_draft_version=1)
        proc_sync = raw_request(project, sync_payload, {"BOBA_TEST_IO_FAIL_POINT": "draft_sync"})
        sync_resp = json.loads(proc_sync.stdout)
        require(proc_sync.returncode == 1 and not sync_resp.get("ok") and code_of(sync_resp) == "BOBA_IO",
                f"draft sync failure reported success/wrong code: rc={proc_sync.returncode} {sync_resp}")
        require(find_draft_json(project, draft)["version"] == 2, "draft sync failure did not leave durable renamed draft")
        require("draft.batch|" + draft + "|storage-sync-key" in batch_replay_scopes(project),
                "draft sync failure lost replay info")
        proc_sync_retry = raw_request(project, sync_payload)
        require(proc_sync_retry.returncode == 0, f"retry after draft sync failure failed: {proc_sync_retry.stdout!r}")
        sync_retry = json.loads(proc_sync_retry.stdout)
        require(sync_retry.get("ok") and sync_retry["result"]["draft_version"] == 2,
                f"retry after draft sync failure mismatch: {sync_retry}")
        require(find_draft_json(project, draft)["version"] == 2, "retry after draft sync failure incremented version again")
        assert_content_snapshot(project, baseline, "draft sync failure authored files")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # Concurrent duplicate keyed requests apply once (create is not reapplied).
    ws, project = fresh_workshop("m431-batch-concurrent-")
    try:
        baseline = content_snapshot(project)
        draft = begin(project, "r1", "multi")["transaction"]
        ops = [{
            "op": "resource.create",
            "args": {
                "id": "recipe.concurrent", "type": "workshop.recipe_definition",
                "path": "content/resources/concurrent.resource.json",
                "fields": {"recipe.wood_cost": 2, "recipe.duration_ticks": 1, "recipe.output_planks": 1},
            },
        }]
        payload = make_batch_request(draft, "concurrent-key", ops, req_id="concurrent")
        first_proc = spawn_request(project, payload)
        second_proc = spawn_request(project, payload)
        out1, err1 = communicate_bounded(first_proc, 15, "concurrent batch 1")
        out2, err2 = communicate_bounded(second_proc, 15, "concurrent batch 2")
        require(first_proc.returncode == 0 and second_proc.returncode == 0,
                f"concurrent duplicate batch exits mismatch: {first_proc.returncode}/{second_proc.returncode} err1={err1!r} err2={err2!r}")
        data1 = json.loads(out1)
        data2 = json.loads(out2)
        require(data1.get("ok") and data2.get("ok"), f"concurrent duplicate batch not both ok: {data1} {data2}")
        require(data1["result"] == data2["result"], f"concurrent duplicate results differ: {data1} {data2}")
        require(data1["result"]["draft_version"] == 1 and data1["result"]["changed"] is True,
                f"concurrent duplicate applied more than once: {data1}")
        current = find_draft_json(project, draft)
        require(current["version"] == 1, f"concurrent duplicate draft version mismatch: {current['version']}")
        new_resources = [r for r in current.get("resources", []) if r.get("resource_id") == "recipe.concurrent"]
        require(len(new_resources) == 1, f"concurrent duplicate created resource more than once: {new_resources}")
        require(len(batch_replay_scopes(project)) == 1, "concurrent duplicate duplicated replay ledger")
        require(not (project / "content/resources/concurrent.resource.json").exists(), "batch wrote authored file before commit")
        assert_content_snapshot(project, baseline, "concurrent duplicate authored files")
        rc, committed = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and committed.get("ok") and committed["revision"] == "r2", f"concurrent batch commit failed: {committed}")
        require((project / "content/resources/concurrent.resource.json").exists(), "commit did not create authored file")
        require(len(history_state(project)["history"]) == 1, "concurrent batch commit history mismatch")
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    print("ok   - accepted draft batches persist draft+replay atomically, replay across edits/removal, conflict, and apply once concurrently")

def workshop_binding_asset(project):
    scene = json.loads((project / "content/scenes/workshop_b.scene.json").read_text())
    for node in scene["nodes"]:
        if node["id"] == "station":
            for comp in node["components"]:
                if comp["id"] == "crafting":
                    return comp["fields"]["binding.recipe"]["$asset"]
    raise AssertionError("workshop_b crafting binding missing")


def assert_workshop_baseline_view(project, expected_baseline):
    assert_content_snapshot(project, expected_baseline, "workshop baseline bytes")
    apprentice = project / "content/resources/apprentice.resource.json"
    require(not apprentice.exists(), "baseline unexpectedly has created variant")
    plank = json.loads((project / "content/resources/recipe_plank.resource.json").read_text())
    require(plank.get("id") == "recipe.plank" and plank["fields"]["recipe.wood_cost"] == 2,
            f"baseline stable ID/cost mismatch: {plank}")
    require(workshop_binding_asset(project) == "recipe.plank", "baseline binding not recipe.plank")
    rc, plank_ins = request(project, "resource.inspect", {"resource": "recipe.plank"})
    require(rc == 0 and plank_ins.get("ok") and plank_ins["result"]["resolved"]["fields"]["recipe.wood_cost"] == 2,
            f"baseline resource.inspect mismatch: {plank_ins}")
    rc, missing = request(project, "resource.inspect", {"resource": "recipe.apprentice"})
    require(rc != 0 and not missing.get("ok"), "baseline unexpectedly resolves created variant")
    require("StartCraft" in legal_actions(project, "scene.workshop_a"), "baseline A missing StartCraft")
    for suffix in ("a", "b", "c"):
        _, turns, fields = scenario_result(project, f"scenario.m43_{suffix}")
        require(all(t["accepted"] for t in turns), f"baseline scenario {suffix} rejected: {turns}")
        require(fields["inventory.planks"] == 1 and fields["inventory.wood"] == (0 if suffix == "c" else 1),
                f"baseline scenario {suffix} fields mismatch: {fields}")


def assert_workshop_committed_view(project, expected_committed):
    assert_content_snapshot(project, expected_committed, "workshop committed bytes")
    assert_new_workshop_state(project)
    apprentice = json.loads((project / "content/resources/apprentice.resource.json").read_text())
    require(apprentice.get("id") == "recipe.apprentice" and apprentice.get("base") == "recipe.plank" and
            apprentice.get("type") == "workshop.recipe_definition",
            f"committed variant stable identity mismatch: {apprentice}")
    require(apprentice.get("fields") == {"recipe.wood_cost": 1}, f"committed variant fields mismatch: {apprentice}")
    require(workshop_binding_asset(project) == "recipe.apprentice", "committed binding not recipe.apprentice")
    rc, ins = request(project, "resource.inspect", {"resource": "recipe.apprentice"})
    require(rc == 0 and ins.get("ok") and ins["result"]["resolved"]["fields"]["recipe.wood_cost"] == 1,
            f"committed resource.inspect mismatch: {ins}")
    require("StartCraft" not in legal_actions(project, "scene.workshop_a"), "committed A still allows StartCraft")
    _, aturns, afields = scenario_result(project, "scenario.m43_a")
    require(not aturns[0]["accepted"] and aturns[0]["code"] == "BOBA_INSUFFICIENT_MATERIALS" and
            afields["inventory.wood"] == 3 and afields["inventory.planks"] == 0,
            f"committed A gameplay mismatch: {aturns} {afields}")
    _, bturns, bfields = scenario_result(project, "scenario.m43_b")
    require(all(t["accepted"] for t in bturns) and bfields["inventory.wood"] == 2 and bfields["inventory.planks"] == 1,
            f"committed B gameplay mismatch: {bturns} {bfields}")
    _, cturns, cfields = scenario_result(project, "scenario.m43_c")
    require(all(t["accepted"] for t in cturns) and cfields["inventory.wood"] == 0 and cfields["inventory.planks"] == 1,
            f"committed C gameplay mismatch: {cturns} {cfields}")


def assert_operation_prior_state(project, op, draft_id=None):
    state = history_state(project)
    drafts = read_draft_store_json(project)["drafts"]
    if op == "commit":
        require(state["revision"] == "r1" and state["history"] == [] and state.get("redo_stack") == [],
                f"commit prior state mismatch: {state}")
        require(len(drafts) == 1 and drafts[0]["id"] == draft_id and drafts[0]["version"] == 1,
                f"commit prior draft mismatch: {drafts}")
    elif op == "undo":
        require(state["revision"] == "r2" and len(state["history"]) == 1 and
                state["history"][0]["kind"] == "commit" and state["history"][0]["txn_id"] == "r2" and
                state.get("redo_stack") == [], f"undo prior state mismatch: {state}")
        require(drafts == [], f"undo prior drafts not empty: {drafts}")
    else:
        require(state["revision"] == "r3" and len(state["history"]) == 2 and
                [h["kind"] for h in state["history"]] == ["commit", "undo"] and
                state["history"][1]["txn_id"] == "r2" and state.get("redo_stack") == ["r2"],
                f"redo prior state mismatch: {state}")
        require(drafts == [], f"redo prior drafts not empty: {drafts}")


def assert_operation_final_state(project, op):
    state = history_state(project)
    drafts = read_draft_store_json(project)["drafts"]
    require(drafts == [], f"{op}: committed operation left drafts: {drafts}")
    if op == "commit":
        require(state["revision"] == "r2" and state.get("redo_stack") == [], f"commit final state mismatch: {state}")
        require([h["kind"] for h in state["history"]] == ["commit"], f"commit final history mismatch: {state}")
        require([h["txn_id"] for h in state["history"]] == ["r2"], "commit final txn id mismatch")
    elif op == "undo":
        require(state["revision"] == "r3" and state.get("redo_stack") == ["r2"], f"undo final state mismatch: {state}")
        require([h["kind"] for h in state["history"]] == ["commit", "undo"], f"undo final history mismatch: {state}")
        require([h["txn_id"] for h in state["history"]] == ["r2", "r2"], "undo final txn ids mismatch")
        require(state["history"][1].get("undo_of") == "r2", "undo final undo_of mismatch")
    else:
        require(state["revision"] == "r4" and state.get("redo_stack") == [], f"redo final state mismatch: {state}")
        require([h["kind"] for h in state["history"]] == ["commit", "undo", "redo"],
                f"redo final history mismatch: {state}")
        require([h["txn_id"] for h in state["history"]] == ["r2", "r2", "r2"], "redo final txn ids mismatch")
        require(state["history"][2].get("redo_of") == "r2", "redo final redo_of mismatch")
    for entry in state["history"]:
        require(isinstance(entry.get("changes"), list) and len(entry["changes"]) == 3,
                f"{op}: history entry changes mismatch: {entry.get('revision')} {entry.get('changes')}")


def assert_keyed_operation_replay(project, op, payload, expected_revision, expected_history_len):
    state_before = (project / ".boba/state.json").read_bytes()
    proc = raw_request(project, payload)
    require(proc.returncode == 0, f"{op}: keyed replay failed rc={proc.returncode} out={proc.stdout!r} err={proc.stderr!r}")
    data = json.loads(proc.stdout)
    require(data.get("ok") and data["revision"] == expected_revision,
            f"{op}: keyed replay response mismatch: {data}")
    require(len(history_state(project)["history"]) == expected_history_len,
            f"{op}: keyed replay duplicated history")
    require((project / ".boba/state.json").read_bytes() == state_before,
            f"{op}: keyed replay mutated persisted state")


def assert_independent_followup(project, revision):
    draft = begin(project, revision)["transaction"]
    rc, edited = request(project, "property.set", {
        "scene": "scene.workshop_a", "node": "station", "component": "inventory",
        "field": "inventory.wood", "value": 4,
    }, transaction=draft, expected_revision=revision, expected_draft_version=0)
    require(rc == 0 and edited.get("ok"), f"follow-up edit failed: {edited}")
    rc, committed = request(project, "draft.commit", transaction=draft, expected_revision=revision,
                            expected_draft_version=1)
    require(rc == 0 and committed.get("ok"), f"follow-up commit failed: {committed}")
    require(committed["revision"] == "r" + str(int(revision[1:]) + 1),
            f"follow-up revision mismatch: {committed}")


def prepare_crash_operation_fixture(op, prefix):
    ws, project = fresh_workshop(prefix)
    if op == "commit":
        draft = prepare_multi_commit(project)
        payload = {
            "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
            "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "crash-commit-key",
        }
        return ws, project, payload, draft
    commit_batch(project, "r1", workshop_ops())
    if op == "undo":
        payload = {
            "protocol": "boba.v1", "id": "u", "op": "history.undo",
            "expected_revision": "r2", "idempotency_key": "crash-undo-key",
        }
        return ws, project, payload, None
    rc, undo = request(project, "history.undo", expected_revision="r2")
    require(rc == 0 and undo.get("ok") and undo["revision"] == "r3", f"redo fixture setup undo failed: {undo}")
    payload = {
        "protocol": "boba.v1", "id": "rdo", "op": "history.redo",
        "expected_revision": "r3", "idempotency_key": "crash-redo-key",
    }
    return ws, project, payload, None


def case_transaction_crash_matrix_commit_undo_redo():
    expected_committed = capture_reference_content("m431-crash-ref-committed-")
    ws_b, project_b = fresh_workshop("m431-crash-ref-baseline-")
    try:
        expected_baseline = content_snapshot(project_b)
    finally:
        shutil.rmtree(ws_b, ignore_errors=True)
    final_revision = {"commit": "r2", "undo": "r3", "redo": "r4"}
    final_history_len = {"commit": 1, "undo": 2, "redo": 3}

    for op in ("commit", "undo", "redo"):
        points = [
            ("txn_after_staging", 90, False),
            ("txn_after_decision", 91, True),
            ("txn_after_publish_0", 92, True),
            ("txn_after_publish_1", 93, True),
            ("txn_after_publish_2", 94, True),
            ("txn_after_state_save", 140, True),
        ]
        if op == "commit":
            points.append(("txn_after_draft_remove", 141, True))
        points.extend([
            ("txn_after_receipt_save", 142, True),
            ("txn_before_cleanup", 143, True),
            ("txn_after_cleanup", 144, True),
        ])
        for point, exit_code, new_state in points:
            ws, project, payload, draft = prepare_crash_operation_fixture(op, f"m431-crash-{op}-{point}-")
            try:
                proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": point})
                require(proc.returncode == exit_code,
                        f"{op}/{point}: expected exit {exit_code}, got {proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}")
                if not new_state:
                    rc, summary = request(project, "project.summary")
                    require(rc == 0 and summary.get("ok") and summary["revision"] ==
                            {"commit": "r1", "undo": "r2", "redo": "r3"}[op],
                            f"{op}/{point}: prior view mismatch: {summary}")
                    assert_operation_prior_state(project, op, draft)
                    no_journal_leftovers(project)
                    if op == "undo":
                        assert_workshop_committed_view(project, expected_committed)
                    else:
                        assert_workshop_baseline_view(project, expected_baseline)
                    proc_retry = raw_request(project, payload)
                    require(proc_retry.returncode == 0,
                            f"{op}/{point}: retry failed rc={proc_retry.returncode} out={proc_retry.stdout!r} err={proc_retry.stderr!r}")
                    retry_data = json.loads(proc_retry.stdout)
                    require(retry_data.get("ok") and retry_data["revision"] == final_revision[op],
                            f"{op}/{point}: retry response mismatch: {retry_data}")
                else:
                    rc, recovered = request(project, "project.summary")
                    require(rc == 0 and recovered.get("ok") and recovered["revision"] == final_revision[op],
                            f"{op}/{point}: recovery view mismatch: {recovered}")
                if op in ("commit", "redo"):
                    assert_workshop_committed_view(project, expected_committed)
                else:
                    assert_workshop_baseline_view(project, expected_baseline)
                assert_operation_final_state(project, op)
                no_journal_leftovers(project)
                assert_keyed_operation_replay(project, op, payload, final_revision[op], final_history_len[op])
                # Restart twice after successful recovery.
                state_bytes = (project / ".boba/state.json").read_bytes()
                rc1, restarted1 = request(project, "project.summary")
                rc2, restarted2 = request(project, "project.summary")
                require(rc1 == 0 and restarted1.get("revision") == final_revision[op] and
                        rc2 == 0 and restarted2.get("revision") == final_revision[op],
                        f"{op}/{point}: double restart read mismatch")
                require((project / ".boba/state.json").read_bytes() == state_bytes,
                        f"{op}/{point}: restart read mutated state")
                assert_independent_followup(project, final_revision[op])
            finally:
                shutil.rmtree(ws, ignore_errors=True)
    print("ok   - crash matrix parameterized across commit, undo removal and redo recreation with every applicable hook")

    # Recovery interrupted during publication and after recovery state save.
    for op in ("commit", "undo", "redo"):
        ws, project, payload, draft = prepare_crash_operation_fixture(op, f"m431-recinterrupt-{op}-")
        try:
            proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": "txn_after_decision"})
            require(proc.returncode == 91, f"{op}: recovery-interrupt setup exit mismatch {proc.returncode}")
            proc_pub = raw_request(project, {
                "protocol": "boba.v1", "id": "r1", "op": "project.summary",
            }, {"BOBA_TEST_CRASH_POINT": "txn_recovery_after_publish_0"})
            require(proc_pub.returncode == 160,
                    f"{op}: recovery publish interruption expected 160, got {proc_pub.returncode}")
            require((project / ".boba/txn/manifest.json").exists(), f"{op}: publish interruption lost manifest")
            proc_state = raw_request(project, {
                "protocol": "boba.v1", "id": "r2", "op": "project.summary",
            }, {"BOBA_TEST_CRASH_POINT": "txn_recovery_after_state"})
            require(proc_state.returncode == 191,
                    f"{op}: recovery state interruption expected 191, got {proc_state.returncode}")
            require((project / ".boba/txn/manifest.json").exists(), f"{op}: state interruption lost manifest")
            state_mid = history_state(project)
            require(state_mid["revision"] == final_revision[op] and
                    len(state_mid["history"]) == final_history_len[op],
                    f"{op}: recovery state interruption history mismatch: {state_mid}")
            if op == "commit":
                drafts_mid = read_draft_store_json(project)["drafts"]
                require(len(drafts_mid) == 1 and drafts_mid[0]["id"] == draft and drafts_mid[0]["version"] == 1,
                        f"commit: recovery state interruption draft mismatch: {drafts_mid}")
                assert_workshop_committed_view(project, expected_committed)
            elif op == "undo":
                require(read_draft_store_json(project)["drafts"] == [], "undo: drafts changed during recovery")
                assert_workshop_baseline_view(project, expected_baseline)
            else:
                require(read_draft_store_json(project)["drafts"] == [], "redo: drafts changed during recovery")
                assert_workshop_committed_view(project, expected_committed)
            rc, final = request(project, "project.summary")
            require(rc == 0 and final.get("ok") and final["revision"] == final_revision[op],
                    f"{op}: third recovery read failed: {final}")
            if op in ("commit", "redo"):
                assert_workshop_committed_view(project, expected_committed)
            else:
                assert_workshop_baseline_view(project, expected_baseline)
            assert_operation_final_state(project, op)
            no_journal_leftovers(project)
            assert_keyed_operation_replay(project, op, payload, final_revision[op], final_history_len[op])
            rc_a, _ = request(project, "project.summary")
            rc_b, _ = request(project, "project.summary")
            require(rc_a == 0 and rc_b == 0, "restart reads after interrupted recovery failed")
            assert_independent_followup(project, final_revision[op])
        finally:
            shutil.rmtree(ws, ignore_errors=True)
    print("ok   - interrupted recovery publication and post-state recovery converge once for commit, undo and redo")

    # Unknown target contents and corrupt staged evidence fail closed for all operations.
    for op in ("commit", "undo", "redo"):
        for kind in ("corrupt_stage", "unknown_external"):
            ws, project, payload, draft = prepare_crash_operation_fixture(op, f"m431-failclosed-{op}-{kind}-")
            try:
                proc = raw_request(project, payload, {"BOBA_TEST_CRASH_POINT": "txn_after_decision"})
                require(proc.returncode == 91, f"{op}/{kind}: setup crash exit mismatch {proc.returncode}")
                if kind == "corrupt_stage":
                    stage_files = sorted((project / ".boba/txn/stage").rglob("a*.bin"))
                    require(stage_files, f"{op}/{kind}: no staged after payload found")
                    stage_files[-1].write_text("corrupted staged bytes")
                else:
                    apprentice = project / "content/resources/apprentice.resource.json"
                    if op == "undo":
                        require(apprentice.exists(), "undo failclosed fixture missing apprentice target")
                        apprentice.write_text('{"external": "undo unknown"}\n')
                    elif op == "redo":
                        require(not apprentice.exists(), "redo failclosed fixture unexpectedly has apprentice")
                        apprentice.write_text('{"external": "redo unknown"}\n')
                    else:
                        target = project / "content/resources/recipe_plank.resource.json"
                        target.write_text('{"external": "commit unknown"}\n')
                before = recovery_fixture_snapshot(project)
                for attempt in (1, 2):
                    rc, failed = request(project, "project.summary")
                    require(rc == 3 and code_of(failed) == "BOBA_RECOVERY_CONFLICT",
                            f"{op}/{kind} attempt {attempt}: not fail-closed: rc={rc} {failed}")
                    assert_fixture_unchanged(project, before, f"{op}/{kind} attempt {attempt}")
                    require((project / ".boba/txn/manifest.json").exists(),
                            f"{op}/{kind}: conflict did not preserve manifest")
                if kind == "unknown_external":
                    apprentice = project / "content/resources/apprentice.resource.json"
                    if op == "commit":
                        require('commit unknown' in (project / "content/resources/recipe_plank.resource.json").read_text(),
                                "commit conflict overwrote unknown external file")
                    elif op == "undo":
                        require('undo unknown' in apprentice.read_text(), "undo conflict overwrote unknown external file")
                    else:
                        require('redo unknown' in apprentice.read_text(), "redo conflict overwrote unknown external file")
            finally:
                shutil.rmtree(ws, ignore_errors=True)
    print("ok   - corrupt staging and unknown targets fail closed preserving evidence for commit, undo and redo")

def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    case_workshop_atomic_story()
    case_lantern_promotion_oracle()
    case_batch_failure_validation_and_new_operations()
    case_final_cycle_and_batch_limits()
    case_retries_conflicts_and_stale_inputs()
    case_undo_redo_history_and_external_edits()
    case_mixed_history_chronology_and_legacy()
    case_journal_preflight_before_recovery_writes()
    case_io_fault_injection_and_recovery()
    case_draft_batch_retry_atomicity()
    case_transaction_crash_matrix_commit_undo_redo()
    case_reader_race_crash_recovery_and_io_failures()
    print("m43 transaction cases OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
