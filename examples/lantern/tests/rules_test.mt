import std.fs as fs

import boba.runtime.json as json
import boba.runtime.schema as schema_mod
import boba.runtime.scene as scene_mod
import boba.runtime.world as world_mod
import lantern.rules as rules

function apply_step(w: ref[world_mod.World], action_id: str) -> rules.ActionOutcome:
    let old_tick = w.tick
    w.set_tick(old_tick + 1)
    var outcome = rules.apply_action(w, action_id)
    if not outcome.accepted:
        w.set_tick(old_tick)
    return outcome

@[test]
function test_lantern_baseline_and_illegal_repeat() -> void:
    var desc_text = fs.read_text("examples/lantern/schemas/lantern.descriptor.json") else as failure:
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
    var scene_text = fs.read_text("examples/lantern/content/scenes/lantern.scene.json") else as failure:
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
    let hero = world.find_node("hero") else:
        expect(false, "hero missing")
        return
    let beetle = world.find_node("beetle") else:
        expect(false, "beetle missing")
        return
    expect_eq(rules.outcome_for(ref_of(world)), "ongoing")
    var legal = rules.legal_action_ids(ref_of(world))
    expect_eq(legal.len(), 2)
    var index: ptr_uint = 0
    while index < legal.len():
        let item = legal.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    legal.release()
    var first = apply_step(ref_of(world), "strike")
    expect(first.accepted)
    first.release()
    expect_eq(world.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 20))
    expect_eq(world.get_int_field(beetle, "demo.health", "hp.current"), Option[long].some(value = 20))
    var second = apply_step(ref_of(world), "strike")
    expect(second.accepted)
    second.release()
    expect_eq(world.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 0))
    expect_eq(world.get_int_field(beetle, "demo.health", "hp.current"), Option[long].some(value = 10))
    expect_eq(rules.outcome_for(ref_of(world)), "defeat")
    var terminal = apply_step(ref_of(world), "strike")
    expect(not terminal.accepted)
    expect_eq(terminal.code.as_str(), "BOBA_TERMINAL_ACTION")
    expect_eq(world.tick, 2)
    terminal.release()
    var second_world = world_mod.World.create(ptr_of(registry))
    defer: second_world.release()
    match second_world.instantiate_scene(scene_doc):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    let second_hero = second_world.find_node("hero") else:
        expect(false, "second hero missing")
        return
    let second_beetle = second_world.find_node("beetle") else:
        expect(false, "second beetle missing")
        return
    var heavy = apply_step(ref_of(second_world), "heavy_strike")
    expect(heavy.accepted)
    heavy.release()
    expect_eq(second_world.tick, 1)
    var repeat = apply_step(ref_of(second_world), "heavy_strike")
    expect(not repeat.accepted)
    expect_eq(repeat.code.as_str(), "BOBA_ACTION_UNAVAILABLE")
    expect_eq(second_world.tick, 1)
    repeat.release()
    expect_eq(second_world.get_int_field(second_hero, "demo.health", "hp.current"), Option[long].some(value = 20))
    expect_eq(second_world.get_int_field(second_beetle, "demo.health", "hp.current"), Option[long].some(value = 15))
