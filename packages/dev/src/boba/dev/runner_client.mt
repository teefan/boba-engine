## Trusted runner invocation with manifest/fingerprint verification.

import std.fmt as fmt_mod
import std.fs as fs
import std.path as path_ops
import std.process as process_mod
import std.string as string

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.state as state
import boba.runtime.errors as errors
import boba.runtime.json as json


function check_manifest_string(
    root: ptr[json.JsonValue],
    key: str,
    expected: str,
    message: str,
) -> Result[bool, errors.RuntimeError]:
    let value_opt = unsafe: read(root).get_string(key)
    match value_opt:
        Option.none:
            return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", message)
        Option.some as value:
            if not value.value.equal(expected):
                return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", message)
    return Result[bool, errors.RuntimeError].success(value = true)


public function check_adapter_manifest(project: ref[project_mod.Project]) -> Result[bool, errors.RuntimeError]:
    var manifest_path = string.String.create()
    match project_mod.resolve_existing_path(project.root.as_str(), project.adapter_manifest.as_str()):
        Result.success as manifest_payload:
            manifest_path = manifest_payload.value
        Result.failure as manifest_failure:
            manifest_failure.error.release()
            return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest is missing; run generate")
    defer: manifest_path.release()
    var content = fs.read_text(manifest_path.as_str()) else as failure:
        failure.release()
        return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest is missing; run generate")
    defer: content.release()
    var root = json.parse_json(content.as_str()) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: root.release()
    let format_opt = unsafe: read(ptr_of(root)).get_string("format")
    match format_opt:
        Option.none:
            return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest lacks format")
        Option.some as format_value:
            if not format_value.value.equal("boba.adapter-manifest.v1"):
                return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest format is unsupported")
    let schema_opt = unsafe: read(ptr_of(root)).get_string("schema_fingerprint")
    let runner_opt = unsafe: read(ptr_of(root)).get_string("runner_fingerprint")
    match schema_opt:
        Option.none:
            return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest lacks schema fingerprint")
        Option.some as value_s:
            if not value_s.value.equal(project.schema_fingerprint.as_str()):
                return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest is stale for the current schema; run generate")
    let checked_impl = try check_manifest_string(
        ptr_of(root),
        "implementation_fingerprint",
        project.implementation_fingerprint.as_str(),
        "adapter manifest game implementation sources are stale; run generate and rebuild the runner",
    )
    let _ = checked_impl
    match runner_opt:
        Option.none:
            return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest lacks runner fingerprint")
        Option.some as value_r:
            if not value_r.value.equal(project.runner_fingerprint.as_str()):
                return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest is stale for the current runner; run generate")
    var adapter_path = string.String.create()
    match project_mod.resolve_existing_path(project.root.as_str(), project.generated_adapter.as_str()):
        Result.success as adapter_payload:
            adapter_path = adapter_payload.value
        Result.failure as adapter_failure:
            adapter_failure.error.release()
            return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "generated adapter is missing; run generate")
    defer: adapter_path.release()
    var adapter_hash = io_util.sha256_file(adapter_path.as_str()) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: adapter_hash.release()
    let manifest_hash_opt = unsafe: read(ptr_of(root)).get_string("adapter_sha256")
    match manifest_hash_opt:
        Option.none:
            return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "adapter manifest lacks adapter hash")
        Option.some as manifest_hash:
            if not manifest_hash.value.equal(adapter_hash.as_str()):
                return doc_util.fail[bool]("BOBA_RUNNER_MISMATCH", "generated adapter differs from manifest; run generate")
    let checked_metadata = try check_manifest_string(
        ptr_of(root),
        "metadata_source",
        project.metadata_source.as_str(),
        "adapter manifest metadata source is stale; run generate",
    )
    let _ = checked_metadata
    let checked_analysis_entry = try check_manifest_string(
        ptr_of(root),
        "analysis_entry",
        project.analysis_entry.as_str(),
        "adapter manifest analysis entry is stale; run generate",
    )
    let _ = checked_analysis_entry
    let checked_analysis_hash = try check_manifest_string(
        ptr_of(root),
        "analysis_sha256",
        project.analysis_sha256.as_str(),
        "adapter manifest analysis hash is stale; run generate",
    )
    let _ = checked_analysis_hash
    let checked_descriptor = try check_manifest_string(
        ptr_of(root),
        "descriptor",
        project.descriptor_rel.as_str(),
        "adapter manifest descriptor path is stale; run generate",
    )
    let _ = checked_descriptor
    let checked_descriptor_hash = try check_manifest_string(
        ptr_of(root),
        "descriptor_sha256",
        project.descriptor_sha256.as_str(),
        "adapter manifest descriptor hash is stale; run generate",
    )
    let _ = checked_descriptor_hash
    let checked_generator = try check_manifest_string(
        ptr_of(root),
        "generator_version",
        project.schema.generator_version.as_str(),
        "adapter manifest generator version is incompatible; run generate",
    )
    let _ = checked_generator
    let checked_compiler_version = try check_manifest_string(
        ptr_of(root),
        "compiler_version",
        project.schema.compiler_version.as_str(),
        "adapter manifest compiler version is stale; run generate",
    )
    let _ = checked_compiler_version
    let checked_compiler_commit = try check_manifest_string(
        ptr_of(root),
        "compiler_commit",
        project.schema.compiler_commit.as_str(),
        "adapter manifest compiler revision is stale; run generate",
    )
    let _ = checked_compiler_commit
    let checked_target = try check_manifest_string(
        ptr_of(root),
        "target",
        project.schema.target.as_str(),
        "adapter manifest target is stale; run generate",
    )
    let _ = checked_target
    let checked_deps = try check_manifest_string(
        ptr_of(root),
        "dependencies_fingerprint",
        project.deps_fingerprint.as_str(),
        "adapter manifest dependencies are stale; run generate",
    )
    let _ = checked_deps
    return Result[bool, errors.RuntimeError].success(value = true)


