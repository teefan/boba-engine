#!/usr/bin/env python3
"""M4.2 typed resource behavior, regressions, recovery and compatibility cases."""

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


def raw_request(project, payload, extra_env=None):
    env = ENV.copy()
    if extra_env:
        env.update(extra_env)
    return subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=env,
    )


def request(project, op, args=None, extra_env=None, **extra):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    proc = raw_request(project, payload, extra_env)
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"non-JSON {op}: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def fresh_project(prefix):
    (ROOT / "tmp").mkdir(exist_ok=True)
    ws = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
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


def set_playable(project, extra):
    cfg_path = project / "boba.project.json"
    cfg = json.loads(cfg_path.read_text())
    for sid in extra:
        if sid not in cfg["playable_scenes"]:
            cfg["playable_scenes"].append(sid)
    cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")


def write_content(project, rel, obj):
    path = project / "content" / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    if isinstance(obj, str):
        path.write_text(obj)
    else:
        path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
    return path


def draft_begin(project, revision="r1"):
    rc, begin = request(project, "draft.begin", expected_revision=revision)
    require(rc == 0 and begin.get("ok"), f"draft.begin failed: {begin}")
    return begin["result"]["transaction"]


def rset(project, draft, revision, version, resource, field, value, **extra):
    return request(
        project,
        "resource.field.set",
        {"resource": resource, "field": field, "value": value},
        transaction=draft,
        expected_revision=revision,
        expected_draft_version=version,
        **extra,
    )


def station_scene(sid, recipe_id, include_recipe=False, recipe_ref=None):
    comps = [
        {"id": "station", "type": "workshop.station", "fields": {"station.enabled": True}},
        {"id": "inventory", "type": "workshop.inventory", "fields": {"inventory.wood": 3, "inventory.planks": 0}},
        {"id": "queue", "type": "workshop.production_queue", "fields": {"queue.active": False, "queue.pending": 0, "queue.remaining_ticks": 0}},
    ]
    if include_recipe:
        comps.append({"id": "recipe", "type": "workshop.recipe", "fields": {"recipe.wood_cost": 2, "recipe.duration_ticks": 2, "recipe.output_planks": 1}})
    if recipe_ref is not None:
        comps.append({"id": "crafting", "type": "workshop.recipe_binding", "fields": {"binding.recipe": {"$asset": recipe_ref}}})
    return {
        "format": "boba.scene.v1",
        "id": sid,
        "nodes": [{"id": "station", "name": "Station", "enabled": True, "parent": None, "components": comps}],
    }


def make_generic_project(prefix):
    (ROOT / "tmp").mkdir(exist_ok=True)
    ws = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    project = ws / "project"
    (project / "content").mkdir(parents=True)
    descriptor = {
        "format": "boba.descriptor.v1",
        "compiler": {"version": "0.41.0", "commit": "test", "target": "linux-x86_64", "inspection": "fallback-descriptor"},
        "generator": {"version": "1"},
        "components": [],
        "resources": [
            {
                "id": "test.leaf",
                "name": "Leaf",
                "fields": [
                    {"id": "leaf.value", "name": "value", "kind": "integer", "min": 0, "max": 100, "default": 0, "editable": True}
                ],
            },
            {
                "id": "test.mid",
                "name": "Mid",
                "fields": [
                    {"id": "mid.leaf", "name": "leaf", "kind": "reference", "reference_type": "test.leaf", "editable": True},
                    {"id": "mid.value", "name": "value", "kind": "integer", "min": 0, "max": 100, "default": 0, "editable": True},
                ],
            },
            {
                "id": "test.top",
                "name": "Top",
                "fields": [
                    {"id": "top.left", "name": "left", "kind": "reference", "reference_type": "test.mid", "editable": True},
                    {"id": "top.right", "name": "right", "kind": "reference", "reference_type": "test.mid", "editable": True},
                    {"id": "top.value", "name": "value", "kind": "integer", "min": 0, "max": 100, "default": 0, "editable": True},
                ],
            },
            {
                "id": "test.loop",
                "name": "Loop",
                "fields": [
                    {"id": "loop.next", "name": "next", "kind": "reference", "reference_type": "test.loop", "editable": True},
                    {"id": "loop.value", "name": "value", "kind": "integer", "min": 0, "max": 100, "default": 0, "editable": True},
                ],
            },
        ],
        "actions": [],
    }
    (project / "schemas").mkdir()
    (project / "schemas/test.descriptor.json").write_text(json.dumps(descriptor, indent=2, sort_keys=True) + "\n")
    (project / "src").mkdir()
    (project / "src/schema.mt").write_text("public struct Placeholder:\n    value: int\n")
    cfg = {
        "format": "boba.project.v1",
        "id": "generic_test",
        "name": "Generic Test",
        "descriptor": "schemas/test.descriptor.json",
        "analysis_entry": "src/schema.mt",
        "schema_module": "generic_test.schema",
        "adapter_module": "generic_test.generated_adapter",
        "metadata_source": "legacy-descriptor",
        "content_roots": ["content"],
        "playable_scenes": [],
        "startup_scene": "scene.none",
        "dependencies": [],
        "runner": {
            "binary": "build/runner",
            "generated_adapter": "src/generated_adapter.mt",
            "manifest": "generated/adapter_manifest.json",
        },
    }
    (project / "boba.project.json").write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
    return ws, project


