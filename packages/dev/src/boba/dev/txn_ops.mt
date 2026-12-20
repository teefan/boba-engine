## Managed locking, fresh validation, durable journal publication, logical
## undo/redo history and replayable receipts for M4.3 transactions.

import std.fmt as fmt_mod
import std.fs as fs
import std.string as string
import std.vec as vec

import boba.dev.authoring as authoring
import boba.dev.candidate as candidate
import boba.dev.changeset as changeset
import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.journal as journal
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.dev.resource_model as resource_model
import boba.dev.scene_edits as scene_edits
import boba.dev.state as state_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.value as value_mod


function request_payload_hash(meta: ref[protocol.RequestMeta]) -> string.String:
    return protocol.request_payload_hash(ref_of(meta))


function idempotency_scope(meta: ref[protocol.RequestMeta]) -> string.String:
    return protocol.idempotency_scope(ref_of(meta))


function receipt_scope_for(meta: ref[protocol.RequestMeta], snapshot_revision: str) -> string.String:
    var scope = idempotency_scope(ref_of(meta))
    if (meta.op.as_str().equal("history.undo") or meta.op.as_str().equal("history.redo")) and
        not (meta.has_idempotency and meta.idempotency_key.len > 0):
        scope.push_byte(124)
        scope.append("rev:")
        scope.append(snapshot_revision)
    return scope


function outcome_from_stored_response(response_value: json.JsonValue, request_id: str) -> protocol.ResponseOutcome:
    var response_owned = response_value
    if request_id.len > 0:
        response_owned.set_string("id", request_id)
    var ok = false
    match response_owned.get_bool("ok"):
        Option.some as ok_value:
            ok = ok_value.value
        Option.none:
            pass
    let exit_code = if ok: 0 else: 1
    return protocol.ResponseOutcome(response = response_owned, exit_code = exit_code)


function check_stored_idempotency(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[Option[protocol.ResponseOutcome], errors.RuntimeError]:
    if meta.has_idempotency and meta.idempotency_key.len > 0:
        var store = state_mod.load_idempotency(project.root.as_str()) else as failure:
            return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].failure(error = failure)
        defer: store.release()
        var scope = idempotency_scope(ref_of(meta))
        defer: scope.release()
        let existing = store.find(scope.as_str())
        if existing != null:
            var hash = request_payload_hash(ref_of(meta))
            defer: hash.release()
            if not unsafe: read(existing).request_hash.as_str().equal(hash.as_str()):
                var diag = protocol.diag_basic("BOBA_IDEMPOTENCY_CONFLICT", "idempotency key reused with a different payload")
                return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
                    value = Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
                        meta.request_id.as_str(), "", false, 0, protocol.diagnostics_one(diag), 1,
                    )),
                )
            var stored = unsafe: read(existing).response.clone()
            return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
                value = Option[protocol.ResponseOutcome].some(value = outcome_from_stored_response(stored, meta.request_id.as_str())),
            )
    # Journal receipts close the crash window between publication and dispatch idempotency save.
    var receipts = journal.load_receipts(project.root.as_str()) else as failure:
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].failure(error = failure)
    defer: receipts.release()
    var scope = idempotency_scope(ref_of(meta))
    defer: scope.release()
    let receipt = receipts.find(scope.as_str())
    if receipt == null and (meta.op.as_str().equal("history.undo") or meta.op.as_str().equal("history.redo")):
        var rev_scope = receipt_scope_for(ref_of(meta), meta.expected_revision.as_str())
        defer: rev_scope.release()
        let r2 = receipts.find(rev_scope.as_str())
        if r2 != null:
            var hash2 = request_payload_hash(ref_of(meta))
            defer: hash2.release()
            if not unsafe: read(r2).request_hash.as_str().equal(hash2.as_str()):
                var diag = protocol.diag_basic("BOBA_IDEMPOTENCY_CONFLICT", "idempotency key reused with a different payload")
                return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
                    value = Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
                        meta.request_id.as_str(), "", false, 0, protocol.diagnostics_one(diag), 1,
                    )),
                )
            return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
                value = Option[protocol.ResponseOutcome].some(
                    value = outcome_from_stored_response(unsafe: read(r2).response.clone(), meta.request_id.as_str()),
                ),
            )
    if receipt != null:
        var hash = request_payload_hash(ref_of(meta))
        defer: hash.release()
        if not unsafe: read(receipt).request_hash.as_str().equal(hash.as_str()):
            var diag = protocol.diag_basic("BOBA_IDEMPOTENCY_CONFLICT", "idempotency key reused with a different payload")
            return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
                value = Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
                    meta.request_id.as_str(), "", false, 0, protocol.diagnostics_one(diag), 1,
                )),
            )
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(
                value = outcome_from_stored_response(unsafe: read(receipt).response.clone(), meta.request_id.as_str()),
            ),
        )
    return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(value = Option[protocol.ResponseOutcome].none())


function save_dispatch_idempotency(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
    outcome: protocol.ResponseOutcome,
) -> Result[bool, errors.RuntimeError]:
    if not meta.has_idempotency or meta.idempotency_key.len == 0:
        return Result[bool, errors.RuntimeError].success(value = true)
    var ok = false
    match unsafe: read(ptr_of(outcome.response)).get_bool("ok"):
        Option.some as ok_value:
            ok = ok_value.value
        Option.none:
            pass
    if not ok:
        return Result[bool, errors.RuntimeError].success(value = true)
    var store = state_mod.load_idempotency(project.root.as_str()) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: store.release()
    var scope = idempotency_scope(ref_of(meta))
    defer: scope.release()
    var hash = request_payload_hash(ref_of(meta))
    defer: hash.release()
    store.entries.push(state_mod.IdempotencyEntry(
        scope = string.String.from_str(scope.as_str()),
        request_hash = string.String.from_str(hash.as_str()),
        response = outcome.response.clone(),
    ))
    match state_mod.save_idempotency(project.root.as_str(), store):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            return Result[bool, errors.RuntimeError].success(value = true)


function recover_shared(project: ref[project_mod.Project]) -> Result[io_util.WriterLock, errors.RuntimeError]:
    while true:
        var shared = io_util.acquire_shared_lock(project.root.as_str()) else as failure:
            return Result[io_util.WriterLock, errors.RuntimeError].failure(error = failure)
        if state_mod.recovery_pending(project.root.as_str()) or journal.journal_pending(project.root.as_str()):
            shared.release()
            var exclusive = io_util.acquire_writer_lock(project.root.as_str()) else as failure:
                return Result[io_util.WriterLock, errors.RuntimeError].failure(error = failure)
            let recovered = authoring.recover_if_needed_locked(ref_of(project)) else as failure:
                exclusive.release()
                return Result[io_util.WriterLock, errors.RuntimeError].failure(error = failure)
            let _ = recovered
            exclusive.release()
            continue
        return Result[io_util.WriterLock, errors.RuntimeError].success(value = shared)


function recover_exclusive(project: ref[project_mod.Project]) -> Result[io_util.WriterLock, errors.RuntimeError]:
    var exclusive = io_util.acquire_writer_lock(project.root.as_str()) else as failure:
        return Result[io_util.WriterLock, errors.RuntimeError].failure(error = failure)
    let recovered = authoring.recover_if_needed_locked(ref_of(project)) else as failure:
        exclusive.release()
        return Result[io_util.WriterLock, errors.RuntimeError].failure(error = failure)
    let _ = recovered
    return Result[io_util.WriterLock, errors.RuntimeError].success(value = exclusive)


