## Runtime stress and microbenchmark probe for M3.5 memory/performance work.

import std.env as env_mod
import std.fmt as fmt
import std.fs as fs
import std.stdio as io
import std.string as string
import std.time as time_mod
import std.vec as vec

import boba.runtime.composition as composition
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.world as world_mod
import boba.runtime.value as value_mod

const PROBE_DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"components\":["
    "{\"id\":\"demo.health\",\"name\":\"Health\",\"fields\":["
    "{\"id\":\"hp.current\",\"name\":\"current\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50},"
    "{\"id\":\"hp.maximum\",\"name\":\"maximum\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":100}"
    "]},"
    "{\"id\":\"demo.label\",\"name\":\"Label\",\"fields\":["
    "{\"id\":\"label.text\",\"name\":\"text\",\"kind\":\"text\",\"default\":\"\"}"
    "]}],\"resources\":[{\"id\":\"probe.recipe\",\"name\":\"Recipe\",\"fields\":["
    "{\"id\":\"recipe.cost\",\"name\":\"cost\",\"kind\":\"integer\",\"min\":1,\"max\":10,\"default\":2,\"editable\":true},"
    "{\"id\":\"recipe.duration\",\"name\":\"duration\",\"kind\":\"integer\",\"min\":1,\"max\":10,\"default\":2,\"editable\":true}"
    "]}]}"
)

const COMP_TARGET: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.target\",\"nodes\":["
    "{\"id\":\"body\",\"parent\":null,\"name\":\"Target\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":20,\"hp.maximum\":100}}]}]}"
)

const COMP_VETERAN: str = (
    "{\"format\":\"boba.scene.v2\",\"id\":\"scene.veteran\",\"base\":\"scene.target\","
    "\"nodes\":[],\"instances\":[],\"overrides\":["
    "{\"path\":[],\"node\":\"body\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":35}]}"
)

const COMP_GROUP: str = (
    "{\"format\":\"boba.scene.v2\",\"id\":\"scene.group\",\"nodes\":["
    "{\"id\":\"anchor\",\"parent\":null,\"name\":\"Group\",\"enabled\":true,\"components\":[]}],"
    "\"instances\":[{\"id\":\"guard\",\"scene\":\"scene.veteran\",\"parent\":\"anchor\"}],"
    "\"overrides\":[]}"
)

const COMP_ARENA: str = (
    "{\"format\":\"boba.scene.v2\",\"id\":\"scene.arena\",\"nodes\":[],"
    "\"instances\":[{\"id\":\"west\",\"scene\":\"scene.group\",\"parent\":null},"
    "{\"id\":\"east\",\"scene\":\"scene.group\",\"parent\":null}],"
    "\"overrides\":[{\"path\":[\"east\",\"guard\"],\"node\":\"body\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":45}]}"
)

const COMP_CYCLE: str = (
    "{\"format\":\"boba.scene.v2\",\"id\":\"scene.cycle\",\"base\":\"scene.cycle\","
    "\"nodes\":[],\"instances\":[],\"overrides\":[]}"
)

const PROBE_RESOURCE_PLANK: str = (
    "{\"format\":\"boba.resource.v1\",\"id\":\"probe.plank\",\"type\":\"probe.recipe\","
    "\"fields\":{\"recipe.cost\":2,\"recipe.duration\":2}}"
)

const PROBE_RESOURCE_VARIANT: str = (
    "{\"format\":\"boba.resource.v1\",\"id\":\"probe.premium\",\"type\":\"probe.recipe\","
    "\"base\":\"probe.plank\",\"fields\":{\"recipe.cost\":3}}"
)

const PROBE_SCENE: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.probe\",\"nodes\":["
    "{\"id\":\"a\",\"parent\":null,\"name\":\"A\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}]},"
    "{\"id\":\"b\",\"parent\":null,\"name\":\"B\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":30,\"hp.maximum\":30}}]}]}"
)


