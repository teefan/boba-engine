# Boba Engine M4.3 atomic authoring handoff

## Revision and environment

| Item | Value |
|---|---|
| Reviewed baseline | `2e9381ae18c027c5382688f8f83e2bf1778007e9` (`docs: add M4.2 typed resources handoff`); upstream CI run `50600434942` passed on this baseline |
| Local baseline verification | Independent clean workspace; `./scripts/check-toolchain.sh` passed (`mtc 0.39.1`); baseline `./tools/verify.sh` passed before edits |
| M4.2 review corrections commit | `faa7ec6` (`fix: address M4.2 resource review findings`) |
| M4.3 implementation commit | `724aa17` (`feat: implement atomic multi-document authoring transactions`) |
| M4.3 demo/docs contract commit | `12e520a` (`test/docs: add M4.3 acceptance demos, recovery suite and transaction contract`) |
| Tested revision for full clean-copy verification | `48be274` (`fix: keep runtime resource hashing leak-clean without native crypto state`) — includes `faa7ec6`, `724aa17`, `12e520a` |
| Final handoff docs commit | Docs-only addition of this file after clean-copy testing (implementation/tests/docs contract unchanged from tested `48be274`) |
| Toolchain | `mtc 0.39.1`, commit `41d1498b3d67706bd47a5cc1692d0d108e7727cd`, target `linux-x86_64`; compiler checkout untouched |
| Host / C compiler | Linux `6.18.68-1-MANJARO` x86_64, Intel(R) Core(TM) i9-9900KF @ 3.60GHz (16 logical CPUs), 31 GiB RAM, `cc (GCC) 16.2.1 20260810` |
| Working tree | Clean except pre-existing untracked `boba-engine.md` (untouched, not committed) |
| Push / CI | Not pushed (separate authorization not granted); **no GitHub Actions run exists for the M4.3 commits**. Evidence below is local only. |

Exact reproduction commands (run from repo root):

```sh
source toolchain.env
./scripts/check-toolchain.sh
./tools/build.sh
python3 tools/m43_transaction_demo.py
python3 tools/m43_transaction_cases_test.py
python3 tools/m42_resource_cases_test.py
python3 tools/m41_scene_cases_test.py
./tools/verify.sh
# clean-copy verification at tested revision 48be274:
mkdir -p /tmp/opencode/m43/clean && git archive 48be274 | tar -x -C /tmp/opencode/m43/clean
cd /tmp/opencode/m43/clean && ./tools/verify.sh
```

The vendored bootstrap path `/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc`
currently reports `mtc 0.40.0`; it was left untouched and not used. All
verification used the pinned local `mtc 0.39.1` (`toolchain.env`).

## Checkpoint results

