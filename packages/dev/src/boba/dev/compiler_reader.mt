## Isolated compiler-inspection reader.
##
## Milk Tea 0.41.0 has no completed `mtc inspect` command. The proposed wire
## format is isolated here; when the command is unavailable, the checked-in
## descriptor document is used and compiler integration is reported blocked.

import std.env as env_mod
import std.fs as fs
import std.path as path_ops
import std.process as process_mod
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.runtime.errors as errors
import boba.runtime.json as json


public const BLOCKED_DETAIL: str = "mtc 0.41.0 has no `mtc inspect` command; compiler metadata inspection is blocked"


public struct CompilerProbe:
    available: bool
    status: string.String
    detail: string.String


extending CompilerProbe:
    public editable function release() -> void:
        this.status.release()
        this.detail.release()


public function parse_inspect_wire(text_value: str) -> Result[json.JsonValue, errors.RuntimeError]:
    var root = json.parse_json(text_value) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    if not unsafe: read(ptr_of(root)).is_object():
        root.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_COMPILER_SCHEMA", "inspection output must be a JSON object"),
        )
    let schema_field = unsafe: read(ptr_of(root)).get("schema")
    if schema_field == null:
        root.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_COMPILER_SCHEMA", "inspection output lacks schema version"),
        )
    match unsafe: read(schema_field).as_string():
        Option.none:
            root.release()
            return Result[json.JsonValue, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_COMPILER_SCHEMA", "inspection schema must be a string"),
            )
        Option.some as parsed:
            let schema_name = parsed.value
            if not schema_name.equal("mtc.inspect.v1"):
                var message = string.String.create()
                message.append("unsupported compiler inspection schema '")
                message.append(schema_name)
                message.append("' (supported: mtc.inspect.v1)")
                if not schema_name.starts_with("mtc.inspect."):
                    message.release()
                    root.release()
                    return Result[json.JsonValue, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_COMPILER_SCHEMA", "inspection schema must be mtc.inspect.v1"),
                    )
                root.release()
                return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_COMPILER_SCHEMA_UNSUPPORTED"),
                    message = message,
                ))
    match validate_inspect_document(ptr_of(root)):
        Option.some as issue:
            root.release()
            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    return Result[json.JsonValue, errors.RuntimeError].success(value = root)


function inspect_schema_error(message: str) -> errors.RuntimeError:
    return errors.make_runtime_error("BOBA_COMPILER_SCHEMA", message)


function inspect_owned_failure(message: string.String) -> errors.RuntimeError:
    return errors.RuntimeError(
        code = string.String.from_str("BOBA_COMPILER_SCHEMA"),
        message = message,
    )


function require_inspect_object(value_ptr: ptr[json.JsonValue], label: str) -> Option[errors.RuntimeError]:
    if not unsafe: read(value_ptr).is_object():
        var message = string.String.create()
        message.append(label)
        message.append(" must be an object")
        return Option[errors.RuntimeError].some(value = inspect_owned_failure(message))
    return Option[errors.RuntimeError].none()


function require_inspect_nonempty_string(
    value_ptr: ptr[json.JsonValue],
    field: str,
    label: str,
) -> Option[errors.RuntimeError]:
    match unsafe: read(value_ptr).get_string(field):
        Option.some as text:
            if text.value.len > 0:
                return Option[errors.RuntimeError].none()
        Option.none:
            pass
    var message = string.String.create()
    message.append(label)
    message.append(" requires non-empty string field '")
    message.append(field)
    message.append("'")
    return Option[errors.RuntimeError].some(value = inspect_owned_failure(message))


function validate_inspect_attributes_owner(
    owner_ptr: ptr[json.JsonValue],
    label: str,
) -> Option[errors.RuntimeError]:
    let attrs_opt = unsafe: read(owner_ptr).get_array("attributes")
    match attrs_opt:
        Option.none:
            return Option[errors.RuntimeError].some(value = inspect_schema_error(label + " requires attributes array"))
        Option.some as attrs_ptr:
            var index: ptr_uint = 0
            while index < unsafe: read(attrs_ptr.value).array_len():
                let item = unsafe: read(attrs_ptr.value).array_get(index) else:
                    break
                match require_inspect_object(item, label + " attribute"):
                    Option.some as issue:
                        return Option[errors.RuntimeError].some(value = issue.value)
                    Option.none:
                        pass
                match require_inspect_nonempty_string(item, "name", label + " attribute"):
                    Option.some as issue:
                        return Option[errors.RuntimeError].some(value = issue.value)
                    Option.none:
                        pass
                let args_opt = unsafe: read(item).get_array("arguments")
                match args_opt:
                    Option.none:
                        var message = string.String.create()
                        message.append(label)
                        message.append(" attribute requires arguments array")
                        return Option[errors.RuntimeError].some(value = inspect_owned_failure(message))
                    Option.some as args_ptr:
                        var ai: ptr_uint = 0
                        while ai < unsafe: read(args_ptr.value).array_len():
                            let arg = unsafe: read(args_ptr.value).array_get(ai) else:
                                break
                            match require_inspect_object(arg, label + " attribute argument"):
                                Option.some as issue:
                                    return Option[errors.RuntimeError].some(value = issue.value)
                                Option.none:
                                    pass
                            match require_inspect_nonempty_string(arg, "name", label + " attribute argument"):
                                Option.some as issue:
                                    return Option[errors.RuntimeError].some(value = issue.value)
                                Option.none:
                                    pass
                            let value_field = unsafe: read(arg).get("value")
                            if value_field == null:
                                var message = string.String.create()
                                message.append(label)
                                message.append(" attribute argument lacks value")
                                return Option[errors.RuntimeError].some(value = inspect_owned_failure(message))
                            ai += 1
                index += 1
    return Option[errors.RuntimeError].none()


function validate_inspect_field(field_ptr: ptr[json.JsonValue], label: str) -> Option[errors.RuntimeError]:
    match require_inspect_object(field_ptr, label):
        Option.some as issue:
            return Option[errors.RuntimeError].some(value = issue.value)
        Option.none:
            pass
    match require_inspect_nonempty_string(field_ptr, "name", label):
        Option.some as issue:
            return Option[errors.RuntimeError].some(value = issue.value)
        Option.none:
            pass
    let type_opt = unsafe: read(field_ptr).get_object("type")
    match type_opt:
        Option.none:
            return Option[errors.RuntimeError].some(value = inspect_schema_error(label + " requires type object"))
        Option.some:
            pass
    return validate_inspect_attributes_owner(field_ptr, label)


function validate_inspect_declaration(decl_ptr: ptr[json.JsonValue]) -> Option[errors.RuntimeError]:
    match require_inspect_object(decl_ptr, "declaration"):
        Option.some as issue:
            return Option[errors.RuntimeError].some(value = issue.value)
        Option.none:
            pass
    match require_inspect_nonempty_string(decl_ptr, "kind", "declaration"):
        Option.some as issue:
            return Option[errors.RuntimeError].some(value = issue.value)
        Option.none:
            pass
    match require_inspect_nonempty_string(decl_ptr, "name", "declaration"):
        Option.some as issue:
            return Option[errors.RuntimeError].some(value = issue.value)
        Option.none:
            pass
    let kind = unsafe: read(decl_ptr).get_string("kind") else:
        return Option[errors.RuntimeError].some(value = inspect_schema_error("declaration kind is not a string"))
    if not valid_inspect_declaration_kind(kind):
        var message = string.String.create()
        message.append("unsupported declaration kind '")
        message.append(kind)
        message.append("' in mtc.inspect.v1")
        return Option[errors.RuntimeError].some(value = inspect_owned_failure(message))
    match validate_inspect_attributes_owner(decl_ptr, "declaration '" + kind + "'"):
        Option.some as issue:
            return Option[errors.RuntimeError].some(value = issue.value)
        Option.none:
            pass
    if kind.equal("struct") or kind.equal("union"):
        let fields_opt = unsafe: read(decl_ptr).get_array("fields")
        match fields_opt:
            Option.none:
                return Option[errors.RuntimeError].some(value = inspect_schema_error("struct declaration requires fields array"))
            Option.some as fields_ptr:
                var index: ptr_uint = 0
                while index < unsafe: read(fields_ptr.value).array_len():
                    let field_ptr = unsafe: read(fields_ptr.value).array_get(index) else:
                        break
                    match validate_inspect_field(field_ptr, "struct field"):
                        Option.some as issue:
                            return Option[errors.RuntimeError].some(value = issue.value)
                        Option.none:
                            pass
                    index += 1
    if kind.equal("function"):
        let params_opt = unsafe: read(decl_ptr).get_array("parameters")
        match params_opt:
            Option.none:
                return Option[errors.RuntimeError].some(value = inspect_schema_error("function declaration requires parameters array"))
            Option.some:
                pass
        let return_opt = unsafe: read(decl_ptr).get_object("return_type")
        match return_opt:
            Option.none:
                return Option[errors.RuntimeError].some(value = inspect_schema_error("function declaration requires return_type object"))
            Option.some:
                pass
    return Option[errors.RuntimeError].none()


function valid_inspect_declaration_kind(kind: str) -> bool:
    return (
        kind.equal("attribute") or kind.equal("struct") or kind.equal("union")
        or kind.equal("enum") or kind.equal("flags") or kind.equal("variant")
        or kind.equal("function") or kind.equal("const") or kind.equal("var")
        or kind.equal("event") or kind.equal("type_alias") or kind.equal("opaque")
        or kind.equal("interface") or kind.equal("extending")
    )


function validate_inspect_modules(root: ptr[json.JsonValue]) -> Option[errors.RuntimeError]:
    let modules_opt = unsafe: read(root).get_array("modules")
    match modules_opt:
        Option.none:
            return Option[errors.RuntimeError].some(value = inspect_schema_error(
                "inspection output lacks modules array (mtc.inspect.v1 top-level modules)"
            ))
        Option.some as modules_ptr:
            var index: ptr_uint = 0
            while index < unsafe: read(modules_ptr.value).array_len():
                let module_ptr = unsafe: read(modules_ptr.value).array_get(index) else:
                    break
                match require_inspect_object(module_ptr, "module"):
                    Option.some as issue:
                        return Option[errors.RuntimeError].some(value = issue.value)
                    Option.none:
                        pass
                match require_inspect_nonempty_string(module_ptr, "name", "module"):
                    Option.some as issue:
                        return Option[errors.RuntimeError].some(value = issue.value)
                    Option.none:
                        pass
                match require_inspect_nonempty_string(module_ptr, "path", "module"):
                    Option.some as issue:
                        return Option[errors.RuntimeError].some(value = issue.value)
                    Option.none:
                        pass
                let name = unsafe: read(module_ptr).get_string("name") else:
                    break
                var prev: ptr_uint = 0
                while prev < index:
                    let prev_ptr = unsafe: read(modules_ptr.value).array_get(prev) else:
                        break
                    match unsafe: read(prev_ptr).get_string("name"):
                        Option.some as prev_name:
                            if prev_name.value.equal(name):
                                var message = string.String.create()
                                message.append("duplicate module '")
                                message.append(name)
                                message.append("' in inspection output")
                                return Option[errors.RuntimeError].some(value = inspect_owned_failure(message))
                        Option.none:
                            pass
                    prev += 1
                let imports_opt = unsafe: read(module_ptr).get_array("imports")
                match imports_opt:
                    Option.none:
                        return Option[errors.RuntimeError].some(value = inspect_schema_error("module requires imports array"))
                    Option.some as imports_ptr:
                        var ii: ptr_uint = 0
                        while ii < unsafe: read(imports_ptr.value).array_len():
                            let imp_ptr = unsafe: read(imports_ptr.value).array_get(ii) else:
                                break
                            match require_inspect_object(imp_ptr, "module import"):
                                Option.some as issue:
                                    return Option[errors.RuntimeError].some(value = issue.value)
                                Option.none:
                                    pass
                            match require_inspect_nonempty_string(imp_ptr, "module", "module import"):
                                Option.some as issue:
                                    return Option[errors.RuntimeError].some(value = issue.value)
                                Option.none:
                                    pass
                            ii += 1
                let decls_opt = unsafe: read(module_ptr).get_array("declarations")
                match decls_opt:
                    Option.none:
                        return Option[errors.RuntimeError].some(value = inspect_schema_error("module requires declarations array"))
                    Option.some as decls_ptr:
                        var di: ptr_uint = 0
                        while di < unsafe: read(decls_ptr.value).array_len():
                            let decl_ptr = unsafe: read(decls_ptr.value).array_get(di) else:
                                break
                            match validate_inspect_declaration(decl_ptr):
                                Option.some as issue:
                                    return Option[errors.RuntimeError].some(value = issue.value)
                                Option.none:
                                    pass
                            di += 1
                index += 1
    return Option[errors.RuntimeError].none()


