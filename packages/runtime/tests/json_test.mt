import std.fmt as fmt_mod
import boba.runtime.json as json
import std.string as string

@[test]
function test_parse_roundtrip_sorted() -> void:
    let text = "{\"z\":1,\"a\":{\"y\":true,\"b\":[1,2,\"x\"]},\"n\":null}"
    match json.parse_json(text):
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            return
        Result.success as payload:
            var value = payload.value
            defer: value.release()
            expect_eq(value.get_int("z"), Option[long].some(value = 1))
            let obj = value.get_object("a") else:
                expect(false, "missing a")
                return
            var rendered = json.render_json(value)
            defer: rendered.release()
            expect_eq(rendered.as_str(), "{\"a\":{\"b\":[1,2,\"x\"],\"y\":true},\"n\":null,\"z\":1}")

@[test]
function test_reject_duplicate_key() -> void:
    match json.parse_json("{\"a\":1,\"a\":2}"):
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DUPLICATE_KEY")
            expect_eq(failure.error.line, 1)
            expect_eq(failure.error.column, 8)
            failure.error.release()
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "duplicate key accepted")

@[test]
function test_reject_bad_syntax_and_depth() -> void:
    match json.parse_json("[1,]"):
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "trailing comma accepted")
    match json.parse_json_text("[[[1]]]", 2):
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_LIMIT")
            failure.error.release()
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "depth limit accepted")

@[test]
function test_float_fidelity_integral_kind_and_signed_zero_roundtrip() -> void:
    let input = "[1.23456789,1.0,-0.0,9007199254740993,9223372036854775807,-9223372036854775808]"
    var value = json.parse_json(input) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: value.release()
    var rendered = json.render_json(value)
    defer: rendered.release()
    expect_eq(
        rendered.as_str(),
        "[1.23456789,1.0,-0.0,9007199254740993,9223372036854775807,-9223372036854775808]",
    )
    var reparsed = json.parse_json(rendered.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: reparsed.release()
    expect_eq(reparsed.array_len(), 6)
    let first = reparsed.array_get(0) else:
        expect(false, "missing float 0")
        return
    expect(unsafe: read(first).kind == json.JsonKind.float_)
    expect_eq(unsafe: read(first).float_value, 1.23456789)
    let integral = reparsed.array_get(1) else:
        expect(false, "missing integral float")
        return
    expect(unsafe: read(integral).kind == json.JsonKind.float_)
    expect_eq(unsafe: read(integral).float_value, 1.0)
    let signed_zero = reparsed.array_get(2) else:
        expect(false, "missing signed zero")
        return
    expect(unsafe: read(signed_zero).kind == json.JsonKind.float_)
    expect_eq(unsafe: reinterpret[ulong](read(signed_zero).float_value), 9223372036854775808ul)
    let large = reparsed.array_get(3) else:
        expect(false, "missing safe-integer boundary")
        return
    expect(unsafe: read(large).kind == json.JsonKind.int_)
    expect_eq(unsafe: read(large).int_value, 9007199254740993l)
    let max_int = reparsed.array_get(4) else:
        expect(false, "missing int64 max")
        return
    expect_eq(unsafe: read(max_int).int_value, 9223372036854775807l)
    let min_int = reparsed.array_get(5) else:
        expect(false, "missing int64 min")
        return
    expect_eq(unsafe: read(min_int).int_value, -9223372036854775808l)

@[test]
function test_json_number_limits_surrogates_nul_and_errors() -> void:
    var max_ok = json.parse_json("9223372036854775807") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: max_ok.release()
    expect_eq(max_ok.as_int(), Option[long].some(value = 9223372036854775807l))
    var min_ok = json.parse_json("-9223372036854775808") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: min_ok.release()
    expect_eq(min_ok.as_int(), Option[long].some(value = -9223372036854775808l))
    match json.parse_json("9223372036854775808"):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "int64 overflow accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
    match json.parse_json("-9223372036854775809"):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "int64 underflow accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
    match json.parse_json("1e999"):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "float overflow accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
    match json.parse_json("{\"a\":1,\"\\u0061\":2}"):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "duplicate decoded key accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DUPLICATE_KEY")
            expect_eq(failure.error.line, 1)
            expect_eq(failure.error.column, 8)
            failure.error.release()
    var decoded = json.parse_json("\"A\\u00e9\\ud83d\\ude00\\u0000B\"") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: decoded.release()
    expect_eq(decoded.as_string(), Option[str].some(value = "Aé😀\0B"))
    var rendered = json.render_json(decoded)
    defer: rendered.release()
    expect_eq(rendered.as_str(), "\"Aé😀\\u0000B\"")
    match json.parse_json("[1] trailing"):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "trailing input accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
    match json.parse_json("\"\\x\""):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "bad escape accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
    match json.parse_json("\"\\ud800\""):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "unpaired surrogate accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
    # Non-finite explicit checked-render failures.
    let nan_value = unsafe: reinterpret[double](0x7FF8000000000000ul)
    let positive_inf = unsafe: reinterpret[double](0x7FF0000000000000ul)
    var nan_json = json.make_float(nan_value)
    defer: nan_json.release()
    match json.render_json_checked(nan_json):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "NaN rendered as JSON")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_NUMBER")
            failure.error.release()
    var inf_json = json.make_float(positive_inf)
    defer: inf_json.release()
    match json.render_json_pretty_checked(inf_json):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "infinity rendered as JSON")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_NUMBER")
            failure.error.release()

