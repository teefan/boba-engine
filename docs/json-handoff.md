# Milestone 2 handoff — numeric fidelity and upstream strict JSON

Date: 2026-12-21.  Status: **implemented and locally verified**; hosted CI
was not run.  This is the Boba copy of the canonical report in
`MTLang/docs/handoff-m2.md`; Boba-specific JSON/migration details are in
`docs/json.md`.

## Repository revisions

| Repository | Branch | Starting revision (Milestone 1) | Milestone 2 implementation revision |
|---|---|---|---|
| `teefan/mt-lang` | `work/mtc-inspect-boba` | `73fa2c8f5e79f84e0b0eae3ebd2d39ffc5f4e81d` | `6edc4dab83919d0e406e0f919770d00f41fdf40b` plus docs/ledger follow-up `afca4bb45649cce86b81ddc15a364fb3c3b01407` |
| `teefan/boba-engine` | `work/compiler-inspect-adapter` | `f92a58078ff98ee16a49ea522405268a35ecb17e` | `c7c6436c7e8065e9829f592ab9580079e10b650b` plus this report follow-up |

Pinned toolchain remained `mtc 0.41.0`
(`d5b7b743be3936a4cedad873d2afe397f7a52029`) in `toolchain.env`; the
candidate compiler from `MTLang` (version `0.41.0`, commit
`73fa2c8f...`, binary SHA-256
`dc72a36cd63d2105750c723659bad2e25c16831b3d1731ff20438fa021cc2da3`, std root
`MTLang/std`) was used only through the explicit candidate path.  No commits
were merged or pushed and no tags/releases were created.

## Changed files

### Milk Tea

- New `std/json/strict.mt` — native strict parser/value/renderer
  (`std.json.strict`), object hash index, stable O(n log n) key sort, limits,
  structured errors, exact int64/binary64 kinds, locale-aware decimal
  translation, checked rendering.
- New `std/c/json.mt` + `std/c/json_support.h` — minimal `localeconv` decimal
  separator helper used by `std.json.strict`.
- New `test/mt/json_strict_test.mt` — 9 focused contract tests.
- New `docs/strict-json.md` — API, ownership, precise deterministic-output
  rules, non-canonicalism note, locale/smoke instructions.
- New `tools/json_strict_locale_smoke.sh` — decimal-comma locale smoke.
- `README.md` serialization catalogue mentions `std.json.strict`.
- `tools/golden/cli.json` re-recorded for the two reviewed `std list` rows
  that now include the new module (`std-list`, `std-list-json`); no other
  golden changes.
- Existing `std/json.mt` (cJSON-backed facade) and `std/fmt.mt` were audited
  but left unchanged to preserve existing consumers and human `%g` behavior;
  `append_double_full` remains available for full-precision display/bounds.

### Boba Engine

- `packages/runtime/src/boba/runtime/json.mt` — shortest round-trip float
  formatting, signed-zero/integral-float preservation, locale-aware parse and
  render, checked render validation (non-finite/invalid UTF-8/depth), exact
  UTF-8 error locations, decoded duplicate-key rejection with O(1) hash set,
  container-depth semantics, stable O(n log n) object-key sort, partial cleanup.
- `packages/runtime/src/boba/runtime/value.mt` and
  `packages/dev/src/boba/dev/generator.mt` — full-precision float display and
  generated float-bound literals via `append_double_full`.
- `packages/runtime/tests/json_test.mt` — added strict depth/render/location,
  cleanup-loop and 4,096-key object tests (7 JSON tests total).
- New `packages/runtime/candidate/boba/runtime/json.mt` — shared-backend
  adapter delegating to `std.json.strict`, mapping neutral errors to Boba
  engine codes and preserving Boba's public JSON API/constructor names.
- New `tools/json_shared_probe/` and `tools/json_shared_migration_test.py` —
  differential fixture/suite/Valgrind/shared-Workshop end-to-end validation.
- Regenerated `examples/{lantern,orchard,workshop}/generated/adapter_manifest.json`
  and `examples/{lantern,orchard,workshop}/src/*/generated_adapter.mt`:
  only `adapter_sha256`, `implementation_fingerprint`, and
  `runner_fingerprint` changed; descriptors and `schema_fingerprint` are
  byte-identical.
- New `docs/json.md`; `docs/toolchain.md` and `README.md` document the shared
  candidate path.

## Design decisions

- **Keep released API; add a separate strict module.** `std.json`'s
  `Value` stores numbers as `double` and is used by compiler LSP/DAP/tools;
  rewriting it would change ownership/layout/behavior for existing consumers.
  `std.json.strict` is a staged native implementation with exact `int`/`float`
  kinds and explicit limits, while `std.json` remains compatible.