function validate_inspect_document(root: ptr[json.JsonValue]) -> Option[errors.RuntimeError]:
    return validate_inspect_modules(root)


public function probe_compiler_inspect(analysis_entry_path: str) -> CompilerProbe:
    var mtc_bin = string.String.create()
    defer: mtc_bin.release()
    match env_mod.get("MTC_BIN"):
        Option.some as configured:
            mtc_bin.append(configured.value)
        Option.none:
            mtc_bin.append("mtc")
    let command = array[str, 5](
        mtc_bin.as_str(),
        "inspect",
        analysis_entry_path,
        "--format",
        "json",
    )
    match process_mod.capture(command.as_span()):
        Result.failure as failure:
            var msg = string.String.create()
            msg.append("compiler probe failed: ")
            msg.append(failure.error.message.as_str())
            failure.error.release()
            return CompilerProbe(
                available = false,
                status = string.String.from_str("blocked"),
                detail = msg,
            )
        Result.success as payload:
            var captured = payload.value
            defer: captured.release()
            if captured.success():
                let stdout_opt = captured.stdout_text()
                match stdout_opt:
                    Option.some as text_view:
                        match parse_inspect_wire(text_view.value):
                            Result.success as parsed:
                                var parsed_root = parsed.value
                                parsed_root.release()
                                return CompilerProbe(
                                    available = true,
                                    status = string.String.from_str("available"),
                                    detail = string.String.from_str("mtc inspect wire output accepted"),
                                )
                            Result.failure as failure:
                                return CompilerProbe(
                                    available = false,
                                    status = failure.error.code,
                                    detail = failure.error.message,
                                )
                    Option.none:
                        return CompilerProbe(
                            available = false,
                            status = string.String.from_str("blocked"),
                            detail = string.String.from_str("compiler inspection output was not UTF-8"),
                        )
            var detail = string.String.create()
            detail.append(BLOCKED_DETAIL)
            match captured.stderr_text():
                Option.some as err_view:
                    if err_view.value.len > 0:
                        detail.append(" (")
                        var trimmed = err_view.value.trim_ascii_whitespace()
                        if trimmed.len > 160:
                            trimmed = trimmed.slice(0, 160)
                        detail.append(trimmed)
                        detail.append(")")
                Option.none:
                    pass
            return CompilerProbe(
                available = false,
                status = string.String.from_str("blocked"),
                detail = detail,
            )


public function compiler_bin_string() -> string.String:
    var mtc_bin = string.String.create()
    match env_mod.get("MTC_BIN"):
        Option.some as configured:
            mtc_bin.append(configured.value)
        Option.none:
            mtc_bin.append("mtc")
    return mtc_bin


function compile_failure[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(error = errors.make_runtime_error(code, message))


function release_pending(pending: ref[vec.Vec[json.JsonValue]]) -> void:
    var index: ptr_uint = 0
    while index < pending.len():
        let item = pending.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    pending.clear()


function drain_attributes(pending: ref[vec.Vec[json.JsonValue]], target: ref[json.JsonValue]) -> void:
    while pending.len() > 0:
        match pending.remove(0):
            Option.some as item:
                target.push(item.value)
            Option.none:
                break


function drain_attributes_array(pending: ref[vec.Vec[json.JsonValue]]) -> json.JsonValue:
    var array_value = json.make_array()
    drain_attributes(pending, ref_of(array_value))
    return array_value


function pending_has_attr(pending: ref[vec.Vec[json.JsonValue]], name: str) -> bool:
    var index: ptr_uint = 0
    while index < pending.len():
        let item = pending.get(index) else:
            break
        match unsafe: read(item).get_string("name"):
            Option.some as attr_name:
                if attr_name.value.equal(name):
                    return true
            Option.none:
                pass
        index += 1
    return false


function append_parsed_attrs(pending: ref[vec.Vec[json.JsonValue]], parsed: json.JsonValue) -> void:
    var owned = parsed
    if unsafe: read(ptr_of(owned)).is_array():
        var index: ptr_uint = 0
        while index < unsafe: read(ptr_of(owned)).array_len():
            let item = unsafe: read(ptr_of(owned)).array_get(index) else:
                break
            pending.push(unsafe: read(item).clone())
            index += 1
    owned.release()


function parse_decimal_long(text_value: str) -> Option[long]:
    if text_value.len == 0:
        return Option[long].none()
    var negative = false
    var index: ptr_uint = 0
    if text_value.byte_at(0) == 45:
        negative = true
        index = 1
        if text_value.len == 1:
            return Option[long].none()
    var value: long = 0
    while index < text_value.len:
        let b = text_value.byte_at(index)
        if b < 48 or b > 57:
            return Option[long].none()
        value = value * 10 + long<-(b - 48)
        index += 1
    if negative:
        value = -value
    return Option[long].some(value = value)


function parse_attribute_value(raw: str) -> Result[json.JsonValue, errors.RuntimeError]:
    let text_value = raw.trim_ascii_whitespace()
    if text_value.len == 0:
        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "empty attribute argument value")
    if text_value.len >= 2 and text_value.byte_at(0) == 34 and text_value.byte_at(text_value.len - 1) == 34:
        var output = string.String.create()
        var completed = false
        defer:
            if not completed:
                output.release()
        var index: ptr_uint = 1
        while index + 1 < text_value.len:
            let b = text_value.byte_at(index)
            if b == 92:
                index += 1
                if index + 1 >= text_value.len:
                    return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "unterminated string escape in attribute argument")
                let escaped = text_value.byte_at(index)
                if escaped == 110:
                    output.push_byte(10)
                else if escaped == 114:
                    output.push_byte(13)
                else if escaped == 116:
                    output.push_byte(9)
                else if escaped == 34:
                    output.push_byte(34)
                else if escaped == 92:
                    output.push_byte(92)
                else:
                    return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "unsupported string escape in attribute argument")
            else:
                output.push_byte(b)
            index += 1
        completed = true
        return Result[json.JsonValue, errors.RuntimeError].success(value = json.make_string(output))
    if text_value.equal("true"):
        return Result[json.JsonValue, errors.RuntimeError].success(value = json.make_bool(true))
    if text_value.equal("false"):
        return Result[json.JsonValue, errors.RuntimeError].success(value = json.make_bool(false))
    let number = parse_decimal_long(text_value) else:
        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "attribute argument must be a string, integer, or boolean literal")
    return Result[json.JsonValue, errors.RuntimeError].success(value = json.make_int(number))


function parse_attribute_piece(piece: str) -> Result[json.JsonValue, errors.RuntimeError]:
    let text_value = piece.trim_ascii_whitespace()
    if text_value.len == 0:
        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "empty attribute entry")
    var name_end: ptr_uint = 0
    while name_end < text_value.len and text_value.byte_at(name_end) != 40:
        name_end += 1
    let attr_name = text_value.slice(0, name_end).trim_ascii_whitespace()
    if attr_name.len == 0:
        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "attribute name is empty")
    var attr_obj = json.make_object()
    var completed = false
    defer:
        if not completed:
            attr_obj.release()
    attr_obj.set_string("name", attr_name)
    var args_obj = json.make_object()
    var args_attached = false
    defer:
        if not args_attached:
            args_obj.release()
    if name_end < text_value.len:
        if text_value.byte_at(text_value.len - 1) != 41:
            return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "attribute argument list must end with ')'")
        var arg_start: ptr_uint = name_end + 1
        let arg_end = text_value.len - 1
        var index = arg_start
        var in_string = false
        var escaped = false
        var depth: int = 0
        while index <= arg_end:
            let at_end = index == arg_end
            var b: ubyte = 0
            if not at_end:
                b = text_value.byte_at(index)
            if not at_end:
                if in_string:
                    if escaped:
                        escaped = false
                    else if b == 92:
                        escaped = true
                    else if b == 34:
                        in_string = false
                else if b == 34:
                    in_string = true
                else if b == 40 or b == 91 or b == 123:
                    depth += 1
                else if b == 41 or b == 93 or b == 125:
                    depth -= 1
            if at_end or (b == 44 and not in_string and depth == 0):
                let raw_arg = text_value.slice(arg_start, index - arg_start).trim_ascii_whitespace()
                if raw_arg.len > 0:
                    var eq_index: ptr_uint = 0
                    while eq_index < raw_arg.len and raw_arg.byte_at(eq_index) != 61:
                        eq_index += 1
                    if eq_index >= raw_arg.len:
                        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "attribute argument requires name = value")
                    let arg_name = raw_arg.slice(0, eq_index).trim_ascii_whitespace()
                    let raw_value = raw_arg.slice(eq_index + 1, raw_arg.len - eq_index - 1).trim_ascii_whitespace()
                    if arg_name.len == 0:
                        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "attribute argument name is empty")
                    let parsed_value = try parse_attribute_value(raw_value)
                    args_obj.set(arg_name, parsed_value)
                arg_start = index + 1
            index += 1
        if in_string:
            return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "unterminated string in attribute arguments")
    attr_obj.set("arguments", args_obj)
    args_attached = true
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = attr_obj)


function parse_attribute_line(line: str) -> Result[json.JsonValue, errors.RuntimeError]:
    let text_value = line.trim_ascii_whitespace()
    if text_value.len < 4 or text_value.byte_at(0) != 64 or text_value.byte_at(1) != 91:
        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "malformed attribute line from compiler")
    if text_value.byte_at(text_value.len - 1) != 93:
        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "malformed attribute terminator from compiler")
    var result = json.make_array()
    var completed = false
    defer:
        if not completed:
            result.release()
    var start: ptr_uint = 2
    let limit = text_value.len - 1
    var index = start
    var in_string = false
    var escaped = false
    var depth: int = 0
    while index <= limit:
        let at_end = index == limit
        var b: ubyte = 0
        if not at_end:
            b = text_value.byte_at(index)
        if not at_end:
            if in_string:
                if escaped:
                    escaped = false
                else if b == 92:
                    escaped = true
                else if b == 34:
                    in_string = false
            else if b == 34:
                in_string = true
            else if b == 40 or b == 91 or b == 123:
                depth += 1
            else if b == 41 or b == 93 or b == 125:
                depth -= 1
        if at_end or (b == 44 and not in_string and depth == 0):
            let piece = text_value.slice(start, index - start).trim_ascii_whitespace()
            if piece.len > 0:
                let parsed_attr = try parse_attribute_piece(piece)
                result.push(parsed_attr)
            start = index + 1
        index += 1
    if in_string or depth != 0:
        return compile_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "malformed compiler attribute syntax")
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function field_kind_from_type_name(type_name: str) -> Option[str]:
    if type_name.equal("int"):
        return Option[str].some(value = "integer")
    if type_name.equal("bool"):
        return Option[str].some(value = "boolean")
    if type_name.equal("float") or type_name.equal("double"):
        return Option[str].some(value = "float")
    if type_name.equal("string.String") or type_name.equal("str") or type_name.equal("String") or type_name.equal("string"):
        return Option[str].some(value = "text")
    return Option[str].none()


function line_indent_width(line: str) -> ptr_uint:
    var index: ptr_uint = 0
    while index < line.len:
        let b = line.byte_at(index)
        if b != 32 and b != 9:
            break
        index += 1
    return index


function find_char(text_value: str, marker: ubyte) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < text_value.len:
        if text_value.byte_at(index) == marker:
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function source_object(source_path: str) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("path", source_path)
    return obj