| Checkpoint | Status | Failing test / fix / evidence |
|---|---|---|
| 0 — Baseline, boundaries, design note | **Passed** | Read repository instructions, README, CLI/resources/scene docs, M4.2 handoff and source trace (operations → protocol → authoring/state/io_util, resource_model/resource_ops, composition_ops/scene_edits/target/runtime_ops/scenario). Baseline `git status` only untracked `boba-engine.md`; HEAD `2e9381a`; `check-toolchain.sh` and baseline `verify.sh` passed. Design note recorded in `docs/transactions.md` and implemented (owners, commit point, coherent readers, retries, unknown-content recovery). Generic modules contain no Workshop/Lantern-specific names. |
| 1 — Mandatory M4.2 findings | **Passed** | Commit `faa7ec6` with regressions in `tools/m42_resource_cases_test.py`: **1A** unambiguous length-prefixed edge key includes ordered instance path; three identical-ID siblings west/east/north retain 3 distinct effective occurrence paths, stable order, pagination without duplicates and exact changed/masked addresses after east rebind. **1B** impact computes relevant dependency closure (direct/transitive/inheritance/diamond), excludes unrelated recipe/scene/resource occurrences, separates changed/masked/structural consumers, counts actual roots covered. **1C** `World.attach_resource_catalog` clones, computes canonical resource identity, validates all live bindings before swapping; A→B snapshot carries B identity, missing live asset rejects with old catalog/identity/state intact, fork and second World verified, sanitizer-clean. **1D** report staleness resolves current scenario by stable ID without gameplay, returns `stale_reasons` for seed/actions/assertions/target/tick_limit/missing/invalid/resource/scene/draft changes and preserves report bytes. All M4.2 suites (9 groups) and M4.1/durability suites pass. |
| 2 — Public contract and Workshop/Lantern acceptance | **Passed** | `draft.begin mode:"multi"` opt-in; default/old drafts remain single and reject batch/new ops (`BOBA_DRAFT_MODE_REQUIRED`); unknown modes reject. Implemented `draft.batch`, grouped `draft.diff`, `draft.validate` coverage/evidence identity, `resource.create`, `resource.duplicate`, `resource.variant.create`, `scene.variant.create`, `scene.override.apply`, `history.redo`, transaction-wide commit/undo; preserve legacy `override_to_remove` and add named preview assignment fields/compound preview. Workshop demo/cases verify baseline/draft/commit/restart/undo/redo table, exactly 3 changed authored paths, untouched A/C/premium bytes, minimal variant JSON, unchanged CLI/runner/adapter hashes, stale old/draft reports. Lantern demo/cases verify preview/apply diff in two files, west/east/target values/provenance and exact undo/redo bytes. |
| 3 — Candidate view, changesets, creation/apply | **Passed** | New focused modules `changeset.mt` (typed exact before/after bytes/existence/hashes), `candidate.mt` (coherent committed snapshot+draft overlay caches and candidate structural/resource/runner validation), `draft_ops.mt` (ordered isolated batch, per-child diagnostics with index/op/address/code/cause, final-state validation with phase/involved operations, no-op/coalesce semantics, explicit equal override, new ops/apply). Existing draft edits remain isolated; failed batch preserves old draft bytes/version/evidence/files/state/history/prior edits. Creation requires multi mode, validates IDs/types/bases/cycles/safe content-root destinations/suffixes/collisions/symlink escapes and writes no files before commit. Scene apply rejects missing/masked source, non-upstream/ambiguous targets, same target and stale preview value; recomputes current source. |
| 4 — Durable publication, recovery, history | **Passed** | Shared/exclusive `.boba/lock` reader protocol and recovery upgrade; `boba.transaction.v1` manifest/staging (`decision:false` → atomic `decision:true` commit point), per-entry atomic publish with old/new/unknown classification, single state/history transition, draft cleanup, `boba.receipts.v1` repeatable receipts; fail-closed corrupt stage/unknown external contents (`BOBA_RECOVERY_CONFLICT`), `BOBA_RECOVERY_REQUIRED` on post-decision I/O failure, old `boba.recovery.v1` compatibility before new writes. History records exact changes; undo/redo over logical transactions (A→B→undo B→undo A→redo A→redo B), branch clearing on normal commit only, created-file removal/refusal on external edits/consumers, reused-path redo rejection, keyed retry protection. |
| 5 — Adversarial proofs, memory, review, handoff | **Passed** | Clean-copy `verify.sh` at `48be274` exit `0` in `144.19s`; 62 in-language tests ×2 (normal + sanitizers) pass; M3.5/M3.6/M4.1/M4.2/M4.3 suites, compiled consumers, transcript, pre-regeneration checks, memory checks pass. Crash matrix covers before/after decision, each of 3 file replacements, state/draft/receipt/cleanup and interrupted recovery + fail-closed cases + staging/post-decision I/O failures + barrier reader race. Performance measured and recorded below. Self-review confirmed generic modules, no stale preview authorization, old stores readable, no accidental generated changes. |

## Verification results (clean copy @ `48be274`, pinned `mtc 0.39.1`)

