## Durable multi-document transaction journal, staging, roll-forward recovery
## and replayable request receipts. Process-crash guarantees are documented in
## docs/transactions.md; unmanaged external readers are not synchronized.

import std.env as env_mod
import std.fmt as fmt_mod
import std.fs as fs
import std.libc as libc
import std.path as path_ops
import std.string as string
import std.vec as vec

import boba.dev.changeset as changeset
import boba.dev.doc_util as doc_util
import boba.dev.io_util as io_util
import boba.dev.project as project_mod
import boba.dev.state as state_mod
import boba.dev.sys as sys_mod
import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.schema as schema_mod


public const JOURNAL_FORMAT: str = "boba.transaction.v1"
public const RECEIPTS_FORMAT: str = "boba.receipts.v1"


public struct JournalEntry:
    index: long
    path: string.String
    doc_kind: string.String
    stable_id: string.String
    exists_before: bool
    exists_after: bool
    before_hash: string.String
    after_hash: string.String
    stage_before: string.String
    stage_after: string.String


public struct JournalReceipt:
    scope: string.String
    transaction_id: string.String
    kind: string.String
    request_hash: string.String
    response: json.JsonValue


public struct ReceiptStore:
    format: string.String
    entries: vec.Vec[JournalReceipt]


struct LoadedJournal:
    transaction_id: string.String
    kind: string.String
    old_revision: string.String
    new_revision: string.String
    decision: bool
    draft_id: string.String
    receipt_scope: string.String
    request_hash: string.String
    response: json.JsonValue
    new_state: state_mod.ProjectState
    entries: vec.Vec[JournalEntry]


extending JournalEntry:
    public editable function release() -> void:
        this.path.release()
        this.doc_kind.release()
        this.stable_id.release()
        this.before_hash.release()
        this.after_hash.release()
        this.stage_before.release()
        this.stage_after.release()


extending JournalReceipt:
    public editable function release() -> void:
        this.scope.release()
        this.transaction_id.release()
        this.kind.release()
        this.request_hash.release()
        this.response.release()


extending LoadedJournal:
    public editable function release() -> void:
        this.transaction_id.release()
        this.kind.release()
        this.old_revision.release()
        this.new_revision.release()
        this.draft_id.release()
        this.receipt_scope.release()
        this.request_hash.release()
        this.response.release()
        this.new_state.release()
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                break
            unsafe: read(item).release()
            index += 1
        this.entries.release()


