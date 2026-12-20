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
    match io_util.create_directories_durable(tdir.as_str()):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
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
    return io_util.write_text_atomic_with_sync_point(path.as_str(), rendered.as_str(), "receipt_sync")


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
    if not safe.as_str().equal(rel_path):
        return doc_util.fail[bool]("BOBA_PATH", "destination path must be canonical project-relative")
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
                match io_util.create_directories_durable(parent):
                    Result.failure as failure:
                        var detail = string.String.from_str(failure.error.message.as_str())
                        failure.error.release()
                        var recovery_err = recovery_required_preserve(detail.as_str())
                        detail.release()
                        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                    Result.success:
                        pass
            let rename_injected = io_util.fail_if_injected(
                "target_rename", entry.path.as_str(),
            ) else as failure:
                var detail = string.String.from_str(failure.message.as_str())
                failure.release()
                var recovery_err = recovery_required_preserve(detail.as_str())
                detail.release()
                return Result[bool, errors.RuntimeError].failure(error = recovery_err)
            let _ = rename_injected
            match fs.rename(stage_abs.as_str(), target_abs.as_str()):
                Result.failure as failure:
                    var recovery_err = recovery_required_preserve(failure.error.message.as_str())
                    failure.error.release()
                    return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                Result.success:
                    pass
            let flushed_parent = io_util.flush_directory(parent) else as failure:
                var detail = string.String.from_str(failure.message.as_str())
                failure.release()
                var recovery_err = recovery_required_preserve(detail.as_str())
                detail.release()
                return Result[bool, errors.RuntimeError].failure(error = recovery_err)
            let _ = flushed_parent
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
                let remove_injected = io_util.fail_if_injected(
                    "undo_remove", entry.path.as_str(),
                ) else as failure:
                    var detail = string.String.from_str(failure.message.as_str())
                    failure.release()
                    var recovery_err = recovery_required_preserve(detail.as_str())
                    detail.release()
                    return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                let _ = remove_injected
                match fs.remove(target_abs.as_str()):
                    Result.failure as failure:
                        var recovery_err = recovery_required_preserve(failure.error.message.as_str())
                        failure.error.release()
                        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                    Result.success:
                        pass
                let remove_parent = path_ops.dirname(target_abs.as_str())
                let flushed_remove = io_util.flush_directory(remove_parent) else as failure:
                    var detail = string.String.from_str(failure.message.as_str())
                    failure.release()
                    var recovery_err = recovery_required_preserve(detail.as_str())
                    detail.release()
                    return Result[bool, errors.RuntimeError].failure(error = recovery_err)
                let _ = flushed_remove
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


function remove_path_checked(abs_path: str, what: str) -> Result[bool, errors.RuntimeError]:
    if not fs.exists(abs_path):
        return Result[bool, errors.RuntimeError].success(value = false)
    match fs.remove(abs_path):
        Result.success:
            return Result[bool, errors.RuntimeError].success(value = true)
        Result.failure as failure:
            var detail = string.String.from_str(failure.error.message.as_str())
            failure.error.release()
            var message = string.String.create()
            message.append("failed to remove ")
            message.append(what)
            message.append(" '")
            message.append(abs_path)
            message.append("': ")
            message.append(detail.as_str())
            detail.release()
            return Result[bool, errors.RuntimeError].failure(error = errors.RuntimeError(
                code = string.String.from_str("BOBA_IO"), message = message,
            ))


function remove_stage_file(
    project: ref[project_mod.Project],
    relative_path: str,
) -> Result[bool, errors.RuntimeError]:
    if relative_path.len == 0:
        return Result[bool, errors.RuntimeError].success(value = false)
    var abs_path = join_root(project.root.as_str(), relative_path)
    defer: abs_path.release()
    return remove_path_checked(abs_path.as_str(), "transaction staging file")


function cleanup_predecision_stage(
    project: ref[project_mod.Project],
    entries: vec.Vec[JournalEntry],
    transaction_id: str,
) -> Result[bool, errors.RuntimeError]:
    var tdir = txn_dir(project.root.as_str())
    defer: tdir.release()
    var mpath = manifest_path(project.root.as_str())
    defer: mpath.release()
    # Remove the decision-false manifest first so an interrupted discard cannot
    # leave a partial journal that blocks the next retry.
    if fs.exists(mpath.as_str()):
        let manifest_removed = try remove_path_checked(mpath.as_str(), "pre-decision manifest")
        let _ = manifest_removed
        let flushed_txn = try io_util.flush_directory(tdir.as_str())
        let _ = flushed_txn
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        let removed_before = try remove_stage_file(ref_of(project), entry.stage_before.as_str())
        let removed_after = try remove_stage_file(ref_of(project), entry.stage_after.as_str())
        let _ = removed_before
        let _ = removed_after
        index += 1
    var stage_parent = string.String.from_str(tdir.as_str())
    defer: stage_parent.release()
    stage_parent.append("/stage")
    var stage_dir = join_root(stage_parent.as_str(), transaction_id)
    defer: stage_dir.release()
    if fs.is_directory(stage_dir.as_str()):
        let flushed_stage = try io_util.flush_directory(stage_dir.as_str())
        let _ = flushed_stage
        let removed_dir = try remove_path_checked(stage_dir.as_str(), "transaction staging directory")
        let _ = removed_dir
        if fs.is_directory(stage_parent.as_str()):
            let flushed_parent = try io_util.flush_directory(stage_parent.as_str())
            let _ = flushed_parent
    return Result[bool, errors.RuntimeError].success(value = true)


