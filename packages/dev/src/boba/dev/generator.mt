## Deterministic per-game adapter and manifest generator.

import std.fmt as fmt_mod
import std.fs as fs
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public const GENERATOR_VERSION: str = "1"


struct ComponentOut:
    index: ptr_uint
    def_ptr: ptr[schema_mod.ComponentDef]


struct FieldOut:
    index: ptr_uint
    def_ptr: ptr[schema_mod.FieldDef]


function ascii_lower(byte_value: ubyte) -> ubyte:
    if byte_value >= 65 and byte_value <= 90:
        return byte_value + 32
    return byte_value


function snake_case(name: str) -> string.String:
    var result = string.String.create()
    var index: ptr_uint = 0
    while index < name.len:
        let b = name.byte_at(index)
        if b >= 65 and b <= 90:
            if index > 0:
                result.push_byte(95)
            result.push_byte(ascii_lower(b))
        else:
            result.push_byte(b)
        index += 1
    return result


function field_type_text(kind: value_mod.FieldKind) -> str:
    match kind:
        value_mod.FieldKind.boolean:
            return "bool"
        value_mod.FieldKind.integer:
            return "int"
        value_mod.FieldKind.enum_:
            return "int"
        value_mod.FieldKind.floating:
            return "double"
        value_mod.FieldKind.text:
            return "string.String"
        value_mod.FieldKind.reference:
            return "string.String"
    return "int"

function sorted_components(registry: schema_mod.SchemaRegistry) -> vec.Vec[ComponentOut]:
    var result = vec.Vec[ComponentOut].with_capacity(registry.components.len())
    var index: ptr_uint = 0
    while index < registry.components.len():
        let def_ptr = registry.components.get(index) else:
            break
        result.push(ComponentOut(index = index, def_ptr = def_ptr))
        index += 1
    var i: ptr_uint = 1
    while i < result.len():
        let cur_ptr = result.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        let cur_id = unsafe: read(cur.def_ptr).id.as_str()
        var j = i
        while j > 0:
            let prev_ptr = result.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            let prev_id = unsafe: read(prev.def_ptr).id.as_str()
            if prev_id.compare(cur_id) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = result.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    return result


function sorted_fields(component: schema_mod.ComponentDef) -> vec.Vec[FieldOut]:
    var result = vec.Vec[FieldOut].with_capacity(component.fields.len())
    var index: ptr_uint = 0
    while index < component.fields.len():
        let field_ptr = component.fields.get(index) else:
            break
        result.push(FieldOut(index = index, def_ptr = field_ptr))
        index += 1
    var i: ptr_uint = 1
    while i < result.len():
        let cur_ptr = result.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        let cur_id = unsafe: read(cur.def_ptr).id.as_str()
        var j = i
        while j > 0:
            let prev_ptr = result.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            let prev_id = unsafe: read(prev.def_ptr).id.as_str()
            if prev_id.compare(cur_id) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = result.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    return result


function append_line(output: ref[string.String], text_value: str) -> void:
    output.append(text_value)
    output.push_byte(10)


function append_decode_expression(output: ref[string.String], kind: value_mod.FieldKind, local_name: str) -> void:
    match kind:
        value_mod.FieldKind.boolean:
            output.append(local_name)
            output.append(".bool_value")
        value_mod.FieldKind.integer:
            output.append("int<-")
            output.append(local_name)
            output.append(".int_value")
        value_mod.FieldKind.enum_:
            output.append("int<-")
            output.append(local_name)
            output.append(".int_value")
        value_mod.FieldKind.floating:
            output.append(local_name)
            output.append(".float_value")
        value_mod.FieldKind.text:
            output.append("string.String.from_str(")
            output.append(local_name)
            output.append(".text_value.as_str())")
        value_mod.FieldKind.reference:
            output.append("string.String.from_str(")
            output.append(local_name)
            output.append(".text_value.as_str())")


