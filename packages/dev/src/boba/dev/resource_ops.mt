## M4.2 resource operations: discovery, dependency graph queries, impact
## previews and draft-authoring handlers. Observe paths never execute runners.

import std.fmt as fmt_mod
import std.string as string
import std.vec as vec

import boba.dev.composition_ops as composition_ops
import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.protocol as protocol
import boba.dev.resource_model as resource_model
import boba.dev.scene_edits as scene_edits
import boba.dev.state as state_mod
import boba.dev.target as target_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public struct ResourceEdge:
    source: string.String
    destination: string.String
    expected_type: string.String
    destination_type: string.String
    edge_kind: string.String
    reference_kind: string.String
    source_document: string.String
    root_scene: string.String
    path: vec.Vec[string.String]
    node: string.String
    component: string.String
    field: string.String
    sort_key: string.String


extending ResourceEdge:
    public editable function release() -> void:
        this.source.release()
        this.destination.release()
        this.expected_type.release()
        this.destination_type.release()
        this.edge_kind.release()
        this.reference_kind.release()
        this.source_document.release()
        this.root_scene.release()
        composition.release_path_vec(ref_of(this.path))
        this.node.release()
        this.component.release()
        this.field.release()
        this.sort_key.release()


function release_edges(items: ref[vec.Vec[ResourceEdge]]) -> void:
    var index: ptr_uint = 0
    while index < items.len():
        let item = items.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    items.release()


function transform_path_for_edge(path: vec.Vec[string.String]) -> vec.Vec[string.String]:
    var copy = vec.Vec[string.String].create()
    var index: ptr_uint = 0
    while index < path.len():
        let pp = path.get(index) else:
            break
        copy.push(string.String.from_str(unsafe: read(pp).as_str()))
        index += 1
    return copy


function append_key_part(key: ref[string.String], part: str) -> void:
    fmt_mod.append_ptr_uint(key, part.len)
    key.push_byte(58)
    key.append(part)
    key.push_byte(59)