function cleanup_txn_from_entries(
    project: ref[project_mod.Project],
    transaction_id: str,
    entries: vec.Vec[JournalEntry],
) -> Result[bool, errors.RuntimeError]:
    var tdir = txn_dir(project.root.as_str())
    defer: tdir.release()
    var mpath = manifest_path(project.root.as_str())
    defer: mpath.release()
    # Remove transaction-owned staging files first, sync, remove the staging
    # directory, then remove the manifest last so interrupted cleanup remains
    # recoverable with the journal still present.
    var index: ptr_uint = 0
    while index < entries.len():
        let ep = entries.get(index) else:
            break
        let entry = unsafe: read(ep)
        if entry.stage_before.len > 0:
            let removed_before = try remove_stage_file(ref_of(project), entry.stage_before.as_str())
            let _ = removed_before
        if entry.stage_after.len > 0:
            let removed_after = try remove_stage_file(ref_of(project), entry.stage_after.as_str())
            let _ = removed_after
        index += 1
    var stage_parent = string.String.from_str(tdir.as_str())
    defer: stage_parent.release()
    stage_parent.append("/stage")
    var stage_dir = join_root(stage_parent.as_str(), transaction_id)
    defer: stage_dir.release()
    if fs.is_directory(stage_dir.as_str()):
        let flushed_stage = try io_util.flush_directory(stage_dir.as_str())
        let _ = flushed_stage
        let removed_dir = try remove_path_checked(stage_dir.as_str(), "transaction staging directory")
        let _ = removed_dir
        if fs.is_directory(stage_parent.as_str()):
            let flushed_parent = try io_util.flush_directory(stage_parent.as_str())
            let _ = flushed_parent
    var removed_manifest = false
    if fs.exists(mpath.as_str()):
        let removed = try remove_path_checked(mpath.as_str(), "transaction manifest")
        removed_manifest = removed
        let flushed_txn = try io_util.flush_directory(tdir.as_str())
        let _ = flushed_txn
    return Result[bool, errors.RuntimeError].success(value = removed_manifest)


function cleanup_txn(project: ref[project_mod.Project], transaction_id: str) -> Result[bool, errors.RuntimeError]:
    # Remove only transaction-owned staging files and manifest; receipts remain.
    var mpath = manifest_path(project.root.as_str())
    defer: mpath.release()
    if fs.exists(mpath.as_str()):
        var loaded = load_journal(ref_of(project)) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        defer: loaded.release()
        return cleanup_txn_from_entries(ref_of(project), transaction_id, loaded.entries)
    var empty_entries = vec.Vec[JournalEntry].create()
    defer: empty_entries.release()
    return cleanup_txn_from_entries(ref_of(project), transaction_id, empty_entries)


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
    var preserve_evidence = false
    defer:
        if not decision_durable and not preserve_evidence:
            let cleanup_res = cleanup_predecision_stage(ref_of(project), entries, transaction_id)
            match cleanup_res:
                Result.failure as cleanup_failure:
                    cleanup_failure.error.release()
                Result.success:
                    pass
        if not completed:
            release_journal_entries(ref_of(entries))
    var tdir = txn_dir(project.root.as_str())
    defer: tdir.release()
    var stage_parent = string.String.from_str(tdir.as_str())
    defer: stage_parent.release()
    stage_parent.append("/stage")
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
    match io_util.create_directories_durable(stage_dir.as_str()):
        Result.failure as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    let stage_injected = io_util.fail_if_injected("stage_write", transaction_id) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    let _ = stage_injected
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
    let stage_sync_injected = io_util.fail_if_injected("stage_sync", stage_dir.as_str()) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    let _ = stage_sync_injected
    let flushed_stage = io_util.flush_directory(stage_dir.as_str()) else as failure:
        return Result[bool, errors.RuntimeError].failure(error = failure)
    let _ = flushed_stage
    if fs.is_directory(stage_parent.as_str()):
        let flushed_stage_parent = io_util.flush_directory(stage_parent.as_str()) else as failure:
            return Result[bool, errors.RuntimeError].failure(error = failure)
        let _ = flushed_stage_parent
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
    match io_util.write_text_atomic_with_sync_point(
        mpath.as_str(), rendered_decision.as_str(), "decision_sync",
    ):
        Result.failure as failure:
            if failure.error.code.as_str().equal(io_util.ATOMIC_POST_RENAME_CODE):
                preserve_evidence = true
                var detail = string.String.from_str(failure.error.message.as_str())
                failure.error.release()
                var recovery_err = recovery_required_preserve(detail.as_str())
                detail.release()
                return Result[bool, errors.RuntimeError].failure(error = recovery_err)
            return Result[bool, errors.RuntimeError].failure(error = failure.error)
        Result.success:
            pass
    decision_durable = true
    test_point("txn_after_decision", 91)
    let published = try publish_entries(ref_of(project), entries, "txn_after_publish_", 92)
    let _ = published
    let state_injected = io_util.fail_if_injected("state_publish", "state publication") else as failure:
        var detail = string.String.from_str(failure.message.as_str())
        failure.release()
        var recovery_err = recovery_required_preserve(detail.as_str())
        detail.release()
        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    let _ = state_injected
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
    let receipt_injected = io_util.fail_if_injected("receipt_publish", "receipt publication") else as failure:
        var detail = string.String.from_str(failure.message.as_str())
        failure.release()
        var recovery_err = recovery_required_preserve(detail.as_str())
        detail.release()
        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    let _ = receipt_injected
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


