# Scene composition and safe overrides (M4.1)

Boba Engine separates **authored scene documents** from their disposable
**resolved flat scenes**. A v2 authored document keeps base links, reusable
instances, inline definitions and explicit overrides. Resolution reads those
documents from an in-memory catalog and produces a flat `boba.scene.v1`
`SceneSpec` for the existing `World` path, plus provenance for every field.

Never save a resolved flat scene over the authored source: doing so destroys
inheritance, instance links and override ownership.

## Worked nested example

The reproducible fixture lives in `examples/lantern/composition/` and is
installed into a temporary working project by the demo harness so the original
Lantern encounter and transcript stay unchanged.

1. `scene.target` (v1) defines local node `body` with `hp.current=20` and
   `hp.maximum=100`.
2. `scene.veteran` (v2) uses `base: "scene.target"` and one variant override:
   `path: []`, node `body`, component `vitals`, field `hp.current` = `35`.
   Base inheritance adds no path segment.
3. `scene.group` (v2) defines local root `anchor` and instance `guard` of
   `scene.veteran` parented to `anchor`.
4. `scene.arena` (v2) keeps the original Lantern `hero` and `beetle` local
   nodes and adds instances `west` and `east` of `scene.group`, plus one arena
   override at path `["east","guard"]` setting `hp.current` to `45`.

Resolving `scene.arena` produces six nodes (`hero`, `beetle`, and for each of
west/east one `anchor` and one `body`). Both bodies are parented to their own
anchor, both anchors are roots, west has HP 35 and east has HP 45, and both
have maximum HP 100. East's provenance chain is:

| Layer | Owner document | Path | Value | Masked |
|---|---|---|---:|---|
| authored | `scene.target` | `[]` | 20 | yes |
| override | `scene.veteran` | `[]` | 35 | yes |
| override | `scene.arena` | `["east","guard"]` | 45 | no (winner) |

Run the reproducible demonstration:

```sh
./tools/build.sh
python3 tools/m41_scene_demo.py
python3 tools/m41_scene_cases_test.py
```

The cases suite installs/edits fixtures only inside fresh temporary
workspaces.

## v2 document contract

`schemas/boba.scene.v2.schema.json` is the versioned schema. Runtime parsing
and resolution apply the same restrictions:

- `format` must be `boba.scene.v2`; `id` is a unique non-empty scene ID.
- `base` is an optional single scene ID. The base resolves first; deriving adds
  no instance path segment.
- `nodes` are local v1-shaped node definitions. IDs are unique in the current
  scope and may not shadow inherited local nodes or instances
  (`BOBA_DUPLICATE_ID`).
- `instances` have `id`, optional `parent`, and exactly one of `scene` (scene
  ID reference) or `inline` (private inline definition body with `nodes`,
  `instances`, `overrides`). Inline definitions are bounded by
  `MAX_INLINE_DEPTH=16` and may nest; `scene` and `inline` are mutually
  exclusive (`BOBA_DOCUMENT_FIELD`).
- `overrides` contain exactly `path`, `node`, `component`, `field`, `value`.
  `path` is an ordered list of stable instance IDs relative to the containing
  document. Duplicate targets in one layer are `BOBA_OVERRIDE_CONFLICT`.
- IDs (nodes, instances, override nodes, path segments) may contain punctuation
  and Unicode, but must not start with the reserved runtime prefix `@boba:`
  (`BOBA_RESERVED_ID`).
- Unknown keys, wrong primitive types, unknown component types/fields,
  missing required fields, type/range/enum violations, read-only override edits
  and missing override paths are rejected. The final flat result is validated
  with the existing scene/component rules too.

Resolution rules:

- Base resolves first; local nodes and instances of derived documents merge
  into the same scope. Duplicate node/instance namespaces and ambiguous
  shadowing are rejected.
- Instances expand recursively using scene IDs (file moves do not break links).
  All roots of a referenced scene attach to the containing-scene `parent`, or
  remain roots when `parent` is `null`. Internal edges and multiple roots are
  preserved. Parents must name local nodes in the current scope, including
  inherited local nodes; parent names inside another instance and dangling
  references are rejected (`BOBA_INVALID_PARENT`).
- Resolution tracks the active stack across both base and instance edges.
  Pure base cycles return `BOBA_INHERITANCE_CYCLE`; cycles using an instance
  edge return `BOBA_INSTANCE_CYCLE`. Diagnostics contain a readable cycle path.
  Independent repeated references (diamonds) are allowed.
- Overrides of a document apply after its dependencies expand. Each override
  validates type, range, enum, editability (`BOBA_READ_ONLY_FIELD`) and target
  existence, marks earlier assignments masked, and pushes the new winning
  layer. Applicable base/variant assignments stay in the chain as masked
  layers.
- Budgets are checked before allocations: depth 24, expanded nodes 8192,
  component work 65536, override work 32768, instance expansions 32768.
  Exhaustion returns `BOBA_EXPANSION_LIMIT` with a useful context message.
  Repeated references do not alias nodes: each expansion clones effective
  values.

