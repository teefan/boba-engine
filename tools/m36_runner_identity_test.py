#!/usr/bin/env python3
"""M3.6 reproducible gameplay runner build identity regression tests."""

import hashlib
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


def toolchain_env():
    values = {}
    for line in (ROOT / "toolchain.env").read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip('"')
    env = os.environ.copy()
    env["MT_LANG_VERSION"] = values["MT_LANG_VERSION"]
    env["MT_LANG_COMMIT"] = values["MT_LANG_COMMIT"]
    env["MT_LANG_TARGET"] = values["MT_LANG_TARGET"]
    env["MTC_BIN"] = os.environ.get(
        "MTC_BIN",
        str(pathlib.Path.home() / ".local/opt/mtc/0.39.1/bin/mtc"),
    )
    return env


ENV = toolchain_env()
MTC_BIN = pathlib.Path(ENV["MTC_BIN"])
TOOLCHAIN_VALUES = {}
for _line in (ROOT / "toolchain.env").read_text().splitlines():
    _line = _line.strip()
    if _line and not _line.startswith("#") and "=" in _line:
        _k, _v = _line.split("=", 1)
        TOOLCHAIN_VALUES[_k.strip()] = _v.strip().strip('"')


def sha(path):
    return hashlib.sha256(pathlib.Path(path).read_bytes()).hexdigest()


