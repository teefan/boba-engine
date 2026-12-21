# Compiler integration (live `mtc.inspect.v1` + explicit legacy modes)

Updated on 2026-12-21 for the local candidate compiler checkout.  The released
pin in `toolchain.env` remains **Milk Tea 0.41.0**
(`d5b7b743be3936a4cedad873d2afe397f7a52029`), which has no `mtc inspect`
command; its compatibility story is unchanged and its legacy metadata modes
remain available.  A locally built candidate from the `mt-lang` work branch adds
`mtc inspect PATH|PACKAGE --format json`; the integration accepts that live
surface through `metadata_source: "compiler-inspect"`.

## Result

- **Live compiler inspection:** supported in the candidate compiler.  Boba's
  `packages/dev/src/boba/dev/compiler_reader.mt` executes
  `mtc inspect <analysis_entry> --format json` through `MTC_BIN` and converts
  `mtc.inspect.v1` modules/declarations into `boba.descriptor.v1`.
- **Released pinned compiler:** still has no `mtc inspect`.  Examples continue
  to use explicit `legacy-mtc-parse`; `legacy-descriptor` remains for minimal
  fixtures.  No project silently falls back: a project configured with
  `compiler-inspect` fails with `BOBA_COMPILER_INSPECT_UNAVAILABLE` (or the
  compiler's structured diagnostic text) when the selected compiler cannot
  produce a valid v1 document.
- **Why the v1 wire shape changed:** the previously proposed v1 reader in this
  file expected a top-level `components` array (a Boba-shaped mock fixture).
  No released compiler ever shipped that producer.  The frozen v1 contract now
  uses the neutral compiler shape `schema`, `compiler`, `root_module`, `root`,
  `external_modules`, and sorted `modules` with `declarations`, structured
  types, validated typed attribute arguments, documentation, and source ranges.
  The old mock-only shape is rejected (`BOBA_COMPILER_SCHEMA`; the error notes
  the required top-level `modules` array), and all mock fixtures/tests were
  updated.  The compiler contract is documented in the Milk Tea repository at
  `docs/compiler-inspect.md` with its checked example at
  `test/inspect/example.mt` / `test/inspect/example.inspect.json`.

## Explicit metadata modes

Every `boba.project.json` must declare `metadata_source`:

| Mode | Behavior |
|---|---|
| `compiler-inspect` | Runs `mtc inspect <analysis_entry> --format json`, requires `schema == "mtc.inspect.v1"` and the validated top-level `modules` shape, converts component/resource structs and `boba_action` functions into `boba.descriptor.v1`, and rejects stale or mismatched descriptors (`BOBA_STALE_DESCRIPTOR`).  If the compiler lacks `inspect`, exits nonzero, or emits malformed metadata, project load fails visibly; there is **no silent fallback** and no `mtc parse` call. |
| `legacy-mtc-parse` | Explicit fixture compatibility mode for the pinned 0.41.0 compiler.  Runs the real `mtc parse` command and recursively scans local imports; emits metadata with documentation comments and precise source positions unavailable (zero spans).  Reported as `inspection_blocked: true`, `legacy_fixture_mode: true`. |
| `legacy-descriptor` | Explicit checked-in descriptor fixture mode for minimal tests.  Requires the `fallback-descriptor` descriptor and reports blocked/legacy status. |

Discovery (`project.summary`, `project.check`) reports the active mode,
legacy-fixture flag, inspection-blocked flag, analysis entry/SHA-256, and
descriptor path/SHA-256.  `project.check` reports `live_compiler_integration:
true` only for `compiler-inspect`.

## Adapter mapping (`mtc.inspect.v1` → `boba.descriptor.v1`)

The adapter is isolated in `compiler_reader.mt`; Boba attribute names and
policy never enter the compiler.

- **Modules:** every module in `modules` is scanned in compiler order (sorted
  by module name).  Declarations in each module preserve compiler source order.
  Module `path` is relative to the package/project root (no absolute paths).
- **Components/resources:** a `struct` (or `union`) declaration carrying
  `boba_component` maps to a descriptor component; one carrying `boba_resource`
  maps to a resource type.  A struct carrying both is rejected
  (`BOBA_ATTRIBUTE_ARGUMENT`).  Structs with neither are ignored.
- **Fields:** each field maps to `name`, stable `id` and metadata from
  `boba_field`, `boba_range`, `boba_editable`, `boba_default_int/bool/text`,
  `boba_persistent/transient/sensitive`, and `boba_resource_ref`
  (`kind: reference` + `reference_type`).  Structured compiler types are mapped
  only when they correspond to a supported Boba field kind (primitive
  `int`/`bool`/`float`/`double`, `str`, `std.string.String`, or a named type
  that the descriptor validator rejects explicitly if unsupported).
- **Actions:** a `function` carrying `boba_action` maps to a descriptor action
  with `id`, `label`, `description` from the validated attribute arguments.
- **Source metadata and docs:** compiler `range.start/end` map to descriptor
  `source.{path,line,column,end_line,end_column}`; compiler `doc` maps to
  `source.doc`.  This fixes the legacy `mtc parse` limitation (zero spans and no
  documentation comments).
- **Provenance:** the descriptor records `compiler.{version,commit,target}`
  from the compiler document plus `inspection: "compiler-inspect"`.  Generated
  adapter/manifest hashes and runner fingerprint are recomputed from that
  provenance; normalized business metadata matches the legacy descriptor while
  source spans/docs/provenance/hashes intentionally differ.
- **Validation and rejection:** unsupported schema versions/majors
  (`BOBA_COMPILER_SCHEMA_UNSUPPORTED`), old mock-only `components` shape
  (`BOBA_COMPILER_SCHEMA`), duplicate module names, malformed module/import/
  declaration/attribute/range metadata, duplicate attribute argument names,
  unsupported declaration kinds/field type kinds, duplicate component/field/
  action IDs (`BOBA_SCHEMA_DUPLICATE`), duplicate binding names, wrong
  attribute argument types (`BOBA_ATTRIBUTE_ARGUMENT`), invalid ranges,
  incompatible defaults, and stable-ID changes without migration
  (`BOBA_STABLE_ID_CHANGED`) all fail with actionable diagnostics.

## Candidate toolchain path (released pin preserved)

`toolchain.env` keeps the released `mtc 0.41.0` pin.  For coordinated testing
with the candidate compiler:

1. Build a candidate compiler from the Milk Tea work branch using its verified
   bootstrap seed:
   ```sh
   cd ../MTLang
   "$(tools/bootstrap.sh --print-stage0)" build projects/mtc -I . --no-cache -o tmp/mtc-inspect-candidate
   ```
   The binary's matching standard library is the ancestor `std/` directory of
   the checkout (`MTLang/std`); the integration test verifies it by compiling
   and running a minimal `std.string`/`std.vec` probe with the candidate before
   any Boba generation.
2. Select the candidate explicitly for every Boba compiler call via `MTC_BIN`
   (or pass it to the integration script, which also builds the generic CLI
   with the candidate and sets `MT_LANG_COMMIT` for recorded identity):
   ```sh
   BOBA_CANDIDATE_MTC=/absolute/path/to/MTLang/tmp/mtc-inspect-candidate \
   BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \
   python3 tools/compiler_inspect_test.py
   ```
   The evidence file (`tmp/compiler_inspect_evidence.json`) records the
   candidate binary SHA-256, commit, version, target, resolved `std` root, Boba
   HEAD, and example schema/legacy descriptor hashes.  The test uses a
   forwarding wrapper that rejects `parse`, proving live generation/building
   never invokes the legacy AST-text path.
3. The candidate reports `mtc 0.41.0` during this coordinated development
   window (version numbers are provisional until the maintainer cuts a
   release).  Once a compatible release exists, update `toolchain.env` to its
   tag/commit and refresh the seed; no Boba public interface changes are
   required.

## Verification evidence (local, 2026-12-21)

- `python3 tools/compiler_inspect_test.py --candidate-bin /.../MTLang/tmp/mtc-dev --candidate-commit 6e424a4b...`
  passed: Lantern, Orchard, and Workshop live inspection produced descriptors
  whose normalized business metadata equals the legacy descriptor, with nonzero
  source ranges and documentation; clean vs incremental generation byte-equal;
  generated adapters compiled with the candidate and ran baseline scenarios
  (`scenario.baseline`, `scenario.orchard_baseline`,
  `scenario.workshop_baseline`); imported-module field/attribute edit caused
  stale rejection then updated regeneration; removed attribute disappeared from
  metadata; broken source preserved prior good artifacts; wrapper log contained
  `inspect` and no `parse`.
- Normal pinned Boba verification (`./tools/verify.sh`) remains green with the
  released `mtc 0.41.0` and legacy example modes; see the milestone handoff for
  exact counts.
- Remote/hosted CI is not enabled for the candidate Boba adapter yet: the
  adapter commit has not been pushed (repository policy), so no hosted run is
  claimed.

## Legacy `mtc parse` limitations (unchanged)

- `legacy-mtc-parse` parses compiler AST text, not a versioned machine format;
  documentation comments and real source positions are unavailable and zero
  spans are emitted.
- `compiler-inspect` also discovers `@[boba_resource(...)]` structs and
  `@[boba_resource_ref(type_id = "...")]` fields through the neutral compiler
  attributes; `legacy-mtc-parse` retains its existing fixture-mode discovery.
- Live inspection validates attribute arguments/types and source ranges in the
  compiler itself (documented in Milk Tea's `docs/compiler-inspect.md`).

## Provenance and staleness

Generated artifacts carry full provenance:

- Descriptor: `compiler.{version,commit,target,inspection}`, project ID,
  generator version, component/field IDs and metadata, source paths/ranges/doc.
- Adapter source: generated schema/implementation/runner fingerprints,
  metadata source, analysis entry/SHA-256, descriptor SHA-256, compiler
  version/commit/target, generator version.
- Manifest: all of the above plus dependencies fingerprint, adapter SHA-256,
  schema/implementation/runner fingerprints.

`boba` project loading rejects a descriptor that does not match the current
authoritative source in non-legacy-descriptor modes (`BOBA_STALE_DESCRIPTOR`).
Clean and incremental live generation are byte-identical for identical inputs;
previous descriptors are consulted only for explicit stable-ID/kind
compatibility diagnostics.  Runner invocation verifies adapter manifest schema,
implementation-source/runner fingerprints, provenance hashes, and runner build
identity as before.
