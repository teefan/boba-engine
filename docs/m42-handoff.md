# Boba Engine M4.2 typed resources handoff

## Revision and environment

| Item | Value |
|---|---|
| Baseline revision | `5b83bf2b4a1d91b444b6d1bb515c143c2cbf2e4e` (`docs: record M4.1 push and green CI status`) |
| M4.1 prerequisite correction commit | `33ae10e` (`fix: close M4.1 preview, undo and unpack correctness gaps`) |
| Tested implementation revisions | `4ef2b52` (`feat: add typed resource model and compiler metadata`), `749cf42` (`feat: integrate typed resources through drafts runtime and Workshop`) |
| Scope | M4.2 only plus mandatory M4.1 corrections; no M4.3 cross-document apply, M4.4 migrations, presentation, editor UI, plugin framework, binary packing/importers or fourth game |
| Toolchain | `mtc 0.39.1`, revision `41d1498b3d67706bd47a5cc1692d0d108e7727cd`, target `linux-x86_64` |
| Local compiler / std | `/home/teefan/.local/opt/mtc/0.39.1/bin/mtc`, `/home/teefan/.local/opt/mtc/0.39.1/std` |
| Host / C compiler | Linux `6.18.68-1-MANJARO` x86_64, `cc (GCC) 16.2.1 20260810` |
| Working tree | Clean except pre-existing untracked `boba-engine.md` (not committed); Milk Tea compiler untouched |
| Push / CI | Not pushed (assignment requires separate authorization); **no remote CI run exists for these local commits**. Older green CI runs belong to earlier baselines only. |

Exact verification commands run:

```sh
./scripts/check-toolchain.sh
./tools/build.sh
./tools/verify.sh
./tools/memory_check.sh
python3 tools/m42_resource_demo.py
python3 tools/m42_resource_cases_test.py
# Clean copy from git archive of 749cf42:
mkdir -p /tmp/opencode/m42/clean && git archive HEAD | tar -x -C /tmp/opencode/m42/clean
cd /tmp/opencode/m42/clean
/usr/bin/time -p ./tools/verify.sh
```

The attempted vendored-bootstrap clean-copy rerun stopped immediately at
`scripts/check-toolchain.sh`: `/home/teefan/Projects/MilkTea/MTLang/vendor/bootstrap/linux-x86_64/mtc`
currently reports `mtc 0.40.0` rather than the pinned `mtc 0.39.1`; the compiler
checkout was not modified. The authoritative pinned local `0.39.1` clean-copy
run above passed fully, including `m36_toolchain_test.py`'s alternate-layout
checks.

## Checkpoint results

