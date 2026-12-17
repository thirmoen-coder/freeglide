#!/bin/bash
# DMG flow. Checks the app (signature and Hardened Runtime), makes a compressed DMG, runs
# hdiutil verify and checks the signature inside the mounted image.
#
# Local (default): no upload. Gatekeeper rejects an ad hoc signed app on other Macs.
# Release: set both FREEGLIDE_SIGN_IDENTITY (Developer ID Application) and FREEGLIDE_NOTARY_PROFILE
# (a profile made with "xcrun notarytool store-credentials"). The app and the DMG are then sent to
# Apple for notarization, both are stapled, and Gatekeeper is checked with spctl. The script never
# creates certificates or profiles and changes no settings. See docs/RELEASING.md.
#
#   Tools/Distribution/make-dmg.sh <App.app> [output folder]   (default: build/bench/dist)
#   Tools/Distribution/make-dmg.sh --verify <file.dmg>
set -euo pipefail
cd "$(dirname "$0")/../.."

fail() { echo "$1" >&2; exit 1; }

identity="${FREEGLIDE_SIGN_IDENTITY:-}"
profile="${FREEGLIDE_NOTARY_PROFILE:-}"
if [[ -n "$profile" && -z "$identity" ]]; then
    fail "Notarization requires FREEGLIDE_SIGN_IDENTITY with a Developer ID Application identity."
fi

# Apple's service answers Accepted, Invalid or Rejected. Anything but Accepted stops the release.
notarize() {
    local file="$1" result
    result="$(xcrun notarytool submit "$file" --keychain-profile "$profile" --wait --output-format plist)" \
        || fail "Notarization failed for $file"
    [[ "$(plutil -extract status raw - <<< "$result")" == "Accepted" ]] \
        || fail "Apple did not accept $file. Read the log with: xcrun notarytool log <id> --keychain-profile …"
}

check_app() {
    local app="$1"
    [[ -d "$app" && ! -L "$app" && "$app" == *.app ]] || fail "Not an app folder – $app"
    local plist="$app/Contents/Info.plist"
    [[ -f "$plist" ]] || fail "Missing Info.plist – $app"
    plutil -lint "$plist" >/dev/null || fail "Invalid Info.plist – $app"
    local exe
    exe="$(plutil -extract CFBundleExecutable raw "$plist")" || fail "Missing CFBundleExecutable"
    [[ -n "$exe" && "$exe" != */* && -x "$app/Contents/MacOS/$exe" ]] || fail "Missing executable – $exe"
    if otool -l "$app/Contents/MacOS/$exe" | awk '/cmd LC_RPATH/ {getline; getline; print}' | grep -q ' path /'; then
        fail "The app has absolute search paths from the build machine."
    fi
    codesign --verify --strict --deep --verbose=2 "$app"
    local details
    details="$(codesign -dvv "$app" 2>&1)"
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\(.*runtime' <<< "$details" \
        || fail "The app lacks the Hardened Runtime – $app"
    if [[ -n "$identity" ]]; then
        grep -Fq 'Authority=Developer ID Application: ' <<< "$details" \
            || fail "The app is not signed with Developer ID – $app"
    fi
}

verify_dmg() {
    local dmg="$1"
    [[ -f "$dmg" && ! -L "$dmg" && "$dmg" == *.dmg ]] || fail "Not a DMG file – $dmg"
    hdiutil verify "$dmg"
    local mount
    mount="$(mktemp -d "${TMPDIR:-/tmp}/freeglide-dmg.XXXXXXXX")"
    hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount" >/dev/null
    local status=0
    local apps=()
    while IFS= read -r -d '' item; do apps+=("$item"); done < <(find "$mount" -maxdepth 1 -name '*.app' -type d -print0)
    if [[ ${#apps[@]} -ne 1 ]]; then
        echo "The DMG must contain exactly one app, found ${#apps[@]}." >&2
        status=1
    else
        ( check_app "${apps[0]}" ) || status=1   # subshell: a failure must not skip detach
    fi
    hdiutil detach "$mount" -quiet || hdiutil detach "$mount" -force -quiet
    rmdir "$mount" 2>/dev/null || true
    if [[ -f "$dmg.sha256" ]]; then
        (cd "$(dirname "$dmg")" && shasum -a 256 -c "$(basename "$dmg").sha256") || status=1
    fi
    [[ $status -eq 0 ]] || fail "DMG verification failed – $dmg"
    echo "DMG verified – $dmg"
}

if [[ "${1:-}" == "--verify" ]]; then
    [[ $# -eq 2 ]] || fail "Usage: $0 --verify <file.dmg>"
    verify_dmg "$2"
    exit 0
fi
[[ $# -ge 1 && $# -le 2 ]] || fail "Usage: $0 <App.app> [output folder] | --verify <file.dmg>"

app="${1%/}"
out_dir="${2:-$PWD/build/bench/dist}"
check_app "$app"
plist="$app/Contents/Info.plist"
name="$(plutil -extract CFBundleName raw "$plist")"
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
[[ -n "$name" && "$name" != */* && "$version" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "Invalid name or version in Info.plist"
file="${name// /-}-$version.dmg"

mkdir -p "$out_dir"
stage="$(mktemp -d "$out_dir/.stage.XXXXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/root"
staged="$stage/root/$(basename "$app")"
ditto "$app" "$staged"
if [[ -n "$profile" ]]; then
    # The app gets its own ticket, so it also opens offline after it has been copied out of the image.
    ditto -c -k --keepParent "$staged" "$stage/app.zip"
    notarize "$stage/app.zip"
    xcrun stapler staple "$staged"
    xcrun stapler validate "$staged"
    spctl --assess --type execute --verbose=2 "$staged"
fi
ln -s /Applications "$stage/root/Applications"
hdiutil create -quiet -volname "$name" -srcfolder "$stage/root" -fs HFS+ -format UDZO -ov "$stage/$file"
if [[ -n "$identity" ]]; then
    codesign --force --sign "$identity" --timestamp "$stage/$file"
fi
if [[ -n "$profile" ]]; then
    notarize "$stage/$file"
    xcrun stapler staple "$stage/$file"
    xcrun stapler validate "$stage/$file"
    spctl --assess --type open --context context:primary-signature --verbose=2 "$stage/$file"
else
    echo "Note: the DMG is not notarized. It is only for this Mac or for testers who know how to open such an app."
fi
(cd "$stage" && shasum -a 256 "$file" > "$file.sha256")
verify_dmg "$stage/$file"
mv -f "$stage/$file" "$out_dir/$file"
mv -f "$stage/$file.sha256" "$out_dir/$file.sha256"
echo "Local DMG ready – $out_dir/$file"
cat "$out_dir/$file.sha256"
