## Runtime, scenario, and evidence operations.

import std.fmt as fmt_mod
import std.fs as fs
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.dev.resource_model as resource_model
import boba.dev.runner_client as runner_client
import boba.dev.scenario as scenario_mod
import boba.dev.state as state_mod
import boba.dev.target as target_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.scene as scene_mod


struct RuntimeSource:
    scene_json: json.JsonValue
    has_scene: bool
    snapshot_json: json.JsonValue
    has_snapshot: bool
    resource_snapshot: json.JsonValue
    resource_fingerprint: string.String
    revision: string.String
    is_draft: bool
    draft_version: long


extending RuntimeSource:
    public editable function release() -> void:
        this.scene_json.release()
        this.snapshot_json.release()
        this.resource_snapshot.release()
        this.resource_fingerprint.release()
        this.revision.release()


function load_runtime_source(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
    args: ptr[json.JsonValue],
) -> Result[RuntimeSource, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[RuntimeSource, errors.RuntimeError].failure(error = failure)
    var st_revision = string.String.from_str(st.revision.as_str())
    var st_draft_version: long = 0
    st.release()
    let snapshot_field = unsafe: read(args).get("snapshot")
    if snapshot_field != null:
        if not unsafe: read(snapshot_field).is_object():
            st_revision.release()
            return doc_util.fail[RuntimeSource]("BOBA_DOCUMENT_TYPE", "snapshot must be an object")
        var res_snapshot = resource_model.build_resource_snapshot(
            ref_of(project), meta.has_transaction, meta.transaction.as_str(),
        ) else as failure:
            st_revision.release()
            return Result[RuntimeSource, errors.RuntimeError].failure(error = failure)
        var res_fp = resource_mod.resource_snapshot_fingerprint(ptr_of(res_snapshot))
        return Result[RuntimeSource, errors.RuntimeError].success(value = RuntimeSource(
            scene_json = json.make_null(),
            has_scene = false,
            snapshot_json = unsafe: read(snapshot_field).clone(),
            has_snapshot = true,
            resource_snapshot = res_snapshot,
            resource_fingerprint = res_fp,
            revision = st_revision,
            is_draft = false,
            draft_version = 0,
        ))
    var scene_id = string.String.create()
    defer: scene_id.release()
    let scene_field = unsafe: read(args).get("scene")
    if scene_field != null:
        match unsafe: read(scene_field).as_string():
            Option.some as parsed:
                scene_id.append(parsed.value)
            Option.none:
                st_revision.release()
                return doc_util.fail[RuntimeSource]("BOBA_DOCUMENT_TYPE", "scene must be a string")
    var target = target_mod.load_target_scene(
        ref_of(project), scene_id.as_str(), meta.transaction.as_str(), meta.has_transaction,
    ) else as failure:
        var err = failure
        st_revision.release()
        return Result[RuntimeSource, errors.RuntimeError].failure(error = err)
    defer: target.release()
    var scene_json = scene_mod.scene_to_json(target.resolved.scene)
    var rev = string.String.from_str(target.revision.as_str())
    var res_snapshot = target.resource_snapshot.clone()
    var res_fp = string.String.from_str(target.resource_fingerprint.as_str())
    st_revision.release()
    return Result[RuntimeSource, errors.RuntimeError].success(value = RuntimeSource(
        scene_json = scene_json,
        has_scene = true,
        snapshot_json = json.make_null(),
        has_snapshot = false,
        resource_snapshot = res_snapshot,
        resource_fingerprint = res_fp,
        revision = rev,
        is_draft = target.is_draft,
        draft_version = target.draft_version,
    ))


function build_simulation_request(
    project: ref[project_mod.Project],
    source: ref[RuntimeSource],
    actions: ref[vec.Vec[scenario_mod.ScenarioAction]],
    start_index: ptr_uint,
    seed: long,
    tick_limit: long,
) -> json.JsonValue:
    if source.has_snapshot:
        return scenario_mod.make_simulation_request(
            ref_of(project),
            null,
            ptr_of(source.snapshot_json),
            ptr_of(source.resource_snapshot),
            source.resource_fingerprint.as_str(),
            ref_of(actions),
            start_index,
            seed,
            tick_limit,
        )
    return scenario_mod.make_simulation_request(
        ref_of(project),
        ptr_of(source.scene_json),
        null,
        ptr_of(source.resource_snapshot),
        source.resource_fingerprint.as_str(),
        ref_of(actions),
        start_index,
        seed,
        tick_limit,
    )


function build_legal_actions_request(
    project: ref[project_mod.Project],
    source: ref[RuntimeSource],
) -> json.JsonValue:
    var request = json.make_object()
    request.set_string("protocol", "boba.runner.v1")
    request.set_string("op", "legal_actions")
    request.set("schema", project.descriptor_root.clone())
    request.set_string("expected_schema_fingerprint", project.schema_fingerprint.as_str())
    request.set_string("expected_runner_fingerprint", project.runner_fingerprint.as_str())
    if project.schema.resources.len() > 0:
        request.set("resources", source.resource_snapshot.clone())
        request.set_string("expected_resources_fingerprint", source.resource_fingerprint.as_str())
    if source.has_snapshot:
        request.set("start_snapshot", source.snapshot_json.clone())
    else:
        request.set("scene", source.scene_json.clone())
    return request


function simulation_result_from_response(response: ptr[json.JsonValue]) -> json.JsonValue:
    var result = json.make_object()
    copy_optional_field(response, "outcome", ref_of(result))
    copy_optional_field(response, "final_state", ref_of(result))
    copy_optional_field(response, "turns", ref_of(result))
    copy_optional_field(response, "events", ref_of(result))
    copy_optional_field(response, "metrics", ref_of(result))
    copy_optional_field(response, "rules_version", ref_of(result))
    copy_optional_field(response, "legal_actions", ref_of(result))
    return result


function copy_optional_field(source: ptr[json.JsonValue], key: str, target: ref[json.JsonValue]) -> void:
    let field = unsafe: read(source).get(key)
    if field != null:
        target.set(key, unsafe: read(field).clone())


function parse_action_element(item: ptr[json.JsonValue]) -> Result[string.String, errors.RuntimeError]:
    match unsafe: read(item).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            pass
    if unsafe: read(item).is_object():
        let allowed = array[str, 1]("action")
        match doc_util.check_allowed_keys(item, allowed.as_span(), "runtime action"):
            Option.some as issue:
                return Result[string.String, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        match unsafe: read(item).get_string("action"):
            Option.some as parsed:
                return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
            Option.none:
                return doc_util.fail[string.String]("BOBA_DOCUMENT_TYPE", "action entry requires action string")
    return doc_util.fail[string.String]("BOBA_DOCUMENT_TYPE", "action entry must be a string or object")


function parse_actions_array(args: ptr[json.JsonValue], key: str, required: bool) -> Result[vec.Vec[scenario_mod.ScenarioAction], errors.RuntimeError]:
    var result = vec.Vec[scenario_mod.ScenarioAction].create()
    let field = unsafe: read(args).get(key) else:
        if required:
            return doc_util.fail[vec.Vec[scenario_mod.ScenarioAction]]("BOBA_DOCUMENT_FIELD", "missing actions array")
        return Result[vec.Vec[scenario_mod.ScenarioAction], errors.RuntimeError].success(value = result)
    if not unsafe: read(field).is_array():
        return doc_util.fail[vec.Vec[scenario_mod.ScenarioAction]]("BOBA_DOCUMENT_TYPE", "actions must be an array")
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        let item = unsafe: read(field).array_get(index) else:
            break
        var action_text = try parse_action_element(item)
        result.push(scenario_mod.ScenarioAction(action = action_text))
        index += 1
    return Result[vec.Vec[scenario_mod.ScenarioAction], errors.RuntimeError].success(value = result)


function release_actions(actions: ref[vec.Vec[scenario_mod.ScenarioAction]]) -> void:
    var index: ptr_uint = 0
    while index < actions.len():
        let item = actions.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    actions.release()


public function handle_runtime_legal_actions(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    var source = load_runtime_source(ref_of(project), ref_of(meta), args) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: source.release()
    var request = build_legal_actions_request(ref_of(project), ref_of(source))
    var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: response.release()
    var result = json.make_object()
    let actions_opt = unsafe: read(ptr_of(response)).get_array("legal_actions")
    match actions_opt:
        Option.some as actions_payload:
            result.set("actions", unsafe: read(actions_payload.value).clone())
        Option.none:
            result.set("actions", json.make_array())
    copy_optional_field(ptr_of(response), "outcome", ref_of(result))
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), source.revision.as_str(), source.is_draft, source.draft_version, result,
    ))


