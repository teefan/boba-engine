## Shared strict JSON value, parser, and deterministic renderer.
##
## Parsed trees preserve exact 64-bit integers, reject duplicate object keys
## and invalid syntax with line/column locations, and bound nesting and item
## counts. Rendering sorts object keys while preserving array order.

import std.fmt as fmt
import std.libc as libc
import std.mem.arena as arena
import std.string as string
import std.vec as vec

public const MAX_JSON_BYTES: ptr_uint = 32z * 1024z * 1024z
public const MAX_JSON_DEPTH: ptr_uint = 64z
public const MAX_JSON_ITEMS: ptr_uint = 65536z


public enum JsonKind: int
    null_ = 0
    bool_ = 1
    int_ = 2
    float_ = 3
    string_ = 4
    array_ = 5
    object_ = 6


public struct JsonValue:
    kind: JsonKind
    bool_value: bool
    int_value: long
    float_value: double
    string_value: string.String
    array_values: vec.Vec[JsonValue]
    object_entries: vec.Vec[JsonEntry]


public struct JsonEntry:
    key: string.String
    value: JsonValue


public struct JsonError:
    code: string.String
    message: string.String
    line: ptr_uint
    column: ptr_uint


function empty_value(kind: JsonKind) -> JsonValue:
    return JsonValue(
        kind = kind,
        bool_value = false,
        int_value = 0,
        float_value = 0.0,
        string_value = string.String.create(),
        array_values = vec.Vec[JsonValue].create(),
        object_entries = vec.Vec[JsonEntry].create(),
    )


public function make_null() -> JsonValue:
    return empty_value(JsonKind.null_)


public function make_bool(value: bool) -> JsonValue:
    var result = empty_value(JsonKind.bool_)
    result.bool_value = value
    return result


public function make_int(value: long) -> JsonValue:
    var result = empty_value(JsonKind.int_)
    result.int_value = value
    return result


public function make_float(value: double) -> JsonValue:
    var result = empty_value(JsonKind.float_)
    result.float_value = value
    return result


public function make_string(value: string.String) -> JsonValue:
    var result = empty_value(JsonKind.string_)
    result.string_value = value
    return result


public function make_string_copy(value: str) -> JsonValue:
    return make_string(string.String.from_str(value))


public function make_array() -> JsonValue:
    return empty_value(JsonKind.array_)


public function make_object() -> JsonValue:
    return empty_value(JsonKind.object_)


public function make_error(code: str, message: str, line: ptr_uint, column: ptr_uint) -> JsonError:
    return JsonError(
        code = string.String.from_str(code),
        message = string.String.from_str(message),
        line = line,
        column = column,
    )


extending JsonError:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


