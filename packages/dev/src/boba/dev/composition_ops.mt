## M4.1 composition operations: override revert, impact previews, detach
## operations, and cross-document preview-only apply.

import std.fmt as fmt_mod
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.dev.scene_edits as scene_edits
import boba.dev.state as state_mod
import boba.dev.target as target_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public struct ImpactResult:
    changed: json.JsonValue
    masked: json.JsonValue
    unchanged: json.JsonValue
    failures: json.JsonValue
    assignment: json.JsonValue
    unchanged_count: long


extending ImpactResult:
    public editable function release() -> void:
        this.changed.release()
        this.masked.release()
        this.unchanged.release()
        this.failures.release()
        this.assignment.release()


function impact_result_create() -> ImpactResult:
    return ImpactResult(
        changed = json.make_array(),
        masked = json.make_array(),
        unchanged = json.make_array(),
        failures = json.make_array(),
        assignment = json.make_null(),
        unchanged_count = 0,
    )


function block_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    draft_version: long,
    has_draft: bool,
    code: str,
    message: str,
    target: span[str],
) -> protocol.ResponseOutcome:
    var diag = protocol.diag_with_target(code, message, target)
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version,
        protocol.diagnostics_one(diag), 1,
    )


function diag_failure_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    draft_version: long,
    has_draft: bool,
    diag: json.JsonValue,
) -> protocol.ResponseOutcome:
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version,
        protocol.diagnostics_one(diag), 1,
    )


function impact_incomplete_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    has_draft: bool,
    draft_version: long,
    impact: ImpactResult,
) -> protocol.ResponseOutcome:
    var diagnostics = json.make_array()
    var index: ptr_uint = 0
    while index < impact.failures.array_len():
        let fp = impact.failures.array_get(index) else:
            break
        let failure = unsafe: read(fp)
        var root = string.String.create()
        var code = string.String.create()
        var cause_message = string.String.create()
        match failure.get_string("root"):
            Option.some as value:
                root.append(value.value)
            Option.none:
                pass
        match failure.get_string("code"):
            Option.some as value:
                code.append(value.value)
            Option.none:
                pass
        match failure.get_string("message"):
            Option.some as value:
                cause_message.append(value.value)
            Option.none:
                pass
        var message = string.String.create()
        message.append("impact analysis incomplete: root '")
        message.append(root.as_str())
        message.append("' failed to resolve: ")
        message.append(code.as_str())
        message.append(": ")
        message.append(cause_message.as_str())
        var diag = protocol.diag_basic("BOBA_IMPACT_INCOMPLETE", message.as_str())
        diag.set_string("root", root.as_str())
        var cause = json.make_object()
        cause.set_string("code", code.as_str())
        cause.set_string("message", cause_message.as_str())
        diag.set("cause", cause)
        diag.set("failures", impact.failures.clone())
        diagnostics.push(diag)
        message.release()
        root.release()
        code.release()
        cause_message.release()
        index += 1
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version,
        diagnostics, 1,
    )


function append_impact_failure(
    impact: ref[ImpactResult],
    root: str,
    phase: str,
    code: str,
    message: str,
) -> void:
    var obj = json.make_object()
    obj.set_string("root", root)
    obj.set_string("phase", phase)
    obj.set_string("code", code)
    obj.set_string("message", message)
    impact.failures.push(obj)


function clone_path_local(path: vec.Vec[string.String]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    var index: ptr_uint = 0
    while index < path.len():
        let pp = path.get(index) else:
            break
        result.push(string.String.from_str(unsafe: read(pp).as_str()))
        index += 1
    return result


function draft_precheck(
    meta: ref[protocol.RequestMeta],
    st: ref[state_mod.ProjectState],
    drafts: ref[state_mod.DraftStore],
    target: span[str],
) -> Result[Option[protocol.ResponseOutcome], errors.RuntimeError]:
    let draft_index_opt = drafts.find_draft(meta.transaction.as_str())
    let draft_index = draft_index_opt else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
            )),
        )
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[Option[protocol.ResponseOutcome]]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    if meta.has_owner and meta.owner.len() > 0 and not meta.owner.as_str().equal(draft.owner.as_str()):
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = block_outcome(
                meta, st.revision.as_str(), draft.version, true,
                "BOBA_NOT_OWNER", "draft owner does not match the request owner", target,
            )),
        )
    if not meta.expected_revision.as_str().equal(st.revision.as_str()) or not meta.expected_revision.as_str().equal(draft.base_revision.as_str()):
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = block_outcome(
                meta, st.revision.as_str(), draft.version, true,
                "BOBA_STALE_REVISION", "expected revision does not match the current committed revision", target,
            )),
        )
    if meta.expected_draft_version != draft.version:
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = block_outcome(
                meta, st.revision.as_str(), draft.version, true,
                "BOBA_STALE_DRAFT", "expected draft version does not match", target,
            )),
        )
    return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(value = Option[protocol.ResponseOutcome].none())


function check_fingerprints(
    meta: ref[protocol.RequestMeta],
    st: ref[state_mod.ProjectState],
    draft: state_mod.Draft,
    project: ref[project_mod.Project],
    target: span[str],
) -> Option[protocol.ResponseOutcome]:
    if not draft.base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()):
        return Option[protocol.ResponseOutcome].some(value = block_outcome(
            meta, st.revision.as_str(), draft.version, true,
            "BOBA_STALE_SCHEMA", "draft schema no longer matches the project schema", target,
        ))
    if not draft.base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
        return Option[protocol.ResponseOutcome].some(value = block_outcome(
            meta, st.revision.as_str(), draft.version, true,
            "BOBA_RUNNER_MISMATCH", "draft runner binding changed; regenerate and rebuild", target,
        ))
    return Option[protocol.ResponseOutcome].none()


