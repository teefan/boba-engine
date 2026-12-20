# Boba Engine M3.6 correctness closeout handoff

- **Baseline revision:** `0324e437305c784e20d8781b3d3ed5cf0df68a5d` (`feat: complete Boba Engine M3.5 foundation hardening`), working tree clean except pre-existing untracked `boba-engine.md`.
- **Implementation commit:** `2370d515cd5ccf0332e096390f914402efb827f3` (`fix: complete Boba Engine M3.6 correctness closeout`), pushed to `origin/main`.
- **Scope:** focused correctness/reproducibility fixes for the seven M3.6 findings; no M4 features, no new example games, no expansion of the temporary legacy AST parser beyond the metadata/config handling required by the findings.
- **Date:** 2026-12-20.

## 1. Toolchain / CI matrix

| Item | Value |
|---|---|
| Compiler | `mtc 0.39.1` (`mtc version` -> `mtc 0.39.1`) |
| Pinned compiler revision | `41d1498b3d67706bd47a5cc1692d0d108e7727cd` |
| Target | `linux-x86_64` |
| Local compiler binary | `/home/teefan/.local/opt/mtc/0.39.1/bin/mtc` |
| Local resolved `std` | `/home/teefan/.local/opt/mtc/0.39.1/std` |
| Vendored bootstrap binary (CI layout) | `/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc` |
| Vendored resolved `std` | `/home/teefan/Projects/MilkTea/MTLang/std` |
| Host | Linux `6.18.68-1-MANJARO` x86_64, glibc 2.44 |
| C compiler | `cc (GCC) 16.2.1 20260810` |

Exact commands run before and after the fixes:

```sh
./scripts/check-toolchain.sh
MTC_BIN=/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc ./scripts/check-toolchain.sh
./tools/build.sh
./tools/verify.sh
MTC_BIN=/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc ./tools/verify.sh
./tools/memory_check.sh
```

## 2. Findings and resolutions

### 1. Fix CI — **Confirmed**

- **Reproduction:** `MTC_BIN=.../mt-lang/vendor/bootstrap/linux-x86_64/mtc ./scripts/check-toolchain.sh` failed with `check-toolchain: std/ not found under .../mt-lang/vendor/bootstrap`. The script assumed `dirname(realpath(mtc))/../std` (installed layout). The vendored bootstrap compiler resolves `std/` from an ancestor of the binary (`<checkout>/std`), as verified by a minimal compile test.
- **Root cause:** `scripts/check-toolchain.sh` only checked one layout and never verified actual standard-library resolution.
- **Fix:** `scripts/check-toolchain.sh` now checks the installed layout first, then walks ancestors of the resolved binary for `std/`; after resolving the root it compiles and runs a minimal program importing `std.string` and `std.vec` (no global include path). Meaningful version/executable/cc/python/std checks remain.
- **Changed files:** `scripts/check-toolchain.sh`, `tools/m36_toolchain_test.py`, `tools/verify.sh`, `docs/toolchain.md`.
- **Regression test:** `tools/m36_toolchain_test.py` exercises both installed and copied vendored-bootstrap layouts and requires successful minimal stdlib compile/run.
- **Actual result:** pass locally for both layouts; full `./tools/verify.sh` also exited 0 with `MTC_BIN` set to the vendored bootstrap compiler (CI layout), including the minimal stdlib probe.
- **Remaining limitation:** std discovery relies on the compiler's documented binary-ancestor layout; no arbitrary external `--std` override was added.

### 2. History-independent metadata generation — **Confirmed**

