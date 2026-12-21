#!/usr/bin/env python3
"""M3.5 performance and memory benchmark (informational, not a CI threshold)."""

import json
import os
import pathlib
import platform
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
MTC = os.environ.get("MTC_BIN", os.path.expanduser("~/.local/opt/mtc/0.41.0/bin/mtc"))
BOBA = ROOT / "build" / "boba"
PROBE = ROOT / "build" / "runtime-probe"
LIGHT_SAMPLES = int(os.environ.get("BOBA_BENCH_LIGHT_SAMPLES", "5"))
HEAVY_SAMPLES = int(os.environ.get("BOBA_BENCH_HEAVY_SAMPLES", "3"))


def run_timed(args, input_text=None, cwd=None, env=None):
    time_file = tempfile.NamedTemporaryFile(delete=False, dir=ROOT / "tmp", prefix="time-")
    time_file.close()
    run_env = os.environ.copy()
    run_env["MTC_BIN"] = MTC
    if env:
        run_env.update(env)
    t0 = time.perf_counter()
    proc = subprocess.run(
        ["/usr/bin/time", "-f", "%M", "-o", time_file.name] + list(args),
        input=input_text,
        text=True,
        capture_output=True,
        cwd=str(cwd or ROOT),
        env=run_env,
    )
    wall = time.perf_counter() - t0
    rss_kb = 0
    try:
        lines = pathlib.Path(time_file.name).read_text().strip().splitlines()
        if lines:
            rss_kb = int(lines[-1].strip())
    except Exception:
        pass
    pathlib.Path(time_file.name).unlink(missing_ok=True)
    return proc, wall, rss_kb


def summarize(name, samples, unit="ms"):
    walls = [s["wall"] * 1000.0 if unit == "ms" else s["wall"] for s in samples]
    rss = [s["rss_kb"] for s in samples]
    med = statistics.median(walls)
    worst = max(walls)
    rss_max = max(rss)
    return {
        "name": name,
        "samples": len(samples),
        "median": med,
        "worst": worst,
        "rss_max": rss_max,
        "unit": unit,
    }


def row(result):
    if result["unit"] == "ms":
        med = f"{result['median']:.2f} ms"
        worst = f"{result['worst']:.2f} ms"
    else:
        med = f"{result['median']:.3f} s"
        worst = f"{result['worst']:.3f} s"
    return f"| {result['name']} | {result['samples']} | {med} | {worst} | {result['rss_max']} KB |"


def make_copy(prefix, nodes=0):
    (ROOT / "tmp").mkdir(exist_ok=True)
    target = pathlib.Path(tempfile.mkdtemp(prefix=prefix, dir=ROOT / "tmp"))
    shutil.copytree(ROOT / "examples/lantern", target, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns(".boba", "*.tmp.*"))
    if nodes > 0:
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


def reset_boba(project):
    shutil.rmtree(project / ".boba", ignore_errors=True)


def request_text(op, args=None, **extra):
    payload = {"protocol": "boba.v1", "id": "bench", "op": op}
    if args is not None:
        payload["args"] = args
    payload.update(extra)
    return json.dumps(payload)


def run_cli_request(project, op, args=None, **extra):
    return run_timed([str(BOBA), "request", "--project", str(project)],
                     input_text=request_text(op, args, **extra))


def parse_json_stdout(proc, context):
    try:
        return json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(f"{context}: invalid JSON rc={proc.returncode} stderr={proc.stderr!r}") from exc


def bench_probe(nodes, samples):
    results = {}
    for mode, n_samples in (("bench", samples),):
        for i in range(n_samples):
            proc, wall, rss = run_timed(
                [str(PROBE)], cwd=ROOT,
                env={"BOBA_PROBE_MODE": "bench", "BOBA_PROBE_N": str(nodes)},
            )
            if proc.returncode != 0:
                raise AssertionError(f"runtime probe failed: rc={proc.returncode} stderr={proc.stderr}")
            values = {}
            for token in proc.stdout.strip().split():
                if "=" in token:
                    k, v = token.split("=", 1)
                    values[k] = v
            for key in ("scene_create_ms", "component_read_ms", "snapshot_ms", "restore_ms",
                        "entity_create_ms", "entity_destroy_ms"):
                wall_ms = float(values[key])
                results.setdefault(key, []).append({"wall": wall_ms / 1000.0, "rss_kb": rss})
    return {key: summarize(key, vals) for key, vals in results.items()}