- **`./tools/verify.sh`:** exit `0`, wall time **144.19s** (`user 211.42`, `sys 18.27`).
- **In-language tests:** **62 passed, 0 failed across 18 files** normally and **62 passed, 0 failed across 18 files** under `--sanitize` (ASan/UBSan/LSan): runtime 38 (8 files, including 5 resource tests), dev 14 (6 files, including new 6-cycle multi batch/failed batch/journal commit/undo/redo stress test), Lantern 2, Orchard 2, Workshop 5, cross-package 1.
- **M3.5/M3.6/M4.1 suites:** discovery, durability (old recovery crash injection/idempotency/undo), agent workflow, Workshop acceptance, clean bootstrap, toolchain layouts, metadata history independence, runner identity, legal actions, stale generated, M4.1 runner failure identity, 22 M4.1 scene cases (18 prior + 4 review-finding regressions), M4.1 demo all passed.
- **M4.2 suites:** `tools/m42_resource_cases_test.py` **9 groups passed** (6 original + 3 M4.2 review-finding regressions); `tools/m42_resource_demo.py` passed; `resource_consumer OK recipe_cost=2 station1_wood=1 station2_wood=1 planks=1 independent=true failures=missing_asset,wrong_type,missing_binding`.
- **M4.3 suites:** `tools/m43_transaction_cases_test.py` **8 groups passed**; `tools/m43_transaction_demo.py` passed (Workshop table, failure/recovery transcript, Lantern promotion diff/undo/redo).
- **Compiled consumers:** `scene_consumer OK west=60 east=45 target_template=20 veteran_template=35 fresh_west=35`.
- **Demo/transcript:** 9-step `tools/demo.py --check docs/transcripts/demo.txt` passed; original fixtures/transcript unchanged.
- **Generated artifacts:** pre-regeneration `scripts/check-generated.sh` passed; `./tools/build.sh` deterministic; only runtime implementation-fingerprint bump in `48be274` regenerated adapters/manifests.
- **Memory diagnostics (`tools/memory_check.sh`, clean copy):**
  - Stress RSS (80 cycles, warm-up 20): `rss_warmup_kb=7020 rss_final_kb=7036 checksum=16799` (~16 KB delta).
  - Composition bench: `instances=64 resolved_nodes=129 components=64 resolve_ms=4.628765 instantiate_ms=1.027203 rss_kb=8552`.
  - Resource bench: `consumers=64 resources=2 attach_ms=14.796921 read_ms=0.395711 checksum=192 rss_kb=7008`.
  - Valgrind (10 stress cycles): `in use at exit: 0 bytes in 0 blocks`; `40,112 allocs, 40,112 frees`; `All heap blocks were freed -- no leaks are possible`; `ERROR SUMMARY: 0 errors`.
  - New dev `test_multi_batch_journal_cycles_and_failures` (6 cycles of candidate multi batches, 6 failed batches, journal commits, undo and redo) passed under ASan/LSan; manual CLI Valgrind runs of mixed create/update commit, undo and redo showed 0 definite/indirect leaks and 0 errors.
- **Crash matrix outcomes:** `txn_after_staging` (exit90) leaves old state/draft retryable; `txn_after_decision` (91), `txn_after_publish_0/1/2` (92/93/94), `txn_after_state_save` (140), `txn_after_draft_remove` (141), `txn_after_receipt_save` (142), `txn_before_cleanup` (143), `txn_after_cleanup` (144) recover to coherent r2 with exactly one history entry, draft removed, no staging/temp leftovers and idempotent retry. Interrupted recovery (`txn_recovery_after_publish_0`, exit160) resumes cleanly. Corrupt staged payload/unknown external contents fail closed with journal preserved. Staging failure pre-decision leaves old state retryable; post-decision permission/rename I/O failure returns `BOBA_RECOVERY_REQUIRED` and converges after permissions fixed. Reader barrier test confirms a reader started after the first replacement blocks on the shared lock and returns only coherent r2.
- **Measured workload performance** (process-level public CLI timing, single run on host above; includes CLI startup, metadata parsing and runner validation; no arbitrary thresholds):
  - Small: 1 operation, 1 changed document — `draft.validate` **84.242 ms**, `draft.commit` **188.346 ms**, manifest **8,378 B**, staging **2 files / 414 B**, peak child RSS **23,372 KB**.
  - Representative large: 10 operations, 9 changed documents (update + 2 variants + duplicate + create + rebind + 3 scene variants + variant rebind) — `draft.validate` **92.111 ms**, `draft.commit` **334.557 ms**, manifest **28,786 B**, staging **11 files / 4,056 B**, peak child RSS **23,500 KB**.

