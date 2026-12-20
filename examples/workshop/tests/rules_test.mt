import std.fs as fs
import std.string as string

import boba.runtime.events as events_mod
import boba.runtime.json as json
import boba.runtime.schema as schema_mod
import boba.runtime.scene as scene_mod
import boba.runtime.value as value_mod
import boba.runtime.world as world_mod
import workshop.generated_adapter as adapter
import workshop.rules as rules

function apply_step(w: ref[world_mod.World], action_id: str) -> rules.ActionOutcome:
    let old_tick = w.tick
    w.set_tick(old_tick + 1)
    var outcome = rules.apply_action(w, action_id)
    if not outcome.accepted:
        w.set_tick(old_tick)
    return outcome

function load_registry() -> schema_mod.SchemaRegistry:
    var descriptor_text = fs.read_text("examples/workshop/schemas/workshop.descriptor.json") else as failure:
        expect(false, "cannot read workshop descriptor")
        failure.release()
        return schema_mod.SchemaRegistry.create()
    defer: descriptor_text.release()
    var descriptor_root = json.parse_json(descriptor_text.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return schema_mod.SchemaRegistry.create()
    defer: descriptor_root.release()
    match schema_mod.parse_descriptor(ptr_of(descriptor_root)):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return schema_mod.SchemaRegistry.create()

function load_scene(path_text: str, registry: ptr[schema_mod.SchemaRegistry]) -> scene_mod.SceneSpec:
    var scene_text = fs.read_text(path_text) else as failure:
        expect(false, "cannot read workshop scene")
        failure.release()
        return scene_mod.SceneSpec.create()
    defer: scene_text.release()
    var scene_root = json.parse_json(scene_text.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return scene_mod.SceneSpec.create()
    defer: scene_root.release()
    match scene_mod.parse_scene_document(ptr_of(scene_root), registry):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return scene_mod.SceneSpec.create()

function make_world(registry: ptr[schema_mod.SchemaRegistry], doc: ptr[scene_mod.SceneSpec]) -> world_mod.World:
    var w = world_mod.World.create(registry)
    match w.instantiate_scene(unsafe: read(doc)):
        Result.success:
            return w
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return w

function expect_action(w: ref[world_mod.World], action_id: str, expected_accepted: bool) -> void:
    var outcome = apply_step(w, action_id)
    expect_eq(outcome.accepted, expected_accepted)
    outcome.release()

function expect_rejected(w: ref[world_mod.World], action_id: str, expected_code: str) -> void:
    var outcome = apply_step(w, action_id)
    expect(not outcome.accepted)
    expect_eq(outcome.code.as_str(), expected_code)
    outcome.release()

@[test]
function test_workshop_baseline_and_completion_once() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    let station = w.find_node("station") else:
        expect(false, "station missing")
        return
    expect_eq(rules.outcome_for(ref_of(w)), "idle")
    expect_action(ref_of(w), "AddMaterial", true)
    expect_action(ref_of(w), "AddMaterial", true)
    expect_action(ref_of(w), "StartCraft", true)
    expect_eq(rules.outcome_for(ref_of(w)), "crafting")
    expect_action(ref_of(w), "AdvanceTick", true)
    expect_eq(w.get_int_field(station, "workshop.production_queue", "queue.remaining_ticks"), Option[long].some(value = 1))
    expect_action(ref_of(w), "AdvanceTick", true)
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.wood"), Option[long].some(value = 0))
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 1))
    expect_eq(w.get_int_field(station, "workshop.production_queue", "queue.remaining_ticks"), Option[long].some(value = 0))
    expect_eq(w.get_bool_field(station, "workshop.production_queue", "queue.active"), Option[bool].some(value = false))
    expect_eq(rules.outcome_for(ref_of(w)), "idle")
    expect_rejected(ref_of(w), "AdvanceTick", "BOBA_IDLE")
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 1))
    var report = rules.validate_world(ref_of(w))
    defer: report.release()
    expect(report.valid)

