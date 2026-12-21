## Reproducible build-input identity for game runners.
##
## Covers authored game implementation sources, package.toml build settings,
## and transitively resolved path-dependency package sources. Only logical
## relative/package names and content hashes are hashed; absolute checkout
## paths, timestamps, and build-cache state are never inputs.

import std.fs as fs
import std.path as path_ops
import std.string as string
import std.vec as vec

import boba.dev.io_util as io_util
import boba.runtime.errors as errors


struct DependencyPath:
    name: string.String
    path: string.String


struct PackageConfig:
    exists: bool
    source_root: string.String
    deps: vec.Vec[DependencyPath]


struct SourceRecord:
    label: string.String
    digest: string.String


extending DependencyPath:
    public editable function release() -> void:
        this.name.release()
        this.path.release()


extending PackageConfig:
    public editable function release() -> void:
        this.source_root.release()
        var index: ptr_uint = 0
        while index < this.deps.len():
            let item = this.deps.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.deps.release()


extending SourceRecord:
    public editable function release() -> void:
        this.label.release()
        this.digest.release()


function empty_config() -> PackageConfig:
    return PackageConfig(
        exists = false,
        source_root = string.String.from_str("src"),
        deps = vec.Vec[DependencyPath].create(),
    )


function find_byte(text_value: str, marker: ubyte, start: ptr_uint) -> Option[ptr_uint]:
    var index = start
    while index < text_value.len:
        if text_value.byte_at(index) == marker:
            return Option[ptr_uint].some(value = index)
        index += 1
    return Option[ptr_uint].none()


function parse_quoted_or_bare(raw: str) -> Option[string.String]:
    let text_value = raw.trim_ascii_whitespace()
    if text_value.len == 0:
        return Option[string.String].none()
    let first = text_value.byte_at(0)
    if first == 34 or first == 39:
        var end_index: ptr_uint = 1
        while end_index < text_value.len:
            if text_value.byte_at(end_index) == first:
                return Option[string.String].some(value = string.String.from_str(
                    text_value.slice(1, end_index - 1),
                ))
            end_index += 1
        return Option[string.String].none()
    # Unquoted bare token up to whitespace/comma/brace.
    var end_index: ptr_uint = 0
    while end_index < text_value.len:
        let b = text_value.byte_at(end_index)
        if b == 32 or b == 9 or b == 44 or b == 125:
            break
        end_index += 1
    if end_index == 0:
        return Option[string.String].none()
    return Option[string.String].some(value = string.String.from_str(
        text_value.slice(0, end_index),
    ))


function parse_dependency_path(value_text: str) -> Option[string.String]:
    let text_value = value_text.trim_ascii_whitespace()
    var index: ptr_uint = 0
    while index + 4 <= text_value.len:
        if text_value.slice(index, 4).equal("path"):
            let before_ok = index == 0 or flow_boundary(text_value.byte_at(index - 1))
            var cursor = index + 4
            let after_char: ubyte = if cursor < text_value.len: text_value.byte_at(cursor) else: 32ub
            if before_ok and flow_boundary(after_char):
                while cursor < text_value.len and (text_value.byte_at(cursor) == 32 or text_value.byte_at(cursor) == 9):
                    cursor += 1
                if cursor < text_value.len and text_value.byte_at(cursor) == 61:
                    cursor += 1
                    while cursor < text_value.len and (text_value.byte_at(cursor) == 32 or text_value.byte_at(cursor) == 9):
                        cursor += 1
                    return parse_quoted_or_bare(text_value.slice(cursor, text_value.len - cursor))
        index += 1
    return Option[string.String].none()


function flow_boundary(b: ubyte) -> bool:
    return b == 32 or b == 9 or b == 61 or b == 123 or b == 34 or b == 39 or b == 44 or b == 125


