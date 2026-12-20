# Atomic authoring transactions and recovery (M4.3)

M4.3 lets one logical authoring change touch scenes and resources together:
a shared resource update, a new linked variant, and a rebinding of exactly one
scene are edited as one draft, validated together, committed as one revision
and one undo unit, and recovered or undone/re-applied as one change.

The protocol stays `boba.v1`. Multi-document work is explicit opt-in:
`draft.begin` with `args.mode = "multi"`. Without a mode (or with
`"single"`), drafts keep the M4.2 single-change rules and one-document commit
guard. Old persisted drafts without a `mode` load as `single`.

## Design note: ownership, commit point, and coherence

- **Draft data owner:** `.boba/drafts.json` owns each draft's authored
  `base`/`current` scene and resource documents (`is_new` marks created
  documents), edit metadata, `version`, and `base_scenario_fingerprint`.
  Persisted authoring files remain owned by their project paths until commit.
- **Candidate view owner:** one `CandidateBase` snapshot (committed authored
  scenes + resources loaded once) plus the selected draft overlay feeds batch
  edits, structural validation, diff, references, previews, simulation and
  history validation. New resources/documents created in a batch are visible
  to later operations in the same batch (create-before-use).
- **Publication/decision owner:** `.boba/txn/manifest.json`
  (`boba.transaction.v1`) is the durable transaction decision. Staged payloads
  and original bytes live under `.boba/txn/stage/<txn_id>/`; replayable
  responses live in `.boba/txn/receipts.json` (`boba.receipts.v1`).
- **Point of no return:** the atomic rewrite of `manifest.json` from
  `"decision": false` to `"decision": true`. Before it, no authored file has
  been replaced and recovery discards staging (old state, draft retryable).
  After it, recovery rolls the entire new state forward; a rollback is never
  claimed after that point.
- **Coherent readers:** every Boba request takes the project `.boba/lock`
  shared (`LOCK_SH`) for observation and exclusive (`LOCK_EX`) for mutation.
  A reader that sees pending old `recovery.json` or transaction journal
  releases shared access, acquires exclusive access, recovers, and then reads
  the complete new or old state. A process dying during publication releases
  its OS lock, so the next reader recovers before returning data. Unmanaged
  external readers (plain `cat`, Git, non-Boba tools) are not synchronized.
- **Retries:** batch/commit/undo/redo use scoped `idempotency_key` plus durable
  receipts. An exact retry after restart (including after a lost response or
  consumed draft) returns the recorded result; reusing a key with a different
  payload fails with `BOBA_IDEMPOTENCY_CONFLICT`.
- **Unknown file contents during recovery:** if a destination matches neither
  the expected old bytes nor the staged new bytes, or staged payload hashes
  mismatch, recovery fails closed with `BOBA_RECOVERY_CONFLICT`, leaves the
  unknown file untouched, and preserves the journal for inspection.

## Public operations

Existing operation names are reused. New M4.3 operations extend the existing
`capabilities` registry:

| Operation | Capability | Contract |
|---|---|---|
| `draft.begin` | `edit` | `{mode?: "single"|"multi", expected_revision?}` (mode is a request arg). Returns `mode`, `transaction`, `base_revision`, `version`/`draft_version`, base fingerprints. Unknown modes reject with `BOBA_DOCUMENT_FIELD`. |
| `draft.batch` | `edit` | `{operations:[{op, args}]}` with request `transaction`, `expected_revision`, `expected_draft_version`, optional `idempotency_key`. Requires a multi draft. Applies ordered children to the candidate; publishes the draft once only on total success. |
| `draft.diff` | `edit` | Groups source changes by document (`documents:[{path,kind,stable_id,changes}]`) and lists `source_changes`, `changes`, plus `indirect_effective_changes`/`effective_changes`. |
| `draft.validate` | `edit` | Structural/resource/runner validation plus `coverage` (`documents`, `resources`, `changed_documents`, `affected_playable_roots`), `affected_playable_roots`, `diagnostics`, `evidence` (`documents`, `resource_documents`, `resources_fingerprint`, `roots`, `scenario_identity`, `executable_identity`, `changeset_fingerprint`) and `evidence_identity`. |
| `draft.commit` | `commit` | Revalidates a fresh candidate, refuses stale bases/dependencies/file sets/destinations, publishes all changed documents as one revision and one undo unit, removes the draft, and records a receipt. |
| `draft.discard` | `edit` | Removes only the draft; no authored files or history change. |
| `resource.create` | `edit` | `{id, type, path, fields?}` creates a typed definition under a declared content root. |
| `resource.duplicate` | `edit` | `{source, id, path}` creates an independent copy of the source's current effective values, preserving typed references. |
| `resource.variant.create` | `edit` | `{id, base, path, fields?}` creates a linked variant storing only the base link, explicit overrides and required metadata. Inherits until an explicit override masks a change. |
| `scene.variant.create` | `edit` | `{id, base, path, overrides?}` creates a linked v2 scene variant with verified base and valid overrides. |
| `scene.override.apply` | `edit` | `{scene, path?, node, component, field, target_document, value?}` promotes the selected explicit source override into an existing upstream layer owned by `target_document` and removes exactly that source override in the same draft operation. |
| `history.undo` | `commit` | Reverses the last applied logical transaction as a new revision; validates candidate catalogs/references/playable roots; preserves redo stack. |
| `history.redo` | `commit` | Re-applies the last undone transaction as a new revision; rejects reused paths/changed external contents. |

