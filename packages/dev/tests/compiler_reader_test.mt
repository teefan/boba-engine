import boba.dev.compiler_reader as compiler_reader

@[test]
function test_inspect_wire_v1_accepted() -> void:
    var parsed = compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v1\",\"components\":[]}") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: parsed.release()
    expect_eq(parsed.get_string("schema"), Option[str].some(value = "mtc.inspect.v1"))

@[test]
function test_inspect_wire_major_version_rejected() -> void:
    match compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v2\",\"components\":[]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
            expect(false, "unsupported major version accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA_UNSUPPORTED")
            failure.error.release()

@[test]
function test_inspect_wire_missing_schema_rejected() -> void:
    match compiler_reader.parse_inspect_wire("{\"components\":[]}"):
        Result.success as payload:
            var root = payload.value
            root.release()
            expect(false, "missing schema accepted")
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_COMPILER_SCHEMA")
            failure.error.release()
