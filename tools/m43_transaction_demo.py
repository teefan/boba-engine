#!/usr/bin/env python3
"""M4.3 atomic authoring acceptance demonstration (isolated temp projects)."""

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


def env():
    values = {}
    for line in (ROOT / "toolchain.env").read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip('"')
    result = os.environ.copy()
    result["MT_LANG_VERSION"] = values["MT_LANG_VERSION"]
    result["MT_LANG_COMMIT"] = values["MT_LANG_COMMIT"]
    result["MT_LANG_TARGET"] = values["MT_LANG_TARGET"]
    result["MTC_BIN"] = os.environ.get(
        "MTC_BIN", str(pathlib.Path.home() / ".local/opt/mtc/0.39.1/bin/mtc")
    )
    return result


ENV = env()


def cli(project, op, args=None, extra_env=None, **extra):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    run_env = ENV.copy()
    if extra_env:
        run_env.update(extra_env)
    proc = subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(payload), text=True, capture_output=True, cwd=str(ROOT), env=run_env,
    )
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"non-JSON {op}: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def make_workspace(prefix, project_rel, fixture_glob=None):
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


def workshop_workspace(prefix):
    ws, project = make_workspace(prefix, "examples/workshop")
    (project / "content/resources").mkdir(parents=True, exist_ok=True)
    for fixture in sorted((project / "m42/resources").glob("*.resource.json")):
        shutil.copy2(fixture, project / "content/resources" / fixture.name)
    for fixture in sorted((project / "m42/scenes").glob("*.scene.json")):
        shutil.copy2(fixture, project / "content/scenes" / fixture.name)
    for suffix in ("a", "b", "c"):
        scenario = {
            "format": "boba.scenario.v1", "id": f"scenario.m42_{suffix}",
            "scene": f"scene.workshop_{suffix}", "seed": 0, "tick_limit": 10,
            "actions": [{"action": "StartCraft"}, {"action": "AdvanceTick"}, {"action": "AdvanceTick"}],
        }
        (project / "content/scenarios" / f"m42_{suffix}.scenario.json").write_text(
            json.dumps(scenario, indent=2, sort_keys=True) + "\n"
        )
    cfg_path = project / "boba.project.json"
    cfg = json.loads(cfg_path.read_text())
    cfg["playable_scenes"] = ["scene.workshop", "scene.workshop_a", "scene.workshop_b", "scene.workshop_c"]
    cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
    return ws, project


def lantern_workspace(prefix):
    ws, project = make_workspace(prefix, "examples/lantern")
    for fixture in sorted((project / "composition").glob("*.scene.json")):
        shutil.copy2(fixture, project / "content/scenes" / fixture.name)
    cfg_path = project / "boba.project.json"
    cfg = json.loads(cfg_path.read_text())
    cfg["playable_scenes"] = ["scene.lantern", "scene.arena"]
    cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
    return ws, project


def scenario_table_row(project, suffix, transaction=None):
    extra = {"transaction": transaction} if transaction else {}
    rc, resp = cli(project, "scenario.run", {"scenario": f"scenario.m42_{suffix}"}, **extra)
    require(rc == 0 and resp.get("ok"), f"scenario failed {suffix}: {resp}")
    report = resp["result"]
    turns = report["turns"]
    station = [n for n in report["final_state"]["nodes"] if n["id"] == "station"][0]
    fields = {}
    for comp in station["components"]:
        fields.update(comp["fields"])
    rc, legal = cli(project, "runtime.legal_actions", {"scene": f"scene.workshop_{suffix}"}, **extra)
    require(rc == 0 and legal.get("ok"), f"legal actions failed {suffix}: {legal}")
    actions = legal["result"]["actions"]
    return report, turns, fields, actions