| Checkpoint | Status | Failing test / fix / evidence |
|---|---|---|
| 0 — Baseline and reading map | **Passed** | Baseline `5b83bf2`; `./scripts/check-toolchain.sh` passed (`mtc 0.39.1`); repository was clean apart from pre-existing `boba-engine.md`. M4.1 handoff and all required source modules were read before editing. |
| 1 — Mandatory M4.1 corrections | **Passed** | Four focused regressions were added to `tools/m41_scene_cases_test.py`: first-override preview matches actual draft diff and explicit equal assignments are distinguished from no assignment; impact with one valid and one unresolvable root returns `BOBA_IMPACT_INCOMPLETE` with root/cause plus public loader rejection; undo restores base then rejects a dependent playable root violation with `BOBA_INVARIANT` while preserving bytes/revision/history and allows valid dependent undo; unpack uses resolved origins/owner-qualified identities so unrelated same-named instances do not block while nested/inherited references reject with owner references. All 18 previous + 4 new M4.1 cases, M4.1 demo, and full verify passed. Corrections are isolated in commit `33ae10e`. |
| 2 — Typed resources first slice | **Passed** | `boba_resource`/`boba_resource_ref(type_id)` attributes discovered through the explicit legacy `mtc parse` reader; `FieldKind.reference` with typed `{"$asset": ...}` JSON; `boba.resource.v1` strict parsing/catalog/variants/provenance/typed lookup; Workshop `RecipeDefinition`/`RecipeBinding`; compiled consumer resolves typed recipe, starts two independent real Workshop crafts, and reports missing asset/wrong type/missing binding distinctly; failed instantiate leaves valid World unchanged. |
| 3 — Variants, graph and previews | **Passed** | `resource.list`, `resource.inspect`, `resource.references`, `resource.impact` wired; variant base/default/local layers retain explicit equal assignments; strong-reference validation allows diamonds and rejects cycles; graph records authored vs effective edges with source document/scene root/instance path/node/component/field/destination/expected type/edge kind including inherited, nested, repeated-path and inline references; impact shows A/B changed, C masked, pinned masked, duration reaches all three, structural vs changed vs masked separation and `gameplay_measured:false`. |
| 4 — Transactions, validation and evidence | **Passed** | Drafts persist authored resource base/current forms; `resource.field.set`/`resource.override.revert` enforce editability/type/range/reference constraints and idempotency; commit supports one resource document change per commit, rechecks scene+resource hashes/file sets under lock, records resource document hashes + snapshot fingerprint evidence, crash-recovers at all five publication points; undo restores resource and revalidates catalogs/references/dependent playable roots; runtime/scenario requests carry deterministic resource snapshots/fingerprints, reject stale snapshots, and reports go stale on resource-only edits without binary changes. |
| 5 — Proof, review and handoff | **Passed** | Clean-copy full `verify.sh` exit 0 locally; all M3.5/M3.6/M4.1/M4.2 suites, compiled consumers, 9-step demo transcript, sanitizers and Valgrind memory checks passed; self-review found no hardcoded Workshop types/names in runtime/dev/CLI, no committed-file reads in draft simulation, no mutable shared definitions, no path-derived IDs, and no hidden stale-evidence reuse. |

## Verification results (clean copy @ `749cf42`, local `mtc 0.39.1`)

- **`./tools/verify.sh`:** exit `0`, wall time **139.38s** (`real 139.38`, `user 206.10`, `sys 22.77`).
- **In-language tests:** **60 passed, 0 failed across 18 test files**:
  - runtime 37 (8 files, including 4 new `resource_test.mt` tests)
  - dev 13 (6 files)
  - Lantern 2, Orchard 2, Workshop 5
  - cross-package 1
- **Sanitizer/leak rerun (`--sanitize`, ASan/UBSan/LSan):** **60 passed, 0 failed across 18 test files**, no leaks.
- **M3.5/M3.6/M4.1 suites:** all passed: discovery, durability (incl. crash injection/idempotency/undo), agent workflow, Workshop acceptance, clean bootstrap, toolchain layouts, metadata history independence, runner identity, legal actions, stale generated artifacts, M4.1 runner failure identity, 22 M4.1 scene cases (18 prior + 4 corrections), M4.1 scene demo.
- **M4.2 suites:** `tools/m42_resource_cases_test.py` **6 groups passed**; `tools/m42_resource_demo.py` **all acceptance table assertions passed**.
- **Compiled Milk Tea consumers:** `scene_consumer OK west=60 east=45 target_template=20 veteran_template=35 fresh_west=35`; `resource_consumer OK recipe_cost=2 station1_wood=1 station2_wood=1 planks=1 independent=true failures=missing_asset,wrong_type,missing_binding`.
- **Demo/transcript:** `tools/demo.py --check docs/transcripts/demo.txt` passed all 9 steps; original Lantern/Orchard/Workshop fixtures and transcript were not modified.
- **Pre-regeneration generated-artifact check:** `scripts/check-generated.sh` passed before `tools/build.sh` in every verification run.
- **Memory diagnostics (`tools/memory_check.sh`, clean copy):**
  - Stress RSS (80 cycles, warm-up 20; each cycle includes scene/snapshot/resource load→resolve→replace→malformed-load cleanup→two live Worlds→release): `rss_warmup_kb=7080 rss_final_kb=7096 checksum=16799` (~16 KB allocator-residency delta, no runaway growth).
  - Composition repeated-instance bench: `instances=64 resolved_nodes=129 components=64 resolve_ms=4.501189 instantiate_ms=1.114942 rss_kb=8680`.
  - Resource many-consumer bench: `consumers=64 resources=2 attach_ms=9.774582 read_ms=0.393316 checksum=192 rss_kb=6992`.
  - Valgrind Memcheck (10 stress cycles incl. resource cycles): `in use at exit: 0 bytes in 0 blocks`; `35,452 allocs, 35,452 frees, 4,040,598 bytes allocated`; `All heap blocks were freed -- no leaks are possible`; `ERROR SUMMARY: 0 errors from 0 contexts`.
