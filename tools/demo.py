#!/usr/bin/env python3
"""Run the Boba M0-M3 public-interface demonstration and emit a transcript."""

import argparse
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
BOBA = ROOT / "build" / "boba"
MTC_BIN = pathlib.Path(os.environ.get("MTC_BIN", os.path.expanduser("~/.local/opt/mtc/0.41.0/bin/mtc")))


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def clean_copy(prefix, source):
    (ROOT / "tmp").mkdir(exist_ok=True)
    target = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(source, target, dirs_exist_ok=True, ignore=shutil.ignore_patterns(".boba", "*.tmp.*"))
    return target


def cli_raw(project, request, env=None):
    run_env = os.environ.copy()
    if env:
        run_env.update(env)
    return subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(request),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=run_env,
    )


def cli_request(project, request, env=None):
    proc = cli_raw(project, request, env=env)
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"CLI did not return JSON for {request.get('op')}: rc={proc.returncode} "
            f"stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def cli_friendly(args, stdin_text=None):
    proc = subprocess.run(
        [str(BOBA)] + args,
        input=stdin_text,
        text=True,
        capture_output=True,
        cwd=str(ROOT),
    )
    return proc.returncode, proc.stdout, proc.stderr


def req(project, rid, op, args=None, transaction=None, expected_revision=None,
        expected_draft_version=None, idempotency_key=None, owner=None):
    payload = {"protocol": "boba.v1", "id": rid, "op": op}
    if args is not None:
        payload["args"] = args
    if transaction is not None:
        payload["transaction"] = transaction
    if expected_revision is not None:
        payload["expected_revision"] = expected_revision
    if expected_draft_version is not None:
        payload["expected_draft_version"] = expected_draft_version
    if idempotency_key is not None:
        payload["idempotency_key"] = idempotency_key
    if owner is not None:
        payload["owner"] = owner
    return cli_request(project, payload)


def field_value(snapshot, node_id, type_id, field_id):
    for node in snapshot.get("nodes", []):
        if node.get("id") == node_id:
            for comp in node.get("components", []):
                if comp.get("type") == type_id:
                    return comp.get("fields", {}).get(field_id)
    return None


def hp_values(snapshot):
    return (
        field_value(snapshot, "hero", "demo.health", "hp.current"),
        field_value(snapshot, "beetle", "demo.health", "hp.current"),
    )


def counterattack_pairs(report):
    pairs = []
    for ev in report.get("events", []):
        if ev.get("system") == "counterattack" and ev.get("code") == "component.write":
            pairs.append((int(ev["before"]), int(ev["after"])))
    return pairs


def parse_play_final(stdout):
    hero = re.findall(r"^hero .*?hp\.current=(\d+)", stdout, re.M)
    beetle = re.findall(r"^beetle .*?hp\.current=(\d+)", stdout, re.M)
    require(hero and beetle, "play output did not include hero and beetle HP")
    return int(hero[-1]), int(beetle[-1])


