## Versioned authored scene composition (boba.scene.v2) and deterministic
## in-memory resolution into disposable flat v1 scene data.

import std.fmt as fmt_mod
import std.map as map_mod
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod
import boba.runtime.world as world_mod


public const SCENE_FORMAT_V2: str = "boba.scene.v2"
public const RESERVED_FLAT_PREFIX: str = "@boba:"
public const MAX_SCENE_DEPTH: ptr_uint = 24z
public const MAX_INLINE_DEPTH: ptr_uint = 16z
public const MAX_RESOLVED_NODES: ptr_uint = 8192z
public const MAX_COMPONENT_WORK: ptr_uint = 65536z
public const MAX_OVERRIDE_WORK: ptr_uint = 32768z
public const MAX_INSTANCE_EXPANSIONS: ptr_uint = 32768z
public const SOURCE_UNAVAILABLE_DETAIL: str = "scene source coordinates unavailable in legacy authored format"


public struct AuthoredField:
    id: string.String
    value: value_mod.FieldValue


public struct AuthoredComponent:
    id: string.String
    type_id: string.String
    fields: vec.Vec[AuthoredField]


public struct AuthoredNode:
    id: string.String
    has_parent_key: bool
    has_parent: bool
    parent_id: string.String
    has_name: bool
    name: string.String
    has_enabled: bool
    local_enabled: bool
    components: vec.Vec[AuthoredComponent]


public struct AuthoredOverride:
    path: vec.Vec[string.String]
    node: string.String
    component: string.String
    field: string.String
    value_json: json.JsonValue


public struct AuthoredInstance:
    id: string.String
    has_parent_key: bool
    has_parent: bool
    parent_id: string.String
    uses_inline: bool
    scene_ref: string.String
    inline_nodes: vec.Vec[AuthoredNode]
    inline_instances: vec.Vec[AuthoredInstance]
    inline_overrides: vec.Vec[AuthoredOverride]


public struct AuthoredScene:
    format: string.String
    id: string.String
    has_base: bool
    base_id: string.String
    nodes: vec.Vec[AuthoredNode]
    instances: vec.Vec[AuthoredInstance]
    overrides: vec.Vec[AuthoredOverride]


public struct SceneCatalogEntry:
    id: string.String
    document: AuthoredScene


public struct SceneCatalog:
    entries: vec.Vec[SceneCatalogEntry]


public struct ProvenanceLayer:
    kind: string.String
    document_id: string.String
    owner_document: string.String
    path: vec.Vec[string.String]
    node: string.String
    component: string.String
    field: string.String
    value: value_mod.FieldValue
    explicit: bool
    masked: bool
    writable: bool


public struct FieldProvenance:
    path: vec.Vec[string.String]
    node: string.String
    component: string.String
    type_id: string.String
    field: string.String
    flat_id: string.String
    effective_value: value_mod.FieldValue
    layers: vec.Vec[ProvenanceLayer]


public struct ResolvedNodeMeta:
    path: vec.Vec[string.String]
    local_id: string.String
    flat_id: string.String
    source_document: string.String


public struct DocumentOrigin:
    document_id: string.String
    path: vec.Vec[string.String]


public struct ResolvedScene:
    source_scene_id: string.String
    scene: scene_mod.SceneSpec
    nodes_meta: vec.Vec[ResolvedNodeMeta]
    provenance: vec.Vec[FieldProvenance]
    document_origins: vec.Vec[DocumentOrigin]


extending AuthoredField:
    public editable function release() -> void:
        this.id.release()
        this.value.release()


extending AuthoredComponent:
    public editable function release() -> void:
        this.id.release()
        this.type_id.release()
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.fields.release()


extending AuthoredNode:
    public editable function release() -> void:
        this.id.release()
        this.parent_id.release()
        this.name.release()
        var index: ptr_uint = 0
        while index < this.components.len():
            let item = this.components.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.components.release()


extending AuthoredOverride:
    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.path.len():
            let item = this.path.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.path.release()
        this.node.release()
        this.component.release()
        this.field.release()
        this.value_json.release()


extending AuthoredInstance:
    public editable function release() -> void:
        this.id.release()
        this.parent_id.release()
        this.scene_ref.release()
        var index: ptr_uint = 0
        while index < this.inline_nodes.len():
            let item = this.inline_nodes.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.inline_nodes.release()
        index = 0
        while index < this.inline_instances.len():
            let item = this.inline_instances.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.inline_instances.release()
        index = 0
        while index < this.inline_overrides.len():
            let item = this.inline_overrides.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.inline_overrides.release()


extending AuthoredScene:
    public editable function release() -> void:
        this.format.release()
        this.id.release()
        this.base_id.release()
        var index: ptr_uint = 0
        while index < this.nodes.len():
            let item = this.nodes.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.nodes.release()
        index = 0
        while index < this.instances.len():
            let item = this.instances.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.instances.release()
        index = 0
        while index < this.overrides.len():
            let item = this.overrides.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.overrides.release()


extending SceneCatalogEntry:
    public editable function release() -> void:
        this.id.release()
        this.document.release()


extending SceneCatalog:
    public static function create() -> SceneCatalog:
        return SceneCatalog(entries = vec.Vec[SceneCatalogEntry].create())

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.entries.release()

    public function find_scene_index(id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                break
            if unsafe: read(item).id.as_str().equal(id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_scene(id: str) -> ptr[AuthoredScene]?:
        let index = this.find_scene_index(id) else:
            return null
        let entry = this.entries.get(index) else:
            return null
        return ptr_of(unsafe: read(entry).document)


extending ProvenanceLayer:
    public editable function release() -> void:
        this.kind.release()
        this.document_id.release()
        this.owner_document.release()
        var index: ptr_uint = 0
        while index < this.path.len():
            let item = this.path.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.path.release()
        this.node.release()
        this.component.release()
        this.field.release()
        this.value.release()


extending FieldProvenance:
    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.path.len():
            let item = this.path.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.path.release()
        this.node.release()
        this.component.release()
        this.type_id.release()
        this.field.release()
        this.flat_id.release()
        this.effective_value.release()
        index = 0
        while index < this.layers.len():
            let item = this.layers.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.layers.release()


extending ResolvedNodeMeta:
    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.path.len():
            let item = this.path.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.path.release()
        this.local_id.release()
        this.flat_id.release()
        this.source_document.release()


extending DocumentOrigin:
    public editable function release() -> void:
        this.document_id.release()
        release_string_vec_inline(ref_of(this.path))


extending ResolvedScene:
    public editable function release() -> void:
        this.source_scene_id.release()
        this.scene.release()
        var index: ptr_uint = 0
        while index < this.nodes_meta.len():
            let item = this.nodes_meta.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.nodes_meta.release()
        index = 0
        while index < this.provenance.len():
            let item = this.provenance.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.provenance.release()
        index = 0
        while index < this.document_origins.len():
            let item = this.document_origins.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.document_origins.release()


function comp_fail[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(
        error = errors.make_runtime_error(code, message),
    )

function comp_fail_owned[T](code: str, message: string.String) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(
        error = errors.RuntimeError(
            code = string.String.from_str(code),
            message = message,
        ),
    )


function allowed_keys(obj: ptr[json.JsonValue], allowed: span[str], context: str) -> Result[bool, errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return comp_fail[bool]("BOBA_DOCUMENT_TYPE", "object expected")
    var index: ptr_uint = 0
    while index < unsafe: read(obj).object_len():
        let entry_ptr = unsafe: read(obj).object_entries.get(index) else:
            break
        let key = unsafe: read(entry_ptr).key.as_str()
        var found = false
        var aindex: ptr_uint = 0
        while aindex < allowed.len:
            if unsafe: read(allowed.data + aindex).equal(key):
                found = true
                break
            aindex += 1
        if not found:
            var message = string.String.create()
            message.append(context)
            message.append(": unknown field '")
            message.append(key)
            message.append("'")
            return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_DOCUMENT_FIELD"),
                message = message,
            ))
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function req_string(obj: ptr[json.JsonValue], key: str, context: str) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        var message = string.String.create()
        message.append(context)
        message.append(": missing required field '")
        message.append(key)
        message.append("'")
        return Result[string.String, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_DOCUMENT_FIELD"),
            message = message,
        ))
    match unsafe: read(field).as_string():
        Option.some as parsed:
            if parsed.value.len == 0:
                return comp_fail[string.String]("BOBA_DOCUMENT_FIELD", "required string field is empty")
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            var message = string.String.create()
            message.append(context)
            message.append(": field '")
            message.append(key)
            message.append("' must be a string")
            return Result[string.String, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_DOCUMENT_TYPE"),
                message = message,
            ))


function opt_string(obj: ptr[json.JsonValue], key: str, default_value: str) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(default_value))
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return comp_fail[string.String]("BOBA_DOCUMENT_TYPE", "expected string field")


function opt_bool(obj: ptr[json.JsonValue], key: str, default_value: bool) -> Result[bool, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[bool, errors.RuntimeError].success(value = default_value)
    match unsafe: read(field).as_bool():
        Option.some as parsed:
            return Result[bool, errors.RuntimeError].success(value = parsed.value)
        Option.none:
            return comp_fail[bool]("BOBA_DOCUMENT_TYPE", "expected boolean field")


function is_reserved_id(id: str) -> bool:
    return id.starts_with(RESERVED_FLAT_PREFIX)


function check_authored_id(id: str, kind: str, context: str) -> Result[bool, errors.RuntimeError]:
    if id.len == 0:
        return comp_fail[bool]("BOBA_DOCUMENT_FIELD", "id must not be empty")
    if is_reserved_id(id):
        var message = string.String.create()
        message.append(context)
        message.append(": ")
        message.append(kind)
        message.append(" id '")
        message.append(id)
        message.append("' uses reserved namespace prefix '")
        message.append(RESERVED_FLAT_PREFIX)
        message.append("'")
        return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_RESERVED_ID"),
            message = message,
        ))
    return Result[bool, errors.RuntimeError].success(value = true)


function string_vec_contains_path(left: vec.Vec[string.String], right: vec.Vec[string.String]) -> bool:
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


function parse_override_target_path(obj: ptr[json.JsonValue], context: str) -> Result[vec.Vec[string.String], errors.RuntimeError]:
    let field = unsafe: read(obj).get("path") else:
        return comp_fail[vec.Vec[string.String]]("BOBA_DOCUMENT_FIELD", "override requires path array")
    if not unsafe: read(field).is_array():
        return comp_fail[vec.Vec[string.String]]("BOBA_DOCUMENT_TYPE", "override path must be an array")
    if unsafe: read(field).array_len() > MAX_SCENE_DEPTH:
        return comp_fail[vec.Vec[string.String]]("BOBA_EXPANSION_LIMIT", "override path exceeds depth limit")
    var path = vec.Vec[string.String].create()
    var completed = false
    defer:
        if not completed:
            var index: ptr_uint = 0
            while index < path.len():
                let item = path.get(index) else:
                    break
                unsafe: read(item).release()
                index += 1
            path.release()
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        let item = unsafe: read(field).array_get(index) else:
            break
        match unsafe: read(item).as_string():
            Option.some as parsed:
                if parsed.value.len == 0:
                    return comp_fail[vec.Vec[string.String]]("BOBA_DOCUMENT_FIELD", "override path segment must not be empty")
                if is_reserved_id(parsed.value):
                    return comp_fail[vec.Vec[string.String]]("BOBA_RESERVED_ID", "override path segment uses reserved namespace prefix")
                path.push(string.String.from_str(parsed.value))
            Option.none:
                return comp_fail[vec.Vec[string.String]]("BOBA_DOCUMENT_TYPE", "override path segment must be a string")
        index += 1
    completed = true
    return Result[vec.Vec[string.String], errors.RuntimeError].success(value = path)


