# Boba Engine M3.5 handoff

## 1. Baseline revision

- Branch: `main`
- Baseline commit: `d95739e90ba1e09fa6f3001fad2d34ee73d9c926` (`chore: refresh package locks for BobaEngine checkout`)
- Baseline working tree: clean except pre-existing untracked `boba-engine.md` (left untouched and not included in M3.5 changes).
- Baseline verification before edits: `./tools/verify.sh` passed (33 in-language tests across 13 files; demo transcript passed).

## 2. Final revision or working-tree changes

- `HEAD` remains `d95739e90ba1e09fa6f3001fad2d34ee73d9c926`.
- All M3.5 changes are in the working tree on top of that commit (uncommitted; no commit or push was requested for this assignment).
- `git diff --stat`: 47 tracked files changed, plus the new Workshop fixture, new hardening test, five M3.5 integration scripts, `tools/memory_check.sh`, and `tools/runtime_probe/`.

## 3. Files modified

**Runtime (`packages/runtime`)**

- `src/boba/runtime/world.mt` — lifecycle transition correctness, hook handle validation, pending-destroy/reentrant destroy hardening, deferred component/transform queues, update hook pass, node-ID index, silent partial-scene rollback, linear scene/snapshot paths.
- `src/boba/runtime/scene.mt` — linear parent validation, restored error-message ownership.
- `src/boba/runtime/schema.mt` — semantic descriptor validation, cleared field `kind_name` leak.
- `src/boba/runtime/events.mt` — domain-event batch release helper.
- `tests/core_test.mt`, `tests/schema_test.mt`, new `tests/hardening_test.mt`.

**Development kernel and CLI (`packages/dev`, `apps/cli`)**

- `packages/dev/src/boba/dev/compiler_reader.mt` — isolated `mtc.inspect` wire reader, explicit live capture, legacy `mtc parse` AST reader, local-import recursion, declaration→descriptor converter with base overlay/stable-ID compatibility, provenance detection.
- `packages/dev/src/boba/dev/project.mt` — required `metadata_source` modes, stale descriptor rejection, analysis/descriptor hashes, provenance in runner fingerprint, release helpers.
- `packages/dev/src/boba/dev/authoring.mt` — recovery-first publication order, five crash points, linear draft-diff lookup.
- `packages/dev/src/boba/dev/generator.mt`, `runner_client.mt` — full provenance emission and verification, actionable missing runner/manifest errors.
- `packages/dev/src/boba/dev/discovery.mt`, `runtime_ops.mt`, `state.mt`, `scenario.mt`, `target.mt`, `operations.mt` — metadata reporting, accurate `project.check`, history-chain validation/corruption exit code, element release cleanup.
- `apps/cli/src/main.mt` — `boba generate` uses refresh loader + writer lock.
- `packages/dev/tests/compiler_reader_test.mt`, `operations_test.mt`, `project_test.mt`, `state_generator_test.mt`.

**Examples and schemas**

- `examples/lantern/` and `examples/orchard/`: annotated `schema.mt` (declarations, attributes, defaults/editability/units/actions), explicit `legacy-mtc-parse` project config, regenerated descriptors/adapters/manifests, Lantern runner rules-version consistency.
- New `examples/workshop/`: `package.toml`, `boba.project.json`, `src/workshop/{schema,rules,generated_adapter}.mt`, `src/main.mt`, descriptor, manifest, two scenes, five scenarios, `tests/rules_test.mt`.
- `schemas/boba.project.schema.json` — required `metadata_source` enum.
- Regenerated `examples/*/generated/adapter_manifest.json` and `examples/*/src/*/generated_adapter.mt`; removed checked-in `package.lock` files (ignored via `.gitignore`).

**Tooling, docs, CI**

- `tools/build.sh`, `tools/verify.sh`, `tools/demo.py`, `tools/benchmark.py`.
- New `tools/memory_check.sh`, `tools/runtime_probe/{package.toml,src/main.mt}`.
- New `tools/m35_{discovery,durability,agent_workflow,workshop,clean_bootstrap}_test.py`.
- `toolchain.env` exports pinned version/commit/target.
- `docs/m35-audit.md`, `docs/m35-handoff.md`, `docs/compiler_integration.md`, `docs/toolchain.md`, `docs/cli.md`, `docs/decisions.md`, `docs/migrations.md`, `docs/benchmarks.md`, `docs/transcripts/demo.txt`, `README.md`, `.github/workflows/ci.yml`.

## 4. Exact compiler version and revision

