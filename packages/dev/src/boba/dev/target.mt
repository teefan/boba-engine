## Resolve a scene from the committed project or an open draft.

import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.state as state_mod
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod


public struct TargetScene:
    scene_id: string.String
    rel_path: string.String
    document: scene_mod.SceneSpec
    canonical_hash: string.String
    is_draft: bool
    draft_transaction: string.String
    draft_version: long
    revision: string.String


extending TargetScene:
    public editable function release() -> void:
        this.scene_id.release()
        this.rel_path.release()
        this.document.release()
        this.canonical_hash.release()
        this.draft_transaction.release()
        this.revision.release()


public function scene_canonical_hash(document: scene_mod.SceneSpec) -> string.String:
    var root = scene_mod.scene_to_json(document)
    defer: root.release()
    var rendered = json.render_json(root)
    defer: rendered.release()
    return io_util.sha256_text(rendered.as_str())


public function load_target_scene(
    project: ref[project_mod.Project],
    scene_id: str,
    transaction: str,
    has_transaction: bool,
) -> Result[TargetScene, errors.RuntimeError]:
    var chosen_scene = string.String.create()
    if scene_id.len > 0:
        chosen_scene.append(scene_id)
    else:
        chosen_scene.append(project.startup_scene.as_str())
    var completed = false
    defer:
        if not completed:
            chosen_scene.release()
    if has_transaction:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            chosen_scene.release()
            return Result[TargetScene, errors.RuntimeError].failure(error = failure)
        defer: drafts.release()
        let draft_index = drafts.find_draft(transaction) else:
            chosen_scene.release()
            return doc_util.fail[TargetScene]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        let draft_ptr = drafts.drafts.get(draft_index) else:
            chosen_scene.release()
            return doc_util.fail[TargetScene]("BOBA_INTERNAL", "draft index missing")
        let draft = unsafe: read(draft_ptr)
        if not draft.base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()):
            chosen_scene.release()
            return doc_util.fail[TargetScene]("BOBA_STALE_SCHEMA", "draft schema no longer matches the project")
        if not draft.base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
            chosen_scene.release()
            return doc_util.fail[TargetScene]("BOBA_RUNNER_MISMATCH", "draft runner binding changed; regenerate and rebuild")
        var didx: ptr_uint = 0
        while didx < draft.documents.len():
            let doc_ptr = draft.documents.get(didx) else:
                break
            let draft_doc = unsafe: read(doc_ptr)
            if draft_doc.scene_id.as_str().equal(chosen_scene.as_str()):
                var cloned = state_mod.clone_scene_document(draft_doc.current_doc, ptr_of(project.schema)) else as failure:
                    chosen_scene.release()
                    return Result[TargetScene, errors.RuntimeError].failure(error = failure)
                var hash_value = scene_canonical_hash(cloned)
                completed = true
                return Result[TargetScene, errors.RuntimeError].success(value = TargetScene(
                    scene_id = chosen_scene,
                    rel_path = string.String.from_str(draft_doc.path.as_str()),
                    document = cloned,
                    canonical_hash = hash_value,
                    is_draft = true,
                    draft_transaction = string.String.from_str(draft.id.as_str()),
                    draft_version = draft.version,
                    revision = string.String.from_str(draft.base_revision.as_str()),
                ))
            didx += 1
        chosen_scene.release()
        return doc_util.fail[TargetScene]("BOBA_MISSING_TARGET", "scene is not present in the draft")
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    let scene_index = project_mod.find_loaded_scene(scenes, chosen_scene.as_str()) else:
        chosen_scene.release()
        return doc_util.fail[TargetScene]("BOBA_MISSING_TARGET", "scene document not found")
    let loaded_ptr = scenes.get(scene_index) else:
        chosen_scene.release()
        return doc_util.fail[TargetScene]("BOBA_INTERNAL", "scene index missing")
    let loaded = unsafe: read(loaded_ptr)
    var cloned = state_mod.clone_scene_document(loaded.document, ptr_of(project.schema)) else as failure:
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        cloned.release()
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var hash_value = scene_canonical_hash(cloned)
    completed = true
    return Result[TargetScene, errors.RuntimeError].success(value = TargetScene(
        scene_id = chosen_scene,
        rel_path = string.String.from_str(loaded.rel_path.as_str()),
        document = cloned,
        canonical_hash = hash_value,
        is_draft = false,
        draft_transaction = string.String.create(),
        draft_version = 0,
        revision = string.String.from_str(st.revision.as_str()),
    ))
