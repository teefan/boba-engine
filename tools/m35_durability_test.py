#!/usr/bin/env python3
"""Durability and transaction guarantees for M3.5."""

import json
import os
import pathlib
import shutil
import subprocess
import sys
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


def cli_raw(project, payload, env=None):
    run_env = os.environ.copy()
    if env:
        run_env.update(env)
    return subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=run_env,
    )


def cli_request(project, payload, env=None):
    proc = cli_raw(project, payload, env=env)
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
    return cli_request(project, payload)


def code_of(data):
    diags = data.get("diagnostics") or []
    return diags[0].get("code") if diags else None


def begin_set(project, value=75):
    rc, begin = req(project, "b", "draft.begin", expected_revision="r1")
    require(rc == 0 and begin["ok"], "draft.begin failed")
    draft = begin["result"]["transaction"]
    rc, set_resp = req(project, "s", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": value,
    }, transaction=draft, expected_revision="r1", expected_draft_version=0)
    require(rc == 0 and set_resp["ok"] and set_resp["draft_version"] == 1, "draft edit failed")
    return draft


def commit_request(draft, **extra):
    payload = {
        "protocol": "boba.v1", "id": "c", "op": "draft.commit",
        "transaction": draft, "expected_revision": "r1", "expected_draft_version": 1,
    }
    payload.update(extra)
    return payload


def test_crash_recovery(tmp):
    cases = [
        ("after_recovery", 86, False),
        ("after_temp_write", 84, False),
        ("after_rename", 87, True),
        ("after_state_save", 85, True),
        ("after_draft_remove", 88, True),
    ]
    for point, expected_exit, new_state in cases:
        project = clean_copy(f"dur-{point}-")
        tmp.append(project)
        draft = begin_set(project, 75)
        scene_path = project / "content/scenes/lantern.scene.json"
        proc = cli_raw(project, commit_request(draft), env={"BOBA_TEST_CRASH_POINT": point})
        require(proc.returncode == expected_exit, f"{point}: expected exit {expected_exit}, got {proc.returncode}")
        require((project / ".boba/recovery.json").exists(), f"{point}: recovery record missing")
        if new_state:
            require('"hp.current": 75' in scene_path.read_text(), f"{point}: target did not contain new state")
            expected_revision = "r2"
            expected_value = 75
        else:
            require('"hp.current": 50' in scene_path.read_text(), f"{point}: target did not retain old state")
            expected_revision = "r1"
            expected_value = 50
        rc, summary = req(project, "sum", "project.summary")
        require(rc == 0 and summary["ok"], f"{point}: recovery summary failed: {summary}")
        require(summary["revision"] == expected_revision, f"{point}: recovery revision mismatch")
        rc, value = req(project, "v", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and value["result"]["value"] == expected_value, f"{point}: recovery value mismatch")
        require(not (project / ".boba/recovery.json").exists(), f"{point}: recovery record not cleared")
        leftovers = list(project.rglob("*.tmp.*"))
        require(not leftovers, f"{point}: temp files left behind: {leftovers}")
        rc, diff = req(project, "d", "draft.diff", transaction=draft)
        if new_state:
            require(rc != 0 and not diff["ok"], f"{point}: draft should have been removed")
        else:
            require(rc == 0 and diff["ok"] and diff["result"]["change_count"] == 1,
                    f"{point}: old-state recovery should preserve the draft")


