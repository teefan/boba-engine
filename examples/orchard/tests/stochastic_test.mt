import std.fs as fs
import std.string as string

import boba.runtime.json as json
import boba.runtime.rng as rng_mod
import boba.runtime.schema as schema_mod
import boba.runtime.scene as scene_mod
import boba.runtime.world as world_mod
import orchard.generated_adapter as adapter
import orchard.rules as rules
import orchard.schema as game_schema

function apply_step(w: ref[world_mod.World], action_id: str) -> rules.ActionOutcome:
    let old_tick = w.tick
    w.set_tick(old_tick + 1)
    var outcome = rules.apply_action(w, action_id)
    if not outcome.accepted:
        w.set_tick(old_tick)
    return outcome

function snapshot_text(w: ref[world_mod.World]) -> string.String:
    var snapshot = w.snapshot()
    defer: snapshot.release()
    var root = world_mod.snapshot_to_json(snapshot)
    defer: root.release()
    return json.render_json(root)

@[test]
function test_seeded_fruit_restore_matches_each_action() -> void:
    var desc_text = fs.read_text("examples/orchard/schemas/orchard.descriptor.json") else as failure:
        expect(false, "cannot read descriptor")
        failure.release()
        return
    defer: desc_text.release()
    var desc_root = json.parse_json(desc_text.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: desc_root.release()
    var registry = schema_mod.parse_descriptor(ptr_of(desc_root)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: registry.release()
    var scene_text = fs.read_text("examples/orchard/content/scenes/orchard.scene.json") else as failure:
        expect(false, "cannot read scene")
        failure.release()
        return
    defer: scene_text.release()
    var scene_root = json.parse_json(scene_text.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: scene_root.release()
    var scene_doc = scene_mod.parse_scene_document(ptr_of(scene_root), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: scene_doc.release()
    var world = world_mod.World.create(ptr_of(registry))
    defer: world.release()
    match world.instantiate_scene(scene_doc):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    expect_eq(rng_mod.RNG_ALGORITHM, "pcg32-v1")
    let seed: ulong = 1234ul
    var rng = rng_mod.rng_from_seed(seed)
    let placed = 2 + int<-rng.next_uint_range(0u, 2u)
    expect(placed >= 2 and placed <= 3)
    world.seed_rng(seed)
    let courier = world.find_node("courier") else:
        expect(false, "courier missing")
        return
    var basket = adapter.get_basket(ref_of(world), courier) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    basket.capacity = 2
    match adapter.set_basket(ref_of(world), courier, basket):
        Result.failure as failure:
            failure.error.release()
            expect(false, "basket update failed")
        Result.success:
            pass
    var progress = adapter.get_delivery_progress(ref_of(world), courier) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    var seeded_progress = game_schema.DeliveryProgress(
        delivered = progress.delivered,
        apples_remaining = placed,
    )
    match adapter.set_delivery_progress(ref_of(world), courier, seeded_progress):
        Result.failure as failure:
            failure.error.release()
            expect(false, "progress update failed")
        Result.success:
            pass
    let actions = array[str, 4]("move_right", "collect", "move_right", "deliver")
    var action_index: ptr_uint = 0
    while action_index < 4:
        let action_id = actions[action_index]
        var pre_snapshot = world.snapshot()
        var restored_world = world_mod.restore_world_from_snapshot(pre_snapshot, ptr_of(registry)) else as failure:
            pre_snapshot.release()
            expect(false, failure.message.as_str())
            failure.release()
            return
        defer: restored_world.release()
        pre_snapshot.release()
        expect(restored_world.token != world.token)
        var outcome_a = apply_step(ref_of(world), action_id)
        var outcome_b = apply_step(ref_of(restored_world), action_id)
        let accepted_a = outcome_a.accepted
        let accepted_b = outcome_b.accepted
        outcome_a.release()
        outcome_b.release()
        expect_eq(accepted_a, accepted_b)
        var text_a = snapshot_text(ref_of(world))
        defer: text_a.release()
        var text_b = snapshot_text(ref_of(restored_world))
        defer: text_b.release()
        expect_eq(text_a.as_str(), text_b.as_str())
        expect_eq(rules.outcome_for(ref_of(world)), rules.outcome_for(ref_of(restored_world)))
        action_index += 1
    expect_eq(rules.outcome_for(ref_of(world)), "victory")
    var final_snapshot = world.snapshot()
    defer: final_snapshot.release()
    var final_json = world_mod.snapshot_to_json(final_snapshot)
    defer: final_json.release()
    let rng_json = final_json.get_object("rng") else:
        expect(false, "snapshot rng missing")
        return
    expect_eq(unsafe: read(rng_json).get_string("algorithm"), Option[str].some(value = "pcg32-v1"))