function preflight_json_equal(left: json.JsonValue, right: json.JsonValue) -> bool:
    var left_text = json.render_json(left)
    defer: left_text.release()
    var right_text = json.render_json(right)
    defer: right_text.release()
    return left_text.as_str().equal(right_text.as_str())


function preflight_legacy_txn_matches(txn_id: str, revision: str) -> bool:
    let prefix = "legacy:"
    let prefix_len: ptr_uint = 7z
    if txn_id.len != prefix_len + revision.len:
        return false
    var index: ptr_uint = 0
    while index < prefix_len:
        if txn_id.byte_at(index) != prefix.byte_at(index):
            return false
        index += 1
    index = 0
    while index < revision.len:
        if txn_id.byte_at(prefix_len + index) != revision.byte_at(index):
            return false
        index += 1
    return true


function preflight_conflict_bool(message: str) -> Result[bool, errors.RuntimeError]:
    return doc_util.fail[bool]("BOBA_RECOVERY_CONFLICT", message)


function preflight_change_valid(
    project: ref[project_mod.Project],
    change: changeset.ChangeEntry,
) -> Result[bool, errors.RuntimeError]:
    if not change.doc_kind.as_str().equal("scene") and not change.doc_kind.as_str().equal("resource"):
        return preflight_conflict_bool("history change has unsupported document kind")
    let path_ok = validate_destination_path(project, change.path.as_str(), change.doc_kind.as_str()) else as failure:
        failure.release()
        return preflight_conflict_bool("journal destination path is invalid")
    let _ = path_ok
    if change.stable_id.len == 0:
        return preflight_conflict_bool("journal change is missing a stable document id")
    if not change.exists_before and not change.exists_after:
        return preflight_conflict_bool("journal change has no before or after existence")
    if change.exists_before:
        if change.before_hash.len == 0:
            return preflight_conflict_bool("journal entry missing before hash")
        var before_hash = io_util.sha256_text(change.before_text.as_str())
        let before_ok = before_hash.as_str().equal(change.before_hash.as_str())
        before_hash.release()
        if not before_ok:
            return preflight_conflict_bool("journal before hash does not match recorded bytes")
    else:
        if change.before_hash.len != 0 or change.before_text.len != 0:
            return preflight_conflict_bool("new journal document has unexpected before state")
    if change.exists_after:
        if change.after_hash.len == 0:
            return preflight_conflict_bool("journal entry missing after hash")
        var after_hash = io_util.sha256_text(change.after_text.as_str())
        let after_ok = after_hash.as_str().equal(change.after_hash.as_str())
        after_hash.release()
        if not after_ok:
            return preflight_conflict_bool("journal after hash does not match recorded bytes")
    else:
        if change.after_hash.len != 0 or change.after_text.len != 0:
            return preflight_conflict_bool("removed journal document has unexpected after state")
    return Result[bool, errors.RuntimeError].success(value = true)


function preflight_entry_equal(left: changeset.ChangeEntry, right: changeset.ChangeEntry) -> bool:
    return left.path.as_str().equal(right.path.as_str()) and
        left.doc_kind.as_str().equal(right.doc_kind.as_str()) and
        left.stable_id.as_str().equal(right.stable_id.as_str()) and
        left.exists_before == right.exists_before and
        left.exists_after == right.exists_after and
        left.before_hash.as_str().equal(right.before_hash.as_str()) and
        left.after_hash.as_str().equal(right.after_hash.as_str()) and
        left.before_text.as_str().equal(right.before_text.as_str()) and
        left.after_text.as_str().equal(right.after_text.as_str())


function preflight_entry_is_inverse(forward: changeset.ChangeEntry, inverse: changeset.ChangeEntry) -> bool:
    return forward.path.as_str().equal(inverse.path.as_str()) and
        forward.doc_kind.as_str().equal(inverse.doc_kind.as_str()) and
        forward.stable_id.as_str().equal(inverse.stable_id.as_str()) and
        forward.exists_before == inverse.exists_after and
        forward.exists_after == inverse.exists_before and
        forward.before_hash.as_str().equal(inverse.after_hash.as_str()) and
        forward.after_hash.as_str().equal(inverse.before_hash.as_str()) and
        forward.before_text.as_str().equal(inverse.after_text.as_str()) and
        forward.after_text.as_str().equal(inverse.before_text.as_str())