function make_sort_key(
    source: str,
    destination: str,
    edge_kind: str,
    reference_kind: str,
    source_document: str,
    root_scene: str,
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> string.String:
    var key = string.String.create()
    append_key_part(ref_of(key), source)
    append_key_part(ref_of(key), destination)
    append_key_part(ref_of(key), edge_kind)
    append_key_part(ref_of(key), reference_kind)
    append_key_part(ref_of(key), source_document)
    append_key_part(ref_of(key), root_scene)
    fmt_mod.append_ptr_uint(ref_of(key), path.len)
    key.push_byte(59)
    var pi: ptr_uint = 0
    while pi < path.len():
        let pp = path.get(pi) else:
            break
        append_key_part(ref_of(key), unsafe: read(pp).as_str())
        pi += 1
    append_key_part(ref_of(key), node)
    append_key_part(ref_of(key), component)
    append_key_part(ref_of(key), field)
    return key


function add_edge_unique(
    edges: ref[vec.Vec[ResourceEdge]],
    source: str,
    destination: str,
    expected_type: str,
    destination_type: str,
    edge_kind: str,
    reference_kind: str,
    source_document: str,
    root_scene: str,
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> void:
    var sort_key = make_sort_key(
        source, destination, edge_kind, reference_kind,
        source_document, root_scene, path, node, component, field,
    )
    var index: ptr_uint = 0
    while index < edges.len():
        let ep = edges.get(index) else:
            break
        if unsafe: read(ep).sort_key.as_str().equal(sort_key.as_str()):
            sort_key.release()
            return
        index += 1
    edges.push(ResourceEdge(
        source = string.String.from_str(source),
        destination = string.String.from_str(destination),
        expected_type = string.String.from_str(expected_type),
        destination_type = string.String.from_str(destination_type),
        edge_kind = string.String.from_str(edge_kind),
        reference_kind = string.String.from_str(reference_kind),
        source_document = string.String.from_str(source_document),
        root_scene = string.String.from_str(root_scene),
        path = transform_path_for_edge(path),
        node = string.String.from_str(node),
        component = string.String.from_str(component),
        field = string.String.from_str(field),
        sort_key = sort_key,
    ))


function sort_edges_by_key(edges: ref[vec.Vec[ResourceEdge]]) -> void:
    var i: ptr_uint = 1
    while i < edges.len():
        let cur_ptr = edges.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        var j = i
        while j > 0:
            let prev_ptr = edges.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.sort_key.as_str().compare(cur.sort_key.as_str()) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = edges.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1


function edge_to_json(edge: ResourceEdge) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("source", edge.source.as_str())
    obj.set_string("destination", edge.destination.as_str())
    obj.set_string("expected_type", edge.expected_type.as_str())
    obj.set_string("destination_type", edge.destination_type.as_str())
    obj.set_string("kind", edge.edge_kind.as_str())
    obj.set_string("edge_kind", edge.edge_kind.as_str())
    obj.set_string("reference_kind", edge.reference_kind.as_str())
    obj.set_string("source_document", edge.source_document.as_str())
    obj.set_string("scene", edge.root_scene.as_str())
    obj.set("instance_path", scene_edits.path_to_json(edge.path))
    obj.set("path", scene_edits.path_to_json(edge.path))
    obj.set_string("node", edge.node.as_str())
    obj.set_string("component", edge.component.as_str())
    obj.set_string("field", edge.field.as_str())
    return obj


function edges_to_json(edges: vec.Vec[ResourceEdge]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < edges.len():
        let ep = edges.get(index) else:
            break
        arr.push(edge_to_json(unsafe: read(ep)))
        index += 1
    return arr


function edge_destination_type(catalog: ptr[resource_mod.ResourceCatalog], id: str) -> string.String:
    let entry = unsafe: read(catalog).find_entry(id)
    if entry == null:
        return string.String.create()
    return string.String.from_str(unsafe: read(entry).type_id.as_str())


function collect_resource_edges(
    project: ref[project_mod.Project],
    resources: ptr[resource_mod.ResourceCatalog],
    edges: ref[vec.Vec[ResourceEdge]],
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < unsafe: read(resources).entries.len():
        let ep = unsafe: read(resources).entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        if entry.document.has_base:
            let dest_type = edge_destination_type(resources, entry.document.base_id.as_str())
            var empty_path = vec.Vec[string.String].create()
            add_edge_unique(
                ref_of(edges), entry.id.as_str(), entry.document.base_id.as_str(),
                entry.type_id.as_str(), dest_type.as_str(),
                "variant.base", "structural", entry.id.as_str(), "",
                empty_path, entry.id.as_str(), entry.type_id.as_str(), "",
            )
            empty_path.release()
        var f: ptr_uint = 0
        while f < entry.document.fields.len():
            let fp = entry.document.fields.get(f) else:
                break
            let field = unsafe: read(fp)
            let field_def = project.schema.find_resource_field(
                entry.document.type_id.as_str(), field.id.as_str(),
            )
            if field_def != null and unsafe: read(field_def).kind == value_mod.FieldKind.reference:
                let dest_type = edge_destination_type(resources, field.value.text_value.as_str())
                var empty_path = vec.Vec[string.String].create()
                add_edge_unique(
                    ref_of(edges), entry.id.as_str(), field.value.text_value.as_str(),
                    unsafe: read(field_def).reference_type_id.as_str(), dest_type.as_str(),
                    "resource.field", "authored", entry.id.as_str(), "",
                    empty_path, entry.id.as_str(), entry.document.type_id.as_str(), field.id.as_str(),
                )
                empty_path.release()
            f += 1
        var resolved = resource_mod.resolve_resource_catalog(
            resources, entry.id.as_str(), ptr_of(project.schema),
        ) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        defer: resolved.release()
        f = 0
        while f < resolved.fields.len():
            let rfp = resolved.fields.get(f) else:
                break
            let rfield = unsafe: read(rfp)
            let field_def = project.schema.find_resource_field(
                resolved.type_id.as_str(), rfield.id.as_str(),
            )
            if field_def != null and unsafe: read(field_def).kind == value_mod.FieldKind.reference:
                let dest_type = edge_destination_type(resources, rfield.value.text_value.as_str())
                var empty_path = vec.Vec[string.String].create()
                add_edge_unique(
                    ref_of(edges), resolved.id.as_str(), rfield.value.text_value.as_str(),
                    unsafe: read(field_def).reference_type_id.as_str(), dest_type.as_str(),
                    "resource.field", "effective", resolved.id.as_str(), "",
                    empty_path, resolved.id.as_str(), resolved.type_id.as_str(), rfield.id.as_str(),
                )
                empty_path.release()
            f += 1
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function playable_roots_for_graph(
    project: ref[project_mod.Project],
    scenes: ptr[composition.SceneCatalog],
) -> vec.Vec[string.String]:
    var roots = vec.Vec[string.String].create()
    if project.playable_scenes.len() > 0:
        var index: ptr_uint = 0
        while index < project.playable_scenes.len():
            let ip = project.playable_scenes.get(index) else:
                break
            roots.push(string.String.from_str(unsafe: read(ip).as_str()))
            index += 1
        return roots
    let catalog = unsafe: read(scenes)
    var eindex: ptr_uint = 0
    while eindex < catalog.entries.len():
        let ep = catalog.entries.get(eindex) else:
            break
        roots.push(string.String.from_str(unsafe: read(ep).id.as_str()))
        eindex += 1
    return roots


function add_scene_edges_for_record(
    project: ref[project_mod.Project],
    resources: ptr[resource_mod.ResourceCatalog],
    edges: ref[vec.Vec[ResourceEdge]],
    root_scene: str,
    meta_source_document: str,
    record: composition.FieldProvenance,
    field_def: ptr[schema_mod.FieldDef],
) -> void:
    let expected_type = unsafe: read(field_def).reference_type_id.as_str()
    var li: ptr_uint = 0
    while li < record.layers.len():
        let lp = record.layers.get(li) else:
            break
        let layer = unsafe: read(lp)
        if layer.explicit and not layer.kind.as_str().equal("default") and
            layer.value.kind == value_mod.FieldKind.reference:
            let dest_type = edge_destination_type(resources, layer.value.text_value.as_str())
            add_edge_unique(
                ref_of(edges), root_scene, layer.value.text_value.as_str(),
                expected_type, dest_type.as_str(), "scene.reference", "authored",
                layer.owner_document.as_str(), root_scene, record.path,
                record.node.as_str(), record.component.as_str(), record.field.as_str(),
            )
        li += 1
    if record.effective_value.kind == value_mod.FieldKind.reference:
        var winning_owner = string.String.from_str(meta_source_document)
        var winner: long = -1
        var wi: ptr_uint = 0
        while wi < record.layers.len():
            let wlp = record.layers.get(wi) else:
                break
            if not unsafe: read(wlp).masked:
                winner = long<-wi
            wi += 1
        if winner >= 0:
            let wlp = record.layers.get(ptr_uint<-winner) else:
                let _ = 0
            if wlp != null:
                winning_owner.release()
                winning_owner = string.String.from_str(unsafe: read(wlp).owner_document.as_str())
        let dest_type = edge_destination_type(resources, record.effective_value.text_value.as_str())
        add_edge_unique(
            ref_of(edges), root_scene, record.effective_value.text_value.as_str(),
            expected_type, dest_type.as_str(), "scene.reference", "effective",
            winning_owner.as_str(), root_scene, record.path,
            record.node.as_str(), record.component.as_str(), record.field.as_str(),
        )
        winning_owner.release()


function collect_scene_edges(
    project: ref[project_mod.Project],
    resources: ptr[resource_mod.ResourceCatalog],
    scenes: ptr[composition.SceneCatalog],
    edges: ref[vec.Vec[ResourceEdge]],
    failures: ref[json.JsonValue],
) -> Result[bool, errors.RuntimeError]:
    var roots = playable_roots_for_graph(ref_of(project), scenes)
    defer:
        var ri: ptr_uint = 0
        while ri < roots.len():
            let rp = roots.get(ri) else:
                break
            unsafe: read(rp).release()
            ri += 1
        roots.release()
    var rindex: ptr_uint = 0
    while rindex < roots.len():
        let root_ptr = roots.get(rindex) else:
            break
        let root_id = unsafe: read(root_ptr).as_str()
        var resolved_opt = composition.resolve_scene_catalog(
            scenes, root_id, ptr_of(project.schema),
        )
        var resolved: composition.ResolvedScene
        var resolved_ok = false
        match resolved_opt:
            Result.success as payload:
                resolved = payload.value
                resolved_ok = true
            Result.failure as failure:
                var err = failure.error
                var fobj = json.make_object()
                fobj.set_string("root", root_id)
                fobj.set_string("code", err.code.as_str())
                fobj.set_string("message", err.message.as_str())
                failures.push(fobj)
                err.release()
        if not resolved_ok:
            rindex += 1
            continue
        defer: resolved.release()
        var pindex: ptr_uint = 0
        while pindex < resolved.provenance.len():
            let pp = resolved.provenance.get(pindex) else:
                break
            let record = unsafe: read(pp)
            let field_def = project.schema.find_field(
                record.type_id.as_str(), record.field.as_str(),
            )
            if field_def != null and unsafe: read(field_def).kind == value_mod.FieldKind.reference:
                var source_doc = string.String.create()
                var m: ptr_uint = 0
                while m < resolved.nodes_meta.len():
                    let mp = resolved.nodes_meta.get(m) else:
                        break
                    if unsafe: read(mp).flat_id.as_str().equal(record.flat_id.as_str()):
                        source_doc.release()
                        source_doc = string.String.from_str(unsafe: read(mp).source_document.as_str())
                        break
                    m += 1
                add_scene_edges_for_record(
                    ref_of(project), resources, ref_of(edges), root_id,
                    source_doc.as_str(), record, field_def,
                )
                source_doc.release()
            pindex += 1
        rindex += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function build_selected_scene_catalog(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    if meta.has_transaction:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        defer: drafts.release()
        let idx = drafts.find_draft(meta.transaction.as_str()) else:
            return doc_util.fail[composition.SceneCatalog]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        let dp = drafts.drafts.get(idx) else:
            return doc_util.fail[composition.SceneCatalog]("BOBA_INTERNAL", "draft missing")
        return target_mod.build_draft_catalog(ref_of(project), unsafe: read(dp))
    return target_mod.build_committed_catalog_authored(ref_of(project))


function build_selected_resource_catalog(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[resource_mod.ResourceCatalog, errors.RuntimeError]:
    if meta.has_transaction:
        var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
        defer: drafts.release()
        let idx = drafts.find_draft(meta.transaction.as_str()) else:
            return doc_util.fail[resource_mod.ResourceCatalog]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        let dp = drafts.drafts.get(idx) else:
            return doc_util.fail[resource_mod.ResourceCatalog]("BOBA_INTERNAL", "draft missing")
        return resource_model.build_draft_resource_catalog(ref_of(project), unsafe: read(dp))
    return resource_model.build_committed_resource_catalog(ref_of(project))


function resource_view_revision(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[state_mod.ProjectState, errors.RuntimeError]:
    return state_mod.load_state(project.root.as_str(), ptr_of(project.schema))


function resource_layer_to_json(layer: resource_mod.ResourceProvenanceLayer) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("kind", layer.kind.as_str())
    obj.set_string("owner", layer.owner_resource.as_str())
    obj.set_string("owner_resource", layer.owner_resource.as_str())
    obj.set_string("field", layer.field_id.as_str())
    obj.set("value", resource_mod.field_value_to_json(layer.value))
    obj.set_bool("explicit", layer.explicit)
    obj.set_bool("masked", layer.masked)
    obj.set_bool("writable", layer.writable)
    return obj


function resource_effective_hash(project: ref[project_mod.Project], resolved: resource_mod.ResolvedResource) -> string.String:
    var snapshot = json.make_object()
    snapshot.set_string("id", resolved.id.as_str())
    snapshot.set_string("type", resolved.type_id.as_str())
    var fields = json.make_object()
    var index: ptr_uint = 0
    while index < resolved.fields.len():
        let fp = resolved.fields.get(index) else:
            break
        let field = unsafe: read(fp)
        fields.set(field.id.as_str(), resource_mod.field_value_to_json(field.value))
        index += 1
    snapshot.set("fields", fields)
    var rendered = json.render_json(snapshot)
    defer: rendered.release()
    snapshot.release()
    let _ = project
    return io_util.sha256_text(rendered.as_str())


function build_resource_inspect_json(
    project: ref[project_mod.Project],
    properties_catalog: ptr[resource_mod.ResourceCatalog],
    meta: ref[protocol.RequestMeta],
    resource_id: str,
    revision: str,
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    let entry_ptr = unsafe: read(properties_catalog).find_entry(resource_id) else:
        var diag = protocol.diag_basic("BOBA_RESOURCE_MISSING_REFERENCE", "resource not found in selected catalog")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), revision, meta.has_transaction, 0,
            protocol.diagnostics_one(diag), 1,
        ))
    let entry = unsafe: read(entry_ptr)
    var resolved = resource_mod.resolve_resource_catalog(
        properties_catalog, resource_id, ptr_of(project.schema),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resolved.release()
    let resource_type = project.schema.find_resource_type(entry.type_id.as_str())
    var type_version: long = 1
    if resource_type != null:
        type_version = long<-unsafe: read(resource_type).version
    var authored_json = resource_mod.resource_document_to_json(entry.document)
    var rendered_auth = json.render_json(authored_json)
    var content_hash = io_util.sha256_text(rendered_auth.as_str())
    var resolved_hash = resource_effective_hash(ref_of(project), resolved)
    var result = json.make_object()
    result.set_string("resource", resource_id)
    result.set_string("type", entry.type_id.as_str())
    result.set_int("type_version", type_version)
    result.set_string("schema_version", resource_mod.RESOURCE_FORMAT)
    result.set_string("source", entry.source_path.as_str())
    result.set_string("content_hash", content_hash.as_str())
    result.set_string("resolved_hash", resolved_hash.as_str())
    result.set("authored", authored_json.clone())
    var resolved_obj = json.make_object()
    resolved_obj.set_string("resource", resolved.id.as_str())
    resolved_obj.set_string("type", resolved.type_id.as_str())
    if resolved.has_base:
        resolved_obj.set_string("base", resolved.base_id.as_str())
    var fields_obj = json.make_object()
    var provenance_obj = json.make_object()
    var editable_obj = json.make_object()
    var fi: ptr_uint = 0
    while fi < resolved.fields.len():
        let fp = resolved.fields.get(fi) else:
            break
        let field = unsafe: read(fp)
        fields_obj.set(field.id.as_str(), resource_mod.field_value_to_json(field.value))
        var layers = json.make_array()
        var li: ptr_uint = 0
        while li < field.layers.len():
            let lp = field.layers.get(li) else:
                break
            layers.push(resource_layer_to_json(unsafe: read(lp)))
            li += 1
        provenance_obj.set(field.id.as_str(), layers)
        let field_def = project.schema.find_resource_field(
            resolved.type_id.as_str(), field.id.as_str(),
        )
        var is_editable = false
        if field_def != null:
            is_editable = unsafe: read(field_def).editable
        editable_obj.set_bool(field.id.as_str(), is_editable)
        fi += 1
    resolved_obj.set("fields", fields_obj)
    resolved_obj.set("provenance", provenance_obj)
    resolved_obj.set("editable", editable_obj)
    result.set("resolved", resolved_obj)
    rendered_auth.release()
    authored_json.release()
    content_hash.release()
    resolved_hash.release()
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), revision, meta.has_transaction, 0, result,
    ))


public function handle_resource_list(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = try resource_view_revision(ref_of(project), ref_of(meta))
    defer: st.release()
    let args = ptr_of(meta.args)
    var type_filter = try doc_util.opt_string(args, "type", "")
    defer: type_filter.release()
    var offset = try doc_util.opt_int(args, "offset", 0)
    var limit = try doc_util.opt_int(args, "limit", 1024)
    if offset < 0 or limit < 1:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "offset must be >= 0 and limit must be positive")
    if limit > 4096:
        limit = 4096
    var catalog = build_selected_resource_catalog(ref_of(project), ref_of(meta)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    var items = json.make_array()
    var total: long = 0
    var returned: long = 0
    var index: ptr_uint = 0
    while index < catalog.entries.len():
        let ep = catalog.entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        if type_filter.len == 0 or entry.type_id.as_str().equal(type_filter.as_str()):
            if total >= offset and returned < limit:
                var obj = json.make_object()
                obj.set_string("id", entry.id.as_str())
                obj.set_string("type", entry.type_id.as_str())
                obj.set_string("source", entry.source_path.as_str())
                obj.set_bool("has_base", entry.document.has_base)
                if entry.document.has_base:
                    obj.set_string("base", entry.document.base_id.as_str())
                obj.set_int("field_count", long<-entry.document.fields.len())
                items.push(obj)
                returned += 1
            total += 1
        index += 1
    var result = json.make_object()
    result.set("resources", items)
    result.set_int("total", total)
    result.set_int("offset", offset)
    result.set_int("limit", limit)
    result.set_bool("truncated", offset + returned < total)
    result.set_bool("complete", true)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0, result,
    ))


public function handle_resource_inspect(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = try resource_view_revision(ref_of(project), ref_of(meta))
    defer: st.release()
    var resource_id = try doc_util.req_string(ptr_of(meta.args), "resource", "resource.inspect args")
    defer: resource_id.release()
    var catalog = build_selected_resource_catalog(ref_of(project), ref_of(meta)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: catalog.release()
    return build_resource_inspect_json(
        ref_of(project), ptr_of(catalog), ref_of(meta), resource_id.as_str(), st.revision.as_str(),
    )


function push_edge_copy(dest: ref[vec.Vec[ResourceEdge]], edge: ResourceEdge) -> void:
    dest.push(ResourceEdge(
        source = string.String.from_str(edge.source.as_str()),
        destination = string.String.from_str(edge.destination.as_str()),
        expected_type = string.String.from_str(edge.expected_type.as_str()),
        destination_type = string.String.from_str(edge.destination_type.as_str()),
        edge_kind = string.String.from_str(edge.edge_kind.as_str()),
        reference_kind = string.String.from_str(edge.reference_kind.as_str()),
        source_document = string.String.from_str(edge.source_document.as_str()),
        root_scene = string.String.from_str(edge.root_scene.as_str()),
        path = transform_path_for_edge(edge.path),
        node = string.String.from_str(edge.node.as_str()),
        component = string.String.from_str(edge.component.as_str()),
        field = string.String.from_str(edge.field.as_str()),
        sort_key = string.String.from_str(edge.sort_key.as_str()),
    ))


function find_edge_index_in_list(edges: vec.Vec[ResourceEdge], key: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < edges.len():
        let ep = edges.get(index) else:
            break
        if unsafe: read(ep).sort_key.as_str().equal(key):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function list_contains_string(items: vec.Vec[string.String], value: str) -> bool:
    var index: ptr_uint = 0
    while index < items.len():
        let ip = items.get(index) else:
            break
        if unsafe: read(ip).as_str().equal(value):
            return true
        index += 1
    return false


function resource_id_exists(catalog: ptr[resource_mod.ResourceCatalog], id: str) -> bool:
    let entry = unsafe: read(catalog).find_entry(id)
    return entry != null


public function handle_resource_references(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = try resource_view_revision(ref_of(project), ref_of(meta))
    defer: st.release()
    let args = ptr_of(meta.args)
    var resource_id = try doc_util.req_string(args, "resource", "resource.references args")
    defer: resource_id.release()
    var direction = try doc_util.opt_string(args, "direction", "both")
    defer: direction.release()
    if not (direction.as_str().equal("both") or direction.as_str().equal("dependencies") or direction.as_str().equal("dependents")):
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "direction must be both, dependencies or dependents")
    var transitive = true
    let trans_field = unsafe: read(args).get("transitive")
    if trans_field != null:
        match unsafe: read(trans_field).as_bool():
            Option.some as parsed:
                transitive = parsed.value
            Option.none:
                return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_TYPE", "transitive must be a boolean")
    var max_depth = try doc_util.opt_int(args, "depth", 32)
    if max_depth < 1 or max_depth > 32:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "depth must be between 1 and 32")
    var offset = try doc_util.opt_int(args, "offset", 0)
    if offset < 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "offset must be >= 0")
    var limit = try doc_util.opt_int(args, "limit", 1024)
    if limit < 1:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_DOCUMENT_FIELD", "limit must be positive")
    if limit > 4096:
        limit = 4096
    var fetch_limit = 4096
    var resources = build_selected_resource_catalog(ref_of(project), ref_of(meta)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resources.release()
    if not resource_id_exists(ptr_of(resources), resource_id.as_str()):
        var diag = protocol.diag_basic("BOBA_RESOURCE_MISSING_REFERENCE", "resource not found in selected catalog")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0,
            protocol.diagnostics_one(diag), 1,
        ))
    var all_edges = vec.Vec[ResourceEdge].create()
    var edges_ok = false
    defer:
        if not edges_ok:
            release_edges(ref_of(all_edges))
    let re = collect_resource_edges(ref_of(project), ptr_of(resources), ref_of(all_edges)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    let _ = re
    var scenes = build_selected_scene_catalog(ref_of(project), ref_of(meta)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: scenes.release()
    var analysis_failures = json.make_array()
    defer: analysis_failures.release()
    let se = collect_scene_edges(
        ref_of(project), ptr_of(resources), ptr_of(scenes), ref_of(all_edges), ref_of(analysis_failures),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    let _ = se
    if analysis_failures.array_len() > 0:
        var diagnostics = json.make_array()
        var di: ptr_uint = 0
        while di < analysis_failures.array_len():
            let fp = analysis_failures.array_get(di) else:
                break
            let f = unsafe: read(fp)
            var froot = string.String.create()
            var fcode = string.String.create()
            var fmsg = string.String.create()
            match f.get_string("root"):
                Option.some as v:
                    froot.append(v.value)
                Option.none:
                    pass
            match f.get_string("code"):
                Option.some as v:
                    fcode.append(v.value)
                Option.none:
                    pass
            match f.get_string("message"):
                Option.some as v:
                    fmsg.append(v.value)
                Option.none:
                    pass
            var msg = string.String.create()
            msg.append("reference analysis incomplete: scene root '")
            msg.append(froot.as_str())
            msg.append("' failed to resolve: ")
            msg.append(fcode.as_str())
            msg.append(": ")
            msg.append(fmsg.as_str())
            var diag = protocol.diag_basic("BOBA_ANALYSIS_INCOMPLETE", msg.as_str())
            diag.set_string("root", froot.as_str())
            var cause = json.make_object()
            cause.set_string("code", fcode.as_str())
            cause.set_string("message", fmsg.as_str())
            diag.set("cause", cause)
            diag.set("failures", analysis_failures.clone())
            diagnostics.push(diag)
            msg.release()
            froot.release()
            fcode.release()
            fmsg.release()
            di += 1
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0,
            diagnostics, 1,
        ))
    sort_edges_by_key(ref_of(all_edges))
    var roots = playable_roots_for_graph(ref_of(project), ptr_of(scenes))
    defer:
        var ri: ptr_uint = 0
        while ri < roots.len():
            let rp = roots.get(ri) else:
                break
            unsafe: read(rp).release()
            ri += 1
        roots.release()
    var selected_edges = vec.Vec[ResourceEdge].create()
    var selected_ok = false
    defer:
        if not selected_ok:
            release_edges(ref_of(selected_edges))
    var dependencies = vec.Vec[string.String].create()
    var dependent_resources = vec.Vec[string.String].create()
    var dependent_scenes = vec.Vec[string.String].create()
    var truncation = false
    if direction.as_str().equal("both") or direction.as_str().equal("dependencies"):
        var queue_nodes = vec.Vec[string.String].create()
        var queue_depths = vec.Vec[long].create()
        defer:
            var qi: ptr_uint = 0
            while qi < queue_nodes.len():
                let qp = queue_nodes.get(qi) else:
                    break
                unsafe: read(qp).release()
                qi += 1
            queue_nodes.release()
            queue_depths.release()
        var visited = vec.Vec[string.String].create()
        defer:
            var vi: ptr_uint = 0
            while vi < visited.len():
                let vp = visited.get(vi) else:
                    break
                unsafe: read(vp).release()
                vi += 1
            visited.release()
        queue_nodes.push(string.String.from_str(resource_id.as_str()))
        queue_depths.push(0)
        visited.push(string.String.from_str(resource_id.as_str()))
        var head: ptr_uint = 0
        while head < queue_nodes.len():
            let np = queue_nodes.get(head) else:
                break
            let node_id = unsafe: read(np).as_str()
            let depth_ptr = queue_depths.get(head) else:
                break
            let depth = unsafe: read(depth_ptr)
            var ei: ptr_uint = 0
            while ei < all_edges.len():
                let ep = all_edges.get(ei) else:
                    break
                let edge = unsafe: read(ep)
                if edge.source.as_str().equal(node_id):
                    if selected_edges.len() >= ptr_uint<-fetch_limit:
                        truncation = true
                        break
                    let found_edge = find_edge_index_in_list(selected_edges, edge.sort_key.as_str())
                    match found_edge:
                        Option.some as idx:
                            let _ = idx
                        Option.none:
                            push_edge_copy(ref_of(selected_edges), edge)
                    if not list_contains_string(dependencies, edge.destination.as_str()):
                        dependencies.push(string.String.from_str(edge.destination.as_str()))
                    if transitive and depth + 1 < max_depth and not list_contains_string(visited, edge.destination.as_str()):
                        if resource_id_exists(ptr_of(resources), edge.destination.as_str()):
                            visited.push(string.String.from_str(edge.destination.as_str()))
                            queue_nodes.push(string.String.from_str(edge.destination.as_str()))
                            queue_depths.push(depth + 1)
                ei += 1
            if truncation:
                break
            head += 1
    if direction.as_str().equal("both") or direction.as_str().equal("dependents"):
        var queue_nodes = vec.Vec[string.String].create()
        var queue_depths = vec.Vec[long].create()
        defer:
            var qi: ptr_uint = 0
            while qi < queue_nodes.len():
                let qp = queue_nodes.get(qi) else:
                    break
                unsafe: read(qp).release()
                qi += 1
            queue_nodes.release()
            queue_depths.release()
        var visited = vec.Vec[string.String].create()
        defer:
            var vi: ptr_uint = 0
            while vi < visited.len():
                let vp = visited.get(vi) else:
                    break
                unsafe: read(vp).release()
                vi += 1
            visited.release()
        queue_nodes.push(string.String.from_str(resource_id.as_str()))
        queue_depths.push(0)
        visited.push(string.String.from_str(resource_id.as_str()))
        var head: ptr_uint = 0
        while head < queue_nodes.len():
            let np = queue_nodes.get(head) else:
                break
            let node_id = unsafe: read(np).as_str()
            let depth_ptr = queue_depths.get(head) else:
                break
            let depth = unsafe: read(depth_ptr)
            var ei: ptr_uint = 0
            while ei < all_edges.len():
                let ep = all_edges.get(ei) else:
                    break
                let edge = unsafe: read(ep)
                if edge.destination.as_str().equal(node_id):
                    if selected_edges.len() >= ptr_uint<-fetch_limit:
                        truncation = true
                        break
                    let found_edge = find_edge_index_in_list(selected_edges, edge.sort_key.as_str())
                    match found_edge:
                        Option.some as idx:
                            let _ = idx
                        Option.none:
                            push_edge_copy(ref_of(selected_edges), edge)
                    if edge.root_scene.len > 0:
                        if not list_contains_string(dependent_scenes, edge.root_scene.as_str()):
                            dependent_scenes.push(string.String.from_str(edge.root_scene.as_str()))
                    else:
                        if not list_contains_string(dependent_resources, edge.source.as_str()):
                            dependent_resources.push(string.String.from_str(edge.source.as_str()))
                        if transitive and depth + 1 < max_depth and not list_contains_string(visited, edge.source.as_str()):
                            visited.push(string.String.from_str(edge.source.as_str()))
                            queue_nodes.push(string.String.from_str(edge.source.as_str()))
                            queue_depths.push(depth + 1)
                ei += 1
            if truncation:
                break
            head += 1
    sort_edges_by_key(ref_of(selected_edges))
    let fetched_edges = selected_edges.len()
    var page_start: ptr_uint = ptr_uint<-offset
    if page_start > fetched_edges:
        page_start = fetched_edges
    var page_end = page_start + ptr_uint<-limit
    if page_end > fetched_edges:
        page_end = fetched_edges
    var page_edges = vec.Vec[ResourceEdge].create()
    var page_edges_ok = false
    defer:
        if not page_edges_ok:
            release_edges(ref_of(page_edges))
    var page_i = page_start
    while page_i < page_end:
        let pep = selected_edges.get(page_i) else:
            break
        push_edge_copy(ref_of(page_edges), unsafe: read(pep))
        page_i += 1
    var result = json.make_object()
    result.set_string("resource", resource_id.as_str())
    result.set_string("direction", direction.as_str())
    result.set_bool("transitive", transitive)
    result.set_int("depth", max_depth)
    result.set_int("offset", offset)
    result.set_int("limit", limit)
    result.set("dependencies", string_vec_to_json(dependencies))
    result.set("dependent_resources", string_vec_to_json(dependent_resources))
    result.set("dependent_scenes", string_vec_to_json(dependent_scenes))
    var dependents_all = vec.Vec[string.String].create()
    var di: ptr_uint = 0
    while di < dependent_resources.len():
        let ip = dependent_resources.get(di) else:
            break
        dependents_all.push(string.String.from_str(unsafe: read(ip).as_str()))
        di += 1
    di = 0
    while di < dependent_scenes.len():
        let ip = dependent_scenes.get(di) else:
            break
        dependents_all.push(string.String.from_str(unsafe: read(ip).as_str()))
        di += 1
    result.set("dependents", string_vec_to_json(dependents_all))
    result.set("edges", edges_to_json(page_edges))
    var authored_json = json.make_array()
    var effective_json = json.make_array()
    var ei2: ptr_uint = 0
    while ei2 < page_edges.len():
        let ep = page_edges.get(ei2) else:
            break
        let edge = unsafe: read(ep)
        var ej = edge_to_json(edge)
        if edge.reference_kind.as_str().equal("authored"):
            authored_json.push(ej.clone())
        if edge.reference_kind.as_str().equal("effective"):
            effective_json.push(ej.clone())
        ej.release()
        ei2 += 1
    result.set("authored_edges", authored_json)
    result.set("effective_edges", effective_json)
    var is_truncated = truncation or (offset + long<-page_edges.len() < long<-fetched_edges)
    result.set_bool("truncated", is_truncated)
    result.set_bool("complete", true)
    result.set("roots_covered", string_vec_to_json(roots))
    result.set_int("total_edges_selected", long<-fetched_edges)
    result.set_int("returned_edges", long<-page_edges.len())
    # release temporary arrays/lists
    var rel: ptr_uint = 0
    while rel < dependencies.len():
        let rp = dependencies.get(rel) else:
            break
        unsafe: read(rp).release()
        rel += 1
    dependencies.release()
    rel = 0
    while rel < dependent_resources.len():
        let rp = dependent_resources.get(rel) else:
            break
        unsafe: read(rp).release()
        rel += 1
    dependent_resources.release()
    rel = 0
    while rel < dependent_scenes.len():
        let rp = dependent_scenes.get(rel) else:
            break
        unsafe: read(rp).release()
        rel += 1
    dependent_scenes.release()
    rel = 0
    while rel < dependents_all.len():
        let rp = dependents_all.get(rel) else:
            break
        unsafe: read(rp).release()
        rel += 1
    dependents_all.release()
    selected_ok = true
    page_edges_ok = true
    release_edges(ref_of(page_edges))
    release_edges(ref_of(selected_edges))
    edges_ok = true
    release_edges(ref_of(all_edges))
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0, result,
    ))


function string_vec_to_json(items: vec.Vec[string.String]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < items.len():
        let ip = items.get(index) else:
            break
        arr.push_string(unsafe: read(ip).as_str())
        index += 1
    return arr


function find_resource_field_ptr(
    document: ref[resource_mod.AuthoredResource],
    field_id: str,
) -> Option[ptr[resource_mod.AuthoredResourceField]]:
    var index: ptr_uint = 0
    while index < document.fields.len():
        let fp = document.fields.get(index) else:
            break
        if unsafe: read(fp).id.as_str().equal(field_id):
            return Option[ptr[resource_mod.AuthoredResourceField]].some(value = fp)
        index += 1
    return Option[ptr[resource_mod.AuthoredResourceField]].none()


function build_candidate_resource_catalog(
    project: ref[project_mod.Project],
    catalog: ptr[resource_mod.ResourceCatalog],
    resource_id: str,
    field_id: str,
    proposed: value_mod.FieldValue,
) -> Result[resource_mod.ResourceCatalog, errors.RuntimeError]:
    var result = resource_mod.ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            result.release()
    var found_source = false
    var index: ptr_uint = 0
    while index < unsafe: read(catalog).entries.len():
        let ep = unsafe: read(catalog).entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        var cloned = resource_mod.clone_resource_document_authored(
            entry.document, ptr_of(project.schema),
        ) else as failure:
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
        if entry.id.as_str().equal(resource_id):
            found_source = true
            let existing = find_resource_field_ptr(ref_of(cloned), field_id)
            match existing:
                Option.some as fp:
                    unsafe:
                        read(fp.value).value.release()
                        read(fp.value).value = proposed.clone()
                Option.none:
                    cloned.fields.push(resource_mod.AuthoredResourceField(
                        id = string.String.from_str(field_id),
                        value = proposed.clone(),
                    ))
        let added = resource_mod.resource_catalog_add(
            ref_of(result), cloned, ptr_of(project.schema), entry.source_path.as_str(),
        ) else as failure:
            cloned.release()
            return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        cloned.release()
        index += 1
    if not found_source:
        return doc_util.fail[resource_mod.ResourceCatalog]("BOBA_RESOURCE_MISSING_REFERENCE", "resource source document is not in the selected catalog")
    let valid = resource_mod.validate_resource_catalog(
        ptr_of(result), ptr_of(project.schema),
    ) else as failure:
        return Result[resource_mod.ResourceCatalog, errors.RuntimeError].failure(error = failure)
    let _ = valid
    completed = true
    return Result[resource_mod.ResourceCatalog, errors.RuntimeError].success(value = result)


function layers_differ(
    old_field: resource_mod.ResolvedResourceField,
    new_field: resource_mod.ResolvedResourceField,
) -> bool:
    if old_field.layers.len() != new_field.layers.len():
        return true
    var index: ptr_uint = 0
    while index < old_field.layers.len():
        let op = old_field.layers.get(index) else:
            return true
        let np = new_field.layers.get(index) else:
            return true
        let old_layer = unsafe: read(op)
        let new_layer = unsafe: read(np)
        if not old_layer.kind.as_str().equal(new_layer.kind.as_str()) or
            not old_layer.owner_resource.as_str().equal(new_layer.owner_resource.as_str()) or
            old_layer.masked != new_layer.masked or
            not old_layer.value.equals(new_layer.value):
            return true
        index += 1
    return false


function find_field_json_entry(
    entries: json.JsonValue,
    resource_id: str,
    field_id: str,
) -> ptr[json.JsonValue]?:
    var index: ptr_uint = 0
    while index < entries.array_len():
        let item = entries.array_get(index) else:
            break
        var rm = false
        var fm = false
        match unsafe: read(item).get_string("resource"):
            Option.some as rv:
                rm = rv.value.equal(resource_id)
            Option.none:
                pass
        match unsafe: read(item).get_string("field"):
            Option.some as fv:
                fm = fv.value.equal(field_id)
            Option.none:
                pass
        if rm and fm:
            return item
        index += 1
    return null


function find_winning_layer(field: resource_mod.ResolvedResourceField) -> long:
    var winner: long = -1
    var index: ptr_uint = 0
    while index < field.layers.len():
        let lp = field.layers.get(index) else:
            break
        if not unsafe: read(lp).masked:
            winner = long<-index
        index += 1
    if winner < 0 and field.layers.len() > 0:
        winner = long<-field.layers.len() - 1
    return winner


function find_layer_value_for_owner(
    field: resource_mod.ResolvedResourceField,
    owner_resource: str,
    field_id: str,
) -> value_mod.FieldValue:
    var index: ptr_uint = 0
    while index < field.layers.len():
        let lp = field.layers.get(index) else:
            break
        let layer = unsafe: read(lp)
        if layer.owner_resource.as_str().equal(owner_resource) and layer.field_id.as_str().equal(field_id):
            return layer.value.clone()
        index += 1
    return field.value.clone()


function copy_json_field_or_null(source: json.JsonValue, key: str) -> json.JsonValue:
    let field = source.get(key)
    if field != null:
        return unsafe: read(field).clone()
    return json.make_null()


public function handle_resource_impact(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    var st = try resource_view_revision(ref_of(project), ref_of(meta))
    defer: st.release()
    let args = ptr_of(meta.args)
    var resource_id = try doc_util.req_string(args, "resource", "resource.impact args")
    defer: resource_id.release()
    var field_id = try doc_util.req_string(args, "field", "resource.impact args")
    defer: field_id.release()
    let value_field = unsafe: read(args).get("value") else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "resource.impact requires value")
    var resources = build_selected_resource_catalog(ref_of(project), ref_of(meta)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: resources.release()
    let entry_ptr = resources.find_entry(resource_id.as_str()) else:
        var diag = protocol.diag_basic("BOBA_RESOURCE_MISSING_REFERENCE", "resource not found in selected catalog")
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0,
            protocol.diagnostics_one(diag), 1,
        ))
    let entry = unsafe: read(entry_ptr)
    let field_def = project.schema.find_resource_field(entry.type_id.as_str(), field_id.as_str()) else:
        var target = array[str, 2](resource_id.as_str(), field_id.as_str())
        var diag = protocol.diag_with_target("BOBA_UNKNOWN_FIELD", "resource field not found", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0,
            protocol.diagnostics_one(diag), 1,
        ))
    var proposed = value_mod.field_bool(false)
    match project.schema.decode_field_value_for_resource(
        entry.type_id.as_str(), field_id.as_str(), value_field, true,
    ):
        Result.success as payload:
            proposed.release()
            proposed = payload.value
        Result.failure as issue_payload:
            var issue = issue_payload.error
            var target = array[str, 2](resource_id.as_str(), field_id.as_str())
            var diag = protocol.diag_validation(issue, target.as_span())
            proposed.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0,
                protocol.diagnostics_one(diag), 1,
            ))
    defer: proposed.release()
    var old_resolved = resource_mod.resolve_resource_catalog(
        ptr_of(resources), resource_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: old_resolved.release()
    let old_target_field = old_resolved.find_field(field_id.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "resolved resource field missing")
    var before_value = unsafe: read(old_target_field).value.clone()
    var before_json = resource_mod.field_value_to_json(before_value)
    before_value.release()
    var replaced_existing = false
    match find_resource_field_ptr(ref_of(entry.document), field_id.as_str()):
        Option.some:
            replaced_existing = true
        Option.none:
            pass
    var candidate = build_candidate_resource_catalog(
        ref_of(project), ptr_of(resources), resource_id.as_str(), field_id.as_str(), proposed,
    ) else as failure:
        before_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: candidate.release()
    var changed_fields = json.make_array()
    defer: changed_fields.release()
    var masked_fields = json.make_array()
    defer: masked_fields.release()
    var unresolved = json.make_array()
    defer: unresolved.release()
    var index: ptr_uint = 0
    while index < resources.entries.len():
        let ep = resources.entries.get(index) else:
            break
        let res_entry = unsafe: read(ep)
        var old_r = resource_mod.resolve_resource_catalog(
            ptr_of(resources), res_entry.id.as_str(), ptr_of(project.schema),
        ) else as failure:
            var err = failure
            var fobj = json.make_object()
            fobj.set_string("resource", res_entry.id.as_str())
            fobj.set_string("code", err.code.as_str())
            fobj.set_string("message", err.message.as_str())
            unresolved.push(fobj)
            err.release()
            index += 1
            continue
        var new_r = resource_mod.resolve_resource_catalog(
            ptr_of(candidate), res_entry.id.as_str(), ptr_of(project.schema),
        ) else as failure:
            var err = failure
            var fobj = json.make_object()
            fobj.set_string("resource", res_entry.id.as_str())
            fobj.set_string("code", err.code.as_str())
            fobj.set_string("message", err.message.as_str())
            unresolved.push(fobj)
            err.release()
            old_r.release()
            index += 1
            continue
        var fi: ptr_uint = 0
        while fi < new_r.fields.len():
            let nfp = new_r.fields.get(fi) else:
                break
            let nf = unsafe: read(nfp)
            let ofp = old_r.find_field(nf.id.as_str())
            if ofp != null:
                let old_field = unsafe: read(ofp)
                if not old_field.value.equals(nf.value):
                    var obj = json.make_object()
                    obj.set_string("resource", new_r.id.as_str())
                    obj.set_string("type", new_r.type_id.as_str())
                    obj.set_string("field", nf.id.as_str())
                    obj.set("before", resource_mod.field_value_to_json(old_field.value))
                    obj.set("after", resource_mod.field_value_to_json(nf.value))
                    changed_fields.push(obj)
                else:
                    if layers_differ(old_field, nf):
                        var source_before = find_layer_value_for_owner(
                            old_field, resource_id.as_str(), field_id.as_str(),
                        )
                        var source_after = find_layer_value_for_owner(
                            nf, resource_id.as_str(), field_id.as_str(),
                        )
                        var obj = json.make_object()
                        obj.set_string("resource", new_r.id.as_str())
                        obj.set_string("type", new_r.type_id.as_str())
                        obj.set_string("field", nf.id.as_str())
                        obj.set("before", resource_mod.field_value_to_json(old_field.value))
                        obj.set("after", resource_mod.field_value_to_json(nf.value))
                        obj.set("source_before", resource_mod.field_value_to_json(source_before))
                        obj.set("source_after", resource_mod.field_value_to_json(source_after))
                        obj.set_bool("masked", true)
                        let winner = find_winning_layer(nf)
                        var wlp: ptr[resource_mod.ResourceProvenanceLayer]? = null
                        if winner >= 0:
                            wlp = nf.layers.get(ptr_uint<-winner)
                        if wlp == null and nf.layers.len() > 0:
                            wlp = nf.layers.get(0)
                        if wlp != null:
                            let wl = unsafe: read(wlp)
                            var mb = json.make_object()
                            mb.set_string("resource", wl.owner_resource.as_str())
                            mb.set_string("field", wl.field_id.as_str())
                            mb.set("value", resource_mod.field_value_to_json(wl.value))
                            obj.set("masked_by", mb)
                        masked_fields.push(obj)
                        source_before.release()
                        source_after.release()
            fi += 1
        new_r.release()
        old_r.release()
        index += 1
    if unresolved.array_len() > 0:
        var diag = protocol.diag_basic("BOBA_IMPACT_INCOMPLETE", "resource impact analysis incomplete due to unresolved resources")
        diag.set("failures", unresolved.clone())
        before_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0,
            protocol.diagnostics_one(diag), 1,
        ))
    var scenes = build_selected_scene_catalog(ref_of(project), ref_of(meta)) else as failure:
        before_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: scenes.release()
    var resource_edges = vec.Vec[ResourceEdge].create()
    defer: release_edges(ref_of(resource_edges))
    let rce = collect_resource_edges(ref_of(project), ptr_of(resources), ref_of(resource_edges)) else as failure:
        before_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    let _ = rce
    var relevant_resources = vec.Vec[string.String].create()
    defer:
        var reli: ptr_uint = 0
        while reli < relevant_resources.len():
            let rp = relevant_resources.get(reli) else:
                break
            unsafe: read(rp).release()
            reli += 1
        relevant_resources.release()
    relevant_resources.push(string.String.from_str(resource_id.as_str()))
    var closure_changed = true
    while closure_changed:
        closure_changed = false
        var cei: ptr_uint = 0
        while cei < resource_edges.len():
            let cep = resource_edges.get(cei) else:
                break
            let cedge = unsafe: read(cep)
            if list_contains_string(relevant_resources, cedge.destination.as_str()) and
                not list_contains_string(relevant_resources, cedge.source.as_str()):
                relevant_resources.push(string.String.from_str(cedge.source.as_str()))
                closure_changed = true
            cei += 1
    var edges = vec.Vec[ResourceEdge].create()
    defer: release_edges(ref_of(edges))
    var analysis_failures = json.make_array()
    defer: analysis_failures.release()
    let se = collect_scene_edges(
        ref_of(project), ptr_of(resources), ptr_of(scenes), ref_of(edges), ref_of(analysis_failures),
    ) else as failure:
        before_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    let _ = se
    if analysis_failures.array_len() > 0:
        var diag = protocol.diag_basic("BOBA_IMPACT_INCOMPLETE", "resource impact analysis incomplete due to unresolved scene roots")
        var first_ptr = analysis_failures.array_get(0)
        if first_ptr != null:
            let f = unsafe: read(first_ptr)
            match f.get_string("root"):
                Option.some as rv:
                    diag.set_string("root", rv.value)
                Option.none:
                    pass
            var cause = json.make_object()
            match f.get_string("code"):
                Option.some as cv:
                    cause.set_string("code", cv.value)
                Option.none:
                    pass
            match f.get_string("message"):
                Option.some as mv:
                    cause.set_string("message", mv.value)
                Option.none:
                    pass
            diag.set("cause", cause)
        diag.set("failures", analysis_failures.clone())
        before_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.failure_response(
            meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0,
            protocol.diagnostics_one(diag), 1,
        ))
    var changed_consumers = json.make_array()
    defer: changed_consumers.release()
    var masked_consumers = json.make_array()
    defer: masked_consumers.release()
    var structural_consumers = json.make_array()
    defer: structural_consumers.release()
    var ei: ptr_uint = 0
    while ei < edges.len():
        let ep = edges.get(ei) else:
            break
        let edge = unsafe: read(ep)
        if edge.reference_kind.as_str().equal("effective") and edge.root_scene.len > 0 and
            list_contains_string(relevant_resources, edge.destination.as_str()):
            let changed_ptr = find_field_json_entry(changed_fields, edge.destination.as_str(), field_id.as_str())
            let masked_ptr = find_field_json_entry(masked_fields, edge.destination.as_str(), field_id.as_str())
            if changed_ptr != null:
                let ce = unsafe: read(changed_ptr)
                var obj = json.make_object()
                obj.set_string("kind", "scene")
                obj.set_string("scene", edge.root_scene.as_str())
                obj.set_string("resource", edge.destination.as_str())
                obj.set("path", scene_edits.path_to_json(edge.path))
                obj.set_string("node", edge.node.as_str())
                obj.set_string("component", edge.component.as_str())
                obj.set_string("field", edge.field.as_str())
                obj.set_string("impacted_field", field_id.as_str())
                obj.set("before", copy_json_field_or_null(ce, "before"))
                obj.set("after", copy_json_field_or_null(ce, "after"))
                obj.set_string("status", "changed")
                changed_consumers.push(obj)
            else if masked_ptr != null:
                let me = unsafe: read(masked_ptr)
                var obj = json.make_object()
                obj.set_string("kind", "scene")
                obj.set_string("scene", edge.root_scene.as_str())
                obj.set_string("resource", edge.destination.as_str())
                obj.set("path", scene_edits.path_to_json(edge.path))
                obj.set_string("node", edge.node.as_str())
                obj.set_string("component", edge.component.as_str())
                obj.set_string("field", edge.field.as_str())
                obj.set_string("impacted_field", field_id.as_str())
                obj.set("before", copy_json_field_or_null(me, "before"))
                obj.set("after", copy_json_field_or_null(me, "after"))
                obj.set_bool("masked", true)
                if me.get("masked_by") != null:
                    obj.set("masked_by", copy_json_field_or_null(me, "masked_by"))
                obj.set_string("status", "masked")
                masked_consumers.push(obj)
            else:
                var obj = json.make_object()
                obj.set_string("kind", "scene")
                obj.set_string("scene", edge.root_scene.as_str())
                obj.set_string("resource", edge.destination.as_str())
                obj.set("path", scene_edits.path_to_json(edge.path))
                obj.set_string("node", edge.node.as_str())
                obj.set_string("component", edge.component.as_str())
                obj.set_string("field", edge.field.as_str())
                obj.set_string("impacted_field", field_id.as_str())
                obj.set_string("status", "depends_unchanged")
                structural_consumers.push(obj)
        ei += 1
    # Include resource-level inheritance masking and consumers.
    var mi: ptr_uint = 0
    while mi < masked_fields.array_len():
        let mp = masked_fields.array_get(mi) else:
            break
        let me = unsafe: read(mp)
        match me.get_string("resource"):
            Option.some as rv:
                if not rv.value.equal(resource_id.as_str()) and list_contains_string(relevant_resources, rv.value):
                    var obj = json.make_object()
                    obj.set_string("kind", "resource")
                    obj.set_string("resource", rv.value)
                    obj.set_string("impacted_field", field_id.as_str())
                    obj.set_string("status", "masked")
                    obj.set_bool("masked", true)
                    if me.get("before") != null:
                        obj.set("before", copy_json_field_or_null(me, "before"))
                    if me.get("after") != null:
                        obj.set("after", copy_json_field_or_null(me, "after"))
                    if me.get("masked_by") != null:
                        obj.set("masked_by", copy_json_field_or_null(me, "masked_by"))
                    masked_consumers.push(obj)
            Option.none:
                pass
        mi += 1
    # Structurally relevant resources that reference or inherit from the changed resource
    # without changing an effective field remain distinct from changed/masked consumers.
    var rsi: ptr_uint = 0
    while rsi < resources.entries.len():
        let rsep = resources.entries.get(rsi) else:
            break
        let rser = unsafe: read(rsep)
        if not rser.id.as_str().equal(resource_id.as_str()) and
            list_contains_string(relevant_resources, rser.id.as_str()) and
            find_field_json_entry(changed_fields, rser.id.as_str(), field_id.as_str()) == null and
            find_field_json_entry(masked_fields, rser.id.as_str(), field_id.as_str()) == null:
            var obj = json.make_object()
            obj.set_string("kind", "resource")
            obj.set_string("resource", rser.id.as_str())
            obj.set_string("type", rser.type_id.as_str())
            obj.set_string("impacted_field", field_id.as_str())
            obj.set_string("status", "depends_unchanged")
            obj.set_string("reason", "relevant_dependency_unchanged")
            structural_consumers.push(obj)
        rsi += 1
    var new_target_resolved = resource_mod.resolve_resource_catalog(
        ptr_of(candidate), resource_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        before_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: new_target_resolved.release()
    let new_target_field = new_target_resolved.find_field(field_id.as_str()) else:
        before_json.release()
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "candidate resource field missing")
    var after_json = resource_mod.field_value_to_json(unsafe: read(new_target_field).value)
    var changed_effective = json.make_object()
    changed_effective.set("before", before_json.clone())
    changed_effective.set("after", after_json.clone())
    changed_effective.set_bool("changed", find_field_json_entry(changed_fields, resource_id.as_str(), field_id.as_str()) != null)
    var assignment = json.make_object()
    assignment.set_string("resource", resource_id.as_str())
    assignment.set_string("field", field_id.as_str())
    assignment.set("value", resource_mod.field_value_to_json(proposed))
    assignment.set_bool("explicit_assignment", true)
    assignment.set_bool("replaced_existing", replaced_existing)
    var result = json.make_object()
    result.set_string("resource", resource_id.as_str())
    result.set_string("type", entry.type_id.as_str())
    result.set_string("field", field_id.as_str())
    result.set("proposed_value", resource_mod.field_value_to_json(proposed))
    result.set("assignment", assignment)
    result.set("effective", changed_effective)
    result.set("changed_effective_fields", changed_fields.clone())
    result.set("masked_inheritance", masked_fields.clone())
    result.set("changed_consumers", changed_consumers.clone())
    result.set("masked_consumers", masked_consumers.clone())
    result.set("structural_consumers", structural_consumers.clone())
    result.set("unresolved_dependencies", unresolved.clone())
    result.set_bool("gameplay_measured", false)
    result.set_string("evidence_status", "structural_preview_not_gameplay")
    result.set_bool("analysis_complete", true)
    var roots = playable_roots_for_graph(ref_of(project), ptr_of(scenes))
    result.set("root_scopes", string_vec_to_json(roots))
    let covered_scene_roots = roots.len()
    var ri: ptr_uint = 0
    while ri < roots.len():
        let rp = roots.get(ri) else:
            break
        unsafe: read(rp).release()
        ri += 1
    roots.release()
    var rc = json.make_object()
    rc.set_int("resources", long<-resources.entries.len())
    rc.set_int("scene_roots", long<-covered_scene_roots)
    result.set("roots_covered", rc)
    before_json.release()
    after_json.release()
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), meta.has_transaction, 0, result,
    ))


