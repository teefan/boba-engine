## Read-only discovery operations.

import std.fs as fs
import std.string as string
import std.vec as vec

import boba.dev.compiler_reader as compiler_reader
import boba.dev.doc_util as doc_util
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
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


function source_to_json(span: schema_mod.SourceSpan) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("path", span.path.as_str())
    obj.set_int("line", long<-span.line)
    obj.set_int("column", long<-span.column)
    obj.set_int("end_line", long<-span.end_line)
    obj.set_int("end_column", long<-span.end_column)
    if span.doc.len() > 0:
        obj.set_string("doc", span.doc.as_str())
    return obj


function field_to_json(field: schema_mod.FieldDef) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("id", field.id.as_str())
    obj.set_string("name", field.name.as_str())
    obj.set_string("label", field.label.as_str())
    obj.set_string("description", field.description.as_str())
    obj.set_string("units", field.units.as_str())
    obj.set_string("kind", value_kind_name(field.kind))
    if field.kind == value_mod_kind_reference():
        obj.set_string("reference_type", field.reference_type_id.as_str())
    if field.has_min_int:
        obj.set_int("min", field.min_int)
    if field.has_max_int:
        obj.set_int("max", field.max_int)
    if field.has_min_float:
        obj.set_float("min", field.min_float)
    if field.has_max_float:
        obj.set_float("max", field.max_float)
    obj.set_bool("editable", field.editable)
    obj.set_bool("persistent", field.persistent)
    obj.set_bool("transient", field.transient)
    obj.set_bool("sensitive", field.sensitive)
    if field.has_default:
        obj.set("default", state_mod.field_value_to_json(field.default_value))
    if field.kind == value_mod_kind_enum():
        var choices = json.make_array()
        var index: ptr_uint = 0
        while index < field.choices.len():
            let item = field.choices.get(index) else:
                break
            let choice = unsafe: read(item)
            var choice_obj = json.make_object()
            choice_obj.set_int("value", choice.value)
            choice_obj.set_string("label", choice.label.as_str())
            choices.push(choice_obj)
            index += 1
        obj.set("choices", choices)
    obj.set("source", source_to_json(field.source))
    return obj


function value_kind_name(kind: value_mod.FieldKind) -> str:
    match kind:
        value_mod.FieldKind.boolean:
            return "boolean"
        value_mod.FieldKind.integer:
            return "integer"
        value_mod.FieldKind.enum_:
            return "enum"
        value_mod.FieldKind.floating:
            return "float"
        value_mod.FieldKind.text:
            return "text"
        value_mod.FieldKind.reference:
            return "reference"
    return "unknown"


function value_mod_kind_enum() -> value_mod.FieldKind:
    return value_mod.FieldKind.enum_


function value_mod_kind_reference() -> value_mod.FieldKind:
    return value_mod.FieldKind.reference


function component_to_json(component: schema_mod.ComponentDef) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("id", component.id.as_str())
    obj.set_string("name", component.name.as_str())
    obj.set_string("label", component.label.as_str())
    obj.set_string("description", component.description.as_str())
    obj.set_int("version", long<-component.version)
    obj.set_bool("custom_validation", component.custom_validation)
    var req_arr = json.make_array()
    var req_idx: ptr_uint = 0
    while req_idx < component.requires.len():
        let rp = component.requires.get(req_idx) else:
            break
        req_arr.push_string(unsafe: read(rp).as_str())
        req_idx += 1
    obj.set("requires", req_arr)
    var conf_arr = json.make_array()
    var conf_idx: ptr_uint = 0
    while conf_idx < component.conflicts.len():
        let cp = component.conflicts.get(conf_idx) else:
            break
        conf_arr.push_string(unsafe: read(cp).as_str())
        conf_idx += 1
    obj.set("conflicts", conf_arr)
    obj.set("source", source_to_json(component.source))
    var fields_array = json.make_array()
    var index: ptr_uint = 0
    while index < component.fields.len():
        let field_ptr = component.fields.get(index) else:
            break
        fields_array.push(field_to_json(unsafe: read(field_ptr)))
        index += 1
    obj.set("fields", fields_array)
    return obj


function action_to_json(action: schema_mod.ActionDef) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("id", action.id.as_str())
    obj.set_string("label", action.label.as_str())
    obj.set_string("description", action.description.as_str())
    return obj


