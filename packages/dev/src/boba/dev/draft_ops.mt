## Candidate draft editing: atomic batch execution, scene/resource creation,
## variant creation, scene override promotion, and isolated draft operations.

import std.fmt as fmt_mod
import std.fs as fs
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


const MAX_BATCH_OPERATIONS: ptr_uint = 256z


function edit_fail[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(error = errors.make_runtime_error(code, message))


function edit_fail_owned[T](code: str, message: string.String) -> Result[T, errors.RuntimeError]:
    var msg = message
    return Result[T, errors.RuntimeError].failure(error = errors.RuntimeError(
        code = string.String.from_str(code),
        message = msg,
    ))


function replay_outcome(response_value: json.JsonValue, request_id: str) -> protocol.ResponseOutcome:
    var response = response_value
    if request_id.len > 0:
        response.set_string("id", request_id)
    var ok = false
    match response.get_bool("ok"):
        Option.some as ok_value:
            ok = ok_value.value
        Option.none:
            pass
    let exit_code = if ok: 0 else: 1
    return protocol.ResponseOutcome(response = response, exit_code = exit_code)


function clone_path(path: vec.Vec[string.String]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    var index: ptr_uint = 0
    while index < path.len():
        let pp = path.get(index) else:
            break
        result.push(string.String.from_str(unsafe: read(pp).as_str()))
        index += 1
    return result


function path_eq(left: vec.Vec[string.String], right: vec.Vec[string.String]) -> bool:
    return scene_edits.path_equals(left, right)


function draft_has_resource_path(draft: ref[state_mod.Draft], path: str) -> bool:
    var index: ptr_uint = 0
    while index < draft.resources.len():
        let rp = draft.resources.get(index) else:
            break
        if unsafe: read(rp).path.as_str().equal(path):
            return true
        index += 1
    return false


function draft_has_scene_path(draft: ref[state_mod.Draft], path: str) -> bool:
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        if unsafe: read(dp).path.as_str().equal(path):
            return true
        index += 1
    return false


function base_has_resource_path(base: ref[candidate.CandidateBase], path: str) -> bool:
    var index: ptr_uint = 0
    while index < base.resources.len():
        let rp = base.resources.get(index) else:
            break
        if unsafe: read(rp).rel_path.as_str().equal(path):
            return true
        index += 1
    return false


function base_has_scene_path(base: ref[candidate.CandidateBase], path: str) -> bool:
    var index: ptr_uint = 0
    while index < base.scenes.len():
        let sp = base.scenes.get(index) else:
            break
        if unsafe: read(sp).rel_path.as_str().equal(path):
            return true
        index += 1
    return false


function check_new_destination(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: state_mod.Draft,
    rel_path: str,
    doc_kind: str,
) -> Result[bool, errors.RuntimeError]:
    let valid = journal.validate_destination_path(ref_of(project), rel_path, doc_kind) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    let _ = valid
    if base_has_scene_path(base, rel_path) or base_has_resource_path(base, rel_path) or
        draft_has_scene_path(ref_of(draft), rel_path) or draft_has_resource_path(ref_of(draft), rel_path):
        return edit_fail[bool]("BOBA_DUPLICATE_ID", "destination path already exists in the candidate project")
    var out_abs = project_mod.resolve_output_path(project.root.as_str(), rel_path) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: out_abs.release()
    if fs.exists(out_abs.as_str()):
        return edit_fail[bool]("BOBA_CONFLICT", "destination path already exists on disk")
    return Result[bool, errors.RuntimeError].success(value = true)


function find_resource_draft_index(draft: ref[state_mod.Draft], id: str) -> Option[ptr_uint]:
    return resource_model.find_draft_resource_index(unsafe: read(draft), id)


function find_scene_draft_index(draft: ref[state_mod.Draft], id: str) -> Option[ptr_uint]:
    return target_mod.find_draft_document_index(unsafe: read(draft), id)


function resource_id_in_catalog(catalog: ptr[resource_mod.ResourceCatalog], id: str) -> bool:
    return unsafe: read(catalog).find_entry(id) != null


function scene_id_in_catalog(catalog: ptr[composition.SceneCatalog], id: str) -> bool:
    let catalog_ref = unsafe: read(catalog)
    var index: ptr_uint = 0
    while index < catalog_ref.entries.len():
        let ep = catalog_ref.entries.get(index) else:
            break
        if unsafe: read(ep).id.as_str().equal(id):
            return true
        index += 1
    return false


function decode_resource_fields(
    project: ref[project_mod.Project],
    type_id: str,
    fields_field: ptr[json.JsonValue],
    output: ref[vec.Vec[resource_mod.AuthoredResourceField]],
) -> Result[bool, errors.RuntimeError]:
    if not unsafe: read(fields_field).is_object():
        return edit_fail[bool]("BOBA_DOCUMENT_TYPE", "fields must be an object")
    var obj = fields_field
    var index: ptr_uint = 0
    while index < unsafe: read(obj).object_len():
        let entry_ptr = unsafe: read(obj).object_entries.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let field_id = entry.key.as_str()
        let field_def = project.schema.find_resource_field(type_id, field_id) else:
            return edit_fail[bool]("BOBA_UNKNOWN_FIELD", "unknown resource field")
        var decoded_res = project.schema.decode_field_value_for_resource(
            type_id, field_id, ptr_of(entry.value), true,
        )
        match decoded_res:
            Result.success as decoded_payload:
                output.push(resource_mod.AuthoredResourceField(
                    id = string.String.from_str(field_id),
                    value = decoded_payload.value,
                ))
            Result.failure as issue_wrap:
                var issue = issue_wrap.error
                var code = string.String.from_str(issue.code.as_str())
                var message = string.String.from_str(issue.message.as_str())
                issue.release()
                var err = errors.RuntimeError(code = code, message = message)
                return Result[bool, errors.RuntimeError].failure(error = err)
        index += 1
    # Sort authored fields by stable field id.
    var i: ptr_uint = 1
    while i < output.len():
        let cur_ptr = output.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        var j = i
        while j > 0:
            let prev_ptr = output.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.id.as_str().compare(cur.id.as_str()) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = output.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function release_resource_fields(items: ref[vec.Vec[resource_mod.AuthoredResourceField]]) -> void:
    var index: ptr_uint = 0
    while index < items.len():
        let item = items.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    items.release()


function make_edit_address_resource(resource_id: str, type_id: str, field_id: str) -> json.JsonValue:
    var addr = json.make_object()
    addr.set_string("resource", resource_id)
    addr.set_string("type", type_id)
    addr.set_string("field", field_id)
    return addr


function set_doc_edit_meta(
    ddoc_ptr: ptr[state_mod.DraftDocument],
    kind: str,
    address: json.JsonValue,
    before: json.JsonValue,
    after: json.JsonValue,
) -> void:
    unsafe:
        read(ddoc_ptr).edit_kind.release()
        read(ddoc_ptr).edit_kind = string.String.from_str(kind)
        read(ddoc_ptr).edit_address.release()
        read(ddoc_ptr).edit_address = address.clone()
        read(ddoc_ptr).edit_before.release()
        read(ddoc_ptr).edit_before = before.clone()
        read(ddoc_ptr).edit_after.release()
        read(ddoc_ptr).edit_after = after.clone()


function set_resource_edit_meta(
    dres_ptr: ptr[state_mod.DraftResource],
    kind: str,
    address: json.JsonValue,
    before: json.JsonValue,
    after: json.JsonValue,
) -> void:
    unsafe:
        read(dres_ptr).edit_kind.release()
        read(dres_ptr).edit_kind = string.String.from_str(kind)
        read(dres_ptr).edit_address.release()
        read(dres_ptr).edit_address = address.clone()
        read(dres_ptr).edit_before.release()
        read(dres_ptr).edit_before = before.clone()
        read(dres_ptr).edit_after.release()
        read(dres_ptr).edit_after = after.clone()


function find_resource_field_mut(
    document: ref[resource_mod.AuthoredResource],
    field_id: str,
) -> Option[ptr[resource_mod.AuthoredResourceField]]:
    var index: ptr_uint = 0
    while index < document.fields.len():
        let fp = document.fields.get(index) else:
            break
        if unsafe: read(fp).id.as_str().equal(field_id):
            return Option[ptr[resource_mod.AuthoredResourceField]].some(value = fp)
        index += 1
    return Option[ptr[resource_mod.AuthoredResourceField]].none()


function find_override_in_doc(
    document: ref[composition.AuthoredScene],
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < document.overrides.len():
        let op = document.overrides.get(index) else:
            break
        let ov = unsafe: read(op)
        if path_eq(ov.path, path) and ov.node.as_str().equal(node) and
            ov.component.as_str().equal(component) and ov.field.as_str().equal(field):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function find_provenance_entry(
    resolved: composition.ResolvedScene,
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < resolved.provenance.len():
        let pp = resolved.provenance.get(index) else:
            break
        let rec = unsafe: read(pp)
        if path_eq(rec.path, path) and rec.node.as_str().equal(node) and
            rec.component.as_str().equal(component) and rec.field.as_str().equal(field):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function validate_candidate_reference(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: state_mod.Draft,
    field_def: ptr[schema_mod.FieldDef],
    item: value_mod.FieldValue,
) -> Result[bool, errors.RuntimeError]:
    if unsafe: read(field_def).kind != value_mod.FieldKind.reference:
        return Result[bool, errors.RuntimeError].success(value = true)
    var catalog = candidate.build_candidate_resource_catalog(ref_of(project), ref_of(base), draft) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    let asset_id = item.text_value.as_str()
    let entry = catalog.find_entry(asset_id) else:
        var msg = string.String.create()
        msg.append("asset reference '")
        msg.append(asset_id)
        msg.append("' does not exist in the candidate catalog")
        return edit_fail_owned[bool]("BOBA_RESOURCE_MISSING_REFERENCE", msg)
    if not unsafe: read(entry).type_id.as_str().equal(unsafe: read(field_def).reference_type_id.as_str()):
        var msg = string.String.create()
        msg.append("asset '")
        msg.append(asset_id)
        msg.append("' has wrong resource type")
        return edit_fail_owned[bool]("BOBA_RESOURCE_WRONG_TYPE", msg)
    return Result[bool, errors.RuntimeError].success(value = true)


function apply_resource_field_set(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var resource_id = try doc_util.req_string(args, "resource", "resource.field.set args")
    defer: resource_id.release()
    var field_id = try doc_util.req_string(args, "field", "resource.field.set args")
    defer: field_id.release()
    let value_field = unsafe: read(args).get("value") else:
        return edit_fail[json.JsonValue]("BOBA_MALFORMED", "resource.field.set requires value")
    let res_index_opt = find_resource_draft_index(draft, resource_id.as_str())
    let res_index = res_index_opt else:
        return edit_fail[json.JsonValue]("BOBA_RESOURCE_MISSING_REFERENCE", "resource is not present in the draft")
    let dres_ptr = draft.resources.get(res_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "draft resource missing")
    let type_id = unsafe: read(dres_ptr).current_doc.type_id.as_str()
    let field_def = project.schema.find_resource_field(type_id, field_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_UNKNOWN_FIELD", "resource field not found")
    var proposed = value_mod.field_bool(false)
    match project.schema.decode_field_value_for_resource(type_id, field_id.as_str(), value_field, true):
        Result.success as payload:
            proposed.release()
            proposed = payload.value
        Result.failure as issue_wrap:
            var issue = issue_wrap.error
            var code = string.String.from_str(issue.code.as_str())
            var message = string.String.from_str(issue.message.as_str())
            issue.release()
            proposed.release()
            var failure_result = edit_fail_owned[json.JsonValue](code.as_str(), message)
            code.release()
            return failure_result
    let ref_ok = validate_candidate_reference(
        ref_of(project), ref_of(base), unsafe: read(draft), field_def, proposed,
    ) else as failure:
        proposed.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = ref_ok
    var selected_catalog = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        proposed.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: selected_catalog.release()
    var before_json = json.make_null()
    var before_res = resource_mod.resolve_resource_catalog(
        ptr_of(selected_catalog), resource_id.as_str(), ptr_of(project.schema),
    )
    match before_res:
        Result.success as payload:
            let bf = payload.value.find_field(field_id.as_str())
            if bf != null:
                before_json.release()
                before_json = resource_mod.field_value_to_json(unsafe: read(bf).value)
            payload.value.release()
        Result.failure as failure:
            failure.error.release()
    var after_json = resource_mod.field_value_to_json(proposed)
    let real_dres_ptr = draft.resources.get(res_index) else:
        proposed.release()
        before_json.release()
        after_json.release()
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "draft resource missing")
    let existing = find_resource_field_mut(ref_of(unsafe: read(real_dres_ptr).current_doc), field_id.as_str())
    match existing:
        Option.some as fp:
            unsafe:
                read(fp.value).value.release()
                read(fp.value).value = proposed
        Option.none:
            unsafe: read(real_dres_ptr).current_doc.fields.push(resource_mod.AuthoredResourceField(
                id = string.String.from_str(field_id.as_str()),
                value = proposed,
            ))
    var addr = make_edit_address_resource(resource_id.as_str(), type_id, field_id.as_str())
    defer: addr.release()
    set_resource_edit_meta(
        real_dres_ptr, "resource.field.set", addr, before_json, after_json,
    )
    var result = json.make_object()
    result.set_string("resource", resource_id.as_str())
    result.set_string("type", type_id)
    result.set_string("field", field_id.as_str())
    result.set("before", before_json)
    result.set("after", after_json)
    result.set_bool("committed", false)
    result.set_string("kind", "resource.field.set")
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function apply_resource_override_revert(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var resource_id = try doc_util.req_string(args, "resource", "resource.override.revert args")
    defer: resource_id.release()
    var field_id = try doc_util.req_string(args, "field", "resource.override.revert args")
    defer: field_id.release()
    let res_index_opt = find_resource_draft_index(draft, resource_id.as_str())
    let res_index = res_index_opt else:
        return edit_fail[json.JsonValue]("BOBA_RESOURCE_MISSING_REFERENCE", "resource is not present in the draft")
    let dres_ptr = draft.resources.get(res_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "draft resource missing")
    var current_catalog = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: current_catalog.release()
    var before_resolved = resource_mod.resolve_resource_catalog(
        ptr_of(current_catalog), resource_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: before_resolved.release()
    let before_field = before_resolved.find_field(field_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_UNKNOWN_FIELD", "resource field not found")
    var before_json = resource_mod.field_value_to_json(unsafe: read(before_field).value)
    let explicit_opt = find_resource_field_mut(ref_of(unsafe: read(dres_ptr).current_doc), field_id.as_str())
    let explicit_ptr = explicit_opt else:
        var owner = string.String.from_str(resource_id.as_str())
        var winner: long = -1
        var li: ptr_uint = 0
        while li < unsafe: read(before_field).layers.len():
            let lp = unsafe: read(before_field).layers.get(li) else:
                break
            if not unsafe: read(lp).masked:
                winner = long<-li
            li += 1
        if winner >= 0:
            let wlp = unsafe: read(before_field).layers.get(ptr_uint<-winner) else:
                let _ = 0
            if wlp != null:
                owner.release()
                owner = string.String.from_str(unsafe: read(wlp).owner_resource.as_str())
        before_json.release()
        if not owner.as_str().equal(resource_id.as_str()):
            var msg = string.String.create()
            msg.append("assignment is owned by resource '")
            msg.append(owner.as_str())
            msg.append("'; edit that resource or add a variant assignment")
            let result = edit_fail_owned[json.JsonValue]("BOBA_NOT_OWNER", msg)
            owner.release()
            return result
        owner.release()
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "no explicit variant assignment exists in this resource layer")
    if not unsafe: read(dres_ptr).current_doc.has_base:
        before_json.release()
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "base resource authored fields are not variant overrides")
    var removed_json = resource_mod.field_value_to_json(unsafe: read(explicit_ptr).value)
    var type_id = string.String.from_str(unsafe: read(dres_ptr).current_doc.type_id.as_str())
    defer: type_id.release()
    var fi: ptr_uint = 0
    var removed_from_doc = false
    while fi < unsafe: read(dres_ptr).current_doc.fields.len():
        let fp = unsafe: read(dres_ptr).current_doc.fields.get(fi) else:
            break
        if unsafe: read(fp).id.as_str().equal(field_id.as_str()):
            match unsafe: read(dres_ptr).current_doc.fields.remove(fi):
                Option.some as removed_item:
                    var ignored = removed_item.value
                    ignored.release()
                Option.none:
                    pass
            removed_from_doc = true
            break
        fi += 1
    if not removed_from_doc:
        before_json.release()
        removed_json.release()
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "variant override field disappeared")
    var after_catalog = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        before_json.release()
        removed_json.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: after_catalog.release()
    var after_resolved = resource_mod.resolve_resource_catalog(
        ptr_of(after_catalog), resource_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        before_json.release()
        removed_json.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: after_resolved.release()
    let after_field = after_resolved.find_field(field_id.as_str()) else:
        before_json.release()
        removed_json.release()
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "inherited resource field missing after revert")
    var after_json = resource_mod.field_value_to_json(unsafe: read(after_field).value)
    var addr = make_edit_address_resource(resource_id.as_str(), type_id.as_str(), field_id.as_str())
    defer: addr.release()
    set_resource_edit_meta(
        dres_ptr, "resource.override.revert", addr, removed_json, json.make_null(),
    )
    var result = json.make_object()
    result.set_bool("reverted", true)
    result.set_string("resource", resource_id.as_str())
    result.set_string("type", type_id.as_str())
    result.set_string("field", field_id.as_str())
    result.set("before", before_json)
    result.set("after", after_json)
    result.set("removed_value", removed_json)
    result.set_string("kind", "resource.override.revert")
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function apply_property_set(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var scene_id = try doc_util.req_string(args, "scene", "property.set args")
    defer: scene_id.release()
    var node_id = try doc_util.req_string(args, "node", "property.set args")
    defer: node_id.release()
    var component_id = try doc_util.req_string(args, "component", "property.set args")
    defer: component_id.release()
    var field_id = try doc_util.req_string(args, "field", "property.set args")
    defer: field_id.release()
    var target_path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(target_path))
    let value_field = unsafe: read(args).get("value") else:
        return edit_fail[json.JsonValue]("BOBA_MALFORMED", "property.set requires value")
    let doc_index_opt = find_scene_draft_index(draft, scene_id.as_str())
    let doc_index = doc_index_opt else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "scene is not present in the draft")
    let ddoc_ptr = draft.documents.get(doc_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "draft document missing")
    if unsafe: read(ddoc_ptr).current_doc.format.as_str().equal(composition.SCENE_FORMAT_V2):
        var catalog = candidate.build_candidate_scene_catalog(
            ref_of(project), ref_of(base), unsafe: read(draft),
        ) else as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        defer: catalog.release()
        var resolved = composition.resolve_scene_catalog(
            ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
        ) else as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        defer: resolved.release()
        let meta_index = resolved.find_meta_index_vec(target_path, node_id.as_str()) else:
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "target path or node not found")
        let mp = resolved.nodes_meta.get(meta_index) else:
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "resolved node metadata missing")
        let flat_id = unsafe: read(mp).flat_id.as_str()
        let node_index = resolved.scene.find_node_index(flat_id) else:
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "resolved node not found")
        let node_ptr = resolved.scene.nodes.get(node_index) else:
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "resolved node missing")
        let node = unsafe: read(node_ptr)
        let comp_index = scene_mod.scene_node_component_index(node, component_id.as_str()) else:
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "component not found on resolved node")
        let comp_ptr = node.components.get(comp_index) else:
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "resolved component missing")
        let comp = unsafe: read(comp_ptr)
        let field_def_ptr = project.schema.find_field(comp.type_id.as_str(), field_id.as_str()) else:
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "field not found on resolved component")
        var decoded_value = value_mod.field_bool(false)
        match project.schema.decode_field_value(comp.type_id.as_str(), field_id.as_str(), value_field, true):
            Result.success as payload:
                decoded_value.release()
                decoded_value = payload.value
            Result.failure as issue_payload:
                var issue = issue_payload.error
                var code = string.String.from_str(issue.code.as_str())
                var message = string.String.from_str(issue.message.as_str())
                issue.release()
                decoded_value.release()
                var failure_result = edit_fail_owned[json.JsonValue](code.as_str(), message)
                code.release()
                return failure_result
        let ref_ok = validate_candidate_reference(
            ref_of(project), ref_of(base), unsafe: read(draft), field_def_ptr, decoded_value,
        ) else as failure:
            decoded_value.release()
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        let _ = ref_ok
        var after_json = state_mod.field_value_to_json(decoded_value)
        decoded_value.release()
        let doc_copy = unsafe: read(ddoc_ptr).current_doc
        let existing_ov = find_override_in_doc(
            ref_of(doc_copy), target_path, node_id.as_str(), component_id.as_str(), field_id.as_str(),
        )
        var before_override = json.make_null()
        match existing_ov:
            Option.some as ov_index:
                let ovp = unsafe: read(ddoc_ptr).current_doc.overrides.get(ov_index.value) else:
                    after_json.release()
                    return edit_fail[json.JsonValue]("BOBA_INTERNAL", "draft override missing")
                before_override.release()
                before_override = unsafe: read(ovp).value_json.clone()
                unsafe:
                    read(ovp).value_json.release()
                    read(ovp).value_json = unsafe: read(value_field).clone()
            Option.none:
                var ov_path = clone_path(target_path)
                unsafe: read(ddoc_ptr).current_doc.overrides.push(composition.AuthoredOverride(
                    path = ov_path,
                    node = string.String.from_str(node_id.as_str()),
                    component = string.String.from_str(component_id.as_str()),
                    field = string.String.from_str(field_id.as_str()),
                    value_json = unsafe: read(value_field).clone(),
                ))
        var addr = scene_edits.make_edit_address(
            target_path, node_id.as_str(), component_id.as_str(), comp.type_id.as_str(), field_id.as_str(),
        )
        set_doc_edit_meta(ddoc_ptr, "property.set", addr, before_override, unsafe: read(value_field))
        addr.release()
        var result = json.make_object()
        result.set_string("scene", scene_id.as_str())
        result.set("path", scene_edits.path_to_json(target_path))
        result.set_string("node", node_id.as_str())
        result.set_string("component", component_id.as_str())
        result.set_string("type", comp.type_id.as_str())
        result.set_string("field", field_id.as_str())
        result.set("before", before_override)
        result.set("after", after_json)
        result.set_bool("committed", false)
        result.set_string("kind", "override")
        return Result[json.JsonValue, errors.RuntimeError].success(value = result)
    if target_path.len > 0:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "v1 scene has no instance path")
    let doc_copy_v1 = unsafe: read(ddoc_ptr).current_doc
    let node_index_v1 = scene_edits.find_authored_node_index(ref_of(doc_copy_v1), node_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "target node not found")
    let node_ptr_v1 = unsafe: read(ddoc_ptr).current_doc.nodes.get(node_index_v1) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "authored node missing")
    let node_copy_v1 = unsafe: read(node_ptr_v1)
    let comp_index_v1 = scene_edits.find_authored_component_index(node_copy_v1, component_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "target component not found")
    let comp_ptr_v1 = node_copy_v1.components.get(comp_index_v1) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "authored component missing")
    let authored_comp = unsafe: read(comp_ptr_v1)
    let field_def_ptr_v1 = project.schema.find_field(authored_comp.type_id.as_str(), field_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "field not found on authored component")
    let field_def_v1 = unsafe: read(field_def_ptr_v1)
    var decoded_v1 = value_mod.field_bool(false)
    match project.schema.decode_field_value(authored_comp.type_id.as_str(), field_id.as_str(), value_field, true):
        Result.success as payload:
            decoded_v1.release()
            decoded_v1 = payload.value
        Result.failure as issue_payload:
            var issue = issue_payload.error
            var code = string.String.from_str(issue.code.as_str())
            var message = string.String.from_str(issue.message.as_str())
            issue.release()
            decoded_v1.release()
            var failure_result = edit_fail_owned[json.JsonValue](code.as_str(), message)
            code.release()
            return failure_result
    let ref_ok_v1 = validate_candidate_reference(
        ref_of(project), ref_of(base), unsafe: read(draft), field_def_ptr_v1, decoded_v1,
    ) else as failure:
        decoded_v1.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = ref_ok_v1
    var before_v1 = json.make_null()
    var after_v1 = state_mod.field_value_to_json(decoded_v1)
    let existing_field = scene_edits.find_authored_field_index(authored_comp, field_id.as_str())
    match existing_field:
        Option.some as fi:
            let fp = authored_comp.fields.get(fi.value) else:
                decoded_v1.release()
                before_v1.release()
                after_v1.release()
                return edit_fail[json.JsonValue]("BOBA_INTERNAL", "authored field missing")
            before_v1.release()
            before_v1 = composition.field_value_to_json(unsafe: read(fp).value)
            unsafe:
                read(fp).value.release()
                read(fp).value = decoded_v1
        Option.none:
            if field_def_v1.has_default:
                before_v1.release()
                before_v1 = composition.field_value_to_json(field_def_v1.default_value)
            let comp_edit_ptr = node_copy_v1.components.get(comp_index_v1) else:
                decoded_v1.release()
                before_v1.release()
                after_v1.release()
                return edit_fail[json.JsonValue]("BOBA_INTERNAL", "authored component missing")
            unsafe: read(comp_edit_ptr).fields.push(composition.AuthoredField(
                id = string.String.from_str(field_id.as_str()),
                value = decoded_v1,
            ))
    var result_v1 = json.make_object()
    result_v1.set_string("scene", scene_id.as_str())
    result_v1.set_string("node", node_id.as_str())
    result_v1.set_string("component", component_id.as_str())
    result_v1.set_string("type", authored_comp.type_id.as_str())
    result_v1.set_string("field", field_id.as_str())
    result_v1.set("before", before_v1)
    result_v1.set("after", after_v1)
    result_v1.set_bool("committed", false)
    return Result[json.JsonValue, errors.RuntimeError].success(value = result_v1)