- **CI:** not run because commits remain local; see revision table. No hardware-specific performance thresholds were introduced.

## Implemented behavior

1. **Reference field kind and compiler metadata.** `FieldKind.reference` (serialized typed object `{"$asset":"id"}`) with clone/equality/display/snapshot/adapter support; schema `reference_type` and descriptor `resources` entries; generic `boba_resource` and `boba_resource_ref(type_id)` handling in legacy reader and proposed inspect converter; existing serialized field meanings preserved. No engine-specific compiler patch or source scraper.
2. **Strict resource model.** `packages/runtime/src/boba/runtime/resource.mt`: strict `boba.resource.v1` keys/types/defaults/ranges, duplicate IDs with both locations at dev load, immutable catalogs, variant resolution (defaults → base chain → local explicit assignments) with layered/masked provenance and explicit-equal retention, base/type/field/reference/cycle diagnostics, deterministic sorted `boba.resources.v1` snapshots and fingerprints, typed lookup and reference validation.
3. **World pinning.** Worlds clone/attach a resource catalog generation, validate scene/snapshot references before mutation, expose typed resource field/resolve access, store resource fingerprint in snapshots (optional for old snapshots), keep last good generation on failed attach, and carry resources/fingerprint through `fork()`.
4. **Workshop integration.** New resource-backed `CraftingBinding` component and `RecipeDefinition`/`CatalogEntryDefinition` resource types; rules resolve inline Recipe or resource binding into one planning function, reject ambiguous both-source stations (`BOBA_AMBIGUOUS_RECIPE_SOURCE`) and missing sources (`BOBA_MISSING_RECIPE_BINDING`); inline Recipe fields stay read-only, new asset cost fields editable; runner verifies resource snapshot fingerprint on success/failure, pins it, validates scene/snapshot refs and rejects old snapshots with `BOBA_STALE_RESOURCE_SNAPSHOT`.
5. **Dependency graph and previews.** `resource.list`/`inspect`/`references`/`impact` with deterministic traversal/pagination, authored vs effective/structural edges, qualified addresses including inherited/nested/repeated/inline paths, changed/masked/structural consumers, explicit non-measured gameplay status, and structured incomplete-analysis failures. Observe operations never run game code or write project data.
6. **Resource authoring and detach.** `resource.field.set` and `resource.override.revert` enforce value/reference/editability constraints and ownership; `property.set` rebinds scene references including nested v2 paths; references survive `make_unique`/`unpack`.
7. **Draft/commit/undo/evidence.** Authored resource docs persist in drafts, validate references/playable roots with snapshot-backed runner validation, diff source/effective changes, commit one document at a time with idempotency/stale checks/evidence/crash recovery, undo restores resource bytes/history with candidate-catalog and dependent-root revalidation; old scene-only drafts/history remain readable.
8. **Simulation/report identity.** Runner requests/responses carry resource snapshot identity; reports/replay embed `resources_fingerprint`; stale checks detect resource-only changes; old reports remain readable with `stale:true`; old snapshots from earlier resource content reject without mutating state; data-only edits leave generic CLI, generated adapters and game runner binaries unchanged.
9. **Fixtures/tools/docs.** Workshop M4.2 fixtures (plank/premium/pinned/catalog entry + scenes A/B/C), `m42_resource_demo.py`, `m42_resource_cases_test.py`, compiled `tools/resource_consumer`, resource stress/bench in `runtime_probe`/`memory_check.sh`, schemas, `docs/resources.md`, updated CLI/README/decisions/compiler docs.

