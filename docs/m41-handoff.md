# Boba Engine M4.1 scene composition handoff

## Revision and environment

| Item | Value |
|---|---|
| Baseline revision | `d13ffaa8b63a1ccdb2cc75768195dfea2a9b0caf` (`docs: record M3.6 commit and green CI status`) |
| Tested implementation revision | `9d349d0ac0f967a2c61f82108f4e625ff4c41c36` (`feat: wire scene composition through CLI drafts and detach operations`) |
| Local commit chain | `10a9a48` runner failure-identity prerequisite; `4275971` authored v2 model/resolver; `4db32ce` runtime API completion; `9d349d0` CLI/draft/detach integration |
| Scope | M4.1 only; no M4.2 resource management, M4.3 cross-document apply, M4.4 migrations, renderer/editor/plugin framework/fourth game |
| Toolchain | `mtc 0.39.1`, revision `41d1498b3d67706bd47a5cc1692d0d108e7727cd`, target `linux-x86_64` |
| Local compiler / std | `/home/teefan/.local/opt/mtc/0.39.1/bin/mtc`, `/home/teefan/.local/opt/mtc/0.39.1/std` |
| Vendored bootstrap layout | `/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc`, std `/home/teefan/Projects/MilkTea/MTLang/std` |
| Host / C compiler | Linux `6.18.68-1-MANJARO` x86_64, glibc 2.44, `cc (GCC) 16.2.1 20260810` |
| Working tree | Clean except pre-existing untracked `boba-engine.md` (not committed) |
| Push / CI | Pushed to `origin/main` (`d13ffaa..1d09efe`, authorized separately). [CI run `50593013282`](https://github.com/teefan/boba-engine/actions/runs/50593013282) **passed** on `1d09efe13ae78be443e5281dcafb6d82870f03c4` (job `Verify M0-M3.5`, 1m53s). Older baseline run `50584138015` was on `d13ffaa` only. |

Exact verification commands run:

```sh
./scripts/check-toolchain.sh
./tools/build.sh
./tools/verify.sh
./tools/memory_check.sh
python3 tools/m41_scene_demo.py
python3 tools/m41_scene_cases_test.py
# Clean copy from git archive of 9d349d0:
mkdir -p /tmp/opencode/m41/clean && git archive HEAD | tar -x -C /tmp/opencode/m41/clean
cd /tmp/opencode/m41/clean
/usr/bin/time -p ./tools/verify.sh
MTC_BIN=/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc \
  /usr/bin/time -p ./tools/verify.sh
```

## Checkpoint status

| Checkpoint | Status | Evidence |
|---|---|---|
| 0 — Baseline/reading map | **Passed** | `d13ffaa` baseline `./tools/verify.sh` exit 0; toolchain check passed. Prerequisite isolated in `10a9a48`: `runner_client.mt` validates protocol/build identity/schema identity before trusting `ok=false` diagnostics; `tools/m41_runner_failure_identity_test.py` covers stale/missing identities, matching real error, nonzero process failure and protocol mismatch. |
| 1 — Fixture/contract | **Passed** | `examples/lantern/composition/{target,veteran,group,arena}.scene.json`; demo/cases install them into fresh temp projects and configure `playable_scenes`, leaving the original Lantern scene, transcript and encounter unchanged. Demo resolves six nodes, west 35/east 45, provenance 20→35→45. |
| 2 — Authored→runtime resolution | **Passed** | `packages/runtime/src/boba/runtime/composition.mt`, `schemas/boba.scene.v2.schema.json`, runtime tests (33 passed incl. sanitized), compiled consumer `tools/scene_consumer` (`west=60 east=45 target_template=20 veteran_template=35 fresh_west=35`). |
| 3 — CLI/draft pipeline | **Passed** | Operations wired in `protocol.mt`/`operations.mt` and `composition_ops.mt`/`authoring.mt`/`discovery.mt`; all M4.1 cases pass; old M3.5/M3.6 suites and demo transcript pass. |
| 4 — Prove behavior | **Passed** | `tools/m41_scene_demo.py`, `tools/m41_scene_cases_test.py` cover all table rows; memory stress includes load/resolve/instantiate/fail/release cycles; repeated-instance 64× bench measured below. |
| 5 — Review/handoff | **Passed** | Clean-copy full `verify.sh` exit 0 locally and with the vendored bootstrap compiler layout, docs updated, final diff reviewed, no suppress-warnings edits; pushed after separate authorization and remote CI passed on `1d09efe`. |

## Verification results (clean copy @ `9d349d0`)

- **Local compiler clean-copy `./tools/verify.sh`:** exit `0`, wall time **119.12s** (`real 119.12`, `user 191.39`, `sys 22.89`).
- **Vendored bootstrap compiler / CI-layout clean-copy `./tools/verify.sh`:** exit `0`, wall time **124.80s** (`real 124.80`, `user 206.58`, `sys 24.24`), using `MTC_BIN=/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc` resolving ancestor `std/`.
- **In-language tests:** **56 passed, 0 failed across 17 test files**:
  - runtime 33 (incl. 4 new composition tests)
  - dev 13
  - Lantern 2, Orchard 2, Workshop 5
  - cross-package 1
- **Sanitizer/leak rerun (`--sanitize`, ASan/UBSan/LSan):** **56 passed, 0 failed across 17 test files**, no leak reports.
- **M3.5 regression suites:** discovery (4 groups), durability (4 groups incl. crash injection/idempotency/undo), agent workflow (2 groups), Workshop acceptance (2 checks), clean bootstrap (2 groups) — all passed.
- **M3.6 regression suites:** toolchain layouts (2 groups), metadata history independence (3 groups), runner identity (5 groups), legal actions (3 groups), stale generated artifacts (2 groups) — all passed.
- **M4.1 suites:** prerequisite runner failure identity 7 checks passed; `m41_scene_cases_test.py` 18 checks passed; `m41_scene_demo.py` 2 checks passed; compiled consumer printed `scene_consumer OK west=60 east=45 target_template=20 veteran_template=35 fresh_west=35`.
- **Demo/transcript:** `python3 tools/demo.py --check docs/transcripts/demo.txt` passed all 9 steps.
- **Pre-regeneration generated artifact check:** `scripts/check-generated.sh` passed before `tools/build.sh` in every verification run (all three examples' descriptors/adapters/manifests; fresh/deterministic).
- **Memory diagnostics (`tools/memory_check.sh`):**
  - Stress RSS (80 cycles, warm-up 20, includes composition load/resolve/instantiate/fail/release each cycle): `rss_warmup_kb=6932 rss_final_kb=6944 checksum=16000` (near-plateau, no runaway growth; Valgrind confirms no leak).
  - Composition repeated-instance bench (64 instances of reusable group under a stage): `resolved_nodes=129 components=64 resolve_ms=4.534333 instantiate_ms=0.972202 rss_kb=8328`.
  - Valgrind Memcheck (10 cycles): `in use at exit: 0 bytes in 0 blocks`; `19,399 allocs, 19,399 frees, 2,590,679 bytes allocated`; `All heap blocks were freed -- no leaks are possible`; `ERROR SUMMARY: 0 errors from 0 contexts`.
- **CI:** after push authorization, GitHub Actions [run `50593013282`](https://github.com/teefan/boba-engine/actions/runs/50593013282) completed **successfully** for `1d09efe13ae78be443e5281dcafb6d82870f03c4` (`Verify M0-M3.5`, 1m53s; actions/checkout Node 20 deprecation annotation only). Older baseline run `50584138015` is green for `d13ffaa` only.

## Implemented behavior

1. **v2 authored contract and strict validation** (`schemas/boba.scene.v2.schema.json`, runtime parser): unique non-empty IDs, known keys/types, one `base`, local nodes, instances (`scene` XOR `inline`, inline recursion bound), typed overrides, duplicate-target rejection, read-only/type/range/missing-target checks, reserved `@boba:` namespace rejection, final flat validation with existing scene/component rules. v1 parsing/behavior remains unchanged.
2. **Deterministic in-memory resolver**: catalog-supplied documents only (runtime independent of filesystem/dev/compiler); base-first merge, recursive instance expansion, all roots attached to containing parent or left root, multiple roots, inherited local parents, cross-instance parenting rejected, readable cycle paths for inheritance/instance/mixed cycles, repeated branches allowed. Budgets checked before allocation: depth 24, nodes 8192, component work 65536, override work 32768, instance expansions 32768, inline depth 16.
3. **Structured addresses and provenance**: root IDs preserved; instance IDs encoded injectively as `@boba:` + length-prefixed path segments/local ID; punctuation/Unicode/delimiters tested. Every field records ordered `default`/`authored`/`override` layers with owner document, relative path, explicit/masked/writable flags, effective value, winner, source availability (`source: {available:false, detail:...}` in legacy mode), and writable scope; masked assignments included.
4. **Runtime API and cleanup**: `SceneCatalog` owns cloned authored docs; resolver borrows catalog only during call; `ResolvedScene` owns flat scene/provenance/metadata; `instantiate_into` reuses existing `World` validation/rollback/lifecycle path; `find_*` APIs use structured paths; compiled consumer demonstrates explicit `defer` cleanup and isolation.
5. **CLI and draft pipeline** (28 operations total): `scene.inspect` (authored + bounded resolved + origin), `property.inspect` (optional path + provenance), `property.set` (v1 local field or v2 owning-document override), `scene.override.revert`, `scene.impact`, `scene.override.apply_preview`, `scene.instance.make_unique`, `scene.instance.unpack`, plus extended `draft.validate/diff/commit/history.undo`.
6. **Transactions/evidence**: drafts persist authored base/current docs + edit metadata; history stores versioned before/after authored docs for exact undo of overrides and structural edits; old v1 `drafts.json`/`state.json` history fixtures read and undo correctly. Draft overlay updates untouched dependents while committed readers stay isolated. Validation records document/base hashes, playable-root resolved hashes, schema/runner fingerprints; commit rechecks all committed scene hashes and scene file set under writer lock (`BOBA_STALE_DEPENDENCY`/`BOBA_CONFLICT`, no partial write). Idempotency hashes include structured path; one-change guard preserved for independent edits; structural ops reject mixed drafts before mutating.
7. **Detach semantics**: make-unique snapshots whole subtree into private recursive inline definition (no new file, outer ID/parent/nested paths preserved, no external scene refs, stops inheriting source edits, then linked copy still inherits unmasked edits). Unpack materializes local authored nodes with effective values, returns old→new address/flat-ID map, remaps owner overrides/parents, reports dependent documents, rejects outside authored references with `BOBA_OUTSIDE_REFERENCE` and all dependent/conflicting docs; both round-trip restart and one undo.
8. **Discovery/validation split**: `playable_scenes` optional project list controls runner invariants; structural validation runs all docs; discovery/preview/edit query paths work with runner binary disabled and never execute game code. Simulation test confirms nested values reach real `World` snapshot and local hero 50→75 changes 3-strike sequence defeat→victory.
9. **Failed resolution/runtime safety**: resolution failure frees partial work before returning (sanitized cycle/limit tests pass); `World` is untouched before instantiate; existing lifecycle/rollback rules preserved.
10. **Memory/check integration**: `tools/runtime_probe` adds repeated composition load/resolve/instantiate/fail/release cycles to existing stress/Valgrind gate and a 64-instance repeated-scene bench; `tools/memory_check.sh` reports it; `tools/verify.sh` runs all new suites and builds/runs the compiled consumer.

## Changed files (commits `4275971`, `4db32ce`, `9d349d0`, plus prerequisite `10a9a48`)

- Runtime: `packages/runtime/src/boba/runtime/composition.mt` (new); `packages/runtime/tests/composition_test.mt` (new).
- Dev/CLI: `packages/dev/src/boba/dev/{composition_ops,scene_edits,target,authoring,discovery,operations,protocol,project,runtime_ops,state}.mt`, `apps/cli` unchanged generic dispatch uses registry.
- Schemas/content/fixtures: `schemas/boba.scene.v2.schema.json`, `schemas/boba.project.schema.json`, `examples/lantern/composition/*.scene.json`, regenerated `examples/{lantern,orchard,workshop}/{generated/adapter_manifest.json,src/*/generated_adapter.mt}` (runtime source changes update build identity).
- Tools/tests: `tools/m41_runner_failure_identity_test.py`, `tools/m41_scene_demo.py`, `tools/m41_scene_cases_test.py`, `tools/scene_consumer/{package.toml,src/main.mt}`, `tools/runtime_probe/src/main.mt`, `tools/memory_check.sh`, `tools/verify.sh`.
- Docs: `docs/scene-composition.md` (new), `docs/cli.md`, `docs/decisions.md`, `README.md`, `docs/m41-handoff.md` (this file).

## Compatibility policy and remaining limitations / risks

- **Compatibility:** unchanged v1 scenes, CLI requests, commands, descriptors/adapters/manifests, old v1 draft/state fixtures, Lantern/Orchard/Workshop, stale runner checks, legal-action gates and generated-artifact gates all pass. New persisted draft/history fields are additive; legacy mode cannot produce scene source line/column coordinates and reports them unavailable rather than fabricating them. Older binaries from before M4.1 may not understand the new additive draft/history fields (forward compatibility is not claimed).
- **Preview-only cross-document apply:** `scene.override.apply_preview` never writes and reports `applied:false`/`requires M4.3`; no true two-document apply, no reusable asset file, no apply-to-base-and-revert.
- **Detach scope:** `make_unique`/`unpack` operate on instances authored directly in the selected document scope; paths crossing another scene document are rejected with explicit multi-document diagnostics (nested inline detach beyond direct scope not implemented).
- **Unpack IDs:** deterministic `unpack_<len>#<segment>_...<local>` local IDs; collisions with existing IDs are rejected explicitly (rename and retry), not auto-disambiguated. Owner overrides targeting the subtree are remapped; outside authored references reject operation instead of rewriting other documents.
- **Effective diff scope:** `effective_changes` compares resolved consequences for all draft scene documents (including fragments), not only playable roots; source diffs remain one typed authored operation per edit.
- **`playable_scenes`:** projects with reusable fragments must declare playable roots to avoid running game-specific invariants on fragments; absent list retains old all-documents validation behavior.
- **Compiler metadata:** live `mtc inspect` remains blocked on pinned `mtc 0.39.1`; explicit legacy metadata modes remain supported and reported blocked/legacy.
- **Memory evidence:** RSS stress showed a small (~12 KB) allocator-residency delta after warm-up rather than exact equality; Valgrind Memcheck and sanitizers show zero leaks/errors. No hardware-specific pass thresholds were introduced.
- **CI:** `main` was pushed to `origin/main` (`d13ffaa..1d09efe`) after separate authorization, and remote CI passed on `1d09efe`. The working tree is clean apart from the pre-existing untracked `boba-engine.md`.
