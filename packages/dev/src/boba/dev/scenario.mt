## Scenario documents, draft-specific simulation requests, assertion
## evaluation, snapshot replay verification, and structured reports.

import std.fmt as fmt_mod
import std.fs as fs
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.runner_client as runner_client
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod


public const SCENARIO_FORMAT: str = "boba.scenario.v1"


public struct ScenarioAction:
    action: string.String


public struct ExpectedTurn:
    has_turn: bool
    turn: long
    has_accepted: bool
    accepted: bool
    has_code: bool
    code: string.String
    has_outcome: bool
    outcome: string.String
    has_state: bool
    state: json.JsonValue


public struct ScenarioSpec:
    id: string.String
    scene: string.String
    revision: string.String
    seed: long
    tick_limit: long
    actions: vec.Vec[ScenarioAction]
    has_outcome: bool
    outcome: string.String
    turns: vec.Vec[ExpectedTurn]
    has_expected_metrics: bool
    expected_metrics: json.JsonValue


public struct LoadedScenario:
    id: string.String
    rel_path: string.String
    abs_path: string.String
    content_hash: string.String
    spec: ScenarioSpec


public struct ScenarioReport:
    report: json.JsonValue
    target_fingerprint: string.String
    passed: bool

public struct ScenarioLookup:
    status: string.String
    rel_path: string.String
    content_hash: string.String
    spec: ScenarioSpec


extending ScenarioAction:
    public editable function release() -> void:
        this.action.release()


extending ExpectedTurn:
    public editable function release() -> void:
        this.code.release()
        this.outcome.release()
        this.state.release()


extending ScenarioSpec:
    public editable function release() -> void:
        this.id.release()
        this.scene.release()
        this.revision.release()
        this.outcome.release()
        var index: ptr_uint = 0
        while index < this.actions.len():
            let item = this.actions.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.actions.release()
        index = 0
        while index < this.turns.len():
            let item = this.turns.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.turns.release()
        this.expected_metrics.release()


extending ScenarioLookup:
    public editable function release() -> void:
        this.status.release()
        this.rel_path.release()
        this.content_hash.release()
        this.spec.release()


function placeholder_scenario_spec() -> ScenarioSpec:
    return ScenarioSpec(
        id = string.String.create(),
        scene = string.String.create(),
        revision = string.String.create(),
        seed = 0,
        tick_limit = 1,
        actions = vec.Vec[ScenarioAction].create(),
        has_outcome = false,
        outcome = string.String.create(),
        turns = vec.Vec[ExpectedTurn].create(),
        has_expected_metrics = false,
        expected_metrics = json.make_null(),
    )


function scenario_lookup_make(
    status: str,
    rel_path: str,
    content_hash: str,
    spec: ScenarioSpec,
) -> ScenarioLookup:
    return ScenarioLookup(
        status = string.String.from_str(status),
        rel_path = string.String.from_str(rel_path),
        content_hash = string.String.from_str(content_hash),
        spec = spec,
    )


public function lookup_scenario(
    project: ref[project_mod.Project],
    scenario_id: str,
    preferred_path: str,
) -> Result[ScenarioLookup, errors.RuntimeError]:
    # Resolve a scenario by stable ID without executing gameplay. Prefer the
    # recorded path so malformed replacement files report scenario_invalid.
    if preferred_path.len > 0:
        var candidate_abs = string.String.create()
        defer: candidate_abs.release()
        candidate_abs.append(project.root.as_str())
        if candidate_abs.len() > 0 and candidate_abs.as_str().byte_at(candidate_abs.len() - 1) != 47:
            candidate_abs.push_byte(47)
        candidate_abs.append(preferred_path)
        if fs.exists(candidate_abs.as_str()):
            var safe_res = project_mod.resolve_existing_path(project.root.as_str(), preferred_path)
            var safe = safe_res else as failure:
                return Result[ScenarioLookup, errors.RuntimeError].success(value = scenario_lookup_make(
                    "invalid", preferred_path, "", placeholder_scenario_spec(),
                ))
            defer: safe.release()
            var raw = fs.read_text(safe.as_str()) else as failure:
                failure.release()
                return Result[ScenarioLookup, errors.RuntimeError].success(value = scenario_lookup_make(
                    "invalid", preferred_path, "", placeholder_scenario_spec(),
                ))
            defer: raw.release()
            var raw_hash = io_util.sha256_text(raw.as_str())
            defer: raw_hash.release()
            var parsed = json.parse_json(raw.as_str()) else as failure:
                failure.release()
                return Result[ScenarioLookup, errors.RuntimeError].success(value = scenario_lookup_make(
                    "invalid", preferred_path, raw_hash.as_str(), placeholder_scenario_spec(),
                ))
            defer: parsed.release()
            var spec = parse_scenario(ptr_of(parsed)) else as failure:
                failure.release()
                return Result[ScenarioLookup, errors.RuntimeError].success(value = scenario_lookup_make(
                    "invalid", preferred_path, raw_hash.as_str(), placeholder_scenario_spec(),
                ))
            if spec.id.as_str().equal(scenario_id):
                return Result[ScenarioLookup, errors.RuntimeError].success(value = scenario_lookup_make(
                    "ok", preferred_path, raw_hash.as_str(), spec,
                ))
            spec.release()
    var files = try project_mod.collect_content_files(ref_of(project), ".scenario.json")
    defer: project_mod.release_content_files(ref_of(files))
    var saw_invalid = false
    var index: ptr_uint = 0
    while index < files.len():
        let fp = files.get(index) else:
            break
        let file = unsafe: read(fp)
        if file.rel_path.as_str().equal(preferred_path):
            index += 1
            continue
        var raw = fs.read_text(file.abs_path.as_str()) else as failure:
            failure.release()
            saw_invalid = true
            index += 1
            continue
        defer: raw.release()
        var raw_hash = io_util.sha256_text(raw.as_str())
        defer: raw_hash.release()
        var parsed = json.parse_json(raw.as_str()) else as failure:
            failure.release()
            saw_invalid = true
            index += 1
            continue
        defer: parsed.release()
        var spec = parse_scenario(ptr_of(parsed)) else as failure:
            failure.release()
            saw_invalid = true
            index += 1
            continue
        if spec.id.as_str().equal(scenario_id):
            return Result[ScenarioLookup, errors.RuntimeError].success(value = scenario_lookup_make(
                "ok", file.rel_path.as_str(), raw_hash.as_str(), spec,
            ))
        spec.release()
        index += 1
    let status_text = if saw_invalid: "invalid" else: "missing"
    return Result[ScenarioLookup, errors.RuntimeError].success(value = scenario_lookup_make(
        status_text, "", "", placeholder_scenario_spec(),
    ))


