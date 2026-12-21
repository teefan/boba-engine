# Compiler integration status (P0)

## Result: live inspection blocked; explicit legacy fixture modes active

The architecture plan proposes `mtc inspect <path> --format json` as the P0
inspection surface. The pinned compiler revision, `mtc 0.41.0` at
`d5b7b743be3936a4cedad873d2afe397f7a52029`, has no `inspect` command. The
updated local checkout examined during M3.5 (`mt-lang` `main` at `06083e8e`)
also has no inspection command.

Minimal reproducer:

```sh
mtc --help | grep -w inspect
mtc inspect examples/lantern/src/lantern/schema.mt --format json
```

The first command finds nothing; the second prints the compiler usage block
and exits nonzero. `mtc check --format json` reports diagnostics only
(`mtc.check.v1`). `mtc debug` is a human-oriented token/AST/fact dump.
`mtc parse` prints AST text but does not include documentation comments or
precise source positions. There is no completed machine-readable source of
checked declaration types, original documentation, resolved attributes,
stable user IDs, and source spans in this compiler revision.

The compiler source tree was not modified. `packages/dev/src/boba/dev/compiler_reader.mt`
remains the only compiler-metadata isolation point.

## Explicit metadata modes

Every `boba.project.json` must declare `metadata_source`:

| Mode | Behavior |
|---|---|
| `compiler-inspect` | Runs `mtc inspect <analysis_entry> --format json`, accepts only `mtc.inspect.v1`, converts compiler declarations + attributes into `boba.descriptor.v1`, and rejects stale/mismatched descriptors. If `mtc inspect` is unavailable or fails, project load fails with `BOBA_COMPILER_INSPECT_UNAVAILABLE`; there is **no silent fallback**. |
| `legacy-mtc-parse` | Explicit legacy fixture compatibility mode (verified with pinned `mtc 0.41.0`). Runs the real `mtc parse` command on the analysis entry and recursively on local imported modules, parses struct/field/type/attribute/action declarations, and builds a descriptor. All emitted metadata is history-independent: current declarations, explicit attributes, documented defaults, and toolchain configuration determine values. A previous descriptor is consulted only for explicit compatibility/migration diagnostics (stable-ID and kind changes), never as a fallback for emitted field/component/source metadata. Documentation comments and precise source positions remain unavailable in `mtc parse` output (source paths with zero spans are emitted). Stale descriptors are rejected with `BOBA_STALE_DESCRIPTOR`; stable-ID changes without migration are rejected with `BOBA_STABLE_ID_CHANGED`. Reported as `inspection_blocked: true`, `legacy_fixture_mode: true`. |
| `legacy-descriptor` | Explicit checked-in descriptor fixture mode for minimal tests. Requires a `fallback-descriptor` descriptor and reports the same legacy/blocked status. |

Discovery (`project.summary`, `project.check`) reports the active mode,
legacy-fixture flag, inspection-blocked flag, analysis entry/SHA-256, and
descriptor path/SHA-256. `project.check` reports `live_compiler_integration:
false` for legacy modes. `compiler-inspect` is implemented and unit-tested
against the proposed wire shape, but cannot be marked verified until a real
compiler provides the command.

## Proposed `mtc.inspect.v1` reader contract (unverified against compiler)

Only `parse_inspect_wire` and conversion in `compiler_reader.mt` consume this
shape. It is deliberately generic: the compiler reports declarations and
resolved attributes; Boba interprets Boba-specific attribute names and values.

```json
{
  "schema": "mtc.inspect.v1",
  "compiler": {"version": "0.41.0", "commit": "...", "target": "linux-x86_64"},
  "components": [
    {
      "name": "Health",
      "doc": "Health component.",
      "source": {"path": "src/lantern/schema.mt", "line": 13, "column": 15},
      "attributes": [
        {"name": "boba_component", "arguments": {"id": "demo.health", "description": "..."}}
      ],
      "fields": [
        {
          "name": "current",
          "kind": "integer",
          "doc": "Current hit points.",
          "attributes": [
            {"name": "boba_field", "arguments": {"id": "hp.current", "label": "Current HP", "description": "...", "units": "hp"}},
            {"name": "boba_range", "arguments": {"min": 0, "max": 100}},
            {"name": "boba_default_int", "arguments": {"value": 50}}
          ]
        }
      ]
    }
  ],
  "actions": [
    {"name": "action_strike", "attributes": [{"name": "boba_action", "arguments": {"id": "strike", "label": "Strike"}}]}
  ]
}
```

Supported Boba attributes interpreted by the converter:

- Component: `boba_component(id, description?, label?, version?, custom_validation?)`
- Field: `boba_field(id, label?, description?, units?)`, `boba_range(min, max)`,
  `boba_editable(enabled)`, `boba_default_int(value)`,
  `boba_default_bool(value)`, `boba_default_text(value)`,
  `boba_persistent(enabled)`, `boba_transient(enabled)`,
  `boba_sensitive(enabled)`, `boba_resource_ref(type_id)` (marks a text-typed
  ID field as field kind `reference` with expected resource type `type_id`)
- Resource type: `boba_resource(id, description?, label?, version?)` on a
  struct, with the same `boba_field`/constraint/default/editability attributes
  on its fields
- Function/action: `boba_action(id, label?, description?)`

Unknown arguments to these attributes, missing required arguments, wrong value
types, duplicate component/field/action IDs, invalid ranges, incompatible
field kinds, and incompatible defaults are rejected at conversion/descriptor
validation time.

## Legacy `mtc parse` limitations

The `legacy-mtc-parse` mode is explicitly a fixture-compatible fallback, not a
claim of live compiler inspection:

- It parses the compiler's human-oriented AST text, which is not a versioned
  machine format.
- Document comments and source positions are not present in `mtc parse`
  output. Generated descriptors therefore carry current relative source paths
  with zero positions and no documentation comments, whether regenerated with
  or without a previous descriptor present. Previous descriptors never supply
  fallback documentation/spans.
- Local module traversal is a conservative import scan for local module files;
  standard-library and Boba dependency imports are skipped.
- Primitive types used by the fixtures are mapped (`int` → integer, `bool` →
  boolean, `float`/`double` → float, `string.String`/`str` → text); enum
  definitions and arbitrary future attributes require the live inspect
  surface or a fixture-mode extension. `@[boba_resource(...)]` structs and
  `@[boba_resource_ref(type_id = "...")]` fields are discovered by the legacy
  reader and emitted as descriptor `resources` entries with
  `kind:"reference"`/`reference_type`; no engine-specific compiler patch or
  source regex scraper is used.
- The source file itself is never regex-parsed for declarations; the compiler
  `parse` command is the source of declaration/attribute tokens.

## Provenance and staleness

Generated artifacts carry full provenance:

- Descriptor: `compiler.{version,commit,target,inspection}`, project ID,
  generator version, component/field IDs and metadata.
- Adapter source: generated schema/implementation/runner fingerprints,
  metadata source, analysis entry/SHA-256, descriptor SHA-256, compiler
  version/commit/target, generator version.
- Manifest: all of the above plus dependencies fingerprint, adapter SHA-256,
  schema/implementation/runner fingerprints.

`boba` project loading rejects a descriptor that does not match the current
authoritative source in non-legacy-descriptor modes (`BOBA_STALE_DESCRIPTOR`).
Effective metadata is history-independent: incremental regeneration with prior
descriptor/adapter/manifest artifacts present is byte-identical to generation
from a clean copy for identical authoritative inputs (editable, units,
defaults, descriptions, constraints, persistence flags, component/action
metadata, compiler/generator provenance, and source metadata). Previous
descriptors are used only for explicit stable-ID/kind compatibility
diagnostics.

Runner invocation verifies adapter manifest schema, implementation-source and
runner fingerprints, provenance hashes, adapter file hash, and runner build
identity/schema fingerprint. The runner build identity includes game
implementation sources, resolved path-dependency/runtime sources, package
build configuration, compiler identity/target, generated adapter inputs, and
dependency fingerprints, using logical relative paths/content hashes only.

## Rename with durable IDs

`legacy-mtc-parse` discovers field bindings from annotated Milk Tea source
without editing descriptor JSON. The M3.5 demonstration:

1. Starts with a committed `Health.current` value of `75` (stable ID `hp.current`).
2. Renames the Milk Tea declaration `current` → `hp` while retaining `@[boba_field(id = "hp.current")]`.
3. Updates ordinary Milk Tea source references; leaves `schemas/lantern.descriptor.json` untouched by the test.
4. Runs `boba generate`; automatic discovery regenerates the descriptor (binding `name = "hp"`, stable ID unchanged), adapter, and manifest.
5. Rebuilds the game runner; the original authored document still loads `hp.current = 75` and `scenario.edited` passes.
6. A negative test changes the attribute stable ID to `hp.cur` without a migration; generation/project load fails with `BOBA_STABLE_ID_CHANGED` and leaves the descriptor unchanged.

Automated coverage for these flows and additional discovery cases (add/remove
field, constraint change, documentation change, field reorder, component in
another module, duplicate IDs, incompatible type, invalid attribute arguments)
is in `tools/m35_discovery_test.py`, `tools/m35_clean_bootstrap_test.py`,
`tools/demo.py`, and `packages/dev/tests/compiler_reader_test.mt`.