- **Reproduction:** generating `examples/workshop` from a clean copy without a prior descriptor produced `compiler.commit = ""`, while incremental generation with the prior descriptor present produced `compiler.commit = "41d1498b..."` (copied from the previous descriptor). Existing descriptors also supplied labels/descriptions/units/editability/defaults/flags/actions/`requires`/`conflicts` and Lantern documentation/source spans as fallbacks.
- **Root cause:** `compiler_reader.descriptor_from_declarations` read `base_descriptor` not only for compatibility diagnostics but also as fallback for compiler/generator fields, component/field metadata, requires/conflicts, defaults/choices, flags, source spans/docs, and actions.
- **Fix:**
  - All emitted metadata now comes only from current declarations/attributes, documented defaults, current relative source path, and toolchain configuration. Previous descriptors are consulted only for explicit stable-ID and kind-change compatibility diagnostics.
  - Added bounded attributes `boba_persistent(enabled)`, `boba_transient(enabled)`, `boba_sensitive(enabled)` and declarations in the three example schemas; parser unchanged otherwise.
  - Toolchain commit/target fall back to `toolchain.env` found via project root/cwd ancestors when env vars are unset, so direct CLI use remains deterministic.
  - Regenerated all example descriptors/adapters/manifests (source spans now path + zero positions, no base doc/spans).
- **Sub-check evidence:** numeric `min`/`max` constraints were already source-attribute-only (not base-fallback) in the baseline; that specific fallback was **disproven**, but the regression still verifies constraint removal clean == incremental. Persistence flags, editable, units, defaults, descriptions, component/action metadata, `requires`, compiler/generator provenance, and source docs/spans were confirmed history-dependent and fixed.
- **Changed files:** `packages/dev/src/boba/dev/compiler_reader.mt`, `packages/dev/src/boba/dev/project.mt`, `examples/{lantern,orchard,workshop}/src/*/schema.mt`, regenerated `examples/*/schemas/*.descriptor.json`, `examples/*/src/*/generated_adapter.mt`, `examples/*/generated/adapter_manifest.json`, `docs/compiler_integration.md`, `docs/migrations.md`, `docs/decisions.md`, `docs/transcripts/demo.txt`, `tools/demo.py`, `tools/m36_metadata_test.py`.
- **Regression test:** `tools/m36_metadata_test.py` adds/removes explicit editable, units, default, description, constraints, persistence flags, component metadata, and action metadata; compares incremental generation (prior artifacts present) byte-for-byte with clean-copy generation for descriptor, adapter, and manifest; poisons prior descriptors with bogus compiler/generator/requires/source docs/spans; and preserves `BOBA_STABLE_ID_CHANGED` diagnostics. `m35_discovery_test.py` stable-ID/kind diagnostics and metadata staleness tests still pass.
- **Actual result:** `python3 tools/m36_metadata_test.py` passed; all generated artifacts clean-vs-incremental identical; live `mtc inspect` remains blocked.
- **Remaining limitation:** `legacy-mtc-parse` still cannot emit original doc comments or nonzero line/column spans, and still supports only the primitive fixture types plus declared Boba attributes; a future compiler inspection surface is required for richer metadata.

### 3. Reject stale gameplay runners — **Confirmed**

- **Reproduction:** modifying `inventory.wood + 1` to `inventory.wood + 2` in `examples/workshop/src/workshop/rules.mt` without regenerating/rebuilding still ran `runtime.replay` successfully and returned old behavior (`wood = 1`), because `runner_fingerprint` did not cover implementation source inputs.
- **Root cause:** project `runner_fingerprint` covered schema bindings/provenance/descriptor/deps declarations but not game implementation sources, imported modules, transitive path-dependency/runtime source contents, or package build configuration; adapter manifest did not carry an implementation-source fingerprint.
- **Fix:**
  - New `packages/dev/src/boba/dev/build_identity.mt` computes `implementation_fingerprint` from logical relative paths and SHA-256 contents of game `package.toml`, declared source-root `.mt` files (excluding the generated adapter), and recursively resolved path-dependency package manifests/sources (transitive runtime inputs). No absolute paths/mtimes/cache state enter the hash.
  - `runner_fingerprint` (build identity) now combines schema bindings, generated adapter inputs/provenance, compiler identity/version/commit/target, generator, dependency fingerprint, and `implementation_fingerprint`; `schema_fingerprint` stays separate.
  - Adapter source and manifest emit `implementation_fingerprint`; `runner_client.check_adapter_manifest` checks it early with an actionable stale message; old executables with matching schema but old embedded `build_identity` are rejected by runner invocation with `BOBA_RUNNER_MISMATCH`.