public function handle_capabilities(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var result = json.make_object()
    result.set_string("protocol", protocol.PROTOCOL_VERSION)
    result.set_string("project", project.id.as_str())
    var protocols = json.make_array()
    protocols.push_string("boba.v1")
    protocols.push_string("boba.runner.v1")
    result.set("protocols", protocols)
    var ops = json.make_array()
    var index: ptr_uint = 0
    while index < protocol.OPERATION_COUNT:
        let op = protocol.OPERATIONS[index]
        var op_obj = json.make_object()
        op_obj.set_string("id", op.id)
        op_obj.set_string("family", op.family)
        op_obj.set_string("summary", op.summary)
        op_obj.set_string("capability", op.capability)
        op_obj.set_string("input_schema", op.input_schema)
        op_obj.set_string("output_schema", op.output_schema)
        op_obj.set_string("scope", op.scope)
        op_obj.set_bool("mutates", op.needs_lock)
        op_obj.set_bool("idempotent", op.idempotent)
        op_obj.set_bool("reversible", op.reversible)
        ops.push(op_obj)
        index += 1
    result.set("operations", ops)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(),
        st.revision.as_str(),
        false,
        0,
        result,
    ))


public function handle_project_summary(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    var scenarios = scenario_mod.load_scenarios(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: scenario_mod.release_loaded_scenarios(ref_of(scenarios))
    var loaded_resources = resource_model.load_resource_documents_authored(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resource_model.release_loaded_resources(ref_of(loaded_resources))
    var result = json.make_object()
    result.set_string("id", project.id.as_str())
    result.set_string("name", project.name.as_str())
    result.set_string("analysis_entry", project.analysis_entry.as_str())
    result.set_string("schema_module", project.schema_module.as_str())
    result.set_string("adapter_module", project.adapter_module.as_str())
    result.set_string("metadata_source", project.metadata_source.as_str())
    result.set_string("descriptor", project.descriptor_rel.as_str())
    result.set_string("startup_scene", project.startup_scene.as_str())
    var metadata_obj = json.make_object()
    metadata_obj.set_string("source", project.metadata_source.as_str())
    metadata_obj.set_bool("legacy_fixture_mode", not project.metadata_source.as_str().equal("compiler-inspect"))
    metadata_obj.set_bool("inspection_blocked", project.inspection_blocked)
    metadata_obj.set_string("detail", project.inspection_detail.as_str())
    metadata_obj.set_string("analysis_entry", project.analysis_entry.as_str())
    metadata_obj.set_string("analysis_sha256", project.analysis_sha256.as_str())
    metadata_obj.set_string("implementation_fingerprint", project.implementation_fingerprint.as_str())
    metadata_obj.set_string("descriptor", project.descriptor_rel.as_str())
    metadata_obj.set_string("descriptor_sha256", project.descriptor_sha256.as_str())
    result.set("metadata", metadata_obj)
    var formats = json.make_array()
    formats.push_string("boba.project.v1")
    formats.push_string("boba.descriptor.v1")
    formats.push_string("boba.scene.v1")
    formats.push_string("boba.scene.v2")
    formats.push_string("boba.resource.v1")
    formats.push_string("boba.resources.v1")
    formats.push_string("boba.scenario.v1")
    formats.push_string("boba.snapshot.v1")
    result.set("formats", formats)
    var roots = json.make_array()
    var rindex: ptr_uint = 0
    while rindex < project.content_roots.len():
        let item = project.content_roots.get(rindex) else:
            break
        roots.push_string(unsafe: read(item).as_str())
        rindex += 1
    result.set("content_roots", roots)
    var playable = json.make_array()
    var pindex: ptr_uint = 0
    while pindex < project.playable_scenes.len():
        let item = project.playable_scenes.get(pindex) else:
            break
        playable.push_string(unsafe: read(item).as_str())
        pindex += 1
    result.set("playable_scenes", playable)
    var deps = json.make_array()
    var dindex: ptr_uint = 0
    while dindex < project.dependencies.len():
        let item = project.dependencies.get(dindex) else:
            break
        deps.push_string(unsafe: read(item).as_str())
        dindex += 1
    result.set("dependencies", deps)
    var compiler_obj = json.make_object()
    compiler_obj.set_string("version", project.schema.compiler_version.as_str())
    compiler_obj.set_string("commit", project.schema.compiler_commit.as_str())
    compiler_obj.set_string("target", project.schema.target.as_str())
    compiler_obj.set_string("inspection", project.schema.inspection_mode.as_str())
    compiler_obj.set_bool("blocked", project.inspection_blocked)
    compiler_obj.set_string("detail", project.inspection_detail.as_str())
    result.set("compiler", compiler_obj)
    var generator_obj = json.make_object()
    generator_obj.set_string("version", project.schema.generator_version.as_str())
    result.set("generator", generator_obj)
    var fingerprints = json.make_object()
    fingerprints.set_string("schema", project.schema_fingerprint.as_str())
    fingerprints.set_string("runner", project.runner_fingerprint.as_str())
    fingerprints.set_string("dependencies", project.deps_fingerprint.as_str())
    fingerprints.set_string("implementation", project.implementation_fingerprint.as_str())
    result.set("fingerprints", fingerprints)
    var runner_obj = json.make_object()
    runner_obj.set_string("binary", project.runner_binary.as_str())
    runner_obj.set_string("generated_adapter", project.generated_adapter.as_str())
    runner_obj.set_string("manifest", project.adapter_manifest.as_str())
    result.set("runner", runner_obj)
    var schema_obj = json.make_object()
    var components = json.make_array()
    var cindex: ptr_uint = 0
    while cindex < project.schema.components.len():
        let comp_ptr = project.schema.components.get(cindex) else:
            break
        let comp = unsafe: read(comp_ptr)
        var comp_obj = json.make_object()
        comp_obj.set_string("id", comp.id.as_str())
        comp_obj.set_string("name", comp.name.as_str())
        comp_obj.set_string("label", comp.label.as_str())
        comp_obj.set_string("description", comp.description.as_str())
        comp_obj.set_int("version", long<-comp.version)
        comp_obj.set_int("field_count", long<-comp.fields.len())
        var field_ids = json.make_array()
        var findex: ptr_uint = 0
        while findex < comp.fields.len():
            let fd = comp.fields.get(findex) else:
                break
            field_ids.push_string(unsafe: read(fd).id.as_str())
            findex += 1
        comp_obj.set("field_ids", field_ids)
        components.push(comp_obj)
        cindex += 1
    schema_obj.set("components", components)
    var actions = json.make_array()
    var aindex: ptr_uint = 0
    while aindex < project.schema.actions.len():
        let action_ptr = project.schema.actions.get(aindex) else:
            break
        actions.push(action_to_json(unsafe: read(action_ptr)))
        aindex += 1
    schema_obj.set("actions", actions)
    result.set("schema", schema_obj)
    var scene_list = json.make_array()
    var sindex: ptr_uint = 0
    while sindex < scenes.len():
        let sp = scenes.get(sindex) else:
            break
        let item = unsafe: read(sp)
        var so = json.make_object()
        so.set_string("id", item.id.as_str())
        so.set_string("path", item.rel_path.as_str())
        scene_list.push(so)
        sindex += 1
    result.set("scenes", scene_list)
    var scenario_list = json.make_array()
    var scindex: ptr_uint = 0
    while scindex < scenarios.len():
        let sp = scenarios.get(scindex) else:
            break
        let item = unsafe: read(sp)
        var so = json.make_object()
        so.set_string("id", item.id.as_str())
        so.set_string("path", item.rel_path.as_str())
        scenario_list.push(so)
        scindex += 1
    result.set("scenarios", scenario_list)
    var resource_list = json.make_array()
    var res_list_index: ptr_uint = 0
    while res_list_index < loaded_resources.len():
        let rp = loaded_resources.get(res_list_index) else:
            break
        let item = unsafe: read(rp)
        var ro = json.make_object()
        ro.set_string("id", item.id.as_str())
        ro.set_string("type", item.authored.type_id.as_str())
        ro.set_string("path", item.rel_path.as_str())
        resource_list.push(ro)
        res_list_index += 1
    result.set("resources", resource_list)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(),
        st.revision.as_str(),
        false,
        0,
        result,
    ))


public function handle_project_check(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    var scenarios = scenario_mod.load_scenarios(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: scenario_mod.release_loaded_scenarios(ref_of(scenarios))
    var loaded_resources = resource_model.load_resource_documents_authored(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resource_model.release_loaded_resources(ref_of(loaded_resources))
    var resources_valid = true
    var resource_catalog_res = resource_model.build_committed_resource_catalog(ref_of(project))
    match resource_catalog_res:
        Result.success as payload:
            payload.value.release()
        Result.failure as failure:
            failure.error.release()
            resources_valid = false
    var result = json.make_object()
    result.set_bool("inspection_blocked", project.inspection_blocked)
    result.set_string("inspection_detail", project.inspection_detail.as_str())
    result.set_string("metadata_source", project.metadata_source.as_str())
    result.set_bool("legacy_fixture_mode", not project.metadata_source.as_str().equal("compiler-inspect"))
    result.set_bool("live_compiler_integration", not project.inspection_blocked)
    result.set_string("analysis_entry", project.analysis_entry.as_str())
    result.set_string("analysis_sha256", project.analysis_sha256.as_str())
    result.set_string("implementation_fingerprint", project.implementation_fingerprint.as_str())
    result.set_string("descriptor", project.descriptor_rel.as_str())
    result.set_string("descriptor_sha256", project.descriptor_sha256.as_str())
    var analysis_abs = try project_mod.resolve_existing_path(project.root.as_str(), project.analysis_entry.as_str())
    defer: analysis_abs.release()
    var probe = compiler_reader.probe_compiler_inspect(analysis_abs.as_str())
    defer: probe.release()
    var compiler_check = json.make_object()
    compiler_check.set_bool("available", probe.available)
    compiler_check.set_string("status", probe.status.as_str())
    compiler_check.set_string("detail", probe.detail.as_str())
    result.set("compiler_inspect", compiler_check)
    var manifest_check_obj = json.make_object()
    var manifest_present = false
    var manifest_ok = false
    var manifest_message = string.String.create()
    defer: manifest_message.release()
    match project_mod.resolve_existing_path(project.root.as_str(), project.adapter_manifest.as_str()):
        Result.success as manifest_path:
            manifest_present = true
            var manifest_path_value = manifest_path.value
            defer: manifest_path_value.release()
            match runner_client.check_adapter_manifest(ref_of(project)):
                Result.success:
                    manifest_ok = true
                    manifest_message.append("ok")
                Result.failure as failure:
                    manifest_message.append(failure.error.code.as_str())
                    manifest_message.append(": ")
                    manifest_message.append(failure.error.message.as_str())
                    failure.error.release()
        Result.failure as failure:
            manifest_message.append("manifest not generated")
            failure.error.release()
    manifest_check_obj.set_bool("present", manifest_present)
    manifest_check_obj.set_bool("ok", manifest_ok)
    manifest_check_obj.set_string("message", manifest_message.as_str())
    result.set("adapter_manifest", manifest_check_obj)
    var runner_present = false
    match project_mod.resolve_existing_path(project.root.as_str(), project.runner_binary.as_str()):
        Result.success as runner_path:
            var rp = runner_path.value
            runner_present = fs.is_file(rp.as_str())
            rp.release()
        Result.failure as failure:
            failure.error.release()
    var runner_obj = json.make_object()
    runner_obj.set_string("binary", project.runner_binary.as_str())
    runner_obj.set_bool("present", runner_present)
    result.set("runner", runner_obj)
    result.set_bool("documents_valid", true)
    result.set_bool("valid", manifest_ok and runner_present)
    result.set_int("scene_count", long<-scenes.len())
    result.set_int("scenario_count", long<-scenarios.len())
    result.set_int("resource_count", long<-loaded_resources.len())
    result.set_bool("resources_valid", resources_valid)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(),
        st.revision.as_str(),
        false,
        0,
        result,
    ))


public function handle_schema_describe(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    let args = ptr_of(meta.args)
    var type_value = try doc_util.req_string(args, "type", "schema.describe args")
    defer: type_value.release()
    let component = project.schema.find_component(type_value.as_str()) else:
        var target = array[str, 1](type_value.as_str())
        let diag = protocol.diag_with_target("BOBA_UNKNOWN_TYPE", "unknown component type", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    let field_opt = unsafe: read(args).get("field")
    if field_opt != null:
        let field_name = unsafe: read(field_opt).as_string() else:
            let diag = protocol.diag_basic("BOBA_DOCUMENT_TYPE", "field must be a string")
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
            ))
        let field_ptr = project.schema.find_field(type_value.as_str(), field_name) else:
            var target = array[str, 2](type_value.as_str(), field_name)
            let diag = protocol.diag_with_target("BOBA_UNKNOWN_FIELD", "unknown component field", target.as_span())
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
            ))
        var result = json.make_object()
        result.set_string("type", type_value.as_str())
        result.set("field", field_to_json(unsafe: read(field_ptr)))
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, result,
        ))
    let result = component_to_json(unsafe: read(component))
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), false, 0, result,
    ))


