#!/bin/bash
# Builds build/<name>.app for arm64.
#
# Signing, always with the Hardened Runtime:
#   - Without environment variables: ad hoc, for use on this Mac. With speech the app gets an exception
#     from library validation, because an ad hoc signed framework has no Team ID.
#   - FREEGLIDE_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" (or the SHA-1 of the identity):
#     Developer ID with a secure timestamp and full library validation. Notarization is done by
#     Tools/Distribution/make-dmg.sh when FREEGLIDE_NOTARY_PROFILE is set as well.
#
# Reproducible build: source paths are written as /freeglide and debug paths are removed when linking. Swift
# keeps the length of the original path in one place, so build releases in /tmp/freeglide. See docs/RELEASING.md.
set -euo pipefail
cd "$(dirname "$0")/.."
source Tools/brand.env
fail() { echo "$1" >&2; exit 1; }
scratch="${FREEGLIDE_SCRATCH_PATH:-.build-local}"
identity="${FREEGLIDE_SIGN_IDENTITY:-}"
if [[ -n "$identity" ]]; then
    # Only a Developer ID Application certificate in the keychain. Nothing is created or changed here.
    identities="$(security find-identity -v -p codesigning)"
    grep -F "$identity" <<< "$identities" | grep -F '"Developer ID Application: ' >/dev/null \
        || fail "Found no valid Developer ID Application identity matching FREEGLIDE_SIGN_IDENTITY."
    sign=(--sign "$identity" --timestamp --options runtime)
else
    sign=(--sign - --timestamp=none --options runtime)
fi
# The compiler sees the physical path (/tmp is /private/tmp), so both spellings are mapped.
options=(--scratch-path "$scratch" -c release --arch arm64 -Xswiftc -warnings-as-errors
         -Xswiftc -file-prefix-map -Xswiftc "$(pwd -P)=/freeglide" -Xlinker -S)
[[ "$PWD" == "$(pwd -P)" ]] || options+=(-Xswiftc -file-prefix-map -Xswiftc "$PWD=/freeglide")
swift build "${options[@]}" --product FreeglideApp
bin="$(swift build "${options[@]}" --show-bin-path)"

mkdir -p build
stage="$(mktemp -d "$PWD/build/.stage.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/$APP_NAME.app"
contents="$app/Contents"
exe="$contents/MacOS/FreeglideApp"
plist="$contents/Info.plist"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp Tools/Distribution/AppIcon.icns "$contents/Resources/AppIcon.icns"
cp LICENSE THIRD_PARTY_NOTICES.md "$contents/Resources/"
cp "$bin/FreeglideApp" "$exe"
cp Tools/Info.plist "$plist"
plutil -replace CFBundleDisplayName -string "$APP_NAME" "$plist"
plutil -replace CFBundleName -string "$APP_NAME" "$plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$plist"
plutil -lint "$plist" Tools/App.entitlements

# Remove SwiftPM build-machine search paths. Sign nested code before the outer bundle.
codesign --remove-signature "$exe"
while IFS= read -r path; do
    install_name_tool -delete_rpath "$path" "$exe"
done < <(otool -l "$exe" | awk '/cmd LC_RPATH/ {getline; getline; sub(/^ *path /,""); sub(/ \(offset .*/,""); if ($0 ~ /^\//) print}')
if [[ "${FREEGLIDE_WITH_WHISPER:-0}" == 1 ]]; then
    framework="$contents/Frameworks/whisper.framework"
    mkdir -p "$contents/Frameworks"
    ditto .build-vendor/whisper.xcframework/macos-arm64_x86_64/whisper.framework "$framework"
    codesign --force "${sign[@]}" "$framework"
    install_name_tool -add_rpath @executable_path/../Frameworks "$exe"
    otool -L "$exe" | grep -F '@rpath/whisper.framework/'
elif otool -L "$exe" | grep -F 'whisper.framework/'; then
    echo "The build requires the speech framework although speech is off." >&2
    exit 1
fi
entitlements="$stage/App.entitlements"
cp Tools/App.entitlements "$entitlements"
if [[ -z "$identity" && "${FREEGLIDE_WITH_WHISPER:-0}" == 1 ]]; then
    # Measured: an ad hoc app with Hardened Runtime refuses an ad hoc framework ("different Team IDs").
    # Local builds only. A Developer ID build keeps full library validation.
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$entitlements"
fi
plutil -lint "$entitlements" >/dev/null
codesign --force "${sign[@]}" --entitlements "$entitlements" "$app"
codesign --verify --strict --deep --verbose=2 "$app"
details="$(codesign -dvv "$app" 2>&1)"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<< "$details" \
    || fail "The app lacks the Hardened Runtime."
if [[ -n "$identity" ]]; then
    grep -Fq 'Authority=Developer ID Application: ' <<< "$details" || fail "Wrong signature."
    grep -q '^Timestamp=' <<< "$details" || fail "The signature lacks a secure timestamp."
fi
out="$PWD/build/$APP_NAME.app"
if [[ -e "$out" ]]; then
    [[ -d "$out" && ! -L "$out" && -f "$out/Contents/MacOS/FreeglideApp" ]] || {
        echo "The folder is used by something else $out" >&2
        exit 1
    }
    mv "$out" "$stage/old"
fi
if ! mv "$app" "$out"; then
    if [[ -d "$stage/old" ]]; then mv "$stage/old" "$out"; fi
    exit 1
fi
echo "Built and verified $out"
