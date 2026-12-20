# Boba Engine M4.3.1 handoff — transaction correctness and recovery

## 1. Revisions, environment, commands, and results

| Item | Value |
|---|---|
| Reviewed starting revision | `fb7e16608c8851890df9732b0a9eacb1a7c0700b` (`main`, `docs: add M4.3 atomic authoring handoff`) |
| Tested implementation revision | `f3acf7798233135165cc40af41c65e608a9d4987` (all fixes, tests, and implementation documentation below) |
| Starting working tree | Clean except pre-existing untracked `boba-engine.md` (left untouched and uncommitted) |
| Toolchain | `mtc 0.39.1`, commit `41d1498b3d67706bd47a5cc1692d0d108e7727cd`, target `linux-x86_64`; compiler checkout untouched |
| Default Python | `3.14.10` |
| Python 3.12 run | `/home/teefan/miniforge3/bin/python3.12` = `Python 3.12.16` |
| Host / C compiler | Linux `6.18.68-1-MANJARO` x86_64, Intel Core i9-9900KF (16 logical CPUs), 31 GiB RAM, `cc (GCC) 16.2.1 20260810` |
| Push / remote CI | **Not pushed**: repository practice / prior handoff requires separate authorization for push. GitHub Actions run `50616890069` on the starting baseline failed as reported; it was inspected to reproduce the Python 3.12 `ValueError: I/O operation on closed file`. **No remote CI exists for any M4.3.1 commit.** |

Commits from starting `fb7e166` to tested `f3acf77`:

1. `d537ded` `fix: restore reader-race test on Python 3.12 and prove lock contention`
2. `88dcb85` `fix: unify single and multi history in chronological transaction order`
3. `2ee858b` `fix: validate journal evidence read-only before recovery writes`
4. `9c9b7c4` `fix: check filesystem sync failures and preserve uncertain recovery evidence`
5. `3fec482` `fix: persist draft batch mutations and replay records atomically`
6. `4a4ed66` `test: parameterize crash and recovery matrix for commit, undo and redo`
7. `a395c55` `fix: sync newly created project lock directory`
8. `8cf9170` `docs: document M4.3.1 preflight, sync, retry and history guarantees`
9. `f3acf77` `fix: release single-commit hash temporaries and fix clear_recovery failure binding`

Exact clean-copy verification commands (run from `/tmp/opencode/m431/clean`, extracted via
`git archive f3acf77 | tar -x -C /tmp/opencode/m431/clean`):

```sh
python3 --version                         # Python 3.14.10
./scripts/check-toolchain.sh              # exit 0: mtc 0.39.1
/usr/bin/time -p ./tools/verify.sh        # exit 0; real 190.03s, user 266.51s, sys 31.39s
git diff --check                          # exit 0 (no whitespace errors)
```

Additional Python 3.12 run from the same clean copy at `f3acf77`:

```sh
/usr/bin/time -p /home/teefan/miniforge3/bin/python3.12 tools/m43_transaction_cases_test.py
# exit 0; real 38.89s, user 31.66s, sys 6.87s; all 18 M4.3 groups passed
```

Observed verification counts at `f3acf77` (not inherited from the prior handoff):

- In-language tests: **62 passed, 0 failed across 18 files** normally and **62 passed, 0 failed across 18 files** again under `--sanitize` (ASan/UBSan/LSan): runtime 38 tests/8 files, dev 14/6, Lantern 2, Orchard 2, Workshop 5, cross-package 1.
- M3.5 scripts (discovery, durability, agent workflow, Workshop, clean bootstrap): **14 `ok` lines, all passed**.
- M3.6 scripts (toolchain, metadata, runner identity, legal actions, stale generated): **15 `ok` lines, all passed**.
- M4.1 scripts (runner failure identity, scene cases, scene demo, compiled scene consumer): **31 `ok` lines, all passed**; consumer printed `scene_consumer OK west=60 east=45 target_template=20 veteran_template=35 fresh_west=35`.
- M4.2 scripts (resource cases, resource demo, compiled resource consumer): **9 `ok` lines, all passed**; consumer printed `recipe_cost=2 station1_wood=1 station2_wood=1 planks=1 independent=true failures=missing_asset,wrong_type,missing_binding`.
- M4.3 cases (`tools/m43_transaction_cases_test.py`): **18 groups passed**; demo `tools/m43_transaction_demo.py`: passed.
- Memory diagnostics (`tools/memory_check.sh`):
  - Stress RSS (80 cycles, warm-up 20): `rss_warmup_kb=7100 rss_final_kb=7116 checksum=16799`.
  - Composition bench: `instances=64 resolved_nodes=129 components=64 resolve_ms=4.696387 instantiate_ms=1.026606 rss_kb=8676`.
  - Resource bench: `consumers=64 resources=2 attach_ms=14.398977 read_ms=0.428066 checksum=192 rss_kb=7028`.
  - Valgrind (10 cycles): `in use at exit: 0 bytes in 0 blocks`; `40,112 allocs, 40,112 frees`; `All heap blocks were freed`; `ERROR SUMMARY: 0 errors`.
