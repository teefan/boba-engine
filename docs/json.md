# Strict JSON contract and shared-backend migration (Milestone 2)

Boba's runtime JSON value/parser/renderer lives at
`packages/runtime/src/boba/runtime/json.mt`.  Milestone 2 fixed numeric
fidelity and strictness in that implementation and added the shared Milk Tea
backend (`std.json.strict`) plus a validated candidate-toolchain adapter.

## Numeric fidelity fix

Before this change `render_value` emitted numbers with
`std.fmt.append_double` (`%g`, six significant digits).  Observed failures:

- `1.23456789` rendered as `1.23457` and round-tripped as a different value.
- Integral float `1.0` rendered as `1`, re-parsing as `JsonKind.int_` and
  losing the required float kind; `-0.0` rendered as `-0` (integer zero).
- `NaN`/infinity rendered as non-JSON text.

Now:

- finite floats render as the shortest `%g` decimal (precision searched 1..17)
  that `strtod` parses back bit-identically, with a defensive `%.17g` fallback;
  integral floats retain `.0` (or exponent), and signed zero renders `-0.0`;
- `render_json_checked` / `render_json_pretty_checked` reject non-finite values
  with `BOBA_JSON_NUMBER`, invalid UTF-8 strings/keys with `BOBA_JSON_SYNTAX`,
  and nesting above the render depth limit with `BOBA_LIMIT`; the infallible
  wrappers abort explicitly rather than emit invalid JSON;
- both parse and render translate between JSON's mandatory `.` and the process
  locale's decimal separator (discovered via libc's own `1.5` formatting; no
  platform-specific locale structs).  Verified under `de_DE.utf8` and
  `fr_FR.utf8` with comma decimal separators.

`append_double_full` was evaluated as a minimal fix: `%.17g` produces
`1.2345678899999999` for `1.23456789` (round-trips, unlike `%g`), so it is
used for live field display in `packages/runtime/src/boba/runtime/value.mt` and
generated float-bound checks in `packages/dev/src/boba/dev/generator.mt`.  It
is not sufficient for the JSON renderer by itself because it emits 17 digits
instead of the shortest round-tripping decimal, does not preserve integral
float kind/signed zero, and does not handle non-finite values.

## Strictness and error behavior (engine codes unchanged)

- Exact signed 64-bit integer parsing including `-9223372036854775808`, with
  overflow/underflow rejected as `BOBA_JSON_SYNTAX` at the token start;
  `9007199254740993` survives exactly.  Sets/maps retain `long` values.
- Duplicate keys are rejected after full escape decoding (including
  `{"a":1,"\u0061":2}` -> `BOBA_DUPLICATE_KEY` at the second key's opening
  quote); object duplicate detection uses a hash set (O(1) average) instead of
  the prior linear scan.
- Invalid UTF-8 is rejected with the line/column of the first invalid
  sequence; surrogate pairs decode, lone high/low surrogates fail, raw control
  bytes fail, `\u0000` decodes to an embedded NUL and renders as `\u0000`;
  unknown/incomplete/invalid escapes and trailing content fail.
- Depth is checked on container nesting (including empty containers), item
  budgets apply per array/object (`MAX_JSON_ITEMS=65536`), and document bytes
  are bounded by `MAX_JSON_BYTES` (32 MiB, `BOBA_QUOTA`).
- Rendering sorts object keys by UTF-8 bytes with a stable O(n log n) merge
  sort (replacing quadratic index insertion sort), preserves array order, and
  rejects invalid UTF-8 strings instead of emitting invalid JSON.
- Partial parse trees are released on every failure (tested with repeated
  truncated documents; Valgrind reports all heap blocks freed).

## Audit of affected bytes, hashes, snapshots and journals

- All 44 tracked JSON files (descriptors, manifests, scenes, resources,
  scenarios, project/schema files) were checked: none contain JSON floating
  point numbers (version-like strings and hashes are inside strings).
  Descriptor bytes and `schema_fingerprint` values are unchanged.
- Generated adapter/manifest files record `implementation_fingerprint`, which
  hashes runtime source bytes, so changing `json.mt`/`value.mt` intentionally
  updates adapter/manifest hashes and runner fingerprints.  All three example
  projects were regenerated with the pinned compiler; only those hashes and
  `adapter_sha256` changed (descriptors unchanged).
