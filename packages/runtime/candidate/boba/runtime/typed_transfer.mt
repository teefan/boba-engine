## Boba M4 candidate typed JSON transfer codecs for the resolved-resource
## boundary, built on Milk Tea's `std.json.codec` reflection layer.
##
## This file is staged until a compatible compiler release ships
## `std.json.codec`; the default pinned checkout remains on 0.41.0 JSON paths.
## It proves one real Boba data-transfer type (`ResolvedResource`) with nested
## structs, owned strings, collections, primitives and a Boba-owned custom
## `FieldValue` codec that preserves Boba's existing field-value JSON wire
## shape (including `{"$asset": ...}` reference objects).  Gameplay save
## versions and migrations stay in Boba's save/resource policy modules.

import std.cstring as cstring
import std.json.codec as codec
import std.json.strict as strict
import std.string as string
import std.vec as vec

import boba.runtime.resource as resource_mod
import boba.runtime.value as value_mod


type CError = codec.Error


function double_bits(value: double) -> ulong:
    return unsafe: reinterpret[ulong](value)


function double_is_finite(value: double) -> bool:
    let bits = double_bits(value)
    return (bits & 0x7FF0000000000000ul) != 0x7FF0000000000000ul


function raw_string_view(value: string.String) -> str:
    let data = value.data
    if data == null or value.len == 0:
        return ""
    return unsafe: str(data = ptr[char]<-data, len = value.len)


function encode_field_value(
    raw_value: const_ptr[void],
    path: str,
    context: ptr[void]?,
) -> Result[strict.Value, CError]:
    let _ = context
    let item = unsafe: read(const_ptr[value_mod.FieldValue]<-raw_value)
    match item.kind:
        value_mod.FieldKind.boolean:
            return Result[strict.Value, CError].success(value = strict.make_bool(item.bool_value))
        value_mod.FieldKind.integer:
            return Result[strict.Value, CError].success(value = strict.make_int(item.int_value))
        value_mod.FieldKind.enum_:
            return Result[strict.Value, CError].success(value = strict.make_int(item.int_value))
        value_mod.FieldKind.floating:
            if not double_is_finite(item.float_value):
                return Result[strict.Value, CError].failure(error = codec.error_at(
                    codec.ErrorKind.non_finite,
                    path,
                    "Boba FieldValue floating value is not finite",
                ))
            return Result[strict.Value, CError].success(value = strict.make_float(item.float_value))
        value_mod.FieldKind.text:
            let text = raw_string_view(item.text_value)
            if not text.is_valid_utf8():
                return Result[strict.Value, CError].failure(error = codec.error_at(
                    codec.ErrorKind.json_invalid_utf8,
                    path,
                    "Boba text FieldValue is not valid UTF-8",
                ))
            return Result[strict.Value, CError].success(value = strict.make_string_copy(text))
        value_mod.FieldKind.reference:
            let reference_id = raw_string_view(item.text_value)
            if not reference_id.is_valid_utf8():
                return Result[strict.Value, CError].failure(error = codec.error_at(
                    codec.ErrorKind.json_invalid_utf8,
                    path,
                    "Boba reference FieldValue is not valid UTF-8",
                ))
            var obj = strict.make_object()
            obj.set("$asset", strict.make_string_copy(reference_id))
            return Result[strict.Value, CError].success(value = move_value(obj))
    return Result[strict.Value, CError].failure(error = codec.error_at(
        codec.ErrorKind.invalid_value,
        path,
        "unsupported Boba FieldValue kind",
    ))