extending JsonValue:
    public function is_null() -> bool:
        return this.kind == JsonKind.null_

    public function is_bool() -> bool:
        return this.kind == JsonKind.bool_

    public function is_int() -> bool:
        return this.kind == JsonKind.int_

    public function is_float() -> bool:
        return this.kind == JsonKind.float_

    public function is_number() -> bool:
        return this.kind == JsonKind.int_ or this.kind == JsonKind.float_

    public function is_string() -> bool:
        return this.kind == JsonKind.string_

    public function is_array() -> bool:
        return this.kind == JsonKind.array_

    public function is_object() -> bool:
        return this.kind == JsonKind.object_

    public function as_bool() -> Option[bool]:
        if this.kind == JsonKind.bool_:
            return Option[bool].some(value = this.bool_value)
        return Option[bool].none()

    public function as_int() -> Option[long]:
        if this.kind == JsonKind.int_:
            return Option[long].some(value = this.int_value)
        return Option[long].none()

    public function as_float() -> Option[double]:
        if this.kind == JsonKind.float_:
            return Option[double].some(value = this.float_value)
        if this.kind == JsonKind.int_:
            return Option[double].some(value = double<-this.int_value)
        return Option[double].none()

    public function as_string() -> Option[str]:
        if this.kind == JsonKind.string_:
            return Option[str].some(value = this.string_value.as_str())
        return Option[str].none()

    public function array_len() -> ptr_uint:
        if this.kind != JsonKind.array_:
            return 0
        return this.array_values.len()

    public function array_get(index: ptr_uint) -> ptr[JsonValue]?:
        if this.kind != JsonKind.array_:
            return null
        return this.array_values.get(index)

    public function object_len() -> ptr_uint:
        if this.kind != JsonKind.object_:
            return 0
        return this.object_entries.len()

    function find_entry(key: str) -> ptr[JsonEntry]?:
        var index: ptr_uint = 0
        while index < this.object_entries.len():
            let entry_ptr = this.object_entries.get(index) else:
                return null
            if unsafe: read(entry_ptr).key.as_str().equal(key):
                return entry_ptr
            index += 1
        return null

    public function get(key: str) -> ptr[JsonValue]?:
        if this.kind != JsonKind.object_:
            return null
        let entry_ptr = this.find_entry(key) else:
            return null
        return unsafe: ptr_of(read(entry_ptr).value)

    public function get_string(key: str) -> Option[str]:
        let value_ptr = this.get(key) else:
            return Option[str].none()
        return unsafe: read(value_ptr).as_string()

    public function get_int(key: str) -> Option[long]:
        let value_ptr = this.get(key) else:
            return Option[long].none()
        return unsafe: read(value_ptr).as_int()

    public function get_bool(key: str) -> Option[bool]:
        let value_ptr = this.get(key) else:
            return Option[bool].none()
        return unsafe: read(value_ptr).as_bool()

    public function get_float(key: str) -> Option[double]:
        let value_ptr = this.get(key) else:
            return Option[double].none()
        return unsafe: read(value_ptr).as_float()

    public function get_array(key: str) -> Option[ptr[JsonValue]]:
        let value_ptr = this.get(key) else:
            return Option[ptr[JsonValue]].none()
        if not unsafe: read(value_ptr).is_array():
            return Option[ptr[JsonValue]].none()
        return Option[ptr[JsonValue]].some(value = value_ptr)

    public function get_object(key: str) -> Option[ptr[JsonValue]]:
        let value_ptr = this.get(key) else:
            return Option[ptr[JsonValue]].none()
        if not unsafe: read(value_ptr).is_object():
            return Option[ptr[JsonValue]].none()
        return Option[ptr[JsonValue]].some(value = value_ptr)

    public editable function set(key: str, value_json: JsonValue) -> void:
        if this.kind != JsonKind.object_:
            var ignored = value_json
            ignored.release()
            return
        let existing = this.find_entry(key)
        if existing != null:
            unsafe:
                read(existing).value.release()
                read(existing).value = value_json
            return
        this.object_entries.push(JsonEntry(
            key = string.String.from_str(key),
            value = value_json,
        ))

    public editable function push(value_json: JsonValue) -> void:
        if this.kind != JsonKind.array_:
            var ignored = value_json
            ignored.release()
            return
        this.array_values.push(value_json)

    public editable function set_null(key: str) -> void:
        this.set(key, make_null())

    public editable function set_bool(key: str, value: bool) -> void:
        this.set(key, make_bool(value))

    public editable function set_int(key: str, value: long) -> void:
        this.set(key, make_int(value))

    public editable function set_float(key: str, value: double) -> void:
        this.set(key, make_float(value))

    public editable function set_string(key: str, value: str) -> void:
        this.set(key, make_string_copy(value))

    public editable function push_string(value: str) -> void:
        this.push(make_string_copy(value))

    public editable function push_int(value: long) -> void:
        this.push(make_int(value))

    public function clone() -> JsonValue:
        match this.kind:
            JsonKind.null_:
                return make_null()
            JsonKind.bool_:
                return make_bool(this.bool_value)
            JsonKind.int_:
                return make_int(this.int_value)
            JsonKind.float_:
                return make_float(this.float_value)
            JsonKind.string_:
                return make_string_copy(this.string_value.as_str())
            JsonKind.array_:
                var result = make_array()
                var index: ptr_uint = 0
                while index < this.array_values.len():
                    let item = this.array_values.get(index) else:
                        break
                    result.push(unsafe: read(item).clone())
                    index += 1
                return result
            JsonKind.object_:
                var result = make_object()
                var index: ptr_uint = 0
                while index < this.object_entries.len():
                    let item = this.object_entries.get(index) else:
                        break
                    let key_text = unsafe: read(item).key.as_str()
                    let cloned = unsafe: read(item).value.clone()
                    result.set(key_text, cloned)
                    index += 1
                return result
        return make_null()

    public editable function release() -> void:
        var array_index: ptr_uint = 0
        while array_index < this.array_values.len():
            let item = this.array_values.get(array_index) else:
                break
            unsafe: read(item).release()
            array_index += 1
        this.array_values.release()

        var entry_index: ptr_uint = 0
        while entry_index < this.object_entries.len():
            let item = this.object_entries.get(entry_index) else:
                break
            unsafe:
                read(item).key.release()
                read(item).value.release()
            entry_index += 1
        this.object_entries.release()
        this.string_value.release()
        this.kind = JsonKind.null_


