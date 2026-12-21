#!/usr/bin/env python3
"""Validate the shared strict JSON backend against Boba's pinned backend.

The released toolchain pin (0.41.0) does not ship `std.json.strict`, so the
default Boba runtime keeps the compatibility implementation in
`packages/runtime/src/boba/runtime/json.mt`.  This script copies the checkout
to a temporary workspace, overlays
`packages/runtime/candidate/boba/runtime/json.mt` (the adapter delegating to
`std.json.strict`) in place of the default backend, and proves with an explicit
candidate compiler that:

  * history/JSON fixtures parse and render identically under both backends;
  * edge numeric, Unicode, integer-range and error fixtures match;
  * the full runtime/dev/example/cross-package test suites pass with the shared
    backend and unchanged Boba tests;
  * Valgrind reports no leaks/errors for the shared-backed runtime probe.

Requires a candidate compiler whose matching standard library contains
`std/json/strict.mt`.  Usage:

  BOBA_CANDIDATE_MTC=/path/to/MTLang/tmp/mtc-inspect-candidate \\
    python3 tools/json_shared_migration_test.py [--candidate-commit SHA]
"""

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def sha_file(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def run(cmd, cwd=None, env=None, timeout=300, binary=False, input_text=None):
    return subprocess.run(
        cmd,
        cwd=str(cwd or ROOT),
        env=env,
        input=input_text,
        capture_output=True,
        text=not binary,
        timeout=timeout,
    )


def pinned_toolchain():
    script = (
        'source "$1/toolchain.env" && '
        'printf "%s\\n" "$MTC_BIN" "$MT_LANG_VERSION" "$MT_LANG_COMMIT" "$MT_LANG_TARGET"'
    )
    proc = run(["bash", "-c", script, "_", str(ROOT)])
    require(proc.returncode == 0, f"cannot read toolchain.env: {proc.stderr}")
    lines = proc.stdout.splitlines()
    require(len(lines) >= 4, "toolchain.env did not yield four values")
    return {
        "MTC_BIN": lines[0],
        "MT_LANG_VERSION": lines[1],
        "MT_LANG_COMMIT": lines[2],
        "MT_LANG_TARGET": lines[3],
    }


def find_std_root(candidate):
    probe = candidate.resolve().parent
    while True:
        std_dir = probe / "std"
        if std_dir.is_dir():
            return std_dir
        if probe.parent == probe:
            return None
        probe = probe.parent


def candidate_identity(args):
    candidate = pathlib.Path(
        args.candidate_bin or os.environ.get("BOBA_CANDIDATE_MTC") or ""
    ).expanduser()
    require(
        str(candidate) != "" and candidate.exists(),
        "candidate compiler missing: pass --candidate-bin or set BOBA_CANDIDATE_MTC",
    )
    require(os.access(candidate, os.X_OK), f"candidate not executable: {candidate}")
    resolved = candidate.resolve()
    version_proc = run([str(resolved), "version"])
    require(
        version_proc.returncode == 0,
        f"candidate version failed: {version_proc.stderr}",
    )
    version_text = version_proc.stdout.strip()
    require(
        version_text.startswith("mtc "),
        f"unexpected candidate version output: {version_text!r}",
    )
    std_root = find_std_root(resolved)
    require(std_root is not None, f"cannot locate std/ ancestor for {resolved}")
    require(
        (std_root / "json" / "strict.mt").is_file(),
        f"candidate standard library lacks std/json/strict.mt: {std_root}",
    )
    commit = (
        args.candidate_commit
        or os.environ.get("BOBA_CANDIDATE_COMMIT")
        or os.environ.get("MT_LANG_COMMIT")
        or "unknown"
    )
    return {
        "path": str(resolved),
        "sha256": sha_file(resolved),
        "version": version_text[len("mtc ") :],
        "commit": commit,
        "target": "linux-x86_64",
        "std_root": str(std_root),
    }


def copy_workspace(target):
    ignores = shutil.ignore_patterns(
        ".git",
        "build",
        "tmp",
        ".boba",
        "__pycache__",
        "*.pyc",
        "*.mtdbg.json",
    )
    for name in (
        "packages",
        "apps",
        "examples",
        "tests",
        "tools",
        "schemas",
        "scripts",
        "README.md",
        "toolchain.env",
    ):
        src = ROOT / name
        dst = target / name
        if src.is_dir():
            shutil.copytree(src, dst, ignore=ignores)
        elif src.is_file():
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)


