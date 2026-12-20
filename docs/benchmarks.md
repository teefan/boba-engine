# Commissioned benchmark baseline (informational)

Measured locally; these are baselines, not CI thresholds.

- Host: `Linux 6.18.68-1-MANJARO x86_64`, CPU `Intel(R) Core(TM) i9-9900KF CPU @ 3.60GHz`, memory `32764244 kB`
- Compiler: `mtc 0.39.1` (`/home/teefan/.local/opt/mtc/0.39.1/bin/mtc`)
- C compiler: `cc (GCC) 16.2.1 20260810`
- Build profile: debug (default), N=1 sequential, 3 snapshots per 2-turn scenario

## Compile time

- CLI cold (`--no-cache`): 1.23s wall, max RSS 126800 KB, exit 0
- CLI warm (cached split build): 0.81s wall, max RSS 155756 KB, exit 0
- Discovery `project.summary` (1000 nodes, sparse components): 10.0 ms, max RSS 11156 KB, ok=True
- Scenario 2-turn baseline (1000 nodes, sparse components): 1290.0 ms, 1.6 accepted actions/s, max RSS 27156 KB, passed=True
  (response bytes: 999800, exit 0)
- Discovery `project.summary` (10000 nodes, sparse components): 90.0 ms, max RSS 27184 KB, ok=True
- Scenario 2-turn baseline (10000 nodes, sparse components): 9680.0 ms, 0.2 accepted actions/s, max RSS 141900 KB, passed=True
  (response bytes: 7032010, exit 0)

Allocator high-water and per-allocation tracking were not instrumented in this prototype; max RSS is the process high-water mark reported by `/usr/bin/time`.
