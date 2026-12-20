## Workshop headless trusted runner. Speaks boba.runner.v1 over --request FILE.

import std.fs as fs
import std.stdio as io
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.events as events_mod
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.world as world_mod
import workshop.generated_adapter as adapter
import workshop.rules as rules


function base_response(ok: bool) -> json.JsonValue:
    var response = json.make_object()
    response.set_string("protocol", "boba.runner.v1")
    response.set_bool("ok", ok)
    response.set_string("build_identity", adapter.runner_fingerprint())
    response.set_string("schema_fingerprint", adapter.schema_fingerprint())
    return response


function diagnostic_object(code: str, message: str) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("code", code)
    obj.set_string("message", message)
    return obj


function error_response(code: str, message: str) -> json.JsonValue:
    var response = base_response(false)
    var diagnostics = json.make_array()
    diagnostics.push(diagnostic_object(code, message))
    response.set("diagnostics", diagnostics)
    return response


function create_world(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
    seed: long,
) -> Result[world_mod.World, errors.RuntimeError]:
    let snapshot_field = unsafe: read(root).get("start_snapshot")
    if snapshot_field != null:
        if not unsafe: read(snapshot_field).is_object():
            return Result[world_mod.World, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_RUNNER_REQUEST", "start_snapshot must be an object"),
            )
        var snapshot = world_mod.snapshot_from_json(snapshot_field, registry) else as failure:
            return Result[world_mod.World, errors.RuntimeError].failure(error = failure)
        var restored = world_mod.restore_world_from_snapshot(snapshot, registry) else as failure:
            snapshot.release()
            return Result[world_mod.World, errors.RuntimeError].failure(error = failure)
        snapshot.release()
        return Result[world_mod.World, errors.RuntimeError].success(value = restored)
    let scene_field = unsafe: read(root).get("scene") else:
        return Result[world_mod.World, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_RUNNER_REQUEST", "request requires scene or start_snapshot"),
        )
    if not unsafe: read(scene_field).is_object():
        return Result[world_mod.World, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_RUNNER_REQUEST", "scene must be an object"),
        )
    var doc = scene_mod.parse_scene_document(scene_field, registry) else as failure:
        return Result[world_mod.World, errors.RuntimeError].failure(error = failure)
    var world = world_mod.World.create(registry)
    world.seed_rng(ulong<-seed)
    match world.instantiate_scene(doc):
        Result.success:
            doc.release()
            return Result[world_mod.World, errors.RuntimeError].success(value = world)
        Result.failure as failure:
            var err = failure.error
            doc.release()
            world.release()
            return Result[world_mod.World, errors.RuntimeError].failure(error = err)


function action_id_at(actions: ptr[json.JsonValue], index: ptr_uint) -> Result[string.String, errors.RuntimeError]:
    let item = unsafe: read(actions).array_get(index) else:
        return Result[string.String, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_RUNNER_REQUEST", "missing action entry"),
        )
    match unsafe: read(item).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            pass
    if unsafe: read(item).is_object():
        match unsafe: read(item).get_string("action"):
            Option.some as parsed:
                return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
            Option.none:
                pass
    return Result[string.String, errors.RuntimeError].failure(
        error = errors.make_runtime_error("BOBA_RUNNER_REQUEST", "action entry requires an action string"),
    )