function last_unmasked_layer(record: composition.FieldProvenance) -> long:
    var winner: long = -1
    var index: ptr_uint = 0
    while index < record.layers.len():
        let lp = record.layers.get(index) else:
            break
        if not unsafe: read(lp).masked:
            winner = long<-index
        index += 1
    if winner < 0 and record.layers.len() > 0:
        winner = long<-record.layers.len() - 1
    return winner


function apply_scene_override_revert(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var scene_id = try doc_util.req_string(args, "scene", "scene.override.revert args")
    defer: scene_id.release()
    var node_id = try doc_util.req_string(args, "node", "scene.override.revert args")
    defer: node_id.release()
    var component_id = try doc_util.req_string(args, "component", "scene.override.revert args")
    defer: component_id.release()
    var field_id = try doc_util.req_string(args, "field", "scene.override.revert args")
    defer: field_id.release()
    var path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(path))
    let doc_index = find_scene_draft_index(draft, scene_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "scene is not present in the draft")
    let ddoc_ptr = draft.documents.get(doc_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "draft document missing")
    if not unsafe: read(ddoc_ptr).current_doc.format.as_str().equal(composition.SCENE_FORMAT_V2):
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "v1 scene has no override layer")
    var catalog = candidate.build_candidate_scene_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var resolved = composition.resolve_scene_catalog(
        ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: resolved.release()
    let prov_opt = find_provenance_entry(resolved, path, node_id.as_str(), component_id.as_str(), field_id.as_str())
    let prov_index = prov_opt else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "target field not found for revert")
    let prov_ptr = resolved.provenance.get(prov_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "provenance record missing")
    let record = unsafe: read(prov_ptr)
    var before_json = composition.field_value_to_json(record.effective_value)
    let doc_copy = unsafe: read(ddoc_ptr).current_doc
    let ov_index_opt = find_override_in_doc(
        ref_of(doc_copy), path, node_id.as_str(), component_id.as_str(), field_id.as_str(),
    )
    let ov_index = ov_index_opt else:
        before_json.release()
        let winner_idx = last_unmasked_layer(record)
        if winner_idx >= 0:
            let wlp = record.layers.get(ptr_uint<-winner_idx) else:
                return edit_fail[json.JsonValue]("BOBA_INTERNAL", "provenance layer missing")
            let winner = unsafe: read(wlp)
            if not winner.owner_document.as_str().equal(scene_id.as_str()):
                return edit_fail[json.JsonValue]("BOBA_NOT_OWNER", "assignment is owned by another scene document")
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "no explicit override in this document layer")
    let removed_opt = unsafe: read(ddoc_ptr).current_doc.overrides.remove(ov_index)
    var removed_json = json.make_null()
    match removed_opt:
        Option.some as removed_payload:
            var removed = removed_payload.value
            removed_json.release()
            removed_json = removed.value_json.clone()
            removed.release()
        Option.none:
            before_json.release()
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "override disappeared")
    var addr = scene_edits.make_edit_address(
        path, node_id.as_str(), component_id.as_str(), record.type_id.as_str(), field_id.as_str(),
    )
    set_doc_edit_meta(ddoc_ptr, "scene.override.revert", addr, removed_json, json.make_null())
    addr.release()
    var after_catalog = candidate.build_candidate_scene_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        before_json.release()
        removed_json.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: after_catalog.release()
    var after_resolved = composition.resolve_scene_catalog(
        ptr_of(after_catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        before_json.release()
        removed_json.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: after_resolved.release()
    let after_prov = find_provenance_entry(
        after_resolved, path, node_id.as_str(), component_id.as_str(), field_id.as_str(),
    ) else:
        before_json.release()
        removed_json.release()
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "resolved provenance missing after revert")
    let after_prov_ptr = after_resolved.provenance.get(after_prov) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "provenance record missing after revert")
    let after_record = unsafe: read(after_prov_ptr)
    var after_json = composition.field_value_to_json(after_record.effective_value)
    var result = json.make_object()
    result.set_bool("reverted", true)
    result.set_string("scene", scene_id.as_str())
    result.set("path", scene_edits.path_to_json(path))
    result.set_string("node", node_id.as_str())
    result.set_string("component", component_id.as_str())
    result.set_string("type", record.type_id.as_str())
    result.set_string("field", field_id.as_str())
    result.set("before", before_json)
    result.set("after", after_json)
    result.set("removed_value", removed_json)
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function json_equal_text(left: json.JsonValue, right: json.JsonValue) -> bool:
    var ltext = json.render_json(left)
    defer: ltext.release()
    var rtext = json.render_json(right)
    defer: rtext.release()
    return ltext.as_str().equal(rtext.as_str())


