# Architecture decisions (M0-M3)

## Runtime storage

- `std.entity.EntityAllocator` provides generational handles. `World` wraps it
  with a per-incarnation world token and retires slots before generation wrap;
  every public access validates token, index, and generation.
- Hierarchy, local transforms, and component columns are stored in
  `std.component_table.ComponentTable` values (no second object graph).
  `std.ecs` join helpers remain compatible with the tables.
- Component metadata supports explicit `requires` and `conflicts` type lists;
  scene instantiation and runtime `add_component` validate them before
  mutating state. Duplicate component types on one node and requirement/
  conflict violations fail load before storage is published.
- Game component values live in neutral `FieldValue` field bags keyed by
  stable component/field IDs. `packages/dev` generates ordinary typed Milk Tea
  decode/validate/get/set/registration functions from a versioned descriptor;
  game rules consume the typed adapter functions.
- `std.entity` and component storage are released manually and deterministically.
  Query-scoped structural/component changes are deferred: pending destroys hide
  immediately and win over queued edits; spawns publish on flush.
- Transform composition is single-threaded and computes world matrices from
  the nearest transformed ancestor through organizational nodes. Keep-world
  reparenting fails atomically when the inverse is singular or the result
  requires shear.

## Deterministic simulation

- Turn rules use explicit integer ticks, not wall time. `World.tick` counts
  accepted turns. Rejected actions do not advance tick, mutate state, or
  consume RNG.
- RNG is `std.random`'s PCG stream tagged `pcg32-v1`; state/increment are
  serialized exactly as decimal strings so 64-bit values survive JSON.
- Snapshots serialize logical state only (tick, RNG state, node identity,
  hierarchy, transforms, components) and are restored into a new World with
  a fresh token. Snapshot replay compares canonical logical JSON, excluding
  tokens and addresses.
- The trace log is bounded (1024 entries default) and records monotonic
  sequence numbers, parent links, tick, actor, stable affected ID, source
  action, system, field, and explicit before/after strings.

## Authoring kernel

- Source documents are UTF-8 JSON parsed by one strict parser shared by
  runtime and dev: duplicate object keys, bad escapes, trailing commas,
  depth/item limits, and non-UTF-8 are rejected with locations. Rendering
  sorts object keys while preserving semantic array order. Bounds are
  32 MiB per JSON input, 65,536 items per array/object, 64 nesting levels,
  and 65,536 scene nodes; request envelopes remain capped at 4 MiB.
- One compiler reader (`compiler_reader.mt`) isolates the proposed
  `mtc.inspect` wire format and rejects unsupported major versions. Because
  `mtc 0.41.0` has no completed inspection command, M3.5 projects declare an
  explicit `metadata_source` (`compiler-inspect`, `legacy-mtc-parse`, or
  `legacy-descriptor`); examples use `legacy-mtc-parse` fixture discovery and
  report compiler integration blocked. No compiler source changes are made in
  this repository.
- Compatibility is split into `schema_fingerprint` (save/ID/kind/constraint
  compatibility) and `runner_fingerprint` (executable build identity: typed
  binding names, generated adapter inputs, game/imported implementation
  sources, transitive path-dependency/runtime sources, package build
  configuration, generator, compiler identity, target, and dependency
  resolution). Display-only metadata and source spans do not change save
  compatibility. Adapter generation is deterministic and writes through
  atomic temp-file replacement.
- Drafts are project-local JSON under ignored `.boba/` storage. Every draft
  has an owner, base revision, base file hashes, monotonic draft version, and
  a snapshot of authored documents. Property edits validate type, range,
  editability, and enum membership before mutating the draft; rejection
  leaves the draft value and version intact.
- Publication is one-document only for M2: a durable recovery record is
  written before same-filesystem atomic rename, state/history are updated
  atomically, then the draft is removed and the recovery record cleared.
  Recovery compares the target file hash to old/new hashes and reconciles
  either consistent outcome. Test crash points
  (`BOBA_TEST_CRASH_POINT=after_recovery|after_rename`) verify both
  boundaries.
