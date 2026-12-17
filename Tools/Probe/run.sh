#!/bin/bash
# Reads real windows and prints statistics. Never clicks, never types and never shows screen text.
# Usage: Tools/Probe/run.sh [--count N] [bundle ID or process ID …]
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
exec swift run --package-path "$root/Tools/Probe" \
    --scratch-path "${FREEGLIDE_SCRATCH_PATH:-$root/.build-probe}/probe" \
    -c release -Xswiftc -warnings-as-errors Probe "$@"
