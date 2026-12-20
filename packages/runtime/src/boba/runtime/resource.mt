## Typed reusable resources: strict boba.resource.v1 parsing, immutable
## catalog generations, variant resolution with provenance, typed lookup,
## strong-reference validation and deterministic simulation snapshots.

import std.fmt as fmt_mod
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public const RESOURCE_FORMAT: str = "boba.resource.v1"
public const RESOURCE_SNAPSHOT_FORMAT: str = "boba.resources.v1"
public const MAX_RESOURCE_DEPTH: ptr_uint = 32z
public const MAX_RESOURCE_COUNT: ptr_uint = 4096z
public const MAX_REFERENCE_WORK: ptr_uint = 65536z
public const MAX_REFERENCE_EDGES: ptr_uint = 16384z


public struct AuthoredResourceField:
    id: string.String
    value: value_mod.FieldValue


public struct AuthoredResource:
    format: string.String
    id: string.String
    type_id: string.String
    has_base: bool
    base_id: string.String
    fields: vec.Vec[AuthoredResourceField]


public struct ResourceCatalogEntry:
    id: string.String
    type_id: string.String
    source_path: string.String
    document: AuthoredResource


public struct ResourceCatalog:
    entries: vec.Vec[ResourceCatalogEntry]


public struct ResourceProvenanceLayer:
    kind: string.String
    owner_resource: string.String
    field_id: string.String
    value: value_mod.FieldValue
    explicit: bool
    masked: bool
    writable: bool


public struct ResolvedResourceField:
    id: string.String
    type_id: string.String
    value: value_mod.FieldValue
    layers: vec.Vec[ResourceProvenanceLayer]


public struct ResolvedResource:
    id: string.String
    type_id: string.String
    has_base: bool
    base_id: string.String
    fields: vec.Vec[ResolvedResourceField]


extending AuthoredResourceField:
    public editable function release() -> void:
        this.id.release()
        this.value.release()


extending AuthoredResource:
    public editable function release() -> void:
        this.format.release()
        this.id.release()
        this.type_id.release()
        this.base_id.release()
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.fields.release()


extending ResourceCatalogEntry:
    public editable function release() -> void:
        this.id.release()
        this.type_id.release()
        this.source_path.release()
        this.document.release()