- Commits check base revision, original base file hash (external edits), and
  report and reject stale competing drafts. Undo checks current values and
  file hash, then creates a new revision with the inverse change.
- M2 deliberately rejects multi-document transactions and commits containing
  more than one authored field change (`BOBA_MULTI_DOCUMENT_UNSUPPORTED`,
  `BOBA_MULTI_CHANGE_UNSUPPORTED`) until multi-change undo records are
  designed. This is recorded as a known limitation.
- Scoped idempotency records live under `.boba/idempotency.json`; exact
  retries return the recorded response and payload reuse fails visibly.

## Evidence and runners

- Generic CLI handlers never contain game rules. Lantern and Orchard are
  ordinary Milk Tea applications with their own schema, rules, content and
  runner. The generic CLI invokes the configured trusted runner process and
  never imports it.
- Runner requests embed the schema descriptor and expected fingerprints; the
  runner verifies its compiled adapter fingerprint before doing work, reports
  build identity/schema fingerprint, and rejects stale builds.
- Scenario documents declare actions, tick bounds, expected outcome/turn
  states, and expected metrics. Assertions are evaluated generically against
  logical snapshots. Reports are bound to the exact draft/document/schema/
  runner/scenario fingerprints; edits make prior evidence stale.
- `boba request` is the canonical public interface; convenience commands
  translate friendly flags into the same operation handlers.

## M3.5 hardening decisions

- **Explicit metadata modes, no silent fallback.** `boba.project.json` requires
  `metadata_source`. `compiler-inspect` is the only live path and fails hard
  with `BOBA_COMPILER_INSPECT_UNAVAILABLE` when `mtc inspect` is absent;
  `legacy-mtc-parse` and `legacy-descriptor` are explicitly marked fixture
  modes in discovery/check output. `legacy-mtc-parse` uses real `mtc parse`
  AST text, including local module recursion, and overlays checked-in
  documentation/source spans when present. It is not claimed as live compiler
  inspection.
- **Single source of truth in fixture mode.** Annotated Milk Tea declarations
  (component/field/action attributes, types, ranges, defaults, editability,
  units) drive descriptor generation in `legacy-mtc-parse`; developers do not
  hand-edit descriptor JSON for schema renames or metadata changes. Stable ID
  changes without migrations fail with `BOBA_STABLE_ID_CHANGED`.
- **Provenance and staleness.** Descriptors, generated adapters, and manifests
  include compiler version/commit/target, metadata source, analysis entry and
  SHA-256, descriptor SHA-256, schema/runner/dependency fingerprints, and
  generator version. Project loading and runner invocation reject stale or
  mismatched output rather than silently accepting checked-in metadata.
- **Clean bootstrap order.** The generic CLI builds without generated game
  modules. `boba generate` then produces descriptors/adapters/manifests, and
  game-specific runners build last. Missing generated files are recreated;
  repeated generation is byte-identical.
- **Portable dependencies instead of absolute lock files.** `mtc 0.41.0`
  renders absolute checkout paths into `package.lock`; checked-in locks broke
  isolated copies and `--locked` loaded foreign absolute roots. Boba ignores
  generated `package.lock` files and resolves relative path dependencies from
  `package.toml`. Reproducibility relies on the pinned compiler/repository
  revision; portable locks can return when supported by the compiler.
- **Runtime lifecycle and deferral semantics.** Disable/enable hooks fire only
  on actual effective-state transitions (including reparenting); pending
  destruction marks the entire subtree before callbacks; destroy callbacks
  cannot recursively double-destroy; rows/pointers are reacquired after
  callbacks. During a query, spawn, destroy, component add/remove, transform
  changes, and field sets are ordered and flushed at the documented boundary;
  flush is a no-op inside a query. `World.update_behavior` visits enabled live
  nodes in stable ID order and flushes deferred work.
