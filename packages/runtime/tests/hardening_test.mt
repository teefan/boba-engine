import std.fmt as fmt
import std.string as string
import std.vec as vec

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

const TEXT_DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"components\":[{\"id\":\"demo.label\",\"name\":\"Label\","
    "\"fields\":[{\"id\":\"label.text\",\"name\":\"text\",\"kind\":\"text\",\"default\":\"\"}]}]}"
)

const DUP_COMP_SCENE: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.dup\",\"nodes\":["
    "{\"id\":\"bad\",\"parent\":null,\"name\":\"Bad\",\"enabled\":true,\"components\":["
    "{\"id\":\"a\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}},"
    "{\"id\":\"b\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":40,\"hp.maximum\":100}}]}]}"
)

const TREE_SCENE: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.tree\",\"nodes\":["
    "{\"id\":\"parent\",\"parent\":null,\"name\":\"Parent\",\"enabled\":true,\"components\":["
    "{\"id\":\"p\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}]},"
    "{\"id\":\"child\",\"parent\":\"parent\",\"name\":\"Child\",\"enabled\":true,\"components\":["
    "{\"id\":\"c\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":10,\"hp.maximum\":20}}]}]}"
)

var hook_log: vec.Vec[string.String] = zero[vec.Vec[string.String]]

function clear_hook_log() -> void:
    while hook_log.len() > 0:
        match hook_log.pop():
            Option.some as item:
                item.value.release()
            Option.none:
                break

function append_hook(prefix: str, w: ref[world.World], node: world.NodeHandle) -> void:
    var text = string.String.from_str(prefix)
    match w.node_id(node):
        Option.some as id:
            text.append(":")
            text.append(id.value)
        Option.none:
            pass
    hook_log.push(text)

