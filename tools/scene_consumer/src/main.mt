## Compiled Milk Tea consumer example for the M4.1 scene composition API.
## Resolves the reusable arena fixture, mutates west in memory through the
## normal World path, and proves east and the reusable templates do not alias.

import std.fs as fs
import std.stdio as io
import std.string as string
import std.vec as vec

import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.schema as schema
import boba.runtime.world as world


function join_path(root: str, relative: str) -> string.String:
    var result = string.String.create()
    result.append(root)
    if result.len() > 0 and result.as_str().byte_at(result.len() - 1) != 47:
        result.push_byte(47)
    result.append(relative)
    return result


function read_required(path: str) -> string.String:
    match fs.read_text(path):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            failure.error.release()
            fatal(c"scene_consumer: cannot read required input file")
            return string.String.create()


function add_fixture(
    catalog: ref[composition.SceneCatalog],
    registry: ptr[schema.SchemaRegistry],
    base_dir: str,
    file_name: str,
) -> bool:
    var path = join_path(base_dir, file_name)
    defer: path.release()
    var content = read_required(path.as_str())
    defer: content.release()
    var root = json.parse_json(content.as_str()) else as failure:
        failure.release()
        io.print_err_line("scene_consumer: fixture JSON parse failed")
        return false
    defer: root.release()
    var doc = composition.parse_scene_document_authored(ptr_of(root), registry) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return false
    let added = composition.scene_catalog_add(catalog, doc, registry)
    doc.release()
    match added:
        Result.success:
            return true
        Result.failure as failure:
            io.print_err_line(failure.error.message.as_str())
            failure.error.release()
            return false


function field_int_for_address(
    resolved: composition.ResolvedScene,
    path: vec.Vec[string.String],
    local_id: str,
    component_id: str,
    field_id: str,
) -> long:
    let flat_opt = resolved.find_flat_node_id_vec(path, local_id)
    var flat_value = flat_opt else:
        return -1
    let node_index_opt = resolved.scene.find_node_index(flat_value.as_str())
    let node_index = node_index_opt else:
        flat_value.release()
        return -1
    let np = resolved.scene.nodes.get(node_index) else:
        flat_value.release()
        return -1
    let node = unsafe: read(np)
    var cindex: ptr_uint = 0
    while cindex < node.components.len():
        let cp = node.components.get(cindex) else:
            break
        let comp = unsafe: read(cp)
        if comp.id.as_str().equal(component_id):
            var findex: ptr_uint = 0
            while findex < comp.fields.len():
                let fp = comp.fields.get(findex) else:
                    break
                let fld = unsafe: read(fp)
                if fld.id.as_str().equal(field_id):
                    let value = fld.value.int_value
                    flat_value.release()
                    return value
                findex += 1
        cindex += 1
    flat_value.release()
    return -1


function path_pair(first: str, second: str) -> vec.Vec[string.String]:
    var result = vec_create()
    result.push(string.String.from_str(first))
    result.push(string.String.from_str(second))
    return result


function vec_create() -> vec.Vec[string.String]:
    return vec.Vec[string.String].create()


function release_path(value: ref[vec.Vec[string.String]]) -> void:
    composition.release_path_vec(ref_of(value))


