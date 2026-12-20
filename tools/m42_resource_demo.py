#!/usr/bin/env python3
"""M4.2 typed resource acceptance demonstration (fresh temporary project)."""

import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
BOBA = ROOT / "build" / "boba"
RUNNER = ROOT / "examples/workshop/build/workshop-runner"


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


def cli(project, op, args=None, **extra):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    proc = subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=ENV,
    )
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"non-JSON output for {op}: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def sha256(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def make_workspace():
    (ROOT / "tmp").mkdir(exist_ok=True)
    ws = pathlib.Path(tempfile.mkdtemp(prefix="m42-demo-", dir=ROOT / "tmp"))
    shutil.copytree(
        ROOT / "packages/runtime",
        ws / "packages/runtime",
        ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
    )
    project = ws / "examples/workshop"
    shutil.copytree(
        ROOT / "examples/workshop",
        project,
        ignore=shutil.ignore_patterns(".boba", "*.tmp.*"),
    )
    (project / "content/resources").mkdir(parents=True, exist_ok=True)
    for fixture in sorted((project / "m42/resources").glob("*.resource.json")):
        shutil.copy2(fixture, project / "content/resources" / fixture.name)
    for fixture in sorted((project / "m42/scenes").glob("*.scene.json")):
        shutil.copy2(fixture, project / "content/scenes" / fixture.name)
    for suffix in ("a", "b", "c"):
        scenario = {
            "format": "boba.scenario.v1",
            "id": f"scenario.m42_{suffix}",
            "scene": f"scene.workshop_{suffix}",
            "seed": 0,
            "tick_limit": 10,
            "actions": [
                {"action": "StartCraft"},
                {"action": "AdvanceTick"},
                {"action": "AdvanceTick"},
            ],
        }
        (project / "content/scenarios" / f"m42_{suffix}.scenario.json").write_text(
            json.dumps(scenario, indent=2, sort_keys=True) + "\n"
        )
    cfg_path = project / "boba.project.json"
    cfg = json.loads(cfg_path.read_text())
    cfg["playable_scenes"] = [
        "scene.workshop",
        "scene.workshop_a",
        "scene.workshop_b",
        "scene.workshop_c",
    ]
    cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
    return ws, project


def legal_actions(project, scene, transaction=None):
    extra = {"transaction": transaction} if transaction else {}
    rc, resp = cli(project, "runtime.legal_actions", {"scene": scene}, **extra)
    require(rc == 0 and resp.get("ok"), f"legal_actions failed: {resp}")
    return resp["result"]["actions"]


def run_scenario(project, scenario, transaction=None):
    extra = {"transaction": transaction} if transaction else {}
    rc, resp = cli(project, "scenario.run", {"scenario": scenario}, **extra)
    require(rc == 0 and resp.get("ok"), f"scenario.run failed: {resp}")
    report = resp["result"]
    turns = report["turns"]
    station = [n for n in report["final_state"]["nodes"] if n["id"] == "station"][0]
    fields = {}
    for comp in station["components"]:
        fields.update(comp["fields"])
    return report, turns, fields


def field_int(project, resource, field, transaction=None):
    extra = {"transaction": transaction} if transaction else {}
    rc, resp = cli(project, "resource.inspect", {"resource": resource}, **extra)
    require(rc == 0 and resp.get("ok"), f"resource.inspect failed: {resp}")
    return resp["result"]["resolved"]["fields"][field]


