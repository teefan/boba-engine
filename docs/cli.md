# Boba CLI and protocol

`boba` is the generic development client. It has no Lantern-, Orchard-, or
Workshop-specific code. `boba request` reads one UTF-8 JSON document from
stdin and writes one JSON document to stdout; logs and fatal invocation
messages go to stderr.

## Exit codes

| Code | Meaning |
|---:|---|
| `0` | Operation succeeded (`"ok": true`) |
| `1` | Operation rejected (validation, stale draft, missing target, capability, conflict, runner mismatch, idempotency conflict, history/staleness diagnostics) |
| `2` | Invocation failure (bad CLI usage, malformed JSON/request shape, unsupported protocol, unreadable project root, lock/capability setup failure) |
| `3` | Internal fault (for example corrupted history, insufficient legacy history evidence, unrecoverable publication state, recovery conflict, `BOBA_INTERNAL`) |

## Request envelope

```json
{
  "protocol": "boba.v1",
  "id": "req-42",
  "op": "property.set",
  "project": "lantern",
  "transaction": "draft-1",
  "expected_revision": "r1",
  "expected_draft_version": 1,
  "owner": "local",
  "idempotency_key": "optional-key",
  "args": {}
}
```

`project` is optional when a project directory is opened with `--project`;
if supplied it must match the opened project id. `transaction` and expected
version fields are validated by draft operations. Mutating transaction
operations accept a scoped `idempotency_key`: an exact repeat returns the
recorded result, while reusing a key with a different payload fails with
`BOBA_IDEMPOTENCY_CONFLICT`. Keyed `draft.batch` saves its accepted replay
record atomically with the draft in `drafts.json` (`replays` field), so
retries after crashes, later draft edits, no-op batches or draft removal
replay once; idempotency-store write failures return an error instead of a
success with lost replay data.

## Friendly commands

```sh
boba request [--project DIR] [--read-only]   # one boba.v1 request on stdin
boba generate [--project DIR]                # regenerate descriptor + adapter + manifest
boba summary [--project DIR]                 # project.summary result
boba describe TYPE [--project DIR]           # schema.describe result
boba inspect SCENE [--project DIR]           # scene.inspect result
boba scenario SCENARIO [--project DIR] [--transaction ID]
boba play [--project DIR] [--scene SCENE]    # terminal Lantern encounter (fixture command)
boba version
```

`--read-only` grants only the `observe` capability. Edit, commit, and
simulation operations fail with `BOBA_CAPABILITY` and exit code 1.

`boba generate` acquires the project writer lock, loads the project in refresh
mode, regenerates the descriptor (except in `legacy-descriptor` mode), typed
adapter, and manifest atomically/deterministically, and prints the generated
adapter and manifest paths.

## Operations

Discovery (`observe`): `capabilities`, `project.summary`, `schema.describe`,
`scene.inspect`, `property.inspect`, `scene.impact`,
`scene.override.apply_preview`, `resource.list`, `resource.inspect`,
`resource.references`, `resource.impact`, `graph.resolve`, `report.list`,
`report.get`.

Authoring: `draft.begin` (edit; optional `args.mode` = `"single"` default or
`"multi"`), `draft.batch` (edit, multi only), `property.set` (edit),
`scene.override.revert` (edit), `scene.override.apply` (edit),
`scene.variant.create` (edit), `scene.instance.make_unique` (edit),
`scene.instance.unpack` (edit), `resource.create` (edit),
`resource.duplicate` (edit), `resource.variant.create` (edit),
`resource.field.set` (edit), `resource.override.revert` (edit),
`draft.validate` (edit), `draft.diff` (edit), `draft.commit` (commit),
`draft.discard` (edit), `history.undo` (commit), `history.redo` (commit).

Runtime/evidence (`simulate`): `runtime.legal_actions`, `runtime.seed`,
`runtime.reset`, `runtime.step`, `runtime.replay`, `runtime.inspect`,
`scenario.run`, plus `project.check` delivery validation.

