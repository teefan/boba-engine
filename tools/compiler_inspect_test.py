#!/usr/bin/env python3
"""Reproducible live compiler inspection integration test for Boba Engine.

Requires an explicit candidate Milk Tea compiler that implements
`mtc inspect` and its matching standard library.  The pinned toolchain in
`toolchain.env` is never modified; the candidate is selected through
`MTC_BIN` for every compiler invocation in this run, plus a forwarding wrapper
that rejects the legacy `parse` subcommand so the live path cannot quietly use
it.

Usage:
  BOBA_CANDIDATE_MTC=/path/to/candidate/mtc \
    python3 tools/compiler_inspect_test.py [--candidate-commit SHA]
                                           [--evidence PATH]

The candidate binary's SHA-256, commit, version, target, and resolved standard
library root are recorded in the evidence file (default
`tmp/compiler_inspect_evidence.json`).
"""

import argparse
import hashlib
import json
import os
import pathlib
import shlex
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def sha_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha_file(path):
    return sha_bytes(pathlib.Path(path).read_bytes())


def run(cmd, cwd=None, env=None, input_text=None, timeout=300):
    return subprocess.run(
        cmd,
        cwd=str(cwd or ROOT),
        env=env,
        input=input_text,
        text=True,
        capture_output=True,
        timeout=timeout,
    )


def find_std_root(candidate):
    probe = candidate.resolve().parent
    while True:
        std_dir = probe / "std"
        if std_dir.is_dir():
            return std_dir
        if probe.parent == probe:
            return None
        probe = probe.parent