public function parse_mtc_parse_output(
    text_value: str,
    source_path: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    var root = json.make_object()
    var components = json.make_array()
    var actions = json.make_array()
    root.set("components", components)
    root.set("resources", json.make_array())
    root.set("actions", actions)
    root.set_string("schema", "mtc.inspect.v1")
    root.set_string("analysis_path", source_path)
    var completed = false
    defer:
        if not completed:
            root.release()
    var pending_top = vec.Vec[json.JsonValue].create()
    var pending_field = vec.Vec[json.JsonValue].create()
    defer:
        release_pending(ref_of(pending_top))
        release_pending(ref_of(pending_field))
        pending_top.release()
        pending_field.release()
    var has_current_component = false
    var current_is_resource = false
    var current_component_index: ptr_uint = 0
    var in_function = false
    var line_start: ptr_uint = 0
    var text_index: ptr_uint = 0
    while text_index <= text_value.len:
        let at_end = text_index == text_value.len
        let at_newline = not at_end and text_value.byte_at(text_index) == 10
        if at_end or at_newline:
            let raw_line = text_value.slice(line_start, text_index - line_start)
            let indent = line_indent_width(raw_line)
            let trimmed = raw_line.trim_ascii_whitespace()
            if trimmed.len == 0:
                in_function = false
                release_pending(ref_of(pending_field))
            else if indent == 0:
                in_function = false
                release_pending(ref_of(pending_field))
                if trimmed.starts_with("@["):
                    let attrs = try parse_attribute_line(trimmed)
                    append_parsed_attrs(ref_of(pending_top), attrs)
                else if trimmed.starts_with("public attribute[") or trimmed.starts_with("import "):
                    pass
                else if trimmed.starts_with("public struct "):
                    let rest = trimmed.slice(14, trimmed.len - 14)
                    let colon_pos_opt = find_char(rest, 58)
                    let colon_pos = colon_pos_opt else:
                        release_pending(ref_of(pending_top))
                        return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "struct declaration is missing ':'")
                    let name_part = rest.slice(0, colon_pos).trim_ascii_whitespace()
                    if name_part.len == 0:
                        release_pending(ref_of(pending_top))
                        return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "struct declaration is missing a name")
                    var has_component_attr = pending_has_attr(ref_of(pending_top), "boba_component")
                    var has_resource_attr = pending_has_attr(ref_of(pending_top), "boba_resource")
                    if has_component_attr and has_resource_attr:
                        release_pending(ref_of(pending_top))
                        return compile_failure[json.JsonValue](
                            "BOBA_ATTRIBUTE_ARGUMENT",
                            "struct cannot declare both boba_component and boba_resource",
                        )
                    if has_component_attr:
                        var comp_obj = json.make_object()
                        comp_obj.set_string("name", name_part)
                        comp_obj.set("attributes", drain_attributes_array(ref_of(pending_top)))
                        comp_obj.set("fields", json.make_array())
                        comp_obj.set("source", source_object(source_path))
                        let comps_opt = unsafe: read(ptr_of(root)).get_array("components")
                        let comps_ptr = comps_opt else:
                            comp_obj.release()
                            return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "components array missing")
                        current_component_index = unsafe: read(comps_ptr).array_len()
                        unsafe: read(comps_ptr).push(comp_obj)
                        current_is_resource = false
                        has_current_component = true
                    else if has_resource_attr:
                        var res_obj = json.make_object()
                        res_obj.set_string("name", name_part)
                        res_obj.set("attributes", drain_attributes_array(ref_of(pending_top)))
                        res_obj.set("fields", json.make_array())
                        res_obj.set("source", source_object(source_path))
                        let resources_opt = unsafe: read(ptr_of(root)).get_array("resources")
                        let resources_ptr = resources_opt else:
                            res_obj.release()
                            return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "resources array missing")
                        current_component_index = unsafe: read(resources_ptr).array_len()
                        unsafe: read(resources_ptr).push(res_obj)
                        current_is_resource = true
                        has_current_component = true
                    else:
                        release_pending(ref_of(pending_top))
                        has_current_component = false
                else if trimmed.starts_with("public function "):
                    in_function = true
                    let rest = trimmed.slice(16, trimmed.len - 16)
                    let paren_opt = find_char(rest, 40)
                    let name_end = paren_opt else:
                        release_pending(ref_of(pending_top))
                        return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "function declaration missing '('")
                    let fn_name = rest.slice(0, name_end).trim_ascii_whitespace()
                    if pending_has_attr(ref_of(pending_top), "boba_action"):
                        var action_obj = json.make_object()
                        action_obj.set_string("name", fn_name)
                        action_obj.set("attributes", drain_attributes_array(ref_of(pending_top)))
                        let actions_opt = unsafe: read(ptr_of(root)).get_array("actions")
                        let actions_ptr = actions_opt else:
                            action_obj.release()
                            return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "actions array missing")
                        unsafe: read(actions_ptr).push(action_obj)
                    else:
                        release_pending(ref_of(pending_top))
                    has_current_component = false
                else:
                    release_pending(ref_of(pending_top))
                    has_current_component = false
            else:
                if in_function:
                    pass
                else if has_current_component:
                    if trimmed.starts_with("@["):
                        let attrs = try parse_attribute_line(trimmed)
                        append_parsed_attrs(ref_of(pending_field), attrs)
                    else:
                        let colon_opt = find_char(trimmed, 58)
                        match colon_opt:
                            Option.some as colon_index:
                                let field_name = trimmed.slice(0, colon_index.value).trim_ascii_whitespace()
                                let type_name = trimmed.slice(colon_index.value + 1, trimmed.len - colon_index.value - 1).trim_ascii_whitespace()
                                let mapped = field_kind_from_type_name(type_name) else:
                                    var message = string.String.create()
                                    defer: message.release()
                                    message.append("unsupported field type '")
                                    message.append(type_name)
                                    message.append("' for field '")
                                    message.append(field_name)
                                    message.append("'")
                                    return compile_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", message.as_str())
                                let array_name = if current_is_resource: "resources" else: "components"
                                let comps_opt = unsafe: read(ptr_of(root)).get_array(array_name)
                                let comps_ptr = comps_opt else:
                                    return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "declaration array missing")
                                let comp_ptr = unsafe: read(comps_ptr).array_get(current_component_index) else:
                                    return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "declaration lost")
                                let fields_opt = unsafe: read(comp_ptr).get_array("fields")
                                let fields_ptr = fields_opt else:
                                    return compile_failure[json.JsonValue]("BOBA_COMPILER_PARSE_FAILED", "component fields array missing")
                                var field_obj = json.make_object()
                                field_obj.set_string("name", field_name)
                                field_obj.set_string("kind", mapped)
                                field_obj.set("attributes", drain_attributes_array(ref_of(pending_field)))
                                field_obj.set("source", source_object(source_path))
                                unsafe: read(fields_ptr).push(field_obj)
                            Option.none:
                                pass
            if at_end:
                break
            line_start = text_index + 1
        text_index += 1
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = root)


function capture_compiler_output(entry_path: str, mode: str) -> Result[string.String, errors.RuntimeError]:
    var mtc_bin = compiler_bin_string()
    defer: mtc_bin.release()
    let command = array[str, 3](mtc_bin.as_str(), mode, entry_path)
    match process_mod.capture(command.as_span()):
        Result.failure as failure:
            var message = string.String.create()
            defer: message.release()
            message.append("compiler command failed: ")
            message.append(failure.error.message.as_str())
            failure.error.release()
            let failure_code = if mode.equal("inspect"): "BOBA_COMPILER_INSPECT_UNAVAILABLE" else: "BOBA_COMPILER_PARSE_FAILED"
            return compile_failure[string.String](failure_code, message.as_str())
        Result.success as payload:
            var captured = payload.value
            defer: captured.release()
            if captured.success():
                let stdout_opt = captured.stdout_text()
                match stdout_opt:
                    Option.some as view:
                        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(view.value))
                    Option.none:
                        return compile_failure[string.String]("BOBA_COMPILER_FAILED", "compiler output was not UTF-8")
            var message = string.String.create()
            defer: message.release()
            message.append("compiler command exited with status ")
            message.append(mode)
            message.append(" failed")
            match captured.stderr_text():
                Option.some as err_view:
                    var trimmed = err_view.value.trim_ascii_whitespace()
                    if trimmed.len > 240:
                        trimmed = trimmed.slice(0, 240)
                    if trimmed.len > 0:
                        message.append(": ")
                        message.append(trimmed)
                Option.none:
                    pass
            let failure_code = if mode.equal("inspect"): "BOBA_COMPILER_INSPECT_UNAVAILABLE" else: "BOBA_COMPILER_PARSE_FAILED"
            return compile_failure[string.String](failure_code, message.as_str())


public function capture_compiler_inspect(analysis_entry_path: str) -> Result[json.JsonValue, errors.RuntimeError]:
    let output = try capture_compiler_output(analysis_entry_path, "inspect")
    var text_value = output
    defer: text_value.release()
    match parse_inspect_wire(text_value.as_str()):
        Result.success as parsed:
            return Result[json.JsonValue, errors.RuntimeError].success(value = parsed.value)
        Result.failure as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure.error)


function attr_find(attrs: ptr[json.JsonValue], name: str) -> Option[ptr[json.JsonValue]]:
    if not unsafe: read(attrs).is_array():
        return Option[ptr[json.JsonValue]].none()
    var index: ptr_uint = 0
    while index < unsafe: read(attrs).array_len():
        let item = unsafe: read(attrs).array_get(index) else:
            break
        match unsafe: read(item).get_string("name"):
            Option.some as attr_name:
                if attr_name.value.equal(name):
                    return Option[ptr[json.JsonValue]].some(value = item)
            Option.none:
                pass
        index += 1
    return Option[ptr[json.JsonValue]].none()


function attr_arg_find(attr: ptr[json.JsonValue], arg_name: str) -> ptr[json.JsonValue]?:
    let args_opt = unsafe: read(attr).get_object("arguments")
    let args_ptr = args_opt else:
        return null
    return unsafe: read(args_ptr).get(arg_name)


function validate_attr_args(
    attr: ptr[json.JsonValue],
    attr_name: str,
    allowed: span[str],
) -> Option[errors.RuntimeError]:
    let args_opt = unsafe: read(attr).get_object("arguments")
    match args_opt:
        Option.none:
            return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                "BOBA_ATTRIBUTE_ARGUMENT",
                "attribute arguments must be an object",
            ))
        Option.some as args_payload:
            var args_ptr = args_payload.value
            var index: ptr_uint = 0
            while index < unsafe: read(args_ptr).object_len():
                let entry = unsafe: read(args_ptr).object_entries.get(index) else:
                    break
                let key = unsafe: read(entry).key.as_str()
                var found = false
                var aindex: ptr_uint = 0
                while aindex < allowed.len:
                    if unsafe: read(allowed.data + aindex).equal(key):
                        found = true
                        break
                    aindex += 1
                if not found:
                    var message = string.String.create()
                    message.append("unknown argument '")
                    message.append(key)
                    message.append("' for attribute '")
                    message.append(attr_name)
                    message.append("'")
                    return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                        code = string.String.from_str("BOBA_ATTRIBUTE_ARGUMENT"),
                        message = message,
                    ))
                index += 1
    return Option[errors.RuntimeError].none()


function read_attr_string(
    attr: ptr[json.JsonValue],
    arg_name: str,
    has_value: ref[bool],
    output: ref[string.String],
) -> Option[errors.RuntimeError]:
    read(has_value) = false
    let arg = attr_arg_find(attr, arg_name) else:
        return Option[errors.RuntimeError].none()
    match unsafe: read(arg).as_string():
        Option.some as parsed:
            read(has_value) = true
            output.clear()
            output.append(parsed.value)
            return Option[errors.RuntimeError].none()
        Option.none:
            var message = string.String.create()
            message.append("attribute argument '")
            message.append(arg_name)
            message.append("' must be a string")
            return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                code = string.String.from_str("BOBA_ATTRIBUTE_ARGUMENT"),
                message = message,
            ))


function read_attr_int(
    attr: ptr[json.JsonValue],
    arg_name: str,
    has_value: ref[bool],
    output: ref[long],
) -> Option[errors.RuntimeError]:
    read(has_value) = false
    let arg = attr_arg_find(attr, arg_name) else:
        return Option[errors.RuntimeError].none()
    match unsafe: read(arg).as_int():
        Option.some as parsed:
            read(has_value) = true
            read(output) = parsed.value
            return Option[errors.RuntimeError].none()
        Option.none:
            var message = string.String.create()
            message.append("attribute argument '")
            message.append(arg_name)
            message.append("' must be an integer")
            return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                code = string.String.from_str("BOBA_ATTRIBUTE_ARGUMENT"),
                message = message,
            ))


function read_attr_bool(
    attr: ptr[json.JsonValue],
    arg_name: str,
    has_value: ref[bool],
    output: ref[bool],
) -> Option[errors.RuntimeError]:
    read(has_value) = false
    let arg = attr_arg_find(attr, arg_name) else:
        return Option[errors.RuntimeError].none()
    match unsafe: read(arg).as_bool():
        Option.some as parsed:
            read(has_value) = true
            read(output) = parsed.value
            return Option[errors.RuntimeError].none()
        Option.none:
            var message = string.String.create()
            message.append("attribute argument '")
            message.append(arg_name)
            message.append("' must be a boolean")
            return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                code = string.String.from_str("BOBA_ATTRIBUTE_ARGUMENT"),
                message = message,
            ))