- **Changed files:** `packages/dev/src/boba/dev/build_identity.mt`, `packages/dev/src/boba/dev/project.mt`, `packages/dev/src/boba/dev/generator.mt`, `packages/dev/src/boba/dev/runner_client.mt`, `packages/dev/src/boba/dev/discovery.mt`, `packages/runtime/src/boba/runtime/schema.mt`, regenerated adapters/manifests, `tools/m36_runner_identity_test.py`, `tools/m35_clean_bootstrap_test.py`, docs (`decisions.md`, `cli.md`, `migrations.md`).
- **Regression test:** `tools/m36_runner_identity_test.py` covers: gameplay rule edit rejected stale; regenerate keeps schema fingerprint identical; old binary rejected even after regenerate; rebuild executes changed behavior; generic CLI binary hash unchanged; imported game module edit; transitive runtime dependency edit; package build-option/profile edit. All builds use `--no-cache`.
- **Actual result:** passed; all stale attempts returned structured `BOBA_RUNNER_MISMATCH` with actionable messages; generic CLI hash unchanged.
- **Remaining limitation:** build identity hashes `package.toml` wholesale (comment edits also invalidate) and captures options declared in `package.toml`/compiler target, not ad-hoc CLI build-flag overrides; registry/git dependency contents are represented by declarations, not recursive source hashing (only local path deps are traversed); runner rebuild alone requires regenerating the game adapter to embed the new identity. Compiler std content is pinned via compiler identity rather than separately hashed.

### 4. Unify legal action discovery and validation — **Confirmed**

- **Reproduction (Workshop through CLI):**
  - At wood 99, legal actions advertised `AddMaterial` and `StartCraft`, but `AddMaterial` was rejected `BOBA_MATERIAL_CAP`.
  - Active production with `remaining_ticks = 1` and `planks = 99` advertised `AdvanceTick`, but `AdvanceTick` was rejected `BOBA_OUTPUT_CAP` and still left one authoritative trace event.
  - Disabled station accepted `AddMaterial` while rejecting other actions; Orchard advertised moves when `CourierInput` was missing; Lantern/Orchard mutations/events could be partially published before later validation checks.
- **Root cause:** each fixture duplicated ad hoc conditions between `legal_action_ids` and `apply_action`; Workshop recorded events/started mutation before some capacity/enabled checks; action validation was not shared/side-effect-free.
- **Fix:** each fixture defines a side-effect-free `plan_action` that fetches state, computes the complete proposed component values, validates every proposed value through the generated adapter validators plus rule constraints, and returns a plan or structured rejection. `legal_action_ids` enumerates known actions through the same planner; `apply_action` reuses the planner and only mutates/records events after acceptance. Workshop now rejects `AddMaterial` on a disabled station and only advertises actions with passing preflight (wood cap, output capacity, station enabled, active/idle, queue capacity, materials). Lantern/Orchard events are not recorded for rejected actions. Rejected attempts remain visible in the runner's per-turn report (separate from authoritative trace events).
- **Changed files:** `examples/lantern/src/lantern/rules.mt`, `examples/orchard/src/orchard/rules.mt`, `examples/workshop/src/workshop/rules.mt`, `examples/lantern/tests/rules_test.mt`, `examples/orchard/tests/stochastic_test.mt`, `examples/workshop/tests/rules_test.mt`, `tools/m36_legal_actions_test.py`.
- **Regression tests:** in-language tests for all Workshop six conditions, plan/apply agreement, atomic rejections preserving snapshot (state + tick + RNG), trace events, missing components/input/deadline; plus `tools/m36_legal_actions_test.py` exercising the public CLI for Workshop, Lantern, and Orchard. Checks rejected actions leave `final_state` (including tick/RNG) and `events` exactly equal to baseline.
- **Actual result:** all passed, including example scenario/baseline/cancel/queue/disabled/illegal/replay tests.
- **Remaining limitation:** planning logic remains per-fixture game code (not a generic engine action DSL); precondition proves values valid before adapter mutations, with no cross-component transactional rollback needed for normal validated execution; no separate persistent rejected-action diagnostic log beyond runner turn results.

