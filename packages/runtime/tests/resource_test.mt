import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource
import boba.runtime.scene as scene
import boba.runtime.schema as schema
import boba.runtime.value as value
import boba.runtime.world as world

const DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"components\":["
    "{\"id\":\"demo.binding\",\"name\":\"Binding\",\"fields\":["
    "{\"id\":\"binding.recipe\",\"name\":\"recipe\",\"kind\":\"reference\",\"reference_type\":\"demo.recipe\",\"editable\":true}"
    "]}],"
    "\"resources\":["
    "{\"id\":\"demo.recipe\",\"name\":\"Recipe\",\"fields\":["
    "{\"id\":\"recipe.cost\",\"name\":\"cost\",\"kind\":\"integer\",\"min\":1,\"max\":10,\"default\":2,\"editable\":true},"
    "{\"id\":\"recipe.duration\",\"name\":\"duration\",\"kind\":\"integer\",\"min\":1,\"max\":10,\"default\":2,\"editable\":true}"
    "]},"
    "{\"id\":\"demo.catalog\",\"name\":\"Catalog\",\"fields\":["
    "{\"id\":\"catalog.target\",\"name\":\"target\",\"kind\":\"reference\",\"reference_type\":\"demo.recipe\",\"editable\":true}"
    "]},"
    "{\"id\":\"demo.chain\",\"name\":\"Chain\",\"fields\":["
    "{\"id\":\"chain.next\",\"name\":\"next\",\"kind\":\"reference\",\"reference_type\":\"demo.chain\",\"editable\":true}"
    "]}],"
    "\"actions\":[]}"
)

const PLANK: str = (
    "{\"format\":\"boba.resource.v1\",\"id\":\"recipe.plank\",\"type\":\"demo.recipe\","
    "\"fields\":{\"recipe.cost\":2,\"recipe.duration\":2}}"
)

const PREMIUM: str = (
    "{\"format\":\"boba.resource.v1\",\"id\":\"recipe.premium\",\"type\":\"demo.recipe\","
    "\"base\":\"recipe.plank\",\"fields\":{\"recipe.cost\":3}}"
)

const PINNED: str = (
    "{\"format\":\"boba.resource.v1\",\"id\":\"recipe.pinned\",\"type\":\"demo.recipe\","
    "\"base\":\"recipe.plank\",\"fields\":{\"recipe.cost\":2}}"
)

const CATALOG_ENTRY: str = (
    "{\"format\":\"boba.resource.v1\",\"id\":\"catalog.entry\",\"type\":\"demo.catalog\","
    "\"fields\":{\"catalog.target\":{\"$asset\":\"recipe.plank\"}}}"
)

const SCENE_OK: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.ok\",\"nodes\":["
    "{\"id\":\"station\",\"name\":\"Station\",\"enabled\":true,\"parent\":null,\"components\":["
    "{\"id\":\"binding\",\"type\":\"demo.binding\",\"fields\":{\"binding.recipe\":{\"$asset\":\"recipe.plank\"}}}]}]}"
)

const SCENE_BAD: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.bad\",\"nodes\":["
    "{\"id\":\"station\",\"name\":\"Station\",\"enabled\":true,\"parent\":null,\"components\":["
    "{\"id\":\"binding\",\"type\":\"demo.binding\",\"fields\":{\"binding.recipe\":{\"$asset\":\"recipe.missing\"}}}]}]}"
)


function descriptor_with_catalog() -> schema.SchemaRegistry:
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


function add_resource(cat: ref[resource.ResourceCatalog], text_value: str, registry: ptr[schema.SchemaRegistry], source: str) -> bool:
    var root = json.parse_json(text_value) else as error:
        expect(false, "resource json parse failed")
        return false
    defer: root.release()
    var doc = resource.parse_resource_document_authored(ptr_of(root), registry) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return false
    defer: doc.release()
    match resource.resource_catalog_add(ref_of(cat), doc, registry, source):
        Result.success:
            return true
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return false


function field_int(resolved: resource.ResolvedResource, id: str) -> long:
    let field = resolved.find_field(id) else:
        return -1
    return unsafe: read(field).value.int_value