def draft_begin(project, revision):
    rc, begin = cli(project, "draft.begin", expected_revision=revision)
    require(rc == 0 and begin.get("ok"), f"draft.begin failed: {begin}")
    return begin["result"]["transaction"]


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    require(RUNNER.exists(), "workshop runner missing; run tools/build.sh")
    ws, project = make_workspace()
    try:
        cli_hash_before = sha256(BOBA)
        runner_hash_before = sha256(RUNNER)

        # 1. Discovery and impact preview.
        rc, listing = cli(project, "resource.list")
        require(rc == 0 and listing.get("ok"), f"resource.list failed: {listing}")
        ids = sorted(r["id"] for r in listing["result"]["resources"])
        require(ids == ["catalog.plank_entry", "recipe.pinned", "recipe.plank", "recipe.premium"], f"resource list mismatch: {ids}")
        rc, refs = cli(project, "resource.references", {"resource": "recipe.plank"})
        require(rc == 0 and refs.get("ok"), f"resource.references failed: {refs}")
        require(
            set(refs["result"]["dependent_scenes"]) == {"scene.workshop_a", "scene.workshop_b", "scene.workshop_c"},
            f"dependency graph mismatch: {refs['result']}",
        )
        rc, preview = cli(
            project,
            "resource.impact",
            {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4},
        )
        require(rc == 0 and preview.get("ok"), f"resource.impact failed: {preview}")
        pv = preview["result"]
        require(pv.get("gameplay_measured") is False, "impact preview claimed measured gameplay")
        changed_scenes = {c["scene"] for c in pv["changed_consumers"] if c["kind"] == "scene"}
        masked_scenes = {c["scene"] for c in pv["masked_consumers"] if c["kind"] == "scene"}
        require(changed_scenes == {"scene.workshop_a", "scene.workshop_b"}, f"changed consumers mismatch: {pv}")
        require(masked_scenes == {"scene.workshop_c"}, f"masked consumers mismatch: {pv}")
        require(
            any(m.get("resource") == "recipe.pinned" for m in pv["masked_inheritance"]),
            "pinned variant masking missing from impact",
        )
        print("$ resource.impact recipe.plank recipe.wood_cost=4")
        print("  A/B=changed C=masked_on_cost=3 pinned=masked")

        # 2. Baseline gameplay table.
        for suffix in ("a", "b", "c"):
            actions = legal_actions(project, f"scene.workshop_{suffix}")
            require("StartCraft" in actions, f"StartCraft missing in baseline {suffix}")
            report, turns, fields = run_scenario(project, f"scenario.m42_{suffix}")
            require(all(t["accepted"] for t in turns), f"baseline turns rejected {suffix}: {turns}")
            require(fields["inventory.planks"] == 1, f"baseline planks mismatch {suffix}")
            require(fields["inventory.wood"] == (1 if suffix != "c" else 0), f"baseline wood mismatch {suffix}")
            if suffix == "a":
                report_a = report
        print("$ baseline scenarios A/B -> StartCraft accepted, wood=1 planks=1; C -> wood=0 planks=1")

        # 3. Draft cost edit and scenario comparison.
        draft = draft_begin(project, "r1")
        rc, edited = cli(
            project,
            "resource.field.set",
            {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4},
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(rc == 0 and edited.get("ok") and edited["draft_version"] == 1, f"resource.field.set failed: {edited}")
        for suffix in ("a", "b"):
            actions = legal_actions(project, f"scene.workshop_{suffix}", transaction=draft)
            require("StartCraft" not in actions, f"draft {suffix} still allows StartCraft")
            report, turns, fields = run_scenario(project, f"scenario.m42_{suffix}", transaction=draft)
            require(not turns[0]["accepted"] and turns[0]["code"] == "BOBA_INSUFFICIENT_MATERIALS", f"draft {suffix} rejection mismatch: {turns[0]}")
            require(fields["inventory.wood"] == 3 and fields["inventory.planks"] == 0, f"draft {suffix} state changed unexpectedly: {fields}")
        actions_c = legal_actions(project, "scene.workshop_c", transaction=draft)
        require("StartCraft" in actions_c, "draft C lost StartCraft")
        _, turns_c, fields_c = run_scenario(project, "scenario.m42_c", transaction=draft)
        require(all(t["accepted"] for t in turns_c) and fields_c["inventory.wood"] == 0 and fields_c["inventory.planks"] == 1, f"draft C mismatch: {turns_c} {fields_c}")
        # Second client before commit sees committed data.
        require("StartCraft" in legal_actions(project, "scene.workshop_a"), "uncommitted edit leaked to second client")
        _, committed_turns, committed_fields = run_scenario(project, "scenario.m42_a")
        require(committed_turns[0]["accepted"] and committed_fields["inventory.wood"] == 1, "second client committed gameplay changed")
        print("$ draft cost=4: A/B StartCraft absent + BOBA_INSUFFICIENT_MATERIALS wood=3; C still cost=3 accepted; second client cost=2")

        # 4. Commit; data-only edit leaves CLI and runner binaries unchanged.
        plank_path = project / "content/resources/recipe_plank.resource.json"
        before_plank = plank_path.read_bytes()
        rc, commit = cli(
            project, "draft.commit", transaction=draft,
            expected_revision="r1", expected_draft_version=1, idempotency_key="m42-commit",
        )
        require(rc == 0 and commit.get("ok") and commit["revision"] == "r2", f"commit failed: {commit}")
        require(plank_path.read_bytes() != before_plank, "commit did not update resource document")
        require(sha256(BOBA) == cli_hash_before, "data-only edit rebuilt/changed generic CLI")
        require(sha256(RUNNER) == runner_hash_before, "data-only edit rebuilt/changed game runner")
        rc, stale = cli(project, "report.get", {"report": report_a["id"]})
        require(rc == 0 and stale.get("ok") and stale["result"]["stale"] is True, f"resource change did not stale old report: {stale}")
        print("$ draft.commit -> r2; CLI/runner hashes unchanged; old report stale=true")

        # 5. Restart after commit.
        require("StartCraft" not in legal_actions(project, "scene.workshop_a"), "committed A still allows StartCraft")
        require(field_int(project, "recipe.plank", "recipe.wood_cost") == 4, "restart cost not 4")
        _, turns_a, fields_a = run_scenario(project, "scenario.m42_a")
        require(not turns_a[0]["accepted"] and turns_a[0]["code"] == "BOBA_INSUFFICIENT_MATERIALS" and fields_a["inventory.wood"] == 3, "restart A did not stay rejected")
        require("StartCraft" in legal_actions(project, "scene.workshop_c"), "C affected by base commit")
        _, turns_c, fields_c = run_scenario(project, "scenario.m42_c")
        require(all(t["accepted"] for t in turns_c) and fields_c["inventory.wood"] == 0 and fields_c["inventory.planks"] == 1, "restart C changed")
        print("$ restart after commit: A/B cost=4 rejected wood=3; C cost=3 accepted")

        # 6. Undo restores original outcomes.
        rc, undo = cli(project, "history.undo", expected_revision="r2")
        require(rc == 0 and undo.get("ok") and undo["revision"] == "r3", f"undo failed: {undo}")
        require(plank_path.read_bytes() == before_plank, "undo did not restore resource document bytes")
        for suffix in ("a", "b", "c"):
            _, turns, fields = run_scenario(project, f"scenario.m42_{suffix}")
            require(all(t["accepted"] for t in turns), f"after undo {suffix} rejected")
            require(fields["inventory.planks"] == 1, f"after undo {suffix} planks mismatch")
        print("$ undo -> r3: resource bytes restored; A/B wood=1 planks=1; C unchanged")

        # 7. Duration edit reaches all three (including variant C).
        draft2 = draft_begin(project, "r3")
        rc, dur = cli(
            project, "resource.field.set",
            {"resource": "recipe.plank", "field": "recipe.duration_ticks", "value": 3},
            transaction=draft2, expected_revision="r3", expected_draft_version=0,
        )
        require(rc == 0 and dur.get("ok"), f"duration edit failed: {dur}")
        rc, imp_dur = cli(
            project, "resource.impact",
            {"resource": "recipe.plank", "field": "recipe.duration_ticks", "value": 3},
        )
        require(rc == 0 and imp_dur.get("ok"), f"duration impact failed: {imp_dur}")
        dur_changed = {c["scene"] for c in imp_dur["result"]["changed_consumers"] if c["kind"] == "scene"}
        require(dur_changed == {"scene.workshop_a", "scene.workshop_b", "scene.workshop_c"}, f"duration impact mismatch: {imp_dur}")
        for suffix in ("a", "b", "c"):
            rc, rep2 = cli(
                project, "runtime.replay",
                {"scene": f"scene.workshop_{suffix}", "actions": ["StartCraft", "AdvanceTick", "AdvanceTick"]},
                transaction=draft2,
            )
            require(rc == 0 and rep2.get("ok"), f"duration replay failed {suffix}: {rep2}")
            station = [n for n in rep2["result"]["final_state"]["nodes"] if n["id"] == "station"][0]
            fields = {}
            for comp in station["components"]:
                fields.update(comp["fields"])
            require(fields["inventory.planks"] == 0 and fields["queue.active"] is True, f"two ticks should not finish {suffix}: {fields}")
            rc, rep3 = cli(
                project, "runtime.step",
                {"scene": f"scene.workshop_{suffix}", "snapshot": rep2["result"]["final_state"], "action": "AdvanceTick"},
                transaction=draft2,
            )
            require(rc == 0 and rep3.get("ok") and rep3["result"]["turns"][0]["accepted"], f"third tick failed {suffix}: {rep3}")
            station = [n for n in rep3["result"]["final_state"]["nodes"] if n["id"] == "station"][0]
            fields = {}
            for comp in station["components"]:
                fields.update(comp["fields"])
            require(fields["inventory.planks"] == 1 and fields["queue.active"] is False, f"third tick output mismatch {suffix}: {fields}")
        rc, discard = cli(project, "draft.discard", transaction=draft2, expected_draft_version=1)
        require(rc == 0 and discard.get("ok"), f"discard failed: {discard}")
        print("$ duration 2->3 reaches A/B/C: two ticks planks=0 active; third tick planks=1")

        # 8. Pinned variant masking and override revert inheritance resumption.
        draft3 = draft_begin(project, "r3")
        rc, _ = cli(
            project, "resource.field.set",
            {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4},
            transaction=draft3, expected_revision="r3", expected_draft_version=0,
        )
        require(rc == 0, "pinned base edit failed")
        require(field_int(project, "recipe.pinned", "recipe.wood_cost", transaction=draft3) == 2, "pinned variant did not mask base change")
        rc, insp = cli(project, "resource.inspect", {"resource": "recipe.pinned"}, transaction=draft3)
        require(rc == 0 and insp.get("ok"), f"pinned inspect failed: {insp}")
        layers = insp["result"]["resolved"]["provenance"]["recipe.wood_cost"]
        require(any(l["owner"] == "recipe.pinned" and l["explicit"] and l["value"] == 2 and not l["masked"] for l in layers), f"pinned explicit layer missing: {layers}")
        rc, rev = cli(
            project, "resource.override.revert",
            {"resource": "recipe.pinned", "field": "recipe.wood_cost"},
            transaction=draft3, expected_revision="r3", expected_draft_version=1,
        )
        require(rc == 0 and rev.get("ok"), f"pinned revert failed: {rev}")
        require(rev["result"]["before"] == 2 and rev["result"]["after"] == 4, f"pinned revert did not resume inheritance: {rev}")
        require(field_int(project, "recipe.pinned", "recipe.wood_cost", transaction=draft3) == 4, "pinned variant did not inherit base after revert")
        print("$ pinned variant explicit 2 masks base 4; override.revert -> inherits 4")
        print("m42 resource demo OK")
        return 0
    finally:
        shutil.rmtree(ws, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