extending ReceiptStore:
    public static function create() -> ReceiptStore:
        return ReceiptStore(
            format = string.String.from_str(RECEIPTS_FORMAT),
            entries = vec.Vec[JournalReceipt].create(),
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

    public function find(scope: str) -> ptr[JournalReceipt]?:
        var index: ptr_uint = 0
        while index < this.entries.len():
            let item = this.entries.get(index) else:
                return null
            if unsafe: read(item).scope.as_str().equal(scope):
                return item
            index += 1
        return null


function txn_dir(root: str) -> string.String:
    var result = string.String.create()
    result.append(root)
    if result.len() > 0 and result.as_str().byte_at(result.len() - 1) != 47:
        result.push_byte(47)
    result.append(".boba/txn")
    return result


public function manifest_path(root: str) -> string.String:
    var dir = txn_dir(root)
    dir.push_byte(47)
    dir.append("manifest.json")
    return dir


function receipts_path(root: str) -> string.String:
    var dir = txn_dir(root)
    dir.push_byte(47)
    dir.append("receipts.json")
    return dir


public function journal_pending(root: str) -> bool:
    var path = manifest_path(root)
    defer: path.release()
    return fs.exists(path.as_str())


function release_journal_entries(items: ref[vec.Vec[JournalEntry]]) -> void:
    var index: ptr_uint = 0
    while index < items.len():
        let item = items.get(index) else:
            break
        unsafe: read(item).release()
        index += 1
    items.release()


public function test_point(point: str, crash_code: int) -> void:
    match env_mod.get("BOBA_TEST_BARRIER_POINT"):
        Option.some as configured:
            if configured.value.equal(point):
                match env_mod.get("BOBA_TEST_BARRIER_DIR"):
                    Option.some as dir_opt:
                        var ready = string.String.create()
                        defer: ready.release()
                        ready.append(dir_opt.value)
                        ready.push_byte(47)
                        ready.append("ready-")
                        ready.append(point)
                        let _written = io_util.write_text_durable(ready.as_str(), "ready\n")
                        var release_file = string.String.create()
                        defer: release_file.release()
                        release_file.append(dir_opt.value)
                        release_file.push_byte(47)
                        release_file.append("release-")
                        release_file.append(point)
                        while not fs.exists(release_file.as_str()):
                            let _ = sys_mod.usleep(5000u)
                    Option.none:
                        pass
        Option.none:
            pass
    match env_mod.get("BOBA_TEST_CRASH_POINT"):
        Option.some as crash_opt:
            if crash_opt.value.equal(point):
                libc.exit_process(crash_code)
        Option.none:
            pass


function point_with_index(prefix: str, index: long) -> string.String:
    var result = string.String.create()
    result.append(prefix)
    fmt_mod.append_long(ref_of(result), index)
    return result


public function load_receipts(root: str) -> Result[ReceiptStore, errors.RuntimeError]:
    var path = receipts_path(root)
    defer: path.release()
    if not fs.exists(path.as_str()):
        return Result[ReceiptStore, errors.RuntimeError].success(value = ReceiptStore.create())
    var content = fs.read_text(path.as_str()) else as failure:
        failure.release()
        return doc_util.fail[ReceiptStore]("BOBA_IO", "cannot read transaction receipts")
    defer: content.release()
    var parsed = json.parse_json(content.as_str()) else as failure:
        return Result[ReceiptStore, errors.RuntimeError].failure(error = errors.RuntimeError(
            code = failure.code,
            message = failure.message,
        ))
    defer: parsed.release()
    let keys = array[str, 2]("format", "entries")
    match doc_util.check_allowed_keys(ptr_of(parsed), keys.as_span(), "receipts"):
        Option.some as issue:
            return Result[ReceiptStore, errors.RuntimeError].failure(error = issue.value)
        Option.none:
            pass
    var format_value = try doc_util.req_string(ptr_of(parsed), "format", "receipts")
    if not format_value.as_str().equal(RECEIPTS_FORMAT):
        format_value.release()
        return doc_util.fail[ReceiptStore]("BOBA_FORMAT_VERSION", "unsupported receipts format")
    format_value.release()
    var store = ReceiptStore.create()
    var completed = false
    defer:
        if not completed:
            store.release()
    let entries_opt = unsafe: read(ptr_of(parsed)).get_array("entries") else:
        return doc_util.fail[ReceiptStore]("BOBA_DOCUMENT_FIELD", "receipts requires entries array")
    var entries = entries_opt
    var index: ptr_uint = 0
    while index < unsafe: read(entries).array_len():
        let item = unsafe: read(entries).array_get(index) else:
            break
        let ekeys = array[str, 5]("scope", "transaction_id", "kind", "request_hash", "response")
        match doc_util.check_allowed_keys(item, ekeys.as_span(), "receipt entry"):
            Option.some as issue:
                return Result[ReceiptStore, errors.RuntimeError].failure(error = issue.value)
            Option.none:
                pass
        let resp_ptr = unsafe: read(item).get("response") else:
            return doc_util.fail[ReceiptStore]("BOBA_DOCUMENT_FIELD", "receipt requires response")
        store.entries.push(JournalReceipt(
            scope = try doc_util.req_string(item, "scope", "receipt"),
            transaction_id = try doc_util.req_string(item, "transaction_id", "receipt"),
            kind = try doc_util.req_string(item, "kind", "receipt"),
            request_hash = try doc_util.req_string(item, "request_hash", "receipt"),
            response = unsafe: read(resp_ptr).clone(),
        ))
        index += 1
    completed = true
    return Result[ReceiptStore, errors.RuntimeError].success(value = store)


public function save_receipts(root: str, store: ReceiptStore) -> Result[bool, errors.RuntimeError]:
    let dir = try state_mod.ensure_boba_dir(root)
    let _ = dir
    var tdir = txn_dir(root)
    defer: tdir.release()
    match fs.create_directories(tdir.as_str()):
        Result.failure as failure:
            failure.error.release()
            return doc_util.fail[bool]("BOBA_IO", "cannot create transaction directory")
        Result.success:
            pass
    var path = receipts_path(root)
    defer: path.release()
    var root_obj = json.make_object()
    defer: root_obj.release()
    root_obj.set_string("format", store.format.as_str())
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < store.entries.len():
        let ep = store.entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        var obj = json.make_object()
        obj.set_string("scope", entry.scope.as_str())
        obj.set_string("transaction_id", entry.transaction_id.as_str())
        obj.set_string("kind", entry.kind.as_str())
        obj.set_string("request_hash", entry.request_hash.as_str())
        obj.set("response", entry.response.clone())
        arr.push(obj)
        index += 1
    root_obj.set("entries", arr)
    var rendered = json.render_json_pretty(root_obj)
    defer: rendered.release()
    rendered.push_byte(10)
    return io_util.write_text_atomic(path.as_str(), rendered.as_str())


public function save_receipt(
    root: str,
    scope: str,
    transaction_id: str,
    kind: str,
    request_hash: str,
    response: json.JsonValue,
) -> Result[bool, errors.RuntimeError]:
    var existing = load_receipts(root) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    if existing.find(scope) != null:
        existing.release()
        return Result[bool, errors.RuntimeError].success(value = true)
    existing.entries.push(JournalReceipt(
        scope = string.String.from_str(scope),
        transaction_id = string.String.from_str(transaction_id),
        kind = string.String.from_str(kind),
        request_hash = string.String.from_str(request_hash),
        response = response.clone(),
    ))
    var saved = save_receipts(root, existing) else as failure:
        existing.release()
        return Result[bool, errors.RuntimeError].failure(error = failure)
    existing.release()
    return Result[bool, errors.RuntimeError].success(value = saved)


function entry_to_json(entry: JournalEntry) -> json.JsonValue:
    var obj = json.make_object()
    obj.set_int("index", entry.index)
    obj.set_string("path", entry.path.as_str())
    obj.set_string("kind", entry.doc_kind.as_str())
    obj.set_string("stable_id", entry.stable_id.as_str())
    obj.set_bool("exists_before", entry.exists_before)
    obj.set_bool("exists_after", entry.exists_after)
    obj.set_string("before_hash", entry.before_hash.as_str())
    obj.set_string("after_hash", entry.after_hash.as_str())
    obj.set_string("stage_before", entry.stage_before.as_str())
    obj.set_string("stage_after", entry.stage_after.as_str())
    return obj


function parse_allow_empty_string(
    obj: ptr[json.JsonValue],
    key: str,
    context: str,
) -> Result[string.String, errors.RuntimeError]:
    let field = unsafe: read(obj).get(key) else:
        return doc_util.fail[string.String]("BOBA_DOCUMENT_FIELD", context)
    match unsafe: read(field).as_string():
        Option.some as parsed:
            return Result[string.String, errors.RuntimeError].success(value = string.String.from_str(parsed.value))
        Option.none:
            return doc_util.fail[string.String]("BOBA_DOCUMENT_TYPE", context)


function load_journal(
    project: ref[project_mod.Project],
) -> Result[LoadedJournal, errors.RuntimeError]:
    var mpath = manifest_path(project.root.as_str())
    defer: mpath.release()
    var content = fs.read_text(mpath.as_str()) else as failure:
        failure.release()
        return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "cannot read transaction manifest; preserve .boba/txn and inspect recovery")
    defer: content.release()
    var parsed = json.parse_json(content.as_str()) else as failure:
        return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "transaction manifest is malformed; preserve .boba/txn and inspect recovery")
    defer: parsed.release()
    let keys = array[str, 12](
        "format", "transaction_id", "kind", "old_revision", "new_revision",
        "decision", "draft_id", "receipt_scope", "request_hash", "response",
        "new_state", "entries",
    )
    match doc_util.check_allowed_keys(ptr_of(parsed), keys.as_span(), "transaction manifest"):
        Option.some as issue:
            var err = issue.value
            var detail = string.String.from_str(err.message.as_str())
            err.release()
            return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", detail.as_str())
        Option.none:
            pass
    var format_value = try parse_allow_empty_string(ptr_of(parsed), "format", "manifest format")
    defer: format_value.release()
    if not format_value.as_str().equal(JOURNAL_FORMAT):
        return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "unsupported transaction manifest format; preserve .boba/txn")
    let decision_opt = unsafe: read(ptr_of(parsed)).get_bool("decision")
    var decision = false
    match decision_opt:
        Option.some as dv:
            decision = dv.value
        Option.none:
            return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "transaction manifest decision is missing or invalid")
    let new_state_ptr = unsafe: read(ptr_of(parsed)).get_object("new_state") else:
        return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "transaction manifest requires new_state")
    var new_state = state_mod.parse_state_value(new_state_ptr, ptr_of(project.schema)) else as failure:
        return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "transaction manifest new_state is invalid; preserve journal")
    let response_ptr = unsafe: read(ptr_of(parsed)).get("response") else:
        new_state.release()
        return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "transaction manifest requires response")
    var journal = LoadedJournal(
        transaction_id = try parse_allow_empty_string(ptr_of(parsed), "transaction_id", "manifest transaction_id"),
        kind = try parse_allow_empty_string(ptr_of(parsed), "kind", "manifest kind"),
        old_revision = try parse_allow_empty_string(ptr_of(parsed), "old_revision", "manifest old_revision"),
        new_revision = try parse_allow_empty_string(ptr_of(parsed), "new_revision", "manifest new_revision"),
        decision = decision,
        draft_id = try parse_allow_empty_string(ptr_of(parsed), "draft_id", "manifest draft_id"),
        receipt_scope = try parse_allow_empty_string(ptr_of(parsed), "receipt_scope", "manifest receipt_scope"),
        request_hash = try parse_allow_empty_string(ptr_of(parsed), "request_hash", "manifest request_hash"),
        response = unsafe: read(response_ptr).clone(),
        new_state = new_state,
        entries = vec.Vec[JournalEntry].create(),
    )
    var completed = false
    defer:
        if not completed:
            journal.release()
    let entries_opt = unsafe: read(ptr_of(parsed)).get_array("entries") else:
        return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "transaction manifest requires entries array")
    var entries_arr = entries_opt
    var index: ptr_uint = 0
    while index < unsafe: read(entries_arr).array_len():
        let item = unsafe: read(entries_arr).array_get(index) else:
            break
        let ekeys = array[str, 10](
            "index", "path", "kind", "stable_id", "exists_before", "exists_after",
            "before_hash", "after_hash", "stage_before", "stage_after",
        )
        match doc_util.check_allowed_keys(item, ekeys.as_span(), "manifest entry"):
            Option.some as issue:
                var err = issue.value
                var detail = string.String.from_str(err.message.as_str())
                err.release()
                return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", detail.as_str())
            Option.none:
                pass
        var exists_before = false
        match unsafe: read(item).get_bool("exists_before"):
            Option.some as eb:
                exists_before = eb.value
            Option.none:
                return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "manifest entry exists_before invalid")
        var exists_after = false
        match unsafe: read(item).get_bool("exists_after"):
            Option.some as ea:
                exists_after = ea.value
            Option.none:
                return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "manifest entry exists_after invalid")
        var eindex: long = 0
        match unsafe: read(item).get_int("index"):
            Option.some as iv:
                eindex = iv.value
            Option.none:
                return doc_util.fail[LoadedJournal]("BOBA_RECOVERY_CONFLICT", "manifest entry index invalid")
        journal.entries.push(JournalEntry(
            index = eindex,
            path = try parse_allow_empty_string(item, "path", "entry path"),
            doc_kind = try parse_allow_empty_string(item, "kind", "entry kind"),
            stable_id = try parse_allow_empty_string(item, "stable_id", "entry stable_id"),
            exists_before = exists_before,
            exists_after = exists_after,
            before_hash = try parse_allow_empty_string(item, "before_hash", "entry before_hash"),
            after_hash = try parse_allow_empty_string(item, "after_hash", "entry after_hash"),
            stage_before = try parse_allow_empty_string(item, "stage_before", "entry stage_before"),
            stage_after = try parse_allow_empty_string(item, "stage_after", "entry stage_after"),
        ))
        index += 1
    completed = true
    return Result[LoadedJournal, errors.RuntimeError].success(value = journal)