function generate_component_source(output: ref[string.String], component: schema_mod.ComponentDef) -> void:
    var suffix = snake_case(component.name.as_str())
    defer: suffix.release()
    let type_name = component.name.as_str()
    var fields = sorted_fields(component)
    defer: fields.release()
    # decode
    output.append("public function decode_")
    output.append(suffix.as_str())
    output.append("(values: ref[vec.Vec[value_mod.FieldValue]]) -> Result[game_schema.")
    output.append(type_name)
    output.append(", string.String]:\n")
    var index: ptr_uint = 0
    while index < fields.len():
        let entry_ptr = fields.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let field = unsafe: read(entry.def_ptr)
        var field_local = string.String.create()
        field_local.append("f_")
        fmt_mod.append_ptr_uint(ref_of(field_local), entry.index)
        defer: field_local.release()
        output.append("    if values.len() <= ")
        fmt_mod.append_ptr_uint(output, entry.index)
        output.append(":\n")
        output.append("        return Result[game_schema.")
        output.append(type_name)
        output.append(", string.String].failure(error = string.String.from_str(\"missing field ")
        output.append(field.id.as_str())
        output.append("\"))\n")
        output.append("    let ")
        output.append(field_local.as_str())
        output.append("_ptr = values.get(")
        fmt_mod.append_ptr_uint(output, entry.index)
        output.append(") else:\n")
        output.append("        return Result[game_schema.")
        output.append(type_name)
        output.append(", string.String].failure(error = string.String.from_str(\"missing field ")
        output.append(field.id.as_str())
        output.append("\"))\n")
        output.append("    let ")
        output.append(field_local.as_str())
        output.append(" = unsafe: read(")
        output.append(field_local.as_str())
        output.append("_ptr)\n")
        output.append("    if ")
        output.append(field_local.as_str())
        output.append(".kind != value_mod.FieldKind.")
        output.append(value_kind_ident(field.kind))
        output.append(":\n")
        output.append("        return Result[game_schema.")
        output.append(type_name)
        output.append(", string.String].failure(error = string.String.from_str(\"wrong field kind for ")
        output.append(field.id.as_str())
        output.append("\"))\n")
        index += 1
    output.append("    return Result[game_schema.")
    output.append(type_name)
    output.append(", string.String].success(value = game_schema.")
    output.append(type_name)
    output.append("(\n")
    index = 0
    while index < fields.len():
        let entry_ptr = fields.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let field = unsafe: read(entry.def_ptr)
        var field_local = string.String.create()
        field_local.append("f_")
        fmt_mod.append_ptr_uint(ref_of(field_local), entry.index)
        defer: field_local.release()
        output.append("        ")
        output.append(field.name.as_str())
        output.append(" = ")
        append_decode_expression(output, field.kind, field_local.as_str())
        output.append(",\n")
        index += 1
    output.append("    ))\n\n")
    # validate
    output.append("public function validate_")
    output.append(suffix.as_str())
    output.append("(value: game_schema.")
    output.append(type_name)
    output.append(") -> Result[bool, string.String]:\n")
    var has_constraint = false
    index = 0
    while index < fields.len():
        let entry_ptr = fields.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let field = unsafe: read(entry.def_ptr)
        var check = string.String.create()
        check.append("value.")
        check.append(field.name.as_str())
        if field.kind == value_mod.FieldKind.integer or field.kind == value_mod.FieldKind.enum_:
            if field.has_min_int:
                output.append("    if ")
                output.append(check.as_str())
                output.append(" < int<-")
                fmt_mod.append_long(output, field.min_int)
                output.append(":\n")
                output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"")
                output.append(field.label.as_str())
                output.append(" is below minimum\"))\n")
                has_constraint = true
            if field.has_max_int and field.kind == value_mod.FieldKind.integer:
                output.append("    if ")
                output.append(check.as_str())
                output.append(" > int<-")
                fmt_mod.append_long(output, field.max_int)
                output.append(":\n")
                output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"")
                output.append(field.label.as_str())
                output.append(" exceeds maximum\"))\n")
                has_constraint = true
            if field.kind == value_mod.FieldKind.enum_ and field.choices.len() > 0:
                output.append("    if not (")
                var cindex: ptr_uint = 0
                while cindex < field.choices.len():
                    if cindex > 0:
                        output.append(" or ")
                    let choice = field.choices.get(cindex) else:
                        break
                    output.append(check.as_str())
                    output.append(" == int<-")
                    fmt_mod.append_long(output, unsafe: read(choice).value)
                    cindex += 1
                output.append("):\n")
                output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"")
                output.append(field.label.as_str())
                output.append(" is not an allowed choice\"))\n")
                has_constraint = true
        if field.kind == value_mod.FieldKind.floating:
            if field.has_min_float:
                output.append("    if ")
                output.append(check.as_str())
                output.append(" < ")
                fmt_mod.append_double_full(output, field.min_float)
                output.append(":\n")
                output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"")
                output.append(field.label.as_str())
                output.append(" is below minimum\"))\n")
                has_constraint = true
            if field.has_max_float:
                output.append("    if ")
                output.append(check.as_str())
                output.append(" > ")
                fmt_mod.append_double_full(output, field.max_float)
                output.append(":\n")
                output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"")
                output.append(field.label.as_str())
                output.append(" exceeds maximum\"))\n")
                has_constraint = true
        if field.kind == value_mod.FieldKind.reference:
            output.append("    if value.")
            output.append(field.name.as_str())
            output.append(".len == 0:\n")
            output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"")
            output.append(field.label.as_str())
            output.append(" is empty\"))\n")
            has_constraint = true
        check.release()
        index += 1
    if not has_constraint:
        output.append("    let _ = value\n")
    output.append("    return Result[bool, string.String].success(value = true)\n\n")
    # get
    output.append("public function get_")
    output.append(suffix.as_str())
    output.append("(world: ref[world_mod.World], node: world_mod.NodeHandle) -> Result[game_schema.")
    output.append(type_name)
    output.append(", errors.RuntimeError]:\n")
    index = 0
    while index < fields.len():
        let entry_ptr = fields.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let field = unsafe: read(entry.def_ptr)
        var local_name = string.String.create()
        local_name.append("v_")
        fmt_mod.append_ptr_uint(ref_of(local_name), entry.index)
        defer: local_name.release()
        output.append("    let ")
        output.append(local_name.as_str())
        output.append(" = ")
        match field.kind:
            value_mod.FieldKind.boolean:
                output.append("world.get_bool_field(node, \"")
            value_mod.FieldKind.integer:
                output.append("world.get_int_field(node, \"")
            value_mod.FieldKind.enum_:
                output.append("world.get_int_field(node, \"")
            value_mod.FieldKind.floating:
                output.append("world.get_float_field(node, \"")
            value_mod.FieldKind.text:
                output.append("world.get_text_field(node, \"")
            value_mod.FieldKind.reference:
                output.append("world.get_reference_field(node, \"")
        output.append(component.id.as_str())
        output.append("\", \"")
        output.append(field.id.as_str())
        output.append("\") else:\n")
        output.append("        return Result[game_schema.")
        output.append(type_name)
        output.append(", errors.RuntimeError].failure(error = errors.make_runtime_error(\"BOBA_MISSING_FIELD\", \"missing component field\"))\n")
        index += 1
    output.append("    return Result[game_schema.")
    output.append(type_name)
    output.append(", errors.RuntimeError].success(value = game_schema.")
    output.append(type_name)
    output.append("(\n")
    index = 0
    while index < fields.len():
        let entry_ptr = fields.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let field = unsafe: read(entry.def_ptr)
        output.append("        ")
        output.append(field.name.as_str())
        output.append(" = ")
        if field.kind == value_mod.FieldKind.boolean or field.kind == value_mod.FieldKind.text or field.kind == value_mod.FieldKind.floating or field.kind == value_mod.FieldKind.reference:
            output.append("v_")
            fmt_mod.append_ptr_uint(output, entry.index)
        else:
            output.append("int<-v_")
            fmt_mod.append_ptr_uint(output, entry.index)
        output.append(",\n")
        index += 1
    output.append("    ))\n\n")
    # set
    output.append("public function set_")
    output.append(suffix.as_str())
    output.append("(world: ref[world_mod.World], node: world_mod.NodeHandle, value: game_schema.")
    output.append(type_name)
    output.append(") -> Result[bool, errors.RuntimeError]:\n")
    index = 0
    while index < fields.len():
        let entry_ptr = fields.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        let field = unsafe: read(entry.def_ptr)
        var local_name = string.String.create()
        local_name.append("w_")
        fmt_mod.append_ptr_uint(ref_of(local_name), entry.index)
        defer: local_name.release()
        output.append("    var ")
        output.append(local_name.as_str())
        output.append(" = value_mod.")
        match field.kind:
            value_mod.FieldKind.boolean:
                output.append("field_bool(value.")
                output.append(field.name.as_str())
                output.append(")\n")
            value_mod.FieldKind.integer:
                output.append("field_int(long<-value.")
                output.append(field.name.as_str())
                output.append(")\n")
            value_mod.FieldKind.enum_:
                output.append("field_enum(long<-value.")
                output.append(field.name.as_str())
                output.append(")\n")
            value_mod.FieldKind.floating:
                output.append("field_float(value.")
                output.append(field.name.as_str())
                output.append(")\n")
            value_mod.FieldKind.text:
                output.append("field_text(value.")
                output.append(field.name.as_str())
                output.append(".as_str())\n")
            value_mod.FieldKind.reference:
                output.append("field_reference(value.")
                output.append(field.name.as_str())
                output.append(".as_str())\n")
        output.append("    let ")
        output.append(local_name.as_str())
        output.append("_result = world.set_field_value(node, \"")
        output.append(component.id.as_str())
        output.append("\", \"")
        output.append(field.id.as_str())
        output.append("\", ")
        output.append(local_name.as_str())
        output.append(")\n")
        output.append("    ")
        output.append(local_name.as_str())
        output.append(".release()\n")
        output.append("    match ")
        output.append(local_name.as_str())
        output.append("_result:\n")
        output.append("        Result.failure as failure:\n")
        output.append("            return Result[bool, errors.RuntimeError].failure(error = failure.error)\n")
        output.append("        Result.success:\n")
        output.append("            pass\n")
        index += 1
    output.append("    return Result[bool, errors.RuntimeError].success(value = true)\n\n")


