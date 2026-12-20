import std.fmt as fmt
import std.string as string

import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema
import boba.runtime.world as world

const DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"components\":[{\"id\":\"demo.health\",\"name\":\"Health\","
    "\"fields\":["
    "{\"id\":\"hp.current\",\"name\":\"current\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50},"
    "{\"id\":\"hp.maximum\",\"name\":\"maximum\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":100}"
    "]}]}"
)

const TARGET: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.target\",\"nodes\":["
    "{\"id\":\"body\",\"parent\":null,\"name\":\"Target\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":20,\"hp.maximum\":100}}]}]}"
)

const VETERAN: str = (
    "{\"format\":\"boba.scene.v2\",\"id\":\"scene.veteran\",\"base\":\"scene.target\","
    "\"nodes\":[],\"instances\":[],\"overrides\":["
    "{\"path\":[],\"node\":\"body\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":35}]}"
)

const GROUP: str = (
    "{\"format\":\"boba.scene.v2\",\"id\":\"scene.group\",\"nodes\":["
    "{\"id\":\"anchor\",\"parent\":null,\"name\":\"Group\",\"enabled\":true,\"components\":[]}],"
    "\"instances\":[{\"id\":\"guard\",\"scene\":\"scene.veteran\",\"parent\":\"anchor\"}],"
    "\"overrides\":[]}"
)

const ARENA: str = (
    "{\"format\":\"boba.scene.v2\",\"id\":\"scene.arena\",\"nodes\":["
    "{\"id\":\"hero\",\"parent\":null,\"name\":\"Hero\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}]},"
    "{\"id\":\"beetle\",\"parent\":null,\"name\":\"Cave Beetle\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":30,\"hp.maximum\":30}}]}],"
    "\"instances\":[{\"id\":\"west\",\"scene\":\"scene.group\",\"parent\":null},"
    "{\"id\":\"east\",\"scene\":\"scene.group\",\"parent\":null}],"
    "\"overrides\":[{\"path\":[\"east\",\"guard\"],\"node\":\"body\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":45}]}"
)


function load_registry() -> schema.SchemaRegistry:
    var root = json.parse_json(DESC) else as error:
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


function add_doc(catalog: ref[composition.SceneCatalog], text_value: str, registry: ptr[schema.SchemaRegistry]) -> bool:
    var root = json.parse_json(text_value) else as error:
        expect(false, "scene parse failed")
        return false
    defer: root.release()
    let parsed = composition.parse_scene_document_authored(ptr_of(root), registry)
    var doc: composition.AuthoredScene
    match parsed:
        Result.success as payload:
            doc = payload.value
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return false
    let added = composition.scene_catalog_add(catalog, doc, registry)
    doc.release()
    match added:
        Result.success:
            return true
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return false


function add_fixture(catalog: ref[composition.SceneCatalog], registry: ptr[schema.SchemaRegistry]) -> void:
    expect(add_doc(catalog, TARGET, registry), "target add failed")
    expect(add_doc(catalog, VETERAN, registry), "veteran add failed")
    expect(add_doc(catalog, GROUP, registry), "group add failed")
    expect(add_doc(catalog, ARENA, registry), "arena add failed")


function node_field_int(scene_doc: scene_mod.SceneSpec, flat_id: str, component_id: str, field_id: str) -> long:
    let node_index = scene_doc.find_node_index(flat_id) else:
        return -1
    let node_ptr = scene_doc.nodes.get(node_index) else:
        return -1
    let node = unsafe: read(node_ptr)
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
                    return fld.value.int_value
                findex += 1
        cindex += 1
    return -1


function node_parent_of(scene_doc: scene_mod.SceneSpec, flat_id: str) -> string.String:
    let node_index = scene_doc.find_node_index(flat_id) else:
        return string.String.create()
    let node_ptr = scene_doc.nodes.get(node_index) else:
        return string.String.create()
    return string.String.from_str(unsafe: read(node_ptr).parent_id.as_str())


function node_has_parent(scene_doc: scene_mod.SceneSpec, flat_id: str) -> bool:
    let node_index = scene_doc.find_node_index(flat_id) else:
        return false
    let node_ptr = scene_doc.nodes.get(node_index) else:
        return false
    return unsafe: read(node_ptr).has_parent


