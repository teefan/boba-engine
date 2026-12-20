#!/usr/bin/env python3
"""Clean bootstrap and reproducibility test for M3.5."""

import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
MTC_BIN = pathlib.Path(os.environ.get("MTC_BIN", os.path.expanduser("~/.local/opt/mtc/0.39.1/bin/mtc")))
PROJECTS = [
    ("lantern", "build/lantern-runner", "src/lantern/generated_adapter.mt", "scenario.baseline"),
    ("orchard", "build/orchard-runner", "src/orchard/generated_adapter.mt", "scenario.orchard_baseline"),
    ("workshop", "build/workshop-runner", "src/workshop/generated_adapter.mt", "scenario.workshop_baseline"),
]


def require(cond, message):
    if not cond:
        raise AssertionError(message)


def toolchain_env():
    values = {}
    for line in (ROOT / "toolchain.env").read_text().splitlines():
        if line.strip() and not line.strip().startswith("#") and "=" in line:
            key, value = line.split("=", 1)
            if key.strip() in ("MT_LANG_VERSION", "MT_LANG_COMMIT", "MT_LANG_TARGET"):
                values[key.strip()] = value.strip().strip('"')
    return values


def run(args, cwd, env=None):
    run_env = os.environ.copy()
    run_env.update(toolchain_env())
    run_env["MTC_BIN"] = str(MTC_BIN)
    if env:
        run_env.update(env)
    return subprocess.run(args, cwd=str(cwd), text=True, capture_output=True, env=run_env)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def hashes_for(project):
    hashes = {}
    name = project.name
    for rel in (f"schemas/{name}.descriptor.json", f"src/{name}/generated_adapter.mt", "generated/adapter_manifest.json"):
        path = project / rel
        require(path.is_file(), f"missing generated artifact {path}")
        hashes[rel] = sha(path)
    return hashes


def cli_request(boba, project, op, args=None):
    payload = {"protocol": "boba.v1", "id": op, "op": op}
    if args is not None:
        payload["args"] = args
    run_env = os.environ.copy()
    run_env.update(toolchain_env())
    run_env["MTC_BIN"] = str(MTC_BIN)
    proc = subprocess.run(
        [str(boba), "request", "--project", str(project)],
        input=json.dumps(payload),
        text=True,
        capture_output=True,
        cwd=str(project.parent),
        env=run_env,
    )
    try:
        data = json.loads(proc.stdout)
    except Exception as exc:
        raise AssertionError(f"non-JSON CLI output for {op}: rc={proc.returncode} {proc.stdout!r} {proc.stderr!r}") from exc
    return proc.returncode, data