@[test]
function test_workshop_insufficient_materials_and_disabled_station() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    let station = w.find_node("station") else:
        expect(false, "station missing")
        return
    expect_rejected(ref_of(w), "StartCraft", "BOBA_INSUFFICIENT_MATERIALS")
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.wood"), Option[long].some(value = 0))
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 0))
    expect_eq(w.get_bool_field(station, "workshop.production_queue", "queue.active"), Option[bool].some(value = false))
    var disabled_doc = load_scene("examples/workshop/content/scenes/workshop_disabled_active.scene.json", ptr_of(registry))
    defer: disabled_doc.release()
    var disabled_world = make_world(ptr_of(registry), ptr_of(disabled_doc))
    defer: disabled_world.release()
    let disabled_station = disabled_world.find_node("station") else:
        expect(false, "disabled station missing")
        return
    expect_eq(rules.outcome_for(ref_of(disabled_world)), "disabled")
    expect_rejected(ref_of(disabled_world), "AdvanceTick", "BOBA_STATION_DISABLED")
    expect_eq(disabled_world.get_int_field(disabled_station, "workshop.production_queue", "queue.remaining_ticks"), Option[long].some(value = 2))
    expect_eq(disabled_world.get_bool_field(disabled_station, "workshop.production_queue", "queue.active"), Option[bool].some(value = true))
    expect_eq(disabled_world.get_int_field(disabled_station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 0))
    var report = rules.validate_world(ref_of(disabled_world))
    defer: report.release()
    expect(report.valid)

@[test]
function test_workshop_queue_and_cancel() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    let station = w.find_node("station") else:
        expect(false, "station missing")
        return
    var i: ptr_uint = 0
    while i < 4:
        expect_action(ref_of(w), "AddMaterial", true)
        i += 1
    expect_action(ref_of(w), "StartCraft", true)
    expect_action(ref_of(w), "StartCraft", true)
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.wood"), Option[long].some(value = 0))
    expect_eq(w.get_int_field(station, "workshop.production_queue", "queue.pending"), Option[long].some(value = 1))
    expect_action(ref_of(w), "AdvanceTick", true)
    expect_action(ref_of(w), "AdvanceTick", true)
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 1))
    expect_eq(w.get_int_field(station, "workshop.production_queue", "queue.pending"), Option[long].some(value = 0))
    expect_eq(w.get_int_field(station, "workshop.production_queue", "queue.remaining_ticks"), Option[long].some(value = 2))
    expect_eq(w.get_bool_field(station, "workshop.production_queue", "queue.active"), Option[bool].some(value = true))
    expect_action(ref_of(w), "AdvanceTick", true)
    expect_action(ref_of(w), "AdvanceTick", true)
    expect_eq(w.get_int_field(station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 2))
    expect_eq(w.get_bool_field(station, "workshop.production_queue", "queue.active"), Option[bool].some(value = false))
    var report = rules.validate_world(ref_of(w))
    defer: report.release()
    expect(report.valid)
    var fresh_doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: fresh_doc.release()
    var cancel_world = make_world(ptr_of(registry), ptr_of(fresh_doc))
    defer: cancel_world.release()
    expect_action(ref_of(cancel_world), "AddMaterial", true)
    expect_action(ref_of(cancel_world), "AddMaterial", true)
    expect_action(ref_of(cancel_world), "StartCraft", true)
    expect_action(ref_of(cancel_world), "AdvanceTick", true)
    expect_action(ref_of(cancel_world), "CancelCraft", true)
    expect_eq(rules.outcome_for(ref_of(cancel_world)), "idle")
    expect_rejected(ref_of(cancel_world), "AdvanceTick", "BOBA_IDLE")
    let cancel_station = cancel_world.find_node("station") else:
        expect(false, "cancel station missing")
        return
    expect_eq(cancel_world.get_int_field(cancel_station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 0))
    var cancel_report = rules.validate_world(ref_of(cancel_world))
    defer: cancel_report.release()
    expect(cancel_report.valid)