### 5. Report deferred operation failures — **Confirmed**

- **Reproduction / audit:** `World.flush_deferred` silently released deferred add/remove/transform/set failures, counted a failed deferred set as processed, and ignored expected cancellations after entity destruction.
- **Root cause:** flush returned only a processed count and discarded failure records; destroyed entities were indistinguishable from invalid operations.
- **Fix:**
  - Added `DeferredOperation` and `DeferredFlushReport` (`applied`, `rejected`, `skipped`, ordered `operations` with operation kind, status, code, message, entity ID, component ID, field ID) and `World.flush_deferred_report()`.
  - `skipped` records distinguish expected destruction cancellation (`BOBA_ENTITY_DESTROYED`) and no-op removals (`BOBA_NO_CHANGE`); invalid operations are `rejected` with their runtime error code. Entity stable IDs are captured when operations are queued (including spawns/destroys) so mixed successful/failed reports retain affected entity identity.
  - Added `BehaviorUpdateReport` / `World.update_behavior_report()`; `flush_deferred()` and `update_behavior()` remain count-returning compatibility wrappers. Phase ordering (destroy → spawn → component → transform → set), query no-op behavior, and deterministic iteration remain.
- **Changed files:** `packages/runtime/src/boba/runtime/world.mt`, `packages/runtime/tests/hardening_test.mt`, `docs/decisions.md`.
- **Regression test:** `test_flush_deferred_report_mixed_operations` in `packages/runtime/tests/hardening_test.mt` mixes applied spawn/destroy/transform/component/set, rejected duplicate component add and missing-component set, destroyed-entity cancellations, no-op duplicate removal, query-active zero report, and legacy count wrapper; verifies counts, codes, entities, state, memory/sanitizer.
- **Actual result:** runtime suite (29 tests) and sanitized runtime suite pass; Valgrind and stress checks pass.
- **Remaining limitation:** legacy count wrappers (`flush_deferred`, `update_behavior`) intentionally still expose only counts; callers must use the `*_report` methods to inspect details. Reports are returned per call, not persisted as a durable world diagnostics log.

### 6. Detect stale committed generated artifacts — **Confirmed**

- **Reproduction / root cause:** `tools/verify.sh` ran `tools/build.sh` (which builds the CLI, runs `boba generate`, and overwrites descriptors/adapters/manifests) before its generated-artifact hash comparison, so committed staleness was regenerated away and never failed verification.
- **Fix:** new `scripts/check-generated.sh` backs up and hashes committed descriptor/adapter/manifest, runs `boba generate`, compares byte hashes, restores originals and fails with actionable `run ./build/boba generate --project ...` diagnostic on mismatch, and checks second generation determinism. `tools/verify.sh` now builds only the generic CLI, runs `check-generated.sh` before `tools/build.sh` regenerates anything, then continues the existing build/test gates.
- **Changed files:** `scripts/check-generated.sh`, `tools/verify.sh`, `tools/m36_stale_generated_test.py`, `docs/decisions.md`.
- **Regression test:** `tools/m36_stale_generated_test.py` copies all example artifacts and runtime package into an isolated tree, confirms clean pass pre-regeneration, deliberately corrupts a committed descriptor and an adapter, verifies nonzero failure with project/stale diagnostic and preservation of stale bytes, then restores and confirms pass. Existing `m35_clean_bootstrap_test.py` clean/deterministic generation tests still pass.
- **Actual result:** passed; final verify detected no stale committed artifacts and checked them before regeneration.
- **Remaining limitation:** script currently enumerates the three committed fixtures explicitly; future fixtures must be added to the list, and it checks generated descriptors/adapters/manifests only (not arbitrary future generated artifact classes).

