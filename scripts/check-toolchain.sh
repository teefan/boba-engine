#!/usr/bin/env bash
# Verify the pinned Milk Tea toolchain, its resolved standard library, and the
# host C toolchain. Supports both installed layouts (<root>/bin/mtc with
# <root>/std) and vendored bootstrap checkouts (<repo>/vendor/bootstrap/.../mtc
# with <repo>/std).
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

MTC_REAL="$(readlink -f "$MTC_BIN")"
BIN_DIR="$(dirname "$MTC_REAL")"

# Installed layout puts std/ beside bin/ (parent of the binary directory).
STD_ROOT=""
if [ -d "$BIN_DIR/../std" ]; then
    STD_ROOT="$(cd "$BIN_DIR/.." && pwd)"
else
    # Vendored bootstrap binary lives under vendor/bootstrap/<platform>/ inside
    # a compiler checkout whose std/ directory is at an ancestor of the binary.
    probe="$BIN_DIR"
    while :; do
        if [ -d "$probe/std" ]; then
            STD_ROOT="$probe"
            break
        fi
        parent="$(dirname "$probe")"
        [ "$parent" = "$probe" ] && break
        probe="$parent"
    done
fi
[ -n "$STD_ROOT" ] || fail "std/ not found for $MTC_BIN (checked installed layout $BIN_DIR/../std and vendor/bootstrap ancestors)"
[ -d "$STD_ROOT/std" ] || fail "std/ not found under $STD_ROOT"

# Verify the compiler actually resolves its standard library by compiling and
# running a minimal program that imports std modules.
PROBE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/boba-toolchain-probe.XXXXXX")"
trap 'rm -rf "$PROBE_DIR"' EXIT
cat > "$PROBE_DIR/stdlib_probe.mt" <<'EOF'
import std.string as string
import std.vec as vec

public function main() -> int:
    var text = string.String.from_str("ok")
    defer: text.release()
    var items = vec.Vec[int].create()
    defer: items.release()
    items.push(1)
    if text.as_str().equal("ok") and items.len() == 1:
        return 0
    return 1
EOF
if ! (cd "$PROBE_DIR" && "$MTC_BIN" build stdlib_probe.mt --no-cache -o stdlib_probe >build.log 2>&1); then
    cat "$PROBE_DIR/build.log" >&2
    fail "minimal standard-library compilation failed with $MTC_BIN (std root $STD_ROOT)"
fi
"$PROBE_DIR/stdlib_probe" || fail "minimal standard-library probe executable failed"

echo "toolchain ok: $REPORTED (mt-lang $MT_LANG_COMMIT)"
echo "compiler: $MTC_REAL"
echo "std: $STD_ROOT/std (minimal stdlib compilation verified)"
echo "host: $(uname -srm)"
echo "cc: $(cc --version | head -n1)"