@[test]
function test_resource_reference_kind_and_schema() -> void:
    var registry = descriptor_with_catalog()
    defer: registry.release()
    var binding_field = registry.find_field("demo.binding", "binding.recipe")
    if binding_field == null:
        expect(false, "reference field missing")
        return
    expect_eq(unsafe: read(binding_field).kind, value.FieldKind.reference)
    expect_eq(unsafe: read(binding_field).reference_type_id.as_str(), "demo.recipe")
    var raw = json.parse_json("{\"binding.recipe\":{\"$asset\":\"recipe.plank\"}}") else as error:
        expect(false, "json parse")
        return
    defer: raw.release()
    let value_ptr = unsafe: read(ptr_of(raw)).get("binding.recipe") else:
        expect(false, "binding field missing")
        return
    var decoded = registry.decode_field_value("demo.binding", "binding.recipe", value_ptr, true) else as failure:
        expect(false, "reference decode failed")
        failure.release()
        return
    defer: decoded.release()
    expect_eq(decoded.kind, value.FieldKind.reference)
    expect_eq(decoded.text_value.as_str(), "recipe.plank")
    var plain = json.parse_json("\"recipe.plank\"") else as error:
        expect(false, "json parse")
        return
    defer: plain.release()
    match registry.decode_field_value("demo.binding", "binding.recipe", ptr_of(plain), true):
        Result.success as payload:
            payload.value.release()
            expect(false, "raw string accepted as asset reference")
        Result.failure as issue:
            expect_eq(issue.error.code.as_str(), "BOBA_TYPE")
            issue.error.release()