public function generate_adapter_source(project: ref[project_mod.Project]) -> string.String:
    var output = string.String.create()
    append_line(ref_of(output), "## Generated by boba.dev.adapter generator. Do not edit by hand.")
    append_line(ref_of(output), "import std.string as string")
    append_line(ref_of(output), "import std.vec as vec")
    append_line(ref_of(output), "import boba.runtime.errors as errors")
    append_line(ref_of(output), "import boba.runtime.schema as schema_mod")
    append_line(ref_of(output), "import boba.runtime.value as value_mod")
    append_line(ref_of(output), "import boba.runtime.world as world_mod")
    output.append("import ")
    output.append(project.schema_module.as_str())
    output.append(" as game_schema\n\n")
    output.append("public const GENERATED_SCHEMA_FINGERPRINT: str = \"")
    output.append(project.schema_fingerprint.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_RUNNER_FINGERPRINT: str = \"")
    output.append(project.runner_fingerprint.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_IMPLEMENTATION_FINGERPRINT: str = \"")
    output.append(project.implementation_fingerprint.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_METADATA_SOURCE: str = \"")
    output.append(project.metadata_source.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_ANALYSIS_ENTRY: str = \"")
    output.append(project.analysis_entry.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_ANALYSIS_SHA256: str = \"")
    output.append(project.analysis_sha256.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_DESCRIPTOR_SHA256: str = \"")
    output.append(project.descriptor_sha256.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_COMPILER_VERSION: str = \"")
    output.append(project.schema.compiler_version.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_COMPILER_COMMIT: str = \"")
    output.append(project.schema.compiler_commit.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_TARGET: str = \"")
    output.append(project.schema.target.as_str())
    output.append("\"\n")
    output.append("public const GENERATED_GENERATOR_VERSION: str = \"")
    output.append(project.schema.generator_version.as_str())
    output.append("\"\n\n")
    append_line(ref_of(output), "public function schema_fingerprint() -> str:")
    append_line(ref_of(output), "    return GENERATED_SCHEMA_FINGERPRINT")
    output.push_byte(10)
    append_line(ref_of(output), "public function runner_fingerprint() -> str:")
    append_line(ref_of(output), "    return GENERATED_RUNNER_FINGERPRINT")
    output.push_byte(10)
    var components = sorted_components(project.schema)
    defer: components.release()
    append_line(ref_of(output), "public function register_adapter(registry: ref[schema_mod.SchemaRegistry]) -> Result[bool, string.String]:")
    var res_i: ptr_uint = 0
    while res_i < project.schema.resources.len():
        let rp = project.schema.resources.get(res_i) else:
            break
        let res_def = unsafe: read(rp)
        output.append("    if registry.find_resource_type(\"")
        output.append(res_def.id.as_str())
        output.append("\") == null:\n")
        output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"missing resource type ")
        output.append(res_def.id.as_str())
        output.append("\"))\n")
        res_i += 1
    var cindex: ptr_uint = 0
    while cindex < components.len():
        let entry_ptr = components.get(cindex) else:
            break
        let entry = unsafe: read(entry_ptr)
        let comp = unsafe: read(entry.def_ptr)
        output.append("    if registry.find_component(\"")
        output.append(comp.id.as_str())
        output.append("\") == null:\n")
        output.append("        return Result[bool, string.String].failure(error = string.String.from_str(\"missing component ")
        output.append(comp.id.as_str())
        output.append("\"))\n")
        cindex += 1
    append_line(ref_of(output), "    return Result[bool, string.String].success(value = true)")
    output.push_byte(10)
    cindex = 0
    while cindex < components.len():
        let entry_ptr = components.get(cindex) else:
            break
        let entry = unsafe: read(entry_ptr)
        generate_component_source(ref_of(output), unsafe: read(entry.def_ptr))
        cindex += 1
    return output


