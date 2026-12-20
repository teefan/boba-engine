## Draft transactions, validation, diffs, atomic publication, recovery, undo.

import std.env as env_mod
import std.fmt as fmt_mod
import std.fs as fs
import std.libc as libc
import std.map as map_mod
import std.path as path_ops
import std.string as string
import std.vec as vec

import boba.dev.candidate as candidate
import boba.dev.changeset as changeset
import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.journal as journal
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.dev.resource_model as resource_model
import boba.dev.runner_client as runner_client
import boba.dev.scenario as scenario_mod
import boba.dev.scene_edits as scene_edits
import boba.dev.state as state_mod
import boba.dev.target as target_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public struct DraftValidation:
    valid: bool
    runner_checked: bool
    diagnostics: json.JsonValue


extending DraftValidation:
    public editable function release() -> void:
        this.diagnostics.release()


function clone_first_array_value(arr: json.JsonValue) -> json.JsonValue:
    if arr.array_len() == 0:
        return json.make_null()
    let first = arr.array_get(0) else:
        return json.make_null()
    return unsafe: read(first).clone()


function find_scene_field_ptr(
    document: ref[scene_mod.SceneSpec],
    node_id: str,
    component_id: str,
    field_id: str,
) -> Option[ptr[scene_mod.SceneField]]:
    let node_index = document.find_node_index(node_id) else:
        return Option[ptr[scene_mod.SceneField]].none()
    let node_ptr = document.nodes.get(node_index) else:
        return Option[ptr[scene_mod.SceneField]].none()
    let node = unsafe: read(node_ptr)
    let comp_index = scene_mod.scene_node_component_index(node, component_id) else:
        return Option[ptr[scene_mod.SceneField]].none()
    let comp_ptr = node.components.get(comp_index) else:
        return Option[ptr[scene_mod.SceneField]].none()
    let comp = unsafe: read(comp_ptr)
    let field_index = scene_mod.scene_field_index(comp, field_id) else:
        return Option[ptr[scene_mod.SceneField]].none()
    let field_ptr = comp.fields.get(field_index) else:
        return Option[ptr[scene_mod.SceneField]].none()
    return Option[ptr[scene_mod.SceneField]].some(value = field_ptr)


function schema_requires_runner_validation(project: ref[project_mod.Project]) -> bool:
    var index: ptr_uint = 0
    while index < project.schema.components.len():
        let item = project.schema.components.get(index) else:
            break
        if unsafe: read(item).custom_validation:
            return true
        index += 1
    return false


function is_playable_scene(project: ref[project_mod.Project], scene_id: str) -> bool:
    if project.playable_scenes.len() == 0:
        return true
    var index: ptr_uint = 0
    while index < project.playable_scenes.len():
        let item = project.playable_scenes.get(index) else:
            break
        if unsafe: read(item).as_str().equal(scene_id):
            return true
        index += 1
    return false


function push_runtime_error_diag(
    diagnostics: ref[json.JsonValue],
    failure: errors.RuntimeError,
) -> void:
    var owned = failure
    var diag = protocol.diag_basic(owned.code.as_str(), owned.message.as_str())
    diagnostics.push(diag)
    owned.release()


function validate_flat_scene(
    project: ref[project_mod.Project],
    document: ref[scene_mod.SceneSpec],
    diagnostics: ref[json.JsonValue],
    resource_snapshot: ptr[json.JsonValue]?,
    resource_fingerprint: str,
) -> Result[bool, errors.RuntimeError]:
    var document_json = scene_mod.scene_to_json(read(document))
    defer: document_json.release()
    var rendered = json.render_json(document_json)
    defer: rendered.release()
    var parsed = json.parse_json(rendered.as_str()) else as failure:
        diagnostics.push(protocol.diag_basic(failure.code.as_str(), failure.message.as_str()))
        failure.release()
        return Result[bool, errors.RuntimeError].success(value = false)
    defer: parsed.release()
    var checked = scene_mod.parse_scene_document(ptr_of(parsed), ptr_of(project.schema)) else as failure:
        diagnostics.push(protocol.diag_basic(failure.code.as_str(), failure.message.as_str()))
        failure.release()
        return Result[bool, errors.RuntimeError].success(value = false)
    checked.release()
    if schema_requires_runner_validation(ref_of(project)):
        var request = scenario_mod.make_validate_request(
            ref_of(project), ptr_of(document_json), resource_snapshot, resource_fingerprint,
        )
        var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        defer: response.release()
        var valid = true
        match unsafe: read(ptr_of(response)).get_bool("valid"):
            Option.some as v:
                valid = v.value
            Option.none:
                pass
        let resp_diags = unsafe: read(ptr_of(response)).get_array("diagnostics")
        match resp_diags:
            Option.some as arr_payload:
                var arr = arr_payload.value
                var idx: ptr_uint = 0
                while idx < unsafe: read(arr).array_len():
                    let diag_ptr = unsafe: read(arr).array_get(idx) else:
                        break
                    diagnostics.push(unsafe: read(diag_ptr).clone())
                    idx += 1
                if unsafe: read(arr).array_len() > 0:
                    valid = false
            Option.none:
                pass
        if not valid:
            return Result[bool, errors.RuntimeError].success(value = false)
    return Result[bool, errors.RuntimeError].success(value = true)


