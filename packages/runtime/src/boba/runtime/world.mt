## Boba world: generational node handles, hierarchy, optional 2D transforms,
## typed component columns backed by std.component_table, lifecycle hooks,
## mutation tracing, and deferred changes during queries.

import std.component_table as component_table
import std.entity as entity
import std.fmt as fmt
import std.map as map_mod
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.events as events
import boba.runtime.json as json_mod
import boba.runtime.resource as resource_mod
import boba.runtime.rng as rng_mod
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.transform as transform_mod
import boba.runtime.value as value_mod


var global_world_token: ulong = 0ul


function allocate_world_token() -> ulong:
    global_world_token += 1ul
    return global_world_token


public struct EntityKey:
    index: uint
    generation: uint


public struct NodeHandle:
    world: ulong
    index: uint
    generation: uint


public type BehaviorCallback = fn(world: ref[World], node: NodeHandle) -> void


public struct BehaviorHooks:
    has_create: bool
    on_create: BehaviorCallback
    has_ready: bool
    on_ready: BehaviorCallback
    has_enable: bool
    on_enable: BehaviorCallback
    has_disable: bool
    on_disable: BehaviorCallback
    has_destroy: bool
    on_destroy: BehaviorCallback
    has_update: bool
    on_update: BehaviorCallback


struct BehaviorBinding:
    component_type: string.String
    hooks: BehaviorHooks


struct NodeRow:
    id: string.String
    name: string.String
    has_parent: bool
    parent_index: uint
    parent_generation: uint
    children: vec.Vec[EntityKey]
    local_enabled: bool
    effective_enabled: bool
    pending_destroy: bool
    pending_spawn: bool


struct ComponentBag:
    values: vec.Vec[value_mod.FieldValue]


struct ComponentColumn:
    type_id: string.String
    rows: component_table.ComponentTable[ComponentBag]
    field_count: ptr_uint


struct DeferredDestroy:
    key: EntityKey
    id: string.String


struct DeferredSpawn:
    key: EntityKey
    id: string.String


struct DeferredSet:
    key: EntityKey
    entity_id: string.String
    component_id: string.String
    field_id: string.String
    value: value_mod.FieldValue


public struct DeferredOperation:
    operation: string.String
    status: string.String
    code: string.String
    message: string.String
    entity: string.String
    component: string.String
    field: string.String


public struct DeferredFlushReport:
    applied: ptr_uint
    rejected: ptr_uint
    skipped: ptr_uint
    operations: vec.Vec[DeferredOperation]


public struct BehaviorUpdateReport:
    updated: ptr_uint
    flushed: DeferredFlushReport


struct DeferredComponentChange:
    key: EntityKey
    entity_id: string.String
    component_id: string.String
    adding: bool


struct DeferredTransformChange:
    key: EntityKey
    entity_id: string.String
    present: bool
    transform: transform_mod.Transform2D


public struct MutationCause:
    actor: str
    source_action: str
    system: str
    parent_sequence: long


public struct MutationRecord:
    before: long
    after: long
    event_sequence: long


public struct SnapshotField:
    id: string.String
    value: value_mod.FieldValue


public struct SnapshotComponent:
    type_id: string.String
    fields: vec.Vec[SnapshotField]


public struct SnapshotNode:
    id: string.String
    name: string.String
    has_parent: bool
    parent_id: string.String
    local_enabled: bool
    effective_enabled: bool
    has_transform: bool
    transform: transform_mod.Transform2D
    components: vec.Vec[SnapshotComponent]


public struct WorldSnapshot:
    tick: long
    rng_algorithm: string.String
    rng_state: ulong
    rng_increment: ulong
    resources_fingerprint: string.String
    nodes: vec.Vec[SnapshotNode]


extending SnapshotField:
    public editable function release() -> void:
        this.id.release()
        this.value.release()


extending SnapshotComponent:
    public editable function release() -> void:
        this.type_id.release()
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.fields.release()


extending SnapshotNode:
    public editable function release() -> void:
        this.id.release()
        this.parent_id.release()
        this.name.release()
        var index: ptr_uint = 0
        while index < this.components.len():
            let item = this.components.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.components.release()