function load_read_catalog(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    if meta.has_transaction:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        defer: drafts.release()
        let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
            return doc_util.fail[composition.SceneCatalog]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        let dp = drafts.drafts.get(draft_index) else:
            return doc_util.fail[composition.SceneCatalog]("BOBA_INTERNAL", "draft missing")
        return target_mod.build_draft_catalog(ref_of(project), unsafe: read(dp))
    return target_mod.build_committed_catalog_authored(ref_of(project))


function release_catalog_quietly(catalog: ref[composition.SceneCatalog]) -> void:
    catalog.release()


function last_non_masked_layer_index(record: composition.FieldProvenance) -> long:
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


function matching_layer_index_in_record(
    record: composition.FieldProvenance,
    source_scene: str,
    source_path: vec.Vec[string.String],
    filter_node: str,
    filter_component: str,
    filter_field: str,
) -> long:
    var index: ptr_uint = 0
    while index < record.layers.len():
        let lp = record.layers.get(index) else:
            break
        let layer = unsafe: read(lp)
        if layer.owner_document.as_str().equal(source_scene) and
            scene_edits.path_equals(layer.path, source_path):
            var node_ok = filter_node.len == 0 or layer.node.as_str().equal(filter_node)
            var comp_ok = filter_component.len == 0 or layer.component.as_str().equal(filter_component)
            var field_ok = filter_field.len == 0 or layer.field.as_str().equal(filter_field)
            if node_ok and comp_ok and field_ok:
                return long<-index
        index += 1
    return -1


function append_impact_entry(
    arr: ref[json.JsonValue],
    root_scene: str,
    record: composition.FieldProvenance,
    before: value_mod.FieldValue,
    after: value_mod.FieldValue,
    source_before: value_mod.FieldValue,
    source_after: value_mod.FieldValue,
    masked_by: ptr[composition.ProvenanceLayer]?,
    masked: bool,
) -> void:
    var obj = json.make_object()
    obj.set_string("scene", root_scene)
    obj.set("path", scene_edits.path_to_json(record.path))
    obj.set_string("node", record.node.as_str())
    obj.set_string("component", record.component.as_str())
    obj.set_string("type", record.type_id.as_str())
    obj.set_string("field", record.field.as_str())
    obj.set("before", composition.field_value_to_json(before))
    obj.set("after", composition.field_value_to_json(after))
    obj.set("source_before", composition.field_value_to_json(source_before))
    obj.set("source_after", composition.field_value_to_json(source_after))
    if masked:
        obj.set_bool("masked", true)
        if masked_by != null:
            let layer = unsafe: read(masked_by)
            var by = json.make_object()
            by.set_string("owner", layer.owner_document.as_str())
            by.set("path", scene_edits.path_to_json(layer.path))
            by.set_string("node", layer.node.as_str())
            by.set_string("component", layer.component.as_str())
            by.set_string("field", layer.field.as_str())
            by.set("value", composition.field_value_to_json(layer.value))
            obj.set("masked_by", by)
        else:
            obj.set_null("masked_by")
    else:
        obj.set_bool("masked", false)
    arr.push(obj)


function append_unchanged_assignment_entry(
    arr: ref[json.JsonValue],
    root_scene: str,
    record: composition.FieldProvenance,
    old_effective: value_mod.FieldValue,
    new_effective: value_mod.FieldValue,
    source_before: value_mod.FieldValue,
    source_after: value_mod.FieldValue,
    masked: bool,
    reason: str,
    assignment_added: bool,
) -> void:
    var obj = json.make_object()
    obj.set_string("scene", root_scene)
    obj.set("path", scene_edits.path_to_json(record.path))
    obj.set_string("node", record.node.as_str())
    obj.set_string("component", record.component.as_str())
    obj.set_string("type", record.type_id.as_str())
    obj.set_string("field", record.field.as_str())
    obj.set("before", composition.field_value_to_json(old_effective))
    obj.set("after", composition.field_value_to_json(new_effective))
    obj.set("source_before", composition.field_value_to_json(source_before))
    obj.set("source_after", composition.field_value_to_json(source_after))
    obj.set_bool("masked", masked)
    obj.set_bool("changed", false)
    obj.set_bool("explicit_assignment", true)
    obj.set_bool("assignment_added", assignment_added)
    obj.set_string("reason", reason)
    arr.push(obj)


function collect_instance_refs(inst: composition.AuthoredInstance, targets: ref[vec.Vec[string.String]]) -> void:
    if not inst.uses_inline:
        targets.push(string.String.from_str(inst.scene_ref.as_str()))
        return
    var index: ptr_uint = 0
    while index < inst.inline_instances.len():
        let ip = inst.inline_instances.get(index) else:
            break
        collect_instance_refs(unsafe: read(ip), ref_of(targets))
        index += 1


function collect_document_refs(document: composition.AuthoredScene, targets: ref[vec.Vec[string.String]]) -> void:
    if document.has_base:
        targets.push(string.String.from_str(document.base_id.as_str()))
    var index: ptr_uint = 0
    while index < document.instances.len():
        let ip = document.instances.get(index) else:
            break
        collect_instance_refs(unsafe: read(ip), ref_of(targets))
        index += 1


function string_vec_contains(items: vec.Vec[string.String], target: str) -> bool:
    var index: ptr_uint = 0
    while index < items.len():
        let ip = items.get(index) else:
            break
        if unsafe: read(ip).as_str().equal(target):
            return true
        index += 1
    return false


function release_string_list(items: ref[vec.Vec[string.String]]) -> void:
    var index: ptr_uint = 0
    while index < items.len():
        let ip = items.get(index) else:
            break
        unsafe: read(ip).release()
        index += 1
    items.release()


function catalog_dependents(catalog: ptr[composition.SceneCatalog], target_scene: str) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    let catalog_ref = unsafe: read(catalog)
    var index: ptr_uint = 0
    while index < catalog_ref.entries.len():
        let ep = catalog_ref.entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        if not entry.id.as_str().equal(target_scene):
            var pending = vec.Vec[string.String].create()
            var visited = vec.Vec[string.String].create()
            collect_document_refs(entry.document, ref_of(pending))
            var found = false
            var cursor: ptr_uint = 0
            while cursor < pending.len() and not found:
                let refp = pending.get(cursor) else:
                    break
                let ref_id = unsafe: read(refp).as_str()
                if ref_id.equal(target_scene):
                    found = true
                    break
                if not string_vec_contains(visited, ref_id):
                    visited.push(string.String.from_str(ref_id))
                    let ref_doc = unsafe: read(catalog).find_scene(ref_id)
                    if ref_doc != null:
                        let rd = unsafe: read(ref_doc)
                        collect_document_refs(rd, ref_of(pending))
                cursor += 1
            release_string_list(ref_of(pending))
            release_string_list(ref_of(visited))
            if found:
                result.push(string.String.from_str(entry.id.as_str()))
        index += 1
    return result


function string_list_to_json(items: vec.Vec[string.String]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < items.len():
        let ip = items.get(index) else:
            break
        arr.push_string(unsafe: read(ip).as_str())
        index += 1
    return arr


function playable_scene_ids(
    project: ref[project_mod.Project],
    catalog: ptr[composition.SceneCatalog],
) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    if project.playable_scenes.len() > 0:
        var index: ptr_uint = 0
        while index < project.playable_scenes.len():
            let ip = project.playable_scenes.get(index) else:
                break
            result.push(string.String.from_str(unsafe: read(ip).as_str()))
            index += 1
        return result
    let catalog_ref = unsafe: read(catalog)
    var eindex: ptr_uint = 0
    while eindex < catalog_ref.entries.len():
        let ep = catalog_ref.entries.get(eindex) else:
            break
        result.push(string.String.from_str(unsafe: read(ep).id.as_str()))
        eindex += 1
    return result


function find_layer_exact(
    record: composition.FieldProvenance,
    owner_document: str,
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> long:
    var index: ptr_uint = 0
    while index < record.layers.len():
        let lp = record.layers.get(index) else:
            break
        let layer = unsafe: read(lp)
        if layer.owner_document.as_str().equal(owner_document) and
            scene_edits.path_equals(layer.path, path) and
            layer.node.as_str().equal(node) and
            layer.component.as_str().equal(component) and
            layer.field.as_str().equal(field):
            return long<-index
        index += 1
    return -1


function find_provenance_matching(
    resolved: composition.ResolvedScene,
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> Option[ptr[composition.FieldProvenance]]:
    var index: ptr_uint = 0
    while index < resolved.provenance.len():
        let pp = resolved.provenance.get(index) else:
            break
        let record = unsafe: read(pp)
        if scene_edits.path_equals(record.path, path) and
            record.node.as_str().equal(node) and
            record.component.as_str().equal(component) and
            record.field.as_str().equal(field):
            return Option[ptr[composition.FieldProvenance]].some(value = pp)
        index += 1
    return Option[ptr[composition.FieldProvenance]].none()


function update_scene_document_with_assignment(
    document: ref[composition.AuthoredScene],
    source_path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
    proposed: value_mod.FieldValue,
) -> Result[bool, errors.RuntimeError]:
    if document.format.as_str().equal(composition.SCENE_FORMAT_V2):
        let existing = scene_edits.find_override_index_in_document(
            ref_of(document), source_path, node, component, field,
        )
        match existing:
            Option.some as ov_index:
                let ovp = document.overrides.get(ov_index.value) else:
                    return doc_util.fail[bool]("BOBA_INTERNAL", "candidate override missing")
                var proposed_json = composition.field_value_to_json(proposed)
                unsafe:
                    read(ovp).value_json.release()
                    read(ovp).value_json = proposed_json
            Option.none:
                document.overrides.push(composition.AuthoredOverride(
                    path = clone_path_local(source_path),
                    node = string.String.from_str(node),
                    component = string.String.from_str(component),
                    field = string.String.from_str(field),
                    value_json = composition.field_value_to_json(proposed),
                ))
        return Result[bool, errors.RuntimeError].success(value = true)
    if source_path.len() > 0:
        return doc_util.fail[bool]("BOBA_MISSING_TARGET", "v1 scene has no instance path for candidate assignment")
    let node_index = scene_edits.find_authored_node_index(ref_of(document), node) else:
        return doc_util.fail[bool]("BOBA_MISSING_TARGET", "candidate target node not found")
    let np = document.nodes.get(node_index) else:
        return doc_util.fail[bool]("BOBA_INTERNAL", "candidate node missing")
    let comp_index = scene_edits.find_authored_component_index(unsafe: read(np), component) else:
        return doc_util.fail[bool]("BOBA_MISSING_TARGET", "candidate target component not found")
    let cp = unsafe: read(np).components.get(comp_index) else:
        return doc_util.fail[bool]("BOBA_INTERNAL", "candidate component missing")
    let field_index = scene_edits.find_authored_field_index(unsafe: read(cp), field)
    match field_index:
        Option.some as fi:
            let fp = unsafe: read(cp).fields.get(fi.value) else:
                return doc_util.fail[bool]("BOBA_INTERNAL", "candidate field missing")
            unsafe:
                read(fp).value.release()
                read(fp).value = proposed.clone()
        Option.none:
            unsafe: read(cp).fields.push(composition.AuthoredField(
                id = string.String.from_str(field),
                value = proposed.clone(),
            ))
    return Result[bool, errors.RuntimeError].success(value = true)


function build_candidate_catalog(
    catalog: ptr[composition.SceneCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
    source_document: str,
    source_path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
    proposed: value_mod.FieldValue,
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    var result = composition.SceneCatalog.create()
    var completed = false
    defer:
        if not completed:
            result.release()
    let catalog_ref = unsafe: read(catalog)
    var found_source = false
    var index: ptr_uint = 0
    while index < catalog_ref.entries.len():
        let ep = catalog_ref.entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        var cloned = composition.clone_scene_document_authored(entry.document, registry) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        var cloned_released = false
        if entry.id.as_str().equal(source_document):
            found_source = true
            let updated = update_scene_document_with_assignment(
                ref_of(cloned), source_path, node, component, field, proposed,
            )
            match updated:
                Result.success:
                    pass
                Result.failure as failure:
                    cloned.release()
                    return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure.error)
        let added = composition.scene_catalog_add(ref_of(result), cloned, registry)
        match added:
            Result.success:
                cloned.release()
                cloned_released = true
            Result.failure as failure:
                cloned.release()
                return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure.error)
        let _ = cloned_released
        index += 1
    if not found_source:
        return doc_util.fail[composition.SceneCatalog]("BOBA_MISSING_TARGET", "candidate source document is not in the selected catalog")
    completed = true
    return Result[composition.SceneCatalog, errors.RuntimeError].success(value = result)


function document_replacing_assignment_exists(
    catalog: ptr[composition.SceneCatalog],
    source_document: str,
    source_path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> bool:
    let doc_ptr = unsafe: read(catalog).find_scene(source_document)
    if doc_ptr == null:
        return false
    let document = unsafe: read(doc_ptr)
    if document.format.as_str().equal(composition.SCENE_FORMAT_V2):
        let existing = scene_edits.find_override_index_in_document(
            ref_of(document), source_path, node, component, field,
        )
        match existing:
            Option.some:
                return true
            Option.none:
                return false
    if source_path.len() > 0:
        return false
    let node_index = scene_edits.find_authored_node_index(ref_of(document), node) else:
        return false
    let np = document.nodes.get(node_index) else:
        return false
    let comp_index = scene_edits.find_authored_component_index(unsafe: read(np), component) else:
        return false
    let cp = unsafe: read(np).components.get(comp_index) else:
        return false
    let field_index = scene_edits.find_authored_field_index(unsafe: read(cp), field)
    match field_index:
        Option.some:
            return true
        Option.none:
            return false


function append_assignment_description(
    impact: ref[ImpactResult],
    source_document: str,
    source_path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
    proposed: value_mod.FieldValue,
    replaced_existing: bool,
) -> void:
    var obj = json.make_object()
    obj.set_string("document", source_document)
    obj.set("path", scene_edits.path_to_json(source_path))
    obj.set_string("node", node)
    obj.set_string("component", component)
    obj.set_string("field", field)
    obj.set("value", composition.field_value_to_json(proposed))
    obj.set_bool("explicit_assignment", true)
    obj.set_bool("replaced_existing", replaced_existing)
    impact.assignment.release()
    impact.assignment = obj


function compute_value_impact(
    project: ref[project_mod.Project],
    catalog: ptr[composition.SceneCatalog],
    source_scene: str,
    source_path: vec.Vec[string.String],
    filter_node: str,
    filter_component: str,
    filter_field: str,
    proposed: value_mod.FieldValue,
) -> Result[ImpactResult, errors.RuntimeError]:
    var impact = impact_result_create()
    var impact_ready = false
    defer:
        if not impact_ready:
            impact.release()
    let replaced = document_replacing_assignment_exists(
        catalog, source_scene, source_path, filter_node, filter_component, filter_field,
    )
    append_assignment_description(
        ref_of(impact), source_scene, source_path, filter_node, filter_component, filter_field, proposed, replaced,
    )
    var candidate = build_candidate_catalog(
        catalog, ptr_of(project.schema), source_scene, source_path,
        filter_node, filter_component, filter_field, proposed,
    ) else as failure:
        impact.release()
        return Result[ImpactResult, errors.RuntimeError].failure(error = failure)
    defer: candidate.release()
    var roots = playable_scene_ids(ref_of(project), catalog)
    defer: release_string_list(ref_of(roots))
    var rindex: ptr_uint = 0
    while rindex < roots.len():
        let rp = roots.get(rindex) else:
            break
        let root_id = unsafe: read(rp).as_str()
        let old_opt = composition.resolve_scene_catalog(
            catalog, root_id, ptr_of(project.schema),
        )
        var old_resolved: composition.ResolvedScene
        var old_ok = false
        match old_opt:
            Result.success as payload:
                old_resolved = payload.value
                old_ok = true
            Result.failure as failure:
                var err_code = string.String.from_str(failure.error.code.as_str())
                var err_message = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                append_impact_failure(ref_of(impact), root_id, "before", err_code.as_str(), err_message.as_str())
                err_code.release()
                err_message.release()
        if not old_ok:
            rindex += 1
            continue
        var old_released = false
        defer:
            if not old_released:
                old_resolved.release()
        let new_opt = composition.resolve_scene_catalog(
            ptr_of(candidate), root_id, ptr_of(project.schema),
        )
        var new_resolved: composition.ResolvedScene
        var new_ok = false
        match new_opt:
            Result.success as payload:
                new_resolved = payload.value
                new_ok = true
            Result.failure as failure:
                var err_code = string.String.from_str(failure.error.code.as_str())
                var err_message = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                append_impact_failure(ref_of(impact), root_id, "after", err_code.as_str(), err_message.as_str())
                err_code.release()
                err_message.release()
        if new_ok:
            var new_released = false
            defer:
                if not new_released:
                    new_resolved.release()
            var pindex: ptr_uint = 0
            while pindex < new_resolved.provenance.len():
                let npp = new_resolved.provenance.get(pindex) else:
                    break
                let new_record = unsafe: read(npp)
                let new_layer_index = find_layer_exact(
                    new_record, source_scene, source_path,
                    filter_node, filter_component, filter_field,
                )
                if new_layer_index >= 0:
                    let nlp = new_record.layers.get(ptr_uint<-new_layer_index) else:
                        pindex += 1
                        continue
                    let new_layer = unsafe: read(nlp)
                    let old_rec_opt = find_provenance_matching(
                        old_resolved, new_record.path, new_record.node.as_str(),
                        new_record.component.as_str(), new_record.field.as_str(),
                    )
                    let old_rec_ptr = old_rec_opt else:
                        pindex += 1
                        continue
                    let old_record = unsafe: read(old_rec_ptr)
                    let old_layer_index = find_layer_exact(
                        old_record, source_scene, source_path,
                        filter_node, filter_component, filter_field,
                    )
                    var source_before = old_record.effective_value.clone()
                    var old_layer_value = old_record.effective_value.clone()
                    var old_layer_present = old_layer_index >= 0
                    if old_layer_present:
                        let olp = old_record.layers.get(ptr_uint<-old_layer_index) else:
                            source_before.release()
                            old_layer_value.release()
                            pindex += 1
                            continue
                        source_before.release()
                        old_layer_value.release()
                        source_before = unsafe: read(olp).value.clone()
                        old_layer_value = source_before.clone()
                    var source_changed = not old_layer_present or not old_layer_value.equals(new_layer.value)
                    let winner_index = last_non_masked_layer_index(new_record)
                    var winner_ptr: ptr[composition.ProvenanceLayer]? = null
                    if winner_index >= 0:
                        winner_ptr = new_record.layers.get(ptr_uint<-winner_index)
                    if new_layer.masked:
                        if source_changed:
                            append_impact_entry(
                                ref_of(impact.masked), root_id, new_record,
                                old_record.effective_value, new_record.effective_value,
                                source_before, new_layer.value, winner_ptr, true,
                            )
                        else:
                            append_unchanged_assignment_entry(
                                ref_of(impact.unchanged), root_id, new_record,
                                old_record.effective_value, new_record.effective_value,
                                source_before, new_layer.value, true,
                                "assignment_unchanged", false,
                            )
                            impact.unchanged_count += 1
                    else:
                        if not old_record.effective_value.equals(new_record.effective_value):
                            append_impact_entry(
                                ref_of(impact.changed), root_id, new_record,
                                old_record.effective_value, new_record.effective_value,
                                source_before, new_layer.value, null, false,
                            )
                        else:
                            var reason = "assignment_unchanged"
                            if not old_layer_present:
                                reason = "explicit_assignment_added"
                            else:
                                if source_changed:
                                    reason = "assignment_replaced_effective_unchanged"
                            append_unchanged_assignment_entry(
                                ref_of(impact.unchanged), root_id, new_record,
                                old_record.effective_value, new_record.effective_value,
                                source_before, new_layer.value, false,
                                reason, not old_layer_present,
                            )
                            impact.unchanged_count += 1
                    source_before.release()
                    old_layer_value.release()
                pindex += 1
            new_released = true
            new_resolved.release()
        old_released = true
        old_resolved.release()
        rindex += 1
    impact_ready = true
    return Result[ImpactResult, errors.RuntimeError].success(value = impact)


function compute_draft_impact(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
    source_scene: str,
    source_path: vec.Vec[string.String],
    filter_node: str,
    filter_component: str,
    filter_field: str,
) -> Result[ImpactResult, errors.RuntimeError]:
    var impact = impact_result_create()
    var impact_ready = false
    defer:
        if not impact_ready:
            impact.release()
    var base_catalog = scene_edits.build_draft_side_catalog(ref_of(project), draft, true) else as failure:
        impact.release()
        return Result[ImpactResult, errors.RuntimeError].failure(error = failure)
    defer: base_catalog.release()
    var current_catalog = scene_edits.build_draft_side_catalog(ref_of(project), draft, false) else as failure:
        impact.release()
        return Result[ImpactResult, errors.RuntimeError].failure(error = failure)
    defer: current_catalog.release()
    var roots = playable_scene_ids(ref_of(project), ptr_of(current_catalog))
    defer: release_string_list(ref_of(roots))
    var rindex: ptr_uint = 0
    while rindex < roots.len():
        let rp = roots.get(rindex) else:
            break
        let root_id = unsafe: read(rp).as_str()
        let old_opt = composition.resolve_scene_catalog(ptr_of(base_catalog), root_id, ptr_of(project.schema))
        var old_resolved: composition.ResolvedScene
        var old_ok = false
        match old_opt:
            Result.success as payload:
                old_resolved = payload.value
                old_ok = true
            Result.failure as failure:
                var err_code = string.String.from_str(failure.error.code.as_str())
                var err_message = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                append_impact_failure(ref_of(impact), root_id, "before", err_code.as_str(), err_message.as_str())
                err_code.release()
                err_message.release()
        if not old_ok:
            rindex += 1
            continue
        var old_released = false
        defer:
            if not old_released:
                old_resolved.release()
        let new_opt = composition.resolve_scene_catalog(ptr_of(current_catalog), root_id, ptr_of(project.schema))
        var new_resolved: composition.ResolvedScene
        var new_ok = false
        match new_opt:
            Result.success as payload:
                new_resolved = payload.value
                new_ok = true
            Result.failure as failure:
                var err_code = string.String.from_str(failure.error.code.as_str())
                var err_message = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                append_impact_failure(ref_of(impact), root_id, "after", err_code.as_str(), err_message.as_str())
                err_code.release()
                err_message.release()
        if new_ok:
            var new_released = false
            defer:
                if not new_released:
                    new_resolved.release()
            var pindex: ptr_uint = 0
            while pindex < new_resolved.provenance.len():
                let npp = new_resolved.provenance.get(pindex) else:
                    break
                let new_record = unsafe: read(npp)
                if (filter_node.len == 0 or new_record.node.as_str().equal(filter_node)) and
                    (filter_component.len == 0 or new_record.component.as_str().equal(filter_component)) and
                    (filter_field.len == 0 or new_record.field.as_str().equal(filter_field)):
                    let old_rec_opt = find_provenance_matching(
                        old_resolved, new_record.path, new_record.node.as_str(),
                        new_record.component.as_str(), new_record.field.as_str(),
                    )
                    let old_rec_ptr = old_rec_opt else:
                        pindex += 1
                        continue
                    let old_record = unsafe: read(old_rec_ptr)
                    var li: ptr_uint = 0
                    while li < new_record.layers.len():
                        let nlp = new_record.layers.get(li) else:
                            break
                        let new_layer = unsafe: read(nlp)
                        if new_layer.owner_document.as_str().equal(source_scene) and
                            scene_edits.path_equals(new_layer.path, source_path) and
                            (filter_node.len == 0 or new_layer.node.as_str().equal(filter_node)) and
                            (filter_component.len == 0 or new_layer.component.as_str().equal(filter_component)) and
                            (filter_field.len == 0 or new_layer.field.as_str().equal(filter_field)):
                            let old_layer_index = find_layer_exact(
                                old_record, source_scene, source_path,
                                new_layer.node.as_str(), new_layer.component.as_str(), new_layer.field.as_str(),
                            )
                            var source_before = old_record.effective_value.clone()
                            var old_layer_value = old_record.effective_value.clone()
                            var old_layer_present = old_layer_index >= 0
                            if old_layer_present:
                                let olp = old_record.layers.get(ptr_uint<-old_layer_index) else:
                                    source_before.release()
                                    old_layer_value.release()
                                    li += 1
                                    continue
                                source_before.release()
                                old_layer_value.release()
                                source_before = unsafe: read(olp).value.clone()
                                old_layer_value = source_before.clone()
                            var source_changed = not old_layer_present or not old_layer_value.equals(new_layer.value)
                            if source_changed:
                                let winner_index = last_non_masked_layer_index(new_record)
                                var winner_ptr: ptr[composition.ProvenanceLayer]? = null
                                if winner_index >= 0:
                                    winner_ptr = new_record.layers.get(ptr_uint<-winner_index)
                                if new_layer.masked:
                                    append_impact_entry(
                                        ref_of(impact.masked), root_id, new_record,
                                        old_record.effective_value, new_record.effective_value,
                                        source_before, new_layer.value, winner_ptr, true,
                                    )
                                else:
                                    if not old_record.effective_value.equals(new_record.effective_value):
                                        append_impact_entry(
                                            ref_of(impact.changed), root_id, new_record,
                                            old_record.effective_value, new_record.effective_value,
                                            source_before, new_layer.value, null, false,
                                        )
                                    else:
                                        append_unchanged_assignment_entry(
                                            ref_of(impact.unchanged), root_id, new_record,
                                            old_record.effective_value, new_record.effective_value,
                                            source_before, new_layer.value, false,
                                            "assignment_replaced_effective_unchanged", false,
                                        )
                                        impact.unchanged_count += 1
                            source_before.release()
                            old_layer_value.release()
                        li += 1
                pindex += 1
            new_released = true
            new_resolved.release()
        old_released = true
        old_resolved.release()
        rindex += 1
    impact_ready = true
    return Result[ImpactResult, errors.RuntimeError].success(value = impact)


public function handle_scene_override_revert(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.override.revert requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.override.revert requires expected_revision and expected_draft_version")
    let args = ptr_of(meta.args)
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
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    var target = array[str, 4](scene_id.as_str(), node_id.as_str(), component_id.as_str(), field_id.as_str())
    let precheck = draft_precheck(ref_of(meta), ref_of(st), ref_of(drafts), target.as_span()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    match precheck:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    let fp_check = check_fingerprints(ref_of(meta), ref_of(st), draft, ref_of(project), target.as_span())
    match fp_check:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let doc_index_opt = target_mod.find_draft_document_index(draft, scene_id.as_str())
    let doc_index = doc_index_opt else:
        var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "scene is not present in the draft", target.as_span())
        if path.len() > 0:
            diag.set("path", scene_edits.path_to_json(path))
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    let ddoc_ptr = draft.documents.get(doc_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft document missing")
    if not unsafe: read(ddoc_ptr).current_doc.format.as_str().equal(composition.SCENE_FORMAT_V2):
        var diag = protocol.diag_with_target("BOBA_OVERRIDE_NOT_FOUND", "v1 scene has no override layer", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    var catalog = target_mod.build_draft_catalog(ref_of(project), draft) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var resolved = composition.resolve_scene_catalog(ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resolved.release()
    let prov_opt = find_provenance_matching(resolved, path, node_id.as_str(), component_id.as_str(), field_id.as_str())
    let prov_ptr = prov_opt else:
        var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "target field not found for revert", target.as_span())
        if path.len() > 0:
            diag.set("path", scene_edits.path_to_json(path))
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    let record = unsafe: read(prov_ptr)
    var before_value = record.effective_value.clone()
    var before_json = composition.field_value_to_json(before_value)
    before_value.release()
    let doc_copy = unsafe: read(ddoc_ptr).current_doc
    let ov_index_opt = scene_edits.find_override_index_in_document(
        ref_of(doc_copy), path, node_id.as_str(), component_id.as_str(), field_id.as_str(),
    )
    let ov_index = ov_index_opt else:
        before_json.release()
        let winner_idx = last_non_masked_layer_index(record)
        if winner_idx >= 0:
            let wlp = record.layers.get(ptr_uint<-winner_idx) else:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "provenance layer missing")
            let winner = unsafe: read(wlp)
            if not winner.owner_document.as_str().equal(scene_id.as_str()):
                var message = string.String.create()
                message.append("assignment is owned by '")
                message.append(winner.owner_document.as_str())
                message.append("'; edit that scene document or add an override in '")
                message.append(scene_id.as_str())
                message.append("'")
                var diag = protocol.diag_with_target("BOBA_NOT_OWNER", message.as_str(), target.as_span())
                message.release()
                if path.len() > 0:
                    diag.set("path", scene_edits.path_to_json(path))
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
                    meta, st.revision.as_str(), draft.version, true, diag,
                ))
        var diag = protocol.diag_with_target("BOBA_OVERRIDE_NOT_FOUND", "no explicit override in this document layer", target.as_span())
        if path.len() > 0:
            diag.set("path", scene_edits.path_to_json(path))
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    let removed_opt = unsafe: read(ddoc_ptr).current_doc.overrides.remove(ov_index)
    var removed_json = json.make_null()
    match removed_opt:
        Option.some as removed_payload:
            var removed = removed_payload.value
            removed_json.release()
            removed_json = removed.value_json.clone()
            removed.release()
        Option.none:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "override disappeared")
    unsafe:
        read(ddoc_ptr).edit_kind.release()
        read(ddoc_ptr).edit_kind = string.String.from_str("scene.override.revert")
        read(ddoc_ptr).edit_address.release()
        read(ddoc_ptr).edit_address = scene_edits.make_edit_address(
            path, node_id.as_str(), component_id.as_str(), record.type_id.as_str(), field_id.as_str(),
        )
        read(ddoc_ptr).edit_before.release()
        read(ddoc_ptr).edit_before = removed_json.clone()
        read(ddoc_ptr).edit_after.release()
        read(ddoc_ptr).edit_after = json.make_null()
    let updated_draft = unsafe: read(draft_ptr)
    var after_catalog_res = target_mod.build_draft_catalog(ref_of(project), updated_draft)
    var after_catalog: composition.SceneCatalog
    match after_catalog_res:
        Result.success as payload:
            after_catalog = payload.value
        Result.failure as failure:
            before_json.release()
            removed_json.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
    defer: after_catalog.release()
    var after_resolved = composition.resolve_scene_catalog(
        ptr_of(after_catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        before_json.release()
        removed_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: after_resolved.release()
    let after_prov_opt = find_provenance_matching(after_resolved, path, node_id.as_str(), component_id.as_str(), field_id.as_str())
    let after_prov_ptr = after_prov_opt else:
        before_json.release()
        removed_json.release()
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resolved provenance missing after revert")
    var after_value = unsafe: read(after_prov_ptr).effective_value.clone()
    var after_json = composition.field_value_to_json(after_value)
    after_value.release()
    unsafe: read(draft_ptr).version += 1
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            before_json.release()
            removed_json.release()
            after_json.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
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
    let new_version = unsafe: read(draft_ptr).version
    result.set_int("draft_version", new_version)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
    ))


public function handle_scene_impact(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    var scene_id = try doc_util.req_string(args, "scene", "scene.impact args")
    defer: scene_id.release()
    var path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(path))
    var filter_node = string.String.create()
    defer: filter_node.release()
    var filter_component = string.String.create()
    defer: filter_component.release()
    var filter_field = string.String.create()
    defer: filter_field.release()
    let node_field = unsafe: read(args).get("node")
    if node_field != null:
        match unsafe: read(node_field).as_string():
            Option.some as parsed:
                filter_node.assign(parsed.value)
            Option.none:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_TYPE", "scene.impact node must be a string")
    let comp_field = unsafe: read(args).get("component")
    if comp_field != null:
        match unsafe: read(comp_field).as_string():
            Option.some as parsed:
                filter_component.assign(parsed.value)
            Option.none:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_TYPE", "scene.impact component must be a string")
    let field_field = unsafe: read(args).get("field")
    if field_field != null:
        match unsafe: read(field_field).as_string():
            Option.some as parsed:
                filter_field.assign(parsed.value)
            Option.none:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_TYPE", "scene.impact field must be a string")
    let value_field = unsafe: read(args).get("value")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var revision = string.String.from_str(st.revision.as_str())
    defer: revision.release()
    var is_draft = false
    var draft_version: long = 0
    var has_draft_obj = false
    var drafts_store = state_mod.DraftStore.create()
    defer: drafts_store.release()
    var draft_ptr_opt: ptr[state_mod.Draft]? = null
    if meta.has_transaction:
        var loaded_drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        drafts_store.release()
        drafts_store = loaded_drafts
        let di = drafts_store.find_draft(meta.transaction.as_str()) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        let dp = drafts_store.drafts.get(di) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
        let loaded_draft = unsafe: read(dp)
        has_draft_obj = true
        is_draft = true
        draft_version = loaded_draft.version
        revision.release()
        revision = string.String.from_str(loaded_draft.base_revision.as_str())
        draft_ptr_opt = dp
    var impact = impact_result_create()
    defer: impact.release()
    var dependents_json = json.make_array()
    if has_draft_obj and value_field == null:
        let dptr = draft_ptr_opt else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
        let draft_copy = unsafe: read(dptr)
        var computed_draft = compute_draft_impact(
            ref_of(project), draft_copy, scene_id.as_str(), path,
            filter_node.as_str(), filter_component.as_str(), filter_field.as_str(),
        ) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        impact.release()
        impact = computed_draft
        var cur_cat_res = scene_edits.build_draft_side_catalog(ref_of(project), draft_copy, false)
        var cur_cat: composition.SceneCatalog
        match cur_cat_res:
            Result.success as payload:
                cur_cat = payload.value
            Result.failure as failure:
                return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        defer: cur_cat.release()
        var dep_list = catalog_dependents(ptr_of(cur_cat), scene_id.as_str())
        dependents_json.release()
        dependents_json = string_list_to_json(dep_list)
        release_string_list(ref_of(dep_list))
    else:
        var catalog = load_read_catalog(ref_of(project), ref_of(meta)) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        defer: catalog.release()
        var dep_list = catalog_dependents(ptr_of(catalog), scene_id.as_str())
        dependents_json.release()
        dependents_json = string_list_to_json(dep_list)
        release_string_list(ref_of(dep_list))
        if value_field != null:
            if filter_node.len == 0 or filter_component.len == 0 or filter_field.len == 0:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.impact with value requires node, component and field")
            var source_resolved = composition.resolve_scene_catalog(
                ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
            ) else as failure:
                return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
            defer: source_resolved.release()
            let src_prov_opt = find_provenance_matching(
                source_resolved, path, filter_node.as_str(), filter_component.as_str(), filter_field.as_str(),
            )
            let src_prov_ptr = src_prov_opt else:
                var target = array[str, 4](scene_id.as_str(), filter_node.as_str(), filter_component.as_str(), filter_field.as_str())
                var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "target field not found in source scene", target.as_span())
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
                    meta, revision.as_str(), draft_version, is_draft, diag,
                ))
            let source_record = unsafe: read(src_prov_ptr)
            var proposed = value_mod.field_bool(false)
            match project.schema.decode_field_value(
                source_record.type_id.as_str(), filter_field.as_str(), value_field, true,
            ):
                Result.success as payload:
                    proposed.release()
                    proposed = payload.value
                Result.failure as issue_payload:
                    var issue = issue_payload.error
                    var target = array[str, 4](scene_id.as_str(), filter_node.as_str(), filter_component.as_str(), filter_field.as_str())
                    var diag = protocol.diag_validation(issue, target.as_span())
                    if path.len() > 0:
                        diag.set("path", scene_edits.path_to_json(path))
                    proposed.release()
                    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
                        meta, revision.as_str(), draft_version, is_draft, diag,
                    ))
            var computed_res = compute_value_impact(
                ref_of(project), ptr_of(catalog), scene_id.as_str(), path,
                filter_node.as_str(), filter_component.as_str(), filter_field.as_str(), proposed,
            )
            proposed.release()
            match computed_res:
                Result.success as payload:
                    impact.release()
                    impact = payload.value
                Result.failure as failure:
                    return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        else:
            # No proposed value: list dependents only.
            pass
    if impact.failures.array_len() > 0:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = impact_incomplete_outcome(
            ref_of(meta), revision.as_str(), is_draft, draft_version, impact,
        ))
    var result_obj = json.make_object()
    result_obj.set_string("scene", scene_id.as_str())
    result_obj.set("path", scene_edits.path_to_json(path))
    result_obj.set_string("node", filter_node.as_str())
    result_obj.set_string("component", filter_component.as_str())
    result_obj.set_string("field", filter_field.as_str())
    result_obj.set("dependents", dependents_json)
    result_obj.set("changed", impact.changed.clone())
    result_obj.set("masked", impact.masked.clone())
    result_obj.set("unchanged", impact.unchanged.clone())
    result_obj.set("assignment", impact.assignment.clone())
    result_obj.set_bool("analysis_complete", true)
    result_obj.set_int("changed_count", long<-impact.changed.array_len())
    result_obj.set_int("masked_count", long<-impact.masked.array_len())
    result_obj.set_int("unchanged_count", impact.unchanged_count)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), revision.as_str(), is_draft, draft_version, result_obj,
    ))