function resource_block_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    draft_version: long,
    has_draft: bool,
    code: str,
    message: str,
    target: span[str],
) -> protocol.ResponseOutcome:
    var diag = protocol.diag_with_target(code, message, target)
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version,
        protocol.diagnostics_one(diag), 1,
    )


function resource_diag_outcome(
    meta: ref[protocol.RequestMeta],
    revision: str,
    draft_version: long,
    has_draft: bool,
    diag: json.JsonValue,
) -> protocol.ResponseOutcome:
    return protocol.failure_response(
        meta.request_id.as_str(), revision, has_draft, draft_version,
        protocol.diagnostics_one(diag), 1,
    )


function resource_draft_precheck(
    meta: ref[protocol.RequestMeta],
    st: ref[state_mod.ProjectState],
    drafts: ref[state_mod.DraftStore],
    target: span[str],
) -> Result[Option[protocol.ResponseOutcome], errors.RuntimeError]:
    let draft_index_opt = drafts.find_draft(meta.transaction.as_str())
    let draft_index = draft_index_opt else:
        var diag = protocol.diag_basic("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = protocol.failure_response(
                meta.request_id.as_str(), st.revision.as_str(), false, 0, protocol.diagnostics_one(diag), 1,
            )),
        )
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[Option[protocol.ResponseOutcome]]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    if meta.has_owner and meta.owner.len() > 0 and not meta.owner.as_str().equal(draft.owner.as_str()):
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = resource_block_outcome(
                meta, st.revision.as_str(), draft.version, true,
                "BOBA_NOT_OWNER", "draft owner does not match the request owner", target,
            )),
        )
    if not meta.expected_revision.as_str().equal(st.revision.as_str()) or not meta.expected_revision.as_str().equal(draft.base_revision.as_str()):
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = resource_block_outcome(
                meta, st.revision.as_str(), draft.version, true,
                "BOBA_STALE_REVISION", "expected revision does not match the current committed revision", target,
            )),
        )
    if meta.expected_draft_version != draft.version:
        return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(
            value = Option[protocol.ResponseOutcome].some(value = resource_block_outcome(
                meta, st.revision.as_str(), draft.version, true,
                "BOBA_STALE_DRAFT", "expected draft version does not match", target,
            )),
        )
    return Result[Option[protocol.ResponseOutcome], errors.RuntimeError].success(value = Option[protocol.ResponseOutcome].none())


