#!/usr/bin/env python3
"""Workshop fixture acceptance test through the unchanged generic CLI (M3.5)."""

import hashlib
import json
import pathlib
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
BOBA = ROOT / "build" / "boba"


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def clean_copy(prefix):
    (ROOT / "tmp").mkdir(exist_ok=True)
    target = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(ROOT / "examples/workshop", target, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".boba", "*.tmp.*"))
    return target


def cli(project, payload):
    proc = subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
    )
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(f"non-JSON CLI output: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}") from exc
    return proc.returncode, data


def req(project, rid, op, args=None, **extra):
    payload = {"protocol": "boba.v1", "id": rid, "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    return cli(project, payload)


def field_value(snapshot, node_id, type_id, field_id):
    for node in snapshot.get("nodes", []):
        if node.get("id") == node_id:
            for comp in node.get("components", []):
                if comp.get("type") == type_id:
                    return comp.get("fields", {}).get(field_id)
    return None


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    require((ROOT / "examples/workshop/build/workshop-runner").exists(), "workshop runner missing; run tools/build.sh")
    cli_hash = sha(BOBA)
    project = clean_copy("workshop-cli-")
    try:
        rc, check = req(project, "check", "project.check")
        require(rc == 0 and check["ok"] and check["result"]["valid"], f"workshop project.check failed: {check}")
        rc, summary = req(project, "sum", "project.summary")
        require(rc == 0 and summary["ok"] and summary["result"]["id"] == "workshop", "workshop summary failed")
        action_ids = [a["id"] for a in summary["result"]["schema"]["actions"]]
        require(action_ids == ["AddMaterial", "StartCraft", "AdvanceTick", "CancelCraft"], f"workshop actions mismatch: {action_ids}")
        component_ids = [c["id"] for c in summary["result"]["schema"]["components"]]
        for expected in ("workshop.station", "workshop.inventory", "workshop.recipe", "workshop.production_queue"):
            require(expected in component_ids, f"workshop component missing: {expected}")
        rc, scene = req(project, "scene", "scene.inspect", {"scene": "scene.workshop"})
        require(rc == 0 and scene["ok"] and scene["result"]["scene"] == "scene.workshop", "workshop scene.inspect failed")
        rc, prop = req(project, "prop", "property.inspect", {
            "scene": "scene.workshop", "node": "station", "component": "inventory", "field": "inventory.wood",
        })
        require(rc == 0 and prop["result"]["value"] == 0, "workshop initial wood mismatch")
        rc, disabled = req(project, "disabled", "scenario.run", {"scenario": "scenario.workshop_disabled"})
        require(rc == 0 and disabled["ok"] and disabled["result"]["passed"], "workshop disabled scenario failed")
        require(disabled["result"]["outcome"] == "disabled", "workshop disabled outcome mismatch")
        rc, insufficient = req(project, "insufficient", "scenario.run", {"scenario": "scenario.workshop_insufficient"})
        require(rc == 0 and insufficient["ok"] and insufficient["result"]["passed"], "workshop insufficient scenario failed")
        rc, baseline = req(project, "baseline", "scenario.run", {"scenario": "scenario.workshop_baseline"})
        require(rc == 0 and baseline["ok"] and baseline["result"]["passed"], "workshop baseline scenario failed")
        require(baseline["result"]["outcome"] == "idle", "workshop baseline outcome mismatch")
        require(baseline["result"]["snapshot_replay"]["matched"] is True, "workshop baseline snapshot replay failed")
        final_state = baseline["result"]["final_state"]
        require(field_value(final_state, "station", "workshop.inventory", "inventory.planks") == 1, "workshop baseline planks mismatch")
        require(field_value(final_state, "station", "workshop.production_queue", "queue.active") is False, "workshop baseline queue not idle")
        # Snapshot restore of in-progress production from turn 4 (remaining_ticks == 1).
        partial_snapshot = baseline["result"]["turns"][3]["state"]
        require(field_value(partial_snapshot, "station", "workshop.production_queue", "queue.remaining_ticks") == 1,
                "workshop partial snapshot mismatch")
        rc, restored = req(project, "restore", "runtime.replay", {
            "snapshot": partial_snapshot,
            "seed": 0,
            "actions": [{"action": "AdvanceTick"}],
        })
        require(rc == 0 and restored["ok"], "workshop snapshot replay failed")
        restored_state = restored["result"]["final_state"]
        require(field_value(restored_state, "station", "workshop.inventory", "inventory.planks") == 1, "restored progress did not complete")
        require(field_value(restored_state, "station", "workshop.production_queue", "queue.active") is False, "restored queue not idle")
        rc, queue_scenario = req(project, "queue", "scenario.run", {"scenario": "scenario.workshop_queue"})
        require(rc == 0 and queue_scenario["ok"] and queue_scenario["result"]["passed"], "workshop queue scenario failed")
        rc, cancel_scenario = req(project, "cancel", "scenario.run", {"scenario": "scenario.workshop_cancel"})
        require(rc == 0 and cancel_scenario["ok"] and cancel_scenario["result"]["passed"], "workshop cancel scenario failed")

        rc, begin = req(project, "b", "draft.begin", expected_revision="r1")
        require(rc == 0 and begin["ok"], "workshop draft.begin failed")
        draft = begin["result"]["transaction"]
        rc, set_resp = req(project, "set", "property.set", {
            "scene": "scene.workshop", "node": "station", "component": "inventory",
            "field": "inventory.wood", "value": 2,
        }, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and set_resp["ok"] and set_resp["result"]["before"] == 0 and set_resp["result"]["after"] == 2,
                "workshop draft edit failed")
        rc, validate = req(project, "val", "draft.validate", transaction=draft)
        require(rc == 0 and validate["ok"] and validate["result"]["valid"] and validate["result"]["runner_checked"],
                "workshop draft validate failed")
        rc, diff = req(project, "diff", "draft.diff", transaction=draft)
        require(rc == 0 and diff["ok"] and diff["result"]["change_count"] == 1, "workshop diff mismatch")
        rc, replay = req(project, "replay", "runtime.replay", {
            "scene": "scene.workshop", "seed": 0, "actions": [{"action": "AddMaterial"}],
        }, transaction=draft)
        require(rc == 0 and replay["ok"], "workshop draft replay failed")
        require(field_value(replay["result"]["final_state"], "station", "workshop.inventory", "inventory.wood") == 3,
                "workshop draft replay did not use edited value")
        rc, commit = req(project, "c", "draft.commit", transaction=draft,
                         expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and commit["ok"] and commit["revision"] == "r2", "workshop draft commit failed")
        rc, persisted = req(project, "p", "property.inspect", {
            "scene": "scene.workshop", "node": "station", "component": "inventory", "field": "inventory.wood",
        })
        require(rc == 0 and persisted["result"]["value"] == 2, "workshop committed value not visible")

        require(sha(BOBA) == cli_hash, "generic CLI binary changed during workshop test")
        for generic_dir in ("packages/runtime/src", "packages/dev/src", "apps/cli/src"):
            for source_file in (ROOT / generic_dir).rglob("*.mt"):
                content = source_file.read_text()
                require("workshop" not in content.lower(), f"workshop-specific code found in {source_file}")
                require("AddMaterial" not in content, f"workshop action hardcoded in {source_file}")
        print("ok   - Workshop discovered, edited, validated, simulated, snapshotted, replayed, committed through generic CLI")
        print("ok   - generic CLI unchanged and contains no Workshop-specific logic")
        print("workshop tests OK")
        return 0
    finally:
        shutil.rmtree(project, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