def case_discovery_graph_preview_and_runner_disabled():
    ws, project = fresh_project("m42-discovery-")
    try:
        # Extra scene shapes: inherited, nested repeated path, inline instance.
        base = station_scene("scene.binding_base", "recipe.plank", recipe_ref="recipe.plank")
        write_content(project, "scenes/binding_base.scene.json", base)
        write_content(project, "scenes/binding_derived.scene.json", {
            "format": "boba.scene.v2", "id": "scene.binding_derived", "base": "scene.binding_base",
            "nodes": [], "instances": [], "overrides": [],
        })
        leaf = station_scene("scene.binding_leaf", "recipe.plank", recipe_ref="recipe.plank")
        write_content(project, "scenes/binding_leaf.scene.json", leaf)
        write_content(project, "scenes/nested_mid.scene.json", {
            "format": "boba.scene.v2", "id": "scene.nested_mid", "nodes": [],
            "instances": [{"id": "guard", "parent": None, "scene": "scene.binding_leaf"}], "overrides": [],
        })
        root_station = station_scene("x", "recipe.plank", recipe_ref="recipe.plank")["nodes"]
        write_content(project, "scenes/nested_repeated.scene.json", {
            "format": "boba.scene.v2", "id": "scene.nested_repeated", "nodes": root_station,
            "instances": [{"id": "guard", "parent": None, "scene": "scene.nested_mid"}], "overrides": [],
        })
        inline_station = station_scene("x", "recipe.plank", recipe_ref="recipe.plank")["nodes"]
        inline_station[0]["id"] = "slot_station"
        write_content(project, "scenes/inline_holder.scene.json", {
            "format": "boba.scene.v2", "id": "scene.inline_holder", "nodes": root_station,
            "instances": [{
                "id": "slot", "parent": None,
                "inline": {"nodes": inline_station, "instances": [], "overrides": []},
            }],
            "overrides": [],
        })
        set_playable(project, ["scene.binding_derived", "scene.nested_repeated", "scene.inline_holder"])
        before = {p.relative_to(project).as_posix(): p.read_bytes() for p in (project / "content").rglob("*") if p.is_file()}
        rc, listing = request(project, "resource.list")
        require(rc == 0 and listing.get("ok"), f"list failed: {listing}")
        require(listing["result"]["total"] == 4 and not listing["result"]["truncated"], "list totals mismatch")
        rc, page = request(project, "resource.list", {"limit": 2, "offset": 1})
        require(rc == 0 and page["ok"] and len(page["result"]["resources"]) == 2 and page["result"]["truncated"], f"pagination mismatch: {page}")
        rc, filtered = request(project, "resource.list", {"type": "workshop.catalog_entry"})
        require(rc == 0 and [r["id"] for r in filtered["result"]["resources"]] == ["catalog.plank_entry"], f"type filter mismatch: {filtered}")
        rc, inspect = request(project, "resource.inspect", {"resource": "recipe.pinned"})
        require(rc == 0 and inspect["ok"], f"inspect failed: {inspect}")
        data = inspect["result"]
        require(data["type_version"] == 1 and data["resolved"]["editable"]["recipe.wood_cost"] is True, "inspect metadata mismatch")
        layers = data["resolved"]["provenance"]["recipe.wood_cost"]
        require(any(l["owner"] == "recipe.pinned" and l["explicit"] and l["value"] == 2 for l in layers), f"explicit equal layer missing: {layers}")
        require(any(l["masked"] for l in layers), "masked base layer missing in provenance")
        rc, refs = request(project, "resource.references", {"resource": "recipe.plank"})
        require(rc == 0 and refs["ok"], f"references failed: {refs}")
        rres = refs["result"]
        require("recipe.plank" not in rres["dependent_resources"], "self listed as dependent")
        require({"recipe.premium", "recipe.pinned", "catalog.plank_entry"}.issubset(set(rres["dependent_resources"])), f"resource dependents missing: {rres}")
        require({"scene.workshop_a", "scene.workshop_b", "scene.workshop_c", "scene.binding_derived", "scene.nested_repeated", "scene.inline_holder"}.issubset(set(rres["dependent_scenes"])), f"scene dependents missing: {rres}")
        edges = rres["edges"]
        require(any(e["source_document"] == "scene.binding_base" and e["scene"] == "scene.binding_derived" and e["reference_kind"] == "authored" for e in edges), "inherited scene edge missing")
        require(any(e["scene"] == "scene.nested_repeated" and e["instance_path"] == ["guard", "guard"] and e["node"] == "station" for e in edges), f"nested repeated path edge missing: {edges}")
        require(any(e["scene"] == "scene.inline_holder" and e["instance_path"] == ["slot"] and e["node"] == "slot_station" for e in edges), f"inline scene edge missing: {edges}")
        require(any(e["reference_kind"] == "effective" for e in edges) and any(e["reference_kind"] == "authored" for e in edges), "authored/effective edges not separated")
        require(rres.get("roots_covered"), "roots_covered missing")
        rc, refs_dep = request(project, "resource.references", {"resource": "recipe.premium", "direction": "dependencies"})
        require(rc == 0 and refs_dep["ok"] and "recipe.plank" in refs_dep["result"]["dependencies"], f"variant dependency missing: {refs_dep}")
        rc, refs_direct = request(project, "resource.references", {"resource": "recipe.plank", "transitive": False, "limit": 2})
        require(rc == 0 and refs_direct["ok"] and len(refs_direct["result"]["edges"]) <= 2 and refs_direct["result"]["truncated"], f"truncation/limit mismatch: {refs_direct}")
        rc, refs_missing = request(project, "resource.references", {"resource": "recipe.missing"})
        require(rc != 0 and code_of(refs_missing) == "BOBA_RESOURCE_MISSING_REFERENCE", f"missing resource query mismatch: {refs_missing}")
        # Preview impact and compare with actual draft diff.
        rc, impact = request(project, "resource.impact", {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4})
        require(rc == 0 and impact["ok"], f"impact failed: {impact}")
        imp = impact["result"]
        require(imp["gameplay_measured"] is False and imp["analysis_complete"] is True, "impact evidence flags wrong")
        changed_scenes = {c["scene"] for c in imp["changed_consumers"] if c["kind"] == "scene"}
        masked_scenes = {c["scene"] for c in imp["masked_consumers"] if c["kind"] == "scene"}
        require({"scene.workshop_a", "scene.workshop_b", "scene.binding_derived", "scene.nested_repeated", "scene.inline_holder"}.issubset(changed_scenes) and "scene.workshop_c" not in changed_scenes, f"impact changed scene mismatch: {changed_scenes}")
        require(masked_scenes == {"scene.workshop_c"}, f"impact masked scene mismatch: {masked_scenes}")
        require(any(e["resource"] == "recipe.pinned" for e in imp["masked_inheritance"]), "pinned masking missing from impact")
        require(imp["changed_effective_fields"][0]["before"] == 2 and imp["changed_effective_fields"][0]["after"] == 4, "impact effective fields mismatch")
        draft = draft_begin(project)
        rc, setr = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4)
        require(rc == 0 and setr["ok"], f"field set failed: {setr}")
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff["ok"], f"diff failed: {diff}")
        require(len(diff["result"]["source_changes"]) == 1 and diff["result"]["source_changes"][0]["kind"] == "resource.field.set", f"source change mismatch: {diff}")
        require(diff["result"]["effective_changes"][0]["resource"] == "recipe.plank" and diff["result"]["effective_changes"][0]["before"] == 2 and diff["result"]["effective_changes"][0]["after"] == 4, f"effective diff mismatch: {diff}")
        rc, val = request(project, "draft.validate", transaction=draft)
        require(rc == 0 and val["ok"] and val["result"]["valid"] is True and val["result"]["evidence"].get("resources_fingerprint"), f"draft validate/evidence mismatch: {val}")
        # Runner disabled: observe/preview/edit paths do not execute game code.
        runner = project / "build/workshop-runner"
        hidden = project / "build/workshop-runner.hidden"
        runner.rename(hidden)
        for op, args, extra in [
            ("resource.list", None, {}),
            ("resource.inspect", {"resource": "recipe.plank", "transaction": draft}, {"transaction": draft}),
            ("resource.references", {"resource": "recipe.plank"}, {}),
            ("resource.impact", {"resource": "recipe.plank", "field": "recipe.duration_ticks", "value": 3}, {}),
        ]:
            rc, resp = request(project, op, args, **extra)
            require(rc == 0 and resp["ok"], f"{op} with runner disabled failed: {resp}")
        rc, prop = request(
            project, "property.set",
            {"scene": "scene.workshop_a", "path": [], "node": "station", "component": "crafting", "field": "binding.recipe", "value": {"$asset": "recipe.premium"}},
            transaction=draft, expected_revision="r1", expected_draft_version=1,
        )
        require(rc == 0 and prop["ok"], f"property.set with runner disabled failed: {prop}")
        runner = hidden.rename(runner)
        # Observe-only previews did not write files (draft edits live in .boba only).
        resource_plank = project / "content/resources/recipe_plank.resource.json"
        require(resource_plank.read_bytes() == before["content/resources/recipe_plank.resource.json"], "observe/edit mutated committed resource")
        print("ok   - resource discovery, graph identity, preview evidence, draft diff and runner-free observe paths")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_resource_validation_and_moves():
    errors_to_test = [
        ("malformed", "{not json", "BOBA_JSON_SYNTAX"),
        ("version", json.dumps({"format": "boba.resource.v2", "id": "recipe.bad", "type": "workshop.recipe_definition", "fields": {}}), "BOBA_FORMAT_VERSION"),
        ("badfield", json.dumps({"format": "boba.resource.v1", "id": "recipe.bad", "type": "workshop.recipe_definition", "fields": {"recipe.nope": 1}}), "BOBA_UNKNOWN_FIELD"),
        ("range", json.dumps({"format": "boba.resource.v1", "id": "recipe.bad", "type": "workshop.recipe_definition", "fields": {"recipe.wood_cost": 99}}), "BOBA_RANGE"),
        ("type", json.dumps({"format": "boba.resource.v1", "id": "recipe.bad", "type": "workshop.recipe_definition", "fields": {"recipe.wood_cost": "two"}}), "BOBA_TYPE"),
        ("missingbase", json.dumps({"format": "boba.resource.v1", "id": "recipe.bad", "type": "workshop.recipe_definition", "base": "recipe.none", "fields": {}}), "BOBA_RESOURCE_MISSING_REFERENCE"),
        ("btype", json.dumps({"format": "boba.resource.v1", "id": "recipe.bad", "type": "workshop.recipe_definition", "base": "catalog.plank_entry", "fields": {}}), "BOBA_RESOURCE_BASE_TYPE"),
        ("selfcycle", json.dumps({"format": "boba.resource.v1", "id": "recipe.bad", "type": "workshop.recipe_definition", "base": "recipe.bad", "fields": {}}), "BOBA_RESOURCE_CYCLE"),
        ("dangling", json.dumps({"format": "boba.resource.v1", "id": "catalog.bad", "type": "workshop.catalog_entry", "fields": {"catalog.recipe": {"$asset": "recipe.none"}}}), "BOBA_RESOURCE_MISSING_REFERENCE"),
        ("wrongref", json.dumps({"format": "boba.resource.v1", "id": "catalog.bad", "type": "workshop.catalog_entry", "fields": {"catalog.recipe": {"$asset": "catalog.plank_entry"}}}), "BOBA_RESOURCE_WRONG_TYPE"),
        ("rawref", json.dumps({"format": "boba.resource.v1", "id": "catalog.bad", "type": "workshop.catalog_entry", "fields": {"catalog.recipe": "recipe.plank"}}), "BOBA_TYPE"),
    ]
    for name, text, expected in errors_to_test:
        ws, project = fresh_project(f"m42-bad-{name}-")
        try:
            write_content(project, "resources/bad.resource.json", text)
            rc, resp = request(project, "resource.list")
            require(rc != 0 and resp.get("ok") is False and code_of(resp) == expected, f"{name} expected {expected}: {resp}")
        finally:
            shutil.rmtree(ws, ignore_errors=True)
    # Indirect variant cycle with full path.
    ws, project = fresh_project("m42-cycle-indirect-")
    try:
        write_content(project, "resources/recipe_plank.resource.json", {
            "format": "boba.resource.v1", "id": "recipe.plank", "type": "workshop.recipe_definition",
            "base": "recipe.premium", "fields": {"recipe.wood_cost": 2},
        })
        rc, resp = request(project, "resource.inspect", {"resource": "recipe.plank"})
        require(rc != 0 and code_of(resp) == "BOBA_RESOURCE_CYCLE" and "recipe.plank" in msg_of(resp) and "recipe.premium" in msg_of(resp), f"indirect cycle diagnostic mismatch: {resp}")
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    # Duplicate ID names both source locations, independent of catalog order.
    ws, project = fresh_project("m42-duplicate-")
    try:
        duplicate = json.loads((project / "content/resources/recipe_plank.resource.json").read_text())
        write_content(project, "resources/zz_duplicate.resource.json", duplicate)
        rc, resp = request(project, "resource.list")
        require(rc != 0 and code_of(resp) == "BOBA_DUPLICATE_ID", f"duplicate id not rejected: {resp}")
        message = msg_of(resp)
        require("content/resources/recipe_plank.resource.json" in message and "content/resources/zz_duplicate.resource.json" in message, f"duplicate locations missing: {message}")
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    # Move stability: move/rename resource file without changing ID.
    ws, project = fresh_project("m42-move-")
    try:
        source = project / "content/resources/recipe_plank.resource.json"
        moved = project / "content/resources/nested/deep/plank_moved.resource.json"
        moved.parent.mkdir(parents=True)
        shutil.move(str(source), str(moved))
        rc, listing = request(project, "resource.list")
        require(rc == 0 and any(r["id"] == "recipe.plank" and r["source"] == "content/resources/nested/deep/plank_moved.resource.json" for r in listing["result"]["resources"]), f"moved asset source mismatch: {listing}")
        rc, val = request(project, "resource.inspect", {"resource": "recipe.plank"})
        require(rc == 0 and val["result"]["resolved"]["fields"]["recipe.wood_cost"] == 2, f"moved asset resolution failed: {val}")
        rc, legal = request(project, "runtime.legal_actions", {"scene": "scene.workshop_a"})
        require(rc == 0 and "StartCraft" in legal["result"]["actions"], "moved asset broke gameplay")
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    # Generic project: unrelated small resource type, strong reference diamond and cycles.
    ws, project = make_generic_project("m42-generic-")
    try:
        write_content(project, "leaf.resource.json", {"format": "boba.resource.v1", "id": "chain.leaf", "type": "test.leaf", "fields": {"leaf.value": 3}})
        write_content(project, "mid1.resource.json", {"format": "boba.resource.v1", "id": "chain.mid1", "type": "test.mid", "fields": {"mid.leaf": {"$asset": "chain.leaf"}, "mid.value": 1}})
        write_content(project, "mid2.resource.json", {"format": "boba.resource.v1", "id": "chain.mid2", "type": "test.mid", "fields": {"mid.leaf": {"$asset": "chain.leaf"}, "mid.value": 2}})
        write_content(project, "top.resource.json", {"format": "boba.resource.v1", "id": "chain.top", "type": "test.top", "fields": {"top.left": {"$asset": "chain.mid1"}, "top.right": {"$asset": "chain.mid2"}, "top.value": 4}})
        rc, listing = request(project, "resource.list")
        require(rc == 0 and listing["ok"] and listing["result"]["total"] == 4, f"generic resource list failed: {listing}")
        rc, refs = request(project, "resource.references", {"resource": "chain.leaf"})
        require(rc == 0 and refs["ok"] and set(refs["result"]["dependent_resources"]) == {"chain.mid1", "chain.mid2", "chain.top"}, f"generic diamond failed: {refs}")
        rc, top_refs = request(project, "resource.references", {"resource": "chain.top", "direction": "dependencies"})
        require(rc == 0 and top_refs["ok"] and set(top_refs["result"]["dependencies"]) == {"chain.mid1", "chain.mid2", "chain.leaf"}, f"generic transitive dependencies failed: {top_refs}")
        write_content(project, "loop_a.resource.json", {"format": "boba.resource.v1", "id": "chain.loop_a", "type": "test.loop", "fields": {"loop.next": {"$asset": "chain.loop_b"}}})
        write_content(project, "loop_b.resource.json", {"format": "boba.resource.v1", "id": "chain.loop_b", "type": "test.loop", "fields": {"loop.next": {"$asset": "chain.loop_a"}}})
        rc, cycle = request(project, "resource.inspect", {"resource": "chain.loop_a"})
        require(rc != 0 and code_of(cycle) == "BOBA_RESOURCE_CYCLE", f"generic strong reference cycle not rejected: {cycle}")
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    print("ok   - resource validation failures, duplicate locations, move stability and generic resource reuse")