def main():
    require(MTC_BIN.exists(), f"MTC_BIN missing: {MTC_BIN}")
    (ROOT / "tmp").mkdir(exist_ok=True)
    copy_root = pathlib.Path(tempfile.mkdtemp(prefix="bootstrap-", dir=ROOT / "tmp"))
    try:
        ignore = shutil.ignore_patterns(".git", ".boba", "build", "tmp", "boba-engine.md", "__pycache__", "*.pyc", "*.tmp.*")
        for name in ("packages", "apps", "examples", "tests", "tools", "schemas", "scripts", "toolchain.env"):
            src = ROOT / name
            dst = copy_root / name
            if src.is_dir():
                shutil.copytree(src, dst, ignore=ignore)
            else:
                shutil.copy2(src, dst)
        # Remove every generated artifact from the isolated copy.
        for project_name, runner_rel, adapter_rel, _ in PROJECTS:
            project = copy_root / "examples" / project_name
            for path in (
                project / "schemas" / f"{project_name}.descriptor.json",
                project / adapter_rel,
                project / "generated/adapter_manifest.json",
                project / runner_rel,
                project / "build",
            ):
                if path.is_dir():
                    shutil.rmtree(path)
                elif path.exists():
                    path.unlink()
        unrelated = copy_root / "examples/lantern/local_user_notes.txt"
        unrelated.write_text("preserve me\n")

        # 1. Build generic development CLI first, with no generated game modules present.
        proc = run([str(MTC_BIN), "build", "apps/cli", "--no-cache", "-o", "build/boba"], copy_root)
        require(proc.returncode == 0, f"clean CLI build failed: {proc.stdout}\n{proc.stderr}")
        boba = copy_root / "build/boba"
        cli_hash = sha(boba)

        # 2-4. Inspect selected game projects, generate descriptors/adapters/manifests.
        first_hashes = {}
        for project_name, runner_rel, adapter_rel, scenario_id in PROJECTS:
            project = copy_root / "examples" / project_name
            gen = run([str(boba), "generate", "--project", str(project)], copy_root)
            require(gen.returncode == 0, f"clean generation failed for {project_name}: {gen.stdout}\n{gen.stderr}")
            first_hashes[project_name] = hashes_for(project)
            descriptor_doc = json.loads(project.joinpath("schemas", f"{project_name}.descriptor.json").read_text())
            require(descriptor_doc["compiler"]["version"] == toolchain_env()["MT_LANG_VERSION"],
                    f"compiler version provenance missing for {project_name}")
            require(descriptor_doc["compiler"]["target"] == toolchain_env()["MT_LANG_TARGET"],
                    f"compiler target provenance missing for {project_name}")
            require(descriptor_doc["compiler"]["commit"] == toolchain_env()["MT_LANG_COMMIT"],
                    f"compiler commit provenance missing for {project_name}")
            before = first_hashes[project_name]
            gen2 = run([str(boba), "generate", "--project", str(project)], copy_root)
            require(gen2.returncode == 0, f"second generation failed for {project_name}: {gen2.stderr}")
            after = hashes_for(project)
            require(before == after, f"generation is not deterministic for {project_name}: {before} != {after}")
            # Missing generated files are recreated with identical content.
            (project / adapter_rel).unlink()
            (project / "generated/adapter_manifest.json").unlink()
            gen3 = run([str(boba), "generate", "--project", str(project)], copy_root)
            require(gen3.returncode == 0, f"regeneration after deletion failed for {project_name}: {gen3.stderr}")
            require(hashes_for(project) == before, f"regenerated missing files differ for {project_name}")

        # 5. Build game-specific runners after generation.
        for project_name, runner_rel, adapter_rel, scenario_id in PROJECTS:
            project = copy_root / "examples" / project_name
            proc = run(
                [str(MTC_BIN), "build", f"examples/{project_name}", "--no-cache", "-o", str(project / runner_rel)],
                copy_root,
            )
            require(proc.returncode == 0, f"clean runner build failed for {project_name}: {proc.stdout}\n{proc.stderr}")
            rc, check = cli_request(boba, project, "project.check")
            require(rc == 0 and check["ok"] and check["result"]["valid"], f"project.check failed for {project_name}: {check}")
            rc, scenario = cli_request(boba, project, "scenario.run", {"scenario": scenario_id})
            require(rc == 0 and scenario["ok"] and scenario["result"]["passed"],
                    f"clean scenario failed for {project_name}: {scenario}")

        # 6. Game-specific source changes invalidate generated runner identity without
        # changing the schema or rebuilding the generic CLI.
        workshop_rules = copy_root / "examples/workshop/src/workshop/rules.mt"
        workshop_rules.write_text(workshop_rules.read_text() + "\n## local game-specific source change\n")
        rc, stale = cli_request(boba, copy_root / "examples/workshop", "scenario.run", {"scenario": "scenario.workshop_baseline"})
        require(rc != 0 and not stale["ok"], "game-source change accepted stale runner identity")
        stale_code = (stale.get("diagnostics") or [{}])[0].get("code")
        require(stale_code == "BOBA_RUNNER_MISMATCH", f"stale game-source diagnostic mismatch: {stale}")
        gen6 = run([str(boba), "generate", "--project", "examples/workshop"], copy_root)
        require(gen6.returncode == 0, f"workshop regenerate after game-source change failed: {gen6.stderr}")
        proc = run(
            [str(MTC_BIN), "build", "examples/workshop", "--no-cache", "-o", "examples/workshop/build/workshop-runner"],
            copy_root,
        )
        require(proc.returncode == 0, f"workshop runner rebuild failed: {proc.stderr}")
        rc, scenario = cli_request(boba, copy_root / "examples/workshop", "scenario.run", {"scenario": "scenario.workshop_baseline"})
        require(rc == 0 and scenario["ok"] and scenario["result"]["passed"], "workshop scenario failed after game-only rebuild")
        require(sha(boba) == cli_hash, "generic CLI binary changed after game-specific source change")

        # 7. Metadata-only change invalidates generated output; regeneration restores consistency.
        lantern_project = copy_root / "examples/lantern"
        schema_path = lantern_project / "src/lantern/schema.mt"
        manifest_before = json.loads((lantern_project / "generated/adapter_manifest.json").read_text())
        schema_path.write_text(schema_path.read_text().replace(
            'description = "Current hit points."',
            'description = "Metadata-only documentation update."',
            1,
        ))
        rc, stale = cli_request(boba, lantern_project, "project.summary")
        require(rc != 0 and not stale["ok"], "metadata-only change did not invalidate generated output")
        gen = run([str(boba), "generate", "--project", str(lantern_project)], copy_root)
        require(gen.returncode == 0, f"metadata regeneration failed: {gen.stderr}")
        manifest_after = json.loads((lantern_project / "generated/adapter_manifest.json").read_text())
        require(manifest_after["descriptor_sha256"] != manifest_before["descriptor_sha256"],
                "metadata-only change did not update descriptor provenance")
        proc = run(
            [str(MTC_BIN), "build", "examples/lantern", "--no-cache", "-o", "examples/lantern/build/lantern-runner"],
            copy_root,
        )
        require(proc.returncode == 0, f"lantern rebuild after metadata change failed: {proc.stderr}")
        rc, scenario = cli_request(boba, lantern_project, "scenario.run", {"scenario": "scenario.baseline"})
        require(rc == 0 and scenario["ok"] and scenario["result"]["passed"],
                "lantern scenario failed after metadata regeneration and rebuild")
        require(unrelated.exists() and unrelated.read_text() == "preserve me\n", "unrelated local file was removed")
        print("ok   - clean isolated copy builds CLI, regenerates deterministic outputs, builds all three runners")
        print("ok   - metadata change invalidation, game-only rebuild, missing file recreation, preserved local files")
        print("clean bootstrap tests OK")
        return 0
    finally:
        shutil.rmtree(copy_root, ignore_errors=True)


if __name__ == "__main__":
    raise SystemExit(main())
