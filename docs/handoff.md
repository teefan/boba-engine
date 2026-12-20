# M0-M3 handoff report

> **M3.5 update:** the foundation audit and current status are recorded in
> `docs/m35-audit.md` and `docs/m35-handoff.md`. The M3.5 pass added explicit
> metadata modes, automatic legacy AST discovery/rename verification,
> Workshop, lifecycle/deferral/memory/transaction hardening, and full
> sanitizer/Valgrind/benchmark coverage. This file remains the original M0-M3
> milestone record.

## Milestone status

- **M0 · Bootstrap — complete, with live compiler inspection blocked.**
  Independent packages (`boba.runtime`, `boba.dev`, `boba_cli`, `lantern`,
  `orchard`), strict compiler reader, checked-in descriptors, deterministic
  typed adapter generation, clean build command, toolchain pin, and CI are in
  place. `mtc inspect` is absent in 0.39.1; the fallback descriptor path is
  active and recorded in `compiler_integration.md` with a minimal reproducer.
- **M1 · Runtime — complete.** World tokens + generational handles, hierarchy,
  optional transforms, component tables, lifecycle hooks, deferred query
  changes, bounded causal trace log, domain event boundary, RNG, schedule,
  snapshot/fork, and teardown are tested. Lantern runs headless.
- **M2 · Kernel — complete for the first loop.** Versioned JSON scenes,
  descriptors, discovery, one-document draft transactions, validation,
  semantic diff, persistent CLI, idempotency, stale conflict checks, atomic
  publication with durable recovery/crash injection, and undo pass.
- **M3 · Agent proof — complete for the first fixture pair.** Draft-specific
  runners, scenario assertions, snapshot replay, causal events, budgets,
  reports with staleness, Lantern, and Orchard pass all eight demonstration
  steps via public CLI/request interfaces.

## Compatibility facts

- Pinned compiler: `mtc 0.39.1` at `41d1498b3d67706bd47a5cc1692d0d108e7727cd`.
- Host tested: Linux x86_64, GCC 16.2.1, glibc 2.44.
- Windows and wasm targets are not claimed or tested.
- Compiler inspection revision: blocked by absent `mtc inspect`; checked-in
  `boba.descriptor.v1` fallback in use.

## Reproduction

```sh
./tools/verify.sh
./tools/demo.sh
./build/boba summary --project examples/lantern
./build/boba play --project examples/lantern
./build/boba scenario scenario.baseline --project examples/lantern
```

## Actual results

- Runtime tests: 5 files, 19 tests passing (JSON, schema, scene, core,
  world/lifecycle/snapshot/fork/churn/requires-conflicts stress).
- Dev tests: 6 files, 11 tests passing (I/O, compiler wire gate, project,
  state/generator/scenario, operations end-to-end, recovery/idempotency).
- Example tests: 2 files, 2 tests passing (Lantern rules and Orchard seeded fruit restore-per-action).
- Cross-package tests: 1 file, 1 test passing.
- Demo: all eight steps pass; transcript checked at
  `docs/transcripts/demo.txt`.
- Stress in tests: 100 snapshot fork cycles, 200 spawn/destroy churn cycles,
  and seeded Orchard snapshot restore after every action; no sanitizer run
  recorded in this environment.
- Informational benchmark (`docs/benchmarks.md`, debug profile, i9-9900KF):
  CLI cold build 1.23s / warm 0.81s; discovery 10ms at 1k nodes and 90ms at
  10k sparse nodes; a 2-turn scenario with three snapshots 1.29s at 1k nodes
  and 9.68s at 10k nodes (peak RSS 142 MB). Allocator instrumentation was not
  available, so peak RSS is the `/usr/bin/time` process high-water mark.

## Known limitations and next dependencies

- Live compiler inspection (P0) awaits an `mtc inspect --format json` command.
- M2 commits accept one authored field change in one document; multi-field
  undo records and multi-document publication are deferred with explicit
  `BOBA_MULTI_CHANGE_UNSUPPORTED` / `BOBA_MULTI_DOCUMENT_UNSUPPORTED` errors.
- Reports/events are bounded but no profiler or image evidence exists yet.
- Next dependency: M4 content tools (nested scenes, overrides, resource
  catalog, dependency graph, multi-document recovery, saves and migrations) or
  the compiler P0 inspection change request, then M5 presentation.
