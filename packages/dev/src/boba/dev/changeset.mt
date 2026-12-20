## Typed changesets: exact before/after bytes, existence, hashes and stable
## document identity for the affected scene and resource documents.

import std.fs as fs
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.state as state_mod
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod


public struct ChangeEntry:
    path: string.String
    doc_kind: string.String
    stable_id: string.String
    exists_before: bool
    exists_after: bool
    before_hash: string.String
    after_hash: string.String
    before_text: string.String
    after_text: string.String


extending ChangeEntry:
    public editable function release() -> void:
        this.path.release()
        this.doc_kind.release()
        this.stable_id.release()
        this.before_hash.release()
        this.after_hash.release()
        this.before_text.release()
        this.after_text.release()


public function release_change_entries(entries: ref[vec.Vec[ChangeEntry]]) -> void:
    var index: ptr_uint = 0
    while index < entries.len():
        let item = entries.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    entries.release()


function join_path(root: str, relative: str) -> string.String:
    var result = string.String.create()
    result.append(root)
    if result.len() > 0 and result.as_str().byte_at(result.len() - 1) != 47:
        result.push_byte(47)
    result.append(relative)
    return result


function render_scene_document_text(doc: composition.AuthoredScene) -> string.String:
    var root = composition.scene_document_to_json(doc)
    defer: root.release()
    var rendered = json.render_json_pretty(root)
    rendered.push_byte(10)
    return rendered


function render_resource_document_text(doc: resource_mod.AuthoredResource) -> string.String:
    var root = resource_mod.resource_document_to_json(doc)
    defer: root.release()
    var rendered = json.render_json_pretty(root)
    rendered.push_byte(10)
    return rendered