function error_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    err: errors.RuntimeError,
) -> protocol.ResponseOutcome:
    var exit_code = 1
    if err.code.as_str().equal("BOBA_INTERNAL") or err.code.as_str().equal("BOBA_RECOVERY_CONFLICT") or
        err.code.as_str().equal("BOBA_HISTORY_CORRUPT") or err.code.as_str().equal("BOBA_RECOVERY_REQUIRED"):
        exit_code = 3
    return protocol.failure_from_error(
        meta.request_id.as_str(), revision, false, 0, err, exit_code,
    )


function failure_diag_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    has_draft: bool,
    draft_version: long,
    diag: json.JsonValue,
) -> protocol.ResponseOutcome:
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version, protocol.diagnostics_one(diag), 1,
    )


function committed_identity(project: ref[project_mod.Project]) -> Result[string.String, errors.RuntimeError]:
    var scenes = project_mod.load_scene_documents_authored(ref_of(project)) else as failure:
        return Result[string.String, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    var resources = resource_model.load_resource_documents_authored(ref_of(project)) else as failure:
        return Result[string.String, errors.RuntimeError].failure(error = failure)
    defer: resource_model.release_loaded_resources(ref_of(resources))
    var scenario_ident = candidate.scenario_identity(ref_of(project)) else as failure:
        return Result[string.String, errors.RuntimeError].failure(error = failure)
    defer: scenario_ident.release()
    var combined = string.String.create()
    defer: combined.release()
    var index: ptr_uint = 0
    while index < scenes.len():
        let sp = scenes.get(index) else:
            break
        let item = unsafe: read(sp)
        combined.append("S")
        combined.append(item.rel_path.as_str())
        combined.push_byte(58)
        combined.append(item.content_hash.as_str())
        combined.push_byte(10)
        index += 1
    index = 0
    while index < resources.len():
        let rp = resources.get(index) else:
            break
        let item = unsafe: read(rp)
        combined.append("R")
        combined.append(item.rel_path.as_str())
        combined.push_byte(58)
        combined.append(item.content_hash.as_str())
        combined.push_byte(10)
        index += 1
    combined.append("X")
    combined.append(scenario_ident.as_str())
    return Result[string.String, errors.RuntimeError].success(value = io_util.sha256_text(combined.as_str()))


function clear_redo_stack(st: ref[state_mod.ProjectState]) -> void:
    var index: ptr_uint = 0
    while index < st.redo_stack.len():
        let rp = st.redo_stack.get(index) else:
            break
        unsafe: read(rp).release()
        index += 1
    st.redo_stack.clear()


function txn_in_list(items: vec.Vec[string.String], id: str) -> bool:
    var index: ptr_uint = 0
    while index < items.len():
        let ip = items.get(index) else:
            break
        if unsafe: read(ip).as_str().equal(id):
            return true
        index += 1
    return false


function remove_txn_from_list(items: ref[vec.Vec[string.String]], id: str) -> void:
    var index: ptr_uint = 0
    while index < items.len():
        let ip = items.get(index) else:
            break
        if unsafe: read(ip).as_str().equal(id):
            let removed = items.remove(index)
            match removed:
                Option.some as payload:
                    var item = payload.value
                    item.release()
                Option.none:
                    pass
            return
        index += 1


const LEGACY_TXN_PREFIX: str = "legacy:"
const LEGACY_TXN_PREFIX_LEN: ptr_uint = 7z


function legacy_txn_is(txn_id: str) -> bool:
    if txn_id.len <= LEGACY_TXN_PREFIX_LEN:
        return false
    var index: ptr_uint = 0
    while index < LEGACY_TXN_PREFIX_LEN:
        if txn_id.byte_at(index) != LEGACY_TXN_PREFIX.byte_at(index):
            return false
        index += 1
    return true


function legacy_txn_matches_revision(txn_id: str, revision: str) -> bool:
    if not legacy_txn_is(txn_id):
        return false
    if txn_id.len != LEGACY_TXN_PREFIX_LEN + revision.len:
        return false
    var index: ptr_uint = 0
    while index < revision.len:
        if txn_id.byte_at(LEGACY_TXN_PREFIX_LEN + index) != revision.byte_at(index):
            return false
        index += 1
    return true


function synthetic_legacy_txn_id(revision: str) -> string.String:
    var result = string.String.create()
    result.append(LEGACY_TXN_PREFIX)
    result.append(revision)
    return result


function record_is_forward_txn(rec: state_mod.CommitRecord, txn_id: str) -> bool:
    if rec.changes.kind != json.JsonKind.null_:
        if not rec.txn_id.as_str().equal(txn_id):
            return false
        return rec.kind.as_str().equal("commit") or rec.kind.as_str().equal("redo")
    return legacy_txn_matches_revision(txn_id, rec.revision.as_str())


function find_last_applied_transaction(
    st: state_mod.ProjectState,
) -> Result[Option[string.String], errors.RuntimeError]:
    var active = vec.Vec[string.String].create()
    defer:
        var ri: ptr_uint = 0
        while ri < active.len():
            let rp = active.get(ri) else:
                break
            unsafe: read(rp).release()
            ri += 1
        active.release()
    var index: ptr_uint = 0
    while index < st.history.len():
        let rp = st.history.get(index) else:
            break
        let rec = unsafe: read(rp)
        if rec.changes.kind != json.JsonKind.null_:
            if rec.txn_id.len == 0:
                return doc_util.fail[Option[string.String]](
                    "BOBA_HISTORY_CORRUPT",
                    "history entry with recorded changes is missing transaction id",
                )
            if rec.kind.as_str().equal("commit") or rec.kind.as_str().equal("redo"):
                if not txn_in_list(active, rec.txn_id.as_str()):
                    active.push(string.String.from_str(rec.txn_id.as_str()))
            else if rec.kind.as_str().equal("undo"):
                remove_txn_from_list(ref_of(active), rec.txn_id.as_str())
            else:
                return doc_util.fail[Option[string.String]](
                    "BOBA_HISTORY_CORRUPT",
                    "history entry has unsupported transaction kind",
                )
        else:
            # Legacy single-document history entries are self-contained
            # reversible changes in the same chronological model.
            var legacy_id = synthetic_legacy_txn_id(rec.revision.as_str())
            if not txn_in_list(active, legacy_id.as_str()):
                active.push(string.String.from_str(legacy_id.as_str()))
            legacy_id.release()
        index += 1
    if active.len() == 0:
        return Result[Option[string.String], errors.RuntimeError].success(
            value = Option[string.String].none(),
        )
    let last = active.last() else:
        return Result[Option[string.String], errors.RuntimeError].success(
            value = Option[string.String].none(),
        )
    return Result[Option[string.String], errors.RuntimeError].success(
        value = Option[string.String].some(
            value = string.String.from_str(unsafe: read(last).as_str()),
        ),
    )


function find_forward_record(
    st: state_mod.ProjectState,
    txn_id: str,
) -> Option[ptr[state_mod.CommitRecord]]:
    var index = st.history.len()
    while index > 0:
        index -= 1
        let rp = st.history.get(index) else:
            break
        let rec = unsafe: read(rp)
        if record_is_forward_txn(rec, txn_id):
            return Option[ptr[state_mod.CommitRecord]].some(value = rp)
    return Option[ptr[state_mod.CommitRecord]].none()


function legacy_doc_kind(rec: state_mod.CommitRecord) -> string.String:
    if rec.before_document.kind != json.JsonKind.null_:
        match rec.before_document.get_string("format"):
            Option.some as fv:
                if fv.value.equal(resource_mod.RESOURCE_FORMAT):
                    return string.String.from_str("resource")
            Option.none:
                pass
    if rec.path.as_str().ends_with(".resource.json"):
        return string.String.from_str("resource")
    if rec.path.as_str().ends_with(".scene.json"):
        return string.String.from_str("scene")
    return string.String.create()


function legacy_set_scene_field(
    doc: ref[composition.AuthoredScene],
    rec: state_mod.CommitRecord,
    replacement: value_mod.FieldValue,
) -> bool:
    let node_index = scene_edits.find_authored_node_index(ref_of(doc), rec.node.as_str()) else:
        return false
    let node_ptr = doc.nodes.get(node_index) else:
        return false
    let node_copy = unsafe: read(node_ptr)
    let comp_index = scene_edits.find_authored_component_index(node_copy, rec.component.as_str()) else:
        return false
    let comp_ptr = unsafe: read(node_ptr).components.get(comp_index) else:
        return false
    let comp_copy = unsafe: read(comp_ptr)
    let field_index = scene_edits.find_authored_field_index(comp_copy, rec.field.as_str()) else:
        return false
    let field_ptr = unsafe: read(comp_ptr).fields.get(field_index) else:
        return false
    unsafe:
        read(field_ptr).value.release()
        read(field_ptr).value = replacement.clone()
    return true


function legacy_render_patched_scene(
    project: ref[project_mod.Project],
    rec: state_mod.CommitRecord,
    disk_text: str,
    replacement: value_mod.FieldValue,
) -> Result[string.String, errors.RuntimeError]:
    var parsed = json.parse_json(disk_text) else as failure:
        return doc_util.fail[string.String](
            "BOBA_HISTORY_CORRUPT",
            "legacy history target scene JSON cannot be parsed",
        )
    defer: parsed.release()
    var doc = composition.parse_scene_document_authored(ptr_of(parsed), ptr_of(project.schema)) else as failure:
        return doc_util.fail[string.String](
            "BOBA_HISTORY_CORRUPT",
            "legacy history target scene document cannot be parsed",
        )
    defer: doc.release()
    if not legacy_set_scene_field(ref_of(doc), rec, replacement):
        return doc_util.fail[string.String](
            "BOBA_HISTORY_CORRUPT",
            "legacy history record target field cannot be reconstructed",
        )
    var doc_json = composition.scene_document_to_json(doc)
    defer: doc_json.release()
    var rendered = json.render_json_pretty(doc_json)
    rendered.push_byte(10)
    return Result[string.String, errors.RuntimeError].success(value = rendered)


function legacy_render_patched_resource(
    project: ref[project_mod.Project],
    rec: state_mod.CommitRecord,
    disk_text: str,
    replacement: value_mod.FieldValue,
) -> Result[string.String, errors.RuntimeError]:
    var parsed = json.parse_json(disk_text) else as failure:
        return doc_util.fail[string.String](
            "BOBA_HISTORY_CORRUPT",
            "legacy history target resource JSON cannot be parsed",
        )
    defer: parsed.release()
    var doc = resource_mod.parse_resource_document_authored(ptr_of(parsed), ptr_of(project.schema)) else as failure:
        return doc_util.fail[string.String](
            "BOBA_HISTORY_CORRUPT",
            "legacy history target resource document cannot be parsed",
        )
    defer: doc.release()
    var found: ptr[resource_mod.AuthoredResourceField]? = null
    var fi: ptr_uint = 0
    while fi < doc.fields.len():
        let fp = doc.fields.get(fi) else:
            break
        if unsafe: read(fp).id.as_str().equal(rec.field.as_str()):
            found = fp
            break
        fi += 1
    let field_ptr = found else:
        return doc_util.fail[string.String](
            "BOBA_HISTORY_CORRUPT",
            "legacy history record target resource field cannot be reconstructed",
        )
    unsafe:
        read(field_ptr).value.release()
        read(field_ptr).value = replacement.clone()
    var doc_json = resource_mod.resource_document_to_json(doc)
    defer: doc_json.release()
    var rendered = json.render_json_pretty(doc_json)
    rendered.push_byte(10)
    return Result[string.String, errors.RuntimeError].success(value = rendered)


function legacy_render_with_field(
    project: ref[project_mod.Project],
    rec: state_mod.CommitRecord,
    doc_kind: str,
    disk_text: str,
    replacement: value_mod.FieldValue,
) -> Result[string.String, errors.RuntimeError]:
    if doc_kind.equal("scene"):
        return legacy_render_patched_scene(project, rec, disk_text, replacement)
    return legacy_render_patched_resource(project, rec, disk_text, replacement)


function legacy_changes_for_record(
    project: ref[project_mod.Project],
    rec: state_mod.CommitRecord,
) -> Result[vec.Vec[changeset.ChangeEntry], errors.RuntimeError]:
    var entries = vec.Vec[changeset.ChangeEntry].create()
    var completed = false
    defer:
        if not completed:
            changeset.release_change_entries(ref_of(entries))
    var kind = legacy_doc_kind(rec)
    defer: kind.release()
    if kind.len == 0:
        return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
            "BOBA_HISTORY_CORRUPT",
            "legacy history record has no determinable document kind",
        )
    let path_ok = journal.validate_destination_path(
        project, rec.path.as_str(), kind.as_str(),
    ) else as failure:
        failure.release()
        return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
            "BOBA_HISTORY_CORRUPT",
            "legacy history record has an invalid destination path",
        )
    let _ = path_ok
    var stable_id = string.String.create()
    defer: stable_id.release()
    if rec.scene.len > 0:
        stable_id.append(rec.scene.as_str())
    else if rec.node.len > 0:
        stable_id.append(rec.node.as_str())
    else:
        return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
            "BOBA_HISTORY_CORRUPT",
            "legacy history record is missing a stable document id",
        )
    var before_text = string.String.create()
    defer: before_text.release()
    var after_text = string.String.create()
    defer: after_text.release()
    let has_docs = rec.before_document.kind != json.JsonKind.null_ and
        rec.after_document.kind != json.JsonKind.null_
    if has_docs:
        var before_doc = rec.before_document.clone()
        defer: before_doc.release()
        var after_doc = rec.after_document.clone()
        defer: after_doc.release()
        var rendered_before = json.render_json_pretty(before_doc)
        rendered_before.push_byte(10)
        var rendered_after = json.render_json_pretty(after_doc)
        rendered_after.push_byte(10)
        var before_hash_check = io_util.sha256_text(rendered_before.as_str())
        let before_ok = before_hash_check.as_str().equal(rec.before_hash.as_str())
        before_hash_check.release()
        var after_hash_check = io_util.sha256_text(rendered_after.as_str())
        let after_ok = after_hash_check.as_str().equal(rec.after_hash.as_str())
        after_hash_check.release()
        if not before_ok or not after_ok or rec.before_hash.len == 0 or rec.after_hash.len == 0:
            rendered_before.release()
            rendered_after.release()
            return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
                "BOBA_HISTORY_CORRUPT",
                "legacy history record document bytes do not match its stored hashes",
            )
        before_text.release()
        before_text = rendered_before
        after_text.release()
        after_text = rendered_after
    else:
        if rec.before_hash.len == 0 or rec.after_hash.len == 0:
            return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
                "BOBA_HISTORY_CORRUPT",
                "legacy history field record is missing hashes",
            )
        var target_abs = project_mod.resolve_existing_path(project.root.as_str(), rec.path.as_str()) else as failure:
            failure.release()
            return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
                "BOBA_CONFLICT",
                "legacy history target document changed or disappeared outside Boba",
            )
        defer: target_abs.release()
        var disk_text = fs.read_text(target_abs.as_str()) else as failure:
            failure.release()
            return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
                "BOBA_CONFLICT",
                "legacy history target document cannot be read",
            )
        defer: disk_text.release()
        var disk_hash = io_util.sha256_text(disk_text.as_str())
        defer: disk_hash.release()
        if disk_hash.as_str().equal(rec.after_hash.as_str()):
            var derived = legacy_render_with_field(
                project, rec, kind.as_str(), disk_text.as_str(), rec.before_value,
            ) else as failure:
                return Result[vec.Vec[changeset.ChangeEntry], errors.RuntimeError].failure(error = failure)
            defer: derived.release()
            var derived_hash = io_util.sha256_text(derived.as_str())
            let derived_ok = derived_hash.as_str().equal(rec.before_hash.as_str())
            derived_hash.release()
            if not derived_ok:
                return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
                    "BOBA_HISTORY_CORRUPT",
                    "legacy history record cannot reconstruct exact before bytes",
                )
            before_text.release()
            before_text = string.String.from_str(derived.as_str())
            after_text.release()
            after_text = string.String.from_str(disk_text.as_str())
        else if disk_hash.as_str().equal(rec.before_hash.as_str()):
            var derived = legacy_render_with_field(
                project, rec, kind.as_str(), disk_text.as_str(), rec.after_value,
            ) else as failure:
                return Result[vec.Vec[changeset.ChangeEntry], errors.RuntimeError].failure(error = failure)
            defer: derived.release()
            var derived_hash = io_util.sha256_text(derived.as_str())
            let derived_ok = derived_hash.as_str().equal(rec.after_hash.as_str())
            derived_hash.release()
            if not derived_ok:
                return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
                    "BOBA_HISTORY_CORRUPT",
                    "legacy history record cannot reconstruct exact after bytes",
                )
            before_text.release()
            before_text = string.String.from_str(disk_text.as_str())
            after_text.release()
            after_text = string.String.from_str(derived.as_str())
        else:
            return doc_util.fail[vec.Vec[changeset.ChangeEntry]](
                "BOBA_CONFLICT",
                "legacy history target content matches neither stored before nor after state",
            )
    entries.push(changeset.ChangeEntry(
        path = string.String.from_str(rec.path.as_str()),
        doc_kind = string.String.from_str(kind.as_str()),
        stable_id = string.String.from_str(stable_id.as_str()),
        exists_before = true,
        exists_after = true,
        before_hash = string.String.from_str(rec.before_hash.as_str()),
        after_hash = string.String.from_str(rec.after_hash.as_str()),
        before_text = string.String.from_str(before_text.as_str()),
        after_text = string.String.from_str(after_text.as_str()),
    ))
    completed = true
    return Result[vec.Vec[changeset.ChangeEntry], errors.RuntimeError].success(value = entries)


