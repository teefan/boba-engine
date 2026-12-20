import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene
import boba.runtime.schema as schema
import boba.runtime.transform as transform
import boba.runtime.value as value
import boba.runtime.world as world

const HEALTH_DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"components\":[{\"id\":\"demo.health\",\"name\":\"Health\","
    "\"fields\":["
    "{\"id\":\"hp.current\",\"name\":\"current\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50},"
    "{\"id\":\"hp.maximum\",\"name\":\"maximum\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":100}"
    "]}]}"
)

const SCENE_DOC: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.lantern\",\"nodes\":["
    "{\"id\":\"hero\",\"parent\":null,\"name\":\"Hero\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}]},"
    "{\"id\":\"beetle\",\"parent\":null,\"name\":\"Cave Beetle\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":30,\"hp.maximum\":30}}]}"
    "]}"
)

function load_registry() -> schema.SchemaRegistry:
    var desc = json.parse_json(HEALTH_DESC) else as error:
        expect(false, "descriptor parse failed")
        return schema.SchemaRegistry.create()
    defer: desc.release()
    match schema.parse_descriptor(ptr_of(desc)):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return schema.SchemaRegistry.create()

function load_scene(registry: ptr[schema.SchemaRegistry]) -> scene.SceneSpec:
    var root = json.parse_json(SCENE_DOC) else as error:
        expect(false, "scene json parse failed")
        return scene.SceneSpec.create()
    defer: root.release()
    match scene.parse_scene_document(ptr_of(root), registry):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return scene.SceneSpec.create()

function make_world(registry: ptr[schema.SchemaRegistry], doc: ptr[scene.SceneSpec]) -> world.World:
    var w = world.World.create(registry)
    match w.instantiate_scene(unsafe: read(doc)):
        Result.success:
            return w
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return w

@[test]
function test_scene_instantiate_and_handles() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene(ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    expect_eq(w.node_count(), 2)
    let hero = w.find_node("hero") else:
        expect(false, "missing hero")
        return
    let beetle = w.find_node("beetle") else:
        expect(false, "missing beetle")
        return
    expect_eq(w.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 50))
    expect_eq(w.get_int_field(beetle, "demo.health", "hp.current"), Option[long].some(value = 30))
    let cause = world.MutationCause(actor = "hero", source_action = "strike", system = "combat", parent_sequence = -1)
    match w.mutate_int_field(beetle, "demo.health", "hp.current", 20, cause):
        Result.success as payload:
            expect_eq(payload.value.before, 30)
            expect_eq(payload.value.after, 20)
            expect(payload.value.event_sequence > 0)
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
    let events_count = w.trace.len()
    expect(events_count > 0)
    # A foreign world handle is rejected.
    var registry2 = load_registry()
    defer: registry2.release()
    var doc2 = load_scene(ptr_of(registry2))
    defer: doc2.release()
    var other = make_world(ptr_of(registry2), ptr_of(doc2))
    defer: other.release()
    let foreign_hero = other.find_node("hero") else:
        expect(false, "missing foreign hero")
        return
    var foreign_value = value.field_int(10)
    defer: foreign_value.release()
    match w.set_field_value(foreign_hero, "demo.health", "hp.current", foreign_value):
        Result.success:
            expect(false, "foreign handle accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_STALE_HANDLE")
            failure.error.release()
    # Stale handle after destroy.
    match w.destroy_node(beetle):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "destroy failed")
    expect(not w.is_alive(beetle))
    match w.find_node("beetle"):
        Option.some:
            expect(false, "destroyed beetle still found")
        Option.none:
            pass
    match w.destroy_node(beetle):
        Result.success as payload:
            expect(false, "stale destroy accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_STALE_HANDLE")
            failure.error.release()