public function handle_runtime_seed(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    let seed_value = try doc_util.opt_int(args, "seed", 0)
    var source = load_runtime_source(ref_of(project), ref_of(meta), args) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: source.release()
    var actions = vec.Vec[scenario_mod.ScenarioAction].create()
    defer: actions.release()
    var request = build_simulation_request(ref_of(project), ref_of(source), ref_of(actions), 0, seed_value, 1)
    var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: response.release()
    var result = json.make_object()
    result.set_int("seed", seed_value)
    let final_state_opt = unsafe: read(ptr_of(response)).get_object("final_state")
    match final_state_opt:
        Option.some as state_payload:
            let rng_opt = unsafe: read(state_payload.value).get_object("rng")
            match rng_opt:
                Option.some as rng_payload:
                    result.set("rng", unsafe: read(rng_payload.value).clone())
                Option.none:
                    pass
        Option.none:
            pass
    result.set_string("algorithm", "pcg32-v1")
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), source.revision.as_str(), source.is_draft, source.draft_version, result,
    ))


public function handle_runtime_reset(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    var source = load_runtime_source(ref_of(project), ref_of(meta), args) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: source.release()
    let seed_value = try doc_util.opt_int(args, "seed", 0)
    var actions = vec.Vec[scenario_mod.ScenarioAction].create()
    defer: actions.release()
    var request = build_simulation_request(ref_of(project), ref_of(source), ref_of(actions), 0, seed_value, 1)
    var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: response.release()
    let result = simulation_result_from_response(ptr_of(response))
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), source.revision.as_str(), source.is_draft, source.draft_version, result,
    ))