function forward_entries_for_record(
    project: ref[project_mod.Project],
    rec: state_mod.CommitRecord,
) -> Result[vec.Vec[changeset.ChangeEntry], errors.RuntimeError]:
    if rec.changes.kind != json.JsonKind.null_:
        return changeset.change_entries_from_json(rec.changes)
    return legacy_changes_for_record(project, rec)


function history_is_single_only(st: state_mod.ProjectState) -> bool:
    var index: ptr_uint = 0
    while index < st.history.len():
        let rp = st.history.get(index) else:
            break
        let rec = unsafe: read(rp)
        if rec.changes.kind != json.JsonKind.null_:
            if rec.changes.array_len() > 1:
                return false
            if rec.edit_kind.as_str().equal("multi.commit"):
                return false
        index += 1
    return true


function check_changed_paths_conflict(
    project: ref[project_mod.Project],
    entries: vec.Vec[changeset.ChangeEntry],
) -> bool:
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let change = unsafe: read(ep)
        var target_abs = project_mod.resolve_output_path(project.root.as_str(), change.path.as_str()) else as failure:
            failure.release()
            return true
        defer: target_abs.release()
        let exists_now = fs.exists(target_abs.as_str())
        if change.exists_before:
            if not exists_now:
                return true
            var hash_now = io_util.sha256_file(target_abs.as_str()) else as failure:
                var ferr = failure
                ferr.release()
                return true
            defer: hash_now.release()
            if not hash_now.as_str().equal(change.before_hash.as_str()):
                return true
        else:
            if exists_now:
                return true
        index += 1
    return false


