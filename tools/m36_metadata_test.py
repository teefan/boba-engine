#!/usr/bin/env python3
"""M3.6 metadata generation history-independence regression tests."""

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
    env.setdefault(
        "MTC_BIN",
        os.path.expanduser("~/.local/opt/mtc/0.39.1/bin/mtc"),
    )
    return env


ENV = toolchain_env()


def clean_copy(prefix, example="workshop"):
    (ROOT / "tmp").mkdir(exist_ok=True)
    target = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(
        ROOT / "examples" / example,
        target,
        dirs_exist_ok=True,
        ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
    )
    return target


def generate(project):
    proc = subprocess.run(
        [str(BOBA), "generate", "--project", str(project)],
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=ENV,
    )
    return proc


def descriptor(project, example="workshop"):
    return json.loads((project / "schemas" / f"{example}.descriptor.json").read_text())


def field_by_id(desc, field_id):
    for comp in desc["components"]:
        for field in comp["fields"]:
            if field["id"] == field_id:
                return field
    raise AssertionError(f"missing field {field_id}")


def component_by_id(desc, comp_id):
    for comp in desc["components"]:
        if comp["id"] == comp_id:
            return comp
    raise AssertionError(f"missing component {comp_id}")


def canonical_artifacts(project, example="workshop"):
    return {
        "descriptor": (project / "schemas" / f"{example}.descriptor.json").read_bytes(),
        "adapter": (project / "src" / example / "generated_adapter.mt").read_bytes(),
        "manifest": (project / "generated" / "adapter_manifest.json").read_bytes(),
    }


def compare_incremental_and_clean(project, example, label, stage2_check):
    (ROOT / "tmp").mkdir(exist_ok=True)
    clean = pathlib.Path(
        tempfile.mkdtemp(prefix=f"m36-meta-clean-{label}-", dir=ROOT / "tmp")
    )
    shutil.copytree(
        project,
        clean,
        dirs_exist_ok=True,
        ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
    )
    try:
        for rel in (
            f"schemas/{example}.descriptor.json",
            f"src/{example}/generated_adapter.mt",
            "generated/adapter_manifest.json",
        ):
            path = clean / rel
            if path.exists():
                path.unlink()
        gen_clean = generate(clean)
        require(
            gen_clean.returncode == 0,
            f"{label}: clean generation failed: {gen_clean.stdout}\n{gen_clean.stderr}",
        )
        inc = canonical_artifacts(project, example)
        cln = canonical_artifacts(clean, example)
        for key in ("descriptor", "adapter", "manifest"):
            require(
                inc[key] == cln[key],
                f"{label}: incremental and clean {key} differ",
            )
        desc = descriptor(project, example)
        stage2_check(desc)
    finally:
        shutil.rmtree(clean, ignore_errors=True)


