#!/usr/bin/env bash
# Build and run the full scripted Lantern + Orchard demonstration.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
./tools/build.sh
python3 tools/demo.py --check docs/transcripts/demo.txt --show