- Demo transcript (`tools/demo.py --check docs/transcripts/demo.txt`): passed; pre-regeneration `scripts/check-generated.sh` passed.
- Post-verification artifact check: diffing the clean copy against a fresh archive of `f3acf77` showed **no tracked/generated artifact differences**; only untracked `.boba/{lock,tmp}` runtime directories under the three example fixtures were created by execution.

## 2. Findings: failing example, root cause, changed files, regression, observed result

| Finding | Failing example reproduced | Root cause | Changed files | Regression | Observed result |
|---|---|---|---|---|---|
| **1. CI + reader isolation** | GitHub run `50616890069` failed with `ValueError: I/O operation on closed file` at `writer.communicate()` under Python 3.12; old test also used dead/stubbed cleanup and `/proc` PID state as a contention proof | Both Popen objects closed `stdin` manually before `communicate()`; test never terminated/reaped children and never deterministically observed the shared lock path | `tools/m43_transaction_cases_test.py`, `packages/dev/src/boba/dev/io_util.mt` | `case_reader_race_crash_recovery_and_io_failures` (`run_reader_race_once`, timeout cleanup, interrupted-writer variant) | Request input now comes from a rewound temporary file; real `acquire_shared_lock` optionally performs a nonblocking probe under `BOBA_TEST_SHARED_LOCK_PROBE` and records `would_block` before continuing to normal blocking `flock`. **10/10 isolated races** observed `would_block`, reader stayed alive until writer release, then read coherent `r2` actions/bytes. Forced timeout + SIGTERM-ignoring helper terminated/killed/reaped with no live children; interrupted writer at `txn_after_publish_0` (exit 92) was recovered by the next reader before serving. Passed under Python 3.12.16 and 3.14.10. |
| **2. Chronological history** | Single commit after multi produced null-`changes` record; `find_last_applied_transaction` skipped it, so undo skipped the human edit; mixed sequences failed | Transaction selector only understood structured `changes` records; new single commits stored legacy docs with no `changes`/`txn_id`; legacy records had no mapping | `packages/dev/src/boba/dev/authoring.mt`, `packages/dev/src/boba/dev/txn_ops.mt`, `packages/dev/src/boba/dev/state.mt`, tests | `case_mixed_history_chronology_and_legacy`, `assert_keyed_operation_replay`, legacy fixture/undo/insufficient-evidence cases | New single commits persist one structured `changes` entry and `txn_id`; legacy records map to deterministic `legacy:<revision>` identities and reconstruct exact before/after bytes from stored documents/values + disk hashes. All required A/B sequences, same-document edits, red-branch clearing, external-edit refusals, legacy field/document/undo fixtures, and insufficient legacy evidence (`BOBA_HISTORY_CORRUPT`, exit 3, no mutation) passed. Existing single-only repeated-undo compatibility remains. |
| **3. Journal preflight** | Mutating a post-decision journal (drop entry, empty list, duplicate path/index, change revision/kind/identity/hash, damage last staged file, tamper state/receipt/draft) could cause recovery to write files/state before discovering inconsistency | `load_journal` only parsed JSON shapes; recovery trusted entries/state/history before writing; no old/new-state or draft/receipt ownership checks | `packages/dev/src/boba/dev/journal.mt`, tests | `case_journal_preflight_before_recovery_writes` (15 mutations), partial-publication and new-state repeats | Read-only preflight validates manifest schema/identity/kind/revision/history event, undo/redo inverse/forward target relationship, one-to-one change/entry mapping with canonical paths/indices/hashes/stage paths, state phase (old or exact new, rejects unrelated/newer), draft ownership, receipt ownership and destination/staged evidence before any write. **15/15 corruptions** returned `BOBA_RECOVERY_CONFLICT` repeatably with byte-for-byte fixture snapshots unchanged and manifest/staging preserved; legitimate partial publication consumed staging and recovered; already-saved new state recovered without duplicate history; unrelated draft/receipt preserved, conflicting same-scope receipt rejected. |
| **4. Sync failures** | `flush_directory` swallowed open/fsync/close errors; deferred cleanup erased staging when decision-rename directory sync failed while in-memory flag was false; legacy publish ignored flush/cleanup errors | `flush_directory` returned `void`, atomic writer did not distinguish post-rename sync error, cleanup ignored failures | `packages/dev/src/boba/dev/io_util.mt`, `packages/dev/src/boba/dev/journal.mt`, `packages/dev/src/boba/dev/state.mt`, `packages/dev/src/boba/dev/authoring.mt`, tests | `case_io_fault_injection_and_recovery`, `case_draft_batch_retry_atomicity` sync cases | Checked directory open/fsync/close and durable/atomic writers propagate contextual first errors; directory creation chains and cleanup sync affected parents; decision-manifest post-rename sync failure preserves manifest/staging and returns `BOBA_RECOVERY_REQUIRED`; all injected pre/post-decision faults converged after clear. See fault outcome table below. |
| **5. Draft batch atomic retry** | Crash after `drafts.json` save but before `idempotency.json` save lost accepted response/version replay; generic idempotency writer ignored storage errors; no-op keyed batches did not persist replay | Draft mutation and replay record lived in two independent files/boundaries; generic writer discarded errors | `packages/dev/src/boba/dev/protocol.mt`, `state.mt`, `draft_ops.mt`, `operations.mt`, `txn_ops.mt`, `io_util.mt`, tests | `case_draft_batch_retry_atomicity` (crash exit 100/101, no-op, storage failures, later edit, discard/removal, concurrent duplicate) | Keyed accepted batch response replay stored in optional `drafts.json` `replays` array in the **same atomic write** as draft version/content (`draft_sync`), checked before draft lookup/ownership/envelope using shared `protocol.idempotency_scope`/`request_payload_hash`. Before-persist crash applied once on retry; after-persist crash (exit 101) replayed original result with exactly one increment and no generic store yet; no-op batch persisted replay with version 0; replay survived later edits and discard removal; same key different payload returned `BOBA_IDEMPOTENCY_CONFLICT` with no mutation; two concurrent create-batches both returned the same result with one version increment/one resource; draft-save, idempotency-publish and post-rename sync failures returned errors (no success with lost replay) and recovered/replayed on retry. Authored files stayed untouched until commit. |
| **6. Crash matrix all operations** | Existing matrix only covered multi commit; undo removal/redo recreation and recovery interruption were not parameterized | Test coverage gap (not an engine defect); recovery hooks needed exercise for all three kinds | `tools/m43_transaction_cases_test.py` | `case_transaction_crash_matrix_commit_undo_redo` | **28/28** applicable initial crash point cases passed (commit 10; undo 9; redo 9), plus 6 recovery interruption crash events and 6 fail-closed cases. Every hook asserted exact exit code; exact bytes, stable IDs, binding, revision, history/redo stack, drafts, keyed replay, restart ×2, independent follow-up and gameplay tables checked. See matrix section below. |

