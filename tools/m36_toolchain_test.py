#!/usr/bin/env python3
"""M3.6 toolchain layout regression test: installed and vendored bootstrap."""

import os
import pathlib
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
MTC_BIN = pathlib.Path(
    os.environ.get("MTC_BIN", os.path.expanduser("~/.local/opt/mtc/0.39.1/bin/mtc"))
)


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def run_check_toolchain(mtc_path):
    env = os.environ.copy()
    env["MTC_BIN"] = str(mtc_path)
    return subprocess.run(
        [str(ROOT / "scripts/check-toolchain.sh")],
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=env,
    )


def main():
    require(MTC_BIN.exists(), f"MTC_BIN missing: {MTC_BIN}")
    installed = run_check_toolchain(MTC_BIN)
    require(
        installed.returncode == 0,
        f"installed-layout check-toolchain failed: {installed.stdout}\n{installed.stderr}",
    )
    require(
        "minimal stdlib compilation verified" in installed.stdout
        and installed.stdout.count("std: ") == 1,
        f"installed layout did not report resolved std/probe: {installed.stdout}",
    )

    (ROOT / "tmp").mkdir(exist_ok=True)
    temp = pathlib.Path(
        tempfile.mkdtemp(prefix="m36-toolchain-vendor-", dir=ROOT / "tmp")
    )
    try:
        vendor_root = temp / "mt-lang"
        bootstrap = vendor_root / "vendor/bootstrap/linux-x86_64"
        bootstrap.mkdir(parents=True)
        # Copy the real compiler binary and expose std/ only at the checkout
        # ancestor (the vendored bootstrap layout used by CI).
        target_bin = bootstrap / "mtc"
        shutil.copy2(MTC_BIN.resolve(), target_bin)
        target_bin.chmod(0o755)
        probe = MTC_BIN.resolve().parent
        real_std = None
        while True:
            if (probe / "std").is_dir():
                real_std = probe / "std"
                break
            if probe.parent == probe:
                break
            probe = probe.parent
        require(real_std is not None, f"cannot locate std for {MTC_BIN}")
        os.symlink(real_std, vendor_root / "std")
        vendored = run_check_toolchain(target_bin)
        require(
            vendored.returncode == 0,
            f"vendored bootstrap layout check-toolchain failed: {vendored.stdout}\n{vendored.stderr}",
        )
        require(
            f"std: {vendor_root.resolve()}/std" in vendored.stdout
            and "minimal stdlib compilation verified" in vendored.stdout,
            f"vendored layout resolved wrong std: {vendored.stdout}",
        )
        print("ok   - installed layout resolves std and compiles minimal stdlib probe")
        print(
            "ok   - vendored bootstrap layout resolves ancestor std and compiles minimal stdlib probe"
        )
        print("toolchain layout tests OK")
        return 0
    finally:
        shutil.rmtree(temp, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
