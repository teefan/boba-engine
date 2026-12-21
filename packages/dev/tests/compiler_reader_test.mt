import std.string as string

import boba.runtime.json as json
import boba.runtime.schema as schema
import boba.runtime.value as value
import boba.dev.compiler_reader as compiler_reader

@[test]
function test_inspect_wire_v1_accepted() -> void:
    var parsed = compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v1\",\"compiler\":{\"version\":\"0.41.0\",\"commit\":\"abc\",\"target\":\"linux-x86_64\"},\"modules\":[]}") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: parsed.release()
    expect_eq(parsed.get_string("schema"), Option[str].some(value = "mtc.inspect.v1"))

@[test]
function test_inspect_wire_major_version_rejected() -> void:
    match compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v2\",\"modules\":[]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
            expect(false, "unsupported major version accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA_UNSUPPORTED")
            failure.error.release()

@[test]
function test_inspect_wire_missing_schema_rejected() -> void:
    match compiler_reader.parse_inspect_wire("{\"modules\":[]}"):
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


function inspect_v1_fixture() -> string.String:
    var wire = string.String.create()
    wire.append("{\"schema\":\"mtc.inspect.v1\",\"compiler\":{\"version\":\"0.41.0\",\"commit\":\"candidate-sha\",\"target\":\"linux-x86_64\"},")
    wire.append("\"modules\":[")
    wire.append("{\"name\":\"demo.schema\",\"path\":\"src/demo/schema.mt\",\"imports\":[{\"module\":\"std.string\",\"alias\":\"string\",\"external\":true}],\"declarations\":[")
    wire.append("{\"kind\":\"struct\",\"name\":\"Health\",\"qualified_name\":\"demo.schema.Health\",\"visibility\":\"public\",\"generics\":[],\"implements\":[],\"doc\":\"Health component.\",")
    wire.append("\"range\":{\"start\":{\"line\":13,\"column\":15,\"offset\":300},\"end\":{\"line\":22,\"column\":17,\"offset\":520}},")
    wire.append("\"attributes\":[{\"name\":\"boba_component\",\"module\":\"demo.schema\",\"qualified_name\":\"demo.schema.boba_component\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":12,\"column\":3,\"offset\":280},\"end\":{\"line\":12,\"column\":90,\"offset\":367}},\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"demo.health\"},{\"name\":\"description\",\"type\":\"str\",\"value\":\"Hit points.\"},{\"name\":\"label\",\"type\":\"str\",\"value\":\"Health\"},{\"name\":\"version\",\"type\":\"int\",\"value\":1},{\"name\":\"custom_validation\",\"type\":\"bool\",\"value\":true}]}],")
    wire.append("\"fields\":[{\"name\":\"current\",\"qualified_name\":\"demo.schema.Health.current\",\"visibility\":\"public\",\"type\":{\"kind\":\"primitive\",\"name\":\"int\",\"nullable\":false,\"lifetime\":null},\"doc\":\"Current hit points.\",")
    wire.append("\"range\":{\"start\":{\"line\":16,\"column\":5,\"offset\":380},\"end\":{\"line\":16,\"column\":17,\"offset\":392}},\"attributes\":[")
    wire.append("{\"name\":\"boba_field\",\"module\":\"demo.schema\",\"qualified_name\":\"demo.schema.boba_field\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":15,\"column\":7,\"offset\":340},\"end\":{\"line\":15,\"column\":100,\"offset\":433}},\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"hp.current\"},{\"name\":\"label\",\"type\":\"str\",\"value\":\"Current HP\"},{\"name\":\"description\",\"type\":\"str\",\"value\":\"Current hit points.\"},{\"name\":\"units\",\"type\":\"str\",\"value\":\"hp\"}]},")
    wire.append("{\"name\":\"boba_range\",\"module\":\"demo.schema\",\"qualified_name\":\"demo.schema.boba_range\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":16,\"column\":7,\"offset\":382},\"end\":{\"line\":16,\"column\":40,\"offset\":415}},\"arguments\":[{\"name\":\"min\",\"type\":\"int\",\"value\":0},{\"name\":\"max\",\"type\":\"int\",\"value\":100}]},")
    wire.append("{\"name\":\"boba_editable\",\"module\":\"demo.schema\",\"qualified_name\":\"demo.schema.boba_editable\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":17,\"column\":7,\"offset\":417},\"end\":{\"line\":17,\"column\":40,\"offset\":450}},\"arguments\":[{\"name\":\"enabled\",\"type\":\"bool\",\"value\":true}]},")
    wire.append("{\"name\":\"boba_default_int\",\"module\":\"demo.schema\",\"qualified_name\":\"demo.schema.boba_default_int\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":18,\"column\":7,\"offset\":452},\"end\":{\"line\":18,\"column\":45,\"offset\":490}},\"arguments\":[{\"name\":\"value\",\"type\":\"int\",\"value\":50}]}")
    wire.append("]}],\"nested_types\":[],\"events\":[]},")
    wire.append("{\"kind\":\"struct\",\"name\":\"Untagged\",\"qualified_name\":\"demo.schema.Untagged\",\"visibility\":\"public\",\"generics\":[],\"implements\":[],\"doc\":\"\",\"range\":{\"start\":{\"line\":30,\"column\":15,\"offset\":600},\"end\":{\"line\":31,\"column\":10,\"offset\":630}},\"attributes\":[],\"fields\":[],\"nested_types\":[],\"events\":[]},")
    wire.append("{\"kind\":\"function\",\"flavor\":\"milk\",\"name\":\"action_strike\",\"qualified_name\":\"demo.schema.action_strike\",\"visibility\":\"public\",\"is_async\":false,\"is_const\":false,\"variadic\":false,\"has_body\":true,\"generics\":[],\"parameters\":[],\"return_type\":{\"kind\":\"primitive\",\"name\":\"void\",\"nullable\":false,\"lifetime\":null},\"doc\":\"Strike.\",\"range\":{\"start\":{\"line\":35,\"column\":17,\"offset\":700},\"end\":{\"line\":36,\"column\":18,\"offset\":740}},\"attributes\":[{\"name\":\"boba_action\",\"module\":\"demo.schema\",\"qualified_name\":\"demo.schema.boba_action\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":34,\"column\":3,\"offset\":660},\"end\":{\"line\":34,\"column\":90,\"offset\":747}},\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"strike\"},{\"name\":\"label\",\"type\":\"str\",\"value\":\"Strike\"},{\"name\":\"description\",\"type\":\"str\",\"value\":\"Strike hard.\"}]}]}")
    wire.append("]},")
    wire.append("{\"name\":\"demo.resources\",\"path\":\"src/demo/resources.mt\",\"imports\":[{\"module\":\"std.string\",\"alias\":\"string\",\"external\":true}],\"declarations\":[")
    wire.append("{\"kind\":\"struct\",\"name\":\"RecipeDef\",\"qualified_name\":\"demo.resources.RecipeDef\",\"visibility\":\"public\",\"generics\":[],\"implements\":[],\"doc\":\"Recipe resource.\",\"range\":{\"start\":{\"line\":3,\"column\":15,\"offset\":30},\"end\":{\"line\":7,\"column\":14,\"offset\":120}},\"attributes\":[{\"name\":\"boba_resource\",\"module\":\"demo.resources\",\"qualified_name\":\"demo.resources.boba_resource\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":2,\"column\":3,\"offset\":10},\"end\":{\"line\":2,\"column\":70,\"offset\":77}},\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"demo.recipe\"},{\"name\":\"description\",\"type\":\"str\",\"value\":\"Recipe values.\"},{\"name\":\"label\",\"type\":\"str\",\"value\":\"Recipe\"},{\"name\":\"version\",\"type\":\"int\",\"value\":1}]}],\"fields\":[{\"name\":\"cost\",\"qualified_name\":\"demo.resources.RecipeDef.cost\",\"visibility\":\"public\",\"type\":{\"kind\":\"primitive\",\"name\":\"int\",\"nullable\":false,\"lifetime\":null},\"doc\":\"Cost.\",\"range\":{\"start\":{\"line\":6,\"column\":5,\"offset\":100},\"end\":{\"line\":6,\"column\":14,\"offset\":109}},\"attributes\":[{\"name\":\"boba_field\",\"module\":\"demo.resources\",\"qualified_name\":\"demo.resources.boba_field\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":5,\"column\":7,\"offset\":80},\"end\":{\"line\":5,\"column\":50,\"offset\":123}},\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"recipe.cost\"},{\"name\":\"label\",\"type\":\"str\",\"value\":\"Cost\"},{\"name\":\"description\",\"type\":\"str\",\"value\":\"Cost units.\"},{\"name\":\"units\",\"type\":\"str\",\"value\":\"wood\"}]}]}],\"nested_types\":[],\"events\":[]},")
    wire.append("{\"kind\":\"struct\",\"name\":\"Binding\",\"qualified_name\":\"demo.resources.Binding\",\"visibility\":\"public\",\"generics\":[],\"implements\":[],\"doc\":\"Binding.\",\"range\":{\"start\":{\"line\":11,\"column\":15,\"offset\":200},\"end\":{\"line\":15,\"column\":20,\"offset\":300}},\"attributes\":[{\"name\":\"boba_component\",\"module\":\"demo.resources\",\"qualified_name\":\"demo.resources.boba_component\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":10,\"column\":3,\"offset\":180},\"end\":{\"line\":10,\"column\":80,\"offset\":257}},\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"demo.binding\"}]}],\"fields\":[{\"name\":\"recipe\",\"qualified_name\":\"demo.resources.Binding.recipe\",\"visibility\":\"public\",\"type\":{\"kind\":\"named\",\"name\":\"String\",\"module\":\"std.string\",\"qualified_name\":\"std.string.String\",\"declaration_kind\":\"struct\",\"external\":true,\"arguments\":[],\"nullable\":false,\"lifetime\":null},\"doc\":\"Recipe reference.\",\"range\":{\"start\":{\"line\":14,\"column\":5,\"offset\":270},\"end\":{\"line\":14,\"column\":22,\"offset\":287}},\"attributes\":[{\"name\":\"boba_field\",\"module\":\"demo.resources\",\"qualified_name\":\"demo.resources.boba_field\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":12,\"column\":7,\"offset\":230},\"end\":{\"line\":12,\"column\":60,\"offset\":283}},\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"binding.recipe\"},{\"name\":\"label\",\"type\":\"str\",\"value\":\"Recipe\"},{\"name\":\"description\",\"type\":\"str\",\"value\":\"Recipe reference.\"},{\"name\":\"units\",\"type\":\"str\",\"value\":\"\"}]},{\"name\":\"boba_editable\",\"module\":\"demo.resources\",\"qualified_name\":\"demo.resources.boba_editable\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":13,\"column\":7,\"offset\":260},\"end\":{\"line\":13,\"column\":40,\"offset\":293}},\"arguments\":[{\"name\":\"enabled\",\"type\":\"bool\",\"value\":true}]},{\"name\":\"boba_resource_ref\",\"module\":\"demo.resources\",\"qualified_name\":\"demo.resources.boba_resource_ref\",\"builtin\":false,\"external\":false,\"range\":{\"start\":{\"line\":13,\"column\":7,\"offset\":260},\"end\":{\"line\":13,\"column\":50,\"offset\":303}},\"arguments\":[{\"name\":\"type_id\",\"type\":\"str\",\"value\":\"demo.recipe\"}]}]}],\"nested_types\":[],\"events\":[]}")
    wire.append("]}]}")
    return wire


