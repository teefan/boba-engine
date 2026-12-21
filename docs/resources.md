# Typed resources and dependency tracking (M4.2)

M4.2 adds reusable typed resource assets on top of M4.1 scene composition.
A resource definition is authored once in `*.resource.json`, validated against a
resource type declared in Milk Tea, and referenced by typed **asset references**
from scenes or other resources. Consumers never copy gameplay logic or edit
generated descriptors for a data-only value change.

## Tutorial: a recipe used by Workshop stations

The reproducible fixtures live in `examples/workshop/m42/` and are installed
into temporary working projects by `tools/m42_resource_demo.py` and
`tools/m42_resource_cases_test.py`, so the original Workshop encounter and
demo transcript stay unchanged.

1. `examples/workshop/src/workshop/schema.mt` declares two resource types with
   `@[boba_resource(...)]`:
   - `workshop.recipe_definition` with editable integer fields
     `recipe.wood_cost`, `recipe.duration_ticks` and `recipe.output_planks`;
   - `workshop.catalog_entry` with a reference field `catalog.recipe`
     expecting `workshop.recipe_definition`.
   It also declares the scene component `workshop.recipe_binding` whose
   reference field `binding.recipe` expects a `workshop.recipe_definition`.
   The existing inline `workshop.recipe` component remains unchanged and its
   fields remain read-only; only the new resource definition fields are
   deliberately editable.
2. `examples/workshop/m42/resources/recipe_plank.resource.json` defines
   `recipe.plank` with cost 2, duration 2 and output 1.
   `recipe_premium.resource.json` derives `recipe.premium` from `recipe.plank`
   and assigns only `recipe.wood_cost = 3`.
   `recipe_pinned.resource.json` derives `recipe.pinned` and explicitly
   assigns `recipe.wood_cost = 2` (equal to the base value at authoring time;
   the explicit assignment is retained and masks later base changes).
   `catalog_plank_entry.resource.json` defines a real resource-to-resource
   reference from `catalog.plank_entry` to `recipe.plank`.
3. Three playable scenes reference recipes through `workshop.recipe_binding`:
   `scene.workshop_a` and `scene.workshop_b` reference `recipe.plank`;
   `scene.workshop_c` references `recipe.premium`. Each starts with 3 wood,
   0 planks, an enabled station and an empty queue.
4. Workshop rules resolve either an inline `Recipe` component or a
   `RecipeBinding` resource reference into the same planning function. A
   station containing both sources is rejected as ambiguous
   (`BOBA_AMBIGUOUS_RECIPE_SOURCE`); a station containing neither is rejected
   with `BOBA_MISSING_RECIPE_BINDING`.

Run the acceptance demo:

```sh
./tools/build.sh
python3 tools/m42_resource_demo.py
python3 tools/m42_resource_cases_test.py
```

Expected acceptance table:

| View | A and B (`recipe.plank`) | C (`recipe.premium`) |
|---|---|---|
| Baseline | Cost 2. `StartCraft` succeeds, wood 3→1; two `AdvanceTick` produce 1 plank. | Cost 3. Same sequence leaves wood 0 and 1 plank. |
| Draft cost 4 | Cost 4. `StartCraft` absent from legal actions; replay rejects with `BOBA_INSUFFICIENT_MATERIALS`, wood stays 3. | Cost stays 3; craft still succeeds. |
| Second client before commit | Still cost 2. | Still cost 3. |
| Restart after commit | Cost 4, still rejected. | Cost 3, still accepted. |
| Restart after undo | Cost 2; original outcomes restored. | Cost 3; unchanged. |

Impact preview for base cost 2→4 reports A/B as changed consumers and C as a
masked consumer (`recipe.premium` owns an explicit override of 3).
`recipe.pinned` also appears in `masked_inheritance`. A duration edit 2→3
reaches all three scenes (C inherits duration); two ticks produce no plank and
the third produces exactly one. Reverting `recipe.pinned`'s explicit cost
assignment resumes inheritance from the base (4).