function check_duplicate_override_targets(
    overrides: vec.Vec[AuthoredOverride],
    context: str,
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < overrides.len():
        let item_ptr = overrides.get(index) else:
            break
        let item = unsafe: read(item_ptr)
        var check: ptr_uint = 0
        while check < index:
            let prev_ptr = overrides.get(check) else:
                break
            let prev = unsafe: read(prev_ptr)
            if (string_vec_contains_path(item.path, prev.path) and
                item.node.as_str().equal(prev.node.as_str()) and
                item.component.as_str().equal(prev.component.as_str()) and
                item.field.as_str().equal(prev.field.as_str())):
                var message = string.String.create()
                message.append(context)
                message.append(": duplicate override target for field '")
                message.append(item.field.as_str())
                message.append("' on node '")
                message.append(item.node.as_str())
                message.append("' in one layer")
                return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_OVERRIDE_CONFLICT"),
                    message = message,
                ))
            check += 1
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function parse_overrides_array(
    obj: ptr[json.JsonValue],
    key: str,
    context: str,
) -> Result[vec.Vec[AuthoredOverride], errors.RuntimeError]:
    var result = vec.Vec[AuthoredOverride].create()
    var completed = false
    defer:
        if not completed:
            var index: ptr_uint = 0
            while index < result.len():
                let item = result.get(index) else:
                    break
                unsafe: read(item).release()
                index += 1
            result.release()
    let field = unsafe: read(obj).get(key) else:
        completed = true
        return Result[vec.Vec[AuthoredOverride], errors.RuntimeError].success(value = result)
    if not unsafe: read(field).is_array():
        return comp_fail[vec.Vec[AuthoredOverride]]("BOBA_DOCUMENT_TYPE", "overrides must be an array")
    if unsafe: read(field).array_len() > 4096:
        return comp_fail[vec.Vec[AuthoredOverride]]("BOBA_LIMIT", "override count exceeds limit")
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        let item = unsafe: read(field).array_get(index) else:
            break
        if not unsafe: read(item).is_object():
            return comp_fail[vec.Vec[AuthoredOverride]]("BOBA_DOCUMENT_TYPE", "override must be an object")
        let override_keys = array[str, 5]("path", "node", "component", "field", "value")
        let key_check = try allowed_keys(item, override_keys.as_span(), "override")
        let _ = key_check
        var path = try parse_override_target_path(item, "override")
        var node_id = try req_string(item, "node", "override")
        var component_id = try req_string(item, "component", "override")
        var field_id = try req_string(item, "field", "override")
        let node_check = check_authored_id(node_id.as_str(), "node", "override") else as failure:
            path.release()
            node_id.release()
            component_id.release()
            field_id.release()
            return Result[vec.Vec[AuthoredOverride], errors.RuntimeError].failure(error = failure)
        let _ = node_check
        let value_field = unsafe: read(item).get("value") else:
            var message = string.String.create()
            message.append(context)
            message.append(": override requires value")
            path.release()
            node_id.release()
            component_id.release()
            field_id.release()
            return Result[vec.Vec[AuthoredOverride], errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_DOCUMENT_FIELD"),
                message = message,
            ))
        result.push(AuthoredOverride(
            path = path,
            node = node_id,
            component = component_id,
            field = field_id,
            value_json = unsafe: read(value_field).clone(),
        ))
        index += 1
    let duplicate_check = try check_duplicate_override_targets(result, context)
    let _ = duplicate_check
    completed = true
    return Result[vec.Vec[AuthoredOverride], errors.RuntimeError].success(value = result)


function parse_authored_component(
    obj: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
    context: str,
) -> Result[AuthoredComponent, errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return comp_fail[AuthoredComponent]("BOBA_DOCUMENT_TYPE", "component must be an object")
    let comp_keys = array[str, 3]("id", "type", "fields")
    let key_check = try allowed_keys(obj, comp_keys.as_span(), context)
    let _ = key_check
    var id = try req_string(obj, "id", context)
    var type_id = try req_string(obj, "type", context)
    var component = AuthoredComponent(
        id = id,
        type_id = type_id,
        fields = vec.Vec[AuthoredField].create(),
    )
    var completed = false
    defer:
        if not completed:
            component.release()
    let definition = unsafe: read(registry).find_component(component.type_id.as_str()) else:
        var message = string.String.create()
        message.append(context)
        message.append(": unknown component type '")
        message.append(component.type_id.as_str())
        message.append("'")
        return Result[AuthoredComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_UNKNOWN_TYPE"),
            message = message,
        ))
    let fields_ptr = unsafe: read(obj).get_object("fields") else:
        return comp_fail[AuthoredComponent]("BOBA_DOCUMENT_FIELD", "component requires fields object")
    var fields_obj = fields_ptr
    var entry_index: ptr_uint = 0
    while entry_index < unsafe: read(fields_obj).object_len():
        let entry = unsafe: read(fields_obj).object_entries.get(entry_index) else:
            break
        let field_id = unsafe: read(entry).key.as_str()
        if unsafe: read(registry).find_field(component.type_id.as_str(), field_id) == null:
            var message = string.String.create()
            message.append(context)
            message.append(": unknown field '")
            message.append(field_id)
            message.append("'")
            return Result[AuthoredComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_UNKNOWN_FIELD"),
                message = message,
            ))
        entry_index += 1
    let definition_fields = unsafe: read(definition).fields
    var def_index: ptr_uint = 0
    while def_index < definition_fields.len():
        let field_def_ptr = definition_fields.get(def_index) else:
            break
        let field_def = unsafe: read(field_def_ptr)
        let field_id = field_def.id.as_str()
        let provided = unsafe: read(fields_obj).get(field_id)
        if provided != null:
            match unsafe: read(registry).decode_field_value(
                component.type_id.as_str(),
                field_id,
                provided,
                false,
            ):
                Result.success as decoded:
                    component.fields.push(AuthoredField(
                        id = string.String.from_str(field_id),
                        value = decoded.value,
                    ))
                Result.failure as failure:
                    var issue = failure.error
                    var issue_code = issue.code
                    var message = string.String.create()
                    message.append(context)
                    message.append(": field '")
                    message.append(field_id)
                    message.append("': ")
                    message.append(issue.message.as_str())
                    issue.message.release()
                    return Result[AuthoredComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
                        code = issue_code,
                        message = message,
                    ))
        else:
            if not field_def.has_default:
                var message = string.String.create()
                message.append(context)
                message.append(": missing required field '")
                message.append(field_id)
                message.append("'")
                return Result[AuthoredComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_MISSING_FIELD"),
                    message = message,
                ))
        def_index += 1
    completed = true
    return Result[AuthoredComponent, errors.RuntimeError].success(value = component)


