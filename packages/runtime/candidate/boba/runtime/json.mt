## Boba adapter for the shared strict JSON implementation (`std.json.strict`).
##
## This is the staged-migration replacement for `boba.runtime.json` on a
## compiler toolchain that provides `std.json.strict`.  It preserves the public
## Boba JSON value, constructor, accessor, mutation and rendering surface while
## delegating parsing/rendering to the shared Milk Tea implementation and
## keeping Boba's engine error codes (`BOBA_JSON_SYNTAX`, `BOBA_DUPLICATE_KEY`,
## `BOBA_LIMIT`, `BOBA_QUOTA`, `BOBA_JSON_NUMBER`) at this boundary.
##
## The released 0.41.0 pin does not ship `std.json.strict`; until a compatible
## release is selected, `packages/runtime/src/boba/runtime/json.mt` remains the
## pinned compatibility implementation.  `tools/json_shared_migration_test.py`
## overlays this file into an isolated copy and validates both implementations
## against the same fixtures and historical JSON files.

import std.json.strict as strict
import std.string as string

public const MAX_JSON_BYTES: ptr_uint = strict.DEFAULT_MAX_BYTES
public const MAX_JSON_DEPTH: ptr_uint = strict.DEFAULT_MAX_DEPTH
public const MAX_JSON_ITEMS: ptr_uint = strict.DEFAULT_MAX_ITEMS

public type JsonValue = strict.Value
public type JsonEntry = strict.Entry


## Kept as a Boba-owned enum so existing `json.JsonKind.*` names remain
## available; enum comparisons and match arms interoperate with the shared
## module's `strict.Kind` values by underlying integer value.
public enum JsonKind: int
    null_ = 0
    bool_ = 1
    int_ = 2
    float_ = 3
    string_ = 4
    array_ = 5
    object_ = 6


public struct JsonError:
    code: string.String
    message: string.String
    line: ptr_uint
    column: ptr_uint


extending JsonError:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


public function make_error(code: str, message: str, line: ptr_uint, column: ptr_uint) -> JsonError:
    return JsonError(
        code = string.String.from_str(code),
        message = string.String.from_str(message),
        line = line,
        column = column,
    )


function engine_error_code(kind: strict.ErrorKind) -> str:
    match kind:
        strict.ErrorKind.duplicate_key:
            return "BOBA_DUPLICATE_KEY"
        strict.ErrorKind.limit:
            return "BOBA_LIMIT"
        strict.ErrorKind.quota:
            return "BOBA_QUOTA"
        strict.ErrorKind.non_finite:
            return "BOBA_JSON_NUMBER"
        _:
            return "BOBA_JSON_SYNTAX"


function map_error(raw: strict.Error) -> JsonError:
    let code_text = engine_error_code(raw.kind)
    let line = raw.line
    let column = raw.column
    var message_copy = string.String.from_str(raw.message.as_str())
    var released = raw
    released.release()
    return JsonError(
        code = string.String.from_str(code_text),
        message = move_value(message_copy),
        line = line,
        column = column,
    )


public function make_null() -> JsonValue:
    return strict.make_null()


public function make_bool(value: bool) -> JsonValue:
    return strict.make_bool(value)


public function make_int(value: long) -> JsonValue:
    return strict.make_int(value)


public function make_float(value: double) -> JsonValue:
    return strict.make_float(value)


public function make_string(value: string.String) -> JsonValue:
    return strict.make_string(move_value(value))


public function make_string_copy(value: str) -> JsonValue:
    return strict.make_string_copy(value)


public function make_array() -> JsonValue:
    return strict.make_array()


public function make_object() -> JsonValue:
    return strict.make_object()


public function parse_json_text(text_value: str, max_depth: ptr_uint) -> Result[JsonValue, JsonError]:
    let limits = strict.Limits(
        max_bytes = MAX_JSON_BYTES,
        max_depth = max_depth,
        max_items = MAX_JSON_ITEMS,
    )
    match strict.parse_with_limits(text_value, limits):
        Result.success as payload:
            return Result[JsonValue, JsonError].success(value = payload.value)
        Result.failure as failure:
            return Result[JsonValue, JsonError].failure(error = map_error(failure.error))


public function parse_json(text_value: str) -> Result[JsonValue, JsonError]:
    return parse_json_text(text_value, MAX_JSON_DEPTH)


public function render_json_checked(value: JsonValue) -> Result[string.String, JsonError]:
    match strict.render(value):
        Result.success as payload:
            return Result[string.String, JsonError].success(value = payload.value)
        Result.failure as failure:
            return Result[string.String, JsonError].failure(error = map_error(failure.error))


public function render_json_pretty_checked(value: JsonValue) -> Result[string.String, JsonError]:
    match strict.render_pretty(value):
        Result.success as payload:
            return Result[string.String, JsonError].success(value = payload.value)
        Result.failure as failure:
            return Result[string.String, JsonError].failure(error = map_error(failure.error))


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