Use `capabilities` to retrieve the registry metadata, input/output summaries,
required capability, lock/mutation flag, idempotency, and reversibility.
`boba --help` and discovery are generated from the same registry.

Discovery operations (`capabilities`, `project.summary`, `project.check`,
`schema.describe`, `scene.inspect`, `property.inspect`, `scene.impact`,
`scene.override.apply_preview`, `resource.list`, `resource.inspect`,
`resource.references`, `resource.impact`, `graph.resolve`, `report.list`,
`report.get`)
never execute game runners. Runner execution is limited to `simulate`
operations through the configured trusted runner binary boundary; missing/stale
runner or manifest is rejected. New query and preview paths therefore work
with the game runner disabled.

`boba.project.json` may optionally declare `playable_scenes` (array of scene
IDs). Structural/schema validation and resolution run for every authored scene
document; game-specific runner invariants run only on configured playable
roots (all scene documents if omitted). Reusable fragments therefore need not
contain Lantern's complete gameplay roster. `project.summary` exposes
`playable_scenes` and discovered `resources`.

## Metadata and discovery reporting

Projects must declare `metadata_source` in `boba.project.json`:
`compiler-inspect`, `legacy-mtc-parse`, or `legacy-descriptor`.

`project.summary` includes `metadata_source`, `descriptor`, and a `metadata`
object with `{source, legacy_fixture_mode, inspection_blocked, detail,
analysis_entry, analysis_sha256, implementation_fingerprint, descriptor,
descriptor_sha256}` and fingerprints `{schema, runner, dependencies,
implementation}`. Its schema summary includes components
(IDs/names/labels/descriptions/version/field IDs) and actions.

`project.check` reports:

- `valid` — true only when the adapter manifest is valid and the runner binary
  is present (documents are loaded/validated along the way).
- `inspection_blocked`, `inspection_detail`, `metadata_source`,
  `legacy_fixture_mode`, `live_compiler_integration`
- `analysis_entry`, `analysis_sha256`, `descriptor`, `descriptor_sha256`
- `compiler_inspect` probe result `{available, status, detail}`
- `adapter_manifest` `{present, ok, message}` and `runner` `{binary, present}`
- `scene_count`, `scenario_count`, `documents_valid`

## Scene composition operations (M4.1)

Authored v2 scene documents (`boba.scene.v2`) keep `base`, local `nodes`,
`instances` (`scene` reference or private `inline` definition) and `overrides`.
A resolved flat `boba.scene.v1` scene is disposable and is never written over
authored input. See `docs/scene-composition.md` for the full contract.

### `scene.inspect` (`observe`)

Input: `{scene?, limit?}`; optional request `transaction` selects a draft
overlay. `limit` bounds returned resolved nodes and provenance entries (default
1024, clamped to 4096). Output preserves v1 fields (`scene`, `source`,
`revision`, `content_hash`, `draft_transaction`, `draft_version`) and adds:

- `format`: authored format (`boba.scene.v1` or `boba.scene.v2`)
- `document`: lossless authored view
- `resolved`: `{format, id, node_count, truncated, nodes:[{id, address:{path,node}, local_id, flat_id, origin:{document}, name, enabled, parent, components}]}`
- `provenance`, `provenance_count`, `provenance_truncated`
- `address_encoding`: reserved flat prefix and encoding rule

v1 documents retain their defaults and flat local IDs.

### `property.inspect` (`observe`)

Input: `{scene, path?, node, component, field}`; `path` defaults to `[]`
(local scene scope); optional request `transaction`. Output keeps `value` and
`schema` and adds `path`, `type`, `effective_value`, ordered `provenance`
layers (`kind`: `default`/`authored`/`override`, `document`, `owner`, `path`,
`node`, `component`, `field`, `value`, `explicit`, `masked`, `writable`,
`source:{available:false,detail}`), `masked_assignments`, `winning_layer`,
`source_document`, `writable`, `writable_scope:{document,path,node,component,field,editable,kind}`, and top-level `source` availability. Legacy
scene source coordinates are reported unavailable and never fabricated.