function lookup_document_path(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
    scene_id: str,
) -> string.String:
    if meta.has_transaction:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            failure.release()
            return string.String.create()
        defer: drafts.release()
        let di = drafts.find_draft(meta.transaction.as_str())
        match di:
            Option.some as idx:
                let dpp = drafts.drafts.get(idx.value) else:
                    return string.String.create()
                let draft = unsafe: read(dpp)
                let doc_idx_opt = target_mod.find_draft_document_index(draft, scene_id)
                match doc_idx_opt:
                    Option.some as didx:
                        let ddpp = draft.documents.get(didx.value) else:
                            return string.String.create()
                        return string.String.from_str(unsafe: read(ddpp).path.as_str())
                    Option.none:
                        pass
            Option.none:
                pass
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        failure.release()
        return string.String.create()
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    let idx = project_mod.find_loaded_scene(scenes, scene_id)
    match idx:
        Option.some as i:
            let lpp = scenes.get(i.value) else:
                return string.String.create()
            return string.String.from_str(unsafe: read(lpp).rel_path.as_str())
        Option.none:
            pass
    return string.String.create()


function find_layer_with_owner(
    record: composition.FieldProvenance,
    owner_document: str,
) -> long:
    var found: long = -1
    var index: ptr_uint = 0
    while index < record.layers.len():
        let lp = record.layers.get(index) else:
            break
        let layer = unsafe: read(lp)
        if layer.owner_document.as_str().equal(owner_document):
            found = long<-index
        index += 1
    return found


