## Versioned Boba schema descriptor model: parsing, validation, release, and
## deterministic fingerprints. Attributes in Milk Tea source are mirrored by a
## checked-in descriptor while compiler inspection support is unavailable.

import std.crypto as crypto
import std.fmt as fmt
import std.str as text_ops
import std.string as string
import std.vec as vec

import boba.runtime.json as json
import boba.runtime.value as value


public const DESCRIPTOR_FORMAT: str = "boba.descriptor.v1"


public struct SchemaError:
    code: string.String
    message: string.String


public struct SourceSpan:
    path: string.String
    line: ptr_uint
    column: ptr_uint
    end_line: ptr_uint
    end_column: ptr_uint
    doc: string.String


public struct EnumChoice:
    value: long
    label: string.String


public struct FieldDef:
    id: string.String
    name: string.String
    label: string.String
    description: string.String
    units: string.String
    reference_type_id: string.String
    kind: value.FieldKind
    has_min_int: bool
    min_int: long
    has_max_int: bool
    max_int: long
    has_min_float: bool
    min_float: double
    has_max_float: bool
    max_float: double
    editable: bool
    persistent: bool
    transient: bool
    sensitive: bool
    has_default: bool
    default_value: value.FieldValue
    choices: vec.Vec[EnumChoice]
    source: SourceSpan


public struct ComponentDef:
    id: string.String
    name: string.String
    label: string.String
    description: string.String
    version: int
    custom_validation: bool
    requires: vec.Vec[string.String]
    conflicts: vec.Vec[string.String]
    fields: vec.Vec[FieldDef]
    source: SourceSpan


public struct ResourceTypeDef:
    id: string.String
    name: string.String
    label: string.String
    description: string.String
    version: int
    fields: vec.Vec[FieldDef]
    source: SourceSpan


public struct ActionDef:
    id: string.String
    label: string.String
    description: string.String


public struct SchemaRegistry:
    format: string.String
    project: string.String
    compiler_version: string.String
    compiler_commit: string.String
    target: string.String
    inspection_mode: string.String
    generator_version: string.String
    components: vec.Vec[ComponentDef]
    resources: vec.Vec[ResourceTypeDef]
    actions: vec.Vec[ActionDef]


public struct ValidationIssue:
    code: string.String
    message: string.String
    has_actual_int: bool
    actual_int: long
    has_min: bool
    min_int: long
    has_max: bool
    max_int: long


extending SchemaError:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


extending ValidationIssue:
    public editable function release() -> void:
        this.code.release()
        this.message.release()


public function make_schema_error(code: str, message: str) -> SchemaError:
    return SchemaError(
        code = string.String.from_str(code),
        message = string.String.from_str(message),
    )


public function make_validation_issue(code: str, message: str) -> ValidationIssue:
    return ValidationIssue(
        code = string.String.from_str(code),
        message = string.String.from_str(message),
        has_actual_int = false,
        actual_int = 0,
        has_min = false,
        min_int = 0,
        has_max = false,
        max_int = 0,
    )


extending SourceSpan:
    public static function empty() -> SourceSpan:
        return SourceSpan(
            path = string.String.create(),
            line = 0,
            column = 0,
            end_line = 0,
            end_column = 0,
            doc = string.String.create(),
        )

    public editable function release() -> void:
        this.path.release()
        this.doc.release()


extending EnumChoice:
    public editable function release() -> void:
        this.label.release()


extending FieldDef:
    public editable function release() -> void:
        this.id.release()
        this.name.release()
        this.label.release()
        this.description.release()
        this.units.release()
        this.reference_type_id.release()
        this.default_value.release()
        var index: ptr_uint = 0
        while index < this.choices.len():
            let item = this.choices.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.choices.release()
        this.source.release()


extending ComponentDef:
    public editable function release() -> void:
        this.id.release()
        this.name.release()
        this.label.release()
        this.description.release()
        var rindex: ptr_uint = 0
        while rindex < this.requires.len():
            let ritem = this.requires.get(rindex) else:
                break
            unsafe: read(ritem).release()
            rindex += 1
        this.requires.release()
        rindex = 0
        while rindex < this.conflicts.len():
            let citem = this.conflicts.get(rindex) else:
                break
            unsafe: read(citem).release()
            rindex += 1
        this.conflicts.release()
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.fields.release()
        this.source.release()


extending ResourceTypeDef:
    public editable function release() -> void:
        this.id.release()
        this.name.release()
        this.label.release()
        this.description.release()
        var index: ptr_uint = 0
        while index < this.fields.len():
            let item = this.fields.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.fields.release()
        this.source.release()


extending ActionDef:
    public editable function release() -> void:
        this.id.release()
        this.label.release()
        this.description.release()


