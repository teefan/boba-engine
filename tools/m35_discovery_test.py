#!/usr/bin/env python3
"""Automatic schema discovery tests for M3.5 (legacy-mtc-parse fixture mode)."""

import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
BOBA = ROOT / "build" / "boba"
MTC_BIN = pathlib.Path(os.environ.get("MTC_BIN", os.path.expanduser("~/.local/opt/mtc/0.39.1/bin/mtc")))


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def clean_copy(prefix, source):
    (ROOT / "tmp").mkdir(exist_ok=True)
    target = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(source, target, dirs_exist_ok=True, ignore=shutil.ignore_patterns(".boba", "*.tmp.*"))
    return target


def cli_request(project, request):
    proc = subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(request),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
    )
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(f"CLI returned non-JSON: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}") from exc
    return proc.returncode, data


def req(project, rid, op, args=None, **extra):
    payload = {"protocol": "boba.v1", "id": rid, "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    return cli_request(project, payload)


def cli_generate(project):
    return subprocess.run(
        [str(BOBA), "generate", "--project", str(project)],
        text=True,
        capture_output=True,
        cwd=str(ROOT),
    )


def build_runner(project, runner_rel="build/lantern-runner"):
    proc = subprocess.run(
        [str(MTC_BIN), "build", str(project), "-I", str(ROOT / "packages/runtime/src"),
         "--no-cache", "-o", str(project / runner_rel)],
        text=True,
        capture_output=True,
        cwd=str(ROOT),
    )
    require(proc.returncode == 0, f"runner build failed: {proc.stdout}\n{proc.stderr}")


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def first_diag_code(data):
    diags = data.get("diagnostics") or []
    if diags:
        return diags[0].get("code")
    return None


def test_rename_and_stable_id(tmp):
    lantern = clean_copy("m35-rename-", ROOT / "examples/lantern")
    tmp.append(lantern)
    rc, begin = req(lantern, "b", "draft.begin", expected_revision="r1")
    require(rc == 0 and begin["ok"], "draft.begin failed")
    draft = begin["result"]["transaction"]
    rc, set_resp = req(lantern, "s", "property.set", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals",
        "field": "hp.current", "value": 75,
    }, transaction=draft, expected_revision="r1", expected_draft_version=0)
    require(rc == 0 and set_resp["ok"], "draft edit failed")
    rc, commit = req(lantern, "c", "draft.commit", transaction=draft,
                     expected_revision="r1", expected_draft_version=1)
    require(rc == 0 and commit["ok"] and commit["revision"] == "r2", "draft commit failed")

    schema_path = lantern / "src/lantern/schema.mt"
    rules_path = lantern / "src/lantern/rules.mt"
    desc_path = lantern / "schemas/lantern.descriptor.json"
    schema_text = schema_path.read_text()
    require("    current: int\n" in schema_text, "Health.current declaration missing")
    schema_path.write_text(schema_text.replace("    current: int\n", "    hp: int\n", 1))
    rules_text = rules_path.read_text()
    require("_health.current" in rules_text, "rules reference missing")
    rules_path.write_text(rules_text.replace("_health.current", "_health.hp"))
    descriptor_before = desc_path.read_bytes()
    descriptor_hash_before = sha(desc_path)

    gen = cli_generate(lantern)
    require(gen.returncode == 0, f"generation after rename failed: {gen.stdout}\n{gen.stderr}")
    desc = json.loads(desc_path.read_text())
    fields = {}
    for comp in desc["components"]:
        if comp["id"] == "demo.health":
            fields = {f["id"]: f for f in comp["fields"]}
    require(fields["hp.current"]["name"] == "hp", "generated descriptor did not bind renamed field")
    require(desc_path.read_bytes() != descriptor_before, "generated descriptor should have changed")
    require(descriptor_hash_before != sha(desc_path), "descriptor hash did not change after rename")

    build_runner(lantern)
    rc, described = req(lantern, "d", "schema.describe", {"type": "demo.health"})
    require(rc == 0 and described["ok"], "schema.describe failed after rename")
    described_fields = {f["id"]: f for f in described["result"]["fields"]}
    require(described_fields["hp.current"]["name"] == "hp", "schema.describe binding name mismatch")
    rc, value = req(lantern, "p", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and value["result"]["value"] == 75, "original authored value lost after rename")
    rc, scenario = req(lantern, "sc", "scenario.run", {"scenario": "scenario.edited"})
    require(rc == 0 and scenario["ok"] and scenario["result"]["passed"], "gameplay failed after rename")
    require(scenario["result"]["outcome"] == "victory", "gameplay outcome mismatch after rename")

    # Negative: stable ID change without migration must fail explicitly and leave descriptor untouched.
    desc_hash_before_negative = sha(desc_path)
    renamed_schema = schema_path.read_text()
    require('id = "hp.current"' in renamed_schema, "hp.current attribute missing")
    schema_path.write_text(renamed_schema.replace('id = "hp.current"', 'id = "hp.cur"', 1))
    gen_bad = cli_generate(lantern)
    require(gen_bad.returncode != 0, "stable ID change without migration was accepted")
    require("BOBA_STABLE_ID_CHANGED" in (gen_bad.stderr + gen_bad.stdout), "stable ID diagnostic missing")
    require(sha(desc_path) == desc_hash_before_negative, "descriptor changed after rejected generation")
    rc, summary_bad = req(lantern, "sum", "project.summary")
    require(rc != 0 and not summary_bad["ok"], "stable ID change was not rejected on project load")
    require(first_diag_code(summary_bad) == "BOBA_STABLE_ID_CHANGED", "project load stable ID diagnostic mismatch")