### `property.set` (`edit`)

Input: `{scene, path?, node, component, field, value}`; requires
`transaction`, `expected_revision`, `expected_draft_version`. For v1 scenes
(`path` must be empty) it edits the explicit local field as before. For v2
scenes it validates the resolved address and value, then writes/replaces one
override in the selected draft document, leaving source documents and sibling
instances untouched. Result keeps `scene,node,component,type,field,before,after,committed` and adds `path` and `kind: "override"` when applicable. Rejections
(`BOBA_RANGE`, `BOBA_TYPE`, `BOBA_READ_ONLY_FIELD`, `BOBA_MISSING_TARGET`)
leave the draft value, version and history unchanged.

Example request:

```json
{
  "protocol": "boba.v1", "id": "edit-west", "op": "property.set",
  "transaction": "draft-1", "expected_revision": "r1",
  "expected_draft_version": 0,
  "args": {"scene": "scene.arena", "path": ["west", "guard"],
           "node": "body", "component": "vitals",
           "field": "hp.current", "value": 60}
}
```

### `scene.override.revert` (`edit`)

Input: `{scene, path?, node, component, field}` with the same draft envelope,
transaction/version and idempotency rules as `property.set`. Removes only the
explicit override owned by the selected draft document (e.g. east's arena
override) and reveals the next inherited value without fabricating a local
value. Attempting to remove an assignment owned by another document/layer
returns `BOBA_NOT_OWNER`; a missing layer override returns
`BOBA_OVERRIDE_NOT_FOUND`. Result: `{reverted, scene, path, node, component,
type, field, before, after, removed_value, draft_version}`.

### `scene.impact` (`observe`)

Input: `{scene, path?, node?, component?, field?, value?, transaction?}`. Finds
transitive dependent documents (`dependents`). With `value` (requiring
node/component/field) it previews a hypothetical value in the selected view.
With `transaction` and no `value`, it compares the draft's authored changes to
its base snapshot. Output: `{scene, path, node, component, field, dependents,
changed, masked, changed_count, masked_count, unchanged_count}`. Each change
entry includes `scene` (root), `path`, `node`, `component`, `type`, `field`,
`before`, `after`, `source_before`, `source_after`, `masked` and (when masked)
`masked_by:{owner,path,node,component,field,value}`. No writes or runner calls.

### `scene.override.apply_preview` (`observe`)

Input: `{scene, path?, node, component, field, value, target_document?,
transaction?}`. Always preview-only: `{preview_only:true, applied:false,
cross_document, requires, destination:{scene,document_path,path,node,component,field,editable}, proposed_value, affected_fields, masked_instances, dependent_instances, override_to_remove}`. When `target_document` differs from `scene`, it reports the destination document/address, all affected/masked fields, dependent instances and the existing override that would be replaced; `requires` states `M4.3 for cross-document apply`. It never writes and never claims a two-document apply succeeded.

### `scene.instance.make_unique` (`edit`)

Input: `{scene, path}` (non-empty instance path) with draft envelope and
idempotency. Detaches the selected instance into a private `inline` definition
inside the owner document with no new file. Snapshots the whole subtree with
effective values and nested IDs/instance paths, preserves outer ID/parent and
override scope, and stops inheriting later edits from the former source.
Result: `{unique:true, scene, path, inline:true, subtree_nodes, draft_version}`.
Rejected with `BOBA_MULTI_CHANGE_UNSUPPORTED` before mutation when the draft
already contains another authored edit, with `BOBA_EXPANSION_LIMIT` beyond
inline depth bounds, or with multi-document diagnostics for paths crossing
another scene document.

### `scene.instance.unpack` (`edit`)

