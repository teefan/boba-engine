#!/usr/bin/env python3
"""AI-first public structured interface workflow test for M3.5."""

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


def clean_copy(prefix):
    (ROOT / "tmp").mkdir(exist_ok=True)
    target = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(ROOT / "examples/lantern", target, dirs_exist_ok=True,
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


def code_of(data):
    diags = data.get("diagnostics") or []
    return diags[0].get("code") if diags else None


def field_value(snapshot, node_id, type_id, field_id):
    for node in snapshot.get("nodes", []):
        if node.get("id") == node_id:
            for comp in node.get("components", []):
                if comp.get("type") == type_id:
                    return comp.get("fields", {}).get(field_id)
    return None


def test_discovery_never_executes_game_code(tmp):
    project = clean_copy("ai-discovery-")
    tmp.append(project)
    original_runner = project / "build/lantern-runner"
    require(original_runner.exists(), "copied lantern runner missing")
    marker = project / "runner-was-executed"
    original_runner.write_text("#!/bin/sh\necho ran > '" + str(marker) + "'\nexit 99\n")
    original_runner.chmod(0o755)
    discovery_requests = [
        ("capabilities", "capabilities", None),
        ("project.summary", "project.summary", None),
        ("project.check", "project.check", None),
        ("schema.describe", "schema.describe", {"type": "demo.health"}),
        ("scene.inspect", "scene.inspect", {}),
        ("property.inspect", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        }),
        ("graph.resolve", "graph.resolve", {"id": "hero"}),
        ("report.list", "report.list", None),
    ]
    for rid, op, args in discovery_requests:
        rc, data = req(project, rid, op, args)
        require(rc == 0 and data["ok"], f"discovery op {op} failed: {data}")
        require(not marker.exists(), f"discovery op {op} executed the game runner")
    rc, check = req(project, "check", "project.check")
    require(check["result"]["valid"] is True, "project.check should report delivery readiness")
    require(check["result"]["legacy_fixture_mode"] is True, "legacy fixture mode is not reported")
    require(check["result"]["inspection_blocked"] is True, "blocked compiler inspection is not reported")
    require(check["result"]["live_compiler_integration"] is False, "legacy mode misreported as live integration")