def test_metadata_staleness_and_documentation(tmp):
    lantern = clean_copy("m35-meta-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    require('description = "Current hit points."' in text, "description attribute missing")
    schema_path.write_text(text.replace('description = "Current hit points."', 'description = "Updated current hit points."', 1))
    rc, stale = req(lantern, "stale", "project.summary")
    require(rc != 0 and not stale["ok"], "stale descriptor was accepted")
    require(first_diag_code(stale) == "BOBA_STALE_DESCRIPTOR", "stale descriptor code mismatch")
    manifest_before = json.loads((lantern / "generated/adapter_manifest.json").read_text())
    gen = cli_generate(lantern)
    require(gen.returncode == 0, f"documentation regeneration failed: {gen.stderr}")
    manifest_after = json.loads((lantern / "generated/adapter_manifest.json").read_text())
    require(manifest_after["descriptor_sha256"] != manifest_before["descriptor_sha256"], "descriptor hash did not update")
    require(manifest_after["runner_fingerprint"] != manifest_before["runner_fingerprint"], "runner fingerprint did not update")
    rc, desc = req(lantern, "desc", "schema.describe", {"type": "demo.health", "field": "hp.current"})
    require(rc == 0 and desc["result"]["field"]["description"] == "Updated current hit points.", "documentation change not discovered")
    rc, scenario = req(lantern, "sc", "scenario.run", {"scenario": "scenario.edited"})
    require(rc != 0 and not scenario["ok"], "stale runner was accepted after metadata-only change")
    require(first_diag_code(scenario) in ("BOBA_RUNNER_MISMATCH", "BOBA_RUNNER_FAILED"), "stale runner diagnostic mismatch")


def test_field_add_remove_constraint_reorder_and_module(tmp):
    # Add annotated field.
    lantern = clean_copy("m35-add-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    addition = '''    ## Armor points.
    @[boba_field(id = "hp.armor", label = "Armor", description = "Damage reduction.", units = "hp")]
    @[boba_range(min = 0, max = 50)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 5)]
    armor: int
'''
    marker = "    ## Maximum hit points.\n"
    require(marker in text, "maximum field marker missing")
    schema_path.write_text(text.replace(marker, addition + marker, 1))
    gen = cli_generate(lantern)
    require(gen.returncode == 0, f"add-field generation failed: {gen.stderr}")
    rc, desc = req(lantern, "d", "schema.describe", {"type": "demo.health"})
    require(rc == 0 and any(f["id"] == "hp.armor" for f in desc["result"]["fields"]), "added field not discovered")
    rc, value = req(lantern, "v", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.armor",
    })
    require(rc == 0 and value["result"]["value"] == 5, "added field default not applied")

    # Remove field.
    lantern = clean_copy("m35-remove-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    start = text.index("    ## Maximum hit points.\n")
    end = text.index("    maximum: int\n", start) + len("    maximum: int\n")
    schema_path.write_text(text[:start] + text[end:])
    gen = cli_generate(lantern)
    require(gen.returncode == 0, f"remove-field generation failed: {gen.stderr}")
    rc, bad_scene = req(lantern, "s", "project.summary")
    require(rc != 0 and not bad_scene["ok"], "removed field still accepted in scene")
    require(first_diag_code(bad_scene) == "BOBA_UNKNOWN_FIELD", "removed field diagnostic mismatch")
    scene_path = lantern / "content/scenes/lantern.scene.json"
    scene_doc = json.loads(scene_path.read_text())
    for node in scene_doc["nodes"]:
        for comp in node["components"]:
            if comp["type"] == "demo.health":
                comp["fields"].pop("hp.maximum", None)
    scene_path.write_text(json.dumps(scene_doc, indent=2, sort_keys=True) + "\n")
    rc, good_scene = req(lantern, "s2", "project.summary")
    require(rc == 0 and good_scene["ok"], "scene without removed field did not load")
    rc, desc = req(lantern, "d", "schema.describe", {"type": "demo.health"})
    require(rc == 0 and all(f["id"] != "hp.maximum" for f in desc["result"]["fields"]), "removed field still discovered")

    # Change numeric constraint.
    lantern = clean_copy("m35-range-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    old_range = "@[boba_range(min = 0, max = 100)]"
    require(old_range in text, "range attribute missing")
    changed = text.replace(old_range, "@[boba_range(min = 0, max = 40)]", 1)
    changed = changed.replace("@[boba_default_int(value = 50)]", "@[boba_default_int(value = 40)]", 1)
    schema_path.write_text(changed)
    gen = cli_generate(lantern)
    require(gen.returncode == 0, f"constraint change generation failed: {gen.stderr}")
    rc, desc = req(lantern, "d", "schema.describe", {"type": "demo.health", "field": "hp.current"})
    require(rc == 0 and desc["result"]["field"]["max"] == 40, "changed constraint not discovered")
    rc, rejected = req(lantern, "s", "project.summary")
    require(rc != 0 and not rejected["ok"], "out-of-range scene accepted after constraint change")
    require(first_diag_code(rejected) == "BOBA_RANGE", "constraint diagnostic mismatch")

    # Reorder fields.
    lantern = clean_copy("m35-order-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    current_start = text.index("    ## Current hit points.\n")
    maximum_start = text.index("    ## Maximum hit points.\n")
    maximum_end = text.index("    maximum: int\n", maximum_start) + len("    maximum: int\n")
    current_end = maximum_start
    reordered = text[:current_start] + text[maximum_start:maximum_end] + text[current_start:current_end] + text[maximum_end:]
    schema_path.write_text(reordered)
    gen = cli_generate(lantern)
    require(gen.returncode == 0, f"reorder generation failed: {gen.stderr}")
    rc, desc = req(lantern, "d", "schema.describe", {"type": "demo.health"})
    require(rc == 0 and [f["id"] for f in desc["result"]["fields"]] == ["hp.maximum", "hp.current"], "field reorder not discovered")
    rc, value = req(lantern, "v", "property.inspect", {
        "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
    })
    require(rc == 0 and value["result"]["value"] == 50, "reorder lost authored value")

    # Component in another module.
    lantern = clean_copy("m35-module-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    text = text.replace("## Lantern example component declarations and authoring attributes.\n",
                        "## Lantern example component declarations and authoring attributes.\n\nimport lantern.extra_schema as extra\n", 1)
    schema_path.write_text(text)
    extra_path = lantern / "src/lantern/extra_schema.mt"
    extra_path.write_text('''## Extra module component declarations.

@[boba_component(id = "demo.extra", description = "Component from another module.", label = "Extra", version = 1, custom_validation = false)]
public struct Extra:
    @[boba_field(id = "extra.value", label = "Value", description = "Extra value.")]
    @[boba_range(min = 0, max = 10)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 3)]
    value: int