- Binary used: `mtc 0.39.1` (local default `~/.local/opt/mtc/0.39.1/bin/mtc`; CI uses `teefan/mt-lang` at the pinned commit and its vendored bootstrap binary).
- Pinned compiler commit/revision: `41d1498b3d67706bd47a5cc1692d0d108e7727cd` (`v0.39.1`).
- Local compiler checkout examined: the local `MTLang` checkout, `main` at `06083e8e` (post-tag LSP/refactor-baseline cleanup; no `inspect` command or inspection schema). No compiler source was modified.
- Target: `linux-x86_64`.
- C compiler: `cc (GCC) 16.2.1 20260810`; host Linux `6.18.68-1-MANJARO x86_64`, glibc 2.44.

## 5. Exact verification commands

```sh
./tools/verify.sh
./tools/memory_check.sh
./tools/demo.sh
python3 tools/benchmark.py
```

`./tools/verify.sh` runs, in order: toolchain check; `tools/build.sh`; deterministic descriptor/adapter/manifest regeneration for Lantern, Orchard, and Workshop; `mtc check` for all packages/examples/tests/runtime probe; runtime/dev/example/cross-package tests; ASan/UBSan/LeakSanitizer runs for runtime, dev, Lantern, Orchard, Workshop, and cross-package tests; `tools/memory_check.sh`; the five M3.5 Python integration suites; and the checked-in demo transcript (`python3 tools/demo.py --check docs/transcripts/demo.txt`).

Individual focused commands used during the assignment included:

```sh
source toolchain.env
"$MTC_BIN" test packages/runtime --timeout 120
"$MTC_BIN" test packages/dev --timeout 120
"$MTC_BIN" test examples/lantern --timeout 120
"$MTC_BIN" test examples/orchard --timeout 120
"$MTC_BIN" test examples/workshop --timeout 120
"$MTC_BIN" test tests -I packages/runtime/src -I packages/dev/src --timeout 120
python3 tools/m35_discovery_test.py
python3 tools/m35_durability_test.py
python3 tools/m35_agent_workflow_test.py
python3 tools/m35_workshop_test.py
python3 tools/m35_clean_bootstrap_test.py
```

## 6. Actual test counts

Final `./tools/verify.sh` result: **exit code 0**.

| Suite | Test files | Tests | Result |
|---|---:|---:|---|
| Runtime (`packages/runtime`) | 6 | 28 | 28 passed, 0 failed |
| Dev (`packages/dev`) | 6 | 13 | 13 passed, 0 failed |
| Example Lantern | 1 | 1 | 1 passed |
| Example Orchard | 1 | 1 | 1 passed |
| Example Workshop | 1 | 4 | 4 passed |
| Cross-package (`tests/`) | 1 | 1 | 1 passed |
| **In-language total** | **16** | **48** | **48 passed, 0 failed** |
| Sanitized rerun (same 48 tests with ASan/UBSan/LSan) | 16 | 48 | 48 passed, 0 leak reports |
| Demo (`tools/demo.py`) | — | 9 steps | 9 steps passed; transcript checked |
| `m35_discovery_test.py` | — | 4 groups (rename/stable ID, metadata staleness, field/module discovery, invalid declarations) | passed |
| `m35_durability_test.py` | — | 4 groups (5 crash points, conflict/idempotency/undo, invalid/stale/competing drafts, corruption/runner failure) | passed |
| `m35_agent_workflow_test.py` | — | 2 groups (discovery non-execution, full public agent workflow) | passed |
| `m35_workshop_test.py` | — | 2 checks (generic-CLI lifecycle, no fixture-specific generic code) | passed |
| `m35_clean_bootstrap_test.py` | — | 2 groups (clean generation/build, metadata invalidation/game-only rebuild/preserved files) | passed |

## 7. Failed, skipped and blocked tests

- **Failed:** 0.
- **Skipped:** 0.
- **Blocked:** live compiler inspection (`mtc.inspect.v1`) is blocked because `mtc 0.39.1` has no `inspect` command and no machine-readable inspection schema. It is not counted as passing. `legacy-mtc-parse` and `legacy-descriptor` runs report `inspection_blocked: true` and `legacy_fixture_mode: true` in project discovery/check output. The live wire reader/converter and hard-fail path are implemented and unit-tested only against a fixture wire shape; no live-compiler integration test ran.

## 8. Memory diagnostic results