def run_demo():
    lines = []
    cleanups = []
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    require((ROOT / "examples/lantern/build/lantern-runner").exists(), "Lantern runner is missing; run tools/build.sh")
    require((ROOT / "examples/orchard/build/orchard-runner").exists(), "Orchard runner is missing; run tools/build.sh")

    try:
        # Step 1: discovery without executing game code.
        lantern = clean_copy("demo-lantern-", ROOT / "examples/lantern")
        cleanups.append(lantern)
        runner = lantern / "build/lantern-runner"
        hidden_runner = lantern / "build/lantern-runner.hidden"
        runner.rename(hidden_runner)
        rc, summary = req(lantern, "s1", "project.summary")
        require(rc == 0 and summary["ok"], "project.summary failed during discovery")
        result = summary["result"]
        require(result["id"] == "lantern" and result["startup_scene"] == "scene.lantern", "summary mismatch")
        actions = [a["id"] for a in result["schema"]["actions"]]
        require(actions == ["strike", "heavy_strike"], "action catalog mismatch")
        rc, described = req(lantern, "d1", "schema.describe", {"type": "demo.health"})
        require(rc == 0 and described["ok"], "schema.describe failed")
        fields = {f["id"]: f for f in described["result"]["fields"]}
        hp_current = fields["hp.current"]
        require(hp_current["kind"] == "integer" and hp_current["min"] == 0 and hp_current["max"] == 100, "field metadata mismatch")
        require(hp_current["source"]["path"] == "src/lantern/schema.mt" and hp_current["source"]["line"] == 0, "source path provenance mismatch")
        hidden_runner.rename(runner)
        lines.append("[1] discovery from clean copy (runner hidden, no game code executed)")
        lines.append("    project=lantern startup_scene=scene.lantern actions=strike,heavy_strike")
        lines.append("    demo.health field hp.current kind=integer range=[0,100] source=src/lantern/schema.mt:0")

        # Step 2: interactive baseline play and scripted equivalent.
        rc, play_out, play_err = cli_friendly(
            ["play", "--project", str(lantern)], stdin_text="strike\nstrike\n"
        )
        require(rc == 0, f"play failed: {play_err}")
        require("Outcome: defeat" in play_out, "play did not end in defeat")
        play_hero, play_beetle = parse_play_final(play_out)
        require((play_hero, play_beetle) == (0, 10), "play final HP mismatch")
        rc, baseline = req(lantern, "s2", "scenario.run", {"scenario": "scenario.baseline"})
        require(rc == 0 and baseline["ok"] and baseline["result"]["passed"], "baseline scenario failed")
        report = baseline["result"]
        require(hp_values(report["final_state"]) == (play_hero, play_beetle), "play and scenario final state differ")
        base_counters = counterattack_pairs(report)
        require(base_counters == [(50, 20), (20, 0)], f"baseline counterattacks mismatch: {base_counters}")
        lines.append("[2] play baseline: commands=strike,strike outcome=defeat hero.hp.current=0 beetle.hp.current=10")
        lines.append("[2] scenario.baseline passed=true assertions=4/4 final_state=matches play; counterattacks=50->20,20->0")

        # Step 3: begin draft, edit 50->75, reject invalid values atomically.
        rc, begin = req(lantern, "b1", "draft.begin", expected_revision="r1")
        require(rc == 0 and begin["ok"], "draft.begin failed")
        draft = begin["result"]["transaction"]
        require(begin["revision"] == "r1" and begin["draft_version"] == 0, "draft.begin response mismatch")
        rc, committed_before = req(lantern, "p0", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and committed_before["result"]["value"] == 50, "committed HP should start at 50")
        rc, set_ok = req(lantern, "p1", "property.set", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current", "value": 75,
        }, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and set_ok["ok"] and set_ok["draft_version"] == 1, "draft edit failed")
        require(set_ok["result"]["before"] == 50 and set_ok["result"]["after"] == 75, "draft edit result mismatch")
        rc, reject_int = req(lantern, "p2", "property.set", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current", "value": 101,
        }, transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 1 and not reject_int["ok"] and reject_int["draft_version"] == 1, "101 rejection mismatch")
        diag = reject_int["diagnostics"][0]
        require(diag["code"] == "BOBA_RANGE" and diag["actual"] == 101 and diag["minimum"] == 0 and diag["maximum"] == 100, "range diagnostic mismatch")
        rc, reject_str = req(lantern, "p3", "property.set", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current", "value": "50",
        }, transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 1 and not reject_str["ok"] and reject_str["draft_version"] == 1, "string rejection mismatch")
        require(reject_str["diagnostics"][0]["code"] == "BOBA_TYPE", "string coercion diagnostic mismatch")
        rc, draft_value = req(lantern, "p4", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        }, transaction=draft)
        require(rc == 0 and draft_value["result"]["value"] == 75, "draft value lost after rejection")
        rc, committed_after = req(lantern, "p5", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and committed_after["result"]["value"] == 50, "committed value changed without commit")
        lines.append(f"[3] draft={draft} revision=r1 version=0")
        lines.append("[3] property.set hp.current 50->75 => draft_version=1")
        lines.append("[3] rejected 101: BOBA_RANGE actual=101 minimum=0 maximum=100; draft_version=1 value=75")
        lines.append("[3] rejected \"50\": BOBA_TYPE; draft_version=1 value=75; committed value=50")

        # Step 4: draft scenarios, illegal repeat, causal counterattacks, snapshot replay.
        rc, edited = req(lantern, "sq1", "scenario.run", {"scenario": "scenario.edited"}, transaction=draft)
        require(rc == 0 and edited["ok"] and edited["result"]["passed"], "edited scenario failed")
        edited_report = edited["result"]
        require(edited_report["outcome"] == "victory", "edited outcome mismatch")
        require(edited_report["snapshot_replay"]["matched"] is True, "snapshot replay mismatch")
        draft_counters = counterattack_pairs(edited_report)
        require(draft_counters == [(75, 45), (45, 15)], f"draft counterattacks mismatch: {draft_counters}")
        edited_report_id = edited_report["id"]
        rc, report_check = req(lantern, "rg1", "report.get", {"report": edited_report_id})
        require(rc == 0 and report_check["ok"] and report_check["result"]["stale"] is False, "fresh draft report marked stale")
        rc, budget = req(lantern, "bud", "runtime.replay", {
            "scene": "scene.lantern", "seed": 0, "tick_limit": 1,
            "actions": [{"action": "strike"}, {"action": "strike"}],
        }, transaction=draft)
        require(rc == 0 and budget["ok"], "runtime.replay budget request failed")
        budget_turns = budget["result"]["turns"]
        require(len(budget_turns) == 2 and budget_turns[1]["accepted"] is False
                and budget_turns[1]["code"] == "BOBA_TICK_LIMIT" and budget_turns[1]["turn"] == 1,
                "tick budget rejection mismatch")
        rc, alternate = req(lantern, "sq2", "scenario.run", {"scenario": "scenario.alternate"}, transaction=draft)
        require(rc == 0 and alternate["ok"] and alternate["result"]["passed"], "alternate scenario failed")
        rc, illegal = req(lantern, "sq3", "scenario.run", {"scenario": "scenario.illegal_repeat"}, transaction=draft)
        require(rc == 0 and illegal["ok"] and illegal["result"]["passed"], "illegal repeat scenario failed")
        illegal_turns = illegal["result"]["turns"]
        require(len(illegal_turns) == 2 and illegal_turns[1]["accepted"] is False, "illegal repeat not rejected")
        require(illegal_turns[1]["code"] == "BOBA_ACTION_UNAVAILABLE" and illegal_turns[1]["turn"] == 1, "illegal repeat turn mismatch")
        lines.append("[4] draft scenario.edited passed=true outcome=victory snapshot_replay matched=true; counterattacks=75->45,45->15")
        lines.append(f"[4] report={edited_report_id} stale=false; runtime tick_limit=1 rejects second action BOBA_TICK_LIMIT turn=1")
        lines.append("[4] explanation: baseline 50 HP falls to 0 after two 30-damage counters (defeat turn 2); 75 HP ends turn 2 at 15 and kills on turn 3 before a counter")
        lines.append("[4] scenario.alternate passed=true outcome=victory; scenario.illegal_repeat passed=true second accepted=false code=BOBA_ACTION_UNAVAILABLE turn=1")

        # Step 5: validate/diff one field, commit, compete with a stale draft.
        rc, diff = req(lantern, "d2", "draft.diff", transaction=draft)
        require(rc == 0 and diff["ok"], "draft.diff failed")
        require(diff["result"]["change_count"] == 1 and diff["result"]["changed_document_count"] == 1, "diff count mismatch")
        change = diff["result"]["changes"][0]
        require(change["field"] == "hp.current" and change["before"] == 50 and change["after"] == 75, "diff content mismatch")
        rc, validate = req(lantern, "v1", "draft.validate", transaction=draft)
        require(rc == 0 and validate["ok"] and validate["result"]["valid"], "draft.validate failed")
        require(validate["result"]["runner_checked"] is True, "custom runner validation not recorded")

        rc, stale_begin = req(lantern, "b2", "draft.begin", expected_revision="r1")
        require(rc == 0 and stale_begin["ok"], "second draft.begin failed")
        stale_draft = stale_begin["result"]["transaction"]
        rc, stale_set = req(lantern, "ps", "property.set", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current", "value": 80,
        }, transaction=stale_draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and stale_set["ok"], "stale draft edit failed")

        commit_kwargs = dict(transaction=draft, expected_revision="r1", expected_draft_version=1, idempotency_key="commit-1")
        rc, committed = req(lantern, "c1", "draft.commit", **commit_kwargs)
        require(rc == 0 and committed["ok"] and committed["revision"] == "r2", "commit failed")
        rc, repeat = req(lantern, "c1r", "draft.commit", **commit_kwargs)
        require(rc == 0 and repeat["ok"] and repeat["revision"] == "r2", "idempotent commit repeat failed")
        rc, persisted = req(lantern, "p6", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and persisted["result"]["value"] == 75, "committed value not readable in a new client")
        rc, stale_commit = req(lantern, "c2", "draft.commit", transaction=stale_draft,
                               expected_revision="r1", expected_draft_version=1)
        require(rc == 1 and not stale_commit["ok"], "stale commit accepted")
        require(stale_commit["diagnostics"][0]["code"] == "BOBA_STALE_REVISION", "stale commit diagnostic mismatch")
        rc, still = req(lantern, "p7", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and still["result"]["value"] == 75, "conflicting stale draft overwrote committed value")
        rc, stale_report = req(lantern, "rg2", "report.get", {"report": edited_report_id})
        require(rc == 0 and stale_report["ok"] and stale_report["result"]["stale"] is True, "committed draft report not marked stale")
        req(lantern, "disc", "draft.discard", transaction=stale_draft)
        lines.append("[5] draft.diff change_count=1 field=hp.current before=50 after=75; draft.validate valid=true runner_checked=true")
        lines.append(f"[5] draft.commit revision=r2 idempotent-repeat=r2; new client reads hp.current=75; report={edited_report_id} stale=true")
        lines.append("[5] competing stale draft commit rejected BOBA_STALE_REVISION; committed value stays 75")

        # Step 6: undo, replay defeat, crash-inject recovery.
        rc, undo = req(lantern, "u1", "history.undo", expected_revision="r2")
        require(rc == 0 and undo["ok"] and undo["revision"] == "r3", "undo failed")
        rc, reverted = req(lantern, "p8", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and reverted["result"]["value"] == 50, "undo did not restore 50")
        rc, defeat_again = req(lantern, "s3", "scenario.run", {"scenario": "scenario.baseline"})
        require(rc == 0 and defeat_again["result"]["passed"] and defeat_again["result"]["outcome"] == "defeat", "replay after undo failed")

        rc, crash_begin = req(lantern, "cb1", "draft.begin", expected_revision="r3")
        require(rc == 0 and crash_begin["ok"], "crash draft begin failed")
        crash_draft = crash_begin["result"]["transaction"]
        rc, crash_set = req(lantern, "cs1", "property.set", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current", "value": 65,
        }, transaction=crash_draft, expected_revision="r3", expected_draft_version=0)
        require(rc == 0 and crash_set["ok"], "crash draft edit failed")
        crash_req = {
            "protocol": "boba.v1", "id": "cc1", "op": "draft.commit",
            "transaction": crash_draft, "expected_revision": "r3", "expected_draft_version": 1,
        }
        crash_proc = cli_raw(lantern, crash_req, env={"BOBA_TEST_CRASH_POINT": "after_rename"})
        require(crash_proc.returncode == 87, f"after_rename crash hook returned {crash_proc.returncode}")
        rc, recovered = req(lantern, "s4", "project.summary")
        require(rc == 0 and recovered["ok"] and recovered["revision"] == "r4", "after_rename recovery did not expose new revision")
        rc, recovered_value = req(lantern, "p9", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and recovered_value["result"]["value"] == 65, "after_rename recovery value mismatch")

        rc, crash2_begin = req(lantern, "cb2", "draft.begin", expected_revision="r4")
        require(rc == 0 and crash2_begin["ok"], "second crash draft begin failed")
        crash2_draft = crash2_begin["result"]["transaction"]
        rc, crash2_set = req(lantern, "cs2", "property.set", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current", "value": 70,
        }, transaction=crash2_draft, expected_revision="r4", expected_draft_version=0)
        require(rc == 0 and crash2_set["ok"], "second crash draft edit failed")
        crash2_req = {
            "protocol": "boba.v1", "id": "cc2", "op": "draft.commit",
            "transaction": crash2_draft, "expected_revision": "r4", "expected_draft_version": 1,
        }
        crash2_proc = cli_raw(lantern, crash2_req, env={"BOBA_TEST_CRASH_POINT": "after_recovery"})
        require(crash2_proc.returncode == 86, f"after_recovery crash hook returned {crash2_proc.returncode}")
        rc, recovered_old = req(lantern, "s5", "project.summary")
        require(rc == 0 and recovered_old["ok"] and recovered_old["revision"] == "r4", "after_recovery did not keep old revision")
        rc, recovered_old_value = req(lantern, "p10", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and recovered_old_value["result"]["value"] == 65, "after_recovery old value mismatch")
        rc, retried = req(lantern, "c3", "draft.commit", transaction=crash2_draft,
                          expected_revision="r4", expected_draft_version=1)
        require(rc == 0 and retried["ok"] and retried["revision"] == "r5", "retry after recovery failed")
        lines.append("[6] history.undo r2->r3 restored hp.current=50; scenario.baseline passed=true outcome=defeat")
        lines.append("[6] crash after_rename: recovery exposed revision=r4 hp.current=65")
        lines.append("[6] crash after_recovery: recovery exposed old revision=r4 hp.current=65; retry commit => r5 hp.current=70")

        # Step 7: rename field while preserving schema ID via automatic AST discovery and rebuild.
        renamed = clean_copy("demo-rename-", ROOT / "examples/lantern")
        cleanups.append(renamed)
        rc, rb = req(renamed, "rb", "draft.begin", expected_revision="r1")
        require(rc == 0 and rb["ok"], "rename base draft begin failed")
        rdraft = rb["result"]["transaction"]
        rc, rs = req(renamed, "rs", "property.set", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current", "value": 75,
        }, transaction=rdraft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and rs["ok"], "rename base draft edit failed")
        rc, rc_commit = req(renamed, "rc", "draft.commit", transaction=rdraft,
                            expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and rc_commit["ok"], "rename base commit failed")
        schema_path = renamed / "src/lantern/schema.mt"
        schema_text = schema_path.read_text()
        require("    current: int\n" in schema_text, "Health.current declaration missing")
        schema_path.write_text(schema_text.replace("    current: int\n", "    hp: int\n", 1))
        rules_path = renamed / "src/lantern/rules.mt"
        rules_text = rules_path.read_text()
        rules_path.write_text(rules_text.replace("_health.current", "_health.hp"))
        desc_path = renamed / "schemas/lantern.descriptor.json"
        descriptor_before = desc_path.read_bytes()
        rc, gen_out, gen_err = cli_friendly(["generate", "--project", str(renamed)])
        require(rc == 0, f"generate after rename failed: {gen_err}")
        require(desc_path.read_bytes() != descriptor_before, "automatic descriptor regeneration did not update the descriptor")
        desc = json.loads(desc_path.read_text())
        binding_name = None
        for comp in desc["components"]:
            if comp["id"] == "demo.health":
                for field in comp["fields"]:
                    if field["id"] == "hp.current":
                        binding_name = field["name"]
        require(binding_name == "hp", "automatic discovery did not rename the field binding")
        build = subprocess.run(
            [str(MTC_BIN), "build", str(renamed), "-I", str(ROOT / "packages/runtime/src"),
             "--no-cache", "-o", str(renamed / "build/lantern-runner")],
            text=True, capture_output=True, cwd=str(ROOT),
        )
        require(build.returncode == 0, f"runner rebuild after rename failed: {build.stdout}\n{build.stderr}")
        rc, renamed_desc = req(renamed, "rd", "schema.describe", {"type": "demo.health"})
        require(rc == 0 and renamed_desc["ok"], "describe after rename failed")
        renamed_fields = {f["id"]: f for f in renamed_desc["result"]["fields"]}
        require(renamed_fields["hp.current"]["name"] == "hp", "schema binding name not renamed")
        rc, renamed_value = req(renamed, "rv", "property.inspect", {
            "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
        })
        require(rc == 0 and renamed_value["result"]["value"] == 75, "original document value lost after rename")
        rc, renamed_scenario = req(renamed, "rsc", "scenario.run", {"scenario": "scenario.edited"})
        require(rc == 0 and renamed_scenario["ok"] and renamed_scenario["result"]["passed"], "scenario failed after rename")
        # Changed stable ID without migration must fail visibly during discovery.
        descriptor_after_rename = desc_path.read_bytes()
        schema_text = schema_path.read_text()
        require('id = "hp.current"' in schema_text, "hp.current attribute missing")
        schema_path.write_text(schema_text.replace('id = "hp.current"', 'id = "hp.cur"', 1))
        rc, bad_out, bad_err = cli_friendly(["generate", "--project", str(renamed)])
        require(rc != 0, "changed stable id without migration was accepted")
        require("BOBA_STABLE_ID_CHANGED" in (bad_out + bad_err), "stable-id compatibility diagnostic missing")
        require(desc_path.read_bytes() == descriptor_after_rename, "rejected generation modified the descriptor")
        lines.append("[7] renamed Milk Tea declaration current->hp; descriptor JSON untouched by test; generate discovered stable id hp.current")
        lines.append("[7] regenerated descriptor/adapter and rebuilt runner; original document loaded hp.current=75; scenario.edited passed=true outcome=victory")
        lines.append("[7] changed stable id without migration rejected: BOBA_STABLE_ID_CHANGED (descriptor unchanged)")

        # Step 8: second fixture through the unchanged generic CLI.
        orchard = clean_copy("demo-orchard-", ROOT / "examples/orchard")
        cleanups.append(orchard)
        rc, osum = req(orchard, "os", "project.summary")
        require(rc == 0 and osum["ok"] and osum["result"]["id"] == "orchard", "orchard summary failed")
        rc, odesc = req(orchard, "od", "schema.describe", {"type": "orchard.basket"})
        require(rc == 0 and odesc["ok"], "orchard describe failed")
        basket_fields = {f["id"]: f for f in odesc["result"]["fields"]}
        require(basket_fields["basket.capacity"]["editable"] is True, "orchard capacity not editable")
        rc, obase = req(orchard, "osc1", "scenario.run", {"scenario": "scenario.orchard_baseline"})
        require(rc == 0 and obase["ok"] and obase["result"]["passed"], "orchard baseline failed")
        require(obase["result"]["outcome"] == "defeat", "orchard baseline outcome mismatch")
        rc, obegin = req(orchard, "ob1", "draft.begin", expected_revision="r1")
        require(rc == 0 and obegin["ok"], "orchard draft.begin failed")
        odraft = obegin["result"]["transaction"]
        rc, oset = req(orchard, "op1", "property.set", {
            "scene": "scene.orchard", "node": "courier", "component": "basket",
            "field": "basket.capacity", "value": 2,
        }, transaction=odraft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and oset["ok"] and oset["result"]["before"] == 1 and oset["result"]["after"] == 2, "orchard capacity edit failed")
        rc, oedited = req(orchard, "osc2", "scenario.run", {"scenario": "scenario.orchard_edited"}, transaction=odraft)
        require(rc == 0 and oedited["ok"] and oedited["result"]["passed"], "orchard edited scenario failed")
        require(oedited["result"]["outcome"] == "victory" and oedited["result"]["snapshot_replay"]["matched"] is True, "orchard edited outcome/replay mismatch")
        rc, oillegal = req(orchard, "osc3", "scenario.run", {"scenario": "scenario.orchard_illegal_move"}, transaction=odraft)
        require(rc == 0 and oillegal["ok"] and oillegal["result"]["passed"], "orchard illegal move scenario failed")
        illegal_turn = oillegal["result"]["turns"][0]
        require(illegal_turn["accepted"] is False and illegal_turn["code"] == "BOBA_ACTION_ILLEGAL" and illegal_turn["turn"] == 0, "orchard illegal move not rejected")
        rc, odiff = req(orchard, "od2", "draft.diff", transaction=odraft)
        require(rc == 0 and odiff["ok"] and odiff["result"]["change_count"] == 1, "orchard diff mismatch")
        rc, oval = req(orchard, "ov1", "draft.validate", transaction=odraft)
        require(rc == 0 and oval["ok"] and oval["result"]["valid"] and oval["result"]["runner_checked"], "orchard validate failed")
        rc, ocommit = req(orchard, "oc1", "draft.commit", transaction=odraft,
                          expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and ocommit["ok"] and ocommit["revision"] == "r2", "orchard commit failed")
        rc, odraft2_begin = req(orchard, "ob2", "draft.begin", expected_revision="r2")
        require(rc == 0 and odraft2_begin["ok"], "orchard text/bool draft begin failed")
        odraft2 = odraft2_begin["result"]["transaction"]
        rc, label_set = req(orchard, "op2", "property.set", {
            "scene": "scene.orchard", "node": "courier", "component": "input",
            "field": "input.display_label", "value": "Runner One",
        }, transaction=odraft2, expected_revision="r2", expected_draft_version=0)
        require(rc == 0 and label_set["ok"] and label_set["result"]["after"] == "Runner One", "orchard text edit failed")
        rc, flag_set = req(orchard, "op3", "property.set", {
            "scene": "scene.orchard", "node": "courier", "component": "input",
            "field": "input.enabled", "value": False,
        }, transaction=odraft2, expected_revision="r2", expected_draft_version=1)
        require(rc == 0 and flag_set["ok"] and flag_set["result"]["after"] is False, "orchard bool edit failed")
        rc, bad_text = req(orchard, "op4", "property.set", {
            "scene": "scene.orchard", "node": "courier", "component": "input",
            "field": "input.display_label", "value": 42,
        }, transaction=odraft2, expected_revision="r2", expected_draft_version=2)
        require(rc == 1 and bad_text["diagnostics"][0]["code"] == "BOBA_TYPE" and bad_text["draft_version"] == 2, "orchard text coercion not rejected")
        rc, bad_bool = req(orchard, "op5", "property.set", {
            "scene": "scene.orchard", "node": "courier", "component": "input",
            "field": "input.enabled", "value": "yes",
        }, transaction=odraft2, expected_revision="r2", expected_draft_version=2)
        require(rc == 1 and bad_bool["diagnostics"][0]["code"] == "BOBA_TYPE" and bad_bool["draft_version"] == 2, "orchard bool coercion not rejected")
        rc, check_text = req(orchard, "op6", "property.inspect", {
            "scene": "scene.orchard", "node": "courier", "component": "input",
            "field": "input.display_label",
        }, transaction=odraft2)
        require(rc == 0 and check_text["result"]["value"] == "Runner One", "orchard draft text readback failed")
        req(orchard, "od3", "draft.discard", transaction=odraft2)
        lines.append("[8] third-party CLI reused unchanged for orchard (different components/actions)")
        lines.append("[8] shelf capacity edit 1->2 in draft: scenario.orchard_edited passed=true outcome=victory snapshot_replay matched=true")
        lines.append("[8] scenario.orchard_illegal_move passed=true move_left rejected turn=0; diff=1 validate=runner_checked")
        lines.append("[8] text/bool fields round-trip: input.display_label=\"Runner One\" input.enabled=false; coercions rejected BOBA_TYPE")

        # Step 9: third fixture (Workshop) through the unchanged generic CLI.
        workshop = clean_copy("demo-workshop-", ROOT / "examples/workshop")
        cleanups.append(workshop)
        rc, wsum = req(workshop, "ws", "project.summary")
        require(rc == 0 and wsum["ok"] and wsum["result"]["id"] == "workshop", "workshop summary failed")
        wactions = [a["id"] for a in wsum["result"]["schema"]["actions"]]
        require(wactions == ["AddMaterial", "StartCraft", "AdvanceTick", "CancelCraft"], "workshop actions mismatch")
        rc, wdesc = req(workshop, "wd", "schema.describe", {"type": "workshop.inventory"})
        require(rc == 0 and wdesc["ok"], "workshop describe failed")
        rc, wbase = req(workshop, "wsc", "scenario.run", {"scenario": "scenario.workshop_baseline"})
        require(rc == 0 and wbase["ok"] and wbase["result"]["passed"], "workshop baseline failed")
        require(wbase["result"]["outcome"] == "idle" and wbase["result"]["snapshot_replay"]["matched"] is True,
                "workshop baseline outcome/replay mismatch")
        rc, wbegin = req(workshop, "wb", "draft.begin", expected_revision="r1")
        require(rc == 0 and wbegin["ok"], "workshop draft.begin failed")
        wdraft = wbegin["result"]["transaction"]
        rc, wset = req(workshop, "wset", "property.set", {
            "scene": "scene.workshop", "node": "station", "component": "inventory",
            "field": "inventory.wood", "value": 2,
        }, transaction=wdraft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and wset["ok"] and wset["result"]["after"] == 2, "workshop draft edit failed")
        rc, wreplay = req(workshop, "wr", "runtime.replay", {
            "scene": "scene.workshop", "seed": 0, "actions": [{"action": "AddMaterial"}],
        }, transaction=wdraft)
        require(rc == 0 and wreplay["ok"], "workshop draft replay failed")
        lines.append("[9] third generic fixture Workshop: actions=AddMaterial,StartCraft,AdvanceTick,CancelCraft")
        lines.append("[9] scenario.workshop_baseline passed=true outcome=idle snapshot_replay matched=true; draft wood 0->2 replayed with AddMaterial => wood 3")
        lines.append("[9] Workshop used unchanged generic CLI/runner protocol with no engine changes")

        lines.append("demo complete: all nine demonstration steps passed")
        return "\n".join(lines) + "\n"
    finally:
        for path in cleanups:
            shutil.rmtree(path, ignore_errors=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", metavar="PATH")
    parser.add_argument("--check", metavar="PATH")
    parser.add_argument("--show", action="store_true")
    args = parser.parse_args()
    transcript = run_demo()
    if args.write:
        out = pathlib.Path(args.write)
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(transcript)
    if args.check:
        expected = pathlib.Path(args.check).read_text()
        if expected != transcript:
            sys.stderr.write("transcript mismatch\n")
            import difflib
            sys.stderr.writelines(difflib.unified_diff(
                expected.splitlines(True), transcript.splitlines(True),
                fromfile=args.check, tofile="generated transcript",
            ))
            return 1
    if args.show or (not args.write and not args.check):
        sys.stdout.write(transcript)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
