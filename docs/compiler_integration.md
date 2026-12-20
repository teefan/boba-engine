# Compiler integration status (P0)

## Result: blocked, fallback active

The architecture plan proposes `mtc inspect <path> --format json` as the P0
inspection surface. The tested compiler revision, `0.39.1` at
`41d1498b3d67706bd47a5cc1692d0d108e7727cd`, has no `inspect` command.

Minimal reproducer:

```sh
mtc --help | grep -w inspect
mtc inspect examples/lantern/src/lantern/schema.mt --format json
```

The first command finds nothing; the second prints the compiler usage block
and exits nonzero. `mtc check --format json` only reports diagnostics
(`mtc.check.v1`) and `mtc debug` is a human-oriented token/AST/fact dump. No
machine-readable checked type metadata, documentation, resolved attribute
arguments, stable IDs, and source spans are available from a completed
inspection command in this compiler revision.

The compiler source tree was not modified. A future P0 change belongs in a
separate `mt-lang` change request; this repository isolates the proposed wire
format in `packages/dev/src/boba/dev/compiler_reader.mt`.

## What is implemented

- `boba.dev.compiler_reader` is the only compiler-inspection reader.
  `parse_inspect_wire` accepts only a JSON object whose `schema` is
  `mtc.inspect.v1` and whose `components` member is an array. Other major
  versions fail with `BOBA_COMPILER_SCHEMA_UNSUPPORTED` and an actionable
  message.
- `probe_compiler_inspect` runs the proposed command and reports
  `blocked`/`available`; `project.check` exposes this result.
- When inspection is unavailable, projects load a checked-in
  `boba.descriptor.v1` document (for example
  `examples/lantern/schemas/lantern.descriptor.json`). The descriptor carries
  the fixture's checked type metadata, documentation comments, attribute
  values, stable schema/field IDs, source paths/lines/columns, and exact
  integers.
- Both examples keep an annotated Milk Tea schema module
  (`examples/lantern/src/lantern/schema.mt` and
  `examples/orchard/src/orchard/schema.mt`) using real user-defined
  attributes (`attribute[struct]`, `attribute[field]`, field/range
  attributes). The descriptor mirrors those declarations so a future
  `inspect` reader can replace the fallback without changing the runtime,
  CLI protocol, or generated adapter interface.
- Discovery and editing never execute game code. The demo hides the Lantern
  runner binary before running `project.summary` and `schema.describe`.

## Wire reader contract

`parse_inspect_wire` currently expects:

```json
{
  "schema": "mtc.inspect.v1",
  "components": []
}
```

Only the major version gate and top-level shape are fixed in this revision.
When `mtc inspect` lands, its v1 producer/reader mapping should be confined to
`compiler_reader.mt`; the canonical `boba.descriptor.v1` remains the
cross-client contract and compatibility fingerprints remain derived from the
canonical descriptor.

## Rename with durable IDs

The descriptor binds Milk Tea field names to stable IDs. The integration demo
renames `Health.current` to `Health.hp` while keeping `id = "hp.current"`,
updates the game source references and the checked-in descriptor binding,
regenerates the adapter, rebuilds the trusted runner, and reloads the
original scene document with its value preserved (`75`) and `scenario.edited`
passing. Changing the stable ID to `hp.cur` without a migration is rejected
visibly with `BOBA_UNKNOWN_FIELD`.