public function build_changeset(
    project: ref[project_mod.Project],
    draft: state_mod.Draft,
) -> Result[vec.Vec[ChangeEntry], errors.RuntimeError]:
    var entries = vec.Vec[ChangeEntry].create()
    var completed = false
    defer:
        if not completed:
            release_change_entries(ref_of(entries))
    var di: ptr_uint = 0
    while di < draft.documents.len():
        let dp = draft.documents.get(di) else:
            break
        let ddoc = unsafe: read(dp)
        var after_text = render_scene_document_text(ddoc.current_doc)
        var changed_doc = false
        var before_text = string.String.create()
        var loaded_raw = false
        if ddoc.is_new:
            changed_doc = true
        else:
            before_text.release()
            var raw_path = join_path(project.root.as_str(), ddoc.path.as_str())
            if fs.exists(raw_path.as_str()):
                match fs.read_text(raw_path.as_str()):
                    Result.success as raw_payload:
                        var raw_text = raw_payload.value
                        var raw_hash = io_util.sha256_text(raw_text.as_str())
                        if raw_hash.as_str().equal(ddoc.base_hash.as_str()):
                            before_text.release()
                            before_text = raw_text
                            loaded_raw = true
                        else:
                            raw_text.release()
                        raw_hash.release()
                    Result.failure as raw_fail:
                        raw_fail.error.release()
            raw_path.release()
            if not loaded_raw:
                before_text = render_scene_document_text(ddoc.base_doc)
            if not before_text.as_str().equal(after_text.as_str()):
                changed_doc = true
        if changed_doc:
            var before_hash = string.String.create()
            if not ddoc.is_new:
                before_hash.release()
                if loaded_raw:
                    before_hash = string.String.from_str(ddoc.base_hash.as_str())
                else:
                    before_hash = io_util.sha256_text(before_text.as_str())
            var after_hash = io_util.sha256_text(after_text.as_str())
            entries.push(ChangeEntry(
                path = string.String.from_str(ddoc.path.as_str()),
                doc_kind = string.String.from_str("scene"),
                stable_id = string.String.from_str(ddoc.scene_id.as_str()),
                exists_before = not ddoc.is_new,
                exists_after = true,
                before_hash = before_hash,
                after_hash = after_hash,
                before_text = before_text,
                after_text = after_text,
            ))
        else:
            after_text.release()
            before_text.release()
        di += 1
    var ri: ptr_uint = 0
    while ri < draft.resources.len():
        let rp = draft.resources.get(ri) else:
            break
        let dres = unsafe: read(rp)
        var after_text = render_resource_document_text(dres.current_doc)
        var changed_doc = false
        var before_text = string.String.create()
        var loaded_raw_r = false
        if dres.is_new:
            changed_doc = true
        else:
            before_text.release()
            var raw_path_r = join_path(project.root.as_str(), dres.path.as_str())
            if fs.exists(raw_path_r.as_str()):
                match fs.read_text(raw_path_r.as_str()):
                    Result.success as raw_payload_r:
                        var raw_text_r = raw_payload_r.value
                        var raw_hash_r = io_util.sha256_text(raw_text_r.as_str())
                        if raw_hash_r.as_str().equal(dres.base_hash.as_str()):
                            before_text.release()
                            before_text = raw_text_r
                            loaded_raw_r = true
                        else:
                            raw_text_r.release()
                        raw_hash_r.release()
                    Result.failure as raw_fail_r:
                        raw_fail_r.error.release()
            raw_path_r.release()
            if not loaded_raw_r:
                before_text = render_resource_document_text(dres.base_doc)
            if not before_text.as_str().equal(after_text.as_str()):
                changed_doc = true
        if changed_doc:
            var before_hash = string.String.create()
            if not dres.is_new:
                before_hash.release()
                if loaded_raw_r:
                    before_hash = string.String.from_str(dres.base_hash.as_str())
                else:
                    before_hash = io_util.sha256_text(before_text.as_str())
            var after_hash = io_util.sha256_text(after_text.as_str())
            entries.push(ChangeEntry(
                path = string.String.from_str(dres.path.as_str()),
                doc_kind = string.String.from_str("resource"),
                stable_id = string.String.from_str(dres.resource_id.as_str()),
                exists_before = not dres.is_new,
                exists_after = true,
                before_hash = before_hash,
                after_hash = after_hash,
                before_text = before_text,
                after_text = after_text,
            ))
        else:
            after_text.release()
            before_text.release()
        ri += 1
    # Deterministic path order for review and publication.
    var i: ptr_uint = 1
    while i < entries.len():
        let cur_ptr = entries.get(i) else:
            break
        let cur = unsafe: read(cur_ptr)
        var j = i
        while j > 0:
            let prev_ptr = entries.get(j - 1) else:
                break
            let prev = unsafe: read(prev_ptr)
            if prev.path.as_str().compare(cur.path.as_str()) <= 0:
                break
            unsafe: read(prev_ptr) = cur
            let write_ptr = entries.get(j) else:
                break
            unsafe: read(write_ptr) = prev
            j -= 1
        i += 1
    completed = true
    return Result[vec.Vec[ChangeEntry], errors.RuntimeError].success(value = entries)


public function change_entries_to_json(entries: vec.Vec[ChangeEntry]) -> json.JsonValue:
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let item = unsafe: read(ep)
        var obj = json.make_object()
        obj.set_string("path", item.path.as_str())
        obj.set_string("kind", item.doc_kind.as_str())
        obj.set_string("stable_id", item.stable_id.as_str())
        obj.set_bool("exists_before", item.exists_before)
        obj.set_bool("exists_after", item.exists_after)
        obj.set_string("before_hash", item.before_hash.as_str())
        obj.set_string("after_hash", item.after_hash.as_str())
        if item.exists_before:
            obj.set_string("before_text", item.before_text.as_str())
        else:
            obj.set_null("before_text")
        if item.exists_after:
            obj.set_string("after_text", item.after_text.as_str())
        else:
            obj.set_null("after_text")
        arr.push(obj)
        index += 1
    return arr