@[test]
function test_workshop_snapshot_restore_preserves_progress() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    expect_action(ref_of(w), "AddMaterial", true)
    expect_action(ref_of(w), "AddMaterial", true)
    expect_action(ref_of(w), "StartCraft", true)
    expect_action(ref_of(w), "AdvanceTick", true)
    var snap = w.snapshot()
    defer: snap.release()
    var snap_json = world_mod.snapshot_to_json(snap)
    defer: snap_json.release()
    var snap_text = json.render_json(snap_json)
    defer: snap_text.release()
    var parsed = json.parse_json(snap_text.as_str()) else as error:
        expect(false, "snapshot parse failed")
        return
    defer: parsed.release()
    var restored_snapshot = world_mod.snapshot_from_json(ptr_of(parsed), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: restored_snapshot.release()
    var restored = world_mod.restore_world_from_snapshot(restored_snapshot, ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: restored.release()
    let restored_station = restored.find_node("station") else:
        expect(false, "restored station missing")
        return
    expect_eq(restored.get_int_field(restored_station, "workshop.production_queue", "queue.remaining_ticks"), Option[long].some(value = 1))
    expect_eq(restored.get_bool_field(restored_station, "workshop.production_queue", "queue.active"), Option[bool].some(value = true))
    expect_action(ref_of(restored), "AdvanceTick", true)
    expect_eq(restored.get_int_field(restored_station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 1))
    expect_eq(restored.get_bool_field(restored_station, "workshop.production_queue", "queue.active"), Option[bool].some(value = false))
    let original_station = w.find_node("station") else:
        expect(false, "original station missing")
        return
    expect_eq(w.get_int_field(original_station, "workshop.production_queue", "queue.remaining_ticks"), Option[long].some(value = 1))
    expect_eq(w.get_int_field(original_station, "workshop.inventory", "inventory.planks"), Option[long].some(value = 0))
    var report = rules.validate_world(ref_of(restored))
    defer: report.release()
    expect(report.valid)


function snapshot_text(w: ref[world_mod.World]) -> string.String:
    var snapshot = w.snapshot()
    defer: snapshot.release()
    var root = world_mod.snapshot_to_json(snapshot)
    defer: root.release()
    return json.render_json(root)

function events_text(w: ref[world_mod.World]) -> string.String:
    var root = events_mod.trace_log_to_json(w.trace)
    defer: root.release()
    return json.render_json(root)

function set_int(w: ref[world_mod.World], component_id: str, field_id: str, number: long) -> void:
    let node = w.find_node("station") else:
        expect(false, "station missing")
        return
    var item = value_mod.field_int(number)
    defer: item.release()
    match w.set_field_value(node, component_id, field_id, item):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "set_int failed")

function set_bool(w: ref[world_mod.World], component_id: str, field_id: str, flag: bool) -> void:
    let node = w.find_node("station") else:
        expect(false, "station missing")
        return
    var item = value_mod.field_bool(flag)
    defer: item.release()
    match w.set_field_value(node, component_id, field_id, item):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "set_bool failed")

function legal_contains(w: ref[world_mod.World], action_id: str) -> bool:
    var legal = rules.legal_action_ids(ref_of(w))
    defer:
        var release_index: ptr_uint = 0
        while release_index < legal.len():
            let item = legal.get(release_index) else:
                break
            unsafe: read(item).release()
            release_index += 1
        legal.release()
    var index: ptr_uint = 0
    while index < legal.len():
        let item = legal.get(index) else:
            break
        if unsafe: read(item).as_str().equal(action_id):
            return true
        index += 1
    return false

function expect_rejected_unchanged(w: ref[world_mod.World], action_id: str, expected_code: str) -> void:
    var before_state = snapshot_text(ref_of(w))
    defer: before_state.release()
    var before_events = events_text(ref_of(w))
    defer: before_events.release()
    let before_tick = w.tick
    var outcome = apply_step(ref_of(w), action_id)
    expect(not outcome.accepted)
    expect_eq(outcome.code.as_str(), expected_code)
    outcome.release()
    expect_eq(w.tick, before_tick)
    var after_state = snapshot_text(ref_of(w))
    defer: after_state.release()
    var after_events = events_text(ref_of(w))
    defer: after_events.release()
    expect_eq(after_state.as_str(), before_state.as_str())
    expect_eq(after_events.as_str(), before_events.as_str())
    expect(not legal_contains(ref_of(w), action_id))

