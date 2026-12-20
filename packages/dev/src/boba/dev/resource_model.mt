## Resource document loading, committed/draft catalog generations,
## validation helpers, source/effective diff helpers and snapshot evidence.

import std.fs as fs
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.state as state_mod
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public struct LoadedResource:
    id: string.String
    rel_path: string.String
    abs_path: string.String
    content_hash: string.String
    authored: resource_mod.AuthoredResource


public struct ResourceSourceChange:
    document_path: string.String
    resource_id: string.String
    kind: string.String
    type_id: string.String
    field: string.String
    before: json.JsonValue
    after: json.JsonValue


extending LoadedResource:
    public editable function release() -> void:
        this.id.release()
        this.rel_path.release()
        this.abs_path.release()
        this.content_hash.release()
        this.authored.release()


extending ResourceSourceChange:
    public editable function release() -> void:
        this.document_path.release()
        this.resource_id.release()
        this.kind.release()
        this.type_id.release()
        this.field.release()
        this.before.release()
        this.after.release()


public function release_loaded_resources(items: ref[vec.Vec[LoadedResource]]) -> void:
    var index: ptr_uint = 0
    while index < items.len():
        let item = items.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    items.release()


public function release_resource_source_changes(items: ref[vec.Vec[ResourceSourceChange]]) -> void:
    var index: ptr_uint = 0
    while index < items.len():
        let item = items.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    items.release()


function context_resource_error(failure: errors.RuntimeError, rel_path: str) -> errors.RuntimeError:
    var owned = failure
    var message = string.String.create()
    message.append(rel_path)
    message.append(": ")
    message.append(owned.message.as_str())
    owned.message.release()
    return errors.RuntimeError(code = owned.code, message = message)


function context_resource_json_error(failure: json.JsonError, rel_path: str) -> errors.RuntimeError:
    var owned = failure
    var message = string.String.create()
    message.append(rel_path)
    message.append(": ")
    message.append(owned.message.as_str())
    owned.message.release()
    return errors.RuntimeError(code = owned.code, message = message)


public function load_resource_documents_authored(
    project: ref[project_mod.Project],
) -> Result[vec.Vec[LoadedResource], errors.RuntimeError]:
    var files = try project_mod.collect_content_files(ref_of(project), ".resource.json")
    defer: project_mod.release_content_files(ref_of(files))
    var result = vec.Vec[LoadedResource].create()
    var completed = false
    defer:
        if not completed:
            release_loaded_resources(ref_of(result))
    var index: ptr_uint = 0
    while index < files.len():
        let file_ptr = files.get(index) else:
            break
        let file = unsafe: read(file_ptr)
        var content = fs.read_text(file.abs_path.as_str()) else as failure:
            failure.release()
            return doc_util.fail[vec.Vec[LoadedResource]]("BOBA_IO", "cannot read resource document")
        defer: content.release()
        if content.len() > json.MAX_JSON_BYTES:
            return doc_util.fail[vec.Vec[LoadedResource]]("BOBA_QUOTA", "resource document exceeds size limit")
        var hash_value = io_util.sha256_text(content.as_str())
        var root = json.parse_json(content.as_str()) else as failure:
            hash_value.release()
            return Result[vec.Vec[LoadedResource], errors.RuntimeError].failure(
                error = context_resource_json_error(failure, file.rel_path.as_str()),
            )
        defer: root.release()
        var authored = resource_mod.parse_resource_document_authored(
            ptr_of(root), ptr_of(project.schema),
        ) else as failure:
            hash_value.release()
            return Result[vec.Vec[LoadedResource], errors.RuntimeError].failure(
                error = context_resource_error(failure, file.rel_path.as_str()),
            )
        var duplicate = false
        var existing_path = string.String.create()
        var check: ptr_uint = 0
        while check < result.len():
            let existing = result.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(authored.id.as_str()):
                duplicate = true
                existing_path.release()
                existing_path = string.String.from_str(unsafe: read(existing).rel_path.as_str())
                break
            check += 1
        if duplicate:
            var dup_id = string.String.from_str(authored.id.as_str())
            authored.release()
            hash_value.release()
            var message = string.String.create()
            message.append("duplicate resource id '")
            message.append(dup_id.as_str())
            message.append("' in '")
            message.append(existing_path.as_str())
            message.append("' and '")
            message.append(file.rel_path.as_str())
            message.append("'")
            dup_id.release()
            existing_path.release()
            return doc_util.fail[vec.Vec[LoadedResource]]("BOBA_DUPLICATE_ID", message.as_str())
        existing_path.release()
        var copied_rel = try project_mod.sanitize_relative_path(file.rel_path.as_str())
        result.push(LoadedResource(
            id = string.String.from_str(authored.id.as_str()),
            rel_path = copied_rel,
            abs_path = string.String.from_str(file.abs_path.as_str()),
            content_hash = hash_value,
            authored = authored,
        ))
        index += 1
    completed = true
    return Result[vec.Vec[LoadedResource], errors.RuntimeError].success(value = result)