@[test]
function test_hierarchy_reparent_and_transforms() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene(ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    let hero = w.find_node("hero") else:
        expect(false, "missing hero")
        return
    let beetle = w.find_node("beetle") else:
        expect(false, "missing beetle")
        return
    match w.reparent(beetle, Option[world.NodeHandle].some(value = hero), false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "reparent failed")
    expect_eq(w.parent_of(beetle), Option[world.NodeHandle].some(value = hero))
    let children_opt = w.children_of(hero) else:
        expect(false, "children missing")
        return
    var children = children_opt
    defer: children.release()
    expect_eq(children.len(), 1)
    match w.reparent(hero, Option[world.NodeHandle].some(value = beetle), false):
        Result.success:
            expect(false, "cycle accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_HIERARCHY_CYCLE")
            failure.error.release()
    match w.reparent(hero, Option[world.NodeHandle].some(value = hero), false):
        Result.success:
            expect(false, "self parent accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_HIERARCHY_CYCLE")
            failure.error.release()
    # Transform validation and keep-world preservation.
    let parent_transform = transform.Transform2D(x = 10.0, y = 0.0, rotation = 0.0, scale_x = 2.0, scale_y = 2.0)
    let child_transform = transform.Transform2D(x = 5.0, y = 0.0, rotation = 0.0, scale_x = 1.0, scale_y = 1.0)
    match w.set_local_transform(hero, parent_transform):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "set parent transform failed")
    match w.set_local_transform(beetle, child_transform):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "set child transform failed")
    let before_world = w.effective_world_affine(beetle)
    let before_point = transform.affine_transform_point(before_world, 0.0, 0.0)
    expect(before_point[0] == 20.0)
    match w.reparent(beetle, Option[world.NodeHandle].none(), true):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "keep-world reparent failed")
    let after_world = w.effective_world_affine(beetle)
    let after_point = transform.affine_transform_point(after_world, 0.0, 0.0)
    expect(after_point[0] == 20.0)
    # Reparenting under singular transform fails atomically.
    let singular = transform.Transform2D(x = 0.0, y = 0.0, rotation = 0.0, scale_x = 0.0, scale_y = 1.0)
    match w.set_local_transform(hero, singular):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    match w.reparent(beetle, Option[world.NodeHandle].some(value = hero), true):
        Result.success:
            expect(false, "singular keep-world accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_TRANSFORM_SINGULAR")
            failure.error.release()
    expect_eq(w.parent_of(beetle), Option[world.NodeHandle].none())

@[test]
function test_deferred_query_changes() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene(ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    let hero = w.find_node("hero") else:
        expect(false, "missing hero")
        return
    let beetle = w.find_node("beetle") else:
        expect(false, "missing beetle")
        return
    w.begin_query()
    let spawn_result = w.spawn_node("ghost", "Ghost")
    match spawn_result:
        Result.success as payload:
            expect(not w.is_alive(payload.value))
            match w.find_node("ghost"):
                Option.some:
                    expect(false, "pending spawn visible")
                Option.none:
                    pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "queued spawn failed")
    match w.destroy_node(beetle):
        Result.success:
            expect(not w.is_alive(beetle))
            match w.find_node("beetle"):
                Option.some:
                    expect(false, "pending destroy still visible")
                Option.none:
                    pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "queued destroy failed")
    var proposed = value.field_int(75)
    defer: proposed.release()
    match w.set_field_value(hero, "demo.health", "hp.current", proposed):
        Result.success:
            expect_eq(w.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 50))
        Result.failure as failure:
            failure.error.release()
            expect(false, "queued set failed")
    w.end_query()
    expect(w.flush_deferred() >= 2)
    expect_eq(w.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 75))
    match w.find_node("beetle"):
        Option.some:
            expect(false, "destroyed beetle still visible")
        Option.none:
            pass
    let ghost = w.find_node("ghost") else:
        expect(false, "queued spawn not published")
        return
    expect(w.is_alive(ghost))

@[test]
function test_snapshot_roundtrip_and_restore() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene(ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    let hero = w.find_node("hero") else:
        expect(false, "missing hero")
        return
    let cause = world.MutationCause(actor = "hero", source_action = "strike", system = "combat", parent_sequence = -1)
    match w.mutate_int_field(hero, "demo.health", "hp.current", 40, cause):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "mutation failed")
    w.set_tick(3)
    var snapshot = w.snapshot()
    defer: snapshot.release()
    var snap_json = world.snapshot_to_json(snapshot)
    defer: snap_json.release()
    var snap_text = json.render_json(snap_json)
    defer: snap_text.release()
    var parsed = json.parse_json(snap_text.as_str()) else as error:
        expect(false, "snapshot json parse failed")
        return
    defer: parsed.release()
    match world.snapshot_from_json(ptr_of(parsed), ptr_of(registry)):
        Result.success as payload:
            var restored_snapshot = payload.value
            defer: restored_snapshot.release()
            match world.restore_world_from_snapshot(restored_snapshot, ptr_of(registry)):
                Result.success as world_payload:
                    var restored = world_payload.value
                    defer: restored.release()
                    expect(restored.token != w.token)
                    let restored_hero = restored.find_node("hero") else:
                        expect(false, "restored hero missing")
                        return
                    expect_eq(restored.get_int_field(restored_hero, "demo.health", "hp.current"), Option[long].some(value = 40))
                    expect_eq(restored.tick, 3)
                    var restored_snap = restored.snapshot()
                    defer: restored_snap.release()
                    var restored_json = world.snapshot_to_json(restored_snap)
                    defer: restored_json.release()
                    var restored_text = json.render_json(restored_json)
                    defer: restored_text.release()
                    expect_eq(restored_text.as_str(), snap_text.as_str())
                    # Mutating the restored world must not affect the source.
                    match restored.mutate_int_field(restored_hero, "demo.health", "hp.current", 25, cause):
                        Result.success:
                            pass
                        Result.failure as failure:
                            failure.error.release()
                    expect_eq(w.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 40))
                    expect_eq(restored.get_int_field(restored_hero, "demo.health", "hp.current"), Option[long].some(value = 25))
                Result.failure as failure:
                    failure.error.release()
                    expect(false, "restore failed")
        Result.failure as failure:
            failure.error.release()
            expect(false, "snapshot json decode failed")