function validate_draft(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Result[DraftValidation, errors.RuntimeError]:
    var diagnostics = json.make_array()
    var valid = true
    var runner_required = schema_requires_runner_validation(ref_of(project))
    var resource_snapshot = json.make_null()
    var snapshot_ok = false
    var res_snapshot_res = resource_model.build_resource_snapshot(
        ref_of(project), true, draft.id.as_str(),
    )
    match res_snapshot_res:
        Result.success as payload:
            resource_snapshot.release()
            resource_snapshot = payload.value
            snapshot_ok = true
        Result.failure as failure:
            var err = failure.error
            diagnostics.push(protocol.diag_basic(err.code.as_str(), err.message.as_str()))
            err.release()
            valid = false
    defer: resource_snapshot.release()
    var resource_fp = string.String.create()
    defer: resource_fp.release()
    var resource_catalog_ready = false
    var resource_catalog = resource_mod.ResourceCatalog.create()
    defer: resource_catalog.release()
    if snapshot_ok:
        var res_cat = resource_mod.resource_catalog_from_snapshot(
            ptr_of(resource_snapshot), ptr_of(project.schema),
        )
        match res_cat:
            Result.success as payload:
                resource_catalog.release()
                resource_catalog = payload.value
                resource_catalog_ready = true
                let fp = resource_mod.resource_snapshot_fingerprint(ptr_of(resource_snapshot))
                resource_fp.release()
                resource_fp = fp
            Result.failure as failure:
                var err = failure.error
                diagnostics.push(protocol.diag_basic(err.code.as_str(), err.message.as_str()))
                err.release()
                valid = false
    var catalog = target_mod.build_draft_catalog(ref_of(project), draft) else as failure:
        diagnostics.release()
        return Result[DraftValidation, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var doc_index: ptr_uint = 0
    while doc_index < draft.documents.len():
        let dp = draft.documents.get(doc_index) else:
            break
        let ddoc = unsafe: read(dp)
        let resolved_opt = composition.resolve_scene_catalog(
            ptr_of(catalog), ddoc.scene_id.as_str(), ptr_of(project.schema),
        )
        var resolved: composition.ResolvedScene
        var resolved_ok = false
        match resolved_opt:
            Result.success as payload:
                resolved = payload.value
                resolved_ok = true
            Result.failure as failure:
                var owned = failure.error
                var diag = protocol.diag_basic(owned.code.as_str(), owned.message.as_str())
                diagnostics.push(diag)
                owned.release()
                valid = false
        if resolved_ok:
            if resource_catalog_ready:
                var ref_check = resource_mod.validate_scene_resource_references(
                    resolved.scene, ptr_of(resource_catalog), ptr_of(project.schema),
                )
                match ref_check:
                    Result.success:
                        pass
                    Result.failure as failure:
                        var err = failure.error
                        diagnostics.push(protocol.diag_basic(err.code.as_str(), err.message.as_str()))
                        err.release()
                        valid = false
            if runner_required and is_playable_scene(ref_of(project), ddoc.scene_id.as_str()):
                let scene_ok = validate_flat_scene(
                    ref_of(project), ref_of(resolved.scene), ref_of(diagnostics),
                    ptr_of(resource_snapshot), resource_fp.as_str(),
                ) else as failure:
                    resolved.release()
                    diagnostics.release()
                    return Result[DraftValidation, errors.RuntimeError].failure(error = failure)
                if not scene_ok:
                    valid = false
            resolved.release()
        doc_index += 1
    return Result[DraftValidation, errors.RuntimeError].success(value = DraftValidation(
        valid = valid,
        runner_checked = runner_required,
        diagnostics = diagnostics,
    ))


function build_draft_evidence(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> json.JsonValue:
    var evidence = json.make_object()
    evidence.set_string("schema_fingerprint", project.schema_fingerprint.as_str())
    evidence.set_string("runner_fingerprint", project.runner_fingerprint.as_str())
    var docs = json.make_array()
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        let ddoc = unsafe: read(dp)
        var obj = json.make_object()
        obj.set_string("scene", ddoc.scene_id.as_str())
        obj.set_string("path", ddoc.path.as_str())
        obj.set_string("base_hash", ddoc.base_hash.as_str())
        var doc_json = composition.scene_document_to_json(ddoc.current_doc)
        var rendered = json.render_json(doc_json)
        var current_hash = io_util.sha256_text(rendered.as_str())
        obj.set_string("current_hash", current_hash.as_str())
        current_hash.release()
        rendered.release()
        doc_json.release()
        docs.push(obj)
        index += 1
    evidence.set("documents", docs)
    var resource_docs = json.make_array()
    var ri: ptr_uint = 0
    while ri < draft.resources.len():
        let rp = draft.resources.get(ri) else:
            break
        let dres = unsafe: read(rp)
        var robj = json.make_object()
        robj.set_string("resource", dres.resource_id.as_str())
        robj.set_string("path", dres.path.as_str())
        robj.set_string("base_hash", dres.base_hash.as_str())
        var rdj = resource_mod.resource_document_to_json(dres.current_doc)
        var rdr = json.render_json(rdj)
        var rhash = io_util.sha256_text(rdr.as_str())
        robj.set_string("current_hash", rhash.as_str())
        rhash.release()
        rdr.release()
        rdj.release()
        resource_docs.push(robj)
        ri += 1
    evidence.set("resource_documents", resource_docs)
    var res_snapshot = resource_model.build_resource_snapshot(ref_of(project), true, draft.id.as_str())
    match res_snapshot:
        Result.success as payload:
            var fp = resource_mod.resource_snapshot_fingerprint(ptr_of(payload.value))
            evidence.set_string("resources_fingerprint", fp.as_str())
            fp.release()
            payload.value.release()
        Result.failure as failure:
            failure.error.release()
            evidence.set_string("resources_fingerprint", "")
    var roots = json.make_array()
    var catalog_res = target_mod.build_draft_catalog(ref_of(project), draft)
    match catalog_res:
        Result.success as payload:
            var catalog = payload.value
            var rindex: ptr_uint = 0
            while rindex < draft.documents.len():
                let dp = draft.documents.get(rindex) else:
                    break
                let ddoc = unsafe: read(dp)
                if is_playable_scene(ref_of(project), ddoc.scene_id.as_str()):
                    let resolved_opt = composition.resolve_scene_catalog(
                        ptr_of(catalog), ddoc.scene_id.as_str(), ptr_of(project.schema),
                    )
                    match resolved_opt:
                        Result.success as rp:
                            var resolved_hash = target_mod.scene_canonical_hash(rp.value.scene)
                            var root_obj = json.make_object()
                            root_obj.set_string("scene", ddoc.scene_id.as_str())
                            root_obj.set_string("resolved_hash", resolved_hash.as_str())
                            resolved_hash.release()
                            rp.value.release()
                            roots.push(root_obj)
                        Result.failure as failure:
                            failure.error.release()
                rindex += 1
            catalog.release()
        Result.failure as failure:
            failure.error.release()
    evidence.set("roots", roots)
    var scenario_ident = candidate.scenario_identity(ref_of(project))
    match scenario_ident:
        Result.success as sp:
            evidence.set_string("scenario_identity", sp.value.as_str())
            sp.value.release()
        Result.failure as sf:
            sf.error.release()
            evidence.set_string("scenario_identity", "")
    var exec_obj = json.make_object()
    exec_obj.set_string("schema_fingerprint", project.schema_fingerprint.as_str())
    exec_obj.set_string("runner_fingerprint", project.runner_fingerprint.as_str())
    evidence.set("executable_identity", exec_obj)
    var cs = changeset.build_changeset(ref_of(project), draft)
    match cs:
        Result.success as cp:
            var cs_json = changeset.change_entries_to_json(cp.value)
            var cs_text = json.render_json(cs_json)
            var cs_hash = io_util.sha256_text(cs_text.as_str())
            evidence.set_string("changeset_fingerprint", cs_hash.as_str())
            cs_hash.release()
            cs_text.release()
            cs_json.release()
            changeset.release_change_entries(ref_of(cp.value))
        Result.failure as cf:
            cf.error.release()
            evidence.set_string("changeset_fingerprint", "")
    return evidence


function draft_documents_to_json(draft: state_mod.Draft) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let doc_ptr = draft.documents.get(index) else:
            break
        let doc = unsafe: read(doc_ptr)
        var obj = json.make_object()
        obj.set_string("path", doc.path.as_str())
        obj.set_string("scene", doc.scene_id.as_str())
        obj.set_string("base_hash", doc.base_hash.as_str())
        arr.push(obj)
        index += 1
    return arr


function remove_draft_at(store: ref[state_mod.DraftStore], index: ptr_uint) -> bool:
    let removed = store.drafts.remove(index)
    match removed:
        Option.some as payload:
            var draft = payload.value
            draft.release()
            return true
        Option.none:
            return false


function require_revision_block(
    request_id: str,
    revision: str,
    draft_version: long,
    has_draft_version: bool,
    code: str,
    message: str,
    target: span[str],
) -> protocol.ResponseOutcome:
    var diag = protocol.diag_with_target(code, message, target)
    return protocol.failure_response(
        request_id, revision, has_draft_version, draft_version,
        protocol.diagnostics_one(diag), 1,
    )


function failure_with_diag(
    meta: ref[protocol.RequestMeta],
    revision: str,
    has_draft: bool,
    draft_version: long,
    diag: json.JsonValue,
) -> protocol.ResponseOutcome:
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version,
        protocol.diagnostics_one(diag), 1,
    )


function diag_with_path(
    code: str,
    message: str,
    target: span[str],
    path: vec.Vec[string.String],
) -> json.JsonValue:
    var diag = protocol.diag_with_target(code, message, target)
    if path.len() > 0:
        diag.set("path", scene_edits.path_to_json(path))
    return diag


public function handle_draft_begin(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    if meta.has_expected_revision and not meta.expected_revision.as_str().equal(st.revision.as_str()):
        var target = array[str, 2]("expected_revision", meta.expected_revision.as_str())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), 0, false,
            "BOBA_STALE_REVISION", "expected revision does not match the committed revision", target.as_span(),
        ))
    var draft_mode = try doc_util.opt_string(ptr_of(meta.args), "mode", "single")
    defer: draft_mode.release()
    if not draft_mode.as_str().equal("single") and not draft_mode.as_str().equal("multi"):
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "draft mode must be single or multi")
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    if scenes.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "project has no scene documents")
    var draft_id = string.String.create()
    defer: draft_id.release()
    if meta.has_transaction and meta.transaction.len() > 0:
        draft_id.append(meta.transaction.as_str())
    else:
        draft_id.append("draft-")
        fmt_mod.append_ulong(ref_of(draft_id), st.next_draft)
    match drafts.find_draft(draft_id.as_str()):
        Option.some:
            var diag = protocol.diag_basic("BOBA_DUPLICATE_ID", "draft transaction already exists")
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
            ))
        Option.none:
            pass
    var used_generated = not (meta.has_transaction and meta.transaction.len() > 0)
    if used_generated:
        st.next_draft += 1ul
    var owner_text = string.String.create()
    if meta.has_owner and meta.owner.len() > 0:
        owner_text.append(meta.owner.as_str())
    else:
        owner_text.append("local")
    var base_scenario_fp = candidate.scenario_identity(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    var draft = state_mod.Draft(
        id = string.String.from_str(draft_id.as_str()),
        owner = owner_text,
        mode = string.String.from_str(draft_mode.as_str()),
        base_revision = string.String.from_str(st.revision.as_str()),
        base_schema_fingerprint = string.String.from_str(project.schema_fingerprint.as_str()),
        base_runner_fingerprint = string.String.from_str(project.runner_fingerprint.as_str()),
        base_scenario_fingerprint = base_scenario_fp,
        version = 0,
        documents = vec.Vec[state_mod.DraftDocument].create(),
        resources = vec.Vec[state_mod.DraftResource].create(),
    )
    var draft_ready = false
    defer:
        if not draft_ready:
            draft.release()
    var scene_index: ptr_uint = 0
    while scene_index < scenes.len():
        let scene_ptr = scenes.get(scene_index) else:
            break
        let loaded = unsafe: read(scene_ptr)
        var base_doc = state_mod.clone_document_authored(loaded.authored, ptr_of(project.schema)) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        var current_doc = state_mod.clone_document_authored(loaded.authored, ptr_of(project.schema)) else as failure:
            base_doc.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        draft.documents.push(state_mod.DraftDocument(
            path = string.String.from_str(loaded.rel_path.as_str()),
            scene_id = string.String.from_str(loaded.id.as_str()),
            base_hash = string.String.from_str(loaded.content_hash.as_str()),
            base_doc = base_doc,
            current_doc = current_doc,
            edit_kind = string.String.create(),
            edit_address = json.make_null(),
            edit_before = json.make_null(),
            edit_after = json.make_null(),
            is_new = false,
        ))
        scene_index += 1
    var loaded_resources = resource_model.load_resource_documents_authored(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resource_model.release_loaded_resources(ref_of(loaded_resources))
    var resource_index: ptr_uint = 0
    while resource_index < loaded_resources.len():
        let rp = loaded_resources.get(resource_index) else:
            break
        let loaded_resource = unsafe: read(rp)
        var base_resource_doc = resource_mod.clone_resource_document_authored(
            loaded_resource.authored, ptr_of(project.schema),
        ) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        var current_resource_doc = resource_mod.clone_resource_document_authored(
            loaded_resource.authored, ptr_of(project.schema),
        ) else as failure:
            base_resource_doc.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        draft.resources.push(state_mod.DraftResource(
            path = string.String.from_str(loaded_resource.rel_path.as_str()),
            resource_id = string.String.from_str(loaded_resource.id.as_str()),
            base_hash = string.String.from_str(loaded_resource.content_hash.as_str()),
            base_doc = base_resource_doc,
            current_doc = current_resource_doc,
            edit_kind = string.String.create(),
            edit_address = json.make_null(),
            edit_before = json.make_null(),
            edit_after = json.make_null(),
            is_new = false,
        ))
        resource_index += 1
    let doc_summary = draft_documents_to_json(draft)
    var result = json.make_object()
    result.set_string("transaction", draft.id.as_str())
    result.set_string("owner", draft.owner.as_str())
    result.set_string("mode", draft.mode.as_str())
    result.set_string("base_revision", draft.base_revision.as_str())
    result.set_string("base_schema_fingerprint", draft.base_schema_fingerprint.as_str())
    result.set_string("base_runner_fingerprint", draft.base_runner_fingerprint.as_str())
    result.set_int("draft_version", draft.version)
    result.set("documents", doc_summary)
    var resource_summary = json.make_array()
    var rs_i: ptr_uint = 0
    while rs_i < draft.resources.len():
        let rp = draft.resources.get(rs_i) else:
            break
        let dr = unsafe: read(rp)
        var ro = json.make_object()
        ro.set_string("resource", dr.resource_id.as_str())
        ro.set_string("path", dr.path.as_str())
        ro.set_string("base_hash", dr.base_hash.as_str())
        resource_summary.push(ro)
        rs_i += 1
    result.set("resources", resource_summary)
    drafts.drafts.push(draft)
    draft_ready = true
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    if used_generated:
        match state_mod.save_state(project.root.as_str(), st):
            Result.failure as failure:
                return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
            Result.success:
                pass
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, 0, result,
    ))