function toolchain_config_value(key: str, search_root: str) -> Option[string.String]:
    match env_mod.get(key):
        Option.some as configured:
            if configured.value.len > 0:
                return Option[string.String].some(value = string.String.from_str(configured.value))
        Option.none:
            pass
    var directory = string.String.create()
    if search_root.len > 0:
        directory.assign(search_root)
    else:
        match fs.current_directory():
            Result.success as cwd_payload:
                directory = cwd_payload.value
            Result.failure as failure:
                failure.error.release()
                directory.release()
                return Option[string.String].none()
    defer: directory.release()
    var steps: ptr_uint = 0
    while directory.len() > 0 and steps < 32:
        var candidate = path_ops.join(directory.as_str(), "toolchain.env")
        if fs.is_file(candidate.as_str()):
            match fs.read_text(candidate.as_str()):
                Result.success as payload:
                    var text_value = payload.value
                    defer: text_value.release()
                    var line_start: ptr_uint = 0
                    var index: ptr_uint = 0
                    while index <= text_value.len:
                        let at_end = index == text_value.len
                        let at_newline = not at_end and text_value.as_str().byte_at(index) == 10
                        if at_end or at_newline:
                            let line = text_value.as_str().slice(line_start, index - line_start).trim_ascii_whitespace()
                            if line.len > 0 and line.byte_at(0) != 35:
                                let eq_opt = find_char(line, 61)
                                match eq_opt:
                                    Option.some as eq_index:
                                        let name = line.slice(0, eq_index.value).trim_ascii_whitespace()
                                        if name.equal(key):
                                            var raw_value = line.slice(eq_index.value + 1, line.len - eq_index.value - 1).trim_ascii_whitespace()
                                            if raw_value.len >= 2 and (raw_value.byte_at(0) == 34 or raw_value.byte_at(0) == 39) and raw_value.byte_at(raw_value.len - 1) == raw_value.byte_at(0):
                                                raw_value = raw_value.slice(1, raw_value.len - 2)
                                            candidate.release()
                                            return Option[string.String].some(value = string.String.from_str(raw_value))
                                    Option.none:
                                        pass
                            if at_end:
                                break
                            line_start = index + 1
                        index += 1
                Result.failure as failure:
                    failure.error.release()
        candidate.release()
        let parent_view = path_ops.dirname(directory.as_str())
        if parent_view.len == 0 or parent_view.equal(directory.as_str()) or parent_view.equal("."):
            break
        var parent = string.String.from_str(parent_view)
        directory.release()
        directory = parent
        steps += 1
    return Option[string.String].none()


function detect_compiler_version() -> string.String:
    var mtc_bin = compiler_bin_string()
    defer: mtc_bin.release()
    let command = array[str, 2](mtc_bin.as_str(), "version")
    match process_mod.capture(command.as_span()):
        Result.success as payload:
            var captured = payload.value
            defer: captured.release()
            if captured.success():
                let stdout_opt = captured.stdout_text()
                match stdout_opt:
                    Option.some as view:
                        let trimmed = view.value.trim_ascii_whitespace()
                        if trimmed.starts_with("mtc "):
                            return string.String.from_str(trimmed.slice(4, trimmed.len - 4))
                        return string.String.from_str(trimmed)
                    Option.none:
                        pass
        Result.failure as failure:
            failure.error.release()
    return string.String.create()


function find_id_object(array_value: ptr[json.JsonValue], id: str) -> ptr[json.JsonValue]?:
    if not unsafe: read(array_value).is_array():
        return null
    var index: ptr_uint = 0
    while index < unsafe: read(array_value).array_len():
        let item = unsafe: read(array_value).array_get(index) else:
            break
        match unsafe: read(item).get_string("id"):
            Option.some as value:
                if value.value.equal(id):
                    return item
            Option.none:
                pass
        index += 1
    return null


function find_base_component(base: ptr[json.JsonValue]?, id: str) -> ptr[json.JsonValue]?:
    let base_ptr = base else:
        return null
    let comps_opt = unsafe: read(base_ptr).get_array("components")
    let comps_ptr = comps_opt else:
        return null
    return find_id_object(comps_ptr, id)


function find_base_field(component: ptr[json.JsonValue]?, id: str) -> ptr[json.JsonValue]?:
    let comp_ptr = component else:
        return null
    let fields_opt = unsafe: read(comp_ptr).get_array("fields")
    let fields_ptr = fields_opt else:
        return null
    return find_id_object(fields_ptr, id)


function copy_source(
    decl: ptr[json.JsonValue],
    fallback_path: str,
) -> json.JsonValue:
    # Source metadata is derived only from the current authoritative
    # declaration/source path. Previous descriptors never supply spans or
    # documentation comments (history-independent generation).
    var source = json.make_object()
    let decl_source_opt = unsafe: read(decl).get_object("source")
    match decl_source_opt:
        Option.some as decl_source:
            let keys = array[str, 6]("path", "line", "column", "end_line", "end_column", "doc")
            var index: ptr_uint = 0
            while index < 6:
                let key = keys[index]
                let value = unsafe: read(decl_source.value).get(key)
                if value != null:
                    source.set(key, unsafe: read(value).clone())
                index += 1
        Option.none:
            pass
    match unsafe: read(decl).get_string("doc"):
        Option.some as doc_value:
            if doc_value.value.len > 0:
                source.set_string("doc", doc_value.value)
        Option.none:
            pass
    if unsafe: read(ptr_of(source)).get("path") == null:
        source.set_string("path", fallback_path)
    if unsafe: read(ptr_of(source)).get("line") == null:
        source.set_int("line", 0)
    if unsafe: read(ptr_of(source)).get("column") == null:
        source.set_int("column", 0)
    if unsafe: read(ptr_of(source)).get("end_line") == null:
        source.set_int("end_line", 0)
    if unsafe: read(ptr_of(source)).get("end_column") == null:
        source.set_int("end_column", 0)
    return source


function copy_optional_string_array(
    source_obj: ptr[json.JsonValue],
    key: str,
    target: ref[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    let field = unsafe: read(source_obj).get(key)
    if field == null:
        return Result[bool, errors.RuntimeError].success(value = true)
    if not unsafe: read(field).is_array():
        return compile_failure[bool]("BOBA_COMPILER_SCHEMA", "component requires/conflicts must be arrays")
    target.set(key, unsafe: read(field).clone())
    return Result[bool, errors.RuntimeError].success(value = true)


function string_or_from_object(obj: ptr[json.JsonValue], key: str, fallback: str) -> string.String:
    match unsafe: read(obj).get_string(key):
        Option.some as value:
            return string.String.from_str(value.value)
        Option.none:
            return string.String.from_str(fallback)


function read_flag_attribute(
    attrs: ptr[json.JsonValue],
    attr_name: str,
    current: ref[bool],
) -> Option[errors.RuntimeError]:
    let attr_opt = attr_find(attrs, attr_name)
    match attr_opt:
        Option.some as flag_attr:
            let allowed = array[str, 1]("enabled")
            match validate_attr_args(flag_attr.value, attr_name, allowed.as_span()):
                Option.some as issue:
                    return Option[errors.RuntimeError].some(value = issue.value)
                Option.none:
                    pass
            var has_enabled = false
            match read_attr_bool(flag_attr.value, "enabled", ref_of(has_enabled), current):
                Option.some as issue:
                    return Option[errors.RuntimeError].some(value = issue.value)
                Option.none:
                    pass
            if not has_enabled:
                var message = string.String.create()
                message.append(attr_name)
                message.append(" requires enabled")
                return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                    code = string.String.from_str("BOBA_ATTRIBUTE_ARGUMENT"),
                    message = message,
                ))
        Option.none:
            pass
    return Option[errors.RuntimeError].none()