### Omitted fields and lossless authoring

Authored nodes store only explicitly supplied fields; omitted fields resolve
from declaration defaults labeled with a `default` provenance layer
(`explicit: false`). v2 optional node attributes (`parent`, `name`, `enabled`)
keep presence flags so omitted defaults are not materialized on save. Values
that equal an inherited value are still authored overrides and remain explicit
(and masking) assignments.

## Addresses, provenance, and ownership

Structured addresses are `(path: [instance ids], node: local id)`. Only at the
flat runtime boundary is an address encoded as a string:

- Root nodes (`path == []`) keep their local ID unchanged (`hero`, `body`).
- Instance nodes use reserved prefix `@boba:` followed by length-prefixed
  segments and local ID, e.g. path `["west","guard"]`, node `body` encodes as
  `@boba:4:west5:guard4:body`. Length prefixes make the encoding injective for
  punctuation, Unicode, similar prefixes and delimiter-like IDs. Generated
  namespaces are reserved and explicit collisions are rejected.

`property.inspect` returns the ordered provenance list plus effective value,
winning layer, winning source document, masked assignments, source availability
and writable scope. Scene-layer source coordinates are unavailable in the
current legacy parsing mode and are reported as
`source: {available: false, detail: "scene source coordinates unavailable ..."}`;
coordinates are never fabricated.

### Milk Tea API and cleanup

`boba.runtime.composition` provides:

- `SceneCatalog.create()`, `scene_catalog_add(catalog, doc, registry)`,
  `catalog.release()` — the catalog owns cloned authored documents.
- `resolve_scene_catalog(catalog_ptr, scene_id, registry)` ->
  `Result[ResolvedScene, RuntimeError]`; the resolver borrows the catalog only
  during resolution and retains no pointers into it.
- `ResolvedScene.release()` frees the flat `SceneSpec`, node metadata,
  provenance strings/layers and values.
- `ResolvedScene.instantiate_into(world)` feeds the resolved `SceneSpec` into
  the existing `World` path; `find_flat_node_id_vec(path, local)`,
  `find_provenance_vec(path, node, component, field)` and
  `find_world_node_vec(world, path, local)` look up nodes by structured path.
- `World` owns all runtime rows/columns/trace/deferred data and keeps its own
  rollback/lifecycle semantics. Failed resolution performs no `World`
  mutation and fires no lifecycle callbacks.

The compiled consumer example under `tools/scene_consumer/` shows explicit
`defer` cleanup and proves mutating west in memory to 60 leaves east at 45 and
the reusable target/veteran templates unchanged:

```sh
./build/scene-consumer
# scene_consumer OK west=60 east=45 target_template=20 veteran_template=35 fresh_west=35
```

For loaders, store cloned authored documents in the catalog; release the
catalog after all resolved scenes are no longer needed (or keep it for later
resolves). Resolved scenes are independent of the catalog and must be released
by their caller.

## CLI and draft workflow

Enable composition in a project by placing authored scene documents under a
declared content root (`*.scene.json`). `boba.project.json` may declare
`playable_scenes` (optional string array). Structural/schema validation and
resolution run for every scene document; game-specific runner invariants run
only for configured playable roots (all documents when the list is absent), so
reusable fragments need not contain a game's complete roster. Discovery and
impact/preview operations never execute the game runner.

The main operations are documented with request/response fields in
`docs/cli.md`: `scene.inspect`, `property.inspect`, `property.set`,
`scene.override.revert`, `scene.impact`, `scene.override.apply_preview`,
`scene.instance.make_unique`, `scene.instance.unpack`, `draft.validate`,
`draft.diff`, `draft.commit`, `history.undo`.

M4.3 multi-document transactions add explicit `draft.batch`, shared/exclusive
reader locking, a durable journal/commit point, replayable receipts and
transaction-wide undo/redo; see `docs/transactions.md`.

Transaction guarantees:

- Drafts persist authored documents (`base`/`current` JSON) plus edit metadata;
  history records store versioned before/after authored documents sufficient
  for undo of ordinary overrides and structural edits. Old v1 draft and state
  stores remain readable.
- Draft view is an overlay of the selected draft's authored documents over
  committed documents; editing a base changes untouched draft dependents while
  another client reading committed data sees no change.
- `draft.commit` validates the draft, captures document/base hashes, resolved
  root hashes, schema and runner fingerprints as evidence, then rechecks all
  committed scene hashes and the scene file set under the writer lock before
  publication. External dependency edits or added/removed scene files reject
  with `BOBA_STALE_DEPENDENCY` (owning-document external edits remain
  `BOBA_CONFLICT`) without a partial write.
- Idempotency request hashes include structured `path` arguments. An exact
  repeat returns the recorded response without duplicating an override; reusing
  a key with a different path/value returns `BOBA_IDEMPOTENCY_CONFLICT`.