struct Parser:
    text: str
    pos: ptr_uint
    line: ptr_uint
    column: ptr_uint
    max_depth: ptr_uint


function parser_error(p: ref[Parser], code: str, message: str, line: ptr_uint, column: ptr_uint) -> JsonError:
    return make_error(code, message, line, column)


function parser_fail(p: ref[Parser], code: str, message: str) -> Result[JsonValue, JsonError]:
    return Result[JsonValue, JsonError].failure(
        error = parser_error(p, code, message, p.line, p.column),
    )


function parser_fail_string(p: ref[Parser], code: str, message: str) -> Result[string.String, JsonError]:
    return Result[string.String, JsonError].failure(
        error = parser_error(p, code, message, p.line, p.column),
    )


function parser_at_end(p: ref[Parser]) -> bool:
    return p.pos >= p.text.len


function parser_peek(p: ref[Parser]) -> ubyte:
    if p.pos >= p.text.len:
        return 0
    return p.text.byte_at(p.pos)


function parser_advance(p: ref[Parser]) -> ubyte:
    let byte_value = p.text.byte_at(p.pos)
    p.pos += 1
    if byte_value == 10:
        p.line += 1
        p.column = 1
    else:
        p.column += 1
    return byte_value


function parser_skip_ws(p: ref[Parser]) -> void:
    while p.pos < p.text.len:
        let b = p.text.byte_at(p.pos)
        if b == 32 or b == 9 or b == 10 or b == 13:
            parser_advance(p)
        else:
            break


function parser_expect(p: ref[Parser], expected: ubyte, message: str) -> Result[void, JsonError]:
    if parser_at_end(p) or parser_peek(p) != expected:
        return Result[void, JsonError].failure(
            error = parser_error(p, "BOBA_JSON_SYNTAX", message, p.line, p.column),
        )
    parser_advance(p)
    return Result[void, JsonError].success(value = zero[void])


function parser_match_literal(p: ref[Parser], literal: str) -> bool:
    if p.text.starts_with_at(p.pos, literal):
        var index: ptr_uint = 0
        while index < literal.len:
            parser_advance(p)
            index += 1
        return true
    return false


function hex_value(byte_value: ubyte) -> int:
    if byte_value >= 48 and byte_value <= 57:
        return int<-byte_value - 48
    if byte_value >= 65 and byte_value <= 70:
        return int<-byte_value - 55
    if byte_value >= 97 and byte_value <= 102:
        return int<-byte_value - 87
    return -1


