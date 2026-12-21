## Boba M4 typed JSON transfer test: exercises the staged `boba.runtime.typed_transfer`
## codec over the real `ResolvedResource` data-transfer type and Boba's existing
## `FieldValue` wire shape.  Run with the candidate compiler and candidate module
## overlay via `tools/typed_json_migration_test.py`.

import std.json.codec as codec
import std.json.strict as strict
import std.string as string
import std.vec as vec

import boba.runtime.resource as resource_mod
import boba.runtime.typed_transfer as typed
import boba.runtime.value as value_mod


type CError = codec.Error


function empty_layers() -> vec.Vec[resource_mod.ResourceProvenanceLayer]:
    return vec.Vec[resource_mod.ResourceProvenanceLayer].create()


function make_field(
    id: str,
    type_id: str,
    value: value_mod.FieldValue,
) -> resource_mod.ResolvedResourceField:
    return resource_mod.ResolvedResourceField(
        id = string.String.from_str(id),
        type_id = string.String.from_str(type_id),
        value = move_value(value),
        layers = empty_layers(),
    )


function make_sample_resource() -> resource_mod.ResolvedResource:
    var difficulty_layers = vec.Vec[resource_mod.ResourceProvenanceLayer].create()
    difficulty_layers.push(resource_mod.ResourceProvenanceLayer(
        kind = string.String.from_str("base"),
        owner_resource = string.String.from_str("res:workshop_table@base"),
        field_id = string.String.from_str("difficulty"),
        value = value_mod.field_int(3),
        explicit = true,
        masked = false,
        writable = true,
    ))
    difficulty_layers.push(resource_mod.ResourceProvenanceLayer(
        kind = string.String.from_str("override"),
        owner_resource = string.String.from_str("res:workshop_table@override"),
        field_id = string.String.from_str("difficulty"),
        value = value_mod.field_text("hard"),
        explicit = true,
        masked = false,
        writable = true,
    ))
    var fields = vec.Vec[resource_mod.ResolvedResourceField].create()
    fields.push(resource_mod.ResolvedResourceField(
        id = string.String.from_str("difficulty"),
        type_id = string.String.from_str("boba:field:text"),
        value = value_mod.field_text("hard"),
        layers = move_value(difficulty_layers),
    ))
    fields.push(make_field("enabled", "boba:field:boolean", value_mod.field_bool(true)))
    fields.push(make_field("weight", "boba:field:floating", value_mod.field_float(2.5)))
    fields.push(make_field("tier", "boba:field:enum", value_mod.field_enum(2)))
    fields.push(make_field("target", "boba:field:reference", value_mod.field_reference("recipe:bread")))
    return resource_mod.ResolvedResource(
        id = string.String.from_str("workshop_table@main"),
        type_id = string.String.from_str("boba:resource:workshop_table"),
        has_base = true,
        base_id = string.String.from_str("workshop_table@base"),
        fields = move_value(fields),
    )


function expect_resource_error(
    resource_c: codec.Codec[resource_mod.ResolvedResource],
    text_value: str,
    kind: codec.ErrorKind,
    path: str,
) -> void:
    match resource_c.decode_text(text_value):
        Result.success as payload:
            var decoded = payload.value
            var local = resource_c
            local.release_value(ref_of(decoded))
            expect(false, "invalid ResolvedResource JSON unexpectedly decoded")
        Result.failure as failure:
            var err = failure.error
            defer: err.release()
            expect_eq(err.kind, kind)
            expect_eq(err.path.as_str(), path)
            expect(err.message.as_str().len > 0)


function expect_field_value_error(
    value_c: codec.Codec[value_mod.FieldValue],
    text_value: str,
    kind: codec.ErrorKind,
    path: str,
) -> void:
    match value_c.decode_text(text_value):
        Result.success as payload:
            var decoded = payload.value
            var local = value_c
            local.release_value(ref_of(decoded))
            expect(false, "invalid FieldValue JSON unexpectedly decoded")
        Result.failure as failure:
            var err = failure.error
            defer: err.release()
            expect_eq(err.kind, kind)
            expect_eq(err.path.as_str(), path)
            expect(err.message.as_str().len > 0)


