## Persistent development state: revisions, history, drafts, recovery, and
## idempotency records under .boba/.

import std.fmt as fmt_mod
import std.fs as fs
import std.path as path_ops
import std.string as string
import std.vec as vec

import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.runtime.composition as composition
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.resource as resource_mod
import boba.runtime.scene as scene_mod
import boba.runtime.schema as schema_mod
import boba.runtime.value as value_mod


public const STATE_FORMAT: str = "boba.state.v1"
public const DRAFTS_FORMAT: str = "boba.drafts.v1"
public const RECOVERY_FORMAT: str = "boba.recovery.v1"
public const IDEMPOTENCY_FORMAT: str = "boba.idempotency.v1"


public struct CommitRecord:
    revision: string.String
    previous: string.String
    kind: string.String
    path: string.String
    scene: string.String
    node: string.String
    component: string.String
    type_id: string.String
    field: string.String
    before_value: value_mod.FieldValue
    after_value: value_mod.FieldValue
    before_hash: string.String
    after_hash: string.String
    undo_of: string.String
    edit_kind: string.String
    before_document: json.JsonValue
    after_document: json.JsonValue
    txn_id: string.String
    redo_of: string.String
    changes: json.JsonValue


public struct ProjectState:
    format: string.String
    revision: string.String
    next_revision: ulong
    next_draft: ulong
    next_report: ulong
    history: vec.Vec[CommitRecord]
    redo_stack: vec.Vec[string.String]


public struct DraftDocument:
    path: string.String
    scene_id: string.String
    base_hash: string.String
    base_doc: composition.AuthoredScene
    current_doc: composition.AuthoredScene
    edit_kind: string.String
    edit_address: json.JsonValue
    edit_before: json.JsonValue
    edit_after: json.JsonValue
    is_new: bool


public struct DraftResource:
    path: string.String
    resource_id: string.String
    base_hash: string.String
    base_doc: resource_mod.AuthoredResource
    current_doc: resource_mod.AuthoredResource
    edit_kind: string.String
    edit_address: json.JsonValue
    edit_before: json.JsonValue
    edit_after: json.JsonValue
    is_new: bool


public struct Draft:
    id: string.String
    owner: string.String
    mode: string.String
    base_revision: string.String
    base_schema_fingerprint: string.String
    base_runner_fingerprint: string.String
    base_scenario_fingerprint: string.String
    version: long
    documents: vec.Vec[DraftDocument]
    resources: vec.Vec[DraftResource]


public struct DraftReplay:
    scope: string.String
    request_hash: string.String
    response: json.JsonValue


public struct DraftStore:
    format: string.String
    drafts: vec.Vec[Draft]
    replays: vec.Vec[DraftReplay]


public struct RecoveryRecord:
    format: string.String
    kind: string.String
    target_path: string.String
    temp_path: string.String
    before_hash: string.String
    after_hash: string.String
    draft_id: string.String
    new_state: ProjectState


public struct IdempotencyEntry:
    scope: string.String
    request_hash: string.String
    response: json.JsonValue


public struct IdempotencyStore:
    format: string.String
    entries: vec.Vec[IdempotencyEntry]


extending CommitRecord:
    public editable function release() -> void:
        this.revision.release()
        this.previous.release()
        this.kind.release()
        this.path.release()
        this.scene.release()
        this.node.release()
        this.component.release()
        this.type_id.release()
        this.field.release()
        this.before_value.release()
        this.after_value.release()
        this.before_hash.release()
        this.after_hash.release()
        this.undo_of.release()
        this.edit_kind.release()
        this.before_document.release()
        this.after_document.release()
        this.txn_id.release()
        this.redo_of.release()
        this.changes.release()


extending ProjectState:
    public static function create() -> ProjectState:
        return ProjectState(
            format = string.String.from_str(STATE_FORMAT),
            revision = string.String.from_str("r1"),
            next_revision = 2ul,
            next_draft = 1ul,
            next_report = 1ul,
            history = vec.Vec[CommitRecord].create(),
            redo_stack = vec.Vec[string.String].create(),
        )

    public editable function release() -> void:
        this.format.release()
        this.revision.release()
        var index: ptr_uint = 0
        while index < this.history.len():
            let item = this.history.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.history.release()
        var rindex: ptr_uint = 0
        while rindex < this.redo_stack.len():
            let rp = this.redo_stack.get(rindex) else:
                break
            unsafe: read(rp).release()
            rindex += 1
        this.redo_stack.release()

    public function next_revision_id() -> string.String:
        var result = string.String.create()
        result.append("r")
        fmt_mod.append_ulong(ref_of(result), this.next_revision)
        return result


extending DraftDocument:
    public editable function release() -> void:
        this.path.release()
        this.scene_id.release()
        this.base_hash.release()
        this.base_doc.release()
        this.current_doc.release()
        this.edit_kind.release()
        this.edit_address.release()
        this.edit_before.release()
        this.edit_after.release()


extending DraftResource:
    public editable function release() -> void:
        this.path.release()
        this.resource_id.release()
        this.base_hash.release()
        this.base_doc.release()
        this.current_doc.release()
        this.edit_kind.release()
        this.edit_address.release()
        this.edit_before.release()
        this.edit_after.release()


extending Draft:
    public editable function release() -> void:
        this.id.release()
        this.owner.release()
        this.mode.release()
        this.base_revision.release()
        this.base_schema_fingerprint.release()
        this.base_runner_fingerprint.release()
        this.base_scenario_fingerprint.release()
        var index: ptr_uint = 0
        while index < this.documents.len():
            let item = this.documents.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.documents.release()
        index = 0
        while index < this.resources.len():
            let item = this.resources.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.resources.release()


extending DraftReplay:
    public editable function release() -> void:
        this.scope.release()
        this.request_hash.release()
        this.response.release()


