import std.fs as fs
import std.path as path_ops
import std.string as string

import boba.dev.compiler_reader as compiler_reader
import boba.dev.project as project_mod
import boba.dev.scenario as scenario_mod
import boba.dev.state as state_mod
import boba.dev.target as target_mod
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.world as world_mod

const DESCRIPTOR_TEXT: str = (
    "{\"format\":\"boba.descriptor.v1\",\"project\":\"cross\","
    "\"compiler\":{\"version\":\"0.41.0\",\"commit\":\"abc\",\"target\":\"linux\",\"inspection\":\"fallback-descriptor\"},"
    "\"generator\":{\"version\":\"1\"},\"components\":[{\"id\":\"demo.health\",\"name\":\"Health\","
    "\"fields\":[{\"id\":\"hp.current\",\"name\":\"current\",\"kind\":\"integer\",\"min\":0,\"max\":100,\"default\":50}]}]}"
)
const PROJECT_TEXT: str = (
    "{\"format\":\"boba.project.v1\",\"id\":\"cross\",\"name\":\"Cross\","
    "\"descriptor\":\"schemas/cross.descriptor.json\",\"analysis_entry\":\"src/cross/schema.mt\","
    "\"schema_module\":\"cross.schema\",\"adapter_module\":\"cross.generated_adapter\",\"metadata_source\":\"legacy-descriptor\","
    "\"content_roots\":[\"content\"],\"startup_scene\":\"scene.cross\","
    "\"runner\":{\"binary\":\"build/runner\",\"generated_adapter\":\"src/cross/generated_adapter.mt\",\"manifest\":\"generated/adapter_manifest.json\"}}"
)
const SCENE_TEXT: str = (
    "{\"format\":\"boba.scene.v1\",\"id\":\"scene.cross\",\"nodes\":["
    "{\"id\":\"hero\",\"parent\":null,\"name\":\"Hero\",\"enabled\":true,\"components\":["
    "{\"id\":\"vitals\",\"type\":\"demo.health\",\"fields\":{\"hp.current\":50}}]}]}"
)

function write_file(path: str, text_value: str) -> void:
    match fs.create_directories(path_ops.dirname(path)):
        Result.failure as failure:
            failure.error.release()
        Result.success:
            pass
    match fs.write_text(path, text_value):
        Result.failure as failure:
            failure.error.release()
        Result.success:
            pass

@[test]
function test_cross_package_project_world_and_snapshot() -> void:
    var digest = compiler_reader.parse_inspect_wire("{\"schema\":\"mtc.inspect.v1\",\"components\":[]}") else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    digest.release()
    var root = fs.create_temporary_directory_in_system_temp("boba_cross_") else as failure:
        expect(false, "temp dir failed")
        return
    defer:
        match fs.remove_tree(root.as_str()):
            Result.failure as failure:
                failure.error.release()
            Result.success:
                pass
        root.release()
    var p = path_ops.join(root.as_str(), "boba.project.json")
    defer: p.release()
    write_file(p.as_str(), PROJECT_TEXT)
    var d = path_ops.join(root.as_str(), "schemas/cross.descriptor.json")
    defer: d.release()
    write_file(d.as_str(), DESCRIPTOR_TEXT)
    var s = path_ops.join(root.as_str(), "content/scenes/cross.scene.json")
    defer: s.release()
    write_file(s.as_str(), SCENE_TEXT)
    var proj = project_mod.load_project(root.as_str()) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: proj.release()
    var scenes = project_mod.load_scene_documents(ref_of(proj)) else as failure:
        expect(false, failure.message.as_str())
        failure.release()
        return
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    let scene_entry = scenes.get(0) else:
        expect(false, "missing scene")
        return
    let loaded = unsafe: read(scene_entry)
    var w = world_mod.World.create(ptr_of(proj.schema))
    defer: w.release()
    match w.instantiate_scene(loaded.document):
        Result.success:
            pass
        Result.failure as failure:
            expect(false, failure.error.message.as_str())
            failure.error.release()
            return
    let hero = w.find_node("hero") else:
        expect(false, "missing hero")
        return
    expect_eq(w.get_int_field(hero, "demo.health", "hp.current"), Option[long].some(value = 50))
    var snap = w.snapshot()
    defer: snap.release()
    var snap_json = world_mod.snapshot_to_json(snap)
    defer: snap_json.release()
    var text = json.render_json(snap_json)
    defer: text.release()
    expect(text.as_str().contains_substring("\"hp.current\":50"))
    var canonical = target_mod.scene_canonical_hash(loaded.document)
    defer: canonical.release()
    expect_eq(canonical.len(), 64)
    var fp = scenario_mod.compute_target_fingerprint(ref_of(proj), canonical.as_str(), "", 0, "scenario-hash")
    defer: fp.release()
    expect_eq(fp.len(), 64)
    var st = state_mod.ProjectState.create()
    defer: st.release()
    expect_eq(st.revision.as_str(), "r1")
