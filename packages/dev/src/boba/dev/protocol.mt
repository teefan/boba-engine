## Operation registry and response envelope for the boba.v1 request protocol.

import std.crypto as crypto
import std.str as text_ops
import std.string as string
import std.vec as vec

import boba.runtime.errors as errors
import boba.runtime.json as json
import boba.runtime.schema as schema_mod


public const PROTOCOL_VERSION: str = "boba.v1"


public function request_payload_hash(meta: ref[RequestMeta]) -> string.String:
    var payload = json.make_object()
    defer: payload.release()
    payload.set_string("op", meta.op.as_str())
    payload.set_bool("has_transaction", meta.has_transaction)
    payload.set_string("transaction", meta.transaction.as_str())
    payload.set_bool("has_expected_revision", meta.has_expected_revision)
    payload.set_string("expected_revision", meta.expected_revision.as_str())
    payload.set_bool("has_expected_draft_version", meta.has_expected_draft_version)
    payload.set_int("expected_draft_version", meta.expected_draft_version)
    payload.set_bool("has_owner", meta.has_owner)
    payload.set_string("owner", meta.owner.as_str())
    payload.set("args", meta.args.clone())
    var rendered = json.render_json(payload)
    defer: rendered.release()
    return crypto.sha256_to_str(text_ops.as_byte_span(rendered.as_str()))


public function idempotency_scope(meta: ref[RequestMeta]) -> string.String:
    var scope = string.String.create()
    scope.append(meta.op.as_str())
    scope.push_byte(124)
    scope.append(meta.transaction.as_str())
    scope.push_byte(124)
    scope.append(meta.idempotency_key.as_str())
    return scope


public struct OperationDef:
    id: str
    family: str
    summary: str
    capability: str
    input_schema: str
    output_schema: str
    scope: str
    needs_lock: bool
    idempotent: bool
    reversible: bool


public struct RequestMeta:
    request_id: string.String
    op: string.String
    project: string.String
    has_project: bool
    transaction: string.String
    has_transaction: bool
    expected_revision: string.String
    has_expected_revision: bool
    expected_draft_version: long
    has_expected_draft_version: bool
    owner: string.String
    has_owner: bool
    idempotency_key: string.String
    has_idempotency: bool
    args: json.JsonValue


public struct ResponseOutcome:
    response: json.JsonValue
    exit_code: int