extending LoadedScenario:
    public editable function release() -> void:
        this.id.release()
        this.rel_path.release()
        this.abs_path.release()
        this.content_hash.release()
        this.spec.release()


public function release_loaded_scenarios(scenarios: ref[vec.Vec[LoadedScenario]]) -> void:
    var index: ptr_uint = 0
    while index < scenarios.len():
        let item = scenarios.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    scenarios.release()


extending ScenarioReport:
    public editable function release() -> void:
        this.report.release()
        this.target_fingerprint.release()


function parse_scenario(root: ptr[json.JsonValue]) -> Result[ScenarioSpec, errors.RuntimeError]:
    let keys = array[str, 9](
        "format", "id", "scene", "revision", "seed", "actions",
        "tick_limit", "assertions", "expected_metrics",
    )
    match doc_util.check_allowed_keys(root, keys.as_span(), "scenario document"):
        Option.some as issue:
            return Result[ScenarioSpec, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var format_value = try doc_util.req_string(root, "format", "scenario document")
    if not format_value.as_str().equal(SCENARIO_FORMAT):
        format_value.release()
        return doc_util.fail[ScenarioSpec]("BOBA_FORMAT_VERSION", "unsupported scenario format")
    format_value.release()
    var spec = ScenarioSpec(
        id = try doc_util.req_string(root, "id", "scenario document"),
        scene = try doc_util.req_string(root, "scene", "scenario document"),
        revision = try doc_util.opt_string(root, "revision", ""),
        seed = try doc_util.opt_int(root, "seed", 0),
        tick_limit = try doc_util.opt_int(root, "tick_limit", 100),
        actions = vec.Vec[ScenarioAction].create(),
        has_outcome = false,
        outcome = string.String.create(),
        turns = vec.Vec[ExpectedTurn].create(),
        has_expected_metrics = false,
        expected_metrics = json.make_null(),
    )
    var completed = false
    defer:
        if not completed:
            spec.release()
    if spec.tick_limit <= 0:
        return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_FIELD", "tick_limit must be positive")
    let actions_field = unsafe: read(root).get_array("actions") else:
        return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_FIELD", "scenario requires an actions array")
    var actions_array = actions_field
    var index: ptr_uint = 0
    while index < unsafe: read(actions_array).array_len():
        if index >= 1024:
            return doc_util.fail[ScenarioSpec]("BOBA_LIMIT", "scenario action count exceeds limit")
        let item = unsafe: read(actions_array).array_get(index) else:
            break
        let action_keys = array[str, 1]("action")
        match doc_util.check_allowed_keys(item, action_keys.as_span(), "scenario action"):
            Option.some as issue:
                return Result[ScenarioSpec, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        spec.actions.push(ScenarioAction(
            action = try doc_util.req_string(item, "action", "scenario action"),
        ))
        index += 1
    let assertions_field = unsafe: read(root).get("assertions")
    if assertions_field != null:
        if not unsafe: read(assertions_field).is_object():
            return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "assertions must be an object")
        let assertions_keys = array[str, 2]("outcome", "turns")
        match doc_util.check_allowed_keys(assertions_field, assertions_keys.as_span(), "scenario assertions"):
            Option.some as issue:
                return Result[ScenarioSpec, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        let outcome_ptr = unsafe: read(assertions_field).get("outcome")
        if outcome_ptr != null:
            match unsafe: read(outcome_ptr).as_string():
                Option.some as parsed:
                    spec.has_outcome = true
                    spec.outcome.release()
                    spec.outcome = string.String.from_str(parsed.value)
                Option.none:
                    return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "assertion outcome must be a string")
        let turns_ptr = unsafe: read(assertions_field).get("turns")
        if turns_ptr != null:
            if not unsafe: read(turns_ptr).is_array():
                return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "assertion turns must be an array")
            var turn_index: ptr_uint = 0
            while turn_index < unsafe: read(turns_ptr).array_len():
                let item = unsafe: read(turns_ptr).array_get(turn_index) else:
                    break
                let turn_keys = array[str, 5]("turn", "accepted", "code", "outcome", "state")
                match doc_util.check_allowed_keys(item, turn_keys.as_span(), "expected turn"):
                    Option.some as issue:
                        return Result[ScenarioSpec, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                var expected = ExpectedTurn(
                    has_turn = false,
                    turn = 0,
                    has_accepted = false,
                    accepted = false,
                    has_code = false,
                    code = string.String.create(),
                    has_outcome = false,
                    outcome = string.String.create(),
                    has_state = false,
                    state = json.make_null(),
                )
                let turn_field = unsafe: read(item).get("turn")
                if turn_field != null:
                    match unsafe: read(turn_field).as_int():
                        Option.some as parsed:
                            expected.has_turn = true
                            expected.turn = parsed.value
                        Option.none:
                            expected.release()
                            return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "expected turn.turn must be an integer")
                let accepted_field = unsafe: read(item).get("accepted")
                if accepted_field != null:
                    match unsafe: read(accepted_field).as_bool():
                        Option.some as parsed:
                            expected.has_accepted = true
                            expected.accepted = parsed.value
                        Option.none:
                            expected.release()
                            return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "expected turn.accepted must be a boolean")
                let code_field = unsafe: read(item).get("code")
                if code_field != null:
                    match unsafe: read(code_field).as_string():
                        Option.some as parsed:
                            expected.has_code = true
                            expected.code.release()
                            expected.code = string.String.from_str(parsed.value)
                        Option.none:
                            expected.release()
                            return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "expected turn.code must be a string")
                let out_field = unsafe: read(item).get("outcome")
                if out_field != null:
                    match unsafe: read(out_field).as_string():
                        Option.some as parsed:
                            expected.has_outcome = true
                            expected.outcome.release()
                            expected.outcome = string.String.from_str(parsed.value)
                        Option.none:
                            expected.release()
                            return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "expected turn.outcome must be a string")
                let state_field = unsafe: read(item).get("state")
                if state_field != null:
                    if not unsafe: read(state_field).is_object():
                        expected.release()
                        return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "expected turn.state must be an object")
                    expected.has_state = true
                    expected.state.release()
                    expected.state = unsafe: read(state_field).clone()
                spec.turns.push(expected)
                turn_index += 1
    let metrics_field = unsafe: read(root).get("expected_metrics")
    if metrics_field != null:
        if not unsafe: read(metrics_field).is_object():
            return doc_util.fail[ScenarioSpec]("BOBA_DOCUMENT_TYPE", "expected_metrics must be an object")
        spec.has_expected_metrics = true
        spec.expected_metrics.release()
        spec.expected_metrics = unsafe: read(metrics_field).clone()
    completed = true
    return Result[ScenarioSpec, errors.RuntimeError].success(value = spec)


