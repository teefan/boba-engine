import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene
import boba.runtime.schema as schema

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

function parse_scene(text_value: str, registry: ptr[schema.SchemaRegistry]) -> Result[scene.SceneSpec, errors.RuntimeError]:
    var root = json.parse_json(text_value) else as error:
        return Result[scene.SceneSpec, errors.RuntimeError].failure(
            error = errors.make_runtime_error("BOBA_JSON", "parse failed"),
        )
    defer: root.release()
    return scene.parse_scene_document(ptr_of(root), registry)


@[test]
function test_scene_parse_and_render() -> void:
    var registry = load_registry()
    defer: registry.release()
    match parse_scene(SCENE_DOC, ptr_of(registry)):
        Result.success as payload:
            var doc = payload.value
            defer: doc.release()
            expect_eq(doc.id.as_str(), "scene.lantern")
            expect_eq(doc.nodes.len(), 2)
            let hero_ptr = doc.nodes.get(0) else:
                expect(false, "missing hero")
                return
            let hero = unsafe: read(hero_ptr)
            expect_eq(hero.id.as_str(), "hero")
            expect_eq(hero.components.len(), 1)
            var rendered = scene.scene_to_json(doc)
            defer: rendered.release()
            var text = json.render_json(rendered)
            defer: text.release()
            expect(text.as_str().contains_substring("\"hp.current\":50"))
            expect(text.as_str().contains_substring("\"hp.maximum\":30"))
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()

@[test]
function test_scene_rejects_invalid_and_cycles() -> void:
    var registry = load_registry()
    defer: registry.release()
    let bad_range = "{\"format\":\"boba.scene.v1\",\"id\":\"s\",\"nodes\":[{\"id\":\"a\",\"parent\":null,\"name\":\"A\",\"components\":[{\"id\":\"c\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":101,\"hp.maximum\":100}}]}]}"
    match parse_scene(bad_range, ptr_of(registry)):
        Result.success as payload:
            var doc = payload.value
            doc.release()
            expect(false, "range accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_RANGE")
            failure.error.release()
    let duplicate = "{\"format\":\"boba.scene.v1\",\"id\":\"s\",\"nodes\":[{\"id\":\"a\",\"parent\":null,\"name\":\"A\",\"components\":[]},{\"id\":\"a\",\"parent\":null,\"name\":\"B\",\"components\":[]}]}"
    match parse_scene(duplicate, ptr_of(registry)):
        Result.success as payload:
            var doc = payload.value
            doc.release()
            expect(false, "duplicate accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DUPLICATE_ID")
            failure.error.release()
    let cycle = "{\"format\":\"boba.scene.v1\",\"id\":\"s\",\"nodes\":[{\"id\":\"a\",\"parent\":\"b\",\"name\":\"A\",\"components\":[]},{\"id\":\"b\",\"parent\":\"a\",\"name\":\"B\",\"components\":[]}]}"
    match parse_scene(cycle, ptr_of(registry)):
        Result.success as payload:
            var doc = payload.value
            doc.release()
            expect(false, "cycle accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_PARENT_CYCLE")
            failure.error.release()
    let unknown = "{\"format\":\"boba.scene.v1\",\"id\":\"s\",\"extra\":1,\"nodes\":[]}"
    match parse_scene(unknown, ptr_of(registry)):
        Result.success as payload:
            var doc = payload.value
            doc.release()
            expect(false, "unknown key accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DOCUMENT_FIELD")
            failure.error.release()