function req_text(
    obj: ptr[json.JsonValue],
    key: str,
) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return doc_util.fail[string.String]("BOBA_HISTORY_CORRUPT", "history change missing string field")
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return doc_util.fail[string.String]("BOBA_HISTORY_CORRUPT", "history change field must be a string")


function opt_text(
    obj: ptr[json.JsonValue],
    key: str,
    default_value: str,
) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(default_value))
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return doc_util.fail[string.String]("BOBA_HISTORY_CORRUPT", "history change field must be a string")


public function change_entries_from_json(
    value: json.JsonValue,
) -> Result[vec.Vec[ChangeEntry], errors.RuntimeError]:
    var entries = vec.Vec[ChangeEntry].create()
    var completed = false
    defer:
        if not completed:
            release_change_entries(ref_of(entries))
    if not value.is_array():
        return doc_util.fail[vec.Vec[ChangeEntry]]("BOBA_HISTORY_CORRUPT", "history changes must be an array")
    var index: ptr_uint = 0
    while index < value.array_len():
        let item = value.array_get(index) else:
            break
        if not unsafe: read(item).is_object():
            return doc_util.fail[vec.Vec[ChangeEntry]]("BOBA_HISTORY_CORRUPT", "history change entry must be an object")
        var path = try req_text(item, "path")
        var kind = try req_text(item, "kind")
        var stable_id = try req_text(item, "stable_id")
        var before_hash = try opt_text(item, "before_hash", "")
        var after_hash = try opt_text(item, "after_hash", "")
        var exists_before = false
        match unsafe: read(item).get_bool("exists_before"):
            Option.some as eb:
                exists_before = eb.value
            Option.none:
                path.release()
                kind.release()
                stable_id.release()
                before_hash.release()
                after_hash.release()
                return doc_util.fail[vec.Vec[ChangeEntry]]("BOBA_HISTORY_CORRUPT", "history change exists_before must be boolean")
        var exists_after = false
        match unsafe: read(item).get_bool("exists_after"):
            Option.some as ea:
                exists_after = ea.value
            Option.none:
                path.release()
                kind.release()
                stable_id.release()
                before_hash.release()
                after_hash.release()
                return doc_util.fail[vec.Vec[ChangeEntry]]("BOBA_HISTORY_CORRUPT", "history change exists_after must be boolean")
        var before_text = string.String.create()
        var after_text = string.String.create()
        let bt_field = unsafe: read(item).get("before_text")
        if bt_field != null and not unsafe: read(bt_field).is_null():
            match unsafe: read(bt_field).as_string():
                Option.some as parsed:
                    before_text.append(parsed.value)
                Option.none:
                    path.release()
                    kind.release()
                    stable_id.release()
                    before_hash.release()
                    after_hash.release()
                    before_text.release()
                    after_text.release()
                    return doc_util.fail[vec.Vec[ChangeEntry]]("BOBA_HISTORY_CORRUPT", "history change before_text must be string or null")
        let at_field = unsafe: read(item).get("after_text")
        if at_field != null and not unsafe: read(at_field).is_null():
            match unsafe: read(at_field).as_string():
                Option.some as parsed:
                    after_text.append(parsed.value)
                Option.none:
                    path.release()
                    kind.release()
                    stable_id.release()
                    before_hash.release()
                    after_hash.release()
                    before_text.release()
                    after_text.release()
                    return doc_util.fail[vec.Vec[ChangeEntry]]("BOBA_HISTORY_CORRUPT", "history change after_text must be string or null")
        entries.push(ChangeEntry(
            path = path,
            doc_kind = kind,
            stable_id = stable_id,
            exists_before = exists_before,
            exists_after = exists_after,
            before_hash = before_hash,
            after_hash = after_hash,
            before_text = before_text,
            after_text = after_text,
        ))
        index += 1
    completed = true
    return Result[vec.Vec[ChangeEntry], errors.RuntimeError].success(value = entries)