## Design note: module boundaries and ownership

- **Runtime (`packages/runtime/src/boba/runtime/`)**
  - `value.mt` adds `FieldKind.reference`; the value carries an asset ID string
    while remaining a distinct reference kind.
  - `schema.mt` parses resource type declarations and `reference_type` on
    reference fields; descriptors without references remain compatible.
  - `resource.mt` is the pure in-memory resource model: strict
    `boba.resource.v1` parsing, immutable `ResourceCatalog` generations,
    variant resolution with provenance layers, strong-reference validation,
    typed lookup, deterministic `boba.resources.v1` snapshots and scene/snapshot
    reference validation. It does not read files or invoke developers tools.
  - `world.mt` owns one cloned resource catalog generation per World
    (`attach_resource_catalog`), validates scene/snapshot references before
    mutation, exposes `resolve_resource`/`get_resource_field_value`, and stores
    the selected resource fingerprint in snapshots. A failed attach or failed
    `instantiate_scene` leaves the previous World and generation untouched.
  - `composition.mt` records `document_origins` on resolved scenes; scene
    detach conflict checks and resource graph edges use resolved
    owner-qualified identities instead of raw path subsequences.
- **Development (`packages/dev/src/boba/dev/`)**
  - `compiler_reader.mt` interprets the generic `boba_resource` and
    `boba_resource_ref(type_id = "...")` attributes in both legacy `mtc parse`
    discovery and the proposed `mtc.inspect.v1` converter. No Workshop types are
    hardcoded.
  - `resource_model.mt` loads `*.resource.json` under project content roots,
    reports duplicate IDs with both source paths, builds committed/draft
    catalogs, computes resource source/effective diffs and snapshots.
  - `resource_ops.mt` owns `resource.*` handlers, the dependency graph index
    and structural impact previews. Observe handlers never execute runners or
    write project files.
  - `authoring.mt`/`state.mt` persist selected authored resource documents in
    drafts, validate resource references and playable roots, record resource
    document hashes and snapshot fingerprints as evidence, publish and undo
    resource edits, and revalidate dependent roots on undo.
- **Workshop (`examples/workshop/`)**
  - `schema.mt` declares resource types, the binding component and the
    generated adapter; `rules.mt` is the only place game-specific recipe
    planning lives; `main.mt` parses the request resource snapshot, verifies
    its fingerprint on success and failure, pins it on the World and rejects a
    snapshot created with different resource content
    (`BOBA_STALE_RESOURCE_SNAPSHOT`).
- **Data ownership:** authored documents (scenes/resources) are owned by their
  project files; drafts clone authored forms in `.boba/drafts.json`; resolved
  resources/scenes and snapshots are disposable owned values; mutable gameplay
  state (inventory, queue, tick, RNG, events) lives only in `World`.
  Shared definitions are never mutated by gameplay.
- **Draft flow:** `draft.begin` clones committed scenes and resources. The
  selected draft overlays its current authored forms over committed documents
  before resolution, validation, snapshots, simulation, references and impact.
  `draft.validate` builds the selected resource catalog/snapshot, checks every
  resource and scene reference and validates playable roots with the runner.
  `draft.commit` requires one authored document and one logical source change,
  rechecks committed scene and resource hashes and file sets under the writer
  lock, and atomically publishes one document. `history.undo` restores the
  authored resource and revalidates the candidate catalog and dependent
  playable roots before publishing.

## Milk Tea usage and guarantees

Milk Tea source uses ordinary attributes:

```milk
@[boba_resource(id = "workshop.recipe_definition", label = "Recipe Definition", description = "Reusable crafting recipe values.", version = 1)]
public struct RecipeDefinition:
    @[boba_field(id = "recipe.wood_cost", label = "Wood Cost", description = "Wood consumed by one craft.")]
    @[boba_range(min = 1, max = 10)]
    @[boba_editable(enabled = true)]
    @[boba_default_int(value = 2)]
    wood_cost: int
    # ... duration_ticks, output_planks ...

@[boba_component(id = "workshop.recipe_binding", description = "Reference to a reusable recipe definition resource.", label = "Recipe Binding", version = 1, custom_validation = true)]
public struct RecipeBinding:
    @[boba_field(id = "binding.recipe", label = "Recipe", description = "Recipe definition asset reference.")]
    @[boba_resource_ref(type_id = "workshop.recipe_definition")]
    @[boba_editable(enabled = true)]
    recipe: string.String
```

The pinned Milk Tea `0.41.0` parser cannot express a generic field parameterised
by asset type. `boba_resource_ref(type_id = "...")` therefore annotates a
text-typed ID field; the compiler emits descriptor metadata with
`kind = "reference"` and `reference_type`, and the generated adapter exposes a
`string.String` field/accessor plus runtime validation. **Guarantees:** the
field is a distinct runtime reference kind (not an arbitrary string), JSON
must use a typed object `{"$asset": "..."}`, and every scene instantiation,
resource validation, draft edit and runner snapshot checks existence and exact
expected resource type. **Not a compile-time guarantee:** Milk Tea code cannot
statically prevent assigning a wrong-typed ID to the generated `string.String`
field; use the checked runtime APIs (`World.resolve_resource`,
`World.get_resource_field_value`, `ResourceCatalog` lookup) to reject wrong
types at runtime. Live `mtc inspect` remains blocked on 0.41.0; the legacy
`mtc parse` reader handles these attributes and reports the same blocked/legacy
metadata status as other Boba declarations.

## Wire format: `boba.resource.v1`

```json
{
  "format": "boba.resource.v1",
  "id": "recipe.plank",
  "type": "workshop.recipe_definition",
  "fields": {
    "recipe.wood_cost": 2,
    "recipe.duration_ticks": 2,
    "recipe.output_planks": 1
  }
}
```

Variant:

```json
{
  "format": "boba.resource.v1",
  "id": "recipe.premium",
  "type": "workshop.recipe_definition",
  "base": "recipe.plank",
  "fields": {"recipe.wood_cost": 3}
}
```

Reference field values are typed objects, never bare strings:

```json
{
  "format": "boba.resource.v1",
  "id": "catalog.plank_entry",
  "type": "workshop.catalog_entry",
  "fields": {"catalog.recipe": {"$asset": "recipe.plank"}}
}
```

A scene component uses the same typed object:

```json
{
  "id": "crafting",
  "type": "workshop.recipe_binding",
  "fields": {"binding.recipe": {"$asset": "recipe.plank"}}
}
```

Rules:

- Only `format`, `id`, `type`, optional `base`, and `fields` are allowed.
- `format` must be exactly `boba.resource.v1`; duplicate JSON keys are rejected
  by the strict parser; malformed JSON is rejected with line/column context.
- `id` and `type` are non-empty stable IDs; asset identity does not depend on
  file path, catalog order or display names. Moving a resource file keeps its
  ID working.
- Every field must exist on the declared resource type; values are decoded with
  the same range/type/default/editability metadata as schema fields.
- Variant `base` resolves first; base must exist and have the same resource
  type. Effective values validate after merging defaults, base chain and local
  values. Explicit assignments equal to an inherited value are retained as
  explicit, masking layers.
- Strong resource references are checked for a present destination of the
  declared expected type. Direct/indirect cycles are rejected with
  `BOBA_RESOURCE_CYCLE`; diamonds and repeated references are allowed.
- Duplicate asset IDs are rejected with `BOBA_DUPLICATE_ID` naming both source
  file paths; catalog order never picks a winner.

### Compiled consumer example

`tools/resource_consumer/src/main.mt` is a compiled Milk Tea consumer that
loads the Workshop descriptor and resource fixtures, resolves a typed recipe,
starts crafts in two independent Worlds sharing the same definitions, verifies
wrong-type/missing-asset/missing-binding failures, and proves failed runtime
loads leave an existing valid World unchanged:

```sh
./build/resource-consumer
# resource_consumer OK recipe_cost=2 station1_wood=1 station2_wood=1 planks=1 independent=true failures=missing_asset,wrong_type,missing_binding
```

## Scene references, inheritance and detaching

Scene component fields declared with `boba_resource_ref` participate in the
same provenance system as other fields. Effective values and authored layers
are tracked per `(instance path, local node, component, field)`. The resource
index records both authored and effective edges with:

- `source` (scene root ID or resource ID), `destination` asset, expected and
  actual destination type;
- `source_document` (authoring/owning document), `scene` root, resolved
  `instance_path`, `node`, `component`, `field`;
- `kind`/`edge_kind` (`scene.reference`, `resource.field`, `variant.base`) and
  `reference_kind` (`authored`, `effective`, or `structural` for base edges).

Inherited, nested and inline scene references are included because edges are
collected from resolved provenance and document origins. `make_unique` and
`unpack` preserve asset references (including references inside nested/private
inline snapshots) without rewriting them to local copies; detaching a station
node keeps sharing its recipe definition unless an override or rebinding
changes the field.

## Public operations

All operations use the existing `boba.v1` envelope. Observe operations require
only `observe`, never write project data and never execute game code; they may
select a draft with the request-level `transaction` field. Mutating operations
require `edit`, a draft transaction, `expected_revision`,
`expected_draft_version`, respect owner/revision/draft-version checks and
support scoped `idempotency_key` through the generic dispatcher.

### `resource.list` (`observe`)

Request args: `{type?: string, offset?: int>=0, limit?: int>=1 (default 1024, max 4096)}`.
Output: `{resources:[{id, type, source, has_base, base?, field_count}], total, offset, limit, truncated, complete}`.
Resources are sorted deterministically by content file order/id; pagination is
by offset/limit. `complete` is true only when the selected catalog validated.

### `resource.inspect` (`observe`)

Request args: `{resource: string}`. Output:
`{resource, type, type_version, schema_version, source, content_hash,
resolved_hash, authored:{format,id,type,base?,fields},
resolved:{resource,type,base?,fields:{field:value},provenance:{field:[{kind,
owner,owner_resource,field,value,explicit,masked,writable}]},editable:{field:bool}}}`.
Provenance layers are ordered default → base/authored → variant override;
earlier masked layers are retained. Missing resources return
`BOBA_RESOURCE_MISSING_REFERENCE`.

### `resource.references` (`observe`)

Request args: `{resource: string, direction?: "both"|"dependencies"|"dependents"
(default "both"), transitive?: bool (default true), depth?: int 1..32 (default
32), limit?: int 1..4096 (default 1024)}`. Output includes
`{resource, direction, transitive, depth, limit, dependencies,
dependent_resources, dependent_scenes, dependents, edges, authored_edges,
effective_edges, truncated, complete, roots_covered, total_edges_selected}`.
`limit` bounds selected edges; `truncated` is true when the traversal hit the
limit. Scene roots covered are `playable_scenes` when configured, otherwise all
scene documents. If a covered scene root cannot resolve, the operation fails
with `BOBA_ANALYSIS_INCOMPLETE` diagnostics carrying `root`, `cause:{code,
message}` and all `failures`; it never returns an empty graph to imply no
references.

### `resource.impact` (`observe`)

Request args: `{resource, field, value}`. Decodes `value` against the resource
field with editability/range/type checks, validates a temporary candidate
catalog (without persisting a draft), and returns:
`{resource, type, field, proposed_value, assignment:{resource,field,value,
explicit_assignment,replaced_existing}, effective:{before,after,changed},
changed_effective_fields:[{resource,type,field,before,after}],
masked_inheritance:[{resource,type,field,before,after,source_before,
source_after,masked,masked_by:{resource,field,value}}], changed_consumers,
masked_consumers, structural_consumers, unresolved_dependencies,
gameplay_measured:false, evidence_status:"structural_preview_not_gameplay",
analysis_complete:true, root_scopes, roots_covered}`.

