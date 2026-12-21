# Toolchain compatibility

Updated on 2026-12-21 for the 0.41.0 pin plus the explicit candidate-toolchain path.

| Item | Tested value |
|---|---|
| Compiler | `mtc 0.41.0` via `MTC_BIN` (default `$HOME/.local/opt/mtc/0.41.0/bin/mtc`) |
| Compiler version | `mtc 0.41.0` |
| Pinned compiler revision | `d5b7b743be3936a4cedad873d2afe397f7a52029` (`v0.41.0`) |
| Compiler target | `linux-x86_64` |
| Host | Linux 6.18.68-1-MANJARO x86_64, glibc 2.44 |
| C compiler | GCC 16.2.1 (`cc (GCC) 16.2.1 20260810`) |
| Runtime libraries | OpenSSL/libcrypto, zlib, zstd, brotli (system packages) |
| Memory diagnostics | Valgrind 3.25.1, `mtc test --sanitize` ASan/UBSan/LSan |
| Compiler inspection surface | `mtc inspect` unavailable in pinned 0.41.0 (legacy modes explicit); available in the locally built candidate compiler through `BOBA_CANDIDATE_MTC` / `MTC_BIN` override |

`toolchain.env` pins `MT_LANG_VERSION=0.41.0`, `MT_LANG_COMMIT=d5b7b743be3936a4cedad873d2afe397f7a52029`,
`MT_LANG_TARGET=linux-x86_64`, and exports them with `MTC_BIN`. CI checks out
`teefan/mt-lang` at that exact revision and sets `MTC_BIN` to the verified
vendored seed `vendor/bootstrap/linux-x86_64/mtc` (which reports `mtc 0.41.0`).
No global include path into a compiler checkout is required; the compiler's
standard library resolves automatically.

`scripts/check-toolchain.sh` supports both supported compiler layouts:
installed toolchains (`<root>/bin/mtc` with `<root>/std`) and vendored
bootstrap checkouts (`.../vendor/bootstrap/<platform>/mtc` with `<checkout>/std`
at an ancestor). It searches ancestor directories for `std/`, then compiles and
runs a minimal program importing `std.string` and `std.vec` to verify actual
standard-library resolution before reporting the resolved `std` root.

## Candidate toolchain path (explicit, opt-in)

The released pin in `toolchain.env` is unchanged (`mtc 0.41.0`,
`d5b7b743...`).  For coordinated development against the unreleased compiler
work branch, build the candidate from the Milk Tea checkout with its verified
seed:

```sh
cd ../MTLang
"$(tools/bootstrap.sh --print-stage0)" build projects/mtc -I . --no-cache -o tmp/mtc-inspect-candidate
```

Then select it explicitly for every Boba call.  The compiler finds its matching
standard library at the checkout ancestor `MTLang/std`; the integration test
verifies this with a compiled minimal `std.string`/`std.vec` probe and records
the binary SHA-256, commit, version, target, and resolved std root in
`tmp/compiler_inspect_evidence.json`:

```sh
cd ../BobaEngine
BOBA_CANDIDATE_MTC="$PWD/../MTLang/tmp/mtc-inspect-candidate" \
BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
python3 tools/compiler_inspect_test.py
```

The script builds the generic Boba CLI with the candidate, sets `MTC_BIN` to a
forwarding wrapper that rejects `parse` (and logs compiler subcommands), runs
live `compiler-inspect` generation on temporary copies of Lantern, Orchard and
Workshop, compares normalized metadata and byte determinism, builds/runs the
generated runners, exercises imported-field edit/removal/stale rejection/broken
source preservation, and verifies no `parse` invocation.  `toolchain.env` is
never modified by this path; legacy example projects continue to use the
released pin and `legacy-mtc-parse`.

The candidate std also provides `std.json.strict`.  Validate the staged shared
JSON backend (same fixture outputs, unchanged Boba suites, Valgrind and a
shared-backed Workshop scenario) without touching `toolchain.env`:

```sh
cd ../BobaEngine
BOBA_CANDIDATE_MTC="$PWD/../MTLang/tmp/mtc-inspect-candidate" \
BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
python3 tools/json_shared_migration_test.py
```

Evidence is written to `tmp/json_shared_migration_evidence.json`; see
`docs/json.md`.

