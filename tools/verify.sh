#!/usr/bin/env bash
# Full reproducible verification gate for the M0-M3 implementation.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/toolchain.env"
cd "$ROOT"

./scripts/check-toolchain.sh

echo "== build =="
./tools/build.sh

echo "== adapter regeneration =="
check_generated() {
    local project="$1" adapter="$2"
    local before after_one after_two
    before="$(sha256sum "$project/$adapter" "$project/generated/adapter_manifest.json")"
    ./build/boba generate --project "$project" >/dev/null
    after_one="$(sha256sum "$project/$adapter" "$project/generated/adapter_manifest.json")"
    [ "$before" = "$after_one" ] || {
        echo "generated adapter/manifest is stale for $project; run ./build/boba generate --project $project" >&2
        exit 1
    }
    ./build/boba generate --project "$project" >/dev/null
    after_two="$(sha256sum "$project/$adapter" "$project/generated/adapter_manifest.json")"
    [ "$after_one" = "$after_two" ] || {
        echo "adapter generation is not deterministic for $project" >&2
        exit 1
    }
}
check_generated examples/lantern src/lantern/generated_adapter.mt
check_generated examples/orchard src/orchard/generated_adapter.mt

echo "== check =="
"$MTC_BIN" check packages/runtime/src -I packages/runtime/src
"$MTC_BIN" check packages/dev/src -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check apps/cli/src -I apps/cli/src -I packages/runtime/src -I packages/dev/src
"$MTC_BIN" check examples/lantern/src -I examples/lantern/src -I packages/runtime/src
"$MTC_BIN" check examples/orchard/src -I examples/orchard/src -I packages/runtime/src
"$MTC_BIN" check tests -I packages/runtime/src -I packages/dev/src

echo "== runtime tests =="
"$MTC_BIN" test packages/runtime --locked --timeout 120

echo "== dev tests =="
"$MTC_BIN" test packages/dev --locked --timeout 120

echo "== example tests =="
"$MTC_BIN" test examples/lantern --locked --timeout 120
"$MTC_BIN" test examples/orchard --locked --timeout 120

echo "== cross-package tests =="
"$MTC_BIN" test tests -I packages/runtime/src -I packages/dev/src --timeout 120

echo "== demonstration and transcript =="
python3 tools/demo.py --check docs/transcripts/demo.txt

echo "verification OK"