public function handle_scene_override_apply_preview(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    var scene_id = try doc_util.req_string(args, "scene", "scene.override.apply_preview args")
    defer: scene_id.release()
    var node_id = try doc_util.req_string(args, "node", "scene.override.apply_preview args")
    defer: node_id.release()
    var component_id = try doc_util.req_string(args, "component", "scene.override.apply_preview args")
    defer: component_id.release()
    var field_id = try doc_util.req_string(args, "field", "scene.override.apply_preview args")
    defer: field_id.release()
    var path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(path))
    let value_field = unsafe: read(args).get("value") else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.override.apply_preview requires value")
    var target_document = string.String.from_str(scene_id.as_str())
    defer: target_document.release()
    let target_doc_field = unsafe: read(args).get("target_document")
    if target_doc_field != null:
        match unsafe: read(target_doc_field).as_string():
            Option.some as parsed:
                target_document.clear()
                target_document.append(parsed.value)
            Option.none:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_TYPE", "target_document must be a string")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var revision = string.String.from_str(st.revision.as_str())
    defer: revision.release()
    var is_draft = false
    var draft_version: long = 0
    if meta.has_transaction:
        var d = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        defer: d.release()
        let di = d.find_draft(meta.transaction.as_str()) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        let dp = d.drafts.get(di) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
        let draft = unsafe: read(dp)
        is_draft = true
        draft_version = draft.version
        revision.release()
        revision = string.String.from_str(draft.base_revision.as_str())
    var catalog = load_read_catalog(ref_of(project), ref_of(meta)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var resolved = composition.resolve_scene_catalog(
        ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resolved.release()
    let prov_opt = find_provenance_matching(resolved, path, node_id.as_str(), component_id.as_str(), field_id.as_str())
    let prov_ptr = prov_opt else:
        var target = array[str, 4](scene_id.as_str(), node_id.as_str(), component_id.as_str(), field_id.as_str())
        var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "target field not found", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
            meta, revision.as_str(), draft_version, is_draft, diag,
        ))
    let record = unsafe: read(prov_ptr)
    var proposed = value_mod.field_bool(false)
    match project.schema.decode_field_value(
        record.type_id.as_str(), field_id.as_str(), value_field, true,
    ):
        Result.success as payload:
            proposed.release()
            proposed = payload.value
        Result.failure as issue_payload:
            var issue = issue_payload.error
            var target = array[str, 4](scene_id.as_str(), node_id.as_str(), component_id.as_str(), field_id.as_str())
            var diag = protocol.diag_validation(issue, target.as_span())
            proposed.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
                meta, revision.as_str(), draft_version, is_draft, diag,
            ))
    defer: proposed.release()
    var dest_path = vec.Vec[string.String].create()
    defer: composition.release_path_vec(ref_of(dest_path))
    var dest_node = string.String.from_str(node_id.as_str())
    defer: dest_node.release()
    var dest_component = string.String.from_str(component_id.as_str())
    defer: dest_component.release()
    var dest_field = string.String.from_str(field_id.as_str())
    defer: dest_field.release()
    var override_to_remove = json.make_null()
    defer: override_to_remove.release()
    var destination_assignment = json.make_null()
    defer: destination_assignment.release()
    var source_override_to_remove = json.make_null()
    defer: source_override_to_remove.release()
    let cross_document = not target_document.as_str().equal(scene_id.as_str())
    if cross_document:
        let layer_idx = find_layer_with_owner(record, target_document.as_str())
        if layer_idx < 0:
            var message = string.String.create()
            message.append("target_document '")
            message.append(target_document.as_str())
            message.append("' does not participate in this field's provenance chain")
            var diag = protocol.diag_basic("BOBA_MISSING_TARGET", message.as_str())
            message.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
                meta, revision.as_str(), draft_version, is_draft, diag,
            ))
        let lp = record.layers.get(ptr_uint<-layer_idx) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "provenance layer missing")
        let selected_layer = unsafe: read(lp)
        var pi: ptr_uint = 0
        while pi < selected_layer.path.len():
            let sp = selected_layer.path.get(pi) else:
                break
            dest_path.push(string.String.from_str(unsafe: read(sp).as_str()))
            pi += 1
        dest_node.release()
        dest_node = string.String.from_str(selected_layer.node.as_str())
        dest_component.release()
        dest_component = string.String.from_str(selected_layer.component.as_str())
        dest_field.release()
        dest_field = string.String.from_str(selected_layer.field.as_str())
        if selected_layer.kind.as_str().equal("override") and selected_layer.explicit:
            var obj = json.make_object()
            obj.set_string("owner", selected_layer.owner_document.as_str())
            obj.set("path", scene_edits.path_to_json(selected_layer.path))
            obj.set_string("node", selected_layer.node.as_str())
            obj.set_string("component", selected_layer.component.as_str())
            obj.set_string("field", selected_layer.field.as_str())
            obj.set("value", composition.field_value_to_json(selected_layer.value))
            override_to_remove.release()
            override_to_remove = obj
        destination_assignment.release()
        destination_assignment = override_to_remove.clone()
    else:
        var pi: ptr_uint = 0
        while pi < path.len():
            let pp = path.get(pi) else:
                break
            dest_path.push(string.String.from_str(unsafe: read(pp).as_str()))
            pi += 1
        var li: ptr_uint = 0
        while li < record.layers.len():
            let lp = record.layers.get(li) else:
                break
            let layer = unsafe: read(lp)
            if layer.kind.as_str().equal("override") and layer.explicit and
                layer.owner_document.as_str().equal(scene_id.as_str()) and
                scene_edits.path_equals(layer.path, path) and
                layer.node.as_str().equal(node_id.as_str()) and
                layer.component.as_str().equal(component_id.as_str()) and
                layer.field.as_str().equal(field_id.as_str()):
                var obj = json.make_object()
                obj.set_string("owner", layer.owner_document.as_str())
                obj.set("path", scene_edits.path_to_json(layer.path))
                obj.set_string("node", layer.node.as_str())
                obj.set_string("component", layer.component.as_str())
                obj.set_string("field", layer.field.as_str())
                obj.set("value", composition.field_value_to_json(layer.value))
                override_to_remove.release()
                override_to_remove = obj
            li += 1
    var src_li: ptr_uint = 0
    while src_li < record.layers.len():
        let slp = record.layers.get(src_li) else:
            break
        let sl = unsafe: read(slp)
        if sl.kind.as_str().equal("override") and sl.explicit and
            sl.owner_document.as_str().equal(scene_id.as_str()) and
            scene_edits.path_equals(sl.path, path) and
            sl.node.as_str().equal(node_id.as_str()) and
            sl.component.as_str().equal(component_id.as_str()) and
            sl.field.as_str().equal(field_id.as_str()):
            var sobj = json.make_object()
            sobj.set_string("owner", sl.owner_document.as_str())
            sobj.set("path", scene_edits.path_to_json(sl.path))
            sobj.set_string("node", sl.node.as_str())
            sobj.set_string("component", sl.component.as_str())
            sobj.set_string("field", sl.field.as_str())
            sobj.set("value", composition.field_value_to_json(sl.value))
            source_override_to_remove.release()
            source_override_to_remove = sobj
        src_li += 1
    var computed_preview = compute_value_impact(
        ref_of(project), ptr_of(catalog), target_document.as_str(), dest_path,
        dest_node.as_str(), dest_component.as_str(), dest_field.as_str(), proposed,
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    var impact = computed_preview
    defer: impact.release()
    if impact.failures.array_len() > 0:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = impact_incomplete_outcome(
            ref_of(meta), revision.as_str(), is_draft, draft_version, impact,
        ))
    var doc_path = lookup_document_path(ref_of(project), ref_of(meta), target_document.as_str())
    defer: doc_path.release()
    var result = json.make_object()
    result.set_bool("preview_only", true)
    result.set_bool("applied", false)
    result.set_bool("cross_document", cross_document)
    if cross_document:
        result.set_string("requires", "M4.3 for cross-document apply")
    else:
        result.set_string("requires", "property.set")
    var destination = json.make_object()
    destination.set_string("scene", target_document.as_str())
    destination.set_string("document_path", doc_path.as_str())
    destination.set("path", scene_edits.path_to_json(dest_path))
    destination.set_string("node", dest_node.as_str())
    destination.set_string("component", dest_component.as_str())
    destination.set_string("field", dest_field.as_str())
    destination.set_bool("editable", true)
    result.set("destination", destination)
    result.set("proposed_value", composition.field_value_to_json(proposed))
    result.set("affected_fields", impact.changed.clone())
    result.set("masked_instances", impact.masked.clone())
    result.set("unchanged_assignments", impact.unchanged.clone())
    result.set("assignment", impact.assignment.clone())
    result.set_bool("analysis_complete", true)
    var dependent_instances = json.make_array()
    var cindex: ptr_uint = 0
    while cindex < impact.changed.array_len():
        let cp = impact.changed.array_get(cindex) else:
            break
        dependent_instances.push(unsafe: read(cp).clone())
        cindex += 1
    cindex = 0
    while cindex < impact.masked.array_len():
        let cp = impact.masked.array_get(cindex) else:
            break
        dependent_instances.push(unsafe: read(cp).clone())
        cindex += 1
    result.set("dependent_instances", dependent_instances)
    result.set("override_to_remove", override_to_remove.clone())
    result.set("destination_assignment", destination_assignment.clone())
    result.set("source_override_to_remove", source_override_to_remove.clone())
    var compound_preview = json.make_object()
    compound_preview.set("destination_assignment", destination_assignment.clone())
    compound_preview.set("source_override_to_remove", source_override_to_remove.clone())
    compound_preview.set("affected_fields", impact.changed.clone())
    compound_preview.set("masked_instances", impact.masked.clone())
    compound_preview.set_bool("predicted_complete", true)
    result.set("compound_preview", compound_preview)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), revision.as_str(), is_draft, draft_version, result,
    ))



