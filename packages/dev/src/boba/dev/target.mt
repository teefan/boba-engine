## Resolve a scene from the committed project or an open draft.

import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.resource_model as resource_model
import boba.dev.state as state_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.scene as scene_mod


public struct TargetScene:
    scene_id: string.String
    rel_path: string.String
    authored: composition.AuthoredScene
    resolved: composition.ResolvedScene
    canonical_hash: string.String
    is_draft: bool
    draft_transaction: string.String
    draft_version: long
    revision: string.String
    resource_snapshot: json.JsonValue
    resource_fingerprint: string.String


extending TargetScene:
    public editable function release() -> void:
        this.scene_id.release()
        this.rel_path.release()
        this.authored.release()
        this.resolved.release()
        this.canonical_hash.release()
        this.draft_transaction.release()
        this.revision.release()
        this.resource_snapshot.release()
        this.resource_fingerprint.release()


public function scene_canonical_hash(document: scene_mod.SceneSpec) -> string.String:
    var root = scene_mod.scene_to_json(document)
    defer: root.release()
    var rendered = json.render_json(root)
    defer: rendered.release()
    return io_util.sha256_text(rendered.as_str())


function validate_scene_refs_with_snapshot(
    project: ref[project_mod.Project],
    snapshot: json.JsonValue,
    scene: scene_mod.SceneSpec,
) -> Result[bool, errors.RuntimeError]:
    var resources = resource_mod.resource_catalog_from_snapshot(
        ptr_of(snapshot), ptr_of(project.schema),
    ) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: resources.release()
    return resource_mod.validate_scene_resource_references(
        scene, ptr_of(resources), ptr_of(project.schema),
    )