extending ResourceCatalog:
    public static function create() -> ResourceCatalog:
        return ResourceCatalog(entries = vec.Vec[ResourceCatalogEntry].create())

    public editable function release() -> void:
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.entries.release()

    public function find_entry_index(id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                break
            if unsafe: read(item).id.as_str().equal(id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_entry(id: str) -> ptr[ResourceCatalogEntry]?:
        let index = this.find_entry_index(id) else:
            return null
        return this.entries.get(index)

    public function find_document(id: str) -> ptr[AuthoredResource]?:
        let entry = this.find_entry(id) else:
            return null
        return ptr_of(unsafe: read(entry).document)

    public function resolve_typed(
        resource_id: str,
        expected_type: str,
        registry: ptr[schema_mod.SchemaRegistry],
    ) -> Result[ResolvedResource, errors.RuntimeError]:
        var resolved = resolve_resource_catalog(ptr_of(this), resource_id, registry) else as failure:
            return Result[ResolvedResource, errors.RuntimeError].failure(error = failure)
        if not resolved.type_id.as_str().equal(expected_type):
            var message = string.String.create()
            message.append("resource '")
            message.append(resource_id)
            message.append("' has type '")
            message.append(resolved.type_id.as_str())
            message.append("' but expected type '")
            message.append(expected_type)
            message.append("'")
            resolved.release()
            return res_fail_owned[ResolvedResource]("BOBA_RESOURCE_WRONG_TYPE", message)
        return Result[ResolvedResource, errors.RuntimeError].success(value = resolved)


extending ResourceProvenanceLayer:
    public editable function release() -> void:
        this.kind.release()
        this.owner_resource.release()
        this.field_id.release()
        this.value.release()


extending ResolvedResourceField:
    public editable function release() -> void:
        this.id.release()
        this.type_id.release()
        this.value.release()
        var index: ptr_uint = 0
        while index < this.layers.len():
            let item = this.layers.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.layers.release()


extending ResolvedResource:
    public editable function release() -> void:
        this.id.release()
        this.type_id.release()
        this.base_id.release()
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.fields.release()

    public function find_field_index(field_id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            if unsafe: read(item).id.as_str().equal(field_id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_field(field_id: str) -> ptr[ResolvedResourceField]?:
        let index = this.find_field_index(field_id) else:
            return null
        return this.fields.get(index)


function res_fail[T](code: str, message: str) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(
        error = errors.make_runtime_error(code, message),
    )


function res_fail_owned[T](code: str, message: string.String) -> Result[T, errors.RuntimeError]:
    return Result[T, errors.RuntimeError].failure(
        error = errors.RuntimeError(
            code = string.String.from_str(code),
            message = message,
        ),
    )


function check_allowed(obj: ptr[json.JsonValue], allowed: span[str], context: str) -> Result[bool, errors.RuntimeError]:
    if not unsafe: read(obj).is_object():
        return res_fail[bool]("BOBA_DOCUMENT_TYPE", "object expected")
    var index: ptr_uint = 0
    while index < unsafe: read(obj).object_len():
        let entry = unsafe: read(obj).object_entries.get(index) else:
            break
        let key = unsafe: read(entry).key.as_str()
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
            return res_fail_owned[bool]("BOBA_DOCUMENT_FIELD", message)
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function req_string(obj: ptr[json.JsonValue], key: str, context: str) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        var message = string.String.create()
        message.append(context)
        message.append(": missing required field '")
        message.append(key)
        message.append("'")
        return res_fail_owned[string.String]("BOBA_DOCUMENT_FIELD", message)
    match unsafe: read(field).as_string():
        Option.some as parsed:
            if parsed.value.len == 0:
                var message = string.String.create()
                message.append(context)
                message.append(": field '")
                message.append(key)
                message.append("' must not be empty")
                return res_fail_owned[string.String]("BOBA_DOCUMENT_FIELD", message)
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            var message = string.String.create()
            message.append(context)
            message.append(": field '")
            message.append(key)
            message.append("' must be a string")
            return res_fail_owned[string.String]("BOBA_DOCUMENT_TYPE", message)


public function field_value_to_json(item: value_mod.FieldValue) -> json.JsonValue:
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
            var obj = json.make_object()
            obj.set_string("$asset", item.text_value.as_str())
            return obj
    return json.make_null()


public function resource_document_to_json(document: AuthoredResource) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", document.format.as_str())
    root.set_string("id", document.id.as_str())
    root.set_string("type", document.type_id.as_str())
    if document.has_base:
        root.set_string("base", document.base_id.as_str())
    var fields = json.make_object()
    var index: ptr_uint = 0
    while index < document.fields.len():
        let fp = document.fields.get(index) else:
            break
        let field = unsafe: read(fp)
        fields.set(field.id.as_str(), field_value_to_json(field.value))
        index += 1
    root.set("fields", fields)
    return root


public function parse_resource_document_authored(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[AuthoredResource, errors.RuntimeError]:
    if not unsafe: read(root).is_object():
        return res_fail[AuthoredResource]("BOBA_DOCUMENT_TYPE", "resource document root must be an object")
    let keys = array[str, 5]("format", "id", "type", "base", "fields")
    let checked_keys = try check_allowed(root, keys.as_span(), "resource document")
    let _ = checked_keys
    var format_value = try req_string(root, "format", "resource document")
    if not format_value.as_str().equal(RESOURCE_FORMAT):
        var message = string.String.create()
        message.append("unsupported resource format '")
        message.append(format_value.as_str())
        message.append("' (expected ")
        message.append(RESOURCE_FORMAT)
        message.append(")")
        format_value.release()
        return res_fail_owned[AuthoredResource]("BOBA_FORMAT_VERSION", message)
    var resource = AuthoredResource(
        format = format_value,
        id = try req_string(root, "id", "resource document"),
        type_id = try req_string(root, "type", "resource document"),
        has_base = false,
        base_id = string.String.create(),
        fields = vec.Vec[AuthoredResourceField].create(),
    )
    var completed = false
    defer:
        if not completed:
            resource.release()
    let base_field = unsafe: read(root).get("base")
    if base_field != null:
        match unsafe: read(base_field).as_string():
            Option.some as parsed:
                if parsed.value.len == 0:
                    return res_fail[AuthoredResource]("BOBA_DOCUMENT_FIELD", "resource base id must not be empty")
                resource.has_base = true
                resource.base_id.release()
                resource.base_id = string.String.from_str(parsed.value)
            Option.none:
                return res_fail[AuthoredResource]("BOBA_DOCUMENT_TYPE", "resource base must be a string")
    let resource_type = unsafe: read(registry).find_resource_type(resource.type_id.as_str()) else:
        var message = string.String.create()
        message.append("resource '")
        message.append(resource.id.as_str())
        message.append("' uses unknown resource type '")
        message.append(resource.type_id.as_str())
        message.append("'")
        return res_fail_owned[AuthoredResource]("BOBA_RESOURCE_TYPE", message)
    let _ = resource_type
    let fields_field = unsafe: read(root).get("fields") else:
        return res_fail[AuthoredResource]("BOBA_DOCUMENT_FIELD", "resource document requires fields object")
    if not unsafe: read(fields_field).is_object():
        return res_fail[AuthoredResource]("BOBA_DOCUMENT_TYPE", "resource fields must be an object")
    if unsafe: read(fields_field).object_len() >= 1024:
        return res_fail[AuthoredResource]("BOBA_LIMIT", "resource field count exceeds limit")
    var entry_index: ptr_uint = 0
    while entry_index < unsafe: read(fields_field).object_len():
        let entry = unsafe: read(fields_field).object_entries.get(entry_index) else:
            break
        let field_id = unsafe: read(entry).key.as_str()
        let field_def = unsafe: read(registry).find_resource_field(resource.type_id.as_str(), field_id) else:
            var message = string.String.create()
            message.append("resource '")
            message.append(resource.id.as_str())
            message.append("': unknown field '")
            message.append(field_id)
            message.append("'")
            return res_fail_owned[AuthoredResource]("BOBA_UNKNOWN_FIELD", message)
        let field_ptr = unsafe: ptr_of(read(entry).value)
        var decoded = unsafe: read(registry).decode_field_value_for_resource(
            resource.type_id.as_str(), field_id, field_ptr, false,
        ) else as failure:
            var issue = failure
            var message = string.String.create()
            message.append("resource '")
            message.append(resource.id.as_str())
            message.append("' field '")
            message.append(field_id)
            message.append("': ")
            message.append(issue.message.as_str())
            var issue_code = string.String.from_str(issue.code.as_str())
            issue.release()
            return Result[AuthoredResource, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = issue_code,
                message = message,
            ))
        let _ = field_def
        resource.fields.push(AuthoredResourceField(
            id = string.String.from_str(field_id),
            value = decoded,
        ))
        entry_index += 1
    completed = true
    return Result[AuthoredResource, errors.RuntimeError].success(value = resource)


public function clone_resource_document_authored(
    document: AuthoredResource,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[AuthoredResource, errors.RuntimeError]:
    var root = resource_document_to_json(document)
    defer: root.release()
    var rendered = json.render_json(root)
    defer: rendered.release()
    var parsed = json.parse_json(rendered.as_str()) else as failure:
        return Result[AuthoredResource, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    return parse_resource_document_authored(ptr_of(parsed), registry)


public function resource_catalog_add(
    catalog: ref[ResourceCatalog],
    document: AuthoredResource,
    registry: ptr[schema_mod.SchemaRegistry],
    source_path: str,
) -> Result[bool, errors.RuntimeError]:
    let existing_entry = catalog.find_entry(document.id.as_str())
    if existing_entry != null:
        var message = string.String.create()
        message.append("duplicate resource id '")
        message.append(document.id.as_str())
        message.append("' in '")
        message.append(unsafe: read(existing_entry).source_path.as_str())
        message.append("' and '")
        message.append(source_path)
        message.append("'")
        return res_fail_owned[bool]("BOBA_DUPLICATE_ID", message)
    if catalog.entries.len() >= MAX_RESOURCE_COUNT:
        return res_fail[bool]("BOBA_LIMIT", "resource count exceeds limit")
    var cloned = try clone_resource_document_authored(document, registry)
    catalog.entries.push(ResourceCatalogEntry(
        id = string.String.from_str(cloned.id.as_str()),
        type_id = string.String.from_str(cloned.type_id.as_str()),
        source_path = string.String.from_str(source_path),
        document = cloned,
    ))
    return Result[bool, errors.RuntimeError].success(value = true)


function make_provenance_layer(
    kind: str,
    owner_resource: str,
    field_id: str,
    item: value_mod.FieldValue,
    explicit: bool,
    writable: bool,
) -> ResourceProvenanceLayer:
    return ResourceProvenanceLayer(
        kind = string.String.from_str(kind),
        owner_resource = string.String.from_str(owner_resource),
        field_id = string.String.from_str(field_id),
        value = item.clone(),
        explicit = explicit,
        masked = false,
        writable = writable,
    )


function clone_resource_layer(layer: ResourceProvenanceLayer) -> ResourceProvenanceLayer:
    return ResourceProvenanceLayer(
        kind = string.String.from_str(layer.kind.as_str()),
        owner_resource = string.String.from_str(layer.owner_resource.as_str()),
        field_id = string.String.from_str(layer.field_id.as_str()),
        value = layer.value.clone(),
        explicit = layer.explicit,
        masked = layer.masked,
        writable = layer.writable,
    )


function resolve_resource_internal(
    catalog: ptr[ResourceCatalog],
    resource_id: str,
    registry: ptr[schema_mod.SchemaRegistry],
    stack: ref[vec.Vec[string.String]],
    depth: ptr_uint,
) -> Result[ResolvedResource, errors.RuntimeError]:
    if depth >= MAX_RESOURCE_DEPTH:
        return res_fail[ResolvedResource]("BOBA_EXPANSION_LIMIT", "resource variant depth exceeds limit")
    var stack_index: ptr_uint = 0
    while stack_index < stack.len():
        let sp = stack.get(stack_index) else:
            break
        if unsafe: read(sp).as_str().equal(resource_id):
            var message = string.String.create()
            message.append("resource base cycle: ")
            var ci: ptr_uint = stack_index
            while ci < stack.len():
                let cp = stack.get(ci) else:
                    break
                message.append(unsafe: read(cp).as_str())
                message.append(" --base--> ")
                ci += 1
            message.append(resource_id)
            return res_fail_owned[ResolvedResource]("BOBA_RESOURCE_CYCLE", message)
        stack_index += 1
    let entry_ptr = unsafe: read(catalog).find_entry(resource_id) else:
        var message = string.String.create()
        message.append("resource '")
        message.append(resource_id)
        message.append("' does not exist in the selected catalog")
        return res_fail_owned[ResolvedResource]("BOBA_RESOURCE_MISSING_REFERENCE", message)
    let entry = unsafe: read(entry_ptr)
    let document = entry.document
    let resource_type = unsafe: read(registry).find_resource_type(document.type_id.as_str()) else:
        var message = string.String.create()
        message.append("resource '")
        message.append(resource_id)
        message.append("' uses unknown resource type '")
        message.append(document.type_id.as_str())
        message.append("'")
        return res_fail_owned[ResolvedResource]("BOBA_RESOURCE_TYPE", message)
    stack.push(string.String.from_str(resource_id))
    var popped = false
    defer:
        if not popped:
            match stack.pop():
                Option.some as item:
                    item.value.release()
                Option.none:
                    pass
    var resolved = ResolvedResource(
        id = string.String.from_str(document.id.as_str()),
        type_id = string.String.from_str(document.type_id.as_str()),
        has_base = document.has_base,
        base_id = string.String.create(),
        fields = vec.Vec[ResolvedResourceField].create(),
    )
    var completed = false
    defer:
        if not completed:
            resolved.release()
    if document.has_base:
        resolved.base_id.release()
        resolved.base_id = string.String.from_str(document.base_id.as_str())
    var base_resolved_opt: Result[ResolvedResource, errors.RuntimeError]
    var has_base_resolved = false
    var base_resolved: ResolvedResource
    if document.has_base:
        base_resolved_opt = resolve_resource_internal(
            catalog, document.base_id.as_str(), registry, stack, depth + 1z,
        )
        match base_resolved_opt:
            Result.success as payload:
                base_resolved = payload.value
                has_base_resolved = true
            Result.failure as failure:
                return Result[ResolvedResource, errors.RuntimeError].failure(error = failure.error)
        if not base_resolved.type_id.as_str().equal(document.type_id.as_str()):
            var message = string.String.create()
            message.append("resource '")
            message.append(document.id.as_str())
            message.append("' has type '")
            message.append(document.type_id.as_str())
            message.append("' but base '")
            message.append(document.base_id.as_str())
            message.append("' has incompatible type '")
            message.append(base_resolved.type_id.as_str())
            message.append("'")
            base_resolved.release()
            return res_fail_owned[ResolvedResource]("BOBA_RESOURCE_BASE_TYPE", message)
    let type_fields = unsafe: read(resource_type).fields
    var findex: ptr_uint = 0
    while findex < type_fields.len():
        let fdp = type_fields.get(findex) else:
            break
        let field_def = unsafe: read(fdp)
        var rfield = ResolvedResourceField(
            id = string.String.from_str(field_def.id.as_str()),
            type_id = string.String.from_str(document.type_id.as_str()),
            value = value_mod.field_bool(false),
            layers = vec.Vec[ResourceProvenanceLayer].create(),
        )
        if field_def.has_default:
            rfield.layers.push(make_provenance_layer(
                "default", document.type_id.as_str(), field_def.id.as_str(),
                field_def.default_value, false, field_def.editable,
            ))
            rfield.value.release()
            rfield.value = field_def.default_value.clone()
        resolved.fields.push(rfield)
        findex += 1
    if has_base_resolved:
        var bindex: ptr_uint = 0
        while bindex < base_resolved.fields.len():
            let bfp = base_resolved.fields.get(bindex) else:
                break
            let bf = unsafe: read(bfp)
            let target_opt = resolved.find_field_index(bf.id.as_str())
            match target_opt:
                Option.some as ti:
                    let tfp = resolved.fields.get(ti.value) else:
                        bindex += 1
                        continue
                    unsafe:
                        read(tfp).value.release()
                        read(tfp).value = bf.value.clone()
                        var lindex: ptr_uint = 0
                        while lindex < read(tfp).layers.len():
                            let lp = read(tfp).layers.get(lindex) else:
                                break
                            unsafe: read(lp).release()
                            lindex += 1
                        read(tfp).layers.release()
                        read(tfp).layers = vec.Vec[ResourceProvenanceLayer].create()
                        lindex = 0
                        while lindex < bf.layers.len():
                            let blp = bf.layers.get(lindex) else:
                                break
                            read(tfp).layers.push(clone_resource_layer(unsafe: read(blp)))
                            lindex += 1
                Option.none:
                    pass
            bindex += 1
        base_resolved.release()
    var local_index: ptr_uint = 0
    while local_index < document.fields.len():
        let afp = document.fields.get(local_index) else:
            break
        let af = unsafe: read(afp)
        let target_opt = resolved.find_field_index(af.id.as_str())
        match target_opt:
            Option.some as ti:
                let tfp = resolved.fields.get(ti.value) else:
                    return res_fail[ResolvedResource]("BOBA_INTERNAL", "resolved resource field missing")
                let field_def = unsafe: read(registry).find_resource_field(document.type_id.as_str(), af.id.as_str()) else:
                    return res_fail[ResolvedResource]("BOBA_UNKNOWN_FIELD", "resource field declaration missing")
                var lindex: ptr_uint = 0
                while lindex < unsafe: read(tfp).layers.len():
                    let lp = unsafe: read(tfp).layers.get(lindex) else:
                        break
                    unsafe: read(lp).masked = true
                    lindex += 1
                let layer_kind = if document.has_base: "override" else: "authored"
                unsafe:
                    read(tfp).value.release()
                    read(tfp).value = af.value.clone()
                    read(tfp).layers.push(make_provenance_layer(
                        layer_kind, document.id.as_str(), af.id.as_str(),
                        af.value, true, unsafe: read(field_def).editable,
                    ))
            Option.none:
                return res_fail[ResolvedResource]("BOBA_INTERNAL", "resolved resource field missing")
        local_index += 1
    var validate_index: ptr_uint = 0
    while validate_index < resolved.fields.len():
        let rfp = resolved.fields.get(validate_index) else:
            break
        let rf = unsafe: read(rfp)
        if rf.layers.len() == 0:
            var message = string.String.create()
            message.append("resource '")
            message.append(document.id.as_str())
            message.append("' is missing required field '")
            message.append(rf.id.as_str())
            message.append("'")
            return res_fail_owned[ResolvedResource]("BOBA_MISSING_FIELD", message)
        match unsafe: read(registry).check_resource_field_value(
            document.type_id.as_str(), rf.id.as_str(), rf.value, false,
        ):
            Option.some as issue:
                var issue_val = issue.value
                var issue_code = string.String.from_str(issue_val.code.as_str())
                var message = string.String.create()
                message.append("resource '")
                message.append(document.id.as_str())
                message.append("' field '")
                message.append(rf.id.as_str())
                message.append("': ")
                message.append(issue_val.message.as_str())
                issue_val.release()
                return Result[ResolvedResource, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = issue_code,
                    message = message,
                ))
            Option.none:
                pass
        validate_index += 1
    match stack.pop():
        Option.some as item:
            item.value.release()
        Option.none:
            pass
    popped = true
    completed = true
    return Result[ResolvedResource, errors.RuntimeError].success(value = resolved)


public function resolve_resource_catalog(
    catalog: ptr[ResourceCatalog],
    resource_id: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ResolvedResource, errors.RuntimeError]:
    var stack = vec.Vec[string.String].create()
    defer: stack.release()
    return resolve_resource_internal(catalog, resource_id, registry, ref_of(stack), 0z)


public function resolve_typed_resource(
    catalog: ptr[ResourceCatalog],
    resource_id: str,
    expected_type: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ResolvedResource, errors.RuntimeError]:
    var resolved = resolve_resource_catalog(catalog, resource_id, registry) else as failure:
        return Result[ResolvedResource, errors.RuntimeError].failure(error = failure)
    if not resolved.type_id.as_str().equal(expected_type):
        var message = string.String.create()
        message.append("resource '")
        message.append(resource_id)
        message.append("' has type '")
        message.append(resolved.type_id.as_str())
        message.append("' but expected type '")
        message.append(expected_type)
        message.append("'")
        resolved.release()
        return res_fail_owned[ResolvedResource]("BOBA_RESOURCE_WRONG_TYPE", message)
    return Result[ResolvedResource, errors.RuntimeError].success(value = resolved)


public function validate_resource_catalog(
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[bool, errors.RuntimeError]:
    # Resolve every resource (validates bases, types, fields and effective values).
    var index: ptr_uint = 0
    while index < unsafe: read(catalog).entries.len():
        let ep = unsafe: read(catalog).entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        var resolved = resolve_resource_catalog(catalog, entry.id.as_str(), registry) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        resolved.release()
        index += 1
    # Validate effective strong reference targets and detect cycles.
    let entry_count = unsafe: read(catalog).entries.len()
    var strings = vec.Vec[string.String].create()
    defer:
        var si: ptr_uint = 0
        while si < strings.len():
            let sp = strings.get(si) else:
                break
            unsafe: read(sp).release()
            si += 1
        strings.release()
    index = 0
    while index < entry_count:
        let ep = unsafe: read(catalog).entries.get(index) else:
            break
        strings.push(string.String.from_str(unsafe: read(ep).id.as_str()))
        index += 1
    var state = vec.Vec[ubyte].with_capacity(entry_count)
    var fill: ptr_uint = 0
    while fill < entry_count:
        state.push(0)
        fill += 1
    defer: state.release()
    var work: long = 0
    var root_index: ptr_uint = 0
    while root_index < entry_count:
        let root_state_ptr = state.get(root_index) else:
            return res_fail[bool]("BOBA_INTERNAL", "resource state missing")
        if unsafe: read(root_state_ptr) == 0:
            let cycle = validate_resource_refs_dfs(
                catalog, registry, strings, ref_of(state), root_index, ref_of(work),
            ) else as failure:
                return Result[bool, errors.RuntimeError].failure(error = failure)
        root_index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function validate_resource_refs_dfs(
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
    ids: vec.Vec[string.String],
    state: ref[vec.Vec[ubyte]],
    start_index: ptr_uint,
    work: ref[long],
) -> Result[Option[bool], errors.RuntimeError]:
    let id_ptr = ids.get(start_index) else:
        return res_fail[Option[bool]]("BOBA_INTERNAL", "resource id missing")
    let resource_id = unsafe: read(id_ptr).as_str()
    let self_state_ptr = state.get(start_index) else:
        return res_fail[Option[bool]]("BOBA_INTERNAL", "resource state missing")
    if unsafe: read(self_state_ptr) == 1:
        var message = string.String.create()
        message.append("resource strong reference cycle involving '")
        message.append(resource_id)
        message.append("'")
        return res_fail_owned[Option[bool]]("BOBA_RESOURCE_CYCLE", message)
    if unsafe: read(self_state_ptr) == 2:
        return Result[Option[bool], errors.RuntimeError].success(value = Option[bool].none())
    unsafe: read(self_state_ptr) = 1
    var resolved = resolve_resource_catalog(catalog, resource_id, registry) else as failure:
        return Result[Option[bool], errors.RuntimeError].failure(error = failure)
    var released = false
    defer:
        if not released:
            resolved.release()
    var f: ptr_uint = 0
    while f < resolved.fields.len():
        let fp = resolved.fields.get(f) else:
            break
        let field = unsafe: read(fp)
        let field_def = unsafe: read(registry).find_resource_field(resolved.type_id.as_str(), field.id.as_str()) else:
            f += 1
            continue
        if unsafe: read(field_def).kind == value_mod.FieldKind.reference:
            let dest_id = field.value.text_value.as_str()
            let dest_entry = unsafe: read(catalog).find_entry(dest_id) else:
                var message = string.String.create()
                message.append("resource '")
                message.append(resource_id)
                message.append("' field '")
                message.append(field.id.as_str())
                message.append("' references missing asset '")
                message.append(dest_id)
                message.append("'")
                return res_fail_owned[Option[bool]]("BOBA_RESOURCE_MISSING_REFERENCE", message)
            let dest_type = unsafe: read(dest_entry).type_id.as_str()
            if not dest_type.equal(unsafe: read(field_def).reference_type_id.as_str()):
                var message = string.String.create()
                message.append("resource '")
                message.append(resource_id)
                message.append("' field '")
                message.append(field.id.as_str())
                message.append("' expects resource type '")
                message.append(unsafe: read(field_def).reference_type_id.as_str())
                message.append("' but '")
                message.append(dest_id)
                message.append("' has type '")
                message.append(dest_type)
                message.append("'")
                return res_fail_owned[Option[bool]]("BOBA_RESOURCE_WRONG_TYPE", message)
            read(work) = read(work) + 1
            if read(work) > long<-MAX_REFERENCE_WORK:
                return res_fail[Option[bool]]("BOBA_EXPANSION_LIMIT", "resource reference work exceeds limit")
            let dest_index = unsafe: read(catalog).find_entry_index(dest_id) else:
                f += 1
                continue
            let nested = validate_resource_refs_dfs(
                catalog, registry, ids, state, dest_index, work,
            ) else as failure:
                return Result[Option[bool], errors.RuntimeError].failure(error = failure)
            let _ = nested
        f += 1
    unsafe: read(self_state_ptr) = 2
    released = true
    resolved.release()
    return Result[Option[bool], errors.RuntimeError].success(value = Option[bool].none())


public function validate_scene_resource_references(
    scene: scene_mod.SceneSpec,
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[bool, errors.RuntimeError]:
    var nindex: ptr_uint = 0
    while nindex < scene.nodes.len():
        let np = scene.nodes.get(nindex) else:
            break
        let node = unsafe: read(np)
        var cindex: ptr_uint = 0
        while cindex < node.components.len():
            let cp = node.components.get(cindex) else:
                break
            let comp = unsafe: read(cp)
            var findex: ptr_uint = 0
            while findex < comp.fields.len():
                let fp = comp.fields.get(findex) else:
                    break
                let field = unsafe: read(fp)
                let field_def = unsafe: read(registry).find_field(comp.type_id.as_str(), field.id.as_str()) else:
                    findex += 1
                    continue
                if unsafe: read(field_def).kind == value_mod.FieldKind.reference:
                    let dest_id = field.value.text_value.as_str()
                    let dest_entry = unsafe: read(catalog).find_entry(dest_id) else:
                        var message = string.String.create()
                        message.append("scene '")
                        message.append(scene.id.as_str())
                        message.append("' node '")
                        message.append(node.id.as_str())
                        message.append("' component '")
                        message.append(comp.id.as_str())
                        message.append("' field '")
                        message.append(field.id.as_str())
                        message.append("' references missing asset '")
                        message.append(dest_id)
                        message.append("'")
                        return res_fail_owned[bool]("BOBA_RESOURCE_MISSING_REFERENCE", message)
                    let dest_type = unsafe: read(dest_entry).type_id.as_str()
                    if not dest_type.equal(unsafe: read(field_def).reference_type_id.as_str()):
                        var message = string.String.create()
                        message.append("scene '")
                        message.append(scene.id.as_str())
                        message.append("' node '")
                        message.append(node.id.as_str())
                        message.append("' component '")
                        message.append(comp.id.as_str())
                        message.append("' field '")
                        message.append(field.id.as_str())
                        message.append("' expects resource type '")
                        message.append(unsafe: read(field_def).reference_type_id.as_str())
                        message.append("' but '")
                        message.append(dest_id)
                        message.append("' has type '")
                        message.append(dest_type)
                        message.append("'")
                        return res_fail_owned[bool]("BOBA_RESOURCE_WRONG_TYPE", message)
                findex += 1
            cindex += 1
        nindex += 1
    return Result[bool, errors.RuntimeError].success(value = true)


public function validate_snapshot_resource_references(
    snapshot_root: ptr[json.JsonValue],
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[bool, errors.RuntimeError]:
    let nodes_opt = unsafe: read(snapshot_root).get_array("nodes") else:
        return res_fail[bool]("BOBA_DOCUMENT_FIELD", "snapshot requires nodes array")
    var nodes = nodes_opt
    var nindex: ptr_uint = 0
    while nindex < unsafe: read(nodes).array_len():
        let node_ptr = unsafe: read(nodes).array_get(nindex) else:
            break
        let comps_opt = unsafe: read(node_ptr).get_array("components") else:
            nindex += 1
            continue
        var comps = comps_opt
        var cindex: ptr_uint = 0
        while cindex < unsafe: read(comps).array_len():
            let comp_ptr = unsafe: read(comps).array_get(cindex) else:
                break
            match unsafe: read(comp_ptr).get_string("type"):
                Option.some as type_value:
                    let fields_opt = unsafe: read(comp_ptr).get_object("fields")
                    match fields_opt:
                        Option.some as fields_ptr:
                            var entry_index: ptr_uint = 0
                            while entry_index < unsafe: read(fields_ptr.value).object_len():
                                let entry = unsafe: read(fields_ptr.value).object_entries.get(entry_index) else:
                                    break
                                let field_id = unsafe: read(entry).key.as_str()
                                let field_def = unsafe: read(registry).find_field(type_value.value, field_id) else:
                                    entry_index += 1
                                    continue
                                if unsafe: read(field_def).kind == value_mod.FieldKind.reference:
                                    let decoded = unsafe: read(registry).decode_field_value(
                                        type_value.value, field_id, unsafe: ptr_of(read(entry).value), false,
                                    ) else as failure:
                                        var issue = failure
                                        var code_text = string.String.from_str(issue.code.as_str())
                                        var message = string.String.from_str(issue.message.as_str())
                                        issue.release()
                                        return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                                            code = code_text,
                                            message = message,
                                        ))
                                    var decoded_value = decoded
                                    let dest_id = decoded_value.text_value.as_str()
                                    let dest_entry = unsafe: read(catalog).find_entry(dest_id) else:
                                        var message = string.String.create()
                                        message.append("snapshot component '")
                                        message.append(type_value.value)
                                        message.append("' field '")
                                        message.append(field_id)
                                        message.append("' references missing asset '")
                                        message.append(dest_id)
                                        message.append("'")
                                        decoded_value.release()
                                        return res_fail_owned[bool]("BOBA_RESOURCE_MISSING_REFERENCE", message)
                                    let dest_type = unsafe: read(dest_entry).type_id.as_str()
                                    if not dest_type.equal(unsafe: read(field_def).reference_type_id.as_str()):
                                        var message = string.String.create()
                                        message.append("snapshot component '")
                                        message.append(type_value.value)
                                        message.append("' field '")
                                        message.append(field_id)
                                        message.append("' expects resource type '")
                                        message.append(unsafe: read(field_def).reference_type_id.as_str())
                                        message.append("' but '")
                                        message.append(dest_id)
                                        message.append("' has type '")
                                        message.append(dest_type)
                                        message.append("'")
                                        decoded_value.release()
                                        return res_fail_owned[bool]("BOBA_RESOURCE_WRONG_TYPE", message)
                                    decoded_value.release()
                                entry_index += 1
                        Option.none:
                            pass
                Option.none:
                    pass
            cindex += 1
        nindex += 1
    return Result[bool, errors.RuntimeError].success(value = true)


const SHA256_K: array[uint, 64] = array[uint, 64](
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u,
    0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
    0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu,
    0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u,
    0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
    0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u,
    0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u,
    0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
    0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u,
)


function rotr32(value: uint, count: uint) -> uint:
    return (value >> count) | (value << (32u - count))


function sha256_hex_text(text_value: str) -> string.String:
    # Pure SHA-256 avoids native crypto provider global state in runtime-only
    # consumers (important for embedded/Valgrind-clean Worlds).
    var h0: uint = 0x6a09e667u
    var h1: uint = 0xbb67ae85u
    var h2: uint = 0x3c6ef372u
    var h3: uint = 0xa54ff53au
    var h4: uint = 0x510e527fu
    var h5: uint = 0x9b05688cu
    var h6: uint = 0x1f83d9abu
    var h7: uint = 0x5be0cd19u
    let byte_len = text_value.len
    let bit_len: ulong = ulong<-byte_len * 8ul
    let with_pad = byte_len + 1z + 8z
    var total_len = with_pad
    let remainder = with_pad % 64z
    if remainder != 0z:
        total_len += 64z - remainder
    var block = zero[array[ubyte, 64]]
    var w = zero[array[uint, 64]]
    var block_offset: ptr_uint = 0
    while block_offset < total_len:
        var j: ptr_uint = 0
        while j < 64z:
            block[j] = ubyte<-0
            j += 1
        j = 0
        while j < 64z:
            let absolute = block_offset + j
            if absolute < byte_len:
                block[j] = text_value.byte_at(absolute)
            else if absolute == byte_len:
                block[j] = ubyte<-128
            if absolute >= total_len - 8z:
                let bit_index = absolute - (total_len - 8z)
                let shift: ulong = (7ul - ulong<-bit_index) * 8ul
                block[j] = ubyte<-((bit_len >> shift) & 255ul)
            j += 1
        j = 0
        while j < 16z:
            let i0 = block[j * 4z]
            let i1 = block[j * 4z + 1z]
            let i2 = block[j * 4z + 2z]
            let i3 = block[j * 4z + 3z]
            w[j] = (uint<-i0 << 24) | (uint<-i1 << 16) | (uint<-i2 << 8) | uint<-i3
            j += 1
        j = 16z
        while j < 64z:
            let w15 = w[j - 15z]
            let w2 = w[j - 2z]
            let s0 = rotr32(w15, 7u) ^ rotr32(w15, 18u) ^ (w15 >> 3u)
            let s1 = rotr32(w2, 17u) ^ rotr32(w2, 19u) ^ (w2 >> 10u)
            w[j] = w[j - 16z] + s0 + w[j - 7z] + s1
            j += 1
        var a = h0
        var b = h1
        var c = h2
        var d = h3
        var e = h4
        var f = h5
        var g = h6
        var h = h7
        j = 0
        while j < 64z:
            let s1 = rotr32(e, 6u) ^ rotr32(e, 11u) ^ rotr32(e, 25u)
            let ch = (e & f) ^ ((e ^ 0xffffffffu) & g)
            let temp1 = h + s1 + ch + SHA256_K[j] + w[j]
            let s0 = rotr32(a, 2u) ^ rotr32(a, 13u) ^ rotr32(a, 22u)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let temp2 = s0 + maj
            h = g
            g = f
            f = e
            e = d + temp1
            d = c
            c = b
            b = a
            a = temp1 + temp2
            j += 1
        h0 += a
        h1 += b
        h2 += c
        h3 += d
        h4 += e
        h5 += f
        h6 += g
        h7 += h
        block_offset += 64z
    var output = string.String.with_capacity(64z)
    append_word_hex(ref_of(output), h0)
    append_word_hex(ref_of(output), h1)
    append_word_hex(ref_of(output), h2)
    append_word_hex(ref_of(output), h3)
    append_word_hex(ref_of(output), h4)
    append_word_hex(ref_of(output), h5)
    append_word_hex(ref_of(output), h6)
    append_word_hex(ref_of(output), h7)
    return output


function append_word_hex(output: ref[string.String], word: uint) -> void:
    var shift: uint = 28u
    var count: uint = 0u
    while count < 8u:
        let nibble = (word >> shift) & 15u
        let byte_value = ubyte<-nibble
        if byte_value < ubyte<-10:
            output.push_byte(ubyte<-48 + byte_value)
        else:
            output.push_byte(ubyte<-87 + byte_value)
        if shift < 4u:
            shift = 0u
            break
        shift -= 4u
        count += 1u


function hash_json_resource(value: json.JsonValue) -> string.String:
    var text_value = json.render_json(value)
    defer: text_value.release()
    return sha256_hex_text(text_value.as_str())


public function resource_snapshot_to_json(
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[json.JsonValue, errors.RuntimeError]:
    let valid = validate_resource_catalog(catalog, registry) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = valid
    let entry_count = unsafe: read(catalog).entries.len()
    var ids = vec.Vec[string.String].create()
    defer:
        var ri: ptr_uint = 0
        while ri < ids.len():
            let ip = ids.get(ri) else:
                break
            unsafe: read(ip).release()
            ri += 1
        ids.release()
    var index: ptr_uint = 0
    while index < entry_count:
        let ep = unsafe: read(catalog).entries.get(index) else:
            break
        ids.push(string.String.from_str(unsafe: read(ep).id.as_str()))
        index += 1
    # insertion sort ids
    var i: ptr_uint = 1
    while i < ids.len():
        let current_ptr = ids.get(i) else:
            break
        let current = unsafe: read(current_ptr)
        var j = i
        while j > 0:
            let prev_ptr = ids.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.as_str().compare(current.as_str()) <= 0:
                break
            let write_ptr = ids.get(j) else:
                break
            unsafe:
                read(prev_ptr) = current
                read(write_ptr) = prev
            j -= 1
        i += 1
    var root = json.make_object()
    var completed = false
    defer:
        if not completed:
            root.release()
    root.set_string("format", RESOURCE_SNAPSHOT_FORMAT)
    var items = json.make_array()
    var id_index: ptr_uint = 0
    while id_index < ids.len():
        let ip = ids.get(id_index) else:
            break
        let resource_id = unsafe: read(ip).as_str()
        var resolved = resolve_resource_catalog(catalog, resource_id, registry) else as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        defer: resolved.release()
        var obj = json.make_object()
        obj.set_string("id", resolved.id.as_str())
        obj.set_string("type", resolved.type_id.as_str())
        var fields_obj = json.make_object()
        var findex: ptr_uint = 0
        while findex < resolved.fields.len():
            let fp = resolved.fields.get(findex) else:
                break
            let field = unsafe: read(fp)
            fields_obj.set(field.id.as_str(), field_value_to_json(field.value))
            findex += 1
        obj.set("fields", fields_obj)
        items.push(obj)
        id_index += 1
    root.set("resources", items)
    completed = true
    return Result[json.JsonValue, errors.RuntimeError].success(value = root)


public function resource_snapshot_fingerprint(snapshot_root: ptr[json.JsonValue]) -> string.String:
    return hash_json_resource(unsafe: read(snapshot_root))

public function resource_catalog_fingerprint(
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[string.String, errors.RuntimeError]:
    # Canonical identity shared by native Worlds, runner payloads, snapshots,
    # restores and forks. Legacy resource-free schemas keep the empty identity.
    if unsafe: read(registry).resources.len() == 0 and unsafe: read(catalog).entries.len() == 0:
        return Result[string.String, errors.RuntimeError].success(value = string.String.create())
    var snapshot = resource_snapshot_to_json(catalog, registry) else as failure:
        return Result[string.String, errors.RuntimeError].failure(error = failure)
    defer: snapshot.release()
    return Result[string.String, errors.RuntimeError].success(value = resource_snapshot_fingerprint(ptr_of(snapshot)))




public function resource_catalog_from_snapshot(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ResourceCatalog, errors.RuntimeError]:
    if not unsafe: read(root).is_object():
        return res_fail[ResourceCatalog]("BOBA_DOCUMENT_TYPE", "resource snapshot root must be an object")
    let keys = array[str, 2]("format", "resources")
    let checked = try check_allowed(root, keys.as_span(), "resource snapshot")
    let _ = checked
    var format_value = try req_string(root, "format", "resource snapshot")
    if not format_value.as_str().equal(RESOURCE_SNAPSHOT_FORMAT):
        format_value.release()
        return res_fail[ResourceCatalog]("BOBA_FORMAT_VERSION", "unsupported resource snapshot format")
    format_value.release()
    let items_opt = unsafe: read(root).get_array("resources") else:
        return res_fail[ResourceCatalog]("BOBA_DOCUMENT_FIELD", "resource snapshot requires resources array")
    var items = items_opt
    if unsafe: read(items).array_len() > MAX_RESOURCE_COUNT:
        return res_fail[ResourceCatalog]("BOBA_LIMIT", "resource snapshot count exceeds limit")
    var catalog = ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            catalog.release()
    var index: ptr_uint = 0
    while index < unsafe: read(items).array_len():
        let item = unsafe: read(items).array_get(index) else:
            break
        if not unsafe: read(item).is_object():
            return res_fail[ResourceCatalog]("BOBA_DOCUMENT_TYPE", "snapshot resource entry must be an object")
        let item_keys = array[str, 3]("id", "type", "fields")
        let c = try check_allowed(item, item_keys.as_span(), "snapshot resource")
        let _ = c
        var id = try req_string(item, "id", "snapshot resource")
        defer: id.release()
        var type_id = try req_string(item, "type", "snapshot resource")
        defer: type_id.release()
        let fields_opt = unsafe: read(item).get("fields") else:
            return res_fail[ResourceCatalog]("BOBA_DOCUMENT_FIELD", "snapshot resource requires fields")
        if not unsafe: read(fields_opt).is_object():
            return res_fail[ResourceCatalog]("BOBA_DOCUMENT_TYPE", "snapshot resource fields must be object")
        var doc_obj = json.make_object()
        doc_obj.set_string("format", RESOURCE_FORMAT)
        doc_obj.set_string("id", id.as_str())
        doc_obj.set_string("type", type_id.as_str())
        doc_obj.set("fields", unsafe: read(fields_opt).clone())
        var doc = parse_resource_document_authored(ptr_of(doc_obj), registry) else as failure:
            doc_obj.release()
            return Result[ResourceCatalog, errors.RuntimeError].failure(error = failure)
        doc_obj.release()
        let added = resource_catalog_add(ref_of(catalog), doc, registry, "snapshot") else as failure:
            doc.release()
            return Result[ResourceCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        doc.release()
        index += 1
    let valid = validate_resource_catalog(ptr_of(catalog), registry) else as failure:
        return Result[ResourceCatalog, errors.RuntimeError].failure(error = failure)
    let _ = valid
    completed = true
    return Result[ResourceCatalog, errors.RuntimeError].success(value = catalog)


public function clone_resource_catalog(
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ResourceCatalog, errors.RuntimeError]:
    let valid = validate_resource_catalog(catalog, registry) else as failure:
        return Result[ResourceCatalog, errors.RuntimeError].failure(error = failure)
    let _ = valid
    var copy = ResourceCatalog.create()
    var completed = false
    defer:
        if not completed:
            copy.release()
    var index: ptr_uint = 0
    while index < unsafe: read(catalog).entries.len():
        let ep = unsafe: read(catalog).entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        let added = resource_catalog_add(
            ref_of(copy), entry.document, registry, entry.source_path.as_str(),
        ) else as failure:
            return Result[ResourceCatalog, errors.RuntimeError].failure(error = failure)
        let _ = added
        index += 1
    completed = true
    return Result[ResourceCatalog, errors.RuntimeError].success(value = copy)


public function resource_reference_edges_json(
    catalog: ptr[ResourceCatalog],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[json.JsonValue, errors.RuntimeError]:
    let valid = validate_resource_catalog(catalog, registry) else as failure:
        return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
    let _ = valid
    var edges = json.make_array()
    var index: ptr_uint = 0
    while index < unsafe: read(catalog).entries.len():
        let ep = unsafe: read(catalog).entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        var resolved = resolve_resource_catalog(catalog, entry.id.as_str(), registry) else as failure:
            return Result[json.JsonValue, errors.RuntimeError].failure(error = failure)
        defer: resolved.release()
        var f: ptr_uint = 0
        while f < resolved.fields.len():
            let fp = resolved.fields.get(f) else:
                break
            let field = unsafe: read(fp)
            let field_def = unsafe: read(registry).find_resource_field(resolved.type_id.as_str(), field.id.as_str()) else:
                f += 1
                continue
            if unsafe: read(field_def).kind == value_mod.FieldKind.reference:
                var edge = json.make_object()
                edge.set_string("kind", "resource.field")
                edge.set_string("source_document", resolved.id.as_str())
                edge.set("instance_path", json.make_array())
                edge.set_string("node", resolved.id.as_str())
                edge.set_string("component", resolved.type_id.as_str())
                edge.set_string("field", field.id.as_str())
                edge.set_string("destination", field.value.text_value.as_str())
                edge.set_string("expected_type", unsafe: read(field_def).reference_type_id.as_str())
                edges.push(edge)
            f += 1
        index += 1
    return Result[json.JsonValue, errors.RuntimeError].success(value = edges)