public const OPERATION_COUNT: ptr_uint = 41z
public const OPERATIONS: array[OperationDef, 41] = array[OperationDef, 41](
    OperationDef(
        id = "capabilities", family = "discovery", summary = "List protocol and operation capabilities",
        capability = "observe", input_schema = "{}", output_schema = "{operations,protocols}",
        scope = "protocol", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "project.summary", family = "discovery", summary = "Summarize project, schema, runner and content",
        capability = "observe", input_schema = "{}", output_schema = "{id,name,schema,scenes,scenarios}",
        scope = "project", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "project.check", family = "delivery", summary = "Validate project documents and toolchain state",
        capability = "observe", input_schema = "{}", output_schema = "{valid,compiler_inspect,adapter_manifest}",
        scope = "project", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "schema.describe", family = "discovery", summary = "Describe a component type or field",
        capability = "observe", input_schema = "{type,field?}", output_schema = "{schema}",
        scope = "schema", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "scene.inspect", family = "discovery", summary = "Inspect a committed or draft scene document",
        capability = "observe", input_schema = "{scene?}", output_schema = "{scene,source,document}",
        scope = "scene", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "property.inspect", family = "discovery", summary = "Inspect one property value and its metadata",
        capability = "observe", input_schema = "{scene,node,component,field}", output_schema = "{value,schema}",
        scope = "scene", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "graph.resolve", family = "graph", summary = "Resolve a stable node id and its references",
        capability = "observe", input_schema = "{scene?,id}", output_schema = "{kind,id,references}",
        scope = "scene", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "draft.begin", family = "authoring", summary = "Begin a draft transaction from a committed revision",
        capability = "edit", input_schema = "{expected_revision?}", output_schema = "{transaction,base_revision}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "property.set", family = "authoring", summary = "Set one editable property in a draft",
        capability = "edit", input_schema = "{scene,node,component,field,value}", output_schema = "{before,after,committed}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "scene.override.revert", family = "authoring", summary = "Remove one explicit override assignment from its owner layer",
        capability = "edit", input_schema = "{scene,path?,node,component,field}", output_schema = "{reverted,removed,before,after}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "scene.instance.make_unique", family = "authoring", summary = "Detach one instance into a private inline definition",
        capability = "edit", input_schema = "{scene,path}", output_schema = "{unique,scene,path,draft_version}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "scene.instance.unpack", family = "authoring", summary = "Replace one referenced instance with local authored nodes",
        capability = "edit", input_schema = "{scene,path}", output_schema = "{unpacked,address_map,draft_version}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "scene.impact", family = "discovery", summary = "Preview transitive dependents, changed and masked instances",
        capability = "observe", input_schema = "{scene,path?,node?,component?,field?,value?,transaction?}", output_schema = "{dependents,changed,masked}",
        scope = "scene", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "scene.override.apply_preview", family = "discovery", summary = "Preview destination, affected fields and removed overrides without writing",
        capability = "observe", input_schema = "{scene,path?,node,component,field,value,target_document?,transaction?}", output_schema = "{preview_only,applied,destination,affected_fields}",
        scope = "scene", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "resource.list", family = "discovery", summary = "List typed resources in the committed or draft catalog",
        capability = "observe", input_schema = "{type?,offset?,limit?,transaction?}", output_schema = "{resources,total,truncated}",
        scope = "resource", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "resource.inspect", family = "discovery", summary = "Inspect one resource, its provenance, provenance layers and editability",
        capability = "observe", input_schema = "{resource,transaction?}", output_schema = "{resource,type,authored,resolved,content_hash}",
        scope = "resource", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "resource.references", family = "graph", summary = "Query direct or transitive resource dependencies and dependents",
        capability = "observe", input_schema = "{resource,direction?,transitive?,depth?,limit?,transaction?}", output_schema = "{dependencies,dependents,edges}",
        scope = "resource", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "resource.impact", family = "discovery", summary = "Preview one resource edit and structural consumers without executing gameplay",
        capability = "observe", input_schema = "{resource,field,value,transaction?}", output_schema = "{effective,changed_effective_fields,masked_consumers}",
        scope = "resource", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "resource.field.set", family = "authoring", summary = "Set one editable scalar or typed reference field in a draft resource",
        capability = "edit", input_schema = "{resource,field,value}", output_schema = "{resource,field,before,after,draft_version}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "resource.override.revert", family = "authoring", summary = "Remove one explicit variant assignment so inheritance resumes",
        capability = "edit", input_schema = "{resource,field}", output_schema = "{reverted,resource,field,before,after}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "draft.validate", family = "authoring", summary = "Validate draft documents and custom invariants",
        capability = "edit", input_schema = "{}", output_schema = "{valid,diagnostics,changes}",
        scope = "draft", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "draft.diff", family = "authoring", summary = "Compute the semantic draft diff",
        capability = "edit", input_schema = "{}", output_schema = "{changes,changed_document_count}",
        scope = "draft", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "draft.commit", family = "authoring", summary = "Atomically commit one changed document",
        capability = "commit", input_schema = "{expected_revision,expected_draft_version}", output_schema = "{committed,revision}",
        scope = "project", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "draft.discard", family = "authoring", summary = "Discard an uncommitted draft",
        capability = "edit", input_schema = "{}", output_schema = "{discarded}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = false,
    ),
    OperationDef(
        id = "history.undo", family = "authoring", summary = "Create a new revision with the inverse change",
        capability = "commit", input_schema = "{expected_revision?}", output_schema = "{undone_revision,revision}",
        scope = "project", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "runtime.legal_actions", family = "runtime", summary = "List legal actions for the current state",
        capability = "simulate", input_schema = "{scene?,snapshot?}", output_schema = "{actions}",
        scope = "runtime", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "runtime.seed", family = "runtime", summary = "Seed a deterministic runtime state",
        capability = "simulate", input_schema = "{scene?,seed}", output_schema = "{seed,rng}",
        scope = "runtime", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "runtime.reset", family = "runtime", summary = "Reset a scene to its initial runtime state",
        capability = "simulate", input_schema = "{scene?}", output_schema = "{outcome,final_state}",
        scope = "runtime", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "runtime.step", family = "runtime", summary = "Apply one action in a trusted World",
        capability = "simulate", input_schema = "{scene?,snapshot?,action}", output_schema = "{turns,final_state,events}",
        scope = "runtime", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "runtime.replay", family = "runtime", summary = "Replay an action sequence from a scene or snapshot",
        capability = "simulate", input_schema = "{scene?,snapshot?,actions,seed?}", output_schema = "{turns,final_state,events}",
        scope = "runtime", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "runtime.inspect", family = "runtime", summary = "Inspect logical runtime state",
        capability = "simulate", input_schema = "{scene?,snapshot?}", output_schema = "{outcome,final_state,metrics}",
        scope = "runtime", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "scenario.run", family = "evidence", summary = "Run a scenario with assertions, replay check and report",
        capability = "simulate", input_schema = "{scenario}", output_schema = "{report}",
        scope = "evidence", needs_lock = true, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "report.list", family = "evidence", summary = "List saved scenario reports",
        capability = "observe", input_schema = "{}", output_schema = "{reports}",
        scope = "evidence", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "report.get", family = "evidence", summary = "Read a saved scenario report with staleness",
        capability = "observe", input_schema = "{report}", output_schema = "{report,stale}",
        scope = "evidence", needs_lock = false, idempotent = false, reversible = false,
    ),
    OperationDef(
        id = "draft.batch", family = "authoring", summary = "Apply ordered authoring commands atomically to a multi draft",
        capability = "edit", input_schema = "{operations}", output_schema = "{transaction,mode,draft_version,operations}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "resource.create", family = "authoring", summary = "Create a typed resource definition with explicit id and destination",
        capability = "edit", input_schema = "{id,type,path,fields?}", output_schema = "{resource,type,path,created}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "resource.duplicate", family = "authoring", summary = "Create an independent copy of a resource's effective values",
        capability = "edit", input_schema = "{source,id,path}", output_schema = "{resource,source,type,path,created}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "resource.variant.create", family = "authoring", summary = "Create a linked resource variant with explicit overrides",
        capability = "edit", input_schema = "{id,base,path,fields?}", output_schema = "{resource,base,type,path,created}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "scene.variant.create", family = "authoring", summary = "Create a linked v2 scene variant with valid base and overrides",
        capability = "edit", input_schema = "{id,base,path,overrides?}", output_schema = "{scene,base,path,created}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "scene.override.apply", family = "authoring", summary = "Promote an explicit override into an upstream layer and remove the source override",
        capability = "edit", input_schema = "{scene,path?,node,component,field,target_document,value?}", output_schema = "{applied,scene,target_document,destination_assignment}",
        scope = "draft", needs_lock = true, idempotent = true, reversible = true,
    ),
    OperationDef(
        id = "history.redo", family = "authoring", summary = "Reapply the last undone logical transaction as a new revision",
        capability = "commit", input_schema = "{expected_revision?}", output_schema = "{redone,redone_revision,revision}",
        scope = "project", needs_lock = true, idempotent = true, reversible = true,
    ),
)


