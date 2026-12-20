## Boba project model: boba.project.json, descriptor/schema loading, safe
## project-relative paths, document discovery, and compatibility fingerprints.

import std.fs as fs
import std.path as path_ops
import std.string as string
import std.vec as vec

import boba.dev.build_identity as build_identity
import boba.dev.compiler_reader as compiler_reader
import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod


public const PROJECT_FORMAT: str = "boba.project.v1"


public struct Project:
    root: string.String
    id: string.String
    name: string.String
    descriptor_rel: string.String
    analysis_entry: string.String
    schema_module: string.String
    adapter_module: string.String
    metadata_source: string.String
    content_roots: vec.Vec[string.String]
    playable_scenes: vec.Vec[string.String]
    startup_scene: string.String
    runner_binary: string.String
    generated_adapter: string.String
    adapter_manifest: string.String
    dependencies: vec.Vec[string.String]
    deps_fingerprint: string.String
    implementation_fingerprint: string.String
    schema_fingerprint: string.String
    analysis_sha256: string.String
    descriptor_sha256: string.String
    runner_fingerprint: string.String
    descriptor_root: json.JsonValue
    schema: schema_mod.SchemaRegistry
    inspection_blocked: bool
    inspection_detail: string.String


public struct ContentFile:
    rel_path: string.String
    abs_path: string.String


public struct LoadedScene:
    id: string.String
    rel_path: string.String
    abs_path: string.String
    content_hash: string.String
    authored: composition.AuthoredScene
    document: scene_mod.SceneSpec


extending ContentFile:
    public editable function release() -> void:
        this.rel_path.release()
        this.abs_path.release()


extending LoadedScene:
    public editable function release() -> void:
        this.id.release()
        this.rel_path.release()
        this.abs_path.release()
        this.content_hash.release()
        this.authored.release()
        this.document.release()


public function release_content_files(files: ref[vec.Vec[ContentFile]]) -> void:
    var index: ptr_uint = 0
    while index < files.len():
        let item = files.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    files.release()


public function release_loaded_scenes(scenes: ref[vec.Vec[LoadedScene]]) -> void:
    var index: ptr_uint = 0
    while index < scenes.len():
        let item = scenes.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    scenes.release()


extending Project:
    public editable function release() -> void:
        this.root.release()
        this.id.release()
        this.name.release()
        this.descriptor_rel.release()
        this.analysis_entry.release()
        this.schema_module.release()
        this.adapter_module.release()
        this.metadata_source.release()
        var index: ptr_uint = 0
        while index < this.content_roots.len():
            let item = this.content_roots.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.content_roots.release()
        index = 0
        while index < this.playable_scenes.len():
            let item = this.playable_scenes.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.playable_scenes.release()
        this.startup_scene.release()
        this.runner_binary.release()
        this.generated_adapter.release()
        this.adapter_manifest.release()
        index = 0
        while index < this.dependencies.len():
            let item = this.dependencies.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.dependencies.release()
        this.deps_fingerprint.release()
        this.implementation_fingerprint.release()
        this.schema_fingerprint.release()
        this.analysis_sha256.release()
        this.descriptor_sha256.release()
        this.runner_fingerprint.release()
        this.descriptor_root.release()
        this.schema.release()
        this.inspection_detail.release()


public function path_within_root(root: str, candidate: str) -> bool:
    if candidate.equal(root):
        return true
    if candidate.len > root.len and candidate.starts_with(root) and candidate.byte_at(root.len) == 47:
        return true
    return false