@[test]
function test_resolve_arena_fixture_provenance_and_aliasing() -> void:
    var registry = load_registry()
    defer: registry.release()
    var catalog = composition.SceneCatalog.create()
    defer: catalog.release()
    add_fixture(ref_of(catalog), ptr_of(registry))
    var resolved = composition.resolve_scene_catalog(ptr_of(catalog), "scene.arena", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: resolved.release()
    expect_eq(resolved.scene.nodes.len(), 6)
    let west_path = array[str, 2]("west", "guard")
    let east_path = array[str, 2]("east", "guard")
    var west_flat = resolved.find_flat_node_id(west_path.as_span(), "body") else:
        expect(false, "west body flat id missing")
        return
    defer: west_flat.release()
    var east_flat = resolved.find_flat_node_id(east_path.as_span(), "body") else:
        expect(false, "east body flat id missing")
        return
    defer: east_flat.release()
    expect(not west_flat.as_str().equal(east_flat.as_str()), "flat ids must be injective")
    expect_eq(node_field_int(resolved.scene, west_flat.as_str(), "vitals", "hp.current"), 35)
    expect_eq(node_field_int(resolved.scene, west_flat.as_str(), "vitals", "hp.maximum"), 100)
    expect_eq(node_field_int(resolved.scene, east_flat.as_str(), "vitals", "hp.current"), 45)
    # East provenance shows 20 -> 35 -> 45 with correct owners.
    let prov_opt = resolved.find_provenance(east_path.as_span(), "body", "vitals", "hp.current")
    let prov_ptr = prov_opt else:
        expect(false, "east provenance missing")
        return
    let prov = unsafe: read(prov_ptr)
    expect_eq(prov.layers.len(), 3)
    let l0p = prov.layers.get(0) else:
        expect(false, "layer 0 missing")
        return
    let l0 = unsafe: read(l0p)
    expect_eq(l0.value.int_value, 20)
    expect_eq(l0.owner_document.as_str(), "scene.target")
    expect(l0.masked)
    let l1p = prov.layers.get(1) else:
        expect(false, "layer 1 missing")
        return
    let l1 = unsafe: read(l1p)
    expect_eq(l1.value.int_value, 35)
    expect_eq(l1.owner_document.as_str(), "scene.veteran")
    expect(l1.masked)
    let l2p = prov.layers.get(2) else:
        expect(false, "layer 2 missing")
        return
    let l2 = unsafe: read(l2p)
    expect_eq(l2.value.int_value, 45)
    expect_eq(l2.owner_document.as_str(), "scene.arena")
    expect(not l2.masked)
    # Parent links: body under its own anchor, anchors are roots.
    var west_anchor_id = resolved.find_flat_node_id(array[str, 1]("west").as_span(), "anchor") else:
        expect(false, "west anchor missing")
        return
    defer: west_anchor_id.release()
    expect(node_has_parent(resolved.scene, west_flat.as_str()), "body should have parent")
    var west_parent = node_parent_of(resolved.scene, west_flat.as_str())
    defer: west_parent.release()
    expect_eq(west_parent.as_str(), west_anchor_id.as_str())
    expect(not node_has_parent(resolved.scene, west_anchor_id.as_str()), "anchor should be root")
    # Instantiate and check in-memory mutation isolation.
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    let instantiated = resolved.instantiate_into(ref_of(w)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    expect(instantiated)
    let west_handle = resolved.find_world_node(ref_of(w), west_path.as_span(), "body") else:
        expect(false, "west world handle missing")
        return
    let east_handle = resolved.find_world_node(ref_of(w), east_path.as_span(), "body") else:
        expect(false, "east world handle missing")
        return
    let cause = world.MutationCause(actor = "test", source_action = "", system = "test", parent_sequence = -1)
    match w.mutate_int_field(west_handle, "demo.health", "hp.current", 60, cause):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
    match w.get_int_field(west_handle, "demo.health", "hp.current"):
        Option.some as value:
            expect_eq(value.value, 60)
        Option.none:
            expect(false, "west world value missing")
    match w.get_int_field(east_handle, "demo.health", "hp.current"):
        Option.some as value:
            expect_eq(value.value, 45)
        Option.none:
            expect(false, "east world value missing")
    # Reusable catalog and templates remain unchanged.
    var target_resolved = composition.resolve_scene_catalog(ptr_of(catalog), "scene.target", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: target_resolved.release()
    let target_prov_ptr = target_resolved.find_provenance(span[str](data = zero[ptr[str]], len = 0), "body", "vitals", "hp.current") else:
        expect(false, "target provenance missing")
        return
    expect_eq(unsafe: read(target_prov_ptr).effective_value.int_value, 20)
    var arena_again = composition.resolve_scene_catalog(ptr_of(catalog), "scene.arena", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: arena_again.release()
    let west_prov = arena_again.find_provenance(west_path.as_span(), "body", "vitals", "hp.current") else:
        expect(false, "west provenance missing")
        return
    expect_eq(unsafe: read(west_prov).effective_value.int_value, 35)


function expect_resolve_code(
    catalog: ref[composition.SceneCatalog],
    scene_id: str,
    registry: ptr[schema.SchemaRegistry],
    code: str,
    message_contains: str,
) -> void:
    let res = composition.resolve_scene_catalog(ptr_of(catalog), scene_id, registry)
    match res:
        Result.success as payload:
            payload.value.release()
            expect(false, "resolution unexpectedly succeeded")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), code)
            if message_contains.len > 0:
                expect(failure.error.message.as_str().contains_substring(message_contains))
            failure.error.release()


@[test]
function test_v2_validation_cycles_and_budget() -> void:
    var registry = load_registry()
    defer: registry.release()
    # Direct base cycle.
    var cat = composition.SceneCatalog.create()
    expect(add_doc(ref_of(cat), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.a\",\"base\":\"scene.a\",\"nodes\":[],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "cycle a add")
    expect_resolve_code(ref_of(cat), "scene.a", ptr_of(registry), "BOBA_INHERITANCE_CYCLE", "scene.a --base--> scene.a")
    cat.release()
    # Mixed base/instance cycle.
    var cat2 = composition.SceneCatalog.create()
    expect(add_doc(ref_of(cat2), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.a\",\"base\":\"scene.b\",\"nodes\":[],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "mixed a add")
    expect(add_doc(ref_of(cat2), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.b\",\"nodes\":[],\"instances\":[{\"id\":\"back\",\"scene\":\"scene.a\",\"parent\":null}],\"overrides\":[]}", ptr_of(registry)), "mixed b add")
    expect_resolve_code(ref_of(cat2), "scene.a", ptr_of(registry), "BOBA_INSTANCE_CYCLE", "scene.a --base--> scene.b --instance--> scene.a")
    cat2.release()
    # Missing reference, duplicate shadowing, invalid parent, multiple roots/diamond.
    var cat3 = composition.SceneCatalog.create()
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.missing\",\"nodes\":[],\"instances\":[{\"id\":\"x\",\"scene\":\"scene.nope\",\"parent\":null}],\"overrides\":[]}", ptr_of(registry)), "missing add")
    expect_resolve_code(ref_of(cat3), "scene.missing", ptr_of(registry), "BOBA_MISSING_REFERENCE", "scene.nope")
    expect(add_doc(ref_of(cat3), TARGET, ptr_of(registry)), "target add")
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.shadow\",\"base\":\"scene.target\",\"nodes\":[{\"id\":\"body\",\"parent\":null,\"name\":\"Dup\",\"enabled\":true,\"components\":[]}],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "shadow add")
    expect_resolve_code(ref_of(cat3), "scene.shadow", ptr_of(registry), "BOBA_DUPLICATE_ID", "body")
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.badparent\",\"nodes\":[{\"id\":\"child\",\"parent\":\"nope\",\"name\":\"Child\",\"enabled\":true,\"components\":[]}],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "badparent add")
    expect_resolve_code(ref_of(cat3), "scene.badparent", ptr_of(registry), "BOBA_INVALID_PARENT", "nope")
    # Cross-instance parenting is rejected explicitly.
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.crossparent\",\"nodes\":[],\"instances\":[{\"id\":\"i1\",\"scene\":\"scene.leaf\",\"parent\":null},{\"id\":\"i2\",\"scene\":\"scene.leaf\",\"parent\":\"i1\"}],\"overrides\":[]}", ptr_of(registry)), "crossparent add")
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.leaf\",\"nodes\":[{\"id\":\"leafnode\",\"parent\":null,\"name\":\"Leaf\",\"enabled\":true,\"components\":[]}],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "leaf add")
    expect_resolve_code(ref_of(cat3), "scene.crossparent", ptr_of(registry), "BOBA_INVALID_PARENT", "cross-instance")
    # Diamond references are allowed and roots attach to the instance parent.
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.left\",\"base\":\"scene.leaf\",\"nodes\":[],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "left add")
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.right\",\"base\":\"scene.leaf\",\"nodes\":[],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "right add")
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.diamond\",\"nodes\":[{\"id\":\"p\",\"parent\":null,\"name\":\"P\",\"enabled\":true,\"components\":[]}],\"instances\":[{\"id\":\"l\",\"scene\":\"scene.left\",\"parent\":\"p\"},{\"id\":\"r\",\"scene\":\"scene.right\",\"parent\":\"p\"}],\"overrides\":[]}", ptr_of(registry)), "diamond add")
    var diamond = composition.resolve_scene_catalog(ptr_of(cat3), "scene.diamond", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: diamond.release()
    expect_eq(diamond.scene.nodes.len(), 3)
    var lnode = diamond.find_flat_node_id(array[str, 1]("l").as_span(), "leafnode") else:
        expect(false, "left leaf missing")
        return
    defer: lnode.release()
    var rnode = diamond.find_flat_node_id(array[str, 1]("r").as_span(), "leafnode") else:
        expect(false, "right leaf missing")
        return
    defer: rnode.release()
    var lpid = node_parent_of(diamond.scene, lnode.as_str())
    defer: lpid.release()
    var rpid = node_parent_of(diamond.scene, rnode.as_str())
    defer: rpid.release()
    expect_eq(lpid.as_str(), "p")
    expect_eq(rpid.as_str(), "p")
    # Multiple roots attached to a parent.
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.multi\",\"nodes\":[{\"id\":\"r1\",\"parent\":null,\"name\":\"R1\",\"enabled\":true,\"components\":[]},{\"id\":\"r2\",\"parent\":null,\"name\":\"R2\",\"enabled\":true,\"components\":[]}],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "multi add")
    expect(add_doc(ref_of(cat3), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.host\",\"nodes\":[{\"id\":\"p\",\"parent\":null,\"name\":\"P\",\"enabled\":true,\"components\":[]}],\"instances\":[{\"id\":\"m\",\"scene\":\"scene.multi\",\"parent\":\"p\"}],\"overrides\":[]}", ptr_of(registry)), "host add")
    var host = composition.resolve_scene_catalog(ptr_of(cat3), "scene.host", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: host.release()
    expect_eq(host.scene.nodes.len(), 3)
    var h1 = host.find_flat_node_id(array[str, 1]("m").as_span(), "r1") else:
        expect(false, "multi r1 missing")
        return
    defer: h1.release()
    var h2 = host.find_flat_node_id(array[str, 1]("m").as_span(), "r2") else:
        expect(false, "multi r2 missing")
        return
    defer: h2.release()
    var h1p = node_parent_of(host.scene, h1.as_str())
    defer: h1p.release()
    var h2p = node_parent_of(host.scene, h2.as_str())
    defer: h2p.release()
    expect_eq(h1p.as_str(), "p")
    expect_eq(h2p.as_str(), "p")
    cat3.release()
    # Exponential expansion is bounded before unbounded cloning.
    var cat4 = composition.SceneCatalog.create()
    var prev_id = string.String.from_str("scene.g0")
    defer: prev_id.release()
    expect(add_doc(ref_of(cat4), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.g0\",\"nodes\":[{\"id\":\"n0\",\"parent\":null,\"name\":\"N\",\"enabled\":true,\"components\":[]}],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "g0 add")
    var level: ptr_uint = 1
    while level <= 15:
        var text_value = string.String.create()
        defer: text_value.release()
        text_value.append("{\"format\":\"boba.scene.v2\",\"id\":\"scene.g")
        fmt.append_ptr_uint(ref_of(text_value), level)
        text_value.append("\",\"nodes\":[{\"id\":\"n\",\"parent\":null,\"name\":\"N\",\"enabled\":true,\"components\":[]}],\"instances\":[{\"id\":\"a\",\"scene\":\"")
        text_value.append(prev_id.as_str())
        text_value.append("\",\"parent\":null},{\"id\":\"b\",\"scene\":\"")
        text_value.append(prev_id.as_str())
        text_value.append("\",\"parent\":null}],\"overrides\":[]}")
        expect(add_doc(ref_of(cat4), text_value.as_str(), ptr_of(registry)), "exponential doc add")
        prev_id.release()
        prev_id = string.String.from_str("scene.g")
        fmt.append_ptr_uint(ref_of(prev_id), level)
        level += 1
    expect_resolve_code(ref_of(cat4), "scene.g15", ptr_of(registry), "BOBA_EXPANSION_LIMIT", "")
    cat4.release()


@[test]
function test_address_encoding_injective_and_defaults() -> void:
    let p1 = array[str, 2]("a", "b")
    let p2 = array[str, 2]("a:b", "b")
    let p3 = array[str, 1]("a")
    let p4 = array[str, 2]("café", "a|#;:2")
    let p5 = array[str, 2]("café", "a|#;:2")
    var e1 = composition.encode_node_address(p1.as_span(), "c")
    defer: e1.release()
    var e2 = composition.encode_node_address(p2.as_span(), "c")
    defer: e2.release()
    var e3 = composition.encode_node_address(p3.as_span(), "b:c")
    defer: e3.release()
    var e4 = composition.encode_node_address(p4.as_span(), "c")
    defer: e4.release()
    var e5 = composition.encode_node_address(p5.as_span(), "c")
    defer: e5.release()
    var root = composition.encode_node_address(span[str](data = zero[ptr[str]], len = 0), "hero")
    defer: root.release()
    expect_eq(root.as_str(), "hero")
    expect(not e1.as_str().equal(e2.as_str()), "delimiter content collided")
    expect(not e1.as_str().equal(e3.as_str()), "similar prefixes collided")
    expect(e4.as_str().equal(e5.as_str()), "encoding not deterministic")
    expect(not e2.as_str().equal(e4.as_str()), "unicode/prefix collision")
    # Omitted field default produces declaration/default provenance.
    var registry = load_registry()
    defer: registry.release()
    var cat = composition.SceneCatalog.create()
    defer: cat.release()
    expect(add_doc(ref_of(cat), "{\"format\":\"boba.scene.v1\",\"id\":\"scene.default\",\"nodes\":[{\"id\":\"n\",\"parent\":null,\"name\":\"N\",\"enabled\":true,\"components\":[{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":20}}]}]}", ptr_of(registry)), "default doc add")
    var resolved = composition.resolve_scene_catalog(ptr_of(cat), "scene.default", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: resolved.release()
    let prov = resolved.find_provenance(span[str](data = zero[ptr[str]], len = 0), "n", "vitals", "hp.maximum") else:
        expect(false, "default provenance missing")
        return
    let record = unsafe: read(prov)
    expect_eq(record.effective_value.int_value, 100)
    expect_eq(record.layers.len(), 1)
    let l0p = record.layers.get(0) else:
        expect(false, "default layer missing")
        return
    let layer = unsafe: read(l0p)
    expect_eq(layer.kind.as_str(), "default")
    expect(not layer.explicit)


@[test]
function test_base_inherited_parents_and_inline_scene_mutual_exclusion() -> void:
    var registry = load_registry()
    defer: registry.release()
    var cat = composition.SceneCatalog.create()
    defer: cat.release()
    expect(add_doc(ref_of(cat), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.leaf\",\"nodes\":[{\"id\":\"leafroot\",\"parent\":null,\"name\":\"L\",\"enabled\":true,\"components\":[]}],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "leaf add")
    expect(add_doc(ref_of(cat), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.base\",\"nodes\":[{\"id\":\"root\",\"parent\":null,\"name\":\"Root\",\"enabled\":true,\"components\":[]}],\"instances\":[],\"overrides\":[]}", ptr_of(registry)), "base add")
    expect(add_doc(ref_of(cat), "{\"format\":\"boba.scene.v2\",\"id\":\"scene.derived\",\"base\":\"scene.base\",\"nodes\":[{\"id\":\"child\",\"parent\":\"root\",\"name\":\"Child\",\"enabled\":true,\"components\":[]}],\"instances\":[{\"id\":\"inst\",\"scene\":\"scene.leaf\",\"parent\":\"root\"}],\"overrides\":[]}", ptr_of(registry)), "derived add")
    var resolved = composition.resolve_scene_catalog(ptr_of(cat), "scene.derived", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: resolved.release()
    expect_eq(resolved.scene.nodes.len(), 3)
    var child_parent = node_parent_of(resolved.scene, "child")
    defer: child_parent.release()
    expect_eq(child_parent.as_str(), "root")
    var leaf_flat = resolved.find_flat_node_id(array[str, 1]("inst").as_span(), "leafroot") else:
        expect(false, "leaf instance node missing")
        return
    defer: leaf_flat.release()
    var leaf_parent = node_parent_of(resolved.scene, leaf_flat.as_str())
    defer: leaf_parent.release()
    expect_eq(leaf_parent.as_str(), "root")
    # Instance with both scene and inline is rejected.
    var bad_text = "{\"format\":\"boba.scene.v2\",\"id\":\"scene.bad\",\"nodes\":[],\"instances\":[{\"id\":\"x\",\"scene\":\"scene.leaf\",\"inline\":{\"nodes\":[],\"instances\":[],\"overrides\":[]}}],\"overrides\":[]}"
    var bad_root = json.parse_json(bad_text) else as error:
        expect(false, "bad inline json parse failed")
        return
    defer: bad_root.release()
    match composition.parse_scene_document_authored(ptr_of(bad_root), ptr_of(registry)):
        Result.success as payload:
            payload.value.release()
            expect(false, "scene-plus-inline instance accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DOCUMENT_FIELD")
            failure.error.release()