function runner_error_from_response(response: ptr[json.JsonValue]) -> errors.RuntimeError:
    let diagnostics_opt = unsafe: read(response).get_array("diagnostics")
    match diagnostics_opt:
        Option.some as diagnostics:
            var arr = diagnostics.value
            if unsafe: read(arr).array_len() > 0:
                let first = unsafe: read(arr).array_get(0) else:
                    return errors.make_runtime_error("BOBA_RUNNER_FAILED", "runner rejected the request")
                let code_opt = unsafe: read(first).get_string("code")
                let message_opt = unsafe: read(first).get_string("message")
                var code = string.String.from_str("BOBA_RUNNER_FAILED")
                defer: code.release()
                var message = string.String.from_str("runner rejected the request")
                defer: message.release()
                match code_opt:
                    Option.some as c:
                        code.release()
                        code = string.String.from_str(c.value)
                    Option.none:
                        pass
                match message_opt:
                    Option.some as m:
                        message.release()
                        message = string.String.from_str(m.value)
                    Option.none:
                        pass
                return errors.RuntimeError(
                    code = string.String.from_str(code.as_str()),
                    message = string.String.from_str(message.as_str()),
                )
        Option.none:
            pass
    return errors.make_runtime_error("BOBA_RUNNER_FAILED", "runner returned ok=false")


