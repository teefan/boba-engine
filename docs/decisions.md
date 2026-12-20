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
  `mtc 0.39.1` has no completed inspection command, projects use a checked-in
  `boba.descriptor.v1` descriptor and report compiler integration blocked.
  No compiler source changes are made in this repository.
- Compatibility is split into `schema_fingerprint` (save/ID/kind/constraint
  compatibility) and `runner_fingerprint` (typed binding names, generator,
  compiler, target, dependency versions). Display-only metadata and source
  spans do not change save compatibility. Adapter generation is deterministic
  and writes through atomic temp-file replacement.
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
