## boba.v1 request parser, capability gate, locking, recovery, idempotency,
## and operation dispatch.

import std.fmt as fmt_mod
import std.string as string

import boba.dev.authoring as authoring
import boba.dev.composition_ops as composition_ops
import boba.dev.discovery as discovery
import boba.dev.draft_ops as draft_ops
import boba.dev.journal as journal
import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.dev.resource_ops as resource_ops
import boba.dev.runtime_ops as runtime_ops
import boba.dev.state as state_mod
import boba.dev.txn_ops as txn_ops
import boba.runtime.errors as errors
import boba.runtime.json as json


const MAX_REQUEST_BYTES: ptr_uint = 4z * 1024z * 1024z


function simple_failure(request_id: str, code: str, message: str, exit_code: int) -> protocol.ResponseOutcome:
    var diag = protocol.diag_basic(code, message)
    return protocol.failure_response(
        request_id,
        "",
        false,
        0,
        protocol.diagnostics_one(diag),
        exit_code,
    )


function json_error_message(failure: json.JsonError) -> string.String:
    var message = string.String.create()
    message.append(failure.message.as_str())
    message.append(" (line ")
    fmt_mod.append_ptr_uint(ref_of(message), failure.line)
    message.append(", column ")
    fmt_mod.append_ptr_uint(ref_of(message), failure.column)
    message.append(")")
    return message


function try_assign_optional_string(
    obj: ptr[json.JsonValue],
    key: str,
    has_value: ref[bool],
    output: ref[string.String],
) -> bool:
    let field = unsafe: read(obj).get(key)
    if field == null:
        read(has_value) = false
        return true
    match unsafe: read(field).as_string():
        Option.some as parsed:
            read(has_value) = true
            output.clear()
            output.append(parsed.value)
            return true
        Option.none:
            return false


function peek_revision(project: ref[project_mod.Project]) -> string.String:
    match state_mod.load_state(project.root.as_str(), ptr_of(project.schema)):
        Result.success as payload:
            var st = payload.value
            var rev = string.String.from_str(st.revision.as_str())
            st.release()
            return rev
        Result.failure as failure:
            failure.error.release()
            return string.String.create()


function failure_outcome_for_error(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
    err: errors.RuntimeError,
) -> protocol.ResponseOutcome:
    var revision = peek_revision(ref_of(project))
    defer: revision.release()
    var exit_code = 1
    if err.code.as_str().equal("BOBA_INTERNAL") or err.code.as_str().equal("BOBA_RECOVERY_CONFLICT") or err.code.as_str().equal("BOBA_HISTORY_CORRUPT") or err.code.as_str().equal("BOBA_RECOVERY_REQUIRED"):
        exit_code = 3
    return protocol.failure_from_error(
        meta.request_id.as_str(),
        revision.as_str(),
        false,
        0,
        err,
        exit_code,
    )


function resolve_handler_result(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
    result: Result[protocol.ResponseOutcome, errors.RuntimeError],
) -> protocol.ResponseOutcome:
    match result:
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            return failure_outcome_for_error(ref_of(project), ref_of(meta), failure.error)


function request_payload_hash(meta: ref[protocol.RequestMeta]) -> string.String:
    var payload = json.make_object()
    defer: payload.release()
    payload.set_string("op", meta.op.as_str())
    payload.set_bool("has_transaction", meta.has_transaction)
    payload.set_string("transaction", meta.transaction.as_str())
    payload.set_bool("has_expected_revision", meta.has_expected_revision)
    payload.set_string("expected_revision", meta.expected_revision.as_str())
    payload.set_bool("has_expected_draft_version", meta.has_expected_draft_version)
    payload.set_int("expected_draft_version", meta.expected_draft_version)
    payload.set_bool("has_owner", meta.has_owner)
    payload.set_string("owner", meta.owner.as_str())
    payload.set("args", meta.args.clone())
    var rendered = json.render_json(payload)
    defer: rendered.release()
    return io_util.sha256_text(rendered.as_str())


function idempotency_scope(meta: ref[protocol.RequestMeta]) -> string.String:
    var scope = string.String.create()
    scope.append(meta.op.as_str())
    scope.push_byte(124)
    scope.append(meta.transaction.as_str())
    scope.push_byte(124)
    scope.append(meta.idempotency_key.as_str())
    return scope