public function handle_property_set(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "property.set requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "property.set requires expected_revision and expected_draft_version")
    let args = ptr_of(meta.args)
    var scene_id = try doc_util.req_string(args, "scene", "property.set args")
    defer: scene_id.release()
    var node_id = try doc_util.req_string(args, "node", "property.set args")
    defer: node_id.release()
    var component_id = try doc_util.req_string(args, "component", "property.set args")
    defer: component_id.release()
    var field_id = try doc_util.req_string(args, "field", "property.set args")
    defer: field_id.release()
    var target_path = try scene_edits.parse_optional_path(args, "path")
    var target_path_released = false
    defer:
        if not target_path_released:
            composition.release_path_vec(ref_of(target_path))
    let value_field = unsafe: read(args).get("value") else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "property.set requires value")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    var path_target = array[str, 4](scene_id.as_str(), node_id.as_str(), component_id.as_str(), field_id.as_str())
    if meta.has_owner and meta.owner.len() > 0 and not meta.owner.as_str().equal(draft.owner.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), draft.version, true,
            "BOBA_NOT_OWNER", "draft owner does not match the request owner", path_target.as_span(),
        ))
    if not meta.expected_revision.as_str().equal(st.revision.as_str()) or not meta.expected_revision.as_str().equal(draft.base_revision.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), draft.version, true,
            "BOBA_STALE_REVISION", "expected revision does not match the current committed revision", path_target.as_span(),
        ))
    if meta.expected_draft_version != draft.version:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), draft.version, true,
            "BOBA_STALE_DRAFT", "expected draft version does not match", path_target.as_span(),
        ))
    if not draft.base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), draft.version, true,
            "BOBA_STALE_SCHEMA", "draft schema no longer matches the project schema", path_target.as_span(),
        ))
    if not draft.base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), draft.version, true,
            "BOBA_RUNNER_MISMATCH", "draft runner binding changed; regenerate and rebuild", path_target.as_span(),
        ))
    let doc_index_opt = target_mod.find_draft_document_index(draft, scene_id.as_str())
    let doc_index = doc_index_opt else:
        let diag = diag_with_path("BOBA_MISSING_TARGET", "scene is not present in the draft", path_target.as_span(), target_path)
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
            meta, st.revision.as_str(), true, draft.version, diag,
        ))
    let ddoc_ptr = draft.documents.get(doc_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft document missing")
    let current_format = unsafe: read(ddoc_ptr).current_doc.format.as_str()
    if current_format.equal(composition.SCENE_FORMAT_V2):
        var catalog = target_mod.build_draft_catalog(ref_of(project), draft) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        defer: catalog.release()
        var resolved = composition.resolve_scene_catalog(
            ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
        ) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        defer: resolved.release()
        let meta_opt = resolved.find_meta_index_vec(target_path, node_id.as_str())
        let meta_index = meta_opt else:
            let diag = diag_with_path("BOBA_MISSING_TARGET", "target path or node not found", path_target.as_span(), target_path)
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                meta, st.revision.as_str(), true, draft.version, diag,
            ))
        let mp = resolved.nodes_meta.get(meta_index) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resolved node metadata missing")
        let flat_id = unsafe: read(mp).flat_id.as_str()
        let node_index_opt = resolved.scene.find_node_index(flat_id)
        let node_index = node_index_opt else:
            let diag = diag_with_path("BOBA_MISSING_TARGET", "resolved node not found", path_target.as_span(), target_path)
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                meta, st.revision.as_str(), true, draft.version, diag,
            ))
        let node_ptr = resolved.scene.nodes.get(node_index) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resolved node missing")
        let node = unsafe: read(node_ptr)
        let comp_index_opt = scene_mod.scene_node_component_index(node, component_id.as_str())
        let comp_index = comp_index_opt else:
            let diag = diag_with_path("BOBA_MISSING_TARGET", "component not found on resolved node", path_target.as_span(), target_path)
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                meta, st.revision.as_str(), true, draft.version, diag,
            ))
        let comp_ptr = node.components.get(comp_index) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resolved component missing")
        let comp = unsafe: read(comp_ptr)
        let field_def_ptr = project.schema.find_field(comp.type_id.as_str(), field_id.as_str()) else:
            let diag = diag_with_path("BOBA_MISSING_TARGET", "field not found on resolved component", path_target.as_span(), target_path)
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                meta, st.revision.as_str(), true, draft.version, diag,
            ))
        let _ = field_def_ptr
        let prov_opt = resolved.find_provenance_vec(target_path, node_id.as_str(), component_id.as_str(), field_id.as_str())
        let prov_ptr = prov_opt else:
            let diag = diag_with_path("BOBA_MISSING_TARGET", "field not found on resolved node", path_target.as_span(), target_path)
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                meta, st.revision.as_str(), true, draft.version, diag,
            ))
        var before_value = unsafe: read(prov_ptr).effective_value.clone()
        var before_json = state_mod.field_value_to_json(before_value)
        before_value.release()
        var decoded_value = value_mod.field_bool(false)
        match project.schema.decode_field_value(
            comp.type_id.as_str(), field_id.as_str(), value_field, true,
        ):
            Result.success as payload:
                decoded_value.release()
                decoded_value = payload.value
            Result.failure as issue_payload:
                var issue = issue_payload.error
                var diag = protocol.diag_validation(issue, path_target.as_span())
                if target_path.len() > 0:
                    diag.set("path", scene_edits.path_to_json(target_path))
                decoded_value.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                    meta, st.revision.as_str(), true, draft.version, diag,
                ))
        let ref_check = resource_model.validate_reference_value(
            ref_of(project), draft, field_def_ptr, decoded_value,
        )
        match ref_check:
            Result.success:
                pass
            Result.failure as failure:
                var err = failure.error
                var diag = protocol.diag_with_target(err.code.as_str(), err.message.as_str(), path_target.as_span())
                if target_path.len() > 0:
                    diag.set("path", scene_edits.path_to_json(target_path))
                err.release()
                decoded_value.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                    meta, st.revision.as_str(), true, draft.version, diag,
                ))
        var after_json = state_mod.field_value_to_json(decoded_value)
        let draft_doc_ref = unsafe: read(ddoc_ptr).current_doc
        let existing_ov = scene_edits.find_override_index_in_document(
            ref_of(draft_doc_ref), target_path, node_id.as_str(), component_id.as_str(), field_id.as_str(),
        )
        var before_override = json.make_null()
        match existing_ov:
            Option.some as ov_index:
                let ovp = unsafe: read(ddoc_ptr).current_doc.overrides.get(ov_index.value) else:
                    before_json.release()
                    after_json.release()
                    decoded_value.release()
                    return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft override missing")
                before_override.release()
                before_override = unsafe: read(ovp).value_json.clone()
                unsafe:
                    read(ovp).value_json.release()
                    read(ovp).value_json = value_field.clone()
            Option.none:
                var ov_path = vec.Vec[string.String].create()
                var pi: ptr_uint = 0
                while pi < target_path.len():
                    let pp = target_path.get(pi) else:
                        break
                    ov_path.push(string.String.from_str(unsafe: read(pp).as_str()))
                    pi += 1
                unsafe: read(ddoc_ptr).current_doc.overrides.push(composition.AuthoredOverride(
                    path = ov_path,
                    node = string.String.from_str(node_id.as_str()),
                    component = string.String.from_str(component_id.as_str()),
                    field = string.String.from_str(field_id.as_str()),
                    value_json = value_field.clone(),
                ))
        unsafe:
            read(ddoc_ptr).edit_kind.release()
            read(ddoc_ptr).edit_kind = string.String.from_str("property.set")
            read(ddoc_ptr).edit_address.release()
            read(ddoc_ptr).edit_address = scene_edits.make_edit_address(
                target_path, node_id.as_str(), component_id.as_str(), comp.type_id.as_str(), field_id.as_str(),
            )
            read(ddoc_ptr).edit_before.release()
            read(ddoc_ptr).edit_before = before_override
            read(ddoc_ptr).edit_after.release()
            read(ddoc_ptr).edit_after = value_field.clone()
        decoded_value.release()
        unsafe: read(draft_ptr).version += 1
        match state_mod.save_drafts(project.root.as_str(), drafts):
            Result.failure as failure:
                return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
            Result.success:
                pass
        var result = json.make_object()
        result.set_string("scene", scene_id.as_str())
        result.set("path", scene_edits.path_to_json(target_path))
        result.set_string("node", node_id.as_str())
        result.set_string("component", component_id.as_str())
        result.set_string("type", comp.type_id.as_str())
        result.set_string("field", field_id.as_str())
        result.set("before", before_json)
        result.set("after", after_json)
        result.set_bool("committed", false)
        result.set_string("kind", "override")
        let new_version = unsafe: read(draft_ptr).version
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
            meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
        ))
    if target_path.len() > 0:
        let diag = diag_with_path("BOBA_MISSING_TARGET", "v1 scene has no instance path", path_target.as_span(), target_path)
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
            meta, st.revision.as_str(), true, draft.version, diag,
        ))
    let doc_copy = unsafe: read(ddoc_ptr).current_doc
    let node_index_opt = scene_edits.find_authored_node_index(ref_of(doc_copy), node_id.as_str())
    let node_index = node_index_opt else:
        let diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "target node, component, or field not found", path_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
            meta, st.revision.as_str(), true, draft.version, diag,
        ))
    let node_copy_ptr = doc_copy.nodes.get(node_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored node missing")
    let node_copy = unsafe: read(node_copy_ptr)
    let comp_index_opt_v1 = scene_edits.find_authored_component_index(node_copy, component_id.as_str())
    let comp_index_v1 = comp_index_opt_v1 else:
        let diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "target node, component, or field not found", path_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
            meta, st.revision.as_str(), true, draft.version, diag,
        ))
    let comp_copy_ptr = doc_copy.nodes.get(node_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored node missing")
    let comp_copy = unsafe: read(comp_copy_ptr)
    let authored_comp_opt = comp_copy.components.get(comp_index_v1)
    let authored_comp_ptr = authored_comp_opt else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored component missing")
    let authored_comp = unsafe: read(authored_comp_ptr)
    let field_def_ptr = project.schema.find_field(authored_comp.type_id.as_str(), field_id.as_str()) else:
        let diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "target node, component, or field not found", path_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
            meta, st.revision.as_str(), true, draft.version, diag,
        ))
    let field_def = unsafe: read(field_def_ptr)
    let field_opt = scene_edits.find_authored_field_index(authored_comp, field_id.as_str())
    var before_value: value_mod.FieldValue
    match field_opt:
        Option.some as fi:
            let fp = authored_comp.fields.get(fi.value) else:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored field missing")
            before_value = unsafe: read(fp).value.clone()
        Option.none:
            if field_def.has_default:
                before_value = field_def.default_value.clone()
            else:
                before_value = value_mod.field_bool(false)
    var before_json = state_mod.field_value_to_json(before_value)
    before_value.release()
    var decoded_value = value_mod.field_bool(false)
    match project.schema.decode_field_value(
        authored_comp.type_id.as_str(), field_id.as_str(), value_field, true,
    ):
        Result.success as payload:
            decoded_value.release()
            decoded_value = payload.value
        Result.failure as issue_payload:
            var issue = issue_payload.error
            var diag = protocol.diag_validation(issue, path_target.as_span())
            decoded_value.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                meta, st.revision.as_str(), true, draft.version, diag,
            ))
    let ref_check_v1 = resource_model.validate_reference_value(
        ref_of(project), draft, ptr_of(field_def), decoded_value,
    )
    match ref_check_v1:
        Result.success:
            pass
        Result.failure as failure:
            var err = failure.error
            var diag = protocol.diag_with_target(err.code.as_str(), err.message.as_str(), path_target.as_span())
            err.release()
            decoded_value.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = failure_with_diag(
                meta, st.revision.as_str(), true, draft.version, diag,
            ))
    var after_json = state_mod.field_value_to_json(decoded_value)
    match field_opt:
        Option.some as fi2:
            let comp_real_ptr = unsafe: read(ddoc_ptr).current_doc.nodes.get(node_index) else:
                before_json.release()
                after_json.release()
                decoded_value.release()
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored node missing")
            let comp_real_opt = unsafe: read(comp_real_ptr).components.get(comp_index_v1)
            let comp_real = comp_real_opt else:
                before_json.release()
                after_json.release()
                decoded_value.release()
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored component missing")
            let field_real_p = unsafe: read(comp_real).fields.get(fi2.value)
            let field_real = field_real_p else:
                before_json.release()
                after_json.release()
                decoded_value.release()
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored field missing")
            unsafe:
                read(field_real).value.release()
                read(field_real).value = decoded_value
        Option.none:
            let comp_real_ptr = unsafe: read(ddoc_ptr).current_doc.nodes.get(node_index) else:
                before_json.release()
                after_json.release()
                decoded_value.release()
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored node missing")
            let comp_real_opt = unsafe: read(comp_real_ptr).components.get(comp_index_v1)
            let comp_real = comp_real_opt else:
                before_json.release()
                after_json.release()
                decoded_value.release()
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "authored component missing")
            unsafe: read(comp_real).fields.push(composition.AuthoredField(
                id = string.String.from_str(field_id.as_str()),
                value = decoded_value,
            ))
    unsafe: read(draft_ptr).version += 1
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    var result = json.make_object()
    result.set_string("scene", scene_id.as_str())
    result.set_string("node", node_id.as_str())
    result.set_string("component", component_id.as_str())
    result.set_string("type", authored_comp.type_id.as_str())
    result.set_string("field", field_id.as_str())
    result.set("before", before_json)
    result.set("after", after_json)
    result.set_bool("committed", false)
    let new_version = unsafe: read(draft_ptr).version
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
    ))


function find_draft_for_meta(
    drafts: ref[state_mod.DraftStore],
    meta: ref[protocol.RequestMeta],
) -> ptr[state_mod.Draft]?:
    let index = drafts.find_draft(meta.transaction.as_str()) else:
        return null
    return drafts.drafts.get(index)


function changed_document_count(changes: vec.Vec[scene_edits.SourceChange]) -> ptr_uint:
    var count: ptr_uint = 0
    var index: ptr_uint = 0
    while index < changes.len():
        let cp = changes.get(index) else:
            break
        let item = unsafe: read(cp)
        var found = false
        var check: ptr_uint = 0
        while check < index:
            let pp = changes.get(check) else:
                break
            if unsafe: read(pp).document_path.as_str().equal(item.document_path.as_str()):
                found = true
                break
            check += 1
        if not found:
            count += 1
        index += 1
    return count


function combined_changed_document_count(
    scene_changes: vec.Vec[scene_edits.SourceChange],
    resource_changes: vec.Vec[resource_model.ResourceSourceChange],
) -> ptr_uint:
    var count: ptr_uint = 0
    var index: ptr_uint = 0
    while index < scene_changes.len():
        let cp = scene_changes.get(index) else:
            break
        let path = unsafe: read(cp).document_path.as_str()
        var found = false
        var check: ptr_uint = 0
        while check < index:
            let pp = scene_changes.get(check) else:
                break
            if unsafe: read(pp).document_path.as_str().equal(path):
                found = true
                break
            check += 1
        if not found:
            count += 1
        index += 1
    index = 0
    while index < resource_changes.len():
        let cp = resource_changes.get(index) else:
            break
        let path = unsafe: read(cp).document_path.as_str()
        var found = false
        var check: ptr_uint = 0
        while check < index:
            let pp = resource_changes.get(check) else:
                break
            if unsafe: read(pp).document_path.as_str().equal(path):
                found = true
                break
            check += 1
        var s: ptr_uint = 0
        while s < scene_changes.len():
            let sp = scene_changes.get(s) else:
                break
            if unsafe: read(sp).document_path.as_str().equal(path):
                found = true
                break
            s += 1
        if not found:
            count += 1
        index += 1
    return count