public function find_draft_document_index(draft: state_mod.Draft, scene_id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        if unsafe: read(dp).scene_id.as_str().equal(scene_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function build_committed_catalog(
    project: ref[project_mod.Project],
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    var scenes = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    var catalog = composition.SceneCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < scenes.len():
        let sp = scenes.get(index) else:
            break
        let loaded = unsafe: read(sp)
        var added = composition.scene_catalog_add(
            ref_of(catalog), loaded.authored, ptr_of(project.schema),
        ) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    completed = true
    return Result[composition.SceneCatalog, errors.RuntimeError].success(value = catalog)


public function build_committed_catalog_authored(
    project: ref[project_mod.Project],
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    var scenes = project_mod.load_scene_documents_authored(ref_of(project)) else as failure:
        return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(scenes))
    var catalog = composition.SceneCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < scenes.len():
        let sp = scenes.get(index) else:
            break
        let loaded = unsafe: read(sp)
        var added = composition.scene_catalog_add(
            ref_of(catalog), loaded.authored, ptr_of(project.schema),
        ) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    completed = true
    return Result[composition.SceneCatalog, errors.RuntimeError].success(value = catalog)


public function build_draft_catalog(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    var committed = project_mod.load_scene_documents(ref_of(project)) else as failure:
        return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
    defer: project_mod.release_loaded_scenes(ref_of(committed))
    var catalog = composition.SceneCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var cindex: ptr_uint = 0
    while cindex < committed.len():
        let cp = committed.get(cindex) else:
            break
        let loaded = unsafe: read(cp)
        let draft_opt = find_draft_document_index(draft, loaded.id.as_str())
        var source_doc: composition.AuthoredScene
        match draft_opt:
            Option.some as di:
                let dp = draft.documents.get(di.value) else:
                    return doc_util.fail[composition.SceneCatalog]("BOBA_INTERNAL", "draft document missing")
                source_doc = unsafe: read(dp).current_doc
            Option.none:
                source_doc = loaded.authored
        var added = composition.scene_catalog_add(
            ref_of(catalog), source_doc, ptr_of(project.schema),
        ) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        cindex += 1
    var dindex: ptr_uint = 0
    while dindex < draft.documents.len():
        let dp = draft.documents.get(dindex) else:
            break
        let ddoc = unsafe: read(dp)
        var exists_in_committed = false
        var scan: ptr_uint = 0
        while scan < committed.len():
            let sp = committed.get(scan) else:
                break
            if unsafe: read(sp).id.as_str().equal(ddoc.scene_id.as_str()):
                exists_in_committed = true
                break
            scan += 1
        if not exists_in_committed:
            var added = composition.scene_catalog_add(
                ref_of(catalog), ddoc.current_doc, ptr_of(project.schema),
            ) else as failure:
                return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
            let _ = added
        dindex += 1
    completed = true
    return Result[composition.SceneCatalog, errors.RuntimeError].success(value = catalog)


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
        let doc_index_opt = find_draft_document_index(draft, chosen_scene.as_str())
        let doc_index = doc_index_opt else:
            chosen_scene.release()
            return doc_util.fail[TargetScene]("BOBA_MISSING_TARGET", "scene is not present in the draft")
        let draft_doc_ptr = draft.documents.get(doc_index) else:
            chosen_scene.release()
            return doc_util.fail[TargetScene]("BOBA_INTERNAL", "draft document missing")
        let draft_doc = unsafe: read(draft_doc_ptr)
        var catalog = build_draft_catalog(ref_of(project), draft) else as failure:
            chosen_scene.release()
            return Result[TargetScene, errors.RuntimeError].failure(error = failure)
        defer: catalog.release()
        var resolved = composition.resolve_scene_catalog(
            ptr_of(catalog), chosen_scene.as_str(), ptr_of(project.schema),
        ) else as failure:
            chosen_scene.release()
            return Result[TargetScene, errors.RuntimeError].failure(error = failure)
        var authored = composition.clone_scene_document_authored(
            draft_doc.current_doc, ptr_of(project.schema),
        ) else as failure:
            resolved.release()
            chosen_scene.release()
            return Result[TargetScene, errors.RuntimeError].failure(error = failure)
        var hash_value = scene_canonical_hash(resolved.scene)
        var resource_snapshot = resource_model.build_resource_snapshot(
            ref_of(project), true, draft.id.as_str(),
        ) else as failure:
            hash_value.release()
            authored.release()
            resolved.release()
            chosen_scene.release()
            return Result[TargetScene, errors.RuntimeError].failure(error = failure)
        let refs_ok = validate_scene_refs_with_snapshot(ref_of(project), resource_snapshot, resolved.scene) else as failure:
            resource_snapshot.release()
            hash_value.release()
            authored.release()
            resolved.release()
            chosen_scene.release()
            return Result[TargetScene, errors.RuntimeError].failure(error = failure)
        let _ = refs_ok
        var resource_fingerprint = resource_mod.resource_snapshot_fingerprint(ptr_of(resource_snapshot))
        completed = true
        return Result[TargetScene, errors.RuntimeError].success(value = TargetScene(
            scene_id = chosen_scene,
            rel_path = string.String.from_str(draft_doc.path.as_str()),
            authored = authored,
            resolved = resolved,
            canonical_hash = hash_value,
            is_draft = true,
            draft_transaction = string.String.from_str(draft.id.as_str()),
            draft_version = draft.version,
            revision = string.String.from_str(draft.base_revision.as_str()),
            resource_snapshot = resource_snapshot,
            resource_fingerprint = resource_fingerprint,
        ))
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
    var catalog = composition.SceneCatalog.create()
    defer: catalog.release()
    var cindex: ptr_uint = 0
    while cindex < scenes.len():
        let sp = scenes.get(cindex) else:
            break
        var added = composition.scene_catalog_add(
            ref_of(catalog), unsafe: read(sp).authored, ptr_of(project.schema),
        ) else as failure:
            chosen_scene.release()
            return Result[TargetScene, errors.RuntimeError].failure(error = failure)
        let _ = added
        cindex += 1
    var resolved = composition.resolve_scene_catalog(
        ptr_of(catalog), chosen_scene.as_str(), ptr_of(project.schema),
    ) else as failure:
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    var authored = state_mod.clone_document_authored(loaded.authored, ptr_of(project.schema)) else as failure:
        resolved.release()
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        authored.release()
        resolved.release()
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var hash_value = scene_canonical_hash(resolved.scene)
    var resource_snapshot = resource_model.build_resource_snapshot(
        ref_of(project), false, "",
    ) else as failure:
        hash_value.release()
        authored.release()
        resolved.release()
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    let refs_ok = validate_scene_refs_with_snapshot(ref_of(project), resource_snapshot, resolved.scene) else as failure:
        resource_snapshot.release()
        hash_value.release()
        authored.release()
        resolved.release()
        chosen_scene.release()
        return Result[TargetScene, errors.RuntimeError].failure(error = failure)
    let _ = refs_ok
    var resource_fingerprint = resource_mod.resource_snapshot_fingerprint(ptr_of(resource_snapshot))
    completed = true
    return Result[TargetScene, errors.RuntimeError].success(value = TargetScene(
        scene_id = chosen_scene,
        rel_path = string.String.from_str(loaded.rel_path.as_str()),
        authored = authored,
        resolved = resolved,
        canonical_hash = hash_value,
        is_draft = false,
        draft_transaction = string.String.create(),
        draft_version = 0,
        revision = string.String.from_str(st.revision.as_str()),
        resource_snapshot = resource_snapshot,
        resource_fingerprint = resource_fingerprint,
    ))