### 7. Verification — **Completed**

- **Final `./tools/verify.sh` result:** exit code `0` (local installed compiler and separately with `MTC_BIN` set to the vendored CI bootstrap compiler, both exit `0`).
- **Exact compiler:** `mtc 0.39.1`, revision `41d1498b3d67706bd47a5cc1692d0d108e7727cd`, target `linux-x86_64`, local and vendored layouts both resolved `std` and passed minimal probe.
- **In-language test counts (local final verify):**

| Suite | Files | Tests | Result |
|---|---:|---:|---|
| Runtime (`packages/runtime`) | 6 | 29 | 29 passed, 0 failed |
| Dev (`packages/dev`) | 6 | 13 | 13 passed, 0 failed |
| Lantern example | 1 | 2 | 2 passed, 0 failed |
| Orchard example | 1 | 2 | 2 passed, 0 failed |
| Workshop example | 1 | 5 | 5 passed, 0 failed |
| Cross-package (`tests/`) | 1 | 1 | 1 passed, 0 failed |
| **Total** | **16** | **52** | **52 passed, 0 failed** |
| Sanitized rerun (`--sanitize`, ASan/UBSan/LSan) | 16 | 52 | 52 passed, 0 failed, no leak reports |

- **Python/integration suites:** all M3.5 suites passed (discovery 4 groups, durability 4 groups, agent workflow 2 groups, Workshop acceptance 2 checks, clean bootstrap 2 groups). All M3.6 suites passed: toolchain layouts (2 groups), metadata history independence (3 groups), runner identity (5 groups), legal actions (3 groups), stale generated artifacts (2 groups). Demo/transcript check passed all 9 steps.
- **Memory diagnostics (`./tools/memory_check.sh`, final verify):**
  - Stress RSS: `iters=80 warmup=20 rss_warmup_kb=6656 rss_final_kb=6656 checksum=7840` (plateau, 0 KB growth after warm-up).
  - Valgrind Memcheck: `in use at exit: 0 bytes in 0 blocks`; `total heap usage: 5,549 allocs, 5,549 frees, 1,128,583 bytes allocated`; `All heap blocks were freed -- no leaks are possible`; `ERROR SUMMARY: 0 errors from 0 contexts`.
  - Sanitizers: all 52 in-language tests passed under ASan/UBSan/LSan with no leak reports.
- **CI status:** baseline GitHub Actions run `50578911935` (head `0324e437...`) is `completed` / `failure`; the failure was the `check-toolchain.sh` `std/ not found` error. The M3.6 implementation commit `2370d515cd5ccf0332e096390f914402efb827f3` was committed and pushed to `origin/main`; GitHub Actions run `50583920943` on that commit **succeeded** (`Verify M0-M3.5`, 2m6s). The fix was also reproduced locally against the same pinned vendored bootstrap compiler (`vendor/bootstrap/linux-x86_64/mtc`) with full `verify.sh` exit 0.
- **M4:** not started. Live compiler inspection (`mtc.inspect.v1`) remains **blocked** because pinned `mtc 0.39.1` has no `inspect` command/machine-readable declaration surface; `legacy-mtc-parse` and `legacy-descriptor` remain explicitly marked blocked/legacy fixture modes.
- **Remaining cross-cutting limitations:** see per-finding notes above; no new benchmarks were run for this focused closeout (existing memory/stress probe and sanitizer gates were run), and generated fixture output now carries zero source spans/no doc comments in legacy parse mode by design for history independence.