function append_json_array(dest: ref[json.JsonValue], source: json.JsonValue) -> void:
    var index: ptr_uint = 0
    while index < source.array_len():
        let item = source.array_get(index) else:
            break
        dest.push(unsafe: read(item).clone())
        index += 1


function group_source_changes(changes_json: json.JsonValue) -> json.JsonValue:
    var groups = json.make_array()
    var index: ptr_uint = 0
    while index < changes_json.array_len():
        let cp = changes_json.array_get(index) else:
            break
        var path_text = ""
        match unsafe: read(cp).get_string("path"):
            Option.some as pv:
                path_text = pv.value
            Option.none:
                pass
        var found_index: long = -1
        var gi: ptr_uint = 0
        while gi < groups.array_len():
            let gp = groups.array_get(gi) else:
                break
            match unsafe: read(gp).get_string("path"):
                Option.some as gpv:
                    if gpv.value.equal(path_text):
                        found_index = long<-gi
                        break
                Option.none:
                    pass
            gi += 1
        if found_index < 0:
            var group = json.make_object()
            group.set_string("path", path_text)
            let kind_field = unsafe: read(cp).get("resource")
            var is_resource = kind_field != null
            if is_resource:
                group.set_string("kind", "resource")
                match unsafe: read(cp).get_string("resource"):
                    Option.some as rv:
                        group.set_string("stable_id", rv.value)
                    Option.none:
                        pass
            else:
                group.set_string("kind", "scene")
                match unsafe: read(cp).get_string("scene"):
                    Option.some as sv:
                        group.set_string("stable_id", sv.value)
                    Option.none:
                        pass
            group.set("changes", json.make_array())
            groups.push(group)
            found_index = long<-groups.array_len() - 1
        let found_gp = groups.array_get(ptr_uint<-found_index) else:
            break
        let changes_field = unsafe: read(found_gp).get("changes")
        if changes_field != null:
            unsafe: read(changes_field).push(unsafe: read(cp).clone())
        index += 1
    return groups


function evidence_identity_hash(evidence: json.JsonValue) -> string.String:
    var rendered = json.render_json(evidence)
    defer: rendered.release()
    return io_util.sha256_text(rendered.as_str())


public function handle_draft_validate(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.validate requires transaction")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    let draft = find_draft_for_meta(ref_of(drafts), ref_of(meta)) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    if meta.has_expected_revision and not meta.expected_revision.as_str().equal(st.revision.as_str()):
        var target = array[str, 1]("expected_revision")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft).version, true,
            "BOBA_STALE_REVISION", "expected revision does not match", target.as_span(),
        ))
    if meta.has_expected_draft_version and meta.expected_draft_version != unsafe: read(draft).version:
        var target = array[str, 1]("expected_draft_version")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft).version, true,
            "BOBA_STALE_DRAFT", "expected draft version does not match", target.as_span(),
        ))
    var validation = validate_draft(ref_of(project), unsafe: read(draft)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: validation.release()
    var changes = scene_edits.compute_source_changes(ref_of(project), unsafe: read(draft))
    defer: scene_edits.release_source_changes(ref_of(changes))
    var res_changes = resource_model.compute_resource_source_changes(ref_of(project), unsafe: read(draft))
    defer: resource_model.release_resource_source_changes(ref_of(res_changes))
    var changes_json = scene_edits.source_changes_to_json(changes)
    defer: changes_json.release()
    var res_changes_json = resource_model.resource_source_changes_to_json(res_changes)
    defer: res_changes_json.release()
    append_json_array(ref_of(changes_json), res_changes_json)
    var effective_json = scene_edits.compute_effective_changes(ref_of(project), unsafe: read(draft))
    defer: effective_json.release()
    var resource_effective = resource_model.compute_resource_effective_changes(
        ref_of(project), unsafe: read(draft),
    )
    defer: resource_effective.release()
    append_json_array(ref_of(effective_json), resource_effective)
    var result = json.make_object()
    result.set_bool("valid", validation.valid)
    result.set_bool("runner_checked", validation.runner_checked)
    result.set("diagnostics", validation.diagnostics.clone())
    result.set("changes", changes_json.clone())
    result.set("source_changes", changes_json.clone())
    result.set("effective_changes", effective_json.clone())
    result.set_int("change_count", (long<-changes.len()) + (long<-res_changes.len()))
    result.set_int("effective_change_count", long<-effective_json.array_len())
    result.set_int("changed_document_count", long<-combined_changed_document_count(changes, res_changes))
    result.set_int("draft_version", unsafe: read(draft).version)
    result.set("documents", group_source_changes(changes_json))
    result.set("indirect_effective_changes", effective_json.clone())
    var evidence_json = build_draft_evidence(ref_of(project), unsafe: read(draft))
    result.set("evidence", evidence_json.clone())
    var ev_hash = evidence_identity_hash(evidence_json)
    result.set_string("evidence_identity", ev_hash.as_str())
    ev_hash.release()
    var coverage = json.make_object()
    coverage.set_int("documents", long<-unsafe: read(draft).documents.len())
    coverage.set_int("resources", long<-unsafe: read(draft).resources.len())
    coverage.set_int("changed_documents", long<-combined_changed_document_count(changes, res_changes))
    var affected_roots = json.make_array()
    var doc_i: ptr_uint = 0
    while doc_i < unsafe: read(draft).documents.len():
        let dp = unsafe: read(draft).documents.get(doc_i) else:
            break
        let ddoc = unsafe: read(dp)
        if is_playable_scene(ref_of(project), ddoc.scene_id.as_str()):
            affected_roots.push_string(ddoc.scene_id.as_str())
        doc_i += 1
    coverage.set("affected_playable_roots", affected_roots.clone())
    coverage.set("playable_roots", affected_roots.clone())
    result.set("coverage", coverage)
    result.set("affected_playable_roots", affected_roots)
    evidence_json.release()
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft).version, result,
    ))


public function handle_draft_diff(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.diff requires transaction")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    let draft = find_draft_for_meta(ref_of(drafts), ref_of(meta)) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    var changes = scene_edits.compute_source_changes(ref_of(project), unsafe: read(draft))
    defer: scene_edits.release_source_changes(ref_of(changes))
    var res_changes = resource_model.compute_resource_source_changes(ref_of(project), unsafe: read(draft))
    defer: resource_model.release_resource_source_changes(ref_of(res_changes))
    var changes_json = scene_edits.source_changes_to_json(changes)
    defer: changes_json.release()
    var res_changes_json = resource_model.resource_source_changes_to_json(res_changes)
    defer: res_changes_json.release()
    append_json_array(ref_of(changes_json), res_changes_json)
    var effective_json = scene_edits.compute_effective_changes(ref_of(project), unsafe: read(draft))
    defer: effective_json.release()
    var resource_effective = resource_model.compute_resource_effective_changes(
        ref_of(project), unsafe: read(draft),
    )
    defer: resource_effective.release()
    append_json_array(ref_of(effective_json), resource_effective)
    var result = json.make_object()
    result.set_string("base_revision", unsafe: read(draft).base_revision.as_str())
    result.set_int("draft_version", unsafe: read(draft).version)
    result.set_int("changed_document_count", long<-combined_changed_document_count(changes, res_changes))
    result.set_int("change_count", (long<-changes.len()) + (long<-res_changes.len()))
    result.set("changes", changes_json.clone())
    result.set("source_changes", changes_json.clone())
    result.set("effective_changes", effective_json.clone())
    result.set_int("effective_change_count", long<-effective_json.array_len())
    result.set("documents", group_source_changes(changes_json))
    result.set("indirect_effective_changes", effective_json.clone())
    result.set_string("mode", unsafe: read(draft).mode.as_str())
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft).version, result,
    ))


public function handle_draft_discard(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.discard requires transaction")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    if meta.has_expected_draft_version and meta.expected_draft_version != unsafe: read(draft_ptr).version:
        var target = array[str, 1]("expected_draft_version")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft_ptr).version, true,
            "BOBA_STALE_DRAFT", "expected draft version does not match", target.as_span(),
        ))
    let version_before = unsafe: read(draft_ptr).version
    remove_draft_at(ref_of(drafts), draft_index)
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    var result = json.make_object()
    result.set_bool("discarded", true)
    result.set_string("transaction", meta.transaction.as_str())
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, version_before, result,
    ))


function crash_if_requested(point: str) -> void:
    match env_mod.get("BOBA_TEST_CRASH_POINT"):
        Option.some as configured:
            if configured.value.equal(point):
                if point.equal("after_temp_write"):
                    libc.exit_process(84)
                if point.equal("after_state_save"):
                    libc.exit_process(85)
                if point.equal("after_recovery"):
                    libc.exit_process(86)
                if point.equal("after_rename"):
                    libc.exit_process(87)
                if point.equal("after_draft_remove"):
                    libc.exit_process(88)
        Option.none:
            pass


function authoring_recovery_required(operation: str, detail: str) -> errors.RuntimeError:
    var message = string.String.create()
    message.append("recovery required: ")
    message.append(operation)
    message.append("; recovery evidence preserved: ")
    message.append(detail)
    return errors.RuntimeError(
        code = string.String.from_str("BOBA_RECOVERY_REQUIRED"),
        message = message,
    )


function cleanup_temp_file(path_value: str) -> void:
    match fs.remove(path_value):
        Result.failure as cleanup_failure:
            cleanup_failure.error.release()
        Result.success:
            pass


function publish_document(
    project: ref[project_mod.Project],
    new_state: state_mod.ProjectState,
    kind: str,
    target_rel_path: str,
    new_content: str,
    before_hash: str,
    after_hash: str,
    draft_id: str,
) -> Result[bool, errors.RuntimeError]:
    var target_abs = try project_mod.resolve_existing_path(project.root.as_str(), target_rel_path)
    defer: target_abs.release()
    let directory = path_ops.dirname(target_abs.as_str())
    let stem = path_ops.basename(target_abs.as_str())
    var temp_path = io_util.next_temp_path(directory, stem)
    defer: temp_path.release()
    var recovery_state = state_mod.clone_state(new_state, ptr_of(project.schema)) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    var recovery = state_mod.RecoveryRecord(
        format = string.String.from_str(state_mod.RECOVERY_FORMAT),
        kind = string.String.from_str(kind),
        target_path = string.String.from_str(target_rel_path),
        temp_path = string.String.from_str(temp_path.as_str()),
        before_hash = string.String.from_str(before_hash),
        after_hash = string.String.from_str(after_hash),
        draft_id = string.String.from_str(draft_id),
        new_state = recovery_state,
    )
    let rec_saved = state_mod.save_recovery(project.root.as_str(), recovery) else as failure:
        var rec_var = recovery
        rec_var.release()
        return Result[bool, errors.RuntimeError].failure(error = failure)
    let _ = rec_saved
    recovery.release()
    crash_if_requested("after_recovery")
    match io_util.write_text_durable(temp_path.as_str(), new_content):
        Result.failure as failure:
            cleanup_temp_file(temp_path.as_str())
            let cleared = state_mod.clear_recovery_checked(project.root.as_str())
            match cleared:
                Result.failure as clear_failure:
                    clear_failure.error.release()
                Result.success:
                    pass
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    crash_if_requested("after_temp_write")
    match fs.rename(temp_path.as_str(), target_abs.as_str()):
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            cleanup_temp_file(temp_path.as_str())
            let cleared = state_mod.clear_recovery_checked(project.root.as_str())
            match cleared:
                Result.failure as clear_failure:
                    clear_failure.error.release()
                Result.success:
                    pass
            var message = string.String.create()
            message.append("atomic rename failed for '")
            message.append(target_abs.as_str())
            message.append("': ")
            message.append(detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"), message = message,
            ))
        Result.success:
            pass
    match io_util.flush_directory(directory):
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            var err = authoring_recovery_required("directory sync failed after document rename", detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = err)
        Result.success:
            pass
    crash_if_requested("after_rename")
    match state_mod.save_state(project.root.as_str(), new_state):
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            var err = authoring_recovery_required("state save failed after document publication", detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = err)
        Result.success:
            pass
    crash_if_requested("after_state_save")
    if draft_id.len > 0:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            var detail = string.String.from_str(failure.message.as_str())
            failure.release()
            var err = authoring_recovery_required("draft load failed during commit cleanup", detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = err)
        defer: drafts.release()
        match drafts.find_draft(draft_id):
            Option.some as idx:
                remove_draft_at(ref_of(drafts), idx.value)
                match state_mod.save_drafts(project.root.as_str(), drafts):
                    Result.failure as failure:
                        var detail = string.String.from_str(failure.error.message.as_str())
                        failure.error.release()
                        var err = authoring_recovery_required("draft removal failed during commit cleanup", detail.as_str())
                        detail.release()
                        return Result[bool, errors.RuntimeError].failure(error = err)
                    Result.success:
                        pass
            Option.none:
                pass
    crash_if_requested("after_draft_remove")
    match state_mod.clear_recovery_checked(project.root.as_str()):
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            var err = authoring_recovery_required("recovery record cleanup failed", detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = err)
        Result.success:
            pass
    return Result[bool, errors.RuntimeError].success(value = true)