def test_external_edit_conflict_idempotency_and_undo(tmp):
    project = clean_copy("dur-conflict-")
    tmp.append(project)
    draft = begin_set(project, 75)
    scene_path = project / "content/scenes/lantern.scene.json"
    scene_doc = json.loads(scene_path.read_text())
    scene_doc["nodes"][0]["name"] = "HeroExtern"
    scene_path.write_text(json.dumps(scene_doc, indent=2, sort_keys=True) + "\n")
    rc, conflict = req(project, "c", "draft.commit", transaction=draft,
                       expected_revision="r1", expected_draft_version=1)
    require(rc == 1 and not conflict["ok"] and code_of(conflict) == "BOBA_CONFLICT", "external edit was not detected")
    require("HeroExtern" in scene_path.read_text(), "commit overwrote external edit")
    rc, summary = req(project, "sum", "project.summary")
    require(rc == 0 and summary["revision"] == "r1", "external conflict advanced revision")

    project = clean_copy("dur-idem-")
    tmp.append(project)
    draft = begin_set(project, 75)
    req_payload = commit_request(draft, idempotency_key="key-1")
    rc, first = cli_request(project, req_payload)
    require(rc == 0 and first["ok"] and first["revision"] == "r2", "commit with idempotency failed")
    rc, repeat = cli_request(project, req_payload)
    require(rc == 0 and repeat["ok"] and repeat["revision"] == "r2", "idempotent repeat failed")
    different = commit_request(draft, idempotency_key="key-1", expected_draft_version=2)
    rc, conflict = cli_request(project, different)
    require(rc == 1 and not conflict["ok"] and code_of(conflict) == "BOBA_IDEMPOTENCY_CONFLICT",
            "idempotency key reuse with different payload was not rejected")
    rc, summary = req(project, "sum", "project.summary")
    require(summary["revision"] == "r2", "idempotency conflict changed revision")

    rc, undo = req(project, "u", "history.undo", expected_revision="r2")
    require(rc == 0 and undo["ok"] and undo["revision"] == "r3", "undo failed")
    rc, value = req(project, "v", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and value["result"]["value"] == 50, "undo did not restore value")
    rc, undo2 = req(project, "u2", "history.undo", expected_revision="r3")
    require(rc == 0 and undo2["ok"] and undo2["revision"] == "r4", "second undo failed")
    rc, value2 = req(project, "v2", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and value2["result"]["value"] == 75, "second undo did not restore committed value")


def test_invalid_edits_stale_draft_and_competing_drafts(tmp):
    project = clean_copy("dur-invalid-")
    tmp.append(project)
    draft = begin_set(project, 75)
    rc, rejected = req(project, "bad", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": 101,
    }, transaction=draft, expected_revision="r1", expected_draft_version=1)
    require(rc == 1 and not rejected["ok"] and code_of(rejected) == "BOBA_RANGE" and rejected["draft_version"] == 1,
            "invalid edit diagnostics/version mismatch")
    rc, stale = req(project, "stale", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": 80,
    }, transaction=draft, expected_revision="r1", expected_draft_version=0)
    require(rc == 1 and not stale["ok"] and code_of(stale) == "BOBA_STALE_DRAFT", "stale draft version accepted")
    rc, malformed = cli_request(project, {"protocol": "boba.v1", "id": "m", "op": "property.set",
                                          "transaction": draft, "expected_revision": "r1",
                                          "expected_draft_version": 1, "args": {"scene": "scene.lantern"}})
    require(rc == 1 and not malformed["ok"], "malformed edit accepted")
    rc, diff = req(project, "d", "draft.diff", transaction=draft)
    require(rc == 0 and diff["result"]["change_count"] == 1 and diff["result"]["changes"][0]["after"] == 75,
            "failed edits mutated draft state")

    project = clean_copy("dur-compete-")
    tmp.append(project)
    rc, a = req(project, "a", "draft.begin", transaction="draft-a", expected_revision="r1")
    require(rc == 0 and a["ok"], "draft-a begin failed")
    rc, b = req(project, "b", "draft.begin", transaction="draft-b", expected_revision="r1")
    require(rc == 0 and b["ok"], "draft-b begin failed")
    rc, sa = req(project, "sa", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": 75,
    }, transaction="draft-a", expected_revision="r1", expected_draft_version=0)
    require(rc == 0 and sa["ok"], "draft-a set failed")
    rc, sb = req(project, "sb", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": 80,
    }, transaction="draft-b", expected_revision="r1", expected_draft_version=0)
    require(rc == 0 and sb["ok"], "draft-b set failed")
    rc, ca = req(project, "ca", "draft.commit", transaction="draft-a",
                 expected_revision="r1", expected_draft_version=1)
    require(rc == 0 and ca["ok"] and ca["revision"] == "r2", "draft-a commit failed")
    rc, cb = req(project, "cb", "draft.commit", transaction="draft-b",
                 expected_revision="r1", expected_draft_version=1)
    require(rc == 1 and not cb["ok"] and code_of(cb) == "BOBA_STALE_REVISION", "competing stale draft accepted")
    rc, value = req(project, "v", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and value["result"]["value"] == 75, "competing draft overwrote committed value")


