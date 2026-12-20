#!/usr/bin/env python3
"""M4.1 prerequisite: runner identity checks precede structured failure trust."""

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


def cli_request(project, op, args=None, extra_env=None):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    run_env = ENV.copy()
    if extra_env:
        run_env.update(extra_env)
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


FAKE_RUNNER = """#!/usr/bin/env python3
import json, os, sys

mode = os.environ.get("M41_FAKE_RUNNER_MODE", "matching_failure")
manifest_path = "generated/adapter_manifest.json"
try:
    manifest = json.load(open(manifest_path, "r", encoding="utf-8"))
except Exception:
    manifest = {}
build_identity = manifest.get("runner_fingerprint", "missing-runner")
schema_fingerprint = manifest.get("schema_fingerprint", "missing-schema")

if mode == "process_failure":
    sys.stderr.write("simulated process crash\\n")
    sys.exit(3)

if mode == "wrong_build":
    build_identity = "stale-build-identity"
elif mode == "missing_build":
    build_identity = None
elif mode == "wrong_schema":
    schema_fingerprint = "stale-schema-fingerprint"
elif mode == "missing_schema":
    schema_fingerprint = None
elif mode == "wrong_protocol":
    pass

response = {
    "protocol": "boba.runner.v1",
    "ok": mode == "success",
}
if mode == "wrong_protocol":
    response["protocol"] = "boba.runner.v999"
if build_identity is not None:
    response["build_identity"] = build_identity
if schema_fingerprint is not None:
    response["schema_fingerprint"] = schema_fingerprint
if mode != "success":
    response["diagnostics"] = [
        {"code": "BOBA_GAMEPLAY_FAILURE", "message": "trusted gameplay diagnostic"}
    ]
else:
    response["final_state"] = {"tick": 0, "rng": {}, "nodes": []}
    response["turns"] = []
    response["events"] = []
print(json.dumps(response))
"""


def main():
    require(BOBA.exists(), "build/boba is missing; run tools/build.sh")
    (ROOT / "tmp").mkdir(exist_ok=True)
    workspace = pathlib.Path(
        tempfile.mkdtemp(prefix="m41-runner-id-", dir=ROOT / "tmp")
    )
    try:
        shutil.copytree(
            ROOT / "packages/runtime",
            workspace / "packages/runtime",
            ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
        )
        project = workspace / "examples/lantern"
        shutil.copytree(
            ROOT / "examples/lantern",
            project,
            ignore=shutil.ignore_patterns(".boba", "build", "*.tmp.*"),
        )
        for path in (
            project / "schemas/lantern.descriptor.json",
            project / "src/lantern/generated_adapter.mt",
            project / "generated/adapter_manifest.json",
        ):
            if path.exists():
                path.unlink()
        gen = subprocess.run(
            [str(BOBA), "generate", "--project", str(project)],
            text=True,
            capture_output=True,
            cwd=str(ROOT),
            env=ENV,
        )
        require(gen.returncode == 0, f"generate failed: {gen.stdout}\n{gen.stderr}")
        fake = project / "fake-runner"
        fake.write_text(FAKE_RUNNER)
        fake.chmod(0o755)
        project_config = json.loads((project / "boba.project.json").read_text())
        project_config["runner"]["binary"] = "fake-runner"
        (project / "boba.project.json").write_text(
            json.dumps(project_config, indent=2, sort_keys=True) + "\n"
        )

        def replay(mode):
            return cli_request(
                project,
                "runtime.replay",
                {"scene": "scene.lantern", "seed": 0, "actions": []},
                {"M41_FAKE_RUNNER_MODE": mode},
            )

        def first_code(data):
            diags = data.get("diagnostics") or []
            return diags[0].get("code") if diags else None

        for mode, label in (
            ("wrong_build", "wrong build identity on ok=false"),
            ("missing_build", "missing build identity on ok=false"),
            ("wrong_schema", "wrong schema identity on ok=false"),
            ("missing_schema", "missing schema identity on ok=false"),
        ):
            rc, data = replay(mode)
            require(rc != 0 and not data.get("ok"), f"{label} was accepted: {data}")
            require(
                first_code(data) == "BOBA_RUNNER_MISMATCH",
                f"{label}: expected BOBA_RUNNER_MISMATCH, got {data}",
            )
            print(f"ok   - {label} rejected as BOBA_RUNNER_MISMATCH")

        rc, data = replay("matching_failure")
        require(
            rc != 0 and not data.get("ok"), f"matching failure was accepted: {data}"
        )
        require(
            first_code(data) == "BOBA_GAMEPLAY_FAILURE",
            f"matching runner diagnostic did not survive: {data}",
        )
        require(
            (data.get("diagnostics") or [{}])[0].get("message")
            == "trusted gameplay diagnostic",
            f"matching runner diagnostic message mismatch: {data}",
        )
        print("ok   - matching runner gameplay failure diagnostic survives")

        rc, data = replay("process_failure")
        require(rc != 0 and not data.get("ok"), f"process failure was accepted: {data}")
        require(
            first_code(data) == "BOBA_RUNNER_FAILED",
            f"process failure code mismatch: {data}",
        )
        require(
            "runner exited with status 3"
            in ((data.get("diagnostics") or [{}])[0].get("message") or ""),
            f"process failure message mismatch: {data}",
        )
        print("ok   - nonzero runner process exit remains BOBA_RUNNER_FAILED")

        rc, data = replay("wrong_protocol")
        require(
            rc != 0 and not data.get("ok"), f"protocol mismatch was accepted: {data}"
        )
        require(
            first_code(data) == "BOBA_RUNNER_FAILED",
            f"protocol mismatch code changed unexpectedly: {data}",
        )
        print("ok   - protocol mismatch still rejected before identity")

        print("runner failure identity prerequisite tests OK")
        return 0
    finally:
        shutil.rmtree(workspace, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