function parse_package_config(package_root: str) -> Result[PackageConfig, errors.RuntimeError]:
    var config = empty_config()
    var config_path = path_ops.join(package_root, "package.toml")
    defer: config_path.release()
    if not fs.is_file(config_path.as_str()):
        return Result[PackageConfig, errors.RuntimeError].success(value = config)
    var text_value = fs.read_text(config_path.as_str()) else as failure:
        var message = string.String.create()
        message.append("cannot read package.toml for build identity: ")
        message.append(failure.message.as_str())
        failure.release()
        return Result[PackageConfig, errors.RuntimeError].failure(
            error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"),
                message = message,
            ),
        )
    defer: text_value.release()
    config.exists = true
    var section = string.String.create()
    defer: section.release()
    var line_start: ptr_uint = 0
    var index: ptr_uint = 0
    let text_scan = text_value.as_str()
    while index <= text_scan.len:
        let at_end = index == text_scan.len
        let at_newline = not at_end and text_scan.byte_at(index) == 10
        if at_end or at_newline:
            let raw_line = text_scan.slice(line_start, index - line_start)
            let line = raw_line.trim_ascii_whitespace()
            if line.len > 0 and line.byte_at(0) != 35:
                if line.byte_at(0) == 91:
                    let close_opt = find_byte(line, 93, 1)
                    match close_opt:
                        Option.some as close_index:
                            section.clear()
                            section.append(line.slice(1, close_index.value - 1).trim_ascii_whitespace())
                        Option.none:
                            pass
                else:
                    let equals_opt = find_byte(line, 61, 0)
                    match equals_opt:
                        Option.some as equals_index:
                            let key_raw = line.slice(0, equals_index.value).trim_ascii_whitespace()
                            let value_raw = line.slice(equals_index.value + 1, line.len - equals_index.value - 1).trim_ascii_whitespace()
                            var key_text = string.String.create()
                            let key_opt = parse_quoted_or_bare(key_raw)
                            match key_opt:
                                Option.some as payload:
                                    key_text.release()
                                    key_text = payload.value
                                Option.none:
                                    pass
                            defer: key_text.release()
                            if section.as_str().equal("package") and key_text.as_str().equal("source_root"):
                                var parsed_root = string.String.from_str("src")
                                let root_opt = parse_quoted_or_bare(value_raw)
                                match root_opt:
                                    Option.some as payload:
                                        parsed_root.release()
                                        parsed_root = payload.value
                                    Option.none:
                                        pass
                                if parsed_root.len() > 0:
                                    config.source_root.release()
                                    config.source_root = parsed_root
                                else:
                                    parsed_root.release()
                            else if section.as_str().equal("dependencies"):
                                var dep_path = string.String.create()
                                let dep_opt = parse_dependency_path(value_raw)
                                match dep_opt:
                                    Option.some as payload:
                                        dep_path.release()
                                        dep_path = payload.value
                                    Option.none:
                                        pass
                                if dep_path.len() > 0:
                                    config.deps.push(DependencyPath(
                                        name = string.String.from_str(key_text.as_str()),
                                        path = dep_path,
                                    ))
                                else:
                                    dep_path.release()
                        Option.none:
                            pass
            if at_end:
                break
            line_start = index + 1
        index += 1
    # Deterministic dependency traversal order.
    var i: ptr_uint = 1
    while i < config.deps.len():
        let cur_ptr = config.deps.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        var j = i
        while j > 0:
            let prev_ptr = config.deps.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.name.as_str().compare(cur.name.as_str()) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = config.deps.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    return Result[PackageConfig, errors.RuntimeError].success(value = config)


function insert_record(records: ref[vec.Vec[SourceRecord]], record: SourceRecord) -> void:
    let count = records.len()
    records.push(record)
    var index = count
    while index > 0:
        let cur_ptr = records.get(index) else:
            break
        let cur = unsafe: read(cur_ptr)
        let prev_ptr = records.get(index - 1) else:
            break
        let prev = unsafe: read(prev_ptr)
        if prev.label.as_str().compare(cur.label.as_str()) <= 0:
            break
        unsafe: read(prev_ptr) = cur
        unsafe: read(cur_ptr) = prev
        index -= 1


function add_file_record(
    records: ref[vec.Vec[SourceRecord]],
    abs_path: str,
    label_prefix: str,
    relative_path: str,
) -> Result[bool, errors.RuntimeError]:
    var content = fs.read_text(abs_path) else as failure:
        var message = string.String.create()
        message.append("cannot read build input for identity: ")
        message.append(failure.message.as_str())
        failure.release()
        return Result[bool, errors.RuntimeError].failure(
            error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"),
                message = message,
            ),
        )
    var digest = io_util.sha256_text(content.as_str())
    content.release()
    var label = string.String.create()
    label.append(label_prefix)
    if label.len() > 0:
        label.push_byte(47)
    label.append(relative_path)
    insert_record(records, SourceRecord(label = label, digest = digest))
    return Result[bool, errors.RuntimeError].success(value = true)


function visited_contains(visited: ref[vec.Vec[string.String]], canonical_root: str) -> bool:
    var index: ptr_uint = 0
    while index < visited.len():
        let item = visited.get(index) else:
            break
        if unsafe: read(item).as_str().equal(canonical_root):
            return true
        index += 1
    return false