Input: `{scene, path}` (non-empty instance path) with draft envelope. Replaces
a referenced instance with ordinary local authored nodes carrying effective
field values, remaps internal/external parent links and remaps owner overrides
targeting inside the subtree. Result: `{unpacked:true, scene, path, node_count,
address_map:[{old_address:{path,node}, old_flat_id, new_address:{path,node},
new_flat_id}], remapped_overrides, dependent_documents, draft_version}`. If a
dependent document contains an authored reference/override path that would
also need rewriting, it rejects with `BOBA_OUTSIDE_REFERENCE` and lists
`dependent_documents` and `conflicting_documents`; no partial write occurs.

### `draft.validate`, `draft.diff`, `draft.commit`, `history.undo`

`draft.diff` and `draft.validate` return grouped `documents`, `changes` and
`source_changes` (typed authored source operations including creation kinds
`resource.create`, `resource.duplicate`, `resource.variant.create`,
`scene.variant.create` and apply kinds) separately from
`effective_changes`/`indirect_effective_changes` and
`effective_change_count` (resolved field consequences across draft scenes).
`change_count` counts source operations; `changed_document_count` counts
distinct source documents. `draft.validate` adds `coverage` (`documents`, `resources`,
`changed_documents`, `affected_playable_roots`), `affected_playable_roots`,
`evidence_identity`, and `evidence` containing `schema_fingerprint`,
`runner_fingerprint`, per-document `scene/path/base_hash/current_hash`,
`resource_documents`, `resources_fingerprint`, `roots`, `scenario_identity`,
`executable_identity` and `changeset_fingerprint`.

`draft.commit` preserves the one-change guard for independent edits, validates
and rechecks all committed scene hashes and the scene file set under the
writer lock before publication (external dependency changes or added/removed
scene documents return `BOBA_STALE_DEPENDENCY`; external edits to the owning
document return `BOBA_CONFLICT`), and stores authored before/after document
forms in durable history. `history.undo` restores the exact authored document
(override, revert, make-unique or unpack) and records an inverse revision;
old v1 `drafts.json` and `state.json` history entries without the new optional
fields remain readable.

## Atomic transactions (M4.3)

M4.3 adds explicit multi-mode drafts, ordered batch edits, creation/variant
operations, scene override promotion, durable multi-document publication and
transaction-wide undo/redo. See `docs/transactions.md` for the full state
machine, crash matrix and examples.

- `draft.begin` accepts `args.mode` (`"single"` default or `"multi"`; unknown
  modes reject `BOBA_DOCUMENT_FIELD`). Response includes `mode`, `transaction`,
  `base_revision`, `base_*_fingerprint`, and `draft_version`/`version` (`0`).
- `draft.batch` takes `{operations:[{op,args}]}` with request `transaction`,
  `expected_revision`, `expected_draft_version` and optional
  `idempotency_key`. Children apply in order to an isolated candidate; the
  draft is saved and version-bumped once only on total success. Per-child
  failures return `operation_index`, `index`, `operation`, qualified `address`,
  `code`, `message` and `cause`; final-state failures add `phase:"final_state"`
  and `involved_operations`. Keyed accepted batches persist replay records
  in `drafts.json` atomically with the mutation (including no-op batches);
  see `docs/transactions.md`. Allowed children: `property.set`,
  `scene.override.revert`, `scene.override.apply`, `scene.variant.create`,
  `resource.field.set`, `resource.override.revert`, `resource.create`,
  `resource.duplicate`, `resource.variant.create`. Nested batches, commit,
  history, runtime/scenario, observe and unknown ops reject
  (`BOBA_CHILD_OP_FORBIDDEN`/`BOBA_UNKNOWN_OP`).
- `draft.diff` groups source changes under `documents:[{path,kind,stable_id,
  changes}]` alongside `source_changes`/`changes`, and lists
  `indirect_effective_changes`/`effective_changes` separately.
- `draft.validate` adds `coverage`, `affected_playable_roots`,
  `evidence_identity`, and evidence fields `scenario_identity`,
  `executable_identity`, `changeset_fingerprint`.