function resource_fingerprint_outcome(
    meta: ref[protocol.RequestMeta],
    st: ref[state_mod.ProjectState],
    draft: state_mod.Draft,
    project: ref[project_mod.Project],
    target: span[str],
) -> Option[protocol.ResponseOutcome]:
    if not draft.base_schema_fingerprint.as_str().equal(project.schema_fingerprint.as_str()):
        return Option[protocol.ResponseOutcome].some(value = resource_block_outcome(
            meta, st.revision.as_str(), draft.version, true,
            "BOBA_STALE_SCHEMA", "draft schema no longer matches the project schema", target,
        ))
    if not draft.base_runner_fingerprint.as_str().equal(project.runner_fingerprint.as_str()):
        return Option[protocol.ResponseOutcome].some(value = resource_block_outcome(
            meta, st.revision.as_str(), draft.version, true,
            "BOBA_RUNNER_MISMATCH", "draft runner binding changed; regenerate and rebuild", target,
        ))
    return Option[protocol.ResponseOutcome].none()


public function handle_resource_field_set(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "resource.field.set requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "resource.field.set requires expected_revision and expected_draft_version")
    let args = ptr_of(meta.args)
    var resource_id = try doc_util.req_string(args, "resource", "resource.field.set args")
    defer: resource_id.release()
    var field_id = try doc_util.req_string(args, "field", "resource.field.set args")
    defer: field_id.release()
    let value_field = unsafe: read(args).get("value") else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "resource.field.set requires value")
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    var target = array[str, 2](resource_id.as_str(), field_id.as_str())
    let precheck = resource_draft_precheck(ref_of(meta), ref_of(st), ref_of(drafts), target.as_span()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    match precheck:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    match resource_fingerprint_outcome(ref_of(meta), ref_of(st), draft, ref_of(project), target.as_span()):
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let res_index_opt = resource_model.find_draft_resource_index(draft, resource_id.as_str())
    let res_index = res_index_opt else:
        var diag = protocol.diag_with_target("BOBA_RESOURCE_MISSING_REFERENCE", "resource is not present in the draft", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    let dres_ptr = draft.resources.get(res_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft resource missing")
    let type_id = unsafe: read(dres_ptr).current_doc.type_id.as_str()
    let field_def = project.schema.find_resource_field(type_id, field_id.as_str()) else:
        var diag = protocol.diag_with_target("BOBA_UNKNOWN_FIELD", "resource field not found", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    var proposed = value_mod.field_bool(false)
    match project.schema.decode_field_value_for_resource(
        type_id, field_id.as_str(), value_field, true,
    ):
        Result.success as payload:
            proposed.release()
            proposed = payload.value
        Result.failure as issue_payload:
            var issue = issue_payload.error
            var diag = protocol.diag_validation(issue, target.as_span())
            proposed.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
                meta, st.revision.as_str(), draft.version, true, diag,
            ))
    defer: proposed.release()
    var selected_catalog = resource_model.build_draft_resource_catalog(
        ref_of(project), draft,
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: selected_catalog.release()
    if unsafe: read(field_def).kind == value_mod.FieldKind.reference:
        let dest_id = proposed.text_value.as_str()
        let dest_entry = selected_catalog.find_entry(dest_id) else:
            var msg = string.String.create()
            msg.append("asset reference '")
            msg.append(dest_id)
            msg.append("' does not exist in the selected catalog")
            var diag = protocol.diag_with_target("BOBA_RESOURCE_MISSING_REFERENCE", msg.as_str(), target.as_span())
            msg.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
                meta, st.revision.as_str(), draft.version, true, diag,
            ))
        if not unsafe: read(dest_entry).type_id.as_str().equal(unsafe: read(field_def).reference_type_id.as_str()):
            var msg = string.String.create()
            msg.append("asset '")
            msg.append(dest_id)
            msg.append("' has type '")
            msg.append(unsafe: read(dest_entry).type_id.as_str())
            msg.append("' but field expects '")
            msg.append(unsafe: read(field_def).reference_type_id.as_str())
            msg.append("'")
            var diag = protocol.diag_with_target("BOBA_RESOURCE_WRONG_TYPE", msg.as_str(), target.as_span())
            msg.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
                meta, st.revision.as_str(), draft.version, true, diag,
            ))
    var before_effective_res = resource_mod.resolve_resource_catalog(
        ptr_of(selected_catalog), resource_id.as_str(), ptr_of(project.schema),
    )
    var before_json = json.make_null()
    match before_effective_res:
        Result.success as payload:
            let bfield = payload.value.find_field(field_id.as_str())
            if bfield != null:
                before_json.release()
                before_json = resource_mod.field_value_to_json(unsafe: read(bfield).value)
            payload.value.release()
        Result.failure as failure:
            failure.error.release()
    let current_doc = unsafe: read(dres_ptr).current_doc
    var old_explicit = json.make_null()
    var had_explicit = false
    let existing = find_resource_field_ptr(ref_of(current_doc), field_id.as_str())
    match existing:
        Option.some as fp:
            had_explicit = true
            old_explicit.release()
            old_explicit = resource_mod.field_value_to_json(unsafe: read(fp.value).value)
        Option.none:
            pass
    var after_json = resource_mod.field_value_to_json(proposed)
    let real_dres_ptr = draft.resources.get(res_index) else:
        before_json.release()
        after_json.release()
        old_explicit.release()
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft resource missing")
    let existing_real = find_resource_field_ptr(ref_of(unsafe: read(real_dres_ptr).current_doc), field_id.as_str())
    match existing_real:
        Option.some as fp:
            unsafe:
                read(fp.value).value.release()
                read(fp.value).value = proposed.clone()
        Option.none:
            unsafe: read(real_dres_ptr).current_doc.fields.push(resource_mod.AuthoredResourceField(
                id = string.String.from_str(field_id.as_str()),
                value = proposed.clone(),
            ))
    var edit_addr = json.make_object()
    edit_addr.set_string("resource", resource_id.as_str())
    edit_addr.set_string("type", type_id)
    edit_addr.set_string("field", field_id.as_str())
    unsafe:
        read(real_dres_ptr).edit_kind.release()
        read(real_dres_ptr).edit_kind = string.String.from_str("resource.field.set")
        read(real_dres_ptr).edit_address.release()
        read(real_dres_ptr).edit_address = edit_addr
        read(real_dres_ptr).edit_before.release()
        read(real_dres_ptr).edit_before = old_explicit.clone()
        read(real_dres_ptr).edit_after.release()
        read(real_dres_ptr).edit_after = after_json.clone()
    unsafe: read(draft_ptr).version += 1
    var validated_catalog = resource_model.build_draft_resource_catalog(
        ref_of(project), unsafe: read(draft_ptr),
    ) else as failure:
        var err = failure
        var diag = protocol.diag_basic(err.code.as_str(), err.message.as_str())
        err.release()
        before_json.release()
        after_json.release()
        old_explicit.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
            meta, st.revision.as_str(), unsafe: read(draft_ptr).version - 1, true, diag,
        ))
    validated_catalog.release()
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            before_json.release()
            after_json.release()
            old_explicit.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    var result = json.make_object()
    result.set_string("resource", resource_id.as_str())
    result.set_string("type", type_id)
    result.set_string("field", field_id.as_str())
    result.set("before", before_json)
    result.set("after", after_json)
    result.set_bool("had_explicit_assignment", had_explicit)
    result.set_bool("committed", false)
    result.set_string("kind", "resource.field.set")
    let new_version = unsafe: read(draft_ptr).version
    result.set_int("draft_version", new_version)
    old_explicit.release()
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
    ))