public function handle_scene_inspect(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    let args = ptr_of(meta.args)
    var scene_id = string.String.create()
    defer: scene_id.release()
    let scene_arg = unsafe: read(args).get("scene")
    if scene_arg != null:
        match unsafe: read(scene_arg).as_string():
            Option.some as parsed:
                scene_id.append(parsed.value)
            Option.none:
                let diag = protocol.diag_basic("BOBA_DOCUMENT_TYPE", "scene must be a string")
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
                ))
    var limit: ptr_uint = 1024z
    let limit_field = unsafe: read(args).get("limit")
    if limit_field != null:
        match unsafe: read(limit_field).as_int():
            Option.some as parsed:
                if parsed.value < 1:
                    let diag = protocol.diag_basic("BOBA_DOCUMENT_FIELD", "limit must be positive")
                    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                        meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
                    ))
                if parsed.value > 4096:
                    limit = 4096z
                else:
                    limit = ptr_uint<-parsed.value
            Option.none:
                let diag = protocol.diag_basic("BOBA_DOCUMENT_TYPE", "limit must be an integer")
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
                ))
    var target = target_mod.load_target_scene(
        ref_of(project),
        scene_id.as_str(),
        meta.transaction.as_str(),
        meta.has_transaction,
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: target.release()
    var result = json.make_object()
    result.set_string("scene", target.scene_id.as_str())
    result.set_string("source", target.rel_path.as_str())
    result.set_string("revision", target.revision.as_str())
    result.set_string("content_hash", target.canonical_hash.as_str())
    result.set_string("format", target.authored.format.as_str())
    if target.is_draft:
        result.set_string("draft_transaction", target.draft_transaction.as_str())
        result.set_int("draft_version", target.draft_version)
    else:
        result.set_null("draft_transaction")
        result.set_null("draft_version")
    result.set("document", composition.scene_document_to_json(target.authored))
    let resolved_view = composition.resolved_scene_view_to_json(target.resolved, limit)
    result.set("resolved", resolved_view)
    var provenance_arr = json.make_array()
    var pindex: ptr_uint = 0
    while pindex < target.resolved.provenance.len():
        if pindex >= limit:
            break
        let pp = target.resolved.provenance.get(pindex) else:
            break
        provenance_arr.push(composition.field_provenance_to_json(unsafe: read(pp)))
        pindex += 1
    result.set("provenance", provenance_arr)
    result.set_int("provenance_count", long<-target.resolved.provenance.len())
    result.set_bool("provenance_truncated", target.resolved.provenance.len() > limit)
    var encoding = json.make_object()
    encoding.set_string("reserved_prefix", composition.RESERVED_FLAT_PREFIX)
    encoding.set_string("root_nodes", "flat local ids preserved")
    encoding.set_string("instance_nodes", "reserved prefix plus injective length-prefixed path and local id")
    result.set("address_encoding", encoding)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(),
        target.revision.as_str(),
        target.is_draft,
        target.draft_version,
        result,
    ))