- `resource.create` (`{id,type,path,fields?}`), `resource.duplicate`
  (`{source,id,path}`), `resource.variant.create` (`{id,base,path,fields?}`)
  and `scene.variant.create` (`{id,base,path,overrides?}`) require a multi
  draft, validate safe content-root destinations/IDs/types/bases/cycles and
  create no authored file before commit. Duplicates copy current effective
  values independently preserving typed references; variants store only base
  link, explicit differences and required metadata.
- `scene.override.apply` (`{scene,path?,node,component,field,target_document,
  value?}`) promotes the selected explicit source override into an existing
  upstream layer owned by `target_document` and removes exactly that source
  override. Preview responses keep legacy fields and add
  `destination_assignment`, `source_override_to_remove` and
  `compound_preview`; stale preview values are rejected (`BOBA_STALE_VALUE`).
- `draft.commit` on a multi draft validates a fresh candidate, rechecks
  revision/draft version/file sets/scenario identity/destinations under the
  publication lock, and publishes all documents as one revision/undo unit via
  `boba.transaction.v1` journal with a replayable receipt. `history.undo` /
  `history.redo` reverse/reapply the whole logical transaction as a new
  monotonic revision; a normal commit clears the redo branch. New single-mode
  commits are recorded as structured one-entry transactions in the same
  chronological history, and pre-upgrade legacy records/undo records remain
  navigable from stored evidence (insufficient evidence returns
  `BOBA_HISTORY_CORRUPT` without mutation; it never skips an older edit).
  Recovery preflights the whole journal/state/history/draft/receipt/file
  relationship read-only before any write: inconsistent evidence returns
  `BOBA_RECOVERY_CONFLICT` preserving journal/staging; post-decision I/O or
  sync failures return `BOBA_RECOVERY_REQUIRED` preserving recovery evidence
  and converge on the next request after the fault is cleared.
- Boba requests acquire shared project locks for reads and exclusive for
  writes; pending recovery upgrades to exclusive before serving data. Journal,
  recovery-guarantee and external-reader details are in `docs/transactions.md`.
- Report freshness (`report.get`/`report.list`) resolves the current scenario
  by stable ID without executing gameplay and returns `stale_reasons` /
  `staleness.reasons` such as `scenario_seed_changed`,
  `scenario_actions_changed`, `scenario_assertions_changed`,
  `scenario_target_changed`, `scenario_missing`, `scenario_invalid`,
  `resource_changed`, `scene_changed`, `draft_missing`,
  `draft_version_changed`, `schema_fingerprint_changed`,
  `runner_fingerprint_changed`, `target_changed`.

## Typed resources (M4.2)

Resource documents live in `*.resource.json` under content roots with strict
`boba.resource.v1` format (`schemas/boba.resource.schema.json`). Resource
types are discovered from Milk Tea `@[boba_resource(...)]` structs through the
descriptor; component/resource fields marked `@[boba_resource_ref(type_id =
"...")]` have field kind `reference` and typed values `{"$asset": "asset.id"}`.
Variant documents use `base` and explicit assignments; base cycles, type
mismatches, missing fields/references, invalid values and cyclic strong
references are rejected. See `docs/resources.md` for the full contract,
tutorial, lifetimes, provenance, snapshot identity and failure semantics.

### `resource.list` (`observe`)

Input: `{type?, offset?, limit?, transaction?}`; `offset >= 0`, `limit` default
1024 clamped to 4096. Output: `{resources:[{id,type,source,has_base,base?,
field_count}], total, offset, limit, truncated, complete}`. Deterministic file
order; pagination never silently omits entries (`truncated` tells the caller).

### `resource.inspect` (`observe`)

Input: `{resource, transaction?}`. Output includes `resource`, `type`,
`type_version`, `schema_version`, `source`, `content_hash`, `resolved_hash`,
`authored`, and `resolved` (`fields`, per-field `provenance` layers with
`kind`/`owner`/`value`/`explicit`/`masked`/`writable`, and `editable` flags).
Missing assets return `BOBA_RESOURCE_MISSING_REFERENCE`.