@[test]
function test_workshop_legal_action_conditions_and_atomic_rejection() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    # Initial idle state.
    expect_eq(rules.outcome_for(ref_of(w)), "idle")
    expect(legal_contains(ref_of(w), "AddMaterial"))
    expect(not legal_contains(ref_of(w), "StartCraft"))
    expect(not legal_contains(ref_of(w), "AdvanceTick"))
    expect(not legal_contains(ref_of(w), "CancelCraft"))
    expect_rejected_unchanged(ref_of(w), "StartCraft", "BOBA_INSUFFICIENT_MATERIALS")
    expect_rejected_unchanged(ref_of(w), "AdvanceTick", "BOBA_IDLE")
    expect_rejected_unchanged(ref_of(w), "CancelCraft", "BOBA_IDLE")
    # AddMaterial at capacity.
    set_int(ref_of(w), "workshop.inventory", "inventory.wood", 99)
    expect(not legal_contains(ref_of(w), "AddMaterial"))
    expect(legal_contains(ref_of(w), "StartCraft"))
    expect_rejected_unchanged(ref_of(w), "AddMaterial", "BOBA_MATERIAL_CAP")
    # Full production queue.
    var full_doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: full_doc.release()
    var full = make_world(ptr_of(registry), ptr_of(full_doc))
    defer: full.release()
    set_int(ref_of(full), "workshop.inventory", "inventory.wood", 4)
    set_bool(ref_of(full), "workshop.production_queue", "queue.active", true)
    set_int(ref_of(full), "workshop.production_queue", "queue.pending", 10)
    set_int(ref_of(full), "workshop.production_queue", "queue.remaining_ticks", 2)
    expect(not legal_contains(ref_of(full), "StartCraft"))
    expect(legal_contains(ref_of(full), "AdvanceTick"))
    expect(legal_contains(ref_of(full), "CancelCraft"))
    expect_rejected_unchanged(ref_of(full), "StartCraft", "BOBA_QUEUE_FULL")
    # AdvanceTick that would complete production past output capacity.
    var cap_doc = load_scene("examples/workshop/content/scenes/workshop.scene.json", ptr_of(registry))
    defer: cap_doc.release()
    var cap = make_world(ptr_of(registry), ptr_of(cap_doc))
    defer: cap.release()
    set_bool(ref_of(cap), "workshop.production_queue", "queue.active", true)
    set_int(ref_of(cap), "workshop.production_queue", "queue.remaining_ticks", 1)
    set_int(ref_of(cap), "workshop.inventory", "inventory.planks", 99)
    expect(not legal_contains(ref_of(cap), "AdvanceTick"))
    expect(legal_contains(ref_of(cap), "CancelCraft"))
    expect_rejected_unchanged(ref_of(cap), "AdvanceTick", "BOBA_OUTPUT_CAP")
    # Disabled station rejects every advertised/known action.
    var disabled_doc = load_scene("examples/workshop/content/scenes/workshop_disabled_active.scene.json", ptr_of(registry))
    defer: disabled_doc.release()
    var disabled = make_world(ptr_of(registry), ptr_of(disabled_doc))
    defer: disabled.release()
    expect_eq(rules.outcome_for(ref_of(disabled)), "disabled")
    expect(not legal_contains(ref_of(disabled), "AddMaterial"))
    expect(not legal_contains(ref_of(disabled), "StartCraft"))
    expect(not legal_contains(ref_of(disabled), "AdvanceTick"))
    expect(not legal_contains(ref_of(disabled), "CancelCraft"))
    expect_rejected_unchanged(ref_of(disabled), "AddMaterial", "BOBA_STATION_DISABLED")
    expect_rejected_unchanged(ref_of(disabled), "AdvanceTick", "BOBA_STATION_DISABLED")
    expect_rejected_unchanged(ref_of(disabled), "CancelCraft", "BOBA_STATION_DISABLED")