## Crash/process guarantees and limitations

- **Process crash guarantee:** before `manifest.decision=true`, recovery removes staging and serves old committed state; after it, recovery rolls forward all files, state/history, draft removal and receipt exactly once. Boba readers take shared locks; pending recovery upgrades to exclusive and reloads before reading. Unknown external file contents or corrupt staged/journal bytes fail closed with the journal preserved (`BOBA_RECOVERY_CONFLICT`); post-decision I/O errors return `BOBA_RECOVERY_REQUIRED`.
- **Power loss / external readers:** same-filesystem atomic renames plus file/directory `fsync` are used; power-loss durability depends on the filesystem honoring fsync. Unmanaged external readers (Git, editors, `cat`, non-Boba tools) are explicitly not synchronized and may observe partial file sets during publication. Staging assumes content roots and `.boba` are on the same filesystem for rename atomicity.
- **Scope / batch allowlist:** M4.3 adds atomic multi-document batches/creations/variants/apply-to-base override promotion and transaction-wide undo/redo. `scene.instance.make_unique` and `scene.instance.unpack` remain standalone single-change commands and are intentionally rejected inside `draft.batch` (`BOBA_CHILD_OP_FORBIDDEN`, documented in `docs/transactions.md`). General file deletion, bulk moves, automatic cross-document reference rewriting, automatic merge, formula languages, M4.4 game-save migrations, editor UI, rendering, MCP/model integrations, binary packing/importers and a fourth game are out of scope.
- **Compatibility:** old `boba.state.v1`/`drafts.v1`/`recovery.v1`/`idempotency.v1` data load (new fields optional; old drafts load single; old recovery records honored first); old single-mode rejection tests remain intact; v1/v2 scenes, resources, snapshots/reports and all three examples pass. Older binaries from before M4.3 do not understand additive fields; forward compatibility not claimed.
- **Compiler integration:** live `mtc.inspect.v1` remains blocked on pinned `mtc 0.39.1`; legacy `mtc parse` metadata mode and runtime reference guarantees remain explicit, documented limitations.
- **Report freshness:** checked without executing gameplay; schema/runner/resource/scene/scenario/draft/seed/action/assertion/target changes return machine-readable `stale_reasons`; old reports stay readable with `stale:true`.
- **Review finding fixes:** M4.2 1B impact closure excludes unrelated consumers; edge keys now encode ordered paths unambiguously; World catalog attach computes canonical identity (pure in-language SHA-256 in runtime to avoid native crypto provider global state/Valgrind residue); scenario report staleness resolves current scenario by stable ID.

## Deliverables

- Production: `packages/dev/src/boba/dev/{candidate,changeset,draft_ops,journal,txn_ops}.mt` and updates to runtime/dev modules (`resource.mt`, `authoring.mt`, `composition_ops.mt`, `io_util.mt`, `operations.mt`, `protocol.mt`, `resource_model.mt`, `scene_edits.mt`, `state.mt`, `sys.mt`), regenerated example adapters/manifests.
- Tests/demos: `tools/m43_transaction_demo.py`, `tools/m43_transaction_cases_test.py`, added dev 6-cycle stress test in `packages/dev/tests/operations_test.mt`, M4.2 review regression tests in `tools/m42_resource_cases_test.py`, runtime World attach test in `packages/runtime/tests/resource_test.mt`; wired into `tools/verify.sh`.
- Docs: `docs/transactions.md` (state machine, commit point, readers, recovery, history, examples, failures, limitations), updated `README.md`, `docs/cli.md`, `docs/resources.md`, `docs/scene-composition.md`, `docs/decisions.md`, and this handoff.
