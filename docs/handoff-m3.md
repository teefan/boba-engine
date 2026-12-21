# Milestone 3 handoff — upstream durable filesystem and locking

Date: 2026-12-21.  Status: **implemented and locally verified**; hosted CI
was not run.  This is the Boba copy of the canonical report in
`MTLang/docs/handoff-m3.md`; Boba-specific migration details are in
`docs/durable-fs.md`.

## Repository revisions

| Repository | Branch | Starting revision (Milestone 2) | Milestone 3 implementation revision |
|---|---|---|---|
| `teefan/mt-lang` | `work/mtc-inspect-boba` | `afca4bb45649cce86b81ddc15a364fb3c3b01407` | `7ee9525d8ade461b4f7dadba5c03da3f30a0f009` plus docs/ledger follow-up `ea84670d962261bf950a99be1bd5108561330be2` |
| `teefan/boba-engine` | `work/compiler-inspect-adapter` | `f9a991b375011f719853b15b6928b886edd10228` | `2609c5fb3b816aa53c620c824ad38b0575acf7ba` plus this report follow-up |

Released `mtc 0.41.0` pin in `toolchain.env` and installed control compiler
remain unchanged.  No tags/releases/merges/pushes were performed.

## Changed files

### Milk Tea

- New `std/fs/durable.linux.mt` — Linux implementation of durable
  replacement, durable direct writes, directory sync, durable directory
  creation and blocking/nonblocking shared/exclusive `flock` locks.
- New `std/fs/durable.mt` — fallback implementation for targets without a
  verified backend; every operation fails explicitly with
  `ErrorKind.unsupported` (no silent weakening).
- New `std/c/durable.mt` + `std/c/durable_support.h` — POSIX/libc support:
  exclusive same-directory temp open (`O_CREAT|O_EXCL|O_CLOEXEC`), complete
  write loop/EINTR handling, `fsync`, checked close, directory `fsync`,
  target open/truncate, `flock` lock/unlock and structured error messages.
- `projects/mtc/src/mtc/packages/lock.mt` — compiler package-lock writer now
  uses `durable.write_text_atomic`, replacing manual create/write/rename with
  no exclusive temp creation/sync/parent-dir sync; failures propagate, and a
  replaced-uncertain result is surfaced rather than claimed durable.
- New `test/mt/fs_durable_test.mt` (4 tests) and
  `tools/fs_durable_smoke.sh` (process-level contention/exit/concurrency).
- New `docs/durable-fs.md`; README standard-library entry; reviewed
  `tools/golden/cli.json` re-recorded for the two `std list` rows (`fs.durable`
  module added).

### Boba Engine

- New `packages/dev/candidate/boba/dev/io_util.mt` — staged shared-backend
  adapter preserving Boba's `io_util` API (`WriterLock`, `*_durable`,
  `flush_directory`, `write_text_atomic[_with_sync_point]`, writer/shared
  locks) while delegating primitives to `std.fs.durable` and retaining Boba's
  `BOBA_TEST_IO_FAIL_POINT`/`BOBA_TEST_SHARED_LOCK_PROBE` behavior and
  `BOBA_IO`/`ATOMIC_POST_RENAME_CODE` mapping.
- New `tools/durable_shared_migration_test.py` — copies checkout to a
  temporary workspace, overlays the candidate adapter, rebuilds/regenerates
  with the candidate compiler, and runs Boba's complete verification suite.
- New `docs/durable-fs.md`; `docs/toolchain.md` and `README.md` document the
  candidate migration command/evidence.
- Default pinned `packages/dev/src/boba/dev/io_util.mt` and all journal /
  authoring / transaction policy files remain on the compatibility path for
  released 0.41.0; no Boba business policy moved into the shared primitive.

## Design decisions