function hook_create(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("create", w, node)

function hook_ready(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("ready", w, node)

function hook_enable(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("enable", w, node)

function hook_disable(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("disable", w, node)

function hook_destroy(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("destroy", w, node)

function hook_update(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("update", w, node)

function hook_destroy_reentrant(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("destroy", w, node)
    match w.destroy_node(node):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()

function hook_destroy_spawn(w: ref[world.World], node: world.NodeHandle) -> void:
    append_hook("destroy", w, node)
    let spawned = w.spawn_node("spawned-during-destroy", "Spawned")
    match spawned:
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()

function hook_log_text() -> string.String:
    var joined = string.String.create()
    var index: ptr_uint = 0
    while index < hook_log.len():
        let item = hook_log.get(index) else:
            break
        if index > 0:
            joined.append(",")
        joined.append(unsafe: read(item).as_str())
        index += 1
    return joined

function load_registry(desc_text: str) -> schema.SchemaRegistry:
    var root = json.parse_json(desc_text) else as error:
        expect(false, "descriptor parse failed")
        return schema.SchemaRegistry.create()
    defer: root.release()
    match schema.parse_descriptor(ptr_of(root)):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return schema.SchemaRegistry.create()

function load_scene(text_value: str, registry: ptr[schema.SchemaRegistry]) -> scene.SceneSpec:
    var root = json.parse_json(text_value) else as error:
        expect(false, "scene parse failed")
        return scene.SceneSpec.create()
    defer: root.release()
    match scene.parse_scene_document(ptr_of(root), registry):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return scene.SceneSpec.create()

function register_all_hooks(w: ref[world.World]) -> void:
    var hooks = world.empty_behavior_hooks()
    hooks.has_create = true
    hooks.on_create = hook_create
    hooks.has_ready = true
    hooks.on_ready = hook_ready
    hooks.has_enable = true
    hooks.on_enable = hook_enable
    hooks.has_disable = true
    hooks.on_disable = hook_disable
    hooks.has_destroy = true
    hooks.on_destroy = hook_destroy
    hooks.has_update = true
    hooks.on_update = hook_update
    w.register_behavior("demo.health", hooks)

@[test]
function test_lifecycle_transitions_and_reparent_propagation() -> void:
    clear_hook_log()
    defer: clear_hook_log()
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    var doc = load_scene(TREE_SCENE, ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    register_all_hooks(ref_of(w))
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    var initial = hook_log_text()
    defer: initial.release()
    expect_eq(initial.as_str(), "create:parent,create:child,ready:child,ready:parent,enable:parent,enable:child")
    clear_hook_log()
    let parent = w.find_node("parent") else:
        expect(false, "parent missing")
        return
    let child = w.find_node("child") else:
        expect(false, "child missing")
        return
    match w.set_local_enabled(parent, false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "disable failed")
    var disabled = hook_log_text()
    defer: disabled.release()
    expect_eq(disabled.as_str(), "disable:child,disable:parent")
    clear_hook_log()
    match w.set_local_enabled(parent, false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    var repeated = hook_log_text()
    defer: repeated.release()
    expect_eq(repeated.as_str(), "")
    clear_hook_log()
    match w.set_local_enabled(parent, true):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    var enabled = hook_log_text()
    defer: enabled.release()
    expect_eq(enabled.as_str(), "enable:parent,enable:child")
    clear_hook_log()
    match w.set_local_enabled(parent, false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    clear_hook_log()
    match w.reparent(child, Option[world.NodeHandle].none(), false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "reparent to root failed")
    expect_eq(w.parent_of(child), Option[world.NodeHandle].none())
    var reparented_enabled = hook_log_text()
    defer: reparented_enabled.release()
    expect_eq(reparented_enabled.as_str(), "enable:child")
    clear_hook_log()
    match w.reparent(child, Option[world.NodeHandle].some(value = parent), false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "reparent into disabled parent failed")
    expect_eq(w.parent_of(child), Option[world.NodeHandle].some(value = parent))
    var reparented_disabled = hook_log_text()
    defer: reparented_disabled.release()
    expect_eq(reparented_disabled.as_str(), "disable:child")
    clear_hook_log()

@[test]
function test_deferred_component_and_transform_changes() -> void:
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    var doc = load_scene(TREE_SCENE, ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "instantiate failed")
            return
    let child = w.find_node("child") else:
        expect(false, "child missing")
        return
    w.begin_query()
    expect(w.remove_component(child, "demo.health"))
    expect(w.has_component(child, "demo.health"))
    let tr = transform.Transform2D(x = 7.0, y = 0.0, rotation = 0.0, scale_x = 1.0, scale_y = 1.0)
    match w.set_local_transform(child, tr):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "deferred transform failed")
    expect_eq(w.has_local_transform(child), false)
    expect_eq(w.flush_deferred(), 0)
    w.end_query()
    expect(w.flush_deferred() >= 2)
    expect_eq(w.has_component(child, "demo.health"), false)
    expect_eq(w.has_local_transform(child), true)
    let stored = w.local_transform(child) else:
        expect(false, "transform missing")
        return
    expect_eq(stored.x, 7.0)
    w.begin_query()
    match w.add_component(child, "demo.health"):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "deferred add failed")
    expect_eq(w.has_component(child, "demo.health"), false)
    w.end_query()
    expect(w.flush_deferred() >= 1)
    expect_eq(w.has_component(child, "demo.health"), true)
    expect_eq(w.get_int_field(child, "demo.health", "hp.current"), Option[long].some(value = 50))
    w.begin_query()
    expect(w.remove_local_transform(child))
    expect_eq(w.has_local_transform(child), true)
    w.end_query()
    expect(w.flush_deferred() >= 1)
    expect_eq(w.has_local_transform(child), false)

@[test]
function test_update_hook_respects_enabled_and_pending_destroy() -> void:
    clear_hook_log()
    defer: clear_hook_log()
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    var doc = load_scene(TREE_SCENE, ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    register_all_hooks(ref_of(w))
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "instantiate failed")
            return
    clear_hook_log()
    expect_eq(w.update_behavior(), 2)
    var first = hook_log_text()
    defer: first.release()
    expect_eq(first.as_str(), "update:child,update:parent")
    let parent = w.find_node("parent") else:
        expect(false, "parent missing")
        return
    clear_hook_log()
    match w.set_local_enabled(parent, false):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    clear_hook_log()
    expect_eq(w.update_behavior(), 0)
    var none = hook_log_text()
    defer: none.release()
    expect_eq(none.as_str(), "")

@[test]
function test_reentrant_destroy_and_spawn_during_hooks() -> void:
    clear_hook_log()
    defer: clear_hook_log()
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    var doc = load_scene(TREE_SCENE, ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    var hooks = world.empty_behavior_hooks()
    hooks.has_destroy = true
    hooks.on_destroy = hook_destroy_reentrant
    w.register_behavior("demo.health", hooks)
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "instantiate failed")
            return
    let parent = w.find_node("parent") else:
        expect(false, "parent missing")
        return
    match w.destroy_node(parent):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "destroy failed")
    var destroyed = hook_log_text()
    defer: destroyed.release()
    expect_eq(destroyed.as_str(), "destroy:child,destroy:parent")
    expect_eq(w.node_count(), 0)
    var registry2 = load_registry(HEALTH_DESC)
    defer: registry2.release()
    var doc2 = load_scene(TREE_SCENE, ptr_of(registry2))
    defer: doc2.release()
    var w2 = world.World.create(ptr_of(registry2))
    defer: w2.release()
    var hooks2 = world.empty_behavior_hooks()
    hooks2.has_destroy = true
    hooks2.on_destroy = hook_destroy_spawn
    w2.register_behavior("demo.health", hooks2)
    match w2.instantiate_scene(doc2):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "instantiate2 failed")
            return
    let parent2 = w2.find_node("parent") else:
        expect(false, "parent2 missing")
        return
    match w2.destroy_node(parent2):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "destroy2 failed")
    expect_eq(w2.node_count(), 1)
    match w2.find_node("spawned-during-destroy"):
        Option.some:
            pass
        Option.none:
            expect(false, "spawned node missing")
    match w2.find_node("parent"):
        Option.some:
            expect(false, "parent still present")
        Option.none:
            pass

@[test]
function test_cross_world_and_fork_handle_invalidation() -> void:
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    var doc = load_scene(TREE_SCENE, ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "instantiate failed")
            return
    var other = world.World.create(ptr_of(registry))
    defer: other.release()
    let parent = w.find_node("parent") else:
        expect(false, "parent missing")
        return
    let foreign_child = other.spawn_node("foreign", "Foreign") else as failure:
        failure.release()
        expect(false, "foreign spawn failed")
        return
    match w.reparent(foreign_child, Option[world.NodeHandle].some(value = parent), false):
        Result.success:
            expect(false, "cross-world parent accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_STALE_HANDLE")
            failure.error.release()
    var forked = w.fork() else as failure:
        failure.release()
        expect(false, "fork failed")
        return
    defer: forked.release()
    expect(forked.token != w.token)
    match forked.set_local_enabled(parent, false):
        Result.success:
            expect(false, "foreign handle accepted in fork")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_STALE_HANDLE")
            failure.error.release()

@[test]
function test_deep_hierarchy_and_snapshot_restore() -> void:
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    let depth: ptr_uint = 400
    var scene_text = string.String.create()
    defer: scene_text.release()
    scene_text.append("{\"format\":\"boba.scene.v1\",\"id\":\"scene.deep\",\"nodes\":[")
    var i: ptr_uint = 0
    while i < depth:
        if i > 0:
            scene_text.append(",")
        scene_text.append("{\"id\":\"n")
        fmt.append_ptr_uint(ref_of(scene_text), i)
        scene_text.append("\",\"parent\":")
        if i == 0:
            scene_text.append("null")
        else:
            scene_text.append("\"n")
            fmt.append_ptr_uint(ref_of(scene_text), i - 1)
            scene_text.append("\"")
        scene_text.append(",\"name\":\"N")
        fmt.append_ptr_uint(ref_of(scene_text), i)
        scene_text.append("\",\"enabled\":true,\"components\":[]}")
        i += 1
    scene_text.append("]}")
    var doc = load_scene(scene_text.as_str(), ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "deep scene instantiate failed")
            return
    expect_eq(w.node_count(), depth)
    let root_node = w.find_node("n0") else:
        expect(false, "root missing")
        return
    let leaf = w.find_node("n399") else:
        expect(false, "leaf missing")
        return
    let transformed = transform.Transform2D(x = 1.0, y = 2.0, rotation = 0.0, scale_x = 1.0, scale_y = 1.0)
    match w.set_local_transform(root_node, transformed):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    let world_matrix = w.effective_world_affine(leaf)
    expect_eq(world_matrix.tx, 1.0)
    expect_eq(world_matrix.ty, 2.0)
    var snap = w.snapshot()
    defer: snap.release()
    var snap_json = world.snapshot_to_json(snap)
    defer: snap_json.release()
    var text_value = json.render_json(snap_json)
    defer: text_value.release()
    var parsed = json.parse_json(text_value.as_str()) else as error:
        expect(false, "snapshot parse failed")
        return
    defer: parsed.release()
    var restored_snapshot = world.snapshot_from_json(ptr_of(parsed), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: restored_snapshot.release()
    var restored = world.restore_world_from_snapshot(restored_snapshot, ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: restored.release()
    expect_eq(restored.node_count(), depth)
    let restored_leaf = restored.find_node("n399") else:
        expect(false, "restored leaf missing")
        return
    let restored_matrix = restored.effective_world_affine(restored_leaf)
    expect_eq(restored_matrix.tx, 1.0)
    expect_eq(restored_matrix.ty, 2.0)

@[test]
function test_text_component_ownership_and_churn() -> void:
    var registry = load_registry(TEXT_DESC)
    defer: registry.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    var cycle: ptr_uint = 0
    while cycle < 30:
        let spawned = w.spawn_node("label", "Label") else as failure:
            failure.release()
            expect(false, "spawn failed")
            return
        match w.add_component(spawned, "demo.label"):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                expect(false, "add text component failed")
        var field = value.field_text("initial")
        match w.set_field_value(spawned, "demo.label", "label.text", field):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
        field.release()
        var replacement = value.field_text("replacement-value")
        match w.set_field_value(spawned, "demo.label", "label.text", replacement):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
        replacement.release()
        var read_value = w.get_text_field(spawned, "demo.label", "label.text") else:
            expect(false, "text field missing")
            return
        expect_eq(read_value.as_str(), "replacement-value")
        read_value.release()
        var snapshot = w.snapshot()
        defer: snapshot.release()
        var snap_json = world.snapshot_to_json(snapshot)
        defer: snap_json.release()
        var text_value = json.render_json(snap_json)
        defer: text_value.release()
        expect(text_value.as_str().contains_substring("replacement-value"))
        match w.destroy_node(spawned):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
                expect(false, "destroy text node failed")
        cycle += 1
    expect_eq(w.node_count(), 0)
    var owner = value.field_text("owned text")
    var copy = owner.clone()
    expect_eq(copy.equals(owner), true)
    owner.release()
    copy.release()

@[test]
function test_failed_scene_load_leaves_world_untouched() -> void:
    clear_hook_log()
    defer: clear_hook_log()
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    var doc = load_scene(TREE_SCENE, ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    register_all_hooks(ref_of(w))
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "baseline scene failed")
            return
    clear_hook_log()
    let before_trace = w.trace.len()
    let parent = w.find_node("parent") else:
        expect(false, "parent missing")
        return
    match w.instantiate_scene(doc):
        Result.success:
            expect(false, "duplicate scene load accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DUPLICATE_ID")
            failure.error.release()
    expect_eq(w.node_count(), 2)
    var log_text = hook_log_text()
    defer: log_text.release()
    expect_eq(log_text.as_str(), "")
    expect_eq(w.trace.len(), before_trace)
    expect(w.is_alive(parent))
    var bad_doc = load_scene(DUP_COMP_SCENE, ptr_of(registry))
    defer: bad_doc.release()
    match w.instantiate_scene(bad_doc):
        Result.success:
            expect(false, "duplicate component scene accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DUPLICATE_COMPONENT")
            failure.error.release()
    var log_text2 = hook_log_text()
    defer: log_text2.release()
    expect_eq(log_text2.as_str(), "")
    expect_eq(w.trace.len(), before_trace)
    expect_eq(w.node_count(), 2)

function report_contains(
    report: world.DeferredFlushReport,
    operation: str,
    status: str,
    code: str,
    entity: str,
) -> bool:
    var index: ptr_uint = 0
    while index < report.operations.len():
        let item_ptr = report.operations.get(index) else:
            break
        let item = unsafe: read(item_ptr)
        if item.operation.as_str().equal(operation) and item.status.as_str().equal(status) and item.code.as_str().equal(code) and item.entity.as_str().equal(entity):
            return true
        index += 1
    return false

@[test]
function test_flush_deferred_report_mixed_operations() -> void:
    var registry = load_registry(HEALTH_DESC)
    defer: registry.release()
    var doc = load_scene(TREE_SCENE, ptr_of(registry))
    defer: doc.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    match w.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "instantiate failed")
            return
    let parent = w.find_node("parent") else:
        expect(false, "parent missing")
        return
    let child = w.find_node("child") else:
        expect(false, "child missing")
        return
    let tr = transform.Transform2D(x = 4.0, y = 0.0, rotation = 0.0, scale_x = 1.0, scale_y = 1.0)
    match w.set_local_transform(parent, tr):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "initial transform failed")
    w.begin_query()
    expect(w.remove_local_transform(parent))
    expect(w.remove_local_transform(parent))
    var parent_value = value.field_int(75)
    match w.set_field_value(parent, "demo.health", "hp.current", parent_value):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "parent deferred set failed")
    parent_value.release()
    expect(w.remove_component(child, "demo.health"))
    var child_value = value.field_int(77)
    match w.set_field_value(child, "demo.health", "hp.current", child_value):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "child deferred set failed")
    child_value.release()
    let ghost = w.spawn_node("ghost", "Ghost") else as failure:
        failure.release()
        expect(false, "ghost spawn failed")
        return
    let doomed = w.spawn_node("doomed", "Doomed") else as failure:
        failure.release()
        expect(false, "doomed spawn failed")
        return
    match w.destroy_node(doomed):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "doomed destroy queue failed")
    var no_flush = w.flush_deferred_report()
    defer: no_flush.release()
    expect_eq(no_flush.applied, 0)
    expect_eq(no_flush.rejected, 0)
    expect_eq(no_flush.skipped, 0)
    w.end_query()
    var report = w.flush_deferred_report()
    defer: report.release()
    expect_eq(report.applied, 5)
    expect_eq(report.rejected, 1)
    expect_eq(report.skipped, 2)
    expect(report_contains(report, "component_remove", "applied", "", "child"))
    expect(report_contains(report, "field_set", "applied", "", "parent"))
    expect(report_contains(report, "field_set", "rejected", "BOBA_MISSING_COMPONENT", "child"))
    expect(report_contains(report, "transform_remove", "applied", "", "parent"))
    expect(report_contains(report, "transform_remove", "skipped", "BOBA_NO_CHANGE", "parent"))
    expect(report_contains(report, "spawn", "applied", "", "ghost"))
    expect(report_contains(report, "spawn", "skipped", "BOBA_ENTITY_DESTROYED", "doomed"))
    expect_eq(w.has_component(child, "demo.health"), false)
    expect_eq(w.get_int_field(parent, "demo.health", "hp.current"), Option[long].some(value = 75))
    match w.find_node("ghost"):
        Option.some:
            pass
        Option.none:
            expect(false, "ghost spawn not flushed")
    match w.find_node("doomed"):
        Option.some:
            expect(false, "destroyed pending spawn still present")
        Option.none:
            pass
    # Legacy count wrapper still reports only applied operations.
    w.begin_query()
    var legacy_value = value.field_int(12)
    match w.set_field_value(parent, "demo.health", "hp.current", legacy_value):
        Result.success:
            pass
        Result.failure:
            expect(false, "legacy deferred set failed")
    legacy_value.release()
    var child_gone = value.field_int(1)
    match w.set_field_value(child, "demo.health", "hp.current", child_gone):
        Result.success:
            pass
        Result.failure:
            expect(false, "missing-component deferred set should queue")
    child_gone.release()
    w.end_query()
    expect_eq(w.flush_deferred(), 1)
    # One-shot report retains rejection and destruction diagnostics.
    w.begin_query()
    var holder = w.spawn_node("holder", "Holder") else as failure:
        failure.release()
        expect(false, "holder spawn failed")
        return
    w.end_query()
    var spawn_report = w.flush_deferred_report()
    defer: spawn_report.release()
    expect_eq(spawn_report.applied, 1)
    var text_registry = load_registry(TEXT_DESC)
    defer: text_registry.release()
    var text_world = world.World.create(ptr_of(text_registry))
    defer: text_world.release()
    let text_holder = text_world.spawn_node("labeler", "Labeler") else as failure:
        failure.release()
        expect(false, "text holder spawn failed")
        return
    text_world.begin_query()
    match text_world.add_component(text_holder, "demo.label"):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "first deferred add failed")
    match text_world.add_component(text_holder, "demo.label"):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "second deferred add should queue")
    text_world.end_query()
    var add_report = text_world.flush_deferred_report()
    defer: add_report.release()
    expect_eq(add_report.applied, 1)
    expect_eq(add_report.rejected, 1)
    expect(report_contains(add_report, "component_add", "applied", "", "labeler"))
    expect(report_contains(add_report, "component_add", "rejected", "BOBA_COMPONENT_EXISTS", "labeler"))
    expect_eq(text_world.has_component(text_holder, "demo.label"), true)
    text_world.begin_query()
    var label_value = value.field_text("doomed")
    match text_world.set_field_value(text_holder, "demo.label", "label.text", label_value):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "text set queue failed")
    label_value.release()
    match text_world.destroy_node(text_holder):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            expect(false, "text destroy queue failed")
    text_world.end_query()
    var destroy_report = text_world.flush_deferred_report()
    defer: destroy_report.release()
    expect_eq(destroy_report.applied, 1)
    expect_eq(destroy_report.skipped, 1)
    expect(report_contains(destroy_report, "destroy", "applied", "", "labeler"))
    expect(report_contains(destroy_report, "field_set", "skipped", "BOBA_ENTITY_DESTROYED", "labeler"))
    let _ = holder