public function sanitize_relative_path(value: str) -> Result[string.String, errors.RuntimeError]:
    if value.len == 0:
        return doc_util.fail[string.String]("BOBA_DOCUMENT_FIELD", "path must not be empty")
    if value.byte_at(0) == 47:
        return doc_util.fail[string.String]("BOBA_PATH", "absolute paths are not allowed")
    var segment_start: ptr_uint = 0
    var index: ptr_uint = 0
    while index <= value.len:
        let at_end = index == value.len
        let separator = not at_end and value.byte_at(index) == 47
        if at_end or separator:
            let segment_len = index - segment_start
            if segment_len == 0:
                return doc_util.fail[string.String]("BOBA_PATH", "empty path segment is not allowed")
            let segment = value.slice(segment_start, segment_len)
            if segment.equal("..") or segment.equal("."):
                return doc_util.fail[string.String]("BOBA_PATH", "path traversal is not allowed")
            segment_start = index + 1
        if not at_end and value.byte_at(index) == 92:
            return doc_util.fail[string.String]("BOBA_PATH", "backslash path separators are not allowed")
        index += 1
    return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(value))


function join_project_path(root: str, relative: str) -> string.String:
    var result = string.String.create()
    result.append(root)
    if result.len() > 0 and result.as_str().byte_at(result.len() - 1) != 47:
        result.push_byte(47)
    result.append(relative)
    return result


public function resolve_existing_path(root: str, relative: str) -> Result[string.String, errors.RuntimeError]:
    var safe = try sanitize_relative_path(relative)
    defer: safe.release()
    var joined = join_project_path(root, safe.as_str())
    defer: joined.release()
    match fs.canonicalize(joined.as_str()):
        Result.failure as failure:
            var msg = string.String.create()
            msg.append("cannot resolve path: ")
            msg.append(failure.error.message.as_str())
            failure.error.release()
            return Result[string.String, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_MISSING_FILE"),
                message = msg,
            ))
        Result.success as payload:
            var canonical = payload.value
            if not path_within_root(root, canonical.as_str()):
                canonical.release()
                return doc_util.fail[string.String]("BOBA_PATH", "resolved path escapes project root")
            return Result[string.String, errors.RuntimeError].success(value = canonical)


public function resolve_output_path(root: str, relative: str) -> Result[string.String, errors.RuntimeError]:
    var safe = try sanitize_relative_path(relative)
    defer: safe.release()
    var joined = join_project_path(root, safe.as_str())
    defer: joined.release()
    if fs.exists(joined.as_str()):
        return resolve_existing_path(root, safe.as_str())
    # Verify the nearest existing ancestor stays inside the project root.
    var parent = path_ops.dirname(joined.as_str())
    while parent.len > 0 and not fs.exists(parent):
        parent = path_ops.dirname(parent)
    if parent.len > 0:
        match fs.canonicalize(parent):
            Result.success as canonical_parent:
                var canonical_parent_value = canonical_parent.value
                if not path_within_root(root, canonical_parent_value.as_str()):
                    canonical_parent_value.release()
                    return doc_util.fail[string.String]("BOBA_PATH", "output path escapes project root")
                canonical_parent_value.release()
            Result.failure as failure:
                failure.error.release()
    return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(joined.as_str()))


function parse_string_array(
    obj: ptr[json.JsonValue],
    key: str,
    required: bool,
) -> Result[vec.Vec[string.String], errors.RuntimeError]:
    var result = vec.Vec[string.String].create()
    let field = unsafe: read(obj).get(key) else:
        if required:
            result.release()
            return doc_util.fail[vec.Vec[string.String]]("BOBA_DOCUMENT_FIELD", "missing required array field")
        return Result[vec.Vec[string.String], errors.RuntimeError].success(value = result)
    if not unsafe: read(field).is_array():
        result.release()
        return doc_util.fail[vec.Vec[string.String]]("BOBA_DOCUMENT_TYPE", "expected array field")
    var index: ptr_uint = 0
    while index < unsafe: read(field).array_len():
        let item = unsafe: read(field).array_get(index) else:
            break
        match unsafe: read(item).as_string():
            Option.some as parsed:
                result.push(string.String.from_str(parsed.value))
            Option.none:
                var release_index: ptr_uint = 0
                while release_index < result.len():
                    let existing = result.get(release_index) else:
                        break
                    unsafe: read(existing).release()
                    release_index += 1
                result.release()
                return doc_util.fail[vec.Vec[string.String]]("BOBA_DOCUMENT_TYPE", "array entry must be a string")
        index += 1
    return Result[vec.Vec[string.String], errors.RuntimeError].success(value = result)