@[test]
function test_boba_resolved_resource_round_trip_and_ownership() -> void:
    var resource_c = typed.resolved_resource_codec() else as failure:
        var build_error = failure
        defer: build_error.release()
        expect(false, "failed to build Boba resolved-resource codec")
        return
    defer: resource_c.release()

    var sample = make_sample_resource()
    defer: sample.release()
    var encoded = resource_c.encode_text(const_ptr_of(sample)) else as failure:
        var encode_error = failure
        defer: encode_error.release()
        expect(false, "Boba ResolvedResource encode failed")
        return
    expect_eq(
        encoded.as_str(),
        "{\"base_id\":\"workshop_table@base\",\"fields\":[{\"id\":\"difficulty\",\"layers\":[{\"explicit\":true,\"field_id\":\"difficulty\",\"kind\":\"base\",\"masked\":false,\"owner_resource\":\"res:workshop_table@base\",\"value\":3,\"writable\":true},{\"explicit\":true,\"field_id\":\"difficulty\",\"kind\":\"override\",\"masked\":false,\"owner_resource\":\"res:workshop_table@override\",\"value\":\"hard\",\"writable\":true}],\"type_id\":\"boba:field:text\",\"value\":\"hard\"},{\"id\":\"enabled\",\"layers\":[],\"type_id\":\"boba:field:boolean\",\"value\":true},{\"id\":\"weight\",\"layers\":[],\"type_id\":\"boba:field:floating\",\"value\":2.5},{\"id\":\"tier\",\"layers\":[],\"type_id\":\"boba:field:enum\",\"value\":2},{\"id\":\"target\",\"layers\":[],\"type_id\":\"boba:field:reference\",\"value\":{\"$asset\":\"recipe:bread\"}}],\"has_base\":true,\"id\":\"workshop_table@main\",\"type_id\":\"boba:resource:workshop_table\"}",
    )

    # Prove decoded text is owned independently of the parsed JSON input.
    var parsed = strict.parse(encoded.as_str()) else as failure:
        var parse_error = failure
        defer: parse_error.release()
        encoded.release()
        expect(false, "encoded Boba resource is not valid JSON")
        return
    var decoded = resource_c.decode(const_ptr_of(parsed)) else as failure:
        var decode_error = failure
        defer: decode_error.release()
        parsed.release()
        encoded.release()
        expect(false, "Boba ResolvedResource decode failed")
        return
    parsed.release()
    expect_eq(decoded.id.as_str(), "workshop_table@main")
    expect_eq(decoded.base_id.as_str(), "workshop_table@base")
    expect_eq(decoded.fields.len(), 5z)
    let first = decoded.fields.get(0) else:
        encoded.release()
        resource_c.release_value(ref_of(decoded))
        expect(false, "decoded first field missing")
        return
    expect_eq(unsafe: read(first).id.as_str(), "difficulty")
    expect_eq(unsafe: read(first).type_id.as_str(), "boba:field:text")
    expect(unsafe: read(first).value.kind == value_mod.FieldKind.text)
    expect_eq(unsafe: read(first).value.text_value.as_str(), "hard")
    expect_eq(unsafe: read(first).layers.len(), 2z)
    let layer0 = unsafe: read(first).layers.get(0) else:
        encoded.release()
        resource_c.release_value(ref_of(decoded))
        expect(false, "decoded layer 0 missing")
        return
    expect_eq(unsafe: read(layer0).kind.as_str(), "base")
    expect(unsafe: read(layer0).value.kind == value_mod.FieldKind.integer)
    expect_eq(unsafe: read(layer0).value.int_value, 3)
    let layer1 = unsafe: read(first).layers.get(1) else:
        encoded.release()
        resource_c.release_value(ref_of(decoded))
        expect(false, "decoded layer 1 missing")
        return
    expect_eq(unsafe: read(layer1).owner_resource.as_str(), "res:workshop_table@override")
    expect(unsafe: read(layer1).value.kind == value_mod.FieldKind.text)
    expect_eq(unsafe: read(layer1).value.text_value.as_str(), "hard")
    let weight_field = decoded.fields.get(2) else:
        encoded.release()
        resource_c.release_value(ref_of(decoded))
        expect(false, "decoded weight field missing")
        return
    expect(unsafe: read(weight_field).value.kind == value_mod.FieldKind.floating)
    expect(unsafe: read(weight_field).value.float_value == 2.5)
    let target_field = decoded.fields.get(4) else:
        encoded.release()
        resource_c.release_value(ref_of(decoded))
        expect(false, "decoded target field missing")
        return
    expect(unsafe: read(target_field).value.kind == value_mod.FieldKind.reference)
    expect_eq(unsafe: read(target_field).value.text_value.as_str(), "recipe:bread")

    var reencoded = resource_c.encode_text(const_ptr_of(decoded)) else as failure:
        var reerror = failure
        defer: reerror.release()
        encoded.release()
        resource_c.release_value(ref_of(decoded))
        expect(false, "decoded Boba resource re-encode failed")
        return
    expect_eq(reencoded.as_str(), encoded.as_str())
    reencoded.release()
    encoded.release()
    resource_c.release_value(ref_of(decoded))


