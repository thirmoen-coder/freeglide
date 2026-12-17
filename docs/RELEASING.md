# Releasing

How to make a release that ordinary users can open without a Gatekeeper warning. The scripts never create certificates or profiles and change no settings. Without the environment variables below they only make a local build and upload nothing.

## Local build

```sh
Tools/Speech/prepare.sh
FREEGLIDE_WITH_WHISPER=1 Tools/build.sh
```

The app is ad hoc signed with the Hardened Runtime. macOS refuses to let an ad hoc signed program with the Hardened Runtime load an ad hoc signed framework, because neither has a Team ID. The local build with speech therefore gets the entitlement `com.apple.security.cs.disable-library-validation`. A build without speech does not.

## Release with Developer ID and notarization

Done once by the person who releases:

1. A valid **Developer ID Application** certificate in the keychain.
2. A notarization profile made with `xcrun notarytool store-credentials <profile>`.

Build, sign, notarize and staple:

```sh
export FREEGLIDE_SIGN_IDENTITY="Developer ID Application: Name (TEAMID)"
export FREEGLIDE_NOTARY_PROFILE=<profile>
Tools/Speech/prepare.sh
FREEGLIDE_WITH_WHISPER=1 Tools/build.sh
Tools/Distribution/make-dmg.sh build/Freeglide.app build/release
```

`Tools/build.sh` signs the framework and the app with the identity, `--options runtime` and a secure timestamp. Library validation is complete, because both have the same Team ID. The script stops if the identity is not a Developer ID Application, or if the Hardened Runtime or timestamp is missing.

`Tools/Distribution/make-dmg.sh` does this when both variables are set:

1. Checks the signature, Hardened Runtime and Developer ID.
2. Sends the app to notarization and waits. Anything but `Accepted` stops the release.
3. Staples the ticket to the app and checks it with `stapler validate` and `spctl --assess --type execute`.
4. Makes, signs, notarizes and staples the DMG, and checks it with `spctl --assess --type open`.
5. Writes the SHA-256 of the DMG next to the file.

Try the DMG on a Mac that has not built the app before you publish it. This flow has not been run with a real Developer ID yet.

## Reproducible build

The same commit, Swift version and SDK should give the same executable:

- Source paths are written as `/freeglide` with `-file-prefix-map`.
- Debug paths to object files are left out when linking (`-Xlinker -S`).
- Search paths from the build machine are removed before signing.

One thing remains: Swift puts the length of the original source path into a closure check (`swift_isEscapingClosureAtFileLocation`), even when the path is rewritten. The executable is therefore equal only when the physical path has the same length. Build releases in a fixed folder, `/tmp/freeglide`.

To verify a release, use the Swift and SDK versions in its release notes:

```sh
git clone https://github.com/thirmoen-coder/freeglide.git /tmp/freeglide
cd /tmp/freeglide
git checkout <tag>
Tools/Speech/prepare.sh
FREEGLIDE_WITH_WHISPER=1 Tools/build.sh
cp build/Freeglide.app/Contents/MacOS/FreeglideApp /tmp/unsigned
codesign --remove-signature /tmp/unsigned
shasum -a 256 /tmp/unsigned
```

Compare with the executable in the published app after removing its signature the same way. State the Swift version, SDK version, commit and SHA-256 of both the DMG and the unsigned executable in the release notes.