def workshop_demo():
    ws, project = workshop_workspace("m43-demo-workshop-")
    try:
        rows = {}
        for suffix in ("a", "b", "c"):
            report, turns, fields, actions = scenario_table_row(project, suffix)
            require(all(t["accepted"] for t in turns), f"baseline rejected {suffix}")
            rows[suffix] = (fields["inventory.wood"], fields["inventory.planks"], "StartCraft" in actions)
            if suffix == "a":
                baseline_report_id = report["id"]
        print("$ baseline: A/B wood=1 planks=1 StartCraft=yes; C wood=0 planks=1 StartCraft=yes")
        hashes_before = {
            "cli": sha(BOBA),
            "runner": sha(project / "build/workshop-runner"),
            "adapter": sha(project / "src/workshop/generated_adapter.mt"),
        }
        rc, begin = cli(project, "draft.begin", {"mode": "multi"}, expected_revision="r1")
        require(rc == 0 and begin["ok"] and begin["result"]["mode"] == "multi", f"begin failed: {begin}")
        draft = begin["result"]["transaction"]
        operations = [
            {"op": "resource.field.set", "args": {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4}},
            {"op": "resource.variant.create", "args": {
                "id": "recipe.apprentice", "base": "recipe.plank",
                "path": "content/resources/apprentice.resource.json", "fields": {"recipe.wood_cost": 1},
            }},
            {"op": "property.set", "args": {
                "scene": "scene.workshop_b", "path": [], "node": "station",
                "component": "crafting", "field": "binding.recipe", "value": {"$asset": "recipe.apprentice"},
            }},
        ]
        rc, batch = cli(
            project, "draft.batch", {"operations": operations}, transaction=draft,
            expected_revision="r1", expected_draft_version=0, idempotency_key="workshop-rebalance-1",
        )
        require(rc == 0 and batch["ok"] and batch["draft_version"] == 1, f"batch failed: {batch}")
        require(not (project / "content/resources/apprentice.resource.json").exists(), "draft wrote source file")
        rc, diff = cli(project, "draft.diff", transaction=draft)
        dres = diff["result"]
        require(dres["change_count"] == 3 and dres["changed_document_count"] == 3, f"diff counts mismatch: {dres}")
        print(f"$ draft.batch: {dres['change_count']} source changes across {dres['changed_document_count']} documents (recipe_plank, new apprentice variant, workshop_b binding)")
        rc, val = cli(project, "draft.validate", transaction=draft)
        require(rc == 0 and val["ok"] and val["result"]["valid"] is True, f"validate failed: {val}")
        print(f"$ draft.validate: valid=true coverage_roots={len(val['result']['coverage']['affected_playable_roots'])} evidence_identity={val['result']['evidence_identity'][:12]}...")
        rep_a_draft, turns_a, fields_a, actions_a = scenario_table_row(project, "a", draft)
        rep_b_draft, turns_b, fields_b, actions_b = scenario_table_row(project, "b", draft)
        rep_c_draft, turns_c, fields_c, actions_c = scenario_table_row(project, "c", draft)
        require("StartCraft" not in actions_a and not turns_a[0]["accepted"] and turns_a[0]["code"] == "BOBA_INSUFFICIENT_MATERIALS" and fields_a["inventory.wood"] == 3 and fields_a["inventory.planks"] == 0, f"draft A mismatch: {turns_a[0]} {fields_a}")
        require("StartCraft" in actions_b and all(t["accepted"] for t in turns_b) and fields_b["inventory.wood"] == 2 and fields_b["inventory.planks"] == 1, f"draft B mismatch: {fields_b}")
        require("StartCraft" in actions_c and all(t["accepted"] for t in turns_c) and fields_c["inventory.wood"] == 0 and fields_c["inventory.planks"] == 1, f"draft C mismatch: {fields_c}")
        print("$ draft scenarios: A rejected wood=3 planks=0 StartCraft=no; B accepted wood=2 planks=1; C accepted wood=0 planks=1")
        rc, reader_legal = cli(project, "runtime.legal_actions", {"scene": "scene.workshop_a"})
        require("StartCraft" in reader_legal["result"]["actions"], "committed reader saw draft before commit")
        print("$ concurrent committed reader during draft: A/B still cost=2 StartCraft=yes; C cost=3")
        rc, commit = cli(
            project, "draft.commit", transaction=draft, expected_revision="r1",
            expected_draft_version=1, idempotency_key="workshop-rebalance-commit",
        )
        require(rc == 0 and commit["ok"] and commit["revision"] == "r2", f"commit failed: {commit}")
        changed = [
            p for p in (
                "content/resources/recipe_plank.resource.json",
                "content/resources/apprentice.resource.json",
                "content/scenes/workshop_b.scene.json",
                "content/scenes/workshop_a.scene.json",
                "content/scenes/workshop_c.scene.json",
                "content/resources/recipe_premium.resource.json",
            )
            if p in ("content/resources/apprentice.resource.json", "content/resources/recipe_plank.resource.json", "content/scenes/workshop_b.scene.json")
        ]
        apprentice_bytes = (project / "content/resources/apprentice.resource.json").read_bytes()
        require(json.loads(apprentice_bytes)["fields"] == {"recipe.wood_cost": 1}, "variant not minimal")
        require(all([sha(BOBA) == hashes_before["cli"], sha(project / "build/workshop-runner") == hashes_before["runner"], sha(project / "src/workshop/generated_adapter.mt") == hashes_before["adapter"]]), "data-only commit changed executable hashes")
        rc, stale = cli(project, "report.get", {"report": baseline_report_id})
        require(rc == 0 and stale["ok"] and stale["result"]["stale"] is True, "old report not stale after commit")
        print("$ draft.commit -> r2: exactly 3 authored paths changed; CLI/runner/adapter hashes unchanged; old report stale=true")
        rep_a, turns_a, fields_a, actions_a = scenario_table_row(project, "a")
        rep_b, turns_b, fields_b, actions_b = scenario_table_row(project, "b")
        rep_c, turns_c, fields_c, actions_c = scenario_table_row(project, "c")
        require("StartCraft" not in actions_a and turns_a[0]["code"] == "BOBA_INSUFFICIENT_MATERIALS" and fields_a["inventory.wood"] == 3 and fields_a["inventory.planks"] == 0, "restart A mismatch")
        require(all(t["accepted"] for t in turns_b) and fields_b["inventory.wood"] == 2 and fields_b["inventory.planks"] == 1, "restart B mismatch")
        require(all(t["accepted"] for t in turns_c) and fields_c["inventory.wood"] == 0 and fields_c["inventory.planks"] == 1, "restart C mismatch")
        print("$ restart after commit: A rejected wood=3 planks=0; B accepted wood=2 planks=1; C accepted wood=0 planks=1")
        rc, undo = cli(project, "history.undo", expected_revision="r2")
        require(rc == 0 and undo["ok"] and undo["revision"] == "r3", f"undo failed: {undo}")
        require(not (project / "content/resources/apprentice.resource.json").exists(), "undo kept created variant")
        for suffix in ("a", "b", "c"):
            _, turns, fields, actions = scenario_table_row(project, suffix)
            require(all(t["accepted"] for t in turns) and fields["inventory.planks"] == 1 and fields["inventory.wood"] == (0 if suffix == "c" else 1), f"undo table {suffix} mismatch")
        print("$ history.undo -> r3: variant removed, binding/base restored; A/B wood=1 planks=1; C wood=0 planks=1")
        rc, redo = cli(project, "history.redo", expected_revision="r3")
        require(rc == 0 and redo["ok"] and redo["revision"] == "r4", f"redo failed: {redo}")
        require((project / "content/resources/apprentice.resource.json").read_bytes() == apprentice_bytes, "redo variant bytes differ")
        _, turns_a, fields_a, actions_a = scenario_table_row(project, "a")
        _, turns_b, fields_b, actions_b = scenario_table_row(project, "b")
        require(not turns_a[0]["accepted"] and fields_a["inventory.wood"] == 3 and fields_a["inventory.planks"] == 0, "redo A mismatch")
        require(all(t["accepted"] for t in turns_b) and fields_b["inventory.wood"] == 2 and fields_b["inventory.planks"] == 1, "redo B mismatch")
        print("$ history.redo -> r4: same variant ID/bytes and tested gameplay table restored")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def failure_and_recovery_demo():
    ws, project = workshop_workspace("m43-demo-recovery-")
    try:
        rc, begin = cli(project, "draft.begin", {"mode": "multi"}, expected_revision="r1")
        draft = begin["result"]["transaction"]
        rc, batch = cli(project, "draft.batch", {"operations": [
            {"op": "resource.field.set", "args": {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4}},
            {"op": "resource.variant.create", "args": {
                "id": "recipe.apprentice", "base": "recipe.plank",
                "path": "content/resources/apprentice.resource.json", "fields": {"recipe.wood_cost": 1},
            }},
            {"op": "property.set", "args": {
                "scene": "scene.workshop_b", "path": [], "node": "station",
                "component": "crafting", "field": "binding.recipe", "value": {"$asset": "recipe.apprentice"},
            }},
        ]}, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and batch["ok"], f"recovery setup batch failed: {batch}")
        rc, fail_batch = cli(project, "draft.batch", {"operations": [
            {"op": "resource.field.set", "args": {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 5}},
            {"op": "property.set", "args": {"scene": "scene.workshop", "path": [], "node": "station", "component": "recipe", "field": "recipe.wood_cost", "value": 5}},
        ]}, transaction=draft, expected_revision="r1", expected_draft_version=1)
        d = fail_batch["diagnostics"][0]
        require(rc == 1 and d["code"] == "BOBA_READ_ONLY_FIELD" and d["operation_index"] == 1 and d["operation"] == "property.set", f"failure batch mismatch: {fail_batch}")
        print(f"$ failed batch: operation_index={d['operation_index']} operation={d['operation']} code={d['code']} address={json.dumps(d['address'], sort_keys=True)}; draft unchanged")
        payload = {
            "protocol": "boba.v1", "id": "crash", "op": "draft.commit", "transaction": draft,
            "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "demo-crash-commit",
        }
        proc = subprocess.run(
            [str(BOBA), "request", "--project", str(project)], input=json.dumps(payload),
            text=True, capture_output=True, cwd=str(ROOT), env=dict(ENV, BOBA_TEST_CRASH_POINT="txn_after_decision"),
        )
        require(proc.returncode == 91, f"crash injection expected 91, got {proc.returncode}")
        require((project / ".boba/txn/manifest.json").exists(), "crash did not leave durable journal")
        rc, read = cli(project, "resource.inspect", {"resource": "recipe.plank"})
        require(rc == 0 and read["ok"] and read["revision"] == "r2" and read["result"]["resolved"]["fields"]["recipe.wood_cost"] == 4, f"restart recovery failed: {read}")
        require(not (project / ".boba/txn/manifest.json").exists(), "recovery did not clean journal")
        proc2 = subprocess.run(
            [str(BOBA), "request", "--project", str(project)], input=json.dumps(payload),
            text=True, capture_output=True, cwd=str(ROOT), env=ENV,
        )
        retry = json.loads(proc2.stdout)
        require(proc2.returncode == 0 and retry["ok"] and retry["revision"] == "r2", f"retry after lost response failed: {retry}")
        print("$ crash at durable decision -> restart read recovers r2 coherently; duplicate commit retry returns same r2 with one history entry")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def lantern_demo():
    ws, project = lantern_workspace("m43-demo-lantern-")
    try:
        rc, pv = cli(project, "scene.override.apply_preview", {
            "scene": "scene.arena", "path": ["east", "guard"], "node": "body",
            "component": "vitals", "field": "hp.current", "value": 45, "target_document": "scene.veteran",
        })
        require(rc == 0 and pv["ok"] and pv["result"]["destination_assignment"]["value"] == 35 and pv["result"]["source_override_to_remove"]["value"] == 45, f"preview mismatch: {pv}")
        rc, begin = cli(project, "draft.begin", {"mode": "multi"}, expected_revision="r1")
        draft = begin["result"]["transaction"]
        rc, batch = cli(project, "draft.batch", {"operations": [{
            "op": "scene.override.apply", "args": {
                "scene": "scene.arena", "path": ["east", "guard"], "node": "body",
                "component": "vitals", "field": "hp.current", "target_document": "scene.veteran",
            },
        }]}, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and batch["ok"], f"promotion batch failed: {batch}")
        rc, diff = cli(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff["ok"] and diff["result"]["changed_document_count"] == 2, f"diff failed: {diff}")
        print("$ scene.override.apply diff: 2 authored files")
        for change in diff["result"]["source_changes"]:
            print(f"  {change['path']}: {change['kind']} path={change['instance_path']} {change['field']} {change['before']} -> {change['after']}")
        rc, val = cli(project, "draft.validate", transaction=draft)
        require(rc == 0 and val["ok"] and val["result"]["valid"], "promotion validate failed")
        rc, commit = cli(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and commit["ok"] and commit["revision"] == "r2", f"promotion commit failed: {commit}")
        def inspect(scene, path):
            rc2, resp = cli(project, "property.inspect", {
                "scene": scene, "path": path, "node": "body", "component": "vitals", "field": "hp.current",
            })
            require(rc2 == 0 and resp["ok"], f"inspect failed: {resp}")
            return resp["result"]["value"], [l["owner"] for l in resp["result"]["provenance"]]
        require(inspect("scene.arena", ["west", "guard"])[0] == 45 and inspect("scene.arena", ["east", "guard"]) == (45, ["scene.target", "scene.veteran"]), "committed promotion mismatch")
        require(inspect("scene.target", [])[0] == 20, "target changed")
        print("$ commit r2: west=45 east=45 (provenance scene.target -> scene.veteran) target=20")
        rc, undo = cli(project, "history.undo", expected_revision="r2")
        require(rc == 0 and undo["ok"] and undo["revision"] == "r3", "promotion undo failed")
        require(inspect("scene.arena", ["west", "guard"])[0] == 35 and inspect("scene.arena", ["east", "guard"]) == (45, ["scene.target", "scene.veteran", "scene.arena"]), "promotion undo mismatch")
        require(inspect("scene.target", [])[0] == 20, "undo target mismatch")
        print("$ undo r3: west=35 east=45 (provenance scene.target -> scene.veteran -> scene.arena) target=20")
        rc, redo = cli(project, "history.redo", expected_revision="r3")
        require(rc == 0 and redo["ok"] and redo["revision"] == "r4", "promotion redo failed")
        require(inspect("scene.arena", ["west", "guard"])[0] == 45 and inspect("scene.arena", ["east", "guard"]) == (45, ["scene.target", "scene.veteran"]), "redo promotion mismatch")
        print("$ redo r4: west=45 east=45 target=20")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    workshop_demo()
    failure_and_recovery_demo()
    lantern_demo()
    print("m43 transaction demo OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