public function find_operation(id: str) -> Option[OperationDef]:
    var index: ptr_uint = 0
    while index < OPERATION_COUNT:
        let candidate = OPERATIONS[index]
        if candidate.id.equal(id):
            return Option[OperationDef].some(value = candidate)
        index += 1
    return Option[OperationDef].none()


extending RequestMeta:
    public editable function release() -> void:
        this.request_id.release()
        this.op.release()
        this.project.release()
        this.transaction.release()
        this.expected_revision.release()
        this.owner.release()
        this.idempotency_key.release()
        this.args.release()


public function diag_basic(code: str, message: str) -> json.JsonValue:
    var diag = json.make_object()
    diag.set_string("code", code)
    diag.set_string("message", message)
    return diag


public function diag_with_target(code: str, message: str, target: span[str]) -> json.JsonValue:
    var diag = diag_basic(code, message)
    var arr = json.make_array()
    var index: ptr_uint = 0
    while index < target.len:
        arr.push_string(unsafe: read(target.data + index))
        index += 1
    diag.set("target", arr)
    return diag


public function diag_validation(issue: schema_mod.ValidationIssue, target: span[str]) -> json.JsonValue:
    var diagnostic = diag_with_target(issue.code.as_str(), issue.message.as_str(), target)
    if issue.has_actual_int:
        diagnostic.set_int("actual", issue.actual_int)
    if issue.has_min:
        diagnostic.set_int("minimum", issue.min_int)
    if issue.has_max:
        diagnostic.set_int("maximum", issue.max_int)
    var owned_issue = issue
    owned_issue.release()
    return diagnostic


public function diagnostics_one(diag: json.JsonValue) -> json.JsonValue:
    var arr = json.make_array()
    arr.push(diag)
    return arr


public function success_response(
    request_id: str,
    revision: str,
    has_draft_version: bool,
    draft_version: long,
    result: json.JsonValue,
) -> ResponseOutcome:
    var response = json.make_object()
    response.set_string("protocol", PROTOCOL_VERSION)
    response.set_string("id", request_id)
    response.set_bool("ok", true)
    response.set_string("revision", revision)
    if has_draft_version:
        response.set_int("draft_version", draft_version)
    response.set("result", result)
    response.set("diagnostics", json.make_array())
    return ResponseOutcome(response = response, exit_code = 0)


public function failure_response(
    request_id: str,
    revision: str,
    has_draft_version: bool,
    draft_version: long,
    diagnostics: json.JsonValue,
    exit_code: int,
) -> ResponseOutcome:
    var response = json.make_object()
    response.set_string("protocol", PROTOCOL_VERSION)
    response.set_string("id", request_id)
    response.set_bool("ok", false)
    response.set_string("revision", revision)
    if has_draft_version:
        response.set_int("draft_version", draft_version)
    response.set("diagnostics", diagnostics)
    return ResponseOutcome(response = response, exit_code = exit_code)


public function failure_from_error(
    request_id: str,
    revision: str,
    has_draft_version: bool,
    draft_version: long,
    err: errors.RuntimeError,
    exit_code: int,
) -> ResponseOutcome:
    var diagnostic = diag_basic(err.code.as_str(), err.message.as_str())
    var owned_err = err
    owned_err.release()
    return failure_response(
        request_id,
        revision,
        has_draft_version,
        draft_version,
        diagnostics_one(diagnostic),
        exit_code,
    )