function args_triplet_diag(code: str, message: str, keys: span[str]) -> json.JsonValue:
    return protocol.diag_with_target(code, message, keys)


public function handle_property_inspect(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    let args = ptr_of(meta.args)
    var scene_id = try doc_util.req_string(args, "scene", "property.inspect args")
    defer: scene_id.release()
    var node_id = try doc_util.req_string(args, "node", "property.inspect args")
    defer: node_id.release()
    var component_id = try doc_util.req_string(args, "component", "property.inspect args")
    defer: component_id.release()
    var field_id = try doc_util.req_string(args, "field", "property.inspect args")
    defer: field_id.release()
    var path = try scene_edits.parse_optional_path(args, "path")
    defer: composition.release_path_vec(ref_of(path))
    var target = target_mod.load_target_scene(
        ref_of(project), scene_id.as_str(), meta.transaction.as_str(), meta.has_transaction,
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: target.release()
    var path_target = array[str, 4](scene_id.as_str(), node_id.as_str(), component_id.as_str(), field_id.as_str())
    let meta_opt = target.resolved.find_meta_index_vec(path, node_id.as_str())
    let meta_index = meta_opt else:
        var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "scene node not found for address", path_target.as_span())
        if path.len() > 0:
            diag.set("path", scene_edits.path_to_json(path))
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version,
            protocol.diagnostics_one(diag), 1,
        ))
    let mp = target.resolved.nodes_meta.get(meta_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resolved node metadata missing")
    let flat_id = unsafe: read(mp).flat_id.as_str()
    let node_index = target.resolved.scene.find_node_index(flat_id) else:
        var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "resolved scene node missing", path_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version,
            protocol.diagnostics_one(diag), 1,
        ))
    let node_ptr = target.resolved.scene.nodes.get(node_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resolved node missing")
    let node = unsafe: read(node_ptr)
    let comp_index_opt = scene_mod.scene_node_component_index(node, component_id.as_str())
    let comp_index = comp_index_opt else:
        var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "component not found on node", path_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version,
            protocol.diagnostics_one(diag), 1,
        ))
    let comp_ptr = node.components.get(comp_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "component missing")
    let comp = unsafe: read(comp_ptr)
    let field_def_ptr = project.schema.find_field(comp.type_id.as_str(), field_id.as_str()) else:
        var diag = protocol.diag_with_target("BOBA_UNKNOWN_FIELD", "unknown component field", path_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version,
            protocol.diagnostics_one(diag), 1,
        ))
    let prov_opt = target.resolved.find_provenance_vec(path, node_id.as_str(), component_id.as_str(), field_id.as_str())
    let prov_ptr = prov_opt else:
        var diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "field not found on component", path_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version,
            protocol.diagnostics_one(diag), 1,
        ))
    let record = unsafe: read(prov_ptr)
    let field_def = unsafe: read(field_def_ptr)
    var result = json.make_object()
    result.set_string("scene", scene_id.as_str())
    result.set("path", scene_edits.path_to_json(path))
    result.set_string("node", node_id.as_str())
    result.set_string("component", component_id.as_str())
    result.set_string("type", comp.type_id.as_str())
    result.set_string("field", field_id.as_str())
    result.set("value", composition.field_value_to_json(record.effective_value))
    result.set("effective_value", composition.field_value_to_json(record.effective_value))
    result.set("schema", field_to_json(field_def))
    var layers = json.make_array()
    var masked = json.make_array()
    var winning_index: long = -1
    var index: ptr_uint = 0
    while index < record.layers.len():
        let lp = record.layers.get(index) else:
            break
        let layer = unsafe: read(lp)
        let layer_json = composition.provenance_layer_to_json(layer)
        layers.push(layer_json.clone())
        if layer.masked:
            masked.push(layer_json)
        else:
            winning_index = long<-index
        index += 1
    result.set("provenance", layers)
    result.set("masked_assignments", masked)
    if winning_index >= 0:
        let wp = record.layers.get(ptr_uint<-winning_index)
        if wp != null:
            let winning = unsafe: read(wp)
            result.set("winning_layer", composition.provenance_layer_to_json(winning))
            result.set_string("source_document", winning.owner_document.as_str())
            result.set_bool("writable", winning.writable)
        else:
            result.set_null("winning_layer")
            result.set_string("source_document", "")
            result.set_bool("writable", false)
    else:
        result.set_null("winning_layer")
        result.set_string("source_document", "")
        result.set_bool("writable", false)
    var write_scope = json.make_object()
    write_scope.set_string("document", scene_id.as_str())
    write_scope.set("path", scene_edits.path_to_json(path))
    write_scope.set_string("node", node_id.as_str())
    write_scope.set_string("component", component_id.as_str())
    write_scope.set_string("field", field_id.as_str())
    write_scope.set_bool("editable", field_def.editable)
    if target.authored.format.as_str().equal(composition.SCENE_FORMAT_V2):
        write_scope.set_string("kind", "override")
    else:
        write_scope.set_string("kind", "local-field")
    result.set("writable_scope", write_scope)
    var source_obj = json.make_object()
    source_obj.set_bool("available", false)
    source_obj.set_string("detail", composition.SOURCE_UNAVAILABLE_DETAIL)
    result.set("source", source_obj)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version, result,
    ))


