# Boba Engine

Boba is an independent Milk Tea game engine and authoring kernel built on the
pinned Milk Tea 0.41.0 toolchain. The repository implements the M0–M3 first
usable loop, M3.5 foundation hardening, M3.6 correctness closeout, M4.1 scene
composition and safe overrides, M4.2 typed resources and dependency tracking,
and M4.3 atomic authoring across scenes and resources: a generic one-shot JSON
CLI, a runtime `World`/ECS core with authored v2 scene resolution and
provenance, typed resource catalogs/variants/reference snapshots, persistent
draft transactions with validation, atomic multi-document publication,
transaction-wide undo/redo and crash recovery, deterministic trusted runners
with reproducible build identity, scenario assertions, causal event reports,
and three headless fixtures (**Lantern**, **Orchard**, and **Workshop**). M4.3
adds explicit multi-mode drafts, `draft.batch` ordered candidate edits,
resource/scene creation and variant operations, `scene.override.apply`,
versions/scenarios-aware stale-report reasons, shared/exclusive reader locking,
a durable write-ahead journal and replayable receipts, logical undo/redo over
whole transactions, and atomic cross-scene/resource acceptance demos for
Workshop and Lantern.

## Layout

| Path | Role |
|---|---|
| `packages/runtime` | `boba.runtime` library: strict JSON, values/schema, IDs, World, hierarchy, transforms, components, schedule, events/trace, snapshots, v1 scenes, authored v2 composition/resolver/provenance, typed resources/variants/snapshots |
| `packages/dev` | `boba.dev` library: isolated compiler metadata reader, project model, provenance/fingerprints, adapter generator, drafts/state/recovery/idempotency, candidate changesets, durable transaction journal/publication, logical history, runner client, scenarios/reports, operations registry |
| `apps/cli` | `boba` generic request CLI and convenience commands |
| `examples/lantern` | Lantern turn-based encounter fixture, annotated schema source, descriptor, content, scenarios, runner |
| `examples/orchard` | Orchard second fixture with different component vocabulary, text/bool fields, scenarios, runner |
| `examples/workshop` | Workshop third fixture: crafting station, inventory, recipe, production queue, deterministic ticks, scenarios, runner |
| `tests/` | Cross-package in-language tests |
| `tools/` | Build, verification, memory checks, scripted demo, M3.5/M3.6/M4.1/M4.2/M4.3 integration suites, transaction/recovery demos, scene/resource compiled consumers, benchmark probe/report |
| `docs/` | Audit/handoff reports, toolchain/compiler compatibility, CLI/protocol, transactions/recovery, decisions, migrations, benchmarks, transcript |
| `schemas/` | Published JSON Schema documents for project/descriptor/scene/resource/resource-snapshot/scenario/snapshot formats |

## Quick start

Requirements: Linux x86_64, a C compiler (`cc`), Python 3, the pinned Milk
Tea compiler, and Valgrind for memory diagnostics. `toolchain.env` pins
`mtc 0.41.0` (`MT_LANG_COMMIT=d5b7b743…`, target `linux-x86_64`); override with
`MTC_BIN=/path/to/mtc` if needed.

```sh
./tools/verify.sh     # check-toolchain, generated-artifact check, build, tests, sanitizers, memory, M3.5-M4.3 suites, consumers, demo transcript
python3 tools/m41_scene_demo.py       # nested scene composition story with fresh working files
python3 tools/m41_scene_cases_test.py # M4.1 behavior, limits, recovery, compatibility cases
python3 tools/m42_resource_demo.py    # typed resource acceptance story (A/B/C Workshop table)
python3 tools/m42_resource_cases_test.py # M4.2 behavior, regressions, recovery, genericity cases
python3 tools/m43_transaction_demo.py     # M4.3 atomic Workshop table, recovery transcript, Lantern promotion
python3 tools/m43_transaction_cases_test.py # M4.3 atomicity, retries, crash matrix, reader race, history/permission cases
./tools/demo.sh       # build and run the nine-step scripted demonstration
./tools/memory_check.sh
python3 tools/benchmark.py > /tmp/boba-benchmarks.md
./build/boba summary --project examples/lantern
```

Interactive Lantern encounter:

```sh
./build/boba play --project examples/lantern
# then type: strike / strike / quit
```

One-shot protocol example:

```sh
echo '{"protocol":"boba.v1","id":"1","op":"project.summary"}' |
  ./build/boba request --project examples/lantern
```

`./tools/build.sh` follows the clean bootstrap order: build the generic CLI
without generated game modules, run `boba generate` for each game project
(descriptor, typed adapter, manifest), then build each game-specific runner.
All game projects run through the same generic CLI and `boba.runner.v1`
trusted-runner boundary.