function descriptor_failure[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(error = errors.make_runtime_error(code, message))

function convert_resource_declarations(
    declarations: ptr[json.JsonValue],
    fallback_source_path: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    var out_resources = json.make_array()
    var completed = false
    defer:
        if not completed:
            out_resources.release()
    let decl_resources_opt = unsafe: read(declarations).get_array("resources")
    match decl_resources_opt:
        Option.none:
            completed = true
            return Result[json.JsonValue, errors.RuntimeError].success(value = out_resources)
        Option.some as dr:
            var rindex: ptr_uint = 0
            while rindex < unsafe: read(dr.value).array_len():
                let decl_res = unsafe: read(dr.value).array_get(rindex) else:
                    break
                if not unsafe: read(decl_res).is_object():
                    return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "resource declaration must be an object")
                let attrs_ptr = unsafe: read(decl_res).get_array("attributes") else:
                    rindex += 1
                    continue
                let res_attr_opt = attr_find(attrs_ptr, "boba_resource")
                let res_attr = res_attr_opt else:
                    rindex += 1
                    continue
                var allowed_res = array[str, 4]("id", "description", "label", "version")
                match validate_attr_args(res_attr, "boba_resource", allowed_res.as_span()):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                var res_id = string.String.create()
                defer: res_id.release()
                var has_id = false
                match read_attr_string(res_attr, "id", ref_of(has_id), ref_of(res_id)):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                if not has_id or res_id.len() == 0:
                    return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_MISSING", "resource declaration requires @[boba_resource(id = \"...\")]")
                var duplicate = false
                var check: ptr_uint = 0
                while check < out_resources.array_len():
                    let existing = out_resources.array_get(check) else:
                        break
                    match unsafe: read(existing).get_string("id"):
                        Option.some as existing_id:
                            if existing_id.value.equal(res_id.as_str()):
                                duplicate = true
                        Option.none:
                            pass
                    check += 1
                if duplicate:
                    return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_DUPLICATE", "duplicate resource type id")
                var res_name = string_or_from_object(decl_res, "name", "")
                defer: res_name.release()
                if res_name.len == 0:
                    return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "resource declaration lacks name")
                var res_label = string.String.create()
                defer: res_label.release()
                var has_label = false
                match read_attr_string(res_attr, "label", ref_of(has_label), ref_of(res_label)):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                if not has_label:
                    res_label.assign(res_name.as_str())
                var res_desc = string.String.create()
                defer: res_desc.release()
                var has_desc = false
                match read_attr_string(res_attr, "description", ref_of(has_desc), ref_of(res_desc)):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                var res_version: long = 1
                var has_version = false
                match read_attr_int(res_attr, "version", ref_of(has_version), ref_of(res_version)):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                if res_version < 1:
                    return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "resource version must be >= 1")
                var out_res = json.make_object()
                var res_pushed = false
                defer:
                    if not res_pushed:
                        out_res.release()
                out_res.set_string("id", res_id.as_str())
                out_res.set_string("name", res_name.as_str())
                out_res.set_string("label", res_label.as_str())
                out_res.set_string("description", res_desc.as_str())
                out_res.set_int("version", res_version)
                out_res.set("source", copy_source(decl_res, fallback_source_path))
                var out_fields = json.make_array()
                var fields_pushed = false
                defer:
                    if not fields_pushed:
                        out_fields.release()
                let decl_fields_opt = unsafe: read(decl_res).get_array("fields")
                match decl_fields_opt:
                    Option.some as df:
                        var findex: ptr_uint = 0
                        while findex < unsafe: read(df.value).array_len():
                            let decl_field = unsafe: read(df.value).array_get(findex) else:
                                break
                            let f_attrs_opt = unsafe: read(decl_field).get_array("attributes")
                            let f_attrs = f_attrs_opt else:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_MISSING", "resource field lacks attributes")
                            let field_attr_opt = attr_find(f_attrs, "boba_field")
                            let field_attr = field_attr_opt else:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_MISSING", "resource field lacks @[boba_field(id)]")
                            var allowed_field = array[str, 4]("id", "label", "description", "units")
                            match validate_attr_args(field_attr, "boba_field", allowed_field.as_span()):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var field_id = string.String.create()
                            defer: field_id.release()
                            var has_field_id = false
                            match read_attr_string(field_attr, "id", ref_of(has_field_id), ref_of(field_id)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_field_id or field_id.len() == 0:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_field requires non-empty id")
                            var duplicate_field = false
                            var check_f: ptr_uint = 0
                            while check_f < out_fields.array_len():
                                let ef = out_fields.array_get(check_f) else:
                                    break
                                match unsafe: read(ef).get_string("id"):
                                    Option.some as eid:
                                        if eid.value.equal(field_id.as_str()):
                                            duplicate_field = true
                                    Option.none:
                                        pass
                                check_f += 1
                            if duplicate_field:
                                return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_DUPLICATE", "duplicate resource field id")
                            var field_name = string_or_from_object(decl_field, "name", "")
                            defer: field_name.release()
                            if field_name.len == 0:
                                return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "resource field lacks name")
                            var field_kind = string.String.create()
                            defer: field_kind.release()
                            match unsafe: read(decl_field).get_string("kind"):
                                Option.some as kv:
                                    field_kind.append(kv.value)
                                Option.none:
                                    match unsafe: read(decl_field).get_string("type"):
                                        Option.some as tv:
                                            let mapped = field_kind_from_type_name(tv.value) else:
                                                return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "unsupported resource field type")
                                            field_kind.append(mapped)
                                        Option.none:
                                            return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "resource field lacks kind")
                            var reference_type_id = string.String.create()
                            defer: reference_type_id.release()
                            let ref_attr_opt = attr_find(f_attrs, "boba_resource_ref")
                            match ref_attr_opt:
                                Option.some as ref_attr:
                                    var allowed_ref = array[str, 1]("type_id")
                                    match validate_attr_args(ref_attr.value, "boba_resource_ref", allowed_ref.as_span()):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    var has_ref_type = false
                                    match read_attr_string(ref_attr.value, "type_id", ref_of(has_ref_type), ref_of(reference_type_id)):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    if not has_ref_type or reference_type_id.len() == 0:
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_resource_ref requires non-empty type")
                                    if not field_kind.as_str().equal("text"):
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_resource_ref applies only to text-typed ID fields")
                                    field_kind.release()
                                    field_kind = string.String.from_str("reference")
                                Option.none:
                                    pass
                            if not (field_kind.as_str().equal("boolean") or field_kind.as_str().equal("integer") or field_kind.as_str().equal("float") or field_kind.as_str().equal("text") or field_kind.as_str().equal("enum") or field_kind.as_str().equal("reference")):
                                return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "unsupported resource field kind")
                            var field_label = string.String.create()
                            defer: field_label.release()
                            var has_flabel = false
                            match read_attr_string(field_attr, "label", ref_of(has_flabel), ref_of(field_label)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_flabel:
                                field_label.assign(field_id.as_str())
                            var field_desc = string.String.create()
                            defer: field_desc.release()
                            var has_fdesc = false
                            match read_attr_string(field_attr, "description", ref_of(has_fdesc), ref_of(field_desc)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var field_units = string.String.create()
                            defer: field_units.release()
                            var has_funits = false
                            match read_attr_string(field_attr, "units", ref_of(has_funits), ref_of(field_units)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var field_editable = true
                            let editable_attr = attr_find(f_attrs, "boba_editable")
                            match editable_attr:
                                Option.some as ea:
                                    var allowed_ed = array[str, 1]("enabled")
                                    match validate_attr_args(ea.value, "boba_editable", allowed_ed.as_span()):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    var has_ed = false
                                    match read_attr_bool(ea.value, "enabled", ref_of(has_ed), ref_of(field_editable)):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    if not has_ed:
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_editable requires enabled")
                                Option.none:
                                    pass
                            var field_persistent = true
                            match read_flag_attribute(f_attrs, "boba_persistent", ref_of(field_persistent)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var field_transient = false
                            match read_flag_attribute(f_attrs, "boba_transient", ref_of(field_transient)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var field_sensitive = false
                            match read_flag_attribute(f_attrs, "boba_sensitive", ref_of(field_sensitive)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var out_field = json.make_object()
                            var field_pushed = false
                            defer:
                                if not field_pushed:
                                    out_field.release()
                            out_field.set_string("id", field_id.as_str())
                            out_field.set_string("name", field_name.as_str())
                            out_field.set_string("label", field_label.as_str())
                            out_field.set_string("description", field_desc.as_str())
                            if field_units.len() > 0:
                                out_field.set_string("units", field_units.as_str())
                            out_field.set_string("kind", field_kind.as_str())
                            if field_kind.as_str().equal("reference"):
                                out_field.set_string("reference_type", reference_type_id.as_str())
                            out_field.set_bool("editable", field_editable)
                            out_field.set_bool("persistent", field_persistent)
                            out_field.set_bool("transient", field_transient)
                            out_field.set_bool("sensitive", field_sensitive)
                            let range_attr = attr_find(f_attrs, "boba_range")
                            match range_attr:
                                Option.some as ra:
                                    var allowed_range = array[str, 2]("min", "max")
                                    match validate_attr_args(ra.value, "boba_range", allowed_range.as_span()):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    var has_min = false
                                    var has_max = false
                                    var min_value: long = 0
                                    var max_value: long = 0
                                    match read_attr_int(ra.value, "min", ref_of(has_min), ref_of(min_value)):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    match read_attr_int(ra.value, "max", ref_of(has_max), ref_of(max_value)):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    if not has_min or not has_max or min_value > max_value:
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_range requires valid min and max")
                                    if not (field_kind.as_str().equal("integer") or field_kind.as_str().equal("enum") or field_kind.as_str().equal("float")):
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_range applies only to numeric fields")
                                    out_field.set_int("min", min_value)
                                    out_field.set_int("max", max_value)
                                Option.none:
                                    pass
                            if field_kind.as_str().equal("enum"):
                                let decl_choices = unsafe: read(decl_field).get("choices")
                                if decl_choices != null:
                                    out_field.set("choices", unsafe: read(decl_choices).clone())
                            var default_value = json.make_null()
                            var default_has = false
                            let d_int = attr_find(f_attrs, "boba_default_int")
                            match d_int:
                                Option.some as da:
                                    var allowed_di = array[str, 1]("value")
                                    match validate_attr_args(da.value, "boba_default_int", allowed_di.as_span()):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    var has_dv = false
                                    var dv: long = 0
                                    match read_attr_int(da.value, "value", ref_of(has_dv), ref_of(dv)):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    if not has_dv or not field_kind.as_str().equal("integer"):
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "invalid integer default")
                                    default_value = json.make_int(dv)
                                    default_has = true
                                Option.none:
                                    pass
                            let d_bool = attr_find(f_attrs, "boba_default_bool")
                            match d_bool:
                                Option.some as da:
                                    var allowed_db = array[str, 1]("value")
                                    match validate_attr_args(da.value, "boba_default_bool", allowed_db.as_span()):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    var has_dv = false
                                    var dv = false
                                    match read_attr_bool(da.value, "value", ref_of(has_dv), ref_of(dv)):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    if not has_dv or not field_kind.as_str().equal("boolean"):
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "invalid boolean default")
                                    default_value = json.make_bool(dv)
                                    default_has = true
                                Option.none:
                                    pass
                            let d_text = attr_find(f_attrs, "boba_default_text")
                            match d_text:
                                Option.some as da:
                                    var allowed_dt = array[str, 1]("value")
                                    match validate_attr_args(da.value, "boba_default_text", allowed_dt.as_span()):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    var has_dv = false
                                    var dv = string.String.create()
                                    defer: dv.release()
                                    match read_attr_string(da.value, "value", ref_of(has_dv), ref_of(dv)):
                                        Option.some as issue:
                                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                        Option.none:
                                            pass
                                    if not has_dv:
                                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "invalid text default")
                                    if field_kind.as_str().equal("reference"):
                                        if dv.len == 0:
                                            return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "reference default must not be empty")
                                        var ref_default = json.make_object()
                                        ref_default.set_string("$asset", dv.as_str())
                                        default_value = ref_default
                                        default_has = true
                                    else if field_kind.as_str().equal("text"):
                                        default_value = json.make_string_copy(dv.as_str())
                                        default_has = true
                                    else:
                                        return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "text default does not match field kind")
                                Option.none:
                                    pass
                            if default_has:
                                out_field.set("default", default_value)
                            else:
                                default_value.release()
                            out_field.set("source", copy_source(decl_field, fallback_source_path))
                            out_fields.push(out_field)
                            field_pushed = true
                            findex += 1
                    Option.none:
                        pass
                out_res.set("fields", out_fields)
                fields_pushed = true
                out_resources.push(out_res)
                res_pushed = true
                rindex += 1
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = out_resources)