extending WorldSnapshot:
    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.nodes.len():
            let item = this.nodes.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.nodes.release()
        this.rng_algorithm.release()
        this.resources_fingerprint.release()

    public function find_node_index(id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.nodes.len():
            let item = this.nodes.get(index) else:
                break
            if unsafe: read(item).id.as_str().equal(id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()


struct SubtreeEntry:
    handle: NodeHandle
    parent_effective: bool


public struct World:
    token: ulong
    tick: long
    rng: rng_mod.DeterministicRng
    entities: entity.EntityAllocator
    slot_seen: vec.Vec[bool]
    nodes: component_table.ComponentTable[NodeRow]
    node_ids: map_mod.Map[str, ptr_uint]
    transforms: component_table.ComponentTable[transform_mod.Transform2D]
    world_transforms: component_table.ComponentTable[transform_mod.Affine2D]
    transform_dirty: bool
    columns: vec.Vec[ComponentColumn]
    behaviors: vec.Vec[BehaviorBinding]
    trace: events.TraceLog
    domain_events: events.DomainEventQueue
    query_depth: int
    deferred_spawns: vec.Vec[DeferredSpawn]
    deferred_destroys: vec.Vec[DeferredDestroy]
    deferred_components: vec.Vec[DeferredComponentChange]
    deferred_transforms: vec.Vec[DeferredTransformChange]
    deferred_sets: vec.Vec[DeferredSet]
    resources: resource_mod.ResourceCatalog
    resources_fingerprint: string.String
    schema: ptr[schema_mod.SchemaRegistry]?


function behavior_noop(world: ref[World], node: NodeHandle) -> void:
    let _ = world
    let _ = node


public function empty_behavior_hooks() -> BehaviorHooks:
    return BehaviorHooks(
        has_create = false,
        on_create = behavior_noop,
        has_ready = false,
        on_ready = behavior_noop,
        has_enable = false,
        on_enable = behavior_noop,
        has_disable = false,
        on_disable = behavior_noop,
        has_destroy = false,
        on_destroy = behavior_noop,
        has_update = false,
        on_update = behavior_noop,
    )


function make_handle(token: ulong, key: EntityKey) -> NodeHandle:
    return NodeHandle(world = token, index = key.index, generation = key.generation)


function key_of(handle: NodeHandle) -> EntityKey:
    return EntityKey(index = handle.index, generation = handle.generation)


function handle_equal(left: NodeHandle, right: NodeHandle) -> bool:
    return left.world == right.world and left.index == right.index and left.generation == right.generation


function entity_of(key: EntityKey) -> entity.Entity:
    return entity.Entity(index = key.index, generation = key.generation)


function long_text(input: long) -> string.String:
    var text = string.String.create()
    fmt.append_long(ref_of(text), input)
    return text


extending DeferredDestroy:
    public editable function release() -> void:
        this.id.release()


extending DeferredSpawn:
    public editable function release() -> void:
        this.id.release()


extending DeferredSet:
    public editable function release() -> void:
        this.entity_id.release()
        this.component_id.release()
        this.field_id.release()
        this.value.release()


extending DeferredOperation:
    public editable function release() -> void:
        this.operation.release()
        this.status.release()
        this.code.release()
        this.message.release()
        this.entity.release()
        this.component.release()
        this.field.release()


extending DeferredFlushReport:
    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.operations.len():
            let item = this.operations.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.operations.release()


extending BehaviorUpdateReport:
    public editable function release() -> void:
        this.flushed.release()


extending DeferredComponentChange:
    public editable function release() -> void:
        this.entity_id.release()
        this.component_id.release()


extending DeferredTransformChange:
    public editable function release() -> void:
        this.entity_id.release()


extending NodeRow:
    public editable function release() -> void:
        this.id.release()
        this.name.release()
        this.children.release()


extending ComponentBag:
    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.values.len():
            let item = this.values.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.values.release()


extending ComponentColumn:
    public editable function release() -> void:
        var offset: ptr_uint = 0
        while true:
            let index = this.rows.next_present(offset) else:
                break
            let bag_ptr = this.rows.get(uint<-index) else:
                offset = index + 1
                continue
            unsafe: read(bag_ptr).release()
            offset = index + 1
        this.rows.release()
        this.type_id.release()


extending BehaviorBinding:
    public editable function release() -> void:
        this.component_type.release()


function handle_id_less(world: ref[World], left: NodeHandle, right: NodeHandle) -> bool:
    let left_id = match world.node_id(left):
        Option.some as found: found.value
        Option.none: ""
    let right_id = match world.node_id(right):
        Option.some as found: found.value
        Option.none: ""
    return left_id.compare(right_id) <= 0


function sort_handles_by_id(world: ref[World], handles: ref[vec.Vec[NodeHandle]]) -> void:
    let count = handles.len()
    if count <= 1:
        return
    var temp = vec.Vec[NodeHandle].with_capacity(count)
    defer: temp.release()
    var fill: ptr_uint = 0
    while fill < count:
        temp.push(NodeHandle(world = 0, index = 0, generation = 0))
        fill += 1
    let data = handles.get(0) else:
        return
    let temp_data = temp.get(0) else:
        return
    var width: ptr_uint = 1
    while width < count:
        var start: ptr_uint = 0
        while start < count:
            var mid = start + width
            if mid > count:
                mid = count
            var end = start + width + width
            if end > count:
                end = count
            var left_index = start
            var right_index = mid
            var write_index = start
            while left_index < mid and right_index < end:
                let left_item = unsafe: read(data + left_index)
                let right_item = unsafe: read(data + right_index)
                if handle_id_less(ref_of(world), left_item, right_item):
                    unsafe: read(temp_data + write_index) = left_item
                    left_index += 1
                else:
                    unsafe: read(temp_data + write_index) = right_item
                    right_index += 1
                write_index += 1
            while left_index < mid:
                unsafe: read(temp_data + write_index) = read(data + left_index)
                left_index += 1
                write_index += 1
            while right_index < end:
                unsafe: read(temp_data + write_index) = read(data + right_index)
                right_index += 1
                write_index += 1
            start = end
        var copy_index: ptr_uint = 0
        while copy_index < count:
            unsafe: read(data + copy_index) = read(temp_data + copy_index)
            copy_index += 1
        width = width + width


function push_deferred_operation(
    report: ref[DeferredFlushReport],
    operation: str,
    status: str,
    code: str,
    message: str,
    entity: str,
    component: str,
    field: str,
) -> void:
    report.operations.push(DeferredOperation(
        operation = string.String.from_str(operation),
        status = string.String.from_str(status),
        code = string.String.from_str(code),
        message = string.String.from_str(message),
        entity = string.String.from_str(entity),
        component = string.String.from_str(component),
        field = string.String.from_str(field),
    ))


extending World:
    public static function create(schema_ptr: ptr[schema_mod.SchemaRegistry]) -> World:
        return World(
            token = allocate_world_token(),
            tick = 0,
            rng = rng_mod.rng_from_seed(0ul),
            entities = entity.EntityAllocator.create(),
            slot_seen = vec.Vec[bool].create(),
            nodes = component_table.ComponentTable[NodeRow].create(),
            node_ids = map_mod.Map[str, ptr_uint].create(),
            transforms = component_table.ComponentTable[transform_mod.Transform2D].create(),
            world_transforms = component_table.ComponentTable[transform_mod.Affine2D].create(),
            transform_dirty = true,
            columns = vec.Vec[ComponentColumn].create(),
            behaviors = vec.Vec[BehaviorBinding].create(),
            trace = events.TraceLog.create(events.DEFAULT_TRACE_CAPACITY),
            domain_events = events.DomainEventQueue.create(1024z),
            query_depth = 0,
            deferred_spawns = vec.Vec[DeferredSpawn].create(),
            deferred_destroys = vec.Vec[DeferredDestroy].create(),
            deferred_components = vec.Vec[DeferredComponentChange].create(),
            deferred_transforms = vec.Vec[DeferredTransformChange].create(),
            deferred_sets = vec.Vec[DeferredSet].create(),
            resources = resource_mod.ResourceCatalog.create(),
            resources_fingerprint = string.String.create(),
            schema = schema_ptr,
        )

    public editable function release() -> void:
        var offset: ptr_uint = 0
        while true:
            let index = this.nodes.next_present(offset) else:
                break
            let row_ptr = this.nodes.get(uint<-index) else:
                offset = index + 1
                continue
            unsafe: read(row_ptr).release()
            offset = index + 1
        this.node_ids.release()
        this.nodes.release()
        this.transforms.release()
        this.world_transforms.release()
        var cindex: ptr_uint = 0
        while cindex < this.columns.len():
            let item = this.columns.get(cindex) else:
                break
            unsafe: read(item).release()
            cindex += 1
        this.columns.release()
        var bindex: ptr_uint = 0
        while bindex < this.behaviors.len():
            let item = this.behaviors.get(bindex) else:
                break
            unsafe: read(item).release()
            bindex += 1
        this.behaviors.release()
        this.trace.release()
        this.domain_events.release()
        var dsindex: ptr_uint = 0
        while dsindex < this.deferred_spawns.len():
            let item = this.deferred_spawns.get(dsindex) else:
                break
            unsafe: read(item).release()
            dsindex += 1
        this.deferred_spawns.release()
        var ddindex: ptr_uint = 0
        while ddindex < this.deferred_destroys.len():
            let item = this.deferred_destroys.get(ddindex) else:
                break
            unsafe: read(item).release()
            ddindex += 1
        this.deferred_destroys.release()
        var ccindex: ptr_uint = 0
        while ccindex < this.deferred_components.len():
            let item = this.deferred_components.get(ccindex) else:
                break
            unsafe: read(item).release()
            ccindex += 1
        this.deferred_components.release()
        var ctindex: ptr_uint = 0
        while ctindex < this.deferred_transforms.len():
            let item = this.deferred_transforms.get(ctindex) else:
                break
            unsafe: read(item).release()
            ctindex += 1
        this.deferred_transforms.release()
        var sindex: ptr_uint = 0
        while sindex < this.deferred_sets.len():
            let item = this.deferred_sets.get(sindex) else:
                break
            unsafe: read(item).release()
            sindex += 1
        this.deferred_sets.release()
        this.slot_seen.release()
        this.entities.release()
        this.resources.release()
        this.resources_fingerprint.release()

    public editable function set_resources_fingerprint(fingerprint: str) -> void:
        this.resources_fingerprint.clear()
        this.resources_fingerprint.append(fingerprint)

    public editable function set_tick(tick_value: long) -> void:
        this.tick = tick_value

    public editable function seed_rng(seed: ulong) -> void:
        this.rng = rng_mod.rng_from_seed(seed)

    public function schema_ptr() -> ptr[schema_mod.SchemaRegistry]?:
        return this.schema

    function validate_live_resource_bindings(
        catalog: ptr[resource_mod.ResourceCatalog],
        registry: ptr[schema_mod.SchemaRegistry],
    ) -> Result[bool, errors.RuntimeError]:
        var offset: ptr_uint = 0
        while true:
            let index = this.nodes.next_present(offset) else:
                break
            offset = index + 1
            let row_ptr = this.nodes.get(uint<-index) else:
                continue
            let row_id = unsafe: read(row_ptr).id.as_str()
            var cindex: ptr_uint = 0
            while cindex < this.columns.len():
                let cp = this.columns.get(cindex) else:
                    break
                let column = unsafe: read(cp)
                if not column.rows.has(uint<-index):
                    cindex += 1
                    continue
                let def_ptr = unsafe: read(registry).find_component(column.type_id.as_str()) else:
                    cindex += 1
                    continue
                let def_fields = unsafe: read(def_ptr).fields
                let bag_ptr = column.rows.get(uint<-index)
                if bag_ptr == null:
                    cindex += 1
                    continue
                let bag = unsafe: read(bag_ptr)
                var findex: ptr_uint = 0
                while findex < def_fields.len() and findex < bag.values.len():
                    let fd_ptr = def_fields.get(findex) else:
                        break
                    let val_ptr = bag.values.get(findex) else:
                        break
                    let fd = unsafe: read(fd_ptr)
                    if fd.kind == value_mod.FieldKind.reference:
                        let dest_id = unsafe: read(val_ptr).text_value.as_str()
                        let dest_entry = unsafe: read(catalog).find_entry(dest_id) else:
                            var message = string.String.create()
                            message.append("live node '")
                            message.append(row_id)
                            message.append("' component '")
                            message.append(column.type_id.as_str())
                            message.append("' field '")
                            message.append(fd.id.as_str())
                            message.append("' references missing asset '")
                            message.append(dest_id)
                            message.append("'")
                            return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                                code = string.String.from_str("BOBA_RESOURCE_MISSING_REFERENCE"),
                                message = message,
                            ))
                        let dest_type = unsafe: read(dest_entry).type_id.as_str()
                        if not dest_type.equal(fd.reference_type_id.as_str()):
                            var message = string.String.create()
                            message.append("live node '")
                            message.append(row_id)
                            message.append("' component '")
                            message.append(column.type_id.as_str())
                            message.append("' field '")
                            message.append(fd.id.as_str())
                            message.append("' expects resource type '")
                            message.append(fd.reference_type_id.as_str())
                            message.append("' but '")
                            message.append(dest_id)
                            message.append("' has type '")
                            message.append(dest_type)
                            message.append("'")
                            return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                                code = string.String.from_str("BOBA_RESOURCE_WRONG_TYPE"),
                                message = message,
                            ))
                    findex += 1
                cindex += 1
        return Result[bool, errors.RuntimeError].success(value = true)

    public editable function attach_resource_catalog(catalog: ptr[resource_mod.ResourceCatalog]) -> Result[bool, errors.RuntimeError]:
        let registry = this.schema else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        var cloned = resource_mod.clone_resource_catalog(catalog, registry) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        var fingerprint = resource_mod.resource_catalog_fingerprint(ptr_of(cloned), registry) else as failure:
            cloned.release()
            return Result[bool, errors.RuntimeError].failure(error = failure)
        var bindings_ok = true
        match this.validate_live_resource_bindings(ptr_of(cloned), registry):
            Result.success:
                pass
            Result.failure as failure:
                bindings_ok = false
                cloned.release()
                fingerprint.release()
                return Result[bool, errors.RuntimeError].failure(error = failure.error)
        let _ = bindings_ok
        this.resources.release()
        this.resources = cloned
        this.resources_fingerprint.release()
        this.resources_fingerprint = fingerprint
        return Result[bool, errors.RuntimeError].success(value = true)

    public function resolve_resource(resource_id: str, expected_type: str) -> Result[resource_mod.ResolvedResource, errors.RuntimeError]:
        let registry = this.schema else:
            return Result[resource_mod.ResolvedResource, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        var resolved = resource_mod.resolve_resource_catalog(ptr_of(this.resources), resource_id, registry) else as failure:
            return Result[resource_mod.ResolvedResource, errors.RuntimeError].failure(error = failure)
        if not resolved.type_id.as_str().equal(expected_type):
            var message = string.String.create()
            message.append("resource '")
            message.append(resource_id)
            message.append("' has type '")
            message.append(resolved.type_id.as_str())
            message.append("' but expected type '")
            message.append(expected_type)
            message.append("'")
            resolved.release()
            return Result[resource_mod.ResolvedResource, errors.RuntimeError].failure(
                error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_RESOURCE_WRONG_TYPE"),
                    message = message,
                ),
            )
        return Result[resource_mod.ResolvedResource, errors.RuntimeError].success(value = resolved)

    public function get_resource_field_value(
        resource_id: str,
        expected_type: str,
        field_id: str,
    ) -> Result[value_mod.FieldValue, errors.RuntimeError]:
        var resolved = this.resolve_resource(resource_id, expected_type) else as failure:
            return Result[value_mod.FieldValue, errors.RuntimeError].failure(error = failure)
        defer: resolved.release()
        let field = resolved.find_field(field_id) else:
            var message = string.String.create()
            message.append("resource '")
            message.append(resource_id)
            message.append("' has no field '")
            message.append(field_id)
            message.append("'")
            return Result[value_mod.FieldValue, errors.RuntimeError].failure(
                error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_UNKNOWN_FIELD"),
                    message = message,
                ),
            )
        return Result[value_mod.FieldValue, errors.RuntimeError].success(value = unsafe: read(field).value.clone())

    public editable function register_behavior(component_type: str, hooks: BehaviorHooks) -> void:
        var index: ptr_uint = 0
        while index < this.behaviors.len():
            let item = this.behaviors.get(index) else:
                break
            if unsafe: read(item).component_type.as_str().equal(component_type):
                unsafe: read(item).hooks = hooks
                return
            index += 1
        this.behaviors.push(BehaviorBinding(
            component_type = string.String.from_str(component_type),
            hooks = hooks,
        ))

    editable function alloc_entity_key() -> EntityKey:
        while true:
            let spawned = this.entities.spawn()
            let index = ptr_uint<-spawned.index
            while this.slot_seen.len() <= index:
                this.slot_seen.push(false)
            let seen_ptr = this.slot_seen.get(index) else:
                return EntityKey(index = spawned.index, generation = spawned.generation)
            if unsafe: read(seen_ptr) and spawned.generation == 0u:
                let alive_ptr = this.entities.alive.get(index) else:
                    return EntityKey(index = spawned.index, generation = spawned.generation)
                unsafe: read(alive_ptr) = false
                if this.entities.live_count > 0:
                    this.entities.live_count -= 1
                continue
            unsafe: read(seen_ptr) = true
            return EntityKey(index = spawned.index, generation = spawned.generation)

    function handle_resolves(handle: NodeHandle) -> bool:
        if handle.world != this.token:
            return false
        if not this.entities.is_alive(entity.Entity(index = handle.index, generation = handle.generation)):
            return false
        return this.nodes.has(handle.index)

    public function is_alive(handle: NodeHandle) -> bool:
        if not this.handle_resolves(handle):
            return false
        let row_ptr = this.nodes.get(handle.index) else:
            return false
        let row = unsafe: read(row_ptr)
        return not row.pending_destroy and not row.pending_spawn

    function row_ptr(handle: NodeHandle) -> ptr[NodeRow]?:
        if not this.handle_resolves(handle):
            return null
        return this.nodes.get(handle.index)

    public function node_id(handle: NodeHandle) -> Option[str]:
        let row = this.row_ptr(handle) else:
            return Option[str].none()
        return Option[str].some(value = unsafe: read(row).id.as_str())

    public function node_name(handle: NodeHandle) -> Option[str]:
        let row = this.row_ptr(handle) else:
            return Option[str].none()
        return Option[str].some(value = unsafe: read(row).name.as_str())

    public function find_node(scene_id: str) -> Option[NodeHandle]:
        let index_ptr = this.node_ids.get(scene_id) else:
            return Option[NodeHandle].none()
        let index = unsafe: read(index_ptr)
        let row_ptr = this.nodes.get(uint<-index) else:
            return Option[NodeHandle].none()
        let row = unsafe: read(row_ptr)
        if row.pending_destroy or row.pending_spawn:
            return Option[NodeHandle].none()
        let key = EntityKey(index = uint<-index, generation = this.entity_generation(uint<-index))
        return Option[NodeHandle].some(value = make_handle(this.token, key))

    public function node_count() -> ptr_uint:
        var count: ptr_uint = 0
        var offset: ptr_uint = 0
        while true:
            let index = this.nodes.next_present(offset) else:
                break
            let row_ptr = this.nodes.get(uint<-index) else:
                offset = index + 1
                continue
            let row = unsafe: read(row_ptr)
            if not row.pending_destroy and not row.pending_spawn:
                count += 1
            offset = index + 1
        return count

    public function live_handles() -> vec.Vec[NodeHandle]:
        var result = vec.Vec[NodeHandle].create()
        var offset: ptr_uint = 0
        while true:
            let index = this.nodes.next_present(offset) else:
                break
            let row_ptr = this.nodes.get(uint<-index) else:
                offset = index + 1
                continue
            let row = unsafe: read(row_ptr)
            if not row.pending_destroy and not row.pending_spawn:
                let generation = this.entity_generation(uint<-index)
                result.push(make_handle(this.token, EntityKey(index = uint<-index, generation = generation)))
            offset = index + 1
        return result

    function entity_generation(index: uint) -> uint:
        let gp = this.entities.generations.get(ptr_uint<-index) else:
            return 0u
        return unsafe: read(gp)

    public function parent_of(handle: NodeHandle) -> Option[NodeHandle]:
        let row = this.row_ptr(handle) else:
            return Option[NodeHandle].none()
        let data = unsafe: read(row)
        if not data.has_parent:
            return Option[NodeHandle].none()
        return Option[NodeHandle].some(value = NodeHandle(
            world = this.token,
            index = data.parent_index,
            generation = data.parent_generation,
        ))

    public function children_of(handle: NodeHandle) -> Option[vec.Vec[NodeHandle]]:
        let row = this.row_ptr(handle) else:
            return Option[vec.Vec[NodeHandle]].none()
        var result = vec.Vec[NodeHandle].create()
        let data = unsafe: read(row)
        var index: ptr_uint = 0
        while index < data.children.len():
            let child_ptr = data.children.get(index) else:
                break
            let key = unsafe: read(child_ptr)
            let child = make_handle(this.token, key)
            if this.handle_resolves(child):
                let child_row_p = this.nodes.get(child.index) else:
                    index += 1
                    continue
                let child_row = unsafe: read(child_row_p)
                if not child_row.pending_destroy and not child_row.pending_spawn:
                    result.push(child)
            index += 1
        return Option[vec.Vec[NodeHandle]].some(value = result)

    public editable function spawn_node(scene_id: str, display_name: str) -> Result[NodeHandle, errors.RuntimeError]:
        if this.node_ids.contains(scene_id):
            return Result[NodeHandle, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_DUPLICATE_ID", "duplicate node id"),
            )
        let key = this.alloc_entity_key()
        let handle = make_handle(this.token, key)
        var row = NodeRow(
            id = string.String.from_str(scene_id),
            name = string.String.from_str(display_name),
            has_parent = false,
            parent_index = 0,
            parent_generation = 0,
            children = vec.Vec[EntityKey].create(),
            local_enabled = true,
            effective_enabled = true,
            pending_destroy = false,
            pending_spawn = this.query_depth > 0,
        )
        this.nodes.set(key.index, row)
        let inserted_row = this.nodes.get(key.index) else:
            return Result[NodeHandle, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_INTERNAL", "inserted node row missing"),
            )
        let _ = this.node_ids.set(unsafe: read(inserted_row).id.as_str(), key.index)
        if this.query_depth > 0:
            this.deferred_spawns.push(DeferredSpawn(
                key = key,
                id = string.String.from_str(scene_id),
            ))
        else:
            this.run_spawn_lifecycle(handle)
        return Result[NodeHandle, errors.RuntimeError].success(value = handle)

    function lifecycle_node_present(handle: NodeHandle) -> bool:
        let row = this.row_ptr(handle) else:
            return false
        let data = unsafe: read(row)
        return not data.pending_destroy

    editable function run_spawn_lifecycle(handle: NodeHandle) -> void:
        if not this.lifecycle_node_present(handle):
            return
        this.invoke_node_hooks(handle, 0)
        this.emit_lifecycle(handle, "create")
        if not this.lifecycle_node_present(handle):
            return
        this.invoke_node_hooks(handle, 1)
        this.emit_lifecycle(handle, "ready")
        if not this.lifecycle_node_present(handle):
            return
        this.invoke_node_hooks(handle, 2)
        this.emit_lifecycle(handle, "enable")

    editable function emit_lifecycle(handle: NodeHandle, code: str) -> void:
        let row = this.row_ptr(handle) else:
            return
        let id_text = unsafe: read(row).id.as_str()
        let _ = this.trace.record(
            this.tick,
            "world",
            id_text,
            "",
            -1,
            "lifecycle",
            code,
            "",
            "",
            "",
            "",
        )

    editable function invoke_node_hooks(handle: NodeHandle, phase: int) -> void:
        if this.row_ptr(handle) == null:
            return
        if phase == 5 and not this.is_alive(handle):
            return
        var column_index: ptr_uint = 0
        while column_index < this.columns.len():
            let column_ptr = this.columns.get(column_index) else:
                break
            let column_type_id = unsafe: read(column_ptr).type_id.as_str()
            if unsafe: read(column_ptr).rows.has(handle.index):
                var binding_index: ptr_uint = 0
                while binding_index < this.behaviors.len():
                    let binding_ptr = this.behaviors.get(binding_index) else:
                        break
                    let binding = unsafe: read(binding_ptr)
                    if binding.component_type.as_str().equal(column_type_id):
                        let hooks = binding.hooks
                        if phase == 0 and hooks.has_create:
                            hooks.on_create(ref_of(this), handle)
                        else if phase == 1 and hooks.has_ready:
                            hooks.on_ready(ref_of(this), handle)
                        else if phase == 2 and hooks.has_enable:
                            hooks.on_enable(ref_of(this), handle)
                        else if phase == 3 and hooks.has_disable:
                            hooks.on_disable(ref_of(this), handle)
                        else if phase == 4 and hooks.has_destroy:
                            hooks.on_destroy(ref_of(this), handle)
                        else if phase == 5 and hooks.has_update:
                            hooks.on_update(ref_of(this), handle)
                        if this.row_ptr(handle) == null:
                            return
                    binding_index += 1
            column_index += 1

    editable function remove_from_parent(handle: NodeHandle) -> void:
        let row = this.row_ptr(handle) else:
            return
        let data = unsafe: read(row)
        if not data.has_parent:
            return
        let parent_handle = NodeHandle(
            world = this.token,
            index = data.parent_index,
            generation = data.parent_generation,
        )
        let parent_row = this.row_ptr(parent_handle) else:
            return
        var index: ptr_uint = 0
        while index < unsafe: read(parent_row).children.len():
            let child_ptr = unsafe: read(parent_row).children.get(index) else:
                break
            let child_key = unsafe: read(child_ptr)
            if child_key.index == handle.index and child_key.generation == handle.generation:
                let removed = unsafe: read(parent_row).children.remove(index)
                match removed:
                    Option.some as removed_value:
                        let _ = removed_value
                    Option.none:
                        pass
                break
            index += 1

    function bool_at(values: ref[vec.Vec[bool]], index: ptr_uint) -> bool:
        let value_ptr = values.get(index) else:
            return false
        return unsafe: read(value_ptr)

    editable function emit_effective_transitions(
        subtree: ref[vec.Vec[NodeHandle]],
        old_effective: ref[vec.Vec[bool]],
    ) -> void:
        var reverse: ptr_uint = subtree.len()
        while reverse > 0:
            reverse -= 1
            let node_ptr = subtree.get(reverse) else:
                break
            let node = unsafe: read(node_ptr)
            let old_active = this.bool_at(old_effective, reverse)
            if old_active and not this.node_effective(node):
                this.invoke_node_hooks(node, 3)
                this.emit_lifecycle(node, "disable")
        var index: ptr_uint = 0
        while index < subtree.len():
            let node_ptr = subtree.get(index) else:
                break
            let node = unsafe: read(node_ptr)
            let old_active = this.bool_at(old_effective, index)
            let now_active = this.node_effective(node)
            if not old_active and now_active:
                this.invoke_node_hooks(node, 2)
                this.emit_lifecycle(node, "enable")
            index += 1

    function capture_effective_flags(subtree: ref[vec.Vec[NodeHandle]]) -> vec.Vec[bool]:
        var effective_values = vec.Vec[bool].with_capacity(subtree.len())
        var index: ptr_uint = 0
        while index < subtree.len():
            let node_ptr = subtree.get(index) else:
                break
            effective_values.push(this.node_effective(unsafe: read(node_ptr)))
            index += 1
        return effective_values

    public editable function reparent(
        handle: NodeHandle,
        new_parent: Option[NodeHandle],
        keep_world: bool,
    ) -> Result[bool, errors.RuntimeError]:
        if not this.is_alive(handle):
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale or foreign"),
            )
        if this.query_depth > 0:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_QUERY_MODE", "reparent cannot run during a query"),
            )
        var parent_maybe: Option[NodeHandle] = Option[NodeHandle].none()
        match new_parent:
            Option.some as parent_payload:
                let candidate = parent_payload.value
                if not this.is_alive(candidate):
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_STALE_HANDLE", "new parent is stale or foreign"),
                    )
                if handle_equal(candidate, handle):
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_HIERARCHY_CYCLE", "node cannot parent itself"),
                    )
                var walk = candidate
                var steps: ptr_uint = 0
                while steps <= this.nodes.values.len():
                    if handle_equal(walk, handle):
                        return Result[bool, errors.RuntimeError].failure(
                            error = errors.make_runtime_error("BOBA_HIERARCHY_CYCLE", "reparent would create a cycle"),
                        )
                    let walk_row = this.row_ptr(walk) else:
                        break
                    let walk_data = unsafe: read(walk_row)
                    if not walk_data.has_parent:
                        break
                    walk = NodeHandle(
                        world = this.token,
                        index = walk_data.parent_index,
                        generation = walk_data.parent_generation,
                    )
                    steps += 1
                parent_maybe = Option[NodeHandle].some(value = candidate)
            Option.none:
                pass
        var new_local = transform_mod.transform_identity()
        var has_new_local = false
        if keep_world:
            let desired = this.effective_world_affine(handle)
            var parent_world = transform_mod.affine_identity()
            match parent_maybe:
                Option.some as parent_payload:
                    parent_world = this.effective_world_affine(parent_payload.value)
                Option.none:
                    pass
            let inverse_opt = transform_mod.affine_inverse(parent_world)
            match inverse_opt:
                Option.some as inverse_payload:
                    let local_affine = transform_mod.affine_compose(inverse_payload.value, desired)
                    match transform_mod.affine_decompose(local_affine):
                        Option.some as local_payload:
                            new_local = local_payload.value
                            has_new_local = true
                        Option.none:
                            return Result[bool, errors.RuntimeError].failure(
                                error = errors.make_runtime_error(
                                    "BOBA_TRANSFORM_UNREPRESENTABLE",
                                    "keep-world reparent requires an unrepresentable transform (shear)",
                                ),
                            )
                Option.none:
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_TRANSFORM_SINGULAR", "parent transform is singular"),
                    )
        var moved_subtree = this.collect_subtree_preorder(handle)
        defer: moved_subtree.release()
        var old_effective = this.capture_effective_flags(ref_of(moved_subtree))
        defer: old_effective.release()
        this.remove_from_parent(handle)
        let row = this.row_ptr(handle) else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale"),
            )
        match parent_maybe:
            Option.some as parent_payload:
                let parent = parent_payload.value
                unsafe:
                    read(row).has_parent = true
                    read(row).parent_index = parent.index
                    read(row).parent_generation = parent.generation
                let parent_row = this.row_ptr(parent) else:
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_STALE_HANDLE", "new parent is stale"),
                    )
                unsafe: read(parent_row).children.push(key_of(handle))
            Option.none:
                unsafe:
                    read(row).has_parent = false
                    read(row).parent_index = 0
                    read(row).parent_generation = 0
        if has_new_local:
            this.transforms.set(handle.index, new_local)
        this.transform_dirty = true
        this.refresh_effective_from_roots()
        this.emit_effective_transitions(ref_of(moved_subtree), ref_of(old_effective))
        return Result[bool, errors.RuntimeError].success(value = true)

    public editable function set_local_enabled(handle: NodeHandle, enabled: bool) -> Result[bool, errors.RuntimeError]:
        if not this.is_alive(handle):
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale or foreign"),
            )
        let row = this.row_ptr(handle) else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale"),
            )
        let old_local = unsafe: read(row).local_enabled
        if old_local == enabled:
            return Result[bool, errors.RuntimeError].success(value = true)
        var subtree = this.collect_subtree_preorder(handle)
        defer: subtree.release()
        var old_effective = this.capture_effective_flags(ref_of(subtree))
        defer: old_effective.release()
        unsafe: read(row).local_enabled = enabled
        var index: ptr_uint = 0
        while index < subtree.len():
            let node_ptr = subtree.get(index) else:
                break
            let node = unsafe: read(node_ptr)
            let node_row = this.row_ptr(node) else:
                index += 1
                continue
            var parent_eff = true
            let data = unsafe: read(node_row)
            if data.has_parent:
                let parent_handle = NodeHandle(world = this.token, index = data.parent_index, generation = data.parent_generation)
                let parent_row = this.row_ptr(parent_handle) else:
                    parent_eff = true
                    index += 1
                    continue
                parent_eff = unsafe: read(parent_row).effective_enabled
            let new_eff = parent_eff and data.local_enabled
            unsafe: read(node_row).effective_enabled = new_eff
            index += 1
        this.emit_effective_transitions(ref_of(subtree), ref_of(old_effective))
        return Result[bool, errors.RuntimeError].success(value = true)

    function node_effective(handle: NodeHandle) -> bool:
        let row = this.row_ptr(handle) else:
            return false
        return unsafe: read(row).effective_enabled

    function refresh_effective_from_roots() -> void:
        var preorder = this.collect_all_preorder()
        var index: ptr_uint = 0
        while index < preorder.len():
            let handle_ptr = preorder.get(index) else:
                break
            let handle = unsafe: read(handle_ptr)
            let row = this.row_ptr(handle) else:
                index += 1
                continue
            let data = unsafe: read(row)
            var parent_eff = true
            if data.has_parent:
                let parent_handle = NodeHandle(world = this.token, index = data.parent_index, generation = data.parent_generation)
                let parent_row = this.row_ptr(parent_handle) else:
                    parent_eff = true
                    index += 1
                    continue
                parent_eff = unsafe: read(parent_row).effective_enabled
            unsafe: read(row).effective_enabled = parent_eff and data.local_enabled
            index += 1
        preorder.release()

    function collect_subtree_preorder(root: NodeHandle) -> vec.Vec[NodeHandle]:
        var result = vec.Vec[NodeHandle].create()
        var stack = vec.Vec[NodeHandle].create()
        stack.push(root)
        while stack.len() > 0:
            let top_ptr = stack.last() else:
                break
            let current = unsafe: read(top_ptr)
            match stack.pop():
                Option.some:
                    pass
                Option.none:
                    break
            result.push(current)
            let row = this.row_ptr(current) else:
                continue
            let children_vec = unsafe: read(row).children
            var child_index = children_vec.len()
            while child_index > 0:
                child_index -= 1
                let child_ptr = children_vec.get(child_index) else:
                    break
                let child = make_handle(this.token, unsafe: read(child_ptr))
                if this.handle_resolves(child):
                    stack.push(child)
        stack.release()
        return result

    function collect_all_preorder() -> vec.Vec[NodeHandle]:
        var result = vec.Vec[NodeHandle].create()
        var stack = vec.Vec[NodeHandle].create()
        var roots = vec.Vec[NodeHandle].create()
        var offset: ptr_uint = 0
        while true:
            let index = this.nodes.next_present(offset) else:
                break
            let row_ptr = this.nodes.get(uint<-index) else:
                offset = index + 1
                continue
            let row = unsafe: read(row_ptr)
            if not row.pending_destroy and not row.pending_spawn and not row.has_parent:
                roots.push(make_handle(this.token, EntityKey(index = uint<-index, generation = this.entity_generation(uint<-index))))
            offset = index + 1
        var root_index = roots.len()
        while root_index > 0:
            root_index -= 1
            let rp = roots.get(root_index) else:
                break
            stack.push(unsafe: read(rp))
        roots.release()
        while stack.len() > 0:
            let top_ptr = stack.last() else:
                break
            let current = unsafe: read(top_ptr)
            match stack.pop():
                Option.some:
                    pass
                Option.none:
                    break
            result.push(current)
            let row = this.row_ptr(current) else:
                continue
            let children_vec = unsafe: read(row).children
            var child_index = children_vec.len()
            while child_index > 0:
                child_index -= 1
                let child_ptr = children_vec.get(child_index) else:
                    break
                let child = make_handle(this.token, unsafe: read(child_ptr))
                if this.handle_resolves(child):
                    stack.push(child)
        stack.release()
        return result

    public editable function set_local_transform(handle: NodeHandle, local_value: transform_mod.Transform2D) -> Result[bool, errors.RuntimeError]:
        if not this.is_alive(handle):
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale or foreign"),
            )
        if this.query_depth > 0:
            let entity_id = this.deferred_entity_label(handle)
            this.deferred_transforms.push(DeferredTransformChange(
                key = key_of(handle),
                entity_id = entity_id,
                present = true,
                transform = local_value,
            ))
            return Result[bool, errors.RuntimeError].success(value = true)
        this.transforms.set(handle.index, local_value)
        this.transform_dirty = true
        return Result[bool, errors.RuntimeError].success(value = true)

    public editable function remove_local_transform(handle: NodeHandle) -> bool:
        if not this.is_alive(handle):
            return false
        if not this.transforms.has(handle.index):
            return false
        if this.query_depth > 0:
            let entity_id = this.deferred_entity_label(handle)
            this.deferred_transforms.push(DeferredTransformChange(
                key = key_of(handle),
                entity_id = entity_id,
                present = false,
                transform = transform_mod.transform_identity(),
            ))
            return true
        let removed = this.transforms.remove(handle.index)
        this.transform_dirty = true
        return removed

    public function has_local_transform(handle: NodeHandle) -> bool:
        return this.is_alive(handle) and this.transforms.has(handle.index)

    public function local_transform(handle: NodeHandle) -> Option[transform_mod.Transform2D]:
        if not this.is_alive(handle):
            return Option[transform_mod.Transform2D].none()
        let value_ptr = this.transforms.get(handle.index) else:
            return Option[transform_mod.Transform2D].none()
        return Option[transform_mod.Transform2D].some(value = unsafe: read(value_ptr))

    public editable function ensure_world_transforms() -> void:
        if not this.transform_dirty:
            return
        this.world_transforms.release()
        this.world_transforms = component_table.ComponentTable[transform_mod.Affine2D].create()
        var stack = vec.Vec[NodeHandle].create()
        var parent_mats = vec.Vec[transform_mod.Affine2D].create()
        var roots = vec.Vec[NodeHandle].create()
        var offset: ptr_uint = 0
        while true:
            let index = this.nodes.next_present(offset) else:
                break
            let row_ptr = this.nodes.get(uint<-index) else:
                offset = index + 1
                continue
            let row = unsafe: read(row_ptr)
            if not row.pending_destroy and not row.pending_spawn and not row.has_parent:
                roots.push(make_handle(this.token, EntityKey(index = uint<-index, generation = this.entity_generation(uint<-index))))
            offset = index + 1
        var root_index = roots.len()
        while root_index > 0:
            root_index -= 1
            let rp = roots.get(root_index) else:
                break
            stack.push(unsafe: read(rp))
            parent_mats.push(transform_mod.affine_identity())
        roots.release()
        while stack.len() > 0:
            let top_ptr = stack.last() else:
                break
            let current = unsafe: read(top_ptr)
            let mat_ptr = parent_mats.last() else:
                break
            let parent_matrix = unsafe: read(mat_ptr)
            match stack.pop():
                Option.some:
                    pass
                Option.none:
                    break
            match parent_mats.pop():
                Option.some:
                    pass
                Option.none:
                    break
            var next_parent = parent_matrix
            let local_ptr = this.transforms.get(current.index)
            if local_ptr != null:
                let world_matrix = transform_mod.affine_compose(parent_matrix, transform_mod.transform_to_affine(unsafe: read(local_ptr)))
                this.world_transforms.set(current.index, world_matrix)
                next_parent = world_matrix
            let row = this.row_ptr(current) else:
                continue
            let children_vec = unsafe: read(row).children
            var child_index = children_vec.len()
            while child_index > 0:
                child_index -= 1
                let child_ptr = children_vec.get(child_index) else:
                    break
                let child = make_handle(this.token, unsafe: read(child_ptr))
                if this.handle_resolves(child):
                    stack.push(child)
                    parent_mats.push(next_parent)
        stack.release()
        parent_mats.release()
        this.transform_dirty = false

    public editable function effective_world_affine(handle: NodeHandle) -> transform_mod.Affine2D:
        this.ensure_world_transforms()
        var walk = handle
        var steps: ptr_uint = 0
        while steps <= this.nodes.values.len():
            let row = this.row_ptr(walk) else:
                return transform_mod.affine_identity()
            let data = unsafe: read(row)
            if this.transforms.has(walk.index):
                let matrix_ptr = this.world_transforms.get(walk.index) else:
                    return transform_mod.affine_identity()
                return unsafe: read(matrix_ptr)
            if not data.has_parent:
                return transform_mod.affine_identity()
            walk = NodeHandle(world = this.token, index = data.parent_index, generation = data.parent_generation)
            steps += 1
        return transform_mod.affine_identity()

    public editable function world_affine(handle: NodeHandle) -> Option[transform_mod.Affine2D]:
        if not this.is_alive(handle) or not this.transforms.has(handle.index):
            return Option[transform_mod.Affine2D].none()
        this.ensure_world_transforms()
        let matrix_ptr = this.world_transforms.get(handle.index) else:
            return Option[transform_mod.Affine2D].none()
        return Option[transform_mod.Affine2D].some(value = unsafe: read(matrix_ptr))

    function column_index_for(type_id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.columns.len():
            let item = this.columns.get(index) else:
                break
            if unsafe: read(item).type_id.as_str().equal(type_id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    editable function ensure_column(type_id: str, field_count: ptr_uint) -> Option[ptr_uint]:
        match this.column_index_for(type_id):
            Option.some as found:
                return Option[ptr_uint].some(value = found.value)
            Option.none:
                pass
        let index = this.columns.len()
        this.columns.push(ComponentColumn(
            type_id = string.String.from_str(type_id),
            rows = component_table.ComponentTable[ComponentBag].create(),
            field_count = field_count,
        ))
        return Option[ptr_uint].some(value = index)

    function bag_ptr(handle: NodeHandle, type_id: str) -> Option[ptr[ComponentBag]]:
        if not this.is_alive(handle):
            return Option[ptr[ComponentBag]].none()
        match this.column_index_for(type_id):
            Option.none:
                return Option[ptr[ComponentBag]].none()
            Option.some as found:
                let column_ptr = this.columns.get(found.value) else:
                    return Option[ptr[ComponentBag]].none()
                let bag_ptr_opt = unsafe: read(column_ptr).rows.get(handle.index)
                if bag_ptr_opt == null:
                    return Option[ptr[ComponentBag]].none()
                let bp = bag_ptr_opt
                return Option[ptr[ComponentBag]].some(value = bp)

    public function schema_registry() -> ptr[schema_mod.SchemaRegistry]?:
        return this.schema

    public function has_component(handle: NodeHandle, component_id: str) -> bool:
        match this.bag_ptr(handle, component_id):
            Option.some:
                return true
            Option.none:
                return false

    public editable function add_component(handle: NodeHandle, component_id: str) -> Result[bool, errors.RuntimeError]:
        if not this.is_alive(handle):
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale or foreign"),
            )
        let registry = this.schema else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        if this.has_component(handle, component_id):
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_COMPONENT_EXISTS", "node already has this component type"),
            )
        let definition = unsafe: read(registry).find_component(component_id) else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_UNKNOWN_TYPE", "unknown component type"),
            )
        let def_requires = unsafe: read(definition).requires
        var req_index: ptr_uint = 0
        while req_index < def_requires.len():
            let req_ptr = def_requires.get(req_index) else:
                break
            if not this.has_component(handle, unsafe: read(req_ptr).as_str()):
                return Result[bool, errors.RuntimeError].failure(
                    error = errors.make_runtime_error("BOBA_MISSING_REQUIREMENT", "component requirements are not satisfied"),
                )
            req_index += 1
        let def_conflicts = unsafe: read(definition).conflicts
        var conf_index: ptr_uint = 0
        while conf_index < def_conflicts.len():
            let conf_ptr = def_conflicts.get(conf_index) else:
                break
            if this.has_component(handle, unsafe: read(conf_ptr).as_str()):
                return Result[bool, errors.RuntimeError].failure(
                    error = errors.make_runtime_error("BOBA_COMPONENT_CONFLICT", "component conflicts with an existing component"),
                )
            conf_index += 1
        var existing_index: ptr_uint = 0
        while existing_index < this.columns.len():
            let existing_col = this.columns.get(existing_index) else:
                break
            if unsafe: read(existing_col).rows.has(handle.index):
                let existing_def_opt = unsafe: read(registry).find_component(unsafe: read(existing_col).type_id.as_str())
                if existing_def_opt != null:
                    let existing_def = existing_def_opt
                    let existing_conflicts = unsafe: read(existing_def).conflicts
                    var cindex: ptr_uint = 0
                    while cindex < existing_conflicts.len():
                        let cp = existing_conflicts.get(cindex) else:
                            break
                        if unsafe: read(cp).as_str().equal(component_id):
                            return Result[bool, errors.RuntimeError].failure(
                                error = errors.make_runtime_error("BOBA_COMPONENT_CONFLICT", "component conflicts with an existing component"),
                            )
                        cindex += 1
            existing_index += 1
        let fields = unsafe: read(definition).fields
        var bag = ComponentBag(values = vec.Vec[value_mod.FieldValue].with_capacity(fields.len()))
        var index: ptr_uint = 0
        while index < fields.len():
            let field_ptr = fields.get(index) else:
                break
            let field = unsafe: read(field_ptr)
            if field.has_default:
                bag.values.push(field.default_value.clone())
            else:
                match field.kind:
                    value_mod.FieldKind.boolean:
                        bag.values.push(value_mod.field_bool(false))
                    value_mod.FieldKind.integer:
                        bag.values.push(value_mod.field_int(0))
                    value_mod.FieldKind.enum_:
                        bag.values.push(value_mod.field_enum(0))
                    value_mod.FieldKind.floating:
                        bag.values.push(value_mod.field_float(0.0))
                    value_mod.FieldKind.text:
                        bag.values.push(value_mod.field_text(""))
                    value_mod.FieldKind.reference:
                        bag.values.push(value_mod.field_reference(""))
            index += 1
        if this.query_depth > 0:
            bag.release()
            let entity_id = this.deferred_entity_label(handle)
            this.deferred_components.push(DeferredComponentChange(
                key = key_of(handle),
                entity_id = entity_id,
                component_id = string.String.from_str(component_id),
                adding = true,
            ))
            return Result[bool, errors.RuntimeError].success(value = true)
        let column_opt = this.ensure_column(component_id, fields.len()) else:
            bag.release()
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_INTERNAL", "could not create component column"),
            )
        let column_ptr = this.columns.get(column_opt) else:
            bag.release()
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_INTERNAL", "component column missing"),
            )
        unsafe: read(column_ptr).rows.set(handle.index, bag)
        return Result[bool, errors.RuntimeError].success(value = true)

    public editable function remove_component(handle: NodeHandle, component_id: str) -> bool:
        if not this.is_alive(handle):
            return false
        if this.query_depth > 0:
            if not this.has_component(handle, component_id):
                return false
            let entity_id = this.deferred_entity_label(handle)
            this.deferred_components.push(DeferredComponentChange(
                key = key_of(handle),
                entity_id = entity_id,
                component_id = string.String.from_str(component_id),
                adding = false,
            ))
            return true
        match this.column_index_for(component_id):
            Option.none:
                return false
            Option.some as found:
                let column_ptr = this.columns.get(found.value) else:
                    return false
                let bag_ptr_opt = unsafe: read(column_ptr).rows.get(handle.index)
                if bag_ptr_opt == null:
                    return false
                let bp = bag_ptr_opt
                unsafe: read(bp).release()
                return unsafe: read(column_ptr).rows.remove(handle.index)

    public function get_field_value(handle: NodeHandle, component_id: str, field_id: str) -> Option[value_mod.FieldValue]:
        let registry = this.schema else:
            return Option[value_mod.FieldValue].none()
        let field_index = unsafe: read(registry).find_field_index(component_id, field_id) else:
            return Option[value_mod.FieldValue].none()
        let bag = this.bag_ptr(handle, component_id) else:
            return Option[value_mod.FieldValue].none()
        let value_ptr = unsafe: read(bag).values.get(field_index) else:
            return Option[value_mod.FieldValue].none()
        return Option[value_mod.FieldValue].some(value = unsafe: read(value_ptr).clone())

    public function get_int_field(handle: NodeHandle, component_id: str, field_id: str) -> Option[long]:
        let registry = this.schema else:
            return Option[long].none()
        let field_index = unsafe: read(registry).find_field_index(component_id, field_id) else:
            return Option[long].none()
        let bag = this.bag_ptr(handle, component_id) else:
            return Option[long].none()
        let value_ptr = unsafe: read(bag).values.get(field_index) else:
            return Option[long].none()
        let item = unsafe: read(value_ptr)
        if item.kind == value_mod.FieldKind.integer or item.kind == value_mod.FieldKind.enum_:
            return Option[long].some(value = item.int_value)
        return Option[long].none()

    public function get_float_field(handle: NodeHandle, component_id: str, field_id: str) -> Option[double]:
        let value_opt = this.get_field_value(handle, component_id, field_id)
        match value_opt:
            Option.some as payload:
                var item = payload.value
                let result = item.kind == value_mod.FieldKind.floating
                let found = item.float_value
                item.release()
                if result:
                    return Option[double].some(value = found)
                return Option[double].none()
            Option.none:
                return Option[double].none()

    public function get_bool_field(handle: NodeHandle, component_id: str, field_id: str) -> Option[bool]:
        let value_opt = this.get_field_value(handle, component_id, field_id)
        match value_opt:
            Option.some as payload:
                var item = payload.value
                let result = item.kind == value_mod.FieldKind.boolean
                let found = item.bool_value
                item.release()
                if result:
                    return Option[bool].some(value = found)
                return Option[bool].none()
            Option.none:
                return Option[bool].none()

    public function get_text_field(handle: NodeHandle, component_id: str, field_id: str) -> Option[string.String]:
        let value_opt = this.get_field_value(handle, component_id, field_id)
        match value_opt:
            Option.some as payload:
                var item = payload.value
                if item.kind == value_mod.FieldKind.text:
                    let copy = string.String.from_str(item.text_value.as_str())
                    item.release()
                    return Option[string.String].some(value = copy)
                item.release()
                return Option[string.String].none()
            Option.none:
                return Option[string.String].none()

    public function get_reference_field(handle: NodeHandle, component_id: str, field_id: str) -> Option[string.String]:
        let value_opt = this.get_field_value(handle, component_id, field_id)
        match value_opt:
            Option.some as payload:
                var item = payload.value
                if item.kind == value_mod.FieldKind.reference:
                    let copy = string.String.from_str(item.text_value.as_str())
                    item.release()
                    return Option[string.String].some(value = copy)
                item.release()
                return Option[string.String].none()
            Option.none:
                return Option[string.String].none()

    function apply_field_value_locked(handle: NodeHandle, component_id: str, field_id: str, new_value: value_mod.FieldValue) -> Result[bool, errors.RuntimeError]:
        let registry = this.schema else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        let field_index = unsafe: read(registry).find_field_index(component_id, field_id) else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_UNKNOWN_FIELD", "unknown component field"),
            )
        let bag = this.bag_ptr(handle, component_id) else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_MISSING_COMPONENT", "node has no such component"),
            )
        let target_ptr = unsafe: read(bag).values.get(field_index) else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_INTERNAL", "component field slot missing"),
            )
        unsafe:
            read(target_ptr).release()
            read(target_ptr) = new_value.clone()
        return Result[bool, errors.RuntimeError].success(value = true)

    public editable function set_field_value(
        handle: NodeHandle,
        component_id: str,
        field_id: str,
        new_value: value_mod.FieldValue,
    ) -> Result[bool, errors.RuntimeError]:
        if not this.is_alive(handle):
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale or foreign"),
            )
        let registry = this.schema else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        match unsafe: read(registry).check_field_value(component_id, field_id, new_value, false):
            Option.some as issue:
                var runtime_err = errors.RuntimeError(code = issue.value.code, message = issue.value.message)
                return Result[bool, errors.RuntimeError].failure(error = runtime_err)
            Option.none:
                pass
        if this.query_depth > 0:
            let entity_id = this.deferred_entity_label(handle)
            this.deferred_sets.push(DeferredSet(
                key = key_of(handle),
                entity_id = entity_id,
                component_id = string.String.from_str(component_id),
                field_id = string.String.from_str(field_id),
                value = new_value.clone(),
            ))
            return Result[bool, errors.RuntimeError].success(value = true)
        return this.apply_field_value_locked(handle, component_id, field_id, new_value)

    public editable function mutate_int_field(
        handle: NodeHandle,
        component_id: str,
        field_id: str,
        new_number: long,
        cause: MutationCause,
    ) -> Result[MutationRecord, errors.RuntimeError]:
        if not this.is_alive(handle):
            return Result[MutationRecord, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale or foreign"),
            )
        if this.query_depth > 0:
            return Result[MutationRecord, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_QUERY_MODE", "traced mutation cannot run during a query"),
            )
        let registry = this.schema else:
            return Result[MutationRecord, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        let old_number = this.get_int_field(handle, component_id, field_id) else:
            return Result[MutationRecord, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_MISSING_FIELD", "component field is missing or not an integer"),
            )
        var proposed = value_mod.field_int(new_number)
        defer: proposed.release()
        match unsafe: read(registry).check_field_value(component_id, field_id, proposed, false):
            Option.some as issue:
                var runtime_err = errors.RuntimeError(code = issue.value.code, message = issue.value.message)
                return Result[MutationRecord, errors.RuntimeError].failure(error = runtime_err)
            Option.none:
                pass
        let applied = this.apply_field_value_locked(handle, component_id, field_id, proposed)
        match applied:
            Result.failure as failure:
                return Result[MutationRecord, errors.RuntimeError].failure(error = failure.error)
            Result.success:
                pass
        var before_text = long_text(old_number)
        defer: before_text.release()
        var after_text = long_text(new_number)
        defer: after_text.release()
        var field_target = string.String.create()
        defer: field_target.release()
        field_target.append(component_id)
        field_target.append(".")
        field_target.append(field_id)
        let sequence = this.record_event(
            cause.actor,
            handle,
            cause.source_action,
            cause.parent_sequence,
            cause.system,
            "component.write",
            field_target.as_str(),
            before_text.as_str(),
            after_text.as_str(),
            "",
        )
        return Result[MutationRecord, errors.RuntimeError].success(value = MutationRecord(
            before = old_number,
            after = new_number,
            event_sequence = sequence,
        ))

    public editable function record_event(
        actor: str,
        affected_handle: NodeHandle,
        source_action: str,
        parent_sequence: long,
        system: str,
        code: str,
        field: str,
        before: str,
        after: str,
        detail: str,
    ) -> long:
        var affected_text = string.String.create()
        defer: affected_text.release()
        let row = this.row_ptr(affected_handle)
        if row != null:
            affected_text.append(unsafe: read(row).id.as_str())
        return this.trace.record(
            this.tick,
            actor,
            affected_text.as_str(),
            source_action,
            parent_sequence,
            system,
            code,
            field,
            before,
            after,
            detail,
        )

    public editable function emit_event(
        actor: str,
        affected_id: str,
        source_action: str,
        parent_sequence: long,
        system: str,
        code: str,
        field: str,
        before: str,
        after: str,
        detail: str,
    ) -> long:
        return this.trace.record(
            this.tick,
            actor,
            affected_id,
            source_action,
            parent_sequence,
            system,
            code,
            field,
            before,
            after,
            detail,
        )

    public editable function emit_domain_event(kind: str, payload: str, cause_sequence: long) -> Result[long, bool]:
        return this.domain_events.enqueue(this.tick, kind, payload, cause_sequence)

    public editable function publish_domain_events() -> vec.Vec[events.DomainEvent]:
        return this.domain_events.publish()

    public editable function begin_query() -> void:
        this.query_depth += 1

    public editable function end_query() -> void:
        if this.query_depth > 0:
            this.query_depth -= 1

    public editable function update_behavior_report() -> BehaviorUpdateReport:
        if this.query_depth > 0:
            return BehaviorUpdateReport(
                updated = 0,
                flushed = DeferredFlushReport(
                    applied = 0,
                    rejected = 0,
                    skipped = 0,
                    operations = vec.Vec[DeferredOperation].create(),
                ),
            )
        this.begin_query()
        var handles = this.live_handles()
        sort_handles_by_id(ref_of(this), ref_of(handles))
        var updated: ptr_uint = 0
        var index: ptr_uint = 0
        while index < handles.len():
            let handle_ptr = handles.get(index) else:
                break
            let handle = unsafe: read(handle_ptr)
            if this.is_alive(handle) and this.node_effective(handle):
                this.invoke_node_hooks(handle, 5)
                updated += 1
            index += 1
        handles.release()
        this.end_query()
        var flushed = this.flush_deferred_report()
        return BehaviorUpdateReport(updated = updated, flushed = flushed)

    public editable function update_behavior() -> ptr_uint:
        var report = this.update_behavior_report()
        let updated = report.updated
        report.release()
        return updated

    function deferred_entity_label(handle: NodeHandle) -> string.String:
        match this.node_id(handle):
            Option.some as id_value:
                return string.String.from_str(id_value.value)
            Option.none:
                var label = string.String.create()
                label.push_byte(35)
                fmt.append_ptr_uint(ref_of(label), ptr_uint<-handle.index)
                label.push_byte(58)
                fmt.append_ptr_uint(ref_of(label), ptr_uint<-handle.generation)
                return label

    public editable function flush_deferred_report() -> DeferredFlushReport:
        var report = DeferredFlushReport(
            applied = 0,
            rejected = 0,
            skipped = 0,
            operations = vec.Vec[DeferredOperation].create(),
        )
        if this.query_depth > 0:
            return report
        var destroy_index: ptr_uint = 0
        while destroy_index < this.deferred_destroys.len():
            let item = this.deferred_destroys.get(destroy_index) else:
                break
            let deferred_destroy = unsafe: read(item)
            let handle = make_handle(this.token, deferred_destroy.key)
            var entity = string.String.from_str(deferred_destroy.id.as_str())
            if this.handle_resolves(handle):
                this.destroy_subtree_now(handle)
                report.applied += 1
                push_deferred_operation(
                    ref_of(report), "destroy", "applied", "", "",
                    entity.as_str(), "", "",
                )
            else:
                report.skipped += 1
                push_deferred_operation(
                    ref_of(report), "destroy", "skipped", "BOBA_ENTITY_DESTROYED",
                    "entity was destroyed before deferred operation",
                    entity.as_str(), "", "",
                )
            entity.release()
            unsafe: read(item).release()
            destroy_index += 1
        this.deferred_destroys.release()
        this.deferred_destroys = vec.Vec[DeferredDestroy].create()

        var spawn_index: ptr_uint = 0
        while spawn_index < this.deferred_spawns.len():
            let item = this.deferred_spawns.get(spawn_index) else:
                break
            let deferred_spawn = unsafe: read(item)
            let handle = make_handle(this.token, deferred_spawn.key)
            var entity = string.String.from_str(deferred_spawn.id.as_str())
            let row = this.row_ptr(handle)
            if row != null and this.handle_resolves(handle) and not unsafe: read(row).pending_destroy:
                unsafe: read(row).pending_spawn = false
                this.run_spawn_lifecycle(handle)
                report.applied += 1
                push_deferred_operation(
                    ref_of(report), "spawn", "applied", "", "",
                    entity.as_str(), "", "",
                )
            else:
                report.skipped += 1
                push_deferred_operation(
                    ref_of(report), "spawn", "skipped", "BOBA_ENTITY_DESTROYED",
                    "entity was destroyed before deferred operation",
                    entity.as_str(), "", "",
                )
            entity.release()
            unsafe: read(item).release()
            spawn_index += 1
        this.deferred_spawns.release()
        this.deferred_spawns = vec.Vec[DeferredSpawn].create()

        var comp_index: ptr_uint = 0
        while comp_index < this.deferred_components.len():
            let item = this.deferred_components.get(comp_index) else:
                break
            let change = unsafe: read(item)
            let handle = make_handle(this.token, change.key)
            var entity = string.String.from_str(change.entity_id.as_str())
            let operation_name = if change.adding: "component_add" else: "component_remove"
            if not this.is_alive(handle):
                report.skipped += 1
                push_deferred_operation(
                    ref_of(report), operation_name, "skipped", "BOBA_ENTITY_DESTROYED",
                    "entity was destroyed before deferred operation",
                    entity.as_str(), change.component_id.as_str(), "",
                )
            else if change.adding:
                match this.add_component(handle, change.component_id.as_str()):
                    Result.failure as failure:
                        report.rejected += 1
                        push_deferred_operation(
                            ref_of(report), operation_name, "rejected",
                            failure.error.code.as_str(), failure.error.message.as_str(),
                            entity.as_str(), change.component_id.as_str(), "",
                        )
                        failure.error.release()
                    Result.success:
                        report.applied += 1
                        push_deferred_operation(
                            ref_of(report), operation_name, "applied", "", "",
                            entity.as_str(), change.component_id.as_str(), "",
                        )
            else:
                if this.remove_component(handle, change.component_id.as_str()):
                    report.applied += 1
                    push_deferred_operation(
                        ref_of(report), operation_name, "applied", "", "",
                        entity.as_str(), change.component_id.as_str(), "",
                    )
                else:
                    report.skipped += 1
                    push_deferred_operation(
                        ref_of(report), operation_name, "skipped", "BOBA_NO_CHANGE",
                        "component was already absent when deferred removal flushed",
                        entity.as_str(), change.component_id.as_str(), "",
                    )
            entity.release()
            unsafe: read(item).release()
            comp_index += 1
        this.deferred_components.release()
        this.deferred_components = vec.Vec[DeferredComponentChange].create()

        var transform_index: ptr_uint = 0
        while transform_index < this.deferred_transforms.len():
            let item = this.deferred_transforms.get(transform_index) else:
                break
            let change = unsafe: read(item)
            let handle = make_handle(this.token, change.key)
            var entity = string.String.from_str(change.entity_id.as_str())
            let operation_name = if change.present: "transform_set" else: "transform_remove"
            if not this.is_alive(handle):
                report.skipped += 1
                push_deferred_operation(
                    ref_of(report), operation_name, "skipped", "BOBA_ENTITY_DESTROYED",
                    "entity was destroyed before deferred operation",
                    entity.as_str(), "", "",
                )
            else if change.present:
                let result = this.set_local_transform(handle, change.transform)
                match result:
                    Result.failure as failure:
                        report.rejected += 1
                        push_deferred_operation(
                            ref_of(report), operation_name, "rejected",
                            failure.error.code.as_str(), failure.error.message.as_str(),
                            entity.as_str(), "", "",
                        )
                        failure.error.release()
                    Result.success:
                        report.applied += 1
                        push_deferred_operation(
                            ref_of(report), operation_name, "applied", "", "",
                            entity.as_str(), "", "",
                        )
            else:
                if this.remove_local_transform(handle):
                    report.applied += 1
                    push_deferred_operation(
                        ref_of(report), operation_name, "applied", "", "",
                        entity.as_str(), "", "",
                    )
                else:
                    report.skipped += 1
                    push_deferred_operation(
                        ref_of(report), operation_name, "skipped", "BOBA_NO_CHANGE",
                        "transform was already absent when deferred removal flushed",
                        entity.as_str(), "", "",
                    )
            entity.release()
            unsafe: read(item).release()
            transform_index += 1
        this.deferred_transforms.release()
        this.deferred_transforms = vec.Vec[DeferredTransformChange].create()

        var set_index: ptr_uint = 0
        while set_index < this.deferred_sets.len():
            let item = this.deferred_sets.get(set_index) else:
                break
            let deferred = unsafe: read(item)
            let handle = make_handle(this.token, deferred.key)
            var entity = string.String.from_str(deferred.entity_id.as_str())
            if not this.is_alive(handle):
                report.skipped += 1
                push_deferred_operation(
                    ref_of(report), "field_set", "skipped", "BOBA_ENTITY_DESTROYED",
                    "entity was destroyed before deferred operation",
                    entity.as_str(), deferred.component_id.as_str(), deferred.field_id.as_str(),
                )
            else:
                let result = this.apply_field_value_locked(
                    handle,
                    deferred.component_id.as_str(),
                    deferred.field_id.as_str(),
                    deferred.value,
                )
                match result:
                    Result.failure as failure:
                        report.rejected += 1
                        push_deferred_operation(
                            ref_of(report), "field_set", "rejected",
                            failure.error.code.as_str(), failure.error.message.as_str(),
                            entity.as_str(), deferred.component_id.as_str(), deferred.field_id.as_str(),
                        )
                        failure.error.release()
                    Result.success:
                        report.applied += 1
                        push_deferred_operation(
                            ref_of(report), "field_set", "applied", "", "",
                            entity.as_str(), deferred.component_id.as_str(), deferred.field_id.as_str(),
                        )
            entity.release()
            unsafe: read(item).release()
            set_index += 1
        this.deferred_sets.release()
        this.deferred_sets = vec.Vec[DeferredSet].create()
        return report

    public editable function flush_deferred() -> ptr_uint:
        var report = this.flush_deferred_report()
        let applied = report.applied
        report.release()
        return applied

    public editable function destroy_node(handle: NodeHandle) -> Result[bool, errors.RuntimeError]:
        if not this.handle_resolves(handle):
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale or foreign"),
            )
        let row = this.row_ptr(handle) else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_STALE_HANDLE", "node handle is stale"),
            )
        if unsafe: read(row).pending_destroy:
            return Result[bool, errors.RuntimeError].success(value = false)
        if this.query_depth > 0:
            unsafe: read(row).pending_destroy = true
            let entity_id = this.deferred_entity_label(handle)
            this.deferred_destroys.push(DeferredDestroy(
                key = key_of(handle),
                id = entity_id,
            ))
            return Result[bool, errors.RuntimeError].success(value = true)
        this.destroy_subtree_now(handle)
        return Result[bool, errors.RuntimeError].success(value = true)

    editable function destroy_subtree_now(handle: NodeHandle) -> void:
        var subtree = this.collect_subtree_preorder(handle)
        defer: subtree.release()
        this.remove_from_parent(handle)
        var mark_index: ptr_uint = 0
        while mark_index < subtree.len():
            let item = subtree.get(mark_index) else:
                break
            let node = unsafe: read(item)
            let row = this.row_ptr(node)
            if row != null:
                unsafe: read(row).pending_destroy = true
            mark_index += 1
        var reverse: ptr_uint = subtree.len()
        while reverse > 0:
            reverse -= 1
            let item = subtree.get(reverse) else:
                break
            let node = unsafe: read(item)
            let row_before = this.row_ptr(node) else:
                continue
            if unsafe: read(row_before).effective_enabled:
                this.invoke_node_hooks(node, 3)
                this.emit_lifecycle(node, "disable")
            this.invoke_node_hooks(node, 4)
            this.emit_lifecycle(node, "destroy")
            var column_index_start: ptr_uint = 0
            while column_index_start < this.columns.len():
                let column_ptr = this.columns.get(column_index_start) else:
                    break
                let bag_opt = unsafe: read(column_ptr).rows.get(node.index)
                if bag_opt != null:
                    let bag_ptr = bag_opt
                    unsafe: read(bag_ptr).release()
                    let ignored = unsafe: read(column_ptr).rows.remove(node.index)
                    let _ = ignored
                column_index_start += 1
            if this.transforms.has(node.index):
                let removed = this.transforms.remove(node.index)
                let _ = removed
            if this.world_transforms.has(node.index):
                let removed = this.world_transforms.remove(node.index)
                let _ = removed
            let row_after = this.row_ptr(node) else:
                continue
            let removal_id = unsafe: read(row_after).id.as_str()
            let _ = this.node_ids.remove(removal_id)
            unsafe: read(row_after).release()
            let removed_node = this.nodes.remove(node.index)
            let _ = removed_node
            let key = EntityKey(index = node.index, generation = node.generation)
            let ignored_destroy = this.entities.destroy(entity_of(key))
            let _ = ignored_destroy
        this.transform_dirty = true

    editable function discard_partial_scene(
        handles: ref[vec.Vec[NodeHandle]],
        initial_columns: ptr_uint,
    ) -> void:
        var reverse: ptr_uint = handles.len()
        while reverse > 0:
            reverse -= 1
            let hp = handles.get(reverse) else:
                break
            let node = unsafe: read(hp)
            if not this.handle_resolves(node):
                continue
            var column_index: ptr_uint = 0
            while column_index < this.columns.len():
                let cp = this.columns.get(column_index) else:
                    break
                let bag_opt = unsafe: read(cp).rows.get(node.index)
                if bag_opt != null:
                    let bp = bag_opt
                    unsafe: read(bp).release()
                    let ignored = unsafe: read(cp).rows.remove(node.index)
                    let _ = ignored
                column_index += 1
            if this.transforms.has(node.index):
                let removed = this.transforms.remove(node.index)
                let _ = removed
            if this.world_transforms.has(node.index):
                let removed = this.world_transforms.remove(node.index)
                let _ = removed
            let row = this.row_ptr(node)
            if row != null:
                let removal_id = unsafe: read(row).id.as_str()
                let _ = this.node_ids.remove(removal_id)
                unsafe: read(row).release()
                let removed_row = this.nodes.remove(node.index)
                let _ = removed_row
                let key = EntityKey(index = node.index, generation = node.generation)
                let ignored_destroy = this.entities.destroy(entity_of(key))
                let _ = ignored_destroy
        while this.columns.len() > initial_columns:
            match this.columns.pop():
                Option.some as column:
                    var owned_column = column.value
                    owned_column.release()
                Option.none:
                    break
        this.transform_dirty = true

    public editable function instantiate_scene(document: scene_mod.SceneSpec) -> Result[bool, errors.RuntimeError]:
        let registry = this.schema else:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        if document.nodes.len() > scene_mod.MAX_SCENE_NODES:
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_LIMIT", "scene node count exceeds limit"),
            )
        let refs_valid = resource_mod.validate_scene_resource_references(
            document, ptr_of(this.resources), registry,
        ) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        let _ = refs_valid
        var index_by_id = map_mod.Map[str, ptr_uint].with_capacity(document.nodes.len())
        defer: index_by_id.release()
        var node_index: ptr_uint = 0
        while node_index < document.nodes.len():
            let node_ptr = document.nodes.get(node_index) else:
                break
            let node = unsafe: read(node_ptr)
            if this.node_ids.contains(node.id.as_str()) or index_by_id.contains(node.id.as_str()):
                return Result[bool, errors.RuntimeError].failure(
                    error = errors.make_runtime_error("BOBA_DUPLICATE_ID", "scene node id already exists in world"),
                )
            let _ = index_by_id.set(node.id.as_str(), node_index)
            if node.has_parent:
                if node.parent_id.as_str().equal(node.id.as_str()):
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_PARENT_CYCLE", "scene node parents itself"),
                    )
            var component_index: ptr_uint = 0
            while component_index < node.components.len():
                let component_ptr = node.components.get(component_index) else:
                    break
                let component = unsafe: read(component_ptr)
                if unsafe: read(registry).find_component(component.type_id.as_str()) == null:
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_UNKNOWN_TYPE", "scene references unknown component type"),
                    )
                let def_ptr = unsafe: read(registry).find_component(component.type_id.as_str()) else:
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_UNKNOWN_TYPE", "scene references unknown component type"),
                    )
                let def_requires = unsafe: read(def_ptr).requires
                var req_idx: ptr_uint = 0
                while req_idx < def_requires.len():
                    let req_name_ptr = def_requires.get(req_idx) else:
                        break
                    let req_name = unsafe: read(req_name_ptr).as_str()
                    var req_found = false
                    var req_scan: ptr_uint = 0
                    while req_scan < node.components.len():
                        let scanned = node.components.get(req_scan) else:
                            break
                        if unsafe: read(scanned).type_id.as_str().equal(req_name):
                            req_found = true
                            break
                        req_scan += 1
                    if not req_found:
                        return Result[bool, errors.RuntimeError].failure(
                            error = errors.make_runtime_error("BOBA_MISSING_REQUIREMENT", "scene node does not satisfy component requirements"),
                        )
                    req_idx += 1
                let def_conflicts = unsafe: read(def_ptr).conflicts
                var conf_idx: ptr_uint = 0
                while conf_idx < def_conflicts.len():
                    let conf_name_ptr = def_conflicts.get(conf_idx) else:
                        break
                    let conf_name = unsafe: read(conf_name_ptr).as_str()
                    var conf_scan: ptr_uint = 0
                    while conf_scan < node.components.len():
                        let scanned = node.components.get(conf_scan) else:
                            break
                        if unsafe: read(scanned).type_id.as_str().equal(conf_name):
                            return Result[bool, errors.RuntimeError].failure(
                                error = errors.make_runtime_error("BOBA_COMPONENT_CONFLICT", "scene node has conflicting components"),
                            )
                        conf_scan += 1
                    conf_idx += 1
                var duplicate_type = false
                var earlier_comp: ptr_uint = 0
                while earlier_comp < component_index:
                    let earlier_ptr = node.components.get(earlier_comp) else:
                        break
                    if unsafe: read(earlier_ptr).type_id.as_str().equal(component.type_id.as_str()):
                        duplicate_type = true
                        break
                    earlier_comp += 1
                if duplicate_type:
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_DUPLICATE_COMPONENT", "node has two components of one type"),
                    )
                let def_fields = unsafe: read(def_ptr).fields
                var fcheck: ptr_uint = 0
                while fcheck < component.fields.len():
                    let sf = component.fields.get(fcheck) else:
                        break
                    if unsafe: read(registry).find_field(component.type_id.as_str(), unsafe: read(sf).id.as_str()) == null:
                        return Result[bool, errors.RuntimeError].failure(
                            error = errors.make_runtime_error("BOBA_UNKNOWN_FIELD", "scene references unknown field"),
                        )
                    fcheck += 1
                var def_check: ptr_uint = 0
                while def_check < def_fields.len():
                    let fd = def_fields.get(def_check) else:
                        break
                    let field_def = unsafe: read(fd)
                    let sf_index = scene_mod.scene_field_index(component, field_def.id.as_str()) else:
                        if not field_def.has_default:
                            return Result[bool, errors.RuntimeError].failure(
                                error = errors.make_runtime_error("BOBA_MISSING_FIELD", "scene component misses required field"),
                            )
                        def_check += 1
                        continue
                    let sf_ptr = component.fields.get(sf_index) else:
                        def_check += 1
                        continue
                    var issue = unsafe: read(registry).check_field_value(
                        component.type_id.as_str(),
                        field_def.id.as_str(),
                        unsafe: read(sf_ptr).value,
                        false,
                    )
                    match issue:
                        Option.some as found:
                            return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                                code = found.value.code,
                                message = found.value.message,
                            ))
                        Option.none:
                            pass
                    def_check += 1
                component_index += 1
            node_index += 1
        node_index = 0
        while node_index < document.nodes.len():
            let node_ptr = document.nodes.get(node_index) else:
                break
            let node = unsafe: read(node_ptr)
            if node.has_parent:
                if not index_by_id.contains(node.parent_id.as_str()):
                    return Result[bool, errors.RuntimeError].failure(
                        error = errors.make_runtime_error("BOBA_MISSING_PARENT", "scene parent node missing"),
                    )
            node_index += 1
        var initial_columns = this.columns.len()
        var keys = vec.Vec[EntityKey].with_capacity(document.nodes.len())
        var created_handles = vec.Vec[NodeHandle].with_capacity(document.nodes.len())
        var setup_ok = true
        node_index = 0
        while node_index < document.nodes.len():
            let node_ptr = document.nodes.get(node_index) else:
                break
            let node = unsafe: read(node_ptr)
            let key = this.alloc_entity_key()
            keys.push(key)
            created_handles.push(make_handle(this.token, key))
            let row = NodeRow(
                id = string.String.from_str(node.id.as_str()),
                name = string.String.from_str(node.name.as_str()),
                has_parent = false,
                parent_index = 0,
                parent_generation = 0,
                children = vec.Vec[EntityKey].create(),
                local_enabled = node.local_enabled,
                effective_enabled = node.local_enabled,
                pending_destroy = false,
                pending_spawn = false,
            )
            this.nodes.set(key.index, row)
            let inserted_row = this.nodes.get(key.index) else:
                setup_ok = false
                break
            let _ = this.node_ids.set(unsafe: read(inserted_row).id.as_str(), key.index)
            node_index += 1
        if setup_ok:
            var link_index: ptr_uint = 0
            while link_index < document.nodes.len():
                let node_ptr = document.nodes.get(link_index) else:
                    break
                let node = unsafe: read(node_ptr)
                if node.has_parent:
                    let parent_index_ptr = index_by_id.get(node.parent_id.as_str()) else:
                        setup_ok = false
                        break
                    let parent_scene_index = unsafe: read(parent_index_ptr)
                    let parent_key_ptr = keys.get(parent_scene_index) else:
                        setup_ok = false
                        break
                    let parent_key = unsafe: read(parent_key_ptr)
                    let child_key_ptr = keys.get(link_index) else:
                        setup_ok = false
                        break
                    let child_key = unsafe: read(child_key_ptr)
                    let child_row = this.nodes.get(child_key.index) else:
                        setup_ok = false
                        break
                    unsafe:
                        read(child_row).has_parent = true
                        read(child_row).parent_index = parent_key.index
                        read(child_row).parent_generation = parent_key.generation
                    let parent_row = this.nodes.get(parent_key.index) else:
                        setup_ok = false
                        break
                    unsafe: read(parent_row).children.push(child_key)
                link_index += 1
        if setup_ok:
            var attach_index: ptr_uint = 0
            while attach_index < document.nodes.len():
                let node_ptr = document.nodes.get(attach_index) else:
                    break
                let node = unsafe: read(node_ptr)
                let key_ptr = keys.get(attach_index) else:
                    setup_ok = false
                    break
                let key = unsafe: read(key_ptr)
                var comp_index: ptr_uint = 0
                while comp_index < node.components.len():
                    let comp_ptr = node.components.get(comp_index) else:
                        break
                    let comp = unsafe: read(comp_ptr)
                    let def_ptr = unsafe: read(registry).find_component(comp.type_id.as_str()) else:
                        setup_ok = false
                        break
                    let def_fields = unsafe: read(def_ptr).fields
                    var bag = ComponentBag(values = vec.Vec[value_mod.FieldValue].with_capacity(def_fields.len()))
                    var field_index: ptr_uint = 0
                    while field_index < def_fields.len():
                        let field_def_ptr = def_fields.get(field_index) else:
                            break
                        let field_def = unsafe: read(field_def_ptr)
                        let found = scene_mod.scene_field_index(comp, field_def.id.as_str())
                        match found:
                            Option.some as found_payload:
                                let sf_ptr = comp.fields.get(found_payload.value) else:
                                    break
                                bag.values.push(unsafe: read(sf_ptr).value.clone())
                            Option.none:
                                if field_def.has_default:
                                    bag.values.push(field_def.default_value.clone())
                                else:
                                    setup_ok = false
                                    break
                        if not setup_ok:
                            break
                        field_index += 1
                    if not setup_ok:
                        bag.release()
                        break
                    let column_opt = this.ensure_column(comp.type_id.as_str(), def_fields.len()) else:
                        bag.release()
                        setup_ok = false
                        break
                    let column_ptr = this.columns.get(column_opt) else:
                        bag.release()
                        setup_ok = false
                        break
                    if unsafe: read(column_ptr).rows.has(key.index):
                        bag.release()
                        return Result[bool, errors.RuntimeError].failure(
                            error = errors.make_runtime_error("BOBA_DUPLICATE_COMPONENT", "node has two components of one type"),
                        )
                    unsafe: read(column_ptr).rows.set(key.index, bag)
                    comp_index += 1
                if not setup_ok:
                    break
                attach_index += 1
        if not setup_ok:
            this.discard_partial_scene(ref_of(created_handles), initial_columns)
            keys.release()
            created_handles.release()
            return Result[bool, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCENE_LOAD", "scene instantiation failed"),
            )
        this.refresh_effective_from_roots()
        var preorder = this.collect_all_preorder()
        var pindex: ptr_uint = 0
        while pindex < preorder.len():
            let hp = preorder.get(pindex) else:
                break
            let handle = unsafe: read(hp)
            if this.lifecycle_node_present(handle):
                this.invoke_node_hooks(handle, 0)
                this.emit_lifecycle(handle, "create")
            pindex += 1
        var reverse = preorder.len()
        while reverse > 0:
            reverse -= 1
            let hp = preorder.get(reverse) else:
                break
            let handle = unsafe: read(hp)
            if this.lifecycle_node_present(handle):
                this.invoke_node_hooks(handle, 1)
                this.emit_lifecycle(handle, "ready")
        pindex = 0
        while pindex < preorder.len():
            let hp = preorder.get(pindex) else:
                break
            let handle = unsafe: read(hp)
            if this.lifecycle_node_present(handle) and this.node_effective(handle):
                this.invoke_node_hooks(handle, 2)
                this.emit_lifecycle(handle, "enable")
            pindex += 1
        preorder.release()
        keys.release()
        created_handles.release()
        this.transform_dirty = true
        return Result[bool, errors.RuntimeError].success(value = true)

    function snapshot_component_indices() -> vec.Vec[ptr_uint]:
        var indices = vec.Vec[ptr_uint].with_capacity(this.columns.len())
        var index: ptr_uint = 0
        while index < this.columns.len():
            indices.push(index)
            index += 1
        var i: ptr_uint = 1
        while i < indices.len():
            let cur_ptr = indices.get(i) else:
                break
            let cur = unsafe: read(cur_ptr)
            let cur_col = this.columns.get(cur) else:
                break
            let cur_key = unsafe: read(cur_col).type_id.as_str()
            var j = i
            while j > 0:
                let prev_ptr = indices.get(j - 1) else:
                    break
                let prev = unsafe: read(prev_ptr)
                let prev_col = this.columns.get(prev) else:
                    break
                let prev_key = unsafe: read(prev_col).type_id.as_str()
                if prev_key.compare(cur_key) <= 0:
                    break
                unsafe: read(prev_ptr) = cur
                let write_ptr = indices.get(j) else:
                    break
                unsafe: read(write_ptr) = prev
                j -= 1
            i += 1
        return indices

    public function snapshot() -> WorldSnapshot:
        var snapshot = WorldSnapshot(
            tick = this.tick,
            rng_algorithm = string.String.from_str(this.rng.algorithm_version()),
            rng_state = this.rng.state(),
            rng_increment = this.rng.increment(),
            resources_fingerprint = string.String.from_str(this.resources_fingerprint.as_str()),
            nodes = vec.Vec[SnapshotNode].create(),
        )
        var handles = this.live_handles()
        defer: handles.release()
        sort_handles_by_id(ref_of(this), ref_of(handles))
        var registry = this.schema
        var column_indices = this.snapshot_component_indices()
        defer: column_indices.release()
        var node_index: ptr_uint = 0
        while node_index < handles.len():
            let handle_ptr = handles.get(node_index) else:
                break
            let handle = unsafe: read(handle_ptr)
            let row = this.row_ptr(handle) else:
                node_index += 1
                continue
            let data = unsafe: read(row)
            var snap_node = SnapshotNode(
                id = string.String.from_str(data.id.as_str()),
                name = string.String.from_str(data.name.as_str()),
                has_parent = data.has_parent,
                parent_id = string.String.create(),
                local_enabled = data.local_enabled,
                effective_enabled = data.effective_enabled,
                has_transform = false,
                transform = transform_mod.transform_identity(),
                components = vec.Vec[SnapshotComponent].create(),
            )
            if data.has_parent:
                let parent_handle = NodeHandle(world = this.token, index = data.parent_index, generation = data.parent_generation)
                let parent_row = this.row_ptr(parent_handle)
                if parent_row != null:
                    snap_node.parent_id.assign(unsafe: read(parent_row).id.as_str())
            let transform_ptr = this.transforms.get(handle.index)
            if transform_ptr != null:
                snap_node.has_transform = true
                snap_node.transform = unsafe: read(transform_ptr)
            var cindex: ptr_uint = 0
            while cindex < column_indices.len():
                let index_ptr = column_indices.get(cindex) else:
                    break
                let column_ptr = this.columns.get(unsafe: read(index_ptr)) else:
                    break
                let column = unsafe: read(column_ptr)
                if column.rows.has(handle.index):
                    let bag_ptr = column.rows.get(handle.index)
                    if bag_ptr != null:
                        let bag = unsafe: read(bag_ptr)
                        var snap_comp = SnapshotComponent(
                            type_id = string.String.from_str(column.type_id.as_str()),
                            fields = vec.Vec[SnapshotField].create(),
                        )
                        var registry_opt = registry
                        if registry_opt != null:
                            let def_opt = unsafe: read(registry_opt).find_component(column.type_id.as_str())
                            if def_opt != null:
                                let def_ptr = def_opt
                                let def_fields = unsafe: read(def_ptr).fields
                                var findex: ptr_uint = 0
                                while findex < def_fields.len() and findex < bag.values.len():
                                    let fd_ptr = def_fields.get(findex) else:
                                        break
                                    let val_ptr = bag.values.get(findex) else:
                                        break
                                    snap_comp.fields.push(SnapshotField(
                                        id = string.String.from_str(unsafe: read(fd_ptr).id.as_str()),
                                        value = unsafe: read(val_ptr).clone(),
                                    ))
                                    findex += 1
                        snap_node.components.push(snap_comp)
                cindex += 1
            snapshot.nodes.push(snap_node)
            node_index += 1
        return snapshot

    public editable function fork() -> Result[World, errors.RuntimeError]:
        let registry = this.schema else:
            return Result[World, errors.RuntimeError].failure(
                error = errors.make_runtime_error("BOBA_SCHEMA_MISSING", "world has no schema registry"),
            )
        var snapshot = this.snapshot()
        defer: snapshot.release()
        var restored = restore_world_from_snapshot(snapshot, registry) else as failure:
            return Result[World, errors.RuntimeError].failure(error = failure)
        var forked = restored
        match forked.attach_resource_catalog(ptr_of(this.resources)):
            Result.success:
                pass
            Result.failure as failure:
                forked.release()
                return Result[World, errors.RuntimeError].failure(error = failure.error)
        return Result[World, errors.RuntimeError].success(value = forked)

    public editable function restore_rng(state_value: ulong, increment_value: ulong) -> void:
        this.rng.restore(state_value, increment_value)


