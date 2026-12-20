## Draft transactions, validation, diffs, atomic publication, recovery, undo.

import std.env as env_mod
import std.fmt as fmt_mod
import std.fs as fs
import std.map as map_mod
import std.libc as libc
import std.path as path_ops
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.dev.runner_client as runner_client
import boba.dev.scenario as scenario_mod
import boba.dev.state as state_mod
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public struct FieldChange:
    path: string.String
    scene: string.String
    node: string.String
    component: string.String
    type_id: string.String
    field: string.String
    before: value_mod.FieldValue
    after: value_mod.FieldValue


public struct DraftValidation:
    valid: bool
    runner_checked: bool
    diagnostics: json.JsonValue


extending FieldChange:
    public editable function release() -> void:
        this.path.release()
        this.scene.release()
        this.node.release()
        this.component.release()
        this.type_id.release()
        this.field.release()
        this.before.release()
        this.after.release()


extending DraftValidation:
    public editable function release() -> void:
        this.diagnostics.release()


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


function find_scene_component_ptr(
    document: ref[scene_mod.SceneSpec],
    node_id: str,
    component_id: str,
) -> Option[ptr[scene_mod.SceneComponent]]:
    let node_index = document.find_node_index(node_id) else:
        return Option[ptr[scene_mod.SceneComponent]].none()
    let node_ptr = document.nodes.get(node_index) else:
        return Option[ptr[scene_mod.SceneComponent]].none()
    let node = unsafe: read(node_ptr)
    let comp_index = scene_mod.scene_node_component_index(node, component_id) else:
        return Option[ptr[scene_mod.SceneComponent]].none()
    let comp_ptr = node.components.get(comp_index) else:
        return Option[ptr[scene_mod.SceneComponent]].none()
    return Option[ptr[scene_mod.SceneComponent]].some(value = comp_ptr)


function append_same_scene_changes(
    base_doc: ref[scene_mod.SceneSpec],
    current_doc: ref[scene_mod.SceneSpec],
    path: str,
    changes: ref[vec.Vec[FieldChange]],
) -> void:
    var base_index = map_mod.Map[str, ptr_uint].with_capacity(base_doc.nodes.len())
    defer: base_index.release()
    var map_index: ptr_uint = 0
    while map_index < base_doc.nodes.len():
        let base_ptr = base_doc.nodes.get(map_index) else:
            break
        let base_row = unsafe: read(base_ptr)
        let _ = base_index.set(base_row.id.as_str(), map_index)
        map_index += 1
    var node_index: ptr_uint = 0
    while node_index < current_doc.nodes.len():
        let current_node_ptr = current_doc.nodes.get(node_index) else:
            break
        let current_node = unsafe: read(current_node_ptr)
        let base_node_index_ptr = base_index.get(current_node.id.as_str()) else:
            node_index += 1
            continue
        let base_node_index = unsafe: read(base_node_index_ptr)
        let base_node_ptr = base_doc.nodes.get(base_node_index) else:
            node_index += 1
            continue
        let base_node = unsafe: read(base_node_ptr)
        var comp_index: ptr_uint = 0
        while comp_index < current_node.components.len():
            let current_comp_ptr = current_node.components.get(comp_index) else:
                break
            let current_comp = unsafe: read(current_comp_ptr)
            let base_comp_index = scene_mod.scene_node_component_index(base_node, current_comp.id.as_str()) else:
                comp_index += 1
                continue
            let base_comp_ptr = base_node.components.get(base_comp_index) else:
                comp_index += 1
                continue
            let base_comp = unsafe: read(base_comp_ptr)
            var field_index: ptr_uint = 0
            while field_index < current_comp.fields.len():
                let current_field_ptr = current_comp.fields.get(field_index) else:
                    break
                let current_field = unsafe: read(current_field_ptr)
                let base_field_index = scene_mod.scene_field_index(base_comp, current_field.id.as_str()) else:
                    field_index += 1
                    continue
                let base_field_ptr = base_comp.fields.get(base_field_index) else:
                    field_index += 1
                    continue
                let base_field = unsafe: read(base_field_ptr)
                if not base_field.value.equals(current_field.value):
                    changes.push(FieldChange(
                        path = string.String.from_str(path),
                        scene = string.String.from_str(current_doc.id.as_str()),
                        node = string.String.from_str(current_node.id.as_str()),
                        component = string.String.from_str(current_comp.id.as_str()),
                        type_id = string.String.from_str(current_comp.type_id.as_str()),
                        field = string.String.from_str(current_field.id.as_str()),
                        before = base_field.value.clone(),
                        after = current_field.value.clone(),
                    ))
                field_index += 1
            comp_index += 1
        node_index += 1