''')
    gen = cli_generate(lantern)
    require(gen.returncode == 0, f"other-module generation failed: {gen.stderr}")
    rc, desc = req(lantern, "d", "schema.describe", {"type": "demo.extra"})
    require(rc == 0 and desc["ok"] and desc["result"]["id"] == "demo.extra", "other-module component not discovered")


def test_invalid_declarations(tmp):
    # Duplicate stable field IDs.
    lantern = clean_copy("m35-dup-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    schema_path.write_text(text.replace('id = "hp.maximum"', 'id = "hp.current"', 1))
    gen = cli_generate(lantern)
    require(gen.returncode != 0 and "BOBA_SCHEMA_DUPLICATE" in (gen.stderr + gen.stdout), "duplicate stable id was not rejected")

    # Incompatible field type.
    lantern = clean_copy("m35-type-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    schema_path.write_text(text.replace("    current: int\n", "    current: bool\n", 1))
    gen = cli_generate(lantern)
    require(gen.returncode != 0 and "BOBA_SCHEMA_FIELD" in (gen.stderr + gen.stdout), "incompatible field type was not rejected")

    # Invalid attribute arguments.
    lantern = clean_copy("m35-attr-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    schema_path.write_text(text.replace("@[boba_range(min = 0, max = 100)]", "@[boba_range(min = 100, max = 0)]", 1))
    gen = cli_generate(lantern)
    require(gen.returncode != 0 and "BOBA_ATTRIBUTE_ARGUMENT" in (gen.stderr + gen.stdout), "invalid attribute arguments were not rejected")

    lantern = clean_copy("m35-attr-type-", ROOT / "examples/lantern")
    tmp.append(lantern)
    schema_path = lantern / "src/lantern/schema.mt"
    text = schema_path.read_text()
    schema_path.write_text(text.replace("@[boba_range(min = 0, max = 100)]", '@[boba_range(min = "zero", max = 100)]', 1))
    gen = cli_generate(lantern)
    require(gen.returncode != 0 and "BOBA_ATTRIBUTE_ARGUMENT" in (gen.stderr + gen.stdout), "invalid attribute argument type was not rejected")


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    tmp = []
    try:
        test_rename_and_stable_id(tmp)
        print("ok   - rename demo with stable ID and negative migration test")
        test_metadata_staleness_and_documentation(tmp)
        print("ok   - metadata-only change invalidates descriptor, adapter, and runner")
        test_field_add_remove_constraint_reorder_and_module(tmp)
        print("ok   - add/remove/constraint/reorder/other-module discovery")
        test_invalid_declarations(tmp)
        print("ok   - duplicate IDs, incompatible types, and invalid attributes rejected")
        print("discovery tests OK")
        return 0
    finally:
        for path in tmp:
            shutil.rmtree(path, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
