import boba.runtime.json as json
import std.string as string

@[test]
function test_parse_roundtrip_sorted() -> void:
    let text = "{\"z\":1,\"a\":{\"y\":true,\"b\":[1,2,\"x\"]},\"n\":null}"
    match json.parse_json(text):
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            return
        Result.success as payload:
            var value = payload.value
            defer: value.release()
            expect_eq(value.get_int("z"), Option[long].some(value = 1))
            let obj = value.get_object("a") else:
                expect(false, "missing a")
                return
            var rendered = json.render_json(value)
            defer: rendered.release()
            expect_eq(rendered.as_str(), "{\"a\":{\"b\":[1,2,\"x\"],\"y\":true},\"n\":null,\"z\":1}")

@[test]
function test_reject_duplicate_key() -> void:
    match json.parse_json("{\"a\":1,\"a\":2}"):
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_DUPLICATE_KEY")
            expect_eq(failure.error.line, 1)
            expect_eq(failure.error.column, 8)
            failure.error.release()
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "duplicate key accepted")

@[test]
function test_reject_bad_syntax_and_depth() -> void:
    match json.parse_json("[1,]"):
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_JSON_SYNTAX")
            failure.error.release()
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "trailing comma accepted")
    match json.parse_json_text("[[[1]]]", 2):
        Result.failure as failure:
            expect_eq(failure.error.code.as_str(), "BOBA_LIMIT")
            failure.error.release()
        Result.success as payload:
            var v = payload.value
            v.release()
            expect(false, "depth limit accepted")