function descriptor_from_declarations_core(
    declarations: ptr[json.JsonValue],
    project_id: str,
    inspection_mode: str,
    base_descriptor: ptr[json.JsonValue]?,
    fallback_source_path: str,
    toolchain_root: str = "",
) -> Result[json.JsonValue, errors.RuntimeError]:
    if not unsafe: read(declarations).is_object():
        return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "declarations must be an object")
    var root = json.make_object()
    var completed = false
    defer:
        if not completed:
            root.release()
    root.set_string("format", "boba.descriptor.v1")
    root.set_string("project", project_id)
    var compiler_obj = json.make_object()
    var compiler_attached = false
    defer:
        if not compiler_attached:
            compiler_obj.release()
    var cfg_version = string.String.create()
    defer: cfg_version.release()
    var cfg_commit = string.String.create()
    defer: cfg_commit.release()
    var cfg_target = string.String.create()
    defer: cfg_target.release()
    let decl_compiler_opt = unsafe: read(declarations).get_object("compiler")
    match decl_compiler_opt:
        Option.some as decl_compiler:
            match unsafe: read(decl_compiler.value).get_string("version"):
                Option.some as value:
                    cfg_version.append(value.value)
                Option.none:
                    pass
            match unsafe: read(decl_compiler.value).get_string("commit"):
                Option.some as value:
                    cfg_commit.append(value.value)
                Option.none:
                    pass
            match unsafe: read(decl_compiler.value).get_string("target"):
                Option.some as value:
                    cfg_target.append(value.value)
                Option.none:
                    pass
        Option.none:
            pass
    if cfg_version.len() == 0:
        var detected_version = detect_compiler_version()
        defer: detected_version.release()
        cfg_version.append(detected_version.as_str())
    if cfg_commit.len() == 0:
        match toolchain_config_value("MT_LANG_COMMIT", toolchain_root):
            Option.some as value:
                cfg_commit.append(value.value.as_str())
                value.value.release()
            Option.none:
                pass
    if cfg_target.len() == 0:
        match toolchain_config_value("MT_LANG_TARGET", toolchain_root):
            Option.some as value:
                cfg_target.append(value.value.as_str())
                value.value.release()
            Option.none:
                cfg_target.append("linux-x86_64")
    compiler_obj.set_string("version", cfg_version.as_str())
    compiler_obj.set_string("commit", cfg_commit.as_str())
    compiler_obj.set_string("target", cfg_target.as_str())
    compiler_obj.set_string("inspection", inspection_mode)
    root.set("compiler", compiler_obj)
    compiler_attached = true
    var generator_obj = json.make_object()
    var generator_attached = false
    defer:
        if not generator_attached:
            generator_obj.release()
    generator_obj.set_string("version", "1")
    root.set("generator", generator_obj)
    generator_attached = true
    var out_components = json.make_array()
    var components_attached = false
    defer:
        if not components_attached:
            out_components.release()
    let decl_components = unsafe: read(declarations).get_array("components") else:
        return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "declarations require components array")
    var cindex: ptr_uint = 0
    while cindex < unsafe: read(decl_components).array_len():
        let decl_comp = unsafe: read(decl_components).array_get(cindex) else:
            break
        if not unsafe: read(decl_comp).is_object():
            return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "component declaration must be an object")
        let attrs_ptr = unsafe: read(decl_comp).get_array("attributes") else:
            cindex += 1
            continue
        let comp_attr_opt = attr_find(attrs_ptr, "boba_component")
        let comp_attr = comp_attr_opt else:
            cindex += 1
            continue
        var allowed_comp = array[str, 5]("id", "description", "label", "version", "custom_validation")
        match validate_attr_args(comp_attr, "boba_component", allowed_comp.as_span()):
            Option.some as issue:
                return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        var comp_id = string.String.create()
        defer: comp_id.release()
        var has_id = false
        match read_attr_string(comp_attr, "id", ref_of(has_id), ref_of(comp_id)):
            Option.some as issue:
                return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        if not has_id or comp_id.len() == 0:
            var message = string.String.create()
            defer: message.release()
            message.append("component declaration requires @[boba_component(id = \"...\")]")
            return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_MISSING", message.as_str())
        var duplicate_comp = false
        var existing_c: ptr_uint = 0
        while existing_c < out_components.array_len():
            let existing_comp = out_components.array_get(existing_c) else:
                break
            match unsafe: read(existing_comp).get_string("id"):
                Option.some as existing_id:
                    if existing_id.value.equal(comp_id.as_str()):
                        duplicate_comp = true
                Option.none:
                    pass
            existing_c += 1
        if duplicate_comp:
            var message = string.String.create()
            defer: message.release()
            message.append("duplicate component id '")
            message.append(comp_id.as_str())
            message.append("'")
            return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_DUPLICATE", message.as_str())
        let base_comp = find_base_component(base_descriptor, comp_id.as_str())
        var comp_name = string_or_from_object(decl_comp, "name", "")
        defer: comp_name.release()
        if comp_name.len() == 0:
            return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "component declaration lacks name")
        var comp_label = string.String.create()
        defer: comp_label.release()
        var has_label = false
        match read_attr_string(comp_attr, "label", ref_of(has_label), ref_of(comp_label)):
            Option.some as issue:
                return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        if not has_label:
            comp_label.assign(comp_name.as_str())
        var comp_description = string.String.create()
        defer: comp_description.release()
        var has_desc = false
        match read_attr_string(comp_attr, "description", ref_of(has_desc), ref_of(comp_description)):
            Option.some as issue:
                return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        var comp_version: long = 1
        var has_version = false
        match read_attr_int(comp_attr, "version", ref_of(has_version), ref_of(comp_version)):
            Option.some as issue:
                return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        if comp_version < 1:
            return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "component version must be >= 1")
        var comp_custom = false
        var has_custom = false
        match read_attr_bool(comp_attr, "custom_validation", ref_of(has_custom), ref_of(comp_custom)):
            Option.some as issue:
                return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        var out_component = json.make_object()
        var comp_pushed = false
        defer:
            if not comp_pushed:
                out_component.release()
        out_component.set_string("id", comp_id.as_str())
        out_component.set_string("name", comp_name.as_str())
        out_component.set_string("label", comp_label.as_str())
        out_component.set_string("description", comp_description.as_str())
        out_component.set_int("version", comp_version)
        out_component.set_bool("custom_validation", comp_custom)
        let req_copy = try copy_optional_string_array(decl_comp, "requires", ref_of(out_component))
        let _ = req_copy
        let conf_copy = try copy_optional_string_array(decl_comp, "conflicts", ref_of(out_component))
        let _ = conf_copy
        out_component.set("source", copy_source(decl_comp, fallback_source_path))
        var out_fields = json.make_array()
        var fields_attached = false
        defer:
            if not fields_attached:
                out_fields.release()
        let decl_fields_opt = unsafe: read(decl_comp).get_array("fields")
        match decl_fields_opt:
            Option.some as decl_fields:
                var findex: ptr_uint = 0
                while findex < unsafe: read(decl_fields.value).array_len():
                    let decl_field = unsafe: read(decl_fields.value).array_get(findex) else:
                        break
                    if not unsafe: read(decl_field).is_object():
                        return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "field declaration must be an object")
                    let f_attrs_opt = unsafe: read(decl_field).get_array("attributes")
                    let f_attrs = f_attrs_opt else:
                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_MISSING", "component field lacks attributes")
                    let field_attr_opt = attr_find(f_attrs, "boba_field")
                    let field_attr = field_attr_opt else:
                        var message = string.String.create()
                        defer: message.release()
                        message.append("field '")
                        match unsafe: read(decl_field).get_string("name"):
                            Option.some as fnv:
                                message.append(fnv.value)
                            Option.none:
                                pass
                        message.append("' lacks @[boba_field(id = \"...\")]")
                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_MISSING", message.as_str())
                    var allowed_field = array[str, 4]("id", "label", "description", "units")
                    match validate_attr_args(field_attr, "boba_field", allowed_field.as_span()):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    var field_id = string.String.create()
                    defer: field_id.release()
                    var has_field_id = false
                    match read_attr_string(field_attr, "id", ref_of(has_field_id), ref_of(field_id)):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    if not has_field_id or field_id.len() == 0:
                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_field requires non-empty id")
                    var duplicate_field = false
                    var existing_f: ptr_uint = 0
                    while existing_f < out_fields.array_len():
                        let ef = out_fields.array_get(existing_f) else:
                            break
                        match unsafe: read(ef).get_string("id"):
                            Option.some as existing_fid:
                                if existing_fid.value.equal(field_id.as_str()):
                                    duplicate_field = true
                            Option.none:
                                pass
                        existing_f += 1
                    if duplicate_field:
                        var message = string.String.create()
                        defer: message.release()
                        message.append("duplicate field id '")
                        message.append(field_id.as_str())
                        message.append("'")
                        return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_DUPLICATE", message.as_str())
                    var field_name = string_or_from_object(decl_field, "name", "")
                    defer: field_name.release()
                    if field_name.len() == 0:
                        return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "field declaration lacks name")
                    var field_kind = string.String.create()
                    defer: field_kind.release()
                    match unsafe: read(decl_field).get_string("kind"):
                        Option.some as kind_value:
                            field_kind.append(kind_value.value)
                        Option.none:
                            match unsafe: read(decl_field).get_string("type"):
                                Option.some as type_value:
                                    let mapped = field_kind_from_type_name(type_value.value) else:
                                        return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "unsupported field type")
                                    field_kind.append(mapped)
                                Option.none:
                                    return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "field declaration lacks kind")
                    var reference_type_id = string.String.create()
                    defer: reference_type_id.release()
                    let ref_attr_opt = attr_find(f_attrs, "boba_resource_ref")
                    match ref_attr_opt:
                        Option.some as ref_attr:
                            var allowed_ref = array[str, 1]("type_id")
                            match validate_attr_args(ref_attr.value, "boba_resource_ref", allowed_ref.as_span()):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var has_ref_type = false
                            match read_attr_string(ref_attr.value, "type_id", ref_of(has_ref_type), ref_of(reference_type_id)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_ref_type or reference_type_id.len() == 0:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_resource_ref requires non-empty type")
                            if not field_kind.as_str().equal("text"):
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_resource_ref applies only to text-typed ID fields")
                            field_kind.release()
                            field_kind = string.String.from_str("reference")
                        Option.none:
                            pass
                    if not (field_kind.as_str().equal("boolean") or field_kind.as_str().equal("integer") or field_kind.as_str().equal("float") or field_kind.as_str().equal("text") or field_kind.as_str().equal("enum") or field_kind.as_str().equal("reference")):
                        var message = string.String.create()
                        defer: message.release()
                        message.append("incompatible field type '")
                        message.append(field_kind.as_str())
                        message.append("' for field '")
                        message.append(field_id.as_str())
                        message.append("'")
                        return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", message.as_str())
                    let base_field = find_base_field(base_comp, field_id.as_str())
                    if base_field != null:
                        match unsafe: read(base_field).get_string("kind"):
                            Option.some as base_kind:
                                if not base_kind.value.equal(field_kind.as_str()):
                                    var message = string.String.create()
                                    defer: message.release()
                                    message.append("field '")
                                    message.append(field_id.as_str())
                                    message.append("' changed kind from '")
                                    message.append(base_kind.value)
                                    message.append("' to '")
                                    message.append(field_kind.as_str())
                                    message.append("'; migration is required")
                                    return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", message.as_str())
                            Option.none:
                                pass
                    var field_label = string.String.create()
                    defer: field_label.release()
                    var has_flabel = false
                    match read_attr_string(field_attr, "label", ref_of(has_flabel), ref_of(field_label)):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    if not has_flabel:
                        field_label.assign(field_id.as_str())
                    var field_desc = string.String.create()
                    defer: field_desc.release()
                    var has_fdesc = false
                    match read_attr_string(field_attr, "description", ref_of(has_fdesc), ref_of(field_desc)):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    var field_units = string.String.create()
                    defer: field_units.release()
                    var has_funits = false
                    match read_attr_string(field_attr, "units", ref_of(has_funits), ref_of(field_units)):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    var field_editable = true
                    let editable_attr = attr_find(f_attrs, "boba_editable")
                    match editable_attr:
                        Option.some as ea:
                            var allowed_ed = array[str, 1]("enabled")
                            match validate_attr_args(ea.value, "boba_editable", allowed_ed.as_span()):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var has_ed = false
                            match read_attr_bool(ea.value, "enabled", ref_of(has_ed), ref_of(field_editable)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_ed:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_editable requires enabled")
                        Option.none:
                            pass
                    var field_persistent = true
                    match read_flag_attribute(f_attrs, "boba_persistent", ref_of(field_persistent)):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    var field_transient = false
                    match read_flag_attribute(f_attrs, "boba_transient", ref_of(field_transient)):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    var field_sensitive = false
                    match read_flag_attribute(f_attrs, "boba_sensitive", ref_of(field_sensitive)):
                        Option.some as issue:
                            return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                        Option.none:
                            pass
                    var out_field = json.make_object()
                    var field_pushed = false
                    defer:
                        if not field_pushed:
                            out_field.release()
                    out_field.set_string("id", field_id.as_str())
                    out_field.set_string("name", field_name.as_str())
                    out_field.set_string("label", field_label.as_str())
                    out_field.set_string("description", field_desc.as_str())
                    if field_units.len() > 0:
                        out_field.set_string("units", field_units.as_str())
                    out_field.set_string("kind", field_kind.as_str())
                    if field_kind.as_str().equal("reference"):
                        out_field.set_string("reference_type", reference_type_id.as_str())
                    out_field.set_bool("editable", field_editable)
                    out_field.set_bool("persistent", field_persistent)
                    out_field.set_bool("transient", field_transient)
                    out_field.set_bool("sensitive", field_sensitive)
                    let range_attr = attr_find(f_attrs, "boba_range")
                    match range_attr:
                        Option.some as ra:
                            var allowed_range = array[str, 2]("min", "max")
                            match validate_attr_args(ra.value, "boba_range", allowed_range.as_span()):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var has_min = false
                            var has_max = false
                            var min_value: long = 0
                            var max_value: long = 0
                            match read_attr_int(ra.value, "min", ref_of(has_min), ref_of(min_value)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            match read_attr_int(ra.value, "max", ref_of(has_max), ref_of(max_value)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_min or not has_max:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_range requires min and max")
                            if min_value > max_value:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_range min cannot exceed max")
                            if not (field_kind.as_str().equal("integer") or field_kind.as_str().equal("enum") or field_kind.as_str().equal("float")):
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_range applies only to numeric fields")
                            out_field.set_int("min", min_value)
                            out_field.set_int("max", max_value)
                        Option.none:
                            pass
                    if field_kind.as_str().equal("enum"):
                        let decl_choices = unsafe: read(decl_field).get("choices")
                        if decl_choices != null:
                            out_field.set("choices", unsafe: read(decl_choices).clone())
                    var default_count = 0
                    var default_value = json.make_null()
                    var default_has = false
                    let d_int = attr_find(f_attrs, "boba_default_int")
                    match d_int:
                        Option.some as da:
                            var allowed_di = array[str, 1]("value")
                            match validate_attr_args(da.value, "boba_default_int", allowed_di.as_span()):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var has_dv = false
                            var dv: long = 0
                            match read_attr_int(da.value, "value", ref_of(has_dv), ref_of(dv)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_dv:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_default_int requires value")
                            if not field_kind.as_str().equal("integer"):
                                return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "integer default does not match field kind")
                            default_value.release()
                            default_value = json.make_int(dv)
                            default_has = true
                            default_count += 1
                        Option.none:
                            pass
                    let d_bool = attr_find(f_attrs, "boba_default_bool")
                    match d_bool:
                        Option.some as da:
                            var allowed_db = array[str, 1]("value")
                            match validate_attr_args(da.value, "boba_default_bool", allowed_db.as_span()):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var has_dv = false
                            var dv = false
                            match read_attr_bool(da.value, "value", ref_of(has_dv), ref_of(dv)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_dv:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_default_bool requires value")
                            if not field_kind.as_str().equal("boolean"):
                                return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "boolean default does not match field kind")
                            default_value.release()
                            default_value = json.make_bool(dv)
                            default_has = true
                            default_count += 1
                        Option.none:
                            pass
                    let d_text = attr_find(f_attrs, "boba_default_text")
                    match d_text:
                        Option.some as da:
                            var allowed_dt = array[str, 1]("value")
                            match validate_attr_args(da.value, "boba_default_text", allowed_dt.as_span()):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            var has_dv = false
                            var dv = string.String.create()
                            defer: dv.release()
                            match read_attr_string(da.value, "value", ref_of(has_dv), ref_of(dv)):
                                Option.some as issue:
                                    return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                                Option.none:
                                    pass
                            if not has_dv:
                                return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_default_text requires value")
                            if field_kind.as_str().equal("reference"):
                                if dv.len == 0:
                                    return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "reference default must not be empty")
                                var ref_default = json.make_object()
                                ref_default.set_string("$asset", dv.as_str())
                                default_value.release()
                                default_value = ref_default
                                default_has = true
                                default_count += 1
                            else:
                                if not field_kind.as_str().equal("text"):
                                    return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "text default does not match field kind")
                                default_value.release()
                                default_value = json.make_string_copy(dv.as_str())
                                default_has = true
                                default_count += 1
                        Option.none:
                            pass
                    if default_count > 1:
                        default_value.release()
                        return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "field declares multiple defaults")
                    if default_has:
                        out_field.set("default", default_value)
                    else:
                        default_value.release()
                    out_field.set("source", copy_source(decl_field, fallback_source_path))
                    out_fields.push(out_field)
                    field_pushed = true
                    findex += 1
            Option.none:
                pass
        out_component.set("fields", out_fields)
        fields_attached = true
        if base_comp != null:
            let base_fields_opt = unsafe: read(base_comp).get_array("fields")
            match base_fields_opt:
                Option.some as base_fields:
                    var bfi: ptr_uint = 0
                    while bfi < unsafe: read(base_fields.value).array_len():
                        let bf = unsafe: read(base_fields.value).array_get(bfi) else:
                            break
                        let old_id = match unsafe: read(bf).get_string("id"):
                            Option.some as v: v.value
                            Option.none: ""
                        let old_name = match unsafe: read(bf).get_string("name"):
                            Option.some as v: v.value
                            Option.none: ""
                        var id_still = false
                        var replacement_id = ""
                        var nfi: ptr_uint = 0
                        while nfi < out_fields.array_len():
                            let nf = out_fields.array_get(nfi) else:
                                break
                            let new_id = match unsafe: read(nf).get_string("id"):
                                Option.some as v: v.value
                                Option.none: ""
                            let new_name = match unsafe: read(nf).get_string("name"):
                                Option.some as v: v.value
                                Option.none: ""
                            if new_id.equal(old_id):
                                id_still = true
                            if old_id.len > 0 and old_name.len > 0 and new_name.equal(old_name) and not new_id.equal(old_id) and new_id.len > 0:
                                replacement_id = new_id
                            nfi += 1
                        if not id_still and replacement_id.len > 0:
                            var message = string.String.create()
                            defer: message.release()
                            message.append("field '")
                            message.append(comp_name.as_str())
                            message.append(".")
                            message.append(old_name)
                            message.append("' changed stable id from '")
                            message.append(old_id)
                            message.append("' to '")
                            message.append(replacement_id)
                            message.append("'; provide a migration")
                            return descriptor_failure[json.JsonValue]("BOBA_STABLE_ID_CHANGED", message.as_str())
                        bfi += 1
                Option.none:
                    pass
        out_components.push(out_component)
        comp_pushed = true
        cindex += 1
    root.set("components", out_components)
    components_attached = true
    var out_actions = json.make_array()
    var actions_attached = false
    defer:
        if not actions_attached:
            out_actions.release()
    let decl_actions_opt = unsafe: read(declarations).get_array("actions")
    match decl_actions_opt:
        Option.some as decl_actions:
            var aindex: ptr_uint = 0
            while aindex < unsafe: read(decl_actions.value).array_len():
                let decl_action = unsafe: read(decl_actions.value).array_get(aindex) else:
                    break
                let attrs_ptr = unsafe: read(decl_action).get_array("attributes") else:
                    aindex += 1
                    continue
                let action_attr_opt = attr_find(attrs_ptr, "boba_action")
                let action_attr = action_attr_opt else:
                    aindex += 1
                    continue
                var allowed_action = array[str, 3]("id", "label", "description")
                match validate_attr_args(action_attr, "boba_action", allowed_action.as_span()):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                var action_id = string.String.create()
                defer: action_id.release()
                var has_action_id = false
                match read_attr_string(action_attr, "id", ref_of(has_action_id), ref_of(action_id)):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                if not has_action_id or action_id.len() == 0:
                    return descriptor_failure[json.JsonValue]("BOBA_ATTRIBUTE_ARGUMENT", "boba_action requires non-empty id")
                var duplicate_action = false
                var check_a: ptr_uint = 0
                while check_a < out_actions.array_len():
                    let existing_a = out_actions.array_get(check_a) else:
                        break
                    match unsafe: read(existing_a).get_string("id"):
                        Option.some as aid:
                            if aid.value.equal(action_id.as_str()):
                                duplicate_action = true
                        Option.none:
                            pass
                    check_a += 1
                if duplicate_action:
                    return descriptor_failure[json.JsonValue]("BOBA_SCHEMA_DUPLICATE", "duplicate action id")
                var action_label = string.String.create()
                defer: action_label.release()
                var has_alabel = false
                match read_attr_string(action_attr, "label", ref_of(has_alabel), ref_of(action_label)):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                if not has_alabel:
                    action_label.append(action_id.as_str())
                var action_desc = string.String.create()
                defer: action_desc.release()
                var has_adesc = false
                match read_attr_string(action_attr, "description", ref_of(has_adesc), ref_of(action_desc)):
                    Option.some as issue:
                        return Result[json.JsonValue, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                var action_obj = json.make_object()
                action_obj.set_string("id", action_id.as_str())
                action_obj.set_string("label", action_label.as_str())
                action_obj.set_string("description", action_desc.as_str())
                out_actions.push(action_obj)
                aindex += 1
        Option.none:
            pass
    if out_actions.array_len() > 0:
        root.set("actions", out_actions)
        actions_attached = true
    else:
        out_actions.release()
        actions_attached = true
    var converted_resources = try convert_resource_declarations(declarations, fallback_source_path)
    if converted_resources.array_len() > 0:
        root.set("resources", converted_resources)
    else:
        converted_resources.release()
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = root)



function convert_inspect_attributes(
    attrs_ptr: ptr[json.JsonValue],
    label: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    var output = json.make_array()
    var attached = false
    defer:
        if not attached:
            output.release()
    var index: ptr_uint = 0
    while index < unsafe: read(attrs_ptr).array_len():
        let attr_ptr = unsafe: read(attrs_ptr).array_get(index) else:
            break
        if not unsafe: read(attr_ptr).is_object():
            return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", label + ": attribute must be an object")
        let attr_name = unsafe: read(attr_ptr).get_string("name") else:
            return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", label + ": attribute lacks name")
        var legacy_attr = json.make_object()
        var attr_attached = false
        defer:
            if not attr_attached:
                legacy_attr.release()
        legacy_attr.set_string("name", attr_name)
        var args_out = json.make_object()
        var args_attached = false
        defer:
            if not args_attached:
                args_out.release()
        let args_ptr = unsafe: read(attr_ptr).get_array("arguments") else:
            return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", label + ": attribute lacks arguments array")
        var ai: ptr_uint = 0
        while ai < unsafe: read(args_ptr).array_len():
            let arg_ptr = unsafe: read(args_ptr).array_get(ai) else:
                break
            if not unsafe: read(arg_ptr).is_object():
                return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", label + ": attribute argument must be an object")
            let arg_name = unsafe: read(arg_ptr).get_string("name") else:
                return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", label + ": attribute argument lacks name")
            let value_ptr = unsafe: read(arg_ptr).get("value") else:
                return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", label + ": attribute argument lacks value")
            if args_out.get(arg_name) != null:
                var message = string.String.create()
                message.append(label)
                message.append(": duplicate argument '")
                message.append(arg_name)
                message.append("' for attribute '")
                message.append(attr_name)
                message.append("'")
                return Result[json.JsonValue, errors.RuntimeError].failure(error = inspect_owned_failure(message))
            args_out.set(arg_name, unsafe: read(value_ptr).clone())
            ai += 1
        legacy_attr.set("arguments", args_out)
        args_attached = true
        output.push(legacy_attr)
        attr_attached = true
        index += 1
    attached = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = output)


function convert_inspect_source(
    decl_ptr: ptr[json.JsonValue],
    module_path: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    var output = json.make_object()
    var attached = false
    defer:
        if not attached:
            output.release()
    output.set_string("path", module_path)
    output.set_int("line", 0)
    output.set_int("column", 0)
    output.set_int("end_line", 0)
    output.set_int("end_column", 0)
    let range_ptr = unsafe: read(decl_ptr).get_object("range") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "declaration lacks source range")
    let start_ptr = unsafe: read(range_ptr).get_object("start") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "source range lacks start")
    let end_ptr = unsafe: read(range_ptr).get_object("end") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "source range lacks end")
    let start_line = unsafe: read(start_ptr).get_int("line") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "source range start lacks line")
    let start_col = unsafe: read(start_ptr).get_int("column") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "source range start lacks column")
    let end_line = unsafe: read(end_ptr).get_int("line") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "source range end lacks line")
    let end_col = unsafe: read(end_ptr).get_int("column") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "source range end lacks column")
    if start_line > 0 and start_col > 0:
        output.set_int("line", start_line)
        output.set_int("column", start_col)
    if end_line > 0 and end_col > 0:
        output.set_int("end_line", end_line)
        output.set_int("end_column", end_col)
    match unsafe: read(decl_ptr).get_string("doc"):
        Option.some as doc_value:
            if doc_value.value.len > 0:
                output.set_string("doc", doc_value.value)
        Option.none:
            pass
    attached = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = output)