**Disproved hypothesis / rejected mechanism:** no engine finding was disproved; all described findings reproduced. The old reader-isolation test's assumption that a sleeping live PID or `/proc/<pid>/wchan` string proved lock contention was **disproved** and replaced by deterministic instrumentation inside the real `flock` path (`would_block` probe) plus bounded process cleanup. During implementation, an initial assumption that releasing journal entry strings after cleanup was harmless was also disproved by the staging-fault test leaving stage files behind; the deferred cleanup order was corrected to clean before releasing entries and the test now verifies no leftovers.

## 3. Required traces and matrices

### 3.1 Mixed-history trace (fresh process per request; exact content snapshots)

Definitions: **A** = multi commit `workshop_ops` (updates `recipe.plank` 2→4, creates `recipe.apprentice`, rebinds `workshop_b` craft binding); **B** = normal single-mode commit (`recipe.plank` wood_cost→4, or `scene.workshop_b` station.enabled→false for the same-document case). Captured byte snapshots for the whole `content/` tree and persisted state/history/revision/redo stack:

| Sequence | Observed revisions and exact result |
|---|---|
| `A, B, undo, undo, redo, redo` | `r2` A-only → `r3` A+B → `r4` undo B restores A-only bytes → `r5` undo A restores original bytes → `r6` redo A restores A-only bytes → `r7` redo B restores A+B bytes. History kinds `commit,commit,undo,undo,redo,redo`; txn ids `r2,r3,r3,r2,r2,r3`; redo stack empty. A keyed undo retry returned `r4` and byte-identical state without popping another item. |
| `B, A, undo, undo, redo, redo` | `r2` B-only → `r3` B+A → `r4` undo A restores B-only → `r5` undo B restores original → `r6` redo B restores B-only → `r7` redo A restores B+A (same bytes as B+A). History kinds `commit,commit,undo,undo,redo,redo`; txn ids `r2,r3,r3,r2,r2,r3`; redo stack empty. |
| `A` then `B` editing same document | `r2` A → `r3` B changes `workshop_b` bytes; undo `r4` restores exact A bytes; undo `r5` restores exact original bytes; redo `r6` A bytes then redo `r7` B bytes. |
| `A, undo, new single commit, redo` | `r2` A, `r3` undo → original with redo stack `[r2]`; new single commit `r4` clears branch; `history.redo` returns `BOBA_NOTHING_TO_REDO` with bytes/state unchanged. |
| `B, undo, new multi commit, redo` | Same branch rule: new multi commit `r4` clears redo branch; `history.redo` returns `BOBA_NOTHING_TO_REDO`, state unchanged. |
| Pre-upgrade single-history fixture then A | Legacy field fixture (`inventory.wood` 3→4) plus A: `r3` both applied; undo `r4` reverses A leaving legacy-applied bytes; undo `r5` reverses legacy to exact original; redo `r6` legacy-applied; redo `r7` A+legacy. Pre-upgrade document-form fixture (`changes`/`txn_id` stripped) navigated identically. Legacy old undo-record fixture (`commit r2` + `undo r3`) reversed/redid with new transactions without corruption. |
| Legacy record lacking enough information | Bogus `before_hash` on old record: undo returned exit 3 `BOBA_HISTORY_CORRUPT`; state bytes, revision, history and all authored files unchanged; did not jump to older valid record. |
| External change before undo/redo | External edit to `recipe_plank` before undo B: `BOBA_CONFLICT`, external bytes untouched, state bytes/revision unchanged. External edit to `workshop_b` before undo A: same refusal. Reused `apprentice.resource.json` before redo A: `BOBA_CONFLICT`, external bytes preserved; removing external file allowed redo to recreate exact bytes. |