def test_corruption_and_runner_failure(tmp):
    project = clean_copy("dur-corrupt-history-")
    tmp.append(project)
    draft = begin_set(project, 75)
    rc, commit = req(project, "c", "draft.commit", transaction=draft,
                     expected_revision="r1", expected_draft_version=1)
    require(rc == 0 and commit["ok"], "baseline commit failed")
    state_path = project / ".boba/state.json"
    state = json.loads(state_path.read_text())
    state["history"][0]["previous"] = "r99"
    state_path.write_text(json.dumps(state, indent=2, sort_keys=True) + "\n")
    rc, corrupt = req(project, "sum", "project.summary")
    require(rc == 3 and not corrupt["ok"] and code_of(corrupt) == "BOBA_HISTORY_CORRUPT",
            "corrupted history not detected with internal exit code")

    project = clean_copy("dur-corrupt-files-")
    tmp.append(project)
    (project / ".boba").mkdir(exist_ok=True)
    (project / ".boba/drafts.json").write_text("{not json")
    rc, bad_drafts = req(project, "db", "draft.begin", expected_revision="r1")
    require(rc != 0 and not bad_drafts["ok"], "corrupted drafts file accepted")
    (project / ".boba/drafts.json").unlink()
    (project / ".boba/recovery.json").write_text("{not json")
    rc, bad_recovery = req(project, "sum2", "project.summary")
    require(rc != 0 and not bad_recovery["ok"], "corrupted recovery record accepted")
    (project / ".boba/recovery.json").unlink()
    (project / ".boba/idempotency.json").write_text("{not json")
    rc, bad_idem = req(project, "idem", "draft.begin", expected_revision="r1", idempotency_key="k")
    require(rc != 0 and not bad_idem["ok"], "corrupted idempotency store accepted")

    project = clean_copy("dur-runner-fail-")
    tmp.append(project)
    draft = begin_set(project, 75)
    runner = project / "build/lantern-runner"
    require(runner.exists(), "copied lantern runner missing")
    runner.unlink()
    scene_path = project / "content/scenes/lantern.scene.json"
    before_bytes = scene_path.read_bytes()
    rc, failed = req(project, "c", "draft.commit", transaction=draft,
                     expected_revision="r1", expected_draft_version=1)
    require(rc != 0 and not failed["ok"], "commit succeeded without runner validation")
    require(code_of(failed) in ("BOBA_RUNNER_MISSING", "BOBA_RUNNER_MISMATCH"), "runner failure code mismatch")
    require(scene_path.read_bytes() == before_bytes, "runner failure modified authored content")
    rc, diff = req(project, "d", "draft.diff", transaction=draft)
    require(rc == 0 and diff["ok"] and diff["result"]["change_count"] == 1, "runner failure lost draft")


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    require((ROOT / "examples/lantern/build/lantern-runner").exists(), "lantern runner missing; run tools/build.sh")
    tmp = []
    try:
        test_crash_recovery(tmp)
        print("ok   - crash injection at recovery/temp/rename/state/draft boundaries")
        test_external_edit_conflict_idempotency_and_undo(tmp)
        print("ok   - external edits, idempotency conflicts, and undo consistency")
        test_invalid_edits_stale_draft_and_competing_drafts(tmp)
        print("ok   - invalid edits, stale drafts, malformed requests, competing drafts")
        test_corruption_and_runner_failure(tmp)
        print("ok   - corrupted stores and failed runner preserve authored content")
        print("durability tests OK")
        return 0
    finally:
        for path in tmp:
            shutil.rmtree(path, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