@[test]
function test_boba_resolved_resource_error_paths_and_cleanup() -> void:
    var resource_c = typed.resolved_resource_codec() else as failure:
        var build_error = failure
        defer: build_error.release()
        expect(false, "failed to build Boba resolved-resource codec")
        return
    defer: resource_c.release()

    var minimal = resource_c.decode_text(
        "{\"base_id\":\"\",\"fields\":[],\"has_base\":false,\"id\":\"r\",\"type_id\":\"t\"}",
    ) else as failure:
        var failure_error = failure
        defer: failure_error.release()
        expect(false, "minimal Boba resolved resource failed")
        return
    expect_eq(minimal.id.as_str(), "r")
    resource_c.release_value(ref_of(minimal))

    expect_resource_error(
        resource_c,
        "{\"base_id\":\"\",\"has_base\":false,\"id\":\"r\",\"type_id\":\"t\"}",
        codec.ErrorKind.missing_field,
        "$.fields",
    )
    expect_resource_error(
        resource_c,
        "{\"base_id\":\"\",\"fields\":[],\"has_base\":false,\"id\":\"r\",\"type_id\":\"t\",\"extra\":1}",
        codec.ErrorKind.unknown_field,
        "$.extra",
    )
    expect_resource_error(
        resource_c,
        "[]",
        codec.ErrorKind.type_mismatch,
        "$",
    )
    # A layer value of null fails after earlier strings and layers were decoded.
    expect_resource_error(
        resource_c,
        "{\"base_id\":\"\",\"fields\":[{\"id\":\"x\",\"layers\":[{\"explicit\":true,\"field_id\":\"f\",\"kind\":\"k\",\"masked\":false,\"owner_resource\":\"o\",\"value\":null,\"writable\":true}],\"type_id\":\"t\",\"value\":true}],\"has_base\":false,\"id\":\"r\",\"type_id\":\"t\"}",
        codec.ErrorKind.type_mismatch,
        "$.fields[0].layers[0].value",
    )
    expect_resource_error(
        resource_c,
        "{\"base_id\":\"\",\"fields\":[{\"id\":\"x\",\"layers\":[{\"explicit\":true,\"field_id\":\"f\",\"kind\":\"k\",\"masked\":false,\"owner_resource\":\"o\",\"value\":1}],\"type_id\":\"t\",\"value\":true}],\"has_base\":false,\"id\":\"r\",\"type_id\":\"t\"}",
        codec.ErrorKind.missing_field,
        "$.fields[0].layers[0].writable",
    )


