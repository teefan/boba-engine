#!/usr/bin/env python3
"""M3.6 legal-action discovery/execution agreement through the public CLI."""

import copy
import json
import os
import pathlib
import subprocess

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
    env.setdefault(
        "MTC_BIN",
        os.path.expanduser("~/.local/opt/mtc/0.41.0/bin/mtc"),
    )
    return env


ENV = toolchain_env()


def req(project, op, args=None):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    proc = subprocess.run(
        [str(BOBA), "request", "--project", str(ROOT / "examples" / project)],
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
            f"non-JSON CLI output for {op}: {proc.stdout!r} {proc.stderr!r}"
        ) from exc
    require(data.get("ok"), f"{project} {op} failed: {data}")
    return data["result"]


def set_field(snapshot, comp_type, field_id, value):
    for node in snapshot["nodes"]:
        for comp in node.get("components", []):
            if comp.get("type") == comp_type:
                comp["fields"][field_id] = value
                return
    raise AssertionError(f"component {comp_type} missing in snapshot")


def get_field(snapshot, comp_type, field_id):
    for node in snapshot["nodes"]:
        for comp in node.get("components", []):
            if comp.get("type") == comp_type:
                return comp["fields"].get(field_id)
    return None


def setup_scene(project, scene):
    inspected = req(project, "runtime.inspect", {"scene": scene})
    return inspected["final_state"]


def baseline_events(project, snapshot):
    result = req(
        project,
        "runtime.replay",
        {"snapshot": snapshot, "seed": 0, "actions": []},
    )
    return result["events"]


def legal_actions(project, snapshot):
    result = req(project, "runtime.legal_actions", {"snapshot": snapshot})
    return result["actions"]


def step_action(project, snapshot, action):
    result = req(
        project,
        "runtime.step",
        {"snapshot": snapshot, "seed": 0, "action": action, "tick_limit": 100},
    )
    return result