def main():
    require = lambda cond, msg: (_ for _ in ()).throw(AssertionError(msg)) if not cond else None
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    if not PROBE.exists():
        proc = subprocess.run(
            [MTC, "build", "tools/runtime_probe", "--no-cache", "-o", str(PROBE)],
            cwd=str(ROOT), text=True, capture_output=True,
        )
        require(proc.returncode == 0, f"runtime probe build failed: {proc.stdout}\n{proc.stderr}")
    (ROOT / "tmp").mkdir(exist_ok=True)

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
    comp_version = subprocess.run([MTC, "version"], text=True, capture_output=True).stdout.strip()
    samples_note = f"light={LIGHT_SAMPLES}, heavy={HEAVY_SAMPLES}"

    lines = []
    lines.append("# M3.5 benchmark baseline (informational)\n")
    lines.append("Measured locally; these are baselines, not CI thresholds. "
                 "Wall time is `perf_counter` around each process; peak RSS is `/usr/bin/time %M`.\n")
    lines.append(f"- Host: `{uname}`, CPU `{cpu}`, memory `{mem}`")
    lines.append(f"- Compiler: `{comp_version}` (pinned in `toolchain.env`; `MTC_BIN` override)")
    lines.append(f"- C compiler: `{cc}`")
    lines.append("- Build profile: debug (default), single-threaded, N=1 sequential")
    lines.append(f"- Sample sizes: {samples_note}; reported values are median and worst observed")
    lines.append("- Metadata mode: explicit `legacy-mtc-parse` fixture mode (live `mtc inspect` is blocked in 0.41.0)\n")

    # CLI cold/warm compile + process invocation.
    out_bin = ROOT / "tmp" / "bench" / "boba-bench"
    os.makedirs(out_bin.parent, exist_ok=True)
    proc, wall, rss = run_timed([MTC, "build", "apps/cli", "--no-cache", "-o", str(out_bin)])
    lines.append("## CLI execution\n")
    lines.append("| Metric | Samples | Median | Worst | Peak RSS |")
    lines.append("|---|---:|---:|---:|---:|")
    cold_build = {"wall": wall, "rss_kb": rss}
    proc, wall, rss = run_timed([MTC, "build", "apps/cli", "-o", str(out_bin)])
    warm_build = {"wall": wall, "rss_kb": rss}
    lines.append(row(summarize("CLI cold build (--no-cache, 1 sample)", [cold_build], "s")))
    lines.append(row(summarize("CLI warm build (cached, 1 sample)", [warm_build], "s")))
    invoke_samples = []
    for _ in range(LIGHT_SAMPLES):
        proc, wall, rss = run_timed([str(BOBA), "version"])
        invoke_samples.append({"wall": wall, "rss_kb": rss})
    lines.append(row(summarize("boba CLI invocation (version)", invoke_samples)))
    lines.append("")

    # Schema descriptor/adapter generation on a small project copy.
    gen_project = make_copy("bench-gen-")
    try:
        describe_samples = []
        generate_samples = []
        for _ in range(LIGHT_SAMPLES):
            proc, wall, rss = run_cli_request(gen_project, "schema.describe", {"type": "demo.health"})
            require(proc.returncode == 0, f"benchmark describe failed: {proc.stderr}")
            describe_samples.append({"wall": wall, "rss_kb": rss})
            proc, wall, rss = run_timed([str(BOBA), "generate", "--project", str(gen_project)], cwd=ROOT)
            require(proc.returncode == 0, f"benchmark generate failed: {proc.stderr}")
            generate_samples.append({"wall": wall, "rss_kb": rss})
        lines.append("## Schema discovery and generation\n")
        lines.append("| Metric | Samples | Median | Worst | Peak RSS |")
        lines.append("|---|---:|---:|---:|---:|")
        lines.append(row(summarize("Descriptor discovery/load (schema.describe, legacy-mtc-parse)", describe_samples)))
        lines.append(row(summarize("Descriptor + adapter + manifest generation (boba generate)", generate_samples)))
        lines.append("")
    finally:
        shutil.rmtree(gen_project, ignore_errors=True)

    # 1k and 10k project workloads.
    for nodes, sample_count in ((1000, LIGHT_SAMPLES), (10000, HEAVY_SAMPLES)):
        project = make_copy(f"bench-{nodes}-", nodes)
        try:
            lines.append(f"## Project and CLI workloads ({nodes} nodes, sparse components)\n")
            lines.append("| Metric | Samples | Median | Worst | Peak RSS |")
            lines.append("|---|---:|---:|---:|---:|")
            discovery = []
            property_rows = []
            scenario_rows = []
            begin_rows = []
            set_rows = []
            commit_rows = []
            for _ in range(sample_count):
                reset_boba(project)
                proc, wall, rss = run_cli_request(project, "project.summary")
                require(proc.returncode == 0 and parse_json_stdout(proc, "summary").get("ok"), "benchmark summary failed")
                discovery.append({"wall": wall, "rss_kb": rss})
                proc, wall, rss = run_cli_request(project, "property.inspect", {
                    "scene": "scene.lantern", "node": "hero", "component": "vitals", "field": "hp.current",
                })
                require(proc.returncode == 0 and parse_json_stdout(proc, "property.inspect").get("ok"),
                        "benchmark property.inspect failed")
                property_rows.append({"wall": wall, "rss_kb": rss})
                reset_boba(project)
                proc, wall, rss = run_cli_request(project, "scenario.run", {"scenario": "scenario.baseline"})
                result = parse_json_stdout(proc, "scenario.run")
                require(proc.returncode == 0 and result.get("ok") and result["result"]["passed"],
                        "benchmark scenario failed")
                scenario_rows.append({"wall": wall, "rss_kb": rss})

                # Transaction begin/set/commit sample: restore the original scene and remove .boba each time.
                scene_path = project / "content/scenes/lantern.scene.json"
                original_scene = scene_path.read_bytes()
                reset_boba(project)
                proc, wall, rss = run_cli_request(project, "draft.begin", expected_revision="r1")
                begin_data = parse_json_stdout(proc, "draft.begin")
                require(proc.returncode == 0 and begin_data.get("ok"), "benchmark draft.begin failed")
                draft = begin_data["result"]["transaction"]
                begin_rows.append({"wall": wall, "rss_kb": rss})
                proc, wall, rss = run_cli_request(project, "property.set", {
                    "scene": "scene.lantern", "node": "hero", "component": "vitals",
                    "field": "hp.current", "value": 75,
                }, transaction=draft, expected_revision="r1", expected_draft_version=0)
                require(proc.returncode == 0 and parse_json_stdout(proc, "property.set").get("ok"),
                        "benchmark property.set failed")
                set_rows.append({"wall": wall, "rss_kb": rss})
                proc, wall, rss = run_cli_request(project, "draft.commit", transaction=draft,
                                                  expected_revision="r1", expected_draft_version=1)
                require(proc.returncode == 0 and parse_json_stdout(proc, "draft.commit").get("ok"),
                        "benchmark draft.commit failed")
                commit_rows.append({"wall": wall, "rss_kb": rss})
                scene_path.write_bytes(original_scene)
                reset_boba(project)

            lines.append(row(summarize("project.summary", discovery)))
            lines.append(row(summarize("property.inspect", property_rows)))
            lines.append(row(summarize("scenario.run (2-turn baseline, snapshot replay)", scenario_rows)))
            lines.append(row(summarize("draft.begin", begin_rows)))
            lines.append(row(summarize("property.set", set_rows)))
            lines.append(row(summarize("draft.commit", commit_rows)))
            lines.append("")

            probe = bench_probe(nodes, sample_count)
            lines.append(f"## Runtime World workloads ({nodes} nodes, sparse components)\n")
            lines.append("| Metric | Samples | Median | Worst | Peak RSS |")
            lines.append("|---|---:|---:|---:|---:|")
            names = {
                "scene_create_ms": "scene instantiate",
                "component_read_ms": "component field iteration (3 passes)",
                "snapshot_ms": "snapshot create + JSON render",
                "restore_ms": "snapshot parse + decode + restore",
                "entity_create_ms": "entity create + component add (dense)",
                "entity_destroy_ms": "entity destroy (dense)",
            }
            for key in ("scene_create_ms", "component_read_ms", "snapshot_ms", "restore_ms",
                        "entity_create_ms", "entity_destroy_ms"):
                result = dict(probe[key])
                result["name"] = names[key]
                lines.append(row(result))
            lines.append("")
        finally:
            shutil.rmtree(project, ignore_errors=True)

    # Memory stress after warm-up.
    stress = subprocess.run(
        [str(PROBE)], cwd=str(ROOT), text=True, capture_output=True,
        env={**os.environ, "BOBA_STRESS_ITERS": "80"},
    )
    lines.append("## Memory stability (stress probe, 80 cycles, warm-up 20)\n")
    lines.append("```")
    lines.append(stress.stdout.strip())
    lines.append("```")
    lines.append("Valgrind Memcheck stress run: `0 bytes in 0 blocks` in use at exit, 0 errors (see `docs/m35-handoff.md`). "
                 "ASan/UBSan and LeakSanitizer test runs pass with `detect_leaks=1` for runtime, dev, all three example suites, and cross-package tests. "
                 "Peak RSS above is the process high-water mark; the stress probe reports RSS before and after the post-warm-up cycles to distinguish retained capacity from growth.\n")
    return "\n".join(lines).rstrip("\n") + "\n"


if __name__ == "__main__":
    sys.stdout.write(main())