- **Explicit outcome model.** `std.fs.durable` returns `Result[WriteOutcome,
  Error]`: a failure means no publication (old target intact, temp cleanup
  attempted); success `state == durable` means write/fsync/checked-close/
  atomic-rename/parent-fsync confirmed; success `state == replaced_uncertain`
  means rename completed (new bytes visible) but parent sync failed or a
  post-rename hook aborted, with a `detail` message.  `write_*_durable` is
  intentionally separate and documented as non-atomic/truncating, not a
  replacement claim.
- **Exclusive same-directory temps and checked stages.** Temp creation uses
  unique sibling names with `O_EXCL|O_CLOEXEC` (retry on `EEXIST`), writes
  handle partial writes/EINTR, fsync retries EINTR, every close is checked,
  rename is atomic within the target directory, and parent directory is
  opened `O_DIRECTORY` and fsynced.  `create_directories_durable` fsyncs the
  shallowest existing parent then each created directory shallow-to-deep.
- **Caller-owned fault injection.** Shared `__with` functions accept
  `WriteOptions { create_parents, mode, hook_context }` and a non-capturing
  `StageHook(stage, path, context) -> bool`.  Returning false at a pre-rename
  stage cleans up and fails before publication; returning false at
  `after_rename`/`before_parent_sync` returns `replaced_uncertain`.  Boba keeps
  its env-var injection entirely in `io_util.mt` via `hook_context =
  sync_point`; no Boba names or env vars enter `std.fs.durable`.
- **Locks.** Linux `flock(2)` on an `O_RDWR|O_CREAT|O_CLOEXEC` lock file
  created with durable parent directories.  Blocking acquire retries EINTR;
  nonblocking returns `Result[Option[FileLock], Error]` with `None` for
  contention; `FileLock.release()` explicitly unlocks and checked-closes
  (idempotent).  Locks are per open-file-description/advisory; process exit
  releases kernel locks; network-filesystem behavior is documented as outside
  guarantees.  No whole-transaction atomicity is claimed from single-file
  replacement or locking.
- **Platform honesty.** Linux is implemented/tested; Windows/WASM resolve the
  pure-MTLang fallback module that returns `ErrorKind.unsupported`, preventing
  accidental non-durable behavior.  The fallback module compiles under the
  normal checker.
- **Staged Boba migration.** Boba's candidate adapter delegates primitives
  while preserving all recovery/journal/crash policy locally; crash matrix,
  reader isolation, retry/idempotency behavior and exact Boba error codes are
  validated unchanged under the candidate compiler.  Default pin retains
  compatibility until a compatible release is selected by the maintainer.

## Reproducible commands

```sh
# Milk Tea
cd /path/to/MTLang
tools/bootstrap.sh --fast
build/stage2/mtc test test/mt/fs_durable_test.mt -I . --timeout 120
build/stage2/mtc test test/mt/fs_durable_test.mt -I . --timeout 120 --sanitize
tools/fs_durable_smoke.sh build/stage2/mtc
build/stage2/mtc test projects/mtc/test -I . --timeout 120
tools/mtc-tools conformance --self build/stage2/mtc
tools/mtc-tools strict_types_census --self build/stage2/mtc --fail-on-warning -q --jobs 4
tools/mtc-tools golden_cli --expect tools/golden/cli.json --self build/stage2/mtc -q
tools/mtc-tools golden_diag check std examples --expect tools/golden/diag.json --self build/stage2/mtc -q
tools/mtc-tools golden_lint --self build/stage2/mtc --expect tools/golden/lint.json -q
tools/mtc-tools golden_format --self build/stage2/mtc --expect tools/golden/format.json -q
tools/gates.sh --only strict_c --run --quiet
tools/format_lint.sh --check
tools/mtc-tools refactor_guard --check --strict --ratchet
tools/mtc-tools split_build --self build/stage2/mtc --jobs 4
tools/mtc-tools watch_smoke --self build/stage2/mtc --soak 100
tools/mtc-tools docs_smoke --self build/stage2/mtc

# Boba pinned verification (released 0.41.0)
cd /path/to/BobaEngine
env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh

# Boba full shared-backend verification with candidate compiler
BOBA_CANDIDATE_MTC=/path/to/MTLang/tmp/mtc-inspect-candidate \
BOBA_CANDIDATE_COMMIT="$(git -C /path/to/MTLang rev-parse HEAD)" \
python3 tools/durable_shared_migration_test.py
```