function preflight_find_target_forward(
    st: state_mod.ProjectState,
    target_txn: str,
) -> Option[ptr[state_mod.CommitRecord]]:
    if st.history.len() <= 1z:
        return Option[ptr[state_mod.CommitRecord]].none()
    var index = st.history.len() - 1z
    while index > 0:
        index -= 1
        let rp = st.history.get(index) else:
            break
        let rec = unsafe: read(rp)
        if rec.changes.kind != json.JsonKind.null_:
            if rec.txn_id.as_str().equal(target_txn) and
                (rec.kind.as_str().equal("commit") or rec.kind.as_str().equal("redo")):
                return Option[ptr[state_mod.CommitRecord]].some(value = rp)
        else:
            if preflight_legacy_txn_matches(target_txn, rec.revision.as_str()):
                return Option[ptr[state_mod.CommitRecord]].some(value = rp)
    return Option[ptr[state_mod.CommitRecord]].none()


function preflight_validate_state(
    project: ref[project_mod.Project],
    journal_ref: ref[LoadedJournal],
) -> Result[int, errors.RuntimeError]:
    var disk_state = state_mod.load_state(project.root.as_str(), ptr_of(project.schema)) else as failure:
        failure.release()
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "current state cannot be parsed during recovery")
    defer: disk_state.release()
    if disk_state.revision.as_str().equal(journal_ref.new_revision.as_str()):
        var disk_json = state_mod.state_json(disk_state)
        defer: disk_json.release()
        var new_json = state_mod.state_json(journal_ref.new_state)
        defer: new_json.release()
        if not preflight_json_equal(disk_json, new_json):
            return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "state at journal new revision differs from manifest new state")
        return Result[int, errors.RuntimeError].success(value = 1)
    if not disk_state.revision.as_str().equal(journal_ref.old_revision.as_str()):
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "on-disk state revision is unrelated to pending journal")
    if disk_state.history.len() + 1z != journal_ref.new_state.history.len():
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "new state history length is not one event after current state")
    if disk_state.next_revision + 1ul != journal_ref.new_state.next_revision:
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "new state revision counter transition is inconsistent")
    if disk_state.next_draft != journal_ref.new_state.next_draft or
        disk_state.next_report != journal_ref.new_state.next_report:
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "new state counters changed outside the journal transition")
    if not disk_state.format.as_str().equal(journal_ref.new_state.format.as_str()):
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "new state format differs from current state")
    var disk_json = state_mod.state_json(disk_state)
    defer: disk_json.release()
    var new_json = state_mod.state_json(journal_ref.new_state)
    defer: new_json.release()
    let old_hist_opt = disk_json.get_array("history") else:
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "current state history is missing")
    let new_hist_opt = new_json.get_array("history") else:
        return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "manifest new state history is missing")
    var old_hist = old_hist_opt
    var new_hist = new_hist_opt
    var index: ptr_uint = 0
    while index < disk_state.history.len():
        let op = unsafe: read(old_hist).array_get(index) else:
            return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "current state history array is truncated")
        let np = unsafe: read(new_hist).array_get(index) else:
            return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "manifest history array is truncated")
        if not preflight_json_equal(unsafe: read(op), unsafe: read(np)):
            return doc_util.fail[int]("BOBA_RECOVERY_CONFLICT", "manifest history prefix does not match current state history")
        index += 1
    return Result[int, errors.RuntimeError].success(value = 0)


function preflight_validate_receipt(
    project: ref[project_mod.Project],
    journal_ref: ref[LoadedJournal],
    last_rec: state_mod.CommitRecord,
) -> Result[bool, errors.RuntimeError]:
    if journal_ref.receipt_scope.len == 0 or journal_ref.request_hash.len == 0:
        return preflight_conflict_bool("transaction manifest is missing receipt identity")
    if not journal_ref.response.is_object():
        return preflight_conflict_bool("transaction manifest response is not an object")
    var response_copy = journal_ref.response.clone()
    defer: response_copy.release()
    match response_copy.get_bool("ok"):
        Option.some as ok_value:
            if not ok_value.value:
                return preflight_conflict_bool("transaction manifest response is not a success")
        Option.none:
            return preflight_conflict_bool("transaction manifest response is missing ok")
    match response_copy.get_string("revision"):
        Option.some as rev_value:
            if not rev_value.value.equal(journal_ref.new_revision.as_str()):
                return preflight_conflict_bool("transaction manifest response revision does not match journal")
        Option.none:
            return preflight_conflict_bool("transaction manifest response is missing revision")
    let result_opt = response_copy.get_object("result") else:
        return preflight_conflict_bool("transaction manifest response is missing result object")
    var result_obj = result_opt
    match result_obj.get_int("changed_document_count"):
        Option.some as count_value:
            if count_value.value != long<-journal_ref.entries.len():
                return preflight_conflict_bool("transaction manifest response changed count does not match entries")
        Option.none:
            return preflight_conflict_bool("transaction manifest response is missing changed count")
    if journal_ref.kind.as_str().equal("commit"):
        match result_obj.get_string("transaction"):
            Option.some as txn_value:
                if not txn_value.value.equal(journal_ref.draft_id.as_str()):
                    return preflight_conflict_bool("transaction manifest response transaction does not match draft id")
            Option.none:
                return preflight_conflict_bool("transaction manifest response is missing transaction")
        var prefix = string.String.create()
        defer: prefix.release()
        prefix.append("draft.commit|")
        prefix.append(journal_ref.draft_id.as_str())
        prefix.push_byte(124)
        if not journal_ref.receipt_scope.as_str().starts_with(prefix.as_str()):
            return preflight_conflict_bool("transaction manifest receipt scope does not match draft commit")
    else:
        match result_obj.get_string("transaction_id"):
            Option.some as txn_value:
                if not txn_value.value.equal(last_rec.txn_id.as_str()):
                    return preflight_conflict_bool("transaction manifest response target transaction does not match history")
            Option.none:
                return preflight_conflict_bool("transaction manifest response is missing target transaction")
        var prefix = string.String.create()
        defer: prefix.release()
        if journal_ref.kind.as_str().equal("undo"):
            prefix.append("history.undo|")
        else:
            prefix.append("history.redo|")
        if not journal_ref.receipt_scope.as_str().starts_with(prefix.as_str()):
            return preflight_conflict_bool("transaction manifest receipt scope does not match history operation")
    var receipts = load_receipts(project.root.as_str()) else as failure:
        failure.release()
        return preflight_conflict_bool("transaction receipts cannot be parsed during recovery")
    defer: receipts.release()
    let existing = receipts.find(journal_ref.receipt_scope.as_str())
    if existing != null:
        let item = unsafe: read(existing)
        if not item.transaction_id.as_str().equal(journal_ref.transaction_id.as_str()) or
            not item.kind.as_str().equal(journal_ref.kind.as_str()) or
            not item.request_hash.as_str().equal(journal_ref.request_hash.as_str()) or
            not preflight_json_equal(item.response, journal_ref.response):
            return preflight_conflict_bool("existing receipt for transaction scope is unrelated")
    return Result[bool, errors.RuntimeError].success(value = true)