- **Pointer/ownership costs.** Reentrant hook safety and failed-load rollback
  were made explicit. Owning `text` fields are cloned/released across storage
  and snapshots; scene/snapshot loaders and draft diff use ID maps to avoid
  O(n²) scans. `World.node_ids` maintains a borrowed-key index updated on
  spawn/destroy/instantiate/restore/discard.
- **History and durability validation.** State history must form a contiguous
  revision chain from `r1` matching the current revision; corruption fails
  with `BOBA_HISTORY_CORRUPT` (exit 3). Publication writes the atomic recovery
  record before the temp file, then temp → rename → state → draft removal →
  recovery clear, with crash injection at all five boundaries. Atomicity
  assumes local POSIX same-filesystem rename and `fsync`; advisory `flock`
  serializes cooperating writers.
- **Memory and performance verification.** All in-language suites run under
  ASan/UBSan/LeakSanitizer; `tools/memory_check.sh` runs Valgrind Memcheck and
  a warm-up/tail RSS stress probe. `tools/benchmark.py` records median/worst
  1k/10k sparse workloads and peak RSS with hardware, compiler, and sample
  counts. Measurements are debug-profile informational baselines, not CI
  thresholds.
- **Third fixture independence.** Workshop was added without adding any
  Workshop-specific logic to the generic CLI, runtime, dev kernel, schema
  reader, or adapter generator; it is discovered, edited, simulated,
  snapshotted, replayed, and committed through the existing public protocol.


## M3.6 correctness closeout decisions

- **History-independent metadata generation.** Compiler metadata conversion
  emits values only from current declarations/attributes, documented defaults
  (editable=true, persistent=true, transient=false, sensitive=false, empty
  description/units, version=1, custom_validation=false), current source
  paths, and toolchain configuration (`MTC_BIN` version plus `toolchain.env`
  commit/target when environment variables are unset). Previous descriptors
  are used solely for compatibility diagnostics (`BOBA_STABLE_ID_CHANGED`,
  kind changes, stale-output comparisons); they never supply fallback field or
  component metadata, source docs/spans, actions, requires/conflicts,
  compiler fields, or generator version. Clean and incremental generation are
  byte-identical for identical authoritative input.
- **Reproducible executable freshness separate from schema compatibility.**
  `implementation_fingerprint` hashes logical relative paths and contents of
  game sources, `package.toml` build configuration, and recursively resolved
  path-dependency package sources (including runtime inputs). No absolute
  paths, timestamps, or cache state enter the hash. `runner_fingerprint`
  combines it with generated adapter inputs/provenance, and
  `schema_fingerprint` remains independent. A schema-compatible but stale
  executable is rejected with structured `BOBA_RUNNER_MISMATCH`; game source
  changes require regenerating the game adapter and rebuilding the game runner,
  not rebuilding the generic CLI.
- **Side-effect-free action planning.** Lantern, Orchard, and Workshop each
  expose one side-effect-free `plan_action` used by both `legal_action_ids`
  and `apply_action`. Plans validate all component values and rules before any
  mutation or gameplay event; rejected actions preserve logical state, clock,
  RNG, and authoritative trace events. Workshop always reports
  `AddMaterial`/`StartCraft`/`AdvanceTick`/`CancelCraft` legal actions only
  when their full preflight conditions pass (wood cap, output capacity,
  disabled station, idle production, full queue, insufficient materials).
- **Structured deferred-operation reporting.** `World.flush_deferred_report`
  and `World.update_behavior_report` return applied/rejected/skipped counts and
  per-operation records with operation kind, status, error/skip code, message,
  stable entity ID, and component/field IDs. Expected destruction
  cancellations are `skipped` with `BOBA_ENTITY_DESTROYED`; no-op removals are
  `skipped` with `BOBA_NO_CHANGE`; invalid operations are `rejected` with the
  underlying runtime error code. `flush_deferred`/`update_behavior` remain
  count-returning compatibility wrappers, and flush ordering/iteration safety
  and memory ownership are preserved.