function make_child_path(base_path: vec.Vec[string.String], segment: str) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    var index: ptr_uint = 0
    while index < base_path.len():
        let pp = base_path.get(index) else:
            break
        result.push(string.String.from_str(unsafe: read(pp).as_str()))
        index += 1
    result.push(string.String.from_str(segment))
    return result


function path_starts_with(left: vec.Vec[string.String], prefix: vec.Vec[string.String]) -> bool:
    if left.len() < prefix.len():
        return false
    var index: ptr_uint = 0
    while index < prefix.len():
        let lp = left.get(index) else:
            return false
        let pp = prefix.get(index) else:
            return false
        if not unsafe: read(lp).as_str().equal(unsafe: read(pp).as_str()):
            return false
        index += 1
    return true


function path_contains_sequence(path: vec.Vec[string.String], needle: vec.Vec[string.String]) -> bool:
    if needle.len() == 0:
        return false
    if path.len() < needle.len():
        return false
    var start: ptr_uint = 0
    while start + needle.len() <= path.len():
        var matched = true
        var offset: ptr_uint = 0
        while offset < needle.len():
            let lp = path.get(start + offset) else:
                matched = false
                break
            let np = needle.get(offset) else:
                matched = false
                break
            if not unsafe: read(lp).as_str().equal(unsafe: read(np).as_str()):
                matched = false
                break
            offset += 1
        if matched:
            return true
        start += 1
    return false