function convert_inspect_type_name(
    type_ptr: ptr[json.JsonValue],
) -> Result[string.String, errors.RuntimeError]:
    if not unsafe: read(type_ptr).is_object():
        return compile_failure[string.String]("BOBA_SCHEMA_FIELD", "field type must be an object")
    let kind = unsafe: read(type_ptr).get_string("kind") else:
        return compile_failure[string.String]("BOBA_SCHEMA_FIELD", "field type lacks kind")
    let name = unsafe: read(type_ptr).get_string("name") else:
        return compile_failure[string.String]("BOBA_SCHEMA_FIELD", "field type lacks name")
    if kind.equal("primitive") or kind.equal("str"):
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(name))
    if kind.equal("named"):
        if name.equal("String"):
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str("string.String"))
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(name))
    var message = string.String.create()
    message.append("unsupported field type kind '")
    message.append(kind)
    message.append("'")
    return Result[string.String, errors.RuntimeError].failure(error = errors.RuntimeError(
        code = string.String.from_str("BOBA_SCHEMA_FIELD"),
        message = message,
    ))


function convert_inspect_field(
    field_ptr: ptr[json.JsonValue],
    module_path: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    if not unsafe: read(field_ptr).is_object():
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "field must be an object")
    let name = unsafe: read(field_ptr).get_string("name") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "field lacks name")
    let type_ptr = unsafe: read(field_ptr).get_object("type") else:
        return compile_failure[json.JsonValue]("BOBA_SCHEMA_FIELD", "field lacks type object")
    var type_name = try convert_inspect_type_name(type_ptr)
    defer: type_name.release()
    let attrs_ptr = unsafe: read(field_ptr).get_array("attributes") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "field lacks attributes array")
    var attrs = try convert_inspect_attributes(attrs_ptr, "field")
    defer: attrs.release()
    var source = try convert_inspect_source(field_ptr, module_path)
    defer: source.release()
    var output = json.make_object()
    output.set_string("name", name)
    output.set_string("type", type_name.as_str())
    output.set("attributes", attrs.clone())
    output.set("source", source.clone())
    return Result[json.JsonValue, errors.RuntimeError].success(value = output)


function legacy_attrs_has(attrs_ptr: ptr[json.JsonValue], attr_name: str) -> bool:
    var index: ptr_uint = 0
    while index < unsafe: read(attrs_ptr).array_len():
        let item = unsafe: read(attrs_ptr).array_get(index) else:
            break
        match unsafe: read(item).get_string("name"):
            Option.some as item_name:
                if item_name.value.equal(attr_name):
                    return true
            Option.none:
                pass
        index += 1
    return false