public function handle_graph_resolve(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    let args = ptr_of(meta.args)
    var target_id = try doc_util.req_string(args, "id", "graph.resolve args")
    defer: target_id.release()
    var scene_id = string.String.create()
    defer: scene_id.release()
    let scene_arg = unsafe: read(args).get("scene")
    if scene_arg != null:
        match unsafe: read(scene_arg).as_string():
            Option.some as parsed:
                scene_id.append(parsed.value)
            Option.none:
                let diag = protocol.diag_basic("BOBA_DOCUMENT_TYPE", "scene must be a string")
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                    meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
                ))
    var target = target_mod.load_target_scene(
        ref_of(project), scene_id.as_str(), meta.transaction.as_str(), meta.has_transaction,
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: target.release()
    let node_index = target.resolved.scene.find_node_index(target_id.as_str())
    match node_index:
        Option.some as node_index_payload:
            let node_ptr = target.resolved.scene.nodes.get(node_index_payload.value) else:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "node missing")
            let node = unsafe: read(node_ptr)
            var result = json.make_object()
            result.set_string("kind", "node")
            result.set_string("id", node.id.as_str())
            result.set_string("scene", target.scene_id.as_str())
            if node.has_parent:
                result.set_string("parent", node.parent_id.as_str())
            else:
                result.set_null("parent")
            var children = json.make_array()
            var nindex: ptr_uint = 0
            while nindex < target.resolved.scene.nodes.len():
                let other_ptr = target.resolved.scene.nodes.get(nindex) else:
                    break
                let other = unsafe: read(other_ptr)
                if other.has_parent and other.parent_id.as_str().equal(node.id.as_str()):
                    children.push_string(other.id.as_str())
                nindex += 1
            result.set("children", children)
            var comps = json.make_array()
            var cindex: ptr_uint = 0
            while cindex < node.components.len():
                let comp_ptr = node.components.get(cindex) else:
                    break
                let comp = unsafe: read(comp_ptr)
                var comp_obj = json.make_object()
                comp_obj.set_string("id", comp.id.as_str())
                comp_obj.set_string("type", comp.type_id.as_str())
                var fields = json.make_array()
                var findex: ptr_uint = 0
                while findex < comp.fields.len():
                    let fp = comp.fields.get(findex) else:
                        break
                    fields.push_string(unsafe: read(fp).id.as_str())
                    findex += 1
                comp_obj.set("fields", fields)
                comps.push(comp_obj)
                cindex += 1
            result.set("components", comps)
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
                meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version, result,
            ))
        Option.none:
            pass
    # Fall back to component instance id.
    var nindex: ptr_uint = 0
    while nindex < target.resolved.scene.nodes.len():
        let node_ptr = target.resolved.scene.nodes.get(nindex) else:
            break
        let node = unsafe: read(node_ptr)
        var cindex: ptr_uint = 0
        while cindex < node.components.len():
            let comp_ptr = node.components.get(cindex) else:
                break
            let comp = unsafe: read(comp_ptr)
            if comp.id.as_str().equal(target_id.as_str()):
                var result = json.make_object()
                result.set_string("kind", "component")
                result.set_string("id", comp.id.as_str())
                result.set_string("scene", target.scene_id.as_str())
                result.set_string("node", node.id.as_str())
                result.set_string("type", comp.type_id.as_str())
                var fields = json.make_array()
                var findex: ptr_uint = 0
                while findex < comp.fields.len():
                    let fp = comp.fields.get(findex) else:
                        break
                    fields.push_string(unsafe: read(fp).id.as_str())
                    findex += 1
                result.set("fields", fields)
                return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
                    meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version, result,
                ))
            cindex += 1
        nindex += 1
    var diag_target = array[str, 1](target_id.as_str())
    let diag = protocol.diag_with_target("BOBA_MISSING_TARGET", "node or component id not found", diag_target.as_span())
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
        meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version,
        protocol.diagnostics_one(diag), 1,
    ))