function parser_read_hex4(p: ref[Parser]) -> Result[int, JsonError]:
    var value = 0
    var index: ptr_uint = 0
    while index < 4:
        if parser_at_end(p):
            return Result[int, JsonError].failure(
                error = parser_error(p, "BOBA_JSON_SYNTAX", "incomplete unicode escape", p.line, p.column),
            )
        let digit = hex_value(parser_advance(p))
        if digit < 0:
            return Result[int, JsonError].failure(
                error = parser_error(p, "BOBA_JSON_SYNTAX", "invalid unicode escape", p.line, p.column),
            )
        value = value * 16 + digit
        index += 1
    return Result[int, JsonError].success(value = value)


function append_utf8_codepoint(output: ref[string.String], codepoint: int) -> void:
    if codepoint <= 0x7F:
        output.push_byte(ubyte<-codepoint)
    else if codepoint <= 0x7FF:
        output.push_byte(ubyte<-(0xC0 | (codepoint >> 6)))
        output.push_byte(ubyte<-(0x80 | (codepoint & 0x3F)))
    else if codepoint <= 0xFFFF:
        output.push_byte(ubyte<-(0xE0 | (codepoint >> 12)))
        output.push_byte(ubyte<-(0x80 | ((codepoint >> 6) & 0x3F)))
        output.push_byte(ubyte<-(0x80 | (codepoint & 0x3F)))
    else:
        output.push_byte(ubyte<-(0xF0 | (codepoint >> 18)))
        output.push_byte(ubyte<-(0x80 | ((codepoint >> 12) & 0x3F)))
        output.push_byte(ubyte<-(0x80 | ((codepoint >> 6) & 0x3F)))
        output.push_byte(ubyte<-(0x80 | (codepoint & 0x3F)))


function parser_parse_string(p: ref[Parser]) -> Result[string.String, JsonError]:
    if parser_at_end(p) or parser_peek(p) != 34:
        return parser_fail_string(p, "BOBA_JSON_SYNTAX", "expected string")
    parser_advance(p)
    var result = string.String.create()
    var completed = false
    defer:
        if not completed:
            result.release()
    while true:
        if parser_at_end(p):
            return parser_fail_string(p, "BOBA_JSON_SYNTAX", "unterminated string")
        let b = parser_peek(p)
        if b == 34:
            parser_advance(p)
            completed = true
            return Result[string.String, JsonError].success(value = result)
        if b < 0x20:
            return parser_fail_string(p, "BOBA_JSON_SYNTAX", "control character in string")
        if b == 92:
            parser_advance(p)
            if parser_at_end(p):
                return parser_fail_string(p, "BOBA_JSON_SYNTAX", "unterminated escape")
            let escaped = parser_advance(p)
            if escaped == 34:
                result.push_byte(34)
            else if escaped == 92:
                result.push_byte(92)
            else if escaped == 47:
                result.push_byte(47)
            else if escaped == 98:
                result.push_byte(8)
            else if escaped == 102:
                result.push_byte(12)
            else if escaped == 110:
                result.push_byte(10)
            else if escaped == 114:
                result.push_byte(13)
            else if escaped == 116:
                result.push_byte(9)
            else if escaped == 117:
                let first = try parser_read_hex4(ref_of(p))
                var codepoint = first
                if first >= 0xD800 and first <= 0xDBFF:
                    if parser_at_end(p) or parser_peek(p) != 92:
                        return parser_fail_string(p, "BOBA_JSON_SYNTAX", "unpaired high surrogate")
                    parser_advance(p)
                    if parser_at_end(p) or parser_peek(p) != 117:
                        return parser_fail_string(p, "BOBA_JSON_SYNTAX", "unpaired high surrogate")
                    parser_advance(p)
                    let second = try parser_read_hex4(ref_of(p))
                    if second < 0xDC00 or second > 0xDFFF:
                        return parser_fail_string(p, "BOBA_JSON_SYNTAX", "invalid low surrogate")
                    codepoint = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00)
                else if first >= 0xDC00 and first <= 0xDFFF:
                    return parser_fail_string(p, "BOBA_JSON_SYNTAX", "unpaired low surrogate")
                append_utf8_codepoint(ref_of(result), codepoint)
            else:
                return parser_fail_string(p, "BOBA_JSON_SYNTAX", "invalid escape")
        else:
            parser_advance(p)
            result.push_byte(b)


