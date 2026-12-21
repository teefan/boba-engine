import boba.runtime.json as json
import boba.runtime.schema as schema
import boba.runtime.value as value

const HEALTH_DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"project\":\"lantern\","
    "\"compiler\":{\"version\":\"0.41.0\",\"commit\":\"abc\",\"target\":\"linux\",\"inspection\":\"fallback-descriptor\"},"
    "\"generator\":{\"version\":\"1\"},"
    "\"components\":[{\"id\":\"demo.health\",\"name\":\"Health\",\"label\":\"Health\",\"version\":1,"
    "\"fields\":["
    "{\"id\":\"hp.current\",\"name\":\"current\",\"label\":\"Current HP\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50},"
    "{\"id\":\"hp.maximum\",\"name\":\"maximum\",\"label\":\"Maximum HP\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":100}"
    "]}],\"actions\":[{\"id\":\"strike\",\"label\":\"Strike\"}]}"
)

function load_health() -> schema.SchemaRegistry:
    var root = json.parse_json(HEALTH_DESC) else as error:
        expect(false, "descriptor parse failed")
        return schema.SchemaRegistry.create()
    defer: root.release()
    match schema.parse_descriptor(ptr_of(root)):
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return schema.SchemaRegistry.create()
        Result.success as payload:
            return payload.value

@[test]
function test_descriptor_parse_and_validate() -> void:
    var registry = load_health()
    defer: registry.release()
    let current = registry.find_field("demo.health", "hp.current") else:
        expect(false, "missing hp.current")
        return
    expect_eq(unsafe: read(current).kind, value.FieldKind.integer)
    expect_eq(unsafe: read(current).min_int, 0)
    expect_eq(unsafe: read(current).max_int, 100)
    let maxv = registry.find_field("demo.health", "hp.maximum") else:
        expect(false, "missing hp.maximum")
        return
    expect_eq(unsafe: read(maxv).label.as_str(), "Maximum HP")
    let ok = registry.check_field_value("demo.health", "hp.current", value.field_int(75), true)
    match ok:
        Option.some as issue:
            issue.value.release()
            expect(false, "75 should be valid")
        Option.none:
            pass
    let bad = registry.check_field_value("demo.health", "hp.current", value.field_int(101), true)
    match bad:
        Option.some as issue:
            expect_eq(issue.value.code.as_str(), "BOBA_RANGE")
            expect_eq(issue.value.actual_int, 101)
            expect_eq(issue.value.min_int, 0)
            expect_eq(issue.value.max_int, 100)
            issue.value.release()
        Option.none:
            expect(false, "101 should be rejected")
    var wrong_value = value.field_text("50")
    defer: wrong_value.release()
    var wrong = registry.check_field_value("demo.health", "hp.current", wrong_value, true)
    match wrong:
        Option.some as issue:
            expect_eq(issue.value.code.as_str(), "BOBA_TYPE")
            issue.value.release()
        Option.none:
            expect(false, "string should be rejected")

@[test]
function test_fingerprints_stable() -> void:
    var registry = load_health()
    defer: registry.release()
    var fp1 = schema.save_schema_fingerprint(registry)
    defer: fp1.release()
    var fp2 = schema.save_schema_fingerprint(registry)
    defer: fp2.release()
    expect_eq(fp1.as_str(), fp2.as_str())
    expect_eq(fp1.len(), 64)
    var rp = schema.runner_fingerprint(registry, "0.41.0", "abc", "linux", "1", "", "legacy-descriptor", "src/health.mt", "deadbeef", "cafebabe")
    defer: rp.release()
    expect_eq(rp.len(), 64)

function parse_descriptor_text(text_value: str) -> Result[schema.SchemaRegistry, schema.SchemaError]:
    var root = json.parse_json(text_value) else as error:
        return Result[schema.SchemaRegistry, schema.SchemaError].failure(
            error = schema.make_schema_error("BOBA_JSON_SYNTAX", "descriptor json parse failed"),
        )
    defer: root.release()
    return schema.parse_descriptor(ptr_of(root))

@[test]
function test_descriptor_semantic_validation() -> void:
    let bad_range = "{\"format\":\"boba.descriptor.v1\",\"components\":[{\"id\":\"demo.x\",\"name\":\"X\",\"fields\":[{\"id\":\"x.v\",\"name\":\"v\",\"kind\":\"integer\",\"min\":10,\"max\":5}]}]}"
    match parse_descriptor_text(bad_range):
        Result.success as payload:
            var registry = payload.value
            registry.release()
            expect(false, "invalid range accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_SCHEMA_FIELD")
            failure.error.release()
    let bad_default = "{\"format\":\"boba.descriptor.v1\",\"components\":[{\"id\":\"demo.x\",\"name\":\"X\",\"fields\":[{\"id\":\"x.v\",\"name\":\"v\",\"kind\":\"integer\",\"min\":0,\"max\":10,\"default\":20}]}]}"
    match parse_descriptor_text(bad_default):
        Result.success as payload:
            var registry = payload.value
            registry.release()
            expect(false, "out-of-range default accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_SCHEMA_FIELD")
            failure.error.release()
    let duplicate_name = "{\"format\":\"boba.descriptor.v1\",\"components\":[{\"id\":\"demo.x\",\"name\":\"X\",\"fields\":[{\"id\":\"x.a\",\"name\":\"v\",\"kind\":\"integer\"},{\"id\":\"x.b\",\"name\":\"v\",\"kind\":\"integer\"}]}]}"
    match parse_descriptor_text(duplicate_name):
        Result.success as payload:
            var registry = payload.value
            registry.release()
            expect(false, "duplicate binding name accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_SCHEMA_DUPLICATE")
            failure.error.release()
    let unknown_require = "{\"format\":\"boba.descriptor.v1\",\"components\":[{\"id\":\"demo.x\",\"name\":\"X\",\"requires\":[\"demo.missing\"],\"fields\":[]}]}"
    match parse_descriptor_text(unknown_require):
        Result.success as payload:
            var registry = payload.value
            registry.release()
            expect(false, "unknown requirement accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_SCHEMA_FIELD")
            failure.error.release()