function parse_authored_node(
    obj: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
    context: str,
    v2: bool,
) -> Result[AuthoredNode, errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return comp_fail[AuthoredNode]("BOBA_DOCUMENT_TYPE", "node must be an object")
    let node_keys = array[str, 5]("id", "parent", "name", "enabled", "components")
    let key_check = try allowed_keys(obj, node_keys.as_span(), context)
    let _ = key_check
    var id = try req_string(obj, "id", context)
    let id_check = try check_authored_id(id.as_str(), "node", context)
    let _ = id_check
    var has_parent_key = false
    var has_parent = false
    var parent_id = string.String.create()
    let parent_field = unsafe: read(obj).get("parent")
    if parent_field != null:
        has_parent_key = true
        if not unsafe: read(parent_field).is_null():
            match unsafe: read(parent_field).as_string():
                Option.some as parsed:
                    if parsed.value.len == 0:
                        id.release()
                        parent_id.release()
                        return comp_fail[AuthoredNode]("BOBA_DOCUMENT_FIELD", "parent id must not be empty")
                    has_parent = true
                    parent_id.assign(parsed.value)
                Option.none:
                    id.release()
                    parent_id.release()
                    return comp_fail[AuthoredNode]("BOBA_DOCUMENT_TYPE", "parent must be a string or null")
    var has_name = false
    var name_value = id.as_str()
    let name_field = unsafe: read(obj).get("name")
    if name_field != null:
        has_name = true
        match unsafe: read(name_field).as_string():
            Option.some as parsed:
                name_value = parsed.value
            Option.none:
                id.release()
                parent_id.release()
                return comp_fail[AuthoredNode]("BOBA_DOCUMENT_TYPE", "name must be a string")
    var has_enabled = false
    var enabled_value = true
    let enabled_field = unsafe: read(obj).get("enabled")
    if enabled_field != null:
        has_enabled = true
        match unsafe: read(enabled_field).as_bool():
            Option.some as parsed:
                enabled_value = parsed.value
            Option.none:
                id.release()
                parent_id.release()
                return comp_fail[AuthoredNode]("BOBA_DOCUMENT_TYPE", "enabled must be a boolean")
    var node = AuthoredNode(
        id = id,
        has_parent_key = has_parent_key,
        has_parent = has_parent,
        parent_id = parent_id,
        has_name = has_name,
        name = string.String.from_str(name_value),
        has_enabled = has_enabled,
        local_enabled = enabled_value,
        components = vec.Vec[AuthoredComponent].create(),
    )
    var completed = false
    defer:
        if not completed:
            node.release()
    let components_field = unsafe: read(obj).get("components")
    if components_field != null:
        if not unsafe: read(components_field).is_array():
            return comp_fail[AuthoredNode]("BOBA_DOCUMENT_TYPE", "components must be an array")
        var comp_index: ptr_uint = 0
        while comp_index < unsafe: read(components_field).array_len():
            if comp_index >= scene_mod.MAX_SCENE_COMPONENTS:
                return comp_fail[AuthoredNode]("BOBA_LIMIT", "scene component count exceeds limit")
            let item = unsafe: read(components_field).array_get(comp_index) else:
                break
            var component = try parse_authored_component(item, registry, "scene component")
            var duplicate = false
            var check: ptr_uint = 0
            while check < node.components.len():
                let existing = node.components.get(check) else:
                    break
                if unsafe: read(existing).id.as_str().equal(component.id.as_str()):
                    duplicate = true
                    break
                check += 1
            if duplicate:
                component.release()
                return comp_fail[AuthoredNode]("BOBA_DUPLICATE_ID", "duplicate component id in node")
            node.components.push(component)
            comp_index += 1
    completed = true
    return Result[AuthoredNode, errors.RuntimeError].success(value = node)


function parse_authored_nodes_array(
    obj: ptr[json.JsonValue],
    key: str,
    registry: ptr[schema_mod.SchemaRegistry],
    context: str,
    v2: bool,
    required: bool,
) -> Result[vec.Vec[AuthoredNode], errors.RuntimeError]:
    var result = vec.Vec[AuthoredNode].create()
    var completed = false
    defer:
        if not completed:
            var index: ptr_uint = 0
            while index < result.len():
                let item = result.get(index) else:
                    break
                unsafe: read(item).release()
                index += 1
            result.release()
    let field = unsafe: read(obj).get(key) else:
        if required:
            return comp_fail[vec.Vec[AuthoredNode]]("BOBA_DOCUMENT_FIELD", "scene requires a nodes array")
        completed = true
        return Result[vec.Vec[AuthoredNode], errors.RuntimeError].success(value = result)
    if not unsafe: read(field).is_array():
        return comp_fail[vec.Vec[AuthoredNode]]("BOBA_DOCUMENT_TYPE", "nodes must be an array")
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        if index >= scene_mod.MAX_SCENE_NODES:
            return comp_fail[vec.Vec[AuthoredNode]]("BOBA_LIMIT", "scene node count exceeds limit")
        let item = unsafe: read(field).array_get(index) else:
            break
        var node = try parse_authored_node(item, registry, context, v2)
        var duplicate = false
        var check: ptr_uint = 0
        while check < result.len():
            let existing = result.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(node.id.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            node.release()
            return comp_fail[vec.Vec[AuthoredNode]]("BOBA_DUPLICATE_ID", "duplicate scene node id")
        result.push(node)
        index += 1
    completed = true
    return Result[vec.Vec[AuthoredNode], errors.RuntimeError].success(value = result)


function parse_authored_instances_array_recursive(
    obj: ptr[json.JsonValue],
    key: str,
    registry: ptr[schema_mod.SchemaRegistry],
    context: str,
    inline_depth: ptr_uint,
    require_scene_or_inline: bool,
) -> Result[vec.Vec[AuthoredInstance], errors.RuntimeError]:
    var result = vec.Vec[AuthoredInstance].create()
    var completed = false
    defer:
        if not completed:
            var index: ptr_uint = 0
            while index < result.len():
                let item = result.get(index) else:
                    break
                unsafe: read(item).release()
                index += 1
            result.release()
    let field = unsafe: read(obj).get(key) else:
        completed = true
        return Result[vec.Vec[AuthoredInstance], errors.RuntimeError].success(value = result)
    if not unsafe: read(field).is_array():
        return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_TYPE", "instances must be an array")
    if unsafe: read(field).array_len() > 4096:
        return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_LIMIT", "instance count exceeds limit")
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        let item = unsafe: read(field).array_get(index) else:
            break
        if not unsafe: read(item).is_object():
            return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_TYPE", "instance must be an object")
        let inst_keys = array[str, 4]("id", "parent", "scene", "inline")
        let key_check = try allowed_keys(item, inst_keys.as_span(), "instance")
        let _ = key_check
        var id = try req_string(item, "id", "instance")
        let id_check = check_authored_id(id.as_str(), "instance", "instance") else as failure:
            id.release()
            return Result[vec.Vec[AuthoredInstance], errors.RuntimeError].failure(error = failure)
        let _ = id_check
        var has_parent_key = false
        var has_parent = false
        var parent_id = string.String.create()
        let parent_field = unsafe: read(item).get("parent")
        if parent_field != null:
            has_parent_key = true
            if not unsafe: read(parent_field).is_null():
                match unsafe: read(parent_field).as_string():
                    Option.some as parsed:
                        if parsed.value.len == 0:
                            id.release()
                            parent_id.release()
                            return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_FIELD", "instance parent id must not be empty")
                        has_parent = true
                        parent_id.assign(parsed.value)
                    Option.none:
                        id.release()
                        parent_id.release()
                        return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_TYPE", "instance parent must be a string or null")
        let scene_field = unsafe: read(item).get("scene")
        let inline_field = unsafe: read(item).get("inline")
        if scene_field != null and inline_field != null:
            id.release()
            parent_id.release()
            return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_FIELD", "instance cannot specify both scene and inline")
        if scene_field == null and inline_field == null:
            id.release()
            parent_id.release()
            return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_FIELD", "instance requires scene or inline")
        var instance = AuthoredInstance(
            id = id,
            has_parent_key = has_parent_key,
            has_parent = has_parent,
            parent_id = parent_id,
            uses_inline = false,
            scene_ref = string.String.create(),
            inline_nodes = vec.Vec[AuthoredNode].create(),
            inline_instances = vec.Vec[AuthoredInstance].create(),
            inline_overrides = vec.Vec[AuthoredOverride].create(),
        )
        var inst_completed = false
        defer:
            if not inst_completed:
                instance.release()
        if scene_field != null:
            match unsafe: read(scene_field).as_string():
                Option.some as parsed:
                    if parsed.value.len == 0:
                        return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_FIELD", "instance scene reference must not be empty")
                    instance.scene_ref.assign(parsed.value)
                Option.none:
                    return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_TYPE", "instance scene reference must be a string")
        else:
            instance.uses_inline = true
            if inline_depth + 1z > MAX_INLINE_DEPTH:
                return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_EXPANSION_LIMIT", "inline definition depth exceeds limit")
            if not unsafe: read(inline_field).is_object():
                return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DOCUMENT_TYPE", "inline must be an object")
            let inline_keys = array[str, 3]("nodes", "instances", "overrides")
            let ikey_check = try allowed_keys(inline_field, inline_keys.as_span(), "inline definition")
            let _ = ikey_check
            var parsed_nodes = try parse_authored_nodes_array(inline_field, "nodes", registry, "inline node", true, false)
            var parsed_instances = try parse_authored_instances_array_recursive(inline_field, "instances", registry, "inline instance", inline_depth + 1z, false)
            var parsed_overrides = try parse_overrides_array(inline_field, "overrides", "inline override")
            instance.inline_nodes.release()
            instance.inline_nodes = parsed_nodes
            instance.inline_instances.release()
            instance.inline_instances = parsed_instances
            instance.inline_overrides.release()
            instance.inline_overrides = parsed_overrides
            parsed_nodes = vec.Vec[AuthoredNode].create()
            parsed_instances = vec.Vec[AuthoredInstance].create()
            parsed_overrides = vec.Vec[AuthoredOverride].create()
        var duplicate = false
        var check: ptr_uint = 0
        while check < result.len():
            let existing = result.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(instance.id.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            instance.release()
            inst_completed = true
            return comp_fail[vec.Vec[AuthoredInstance]]("BOBA_DUPLICATE_ID", "duplicate instance id")
        result.push(instance)
        inst_completed = true
        index += 1
    completed = true
    return Result[vec.Vec[AuthoredInstance], errors.RuntimeError].success(value = result)


function check_scope_id_collisions(
    nodes: vec.Vec[AuthoredNode],
    instances: vec.Vec[AuthoredInstance],
    context: str,
) -> Result[bool, errors.RuntimeError]:
    var node_index: ptr_uint = 0
    while node_index < nodes.len():
        let node_ptr = nodes.get(node_index) else:
            break
        let node = unsafe: read(node_ptr)
        var inst_index: ptr_uint = 0
        while inst_index < instances.len():
            let inst_ptr = instances.get(inst_index) else:
                break
            let inst = unsafe: read(inst_ptr)
            if node.id.as_str().equal(inst.id.as_str()):
                var message = string.String.create()
                message.append(context)
                message.append(": local node and instance share id '")
                message.append(node.id.as_str())
                message.append("'")
                return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_DUPLICATE_ID"),
                    message = message,
                ))
            inst_index += 1
        node_index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


public function parse_scene_document_authored(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[AuthoredScene, errors.RuntimeError]:
    if not unsafe: read(root).is_object():
        return comp_fail[AuthoredScene]("BOBA_DOCUMENT_TYPE", "scene document root must be an object")
    let format_ptr = unsafe: read(root).get("format") else:
        return comp_fail[AuthoredScene]("BOBA_DOCUMENT_FIELD", "scene document requires format")
    var format_text: str = ""
    match unsafe: read(format_ptr).as_string():
        Option.some as parsed:
            format_text = parsed.value
        Option.none:
            return comp_fail[AuthoredScene]("BOBA_DOCUMENT_TYPE", "scene format must be a string")
    var is_v1 = format_text.equal(scene_mod.SCENE_FORMAT)
    var is_v2 = format_text.equal(SCENE_FORMAT_V2)
    if not is_v1 and not is_v2:
        var message = string.String.create()
        message.append("unsupported scene format '")
        message.append(format_text)
        message.append("' (expected ")
        message.append(scene_mod.SCENE_FORMAT)
        message.append(" or ")
        message.append(SCENE_FORMAT_V2)
        message.append(")")
        return Result[AuthoredScene, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_FORMAT_VERSION"),
            message = message,
        ))
    if is_v1:
        let keys = array[str, 3]("format", "id", "nodes")
        let key_check = try allowed_keys(root, keys.as_span(), "scene document")
        let _ = key_check
    else:
        let keys = array[str, 6]("format", "id", "base", "nodes", "instances", "overrides")
        let key_check = try allowed_keys(root, keys.as_span(), "scene document")
        let _ = key_check
    var scene = AuthoredScene(
        format = string.String.from_str(format_text),
        id = string.String.create(),
        has_base = false,
        base_id = string.String.create(),
        nodes = vec.Vec[AuthoredNode].create(),
        instances = vec.Vec[AuthoredInstance].create(),
        overrides = vec.Vec[AuthoredOverride].create(),
    )
    var completed = false
    defer:
        if not completed:
            scene.release()
    scene.id.release()
    scene.id = try req_string(root, "id", "scene document")
    if is_v2:
        let base_field = unsafe: read(root).get("base")
        if base_field != null:
            match unsafe: read(base_field).as_string():
                Option.some as parsed:
                    if parsed.value.len == 0:
                        return comp_fail[AuthoredScene]("BOBA_DOCUMENT_FIELD", "base scene id must not be empty")
                    scene.has_base = true
                    scene.base_id.release()
                    scene.base_id = string.String.from_str(parsed.value)
                Option.none:
                    return comp_fail[AuthoredScene]("BOBA_DOCUMENT_TYPE", "base must be a string scene id")
    var nodes = try parse_authored_nodes_array(root, "nodes", registry, "scene node", is_v2, is_v1)
    scene.nodes.release()
    scene.nodes = nodes
    if is_v2:
        var instances = try parse_authored_instances_array_recursive(root, "instances", registry, "instance", 0z, false)
        scene.instances.release()
        scene.instances = instances
        var overrides = try parse_overrides_array(root, "overrides", "scene override")
        scene.overrides.release()
        scene.overrides = overrides
        let collision_check = try check_scope_id_collisions(scene.nodes, scene.instances, "scene document")
        let _ = collision_check
    completed = true
    return Result[AuthoredScene, errors.RuntimeError].success(value = scene)


function nested_string_vec_to_json(path: vec.Vec[string.String]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < path.len():
        let item = path.get(index) else:
            break
        arr.push_string(unsafe: read(item).as_str())
        index += 1
    return arr


function authored_field_value_json(item: value_mod.FieldValue) -> json.JsonValue:
    match item.kind:
        value_mod.FieldKind.boolean:
            return json.make_bool(item.bool_value)
        value_mod.FieldKind.integer:
            return json.make_int(item.int_value)
        value_mod.FieldKind.enum_:
            return json.make_int(item.int_value)
        value_mod.FieldKind.floating:
            return json.make_float(item.float_value)
        value_mod.FieldKind.text:
            return json.make_string_copy(item.text_value.as_str())
        value_mod.FieldKind.reference:
            var ref_obj = json.make_object()
            ref_obj.set_string("$asset", item.text_value.as_str())
            return ref_obj
    return json.make_null()


function authored_node_to_json(node: AuthoredNode, v2: bool) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("id", node.id.as_str())
    if not v2 or node.has_parent_key:
        if node.has_parent:
            obj.set_string("parent", node.parent_id.as_str())
        else:
            obj.set_null("parent")
    if not v2 or node.has_name:
        obj.set_string("name", node.name.as_str())
    if not v2 or node.has_enabled:
        obj.set_bool("enabled", node.local_enabled)
    var comps = json.make_array()
    var cindex: ptr_uint = 0
    while cindex < node.components.len():
        let cp = node.components.get(cindex) else:
            break
        let comp = unsafe: read(cp)
        var comp_obj = json.make_object()
        comp_obj.set_string("id", comp.id.as_str())
        comp_obj.set_string("type", comp.type_id.as_str())
        var fields_obj = json.make_object()
        var findex: ptr_uint = 0
        while findex < comp.fields.len():
            let fp = comp.fields.get(findex) else:
                break
            let field = unsafe: read(fp)
            fields_obj.set(field.id.as_str(), authored_field_value_json(field.value))
            findex += 1
        comp_obj.set("fields", fields_obj)
        comps.push(comp_obj)
        cindex += 1
    obj.set("components", comps)
    return obj


function authored_overrides_to_json(overrides: vec.Vec[AuthoredOverride]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < overrides.len():
        let op = overrides.get(index) else:
            break
        let item = unsafe: read(op)
        var obj = json.make_object()
        obj.set("path", nested_string_vec_to_json(item.path))
        obj.set_string("node", item.node.as_str())
        obj.set_string("component", item.component.as_str())
        obj.set_string("field", item.field.as_str())
        obj.set("value", item.value_json.clone())
        arr.push(obj)
        index += 1
    return arr


function authored_instances_to_json(instances: vec.Vec[AuthoredInstance]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < instances.len():
        let ip = instances.get(index) else:
            break
        let inst = unsafe: read(ip)
        var obj = json.make_object()
        obj.set_string("id", inst.id.as_str())
        if inst.has_parent_key:
            if inst.has_parent:
                obj.set_string("parent", inst.parent_id.as_str())
            else:
                obj.set_null("parent")
        if inst.uses_inline:
            var inline_obj = json.make_object()
            var nodes_arr = json.make_array()
            var nindex: ptr_uint = 0
            while nindex < inst.inline_nodes.len():
                let np = inst.inline_nodes.get(nindex) else:
                    break
                nodes_arr.push(authored_node_to_json(unsafe: read(np), true))
                nindex += 1
            inline_obj.set("nodes", nodes_arr)
            inline_obj.set("instances", authored_instances_to_json(inst.inline_instances))
            inline_obj.set("overrides", authored_overrides_to_json(inst.inline_overrides))
            obj.set("inline", inline_obj)
        else:
            obj.set_string("scene", inst.scene_ref.as_str())
        arr.push(obj)
        index += 1
    return arr


public function scene_document_to_json(document: AuthoredScene) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", document.format.as_str())
    root.set_string("id", document.id.as_str())
    let v2 = document.format.as_str().equal(SCENE_FORMAT_V2)
    if v2 and document.has_base:
        root.set_string("base", document.base_id.as_str())
    var nodes_arr = json.make_array()
    var index: ptr_uint = 0
    while index < document.nodes.len():
        let np = document.nodes.get(index) else:
            break
        nodes_arr.push(authored_node_to_json(unsafe: read(np), v2))
        index += 1
    root.set("nodes", nodes_arr)
    if v2:
        root.set("instances", authored_instances_to_json(document.instances))
        root.set("overrides", authored_overrides_to_json(document.overrides))
    return root


public function clone_scene_document_authored(
    document: AuthoredScene,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[AuthoredScene, errors.RuntimeError]:
    var root = scene_document_to_json(document)
    defer: root.release()
    var rendered = json.render_json(root)
    defer: rendered.release()
    var parsed = json.parse_json(rendered.as_str()) else as failure:
        return Result[AuthoredScene, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    return parse_scene_document_authored(ptr_of(parsed), registry)


public function scene_catalog_add(
    catalog: ref[SceneCatalog],
    document: AuthoredScene,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[bool, errors.RuntimeError]:
    match catalog.find_scene_index(document.id.as_str()):
        Option.some:
            return comp_fail[bool]("BOBA_DUPLICATE_ID", "duplicate scene id in catalog")
        Option.none:
            pass
    var cloned = try clone_scene_document_authored(document, registry)
    catalog.entries.push(SceneCatalogEntry(
        id = string.String.from_str(cloned.id.as_str()),
        document = cloned,
    ))
    return Result[bool, errors.RuntimeError].success(value = true)


public function encode_node_address(path: span[str], local_id: str) -> string.String:
    if path.len == 0:
        return string.String.from_str(local_id)
    var result = string.String.create()
    result.append(RESERVED_FLAT_PREFIX)
    var index: ptr_uint = 0
    while index < path.len:
        let segment = unsafe: read(path.data + index)
        fmt_mod.append_ptr_uint(ref_of(result), segment.len)
        result.push_byte(58)
        result.append(segment)
        index += 1
    fmt_mod.append_ptr_uint(ref_of(result), local_id.len)
    result.push_byte(58)
    result.append(local_id)
    return result


public function encode_node_path_vec(path: vec.Vec[string.String], local_id: str) -> string.String:
    if path.len() == 0:
        return string.String.from_str(local_id)
    var result = string.String.create()
    result.append(RESERVED_FLAT_PREFIX)
    var index: ptr_uint = 0
    while index < path.len():
        let item_ptr = path.get(index) else:
            break
        let segment = unsafe: read(item_ptr).as_str()
        fmt_mod.append_ptr_uint(ref_of(result), segment.len)
        result.push_byte(58)
        result.append(segment)
        index += 1
    fmt_mod.append_ptr_uint(ref_of(result), local_id.len)
    result.push_byte(58)
    result.append(local_id)
    return result


function release_string_vec_inline(path: ref[vec.Vec[string.String]]) -> void:
    var index: ptr_uint = 0
    while index < path.len():
        let item = path.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    path.release()


public function release_path_vec(path: ref[vec.Vec[string.String]]) -> void:
    release_string_vec_inline(ref_of(path))


function path_eq_vec_vec(left: vec.Vec[string.String], right: vec.Vec[string.String]) -> bool:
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


function path_eq_vec_span(left: vec.Vec[string.String], right: span[str]) -> bool:
    if left.len() != right.len:
        return false
    var index: ptr_uint = 0
    while index < left.len():
        let lp = left.get(index) else:
            return false
        if not unsafe: read(lp).as_str().equal(unsafe: read(right.data + index)):
            return false
        index += 1
    return true


function path_starts_with_vec(left: vec.Vec[string.String], prefix: vec.Vec[string.String]) -> bool:
    if left.len() < prefix.len():
        return false
    var index: ptr_uint = 0
    while index < prefix.len():
        let lp = left.get(index) else:
            return false
        let pp = prefix.get(index) else:
            return false
        if not unsafe: read(lp).as_str().equal(unsafe: read(pp).as_str()):
            return false
        index += 1
    return true


function clone_string_vec(source: vec.Vec[string.String]) -> vec.Vec[string.String]:
    var result = vec.Vec[string.String].with_capacity(source.len())
    var index: ptr_uint = 0
    while index < source.len():
        let item = source.get(index) else:
            break
        result.push(string.String.from_str(unsafe: read(item).as_str()))
        index += 1
    return result


function append_string_vec(dest: ref[vec.Vec[string.String]], source: vec.Vec[string.String]) -> void:
    var index: ptr_uint = 0
    while index < source.len():
        let item = source.get(index) else:
            break
        dest.push(string.String.from_str(unsafe: read(item).as_str()))
        index += 1


function make_path_with_segment(base: vec.Vec[string.String], segment: str) -> vec.Vec[string.String]:
    var result = clone_string_vec(base)
    result.push(string.String.from_str(segment))
    return result


function path_to_display(path: vec.Vec[string.String]) -> string.String:
    var result = string.String.create()
    result.push_byte(91)
    var index: ptr_uint = 0
    while index < path.len():
        if index > 0:
            result.append(", ")
        let item = path.get(index) else:
            break
        result.push_byte(34)
        result.append(unsafe: read(item).as_str())
        result.push_byte(34)
        index += 1
    result.push_byte(93)
    return result


struct ResolveBudgets:
    nodes: ptr_uint
    components: ptr_uint
    overrides: ptr_uint
    instances: ptr_uint


struct ResolveStack:
    docs: vec.Vec[string.String]
    edges: vec.Vec[string.String]


struct WorkField:
    id: string.String
    value: value_mod.FieldValue
    layers: vec.Vec[ProvenanceLayer]


struct WorkComponent:
    id: string.String
    type_id: string.String
    fields: vec.Vec[WorkField]


struct WorkNode:
    path: vec.Vec[string.String]
    local_id: string.String
    flat_id: string.String
    name: string.String
    local_enabled: bool
    has_parent: bool
    parent_flat_id: string.String
    source_document: string.String
    components: vec.Vec[WorkComponent]


struct WorkInstanceRef:
    id: string.String
    has_parent: bool
    parent_local_id: string.String
    child_index: ptr_uint


struct WorkScope:
    path: vec.Vec[string.String]
    nodes: vec.Vec[WorkNode]
    instances: vec.Vec[WorkInstanceRef]


struct WorkArena:
    scopes: vec.Vec[WorkScope]
    origins: vec.Vec[DocumentOrigin]


extending ResolveStack:
    public static function create() -> ResolveStack:
        return ResolveStack(
            docs = vec.Vec[string.String].create(),
            edges = vec.Vec[string.String].create(),
        )

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.docs.len():
            let item = this.docs.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.docs.release()
        index = 0
        while index < this.edges.len():
            let item = this.edges.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.edges.release()

    public function find_doc(doc_id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.docs.len():
            let item = this.docs.get(index) else:
                break
            if unsafe: read(item).as_str().equal(doc_id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public editable function push(doc_id: str, edge_label: str) -> void:
        this.docs.push(string.String.from_str(doc_id))
        this.edges.push(string.String.from_str(edge_label))

    public editable function pop_last() -> void:
        match this.docs.pop():
            Option.some as item:
                item.value.release()
            Option.none:
                pass
        match this.edges.pop():
            Option.some as item:
                item.value.release()
            Option.none:
                pass

    public function cycle_message(doc_id: str, from_index: ptr_uint, closing_edge: str) -> string.String:
        var message = string.String.create()
        message.append("scene dependency cycle: ")
        let start_ptr = this.docs.get(from_index) else:
            message.append(doc_id)
            return message
        message.append(unsafe: read(start_ptr).as_str())
        var index = from_index + 1z
        while index < this.docs.len():
            let edge_ptr = this.edges.get(index) else:
                break
            let doc_ptr = this.docs.get(index) else:
                break
            message.append(" --")
            message.append(unsafe: read(edge_ptr).as_str())
            message.append("--> ")
            message.append(unsafe: read(doc_ptr).as_str())
            index += 1
        message.append(" --")
        message.append(closing_edge)
        message.append("--> ")
        message.append(doc_id)
        return message

    public function cycle_uses_only_base(from_index: ptr_uint, closing_edge: str) -> bool:
        if not closing_edge.equal("base"):
            return false
        var index = from_index + 1z
        while index < this.docs.len():
            let edge_ptr = this.edges.get(index) else:
                break
            if not unsafe: read(edge_ptr).as_str().equal("base"):
                return false
            index += 1
        return true


extending WorkField:
    public editable function release() -> void:
        this.id.release()
        this.value.release()
        var index: ptr_uint = 0
        while index < this.layers.len():
            let item = this.layers.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.layers.release()


extending WorkComponent:
    public editable function release() -> void:
        this.id.release()
        this.type_id.release()
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.fields.release()


extending WorkNode:
    public editable function release() -> void:
        release_string_vec_inline(ref_of(this.path))
        this.local_id.release()
        this.flat_id.release()
        this.name.release()
        this.parent_flat_id.release()
        this.source_document.release()
        var index: ptr_uint = 0
        while index < this.components.len():
            let item = this.components.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.components.release()


extending WorkInstanceRef:
    public editable function release() -> void:
        this.id.release()
        this.parent_local_id.release()


extending WorkScope:
    public editable function release() -> void:
        release_string_vec_inline(ref_of(this.path))
        var index: ptr_uint = 0
        while index < this.nodes.len():
            let item = this.nodes.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.nodes.release()
        index = 0
        while index < this.instances.len():
            let item = this.instances.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.instances.release()


extending WorkArena:
    public static function create() -> WorkArena:
        return WorkArena(
            scopes = vec.Vec[WorkScope].create(),
            origins = vec.Vec[DocumentOrigin].create(),
        )

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.scopes.len():
            let item = this.scopes.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.scopes.release()
        index = 0
        while index < this.origins.len():
            let item = this.origins.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.origins.release()


function clone_layer(layer: ProvenanceLayer) -> ProvenanceLayer:
    return ProvenanceLayer(
        kind = string.String.from_str(layer.kind.as_str()),
        document_id = string.String.from_str(layer.document_id.as_str()),
        owner_document = string.String.from_str(layer.owner_document.as_str()),
        path = clone_string_vec(layer.path),
        node = string.String.from_str(layer.node.as_str()),
        component = string.String.from_str(layer.component.as_str()),
        field = string.String.from_str(layer.field.as_str()),
        value = layer.value.clone(),
        explicit = layer.explicit,
        masked = layer.masked,
        writable = layer.writable,
    )


function make_layer(
    kind: str,
    document_id: str,
    owner_document: str,
    path: vec.Vec[string.String],
    node: str,
    component: str,
    field: str,
    item: value_mod.FieldValue,
    explicit: bool,
    writable: bool,
) -> ProvenanceLayer:
    return ProvenanceLayer(
        kind = string.String.from_str(kind),
        document_id = string.String.from_str(document_id),
        owner_document = string.String.from_str(owner_document),
        path = clone_string_vec(path),
        node = string.String.from_str(node),
        component = string.String.from_str(component),
        field = string.String.from_str(field),
        value = item.clone(),
        explicit = explicit,
        masked = false,
        writable = writable,
    )


function arena_add_scope(arena: ref[WorkArena], scope_path: vec.Vec[string.String]) -> ptr_uint:
    arena.scopes.push(WorkScope(
        path = clone_string_vec(scope_path),
        nodes = vec.Vec[WorkNode].create(),
        instances = vec.Vec[WorkInstanceRef].create(),
    ))
    return arena.scopes.len() - 1z


function scope_lookup_by_path(
    arena: ref[WorkArena],
    start_scope: ptr_uint,
    path: vec.Vec[string.String],
) -> Option[ptr_uint]:
    var current = start_scope
    var index: ptr_uint = 0
    while index < path.len():
        let seg_ptr = path.get(index) else:
            return Option[ptr_uint].none()
        let seg = unsafe: read(seg_ptr).as_str()
        let scope_ptr = arena.scopes.get(current) else:
            return Option[ptr_uint].none()
        let scope = unsafe: read(scope_ptr)
        var found: ptr_uint = 0
        var has_found = false
        var inst_index: ptr_uint = 0
        while inst_index < scope.instances.len():
            let ip = scope.instances.get(inst_index) else:
                break
            let inst = unsafe: read(ip)
            if inst.id.as_str().equal(seg):
                found = inst.child_index
                has_found = true
                break
            inst_index += 1
        if not has_found:
            return Option[ptr_uint].none()
        current = found
        index += 1
    return Option[ptr_uint].some(value = current)


function component_type_present(node: WorkNode, type_id: str) -> bool:
    var index: ptr_uint = 0
    while index < node.components.len():
        let cp = node.components.get(index) else:
            break
        if unsafe: read(cp).type_id.as_str().equal(type_id):
            return true
        index += 1
    return false


function validate_work_node_components(
    node: WorkNode,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Option[errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < node.components.len():
        let cp = node.components.get(index) else:
            break
        let comp = unsafe: read(cp)
        let def_ptr = unsafe: read(registry).find_component(comp.type_id.as_str()) else:
            return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                "BOBA_UNKNOWN_TYPE",
                "scene references unknown component type",
            ))
        var earlier: ptr_uint = 0
        while earlier < index:
            let ep = node.components.get(earlier) else:
                break
            if unsafe: read(ep).type_id.as_str().equal(comp.type_id.as_str()):
                return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                    "BOBA_DUPLICATE_COMPONENT",
                    "node has two components of one type",
                ))
            earlier += 1
        let reqs = unsafe: read(def_ptr).requires
        var rindex: ptr_uint = 0
        while rindex < reqs.len():
            let rp = reqs.get(rindex) else:
                break
            let required_type = unsafe: read(rp).as_str()
            var found = false
            var scan: ptr_uint = 0
            while scan < node.components.len():
                let sp = node.components.get(scan) else:
                    break
                if unsafe: read(sp).type_id.as_str().equal(required_type):
                    found = true
                    break
                scan += 1
            if not found:
                return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                    "BOBA_MISSING_REQUIREMENT",
                    "node does not satisfy component requirements",
                ))
            rindex += 1
        let conflicts = unsafe: read(def_ptr).conflicts
        var cindex: ptr_uint = 0
        while cindex < conflicts.len():
            let cp2 = conflicts.get(cindex) else:
                break
            let conflict_type = unsafe: read(cp2).as_str()
            var scan: ptr_uint = 0
            while scan < node.components.len():
                let sp = node.components.get(scan) else:
                    break
                if unsafe: read(sp).type_id.as_str().equal(conflict_type):
                    return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
                        "BOBA_COMPONENT_CONFLICT",
                        "node has conflicting components",
                    ))
                scan += 1
            cindex += 1
        index += 1
    return Option[errors.RuntimeError].none()


function find_authored_field_index(component: AuthoredComponent, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < component.fields.len():
        let fp = component.fields.get(index) else:
            break
        if unsafe: read(fp).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function build_work_node(
    authored_node: ptr[AuthoredNode],
    doc_id: str,
    layer_prefix: vec.Vec[string.String],
    scope_path: vec.Vec[string.String],
    registry: ptr[schema_mod.SchemaRegistry],
    budgets: ref[ResolveBudgets],
) -> Result[WorkNode, errors.RuntimeError]:
    let node = unsafe: read(authored_node)
    if budgets.nodes >= MAX_RESOLVED_NODES:
        var message = string.String.create()
        message.append("expanded node budget exceeded (")
        fmt_mod.append_ptr_uint(ref_of(message), MAX_RESOLVED_NODES)
        message.append(") while resolving document '")
        message.append(doc_id)
        message.append("'")
        return comp_fail_owned[WorkNode]("BOBA_EXPANSION_LIMIT", message)
    budgets.nodes += 1z
    var flat_id = encode_node_path_vec(scope_path, node.id.as_str())
    var result = WorkNode(
        path = clone_string_vec(scope_path),
        local_id = string.String.from_str(node.id.as_str()),
        flat_id = flat_id,
        name = string.String.from_str(node.name.as_str()),
        local_enabled = node.local_enabled,
        has_parent = false,
        parent_flat_id = string.String.create(),
        source_document = string.String.from_str(doc_id),
        components = vec.Vec[WorkComponent].create(),
    )
    var completed = false
    defer:
        if not completed:
            result.release()
    var comp_index: ptr_uint = 0
    while comp_index < node.components.len():
        if budgets.components >= MAX_COMPONENT_WORK:
            var message = string.String.create()
            message.append("component work budget exceeded while resolving document '")
            message.append(doc_id)
            message.append("' node '")
            message.append(node.id.as_str())
            message.append("'")
            return comp_fail_owned[WorkNode]("BOBA_EXPANSION_LIMIT", message)
        budgets.components += 1z
        let acp = node.components.get(comp_index) else:
            break
        let authored_comp = unsafe: read(acp)
        let def_ptr = unsafe: read(registry).find_component(authored_comp.type_id.as_str()) else:
            var message = string.String.create()
            message.append("scene document '")
            message.append(doc_id)
            message.append("': unknown component type '")
            message.append(authored_comp.type_id.as_str())
            message.append("'")
            return comp_fail_owned[WorkNode]("BOBA_UNKNOWN_TYPE", message)
        var work_comp = WorkComponent(
            id = string.String.from_str(authored_comp.id.as_str()),
            type_id = string.String.from_str(authored_comp.type_id.as_str()),
            fields = vec.Vec[WorkField].create(),
        )
        var comp_completed = false
        defer:
            if not comp_completed:
                work_comp.release()
        let def_fields = unsafe: read(def_ptr).fields
        var field_index: ptr_uint = 0
        while field_index < def_fields.len():
            let fdp = def_fields.get(field_index) else:
                break
            let field_def = unsafe: read(fdp)
            var field_id = field_def.id.as_str()
            let authored_field_opt = find_authored_field_index(authored_comp, field_id)
            var field_value: value_mod.FieldValue
            var layer: ProvenanceLayer
            match authored_field_opt:
                Option.some as af_index:
                    let afp = authored_comp.fields.get(af_index.value) else:
                        break
                    let af = unsafe: read(afp)
                    field_value = af.value.clone()
                    layer = make_layer(
                        "authored", doc_id, doc_id, layer_prefix,
                        node.id.as_str(), authored_comp.id.as_str(), field_id,
                        af.value, true, field_def.editable,
                    )
                Option.none:
                    if not field_def.has_default:
                        var message = string.String.create()
                        message.append("scene document '")
                        message.append(doc_id)
                        message.append("': missing required field '")
                        message.append(field_id)
                        message.append("'")
                        return comp_fail_owned[WorkNode]("BOBA_MISSING_FIELD", message)
                    field_value = field_def.default_value.clone()
                    layer = make_layer(
                        "default", doc_id, doc_id, layer_prefix,
                        node.id.as_str(), authored_comp.id.as_str(), field_id,
                        field_def.default_value, false, field_def.editable,
                    )
            var field_layers = vec.Vec[ProvenanceLayer].create()
            field_layers.push(layer)
            work_comp.fields.push(WorkField(
                id = string.String.from_str(field_id),
                value = field_value,
                layers = field_layers,
            ))
            field_index += 1
        result.components.push(work_comp)
        comp_completed = true
        comp_index += 1
    match validate_work_node_components(result, registry):
        Option.some as issue:
            return Result[WorkNode, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    completed = true
    return Result[WorkNode, errors.RuntimeError].success(value = result)


function resolve_new_node_parents(
    arena: ref[WorkArena],
    scope_index: ptr_uint,
    authored_nodes: vec.Vec[AuthoredNode],
    start_node_index: ptr_uint,
    doc_id: str,
) -> Result[bool, errors.RuntimeError]:
    var offset: ptr_uint = 0
    while offset < authored_nodes.len():
        let anp = authored_nodes.get(offset) else:
            break
        let authored_node = unsafe: read(anp)
        let node_idx = start_node_index + offset
        let scope_ptr = arena.scopes.get(scope_index) else:
            return comp_fail[bool]("BOBA_INTERNAL", "work scope missing")
        let scope = unsafe: read(scope_ptr)
        let work_node_ptr = scope.nodes.get(node_idx) else:
            return comp_fail[bool]("BOBA_INTERNAL", "work node missing")
        if authored_node.has_parent:
            if authored_node.parent_id.as_str().equal(authored_node.id.as_str()):
                var message = string.String.create()
                message.append("scene document '")
                message.append(doc_id)
                message.append("': node '")
                message.append(authored_node.id.as_str())
                message.append("' cannot parent itself")
                return comp_fail_owned[bool]("BOBA_INVALID_PARENT", message)
            var parent_local = string.String.create()
            var found_parent = false
            var scan: ptr_uint = 0
            while scan < scope.nodes.len():
                let sp = scope.nodes.get(scan) else:
                    break
                if unsafe: read(sp).local_id.as_str().equal(authored_node.parent_id.as_str()):
                    parent_local.assign(unsafe: read(sp).local_id.as_str())
                    found_parent = true
                    break
                scan += 1
            if not found_parent:
                var message = string.String.create()
                message.append("scene document '")
                message.append(doc_id)
                message.append("': node '")
                message.append(authored_node.id.as_str())
                message.append("' references invalid parent '")
                message.append(authored_node.parent_id.as_str())
                message.append("'")
                parent_local.release()
                return comp_fail_owned[bool]("BOBA_INVALID_PARENT", message)
            var parent_flat = encode_node_path_vec(scope.path, parent_local.as_str())
            unsafe:
                read(work_node_ptr).has_parent = true
                read(work_node_ptr).parent_flat_id.release()
                read(work_node_ptr).parent_flat_id = parent_flat
            parent_local.release()
        offset += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function lookup_local_node_index(scope: WorkScope, local_id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < scope.nodes.len():
        let np = scope.nodes.get(index) else:
            break
        if unsafe: read(np).local_id.as_str().equal(local_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function scope_has_local_node(scope: WorkScope, local_id: str) -> bool:
    var found = false
    let index_opt = lookup_local_node_index(scope, local_id)
    match index_opt:
        Option.some as payload:
            let _ = payload.value
            found = true
        Option.none:
            pass
    return found


function scope_has_instance(scope: WorkScope, id: str) -> bool:
    var index: ptr_uint = 0
    while index < scope.instances.len():
        let ip = scope.instances.get(index) else:
            break
        if unsafe: read(ip).id.as_str().equal(id):
            return true
        index += 1
    return false


function attach_subtree_roots(
    arena: ref[WorkArena],
    scope_index: ptr_uint,
    attach: bool,
    parent_flat_id: str,
) -> void:
    let scope_ptr = arena.scopes.get(scope_index) else:
        return
    let scope = unsafe: read(scope_ptr)
    var index: ptr_uint = 0
    while index < scope.nodes.len():
        let np = scope.nodes.get(index) else:
            break
        if attach and not unsafe: read(np).has_parent:
            unsafe:
                read(np).has_parent = true
                read(np).parent_flat_id.release()
                read(np).parent_flat_id = string.String.from_str(parent_flat_id)
        index += 1
    var inst_index: ptr_uint = 0
    while inst_index < scope.instances.len():
        let ip = scope.instances.get(inst_index) else:
            break
        let child_index = unsafe: read(ip).child_index
        attach_subtree_roots(ref_of(arena), child_index, attach, parent_flat_id)
        inst_index += 1


function find_work_component_index(node: WorkNode, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < node.components.len():
        let cp = node.components.get(index) else:
            break
        if unsafe: read(cp).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function find_work_field_index(component: WorkComponent, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < component.fields.len():
        let fp = component.fields.get(index) else:
            break
        if unsafe: read(fp).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function apply_overrides(
    arena: ref[WorkArena],
    root_scope_index: ptr_uint,
    overrides: vec.Vec[AuthoredOverride],
    owner_doc_id: str,
    relative_prefix: vec.Vec[string.String],
    registry: ptr[schema_mod.SchemaRegistry],
    budgets: ref[ResolveBudgets],
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < overrides.len():
        if budgets.overrides >= MAX_OVERRIDE_WORK:
            var message = string.String.create()
            message.append("override work budget exceeded while resolving document '")
            message.append(owner_doc_id)
            message.append("'")
            return comp_fail_owned[bool]("BOBA_EXPANSION_LIMIT", message)
        budgets.overrides += 1z
        let op = overrides.get(index) else:
            break
        let ov = unsafe: read(op)
        let target_scope_opt = scope_lookup_by_path(ref_of(arena), root_scope_index, ov.path)
        let target_scope = target_scope_opt else:
            var message = string.String.create()
            message.append("document '")
            message.append(owner_doc_id)
            message.append("': override references missing instance path ")
            var display = path_to_display(ov.path)
            message.append(display.as_str())
            display.release()
            return comp_fail_owned[bool]("BOBA_MISSING_TARGET", message)
        let scope_ptr = arena.scopes.get(target_scope) else:
            return comp_fail[bool]("BOBA_INTERNAL", "override target scope missing")
        let scope = unsafe: read(scope_ptr)
        let node_index_opt = lookup_local_node_index(scope, ov.node.as_str())
        let node_index = node_index_opt else:
            var message = string.String.create()
            message.append("document '")
            message.append(owner_doc_id)
            message.append("': override references missing node '")
            message.append(ov.node.as_str())
            message.append("'")
            return comp_fail_owned[bool]("BOBA_MISSING_TARGET", message)
        let node_ptr = scope.nodes.get(node_index) else:
            return comp_fail[bool]("BOBA_INTERNAL", "override target node missing")
        let comp_index_opt = find_work_component_index(unsafe: read(node_ptr), ov.component.as_str())
        let comp_index = comp_index_opt else:
            var message = string.String.create()
            message.append("document '")
            message.append(owner_doc_id)
            message.append("': override references missing component '")
            message.append(ov.component.as_str())
            message.append("'")
            return comp_fail_owned[bool]("BOBA_MISSING_TARGET", message)
        let comp_ptr = unsafe: read(node_ptr).components.get(comp_index) else:
            return comp_fail[bool]("BOBA_INTERNAL", "override target component missing")
        let comp = unsafe: read(comp_ptr)
        let field_def_ptr = unsafe: read(registry).find_field(comp.type_id.as_str(), ov.field.as_str()) else:
            var message = string.String.create()
            message.append("document '")
            message.append(owner_doc_id)
            message.append("': override references unknown field '")
            message.append(ov.field.as_str())
            message.append("'")
            return comp_fail_owned[bool]("BOBA_UNKNOWN_FIELD", message)
        let field_def = unsafe: read(field_def_ptr)
        var value_copy = ov.value_json.clone()
        defer: value_copy.release()
        var decoded_value = value_mod.field_bool(false)
        match unsafe: read(registry).decode_field_value(
            comp.type_id.as_str(),
            ov.field.as_str(),
            ptr_of(value_copy),
            true,
        ):
            Result.success as payload:
                decoded_value.release()
                decoded_value = payload.value
            Result.failure as failure:
                var issue = failure.error
                var issue_code = issue.code
                var message = string.String.create()
                message.append("document '")
                message.append(owner_doc_id)
                message.append("': override path ")
                var display = path_to_display(ov.path)
                message.append(display.as_str())
                display.release()
                message.append(" node '")
                message.append(ov.node.as_str())
                message.append("' component '")
                message.append(ov.component.as_str())
                message.append("' field '")
                message.append(ov.field.as_str())
                message.append("': ")
                message.append(issue.message.as_str())
                issue.message.release()
                decoded_value.release()
                return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = issue_code,
                    message = message,
                ))
        let field_index_opt = find_work_field_index(comp, ov.field.as_str())
        let field_index = field_index_opt else:
            decoded_value.release()
            var message = string.String.create()
            message.append("document '")
            message.append(owner_doc_id)
            message.append("': override references missing field '")
            message.append(ov.field.as_str())
            message.append("'")
            return comp_fail_owned[bool]("BOBA_UNKNOWN_FIELD", message)
        let field_ptr = comp.fields.get(field_index) else:
            decoded_value.release()
            return comp_fail[bool]("BOBA_INTERNAL", "work field missing")
        var existing_layer: ptr_uint = 0
        while existing_layer < unsafe: read(field_ptr).layers.len():
            let lp = unsafe: read(field_ptr).layers.get(existing_layer) else:
                break
            unsafe: read(lp).masked = true
            existing_layer += 1
        var layer_path = clone_string_vec(relative_prefix)
        append_string_vec(ref_of(layer_path), ov.path)
        var layer = make_layer(
            "override", owner_doc_id, owner_doc_id, layer_path,
            ov.node.as_str(), ov.component.as_str(), ov.field.as_str(),
            decoded_value, true, field_def.editable,
        )
        release_string_vec_inline(ref_of(layer_path))
        unsafe:
            read(field_ptr).value.release()
            read(field_ptr).value = decoded_value.clone()
            read(field_ptr).layers.push(layer)
        decoded_value.release()
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


extending ResolveBudgets:
    public static function create() -> ResolveBudgets:
        return ResolveBudgets(nodes = 0z, components = 0z, overrides = 0z, instances = 0z)


function expand_instance_list(
    arena: ref[WorkArena],
    catalog: ptr[SceneCatalog],
    owner_doc_id: str,
    registry: ptr[schema_mod.SchemaRegistry],
    instances: vec.Vec[AuthoredInstance],
    scope_index: ptr_uint,
    scope_path: vec.Vec[string.String],
    relative_prefix: vec.Vec[string.String],
    stack: ref[ResolveStack],
    budgets: ref[ResolveBudgets],
    depth: ptr_uint,
    inline_depth: ptr_uint,
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < instances.len():
        let ip = instances.get(index) else:
            break
        let inst = unsafe: read(ip)
        let scope_ptr_before = arena.scopes.get(scope_index) else:
            return comp_fail[bool]("BOBA_INTERNAL", "work scope missing")
        let scope_before = unsafe: read(scope_ptr_before)
        if scope_has_local_node(scope_before, inst.id.as_str()) or scope_has_instance(scope_before, inst.id.as_str()):
            var message = string.String.create()
            message.append("document '")
            message.append(owner_doc_id)
            message.append("': duplicate local id or ambiguous shadowing for '")
            message.append(inst.id.as_str())
            message.append("'")
            return comp_fail_owned[bool]("BOBA_DUPLICATE_ID", message)
        if inst.has_parent:
            if not scope_has_local_node(scope_before, inst.parent_id.as_str()):
                var message = string.String.create()
                message.append("document '")
                message.append(owner_doc_id)
                message.append("': instance '")
                message.append(inst.id.as_str())
                message.append("' references invalid parent '")
                message.append(inst.parent_id.as_str())
                message.append("'")
                if scope_has_instance(scope_before, inst.parent_id.as_str()):
                    message.append("; cross-instance parenting is not supported")
                else:
                    message.append("; parent must be a local node in the containing scope")
                return comp_fail_owned[bool]("BOBA_INVALID_PARENT", message)
        if budgets.instances >= MAX_INSTANCE_EXPANSIONS:
            var message = string.String.create()
            message.append("instance expansion budget exceeded while resolving document '")
            message.append(owner_doc_id)
            message.append("'")
            return comp_fail_owned[bool]("BOBA_EXPANSION_LIMIT", message)
        budgets.instances += 1z
        var child_path = make_path_with_segment(scope_path, inst.id.as_str())
        var child_index: ptr_uint = 0
        var child_ok = false
        if inst.uses_inline:
            if inline_depth + 1z > MAX_INLINE_DEPTH:
                release_string_vec_inline(ref_of(child_path))
                return comp_fail[bool]("BOBA_EXPANSION_LIMIT", "inline definition depth exceeds limit")
            var child_prefix = make_path_with_segment(relative_prefix, inst.id.as_str())
            let inline_result = resolve_inline_scope(
                ref_of(arena), catalog, owner_doc_id, registry, ip,
                child_path, child_prefix, stack, budgets, depth + 1z, inline_depth + 1z,
            )
            release_string_vec_inline(ref_of(child_prefix))
            match inline_result:
                Result.success as payload:
                    child_index = payload.value
                    child_ok = true
                Result.failure as failure:
                    release_string_vec_inline(ref_of(child_path))
                    return Result[bool, errors.RuntimeError].failure(error = failure.error)
        else:
            let child_result = resolve_document_scope(
                ref_of(arena), catalog, inst.scene_ref.as_str(), child_path,
                "instance", registry, stack, budgets, depth + 1z,
            )
            match child_result:
                Result.success as payload:
                    child_index = payload.value
                    child_ok = true
                Result.failure as failure:
                    release_string_vec_inline(ref_of(child_path))
                    return Result[bool, errors.RuntimeError].failure(error = failure.error)
        release_string_vec_inline(ref_of(child_path))
        if not child_ok:
            return comp_fail[bool]("BOBA_INTERNAL", "instance child resolution failed")
        let scope_ptr = arena.scopes.get(scope_index) else:
            return comp_fail[bool]("BOBA_INTERNAL", "parent scope disappeared")
        let scope = unsafe: read(scope_ptr)
        var parent_local = string.String.create()
        if inst.has_parent:
            parent_local.assign(inst.parent_id.as_str())
        unsafe: read(scope_ptr).instances.push(WorkInstanceRef(
            id = string.String.from_str(inst.id.as_str()),
            has_parent = inst.has_parent,
            parent_local_id = parent_local,
            child_index = child_index,
        ))
        if inst.has_parent:
            var parent_flat = encode_node_path_vec(scope.path, inst.parent_id.as_str())
            attach_subtree_roots(ref_of(arena), child_index, true, parent_flat.as_str())
            parent_flat.release()
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function resolve_inline_scope(
    arena: ref[WorkArena],
    catalog: ptr[SceneCatalog],
    owner_doc_id: str,
    registry: ptr[schema_mod.SchemaRegistry],
    instance_ptr: ptr[AuthoredInstance],
    scope_path: vec.Vec[string.String],
    relative_prefix: vec.Vec[string.String],
    stack: ref[ResolveStack],
    budgets: ref[ResolveBudgets],
    depth: ptr_uint,
    inline_depth: ptr_uint,
) -> Result[ptr_uint, errors.RuntimeError]:
    if depth >= MAX_SCENE_DEPTH:
        var message = string.String.create()
        message.append("resolution depth limit exceeded while expanding inline definition in document '")
        message.append(owner_doc_id)
        message.append("'")
        return comp_fail_owned[ptr_uint]("BOBA_EXPANSION_LIMIT", message)
    let instance = unsafe: read(instance_ptr)
    let scope_index = arena_add_scope(ref_of(arena), scope_path)
    let scope_ptr = arena.scopes.get(scope_index) else:
        return comp_fail[ptr_uint]("BOBA_INTERNAL", "inline scope missing")
    let start_node_index = unsafe: read(scope_ptr).nodes.len()
    var node_index: ptr_uint = 0
    while node_index < instance.inline_nodes.len():
        let np = instance.inline_nodes.get(node_index) else:
            break
        var work_node = build_work_node(np, owner_doc_id, relative_prefix, scope_path, registry, budgets) else as failure:
            return Result[ptr_uint, errors.RuntimeError].failure(error = failure)
        let sptr = arena.scopes.get(scope_index) else:
            work_node.release()
            return comp_fail[ptr_uint]("BOBA_INTERNAL", "inline scope missing")
        unsafe: read(sptr).nodes.push(work_node)
        node_index += 1
    let parents_ok = try resolve_new_node_parents(
        ref_of(arena), scope_index, instance.inline_nodes, start_node_index, owner_doc_id,
    )
    let _ = parents_ok
    let expanded = try expand_instance_list(
        ref_of(arena), catalog, owner_doc_id, registry, instance.inline_instances,
        scope_index, scope_path, relative_prefix, stack, budgets, depth, inline_depth,
    )
    let _ = expanded
    let applied = try apply_overrides(
        ref_of(arena), scope_index, instance.inline_overrides, owner_doc_id,
        relative_prefix, registry, budgets,
    )
    let _ = applied
    return Result[ptr_uint, errors.RuntimeError].success(value = scope_index)


function resolve_document_scope(
    arena: ref[WorkArena],
    catalog: ptr[SceneCatalog],
    doc_id: str,
    scope_path: vec.Vec[string.String],
    edge_label: str,
    registry: ptr[schema_mod.SchemaRegistry],
    stack: ref[ResolveStack],
    budgets: ref[ResolveBudgets],
    depth: ptr_uint,
) -> Result[ptr_uint, errors.RuntimeError]:
    if depth >= MAX_SCENE_DEPTH:
        var message = string.String.create()
        message.append("resolution depth limit exceeded while resolving document '")
        message.append(doc_id)
        message.append("' (limit ")
        fmt_mod.append_ptr_uint(ref_of(message), MAX_SCENE_DEPTH)
        message.append(")")
        return comp_fail_owned[ptr_uint]("BOBA_EXPANSION_LIMIT", message)
    match stack.find_doc(doc_id):
        Option.some as cycle_index:
            let message = stack.cycle_message(doc_id, cycle_index.value, edge_label)
            var code = "BOBA_INSTANCE_CYCLE"
            if stack.cycle_uses_only_base(cycle_index.value, edge_label):
                code = "BOBA_INHERITANCE_CYCLE"
            return comp_fail_owned[ptr_uint](code, message)
        Option.none:
            pass
    let doc_ptr = catalog.find_scene(doc_id) else:
        var message = string.String.create()
        message.append("scene reference '")
        message.append(doc_id)
        message.append("' does not exist in the supplied catalog; check base and instance scene ids")
        return comp_fail_owned[ptr_uint]("BOBA_MISSING_REFERENCE", message)
    stack.push(doc_id, edge_label)
    defer: stack.pop_last()
    arena.origins.push(DocumentOrigin(
        document_id = string.String.from_str(doc_id),
        path = clone_string_vec(scope_path),
    ))
    let document = unsafe: read(doc_ptr)
    var scope_index: ptr_uint = 0
    if document.has_base:
        let base_index = resolve_document_scope(
            ref_of(arena), catalog, document.base_id.as_str(), scope_path,
            "base", registry, stack, budgets, depth + 1z,
        ) else as failure:
            return Result[ptr_uint, errors.RuntimeError].failure(error = failure)
        scope_index = base_index
    else:
        scope_index = arena_add_scope(ref_of(arena), scope_path)
    var layer_root = vec.Vec[string.String].create()
    defer: release_string_vec_inline(ref_of(layer_root))
    let scope_ptr = arena.scopes.get(scope_index) else:
        return comp_fail[ptr_uint]("BOBA_INTERNAL", "work scope missing")
    let start_node_index = unsafe: read(scope_ptr).nodes.len()
    var node_index: ptr_uint = 0
    while node_index < document.nodes.len():
        let np = document.nodes.get(node_index) else:
            break
        let authored_node = unsafe: read(np)
        let check_scope_ptr = arena.scopes.get(scope_index) else:
            return comp_fail[ptr_uint]("BOBA_INTERNAL", "work scope missing")
        let check_scope = unsafe: read(check_scope_ptr)
        if scope_has_local_node(check_scope, authored_node.id.as_str()) or
            scope_has_instance(check_scope, authored_node.id.as_str()):
            var message = string.String.create()
            message.append("document '")
            message.append(doc_id)
            message.append("': duplicate local id or ambiguous shadowing for '")
            message.append(authored_node.id.as_str())
            message.append("'")
            return comp_fail_owned[ptr_uint]("BOBA_DUPLICATE_ID", message)
        var work_node = build_work_node(np, doc_id, layer_root, scope_path, registry, budgets) else as failure:
            return Result[ptr_uint, errors.RuntimeError].failure(error = failure)
        let sptr = arena.scopes.get(scope_index) else:
            work_node.release()
            return comp_fail[ptr_uint]("BOBA_INTERNAL", "work scope missing")
        unsafe: read(sptr).nodes.push(work_node)
        node_index += 1
    let parents_ok = try resolve_new_node_parents(
        ref_of(arena), scope_index, document.nodes, start_node_index, doc_id,
    )
    let _ = parents_ok
    let expanded = try expand_instance_list(
        ref_of(arena), catalog, doc_id, registry, document.instances,
        scope_index, scope_path, layer_root, stack, budgets, depth, 0z,
    )
    let _ = expanded
    let applied = try apply_overrides(
        ref_of(arena), scope_index, document.overrides, doc_id,
        layer_root, registry, budgets,
    )
    let _ = applied
    return Result[ptr_uint, errors.RuntimeError].success(value = scope_index)


function release_resolved_meta_prov(
    meta: ref[vec.Vec[ResolvedNodeMeta]],
    provenance: ref[vec.Vec[FieldProvenance]],
) -> void:
    var index: ptr_uint = 0
    while index < meta.len():
        let item = meta.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    meta.release()
    index = 0
    while index < provenance.len():
        let item = provenance.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    provenance.release()


function collect_work_scope(
    arena: ref[WorkArena],
    scope_index: ptr_uint,
    flat: ref[scene_mod.SceneSpec],
    meta: ref[vec.Vec[ResolvedNodeMeta]],
    provenance: ref[vec.Vec[FieldProvenance]],
) -> void:
    let scope_ptr = arena.scopes.get(scope_index) else:
        return
    let scope = unsafe: read(scope_ptr)
    var node_index: ptr_uint = 0
    while node_index < scope.nodes.len():
        let np = scope.nodes.get(node_index) else:
            break
        let work_node = unsafe: read(np)
        var scene_node = scene_mod.SceneNode(
            id = string.String.from_str(work_node.flat_id.as_str()),
            has_parent = work_node.has_parent,
            parent_id = string.String.create(),
            name = string.String.from_str(work_node.name.as_str()),
            local_enabled = work_node.local_enabled,
            components = vec.Vec[scene_mod.SceneComponent].create(),
        )
        if work_node.has_parent:
            scene_node.parent_id.release()
            scene_node.parent_id = string.String.from_str(work_node.parent_flat_id.as_str())
        meta.push(ResolvedNodeMeta(
            path = clone_string_vec(work_node.path),
            local_id = string.String.from_str(work_node.local_id.as_str()),
            flat_id = string.String.from_str(work_node.flat_id.as_str()),
            source_document = string.String.from_str(work_node.source_document.as_str()),
        ))
        var comp_index: ptr_uint = 0
        while comp_index < work_node.components.len():
            let cp = work_node.components.get(comp_index) else:
                break
            let work_comp = unsafe: read(cp)
            var scene_comp = scene_mod.SceneComponent(
                id = string.String.from_str(work_comp.id.as_str()),
                type_id = string.String.from_str(work_comp.type_id.as_str()),
                fields = vec.Vec[scene_mod.SceneField].create(),
            )
            var field_index: ptr_uint = 0
            while field_index < work_comp.fields.len():
                let fp = work_comp.fields.get(field_index) else:
                    break
                let work_field = unsafe: read(fp)
                scene_comp.fields.push(scene_mod.SceneField(
                    id = string.String.from_str(work_field.id.as_str()),
                    value = work_field.value.clone(),
                ))
                var layers = vec.Vec[ProvenanceLayer].create()
                var layer_index: ptr_uint = 0
                while layer_index < work_field.layers.len():
                    let lp = work_field.layers.get(layer_index) else:
                        break
                    layers.push(clone_layer(unsafe: read(lp)))
                    layer_index += 1
                provenance.push(FieldProvenance(
                    path = clone_string_vec(work_node.path),
                    node = string.String.from_str(work_node.local_id.as_str()),
                    component = string.String.from_str(work_comp.id.as_str()),
                    type_id = string.String.from_str(work_comp.type_id.as_str()),
                    field = string.String.from_str(work_field.id.as_str()),
                    flat_id = string.String.from_str(work_node.flat_id.as_str()),
                    effective_value = work_field.value.clone(),
                    layers = layers,
                ))
                field_index += 1
            scene_node.components.push(scene_comp)
            comp_index += 1
        flat.nodes.push(scene_node)
        node_index += 1
    var inst_index: ptr_uint = 0
    while inst_index < scope.instances.len():
        let ip = scope.instances.get(inst_index) else:
            break
        collect_work_scope(ref_of(arena), unsafe: read(ip).child_index, ref_of(flat), ref_of(meta), ref_of(provenance))
        inst_index += 1


function build_resolved_scene(
    arena: ref[WorkArena],
    root_scope_index: ptr_uint,
    source_scene_id: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ResolvedScene, errors.RuntimeError]:
    var flat = scene_mod.SceneSpec.create()
    var flat_transferred = false
    defer:
        if not flat_transferred:
            flat.release()
    flat.id.release()
    flat.id = string.String.from_str(source_scene_id)
    var meta = vec.Vec[ResolvedNodeMeta].create()
    var provenance = vec.Vec[FieldProvenance].create()
    var prov_completed = false
    defer:
        if not prov_completed:
            release_resolved_meta_prov(ref_of(meta), ref_of(provenance))
    collect_work_scope(ref_of(arena), root_scope_index, ref_of(flat), ref_of(meta), ref_of(provenance))
    var flat_json = scene_mod.scene_to_json(flat)
    defer: flat_json.release()
    var rendered = json.render_json(flat_json)
    defer: rendered.release()
    var parsed = json.parse_json(rendered.as_str()) else as failure:
        return Result[ResolvedScene, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    let validated = scene_mod.parse_scene_document(ptr_of(parsed), registry)
    match validated:
        Result.failure as failure:
            return Result[ResolvedScene, errors.RuntimeError].failure(error = failure.error)
        Result.success as payload:
            var resolved_flat = payload.value
            flat.release()
            flat_transferred = true
            var resolved = ResolvedScene(
                source_scene_id = string.String.from_str(source_scene_id),
                scene = resolved_flat,
                nodes_meta = vec.Vec[ResolvedNodeMeta].create(),
                provenance = vec.Vec[FieldProvenance].create(),
                document_origins = vec.Vec[DocumentOrigin].create(),
            )
            resolved.nodes_meta.release()
            resolved.nodes_meta = meta
            resolved.provenance.release()
            resolved.provenance = provenance
            var oi: ptr_uint = 0
            while oi < arena.origins.len():
                let op = arena.origins.get(oi) else:
                    break
                let origin = unsafe: read(op)
                resolved.document_origins.push(DocumentOrigin(
                    document_id = string.String.from_str(origin.document_id.as_str()),
                    path = clone_string_vec(origin.path),
                ))
                oi += 1
            prov_completed = true
            return Result[ResolvedScene, errors.RuntimeError].success(value = resolved)


public function resolve_scene_catalog(
    catalog: ptr[SceneCatalog],
    scene_id: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ResolvedScene, errors.RuntimeError]:
    let found = unsafe: read(catalog).find_scene(scene_id)
    if found == null:
        var message = string.String.create()
        message.append("scene document '")
        message.append(scene_id)
        message.append("' was not found in the supplied catalog")
        return comp_fail_owned[ResolvedScene]("BOBA_MISSING_REFERENCE", message)
    var arena = WorkArena.create()
    defer: arena.release()
    var stack = ResolveStack.create()
    defer: stack.release()
    var budgets = ResolveBudgets.create()
    var root_path = vec.Vec[string.String].create()
    defer: release_string_vec_inline(ref_of(root_path))
    let scope_result = resolve_document_scope(
        ref_of(arena), catalog, scene_id, root_path, "",
        registry, ref_of(stack), ref_of(budgets), 0z,
    )
    let root_scope = scope_result else as failure:
        return Result[ResolvedScene, errors.RuntimeError].failure(error = failure)
    return build_resolved_scene(ref_of(arena), root_scope, scene_id, registry)


function compare_vec_span(path: vec.Vec[string.String], target: span[str]) -> bool:
    if path.len() != target.len:
        return false
    var index: ptr_uint = 0
    while index < path.len():
        let item = path.get(index) else:
            return false
        if not unsafe: read(item).as_str().equal(unsafe: read(target.data + index)):
            return false
        index += 1
    return true


extending ResolvedScene:
    public function find_meta_index(path: span[str], local_id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.nodes_meta.len():
            let mp = this.nodes_meta.get(index) else:
                break
            let item = unsafe: read(mp)
            if compare_vec_span(item.path, path) and item.local_id.as_str().equal(local_id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_meta_index_vec(path: vec.Vec[string.String], local_id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.nodes_meta.len():
            let mp = this.nodes_meta.get(index) else:
                break
            let item = unsafe: read(mp)
            if path_eq_vec_vec(item.path, path) and item.local_id.as_str().equal(local_id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_provenance_vec(
        path: vec.Vec[string.String],
        node: str,
        component: str,
        field: str,
    ) -> Option[ptr[FieldProvenance]]:
        var index: ptr_uint = 0
        while index < this.provenance.len():
            let pp = this.provenance.get(index) else:
                break
            let item = unsafe: read(pp)
            if path_eq_vec_vec(item.path, path) and
                item.node.as_str().equal(node) and
                item.component.as_str().equal(component) and
                item.field.as_str().equal(field):
                return Option[ptr[FieldProvenance]].some(value = pp)
            index += 1
        return Option[ptr[FieldProvenance]].none()

    public function find_flat_node_id_vec(path: vec.Vec[string.String], local_id: str) -> Option[string.String]:
        let index_opt = this.find_meta_index_vec(path, local_id)
        let index = index_opt else:
            return Option[string.String].none()
        let mp = this.nodes_meta.get(index) else:
            return Option[string.String].none()
        return Option[string.String].some(value = string.String.from_str(unsafe: read(mp).flat_id.as_str()))

    public function find_flat_node_id(path: span[str], local_id: str) -> Option[string.String]:
        let index_opt = this.find_meta_index(path, local_id)
        let index = index_opt else:
            return Option[string.String].none()
        let mp = this.nodes_meta.get(index) else:
            return Option[string.String].none()
        return Option[string.String].some(value = string.String.from_str(unsafe: read(mp).flat_id.as_str()))

    public function find_provenance_index(
        path: span[str],
        node: str,
        component: str,
        field: str,
    ) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.provenance.len():
            let pp = this.provenance.get(index) else:
                break
            let item = unsafe: read(pp)
            if compare_vec_span(item.path, path) and
                item.node.as_str().equal(node) and
                item.component.as_str().equal(component) and
                item.field.as_str().equal(field):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_provenance(
        path: span[str],
        node: str,
        component: str,
        field: str,
    ) -> Option[ptr[FieldProvenance]]:
        let index_opt = this.find_provenance_index(path, node, component, field)
        let index = index_opt else:
            return Option[ptr[FieldProvenance]].none()
        let item = this.provenance.get(index) else:
            return Option[ptr[FieldProvenance]].none()
        return Option[ptr[FieldProvenance]].some(value = item)

    public editable function take_scene() -> scene_mod.SceneSpec:
        var result = this.scene
        this.scene = scene_mod.SceneSpec.create()
        return result

    public function find_world_node_vec(
        world: ref[world_mod.World],
        path: vec.Vec[string.String],
        local_id: str,
    ) -> Option[world_mod.NodeHandle]:
        var flat_opt = this.find_flat_node_id_vec(path, local_id)
        var flat_id = flat_opt else:
            return Option[world_mod.NodeHandle].none()
        let handle = world.find_node(flat_id.as_str())
        flat_id.release()
        return handle

    public editable function instantiate_into(world: ref[world_mod.World]) -> Result[bool, errors.RuntimeError]:
        return world.instantiate_scene(this.scene)

    public function find_world_node(
        world: ref[world_mod.World],
        path: span[str],
        local_id: str,
    ) -> Option[world_mod.NodeHandle]:
        var flat_opt = this.find_flat_node_id(path, local_id)
        var flat_id = flat_opt else:
            return Option[world_mod.NodeHandle].none()
        let handle = world.find_node(flat_id.as_str())
        flat_id.release()
        return handle


public function field_value_to_json(item: value_mod.FieldValue) -> json.JsonValue:
    return authored_field_value_json(item)


public function provenance_layer_to_json(layer: ProvenanceLayer) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("kind", layer.kind.as_str())
    obj.set_string("document", layer.document_id.as_str())
    obj.set_string("owner", layer.owner_document.as_str())
    obj.set("path", nested_string_vec_to_json(layer.path))
    obj.set_string("node", layer.node.as_str())
    obj.set_string("component", layer.component.as_str())
    obj.set_string("field", layer.field.as_str())
    obj.set("value", authored_field_value_json(layer.value))
    obj.set_bool("explicit", layer.explicit)
    obj.set_bool("masked", layer.masked)
    obj.set_bool("writable", layer.writable)
    var source = json.make_object()
    source.set_bool("available", false)
    source.set_string("detail", SOURCE_UNAVAILABLE_DETAIL)
    obj.set("source", source)
    return obj


public function field_provenance_to_json(record: FieldProvenance) -> json.JsonValue:
    var obj = json.make_object()
    obj.set("path", nested_string_vec_to_json(record.path))
    obj.set_string("node", record.node.as_str())
    obj.set_string("component", record.component.as_str())
    obj.set_string("type", record.type_id.as_str())
    obj.set_string("field", record.field.as_str())
    obj.set_string("flat_id", record.flat_id.as_str())
    var value_json = authored_field_value_json(record.effective_value)
    obj.set("value", value_json.clone())
    obj.set("effective_value", value_json)
    var layers = json.make_array()
    var masked = json.make_array()
    var winning_index: long = -1
    var index: ptr_uint = 0
    while index < record.layers.len():
        let lp = record.layers.get(index) else:
            break
        let item = unsafe: read(lp)
        let layer_json = provenance_layer_to_json(item)
        layers.push(layer_json.clone())
        if item.masked:
            masked.push(layer_json)
        else:
            winning_index = long<-index
        index += 1
    obj.set("layers", layers)
    obj.set("masked_assignments", masked)
    if winning_index >= 0:
        let wp = record.layers.get(ptr_uint<-winning_index)
        if wp != null:
            let winning = unsafe: read(wp)
            obj.set("winning_layer", provenance_layer_to_json(winning))
            obj.set_string("source_document", winning.owner_document.as_str())
            obj.set_bool("writable", winning.writable)
        else:
            obj.set_null("winning_layer")
            obj.set_string("source_document", "")
            obj.set_bool("writable", false)
    else:
        obj.set_null("winning_layer")
        obj.set_string("source_document", "")
        obj.set_bool("writable", false)
    var source = json.make_object()
    source.set_bool("available", false)
    source.set_string("detail", SOURCE_UNAVAILABLE_DETAIL)
    obj.set("source", source)
    return obj


function find_meta_by_flat_id(resolved: ResolvedScene, flat_id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < resolved.nodes_meta.len():
        let mp = resolved.nodes_meta.get(index) else:
            break
        if unsafe: read(mp).flat_id.as_str().equal(flat_id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function resolved_scene_view_to_json(resolved: ResolvedScene, limit: ptr_uint) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", scene_mod.SCENE_FORMAT)
    root.set_string("id", resolved.scene.id.as_str())
    let total = resolved.scene.nodes.len()
    root.set_int("node_count", long<-total)
    var nodes = json.make_array()
    var index: ptr_uint = 0
    while index < total:
        if index >= limit:
            break
        let np = resolved.scene.nodes.get(index) else:
            break
        let node = unsafe: read(np)
        var node_obj = json.make_object()
        node_obj.set_string("id", node.id.as_str())
        var meta_opt = find_meta_by_flat_id(resolved, node.id.as_str())
        match meta_opt:
            Option.some as meta_index:
                let mp = resolved.nodes_meta.get(meta_index.value) else:
                    break
                let meta = unsafe: read(mp)
                var address = json.make_object()
                address.set("path", nested_string_vec_to_json(meta.path))
                address.set_string("node", meta.local_id.as_str())
                node_obj.set("address", address)
                node_obj.set_string("local_id", meta.local_id.as_str())
                node_obj.set_string("flat_id", node.id.as_str())
                var origin = json.make_object()
                origin.set_string("document", meta.source_document.as_str())
                node_obj.set("origin", origin)
            Option.none:
                pass
        node_obj.set_string("name", node.name.as_str())
        node_obj.set_bool("enabled", node.local_enabled)
        if node.has_parent:
            node_obj.set_string("parent", node.parent_id.as_str())
        else:
            node_obj.set_null("parent")
        var comps = json.make_array()
        var cindex: ptr_uint = 0
        while cindex < node.components.len():
            let cp = node.components.get(cindex) else:
                break
            let comp = unsafe: read(cp)
            var comp_obj = json.make_object()
            comp_obj.set_string("id", comp.id.as_str())
            comp_obj.set_string("type", comp.type_id.as_str())
            var fields = json.make_object()
            var findex: ptr_uint = 0
            while findex < comp.fields.len():
                let fp = comp.fields.get(findex) else:
                    break
                let field = unsafe: read(fp)
                fields.set(field.id.as_str(), authored_field_value_json(field.value))
                findex += 1
            comp_obj.set("fields", fields)
            comps.push(comp_obj)
            cindex += 1
        node_obj.set("components", comps)
        nodes.push(node_obj)
        index += 1
    root.set_bool("truncated", total > limit)
    root.set("nodes", nodes)
    return root
