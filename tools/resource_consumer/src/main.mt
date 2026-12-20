## Compiled Milk Tea consumer for M4.2 typed resources and Workshop crafting.
## Resolves a typed recipe resource, starts real Workshop crafts in two
## independent Worlds, and verifies actionable failures leave a World intact.

import std.fs as fs
import std.stdio as io
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource
import boba.runtime.scene as scene
import boba.runtime.schema as schema
import boba.runtime.value as value
import boba.runtime.world as world
import workshop.rules as rules

const MISSING_BINDING_SCENE: str = "{\"format\":\"boba.scene.v1\",\"id\":\"scene.no_binding\",\"nodes\":[{\"id\":\"station\",\"name\":\"Station\",\"enabled\":true,\"parent\":null,\"components\":[{\"id\":\"station\",\"type\":\"workshop.station\",\"fields\":{\"station.enabled\":true}},{\"id\":\"inventory\",\"type\":\"workshop.inventory\",\"fields\":{\"inventory.wood\":3,\"inventory.planks\":0}},{\"id\":\"queue\",\"type\":\"workshop.production_queue\",\"fields\":{\"queue.active\":false,\"queue.pending\":0,\"queue.remaining_ticks\":0}}]}]}"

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
            fatal(c"resource_consumer: cannot read required input file")
            return string.String.create()


function load_descriptor(path: str) -> schema.SchemaRegistry:
    var content = read_required(path)
    defer: content.release()
    var root = json.parse_json(content.as_str()) else as failure:
        failure.release()
        fatal(c"resource_consumer: descriptor parse failed")
        return schema.SchemaRegistry.create()
    defer: root.release()
    match schema.parse_descriptor(ptr_of(root)):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            io.print_err_line(failure.error.message.as_str())
            failure.error.release()
            fatal(c"resource_consumer: descriptor invalid")
            return schema.SchemaRegistry.create()


function add_resource_file(
    catalog: ref[resource.ResourceCatalog],
    registry: ptr[schema.SchemaRegistry],
    path: str,
) -> bool:
    var content = read_required(path)
    defer: content.release()
    var root = json.parse_json(content.as_str()) else as failure:
        failure.release()
        io.print_err_line("resource_consumer: resource JSON parse failed")
        return false
    defer: root.release()
    var doc = resource.parse_resource_document_authored(ptr_of(root), registry) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return false
    defer: doc.release()
    match resource.resource_catalog_add(ref_of(catalog), doc, registry, path):
        Result.success:
            return true
        Result.failure as failure:
            io.print_err_line(failure.error.message.as_str())
            failure.error.release()
            return false


function load_scene_file(
    path: str,
    registry: ptr[schema.SchemaRegistry],
) -> Result[scene.SceneSpec, string.String]:
    var content = read_required(path)
    defer: content.release()
    var root = json.parse_json(content.as_str()) else as failure:
        var msg = string.String.from_str(failure.message.as_str())
        failure.release()
        return Result[scene.SceneSpec, string.String].failure(error = msg)
    defer: root.release()
    match scene.parse_scene_document(ptr_of(root), registry):
        Result.success as payload:
            return Result[scene.SceneSpec, string.String].success(value = payload.value)
        Result.failure as failure:
            var msg = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            return Result[scene.SceneSpec, string.String].failure(error = msg)


function inventory_wood(world_ref: ref[world.World]) -> long:
    let node = world_ref.find_node("station") else:
        return -1
    match world_ref.get_int_field(node, "workshop.inventory", "inventory.wood"):
        Option.some as value_item:
            return value_item.value
        Option.none:
            return -1


function inventory_planks(world_ref: ref[world.World]) -> long:
    let node = world_ref.find_node("station") else:
        return -1
    match world_ref.get_int_field(node, "workshop.inventory", "inventory.planks"):
        Option.some as value_item:
            return value_item.value
        Option.none:
            return -1


function run_action(world_ref: ref[world.World], action: str) -> bool:
    var outcome = rules.apply_action(world_ref, action)
    let accepted = outcome.accepted
    outcome.release()
    return accepted


function check_action_code(world_ref: ref[world.World], action: str, expected_code: str) -> bool:
    var outcome = rules.apply_action(world_ref, action)
    let matched = not outcome.accepted and outcome.code.as_str().equal(expected_code)
    outcome.release()
    return matched