function compute_draft_changes(draft: state_mod.Draft) -> vec.Vec[FieldChange]:
    var changes = vec.Vec[FieldChange].create()
    var doc_index: ptr_uint = 0
    while doc_index < draft.documents.len():
        let doc_ptr = draft.documents.get(doc_index) else:
            break
        let doc = unsafe: read(doc_ptr)
        append_same_scene_changes(ref_of(doc.base_doc), ref_of(doc.current_doc), doc.path.as_str(), ref_of(changes))
        doc_index += 1
    return changes


function changes_to_json(changes: vec.Vec[FieldChange]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < changes.len():
        let item_ptr = changes.get(index) else:
            break
        let item = unsafe: read(item_ptr)
        var obj = json.make_object()
        obj.set_string("path", item.path.as_str())
        obj.set_string("scene", item.scene.as_str())
        obj.set_string("node", item.node.as_str())
        obj.set_string("component", item.component.as_str())
        obj.set_string("type", item.type_id.as_str())
        obj.set_string("field", item.field.as_str())
        obj.set_string("kind", "property.set")
        obj.set("before", state_mod.field_value_to_json(item.before))
        obj.set("after", state_mod.field_value_to_json(item.after))
        arr.push(obj)
        index += 1
    return arr


function release_changes(changes: ref[vec.Vec[FieldChange]]) -> void:
    var index: ptr_uint = 0
    while index < changes.len():
        let item = changes.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    changes.release()


function schema_requires_runner_validation(project: ref[project_mod.Project]) -> bool:
    var index: ptr_uint = 0
    while index < project.schema.components.len():
        let item = project.schema.components.get(index) else:
            break
        if unsafe: read(item).custom_validation:
            return true
        index += 1
    return false


function validate_document(
    project: ref[project_mod.Project],
    document: ref[scene_mod.SceneSpec],
    diagnostics: ref[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    var document_json = scene_mod.scene_to_json(read(document))
    defer: document_json.release()
    var rendered = json.render_json(document_json)
    defer: rendered.release()
    var parsed = json.parse_json(rendered.as_str()) else as failure:
        diagnostics.push(protocol.diag_basic(failure.code.as_str(), failure.message.as_str()))
        return Result[bool, errors.RuntimeError].success(value = false)
    defer: parsed.release()
    var checked = scene_mod.parse_scene_document(ptr_of(parsed), ptr_of(project.schema)) else as failure:
        var diag = protocol.diag_basic(failure.code.as_str(), failure.message.as_str())
        failure.release()
        diagnostics.push(diag)
        return Result[bool, errors.RuntimeError].success(value = false)
    checked.release()
    if schema_requires_runner_validation(ref_of(project)):
        var request = scenario_mod.make_validate_request(ref_of(project), ptr_of(document_json))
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


function validate_single_document(
    project: ref[project_mod.Project],
    document: ref[scene_mod.SceneSpec],
    diagnostics: ref[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    return validate_document(ref_of(project), document, diagnostics)


function validate_draft(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Result[DraftValidation, errors.RuntimeError]:
    var diagnostics = json.make_array()
    var valid = true
    var doc_index: ptr_uint = 0
    while doc_index < draft.documents.len():
        let doc_ptr = draft.documents.get(doc_index) else:
            break
        let draft_doc = unsafe: read(doc_ptr)
        let ok = try validate_document(ref_of(project), ref_of(draft_doc.current_doc), ref_of(diagnostics))
        if not ok:
            valid = false
        doc_index += 1
    return Result[DraftValidation, errors.RuntimeError].success(value = DraftValidation(
        valid = valid,
        runner_checked = schema_requires_runner_validation(ref_of(project)),
        diagnostics = diagnostics,
    ))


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
    var draft = state_mod.Draft(
        id = string.String.from_str(draft_id.as_str()),
        owner = owner_text,
        base_revision = string.String.from_str(st.revision.as_str()),
        base_schema_fingerprint = string.String.from_str(project.schema_fingerprint.as_str()),
        base_runner_fingerprint = string.String.from_str(project.runner_fingerprint.as_str()),
        version = 0,
        documents = vec.Vec[state_mod.DraftDocument].create(),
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
        var base_doc = state_mod.clone_scene_document(loaded.document, ptr_of(project.schema)) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        var current_doc = state_mod.clone_scene_document(loaded.document, ptr_of(project.schema)) else as failure:
            base_doc.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        draft.documents.push(state_mod.DraftDocument(
            path = string.String.from_str(loaded.rel_path.as_str()),
            scene_id = string.String.from_str(loaded.id.as_str()),
            base_hash = string.String.from_str(loaded.content_hash.as_str()),
            base_doc = base_doc,
            current_doc = current_doc,
        ))
        scene_index += 1
    let doc_summary = draft_documents_to_json(draft)
    var result = json.make_object()
    result.set_string("transaction", draft.id.as_str())
    result.set_string("owner", draft.owner.as_str())
    result.set_string("base_revision", draft.base_revision.as_str())
    result.set_string("base_schema_fingerprint", draft.base_schema_fingerprint.as_str())
    result.set_string("base_runner_fingerprint", draft.base_runner_fingerprint.as_str())
    result.set_int("draft_version", draft.version)
    result.set("documents", doc_summary)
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
    var doc_index: ptr_uint = 0
    while doc_index < draft.documents.len():
        let doc_ptr = draft.documents.get(doc_index) else:
            break
        let draft_doc_ptr = draft.documents.get(doc_index) else:
            break
        var draft_doc = unsafe: read(draft_doc_ptr)
        if draft_doc.scene_id.as_str().equal(scene_id.as_str()):
            let field_ptr_opt = find_scene_field_ptr(ref_of(draft_doc.current_doc), node_id.as_str(), component_id.as_str(), field_id.as_str())
            match field_ptr_opt:
                Option.none:
                    let diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "target node, component, or field not found", path_target.as_span())
                    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                        meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                        protocol.diagnostics_one(diag), 1,
                    ))
                Option.some as field_ptr_payload:
                    let field_ptr = field_ptr_payload.value
                    let comp_ptr_opt = find_scene_component_ptr(ref_of(draft_doc.current_doc), node_id.as_str(), component_id.as_str())
                    let comp_ptr = comp_ptr_opt else:
                        let diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "component not found", path_target.as_span())
                        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                            meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                            protocol.diagnostics_one(diag), 1,
                        ))
                    let comp = unsafe: read(comp_ptr)
                    match project.schema.decode_field_value(comp.type_id.as_str(), field_id.as_str(), value_field, true):
                        Result.failure as failure:
                            let diag = protocol.diag_validation(failure.error, path_target.as_span())
                            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                                meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                                protocol.diagnostics_one(diag), 1,
                            ))
                        Result.success as decoded:
                            var before_value = unsafe: read(field_ptr).value.clone()
                            var before_json = state_mod.field_value_to_json(before_value)
                            before_value.release()
                            var after_json = state_mod.field_value_to_json(decoded.value)
                            unsafe:
                                read(field_ptr).value.release()
                                read(field_ptr).value = decoded.value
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
                            result.set_string("type", comp.type_id.as_str())
                            result.set_string("field", field_id.as_str())
                            result.set("before", before_json)
                            result.set("after", after_json)
                            result.set_bool("committed", false)
                            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
                                meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version, result,
                            ))
        doc_index += 1
    let diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "scene is not present in the draft", path_target.as_span())
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
        meta.request_id.as_str(), st.revision.as_str(), true, draft.version, protocol.diagnostics_one(diag), 1,
    ))


