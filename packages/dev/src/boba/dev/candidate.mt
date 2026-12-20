## Coherent committed snapshot plus draft overlay for candidate queries and
## edit-time validation. Loading happens once per request under the lock.

import std.string as string
import std.vec as vec

import boba.dev.changeset as changeset
import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.runner_client as runner_client
import boba.dev.scenario as scenario_mod
import boba.dev.project as project_mod
import boba.dev.resource_model as resource_model
import boba.dev.state as state_mod
import boba.dev.target as target_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public struct CandidateBase:
    scenes: vec.Vec[project_mod.LoadedScene]
    resources: vec.Vec[resource_model.LoadedResource]


extending CandidateBase:
    public editable function release() -> void:
        project_mod.release_loaded_scenes(ref_of(this.scenes))
        resource_model.release_loaded_resources(ref_of(this.resources))


public function load_candidate_base(
    project: ref[project_mod.Project],
) -> Result[CandidateBase, errors.RuntimeError]:
    var scenes = project_mod.load_scene_documents_authored(ref_of(project)) else as failure:
        return Result[CandidateBase, errors.RuntimeError].failure(error = failure)
    var resources = resource_model.load_resource_documents_authored(ref_of(project)) else as failure:
        project_mod.release_loaded_scenes(ref_of(scenes))
        return Result[CandidateBase, errors.RuntimeError].failure(error = failure)
    return Result[CandidateBase, errors.RuntimeError].success(value = CandidateBase(
        scenes = scenes,
        resources = resources,
    ))