function journal_to_json(
    transaction_id: str,
    kind: str,
    old_revision: str,
    new_revision: str,
    decision: bool,
    draft_id: str,
    receipt_scope: str,
    request_hash: str,
    response: json.JsonValue,
    new_state: state_mod.ProjectState,
    entries: vec.Vec[JournalEntry],
) -> json.JsonValue:
    var root = json.make_object()
    root.set_string("format", JOURNAL_FORMAT)
    root.set_string("transaction_id", transaction_id)
    root.set_string("kind", kind)
    root.set_string("old_revision", old_revision)
    root.set_string("new_revision", new_revision)
    root.set_bool("decision", decision)
    root.set_string("draft_id", draft_id)
    root.set_string("receipt_scope", receipt_scope)
    root.set_string("request_hash", request_hash)
    root.set("response", response.clone())
    root.set("new_state", state_mod.state_json(new_state))
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        arr.push(entry_to_json(unsafe: read(ep)))
        index += 1
    root.set("entries", arr)
    return root


function join_root(root: str, relative: str) -> string.String:
    var result = string.String.create()
    result.append(root)
    if result.len() > 0 and result.as_str().byte_at(result.len() - 1) != 47:
        result.push_byte(47)
    result.append(relative)
    return result


public function validate_destination_path(
    project: ref[project_mod.Project],
    rel_path: str,
    doc_kind: str,
) -> Result[bool, errors.RuntimeError]:
    var safe = project_mod.sanitize_relative_path(rel_path) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: safe.release()
    let required_suffix = if doc_kind.equal("scene"): ".scene.json" else: ".resource.json"
    if not safe.as_str().ends_with(required_suffix):
        return doc_util.fail[bool]("BOBA_DOCUMENT_FIELD", "destination suffix does not match document kind")
    var matched_root = string.String.create()
    defer: matched_root.release()
    var root_index: ptr_uint = 0
    while root_index < project.content_roots.len():
        let rp = project.content_roots.get(root_index) else:
            break
        let content_root = unsafe: read(rp).as_str()
        if safe.as_str().len > content_root.len and safe.as_str().starts_with(content_root) and safe.as_str().byte_at(content_root.len) == 47:
            matched_root.append(content_root)
            break
        root_index += 1
    if matched_root.len == 0:
        return doc_util.fail[bool]("BOBA_PATH", "destination must be under a declared content root")
    if safe.as_str().starts_with(".boba/") or safe.as_str().starts_with(".git/"):
        return doc_util.fail[bool]("BOBA_PATH", "destination is reserved for engine or control data")
    var joined = try project_mod.resolve_output_path(project.root.as_str(), safe.as_str())
    defer: joined.release()
    var content_root_abs = join_root(project.root.as_str(), matched_root.as_str())
    defer: content_root_abs.release()
    var canonical_root = fs.canonicalize(content_root_abs.as_str()) else as failure:
        failure.release()
        return doc_util.fail[bool]("BOBA_PATH", "declared content root cannot be resolved")
    defer: canonical_root.release()
    var probe = string.String.from_str(joined.as_str())
    defer: probe.release()
    var depth: ptr_uint = 0
    while probe.len > 0 and not fs.exists(probe.as_str()) and depth < 64:
        let parent_dir = path_ops.dirname(probe.as_str())
        if parent_dir.equal(probe.as_str()) or parent_dir.len == 0:
            break
        probe.assign(parent_dir)
        depth += 1
    if probe.len == 0 or not fs.exists(probe.as_str()):
        return doc_util.fail[bool]("BOBA_PATH", "destination ancestor cannot be resolved")
    var canonical_probe = fs.canonicalize(probe.as_str()) else as failure:
        failure.release()
        return doc_util.fail[bool]("BOBA_PATH", "destination ancestor cannot be canonicalized")
    defer: canonical_probe.release()
    if not project_mod.path_within_root(canonical_root.as_str(), canonical_probe.as_str()):
        return doc_util.fail[bool]("BOBA_PATH", "destination resolves outside declared content root")
    if fs.is_directory(joined.as_str()):
        return doc_util.fail[bool]("BOBA_CONFLICT", "destination is an existing directory")
    return Result[bool, errors.RuntimeError].success(value = true)