extending DraftStore:
    public static function create() -> DraftStore:
        return DraftStore(
            format = string.String.from_str(DRAFTS_FORMAT),
            drafts = vec.Vec[Draft].create(),
            replays = vec.Vec[DraftReplay].create(),
        )

    public editable function release() -> void:
        this.format.release()
        var index: ptr_uint = 0
        while index < this.drafts.len():
            let item = this.drafts.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.drafts.release()
        index = 0
        while index < this.replays.len():
            let item = this.replays.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.replays.release()

    public function find_draft(id: str) -> Option[ptr_uint]:
        var index: ptr_uint = 0
        while index < this.drafts.len():
            let item = this.drafts.get(index) else:
                break
            if unsafe: read(item).id.as_str().equal(id):
                return Option[ptr_uint].some(value = index)
            index += 1
        return Option[ptr_uint].none()

    public function find_replay(scope: str) -> ptr[DraftReplay]?:
        var index: ptr_uint = 0
        while index < this.replays.len():
            let item = this.replays.get(index) else:
                return null
            if unsafe: read(item).scope.as_str().equal(scope):
                return item
            index += 1
        return null


extending RecoveryRecord:
    public editable function release() -> void:
        this.format.release()
        this.kind.release()
        this.target_path.release()
        this.temp_path.release()
        this.before_hash.release()
        this.after_hash.release()
        this.draft_id.release()
        this.new_state.release()


extending IdempotencyEntry:
    public editable function release() -> void:
        this.scope.release()
        this.request_hash.release()
        this.response.release()


extending IdempotencyStore:
    public static function create() -> IdempotencyStore:
        return IdempotencyStore(
            format = string.String.from_str(IDEMPOTENCY_FORMAT),
            entries = vec.Vec[IdempotencyEntry].create(),
        )

    public editable function release() -> void:
        this.format.release()
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.entries.release()

    public function find(scope: str) -> ptr[IdempotencyEntry]?:
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                return null
            if unsafe: read(item).scope.as_str().equal(scope):
                return item
            index += 1
        return null


public function boba_dir_path(root: str) -> string.String:
    var result = string.String.create()
    result.append(root)
    if result.len() > 0 and result.as_str().byte_at(result.len() - 1) != 47:
        result.push_byte(47)
    result.append(".boba")
    return result


function boba_file_path(root: str, name: str) -> string.String:
    var result = boba_dir_path(root)
    result.push_byte(47)
    result.append(name)
    return result


public function ensure_boba_dir(root: str) -> Result[bool, errors.RuntimeError]:
    var dir = boba_dir_path(root)
    defer: dir.release()
    match io_util.create_directories_durable(dir.as_str()):
        Result.success:
            return Result[bool, errors.RuntimeError].success(value = true)
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)


public function recovery_pending(root: str) -> bool:
    var path = boba_file_path(root, "recovery.json")
    defer: path.release()
    return fs.exists(path.as_str())


public function file_hash_or_empty(path: str) -> string.String:
    match io_util.sha256_file(path):
        Result.success as payload:
            return payload.value
        Result.failure as failure:
            failure.error.release()
            return string.String.create()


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
            var ref_obj = json.make_object()
            ref_obj.set_string("$asset", item.text_value.as_str())
            return ref_obj
    return json.make_null()


function state_to_json(state: ProjectState) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", state.format.as_str())
    root.set_string("revision", state.revision.as_str())
    root.set_int("next_revision", long<-state.next_revision)
    root.set_int("next_draft", long<-state.next_draft)
    root.set_int("next_report", long<-state.next_report)
    var history_array = json.make_array()
    var index: ptr_uint = 0
    while index < state.history.len():
        let entry_ptr = state.history.get(index) else:
            break
        let entry = unsafe: read(entry_ptr)
        var obj = json.make_object()
        obj.set_string("revision", entry.revision.as_str())
        obj.set_string("previous", entry.previous.as_str())
        obj.set_string("kind", entry.kind.as_str())
        obj.set_string("path", entry.path.as_str())
        obj.set_string("scene", entry.scene.as_str())
        obj.set_string("node", entry.node.as_str())
        obj.set_string("component", entry.component.as_str())
        obj.set_string("type_id", entry.type_id.as_str())
        obj.set_string("field", entry.field.as_str())
        obj.set("before", field_value_to_json(entry.before_value))
        obj.set("after", field_value_to_json(entry.after_value))
        obj.set_string("before_hash", entry.before_hash.as_str())
        obj.set_string("after_hash", entry.after_hash.as_str())
        obj.set_string("undo_of", entry.undo_of.as_str())
        obj.set_string("edit_kind", entry.edit_kind.as_str())
        obj.set("before_document", entry.before_document.clone())
        obj.set("after_document", entry.after_document.clone())
        obj.set_string("txn_id", entry.txn_id.as_str())
        obj.set_string("redo_of", entry.redo_of.as_str())
        obj.set("changes", entry.changes.clone())
        history_array.push(obj)
        index += 1
    root.set("history", history_array)
    var redo_arr = json.make_array()
    var rindex: ptr_uint = 0
    while rindex < state.redo_stack.len():
        let rp = state.redo_stack.get(rindex) else:
            break
        redo_arr.push_string(unsafe: read(rp).as_str())
        rindex += 1
    root.set("redo_stack", redo_arr)
    return root


function parse_revision_number(revision: str) -> Option[long]:
    if revision.len < 2 or revision.byte_at(0) != 114:
        return Option[long].none()
    var value: long = 0
    var index: ptr_uint = 1
    while index < revision.len:
        let b = revision.byte_at(index)
        if b < 48 or b > 57:
            return Option[long].none()
        value = value * 10 + long<-(b - 48)
        index += 1
    if value < 1:
        return Option[long].none()
    return Option[long].some(value = value)


function history_corrupt[T](message: str) -> Result[T, errors.RuntimeError]:
    return doc_util.fail[T]("BOBA_HISTORY_CORRUPT", message)


