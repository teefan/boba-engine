# Milestone 4 handoff — typed JSON transfer in Boba

Date: 2026-12-21.  Status: **staged and locally verified**; hosted CI was not
run.

## Repository revisions

| Repository | Branch | Starting revision (Milestone 3) | Milestone 4 implementation revision |
|---|---|---|---|
| `teefan/mt-lang` | `work/mtc-inspect-boba` | `ea84670d962261bf950a99be1bd5108561330be2` | `3fbc16641a7ffd121a37570ff0f9ce9aad5c27bf` plus handoff/ledger follow-up |
| `teefan/boba-engine` | `work/compiler-inspect-adapter` | `79ecae46dc2dc66f4b34c5f01c9ee48be241db11` | `f480f3e464f73c2faddd4774f79fda3a0a9b42e5` plus this handoff follow-up |

The released pin in `toolchain.env` (`mtc 0.41.0`,
`d5b7b743be3936a4cedad873d2afe397f7a52029`) is unchanged.  No
tags/releases/merges/pushes were performed.  `boba-engine.md` remains the
pre-existing untracked file and was not touched.

## Changed files

- New `packages/runtime/candidate/boba/runtime/typed_transfer.mt` — staged
  `resolved_resource_codec()` for Boba's `ResolvedResource` transfer type
  (nested `ResolvedResourceField`/`ResourceProvenanceLayer`, owned strings,
  vectors, booleans) plus a Boba-owned custom codec for `FieldValue` that keeps
  Boba's existing JSON wire shape: booleans/integers/floats/strings and
  `{"$asset":"..."}` references.  The builder releases temporary codecs/specs
  and returns a retained top-level codec; decoded values release recursively
  through the codec.
- New `tools/typed_json_transfer_test.mt` — 3 `@[test]` cases: exact
  deterministic `ResolvedResource` round-trip/re-encode and input-release
  ownership, nested error paths/partial cleanup, and `FieldValue` wire/error
  handling including non-finite rejection.
- New `tools/typed_json_migration_test.py` — copies the checkout to a
  temporary workspace, overlays the candidate module into
  `packages/runtime/src/boba/runtime/typed_transfer.mt`, runs the transfer test
  normally and under `--sanitize`, checks the module, and writes
  `tmp/typed_json_migration_evidence.json`.
- New `docs/typed-json.md`; updated `README.md` and `docs/toolchain.md` with
  the explicit candidate command, wire/ownership contract and compatibility
  notes.

## Design decisions

- **One real Boba data-transfer type.** `ResolvedResource` was chosen because
  it crosses a real Boba runtime boundary and exercises nested structs, owned
  strings, collections, primitives and a Boba semantic value type
  (`FieldValue`).  The neutral fixture and all policy/error/cleanup coverage
  live in Milk Tea's `test/mt/json_codec_test.mt`.
- **Boba wire semantics stay Boba-owned.** The custom `FieldValue` codec maps
  JSON booleans/integers/floats/strings and `$asset` reference objects exactly
  as Boba's existing resource/scene field-value wire contract does; enum kind
  is an integer.  The dispatcher reports Boba-neutral paths/kinds; converting
  them to higher-level Boba errors remains caller policy.
- **Save/migration policy untouched.** Gameplay save versions, migrations,
  journal/recovery decisions and resource policy stay in Boba.  Milestone 4
  only adds a typed transfer codec; no save format files were changed.
- **Staged compatibility.** Default modules do not import the candidate file
  or `std.json.codec`, so released 0.41.0 remains the working default.  The
  maintainer can promote the codec once a compatible compiler release ships
  `std.json.codec`; `toolchain.env` was not changed.
- **Cleanup and ownership.** Candidate tests prove decoded text survives
  releasing the parsed input, partial nested failures leave no leaked
  strings/vectors under ASan/LSan, and `codec.release_value` releases all
  nested owned data.  The neutral tests also cover the compiler reflection
  limitation (`when T == named/generic type`) with no language changes.

## Reproducible commands

```sh
cd /path/to/BobaEngine
BOBA_CANDIDATE_MTC="$PWD/../MTLang/tmp/mtc-inspect-candidate" \
BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
python3 tools/typed_json_migration_test.py

# Pinned released-toolchain verification (unchanged compatibility path)
env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh

# Milk Tea neutral fixture/API
cd ../MTLang
build/stage2/mtc test test/mt/json_codec_test.mt -I . --timeout 120
build/stage2/mtc test test/mt/json_codec_test.mt -I . --timeout 120 --sanitize
```

## Verification results (local)

- `tools/typed_json_migration_test.py` with candidate compiler SHA-256
  `dc72a36cd63d2105750c723659bad2e25c16831b3d1731ff20438fa021cc2da3` (reports
  `0.41.0`, resolved std root `MTLang/std`, candidate commit
  `3fbc16641a7ffd121a37570ff0f9ce9aad5c27bf`): **verification OK**,
  `boba.runtime.typed_transfer` checks clean, **3/3 normal and 3/3
  `--sanitize`** cases; evidence `tmp/typed_json_migration_evidence.json`
  (Boba head `f480f3e4...`).
- Pinned `env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh`: **verification
  OK** (runtime 8 / dev 6 / cross-package 1 / example 1 each / 1 each test
  files, 0 failed; sanitizer sweeps and Valgrind memory check clean; all
  M3.5–M4.3 case suites and demo transcript passed).
- No current local failures.  Hosted CI was not run; no hosted evidence.
- An ad hoc direct `-Werror` build of a codec probe hit pre-existing
  scalar-initializer warnings in `MTLang/std/json/strict.mt` (Milestone 2
  code); the repository `strict_c` compiler self-build gate passes and
  Milestone 4 did not modify strict JSON.  Windows/WASM were not exercised;
  enum raw conversion assumes little-endian storage matching all supported
  targets.

## Before / after example

Before, transferring a decoded `ResolvedResource` meant hand-building
`JsonValue` objects/arrays and manually mirroring `FieldValue` cases and
cleanup; there was no shared typed decode path, error path or policy layer.
After, the staged Boba codec gives deterministic typed transfer:

```mt
var codec = typed.resolved_resource_codec() else as failure:
    return failure
defer: codec.release()

var resource = codec.decode_text(text) else as failure:
    # e.g. kind=type_mismatch, path="$.fields[0].layers[0].value"
    return failure
defer: codec.release_value(ref_of(resource))
var rendered = codec.encode_text(const_ptr_of(resource)) else as failure:
    return failure
```

`FieldValue` cases retain Boba's JSON wire shape (`true`, `3`, `2.5`,
`"hard"`, `{"$asset":"recipe:bread"}`); `ResolvedResource` keys are rendered
deterministically by `std.json.strict`.

## Workaround status and remaining work

- No workaround was removed in Boba; the candidate module is intentionally
  staged because released 0.41.0 lacks `std.json.codec`.  Default metadata,
  JSON, durable and gameplay paths remain on the supported pin.
- Remaining program milestone: Milestone 5 (same-machine baseline vs candidate
  measurements, regression investigation, deterministic checks and final
  handoff).  Hosted CI remains for the maintainer to enable.
