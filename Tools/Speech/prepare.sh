#!/bin/bash
# Install only the pinned framework. No model weights, permissions or signing.
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
mkdir -p .build-speech .build-vendor
stage=$(mktemp -d .build-speech/whisper.XXXXXXXX)
trap 'rm -rf "$stage"' EXIT
archive=${1:-"$stage/framework.zip"}
if [[ $# -eq 0 ]]; then
    curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
         --max-filesize 53575921 --max-time 180 --output "$archive" \
         https://github.com/ggml-org/whisper.cpp/releases/download/v1.9.2/whisper-v1.9.2-xcframework.zip
fi
[[ $(stat -f %z "$archive") == 53575921 ]] || { echo "Wrong archive size." >&2; exit 1; }
digest=af74fed13ea7f2d5ca2a39d9f58ec177713fafd7cab63aef4e27b79f3ceca80b
[[ $(shasum -a 256 "$archive" | cut -d' ' -f1) == "$digest" ]] || { echo "Wrong SHA-256." >&2; exit 1; }
ditto -x -k "$archive" "$stage"
src="$stage/build-apple/whisper.xcframework"
dst=.build-vendor/whisper.xcframework
test -f "$src/Info.plist"
if [[ -e "$dst" || -L "$dst" ]]; then
    [[ ! -L "$dst" ]] && diff --no-dereference -qr "$src" "$dst" || { echo "The existing framework differs." >&2; exit 1; }
else
    mv "$src" "$dst"
fi
echo "whisper.cpp v1.9.2 is verified and ready."