function parse_state_json(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ProjectState, errors.RuntimeError]:
    let keys = array[str, 7](
        "format", "revision", "next_revision", "next_draft", "next_report", "history",
        "redo_stack",
    )
    match doc_util.check_allowed_keys(root, keys.as_span(), "state"):
        Option.some as issue:
            return Result[ProjectState, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var format_value = try doc_util.req_string(root, "format", "state")
    if not format_value.as_str().equal(STATE_FORMAT):
        format_value.release()
        return doc_util.fail[ProjectState]("BOBA_FORMAT_VERSION", "unsupported state format")
    format_value.release()
    var state = ProjectState.create()
    var completed = false
    defer:
        if not completed:
            state.release()
    state.revision.release()
    state.revision = try doc_util.req_string(root, "revision", "state")
    let next_rev = try doc_util.opt_int(root, "next_revision", 2)
    let next_draft = try doc_util.opt_int(root, "next_draft", 1)
    let next_report = try doc_util.opt_int(root, "next_report", 1)
    if next_rev < 1 or next_draft < 1 or next_report < 1:
        return doc_util.fail[ProjectState]("BOBA_DOCUMENT_FIELD", "state counters must be positive")
    state.next_revision = ulong<-next_rev
    state.next_draft = ulong<-next_draft
    state.next_report = ulong<-next_report
    let history_field = unsafe: read(root).get("history")
    if history_field != null:
        if not unsafe: read(history_field).is_array():
            return doc_util.fail[ProjectState]("BOBA_DOCUMENT_TYPE", "state history must be an array")
        var index: ptr_uint = 0
        while index < unsafe: read(history_field).array_len():
            let item = unsafe: read(history_field).array_get(index) else:
                break
            var entry_keys = array[str, 20](
                "revision", "previous", "kind", "path", "scene", "node",
                "component", "type_id", "field", "before", "after", "before_hash",
                "after_hash", "undo_of", "edit_kind", "before_document", "after_document",
                "txn_id", "redo_of", "changes",
            )
            match doc_util.check_allowed_keys(item, entry_keys.as_span(), "history entry"):
                Option.some as issue:
                    return Result[ProjectState, errors.RuntimeError].failure(error = issue.value)
                Option.none:
                    pass
            var before_doc_json = json.make_null()
            let before_doc_field = unsafe: read(item).get("before_document")
            if before_doc_field != null:
                if not unsafe: read(before_doc_field).is_null():
                    before_doc_json.release()
                    before_doc_json = unsafe: read(before_doc_field).clone()
            var after_doc_json = json.make_null()
            let after_doc_field = unsafe: read(item).get("after_document")
            if after_doc_field != null:
                if not unsafe: read(after_doc_field).is_null():
                    after_doc_json.release()
                    after_doc_json = unsafe: read(after_doc_field).clone()
            var changes_json = json.make_null()
            let changes_field = unsafe: read(item).get("changes")
            if changes_field != null:
                if not unsafe: read(changes_field).is_null():
                    changes_json.release()
                    changes_json = unsafe: read(changes_field).clone()
            var rec = CommitRecord(
                revision = try doc_util.req_string(item, "revision", "history entry"),
                previous = try doc_util.req_string(item, "previous", "history entry"),
                kind = try doc_util.req_string(item, "kind", "history entry"),
                path = try doc_util.opt_string(item, "path", ""),
                scene = try doc_util.opt_string(item, "scene", ""),
                node = try doc_util.opt_string(item, "node", ""),
                component = try doc_util.opt_string(item, "component", ""),
                type_id = try doc_util.opt_string(item, "type_id", ""),
                field = try doc_util.opt_string(item, "field", ""),
                before_value = value_mod.field_bool(false),
                after_value = value_mod.field_bool(false),
                before_hash = try doc_util.opt_string(item, "before_hash", ""),
                after_hash = try doc_util.opt_string(item, "after_hash", ""),
                undo_of = try doc_util.opt_string(item, "undo_of", ""),
                edit_kind = try doc_util.opt_string(item, "edit_kind", "property.set"),
                before_document = before_doc_json,
                after_document = after_doc_json,
                txn_id = try doc_util.opt_string(item, "txn_id", ""),
                redo_of = try doc_util.opt_string(item, "redo_of", ""),
                changes = changes_json,
            )
            let has_doc_forms = rec.before_document.kind != json.JsonKind.null_ or rec.after_document.kind != json.JsonKind.null_
            let has_changes = rec.changes.kind != json.JsonKind.null_
            if has_changes and rec.changes.is_array():
                pass
            if has_changes:
                if not rec.changes.is_array():
                    rec.release()
                    return history_corrupt[ProjectState]("history changes must be an array")
            else if has_doc_forms:
                if rec.before_document.kind == json.JsonKind.null_ or rec.after_document.kind == json.JsonKind.null_:
                    rec.release()
                    return history_corrupt[ProjectState]("history document forms must be complete")
                var before_format = ""
                match rec.before_document.get_string("format"):
                    Option.some as fv:
                        before_format = fv.value
                    Option.none:
                        pass
                if before_format.equal(resource_mod.RESOURCE_FORMAT):
                    var before_res = resource_mod.parse_resource_document_authored(ptr_of(rec.before_document), registry) else as failure:
                        var message = failure.message
                        rec.release()
                        return history_corrupt[ProjectState](message.as_str())
                    before_res.release()
                    var after_res = resource_mod.parse_resource_document_authored(ptr_of(rec.after_document), registry) else as failure:
                        var message = failure.message
                        rec.release()
                        return history_corrupt[ProjectState](message.as_str())
                    after_res.release()
                else:
                    var before_doc_parsed = composition.parse_scene_document_authored(ptr_of(rec.before_document), registry) else as failure:
                        var message = failure.message
                        rec.release()
                        return history_corrupt[ProjectState](message.as_str())
                    before_doc_parsed.release()
                    var after_doc_parsed = composition.parse_scene_document_authored(ptr_of(rec.after_document), registry) else as failure:
                        var message = failure.message
                        rec.release()
                        return history_corrupt[ProjectState](message.as_str())
                    after_doc_parsed.release()
            else:
                let before_ptr = unsafe: read(item).get("before")
                let after_ptr = unsafe: read(item).get("after")
                if before_ptr == null or after_ptr == null:
                    rec.release()
                    return doc_util.fail[ProjectState]("BOBA_DOCUMENT_FIELD", "history entry requires before and after values")
                match unsafe: read(registry).decode_field_value(
                    rec.type_id.as_str(),
                    rec.field.as_str(),
                    before_ptr,
                    false,
                ):
                    Result.success as decoded:
                        rec.before_value.release()
                        rec.before_value = decoded.value
                    Result.failure as failure:
                        var issue = failure.error
                        var code = issue.code
                        var message = issue.message
                        rec.release()
                        return Result[ProjectState, errors.RuntimeError].failure(error = errors.RuntimeError(
                            code = code,
                            message = message,
                        ))
                match unsafe: read(registry).decode_field_value(
                    rec.type_id.as_str(),
                    rec.field.as_str(),
                    after_ptr,
                    false,
                ):
                    Result.success as decoded:
                        rec.after_value.release()
                        rec.after_value = decoded.value
                    Result.failure as failure:
                        var issue = failure.error
                        var code = issue.code
                        var message = issue.message
                        rec.release()
                        return Result[ProjectState, errors.RuntimeError].failure(error = errors.RuntimeError(
                            code = code,
                            message = message,
                        ))
            state.history.push(rec)
            index += 1
    let redo_field = unsafe: read(root).get("redo_stack")
    if redo_field != null:
        if not unsafe: read(redo_field).is_array():
            return doc_util.fail[ProjectState]("BOBA_DOCUMENT_TYPE", "state redo_stack must be an array")
        var redo_index: ptr_uint = 0
        while redo_index < unsafe: read(redo_field).array_len():
            let ritem = unsafe: read(redo_field).array_get(redo_index) else:
                break
            match unsafe: read(ritem).as_string():
                Option.some as rparsed:
                    state.redo_stack.push(string.String.from_str(rparsed.value))
                Option.none:
                    return doc_util.fail[ProjectState]("BOBA_DOCUMENT_TYPE", "redo_stack entry must be a string")
            redo_index += 1
    let current_revision_number = parse_revision_number(state.revision.as_str()) else:
        return history_corrupt[ProjectState]("state revision is malformed")
    if state.history.len() == 0:
        if not state.revision.as_str().equal("r1"):
            return history_corrupt[ProjectState]("empty history must remain at initial revision r1")
    else:
        var expected_previous = string.String.from_str("r1")
        defer: expected_previous.release()
        var expected_number: long = 2
        var hindex: ptr_uint = 0
        while hindex < state.history.len():
            let hp = state.history.get(hindex) else:
                break
            let rec = unsafe: read(hp)
            if not rec.previous.as_str().equal(expected_previous.as_str()):
                return history_corrupt[ProjectState]("history chain previous revision does not match")
            let rec_number = parse_revision_number(rec.revision.as_str()) else:
                return history_corrupt[ProjectState]("history revision id is malformed")
            if rec_number != expected_number:
                return history_corrupt[ProjectState]("history revision sequence is not contiguous")
            expected_previous.release()
            expected_previous = string.String.from_str(rec.revision.as_str())
            expected_number += 1
            hindex += 1
        let last = state.history.last() else:
            return history_corrupt[ProjectState]("history head is missing")
        if not unsafe: read(last).revision.as_str().equal(state.revision.as_str()):
            return history_corrupt[ProjectState]("history head does not match current revision")
        if current_revision_number + 1 != expected_number:
            return history_corrupt[ProjectState]("state revision does not match history sequence")
    if long<-state.next_revision <= current_revision_number:
        return history_corrupt[ProjectState]("next_revision counter is inconsistent with current revision")
    completed = true
    return Result[ProjectState, errors.RuntimeError].success(value = state)


public function load_state(
    root: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ProjectState, errors.RuntimeError]:
    var path = boba_file_path(root, "state.json")
    defer: path.release()
    if not fs.exists(path.as_str()):
        return Result[ProjectState, errors.RuntimeError].success(value = ProjectState.create())
    var content = fs.read_text(path.as_str()) else as failure:
        failure.release()
        return doc_util.fail[ProjectState]("BOBA_IO", "cannot read state file")
    defer: content.release()
    if content.len() > 4z * 1024z * 1024z:
        return doc_util.fail[ProjectState]("BOBA_QUOTA", "state file exceeds size limit")
    var parsed = json.parse_json(content.as_str()) else as failure:
        return Result[ProjectState, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    return parse_state_json(ptr_of(parsed), registry)


public function state_json(state: ProjectState) -> json.JsonValue:
    return state_to_json(state)

public function parse_state_value(
    root: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ProjectState, errors.RuntimeError]:
    return parse_state_json(root, registry)


public function clone_state(
    state: ProjectState,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[ProjectState, errors.RuntimeError]:
    var root = state_to_json(state)
    defer: root.release()
    var rendered = json.render_json(root)
    defer: rendered.release()
    var parsed = json.parse_json(rendered.as_str()) else as failure:
        return Result[ProjectState, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    return parse_state_json(ptr_of(parsed), registry)


function normalize_atomic_result(result: Result[bool, errors.RuntimeError]) -> Result[bool, errors.RuntimeError]:
    match result:
        Result.success as payload:
            return Result[bool, errors.RuntimeError].success(value = payload.value)
        Result.failure as failure:
            if failure.error.code.as_str().equal(io_util.ATOMIC_POST_RENAME_CODE):
                var message = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                    code = string.String.from_str("BOBA_IO"), message = message,
                ))
            return Result[bool, errors.RuntimeError].failure(error = failure.error)


public function save_state(root: str, state: ProjectState) -> Result[bool, errors.RuntimeError]:
    let ensure = try ensure_boba_dir(root)
    let _ = ensure
    var path = boba_file_path(root, "state.json")
    defer: path.release()
    var payload = state_to_json(state)
    defer: payload.release()
    var rendered = json.render_json_pretty(payload)
    defer: rendered.release()
    rendered.push_byte(10)
    return normalize_atomic_result(io_util.write_text_atomic_with_sync_point(path.as_str(), rendered.as_str(), "state_sync"))


public function clone_scene_document(
    doc: scene_mod.SceneSpec,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[scene_mod.SceneSpec, errors.RuntimeError]:
    var root = scene_mod.scene_to_json(doc)
    defer: root.release()
    var text_value = json.render_json(root)
    defer: text_value.release()
    var parsed = json.parse_json(text_value.as_str()) else as failure:
        return Result[scene_mod.SceneSpec, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    return scene_mod.parse_scene_document(ptr_of(parsed), registry)


public function clone_document_authored(
    doc: composition.AuthoredScene,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[composition.AuthoredScene, errors.RuntimeError]:
    return composition.clone_scene_document_authored(doc, registry)


function scene_id_of(doc: scene_mod.SceneSpec) -> string.String:
    return string.String.from_str(doc.id.as_str())


function draft_document_to_json(item: DraftDocument) -> json.JsonValue:
    var obj = json.make_object()
    if item.is_new:
        obj.set_bool("is_new", true)
    obj.set_string("path", item.path.as_str())
    obj.set_string("scene_id", item.scene_id.as_str())
    obj.set_string("base_hash", item.base_hash.as_str())
    obj.set("base", composition.scene_document_to_json(item.base_doc))
    obj.set("current", composition.scene_document_to_json(item.current_doc))
    if item.edit_kind.len > 0:
        obj.set_string("edit_kind", item.edit_kind.as_str())
        obj.set("edit_address", item.edit_address.clone())
        obj.set("edit_before", item.edit_before.clone())
        obj.set("edit_after", item.edit_after.clone())
    return obj


function draft_resource_to_json(item: DraftResource) -> json.JsonValue:
    var obj = json.make_object()
    if item.is_new:
        obj.set_bool("is_new", true)
    obj.set_string("path", item.path.as_str())
    obj.set_string("resource_id", item.resource_id.as_str())
    obj.set_string("base_hash", item.base_hash.as_str())
    obj.set("base", resource_mod.resource_document_to_json(item.base_doc))
    obj.set("current", resource_mod.resource_document_to_json(item.current_doc))
    if item.edit_kind.len > 0:
        obj.set_string("edit_kind", item.edit_kind.as_str())
        obj.set("edit_address", item.edit_address.clone())
        obj.set("edit_before", item.edit_before.clone())
        obj.set("edit_after", item.edit_after.clone())
    return obj


function parse_draft_resource(
    obj: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[DraftResource, errors.RuntimeError]:
    let keys = array[str, 10](
        "path", "resource_id", "base_hash", "base", "current",
        "edit_kind", "edit_address", "edit_before", "edit_after", "is_new",
    )
    match doc_util.check_allowed_keys(obj, keys.as_span(), "draft resource"):
        Option.some as issue:
            return Result[DraftResource, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var path = try doc_util.req_string(obj, "path", "draft resource")
    var resource_id = try doc_util.req_string(obj, "resource_id", "draft resource")
    var base_hash = try doc_util.opt_string(obj, "base_hash", "")
    let is_new = try doc_util.opt_bool(obj, "is_new", false)
    let base_ptr = unsafe: read(obj).get_object("base") else:
        path.release()
        resource_id.release()
        base_hash.release()
        return doc_util.fail[DraftResource]("BOBA_DOCUMENT_FIELD", "draft resource requires base document")
    let current_ptr = unsafe: read(obj).get_object("current") else:
        path.release()
        resource_id.release()
        base_hash.release()
        return doc_util.fail[DraftResource]("BOBA_DOCUMENT_FIELD", "draft resource requires current document")
    var base_doc = resource_mod.parse_resource_document_authored(base_ptr, registry) else as failure:
        path.release()
        resource_id.release()
        base_hash.release()
        return Result[DraftResource, errors.RuntimeError].failure(error = failure)
    var current_doc = resource_mod.parse_resource_document_authored(current_ptr, registry) else as failure:
        path.release()
        resource_id.release()
        base_hash.release()
        base_doc.release()
        return Result[DraftResource, errors.RuntimeError].failure(error = failure)
    var edit_kind = try doc_util.opt_string(obj, "edit_kind", "")
    var edit_address = json.make_null()
    var edit_before = json.make_null()
    var edit_after = json.make_null()
    let address_field = unsafe: read(obj).get("edit_address")
    if address_field != null:
        edit_address.release()
        edit_address = unsafe: read(address_field).clone()
    let before_field = unsafe: read(obj).get("edit_before")
    if before_field != null:
        edit_before.release()
        edit_before = unsafe: read(before_field).clone()
    let after_field = unsafe: read(obj).get("edit_after")
    if after_field != null:
        edit_after.release()
        edit_after = unsafe: read(after_field).clone()
    return Result[DraftResource, errors.RuntimeError].success(value = DraftResource(
        path = path,
        resource_id = resource_id,
        base_hash = base_hash,
        base_doc = base_doc,
        current_doc = current_doc,
        edit_kind = edit_kind,
        edit_address = edit_address,
        edit_before = edit_before,
        edit_after = edit_after,
        is_new = is_new,
    ))


function draft_to_json(item: Draft) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("id", item.id.as_str())
    obj.set_string("owner", item.owner.as_str())
    obj.set_string("mode", item.mode.as_str())
    obj.set_string("base_revision", item.base_revision.as_str())
    obj.set_string("base_schema_fingerprint", item.base_schema_fingerprint.as_str())
    obj.set_string("base_runner_fingerprint", item.base_runner_fingerprint.as_str())
    obj.set_string("base_scenario_fingerprint", item.base_scenario_fingerprint.as_str())
    obj.set_int("version", item.version)
    var docs = json.make_array()
    var index: ptr_uint = 0
    while index < item.documents.len():
        let doc_ptr = item.documents.get(index) else:
            break
        docs.push(draft_document_to_json(unsafe: read(doc_ptr)))
        index += 1
    obj.set("documents", docs)
    var resources = json.make_array()
    index = 0
    while index < item.resources.len():
        let res_ptr = item.resources.get(index) else:
            break
        resources.push(draft_resource_to_json(unsafe: read(res_ptr)))
        index += 1
    obj.set("resources", resources)
    return obj


function parse_draft_document(
    obj: ptr[json.JsonValue],
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[DraftDocument, errors.RuntimeError]:
    let keys = array[str, 10](
        "path", "scene_id", "base_hash", "base", "current",
        "edit_kind", "edit_address", "edit_before", "edit_after", "is_new",
    )
    match doc_util.check_allowed_keys(obj, keys.as_span(), "draft document"):
        Option.some as issue:
            return Result[DraftDocument, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var path = try doc_util.req_string(obj, "path", "draft document")
    var scene_id = try doc_util.req_string(obj, "scene_id", "draft document")
    var base_hash = try doc_util.opt_string(obj, "base_hash", "")
    let is_new = try doc_util.opt_bool(obj, "is_new", false)
    let base_ptr = unsafe: read(obj).get_object("base") else:
        path.release()
        scene_id.release()
        base_hash.release()
        return doc_util.fail[DraftDocument]("BOBA_DOCUMENT_FIELD", "draft document requires base scene")
    let current_ptr = unsafe: read(obj).get_object("current") else:
        path.release()
        scene_id.release()
        base_hash.release()
        return doc_util.fail[DraftDocument]("BOBA_DOCUMENT_FIELD", "draft document requires current scene")
    var base_doc = composition.parse_scene_document_authored(base_ptr, registry) else as failure:
        path.release()
        scene_id.release()
        base_hash.release()
        return Result[DraftDocument, errors.RuntimeError].failure(error = failure)
    var current_doc = composition.parse_scene_document_authored(current_ptr, registry) else as failure:
        path.release()
        scene_id.release()
        base_hash.release()
        base_doc.release()
        return Result[DraftDocument, errors.RuntimeError].failure(error = failure)
    var edit_kind = try doc_util.opt_string(obj, "edit_kind", "")
    var edit_address = json.make_null()
    var edit_before = json.make_null()
    var edit_after = json.make_null()
    let address_field = unsafe: read(obj).get("edit_address")
    if address_field != null:
        edit_address.release()
        edit_address = unsafe: read(address_field).clone()
    let before_field = unsafe: read(obj).get("edit_before")
    if before_field != null:
        edit_before.release()
        edit_before = unsafe: read(before_field).clone()
    let after_field = unsafe: read(obj).get("edit_after")
    if after_field != null:
        edit_after.release()
        edit_after = unsafe: read(after_field).clone()
    return Result[DraftDocument, errors.RuntimeError].success(value = DraftDocument(
        path = path,
        scene_id = scene_id,
        base_hash = base_hash,
        base_doc = base_doc,
        current_doc = current_doc,
        edit_kind = edit_kind,
        edit_address = edit_address,
        edit_before = edit_before,
        edit_after = edit_after,
        is_new = is_new,
    ))


public function load_drafts(
    root: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[DraftStore, errors.RuntimeError]:
    var path = boba_file_path(root, "drafts.json")
    defer: path.release()
    if not fs.exists(path.as_str()):
        return Result[DraftStore, errors.RuntimeError].success(value = DraftStore.create())
    var content = fs.read_text(path.as_str()) else as failure:
        failure.release()
        return doc_util.fail[DraftStore]("BOBA_IO", "cannot read drafts file")
    defer: content.release()
    if content.len() > 8z * 1024z * 1024z:
        return doc_util.fail[DraftStore]("BOBA_QUOTA", "drafts file exceeds size limit")
    var parsed = json.parse_json(content.as_str()) else as failure:
        return Result[DraftStore, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    var keys = array[str, 3]("format", "drafts", "replays")
    match doc_util.check_allowed_keys(ptr_of(parsed), keys.as_span(), "drafts file"):
        Option.some as issue:
            return Result[DraftStore, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var format_value = try doc_util.req_string(ptr_of(parsed), "format", "drafts file")
    if not format_value.as_str().equal(DRAFTS_FORMAT):
        format_value.release()
        return doc_util.fail[DraftStore]("BOBA_FORMAT_VERSION", "unsupported drafts format")
    format_value.release()
    var store = DraftStore.create()
    var completed = false
    defer:
        if not completed:
            store.release()
    let drafts_field = unsafe: read(ptr_of(parsed)).get_array("drafts") else:
        return doc_util.fail[DraftStore]("BOBA_DOCUMENT_FIELD", "drafts file requires drafts array")
    var drafts_array = drafts_field
    var index: ptr_uint = 0
    while index < unsafe: read(drafts_array).array_len():
        let item = unsafe: read(drafts_array).array_get(index) else:
            break
        var dkeys = array[str, 10](
            "id", "owner", "mode", "base_revision", "base_schema_fingerprint",
            "base_runner_fingerprint", "base_scenario_fingerprint", "version", "documents", "resources",
        )
        match doc_util.check_allowed_keys(item, dkeys.as_span(), "draft"):
            Option.some as issue:
                return Result[DraftStore, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        var draft_mode = try doc_util.opt_string(item, "mode", "single")
        if not draft_mode.as_str().equal("single") and not draft_mode.as_str().equal("multi"):
            draft_mode.release()
            return doc_util.fail[DraftStore]("BOBA_DOCUMENT_FIELD", "draft mode must be single or multi")
        var draft = Draft(
            id = try doc_util.req_string(item, "id", "draft"),
            owner = try doc_util.req_string(item, "owner", "draft"),
            mode = draft_mode,
            base_revision = try doc_util.req_string(item, "base_revision", "draft"),
            base_schema_fingerprint = try doc_util.req_string(item, "base_schema_fingerprint", "draft"),
            base_runner_fingerprint = try doc_util.req_string(item, "base_runner_fingerprint", "draft"),
            base_scenario_fingerprint = try doc_util.opt_string(item, "base_scenario_fingerprint", ""),
            version = try doc_util.opt_int(item, "version", 0),
            documents = vec.Vec[DraftDocument].create(),
            resources = vec.Vec[DraftResource].create(),
        )
        let docs_field = unsafe: read(item).get("documents")
        if docs_field != null:
            if not unsafe: read(docs_field).is_array():
                draft.release()
                return doc_util.fail[DraftStore]("BOBA_DOCUMENT_TYPE", "draft documents must be an array")
            var dindex: ptr_uint = 0
            while dindex < unsafe: read(docs_field).array_len():
                let dit = unsafe: read(docs_field).array_get(dindex) else:
                    break
                var draft_doc = parse_draft_document(dit, registry) else as failure:
                    draft.release()
                    return Result[DraftStore, errors.RuntimeError].failure(error = failure)
                draft.documents.push(draft_doc)
                dindex += 1
        let resources_field = unsafe: read(item).get("resources")
        if resources_field != null:
            if not unsafe: read(resources_field).is_array():
                draft.release()
                return doc_util.fail[DraftStore]("BOBA_DOCUMENT_TYPE", "draft resources must be an array")
            var rindex: ptr_uint = 0
            while rindex < unsafe: read(resources_field).array_len():
                let rit = unsafe: read(resources_field).array_get(rindex) else:
                    break
                var draft_res = parse_draft_resource(rit, registry) else as failure:
                    draft.release()
                    return Result[DraftStore, errors.RuntimeError].failure(error = failure)
                draft.resources.push(draft_res)
                rindex += 1
        store.drafts.push(draft)
        index += 1
    let replays_field = unsafe: read(ptr_of(parsed)).get("replays")
    if replays_field != null:
        if not unsafe: read(replays_field).is_array():
            return doc_util.fail[DraftStore]("BOBA_DOCUMENT_TYPE", "drafts replays must be an array")
        var replay_index: ptr_uint = 0
        while replay_index < unsafe: read(replays_field).array_len():
            let item = unsafe: read(replays_field).array_get(replay_index) else:
                break
            let rkeys = array[str, 3]("scope", "request_hash", "response")
            match doc_util.check_allowed_keys(item, rkeys.as_span(), "draft replay"):
                Option.some as issue:
                    return Result[DraftStore, errors.RuntimeError].failure(error = issue.value)
                Option.none:
                    pass
            let response_ptr = unsafe: read(item).get("response") else:
                return doc_util.fail[DraftStore]("BOBA_DOCUMENT_FIELD", "draft replay requires response")
            store.replays.push(DraftReplay(
                scope = try doc_util.req_string(item, "scope", "draft replay"),
                request_hash = try doc_util.req_string(item, "request_hash", "draft replay"),
                response = unsafe: read(response_ptr).clone(),
            ))
            replay_index += 1
    completed = true
    return Result[DraftStore, errors.RuntimeError].success(value = store)


public function save_drafts(root: str, store: DraftStore) -> Result[bool, errors.RuntimeError]:
    let ensure = try ensure_boba_dir(root)
    let _ = ensure
    var path = boba_file_path(root, "drafts.json")
    defer: path.release()
    var root_obj = json.make_object()
    defer: root_obj.release()
    root_obj.set_string("format", store.format.as_str())
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < store.drafts.len():
        let item = store.drafts.get(index) else:
            break
        arr.push(draft_to_json(unsafe: read(item)))
        index += 1
    root_obj.set("drafts", arr)
    if store.replays.len() > 0:
        var replay_arr = json.make_array()
        var replay_index: ptr_uint = 0
        while replay_index < store.replays.len():
            let item = store.replays.get(replay_index) else:
                break
            let replay = unsafe: read(item)
            var obj = json.make_object()
            obj.set_string("scope", replay.scope.as_str())
            obj.set_string("request_hash", replay.request_hash.as_str())
            obj.set("response", replay.response.clone())
            replay_arr.push(obj)
            replay_index += 1
        root_obj.set("replays", replay_arr)
    var rendered = json.render_json_pretty(root_obj)
    defer: rendered.release()
    rendered.push_byte(10)
    return normalize_atomic_result(io_util.write_text_atomic_with_sync_point(path.as_str(), rendered.as_str(), "draft_sync"))


function recovery_to_json(rec: RecoveryRecord) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_string("format", rec.format.as_str())
    obj.set_string("kind", rec.kind.as_str())
    obj.set_string("target_path", rec.target_path.as_str())
    obj.set_string("temp_path", rec.temp_path.as_str())
    obj.set_string("before_hash", rec.before_hash.as_str())
    obj.set_string("after_hash", rec.after_hash.as_str())
    obj.set_string("draft_id", rec.draft_id.as_str())
    obj.set("new_state", state_to_json(rec.new_state))
    return obj


public function save_recovery(root: str, rec: RecoveryRecord) -> Result[bool, errors.RuntimeError]:
    let ensure = try ensure_boba_dir(root)
    let _ = ensure
    var path = boba_file_path(root, "recovery.json")
    defer: path.release()
    var payload = recovery_to_json(rec)
    defer: payload.release()
    var rendered = json.render_json_pretty(payload)
    defer: rendered.release()
    rendered.push_byte(10)
    return normalize_atomic_result(io_util.write_text_atomic_with_sync_point(path.as_str(), rendered.as_str(), "recovery_sync"))


public function load_recovery(
    root: str,
    registry: ptr[schema_mod.SchemaRegistry],
) -> Result[Option[RecoveryRecord], errors.RuntimeError]:
    var path = boba_file_path(root, "recovery.json")
    defer: path.release()
    if not fs.exists(path.as_str()):
        return Result[Option[RecoveryRecord], errors.RuntimeError].success(value = Option[RecoveryRecord].none())
    var content = fs.read_text(path.as_str()) else as failure:
        failure.release()
        return doc_util.fail[Option[RecoveryRecord]]("BOBA_IO", "cannot read recovery record")
    defer: content.release()
    var parsed = json.parse_json(content.as_str()) else as failure:
        return Result[Option[RecoveryRecord], errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    var keys = array[str, 8](
        "format", "kind", "target_path", "temp_path", "before_hash",
        "after_hash", "draft_id", "new_state",
    )
    match doc_util.check_allowed_keys(ptr_of(parsed), keys.as_span(), "recovery"):
        Option.some as issue:
            return Result[Option[RecoveryRecord], errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    let new_state_ptr = unsafe: read(ptr_of(parsed)).get_object("new_state") else:
        return doc_util.fail[Option[RecoveryRecord]]("BOBA_DOCUMENT_FIELD", "recovery record requires new_state")
    var new_state = parse_state_json(new_state_ptr, registry) else as failure:
        return Result[Option[RecoveryRecord], errors.RuntimeError].failure(error = failure)
    var rec = RecoveryRecord(
        format = try doc_util.req_string(ptr_of(parsed), "format", "recovery"),
        kind = try doc_util.req_string(ptr_of(parsed), "kind", "recovery"),
        target_path = try doc_util.req_string(ptr_of(parsed), "target_path", "recovery"),
        temp_path = try doc_util.req_string(ptr_of(parsed), "temp_path", "recovery"),
        before_hash = try doc_util.req_string(ptr_of(parsed), "before_hash", "recovery"),
        after_hash = try doc_util.req_string(ptr_of(parsed), "after_hash", "recovery"),
        draft_id = try doc_util.opt_string(ptr_of(parsed), "draft_id", ""),
        new_state = new_state,
    )
    if not rec.format.as_str().equal(RECOVERY_FORMAT):
        rec.release()
        return doc_util.fail[Option[RecoveryRecord]]("BOBA_FORMAT_VERSION", "unsupported recovery format")
    return Result[Option[RecoveryRecord], errors.RuntimeError].success(value = Option[RecoveryRecord].some(value = rec))


public function clear_recovery_checked(root: str) -> Result[bool, errors.RuntimeError]:
    var path = boba_file_path(root, "recovery.json")
    defer: path.release()
    if not fs.exists(path.as_str()):
        return Result[bool, errors.RuntimeError].success(value = true)
    match fs.remove(path.as_str()):
        Result.success:
            pass
        Result.failure as failure:
            var message = string.String.create()
            message.append("failed to remove recovery record '")
            message.append(path.as_str())
            message.append("': ")
            message.append(failure.error.message.as_str())
            failure.error.release()
            return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"), message = message,
            ))
    var dir = boba_dir_path(root)
    defer: dir.release()
    match io_util.flush_directory(dir.as_str()):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    return Result[bool, errors.RuntimeError].success(value = true)


public function clear_recovery(root: str) -> bool:
    match clear_recovery_checked(root):
        Result.success:
            return true
        Result.failure as failure:
            failure.error.release()
            return false


public function report_path(root: str, report_id: str) -> string.String:
    var dir = boba_file_path(root, "reports")
    defer: dir.release()
    var result = string.String.create()
    result.append(dir.as_str())
    result.push_byte(47)
    result.append(report_id)
    result.append(".json")
    return result


public function report_dir_path(root: str) -> string.String:
    return boba_file_path(root, "reports")


public function load_idempotency(root: str) -> Result[IdempotencyStore, errors.RuntimeError]:
    var path = boba_file_path(root, "idempotency.json")
    defer: path.release()
    if not fs.exists(path.as_str()):
        return Result[IdempotencyStore, errors.RuntimeError].success(value = IdempotencyStore.create())
    var content = fs.read_text(path.as_str()) else as failure:
        failure.release()
        return doc_util.fail[IdempotencyStore]("BOBA_IO", "cannot read idempotency store")
    defer: content.release()
    var parsed = json.parse_json(content.as_str()) else as failure:
        return Result[IdempotencyStore, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    let keys = array[str, 2]("format", "entries")
    match doc_util.check_allowed_keys(ptr_of(parsed), keys.as_span(), "idempotency store"):
        Option.some as issue:
            return Result[IdempotencyStore, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var store = IdempotencyStore.create()
    var completed = false
    defer:
        if not completed:
            store.release()
    let entries_field = unsafe: read(ptr_of(parsed)).get_array("entries") else:
        return doc_util.fail[IdempotencyStore]("BOBA_DOCUMENT_FIELD", "idempotency store requires entries array")
    var entries = entries_field
    var index: ptr_uint = 0
    while index < unsafe: read(entries).array_len():
        let item = unsafe: read(entries).array_get(index) else:
            break
        let ekeys = array[str, 3]("scope", "request_hash", "response")
        match doc_util.check_allowed_keys(item, ekeys.as_span(), "idempotency entry"):
            Option.some as issue:
                return Result[IdempotencyStore, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        let response_ptr = unsafe: read(item).get("response") else:
            return doc_util.fail[IdempotencyStore]("BOBA_DOCUMENT_FIELD", "idempotency entry requires response")
        store.entries.push(IdempotencyEntry(
            scope = try doc_util.req_string(item, "scope", "idempotency entry"),
            request_hash = try doc_util.req_string(item, "request_hash", "idempotency entry"),
            response = unsafe: read(response_ptr).clone(),
        ))
        index += 1
    completed = true
    return Result[IdempotencyStore, errors.RuntimeError].success(value = store)


public function save_idempotency(root: str, store: IdempotencyStore) -> Result[bool, errors.RuntimeError]:
    let ensure = try ensure_boba_dir(root)
    let _ = ensure
    var path = boba_file_path(root, "idempotency.json")
    defer: path.release()
    var root_obj = json.make_object()
    defer: root_obj.release()
    root_obj.set_string("format", store.format.as_str())
    var entries = json.make_array()
    var index: ptr_uint = 0
    while index < store.entries.len():
        let item = store.entries.get(index) else:
            break
        let entry = unsafe: read(item)
        var obj = json.make_object()
        obj.set_string("scope", entry.scope.as_str())
        obj.set_string("request_hash", entry.request_hash.as_str())
        obj.set("response", entry.response.clone())
        entries.push(obj)
        index += 1
    root_obj.set("entries", entries)
    var rendered = json.render_json_pretty(root_obj)
    defer: rendered.release()
    rendered.push_byte(10)
    let injected = io_util.fail_if_injected("idempotency_publish", path.as_str()) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    let _ = injected
    return normalize_atomic_result(io_util.write_text_atomic_with_sync_point(path.as_str(), rendered.as_str(), "idempotency_sync"))