function main(args: span[str]) -> int:
    var root_dir = string.String.from_str(".")
    defer: root_dir.release()
    if args.len >= 2:
        root_dir.clear()
        root_dir.append(unsafe: read(args.data + 1))
    var example_dir = join_path(root_dir.as_str(), "examples/lantern")
    defer: example_dir.release()
    var descriptor_path = join_path(example_dir.as_str(), "schemas/lantern.descriptor.json")
    defer: descriptor_path.release()
    var descriptor_content = read_required(descriptor_path.as_str())
    defer: descriptor_content.release()
    var descriptor_root = json.parse_json(descriptor_content.as_str()) else as failure:
        failure.release()
        io.print_err_line("scene_consumer: descriptor parse failed")
        return 1
    defer: descriptor_root.release()
    var registry = schema.parse_descriptor(ptr_of(descriptor_root)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: registry.release()
    var catalog = composition.SceneCatalog.create()
    defer: catalog.release()
    var composition_dir = join_path(example_dir.as_str(), "composition")
    defer: composition_dir.release()
    let files = array[str, 4](
        "target.scene.json", "veteran.scene.json", "group.scene.json", "arena.scene.json",
    )
    var index: ptr_uint = 0
    while index < 4:
        if not add_fixture(ref_of(catalog), ptr_of(registry), composition_dir.as_str(), files[index]):
            return 1
        index += 1

    var arena = composition.resolve_scene_catalog(ptr_of(catalog), "scene.arena", ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: arena.release()
    var west_path = path_pair("west", "guard")
    defer: release_path(ref_of(west_path))
    var east_path = path_pair("east", "guard")
    defer: release_path(ref_of(east_path))
    if field_int_for_address(arena, west_path, "body", "vitals", "hp.current") != 35:
        io.print_err_line("scene_consumer: initial west HP mismatch")
        return 1
    if field_int_for_address(arena, east_path, "body", "vitals", "hp.current") != 45:
        io.print_err_line("scene_consumer: initial east HP mismatch")
        return 1
    var world_ref = world.World.create(ptr_of(registry))
    defer: world_ref.release()
    let instantiated = arena.instantiate_into(ref_of(world_ref)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    if not instantiated:
        io.print_err_line("scene_consumer: instantiate failed")
        return 1
    let west_handle = arena.find_world_node_vec(ref_of(world_ref), west_path, "body") else:
        io.print_err_line("scene_consumer: west node handle missing")
        return 1
    let east_handle = arena.find_world_node_vec(ref_of(world_ref), east_path, "body") else:
        io.print_err_line("scene_consumer: east node handle missing")
        return 1
    let cause = world.MutationCause(actor = "consumer", source_action = "", system = "test", parent_sequence = -1)
    match world_ref.mutate_int_field(west_handle, "demo.health", "hp.current", 60, cause):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            io.print_err_line("scene_consumer: west mutation failed")
            return 1
    match world_ref.get_int_field(west_handle, "demo.health", "hp.current"):
        Option.some as value:
            if value.value != 60:
                io.print_err_line("scene_consumer: west mutation value mismatch")
                return 1
        Option.none:
            io.print_err_line("scene_consumer: west mutation value missing")
            return 1
    match world_ref.get_int_field(east_handle, "demo.health", "hp.current"):
        Option.some as value:
            if value.value != 45:
                io.print_err_line("scene_consumer: east aliased west mutation")
                return 1
        Option.none:
            io.print_err_line("scene_consumer: east value missing")
            return 1
    # Re-resolve the reusable definitions after the in-memory mutation.
    var target = composition.resolve_scene_catalog(ptr_of(catalog), "scene.target", ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: target.release()
    var empty_path = vec_create()
    defer: release_path(ref_of(empty_path))
    if field_int_for_address(target, empty_path, "body", "vitals", "hp.current") != 20:
        io.print_err_line("scene_consumer: reusable target changed")
        return 1
    var veteran = composition.resolve_scene_catalog(ptr_of(catalog), "scene.veteran", ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: veteran.release()
    if field_int_for_address(veteran, empty_path, "body", "vitals", "hp.current") != 35:
        io.print_err_line("scene_consumer: reusable veteran changed")
        return 1
    var fresh_arena = composition.resolve_scene_catalog(ptr_of(catalog), "scene.arena", ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: fresh_arena.release()
    if field_int_for_address(fresh_arena, west_path, "body", "vitals", "hp.current") != 35:
        io.print_err_line("scene_consumer: fresh arena template changed")
        return 1
    io.print_line("scene_consumer OK west=60 east=45 target_template=20 veteran_template=35 fresh_west=35")
    return 0