function decode_field_value(
    value: const_ptr[strict.Value],
    path: str,
    dest: ptr[void],
    context: ptr[void]?,
) -> Option[CError]:
    let _ = context
    let json_value = unsafe: read(value)
    match json_value.kind:
        strict.Kind.bool_:
            unsafe: read(ptr[value_mod.FieldValue]<-dest) = value_mod.field_bool(json_value.bool_value)
            return Option[CError].none()
        strict.Kind.int_:
            unsafe: read(ptr[value_mod.FieldValue]<-dest) = value_mod.field_int(json_value.int_value)
            return Option[CError].none()
        strict.Kind.float_:
            if not double_is_finite(json_value.float_value):
                return Option[CError].some(value = codec.error_at(
                    codec.ErrorKind.non_finite,
                    path,
                    "Boba floating FieldValue is not finite",
                ))
            unsafe: read(ptr[value_mod.FieldValue]<-dest) = value_mod.field_float(json_value.float_value)
            return Option[CError].none()
        strict.Kind.string_:
            let text = raw_string_view(json_value.string_value)
            if not text.is_valid_utf8():
                return Option[CError].some(value = codec.error_at(
                    codec.ErrorKind.json_invalid_utf8,
                    path,
                    "Boba text FieldValue is not valid UTF-8",
                ))
            unsafe: read(ptr[value_mod.FieldValue]<-dest) = value_mod.field_text(text)
            return Option[CError].none()
        strict.Kind.object_:
            # Reference fields use Boba's existing `{"$asset": "..."}` shape.
            var entry_index: ptr_uint = 0
            while entry_index < json_value.object_entries.len():
                let entry = json_value.object_entries.get(entry_index) else:
                    break
                let key = unsafe: read(entry).key.as_str()
                if not key.equal("$asset"):
                    var unknown_path = codec.field_path(path, key)
                    let failure = codec.error_at(
                        codec.ErrorKind.unknown_field,
                        unknown_path.as_str(),
                        "unknown FieldValue reference field",
                    )
                    unknown_path.release()
                    return Option[CError].some(value = failure)
                entry_index += 1
            var asset_path = codec.field_path(path, "$asset")
            let asset_entry = json_value.get("$asset") else:
                let failure = codec.error_at(
                    codec.ErrorKind.missing_field,
                    asset_path.as_str(),
                    "missing FieldValue reference asset",
                )
                asset_path.release()
                return Option[CError].some(value = failure)
            let asset_json = unsafe: read(asset_entry)
            if asset_json.kind != strict.Kind.string_:
                let failure = codec.error_at(
                    codec.ErrorKind.type_mismatch,
                    asset_path.as_str(),
                    "Boba reference asset must be a string",
                )
                asset_path.release()
                return Option[CError].some(value = failure)
            let asset = raw_string_view(asset_json.string_value)
            if not asset.is_valid_utf8():
                let failure = codec.error_at(
                    codec.ErrorKind.json_invalid_utf8,
                    asset_path.as_str(),
                    "Boba reference asset is not valid UTF-8",
                )
                asset_path.release()
                return Option[CError].some(value = failure)
            if asset.len == 0:
                let failure = codec.error_at(
                    codec.ErrorKind.invalid_value,
                    asset_path.as_str(),
                    "Boba reference asset id cannot be empty",
                )
                asset_path.release()
                return Option[CError].some(value = failure)
            asset_path.release()
            unsafe: read(ptr[value_mod.FieldValue]<-dest) = value_mod.field_reference(asset)
            return Option[CError].none()
        _:
            pass
    return Option[CError].some(value = codec.error_at(
        codec.ErrorKind.type_mismatch,
        path,
        "expected a JSON boolean, integer, float, string or reference object for FieldValue",
    ))


function release_field_value(value: ptr[void], context: ptr[void]?) -> void:
    let _ = context
    let field = unsafe: ptr[value_mod.FieldValue]<-value
    unsafe: read(field).release()
    cstring.set_bytes(value, 0, size_of (value_mod.FieldValue))


public function field_value_codec() -> codec.Codec[value_mod.FieldValue]:
    return codec.stateless_codec[value_mod.FieldValue](
        encode_field_value,
        decode_field_value,
        release_field_value,
    )


