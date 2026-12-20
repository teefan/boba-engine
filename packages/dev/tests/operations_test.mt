import std.fs as fs
import std.path as path_ops
import std.string as string

import boba.dev.operations as operations
import boba.dev.protocol as protocol
import boba.runtime.json as json
import boba.runtime.value as value

const DESCRIPTOR_TEXT: str = (
    "{\"format\":\"boba.descriptor.v1\",\"project\":\"demo\","
    "\"compiler\":{\"version\":\"0.39.1\",\"commit\":\"abc\",\"target\":\"linux\",\"inspection\":\"fallback-descriptor\"},"
    "\"generator\":{\"version\":\"1\"},\"components\":[{\"id\":\"demo.health\",\"name\":\"Health\",\"label\":\"Health\","
    "\"fields\":["
    "{\"id\":\"hp.current\",\"name\":\"current\",\"label\":\"Current HP\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50},"
    "{\"id\":\"hp.maximum\",\"name\":\"maximum\",\"label\":\"Maximum HP\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":100}"
    "]}],\"actions\":[{\"id\":\"strike\",\"label\":\"Strike\"}]}"
)

const PROJECT_TEXT: str = (
    "{\"format\":\"boba.project.v1\",\"id\":\"demo\",\"name\":\"Demo\","
    "\"descriptor\":\"schemas/demo.descriptor.json\",\"analysis_entry\":\"src/demo/schema.mt\","
    "\"schema_module\":\"demo.schema\",\"adapter_module\":\"demo.generated_adapter\",\"metadata_source\":\"legacy-descriptor\","
    "\"content_roots\":[\"content\"],\"startup_scene\":\"scene.test\","
    "\"dependencies\":[\"boba.runtime 0.1.0\"],"
    "\"runner\":{\"binary\":\"build/runner\",\"generated_adapter\":\"src/demo/generated_adapter.mt\",\"manifest\":\"generated/adapter_manifest.json\"}}"
)

const SCENE_TEXT: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.test\",\"nodes\":["
    "{\"id\":\"hero\",\"parent\":null,\"name\":\"Hero\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}]}]}\n"
)

function write_file(path: str, text_value: str) -> bool:
    let dir = path_ops.dirname(path)
    match fs.create_directories(dir):
        Result.failure as failure:
            failure.error.release()
            return false
        Result.success:
            pass
    match fs.write_text(path, text_value):
        Result.failure as failure:
            failure.error.release()
            return false
        Result.success:
            return true

function cleanup(root: string.String) -> void:
    var owned = root
    match fs.remove_tree(owned.as_str()):
        Result.failure as failure:
            failure.error.release()
        Result.success:
            pass
    owned.release()

function setup_project() -> string.String:
    var root = fs.create_temporary_directory_in_system_temp("boba_ops_") else as failure:
        expect(false, "temp dir failed")
        return string.String.create()
    var p = path_ops.join(root.as_str(), "boba.project.json")
    defer: p.release()
    expect(write_file(p.as_str(), PROJECT_TEXT))
    var s = path_ops.join(root.as_str(), "schemas/demo.descriptor.json")
    defer: s.release()
    expect(write_file(s.as_str(), DESCRIPTOR_TEXT))
    var sc = path_ops.join(root.as_str(), "content/scenes/test.scene.json")
    defer: sc.release()
    expect(write_file(sc.as_str(), SCENE_TEXT))
    var entry = path_ops.join(root.as_str(), "src/demo/schema.mt")
    defer: entry.release()
    expect(write_file(entry.as_str(), "public struct Health:\n    current: int\n"))
    return root

function response_ok(outcome: protocol.ResponseOutcome) -> bool:
    let ok = outcome.response.get_bool("ok") else:
        return false
    return ok

function response_revision(outcome: protocol.ResponseOutcome) -> str:
    let rev = outcome.response.get_string("revision") else:
        return ""
    return rev

function response_draft_version(outcome: protocol.ResponseOutcome) -> long:
    let version = outcome.response.get_int("draft_version") else:
        return -1
    return version

function response_result(outcome: protocol.ResponseOutcome) -> ptr[json.JsonValue]?:
    return outcome.response.get("result")

function response_message(outcome: protocol.ResponseOutcome) -> string.String:
    let diags = outcome.response.get_array("diagnostics") else:
        return string.String.create()
    var arr = diags
    if unsafe: read(arr).array_len() == 0:
        return string.String.create()
    let first = unsafe: read(arr).array_get(0) else:
        return string.String.create()
    match unsafe: read(first).get_string("message"):
        Option.some as m:
            return string.String.from_str(m.value)
        Option.none:
            return string.String.create()