function find_meta_by_flat_id_local(resolved: composition.ResolvedScene, flat_id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(index) else:
            break
        if unsafe: read(mp).flat_id.as_str().equal(flat_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function collect_subtree_meta_indices(
    resolved: composition.ResolvedScene,
    prefix_path: vec.Vec[string.String],
) -> vec.Vec[ptr_uint]:
    var result = vec.Vec[ptr_uint].create()
    var index: ptr_uint = 0
    while index < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(index) else:
            break
        if path_starts_with(unsafe: read(mp).path, prefix_path):
            result.push(index)
        index += 1
    return result


function build_inline_nodes_for_scope(
    resolved: composition.ResolvedScene,
    scope_path: vec.Vec[string.String],
) -> Result[vec.Vec[composition.AuthoredNode], errors.RuntimeError]:
    var nodes = vec.Vec[composition.AuthoredNode].create()
    var completed = false
    defer:
        if not completed:
            var ri: ptr_uint = 0
            while ri < nodes.len():
                let rp = nodes.get(ri) else:
                    break
                unsafe: read(rp).release()
                ri += 1
            nodes.release()
    var index: ptr_uint = 0
    while index < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(index) else:
            break
        let meta = unsafe: read(mp)
        if scene_edits.path_equals(meta.path, scope_path):
            let node_idx = resolved.scene.find_node_index(meta.flat_id.as_str()) else:
                return doc_util.fail[vec.Vec[composition.AuthoredNode]]("BOBA_INTERNAL", "resolved node missing for snapshot")
            let np = resolved.scene.nodes.get(node_idx) else:
                return doc_util.fail[vec.Vec[composition.AuthoredNode]]("BOBA_INTERNAL", "scene node missing for snapshot")
            let node = unsafe: read(np)
            var auth_node = composition.AuthoredNode(
                id = string.String.from_str(meta.local_id.as_str()),
                has_parent_key = true,
                has_parent = false,
                parent_id = string.String.create(),
                has_name = true,
                name = string.String.from_str(node.name.as_str()),
                has_enabled = true,
                local_enabled = node.local_enabled,
                components = vec.Vec[composition.AuthoredComponent].create(),
            )
            var node_completed = false
            defer:
                if not node_completed:
                    auth_node.release()
            if node.has_parent:
                let parent_meta_opt = find_meta_by_flat_id_local(resolved, node.parent_id.as_str())
                match parent_meta_opt:
                    Option.some as pmi:
                        let parent_mp = resolved.nodes_meta.get(pmi.value) else:
                            break
                        let pmeta = unsafe: read(parent_mp)
                        if scene_edits.path_equals(pmeta.path, scope_path):
                            auth_node.has_parent = true
                            auth_node.parent_id.release()
                            auth_node.parent_id = string.String.from_str(pmeta.local_id.as_str())
                    Option.none:
                        pass
            var cindex: ptr_uint = 0
            while cindex < node.components.len():
                let cp = node.components.get(cindex) else:
                    break
                let comp = unsafe: read(cp)
                var auth_comp = composition.AuthoredComponent(
                    id = string.String.from_str(comp.id.as_str()),
                    type_id = string.String.from_str(comp.type_id.as_str()),
                    fields = vec.Vec[composition.AuthoredField].create(),
                )
                var comp_completed = false
                defer:
                    if not comp_completed:
                        auth_comp.release()
                var findex: ptr_uint = 0
                while findex < comp.fields.len():
                    let fp = comp.fields.get(findex) else:
                        break
                    let field = unsafe: read(fp)
                    auth_comp.fields.push(composition.AuthoredField(
                        id = string.String.from_str(field.id.as_str()),
                        value = field.value.clone(),
                    ))
                    findex += 1
                auth_node.components.push(auth_comp)
                comp_completed = true
                cindex += 1
            nodes.push(auth_node)
            node_completed = true
        index += 1
    completed = true
    return Result[vec.Vec[composition.AuthoredNode], errors.RuntimeError].success(value = nodes)


function build_inline_instance_snapshot(
    resolved: composition.ResolvedScene,
    owner_path: vec.Vec[string.String],
    instance_id: str,
    depth: ptr_uint,
) -> Result[composition.AuthoredInstance, errors.RuntimeError]:
    if depth > composition.MAX_INLINE_DEPTH:
        return doc_util.fail[composition.AuthoredInstance]("BOBA_EXPANSION_LIMIT", "inline definition depth exceeds limit")
    var child_path = make_child_path(owner_path, instance_id)
    defer: composition.release_path_vec(ref_of(child_path))
    var snapshot = composition.AuthoredInstance(
        id = string.String.from_str(instance_id),
        has_parent_key = true,
        has_parent = false,
        parent_id = string.String.create(),
        uses_inline = true,
        scene_ref = string.String.create(),
        inline_nodes = vec.Vec[composition.AuthoredNode].create(),
        inline_instances = vec.Vec[composition.AuthoredInstance].create(),
        inline_overrides = vec.Vec[composition.AuthoredOverride].create(),
    )
    var completed = false
    defer:
        if not completed:
            snapshot.release()
    # Determine the parent local id from resolved root nodes in the containing scope.
    var meta_index: ptr_uint = 0
    while meta_index < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(meta_index) else:
            break
        let meta = unsafe: read(mp)
        if path_starts_with(meta.path, child_path):
            let node_idx = resolved.scene.find_node_index(meta.flat_id.as_str()) else:
                meta_index += 1
                continue
            let np = resolved.scene.nodes.get(node_idx) else:
                meta_index += 1
                continue
            let node = unsafe: read(np)
            if node.has_parent:
                let parent_meta_opt = find_meta_by_flat_id_local(resolved, node.parent_id.as_str())
                match parent_meta_opt:
                    Option.some as pmi:
                        let pmp = resolved.nodes_meta.get(pmi.value) else:
                            meta_index += 1
                            continue
                        let pmeta = unsafe: read(pmp)
                        if scene_edits.path_equals(pmeta.path, owner_path):
                            if not snapshot.has_parent:
                                snapshot.has_parent = true
                                snapshot.parent_id.release()
                                snapshot.parent_id = string.String.from_str(pmeta.local_id.as_str())
                                meta_index = resolved.nodes_meta.len()
                                continue
                    Option.none:
                        pass
        meta_index += 1
    var built_nodes = build_inline_nodes_for_scope(resolved, child_path) else as failure:
        return Result[composition.AuthoredInstance, errors.RuntimeError].failure(error = failure)
    snapshot.inline_nodes.release()
    snapshot.inline_nodes = built_nodes
    var nested_ids = vec.Vec[string.String].create()
    defer: release_string_list(ref_of(nested_ids))
    meta_index = 0
    while meta_index < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(meta_index) else:
            break
        let meta = unsafe: read(mp)
        if path_starts_with(meta.path, child_path) and meta.path.len() > child_path.len():
            let segp = meta.path.get(child_path.len()) else:
                meta_index += 1
                continue
            let seg = unsafe: read(segp).as_str()
            if not string_vec_contains(nested_ids, seg):
                nested_ids.push(string.String.from_str(seg))
        meta_index += 1
    var nindex: ptr_uint = 0
    while nindex < nested_ids.len():
        let np = nested_ids.get(nindex) else:
            break
        let nested_id = unsafe: read(np).as_str()
        var child_snap = build_inline_instance_snapshot(
            resolved, child_path, nested_id, depth + 1z,
        ) else as failure:
            return Result[composition.AuthoredInstance, errors.RuntimeError].failure(error = failure)
        snapshot.inline_instances.push(child_snap)
        nindex += 1
    completed = true
    return Result[composition.AuthoredInstance, errors.RuntimeError].success(value = snapshot)


function find_direct_instance_index(document: composition.AuthoredScene, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < document.instances.len():
        let ip = document.instances.get(index) else:
            break
        if unsafe: read(ip).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function validate_structural_draft(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Option[errors.RuntimeError]:
    var catalog = target_mod.build_draft_catalog(ref_of(project), draft)
    var cat: composition.SceneCatalog
    match catalog:
        Result.success as payload:
            cat = payload.value
        Result.failure as failure:
            return Option[errors.RuntimeError].some(value = failure.error)
    defer: cat.release()
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        let ddoc = unsafe: read(dp)
        let resolved_opt = composition.resolve_scene_catalog(
            ptr_of(cat), ddoc.scene_id.as_str(), ptr_of(project.schema),
        )
        match resolved_opt:
            Result.success as payload:
                payload.value.release()
            Result.failure as failure:
                return Option[errors.RuntimeError].some(value = failure.error)
        index += 1
    return Option[errors.RuntimeError].none()


function structural_precheck_changes(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
    meta: ref[protocol.RequestMeta],
    revision: str,
) -> Option[protocol.ResponseOutcome]:
    var changes = scene_edits.compute_source_changes(ref_of(project), draft)
    defer: scene_edits.release_source_changes(ref_of(changes))
    if changes.len() > 0:
        var target = array[str, 1]("transaction")
        return Option[protocol.ResponseOutcome].some(value = block_outcome(
            meta, revision, draft.version, true,
            "BOBA_MULTI_CHANGE_UNSUPPORTED", "structural operation requires a draft with no other authored edits", target.as_span(),
        ))
    return Option[protocol.ResponseOutcome].none()


function path_matches_origin_subtree(
    resolved_path: vec.Vec[string.String],
    origin_path: vec.Vec[string.String],
    subtree_path: vec.Vec[string.String],
) -> bool:
    let required = origin_path.len() + subtree_path.len()
    if resolved_path.len() < required:
        return false
    var index: ptr_uint = 0
    while index < origin_path.len():
        let rp = resolved_path.get(index) else:
            return false
        let op = origin_path.get(index) else:
            return false
        if not unsafe: read(rp).as_str().equal(unsafe: read(op).as_str()):
            return false
        index += 1
    var sub_index: ptr_uint = 0
    while sub_index < subtree_path.len():
        let rp = resolved_path.get(index + sub_index) else:
            return false
        let sp = subtree_path.get(sub_index) else:
            return false
        if not unsafe: read(rp).as_str().equal(unsafe: read(sp).as_str()):
            return false
        sub_index += 1
    return true


function append_unique_string(items: ref[vec.Vec[string.String]], candidate: str) -> void:
    if not string_vec_contains(read(items), candidate):
        items.push(string.String.from_str(candidate))


function collect_dependent_unpack_conflicts(
    dep_resolved: composition.ResolvedScene,
    dep_doc_id: str,
    target_scene_id: str,
    unpack_path: vec.Vec[string.String],
    conflict_refs: ref[json.JsonValue],
    conflicting_docs: ref[vec.Vec[string.String]],
) -> void:
    var pindex: ptr_uint = 0
    while pindex < dep_resolved.provenance.len():
        let pp = dep_resolved.provenance.get(pindex) else:
            break
        let record = unsafe: read(pp)
        var li: ptr_uint = 0
        while li < record.layers.len():
            let lp = record.layers.get(li) else:
                break
            let layer = unsafe: read(lp)
            if layer.kind.as_str().equal("override") and layer.explicit and
                layer.owner_document.as_str().equal(dep_doc_id):
                var matched = false
                var oi: ptr_uint = 0
                while oi < dep_resolved.document_origins.len():
                    let op = dep_resolved.document_origins.get(oi) else:
                        break
                    let origin = unsafe: read(op)
                    if origin.document_id.as_str().equal(target_scene_id) and
                        path_matches_origin_subtree(record.path, origin.path, unpack_path):
                        matched = true
                        break
                    oi += 1
                if matched:
                    append_unique_string(ref_of(conflicting_docs), dep_doc_id)
                    var entry = json.make_object()
                    entry.set_string("document", dep_doc_id)
                    entry.set_string("owner", layer.owner_document.as_str())
                    entry.set_bool("inherited", false)
                    entry.set("authored_path", scene_edits.path_to_json(layer.path))
                    entry.set("resolved_path", scene_edits.path_to_json(record.path))
                    entry.set_string("node", layer.node.as_str())
                    entry.set_string("component", layer.component.as_str())
                    entry.set_string("field", layer.field.as_str())
                    entry.set("value", composition.field_value_to_json(layer.value))
                    conflict_refs.push(entry)
            li += 1
        pindex += 1


function make_unpacked_local_id(path: vec.Vec[string.String], local_id: str) -> string.String:
    var result = string.String.create()
    result.append("unpack_")
    var index: ptr_uint = 0
    while index < path.len():
        let pp = path.get(index) else:
            break
        let seg = unsafe: read(pp).as_str()
        fmt_mod.append_ptr_uint(ref_of(result), seg.len)
        result.push_byte(35)
        result.append(seg)
        result.push_byte(95)
        index += 1
    result.append(local_id)
    return result


function old_address_to_new_id(
    resolved: composition.ResolvedScene,
    subtree_indices: vec.Vec[ptr_uint],
    new_ids: vec.Vec[string.String],
    path: vec.Vec[string.String],
    node: str,
) -> Option[string.String]:
    var scan: ptr_uint = 0
    while scan < subtree_indices.len():
        let mi_ptr = subtree_indices.get(scan) else:
            break
        let mi = unsafe: read(mi_ptr)
        let mp = resolved.nodes_meta.get(mi) else:
            break
        let meta = unsafe: read(mp)
        if scene_edits.path_equals(meta.path, path) and meta.local_id.as_str().equal(node):
            let nip = new_ids.get(scan) else:
                break
            return Option[string.String].some(value = string.String.from_str(unsafe: read(nip).as_str()))
        scan += 1
    return Option[string.String].none()


function release_local_node_list(nodes: ref[vec.Vec[composition.AuthoredNode]]) -> void:
    var index: ptr_uint = 0
    while index < nodes.len():
        let np = nodes.get(index) else:
            break
        unsafe: read(np).release()
        index += 1
    nodes.release()


public function handle_scene_instance_make_unique(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.instance.make_unique requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.instance.make_unique requires expected_revision and expected_draft_version")
    let args = ptr_of(meta.args)
    var scene_id = try doc_util.req_string(args, "scene", "scene.instance.make_unique args")
    defer: scene_id.release()
    var path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(path))
    if path.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "scene.instance.make_unique requires a non-empty instance path")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    var target = array[str, 1](scene_id.as_str())
    let precheck = draft_precheck(ref_of(meta), ref_of(st), ref_of(drafts), target.as_span()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    match precheck:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    let fp_check = check_fingerprints(ref_of(meta), ref_of(st), draft, ref_of(project), target.as_span())
    match fp_check:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let doc_index_opt = target_mod.find_draft_document_index(draft, scene_id.as_str())
    let doc_index = doc_index_opt else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "scene is not present in the draft")
    let ddoc_ptr = draft.documents.get(doc_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft document missing")
    if not unsafe: read(ddoc_ptr).current_doc.format.as_str().equal(composition.SCENE_FORMAT_V2):
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "scene.instance.make_unique requires a v2 scene document")
    if path.len() != 1:
        var target_path_arr = array[str, 1](scene_id.as_str())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = block_outcome(
            meta, st.revision.as_str(), draft.version, true,
            "BOBA_MULTI_DOCUMENT_UNSUPPORTED", "only instances authored directly in the selected document scope can be detached in M4.1", target_path_arr.as_span(),
        ))
    let inst_id_ptr = path.get(0) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "instance path missing")
    let inst_id = unsafe: read(inst_id_ptr).as_str()
    let doc_copy = unsafe: read(ddoc_ptr).current_doc
    let inst_index_opt = find_direct_instance_index(doc_copy, inst_id)
    let inst_index = inst_index_opt else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "instance is not authored directly in the selected document")
    let change_guard = structural_precheck_changes(ref_of(project), draft, ref_of(meta), st.revision.as_str())
    match change_guard:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    var catalog = target_mod.build_draft_catalog(ref_of(project), draft) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var resolved = composition.resolve_scene_catalog(
        ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resolved.release()
    var snapshot = build_inline_instance_snapshot(resolved, vec.Vec[string.String].create(), inst_id, 0z) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    var snapshot_ready = false
    defer:
        if not snapshot_ready:
            snapshot.release()
    let inst_ptr = unsafe: read(ddoc_ptr).current_doc.instances.get(inst_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "instance missing")
    let old_inst = unsafe: read(inst_ptr)
    let old_uses_inline = old_inst.uses_inline
    var old_scene_desc = string.String.create()
    defer: old_scene_desc.release()
    if not old_uses_inline:
        old_scene_desc.append(old_inst.scene_ref.as_str())
    # Preserve the existing outer instance identity and parent scope exactly.
    snapshot.id.release()
    snapshot.id = string.String.from_str(old_inst.id.as_str())
    snapshot.has_parent_key = old_inst.has_parent_key
    snapshot.has_parent = old_inst.has_parent
    snapshot.parent_id.release()
    snapshot.parent_id = string.String.from_str(old_inst.parent_id.as_str())
    var subtree_indices = collect_subtree_meta_indices(resolved, path)
    let subtree_count = subtree_indices.len()
    subtree_indices.release()
    unsafe:
        read(inst_ptr).release()
        read(inst_ptr) = snapshot
    snapshot_ready = true
    var before_summary = json.make_object()
    before_summary.set_string("instance", inst_id)
    before_summary.set_bool("uses_inline", old_uses_inline)
    before_summary.set_string("scene", old_scene_desc.as_str())
    var after_summary = json.make_object()
    after_summary.set_string("instance", inst_id)
    after_summary.set_bool("uses_inline", true)
    after_summary.set_bool("private", true)
    after_summary.set_int("subtree_nodes", long<-subtree_count)
    unsafe:
        read(ddoc_ptr).edit_kind.release()
        read(ddoc_ptr).edit_kind = string.String.from_str("scene.instance.make_unique")
        read(ddoc_ptr).edit_address.release()
        read(ddoc_ptr).edit_address = scene_edits.make_edit_address(path, "", "", "", "")
        read(ddoc_ptr).edit_before.release()
        read(ddoc_ptr).edit_before = before_summary
        read(ddoc_ptr).edit_after.release()
        read(ddoc_ptr).edit_after = after_summary
    let updated_draft = unsafe: read(draft_ptr)
    let structural_error = validate_structural_draft(ref_of(project), updated_draft)
    match structural_error:
        Option.some as err:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = err.value)
        Option.none:
            pass
    unsafe: read(draft_ptr).version += 1
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    var result = json.make_object()
    result.set_bool("unique", true)
    result.set_string("scene", scene_id.as_str())
    result.set("path", scene_edits.path_to_json(path))
    result.set_bool("inline", true)
    result.set_int("subtree_nodes", long<-subtree_count)
    let new_version = unsafe: read(draft_ptr).version
    result.set_int("draft_version", new_version)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
    ))