var behavior_log: vec.Vec[string.String] = zero[vec.Vec[string.String]]

function log_hook(w: ref[world.World], node: world.NodeHandle) -> void:
    let _ = w
    let _ = node

function log_create(w: ref[world.World], node: world.NodeHandle) -> void:
    var text = string.String.from_str("create:")
    match w.node_id(node):
        Option.some as id:
            text.append(id.value)
        Option.none:
            pass
    behavior_log.push(text)

function log_ready(w: ref[world.World], node: world.NodeHandle) -> void:
    var text = string.String.from_str("ready:")
    match w.node_id(node):
        Option.some as id:
            text.append(id.value)
        Option.none:
            pass
    behavior_log.push(text)

function log_enable(w: ref[world.World], node: world.NodeHandle) -> void:
    var text = string.String.from_str("enable:")
    match w.node_id(node):
        Option.some as id:
            text.append(id.value)
        Option.none:
            pass
    behavior_log.push(text)

function log_disable(w: ref[world.World], node: world.NodeHandle) -> void:
    var text = string.String.from_str("disable:")
    match w.node_id(node):
        Option.some as id:
            text.append(id.value)
        Option.none:
            pass
    behavior_log.push(text)

function log_destroy(w: ref[world.World], node: world.NodeHandle) -> void:
    var text = string.String.from_str("destroy:")
    match w.node_id(node):
        Option.some as id:
            text.append(id.value)
        Option.none:
            pass
    behavior_log.push(text)

function clear_behavior_log() -> void:
    while behavior_log.len() > 0:
        match behavior_log.pop():
            Option.some as item:
                item.value.release()
            Option.none:
                break

function behavior_log_text() -> string.String:
    var joined = string.String.create()
    var index: ptr_uint = 0
    while index < behavior_log.len():
        let item = behavior_log.get(index) else:
            break
        if index > 0:
            joined.append(",")
        joined.append(unsafe: read(item).as_str())
        index += 1
    return joined