### `resource.references` (`observe`)

Input: `{resource, direction?: "both"|"dependencies"|"dependents", transitive?:
bool, depth?: 1..32, limit?: 1..4096, transaction?}`. Output: `{resource,
direction, transitive, depth, limit, dependencies, dependent_resources,
dependent_scenes, dependents, edges, authored_edges, effective_edges,
truncated, complete, roots_covered, total_edges_selected}`. Edges qualify
source/destination, source document, scene root, resolved instance path, node,
component, field, expected/actual destination type, edge kind and
`reference_kind` (`authored`, `effective`, or `structural`). Nested, inherited
and inline scene references are included. Unresolvable covered roots return
`BOBA_ANALYSIS_INCOMPLETE` with `root`, `cause` and `failures`; never a
successful empty result.

### `resource.impact` (`observe`)

Input: `{resource, field, value, transaction?}`. Decodes and validates a
temporary candidate overlay without writing. Output: `{resource, type, field,
proposed_value, assignment, effective, changed_effective_fields,
masked_inheritance, changed_consumers, masked_consumers, structural_consumers,
unresolved_dependencies, gameplay_measured:false, evidence_status:
"structural_preview_not_gameplay", analysis_complete, root_scopes,
roots_covered}`. Changed, masked and merely structural consumers are distinct;
`gameplay_measured` is always false for previews. Unresolved analysis returns
`BOBA_IMPACT_INCOMPLETE` with root/cause/failures.

### `resource.field.set` (`edit`)

Input: `{resource, field, value}` with `transaction`,
`expected_revision`, `expected_draft_version` and optional `idempotency_key`.
Enforces type/range/editability and typed reference existence/type; mutates one
authored field in the selected draft resource only. Output: `{resource, type,
field, before, after, had_explicit_assignment, committed:false, kind:
"resource.field.set", draft_version}`. Rejections leave bytes/version
unchanged.

### `resource.override.revert` (`edit`)

Input: `{resource, field}` with draft envelope. Removes exactly one explicit
variant assignment so inheritance resumes. Output: `{reverted:true, resource,
type, field, before, after, removed_value, kind:"resource.override.revert",
draft_version}`. Other-owner/base assignments reject with `BOBA_NOT_OWNER` or
`BOBA_OVERRIDE_NOT_FOUND`.

`property.set` on scene reference fields validates typed asset references
(including nested v2 paths). `draft.diff`/`draft.validate` include resource
source/effective changes and evidence (`resource_documents`,
`resources_fingerprint`); `draft.commit` supports one resource document per
commit, rechecks scene+resource hashes/file sets, persists authored before/after
resource history and crash-recovers; `history.undo` revalidates resource
catalogs/references and dependent playable roots before restoring. Runtime and
scenario requests carry a deterministic `boba.resources.v1` snapshot and its
fingerprint; old snapshots after resource content changes reject with
`BOBA_STALE_RESOURCE_SNAPSHOT`; reports remain readable with `stale:true`.

## Stable error codes