All draft operations accept `transaction`, `expected_revision`,
`expected_draft_version`, optional `owner` and scoped `idempotency_key` as
before. New multi-document operations/rejections use the existing consistent
response envelope and diagnostics.

### Batch children and permissions

`draft.batch` itself requires `edit`. Each child is checked against the
registry and a strict allowlist; a batch cannot gain capabilities by nesting:

- Allowed children: `property.set`, `scene.override.revert`,
  `scene.override.apply`, `scene.variant.create`, `resource.field.set`,
  `resource.override.revert`, `resource.create`, `resource.duplicate`,
  `resource.variant.create`.
- Forbidden children: `draft.batch` (no nesting), `draft.commit`,
  `history.undo`, `history.redo`, `draft.discard`, runner/runtime/scenario
  operations, observe/query operations, and unknown ops
  (`BOBA_CHILD_OP_FORBIDDEN`/`BOBA_UNKNOWN_OP`).
- `--read-only` grants only `observe`; `draft.begin`, `draft.batch`, creation
  operations and `draft.commit`/`history.*` reject with `BOBA_CAPABILITY`.
- `scene.instance.make_unique`/`scene.instance.unpack` remain standalone
  single-change commands in this revision and are not accepted inside
  `draft.batch`.

### Batch semantics

- Children apply in order to an isolated candidate; later operations see
  earlier creations. Forward references to a resource created later fail
  create-before-use at the offending operation. No gameplay runner executes
  inside `draft.batch`.
- An offending child returns `operation_index`, `operation`, qualified
  `address`, `code`, `message`, and `cause`. Final-state validation failures
  identify `phase: "final_state"` and `involved_operations`.
- On any failure the old draft bytes, version, evidence, revision, history,
  authored files, and prior edits in a nonempty draft are unchanged.
- A successful nonempty batch increments draft version exactly once. A batch
  whose net source diff is empty (e.g. value changed then restored) returns
  `changed:false` without bumping the version or writing history. An explicit
  equal-value override on a v2 scene/resource remains a meaningful authored
  change because it is explicit in the authored document.
- `draft.commit` re-runs structural/resource/runner validation on a fresh
  snapshot outside the exclusive publication lock, then under exclusive lock
  rechecks revision, draft version/content, committed scene/resource/scenario
  identity and destination preconditions before the journal decision.
- Cross-document apply previews remain observe-only: `scene.override.apply_preview`
  keeps legacy `override_to_remove`, and adds named
  `destination_assignment`, `source_override_to_remove` and `compound_preview`.
  `scene.override.apply` recomputes the source value/destination itself and
  never trusts a stale preview token.

## Durable journal and crash phases

`boba.transaction.v1` manifest contains transaction id, kind
(`commit`/`undo`/`redo`), old/new revision, decision flag, draft cleanup id,
canonical receipt scope/request hash/response, complete new state/history
transition, and ordered entries with document kind, stable id, safe path,
existence before/after, hashes and staged relative paths.

Publication steps under exclusive lock:

1. Recover older old-format `recovery.json` and/or transaction journal; re-read
   state/draft; reject stale revision, draft, files, dependencies, added
   consumers/resources/scenes, scenarios and destination collisions.
2. Stage exact new bytes and original bytes in `.boba/txn/stage/<txn_id>/`,
   verify hashes, and persist `manifest.json` with `decision:false`. An error
   before this succeeds removes only transaction-owned staging.
3. Atomically rewrite `manifest.json` with `decision:true` and flush the
   transaction directory — **the durable commit decision**.