See `docs/cli.md` for protocol, operations, exit codes, error codes, and
authoring workflows. `docs/scene-composition.md` is the M4.1 tutorial and
contract for v2 authored scenes, inheritance/override ordering, provenance
chains, address encoding, ownership/cleanup, detach operations and limitations.
The composition fixture lives in `examples/lantern/composition/` and is
installed into a temporary project by the M4.1 demo/case scripts so the
original Lantern encounter and transcript are unchanged.
`docs/resources.md` is the M4.2 tutorial and contract for typed resources,
variants, reference semantics, lifetimes, snapshots, public operations and
failure handling. Resource fixtures and their Workshop scenes live in
`examples/workshop/m42/` and are installed into temporary projects by the M4.2
demo/case scripts and the compiled resource consumer.
`docs/transcripts/demo.txt` is generated by `tools/demo.py` and checked by the
verification gate.
`docs/transactions.md` is the M4.3/M4.3.1 tutorial and contract for multi-mode
drafts, `draft.batch`, creation/variant/apply-to-base operations, the durable
journal and commit point, read-only recovery preflight, checked synchronization
and honest I/O failure handling, atomic draft-batch retries, unified
chronological history with legacy compatibility, coherent reader locking,
transaction-wide undo/redo, and limitations. `docs/m431-handoff.md` records the
M4.3.1 correctness fixes and verification evidence.

## Compiler metadata modes

The released pin `mtc 0.41.0` has no `mtc inspect` command; a locally built
candidate compiler from the Milk Tea work branch adds `mtc inspect` and the
neutral `mtc.inspect.v1` surface. Every `boba.project.json` declares an
explicit `metadata_source`:

- `compiler-inspect` — live `mtc.inspect.v1` acquisition/conversion (modules,
  declarations, structured types, validated typed attribute arguments, docs
  and source ranges); fails hard if the selected compiler command, schema, or
  metadata is unavailable or malformed (no silent fallback, no `parse` call).
- `legacy-mtc-parse` — explicit legacy fixture mode using real `mtc parse`
  AST text to discover declarations/attributes/actions and regenerate
  descriptors/adapters for the pinned released compiler. Reported as
  `inspection_blocked: true` and `legacy_fixture_mode: true`.
- `legacy-descriptor` — explicit checked-in descriptor fixture mode for minimal
  tests; also reported blocked/legacy.

The released toolchain pin in `toolchain.env` is unchanged.  Candidate testing
uses an explicit opt-in path (`BOBA_CANDIDATE_MTC` / `MTC_BIN` override with
matching std verified and binary identity recorded); see
`docs/toolchain.md` and `docs/compiler_integration.md`.  Run
`python3 tools/compiler_inspect_test.py` with the candidate selected to
exercise live inspection on Lantern, Orchard and Workshop.

Strict JSON numeric fidelity, duplicate/key/UTF-8/depth rules, locale
independence and the shared Milk Tea backend migration are documented in
`docs/json.md`.  Run `python3 tools/json_shared_migration_test.py` with a
candidate compiler whose std contains `std.json.strict` to replay the
compatibility fixtures and shared-backed Boba suites.

Durable replacement/sync/lock primitives and the staged shared
`std.fs.durable` migration are documented in `docs/durable-fs.md`.  Run
`python3 tools/durable_shared_migration_test.py` with the candidate compiler
to overlay the shared backend and execute Boba's full verification, including
the M4.3 crash matrix, reader isolation, retries, sanitizers and memory checks.

Typed JSON serialization (`std.json.codec`) for Boba's `ResolvedResource`
transfer record is staged in `packages/runtime/candidate/boba/runtime/typed_transfer.mt`
and validated with `tools/typed_json_transfer_test.mt`; run
`python3 tools/typed_json_migration_test.py` with the candidate compiler.  See
`docs/typed-json.md` for the codec shape, ownership cleanup, error paths and
local evidence.

Generated descriptors, adapters, and manifests carry compiler, target,
metadata source, analysis/descriptor hashes, schema/implementation/runner/
dependency fingerprints, and generator version. Generated metadata is
history-independent (clean and incremental generation are byte-identical);
stale, mismatched, or stale-runner output is rejected.
See `docs/compiler_integration.md`, `docs/toolchain.md`, and
`docs/m35-handoff.md` for exact limitations.

## Milestone scope

Implemented: M0 bootstrap, M1 runtime, M2 authoring kernel, M3 agent proof,
M3.5 foundation hardening (audit report in `docs/m35-audit.md`, handoff in
`docs/m35-handoff.md`), M3.6 correctness closeout (handoff in
`docs/m36-handoff.md`), M4.1 scene composition and safe overrides (tutorial
in `docs/scene-composition.md`, handoff in `docs/m41-handoff.md`), and M4.2
typed resources and dependency tracking (tutorial in `docs/resources.md`,
handoff in `docs/m42-handoff.md`), and M4.3 atomic authoring across scenes and
resources (tutorial/contract in `docs/transactions.md`, handoff in
`docs/m43-handoff.md`). Save-game migration (M4.4), presentation, graphical
editor, binary packing/importers and advanced assets are intentionally
deferred. Live compiler inspection (`mtc inspect`) remains an unresolved
external blocker in 0.41.0; all fallback metadata modes are explicit and
reported.