@[test]
function test_boba_field_value_wire_codec() -> void:
    var value_c = typed.field_value_codec()
    defer: value_c.release()

    var boolean_value = value_mod.field_bool(true)
    var boolean_text = value_c.encode_text(const_ptr_of(boolean_value)) else as failure:
        var err = failure
        defer: err.release()
        expect(false, "boolean FieldValue encode failed")
        return
    expect_eq(boolean_text.as_str(), "true")
    boolean_text.release()
    value_c.release_value(ref_of(boolean_value))

    var enum_value = value_mod.field_enum(7)
    var enum_text = value_c.encode_text(const_ptr_of(enum_value)) else as failure:
        var err = failure
        defer: err.release()
        expect(false, "enum FieldValue encode failed")
        return
    expect_eq(enum_text.as_str(), "7")
    enum_text.release()
    value_c.release_value(ref_of(enum_value))

    var floating_value = value_mod.field_float(1.5)
    var floating_text = value_c.encode_text(const_ptr_of(floating_value)) else as failure:
        var err = failure
        defer: err.release()
        expect(false, "floating FieldValue encode failed")
        return
    expect_eq(floating_text.as_str(), "1.5")
    floating_text.release()
    value_c.release_value(ref_of(floating_value))

    var text_value = value_mod.field_text("héllo")
    var text_encoded = value_c.encode_text(const_ptr_of(text_value)) else as failure:
        var err = failure
        defer: err.release()
        expect(false, "text FieldValue encode failed")
        return
    expect_eq(text_encoded.as_str(), "\"héllo\"")
    text_encoded.release()
    value_c.release_value(ref_of(text_value))

    var reference_value = value_mod.field_reference("recipe:bread")
    var reference_text = value_c.encode_text(const_ptr_of(reference_value)) else as failure:
        var err = failure
        defer: err.release()
        expect(false, "reference FieldValue encode failed")
        return
    expect_eq(reference_text.as_str(), "{\"$asset\":\"recipe:bread\"}")
    reference_text.release()
    value_c.release_value(ref_of(reference_value))

    var decoded_text = value_c.decode_text("\"héllo\"") else as failure:
        var err = failure
        defer: err.release()
        expect(false, "text FieldValue decode failed")
        return
    expect(decoded_text.kind == value_mod.FieldKind.text)
    expect_eq(decoded_text.text_value.as_str(), "héllo")
    value_c.release_value(ref_of(decoded_text))

    var decoded_reference = value_c.decode_text("{\"$asset\":\"recipe:bread\"}") else as failure:
        var err = failure
        defer: err.release()
        expect(false, "reference FieldValue decode failed")
        return
    expect(decoded_reference.kind == value_mod.FieldKind.reference)
    expect_eq(decoded_reference.text_value.as_str(), "recipe:bread")
    value_c.release_value(ref_of(decoded_reference))

    expect_field_value_error(value_c, "null", codec.ErrorKind.type_mismatch, "$")
    expect_field_value_error(value_c, "{\"$asset\":42}", codec.ErrorKind.type_mismatch, "$[\"$asset\"]")
    expect_field_value_error(
        value_c,
        "{\"$asset\":\"x\",\"extra\":1}",
        codec.ErrorKind.unknown_field,
        "$.extra",
    )
    expect_field_value_error(
        value_c,
        "{\"$asset\":\"\"}",
        codec.ErrorKind.invalid_value,
        "$[\"$asset\"]",
    )

    var nan_value: double = unsafe: reinterpret[double](0x7FF8000000000000ul)
    var non_finite = value_mod.field_float(nan_value)
    match value_c.encode_text(const_ptr_of(non_finite)):
        Result.success as payload:
            var unexpected = payload.value
            unexpected.release()
            expect(false, "non-finite FieldValue encoded")
        Result.failure as failure:
            var err = failure.error
            expect_eq(err.kind, codec.ErrorKind.non_finite)
            expect_eq(err.path.as_str(), "$")
            err.release()
    value_c.release_value(ref_of(non_finite))
    var non_finite_json = strict.make_float(nan_value)
    defer: non_finite_json.release()
    match value_c.decode(const_ptr_of(non_finite_json)):
        Result.success as payload:
            var unexpected = payload.value
            value_c.release_value(ref_of(unexpected))
            expect(false, "non-finite FieldValue JSON decoded")
        Result.failure as failure:
            var err = failure.error
            expect_eq(err.kind, codec.ErrorKind.non_finite)
            err.release()