4. Publish entries in deterministic path order via atomic same-filesystem
   rename/removal, distinguishing expected old, already-new and unknown
   third-party contents.
5. Save the single new `state.json` revision/history entry (or undo/redo
   transition), remove the draft when applicable, save the receipt in
   `.boba/txn/receipts.json`, then remove transaction-owned staging and the
   manifest.

| Phase | After process death |
|---|---|
| Before durable decision (`"decision": false` or no manifest) | Old committed state; no authored file replaced; draft remains retryable; recovery discards staging. |
| Decision durable (`"decision": true`) | Recovery finishes publishing every entry, then state/draft/receipt; request retry returns one logical result. |
| All files published, bookkeeping partial | Recovery detects already-new files/removals by hash and completes bookkeeping exactly once (no duplicate history/revision). |
| Completion durable, cleanup interrupted | Retry returns existing success; recovery cleans only known transaction-owned artifacts. |
| Unknown external contents / corrupt staged bytes | Fail closed with `BOBA_RECOVERY_CONFLICT`; unknown file and journal preserved. |

**Crash vs power loss vs external readers:** the journal uses same-filesystem
atomic renames plus file and directory `fsync` on a trusted local Linux
filesystem. This proves process-crash consistency for Boba readers; power-loss
durability depends on the filesystem/device honoring fsync, and unmanaged
external readers are not isolated from observing files mid-publication. A
non-Boba reader can see a subset of files while Boba is publishing; only Boba
requests are guaranteed coherent.

## History, undo, and redo

- Each committed multi transaction creates one `CommitRecord` revision with
  `txn_id`, ordered `changes` entries containing exact before/after bytes,
  hashes and existence, plus the existing legacy fields for compatibility.
- Undo reverses the last applied logical transaction as a new monotonic
  revision (`kind:"undo"`), pushes its transaction id onto `redo_stack`, and
  validates the inverse candidate (catalog/cycles/references/playable roots)
  before publishing through the same journal. Created files are removed only
  when their bytes still match the transaction and no surviving consumer
  requires them.
- Redo re-applies the last undone transaction (`kind:"redo"`), pops the redo
  stack, rejects reused paths (`BOBA_CONFLICT`), and uses the same validation
  and journal. A keyed retry of undo/redo returns the original result rather
  than touching the next transaction.
- A new normal commit, including a single-mode commit, clears the redo branch.
  Failed commits, previews, and discarded drafts do not clear it.
- Revisions stay monotonic `r1, r2, ...`; undo/redo append new revisions and
  history entries rather than rewriting old ones. Old scene-only and resource
  history entries remain readable by snapshots/undo fallback.

## Old data compatibility

- `boba.state.v1`/`boba.drafts.v1`/`boba.recovery.v1`/`boba.idempotency.v1`
  remain accepted. New optional fields (`mode`, `base_scenario_fingerprint`,
  `is_new`, `txn_id`, `redo_of`, `changes`, `redo_stack`) are ignored when
  absent; old drafts load in `single` mode and old single-file recovery
  decisions are still honored before any new publication.
- Existing `boba.scene.v1`/`v2`, `boba.resource.v1`, descriptors, snapshots
  and reports remain valid. Snapshots without `resources_fingerprint` remain
  readable; reports lacking new reason details remain readable with `stale`
  computed from available fields.
- Incompatible formats are rejected rather than resetting a project.

## Runnable examples

### Workshop: atomic rebalance across three documents

Use an isolated copy of `examples/workshop` with the `m42` fixtures installed
(as `tools/m43_transaction_demo.py` does). Start a multi draft:

```json
{"protocol":"boba.v1","id":"begin-1","op":"draft.begin","expected_revision":"r1","args":{"mode":"multi"}}
```

Apply a batch (substitute the returned transaction id):

```json
{
  "protocol":"boba.v1","id":"batch-1","op":"draft.batch",
  "transaction":"draft-1","expected_revision":"r1","expected_draft_version":0,
  "idempotency_key":"workshop-rebalance-1",
  "args":{"operations":[
    {"op":"resource.field.set","args":{"resource":"recipe.plank","field":"recipe.wood_cost","value":4}},
    {"op":"resource.variant.create","args":{"id":"recipe.apprentice","base":"recipe.plank","path":"content/resources/apprentice.resource.json","fields":{"recipe.wood_cost":1}}},
    {"op":"property.set","args":{"scene":"scene.workshop_b","path":[],"node":"station","component":"crafting","field":"binding.recipe","value":{"$asset":"recipe.apprentice"}}}
  ]}
}
```