function build_layer_codec(
    string_c: codec.Codec[string.String],
    bool_c: codec.Codec[bool],
    value_c: codec.Codec[value_mod.FieldValue],
) -> Result[codec.Codec[resource_mod.ResourceProvenanceLayer], CError]:
    var fields = vec.Vec[codec.FieldSpec].create()
    defer: codec.release_fields(ref_of(fields))
    fields.push(codec.field[string.String]("kind", string_c))
    fields.push(codec.field[string.String]("owner_resource", string_c))
    fields.push(codec.field[string.String]("field_id", string_c))
    fields.push(codec.field[value_mod.FieldValue]("value", value_c))
    fields.push(codec.field[bool]("explicit", bool_c))
    fields.push(codec.field[bool]("masked", bool_c))
    fields.push(codec.field[bool]("writable", bool_c))
    return codec.struct_codec[resource_mod.ResourceProvenanceLayer](
        fields.as_span(),
        codec.default_struct_options(),
    )


function build_field_codec(
    string_c: codec.Codec[string.String],
    value_c: codec.Codec[value_mod.FieldValue],
    layer_vec_c: codec.Codec[vec.Vec[resource_mod.ResourceProvenanceLayer]],
) -> Result[codec.Codec[resource_mod.ResolvedResourceField], CError]:
    var fields = vec.Vec[codec.FieldSpec].create()
    defer: codec.release_fields(ref_of(fields))
    fields.push(codec.field[string.String]("id", string_c))
    fields.push(codec.field[string.String]("type_id", string_c))
    fields.push(codec.field[value_mod.FieldValue]("value", value_c))
    fields.push(codec.field[vec.Vec[resource_mod.ResourceProvenanceLayer]]("layers", layer_vec_c))
    return codec.struct_codec[resource_mod.ResolvedResourceField](
        fields.as_span(),
        codec.default_struct_options(),
    )


function build_resource_codec(
    string_c: codec.Codec[string.String],
    bool_c: codec.Codec[bool],
    field_vec_c: codec.Codec[vec.Vec[resource_mod.ResolvedResourceField]],
) -> Result[codec.Codec[resource_mod.ResolvedResource], CError]:
    var fields = vec.Vec[codec.FieldSpec].create()
    defer: codec.release_fields(ref_of(fields))
    fields.push(codec.field[string.String]("id", string_c))
    fields.push(codec.field[string.String]("type_id", string_c))
    fields.push(codec.field[bool]("has_base", bool_c))
    fields.push(codec.field[string.String]("base_id", string_c))
    fields.push(codec.field[vec.Vec[resource_mod.ResolvedResourceField]]("fields", field_vec_c))
    return codec.struct_codec[resource_mod.ResolvedResource](
        fields.as_span(),
        codec.default_struct_options(),
    )


## Build a codec for Boba's resolved-resource transfer record.  The caller owns
## the returned codec and must release it; temporary builder codecs/specs are
## released here (the top-level codec keeps the retained references it needs).
public function resolved_resource_codec() -> Result[codec.Codec[resource_mod.ResolvedResource], CError]:
    var string_c = codec.string_codec()
    defer: string_c.release()
    var bool_c = codec.bool_codec()
    defer: bool_c.release()
    var value_c = field_value_codec()
    defer: value_c.release()

    var layer_codec = build_layer_codec(string_c, bool_c, value_c) else as failure:
        return Result[codec.Codec[resource_mod.ResolvedResource], CError].failure(error = failure)
    defer: layer_codec.release()
    var layer_vec_c = codec.vec_codec[resource_mod.ResourceProvenanceLayer](layer_codec)
    defer: layer_vec_c.release()

    var field_codec = build_field_codec(string_c, value_c, layer_vec_c) else as failure:
        return Result[codec.Codec[resource_mod.ResolvedResource], CError].failure(error = failure)
    defer: field_codec.release()
    var field_vec_c = codec.vec_codec[resource_mod.ResolvedResourceField](field_codec)
    defer: field_vec_c.release()

    return build_resource_codec(string_c, bool_c, field_vec_c)
