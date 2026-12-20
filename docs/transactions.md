# Atomic authoring transactions and recovery (M4.3 / M4.3.1)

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
  New single-mode commits are also recorded as one-entry structured
  transactions (`txn_id` = commit revision, one exact `changes` entry) while
  keeping the legacy single-document review fields and publication behavior.
- M4.3.1 unifies single and multi history in chronological order. Records
  without `changes` (pre-upgrade histories and old undo records) are treated
  as deterministic reversible legacy transactions with synthetic identity
  `legacy:<revision>`; when targeted they reconstruct exact bytes from stored
  document forms or field values plus disk content, verifying stored hashes.
  Missing/corrupt reconstruction returns `BOBA_HISTORY_CORRUPT` (exit 3)
  without mutation rather than skipping to an older edit. Undo/redo then
  append ordinary structured records referencing that transaction identity, so
  both eras remain navigable. An old single-only history retains the legacy
  repeated-undo toggle; mixed histories follow the normal redo-stack order.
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
  Failed commits, previews, and discarded drafts do not clear it. A keyed
  retry returns the original response and never pops another undo/redo item.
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

## M4.3.1 journal preflight, synchronization, and draft retry rules

### Read-only preflight before recovery writes

Before recovery cleans staging, removes drafts, saves state/receipts or
rewrites any authored file, `preflight_journal_locked` validates the complete
pending evidence read-only:

- Manifest schema, supported kind (`commit`/`undo`/`redo`), transaction
  identity (`txn-<new_revision>`), revision transition, new-state shape and
  the last history event (revision/previous/kind/transaction identity).
- The new history event is distinguished from the original transaction it
  undoes or redoes: undo/redo records must reference an existing forward
  target and their change entries must be the exact inverse (undo) or exact
  replay (redo) of that target; legacy targets are checked by path/existence
  and swapped/stored hashes.
- Every history change has canonical project-relative destination, supported
  document kind, stable ID, existence transition and text hashes matching
  recorded hashes. Manifest entries must match history changes one-to-one in
  index and order (path, kind, ID, existence, hashes, exact transaction-owned
  stage paths); duplicate paths/indices are rejected.
- The on-disk state must be either the expected old state (prefix of new
  history, matching counters/redo state transition) or the exact new state;
  unrelated/newer state is rejected. Already-persisted new state is accepted
  for repeated recovery without appending history.
- Drafts and receipts are checked read-only: a referenced commit draft must
  belong to the transaction's old revision/mode (and remain present before
  state save), while undo/redo must not name a draft; an existing receipt at
  the manifest scope must match transaction ID/kind/request hash/response
  (unrelated receipts are never overwritten).
- Filesystem evidence accepts both old and legitimately partially published
  destinations (each destination matches its expected before or after state;
  consumed staging is acceptable when the destination already matches after).
  Every still-needed staged payload is hash-verified before the first
  remaining publication; before a durable decision destinations must still
  match before state and staged payloads are verified. Unknown target content,
  damaged staging or write-ahead history/state disagreement fails closed with
  `BOBA_RECOVERY_CONFLICT`, preserving the manifest, staging and files exactly
  across repeated recovery attempts.

### Checked synchronization and failure classes

`io_util.flush_directory` returns a checked result for directory open, fsync
and close, including path/operation context. `write_text_durable` preserves
the first meaningful error (write, fsync or close) with path context;
`create_directories_durable` syncs newly created directory chains;
`write_text_atomic` verifies temp fsync, rename and parent-directory sync and
reports a distinct post-rename sync error internally. Journal cleanup syncs
affected staging/txn directories and removes the decision-false manifest
first (discard) or the manifest last after staging cleanup (completed
transaction), so interrupted cleanup never strands a partial journal that
cannot be preflighted.

Publication ordering is: stage exact before/after payloads and sync staging
parents -> write decision-false manifest -> rename manifest with decision
true and sync transaction directory (commit point) -> per-entry atomic
target rename/removal and parent sync -> state save/dir sync -> draft removal
sync -> receipt save/dir sync -> checked staging/manifest cleanup. A failure
before decision publication returns `BOBA_IO`, removes only transaction-owned
staging and leaves the operation retryable. A post-rename failure on the
decision manifest (durability potentially uncertain) is treated as
preserving evidence and returns `BOBA_RECOVERY_REQUIRED`; the deferred cleanup
never deletes the manifest or staging merely because the in-memory durable
flag is false. Failures after decision during target publication/removal,
state/draft/receipt save or cleanup also preserve the journal and return
`BOBA_RECOVERY_REQUIRED`; once the fault is cleared the next Boba request
recovers to the complete intended state. Legacy single-document publication
using `recovery.json` follows the same honesty rules for checked directory
sync/state/draft cleanup failures.

**Process crash vs power loss:** the crash matrix uses simulated process exits
at real hooks and checks restart convergence on a trusted local filesystem.
That demonstrates process-crash consistency for Boba readers; it does not
claim physical power-loss testing. Power-loss durability still depends on the
filesystem/device honoring fsync and same-filesystem rename atomicity. Unmanaged
external readers remain unsynchronized.

### Draft batch persistence and replay retention

A keyed `draft.batch` now stores its accepted response replay record in the
same `drafts.json` (`boba.drafts.v1` optional `replays:[{scope,request_hash,
response}]`) written atomically together with the draft version/content and
sync point `draft_sync`. Scope is the existing `op|transaction|key`, request
hash uses the shared protocol payload hash (including owner/args/expectations),
and response semantics/exit codes match ordinary success responses. Replay
records are checked before draft lookup/ownership/envelope handling:

- An identical key/payload retry after a crash before persistence applies
  once; after durable persistence it returns the original accepted result
  (including for no-op batches that persist replay info without bumping the
  version or writing authored files), with exactly one version increment
  overall.
- Reusing the same scoped key with a different payload returns
  `BOBA_IDEMPOTENCY_CONFLICT` and mutates nothing.
- Replay records are retained across subsequent draft edits, discard, commit
  removal and in the same store until explicitly removed with the store; old
  stores without `replays` load with an empty ledger. Idempotent replay works
  even when the generic `idempotency.json` store is absent/failed; the generic
  writer's errors are no longer discarded (operations and transaction dispatch
  propagate failure rather than reporting ordinary success with lost replay
  information).
- Concurrent duplicate requests serialize on the project writer lock; one
  applies and the other replays, so create operations are not duplicated.

Test-only crash points `draft_batch_before_persist` (exit 100) and
`draft_batch_after_persist` (exit 101) sit around the single atomic drafts
write; `BOBA_TEST_IO_FAIL_POINT=draft_batch_save` injects a draft-store write
failure before persistence, `idempotency_publish` injects a generic store
failure before writing, and `draft_sync` injects post-rename directory-sync
failure.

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
- Single-mode commits continue to use the compatible legacy `recovery.json`
  publication path (now checked for sync/cleanup failures and recorded as
  structured one-entry history); multi/undo/redo use the transaction journal.
  Legacy journal/history reconstruction fails explicitly when stored evidence
  is insufficient; it never silently skips older history.
- Replay records in `drafts.json` and generic idempotency entries are retained
  without automatic expiry, matching existing idempotency retention; the
  drafts store remains subject to its 8 MiB quota. Physical power-loss
  behavior is not claimed beyond the fsync/rename assumptions above.