Then run `draft.diff`, `draft.validate`, draft scenarios/legal actions, and
`draft.commit` with `expected_revision:"r1"` and `expected_draft_version:1`.
The acceptance table is:

| View | A | B | C |
|---|---|---|---|
| Baseline / concurrent committed reader during draft | wood 1, planks 1, StartCraft legal | wood 1, planks 1, StartCraft legal | wood 0, planks 1 |
| Draft / committed after restart / redone after restart | StartCraft rejected `BOBA_INSUFFICIENT_MATERIALS`, wood 3, planks 0 | wood 2, planks 1 | wood 0, planks 1 |
| After one undo and restart | wood 1, planks 1 | wood 1, planks 1 | wood 0, planks 1 |

Exactly three authored paths change on commit (`recipe_plank.resource.json`,
new `apprentice.resource.json`, `workshop_b.scene.json`); A/C scene files and
`recipe_premium.resource.json` keep their bytes; the new variant stores only
`base` plus `recipe.wood_cost: 1` and required metadata. CLI, runner and
generated adapter hashes stay unchanged. Undo removes the created variant and
restores original binding/base bytes; redo recreates the same ID and bytes.

### Lantern: promote east's override into veteran

Fixture: `examples/lantern/composition` installed into a temporary copy of
`examples/lantern` (`target` HP 20, `veteran` override 35, `arena` east
override 45). Preview and apply:

```json
{"protocol":"boba.v1","id":"preview","op":"scene.override.apply_preview","args":{"scene":"scene.arena","path":["east","guard"],"node":"body","component":"vitals","field":"hp.current","value":45,"target_document":"scene.veteran"}}
```

Then in a multi draft batch:

```json
{"op":"scene.override.apply","args":{"scene":"scene.arena","path":["east","guard"],"node":"body","component":"vitals","field":"hp.current","target_document":"scene.veteran"}}
```

`draft.diff` shows two authored files: arena's explicit override removed and
veteran's existing upstream override changed 35→45 (even though east's
effective HP stays 45 and only loses the arena provenance layer). Commit r2:
west 45, east 45 with provenance `scene.target -> scene.veteran`, target 20.
Undo r3 restores 35/45 with `scene.target -> scene.veteran -> scene.arena` and
original bytes; redo r4 restores 45/45 with provenance
`scene.target -> scene.veteran`.

## Failure handling and stable codes

New codes added in M4.3:

| Code | Meaning / recovery |
|---|---|
| `BOBA_DRAFT_MODE_REQUIRED` | New multi operation used on a single/default draft. Use `draft.begin` with `mode:"multi"`. |
| `BOBA_CHILD_OP_FORBIDDEN` | Operation attempted inside `draft.batch` is commit/history/runtime/observe/nested batch or otherwise not allowlisted. |
| `BOBA_RECOVERY_REQUIRED` | Publication/recovery I/O failed after the durable decision; journal is preserved. Restore the filesystem condition and retry any Boba read to finish recovery. |
| `BOBA_NOTHING_TO_REDO` | `history.redo` called with an empty redo stack. |
| `BOBA_RECOVERY_CONFLICT` | Recovery found unknown external file contents, corrupt journal/staging or hash mismatch. Preserve journal and inspect the reported path; Boba fails closed. |

Existing validation/conflict/stale/idempotency codes keep their meanings
(`BOBA_RANGE`, `BOBA_TYPE`, `BOBA_READ_ONLY_FIELD`, `BOBA_OWNER`/`BOBA_NOT_OWNER`,
`BOBA_CONFLICT`, `BOBA_STALE_REVISION`, `BOBA_STALE_DRAFT`,
`BOBA_STALE_DEPENDENCY`, `BOBA_IDEMPOTENCY_CONFLICT`, `BOBA_INVARIANT`, etc.).

## Scope and limitations

- No general file deletion, bulk moves, global reference rewriting, automatic
  merge, M4.4 save-game migrations, editor UI, rendering, MCP/model
  integrations, binary packing/importers or fourth game.
- Undo removing an unchanged file created by the exact transaction is in
  scope; deleting arbitrary pre-existing files is not.
- Cross-document apply happens only through an atomic multi draft/commit with
  previews remaining non-writing; manual edits to other tools between
  validation and publication are detected by hashes/file sets and rejected.
- Batch operations are one atomic publication; external files edited while a
  draft is open reject at batch/commit with `BOBA_CONFLICT` or
  `BOBA_STALE_DEPENDENCY` rather than merging.
