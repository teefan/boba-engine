#!/usr/bin/env python3
"""Validate Boba's staged typed-JSON transfer codec with a candidate compiler.

Copies the checkout to a temporary workspace, overlays
`packages/runtime/candidate/boba/runtime/typed_transfer.mt` as a new runtime
module, and runs `tools/typed_json_transfer_test.mt` in normal and sanitizer
builds with the candidate compiler whose standard library ships
`std.json.codec`.

Usage:
    BOBA_CANDIDATE_MTC=/path/to/MTLang/tmp/mtc-inspect-candidate \\
    BOBA_CANDIDATE_COMMIT="$(git -C ../MTLang rev-parse HEAD)" \\
    python3 tools/typed_json_migration_test.py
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


def run(cmd, cwd=None, env=None, timeout=300):
    return subprocess.run(
        cmd,
        cwd=str(cwd or ROOT),
        env=env,
        capture_output=True,
        text=True,
        timeout=timeout,
    )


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
    require(version_proc.returncode == 0, f"candidate version failed: {version_proc.stderr}")
    version_text = version_proc.stdout.strip()
    require(version_text.startswith("mtc "), f"unexpected candidate version: {version_text!r}")
    std_root = resolved.parent
    while std_root.parent != std_root and not (std_root / "std").is_dir():
        std_root = std_root.parent
    require((std_root / "std").is_dir(), f"cannot locate std/ ancestor for {resolved}")
    require(
        (std_root / "std/json/codec.mt").is_file(),
        f"candidate standard library lacks std/json/codec.mt: {std_root}",
    )
    require(
        (std_root / "std/json/strict.mt").is_file(),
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
        ".git", "build", "tmp", ".boba", "__pycache__", "*.pyc", "*.mtdbg.json"
    )
    for name in ("packages", "tools", "toolchain.env"):
        src = ROOT / name
        dst = target / name
        if src.is_dir():
            shutil.copytree(src, dst, ignore=ignores)
        elif src.is_file():
            shutil.copy2(src, dst)


def overlay_candidate_module(workspace):
    source = workspace / "packages/runtime/candidate/boba/runtime/typed_transfer.mt"
    destination = workspace / "packages/runtime/src/boba/runtime/typed_transfer.mt"
    require(source.is_file(), f"missing candidate typed transfer module: {source}")
    require(not destination.exists(), f"refusing to overwrite existing module: {destination}")
    destination.write_bytes(source.read_bytes())


def run_typed_test(candidate, workspace, env, sanitize=False, timeout=180):
    cmd = [
        str(candidate),
        "test",
        "tools/typed_json_transfer_test.mt",
        "-I",
        "packages/runtime/src",
        "--timeout",
        str(timeout),
    ]
    if sanitize:
        cmd.append("--sanitize")
    proc = run(cmd, cwd=workspace, env=env, timeout=timeout + 180)
    require(
        proc.returncode == 0,
        f"typed JSON test failed (sanitize={sanitize}):\n{proc.stdout}\n{proc.stderr}",
    )
    ok_cases = [line for line in proc.stdout.splitlines() if line.startswith("ok   - ")]
    failed = [line for line in proc.stdout.splitlines() if line.startswith("FAIL - ")]
    require(len(ok_cases) > 0, f"no typed JSON test cases ran:\n{proc.stdout}\n{proc.stderr}")
    require(not failed, f"typed JSON failures:\n{proc.stdout}")
    return {
        "sanitize": sanitize,
        "cases": len(ok_cases),
        "failed": len(failed),
        "stdout": proc.stdout,
        "stderr": proc.stderr,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-bin")
    parser.add_argument("--candidate-commit")
    parser.add_argument(
        "--evidence", default=str(ROOT / "tmp/typed_json_migration_evidence.json")
    )
    parser.add_argument("--keep-workspace", action="store_true")
    args = parser.parse_args()

    identity = candidate_identity(args)
    candidate = pathlib.Path(identity["path"])
    (ROOT / "tmp").mkdir(exist_ok=True)
    workspace = pathlib.Path(
        tempfile.mkdtemp(prefix="typed-json-migration-", dir=ROOT / "tmp")
    )
    try:
        copy_workspace(workspace)
        overlay_candidate_module(workspace)
        env = os.environ.copy()
        env.update(
            {
                "MTC_BIN": str(candidate),
                "MT_LANG_COMMIT": identity["commit"],
                "MT_LANG_TARGET": identity["target"],
            }
        )
        normal = run_typed_test(candidate, workspace, env, sanitize=False)
        print(f"ok   - Boba typed JSON transfer test normal: {normal['cases']} cases")
        sanitized = run_typed_test(candidate, workspace, env, sanitize=True)
        print(f"ok   - Boba typed JSON transfer test sanitize: {sanitized['cases']} cases")

        check = run(
            [
                str(candidate),
                "check",
                "packages/runtime/src/boba/runtime/typed_transfer.mt",
                "-I",
                "packages/runtime/src",
            ],
            cwd=workspace,
            env=env,
            timeout=300,
        )
        require(
            check.returncode == 0,
            f"candidate module check failed:\n{check.stdout}\n{check.stderr}",
        )
        print("ok   - boba.runtime.typed_transfer checks clean")

        evidence = {
            "candidate": identity,
            "boba_head": run(["git", "rev-parse", "HEAD"], cwd=ROOT).stdout.strip(),
            "branch": run(["git", "rev-parse", "--abbrev-ref", "HEAD"], cwd=ROOT).stdout.strip(),
            "overlay": "packages/runtime/candidate/boba/runtime/typed_transfer.mt",
            "candidate_module_sha256": sha_file(
                workspace / "packages/runtime/src/boba/runtime/typed_transfer.mt"
            ),
            "test_file_sha256": sha_file(workspace / "tools/typed_json_transfer_test.mt"),
            "normal": {
                "cases": normal["cases"],
                "failed": normal["failed"],
                "stdout": normal["stdout"],
            },
            "sanitize": {
                "cases": sanitized["cases"],
                "failed": sanitized["failed"],
                "stdout": sanitized["stdout"],
            },
            "module_check_stdout": check.stdout.strip(),
        }
        evidence_path = pathlib.Path(args.evidence)
        evidence_path.parent.mkdir(parents=True, exist_ok=True)
        evidence_path.write_text(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
        print(f"ok   - wrote evidence {evidence_path}")
    finally:
        if args.keep_workspace:
            print(f"kept workspace {workspace}")
        else:
            shutil.rmtree(workspace, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except AssertionError as exc:
        print(f"FAIL - {exc}", file=sys.stderr)
        sys.exit(1)