public function handle_runtime_inspect(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    var source = load_runtime_source(ref_of(project), ref_of(meta), args) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: source.release()
    let seed_value = try doc_util.opt_int(args, "seed", 0)
    var actions = vec.Vec[scenario_mod.ScenarioAction].create()
    defer: actions.release()
    var request = build_simulation_request(ref_of(project), ref_of(source), ref_of(actions), 0, seed_value, 1)
    var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: response.release()
    let result = simulation_result_from_response(ptr_of(response))
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), source.revision.as_str(), source.is_draft, source.draft_version, result,
    ))


public function handle_runtime_step(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    let action_field = unsafe: read(args).get("action") else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "runtime.step requires action")
    var action_name = try parse_action_element(action_field)
    defer: action_name.release()
    var source = load_runtime_source(ref_of(project), ref_of(meta), args) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: source.release()
    let seed_value = try doc_util.opt_int(args, "seed", 0)
    let tick_limit = try doc_util.opt_int(args, "tick_limit", 100)
    var actions = vec.Vec[scenario_mod.ScenarioAction].create()
    defer: release_actions(ref_of(actions))
    actions.push(scenario_mod.ScenarioAction(action = string.String.from_str(action_name.as_str())))
    var request = build_simulation_request(ref_of(project), ref_of(source), ref_of(actions), 0, seed_value, tick_limit)
    var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: response.release()
    let result = simulation_result_from_response(ptr_of(response))
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), source.revision.as_str(), source.is_draft, source.draft_version, result,
    ))


public function handle_runtime_replay(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    var actions = try parse_actions_array(args, "actions", true)
    defer: release_actions(ref_of(actions))
    var source = load_runtime_source(ref_of(project), ref_of(meta), args) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: source.release()
    let seed_value = try doc_util.opt_int(args, "seed", 0)
    let tick_limit = try doc_util.opt_int(args, "tick_limit", 100)
    var request = build_simulation_request(ref_of(project), ref_of(source), ref_of(actions), 0, seed_value, tick_limit)
    var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: response.release()
    let result = simulation_result_from_response(ptr_of(response))
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), source.revision.as_str(), source.is_draft, source.draft_version, result,
    ))