function preflight_validate_draft(
    project: ref[project_mod.Project],
    journal_ref: ref[LoadedJournal],
    phase: int,
) -> Result[bool, errors.RuntimeError]:
    if journal_ref.kind.as_str().equal("commit"):
        if journal_ref.draft_id.len == 0:
            return preflight_conflict_bool("commit journal is missing its committed draft id")
    else:
        if journal_ref.draft_id.len > 0:
            return preflight_conflict_bool("undo or redo journal must not reference a draft")
    var drafts = state_mod.load_drafts(project.root.as_str(), ptr_of(project.schema)) else as failure:
        failure.release()
        return preflight_conflict_bool("draft store cannot be parsed during recovery")
    defer: drafts.release()
    if journal_ref.draft_id.len == 0:
        return Result[bool, errors.RuntimeError].success(value = true)
    match drafts.find_draft(journal_ref.draft_id.as_str()):
        Option.some as index:
            let dp = drafts.drafts.get(index.value) else:
                return preflight_conflict_bool("referenced draft is missing")
            let draft = unsafe: read(dp)
            if not draft.mode.as_str().equal("multi"):
                return preflight_conflict_bool("referenced draft is not a multi transaction")
            if not draft.base_revision.as_str().equal(journal_ref.old_revision.as_str()):
                return preflight_conflict_bool("referenced draft base revision does not match journal")
        Option.none:
            if phase == 0:
                return preflight_conflict_bool("committed draft disappeared before new state was saved")
    return Result[bool, errors.RuntimeError].success(value = true)


function preflight_validate_entry_mapping(
    project: ref[project_mod.Project],
    journal_ref: ref[LoadedJournal],
    expected_entries: vec.Vec[changeset.ChangeEntry],
) -> Result[bool, errors.RuntimeError]:
    if journal_ref.entries.len() != expected_entries.len():
        return preflight_conflict_bool("journal entries do not match history change count")
    if journal_ref.entries.len() == 0:
        return preflight_conflict_bool("transaction journal has no file entries")
    var index: ptr_uint = 0
    while index < journal_ref.entries.len():
        let ep = journal_ref.entries.get(index) else:
            return preflight_conflict_bool("journal entry missing")
        let cp = expected_entries.get(index) else:
            return preflight_conflict_bool("history change missing")
        let entry = unsafe: read(ep)
        let change = unsafe: read(cp)
        if entry.index != long<-index:
            return preflight_conflict_bool("journal entry index is not sequential and unique")
        if not entry.path.as_str().equal(change.path.as_str()) or
            not entry.doc_kind.as_str().equal(change.doc_kind.as_str()) or
            not entry.stable_id.as_str().equal(change.stable_id.as_str()) or
            entry.exists_before != change.exists_before or
            entry.exists_after != change.exists_after or
            not entry.before_hash.as_str().equal(change.before_hash.as_str()) or
            not entry.after_hash.as_str().equal(change.after_hash.as_str()):
            return preflight_conflict_bool("journal entry does not match the history change at its index")
        let path_ok = validate_destination_path(project, entry.path.as_str(), entry.doc_kind.as_str()) else as failure:
            failure.release()
            return preflight_conflict_bool("journal entry destination path is invalid")
        let _ = path_ok
        var expected_before_stage = string.String.create()
        var expected_after_stage = string.String.create()
        expected_before_stage.append(".boba/txn/stage/")
        expected_before_stage.append(journal_ref.transaction_id.as_str())
        expected_before_stage.push_byte(47)
        expected_before_stage.push_byte(98)
        fmt_mod.append_ptr_uint(ref_of(expected_before_stage), index)
        expected_before_stage.append(".bin")
        expected_after_stage.append(".boba/txn/stage/")
        expected_after_stage.append(journal_ref.transaction_id.as_str())
        expected_after_stage.push_byte(47)
        expected_after_stage.push_byte(97)
        fmt_mod.append_ptr_uint(ref_of(expected_after_stage), index)
        expected_after_stage.append(".bin")
        let before_stage_ok = entry.stage_before.as_str().equal(expected_before_stage.as_str())
        let after_stage_ok = entry.stage_after.as_str().equal(expected_after_stage.as_str())
        expected_before_stage.release()
        expected_after_stage.release()
        if not before_stage_ok or not after_stage_ok:
            return preflight_conflict_bool("journal entry staging path does not belong to this transaction index")
        var previous: ptr_uint = 0
        while previous < index:
            let pp = expected_entries.get(previous) else:
                return preflight_conflict_bool("history change missing")
            if unsafe: read(pp).path.as_str().equal(change.path.as_str()):
                return preflight_conflict_bool("journal contains duplicate destination paths")
            previous += 1
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function preflight_check_stage_payload(
    project: ref[project_mod.Project],
    entry: JournalEntry,
    stage_rel: str,
    expected_hash: str,
    what: str,
) -> Result[bool, errors.RuntimeError]:
    if stage_rel.len == 0 or expected_hash.len == 0:
        return preflight_conflict_bool("journal staged payload identity is missing")
    var abs_path = join_root(project.root.as_str(), stage_rel)
    defer: abs_path.release()
    if not fs.exists(abs_path.as_str()):
        return preflight_conflict_bool("journal staged payload is missing")
    var hash_now = current_file_hash(abs_path.as_str()) else as failure:
        failure.release()
        return preflight_conflict_bool("journal staged payload cannot be read")
    let hash_ok = hash_now.as_str().equal(expected_hash)
    hash_now.release()
    let _ = what
    if not hash_ok:
        return preflight_conflict_bool("journal staged payload hash does not match manifest entry")
    return Result[bool, errors.RuntimeError].success(value = true)