function parse_positive_long(token: str, negative: bool) -> Option[long]:
    let limit: ulong = 9223372036854775807ul
    let negative_limit: ulong = 9223372036854775808ul
    let bound = if negative: negative_limit else: limit
    var value: ulong = 0ul
    var index: ptr_uint = 0
    if token.len > 0 and token.byte_at(0) == 45:
        index = 1
    if index >= token.len:
        return Option[long].none()
    while index < token.len:
        let b = token.byte_at(index)
        if b < 48 or b > 57:
            return Option[long].none()
        let digit = ulong<-(b - 48)
        if value > (bound - digit) / 10ul:
            return Option[long].none()
        value = value * 10ul + digit
        index += 1
    if negative:
        if value == negative_limit:
            return Option[long].some(value = -9223372036854775808)
        return Option[long].some(value = -long<-value)
    return Option[long].some(value = long<-value)


function parser_parse_number(p: ref[Parser]) -> Result[JsonValue, JsonError]:
    let start = p.pos
    var is_float = false
    if not parser_at_end(p) and parser_peek(p) == 45:
        parser_advance(p)
    if parser_at_end(p):
        return parser_fail(p, "BOBA_JSON_SYNTAX", "invalid number")
    let first = parser_peek(p)
    if first < 48 or first > 57:
        return parser_fail(p, "BOBA_JSON_SYNTAX", "invalid number")
    if first == 48:
        parser_advance(p)
        if not parser_at_end(p):
            let next = parser_peek(p)
            if next >= 48 and next <= 57:
                return parser_fail(p, "BOBA_JSON_SYNTAX", "leading zero in number")
    else:
        while not parser_at_end(p):
            let b = parser_peek(p)
            if b >= 48 and b <= 57:
                parser_advance(p)
            else:
                break
    if not parser_at_end(p) and parser_peek(p) == 46:
        is_float = true
        parser_advance(p)
        if parser_at_end(p):
            return parser_fail(p, "BOBA_JSON_SYNTAX", "missing fraction digits")
        let fraction_first = parser_peek(p)
        if fraction_first < 48 or fraction_first > 57:
            return parser_fail(p, "BOBA_JSON_SYNTAX", "missing fraction digits")
        while not parser_at_end(p):
            let b = parser_peek(p)
            if b >= 48 and b <= 57:
                parser_advance(p)
            else:
                break
    if not parser_at_end(p) and (parser_peek(p) == 101 or parser_peek(p) == 69):
        is_float = true
        parser_advance(p)
        if not parser_at_end(p) and (parser_peek(p) == 43 or parser_peek(p) == 45):
            parser_advance(p)
        if parser_at_end(p):
            return parser_fail(p, "BOBA_JSON_SYNTAX", "missing exponent digits")
        let exp_first = parser_peek(p)
        if exp_first < 48 or exp_first > 57:
            return parser_fail(p, "BOBA_JSON_SYNTAX", "missing exponent digits")
        while not parser_at_end(p):
            let b = parser_peek(p)
            if b >= 48 and b <= 57:
                parser_advance(p)
            else:
                break
    let token = p.text.slice(start, p.pos - start)
    if is_float:
        var storage = arena.create(token.len + 1)
        defer: storage.release()
        let value = libc.parse_double(storage.to_cstr(token))
        return Result[JsonValue, JsonError].success(value = make_float(value))
    let negative = token.len > 0 and token.byte_at(0) == 45
    let parsed = parse_positive_long(token, negative) else:
        return parser_fail(p, "BOBA_JSON_SYNTAX", "integer out of range")
    return Result[JsonValue, JsonError].success(value = make_int(parsed))