public function handle_scenario_run(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let args = ptr_of(meta.args)
    var scenario_id = try doc_util.req_string(args, "scenario", "scenario.run args")
    defer: scenario_id.release()
    var scenarios = scenario_mod.load_scenarios(ref_of(project)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: scenario_mod.release_loaded_scenarios(ref_of(scenarios))
    let scenario_index = scenario_mod.find_loaded_scenario(scenarios, scenario_id.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MISSING_TARGET", "scenario not found")
    let loaded_scenario_ptr = scenarios.get(scenario_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "scenario missing")
    let loaded_scenario = unsafe: read(loaded_scenario_ptr)
    var target = target_mod.load_target_scene(
        ref_of(project),
        loaded_scenario.spec.scene.as_str(),
        meta.transaction.as_str(),
        meta.has_transaction,
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: target.release()
    if loaded_scenario.spec.revision.len() > 0 and not loaded_scenario.spec.revision.as_str().equal(target.revision.as_str()):
        var diag_target = array[str, 1]("revision")
        let diag = protocol.diag_with_target("BOBA_STALE_REVISION", "scenario revision does not match target revision", diag_target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), target.revision.as_str(), target.is_draft, target.draft_version,
            protocol.diagnostics_one(diag), 1,
        ))
    var draft_transaction = ""
    if target.is_draft:
        draft_transaction = target.draft_transaction.as_str()
    let draft_version = if target.is_draft: target.draft_version else: 0
    var resource_snapshot = target.resource_snapshot.clone()
    var evaluated = scenario_mod.evaluate_scenario(
        ref_of(project),
        ref_of(loaded_scenario.spec),
        ptr_of(target.resolved.scene),
        target.canonical_hash.as_str(),
        target.revision.as_str(),
        draft_transaction,
        draft_version,
        loaded_scenario.content_hash.as_str(),
        resource_snapshot,
        target.resource_fingerprint.as_str(),
    ) else as failure:
        resource_snapshot.release()
        resource_snapshot.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    resource_snapshot.release()
    defer: evaluated.release()
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var report_id = string.String.create()
    defer: report_id.release()
    report_id.append("report-")
    fmt_mod.append_ulong(ref_of(report_id), st.next_report)
    evaluated.report.set_string("id", report_id.as_str())
    var report_path = state_mod.report_path(project.root.as_str(), report_id.as_str())
    defer: report_path.release()
    var rendered = json.render_json_pretty(evaluated.report)
    defer: rendered.release()
    rendered.push_byte(10)
    let saved = try io_util.write_text_atomic(report_path.as_str(), rendered.as_str())
    let _ = saved
    st.next_report += 1ul
    let saved_state = try state_mod.save_state(project.root.as_str(), st)
    let _ = saved_state
    var result = evaluated.report.clone()
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), target.is_draft, target.draft_version, result,
    ))


function report_is_stale(project: ref[project_mod.Project], report: ptr[json.JsonValue]) -> bool:
    match unsafe: read(report).get_string("schema_fingerprint"):
        Option.some as value:
            if not value.value.equal(project.schema_fingerprint.as_str()):
                return true
        Option.none:
            return true
    match unsafe: read(report).get_string("runner_fingerprint"):
        Option.some as value:
            if not value.value.equal(project.runner_fingerprint.as_str()):
                return true
        Option.none:
            return true
    let scenario_hash = unsafe: read(report).get_string("scenario_hash") else:
        return true
    let target_fp = unsafe: read(report).get_string("target_fingerprint") else:
        return true
    let scene = unsafe: read(report).get_string("scene") else:
        return true
    var draft_transaction = ""
    let draft_tx_result = unsafe: read(report).get_string("draft_transaction")
    match draft_tx_result:
        Option.some as value:
            draft_transaction = value.value
        Option.none:
            pass
    var report_resource_fp = ""
    match unsafe: read(report).get_string("resources_fingerprint"):
        Option.some as rfp:
            report_resource_fp = rfp.value
        Option.none:
            pass
    if draft_transaction.len == 0:
        var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
            failure.release()
            return true
        defer: project_mod.release_loaded_scenes(ref_of(scenes))
        let index = project_mod.find_loaded_scene(scenes, scene) else:
            return true
        let loaded_ptr = scenes.get(index) else:
            return true
        let loaded = unsafe: read(loaded_ptr)
        var hash_value = target_mod.scene_canonical_hash(loaded.document)
        defer: hash_value.release()
        var current_resource_fp = string.String.create()
        defer: current_resource_fp.release()
        if report_resource_fp.len > 0:
            var res_snapshot = resource_model.build_resource_snapshot(ref_of(project), false, "") else as failure:
                failure.release()
                return true
            defer: res_snapshot.release()
            var fp = resource_mod.resource_snapshot_fingerprint(ptr_of(res_snapshot))
            defer: fp.release()
            current_resource_fp.append(fp.as_str())
        var computed = scenario_mod.compute_target_fingerprint(
            ref_of(project), hash_value.as_str(), "", 0, scenario_hash, current_resource_fp.as_str(),
        )
        defer: computed.release()
        return not computed.as_str().equal(target_fp)
    let report_draft_version = unsafe: read(report).get_int("draft_version") else:
        return true
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        failure.release()
        return true
    defer: drafts.release()
    let draft_index = drafts.find_draft(draft_transaction) else:
        return true
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return true
    let draft = unsafe: read(draft_ptr)
    if draft.version != report_draft_version:
        return true
    var catalog = target_mod.build_draft_catalog(ref_of(project), draft) else as failure:
        failure.release()
        return true
    defer: catalog.release()
    var resolved_scene = composition.resolve_scene_catalog(ptr_of(catalog), scene, ptr_of(project.schema)) else as failure:
        failure.release()
        return true
    defer: resolved_scene.release()
    var hash_value = target_mod.scene_canonical_hash(resolved_scene.scene)
    defer: hash_value.release()
    var current_resource_fp = string.String.create()
    defer: current_resource_fp.release()
    if report_resource_fp.len > 0:
        var res_snapshot = resource_model.build_resource_snapshot(
            ref_of(project), true, draft_transaction,
        ) else as failure:
            failure.release()
            return true
        defer: res_snapshot.release()
        var fp = resource_mod.resource_snapshot_fingerprint(ptr_of(res_snapshot))
        defer: fp.release()
        current_resource_fp.append(fp.as_str())
    var computed = scenario_mod.compute_target_fingerprint(
        ref_of(project), hash_value.as_str(), draft_transaction, report_draft_version, scenario_hash,
        current_resource_fp.as_str(),
    )
    defer: computed.release()
    return not computed.as_str().equal(target_fp)