function preflight_validate_entry_files(
    project: ref[project_mod.Project],
    journal_ref: ref[LoadedJournal],
    phase: int,
) -> Result[bool, errors.RuntimeError]:
    var index: ptr_uint = 0
    while index < journal_ref.entries.len():
        let ep = journal_ref.entries.get(index) else:
            return preflight_conflict_bool("journal entry missing")
        let entry = unsafe: read(ep)
        var target_abs = project_mod.resolve_output_path(project.root.as_str(), entry.path.as_str()) else as failure:
            failure.release()
            return preflight_conflict_bool("journal destination path cannot be resolved")
        defer: target_abs.release()
        let exists_now = fs.exists(target_abs.as_str())
        var now_hash = string.String.create()
        var hash_ready = false
        if exists_now:
            var hash_res = current_file_hash(target_abs.as_str()) else as failure:
                failure.release()
                return preflight_conflict_bool("journal destination cannot be read for recovery")
            now_hash.release()
            now_hash = hash_res
            hash_ready = true
        var matches_before = false
        if entry.exists_before:
            if exists_now and hash_ready and now_hash.as_str().equal(entry.before_hash.as_str()):
                matches_before = true
        else:
            if not exists_now:
                matches_before = true
        var matches_after = false
        if entry.exists_after:
            if exists_now and hash_ready and now_hash.as_str().equal(entry.after_hash.as_str()):
                matches_after = true
        else:
            if not exists_now:
                matches_after = true
        now_hash.release()
        if phase == 1:
            if not matches_after:
                return preflight_conflict_bool("destination does not match committed after state during recovery")
            index += 1
            continue
        if not journal_ref.decision:
            if not matches_before:
                return preflight_conflict_bool("destination changed before durable transaction decision")
            if entry.exists_before:
                let before_ok = preflight_check_stage_payload(
                    project, entry, entry.stage_before.as_str(), entry.before_hash.as_str(), "before",
                ) else as failure:
                    return Result[bool, errors.RuntimeError].failure(error = failure)
                let _ = before_ok
            if entry.exists_after:
                let after_ok = preflight_check_stage_payload(
                    project, entry, entry.stage_after.as_str(), entry.after_hash.as_str(), "after",
                ) else as failure:
                    return Result[bool, errors.RuntimeError].failure(error = failure)
                let _ = after_ok
            index += 1
            continue
        # Decision true, old state: allow legitimate partial publication.
        if entry.exists_before:
            let before_ok = preflight_check_stage_payload(
                project, entry, entry.stage_before.as_str(), entry.before_hash.as_str(), "before",
            ) else as failure:
                return Result[bool, errors.RuntimeError].failure(error = failure)
            let _ = before_ok
        if matches_after:
            # Consumed staging is acceptable once destination has expected after.
            if entry.exists_after:
                var stage_abs = join_root(project.root.as_str(), entry.stage_after.as_str())
                let leftover = fs.exists(stage_abs.as_str())
                if leftover:
                    var leftover_hash = current_file_hash(stage_abs.as_str()) else as failure:
                        stage_abs.release()
                        failure.release()
                        return preflight_conflict_bool("leftover staged payload cannot be read")
                    let leftover_ok = leftover_hash.as_str().equal(entry.after_hash.as_str())
                    leftover_hash.release()
                    if not leftover_ok:
                        stage_abs.release()
                        return preflight_conflict_bool("leftover staged payload is corrupt")
                stage_abs.release()
        else if matches_before:
            if entry.exists_after:
                let after_ok = preflight_check_stage_payload(
                    project, entry, entry.stage_after.as_str(), entry.after_hash.as_str(), "after",
                ) else as failure:
                    return Result[bool, errors.RuntimeError].failure(error = failure)
                let _ = after_ok
        else:
            return preflight_conflict_bool("destination matches neither expected before nor after state")
        index += 1
    return Result[bool, errors.RuntimeError].success(value = true)