def case_authoring_constraints_and_idempotency():
    ws, project = fresh_project("m42-authoring-")
    try:
        draft = draft_begin(project)
        # Rejections leave draft version/value intact.
        rejections = [
            ("unknown", "recipe.nope", 1, "BOBA_UNKNOWN_FIELD"),
            ("range", "recipe.wood_cost", 99, "BOBA_RANGE"),
            ("rawref", "recipe.wood_cost", "two", "BOBA_TYPE"),
        ]
        for name, field, value, code in rejections:
            rc, resp = rset(project, draft, "r1", 0, "recipe.plank", field, value)
            require(rc != 0 and code_of(resp) == code, f"{name} rejection mismatch: {resp}")
        rc, badref = rset(project, draft, "r1", 0, "catalog.plank_entry", "catalog.recipe", "recipe.plank")
        require(rc != 0 and code_of(badref) == "BOBA_TYPE", f"raw reference string accepted: {badref}")
        rc, badasset = rset(project, draft, "r1", 0, "catalog.plank_entry", "catalog.recipe", {"$asset": "catalog.plank_entry"})
        require(rc != 0 and code_of(badasset) == "BOBA_RESOURCE_WRONG_TYPE", f"wrong asset type accepted: {badasset}")
        rc, missingasset = rset(project, draft, "r1", 0, "catalog.plank_entry", "catalog.recipe", {"$asset": "recipe.none"})
        require(rc != 0 and code_of(missingasset) == "BOBA_RESOURCE_MISSING_REFERENCE", f"missing asset accepted: {missingasset}")
        # Existing inline Recipe component remains read-only.
        rc, readonly = request(
            project, "property.set",
            {"scene": "scene.workshop", "path": [], "node": "station", "component": "recipe", "field": "recipe.wood_cost", "value": 4},
            transaction=draft, expected_revision="r1", expected_draft_version=0,
        )
        require(rc != 0 and code_of(readonly) == "BOBA_READ_ONLY_FIELD", f"inline Recipe read-only weakened: {readonly}")
        rc, insp = request(project, "resource.inspect", {"resource": "recipe.plank"}, transaction=draft)
        require(insp["result"]["resolved"]["fields"]["recipe.wood_cost"] == 2, "rejected edit changed value")
        # Valid field set plus idempotency.
        rc, ok = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4, idempotency_key="res-set")
        require(rc == 0 and ok["ok"] and ok["draft_version"] == 1, f"field setup failed: {ok}")
        rc, again = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4, idempotency_key="res-set")
        require(rc == 0 and again["ok"] and again["result"] == ok["result"], f"idempotent repeat mismatch: {again}")
        rc, conflict = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 5, idempotency_key="res-set")
        require(rc != 0 and code_of(conflict) == "BOBA_IDEMPOTENCY_CONFLICT", f"idempotency conflict missing: {conflict}")
        # Reference rebind via resource.field.set validates and commits.
        rc, rebind = rset(project, draft, "r1", 1, "catalog.plank_entry", "catalog.recipe", {"$asset": "recipe.premium"})
        require(rc == 0 and rebind["ok"], f"reference field set failed: {rebind}")
        rc, diff = request(project, "draft.diff", transaction=draft)
        require(rc == 0 and diff["result"]["change_count"] == 2 and diff["result"]["changed_document_count"] == 2, f"multi-edit draft diff mismatch: {diff}")
        rc, commit_multi = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=2)
        require(rc != 0 and code_of(commit_multi) == "BOBA_MULTI_DOCUMENT_UNSUPPORTED", f"multi-resource commit not rejected: {commit_multi}")
        # Fresh draft commits one resource; commit idempotency.
        rc, disc = request(project, "draft.discard", transaction=draft, expected_draft_version=2)
        require(rc == 0 and disc["ok"], "discard failed")
        draft = draft_begin(project)
        rc, ok = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4)
        require(rc == 0 and ok["ok"], "second field setup failed")
        rc, commit = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1, idempotency_key="res-commit")
        require(rc == 0 and commit["ok"] and commit["revision"] == "r2", f"resource commit failed: {commit}")
        require(commit["result"]["evidence"].get("resources_fingerprint"), f"commit evidence missing resource fingerprint: {commit}")
        digest_after = sha(project / "content/resources/recipe_plank.resource.json")
        rc, repeat = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1, idempotency_key="res-commit")
        require(rc == 0 and repeat["ok"] and repeat["result"] == commit["result"], f"commit idempotency mismatch: {repeat}")
        require(sha(project / "content/resources/recipe_plank.resource.json") == digest_after, "idempotent commit rewrote file")
        rc, different = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=0, idempotency_key="res-commit")
        require(rc != 0 and code_of(different) == "BOBA_IDEMPOTENCY_CONFLICT", f"commit key reuse conflict missing: {different}")
        # Undo restores resource and history.
        rc, undo = request(project, "history.undo", expected_revision="r2")
        require(rc == 0 and undo["ok"] and undo["revision"] == "r3", f"resource undo failed: {undo}")
        rc, restored = request(project, "resource.inspect", {"resource": "recipe.plank"})
        require(restored["result"]["resolved"]["fields"]["recipe.wood_cost"] == 2, "undo did not restore resource")
        # Pinned variant masking and revert resumes inheritance.
        draft2 = draft_begin(project, "r3")
        rc, base_edit = rset(project, draft2, "r3", 0, "recipe.plank", "recipe.wood_cost", 4)
        require(rc == 0 and base_edit["ok"], "pinned base edit failed")
        rc, pinned = request(project, "resource.inspect", {"resource": "recipe.pinned"}, transaction=draft2)
        require(pinned["result"]["resolved"]["fields"]["recipe.wood_cost"] == 2, "pinned variant did not mask base")
        rc, reverting = request(
            project, "resource.override.revert",
            {"resource": "recipe.pinned", "field": "recipe.wood_cost"},
            transaction=draft2, expected_revision="r3", expected_draft_version=1,
        )
        require(rc == 0 and reverting["ok"] and reverting["result"]["after"] == 4, f"pinned revert failed: {reverting}")
        rc, bad_revert = request(
            project, "resource.override.revert",
            {"resource": "recipe.plank", "field": "recipe.wood_cost"},
            transaction=draft2, expected_revision="r3", expected_draft_version=2,
        )
        require(rc != 0 and code_of(bad_revert) == "BOBA_OVERRIDE_NOT_FOUND", f"base override revert not rejected: {bad_revert}")
        print("ok   - resource authoring constraints, idempotency, single-change guard, undo and pinned variant revert")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_conflicts_external_edits_and_crash_recovery():
    # Two clients competing on revision.
    ws, project = fresh_project("m42-compete-")
    try:
        d1 = draft_begin(project, "r1")
        d2 = draft_begin(project, "r1")
        require(d1 != d2, "two drafts reused id")
        rc, a = rset(project, d1, "r1", 0, "recipe.plank", "recipe.wood_cost", 4)
        require(rc == 0 and a["ok"], "d1 edit failed")
        rc, b = rset(project, d2, "r1", 0, "recipe.plank", "recipe.wood_cost", 5)
        require(rc == 0 and b["ok"], f"d2 edit failed: {b}")
        rc, c1 = request(project, "draft.commit", transaction=d1, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and c1["ok"] and c1["revision"] == "r2", "d1 commit failed")
        before_state = (project / ".boba/state.json").read_bytes()
        rc, c2 = request(project, "draft.commit", transaction=d2, expected_revision="r1", expected_draft_version=1)
        require(rc != 0 and code_of(c2) == "BOBA_STALE_REVISION", f"stale concurrent commit not rejected: {c2}")
        require((project / ".boba/state.json").read_bytes() == before_state, "stale commit changed state")
    finally:
        shutil.rmtree(ws, ignore_errors=True)
    # External dependency edit, own conflict, added dependent, added consumer.
    for kind, expected in [
        ("dependency", "BOBA_STALE_DEPENDENCY"),
        ("own", "BOBA_CONFLICT"),
        ("added_resource", "BOBA_STALE_DEPENDENCY"),
        ("added_scene", "BOBA_STALE_DEPENDENCY"),
    ]:
        ws, project = fresh_project(f"m42-ext-{kind}-")
        try:
            draft = draft_begin(project, "r1")
            rc, setr = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4)
            require(rc == 0 and setr["ok"], "setup edit failed")
            plank_path = project / "content/resources/recipe_plank.resource.json"
            if kind == "dependency":
                prem_path = project / "content/resources/recipe_premium.resource.json"
                prem = json.loads(prem_path.read_text())
                prem["fields"]["recipe.wood_cost"] = 5
                prem_path.write_text(json.dumps(prem, indent=2, sort_keys=True) + "\n")
            elif kind == "own":
                obj = json.loads(plank_path.read_text())
                obj["fields"]["recipe.output_planks"] = 2
                plank_path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
            elif kind == "added_resource":
                write_content(project, "resources/extra_entry.resource.json", {
                    "format": "boba.resource.v1", "id": "catalog.extra", "type": "workshop.catalog_entry",
                    "fields": {"catalog.recipe": {"$asset": "recipe.plank"}},
                })
            else:
                write_content(project, "scenes/extra_consumer.scene.json", station_scene("scene.extra_consumer", "recipe.plank", recipe_ref="recipe.plank"))
            state_before = (project / ".boba/state.json").read_bytes() if (project / ".boba/state.json").exists() else b""
            rc, commit = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
            require(rc != 0 and commit["ok"] is False and code_of(commit) == expected, f"{kind} expected {expected}: {commit}")
            if state_before:
                require((project / ".boba/state.json").read_bytes() == state_before, f"{kind} partial state write")
            rc, cur = request(project, "resource.inspect", {"resource": "recipe.plank"})
            require(rc == 0 and cur["result"]["resolved"]["fields"]["recipe.wood_cost"] == 2, f"{kind} committed partial edit")
        finally:
            shutil.rmtree(ws, ignore_errors=True)
    # Crash injection at each publication boundary.
    points = {
        "after_recovery": 86,
        "after_temp_write": 84,
        "after_rename": 87,
        "after_state_save": 85,
        "after_draft_remove": 88,
    }
    for point, exit_code in points.items():
        ws, project = fresh_project(f"m42-crash-{point}-")
        try:
            draft = draft_begin(project, "r1")
            rc, setr = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4)
            require(rc == 0 and setr["ok"], "crash setup edit failed")
            plank_path = project / "content/resources/recipe_plank.resource.json"
            before = plank_path.read_bytes()
            proc = raw_request(
                project,
                {"protocol": "boba.v1", "id": "c", "op": "draft.commit", "transaction": draft, "expected_revision": "r1", "expected_draft_version": 1},
                {"BOBA_TEST_CRASH_POINT": point},
            )
            require(proc.returncode == exit_code, f"crash {point}: expected {exit_code}, got {proc.returncode}")
            rc, ins = request(project, "resource.inspect", {"resource": "recipe.plank"})
            require(rc == 0 and ins["ok"], f"crash {point}: recovery request failed: {ins}")
            state = json.loads((project / ".boba/state.json").read_text())
            rev = state["revision"]
            if point in ("after_recovery", "after_temp_write"):
                require(rev == "r1" and len(state["history"]) == 0 and plank_path.read_bytes() == before, f"crash {point}: state should be old")
            else:
                require(rev == "r2" and len(state["history"]) == 1 and plank_path.read_bytes() != before, f"crash {point}: state should be new")
            require(not (project / ".boba/recovery.json").exists(), f"crash {point}: recovery record not cleared")
            require(not list(project.rglob("*.tmp.*")), f"crash {point}: temp file left behind")
            if rev == "r2":
                rc, undo = request(project, "history.undo", expected_revision="r2")
                require(rc == 0 and undo["ok"] and plank_path.read_bytes() == before, f"crash {point}: undo after recovery failed")
        finally:
            shutil.rmtree(ws, ignore_errors=True)
    print("ok   - concurrent drafts, external edits, added dependents and crash recovery boundaries")