| Family | Codes |
|---|---|
| Request | `BOBA_PROTOCOL`, `BOBA_MALFORMED`, `BOBA_UNKNOWN_OP`, `BOBA_PROJECT_MISMATCH`, `BOBA_CAPABILITY`, `BOBA_QUOTA`, `BOBA_IO`, `BOBA_INTERNAL` |
| Documents | `BOBA_JSON_SYNTAX`, `BOBA_DUPLICATE_KEY`, `BOBA_FORMAT_VERSION`, `BOBA_DOCUMENT_FIELD`, `BOBA_DOCUMENT_TYPE`, `BOBA_DUPLICATE_ID`, `BOBA_LIMIT`, `BOBA_SCHEMA_FIELD`, `BOBA_SCHEMA_DUPLICATE`, `BOBA_SCHEMA_UNSUPPORTED` |
| Compiler/metadata | `BOBA_METADATA_SOURCE`, `BOBA_COMPILER_INSPECT_UNAVAILABLE`, `BOBA_COMPILER_PARSE_FAILED`, `BOBA_COMPILER_SCHEMA`, `BOBA_COMPILER_SCHEMA_UNSUPPORTED`, `BOBA_STALE_DESCRIPTOR`, `BOBA_STABLE_ID_CHANGED`, `BOBA_ATTRIBUTE_MISSING`, `BOBA_ATTRIBUTE_ARGUMENT` |
| Schema/value | `BOBA_UNKNOWN_TYPE`, `BOBA_UNKNOWN_FIELD`, `BOBA_MISSING_FIELD`, `BOBA_TYPE`, `BOBA_RANGE`, `BOBA_ENUM_VALUE`, `BOBA_READ_ONLY_FIELD`, `BOBA_DUPLICATE_COMPONENT`, `BOBA_MISSING_REQUIREMENT`, `BOBA_COMPONENT_CONFLICT` |
| Composition/resources | `BOBA_MISSING_REFERENCE`, `BOBA_INHERITANCE_CYCLE`, `BOBA_INSTANCE_CYCLE`, `BOBA_OVERRIDE_CONFLICT`, `BOBA_INVALID_PARENT`, `BOBA_EXPANSION_LIMIT`, `BOBA_RESERVED_ID`, `BOBA_OUTSIDE_REFERENCE`, `BOBA_RESOURCE_TYPE`, `BOBA_RESOURCE_MISSING_REFERENCE`, `BOBA_RESOURCE_BASE_TYPE`, `BOBA_RESOURCE_WRONG_TYPE`, `BOBA_RESOURCE_CYCLE`, `BOBA_STALE_RESOURCE_SNAPSHOT`, `BOBA_ANALYSIS_INCOMPLETE`, `BOBA_IMPACT_INCOMPLETE`, `BOBA_MISSING_RECIPE_BINDING`, `BOBA_AMBIGUOUS_RECIPE_SOURCE` |
| Draft/transactions | `BOBA_UNKNOWN_TRANSACTION`, `BOBA_STALE_REVISION`, `BOBA_STALE_DRAFT`, `BOBA_STALE_SCHEMA`, `BOBA_STALE_DEPENDENCY`, `BOBA_NOT_OWNER`, `BOBA_CONFLICT`, `BOBA_OVERRIDE_NOT_FOUND`, `BOBA_EMPTY_TRANSACTION`, `BOBA_MULTI_DOCUMENT_UNSUPPORTED`, `BOBA_MULTI_CHANGE_UNSUPPORTED`, `BOBA_STALE_VALUE`, `BOBA_IDEMPOTENCY_CONFLICT`, `BOBA_NOTHING_TO_UNDO`, `BOBA_NOTHING_TO_REDO`, `BOBA_HISTORY_CORRUPT`, `BOBA_RECOVERY_CONFLICT`, `BOBA_RECOVERY_REQUIRED`, `BOBA_DRAFT_MODE_REQUIRED`, `BOBA_CHILD_OP_FORBIDDEN` |
| Runner/evidence | `BOBA_RUNNER_MISSING`, `BOBA_RUNNER_MISMATCH`, `BOBA_RUNNER_FAILED`, `BOBA_SCENARIO_ASSERTION`, `BOBA_SNAPSHOT_REPLAY`, `BOBA_INVARIANT` |

A range rejection includes `target`, `actual`, `minimum`, and `maximum`, e.g.
`BOBA_RANGE` for `101` on `Health.hp.current` with limits `0..100`.
Property validation diagnostics carry the stable target array
`[scene, node, component, field]`.

## Authoring workflow example

