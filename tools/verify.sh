#!/usr/bin/env bash
# Full reproducible verification gate for Boba Engine (M0-M4.3).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/toolchain.env"
export MTC_BIN
cd "$ROOT"

./scripts/check-toolchain.sh

echo "== build generic CLI =="
mkdir -p build
"$MTC_BIN" build apps/cli --no-cache -o build/boba

echo "== committed generated artifact consistency (before regeneration) =="
./scripts/check-generated.sh "$ROOT" "$ROOT/build/boba"

echo "== build (CLI + generated game artifacts + runners) =="
./tools/build.sh

echo "== check =="
"$MTC_BIN" check packages/runtime/src -I packages/runtime/src
"$MTC_BIN" check packages/dev/src -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check apps/cli/src -I apps/cli/src -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check examples/lantern/src -I examples/lantern/src -I packages/runtime/src
"$MTC_BIN" check examples/orchard/src -I examples/orchard/src -I packages/runtime/src
"$MTC_BIN" check examples/workshop/src -I examples/workshop/src -I packages/runtime/src
"$MTC_BIN" check tests -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check tools/runtime_probe/src -I packages/runtime/src
"$MTC_BIN" check tools/scene_consumer/src -I packages/runtime/src -I tools/scene_consumer/src

echo "== runtime tests =="
"$MTC_BIN" test packages/runtime --timeout 120

echo "== dev tests =="
"$MTC_BIN" test packages/dev --timeout 120

echo "== example tests =="
"$MTC_BIN" test examples/lantern --timeout 120
"$MTC_BIN" test examples/orchard --timeout 120
"$MTC_BIN" test examples/workshop --timeout 120

echo "== cross-package tests =="
"$MTC_BIN" test tests -I packages/runtime/src -I packages/dev/src --timeout 120

echo "== sanitizer and leak checks =="
"$MTC_BIN" test packages/runtime --timeout 180 --sanitize
"$MTC_BIN" test packages/dev --timeout 180 --sanitize
"$MTC_BIN" test examples/lantern --timeout 180 --sanitize
"$MTC_BIN" test examples/orchard --timeout 180 --sanitize
"$MTC_BIN" test examples/workshop --timeout 180 --sanitize
"$MTC_BIN" test tests -I packages/runtime/src -I packages/dev/src --timeout 180 --sanitize

echo "== memory diagnostics =="
./tools/memory_check.sh

echo "== M3.5 discovery/durability/agent/workshop/bootstrap tests =="
python3 tools/m35_discovery_test.py
python3 tools/m35_durability_test.py
python3 tools/m35_agent_workflow_test.py
python3 tools/m35_workshop_test.py
python3 tools/m35_clean_bootstrap_test.py

echo "== M3.6 regression tests =="
python3 tools/m36_toolchain_test.py
python3 tools/m36_metadata_test.py
python3 tools/m36_runner_identity_test.py
python3 tools/m36_legal_actions_test.py
python3 tools/m36_stale_generated_test.py

echo "== M4.1 regression tests =="
python3 tools/m41_runner_failure_identity_test.py
python3 tools/m41_scene_cases_test.py
python3 tools/m41_scene_demo.py

echo "== M4.1 compiled consumer example =="
"$MTC_BIN" build tools/scene_consumer --no-cache -o build/scene-consumer
./build/scene-consumer

echo "== M4.2 regression tests =="
python3 tools/m42_resource_cases_test.py
python3 tools/m42_resource_demo.py

echo "== M4.2 compiled consumer example =="
"$MTC_BIN" build tools/resource_consumer --no-cache -o build/resource-consumer
./build/resource-consumer

echo "== M4.3 atomic transaction regression tests =="
python3 tools/m43_transaction_cases_test.py
python3 tools/m43_transaction_demo.py

echo "== demonstration and transcript =="
python3 tools/demo.py --check docs/transcripts/demo.txt

echo "verification OK"