public function load_scenarios(project: ref[project_mod.Project]) -> Result[vec.Vec[LoadedScenario], errors.RuntimeError]:
    var files = try project_mod.collect_content_files(ref_of(project), ".scenario.json")
    defer: project_mod.release_content_files(ref_of(files))
    var result = vec.Vec[LoadedScenario].create()
    var completed = false
    defer:
        if not completed:
            var index: ptr_uint = 0
            while index < result.len():
                let item = result.get(index) else:
                    break
                unsafe: read(item).release()
                index += 1
            result.release()
    var index: ptr_uint = 0
    while index < files.len():
        let file_ptr = files.get(index) else:
            break
        let file = unsafe: read(file_ptr)
        var content = fs.read_text(file.abs_path.as_str()) else as failure:
            failure.release()
            return doc_util.fail[vec.Vec[LoadedScenario]]("BOBA_IO", "cannot read scenario document")
        defer: content.release()
        if content.len() > json.MAX_JSON_BYTES:
            return doc_util.fail[vec.Vec[LoadedScenario]]("BOBA_QUOTA", "scenario document exceeds size limit")
        var hash_value = io_util.sha256_text(content.as_str())
        var root = json.parse_json(content.as_str()) else as failure:
            hash_value.release()
            return Result[vec.Vec[LoadedScenario], errors.RuntimeError].failure(error = errors.RuntimeError(
                code = failure.code,
                message = failure.message,
            ))
        defer: root.release()
        var spec = parse_scenario(ptr_of(root)) else as failure:
            hash_value.release()
            return Result[vec.Vec[LoadedScenario], errors.RuntimeError].failure(error = failure)
        var duplicate = false
        var check: ptr_uint = 0
        while check < result.len():
            let existing = result.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(spec.id.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            spec.release()
            hash_value.release()
            return doc_util.fail[vec.Vec[LoadedScenario]]("BOBA_DUPLICATE_ID", "duplicate scenario id")
        var copied_rel = try project_mod.sanitize_relative_path(file.rel_path.as_str())
        result.push(LoadedScenario(
            id = string.String.from_str(spec.id.as_str()),
            rel_path = copied_rel,
            abs_path = string.String.from_str(file.abs_path.as_str()),
            content_hash = hash_value,
            spec = spec,
        ))
        index += 1
    completed = true
    return Result[vec.Vec[LoadedScenario], errors.RuntimeError].success(value = result)


public function find_loaded_scenario(scenarios: vec.Vec[LoadedScenario], id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < scenarios.len():
        let item = scenarios.get(index) else:
            break
        if unsafe: read(item).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function make_simulation_request(
    project: ref[project_mod.Project],
    scene_json: ptr[json.JsonValue]?,
    start_snapshot: ptr[json.JsonValue]?,
    resource_snapshot: ptr[json.JsonValue]?,
    resource_fingerprint: str,
    actions: ref[vec.Vec[ScenarioAction]],
    start_index: ptr_uint,
    seed: long,
    tick_limit: long,
) -> json.JsonValue:
    var request = json.make_object()
    request.set_string("protocol", "boba.runner.v1")
    request.set_string("op", "simulate")
    request.set("schema", project.descriptor_root.clone())
    request.set_string("expected_schema_fingerprint", project.schema_fingerprint.as_str())
    request.set_string("expected_runner_fingerprint", project.runner_fingerprint.as_str())
    if resource_snapshot != null and project.schema.resources.len() > 0:
        request.set("resources", unsafe: read(resource_snapshot).clone())
        request.set_string("expected_resources_fingerprint", resource_fingerprint)
    if start_snapshot != null:
        request.set("start_snapshot", unsafe: read(start_snapshot).clone())
    else if scene_json != null:
        request.set("scene", unsafe: read(scene_json).clone())
    var arr = json.make_array()
    var index = start_index
    while index < actions.len():
        let action_ptr = actions.get(index) else:
            break
        var obj = json.make_object()
        obj.set_string("action", unsafe: read(action_ptr).action.as_str())
        arr.push(obj)
        index += 1
    request.set("actions", arr)
    request.set_int("seed", seed)
    request.set_int("tick_limit", tick_limit)
    request.set_bool("capture_snapshots", true)
    return request


public function make_validate_request(
    project: ref[project_mod.Project],
    scene_json: ptr[json.JsonValue],
    resource_snapshot: ptr[json.JsonValue]?,
    resource_fingerprint: str,
) -> json.JsonValue:
    var request = json.make_object()
    request.set_string("protocol", "boba.runner.v1")
    request.set_string("op", "validate")
    request.set("schema", project.descriptor_root.clone())
    request.set_string("expected_schema_fingerprint", project.schema_fingerprint.as_str())
    request.set_string("expected_runner_fingerprint", project.runner_fingerprint.as_str())
    if resource_snapshot != null and project.schema.resources.len() > 0:
        request.set("resources", unsafe: read(resource_snapshot).clone())
        request.set_string("expected_resources_fingerprint", resource_fingerprint)
    request.set("scene", unsafe: read(scene_json).clone())
    return request


function json_scalar_equal(left: ptr[json.JsonValue], right: ptr[json.JsonValue]) -> bool:
    let l = unsafe: read(left)
    let r = unsafe: read(right)
    if l.kind != r.kind:
        return false
    match l.kind:
        json.JsonKind.null_:
            return true
        json.JsonKind.bool_:
            return l.bool_value == r.bool_value
        json.JsonKind.int_:
            return l.int_value == r.int_value
        json.JsonKind.float_:
            var diff = l.float_value - r.float_value
            if diff < 0.0:
                diff = -diff
            return diff < 0.000001
        json.JsonKind.string_:
            return l.string_value.as_str().equal(r.string_value.as_str())
        json.JsonKind.array_:
            if l.array_values.len() != r.array_values.len():
                return false
            var index: ptr_uint = 0
            while index < l.array_values.len():
                let lp = l.array_values.get(index) else:
                    return false
                let rp = r.array_values.get(index) else:
                    return false
                if not json_scalar_equal(lp, rp):
                    return false
                index += 1
            return true
        json.JsonKind.object_:
            if l.object_entries.len() != r.object_entries.len():
                return false
            var index: ptr_uint = 0
            while index < l.object_entries.len():
                let lp = l.object_entries.get(index) else:
                    return false
                let key_text = unsafe: read(lp).key.as_str()
                let rp = r.get(key_text) else:
                    return false
                if not json_scalar_equal(unsafe: ptr_of(read(lp).value), rp):
                    return false
                index += 1
            return true
    return false


function json_subset_matches(actual: ptr[json.JsonValue], expected: ptr[json.JsonValue]) -> bool:
    if not unsafe: read(expected).is_object():
        if not unsafe: read(actual).is_object():
            return json_scalar_equal(actual, expected)
        return false
    if not unsafe: read(actual).is_object():
        return false
    var index: ptr_uint = 0
    while index < unsafe: read(expected).object_len():
        let entry_ptr = unsafe: read(expected).object_entries.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let key_text = entry.key.as_str()
        let actual_field = unsafe: read(actual).get(key_text) else:
            return false
        if not json_subset_matches(actual_field, unsafe: ptr_of(read(entry_ptr).value)):
            return false
        index += 1
    return true


function find_node_in_snapshot(actual_snapshot: ptr[json.JsonValue], node_id: str) -> ptr[json.JsonValue]?:
    let nodes_opt = unsafe: read(actual_snapshot).get_array("nodes")
    match nodes_opt:
        Option.none:
            return null
        Option.some as nodes_payload:
            let nodes = nodes_payload.value
            var index: ptr_uint = 0
            while index < unsafe: read(nodes).array_len():
                let node_ptr = unsafe: read(nodes).array_get(index) else:
                    return null
                match unsafe: read(node_ptr).get_string("id"):
                    Option.some as id_value:
                        if id_value.value.equal(node_id):
                            return node_ptr
                    Option.none:
                        pass
                index += 1
    return null


function find_component_in_snapshot(node_ptr: ptr[json.JsonValue], type_id: str) -> ptr[json.JsonValue]?:
    let comps_opt = unsafe: read(node_ptr).get_array("components")
    match comps_opt:
        Option.none:
            return null
        Option.some as comps_payload:
            let comps = comps_payload.value
            var index: ptr_uint = 0
            while index < unsafe: read(comps).array_len():
                let comp_ptr = unsafe: read(comps).array_get(index) else:
                    return null
                match unsafe: read(comp_ptr).get_string("type"):
                    Option.some as type_value:
                        if type_value.value.equal(type_id):
                            return comp_ptr
                    Option.none:
                        pass
                index += 1
    return null


function state_expectation_matches(actual_snapshot: ptr[json.JsonValue], expected_state: ptr[json.JsonValue]) -> bool:
    if not unsafe: read(expected_state).is_object():
        return false
    var node_index: ptr_uint = 0
    while node_index < unsafe: read(expected_state).object_len():
        let node_entry = unsafe: read(expected_state).object_entries.get(node_index) else:
            return false
        let node_id = unsafe: read(node_entry).key.as_str()
        let actual_node = find_node_in_snapshot(actual_snapshot, node_id) else:
            return false
        let expected_components = unsafe: ptr_of(read(node_entry).value)
        if not unsafe: read(expected_components).is_object():
            return false
        var comp_index: ptr_uint = 0
        while comp_index < unsafe: read(expected_components).object_len():
            let comp_entry = unsafe: read(expected_components).object_entries.get(comp_index) else:
                return false
            let type_id = unsafe: read(comp_entry).key.as_str()
            let actual_comp = find_component_in_snapshot(actual_node, type_id) else:
                return false
            let expected_fields = unsafe: ptr_of(read(comp_entry).value)
            let actual_fields_opt = unsafe: read(actual_comp).get_object("fields")
            match actual_fields_opt:
                Option.none:
                    return false
                Option.some as actual_fields:
                    if not json_subset_matches(actual_fields.value, expected_fields):
                        return false
            comp_index += 1
        node_index += 1
    return true


function add_diagnostic(
    diagnostics: ref[json.JsonValue],
    code: str,
    message: str,
    action_index: long,
    turn_number: long,
    expected: ptr[json.JsonValue]?,
    actual: ptr[json.JsonValue]?,
) -> void:
    var diag = json.make_object()
    diag.set_string("code", code)
    diag.set_string("message", message)
    diag.set_int("action_index", action_index)
    diag.set_int("turn", turn_number)
    if expected != null:
        diag.set("expected", unsafe: read(expected).clone())
    if actual != null:
        diag.set("actual", unsafe: read(actual).clone())
    diagnostics.push(diag)


function turn_state_ptr(turn_ptr: ptr[json.JsonValue]) -> Option[ptr[json.JsonValue]]:
    let state_field = unsafe: read(turn_ptr).get("state") else:
        return Option[ptr[json.JsonValue]].none()
    return Option[ptr[json.JsonValue]].some(value = state_field)


public function compute_target_fingerprint(
    project: ref[project_mod.Project],
    scene_content_hash: str,
    draft_transaction: str,
    draft_version: long,
    scenario_hash: str,
    resource_fingerprint: str = "",
) -> string.String:
    var combined = string.String.create()
    defer: combined.release()
    combined.append(project.schema_fingerprint.as_str())
    combined.push_byte(124)
    combined.append(project.runner_fingerprint.as_str())
    combined.push_byte(124)
    combined.append(scene_content_hash)
    combined.push_byte(124)
    combined.append(draft_transaction)
    combined.push_byte(124)
    fmt_mod.append_long(ref_of(combined), draft_version)
    combined.push_byte(124)
    combined.append(scenario_hash)
    if resource_fingerprint.len > 0:
        combined.push_byte(124)
        combined.append(resource_fingerprint)
    return io_util.sha256_text(combined.as_str())


function scenario_assertions_identity(scenario: ref[ScenarioSpec]) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_bool("has_outcome", scenario.has_outcome)
    obj.set_string("outcome", scenario.outcome.as_str())
    var turns = json.make_array()
    var ti: ptr_uint = 0
    while ti < scenario.turns.len():
        let tp = scenario.turns.get(ti) else:
            break
        let turn = unsafe: read(tp)
        var tobj = json.make_object()
        tobj.set_bool("has_turn", turn.has_turn)
        tobj.set_int("turn", turn.turn)
        tobj.set_bool("has_accepted", turn.has_accepted)
        tobj.set_bool("accepted", turn.accepted)
        tobj.set_bool("has_code", turn.has_code)
        tobj.set_string("code", turn.code.as_str())
        tobj.set_bool("has_outcome", turn.has_outcome)
        tobj.set_string("outcome", turn.outcome.as_str())
        tobj.set_bool("has_state", turn.has_state)
        tobj.set("state", turn.state.clone())
        turns.push(tobj)
        ti += 1
    obj.set("turns", turns)
    obj.set_bool("has_expected_metrics", scenario.has_expected_metrics)
    obj.set("expected_metrics", scenario.expected_metrics.clone())
    return obj


public function scenario_identity_json(scenario: ref[ScenarioSpec]) -> json.JsonValue:
    var identity = json.make_object()
    identity.set_string("scene", scenario.scene.as_str())
    identity.set_int("seed", scenario.seed)
    identity.set_int("tick_limit", scenario.tick_limit)
    var actions = json.make_array()
    var ai: ptr_uint = 0
    while ai < scenario.actions.len():
        let ap = scenario.actions.get(ai) else:
            break
        actions.push_string(unsafe: read(ap).action.as_str())
        ai += 1
    identity.set("actions", actions)
    var assertion_obj = scenario_assertions_identity(scenario)
    var assertion_rendered = json.render_json(assertion_obj)
    defer: assertion_rendered.release()
    var assertions_hash = io_util.sha256_text(assertion_rendered.as_str())
    defer: assertions_hash.release()
    identity.set_string("assertions_hash", assertions_hash.as_str())
    assertion_obj.release()
    return identity


public function evaluate_scenario(
    project: ref[project_mod.Project],
    scenario: ref[ScenarioSpec],
    scene_doc: ptr[scene_mod.SceneSpec],
    scene_content_hash: str,
    revision: str,
    draft_transaction: str,
    draft_version: long,
    scenario_hash: str,
    resource_snapshot: json.JsonValue,
    resource_fingerprint: str,
) -> Result[ScenarioReport, errors.RuntimeError]:
    var scene_json = scene_mod.scene_to_json(unsafe: read(scene_doc))
    defer: scene_json.release()
    var request = make_simulation_request(
        ref_of(project),
        ptr_of(scene_json),
        null,
        ptr_of(resource_snapshot),
        resource_fingerprint,
        ref_of(scenario.actions),
        0,
        scenario.seed,
        scenario.tick_limit,
    )
    var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
        return Result[ScenarioReport, errors.RuntimeError].failure(error = failure)
    defer: response.release()
    var outcome = string.String.create()
    match unsafe: read(ptr_of(response)).get_string("outcome"):
        Option.some as value:
            outcome.append(value.value)
        Option.none:
            outcome.append("unknown")
    defer: outcome.release()
    let turns_array = unsafe: read(ptr_of(response)).get_array("turns") else:
        return doc_util.fail[ScenarioReport]("BOBA_RUNNER_FAILED", "runner response lacks turns")
    let final_state_ptr = unsafe: read(ptr_of(response)).get_object("final_state") else:
        return doc_util.fail[ScenarioReport]("BOBA_RUNNER_FAILED", "runner response lacks final_state")
    var final_state_value = unsafe: read(final_state_ptr).clone()
    defer: final_state_value.release()
    let events_opt = unsafe: read(ptr_of(response)).get_array("events")
    let metrics_opt = unsafe: read(ptr_of(response)).get_object("metrics")
    let rules_opt = unsafe: read(ptr_of(response)).get_string("rules_version")
    var diagnostics = json.make_array()
    defer: diagnostics.release()
    var total_assertions = 0
    var failed_assertions = 0
    var has_divergence = false
    var divergent_action: long = -1
    var divergent_turn: long = -1
    if scenario.has_outcome:
        total_assertions += 1
        if not outcome.as_str().equal(scenario.outcome.as_str()):
            failed_assertions += 1
            var expected_out = json.make_string_copy(scenario.outcome.as_str())
            defer: expected_out.release()
            var actual_out = json.make_string_copy(outcome.as_str())
            defer: actual_out.release()
            add_diagnostic(
                ref_of(diagnostics),
                "BOBA_SCENARIO_ASSERTION",
                "scenario outcome did not match",
                0,
                0,
                ptr_of(expected_out),
                ptr_of(actual_out),
            )
            if not has_divergence:
                has_divergence = true
                divergent_action = 0
                divergent_turn = 0
    var turn_index: ptr_uint = 0
    while turn_index < scenario.turns.len():
        let expected_ptr = scenario.turns.get(turn_index) else:
            break
        let expected = unsafe: read(expected_ptr)
        total_assertions += 1
        var stage_failed = false
        if turn_index >= unsafe: read(turns_array).array_len():
            failed_assertions += 1
            add_diagnostic(
                ref_of(diagnostics),
                "BOBA_SCENARIO_ASSERTION",
                "expected turn entry is missing from runner result",
                long<-turn_index + 1,
                0,
                null,
                null,
            )
            if not has_divergence:
                has_divergence = true
                divergent_action = long<-turn_index + 1
                divergent_turn = expected.turn
            turn_index += 1
            continue
        let actual_ptr = unsafe: read(turns_array).array_get(turn_index) else:
            break
        var actual_turn_number: long = 0
        match unsafe: read(actual_ptr).get_int("turn"):
            Option.some as tv:
                actual_turn_number = tv.value
            Option.none:
                pass
        if expected.has_turn:
            let actual_opt = unsafe: read(actual_ptr).get_int("turn")
            match actual_opt:
                Option.some as actual_val:
                    if actual_val.value != expected.turn:
                        stage_failed = true
                        var exp_val = json.make_int(expected.turn)
                        defer: exp_val.release()
                        var act_val = json.make_int(actual_val.value)
                        defer: act_val.release()
                        add_diagnostic(
                            ref_of(diagnostics),
                            "BOBA_SCENARIO_ASSERTION",
                            "turn number did not match",
                            long<-turn_index + 1,
                            actual_val.value,
                            ptr_of(exp_val),
                            ptr_of(act_val),
                        )
                Option.none:
                    stage_failed = true
        if expected.has_accepted:
            match unsafe: read(actual_ptr).get_bool("accepted"):
                Option.some as actual_val:
                    if actual_val.value != expected.accepted:
                        stage_failed = true
                        var exp_val = json.make_bool(expected.accepted)
                        defer: exp_val.release()
                        var act_val = json.make_bool(actual_val.value)
                        defer: act_val.release()
                        add_diagnostic(
                            ref_of(diagnostics),
                            "BOBA_SCENARIO_ASSERTION",
                            "accepted flag did not match",
                            long<-turn_index + 1,
                            actual_turn_number,
                            ptr_of(exp_val),
                            ptr_of(act_val),
                        )
                Option.none:
                    stage_failed = true
        if expected.has_code:
            let code_opt = unsafe: read(actual_ptr).get_string("code")
            match code_opt:
                Option.some as actual_val:
                    if not actual_val.value.equal(expected.code.as_str()):
                        stage_failed = true
                        var exp_val = json.make_string_copy(expected.code.as_str())
                        defer: exp_val.release()
                        var act_val = json.make_string_copy(actual_val.value)
                        defer: act_val.release()
                        add_diagnostic(
                            ref_of(diagnostics),
                            "BOBA_SCENARIO_ASSERTION",
                            "rejection code did not match",
                            long<-turn_index + 1,
                            actual_turn_number,
                            ptr_of(exp_val),
                            ptr_of(act_val),
                        )
                Option.none:
                    stage_failed = true
        if expected.has_outcome:
            let outcome_opt = unsafe: read(actual_ptr).get_string("outcome")
            match outcome_opt:
                Option.some as actual_val:
                    if not actual_val.value.equal(expected.outcome.as_str()):
                        stage_failed = true
                        var exp_val = json.make_string_copy(expected.outcome.as_str())
                        defer: exp_val.release()
                        var act_val = json.make_string_copy(actual_val.value)
                        defer: act_val.release()
                        add_diagnostic(
                            ref_of(diagnostics),
                            "BOBA_SCENARIO_ASSERTION",
                            "turn outcome did not match",
                            long<-turn_index + 1,
                            actual_turn_number,
                            ptr_of(exp_val),
                            ptr_of(act_val),
                        )
                Option.none:
                    stage_failed = true
        if expected.has_state:
            let state_ptr_opt = turn_state_ptr(actual_ptr)
            match state_ptr_opt:
                Option.some as state_ptr:
                    if not state_expectation_matches(state_ptr.value, ptr_of(expected.state)):
                        stage_failed = true
                        add_diagnostic(
                            ref_of(diagnostics),
                            "BOBA_SCENARIO_ASSERTION",
                            "state expectation did not match",
                            long<-turn_index + 1,
                            actual_turn_number,
                            ptr_of(expected.state),
                            state_ptr.value,
                        )
                Option.none:
                    stage_failed = true
        if stage_failed:
            failed_assertions += 1
            if not has_divergence:
                has_divergence = true
                divergent_action = long<-turn_index + 1
                divergent_turn = actual_turn_number
        turn_index += 1
    if scenario.has_expected_metrics:
        total_assertions += 1
        match metrics_opt:
            Option.some as metrics_payload:
                if not json_subset_matches(metrics_payload.value, ptr_of(scenario.expected_metrics)):
                    failed_assertions += 1
                    add_diagnostic(
                        ref_of(diagnostics),
                        "BOBA_SCENARIO_ASSERTION",
                        "expected metrics did not match",
                        0,
                        0,
                        ptr_of(scenario.expected_metrics),
                        metrics_payload.value,
                    )
                    if not has_divergence:
                        has_divergence = true
                        divergent_action = 0
                        divergent_turn = 0
            Option.none:
                failed_assertions += 1
    # Snapshot replay check after the first action in a fresh World.
    var snapshot_replay = json.make_object()
    if scenario.actions.len() >= 1 and unsafe: read(turns_array).array_len() >= 1:
        let first_turn_opt = unsafe: read(turns_array).array_get(0)
        if first_turn_opt != null:
            let first_turn = first_turn_opt
            let state_opt = turn_state_ptr(first_turn)
            match state_opt:
                Option.some as snapshot_state:
                    var replay_request = make_simulation_request(
                        ref_of(project),
                        null,
                        snapshot_state.value,
                        ptr_of(resource_snapshot),
                        resource_fingerprint,
                        ref_of(scenario.actions),
                        1,
                        scenario.seed,
                        scenario.tick_limit,
                    )
                    match runner_client.invoke_runner(ref_of(project), replay_request):
                        Result.success as replay_payload:
                            var replay_response = replay_payload.value
                            defer: replay_response.release()
                            let replay_final_opt = unsafe: read(ptr_of(replay_response)).get_object("final_state")
                            var matched = false
                            match replay_final_opt:
                                Option.some as replay_final:
                                    var original_text = json.render_json(final_state_value)
                                    defer: original_text.release()
                                    var replay_text = json.render_json(unsafe: read(replay_final.value))
                                    defer: replay_text.release()
                                    matched = original_text.as_str().equal(replay_text.as_str())
                                Option.none:
                                    matched = false
                            snapshot_replay.set_int("after_action", 1)
                            snapshot_replay.set_bool("matched", matched)
                            if not matched:
                                add_diagnostic(
                                    ref_of(diagnostics),
                                    "BOBA_SNAPSHOT_REPLAY",
                                    "snapshot replay final logical state differed",
                                    0,
                                    0,
                                    null,
                                    null,
                                )
                        Result.failure as failure:
                            return Result[ScenarioReport, errors.RuntimeError].failure(error = failure.error)
                Option.none:
                    snapshot_replay.set_int("after_action", 1)
                    snapshot_replay.set_bool("matched", false)
    else:
        snapshot_replay.set_null("after_action")
        snapshot_replay.set_bool("matched", true)
    var passed = failed_assertions == 0 and diagnostics.array_len() == 0
    var report = json.make_object()
    report.set_string("format", "boba.report.v1")
    report.set_string("scenario", scenario.id.as_str())
    report.set_string("scene", scenario.scene.as_str())
    report.set("scenario_identity", scenario_identity_json(ref_of(scenario)))
    report.set_string("revision", revision)
    report.set_string("draft_transaction", draft_transaction)
    report.set_int("draft_version", draft_version)
    report.set_string("scenario_hash", scenario_hash)
    report.set_string("schema_fingerprint", project.schema_fingerprint.as_str())
    report.set_string("runner_fingerprint", project.runner_fingerprint.as_str())
    var effective_resource_fp = ""
    if project.schema.resources.len() > 0:
        effective_resource_fp = resource_fingerprint
    if effective_resource_fp.len > 0:
        report.set_string("resources_fingerprint", effective_resource_fp)
    var target_fp = compute_target_fingerprint(
        ref_of(project),
        scene_content_hash,
        draft_transaction,
        draft_version,
        scenario_hash,
        effective_resource_fp,
    )
    report.set_string("target_fingerprint", target_fp.as_str())
    report.set_bool("passed", passed)
    report.set_string("outcome", outcome.as_str())
    report.set("final_state", final_state_value.clone())
    report.set("turns", unsafe: read(turns_array).clone())
    match events_opt:
        Option.some as events_payload:
            report.set("events", unsafe: read(events_payload.value).clone())
        Option.none:
            var empty_events = json.make_array()
            report.set("events", empty_events)
    match metrics_opt:
        Option.some as metrics_payload:
            report.set("metrics", unsafe: read(metrics_payload.value).clone())
        Option.none:
            report.set("metrics", json.make_object())
    var assertions_obj = json.make_object()
    assertions_obj.set_int("total", long<-total_assertions)
    assertions_obj.set_int("passed", long<-(total_assertions - failed_assertions))
    assertions_obj.set_int("failed", long<-failed_assertions)
    report.set("assertions", assertions_obj)
    report.set("diagnostics", diagnostics.clone())
    if has_divergence:
        report.set_int("first_divergent_action", divergent_action)
        report.set_int("first_divergent_turn", divergent_turn)
        var minimal = json.make_array()
        var limit = scenario.actions.len()
        if divergent_action > 0:
            limit = ptr_uint<-divergent_action
        if limit > scenario.actions.len():
            limit = scenario.actions.len()
        var mindex: ptr_uint = 0
        while mindex < limit:
            let ap = scenario.actions.get(mindex) else:
                break
            minimal.push_string(unsafe: read(ap).action.as_str())
            mindex += 1
        report.set("minimal_failing_actions", minimal)
    else:
        report.set_null("first_divergent_action")
        report.set_null("first_divergent_turn")
        report.set_null("minimal_failing_actions")
    report.set("snapshot_replay", snapshot_replay)
    var replay_obj = json.make_object()
    replay_obj.set_int("seed", scenario.seed)
    replay_obj.set_int("tick_limit", scenario.tick_limit)
    var replay_actions = json.make_array()
    var aindex: ptr_uint = 0
    while aindex < scenario.actions.len():
        let ap = scenario.actions.get(aindex) else:
            break
        replay_actions.push_string(unsafe: read(ap).action.as_str())
        aindex += 1
    replay_obj.set("actions", replay_actions)
    replay_obj.set_string("revision", revision)
    replay_obj.set_string("draft_transaction", draft_transaction)
    replay_obj.set_int("draft_version", draft_version)
    replay_obj.set_string("scene_hash", scene_content_hash)
    replay_obj.set_string("scenario_hash", scenario_hash)
    replay_obj.set_string("schema_fingerprint", project.schema_fingerprint.as_str())
    replay_obj.set_string("runner_fingerprint", project.runner_fingerprint.as_str())
    if effective_resource_fp.len > 0:
        replay_obj.set_string("resources_fingerprint", effective_resource_fp)
    match rules_opt:
        Option.some as rules_value:
            replay_obj.set_string("rules_version", rules_value.value)
        Option.none:
            replay_obj.set_string("rules_version", "")
    report.set("replay", replay_obj)
    return Result[ScenarioReport, errors.RuntimeError].success(value = ScenarioReport(
        report = report,
        target_fingerprint = target_fp,
        passed = passed,
    ))