function recheck_draft_dependencies(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
    changed_doc_path: str,
) -> Result[Option[errors.RuntimeError], errors.RuntimeError]:
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[Option[errors.RuntimeError], errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    if scenes.len() != draft.documents.len():
        var message = string.String.create()
        message.append("project scene document set changed after draft validation; reload and revalidate the draft")
        return Result[Option[errors.RuntimeError], errors.RuntimeError].success(value = Option[errors.RuntimeError].some(
            value = errors.RuntimeError(code = string.String.from_str("BOBA_STALE_DEPENDENCY"), message = message),
        ))
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        let ddoc = unsafe: read(dp)
        let loaded_index_opt = project_mod.find_loaded_scene(scenes, ddoc.scene_id.as_str())
        let loaded_index = loaded_index_opt else:
            var message = string.String.create()
            message.append("dependency scene '")
            message.append(ddoc.scene_id.as_str())
            message.append("' disappeared after draft validation")
            return Result[Option[errors.RuntimeError], errors.RuntimeError].success(value = Option[errors.RuntimeError].some(
                value = errors.RuntimeError(code = string.String.from_str("BOBA_STALE_DEPENDENCY"), message = message),
            ))
        let lp = scenes.get(loaded_index) else:
            return doc_util.fail[Option[errors.RuntimeError]]("BOBA_INTERNAL", "loaded scene missing")
        let loaded = unsafe: read(lp)
        if not loaded.content_hash.as_str().equal(ddoc.base_hash.as_str()):
            var message = string.String.create()
            var code = "BOBA_STALE_DEPENDENCY"
            if ddoc.path.as_str().equal(changed_doc_path):
                code = "BOBA_CONFLICT"
                message.append("source document changed outside Boba")
            else:
                message.append("dependency scene '")
                message.append(ddoc.scene_id.as_str())
                message.append("' changed outside Boba after validation; reload and revalidate")
            return Result[Option[errors.RuntimeError], errors.RuntimeError].success(value = Option[errors.RuntimeError].some(
                value = errors.RuntimeError(code = string.String.from_str(code), message = message),
            ))
        index += 1
    var loaded_resources = resource_model.load_resource_documents_authored(ref_of(project)) else as failure:
        return Result[Option[errors.RuntimeError], errors.RuntimeError].failure(error = failure)
    defer: resource_model.release_loaded_resources(ref_of(loaded_resources))
    if loaded_resources.len() != draft.resources.len():
        var message = string.String.create()
        message.append("project resource document set changed after draft validation; reload and revalidate the draft")
        return Result[Option[errors.RuntimeError], errors.RuntimeError].success(value = Option[errors.RuntimeError].some(
            value = errors.RuntimeError(code = string.String.from_str("BOBA_STALE_DEPENDENCY"), message = message),
        ))
    var rindex: ptr_uint = 0
    while rindex < draft.resources.len():
        let rdp = draft.resources.get(rindex) else:
            break
        let dres = unsafe: read(rdp)
        var found_resource = false
        var lrindex: ptr_uint = 0
        while lrindex < loaded_resources.len():
            let lrp = loaded_resources.get(lrindex) else:
                break
            let loaded_res = unsafe: read(lrp)
            if loaded_res.id.as_str().equal(dres.resource_id.as_str()):
                found_resource = true
                if not loaded_res.content_hash.as_str().equal(dres.base_hash.as_str()) or
                    not loaded_res.rel_path.as_str().equal(dres.path.as_str()):
                    var message = string.String.create()
                    var code = "BOBA_STALE_DEPENDENCY"
                    if dres.path.as_str().equal(changed_doc_path):
                        code = "BOBA_CONFLICT"
                        message.append("source resource document changed outside Boba")
                    else:
                        message.append("dependency resource '")
                        message.append(dres.resource_id.as_str())
                        message.append("' changed or moved outside Boba after validation; reload and revalidate")
                    return Result[Option[errors.RuntimeError], errors.RuntimeError].success(value = Option[errors.RuntimeError].some(
                        value = errors.RuntimeError(code = string.String.from_str(code), message = message),
                    ))
                break
            lrindex += 1
        if not found_resource:
            var message = string.String.create()
            message.append("dependency resource '")
            message.append(dres.resource_id.as_str())
            message.append("' disappeared after draft validation")
            return Result[Option[errors.RuntimeError], errors.RuntimeError].success(value = Option[errors.RuntimeError].some(
                value = errors.RuntimeError(code = string.String.from_str("BOBA_STALE_DEPENDENCY"), message = message),
            ))
        rindex += 1
    return Result[Option[errors.RuntimeError], errors.RuntimeError].success(value = Option[errors.RuntimeError].none())


public function handle_draft_commit(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.commit requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.commit requires expected_revision and expected_draft_version")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    let draft = find_draft_for_meta(ref_of(drafts), ref_of(meta)) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    var draft_ptr = draft
    var target_path = array[str, 1]("transaction")
    if meta.has_owner and meta.owner.len() > 0 and not meta.owner.as_str().equal(unsafe: read(draft_ptr).owner.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft_ptr).version, true,
            "BOBA_NOT_OWNER", "draft owner does not match", target_path.as_span(),
        ))
    if not meta.expected_revision.as_str().equal(st.revision.as_str()) or not meta.expected_revision.as_str().equal(unsafe: read(draft_ptr).base_revision.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft_ptr).version, true,
            "BOBA_STALE_REVISION", "competing stale draft cannot commit", target_path.as_span(),
        ))
    if meta.expected_draft_version != unsafe: read(draft_ptr).version:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft_ptr).version, true,
            "BOBA_STALE_DRAFT", "expected draft version does not match", target_path.as_span(),
        ))
    if not unsafe: read(draft_ptr).base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft_ptr).version, true,
            "BOBA_STALE_SCHEMA", "draft schema no longer matches the project schema", target_path.as_span(),
        ))
    if not unsafe: read(draft_ptr).base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), unsafe: read(draft_ptr).version, true,
            "BOBA_RUNNER_MISMATCH", "runner binding changed; regenerate and rebuild", target_path.as_span(),
        ))
    var changes = scene_edits.compute_source_changes(ref_of(project), unsafe: read(draft_ptr))
    defer: scene_edits.release_source_changes(ref_of(changes))
    var res_changes = resource_model.compute_resource_source_changes(ref_of(project), unsafe: read(draft_ptr))
    defer: resource_model.release_resource_source_changes(ref_of(res_changes))
    if changes.len() == 0 and res_changes.len() == 0:
        var diag = protocol.diag_basic("BOBA_EMPTY_TRANSACTION", "draft has no authored changes")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    if combined_changed_document_count(changes, res_changes) > 1:
        var diag = protocol.diag_basic("BOBA_MULTI_DOCUMENT_UNSUPPORTED", "multi-document transactions are not supported")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    if changes.len() + res_changes.len() != 1:
        var diag = protocol.diag_basic("BOBA_MULTI_CHANGE_UNSUPPORTED", "commit supports one authored source change")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    var validation = validate_draft(ref_of(project), unsafe: read(draft_ptr)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: validation.release()
    if not validation.valid:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            validation.diagnostics.clone(), 1,
        ))
    var commit_evidence = build_draft_evidence(ref_of(project), unsafe: read(draft_ptr))
    defer: commit_evidence.release()
    var combined_changes_json = scene_edits.source_changes_to_json(changes)
    defer: combined_changes_json.release()
    var res_changes_json = resource_model.resource_source_changes_to_json(res_changes)
    defer: res_changes_json.release()
    append_json_array(ref_of(combined_changes_json), res_changes_json)
    if res_changes.len() == 1:
        let rchange_ptr = res_changes.get(0) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resource change missing")
        let rchange = unsafe: read(rchange_ptr)
        let dres_index_opt = resource_model.find_draft_resource_index(
            unsafe: read(draft_ptr), rchange.resource_id.as_str(),
        )
        let dres_index = dres_index_opt else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "changed resource is not in the draft")
        let dres_ptr = unsafe: read(draft_ptr).resources.get(dres_index) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "changed resource missing")
        let dres = unsafe: read(dres_ptr)
        var doc_json = resource_mod.resource_document_to_json(dres.current_doc)
        defer: doc_json.release()
        var rendered = json.render_json_pretty(doc_json)
        defer: rendered.release()
        rendered.push_byte(10)
        var after_hash = io_util.sha256_text(rendered.as_str())
        defer: after_hash.release()
        let stale_opt = recheck_draft_dependencies(
            ref_of(project), unsafe: read(draft_ptr), dres.path.as_str(),
        ) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        match stale_opt:
            Option.some as stale_err:
                var diag = protocol.diag_basic(stale_err.value.code.as_str(), stale_err.value.message.as_str())
                stale_err.value.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
                    protocol.diagnostics_one(diag), 1,
                ))
            Option.none:
                pass
        var target_abs = try project_mod.resolve_existing_path(project.root.as_str(), dres.path.as_str())
        defer: target_abs.release()
        var before_disk_text = fs.read_text(target_abs.as_str()) else as failure:
            var read_msg = string.String.create()
            read_msg.append("cannot read source resource document: ")
            read_msg.append(failure.message.as_str())
            failure.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"), message = read_msg,
            ))
        defer: before_disk_text.release()
        var current_disk_hash = io_util.sha256_text(before_disk_text.as_str())
        defer: current_disk_hash.release()
        if not current_disk_hash.as_str().equal(dres.base_hash.as_str()):
            var diag = protocol.diag_with_target("BOBA_CONFLICT", "source resource document changed outside Boba", array[str, 1](dres.path.as_str()).as_span())
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
                protocol.diagnostics_one(diag), 1,
            ))
        var new_revision = st.next_revision_id()
        defer: new_revision.release()
        var previous_revision = string.String.from_str(st.revision.as_str())
        defer: previous_revision.release()
        var before_document_json = resource_mod.resource_document_to_json(dres.base_doc)
        var after_document_json = resource_mod.resource_document_to_json(dres.current_doc)
        var single_entries = vec.Vec[changeset.ChangeEntry].create()
        defer: changeset.release_change_entries(ref_of(single_entries))
        single_entries.push(changeset.ChangeEntry(
            path = string.String.from_str(dres.path.as_str()),
            doc_kind = string.String.from_str("resource"),
            stable_id = string.String.from_str(dres.resource_id.as_str()),
            exists_before = true,
            exists_after = true,
            before_hash = string.String.from_str(dres.base_hash.as_str()),
            after_hash = string.String.from_str(after_hash.as_str()),
            before_text = string.String.from_str(before_disk_text.as_str()),
            after_text = string.String.from_str(rendered.as_str()),
        ))
        var single_changes = changeset.change_entries_to_json(single_entries)
        var rec = state_mod.CommitRecord(
            revision = string.String.from_str(new_revision.as_str()),
            previous = string.String.from_str(previous_revision.as_str()),
            kind = string.String.from_str("commit"),
            path = string.String.from_str(dres.path.as_str()),
            scene = string.String.from_str(dres.resource_id.as_str()),
            node = string.String.from_str(dres.resource_id.as_str()),
            component = string.String.create(),
            type_id = string.String.from_str(rchange.type_id.as_str()),
            field = string.String.from_str(rchange.field.as_str()),
            before_value = value_mod.field_bool(false),
            after_value = value_mod.field_bool(false),
            before_hash = string.String.from_str(dres.base_hash.as_str()),
            after_hash = string.String.from_str(after_hash.as_str()),
            undo_of = string.String.create(),
            edit_kind = string.String.from_str(rchange.kind.as_str()),
            before_document = before_document_json,
            after_document = after_document_json,
            txn_id = string.String.from_str(new_revision.as_str()),
            redo_of = string.String.create(),
            changes = single_changes,
        )
        st.history.push(rec)
        clear_redo_stack(ref_of(st))
        st.revision.release()
        st.revision = string.String.from_str(new_revision.as_str())
        st.next_revision += 1ul
        let publish = try publish_document(
            ref_of(project),
            st,
            "commit",
            dres.path.as_str(),
            rendered.as_str(),
            dres.base_hash.as_str(),
            after_hash.as_str(),
            meta.transaction.as_str(),
        )
        let _ = publish
        var result = json.make_object()
        result.set_bool("committed", true)
        result.set_string("revision", new_revision.as_str())
        result.set_string("previous_revision", previous_revision.as_str())
        result.set_string("path", dres.path.as_str())
        result.set_string("resource", dres.resource_id.as_str())
        result.set_string("kind", rchange.kind.as_str())
        result.set("change", clone_first_array_value(combined_changes_json))
        result.set("source_changes", combined_changes_json.clone())
        result.set("evidence", commit_evidence.clone())
        result.set_string("transaction", meta.transaction.as_str())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
            meta.request_id.as_str(), new_revision.as_str(), false, 0, result,
        ))
    let change_ptr = changes.get(0) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "change missing")
    let change = unsafe: read(change_ptr)
    let changed_doc_index_opt = target_mod.find_draft_document_index(unsafe: read(draft_ptr), change.scene.as_str())
    let changed_doc_index = changed_doc_index_opt else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "changed document is not in the draft")
    let changed_doc_ptr = unsafe: read(draft_ptr).documents.get(changed_doc_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "changed document missing")
    let changed_doc = unsafe: read(changed_doc_ptr)
    var doc_json = composition.scene_document_to_json(changed_doc.current_doc)
    defer: doc_json.release()
    var rendered = json.render_json_pretty(doc_json)
    defer: rendered.release()
    rendered.push_byte(10)
    var after_hash = io_util.sha256_text(rendered.as_str())
    defer: after_hash.release()
    let stale_opt = recheck_draft_dependencies(
        ref_of(project), unsafe: read(draft_ptr), changed_doc.path.as_str(),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    match stale_opt:
        Option.some as stale_err:
            var diag = protocol.diag_basic(stale_err.value.code.as_str(), stale_err.value.message.as_str())
            stale_err.value.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
                protocol.diagnostics_one(diag), 1,
            ))
        Option.none:
            pass
    var target_abs = try project_mod.resolve_existing_path(project.root.as_str(), changed_doc.path.as_str())
    defer: target_abs.release()
    var before_disk_text = fs.read_text(target_abs.as_str()) else as failure:
        var read_msg = string.String.create()
        read_msg.append("cannot read source scene document: ")
        read_msg.append(failure.message.as_str())
        failure.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_IO"), message = read_msg,
        ))
    defer: before_disk_text.release()
    var current_disk_hash = io_util.sha256_text(before_disk_text.as_str())
    defer: current_disk_hash.release()
    if not current_disk_hash.as_str().equal(changed_doc.base_hash.as_str()):
        var diag = protocol.diag_with_target("BOBA_CONFLICT", "source document changed outside Boba", array[str, 1](changed_doc.path.as_str()).as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    var new_revision = st.next_revision_id()
    defer: new_revision.release()
    var previous_revision = string.String.from_str(st.revision.as_str())
    defer: previous_revision.release()
    var before_document_json = composition.scene_document_to_json(changed_doc.base_doc)
    var after_document_json = composition.scene_document_to_json(changed_doc.current_doc)
    var single_entries = vec.Vec[changeset.ChangeEntry].create()
    defer: changeset.release_change_entries(ref_of(single_entries))
    single_entries.push(changeset.ChangeEntry(
        path = string.String.from_str(changed_doc.path.as_str()),
        doc_kind = string.String.from_str("scene"),
        stable_id = string.String.from_str(changed_doc.scene_id.as_str()),
        exists_before = true,
        exists_after = true,
        before_hash = string.String.from_str(changed_doc.base_hash.as_str()),
        after_hash = string.String.from_str(after_hash.as_str()),
        before_text = string.String.from_str(before_disk_text.as_str()),
        after_text = string.String.from_str(rendered.as_str()),
    ))
    var single_changes = changeset.change_entries_to_json(single_entries)
    var rec = state_mod.CommitRecord(
        revision = string.String.from_str(new_revision.as_str()),
        previous = string.String.from_str(previous_revision.as_str()),
        kind = string.String.from_str("commit"),
        path = string.String.from_str(changed_doc.path.as_str()),
        scene = string.String.from_str(change.scene.as_str()),
        node = string.String.from_str(change.node.as_str()),
        component = string.String.from_str(change.component.as_str()),
        type_id = string.String.from_str(change.type_id.as_str()),
        field = string.String.from_str(change.field.as_str()),
        before_value = value_mod.field_bool(false),
        after_value = value_mod.field_bool(false),
        before_hash = string.String.from_str(changed_doc.base_hash.as_str()),
        after_hash = string.String.from_str(after_hash.as_str()),
        undo_of = string.String.create(),
        edit_kind = string.String.from_str(change.kind.as_str()),
        before_document = before_document_json,
        after_document = after_document_json,
        txn_id = string.String.from_str(new_revision.as_str()),
        redo_of = string.String.create(),
        changes = single_changes,
    )
    st.history.push(rec)
    clear_redo_stack(ref_of(st))
    st.revision.release()
    st.revision = string.String.from_str(new_revision.as_str())
    st.next_revision += 1ul
    let publish = try publish_document(
        ref_of(project),
        st,
        "commit",
        changed_doc.path.as_str(),
        rendered.as_str(),
        changed_doc.base_hash.as_str(),
        after_hash.as_str(),
        meta.transaction.as_str(),
    )
    let _ = publish
    var result = json.make_object()
    result.set_bool("committed", true)
    result.set_string("revision", new_revision.as_str())
    result.set_string("previous_revision", previous_revision.as_str())
    result.set_string("path", changed_doc.path.as_str())
    result.set_string("scene", change.scene.as_str())
    result.set("change", clone_first_array_value(combined_changes_json))
    result.set("source_changes", combined_changes_json.clone())
    result.set("evidence", commit_evidence.clone())
    result.set_string("transaction", meta.transaction.as_str())
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), new_revision.as_str(), false, 0, result,
    ))