@[test]
function test_inspect_wire_v1_requires_modules_shape() -> void:
    match compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v1\",\"components\":[]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
            expect(false, "legacy components wire shape accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA")
            expect(failure.error.message.as_str().contains_substring("modules"))
            failure.error.release()

    match compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v1\",\"modules\":[{\"name\":\"a\",\"path\":\"a.mt\",\"imports\":[],\"declarations\":[{\"kind\":\"struct\",\"name\":\"S\",\"attributes\":[],\"fields\":[]}]}]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA")
            failure.error.release()

    match compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v1\",\"modules\":[{\"name\":\"a\",\"path\":\"a.mt\",\"imports\":[],\"declarations\":[{\"kind\":\"future_kind\",\"name\":\"S\",\"attributes\":[]}]}]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
            expect(false, "unsupported declaration kind accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA")
            failure.error.release()


@[test]
function test_inspect_v1_converts_to_live_descriptor() -> void:
    var wire = inspect_v1_fixture()
    defer: wire.release()
    var parsed = compiler_reader.parse_inspect_wire(wire.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: parsed.release()
    var descriptor = compiler_reader.descriptor_from_declarations(
        ptr_of(parsed), "demo", "compiler-inspect", null, "src/demo/schema.mt",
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
    expect_eq(registry.components.len(), 2)
    expect_eq(registry.actions.len(), 1)
    expect_eq(registry.resources.len(), 1)
    let field = registry.find_field("demo.health", "hp.current") else:
        expect(false, "hp.current missing from live descriptor")
        return
    let f = unsafe: read(field)
    expect_eq(f.kind, value.FieldKind.integer)
    expect_eq(f.min_int, 0)
    expect_eq(f.max_int, 100)
    expect_eq(f.default_value.int_value, 50)
    expect_eq(f.editable, true)
    expect_eq(f.units.as_str(), "hp")
    expect_eq(f.source.path.as_str(), "src/demo/schema.mt")
    expect_eq(f.source.line, 16)
    expect_eq(f.source.column, 5)
    expect_eq(f.source.end_line, 16)
    expect_eq(f.source.end_column, 17)
    expect_eq(f.source.doc.as_str(), "Current hit points.")
    let component = registry.find_component("demo.health") else:
        expect(false, "demo.health missing")
        return
    let c = unsafe: read(component)
    expect_eq(c.source.line, 13)
    expect_eq(c.source.column, 15)
    expect_eq(c.source.end_line, 22)
    expect_eq(c.source.doc.as_str(), "Health component.")
    expect_eq(c.custom_validation, true)
    let action = registry.actions.get(0) else:
        expect(false, "strike action missing")
        return
    expect_eq(unsafe: read(action).id.as_str(), "strike")
    match parsed.get_object("compiler"):
        Option.some:
            pass
        Option.none:
            expect(false, "compiler object missing")
    expect_eq(parsed.get_string("schema"), Option[str].some(value = "mtc.inspect.v1"))


@[test]
function test_inspect_v1_rejects_malformed_and_invalid_metadata() -> void:
    # Wrong attribute argument type is rejected by descriptor conversion.
    var wire = string.String.create()
    defer: wire.release()
    wire.append("{\"schema\":\"mtc.inspect.v1\",\"modules\":[{\"name\":\"demo.schema\",\"path\":\"src/demo/schema.mt\",\"imports\":[],\"declarations\":[{\"kind\":\"struct\",\"name\":\"Health\",\"attributes\":[{\"name\":\"boba_component\",\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"demo.health\"}]}],\"fields\":[{\"name\":\"current\",\"type\":{\"kind\":\"primitive\",\"name\":\"int\",\"nullable\":false,\"lifetime\":null},\"range\":{\"start\":{\"line\":4,\"column\":5},\"end\":{\"line\":4,\"column\":12}},\"attributes\":[{\"name\":\"boba_field\",\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"hp.current\"}]},{\"name\":\"boba_default_int\",\"arguments\":[{\"name\":\"value\",\"type\":\"int\",\"value\":\"fifty\"}]}]}],\"range\":{\"start\":{\"line\":2,\"column\":15},\"end\":{\"line\":5,\"column\":10}}}]}]}")
    var parsed = compiler_reader.parse_inspect_wire(wire.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: parsed.release()
    match compiler_reader.descriptor_from_declarations(
        ptr_of(parsed), "demo", "compiler-inspect", null, "src/demo/schema.mt",
    ):
        Result.success as payload:
            var descriptor = payload.value
            descriptor.release()
            expect(false, "string integer default accepted")
        Result.failure as failure:
            expect(failure.error.code.as_str().equal("BOBA_ATTRIBUTE_ARGUMENT"))
            failure.error.release()

    # Unsupported structured field type.
    var bad_type = string.String.create()
    defer: bad_type.release()
    bad_type.append("{\"schema\":\"mtc.inspect.v1\",\"modules\":[{\"name\":\"demo.schema\",\"path\":\"src/demo/schema.mt\",\"imports\":[],\"declarations\":[{\"kind\":\"struct\",\"name\":\"Health\",\"attributes\":[{\"name\":\"boba_component\",\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"demo.health\"}]}],\"fields\":[{\"name\":\"current\",\"type\":{\"kind\":\"tuple\",\"arguments\":[],\"nullable\":false},\"range\":{\"start\":{\"line\":4,\"column\":5},\"end\":{\"line\":4,\"column\":12}},\"attributes\":[{\"name\":\"boba_field\",\"arguments\":[{\"name\":\"id\",\"type\":\"str\",\"value\":\"hp.current\"}]}]}],\"range\":{\"start\":{\"line\":2,\"column\":15},\"end\":{\"line\":5,\"column\":10}}}]}]}")
    var parsed_bad = compiler_reader.parse_inspect_wire(bad_type.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: parsed_bad.release()
    match compiler_reader.descriptor_from_declarations(
        ptr_of(parsed_bad), "demo", "compiler-inspect", null, "src/demo/schema.mt",
    ):
        Result.success as payload:
            var descriptor = payload.value
            descriptor.release()
            expect(false, "unsupported field type accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_SCHEMA_FIELD")
            failure.error.release()