function candidate_validation_failure(
    meta: ref[protocol.RequestMeta],
    revision: str,
    diagnostics: json.JsonValue,
) -> protocol.ResponseOutcome:
    var diag = protocol.diag_basic("BOBA_INVARIANT", "transaction would violate validation invariants")
    var cause = json.make_object()
    if diagnostics.array_len() > 0:
        let first_ptr = diagnostics.array_get(0)
        if first_ptr != null:
            let first = unsafe: read(first_ptr)
            match first.get_string("code"):
                Option.some as cv:
                    diag.set_string("cause_code", cv.value)
                    cause.set_string("code", cv.value)
                Option.none:
                    pass
            match first.get_string("message"):
                Option.some as mv:
                    diag.set_string("cause_message", mv.value)
                    cause.set_string("message", mv.value)
                Option.none:
                    pass
            match first.get_string("root"):
                Option.some as rv:
                    diag.set_string("root", rv.value)
                Option.none:
                    pass
    diag.set("cause", cause)
    diag.set("details", diagnostics.clone())
    return protocol.failure_response(
        meta.request_id.as_str(), revision, false, 0, protocol.diagnostics_one(diag), 1,
    )


function changeset_text(entries: vec.Vec[changeset.ChangeEntry]) -> string.String:
    var root = changeset.change_entries_to_json(entries)
    defer: root.release()
    return json.render_json(root)


function outcome_error_with_revision(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
    err: errors.RuntimeError,
) -> protocol.ResponseOutcome:
    var rev = string.String.create()
    match state_mod.load_state(project.root.as_str(), ptr_of(project.schema)):
        Result.success as stp:
            rev.release()
            rev = string.String.from_str(stp.value.revision.as_str())
            stp.value.release()
        Result.failure as failure:
            failure.error.release()
    defer: rev.release()
    return error_outcome(ref_of(meta), rev.as_str(), err)