function sha_ulong_text(input: ulong) -> string.String:
    var output = string.String.create()
    fmt.append_ulong(ref_of(output), input)
    return output


function parse_ulong_decimal(input: str) -> Option[ulong]:
    if input.len == 0:
        return Option[ulong].none()
    let max_value: ulong = ~0ul
    var value: ulong = 0ul
    var index: ptr_uint = 0
    while index < input.len:
        let b = input.byte_at(index)
        if b < 48 or b > 57:
            return Option[ulong].none()
        let digit = ulong<-(b - 48)
        if value > (max_value - digit) / 10ul:
            return Option[ulong].none()
        value = value * 10ul + digit
        index += 1
    return Option[ulong].some(value = value)


function snapshot_value_json(item: value_mod.FieldValue) -> json_mod.JsonValue:
    match item.kind:
        value_mod.FieldKind.boolean:
            return json_mod.make_bool(item.bool_value)
        value_mod.FieldKind.integer:
            return json_mod.make_int(item.int_value)
        value_mod.FieldKind.enum_:
            return json_mod.make_int(item.int_value)
        value_mod.FieldKind.floating:
            return json_mod.make_float(item.float_value)
        value_mod.FieldKind.text:
            return json_mod.make_string_copy(item.text_value.as_str())
        value_mod.FieldKind.reference:
            var ref_obj = json_mod.make_object()
            ref_obj.set_string("$asset", item.text_value.as_str())
            return ref_obj
    return json_mod.make_null()