- **Valgrind Memcheck** (`tools/memory_check.sh`, 10 stress cycles, normal debug build):
  - `in use at exit: 0 bytes in 0 blocks`
  - `total heap usage: 5,549 allocs, 5,549 frees, 1,128,581 bytes allocated`
  - `All heap blocks were freed -- no leaks are possible`
  - `ERROR SUMMARY: 0 errors from 0 contexts`
- **AddressSanitizer/UBSan/LeakSanitizer**: all 48 in-language tests across runtime/dev/examples/cross-package pass with `mtc test --sanitize` and leak detection enabled; no leak reports. Sanitized runtime probe ran 20 stress cycles and a 1,000-node benchmark with zero leak reports.
- **Stress RSS plateau** (normal debug build, `tools/runtime_probe`):
  - Final verify: 80 cycles, warm-up 20 → `rss_warmup_kb=6508`, `rss_final_kb=6508` (0 KB growth after warm-up; previous verify runs plateaued at 6508–6588 KB).
  - Benchmark report run: 80 cycles → `6628 KB → 6628 KB`.
  - Earlier 40-cycle run: `6528 KB → 6536 KB` (+8 KB). Variation is allocator/runtime retention at plateau; no monotonic growth observed.
  - Sanitized probe RSS is not comparable because ASan shadow memory is reserved; it is not used as a leak metric.
- **Limitations:** no allocator-level retained-capacity/high-water instrumentation; RSS plateau is an external process measurement; Valgrind coverage is the small stress workload (not the full 10k benchmark); no Massif/heap-profiler run or multi-threaded race testing (runtime is single-threaded).

## 9. Performance measurements

Full report: `docs/benchmarks.md` (host Intel i9-9900KF, Linux 6.18.68, `mtc 0.39.1`, GCC 16.2.1, debug profile, light=5 / heavy=3 samples; median and worst reported). Key final medians/worsts:

| Workload | 1,000 nodes (median / worst) | 10,000 nodes (median / worst) |
|---|---:|---:|
| `project.summary` | 16.26 / 17.24 ms | 101.72 / 110.94 ms |
| `property.inspect` | 31.27 / 36.20 ms | 265.56 / 283.00 ms |
| `scenario.run` (2-turn baseline + replay) | 345.95 / 356.85 ms | 2443.51 / 2537.91 ms |
| `draft.begin` | 78.46 / 82.38 ms | 475.44 / 479.82 ms |
| `property.set` | 51.93 / 53.92 ms | 344.35 / 348.57 ms |
| `draft.commit` | 169.29 / 170.48 ms | 1113.65 / 1162.49 ms |
| Scene instantiate (sparse) | 24.18 / 24.95 ms | 340.74 / 344.04 ms |
| Component field iteration (3 passes) | 1.51 / 1.55 ms | 15.55 / 16.58 ms |
| Snapshot create + JSON render | 6.73 / 6.85 ms | 75.85 / 76.37 ms |
| Snapshot parse + decode + restore | 10.06 / 10.16 ms | 105.50 / 107.44 ms |
| Entity create + component add (dense) | 24.22 / 25.59 ms | 344.31 / 370.88 ms |
| Entity destroy (dense) | 23.35 / 23.67 ms | 233.33 / 233.41 ms |

CLI cold build (`--no-cache`) was 1.471 s / 144 MB RSS; warm cached build 1.231 s / 187 MB RSS; `boba version` invocation median 1.68 ms / 6.7 MB RSS. Metadata-only descriptor load (`schema.describe`) median 5.83 ms; descriptor + adapter + manifest generation (`boba generate`) median 51.23 ms. Peak RSS at 10k sparse scenario execution was ~140 MB; discovery ~28 MB. The measured 10k dense entity create/destroy, snapshot/restore, and draft-diff paths are linear after the fixes above (the 10k commit median dropped from ~6.1 s to ~1.11 s).

## 10. Live compiler integration status

**Blocked — external dependency, not passing.**

Exact missing compiler capabilities in `mtc 0.39.1` (`41d1498b...`):

- No `inspect` subcommand (`mtc --help` has none).
- No machine-readable output for checked declaration types, original documentation comments, resolved user attributes, stable user IDs, and source spans.
- `mtc check --format json` emits diagnostics only (`mtc.check.v1`); `mtc debug` is human-oriented text; `mtc parse` prints AST text without documentation comments or source positions.

Minimal reproducer:

```sh
mtc --help | grep -w inspect
mtc inspect examples/lantern/src/lantern/schema.mt --format json
```

What was implemented without falsely claiming live integration:

- `compiler_reader.mt` is still the single isolation layer for compiler metadata.
- `metadata_source` is explicit in every project manifest:
  - `compiler-inspect`: calls `mtc inspect`, accepts only `mtc.inspect.v1` wire shape, converts declarations to a canonical descriptor, compares with generated descriptor (rejecting stale output), and fails hard with `BOBA_COMPILER_INSPECT_UNAVAILABLE` if unavailable. This mode is implemented and unit-tested at the wire/conversion layer but **cannot be verified live** with 0.39.1.
  - `legacy-mtc-parse`: explicit fixture-compatible fallback that runs real `mtc parse` output, discovers structs/fields/types/attributes/actions, recursively follows local module imports, overlays existing documentation/source spans when a base descriptor is present, and rejects stale or incompatible generated output. It reports `inspection_blocked: true` / `legacy_fixture_mode: true`.
  - `legacy-descriptor`: explicit checked-in descriptor fixture mode for tests and minimal fixtures; also reported as blocked/legacy.
- `boba generate` produces deterministic descriptor, adapter, and manifest with compiler/version/commit/target, metadata source, analysis path/SHA-256, descriptor path/SHA-256, schema fingerprint, runner fingerprint, dependencies fingerprint, and generator version.
- Stale descriptor/manifest/runner combinations are rejected; there is no silent fallback from `compiler-inspect` to a checked-in descriptor.

## 11. Remaining architectural risks

- **P0 compiler inspection remains unresolved.** `legacy-mtc-parse` depends on a human-oriented AST dump, lacks doc comments/source positions when no checked-in descriptor exists, supports only the primitive field types used by the fixtures (`int`, `bool`, `float`/`double`, `string.String`/`str`) plus actions/attributes, and is not a substitute for a stable compiler inspection contract. New enum definitions and arbitrary future attributes need the live compiler surface or fixture-mode extensions.
- **Descriptor regeneration without a base descriptor loses display documentation/source spans** (schema semantics, labels, descriptions, defaults, constraints and actions are still generated from annotated declarations).
- **No checked-in package lockfiles.** `mtc 0.39.1` writes absolute checkout paths into `package.lock`; committing them broke isolated checkouts and portability. Reproducibility currently relies on relative path manifests, the pinned compiler and repository revision rather than a lockfile. If future compiler versions support portable lock paths, locks can be reintroduced.
- **Durability limits:** recovery assumes POSIX local filesystem atomic rename + `fsync` on file and directory; advisory `flock` serializes cooperating writers; there is no power-loss hardware fault injection. Idempotency records are saved after a successful handler result, so a crash between commit publication and idempotency-store persistence could turn a retry into an unknown-transaction response; this is a documented residual risk. Multi-document and multi-change commits remain intentionally unsupported.
- **Runtime scope gaps:** no frame scratch arena allocator, no per-node subscription/timer registry, and `Schedule` is not integrated into a World system registry. `World.update_behavior` covers enabled update hooks only; disabled nodes and pending-destroy nodes are skipped.
- **Performance still has per-request O(n) scene/project parsing** at 10k nodes (~100–350 ms for single-request inspection/draft operations; scenario ~2.4 s). This is linear and measured, not a correctness regression; incremental caches are future work. Measurements are debug-profile only; release-profile performance is not yet measured.
- **Code shape:** `compiler_reader.descriptor_from_declarations` is a large (~700-line) single-pass converter and `world.mt` remains a large central module; both are isolated and tested, but should be split once the real compiler wire format is validated. Some document validation helpers remain duplicated between runtime scene/schema and dev document readers.
- **AI-first interface scope:** one-shot JSON CLI only; no MCP, streaming/session protocol, cancellation, deadlines, or progress events (intentionally out of scope). Trusted native runner execution assumes a trusted local project; untrusted automation would need stronger isolation.

## 12. Readiness assessment for M4

**Ready to proceed with M4 data/content work, with the P0 compiler-inspection blocker carried forward.**

The M0–M3 foundation now passes independent runtime, transaction/durability, memory, bootstrap/reproducibility, AI-workflow, and three-fixture reuse checks. Remaining limitations are explicit and bounded: compiler inspection is externally blocked (legacy discovery is explicitly marked), frame scratch/subscription APIs are not yet built, and multi-document/multi-change transaction support is still deferred to M4. If M4 work requires authoritative compiler documentation/source spans, arbitrary schema types/attributes, or portable checked-in locks, the P0 compiler change and lock-format improvement should be resolved first. M4 was **not** started automatically.
