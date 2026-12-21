import std.fs as fs
import std.path as path_ops
import std.string as string

import boba.dev.project as project
import boba.runtime.json as json
import boba.runtime.schema as schema

const DESCRIPTOR_TEXT: str = (
    "{\"format\":\"boba.descriptor.v1\",\"project\":\"demo\","
    "\"compiler\":{\"version\":\"0.41.0\",\"commit\":\"abc\",\"target\":\"linux\",\"inspection\":\"fallback-descriptor\"},"
    "\"generator\":{\"version\":\"1\"},\"components\":[{\"id\":\"demo.health\",\"name\":\"Health\","
    "\"fields\":[{\"id\":\"hp.current\",\"name\":\"current\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50}]}]}"
)

const PROJECT_TEXT: str = (
    "{\"format\":\"boba.project.v1\",\"id\":\"demo\",\"name\":\"Demo\","
    "\"descriptor\":\"schemas/demo.descriptor.json\",\"analysis_entry\":\"src/demo/schema.mt\","
    "\"schema_module\":\"demo.schema\",\"adapter_module\":\"demo.generated_adapter\",\"metadata_source\":\"legacy-descriptor\","
    "\"content_roots\":[\"content\"],\"startup_scene\":\"scene.test\","
    "\"dependencies\":[\"boba.runtime 0.1.0\"],"
    "\"runner\":{\"binary\":\"build/runner\",\"generated_adapter\":\"src/demo/generated_adapter.mt\",\"manifest\":\"generated/adapter_manifest.json\"}}"
)

const SCENE_TEXT: str = "{\"format\":\"boba.scene.v1\",\"id\":\"scene.test\",\"nodes\":[{\"id\":\"hero\",\"parent\":null,\"name\":\"Hero\",\"enabled\":true,\"components\":[]}]}"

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

@[test]
function test_project_load_and_scene_discovery() -> void:
    var root = fs.create_temporary_directory_in_system_temp("boba_proj_") else as failure:
        expect(false, "temp dir failed")
        return
    defer:
        match fs.remove_tree(root.as_str()):
            Result.failure as failure:
                failure.error.release()
            Result.success:
                pass
        root.release()
    var p = string.String.create()
    p = path_ops.join(root.as_str(), "boba.project.json")
    defer: p.release()
    write_file(p.as_str(), PROJECT_TEXT)
    var d = path_ops.join(root.as_str(), "schemas/demo.descriptor.json")
    defer: d.release()
    write_file(d.as_str(), DESCRIPTOR_TEXT)
    var s = path_ops.join(root.as_str(), "content/scenes/test.scene.json")
    defer: s.release()
    write_file(s.as_str(), SCENE_TEXT)
    match project.load_project(root.as_str()):
        Result.success as payload:
            var proj = payload.value
            defer: proj.release()
            expect_eq(proj.id.as_str(), "demo")
            expect_eq(proj.schema_fingerprint.len(), 64)
            expect_eq(proj.runner_fingerprint.len(), 64)
            expect(proj.inspection_blocked)
            match project.load_scene_documents(ref_of(proj)):
                Result.success as scenes_payload:
                    var scenes = scenes_payload.value
                    defer:
                        var index: ptr_uint = 0
                        while index < scenes.len():
                            let item = scenes.get(index) else:
                                break
                            unsafe: read(item).release()
                            index += 1
                        scenes.release()
                    expect_eq(scenes.len(), 1)
                    let first = scenes.get(0) else:
                        expect(false, "missing scene")
                        return
                    expect_eq(unsafe: read(first).id.as_str(), "scene.test")
                Result.failure as failure:
                    expect(false, failure.error.message.as_str())
                    failure.error.release()
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
