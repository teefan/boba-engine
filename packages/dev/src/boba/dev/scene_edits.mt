## Authored scene edit diffing and effective consequence helpers for M4.1.

import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.project as project_mod
import boba.dev.state as state_mod
import boba.dev.target as target_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public struct SourceChange:
    document_path: string.String
    scene: string.String
    kind: string.String
    instance_path: vec.Vec[string.String]
    node: string.String
    component: string.String
    type_id: string.String
    field: string.String
    before: json.JsonValue
    after: json.JsonValue


extending SourceChange:
    public editable function release() -> void:
        this.document_path.release()
        this.scene.release()
        this.kind.release()
        var index: ptr_uint = 0
        while index < this.instance_path.len():
            let item = this.instance_path.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.instance_path.release()
        this.node.release()
        this.component.release()
        this.type_id.release()
        this.field.release()
        this.before.release()
        this.after.release()


public function release_source_changes(changes: ref[vec.Vec[SourceChange]]) -> void:
    var index: ptr_uint = 0
    while index < changes.len():
        let item = changes.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    changes.release()


public function path_to_json(path: vec.Vec[string.String]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < path.len():
        let item = path.get(index) else:
            break
        arr.push_string(unsafe: read(item).as_str())
        index += 1
    return arr


public function parse_optional_path(args: ptr[json.JsonValue], key: str) -> Result[vec.Vec[string.String], errors.RuntimeError]:
    var path = vec.Vec[string.String].create()
    let field = unsafe: read(args).get(key)
    if field == null:
        return Result[vec.Vec[string.String], errors.RuntimeError].success(value = path)
    if not unsafe: read(field).is_array():
        path.release()
        return doc_util.fail[vec.Vec[string.String]]("BOBA_DOCUMENT_TYPE", "path must be an array of instance ids")
    if unsafe: read(field).array_len() > composition.MAX_SCENE_DEPTH:
        path.release()
        return doc_util.fail[vec.Vec[string.String]]("BOBA_EXPANSION_LIMIT", "path exceeds depth limit")
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        let item = unsafe: read(field).array_get(index) else:
            break
        match unsafe: read(item).as_string():
            Option.some as parsed:
                if parsed.value.len == 0:
                    var release_index: ptr_uint = 0
                    while release_index < path.len():
                        let rp = path.get(release_index) else:
                            break
                        unsafe: read(rp).release()
                        release_index += 1
                    path.release()
                    return doc_util.fail[vec.Vec[string.String]]("BOBA_DOCUMENT_FIELD", "path segment must not be empty")
                path.push(string.String.from_str(parsed.value))
            Option.none:
                var release_index: ptr_uint = 0
                while release_index < path.len():
                    let rp = path.get(release_index) else:
                        break
                    unsafe: read(rp).release()
                    release_index += 1
                path.release()
                return doc_util.fail[vec.Vec[string.String]]("BOBA_DOCUMENT_TYPE", "path segment must be a string")
        index += 1
    return Result[vec.Vec[string.String], errors.RuntimeError].success(value = path)


public function path_equals(left: vec.Vec[string.String], right: vec.Vec[string.String]) -> bool:
    if left.len() != right.len():
        return false
    var index: ptr_uint = 0
    while index < left.len():
        let lp = left.get(index) else:
            return false
        let rp = right.get(index) else:
            return false
        if not unsafe: read(lp).as_str().equal(unsafe: read(rp).as_str()):
            return false
        index += 1
    return true


public function find_authored_node_index(document: ref[composition.AuthoredScene], id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < document.nodes.len():
        let np = document.nodes.get(index) else:
            break
        if unsafe: read(np).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function find_authored_component_index(node: composition.AuthoredNode, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < node.components.len():
        let cp = node.components.get(index) else:
            break
        if unsafe: read(cp).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function find_authored_field_index(component: composition.AuthoredComponent, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < component.fields.len():
        let fp = component.fields.get(index) else:
            break
        if unsafe: read(fp).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function authored_field_exists(component: composition.AuthoredComponent, id: str) -> bool:
    var found = false
    let index_opt = find_authored_field_index(component, id)
    match index_opt:
        Option.some as payload:
            let _ = payload.value
            found = true
        Option.none:
            pass
    return found


public function find_override_index_in_document(
    document: ref[composition.AuthoredScene],
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < document.overrides.len():
        let op = document.overrides.get(index) else:
            break
        let ov = unsafe: read(op)
        if path_equals(ov.path, path) and
            ov.node.as_str().equal(node) and
            ov.component.as_str().equal(component) and
            ov.field.as_str().equal(field):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function make_edit_address(
    path: vec.Vec[string.String],
    node: str,
    component: str,
    type_id: str,
    field: str,
) -> json.JsonValue:
    var obj = json.make_object()
    obj.set("path", path_to_json(path))
    obj.set_string("node", node)
    obj.set_string("component", component)
    obj.set_string("type", type_id)
    obj.set_string("field", field)
    return obj


function json_values_equal(left: json.JsonValue, right: json.JsonValue) -> bool:
    var left_rendered = json.render_json(left)
    defer: left_rendered.release()
    var right_rendered = json.render_json(right)
    defer: right_rendered.release()
    return left_rendered.as_str().equal(right_rendered.as_str())


function null_json_or_clone(item: json.JsonValue) -> json.JsonValue:
    if item.kind == json.JsonKind.null_:
        return json.make_null()
    return item.clone()


function override_targets_equal(left: composition.AuthoredOverride, right: composition.AuthoredOverride) -> bool:
    return path_equals(left.path, right.path) and
        left.node.as_str().equal(right.node.as_str()) and
        left.component.as_str().equal(right.component.as_str()) and
        left.field.as_str().equal(right.field.as_str())


function find_override_matching(
    overrides: vec.Vec[composition.AuthoredOverride],
    target: composition.AuthoredOverride,
) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < overrides.len():
        let op = overrides.get(index) else:
            break
        if override_targets_equal(unsafe: read(op), target):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function find_meta_index_vec(
    resolved: composition.ResolvedScene,
    path: vec.Vec[string.String],
    local_id: str,
) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(index) else:
            break
        let meta = unsafe: read(mp)
        if path_equals(meta.path, path) and meta.local_id.as_str().equal(local_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function find_provenance_index_vec(
    resolved: composition.ResolvedScene,
    path: vec.Vec[string.String],
    node_id: str,
    component_id: str,
    field_id: str,
) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < resolved.provenance.len():
        let pp = resolved.provenance.get(index) else:
            break
        let record = unsafe: read(pp)
        if path_equals(record.path, path) and
            record.node.as_str().equal(node_id) and
            record.component.as_str().equal(component_id) and
            record.field.as_str().equal(field_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function find_component_type_in_resolved(
    resolved: composition.ResolvedScene,
    path: vec.Vec[string.String],
    node_id: str,
    component_id: str,
) -> string.String:
    var found = string.String.create()
    let index_opt = find_meta_index_vec(resolved, path, node_id)
    let meta_index = index_opt else:
        return found
    let mp = resolved.nodes_meta.get(meta_index) else:
        return found
    let flat = unsafe: read(mp).flat_id.as_str()
    let node_index = resolved.scene.find_node_index(flat) else:
        return found
    let node_ptr = resolved.scene.nodes.get(node_index) else:
        return found
    let node = unsafe: read(node_ptr)
    var cindex: ptr_uint = 0
    while cindex < node.components.len():
        let cp = node.components.get(cindex) else:
            break
        let comp = unsafe: read(cp)
        if comp.id.as_str().equal(component_id):
            found.release()
            found = string.String.from_str(comp.type_id.as_str())
            break
        cindex += 1
    return found


function resolve_override_type(
    project: ref[project_mod.Project],
    catalog: ptr[composition.SceneCatalog],
    scene_id: str,
    path: vec.Vec[string.String],
    node_id: str,
    component_id: str,
) -> string.String:
    var resolved = composition.resolve_scene_catalog(
        catalog, scene_id, ptr_of(project.schema),
    ) else as failure:
        failure.release()
        return string.String.create()
    defer: resolved.release()
    return find_component_type_in_resolved(resolved, path, node_id, component_id)


public function compute_source_changes(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> vec.Vec[SourceChange]:
    var changes = vec.Vec[SourceChange].create()
    var type_catalog = composition.SceneCatalog.create()
    var type_catalog_ready = false
    defer: type_catalog.release()
    match build_draft_side_catalog(ref_of(project), draft, false):
        Result.success as payload:
            type_catalog.release()
            type_catalog = payload.value
            type_catalog_ready = true
        Result.failure as failure:
            failure.error.release()
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        let ddoc = unsafe: read(dp)
        if ddoc.is_new:
            var create_kind = string.String.create()
            if ddoc.edit_kind.len > 0:
                create_kind.append(ddoc.edit_kind.as_str())
            else:
                create_kind.append("scene.create")
            var create_change = SourceChange(
                document_path = string.String.from_str(ddoc.path.as_str()),
                scene = string.String.from_str(ddoc.scene_id.as_str()),
                kind = create_kind,
                instance_path = vec.Vec[string.String].create(),
                node = string.String.create(),
                component = string.String.create(),
                type_id = string.String.create(),
                field = string.String.create(),
                before = json.make_null(),
                after = composition.scene_document_to_json(ddoc.current_doc),
            )
            changes.push(create_change)
            index += 1
            continue
        if ddoc.current_doc.format.as_str().equal(composition.SCENE_FORMAT_V2):
            if ddoc.edit_kind.as_str().equal("scene.instance.unpack") or
                ddoc.edit_kind.as_str().equal("scene.instance.make_unique"):
                var change = SourceChange(
                    document_path = string.String.from_str(ddoc.path.as_str()),
                    scene = string.String.from_str(ddoc.scene_id.as_str()),
                    kind = string.String.from_str(ddoc.edit_kind.as_str()),
                    instance_path = vec.Vec[string.String].create(),
                    node = string.String.create(),
                    component = string.String.create(),
                    type_id = string.String.create(),
                    field = string.String.create(),
                    before = json.make_null(),
                    after = json.make_null(),
                )
                if ddoc.edit_address.is_object():
                    let path_field = ddoc.edit_address.get("path")
                    if path_field != null:
                        if unsafe: read(path_field).is_array():
                            var pi: ptr_uint = 0
                            while pi < unsafe: read(path_field).array_len():
                                let seg_ptr = unsafe: read(path_field).array_get(pi)
                                if seg_ptr != null:
                                    match unsafe: read(seg_ptr).as_string():
                                        Option.some as seg:
                                            change.instance_path.push(string.String.from_str(seg.value))
                                        Option.none:
                                            pass
                                pi += 1
                    match ddoc.edit_address.get_string("node"):
                        Option.some as n:
                            change.node.release()
                            change.node = string.String.from_str(n.value)
                        Option.none:
                            pass
                    match ddoc.edit_address.get_string("component"):
                        Option.some as c:
                            change.component.release()
                            change.component = string.String.from_str(c.value)
                        Option.none:
                            pass
                    match ddoc.edit_address.get_string("type"):
                        Option.some as t:
                            change.type_id.release()
                            change.type_id = string.String.from_str(t.value)
                        Option.none:
                            pass
                    match ddoc.edit_address.get_string("field"):
                        Option.some as f:
                            change.field.release()
                            change.field = string.String.from_str(f.value)
                        Option.none:
                            pass
                change.before.release()
                change.before = null_json_or_clone(ddoc.edit_before)
                change.after.release()
                change.after = null_json_or_clone(ddoc.edit_after)
                changes.push(change)
            else:
                var ci: ptr_uint = 0
                while ci < ddoc.current_doc.overrides.len():
                    let cop = ddoc.current_doc.overrides.get(ci) else:
                        break
                    let current_ov = unsafe: read(cop)
                    let base_match = find_override_matching(ddoc.base_doc.overrides, current_ov)
                    match base_match:
                        Option.some as bidx:
                            let bop = ddoc.base_doc.overrides.get(bidx.value) else:
                                ci += 1
                                continue
                            let base_ov = unsafe: read(bop)
                            if not json_values_equal(base_ov.value_json, current_ov.value_json):
                                changes.push(SourceChange(
                                    document_path = string.String.from_str(ddoc.path.as_str()),
                                    scene = string.String.from_str(ddoc.scene_id.as_str()),
                                    kind = string.String.from_str("property.set"),
                                    instance_path = clone_string_path(current_ov.path),
                                    node = string.String.from_str(current_ov.node.as_str()),
                                    component = string.String.from_str(current_ov.component.as_str()),
                                    type_id = resolve_override_type(
                                        ref_of(project), ptr_of(type_catalog), ddoc.scene_id.as_str(),
                                        current_ov.path, current_ov.node.as_str(), current_ov.component.as_str(),
                                    ),
                                    field = string.String.from_str(current_ov.field.as_str()),
                                    before = current_ov_before_clone(base_ov.value_json),
                                    after = current_ov.value_json.clone(),
                                ))
                        Option.none:
                            changes.push(SourceChange(
                                document_path = string.String.from_str(ddoc.path.as_str()),
                                scene = string.String.from_str(ddoc.scene_id.as_str()),
                                kind = string.String.from_str("property.set"),
                                instance_path = clone_string_path(current_ov.path),
                                node = string.String.from_str(current_ov.node.as_str()),
                                component = string.String.from_str(current_ov.component.as_str()),
                                type_id = resolve_override_type(
                                    ref_of(project), ptr_of(type_catalog), ddoc.scene_id.as_str(),
                                    current_ov.path, current_ov.node.as_str(), current_ov.component.as_str(),
                                ),
                                field = string.String.from_str(current_ov.field.as_str()),
                                before = json.make_null(),
                                after = current_ov.value_json.clone(),
                            ))
                    ci += 1
                var bi: ptr_uint = 0
                while bi < ddoc.base_doc.overrides.len():
                    let bop = ddoc.base_doc.overrides.get(bi) else:
                        break
                    let base_ov = unsafe: read(bop)
                    let matched = find_override_matching(ddoc.current_doc.overrides, base_ov)
                    match matched:
                        Option.none:
                            changes.push(SourceChange(
                                document_path = string.String.from_str(ddoc.path.as_str()),
                                scene = string.String.from_str(ddoc.scene_id.as_str()),
                                kind = string.String.from_str("scene.override.revert"),
                                instance_path = clone_string_path(base_ov.path),
                                node = string.String.from_str(base_ov.node.as_str()),
                                component = string.String.from_str(base_ov.component.as_str()),
                                type_id = resolve_override_type(
                                    ref_of(project), ptr_of(type_catalog), ddoc.scene_id.as_str(),
                                    base_ov.path, base_ov.node.as_str(), base_ov.component.as_str(),
                                ),
                                field = string.String.from_str(base_ov.field.as_str()),
                                before = base_ov.value_json.clone(),
                                after = json.make_null(),
                            ))
                        Option.some:
                            pass
                    bi += 1
        else:
            var ni: ptr_uint = 0
            while ni < ddoc.current_doc.nodes.len():
                let cnp = ddoc.current_doc.nodes.get(ni) else:
                    break
                let cnode = unsafe: read(cnp)
                let base_node_opt = find_authored_node_index(ref_of(ddoc.base_doc), cnode.id.as_str())
                match base_node_opt:
                    Option.some as bni:
                        let bnp = ddoc.base_doc.nodes.get(bni.value) else:
                            ni += 1
                            continue
                        let bnode = unsafe: read(bnp)
                        var cci: ptr_uint = 0
                        while cci < cnode.components.len():
                            let ccp = cnode.components.get(cci) else:
                                break
                            let ccomp = unsafe: read(ccp)
                            let base_comp_opt = find_authored_component_index(bnode, ccomp.id.as_str())
                            match base_comp_opt:
                                Option.some as bci:
                                    let bcp = bnode.components.get(bci.value) else:
                                        cci += 1
                                        continue
                                    let bcomp = unsafe: read(bcp)
                                    var cfi: ptr_uint = 0
                                    while cfi < ccomp.fields.len():
                                        let cfp = ccomp.fields.get(cfi) else:
                                            break
                                        let cfield = unsafe: read(cfp)
                                        let base_field_opt = find_authored_field_index(bcomp, cfield.id.as_str())
                                        match base_field_opt:
                                            Option.some as bfi:
                                                let bfp = bcomp.fields.get(bfi.value) else:
                                                    cfi += 1
                                                    continue
                                                if not unsafe: read(bfp).value.equals(cfield.value):
                                                    changes.push(SourceChange(
                                                        document_path = string.String.from_str(ddoc.path.as_str()),
                                                        scene = string.String.from_str(ddoc.scene_id.as_str()),
                                                        kind = string.String.from_str("property.set"),
                                                        instance_path = vec.Vec[string.String].create(),
                                                        node = string.String.from_str(cnode.id.as_str()),
                                                        component = string.String.from_str(ccomp.id.as_str()),
                                                        type_id = string.String.from_str(ccomp.type_id.as_str()),
                                                        field = string.String.from_str(cfield.id.as_str()),
                                                        before = composition.field_value_to_json(unsafe: read(bfp).value),
                                                        after = composition.field_value_to_json(cfield.value),
                                                    ))
                                            Option.none:
                                                var before_v = null_or_default(project, ccomp.type_id.as_str(), cfield.id.as_str())
                                                changes.push(SourceChange(
                                                    document_path = string.String.from_str(ddoc.path.as_str()),
                                                    scene = string.String.from_str(ddoc.scene_id.as_str()),
                                                    kind = string.String.from_str("property.set"),
                                                    instance_path = vec.Vec[string.String].create(),
                                                    node = string.String.from_str(cnode.id.as_str()),
                                                    component = string.String.from_str(ccomp.id.as_str()),
                                                    type_id = string.String.from_str(ccomp.type_id.as_str()),
                                                    field = string.String.from_str(cfield.id.as_str()),
                                                    before = before_v,
                                                    after = composition.field_value_to_json(cfield.value),
                                                ))
                                        cfi += 1
                                    var bfi2: ptr_uint = 0
                                    while bfi2 < bcomp.fields.len():
                                        let bfp2 = bcomp.fields.get(bfi2) else:
                                            break
                                        let bfield = unsafe: read(bfp2)
                                        if not authored_field_exists(ccomp, bfield.id.as_str()):
                                            changes.push(SourceChange(
                                                document_path = string.String.from_str(ddoc.path.as_str()),
                                                scene = string.String.from_str(ddoc.scene_id.as_str()),
                                                kind = string.String.from_str("property.set"),
                                                instance_path = vec.Vec[string.String].create(),
                                                node = string.String.from_str(cnode.id.as_str()),
                                                component = string.String.from_str(ccomp.id.as_str()),
                                                type_id = string.String.from_str(ccomp.type_id.as_str()),
                                                field = string.String.from_str(bfield.id.as_str()),
                                                before = composition.field_value_to_json(bfield.value),
                                                after = json.make_null(),
                                            ))
                                        bfi2 += 1
                                Option.none:
                                    pass
                            cci += 1
                    Option.none:
                        pass
                ni += 1
        index += 1
    return changes


function current_ov_before_clone(value_json: json.JsonValue) -> json.JsonValue:
    return value_json.clone()


function null_or_default(project: ref[project_mod.Project], type_id: str, field_id: str) -> json.JsonValue:
    let field_def = project.schema.find_field(type_id, field_id) else:
        return json.make_null()
    if unsafe: read(field_def).has_default:
        return composition.field_value_to_json(unsafe: read(field_def).default_value)
    return json.make_null()


function clone_string_path(path: vec.Vec[string.String]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].create()
    var index: ptr_uint = 0
    while index < path.len():
        let item = path.get(index) else:
            break
        result.push(string.String.from_str(unsafe: read(item).as_str()))
        index += 1
    return result


public function source_changes_to_json(changes: vec.Vec[SourceChange]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < changes.len():
        let cp = changes.get(index) else:
            break
        let item = unsafe: read(cp)
        var obj = json.make_object()
        obj.set_string("path", item.document_path.as_str())
        obj.set_string("scene", item.scene.as_str())
        obj.set_string("kind", item.kind.as_str())
        obj.set("instance_path", path_to_json(item.instance_path))
        obj.set_string("node", item.node.as_str())
        obj.set_string("component", item.component.as_str())
        obj.set_string("type", item.type_id.as_str())
        obj.set_string("field", item.field.as_str())
        obj.set("before", item.before.clone())
        obj.set("after", item.after.clone())
        arr.push(obj)
        index += 1
    return arr


public function build_draft_side_catalog(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
    use_base: bool,
) -> Result[composition.SceneCatalog, errors.RuntimeError]:
    var catalog = composition.SceneCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < draft.documents.len():
        let dp = draft.documents.get(index) else:
            break
        let ddoc = unsafe: read(dp)
        var document = ddoc.current_doc
        if use_base:
            document = ddoc.base_doc
        var added = composition.scene_catalog_add(
            ref_of(catalog), document, ptr_of(project.schema),
        ) else as failure:
            return Result[composition.SceneCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    completed = true
    return Result[composition.SceneCatalog, errors.RuntimeError].success(value = catalog)


function provenance_value_matches(
    left: composition.FieldProvenance,
    right: composition.FieldProvenance,
) -> bool:
    return path_equals(left.path, right.path) and
        left.node.as_str().equal(right.node.as_str()) and
        left.component.as_str().equal(right.component.as_str()) and
        left.field.as_str().equal(right.field.as_str())


function append_effective_change(
    arr: ref[json.JsonValue],
    scene_id: str,
    record: composition.FieldProvenance,
    before: json.JsonValue,
    after: json.JsonValue,
) -> void:
    var obj = json.make_object()
    obj.set_string("scene", scene_id)
    obj.set("path", path_to_json(record.path))
    obj.set_string("node", record.node.as_str())
    obj.set_string("component", record.component.as_str())
    obj.set_string("type", record.type_id.as_str())
    obj.set_string("field", record.field.as_str())
    obj.set("before", before)
    obj.set("after", after)
    arr.push(obj)


public function compute_effective_changes(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> json.JsonValue:
    var result = json.make_array()
    var base_catalog = build_draft_side_catalog(ref_of(project), draft, true) else as failure:
        failure.release()
        return result
    defer: base_catalog.release()
    var current_catalog = build_draft_side_catalog(ref_of(project), draft, false) else as failure:
        failure.release()
        return result
    defer: current_catalog.release()
    var doc_index: ptr_uint = 0
    while doc_index < draft.documents.len():
        let dp = draft.documents.get(doc_index) else:
            break
        let ddoc = unsafe: read(dp)
        var old_resolved_opt = composition.resolve_scene_catalog(
            ptr_of(base_catalog), ddoc.scene_id.as_str(), ptr_of(project.schema),
        )
        var old_resolved: composition.ResolvedScene
        var old_ok = false
        match old_resolved_opt:
            Result.success as payload:
                old_resolved = payload.value
                old_ok = true
            Result.failure as failure:
                failure.error.release()
        if old_ok:
            var new_resolved_opt = composition.resolve_scene_catalog(
                ptr_of(current_catalog), ddoc.scene_id.as_str(), ptr_of(project.schema),
            )
            var new_resolved: composition.ResolvedScene
            var new_ok = false
            match new_resolved_opt:
                Result.success as payload:
                    new_resolved = payload.value
                    new_ok = true
                Result.failure as failure:
                    failure.error.release()
            if new_ok:
                var pi: ptr_uint = 0
                while pi < old_resolved.provenance.len():
                    let opp = old_resolved.provenance.get(pi) else:
                        break
                    let old_rec = unsafe: read(opp)
                    let new_idx_opt = find_provenance_index_vec(
                        new_resolved, old_rec.path, old_rec.node.as_str(),
                        old_rec.component.as_str(), old_rec.field.as_str(),
                    )
                    let new_idx = new_idx_opt else:
                        append_effective_change(
                            ref_of(result), ddoc.scene_id.as_str(), old_rec,
                            composition.field_value_to_json(old_rec.effective_value), json.make_null(),
                        )
                        pi += 1
                        continue
                    let npp = new_resolved.provenance.get(new_idx) else:
                        pi += 1
                        continue
                    let new_rec = unsafe: read(npp)
                    if not old_rec.effective_value.equals(new_rec.effective_value):
                        append_effective_change(
                            ref_of(result), ddoc.scene_id.as_str(), new_rec,
                            composition.field_value_to_json(old_rec.effective_value),
                            composition.field_value_to_json(new_rec.effective_value),
                        )
                    pi += 1
                var npi: ptr_uint = 0
                while npi < new_resolved.provenance.len():
                    let npp = new_resolved.provenance.get(npi) else:
                        break
                    let new_rec = unsafe: read(npp)
                    let old_match = find_provenance_index_vec(
                        old_resolved, new_rec.path, new_rec.node.as_str(),
                        new_rec.component.as_str(), new_rec.field.as_str(),
                    )
                    var old_missing = false
                    match old_match:
                        Option.some:
                            pass
                        Option.none:
                            old_missing = true
                    if old_missing:
                        append_effective_change(
                            ref_of(result), ddoc.scene_id.as_str(), new_rec,
                            json.make_null(), composition.field_value_to_json(new_rec.effective_value),
                        )
                    npi += 1
                new_resolved.release()
            old_resolved.release()
        doc_index += 1
    return result
