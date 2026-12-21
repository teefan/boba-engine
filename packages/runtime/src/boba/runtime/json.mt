## Shared strict JSON value, parser, and deterministic renderer.
##
## Parsed trees preserve exact 64-bit integers, reject duplicate object keys
## and invalid syntax with line/column locations, and bound nesting and item
## counts. Rendering sorts object keys while preserving array order.

import std.fmt as fmt
import std.libc as libc
import std.map as map_mod
import std.mem.arena as arena
import std.string as string
import std.vec as vec

public const MAX_JSON_BYTES: ptr_uint = 32z * 1024z * 1024z
public const MAX_JSON_DEPTH: ptr_uint = 64z
public const MAX_JSON_ITEMS: ptr_uint = 65536z


## Numeric and text helpers shared by parser and renderer.  JSON always uses
## '.' on the wire; libc formatting/parsing calls are translated around the
## active process locale using the decimal separator reported by
## `localeconv`.  Invalid UTF-8 byte views are handled without `String.as_str`
## so rendering can return a structured error instead of aborting.
function json_double_bits(value: double) -> ulong:
    return unsafe: reinterpret[ulong](value)


function json_double_is_finite(value: double) -> bool:
    let bits = json_double_bits(value)
    return (bits & 0x7FF0000000000000ul) != 0x7FF0000000000000ul


function json_raw_string_view(value: string.String) -> str:
    if value.data == null or value.len == 0:
        return ""
    return unsafe: str(data = ptr[char]<-value.data, len = value.len)


## Discover the active libc decimal separator from its own formatting of
## `1.5` at precision 1, without platform-specific locale headers.  The
## returned String owns the separator bytes.
function locale_decimal_point() -> Option[string.String]:
    var probe = string.String.create()
    defer: probe.release()
    fmt.append_double_precision(ref_of(probe), 1.5, 1)
    if probe.len() < 3:
        return Option[string.String].none()
    let text = probe.as_str()
    let separator = text.slice(1, probe.len() - 2)
    return Option[string.String].some(value = string.String.from_str(separator))


function json_decimal_point_is_dot() -> bool:
    var point = locale_decimal_point() else:
        return true
    defer: point.release()
    let text = point.as_str()
    return text.len == 1 and text.byte_at(0) == 46


function normalize_json_decimal_separator(value: ref[string.String]) -> void:
    var point = locale_decimal_point() else:
        return
    defer: point.release()
    let separator = point.as_str()
    if separator.len == 1 and separator.byte_at(0) == 46:
        return
    if separator.len == 0:
        return
    let text = value.as_str()
    var fixed = string.String.with_capacity(text.len + 4)
    defer: fixed.release()
    var index: ptr_uint = 0
    while index < text.len:
        if text.starts_with_at(index, separator):
            fixed.push_byte(46)
            index += separator.len
        else:
            fixed.push_byte(text.byte_at(index))
            index += 1
    value.clear()
    value.append(fixed.as_str())


## Parse an already grammar-validated JSON numeric token under the current
## locale.  Returns none when libc consumes nothing useful.
function parse_json_double_token(token: str) -> Option[double]:
    var point = locale_decimal_point() else:
        return Option[double].none()
    defer: point.release()
    let separator = point.as_str()
    var localized = string.String.with_capacity(token.len + 8)
    defer: localized.release()
    if separator.len == 1 and separator.byte_at(0) == 46:
        localized.append(token)
    else:
        var index: ptr_uint = 0
        while index < token.len:
            let b = token.byte_at(index)
            if b == 46:
                localized.append(separator)
            else:
                localized.push_byte(b)
            index += 1
    var storage = arena.create(localized.len() + 1)
    defer: storage.release()
    let c_text = storage.to_cstr(localized.as_str())
    return Option[double].some(value = libc.parse_double_to_end(c_text, null))


function json_float_has_marker(text: str) -> bool:
    var index: ptr_uint = 0
    while index < text.len:
        let b = text.byte_at(index)
        if b == 46 or b == 101 or b == 69:
            return true
        index += 1
    return false


## Shortest decimal `%g` precision that parses back to exactly `value`.
function format_short_json_float(value: double, precision: int) -> Option[string.String]:
    var candidate = string.String.create()
    fmt.append_double_g(ref_of(candidate), value, precision)
    normalize_json_decimal_separator(ref_of(candidate))
    let parsed = parse_json_double_token(candidate.as_str()) else:
        candidate.release()
        return Option[string.String].none()
    if parsed == value:
        if not json_float_has_marker(candidate.as_str()):
            candidate.append(".0")
        return Option[string.String].some(value = candidate)
    candidate.release()
    return Option[string.String].none()