Consumers distinguish structural dependency (`structural_consumers`:
`depends_unchanged`), changed effective fields/consumers, and masked
inheritance/consumers. Inferred gameplay consequences are never labeled
measured; use `runtime.*`/`scenario.run` to measure gameplay. Unresolved
resources or scene roots return `BOBA_IMPACT_INCOMPLETE` with `root`, `cause`
and `failures` fields.

### `resource.field.set` (`edit`)

Request envelope includes `transaction`, `expected_revision`,
`expected_draft_version`; args `{resource, field, value}`. Enforces field
existence, type/range, `editable` (else `BOBA_READ_ONLY_FIELD`) and typed
reference existence/expected type before mutation. It edits only the selected
draft document's authored field (base or variant assignment), records exact
before/after metadata and increments `draft_version`; it never flattens a
variant or touches consuming scenes. Output: `{resource, type, field, before,
after, had_explicit_assignment, committed:false, kind:"resource.field.set",
draft_version}`. Rejections leave draft bytes/version unchanged.

### `resource.override.revert` (`edit`)

Request envelope + args `{resource, field}`. Removes exactly one explicit
variant assignment so inheritance resumes; returns `{reverted:true, resource,
type, field, before, after, removed_value, kind:"resource.override.revert",
draft_version}`. Missing assignments return `BOBA_OVERRIDE_NOT_FOUND`; trying
to remove a base-owned assignment returns `BOBA_NOT_OWNER`.

### `property.set` with references

`property.set` on a scene reference field accepts a typed `{"$asset": "..."}`
object and validates the target exists and matches the field's expected
resource type (`BOBA_RESOURCE_MISSING_REFERENCE`/`BOBA_RESOURCE_WRONG_TYPE`),
including nested v2 override paths. The override is owned by the selected
scene document and appears in provenance/graph edges.

### Draft, history, runner and report integration

- `draft.diff`/`draft.validate` include resource source changes
  (`kind:"resource.field.set"`/`"resource.override.revert"`, with `resource`,
  `path`, `type`, `field`, `before`, `after`) and resource effective changes
  (`kind:"resource.field"`, `resource`, `field`, `before`, `after`) alongside
  scene changes. `draft.validate` evidence includes `resource_documents`
  (`resource`, `path`, `base_hash`, `current_hash`) and
  `resources_fingerprint`, plus scene documents/root hashes and schema/runner
  fingerprints.
- `draft.commit` supports one scene document or one resource document change
  per commit, preserves the one-change guard (`BOBA_MULTI_CHANGE_UNSUPPORTED`),
  rejects multi-document commits, rechecks all committed scene/resource hashes
  and membership under the writer lock (`BOBA_STALE_DEPENDENCY` for changed
  dependencies/added dependents, `BOBA_CONFLICT` for the owning source), and
  stores authored before/after resource JSON in durable history. Crash points
  `after_recovery`, `after_temp_write`, `after_rename`, `after_state_save`,
  `after_draft_remove` recover consistently.
- `history.undo` restores the authored resource, revalidates the candidate
  resource catalog, references and dependent playable roots before publishing,
  and rejects invalid restorations with `BOBA_INVARIANT` while preserving
  authored bytes, revision and history. Old scene-only drafts/history JSON
  remain readable (`resources` is optional).
- Runtime/scenario requests pass a versioned deterministic
  `{"format":"boba.resources.v1","resources":[{id,type,fields}]}` snapshot and
  its fingerprint (`expected_resources_fingerprint`) to the runner. The runner
  verifies the fingerprint on success and failure paths, attaches a pinned
  copy to each World, validates scene/snapshot references, and includes
  `resources_fingerprint` on its response. Reports and replay evidence include
  `resources_fingerprint`, and target fingerprints include resource content;
  a data-only resource edit changes report staleness and rejects old snapshots
  (`BOBA_STALE_RESOURCE_SNAPSHOT`) without rebuilding the CLI, generated
  adapters or game runner. Historical reports remain readable and report
  `stale:true` when content changes.