- **Precision.** Boba's old `%g` emission rounded `1.23456789` to `1.23457`,
  emitted integral floats as integers, and lost signed zero.  JSON rendering
  now searches `%g` precision 1..17 for the shortest representation that
  `strtod` parses back bit-identically (fallback `%.17g`), appends `.0` when
  needed to keep float kind, renders both signed zero as `-0.0`, and rejects
  non-finite values.  `append_double_full` (`%.17g`, e.g.
  `1.2345678899999999` for `1.23456789`) was evaluated as the minimal fix:
  sufficient for full-precision display/generated bounds, but too long and
  insufficient for float kind/signed zero/non-finite handling in JSON.
- **Locale independence without platform headers in Boba.** MTLang's
  `std.c.json` support header exposes `localeconv()->decimal_point`; Boba's
  pinned std lacks that new header, so Boba discovers the active decimal
  separator by formatting `1.5` with libc precision 1.  Both parse and render
  translate between locale decimal point and JSON `.`; verified under
  `de_DE.utf8`/`fr_FR.utf8` comma locales.
- **Strict validation/limits and cleanup.** Duplicate keys are checked after
  escape decoding with a hash set (no quadratic scan); UTF-8 is validated with
  first-invalid-sequence line/column; surrogate pairs/NUL/escapes/trailing
  input/leading zero/overflow are handled; depth is enforced per container
  (including empty containers); item caps apply per array/object; partial
  trees release on every failure.  Boba's engine codes
  (`BOBA_JSON_SYNTAX`, `BOBA_DUPLICATE_KEY`, `BOBA_LIMIT`, `BOBA_QUOTA`,
  `BOBA_JSON_NUMBER`) stay at the Boba boundary; `std.json.strict` uses neutral
  `ErrorKind` + line/column/offset.
- **Deterministic rendering spec.** Compact/pretty formatting, bytewise UTF-8
  key sort, array order preservation, escape rules, exact integer digits,
  shortest round-trip float rules, signed zero and non-finite rejection are
  specified in `MTLang/docs/strict-json.md`; documented as this module's
  contract, not a claim of RFC 8785/JCS canonical JSON conformance.
- **Staged migration due to toolchain pin.** The shared adapter cannot be the
  default implementation under released 0.41.0 because that std lacks
  `std.json.strict`.  Boba keeps the fixed compatibility backend for the pin
  and adds the validated adapter outside `packages/runtime/src` for the
  candidate toolchain.  Retiring the duplicate backend is deferred until a
  compatible release is selected; `toolchain.env` was not modified.

## Audit of existing emitted bytes / hashes / snapshots / journals

- All 44 tracked Boba `.json` fixtures were scanned: none contain JSON
  floating-point numbers; only integers/booleans/null/strings (version-like
  decimals are inside strings).  Descriptor bytes and schema fingerprints are
  unchanged.
- Generated adapter/manifest hashes changed because the implementation
  fingerprint hashes runtime source bytes; descriptors did not change.  The
  three generated examples were regenerated with the pinned compiler.
- World snapshot JSON includes transform doubles.  Old `%g` could emit
  `1.0` as `1`, `-0.0` as `-0`, and round `1.23456789`; new output preserves
  round-trip floats (`1.0`, `-0.0`, `1.23456789`).  Older snapshots remain
  readable because `snapshot_parse_transform` uses `as_float()` accepting both
  number kinds.  Floating schema fields require float kind, so the old lossy
  output could fail its own round-trip; the new `.0` marker fixes it.
- No tracked resource/journal/state fixture contains floating fields, so
  their bytes are unchanged.  Newly created journals/states/reports/snapshots
  containing floats intentionally change bytes and recompute fingerprints.

## Reproducible commands

```sh
# Milk Tea
cd /path/to/MTLang
build/stage2/mtc test test/mt/json_strict_test.mt -I . --timeout 120
build/stage2/mtc test test/mt/json_strict_test.mt -I . --timeout 120 --sanitize
tools/json_strict_locale_smoke.sh build/stage2/mtc
tools/bootstrap.sh --fast
build/stage2/mtc test test/mt -I . --timeout 120 --jobs 4
tools/mtc-tools conformance --self build/stage2/mtc
tools/mtc-tools strict_types_census --self build/stage2/mtc --fail-on-warning -q --jobs 4
tools/mtc-tools golden_cli --expect tools/golden/cli.json --self build/stage2/mtc -q
tools/mtc-tools golden_diag check std examples --expect tools/golden/diag.json --self build/stage2/mtc -q
tools/mtc-tools golden_lint --self build/stage2/mtc --expect tools/golden/lint.json -q
tools/mtc-tools golden_format --self build/stage2/mtc --expect tools/golden/format.json -q
tools/format_lint.sh --check
tools/mtc-tools refactor_guard --check --strict --ratchet
tools/mtc-tools split_build --self build/stage2/mtc --jobs 4

# Boba pinned verification (released 0.41.0)
cd /path/to/BobaEngine
env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh

# Boba shared-backend validation against the candidate compiler
BOBA_CANDIDATE_MTC=/path/to/MTLang/tmp/mtc-inspect-candidate \
BOBA_CANDIDATE_COMMIT="$(git -C /path/to/MTLang rev-parse HEAD)" \
python3 tools/json_shared_migration_test.py
```