- World snapshots serialize node transforms (`x`, `y`, `rotation`, `scale_x`,
  `scale_y`) as JSON numbers.  Old output used `%g` (for example `1.0` -> `1`,
  `-0.0` -> `-0`, `1.23456789` -> `1.23457`); new output is the round-trip
  form (`1.0`, `-0.0`, `1.23456789`).  Older snapshots remain readable because
  `snapshot_parse_transform` accepts either integer or float number kinds via
  `as_float()` and converts to `double`.
- Component/resource floating fields require a JSON float kind during schema
  decode.  Old lossy output could turn integral floats into integers and make
  such documents fail their own round-trip; the new `.0` marker fixes that.
  No tracked resource/journal/state fixture contains floating fields, so their
  committed bytes and fingerprints are unchanged.  Newly written journals,
  state, reports and resource snapshots containing float-bearing documents
  will legitimately differ from historical bytes and compute fingerprints from
  the new deterministic bytes.

## Shared implementation and candidate migration

Milk Tea now provides `std.json.strict` (`MTLang/std/json/strict.mt`,
documented in `MTLang/docs/strict-json.md`) with exact int64/float kinds,
decoded duplicate-key rejection, UTF-8/surrogate validation, configurable
size/depth/item limits, structured errors with offsets, O(1) object indexing,
O(n log n) key sorting, deterministic rendering, locale-independent numbers and
failure cleanup.

The released pinned compiler `0.41.0` does not ship `std.json.strict`, so
`packages/runtime/src/boba/runtime/json.mt` remains the compatibility backend
for the documented pin.  The staged replacement is
`packages/runtime/candidate/boba/runtime/json.mt`: it aliases the shared value
types, delegates parse/render to `std.json.strict`, and maps neutral error
kinds to Boba's existing engine codes.  `enum JsonKind` values remain exposed
for `json.JsonKind.*` comparisons/matches; the `.kind` field's backing enum
type comes from the shared module.

Validate the candidate backend with:

```sh
BOBA_CANDIDATE_MTC=/path/to/MTLang/tmp/mtc-inspect-candidate \
BOBA_CANDIDATE_COMMIT="$(git -C /path/to/MTLang rev-parse HEAD)" \
python3 tools/json_shared_migration_test.py
```

The script records evidence in `tmp/json_shared_migration_evidence.json` and
proved locally:

- 44/44 tracked JSON files parse/render byte-identically under the pinned
  compatibility backend and the shared candidate backend;
- 4 valid edge fixtures (floats/integers/Unicode/NUL/keys) and 14 error
  fixtures (decoded duplicates, overflow, non-finite, bad escapes/surrogates,
  trailing/leading syntax, depth, multiline location) matched code/line/column
  and output;
- unchanged Boba test suites passed under the shared backend:
  runtime 42, dev 17, cross-package 1, lantern 2, orchard 2, workshop 5;
- Valgrind on the shared-backed runtime probe reported all heap blocks freed,
  0 errors;
- a shared-backed generically built CLI generated Workshop and ran
  `scenario.workshop_baseline` through the built runner successfully.

Intentional differences while both backends coexist: internal C/error message
text may differ (engine codes and tested locations match), `std.json.strict`
exposes neutral `ErrorKind`/`offset`/custom `Limits`, and the shared candidate
value includes an object hash index.  The compatibility backend can be retired
once a compatible compiler release containing `std.json.strict` is selected by
the maintainer; until then preserving the released pin keeps both paths
available without changing `toolchain.env`.

## Commands

```sh
# Pinned Boba verification (released mtc 0.41.0)
env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh

# Candidate shared-backend validation
BOBA_CANDIDATE_MTC=/path/to/MTLang/tmp/mtc-inspect-candidate \
BOBA_CANDIDATE_COMMIT="$(git -C /path/to/MTLang rev-parse HEAD)" \
python3 tools/json_shared_migration_test.py
```

Pinned verification after regeneration: `verification OK`, runtime 8 test
files / 0 failed, dev 6 / 0, cross-package 1 / 0, examples 1/1/1 files / 0
each, sanitizer runs 0 failed, Valgrind all heap blocks freed, all M3.5–M4.3
case suites and demo transcript passed.