### 3.2 Crash matrix by operation

Payloads: commit uses mixed creation+update transaction (3 changed documents, `txn_after_*` hooks); undo removes created `apprentice.resource.json` (entry 0) and restores two files; redo recreates it and reapplies two updates. All 28 point cases asserted the actual hook exit code and then checked exact `content/` snapshots, stable IDs, bindings, gameplay tables (A rejected/wood3/planks0, B accepted wood2/planks1, C accepted wood0/planks1 for committed; all accepted wood1/planks1 etc. for baseline), revision `r2`/`r3`/`r4`, history length 1/2/3 with kinds/txn ids/undo_of/redo_of, redo stack `[]`/`["r2"]`/`[]`, draft status, keyed retry, two fresh restarts, no journal/staging/temp leftovers, and a new independent commit (`r3`/`r4`/`r5`).

| Interruption (actual hook) | Exit | Commit | Undo (removal at publish 0) | Redo (recreation at publish 0) |
|---|---:|---|---|---|
| After staging, before decision (`txn_after_staging`) | 90 | Prior `r1` snapshot/draft intact; next read discards staging; retry commits `r2` once | Prior `r2` committed snapshot intact; retry undo `r3` removes file | Prior `r3` undone snapshot/redo stack intact; retry redo `r4` recreates file |
| After decision (`txn_after_decision`) | 91 | Full `r2` result on recovery | Full `r3` result on recovery | Full `r4` result on recovery |
| After publication 0 (`txn_after_publish_0`) | 92 | Creation published; recovery completes | Removal published; recovery completes | Recreation published; recovery completes |
| After publication 1 (`txn_after_publish_1`) | 93 | Two entries published; recovery completes | Restore 1 published; recovery completes | Two entries published; recovery completes |
| After publication 2 (`txn_after_publish_2`) | 94 | All files published; recovery completes state/draft/receipt | All files restored; recovery completes state/receipt | All files restored; recovery completes |
| After state save (`txn_after_state_save`) | 140 | State `r2`, draft still present → recovery removes draft/receipt | State `r3` → recovery receipt/cleanup | State `r4` → recovery receipt/cleanup |
| After draft removal (`txn_after_draft_remove`) | 141 | Commit only: draft removed, receipt absent → recovery saves receipt/cleanup | **Inapplicable** (undo/redo have no `draft_id`; no draft removal code path) | **Inapplicable** (same) |
| After receipt save (`txn_after_receipt_save`) | 142 | Recovery cleans staging/manifest | Same | Same |
| Before cleanup (`txn_before_cleanup`) | 143 | Recovery removes staged files/manifest, one history event | Same | Same |
| After cleanup (`txn_after_cleanup`) | 144 | Final state already durable/receipt present; keyed retry replays `r2`, no manifest remains | Keyed retry replays `r3` | Keyed retry replays `r4` |
| Recovery interrupted after publication 0 (`txn_recovery_after_publish_0`) then after recovery state save (`txn_recovery_after_state`) | 160 then 191 | Another restart converges `r2`, one history event, draft removed once | Another restart converges `r3`, one undo event, file stays removed | Another restart converges `r4`, one redo event, file recreated once |
| Corrupt staged payload or unknown target contents | 3 (`BOBA_RECOVERY_CONFLICT`) | Journal/staging/target preserved byte-for-byte; repeated recovery same refusal | Same, including unknown replacement at removed target | Same, including unknown pre-existing file at recreated target |

