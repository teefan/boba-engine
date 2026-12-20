#!/usr/bin/env bash
# Verify the pinned Milk Tea toolchain and host C toolchain.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/toolchain.env"

fail() {
    echo "check-toolchain: $*" >&2
    exit 1
}

[ -x "$MTC_BIN" ] || fail "compiler not executable: $MTC_BIN (install mtc $MT_LANG_VERSION)"
REPORTED="$("$MTC_BIN" version)"
[ "$REPORTED" = "mtc $MT_LANG_VERSION" ] || fail "expected 'mtc $MT_LANG_VERSION', got '$REPORTED'"
command -v cc >/dev/null 2>&1 || fail "cc is not on PATH"
command -v python3 >/dev/null 2>&1 || fail "python3 is not on PATH"

MTC_ROOT="$(cd "$(dirname "$(readlink -f "$MTC_BIN")")/.." && pwd)"
[ -d "$MTC_ROOT/std" ] || fail "std/ not found under $MTC_ROOT"

echo "toolchain ok: $REPORTED (mt-lang $MT_LANG_COMMIT)"
echo "compiler: $(readlink -f "$MTC_BIN")"
echo "host: $(uname -srm)"
echo "cc: $(cc --version | head -n1)"
