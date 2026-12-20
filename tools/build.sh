#!/usr/bin/env bash
# Build the generic CLI and both example runners with the pinned compiler.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/toolchain.env"
cd "$ROOT"

mkdir -p build examples/lantern/build examples/orchard/build
"$MTC_BIN" build apps/cli --locked --no-cache -o build/boba
"$MTC_BIN" build examples/lantern --locked --no-cache -o examples/lantern/build/lantern-runner
"$MTC_BIN" build examples/orchard --locked --no-cache -o examples/orchard/build/orchard-runner
