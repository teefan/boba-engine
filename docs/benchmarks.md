# M3.5 benchmark baseline (informational)

Measured locally; these are baselines, not CI thresholds. Wall time is `perf_counter` around each process; peak RSS is `/usr/bin/time %M`.

- Host: `Linux 6.18.68-1-MANJARO x86_64`, CPU `Intel(R) Core(TM) i9-9900KF CPU @ 3.60GHz`, memory `32764244 kB`
- Compiler: `mtc 0.39.1` at measurement time for M3.5 (current `toolchain.env` pin: `mtc 0.41.0`; `MTC_BIN` override)
- C compiler: `cc (GCC) 16.2.1 20260810`
- Build profile: debug (default), single-threaded, N=1 sequential
- Sample sizes: light=5, heavy=3; reported values are median and worst observed
- Metadata mode: explicit `legacy-mtc-parse` fixture mode (live `mtc inspect` is blocked in both 0.39.1 and 0.41.0)

## CLI execution

| Metric | Samples | Median | Worst | Peak RSS |
|---|---:|---:|---:|---:|
| CLI cold build (--no-cache, 1 sample) | 1 | 1.471 s | 1.471 s | 144428 KB |
| CLI warm build (cached, 1 sample) | 1 | 1.231 s | 1.231 s | 186692 KB |
| boba CLI invocation (version) | 5 | 1.68 ms | 1.92 ms | 6704 KB |

## Schema discovery and generation

| Metric | Samples | Median | Worst | Peak RSS |
|---|---:|---:|---:|---:|
| Descriptor discovery/load (schema.describe, legacy-mtc-parse) | 5 | 5.83 ms | 6.09 ms | 9900 KB |
| Descriptor + adapter + manifest generation (boba generate) | 5 | 51.23 ms | 58.54 ms | 9824 KB |

## Project and CLI workloads (1000 nodes, sparse components)

| Metric | Samples | Median | Worst | Peak RSS |
|---|---:|---:|---:|---:|
| project.summary | 5 | 16.26 ms | 17.24 ms | 11632 KB |
| property.inspect | 5 | 31.27 ms | 36.20 ms | 13156 KB |
| scenario.run (2-turn baseline, snapshot replay) | 5 | 345.95 ms | 356.85 ms | 27140 KB |
| draft.begin | 5 | 78.46 ms | 82.38 ms | 13580 KB |
| property.set | 5 | 51.93 ms | 53.92 ms | 13604 KB |
| draft.commit | 5 | 169.29 ms | 170.48 ms | 15524 KB |

## Runtime World workloads (1000 nodes, sparse components)

| Metric | Samples | Median | Worst | Peak RSS |
|---|---:|---:|---:|---:|
| scene instantiate | 5 | 24.18 ms | 24.95 ms | 11360 KB |
| component field iteration (3 passes) | 5 | 1.51 ms | 1.55 ms | 11360 KB |
| snapshot create + JSON render | 5 | 6.73 ms | 6.85 ms | 11360 KB |
| snapshot parse + decode + restore | 5 | 10.06 ms | 10.16 ms | 11360 KB |
| entity create + component add (dense) | 5 | 24.22 ms | 25.59 ms | 11360 KB |
| entity destroy (dense) | 5 | 23.35 ms | 23.67 ms | 11360 KB |

## Project and CLI workloads (10000 nodes, sparse components)

| Metric | Samples | Median | Worst | Peak RSS |
|---|---:|---:|---:|---:|
| project.summary | 3 | 101.72 ms | 110.94 ms | 27968 KB |
| property.inspect | 3 | 265.56 ms | 283.00 ms | 44960 KB |
| scenario.run (2-turn baseline, snapshot replay) | 3 | 2443.51 ms | 2537.91 ms | 139904 KB |
| draft.begin | 3 | 475.44 ms | 479.82 ms | 52652 KB |
| property.set | 3 | 344.35 ms | 348.57 ms | 48484 KB |
| draft.commit | 3 | 1113.65 ms | 1162.49 ms | 68388 KB |

## Runtime World workloads (10000 nodes, sparse components)

| Metric | Samples | Median | Worst | Peak RSS |
|---|---:|---:|---:|---:|
| scene instantiate | 3 | 340.74 ms | 344.04 ms | 48672 KB |
| component field iteration (3 passes) | 3 | 15.55 ms | 16.58 ms | 48672 KB |
| snapshot create + JSON render | 3 | 75.85 ms | 76.37 ms | 48672 KB |
| snapshot parse + decode + restore | 3 | 105.50 ms | 107.44 ms | 48672 KB |
| entity create + component add (dense) | 3 | 344.31 ms | 370.88 ms | 48672 KB |
| entity destroy (dense) | 3 | 233.33 ms | 233.41 ms | 48672 KB |

## Memory stability (stress probe, 80 cycles, warm-up 20)

```
stress iters=80 warmup=20 rss_warmup_kb=6628 rss_final_kb=6628 checksum=7840
```
Valgrind Memcheck stress run: `0 bytes in 0 blocks` in use at exit, 0 errors (see `docs/m35-handoff.md`). ASan/UBSan and LeakSanitizer test runs pass with `detect_leaks=1` for runtime, dev, all three example suites, and cross-package tests. Peak RSS above is the process high-water mark; the stress probe reports RSS before and after the post-warm-up cycles to distinguish retained capacity from growth.
