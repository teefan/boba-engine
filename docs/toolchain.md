# Toolchain compatibility

Recorded on 2026-12-20.

| Item | Tested value |
|---|---|
| Compiler binary | `/home/teefan/.local/opt/mtc/0.39.1/bin/mtc` (also `/home/teefan/.local/bin/mtc`) |
| Compiler version | `mtc 0.39.1` |
| Pinned compiler revision | `41d1498b3d67706bd47a5cc1692d0d108e7727cd` (`v0.39.1`) |
| Compiler target | `linux-x86_64` |
| Host | Linux 6.18.68-1-MANJARO x86_64, glibc 2.44 |
| C compiler | `/usr/bin/gcc` — `cc (GCC) 16.2.1 20260810` |
| Runtime libraries | OpenSSL/libcrypto, zlib, zstd, brotli (system packages) |
| Compiler inspection surface | `mtc inspect` unavailable in 0.39.1; checked-in descriptor fallback active |

`toolchain.env` pins `MT_LANG_VERSION=0.39.1` and the release commit
`41d1498b3d67706bd47a5cc1692d0d108e7727cd`. CI checks out `teefan/mt-lang`
at that exact revision and sets `MTC_BIN` to the verified vendored seed
`vendor/bootstrap/linux-x86_64/mtc` (which reports `mtc 0.39.1`).

## Observed compiler surfaces

- `mtc --help` lists commands including `check`, `build`, `run`, `test`,
  `format`, `lint`, `parse`, `lower`, `emit-c`, `debug`, `deps`, `lsp`, `dap`.
  There is no `inspect` command.
- `mtc inspect examples/lantern/src/lantern/schema.mt --format json` does not
  produce machine-readable metadata; the compiler prints its usage block and
  exits nonzero.
- `mtc check --format json` exists and emits a diagnostics document with
  `"schema": "mtc.check.v1"` (`version`, `ok`, `files`, `summary`,
  `diagnostics`). It does not emit declaration types, attributes,
  documentation, or source spans for valid declarations.
- `mtc debug PATH` prints human-readable tokens, AST, parse errors, facts, and
  diagnostics. It includes attribute applications and line/column data for
  inspection during compiler development, but it is not a stable versioned
  wire format and is not parsed by Boba.
- `mtc test` discovers `@[test]` functions, reports TAP-like text/JUnit, and
  supports `--locked`, `--timeout`, `--sanitize`, and `--jobs`.

## Compatibility matrix

| Platform | Compiler | Status | Notes |
|---|---|---|---|
| Linux x86_64 | 0.39.1 (41d1498b) | verified | CLI, runtime/dev tests, Lantern and Orchard runners, demo transcript |
| Linux x86_64 | 0.39.1 | P0 live inspection blocked | no `mtc inspect`; descriptor fallback documented in `compiler_integration.md` |
| Windows | any | untested | not claimed |
| wasm/browser | any | untested | not claimed |

Package dependency resolution uses path dependencies and checked-in
`package.lock` files; no include path into a compiler checkout is required.
The compiler's standard library (`std.*`) is resolved automatically by the
pinned `mtc` binary.