public function handle_resource_override_revert(
    project: ref[project_mod.Project],
    meta: ref[protocol.RequestMeta],
) -> Result[protocol.ResponseOutcome, errors.RuntimeError]:
    if not meta.has_transaction or meta.transaction.len() == 0:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "resource.override.revert requires transaction")
    if not meta.has_expected_revision or not meta.has_expected_draft_version:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_MALFORMED", "resource.override.revert requires expected_revision and expected_draft_version")
    let args = ptr_of(meta.args)
    var resource_id = try doc_util.req_string(args, "resource", "resource.override.revert args")
    defer: resource_id.release()
    var field_id = try doc_util.req_string(args, "field", "resource.override.revert args")
    defer: field_id.release()
    var st = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: st.release()
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    var target = array[str, 2](resource_id.as_str(), field_id.as_str())
    let precheck = resource_draft_precheck(ref_of(meta), ref_of(st), ref_of(drafts), target.as_span()) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    match precheck:
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let draft_index = drafts.find_draft(meta.transaction.as_str()) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_UNKNOWN_TRANSACTION", "draft transaction not found")
    let draft_ptr = drafts.drafts.get(draft_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft missing")
    let draft = unsafe: read(draft_ptr)
    match resource_fingerprint_outcome(ref_of(meta), ref_of(st), draft, ref_of(project), target.as_span()):
        Option.some as outcome:
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = outcome.value)
        Option.none:
            pass
    let res_index_opt = resource_model.find_draft_resource_index(draft, resource_id.as_str())
    let res_index = res_index_opt else:
        var diag = protocol.diag_with_target("BOBA_RESOURCE_MISSING_REFERENCE", "resource is not present in the draft", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    let dres_ptr = draft.resources.get(res_index) else:
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft resource missing")
    let current_doc = unsafe: read(dres_ptr).current_doc
    var selected_catalog = resource_model.build_draft_resource_catalog(
        ref_of(project), draft,
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: selected_catalog.release()
    var before_resolved = resource_mod.resolve_resource_catalog(
        ptr_of(selected_catalog), resource_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: before_resolved.release()
    var before_json = json.make_null()
    let before_field = before_resolved.find_field(field_id.as_str())
    if before_field != null:
        before_json.release()
        before_json = resource_mod.field_value_to_json(unsafe: read(before_field).value)
    let explicit_opt = find_resource_field_ptr(ref_of(current_doc), field_id.as_str())
    let explicit_ptr = explicit_opt else:
        var owner = string.String.from_str(resource_id.as_str())
        if before_field != null:
            let winner = find_winning_layer(unsafe: read(before_field))
            var wlp: ptr[resource_mod.ResourceProvenanceLayer]? = null
            if winner >= 0:
                wlp = unsafe: read(before_field).layers.get(ptr_uint<-winner)
            if wlp != null:
                owner.release()
                owner = string.String.from_str(unsafe: read(wlp).owner_resource.as_str())
        before_json.release()
        if not owner.as_str().equal(resource_id.as_str()):
            var msg = string.String.create()
            msg.append("assignment is owned by resource '")
            msg.append(owner.as_str())
            msg.append("'; edit that resource or add a variant assignment in '")
            msg.append(resource_id.as_str())
            msg.append("'")
            var diag = protocol.diag_with_target("BOBA_NOT_OWNER", msg.as_str(), target.as_span())
            msg.release()
            owner.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
                meta, st.revision.as_str(), draft.version, true, diag,
            ))
        owner.release()
        var diag = protocol.diag_with_target("BOBA_OVERRIDE_NOT_FOUND", "no explicit variant assignment exists in this resource layer", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    if not current_doc.has_base:
        before_json.release()
        var diag = protocol.diag_with_target("BOBA_OVERRIDE_NOT_FOUND", "base resource authored fields are not variant overrides", target.as_span())
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
            meta, st.revision.as_str(), draft.version, true, diag,
        ))
    var removed_json = resource_mod.field_value_to_json(unsafe: read(explicit_ptr).value)
    var real_dres_ptr = draft.resources.get(res_index) else:
        before_json.release()
        removed_json.release()
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "draft resource missing")
    var fi: ptr_uint = 0
    var removed_from_doc = false
    while fi < unsafe: read(real_dres_ptr).current_doc.fields.len():
        let fp = unsafe: read(real_dres_ptr).current_doc.fields.get(fi) else:
            break
        if unsafe: read(fp).id.as_str().equal(field_id.as_str()):
            match unsafe: read(real_dres_ptr).current_doc.fields.remove(fi):
                Option.some as ignored:
                    var ignored_value = ignored.value
                    ignored_value.release()
                Option.none:
                    pass
            removed_from_doc = true
            break
        fi += 1
    if not removed_from_doc:
        before_json.release()
        removed_json.release()
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "variant override field disappeared")
    var edit_addr = json.make_object()
    edit_addr.set_string("resource", resource_id.as_str())
    edit_addr.set_string("type", current_doc.type_id.as_str())
    edit_addr.set_string("field", field_id.as_str())
    unsafe:
        read(real_dres_ptr).edit_kind.release()
        read(real_dres_ptr).edit_kind = string.String.from_str("resource.override.revert")
        read(real_dres_ptr).edit_address.release()
        read(real_dres_ptr).edit_address = edit_addr
        read(real_dres_ptr).edit_before.release()
        read(real_dres_ptr).edit_before = removed_json.clone()
        read(real_dres_ptr).edit_after.release()
        read(real_dres_ptr).edit_after = json.make_null()
    unsafe: read(draft_ptr).version += 1
    var after_catalog = resource_model.build_draft_resource_catalog(
        ref_of(project), unsafe: read(draft_ptr),
    ) else as failure:
        var err = failure
        var diag = protocol.diag_basic(err.code.as_str(), err.message.as_str())
        err.release()
        before_json.release()
        removed_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = resource_diag_outcome(
            meta, st.revision.as_str(), unsafe: read(draft_ptr).version - 1, true, diag,
        ))
    defer: after_catalog.release()
    var after_resolved = resource_mod.resolve_resource_catalog(
        ptr_of(after_catalog), resource_id.as_str(), ptr_of(project.schema),
    ) else as failure:
        before_json.release()
        removed_json.release()
        return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure)
    defer: after_resolved.release()
    let after_field = after_resolved.find_field(field_id.as_str())
    if after_field == null:
        before_json.release()
        removed_json.release()
        return doc_util.fail[protocol.ResponseOutcome]("BOBA_INTERNAL", "inherited resource field missing after revert")
    var after_json = resource_mod.field_value_to_json(unsafe: read(after_field).value)
    match state_mod.save_drafts(project.root.as_str(), drafts):
        Result.failure as failure:
            before_json.release()
            removed_json.release()
            after_json.release()
            return Result[protocol.ResponseOutcome, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    var result = json.make_object()
    result.set_bool("reverted", true)
    result.set_string("resource", resource_id.as_str())
    result.set_string("type", current_doc.type_id.as_str())
    result.set_string("field", field_id.as_str())
    result.set("before", before_json)
    result.set("after", after_json)
    result.set("removed_value", removed_json)
    result.set_string("kind", "resource.override.revert")
    let new_version = unsafe: read(draft_ptr).version
    result.set_int("draft_version", new_version)
    return Result[protocol.ResponseOutcome, errors.RuntimeError].success(value = protocol.success_response(
        meta.request_id.as_str(), st.revision.as_str(), true, new_version, result,
    ))
