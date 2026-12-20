#!/usr/bin/env bash
# Verify that committed generated artifacts match freshly generated output and
# that repeated generation is byte-identical. Invoked before build.sh so an
# already-regenerated tree cannot hide a stale committed descriptor/adapter.
set -euo pipefail
ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
BOBA="${2:-$ROOT/build/boba}"
ROOT="$(cd "$ROOT" && pwd)"
BOBA="$(readlink -f "$BOBA")"
if [ -f "$ROOT/toolchain.env" ]; then
    # shellcheck disable=SC1091
    source "$ROOT/toolchain.env"
    export MT_LANG_VERSION MT_LANG_COMMIT MT_LANG_TARGET MTC_BIN
fi
[ -x "$BOBA" ] || {
    echo "check-generated: boba binary not executable: $BOBA" >&2
    exit 1
}

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/boba-check-generated.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

check_generated() {
    local project="$1" adapter="$2" descriptor="$3"
    local project_path="$ROOT/$project"
    local before after_one after_two
    local backup="$TMP_DIR/$(basename "$project")"
    mkdir -p "$backup"
    local rel files=("$descriptor" "$adapter" "generated/adapter_manifest.json")
    local rel_path
    for rel in "${files[@]}"; do
        rel_path="$project_path/$rel"
        [ -f "$rel_path" ] || {
            echo "check-generated: missing committed generated artifact $project/$rel" >&2
            exit 1
        }
        mkdir -p "$backup/$(dirname "$rel")"
        cp -p "$rel_path" "$backup/$rel"
    done
    before="$(cd "$project_path" && sha256sum "${files[@]}")"
    (cd "$ROOT" && "$BOBA" generate --project "$project" >/dev/null 2>"$TMP_DIR/gen.err") || {
        echo "check-generated: generation failed for $project" >&2
        cat "$TMP_DIR/gen.err" >&2
        for rel in "${files[@]}"; do
            cp -p "$backup/$rel" "$project_path/$rel"
        done
        exit 1
    }
    after_one="$(cd "$project_path" && sha256sum "${files[@]}")"
    if [ "$before" != "$after_one" ]; then
        for rel in "${files[@]}"; do
            cp -p "$backup/$rel" "$project_path/$rel"
        done
        echo "check-generated: committed generated artifacts are stale for $project; run ./build/boba generate --project $project" >&2
        exit 1
    fi
    (cd "$ROOT" && "$BOBA" generate --project "$project" >/dev/null 2>"$TMP_DIR/gen.err") || {
        echo "check-generated: second generation failed for $project" >&2
        cat "$TMP_DIR/gen.err" >&2
        exit 1
    }
    after_two="$(cd "$project_path" && sha256sum "${files[@]}")"
    if [ "$after_one" != "$after_two" ]; then
        for rel in "${files[@]}"; do
            cp -p "$backup/$rel" "$project_path/$rel"
        done
        echo "check-generated: generation is not deterministic for $project" >&2
        exit 1
    fi
}

cd "$ROOT"
check_generated examples/lantern src/lantern/generated_adapter.mt schemas/lantern.descriptor.json
check_generated examples/orchard src/orchard/generated_adapter.mt schemas/orchard.descriptor.json
check_generated examples/workshop src/workshop/generated_adapter.mt schemas/workshop.descriptor.json
echo "committed generated artifacts OK (fresh and deterministic)"