function find_draft_for_meta(
    drafts: ref[state_mod.DraftStore],
    meta: ref[protocol.RequestMeta],
) -> ptr[state_mod.Draft]?:
    let index = drafts.find_draft(meta.transaction.as_str()) else:
        return null
    return drafts.drafts.get(index)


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
    var changes = compute_draft_changes(unsafe: read(draft))
    defer: release_changes(ref_of(changes))
    var changes_json = changes_to_json(changes)
    defer: changes_json.release()
    var result = json.make_object()
    result.set_bool("valid", validation.valid)
    result.set_bool("runner_checked", validation.runner_checked)
    result.set("diagnostics", validation.diagnostics.clone())
    result.set("changes", changes_json.clone())
    result.set_int("changed_document_count", long<-changed_document_count(changes))
    result.set_int("draft_version", unsafe: read(draft).version)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft).version, result,
    ))


function changed_document_count(changes: vec.Vec[FieldChange]) -> ptr_uint:
    if changes.len() == 0:
        return 0
    var first_path = ""
    var count: ptr_uint = 0
    var index: ptr_uint = 0
    var first_seen = false
    while index < changes.len():
        let item_ptr = changes.get(index) else:
            break
        let item = unsafe: read(item_ptr)
        var found = false
        var check: ptr_uint = 0
        while check < index:
            let prev_ptr = changes.get(check) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.path.as_str().equal(item.path.as_str()):
                found = true
                break
            check += 1
        if not found:
            count += 1
        index += 1
    return count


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
    var changes = compute_draft_changes(unsafe: read(draft))
    defer: release_changes(ref_of(changes))
    var changes_json = changes_to_json(changes)
    defer: changes_json.release()
    var result = json.make_object()
    result.set_string("base_revision", unsafe: read(draft).base_revision.as_str())
    result.set_int("draft_version", unsafe: read(draft).version)
    result.set_int("changed_document_count", long<-changed_document_count(changes))
    result.set_int("change_count", long<-changes.len())
    result.set("changes", changes_json.clone())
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
            let _ = state_mod.clear_recovery(project.root.as_str())
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    crash_if_requested("after_temp_write")
    match fs.rename(temp_path.as_str(), target_abs.as_str()):
        Result.failure as failure:
            failure.error.release()
            cleanup_temp_file(temp_path.as_str())
            let _ = state_mod.clear_recovery(project.root.as_str())
            return doc_util.fail[bool]("BOBA_IO", "atomic rename failed")
        Result.success:
            pass
    io_util.flush_directory(directory)
    crash_if_requested("after_rename")
    match state_mod.save_state(project.root.as_str(), new_state):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    crash_if_requested("after_state_save")
    if draft_id.len > 0:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        defer: drafts.release()
        match drafts.find_draft(draft_id):
            Option.some as idx:
                remove_draft_at(ref_of(drafts), idx.value)
                match state_mod.save_drafts(project.root.as_str(), drafts):
                    Result.failure as failure:
                        return Result[bool, errors.RuntimeError].failure(error = failure.error)
                    Result.success:
                        pass
            Option.none:
                pass
    crash_if_requested("after_draft_remove")
    let _ = state_mod.clear_recovery(project.root.as_str())
    return Result[bool, errors.RuntimeError].success(value = true)