function convert_inspect_struct_decl(
    decl_ptr: ptr[json.JsonValue],
    module_path: str,
    out_components: ptr[json.JsonValue],
    out_resources: ptr[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    let name = unsafe: read(decl_ptr).get_string("name") else:
        return compile_failure[bool]("BOBA_COMPILER_SCHEMA", "struct lacks name")
    let attrs_ptr = unsafe: read(decl_ptr).get_array("attributes") else:
        return compile_failure[bool]("BOBA_COMPILER_SCHEMA", "struct lacks attributes array")
    var attrs = try convert_inspect_attributes(attrs_ptr, "struct")
    defer: attrs.release()
    let has_component = legacy_attrs_has(ptr_of(attrs), "boba_component")
    let has_resource = legacy_attrs_has(ptr_of(attrs), "boba_resource")
    if has_component and has_resource:
        return compile_failure[bool](
            "BOBA_ATTRIBUTE_ARGUMENT",
            "struct cannot declare both boba_component and boba_resource",
        )
    if not has_component and not has_resource:
        return Result[bool, errors.RuntimeError].success(value = false)
    let fields_ptr = unsafe: read(decl_ptr).get_array("fields") else:
        return compile_failure[bool]("BOBA_COMPILER_SCHEMA", "struct lacks fields array")
    var fields_out = json.make_array()
    var fields_attached = false
    defer:
        if not fields_attached:
            fields_out.release()
    var fi: ptr_uint = 0
    while fi < unsafe: read(fields_ptr).array_len():
        let field_ptr = unsafe: read(fields_ptr).array_get(fi) else:
            break
        let converted_field = try convert_inspect_field(field_ptr, module_path)
        fields_out.push(converted_field)
        fi += 1
    var source = try convert_inspect_source(decl_ptr, module_path)
    defer: source.release()
    var decl_obj = json.make_object()
    var decl_attached = false
    defer:
        if not decl_attached:
            decl_obj.release()
    decl_obj.set_string("name", name)
    decl_obj.set("attributes", attrs.clone())
    decl_obj.set("fields", fields_out)
    fields_attached = true
    decl_obj.set("source", source.clone())
    if has_component:
        out_components.push(decl_obj)
    else:
        out_resources.push(decl_obj)
    decl_attached = true
    return Result[bool, errors.RuntimeError].success(value = true)


function convert_inspect_function_decl(
    decl_ptr: ptr[json.JsonValue],
    module_path: str,
    out_actions: ptr[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    let name = unsafe: read(decl_ptr).get_string("name") else:
        return compile_failure[bool]("BOBA_COMPILER_SCHEMA", "function lacks name")
    let attrs_ptr = unsafe: read(decl_ptr).get_array("attributes") else:
        return compile_failure[bool]("BOBA_COMPILER_SCHEMA", "function lacks attributes array")
    var attrs = try convert_inspect_attributes(attrs_ptr, "function")
    defer: attrs.release()
    if not legacy_attrs_has(ptr_of(attrs), "boba_action"):
        return Result[bool, errors.RuntimeError].success(value = false)
    var source = try convert_inspect_source(decl_ptr, module_path)
    defer: source.release()
    var action = json.make_object()
    action.set_string("name", name)
    action.set("attributes", attrs.clone())
    action.set("source", source.clone())
    out_actions.push(action)
    return Result[bool, errors.RuntimeError].success(value = true)


function convert_inspect_v1_to_declarations(
    root_ptr: ptr[json.JsonValue],
    fallback_path: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    let _ = fallback_path
    let modules_ptr = unsafe: read(root_ptr).get_array("modules") else:
        return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "inspection output lacks modules array")
    var components = json.make_array()
    var resources = json.make_array()
    var actions = json.make_array()
    var completed = false
    defer:
        if not completed:
            components.release()
            resources.release()
            actions.release()
    var mi: ptr_uint = 0
    while mi < unsafe: read(modules_ptr).array_len():
        let module_ptr = unsafe: read(modules_ptr).array_get(mi) else:
            break
        if not unsafe: read(module_ptr).is_object():
            return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "module must be an object")
        let module_path = unsafe: read(module_ptr).get_string("path") else:
            return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "module lacks path")
        let decls_ptr = unsafe: read(module_ptr).get_array("declarations") else:
            return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "module lacks declarations array")
        var di: ptr_uint = 0
        while di < unsafe: read(decls_ptr).array_len():
            let decl_ptr = unsafe: read(decls_ptr).array_get(di) else:
                break
            let kind = unsafe: read(decl_ptr).get_string("kind") else:
                return compile_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "declaration lacks kind")
            if kind.equal("struct") or kind.equal("union"):
                let _ = try convert_inspect_struct_decl(
                    decl_ptr, module_path, ptr_of(components), ptr_of(resources)
                )
            else if kind.equal("function"):
                let _ = try convert_inspect_function_decl(decl_ptr, module_path, ptr_of(actions))
            di += 1
        mi += 1
    var output = json.make_object()
    output.set("components", components)
    output.set("resources", resources)
    output.set("actions", actions)
    match unsafe: read(root_ptr).get_object("compiler"):
        Option.some as compiler_ptr:
            output.set("compiler", unsafe: read(compiler_ptr.value).clone())
        Option.none:
            pass
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = output)


public function descriptor_from_declarations(
    declarations: ptr[json.JsonValue],
    project_id: str,
    inspection_mode: str,
    base_descriptor: ptr[json.JsonValue]?,
    fallback_source_path: str,
    toolchain_root: str = "",
) -> Result[json.JsonValue, errors.RuntimeError]:
    if not unsafe: read(declarations).is_object():
        return descriptor_failure[json.JsonValue]("BOBA_COMPILER_SCHEMA", "declarations must be an object")
    match unsafe: read(declarations).get_array("modules"):
        Option.none:
            return descriptor_from_declarations_core(
                declarations, project_id, inspection_mode, base_descriptor, fallback_source_path, toolchain_root
            )
        Option.some:
            var normalized = try convert_inspect_v1_to_declarations(declarations, fallback_source_path)
            defer: normalized.release()
            return descriptor_from_declarations_core(
                ptr_of(normalized), project_id, inspection_mode, base_descriptor, fallback_source_path, toolchain_root
            )

function module_path_to_relative(module_name: str) -> string.String:
    var result = string.String.create()
    var index: ptr_uint = 0
    while index < module_name.len:
        let b = module_name.byte_at(index)
        if b == 46:
            result.push_byte(47)
        else:
            result.push_byte(b)
        index += 1
    return result


function module_name_is_valid(module_name: str) -> bool:
    if module_name.len == 0:
        return false
    var index: ptr_uint = 0
    while index < module_name.len:
        let b = module_name.byte_at(index)
        let ok = (b >= 65 and b <= 90) or (b >= 97 and b <= 122) or (b >= 48 and b <= 57) or b == 46 or b == 95
        if not ok:
            return false
        index += 1
    return true


function extract_imports(text_value: str, output: ref[vec.Vec[string.String]]) -> void:
    var line_start: ptr_uint = 0
    var index: ptr_uint = 0
    while index <= text_value.len:
        let at_end = index == text_value.len
        let at_newline = not at_end and text_value.byte_at(index) == 10
        if at_end or at_newline:
            let trimmed = text_value.slice(line_start, index - line_start).trim_ascii_whitespace()
            if trimmed.starts_with("import "):
                var name_end: ptr_uint = 7
                while name_end < trimmed.len and trimmed.byte_at(name_end) != 32 and trimmed.byte_at(name_end) != 9:
                    name_end += 1
                let module_name = trimmed.slice(7, name_end - 7)
                if module_name.len > 0 and module_name_is_valid(module_name) and not module_name.starts_with("std.") and not module_name.starts_with("boba.") and not module_name.starts_with("mtc."):
                    output.push(string.String.from_str(module_name))
            if at_end:
                break
            line_start = index + 1
        index += 1


function join_root_path(root: str, relative: str) -> string.String:
    return path_ops.join(root, relative)


function collect_legacy_declarations_recursive(
    project_root: str,
    relative_path: str,
    source_prefix: str,
    output_root: ptr[json.JsonValue],
    visited: ref[vec.Vec[string.String]],
) -> Result[bool, errors.RuntimeError]:
    var seen = false
    var vindex: ptr_uint = 0
    while vindex < visited.len():
        let item = visited.get(vindex) else:
            break
        if unsafe: read(item).as_str().equal(relative_path):
            seen = true
            break
        vindex += 1
    if seen:
        return Result[bool, errors.RuntimeError].success(value = true)
    visited.push(string.String.from_str(relative_path))
    var abs_path = join_root_path(project_root, relative_path)
    defer: abs_path.release()
    var output = try capture_compiler_output(abs_path.as_str(), "parse")
    defer: output.release()
    var declarations = parse_mtc_parse_output(output.as_str(), relative_path) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: declarations.release()
    let out_comps_opt = unsafe: read(output_root).get_array("components")
    let out_comps = out_comps_opt else:
        return descriptor_failure[bool]("BOBA_INTERNAL", "output components missing")
    let decl_comps_opt = unsafe: read(ptr_of(declarations)).get_array("components")
    match decl_comps_opt:
        Option.some as cp:
            var i: ptr_uint = 0
            while i < unsafe: read(cp.value).array_len():
                let item = unsafe: read(cp.value).array_get(i) else:
                    break
                unsafe: read(out_comps).push(unsafe: read(item).clone())
                i += 1
        Option.none:
            pass
    let out_resources_opt = unsafe: read(output_root).get_array("resources")
    let out_resources = out_resources_opt else:
        return descriptor_failure[bool]("BOBA_INTERNAL", "output resources missing")
    let decl_resources_opt = unsafe: read(ptr_of(declarations)).get_array("resources")
    match decl_resources_opt:
        Option.some as rp:
            var ri: ptr_uint = 0
            while ri < unsafe: read(rp.value).array_len():
                let item = unsafe: read(rp.value).array_get(ri) else:
                    break
                unsafe: read(out_resources).push(unsafe: read(item).clone())
                ri += 1
        Option.none:
            pass
    let out_actions_opt = unsafe: read(output_root).get_array("actions")
    let out_actions = out_actions_opt else:
        return descriptor_failure[bool]("BOBA_INTERNAL", "output actions missing")
    let decl_actions_opt = unsafe: read(ptr_of(declarations)).get_array("actions")
    match decl_actions_opt:
        Option.some as ap:
            var i: ptr_uint = 0
            while i < unsafe: read(ap.value).array_len():
                let item = unsafe: read(ap.value).array_get(i) else:
                    break
                unsafe: read(out_actions).push(unsafe: read(item).clone())
                i += 1
        Option.none:
            pass
    var imports = vec.Vec[string.String].create()
    defer:
        var ri: ptr_uint = 0
        while ri < imports.len():
            let item = imports.get(ri) else:
                break
            unsafe: read(item).release()
            ri += 1
        imports.release()
    extract_imports(output.as_str(), ref_of(imports))
    var imported_decl = false
    var import_index: ptr_uint = 0
    while import_index < imports.len():
        let module_ptr = imports.get(import_index) else:
            break
        var module_rel = module_path_to_relative(unsafe: read(module_ptr).as_str())
        defer: module_rel.release()
        var candidate_rel = string.String.create()
        defer: candidate_rel.release()
        candidate_rel.append(source_prefix)
        candidate_rel.append(module_rel.as_str())
        candidate_rel.append(".mt")
        var candidate_abs = join_root_path(project_root, candidate_rel.as_str())
        defer: candidate_abs.release()
        if fs.is_file(candidate_abs.as_str()):
            let collected = try collect_legacy_declarations_recursive(
                project_root,
                candidate_rel.as_str(),
                source_prefix,
                output_root,
                ref_of(visited),
            )
            let _ = collected
            imported_decl = imported_decl or true
        import_index += 1
    let _ = imported_decl
    return Result[bool, errors.RuntimeError].success(value = true)


public function load_legacy_declarations(
    project_root: str,
    analysis_entry: str,
    schema_module: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    var module_rel = module_path_to_relative(schema_module)
    defer: module_rel.release()
    var module_file = string.String.create()
    module_file.append(module_rel.as_str())
    module_file.append(".mt")
    defer: module_file.release()
    var source_prefix = string.String.create()
    defer: source_prefix.release()
    if analysis_entry.ends_with(module_file.as_str()):
        let prefix_len = analysis_entry.len - module_file.len()
        source_prefix.append(analysis_entry.slice(0, prefix_len))
    else:
        let dir = path_ops.dirname(analysis_entry)
        if dir.len > 0:
            source_prefix.append(dir)
            if source_prefix.as_str().byte_at(source_prefix.len() - 1) != 47:
                source_prefix.push_byte(47)
    var output_root = json.make_object()
    var completed = false
    defer:
        if not completed:
            output_root.release()
    output_root.set("components", json.make_array())
    output_root.set("resources", json.make_array())
    output_root.set("actions", json.make_array())
    output_root.set_string("schema", "mtc.inspect.v1")
    var visited = vec.Vec[string.String].create()
    defer:
        var vi: ptr_uint = 0
        while vi < visited.len():
            let item = visited.get(vi) else:
                break
            unsafe: read(item).release()
            vi += 1
        visited.release()
    let collected = try collect_legacy_declarations_recursive(
        project_root,
        analysis_entry,
        source_prefix.as_str(),
        ptr_of(output_root),
        ref_of(visited),
    )
    let _ = collected
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = output_root)


public function load_descriptor_file(descriptor_path: str) -> Result[json.JsonValue, errors.RuntimeError]:
    match fs.read_text(descriptor_path):
        Result.failure as failure:
            var msg = string.String.create()
            msg.append("cannot read descriptor: ")
            msg.append(failure.error.message.as_str())
            failure.error.release()
            return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"),
                message = msg,
            ))
        Result.success as payload:
            var content = payload.value
            defer: content.release()
            if content.len() > 1024z * 1024z:
                return Result[json.JsonValue, errors.RuntimeError].failure(
                    error = errors.make_runtime_error("BOBA_QUOTA", "descriptor exceeds size limit"),
                )
            match json.parse_json(content.as_str()):
                Result.success as parsed:
                    return Result[json.JsonValue, errors.RuntimeError].success(value = parsed.value)
                Result.failure as failure:
                    return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                        code = failure.error.code,
                        message = failure.error.message,
                    ))