function apply_scene_override_apply(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var scene_id = try doc_util.req_string(args, "scene", "scene.override.apply args")
    defer: scene_id.release()
    var target_document = try doc_util.req_string(args, "target_document", "scene.override.apply args")
    defer: target_document.release()
    var node_id = try doc_util.req_string(args, "node", "scene.override.apply args")
    defer: node_id.release()
    var component_id = try doc_util.req_string(args, "component", "scene.override.apply args")
    defer: component_id.release()
    var field_id = try doc_util.req_string(args, "field", "scene.override.apply args")
    defer: field_id.release()
    var path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(path))
    if target_document.as_str().equal(scene_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_DOCUMENT_FIELD", "target_document must be an upstream document")
    let source_doc_index = find_scene_draft_index(draft, scene_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "source scene is not present in the draft")
    let target_doc_index = find_scene_draft_index(draft, target_document.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "target scene is not present in the draft")
    let source_doc_ptr = draft.documents.get(source_doc_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "source draft document missing")
    let target_doc_ptr = draft.documents.get(target_doc_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "target draft document missing")
    if not unsafe: read(source_doc_ptr).current_doc.format.as_str().equal(composition.SCENE_FORMAT_V2):
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "source scene has no explicit override layer")
    var source_ov_index = find_override_in_doc(
        ref_of(unsafe: read(source_doc_ptr).current_doc), path, node_id.as_str(),
        component_id.as_str(), field_id.as_str(),
    ) else:
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "source scene has no explicit override at this address")
    let source_ov_ptr = unsafe: read(source_doc_ptr).current_doc.overrides.get(source_ov_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "source override missing")
    var source_value = unsafe: read(source_ov_ptr).value_json.clone()
    defer: source_value.release()
    let optional_value = unsafe: read(args).get("value")
    if optional_value != null:
        if not json_equal_text(unsafe: read(optional_value), source_value):
            return edit_fail[json.JsonValue]("BOBA_STALE_VALUE", "provided value does not match the selected explicit override")
    var catalog = candidate.build_candidate_scene_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var resolved = composition.resolve_scene_catalog(
        ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: resolved.release()
    let prov_index = find_provenance_entry(
        resolved, path, node_id.as_str(), component_id.as_str(), field_id.as_str(),
    ) else:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "source field not found in resolved provenance")
    let prov_ptr_a = resolved.provenance.get(prov_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "provenance record missing")
    let record = unsafe: read(prov_ptr_a)
    let winner_idx = last_unmasked_layer(record)
    if winner_idx < 0:
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "source override is not the winning assignment")
    let winner_ptr = record.layers.get(ptr_uint<-winner_idx) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "winning provenance layer missing")
    let winner_layer = unsafe: read(winner_ptr)
    if not winner_layer.owner_document.as_str().equal(scene_id.as_str()) or
        not winner_layer.kind.as_str().equal("override") or
        not path_eq(winner_layer.path, path):
        return edit_fail[json.JsonValue]("BOBA_OVERRIDE_NOT_FOUND", "source override is masked or not the winning layer")
    # Locate an existing upstream assignment owned by target_document.
    var upstream_index: long = -1
    var li: ptr_uint = 0
    while li < record.layers.len():
        let lp = record.layers.get(li) else:
            break
        let layer = unsafe: read(lp)
        if layer.explicit and layer.owner_document.as_str().equal(target_document.as_str()):
            upstream_index = long<-li
        li += 1
    if upstream_index < 0:
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "target_document does not own an upstream assignment for this field")
    let upstream_ptr = record.layers.get(ptr_uint<-upstream_index) else:
        return edit_fail[json.JsonValue]("BOBA_INTERNAL", "upstream provenance layer missing")
    let upstream = unsafe: read(upstream_ptr)
    var decoded_upstream = value_mod.field_bool(false)
    match project.schema.decode_field_value(record.type_id.as_str(), field_id.as_str(), ptr_of(source_value), true):
        Result.success as payload:
            decoded_upstream.release()
            decoded_upstream = payload.value
        Result.failure as issue_payload:
            var issue = issue_payload.error
            var code = string.String.from_str(issue.code.as_str())
            var message = string.String.from_str(issue.message.as_str())
            issue.release()
            decoded_upstream.release()
            var failure_result = edit_fail_owned[json.JsonValue](code.as_str(), message)
            code.release()
            return failure_result
    var destination_old = json.make_null()
    if upstream.kind.as_str().equal("override"):
        var target_ov_index = find_override_in_doc(
            ref_of(unsafe: read(target_doc_ptr).current_doc), upstream.path,
            upstream.node.as_str(), upstream.component.as_str(), upstream.field.as_str(),
        ) else:
            decoded_upstream.release()
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "upstream target document has no matching override assignment")
        let target_ov_ptr = unsafe: read(target_doc_ptr).current_doc.overrides.get(target_ov_index) else:
            decoded_upstream.release()
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "target override missing")
        destination_old.release()
        destination_old = unsafe: read(target_ov_ptr).value_json.clone()
        unsafe:
            read(target_ov_ptr).value_json.release()
            read(target_ov_ptr).value_json = source_value.clone()
        var taddr = scene_edits.make_edit_address(
            upstream.path, upstream.node.as_str(), upstream.component.as_str(),
            record.type_id.as_str(), upstream.field.as_str(),
        )
        set_doc_edit_meta(target_doc_ptr, "scene.override.apply", taddr, destination_old, source_value)
        taddr.release()
    else if upstream.kind.as_str().equal("authored"):
        let target_doc_copy = unsafe: read(target_doc_ptr).current_doc
        let target_node_idx = scene_edits.find_authored_node_index(
            ref_of(target_doc_copy), upstream.node.as_str(),
        ) else:
            decoded_upstream.release()
            destination_old.release()
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "upstream authored node not found in target document")
        let target_node_ptr = unsafe: read(target_doc_ptr).current_doc.nodes.get(target_node_idx) else:
            decoded_upstream.release()
            destination_old.release()
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "target authored node missing")
        let target_node = unsafe: read(target_node_ptr)
        let target_comp_idx = scene_edits.find_authored_component_index(
            target_node, upstream.component.as_str(),
        ) else:
            decoded_upstream.release()
            destination_old.release()
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "upstream authored component not found in target document")
        let target_comp_ptr = target_node.components.get(target_comp_idx) else:
            decoded_upstream.release()
            destination_old.release()
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "target authored component missing")
        let target_comp = unsafe: read(target_comp_ptr)
        let target_field_idx = scene_edits.find_authored_field_index(
            target_comp, upstream.field.as_str(),
        ) else:
            decoded_upstream.release()
            destination_old.release()
            return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "upstream authored field not found in target document")
        let target_field_ptr = target_comp.fields.get(target_field_idx) else:
            decoded_upstream.release()
            destination_old.release()
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "target authored field missing")
        destination_old.release()
        destination_old = composition.field_value_to_json(unsafe: read(target_field_ptr).value)
        unsafe:
            read(target_field_ptr).value.release()
            read(target_field_ptr).value = decoded_upstream.clone()
        var taddr_auth = scene_edits.make_edit_address(
            upstream.path, upstream.node.as_str(), upstream.component.as_str(),
            record.type_id.as_str(), upstream.field.as_str(),
        )
        set_doc_edit_meta(target_doc_ptr, "scene.override.apply", taddr_auth, destination_old, source_value)
        taddr_auth.release()
    else:
        decoded_upstream.release()
        destination_old.release()
        return edit_fail[json.JsonValue]("BOBA_MISSING_TARGET", "upstream layer kind is not editable")
    # Remove exactly the selected source override.
    let removed_opt = unsafe: read(source_doc_ptr).current_doc.overrides.remove(source_ov_index)
    match removed_opt:
        Option.some as removed_payload:
            var removed = removed_payload.value
            removed.release()
        Option.none:
            decoded_upstream.release()
            destination_old.release()
            return edit_fail[json.JsonValue]("BOBA_INTERNAL", "source override disappeared")
    var saddr = scene_edits.make_edit_address(
        path, node_id.as_str(), component_id.as_str(), record.type_id.as_str(), field_id.as_str(),
    )
    set_doc_edit_meta(source_doc_ptr, "scene.override.apply", saddr, source_value, json.make_null())
    saddr.release()
    decoded_upstream.release()
    # Validate both modified documents resolve in the candidate catalog.
    var after_catalog = candidate.build_candidate_scene_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        destination_old.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: after_catalog.release()
    var resolved_source_after = composition.resolve_scene_catalog(
        ptr_of(after_catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        destination_old.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    resolved_source_after.release()
    var resolved_target_after = composition.resolve_scene_catalog(
        ptr_of(after_catalog), target_document.as_str(), ptr_of(project.schema),
    ) else as failure:
        destination_old.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    resolved_target_after.release()
    var destination_assignment = json.make_object()
    destination_assignment.set_string("owner", upstream.owner_document.as_str())
    destination_assignment.set_string("kind", upstream.kind.as_str())
    destination_assignment.set("path", scene_edits.path_to_json(upstream.path))
    destination_assignment.set_string("node", upstream.node.as_str())
    destination_assignment.set_string("component", upstream.component.as_str())
    destination_assignment.set_string("field", upstream.field.as_str())
    destination_assignment.set("before", destination_old)
    destination_assignment.set("after", source_value.clone())
    var source_removed = json.make_object()
    source_removed.set_string("owner", scene_id.as_str())
    source_removed.set("path", scene_edits.path_to_json(path))
    source_removed.set_string("node", node_id.as_str())
    source_removed.set_string("component", component_id.as_str())
    source_removed.set_string("field", field_id.as_str())
    source_removed.set("value", source_value.clone())
    var result = json.make_object()
    result.set_bool("applied", true)
    result.set_string("kind", "scene.override.apply")
    result.set_string("scene", scene_id.as_str())
    result.set_string("target_document", target_document.as_str())
    result.set("path", scene_edits.path_to_json(path))
    result.set_string("node", node_id.as_str())
    result.set_string("component", component_id.as_str())
    result.set_string("field", field_id.as_str())
    result.set("destination_assignment", destination_assignment)
    result.set("source_override_to_remove", source_removed)
    result.set_bool("committed", false)
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function fields_to_json(document: resource_mod.AuthoredResource) -> json.JsonValue:
    var obj = json.make_object()
    var index: ptr_uint = 0
    while index < document.fields.len():
        let fp = document.fields.get(index) else:
            break
        let field = unsafe: read(fp)
        obj.set(field.id.as_str(), resource_mod.field_value_to_json(field.value))
        index += 1
    return obj


function apply_resource_create(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var new_id = try doc_util.req_string(args, "id", "resource.create args")
    defer: new_id.release()
    var type_id = try doc_util.req_string(args, "type", "resource.create args")
    defer: type_id.release()
    var rel_path = try doc_util.req_string(args, "path", "resource.create args")
    defer: rel_path.release()
    if project.schema.find_resource_type(type_id.as_str()) == null:
        return edit_fail[json.JsonValue]("BOBA_RESOURCE_TYPE", "resource type is not declared in the schema")
    let dest_check = check_new_destination(
        ref_of(project), ref_of(base), unsafe: read(draft), rel_path.as_str(), "resource",
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = dest_check
    var catalog = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    if resource_id_in_catalog(ptr_of(catalog), new_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_DUPLICATE_ID", "resource id already exists in the candidate catalog")
    var empty_fields = json.make_object()
    defer: empty_fields.release()
    var fields_ptr = ptr_of(empty_fields)
    let fields_field = unsafe: read(args).get("fields")
    if fields_field != null:
        if not unsafe: read(fields_field).is_object():
            return edit_fail[json.JsonValue]("BOBA_DOCUMENT_TYPE", "resource fields must be an object")
        fields_ptr = fields_field
    var decoded_fields = vec.Vec[resource_mod.AuthoredResourceField].create()
    var fields_ok = false
    defer:
        if not fields_ok:
            release_resource_fields(ref_of(decoded_fields))
    let decoded_ok = decode_resource_fields(ref_of(project), type_id.as_str(), fields_ptr, ref_of(decoded_fields)) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = decoded_ok
    var document = resource_mod.AuthoredResource(
        format = string.String.from_str(resource_mod.RESOURCE_FORMAT),
        id = string.String.from_str(new_id.as_str()),
        type_id = string.String.from_str(type_id.as_str()),
        has_base = false,
        base_id = string.String.create(),
        fields = decoded_fields,
    )
    var doc_ready = false
    defer:
        if not doc_ready:
            document.release()
    var base_doc = resource_mod.clone_resource_document_authored(document, ptr_of(project.schema)) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    var after_summary = fields_to_json(document)
    defer: after_summary.release()
    draft.resources.push(state_mod.DraftResource(
        path = string.String.from_str(rel_path.as_str()),
        resource_id = string.String.from_str(new_id.as_str()),
        base_hash = string.String.create(),
        base_doc = base_doc,
        current_doc = document,
        edit_kind = string.String.from_str("resource.create"),
        edit_address = make_edit_address_resource(new_id.as_str(), type_id.as_str(), ""),
        edit_before = json.make_null(),
        edit_after = after_summary.clone(),
        is_new = true,
    ))
    doc_ready = true
    fields_ok = true
    var validate_cat = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    validate_cat.release()
    var result = json.make_object()
    result.set_string("resource", new_id.as_str())
    result.set_string("type", type_id.as_str())
    result.set_string("path", rel_path.as_str())
    result.set_bool("created", true)
    result.set("fields", after_summary.clone())
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function apply_resource_duplicate(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var source_id = try doc_util.req_string(args, "source", "resource.duplicate args")
    defer: source_id.release()
    var new_id = try doc_util.req_string(args, "id", "resource.duplicate args")
    defer: new_id.release()
    var rel_path = try doc_util.req_string(args, "path", "resource.duplicate args")
    defer: rel_path.release()
    let dest_check = check_new_destination(
        ref_of(project), ref_of(base), unsafe: read(draft), rel_path.as_str(), "resource",
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = dest_check
    var catalog = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    if resource_id_in_catalog(ptr_of(catalog), new_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_DUPLICATE_ID", "resource id already exists in the candidate catalog")
    var source_resolved = resource_mod.resolve_resource_catalog(
        ptr_of(catalog), source_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: source_resolved.release()
    var new_fields = vec.Vec[resource_mod.AuthoredResourceField].create()
    var fields_ok = false
    defer:
        if not fields_ok:
            release_resource_fields(ref_of(new_fields))
    var fi: ptr_uint = 0
    while fi < source_resolved.fields.len():
        let fp = source_resolved.fields.get(fi) else:
            break
        let field = unsafe: read(fp)
        new_fields.push(resource_mod.AuthoredResourceField(
            id = string.String.from_str(field.id.as_str()),
            value = field.value.clone(),
        ))
        fi += 1
    # Sort copied fields by stable id.
    var i: ptr_uint = 1
    while i < new_fields.len():
        let cur_ptr = new_fields.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        var j = i
        while j > 0:
            let prev_ptr = new_fields.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.id.as_str().compare(cur.id.as_str()) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = new_fields.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    var document = resource_mod.AuthoredResource(
        format = string.String.from_str(resource_mod.RESOURCE_FORMAT),
        id = string.String.from_str(new_id.as_str()),
        type_id = string.String.from_str(source_resolved.type_id.as_str()),
        has_base = false,
        base_id = string.String.create(),
        fields = new_fields,
    )
    var doc_ready = false
    defer:
        if not doc_ready:
            document.release()
    var base_doc = resource_mod.clone_resource_document_authored(document, ptr_of(project.schema)) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    var after_summary = fields_to_json(document)
    defer: after_summary.release()
    draft.resources.push(state_mod.DraftResource(
        path = string.String.from_str(rel_path.as_str()),
        resource_id = string.String.from_str(new_id.as_str()),
        base_hash = string.String.create(),
        base_doc = base_doc,
        current_doc = document,
        edit_kind = string.String.from_str("resource.duplicate"),
        edit_address = make_edit_address_resource(new_id.as_str(), source_resolved.type_id.as_str(), ""),
        edit_before = json.make_null(),
        edit_after = after_summary.clone(),
        is_new = true,
    ))
    doc_ready = true
    fields_ok = true
    var validate_cat = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    validate_cat.release()
    var result = json.make_object()
    result.set_string("resource", new_id.as_str())
    result.set_string("source", source_id.as_str())
    result.set_string("type", source_resolved.type_id.as_str())
    result.set_string("path", rel_path.as_str())
    result.set_bool("created", true)
    result.set_bool("duplicated", true)
    result.set("fields", after_summary.clone())
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function apply_resource_variant_create(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var new_id = try doc_util.req_string(args, "id", "resource.variant.create args")
    defer: new_id.release()
    var base_id = try doc_util.req_string(args, "base", "resource.variant.create args")
    defer: base_id.release()
    var rel_path = try doc_util.req_string(args, "path", "resource.variant.create args")
    defer: rel_path.release()
    let dest_check = check_new_destination(
        ref_of(project), ref_of(base), unsafe: read(draft), rel_path.as_str(), "resource",
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = dest_check
    var catalog = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    if resource_id_in_catalog(ptr_of(catalog), new_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_DUPLICATE_ID", "resource id already exists in the candidate catalog")
    if base_id.as_str().equal(new_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_RESOURCE_CYCLE", "variant cannot use itself as base")
    let base_entry = catalog.find_entry(base_id.as_str()) else:
        return edit_fail[json.JsonValue]("BOBA_RESOURCE_MISSING_REFERENCE", "variant base resource does not exist")
    var base_type = string.String.from_str(unsafe: read(base_entry).type_id.as_str())
    defer: base_type.release()
    var empty_fields = json.make_object()
    defer: empty_fields.release()
    var fields_ptr = ptr_of(empty_fields)
    let fields_field = unsafe: read(args).get("fields")
    if fields_field != null:
        if not unsafe: read(fields_field).is_object():
            return edit_fail[json.JsonValue]("BOBA_DOCUMENT_TYPE", "variant fields must be an object")
        fields_ptr = fields_field
    var decoded_fields = vec.Vec[resource_mod.AuthoredResourceField].create()
    var fields_ok = false
    defer:
        if not fields_ok:
            release_resource_fields(ref_of(decoded_fields))
    let decoded_ok = decode_resource_fields(ref_of(project), base_type.as_str(), fields_ptr, ref_of(decoded_fields)) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = decoded_ok
    var document = resource_mod.AuthoredResource(
        format = string.String.from_str(resource_mod.RESOURCE_FORMAT),
        id = string.String.from_str(new_id.as_str()),
        type_id = string.String.from_str(base_type.as_str()),
        has_base = true,
        base_id = string.String.from_str(base_id.as_str()),
        fields = decoded_fields,
    )
    var doc_ready = false
    defer:
        if not doc_ready:
            document.release()
    var base_doc = resource_mod.clone_resource_document_authored(document, ptr_of(project.schema)) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    var after_summary = fields_to_json(document)
    defer: after_summary.release()
    draft.resources.push(state_mod.DraftResource(
        path = string.String.from_str(rel_path.as_str()),
        resource_id = string.String.from_str(new_id.as_str()),
        base_hash = string.String.create(),
        base_doc = base_doc,
        current_doc = document,
        edit_kind = string.String.from_str("resource.variant.create"),
        edit_address = make_edit_address_resource(new_id.as_str(), base_type.as_str(), ""),
        edit_before = json.make_null(),
        edit_after = after_summary.clone(),
        is_new = true,
    ))
    doc_ready = true
    fields_ok = true
    var validate_cat = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    validate_cat.release()
    var result = json.make_object()
    result.set_string("resource", new_id.as_str())
    result.set_string("base", base_id.as_str())
    result.set_string("type", base_type.as_str())
    result.set_string("path", rel_path.as_str())
    result.set_bool("created", true)
    result.set_bool("variant", true)
    result.set("fields", after_summary.clone())
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function apply_scene_variant_create(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    var new_id = try doc_util.req_string(args, "id", "scene.variant.create args")
    defer: new_id.release()
    var base_id = try doc_util.req_string(args, "base", "scene.variant.create args")
    defer: base_id.release()
    var rel_path = try doc_util.req_string(args, "path", "scene.variant.create args")
    defer: rel_path.release()
    let dest_check = check_new_destination(
        ref_of(project), ref_of(base), unsafe: read(draft), rel_path.as_str(), "scene",
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = dest_check
    var scene_catalog = candidate.build_candidate_scene_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: scene_catalog.release()
    if scene_id_in_catalog(ptr_of(scene_catalog), new_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_DUPLICATE_ID", "scene id already exists in the candidate catalog")
    if base_id.as_str().equal(new_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_INHERITANCE_CYCLE", "scene variant cannot use itself as base")
    if not scene_id_in_catalog(ptr_of(scene_catalog), base_id.as_str()):
        return edit_fail[json.JsonValue]("BOBA_MISSING_REFERENCE", "scene variant base does not exist in the candidate catalog")
    var root = json.make_object()
    defer: root.release()
    root.set_string("format", composition.SCENE_FORMAT_V2)
    root.set_string("id", new_id.as_str())
    root.set_string("base", base_id.as_str())
    root.set("nodes", json.make_array())
    root.set("instances", json.make_array())
    let overrides_field = unsafe: read(args).get("overrides")
    if overrides_field != null:
        if not unsafe: read(overrides_field).is_array():
            return edit_fail[json.JsonValue]("BOBA_DOCUMENT_TYPE", "scene variant overrides must be an array")
        root.set("overrides", unsafe: read(overrides_field).clone())
    else:
        root.set("overrides", json.make_array())
    var document = composition.parse_scene_document_authored(ptr_of(root), ptr_of(project.schema)) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    var doc_ready = false
    defer:
        if not doc_ready:
            document.release()
    var base_doc = composition.clone_scene_document_authored(document, ptr_of(project.schema)) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    var after_doc_json = composition.scene_document_to_json(document)
    defer: after_doc_json.release()
    draft.documents.push(state_mod.DraftDocument(
        path = string.String.from_str(rel_path.as_str()),
        scene_id = string.String.from_str(new_id.as_str()),
        base_hash = string.String.create(),
        base_doc = base_doc,
        current_doc = document,
        edit_kind = string.String.from_str("scene.variant.create"),
        edit_address = json.make_object(),
        edit_before = json.make_null(),
        edit_after = after_doc_json.clone(),
        is_new = true,
    ))
    doc_ready = true
    var validate_catalog = candidate.build_candidate_scene_catalog(
        ref_of(project), ref_of(base), unsafe: read(draft),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    defer: validate_catalog.release()
    var resolved_new = composition.resolve_scene_catalog(
        ptr_of(validate_catalog), new_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    resolved_new.release()
    var result = json.make_object()
    result.set_string("scene", new_id.as_str())
    result.set_string("base", base_id.as_str())
    result.set_string("path", rel_path.as_str())
    result.set_bool("created", true)
    result.set_bool("variant", true)
    result.set("document", after_doc_json.clone())
    return Result[json.JsonValue, errors.RuntimeError].success(value = result)


function operation_allowed(op: str) -> bool:
    return op.equal("property.set") or op.equal("scene.override.revert") or
        op.equal("resource.field.set") or op.equal("resource.override.revert") or
        op.equal("resource.create") or op.equal("resource.duplicate") or
        op.equal("resource.variant.create") or op.equal("scene.variant.create") or
        op.equal("scene.override.apply")


function apply_operation(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: ref[state_mod.Draft],
    op: str,
    args: ptr[json.JsonValue],
) -> Result[json.JsonValue, errors.RuntimeError]:
    if op.equal("property.set"):
        return apply_property_set(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("scene.override.revert"):
        return apply_scene_override_revert(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("scene.override.apply"):
        return apply_scene_override_apply(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("resource.field.set"):
        return apply_resource_field_set(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("resource.override.revert"):
        return apply_resource_override_revert(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("resource.create"):
        return apply_resource_create(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("resource.duplicate"):
        return apply_resource_duplicate(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("resource.variant.create"):
        return apply_resource_variant_create(ref_of(project), ref_of(base), ref_of(draft), args)
    if op.equal("scene.variant.create"):
        return apply_scene_variant_create(ref_of(project), ref_of(base), ref_of(draft), args)
    return edit_fail[json.JsonValue]("BOBA_UNKNOWN_OP", "operation is not allowed in a batch")


function build_operation_address(op: str, args: ptr[json.JsonValue]) -> json.JsonValue:
    var addr = json.make_object()
    if op.equal("resource.field.set") or op.equal("resource.override.revert") or op.equal("resource.create") or
        op.equal("resource.duplicate") or op.equal("resource.variant.create"):
        match unsafe: read(args).get_string("resource"):
            Option.some as v:
                addr.set_string("resource", v.value)
            Option.none:
                pass
        match unsafe: read(args).get_string("id"):
            Option.some as v:
                addr.set_string("resource", v.value)
            Option.none:
                pass
        match unsafe: read(args).get_string("source"):
            Option.some as v:
                addr.set_string("source", v.value)
            Option.none:
                pass
        match unsafe: read(args).get_string("field"):
            Option.some as v:
                addr.set_string("field", v.value)
            Option.none:
                pass
        match unsafe: read(args).get_string("base"):
            Option.some as v:
                addr.set_string("base", v.value)
            Option.none:
                pass
        match unsafe: read(args).get_string("type"):
            Option.some as v:
                addr.set_string("type", v.value)
            Option.none:
                pass
        match unsafe: read(args).get_string("path"):
            Option.some as v:
                addr.set_string("path", v.value)
            Option.none:
                pass
        return addr
    match unsafe: read(args).get_string("scene"):
        Option.some as v:
            addr.set_string("scene", v.value)
        Option.none:
            match unsafe: read(args).get_string("id"):
                Option.some as iv:
                    addr.set_string("scene", iv.value)
                Option.none:
                    pass
    match unsafe: read(args).get_string("target_document"):
        Option.some as tv:
            addr.set_string("target_document", tv.value)
        Option.none:
            pass
    let path_field = unsafe: read(args).get("path")
    if path_field != null:
        addr.set("path", unsafe: read(path_field).clone())
    match unsafe: read(args).get_string("node"):
        Option.some as v:
            addr.set_string("node", v.value)
        Option.none:
            pass
    match unsafe: read(args).get_string("component"):
        Option.some as v:
            addr.set_string("component", v.value)
        Option.none:
            pass
    match unsafe: read(args).get_string("field"):
        Option.some as v:
            addr.set_string("field", v.value)
        Option.none:
            pass
    match unsafe: read(args).get_string("base"):
        Option.some as v:
            addr.set_string("base", v.value)
        Option.none:
            pass
    return addr


function push_diag_code_message(
    diagnostics: ref[json.JsonValue],
    code: str,
    message: str,
    root_id: str,
) -> void:
    var diag = protocol.diag_basic(code, message)
    if root_id.len > 0:
        diag.set_string("root", root_id)
    diagnostics.push(diag)


function validate_candidate_structure(
    project: ref[project_mod.Project],
    base: ref[candidate.CandidateBase],
    draft: state_mod.Draft,
    diagnostics: ref[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    var valid = true
    # Duplicate path check across draft documents and resources.
    var di: ptr_uint = 0
    while di < draft.documents.len():
        let dp = draft.documents.get(di) else:
            break
        let dpath = unsafe: read(dp).path.as_str()
        var scan: ptr_uint = 0
        while scan < draft.resources.len():
            let rp = draft.resources.get(scan) else:
                break
            if unsafe: read(rp).path.as_str().equal(dpath):
                push_diag_code_message(ref_of(diagnostics), "BOBA_CONFLICT", "scene and resource share a destination path", unsafe: read(dp).scene_id.as_str())
                valid = false
            scan += 1
        di += 1
    var resources = candidate.build_candidate_resource_catalog(
        ref_of(project), ref_of(base), draft,
    )
    var resource_ready = false
    var resource_catalog = resource_mod.ResourceCatalog.create()
    defer: resource_catalog.release()
    match resources:
        Result.success as payload:
            resource_catalog.release()
            resource_catalog = payload.value
            resource_ready = true
        Result.failure as failure:
            var err = failure.error
            var code = string.String.from_str(err.code.as_str())
            var msg = string.String.from_str(err.message.as_str())
            err.release()
            diagnostics.push(protocol.diag_basic(code.as_str(), msg.as_str()))
            code.release()
            msg.release()
            valid = false
    var scenes = candidate.build_candidate_scene_catalog(
        ref_of(project), ref_of(base), draft,
    ) else as failure:
        var err = failure
        var code = string.String.from_str(err.code.as_str())
        var msg = string.String.from_str(err.message.as_str())
        err.release()
        diagnostics.push(protocol.diag_basic(code.as_str(), msg.as_str()))
        code.release()
        msg.release()
        return Result[bool, errors.RuntimeError].success(value = false)
    defer: scenes.release()
    var catalog_ref = unsafe: read(ptr_of(scenes))
    var sindex: ptr_uint = 0
    while sindex < catalog_ref.entries.len():
        let ep = catalog_ref.entries.get(sindex) else:
            break
        let entry = unsafe: read(ep)
        var resolved_opt = composition.resolve_scene_catalog(
            ptr_of(scenes), entry.id.as_str(), ptr_of(project.schema),
        )
        match resolved_opt:
            Result.success as rp:
                if resource_ready:
                    var refs = resource_mod.validate_scene_resource_references(
                        rp.value.scene, ptr_of(resource_catalog), ptr_of(project.schema),
                    )
                    match refs:
                        Result.success:
                            pass
                        Result.failure as rf:
                            var err = rf.error
                            var code = string.String.from_str(err.code.as_str())
                            var msg = string.String.from_str(err.message.as_str())
                            err.release()
                            push_diag_code_message(ref_of(diagnostics), code.as_str(), msg.as_str(), entry.id.as_str())
                            code.release()
                            msg.release()
                            valid = false
                rp.value.release()
            Result.failure as rf:
                var err = rf.error
                var code = string.String.from_str(err.code.as_str())
                var msg = string.String.from_str(err.message.as_str())
                err.release()
                push_diag_code_message(ref_of(diagnostics), code.as_str(), msg.as_str(), entry.id.as_str())
                code.release()
                msg.release()
                valid = false
        sindex += 1
    return Result[bool, errors.RuntimeError].success(value = valid)


function invalid_candidate_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    has_draft: bool,
    draft_version: long,
    diagnostics: json.JsonValue,
) -> protocol.ResponseOutcome:
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version, diagnostics, 1,
    )


function draft_owner_ok(meta: ref[protocol.RequestMeta], draft: state_mod.Draft) -> bool:
    if meta.has_owner and meta.owner.len() > 0 and not meta.owner.as_str().equal(draft.owner.as_str()):
        return false
    return true


function draft_envelope_error(
    meta: ref[protocol.RequestMeta],
    st: ref[state_mod.ProjectState],
    draft: state_mod.Draft,
    project: ref[project_mod.Project],
) -> Option[protocol.ResponseOutcome]:
    if not draft_owner_ok(ref_of(meta), draft):
        var diag = protocol.diag_basic("BOBA_NOT_OWNER", "draft owner does not match the request owner")
        return Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
            protocol.diagnostics_one(diag), 1,
        ))
    if meta.has_expected_revision and (not meta.expected_revision.as_str().equal(st.revision.as_str()) or
        not meta.expected_revision.as_str().equal(draft.base_revision.as_str())):
        var diag = protocol.diag_basic("BOBA_STALE_REVISION", "expected revision does not match the committed revision")
        return Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
            protocol.diagnostics_one(diag), 1,
        ))
    if meta.has_expected_draft_version and meta.expected_draft_version != draft.version:
        var diag = protocol.diag_basic("BOBA_STALE_DRAFT", "expected draft version does not match")
        return Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
            protocol.diagnostics_one(diag), 1,
        ))
    if not draft.base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()):
        var diag = protocol.diag_basic("BOBA_STALE_SCHEMA", "draft schema no longer matches the project schema")
        return Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
            protocol.diagnostics_one(diag), 1,
        ))
    if not draft.base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
        var diag = protocol.diag_basic("BOBA_RUNNER_MISMATCH", "draft runner binding changed; regenerate and rebuild")
        return Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
            protocol.diagnostics_one(diag), 1,
        ))
    return Option[protocol.ResponseOutcome].none()


public function handle_draft_batch(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.batch requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.batch requires expected_revision and expected_draft_version")
    let args = ptr_of(meta.args)
    let ops_field = unsafe: read(args).get("operations") else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "draft.batch requires operations array")
    if not unsafe: read(ops_field).is_array():
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_TYPE", "operations must be an array")
    let op_count = unsafe: read(ops_field).array_len()
    if op_count == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "draft.batch requires at least one operation")
    if op_count > MAX_BATCH_OPERATIONS:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_LIMIT", "batch operation count exceeds limit")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    var has_batch_key = meta.has_idempotency and meta.idempotency_key.len > 0
    var replay_scope = string.String.create()
    defer: replay_scope.release()
    var replay_request_hash = string.String.create()
    defer: replay_request_hash.release()
    if has_batch_key:
        var computed_scope = protocol.idempotency_scope(ref_of(meta))
        replay_scope.release()
        replay_scope = computed_scope
        var computed_hash = protocol.request_payload_hash(ref_of(meta))
        replay_request_hash.release()
        replay_request_hash = computed_hash
        let replay_ptr = drafts.find_replay(replay_scope.as_str())
        if replay_ptr != null:
            if not unsafe: read(replay_ptr).request_hash.as_str().equal(replay_request_hash.as_str()):
                var diag = protocol.diag_basic(
                    "BOBA_IDEMPOTENCY_CONFLICT",
                    "idempotency key reused with a different payload",
                )
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), false, 0,
                    protocol.diagnostics_one(diag), 1,
                ))
            let stored = unsafe: read(replay_ptr).response.clone()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(
                value = replay_outcome(stored, meta.request_id.as_str()),
            )
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    if not draft.mode.as_str().equal("multi"):
        var diag = protocol.diag_basic("BOBA_DRAFT_MODE_REQUIRED", "draft.batch requires a draft begun with mode multi")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version, protocol.diagnostics_one(diag), 1,
        ))
    match draft_envelope_error(ref_of(meta), ref_of(st), draft, ref_of(project)):
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    var base = candidate.load_candidate_base(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: base.release()
    var operations_out = json.make_array()
    var operations_ok = false
    defer:
        if not operations_ok:
            operations_out.release()
    var op_index: ptr_uint = 0
    while op_index < op_count:
        let item = unsafe: read(ops_field).array_get(op_index) else:
            break
        if not unsafe: read(item).is_object():
            var diag = protocol.diag_basic("BOBA_DOCUMENT_TYPE", "batch operation entry must be an object")
            diag.set_int("operation_index", long<-op_index)
            operations_out.release()
            operations_ok = true
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                protocol.diagnostics_one(diag), 1,
            ))
        let child_keys = array[str, 2]("op", "args")
        match doc_util.check_allowed_keys(item, child_keys.as_span(), "batch operation"):
            Option.some as issue:
                var err = issue.value
                var diag = protocol.diag_basic(err.code.as_str(), err.message.as_str())
                err.release()
                diag.set_int("operation_index", long<-op_index)
                operations_out.release()
                operations_ok = true
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                    protocol.diagnostics_one(diag), 1,
                ))
            Option.none:
                pass
        var child_op = ""
        match unsafe: read(item).get_string("op"):
            Option.some as op_val:
                child_op = op_val.value
            Option.none:
                var diag = protocol.diag_basic("BOBA_DOCUMENT_FIELD", "batch operation requires op string")
                diag.set_int("operation_index", long<-op_index)
                operations_out.release()
                operations_ok = true
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                    protocol.diagnostics_one(diag), 1,
                ))
        if not operation_allowed(child_op):
            var op_known = false
            match protocol.find_operation(child_op):
                Option.some:
                    op_known = true
                Option.none:
                    pass
            var code_text = if not op_known: "BOBA_UNKNOWN_OP" else: "BOBA_CHILD_OP_FORBIDDEN"
            var diag = protocol.diag_basic(code_text, "operation is not allowed inside draft.batch")
            diag.set_int("operation_index", long<-op_index)
            diag.set_string("operation", child_op)
            operations_out.release()
            operations_ok = true
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                protocol.diagnostics_one(diag), 1,
            ))
        var empty_child_args = json.make_object()
        var child_args_ptr = ptr_of(empty_child_args)
        let child_args_field = unsafe: read(item).get("args")
        if child_args_field != null:
            if not unsafe: read(child_args_field).is_object():
                empty_child_args.release()
                var diag = protocol.diag_basic("BOBA_DOCUMENT_TYPE", "batch operation args must be an object")
                diag.set_int("operation_index", long<-op_index)
                diag.set_string("operation", child_op)
                operations_out.release()
                operations_ok = true
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                    protocol.diagnostics_one(diag), 1,
                ))
            child_args_ptr = child_args_field
        var applied = apply_operation(
            ref_of(project), ref_of(base), unsafe: read(draft_ptr), child_op, child_args_ptr,
        )
        var addr = build_operation_address(child_op, child_args_ptr)
        match applied:
            Result.success as payload:
                var summary = json.make_object()
                summary.set_int("index", long<-op_index)
                summary.set_string("op", child_op)
                summary.set("address", addr)
                summary.set("result", payload.value)
                operations_out.push(summary)
            Result.failure as failure:
                var err = failure.error
                var diag = protocol.diag_basic(err.code.as_str(), err.message.as_str())
                err.release()
                diag.set_int("operation_index", long<-op_index)
                diag.set_int("index", long<-op_index)
                diag.set_string("operation", child_op)
                diag.set("address", addr)
                var cause = json.make_object()
                match diag.get_string("code"):
                    Option.some as cv:
                        cause.set_string("code", cv.value)
                    Option.none:
                        pass
                match diag.get_string("message"):
                    Option.some as mv:
                        cause.set_string("message", mv.value)
                    Option.none:
                        pass
                diag.set("cause", cause)
                empty_child_args.release()
                operations_out.release()
                operations_ok = true
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                    protocol.diagnostics_one(diag), 1,
                ))
        empty_child_args.release()
        op_index += 1
    # Final-state structural validation on the complete candidate.
    var diagnostics = json.make_array()
    defer: diagnostics.release()
    var valid = validate_candidate_structure(
        ref_of(project), ref_of(base), unsafe: read(draft_ptr), ref_of(diagnostics),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    if not valid:
        if diagnostics.array_len() > 0:
            let first_ptr = diagnostics.array_get(0)
            if first_ptr != null:
                var first = first_ptr
                unsafe:
                    read(first).set_int("operation_index", -1)
                    read(first).set_string("phase", "final_state")
                    var involved = json.make_array()
                    var oi: ptr_uint = 0
                    while oi < operations_out.array_len():
                        involved.push_int(long<-oi)
                        oi += 1
                    read(first).set("involved_operations", involved)
        operations_out.release()
        operations_ok = true
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version, diagnostics, 1,
        ))
    var entries = changeset.build_changeset(ref_of(project), unsafe: read(draft_ptr)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    var entries_ok = false
    defer:
        if not entries_ok:
            changeset.release_change_entries(ref_of(entries))
    let changed_docs = long<-entries.len()
    var changed = entries.len() > 0
    if changed:
        unsafe: read(draft_ptr).version += 1
    operations_ok = true
    entries_ok = true
    changeset.release_change_entries(ref_of(entries))
    var new_version = unsafe: read(draft_ptr).version
    var result = json.make_object()
    result.set_string("transaction", meta.transaction.as_str())
    result.set_string("mode", "multi")
    result.set_bool("committed", false)
    result.set_bool("changed", changed)
    result.set_int("draft_version", new_version)
    result.set_int("operation_count", long<-op_count)
    result.set("operations", operations_out)
    result.set_int("changed_document_count", changed_docs)
    var response_outcome = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
    )
    var replay_added = false
    if has_batch_key:
        drafts.replays.push(state_mod.DraftReplay(
            scope = string.String.from_str(replay_scope.as_str()),
            request_hash = string.String.from_str(replay_request_hash.as_str()),
            response = response_outcome.response.clone(),
        ))
        replay_added = true
    if changed or replay_added:
        let save_injected = io_util.fail_if_injected("draft_batch_save", meta.transaction.as_str()) else as failure:
            response_outcome.response.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        let _ = save_injected
        journal.test_point("draft_batch_before_persist", 100)
        match state_mod.save_drafts(project.root.as_str(), drafts):
            Result.failure as failure:
                response_outcome.response.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
            Result.success:
                pass
        journal.test_point("draft_batch_after_persist", 101)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = response_outcome)