public function snapshot_to_json(snapshot: WorldSnapshot) -> json_mod.JsonValue:
    var root = json_mod.make_object()
    root.set_string("format", "boba.snapshot.v1")
    if snapshot.resources_fingerprint.len > 0:
        root.set_string("resources_fingerprint", snapshot.resources_fingerprint.as_str())
    root.set_int("tick", snapshot.tick)
    var rng_obj = json_mod.make_object()
    rng_obj.set_string("algorithm", snapshot.rng_algorithm.as_str())
    var state_text = sha_ulong_text(snapshot.rng_state)
    defer: state_text.release()
    var inc_text = sha_ulong_text(snapshot.rng_increment)
    defer: inc_text.release()
    rng_obj.set_string("state", state_text.as_str())
    rng_obj.set_string("increment", inc_text.as_str())
    root.set("rng", rng_obj)
    var nodes_array = json_mod.make_array()
    var node_index: ptr_uint = 0
    while node_index < snapshot.nodes.len():
        let node_ptr = snapshot.nodes.get(node_index) else:
            break
        let node = unsafe: read(node_ptr)
        var node_obj = json_mod.make_object()
        node_obj.set_string("id", node.id.as_str())
        node_obj.set_string("name", node.name.as_str())
        if node.has_parent:
            node_obj.set_string("parent", node.parent_id.as_str())
        else:
            node_obj.set_null("parent")
        node_obj.set_bool("enabled", node.local_enabled)
        node_obj.set_bool("effective_enabled", node.effective_enabled)
        if node.has_transform:
            var tr = json_mod.make_object()
            tr.set_float("x", node.transform.x)
            tr.set_float("y", node.transform.y)
            tr.set_float("rotation", node.transform.rotation)
            tr.set_float("scale_x", node.transform.scale_x)
            tr.set_float("scale_y", node.transform.scale_y)
            node_obj.set("transform", tr)
        var comps = json_mod.make_array()
        var cindex: ptr_uint = 0
        while cindex < node.components.len():
            let comp_ptr = node.components.get(cindex) else:
                break
            let comp = unsafe: read(comp_ptr)
            var comp_obj = json_mod.make_object()
            comp_obj.set_string("type", comp.type_id.as_str())
            var fields_obj = json_mod.make_object()
            var findex: ptr_uint = 0
            while findex < comp.fields.len():
                let field_ptr = comp.fields.get(findex) else:
                    break
                let field = unsafe: read(field_ptr)
                fields_obj.set(field.id.as_str(), snapshot_value_json(field.value))
                findex += 1
            comp_obj.set("fields", fields_obj)
            comps.push(comp_obj)
            cindex += 1
        node_obj.set("components", comps)
        nodes_array.push(node_obj)
        node_index += 1
    root.set("nodes", nodes_array)
    return root


