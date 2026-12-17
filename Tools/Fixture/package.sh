#!/bin/bash
# Builds and packages the test window as its own ad hoc signed app. No permissions, no network.
# Usage: Tools/Fixture/package.sh        (scratch .build-bench, output build/bench/)
set -euo pipefail
cd "$(dirname "$0")/../.."
source Tools/brand.env
scratch="${FREEGLIDE_SCRATCH_PATH:-.build-bench}"
out_dir="${FREEGLIDE_FIXTURE_OUT:-$PWD/build/bench}"
name="$APP_NAME Test Window"
options=(--scratch-path "$scratch" -c release --arch arm64 -Xswiftc -warnings-as-errors)
swift build "${options[@]}" --product FreeglideFixture
bin="$(swift build "${options[@]}" --show-bin-path)"

mkdir -p "$out_dir"
stage="$(mktemp -d "$out_dir/.stage.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/$name.app"
contents="$app/Contents"
exe="$contents/MacOS/FreeglideFixture"
plist="$contents/Info.plist"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$bin/FreeglideFixture" "$exe"
cp Tools/Fixture/Info.plist "$plist"
plutil -replace CFBundleDisplayName -string "$name" "$plist"
plutil -replace CFBundleName -string "$name" "$plist"
plutil -replace CFBundleIdentifier -string "$FIXTURE_BUNDLE_ID" "$plist"
plutil -lint "$plist"

# Remove build-machine search paths before signing, as Tools/build.sh does for the main app.
codesign --remove-signature "$exe"
while IFS= read -r path; do
    install_name_tool -delete_rpath "$path" "$exe"
done < <(otool -l "$exe" | awk '/cmd LC_RPATH/ {getline; getline; sub(/^ *path /,""); sub(/ \(offset .*/,""); if ($0 ~ /^\//) print}')
if otool -L "$exe" | grep -F 'whisper.framework/'; then
    echo "The test window must not link the speech framework." >&2
    exit 1
fi
codesign --force --sign - --timestamp=none --options runtime "$app"
codesign --verify --strict --deep --verbose=2 "$app"

target="$out_dir/$name.app"
if [[ -e "$target" ]]; then
    [[ -d "$target" && ! -L "$target" && -f "$target/Contents/MacOS/FreeglideFixture" ]] || {
        echo "The folder is used by something else $target" >&2
        exit 1
    }
    mv "$target" "$stage/old"
fi
if ! mv "$app" "$target"; then
    if [[ -d "$stage/old" ]]; then mv "$stage/old" "$target"; fi
    exit 1
fi
echo "The test window is built and verified $target"