@[test]
function test_lifecycle_behavior_order() -> void:
    clear_behavior_log()
    defer: clear_behavior_log()
    var registry = load_registry()
    defer: registry.release()
    var root = json.parse_json(
        "{\"format\":\"boba.scene.v1\",\"id\":\"scene.life\",\"nodes\":["
        "{\"id\":\"parent\",\"parent\":null,\"name\":\"Parent\",\"enabled\":true,\"components\":["
        "{\"id\":\"p\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}]},"
        "{\"id\":\"child\",\"parent\":\"parent\",\"name\":\"Child\",\"enabled\":true,\"components\":["
        "{\"id\":\"c\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":10,\"hp.maximum\":20}}]}]}"
    ) else as error:
        expect(false, "scene parse failed")
        return
    defer: root.release()
    var doc = scene.parse_scene_document(ptr_of(root), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    var hooks = world.empty_behavior_hooks()
    hooks.has_create = true
    hooks.on_create = log_create
    hooks.has_ready = true
    hooks.on_ready = log_ready
    hooks.has_enable = true
    hooks.on_enable = log_enable
    hooks.has_disable = true
    hooks.on_disable = log_disable
    hooks.has_destroy = true
    hooks.on_destroy = log_destroy
    w.register_behavior("demo.health", hooks)
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    var first_log = behavior_log_text()
    defer: first_log.release()
    expect_eq(first_log.as_str(), "create:parent,create:child,ready:child,ready:parent,enable:parent,enable:child")
    clear_behavior_log()
    let parent = w.find_node("parent") else:
        expect(false, "parent missing")
        return
    match w.set_local_enabled(parent, false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    var disabled_log = behavior_log_text()
    defer: disabled_log.release()
    expect_eq(disabled_log.as_str(), "disable:child,disable:parent")
    clear_behavior_log()
    match w.set_local_enabled(parent, true):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    var enabled_log = behavior_log_text()
    defer: enabled_log.release()
    expect_eq(enabled_log.as_str(), "enable:parent,enable:child")
    clear_behavior_log()
    match w.destroy_node(parent):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    var destroy_log = behavior_log_text()
    defer: destroy_log.release()
    expect_eq(destroy_log.as_str(), "disable:child,destroy:child,disable:parent,destroy:parent")

@[test]
function test_duplicate_component_rejected_before_mutation() -> void:
    var registry = load_registry()
    defer: registry.release()
    var root = json.parse_json(
        "{\"format\":\"boba.scene.v1\",\"id\":\"scene.dup\",\"nodes\":["
        "{\"id\":\"hero\",\"parent\":null,\"name\":\"Hero\",\"enabled\":true,\"components\":["
        "{\"id\":\"a\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}},"
        "{\"id\":\"b\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":40,\"hp.maximum\":100}}]}]}"
    ) else as error:
        expect(false, "scene parse failed")
        return
    defer: root.release()
    var doc = scene.parse_scene_document(ptr_of(root), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    match w.instantiate_scene(doc):
        Result.success:
            expect(false, "duplicate component type accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DUPLICATE_COMPONENT")
            failure.error.release()
    expect_eq(w.node_count(), 0)

@[test]
function test_fork_and_churn_stress() -> void:
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene(ptr_of(registry))
    defer: doc.release()
    var w = make_world(ptr_of(registry), ptr_of(doc))
    defer: w.release()
    let hero = w.find_node("hero") else:
        expect(false, "missing hero")
        return
    let cause = world.MutationCause(actor = "hero", source_action = "strike", system = "combat", parent_sequence = -1)
    var cycle: ptr_uint = 0
    while cycle < 100:
        var forked = w.fork() else as failure:
            expect(false, failure.message.as_str())
            failure.release()
            return
        var copy = forked
        defer: copy.release()
        let copy_hero = copy.find_node("hero") else:
            expect(false, "forked hero missing")
            return
        match copy.mutate_int_field(copy_hero, "demo.health", "hp.current", long<-cycle, cause):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                expect(false, "fork mutation failed")
        expect_eq(copy.token != w.token, true)
        cycle += 1
    expect_eq(w.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 50))
    var index: ptr_uint = 0
    while index < 200:
        let spawned = w.spawn_node("n", "N") else as failure:
            expect(false, failure.message.as_str())
            failure.release()
            return
        match w.destroy_node(spawned):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
        index += 1
    expect_eq(w.node_count(), 2)

const REQUIRE_DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"components\":["
    "{\"id\":\"demo.health\",\"name\":\"Health\",\"fields\":["
    "{\"id\":\"hp.current\",\"name\":\"current\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50}],"
    "\"conflicts\":[\"demo.other\"]},"
    "{\"id\":\"demo.marker\",\"name\":\"Marker\",\"requires\":[\"demo.health\"],\"fields\":[]},"
    "{\"id\":\"demo.other\",\"name\":\"Other\",\"fields\":[]}"
    "]}"
)

@[test]
function test_component_requires_and_conflicts() -> void:
    var desc_root = json.parse_json(REQUIRE_DESC) else as error:
        expect(false, "descriptor parse failed")
        return
    defer: desc_root.release()
    var registry = schema.parse_descriptor(ptr_of(desc_root)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: registry.release()
    var missing_scene = json.parse_json(
        "{\"format\":\"boba.scene.v1\",\"id\":\"s1\",\"nodes\":[{\"id\":\"n\",\"parent\":null,\"name\":\"N\",\"components\":[{\"id\":\"m\",\"type\":\"demo.marker\",\"fields\":{}}]}]}"
    ) else as error:
        expect(false, "scene parse failed")
        return
    defer: missing_scene.release()
    var missing_doc = scene.parse_scene_document(ptr_of(missing_scene), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: missing_doc.release()
    var missing_world = world.World.create(ptr_of(registry))
    defer: missing_world.release()
    match missing_world.instantiate_scene(missing_doc):
        Result.success:
            expect(false, "missing requirement accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_MISSING_REQUIREMENT")
            failure.error.release()
    expect_eq(missing_world.node_count(), 0)
    var conflict_scene = json.parse_json(
        "{\"format\":\"boba.scene.v1\",\"id\":\"s2\",\"nodes\":[{\"id\":\"n\",\"parent\":null,\"name\":\"N\",\"components\":["
        "{\"id\":\"h\",\"type\":\"demo.health\",\"fields\":{}},"
        "{\"id\":\"o\",\"type\":\"demo.other\",\"fields\":{}}]}]}"
    ) else as error:
        expect(false, "scene parse failed")
        return
    defer: conflict_scene.release()
    var conflict_doc = scene.parse_scene_document(ptr_of(conflict_scene), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: conflict_doc.release()
    var conflict_world = world.World.create(ptr_of(registry))
    defer: conflict_world.release()
    match conflict_world.instantiate_scene(conflict_doc):
        Result.success:
            expect(false, "component conflict accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPONENT_CONFLICT")
            failure.error.release()
    expect_eq(conflict_world.node_count(), 0)