function value_kind_ident(kind: value_mod.FieldKind) -> str:
    match kind:
        value_mod.FieldKind.boolean:
            return "boolean"
        value_mod.FieldKind.integer:
            return "integer"
        value_mod.FieldKind.enum_:
            return "enum_"
        value_mod.FieldKind.floating:
            return "floating"
        value_mod.FieldKind.text:
            return "text"
        value_mod.FieldKind.reference:
            return "reference"
    return "text"


function append_dependency_array(output: ref[json.JsonValue], dependencies: vec.Vec[string.String]) -> void:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < dependencies.len():
        let item = dependencies.get(index) else:
            break
        arr.push_string(unsafe: read(item).as_str())
        index += 1
    output.set("dependencies", arr)


public function generate_project(project: ref[project_mod.Project]) -> Result[bool, errors.RuntimeError]:
    var descriptor_path = string.String.create()
    defer: descriptor_path.release()
    if not project.metadata_source.as_str().equal("legacy-descriptor"):
        descriptor_path = try project_mod.resolve_output_path(project.root.as_str(), project.descriptor_rel.as_str())
        var descriptor_rendered = json.render_json_pretty(project.descriptor_root)
        defer: descriptor_rendered.release()
        descriptor_rendered.push_byte(10)
        match io_util.write_text_atomic(descriptor_path.as_str(), descriptor_rendered.as_str()):
            Result.failure as failure:
                return Result[bool, errors.RuntimeError].failure(error = failure.error)
            Result.success:
                pass
    var adapter_path = try project_mod.resolve_output_path(project.root.as_str(), project.generated_adapter.as_str())
    defer: adapter_path.release()
    var manifest_path = try project_mod.resolve_output_path(project.root.as_str(), project.adapter_manifest.as_str())
    defer: manifest_path.release()
    var source = generate_adapter_source(ref_of(project))
    defer: source.release()
    match io_util.write_text_atomic(adapter_path.as_str(), source.as_str()):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    var manifest = json.make_object()
    manifest.set_string("format", "boba.adapter-manifest.v1")
    manifest.set_string("project", project.id.as_str())
    manifest.set_string("metadata_source", project.metadata_source.as_str())
    manifest.set_string("descriptor", project.descriptor_rel.as_str())
    manifest.set_string("descriptor_sha256", project.descriptor_sha256.as_str())
    manifest.set_string("analysis_entry", project.analysis_entry.as_str())
    manifest.set_string("analysis_sha256", project.analysis_sha256.as_str())
    manifest.set_string("generated_adapter", project.generated_adapter.as_str())
    manifest.set_string("schema_module", project.schema_module.as_str())
    manifest.set_string("adapter_module", project.adapter_module.as_str())
    manifest.set_string("generator_version", project.schema.generator_version.as_str())
    manifest.set_string("compiler_version", project.schema.compiler_version.as_str())
    manifest.set_string("compiler_commit", project.schema.compiler_commit.as_str())
    manifest.set_string("target", project.schema.target.as_str())
    append_dependency_array(ref_of(manifest), project.dependencies)
    manifest.set_string("dependencies_fingerprint", project.deps_fingerprint.as_str())
    manifest.set_string("implementation_fingerprint", project.implementation_fingerprint.as_str())
    manifest.set_string("schema_fingerprint", project.schema_fingerprint.as_str())
    manifest.set_string("runner_fingerprint", project.runner_fingerprint.as_str())
    var adapter_hash = io_util.sha256_text(source.as_str())
    defer: adapter_hash.release()
    manifest.set_string("adapter_sha256", adapter_hash.as_str())
    defer: manifest.release()
    var rendered = json.render_json_pretty(manifest)
    defer: rendered.release()
    rendered.push_byte(10)
    return io_util.write_text_atomic(manifest_path.as_str(), rendered.as_str())