extending SchemaRegistry:
    public static function create() -> SchemaRegistry:
        return SchemaRegistry(
            format = string.String.from_str(DESCRIPTOR_FORMAT),
            project = string.String.create(),
            compiler_version = string.String.create(),
            compiler_commit = string.String.create(),
            target = string.String.create(),
            inspection_mode = string.String.create(),
            generator_version = string.String.create(),
            components = vec.Vec[ComponentDef].create(),
            resources = vec.Vec[ResourceTypeDef].create(),
            actions = vec.Vec[ActionDef].create(),
        )

    public editable function release() -> void:
        var cindex: ptr_uint = 0
        while cindex < this.components.len():
            let item = this.components.get(cindex) else:
                break
            unsafe: read(item).release()
            cindex += 1
        this.components.release()
        var res_index: ptr_uint = 0
        while res_index < this.resources.len():
            let item = this.resources.get(res_index) else:
                break
            unsafe: read(item).release()
            res_index += 1
        this.resources.release()
        var aindex: ptr_uint = 0
        while aindex < this.actions.len():
            let item = this.actions.get(aindex) else:
                break
            unsafe: read(item).release()
            aindex += 1
        this.actions.release()
        this.format.release()
        this.project.release()
        this.compiler_version.release()
        this.compiler_commit.release()
        this.target.release()
        this.inspection_mode.release()
        this.generator_version.release()

    public function find_component(id: str) -> ptr[ComponentDef]?:
        var index: ptr_uint = 0
        while index < this.components.len():
            let item = this.components.get(index) else:
                return null
            if unsafe: read(item).id.as_str().equal(id):
                return item
            index += 1
        return null

    public function find_resource_type(id: str) -> ptr[ResourceTypeDef]?:
        var index: ptr_uint = 0
        while index < this.resources.len():
            let item = this.resources.get(index) else:
                return null
            if unsafe: read(item).id.as_str().equal(id):
                return item
            index += 1
        return null

    public function find_resource_field(resource_type_id: str, field_id: str) -> ptr[FieldDef]?:
        let resource_type = this.find_resource_type(resource_type_id) else:
            return null
        var index: ptr_uint = 0
        while index < unsafe: read(resource_type).fields.len():
            let item = unsafe: read(resource_type).fields.get(index) else:
                return null
            if unsafe: read(item).id.as_str().equal(field_id):
                return item
            index += 1
        return null

    public function find_action(id: str) -> ptr[ActionDef]?:
        var index: ptr_uint = 0
        while index < this.actions.len():
            let item = this.actions.get(index) else:
                return null
            if unsafe: read(item).id.as_str().equal(id):
                return item
            index += 1
        return null

    public function find_field_index(component_id: str, field_id: str) -> Option[ptr_uint]:
        let component = this.find_component(component_id) else:
            return Option[ptr_uint].none()
        var index: ptr_uint = 0
        while index < unsafe: read(component).fields.len():
            let item = unsafe: read(component).fields.get(index) else:
                break
            if unsafe: read(item).id.as_str().equal(field_id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_field(component_id: str, field_id: str) -> ptr[FieldDef]?:
        let component = this.find_component(component_id) else:
            return null
        var index: ptr_uint = 0
        while index < unsafe: read(component).fields.len():
            let item = unsafe: read(component).fields.get(index) else:
                return null
            if unsafe: read(item).id.as_str().equal(field_id):
                return item
            index += 1
        return null


function schema_failure[T](code: str, message: str) -> Result[T, SchemaError]:
    return Result[T, SchemaError].failure(error = make_schema_error(code, message))


function require_string(obj: ptr[json.JsonValue], key: str) -> Result[string.String, SchemaError]:
    let field = unsafe: read(obj).get(key) else:
        return schema_failure[string.String]("BOBA_SCHEMA_FIELD", "missing required string field")
    match unsafe: read(field).as_string():
        Option.some as item:
            return Result[string.String, SchemaError].success(value = string.String.from_str(item.value))
        Option.none:
            return schema_failure[string.String]("BOBA_SCHEMA_FIELD", "expected string field")


function optional_string(obj: ptr[json.JsonValue], key: str, default_value: str) -> Result[string.String, SchemaError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[string.String, SchemaError].success(value = string.String.from_str(default_value))
    match unsafe: read(field).as_string():
        Option.some as item:
            return Result[string.String, SchemaError].success(value = string.String.from_str(item.value))
        Option.none:
            return schema_failure[string.String]("BOBA_SCHEMA_FIELD", "expected string field")


function optional_bool(obj: ptr[json.JsonValue], key: str, default_value: bool) -> Result[bool, SchemaError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[bool, SchemaError].success(value = default_value)
    match unsafe: read(field).as_bool():
        Option.some as item:
            return Result[bool, SchemaError].success(value = item.value)
        Option.none:
            return schema_failure[bool]("BOBA_SCHEMA_FIELD", "expected boolean field")


function optional_long(obj: ptr[json.JsonValue], key: str, default_value: long) -> Result[long, SchemaError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[long, SchemaError].success(value = default_value)
    match unsafe: read(field).as_int():
        Option.some as item:
            return Result[long, SchemaError].success(value = item.value)
        Option.none:
            return schema_failure[long]("BOBA_SCHEMA_FIELD", "expected integer field")


function optional_number(obj: ptr[json.JsonValue], key: str, has_value: ref[bool], default_value: double) -> Result[double, SchemaError]:
    let field = unsafe: read(obj).get(key) else:
        read(has_value) = false
        return Result[double, SchemaError].success(value = default_value)
    read(has_value) = true
    match unsafe: read(field).as_float():
        Option.some as item:
            return Result[double, SchemaError].success(value = item.value)
        Option.none:
            return schema_failure[double]("BOBA_SCHEMA_FIELD", "expected number field")


function parse_source_span(obj: ptr[json.JsonValue], key: str) -> Result[SourceSpan, SchemaError]:
    var span = SourceSpan.empty()
    let field = unsafe: read(obj).get(key) else:
        return Result[SourceSpan, SchemaError].success(value = span)
    if not unsafe: read(field).is_object():
        span.release()
        return schema_failure[SourceSpan]("BOBA_SCHEMA_FIELD", "source must be an object")
    var completed = false
    defer:
        if not completed:
            span.release()
    span.path = try optional_string(field, "path", "")
    span.line = ptr_uint<-try optional_long(field, "line", 0)
    span.column = ptr_uint<-try optional_long(field, "column", 0)
    span.end_line = ptr_uint<-try optional_long(field, "end_line", 0)
    span.end_column = ptr_uint<-try optional_long(field, "end_column", 0)
    span.doc = try optional_string(field, "doc", "")
    completed = true
    return Result[SourceSpan, SchemaError].success(value = span)


function field_value_to_json(item: value.FieldValue) -> json.JsonValue:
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


function parse_enum_choices(obj: ptr[json.JsonValue]) -> Result[vec.Vec[EnumChoice], SchemaError]:
    var choices = vec.Vec[EnumChoice].create()
    var completed = false
    defer:
        if not completed:
            var index: ptr_uint = 0
            while index < choices.len():
                let item = choices.get(index) else:
                    break
                unsafe: read(item).release()
                index += 1
            choices.release()
    let array_opt = unsafe: read(obj).get_array("choices") else:
        completed = true
        return Result[vec.Vec[EnumChoice], SchemaError].success(value = choices)
    var arr = array_opt
    var index: ptr_uint = 0
    while index < unsafe: read(arr).array_len():
        let item_ptr = unsafe: read(arr).array_get(index) else:
            return schema_failure[vec.Vec[EnumChoice]]("BOBA_SCHEMA_FIELD", "missing choice")
        if not unsafe: read(item_ptr).is_object():
            return schema_failure[vec.Vec[EnumChoice]]("BOBA_SCHEMA_FIELD", "choice must be an object")
        let choice_value = try optional_long(item_ptr, "value", 0)
        let choice_label = try optional_string(item_ptr, "label", "")
        choices.push(EnumChoice(value = choice_value, label = choice_label))
        index += 1
    completed = true
    return Result[vec.Vec[EnumChoice], SchemaError].success(value = choices)


function parse_reference_id(item: ptr[json.JsonValue]) -> Result[string.String, SchemaError]:
    if not unsafe: read(item).is_object():
        return schema_failure[string.String]("BOBA_TYPE", "expected asset reference object with $asset")
    if unsafe: read(item).object_len() != 1:
        return schema_failure[string.String]("BOBA_TYPE", "asset reference object must contain only $asset")
    let asset_field = unsafe: read(item).get("$asset") else:
        return schema_failure[string.String]("BOBA_TYPE", "asset reference requires $asset")
    match unsafe: read(asset_field).as_string():
        Option.some as parsed:
            if parsed.value.len == 0:
                return schema_failure[string.String]("BOBA_TYPE", "asset reference $asset must not be empty")
            return Result[string.String, SchemaError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return schema_failure[string.String]("BOBA_TYPE", "asset reference $asset must be a string")


function parse_field_default(item: ptr[json.JsonValue], field: FieldDef) -> Result[value.FieldValue, SchemaError]:
    if field.kind == value.FieldKind.boolean:
        match unsafe: read(item).as_bool():
            Option.some as parsed:
                return Result[value.FieldValue, SchemaError].success(value = value.field_bool(parsed.value))
            Option.none:
                return schema_failure[value.FieldValue]("BOBA_SCHEMA_FIELD", "default type mismatch")
    if field.kind == value.FieldKind.integer or field.kind == value.FieldKind.enum_:
        match unsafe: read(item).as_int():
            Option.some as parsed:
                if field.kind == value.FieldKind.enum_:
                    return Result[value.FieldValue, SchemaError].success(value = value.field_enum(parsed.value))
                return Result[value.FieldValue, SchemaError].success(value = value.field_int(parsed.value))
            Option.none:
                return schema_failure[value.FieldValue]("BOBA_SCHEMA_FIELD", "default type mismatch")
    if field.kind == value.FieldKind.floating:
        match unsafe: read(item).as_float():
            Option.some as parsed:
                return Result[value.FieldValue, SchemaError].success(value = value.field_float(parsed.value))
            Option.none:
                return schema_failure[value.FieldValue]("BOBA_SCHEMA_FIELD", "default type mismatch")
    if field.kind == value.FieldKind.text:
        match unsafe: read(item).as_string():
            Option.some as parsed:
                return Result[value.FieldValue, SchemaError].success(value = value.field_text(parsed.value))
            Option.none:
                return schema_failure[value.FieldValue]("BOBA_SCHEMA_FIELD", "default type mismatch")
    if field.kind == value.FieldKind.reference:
        var ref_id = parse_reference_id(item) else as failure:
            failure.release()
            return schema_failure[value.FieldValue]("BOBA_SCHEMA_FIELD", "reference default type mismatch")
        defer: ref_id.release()
        return Result[value.FieldValue, SchemaError].success(value = value.field_reference(ref_id.as_str()))
    return schema_failure[value.FieldValue]("BOBA_SCHEMA_FIELD", "unsupported default kind")


function parse_field(obj: ptr[json.JsonValue]) -> Result[FieldDef, SchemaError]:
    if not unsafe: read(obj).is_object():
        return schema_failure[FieldDef]("BOBA_SCHEMA_FIELD", "field must be an object")
    var id = try require_string(obj, "id")
    var name = try require_string(obj, "name")
    var kind_name = try require_string(obj, "kind")
    var kind = value.field_kind_from_name(kind_name.as_str()) else:
        kind_name.release()
        id.release()
        name.release()
        return schema_failure[FieldDef]("BOBA_SCHEMA_FIELD", "unknown field kind")
    kind_name.release()
    var field = FieldDef(
        id = id,
        name = name,
        label = string.String.create(),
        description = string.String.create(),
        units = string.String.create(),
        reference_type_id = string.String.create(),
        kind = kind,
        has_min_int = false,
        min_int = 0,
        has_max_int = false,
        max_int = 0,
        has_min_float = false,
        min_float = 0.0,
        has_max_float = false,
        max_float = 0.0,
        editable = true,
        persistent = true,
        transient = false,
        sensitive = false,
        has_default = false,
        default_value = value.field_bool(false),
        choices = vec.Vec[EnumChoice].create(),
        source = SourceSpan.empty(),
    )
    var completed = false
    defer:
        if not completed:
            field.release()
    field.label.release()
    field.label = try optional_string(obj, "label", field.id.as_str())
    field.description.release()
    field.description = try optional_string(obj, "description", "")
    field.units.release()
    field.units = try optional_string(obj, "units", "")
    field.editable = try optional_bool(obj, "editable", true)
    field.persistent = try optional_bool(obj, "persistent", true)
    field.transient = try optional_bool(obj, "transient", false)
    field.sensitive = try optional_bool(obj, "sensitive", false)
    if kind == value.FieldKind.reference:
        field.reference_type_id.release()
        field.reference_type_id = try require_string(obj, "reference_type")
        if field.reference_type_id.len == 0:
            return schema_failure[FieldDef]("BOBA_SCHEMA_FIELD", "reference field requires non-empty reference_type")
    else:
        if unsafe: read(obj).get("reference_type") != null:
            return schema_failure[FieldDef]("BOBA_SCHEMA_FIELD", "reference_type applies only to reference fields")
    if kind == value.FieldKind.integer or kind == value.FieldKind.enum_:
        if unsafe: read(obj).get("min") != null:
            field.has_min_int = true
            field.min_int = try optional_long(obj, "min", 0)
        if unsafe: read(obj).get("max") != null:
            field.has_max_int = true
            field.max_int = try optional_long(obj, "max", 0)
    if kind == value.FieldKind.floating:
        if unsafe: read(obj).get("min") != null:
            field.min_float = try optional_number(obj, "min", ref_of(field.has_min_float), 0.0)
        if unsafe: read(obj).get("max") != null:
            field.max_float = try optional_number(obj, "max", ref_of(field.has_max_float), 0.0)
    if kind == value.FieldKind.enum_:
        field.choices.release()
        field.choices = try parse_enum_choices(obj)
        if field.choices.len() == 0:
            return schema_failure[FieldDef]("BOBA_SCHEMA_FIELD", "enum field requires choices")
    let default_ptr = unsafe: read(obj).get("default") else:
        field.source.release()
        field.source = try parse_source_span(obj, "source")
        completed = true
        return Result[FieldDef, SchemaError].success(value = field)
    field.default_value.release()
    field.default_value = try parse_field_default(default_ptr, field)
    field.has_default = true
    field.source.release()
    field.source = try parse_source_span(obj, "source")
    completed = true
    return Result[FieldDef, SchemaError].success(value = field)


function validate_parsed_field(field: FieldDef) -> Option[SchemaError]:
    if field.has_min_int and field.has_max_int and field.min_int > field.max_int:
        return Option[SchemaError].some(value = make_schema_error(
            "BOBA_SCHEMA_FIELD",
            "field integer range minimum exceeds maximum",
        ))
    if field.has_min_float and field.has_max_float and field.min_float > field.max_float:
        return Option[SchemaError].some(value = make_schema_error(
            "BOBA_SCHEMA_FIELD",
            "field float range minimum exceeds maximum",
        ))
    if field.has_default:
        if field.kind == value.FieldKind.integer:
            if field.has_min_int and field.default_value.int_value < field.min_int:
                return Option[SchemaError].some(value = make_schema_error(
                    "BOBA_SCHEMA_FIELD",
                    "integer default is below minimum",
                ))
            if field.has_max_int and field.default_value.int_value > field.max_int:
                return Option[SchemaError].some(value = make_schema_error(
                    "BOBA_SCHEMA_FIELD",
                    "integer default exceeds maximum",
                ))
        if field.kind == value.FieldKind.enum_:
            var choice_found = false
            var choice_index: ptr_uint = 0
            while choice_index < field.choices.len():
                let choice = field.choices.get(choice_index) else:
                    break
                if unsafe: read(choice).value == field.default_value.int_value:
                    choice_found = true
                    break
                choice_index += 1
            if not choice_found:
                return Option[SchemaError].some(value = make_schema_error(
                    "BOBA_SCHEMA_FIELD",
                    "enum default is not an allowed choice",
                ))
        if field.kind == value.FieldKind.floating:
            if field.has_min_float and field.default_value.float_value < field.min_float:
                return Option[SchemaError].some(value = make_schema_error(
                    "BOBA_SCHEMA_FIELD",
                    "float default is below minimum",
                ))
            if field.has_max_float and field.default_value.float_value > field.max_float:
                return Option[SchemaError].some(value = make_schema_error(
                    "BOBA_SCHEMA_FIELD",
                    "float default exceeds maximum",
                ))
    if field.kind == value.FieldKind.enum_:
        var ci: ptr_uint = 0
        while ci < field.choices.len():
            let c_ptr = field.choices.get(ci) else:
                break
            var cj: ptr_uint = ci + 1
            while cj < field.choices.len():
                let d_ptr = field.choices.get(cj) else:
                    break
                if unsafe: read(c_ptr).value == unsafe: read(d_ptr).value:
                    return Option[SchemaError].some(value = make_schema_error(
                        "BOBA_SCHEMA_FIELD",
                        "enum choices must have distinct values",
                    ))
                cj += 1
            ci += 1
    return Option[SchemaError].none()


function parse_component(obj: ptr[json.JsonValue]) -> Result[ComponentDef, SchemaError]:
    if not unsafe: read(obj).is_object():
        return schema_failure[ComponentDef]("BOBA_SCHEMA_FIELD", "component must be an object")
    let id = try require_string(obj, "id")
    let name = try require_string(obj, "name")
    var component = ComponentDef(
        id = id,
        name = name,
        label = string.String.create(),
        description = string.String.create(),
        version = 1,
        custom_validation = false,
        requires = vec.Vec[string.String].create(),
        conflicts = vec.Vec[string.String].create(),
        fields = vec.Vec[FieldDef].create(),
        source = SourceSpan.empty(),
    )
    var completed = false
    defer:
        if not completed:
            component.release()
    component.label.release()
    component.label = try optional_string(obj, "label", component.name.as_str())
    component.description.release()
    component.description = try optional_string(obj, "description", "")
    component.version = int<-try optional_long(obj, "version", 1)
    if component.version < 1:
        return schema_failure[ComponentDef]("BOBA_SCHEMA_FIELD", "component version must be at least 1")
    component.custom_validation = try optional_bool(obj, "custom_validation", false)
    component.requires.release()
    component.requires = try parse_string_list_field(obj, "requires")
    component.conflicts.release()
    component.conflicts = try parse_string_list_field(obj, "conflicts")
    component.source.release()
    component.source = try parse_source_span(obj, "source")
    let fields_opt = unsafe: read(obj).get_array("fields") else:
        return schema_failure[ComponentDef]("BOBA_SCHEMA_FIELD", "component requires fields array")
    var fields_array = fields_opt
    var index: ptr_uint = 0
    while index < unsafe: read(fields_array).array_len():
        let item = unsafe: read(fields_array).array_get(index) else:
            return schema_failure[ComponentDef]("BOBA_SCHEMA_FIELD", "missing field entry")
        var field = try parse_field(item)
        match validate_parsed_field(field):
            Option.some as issue:
                field.release()
                return Result[ComponentDef, SchemaError].failure(error = issue.value)
            Option.none:
                pass
        var duplicate = false
        var check: ptr_uint = 0
        while check < component.fields.len():
            let existing = component.fields.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(field.id.as_str()):
                duplicate = true
                break
            if unsafe: read(existing).name.as_str().equal(field.name.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            field.release()
            return schema_failure[ComponentDef]("BOBA_SCHEMA_DUPLICATE", "duplicate field id or binding name in component")
        component.fields.push(field)
        index += 1
    completed = true
    return Result[ComponentDef, SchemaError].success(value = component)


function parse_resource_type(obj: ptr[json.JsonValue]) -> Result[ResourceTypeDef, SchemaError]:
    if not unsafe: read(obj).is_object():
        return schema_failure[ResourceTypeDef]("BOBA_SCHEMA_FIELD", "resource type must be an object")
    let id = try require_string(obj, "id")
    let name = try require_string(obj, "name")
    var resource_type = ResourceTypeDef(
        id = id,
        name = name,
        label = string.String.create(),
        description = string.String.create(),
        version = 1,
        fields = vec.Vec[FieldDef].create(),
        source = SourceSpan.empty(),
    )
    var completed = false
    defer:
        if not completed:
            resource_type.release()
    resource_type.label.release()
    resource_type.label = try optional_string(obj, "label", resource_type.name.as_str())
    resource_type.description.release()
    resource_type.description = try optional_string(obj, "description", "")
    resource_type.version = int<-try optional_long(obj, "version", 1)
    if resource_type.version < 1:
        return schema_failure[ResourceTypeDef]("BOBA_SCHEMA_FIELD", "resource type version must be at least 1")
    resource_type.source.release()
    resource_type.source = try parse_source_span(obj, "source")
    let fields_opt = unsafe: read(obj).get_array("fields") else:
        return schema_failure[ResourceTypeDef]("BOBA_SCHEMA_FIELD", "resource type requires fields array")
    var fields_array = fields_opt
    var index: ptr_uint = 0
    while index < unsafe: read(fields_array).array_len():
        let item = unsafe: read(fields_array).array_get(index) else:
            return schema_failure[ResourceTypeDef]("BOBA_SCHEMA_FIELD", "missing resource field entry")
        var field = try parse_field(item)
        match validate_parsed_field(field):
            Option.some as issue:
                field.release()
                return Result[ResourceTypeDef, SchemaError].failure(error = issue.value)
            Option.none:
                pass
        var duplicate = false
        var check: ptr_uint = 0
        while check < resource_type.fields.len():
            let existing = resource_type.fields.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(field.id.as_str()) or unsafe: read(existing).name.as_str().equal(field.name.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            field.release()
            return schema_failure[ResourceTypeDef]("BOBA_SCHEMA_DUPLICATE", "duplicate field id or binding name in resource type")
        resource_type.fields.push(field)
        index += 1
    completed = true
    return Result[ResourceTypeDef, SchemaError].success(value = resource_type)


function parse_string_list_field(obj: ptr[json.JsonValue], key: str) -> Result[vec.Vec[string.String], SchemaError]:
    var result = vec.Vec[string.String].create()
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
        return Result[vec.Vec[string.String], SchemaError].success(value = result)
    if not unsafe: read(field).is_array():
        return schema_failure[vec.Vec[string.String]]("BOBA_SCHEMA_FIELD", "expected string array field")
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        let item = unsafe: read(field).array_get(index) else:
            break
        match unsafe: read(item).as_string():
            Option.some as parsed:
                result.push(string.String.from_str(parsed.value))
            Option.none:
                return schema_failure[vec.Vec[string.String]]("BOBA_SCHEMA_FIELD", "array entry must be a string")
        index += 1
    completed = true
    return Result[vec.Vec[string.String], SchemaError].success(value = result)


function parse_action(obj: ptr[json.JsonValue]) -> Result[ActionDef, SchemaError]:
    if not unsafe: read(obj).is_object():
        return schema_failure[ActionDef]("BOBA_SCHEMA_FIELD", "action must be an object")
    let id = try require_string(obj, "id")
    var action = ActionDef(
        id = id,
        label = string.String.create(),
        description = string.String.create(),
    )
    var completed = false
    defer:
        if not completed:
            action.release()
    action.label.release()
    action.label = try optional_string(obj, "label", action.id.as_str())
    action.description.release()
    action.description = try optional_string(obj, "description", "")
    completed = true
    return Result[ActionDef, SchemaError].success(value = action)


public function parse_descriptor(root: ptr[json.JsonValue]) -> Result[SchemaRegistry, SchemaError]:
    if not unsafe: read(root).is_object():
        return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FORMAT", "descriptor root must be an object")
    var registry = SchemaRegistry.create()
    var completed = false
    defer:
        if not completed:
            registry.release()
    var format_value = try require_string(root, "format")
    if not format_value.as_str().starts_with("boba.descriptor.v"):
        format_value.release()
        return schema_failure[SchemaRegistry](
            "BOBA_SCHEMA_UNSUPPORTED",
            "unsupported descriptor format (expected boba.descriptor.v1)",
        )
    if not format_value.as_str().equal("boba.descriptor.v1"):
        var message = string.String.create()
        message.append("unsupported descriptor version '")
        message.append(format_value.as_str())
        message.append("' (expected boba.descriptor.v1)")
        format_value.release()
        return Result[SchemaRegistry, SchemaError].failure(
            error = SchemaError(
                code = string.String.from_str("BOBA_SCHEMA_UNSUPPORTED"),
                message = message,
            ),
        )
    registry.format.release()
    registry.format = format_value
    registry.project.release()
    registry.project = try optional_string(root, "project", "")
    match unsafe: read(root).get_object("compiler"):
        Option.some as compiler_payload:
            let compiler = compiler_payload.value
            registry.compiler_version.release()
            registry.compiler_version = try optional_string(compiler, "version", "")
            registry.compiler_commit.release()
            registry.compiler_commit = try optional_string(compiler, "commit", "")
            registry.target.release()
            registry.target = try optional_string(compiler, "target", "")
            registry.inspection_mode.release()
            registry.inspection_mode = try optional_string(compiler, "inspection", "fallback-descriptor")
        Option.none:
            registry.compiler_version.release()
            registry.compiler_version = try optional_string(root, "compiler_version", "")
            registry.compiler_commit.release()
            registry.compiler_commit = try optional_string(root, "compiler_commit", "")
            registry.target.release()
            registry.target = try optional_string(root, "target", "")
            registry.inspection_mode.release()
            registry.inspection_mode = try optional_string(root, "inspection_mode", "fallback-descriptor")
    match unsafe: read(root).get_object("generator"):
        Option.some as generator_payload:
            let generator = generator_payload.value
            registry.generator_version.release()
            registry.generator_version = try optional_string(generator, "version", "1")
        Option.none:
            registry.generator_version.release()
            registry.generator_version = try optional_string(root, "generator_version", "1")
    let components_opt = unsafe: read(root).get_array("components") else:
        return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "descriptor requires components array")
    var components_array = components_opt
    var index: ptr_uint = 0
    while index < unsafe: read(components_array).array_len():
        let item = unsafe: read(components_array).array_get(index) else:
            return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "missing component entry")
        var component = try parse_component(item)
        var duplicate = false
        var check: ptr_uint = 0
        while check < registry.components.len():
            let existing = registry.components.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(component.id.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            component.release()
            return schema_failure[SchemaRegistry]("BOBA_SCHEMA_DUPLICATE", "duplicate component id")
        registry.components.push(component)
        index += 1
    let resources_opt = unsafe: read(root).get_array("resources")
    match resources_opt:
        Option.some as resources_array:
            var res_index: ptr_uint = 0
            while res_index < unsafe: read(resources_array.value).array_len():
                let item = unsafe: read(resources_array.value).array_get(res_index) else:
                    return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "missing resource type entry")
                var resource_type = try parse_resource_type(item)
                var res_duplicate = false
                var rcheck: ptr_uint = 0
                while rcheck < registry.resources.len():
                    let existing = registry.resources.get(rcheck) else:
                        break
                    if unsafe: read(existing).id.as_str().equal(resource_type.id.as_str()):
                        res_duplicate = true
                        break
                    rcheck += 1
                if res_duplicate:
                    resource_type.release()
                    return schema_failure[SchemaRegistry]("BOBA_SCHEMA_DUPLICATE", "duplicate resource type id")
                registry.resources.push(resource_type)
                res_index += 1
        Option.none:
            pass
    # Validate reference field target types now that all resource types are known.
    var check_comp_index: ptr_uint = 0
    while check_comp_index < registry.components.len():
        let comp_ptr = registry.components.get(check_comp_index) else:
            break
        let comp_fields = unsafe: read(comp_ptr).fields
        var cf_index: ptr_uint = 0
        while cf_index < comp_fields.len():
            let field_ptr = comp_fields.get(cf_index) else:
                break
            let field = unsafe: read(field_ptr)
            if field.kind == value.FieldKind.reference:
                if registry.find_resource_type(field.reference_type_id.as_str()) == null:
                    return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "reference field targets unknown resource type")
            cf_index += 1
        check_comp_index += 1
    var check_res_index: ptr_uint = 0
    while check_res_index < registry.resources.len():
        let res_ptr = registry.resources.get(check_res_index) else:
            break
        let res_fields = unsafe: read(res_ptr).fields
        var rf_index: ptr_uint = 0
        while rf_index < res_fields.len():
            let field_ptr = res_fields.get(rf_index) else:
                break
            let field = unsafe: read(field_ptr)
            if field.kind == value.FieldKind.reference:
                if registry.find_resource_type(field.reference_type_id.as_str()) == null:
                    return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "resource reference field targets unknown resource type")
            rf_index += 1
        check_res_index += 1
    var ref_index: ptr_uint = 0
    while ref_index < registry.components.len():
        let comp_ptr = registry.components.get(ref_index) else:
            break
        let comp = unsafe: read(comp_ptr)
        var rindex: ptr_uint = 0
        while rindex < comp.requires.len():
            let ref_ptr = comp.requires.get(rindex) else:
                break
            let ref_name = unsafe: read(ref_ptr).as_str()
            if ref_name.equal(comp.id.as_str()):
                return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "component cannot require itself")
            if registry.find_component(ref_name) == null:
                return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "component requires an unknown component type")
            rindex += 1
        var cindex: ptr_uint = 0
        while cindex < comp.conflicts.len():
            let ref_ptr = comp.conflicts.get(cindex) else:
                break
            let ref_name = unsafe: read(ref_ptr).as_str()
            if ref_name.equal(comp.id.as_str()):
                return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "component cannot conflict with itself")
            if registry.find_component(ref_name) == null:
                return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "component conflicts with an unknown component type")
            cindex += 1
        ref_index += 1
    let actions_opt = unsafe: read(root).get_array("actions") else:
        completed = true
        return Result[SchemaRegistry, SchemaError].success(value = registry)
    var actions_array = actions_opt
    index = 0
    while index < unsafe: read(actions_array).array_len():
        let item = unsafe: read(actions_array).array_get(index) else:
            return schema_failure[SchemaRegistry]("BOBA_SCHEMA_FIELD", "missing action entry")
        var action = try parse_action(item)
        var duplicate = false
        var check: ptr_uint = 0
        while check < registry.actions.len():
            let existing = registry.actions.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(action.id.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            action.release()
            return schema_failure[SchemaRegistry]("BOBA_SCHEMA_DUPLICATE", "duplicate action id")
        registry.actions.push(action)
        index += 1
    completed = true
    return Result[SchemaRegistry, SchemaError].success(value = registry)


function value_matches_kind(expected: value.FieldKind, actual: value.FieldKind) -> bool:
    return expected == actual


function range_issue(component: ComponentDef, field: FieldDef, actual: long) -> ValidationIssue:
    var issue = make_validation_issue("BOBA_RANGE", "")
    var message = string.String.create()
    message.append(component.label.as_str())
    if field.has_min_int and field.has_max_int:
        message.append(" must be between ")
        fmt.append_long(ref_of(message), field.min_int)
        message.append(" and ")
        fmt.append_long(ref_of(message), field.max_int)
        message.append(".")
        issue.has_min = true
        issue.min_int = field.min_int
        issue.has_max = true
        issue.max_int = field.max_int
    else if field.has_min_int:
        message.append(" must be at least ")
        fmt.append_long(ref_of(message), field.min_int)
        message.append(".")
        issue.has_min = true
        issue.min_int = field.min_int
    else:
        message.append(" must be at most ")
        fmt.append_long(ref_of(message), field.max_int)
        message.append(".")
        issue.has_max = true
        issue.max_int = field.max_int
    issue.message.release()
    issue.message = message
    issue.has_actual_int = true
    issue.actual_int = actual
    return issue


function enum_allows(field: FieldDef, candidate: long) -> bool:
    var index: ptr_uint = 0
    while index < field.choices.len():
        let item = field.choices.get(index) else:
            break
        if unsafe: read(item).value == candidate:
            return true
        index += 1
    return false


function check_value_against_field(component: ComponentDef, field: FieldDef, item: value.FieldValue, require_editable: bool) -> Option[ValidationIssue]:
    if require_editable and not field.editable:
        return Option[ValidationIssue].some(value = make_validation_issue(
            "BOBA_READ_ONLY_FIELD",
            "field is read-only",
        ))
    if not value_matches_kind(field.kind, item.kind):
        var message = string.String.create()
        message.append(field.label.as_str())
        message.append(" expects ")
        message.append(value.field_kind_name(field.kind))
        message.append(".")
        var issue = make_validation_issue("BOBA_TYPE", "")
        issue.message.release()
        issue.message = message
        return Option[ValidationIssue].some(value = issue)
    if field.kind == value.FieldKind.reference and item.text_value.as_str().len == 0:
        return Option[ValidationIssue].some(value = make_validation_issue(
            "BOBA_TYPE",
            "asset reference must not be empty",
        ))
    if field.kind == value.FieldKind.integer:
        if field.has_min_int and item.int_value < field.min_int:
            return Option[ValidationIssue].some(value = range_issue(component, field, item.int_value))
        if field.has_max_int and item.int_value > field.max_int:
            return Option[ValidationIssue].some(value = range_issue(component, field, item.int_value))
    if field.kind == value.FieldKind.enum_:
        if not enum_allows(field, item.int_value):
            return Option[ValidationIssue].some(value = make_validation_issue(
                "BOBA_ENUM_VALUE",
                "value is not one of the declared enum choices",
            ))
    if field.kind == value.FieldKind.floating:
        if field.has_min_float and item.float_value < field.min_float:
            return Option[ValidationIssue].some(value = make_validation_issue(
                "BOBA_RANGE",
                "value is below the declared range",
            ))
        if field.has_max_float and item.float_value > field.max_float:
            return Option[ValidationIssue].some(value = make_validation_issue(
                "BOBA_RANGE",
                "value exceeds the declared range",
            ))
    return Option[ValidationIssue].none()


extending SchemaRegistry:
    public function decode_field_value(
        component_id: str,
        field_id: str,
        item: ptr[json.JsonValue],
        require_editable: bool,
    ) -> Result[value.FieldValue, ValidationIssue]:
        let component = this.find_component(component_id) else:
            return Result[value.FieldValue, ValidationIssue].failure(
                error = make_validation_issue("BOBA_UNKNOWN_TYPE", "unknown component type"),
            )
        let field = this.find_field(component_id, field_id) else:
            return Result[value.FieldValue, ValidationIssue].failure(
                error = make_validation_issue("BOBA_UNKNOWN_FIELD", "unknown component field"),
            )
        var decoded: value.FieldValue
        match unsafe: read(field).kind:
            value.FieldKind.boolean:
                match unsafe: read(item).as_bool():
                    Option.some as parsed:
                        decoded = value.field_bool(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected boolean value"),
                        )
            value.FieldKind.integer:
                match unsafe: read(item).as_int():
                    Option.some as parsed:
                        decoded = value.field_int(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected integer value"),
                        )
            value.FieldKind.enum_:
                match unsafe: read(item).as_int():
                    Option.some as parsed:
                        decoded = value.field_enum(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected enum integer value"),
                        )
            value.FieldKind.floating:
                if unsafe: read(item).kind != json.JsonKind.float_:
                    return Result[value.FieldValue, ValidationIssue].failure(
                        error = make_validation_issue("BOBA_TYPE", "expected floating value"),
                    )
                let parsed = unsafe: read(item).float_value
                decoded = value.field_float(parsed)
            value.FieldKind.text:
                match unsafe: read(item).as_string():
                    Option.some as parsed:
                        decoded = value.field_text(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected text value"),
                        )
            value.FieldKind.reference:
                var ref_decoded = parse_reference_id(item) else as failure:
                    var failure_msg = failure.message
                    failure.code.release()
                    return Result[value.FieldValue, ValidationIssue].failure(
                        error = ValidationIssue(
                            code = string.String.from_str("BOBA_TYPE"),
                            message = failure_msg,
                            has_actual_int = false,
                            actual_int = 0,
                            has_min = false,
                            min_int = 0,
                            has_max = false,
                            max_int = 0,
                        ),
                    )
                decoded = value.field_reference(ref_decoded.as_str())
                ref_decoded.release()
        let issue_opt = check_value_against_field(unsafe: read(component), unsafe: read(field), decoded, require_editable)
        match issue_opt:
            Option.some as issue_payload:
                decoded.release()
                return Result[value.FieldValue, ValidationIssue].failure(error = issue_payload.value)
            Option.none:
                return Result[value.FieldValue, ValidationIssue].success(value = decoded)

    public function check_resource_field_value(
        resource_type_id: str,
        field_id: str,
        item: value.FieldValue,
        require_editable: bool,
    ) -> Option[ValidationIssue]:
        let field_ptr = this.find_resource_field(resource_type_id, field_id) else:
            return Option[ValidationIssue].some(value = make_validation_issue("BOBA_UNKNOWN_FIELD", "unknown resource field"))
        let field = unsafe: read(field_ptr)
        if require_editable and not field.editable:
            return Option[ValidationIssue].some(value = make_validation_issue("BOBA_READ_ONLY_FIELD", "resource field is read-only"))
        if not value_matches_kind(field.kind, item.kind):
            var message = string.String.create()
            message.append(field.label.as_str())
            message.append(" expects ")
            message.append(value.field_kind_name(field.kind))
            message.append(".")
            var issue = make_validation_issue("BOBA_TYPE", "")
            issue.message.release()
            issue.message = message
            return Option[ValidationIssue].some(value = issue)
        if field.kind == value.FieldKind.reference and item.text_value.as_str().len == 0:
            return Option[ValidationIssue].some(value = make_validation_issue("BOBA_TYPE", "asset reference must not be empty"))
        if field.kind == value.FieldKind.integer:
            if field.has_min_int and item.int_value < field.min_int:
                return Option[ValidationIssue].some(value = make_validation_issue("BOBA_RANGE", "value is below the declared range"))
            if field.has_max_int and item.int_value > field.max_int:
                return Option[ValidationIssue].some(value = make_validation_issue("BOBA_RANGE", "value exceeds the declared range"))
        if field.kind == value.FieldKind.enum_:
            if not enum_allows(field, item.int_value):
                return Option[ValidationIssue].some(value = make_validation_issue("BOBA_ENUM_VALUE", "value is not one of the declared enum choices"))
        if field.kind == value.FieldKind.floating:
            if field.has_min_float and item.float_value < field.min_float:
                return Option[ValidationIssue].some(value = make_validation_issue("BOBA_RANGE", "value is below the declared range"))
            if field.has_max_float and item.float_value > field.max_float:
                return Option[ValidationIssue].some(value = make_validation_issue("BOBA_RANGE", "value exceeds the declared range"))
        return Option[ValidationIssue].none()

    public function decode_field_value_for_resource(
        resource_type_id: str,
        field_id: str,
        item: ptr[json.JsonValue],
        require_editable: bool,
    ) -> Result[value.FieldValue, ValidationIssue]:
        let field_ptr = this.find_resource_field(resource_type_id, field_id) else:
            return Result[value.FieldValue, ValidationIssue].failure(
                error = make_validation_issue("BOBA_UNKNOWN_FIELD", "unknown resource field"),
            )
        let field = unsafe: read(field_ptr)
        var decoded: value.FieldValue
        match field.kind:
            value.FieldKind.boolean:
                match unsafe: read(item).as_bool():
                    Option.some as parsed:
                        decoded = value.field_bool(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected boolean value"),
                        )
            value.FieldKind.integer:
                match unsafe: read(item).as_int():
                    Option.some as parsed:
                        decoded = value.field_int(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected integer value"),
                        )
            value.FieldKind.enum_:
                match unsafe: read(item).as_int():
                    Option.some as parsed:
                        decoded = value.field_enum(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected enum integer value"),
                        )
            value.FieldKind.floating:
                if unsafe: read(item).kind != json.JsonKind.float_:
                    return Result[value.FieldValue, ValidationIssue].failure(
                        error = make_validation_issue("BOBA_TYPE", "expected floating value"),
                    )
                decoded = value.field_float(unsafe: read(item).float_value)
            value.FieldKind.text:
                match unsafe: read(item).as_string():
                    Option.some as parsed:
                        decoded = value.field_text(parsed.value)
                    Option.none:
                        return Result[value.FieldValue, ValidationIssue].failure(
                            error = make_validation_issue("BOBA_TYPE", "expected text value"),
                        )
            value.FieldKind.reference:
                var ref_decoded = parse_reference_id(item) else as failure:
                    var failure_msg = failure.message
                    failure.code.release()
                    var ref_issue = make_validation_issue("BOBA_TYPE", failure_msg.as_str())
                    failure_msg.release()
                    return Result[value.FieldValue, ValidationIssue].failure(error = ref_issue)
                decoded = value.field_reference(ref_decoded.as_str())
                ref_decoded.release()
        match this.check_resource_field_value(resource_type_id, field_id, decoded, require_editable):
            Option.some as issue:
                decoded.release()
                return Result[value.FieldValue, ValidationIssue].failure(error = issue.value)
            Option.none:
                return Result[value.FieldValue, ValidationIssue].success(value = decoded)

    public function check_field_value(
        component_id: str,
        field_id: str,
        item: value.FieldValue,
        require_editable: bool,
    ) -> Option[ValidationIssue]:
        let component = this.find_component(component_id) else:
            return Option[ValidationIssue].some(value = make_validation_issue("BOBA_UNKNOWN_TYPE", "unknown component type"))
        let field = this.find_field(component_id, field_id) else:
            return Option[ValidationIssue].some(value = make_validation_issue("BOBA_UNKNOWN_FIELD", "unknown component field"))
        return check_value_against_field(unsafe: read(component), unsafe: read(field), item, require_editable)


function append_sorted_indices(indices: ref[vec.Vec[ptr_uint]], keys: vec.Vec[string.String]) -> void:
    indices.clear()
    var index: ptr_uint = 0
    while index < keys.len():
        indices.push(index)
        index += 1
    var i: ptr_uint = 1
    while i < indices.len():
        let current_ptr = indices.get(i) else:
            break
        let current = unsafe: read(current_ptr)
        let current_key_ptr = keys.get(current) else:
            break
        let current_key = unsafe: read(current_key_ptr).as_str()
        var j = i
        while j > 0:
            let prev_ptr = indices.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            let prev_key_ptr = keys.get(prev) else:
                break
            let prev_key = unsafe: read(prev_key_ptr).as_str()
            if prev_key.compare(current_key) <= 0:
                break
            unsafe: read(prev_ptr) = current
            let write_ptr = indices.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1


function string_vec_to_json(items: vec.Vec[string.String]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < items.len():
        let item = items.get(index) else:
            break
        arr.push_string(unsafe: read(item).as_str())
        index += 1
    return arr


function build_field_save_json(field: FieldDef) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("id", field.id.as_str())
    obj.set_string("kind", value.field_kind_name(field.kind))
    if field.kind == value.FieldKind.reference:
        obj.set_string("reference_type", field.reference_type_id.as_str())
    if field.has_min_int:
        obj.set_int("min", field.min_int)
    if field.has_max_int:
        obj.set_int("max", field.max_int)
    if field.has_min_float:
        obj.set_float("min", field.min_float)
    if field.has_max_float:
        obj.set_float("max", field.max_float)
    obj.set_bool("editable", field.editable)
    obj.set_bool("persistent", field.persistent)
    obj.set_bool("transient", field.transient)
    obj.set_bool("sensitive", field.sensitive)
    if field.has_default:
        obj.set("default", field_value_to_json(field.default_value))
    if field.kind == value.FieldKind.enum_:
        var choices_json = json.make_array()
        var index: ptr_uint = 0
        while index < field.choices.len():
            let item = field.choices.get(index) else:
                break
            let choice = unsafe: read(item)
            if not has_choice_value(choices_json, choice.value):
                choices_json.push_int(choice.value)
            index += 1
        sort_int_array(ref_of(choices_json))
        obj.set("choices", choices_json)
    return obj


function has_choice_value(array_value: json.JsonValue, candidate: long) -> bool:
    var index: ptr_uint = 0
    while index < array_value.array_values.len():
        let item = array_value.array_values.get(index) else:
            return false
        if unsafe: read(item).int_value == candidate:
            return true
        index += 1
    return false


function sort_int_array(array_value: ref[json.JsonValue]) -> void:
    var i: ptr_uint = 1
    while i < array_value.array_values.len():
        let current_ptr = array_value.array_values.get(i) else:
            break
        let current = unsafe: read(current_ptr)
        var j = i
        while j > 0:
            let prev_ptr = array_value.array_values.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.int_value <= current.int_value:
                break
            unsafe: read(prev_ptr) = current
            let write_ptr = array_value.array_values.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1


function build_fields_json(fields: vec.Vec[FieldDef], bindings: bool) -> json.JsonValue:
    var array_value = json.make_array()
    var keys = vec.Vec[string.String].create()
    defer: keys.release()
    var index: ptr_uint = 0
    while index < fields.len():
        let item = fields.get(index) else:
            break
        keys.push(string.String.from_str(unsafe: read(item).id.as_str()))
        index += 1
    var indices = vec.Vec[ptr_uint].create()
    defer: indices.release()
    append_sorted_indices(ref_of(indices), keys)
    var k: ptr_uint = 0
    while k < keys.len():
        let kp = keys.get(k) else:
            break
        unsafe: read(kp).release()
        k += 1
    var out_index: ptr_uint = 0
    while out_index < indices.len():
        let index_ptr = indices.get(out_index) else:
            break
        let field_index = unsafe: read(index_ptr)
        let field_ptr = fields.get(field_index) else:
            break
        let field = unsafe: read(field_ptr)
        var obj = json.make_object()
        obj.set_string("id", field.id.as_str())
        if bindings:
            obj.set_string("name", field.name.as_str())
            obj.set_bool("editable", field.editable)
        obj.set_string("kind", value.field_kind_name(field.kind))
        if field.kind == value.FieldKind.reference:
            obj.set_string("reference_type", field.reference_type_id.as_str())
        if field.has_min_int:
            obj.set_int("min", field.min_int)
        if field.has_max_int:
            obj.set_int("max", field.max_int)
        if field.has_min_float:
            obj.set_float("min", field.min_float)
        if field.has_max_float:
            obj.set_float("max", field.max_float)
        if field.kind == value.FieldKind.enum_:
            var choices_array = json.make_array()
            var cindex: ptr_uint = 0
            while cindex < field.choices.len():
                let citem = field.choices.get(cindex) else:
                    break
                choices_array.push_int(unsafe: read(citem).value)
                cindex += 1
            sort_int_array(ref_of(choices_array))
            obj.set("choices", choices_array)
        if field.has_default:
            obj.set("default", field_value_to_json(field.default_value))
        if not bindings:
            obj.set_bool("persistent", field.persistent)
            obj.set_bool("transient", field.transient)
            obj.set_bool("sensitive", field.sensitive)
        array_value.push(obj)
        out_index += 1
    return array_value


function build_save_schema_json(registry: SchemaRegistry) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", "boba.save-schema.v1")
    var comps = json.make_array()
    var keys = vec.Vec[string.String].create()
    defer: keys.release()
    var index: ptr_uint = 0
    while index < registry.components.len():
        let item = registry.components.get(index) else:
            break
        keys.push(string.String.from_str(unsafe: read(item).id.as_str()))
        index += 1
    var indices = vec.Vec[ptr_uint].create()
    defer: indices.release()
    append_sorted_indices(ref_of(indices), keys)
    var k: ptr_uint = 0
    while k < keys.len():
        let kp = keys.get(k) else:
            break
        unsafe: read(kp).release()
        k += 1
    var out_index: ptr_uint = 0
    while out_index < indices.len():
        let index_ptr = indices.get(out_index) else:
            break
        let comp_ptr = registry.components.get(unsafe: read(index_ptr)) else:
            break
        let comp = unsafe: read(comp_ptr)
        var obj = json.make_object()
        obj.set_string("id", comp.id.as_str())
        obj.set_int("version", long<-comp.version)
        obj.set_bool("custom_validation", comp.custom_validation)
        obj.set("requires", string_vec_to_json(comp.requires))
        obj.set("conflicts", string_vec_to_json(comp.conflicts))
        obj.set("fields", build_fields_json(comp.fields, false))
        comps.push(obj)
        out_index += 1
    root.set("components", comps)
    var res_arr = json.make_array()
    var res_keys = vec.Vec[string.String].create()
    defer: res_keys.release()
    var res_i: ptr_uint = 0
    while res_i < registry.resources.len():
        let item = registry.resources.get(res_i) else:
            break
        res_keys.push(string.String.from_str(unsafe: read(item).id.as_str()))
        res_i += 1
    var res_indices = vec.Vec[ptr_uint].create()
    defer: res_indices.release()
    append_sorted_indices(ref_of(res_indices), res_keys)
    var rk: ptr_uint = 0
    while rk < res_keys.len():
        let kp = res_keys.get(rk) else:
            break
        unsafe: read(kp).release()
        rk += 1
    var out_res_i: ptr_uint = 0
    while out_res_i < res_indices.len():
        let index_ptr = res_indices.get(out_res_i) else:
            break
        let res_ptr = registry.resources.get(unsafe: read(index_ptr)) else:
            break
        let res_def = unsafe: read(res_ptr)
        var obj = json.make_object()
        obj.set_string("id", res_def.id.as_str())
        obj.set_string("name", res_def.name.as_str())
        obj.set_int("version", long<-res_def.version)
        obj.set("fields", build_fields_json(res_def.fields, false))
        res_arr.push(obj)
        out_res_i += 1
    if res_arr.array_len() > 0:
        root.set("resources", res_arr)
    else:
        res_arr.release()
    return root


function build_runner_bindings_json(
    registry: SchemaRegistry,
    compiler_version: str,
    compiler_commit: str,
    target: str,
    generator_version: str,
    deps_fingerprint: str,
    metadata_source: str,
    analysis_entry: str,
    analysis_sha256: str,
    descriptor_sha256: str,
    implementation_fingerprint: str,
) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", "boba.runner-bindings.v1")
    root.set_string("compiler_version", compiler_version)
    root.set_string("compiler_commit", compiler_commit)
    root.set_string("target", target)
    root.set_string("generator_version", generator_version)
    root.set_string("deps_fingerprint", deps_fingerprint)
    root.set_string("metadata_source", metadata_source)
    root.set_string("analysis_entry", analysis_entry)
    root.set_string("analysis_sha256", analysis_sha256)
    root.set_string("descriptor_sha256", descriptor_sha256)
    root.set_string("implementation_fingerprint", implementation_fingerprint)
    var comps = json.make_array()
    var keys = vec.Vec[string.String].create()
    defer: keys.release()
    var index: ptr_uint = 0
    while index < registry.components.len():
        let item = registry.components.get(index) else:
            break
        keys.push(string.String.from_str(unsafe: read(item).id.as_str()))
        index += 1
    var indices = vec.Vec[ptr_uint].create()
    defer: indices.release()
    append_sorted_indices(ref_of(indices), keys)
    var k: ptr_uint = 0
    while k < keys.len():
        let kp = keys.get(k) else:
            break
        unsafe: read(kp).release()
        k += 1
    var out_index: ptr_uint = 0
    while out_index < indices.len():
        let index_ptr = indices.get(out_index) else:
            break
        let comp_ptr = registry.components.get(unsafe: read(index_ptr)) else:
            break
        let comp = unsafe: read(comp_ptr)
        var obj = json.make_object()
        obj.set_string("id", comp.id.as_str())
        obj.set_string("name", comp.name.as_str())
        obj.set_int("version", long<-comp.version)
        obj.set_bool("custom_validation", comp.custom_validation)
        obj.set("requires", string_vec_to_json(comp.requires))
        obj.set("conflicts", string_vec_to_json(comp.conflicts))
        obj.set("fields", build_fields_json(comp.fields, true))
        comps.push(obj)
        out_index += 1
    root.set("components", comps)
    var actions = json.make_array()
    var action_keys = vec.Vec[string.String].create()
    defer: action_keys.release()
    index = 0
    while index < registry.actions.len():
        let item = registry.actions.get(index) else:
            break
        action_keys.push(string.String.from_str(unsafe: read(item).id.as_str()))
        index += 1
    var action_indices = vec.Vec[ptr_uint].create()
    defer: action_indices.release()
    append_sorted_indices(ref_of(action_indices), action_keys)
    k = 0
    while k < action_keys.len():
        let kp = action_keys.get(k) else:
            break
        unsafe: read(kp).release()
        k += 1
    out_index = 0
    while out_index < action_indices.len():
        let index_ptr = action_indices.get(out_index) else:
            break
        let action_ptr = registry.actions.get(unsafe: read(index_ptr)) else:
            break
        actions.push_string(unsafe: read(action_ptr).id.as_str())
        out_index += 1
    root.set("actions", actions)
    return root


function hash_json(value: json.JsonValue) -> string.String:
    var text_value = json.render_json(value)
    defer: text_value.release()
    return crypto.sha256_to_str(text_ops.as_byte_span(text_value.as_str()))


public function save_schema_fingerprint(registry: SchemaRegistry) -> string.String:
    var schema_json = build_save_schema_json(registry)
    defer: schema_json.release()
    return hash_json(schema_json)


public function runner_fingerprint(
    registry: SchemaRegistry,
    compiler_version: str,
    compiler_commit: str,
    target: str,
    generator_version: str,
    deps_fingerprint: str,
    metadata_source: str,
    analysis_entry: str,
    analysis_sha256: str,
    descriptor_sha256: str,
    implementation_fingerprint: str = "",
) -> string.String:
    var bindings = build_runner_bindings_json(
        registry,
        compiler_version,
        compiler_commit,
        target,
        generator_version,
        deps_fingerprint,
        metadata_source,
        analysis_entry,
        analysis_sha256,
        descriptor_sha256,
        implementation_fingerprint,
    )
    defer: bindings.release()
    return hash_json(bindings)