## Emit one deterministic JSON number for a finite double.  Integral floats
## retain a fractional/exponent marker (`1.0`, never `1`) so re-parsing keeps
## kind float; signed zero is emitted as `-0.0`; non-finite values are rejected
## by the checked renderer before reaching this writer.
function writer_write_float(output: ref[string.String], value: double) -> void:
    let bits = json_double_bits(value)
    if value == 0.0:
        if (bits & 0x8000000000000000ul) != 0ul:
            output.append("-0.0")
        else:
            output.append("0.0")
        return
    var precision = 1
    while precision <= 17:
        match format_short_json_float(value, precision):
            Option.some as formatted:
                var text = formatted.value
                defer: text.release()
                output.append(text.as_str())
                return
            Option.none:
                pass
        precision += 1
    # Defensive fallback: full precision always round-trips finite IEEE doubles.
    var fallback = string.String.create()
    defer: fallback.release()
    fmt.append_double_full(ref_of(fallback), value)
    normalize_json_decimal_separator(ref_of(fallback))
    if not json_float_has_marker(fallback.as_str()):
        fallback.append(".0")
    output.append(fallback.as_str())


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
            return Option[str].some(value = json_raw_string_view(this.string_value))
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
                return make_string(string.String.from_str(json_raw_string_view(this.string_value)))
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
        let digit_line = p.line
        let digit_column = p.column
        let digit = hex_value(parser_advance(p))
        if digit < 0:
            return Result[int, JsonError].failure(
                error = parser_error(p, "BOBA_JSON_SYNTAX", "invalid unicode escape", digit_line, digit_column),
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
            let escaped_line = p.line
            let escaped_column = p.column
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
                return Result[string.String, JsonError].failure(
                    error = make_error("BOBA_JSON_SYNTAX", "invalid escape", escaped_line, escaped_column),
                )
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
    let start_line = p.line
    let start_column = p.column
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
        let value = parse_json_double_token(token) else:
            return Result[JsonValue, JsonError].failure(
                error = make_error("BOBA_JSON_SYNTAX", "number out of range", start_line, start_column),
            )
        if not json_double_is_finite(value):
            return Result[JsonValue, JsonError].failure(
                error = make_error("BOBA_JSON_SYNTAX", "number out of range", start_line, start_column),
            )
        return Result[JsonValue, JsonError].success(value = make_float(value))
    let negative = token.len > 0 and token.byte_at(0) == 45
    let parsed = parse_positive_long(token, negative) else:
        return Result[JsonValue, JsonError].failure(
            error = make_error("BOBA_JSON_SYNTAX", "integer out of range", start_line, start_column),
        )
    return Result[JsonValue, JsonError].success(value = make_int(parsed))


function parser_parse_value(p: ref[Parser], depth: ptr_uint) -> Result[JsonValue, JsonError]:
    parser_skip_ws(p)
    if parser_at_end(p):
        return parser_fail(p, "BOBA_JSON_SYNTAX", "unexpected end of input")
    let b = parser_peek(p)
    if b == 123:
        if depth >= p.max_depth:
            return parser_fail(p, "BOBA_LIMIT", "JSON nesting exceeds limit")
        return parser_parse_object(p, depth)
    if b == 91:
        if depth >= p.max_depth:
            return parser_fail(p, "BOBA_LIMIT", "JSON nesting exceeds limit")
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


function parser_parse_object(p: ref[Parser], depth: ptr_uint) -> Result[JsonValue, JsonError]:
    parser_advance(p)
    var result = make_object()
    var completed = false
    defer:
        if not completed:
            result.release()
    var seen_keys = map_mod.Map[str, bool].create()
    defer: seen_keys.release()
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
        if seen_keys.contains(key.as_str()):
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
        seen_keys.set(key.as_str(), true)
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


function utf8_continuation(value: ubyte) -> bool:
    return (value & 0xC0) == 0x80


function find_invalid_utf8(text_value: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < text_value.len:
        let first = text_value.byte_at(index)
        if first < 0x80:
            index += 1
        else if first >= 0xC2 and first <= 0xDF:
            if index + 1 >= text_value.len or not utf8_continuation(text_value.byte_at(index + 1)):
                return Option[ptr_uint].some(value = index)
            index += 2
        else if first == 0xE0:
            if (
                index + 2 >= text_value.len
                or text_value.byte_at(index + 1) < 0xA0
                or text_value.byte_at(index + 1) > 0xBF
                or not utf8_continuation(text_value.byte_at(index + 2))
            ):
                return Option[ptr_uint].some(value = index)
            index += 3
        else if first >= 0xE1 and first <= 0xEC:
            if (
                index + 2 >= text_value.len
                or not utf8_continuation(text_value.byte_at(index + 1))
                or not utf8_continuation(text_value.byte_at(index + 2))
            ):
                return Option[ptr_uint].some(value = index)
            index += 3
        else if first == 0xED:
            if (
                index + 2 >= text_value.len
                or text_value.byte_at(index + 1) < 0x80
                or text_value.byte_at(index + 1) > 0x9F
                or not utf8_continuation(text_value.byte_at(index + 2))
            ):
                return Option[ptr_uint].some(value = index)
            index += 3
        else if first >= 0xEE and first <= 0xEF:
            if (
                index + 2 >= text_value.len
                or not utf8_continuation(text_value.byte_at(index + 1))
                or not utf8_continuation(text_value.byte_at(index + 2))
            ):
                return Option[ptr_uint].some(value = index)
            index += 3
        else if first == 0xF0:
            if (
                index + 3 >= text_value.len
                or text_value.byte_at(index + 1) < 0x90
                or text_value.byte_at(index + 1) > 0xBF
                or not utf8_continuation(text_value.byte_at(index + 2))
                or not utf8_continuation(text_value.byte_at(index + 3))
            ):
                return Option[ptr_uint].some(value = index)
            index += 4
        else if first >= 0xF1 and first <= 0xF3:
            if (
                index + 3 >= text_value.len
                or not utf8_continuation(text_value.byte_at(index + 1))
                or not utf8_continuation(text_value.byte_at(index + 2))
                or not utf8_continuation(text_value.byte_at(index + 3))
            ):
                return Option[ptr_uint].some(value = index)
            index += 4
        else if first == 0xF4:
            if (
                index + 3 >= text_value.len
                or text_value.byte_at(index + 1) < 0x80
                or text_value.byte_at(index + 1) > 0x8F
                or not utf8_continuation(text_value.byte_at(index + 2))
                or not utf8_continuation(text_value.byte_at(index + 3))
            ):
                return Option[ptr_uint].some(value = index)
            index += 4
        else:
            return Option[ptr_uint].some(value = index)
    return Option[ptr_uint].none()


function line_column_at(text_value: str, offset: ptr_uint) -> array[ptr_uint, 2]:
    var line: ptr_uint = 1
    var column: ptr_uint = 1
    var index: ptr_uint = 0
    while index < offset and index < text_value.len:
        if text_value.byte_at(index) == 10:
            line += 1
            column = 1
        else:
            column += 1
        index += 1
    return array[ptr_uint, 2](line, column)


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
    match find_invalid_utf8(text_value):
        Option.some as invalid_offset:
            let location = line_column_at(text_value, invalid_offset.value)
            return Result[JsonValue, JsonError].failure(
                error = make_error(
                    "BOBA_JSON_SYNTAX",
                    "JSON document is not valid UTF-8",
                    location[0],
                    location[1],
                ),
            )
        Option.none:
            pass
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


function compare_entry_keys(entries: vec.Vec[JsonEntry], left_index: ptr_uint, right_index: ptr_uint) -> int:
    let left_ptr = entries.get(left_index) else:
        return 0
    let right_ptr = entries.get(right_index) else:
        return 0
    let left_key = unsafe: read(left_ptr).key.as_str()
    let right_key = unsafe: read(right_ptr).key.as_str()
    return left_key.compare(right_key)


## Stable O(n log n) merge sort of object entry indices by UTF-8 key bytes.
function sorted_object_indices(entries: vec.Vec[JsonEntry]) -> vec.Vec[ptr_uint]:
    let count = entries.len()
    var indices = vec.Vec[ptr_uint].with_capacity(count)
    if count == 0:
        return indices
    var seed: ptr_uint = 0
    while seed < count:
        indices.push(seed)
        seed += 1
    if count <= 1:
        return indices
    var scratch = vec.Vec[ptr_uint].with_capacity(count)
    var zero_index: ptr_uint = 0
    while zero_index < count:
        scratch.push(zero_index)
        zero_index += 1
    var width: ptr_uint = 1
    while width < count:
        var left: ptr_uint = 0
        while left < count:
            var middle = left + width
            if middle > count:
                middle = count
            var right = middle + width
            if right > count:
                right = count
            var i = left
            var j = middle
            var output_index = left
            while i < middle and j < right:
                let left_slot = indices.get(i) else:
                    break
                let right_slot = indices.get(j) else:
                    break
                let left_entry_index = unsafe: read(left_slot)
                let right_entry_index = unsafe: read(right_slot)
                let target = scratch.get(output_index) else:
                    break
                if compare_entry_keys(entries, left_entry_index, right_entry_index) <= 0:
                    unsafe: read(target) = left_entry_index
                    i += 1
                else:
                    unsafe: read(target) = right_entry_index
                    j += 1
                output_index += 1
            while i < middle:
                let source = indices.get(i) else:
                    break
                let target = scratch.get(output_index) else:
                    break
                unsafe: read(target) = read(source)
                i += 1
                output_index += 1
            while j < right:
                let source = indices.get(j) else:
                    break
                let target = scratch.get(output_index) else:
                    break
                unsafe: read(target) = read(source)
                j += 1
                output_index += 1
            left += width * 2
        var copy_index: ptr_uint = 0
        while copy_index < count:
            let source = scratch.get(copy_index) else:
                break
            let target = indices.get(copy_index) else:
                break
            unsafe: read(target) = read(source)
            copy_index += 1
        width *= 2
    scratch.release()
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
            writer_write_float(output, value.float_value)
        JsonKind.string_:
            writer_write_string(output, json_raw_string_view(value.string_value))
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


function validate_render_value(value: JsonValue, depth: ptr_uint) -> Result[void, JsonError]:
    match value.kind:
        JsonKind.float_:
            if not json_double_is_finite(value.float_value):
                return Result[void, JsonError].failure(
                    error = make_error("BOBA_JSON_NUMBER", "cannot encode non-finite float", 0, 0),
                )
        JsonKind.string_:
            if not json_raw_string_view(value.string_value).is_valid_utf8():
                return Result[void, JsonError].failure(
                    error = make_error("BOBA_JSON_SYNTAX", "cannot encode invalid UTF-8 string", 0, 0),
                )
        JsonKind.array_:
            if depth >= MAX_JSON_DEPTH:
                return Result[void, JsonError].failure(
                    error = make_error("BOBA_LIMIT", "JSON nesting exceeds render limit", 0, 0),
                )
            var index: ptr_uint = 0
            while index < value.array_values.len():
                let item = value.array_values.get(index) else:
                    break
                try validate_render_value(unsafe: read(item), depth + 1)
                index += 1
        JsonKind.object_:
            if depth >= MAX_JSON_DEPTH:
                return Result[void, JsonError].failure(
                    error = make_error("BOBA_LIMIT", "JSON nesting exceeds render limit", 0, 0),
                )
            var index: ptr_uint = 0
            while index < value.object_entries.len():
                let entry_ptr = value.object_entries.get(index) else:
                    break
                let entry = unsafe: read(entry_ptr)
                if not entry.key.as_str().is_valid_utf8():
                    return Result[void, JsonError].failure(
                        error = make_error("BOBA_JSON_SYNTAX", "cannot encode invalid UTF-8 object key", 0, 0),
                    )
                try validate_render_value(entry.value, depth + 1)
                index += 1
        _:
            pass
    return Result[void, JsonError].success(value = zero[void])


## Checked JSON rendering: rejects non-finite floats (`BOBA_JSON_NUMBER`),
## invalid UTF-8 strings/keys (`BOBA_JSON_SYNTAX`), and excessive nesting
## (`BOBA_LIMIT`) instead of emitting invalid JSON.  All other values render
## with the deterministic rules documented above.
public function render_json_checked(value: JsonValue) -> Result[string.String, JsonError]:
    try validate_render_value(value, 0)
    var output = string.String.create()
    render_value(ref_of(output), value, false, 0)
    return Result[string.String, JsonError].success(value = output)


public function render_json_pretty_checked(value: JsonValue) -> Result[string.String, JsonError]:
    try validate_render_value(value, 0)
    var output = string.String.create()
    render_value(ref_of(output), value, true, 0)
    return Result[string.String, JsonError].success(value = output)


## Infallible convenience wrappers used by existing callers.  Non-finite
## floats are not representable in JSON and abort explicitly; use
## `render_json_checked` where a recoverable error is required.
public function render_json(value: JsonValue) -> string.String:
    match render_json_checked(value):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            var err = failure.error
            err.release()
            fatal(c"json: value is not encodable as strict JSON")
            return string.String.create()


public function render_json_pretty(value: JsonValue) -> string.String:
    match render_json_pretty_checked(value):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            var err = failure.error
            err.release()
            fatal(c"json: value is not encodable as strict JSON")
            return string.String.create()