- **Pre-regeneration stale-artifact gate.** `scripts/check-generated.sh` runs
  against the freshly built generic CLI before `tools/build.sh` regenerates
  anything, backing up committed generated files and failing with an
  actionable diagnostic (while restoring the stale file) when a descriptor,
  adapter, or manifest differs or generation is nondeterministic.
- **Toolchain layout compatibility.** `scripts/check-toolchain.sh` resolves
  `std/` in both installed and vendored bootstrap layouts and verifies actual
  resolution with a minimal compile-and-run standard-library probe.


## M4.1 scene composition decisions

- **Authored vs resolved separation.** v2 authored documents keep base links,
  instances (scene references or private inline definitions) and overrides in
  `packages/runtime/src/boba/runtime/composition.mt`. Resolution produces a
  disposable flat v1 `SceneSpec` plus node metadata and ordered provenance;
  resolved output is never written over authored sources. v1 documents and
  persisted v1 drafts/history remain readable.
- **Deterministic in-memory resolution.** Catalogs are supplied by callers; the
  resolver borrows them only during resolution. Base resolves first, instances
  expand recursively with all roots attached to the containing parent (or left
  as roots), overrides apply after dependencies, and the active stack detects
  inheritance/instance/mixed cycles. Budgets bound depth, expanded nodes,
  component/override work and instance/inline expansions before allocation.
  Duplicate IDs/ambiguous shadowing, cross-instance parenting and dangling
  references fail explicitly.
- **Structured identity and address boundary.** Internal addresses are
  `(instance path, local node id)`. Root nodes preserve flat local IDs; instance
  nodes use reserved prefix `@boba:` plus injective length-prefixed path/local
  segments. Authored IDs starting with the reserved prefix are rejected
  (`BOBA_RESERVED_ID`); unpack collisions are rejected explicitly.
- **Provenance and writable ownership.** Each resolved field records ordered
  default/authored/override layers with owner document, relative path, value,
  masked flag and writability. Overrides are owned by the document layer that
  authored them; property.set writes/replaces one override in the selected
  draft document, and scene.override.revert removes only that layer (rejecting
  `BOBA_NOT_OWNER` for other owners). Legacy scene source coordinates are
  explicitly reported unavailable rather than fabricated.
- **Draft overlay, evidence and compatibility.** Selected drafts overlay their
  authored documents on the committed catalog before resolution, so editing a
  base changes untouched draft dependents while committed readers stay
  isolated. Draft documents store authored base/current forms plus edit
  metadata; history stores versioned before/after authored documents for
  exact undo of overrides, reverts and structural edits. Commit validation
  records document/base hashes, resolved playable-root hashes, schema and runner
  fingerprints, and rechecks all scene hashes and the scene file set under the
  writer lock before publication (`BOBA_STALE_DEPENDENCY`/`BOBA_CONFLICT`).
- **One-change guard for source operations.** Independent authored edits still
  reject at commit with `BOBA_MULTI_CHANGE_UNSUPPORTED`. Structural edits are
  typed source operations with inverses (`scene.instance.make_unique`,
  `scene.instance.unpack`) and reject mixed drafts before mutation.
  Make-unique snapshots the subtree into private inline content (no new file,
  preserved IDs/paths, schema recursion bounds and mutually exclusive
  scene/inline). Unpack materializes effective local nodes, returns an address
  map, remaps owner overrides/parents and rejects outside authored references
  with all dependent documents reported.
- **Discovery remains runner-free.** `scene.inspect`, `property.inspect`,
  `scene.impact` and `scene.override.apply_preview` operate on authored/resolved
  data without executing game code; `playable_scenes` separates structural
  validation of reusable fragments from game-specific runner invariants.
  Cross-document apply stays preview-only (`applied:false`) until M4.3.