**Inapplicable checkpoint explanation:** `txn_after_draft_remove` (141) is exercised for commit because a commit consumes/removes its draft after state save. Undo and redo are requested without a draft transaction and never read/remove drafts, so that hook is genuinely inapplicable; `txn_after_state_save` immediately followed by receipt/cleanup covers the same transition point for them.

### 3.3 Reader contention and cleanup evidence

- Real lock probe: reader's `acquire_shared_lock` attempted `flock(LOCK_SH|LOCK_NB)`, recorded `would_block` in the test probe file, then continued through normal blocking `flock(LOCK_SH)`. While writer paused after publication 0, probe showed `would_block`, reader remained running, release yielded reader `r2`, coherent legal actions/bindings/bytes; repeated **10/10**.
- Forced timeout: blocked reader timed out on a 0.2s bounded `communicate()`, cleanup released barrier, terminated and reaped; a separate SIGTERM-ignoring helper was killed after bounded grace and reaped; `/proc` scan found no matching children.
- Interrupted writer: crash `txn_after_publish_0` exit 92 left manifest + partial files; next reader (`runtime.legal_actions`) recovered `r2` before serving, cleared manifest, removed draft, one history event, exact reference bytes.

### 3.4 Synchronization and receipt fault outcomes

All injected via test-only `BOBA_TEST_IO_FAIL_POINT` / `BOBA_TEST_CRASH_POINT` hooks; fault cleared before retry.

| Fault point | Observed response | Evidence/restart outcome |
|---|---|---|
| `stage_write`, `stage_sync` | exit 1 `BOBA_IO` | No manifest/staging/temp left; draft/state/content unchanged; retry commit `r2`, one history |
| `decision_sync` (post-rename manifest directory sync) | exit 3 `BOBA_RECOVERY_REQUIRED` | Manifest `decision:true` and all staging preserved; pre-recovery content/state unchanged; next read recovers `r2`; retry returns same result |
| `target_rename` (commit target), `state_publish`, `state_sync`, `receipt_publish`, `receipt_sync` | exit 3 `BOBA_RECOVERY_REQUIRED` | Manifest/staging preserved; next read recovers complete `r2` (including after post-rename state/receipt sync errors); draft removed once, receipt one entry, one history event; keyed retry same result |
| `undo_remove` during undo | exit 3 `BOBA_RECOVERY_REQUIRED` | Manifest retained, file not removed before recovery; next read completes undo `r3` (file removed, baseline gameplay/bytes, redo stack `["r2"]`); keyed undo retry returns `r3` without popping; redo `r4` restores file/bytes |
| Recovery-time `target_rename`, `state_publish`, `receipt_publish` | exit 3 `BOBA_RECOVERY_REQUIRED` each | Manifest retained across faults; state stayed `r1` for first two, `r2` after publish before receipt fault; final fault-free read completed `r2`, one history event, receipt present |
| Legacy single-doc publication `state_sync` | exit 3 `BOBA_RECOVERY_REQUIRED` | `.boba/recovery.json` retained; next read recovered `r2`, cleared record, preserved edited field/history once |
| Draft batch `draft_batch_save` | exit 1 `BOBA_IO` | Draft bytes/version 0, no replay, authored files untouched; retry succeeds once |
| Draft batch `idempotency_publish` (changed/no-op) | exit 1 `BOBA_IO` (not success) | Draft mutation + `drafts.json` replay retained; generic `idempotency.json` absent; retry replays original result, still one version increment (no-op stays 0) |
| Draft batch `draft_sync` (post-rename draft sync) | exit 1 `BOBA_IO` (not success) | Renamed `drafts.json` retains version 1 + replay; retry replays version 1 without duplicate increment |
| Draft batch crash `draft_batch_before_persist` / `draft_batch_after_persist` | exit 100 / 101 | Before: no disk mutation, retry applies once. After: version 1 + replay durable without generic store; retry returns original result; replay survives subsequent edit/discard removal; same-key changed payload conflicts |

