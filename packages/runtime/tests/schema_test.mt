import boba.runtime.json as json
import boba.runtime.schema as schema
import boba.runtime.value as value

const HEALTH_DESC: str = (
    "{\"format\":\"boba.descriptor.v1\",\"project\":\"lantern\","
    "\"compiler\":{\"version\":\"0.39.1\",\"commit\":\"abc\",\"target\":\"linux\",\"inspection\":\"fallback-descriptor\"},"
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
    var wrong = registry.check_field_value("demo.health", "hp.current", value.field_text("50"), true)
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
    var rp = schema.runner_fingerprint(registry, "0.39.1", "abc", "linux", "1", "")
    defer: rp.release()
    expect_eq(rp.len(), 64)