function compute_deps_fingerprint(dependencies: vec.Vec[string.String]) -> string.String:
    var keys = vec.Vec[string.String].create()
    defer:
        var release_index: ptr_uint = 0
        while release_index < keys.len():
            let item = keys.get(release_index) else:
                break
            unsafe: read(item).release()
            release_index += 1
        keys.release()
    var index: ptr_uint = 0
    while index < dependencies.len():
        let item = dependencies.get(index) else:
            break
        keys.push(string.String.from_str(unsafe: read(item).as_str()))
        index += 1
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
        let item = keys.get(index) else:
            break
        combined.append(unsafe: read(item).as_str())
        combined.push_byte(10)
        index += 1
    return io_util.sha256_text(combined.as_str())


function load_project_internal(
    raw_root: str,
    allow_descriptor_refresh: bool,
) -> Result[Project, errors.RuntimeError]:
    var canonical_root = fs.canonicalize(raw_root) else as failure:
        var message = string.String.create()
        message.append("cannot resolve project root: ")
        message.append(failure.message.as_str())
        failure.release()
        return Result[Project, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_IO"),
            message = message,
        ))
    defer: canonical_root.release()
    if not fs.is_directory(canonical_root.as_str()):
        return doc_util.fail[Project]("BOBA_IO", "project root is not a directory")
    var config_path = join_project_path(canonical_root.as_str(), "boba.project.json")
    defer: config_path.release()
    var config_text = fs.read_text(config_path.as_str()) else as failure:
        var message = string.String.create()
        message.append("cannot read boba.project.json: ")
        message.append(failure.message.as_str())
        failure.release()
        return Result[Project, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = string.String.from_str("BOBA_IO"),
            message = message,
        ))
    defer: config_text.release()
    if config_text.len() > 1024z * 1024z:
        return doc_util.fail[Project]("BOBA_QUOTA", "boba.project.json exceeds size limit")
    var config_root = json.parse_json(config_text.as_str()) else as failure:
        return Result[Project, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: config_root.release()
    let top_keys = array[str, 13](
        "format", "id", "name", "descriptor", "analysis_entry",
        "schema_module", "adapter_module", "metadata_source", "content_roots", "playable_scenes",
        "startup_scene", "dependencies", "runner",
    )
    match doc_util.check_allowed_keys(ptr_of(config_root), top_keys.as_span(), "boba.project.json"):
        Option.some as issue:
            return Result[Project, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var format_envelope = try doc_util.req_string(ptr_of(config_root), "format", "boba.project.json")
    if not format_envelope.as_str().equal(PROJECT_FORMAT):
        var message = string.String.create()
        message.append("unsupported project format '")
        message.append(format_envelope.as_str())
        message.append("' (expected ")
        message.append(PROJECT_FORMAT)
        message.append(")")
        format_envelope.release()
        return doc_util.fail[Project]("BOBA_FORMAT_VERSION", message.as_str())
    format_envelope.release()
    var project = Project(
        root = string.String.from_str(canonical_root.as_str()),
        id = try doc_util.req_string(ptr_of(config_root), "id", "boba.project.json"),
        name = try doc_util.req_string(ptr_of(config_root), "name", "boba.project.json"),
        descriptor_rel = try doc_util.req_string(ptr_of(config_root), "descriptor", "boba.project.json"),
        analysis_entry = try doc_util.req_string(ptr_of(config_root), "analysis_entry", "boba.project.json"),
        schema_module = try doc_util.req_string(ptr_of(config_root), "schema_module", "boba.project.json"),
        adapter_module = try doc_util.req_string(ptr_of(config_root), "adapter_module", "boba.project.json"),
        metadata_source = try doc_util.req_string(ptr_of(config_root), "metadata_source", "boba.project.json"),
        content_roots = try parse_string_array(ptr_of(config_root), "content_roots", true),
        playable_scenes = try parse_string_array(ptr_of(config_root), "playable_scenes", false),
        startup_scene = try doc_util.req_string(ptr_of(config_root), "startup_scene", "boba.project.json"),
        runner_binary = string.String.create(),
        generated_adapter = string.String.create(),
        adapter_manifest = string.String.create(),
        dependencies = try parse_string_array(ptr_of(config_root), "dependencies", false),
        deps_fingerprint = string.String.create(),
        implementation_fingerprint = string.String.create(),
        schema_fingerprint = string.String.create(),
        analysis_sha256 = string.String.create(),
        descriptor_sha256 = string.String.create(),
        runner_fingerprint = string.String.create(),
        descriptor_root = json.make_null(),
        schema = schema_mod.SchemaRegistry.create(),
        inspection_blocked = true,
        inspection_detail = string.String.from_str(compiler_reader.BLOCKED_DETAIL),
    )
    var completed = false
    defer:
        if not completed:
            project.release()
    if project.content_roots.len() == 0:
        return doc_util.fail[Project]("BOBA_DOCUMENT_FIELD", "content_roots must not be empty")
    var root_sanitize_index: ptr_uint = 0
    while root_sanitize_index < project.content_roots.len():
        let item = project.content_roots.get(root_sanitize_index) else:
            break
        let checked = sanitize_relative_path(unsafe: read(item).as_str()) else as failure:
            return Result[Project, errors.RuntimeError].failure(error = failure)
        unsafe: read(item).release()
        unsafe: read(item) = checked
        root_sanitize_index += 1
    let runner_opt = unsafe: read(ptr_of(config_root)).get_object("runner") else:
        return doc_util.fail[Project]("BOBA_DOCUMENT_FIELD", "project requires runner object")
    let runner_ptr = runner_opt
    let runner_keys = array[str, 3]("binary", "generated_adapter", "manifest")
    match doc_util.check_allowed_keys(runner_ptr, runner_keys.as_span(), "runner"):
        Option.some as issue:
            return Result[Project, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    project.runner_binary.release()
    project.runner_binary = try doc_util.req_string(runner_ptr, "binary", "runner")
    project.generated_adapter.release()
    project.generated_adapter = try doc_util.req_string(runner_ptr, "generated_adapter", "runner")
    project.adapter_manifest.release()
    project.adapter_manifest = try doc_util.req_string(runner_ptr, "manifest", "runner")
    # Validate relative paths early.
    var check_paths = array[str, 5](
        project.descriptor_rel.as_str(),
        project.analysis_entry.as_str(),
        project.runner_binary.as_str(),
        project.generated_adapter.as_str(),
        project.adapter_manifest.as_str(),
    )
    var path_index: ptr_uint = 0
    while path_index < 5:
        var checked = sanitize_relative_path(check_paths[path_index]) else as failure:
            return Result[Project, errors.RuntimeError].failure(error = failure)
        checked.release()
        path_index += 1
    var descriptor_abs = string.String.create()
    defer: descriptor_abs.release()
    var descriptor_exists = false
    var descriptor_path_try = resolve_existing_path(project.root.as_str(), project.descriptor_rel.as_str())
    match descriptor_path_try:
        Result.success as payload:
            descriptor_abs = payload.value
            descriptor_exists = true
        Result.failure as failure:
            failure.error.release()
    var metadata_legacy = false
    var metadata_parse = false
    var metadata_inspect = false
    if project.metadata_source.as_str().equal("legacy-descriptor"):
        metadata_legacy = true
    else if project.metadata_source.as_str().equal("legacy-mtc-parse"):
        metadata_parse = true
    else if project.metadata_source.as_str().equal("compiler-inspect"):
        metadata_inspect = true
    else:
        var message = string.String.create()
        message.append("unsupported metadata_source '")
        message.append(project.metadata_source.as_str())
        message.append("' (expected compiler-inspect, legacy-mtc-parse, or legacy-descriptor)")
        return doc_util.fail[Project]("BOBA_METADATA_SOURCE", message.as_str())
    var analysis_abs = string.String.create()
    defer: analysis_abs.release()
    var analysis_exists = false
    match resolve_existing_path(project.root.as_str(), project.analysis_entry.as_str()):
        Result.success as payload:
            analysis_abs = payload.value
            analysis_exists = true
        Result.failure as failure:
            failure.error.release()
    if (metadata_parse or metadata_inspect) and not analysis_exists:
        return doc_util.fail[Project]("BOBA_MISSING_FILE", "analysis_entry file does not exist")
    var base_root = json.make_null()
    defer: base_root.release()
    var base_exists = false
    if descriptor_exists:
        var loaded_base = try compiler_reader.load_descriptor_file(descriptor_abs.as_str())
        base_root.release()
        base_root = loaded_base
        base_exists = true
    var generated_root = json.make_null()
    defer: generated_root.release()
    var schema_inspection = string.String.create()
    defer: schema_inspection.release()
    if metadata_legacy:
        if not base_exists:
            return doc_util.fail[Project]("BOBA_MISSING_FILE", "legacy-descriptor mode requires the checked-in descriptor file")
        generated_root.release()
        generated_root = base_root.clone()
        schema_inspection.append("fallback-descriptor")
    else if metadata_parse:
        var declarations = try compiler_reader.load_legacy_declarations(
            project.root.as_str(),
            project.analysis_entry.as_str(),
            project.schema_module.as_str(),
        )
        defer: declarations.release()
        var generated_opt: Result[json.JsonValue, errors.RuntimeError]
        if base_exists:
            generated_opt = compiler_reader.descriptor_from_declarations(
                ptr_of(declarations),
                project.id.as_str(),
                "legacy-mtc-parse",
                ptr_of(base_root),
                project.analysis_entry.as_str(),
                project.root.as_str(),
            )
        else:
            generated_opt = compiler_reader.descriptor_from_declarations(
                ptr_of(declarations),
                project.id.as_str(),
                "legacy-mtc-parse",
                null,
                project.analysis_entry.as_str(),
                project.root.as_str(),
            )
        var generated_value = generated_opt else as failure:
            return Result[Project, errors.RuntimeError].failure(error = failure)
        generated_root.release()
        generated_root = generated_value
        if base_exists and not allow_descriptor_refresh:
            var base_text = json.render_json(unsafe: read(ptr_of(base_root)))
            defer: base_text.release()
            var generated_text = json.render_json(unsafe: read(ptr_of(generated_root)))
            defer: generated_text.release()
            if not base_text.as_str().equal(generated_text.as_str()):
                return doc_util.fail[Project](
                    "BOBA_STALE_DESCRIPTOR",
                    "descriptor is stale relative to Milk Tea declarations; run `boba generate`",
                )
        schema_inspection.append("legacy-mtc-parse")
    else:
        let inspected = try compiler_reader.capture_compiler_inspect(analysis_abs.as_str())
        var inspected_root = inspected
        defer: inspected_root.release()
        var generated_opt: Result[json.JsonValue, errors.RuntimeError]
        if base_exists:
            generated_opt = compiler_reader.descriptor_from_declarations(
                ptr_of(inspected_root),
                project.id.as_str(),
                "compiler-inspect",
                ptr_of(base_root),
                project.analysis_entry.as_str(),
                project.root.as_str(),
            )
        else:
            generated_opt = compiler_reader.descriptor_from_declarations(
                ptr_of(inspected_root),
                project.id.as_str(),
                "compiler-inspect",
                null,
                project.analysis_entry.as_str(),
                project.root.as_str(),
            )
        var generated_value = generated_opt else as failure:
            return Result[Project, errors.RuntimeError].failure(error = failure)
        generated_root.release()
        generated_root = generated_value
        if base_exists and not allow_descriptor_refresh:
            var base_text = json.render_json(unsafe: read(ptr_of(base_root)))
            defer: base_text.release()
            var generated_text = json.render_json(unsafe: read(ptr_of(generated_root)))
            defer: generated_text.release()
            if not base_text.as_str().equal(generated_text.as_str()):
                return doc_util.fail[Project](
                    "BOBA_STALE_DESCRIPTOR",
                    "generated descriptor does not match live compiler inspection; run `boba generate`",
                )
        schema_inspection.append("compiler-inspect")
    var descriptor_parsed = schema_mod.parse_descriptor(ptr_of(generated_root)) else as failure:
        return Result[Project, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    if metadata_legacy:
        if not descriptor_parsed.inspection_mode.as_str().equal("fallback-descriptor") and not descriptor_parsed.inspection_mode.as_str().equal("legacy-descriptor"):
            descriptor_parsed.release()
            return doc_util.fail[Project]("BOBA_METADATA_SOURCE", "legacy-descriptor mode requires a fallback-descriptor descriptor")
    project.descriptor_root.release()
    project.descriptor_root = generated_root.clone()
    project.schema.release()
    project.schema = descriptor_parsed
    project.inspection_blocked = not metadata_inspect
    project.inspection_detail.release()
    if metadata_legacy:
        project.inspection_detail = string.String.from_str("explicit legacy-descriptor fixture mode; live compiler inspection blocked")
    else if metadata_parse:
        project.inspection_detail = string.String.from_str("explicit legacy-mtc-parse fixture mode using `mtc parse`; live `mtc inspect` is blocked")
    else:
        project.inspection_detail = string.String.from_str("live compiler inspection available via `mtc inspect`")
    project.deps_fingerprint.release()
    project.deps_fingerprint = compute_deps_fingerprint(project.dependencies)
    project.implementation_fingerprint.release()
    project.implementation_fingerprint = try build_identity.compute_source_fingerprint(
        project.root.as_str(),
        project.generated_adapter.as_str(),
    )
    project.schema_fingerprint.release()
    project.schema_fingerprint = schema_mod.save_schema_fingerprint(project.schema)
    project.analysis_sha256.release()
    if analysis_exists:
        let analysis_hash = try io_util.sha256_file(analysis_abs.as_str())
        project.analysis_sha256 = analysis_hash
    else:
        project.analysis_sha256 = string.String.create()
    project.descriptor_sha256.release()
    var canonical_descriptor = json.render_json(unsafe: read(ptr_of(project.descriptor_root)))
    defer: canonical_descriptor.release()
    project.descriptor_sha256 = io_util.sha256_text(canonical_descriptor.as_str())
    project.runner_fingerprint.release()
    project.runner_fingerprint = schema_mod.runner_fingerprint(
        project.schema,
        project.schema.compiler_version.as_str(),
        project.schema.compiler_commit.as_str(),
        project.schema.target.as_str(),
        project.schema.generator_version.as_str(),
        project.deps_fingerprint.as_str(),
        project.metadata_source.as_str(),
        project.analysis_entry.as_str(),
        project.analysis_sha256.as_str(),
        project.descriptor_sha256.as_str(),
        project.implementation_fingerprint.as_str(),
    )
    completed = true
    return Result[Project, errors.RuntimeError].success(value = project)


public function load_project(raw_root: str) -> Result[Project, errors.RuntimeError]:
    return load_project_internal(raw_root, false)


public function load_project_for_generate(raw_root: str) -> Result[Project, errors.RuntimeError]:
    return load_project_internal(raw_root, true)


public function collect_content_files(project: ref[Project], suffix: str) -> Result[vec.Vec[ContentFile], errors.RuntimeError]:
    var result = vec.Vec[ContentFile].create()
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
    var root_index: ptr_uint = 0
    while root_index < project.content_roots.len():
        let const_root = project.content_roots.get(root_index) else:
            break
        let rel_root = unsafe: read(const_root).as_str()
        var root_path = try resolve_existing_path(project.root.as_str(), rel_root)
        defer: root_path.release()
        if not fs.is_directory(root_path.as_str()):
            return doc_util.fail[vec.Vec[ContentFile]]("BOBA_DOCUMENT_TYPE", "content root is not a directory")
        match fs.list_files_recursive(root_path.as_str()):
            Result.failure as failure:
                var message = string.String.create()
                message.append("cannot list content root: ")
                message.append(failure.error.message.as_str())
                failure.error.release()
                return Result[vec.Vec[ContentFile], errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_IO"),
                    message = message,
                ))
            Result.success as payload:
                var entries = payload.value
                defer: entries.release()
                var file_index: ptr_uint = 0
                while file_index < entries.len():
                    let entry_opt = entries.get(file_index)
                    match entry_opt:
                        Option.some as entry:
                            let full_text = entry.value
                            if full_text.ends_with(suffix):
                                if result.len() >= 4096:
                                    return doc_util.fail[vec.Vec[ContentFile]]("BOBA_LIMIT", "content file count exceeds limit")
                                var canonical = fs.canonicalize(full_text) else as failure:
                                    var message = string.String.create()
                                    message.append("cannot resolve content file: ")
                                    message.append(failure.message.as_str())
                                    failure.release()
                                    return Result[vec.Vec[ContentFile], errors.RuntimeError].failure(error = errors.RuntimeError(
                                        code = string.String.from_str("BOBA_IO"),
                                        message = message,
                                    ))
                                if not path_within_root(project.root.as_str(), canonical.as_str()):
                                    canonical.release()
                                    return doc_util.fail[vec.Vec[ContentFile]]("BOBA_PATH", "content file escapes project root")
                                let relative_opt = path_ops.relative_path(canonical.as_str(), project.root.as_str())
                                match relative_opt:
                                    Option.some as relative_payload:
                                        result.push(ContentFile(
                                            rel_path = relative_payload.value,
                                            abs_path = canonical,
                                        ))
                                    Option.none:
                                        canonical.release()
                                        return doc_util.fail[vec.Vec[ContentFile]]("BOBA_PATH", "cannot make content path relative")
                        Option.none:
                            break
                    file_index += 1
        root_index += 1
    # Keep deterministic file order.
    var i: ptr_uint = 1
    while i < result.len():
        let cur_ptr = result.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        var j = i
        while j > 0:
            let prev_ptr = result.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.rel_path.as_str().compare(cur.rel_path.as_str()) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = result.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    completed = true
    return Result[vec.Vec[ContentFile], errors.RuntimeError].success(value = result)


function context_json_error(failure: json.JsonError, rel_path: str) -> errors.RuntimeError:
    var owned = failure
    var result = string.String.create()
    result.append(rel_path)
    result.append(": ")
    result.append(owned.message.as_str())
    owned.message.release()
    return errors.RuntimeError(code = owned.code, message = result)


function context_scene_error(failure: errors.RuntimeError, rel_path: str) -> errors.RuntimeError:
    var owned = failure
    var result = string.String.create()
    result.append(rel_path)
    result.append(": ")
    result.append(owned.message.as_str())
    owned.message.release()
    return errors.RuntimeError(code = owned.code, message = result)


public function load_scene_documents_authored(project: ref[Project]) -> Result[vec.Vec[LoadedScene], errors.RuntimeError]:
    var files = try collect_content_files(ref_of(project), ".scene.json")
    defer: release_content_files(ref_of(files))
    var result = vec.Vec[LoadedScene].create()
    var completed = false
    defer:
        if not completed:
            release_loaded_scenes(ref_of(result))
    var index: ptr_uint = 0
    while index < files.len():
        let file_ptr = files.get(index) else:
            break
        let file = unsafe: read(file_ptr)
        var content = fs.read_text(file.abs_path.as_str()) else as failure:
            var message = string.String.create()
            message.append("cannot read scene document: ")
            message.append(failure.message.as_str())
            failure.release()
            return Result[vec.Vec[LoadedScene], errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"),
                message = message,
            ))
        defer: content.release()
        if content.len() > json.MAX_JSON_BYTES:
            return doc_util.fail[vec.Vec[LoadedScene]]("BOBA_QUOTA", "scene document exceeds size limit")
        var hash_value = io_util.sha256_text(content.as_str())
        var root = json.parse_json(content.as_str()) else as failure:
            hash_value.release()
            return Result[vec.Vec[LoadedScene], errors.RuntimeError].failure(error = context_json_error(failure, file.rel_path.as_str()))
        defer: root.release()
        var authored = composition.parse_scene_document_authored(ptr_of(root), ptr_of(project.schema)) else as failure:
            hash_value.release()
            return Result[vec.Vec[LoadedScene], errors.RuntimeError].failure(error = context_scene_error(failure, file.rel_path.as_str()))
        var duplicate = false
        var check: ptr_uint = 0
        while check < result.len():
            let existing = result.get(check) else:
                break
            if unsafe: read(existing).id.as_str().equal(authored.id.as_str()):
                duplicate = true
                break
            check += 1
        if duplicate:
            authored.release()
            hash_value.release()
            var dup_message = string.String.create()
            dup_message.append(file.rel_path.as_str())
            dup_message.append(": duplicate scene id")
            return Result[vec.Vec[LoadedScene], errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_DUPLICATE_ID"),
                message = dup_message,
            ))
        var copied_rel = try sanitize_relative_path(file.rel_path.as_str())
        result.push(LoadedScene(
            id = string.String.from_str(authored.id.as_str()),
            rel_path = copied_rel,
            abs_path = string.String.from_str(file.abs_path.as_str()),
            content_hash = hash_value,
            authored = authored,
            document = scene_mod.SceneSpec.create(),
        ))
        index += 1
    completed = true
    return Result[vec.Vec[LoadedScene], errors.RuntimeError].success(value = result)


public function load_scene_documents(project: ref[Project]) -> Result[vec.Vec[LoadedScene], errors.RuntimeError]:
    var result = try load_scene_documents_authored(ref_of(project))
    var completed = false
    defer:
        if not completed:
            release_loaded_scenes(ref_of(result))
    var catalog = composition.SceneCatalog.create()
    defer: catalog.release()
    var cindex: ptr_uint = 0
    while cindex < result.len():
        let cp = result.get(cindex) else:
            break
        var added = composition.scene_catalog_add(ref_of(catalog), unsafe: read(cp).authored, ptr_of(project.schema)) else as failure:
            return Result[vec.Vec[LoadedScene], errors.RuntimeError].failure(error = context_scene_error(failure, unsafe: read(cp).rel_path.as_str()))
        let _ = added
        cindex += 1
    var rindex: ptr_uint = 0
    while rindex < result.len():
        let rp = result.get(rindex) else:
            break
        let loaded = unsafe: read(rp)
        var resolved = composition.resolve_scene_catalog(ptr_of(catalog), loaded.id.as_str(), ptr_of(project.schema)) else as failure:
            return Result[vec.Vec[LoadedScene], errors.RuntimeError].failure(error = context_scene_error(failure, loaded.rel_path.as_str()))
        var flat = resolved.take_scene()
        unsafe:
            read(rp).document.release()
            read(rp).document = flat
        resolved.release()
        rindex += 1
    completed = true
    return Result[vec.Vec[LoadedScene], errors.RuntimeError].success(value = result)


public function find_loaded_scene(scenes: vec.Vec[LoadedScene], id: str) -> Option[ptr_uint]:
    var index: ptr_uint = 0
    while index < scenes.len():
        let item = scenes.get(index) else:
            break
        if unsafe: read(item).id.as_str().equal(id):
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()