def run_attribute_removal_case(
    label, add_attr, remove_attr, stage1_check, stage2_check
):
    project = clean_copy(f"m36-meta-{label}-", "workshop")
    try:
        schema_path = project / "src/workshop/schema.mt"
        base = schema_path.read_text()
        explicit = add_attr(base)
        require(explicit != base, f"{label}: explicit edit did not change source")
        schema_path.write_text(explicit)
        gen1 = generate(project)
        require(
            gen1.returncode == 0,
            f"{label}: explicit generation failed: {gen1.stdout}\n{gen1.stderr}",
        )
        stage1_check(descriptor(project))
        final_text = remove_attr(base)
        schema_path.write_text(final_text)
        gen2 = generate(project)
        require(
            gen2.returncode == 0,
            f"{label}: incremental regeneration failed: {gen2.stdout}\n{gen2.stderr}",
        )
        compare_incremental_and_clean(project, "workshop", label, stage2_check)
    finally:
        shutil.rmtree(project, ignore_errors=True)


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")

    wood_field = '    @[boba_field(id = "inventory.wood", label = "Wood", description = "Available wood units.")]'

    # 1. editable=false added, then removed (documented default is true).
    run_attribute_removal_case(
        "editable",
        lambda text: text.replace(
            "    @[boba_editable(enabled = true)]\n    @[boba_default_int(value = 0)]\n    wood: int",
            "    @[boba_editable(enabled = false)]\n    @[boba_default_int(value = 0)]\n    wood: int",
            1,
        ),
        lambda text: text.replace(
            "    @[boba_editable(enabled = true)]\n    @[boba_default_int(value = 0)]\n    wood: int",
            "    @[boba_default_int(value = 0)]\n    wood: int",
            1,
        ),
        lambda desc: require(
            field_by_id(desc, "inventory.wood")["editable"] is False,
            "editable: explicit editable=false was not generated",
        ),
        lambda desc: require(
            field_by_id(desc, "inventory.wood")["editable"] is True,
            "editable: removed attribute did not return to documented default true",
        ),
    )

    # 2. units added, then removed (default has no units key/empty units).
    run_attribute_removal_case(
        "units",
        lambda text: text.replace(
            wood_field,
            '    @[boba_field(id = "inventory.wood", label = "Wood", description = "Available wood units.", units = "kg")]',
            1,
        ),
        lambda text: text,
        lambda desc: require(
            field_by_id(desc, "inventory.wood").get("units") == "kg",
            "units: explicit units were not generated",
        ),
        lambda desc: require(
            "units" not in field_by_id(desc, "inventory.wood"),
            "units: removed attribute leaked previous units",
        ),
    )

    # 3. default value added/changed, then default attribute removed.
    run_attribute_removal_case(
        "default",
        lambda text: text.replace(
            "    @[boba_default_int(value = 0)]\n    wood: int",
            "    @[boba_default_int(value = 7)]\n    wood: int",
            1,
        ),
        lambda text: text.replace(
            "    @[boba_default_int(value = 0)]\n    wood: int",
            "    wood: int",
            1,
        ),
        lambda desc: require(
            field_by_id(desc, "inventory.wood").get("default") == 7,
            "default: explicit default was not generated",
        ),
        lambda desc: require(
            "default" not in field_by_id(desc, "inventory.wood"),
            "default: removed attribute leaked previous default",
        ),
    )

    # 4. description changed, then removed (default empty description).
    run_attribute_removal_case(
        "description",
        lambda text: text.replace(
            wood_field,
            '    @[boba_field(id = "inventory.wood", label = "Wood", description = "Explicit wood description.")]',
            1,
        ),
        lambda text: text.replace(
            wood_field,
            '    @[boba_field(id = "inventory.wood", label = "Wood")]',
            1,
        ),
        lambda desc: require(
            field_by_id(desc, "inventory.wood")["description"]
            == "Explicit wood description.",
            "description: explicit description was not generated",
        ),
        lambda desc: require(
            field_by_id(desc, "inventory.wood")["description"] == "",
            "description: removed attribute leaked previous description",
        ),
    )

    # 5. constraints changed, then attribute removed.
    run_attribute_removal_case(
        "constraints",
        lambda text: text.replace(
            "    @[boba_range(min = 0, max = 99)]\n    @[boba_editable(enabled = true)]\n    @[boba_default_int(value = 0)]\n    wood: int",
            "    @[boba_range(min = 1, max = 50)]\n    @[boba_editable(enabled = true)]\n    @[boba_default_int(value = 1)]\n    wood: int",
            1,
        ),
        lambda text: text.replace(
            "    @[boba_range(min = 0, max = 99)]\n    @[boba_editable(enabled = true)]\n    @[boba_default_int(value = 0)]\n    wood: int",
            "    @[boba_editable(enabled = true)]\n    @[boba_default_int(value = 0)]\n    wood: int",
            1,
        ),
        lambda desc: require(
            field_by_id(desc, "inventory.wood").get("min") == 1
            and field_by_id(desc, "inventory.wood").get("max") == 50,
            "constraints: explicit range was not generated",
        ),
        lambda desc: require(
            "min" not in field_by_id(desc, "inventory.wood")
            and "max" not in field_by_id(desc, "inventory.wood"),
            "constraints: removed attribute leaked previous range",
        ),
    )

    # 6. persistence flags added explicitly, then removed.
    def add_persistence(text):
        return text.replace(
            "    @[boba_default_int(value = 0)]\n    wood: int",
            "    @[boba_default_int(value = 0)]\n"
            "    @[boba_persistent(enabled = false)]\n"
            "    @[boba_transient(enabled = true)]\n"
            "    @[boba_sensitive(enabled = true)]\n"
            "    wood: int",
            1,
        )

    def remove_persistence(text):
        return (
            text.replace("    @[boba_persistent(enabled = false)]\n", "", 1)
            .replace("    @[boba_transient(enabled = true)]\n", "", 1)
            .replace("    @[boba_sensitive(enabled = true)]\n", "", 1)
        )

    def check_persistence_explicit(desc):
        field = field_by_id(desc, "inventory.wood")
        require(
            field["persistent"] is False
            and field["transient"] is True
            and field["sensitive"] is True,
            "persistence: explicit flags were not generated",
        )

    def check_persistence_defaults(desc):
        field = field_by_id(desc, "inventory.wood")
        require(
            field["persistent"] is True
            and field["transient"] is False
            and field["sensitive"] is False,
            "persistence: removed attributes leaked previous flags",
        )

    run_attribute_removal_case(
        "persistence",
        add_persistence,
        remove_persistence,
        check_persistence_explicit,
        check_persistence_defaults,
    )

    # 7. component optional metadata removed.
    run_attribute_removal_case(
        "component",
        lambda text: text.replace(
            '@[boba_component(id = "workshop.inventory", description = "Material and output quantities.", label = "Inventory", version = 1, custom_validation = true)]',
            '@[boba_component(id = "workshop.inventory", description = "Explicit component description.", label = "InventoryX", version = 2, custom_validation = false)]',
            1,
        ),
        lambda text: text.replace(
            '@[boba_component(id = "workshop.inventory", description = "Material and output quantities.", label = "Inventory", version = 1, custom_validation = true)]',
            '@[boba_component(id = "workshop.inventory")]',
            1,
        ),
        lambda desc: require(
            component_by_id(desc, "workshop.inventory")["description"]
            == "Explicit component description."
            and component_by_id(desc, "workshop.inventory")["label"] == "InventoryX"
            and component_by_id(desc, "workshop.inventory")["version"] == 2
            and component_by_id(desc, "workshop.inventory")["custom_validation"]
            is False,
            "component: explicit metadata was not generated",
        ),
        lambda desc: require(
            component_by_id(desc, "workshop.inventory")["description"] == ""
            and component_by_id(desc, "workshop.inventory")["label"] == "Inventory"
            and component_by_id(desc, "workshop.inventory")["version"] == 1
            and component_by_id(desc, "workshop.inventory")["custom_validation"]
            is False,
            "component: removed metadata leaked previous values",
        ),
    )

    # 8. Action optional metadata removed.
    run_attribute_removal_case(
        "action",
        lambda text: text.replace(
            '@[boba_action(id = "AddMaterial", label = "Add Material", description = "Add one wood unit to the station inventory.")]',
            '@[boba_action(id = "AddMaterial", label = "Explicit Action", description = "Explicit action description.")]',
            1,
        ),
        lambda text: text.replace(
            '@[boba_action(id = "AddMaterial", label = "Add Material", description = "Add one wood unit to the station inventory.")]',
            '@[boba_action(id = "AddMaterial")]',
            1,
        ),
        lambda desc: require(
            next(a for a in desc["actions"] if a["id"] == "AddMaterial")["description"]
            == "Explicit action description.",
            "action: explicit metadata was not generated",
        ),
        lambda desc: require(
            next(a for a in desc["actions"] if a["id"] == "AddMaterial")["description"]
            == ""
            and next(a for a in desc["actions"] if a["id"] == "AddMaterial")["label"]
            == "AddMaterial",
            "action: removed metadata leaked previous values",
        ),
    )

    # 9. Poisoned previous descriptor compiler/generator/requires/source spans
    # must not determine regenerated metadata.
    project = clean_copy("m36-meta-poison-", "workshop")
    try:
        gen0 = generate(project)
        require(gen0.returncode == 0, "poison baseline generation failed")
        desc_path = project / "schemas/workshop.descriptor.json"
        poisoned = json.loads(desc_path.read_text())
        poisoned["compiler"] = {
            "version": "9.9.9",
            "commit": "deadbeef",
            "target": "wasm",
            "inspection": "legacy-mtc-parse",
        }
        poisoned["generator"] = {"version": "99"}
        inv = component_by_id(poisoned, "workshop.inventory")
        inv["requires"] = ["workshop.station"]
        inv["source"] = {
            "path": "stale/path.mt",
            "line": 42,
            "column": 9,
            "end_line": 43,
            "end_column": 1,
            "doc": "stale documentation that must not survive regeneration",
        }
        wood = field_by_id(poisoned, "inventory.wood")
        wood["label"] = "Poison Label"
        wood["units"] = "poison"
        wood["editable"] = False
        wood["persistent"] = False
        wood["transient"] = True
        wood["sensitive"] = True
        wood["default"] = 123
        desc_path.write_text(json.dumps(poisoned, indent=2, sort_keys=True) + "\n")
        gen1 = generate(project)
        require(
            gen1.returncode == 0,
            f"poison regeneration failed: {gen1.stdout}\n{gen1.stderr}",
        )

        def check_poison(desc):
            comp = component_by_id(desc, "workshop.inventory")
            field = field_by_id(desc, "inventory.wood")
            env = ENV
            require(
                desc["compiler"]["version"] == env["MT_LANG_VERSION"]
                and desc["compiler"]["commit"] == env["MT_LANG_COMMIT"]
                and desc["compiler"]["target"] == env["MT_LANG_TARGET"],
                f"poison: compiler metadata leaked from previous descriptor: {desc['compiler']}",
            )
            require(
                desc["generator"]["version"] == "1",
                "poison: generator version leaked from previous descriptor",
            )
            require(
                "requires" not in comp,
                "poison: component requires leaked from previous descriptor",
            )
            require(
                comp["source"]["path"] == "src/workshop/schema.mt"
                and comp["source"]["line"] == 0
                and "doc" not in comp["source"],
                f"poison: component source metadata leaked: {comp['source']}",
            )
            require(
                field["label"] == "Wood"
                and "units" not in field
                and field["editable"] is True
                and field["default"] == 0
                and field["persistent"] is True
                and field["transient"] is False
                and field["sensitive"] is False,
                f"poison: field metadata leaked: {field}",
            )

        compare_incremental_and_clean(project, "workshop", "poison", check_poison)
    finally:
        shutil.rmtree(project, ignore_errors=True)

    # 10. Lantern source documentation/spans in a committed descriptor must
    # not leak into incremental regeneration (clean vs incremental identical).
    lantern = clean_copy("m36-meta-spans-", "lantern")
    try:
        desc_path = lantern / "schemas/lantern.descriptor.json"
        poisoned = json.loads(desc_path.read_text())
        poisoned_comp = component_by_id(poisoned, "demo.health")
        poisoned_comp["source"]["line"] = 42
        poisoned_comp["source"]["doc"] = "Poisoned documentation"
        poisoned_field = field_by_id(poisoned, "hp.current")
        poisoned_field["source"]["line"] = 43
        poisoned_field["source"]["doc"] = "Poisoned field documentation"
        desc_path.write_text(json.dumps(poisoned, indent=2, sort_keys=True) + "\n")
        gen = generate(lantern)
        require(
            gen.returncode == 0,
            f"lantern incremental generation failed: {gen.stdout}\n{gen.stderr}",
        )

        def check_lantern(desc):
            comp = component_by_id(desc, "demo.health")
            field = field_by_id(desc, "hp.current")
            require(
                comp["source"]["line"] == 0 and "doc" not in comp["source"],
                f"lantern: component source docs/spans were inherited: {comp['source']}",
            )
            require(
                field["source"]["line"] == 0 and "doc" not in field["source"],
                f"lantern: field source docs/spans were inherited: {field['source']}",
            )

        compare_incremental_and_clean(lantern, "lantern", "spans", check_lantern)
    finally:
        shutil.rmtree(lantern, ignore_errors=True)

    # Stable-ID migration diagnostics remain explicit.
    project = clean_copy("m36-meta-stable-", "workshop")
    try:
        gen = generate(project)
        require(gen.returncode == 0, "stable-ID baseline generation failed")
        schema_path = project / "src/workshop/schema.mt"
        schema_path.write_text(
            schema_path.read_text().replace(
                'id = "inventory.wood"', 'id = "inventory.timber"', 1
            )
        )
        bad = generate(project)
        require(
            bad.returncode != 0
            and "BOBA_STABLE_ID_CHANGED" in (bad.stdout + bad.stderr),
            "stable-ID change without migration was not rejected",
        )
    finally:
        shutil.rmtree(project, ignore_errors=True)

    print(
        "ok   - explicit metadata attributes removed; incremental equals clean for all cases"
    )
    print("ok   - poisoned previous descriptor compiler/generator/flags/spans ignored")
    print("ok   - stable-ID migration diagnostic preserved")
    print("metadata history-independence tests OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
