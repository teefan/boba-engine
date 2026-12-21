# Milestone 1 handoff — semantic inspection and Boba integration

Date: 2026-12-21.  Status: **implemented and locally verified**; hosted CI is
configured but unrun (the adapter commit is local, not pushed).  This is the
Boba copy of the canonical report in `MTLang/docs/handoff-m1.md`.

## Repository revisions

| Repository | Work branch | Starting revision | Milestone revision |
|---|---|---|---|
| `teefan/mt-lang` | `work/mtc-inspect-boba` | `6e424a4b178e53491261ff5244d369fa857a801a` | `4e6c30d679de55aba878839167e041883abe5f5b` plus docs follow-up `73fa2c8f5e79f84e0b0eae3ebd2d39ffc5f4e81d` |
| `teefan/boba-engine` | `work/compiler-inspect-adapter` | `e56b97d3a6c3e5ba1967a026b7d9d7a181bc2e85` | `34e8f5e36873ab6ed6ef6dd4ce6ed9fa6d7f99c5` plus this report follow-up |

Dirty paths at start: Milk Tea clean at `6e424a4b`; Boba had only untracked
`boba-engine.md`, preserved and not committed.  Released `mtc 0.41.0`
(`d5b7b743be3936a4cedad873d2afe397f7a52029`, installed at
`$HOME/.local/opt/mtc/0.41.0/bin/mtc`) remains available as the control.
Verified bootstrap seed: `MTLang/vendor/bootstrap/linux-x86_64/mtc`; target
`linux-x86_64`; std root `MTLang/std`.

## What changed

### Milk Tea (`projects/mtc`, `test/inspect`, `tools`)

- New `mtc inspect PATH|PACKAGE --format json`:
  `projects/mtc/src/mtc/inspect.mt`,
  `projects/mtc/src/mtc/inspect/{json,source,context,types,attributes,declarations}.mt`,
  `projects/mtc/src/mtc/main/inspect_cli.mt`, dispatch/help wiring in
  `main.mt` and `cli_help.mt`.
- Published neutral `mtc.inspect.v1` contract in `docs/compiler-inspect.md`;
  checked example `test/inspect/example.mt` and
  `test/inspect/example.inspect.json`; in-language contract tests
  `projects/mtc/test/inspect_test.mt` (5 tests); CLI/error/read-only/
  determinism smoke `tools/inspect_smoke.sh`.
- Downstream local/CI entry point `tools/boba_inspect_ci.sh` and gated workflow
  `.github/workflows/boba-inspect.yml` (immutable-SHA smoke + scheduled latest
  head full verification).
- Reviewed regression baselines refreshed for the new command/help/refactor
  surface: `tools/golden/cli.json` (285 cases), `tools/refactor_baseline.json`,
  `tools/mtc_tools/refactor_guard.mt`; README updated.

### Boba Engine (`packages/dev`, `packages/runtime`, `tests`, `tools`, `docs`)

- `packages/dev/src/boba/dev/compiler_reader.mt`: strict `mtc.inspect.v1`
  parser/validator and converter to `boba.descriptor.v1` (modules,
  declarations, structured types, validated typed attributes, docs, ranges,
  provenance/staleness checks, duplicate/conflict rejection).
- Updated fixtures/tests to the frozen `modules` shape:
  `packages/dev/tests/compiler_reader_test.mt` (8 tests) and
  `tests/cross_package_test.mt`.
- `tools/compiler_inspect_test.py`: explicit candidate identity/std probe,
  candidate-built generic CLI, forwarding wrapper rejecting `parse`,
  Lantern/Orchard/Workshop live generation, normalized metadata comparison
  against legacy descriptors, clean/incremental byte comparison, runner
  builds and baseline scenario execution, imported-module edits, attribute
  removal, stale rejection/regeneration, broken-source artifact preservation,
  and compiler-invocation log proof.
- `docs/compiler_integration.md`, `docs/toolchain.md`, `README.md` updated.
- `packages/runtime/src/boba/runtime/{json,value}.mt`,
  `packages/dev/src/boba/dev/generator.mt` carry uncommitted Milestone 2 work
  only; not part of the Milestone 1 commit.

## Design decisions

- **Incompatible mock-only v1 shape resolved in favour of neutral compiler
  shape:** the earlier proposed reader expected a Boba-shaped top-level
  `components` array.  No compiler ever shipped it; only mock fixtures used
  it.  The frozen v1 contract therefore uses top-level `schema`, `compiler`,
  `root_module`, `root`, `external_modules`, and sorted `modules` with
  `declarations`; the old shape is rejected explicitly
  (`BOBA_COMPILER_SCHEMA`), and all mock fixtures/tests were updated.
- **Contract neutrality:** Boba attribute names/policy stay in Boba.  The
  compiler emits every declared attribute with resolved origin and typed
  evaluated arguments; validation of unknown/wrong-target/unknown-argument/
  wrong-type/non-literal/non-finite values produces `inspect/*` structured
  diagnostics.