function change_to_json(change: FieldChange) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("path", change.path.as_str())
    obj.set_string("scene", change.scene.as_str())
    obj.set_string("node", change.node.as_str())
    obj.set_string("component", change.component.as_str())
    obj.set_string("type", change.type_id.as_str())
    obj.set_string("field", change.field.as_str())
    obj.set_string("kind", "property.set")
    obj.set("before", state_mod.field_value_to_json(change.before))
    obj.set("after", state_mod.field_value_to_json(change.after))
    return obj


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
    var changes = compute_draft_changes(unsafe: read(draft_ptr))
    defer: release_changes(ref_of(changes))
    if changes.len() == 0:
        var diag = protocol.diag_basic("BOBA_EMPTY_TRANSACTION", "draft has no authored changes")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    if changed_document_count(changes) > 1:
        var diag = protocol.diag_basic("BOBA_MULTI_DOCUMENT_UNSUPPORTED", "multi-document transactions are not supported")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    if changes.len() != 1:
        var diag = protocol.diag_basic("BOBA_MULTI_CHANGE_UNSUPPORTED", "commit supports one authored field change")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    let change_ptr = changes.get(0) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "change missing")
    let change = unsafe: read(change_ptr)
    # Find the draft document for the change and verify its base fingerprint.
    var draft_doc_index: ptr_uint = 0
    var found_draft_doc = false
    while draft_doc_index < unsafe: read(draft_ptr).documents.len():
        let ddoc_ptr = unsafe: read(draft_ptr).documents.get(draft_doc_index) else:
            break
        let ddoc = unsafe: read(ddoc_ptr)
        if ddoc.path.as_str().equal(change.path.as_str()):
            found_draft_doc = true
        draft_doc_index += 1
    if not found_draft_doc:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "changed document is not in the draft")
    var validation_diags = json.make_array()
    defer: validation_diags.release()
    # Validate all documents of the draft (schema + custom runner invariants).
    var validation = validate_draft(ref_of(project), unsafe: read(draft_ptr)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: validation.release()
    if not validation.valid:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            validation.diagnostics.clone(), 1,
        ))
    # Render the single changed document.
    var changed_doc_ptr: ptr[state_mod.DraftDocument]? = null
    draft_doc_index = 0
    while draft_doc_index < unsafe: read(draft_ptr).documents.len():
        let ddoc_ptr = unsafe: read(draft_ptr).documents.get(draft_doc_index) else:
            break
        let ddoc = unsafe: read(ddoc_ptr)
        if ddoc.path.as_str().equal(change.path.as_str()):
            changed_doc_ptr = ddoc_ptr
            break
        draft_doc_index += 1
    let ddoc_ptr = changed_doc_ptr else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "changed document disappeared")
    let changed_doc = unsafe: read(ddoc_ptr)
    var doc_json = scene_mod.scene_to_json(changed_doc.current_doc)
    defer: doc_json.release()
    var rendered = json.render_json_pretty(doc_json)
    defer: rendered.release()
    rendered.push_byte(10)
    var after_hash = io_util.sha256_text(rendered.as_str())
    defer: after_hash.release()
    var target_abs = try project_mod.resolve_existing_path(project.root.as_str(), changed_doc.path.as_str())
    defer: target_abs.release()
    var current_disk_hash = io_util.sha256_file(target_abs.as_str()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    var current_disk_hash_value = current_disk_hash
    defer: current_disk_hash_value.release()
    if not current_disk_hash_value.as_str().equal(changed_doc.base_hash.as_str()):
        var diag = protocol.diag_with_target("BOBA_CONFLICT", "source document changed outside Boba", array[str, 1](changed_doc.path.as_str()).as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, unsafe: read(draft_ptr).version,
            protocol.diagnostics_one(diag), 1,
        ))
    # Build new state and commit record.
    var new_revision = st.next_revision_id()
    defer: new_revision.release()
    var previous_revision = string.String.from_str(st.revision.as_str())
    defer: previous_revision.release()
    var rec = state_mod.CommitRecord(
        revision = string.String.from_str(new_revision.as_str()),
        previous = string.String.from_str(previous_revision.as_str()),
        kind = string.String.from_str("property.set"),
        path = string.String.from_str(change.path.as_str()),
        scene = string.String.from_str(change.scene.as_str()),
        node = string.String.from_str(change.node.as_str()),
        component = string.String.from_str(change.component.as_str()),
        type_id = string.String.from_str(change.type_id.as_str()),
        field = string.String.from_str(change.field.as_str()),
        before_value = change.before.clone(),
        after_value = change.after.clone(),
        before_hash = string.String.from_str(changed_doc.base_hash.as_str()),
        after_hash = string.String.from_str(after_hash.as_str()),
        undo_of = string.String.create(),
    )
    st.history.push(rec)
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
    var change_json = change_to_json(change)
    result.set("change", change_json)
    result.set_string("transaction", meta.transaction.as_str())
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), new_revision.as_str(), false, 0, result,
    ))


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
    var current_hash_value = current_hash
    defer: current_hash_value.release()
    if not current_hash_value.as_str().equal(rec.after_hash.as_str()):
        var diag = protocol.diag_basic("BOBA_CONFLICT", "source document changed outside Boba")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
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
    let valid = try validate_document(ref_of(project), ref_of(new_doc), ref_of(validation_diags))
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


