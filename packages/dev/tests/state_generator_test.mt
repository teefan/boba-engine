import std.fs as fs
import std.path as path_ops
import std.string as string

import boba.dev.generator as generator
import boba.dev.io_util as io_util
import boba.dev.project as project
import boba.dev.scenario as scenario
import boba.dev.state as state
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene
import boba.runtime.value as value

const DESCRIPTOR_TEXT: str = (
    "{\"format\":\"boba.descriptor.v1\",\"project\":\"demo\","
    "\"compiler\":{\"version\":\"0.41.0\",\"commit\":\"abc\",\"target\":\"linux\",\"inspection\":\"fallback-descriptor\"},"
    "\"generator\":{\"version\":\"1\"},\"components\":[{\"id\":\"demo.health\",\"name\":\"Health\","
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

const SCENE_TEXT: str = "{\"format\":\"boba.scene.v1\",\"id\":\"scene.test\",\"nodes\":[{\"id\":\"hero\",\"parent\":null,\"name\":\"Hero\",\"enabled\":true,\"components\":[{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50,\"hp.maximum\":100}}]}]}"

function write_file(path: str, text_value: str) -> void:
    let dir = path_ops.dirname(path)
    match fs.create_directories(dir):
        Result.failure as failure:
            failure.error.release()
            expect(false, "mkdir failed")
        Result.success:
            pass
    match fs.write_text(path, text_value):
        Result.failure as failure:
            failure.error.release()
            expect(false, "write failed")
        Result.success:
            pass

function cleanup(root: string.String) -> void:
    var owned = root
    match fs.remove_tree(owned.as_str()):
        Result.failure as failure:
            failure.error.release()
        Result.success:
            pass
    owned.release()

function setup_project() -> string.String:
    var root = fs.create_temporary_directory_in_system_temp("boba_dev_") else as failure:
        expect(false, "temp dir failed")
        return string.String.create()
    var p = path_ops.join(root.as_str(), "boba.project.json")
    defer: p.release()
    write_file(p.as_str(), PROJECT_TEXT)
    var d = path_ops.join(root.as_str(), "schemas/demo.descriptor.json")
    defer: d.release()
    write_file(d.as_str(), DESCRIPTOR_TEXT)
    var s = path_ops.join(root.as_str(), "content/scenes/test.scene.json")
    defer: s.release()
    write_file(s.as_str(), SCENE_TEXT)
    var sc = path_ops.join(root.as_str(), "content/scenarios/basic.scenario.json")
    defer: sc.release()
    write_file(sc.as_str(), "{\"format\":\"boba.scenario.v1\",\"id\":\"scenario.basic\",\"scene\":\"scene.test\",\"seed\":0,\"actions\":[{\"action\":\"strike\"}],\"tick_limit\":4,\"assertions\":{\"outcome\":\"defeat\",\"turns\":[{\"turn\":1,\"accepted\":true,\"state\":{\"hero\":{\"demo.health\":{\"hp.current\":50}}}}]},\"expected_metrics\":{\"accepted\":1}}\n")
    return root

@[test]
function test_generator_is_deterministic() -> void:
    var root = setup_project()
    defer: cleanup(root)
    match project.load_project(root.as_str()):
        Result.success as payload:
            var proj = payload.value
            defer: proj.release()
            match generator.generate_project(ref_of(proj)):
                Result.success:
                    pass
                Result.failure as failure:
                    expect(false, failure.error.message.as_str())
                    failure.error.release()
                    return
            var adapter_path = path_ops.join(root.as_str(), "src/demo/generated_adapter.mt")
            defer: adapter_path.release()
            var manifest_path = path_ops.join(root.as_str(), "generated/adapter_manifest.json")
            defer: manifest_path.release()
            match io_util.sha256_file(adapter_path.as_str()):
                Result.success as first_hash_payload:
                    var first_hash = first_hash_payload.value
                    defer: first_hash.release()
                    match io_util.sha256_file(manifest_path.as_str()):
                        Result.success as mhash_payload:
                            defer:
                                var mhash_value = mhash_payload.value
                                mhash_value.release()
                            match io_util.sha256_file(adapter_path.as_str()):
                                Result.success as extra_hash_payload:
                                    var extra_hash = extra_hash_payload.value
                                    extra_hash.release()
                                Result.failure as failure:
                                    failure.error.release()
                        Result.failure as failure:
                            failure.error.release()
                            expect(false, "manifest missing")
                    match fs.read_text(adapter_path.as_str()):
                        Result.success as adapter_text_payload:
                            var adapter_text = adapter_text_payload.value
                            defer: adapter_text.release()
                            expect(adapter_text.as_str().contains_substring("decode_health"))
                            expect(adapter_text.as_str().contains_substring("validate_health"))
                            expect(adapter_text.as_str().contains_substring("get_health"))
                            expect(adapter_text.as_str().contains_substring("set_health"))
                            expect(adapter_text.as_str().contains_substring("register_adapter"))
                            expect(adapter_text.as_str().contains_substring(proj.schema_fingerprint.as_str()))
                        Result.failure as failure:
                            failure.error.release()
                            expect(false, "adapter missing")
                    match generator.generate_project(ref_of(proj)):
                        Result.success:
                            pass
                        Result.failure as failure:
                            failure.error.release()
                            expect(false, "regeneration failed")
                    match io_util.sha256_file(adapter_path.as_str()):
                        Result.success as second_hash_payload:
                            var second_hash = second_hash_payload.value
                            defer: second_hash.release()
                            expect_eq(first_hash.as_str(), second_hash.as_str())
                        Result.failure as failure:
                            failure.error.release()
                Result.failure as failure:
                    expect(false, failure.error.message.as_str())
                    failure.error.release()
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()

@[test]
function test_state_history_recovery_and_idempotency() -> void:
    var root = setup_project()
    defer: cleanup(root)
    match project.load_project(root.as_str()):
        Result.success as payload:
            var proj = payload.value
            defer: proj.release()
            var st = state.ProjectState.create()
            defer: st.release()
            st.revision.release()
            st.revision = st.next_revision_id()
            st.next_revision += 1ul
            var before = value.field_int(50)
            var after = value.field_int(75)
            st.history.push(state.CommitRecord(
                revision = string.String.from_str("r2"),
                previous = string.String.from_str("r1"),
                kind = string.String.from_str("property.set"),
                path = string.String.from_str("content/scenes/test.scene.json"),
                scene = string.String.from_str("scene.test"),
                node = string.String.from_str("hero"),
                component = string.String.from_str("vitals"),
                type_id = string.String.from_str("demo.health"),
                field = string.String.from_str("hp.current"),
                before_value = before,
                after_value = after,
                before_hash = string.String.from_str("aaa"),
                after_hash = string.String.from_str("bbb"),
                undo_of = string.String.create(),
            ))
            match state.save_state(root.as_str(), st):
                Result.success:
                    pass
                Result.failure as failure:
                    failure.error.release()
                    expect(false, "save state failed")
            var loaded = state.load_state(root.as_str(), ptr_of(proj.schema)) else as failure:
                expect(false, failure.message.as_str())
                failure.release()
                return
            defer: loaded.release()
            expect_eq(loaded.revision.as_str(), "r2")
            expect_eq(loaded.history.len(), 1)
            let rec_ptr = loaded.history.get(0) else:
                expect(false, "history missing")
                return
            expect_eq(unsafe: read(rec_ptr).before_value.int_value, 50)
            expect_eq(unsafe: read(rec_ptr).after_value.int_value, 75)
            var rec = state.RecoveryRecord(
                format = string.String.from_str(state.RECOVERY_FORMAT),
                kind = string.String.from_str("commit"),
                target_path = string.String.from_str("content/scenes/test.scene.json"),
                temp_path = string.String.from_str("/tmp/tmpfile"),
                before_hash = string.String.from_str("aaa"),
                after_hash = string.String.from_str("bbb"),
                draft_id = string.String.from_str("draft-1"),
                new_state = state.ProjectState.create(),
            )
            match state.save_recovery(root.as_str(), rec):
                Result.success:
                    pass
                Result.failure as failure:
                    failure.error.release()
                    expect(false, "save recovery failed")
            var loaded_rec_opt = state.load_recovery(root.as_str(), ptr_of(proj.schema)) else as failure:
                failure.release()
                expect(false, "load recovery failed")
                rec.release()
                return
            match loaded_rec_opt:
                Option.some as rec_payload:
                    expect_eq(rec_payload.value.after_hash.as_str(), "bbb")
                    var owned = rec_payload.value
                    owned.release()
                Option.none:
                    expect(false, "recovery missing")
            rec.release()
            expect(state.clear_recovery(root.as_str()))
            var store = state.IdempotencyStore.create()
            defer: store.release()
            var response = json.make_object()
            response.set_bool("ok", true)
            store.entries.push(state.IdempotencyEntry(
                scope = string.String.from_str("property.set|draft-1|k1"),
                request_hash = string.String.from_str("hash1"),
                response = response,
            ))
            match state.save_idempotency(root.as_str(), store):
                Result.success:
                    pass
                Result.failure as failure:
                    failure.error.release()
                    expect(false, "save idempotency failed")
            var loaded_store = state.load_idempotency(root.as_str()) else as failure:
                failure.release()
                expect(false, "load idempotency failed")
                return
            defer: loaded_store.release()
            let entry = loaded_store.find("property.set|draft-1|k1") else:
                expect(false, "idempotency entry missing")
                return
            expect_eq(unsafe: read(entry).request_hash.as_str(), "hash1")
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()


@[test]
function test_scenario_loading() -> void:
    var root = setup_project()
    defer: cleanup(root)
    match project.load_project(root.as_str()):
        Result.success as payload:
            var proj = payload.value
            defer: proj.release()
            match scenario.load_scenarios(ref_of(proj)):
                Result.success as loaded_payload:
                    var loaded = loaded_payload.value
                    defer:
                        var index: ptr_uint = 0
                        while index < loaded.len():
                            let item = loaded.get(index) else:
                                break
                            unsafe: read(item).release()
                            index += 1
                        loaded.release()
                    expect_eq(loaded.len(), 1)
                    let first = loaded.get(0) else:
                        expect(false, "missing scenario")
                        return
                    let entry = unsafe: read(first)
                    expect_eq(entry.id.as_str(), "scenario.basic")
                    expect_eq(entry.spec.actions.len(), 1)
                    expect_eq(entry.spec.turns.len(), 1)
                    expect_eq(entry.spec.has_outcome, true)
                    expect_eq(entry.spec.outcome.as_str(), "defeat")
                Result.failure as failure:
                    expect(false, failure.error.message.as_str())
                    failure.error.release()
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