def test_public_agent_workflow(tmp):
    project = clean_copy("ai-workflow-")
    tmp.append(project)
    rc, caps = req(project, "cap", "capabilities")
    require(rc == 0 and caps["ok"], "capabilities failed")
    ops = {op["id"]: op for op in caps["result"]["operations"]}
    required_ops = [
        "capabilities", "project.summary", "project.check", "schema.describe", "scene.inspect",
        "property.inspect", "graph.resolve", "draft.begin", "property.set", "draft.validate",
        "draft.diff", "draft.commit", "draft.discard", "history.undo", "runtime.legal_actions",
        "runtime.replay", "runtime.inspect", "scenario.run", "report.get", "report.list",
    ]
    for op in required_ops:
        require(op in ops, f"capability missing operation {op}")
    rc, summary = req(project, "sum", "project.summary")
    require(rc == 0 and summary["result"]["id"] == "lantern", "project.summary mismatch")
    require(summary["result"]["metadata"]["legacy_fixture_mode"] is True, "summary does not mark legacy mode")
    require(summary["result"]["metadata"]["inspection_blocked"] is True, "summary does not mark inspection blocked")
    rc, described = req(project, "desc", "schema.describe", {"type": "demo.health"})
    require(rc == 0 and described["ok"], "schema.describe failed")
    fields = {f["id"]: f for f in described["result"]["fields"]}
    require(fields["hp.current"]["min"] == 0 and fields["hp.current"]["max"] == 100, "constraints missing")
    require(fields["hp.current"]["editable"] is True, "editability missing")
    rc, scene = req(project, "scene", "scene.inspect", {"scene": "scene.lantern"})
    require(rc == 0 and scene["ok"], "scene.inspect failed")
    require([n["id"] for n in scene["result"]["document"]["nodes"]] == ["hero", "beetle"], "scene node ids mismatch")
    rc, prop = req(project, "prop", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and prop["result"]["value"] == 50, "property.inspect value mismatch")
    require(prop["result"]["schema"]["id"] == "hp.current", "property.inspect schema target missing")
    rc, node_ref = req(project, "g1", "graph.resolve", {"id": "hero"})
    require(rc == 0 and node_ref["result"]["kind"] == "node" and node_ref["result"]["id"] == "hero", "node resolution failed")
    rc, comp_ref = req(project, "g2", "graph.resolve", {"id": "vitals"})
    require(rc == 0 and comp_ref["result"]["kind"] == "component" and comp_ref["result"]["node"] == "hero", "component resolution failed")

    rc, begin = req(project, "b", "draft.begin", expected_revision="r1")
    require(rc == 0 and begin["ok"], "draft.begin failed")
    draft = begin["result"]["transaction"]
    rc, bad = req(project, "bad", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": 101,
    }, transaction=draft, expected_revision="r1", expected_draft_version=0)
    require(rc == 1 and not bad["ok"] and code_of(bad) == "BOBA_RANGE", "range diagnostic missing")
    diag = bad["diagnostics"][0]
    require(diag.get("actual") == 101 and diag.get("minimum") == 0 and diag.get("maximum") == 100, "range bounds missing")
    require(diag.get("target") == ["scene.lantern", "hero", "vitals", "hp.current"], "diagnostic target missing")
    require(bad.get("draft_version") == 0, "failed edit changed draft version")
    rc, set_resp = req(project, "set", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": 75,
    }, transaction=draft, expected_revision="r1", expected_draft_version=0)
    require(rc == 0 and set_resp["ok"] and set_resp["result"]["before"] == 50 and set_resp["result"]["after"] == 75,
            "valid draft edit failed")
    rc, diff = req(project, "diff", "draft.diff", transaction=draft)
    require(rc == 0 and diff["result"]["change_count"] == 1, "draft.diff mismatch")
    require(diff["result"]["changes"][0]["field"] == "hp.current", "semantic diff field mismatch")
    rc, validate = req(project, "val", "draft.validate", transaction=draft)
    require(rc == 0 and validate["result"]["valid"] and validate["result"]["runner_checked"], "draft.validate failed")

    rc, run1 = req(project, "sc1", "scenario.run", {"scenario": "scenario.edited"}, transaction=draft)
    require(rc == 0 and run1["ok"] and run1["result"]["passed"], "draft scenario failed")
    require(run1["result"]["outcome"] == "victory", "draft scenario outcome mismatch")
    require(run1["result"]["snapshot_replay"]["matched"] is True, "draft scenario replay mismatch")
    report_id = run1["result"]["id"]
    rc, report_get = req(project, "rg", "report.get", {"report": report_id})
    require(rc == 0 and report_get["result"]["stale"] is False, "fresh report marked stale")
    rc, report_list = req(project, "rl", "report.list")
    require(rc == 0 and any(item["id"] == report_id for item in report_list["result"]["reports"]), "report.list missing report")

    replay_args = {"scene": "scene.lantern", "seed": 0, "actions": [{"action": "strike"}, {"action": "strike"}]}
    rc, replay1 = req(project, "r1", "runtime.replay", replay_args, transaction=draft)
    rc, replay2 = req(project, "r2", "runtime.replay", replay_args, transaction=draft)
    require(rc == 0 and replay1["ok"] and replay2["ok"], "runtime.replay failed")
    require(json.dumps(replay1["result"], sort_keys=True) == json.dumps(replay2["result"], sort_keys=True),
            "repeated replay is not deterministic")

    commit_payload = {
        "protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft,
        "expected_revision": "r1", "expected_draft_version": 1, "idempotency_key": "commit-1",
    }
    rc, committed = cli(project, commit_payload)
    require(rc == 0 and committed["ok"] and committed["revision"] == "r2", "draft.commit failed")
    rc, repeated = cli(project, commit_payload)
    require(rc == 0 and repeated["ok"] and repeated["revision"] == "r2", "idempotent commit repeat failed")
    rc, value = req(project, "after", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and value["result"]["value"] == 75, "new client did not observe committed value")
    rc, stale_report = req(project, "rs", "report.get", {"report": report_id})
    require(rc == 0 and stale_report["result"]["stale"] is True, "draft report not stale after commit")
    rc, undo = req(project, "u", "history.undo", expected_revision="r2")
    require(rc == 0 and undo["ok"] and undo["revision"] == "r3", "history.undo failed")
    rc, undone_value = req(project, "uv", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and undone_value["result"]["value"] == 50, "undo value mismatch")

    rc, begin2 = req(project, "b2", "draft.begin", expected_revision="r3")
    require(rc == 0 and begin2["ok"], "draft.begin for discard failed")
    draft2 = begin2["result"]["transaction"]
    rc, discard = req(project, "disc", "draft.discard", transaction=draft2, expected_draft_version=0)
    require(rc == 0 and discard["ok"] and discard["result"]["discarded"] is True, "draft.discard failed")
    rc, gone = req(project, "gone", "draft.diff", transaction=draft2)
    require(rc != 0 and code_of(gone) == "BOBA_UNKNOWN_TRANSACTION", "discarded draft still exists")


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    tmp = []
    try:
        test_discovery_never_executes_game_code(tmp)
        print("ok   - discovery operations never execute game code")
        test_public_agent_workflow(tmp)
        print("ok   - public structured agent workflow (discover/edit/simulate/commit/undo)")
        print("agent workflow tests OK")
        return 0
    finally:
        for path in tmp:
            shutil.rmtree(path, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
