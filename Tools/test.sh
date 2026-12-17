#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
exec swift run --scratch-path "${FREEGLIDE_SCRATCH_PATH:-.build-local}" \
    -Xswiftc -warnings-as-errors FreeglideChecks "$@"
