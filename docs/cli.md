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
| `3` | Internal fault (for example corrupted history, unrecoverable publication state, recovery conflict, `BOBA_INTERNAL`) |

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
`BOBA_IDEMPOTENCY_CONFLICT`.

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
`scene.inspect`, `property.inspect`, `graph.resolve`, `report.list`,
`report.get`.

Authoring: `draft.begin` (edit), `property.set` (edit), `draft.validate`
(edit), `draft.diff` (edit), `draft.commit` (commit), `draft.discard`
(edit), `history.undo` (commit).

Runtime/evidence (`simulate`): `runtime.legal_actions`, `runtime.seed`,
`runtime.reset`, `runtime.step`, `runtime.replay`, `runtime.inspect`,
`scenario.run`, plus `project.check` delivery validation.

Use `capabilities` to retrieve the registry metadata, input/output summaries,
required capability, lock/mutation flag, idempotency, and reversibility.
`boba --help` and discovery are generated from the same registry.

Discovery operations (`capabilities`, `project.summary`, `project.check`,
`schema.describe`, `scene.inspect`, `property.inspect`, `graph.resolve`,
`report.list`, `report.get`) never execute game runners. Runner execution is
limited to `simulate` operations through the configured trusted runner binary
boundary; missing/stale runner or manifest is rejected.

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

## Stable error codes

| Family | Codes |
|---|---|
| Request | `BOBA_PROTOCOL`, `BOBA_MALFORMED`, `BOBA_UNKNOWN_OP`, `BOBA_PROJECT_MISMATCH`, `BOBA_CAPABILITY`, `BOBA_QUOTA`, `BOBA_IO`, `BOBA_INTERNAL` |
| Documents | `BOBA_JSON_SYNTAX`, `BOBA_DUPLICATE_KEY`, `BOBA_FORMAT_VERSION`, `BOBA_DOCUMENT_FIELD`, `BOBA_DOCUMENT_TYPE`, `BOBA_DUPLICATE_ID`, `BOBA_LIMIT`, `BOBA_SCHEMA_FIELD`, `BOBA_SCHEMA_DUPLICATE`, `BOBA_SCHEMA_UNSUPPORTED` |
| Compiler/metadata | `BOBA_METADATA_SOURCE`, `BOBA_COMPILER_INSPECT_UNAVAILABLE`, `BOBA_COMPILER_PARSE_FAILED`, `BOBA_COMPILER_SCHEMA`, `BOBA_COMPILER_SCHEMA_UNSUPPORTED`, `BOBA_STALE_DESCRIPTOR`, `BOBA_STABLE_ID_CHANGED`, `BOBA_ATTRIBUTE_MISSING`, `BOBA_ATTRIBUTE_ARGUMENT` |
| Schema/value | `BOBA_UNKNOWN_TYPE`, `BOBA_UNKNOWN_FIELD`, `BOBA_MISSING_FIELD`, `BOBA_TYPE`, `BOBA_RANGE`, `BOBA_ENUM_VALUE`, `BOBA_READ_ONLY_FIELD` |
| Draft/transactions | `BOBA_UNKNOWN_TRANSACTION`, `BOBA_STALE_REVISION`, `BOBA_STALE_DRAFT`, `BOBA_STALE_SCHEMA`, `BOBA_NOT_OWNER`, `BOBA_CONFLICT`, `BOBA_EMPTY_TRANSACTION`, `BOBA_MULTI_DOCUMENT_UNSUPPORTED`, `BOBA_MULTI_CHANGE_UNSUPPORTED`, `BOBA_STALE_VALUE`, `BOBA_IDEMPOTENCY_CONFLICT`, `BOBA_NOTHING_TO_UNDO`, `BOBA_HISTORY_CORRUPT`, `BOBA_RECOVERY_CONFLICT` |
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
`report.list`; reports carry a `stale` flag when their draft version,
document hash, schema fingerprint, runner fingerprint, or scenario hash no
longer matches.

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