## Changed files (commits `33ae10e`, `4ef2b52`, `749cf42`)

- Runtime: `packages/runtime/src/boba/runtime/{value,schema,composition,scene,world,resource}.mt`, `packages/runtime/tests/resource_test.mt`.
- Dev/CLI boundary: `packages/dev/src/boba/dev/{compiler_reader,generator,authoring,discovery,operations,protocol,resource_model,resource_ops,runner_client,runtime_ops,scenario,state,target}.mt`.
- Schemas/examples: `schemas/{boba.descriptor,boba.snapshot,boba.resource,boba.resources.snapshot}.schema.json`; `examples/workshop/{src/workshop/schema.mt,src/workshop/rules.mt,src/main.mt,m42/**}`; regenerated descriptor/adapters/manifests for Lantern/Orchard/Workshop.
- Tools/tests: `tools/m41_scene_cases_test.py` (M4.1 corrections), `tools/m42_resource_demo.py`, `tools/m42_resource_cases_test.py`, `tools/resource_consumer/**`, `tools/runtime_probe/src/main.mt`, `tools/memory_check.sh`, `tools/verify.sh`.
- Docs: `docs/resources.md` (new), `docs/cli.md`, `docs/decisions.md`, `docs/compiler_integration.md`, `README.md`, `docs/m42-handoff.md`.

## Compatibility policy and remaining limitations / risks

- **Compatibility:** v1 scenes, v1/v2 composition behavior, inline Workshop Recipe scenes, all existing CLI operations/error semantics, Lantern/Orchard/Workshop fixtures/transcript, old scene-only drafts/state history fixtures, runner identity/build checks, stale generated artifact checks and public CLI tests pass. New persisted draft `resources` and history resource document forms are additive; older scene-only records remain readable. Older binaries from before M4.2 may not understand additive draft/snapshot fields (forward compatibility not claimed).
- **Compiler integration honesty:** live `mtc.inspect.v1` remains blocked on pinned `mtc 0.39.1`; resource attributes are discovered through the documented legacy `mtc parse` fixture mode and reported as blocked/legacy. `boba_resource_ref` fields are runtime-checked references (`FieldKind.reference` + typed schema metadata); because 0.39.1 lacks generic asset field types, generated Milk Tea struct fields use `string.String` and callers must use checked runtime APIs (documented in `docs/resources.md`).
- **Cross-document apply preview-only:** `scene.override.apply_preview` and `resource.impact` never write or apply across documents; true cross-document apply remains M4.3. No multi-file rename/delete or automatic reference rewriting; file moves work when IDs stay stable.
- **Resource model scope:** resources are typed independent records with variants and strong references (no formula/expression language or derived numeric values beyond schema defaults/base overrides). Detach operations still target direct instance paths in the selected document; unpack ID collisions reject explicitly; effective diff covers all draft scenes/resources.
- **Snapshot/report compatibility:** snapshots created with resources carry optional `resources_fingerprint`; old snapshots without it remain readable but new resource content cannot be safely replayed into an old snapshot that carries a mismatched fingerprint (`BOBA_STALE_RESOURCE_SNAPSHOT`). Historical reports remain readable and become `stale:true` when resource content changes.
- **Memory evidence:** stress RSS showed ~16 KB post-warm-up allocator-residency delta; Valgrind and sanitizers confirm zero leaks/errors. No arbitrary performance thresholds were added.
- **Vendored bootstrap path:** currently resolves `mtc 0.40.0`, so the verified clean-copy run used the pinned `mtc 0.39.1`; vendored layout resolution is still exercised by `tools/m36_toolchain_test.py`. No compiler files were changed.
- **CI:** commits remain local per instruction; remote CI has not run for M4.2 revisions. `boba-engine.md` remains pre-existing untracked and untouched.
