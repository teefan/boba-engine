#!/usr/bin/env python3
"""Informational M0-M3 benchmark: compile, discovery, sparse stress scenes."""

import json
import os
import pathlib
import platform
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
MTC = os.environ.get("MTC_BIN", os.path.expanduser("~/.local/opt/mtc/0.39.1/bin/mtc"))
BOBA = ROOT / "build" / "boba"


def timed_cmd(args, input_text=None, cwd=None):
    args = list(args)
    time_file = tempfile.NamedTemporaryFile(delete=False, dir=ROOT / "tmp", prefix="time-")
    time_file.close()
    t0 = time.perf_counter()
    proc = subprocess.run(
        ["/usr/bin/time", "-f", "%e %M", "-o", time_file.name] + args,
        input=input_text,
        text=True,
        capture_output=True,
        cwd=str(cwd or ROOT),
    )
    wall = time.perf_counter() - t0
    elapsed_s = wall
    max_rss_kb = 0
    try:
        parts = pathlib.Path(time_file.name).read_text().split()
        if len(parts) >= 2:
            elapsed_s = float(parts[0])
            max_rss_kb = int(parts[1])
    except Exception:
        pass
    pathlib.Path(time_file.name).unlink(missing_ok=True)
    return proc, wall, elapsed_s, max_rss_kb


def make_copy(prefix, nodes):
    target = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(ROOT / "examples/lantern", target, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".boba", "*.tmp.*"))
    scene_path = target / "content/scenes/lantern.scene.json"
    scene = json.loads(scene_path.read_text())
    existing = len(scene["nodes"])
    for i in range(existing, nodes):
        scene["nodes"].append({
            "id": f"entity.{i}", "parent": None, "name": f"Entity {i}",
            "enabled": True, "components": [],
        })
    scene_path.write_text(json.dumps(scene, indent=2, sort_keys=True) + "\n")
    return target


def main():
    (ROOT / "tmp").mkdir(exist_ok=True)
    lines = []
    lines.append("# Commissioned benchmark baseline (informational)\n")
    lines.append("Measured locally; these are baselines, not CI thresholds.\n")
    cpu = "unknown"
    try:
        for line in pathlib.Path("/proc/cpuinfo").read_text().splitlines():
            if line.startswith("model name"):
                cpu = line.split(":", 1)[1].strip()
                break
    except Exception:
        pass
    mem = "unknown"
    try:
        for line in pathlib.Path("/proc/meminfo").read_text().splitlines():
            if line.startswith("MemTotal:"):
                mem = line.split(":", 1)[1].strip()
                break
    except Exception:
        pass
    uname = subprocess.run(["uname", "-srm"], text=True, capture_output=True).stdout.strip()
    cc = subprocess.run(["cc", "--version"], text=True, capture_output=True).stdout.splitlines()[0]
    lines.append(f"- Host: `{uname}`, CPU `{cpu}`, memory `{mem}`")
    lines.append(f"- Compiler: `mtc 0.39.1` (`{MTC}`)")
    lines.append(f"- C compiler: `{cc}`")
    lines.append("- Build profile: debug (default), N=1 sequential, 3 snapshots per 2-turn scenario\n")

    lines.append("## Compile time\n")
    os.makedirs(ROOT / "tmp" / "bench", exist_ok=True)
    out_bin = ROOT / "tmp" / "bench" / "boba-bench"
    proc, wall, sec, rss = timed_cmd([MTC, "build", "apps/cli", "--locked", "--no-cache", "-o", str(out_bin)])
    lines.append(f"- CLI cold (`--no-cache`): {sec:.2f}s wall, max RSS {rss} KB, exit {proc.returncode}")
    proc, wall, sec, rss = timed_cmd([MTC, "build", "apps/cli", "--locked", "-o", str(out_bin)])
    lines.append(f"- CLI warm (cached split build): {sec:.2f}s wall, max RSS {rss} KB, exit {proc.returncode}")

    for nodes in (1000, 10000):
        project = make_copy(f"bench-{nodes}-", nodes)
        try:
            req = json.dumps({"protocol": "boba.v1", "id": "disc", "op": "project.summary"})
            proc, wall, sec, rss = timed_cmd(
                [str(BOBA), "request", "--project", str(project)], input_text=req
            )
            ok = False
            try:
                ok = json.loads(proc.stdout).get("ok", False)
            except Exception:
                pass
            lines.append(f"- Discovery `project.summary` ({nodes} nodes, sparse components): "
                         f"{sec*1000:.1f} ms, max RSS {rss} KB, ok={ok}")
            sim_req = json.dumps({
                "protocol": "boba.v1", "id": "sim", "op": "scenario.run",
                "args": {"scenario": "scenario.baseline"},
            })
            proc, wall, sec, rss = timed_cmd(
                [str(BOBA), "request", "--project", str(project)], input_text=sim_req
            )
            ok = False
            turns = 0
            try:
                data = json.loads(proc.stdout)
                ok = data.get("ok", False) and data.get("result", {}).get("passed", False)
                turns = data.get("result", {}).get("metrics", {}).get("accepted", 0)
            except Exception:
                pass
            rate = (turns / sec) if sec > 0 else 0.0
            lines.append(f"- Scenario 2-turn baseline ({nodes} nodes, sparse components): "
                         f"{sec*1000:.1f} ms, {rate:.1f} accepted actions/s, max RSS {rss} KB, passed={ok}")
            lines.append(f"  (response bytes: {len(proc.stdout)}, exit {proc.returncode})")
        finally:
            shutil.rmtree(project, ignore_errors=True)
    lines.append("\nAllocator high-water and per-allocation tracking were not instrumented in this "
                 "prototype; max RSS is the process high-water mark reported by `/usr/bin/time`.")
    return "\n".join(lines) + "\n"


if __name__ == "__main__":
    sys.stdout.write(main())
