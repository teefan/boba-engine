#!/usr/bin/env python3
"""M3.6 stale committed generated-artifact detection tests."""

import json
import os
import pathlib
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
BOBA = ROOT / "build" / "boba"


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def run_check(root):
    return subprocess.run(
        [str(ROOT / "scripts/check-generated.sh"), str(root), str(BOBA)],
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=os.environ.copy(),
    )


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    (ROOT / "tmp").mkdir(exist_ok=True)
    root = pathlib.Path(
        tempfile.mkdtemp(prefix="m36-stale-generated-", dir=ROOT / "tmp")
    )
    try:
        for project in ("lantern", "orchard", "workshop"):
            shutil.copytree(
                ROOT / "examples" / project,
                root / "examples" / project,
                dirs_exist_ok=True,
                ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
            )
        shutil.copytree(
            ROOT / "packages/runtime",
            root / "packages/runtime",
            ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
        )
        shutil.copy2(ROOT / "toolchain.env", root / "toolchain.env")
        clean = run_check(root)
        require(
            clean.returncode == 0,
            f"fresh generated artifacts rejected: {clean.stdout}\n{clean.stderr}",
        )
        require(
            "committed generated artifacts OK" in clean.stdout,
            f"missing success diagnostic: {clean.stdout}",
        )

        # Deliberately stale committed descriptor.
        descriptor = root / "examples/lantern/schemas/lantern.descriptor.json"
        original_descriptor = descriptor.read_bytes()
        stale_descriptor = json.loads(original_descriptor.decode())
        stale_descriptor["components"][0]["description"] = "Deliberately stale"
        stale_bytes = (
            json.dumps(stale_descriptor, indent=2, sort_keys=True) + "\n"
        ).encode()
        descriptor.write_bytes(stale_bytes)
        stale = run_check(root)
        require(
            stale.returncode != 0,
            "deliberately stale committed descriptor was accepted",
        )
        combined = stale.stdout + stale.stderr
        require(
            "stale" in combined and "examples/lantern" in combined,
            f"stale descriptor diagnostic not actionable: {combined}",
        )
        require(
            descriptor.read_bytes() == stale_bytes,
            "stale descriptor check did not preserve the committed stale file",
        )
        descriptor.write_bytes(original_descriptor)

        # Deliberately stale committed generated adapter.
        adapter = root / "examples/orchard/src/orchard/generated_adapter.mt"
        original_adapter = adapter.read_bytes()
        stale_adapter = (
            original_adapter + b"\n## deliberately stale generated adapter\n"
        )
        adapter.write_bytes(stale_adapter)
        stale2 = run_check(root)
        require(
            stale2.returncode != 0,
            "deliberately stale committed adapter was accepted",
        )
        combined2 = stale2.stdout + stale2.stderr
        require(
            "stale" in combined2 and "examples/orchard" in combined2,
            f"stale adapter diagnostic not actionable: {combined2}",
        )
        require(
            adapter.read_bytes() == stale_adapter,
            "stale adapter check did not preserve the committed stale file",
        )
        adapter.write_bytes(original_adapter)
        restored = run_check(root)
        require(
            restored.returncode == 0,
            f"restored generated artifacts rejected: {restored.stderr}",
        )
        print(
            "ok   - fresh generated artifacts pass pre-regeneration consistency check"
        )
        print(
            "ok   - deliberately stale committed descriptor and adapter fail with diagnostics"
        )
        print("stale generated artifact tests OK")
        return 0
    finally:
        shutil.rmtree(root, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
