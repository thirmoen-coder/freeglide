#!/bin/bash
# Test bench runner. Without arguments it validates the catalogue and replays synthetic logs.
# Builds only the test window (FreeglideFixture): no new packages, no network and no permissions.
#
#   Tools/Bench/bench.sh [validate] [--out <folder>]
#   Tools/Bench/bench.sh replay --log <app.jsonl> --ledger <window.jsonl> --trials <trials.jsonl> [--e2e] [--out <folder>]
#   Tools/Bench/bench.sh export-tasks [--out <file>]
#   Tools/Bench/bench.sh scan <file>…
#   Tools/Bench/bench.sh now        (monotonic clock in ns, for markers)
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="${FREEGLIDE_SCRATCH_PATH:-.build-bench}"
swift build --scratch-path "$scratch" -Xswiftc -warnings-as-errors --product FreeglideFixture >&2
bin="$(swift build --scratch-path "$scratch" --show-bin-path)"
exec "$bin/FreeglideFixture" bench "$@"
