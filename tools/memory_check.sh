#!/usr/bin/env bash
# Memory diagnostics: warm-up/tail RSS plateau and Valgrind leak check.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck disable=SC1091
source "$ROOT/toolchain.env"
export MTC_BIN
cd "$ROOT"

mkdir -p build
"$MTC_BIN" build tools/runtime_probe --no-cache -o build/runtime-probe >/dev/null

echo "== stress RSS (80 cycles, warm-up 20) =="
BOBA_STRESS_ITERS=80 ./build/runtime-probe

echo "== composition repeated-instance bench =="
BOBA_PROBE_MODE=composition-bench ./build/runtime-probe

echo "== resource load/replace/consumer bench =="
BOBA_PROBE_MODE=resource-bench ./build/runtime-probe

echo "== Valgrind Memcheck (10 cycles) =="
TMPDIR_MEM="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_MEM"' EXIT
set +e
BOBA_STRESS_ITERS=10 valgrind --leak-check=full \
    --show-leak-kinds=definite,indirect \
    --errors-for-leak-kinds=definite,indirect \
    --error-exitcode=99 ./build/runtime-probe \
    >"$TMPDIR_MEM/out.txt" 2>"$TMPDIR_MEM/err.txt"
VG_RC=$?
set -e
cat "$TMPDIR_MEM/out.txt"
grep -E 'in use at exit|total heap usage|All heap blocks were freed|ERROR SUMMARY|definitely lost|indirectly lost' "$TMPDIR_MEM/err.txt" || true
if [ "$VG_RC" -ne 0 ]; then
    cat "$TMPDIR_MEM/err.txt" >&2
    echo "memory_check: Valgrind reported leaks or errors (exit $VG_RC)" >&2
    exit 1
fi
if ! grep -q 'All heap blocks were freed' "$TMPDIR_MEM/err.txt"; then
    cat "$TMPDIR_MEM/err.txt" >&2
    echo "memory_check: Valgrind did not report fully freed heap" >&2
    exit 1
fi
echo "memory_check OK"
