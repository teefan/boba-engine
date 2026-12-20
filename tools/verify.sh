#!/usr/bin/env bash
# Full reproducible verification gate for Boba Engine (M0-M3 + M3.5 hardening).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/toolchain.env"
export MTC_BIN
cd "$ROOT"

./scripts/check-toolchain.sh

echo "== build =="
./tools/build.sh

echo "== descriptor/adapter regeneration =="
check_generated() {
    local project="$1" adapter="$2" descriptor="$3"
    local before after_one after_two
    before="$(sha256sum "$project/$descriptor" "$project/$adapter" "$project/generated/adapter_manifest.json")"
    ./build/boba generate --project "$project" >/dev/null
    after_one="$(sha256sum "$project/$descriptor" "$project/$adapter" "$project/generated/adapter_manifest.json")"
    [ "$before" = "$after_one" ] || {
        echo "generated descriptor/adapter/manifest is stale for $project; run ./build/boba generate --project $project" >&2
        exit 1
    }
    ./build/boba generate --project "$project" >/dev/null
    after_two="$(sha256sum "$project/$descriptor" "$project/$adapter" "$project/generated/adapter_manifest.json")"
    [ "$after_one" = "$after_two" ] || {
        echo "generation is not deterministic for $project" >&2
        exit 1
    }
}
check_generated examples/lantern src/lantern/generated_adapter.mt schemas/lantern.descriptor.json
check_generated examples/orchard src/orchard/generated_adapter.mt schemas/orchard.descriptor.json
check_generated examples/workshop src/workshop/generated_adapter.mt schemas/workshop.descriptor.json

echo "== check =="
"$MTC_BIN" check packages/runtime/src -I packages/runtime/src
"$MTC_BIN" check packages/dev/src -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check apps/cli/src -I apps/cli/src -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check examples/lantern/src -I examples/lantern/src -I packages/runtime/src
"$MTC_BIN" check examples/orchard/src -I examples/orchard/src -I packages/runtime/src
"$MTC_BIN" check examples/workshop/src -I examples/workshop/src -I packages/runtime/src
"$MTC_BIN" check tests -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check tools/runtime_probe/src -I packages/runtime/src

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

echo "== demonstration and transcript =="
python3 tools/demo.py --check docs/transcripts/demo.txt

echo "verification OK"