def overlays_shared_backend(workspace):
    source = workspace / "packages/runtime/candidate/boba/runtime/json.mt"
    destination = workspace / "packages/runtime/src/boba/runtime/json.mt"
    require(source.is_file(), f"missing candidate adapter: {source}")
    destination.write_bytes(source.read_bytes())


def build_probe(compiler, workspace, output, env, extra_roots=None):
    cmd = [
        str(compiler),
        "build",
        "tools/json_shared_probe",
        "--no-cache",
        "-o",
        str(output),
    ]
    if extra_roots:
        for root in extra_roots:
            cmd.extend(["-I", str(root)])
    proc = run(cmd, cwd=workspace, env=env, timeout=300)
    require(
        proc.returncode == 0,
        f"probe build failed for {compiler}: {proc.stdout}\n{proc.stderr}",
    )


def probe_output(probe, fixture, env):
    proc = run([str(probe), str(fixture)], env=env, timeout=60)
    require(
        proc.returncode == 0,
        f"probe failed on {fixture}: rc={proc.returncode} {proc.stderr}",
    )
    return proc.stdout


def write_edges(directory):
    directory.mkdir(parents=True, exist_ok=True)
    edges = {
        "valid_numbers.json": (
            '{"z":1.23456789,"a":[1.0,-0.0,0.0,1e3,1e20,9007199254740993,'
            '9223372036854775807,-9223372036854775808],"b":true,"n":null}'
        ),
        "valid_strings.json": (
            '{"s":"Aé😀\\u0000B\\n\\t\\"\\\\/","日本語":"héllo","":[]}'
        ),
        "valid_escaped_keys.json": '{"😀":1,"é":2,"a":3,"Z":4,"":5}',
        "valid_empty.json": '{"e":{},"a":[]}',
    }
    errors = {
        "err_duplicate.json": '{"a":1,"\\u0061":2}',
        "err_overflow.json": "9223372036854775808",
        "err_underflow.json": "-9223372036854775809",
        "err_float_overflow.json": "1e999",
        "err_escape.json": '  "\\x"',
        "err_unicode_hex.json": '"\\u12"',
        "err_high_surrogate.json": '"\\ud800"',
        "err_low_surrogate.json": '"\\udc00"',
        "err_trailing.json": "[1] trailing",
        "err_trailing_comma.json": "[1,]",
        "err_object_trailing_comma.json": '{"a":1,}',
        "err_leading_zero.json": "01",
        "err_depth.json": "[" * 65 + "1" + "]" * 65,
        "err_multiline.json": "[\n  1,\n  x\n]",
    }
    paths = []
    for name, text in list(edges.items()) + list(errors.items()):
        path = directory / name
        path.write_text(text)
        paths.append((name, path))
    return paths


def compare_fixtures(old_probe, new_probe, fixtures, old_env, new_env):
    identical = 0
    differences = []
    for name, path in fixtures:
        old_output = probe_output(old_probe, path, old_env)
        new_output = probe_output(new_probe, path, new_env)
        if old_output == new_output:
            identical += 1
        else:
            differences.append({"name": name, "old": old_output, "new": new_output})
    return identical, differences


def count_test_cases(text):
    return sum(
        1
        for line in text.splitlines()
        if line.startswith("ok   - ") or line.startswith("FAIL - ")
    )