function response_code(outcome: protocol.ResponseOutcome) -> string.String:
    let diags = outcome.response.get_array("diagnostics") else:
        return string.String.create()
    var arr = diags
    if unsafe: read(arr).array_len() == 0:
        return string.String.create()
    let first = unsafe: read(arr).array_get(0) else:
        return string.String.create()
    match unsafe: read(first).get_string("code"):
        Option.some as c:
            return string.String.from_str(c.value)
        Option.none:
            return string.String.create()

@[test]
function test_discovery_and_runtime_rejection() -> void:
    var root = setup_project()
    defer: cleanup(root)
    var outcome = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"req-1\",\"op\":\"capabilities\"}", false)
    defer: outcome.response.release()
    expect(response_ok(outcome))
    expect_eq(response_revision(outcome), "r1")
    expect(response_result(outcome) != null)
    # unsupported major version handled
    var bad = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v2\",\"id\":\"req-2\",\"op\":\"capabilities\"}", false)
    defer: bad.response.release()
    expect(not response_ok(bad))
    expect_eq(bad.exit_code, 2)
    var bad_code = response_code(bad)
    defer: bad_code.release()
    expect_eq(bad_code.as_str(), "BOBA_PROTOCOL")
    # capability denial
    var denied = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"req-3\",\"op\":\"draft.begin\"}", true)
    defer: denied.response.release()
    expect(not response_ok(denied))
    expect_eq(denied.exit_code, 1)
    var denied_code = response_code(denied)
    defer: denied_code.release()
    expect_eq(denied_code.as_str(), "BOBA_CAPABILITY")
    # summary and describe
    var summary = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"req-4\",\"op\":\"project.summary\"}", false)
    defer: summary.response.release()
    expect(response_ok(summary))
    var describe = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"req-5\",\"op\":\"schema.describe\",\"args\":{\"type\":\"demo.health\"}}", false)
    defer: describe.response.release()
    expect(response_ok(describe))