function dispatch_legacy_commit(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> protocol.ResponseOutcome:
    var exclusive = recover_exclusive(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: exclusive.release()
    let pre = check_stored_idempotency(ref_of(project), ref_of(meta)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    match pre:
        Option.some as outcome:
            return outcome.value
        Option.none:
            pass
    var handled = authoring.handle_draft_commit(ref_of(project), ref_of(meta)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let saved_idem = save_dispatch_idempotency(ref_of(project), ref_of(meta), handled) else as failure:
        handled.response.release()
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let _ = saved_idem
    return handled


function dispatch_legacy_undo(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> protocol.ResponseOutcome:
    var exclusive = recover_exclusive(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: exclusive.release()
    let pre = check_stored_idempotency(ref_of(project), ref_of(meta)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    match pre:
        Option.some as outcome:
            return outcome.value
        Option.none:
            pass
    var handled = authoring.handle_history_undo(ref_of(project), ref_of(meta)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let saved_idem = save_dispatch_idempotency(ref_of(project), ref_of(meta), handled) else as failure:
        handled.response.release()
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let _ = saved_idem
    return handled


function draft_mode_is(project: ref[project_mod.Project], transaction: str) -> Result[string.String, errors.RuntimeError]:
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[string.String, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    let idx = drafts.find_draft(transaction) else:
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str("missing"))
    let dp = drafts.drafts.get(idx) else:
        return doc_util.fail[string.String]("BOBA_INTERNAL", "draft missing")
    return Result[string.String, errors.RuntimeError].success(
        value = string.String.from_str(unsafe: read(dp).mode.as_str()),
    )


function path_changed_in_draft(project: ref[project_mod.Project], draft: state_mod.Draft, path: str) -> bool:
    var entries = changeset.build_changeset(ref_of(project), draft)
    match entries:
        Result.success as payload:
            var found = false
            var index: ptr_uint = 0
            while index < payload.value.len():
                let ep = payload.value.get(index) else:
                    break
                if unsafe: read(ep).path.as_str().equal(path):
                    found = true
                    break
                index += 1
            changeset.release_change_entries(ref_of(payload.value))
            return found
        Result.failure as failure:
            failure.error.release()
            return false


function draft_new_scene_path(draft: state_mod.Draft, path: str) -> bool:
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        let item = unsafe: read(dp)
        if item.is_new and item.path.as_str().equal(path):
            return true
        index += 1
    return false


function draft_new_resource_path(draft: state_mod.Draft, path: str) -> bool:
    var index: ptr_uint = 0
    while index < draft.resources.len():
        let rp = draft.resources.get(index) else:
            break
        let item = unsafe: read(rp)
        if item.is_new and item.path.as_str().equal(path):
            return true
        index += 1
    return false


function check_draft_base_inputs(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Option[errors.RuntimeError]:
    var scenes = project_mod.load_scene_documents_authored(ref_of(project))
    var loaded_scenes: vec.Vec[project_mod.LoadedScene]
    var scenes_ready = false
    match scenes:
        Result.success as payload:
            loaded_scenes = payload.value
            scenes_ready = true
        Result.failure as failure:
            failure.error.release()
            return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                "BOBA_STALE_DEPENDENCY", "cannot load committed scene dependencies for commit recheck",
            ))
    var resources = resource_model.load_resource_documents_authored(ref_of(project))
    var loaded_resources: vec.Vec[resource_model.LoadedResource]
    var resources_ready = false
    match resources:
        Result.success as payload:
            loaded_resources = payload.value
            resources_ready = true
        Result.failure as failure:
            failure.error.release()
            if scenes_ready:
                project_mod.release_loaded_scenes(ref_of(loaded_scenes))
            return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                "BOBA_STALE_DEPENDENCY", "cannot load committed resource dependencies for commit recheck",
            ))
    var has_stale = false
    var stale: Option[errors.RuntimeError] = Option[errors.RuntimeError].none()
    var non_new_docs = 0
    var di: ptr_uint = 0
    while di < draft.documents.len():
        let dp = draft.documents.get(di) else:
            break
        let ddoc = unsafe: read(dp)
        if not ddoc.is_new:
            non_new_docs += 1
            var found = false
            var si: ptr_uint = 0
            while si < loaded_scenes.len():
                let sp = loaded_scenes.get(si) else:
                    break
                let loaded = unsafe: read(sp)
                if loaded.id.as_str().equal(ddoc.scene_id.as_str()):
                    found = true
                    if not loaded.content_hash.as_str().equal(ddoc.base_hash.as_str()) or
                        not loaded.rel_path.as_str().equal(ddoc.path.as_str()):
                        var code_text = "BOBA_STALE_DEPENDENCY"
                        if path_changed_in_draft(ref_of(project), draft, ddoc.path.as_str()):
                            code_text = "BOBA_CONFLICT"
                        var msg = string.String.create()
                        msg.append("scene dependency '")
                        msg.append(ddoc.scene_id.as_str())
                        msg.append("' changed or moved outside Boba after draft start")
                        has_stale = true
                        stale = Option[errors.RuntimeError].some(value = errors.RuntimeError(
                            code = string.String.from_str(code_text), message = msg,
                        ))
                    break
                si += 1
            if not found and not has_stale:
                var msg = string.String.create()
                msg.append("scene dependency '")
                msg.append(ddoc.scene_id.as_str())
                msg.append("' disappeared after draft start")
                has_stale = true
                stale = Option[errors.RuntimeError].some(value = errors.RuntimeError(
                    code = string.String.from_str("BOBA_STALE_DEPENDENCY"), message = msg,
                ))
        if has_stale:
            break
        di += 1
    if not has_stale and loaded_scenes.len() != ptr_uint<-non_new_docs:
        has_stale = true
        var code_added_scene = "BOBA_STALE_DEPENDENCY"
        var si2: ptr_uint = 0
        while si2 < loaded_scenes.len():
            let sp2 = loaded_scenes.get(si2) else:
                break
            if draft_new_scene_path(draft, unsafe: read(sp2).rel_path.as_str()):
                code_added_scene = "BOBA_CONFLICT"
            si2 += 1
        stale = Option[errors.RuntimeError].some(value = errors.make_runtime_error(
            code_added_scene, "project scene document set changed after draft start",
        ))
    var non_new_res = 0
    if not has_stale:
        var ri: ptr_uint = 0
        while ri < draft.resources.len():
            let rp = draft.resources.get(ri) else:
                break
            let dres = unsafe: read(rp)
            if not dres.is_new:
                non_new_res += 1
                var found_r = false
                var lri: ptr_uint = 0
                while lri < loaded_resources.len():
                    let lrp = loaded_resources.get(lri) else:
                        break
                    let loaded_r = unsafe: read(lrp)
                    if loaded_r.id.as_str().equal(dres.resource_id.as_str()):
                        found_r = true
                        if not loaded_r.content_hash.as_str().equal(dres.base_hash.as_str()) or
                            not loaded_r.rel_path.as_str().equal(dres.path.as_str()):
                            var code_text_r = "BOBA_STALE_DEPENDENCY"
                            if path_changed_in_draft(ref_of(project), draft, dres.path.as_str()):
                                code_text_r = "BOBA_CONFLICT"
                            var msg = string.String.create()
                            msg.append("resource dependency '")
                            msg.append(dres.resource_id.as_str())
                            msg.append("' changed or moved outside Boba after draft start")
                            has_stale = true
                            stale = Option[errors.RuntimeError].some(value = errors.RuntimeError(
                                code = string.String.from_str(code_text_r), message = msg,
                            ))
                        break
                    lri += 1
                if not found_r and not has_stale:
                    var msg = string.String.create()
                    msg.append("resource dependency '")
                    msg.append(dres.resource_id.as_str())
                    msg.append("' disappeared after draft start")
                    has_stale = true
                    stale = Option[errors.RuntimeError].some(value = errors.RuntimeError(
                        code = string.String.from_str("BOBA_STALE_DEPENDENCY"), message = msg,
                    ))
            if has_stale:
                break
            ri += 1
    if not has_stale and loaded_resources.len() != ptr_uint<-non_new_res:
        has_stale = true
        var code_added_res = "BOBA_STALE_DEPENDENCY"
        var lri2: ptr_uint = 0
        while lri2 < loaded_resources.len():
            let lrp2 = loaded_resources.get(lri2) else:
                break
            if draft_new_resource_path(draft, unsafe: read(lrp2).rel_path.as_str()):
                code_added_res = "BOBA_CONFLICT"
            lri2 += 1
        stale = Option[errors.RuntimeError].some(value = errors.make_runtime_error(
            code_added_res, "project resource document set changed after draft start",
        ))
    if not has_stale and draft.base_scenario_fingerprint.len > 0:
        var scen = candidate.scenario_identity(ref_of(project))
        match scen:
            Result.success as sp:
                if not sp.value.as_str().equal(draft.base_scenario_fingerprint.as_str()):
                    has_stale = true
                    stale = Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                        "BOBA_STALE_DEPENDENCY", "scenario content changed after draft start",
                    ))
                sp.value.release()
            Result.failure as sf:
                sf.error.release()
                has_stale = true
                stale = Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                    "BOBA_STALE_DEPENDENCY", "scenarios could not be revalidated",
                ))
    if scenes_ready:
        project_mod.release_loaded_scenes(ref_of(loaded_scenes))
    if resources_ready:
        resource_model.release_loaded_resources(ref_of(loaded_resources))
    return stale


function dispatch_commit_managed(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> protocol.ResponseOutcome:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return outcome_error_with_revision(
            ref_of(project), ref_of(meta),
            errors.make_runtime_error("BOBA_MALFORMED", "draft.commit requires transaction"),
        )
    var shared = recover_shared(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: shared.release()
    let pre = check_stored_idempotency(ref_of(project), ref_of(meta)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    match pre:
        Option.some as outcome:
            return outcome.value
        Option.none:
            pass
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: drafts.release()
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return failure_diag_outcome(ref_of(meta), st.revision.as_str(), false, 0, diag)
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return outcome_error_with_revision(
            ref_of(project), ref_of(meta),
            errors.make_runtime_error("BOBA_INTERNAL", "draft missing"),
        )
    let draft = unsafe: read(draft_ptr)
    if not draft.mode.as_str().equal("multi"):
        shared.release()
        return dispatch_legacy_commit(ref_of(project), ref_of(meta))
    # Envelope checks under the shared snapshot.
    if meta.has_owner and meta.owner.len > 0 and not meta.owner.as_str().equal(draft.owner.as_str()):
        var diag = protocol.diag_basic("BOBA_NOT_OWNER", "draft owner does not match")
        return failure_diag_outcome(ref_of(meta), st.revision.as_str(), true, draft.version, diag)
    if not meta.has_expected_revision or not meta.expected_revision.as_str().equal(st.revision.as_str()) or
        not meta.expected_revision.as_str().equal(draft.base_revision.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_REVISION", "competing stale draft cannot commit")
        return failure_diag_outcome(ref_of(meta), st.revision.as_str(), true, draft.version, diag)
    if not meta.has_expected_draft_version or meta.expected_draft_version != draft.version:
        var diag = protocol.diag_basic("BOBA_STALE_DRAFT", "expected draft version does not match")
        return failure_diag_outcome(ref_of(meta), st.revision.as_str(), true, draft.version, diag)
    if not draft.base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_SCHEMA", "draft schema no longer matches the project schema")
        return failure_diag_outcome(ref_of(meta), st.revision.as_str(), true, draft.version, diag)
    if not draft.base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
        var diag = protocol.diag_basic("BOBA_RUNNER_MISMATCH", "draft runner binding changed; regenerate and rebuild")
        return failure_diag_outcome(ref_of(meta), st.revision.as_str(), true, draft.version, diag)
    var snapshot_revision = string.String.from_str(st.revision.as_str())
    defer: snapshot_revision.release()
    var snapshot_identity = committed_identity(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: snapshot_identity.release()
    var snapshot_entries = changeset.build_changeset(ref_of(project), draft) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: changeset.release_change_entries(ref_of(snapshot_entries))
    var stale_check = check_draft_base_inputs(ref_of(project), draft)
    match stale_check:
        Option.some as stale_err:
            var err_copy = stale_err.value
            var diag = protocol.diag_basic(err_copy.code.as_str(), err_copy.message.as_str())
            err_copy.release()
            return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), true, draft.version, diag)
        Option.none:
            pass
    if snapshot_entries.len() == 0:
        var diag = protocol.diag_basic("BOBA_EMPTY_TRANSACTION", "draft has no authored changes")
        return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), true, draft.version, diag)
    var snapshot_text = changeset_text(snapshot_entries)
    defer: snapshot_text.release()
    # Release the shared lock while expensive runner validation executes.
    shared.release()
    var validation = authoring.validate_draft_candidate(ref_of(project), unsafe: read(draft_ptr))
    match validation:
        Result.failure as vf:
            return outcome_error_with_revision(ref_of(project), ref_of(meta), vf.error)
        Result.success as vp:
            var vres = vp.value
            if not vres.valid:
                var diags = vres.diagnostics.clone()
                vres.release()
                return protocol.failure_response(
                    meta.request_id.as_str(), snapshot_revision.as_str(), true, draft.version,
                    diags, 1,
                )
            vres.release()
    var evidence = authoring.draft_evidence_candidate(ref_of(project), unsafe: read(draft_ptr))
    defer: evidence.release()
    var exclusive = recover_exclusive(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: exclusive.release()
    var st2 = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: st2.release()
    if not st2.revision.as_str().equal(snapshot_revision.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_REVISION", "committed revision changed during validation")
        return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), true, draft.version, diag)
    var drafts2 = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: drafts2.release()
    let draft2_index = drafts2.find_draft(meta.transaction.as_str()) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft disappeared during validation")
        return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), true, draft.version, diag)
    let draft2_ptr = drafts2.drafts.get(draft2_index) else:
        return outcome_error_with_revision(
            ref_of(project), ref_of(meta),
            errors.make_runtime_error("BOBA_INTERNAL", "draft missing"),
        )
    let draft2 = unsafe: read(draft2_ptr)
    if not draft2.mode.as_str().equal("multi") or draft2.version != draft.version or
        not draft2.base_revision.as_str().equal(draft.base_revision.as_str()) or
        not draft2.base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()) or
        not draft2.base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_DRAFT", "draft changed during validation")
        return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), true, draft2.version, diag)
    var stale_check2 = check_draft_base_inputs(ref_of(project), draft2)
    match stale_check2:
        Option.some as stale_err2:
            var err_copy2 = stale_err2.value
            var diag2 = protocol.diag_basic(err_copy2.code.as_str(), err_copy2.message.as_str())
            err_copy2.release()
            return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), true, draft2.version, diag2)
        Option.none:
            pass
    var entries2 = changeset.build_changeset(ref_of(project), draft2) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: changeset.release_change_entries(ref_of(entries2))
    var entries2_text = changeset_text(entries2)
    defer: entries2_text.release()
    if not entries2_text.as_str().equal(snapshot_text.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_DRAFT", "draft content changed during validation")
        return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), true, draft2.version, diag)
    var identity2 = committed_identity(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: identity2.release()
    if not identity2.as_str().equal(snapshot_identity.as_str()):
        var code_drift = if check_changed_paths_conflict(ref_of(project), snapshot_entries): "BOBA_CONFLICT" else: "BOBA_STALE_DEPENDENCY"
        var diag = protocol.diag_basic(code_drift, "committed project inputs changed during validation; reload and revalidate")
        return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), true, draft2.version, diag)
    # Build the new state/history entry.
    var previous_revision = string.String.from_str(st2.revision.as_str())
    defer: previous_revision.release()
    var new_revision = st2.next_revision_id()
    defer: new_revision.release()
    let first_entry_ptr = snapshot_entries.get(0) else:
        return outcome_error_with_revision(
            ref_of(project), ref_of(meta),
            errors.make_runtime_error("BOBA_INTERNAL", "changeset entry missing"),
        )
    let first_entry = unsafe: read(first_entry_ptr)
    var record_changes = changeset.change_entries_to_json(snapshot_entries)
    var rec = state_mod.CommitRecord(
        revision = string.String.from_str(new_revision.as_str()),
        previous = string.String.from_str(previous_revision.as_str()),
        kind = string.String.from_str("commit"),
        path = string.String.from_str(first_entry.path.as_str()),
        scene = string.String.from_str(first_entry.stable_id.as_str()),
        node = string.String.create(),
        component = string.String.create(),
        type_id = string.String.create(),
        field = string.String.create(),
        before_value = value_mod_bool_false(),
        after_value = value_mod_bool_false(),
        before_hash = string.String.from_str(first_entry.before_hash.as_str()),
        after_hash = string.String.from_str(first_entry.after_hash.as_str()),
        undo_of = string.String.create(),
        edit_kind = string.String.from_str("multi.commit"),
        before_document = json.make_null(),
        after_document = json.make_null(),
        txn_id = string.String.from_str(new_revision.as_str()),
        redo_of = string.String.create(),
        changes = record_changes,
    )
    st2.history.push(rec)
    clear_redo_stack(ref_of(st2))
    st2.revision.release()
    st2.revision = string.String.from_str(new_revision.as_str())
    st2.next_revision += 1ul
    var result = json.make_object()
    result.set_bool("committed", true)
    result.set_string("revision", new_revision.as_str())
    result.set_string("previous_revision", previous_revision.as_str())
    result.set_string("transaction", meta.transaction.as_str())
    result.set_string("mode", "multi")
    result.set_int("changed_document_count", long<-snapshot_entries.len())
    result.set("changes", changeset.change_entries_to_json(snapshot_entries))
    result.set("evidence", evidence.clone())
    var response_outcome = protocol.success_response(
        meta.request_id.as_str(), new_revision.as_str(), false, 0, result,
    )
    var receipt_response = response_outcome.response.clone()
    defer: receipt_response.release()
    var transaction_id = string.String.create()
    defer: transaction_id.release()
    transaction_id.append("txn-")
    transaction_id.append(new_revision.as_str())
    var receipt_scope = receipt_scope_for(ref_of(meta), snapshot_revision.as_str())
    defer: receipt_scope.release()
    var request_hash = request_payload_hash(ref_of(meta))
    defer: request_hash.release()
    let published = journal.stage_and_publish(
        ref_of(project), "commit", previous_revision.as_str(), st2, snapshot_entries,
        meta.transaction.as_str(), transaction_id.as_str(), receipt_scope.as_str(),
        request_hash.as_str(), receipt_response,
    ) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let _ = published
    let saved_idem = save_dispatch_idempotency(ref_of(project), ref_of(meta), response_outcome) else as failure:
        response_outcome.response.release()
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let _ = saved_idem
    return response_outcome


