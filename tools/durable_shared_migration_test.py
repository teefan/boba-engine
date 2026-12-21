#!/usr/bin/env python3
"""Validate Boba's staged migration to the shared durable-filesystem module.

The released 0.41.0 pin does not ship `std.fs.durable`, so the default Boba
checkout keeps its pinned `packages/dev/src/boba/dev/io_util.mt`.  This script
copies the repository to a temporary workspace, overlays
`packages/dev/candidate/boba/dev/io_util.mt` (delegating durable/basic-lock
primitives to `std.fs.durable` while preserving Boba fault-injection and error
codes), rebuilds with an explicit candidate compiler, regenerates artifacts and
runs Boba's full verification including the M4.3 crash matrix, reader
isolation, retries, sanitizer sweeps and memory checks.

Usage:
  BOBA_CANDIDATE_MTC=/path/to/MTLang/tmp/mtc-inspect-candidate \
    python3 tools/durable_shared_migration_test.py [--candidate-commit SHA]
"""

import argparse
import hashlib
import json
import os
import pathlib
import re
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


def read_toolchain():
    values = {}
    for line in (ROOT / "toolchain.env").read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip('"')
    return values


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
        version_proc.returncode == 0, f"candidate version failed: {version_proc.stderr}"
    )
    version_text = version_proc.stdout.strip()
    require(
        version_text.startswith("mtc "),
        f"unexpected candidate version: {version_text!r}",
    )
    std_root = find_std_root(resolved)
    require(std_root is not None, f"cannot locate std/ ancestor for {resolved}")
    require(
        (std_root / "fs" / "durable.linux.mt").is_file(),
        f"candidate standard library lacks std/fs/durable.linux.mt: {std_root}",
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
        "docs",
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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-bin")
    parser.add_argument("--candidate-commit")
    parser.add_argument(
        "--evidence", default=str(ROOT / "tmp/durable_shared_migration_evidence.json")
    )
    parser.add_argument("--keep-workspace", action="store_true")
    args = parser.parse_args()

    identity = candidate_identity(args)
    candidate = pathlib.Path(identity["path"])
    pinned = read_toolchain()
    (ROOT / "tmp").mkdir(exist_ok=True)
    workspace = pathlib.Path(
        tempfile.mkdtemp(prefix="durable-shared-migration-", dir=ROOT / "tmp")
    )
    try:
        copy_workspace(workspace)
        overlay_src = workspace / "packages/dev/candidate/boba/dev/io_util.mt"
        overlay_dst = workspace / "packages/dev/src/boba/dev/io_util.mt"
        require(
            overlay_src.is_file(), f"missing candidate io_util adapter: {overlay_src}"
        )
        overlay_dst.write_bytes(overlay_src.read_bytes())

        env = os.environ.copy()
        env["MTC_BIN"] = str(candidate)
        env["MT_LANG_VERSION"] = pinned.get("MT_LANG_VERSION", "0.41.0")
        env["MT_LANG_COMMIT"] = pinned.get("MT_LANG_COMMIT", "unknown")
        env["MT_LANG_TARGET"] = pinned.get("MT_LANG_TARGET", "linux-x86_64")

        build = run(["bash", "tools/build.sh"], cwd=workspace, env=env, timeout=300)
        require(
            build.returncode == 0,
            f"shared-backed Boba build/generate failed:\n{build.stdout}\n{build.stderr[-4000:]}",
        )
        print(
            "ok   - built Boba CLI/runners and regenerated artifacts with candidate compiler"
        )

        verify = run(["bash", "tools/verify.sh"], cwd=workspace, env=env, timeout=600)
        verify_text = verify.stdout + "\n" + verify.stderr
        if verify.returncode != 0:
            raise AssertionError(
                f"shared-backed Boba verification failed (rc={verify.returncode}):\n"
                + verify_text[-8000:]
            )
        require(
            "verification OK" in verify_text,
            "verification output lacks verification OK",
        )
        markers = [
            line.strip()
            for line in verify_text.splitlines()
            if any(
                token in line
                for token in (
                    "verification OK",
                    "m43 transaction cases OK",
                    "m43 transaction demo OK",
                    "durability tests OK",
                    "memory_check OK",
                    "10 test file(s), 0 failed",
                    "6 test file(s), 0 failed",
                    "1 test file(s), 0 failed",
                )
            )
        ]
        test_file_summaries = sorted(
            set(
                m.group(0)
                for m in re.finditer(r"\b\d+ test file\(s\), \d+ failed", verify_text)
            )
        )
        print("ok   - full shared-backed Boba verification passed")
        for marker in markers:
            if marker not in ("verification OK",):
                print(f"       {marker}")

        evidence = {
            "candidate": identity,
            "boba_head": run(["git", "rev-parse", "HEAD"]).stdout.strip(),
            "overlay_sha256": sha_file(
                ROOT / "packages/dev/candidate/boba/dev/io_util.mt"
            ),
            "full_verify_ok": True,
            "markers": markers,
            "test_file_summaries": test_file_summaries,
        }
        evidence_path = pathlib.Path(args.evidence)
        evidence_path.parent.mkdir(parents=True, exist_ok=True)
        evidence_path.write_text(json.dumps(evidence, indent=2, sort_keys=True) + "\n")
        print(f"evidence: {evidence_path}")
        print("ok   - shared durable backend Boba migration validation passed")
        return 0
    finally:
        if args.keep_workspace:
            print(f"kept workspace: {workspace}")
        else:
            shutil.rmtree(workspace, ignore_errors=True)


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        raise SystemExit(1)
