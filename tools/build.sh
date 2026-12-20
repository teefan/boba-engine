#!/usr/bin/env bash
# Build the generic CLI, regenerate derived files, then build game runners.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/toolchain.env"
export MTC_BIN
cd "$ROOT"

mkdir -p build examples/lantern/build examples/orchard/build examples/workshop/build
"$MTC_BIN" build apps/cli --no-cache -o build/boba
./build/boba generate --project examples/lantern
./build/boba generate --project examples/orchard
./build/boba generate --project examples/workshop
"$MTC_BIN" build examples/lantern --no-cache -o examples/lantern/build/lantern-runner
"$MTC_BIN" build examples/orchard --no-cache -o examples/orchard/build/orchard-runner
"$MTC_BIN" build examples/workshop --no-cache -o examples/workshop/build/workshop-runner