- **Paths, ranges, determinism:** path root is the nearest ancestor
  `package.toml` of the entry (else entry directory); paths are POSIX
  relative; lines/columns 1-based (byte columns), offsets 0-based, ranges
  half-open starting at the name token.  Unordered collections (modules,
  imports, external modules, attributes' origin list) are sorted while
  authored fields/parameters/members/arms/attributes preserve source order.
  JSON keys have fixed order; no absolute paths, timestamps, pointers, or
  transient IDs.  `compiler.commit` reads `MT_LANG_COMMIT` or `"unknown"`;
  `compiler.version` is the compiler CLI version; target is the selected
  `linux-x86_64`/`windows-x86_64`/`wasm32`.
- **Inspection safety:** uses the same loader/package/dependency resolution as
  check/build, never lowers to C, links, or runs user code, writes nothing to
  the project, emits one JSON document on stdout or empty stdout plus
  structured diagnostics on stderr with exit 1.
- **Dependency inclusion:** root plus transitively loaded non-stdlib/non-prelude
  project modules; compiler stdlib modules are listed as
  `external_modules` and referenced with `external: true`, not expanded.
- **Explicit candidate toolchain:** `toolchain.env` still pins released
  `0.41.0`; candidate selection is opt-in through `MTC_BIN`/candidate flags,
  with matching std verified by a build/run probe and binary SHA-256, commit,
  version, target, and std root recorded in evidence.  Legacy
  `legacy-mtc-parse` and `legacy-descriptor` modes remain for the released pin;
  `compiler-inspect` fails visibly and never falls back or invokes `parse`.
- **CI availability gate:** the workflow only runs when
  `BOBA_INSPECT_SHA`/`boba_ref` names an existing adapter commit; it never
  references an unreachable commit and is not claimed green until hosted.

## Exact clean-checkout reproduction to a running Workshop consumer

From a clean checkout with both milestones available at the revisions above
and the normal host prerequisites (`cc`, Python 3, Valgrind available for the
full pinned verification):

```sh
# 1. Milk Tea checkout at the milestone revision
cd /path/to/MTLang
git checkout work/mtc-inspect-boba
tools/bootstrap.sh --fast                 # checks fixed point and compiler suite
tools/inspect_smoke.sh build/stage2/mtc   # optional focused inspect smoke

# 2. Build the candidate compiler, build/run live-generated Workshop and the
#    other fixtures, then run Boba's normal released-pin verification
tools/boba_inspect_ci.sh \
  --boba-checkout ../BobaEngine \
  --boba-ref 34e8f5e36873ab6ed6ef6dd4ce6ed9fa6d7f99c5 \
  --full-verify
```

`tools/boba_inspect_ci.sh` builds a candidate `mtc` from the verified
bootstrap seed, verifies its std probe and identity, builds Boba's generic CLI
with that candidate, generates descriptors/adapters from live `mtc inspect`
output for temporary copies of Lantern, Orchard, and Workshop, compiles and
runs their runners, and executes `scenario.workshop_baseline` through the
generic CLI/runner boundary.  Its `--full-verify` step additionally runs
`env -u MTC_BIN -u MT_LANG_COMMIT ./tools/verify.sh` in Boba with the released
0.41.0 pin.

Equivalent direct Workshop session after step 1 (explicit candidate selection):

```sh
cd /path/to/MTLang
CANDIDATE="$PWD/tmp/mtc-inspect-candidate"
"$(tools/bootstrap.sh --print-stage0)" build projects/mtc -I . --no-cache -o "$CANDIDATE"

cd /path/to/BobaEngine
BOBA_CANDIDATE_MTC="$CANDIDATE" \
BOBA_CANDIDATE_COMMIT="$(git rev-parse HEAD)" \
python3 tools/compiler_inspect_test.py

# To drive the generated Workshop fixture manually with the candidate:
work="$(mktemp -d tmp/workshop-manual-XXXXXX)"
cp -a examples/workshop/. "$work"/
rm -rf "$work/.boba" "$work/build"
python3 - "$work" <<'PY'
import json, pathlib, sys
p = pathlib.Path(sys.argv[1]) / "boba.project.json"
d = json.loads(p.read_text()); d["metadata_source"] = "compiler-inspect"
p.write_text(json.dumps(d, indent=2, sort_keys=True) + "\n")
PY
MT_LANG_COMMIT="$(git rev-parse HEAD)" "$CANDIDATE" build apps/cli --no-cache -o "$work/boba"
MTC_BIN="$CANDIDATE" "$work/boba" generate --project "$work"
"$CANDIDATE" build "$work" --no-cache -o "$work/build/workshop-runner"
printf '%s\n' '{"protocol":"boba.v1","id":"1","op":"scenario.run","args":{"scenario":"scenario.workshop_baseline"}}' |
  MTC_BIN="$CANDIDATE" "$work/boba" request --project "$work"
```

The JSON response has `"ok": true` and `"result":{"passed":true, ...}`; the
generated runner also answers `--identity` with `"ok": true`.

## Acceptance evidence (local)

Command: `MTLang/tools/boba_inspect_ci.sh --boba-checkout ../BobaEngine`
(candidate built from that checkout; identity recorded in
`MTLang/tmp/boba_inspect_evidence.json`: binary SHA-256
`dc72a36cd63d2105750c723659bad2e25c16831b3d1731ff20438fa021cc2da3`,
commit `6e424a4b178e53491261ff5244d369fa857a801a`, version `0.41.0`,
target `linux-x86_64`, std root `MTLang/std`; Boba head recorded at that run
`e56b97d3a6c3e5ba1967a026b7d9d7a181bc2e85`).

- All 15 integration evidence lines passed: candidate identity/probe;
  candidate-built CLI; live `compiler-inspect` generation with normalized
  business metadata equal to legacy descriptors for Lantern, Orchard,
  Workshop; nonzero ranges and real documentation comments reached all three
  descriptors; clean vs incremental artifacts byte-identical; generated
  runners built, `--identity` passed, and baseline scenarios
  (`scenario.baseline`, `scenario.orchard_baseline`,
  `scenario.workshop_baseline`) passed; imported-module edit caused stale
  rejection then regeneration updated the consumer; attribute removal did not
  survive; broken source failed visibly and preserved good artifacts; wrapper
  log contained `inspect` and no `parse`.
- Boba normal pinned verification (`env -u MTC_BIN -u MT_LANG_COMMIT
  ./tools/verify.sh`): exit 0, `verification OK`; runtime/dev tests 8 files /
  0 failed, cross-package 1 file / 0 failed, sanitizer/Valgrind green.
- Milk Tea: `tools/bootstrap.sh` exit 0 and fixed point
  (`stage2.c == stage3.c`), self suite 29 files / 0 failed; `build/stage2/mtc
  test test/mt -I . --timeout 120 --jobs 4`: 245 files / 0 failed;
  `projects/mtc/test/inspect_test.mt`: 5/5; `tools/inspect_smoke.sh`: OK;
  `golden_cli` 285/285 differ=0; `golden_diag`, `golden_lint`,
  `golden_format` differ=0; `conformance` 87/87; `strict_types_census` 0
  warnings; `split_build --full` ok; `watch_smoke --soak 100` ok; `strict_c`
  ok; `format_lint.sh --check` 993 files clean; `refactor_guard --check
  --strict --ratchet` ok.
- Failures during development were fixed before the final runs (notably old
  mock `components` fixtures, golden/help baseline updates, and refactor
  baseline refresh).  No known failing local check remains.

## Before / after example

Source (`BobaEngine/examples/workshop/src/workshop/schema.mt` lines 20–25):

```mt
## Station enabled state.
@[boba_component(id = "workshop.station", description = "Crafting station enabled state.", label = "Station", version = 1, custom_validation = true)]
public struct Station:
    @[boba_field(id = "station.enabled", label = "Enabled", description = "Whether the station accepts production actions.")]
    @[boba_editable(enabled = true)]
    @[boba_default_bool(value = true)]
    enabled: bool
```

Before (released `legacy-mtc-parse` descriptor): business metadata was present
but `source` was all zeros (`line:0,column:0,end_line:0,end_column:0`) and
`doc` was absent because `mtc parse` prints AST text without comments/spans.

After (live `mtc inspect` → Boba descriptor): the compiler emits the resolved
typed attribute arguments with real ranges and doc (`workshop.schema.Station`
range starts at line 21 column 15, offset 1145; ends line 25 column 18, offset
1373; `doc: "Station enabled state."`; `boba_component` range line 20 columns
3–150 with typed arguments `"workshop.station"`, `"Station"`, `1`, `true`),
and Boba's descriptor carries nonzero `source` spans plus doc for components
and fields.  Normalized business metadata (IDs, labels, descriptions,
defaults, ranges, editability, sensitivity/persistence, references and
actions) is identical to the legacy output; only provenance, source metadata
and derived hashes intentionally differ.

## Compatibility and remaining work

- Released `mtc 0.41.0` still lacks `mtc inspect`; its explicit legacy
  fixture modes remain supported and are reported as legacy/blocked.  No
  silent fallback exists.  `toolchain.env` is unchanged until a compatible
  release is cut by the maintainer.
- Hosted CI is **not run**: pushing the Boba adapter commit to a reachable
  repository and setting `BOBA_INSPECT_SHA` (plus
  `BOBA_INSPECT_REPOSITORY`/secret `BOBA_INSPECT_TOKEN` if private) is the
  remaining external step.  Local proof is complete.
- Remaining program milestones: M2 numeric fidelity/upstream strict JSON,
  M3 filesystem durability/locking, M4 typed serialization, M5
  measurements/handoff.