function history_playable_root_ids(
    project: ref[project_mod.Project],
    catalog: ptr[composition.SceneCatalog],
) -> vec.Vec[string.String]:
    var roots = vec.Vec[string.String].create()
    if project.playable_scenes.len() > 0:
        var index: ptr_uint = 0
        while index < project.playable_scenes.len():
            let ip = project.playable_scenes.get(index) else:
                break
            roots.push(string.String.from_str(unsafe: read(ip).as_str()))
            index += 1
        return roots
    let catalog_ref = unsafe: read(catalog)
    var eindex: ptr_uint = 0
    while eindex < catalog_ref.entries.len():
        let ep = catalog_ref.entries.get(eindex) else:
            break
        roots.push(string.String.from_str(unsafe: read(ep).id.as_str()))
        eindex += 1
    return roots


function history_diag(
    code: str,
    message: str,
    root_id: str,
    cause_code: str,
    cause_message: str,
    details: json.JsonValue,
) -> json.JsonValue:
    var diag = protocol.diag_basic(code, message)
    diag.set_string("root", root_id)
    var cause = json.make_object()
    cause.set_string("code", cause_code)
    cause.set_string("message", cause_message)
    diag.set("cause", cause)
    if not details.is_null():
        diag.set("details", details.clone())
    return diag


function revalidate_history_restoration(
    project: ref[project_mod.Project],
    restored: composition.AuthoredScene,
) -> Result[Option[json.JsonValue], errors.RuntimeError]:
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    var catalog = composition.SceneCatalog.create()
    defer: catalog.release()
    var restored_id = restored.id.as_str()
    var index: ptr_uint = 0
    while index < scenes.len():
        let sp = scenes.get(index) else:
            break
        let loaded = unsafe: read(sp)
        if loaded.id.as_str().equal(restored_id):
            index += 1
            continue
        var added = composition.scene_catalog_add(ref_of(catalog), loaded.authored, ptr_of(project.schema)) else as failure:
            return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    var add_restored = composition.scene_catalog_add(ref_of(catalog), restored, ptr_of(project.schema)) else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    let _ = add_restored
    var resource_snapshot = resource_model.build_resource_snapshot(ref_of(project), false, "") else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    defer: resource_snapshot.release()
    var resource_catalog = resource_mod.resource_catalog_from_snapshot(
        ptr_of(resource_snapshot), ptr_of(project.schema),
    ) else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    defer: resource_catalog.release()
    var resource_fp = resource_mod.resource_snapshot_fingerprint(ptr_of(resource_snapshot))
    defer: resource_fp.release()
    var roots = history_playable_root_ids(ref_of(project), ptr_of(catalog))
    defer:
        var ri: ptr_uint = 0
        while ri < roots.len():
            let rp = roots.get(ri) else:
                break
            unsafe: read(rp).release()
            ri += 1
        roots.release()
    var runner_required = schema_requires_runner_validation(ref_of(project))
    var rindex: ptr_uint = 0
    while rindex < roots.len():
        let rp = roots.get(rindex) else:
            break
        let root_id = unsafe: read(rp).as_str()
        var resolved_opt = composition.resolve_scene_catalog(
            ptr_of(catalog), root_id, ptr_of(project.schema),
        )
        var resolved: composition.ResolvedScene
        var resolved_ok = false
        match resolved_opt:
            Result.success as payload:
                resolved = payload.value
                resolved_ok = true
            Result.failure as failure:
                var cause_code = string.String.from_str(failure.error.code.as_str())
                var cause_message = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                var message = string.String.create()
                message.append("undo would make playable root '")
                message.append(root_id)
                message.append("' unresolvable: ")
                message.append(cause_code.as_str())
                message.append(": ")
                message.append(cause_message.as_str())
                let diag = history_diag(
                    "BOBA_INVARIANT", message.as_str(), root_id,
                    cause_code.as_str(), cause_message.as_str(), json.make_null(),
                )
                message.release()
                cause_code.release()
                cause_message.release()
                return Result[Option[json.JsonValue], errors.RuntimeError].success(
                    value = Option[json.JsonValue].some(value = diag),
                )
        if resolved_ok:
            var ref_check = resource_mod.validate_scene_resource_references(
                resolved.scene, ptr_of(resource_catalog), ptr_of(project.schema),
            )
            match ref_check:
                Result.success:
                    pass
                Result.failure as failure:
                    var err = failure.error
                    var code_s = string.String.from_str(err.code.as_str())
                    var message_s = string.String.from_str(err.message.as_str())
                    err.release()
                    var msg = string.String.create()
                    msg.append("undo would break resource references for playable root '")
                    msg.append(root_id)
                    msg.append("': ")
                    msg.append(message_s.as_str())
                    let diag = history_diag(
                        "BOBA_INVARIANT", msg.as_str(), root_id,
                        code_s.as_str(), message_s.as_str(), json.make_null(),
                    )
                    msg.release()
                    code_s.release()
                    message_s.release()
                    resolved.release()
                    return Result[Option[json.JsonValue], errors.RuntimeError].success(
                        value = Option[json.JsonValue].some(value = diag),
                    )
            if runner_required and is_playable_scene(ref_of(project), root_id):
                var diagnostics = json.make_array()
                var root_valid = validate_flat_scene(
                    ref_of(project), ref_of(resolved.scene), ref_of(diagnostics),
                    ptr_of(resource_snapshot), resource_fp.as_str(),
                ) else as failure:
                    resolved.release()
                    diagnostics.release()
                    return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
                if not root_valid:
                    var cause_code = string.String.from_str("BOBA_INVARIANT")
                    var cause_message = string.String.from_str("playable root failed runtime validation")
                    if diagnostics.array_len() > 0:
                        var first_ptr = diagnostics.array_get(0)
                        if first_ptr != null:
                            let first = first_ptr
                            match unsafe: read(first).get_string("code"):
                                Option.some as value:
                                    cause_code.release()
                                    cause_code = string.String.from_str(value.value)
                                Option.none:
                                    pass
                            match unsafe: read(first).get_string("message"):
                                Option.some as value:
                                    cause_message.release()
                                    cause_message = string.String.from_str(value.value)
                                Option.none:
                                    pass
                    var message = string.String.create()
                    message.append("undo would violate invariants for playable root '")
                    message.append(root_id)
                    message.append("': ")
                    message.append(cause_code.as_str())
                    message.append(": ")
                    message.append(cause_message.as_str())
                    let diag = history_diag(
                        "BOBA_INVARIANT", message.as_str(), root_id,
                        cause_code.as_str(), cause_message.as_str(), diagnostics,
                    )
                    message.release()
                    cause_code.release()
                    cause_message.release()
                    diagnostics.release()
                    resolved.release()
                    return Result[Option[json.JsonValue], errors.RuntimeError].success(
                        value = Option[json.JsonValue].some(value = diag),
                    )
                diagnostics.release()
            resolved.release()
        rindex += 1
    return Result[Option[json.JsonValue], errors.RuntimeError].success(value = Option[json.JsonValue].none())