def cli_request(project, op, args=None, env=None):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    run_env = ENV.copy()
    if env:
        run_env.update(env)
    proc = subprocess.run(
        [str(BOBA), "request", "--project", str(project)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=run_env,
    )
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"non-JSON CLI output for {op}: rc={proc.returncode} stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def generate(project):
    return subprocess.run(
        [str(BOBA), "generate", "--project", str(project)],
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=ENV,
    )


def build_runner(project):
    proc = subprocess.run(
        [
            str(MTC_BIN),
            "build",
            str(project),
            "--no-cache",
            "-o",
            str(project / "build/workshop-runner"),
        ],
        text=True,
        capture_output=True,
        cwd=str(ROOT),
        env=ENV,
    )
    require(
        proc.returncode == 0,
        f"workshop runner build failed: {proc.stdout}\n{proc.stderr}",
    )


def replay(project, actions=None):
    if actions is None:
        actions = [{"action": "AddMaterial"}]
    rc, data = cli_request(
        project,
        "runtime.replay",
        {"scene": "scene.workshop", "seed": 0, "actions": actions},
    )
    wood = None
    if data.get("ok"):
        for node in data["result"]["final_state"]["nodes"]:
            for comp in node.get("components", []):
                if comp.get("type") == "workshop.inventory":
                    wood = comp["fields"]["inventory.wood"]
    return rc, data, wood


def expect_stale(project, context):
    rc, data, _ = replay(project)
    require(rc != 0 and not data.get("ok"), f"{context}: stale runner was accepted")
    diags = data.get("diagnostics") or []
    require(
        diags and diags[0].get("code") == "BOBA_RUNNER_MISMATCH",
        f"{context}: expected structured BOBA_RUNNER_MISMATCH, got {data}",
    )
    require(
        bool(diags[0].get("message")),
        f"{context}: stale rejection lacks actionable message",
    )
    return diags[0]


def manifest(project):
    return json.loads((project / "generated/adapter_manifest.json").read_text())


def schema_fp(project):
    rc, data = cli_request(project, "project.summary")
    require(rc == 0 and data.get("ok"), f"project.summary failed: {data}")
    return data["result"]["fingerprints"]["schema"], data["result"]["metadata"][
        "implementation_fingerprint"
    ]


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    require(MTC_BIN.exists(), f"MTC_BIN missing: {MTC_BIN}")
    require(
        (ROOT / "examples/workshop/build/workshop-runner").exists(),
        "workshop runner missing; run tools/build.sh",
    )
    cli_hash = sha(BOBA)
    env = TOOLCHAIN_VALUES
    (ROOT / "tmp").mkdir(exist_ok=True)
    workspace = pathlib.Path(
        tempfile.mkdtemp(prefix="m36-runner-id-", dir=ROOT / "tmp")
    )
    try:
        shutil.copytree(
            ROOT / "packages/runtime",
            workspace / "packages/runtime",
            ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
        )
        project = workspace / "examples/workshop"
        shutil.copytree(
            ROOT / "examples/workshop",
            project,
            ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
        )
        for path in (
            project / "schemas/workshop.descriptor.json",
            project / "src/workshop/generated_adapter.mt",
            project / "generated/adapter_manifest.json",
        ):
            if path.exists():
                path.unlink()

        gen = generate(project)
        require(gen.returncode == 0, f"initial clean generate failed: {gen.stderr}")
        build_runner(project)
        require(sha(BOBA) == cli_hash, "generic CLI changed during runner prep")

        rc, data, wood = replay(project)
        require(
            rc == 0 and data.get("ok") and wood == 1, f"baseline replay failed: {data}"
        )
        base_manifest = manifest(project)
        base_schema_fp = base_manifest["schema_fingerprint"]
        base_runner_fp = base_manifest["runner_fingerprint"]
        base_impl_fp = base_manifest["implementation_fingerprint"]
        require(len(base_impl_fp) == 64, "implementation fingerprint missing")

        # 1. Modify actual gameplay rule without changing schema.
        rules_path = project / "src/workshop/rules.mt"
        rules_text = rules_path.read_text()
        require("inventory.wood + 1" in rules_text, "workshop AddMaterial rule missing")
        rules_path.write_text(
            rules_text.replace("inventory.wood + 1", "inventory.wood + 2", 1)
        )
        summary_schema, summary_impl = schema_fp(project)
        require(
            summary_schema == base_schema_fp,
            "schema fingerprint changed for rules-only edit",
        )
        require(
            summary_impl != base_impl_fp, "implementation fingerprint did not change"
        )

        expect_stale(project, "rules edit before regenerate")

        gen = generate(project)
        require(
            gen.returncode == 0, f"regenerate after rules edit failed: {gen.stderr}"
        )
        after_manifest = manifest(project)
        require(
            after_manifest["schema_fingerprint"] == base_schema_fp,
            "schema fingerprint changed after rules-only regenerate",
        )
        require(
            after_manifest["implementation_fingerprint"] != base_impl_fp,
            "manifest implementation fingerprint did not update",
        )
        require(
            after_manifest["runner_fingerprint"] != base_runner_fp,
            "manifest runner build identity did not update",
        )
        require(sha(BOBA) == cli_hash, "generic CLI changed during game regenerate")

        # Schema-compatible but old executable must still be rejected.
        stale_binary = expect_stale(project, "old runner binary after regenerate")
        require(
            "identity" in stale_binary["message"].lower()
            or "rebuild" in stale_binary["message"].lower(),
            f"stale-binary message not actionable: {stale_binary}",
        )

        build_runner(project)
        rc, data, wood = replay(project)
        require(
            rc == 0 and data.get("ok") and wood == 2,
            f"changed rule did not execute: {data}",
        )
        require(sha(BOBA) == cli_hash, "generic CLI changed after game runner rebuild")

        # 2. Stale imported game module.
        tuning_path = project / "src/workshop/tuning.mt"
        tuning_path.write_text(
            "## Local imported gameplay tuning module.\n\n"
            "public function material_step() -> int:\n"
            "    return 1\n"
        )
        rules_text = rules_path.read_text()
        rules_text = "import workshop.tuning as tuning\n" + rules_text.replace(
            "inventory.wood + 2", "inventory.wood + tuning.material_step()", 1
        )
        rules_path.write_text(rules_text)
        gen = generate(project)
        require(
            gen.returncode == 0, f"generate with imported module failed: {gen.stderr}"
        )
        build_runner(project)
        rc, data, wood = replay(project)
        require(
            rc == 0 and data.get("ok") and wood == 1,
            f"imported module baseline failed: {data}",
        )

        tuning_path.write_text(
            "## Local imported gameplay tuning module.\n\n"
            "public function material_step() -> int:\n"
            "    return 2\n"
        )
        expect_stale(project, "imported gameplay module edit")
        gen = generate(project)
        require(
            gen.returncode == 0,
            f"generate after imported module edit failed: {gen.stderr}",
        )
        expect_stale(project, "old runner after imported module regenerate")
        build_runner(project)
        rc, data, wood = replay(project)
        require(
            rc == 0 and data.get("ok") and wood == 2,
            f"changed imported module did not execute: {data}",
        )

        # 3. Stale transitive runtime dependency source.
        runtime_errors = workspace / "packages/runtime/src/boba/runtime/errors.mt"
        runtime_errors.write_text(
            runtime_errors.read_text()
            + "\n## m36 transitive runtime dependency change\n"
        )
        expect_stale(project, "runtime dependency source edit")
        gen = generate(project)
        require(
            gen.returncode == 0,
            f"generate after runtime dependency edit failed: {gen.stderr}",
        )
        require(
            manifest(project)["implementation_fingerprint"]
            != after_manifest["implementation_fingerprint"],
            "runtime dependency change did not update implementation fingerprint",
        )
        expect_stale(project, "old runner after runtime dependency regenerate")
        build_runner(
            project,
        )
        rc, data, wood = replay(project)
        require(
            rc == 0 and data.get("ok") and wood == 2,
            f"runtime dependency rebuild failed: {data}",
        )
        require(
            sha(BOBA) == cli_hash, "generic CLI changed during runtime dependency flow"
        )

        # 4. Meaningful build options in package.toml are part of identity.
        package_path = project / "package.toml"
        package_text = package_path.read_text()
        changed_package = package_text.replace(
            '[profile]\ndefault = "debug"',
            '[profile]\ndefault = "release"',
            1,
        )
        require(changed_package != package_text, "package profile option missing")
        package_path.write_text(changed_package)
        package_diag = expect_stale(project, "package build option edit")
        require(
            package_diag["code"] == "BOBA_RUNNER_MISMATCH",
            "build option edit did not stale runner",
        )
        package_path.write_text(package_text)
        rc, data, wood = replay(project)
        require(
            rc == 0 and data.get("ok") and wood == 2,
            f"restored package options rejected: {data}",
        )

        print(
            "ok   - rules edit rejects old runner, regenerate keeps schema compatibility, rebuild executes change"
        )
        print(
            "ok   - imported gameplay module edit rejects stale runner and executes after regenerate+rebuild"
        )
        print(
            "ok   - transitive runtime dependency edit rejects stale runner and executes after regenerate+rebuild"
        )
        print("ok   - package build option changes participate in build identity")
        print("ok   - generic CLI binary was never rebuilt")
        print("runner identity tests OK")
        return 0
    finally:
        shutil.rmtree(workspace, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