function value_mod_bool_false() -> value_mod.FieldValue:
    return value_mod_field_bool_false_impl()


function value_mod_field_bool_false_impl() -> value_mod.FieldValue:
    return value_mod.field_bool(false)


function dispatch_history_managed(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> protocol.ResponseOutcome:
    let is_undo = meta.op.as_str().equal("history.undo")
    var shared = recover_shared(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: shared.release()
    let pre = check_stored_idempotency(ref_of(project), ref_of(meta)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    match pre:
        Option.some as outcome:
            return outcome.value
        Option.none:
            pass
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: st.release()
    var snapshot_revision = string.String.from_str(st.revision.as_str())
    defer: snapshot_revision.release()
    if meta.has_expected_revision and not meta.expected_revision.as_str().equal(snapshot_revision.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_REVISION", "expected revision does not match")
        return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
    # Receipt retry check with the concrete revision for keyless history retries.
    var rscope = receipt_scope_for(ref_of(meta), snapshot_revision.as_str())
    defer: rscope.release()
    var receipts = journal.load_receipts(project.root.as_str()) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: receipts.release()
    let receipt_ptr = receipts.find(rscope.as_str())
    if receipt_ptr != null:
        var req_hash = request_payload_hash(ref_of(meta))
        defer: req_hash.release()
        if not unsafe: read(receipt_ptr).request_hash.as_str().equal(req_hash.as_str()):
            var diag = protocol.diag_basic("BOBA_IDEMPOTENCY_CONFLICT", "idempotency key reused with a different payload")
            return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
        return outcome_from_stored_response(unsafe: read(receipt_ptr).response.clone(), meta.request_id.as_str())
    var target_txn = string.String.create()
    defer: target_txn.release()
    var forward_revision = string.String.create()
    defer: forward_revision.release()
    var forward_entries = vec.Vec[changeset.ChangeEntry].create()
    var forward_ready = false
    defer:
        changeset.release_change_entries(ref_of(forward_entries))
    var undo_toggle = false
    if is_undo:
        var applied_res = find_last_applied_transaction(st) else as failure:
            return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
        match applied_res:
            Option.some as applied_val:
                target_txn.release()
                target_txn = string.String.from_str(applied_val.value.as_str())
                applied_val.value.release()
            Option.none:
                if history_is_single_only(st) and st.redo_stack.len > 0:
                    # Single-mode compatibility: repeated undo with no applied
                    # transaction toggles the last single-mode undo.
                    let toggle_last = st.redo_stack.last() else:
                        var diag = protocol.diag_basic("BOBA_NOTHING_TO_UNDO", "no committed change to undo")
                        return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
                    target_txn.release()
                    target_txn = string.String.from_str(unsafe: read(toggle_last).as_str())
                    undo_toggle = true
                else:
                    var diag = protocol.diag_basic("BOBA_NOTHING_TO_UNDO", "no committed change to undo")
                    return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
    else:
        if st.redo_stack.len == 0:
            var diag = protocol.diag_basic("BOBA_NOTHING_TO_REDO", "no undone transaction to redo")
            return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
        let last_redo = st.redo_stack.last() else:
            var diag = protocol.diag_basic("BOBA_NOTHING_TO_REDO", "no undone transaction to redo")
            return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
        target_txn.release()
        target_txn = string.String.from_str(unsafe: read(last_redo).as_str())
    let forward_rec_ptr = find_forward_record(st, target_txn.as_str()) else:
        var diag = protocol.diag_basic("BOBA_HISTORY_CORRUPT", "forward history record missing for transaction")
        return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
    let forward_rec = unsafe: read(forward_rec_ptr)
    forward_revision.release()
    forward_revision = string.String.from_str(forward_rec.revision.as_str())
    var fwd_res = forward_entries_for_record(ref_of(project), forward_rec)
    match fwd_res:
        Result.success as fwd_payload:
            forward_entries.release()
            forward_entries = fwd_payload.value
            forward_ready = true
        Result.failure as fwd_fail:
            var ferr = fwd_fail.error
            return outcome_error_with_revision(ref_of(project), ref_of(meta), ferr)
    var target_changes = vec.Vec[changeset.ChangeEntry].create()
    var target_ready = false
    defer:
        if not target_ready:
            changeset.release_change_entries(ref_of(target_changes))
    changeset.release_change_entries(ref_of(target_changes))
    if is_undo and not undo_toggle:
        target_changes = candidate.invert_changes(forward_entries)
    else:
        target_changes = changeset_from_forward(forward_entries)
    if check_changed_paths_conflict(ref_of(project), target_changes):
        var conflict_diag = protocol.diag_basic("BOBA_CONFLICT", "target path changed or was reused outside Boba")
        return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, conflict_diag)
    var snapshot_identity = committed_identity(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: snapshot_identity.release()
    var base = candidate.load_candidate_base(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: base.release()
    var snapshot_text = changeset_text(target_changes)
    defer: snapshot_text.release()
    shared.release()
    # Validate the inverse/forward candidate outside the exclusive lock.
    let applied_ok = candidate.apply_changes_to_base(
        ref_of(project), ref_of(base), target_changes,
    ) else as failure:
        var err = failure
        var diag = protocol.diag_basic(err.code.as_str(), err.message.as_str())
        err.release()
        return failure_diag_outcome(ref_of(meta), snapshot_revision.as_str(), false, 0, diag)
    let _ = applied_ok
    var diagnostics = json.make_array()
    defer: diagnostics.release()
    var valid = candidate.validate_base_candidate(
        ref_of(project), ref_of(base), ref_of(diagnostics),
    ) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    if not valid:
        return candidate_validation_failure(ref_of(meta), snapshot_revision.as_str(), diagnostics)
    var exclusive = recover_exclusive(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: exclusive.release()
    var st2 = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: st2.release()
    if not st2.revision.as_str().equal(snapshot_revision.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_REVISION", "revision changed during validation")
        return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), false, 0, diag)
    var identity2 = committed_identity(ref_of(project)) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    defer: identity2.release()
    if not identity2.as_str().equal(snapshot_identity.as_str()):
        var code_drift = if check_changed_paths_conflict(ref_of(project), target_changes): "BOBA_CONFLICT" else: "BOBA_STALE_DEPENDENCY"
        var diag = protocol.diag_basic(code_drift, "committed project inputs changed during validation")
        return failure_diag_outcome(ref_of(meta), st2.revision.as_str(), false, 0, diag)
    # Build the new revision and logical undo/redo stack transition.
    var previous_revision = string.String.from_str(st2.revision.as_str())
    defer: previous_revision.release()
    var new_revision = st2.next_revision_id()
    defer: new_revision.release()
    if is_undo and not undo_toggle:
        st2.redo_stack.push(string.String.from_str(target_txn.as_str()))
    else:
        if st2.redo_stack.len > 0:
            match st2.redo_stack.pop():
                Option.some as popped:
                    var popped_val = popped.value
                    popped_val.release()
                Option.none:
                    pass
    let first_ptr = target_changes.get(0) else:
        return outcome_error_with_revision(
            ref_of(project), ref_of(meta),
            errors.make_runtime_error("BOBA_INTERNAL", "changeset entry missing"),
        )
    let first_change = unsafe: read(first_ptr)
    var record_changes = changeset.change_entries_to_json(target_changes)
    var rec_kind = "redo"
    var undo_of_text = ""
    var redo_of_text = ""
    if is_undo and not undo_toggle:
        rec_kind = "undo"
        undo_of_text = target_txn.as_str()
    else:
        redo_of_text = target_txn.as_str()
    var new_rec = state_mod.CommitRecord(
        revision = string.String.from_str(new_revision.as_str()),
        previous = string.String.from_str(previous_revision.as_str()),
        kind = string.String.from_str(rec_kind),
        path = string.String.from_str(first_change.path.as_str()),
        scene = string.String.from_str(first_change.stable_id.as_str()),
        node = string.String.create(),
        component = string.String.create(),
        type_id = string.String.create(),
        field = string.String.create(),
        before_value = value_mod_bool_false(),
        after_value = value_mod_bool_false(),
        before_hash = string.String.from_str(first_change.before_hash.as_str()),
        after_hash = string.String.from_str(first_change.after_hash.as_str()),
        undo_of = string.String.from_str(undo_of_text),
        edit_kind = string.String.from_str(rec_kind),
        before_document = json.make_null(),
        after_document = json.make_null(),
        txn_id = string.String.from_str(target_txn.as_str()),
        redo_of = string.String.from_str(redo_of_text),
        changes = record_changes,
    )
    st2.history.push(new_rec)
    st2.revision.release()
    st2.revision = string.String.from_str(new_revision.as_str())
    st2.next_revision += 1ul
    var result = json.make_object()
    if is_undo and not undo_toggle:
        result.set_bool("undone", true)
        result.set_string("undone_revision", forward_revision.as_str())
    else if undo_toggle:
        result.set_bool("undone", true)
        result.set_string("undone_revision", snapshot_revision.as_str())
    else:
        result.set_bool("redone", true)
        result.set_string("redone_revision", forward_revision.as_str())
    result.set_string("revision", new_revision.as_str())
    result.set_string("previous_revision", previous_revision.as_str())
    result.set_string("transaction_id", target_txn.as_str())
    result.set_string("mode", "multi")
    result.set_int("changed_document_count", long<-target_changes.len())
    result.set("changes", changeset.change_entries_to_json(target_changes))
    var response_outcome = protocol.success_response(
        meta.request_id.as_str(), new_revision.as_str(), false, 0, result,
    )
    var receipt_response = response_outcome.response.clone()
    defer: receipt_response.release()
    var transaction_id = string.String.create()
    defer: transaction_id.release()
    transaction_id.append("txn-")
    transaction_id.append(new_revision.as_str())
    var request_hash = request_payload_hash(ref_of(meta))
    defer: request_hash.release()
    var receipt_scope = receipt_scope_for(ref_of(meta), snapshot_revision.as_str())
    defer: receipt_scope.release()
    let published = journal.stage_and_publish(
        ref_of(project), rec_kind, previous_revision.as_str(), st2, target_changes,
        "", transaction_id.as_str(), receipt_scope.as_str(), request_hash.as_str(), receipt_response,
    ) else as failure:
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let _ = published
    let saved_idem = save_dispatch_idempotency(ref_of(project), ref_of(meta), response_outcome) else as failure:
        response_outcome.response.release()
        return outcome_error_with_revision(ref_of(project), ref_of(meta), failure)
    let _ = saved_idem
    return response_outcome


function changeset_from_forward(entries: vec.Vec[changeset.ChangeEntry]) -> vec.Vec[changeset.ChangeEntry]:
    var result = vec.Vec[changeset.ChangeEntry].create()
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let orig = unsafe: read(ep)
        result.push(changeset.ChangeEntry(
            path = string.String.from_str(orig.path.as_str()),
            doc_kind = string.String.from_str(orig.doc_kind.as_str()),
            stable_id = string.String.from_str(orig.stable_id.as_str()),
            exists_before = orig.exists_before,
            exists_after = orig.exists_after,
            before_hash = string.String.from_str(orig.before_hash.as_str()),
            after_hash = string.String.from_str(orig.after_hash.as_str()),
            before_text = string.String.from_str(orig.before_text.as_str()),
            after_text = string.String.from_str(orig.after_text.as_str()),
        ))
        index += 1
    return result


public function dispatch_managed(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> protocol.ResponseOutcome:
    if meta.op.as_str().equal("draft.commit"):
        return dispatch_commit_managed(ref_of(project), ref_of(meta))
    return dispatch_history_managed(ref_of(project), ref_of(meta))