public function handle_multi_single_operation(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
    op_name: str,
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let op_label = op_name
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "operation requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "operation requires expected_revision and expected_draft_version")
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
    if not draft.mode.as_str().equal("multi"):
        var diag = protocol.diag_basic("BOBA_DRAFT_MODE_REQUIRED", "operation requires a draft begun with mode multi")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), true, draft.version, protocol.diagnostics_one(diag), 1,
        ))
    match draft_envelope_error(ref_of(meta), ref_of(st), draft, ref_of(project)):
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    var base = candidate.load_candidate_base(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: base.release()
    let args = ptr_of(meta.args)
    match apply_operation(ref_of(project), ref_of(base), unsafe: read(draft_ptr), op_label, args):
        Result.success as payload:
            var applied_json = payload.value
            var diagnostics = json.make_array()
            defer: diagnostics.release()
            var valid = validate_candidate_structure(
                ref_of(project), ref_of(base), unsafe: read(draft_ptr), ref_of(diagnostics),
            ) else as failure:
                applied_json.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
            if not valid:
                applied_json.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), true, draft.version, diagnostics.clone(), 1,
                ))
            var entries = changeset.build_changeset(ref_of(project), unsafe: read(draft_ptr)) else as failure:
                applied_json.release()
                return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
            var changed = entries.len() > 0
            changeset.release_change_entries(ref_of(entries))
            if changed:
                unsafe: read(draft_ptr).version += 1
                match state_mod.save_drafts(project.root.as_str(), drafts):
                    Result.failure as failure:
                        applied_json.release()
                        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
                    Result.success:
                        pass
            var new_version = unsafe: read(draft_ptr).version
            applied_json.set_string("transaction", meta.transaction.as_str())
            applied_json.set_string("mode", "multi")
            applied_json.set_bool("changed", changed)
            applied_json.set_int("draft_version", new_version)
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
                meta.request_id.as_str(), st.revision.as_str(), true, new_version, applied_json,
            ))
        Result.failure as failure:
            var err = failure.error
            var diag = protocol.diag_basic(err.code.as_str(), err.message.as_str())
            err.release()
            diag.set_string("operation", op_label)
            diag.set("address", build_operation_address(op_label, args))
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), true, draft.version,
                protocol.diagnostics_one(diag), 1,
            ))
