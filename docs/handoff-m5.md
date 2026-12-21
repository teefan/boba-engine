# Milestone 5 handoff — measurements and close-out (Boba Engine)

Date: 2026-12-21.  Status: **locally measured and closed out; no material
regressions found**; hosted CI was not run.  M5 added no Boba source/semantics
changes.

## Repository revisions

| Repository | Branch | M4 implementation revision | M4 docs/handoff revision | M5 report follow-up |
|---|---|---|---|---|
| `teefan/mt-lang` | `work/mtc-inspect-boba` | `3fbc16641a7ffd121a37570ff0f9ce9aad5c27bf` | `4afbcef1` (M4 ledger/handoff) | this documentation commit |
| `teefan/boba-engine` | `work/compiler-inspect-adapter` | `f480f3e464f73c2faddd4774f79fda3a0a9b42e5` | `3705ca7` (M4 handoff) | this report commit |

Released pin `toolchain.env` (`mtc 0.41.0`,
`d5b7b743be3936a4cedad873d2afe397f7a52029`), gameplay save/resource policy,
scenes/ECS/editor behavior, tags and branches were unchanged.  `boba-engine.md`
remains the pre-existing untracked file.

## Changed files

- New `docs/handoff-m5.md` (this report).  No source files changed in Boba for
  M5; `MTLang/docs/handoff-m5.md` is the full measurement report and shared
  design/conditions reference.  Ignored local raw evidence:
  `tmp/m5_measurements.json`, `tmp/m5_measure.py`, `tmp/m5_extra_bench.json`
  (mirrored in Milk Tea `tmp/`).

## Conditions / commands

- Baseline: isolated copy of installed released `mtc 0.41.0`
  (`sha256 6899e759...`, 8,494,488 bytes) with its own std/third_party/cache;
  candidate: fresh release-profile M4 compiler
  (`sha256 cf22f0ce...`, 8,704,504 bytes, +2.47% from inspect modules).  Both
  release profile, same Linux x86_64 host (i9-9900KF, 16 logical CPUs, GCC
  16.2.1), target debug profile, env pinned to 0.41.0/d5b7b743 for both,
  alternating paired order; shared-host load average 3.12→3.39.  No
  performance thresholds/targets are claimed.
- Reproducible high-level commands are listed in
  `MTLang/docs/handoff-m5.md`; Boba's relevant raw commands were:
  - `rm -rf <root>/tmp/mtc-cache; <compiler> build apps/cli --no-cache -o <out>`
    (cold, 5 samples each),
  - `<compiler> build apps/cli -o <out>` (warm init once, then 5 unchanged
    samples; incremental 5 samples after replacing `stdin_text` with a unique
    `stdin_text_m5_<N>` in `apps/cli/src/main.mt`),
  - `<compiler> build apps/cli --no-cache --keep-c <tree> -o <out>/boba`
    (generated C/executable sizes/determinism),
  - `<boba-cli> generate --project examples/workshop` (generated artifact
    hashes),
  - `<compiler> build examples/workshop --no-cache -o
    examples/workshop/build/workshop-runner` (3 samples, cache cleared),
  - reset `examples/workshop/.boba`; `<boba-cli> request --project
    examples/workshop` with `scenario.run` / `scenario.workshop_baseline`
    (5 samples),
  - `<compiler> build tools/runtime_probe --no-cache -o <probe>`, then 5
    samples each of `BOBA_PROBE_MODE=bench BOBA_PROBE_N=1000`,
    `composition-bench`, `resource-bench`, and `BOBA_STRESS_ITERS=80`,
  - `BOBA_STRESS_ITERS=10 valgrind --leak-check=full
    --show-leak-kinds=definite,indirect
    --errors-for-leak-kinds=definite,indirect --error-exitcode=99 <probe>`.

## Results (local)

