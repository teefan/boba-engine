#!/usr/bin/env python3
"""M4.1 scene composition reproducible demonstration and integration story."""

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
        "MTC_BIN", str(pathlib.Path.home() / ".local/opt/mtc/0.41.0/bin/mtc")
    )
    return result


ENV = env()


def cli_request(project, op, args=None, **extra):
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


def code_of(data):
    diags = data.get("diagnostics") or []
    return diags[0].get("code") if diags else None


def make_workspace():
    (ROOT / "tmp").mkdir(exist_ok=True)
    workspace = pathlib.Path(tempfile.mkdtemp(prefix="m41-demo-", dir=ROOT / "tmp"))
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
    # Install the composition fixture into the temporary working project only.
    for fixture in sorted((project / "composition").glob("*.scene.json")):
        shutil.copy2(fixture, project / "content" / "scenes" / fixture.name)
    config_path = project / "boba.project.json"
    config = json.loads(config_path.read_text())
    config["playable_scenes"] = ["scene.lantern", "scene.arena"]
    config_path.write_text(json.dumps(config, indent=2, sort_keys=True) + "\n")
    return workspace, project


def resolved_fields(inspect_result):
    out = {}
    for node in inspect_result["result"]["resolved"]["nodes"]:
        addr = node["address"]
        key = (tuple(addr["path"]), addr["node"])
        for comp in node.get("components", []):
            for field_id, value in comp.get("fields", {}).items():
                out[(key, comp["id"], field_id)] = value
    return out


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    workspace, project = make_workspace()
    try:
        # 1. Resolve arena.
        rc, inspect = cli_request(project, "scene.inspect", {"scene": "scene.arena"})
        require(rc == 0 and inspect["ok"], f"arena inspect failed: {inspect}")
        resolved = inspect["result"]["resolved"]
        require(resolved["node_count"] == 6, f"arena node count mismatch: {resolved}")
        fields = resolved_fields(inspect)
        west_key = ((("west", "guard")), "body")
        east_key = ((("east", "guard")), "body")
        require(fields[(west_key, "vitals", "hp.current")] == 35, "west HP mismatch")
        require(fields[(east_key, "vitals", "hp.current")] == 45, "east HP mismatch")
        require(fields[(west_key, "vitals", "hp.maximum")] == 100, "west max mismatch")
        require(fields[(east_key, "vitals", "hp.maximum")] == 100, "east max mismatch")
        rc, east_prov = cli_request(
            project,
            "property.inspect",
            {
                "scene": "scene.arena",
                "path": ["east", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
        )
        require(rc == 0 and east_prov["ok"], f"east provenance failed: {east_prov}")
        chain = [
            (layer["owner"], layer["value"])
            for layer in east_prov["result"]["provenance"]
        ]
        require(
            chain == [("scene.target", 20), ("scene.veteran", 35), ("scene.arena", 45)],
            f"east provenance chain mismatch: {chain}",
        )

        # 2. Set west to 60 in a draft; inspect committed vs draft.
        rc, begin = cli_request(project, "draft.begin", expected_revision="r1")
        require(rc == 0 and begin["ok"], f"draft.begin failed: {begin}")
        draft = begin["result"]["transaction"]
        rc, set_resp = cli_request(
            project,
            "property.set",
            {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
                "value": 60,
            },
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=0,
        )
        require(
            rc == 0 and set_resp["ok"] and set_resp["draft_version"] == 1,
            f"property.set failed: {set_resp}",
        )
        rc, draft_west = cli_request(
            project,
            "property.inspect",
            {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
            transaction=draft,
        )
        require(rc == 0 and draft_west["result"]["value"] == 60, "draft west not 60")
        rc, committed_west = cli_request(
            project,
            "property.inspect",
            {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
        )
        require(
            rc == 0 and committed_west["result"]["value"] == 35,
            "committed west changed without commit",
        )
        rc, diff = cli_request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff["ok"], f"draft.diff failed: {diff}")
        source_changes = diff["result"].get("source_changes", [])
        require(
            len(source_changes) == 1, f"expected one authored source change: {diff}"
        )
        require(
            source_changes[0]["kind"] == "property.set", "source change kind mismatch"
        )
        require(
            source_changes[0].get("instance_path") == ["west", "guard"],
            "source path mismatch",
        )

        # 3. Commit, verify only arena source changed, restart and inspect.
        paths = [
            "content/scenes/arena.scene.json",
            "content/scenes/target.scene.json",
            "content/scenes/veteran.scene.json",
            "content/scenes/group.scene.json",
        ]
        before = {p: (project / p).read_bytes() for p in paths}
        rc, commit = cli_request(
            project,
            "draft.commit",
            transaction=draft,
            expected_revision="r1",
            expected_draft_version=1,
        )
        require(
            rc == 0 and commit["ok"] and commit["revision"] == "r2",
            f"commit failed: {commit}",
        )
        after = {p: (project / p).read_bytes() for p in paths}
        require(
            before["content/scenes/arena.scene.json"]
            != after["content/scenes/arena.scene.json"],
            "arena did not change",
        )
        for p in paths[1:]:
            require(before[p] == after[p], f"{p} changed on commit")
        rc, restart_west = cli_request(
            project,
            "property.inspect",
            {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
        )
        require(
            rc == 0 and restart_west["result"]["value"] == 60,
            "restart did not reload 60",
        )
        rc, arena_doc = cli_request(project, "scene.inspect", {"scene": "scene.arena"})
        require(rc == 0 and arena_doc["ok"], "reinspect failed")
        authored_arena = arena_doc["result"]["document"]
        require(authored_arena["format"] == "boba.scene.v2", "arena flattened on save")
        require(
            [i["id"] for i in authored_arena["instances"]] == ["west", "east"],
            "arena link structure lost",
        )
        overrides = authored_arena["overrides"]
        require(
            any(o["path"] == ["west", "guard"] and o["value"] == 60 for o in overrides),
            "west override missing",
        )

        # 4. Restart and undo restores 35 and original link structure.
        rc, undo = cli_request(project, "history.undo", expected_revision="r2")
        require(
            rc == 0 and undo["ok"] and undo["revision"] == "r3", f"undo failed: {undo}"
        )
        rc, undo_west = cli_request(
            project,
            "property.inspect",
            {
                "scene": "scene.arena",
                "path": ["west", "guard"],
                "node": "body",
                "component": "vitals",
                "field": "hp.current",
            },
        )
        require(
            rc == 0 and undo_west["result"]["value"] == 35, "undo did not restore 35"
        )
        require(
            (project / "content/scenes/arena.scene.json").read_bytes()
            == before["content/scenes/arena.scene.json"],
            "undo did not restore original arena source",
        )
        print("ok   - inspect arena (six nodes, provenance 20 -> 35 -> 45)")
        print(
            "ok   - draft property.set west 60, diff source change, commit only arena, restart and undo"
        )
        print("m41 scene demo OK")
        return 0
    finally:
        shutil.rmtree(workspace, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