function main(args: span[str]) -> int:
    var root_dir = string.String.from_str(".")
    defer: root_dir.release()
    if args.len >= 2:
        root_dir.clear()
        root_dir.append(unsafe: read(args.data + 1))
    var workshop_dir = join_path(root_dir.as_str(), "examples/workshop")
    defer: workshop_dir.release()
    var descriptor_path = join_path(workshop_dir.as_str(), "schemas/workshop.descriptor.json")
    defer: descriptor_path.release()
    var registry = load_descriptor(descriptor_path.as_str())
    defer: registry.release()
    var catalog = resource.ResourceCatalog.create()
    defer: catalog.release()
    var resources_dir = join_path(workshop_dir.as_str(), "m42/resources")
    defer: resources_dir.release()
    let files = array[str, 4](
        "recipe_plank.resource.json", "recipe_premium.resource.json",
        "recipe_pinned.resource.json", "catalog_plank_entry.resource.json",
    )
    var fi: ptr_uint = 0
    while fi < 4:
        var rp = join_path(resources_dir.as_str(), files[fi])
        defer: rp.release()
        if not add_resource_file(ref_of(catalog), ptr_of(registry), rp.as_str()):
            return 1
        fi += 1
    let valid = resource.validate_resource_catalog(ptr_of(catalog), ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    if not valid:
        io.print_err_line("resource_consumer: catalog validation failed")
        return 1
    # Typed lookup and wrong-type / missing-asset failures.
    var recipe = resource.resolve_resource_catalog(ptr_of(catalog), "recipe.plank", ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: recipe.release()
    let cost_field = recipe.find_field("recipe.wood_cost") else:
        io.print_err_line("resource_consumer: recipe cost missing")
        return 1
    if unsafe: read(cost_field).value.int_value != 2:
        io.print_err_line("resource_consumer: recipe cost mismatch")
        return 1
    match resource.resolve_resource_catalog(ptr_of(catalog), "recipe.missing", ptr_of(registry)):
        Result.success as payload:
            payload.value.release()
            io.print_err_line("resource_consumer: missing asset resolved")
            return 1
        Result.failure as failure:
            if not failure.error.code.as_str().equal("BOBA_RESOURCE_MISSING_REFERENCE"):
                io.print_err_line("resource_consumer: missing asset code mismatch")
                failure.error.release()
                return 1
            failure.error.release()
    # Load scene A and start two independent Worlds sharing the same catalog.
    var scenes_dir = join_path(workshop_dir.as_str(), "m42/scenes")
    defer: scenes_dir.release()
    var scene_a_path = join_path(scenes_dir.as_str(), "workshop_a.scene.json")
    defer: scene_a_path.release()
    var scene_a = load_scene_file(scene_a_path.as_str(), ptr_of(registry)) else as failure:
        io.print_err_line(failure.as_str())
        return 1
    defer: scene_a.release()
    var w1 = world.World.create(ptr_of(registry))
    defer: w1.release()
    var w2 = world.World.create(ptr_of(registry))
    defer: w2.release()
    match w1.attach_resource_catalog(ptr_of(catalog)):
        Result.success:
            pass
        Result.failure as failure:
            io.print_err_line(failure.error.message.as_str())
            failure.error.release()
            return 1
    match w2.attach_resource_catalog(ptr_of(catalog)):
        Result.success:
            pass
        Result.failure as failure:
            io.print_err_line(failure.error.message.as_str())
            failure.error.release()
            return 1
    match w1.instantiate_scene(scene_a):
        Result.success:
            pass
        Result.failure as failure:
            io.print_err_line(failure.error.message.as_str())
            failure.error.release()
            return 1
    match w2.instantiate_scene(scene_a):
        Result.success:
            pass
        Result.failure as failure:
            io.print_err_line(failure.error.message.as_str())
            failure.error.release()
            return 1
    if not run_action(ref_of(w1), "StartCraft"):
        io.print_err_line("resource_consumer: station 1 StartCraft failed")
        return 1
    if inventory_wood(ref_of(w1)) != 1 or inventory_wood(ref_of(w2)) != 3:
        io.print_err_line("resource_consumer: stations did not advance independently")
        return 1
    if not run_action(ref_of(w2), "StartCraft"):
        io.print_err_line("resource_consumer: station 2 StartCraft failed")
        return 1
    if not run_action(ref_of(w1), "AdvanceTick") or not run_action(ref_of(w1), "AdvanceTick"):
        io.print_err_line("resource_consumer: station 1 ticks failed")
        return 1
    if not run_action(ref_of(w2), "AdvanceTick") or not run_action(ref_of(w2), "AdvanceTick"):
        io.print_err_line("resource_consumer: station 2 ticks failed")
        return 1
    if inventory_planks(ref_of(w1)) != 1 or inventory_planks(ref_of(w2)) != 1:
        io.print_err_line("resource_consumer: independent production outputs mismatch")
        return 1
    if inventory_wood(ref_of(w1)) != 1 or inventory_wood(ref_of(w2)) != 1:
        io.print_err_line("resource_consumer: independent material consumption mismatch")
        return 1
    # Wrong expected type is rejected by typed lookup.
    match w1.resolve_resource("recipe.plank", "workshop.catalog_entry"):
        Result.success as payload:
            payload.value.release()
            io.print_err_line("resource_consumer: wrong expected type accepted")
            return 1
        Result.failure as failure:
            if not failure.error.code.as_str().equal("BOBA_RESOURCE_WRONG_TYPE"):
                io.print_err_line("resource_consumer: wrong type code mismatch")
                failure.error.release()
                return 1
            failure.error.release()
    # Missing binding is actionable and distinct.
    var no_binding_text = json.parse_json(MISSING_BINDING_SCENE) else as error:
        io.print_err_line("resource_consumer: no-binding fixture parse failed")
        return 1
    defer: no_binding_text.release()
    var no_binding_scene = scene.parse_scene_document(ptr_of(no_binding_text), ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: no_binding_scene.release()
    var w3 = world.World.create(ptr_of(registry))
    defer: w3.release()
    match w3.attach_resource_catalog(ptr_of(catalog)):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            return 1
    match w3.instantiate_scene(no_binding_scene):
        Result.success:
            pass
        Result.failure as failure:
            failure.error.release()
            return 1
    if not check_action_code(ref_of(w3), "StartCraft", "BOBA_MISSING_RECIPE_BINDING"):
        io.print_err_line("resource_consumer: missing binding was not actionable")
        return 1
    # Wrong-type and missing-asset scene failures leave the valid World untouched.
    let wood_before = inventory_wood(ref_of(w1))
    let planks_before = inventory_planks(ref_of(w1))
    var bad_scene_text = json.parse_json("{\"format\":\"boba.scene.v1\",\"id\":\"scene.bad\",\"nodes\":[{\"id\":\"station\",\"name\":\"S\",\"enabled\":true,\"parent\":null,\"components\":[{\"id\":\"crafting\",\"type\":\"workshop.recipe_binding\",\"fields\":{\"binding.recipe\":{\"$asset\":\"recipe.missing\"}}}]}]}") else as error:
        io.print_err_line("resource_consumer: bad scene parse failed")
        return 1
    defer: bad_scene_text.release()
    var bad_scene = scene.parse_scene_document(ptr_of(bad_scene_text), ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: bad_scene.release()
    var missing_rejected = false
    match w1.instantiate_scene(bad_scene):
        Result.success:
            pass
        Result.failure as failure:
            missing_rejected = failure.error.code.as_str().equal("BOBA_RESOURCE_MISSING_REFERENCE")
            failure.error.release()
    if not missing_rejected:
        io.print_err_line("resource_consumer: missing asset instantiate not rejected")
        return 1
    var wrong_type_text = json.parse_json("{\"format\":\"boba.scene.v1\",\"id\":\"scene.bad_type\",\"nodes\":[{\"id\":\"station\",\"name\":\"S\",\"enabled\":true,\"parent\":null,\"components\":[{\"id\":\"crafting\",\"type\":\"workshop.recipe_binding\",\"fields\":{\"binding.recipe\":{\"$asset\":\"catalog.plank_entry\"}}}]}]}") else as error:
        io.print_err_line("resource_consumer: wrong-type scene parse failed")
        return 1
    defer: wrong_type_text.release()
    var wrong_type_scene = scene.parse_scene_document(ptr_of(wrong_type_text), ptr_of(registry)) else as failure:
        io.print_err_line(failure.message.as_str())
        failure.release()
        return 1
    defer: wrong_type_scene.release()
    var wrong_type_rejected = false
    match w1.instantiate_scene(wrong_type_scene):
        Result.success:
            pass
        Result.failure as failure:
            wrong_type_rejected = failure.error.code.as_str().equal("BOBA_RESOURCE_WRONG_TYPE")
            failure.error.release()
    if not wrong_type_rejected:
        io.print_err_line("resource_consumer: wrong asset type instantiate not rejected")
        return 1
    if inventory_wood(ref_of(w1)) != wood_before or inventory_planks(ref_of(w1)) != planks_before:
        io.print_err_line("resource_consumer: failed runtime load mutated valid World")
        return 1
    io.print_line("resource_consumer OK recipe_cost=2 station1_wood=1 station2_wood=1 planks=1 independent=true failures=missing_asset,wrong_type,missing_binding")
    return 0