public function invoke_runner(
    project: ref[project_mod.Project],
    request_payload: json.JsonValue,
) -> Result[json.JsonValue, errors.RuntimeError]:
    var request_owned = request_payload
    defer: request_owned.release()
    var expected_resources_fp = string.String.create()
    defer: expected_resources_fp.release()
    var has_expected_resources = false
    match unsafe: read(ptr_of(request_owned)).get_string("expected_resources_fingerprint"):
        Option.some as rfp:
            expected_resources_fp.append(rfp.value)
            has_expected_resources = true
        Option.none:
            pass
    let manifest_check = try check_adapter_manifest(ref_of(project))
    let _ = manifest_check
    var runner_path = string.String.create()
    match project_mod.resolve_existing_path(project.root.as_str(), project.runner_binary.as_str()):
        Result.success as runner_payload:
            runner_path = runner_payload.value
        Result.failure as runner_failure:
            runner_failure.error.release()
            return doc_util.fail[json.JsonValue]("BOBA_RUNNER_MISSING", "runner binary is missing; build the example runner")
    defer: runner_path.release()
    if not fs.is_file(runner_path.as_str()):
        return doc_util.fail[json.JsonValue]("BOBA_RUNNER_MISSING", "runner binary is missing; build the example runner")
    let ensure_dir = try state.ensure_boba_dir(project.root.as_str())
    let _ = ensure_dir
    var tmp_dir = state.boba_dir_path(project.root.as_str())
    tmp_dir.append("/tmp")
    defer: tmp_dir.release()
    match fs.create_directories(tmp_dir.as_str()):
        Result.failure as failure:
            failure.error.release()
            return doc_util.fail[json.JsonValue]("BOBA_IO", "cannot create .boba/tmp")
        Result.success:
            pass
    var request_path = io_util.next_temp_path(tmp_dir.as_str(), "runner-request")
    defer: request_path.release()
    var rendered = json.render_json(request_owned)
    defer: rendered.release()
    match io_util.write_text_durable(request_path.as_str(), rendered.as_str()):
        Result.failure as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    let command = array[str, 3](runner_path.as_str(), "--request", request_path.as_str())
    let capture_result = process_mod.capture_in(command.as_span(), project.root.as_str())
    var captured_opt = capture_result
    # cleanup request file best-effort
    match fs.remove(request_path.as_str()):
        Result.failure as failure:
            failure.error.release()
        Result.success:
            pass
    match captured_opt:
        Result.failure as failure:
            var message = string.String.create()
            message.append("runner invocation failed: ")
            message.append(failure.error.message.as_str())
            failure.error.release()
            return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_RUNNER_FAILED"),
                message = message,
            ))
        Result.success as payload:
            var captured = payload.value
            defer: captured.release()
            if captured.stdout.len() > 32z * 1024z * 1024z:
                return doc_util.fail[json.JsonValue]("BOBA_QUOTA", "runner response exceeds size limit")
            if not captured.success():
                let stderr_opt = captured.stderr_text()
                var message = string.String.create()
                message.append("runner exited with status ")
                var code_text = string.String.create()
                defer: code_text.release()
                fmt_append_int_runtime(ref_of(code_text), captured.status.normalized_code())
                message.append(code_text.as_str())
                match stderr_opt:
                    Option.some as err_view:
                        if err_view.value.len > 0:
                            message.append(": ")
                            var trimmed = err_view.value.trim_ascii_whitespace()
                            if trimmed.len > 200:
                                trimmed = trimmed.slice(0, 200)
                            message.append(trimmed)
                    Option.none:
                        pass
                return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_RUNNER_FAILED"),
                    message = message,
                ))
            let stdout_view = captured.stdout_text() else:
                return doc_util.fail[json.JsonValue]("BOBA_RUNNER_FAILED", "runner stdout was not UTF-8")
            var response = json.parse_json(stdout_view) else as failure:
                return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_RUNNER_FAILED"),
                    message = failure.message,
                ))
            if not unsafe: read(ptr_of(response)).is_object():
                response.release()
                return doc_util.fail[json.JsonValue]("BOBA_RUNNER_FAILED", "runner response must be a JSON object")
            match unsafe: read(ptr_of(response)).get_string("protocol"):
                Option.some as proto:
                    if not proto.value.equal("boba.runner.v1"):
                        response.release()
                        return doc_util.fail[json.JsonValue]("BOBA_RUNNER_FAILED", "runner protocol mismatch")
                Option.none:
                    response.release()
                    return doc_util.fail[json.JsonValue]("BOBA_RUNNER_FAILED", "runner response lacks protocol")
            match unsafe: read(ptr_of(response)).get_string("build_identity"):
                Option.some as identity:
                    if not identity.value.equal(project.runner_fingerprint.as_str()):
                        response.release()
                        return doc_util.fail[json.JsonValue](
                            "BOBA_RUNNER_MISMATCH",
                            "runner build identity is stale; rebuild the runner after regenerating the adapter",
                        )
                Option.none:
                    response.release()
                    return doc_util.fail[json.JsonValue]("BOBA_RUNNER_MISMATCH", "runner response lacks build identity")
            match unsafe: read(ptr_of(response)).get_string("schema_fingerprint"):
                Option.some as sfp:
                    if not sfp.value.equal(project.schema_fingerprint.as_str()):
                        response.release()
                        return doc_util.fail[json.JsonValue](
                            "BOBA_RUNNER_MISMATCH",
                            "runner schema fingerprint does not match the project schema",
                        )
                Option.none:
                    response.release()
                    return doc_util.fail[json.JsonValue]("BOBA_RUNNER_MISMATCH", "runner response lacks schema fingerprint")
            if has_expected_resources:
                match unsafe: read(ptr_of(response)).get_string("resources_fingerprint"):
                    Option.some as rsfp:
                        if not rsfp.value.equal(expected_resources_fp.as_str()):
                            response.release()
                            return doc_util.fail[json.JsonValue](
                                "BOBA_RUNNER_MISMATCH",
                                "runner resource snapshot identity does not match the selected catalog view",
                            )
                    Option.none:
                        response.release()
                        return doc_util.fail[json.JsonValue](
                            "BOBA_RUNNER_MISMATCH",
                            "runner response lacks resources fingerprint",
                        )
            let ok_opt = unsafe: read(ptr_of(response)).get_bool("ok")
            let ok = match ok_opt:
                Option.some as b: b.value
                Option.none: false
            if not ok:
                var runtime_err = runner_error_from_response(ptr_of(response))
                response.release()
                return Result[json.JsonValue, errors.RuntimeError].failure(error = runtime_err)
            return Result[json.JsonValue, errors.RuntimeError].success(value = response)


function fmt_append_int_runtime(output: ref[string.String], value: int) -> void:
    fmt_mod.append_int(output, value)