## Stable error codes added in M4.2

| Code | Meaning / recovery |
|---|---|
| `BOBA_RESOURCE_TYPE` | Resource document uses an unknown resource type. Fix schema declaration or `type`. |
| `BOBA_RESOURCE_MISSING_REFERENCE` | Missing resource, missing variant base, or dangling reference. Check asset ID/catalog. |
| `BOBA_RESOURCE_BASE_TYPE` | Variant base has a different resource type than the variant. Use a same-type base. |
| `BOBA_RESOURCE_WRONG_TYPE` | Reference resolves to an asset of the wrong resource type. Point to the declared expected type. |
| `BOBA_RESOURCE_CYCLE` | Variant base cycle or strong reference cycle; message identifies offending path. Break the cycle. |
| `BOBA_STALE_RESOURCE_SNAPSHOT` | A snapshot/replay was produced with different resource content. Rerun from a fresh state. |
| `BOBA_ANALYSIS_INCOMPLETE` | Resource reference scan could not resolve a covered scene root; diagnostics list root/cause/failures. |
| `BOBA_IMPACT_INCOMPLETE` | Resource impact could not resolve required resources/roots; diagnostics list root/cause/failures. |
| `BOBA_STALE_DEPENDENCY` / `BOBA_CONFLICT` | Committed dependency/owning document changed or membership changed after draft work; reload and revalidate. |
| `BOBA_MISSING_RECIPE_BINDING` / `BOBA_AMBIGUOUS_RECIPE_SOURCE` | Workshop-specific: station lacks both recipe sources or contains both inline `Recipe` and `RecipeBinding`. Fix the scene. |

Field validation reuses existing codes: `BOBA_TYPE`, `BOBA_RANGE`,
`BOBA_READ_ONLY_FIELD`, `BOBA_UNKNOWN_FIELD`, `BOBA_DUPLICATE_ID`,
`BOBA_FORMAT_VERSION`, `BOBA_JSON_SYNTAX`, `BOBA_DOCUMENT_FIELD`,
`BOBA_EXPANSION_LIMIT`.

## Failure handling and limitations

- Invalid resource documents, duplicate IDs, missing bases, wrong base types,
  bad fields, ranges, dangling/wrong references and cycles fail before any
  mutation; failed draft edits/commits/crash recovery leave previous durable
  state usable.
- Catalogs are immutable generations: a World attached to one generation keeps
  working while another generation is loaded or the external catalog is
  replaced; a failed reload/attach leaves the World's last good generation
  usable. `World.release()` releases its resources with its own state.
- M4.2 moved files by rewriting them; M4.3 supports atomic creation of new
  resource/scene documents and removal of unchanged created files on undo.
  General file deletion, bulk moves and automatic cross-document reference
  rewriting are not implemented.
- Resource values are independent typed records (variants + references), not a
  formula/expression language; there is no cross-resource numeric computation.
- `resource.impact` is a structural preview; it deliberately does not claim
  measured gameplay results and does not execute runners.
- M4.3 adds atomic multi-document apply through explicit multi-mode drafts and
  `draft.batch` (including `resource.create`, `resource.duplicate`,
  `resource.variant.create`, `scene.variant.create`, `scene.override.apply` and
  transaction-wide undo/redo); see `docs/transactions.md`. Preview operations
  remain non-writing. Migrations are M4.4; binary packing/importers/editor UI
  are deferred.
- Live `mtc.inspect.v1` remains blocked on pinned `mtc 0.41.0`; resource
  declarations are discovered through the explicit legacy `mtc parse` mode
  and reported with the existing blocked/legacy metadata status.
- Older binaries from before M4.2 may not understand additive draft `resources`
  and snapshot `resources_fingerprint` fields; forward compatibility is not
  claimed. Older scene-only stores remain readable.
