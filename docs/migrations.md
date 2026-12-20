# Format versions and migrations

## Version rules

Every document and descriptor has an explicit format string:
`boba.project.v1`, `boba.descriptor.v1`, `boba.scene.v1`,
`boba.scenario.v1`, `boba.snapshot.v1`, plus wire protocols `boba.v1` and
`boba.runner.v1`.

Readers reject unsupported versions with actionable diagnostics rather than
silently reading newer documents lossily. Unknown fields are rejected at
document boundaries; object keys are sorted when written and arrays preserve
semantic order.

## Stable IDs

- Runtime/scene documents refer to component fields by stable descriptor IDs
  such as `hp.current`, never by Milk Tea symbol names.
- Compiler symbol keys (Milk Tea names) are kept separate in descriptor
  fields (`name` for the Milk Tea binding, `id` for persistence). Compiler
  symbol keys are never adopted as persistence IDs.
- Editing/renaming a Milk Tea field while retaining its descriptor `id`
  requires: update the Milk Tea declaration, update the descriptor binding
  `name` while keeping `id`, run `boba generate`, rebuild the game runner,
  then load existing documents. The demo exercises this with
  `Health.current -> Health.hp` and confirms the original document with
  `hp.current = 75` loads and replays successfully.
- Changing a stable ID without a migration is rejected visibly with
  `BOBA_UNKNOWN_FIELD` (demonstrated in the integration demo). Explicit
  old-to-new migration mappings and multi-document migration journals are
  M4 work, not claimed here.

## Display-only changes

Descriptions, labels, units, and source spans are kept separate from saved
document compatibility. `schema_fingerprint` excludes display-only/source
metadata; `runner_fingerprint` includes the typing/binding surface and
generator/toolchain inputs. A display-only descriptor change does not
invalidate saved documents, while binding or constraint changes require
regenerating and rebuilding the runner.

## Snapshot vs save files

Runtime snapshots (`boba.snapshot.v1`) are replay/evidence artifacts, not
long-lived save files. They contain logical state, tick, RNG state, and
stable node/component/field IDs, but no World token, addresses, allocator
generations, or raw struct bytes. M4 persistence/migration work will build on
the stable IDs and schema versions established here.