public function handle_scene_instance_unpack(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.instance.unpack requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "scene.instance.unpack requires expected_revision and expected_draft_version")
    let args = ptr_of(meta.args)
    var scene_id = try doc_util.req_string(args, "scene", "scene.instance.unpack args")
    defer: scene_id.release()
    var path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(path))
    if path.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "scene.instance.unpack requires a non-empty instance path")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    var target = array[str, 1](scene_id.as_str())
    let precheck = draft_precheck(ref_of(meta), ref_of(st), ref_of(drafts), target.as_span()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    match precheck:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    let fp_check = check_fingerprints(ref_of(meta), ref_of(st), draft, ref_of(project), target.as_span())
    match fp_check:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let doc_index_opt = target_mod.find_draft_document_index(draft, scene_id.as_str())
    let doc_index = doc_index_opt else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "scene is not present in the draft")
    let ddoc_ptr = draft.documents.get(doc_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft document missing")
    if not unsafe: read(ddoc_ptr).current_doc.format.as_str().equal(composition.SCENE_FORMAT_V2):
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "scene.instance.unpack requires a v2 scene document")
    if path.len() != 1:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = block_outcome(
            meta, st.revision.as_str(), draft.version, true,
            "BOBA_MULTI_DOCUMENT_UNSUPPORTED", "only instances authored directly in the selected document scope can be unpacked in M4.1", target.as_span(),
        ))
    let inst_id_ptr = path.get(0) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "instance path missing")
    let inst_id = unsafe: read(inst_id_ptr).as_str()
    let doc_copy = unsafe: read(ddoc_ptr).current_doc
    let inst_index_opt = find_direct_instance_index(doc_copy, inst_id)
    let inst_index = inst_index_opt else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "instance is not authored directly in the selected document")
    let change_guard = structural_precheck_changes(ref_of(project), draft, ref_of(meta), st.revision.as_str())
    match change_guard:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    var catalog = target_mod.build_draft_catalog(ref_of(project), draft) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var dependents = catalog_dependents(ptr_of(catalog), scene_id.as_str())
    defer: release_string_list(ref_of(dependents))
    var conflicting_docs = vec.Vec[string.String].create()
    defer: release_string_list(ref_of(conflicting_docs))
    var conflict_refs = json.make_array()
    defer: conflict_refs.release()
    var idx: ptr_uint = 0
    while idx < dependents.len():
        let dp = dependents.get(idx) else:
            break
        let dep_id = unsafe: read(dp).as_str()
        var dep_resolved = composition.resolve_scene_catalog(
            ptr_of(catalog), dep_id, ptr_of(project.schema),
        ) else as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
        collect_dependent_unpack_conflicts(
            dep_resolved, dep_id, scene_id.as_str(), path,
            ref_of(conflict_refs), ref_of(conflicting_docs),
        )
        dep_resolved.release()
        idx += 1
    if conflicting_docs.len() > 0:
        var message = string.String.create()
        message.append("cannot unpack instance '")
        message.append(inst_id)
        message.append("': authored references in dependent document(s) ")
        var ci: ptr_uint = 0
        while ci < conflicting_docs.len():
            if ci > 0:
                message.append(", ")
            let cp = conflicting_docs.get(ci) else:
                break
            message.append("'")
            message.append(unsafe: read(cp).as_str())
            message.append("'")
            ci += 1
        message.append(" target this resolved subtree and would also need a rewrite; update or remove those references first")
        var diag = protocol.diag_with_target("BOBA_OUTSIDE_REFERENCE", message.as_str(), target.as_span())
        if path.len() > 0:
            diag.set("path", scene_edits.path_to_json(path))
        diag.set("dependent_documents", string_list_to_json(dependents))
        diag.set("conflicting_documents", string_list_to_json(conflicting_docs))
        diag.set("conflicting_references", conflict_refs.clone())
        message.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    var resolved = composition.resolve_scene_catalog(
        ptr_of(catalog), scene_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resolved.release()
    var subtree_indices = collect_subtree_meta_indices(resolved, path)
    defer: subtree_indices.release()
    if subtree_indices.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "instance subtree is empty or instance was not found")
    # Generate deterministic new local ids and reject explicit collisions.
    var existing_ids = vec.Vec[string.String].create()
    defer: release_string_list(ref_of(existing_ids))
    idx = 0
    while idx < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(idx) else:
            break
        let node_meta = unsafe: read(mp)
        if node_meta.path.len() == 0:
            existing_ids.push(string.String.from_str(node_meta.local_id.as_str()))
        idx += 1
    idx = 0
    while idx < doc_copy.instances.len():
        let ip = doc_copy.instances.get(idx) else:
            break
        let iid = unsafe: read(ip).id.as_str()
        if not iid.equal(inst_id):
            existing_ids.push(string.String.from_str(iid))
        idx += 1
    var new_ids = vec.Vec[string.String].create()
    defer: release_string_list(ref_of(new_ids))
    idx = 0
    while idx < subtree_indices.len():
        let mi_ptr = subtree_indices.get(idx) else:
            break
        let mi = unsafe: read(mi_ptr)
        let mp = resolved.nodes_meta.get(mi) else:
            break
        let node_meta = unsafe: read(mp)
        var new_id = make_unpacked_local_id(node_meta.path, node_meta.local_id.as_str())
        if new_id.as_str().starts_with(composition.RESERVED_FLAT_PREFIX) or
            string_vec_contains(existing_ids, new_id.as_str()) or
            string_vec_contains(new_ids, new_id.as_str()):
            new_id.release()
            var message = string.String.create()
            message.append("unpacked local id collides with an existing id near node '")
            message.append(node_meta.local_id.as_str())
            message.append("'; rename the conflicting local id and retry")
            var diag = protocol.diag_with_target("BOBA_DUPLICATE_ID", message.as_str(), target.as_span())
            message.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = diag_failure_outcome(
                meta, st.revision.as_str(), draft.version, true, diag,
            ))
        new_ids.push(new_id)
        idx += 1
    # Build local authored nodes with effective field values and remapped parents.
    var new_nodes = vec.Vec[composition.AuthoredNode].create()
    var new_nodes_moved = false
    defer:
        if not new_nodes_moved:
            release_local_node_list(ref_of(new_nodes))
    idx = 0
    while idx < subtree_indices.len():
        let mi_ptr = subtree_indices.get(idx) else:
            break
        let mi = unsafe: read(mi_ptr)
        let mp = resolved.nodes_meta.get(mi) else:
            break
        let node_meta = unsafe: read(mp)
        let nid_ptr = new_ids.get(idx) else:
            break
        let node_idx = resolved.scene.find_node_index(node_meta.flat_id.as_str()) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "subtree node missing")
        let np = resolved.scene.nodes.get(node_idx) else:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "subtree node missing")
        let node = unsafe: read(np)
        var auth_node = composition.AuthoredNode(
            id = string.String.from_str(unsafe: read(nid_ptr).as_str()),
            has_parent_key = true,
            has_parent = false,
            parent_id = string.String.create(),
            has_name = true,
            name = string.String.from_str(node.name.as_str()),
            has_enabled = true,
            local_enabled = node.local_enabled,
            components = vec.Vec[composition.AuthoredComponent].create(),
        )
        var auth_ok = false
        defer:
            if not auth_ok:
                auth_node.release()
        if node.has_parent:
            let parent_meta_opt = find_meta_by_flat_id_local(resolved, node.parent_id.as_str())
            match parent_meta_opt:
                Option.some as pmi:
                    let pmp = resolved.nodes_meta.get(pmi.value) else:
                        break
                    let pmeta = unsafe: read(pmp)
                    if path_starts_with(pmeta.path, path):
                        let mapped_opt = old_address_to_new_id(
                            resolved, subtree_indices, new_ids, pmeta.path, pmeta.local_id.as_str(),
                        )
                        let mapped = mapped_opt else:
                            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "parent remap failed")
                        auth_node.has_parent = true
                        auth_node.parent_id.release()
                        auth_node.parent_id = mapped
                    else:
                        # Parent outside subtree stays a local node in the owner scope.
                        auth_node.has_parent = true
                        auth_node.parent_id.release()
                        auth_node.parent_id = string.String.from_str(pmeta.local_id.as_str())
                Option.none:
                    pass
        var cindex: ptr_uint = 0
        while cindex < node.components.len():
            let cp = node.components.get(cindex) else:
                break
            let comp = unsafe: read(cp)
            var auth_comp = composition.AuthoredComponent(
                id = string.String.from_str(comp.id.as_str()),
                type_id = string.String.from_str(comp.type_id.as_str()),
                fields = vec.Vec[composition.AuthoredField].create(),
            )
            var comp_ok = false
            defer:
                if not comp_ok:
                    auth_comp.release()
            var findex: ptr_uint = 0
            while findex < comp.fields.len():
                let fp = comp.fields.get(findex) else:
                    break
                let field = unsafe: read(fp)
                auth_comp.fields.push(composition.AuthoredField(
                    id = string.String.from_str(field.id.as_str()),
                    value = field.value.clone(),
                ))
                findex += 1
            auth_node.components.push(auth_comp)
            comp_ok = true
            cindex += 1
        new_nodes.push(auth_node)
        auth_ok = true
        idx += 1
    # Remap owner overrides that target inside the unpacked subtree.
    var remapped_overrides: long = 0
    var ov_index: ptr_uint = 0
    while ov_index < unsafe: read(ddoc_ptr).current_doc.overrides.len():
        let ovp = unsafe: read(ddoc_ptr).current_doc.overrides.get(ov_index) else:
            break
        let ov = unsafe: read(ovp)
        if path_starts_with(ov.path, path):
            let mapped_opt = old_address_to_new_id(resolved, subtree_indices, new_ids, ov.path, ov.node.as_str())
            let mapped = mapped_opt else:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "override remap target missing")
            unsafe:
                read(ovp).path.release()
                read(ovp).path = vec.Vec[string.String].create()
                read(ovp).node.release()
                read(ovp).node = mapped
            remapped_overrides += 1
        ov_index += 1
    # Build address map before removing instance.
    var address_map = json.make_array()
    idx = 0
    while idx < subtree_indices.len():
        let mi_ptr = subtree_indices.get(idx) else:
            break
        let mi = unsafe: read(mi_ptr)
        let mp = resolved.nodes_meta.get(mi) else:
            break
        let node_meta = unsafe: read(mp)
        let nid_ptr = new_ids.get(idx) else:
            break
        var entry = json.make_object()
        var old_addr = json.make_object()
        old_addr.set("path", scene_edits.path_to_json(node_meta.path))
        old_addr.set_string("node", node_meta.local_id.as_str())
        entry.set("old_address", old_addr)
        entry.set_string("old_flat_id", node_meta.flat_id.as_str())
        var new_addr = json.make_object()
        var empty_path = vec.Vec[string.String].create()
        new_addr.set("path", scene_edits.path_to_json(empty_path))
        empty_path.release()
        new_addr.set_string("node", unsafe: read(nid_ptr).as_str())
        entry.set("new_address", new_addr)
        entry.set_string("new_flat_id", unsafe: read(nid_ptr).as_str())
        address_map.push(entry)
        idx += 1
    # Remove the authored instance and append local nodes.
    let removed_inst_opt = unsafe: read(ddoc_ptr).current_doc.instances.remove(inst_index)
    match removed_inst_opt:
        Option.some as removed_payload:
            var removed_inst = removed_payload.value
            removed_inst.release()
        Option.none:
            return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "instance disappeared")
    idx = 0
    while idx < new_nodes.len():
        let np = new_nodes.get(idx) else:
            break
        let copied_node = unsafe: read(np)
        unsafe: read(ddoc_ptr).current_doc.nodes.push(copied_node)
        idx += 1
    # Ownership of new_nodes elements moved into the draft document.
    new_nodes.release()
    new_nodes_moved = true
    var before_summary = json.make_object()
    before_summary.set_string("instance", inst_id)
    before_summary.set_int("subtree_nodes", long<-subtree_indices.len())
    var after_summary = json.make_object()
    after_summary.set_int("subtree_nodes", long<-subtree_indices.len())
    after_summary.set("address_map", address_map.clone())
    unsafe:
        read(ddoc_ptr).edit_kind.release()
        read(ddoc_ptr).edit_kind = string.String.from_str("scene.instance.unpack")
        read(ddoc_ptr).edit_address.release()
        read(ddoc_ptr).edit_address = scene_edits.make_edit_address(path, "", "", "", "")
        read(ddoc_ptr).edit_before.release()
        read(ddoc_ptr).edit_before = before_summary
        read(ddoc_ptr).edit_after.release()
        read(ddoc_ptr).edit_after = after_summary
    let updated_draft = unsafe: read(draft_ptr)
    let structural_error = validate_structural_draft(ref_of(project), updated_draft)
    match structural_error:
        Option.some as err:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = err.value)
        Option.none:
            pass
    unsafe: read(draft_ptr).version += 1
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    var result = json.make_object()
    result.set_bool("unpacked", true)
    result.set_string("scene", scene_id.as_str())
    result.set("path", scene_edits.path_to_json(path))
    result.set_int("node_count", long<-subtree_indices.len())
    result.set("address_map", address_map)
    result.set_int("remapped_overrides", remapped_overrides)
    result.set("dependent_documents", string_list_to_json(dependents))
    let new_version = unsafe: read(draft_ptr).version
    result.set_int("draft_version", new_version)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
    ))