function parser_parse_value(p: ref[Parser], depth: ptr_uint) -> Result[JsonValue, JsonError]:
    if depth > p.max_depth:
        return parser_fail(p, "BOBA_LIMIT", "JSON nesting exceeds limit")
    parser_skip_ws(p)
    if parser_at_end(p):
        return parser_fail(p, "BOBA_JSON_SYNTAX", "unexpected end of input")
    let b = parser_peek(p)
    if b == 123:
        return parser_parse_object(p, depth)
    if b == 91:
        return parser_parse_array(p, depth)
    if b == 34:
        let text_result = parser_parse_string(p)
        match text_result:
            Result.failure as payload:
                return Result[JsonValue, JsonError].failure(error = payload.error)
            Result.success as payload:
                return Result[JsonValue, JsonError].success(value = make_string(payload.value))
    if b == 116:
        if parser_match_literal(p, "true"):
            return Result[JsonValue, JsonError].success(value = make_bool(true))
        return parser_fail(p, "BOBA_JSON_SYNTAX", "invalid literal")
    if b == 102:
        if parser_match_literal(p, "false"):
            return Result[JsonValue, JsonError].success(value = make_bool(false))
        return parser_fail(p, "BOBA_JSON_SYNTAX", "invalid literal")
    if b == 110:
        if parser_match_literal(p, "null"):
            return Result[JsonValue, JsonError].success(value = make_null())
        return parser_fail(p, "BOBA_JSON_SYNTAX", "invalid literal")
    if b == 45 or (b >= 48 and b <= 57):
        return parser_parse_number(p)
    return parser_fail(p, "BOBA_JSON_SYNTAX", "unexpected character")


function parser_parse_array(p: ref[Parser], depth: ptr_uint) -> Result[JsonValue, JsonError]:
    let open_line = p.line
    let open_column = p.column
    parser_advance(p)
    var result = make_array()
    var completed = false
    defer:
        if not completed:
            result.release()
    parser_skip_ws(p)
    if not parser_at_end(p) and parser_peek(p) == 93:
        parser_advance(p)
        completed = true
        return Result[JsonValue, JsonError].success(value = result)
    while true:
        if result.array_values.len() >= MAX_JSON_ITEMS:
            return parser_fail(p, "BOBA_LIMIT", "JSON array exceeds item limit")
        let item = try parser_parse_value(ref_of(p), depth + 1)
        result.push(item)
        parser_skip_ws(p)
        if parser_at_end(p):
            return parser_fail(p, "BOBA_JSON_SYNTAX", "unterminated array")
        let b = parser_peek(p)
        if b == 93:
            parser_advance(p)
            completed = true
            return Result[JsonValue, JsonError].success(value = result)
        if b == 44:
            parser_advance(p)
            parser_skip_ws(p)
            if not parser_at_end(p) and parser_peek(p) == 93:
                return parser_error_result(p, "BOBA_JSON_SYNTAX", "trailing comma in array", p.line, p.column)
            continue
        return parser_fail(p, "BOBA_JSON_SYNTAX", "expected ',' or ']' in array")


function parser_error_result(p: ref[Parser], code: str, message: str, line: ptr_uint, column: ptr_uint) -> Result[JsonValue, JsonError]:
    return Result[JsonValue, JsonError].failure(error = parser_error(p, code, message, line, column))


function parser_object_has_key(object_value: JsonValue, key: str) -> bool:
    var index: ptr_uint = 0
    while index < object_value.object_entries.len():
        let entry_ptr = object_value.object_entries.get(index) else:
            return false
        if unsafe: read(entry_ptr).key.as_str().equal(key):
            return true
        index += 1
    return false