def case_runner_failures_and_stale_snapshots():
    ws, project = fresh_project("m42-runner-failures-")
    try:
        write_content(project, "scenes/missing_binding.scene.json", station_scene("scene.missing_binding", "recipe.plank", recipe_ref=None))
        write_content(project, "scenes/ambiguous.scene.json", station_scene("scene.ambiguous", "recipe.plank", include_recipe=True, recipe_ref="recipe.plank"))
        write_content(project, "scenes/wrong_type.scene.json", station_scene("scene.wrong_type", "recipe.plank", recipe_ref="catalog.plank_entry"))
        write_content(project, "scenes/missing_asset.scene.json", station_scene("scene.missing_asset", "recipe.plank", recipe_ref="recipe.none"))
        rc, missing = request(project, "runtime.replay", {"scene": "scene.missing_asset", "actions": ["StartCraft"]})
        require(rc != 0 and code_of(missing) == "BOBA_RESOURCE_MISSING_REFERENCE", f"missing asset runtime failure mismatch: {missing}")
        rc, wrong = request(project, "runtime.replay", {"scene": "scene.wrong_type", "actions": ["StartCraft"]})
        require(rc != 0 and code_of(wrong) == "BOBA_RESOURCE_WRONG_TYPE", f"wrong type runtime failure mismatch: {wrong}")
        rc, no_binding = request(project, "runtime.replay", {"scene": "scene.missing_binding", "actions": ["StartCraft"]})
        require(rc == 0 and no_binding["ok"] and not no_binding["result"]["turns"][0]["accepted"] and no_binding["result"]["turns"][0]["code"] == "BOBA_MISSING_RECIPE_BINDING", f"missing binding failure mismatch: {no_binding}")
        rc, ambiguous = request(project, "runtime.replay", {"scene": "scene.ambiguous", "actions": ["StartCraft"]})
        require(rc == 0 and ambiguous["ok"] and not ambiguous["result"]["turns"][0]["accepted"] and ambiguous["result"]["turns"][0]["code"] == "BOBA_AMBIGUOUS_RECIPE_SOURCE", f"ambiguous recipe failure mismatch: {ambiguous}")
        for name in ("missing_binding", "ambiguous", "wrong_type", "missing_asset"):
            (project / f"content/scenes/{name}.scene.json").unlink()
        # Scenario report and stale snapshot rejection across resource-only edit.
        scenario = {
            "format": "boba.scenario.v1", "id": "scenario.a_loop", "scene": "scene.workshop_a",
            "seed": 7, "tick_limit": 10,
            "actions": [{"action": "StartCraft"}, {"action": "AdvanceTick"}, {"action": "AdvanceTick"}],
        }
        write_content(project, "scenarios/a_loop.scenario.json", scenario)
        rc, run1 = request(project, "scenario.run", {"scenario": "scenario.a_loop"})
        require(rc == 0 and run1["ok"] and run1["result"]["passed"], f"baseline scenario failed: {run1}")
        report = run1["result"]
        snapshot = report["final_state"]
        require(snapshot.get("resources_fingerprint") and report.get("resources_fingerprint"), "resource identity missing from simulation evidence")
        require(report["replay"].get("resources_fingerprint") == report["resources_fingerprint"], "replay evidence resource identity mismatch")
        snapshot_copy = json.dumps(snapshot, sort_keys=True)
        cli_hash = sha(BOBA)
        runner_hash = sha(project / "build/workshop-runner")
        draft = draft_begin(project, "r1")
        rc, setr = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4)
        require(rc == 0 and setr["ok"], "resource edit failed")
        rc, commit = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=1)
        require(rc == 0 and commit["ok"] and commit["revision"] == "r2", f"resource commit failed: {commit}")
        require(sha(BOBA) == cli_hash and sha(project / "build/workshop-runner") == runner_hash, "data-only edit changed CLI/runner binary")
        rc, stale = request(project, "report.get", {"report": report["id"]})
        require(rc == 0 and stale["ok"] and stale["result"]["stale"] is True, f"changed resource did not stale old report: {stale}")
        state_before = (project / ".boba/state.json").read_bytes()
        rc, stale_replay = request(project, "runtime.replay", {"snapshot": snapshot, "actions": ["AdvanceTick"]})
        require(rc != 0 and code_of(stale_replay) == "BOBA_STALE_RESOURCE_SNAPSHOT", f"old snapshot was not rejected after resource change: {stale_replay}")
        require(json.dumps(snapshot, sort_keys=True) == snapshot_copy, "rejected stale replay mutated snapshot state")
        require((project / ".boba/state.json").read_bytes() == state_before, "rejected stale replay mutated project state")
        # Fresh run works and uses new resource.
        rc, run2 = request(project, "scenario.run", {"scenario": "scenario.a_loop"})
        require(rc == 0 and run2["ok"] and not run2["result"]["turns"][0]["accepted"] and run2["result"]["turns"][0]["code"] == "BOBA_INSUFFICIENT_MATERIALS", f"post-commit run did not use new resource: {run2}")
        print("ok   - actionable resource failures, stale snapshot rejection and data-only binary hashes")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_reference_preservation_through_detach():
    ws, project = fresh_project("m42-detach-refs-")
    try:
        host = {
            "format": "boba.scene.v2",
            "id": "scene.host",
            "nodes": [],
            "instances": [
                {"id": "station_a", "parent": None, "scene": "scene.workshop_a"},
                {"id": "station_b", "parent": None, "scene": "scene.workshop_a"},
            ],
            "overrides": [
                {"path": ["station_b"], "node": "station", "component": "crafting", "field": "binding.recipe", "value": {"$asset": "recipe.premium"}}
            ],
        }
        write_content(project, "scenes/host.scene.json", host)
        set_playable(project, ["scene.host"])
        rc, refs = request(project, "resource.references", {"resource": "recipe.premium"})
        require(rc == 0 and refs["ok"], f"host references failed: {refs}")
        require(any(e["scene"] == "scene.host" and e["instance_path"] == ["station_b"] and e["reference_kind"] == "effective" for e in refs["result"]["edges"]), f"host nested override edge missing: {refs}")
        # property.set nested reference rebind in draft.
        draft = draft_begin(project, "r1")
        rc, bound = request(
            project, "property.set",
            {"scene": "scene.host", "path": ["station_a"], "node": "station", "component": "crafting", "field": "binding.recipe", "value": {"$asset": "recipe.premium"}},
            transaction=draft, expected_revision="r1", expected_draft_version=0,
        )
        require(rc == 0 and bound["ok"] and bound["result"]["after"] == {"$asset": "recipe.premium"}, f"nested reference property.set failed: {bound}")
        rc, refs_draft = request(project, "resource.references", {"resource": "recipe.premium"}, transaction=draft)
        require(rc == 0 and refs_draft["ok"] and any(e["scene"] == "scene.host" and e["instance_path"] == ["station_a"] and e["reference_kind"] == "effective" for e in refs_draft["result"]["edges"]), f"draft reference graph did not follow override: {refs_draft}")
        rc, wrong = request(
            project, "property.set",
            {"scene": "scene.host", "path": ["station_a"], "node": "station", "component": "crafting", "field": "binding.recipe", "value": {"$asset": "catalog.plank_entry"}},
            transaction=draft, expected_revision="r1", expected_draft_version=1,
        )
        require(rc != 0 and code_of(wrong) == "BOBA_RESOURCE_WRONG_TYPE", f"nested wrong type accepted: {wrong}")
        rc, disc = request(project, "draft.discard", transaction=draft, expected_draft_version=1)
        require(rc == 0 and disc["ok"], "discard failed")
        # make_unique preserves shared asset reference.
        draft = draft_begin(project, "r1")
        rc, unique = request(project, "scene.instance.make_unique", {"scene": "scene.host", "path": ["station_a"]}, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and unique["ok"], f"make_unique failed: {unique}")
        rc, inspected = request(project, "scene.inspect", {"scene": "scene.host"}, transaction=draft)
        require(rc == 0 and inspected["ok"], f"inspect after make_unique failed: {inspected}")
        bnodes = inspected["result"]["resolved"]["nodes"]
        binding_node = [n for n in bnodes if n["address"]["path"] == ["station_a"] and n["address"]["node"] == "station"][0]
        crafting = [c for c in binding_node["components"] if c["id"] == "crafting"][0]
        require(crafting["fields"]["binding.recipe"] == {"$asset": "recipe.plank"}, f"make_unique lost reference: {crafting}")
        rc, disc = request(project, "draft.discard", transaction=draft, expected_draft_version=1)
        require(rc == 0 and disc["ok"], "discard 2 failed")
        # unpack preserves reference fields.
        draft = draft_begin(project, "r1")
        rc, unpacked = request(project, "scene.instance.unpack", {"scene": "scene.host", "path": ["station_a"]}, transaction=draft, expected_revision="r1", expected_draft_version=0)
        require(rc == 0 and unpacked["ok"], f"unpack failed: {unpacked}")
        rc, inspected = request(project, "scene.inspect", {"scene": "scene.host"}, transaction=draft)
        require(rc == 0 and inspected["ok"], f"inspect after unpack failed: {inspected}")
        unpacked_nodes = inspected["result"]["resolved"]["nodes"]
        local_bindings = [n for n in unpacked_nodes if n["address"]["path"] == [] and any(c["id"] == "crafting" for c in n["components"]) and n["local_id"].startswith("unpack_")]
        require(len(local_bindings) == 1, f"unpacked station binding missing: {unpacked_nodes}")
        crafting = [c for c in local_bindings[0]["components"] if c["id"] == "crafting"][0]
        require(crafting["fields"]["binding.recipe"] == {"$asset": "recipe.plank"}, f"unpack lost reference: {crafting}")
        print("ok   - asset references survive nested overrides, make_unique and unpack")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_finding_occurrence_paths_and_closure():
    # 1A: three siblings with identical local ids keep distinct occurrence addresses.
    ws, project = fresh_project("m42-occurrences-")
    try:
        write_content(project, "scenes/fragment.scene.json", station_scene("scene.fragment", "recipe.plank", recipe_ref="recipe.plank"))
        write_content(project, "scenes/three.scene.json", {
            "format": "boba.scene.v2", "id": "scene.three", "nodes": [],
            "instances": [
                {"id": "west", "parent": None, "scene": "scene.fragment"},
                {"id": "east", "parent": None, "scene": "scene.fragment"},
                {"id": "north", "parent": None, "scene": "scene.fragment"},
            ],
            "overrides": [],
        })
        cfg_path = project / "boba.project.json"
        cfg = json.loads(cfg_path.read_text())
        cfg["playable_scenes"] = ["scene.three"]
        cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
        rc, refs = request(project, "resource.references", {"resource": "recipe.plank", "limit": 100})
        require(rc == 0 and refs["ok"], f"occurrence references failed: {refs}")
        eff_edges = [e for e in refs["result"]["edges"] if e["scene"] == "scene.three" and e["reference_kind"] == "effective"]
        paths = [e["instance_path"] for e in eff_edges]
        require(sorted(paths) == [["east"], ["north"], ["west"]] and len(paths) == 3, f"effective occurrence paths mismatch: {paths}")
        require(len({json.dumps(e, sort_keys=True) for e in eff_edges}) == 3, f"duplicate occurrence edge: {eff_edges}")
        rc, refs_repeat = request(project, "resource.references", {"resource": "recipe.plank", "limit": 100})
        require(rc == 0 and refs_repeat["ok"], f"repeat references failed: {refs_repeat}")
        repeat_paths = [e["instance_path"] for e in refs_repeat["result"]["edges"] if e["scene"] == "scene.three" and e["reference_kind"] == "effective"]
        require(repeat_paths == paths, f"effective occurrence ordering unstable: {paths} vs {repeat_paths}")
        require([json.dumps(e, sort_keys=True) for e in refs_repeat["result"]["edges"]] == [json.dumps(e, sort_keys=True) for e in refs["result"]["edges"]], "reference ordering changed across identical requests")
        # Pagination returns stable pages without duplicates across pages.
        total = refs["result"]["total_edges_selected"]
        collected = []
        page_paths = []
        offset = 0
        while offset < total:
            rc, page = request(project, "resource.references", {"resource": "recipe.plank", "limit": 1, "offset": offset})
            require(rc == 0 and page["ok"], f"occurrence page {offset} failed: {page}")
            require(page["result"]["total_edges_selected"] == total, f"page total unstable: {page['result']}")
            collected.extend(json.dumps(e, sort_keys=True) for e in page["result"]["edges"])
            for e in page["result"]["edges"]:
                if e["scene"] == "scene.three" and e["reference_kind"] == "effective":
                    page_paths.append(e["instance_path"])
            offset += 1
        require(len(collected) == len(set(collected)), f"pagination duplicated edges: {collected}")
        require(collected == [json.dumps(e, sort_keys=True) for e in refs["result"]["edges"]], "pagination order diverged from full response")
        require(page_paths == paths, f"pagination occurrence paths mismatch: {page_paths} vs {paths}")
        require(len(page_paths) == 3, f"pagination lost occurrence path: {page_paths}")
        # Rebind only east, then preview base cost: west/north changed, east masked with exact address.
        draft = draft_begin(project, "r1")
        rc, bound = request(
            project, "property.set",
            {"scene": "scene.three", "path": ["east"], "node": "station", "component": "crafting", "field": "binding.recipe", "value": {"$asset": "recipe.premium"}},
            transaction=draft, expected_revision="r1", expected_draft_version=0,
        )
        require(rc == 0 and bound["ok"], f"east rebind failed: {bound}")
        rc, impact = request(project, "resource.impact", {"resource": "recipe.plank", "field": "recipe.wood_cost", "value": 4}, transaction=draft)
        require(rc == 0 and impact["ok"], f"occurrence impact failed: {impact}")
        changed = [c for c in impact["result"]["changed_consumers"] if c["kind"] == "scene"]
        masked = [c for c in impact["result"]["masked_consumers"] if c["kind"] == "scene"]
        require(len(changed) == 2, f"expected west and north changed: {changed}")
        require(sorted(c["path"] for c in changed) == [["north"], ["west"]], f"changed paths mismatch: {changed}")
        for c in changed:
            require(c["scene"] == "scene.three" and c["node"] == "station" and c["component"] == "crafting" and c["field"] == "binding.recipe", f"changed address mismatch: {c}")
        require(len(masked) == 1 and masked[0]["path"] == ["east"] and masked[0]["node"] == "station" and masked[0]["component"] == "crafting" and masked[0]["field"] == "binding.recipe", f"masked east address mismatch: {masked}")
        print("ok   - sibling occurrence paths stay distinct through graph, pagination and masked preview")
    finally:
        shutil.rmtree(ws, ignore_errors=True)

    # 1B: unrelated consumers excluded; direct, indirect and diamond closures preserved.
    ws, project = make_generic_project("m42-closure-")
    try:
        descriptor = {
            "format": "boba.descriptor.v1",
            "compiler": {"version": "0.41.0", "commit": "test", "target": "linux-x86_64", "inspection": "fallback-descriptor"},
            "generator": {"version": "1"},
            "components": [
                {"id": "test.recipe_holder", "name": "Recipe Holder", "fields": [
                    {"id": "holder.recipe", "name": "recipe", "kind": "reference", "reference_type": "test.recipe", "editable": True}
                ]},
                {"id": "test.unrelated_holder", "name": "Unrelated Holder", "fields": [
                    {"id": "holder.other", "name": "other", "kind": "reference", "reference_type": "test.recipe", "editable": True}
                ]},
                {"id": "test.catalog_holder", "name": "Catalog Holder", "fields": [
                    {"id": "holder.catalog", "name": "catalog", "kind": "reference", "reference_type": "test.catalog", "editable": True}
                ]},
            ],
            "resources": [
                {"id": "test.recipe", "name": "Recipe", "fields": [
                    {"id": "recipe.cost", "name": "cost", "kind": "integer", "min": 1, "max": 100, "default": 2, "editable": True}
                ]},
                {"id": "test.catalog", "name": "Catalog", "fields": [
                    {"id": "catalog.recipe", "name": "recipe", "kind": "reference", "reference_type": "test.recipe", "editable": True}
                ]},
                {"id": "test.bundle", "name": "Bundle", "fields": [
                    {"id": "bundle.left", "name": "left", "kind": "reference", "reference_type": "test.catalog", "editable": True},
                    {"id": "bundle.right", "name": "right", "kind": "reference", "reference_type": "test.catalog", "editable": True},
                ]},
            ],
            "actions": [],
        }
        (project / "schemas/test.descriptor.json").write_text(json.dumps(descriptor, indent=2, sort_keys=True) + "\n")
        (project / "src/schema.mt").write_text("public struct Placeholder:\n    value: int\n")
        write_content(project, "recipe_plank.resource.json", {"format": "boba.resource.v1", "id": "recipe.plank", "type": "test.recipe", "fields": {"recipe.cost": 2}})
        write_content(project, "recipe_unrelated.resource.json", {"format": "boba.resource.v1", "id": "recipe.unrelated", "type": "test.recipe", "fields": {"recipe.cost": 9}})
        write_content(project, "catalog_plank.resource.json", {"format": "boba.resource.v1", "id": "catalog.plank_entry", "type": "test.catalog", "fields": {"catalog.recipe": {"$asset": "recipe.plank"}}})
        write_content(project, "catalog_unrelated.resource.json", {"format": "boba.resource.v1", "id": "catalog.unrelated_entry", "type": "test.catalog", "fields": {"catalog.recipe": {"$asset": "recipe.unrelated"}}})
        write_content(project, "catalog_a.resource.json", {"format": "boba.resource.v1", "id": "catalog.a", "type": "test.catalog", "fields": {"catalog.recipe": {"$asset": "recipe.plank"}}})
        write_content(project, "catalog_b.resource.json", {"format": "boba.resource.v1", "id": "catalog.b", "type": "test.catalog", "fields": {"catalog.recipe": {"$asset": "recipe.plank"}}})
        write_content(project, "bundle.resource.json", {"format": "boba.resource.v1", "id": "bundle.diamond", "type": "test.bundle", "fields": {"bundle.left": {"$asset": "catalog.a"}, "bundle.right": {"$asset": "catalog.b"}}})
        def scene_doc(sid, comps):
            return {"format": "boba.scene.v1", "id": sid, "nodes": [{"id": "s1", "name": "S1", "enabled": True, "parent": None, "components": comps}]}
        write_content(project, "scenes/relevant.scene.json", scene_doc("scene.relevant", [{"id": "c_recipe", "type": "test.recipe_holder", "fields": {"holder.recipe": {"$asset": "recipe.plank"}}}]))
        write_content(project, "scenes/unrelated.scene.json", scene_doc("scene.unrelated", [{"id": "c_recipe", "type": "test.recipe_holder", "fields": {"holder.recipe": {"$asset": "recipe.unrelated"}}}]))
        write_content(project, "scenes/indirect.scene.json", scene_doc("scene.indirect", [{"id": "c_catalog", "type": "test.catalog_holder", "fields": {"holder.catalog": {"$asset": "catalog.plank_entry"}}}]))
        write_content(project, "scenes/unrelated_indirect.scene.json", scene_doc("scene.unrelated_indirect", [{"id": "c_catalog", "type": "test.catalog_holder", "fields": {"holder.catalog": {"$asset": "catalog.unrelated_entry"}}}]))
        write_content(project, "scenes/mixed.scene.json", scene_doc("scene.mixed", [
            {"id": "c_rel", "type": "test.recipe_holder", "fields": {"holder.recipe": {"$asset": "recipe.plank"}}},
            {"id": "c_unrel", "type": "test.unrelated_holder", "fields": {"holder.other": {"$asset": "recipe.unrelated"}}},
        ]))
        cfg_path = project / "boba.project.json"
        cfg = json.loads(cfg_path.read_text())
        cfg["playable_scenes"] = ["scene.relevant", "scene.unrelated", "scene.indirect", "scene.unrelated_indirect", "scene.mixed"]
        cfg_path.write_text(json.dumps(cfg, indent=2, sort_keys=True) + "\n")
        rc, impact = request(project, "resource.impact", {"resource": "recipe.plank", "field": "recipe.cost", "value": 4})
        require(rc == 0 and impact["ok"], f"closure impact failed: {impact}")
        imp = impact["result"]
        changed_scene_entries = [c for c in imp["changed_consumers"] if c["kind"] == "scene"]
        changed_scenes = {c["scene"] for c in changed_scene_entries}
        require(changed_scenes == {"scene.relevant", "scene.mixed"}, f"changed scene closure mismatch: {changed_scenes}")
        require(all(c["component"] != "c_unrel" for c in changed_scene_entries), f"unrelated mixed component included: {changed_scene_entries}")
        require(imp["masked_consumers"] == [], f"unexpected masked consumers: {imp['masked_consumers']}")
        structural_scenes = {c["scene"] for c in imp["structural_consumers"] if c["kind"] == "scene"}
        require(structural_scenes == {"scene.indirect"}, f"indirect structural scene mismatch: {imp['structural_consumers']}")
        structural_resources = {c["resource"] for c in imp["structural_consumers"] if c["kind"] == "resource"}
        require({"catalog.plank_entry", "catalog.a", "catalog.b", "bundle.diamond"}.issubset(structural_resources), f"resource closure mismatch: {structural_resources}")
        require("recipe.unrelated" not in structural_resources and "catalog.unrelated_entry" not in structural_resources, f"unrelated resource included: {structural_resources}")
        require(imp.get("roots_covered", {}).get("scene_roots") == 5 and imp.get("roots_covered", {}).get("resources") == 7, f"roots_covered mismatch: {imp.get('roots_covered')}")
        rc, refs = request(project, "resource.references", {"resource": "recipe.plank"})
        require(rc == 0 and refs["ok"], f"closure refs failed: {refs}")
        dep_res = set(refs["result"]["dependent_resources"])
        require({"catalog.plank_entry", "catalog.a", "catalog.b", "bundle.diamond"}.issubset(dep_res), f"dependent closure mismatch: {dep_res}")
        require("recipe.unrelated" not in dep_res and "catalog.unrelated_entry" not in dep_res, f"unrelated dependent included: {dep_res}")
        rc, refs_top = request(project, "resource.references", {"resource": "bundle.diamond", "direction": "dependencies"})
        require(rc == 0 and refs_top["ok"] and {"catalog.a", "catalog.b", "recipe.plank"}.issubset(set(refs_top["result"]["dependencies"])), f"diamond dependencies mismatch: {refs_top}")
        print("ok   - impact closure separates relevant, masked, structural and unrelated consumers")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def case_finding_scenario_report_staleness():
    ws, project = fresh_project("m42-report-stale-")
    try:
        scenario_path = project / "content/scenarios/m43_report.scenario.json"
        scenario = {
            "format": "boba.scenario.v1", "id": "scenario.report_stale", "scene": "scene.workshop_a",
            "seed": 5, "tick_limit": 10,
            "actions": [{"action": "StartCraft"}, {"action": "AdvanceTick"}, {"action": "AdvanceTick"}],
            "assertions": {"turns": [{"accepted": True}, {"accepted": True}, {"accepted": True}]},
        }
        scenario_path.write_text(json.dumps(scenario, indent=2, sort_keys=True) + "\n")
        original_bytes = scenario_path.read_bytes()
        rc, run = request(project, "scenario.run", {"scenario": "scenario.report_stale"})
        require(rc == 0 and run["ok"], f"report baseline run failed: {run}")
        report_id = run["result"]["id"]
        report_file = project / f".boba/reports/{report_id}.json"
        report_bytes = report_file.read_bytes()
        # Hide runner to prove freshness checks never execute gameplay.
        runner = project / "build/workshop-runner"
        hidden = project / "build/workshop-runner.hidden"
        runner.rename(hidden)
        runner_hidden = True
        try:
            rc, fresh = request(project, "report.get", {"report": report_id})
            require(rc == 0 and fresh["ok"] and fresh["result"]["stale"] is False and fresh["result"]["stale_reasons"] == [], f"fresh report stale: {fresh}")
            require(report_file.read_bytes() == report_bytes, "report.get rewrote original report")
            def set_scenario(mutator):
                obj = json.loads(original_bytes.decode())
                mutator(obj)
                scenario_path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")
            def expect_reason(reason):
                rc2, got = request(project, "report.get", {"report": report_id})
                require(rc2 == 0 and got["ok"] and got["result"]["stale"] is True, f"{reason}: report not stale: {got}")
                require(reason in got["result"]["stale_reasons"], f"{reason} missing from stale reasons: {got['result']['stale_reasons']}")
                require(report_file.read_bytes() == report_bytes, f"{reason}: report bytes changed")
            set_scenario(lambda o: o.__setitem__("seed", 6))
            expect_reason("scenario_seed_changed")
            scenario_path.write_bytes(original_bytes)
            set_scenario(lambda o: o["actions"].append({"action": "AdvanceTick"}))
            expect_reason("scenario_actions_changed")
            scenario_path.write_bytes(original_bytes)
            set_scenario(lambda o: o["assertions"]["turns"][0].__setitem__("accepted", False))
            expect_reason("scenario_assertions_changed")
            scenario_path.write_bytes(original_bytes)
            set_scenario(lambda o: o.__setitem__("scene", "scene.workshop_b"))
            expect_reason("scenario_target_changed")
            scenario_path.write_bytes(original_bytes)
            set_scenario(lambda o: o.__setitem__("tick_limit", 11))
            expect_reason("scenario_tick_limit_changed")
            scenario_path.write_bytes(original_bytes)
            # Unchanged control returns fresh again.
            rc, fresh2 = request(project, "report.get", {"report": report_id})
            require(rc == 0 and fresh2["ok"] and fresh2["result"]["stale"] is False, f"restored control not fresh: {fresh2}")
            # Missing and invalid scenarios.
            scenario_path.unlink()
            expect_reason("scenario_missing")
            scenario_path.write_text("{not valid json")
            expect_reason("scenario_invalid")
            scenario_path.write_bytes(original_bytes)
            hidden.rename(runner)
            runner_hidden = False
            # Committed report goes stale when scene or resource content changes.
            draft = draft_begin(project, "r1")
            rc, setr = rset(project, draft, "r1", 0, "recipe.plank", "recipe.wood_cost", 4)
            require(rc == 0 and setr["ok"], "stale resource edit failed")
            # Draft report baseline.
            rc, draft_run = request(project, "scenario.run", {"scenario": "scenario.report_stale"}, transaction=draft)
            require(rc == 0 and draft_run["ok"], f"draft scenario run failed: {draft_run}")
            draft_report_id = draft_run["result"]["id"]
            rc, draft_fresh = request(project, "report.get", {"report": draft_report_id})
            require(rc == 0 and draft_fresh["ok"] and draft_fresh["result"]["stale"] is False, f"fresh draft report stale: {draft_fresh}")
            rc, set2 = rset(project, draft, "r1", 1, "recipe.plank", "recipe.wood_cost", 5)
            require(rc == 0 and set2["ok"], "second draft edit failed")
            rc, draft_stale = request(project, "report.get", {"report": draft_report_id})
            require(rc == 0 and draft_stale["ok"] and draft_stale["result"]["stale"] is True and "draft_version_changed" in draft_stale["result"]["stale_reasons"], f"draft version staleness mismatch: {draft_stale}")
            # Commit makes committed report resource-stale and draft report missing-draft stale.
            rc, commit = request(project, "draft.commit", transaction=draft, expected_revision="r1", expected_draft_version=2)
            require(rc == 0 and commit["ok"] and commit["revision"] == "r2", f"staleness commit failed: {commit}")
            rc, committed_stale = request(project, "report.get", {"report": report_id})
            require(rc == 0 and committed_stale["ok"] and committed_stale["result"]["stale"] is True and "resource_changed" in committed_stale["result"]["stale_reasons"], f"committed resource staleness mismatch: {committed_stale}")
            rc, draft_missing = request(project, "report.get", {"report": draft_report_id})
            require(rc == 0 and draft_missing["ok"] and draft_missing["result"]["stale"] is True and "draft_missing" in draft_missing["result"]["stale_reasons"], f"draft missing staleness mismatch: {draft_missing}")
            rc, listing = request(project, "report.list")
            require(rc == 0 and listing["ok"] and all(isinstance(item.get("stale_reasons"), list) for item in listing["result"]["reports"]), f"report.list reasons missing: {listing}")
        finally:
            if runner_hidden:
                hidden.rename(runner)
        print("ok   - scenario report staleness resolves current scenario and explains reasons without gameplay")
    finally:
        shutil.rmtree(ws, ignore_errors=True)


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    case_discovery_graph_preview_and_runner_disabled()
    case_resource_validation_and_moves()
    case_authoring_constraints_and_idempotency()
    case_conflicts_external_edits_and_crash_recovery()
    case_runner_failures_and_stale_snapshots()
    case_reference_preservation_through_detach()
    case_finding_occurrence_paths_and_closure()
    case_finding_scenario_report_staleness()
    print("m42 resource cases OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