@[test]
function test_strict_depth_render_validation_and_locations() -> void:
    match json.parse_json_text("[[[]]]", 2):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "empty-container depth limit accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_LIMIT")
            failure.error.release()
    match json.parse_json_text("[\n  1,\n  x\n]", 4):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "invalid token accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            expect_eq(failure.error.line, 3)
            expect_eq(failure.error.column, 3)
            failure.error.release()
    var raw_bytes = string.String.create()
    raw_bytes.push_byte(91)
    raw_bytes.push_byte(34)
    raw_bytes.push_byte(192)
    raw_bytes.push_byte(34)
    let data = raw_bytes.data
    if data == null:
        expect(false, "fixture string has no data")
        raw_bytes.release()
        return
    let invalid_text = unsafe: str(data = ptr[char]<-data, len = raw_bytes.len)
    match json.parse_json(invalid_text):
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "invalid UTF-8 document accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            expect_eq(failure.error.line, 1)
            expect_eq(failure.error.column, 3)
            failure.error.release()
    raw_bytes.release()

    var bad_string = string.String.with_capacity(2)
    bad_string.push_byte(0xC0)
    bad_string.push_byte(0x80)
    var bad_value = json.make_string(move_value(bad_string))
    defer: bad_value.release()
    match json.render_json_checked(bad_value):
        Result.success as payload:
            var text = payload.value
            text.release()
            expect(false, "invalid UTF-8 string rendered")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()

    var nested_inf = json.make_array()
    defer: nested_inf.release()
    nested_inf.push_int(1)
    nested_inf.push(json.make_float(unsafe: reinterpret[double](0x7FF0000000000000ul)))
    match json.render_json_checked(nested_inf):
        Result.success as payload:
            var text = payload.value
            text.release()
            expect(false, "nested infinity rendered")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_NUMBER")
            failure.error.release()


@[test]
function test_partial_failure_cleanup_and_large_object() -> void:
    var iteration = 0
    while iteration < 64:
        match json.parse_json("{\"a\":[1,2,{\"b\":\"text\",\"c\":[true,false,null]}],\"d\":{\"e\":1},\"bad\":[1,2,"):
            Result.success as payload:
                var v = payload.value
                v.release()
                expect(false, "truncated JSON accepted")
            Result.failure as failure:
                expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
                failure.error.release()
        iteration += 1

    let count: ptr_uint = 4096
    var text = string.String.with_capacity(count * 24 + 16)
    defer: text.release()
    text.append("{")
    var index: ptr_uint = 0
    while index < count:
        if index > 0:
            text.push_byte(44)
        text.append("\"k")
        append_fixed_width_key(ref_of(text), count - 1 - index)
        text.append("\":")
        fmt_mod.append_ptr_uint(ref_of(text), index)
        index += 1
    text.append("}")
    var parsed = json.parse_json(text.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: parsed.release()
    expect_eq(parsed.object_len(), count)
    var rendered = json.render_json(parsed)
    defer: rendered.release()
    expect_eq(rendered.as_str().starts_with("{\"k0000\":4095,\"k0001\":4094,\"k0002\":4093,"), true)
    var reparsed = json.parse_json(rendered.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: reparsed.release()
    expect_eq(reparsed.object_len(), count)


function append_fixed_width_key(output: ref[string.String], value: ptr_uint) -> void:
    var remaining = value
    var width: ptr_uint = 4
    while width > 0:
        width -= 1
        var divisor: ptr_uint = 1
        var step: ptr_uint = 0
        while step < width:
            divisor *= 10
            step += 1
        let digit = (remaining / divisor) % 10
        output.push_byte(ubyte<-(48 + digit))