## Verification results (local)

- Milk Tea: bootstrap fixed point `stage2.c == stage3.c`; `test/mt`
  **247 files / 0 failed**; `projects/mtc/test` **29 files / 0 failed**
  (includes `test_lock_round_trip_and_check`); `fs_durable_test` 4/4 normal
  and 4/4 under `--sanitize`; `tools/fs_durable_smoke.sh` OK (nonblocking
  contention, blocking acquisition, explicit release, process-exit release,
  concurrent readers/writers observed only complete old-or-new files);
  conformance 87/87; strict-types census 0 warnings; strict C self-build
  `-Werror` ok; golden CLI 285/285 differ=0 (two reviewed `std list` rows
  re-recorded), diag/lint/format differ=0; `format_lint` 1000 files clean;
  strict refactor guard ok; split-build full, watch soak 100, docs smoke ok.
  Fallback `std/fs/durable.mt` checked directly.
- Boba pinned `env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh`:
  **verification OK** (8 runtime / 6 dev / 1 cross / 1 each example test files,
  0 failed; sanitizer sweeps clean; Valgrind memory check OK; M3.5–M4.3 suites
  and demo passed).
- Boba shared-backend full verification via
  `tools/durable_shared_migration_test.py`: **verification OK** with candidate
  `0.41.0` (binary SHA-256 `dc72a36c...`, std root `MTLang/std`), including
  8/6/1/1/1/1 test files, sanitizer sweeps clean, `memory_check OK`,
  `durability tests OK`, `m43 transaction cases OK` (crash/IO-fault matrix,
  reader isolation, retry/idempotency) and `m43 transaction demo OK`; evidence
  `tmp/durable_shared_migration_evidence.json`.  (Replacement test for
  reader/writer interruption also in `fs_durable_smoke.sh`.)
- No current local failures.  Earlier development issues (captured-proc test
  leak found by ASan, missing docs copy in temporary workspace) were fixed and
  re-run cleanly.

## Skipped checks / limits / hosted status

- Hosted CI was not run (no push/vars update; no hosted link); M1 workflow
  remains gated.
- Windows/WASM durable operations are deliberately unsupported (explicit
  `ErrorKind.unsupported` fallback); Linux only was exercised.  Network
  filesystem `flock`/`fsync` semantics are not verified.
- The Boba default still compiles with pinned 0.41.0 (which lacks
  `std.fs.durable`), so shared-backend validation uses the documented candidate
  overlay rather than switching the default checkout.

## Before / after example

Before, compiler `packages/lock.mt` created a temp with
`fs.create_temporary_file`, wrote/renamed it without fsyncing the file or
parent directory, and Boba's `io_util` used non-exclusive temp names with
unsynced directory durability.  After, both use one shared primitive:

```text
write_text_atomic_with_sync_point(path, content, "state_sync")
  hook("#state_sync", before_parent_sync) -> false
  => Replaced, durability uncertain (target has complete new bytes, temp gone)
```

A pre-rename injected failure returns `Result.failure(aborted_by_hook)`,
leaves the target's old bytes intact and removes the exclusive temp sibling;
a `before_rename`/`after_write` failure exits as failure before publication;
a normal write returns `PublishState.durable` after parent directory sync.

## Workaround status and remaining work

- Removed in compiler: manual `create_temporary_file` + `write_text` + rename
  sequence in `lock.mt` is replaced by shared atomic durable replacement.
- Prepared in Boba: candidate `io_util.mt` covers atomic/durable/dir/lock
  primitives and preserves Boba fault injection/crash policy; compatibility
  `io_util.mt` remains only because released 0.41.0 lacks the new module.
- Remaining program milestones: Milestone 4 (typed serialization using
  compile-time reflection), Milestone 5 (measurements/final handoff).