## 4. Compatibility, limitations, and unresolved risks

- **Existing projects/data:** `boba.state.v1`, `boba.drafts.v1`, `boba.recovery.v1`, `boba.idempotency.v1`, v1/v2 scenes, resources, snapshots and reports remain readable; `docs/m43-handoff.md` is preserved unchanged as the historical M4.3 report. Old drafts without `mode` load as `single`; old `recovery.json` is processed before the transaction journal; old history entries without `changes` or `txn_id` (including old undo records) use deterministic `legacy:<revision>` reconstruction and explicit `BOBA_HISTORY_CORRUPT` when evidence is insufficient. New optional `drafts.json` `replays` is ignored by older data readers only in the sense that old files load without it; forward compatibility with binaries predating M4.3.1 is not claimed.
- **Single-mode behavior:** Single-mode restrictions/one-document guard, property/resource/edit undo behavior, old single-only repeated-undo compatibility, and legacy `recovery.json` publication remain; new single commits additionally write structured one-entry history. Existing exact-byte restoration now restores original formatting (a compact-format dev assertion was updated to accept exact original bytes while checking the value).
- **Retention policy:** Draft batch replays live in `drafts.json` until removed with the store (they are retained across later edits, commit draft removal, and discard; subject to the existing 8 MiB drafts quota); generic idempotency entries retain existing unbounded behavior. Replays are checked before draft lookup so retries after removal can still replay when the generic store is absent/failed.
- **Scope limits:** `scene.instance.make_unique`/`unpack` remain standalone and are not accepted inside `draft.batch`; no general file deletion, bulk moves, global reference rewriting, automatic merge, M4.4 save migrations, UI, rendering, MCP/model integrations, binary packing/importers, or fourth game.
- **External readers/power loss:** Only Boba requests are reader-synchronized; unmanaged external tools are not. Process-crash consistency is demonstrated on a trusted local filesystem with same-filesystem atomic renames and file/directory fsync; physical power-loss behavior still depends on filesystem/device fsync semantics and was **not** tested by simulated process exits. Unmanaged readers can observe partial file sets during publication.
- **Compiler:** Live `mtc.inspect.v1` remains blocked on pinned `mtc 0.39.1`; legacy `mtc parse` metadata mode remains explicit and reported.
- **Residual risks:** Recovery preflight and post-decision recovery are intentionally conservative—any unknown destination bytes or damaged evidence fail closed with the journal preserved. Replay retention grows with keyed batches in `drafts.json`; large projects should keep keys scoped and monitor the drafts quota. Generic storage failures after non-batch draft operations now return errors but those non-batch operations do not have the same per-store replay ledger as `draft.batch`.

## 5. Push / remote verification status and final status

Push was not authorized under the repository's existing policy, so no commit was pushed and no GitHub Actions run was triggered for M4.3.1. Local verification at the tested implementation revision `f3acf77` is fully green (clean-copy `./tools/verify.sh` exit 0 in 190.03s, plus Python 3.12.16 M4.3 cases exit 0). A docs-only handoff commit follows `f3acf77`; code/tests/implementation docs are unchanged from the tested revision. Remote CI on the submitted branch remains pending authorization/push.

**VERIFICATION PENDING** — local verification is green; the only missing evidence is remote GitHub Actions execution for the submitted revision because push/remote CI was not authorized.