## M4.2 typed resource decisions

- **Resource model boundary.** `packages/runtime/src/boba/runtime/resource.mt`
  owns pure in-memory parsing/catalogs/variants/provenance/snapshots and
  reference validation; no filesystem or compiler dependency. The compiler
  boundary only interprets generic `boba_resource` and `boba_resource_ref`
  attributes into descriptor resource types and `kind:"reference"` fields.
- **Typed references are distinct values.** `FieldKind.reference` carries an
  asset ID string internally and serializes only as `{"$asset": "id"}`; raw
  strings are rejected. Because Milk Tea 0.41.0 lacks generic asset field
  types, generated adapters expose `string.String` fields/accessors and
  existence/expected-type guarantees are enforced at runtime by catalogs,
  World instantiation, draft edits and runner snapshots (documented honestly).
- **Immutable generations and World pinning.** Each load/validated edit builds
  a new `ResourceCatalog`; `World.attach_resource_catalog` clones and pins a
  generation for its lifetime. Failed attach/instantiate leaves previous state
  intact; replacing external catalogs does not mutate existing Worlds.
- **Variants and strong references.** Variants resolve defaults → base chain →
  local explicit assignments, retain explicit equal assignments and mask
  earlier layers. Base and strong-reference cycles reject with explicit paths;
  diamonds/repeated references are allowed. Field constraints/editability reuse
  schema metadata so existing inline Recipe fields remain read-only while new
  resource definition fields are deliberately editable.
- **Shared graph identity.** Resource edges track authored vs effective
  references with source document/resource, scene root, resolved instance
  path, node, component, field, destination, expected type and edge kind.
  Edges reuse resolved owner-qualified addresses (including inherited, nested,
  repeated-path and inline scene instances); `make_unique`/unpack preserve
  shared asset references. Impact previews separate changed, masked and
  structural consumers and never label inferred gameplay as measured.
- **Resource drafts, evidence and runtime snapshots.** Drafts persist authored
  resource base/current forms; commits allow one authored document change and
  recheck both scene and resource hashes/file sets under the writer lock.
  History detects resource before/after document forms by format and
  revalidates resource references/candidate catalogs and dependent playable
  roots on undo. Runners receive deterministic `boba.resources.v1` snapshots
  plus fingerprints, pin them on Worlds, verify identity on success/failure
  and reject stale snapshots; reports embed resource fingerprints and stale
  checks cover resource-only changes without rebuilding binaries.

## M4.1 review corrections (M4.2 prerequisite work)

- **First override previews.** `scene.impact`/`scene.override.apply_preview`
  now build a temporary candidate catalog using shared document edit and
  resolver logic, compare resolved roots, report explicit-equal assignments
  separately from no assignment, and match actual draft effective diffs.
- **Incomplete analysis is a failure.** Unresolvable roots during impact/
  preview produce structured `BOBA_IMPACT_INCOMPLETE` diagnostics with root,
  cause and failure lists instead of successful zero-impact reports; public
  loader rejection remains explicit.
- **Undo revalidates dependents.** `history.undo` builds a candidate catalog
  with the restored document and validates all playable roots (runner
  invariants included) before publishing; rejection preserves authored bytes,
  revision and history.
- **Unpack identity conflicts.** Unpack checks dependent overrides against
  resolved document origins and owner-qualified addresses, so unrelated
  same-named instances do not block and real nested/inherited references reject
  with owner/document identity lists.

## M4.3 atomic authoring decisions

- **Explicit multi-mode opt-in.** `draft.begin` defaults to `single` and keeps
  M4.2 single-change/one-document rejection behavior; `args.mode = "multi"`
  enables `draft.batch`, creation/variant/apply operations and atomic
  multi-document commit/undo/redo. Old drafts without `mode` load as single.