function doc_fail[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(error = errors.make_runtime_error(code, message))


function snapshot_check_keys(obj: ptr[json_mod.JsonValue], allowed: span[str], context: str) -> Option[errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return Option[errors.RuntimeError].some(value = errors.make_runtime_error("BOBA_DOCUMENT_TYPE", "object expected"))
    var index: ptr_uint = 0
    while index < unsafe: read(obj).object_len():
        let entry = unsafe: read(obj).object_entries.get(index) else:
            break
        let key = unsafe: read(entry).key.as_str()
        var found = false
        var aindex: ptr_uint = 0
        while aindex < allowed.len:
            if unsafe: read(allowed.data + aindex).equal(key):
                found = true
                break
            aindex += 1
        if not found:
            var message = string.String.create()
            message.append(context)
            message.append(": unknown field '")
            message.append(key)
            message.append("'")
            return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                code = string.String.from_str("BOBA_DOCUMENT_FIELD"),
                message = message,
            ))
        index += 1
    return Option[errors.RuntimeError].none()


function snapshot_req_string(obj: ptr[json_mod.JsonValue], key: str, context: str) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return doc_fail[string.String]("BOBA_DOCUMENT_FIELD", "missing required string field")
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return doc_fail[string.String]("BOBA_DOCUMENT_TYPE", "expected string field")