function handle_simulate(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> json.JsonValue:
    let seed_value = match unsafe: read(root).get_int("seed"):
        Option.some as s: s.value
        Option.none: 0
    let tick_limit = match unsafe: read(root).get_int("tick_limit"):
        Option.some as t: t.value
        Option.none: 100
    var capture_snapshots = true
    match unsafe: read(root).get_bool("capture_snapshots"):
        Option.some as c:
            capture_snapshots = c.value
        Option.none:
            pass
    let actions = unsafe: read(root).get_array("actions") else:
        return error_response("BOBA_RUNNER_REQUEST", "actions array is required")
    var world = create_world(root, registry, seed_value) else as failure:
        var response = error_response(failure.code.as_str(), failure.message.as_str())
        failure.release()
        return response
    defer: world.release()
    var turns = json.make_array()
    var accepted_count: long = 0
    var rejected_count: long = 0
    let action_count = unsafe: read(actions).array_len()
    var index: ptr_uint = 0
    while index < action_count:
        var action_id = action_id_at(actions, index) else as failure:
            var response = error_response(failure.code.as_str(), failure.message.as_str())
            failure.release()
            return response
        defer: action_id.release()
        var accepted = false
        var code_text = string.String.create()
        defer: code_text.release()
        var message_text = string.String.create()
        defer: message_text.release()
        if world.tick >= tick_limit:
            code_text.append("BOBA_TICK_LIMIT")
            message_text.append("tick limit reached")
            rejected_count += 1
        else:
            let old_tick = world.tick
            world.set_tick(old_tick + 1)
            var action_outcome = rules.apply_action(ref_of(world), action_id.as_str())
            if action_outcome.accepted:
                accepted = true
                accepted_count += 1
            else:
                world.set_tick(old_tick)
                rejected_count += 1
                code_text.append(action_outcome.code.as_str())
                message_text.append(action_outcome.message.as_str())
            action_outcome.release()
        var turn_obj = json.make_object()
        turn_obj.set_int("turn", world.tick)
        turn_obj.set_int("action_index", long<-index + 1)
        turn_obj.set_string("action", action_id.as_str())
        turn_obj.set_bool("accepted", accepted)
        turn_obj.set_string("code", code_text.as_str())
        turn_obj.set_string("message", message_text.as_str())
        turn_obj.set_string("outcome", rules.outcome_for(ref_of(world)))
        if capture_snapshots:
            var snapshot = world.snapshot()
            var snapshot_json = world_mod.snapshot_to_json(snapshot)
            snapshot.release()
            turn_obj.set("state", snapshot_json)
        turns.push(turn_obj)
        index += 1
    var final_snapshot = world.snapshot()
    var final_state = world_mod.snapshot_to_json(final_snapshot)
    final_snapshot.release()
    var response = base_response(true)
    response.set_string("outcome", rules.outcome_for(ref_of(world)))
    response.set("final_state", final_state)
    response.set("turns", turns)
    response.set("events", events_mod.trace_log_to_json(world.trace))
    var metrics = json.make_object()
    metrics.set_int("actions", long<-action_count)
    metrics.set_int("accepted", accepted_count)
    metrics.set_int("rejected", rejected_count)
    metrics.set_int("turns", world.tick)
    response.set("metrics", metrics)
    response.set_string("rules_version", rules.rules_version())
    return response


function handle_validate(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> json.JsonValue:
    var world = create_world(root, registry, 0) else as failure:
        var response = error_response(failure.code.as_str(), failure.message.as_str())
        failure.release()
        return response
    defer: world.release()
    var report = rules.validate_world(ref_of(world))
    defer: report.release()
    var response = base_response(true)
    response.set_bool("valid", report.valid)
    var diagnostics = json.make_array()
    if not report.valid:
        diagnostics.push(diagnostic_object(report.code.as_str(), report.message.as_str()))
    response.set("diagnostics", diagnostics)
    response.set_string("rules_version", rules.rules_version())
    return response


function handle_legal_actions(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> json.JsonValue:
    let seed_value = match unsafe: read(root).get_int("seed"):
        Option.some as s: s.value
        Option.none: 0
    var world = create_world(root, registry, seed_value) else as failure:
        var response = error_response(failure.code.as_str(), failure.message.as_str())
        failure.release()
        return response
    defer: world.release()
    var actions = rules.legal_action_ids(ref_of(world))
    defer:
        var release_index: ptr_uint = 0
        while release_index < actions.len():
            let item = actions.get(release_index) else:
                break
            unsafe: read(item).release()
            release_index += 1
        actions.release()
    var actions_json = json.make_array()
    var index: ptr_uint = 0
    while index < actions.len():
        let item = actions.get(index) else:
            break
        actions_json.push_string(unsafe: read(item).as_str())
        index += 1
    var response = base_response(true)
    response.set("legal_actions", actions_json)
    response.set_string("outcome", rules.outcome_for(ref_of(world)))
    response.set_string("rules_version", rules.rules_version())
    return response


function handle_request(root: ptr[json.JsonValue]) -> json.JsonValue:
    if not unsafe: read(root).is_object():
        return error_response("BOBA_RUNNER_REQUEST", "request must be a JSON object")
    match unsafe: read(root).get_string("protocol"):
        Option.some as protocol_value:
            if not protocol_value.value.equal("boba.runner.v1"):
                return error_response("BOBA_RUNNER_PROTOCOL", "unsupported runner protocol")
        Option.none:
            return error_response("BOBA_RUNNER_PROTOCOL", "missing runner protocol")
    let op = unsafe: read(root).get_string("op") else:
        return error_response("BOBA_RUNNER_REQUEST", "missing op")
    let schema_ptr = unsafe: read(root).get_object("schema") else:
        return error_response("BOBA_RUNNER_REQUEST", "missing schema object")
    var registry = schema_mod.parse_descriptor(schema_ptr) else as failure:
        var response = error_response(failure.code.as_str(), failure.message.as_str())
        failure.release()
        return response
    defer: registry.release()
    match adapter.register_adapter(ref_of(registry)):
        Result.failure as failure:
            var response = error_response("BOBA_ADAPTER", failure.error.as_str())
            failure.error.release()
            return response
        Result.success:
            pass
    match unsafe: read(root).get_string("expected_schema_fingerprint"):
        Option.some as expected:
            if not expected.value.equal(adapter.schema_fingerprint()):
                return error_response("BOBA_RUNNER_MISMATCH", "schema fingerprint does not match the compiled adapter")
        Option.none:
            return error_response("BOBA_RUNNER_REQUEST", "missing expected_schema_fingerprint")
    match unsafe: read(root).get_string("expected_runner_fingerprint"):
        Option.some as expected:
            if not expected.value.equal(adapter.runner_fingerprint()):
                return error_response("BOBA_RUNNER_MISMATCH", "runner build identity is stale")
        Option.none:
            return error_response("BOBA_RUNNER_REQUEST", "missing expected_runner_fingerprint")
    if op.equal("simulate"):
        return handle_simulate(root, ptr_of(registry))
    if op.equal("validate"):
        return handle_validate(root, ptr_of(registry))
    if op.equal("legal_actions"):
        return handle_legal_actions(root, ptr_of(registry))
    return error_response("BOBA_RUNNER_OP", "unsupported runner operation")


function main(args: span[str]) -> int:
    if args.len >= 3:
        let command = unsafe: read(args.data + 1)
        if command.equal("--request"):
            let path = unsafe: read(args.data + 2)
            var content = fs.read_text(path) else as failure:
                failure.release()
                var response = error_response("BOBA_RUNNER_IO", "cannot read request file")
                var rendered = json.render_json_pretty(response)
                defer: rendered.release()
                io.print_line(rendered.as_str())
                response.release()
                return 2
            defer: content.release()
            var root = json.parse_json(content.as_str()) else as failure:
                var response = error_response(failure.code.as_str(), failure.message.as_str())
                failure.release()
                var rendered = json.render_json_pretty(response)
                defer: rendered.release()
                io.print_line(rendered.as_str())
                response.release()
                return 0
            defer: root.release()
            var response = handle_request(ptr_of(root))
            defer: response.release()
            var rendered = json.render_json_pretty(response)
            defer: rendered.release()
            rendered.push_byte(10)
            io.print(rendered.as_str())
            return 0
    if args.len >= 2:
        let command = unsafe: read(args.data + 1)
        if command.equal("--identity"):
            var response = base_response(true)
            var rendered = json.render_json_pretty(response)
            defer: rendered.release()
            io.print_line(rendered.as_str())
            response.release()
            return 0
    io.print_err_line("Usage: workshop --request FILE")
    return 2