## Test counts and checks (local evidence)

- Milk Tea: focused strict JSON 9/9 (normal and `--sanitize`); locale smoke
  4/4 decimal-comma locales (de_DE/fr_FR utf8 aliases); bootstrap fixed point
  `stage2.c == stage3.c`; full `test/mt` **246 files / 0 failed**; conformance
  **87/87**; strict-types census **0 warnings**; golden CLI **285/285**
  differ=0 (two reviewed `std list` rows re-recorded), golden diag/lint/format
  differ=0; `format_lint.sh --check` **996 files clean**; `refactor_guard
  --check --strict --ratchet` ok; `split_build` full ok; watch soak 100 ok;
  docs smoke `self=ok`; shell syntax ok.
- Boba pinned `./tools/verify.sh`: **verification OK**; runtime 8 test files /
  0 failed, dev 6 / 0, cross-package 1 / 0, examples 1 file each / 0;
  sanitizer sweeps 0 failed; runtime Valgrind all heap blocks freed / 0 errors;
  all M3.5–M4.3 case suites and demo transcript passed.
- Boba shared candidate backend (`tools/json_shared_migration_test.py`):
  **44/44** tracked JSON files byte-identical parse/render, **4/4** valid edge
  fixtures, **14/14** error fixtures identical code/location/output; unchanged
  suites under shared backend: runtime 42, dev 17, cross-package 1, lantern 2,
  orchard 2, workshop 5; Valgrind all heap blocks freed / 0 errors; shared-CLI
  Workshop generation/runner build and `scenario.workshop_baseline` passed.
  Evidence: `tmp/json_shared_migration_evidence.json`.
- Failures during development were fixed before final runs (e.g. merge-sort
  index bug caught by render comparisons, enum-alias re-export issue handled
  with a compatibility enum in the candidate adapter, and Boba locale header
  availability replaced by libc format probing).  No current local failure.

## Skipped checks / limits

- Hosted CI was not run: pushing the Boba adapter commit/configuring
  `BOBA_INSPECT_SHA` remains with the maintainer; no hosted result is claimed.
- Windows/wasm targets were not executed for the new strict module; locale
  smoke covers Linux decimal-comma locales only.  No vendor RFC 8785/JCS
  conformance suite is claimed.
- The shared backend is validated through the candidate overlay, not switched
  in the default pinned checkout, because `0.41.0` lacks `std.json.strict`.

## Before / after example

Boba round-trip input:

```json
[1.23456789,1.0,-0.0,9007199254740993]
```

Before (`append_double` `%g` in `render_value`): output was
`[1.23457,1,-0,9007199254740993]`; `1.0` re-parsed as `int`, `-0.0` lost its
sign bit/float kind, and `1.23456789` changed value.

After: output is
`[1.23456789,1.0,-0.0,9007199254740993]`; re-parsing keeps float kind for
`1.23456789`/`1.0`/`-0.0`, preserves the sign bit (`0x8000000000000000`), and
keeps `9007199254740993` as exact int64.  Non-finite values now fail with
`BOBA_JSON_NUMBER` instead of emitting invalid JSON.

In Milk Tea, the analogous new path is `std.json.strict` (exact int64 includes
`9223372036854775807`/`-9223372036854775808`, `9007199254740993`, duplicate
decoded key/UTF-8/surrogate/NUL/limit tests pass; previous `std.json` could
only expose numbers as `double` through cJSON).

## Workaround status and remaining work

- Removed workarounds: Boba's six-significant-digit `append_double` JSON
  emission, linear duplicate-key rescan, quadratic object-key insertion sort,
  1:1 UTF-8 error placement and silent non-finite emission.
- Remaining workaround: Boba's compatibility `json.mt` remains until a
  compiler release includes `std.json.strict` and the maintainer updates the
  pin; the candidate adapter and migration script are ready to switch.
- Next program milestones: Milestone 3 (upstream filesystem durability and
  locking), Milestone 4 (typed serialization), Milestone 5 (measurements and
  final handoff).