- **Candidate first, then publication.** Multi batch children apply in order to
  an isolated candidate built from one coherent committed snapshot plus the
  draft overlay. Later operations see earlier creations (create-before-use).
  Per-child errors identify operation index/address/code/cause; final-state
  validation errors identify the final phase and involved operations. Failed
  batches leave draft bytes/version/evidence/files/history unchanged. Batch
  allowlisting prevents capacity escalation (no nested batches, commit,
  history, runner or observe ops).
- **Coherent Boba readers.** All project-dependent requests take `.boba/lock`
  shared for reads and exclusive for mutations; the whole read is covered.
  Pending old recovery or journal causes upgrade to exclusive recovery then
  reload. Unmanaged external readers are explicitly not synchronized.
- **One durable decision for the whole changeset.** `boba.transaction.v1`
  stages exact new and original bytes plus manifest/state/history/receipt; an
  atomic manifest rewrite with `"decision": true` is the point of no return.
  Before it recovery discards staging; after it recovery rolls forward the
  complete state, removing only transaction-owned staging. Unknown external
  contents or corrupt staged bytes fail closed (`BOBA_RECOVERY_CONFLICT`);
  post-decision I/O failures return `BOBA_RECOVERY_REQUIRED` preserving the
  journal. Receipts close the response-loss/consumed-draft retry window.
- **Logical transaction history.** One commit revision/record carries exact
  changes bytes/hashes/existence with a transaction id. Undo/redo append new
  monotonic revisions over whole transactions, revalidate candidate
  catalogs/references/playable roots, reject externally modified created files
  or reused redo destinations, and maintain a durable redo stack cleared by a
  normal commit (not by failed commits/previews/discards). Old histories and
  single-file recovery records remain readable and honored.
- **Preview and apply separation.** `scene.override.apply_preview` remains
  read-only and preserves legacy fields while adding named source/destination
  assignments and compound preview. `scene.override.apply` recomputes the
  current source override and upstream destination and never trusts stale
  preview data.
- **Scope limits.** No general delete/bulk move/global reference rewrite,
  automatic merge, M4.4 migrations, editor UI, rendering, MCP/model
  integrations, binary packing/importers or fourth game. General cross-document
  edits require an explicit multi draft; standalone single-mode behavior and
  old clients remain intact.

## M4.3.1 transaction correctness decisions

- **One chronological history model.** New single-mode commits write one-entry
  structured `changes`/`txn_id` transactions; multi and undo/redo use the
  same structured records. Pre-upgrade records (including old undo records)
  map to deterministic synthetic legacy transaction identities and reconstruct
  exact bytes from stored document forms/values plus verified hashes; missing
  evidence fails explicitly with `BOBA_HISTORY_CORRUPT` instead of skipping.
  Single-only legacy undo toggling is preserved for backward compatibility.
- **Preflight before recovery writes.** Journal recovery validates the full
  manifest schema, revision/history relationship, undo/redo direction,
  one-to-one entry mapping/index/hashes/paths, old-versus-new state phase,
  draft/receipt ownership and all destination/staged payload evidence
  read-only before any cleanup, target rename/removal, state, draft or receipt
  write. Partial publication is accepted only with before/after destination
  hashes and verified still-needed staging.
- **Checked synchronization and honest uncertainty.** Directory open/fsync/close
  and durable/atomic writes return checked contextual errors; cleanup syncs
  affected parents and orders manifest removal safely. Post-rename manifest
  decision sync failure (or other post-decision publication failure) preserves
  journal/staging and returns `BOBA_RECOVERY_REQUIRED`; deferred cleanup never
  erases evidence based only on an in-memory durable flag. Process-crash
  convergence is tested, not physical power loss.
- **Atomic draft-batch replay.** Keyed `draft.batch` writes draft mutation and
  optional replay ledger records in one `drafts.json` atomic boundary
  (shared scope/hash/response semantics), retained across edits/removal and
  checked before draft lookup. No-op keyed batches persist replay without a
  version bump. Generic idempotency-store failures are propagated rather than
  discarded, preventing success with lost replay information.
