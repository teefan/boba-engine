# Toolchain compatibility

Updated on 2026-12-21 for the 0.41.0 pin (initial record 2026-12-20 for M3.5).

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
| Compiler inspection surface | `mtc inspect` unavailable in 0.41.0; explicit legacy fixture modes active and reported blocked |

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

## Observed compiler surfaces

- `mtc --help` lists commands including `check`, `build`, `run`, `test`,
  `format`, `lint`, `parse`, `lower`, `emit-c`, `debug`, `deps`, `lsp`, `dap`.
  There is no `inspect` command.
- `mtc inspect PATH --format json` prints the usage block and exits nonzero.
- `mtc check --format json` emits diagnostics (`mtc.check.v1`), not declaration
  metadata/attributes/documentation.
- `mtc debug PATH` prints human-readable tokens, AST, facts, and diagnostics.
- `mtc parse PATH` prints AST text including declarations/attributes, but not
  documentation comments or source spans. It is used only by the explicitly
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
| Linux x86_64 | 0.41.0 | live inspection blocked | no `mtc inspect`; explicit `legacy-mtc-parse` / `legacy-descriptor` fixture modes documented in `compiler_integration.md` |
| Windows | any | untested | not claimed |
| wasm/browser | any | untested | not claimed |

## Build requirements

Linux x86_64, a C compiler (`cc`), Python 3, Valgrind (for
`tools/memory_check.sh`), and the pinned Milk Tea compiler or a compatible
`MTC_BIN`. The CI workflow installs `build-essential`, `libssl-dev`,
`zlib1g-dev`, `libzstd-dev`, `libbrotli-dev`, `python3`, and `valgrind`.