public function handle_report_get(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    let args = ptr_of(meta.args)
    var report_id = try doc_util.req_string(args, "report", "report.get args")
    defer: report_id.release()
    var relative = string.String.create()
    defer: relative.release()
    relative.append(".boba/reports/")
    relative.append(report_id.as_str())
    relative.append(".json")
    var safe_rel = try project_mod.sanitize_relative_path(relative.as_str())
    defer: safe_rel.release()
    var report_abs = project_mod.resolve_existing_path(project.root.as_str(), safe_rel.as_str()) else as failure:
        failure.release()
        let diag = protocol.diag_basic("BOBA_MISSING_TARGET", "report not found")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
        ))
    defer: report_abs.release()
    var content = fs.read_text(report_abs.as_str()) else as failure:
        failure.release()
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_IO", "cannot read report")
    defer: content.release()
    var report = json.parse_json(content.as_str()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: report.release()
    var stale = report_is_stale(ref_of(project), ptr_of(report))
    var result = json.make_object()
    result.set("report", report.clone())
    result.set_bool("stale", stale)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), false, 0, result,
    ))


public function handle_report_list(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var dir = state_mod.report_dir_path(project.root.as_str())
    defer: dir.release()
    var reports = json.make_array()
    if fs.is_directory(dir.as_str()):
        match fs.list_entries(dir.as_str()):
            Result.success as entries_payload:
                var entries = entries_payload.value
                defer: entries.release()
                var index: ptr_uint = 0
                while index < entries.len():
                    let name_opt = entries.get(index)
                    match name_opt:
                        Option.some as name_payload:
                            let name = name_payload.value
                            if name.ends_with(".json"):
                                var report_path = string.String.create()
                                defer: report_path.release()
                                report_path.append(dir.as_str())
                                report_path.push_byte(47)
                                report_path.append(name)
                                match fs.read_text(report_path.as_str()):
                                    Result.success as content_payload:
                                        var content = content_payload.value
                                        defer: content.release()
                                        match json.parse_json(content.as_str()):
                                            Result.success as parsed_payload:
                                                var report = parsed_payload.value
                                                defer: report.release()
                                                var item = json.make_object()
                                                match unsafe: read(ptr_of(report)).get_string("id"):
                                                    Option.some as idv:
                                                        item.set_string("id", idv.value)
                                                    Option.none:
                                                        item.set_string("id", "")
                                                match unsafe: read(ptr_of(report)).get_string("scenario"):
                                                    Option.some as sv:
                                                        item.set_string("scenario", sv.value)
                                                    Option.none:
                                                        item.set_string("scenario", "")
                                                match unsafe: read(ptr_of(report)).get_bool("passed"):
                                                    Option.some as pv:
                                                        item.set_bool("passed", pv.value)
                                                    Option.none:
                                                        item.set_bool("passed", false)
                                                match unsafe: read(ptr_of(report)).get_string("revision"):
                                                    Option.some as rv:
                                                        item.set_string("revision", rv.value)
                                                    Option.none:
                                                        item.set_string("revision", "")
                                                item.set_bool("stale", report_is_stale(ref_of(project), ptr_of(report)))
                                                reports.push(item)
                                            Result.failure as failure:
                                                failure.error.release()
                                    Result.failure as failure:
                                        failure.error.release()
                        Option.none:
                            break
                    index += 1
            Result.failure as failure:
                failure.error.release()
    var result = json.make_object()
    result.set("reports", reports)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), false, 0, result,
    ))