function revalidate_resource_restoration(
    project: ref[project_mod.Project],
    restored: resource_mod.AuthoredResource,
    restored_path: str,
) -> Result[Option[json.JsonValue], errors.RuntimeError]:
    var loaded = resource_model.load_resource_documents_authored(ref_of(project)) else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    defer: resource_model.release_loaded_resources(ref_of(loaded))
    var catalog = resource_mod.ResourceCatalog.create()
    defer: catalog.release()
    var index: ptr_uint = 0
    while index < loaded.len():
        let lp = loaded.get(index) else:
            break
        let item = unsafe: read(lp)
        if not item.id.as_str().equal(restored.id.as_str()):
            let added = resource_mod.resource_catalog_add(
                ref_of(catalog), item.authored, ptr_of(project.schema), item.rel_path.as_str(),
            ) else as failure:
                return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
            let _ = added
        index += 1
    let restored_check = resource_mod.validate_resource_catalog(
        ptr_of(catalog), ptr_of(project.schema),
    )
    let added_restored = resource_mod.resource_catalog_add(
        ref_of(catalog), restored, ptr_of(project.schema), restored_path,
    ) else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    let _ = added_restored
    let catalog_valid = resource_mod.validate_resource_catalog(
        ptr_of(catalog), ptr_of(project.schema),
    )
    match catalog_valid:
        Result.success:
            pass
        Result.failure as failure:
            var err = failure.error
            var code_s = string.String.from_str(err.code.as_str())
            var msg_s = string.String.from_str(err.message.as_str())
            err.release()
            var msg = string.String.create()
            msg.append("undo would violate resource validation for '")
            msg.append(restored.id.as_str())
            msg.append("': ")
            msg.append(msg_s.as_str())
            let diag = history_diag(
                "BOBA_INVARIANT", msg.as_str(), restored.id.as_str(),
                code_s.as_str(), msg_s.as_str(), json.make_null(),
            )
            msg.release()
            code_s.release()
            msg_s.release()
            return Result[Option[json.JsonValue], errors.RuntimeError].success(
                value = Option[json.JsonValue].some(value = diag),
            )
    let _ = restored_check
    var snapshot = resource_mod.resource_snapshot_to_json(
        ptr_of(catalog), ptr_of(project.schema),
    ) else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    defer: snapshot.release()
    var resource_fp = resource_mod.resource_snapshot_fingerprint(ptr_of(snapshot))
    defer: resource_fp.release()
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    var runner_required = schema_requires_runner_validation(ref_of(project))
    var sindex: ptr_uint = 0
    while sindex < scenes.len():
        let sp = scenes.get(sindex) else:
            break
        let loaded_scene = unsafe: read(sp)
        let refs_check = resource_mod.validate_scene_resource_references(
            loaded_scene.document, ptr_of(catalog), ptr_of(project.schema),
        )
        match refs_check:
            Result.success:
                pass
            Result.failure as failure:
                var err = failure.error
                var code_s = string.String.from_str(err.code.as_str())
                var msg_s = string.String.from_str(err.message.as_str())
                err.release()
                var msg = string.String.create()
                msg.append("undo would break resource references for '")
                msg.append(loaded_scene.id.as_str())
                msg.append("': ")
                msg.append(msg_s.as_str())
                let diag = history_diag(
                    "BOBA_INVARIANT", msg.as_str(), loaded_scene.id.as_str(),
                    code_s.as_str(), msg_s.as_str(), json.make_null(),
                )
                msg.release()
                code_s.release()
                msg_s.release()
                return Result[Option[json.JsonValue], errors.RuntimeError].success(
                    value = Option[json.JsonValue].some(value = diag),
                )
        if runner_required and is_playable_scene(ref_of(project), loaded_scene.id.as_str()):
            var diagnostics = json.make_array()
            var root_valid = validate_flat_scene(
                ref_of(project), ref_of(loaded_scene.document), ref_of(diagnostics),
                ptr_of(snapshot), resource_fp.as_str(),
            ) else as failure:
                diagnostics.release()
                return Result[Option[json.JsonValue], errors.RuntimeError].failure(error = failure)
            if not root_valid:
                var cause_code = string.String.from_str("BOBA_INVARIANT")
                var cause_message = string.String.from_str("playable root failed runtime validation")
                if diagnostics.array_len() > 0:
                    var first_ptr = diagnostics.array_get(0)
                    if first_ptr != null:
                        match unsafe: read(first_ptr).get_string("code"):
                            Option.some as value:
                                cause_code.release()
                                cause_code = string.String.from_str(value.value)
                            Option.none:
                                pass
                        match unsafe: read(first_ptr).get_string("message"):
                            Option.some as value:
                                cause_message.release()
                                cause_message = string.String.from_str(value.value)
                            Option.none:
                                pass
                var msg = string.String.create()
                msg.append("undo would violate invariants for playable root '")
                msg.append(loaded_scene.id.as_str())
                msg.append("': ")
                msg.append(cause_code.as_str())
                msg.append(": ")
                msg.append(cause_message.as_str())
                let diag = history_diag(
                    "BOBA_INVARIANT", msg.as_str(), loaded_scene.id.as_str(),
                    cause_code.as_str(), cause_message.as_str(), diagnostics,
                )
                msg.release()
                cause_code.release()
                cause_message.release()
                diagnostics.release()
                return Result[Option[json.JsonValue], errors.RuntimeError].success(
                    value = Option[json.JsonValue].some(value = diag),
                )
            diagnostics.release()
        sindex += 1
    return Result[Option[json.JsonValue], errors.RuntimeError].success(value = Option[json.JsonValue].none())