public function build_candidate_scene_catalog(
    project: ref[project_mod.Project],
    base: ref[CandidateBase],
    draft: state_mod.Draft,
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    var catalog = composition.SceneCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < base.scenes.len():
        let cp = base.scenes.get(index) else:
            break
        let loaded = unsafe: read(cp)
        let draft_opt = target_mod.find_draft_document_index(draft, loaded.id.as_str())
        var source_doc: composition.AuthoredScene
        match draft_opt:
            Option.some as di:
                let dp = draft.documents.get(di.value) else:
                    return doc_util.fail[composition.SceneCatalog]("BOBA_INTERNAL", "draft document missing")
                source_doc = unsafe: read(dp).current_doc
            Option.none:
                source_doc = loaded.authored
        let added = composition.scene_catalog_add(
            ref_of(catalog), source_doc, ptr_of(project.schema),
        ) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    var dindex: ptr_uint = 0
    while dindex < draft.documents.len():
        let dp = draft.documents.get(dindex) else:
            break
        let ddoc = unsafe: read(dp)
        var exists_in_base = false
        var scan: ptr_uint = 0
        while scan < base.scenes.len():
            let sp = base.scenes.get(scan) else:
                break
            if unsafe: read(sp).id.as_str().equal(ddoc.scene_id.as_str()):
                exists_in_base = true
                break
            scan += 1
        if not exists_in_base:
            let added = composition.scene_catalog_add(
                ref_of(catalog), ddoc.current_doc, ptr_of(project.schema),
            ) else as failure:
                return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
            let _ = added
        dindex += 1
    completed = true
    return Result[composition.SceneCatalog, errors.RuntimeError].success(value = catalog)


public function build_candidate_resource_catalog(
    project: ref[project_mod.Project],
    base: ref[CandidateBase],
    draft: state_mod.Draft,
) -> Result[resource_mod.ResourceCatalog, errors.RuntimeError]:
    var catalog = resource_mod.ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < base.resources.len():
        let cp = base.resources.get(index) else:
            break
        let loaded = unsafe: read(cp)
        let draft_opt = resource_model.find_draft_resource_index(draft, loaded.id.as_str())
        var source_doc: resource_mod.AuthoredResource
        match draft_opt:
            Option.some as di:
                let dp = draft.resources.get(di.value) else:
                    return doc_util.fail[resource_mod.ResourceCatalog]("BOBA_INTERNAL", "draft resource missing")
                source_doc = unsafe: read(dp).current_doc
            Option.none:
                source_doc = loaded.authored
        let added = resource_mod.resource_catalog_add(
            ref_of(catalog), source_doc, ptr_of(project.schema), loaded.rel_path.as_str(),
        ) else as failure:
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    var dindex: ptr_uint = 0
    while dindex < draft.resources.len():
        let dp = draft.resources.get(dindex) else:
            break
        let dres = unsafe: read(dp)
        var exists = false
        var scan: ptr_uint = 0
        while scan < base.resources.len():
            let sp = base.resources.get(scan) else:
                break
            if unsafe: read(sp).id.as_str().equal(dres.resource_id.as_str()):
                exists = true
                break
            scan += 1
        if not exists:
            let added = resource_mod.resource_catalog_add(
                ref_of(catalog), dres.current_doc, ptr_of(project.schema), dres.path.as_str(),
            ) else as failure:
                return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
            let _ = added
        dindex += 1
    let valid = resource_mod.validate_resource_catalog(
        ptr_of(catalog), ptr_of(project.schema),
    ) else as failure:
        return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
    let _ = valid
    completed = true
    return Result[resource_mod.ResourceCatalog, errors.RuntimeError].success(value = catalog)


public function scenario_identity(project: ref[project_mod.Project]) -> Result[string.String, errors.RuntimeError]:
    var scenarios = scenario_mod.load_scenarios(ref_of(project)) else as failure:
        return Result[string.String, errors.RuntimeError].failure(error = failure)
    defer: scenario_mod.release_loaded_scenarios(ref_of(scenarios))
    var keys = vec.Vec[string.String].create()
    defer:
        var ri: ptr_uint = 0
        while ri < keys.len():
            let kp = keys.get(ri) else:
                break
            unsafe: read(kp).release()
            ri += 1
        keys.release()
    var index: ptr_uint = 0
    while index < scenarios.len():
        let sp = scenarios.get(index) else:
            break
        let item = unsafe: read(sp)
        var key = string.String.create()
        key.append(item.rel_path.as_str())
        key.push_byte(124)
        key.append(item.content_hash.as_str())
        keys.push(key)
        index += 1
    # deterministic insertion sort
    var i: ptr_uint = 1
    while i < keys.len():
        let cur_ptr = keys.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        var j = i
        while j > 0:
            let prev_ptr = keys.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.as_str().compare(cur.as_str()) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = keys.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    var combined = string.String.create()
    defer: combined.release()
    index = 0
    while index < keys.len():
        let kp = keys.get(index) else:
            break
        combined.append(unsafe: read(kp).as_str())
        combined.push_byte(10)
        index += 1
    return Result[string.String, errors.RuntimeError].success(value = io_util.sha256_text(combined.as_str()))


function find_scene_base_index(base: ref[CandidateBase], rel_path: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < base.scenes.len():
        let sp = base.scenes.get(index) else:
            break
        if unsafe: read(sp).rel_path.as_str().equal(rel_path):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function find_resource_base_index(base: ref[CandidateBase], rel_path: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < base.resources.len():
        let rp = base.resources.get(index) else:
            break
        if unsafe: read(rp).rel_path.as_str().equal(rel_path):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function candidate_abs_path(project: ref[project_mod.Project], rel_path: str) -> string.String:
    var result = string.String.create()
    result.append(project.root.as_str())
    result.push_byte(47)
    result.append(rel_path)
    return result


public function apply_changes_to_base(
    project: ref[project_mod.Project],
    base: ref[CandidateBase],
    changes: vec.Vec[changeset.ChangeEntry],
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < changes.len():
        let cp = changes.get(index) else:
            break
        let change = unsafe: read(cp)
        if change.doc_kind.as_str().equal("scene"):
            let found_opt = find_scene_base_index(ref_of(base), change.path.as_str())
            var found_index: ptr_uint = 0
            var found = false
            match found_opt:
                Option.some as fi:
                    found = true
                    found_index = fi.value
                Option.none:
                    pass
            if change.exists_before:
                if not found:
                    var msg = string.String.create()
                    msg.append("scene file '")
                    msg.append(change.path.as_str())
                    msg.append("' is missing")
                    return doc_util.fail[bool]("BOBA_CONFLICT", msg.as_str())
                let existing_ptr = base.scenes.get(found_index) else:
                    return doc_util.fail[bool]("BOBA_INTERNAL", "scene base missing")
                let existing = unsafe: read(existing_ptr)
                if not existing.content_hash.as_str().equal(change.before_hash.as_str()):
                    var msg = string.String.create()
                    msg.append("scene file '")
                    msg.append(change.path.as_str())
                    msg.append("' changed outside Boba")
                    return doc_util.fail[bool]("BOBA_CONFLICT", msg.as_str())
                if not change.exists_after:
                    let removed = base.scenes.remove(found_index)
                    match removed:
                        Option.some as payload:
                            var item = payload.value
                            item.release()
                        Option.none:
                            pass
                else:
                    var root = json.parse_json(change.after_text.as_str()) else as failure:
                        failure.release()
                        return doc_util.fail[bool]("BOBA_JSON_SYNTAX", "target scene document is not valid JSON")
                    defer: root.release()
                    var authored = composition.parse_scene_document_authored(
                        ptr_of(root), ptr_of(project.schema),
                    ) else as failure:
                        return Result[bool, errors.RuntimeError].failure(error = failure)
                    var hash = io_util.sha256_text(change.after_text.as_str())
                    defer: hash.release()
                    if not hash.as_str().equal(change.after_hash.as_str()):
                        authored.release()
                        return doc_util.fail[bool]("BOBA_CONFLICT", "target scene payload hash mismatch")
                    let replace_ptr = base.scenes.get(found_index) else:
                        authored.release()
                        return doc_util.fail[bool]("BOBA_INTERNAL", "scene base missing")
                    let old_item = unsafe: read(replace_ptr)
                    let old_id = string.String.from_str(old_item.id.as_str())
                    let old_rel = string.String.from_str(old_item.rel_path.as_str())
                    var new_abs = candidate_abs_path(ref_of(project), change.path.as_str())
                    unsafe:
                        read(replace_ptr).release()
                        read(replace_ptr) = project_mod.LoadedScene(
                            id = old_id,
                            rel_path = old_rel,
                            abs_path = new_abs,
                            content_hash = string.String.from_str(hash.as_str()),
                            authored = authored,
                            document = scene_mod.SceneSpec.create(),
                        )
            else:
                if found:
                    return doc_util.fail[bool]("BOBA_CONFLICT", "new scene destination already exists in candidate")
                if change.exists_after:
                    var root = json.parse_json(change.after_text.as_str()) else as failure:
                        failure.release()
                        return doc_util.fail[bool]("BOBA_JSON_SYNTAX", "new scene document is not valid JSON")
                    defer: root.release()
                    var authored = composition.parse_scene_document_authored(
                        ptr_of(root), ptr_of(project.schema),
                    ) else as failure:
                        return Result[bool, errors.RuntimeError].failure(error = failure)
                    var hash = io_util.sha256_text(change.after_text.as_str())
                    defer: hash.release()
                    if not hash.as_str().equal(change.after_hash.as_str()):
                        authored.release()
                        return doc_util.fail[bool]("BOBA_CONFLICT", "new scene payload hash mismatch")
                    var new_id = string.String.from_str(authored.id.as_str())
                    base.scenes.push(project_mod.LoadedScene(
                        id = new_id,
                        rel_path = string.String.from_str(change.path.as_str()),
                        abs_path = candidate_abs_path(ref_of(project), change.path.as_str()),
                        content_hash = string.String.from_str(hash.as_str()),
                        authored = authored,
                        document = scene_mod.SceneSpec.create(),
                    ))
        else:
            let found_opt = find_resource_base_index(ref_of(base), change.path.as_str())
            var found_index_r: ptr_uint = 0
            var found_r = false
            match found_opt:
                Option.some as fi:
                    found_r = true
                    found_index_r = fi.value
                Option.none:
                    pass
            if change.exists_before:
                if not found_r:
                    var msg = string.String.create()
                    msg.append("resource file '")
                    msg.append(change.path.as_str())
                    msg.append("' is missing")
                    return doc_util.fail[bool]("BOBA_CONFLICT", msg.as_str())
                let existing_ptr = base.resources.get(found_index_r) else:
                    return doc_util.fail[bool]("BOBA_INTERNAL", "resource base missing")
                let existing = unsafe: read(existing_ptr)
                if not existing.content_hash.as_str().equal(change.before_hash.as_str()):
                    var msg = string.String.create()
                    msg.append("resource file '")
                    msg.append(change.path.as_str())
                    msg.append("' changed outside Boba")
                    return doc_util.fail[bool]("BOBA_CONFLICT", msg.as_str())
                if not change.exists_after:
                    let removed = base.resources.remove(found_index_r)
                    match removed:
                        Option.some as payload:
                            var item = payload.value
                            item.release()
                        Option.none:
                            pass
                else:
                    var root = json.parse_json(change.after_text.as_str()) else as failure:
                        failure.release()
                        return doc_util.fail[bool]("BOBA_JSON_SYNTAX", "target resource document is not valid JSON")
                    defer: root.release()
                    var authored = resource_mod.parse_resource_document_authored(
                        ptr_of(root), ptr_of(project.schema),
                    ) else as failure:
                        return Result[bool, errors.RuntimeError].failure(error = failure)
                    var hash = io_util.sha256_text(change.after_text.as_str())
                    defer: hash.release()
                    if not hash.as_str().equal(change.after_hash.as_str()):
                        authored.release()
                        return doc_util.fail[bool]("BOBA_CONFLICT", "target resource payload hash mismatch")
                    let replace_ptr = base.resources.get(found_index_r) else:
                        authored.release()
                        return doc_util.fail[bool]("BOBA_INTERNAL", "resource base missing")
                    let old_item = unsafe: read(replace_ptr)
                    let old_rel = string.String.from_str(old_item.rel_path.as_str())
                    unsafe:
                        read(replace_ptr).release()
                        read(replace_ptr) = resource_model.LoadedResource(
                            id = string.String.from_str(authored.id.as_str()),
                            rel_path = old_rel,
                            abs_path = candidate_abs_path(ref_of(project), change.path.as_str()),
                            content_hash = string.String.from_str(hash.as_str()),
                            authored = authored,
                        )
            else:
                if found_r:
                    return doc_util.fail[bool]("BOBA_CONFLICT", "new resource destination already exists in candidate")
                if change.exists_after:
                    var root = json.parse_json(change.after_text.as_str()) else as failure:
                        failure.release()
                        return doc_util.fail[bool]("BOBA_JSON_SYNTAX", "new resource document is not valid JSON")
                    defer: root.release()
                    var authored = resource_mod.parse_resource_document_authored(
                        ptr_of(root), ptr_of(project.schema),
                    ) else as failure:
                        return Result[bool, errors.RuntimeError].failure(error = failure)
                    var hash = io_util.sha256_text(change.after_text.as_str())
                    defer: hash.release()
                    if not hash.as_str().equal(change.after_hash.as_str()):
                        authored.release()
                        return doc_util.fail[bool]("BOBA_CONFLICT", "new resource payload hash mismatch")
                    base.resources.push(resource_model.LoadedResource(
                        id = string.String.from_str(authored.id.as_str()),
                        rel_path = string.String.from_str(change.path.as_str()),
                        abs_path = candidate_abs_path(ref_of(project), change.path.as_str()),
                        content_hash = string.String.from_str(hash.as_str()),
                        authored = authored,
                    ))
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function build_base_scene_catalog(
    project: ref[project_mod.Project],
    base: ref[CandidateBase],
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    var catalog = composition.SceneCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < base.scenes.len():
        let sp = base.scenes.get(index) else:
            break
        let loaded = unsafe: read(sp)
        let added = composition.scene_catalog_add(
            ref_of(catalog), loaded.authored, ptr_of(project.schema),
        ) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    completed = true
    return Result[composition.SceneCatalog, errors.RuntimeError].success(value = catalog)


function build_base_resource_catalog(
    project: ref[project_mod.Project],
    base: ref[CandidateBase],
) -> Result[resource_mod.ResourceCatalog, errors.RuntimeError]:
    var catalog = resource_mod.ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < base.resources.len():
        let rp = base.resources.get(index) else:
            break
        let loaded = unsafe: read(rp)
        let added = resource_mod.resource_catalog_add(
            ref_of(catalog), loaded.authored, ptr_of(project.schema), loaded.rel_path.as_str(),
        ) else as failure:
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    let valid = resource_mod.validate_resource_catalog(
        ptr_of(catalog), ptr_of(project.schema),
    ) else as failure:
        return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
    let _ = valid
    completed = true
    return Result[resource_mod.ResourceCatalog, errors.RuntimeError].success(value = catalog)


function schema_has_custom_validation(project: ref[project_mod.Project]) -> bool:
    var index: ptr_uint = 0
    while index < project.schema.components.len():
        let cp = project.schema.components.get(index) else:
            break
        if unsafe: read(cp).custom_validation:
            return true
        index += 1
    return false


function is_playable(project: ref[project_mod.Project], scene_id: str) -> bool:
    if project.playable_scenes.len() == 0:
        return true
    var index: ptr_uint = 0
    while index < project.playable_scenes.len():
        let sp = project.playable_scenes.get(index) else:
            break
        if unsafe: read(sp).as_str().equal(scene_id):
            return true
        index += 1
    return false


function push_candidate_diag(
    diagnostics: ref[json.JsonValue],
    code: str,
    message: str,
    root_id: str,
) -> void:
    var diag = json.make_object()
    diag.set_string("code", code)
    diag.set_string("message", message)
    if root_id.len > 0:
        diag.set_string("root", root_id)
    diagnostics.push(diag)


function parse_json_safe(text_value: str) -> Result[json.JsonValue, errors.RuntimeError]:
    var parsed = json.parse_json(text_value) else as failure:
        var code = string.String.from_str(failure.code.as_str())
        var msg = string.String.from_str(failure.message.as_str())
        failure.release()
        return Result[json.JsonValue, errors.RuntimeError].failure(error = errors.RuntimeError(code = code, message = msg))
    return Result[json.JsonValue, errors.RuntimeError].success(value = parsed)


public function validate_base_candidate(
    project: ref[project_mod.Project],
    base: ref[CandidateBase],
    diagnostics: ref[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    var resource_catalog = build_base_resource_catalog(ref_of(project), ref_of(base))
    var resource_ready = false
    var resources = resource_mod.ResourceCatalog.create()
    defer: resources.release()
    match resource_catalog:
        Result.success as payload:
            resources.release()
            resources = payload.value
            resource_ready = true
        Result.failure as failure:
            var err = failure.error
            var code = string.String.from_str(err.code.as_str())
            var msg = string.String.from_str(err.message.as_str())
            err.release()
            push_candidate_diag(ref_of(diagnostics), code.as_str(), msg.as_str(), "")
            code.release()
            msg.release()
    var scene_catalog = build_base_scene_catalog(ref_of(project), ref_of(base)) else as failure:
        var err = failure
        var code = string.String.from_str(err.code.as_str())
        var msg = string.String.from_str(err.message.as_str())
        err.release()
        push_candidate_diag(ref_of(diagnostics), code.as_str(), msg.as_str(), "")
        code.release()
        msg.release()
        return Result[bool, errors.RuntimeError].success(value = false)
    defer: scene_catalog.release()
    var resource_snapshot = json.make_null()
    var resource_fp = string.String.create()
    defer: resource_snapshot.release()
    defer: resource_fp.release()
    var snapshot_ready = false
    if resource_ready:
        var snap_res = resource_mod.resource_snapshot_to_json(ptr_of(resources), ptr_of(project.schema))
        match snap_res:
            Result.success as payload:
                resource_snapshot.release()
                resource_snapshot = payload.value
                var fp = resource_mod.resource_snapshot_fingerprint(ptr_of(resource_snapshot))
                resource_fp.release()
                resource_fp = fp
                snapshot_ready = true
            Result.failure as failure:
                var err = failure.error
                var code = string.String.from_str(err.code.as_str())
                var msg = string.String.from_str(err.message.as_str())
                err.release()
                push_candidate_diag(ref_of(diagnostics), code.as_str(), msg.as_str(), "")
                code.release()
                msg.release()
    var runner_required = schema_has_custom_validation(ref_of(project))
    var catalog_ref = unsafe: read(ptr_of(scene_catalog))
    var sindex: ptr_uint = 0
    while sindex < catalog_ref.entries.len():
        let ep = catalog_ref.entries.get(sindex) else:
            break
        let entry = unsafe: read(ep)
        var resolved = composition.resolve_scene_catalog(
            ptr_of(scene_catalog), entry.id.as_str(), ptr_of(project.schema),
        )
        match resolved:
            Result.success as rp:
                if resource_ready:
                    var refs = resource_mod.validate_scene_resource_references(
                        rp.value.scene, ptr_of(resources), ptr_of(project.schema),
                    )
                    match refs:
                        Result.success:
                            pass
                        Result.failure as rf:
                            var err = rf.error
                            var code = string.String.from_str(err.code.as_str())
                            var msg = string.String.from_str(err.message.as_str())
                            err.release()
                            push_candidate_diag(ref_of(diagnostics), code.as_str(), msg.as_str(), entry.id.as_str())
                            code.release()
                            msg.release()
                if runner_required and is_playable(ref_of(project), entry.id.as_str()):
                    var scene_root = scene_mod.scene_to_json(rp.value.scene)
                    defer: scene_root.release()
                    var rendered = json.render_json(scene_root)
                    defer: rendered.release()
                    var scene_ok = true
                    var parsed_scene_res = parse_json_safe(rendered.as_str())
                    match parsed_scene_res:
                        Result.success as pp:
                            var parsed_doc = scene_mod.parse_scene_document(
                                ptr_of(pp.value), ptr_of(project.schema),
                            )
                            match parsed_doc:
                                Result.success as parsed_val:
                                    parsed_val.value.release()
                                Result.failure as pd_fail:
                                    var err = pd_fail.error
                                    var code = string.String.from_str(err.code.as_str())
                                    var msg = string.String.from_str(err.message.as_str())
                                    err.release()
                                    push_candidate_diag(ref_of(diagnostics), code.as_str(), msg.as_str(), entry.id.as_str())
                                    code.release()
                                    msg.release()
                                    scene_ok = false
                            pp.value.release()
                        Result.failure as parse_fail:
                            var perr = parse_fail.error
                            var pcode = string.String.from_str(perr.code.as_str())
                            var pmsg = string.String.from_str(perr.message.as_str())
                            perr.release()
                            push_candidate_diag(ref_of(diagnostics), pcode.as_str(), pmsg.as_str(), entry.id.as_str())
                            pcode.release()
                            pmsg.release()
                            scene_ok = false
                    if scene_ok:
                        var request = scenario_mod.make_validate_request(
                            ref_of(project), ptr_of(scene_root),
                            ptr_of(resource_snapshot), resource_fp.as_str(),
                        )
                        var response = runner_client.invoke_runner(ref_of(project), request) else as failure:
                            rp.value.release()
                            return Result[bool, errors.RuntimeError].failure(error = failure)
                        defer: response.release()
                        var valid = true
                        match unsafe: read(ptr_of(response)).get_bool("valid"):
                            Option.some as vv:
                                valid = vv.value
                            Option.none:
                                pass
                        let resp_diags = unsafe: read(ptr_of(response)).get_array("diagnostics")
                        match resp_diags:
                            Option.some as arr_payload:
                                var arr = arr_payload.value
                                var di: ptr_uint = 0
                                while di < unsafe: read(arr).array_len():
                                    let dp = unsafe: read(arr).array_get(di) else:
                                        break
                                    let diag_item = unsafe: read(dp).clone()
                                    var diag_obj = diag_item
                                    unsafe: read(ptr_of(diag_obj)).set_string("root", entry.id.as_str())
                                    diagnostics.push(diag_obj)
                                    di += 1
                                if unsafe: read(arr).array_len() > 0:
                                    valid = false
                            Option.none:
                                pass
                        if not valid and diagnostics.array_len() == 0:
                            push_candidate_diag(ref_of(diagnostics), "BOBA_INVARIANT", "candidate playable root failed runtime validation", entry.id.as_str())
                rp.value.release()
            Result.failure as rf:
                var err = rf.error
                var code = string.String.from_str(err.code.as_str())
                var msg = string.String.from_str(err.message.as_str())
                err.release()
                push_candidate_diag(ref_of(diagnostics), code.as_str(), msg.as_str(), entry.id.as_str())
                code.release()
                msg.release()
        sindex += 1
    return Result[bool, errors.RuntimeError].success(value = diagnostics.array_len() == 0)


public function invert_changes(
    entries: vec.Vec[changeset.ChangeEntry],
) -> vec.Vec[changeset.ChangeEntry]:
    var result = vec.Vec[changeset.ChangeEntry].create()
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let orig = unsafe: read(ep)
        result.push(changeset.ChangeEntry(
            path = string.String.from_str(orig.path.as_str()),
            doc_kind = string.String.from_str(orig.doc_kind.as_str()),
            stable_id = string.String.from_str(orig.stable_id.as_str()),
            exists_before = orig.exists_after,
            exists_after = orig.exists_before,
            before_hash = string.String.from_str(orig.after_hash.as_str()),
            after_hash = string.String.from_str(orig.before_hash.as_str()),
            before_text = string.String.from_str(orig.after_text.as_str()),
            after_text = string.String.from_str(orig.before_text.as_str()),
        ))
        index += 1
    return result