```sh
# Discovery (Lantern)
echo '{"protocol":"boba.v1","id":"1","op":"project.summary"}' |
  ./build/boba request --project examples/lantern

# Begin a draft
echo '{"protocol":"boba.v1","id":"2","op":"draft.begin","expected_revision":"r1"}' |
  ./build/boba request --project examples/lantern
# response.result.transaction = "draft-1", draft_version = 0

# Edit one field
echo '{"protocol":"boba.v1","id":"3","op":"property.set","transaction":"draft-1",
       "expected_revision":"r1","expected_draft_version":0,
       "args":{"scene":"scene.lantern","node":"hero","component":"vitals",
               "field":"hp.current","value":75}}' |
  ./build/boba request --project examples/lantern

# Validate/diff, simulate draft-specific gameplay, inspect evidence
echo '{"protocol":"boba.v1","id":"4","op":"scenario.run","transaction":"draft-1",
       "args":{"scenario":"scenario.edited"}}' |
  ./build/boba request --project examples/lantern

# Commit with conflict protection and idempotency
echo '{"protocol":"boba.v1","id":"5","op":"draft.commit","transaction":"draft-1",
       "expected_revision":"r1","expected_draft_version":1,
       "idempotency_key":"commit-1"}' |
  ./build/boba request --project examples/lantern

# Undo creates a new revision with the inverse change
echo '{"protocol":"boba.v1","id":"6","op":"history.undo","expected_revision":"r2"}' |
  ./build/boba request --project examples/lantern
```

Workshop uses the same commands with its own project directory, schema IDs,
actions (`AddMaterial`, `StartCraft`, `AdvanceTick`, `CancelCraft`), scenes,
and scenarios.

## Reports, causal events, and divergence

`scenario.run` returns a report and saves it under `.boba/reports/`. Read it
again with `report.get` (`{"args":{"report":"report-1"}}`) or list with
`report.list`; reports carry a `stale` flag and machine-readable `stale_reasons` when their
draft version, document hash, schema fingerprint, runner fingerprint, scenario
content identity/target/seed/actions/assertions, or resource content no longer
matches (checked without executing gameplay).

Each turn has `action_index`, `turn` (accepted turns completed), `accepted`,
`code`, `message`, `outcome`, and a logical `state` snapshot. The report
contains the full causal event stream. Mutation events record explicit
`before`/`after` values; `system` is `"attack"`, `"counterattack"`,
`"movement"`, `"collect"`, `"deliver"`, `"rules"`, `"crafting"`, or `"tick"`;
`parent_sequence` links caused events. A divergence report includes
`first_divergent_action`, `first_divergent_turn`, and
`minimal_failing_actions`. Scenario runs with actions replay the remainder
from the first turn's saved snapshot in a fresh World and report
`snapshot_replay.matched`; logical snapshots exclude World tokens and memory
addresses.

## Trusted runner

Examples build a game-specific headless runner
(`examples/lantern/build/lantern-runner`,
`examples/orchard/build/orchard-runner`,
`examples/workshop/build/workshop-runner`) from the generated adapter and game
rules. The CLI sends a `boba.runner.v1` request through a temporary request
file and captures stdout separately from stderr. Before invoking, it verifies
the checked-in adapter manifest (provenance, schema/runner fingerprints,
adapter hash) and requires the runner's `build_identity` and
`schema_fingerprint` to match the project. A stale runner or schema fails with
`BOBA_RUNNER_MISMATCH`; a missing binary fails with `BOBA_RUNNER_MISSING`. The
runner never imports the development kernel and never writes source files.

## Capabilities and security boundary

- Source text and project documents are treated as untrusted data: document
  paths are relative and confined to the project root and declared content
  roots; traversal and symlink escapes are rejected.
- JSON parsing is strict (duplicate keys rejected with line/column), depth
  and item counts are bounded, and document/request byte sizes are capped.
- Native code execution is limited to explicitly configured trusted runner
  binaries under the project directory. Discovery never executes them. The
  current implementation targets trusted local projects; untrusted automation
  would additionally need an isolated execution environment with resource and
  network limits.
- Capability checks happen at the kernel dispatch boundary, not only in the
  friendly CLI.
