# Durable filesystem and lock migration (Milestone 3)

Milk Tea now provides shared `std.fs.durable` primitives (documented in
`MTLang/docs/durable-fs.md`): exclusive same-directory atomic replacement,
durable writes, checked directory sync, durable directory creation, and
blocking/nonblocking shared/exclusive advisory locks with explicit release.
The released 0.41.0 pin does not ship this module yet, so Boba keeps the pinned
compatibility implementation in `packages/dev/src/boba/dev/io_util.mt`.

## Staged Boba adapter

`packages/dev/candidate/boba/dev/io_util.mt` is the staged shared-backend
replacement.  It preserves Boba's public `io_util` surface and all Boba policy
locally while delegating primitive operations:

- `create_directories_durable`, `write_text_durable`, `flush_directory` call
  `std.fs.durable` and map neutral errors to Boba `BOBA_IO` messages.
- `write_text_atomic` / `write_text_atomic_with_sync_point` pass a non-capturing
  `boba_atomic_stage_hook` through `WriteOptions.hook_context = sync_point`.
  Existing `BOBA_TEST_IO_FAIL_POINT` injection is checked only in Boba at
  `before_parent_sync`; injected or real post-rename failures map to
  `ATOMIC_POST_RENAME_CODE` (normalized by `write_text_atomic` to `BOBA_IO`),
  preserving state/journal recovery evidence and retry behavior.  Pre-rename
  failures return `BOBA_IO` and leave the old target intact.
- `acquire_writer_lock` / `acquire_shared_lock` use `std.fs.durable` blocking
  exclusive/shared locks and preserve `WriterLock { fd, locked }`, explicit
  `release()`, and the `BOBA_TEST_SHARED_LOCK_PROBE` nonblocking contention
  probe (recording `acquired` or `would_block` before the blocking path).
- All transaction/journal policy remains in Boba: `authoring.mt` recovery
  records/crash points, `journal.mt` staging/WAL decision/recovery preflight,
  history/undo/redo and reader-isolation checks were not moved into the shared
  primitive.  Journal `fs.rename` calls remain transaction orchestration using
  `io_util.flush_directory` and `io_util.write_text_durable`.

## Verification

Run the full shared-backed Boba verification (temporary workspace overlay,
candidate compiler, regenerated artifacts, full pinned gate suite):

```sh
cd ../BobaEngine
BOBA_CANDIDATE_MTC="$PWD/../MTLang/tmp/mtc-inspect-candidate" \
BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
python3 tools/durable_shared_migration_test.py
```

Local result (evidence `tmp/durable_shared_migration_evidence.json`): full
Boba `tools/verify.sh` under the shared backend returned `verification OK`
with 8/6/1/1/1/1 test files passing, sanitizer sweeps clean, `memory_check OK`,
`durability tests OK`, `m43 transaction cases OK` (crash matrix, reader
isolation, retries, injected I/O faults) and `m43 transaction demo OK`.
The normal pinned `env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh` remains
green on released 0.41.0 with the compatibility `io_util.mt`.

## Compatibility and retirement

The candidate adapter can replace the compatibility `io_util.mt` once a
compatible Milk Tea release containing `std.fs.durable` is selected by the
maintainer; `toolchain.env` was not changed.  `std.fs.durable` reports
`ErrorKind.unsupported` on Windows/WASM until implemented, and Linux `flock`
is advisory/network-FS caveats apply; single-file replacement or locks are not
a claim of whole-transaction atomicity.