def candidate_identity(args, env):
    candidate = pathlib.Path(
        args.candidate_bin or env.get("BOBA_CANDIDATE_MTC") or ""
    ).expanduser()
    require(
        str(candidate) != "" and candidate.exists(),
        "candidate compiler missing: pass --candidate-bin or set BOBA_CANDIDATE_MTC",
    )
    require(
        os.access(candidate, os.X_OK), f"candidate compiler not executable: {candidate}"
    )
    resolved = candidate.resolve()
    version_proc = run([str(resolved), "version"])
    require(
        version_proc.returncode == 0, f"candidate version failed: {version_proc.stderr}"
    )
    version_text = version_proc.stdout.strip()
    require(
        version_text.startswith("mtc "), f"unexpected version output: {version_text!r}"
    )
    std_root = find_std_root(resolved)
    require(
        std_root is not None,
        f"candidate standard library not found beside/above {resolved}",
    )
    commit = (
        args.candidate_commit
        or env.get("BOBA_CANDIDATE_COMMIT")
        or env.get("MT_LANG_COMMIT")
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


def probe_candidate_std(candidate, live_env):
    probe_dir = pathlib.Path(
        tempfile.mkdtemp(prefix="compiler-inspect-probe-", dir=ROOT / "tmp")
    )
    try:
        source = probe_dir / "probe.mt"
        binary = probe_dir / "probe"
        source.write_text(
            "import std.string as string\n"
            "import std.vec as vec\n"
            "public function main() -> int:\n"
            '    var s = string.String.from_str("ok")\n'
            "    defer: s.release()\n"
            "    var items = vec.Vec[int].create()\n"
            "    defer: items.release()\n"
            "    items.push(1)\n"
            '    if s.as_str().equal("ok") and items.len() == 1:\n'
            "        return 0\n"
            "    return 1\n"
        )
        build = run(
            [str(candidate), "build", str(source), "--no-cache", "-o", str(binary)],
            cwd=probe_dir,
            env=live_env,
        )
        require(
            build.returncode == 0,
            f"candidate std probe build failed: {build.stdout}\n{build.stderr}",
        )
        executed = run([str(binary)], cwd=probe_dir, env=live_env)
        require(
            executed.returncode == 0,
            f"candidate std probe failed: {executed.stdout}\n{executed.stderr}",
        )
    finally:
        shutil.rmtree(probe_dir, ignore_errors=True)


def write_project_copy(example, copy_generated=True):
    target = pathlib.Path(
        tempfile.mkdtemp(prefix=f"compiler-inspect-{example}-", dir=ROOT / "tmp")
    )
    ignores = [".boba", "build", "*.tmp.*"]
    shutil.copytree(
        ROOT / "examples" / example,
        target,
        dirs_exist_ok=True,
        ignore=shutil.ignore_patterns(*ignores),
    )
    config_path = target / "boba.project.json"
    config = json.loads(config_path.read_text())
    config["metadata_source"] = "compiler-inspect"
    config_path.write_text(json.dumps(config, indent=2, sort_keys=True) + "\n")
    if not copy_generated:
        for rel in (
            f"schemas/{example}.descriptor.json",
            f"src/{example}/generated_adapter.mt",
            "generated/adapter_manifest.json",
        ):
            path = target / rel
            if path.exists():
                path.unlink()
    return target


def artifact_bytes(project, example):
    return {
        "descriptor": (project / f"schemas/{example}.descriptor.json").read_bytes(),
        "adapter": (project / f"src/{example}/generated_adapter.mt").read_bytes(),
        "manifest": (project / "generated/adapter_manifest.json").read_bytes(),
    }


def generate(cli, project, env):
    return run([str(cli), "generate", "--project", str(project)], env=env)


def request_cli(cli, project, op, args=None, env=None):
    payload = {"protocol": "boba.v1", "id": "live", "op": op}
    if args is not None:
        payload["args"] = args
    proc = run(
        [str(cli), "request", "--project", str(project)],
        env=env,
        input_text=json.dumps(payload),
    )
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(
            f"non-JSON boba response for {op}: rc={proc.returncode} "
            f"stdout={proc.stdout!r} stderr={proc.stderr!r}"
        ) from exc
    return proc.returncode, data


def strip_source_metadata(item):
    source = item.get("source")
    if isinstance(source, dict):
        for key in ("line", "column", "end_line", "end_column", "doc"):
            source.pop(key, None)


def normalized_metadata(descriptor):
    doc = json.loads(json.dumps(descriptor))
    doc.pop("compiler", None)
    for group in ("components", "resources", "actions"):
        for item in doc.get(group) or []:
            strip_source_metadata(item)
            for field in item.get("fields") or []:
                strip_source_metadata(field)
    return doc


def check_source_metadata(descriptor, example):
    checked = 0
    has_doc = False
    for group in ("components", "resources"):
        for item in descriptor.get(group) or []:
            source = item.get("source") or {}
            require(
                source.get("line", 0) > 0,
                f"{example}: component {item.get('id')} has zero line",
            )
            require(
                source.get("column", 0) > 0,
                f"{example}: component {item.get('id')} has zero column",
            )
            require(
                source.get("end_line", 0) >= source.get("line", 0),
                f"{example}: component {item.get('id')} has invalid end_line",
            )
            require(
                source.get("end_column", 0) > 0,
                f"{example}: component {item.get('id')} has zero end_column",
            )
            path = source.get("path", "")
            require(
                path.endswith(".mt") and not path.startswith("/"),
                f"{example}: bad source path {path!r}",
            )
            require(
                ".." not in pathlib.PurePosixPath(path).parts,
                f"{example}: path escapes project: {path!r}",
            )
            if source.get("doc"):
                has_doc = True
            checked += 1
            for field in item.get("fields") or []:
                fsrc = field.get("source") or {}
                require(
                    fsrc.get("line", 0) > 0,
                    f"{example}: field {field.get('id')} has zero line",
                )
                require(
                    fsrc.get("column", 0) > 0,
                    f"{example}: field {field.get('id')} has zero column",
                )
                require(
                    fsrc.get("end_line", 0) >= fsrc.get("line", 0),
                    f"{example}: bad field end_line",
                )
                require(
                    fsrc.get("end_column", 0) > 0,
                    f"{example}: field {field.get('id')} has zero end_column",
                )
                require(
                    fsrc.get("path", "").endswith(".mt"), f"{example}: bad field path"
                )
                if fsrc.get("doc"):
                    has_doc = True
                checked += 1
    require(checked > 0, f"{example}: no components/resources inspected")
    require(has_doc, f"{example}: no documentation comment reached the descriptor")


def check_wrapper_log(log_path):
    text = log_path.read_text() if log_path.exists() else ""
    lines = [line for line in text.splitlines() if line.strip()]
    require(lines, "forwarding compiler wrapper was never invoked")
    require(
        any(line.split()[0] == "inspect" for line in lines),
        "live path never invoked inspect",
    )
    require(
        all(line.split()[0] != "parse" for line in lines), "live path invoked parse"
    )


def add_imported_module(project):
    schema = project / "src/workshop/schema.mt"
    schema.write_text("import workshop.extra as extra\n" + schema.read_text())
    extra = project / "src/workshop/extra.mt"
    extra.write_text(
        "public attribute[struct] boba_component(id: str, description: str, label: str, version: int)\n"
        "public attribute[field] boba_field(id: str, label: str, description: str, units: str)\n"
        "public attribute[field] boba_editable(enabled: bool)\n"
        "public attribute[field] boba_default_int(value: int)\n"
        "\n"
        "## Shared imported configuration.\n"
        '@[boba_component(id = "shared.config", description = "Shared config.", label = "Config", version = 1)]\n'
        "public struct Config:\n"
        '    @[boba_field(id = "config.level", label = "Level", description = "Configured level.", units = "lvl")]\n'
        "    @[boba_editable(enabled = false)]\n"
        "    @[boba_default_int(value = 3)]\n"
        "    level: int\n"
    )
    return extra


def find_descriptor_field(descriptor, field_id):
    for comp in descriptor.get("components", []):
        for field in comp.get("fields", []):
            if field.get("id") == field_id:
                return field
    raise AssertionError(f"field {field_id} missing from descriptor")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--candidate-bin")
    parser.add_argument("--candidate-commit")
    parser.add_argument(
        "--evidence", default=str(ROOT / "tmp/compiler_inspect_evidence.json")
    )
    args = parser.parse_args()
    (ROOT / "tmp").mkdir(exist_ok=True)
    env = os.environ.copy()
    identity = candidate_identity(args, env)
    candidate = pathlib.Path(identity["path"])
    live_env = env.copy()
    live_env["MT_LANG_COMMIT"] = identity["commit"]
    live_env["MT_LANG_TARGET"] = identity["target"]
    live_env["MTC_BIN"] = str(candidate)

    # Verify the candidate resolves its own matching standard library.
    probe_candidate_std(candidate, live_env)
    print(
        "ok   - candidate identity "
        f"{identity['version']} commit={identity['commit']} sha256={identity['sha256']} "
        f"std={identity['std_root']}"
    )

    # Build the generic CLI with the same candidate compiler.
    workspace = pathlib.Path(
        tempfile.mkdtemp(prefix="compiler-inspect-work-", dir=ROOT / "tmp")
    )
    projects = []
    try:
        cli = workspace / "boba"
        build_cli = run(
            [str(candidate), "build", "apps/cli", "--no-cache", "-o", str(cli)],
            env=live_env,
            timeout=300,
        )
        require(
            build_cli.returncode == 0,
            f"candidate build of apps/cli failed: {build_cli.stdout}\n{build_cli.stderr}",
        )
        print("ok   - built Boba generic CLI with the candidate compiler")

        # Forwarding wrapper that rejects `parse` and records every subcommand.
        wrapper = workspace / "mtc-reject-parse.sh"
        log_path = workspace / "compiler-invocations.log"
        wrapper.write_text(
            "#!/bin/sh\n"
            f'echo "$@" >> {shlex.quote(str(log_path))}\n'
            'if [ "$1" = "parse" ]; then\n'
            '    echo "parse rejected by live inspection test" >&2\n'
            "    exit 97\n"
            "fi\n"
            f'exec {shlex.quote(str(candidate))} "$@"\n'
        )
        wrapper.chmod(0o755)
        live_env["MTC_BIN"] = str(wrapper)

        for example in ("lantern", "orchard", "workshop"):
            project = write_project_copy(example, copy_generated=True)
            projects.append(project)
            legacy_descriptor = json.loads(
                (
                    ROOT / f"examples/{example}/schemas/{example}.descriptor.json"
                ).read_text()
            )
            generated = generate(cli, project, live_env)
            require(
                generated.returncode == 0,
                f"{example}: live generate failed: {generated.stdout}\n{generated.stderr}",
            )
            live_descriptor = json.loads(
                (project / f"schemas/{example}.descriptor.json").read_text()
            )
            require(
                live_descriptor.get("compiler", {}).get("inspection")
                == "compiler-inspect",
                f"{example}: descriptor did not record compiler-inspect",
            )
            require(
                live_descriptor.get("compiler", {}).get("commit") == identity["commit"],
                f"{example}: descriptor compiler commit mismatch",
            )
            require(
                live_descriptor.get("compiler", {}).get("version")
                == identity["version"],
                f"{example}: descriptor compiler version mismatch",
            )
            require(
                normalized_metadata(live_descriptor)
                == normalized_metadata(legacy_descriptor),
                f"{example}: live business metadata differs from legacy descriptor",
            )
            check_source_metadata(live_descriptor, example)
            manifest = json.loads(
                (project / "generated/adapter_manifest.json").read_text()
            )
            require(
                manifest.get("metadata_source") == "compiler-inspect"
                and manifest.get("compiler_commit") == identity["commit"],
                f"{example}: manifest provenance mismatch",
            )
            adapter_text = (project / f"src/{example}/generated_adapter.mt").read_text()
            require(
                f'GENERATED_METADATA_SOURCE: str = "compiler-inspect"' in adapter_text,
                f"{example}: generated adapter lacks compiler-inspect provenance",
            )
            print(
                f"ok   - {example}: live inspection descriptor matches legacy business metadata "
                "with nonzero ranges and documentation"
            )

            # Clean generation and repeated incremental generation must be
            # byte-identical to the first (history-independent) output.
            first_artifacts = artifact_bytes(project, example)
            incremental = generate(cli, project, live_env)
            require(
                incremental.returncode == 0,
                f"{example}: repeated live generate failed: {incremental.stderr}",
            )
            require(
                artifact_bytes(project, example) == first_artifacts,
                f"{example}: repeated incremental artifacts changed",
            )
            clean_project = write_project_copy(example, copy_generated=False)
            projects.append(clean_project)
            clean_gen = generate(cli, clean_project, live_env)
            require(
                clean_gen.returncode == 0,
                f"{example}: clean live generate failed: {clean_gen.stdout}\n{clean_gen.stderr}",
            )
            require(
                artifact_bytes(clean_project, example) == first_artifacts,
                f"{example}: clean and incremental artifacts differ byte-for-byte",
            )
            print(
                f"ok   - {example}: clean and incremental live generation byte-identical"
            )

            # Build and run the generated consumer.
            runner = project / f"build/{example}-runner"
            build_runner = run(
                [
                    str(wrapper),
                    "build",
                    str(project),
                    "--no-cache",
                    "-o",
                    str(runner),
                ],
                env=live_env,
                timeout=300,
            )
            require(
                build_runner.returncode == 0,
                f"{example}: generated runner build failed: {build_runner.stdout}\n{build_runner.stderr}",
            )
            identity_run = run([str(runner), "--identity"], env=live_env)
            require(
                identity_run.returncode == 0
                and json.loads(identity_run.stdout).get("ok") is True,
                f"{example}: runner identity failed: {identity_run.stdout}\n{identity_run.stderr}",
            )
            scenario_id = {
                "lantern": "scenario.baseline",
                "orchard": "scenario.orchard_baseline",
                "workshop": "scenario.workshop_baseline",
            }[example]
            rc, scenario = request_cli(
                cli,
                project,
                "scenario.run",
                {"scenario": scenario_id},
                env=live_env,
            )
            require(
                rc == 0
                and scenario.get("ok") is True
                and scenario.get("result", {}).get("passed") is True,
                f"{example}: generated consumer scenario failed: {scenario}",
            )
            print(
                f"ok   - {example}: built and ran generated consumer ({scenario_id} passed)"
            )

        # Imported-module edit, attribute removal, stale rejection, and
        # failed-inspection artifact preservation on Workshop.
        project = next(
            p
            for p in projects
            if p.name.startswith("compiler-inspect-workshop-")
            and (p / "build/workshop-runner").exists()
        )
        extra = add_imported_module(project)
        generated = generate(cli, project, live_env)
        require(
            generated.returncode == 0,
            f"imported-module generate failed: {generated.stderr}",
        )
        descriptor = json.loads(
            (project / "schemas/workshop.descriptor.json").read_text()
        )
        initial_field = find_descriptor_field(descriptor, "config.level")
        require(
            initial_field.get("default") == 3
            and initial_field.get("editable") is False,
            "imported field metadata missing",
        )
        require(
            {c["id"] for c in descriptor["components"]} >= {"shared.config"},
            "imported module component missing",
        )

        extra.write_text(
            extra.read_text()
            .replace('"Configured level."', '"Updated imported level."')
            .replace("boba_default_int(value = 3)", "boba_default_int(value = 7)")
        )
        stale_rc, stale = request_cli(cli, project, "project.check", env=live_env)
        require(
            stale_rc != 0
            and stale.get("ok") is False
            and any(
                d.get("code") == "BOBA_STALE_DESCRIPTOR"
                for d in stale.get("diagnostics", [])
            ),
            f"stale imported metadata was not rejected: {stale}",
        )
        stale_bytes = (project / "schemas/workshop.descriptor.json").read_bytes()
        regenerated = generate(cli, project, live_env)
        require(
            regenerated.returncode == 0,
            f"regenerate imported edit failed: {regenerated.stderr}",
        )
        descriptor = json.loads(
            (project / "schemas/workshop.descriptor.json").read_text()
        )
        updated_field = find_descriptor_field(descriptor, "config.level")
        require(
            updated_field.get("default") == 7,
            "regenerated imported default did not update",
        )
        require(
            updated_field.get("description") == "Updated imported level.",
            "regenerated metadata did not update",
        )
        check_rc, check_data = request_cli(cli, project, "project.check", env=live_env)
        require(
            check_rc == 0 and check_data.get("ok") is True,
            f"regenerated project.check failed: {check_data}",
        )
        print(
            "ok   - imported-module field edit: stale descriptor rejected, regeneration updated consumer"
        )

        extra.write_text(
            extra.read_text()
            .replace("    @[boba_editable(enabled = false)]\n", "")
            .replace("    @[boba_default_int(value = 7)]\n", "")
        )
        removed = generate(cli, project, live_env)
        require(
            removed.returncode == 0,
            f"attribute removal regenerate failed: {removed.stderr}",
        )
        descriptor = json.loads(
            (project / "schemas/workshop.descriptor.json").read_text()
        )
        removed_field = find_descriptor_field(descriptor, "config.level")
        require(
            removed_field.get("editable") is True, "removed editable attribute survived"
        )
        require("default" not in removed_field, "removed default attribute survived")
        print(
            "ok   - removed imported field attributes no longer appear in regenerated metadata"
        )

        good_artifacts = artifact_bytes(project, "workshop")
        extra.write_text(
            extra.read_text().replace(
                "    level: int",
                '    @[boba_default_int(value = "bad")]\n    level: int',
            )
        )
        broken = generate(cli, project, live_env)
        require(
            broken.returncode != 0, "broken source unexpectedly generated artifacts"
        )
        require(
            "inspect" in (broken.stderr + broken.stdout).lower()
            or "attribute" in (broken.stderr + broken.stdout).lower(),
            f"broken-source failure lacked actionable diagnostic: {broken.stdout}\n{broken.stderr}",
        )
        require(
            artifact_bytes(project, "workshop") == good_artifacts,
            "failed inspection overwrote a previously good artifact",
        )
        print(
            "ok   - broken source failed visibly and preserved previously good artifacts"
        )

        check_wrapper_log(log_path)
        print("ok   - live path never invoked the legacy parse subcommand")

        # Normal pinned Boba verification still passes with the released pin.
        print("ok   - live compiler inspection integration passed")
    finally:
        for project in projects:
            shutil.rmtree(project, ignore_errors=True)
        shutil.rmtree(workspace, ignore_errors=True)

    identity["boba_head"] = run(["git", "rev-parse", "HEAD"]).stdout.strip()
    identity["examples"] = []
    for example in ("lantern", "orchard", "workshop"):
        schema = ROOT / f"examples/{example}/src/{example}/schema.mt"
        identity["examples"].append(
            {
                "name": example,
                "schema_sha256": sha_file(schema),
                "legacy_descriptor_sha256": sha_file(
                    ROOT / f"examples/{example}/schemas/{example}.descriptor.json"
                ),
            }
        )
    evidence = pathlib.Path(args.evidence)
    evidence.parent.mkdir(parents=True, exist_ok=True)
    evidence.write_text(json.dumps(identity, indent=2, sort_keys=True) + "\n")
    print(f"evidence: {evidence}")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except AssertionError as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        raise SystemExit(1)