function preflight_journal_locked(
    project: ref[project_mod.Project],
    journal_ref: ref[LoadedJournal],
) -> Result[bool, errors.RuntimeError]:
    if not journal_ref.kind.as_str().equal("commit") and
        not journal_ref.kind.as_str().equal("undo") and
        not journal_ref.kind.as_str().equal("redo"):
        return preflight_conflict_bool("transaction manifest has unsupported operation kind")
    var expected_transaction_id = string.String.create()
    expected_transaction_id.append("txn-")
    expected_transaction_id.append(journal_ref.new_revision.as_str())
    let transaction_id_ok = journal_ref.transaction_id.as_str().equal(expected_transaction_id.as_str())
    expected_transaction_id.release()
    if not transaction_id_ok:
        return preflight_conflict_bool("transaction manifest identity does not match new revision")
    if not journal_ref.transaction_id.as_str().equal(journal_ref.new_revision.as_str()) and
        not journal_ref.transaction_id.as_str().starts_with("txn-"):
        return preflight_conflict_bool("transaction manifest identity is malformed")
    if journal_ref.old_revision.as_str().equal(journal_ref.new_revision.as_str()):
        return preflight_conflict_bool("transaction revisions do not advance")
    if journal_ref.new_state.revision.as_str().len == 0 or
        not journal_ref.new_revision.as_str().equal(journal_ref.new_state.revision.as_str()):
        return preflight_conflict_bool("manifest new revision does not match new state revision")
    if journal_ref.new_state.history.len() == 0:
        return preflight_conflict_bool("manifest new state has no history event")
    let last_ptr = journal_ref.new_state.history.last() else:
        return preflight_conflict_bool("manifest new state history tail is missing")
    let last_rec = unsafe: read(last_ptr)
    if not last_rec.revision.as_str().equal(journal_ref.new_revision.as_str()) or
        not last_rec.previous.as_str().equal(journal_ref.old_revision.as_str()) or
        not last_rec.kind.as_str().equal(journal_ref.kind.as_str()):
        return preflight_conflict_bool("manifest history event does not match journal revision transition or kind")
    if last_rec.changes.kind == json.JsonKind.null_:
        return preflight_conflict_bool("manifest history event is missing structured changes")
    if journal_ref.kind.as_str().equal("commit"):
        if not last_rec.txn_id.as_str().equal(journal_ref.new_revision.as_str()):
            return preflight_conflict_bool("commit history transaction identity does not match new revision")
        if last_rec.undo_of.len > 0 or last_rec.redo_of.len > 0:
            return preflight_conflict_bool("commit history event must not reference undo or redo target")
    else:
        var target_txn = string.String.create()
        defer: target_txn.release()
        if journal_ref.kind.as_str().equal("undo"):
            target_txn.append(last_rec.undo_of.as_str())
            if last_rec.redo_of.len > 0:
                return preflight_conflict_bool("undo history event must not also reference redo target")
        else:
            target_txn.append(last_rec.redo_of.as_str())
            if last_rec.undo_of.len > 0:
                return preflight_conflict_bool("redo history event must not also reference undo target")
        if target_txn.len == 0 or not last_rec.txn_id.as_str().equal(target_txn.as_str()) or
            last_rec.txn_id.as_str().equal(journal_ref.new_revision.as_str()):
            return preflight_conflict_bool("undo or redo history event target identity is inconsistent")
        let target_opt = preflight_find_target_forward(journal_ref.new_state, target_txn.as_str())
        let target_ptr = target_opt else:
            return preflight_conflict_bool("undo or redo history target forward record is missing")
        let target_rec = unsafe: read(target_ptr)
        if target_rec.changes.kind != json.JsonKind.null_:
            var target_entries = changeset.change_entries_from_json(target_rec.changes) else as failure:
                failure.release()
                return preflight_conflict_bool("undo or redo target history changes are malformed")
            defer: changeset.release_change_entries(ref_of(target_entries))
            var ti: ptr_uint = 0
            while ti < target_entries.len():
                let tp = target_entries.get(ti) else:
                    return preflight_conflict_bool("target history change missing")
                let target_ok = try preflight_change_valid(project, unsafe: read(tp))
                let _ = target_ok
                ti += 1
            # Compared against manifest history changes below after parsing; record target metadata.
        else:
            if not preflight_legacy_txn_matches(target_txn.as_str(), target_rec.revision.as_str()):
                return preflight_conflict_bool("undo or redo target history record does not match target identity")
    var expected_entries = changeset.change_entries_from_json(last_rec.changes) else as failure:
        failure.release()
        return preflight_conflict_bool("manifest history changes are malformed")
    defer: changeset.release_change_entries(ref_of(expected_entries))
    var ei: ptr_uint = 0
    while ei < expected_entries.len():
        let ep = expected_entries.get(ei) else:
            return preflight_conflict_bool("manifest history change missing")
        let change_ok = try preflight_change_valid(project, unsafe: read(ep))
        let _ = change_ok
        ei += 1
    # Verify direction against the target transaction for undo/redo.
    if journal_ref.kind.as_str().equal("undo") or journal_ref.kind.as_str().equal("redo"):
        var target_txn2 = string.String.create()
        defer: target_txn2.release()
        if journal_ref.kind.as_str().equal("undo"):
            target_txn2.append(last_rec.undo_of.as_str())
        else:
            target_txn2.append(last_rec.redo_of.as_str())
        let target_opt2 = preflight_find_target_forward(journal_ref.new_state, target_txn2.as_str())
        let target_ptr2 = target_opt2 else:
            return preflight_conflict_bool("undo or redo target forward record is missing")
        let target_rec2 = unsafe: read(target_ptr2)
        if target_rec2.changes.kind != json.JsonKind.null_:
            var target_entries2 = changeset.change_entries_from_json(target_rec2.changes) else as failure:
                failure.release()
                return preflight_conflict_bool("undo or redo target history changes are malformed")
            defer: changeset.release_change_entries(ref_of(target_entries2))
            if target_entries2.len() != expected_entries.len():
                return preflight_conflict_bool("undo or redo change count differs from target transaction")
            var ti2: ptr_uint = 0
            while ti2 < expected_entries.len():
                let tp2 = target_entries2.get(ti2) else:
                    return preflight_conflict_bool("target history change missing")
                let ep2 = expected_entries.get(ti2) else:
                    return preflight_conflict_bool("manifest history change missing")
                var direction_ok = false
                if journal_ref.kind.as_str().equal("undo"):
                    direction_ok = preflight_entry_is_inverse(unsafe: read(tp2), unsafe: read(ep2))
                else:
                    direction_ok = preflight_entry_equal(unsafe: read(tp2), unsafe: read(ep2))
                if not direction_ok:
                    return preflight_conflict_bool("undo or redo change direction does not match history target")
                ti2 += 1
        else:
            if expected_entries.len() != 1:
                return preflight_conflict_bool("legacy undo or redo target requires one change entry")
            let ep3 = expected_entries.get(0) else:
                return preflight_conflict_bool("manifest history change missing")
            let ce3 = unsafe: read(ep3)
            if not ce3.path.as_str().equal(target_rec2.path.as_str()) or
                not ce3.exists_before or not ce3.exists_after:
                return preflight_conflict_bool("legacy undo or redo entry path or existence does not match target")
            var hashes_ok = false
            if journal_ref.kind.as_str().equal("undo"):
                hashes_ok = ce3.before_hash.as_str().equal(target_rec2.after_hash.as_str()) and
                    ce3.after_hash.as_str().equal(target_rec2.before_hash.as_str())
            else:
                hashes_ok = ce3.before_hash.as_str().equal(target_rec2.before_hash.as_str()) and
                    ce3.after_hash.as_str().equal(target_rec2.after_hash.as_str())
            if not hashes_ok:
                return preflight_conflict_bool("legacy undo or redo hashes do not match target record")
    let mapping_ok = try preflight_validate_entry_mapping(ref_of(project), ref_of(journal_ref), expected_entries)
    let _ = mapping_ok
    let receipt_ok = try preflight_validate_receipt(ref_of(project), ref_of(journal_ref), last_rec)
    let _ = receipt_ok
    let phase = try preflight_validate_state(ref_of(project), ref_of(journal_ref))
    let draft_ok = try preflight_validate_draft(ref_of(project), ref_of(journal_ref), phase)
    let _ = draft_ok
    let files_ok = try preflight_validate_entry_files(ref_of(project), ref_of(journal_ref), phase)
    let _ = files_ok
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
    let preflight_ok = try preflight_journal_locked(ref_of(project), ref_of(journal))
    let _ = preflight_ok
    if not journal.decision:
        # Process died before durable decision: no authored file was replaced.
        let cleaned = try cleanup_predecision_stage(
            ref_of(project), journal.entries, journal.transaction_id.as_str(),
        )
        let _ = cleaned
        return Result[bool, errors.RuntimeError].success(value = true)
    let published = try publish_entries(
        ref_of(project), journal.entries, "txn_recovery_after_publish_", 160,
    )
    let _ = published
    test_point("txn_recovery_after_publish", 190)
    let rec_state_injected = io_util.fail_if_injected("state_publish", "recovery state publication") else as failure:
        var detail = string.String.from_str(failure.message.as_str())
        failure.release()
        var recovery_err = recovery_required_preserve(detail.as_str())
        detail.release()
        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    let _ = rec_state_injected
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
    let rec_receipt_injected = io_util.fail_if_injected("receipt_publish", "recovery receipt publication") else as failure:
        var detail = string.String.from_str(failure.message.as_str())
        failure.release()
        var recovery_err = recovery_required_preserve(detail.as_str())
        detail.release()
        return Result[bool, errors.RuntimeError].failure(error = recovery_err)
    let _ = rec_receipt_injected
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