def run_test_suite(candidate, workspace, env, target, extra_roots=None, timeout=180):
    cmd = [str(candidate), "test", target, "--timeout", str(timeout)]
    if extra_roots:
        for root in extra_roots:
            cmd.extend(["-I", str(root)])
    proc = run(cmd, cwd=workspace, env=env, timeout=timeout + 120)
    require(
        proc.returncode == 0,
        f"shared-backed test suite failed for {target}:\n{proc.stdout}\n{proc.stderr}",
    )
    cases = count_test_cases(proc.stdout)
    require(cases > 0, f"no test cases ran for {target}")
    failed = sum(1 for line in proc.stdout.splitlines() if line.startswith("FAIL - "))
    require(failed == 0, f"{failed} failed cases in {target}")
    return {"target": target, "cases": cases, "failed": failed}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-bin")
    parser.add_argument("--candidate-commit")
    parser.add_argument(
        "--evidence", default=str(ROOT / "tmp/json_shared_migration_evidence.json")
    )
    parser.add_argument("--keep-workspace", action="store_true")
    args = parser.parse_args()

    identity = candidate_identity(args)
    candidate = pathlib.Path(identity["path"])
    (ROOT / "tmp").mkdir(exist_ok=True)
    workspace = pathlib.Path(
        tempfile.mkdtemp(prefix="json-shared-migration-", dir=ROOT / "tmp")
    )
    work_tmp = pathlib.Path(
        tempfile.mkdtemp(prefix="json-shared-probes-", dir=ROOT / "tmp")
    )
    try:
        copy_workspace(workspace)
        overlays_shared_backend(workspace)

        pinned = pinned_toolchain()
        old_env = os.environ.copy()
        for key in ("MTC_BIN", "MT_LANG_COMMIT"):
            old_env.pop(key, None)
        old_env.update(pinned)
        new_env = os.environ.copy()
        new_env.update(
            {
                "MTC_BIN": str(candidate),
                "MT_LANG_COMMIT": identity["commit"],
                "MT_LANG_TARGET": identity["target"],
            }
        )

        require(
            (ROOT / "packages/runtime/src/boba/runtime/json.mt").is_file(),
            "pinned compatibility JSON backend missing",
        )
        old_probe = work_tmp / "json-probe-old"
        new_probe = work_tmp / "json-probe-shared"
        build_probe(pinned["MTC_BIN"], ROOT, old_probe, old_env)
        print(
            "ok   - built pinned compatibility probe with "
            f"{pinned['MTC_BIN']} ({pinned['MT_LANG_VERSION']})"
        )
        build_probe(candidate, workspace, new_probe, new_env)
        print(
            "ok   - built shared-backend probe with candidate "
            f"{identity['version']} commit={identity['commit']} sha256={identity['sha256']}"
        )

        tracked = run(
            ["git", "ls-files", "*.json"],
            cwd=ROOT,
        )
        require(tracked.returncode == 0, f"git ls-files failed: {tracked.stderr}")
        historical = []
        for rel in tracked.stdout.splitlines():
            path = ROOT / rel
            if path.is_file():
                historical.append((rel, path))
        require(len(historical) > 0, "no tracked JSON fixtures found")
        identical, differences = compare_fixtures(
            old_probe, new_probe, historical, old_env, new_env
        )
        require(
            not differences,
            f"historical JSON differences: {differences[:3]}",
        )
        print(
            f"ok   - {identical}/{len(historical)} tracked JSON files parse/render identically"
        )

        edge_paths = write_edges(work_tmp / "edges")
        edge_valid = [item for item in edge_paths if item[0].startswith("valid_")]
        edge_errors = [item for item in edge_paths if item[0].startswith("err_")]
        valid_identical, valid_diff = compare_fixtures(
            old_probe, new_probe, edge_valid, old_env, new_env
        )
        require(not valid_diff, f"edge valid fixture differences: {valid_diff}")
        print(f"ok   - {valid_identical}/{len(edge_valid)} edge fixtures match")
        error_identical, error_diff = compare_fixtures(
            old_probe, new_probe, edge_errors, old_env, new_env
        )
        require(not error_diff, f"error fixture differences: {error_diff}")
        print(f"ok   - {error_identical}/{len(edge_errors)} error fixtures match")

        suites = []
        suites.append(run_test_suite(candidate, workspace, new_env, "packages/runtime"))
        suites.append(run_test_suite(candidate, workspace, new_env, "packages/dev"))
        suites.append(
            run_test_suite(
                candidate,
                workspace,
                new_env,
                "tests",
                extra_roots=[
                    workspace / "packages/runtime/src",
                    workspace / "packages/dev/src",
                ],
            )
        )
        for example in ("lantern", "orchard", "workshop"):
            suites.append(
                run_test_suite(candidate, workspace, new_env, f"examples/{example}")
            )
        print(
            "ok   - shared-backed Boba suites passed: "
            + ", ".join(f"{s['target']}={s['cases']}" for s in suites)
        )

        probe_binary = work_tmp / "runtime-probe-shared"
        build = run(
            [
                str(candidate),
                "build",
                "tools/runtime_probe",
                "--no-cache",
                "-o",
                str(probe_binary),
            ],
            cwd=workspace,
            env=new_env,
            timeout=300,
        )
        require(
            build.returncode == 0,
            f"shared-backed runtime probe build failed: {build.stdout}\n{build.stderr}",
        )
        valgrind_check = {"available": False, "ok": False, "evidence": "unavailable"}
        if shutil.which("valgrind"):
            valgrind_check["available"] = True
            mem_env = new_env.copy()
            mem_env["BOBA_STRESS_ITERS"] = "10"
            mem = run(
                [
                    "valgrind",
                    "--leak-check=full",
                    "--show-leak-kinds=definite,indirect",
                    "--errors-for-leak-kinds=definite,indirect",
                    "--error-exitcode=99",
                    str(probe_binary),
                ],
                cwd=workspace,
                env=mem_env,
                timeout=300,
            )
            stderr_text = mem.stderr
            require(
                mem.returncode == 0 and "All heap blocks were freed" in stderr_text,
                f"shared-backed Valgrind check failed rc={mem.returncode}:\n{stderr_text[-4000:]}",
            )
            summary = [
                line.strip()
                for line in stderr_text.splitlines()
                if "ERROR SUMMARY" in line or "All heap blocks were freed" in line
            ]
            valgrind_check["ok"] = True
            valgrind_check["evidence"] = " | ".join(summary)
            print(
                "ok   - shared-backed runtime probe Valgrind clean: "
                + valgrind_check["evidence"]
            )
        else:
            print("skip - valgrind unavailable for shared-backed memory check")

        # Exercise a real Boba application through the shared JSON backend:
        # build the generic CLI, regenerate Workshop's legacy metadata artifacts
        # against the candidate compiler, build its runner, and run the baseline
        # scenario through the trusted runner boundary.
        shared_cli = work_tmp / "boba-shared-cli"
        cli_build = run(
            [str(candidate), "build", "apps/cli", "--no-cache", "-o", str(shared_cli)],
            cwd=workspace,
            env=new_env,
            timeout=300,
        )
        require(
            cli_build.returncode == 0,
            f"shared-backed generic CLI build failed: {cli_build.stdout}\n{cli_build.stderr}",
        )
        generate = run(
            [str(shared_cli), "generate", "--project", "examples/workshop"],
            cwd=workspace,
            env=new_env,
            timeout=300,
        )
        require(
            generate.returncode == 0,
            f"shared-backed Workshop generate failed: {generate.stdout}\n{generate.stderr}",
        )
        runner = workspace / "examples/workshop/build/workshop-runner"
        runner_build = run(
            [
                str(candidate),
                "build",
                "examples/workshop",
                "--no-cache",
                "-o",
                str(runner),
            ],
            cwd=workspace,
            env=new_env,
            timeout=300,
        )
        require(
            runner_build.returncode == 0,
            f"shared-backed Workshop runner build failed: {runner_build.stdout}\n{runner_build.stderr}",
        )
        scenario_request = json.dumps(
            {
                "protocol": "boba.v1",
                "id": "shared-json",
                "op": "scenario.run",
                "args": {"scenario": "scenario.workshop_baseline"},
            }
        )
        scenario = run(
            [
                str(shared_cli),
                "request",
                "--project",
                "examples/workshop",
            ],
            cwd=workspace,
            env=new_env,
            input_text=scenario_request,
            timeout=300,
        )
        try:
            scenario_data = json.loads(scenario.stdout)
        except Exception as exc:
            raise AssertionError(
                f"shared-backed Workshop scenario returned non-JSON: "
                f"rc={scenario.returncode} stdout={scenario.stdout!r} stderr={scenario.stderr!r}"
            ) from exc
        require(
            scenario.returncode == 0
            and scenario_data.get("ok") is True
            and scenario_data.get("result", {}).get("passed") is True,
            f"shared-backed Workshop scenario failed: {scenario_data}",
        )
        print("ok   - shared-backed Workshop runner ran scenario.workshop_baseline")

        evidence = {
            "shared_e2e_workshop_scenario": True,
            "candidate": identity,
            "boba_head": run(["git", "rev-parse", "HEAD"]).stdout.strip(),
            "wrapper_sha256": sha_file(
                ROOT / "packages/runtime/candidate/boba/runtime/json.mt"
            ),
            "historical_json_files": len(historical),
            "historical_identical": identical,
            "edge_valid_identical": valid_identical,
            "edge_error_identical": error_identical,
            "suite_cases": suites,
            "valgrind": valgrind_check,
        }
        evidence_path = pathlib.Path(args.evidence)
        evidence_path.parent.mkdir(parents=True, exist_ok=True)
        evidence_path.write_text(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
        print(f"evidence: {evidence_path}")
        print("ok   - shared strict JSON migration validation passed")
        return 0
    finally:
        if args.keep_workspace:
            print(f"kept workspace: {workspace}")
            print(f"kept probes: {work_tmp}")
        else:
            shutil.rmtree(workspace, ignore_errors=True)
            shutil.rmtree(work_tmp, ignore_errors=True)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        raise SystemExit(1)