@[test]
function test_resource_variants_provenance_and_errors() -> void:
    var registry = descriptor_with_catalog()
    defer: registry.release()
    var cat = resource.ResourceCatalog.create()
    defer: cat.release()
    expect(add_resource(ref_of(cat), PLANK, ptr_of(registry), "plank.json"), "plank add")
    expect(add_resource(ref_of(cat), PREMIUM, ptr_of(registry), "premium.json"), "premium add")
    expect(add_resource(ref_of(cat), PINNED, ptr_of(registry), "pinned.json"), "pinned add")
    expect(add_resource(ref_of(cat), CATALOG_ENTRY, ptr_of(registry), "catalog.json"), "catalog add")
    let valid = resource.validate_resource_catalog(ptr_of(cat), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    expect(valid, "catalog should validate")
    var premium = resource.resolve_resource_catalog(ptr_of(cat), "recipe.premium", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: premium.release()
    expect_eq(field_int(premium, "recipe.cost"), 3)
    expect_eq(field_int(premium, "recipe.duration"), 2)
    let cost_field = premium.find_field("recipe.cost") else:
        expect(false, "cost field missing")
        return
    expect_eq(unsafe: read(cost_field).layers.len(), 3)
    let winner_ptr = unsafe: read(cost_field).layers.get(2) else:
        expect(false, "winner missing")
        return
    expect_eq(unsafe: read(winner_ptr).kind.as_str(), "override")
    expect_eq(unsafe: read(winner_ptr).owner_resource.as_str(), "recipe.premium")
    expect(unsafe: read(winner_ptr).explicit, "winner explicit")
    # Pinned explicit equal assignment remains an explicit override layer.
    var pinned = resource.resolve_resource_catalog(ptr_of(cat), "recipe.pinned", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: pinned.release()
    let pinned_cost = pinned.find_field("recipe.cost") else:
        expect(false, "pinned cost missing")
        return
    let pinned_winner = unsafe: read(pinned_cost).layers.get(unsafe: read(pinned_cost).layers.len() - 1) else:
        expect(false, "pinned winner missing")
        return
    expect_eq(unsafe: read(pinned_winner).owner_resource.as_str(), "recipe.pinned")
    expect(unsafe: read(pinned_winner).explicit, "explicit equal assignment retained")
    expect_eq(field_int(pinned, "recipe.cost"), 2)
    # Missing base, base type mismatch and cycles.
    var bad = resource.ResourceCatalog.create()
    defer: bad.release()
    expect(add_resource(ref_of(bad), "{\"format\":\"boba.resource.v1\",\"id\":\"missing.base\",\"type\":\"demo.recipe\",\"base\":\"recipe.nope\",\"fields\":{}}", ptr_of(registry), "a.json"), "add missing base")
    match resource.resolve_resource_catalog(ptr_of(bad), "missing.base", ptr_of(registry)):
        Result.success as payload:
            payload.value.release()
            expect(false, "missing base resolved")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_MISSING_REFERENCE")
            failure.error.release()
    var cycle_cat = resource.ResourceCatalog.create()
    defer: cycle_cat.release()
    expect(add_resource(ref_of(cycle_cat), "{\"format\":\"boba.resource.v1\",\"id\":\"a\",\"type\":\"demo.recipe\",\"base\":\"b\",\"fields\":{}}", ptr_of(registry), "a"), "a")
    expect(add_resource(ref_of(cycle_cat), "{\"format\":\"boba.resource.v1\",\"id\":\"b\",\"type\":\"demo.recipe\",\"base\":\"a\",\"fields\":{}}", ptr_of(registry), "b"), "b")
    match resource.resolve_resource_catalog(ptr_of(cycle_cat), "a", ptr_of(registry)):
        Result.success as payload:
            payload.value.release()
            expect(false, "variant cycle resolved")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_CYCLE")
            expect(failure.error.message.as_str().contains_substring("a --base--> b --base--> a"), "cycle path missing")
            failure.error.release()


@[test]
function test_resource_references_diamond_and_cycles() -> void:
    var registry = descriptor_with_catalog()
    defer: registry.release()
    var cat = resource.ResourceCatalog.create()
    defer: cat.release()
    expect(add_resource(ref_of(cat), PLANK, ptr_of(registry), "plank.json"), "plank")
    expect(add_resource(ref_of(cat), "{\"format\":\"boba.resource.v1\",\"id\":\"catalog.a\",\"type\":\"demo.catalog\",\"fields\":{\"catalog.target\":{\"$asset\":\"recipe.plank\"}}}", ptr_of(registry), "a"), "a")
    expect(add_resource(ref_of(cat), "{\"format\":\"boba.resource.v1\",\"id\":\"catalog.b\",\"type\":\"demo.catalog\",\"fields\":{\"catalog.target\":{\"$asset\":\"recipe.plank\"}}}", ptr_of(registry), "b"), "b")
    let ok = resource.validate_resource_catalog(ptr_of(cat), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    expect(ok, "diamond/repeated refs allowed")
    var missing_cat = resource.ResourceCatalog.create()
    defer: missing_cat.release()
    expect(add_resource(ref_of(missing_cat), "{\"format\":\"boba.resource.v1\",\"id\":\"catalog.missing\",\"type\":\"demo.catalog\",\"fields\":{\"catalog.target\":{\"$asset\":\"recipe.missing\"}}}", ptr_of(registry), "m"), "missing")
    match resource.validate_resource_catalog(ptr_of(missing_cat), ptr_of(registry)):
        Result.success:
            expect(false, "dangling reference accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_MISSING_REFERENCE")
            failure.error.release()
    var wrong_cat = resource.ResourceCatalog.create()
    defer: wrong_cat.release()
    expect(add_resource(ref_of(wrong_cat), "{\"format\":\"boba.resource.v1\",\"id\":\"catalog.wrong\",\"type\":\"demo.catalog\",\"fields\":{\"catalog.target\":{\"$asset\":\"catalog.wrong\"}}}", ptr_of(registry), "w"), "wrong")
    match resource.validate_resource_catalog(ptr_of(wrong_cat), ptr_of(registry)):
        Result.success:
            expect(false, "wrong-type reference accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_WRONG_TYPE")
            failure.error.release()
    # Direct strong reference cycle.
    var cyc = resource.ResourceCatalog.create()
    defer: cyc.release()
    expect(add_resource(ref_of(cyc), "{\"format\":\"boba.resource.v1\",\"id\":\"catalog.x\",\"type\":\"demo.chain\",\"fields\":{\"chain.next\":{\"$asset\":\"catalog.y\"}}}", ptr_of(registry), "x"), "x")
    expect(add_resource(ref_of(cyc), "{\"format\":\"boba.resource.v1\",\"id\":\"catalog.y\",\"type\":\"demo.chain\",\"fields\":{\"chain.next\":{\"$asset\":\"catalog.x\"}}}", ptr_of(registry), "y"), "y")
    match resource.validate_resource_catalog(ptr_of(cyc), ptr_of(registry)):
        Result.success:
            expect(false, "strong reference cycle accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_CYCLE")
            failure.error.release()


@[test]
function test_resource_snapshots_and_world_pinning() -> void:
    var registry = descriptor_with_catalog()
    defer: registry.release()
    var snap = json.parse_json("{\"format\":\"boba.resources.v1\",\"resources\":[{\"id\":\"recipe.plank\",\"type\":\"demo.recipe\",\"fields\":{\"recipe.cost\":2,\"recipe.duration\":2}},{\"id\":\"recipe.premium\",\"type\":\"demo.recipe\",\"fields\":{\"recipe.cost\":4,\"recipe.duration\":3}}]}") else as error:
        expect(false, "snapshot json")
        return
    defer: snap.release()
    var cat_a = resource.resource_catalog_from_snapshot(ptr_of(snap), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: cat_a.release()
    var resolved = resource.resolve_resource_catalog(ptr_of(cat_a), "recipe.premium", ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    expect_eq(field_int(resolved, "recipe.cost"), 4)
    resolved.release()
    var snapshot_a = resource.resource_snapshot_to_json(ptr_of(cat_a), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: snapshot_a.release()
    var fp_a = resource.resource_snapshot_fingerprint(ptr_of(snapshot_a))
    defer: fp_a.release()
    var snap_b_root = json.parse_json("{\"format\":\"boba.resources.v1\",\"resources\":[{\"id\":\"recipe.plank\",\"type\":\"demo.recipe\",\"fields\":{\"recipe.cost\":5,\"recipe.duration\":2}}]}") else as error:
        expect(false, "snapshot json")
        return
    defer: snap_b_root.release()
    var cat_b = resource.resource_catalog_from_snapshot(ptr_of(snap_b_root), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: cat_b.release()
    var w1 = world.World.create(ptr_of(registry))
    defer: w1.release()
    match w1.attach_resource_catalog(ptr_of(cat_a)):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
    var w2 = world.World.create(ptr_of(registry))
    defer: w2.release()
    match w2.attach_resource_catalog(ptr_of(cat_b)):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
    var v1 = w1.get_resource_field_value("recipe.plank", "demo.recipe", "recipe.cost") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: v1.release()
    expect_eq(v1.int_value, 2)
    var v2 = w2.get_resource_field_value("recipe.plank", "demo.recipe", "recipe.cost") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: v2.release()
    expect_eq(v2.int_value, 5)
    # Failed catalog attach keeps previously valid generation.
    var bad_cat = resource.ResourceCatalog.create()
    defer: bad_cat.release()
    expect(add_resource(ref_of(bad_cat), "{\"format\":\"boba.resource.v1\",\"id\":\"broken\",\"type\":\"demo.recipe\",\"base\":\"missing\",\"fields\":{}}", ptr_of(registry), "broken"), "broken catalog add")
    match w1.attach_resource_catalog(ptr_of(bad_cat)):
        Result.success:
            expect(false, "invalid catalog should fail validation attach")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_MISSING_REFERENCE")
            failure.error.release()
    var v1_again = w1.get_resource_field_value("recipe.plank", "demo.recipe", "recipe.cost") else as failure:
        expect(false, "old resource generation lost")
        failure.release()
        return
    defer: v1_again.release()
    expect_eq(v1_again.int_value, 2)
    # Typed lookup rejects wrong expected type.
    match w1.resolve_resource("recipe.plank", "demo.catalog"):
        Result.success as payload:
            payload.value.release()
            expect(false, "wrong expected resource type accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_WRONG_TYPE")
            failure.error.release()
    # Scene reference validation and failed instantiate leave world untouched.
    var bad_scene_root = json.parse_json(SCENE_BAD) else as error:
        expect(false, "scene json")
        return
    defer: bad_scene_root.release()
    var bad_scene = scene.parse_scene_document(ptr_of(bad_scene_root), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: bad_scene.release()
    match w1.instantiate_scene(bad_scene):
        Result.success:
            expect(false, "scene missing asset instantiated")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_MISSING_REFERENCE")
            failure.error.release()
    expect_eq(w1.node_ids.len(), 0)
    var ok_root = json.parse_json(SCENE_OK) else as error:
        expect(false, "scene json")
        return
    defer: ok_root.release()
    var ok_scene = scene.parse_scene_document(ptr_of(ok_root), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: ok_scene.release()
    match w1.instantiate_scene(ok_scene):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
    expect_eq(w1.node_ids.len(), 1)


function attach_resource_text(cat: ref[resource.ResourceCatalog], text_value: str, registry: ptr[schema.SchemaRegistry]) -> void:
    var root = json.parse_json(text_value) else as error:
        expect(false, "attach resource json parse failed")
        return
    defer: root.release()
    var doc = resource.parse_resource_document_authored(ptr_of(root), registry) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: doc.release()
    match resource.resource_catalog_add(ref_of(cat), doc, registry, "test.json"):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()


@[test]
function test_world_attach_identity_validation_and_fork() -> void:
    var registry = descriptor_with_catalog()
    defer: registry.release()
    var cat_a = resource.ResourceCatalog.create()
    defer: cat_a.release()
    attach_resource_text(ref_of(cat_a), "{\"format\":\"boba.resource.v1\",\"id\":\"recipe.plank\",\"type\":\"demo.recipe\",\"fields\":{\"recipe.cost\":2,\"recipe.duration\":2}}", ptr_of(registry))
    var cat_b = resource.ResourceCatalog.create()
    defer: cat_b.release()
    attach_resource_text(ref_of(cat_b), "{\"format\":\"boba.resource.v1\",\"id\":\"recipe.plank\",\"type\":\"demo.recipe\",\"fields\":{\"recipe.cost\":5,\"recipe.duration\":3}}", ptr_of(registry))
    var cat_missing = resource.ResourceCatalog.create()
    defer: cat_missing.release()
    attach_resource_text(ref_of(cat_missing), "{\"format\":\"boba.resource.v1\",\"id\":\"recipe.other\",\"type\":\"demo.recipe\",\"fields\":{\"recipe.cost\":1,\"recipe.duration\":1}}", ptr_of(registry))
    var expected_b = resource.resource_catalog_fingerprint(ptr_of(cat_b), ptr_of(registry)) else as failure:
        expect(false, "catalog fingerprint failed")
        failure.release()
        return
    defer: expected_b.release()
    var w = world.World.create(ptr_of(registry))
    defer: w.release()
    var scene_root = json.parse_json(SCENE_OK) else as error:
        expect(false, "scene json failed")
        return
    defer: scene_root.release()
    var scene_doc = scene.parse_scene_document(ptr_of(scene_root), ptr_of(registry)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: scene_doc.release()
    match w.attach_resource_catalog(ptr_of(cat_a)):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    match w.instantiate_scene(scene_doc):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    w.set_tick(7)
    var second = world.World.create(ptr_of(registry))
    defer: second.release()
    match second.attach_resource_catalog(ptr_of(cat_a)):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
    # A -> B replaces catalog and canonical identity atomically.
    match w.attach_resource_catalog(ptr_of(cat_b)):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    var snap_b = w.snapshot()
    expect_eq(snap_b.resources_fingerprint.as_str(), expected_b.as_str())
    snap_b.release()
    var val = w.get_resource_field_value("recipe.plank", "demo.recipe", "recipe.cost") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: val.release()
    expect_eq(val.int_value, 5)
    # Fork preserves catalog and canonical identity.
    var forked = w.fork() else as failure:
        expect(false, "fork failed")
        failure.release()
        return
    defer: forked.release()
    var fsnap = forked.snapshot()
    expect_eq(fsnap.resources_fingerprint.as_str(), expected_b.as_str())
    fsnap.release()
    var fval = forked.get_resource_field_value("recipe.plank", "demo.recipe", "recipe.cost") else as failure:
        expect(false, "fork resource read failed")
        failure.release()
        return
    defer: fval.release()
    expect_eq(fval.int_value, 5)
    # Valid catalog missing a live referenced asset rejects before swapping.
    var snap_before = w.snapshot()
    var before_json = world.snapshot_to_json(snap_before)
    var before_text = json.render_json(before_json)
    defer: before_text.release()
    before_json.release()
    snap_before.release()
    match w.attach_resource_catalog(ptr_of(cat_missing)):
        Result.success:
            expect(false, "catalog missing live asset attached")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RESOURCE_MISSING_REFERENCE")
            failure.error.release()
    var snap_after = w.snapshot()
    var after_json = world.snapshot_to_json(snap_after)
    var after_text = json.render_json(after_json)
    defer: after_text.release()
    after_json.release()
    snap_after.release()
    expect_eq(after_text.as_str(), before_text.as_str())
    expect_eq(w.tick, 7)
    var val_after = w.get_resource_field_value("recipe.plank", "demo.recipe", "recipe.cost") else as failure:
        expect(false, "old catalog lost after failed attach")
        failure.release()
        return
    defer: val_after.release()
    expect_eq(val_after.int_value, 5)
    # Independent second World keeps generation A.
    var second_val = second.get_resource_field_value("recipe.plank", "demo.recipe", "recipe.cost") else as failure:
        expect(false, "second world read failed")
        failure.release()
        return
    defer: second_val.release()
    expect_eq(second_val.int_value, 2)