@[test]
function test_draft_transaction_commit_undo_and_conflict() -> void:
    var root = setup_project()
    defer: cleanup(root)
    var begin = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"b1\",\"op\":\"draft.begin\",\"transaction\":\"draft-1\",\"expected_revision\":\"r1\"}", false)
    defer: begin.response.release()
    expect(response_ok(begin))
    expect_eq(response_revision(begin), "r1")
    expect_eq(response_draft_version(begin), 0)
    var set_req = (
        "{\"protocol\":\"boba.v1\",\"id\":\"s1\",\"op\":\"property.set\",\"transaction\":\"draft-1\","
        "\"expected_revision\":\"r1\",\"expected_draft_version\":0,"
        "\"args\":{\"scene\":\"scene.test\",\"node\":\"hero\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":75}}"
    )
    var set_ok = operations.dispatch_request(root.as_str(), set_req, false)
    defer: set_ok.response.release()
    expect(response_ok(set_ok))
    expect_eq(response_draft_version(set_ok), 1)
    let result_ptr = response_result(set_ok) else:
        expect(false, "missing result")
        return
    expect_eq(unsafe: read(result_ptr).get_int("before"), Option[long].some(value = 50))
    expect_eq(unsafe: read(result_ptr).get_int("after"), Option[long].some(value = 75))
    var bad_req = (
        "{\"protocol\":\"boba.v1\",\"id\":\"s2\",\"op\":\"property.set\",\"transaction\":\"draft-1\","
        "\"expected_revision\":\"r1\",\"expected_draft_version\":1,"
        "\"args\":{\"scene\":\"scene.test\",\"node\":\"hero\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":101}}"
    )
    var bad = operations.dispatch_request(root.as_str(), bad_req, false)
    defer: bad.response.release()
    expect(not response_ok(bad))
    expect_eq(bad.exit_code, 1)
    expect_eq(response_draft_version(bad), 1)
    var bad_code = response_code(bad)
    defer: bad_code.release()
    expect_eq(bad_code.as_str(), "BOBA_RANGE")
    var diff = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"d1\",\"op\":\"draft.diff\",\"transaction\":\"draft-1\"}", false)
    defer: diff.response.release()
    expect(response_ok(diff))
    let diff_result = response_result(diff) else:
        expect(false, "missing diff result")
        return
    expect_eq(unsafe: read(diff_result).get_int("change_count"), Option[long].some(value = 1))
    var validate = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"v1\",\"op\":\"draft.validate\",\"transaction\":\"draft-1\"}", false)
    defer: validate.response.release()
    expect(response_ok(validate))
    let validate_result = response_result(validate) else:
        expect(false, "missing validate result")
        return
    expect_eq(unsafe: read(validate_result).get_bool("valid"), Option[bool].some(value = true))
    # Commit.
    var commit_req = (
        "{\"protocol\":\"boba.v1\",\"id\":\"c1\",\"op\":\"draft.commit\",\"transaction\":\"draft-1\","
        "\"expected_revision\":\"r1\",\"expected_draft_version\":1,\"idempotency_key\":\"commit-1\"}"
    )
    var committed = operations.dispatch_request(root.as_str(), commit_req, false)
    defer: committed.response.release()
    expect(response_ok(committed))
    expect_eq(response_revision(committed), "r2")
    # Idempotent repeat returns prior result without reapplying.
    var repeated = operations.dispatch_request(root.as_str(), commit_req, false)
    defer: repeated.response.release()
    expect(response_ok(repeated))
    expect_eq(response_revision(repeated), "r2")
    # Committed file contains 75.
    var scene_path = path_ops.join(root.as_str(), "content/scenes/test.scene.json")
    defer: scene_path.release()
    var text = fs.read_text(scene_path.as_str()) else as failure:
        failure.release()
        expect(false, "committed scene unreadable")
        return
    defer: text.release()
    expect(text.as_str().contains_substring("\"hp.current\": 75"))
    # Undo returns to 50 in revision r3.
    var undo = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"u1\",\"op\":\"history.undo\",\"expected_revision\":\"r2\"}", false)
    defer: undo.response.release()
    expect(response_ok(undo))
    expect_eq(response_revision(undo), "r3")
    var text2 = fs.read_text(scene_path.as_str()) else as failure:
        failure.release()
        expect(false, "undo scene unreadable")
        return
    defer: text2.release()
    expect(text2.as_str().contains_substring("\"hp.current\": 50"))
    # Competing stale draft cannot overwrite.
    var begin2 = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"b2\",\"op\":\"draft.begin\",\"transaction\":\"draft-2\",\"expected_revision\":\"r3\"}", false)
    defer: begin2.response.release()
    expect(response_ok(begin2))
    var set2_req = (
        "{\"protocol\":\"boba.v1\",\"id\":\"s3\",\"op\":\"property.set\",\"transaction\":\"draft-2\","
        "\"expected_revision\":\"r3\",\"expected_draft_version\":0,"
        "\"args\":{\"scene\":\"scene.test\",\"node\":\"hero\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":80}}"
    )
    var set2 = operations.dispatch_request(root.as_str(), set2_req, false)
    defer: set2.response.release()
    expect(response_ok(set2))
    var begin3 = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"b3\",\"op\":\"draft.begin\",\"transaction\":\"draft-3\",\"expected_revision\":\"r3\"}", false)
    defer: begin3.response.release()
    expect(response_ok(begin3))
    var set3_req = (
        "{\"protocol\":\"boba.v1\",\"id\":\"s4\",\"op\":\"property.set\",\"transaction\":\"draft-3\","
        "\"expected_revision\":\"r3\",\"expected_draft_version\":0,"
        "\"args\":{\"scene\":\"scene.test\",\"node\":\"hero\",\"component\":\"vitals\",\"field\":\"hp.current\",\"value\":85}}"
    )
    var set3 = operations.dispatch_request(root.as_str(), set3_req, false)
    defer: set3.response.release()
    expect(response_ok(set3))
    var commit3 = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"c3\",\"op\":\"draft.commit\",\"transaction\":\"draft-3\",\"expected_revision\":\"r3\",\"expected_draft_version\":1}", false)
    defer: commit3.response.release()
    expect(response_ok(commit3))
    expect_eq(response_revision(commit3), "r4")
    var commit2 = operations.dispatch_request(root.as_str(), "{\"protocol\":\"boba.v1\",\"id\":\"c2\",\"op\":\"draft.commit\",\"transaction\":\"draft-2\",\"expected_revision\":\"r3\",\"expected_draft_version\":1}", false)
    defer: commit2.response.release()
    expect(not response_ok(commit2))
    expect_eq(commit2.exit_code, 1)
    var text3 = fs.read_text(scene_path.as_str()) else as failure:
        failure.release()
        expect(false, "scene unreadable after conflict")
        return
    defer: text3.release()
    expect(text3.as_str().contains_substring("\"hp.current\": 85"))
