## Workshop headless trusted runner. Speaks boba.runner.v1 over --request FILE.

import std.fs as fs
import std.stdio as io
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.events as events_mod
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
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
    resources: ptr[resource_mod.ResourceCatalog],
) -> Result[world_mod.World, errors.RuntimeError]:
    var expected_fp = string.String.create()
    defer: expected_fp.release()
    match unsafe: read(root).get_string("expected_resources_fingerprint"):
        Option.some as expected:
            expected_fp.append(expected.value)
        Option.none:
            pass
    let snapshot_field = unsafe: read(root).get("start_snapshot")
    if snapshot_field != null:
        if not unsafe: read(snapshot_field).is_object():
            return Result[world_mod.World, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_RUNNER_REQUEST", "start_snapshot must be an object"),
            )
        match unsafe: read(snapshot_field).get_string("resources_fingerprint"):
            Option.some as snap_fp:
                if expected_fp.len > 0 and not snap_fp.value.equal(expected_fp.as_str()):
                    return Result[world_mod.World, errors.RuntimeError].failure(
                        error = errors.make_runtime_error(
                            "BOBA_STALE_RESOURCE_SNAPSHOT",
                            "start_snapshot was produced with different resource content; rerun from a fresh state",
                        ),
                    )
            Option.none:
                pass
        let snapshot_refs_ok = resource_mod.validate_snapshot_resource_references(
            snapshot_field, resources, registry,
        ) else as failure:
            return Result[world_mod.World, errors.RuntimeError].failure(error = failure)
        let _ = snapshot_refs_ok
        var snapshot = world_mod.snapshot_from_json(snapshot_field, registry) else as failure:
            return Result[world_mod.World, errors.RuntimeError].failure(error = failure)
        var restored = world_mod.restore_world_from_snapshot(snapshot, registry) else as failure:
            snapshot.release()
            return Result[world_mod.World, errors.RuntimeError].failure(error = failure)
        snapshot.release()
        match restored.attach_resource_catalog(resources):
            Result.success:
                pass
            Result.failure as failure:
                restored.release()
                return Result[world_mod.World, errors.RuntimeError].failure(error = failure.error)
        if expected_fp.len > 0:
            restored.set_resources_fingerprint(expected_fp.as_str())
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
    let scene_refs_ok = resource_mod.validate_scene_resource_references(
        doc, resources, registry,
    ) else as failure:
        doc.release()
        return Result[world_mod.World, errors.RuntimeError].failure(error = failure)
    let _ = scene_refs_ok
    var world = world_mod.World.create(registry)
    world.seed_rng(ulong<-seed)
    match world.attach_resource_catalog(resources):
        Result.success:
            pass
        Result.failure as failure:
            doc.release()
            world.release()
            return Result[world_mod.World, errors.RuntimeError].failure(error = failure.error)
    if expected_fp.len > 0:
        world.set_resources_fingerprint(expected_fp.as_str())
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
    resources: ptr[resource_mod.ResourceCatalog],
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
    var world = create_world(root, registry, seed_value, resources) else as failure:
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
    resources: ptr[resource_mod.ResourceCatalog],
) -> json.JsonValue:
    var world = create_world(root, registry, 0, resources) else as failure:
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
    resources: ptr[resource_mod.ResourceCatalog],
) -> json.JsonValue:
    let seed_value = match unsafe: read(root).get_int("seed"):
        Option.some as s: s.value
        Option.none: 0
    var world = create_world(root, registry, seed_value, resources) else as failure:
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
    var resources = resource_mod.ResourceCatalog.create()
    defer: resources.release()
    var has_resource_identity = false
    var resource_fp_text = string.String.create()
    defer: resource_fp_text.release()
    let resources_field = unsafe: read(root).get("resources")
    if resources_field != null:
        if not unsafe: read(resources_field).is_object():
            return error_response("BOBA_RUNNER_REQUEST", "resources snapshot must be an object")
        var parsed_resources = resource_mod.resource_catalog_from_snapshot(
            resources_field, ptr_of(registry),
        ) else as failure:
            var response = error_response(failure.code.as_str(), failure.message.as_str())
            failure.release()
            return response
        resources.release()
        resources = parsed_resources
        var fp = resource_mod.resource_snapshot_fingerprint(resources_field)
        resource_fp_text.append(fp.as_str())
        fp.release()
        has_resource_identity = true
    let expected_resources_opt = unsafe: read(root).get_string("expected_resources_fingerprint")
    match expected_resources_opt:
        Option.some as expected:
            if not has_resource_identity:
                return error_response("BOBA_RUNNER_REQUEST", "expected resources fingerprint requires resources snapshot")
            if not expected.value.equal(resource_fp_text.as_str()):
                var mismatch = error_response("BOBA_RUNNER_MISMATCH", "resource snapshot fingerprint mismatch")
                mismatch.set_string("resources_fingerprint", resource_fp_text.as_str())
                return mismatch
        Option.none:
            if unsafe: read(root).get("expected_resources_fingerprint") != null:
                return error_response("BOBA_RUNNER_REQUEST", "expected_resources_fingerprint must be a string")
    var response = error_response("BOBA_RUNNER_OP", "unsupported runner operation")
    if op.equal("simulate"):
        response.release()
        response = handle_simulate(root, ptr_of(registry), ptr_of(resources))
    else if op.equal("validate"):
        response.release()
        response = handle_validate(root, ptr_of(registry), ptr_of(resources))
    else if op.equal("legal_actions"):
        response.release()
        response = handle_legal_actions(root, ptr_of(registry), ptr_of(resources))
    if has_resource_identity:
        response.set_string("resources_fingerprint", resource_fp_text.as_str())
    return response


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