function env_uint(name: str, fallback: ptr_uint) -> ptr_uint:
    match env_mod.get(name):
        Option.some as raw:
            if raw.value.len == 0:
                return fallback
            var value: ptr_uint = 0
            var index: ptr_uint = 0
            while index < raw.value.len:
                let b = raw.value.byte_at(index)
                if b < 48 or b > 57:
                    return fallback
                value = value * 10z + ptr_uint<-(b - 48)
                index += 1
            return value
        Option.none:
            return fallback


function monotonic_ns() -> ulong:
    var value = zero[time_mod.TimeSpec]
    let _ = time_mod.monotonic(ref_of(value))
    return ulong<-value.tv_sec * 1000000000ul + ulong<-value.tv_nsec


function format_ms(output: ref[string.String], elapsed_ns: ulong) -> void:
    let whole_ms = elapsed_ns / 1000000ul
    fmt.append_ulong(output, whole_ms)
    output.push_byte(46)
    let remaining = elapsed_ns % 1000000ul
    var digits: ulong = 100000ul
    while digits > 0ul:
        let digit = (remaining / digits) % 10ul
        fmt.append_ulong(output, digit)
        digits = digits / 10ul


function read_rss_kb() -> long:
    match fs.read_text("/proc/self/status"):
        Result.success as payload:
            var content = payload.value
            defer: content.release()
            let haystack = content.as_str()
            match haystack.find_substring("VmRSS:"):
                Option.some as offset:
                    var index = offset.value + 6
                    while index < haystack.len and (haystack.byte_at(index) == 32 or haystack.byte_at(index) == 9):
                        index += 1
                    var value: long = 0
                    while index < haystack.len:
                        let b = haystack.byte_at(index)
                        if b < 48 or b > 57:
                            break
                        value = value * 10 + long<-(b - 48)
                        index += 1
                    return value
                Option.none:
                    return 0
        Result.failure as failure:
            failure.error.release()
            return 0