public function recover_if_needed_locked(project: ref[project_mod.Project]) -> Result[bool, errors.RuntimeError]:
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
                let saved = try state_mod.save_state(project.root.as_str(), rec.new_state)
                let _ = saved
                if rec.draft_id.len > 0:
                    var drafts = try state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema))
                    defer: drafts.release()
                    match drafts.find_draft(rec.draft_id.as_str()):
                        Option.some as idx:
                            remove_draft_at(ref_of(drafts), idx.value)
                            let saved_drafts = try state_mod.save_drafts(project.root.as_str(), drafts)
                            let _ = saved_drafts
                        Option.none:
                            pass
                if rec.temp_path.len > 0 and fs.exists(rec.temp_path.as_str()):
                    match fs.remove(rec.temp_path.as_str()):
                        Result.failure as failure:
                            failure.error.release()
                        Result.success:
                            pass
                let _ = state_mod.clear_recovery(project.root.as_str())
                return Result[bool, errors.RuntimeError].success(value = true)
            if current_hash_value.as_str().equal(rec.before_hash.as_str()):
                if rec.temp_path.len > 0 and fs.exists(rec.temp_path.as_str()):
                    match fs.remove(rec.temp_path.as_str()):
                        Result.failure as failure:
                            failure.error.release()
                        Result.success:
                            pass
                let _ = state_mod.clear_recovery(project.root.as_str())
                return Result[bool, errors.RuntimeError].success(value = true)
            return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", "recovery target matches neither old nor new content")