public function find_draft_resource_index(
    draft: state_mod.Draft,
    resource_id: str,
) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < draft.resources.len():
        let rp = draft.resources.get(index) else:
            break
        if unsafe: read(rp).resource_id.as_str().equal(resource_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function add_authored_document(
    catalog: ref[resource_mod.ResourceCatalog],
    document: resource_mod.AuthoredResource,
    source_path: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[bool, errors.RuntimeError]:
    return resource_mod.resource_catalog_add(ref_of(catalog), document, registry, source_path)


public function build_committed_resource_catalog(
    project: ref[project_mod.Project],
) -> Result[resource_mod.ResourceCatalog, errors.RuntimeError]:
    var loaded = try load_resource_documents_authored(ref_of(project))
    defer: release_loaded_resources(ref_of(loaded))
    var catalog = resource_mod.ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < loaded.len():
        let item = loaded.get(index) else:
            break
        let loaded_item = unsafe: read(item)
        let added = add_authored_document(
            ref_of(catalog), loaded_item.authored, loaded_item.rel_path.as_str(), ptr_of(project.schema),
        ) else as failure:
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(
                error = context_resource_error(failure, loaded_item.rel_path.as_str()),
            )
        let _ = added
        index += 1
    let valid = resource_mod.validate_resource_catalog(ptr_of(catalog), ptr_of(project.schema)) else as failure:
        return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
    let _ = valid
    completed = true
    return Result[resource_mod.ResourceCatalog, errors.RuntimeError].success(value = catalog)


public function build_draft_resource_catalog(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Result[resource_mod.ResourceCatalog, errors.RuntimeError]:
    var committed = try load_resource_documents_authored(ref_of(project))
    defer: release_loaded_resources(ref_of(committed))
    var catalog = resource_mod.ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < committed.len():
        let cp = committed.get(index) else:
            break
        let loaded = unsafe: read(cp)
        let draft_opt = find_draft_resource_index(draft, loaded.id.as_str())
        var source_doc: resource_mod.AuthoredResource
        match draft_opt:
            Option.some as di:
                let dp = draft.resources.get(di.value) else:
                    return doc_util.fail[resource_mod.ResourceCatalog]("BOBA_INTERNAL", "draft resource missing")
                source_doc = unsafe: read(dp).current_doc
            Option.none:
                source_doc = loaded.authored
        let added = add_authored_document(
            ref_of(catalog), source_doc, loaded.rel_path.as_str(), ptr_of(project.schema),
        ) else as failure:
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(
                error = context_resource_error(failure, loaded.rel_path.as_str()),
            )
        let _ = added
        index += 1
    var dindex: ptr_uint = 0
    while dindex < draft.resources.len():
        let dp = draft.resources.get(dindex) else:
            break
        let dres = unsafe: read(dp)
        var exists = false
        var scan: ptr_uint = 0
        while scan < committed.len():
            let sp = committed.get(scan) else:
                break
            if unsafe: read(sp).id.as_str().equal(dres.resource_id.as_str()):
                exists = true
                break
            scan += 1
        if not exists:
            let added = add_authored_document(
                ref_of(catalog), dres.current_doc, dres.path.as_str(), ptr_of(project.schema),
            ) else as failure:
                return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
            let _ = added
        dindex += 1
    let valid = resource_mod.validate_resource_catalog(ptr_of(catalog), ptr_of(project.schema)) else as failure:
        return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
    let _ = valid
    completed = true
    return Result[resource_mod.ResourceCatalog, errors.RuntimeError].success(value = catalog)


public function build_resource_catalog_from_documents(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
    use_base: bool,
) -> Result[resource_mod.ResourceCatalog, errors.RuntimeError]:
    var catalog = resource_mod.ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < draft.resources.len():
        let rp = draft.resources.get(index) else:
            break
        let dr = unsafe: read(rp)
        var document = dr.current_doc
        if use_base:
            document = dr.base_doc
        let added = add_authored_document(
            ref_of(catalog), document, dr.path.as_str(), ptr_of(project.schema),
        ) else as failure:
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    completed = true
    return Result[resource_mod.ResourceCatalog, errors.RuntimeError].success(value = catalog)


public function find_resource_field_index(document: resource_mod.AuthoredResource, field_id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < document.fields.len():
        let fp = document.fields.get(index) else:
            break
        if unsafe: read(fp).id.as_str().equal(field_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function null_or_clone_json(value: json.JsonValue) -> json.JsonValue:
    if value.kind == json.JsonKind.null_:
        return json.make_null()
    return value.clone()


public function compute_resource_source_changes(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> vec.Vec[ResourceSourceChange]:
    var changes = vec.Vec[ResourceSourceChange].create()
    var rindex: ptr_uint = 0
    while rindex < draft.resources.len():
        let rp = draft.resources.get(rindex) else:
            break
        let dr = unsafe: read(rp)
        if dr.is_new:
            var create_kind = string.String.create()
            if dr.edit_kind.len > 0:
                create_kind.append(dr.edit_kind.as_str())
            else:
                create_kind.append("resource.create")
            changes.push(ResourceSourceChange(
                document_path = string.String.from_str(dr.path.as_str()),
                resource_id = string.String.from_str(dr.resource_id.as_str()),
                kind = create_kind,
                type_id = string.String.from_str(dr.current_doc.type_id.as_str()),
                field = string.String.create(),
                before = json.make_null(),
                after = resource_mod.resource_document_to_json(dr.current_doc),
            ))
            rindex += 1
            continue
        var fi: ptr_uint = 0
        while fi < dr.current_doc.fields.len():
            let cfp = dr.current_doc.fields.get(fi) else:
                break
            let cf = unsafe: read(cfp)
            let base_opt = find_resource_field_index(dr.base_doc, cf.id.as_str())
            match base_opt:
                Option.some as bi:
                    let bfp = dr.base_doc.fields.get(bi.value) else:
                        fi += 1
                        continue
                    let bf = unsafe: read(bfp)
                    if not bf.value.equals(cf.value):
                        var kind = "resource.field.set"
                        if cf.value.kind == value_mod.FieldKind.reference and not bf.value.equals(cf.value):
                            kind = "resource.field.set"
                        changes.push(ResourceSourceChange(
                            document_path = string.String.from_str(dr.path.as_str()),
                            resource_id = string.String.from_str(dr.resource_id.as_str()),
                            kind = string.String.from_str(kind),
                            type_id = string.String.from_str(dr.current_doc.type_id.as_str()),
                            field = string.String.from_str(cf.id.as_str()),
                            before = resource_mod.field_value_to_json(bf.value),
                            after = resource_mod.field_value_to_json(cf.value),
                        ))
                Option.none:
                    changes.push(ResourceSourceChange(
                        document_path = string.String.from_str(dr.path.as_str()),
                        resource_id = string.String.from_str(dr.resource_id.as_str()),
                        kind = string.String.from_str("resource.field.set"),
                        type_id = string.String.from_str(dr.current_doc.type_id.as_str()),
                        field = string.String.from_str(cf.id.as_str()),
                        before = json.make_null(),
                        after = resource_mod.field_value_to_json(cf.value),
                    ))
            fi += 1
        var bi: ptr_uint = 0
        while bi < dr.base_doc.fields.len():
            let bfp = dr.base_doc.fields.get(bi) else:
                break
            let bf = unsafe: read(bfp)
            let current_opt = find_resource_field_index(dr.current_doc, bf.id.as_str())
            match current_opt:
                Option.some:
                    pass
                Option.none:
                    changes.push(ResourceSourceChange(
                        document_path = string.String.from_str(dr.path.as_str()),
                        resource_id = string.String.from_str(dr.resource_id.as_str()),
                        kind = string.String.from_str("resource.override.revert"),
                        type_id = string.String.from_str(dr.base_doc.type_id.as_str()),
                        field = string.String.from_str(bf.id.as_str()),
                        before = resource_mod.field_value_to_json(bf.value),
                        after = json.make_null(),
                    ))
            bi += 1
        rindex += 1
    return changes


public function resource_source_changes_to_json(changes: vec.Vec[ResourceSourceChange]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < changes.len():
        let cp = changes.get(index) else:
            break
        let item = unsafe: read(cp)
        var obj = json.make_object()
        obj.set_string("path", item.document_path.as_str())
        obj.set_string("resource", item.resource_id.as_str())
        obj.set_string("kind", item.kind.as_str())
        obj.set_string("type", item.type_id.as_str())
        obj.set_string("field", item.field.as_str())
        obj.set("before", item.before.clone())
        obj.set("after", item.after.clone())
        arr.push(obj)
        index += 1
    return arr


public function compute_resource_effective_changes(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> json.JsonValue:
    var arr = json.make_array()
    var base_catalog = build_resource_catalog_from_documents(ref_of(project), draft, true) else as failure:
        failure.release()
        return arr
    defer: base_catalog.release()
    var current_catalog = build_resource_catalog_from_documents(ref_of(project), draft, false) else as failure:
        failure.release()
        return arr
    defer: current_catalog.release()
    var index: ptr_uint = 0
    while index < draft.resources.len():
        let rp = draft.resources.get(index) else:
            break
        let dr = unsafe: read(rp)
        var old_res = resource_mod.resolve_resource_catalog(
            ptr_of(base_catalog), dr.resource_id.as_str(), ptr_of(project.schema),
        )
        var old_resolved: resource_mod.ResolvedResource
        var old_ok = false
        match old_res:
            Result.success as payload:
                old_resolved = payload.value
                old_ok = true
            Result.failure as failure:
                failure.error.release()
        var new_res = resource_mod.resolve_resource_catalog(
            ptr_of(current_catalog), dr.resource_id.as_str(), ptr_of(project.schema),
        )
        var new_resolved: resource_mod.ResolvedResource
        var new_ok = false
        match new_res:
            Result.success as payload:
                new_resolved = payload.value
                new_ok = true
            Result.failure as failure:
                failure.error.release()
        if new_ok:
            var fi: ptr_uint = 0
            while fi < new_resolved.fields.len():
                let fp = new_resolved.fields.get(fi) else:
                    break
                let nf = unsafe: read(fp)
                if old_ok:
                    let ofp = old_resolved.find_field(nf.id.as_str())
                    if ofp != null:
                        let old_value = unsafe: read(ofp).value
                        if not old_value.equals(nf.value):
                            var obj = json.make_object()
                            obj.set_string("kind", "resource.field")
                            obj.set_string("resource", new_resolved.id.as_str())
                            obj.set_string("field", nf.id.as_str())
                            obj.set("before", resource_mod.field_value_to_json(old_value))
                            obj.set("after", resource_mod.field_value_to_json(nf.value))
                            arr.push(obj)
                else:
                    var obj = json.make_object()
                    obj.set_string("kind", "resource.field")
                    obj.set_string("resource", new_resolved.id.as_str())
                    obj.set_string("field", nf.id.as_str())
                    obj.set("before", json.make_null())
                    obj.set("after", resource_mod.field_value_to_json(nf.value))
                    arr.push(obj)
                fi += 1
        if old_ok:
            old_resolved.release()
        if new_ok:
            new_resolved.release()
        index += 1
    return arr


public function build_resource_snapshot(
    project: ref[project_mod.Project],
    meta_has_transaction: bool,
    transaction: str,
) -> Result[json.JsonValue, errors.RuntimeError]:
    var catalog: resource_mod.ResourceCatalog
    if meta_has_transaction:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        defer: drafts.release()
        let draft_index = drafts.find_draft(transaction) else:
            return doc_util.fail[json.JsonValue]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        let dp = drafts.drafts.get(draft_index) else:
            return doc_util.fail[json.JsonValue]("BOBA_INTERNAL", "draft missing")
        var built = build_draft_resource_catalog(ref_of(project), unsafe: read(dp)) else as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        catalog = built
    else:
        var built = build_committed_resource_catalog(ref_of(project)) else as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        catalog = built
    defer: catalog.release()
    return resource_mod.resource_snapshot_to_json(ptr_of(catalog), ptr_of(project.schema))


public function validate_reference_value(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
    field_def: ptr[schema_mod.FieldDef],
    item: value_mod.FieldValue,
) -> Result[bool, errors.RuntimeError]:
    if unsafe: read(field_def).kind != value_mod.FieldKind.reference:
        return Result[bool, errors.RuntimeError].success(value = true)
    var catalog = build_draft_resource_catalog(ref_of(project), draft) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    let asset_id = item.text_value.as_str()
    let entry = catalog.find_entry(asset_id) else:
        var message = string.String.create()
        message.append("asset reference '")
        message.append(asset_id)
        message.append("' does not exist in the selected catalog")
        return doc_util.fail[bool]("BOBA_RESOURCE_MISSING_REFERENCE", message.as_str())
    if not unsafe: read(entry).type_id.as_str().equal(unsafe: read(field_def).reference_type_id.as_str()):
        var message = string.String.create()
        message.append("asset '")
        message.append(asset_id)
        message.append("' has type '")
        message.append(unsafe: read(entry).type_id.as_str())
        message.append("' but field expects '")
        message.append(unsafe: read(field_def).reference_type_id.as_str())
        message.append("'")
        return doc_util.fail[bool]("BOBA_RESOURCE_WRONG_TYPE", message.as_str())
    return Result[bool, errors.RuntimeError].success(value = true)
