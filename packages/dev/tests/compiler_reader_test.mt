import std.string as string

import boba.runtime.json as json
import boba.runtime.schema as schema
import boba.dev.compiler_reader as compiler_reader

@[test]
function test_inspect_wire_v1_accepted() -> void:
    var parsed = compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v1\",\"components\":[]}") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: parsed.release()
    expect_eq(parsed.get_string("schema"), Option[str].some(value = "mtc.inspect.v1"))

@[test]
function test_inspect_wire_major_version_rejected() -> void:
    match compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v2\",\"components\":[]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
            expect(false, "unsupported major version accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA_UNSUPPORTED")
            failure.error.release()

@[test]
function test_inspect_wire_missing_schema_rejected() -> void:
    match compiler_reader.parse_inspect_wire("{\"components\":[]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
            expect(false, "missing schema accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA")
            failure.error.release()

@[test]
function test_legacy_ast_parse_and_descriptor() -> void:
    var source = string.String.create()
    source.append("public attribute[struct] boba_component(id: str, description: str)\n")
    source.append("public attribute[field] boba_field(id: str, label: str, description: str, units: str)\n")
    source.append("public attribute[field] boba_range(min: int, max: int)\n")
    source.append("public attribute[field] boba_default_int(value: int)\n")
    source.append("public attribute[function] boba_action(id: str, label: str, description: str)\n")
    source.append("@[boba_component(id = \"demo.health\", description = \"Hit points.\")]\n")
    source.append("public struct Health:\n")
    source.append("    @[boba_field(id = \"hp.current\", label = \"Current HP\", description = \"Current hit points.\")]\n")
    source.append("    @[boba_range(min = 0, max = 100)]\n")
    source.append("    @[boba_default_int(value = 50)]\n")
    source.append("    current: int\n")
    source.append("@[boba_action(id = \"strike\", label = \"Strike\", description = \"Strike hard.\")]\n")
    source.append("public function action_strike() -> void:\n")
    source.append("    let _ = 0\n")
    defer: source.release()
    var declarations = compiler_reader.parse_mtc_parse_output(source.as_str(), "src/demo/schema.mt") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: declarations.release()
    var descriptor = compiler_reader.descriptor_from_declarations(
        ptr_of(declarations), "demo", "legacy-mtc-parse", null, "src/demo/schema.mt",
    ) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: descriptor.release()
    var registry = schema.parse_descriptor(ptr_of(descriptor)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: registry.release()
    let field = registry.find_field("demo.health", "hp.current") else:
        expect(false, "hp.current missing")
        return
    expect_eq(unsafe: read(field).name.as_str(), "current")
    expect_eq(unsafe: read(field).min_int, 0)
    expect_eq(unsafe: read(field).max_int, 100)
    expect_eq(unsafe: read(field).default_value.int_value, 50)
    expect_eq(registry.actions.len(), 1)
    let action = registry.actions.get(0) else:
        expect(false, "action missing")
        return
    expect_eq(unsafe: read(action).id.as_str(), "strike")

@[test]
function test_legacy_stable_id_change_rejected() -> void:
    var base = json.make_object()
    defer: base.release()
    base.set_string("format", "boba.descriptor.v1")
    var base_components = json.make_array()
    var base_component = json.make_object()
    base_component.set_string("id", "demo.health")
    base_component.set_string("name", "Health")
    var base_fields = json.make_array()
    var base_field = json.make_object()
    base_field.set_string("id", "hp.current")
    base_field.set_string("name", "current")
    base_field.set_string("kind", "integer")
    base_field.set("default", json.make_int(50))
    base_fields.push(base_field)
    base_component.set("fields", base_fields)
    base_components.push(base_component)
    base.set("components", base_components)
    var source = string.String.create()
    source.append("@[boba_component(id = \"demo.health\")]\n")
    source.append("public struct Health:\n")
    source.append("    @[boba_field(id = \"hp.cur\", label = \"Current HP\", description = \"Current hit points.\")]\n")
    source.append("    @[boba_default_int(value = 50)]\n")
    source.append("    current: int\n")
    defer: source.release()
    var declarations = compiler_reader.parse_mtc_parse_output(source.as_str(), "src/demo/schema.mt") else as failure:
        failure.release()
        expect(false, "ast parse failed")
        return
    defer: declarations.release()
    match compiler_reader.descriptor_from_declarations(
        ptr_of(declarations), "demo", "legacy-mtc-parse", ptr_of(base), "src/demo/schema.mt",
    ):
        Result.success as payload:
            var descriptor = payload.value
            descriptor.release()
            expect(false, "stable ID change accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_STABLE_ID_CHANGED")
            failure.error.release()