function collect_package(
    package_root: str,
    label_prefix: str,
    generated_adapter_rel: str,
    is_game_root: bool,
    visited: ref[vec.Vec[string.String]],
    records: ref[vec.Vec[SourceRecord]],
) -> Result[bool, errors.RuntimeError]:
    var canonical_root = fs.canonicalize(package_root) else as failure:
        var message = string.String.create()
        message.append("cannot resolve package root for build identity: ")
        message.append(failure.message.as_str())
        failure.release()
        return Result[bool, errors.RuntimeError].failure(
            error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"),
                message = message,
            ),
        )
    defer: canonical_root.release()
    if visited_contains(visited, canonical_root.as_str()):
        return Result[bool, errors.RuntimeError].success(value = true)
    visited.push(string.String.from_str(canonical_root.as_str()))
    var config = try parse_package_config(canonical_root.as_str())
    defer: config.release()
    var package_manifest = path_ops.join(canonical_root.as_str(), "package.toml")
    defer: package_manifest.release()
    if config.exists:
        let added_manifest = try add_file_record(records, package_manifest.as_str(), label_prefix, "package.toml")
        let _ = added_manifest
    var source_root_path = path_ops.join(canonical_root.as_str(), config.source_root.as_str())
    defer: source_root_path.release()
    if fs.is_directory(source_root_path.as_str()):
        match fs.list_files_recursive(source_root_path.as_str()):
            Result.failure as failure:
                var message = string.String.create()
                message.append("cannot enumerate package sources for build identity: ")
                message.append(failure.error.message.as_str())
                failure.error.release()
                return Result[bool, errors.RuntimeError].failure(
                    error = errors.RuntimeError(
                        code = string.String.from_str("BOBA_IO"),
                        message = message,
                    ),
                )
            Result.success as payload:
                var entries = payload.value
                defer: entries.release()
                var index: ptr_uint = 0
                while index < entries.len():
                    let entry_opt = entries.get(index)
                    match entry_opt:
                        Option.some as entry:
                            let candidate_path = entry.value
                            if candidate_path.ends_with(".mt"):
                                var canonical_file = fs.canonicalize(candidate_path) else as failure:
                                    failure.release()
                                    return Result[bool, errors.RuntimeError].failure(
                                        error = errors.make_runtime_error(
                                            "BOBA_IO",
                                            "cannot resolve package source for build identity",
                                        ),
                                    )
                                defer: canonical_file.release()
                                let rel_opt = path_ops.relative_path(canonical_file.as_str(), canonical_root.as_str())
                                match rel_opt:
                                    Option.some as rel_payload:
                                        var rel = rel_payload.value
                                        defer: rel.release()
                                        var keep_file = true
                                        if is_game_root and rel.as_str().equal(generated_adapter_rel):
                                            keep_file = false
                                        if keep_file:
                                            let added = try add_file_record(
                                                records,
                                                canonical_file.as_str(),
                                                label_prefix,
                                                rel.as_str(),
                                            )
                                            let _ = added
                                    Option.none:
                                        pass
                            index += 1
                        Option.none:
                            break
    var dep_index: ptr_uint = 0
    while dep_index < config.deps.len():
        let dep_ptr = config.deps.get(dep_index) else:
            break
        let dep = unsafe: read(dep_ptr)
        var dep_root = path_ops.join(canonical_root.as_str(), dep.path.as_str())
        defer: dep_root.release()
        if fs.is_directory(dep_root.as_str()):
            var dep_label = string.String.create()
            defer: dep_label.release()
            dep_label.append(label_prefix)
            if dep_label.len() > 0:
                dep_label.push_byte(47)
            dep_label.append("dep/")
            dep_label.append(dep.name.as_str())
            let collected = try collect_package(
                dep_root.as_str(),
                dep_label.as_str(),
                "",
                false,
                visited,
                records,
            )
            let _ = collected
        dep_index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


public function compute_source_fingerprint(
    project_root: str,
    generated_adapter_rel: str,
) -> Result[string.String, errors.RuntimeError]:
    var records = vec.Vec[SourceRecord].create()
    var records_completed = false
    defer:
        if not records_completed:
            var ri: ptr_uint = 0
            while ri < records.len():
                let item = records.get(ri) else:
                    break
                unsafe: read(item).release()
                ri += 1
            records.release()
    var visited = vec.Vec[string.String].create()
    defer:
        var vi: ptr_uint = 0
        while vi < visited.len():
            let item = visited.get(vi) else:
                break
            unsafe: read(item).release()
            vi += 1
        visited.release()
    let collected = try collect_package(
        project_root,
        "game",
        generated_adapter_rel,
        true,
        ref_of(visited),
        ref_of(records),
    )
    let _ = collected
    var combined = string.String.create()
    defer: combined.release()
    combined.append("boba.implementation-inputs.v1\n")
    var index: ptr_uint = 0
    while index < records.len():
        let item = records.get(index) else:
            break
        let record = unsafe: read(item)
        combined.append(record.label.as_str())
        combined.push_byte(0)
        combined.append(record.digest.as_str())
        combined.push_byte(10)
        unsafe: read(item).release()
        index += 1
    records.release()
    records_completed = true
    return Result[string.String, errors.RuntimeError].success(value = io_util.sha256_text(combined.as_str()))