function parser_parse_object(p: ref[Parser], depth: ptr_uint) -> Result[JsonValue, JsonError]:
    parser_advance(p)
    var result = make_object()
    var completed = false
    defer:
        if not completed:
            result.release()
    parser_skip_ws(p)
    if not parser_at_end(p) and parser_peek(p) == 125:
        parser_advance(p)
        completed = true
        return Result[JsonValue, JsonError].success(value = result)
    while true:
        if result.object_entries.len() >= MAX_JSON_ITEMS:
            return parser_fail(p, "BOBA_LIMIT", "JSON object exceeds item limit")
        parser_skip_ws(p)
        let key_line = p.line
        let key_column = p.column
        var key = try parser_parse_string(p)
        var key_consumed = false
        defer:
            if not key_consumed:
                key.release()
        if parser_object_has_key(result, key.as_str()):
            return parser_error_result(
                p,
                "BOBA_DUPLICATE_KEY",
                "duplicate object key",
                key_line,
                key_column,
            )
        parser_skip_ws(p)
        try parser_expect(ref_of(p), 58, "expected ':' after object key")
        let item = try parser_parse_value(ref_of(p), depth + 1)
        let key_text = key.as_str()
        result.object_entries.push(JsonEntry(
            key = key,
            value = item,
        ))
        key_consumed = true
        parser_skip_ws(p)
        if parser_at_end(p):
            return parser_fail(p, "BOBA_JSON_SYNTAX", "unterminated object")
        let b = parser_peek(p)
        if b == 125:
            parser_advance(p)
            completed = true
            return Result[JsonValue, JsonError].success(value = result)
        if b == 44:
            parser_advance(p)
            parser_skip_ws(p)
            if not parser_at_end(p) and parser_peek(p) == 125:
                return parser_error_result(p, "BOBA_JSON_SYNTAX", "trailing comma in object", p.line, p.column)
            continue
        return parser_fail(p, "BOBA_JSON_SYNTAX", "expected ',' or '}' in object")


public function parse_json_text(text_value: str, max_depth: ptr_uint) -> Result[JsonValue, JsonError]:
    if text_value.len > MAX_JSON_BYTES:
        return Result[JsonValue, JsonError].failure(
            error = make_error("BOBA_QUOTA", "JSON document exceeds size limit", 1, 1),
        )
    var parser = Parser(
        text = text_value,
        pos = 0,
        line = 1,
        column = 1,
        max_depth = max_depth,
    )
    if not text_value.is_valid_utf8():
        return Result[JsonValue, JsonError].failure(
            error = make_error("BOBA_JSON_SYNTAX", "JSON document is not valid UTF-8", 1, 1),
        )
    let parsed = parser_parse_value(ref_of(parser), 0)
    match parsed:
        Result.failure as payload:
            return Result[JsonValue, JsonError].failure(error = payload.error)
        Result.success as payload:
            parser_skip_ws(ref_of(parser))
            if parser.pos < parser.text.len:
                var value = payload.value
                value.release()
                return Result[JsonValue, JsonError].failure(
                    error = parser_error(ref_of(parser), "BOBA_JSON_SYNTAX", "trailing content after JSON value", parser.line, parser.column),
                )
            return Result[JsonValue, JsonError].success(value = payload.value)


public function parse_json(text_value: str) -> Result[JsonValue, JsonError]:
    return parse_json_text(text_value, MAX_JSON_DEPTH)


function writer_indent(output: ref[string.String], depth: ptr_uint) -> void:
    var index: ptr_uint = 0
    while index < depth * 2z:
        output.push_byte(32)
        index += 1