| Workload / artifact | Baseline | Candidate |
|---|---:|---:|
| `apps/cli` cold wall median (5 samples, range) | 3.9672 s (3.7562–4.2696) | 4.1112 s (3.7664–4.1736) |
| `apps/cli` cold peak RSS | 355,364 KiB median (max 356,196) | 357,516 KiB median (max 357,584) |
| `apps/cli` warm unchanged wall median (5) | 2.4670 s (2.3834–2.6228) | 2.4336 s (2.4051–2.4652) |
| `apps/cli` incremental edit wall median (5) | 2.5083 s (2.3183–2.6720) | 2.4843 s (2.2876–2.6726) |
| `apps/cli` generated C (47 `.c` files) | 9,174,516 bytes | 9,176,928 bytes |
| `apps/cli` executable | 5,605,008 bytes | 5,605,064 bytes |
| `apps/cli` normalized C tree SHA-256 | `88616d272cb74ca5a047be237901a041a37b017bc44e4299e6131c23e1eb7af8` | identical |
| Workshop generated descriptor / adapter / manifest | 3 files with fixed hashes | byte-identical |
| Workshop runner cold wall median (3) | 1.1552 s (1.1473–1.2003) | 1.1694 s (1.1662–1.1797) |
| Workshop runner peak RSS | 117,132 KiB median | 119,088 KiB median |
| Workshop runner executable | 1,328,496 bytes | 1,328,496 bytes |
| `scenario.workshop_baseline` wall median (5) | 0.0911 s (0.0885–0.1684) | 0.0929 s (0.0885–0.1918) |
| Scenario output | 5 runs byte-identical, `sha256 2941ac7c25daf2dfa3622abbc273b5310549edaa7414e7fb33fff2f01db7aa4b` | identical |
| Runtime probe build | 1.3662 s, 140,376 KiB RSS, 1,607,056 bytes | 1.3391 s, 141,992 KiB RSS, 1,607,064 bytes |
| `bench n=1000` wall median (5) / checksum | 0.1057 s / `15000` | 0.1106 s / `15000` |
| `composition-bench` metric set / checksum fields | resolve 4.7702 ms, instantiate 1.0204 ms; instances 64, nodes 129, components 64 | resolve 4.8980 ms, instantiate 1.0051 ms; identical structural values |
| `resource-bench` | attach 14.5819 ms, read 0.4016 ms, checksum 192 | attach 14.7552 ms, read 0.3988 ms, checksum 192 |
| `stress` 80 cycles wall / checksum | 0.1091 s / `16799` | 0.1089 s / `16799` |
| Valgrind stress (10 cycles) | rc 0, 0 bytes in 0 blocks, 0 errors | rc 0, 0 bytes in 0 blocks, 0 errors |

Initial 5-sample `entity_destroy_ms` median (23.13 vs 27.12 ms) was checked with
10 additional alternating paired samples: baseline median 23.6208 ms vs
candidate 23.3595 ms with overlapping ranges and identical checksum, confirming
no regression.  Whole run/probe details and exact raw samples are in
`tmp/m5_measurements.json` and `tmp/m5_extra_bench.json`.

## Regression analysis

- Candidate normalized generated C is byte-identical to baseline for both the
  compiler target and Boba `apps/cli`; raw C/executable differences are only
  embedded compiler-root paths in `#line`/debug info.  Workshop generated
  artifacts and all scenario outputs are byte-identical; runtime probe stable
  fields/checksums match.
- Build timing deltas are small and directionally inconsistent across workloads
  (`apps/cli` cold means +0.1%, warm -2.3%, incremental -0.5%; runner +0.4%),
  within shared-host run variance; peak RSS is +0.4–0.6% on CLI and +1.7% on
  runner builds.  No material regression identified.
- Leak checks: both probes are Valgrind clean; M4 sanitizer runs and pinned
  `verify.sh` sanitizer/Valgrind checks remain green.
- Determinism: no timestamps/pointer values appeared in generated artifacts,
  scenario reports after project reset, or stable runtime checksums.

## Before / after example

Before M5 there was no same-machine baseline/candidate evidence for the Boba
integration.  After M5, the same Workshop input generated byte-identical
descriptor/adapter/manifest files (`sha256 2366ccf5...`, `3d12fa18...`,
`be182468...`) under both compilers, ran the same scenario output
(`2941ac7c...`) with matching runtime checksums (`15000`/`16799`/`192`), and
returned Valgrind-clean probes; all measured timing/size/RSS rows are recorded
above and in `MTLang/docs/handoff-m5.md`.

## Skipped / remaining

- Hosted Boba CI remains unrun; no hosted evidence/links.  Windows/WASM were
  not measured in M5.
- Remaining maintainer work is limited to release/tag/push/merge decisions and
  enabling the already-documented gated hosted CI; no implementation milestone
  remains in the assignment scope.