function snapshot_opt_string(obj: ptr[json_mod.JsonValue], key: str, default_value: str) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(default_value))
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return doc_fail[string.String]("BOBA_DOCUMENT_TYPE", "expected string field")


function snapshot_opt_bool(obj: ptr[json_mod.JsonValue], key: str, default_value: bool) -> Result[bool, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[bool, errors.RuntimeError].success(value = default_value)
    match unsafe: read(field).as_bool():
        Option.some as parsed:
            return Result[bool, errors.RuntimeError].success(value = parsed.value)
        Option.none:
            return doc_fail[bool]("BOBA_DOCUMENT_TYPE", "expected boolean field")


function snapshot_parse_transform(obj: ptr[json_mod.JsonValue]) -> Result[transform_mod.Transform2D, errors.RuntimeError]:
    var keys = array[str, 5]("x", "y", "rotation", "scale_x", "scale_y")
    match snapshot_check_keys(obj, keys.as_span(), "snapshot transform"):
        Option.some as issue:
            return Result[transform_mod.Transform2D, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var values = array[double, 5](0.0, 0.0, 0.0, 1.0, 1.0)
    var key_index: ptr_uint = 0
    while key_index < 5:
        let key_name = keys[key_index]
        let field = unsafe: read(obj).get(key_name) else:
            key_index += 1
            continue
        match unsafe: read(field).as_float():
            Option.some as parsed:
                values[key_index] = parsed.value
            Option.none:
                return doc_fail[transform_mod.Transform2D]("BOBA_DOCUMENT_TYPE", "transform value must be a number")
        key_index += 1
    return Result[transform_mod.Transform2D, errors.RuntimeError].success(value = transform_mod.Transform2D(
        x = values[0],
        y = values[1],
        rotation = values[2],
        scale_x = values[3],
        scale_y = values[4],
    ))


public function snapshot_from_json(
    root: ptr[json_mod.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[WorldSnapshot, errors.RuntimeError]:
    if not unsafe: read(root).is_object():
        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_TYPE", "snapshot root must be an object")
    var root_keys = array[str, 5]("format", "tick", "rng", "nodes", "resources_fingerprint")
    match snapshot_check_keys(root, root_keys.as_span(), "snapshot"):
        Option.some as issue:
            return Result[WorldSnapshot, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var format_value = try snapshot_req_string(root, "format", "snapshot")
    if not format_value.as_str().equal("boba.snapshot.v1"):
        var message = string.String.create()
        message.append("unsupported snapshot format '")
        message.append(format_value.as_str())
        message.append("'")
        format_value.release()
        return Result[WorldSnapshot, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_FORMAT_VERSION"),
            message = message,
        ))
    format_value.release()
    let tick_field = unsafe: read(root).get("tick") else:
        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_FIELD", "snapshot requires tick")
    let tick_value = unsafe: read(tick_field).as_int() else:
        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_TYPE", "tick must be an integer")
    let rng_field = unsafe: read(root).get_object("rng") else:
        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_FIELD", "snapshot requires rng")
    var rng_obj = rng_field
    var rng_keys = array[str, 3]("algorithm", "state", "increment")
    match snapshot_check_keys(rng_obj, rng_keys.as_span(), "snapshot rng"):
        Option.some as issue:
            return Result[WorldSnapshot, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var algorithm = try snapshot_req_string(rng_obj, "algorithm", "snapshot rng")
    var state_text = try snapshot_req_string(rng_obj, "state", "snapshot rng")
    var inc_text = try snapshot_req_string(rng_obj, "increment", "snapshot rng")
    let state_value = parse_ulong_decimal(state_text.as_str()) else:
        state_text.release()
        inc_text.release()
        algorithm.release()
        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_TYPE", "rng state is not a decimal ulong")
    let inc_value = parse_ulong_decimal(inc_text.as_str()) else:
        state_text.release()
        inc_text.release()
        algorithm.release()
        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_TYPE", "rng increment is not a decimal ulong")
    state_text.release()
    inc_text.release()
    var resources_fp = try snapshot_opt_string(root, "resources_fingerprint", "")
    var snapshot = WorldSnapshot(
        tick = tick_value,
        rng_algorithm = algorithm,
        rng_state = state_value,
        rng_increment = inc_value,
        resources_fingerprint = resources_fp,
        nodes = vec.Vec[SnapshotNode].create(),
    )
    var completed = false
    defer:
        if not completed:
            snapshot.release()
    var index_by_id = map_mod.Map[str, ptr_uint].create()
    defer: index_by_id.release()
    let nodes_field = unsafe: read(root).get_array("nodes") else:
        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_FIELD", "snapshot requires nodes array")
    var nodes_array = nodes_field
    var node_index: ptr_uint = 0
    while node_index < unsafe: read(nodes_array).array_len():
        if node_index >= scene_mod.MAX_SCENE_NODES:
            return doc_fail[WorldSnapshot]("BOBA_LIMIT", "snapshot node count exceeds limit")
        let item = unsafe: read(nodes_array).array_get(node_index) else:
            break
        let node_keys = array[str, 7]("id", "name", "parent", "enabled", "effective_enabled", "transform", "components")
        match snapshot_check_keys(item, node_keys.as_span(), "snapshot node"):
            Option.some as issue:
                return Result[WorldSnapshot, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        var id = try snapshot_req_string(item, "id", "snapshot node")
        var name = try snapshot_opt_string(item, "name", id.as_str())
        var has_parent = false
        var parent_id = string.String.create()
        let parent_field = unsafe: read(item).get("parent")
        if parent_field != null:
            if not unsafe: read(parent_field).is_null():
                match unsafe: read(parent_field).as_string():
                    Option.some as parsed:
                        has_parent = true
                        parent_id.assign(parsed.value)
                    Option.none:
                        id.release()
                        name.release()
                        parent_id.release()
                        return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_TYPE", "snapshot parent must be string or null")
        var local_enabled = try snapshot_opt_bool(item, "enabled", true)
        var effective_enabled = try snapshot_opt_bool(item, "effective_enabled", local_enabled)
        var has_transform = false
        var tr_value = transform_mod.transform_identity()
        let tr_field = unsafe: read(item).get("transform")
        if tr_field != null:
            if not unsafe: read(tr_field).is_object():
                id.release()
                name.release()
                parent_id.release()
                return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_TYPE", "snapshot transform must be an object")
            match snapshot_parse_transform(tr_field):
                Result.success as parsed:
                    tr_value = parsed.value
                    has_transform = true
                Result.failure as failure:
                    id.release()
                    name.release()
                    parent_id.release()
                    return Result[WorldSnapshot, errors.RuntimeError].failure(error = failure.error)
        var snap_node = SnapshotNode(
            id = id,
            name = name,
            has_parent = has_parent,
            parent_id = parent_id,
            local_enabled = local_enabled,
            effective_enabled = effective_enabled,
            has_transform = has_transform,
            transform = tr_value,
            components = vec.Vec[SnapshotComponent].create(),
        )
        var node_completed = false
        defer:
            if not node_completed:
                snap_node.release()
        let comps_field = unsafe: read(item).get("components")
        if comps_field != null:
            if not unsafe: read(comps_field).is_array():
                return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_TYPE", "snapshot components must be an array")
            var cindex: ptr_uint = 0
            while cindex < unsafe: read(comps_field).array_len():
                let comp_item = unsafe: read(comps_field).array_get(cindex) else:
                    break
                var comp_keys = array[str, 2]("type", "fields")
                match snapshot_check_keys(comp_item, comp_keys.as_span(), "snapshot component"):
                    Option.some as issue:
                        return Result[WorldSnapshot, errors.RuntimeError].failure(error = issue.value)
                    Option.none:
                        pass
                var type_id = try snapshot_req_string(comp_item, "type", "snapshot component")
                let definition = unsafe: read(registry).find_component(type_id.as_str()) else:
                    type_id.release()
                    return doc_fail[WorldSnapshot]("BOBA_UNKNOWN_TYPE", "snapshot references unknown component type")
                let fields_ptr = unsafe: read(comp_item).get_object("fields") else:
                    type_id.release()
                    return doc_fail[WorldSnapshot]("BOBA_DOCUMENT_FIELD", "snapshot component requires fields object")
                let fields_obj = fields_ptr
                var snap_comp = SnapshotComponent(
                    type_id = type_id,
                    fields = vec.Vec[SnapshotField].create(),
                )
                let def_fields = unsafe: read(definition).fields
                var fidx: ptr_uint = 0
                while fidx < def_fields.len():
                    let fd_ptr = def_fields.get(fidx) else:
                        break
                    let fd = unsafe: read(fd_ptr)
                    let fid = fd.id.as_str()
                    let provided = unsafe: read(fields_obj).get(fid)
                    if provided != null:
                        match unsafe: read(registry).decode_field_value(type_id.as_str(), fid, provided, false):
                            Result.success as decoded:
                                snap_comp.fields.push(SnapshotField(
                                    id = string.String.from_str(fid),
                                    value = decoded.value,
                                ))
                            Result.failure as failure:
                                var issue = failure.error
                                return Result[WorldSnapshot, errors.RuntimeError].failure(error = errors.RuntimeError(
                                    code = issue.code,
                                    message = issue.message,
                                ))
                    else if fd.has_default:
                        snap_comp.fields.push(SnapshotField(
                            id = string.String.from_str(fid),
                            value = fd.default_value.clone(),
                        ))
                    else:
                        return doc_fail[WorldSnapshot]("BOBA_MISSING_FIELD", "snapshot component misses required field")
                    fidx += 1
                var provided_index: ptr_uint = 0
                while provided_index < unsafe: read(fields_obj).object_len():
                    let entry = unsafe: read(fields_obj).object_entries.get(provided_index) else:
                        break
                    let fid = unsafe: read(entry).key.as_str()
                    if unsafe: read(registry).find_field(type_id.as_str(), fid) == null:
                        return doc_fail[WorldSnapshot]("BOBA_UNKNOWN_FIELD", "snapshot component has unknown field")
                    provided_index += 1
                snap_node.components.push(snap_comp)
                cindex += 1
        if index_by_id.contains(snap_node.id.as_str()):
            return doc_fail[WorldSnapshot]("BOBA_DUPLICATE_ID", "duplicate snapshot node id")
        let _ = index_by_id.set(snap_node.id.as_str(), snapshot.nodes.len())
        snapshot.nodes.push(snap_node)
        node_completed = true
        node_index += 1
    var states = vec.Vec[ubyte].with_capacity(snapshot.nodes.len())
    var state_fill: ptr_uint = 0
    while state_fill < snapshot.nodes.len():
        states.push(0)
        state_fill += 1
    defer: states.release()
    var path = vec.Vec[ptr_uint].create()
    defer: path.release()
    var validate_index: ptr_uint = 0
    while validate_index < snapshot.nodes.len():
        let state_ptr = states.get(validate_index) else:
            break
        if unsafe: read(state_ptr) == 2:
            validate_index += 1
            continue
        path.clear()
        var current = validate_index
        while true:
            let cur_state_ptr = states.get(current) else:
                break
            let cur_state = unsafe: read(cur_state_ptr)
            if cur_state == 1:
                return doc_fail[WorldSnapshot]("BOBA_PARENT_CYCLE", "snapshot parent cycle")
            if cur_state == 2:
                break
            unsafe: read(cur_state_ptr) = 1
            path.push(current)
            let node_ptr = snapshot.nodes.get(current) else:
                break
            let node = unsafe: read(node_ptr)
            if not node.has_parent:
                break
            if node.parent_id.as_str().equal(node.id.as_str()):
                return doc_fail[WorldSnapshot]("BOBA_PARENT_CYCLE", "snapshot node parents itself")
            let parent_lookup = index_by_id.get(node.parent_id.as_str()) else:
                return doc_fail[WorldSnapshot]("BOBA_MISSING_PARENT", "snapshot parent node missing")
            current = unsafe: read(parent_lookup)
        var path_index: ptr_uint = 0
        while path_index < path.len():
            let visited_idx_ptr = path.get(path_index) else:
                break
            let visited_idx = unsafe: read(visited_idx_ptr)
            let visited_state = states.get(visited_idx) else:
                break
            unsafe: read(visited_state) = 2
            path_index += 1
        validate_index += 1
    completed = true
    return Result[WorldSnapshot, errors.RuntimeError].success(value = snapshot)


public function restore_world_from_snapshot(
    snapshot: WorldSnapshot,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[World, errors.RuntimeError]:
    var world = World.create(registry)
    var ok = false
    defer:
        if not ok:
            world.release()
    world.tick = snapshot.tick
    world.restore_rng(snapshot.rng_state, snapshot.rng_increment)
    world.resources_fingerprint.append(snapshot.resources_fingerprint.as_str())
    var keys = vec.Vec[EntityKey].with_capacity(snapshot.nodes.len())
    defer: keys.release()
    var index_by_id = map_mod.Map[str, ptr_uint].with_capacity(snapshot.nodes.len())
    defer: index_by_id.release()
    var index: ptr_uint = 0
    while index < snapshot.nodes.len():
        let node_ptr = snapshot.nodes.get(index) else:
            break
        let node = unsafe: read(node_ptr)
        let key = world.alloc_entity_key()
        keys.push(key)
        let _ = index_by_id.set(node.id.as_str(), index)
        let row = NodeRow(
            id = string.String.from_str(node.id.as_str()),
            name = string.String.from_str(node.name.as_str()),
            has_parent = false,
            parent_index = 0,
            parent_generation = 0,
            children = vec.Vec[EntityKey].create(),
            local_enabled = node.local_enabled,
            effective_enabled = node.effective_enabled,
            pending_destroy = false,
            pending_spawn = false,
        )
        world.nodes.set(key.index, row)
        let inserted_row = world.nodes.get(key.index) else:
            return doc_fail[World, errors.RuntimeError]("BOBA_INTERNAL", "snapshot node row missing")
        let _ = world.node_ids.set(unsafe: read(inserted_row).id.as_str(), key.index)
        if node.has_transform:
            world.transforms.set(key.index, node.transform)
        index += 1
    index = 0
    while index < snapshot.nodes.len():
        let node_ptr = snapshot.nodes.get(index) else:
            break
        let node = unsafe: read(node_ptr)
        if node.has_parent:
            let parent_lookup_ptr = index_by_id.get(node.parent_id.as_str()) else:
                return doc_fail[World, errors.RuntimeError]("BOBA_MISSING_PARENT", "snapshot parent node missing")
            let parent_lookup = unsafe: read(parent_lookup_ptr)
            let parent_key_ptr = keys.get(parent_lookup) else:
                break
            let parent_key = unsafe: read(parent_key_ptr)
            let child_key_ptr = keys.get(index) else:
                break
            let child_key = unsafe: read(child_key_ptr)
            let child_row = world.nodes.get(child_key.index) else:
                break
            unsafe:
                read(child_row).has_parent = true
                read(child_row).parent_index = parent_key.index
                read(child_row).parent_generation = parent_key.generation
            let parent_row = world.nodes.get(parent_key.index) else:
                break
            unsafe: read(parent_row).children.push(child_key)
        index += 1
    index = 0
    while index < snapshot.nodes.len():
        let node_ptr = snapshot.nodes.get(index) else:
            break
        let node = unsafe: read(node_ptr)
        let key_ptr = keys.get(index) else:
            break
        let key = unsafe: read(key_ptr)
        var cindex: ptr_uint = 0
        while cindex < node.components.len():
            let comp_ptr = node.components.get(cindex) else:
                break
            let comp = unsafe: read(comp_ptr)
            let def_ptr = unsafe: read(registry).find_component(comp.type_id.as_str()) else:
                return doc_fail[World, errors.RuntimeError]("BOBA_UNKNOWN_TYPE", "snapshot references unknown component type")
            let def_fields = unsafe: read(def_ptr).fields
            var bag = ComponentBag(values = vec.Vec[value_mod.FieldValue].with_capacity(def_fields.len()))
            var fidx: ptr_uint = 0
            while fidx < def_fields.len():
                let fd_ptr = def_fields.get(fidx) else:
                    break
                let fd = unsafe: read(fd_ptr)
                var found_index = false
                var cfidx: ptr_uint = 0
                while cfidx < comp.fields.len():
                    let cf_ptr = comp.fields.get(cfidx) else:
                        break
                    if unsafe: read(cf_ptr).id.as_str().equal(fd.id.as_str()):
                        bag.values.push(unsafe: read(cf_ptr).value.clone())
                        found_index = true
                        break
                    cfidx += 1
                if not found_index:
                    if fd.has_default:
                        bag.values.push(fd.default_value.clone())
                    else:
                        bag.release()
                        return doc_fail[World, errors.RuntimeError]("BOBA_MISSING_FIELD", "snapshot component misses required field")
                fidx += 1
            let column_opt = world.ensure_column(comp.type_id.as_str(), def_fields.len()) else:
                bag.release()
                return doc_fail[World, errors.RuntimeError]("BOBA_INTERNAL", "could not create snapshot component column")
            let column_ptr = world.columns.get(column_opt) else:
                bag.release()
                return doc_fail[World, errors.RuntimeError]("BOBA_INTERNAL", "snapshot component column missing")
            unsafe: read(column_ptr).rows.set(key.index, bag)
            cindex += 1
        index += 1
    world.transform_dirty = true
    ok = true
    return Result[World, errors.RuntimeError].success(value = world)
