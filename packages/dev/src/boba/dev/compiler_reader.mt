## Isolated compiler-inspection reader.
##
## Milk Tea 0.39.1 has no completed `mtc inspect` command. The proposed wire
## format is isolated here; when the command is unavailable, the checked-in
## descriptor document is used and compiler integration is reported blocked.

import std.env as env_mod
import std.fs as fs
import std.process as process_mod
import std.string as string

import boba.runtime.errors as errors
import boba.runtime.json as json


public const BLOCKED_DETAIL: str = "mtc 0.39.1 has no `mtc inspect` command; using checked-in descriptor"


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
            if not schema_name.starts_with("mtc.inspect.v"):
                var message = string.String.create()
                message.append("unsupported compiler inspection schema '")
                message.append(schema_name)
                message.append("' (supported major: 1)")
                root.release()
                return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_COMPILER_SCHEMA_UNSUPPORTED"),
                    message = message,
                ))
            let major = schema_name.slice(13, schema_name.len - 13)
            if not major.equal("1"):
                var message = string.String.create()
                message.append("unsupported compiler inspection major version '")
                message.append(major)
                message.append("' (supported major: 1)")
                root.release()
                return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_COMPILER_SCHEMA_UNSUPPORTED"),
                    message = message,
                ))
    let components_opt = unsafe: read(ptr_of(root)).get_array("components")
    match components_opt:
        Option.none:
            root.release()
            return Result[json.JsonValue, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_COMPILER_SCHEMA", "inspection output lacks components"),
            )
        Option.some:
            pass
    return Result[json.JsonValue, errors.RuntimeError].success(value = root)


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