public function handle_history_undo(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    if meta.has_expected_revision and not meta.expected_revision.as_str().equal(st.revision.as_str()):
        var target = array[str, 1]("expected_revision")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = require_revision_block(
            meta.request_id.as_str(), st.revision.as_str(), 0, false,
            "BOBA_STALE_REVISION", "expected revision does not match", target.as_span(),
        ))
    if st.history.len() == 0:
        var diag = protocol.diag_basic("BOBA_NOTHING_TO_UNDO", "no committed change to undo")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    let rec_ptr = st.history.last() else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "history missing")
    let rec = unsafe: read(rec_ptr)
    if not rec.revision.as_str().equal(st.revision.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_REVISION", "history head is not the current revision")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    var target_abs = try project_mod.resolve_existing_path(project.root.as_str(), rec.path.as_str())
    defer: target_abs.release()
    var current_hash = io_util.sha256_file(target_abs.as_str()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: current_hash.release()
    if not current_hash.as_str().equal(rec.after_hash.as_str()):
        var diag = protocol.diag_basic("BOBA_CONFLICT", "source document changed outside Boba")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    if not rec.before_document.is_null() and not rec.after_document.is_null():
        var doc_format = ""
        match rec.before_document.get_string("format"):
            Option.some as fv:
                doc_format = fv.value
            Option.none:
                pass
        if doc_format.equal(resource_mod.RESOURCE_FORMAT):
            var resource_before_copy = rec.before_document.clone()
            defer: resource_before_copy.release()
            var restored_resource = resource_mod.parse_resource_document_authored(
                ptr_of(resource_before_copy), ptr_of(project.schema),
            ) else as failure:
                var diag = protocol.diag_basic(failure.code.as_str(), failure.message.as_str())
                failure.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
                ))
            defer: restored_resource.release()
            let res_history_check = try revalidate_resource_restoration(
                ref_of(project), restored_resource, rec.path.as_str(),
            )
            match res_history_check:
                Option.some as diag_value:
                    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                        meta.request_id.as_str(), st.revision.as_str(), false, 0,
                        protocol.diagnostics_one(diag_value.value), 1,
                    ))
                Option.none:
                    pass
            var restored_res_json = resource_mod.resource_document_to_json(restored_resource)
            defer: restored_res_json.release()
            var res_rendered = json.render_json_pretty(restored_res_json)
            defer: res_rendered.release()
            res_rendered.push_byte(10)
            var res_after_hash = io_util.sha256_text(res_rendered.as_str())
            defer: res_after_hash.release()
            var res_new_revision = st.next_revision_id()
            defer: res_new_revision.release()
            var res_previous_revision = string.String.from_str(st.revision.as_str())
            defer: res_previous_revision.release()
            var res_new_rec = state_mod.CommitRecord(
                revision = string.String.from_str(res_new_revision.as_str()),
                previous = string.String.from_str(res_previous_revision.as_str()),
                kind = string.String.from_str("undo"),
                path = string.String.from_str(rec.path.as_str()),
                scene = string.String.from_str(rec.scene.as_str()),
                node = string.String.from_str(rec.node.as_str()),
                component = string.String.from_str(rec.component.as_str()),
                type_id = string.String.from_str(rec.type_id.as_str()),
                field = string.String.from_str(rec.field.as_str()),
                before_value = value_mod.field_bool(false),
                after_value = value_mod.field_bool(false),
                before_hash = string.String.from_str(rec.after_hash.as_str()),
                after_hash = string.String.from_str(res_after_hash.as_str()),
                undo_of = string.String.from_str(rec.revision.as_str()),
                edit_kind = string.String.from_str(rec.edit_kind.as_str()),
                before_document = rec.after_document.clone(),
                after_document = rec.before_document.clone(),
                txn_id = string.String.create(),
                redo_of = string.String.create(),
                changes = json.make_null(),
            )
            st.history.push(res_new_rec)
            st.revision.release()
            st.revision = string.String.from_str(res_new_revision.as_str())
            st.next_revision += 1ul
            let res_publish = try publish_document(
                ref_of(project), st, "undo", rec.path.as_str(),
                res_rendered.as_str(), rec.after_hash.as_str(), res_after_hash.as_str(), "",
            )
            let _ = res_publish
            var res_result = json.make_object()
            res_result.set_bool("undone", true)
            res_result.set_string("undone_revision", rec.revision.as_str())
            res_result.set_string("revision", res_new_revision.as_str())
            res_result.set_string("path", rec.path.as_str())
            res_result.set_string("resource", rec.scene.as_str())
            res_result.set_string("scene", rec.scene.as_str())
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
                meta.request_id.as_str(), res_new_revision.as_str(), false, 0, res_result,
            ))
        var before_copy = rec.before_document.clone()
        defer: before_copy.release()
        var restored_doc = composition.parse_scene_document_authored(
            ptr_of(before_copy), ptr_of(project.schema),
        ) else as failure:
            var diag = protocol.diag_basic(failure.code.as_str(), failure.message.as_str())
            failure.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
            ))
        defer: restored_doc.release()
        let history_check = try revalidate_history_restoration(ref_of(project), restored_doc)
        match history_check:
            Option.some as history_diag_value:
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), false, 0,
                    protocol.diagnostics_one(history_diag_value.value), 1,
                ))
            Option.none:
                pass
        var restored_json = composition.scene_document_to_json(restored_doc)
        defer: restored_json.release()
        var rendered = json.render_json_pretty(restored_json)
        defer: rendered.release()
        rendered.push_byte(10)
        var after_hash = io_util.sha256_text(rendered.as_str())
        defer: after_hash.release()
        var new_revision = st.next_revision_id()
        defer: new_revision.release()
        var previous_revision = string.String.from_str(st.revision.as_str())
        defer: previous_revision.release()
        var new_rec = state_mod.CommitRecord(
            revision = string.String.from_str(new_revision.as_str()),
            previous = string.String.from_str(previous_revision.as_str()),
            kind = string.String.from_str("undo"),
            path = string.String.from_str(rec.path.as_str()),
            scene = string.String.from_str(rec.scene.as_str()),
            node = string.String.from_str(rec.node.as_str()),
            component = string.String.from_str(rec.component.as_str()),
            type_id = string.String.from_str(rec.type_id.as_str()),
            field = string.String.from_str(rec.field.as_str()),
            before_value = value_mod.field_bool(false),
            after_value = value_mod.field_bool(false),
            before_hash = string.String.from_str(rec.after_hash.as_str()),
            after_hash = string.String.from_str(after_hash.as_str()),
            undo_of = string.String.from_str(rec.revision.as_str()),
            edit_kind = string.String.from_str(rec.edit_kind.as_str()),
            before_document = rec.after_document.clone(),
            after_document = rec.before_document.clone(),
            txn_id = string.String.create(),
            redo_of = string.String.create(),
            changes = json.make_null(),
        )
        st.history.push(new_rec)
        st.revision.release()
        st.revision = string.String.from_str(new_revision.as_str())
        st.next_revision += 1ul
        let publish = try publish_document(
            ref_of(project), st, "undo", rec.path.as_str(),
            rendered.as_str(), rec.after_hash.as_str(), after_hash.as_str(), "",
        )
        let _ = publish
        var result = json.make_object()
        result.set_bool("undone", true)
        result.set_string("undone_revision", rec.revision.as_str())
        result.set_string("revision", new_revision.as_str())
        result.set_string("path", rec.path.as_str())
        result.set_string("scene", rec.scene.as_str())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
            meta.request_id.as_str(), new_revision.as_str(), false, 0, result,
        ))
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    let scene_index = project_mod.find_loaded_scene(scenes, rec.scene.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "scene document no longer exists")
    let loaded_ptr = scenes.get(scene_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "scene missing")
    let loaded = unsafe: read(loaded_ptr)
    var new_doc = state_mod.clone_scene_document(loaded.document, ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: new_doc.release()
    let field_ptr_opt = find_scene_field_ptr(ref_of(new_doc), rec.node.as_str(), rec.component.as_str(), rec.field.as_str())
    let field_ptr = field_ptr_opt else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "undo target field no longer exists")
    if not unsafe: read(field_ptr).value.equals(rec.after_value):
        var diag = protocol.diag_basic("BOBA_STALE_VALUE", "current value no longer matches the commit")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    unsafe:
        read(field_ptr).value.release()
        read(field_ptr).value = rec.before_value.clone()
    var validation_diags = json.make_array()
    defer: validation_diags.release()
    var legacy_snapshot = try resource_model.build_resource_snapshot(ref_of(project), false, "")
    defer: legacy_snapshot.release()
    var legacy_fp = resource_mod.resource_snapshot_fingerprint(ptr_of(legacy_snapshot))
    defer: legacy_fp.release()
    let valid = try validate_flat_scene(
        ref_of(project), ref_of(new_doc), ref_of(validation_diags),
        ptr_of(legacy_snapshot), legacy_fp.as_str(),
    )
    if not valid:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, validation_diags.clone(), 1,
        ))
    var doc_json = scene_mod.scene_to_json(new_doc)
    defer: doc_json.release()
    var rendered = json.render_json_pretty(doc_json)
    defer: rendered.release()
    rendered.push_byte(10)
    var after_hash = io_util.sha256_text(rendered.as_str())
    defer: after_hash.release()
    var new_revision = st.next_revision_id()
    defer: new_revision.release()
    var previous_revision = string.String.from_str(st.revision.as_str())
    defer: previous_revision.release()
    var undo_of = string.String.from_str(rec.revision.as_str())
    var after_value = rec.before_value.clone()
    var before_value = rec.after_value.clone()
    var before_hash_copy = string.String.from_str(rec.after_hash.as_str())
    var rec_new = state_mod.CommitRecord(
        revision = string.String.from_str(new_revision.as_str()),
        previous = string.String.from_str(previous_revision.as_str()),
        kind = string.String.from_str("undo"),
        path = string.String.from_str(rec.path.as_str()),
        scene = string.String.from_str(rec.scene.as_str()),
        node = string.String.from_str(rec.node.as_str()),
        component = string.String.from_str(rec.component.as_str()),
        type_id = string.String.from_str(rec.type_id.as_str()),
        field = string.String.from_str(rec.field.as_str()),
        before_value = before_value,
        after_value = after_value,
        before_hash = before_hash_copy,
        after_hash = string.String.from_str(after_hash.as_str()),
        undo_of = undo_of,
        edit_kind = string.String.from_str("property.set"),
        before_document = json.make_null(),
        after_document = json.make_null(),
        txn_id = string.String.create(),
        redo_of = string.String.create(),
        changes = json.make_null(),
    )
    st.history.push(rec_new)
    st.revision.release()
    st.revision = string.String.from_str(new_revision.as_str())
    st.next_revision += 1ul
    let publish = try publish_document(
        ref_of(project),
        st,
        "undo",
        rec.path.as_str(),
        rendered.as_str(),
        rec.after_hash.as_str(),
        after_hash.as_str(),
        "",
    )
    let _ = publish
    var result = json.make_object()
    result.set_bool("undone", true)
    result.set_string("undone_revision", rec.revision.as_str())
    result.set_string("revision", new_revision.as_str())
    result.set_string("path", rec.path.as_str())
    result.set_string("scene", rec.scene.as_str())
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), new_revision.as_str(), false, 0, result,
    ))


function recover_old_if_needed_locked(project: ref[project_mod.Project]) -> Result[bool, errors.RuntimeError]:
    if not state_mod.recovery_pending(project.root.as_str()):
        return Result[bool, errors.RuntimeError].success(value = false)
    var rec_opt = state_mod.load_recovery(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer:
        var rec_opt_mut = rec_opt
        match rec_opt_mut:
            Option.some as payload:
                var rec_value = payload.value
                rec_value.release()
            Option.none:
                pass
    match rec_opt:
        Option.none:
            return Result[bool, errors.RuntimeError].success(value = false)
        Option.some as rec_payload:
            var rec = rec_payload.value
            var target_abs = try project_mod.resolve_existing_path(project.root.as_str(), rec.target_path.as_str())
            defer: target_abs.release()
            var current_hash = io_util.sha256_file(target_abs.as_str()) else as failure:
                return Result[bool, errors.RuntimeError].failure(error = failure)
            var current_hash_value = current_hash
            defer: current_hash_value.release()
            if current_hash_value.as_str().equal(rec.after_hash.as_str()):
                match state_mod.save_state(project.root.as_str(), rec.new_state):
                    Result.success:
                        pass
                    Result.failure as failure:
                        var err = authoring_recovery_required(
                            "legacy recovery state save failed", failure.error.message.as_str(),
                        )
                        failure.error.release()
                        return Result[bool, errors.RuntimeError].failure(error = err)
                if rec.draft_id.len > 0:
                    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
                        var err = authoring_recovery_required(
                            "legacy recovery draft load failed", failure.message.as_str(),
                        )
                        failure.release()
                        return Result[bool, errors.RuntimeError].failure(error = err)
                    defer: drafts.release()
                    match drafts.find_draft(rec.draft_id.as_str()):
                        Option.some as idx:
                            remove_draft_at(ref_of(drafts), idx.value)
                            match state_mod.save_drafts(project.root.as_str(), drafts):
                                Result.success:
                                    pass
                                Result.failure as failure:
                                    var err = authoring_recovery_required(
                                        "legacy recovery draft removal failed", failure.error.message.as_str(),
                                    )
                                    failure.error.release()
                                    return Result[bool, errors.RuntimeError].failure(error = err)
                        Option.none:
                            pass
                if rec.temp_path.len > 0 and fs.exists(rec.temp_path.as_str()):
                    match fs.remove(rec.temp_path.as_str()):
                        Result.failure as failure:
                            var detail = string.String.from_str(failure.error.message.as_str())
                            failure.error.release()
                            var err = authoring_recovery_required(
                                "legacy recovery temp cleanup failed", detail.as_str(),
                            )
                            detail.release()
                            return Result[bool, errors.RuntimeError].failure(error = err)
                        Result.success:
                            pass
                match state_mod.clear_recovery_checked(project.root.as_str()):
                    Result.failure as failure:
                        var detail = string.String.from_str(failure.error.message.as_str())
                        failure.error.release()
                        var err = authoring_recovery_required(
                            "legacy recovery record cleanup failed", detail.as_str(),
                        )
                        detail.release()
                        return Result[bool, errors.RuntimeError].failure(error = err)
                    Result.success:
                        pass
                return Result[bool, errors.RuntimeError].success(value = true)
            if current_hash_value.as_str().equal(rec.before_hash.as_str()):
                if rec.temp_path.len > 0 and fs.exists(rec.temp_path.as_str()):
                    match fs.remove(rec.temp_path.as_str()):
                        Result.failure as failure:
                            var detail = string.String.from_str(failure.error.message.as_str())
                            failure.error.release()
                            var err = authoring_recovery_required(
                                "legacy recovery temp cleanup failed", detail.as_str(),
                            )
                            detail.release()
                            return Result[bool, errors.RuntimeError].failure(error = err)
                        Result.success:
                            pass
                match state_mod.clear_recovery_checked(project.root.as_str()):
                    Result.failure as failure:
                        var detail = string.String.from_str(failure.error.message.as_str())
                        failure.error.release()
                        var err = authoring_recovery_required(
                            "legacy recovery record cleanup failed", detail.as_str(),
                        )
                        detail.release()
                        return Result[bool, errors.RuntimeError].failure(error = err)
                    Result.success:
                        pass
                return Result[bool, errors.RuntimeError].success(value = true)
            return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", "recovery target matches neither old nor new content")


function clear_redo_stack(st: ref[state_mod.ProjectState]) -> void:
    var index: ptr_uint = 0
    while index < st.redo_stack.len():
        let rp = st.redo_stack.get(index) else:
            break
        unsafe: read(rp).release()
        index += 1
    st.redo_stack.clear()


public function validate_draft_candidate(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Result[DraftValidation, errors.RuntimeError]:
    return validate_draft(ref_of(project), draft)


public function draft_evidence_candidate(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> json.JsonValue:
    return build_draft_evidence(ref_of(project), draft)


public function recover_if_needed_locked(
    project: ref[project_mod.Project],
) -> Result[bool, errors.RuntimeError]:
    var handled = false
    let old_handled = recover_old_if_needed_locked(ref_of(project)) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    if old_handled:
        handled = true
    let journal_handled = journal.recover_journal_locked(ref_of(project)) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    if journal_handled:
        handled = true
    return Result[bool, errors.RuntimeError].success(value = handled)
