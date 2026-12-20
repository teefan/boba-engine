## Strict document-access helpers shared by project and scenario readers.

import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.json as json


public function fail[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(
        error = errors.make_runtime_error(code, message),
    )


public function check_allowed_keys(
    obj: ptr[json.JsonValue],
    allowed: span[str],
    context: str,
) -> Option[errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
            "BOBA_DOCUMENT_TYPE",
            "document object expected",
        ))
    var index: ptr_uint = 0
    while index < unsafe: read(obj).object_len():
        let entry_ptr = unsafe: read(obj).object_entries.get(index) else:
            break
        let key = unsafe: read(entry_ptr).key.as_str()
        var found = false
        var aindex: ptr_uint = 0
        while aindex < allowed.len:
            if unsafe: read(allowed.data + aindex).equal(key):
                found = true
                break
            aindex += 1
        if not found:
            var message = string.String.create()
            message.append(context)
            message.append(": unknown field '")
            message.append(key)
            message.append("'")
            return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                code = string.String.from_str("BOBA_DOCUMENT_FIELD"),
                message = message,
            ))
        index += 1
    return Option[errors.RuntimeError].none()


public function req_string(
    obj: ptr[json.JsonValue],
    key: str,
    context: str,
) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        var message = string.String.create()
        message.append(context)
        message.append(": missing required field '")
        message.append(key)
        message.append("'")
        return Result[string.String, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_DOCUMENT_FIELD"),
            message = message,
        ))
    match unsafe: read(field).as_string():
        Option.some as parsed:
            if parsed.value.len == 0:
                return fail[string.String]("BOBA_DOCUMENT_FIELD", "required string field is empty")
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            var message = string.String.create()
            message.append(context)
            message.append(": field '")
            message.append(key)
            message.append("' must be a string")
            return Result[string.String, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_DOCUMENT_TYPE"),
                message = message,
            ))


public function opt_string(
    obj: ptr[json.JsonValue],
    key: str,
    default_value: str,
) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(default_value))
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return fail[string.String]("BOBA_DOCUMENT_TYPE", "expected string field")


public function opt_bool(
    obj: ptr[json.JsonValue],
    key: str,
    default_value: bool,
) -> Result[bool, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[bool, errors.RuntimeError].success(value = default_value)
    match unsafe: read(field).as_bool():
        Option.some as parsed:
            return Result[bool, errors.RuntimeError].success(value = parsed.value)
        Option.none:
            return fail[bool]("BOBA_DOCUMENT_TYPE", "expected boolean field")


public function opt_int(
    obj: ptr[json.JsonValue],
    key: str,
    default_value: long,
) -> Result[long, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[long, errors.RuntimeError].success(value = default_value)
    match unsafe: read(field).as_int():
        Option.some as parsed:
            return Result[long, errors.RuntimeError].success(value = parsed.value)
        Option.none:
            return fail[long]("BOBA_DOCUMENT_TYPE", "expected integer field")


public function opt_nullable_string(
    obj: ptr[json.JsonValue],
    key: str,
    has_value: ref[bool],
    default_value: ref[string.String],
) -> Result[bool, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        read(has_value) = false
        return Result[bool, errors.RuntimeError].success(value = true)
    if unsafe: read(field).is_null():
        read(has_value) = false
        return Result[bool, errors.RuntimeError].success(value = true)
    match unsafe: read(field).as_string():
        Option.some as parsed:
            read(has_value) = true
            var output = default_value
            output.assign(parsed.value)
            return Result[bool, errors.RuntimeError].success(value = true)
        Option.none:
            return fail[bool]("BOBA_DOCUMENT_TYPE", "expected string or null")