The same candidate std provides `std.fs.durable` for durable atomic writes,
directory sync/creation and advisory locks.  Validate the staged shared
backend by overlaying `packages/dev/candidate/boba/dev/io_util.mt` and running
Boba's complete verification (including crash matrix, reader isolation,
retries, sanitizer and Valgrind memory checks) without modifying
`toolchain.env`:

```sh
BOBA_CANDIDATE_MTC="$PWD/../MTLang/tmp/mtc-inspect-candidate" \
BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
python3 tools/durable_shared_migration_test.py
```

Evidence is written to `tmp/durable_shared_migration_evidence.json`; see
`docs/durable-fs.md`.

The same candidate std provides `std.json.codec` for typed JSON encode/decode.
Validate the staged `ResolvedResource` transfer codec by overlaying
`packages/runtime/candidate/boba/runtime/typed_transfer.mt` into an isolated
workspace and running the typed transfer test normally and under sanitizers:

```sh
BOBA_CANDIDATE_MTC="$PWD/../MTLang/tmp/mtc-inspect-candidate" \
BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
python3 tools/typed_json_migration_test.py
```

Evidence is written to `tmp/typed_json_migration_evidence.json`; see
`docs/typed-json.md`.

## Observed compiler surfaces

- Pinned `mtc 0.41.0`: `mtc --help` lists commands including `check`, `build`,
  `run`, `test`, `format`, `lint`, `parse`, `lower`, `emit-c`, `debug`, `deps`,
  `lsp`, `dap`; there is no `inspect` command, and `mtc inspect PATH --format
  json` prints the usage block and exits nonzero.
- Candidate compiler from the Milk Tea `inspect` work branch: `mtc inspect
  PATH|PACKAGE --format json` (also `mtc help inspect` and `mtc help --json`)
  implements `mtc.inspect.v1`; see the Milk Tea `docs/compiler-inspect.md`
  contract.  It checks without lowering/linking/running user code and emits
  deterministic declaration/module/type/attribute/doc/range metadata.
- `mtc check --format json` emits diagnostics (`mtc.check.v1`), not declaration
  metadata/attributes/documentation.
- `mtc debug PATH` prints human-readable tokens, AST, facts, and diagnostics.
- `mtc parse PATH` prints AST text including declarations/attributes, but not
  documentation comments or source spans.  It is used only by the explicitly
  enabled `legacy-mtc-parse` fixture mode; see `compiler_integration.md`.
- `mtc test` discovers `@[test]` functions, supports `--timeout`, `--sanitize`,
  `--jobs`, `--format`, and package resolution.

## Package dependencies and lock files

Packages declare relative path dependencies in `package.toml`/`package.lock`
workflow. In `mtc 0.41.0`, `mtc deps lock` renders absolute `source_path`,
`manifest_path`, and `source_root` values into `package.lock`; a checked-in
lock file therefore points at one developer machine and `--locked` would load
that absolute path rather than an isolated checkout. Boba therefore does not
commit `package.lock` files (`package.lock` is ignored by git) and builds/tests
use relative path dependencies from `package.toml` directly. On a machine that
wants a local lock, `mtc deps lock <package>` can still be run, but it is
per-checkout. Reproducibility relies on the pinned compiler revision, relative
path manifests, and the repository revision. If a future compiler supports
portable lock paths, checked-in locks can be reintroduced.

## Compatibility matrix

| Platform | Compiler | Status | Notes |
|---|---|---|---|
| Linux x86_64 | 0.41.0 (d5b7b743) | verified | CLI, runtime/dev tests, Lantern/Orchard/Workshop runners, demo transcript, sanitizer and Valgrind checks |
| Linux x86_64 | 0.41.0 (released pin) | live inspection blocked | no `mtc inspect`; explicit `legacy-mtc-parse` / `legacy-descriptor` fixture modes documented in `compiler_integration.md` |
| Linux x86_64 | candidate (`MTLang` work branch, reports 0.41.0) | live inspection verified | `tools/compiler_inspect_test.py`; binary SHA-256/commit/std recorded in evidence; version provisional |
| Windows | any | untested | not claimed |
| wasm/browser | any | untested | not claimed |

## Build requirements

Linux x86_64, a C compiler (`cc`), Python 3, Valgrind (for
`tools/memory_check.sh`), and the pinned Milk Tea compiler or a compatible
`MTC_BIN`. The CI workflow installs `build-essential`, `libssl-dev`,
`zlib1g-dev`, `libzstd-dev`, `libbrotli-dev`, `python3`, and `valgrind`.