function add_probe_doc(
    catalog: ref[composition.SceneCatalog],
    text_value: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> void:
    var root = json.parse_json(text_value) else as error:
        fatal(c"probe composition scene parse failed")
    defer: root.release()
    var doc = composition.parse_scene_document_authored(ptr_of(root), registry) else as failure:
        fatal(c"probe composition scene invalid")
        failure.release()
        return
    let added = composition.scene_catalog_add(catalog, doc, registry)
    doc.release()
    match added:
        Result.success:
            pass
        Result.failure as failure:
            fatal(c"probe composition catalog add failed")
            failure.error.release()


function composition_cycle(registry: ptr[schema_mod.SchemaRegistry], cycle: ptr_uint) -> long:
    var catalog = composition.SceneCatalog.create()
    add_probe_doc(ref_of(catalog), COMP_TARGET, registry)
    add_probe_doc(ref_of(catalog), COMP_VETERAN, registry)
    add_probe_doc(ref_of(catalog), COMP_GROUP, registry)
    add_probe_doc(ref_of(catalog), COMP_ARENA, registry)
    add_probe_doc(ref_of(catalog), COMP_CYCLE, registry)
    var checksum: long = 0
    var resolved = composition.resolve_scene_catalog(ptr_of(catalog), "scene.arena", registry) else as failure:
        fatal(c"probe composition resolve failed")
        failure.release()
        catalog.release()
        return 0
    var w = world_mod.World.create(registry)
    match resolved.instantiate_into(ref_of(w)):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    let west_path = array[str, 2]("west", "guard")
    let east_path = array[str, 2]("east", "guard")
    match resolved.find_world_node(ref_of(w), west_path.as_span(), "body"):
        Option.some as handle:
            match w.get_int_field(handle.value, "demo.health", "hp.current"):
                Option.some as value:
                    checksum += value.value
                Option.none:
                    checksum -= 1
        Option.none:
            checksum -= 100
    match resolved.find_world_node(ref_of(w), east_path.as_span(), "body"):
        Option.some as handle:
            match w.get_int_field(handle.value, "demo.health", "hp.current"):
                Option.some as value:
                    checksum += value.value
                Option.none:
                    checksum -= 1
        Option.none:
            checksum -= 100
    let failed_opt = composition.resolve_scene_catalog(
        ptr_of(catalog), "scene.cycle", registry,
    )
    match failed_opt:
        Result.success as payload:
            payload.value.release()
            checksum -= 1000
        Result.failure as failure:
            checksum += long<-failure.error.code.len
            failure.error.release()
    let _ = cycle
    w.release()
    resolved.release()
    catalog.release()
    return checksum


function run_composition_bench() -> void:
    var registry = load_registry()
    defer: registry.release()
    var catalog = composition.SceneCatalog.create()
    defer: catalog.release()
    add_probe_doc(ref_of(catalog), COMP_TARGET, ptr_of(registry))
    add_probe_doc(ref_of(catalog), COMP_VETERAN, ptr_of(registry))
    add_probe_doc(ref_of(catalog), COMP_GROUP, ptr_of(registry))
    let instance_count: ptr_uint = 64z
    var root_text = string.String.create()
    defer: root_text.release()
    root_text.append("{\"format\":\"boba.scene.v2\",\"id\":\"scene.repeated\",\"nodes\":[")
    root_text.append("{\"id\":\"stage\",\"parent\":null,\"name\":\"Stage\",\"enabled\":true,\"components\":[]}],")
    root_text.append("\"instances\":[")
    var index: ptr_uint = 0
    while index < instance_count:
        if index > 0:
            root_text.append(",")
        root_text.append("{\"id\":\"i")
        fmt.append_ptr_uint(ref_of(root_text), index)
        root_text.append("\",\"scene\":\"scene.group\",\"parent\":\"stage\"}")
        index += 1
    root_text.append("],\"overrides\":[]}")
    add_probe_doc(ref_of(catalog), root_text.as_str(), ptr_of(registry))
    var resolve_start = monotonic_ns()
    var resolved = composition.resolve_scene_catalog(ptr_of(catalog), "scene.repeated", ptr_of(registry)) else as failure:
        fatal(c"probe composition bench resolve failed")
        failure.release()
        return
    let resolve_ns = monotonic_ns() - resolve_start
    var w = world_mod.World.create(ptr_of(registry))
    var instantiate_start = monotonic_ns()
    match resolved.instantiate_into(ref_of(w)):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    let instantiate_ns = monotonic_ns() - instantiate_start
    let node_count = resolved.scene.nodes.len()
    var component_count: ptr_uint = 0
    var index2: ptr_uint = 0
    while index2 < resolved.scene.nodes.len():
        let np = resolved.scene.nodes.get(index2) else:
            break
        component_count += unsafe: read(np).components.len()
        index2 += 1
    var output = string.String.create()
    defer: output.release()
    output.append("composition_bench instances=")
    fmt.append_ptr_uint(ref_of(output), instance_count)
    output.append(" resolved_nodes=")
    fmt.append_ptr_uint(ref_of(output), node_count)
    output.append(" components=")
    fmt.append_ptr_uint(ref_of(output), component_count)
    output.append(" resolve_ms=")
    format_ms(ref_of(output), resolve_ns)
    output.append(" instantiate_ms=")
    format_ms(ref_of(output), instantiate_ns)
    output.append(" rss_kb=")
    fmt.append_long(ref_of(output), read_rss_kb())
    io.print_line(output.as_str())
    w.release()
    resolved.release()


function load_registry() -> schema_mod.SchemaRegistry:
    var root = json.parse_json(PROBE_DESC) else as error:
        fatal(c"probe descriptor parse failed")
    defer: root.release()
    match schema_mod.parse_descriptor(ptr_of(root)):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            fatal(c"probe descriptor invalid")
            return schema_mod.SchemaRegistry.create()


function load_scene(text_value: str, registry: ptr[schema_mod.SchemaRegistry]) -> scene_mod.SceneSpec:
    var root = json.parse_json(text_value) else as error:
        fatal(c"probe scene parse failed")
    defer: root.release()
    match scene_mod.parse_scene_document(ptr_of(root), registry):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            fatal(c"probe scene invalid")
            return scene_mod.SceneSpec.create()


function build_sparse_scene(node_count: ptr_uint) -> string.String:
    var text_value = string.String.create()
    text_value.append("{\"format\":\"boba.scene.v1\",\"id\":\"scene.bench\",\"nodes\":[")
    var index: ptr_uint = 0
    while index < node_count:
        if index > 0:
            text_value.append(",")
        text_value.append("{\"id\":\"n")
        fmt.append_ptr_uint(ref_of(text_value), index)
        text_value.append("\",\"parent\":null,\"name\":\"Node ")
        fmt.append_ptr_uint(ref_of(text_value), index)
        text_value.append("\",\"enabled\":true,\"components\":[")
        if index % 10 == 0:
            text_value.append("{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}")
        text_value.append("]}")
        index += 1
    text_value.append("]}")
    return text_value


function run_bench() -> void:
    let node_count = env_uint("BOBA_PROBE_N", 1000z)
    var registry = load_registry()
    defer: registry.release()
    var scene_text = build_sparse_scene(node_count)
    defer: scene_text.release()
    var doc = load_scene(scene_text.as_str(), ptr_of(registry))
    defer: doc.release()
    var world = world_mod.World.create(ptr_of(registry))
    var create_start = monotonic_ns()
    match world.instantiate_scene(doc):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            fatal(c"probe instantiate failed")
    let create_ns = monotonic_ns() - create_start
    var handles = world.live_handles()
    defer: handles.release()
    var read_start = monotonic_ns()
    var sum: long = 0
    var repeat: ptr_uint = 0
    while repeat < 3:
        var index: ptr_uint = 0
        while index < handles.len():
            let hp = handles.get(index) else:
                break
            let handle = unsafe: read(hp)
            match world.get_int_field(handle, "demo.health", "hp.current"):
                Option.some as value:
                    sum += value.value
                Option.none:
                    pass
            index += 1
        repeat += 1
    let read_ns = monotonic_ns() - read_start
    var snap_start = monotonic_ns()
    var snapshot = world.snapshot()
    var snapshot_json = world_mod.snapshot_to_json(snapshot)
    var snapshot_text = json.render_json(snapshot_json)
    let snapshot_ns = monotonic_ns() - snap_start
    snapshot_json.release()
    var restore_start = monotonic_ns()
    var parsed = json.parse_json(snapshot_text.as_str()) else as error:
        fatal(c"probe snapshot parse failed")
    defer: parsed.release()
    var decoded_snapshot = world_mod.snapshot_from_json(ptr_of(parsed), ptr_of(registry)) else as failure:
        fatal(c"probe snapshot decode failed")
    defer: decoded_snapshot.release()
    var restored = world_mod.restore_world_from_snapshot(decoded_snapshot, ptr_of(registry)) else as failure:
        fatal(c"probe snapshot restore failed")
    defer: restored.release()
    let restore_ns = monotonic_ns() - restore_start
    ## Entity creation/destruction churn on a separate world.
    var churn = world_mod.World.create(ptr_of(registry))
    defer: churn.release()
    var churn_handles = vec.Vec[world_mod.NodeHandle].with_capacity(node_count)
    defer: churn_handles.release()
    var id_text = string.String.create()
    defer: id_text.release()
    var spawn_start = monotonic_ns()
    var index: ptr_uint = 0
    while index < node_count:
        id_text.clear()
        id_text.append("c")
        fmt.append_ptr_uint(ref_of(id_text), index)
        let spawned = churn.spawn_node(id_text.as_str(), "Churn") else as failure:
            fatal(c"probe spawn failed")
            continue
        churn_handles.push(spawned)
        match churn.add_component(spawned, "demo.health"):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
        index += 1
    let spawn_ns = monotonic_ns() - spawn_start
    var destroy_start = monotonic_ns()
    var reverse = churn_handles.len()
    while reverse > 0:
        reverse -= 1
        let hp = churn_handles.get(reverse) else:
            break
        match churn.destroy_node(unsafe: read(hp)):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
    let destroy_ns = monotonic_ns() - destroy_start
    var output = string.String.create()
    defer: output.release()
    output.append("bench n=")
    fmt.append_ptr_uint(ref_of(output), node_count)
    output.append(" scene_create_ms=")
    format_ms(ref_of(output), create_ns)
    output.append(" component_read_ms=")
    format_ms(ref_of(output), read_ns)
    output.append(" snapshot_ms=")
    format_ms(ref_of(output), snapshot_ns)
    output.append(" restore_ms=")
    format_ms(ref_of(output), restore_ns)
    output.append(" entity_create_ms=")
    format_ms(ref_of(output), spawn_ns)
    output.append(" entity_destroy_ms=")
    format_ms(ref_of(output), destroy_ns)
    output.append(" checksum=")
    fmt.append_long(ref_of(output), sum)
    output.append(" rss_kb=")
    fmt.append_long(ref_of(output), read_rss_kb())
    io.print_line(output.as_str())
    snapshot.release()
    snapshot_text.release()
    world.release()


function resource_add(catalog: ref[resource_mod.ResourceCatalog], text_value: str, registry: ptr[schema_mod.SchemaRegistry], source: str) -> bool:
    var root = json.parse_json(text_value) else as error:
        return false
    defer: root.release()
    var doc = resource_mod.parse_resource_document_authored(ptr_of(root), registry) else as failure:
        failure.release()
        return false
    defer: doc.release()
    let added = resource_mod.resource_catalog_add(ref_of(catalog), doc, registry, source)
    match added:
        Result.success:
            return true
        Result.failure as failure:
            failure.error.release()
            return false


function resource_cycle(registry: ptr[schema_mod.SchemaRegistry], cycle: ptr_uint) -> long:
    var catalog = resource_mod.ResourceCatalog.create()
    if not resource_add(ref_of(catalog), PROBE_RESOURCE_PLANK, registry, "plank.json") or
        not resource_add(ref_of(catalog), PROBE_RESOURCE_VARIANT, registry, "variant.json"):
        catalog.release()
        fatal(c"probe resource catalog add failed")
        return 0
    let valid = resource_mod.validate_resource_catalog(ptr_of(catalog), registry) else as failure:
        failure.release()
        catalog.release()
        fatal(c"probe resource validation failed")
        return 0
    let _ = valid
    var resolved = resource_mod.resolve_resource_catalog(ptr_of(catalog), "probe.premium", registry) else as failure:
        failure.release()
        catalog.release()
        fatal(c"probe resource resolve failed")
        return 0
    let field = resolved.find_field("recipe.cost") else:
        resolved.release()
        catalog.release()
        fatal(c"probe resource field missing")
        return 0
    var checksum: long = unsafe: read(field).value.int_value + long<-(cycle % 3z)
    resolved.release()
    var snapshot = resource_mod.resource_snapshot_to_json(ptr_of(catalog), registry) else as failure:
        failure.release()
        catalog.release()
        fatal(c"probe resource snapshot failed")
        return 0
    var snapshot_text = json.render_json(snapshot)
    var parsed_snapshot = json.parse_json(snapshot_text.as_str()) else as error:
        fatal(c"probe resource snapshot parse failed")
        snapshot.release()
        snapshot_text.release()
        catalog.release()
        return 0
    defer: parsed_snapshot.release()
    var replacement = resource_mod.resource_catalog_from_snapshot(ptr_of(parsed_snapshot), registry) else as failure:
        fatal(c"probe resource snapshot restore failed")
        failure.release()
        snapshot.release()
        snapshot_text.release()
        catalog.release()
        return 0
    ## Malformed load cleanup path.
    var bad_root = json.parse_json("{\"format\":\"boba.resource.v1\",\"id\":\"broken\",\"type\":\"probe.recipe\",\"fields\":{\"recipe.cost\":99}}") else as error:
        fatal(c"probe malformed json failed")
        replacement.release()
        snapshot.release()
        snapshot_text.release()
        catalog.release()
        return 0
    defer: bad_root.release()
    match resource_mod.parse_resource_document_authored(ptr_of(bad_root), registry):
        Result.success as payload:
            payload.value.release()
        Result.failure as failure:
            failure.error.release()
    ## Two simultaneously live Worlds pin independent catalog generations.
    var w1 = world_mod.World.create(registry)
    var w2 = world_mod.World.create(registry)
    match w1.attach_resource_catalog(ptr_of(catalog)):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    match w2.attach_resource_catalog(ptr_of(replacement)):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    match w1.get_resource_field_value("probe.premium", "probe.recipe", "recipe.cost"):
        Result.success as payload:
            checksum += payload.value.int_value
            payload.value.release()
        Result.failure as failure:
            failure.error.release()
    match w2.get_resource_field_value("probe.premium", "probe.recipe", "recipe.cost"):
        Result.success as payload:
            checksum += payload.value.int_value
            payload.value.release()
        Result.failure as failure:
            failure.error.release()
    w1.release()
    w2.release()
    replacement.release()
    snapshot.release()
    snapshot_text.release()
    catalog.release()
    return checksum


function stress_cycle(registry: ptr[schema_mod.SchemaRegistry], scene_doc: ptr[scene_mod.SceneSpec], cycle: ptr_uint) -> long:
    var w = world_mod.World.create(registry)
    match w.instantiate_scene(unsafe: read(scene_doc)):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
    var id_text = string.String.create()
    var checksum: long = 0
    var index: ptr_uint = 0
    while index < 8:
        id_text.clear()
        id_text.append("s")
        fmt.append_ptr_uint(ref_of(id_text), cycle)
        id_text.push_byte(45)
        fmt.append_ptr_uint(ref_of(id_text), index)
        let spawned = w.spawn_node(id_text.as_str(), "Stress") else as failure:
            failure.release()
            continue
        match w.add_component(spawned, "demo.label"):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
        if w.has_component(spawned, "demo.label"):
            var text_field = value_mod.field_text("stress-value")
            match w.set_field_value(spawned, "demo.label", "label.text", text_field):
                Result.success:
                    pass
                Result.failure as failure:
                    failure.error.release()
            text_field.release()
            match w.get_text_field(spawned, "demo.label", "label.text"):
                Option.some as read_payload:
                    var read_value = read_payload.value
                    checksum += long<-read_value.len()
                    read_value.release()
                Option.none:
                    pass
            let _ = w.remove_component(spawned, "demo.label")
        match w.destroy_node(spawned):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
        index += 1
    id_text.release()
    var snap = w.snapshot()
    var snap_json = world_mod.snapshot_to_json(snap)
    var rendered = json.render_json(snap_json)
    var parsed = json.parse_json(rendered.as_str()) else as error:
        fatal(c"stress snapshot parse failed")
    var decoded = world_mod.snapshot_from_json(ptr_of(parsed), registry) else as failure:
        fatal(c"stress snapshot decode failed")
    var restored = world_mod.restore_world_from_snapshot(decoded, registry) else as failure:
        fatal(c"stress restore failed")
    checksum += restored.node_count()
    checksum += composition_cycle(registry, cycle)
    checksum += resource_cycle(registry, cycle)
    restored.release()
    decoded.release()
    parsed.release()
    rendered.release()
    snap_json.release()
    snap.release()
    w.release()
    return checksum


function run_stress() -> void:
    let total_iters = env_uint("BOBA_STRESS_ITERS", 40z)
    let warmup = if total_iters > 10z: total_iters / 4z else: 1z
    var registry = load_registry()
    defer: registry.release()
    var doc = load_scene(PROBE_SCENE, ptr_of(registry))
    defer: doc.release()
    var checksum: long = 0
    var index: ptr_uint = 0
    while index < warmup:
        checksum += stress_cycle(ptr_of(registry), ptr_of(doc), index)
        index += 1
    let warm_rss = read_rss_kb()
    while index < total_iters:
        checksum += stress_cycle(ptr_of(registry), ptr_of(doc), index)
        index += 1
    let final_rss = read_rss_kb()
    var output = string.String.create()
    defer: output.release()
    output.append("stress iters=")
    fmt.append_ptr_uint(ref_of(output), total_iters)
    output.append(" warmup=")
    fmt.append_ptr_uint(ref_of(output), warmup)
    output.append(" rss_warmup_kb=")
    fmt.append_long(ref_of(output), warm_rss)
    output.append(" rss_final_kb=")
    fmt.append_long(ref_of(output), final_rss)
    output.append(" checksum=")
    fmt.append_long(ref_of(output), checksum)
    io.print_line(output.as_str())


function run_resource_bench() -> void:
    var registry = load_registry()
    defer: registry.release()
    var catalog = resource_mod.ResourceCatalog.create()
    defer: catalog.release()
    let _ = resource_add(ref_of(catalog), PROBE_RESOURCE_PLANK, ptr_of(registry), "plank.json")
    let _ = resource_add(ref_of(catalog), PROBE_RESOURCE_VARIANT, ptr_of(registry), "variant.json")
    var snapshot = resource_mod.resource_snapshot_to_json(ptr_of(catalog), ptr_of(registry)) else as failure:
        fatal(c"resource bench snapshot failed")
        failure.release()
        return
    defer: snapshot.release()
    var snapshot_text = json.render_json(snapshot)
    defer: snapshot_text.release()
    let consumer_count: ptr_uint = 64z
    var attach_start = monotonic_ns()
    var worlds = vec.Vec[world_mod.World].with_capacity(consumer_count)
    defer:
        var ri: ptr_uint = 0
        while ri < worlds.len():
            let wp = worlds.get(ri) else:
                break
            unsafe: read(wp).release()
            ri += 1
        worlds.release()
    var index: ptr_uint = 0
    while index < consumer_count:
        var parsed = json.parse_json(snapshot_text.as_str()) else as error:
            fatal(c"resource bench parse failed")
            break
        defer: parsed.release()
        var replacement = resource_mod.resource_catalog_from_snapshot(ptr_of(parsed), ptr_of(registry)) else as failure:
            fatal(c"resource bench snapshot invalid")
            failure.release()
            break
        defer: replacement.release()
        var w = world_mod.World.create(ptr_of(registry))
        match w.attach_resource_catalog(ptr_of(replacement)):
            Result.success:
                pass
            Result.failure as failure:
                failure.error.release()
        worlds.push(w)
        index += 1
    let attach_ns = monotonic_ns() - attach_start
    var read_start = monotonic_ns()
    var checksum: long = 0
    var wi: ptr_uint = 0
    while wi < worlds.len():
        let wp = worlds.get(wi) else:
            break
        let wref = unsafe: read(wp)
        match wref.get_resource_field_value("probe.premium", "probe.recipe", "recipe.cost"):
            Result.success as payload:
                checksum += payload.value.int_value
                payload.value.release()
            Result.failure as failure:
                failure.error.release()
        wi += 1
    let read_ns = monotonic_ns() - read_start
    var output = string.String.create()
    defer: output.release()
    output.append("resource_bench consumers=")
    fmt.append_ptr_uint(ref_of(output), consumer_count)
    output.append(" resources=2 attach_ms=")
    format_ms(ref_of(output), attach_ns)
    output.append(" read_ms=")
    format_ms(ref_of(output), read_ns)
    output.append(" checksum=")
    fmt.append_long(ref_of(output), checksum)
    output.append(" rss_kb=")
    fmt.append_long(ref_of(output), read_rss_kb())
    io.print_line(output.as_str())


function main(args: span[str]) -> int:
    let _ = args
    match env_mod.get("BOBA_PROBE_MODE"):
        Option.some as mode:
            if mode.value.equal("bench"):
                run_bench()
                return 0
            if mode.value.equal("composition-bench"):
                run_composition_bench()
                return 0
            if mode.value.equal("resource-bench"):
                run_resource_bench()
                return 0
        Option.none:
            pass
    run_stress()
    return 0