def verify_state(project, label, snapshot, candidates, expected_legal=None):
    legal = legal_actions(project, snapshot)
    if expected_legal is not None:
        for action in expected_legal["present"]:
            require(
                action in legal,
                f"{label}: expected {action} in legal actions {legal}",
            )
        for action in expected_legal["absent"]:
            require(
                action not in legal,
                f"{label}: expected {action} absent from legal actions {legal}",
            )
    base_events = baseline_events(project, snapshot)
    for action in candidates:
        result = step_action(project, snapshot, action)
        turn = result["turns"][0]
        advertised = action in legal
        require(
            turn["accepted"] == advertised,
            f"{label}: action {action} accepted={turn['accepted']} but advertised={advertised} (legal={legal}, turn={turn})",
        )
        if not advertised:
            require(
                result["final_state"] == snapshot,
                f"{label}: rejected action {action} mutated logical state/clock/RNG",
            )
            require(
                result["events"] == base_events,
                f"{label}: rejected action {action} changed gameplay events",
            )
    return legal


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    workshop_candidates = ["AddMaterial", "StartCraft", "AdvanceTick", "CancelCraft"]
    base = setup_scene("workshop", "scene.workshop")

    # Idle production / insufficient materials.
    idle = copy.deepcopy(base)
    verify_state(
        "workshop",
        "idle-insufficient",
        idle,
        workshop_candidates,
        {
            "present": ["AddMaterial"],
            "absent": ["StartCraft", "AdvanceTick", "CancelCraft"],
        },
    )
    idle_step = step_action("workshop", idle, "StartCraft")
    require(
        not idle_step["turns"][0]["accepted"]
        and idle_step["turns"][0]["code"] == "BOBA_INSUFFICIENT_MATERIALS",
        f"idle StartCraft rejection mismatch: {idle_step['turns'][0]}",
    )
    idle_step2 = step_action("workshop", idle, "AdvanceTick")
    require(
        not idle_step2["turns"][0]["accepted"]
        and idle_step2["turns"][0]["code"] == "BOBA_IDLE",
        f"idle AdvanceTick rejection mismatch: {idle_step2['turns'][0]}",
    )

    # AddMaterial at wood capacity 99.
    wood99 = copy.deepcopy(base)
    set_field(wood99, "workshop.inventory", "inventory.wood", 99)
    verify_state(
        "workshop",
        "wood-99",
        wood99,
        workshop_candidates,
        {"present": ["StartCraft"], "absent": ["AddMaterial"]},
    )
    cap_step = step_action("workshop", wood99, "AddMaterial")
    require(
        not cap_step["turns"][0]["accepted"]
        and cap_step["turns"][0]["code"] == "BOBA_MATERIAL_CAP",
        f"wood-99 AddMaterial rejection mismatch: {cap_step['turns'][0]}",
    )

    # Full production queue.
    full = copy.deepcopy(base)
    set_field(full, "workshop.inventory", "inventory.wood", 4)
    set_field(full, "workshop.production_queue", "queue.active", True)
    set_field(full, "workshop.production_queue", "queue.pending", 10)
    set_field(full, "workshop.production_queue", "queue.remaining_ticks", 2)
    verify_state(
        "workshop",
        "full-queue",
        full,
        workshop_candidates,
        {"present": ["AdvanceTick", "CancelCraft"], "absent": ["StartCraft"]},
    )
    full_step = step_action("workshop", full, "StartCraft")
    require(
        not full_step["turns"][0]["accepted"]
        and full_step["turns"][0]["code"] == "BOBA_QUEUE_FULL",
        f"full-queue StartCraft rejection mismatch: {full_step['turns'][0]}",
    )

    # AdvanceTick completion exceeding output capacity.
    cap = copy.deepcopy(base)
    set_field(cap, "workshop.production_queue", "queue.active", True)
    set_field(cap, "workshop.production_queue", "queue.remaining_ticks", 1)
    set_field(cap, "workshop.inventory", "inventory.planks", 99)
    verify_state(
        "workshop",
        "output-cap",
        cap,
        workshop_candidates,
        {"present": ["CancelCraft"], "absent": ["AdvanceTick"]},
    )
    cap_step2 = step_action("workshop", cap, "AdvanceTick")
    require(
        not cap_step2["turns"][0]["accepted"]
        and cap_step2["turns"][0]["code"] == "BOBA_OUTPUT_CAP",
        f"output-cap AdvanceTick rejection mismatch: {cap_step2['turns'][0]}",
    )

    # Disabled station rejects every known action.
    disabled = setup_scene("workshop", "scene.workshop_disabled_active")
    verify_state(
        "workshop",
        "disabled-station",
        disabled,
        workshop_candidates,
        {"present": [], "absent": workshop_candidates},
    )
    disabled_add = step_action("workshop", disabled, "AddMaterial")
    require(
        not disabled_add["turns"][0]["accepted"]
        and disabled_add["turns"][0]["code"] == "BOBA_STATION_DISABLED",
        f"disabled AddMaterial rejection mismatch: {disabled_add['turns'][0]}",
    )

    # Lantern agreement across a simple state transition.
    lantern_candidates = ["strike", "heavy_strike"]
    lantern = setup_scene("lantern", "scene.lantern")
    verify_state(
        "lantern",
        "ongoing",
        lantern,
        lantern_candidates,
        {"present": lantern_candidates, "absent": []},
    )
    terminal = setup_scene("lantern", "scene.lantern")
    # Apply two strikes via snapshot replay to obtain a terminal snapshot.
    replay = req(
        "lantern",
        "runtime.replay",
        {
            "snapshot": terminal,
            "seed": 0,
            "actions": [{"action": "strike"}, {"action": "strike"}],
        },
    )
    terminal = replay["final_state"]
    verify_state(
        "lantern",
        "terminal",
        terminal,
        lantern_candidates,
        {"present": [], "absent": lantern_candidates},
    )

    # Orchard: missing input component, disabled input, deadline terminal.
    orchard_candidates = ["move_right", "move_left", "collect", "deliver"]
    orchard = setup_scene("orchard", "scene.orchard")
    verify_state(
        "orchard",
        "initial",
        orchard,
        orchard_candidates,
        {"present": ["move_right"], "absent": ["move_left", "collect", "deliver"]},
    )
    disabled_input = copy.deepcopy(orchard)
    set_field(disabled_input, "orchard.courier_input", "input.enabled", False)
    verify_state(
        "orchard",
        "input-disabled",
        disabled_input,
        orchard_candidates,
        {"present": [], "absent": orchard_candidates},
    )
    missing_input = copy.deepcopy(orchard)
    for node in missing_input["nodes"]:
        node["components"] = [
            c
            for c in node.get("components", [])
            if c.get("type") != "orchard.courier_input"
        ]
    verify_state(
        "orchard",
        "input-missing",
        missing_input,
        orchard_candidates,
        {"present": [], "absent": orchard_candidates},
    )
    terminal_orchard = copy.deepcopy(orchard)
    terminal_orchard["tick"] = 4
    verify_state(
        "orchard",
        "deadline-terminal",
        terminal_orchard,
        orchard_candidates,
        {"present": [], "absent": orchard_candidates},
    )

    print(
        "ok   - Workshop legal actions agree with execution for all six audited states"
    )
    print(
        "ok   - rejected actions preserve logical state, tick, RNG and gameplay events"
    )
    print(
        "ok   - Lantern and Orchard legal discovery agrees with execution eligibility"
    )
    print("legal action tests OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