- Independent authored edits remain guarded by the one-change rule
  (`BOBA_MULTI_CHANGE_UNSUPPORTED`). A structural edit is one typed source
  operation (`scene.instance.unpack` or `scene.instance.make_unique`) with an
  inverse and may expand into many effective field/address changes; structural
  operations reject a draft that already has another authored edit before
  mutating anything.

### Detaching an instance

`scene.instance.make_unique` replaces the selected instance's `scene`
reference with a private `inline` definition inside the owner document (no new
file). It snapshots the whole subtree recursively with effective values and
nested instance IDs, keeping the outer instance ID, parent and nested paths
(`west/guard/body` stays addressable). The private copy no longer references
its former source, so later edits to that source do not propagate into it.
The inline definition schema and parser enforce recursion depth and exclude
`scene`/`inline` double specification.

`scene.instance.unpack` replaces the referenced instance with ordinary local
authored nodes containing effective field values. It returns an
`address_map` old address/flat-ID to new local address/flat-ID, remaps owner
overrides that targeted inside the subtree to the new local node IDs, preserves
parents (internal and external), and reports `dependent_documents`. If a
dependent document contains an authored override/reference path that would also
need rewriting, the operation is rejected with `BOBA_OUTSIDE_REFERENCE` and
lists all dependent/conflicting documents; no link is broken silently.

Both operations round-trip through restart, durable history and one undo; the
undo restores the exact original authored instance.

## Unsupported operations

- M4.3 implements cross-document apply atomically via explicit multi-mode
  drafts and `draft.batch` / `scene.override.apply` (see
  `docs/transactions.md`). `scene.override.apply_preview` remains preview-only
  (`preview_only: true`, `applied: false`) and reports named
  `destination_assignment`, `source_override_to_remove`, legacy
  `override_to_remove` and `compound_preview`.
- No separate reusable asset definition file; `make_unique` creates a private
  inline definition, not a new file.
- M4.3 adds `scene.override.apply` (promote selected explicit override into an
  upstream layer and remove the source override) and `scene.variant.create`;
  general apply-to-base for non-override fields is not supported.
- M4.1 detach operations target instances authored directly in the selected
  document's scope (paths containing `/` inside another scene document are
  rejected with a clear multi-document diagnostic).
- No resource management (M4.2), save-game migrations (M4.4), renderer, editor,
  AI service, MCP adapter, plugin framework, or fourth game.
- Live `mtc.inspect.v1` compiler metadata remains blocked on pinned
  `mtc 0.41.0`; explicit legacy metadata modes remain supported.
- Saving resolved flat output over authored v2 input is not supported because
  it destroys inheritance; the CLI always saves the authored representation.

## Troubleshooting

| Symptom / code | Meaning and recovery |
|---|---|
| `BOBA_MISSING_REFERENCE` | Base or instance scene ID not found in catalog. Check the scene ID spelling; file moves are safe when the ID stays the same. |
| `BOBA_INHERITANCE_CYCLE` | Base-only cycle; diagnostic shows `a --base--> b --base--> a`. Remove one base edge. |
| `BOBA_INSTANCE_CYCLE` | Cycle involving an instance edge (possibly mixed with base). Diagnostic shows the full edge chain; break the instance/base loop. |
| `BOBA_OVERRIDE_CONFLICT` | Two overrides in one layer target the same path/node/component/field. Keep one. |
| `BOBA_INVALID_PARENT` | Node/instance parent missing, self-parented, or pointing inside another instance. Use a local node ID in the current (or inherited) scope. |
| `BOBA_EXPANSION_LIMIT` | Depth, inline depth, expanded node, component, override or instance work budget exceeded. Simplify nesting/reference fan-out. |
| `BOBA_RESERVED_ID` | Node/instance/override ID starts with `@boba:`. Rename it; reserved for flat runtime addresses. |
| `BOBA_DUPLICATE_ID` | Duplicate ID or ambiguous shadowing across inherited/local nodes and instances, or unpack ID collision. Rename the conflicting authored ID. |
| `BOBA_READ_ONLY_FIELD` / `BOBA_RANGE` / `BOBA_TYPE` | Override/property edit rejected against schema editability/type/range. Fix value or field declaration. |
| `BOBA_UNKNOWN_FIELD` / `BOBA_MISSING_TARGET` | Override field/component/node/instance path missing. Inspect `scene.inspect` addresses and authored document. |
| `BOBA_NOT_OWNER` / `BOBA_OVERRIDE_NOT_FOUND` | Revert targets an assignment owned by another document/layer or no explicit override exists in that layer. Edit the owning document (e.g. `scene.veteran`) or add an override in the selected document. |
| `BOBA_STALE_DEPENDENCY` / `BOBA_CONFLICT` | Dependency or source changed externally after draft validation. Discard/reload a new draft, revalidate, and commit again. |
| `BOBA_OUTSIDE_REFERENCE` | Unpack would break an override/path in another document. Update/remove the listed conflicting references first. |
| Runner mismatch | Regenerate adapters/manifests and rebuild the game runner after game/runtime source changes. Discovery and impact/preview operations work without a runner. |