function writer_write_string(output: ref[string.String], value: str) -> void:
    output.push_byte(34)
    var index: ptr_uint = 0
    while index < value.len:
        let b = value.byte_at(index)
        if b == 34:
            output.append("\\\"")
        else if b == 92:
            output.append("\\\\")
        else if b == 10:
            output.append("\\n")
        else if b == 13:
            output.append("\\r")
        else if b == 9:
            output.append("\\t")
        else if b == 8:
            output.append("\\b")
        else if b == 12:
            output.append("\\f")
        else if b < 0x20:
            output.append("\\u00")
            let high = b >> 4
            let low = b & 0x0F
            output.push_byte(hex_digit_byte(high))
            output.push_byte(hex_digit_byte(low))
        else:
            output.push_byte(b)
        index += 1
    output.push_byte(34)


function hex_digit_byte(value: ubyte) -> ubyte:
    if value < 10:
        return 48 + value
    return 87 + value


function sorted_object_indices(entries: vec.Vec[JsonEntry]) -> vec.Vec[ptr_uint]:
    var indices = vec.Vec[ptr_uint].with_capacity(entries.len())
    var index: ptr_uint = 0
    while index < entries.len():
        indices.push(index)
        index += 1
    var i: ptr_uint = 1
    while i < indices.len():
        let current_ptr = indices.get(i) else:
            break
        let current = unsafe: read(current_ptr)
        let current_entry = entries.get(current) else:
            break
        let current_key = unsafe: read(current_entry).key.as_str()
        var j = i
        while j > 0:
            let prev_ptr = indices.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            let prev_entry = entries.get(prev) else:
                break
            let prev_key = unsafe: read(prev_entry).key.as_str()
            if prev_key.compare(current_key) <= 0:
                break
            unsafe: read(prev_ptr) = current
            let write_ptr = indices.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    return indices


function render_value(
    output: ref[string.String],
    value: JsonValue,
    pretty: bool,
    depth: ptr_uint,
) -> void:
    match value.kind:
        JsonKind.null_:
            output.append("null")
        JsonKind.bool_:
            if value.bool_value:
                output.append("true")
            else:
                output.append("false")
        JsonKind.int_:
            fmt.append_long(output, value.int_value)
        JsonKind.float_:
            fmt.append_double(output, value.float_value)
        JsonKind.string_:
            writer_write_string(output, value.string_value.as_str())
        JsonKind.array_:
            if value.array_values.len() == 0:
                output.append("[]")
                return
            output.append("[")
            if pretty:
                output.push_byte(10)
            var index: ptr_uint = 0
            while index < value.array_values.len():
                if pretty:
                    writer_indent(output, depth + 1)
                let item_ptr = value.array_values.get(index) else:
                    break
                render_value(output, unsafe: read(item_ptr), pretty, depth + 1)
                index += 1
                if index < value.array_values.len():
                    output.append(",")
                if pretty:
                    output.push_byte(10)
            if pretty:
                writer_indent(output, depth)
            output.append("]")
        JsonKind.object_:
            if value.object_entries.len() == 0:
                output.append("{}")
                return
            output.append("{")
            if pretty:
                output.push_byte(10)
            var indices = sorted_object_indices(value.object_entries)
            var index: ptr_uint = 0
            while index < indices.len():
                if pretty:
                    writer_indent(output, depth + 1)
                let entry_index_ptr = indices.get(index) else:
                    break
                let entry_index = unsafe: read(entry_index_ptr)
                let entry_ptr = value.object_entries.get(entry_index) else:
                    break
                let entry = unsafe: read(entry_ptr)
                writer_write_string(output, entry.key.as_str())
                output.append(":")
                if pretty:
                    output.push_byte(32)
                render_value(output, entry.value, pretty, depth + 1)
                index += 1
                if index < indices.len():
                    output.append(",")
                if pretty:
                    output.push_byte(10)
            indices.release()
            if pretty:
                writer_indent(output, depth)
            output.append("}")


public function render_json(value: JsonValue) -> string.String:
    var output = string.String.create()
    render_value(ref_of(output), value, false, 0)
    return output


public function render_json_pretty(value: JsonValue) -> string.String:
    var output = string.String.create()
    render_value(ref_of(output), value, true, 0)
    return output