public function dispatch_request(
    project_root: str,
    request_text: str,
    read_only: bool,
) -> protocol.ResponseOutcome:
    if request_text.len > MAX_REQUEST_BYTES:
        return simple_failure("", "BOBA_QUOTA", "request exceeds maximum size", 2)
    var root = json.parse_json(request_text) else as failure:
        var message = json_error_message(failure)
        defer: message.release()
        failure.release()
        return simple_failure("", "BOBA_MALFORMED", message.as_str(), 2)
    defer: root.release()
    if not unsafe: read(ptr_of(root)).is_object():
        return simple_failure("", "BOBA_MALFORMED", "request must be a JSON object", 2)
    let allowed_keys = array[str, 10](
        "protocol", "id", "op", "project", "transaction",
        "expected_revision", "expected_draft_version", "args",
        "idempotency_key", "owner",
    )
    match doc_util.check_allowed_keys(ptr_of(root), allowed_keys.as_span(), "request"):
        Option.some as issue:
            var code = string.String.from_str(issue.value.code.as_str())
            var message = string.String.from_str(issue.value.message.as_str())
            issue.value.release()
            defer: code.release()
            defer: message.release()
            return simple_failure("", code.as_str(), message.as_str(), 2)
        Option.none:
            pass
    var request_id = string.String.create()
    defer: request_id.release()
    let id_field = unsafe: read(ptr_of(root)).get("id")
    if id_field != null:
        match unsafe: read(id_field).as_string():
            Option.some as parsed:
                request_id.append(parsed.value)
            Option.none:
                return simple_failure("", "BOBA_MALFORMED", "request id must be a string", 2)
    let protocol_field = unsafe: read(ptr_of(root)).get("protocol")
    if protocol_field == null:
        return simple_failure(request_id.as_str(), "BOBA_PROTOCOL", "missing protocol", 2)
    match unsafe: read(protocol_field).as_string():
        Option.some as parsed:
            if not parsed.value.equal(protocol.PROTOCOL_VERSION):
                var message = string.String.create()
                defer: message.release()
                message.append("unsupported protocol '")
                message.append(parsed.value)
                message.append("' (expected boba.v1)")
                return simple_failure(request_id.as_str(), "BOBA_PROTOCOL", message.as_str(), 2)
        Option.none:
            return simple_failure(request_id.as_str(), "BOBA_PROTOCOL", "protocol must be a string", 2)
    let op_field = unsafe: read(ptr_of(root)).get("op")
    if op_field == null:
        return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "missing op", 2)
    let op_name = unsafe: read(op_field).as_string() else:
        return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "op must be a string", 2)
    let op_def = protocol.find_operation(op_name) else:
        return simple_failure(request_id.as_str(), "BOBA_UNKNOWN_OP", "unknown operation", 1)
    var meta = protocol.RequestMeta(
        request_id = string.String.from_str(request_id.as_str()),
        op = string.String.from_str(op_name),
        project = string.String.create(),
        has_project = false,
        transaction = string.String.create(),
        has_transaction = false,
        expected_revision = string.String.create(),
        has_expected_revision = false,
        expected_draft_version = 0,
        has_expected_draft_version = false,
        owner = string.String.create(),
        has_owner = false,
        idempotency_key = string.String.create(),
        has_idempotency = false,
        args = json.make_object(),
    )
    defer: meta.release()
    meta.request_id.clear()
    meta.request_id.append(request_id.as_str())
    if not try_assign_optional_string(ptr_of(root), "project", ref_of(meta.has_project), ref_of(meta.project)):
        return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "project must be a string", 2)
    if not try_assign_optional_string(ptr_of(root), "transaction", ref_of(meta.has_transaction), ref_of(meta.transaction)):
        return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "transaction must be a string", 2)
    if not try_assign_optional_string(ptr_of(root), "expected_revision", ref_of(meta.has_expected_revision), ref_of(meta.expected_revision)):
        return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "expected_revision must be a string", 2)
    if not try_assign_optional_string(ptr_of(root), "owner", ref_of(meta.has_owner), ref_of(meta.owner)):
        return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "owner must be a string", 2)
    if not try_assign_optional_string(ptr_of(root), "idempotency_key", ref_of(meta.has_idempotency), ref_of(meta.idempotency_key)):
        return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "idempotency_key must be a string", 2)
    let draft_version_field = unsafe: read(ptr_of(root)).get("expected_draft_version")
    if draft_version_field != null:
        match unsafe: read(draft_version_field).as_int():
            Option.some as parsed:
                meta.has_expected_draft_version = true
                meta.expected_draft_version = parsed.value
            Option.none:
                return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "expected_draft_version must be an integer", 2)
    let args_field = unsafe: read(ptr_of(root)).get("args")
    if args_field != null:
        if not unsafe: read(args_field).is_object():
            return simple_failure(request_id.as_str(), "BOBA_MALFORMED", "args must be an object", 2)
        meta.args.release()
        meta.args = unsafe: read(args_field).clone()
    var project = project_mod.load_project(project_root) else as failure:
        return protocol.failure_from_error(request_id.as_str(), "", false, 0, failure, 2)
    defer: project.release()
    if meta.has_project and not meta.project.as_str().equal(project.id.as_str()):
        var diag = protocol.diag_basic("BOBA_PROJECT_MISMATCH", "request project does not match the opened project")
        return protocol.failure_response(
            meta.request_id.as_str(), "", false, 0, protocol.diagnostics_one(diag), 1,
        )
    if read_only and not op_def.capability.equal("observe"):
        var message = string.String.create()
        defer: message.release()
        message.append("operation requires capability '")
        message.append(op_def.capability)
        message.append("'")
        var revision = peek_revision(ref_of(project))
        defer: revision.release()
        var diag = protocol.diag_basic("BOBA_CAPABILITY", message.as_str())
        return protocol.failure_response(
            meta.request_id.as_str(), revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        )
    if op_def.id == "draft.commit" or op_def.id == "history.undo" or op_def.id == "history.redo":
        return txn_ops.dispatch_managed(ref_of(project), ref_of(meta))
    var lock = io_util.WriterLock(fd = -1, locked = false)
    defer: lock.release()
    if op_def.needs_lock:
        match io_util.acquire_writer_lock(project.root.as_str()):
            Result.success as lock_payload:
                lock = lock_payload.value
            Result.failure as failure:
                return protocol.failure_from_error(meta.request_id.as_str(), "", false, 0, failure.error, 2)
    else:
        match io_util.acquire_shared_lock(project.root.as_str()):
            Result.success as lock_payload:
                lock = lock_payload.value
            Result.failure as failure:
                return protocol.failure_from_error(meta.request_id.as_str(), "", false, 0, failure.error, 2)
        if state_mod.recovery_pending(project.root.as_str()) or journal.journal_pending(project.root.as_str()):
            lock.release()
            match io_util.acquire_writer_lock(project.root.as_str()):
                Result.success as lock_payload:
                    lock = lock_payload.value
                Result.failure as failure:
                    return protocol.failure_from_error(meta.request_id.as_str(), "", false, 0, failure.error, 2)
    let recovered = authoring.recover_if_needed_locked(ref_of(project)) else as failure:
        return failure_outcome_for_error(ref_of(project), ref_of(meta), failure)
    let _ = recovered
    var idem_active = false
    var idem_store = state_mod.IdempotencyStore.create()
    defer: idem_store.release()
    var idem_hash = string.String.create()
    defer: idem_hash.release()
    if op_def.idempotent and meta.has_idempotency and meta.idempotency_key.len() > 0:
        var loaded_store = state_mod.load_idempotency(project.root.as_str()) else as failure:
            return failure_outcome_for_error(ref_of(project), ref_of(meta), failure)
        idem_store.release()
        idem_store = loaded_store
        idem_hash = request_payload_hash(ref_of(meta))
        var scope = idempotency_scope(ref_of(meta))
        defer: scope.release()
        let existing_ptr = idem_store.find(scope.as_str())
        if existing_ptr != null:
            let existing = existing_ptr
            if not unsafe: read(existing).request_hash.as_str().equal(idem_hash.as_str()):
                var revision = peek_revision(ref_of(project))
                defer: revision.release()
                var diag = protocol.diag_basic("BOBA_IDEMPOTENCY_CONFLICT", "idempotency key reused with a different payload")
                return protocol.failure_response(
                    meta.request_id.as_str(), revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
                )
            var response_clone = unsafe: read(existing).response.clone()
            if meta.request_id.len() > 0:
                response_clone.set_string("id", meta.request_id.as_str())
            let ok_opt = response_clone.get_bool("ok")
            var exit_code = 1
            match ok_opt:
                Option.some as ok_value:
                    if ok_value.value:
                        exit_code = 0
                Option.none:
                    pass
            return protocol.ResponseOutcome(response = response_clone, exit_code = exit_code)
        idem_active = true
    var outcome = protocol.ResponseOutcome(response = json.make_object(), exit_code = 3)
    outcome.response.release()
    if op_def.id == "capabilities":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), discovery.handle_capabilities(ref_of(project), ref_of(meta)))
    else if op_def.id == "project.summary":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), discovery.handle_project_summary(ref_of(project), ref_of(meta)))
    else if op_def.id == "project.check":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), discovery.handle_project_check(ref_of(project), ref_of(meta)))
    else if op_def.id == "schema.describe":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), discovery.handle_schema_describe(ref_of(project), ref_of(meta)))
    else if op_def.id == "scene.inspect":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), discovery.handle_scene_inspect(ref_of(project), ref_of(meta)))
    else if op_def.id == "property.inspect":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), discovery.handle_property_inspect(ref_of(project), ref_of(meta)))
    else if op_def.id == "graph.resolve":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), discovery.handle_graph_resolve(ref_of(project), ref_of(meta)))
    else if op_def.id == "draft.begin":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), authoring.handle_draft_begin(ref_of(project), ref_of(meta)))
    else if op_def.id == "property.set":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), authoring.handle_property_set(ref_of(project), ref_of(meta)))
    else if op_def.id == "draft.validate":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), authoring.handle_draft_validate(ref_of(project), ref_of(meta)))
    else if op_def.id == "draft.diff":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), authoring.handle_draft_diff(ref_of(project), ref_of(meta)))
    else if op_def.id == "draft.commit":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), authoring.handle_draft_commit(ref_of(project), ref_of(meta)))
    else if op_def.id == "draft.discard":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), authoring.handle_draft_discard(ref_of(project), ref_of(meta)))
    else if op_def.id == "scene.override.revert":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), composition_ops.handle_scene_override_revert(ref_of(project), ref_of(meta)))
    else if op_def.id == "scene.impact":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), composition_ops.handle_scene_impact(ref_of(project), ref_of(meta)))
    else if op_def.id == "scene.override.apply_preview":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), composition_ops.handle_scene_override_apply_preview(ref_of(project), ref_of(meta)))
    else if op_def.id == "scene.instance.unpack":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), composition_ops.handle_scene_instance_unpack(ref_of(project), ref_of(meta)))
    else if op_def.id == "scene.instance.make_unique":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), composition_ops.handle_scene_instance_make_unique(ref_of(project), ref_of(meta)))

    else if op_def.id == "resource.list":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), resource_ops.handle_resource_list(ref_of(project), ref_of(meta)))
    else if op_def.id == "resource.inspect":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), resource_ops.handle_resource_inspect(ref_of(project), ref_of(meta)))
    else if op_def.id == "resource.references":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), resource_ops.handle_resource_references(ref_of(project), ref_of(meta)))
    else if op_def.id == "resource.impact":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), resource_ops.handle_resource_impact(ref_of(project), ref_of(meta)))
    else if op_def.id == "resource.field.set":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), resource_ops.handle_resource_field_set(ref_of(project), ref_of(meta)))
    else if op_def.id == "resource.override.revert":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), resource_ops.handle_resource_override_revert(ref_of(project), ref_of(meta)))
    else if op_def.id == "draft.batch":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), draft_ops.handle_draft_batch(ref_of(project), ref_of(meta)))
    else if op_def.id == "resource.create" or op_def.id == "resource.duplicate" or
        op_def.id == "resource.variant.create" or op_def.id == "scene.variant.create" or
        op_def.id == "scene.override.apply":
        outcome = resolve_handler_result(
            ref_of(project), ref_of(meta),
            draft_ops.handle_multi_single_operation(ref_of(project), ref_of(meta), op_def.id),
        )
    else if op_def.id == "history.undo":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), authoring.handle_history_undo(ref_of(project), ref_of(meta)))
    else if op_def.id == "runtime.legal_actions":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_runtime_legal_actions(ref_of(project), ref_of(meta)))
    else if op_def.id == "runtime.seed":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_runtime_seed(ref_of(project), ref_of(meta)))
    else if op_def.id == "runtime.reset":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_runtime_reset(ref_of(project), ref_of(meta)))
    else if op_def.id == "runtime.step":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_runtime_step(ref_of(project), ref_of(meta)))
    else if op_def.id == "runtime.replay":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_runtime_replay(ref_of(project), ref_of(meta)))
    else if op_def.id == "runtime.inspect":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_runtime_inspect(ref_of(project), ref_of(meta)))
    else if op_def.id == "scenario.run":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_scenario_run(ref_of(project), ref_of(meta)))
    else if op_def.id == "report.get":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_report_get(ref_of(project), ref_of(meta)))
    else if op_def.id == "report.list":
        outcome = resolve_handler_result(ref_of(project), ref_of(meta), runtime_ops.handle_report_list(ref_of(project), ref_of(meta)))
    if idem_active:
        let ok_opt = outcome.response.get_bool("ok")
        var ok = false
        match ok_opt:
            Option.some as ok_value:
                ok = ok_value.value
            Option.none:
                pass
        if ok:
            var scope = idempotency_scope(ref_of(meta))
            defer: scope.release()
            idem_store.entries.push(state_mod.IdempotencyEntry(
                scope = string.String.from_str(scope.as_str()),
                request_hash = string.String.from_str(idem_hash.as_str()),
                response = outcome.response.clone(),
            ))
            match state_mod.save_idempotency(project.root.as_str(), idem_store):
                Result.failure as failure:
                    failure.error.release()
                Result.success:
                    pass
    return outcome