function current_file_hash(abs_path: str) -> Result[string.String, errors.RuntimeError]:
    return io_util.sha256_file(abs_path)


function recovery_required_preserve(message: str) -> errors.RuntimeError:
    var msg = string.String.create()
    msg.append("publication or recovery incomplete after durable decision; journal preserved: ")
    msg.append(message)
    return errors.RuntimeError(
        code = string.String.from_str("BOBA_RECOVERY_REQUIRED"),
        message = msg,
    )


function publish_entries(
    project: ref[project_mod.Project],
    entries: vec.Vec[JournalEntry],
    point_prefix: str,
    crash_code_base: int,
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        let art = try validate_destination_path(ref_of(project), entry.path.as_str(), entry.doc_kind.as_str())
        let _ = art
        var target_abs = try project_mod.resolve_output_path(project.root.as_str(), entry.path.as_str())
        defer: target_abs.release()
        let exists_now = fs.exists(target_abs.as_str())
        if entry.exists_after:
            if exists_now:
                var now_hash = try current_file_hash(target_abs.as_str())
                defer: now_hash.release()
                if now_hash.as_str().equal(entry.after_hash.as_str()):
                    var p = point_with_index(point_prefix, entry.index)
                    defer: p.release()
                    test_point(p.as_str(), crash_code_base + int<-entry.index)
                    index += 1
                    continue
                if not entry.exists_before or not now_hash.as_str().equal(entry.before_hash.as_str()):
                    var msg = string.String.create()
                    msg.append("recovery conflict at '")
                    msg.append(entry.path.as_str())
                    msg.append("': content matches neither expected old nor new state; preserve journal and inspect file")
                    return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", msg.as_str())
            else:
                if entry.exists_before:
                    var msg = string.String.create()
                    msg.append("recovery conflict at '")
                    msg.append(entry.path.as_str())
                    msg.append("': expected existing file is missing; preserve journal and inspect file")
                    return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", msg.as_str())
            var stage_abs = join_root(project.root.as_str(), entry.stage_after.as_str())
            defer: stage_abs.release()
            if not fs.exists(stage_abs.as_str()):
                var msg = string.String.create()
                msg.append("staged payload missing for '")
                msg.append(entry.path.as_str())
                msg.append("'; preserve journal and inspect recovery")
                return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", msg.as_str())
            var staged_hash = try current_file_hash(stage_abs.as_str())
            defer: staged_hash.release()
            if not staged_hash.as_str().equal(entry.after_hash.as_str()):
                var msg = string.String.create()
                msg.append("staged payload hash mismatch for '")
                msg.append(entry.path.as_str())
                msg.append("'; preserve journal and inspect recovery")
                return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", msg.as_str())
            let parent = path_ops.dirname(target_abs.as_str())
            if parent.len > 0:
                match fs.create_directories(parent):
                    Result.failure as failure:
                        var recovery_err = recovery_required_preserve(failure.error.message.as_str())
                        failure.error.release()
                        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                    Result.success:
                        pass
            match fs.rename(stage_abs.as_str(), target_abs.as_str()):
                Result.failure as failure:
                    var recovery_err = recovery_required_preserve(failure.error.message.as_str())
                    failure.error.release()
                    return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                Result.success:
                    pass
            io_util.flush_directory(parent)
        else:
            if exists_now:
                var now_hash = try current_file_hash(target_abs.as_str())
                defer: now_hash.release()
                if not entry.exists_before or not now_hash.as_str().equal(entry.before_hash.as_str()):
                    var msg = string.String.create()
                    msg.append("recovery conflict removing '")
                    msg.append(entry.path.as_str())
                    msg.append("': unexpected content; preserve journal and inspect file")
                    return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", msg.as_str())
                match fs.remove(target_abs.as_str()):
                    Result.failure as failure:
                        var recovery_err = recovery_required_preserve(failure.error.message.as_str())
                        failure.error.release()
                        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                    Result.success:
                        pass
                io_util.flush_directory(path_ops.dirname(target_abs.as_str()))
        var p = point_with_index(point_prefix, entry.index)
        defer: p.release()
        test_point(p.as_str(), crash_code_base + int<-entry.index)
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function verify_destinations(
    project: ref[project_mod.Project],
    entries: vec.Vec[JournalEntry],
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        let art = try validate_destination_path(ref_of(project), entry.path.as_str(), entry.doc_kind.as_str())
        let _ = art
        var target_abs = try project_mod.resolve_output_path(project.root.as_str(), entry.path.as_str())
        defer: target_abs.release()
        let exists_now = fs.exists(target_abs.as_str())
        if entry.exists_before:
            if not exists_now:
                var msg = string.String.create()
                msg.append("expected existing destination '")
                msg.append(entry.path.as_str())
                msg.append("' is missing")
                return doc_util.fail[bool]("BOBA_CONFLICT", msg.as_str())
            var now_hash = try current_file_hash(target_abs.as_str())
            defer: now_hash.release()
            if not now_hash.as_str().equal(entry.before_hash.as_str()):
                var msg = string.String.create()
                msg.append("destination '")
                msg.append(entry.path.as_str())
                msg.append("' changed outside the draft")
                return doc_util.fail[bool]("BOBA_CONFLICT", msg.as_str())
        else:
            if exists_now:
                var msg = string.String.create()
                msg.append("new destination '")
                msg.append(entry.path.as_str())
                msg.append("' already exists")
                return doc_util.fail[bool]("BOBA_CONFLICT", msg.as_str())
        # Reject duplicate destinations in one transaction.
        var other: ptr_uint = index + 1
        while other < entries.len():
            let op = entries.get(other) else:
                break
            if unsafe: read(op).path.as_str().equal(entry.path.as_str()):
                return doc_util.fail[bool]("BOBA_CONFLICT", "duplicate destination path in transaction")
            other += 1
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function remove_draft_locked(
    project: ref[project_mod.Project],
    draft_id: str,
) -> Result[bool, errors.RuntimeError]:
    if draft_id.len == 0:
        return Result[bool, errors.RuntimeError].success(value = true)
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: drafts.release()
    match drafts.find_draft(draft_id):
        Option.some as idx:
            let removed = drafts.drafts.remove(idx.value)
            match removed:
                Option.some as payload:
                    var owned = payload.value
                    owned.release()
                Option.none:
                    pass
            return state_mod.save_drafts(project.root.as_str(), drafts)
        Option.none:
            return Result[bool, errors.RuntimeError].success(value = true)


function remove_file_if_exists(abs_path: str) -> void:
    if fs.exists(abs_path):
        match fs.remove(abs_path):
            Result.failure as failure:
                failure.error.release()
            Result.success:
                pass


function drop_runtime_error(err: errors.RuntimeError) -> void:
    var owned = err
    owned.release()


function cleanup_manifest_artifacts(project: ref[project_mod.Project]) -> void:
    var journal = load_journal(ref_of(project)) else as failure:
        drop_runtime_error(failure)
        return
    defer: journal.release()
    var index: ptr_uint = 0
    while index < journal.entries.len():
        let ep = journal.entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        if entry.stage_before.len > 0:
            var sp = join_root(project.root.as_str(), entry.stage_before.as_str())
            remove_file_if_exists(sp.as_str())
            sp.release()
        if entry.stage_after.len > 0:
            var sa = join_root(project.root.as_str(), entry.stage_after.as_str())
            remove_file_if_exists(sa.as_str())
            sa.release()
        index += 1


function cleanup_predecision_stage(
    project: ref[project_mod.Project],
    entries: vec.Vec[JournalEntry],
    transaction_id: str,
) -> void:
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        if entry.stage_before.len > 0:
            var sp = join_root(project.root.as_str(), entry.stage_before.as_str())
            remove_file_if_exists(sp.as_str())
            sp.release()
        if entry.stage_after.len > 0:
            var sa = join_root(project.root.as_str(), entry.stage_after.as_str())
            remove_file_if_exists(sa.as_str())
            sa.release()
        index += 1
    var mpath = manifest_path(project.root.as_str())
    remove_file_if_exists(mpath.as_str())
    mpath.release()
    var stage_root = txn_dir(project.root.as_str())
    defer: stage_root.release()
    stage_root.push_byte(47)
    stage_root.append("stage/")
    stage_root.append(transaction_id)
    if fs.is_directory(stage_root.as_str()):
        let _removed = fs.remove(stage_root.as_str())


function cleanup_txn(project: ref[project_mod.Project], transaction_id: str) -> Result[bool, errors.RuntimeError]:
    # Remove only transaction-owned staging files and manifest; receipts remain.
    var mpath = manifest_path(project.root.as_str())
    defer: mpath.release()
    var removed_any = false
    if fs.exists(mpath.as_str()):
        cleanup_manifest_artifacts(ref_of(project))
        remove_file_if_exists(mpath.as_str())
        removed_any = true
    var stage_root = txn_dir(project.root.as_str())
    defer: stage_root.release()
    stage_root.push_byte(47)
    stage_root.append("stage/")
    stage_root.append(transaction_id)
    if fs.is_directory(stage_root.as_str()):
        match fs.list_entries(stage_root.as_str()):
            Result.success as entries_payload:
                var entries = entries_payload.value
                defer: entries.release()
                var index: ptr_uint = 0
                while index < entries.len():
                    let name_opt = entries.get(index)
                    match name_opt:
                        Option.some as name_payload:
                            var item_path = join_root(stage_root.as_str(), name_payload.value)
                            remove_file_if_exists(item_path.as_str())
                            item_path.release()
                        Option.none:
                            break
                    index += 1
            Result.failure as failure:
                failure.error.release()
        let _removed_dir = fs.remove(stage_root.as_str())
    return Result[bool, errors.RuntimeError].success(value = removed_any)


public function stage_and_publish(
    project: ref[project_mod.Project],
    kind: str,
    old_revision: str,
    new_state: state_mod.ProjectState,
    entries_arg: vec.Vec[changeset.ChangeEntry],
    draft_id: str,
    transaction_id: str,
    receipt_scope: str,
    request_hash: str,
    receipt_response: json.JsonValue,
) -> Result[bool, errors.RuntimeError]:
    var entries = vec.Vec[JournalEntry].create()
    var completed = false
    var decision_durable = false
    defer:
        if not completed:
            release_journal_entries(ref_of(entries))
        if not decision_durable:
            cleanup_predecision_stage(ref_of(project), entries, transaction_id)
    var tdir = txn_dir(project.root.as_str())
    defer: tdir.release()
    var stage_dir_rel = string.String.create()
    defer: stage_dir_rel.release()
    stage_dir_rel.append(".boba/txn/stage/")
    stage_dir_rel.append(transaction_id)
    var stage_dir = join_root(project.root.as_str(), stage_dir_rel.as_str())
    defer: stage_dir.release()
    var index: ptr_uint = 0
    while index < entries_arg.len():
        let ep = entries_arg.get(index) else:
            break
        let ce = unsafe: read(ep)
        var stage_before = string.String.create()
        var stage_after = string.String.create()
        stage_before.append(stage_dir_rel.as_str())
        stage_before.push_byte(47)
        stage_before.append("b")
        fmt_mod.append_ptr_uint(ref_of(stage_before), index)
        stage_before.append(".bin")
        stage_after.append(stage_dir_rel.as_str())
        stage_after.push_byte(47)
        stage_after.append("a")
        fmt_mod.append_ptr_uint(ref_of(stage_after), index)
        stage_after.append(".bin")
        entries.push(JournalEntry(
            index = long<-index,
            path = string.String.from_str(ce.path.as_str()),
            doc_kind = string.String.from_str(ce.doc_kind.as_str()),
            stable_id = string.String.from_str(ce.stable_id.as_str()),
            exists_before = ce.exists_before,
            exists_after = ce.exists_after,
            before_hash = string.String.from_str(ce.before_hash.as_str()),
            after_hash = string.String.from_str(ce.after_hash.as_str()),
            stage_before = stage_before,
            stage_after = stage_after,
        ))
        index += 1
    var precheck = verify_destinations(ref_of(project), entries) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    let _ = precheck
    match fs.create_directories(stage_dir.as_str()):
        Result.failure as failure:
            failure.error.release()
            return doc_util.fail[bool]("BOBA_IO", "cannot create staging directory")
        Result.success:
            pass
    index = 0
    while index < entries_arg.len():
        let ep = entries_arg.get(index) else:
            break
        let ce = unsafe: read(ep)
        let jp = entries.get(index) else:
            return doc_util.fail[bool]("BOBA_INTERNAL", "journal entry missing")
        let je = unsafe: read(jp)
        if ce.exists_before:
            var stage_before_abs = join_root(project.root.as_str(), je.stage_before.as_str())
            var write_before = io_util.write_text_durable(stage_before_abs.as_str(), ce.before_text.as_str())
            stage_before_abs.release()
            match write_before:
                Result.failure as failure:
                    return Result[bool, errors.RuntimeError].failure(error = failure.error)
                Result.success:
                    pass
            var stage_before_hash_abs = join_root(project.root.as_str(), je.stage_before.as_str())
            var before_res = io_util.sha256_file(stage_before_hash_abs.as_str())
            stage_before_hash_abs.release()
            match before_res:
                Result.success as hp:
                    if not hp.value.as_str().equal(je.before_hash.as_str()):
                        hp.value.release()
                        return doc_util.fail[bool]("BOBA_IO", "staged original content hash mismatch")
                    hp.value.release()
                Result.failure as failure:
                    return Result[bool, errors.RuntimeError].failure(error = failure.error)
        if ce.exists_after:
            var stage_after_abs = join_root(project.root.as_str(), je.stage_after.as_str())
            var write_after = io_util.write_text_durable(stage_after_abs.as_str(), ce.after_text.as_str())
            stage_after_abs.release()
            match write_after:
                Result.failure as failure:
                    return Result[bool, errors.RuntimeError].failure(error = failure.error)
                Result.success:
                    pass
            var stage_after_hash_abs = join_root(project.root.as_str(), je.stage_after.as_str())
            var after_res = io_util.sha256_file(stage_after_hash_abs.as_str())
            stage_after_hash_abs.release()
            match after_res:
                Result.success as hp:
                    if not hp.value.as_str().equal(je.after_hash.as_str()):
                        hp.value.release()
                        return doc_util.fail[bool]("BOBA_IO", "staged payload hash mismatch")
                    hp.value.release()
                Result.failure as failure:
                    return Result[bool, errors.RuntimeError].failure(error = failure.error)
        index += 1
    io_util.flush_directory(stage_dir.as_str())
    var new_revision = string.String.from_str(new_state.revision.as_str())
    defer: new_revision.release()
    var stage_manifest = journal_to_json(
        transaction_id, kind, old_revision, new_revision.as_str(), false,
        draft_id, receipt_scope, request_hash, receipt_response, new_state, entries,
    )
    defer: stage_manifest.release()
    var mpath = manifest_path(project.root.as_str())
    defer: mpath.release()
    var rendered_stage = json.render_json_pretty(stage_manifest)
    defer: rendered_stage.release()
    rendered_stage.push_byte(10)
    match io_util.write_text_atomic(mpath.as_str(), rendered_stage.as_str()):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    test_point("txn_after_staging", 90)
    # Explicit durable commit decision: atomic rewrite with decision true.
    stage_manifest.set_bool("decision", true)
    var rendered_decision = json.render_json_pretty(stage_manifest)
    defer: rendered_decision.release()
    rendered_decision.push_byte(10)
    match io_util.write_text_atomic(mpath.as_str(), rendered_decision.as_str()):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    io_util.flush_directory(tdir.as_str())
    decision_durable = true
    test_point("txn_after_decision", 91)
    let published = try publish_entries(ref_of(project), entries, "txn_after_publish_", 92)
    let _ = published
    var state_saved_res = state_mod.save_state(project.root.as_str(), new_state)
    match state_saved_res:
        Result.success:
            pass
        Result.failure as failure:
            var recovery_err = recovery_required_preserve(failure.error.message.as_str())
            failure.error.release()
            return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    test_point("txn_after_state_save", 140)
    if draft_id.len > 0:
        var removed_res = remove_draft_locked(ref_of(project), draft_id)
        match removed_res:
            Result.success:
                pass
            Result.failure as failure:
                var recovery_err = recovery_required_preserve(failure.error.message.as_str())
                failure.error.release()
                return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    test_point("txn_after_draft_remove", 141)
    var receipt_res = save_receipt(
        project.root.as_str(), receipt_scope, transaction_id, kind, request_hash, receipt_response,
    )
    match receipt_res:
        Result.success:
            pass
        Result.failure as failure:
            var recovery_err = recovery_required_preserve(failure.error.message.as_str())
            failure.error.release()
            return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    test_point("txn_after_receipt_save", 142)
    test_point("txn_before_cleanup", 143)
    var cleaned_res = cleanup_txn(ref_of(project), transaction_id)
    match cleaned_res:
        Result.success:
            pass
        Result.failure as failure:
            var recovery_err = recovery_required_preserve(failure.error.message.as_str())
            failure.error.release()
            return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    test_point("txn_after_cleanup", 144)
    completed = true
    release_journal_entries(ref_of(entries))
    return Result[bool, errors.RuntimeError].success(value = true)


public function recover_journal_locked(
    project: ref[project_mod.Project],
) -> Result[bool, errors.RuntimeError]:
    if not journal_pending(project.root.as_str()):
        return Result[bool, errors.RuntimeError].success(value = false)
    var loaded = load_journal(ref_of(project)) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    defer: loaded.release()
    var journal = loaded
    if not journal.decision:
        # Process died before durable decision: no authored file was replaced.
        let cleaned = try cleanup_txn(ref_of(project), journal.transaction_id.as_str())
        let _ = cleaned
        return Result[bool, errors.RuntimeError].success(value = true)
    let published = try publish_entries(
        ref_of(project), journal.entries, "txn_recovery_after_publish_", 160,
    )
    let _ = published
    test_point("txn_recovery_after_publish", 190)
    var state_saved_res = state_mod.save_state(project.root.as_str(), journal.new_state)
    match state_saved_res:
        Result.success:
            pass
        Result.failure as failure:
            var recovery_err = recovery_required_preserve(failure.error.message.as_str())
            failure.error.release()
            return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    test_point("txn_recovery_after_state", 191)
    if journal.draft_id.len > 0:
        var removed_res = remove_draft_locked(ref_of(project), journal.draft_id.as_str())
        match removed_res:
            Result.success:
                pass
            Result.failure as failure:
                var recovery_err = recovery_required_preserve(failure.error.message.as_str())
                failure.error.release()
                return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    var receipt_res = save_receipt(
        project.root.as_str(), journal.receipt_scope.as_str(), journal.transaction_id.as_str(),
        journal.kind.as_str(), journal.request_hash.as_str(), journal.response,
    )
    match receipt_res:
        Result.success:
            pass
        Result.failure as failure:
            var recovery_err = recovery_required_preserve(failure.error.message.as_str())
            failure.error.release()
            return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    test_point("txn_recovery_after_receipt", 192)
    var cleaned_res = cleanup_txn(ref_of(project), journal.transaction_id.as_str())
    match cleaned_res:
        Result.success:
            pass
        Result.failure as failure:
            var recovery_err = recovery_required_preserve(failure.error.message.as_str())
            failure.error.release()
            return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    test_point("txn_recovery_after_cleanup", 193)
    return Result[bool, errors.RuntimeError].success(value = true)
