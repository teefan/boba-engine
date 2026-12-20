## Versioned authoring scene documents (boba.scene.v1).

import std.map as map_mod
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.schema as schema
import boba.runtime.value as value


public const SCENE_FORMAT: str = "boba.scene.v1"
public const MAX_SCENE_NODES: ptr_uint = 65536z
public const MAX_SCENE_COMPONENTS: ptr_uint = 4096z


public struct SceneField:
    id: string.String
    value: value.FieldValue


public struct SceneComponent:
    id: string.String
    type_id: string.String
    fields: vec.Vec[SceneField]


public struct SceneNode:
    id: string.String
    has_parent: bool
    parent_id: string.String
    name: string.String
    local_enabled: bool
    components: vec.Vec[SceneComponent]


public struct SceneSpec:
    format: string.String
    id: string.String
    nodes: vec.Vec[SceneNode]


extending SceneField:
    public editable function release() -> void:
        this.id.release()
        this.value.release()


extending SceneComponent:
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


extending SceneNode:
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


extending SceneSpec:
    public static function create() -> SceneSpec:
        return SceneSpec(
            format = string.String.from_str(SCENE_FORMAT),
            id = string.String.create(),
            nodes = vec.Vec[SceneNode].create(),
        )

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.nodes.len():
            let item = this.nodes.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.nodes.release()
        this.format.release()
        this.id.release()

    public function find_node_index(id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.nodes.len():
            let item = this.nodes.get(index) else:
                break
            if unsafe: read(item).id.as_str().equal(id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()


public function scene_component_index(component: SceneComponent, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < component.fields.len():
        let item = component.fields.get(index) else:
            break
        if unsafe: read(item).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function scene_node_component_index(node: SceneNode, id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < node.components.len():
        let item = node.components.get(index) else:
            break
        if unsafe: read(item).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


public function scene_field_index(component: SceneComponent, id: str) -> Option[ptr_uint]:
    return scene_component_index(component, id)


function document_failure[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(
        error = errors.make_runtime_error(code, message),
    )


function check_allowed_keys(obj: ptr[json.JsonValue], allowed: span[str], context: str) -> Option[errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return Option[errors.RuntimeError].some(value = errors.make_runtime_error(
            "BOBA_DOCUMENT_TYPE",
            "document object expected",
        ))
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
            return Option[errors.RuntimeError].some(value = errors.RuntimeError(
                code = string.String.from_str("BOBA_DOCUMENT_FIELD"),
                message = message,
            ))
        index += 1
    return Option[errors.RuntimeError].none()


function required_string(obj: ptr[json.JsonValue], key: str, context: str) -> Result[string.String, errors.RuntimeError]:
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
                return document_failure[string.String]("BOBA_DOCUMENT_FIELD", "required string field is empty")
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


function optional_string(obj: ptr[json.JsonValue], key: str, default_value: str) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(default_value))
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return document_failure[string.String]("BOBA_DOCUMENT_TYPE", "expected string field")


function optional_bool(obj: ptr[json.JsonValue], key: str, default_value: bool) -> Result[bool, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[bool, errors.RuntimeError].success(value = default_value)
    match unsafe: read(field).as_bool():
        Option.some as parsed:
            return Result[bool, errors.RuntimeError].success(value = parsed.value)
        Option.none:
            return document_failure[bool]("BOBA_DOCUMENT_TYPE", "expected boolean field")


function parse_component(
    obj: ptr[json.JsonValue],
    registry: ptr[schema.SchemaRegistry],
    context: str,
) -> Result[SceneComponent, errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return document_failure[SceneComponent]("BOBA_DOCUMENT_TYPE", "component must be an object")
    let keys = array[str, 3]("id", "type", "fields")
    match check_allowed_keys(obj, keys.as_span(), context):
        Option.some as issue:
            return Result[SceneComponent, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    let id = try required_string(obj, "id", context)
    let type_id = try required_string(obj, "type", context)
    var component = SceneComponent(
        id = id,
        type_id = type_id,
        fields = vec.Vec[SceneField].create(),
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
        return Result[SceneComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_UNKNOWN_TYPE"),
            message = message,
        ))
    let fields_ptr = unsafe: read(obj).get_object("fields") else:
        return document_failure[SceneComponent]("BOBA_DOCUMENT_FIELD", "component requires a fields object")
    var fields_obj = fields_ptr
    var fild_index: ptr_uint = 0
    while fild_index < unsafe: read(fields_obj).object_len():
        let entry_ptr = unsafe: read(fields_obj).object_entries.get(fild_index) else:
            break
        let field_id = unsafe: read(entry_ptr).key.as_str()
        if unsafe: read(registry).find_field(component.type_id.as_str(), field_id) == null:
            var message = string.String.create()
            message.append(context)
            message.append(": unknown field '")
            message.append(field_id)
            message.append("'")
            return Result[SceneComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_UNKNOWN_FIELD"),
                message = message,
            ))
        fild_index += 1
    let definition_fields = unsafe: read(definition).fields
    var def_index: ptr_uint = 0
    while def_index < definition_fields.len():
        let field_def_ptr = definition_fields.get(def_index) else:
            break
        let field_def = unsafe: read(field_def_ptr)
        let field_id = field_def.id.as_str()
        var field_value: value.FieldValue
        let provided = unsafe: read(fields_obj).get(field_id)
        if provided != null:
            match unsafe: read(registry).decode_field_value(
                component.type_id.as_str(),
                field_id,
                provided,
                false,
            ):
                Result.success as payload:
                    field_value = payload.value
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
                    return Result[SceneComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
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
                return Result[SceneComponent, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_MISSING_FIELD"),
                    message = message,
                ))
            field_value = field_def.default_value.clone()
        component.fields.push(SceneField(
            id = string.String.from_str(field_id),
            value = field_value,
        ))
        def_index += 1
    completed = true
    return Result[SceneComponent, errors.RuntimeError].success(value = component)


function parse_node(
    obj: ptr[json.JsonValue],
    registry: ptr[schema.SchemaRegistry],
    index: ptr_uint,
) -> Result[SceneNode, errors.RuntimeError]:
    var context = string.String.create()
    context.append("scene node[")
    context.append_format("")
    var context_text = "scene node"
    context.release()
    if not unsafe: read(obj).is_object():
        return document_failure[SceneNode]("BOBA_DOCUMENT_TYPE", "node must be an object")
    let keys = array[str, 5]("id", "parent", "name", "enabled", "components")
    match check_allowed_keys(obj, keys.as_span(), context_text):
        Option.some as issue:
            return Result[SceneNode, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var id = try required_string(obj, "id", context_text)
    var has_parent = false
    var parent_id = string.String.create()
    let parent_field = unsafe: read(obj).get("parent")
    if parent_field != null:
        if not unsafe: read(parent_field).is_null():
            match unsafe: read(parent_field).as_string():
                Option.some as parsed:
                    if parsed.value.len == 0:
                        id.release()
                        parent_id.release()
                        return document_failure[SceneNode]("BOBA_DOCUMENT_FIELD", "parent id must not be empty")
                    has_parent = true
                    parent_id.assign(parsed.value)
                Option.none:
                    id.release()
                    parent_id.release()
                    return document_failure[SceneNode]("BOBA_DOCUMENT_TYPE", "parent must be a string or null")
    var name = try optional_string(obj, "name", id.as_str())
    var local_enabled = try optional_bool(obj, "enabled", true)
    var node = SceneNode(
        id = id,
        has_parent = has_parent,
        parent_id = parent_id,
        name = name,
        local_enabled = local_enabled,
        components = vec.Vec[SceneComponent].create(),
    )
    var completed = false
    defer:
        if not completed:
            node.release()
    let components_field = unsafe: read(obj).get("components")
    if components_field != null:
        if not unsafe: read(components_field).is_array():
            return document_failure[SceneNode]("BOBA_DOCUMENT_TYPE", "components must be an array")
        var comp_index: ptr_uint = 0
        while comp_index < unsafe: read(components_field).array_len():
            if comp_index >= MAX_SCENE_COMPONENTS:
                return document_failure[SceneNode]("BOBA_LIMIT", "scene component count exceeds limit")
            let item = unsafe: read(components_field).array_get(comp_index) else:
                break
            var component = try parse_component(item, registry, "scene component")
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
                return document_failure[SceneNode]("BOBA_DUPLICATE_ID", "duplicate component id in node")
            node.components.push(component)
            comp_index += 1
    completed = true
    return Result[SceneNode, errors.RuntimeError].success(value = node)


public function parse_scene_document(
    root: ptr[json.JsonValue],
    registry: ptr[schema.SchemaRegistry],
) -> Result[SceneSpec, errors.RuntimeError]:
    if not unsafe: read(root).is_object():
        return document_failure[SceneSpec]("BOBA_DOCUMENT_TYPE", "scene document root must be an object")
    let keys = array[str, 3]("format", "id", "nodes")
    match check_allowed_keys(root, keys.as_span(), "scene document"):
        Option.some as issue:
            return Result[SceneSpec, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var scene = SceneSpec.create()
    var seen_ids = map_mod.Map[str, bool].create()
    defer: seen_ids.release()
    var completed = false
    defer:
        if not completed:
            scene.release()
    var format_value = try required_string(root, "format", "scene document")
    if not format_value.as_str().equal(SCENE_FORMAT):
        var message = string.String.create()
        message.append("unsupported scene format '")
        message.append(format_value.as_str())
        message.append("' (expected ")
        message.append(SCENE_FORMAT)
        message.append(")")
        format_value.release()
        return Result[SceneSpec, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_FORMAT_VERSION"),
            message = message,
        ))
    scene.format.release()
    scene.format = format_value
    scene.id.release()
    scene.id = try required_string(root, "id", "scene document")
    let nodes_field = unsafe: read(root).get_array("nodes") else:
        return document_failure[SceneSpec]("BOBA_DOCUMENT_FIELD", "scene requires a nodes array")
    var nodes_array = nodes_field
    var node_index: ptr_uint = 0
    while node_index < unsafe: read(nodes_array).array_len():
        if node_index >= MAX_SCENE_NODES:
            return document_failure[SceneSpec]("BOBA_LIMIT", "scene node count exceeds limit")
        let item = unsafe: read(nodes_array).array_get(node_index) else:
            break
        var node = try parse_node(item, registry, node_index)
        if seen_ids.contains(node.id.as_str()):
            node.release()
            return document_failure[SceneSpec]("BOBA_DUPLICATE_ID", "duplicate scene node id")
        seen_ids.set(node.id.as_str(), true)
        scene.nodes.push(node)
        node_index += 1
    var index_by_id = map_mod.Map[str, ptr_uint].with_capacity(scene.nodes.len())
    defer: index_by_id.release()
    var map_index: ptr_uint = 0
    while map_index < scene.nodes.len():
        let node_ptr = scene.nodes.get(map_index) else:
            break
        let node = unsafe: read(node_ptr)
        let _ = index_by_id.set(node.id.as_str(), map_index)
        map_index += 1
    var states = vec.Vec[ubyte].with_capacity(scene.nodes.len())
    var state_fill: ptr_uint = 0
    while state_fill < scene.nodes.len():
        states.push(0)
        state_fill += 1
    defer: states.release()
    var path = vec.Vec[ptr_uint].create()
    defer: path.release()
    var validate_index: ptr_uint = 0
    while validate_index < scene.nodes.len():
        let state_ptr = states.get(validate_index) else:
            break
        if unsafe: read(state_ptr) == 2:
            validate_index += 1
            continue
        path.clear()
        var current = validate_index
        while true:
            let cur_state_ptr = states.get(current) else:
                break
            let cur_state = unsafe: read(cur_state_ptr)
            if cur_state == 1:
                return document_failure[SceneSpec]("BOBA_PARENT_CYCLE", "scene parent chain contains a cycle")
            if cur_state == 2:
                break
            unsafe: read(cur_state_ptr) = 1
            path.push(current)
            let node_ptr = scene.nodes.get(current) else:
                break
            let node = unsafe: read(node_ptr)
            if not node.has_parent:
                break
            if node.parent_id.as_str().equal(node.id.as_str()):
                return document_failure[SceneSpec]("BOBA_PARENT_CYCLE", "scene node cannot parent itself")
            let parent_lookup = index_by_id.get(node.parent_id.as_str()) else:
                var message = string.String.create()
                message.append("scene node '")
                message.append(node.id.as_str())
                message.append("' references missing parent '")
                message.append(node.parent_id.as_str())
                message.append("'")
                return Result[SceneSpec, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_MISSING_PARENT"),
                    message = message,
                ))
            current = unsafe: read(parent_lookup)
        var path_index: ptr_uint = 0
        while path_index < path.len():
            let visited_idx_ptr = path.get(path_index) else:
                break
            let visited_idx = unsafe: read(visited_idx_ptr)
            let visited_state = states.get(visited_idx) else:
                break
            unsafe: read(visited_state) = 2
            path_index += 1
        validate_index += 1
    completed = true
    return Result[SceneSpec, errors.RuntimeError].success(value = scene)


function field_value_json(item: value.FieldValue) -> json.JsonValue:
    match item.kind:
        value.FieldKind.boolean:
            return json.make_bool(item.bool_value)
        value.FieldKind.integer:
            return json.make_int(item.int_value)
        value.FieldKind.enum_:
            return json.make_int(item.int_value)
        value.FieldKind.floating:
            return json.make_float(item.float_value)
        value.FieldKind.text:
            return json.make_string_copy(item.text_value.as_str())
        value.FieldKind.reference:
            var ref_obj = json.make_object()
            ref_obj.set_string("$asset", item.text_value.as_str())
            return ref_obj
    return json.make_null()


public function scene_to_json(scene: SceneSpec) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", scene.format.as_str())
    root.set_string("id", scene.id.as_str())
    var nodes_array = json.make_array()
    var node_index: ptr_uint = 0
    while node_index < scene.nodes.len():
        let node_ptr = scene.nodes.get(node_index) else:
            break
        let node = unsafe: read(node_ptr)
        var node_obj = json.make_object()
        node_obj.set_string("id", node.id.as_str())
        if node.has_parent:
            node_obj.set_string("parent", node.parent_id.as_str())
        else:
            node_obj.set_null("parent")
        node_obj.set_string("name", node.name.as_str())
        node_obj.set_bool("enabled", node.local_enabled)
        var components_array = json.make_array()
        var comp_index: ptr_uint = 0
        while comp_index < node.components.len():
            let comp_ptr = node.components.get(comp_index) else:
                break
            let comp = unsafe: read(comp_ptr)
            var comp_obj = json.make_object()
            comp_obj.set_string("id", comp.id.as_str())
            comp_obj.set_string("type", comp.type_id.as_str())
            var fields_obj = json.make_object()
            var field_index: ptr_uint = 0
            while field_index < comp.fields.len():
                let field_ptr = comp.fields.get(field_index) else:
                    break
                let field = unsafe: read(field_ptr)
                fields_obj.set(field.id.as_str(), field_value_json(field.value))
                field_index += 1
            comp_obj.set("fields", fields_obj)
            components_array.push(comp_obj)
            comp_index += 1
        node_obj.set("components", components_array)
        nodes_array.push(node_obj)
        node_index += 1
    root.set("nodes", nodes_array)
    return root
