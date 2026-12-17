#!/bin/bash
# Diagnostic fallback when a different module prevents linking the shared test runner.
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch=${FREEGLIDE_SCRATCH_PATH:-.build-speech}
swift build --scratch-path "$scratch" --target FreeglideSpeech -Xswiftc -warnings-as-errors
bin=$(swift build --scratch-path "$scratch" --show-bin-path)
# Use the same assertions, counter and checkSpeech entry point. Do not modify the runner.
sed '/^@main/,$d' Sources/FreeglideChecks/CheckSuite.swift > "$scratch/isolated.swift"
cat >> "$scratch/isolated.swift" <<'EOF'
@main enum SpeechOnly {
    @MainActor static func main() async {
        let suite = CheckSuite()
        await checkSpeech(suite)
        print("\(suite.passed) passed, \(suite.failed) failed in 1 check group")
        if suite.failed != 0 { exit(1) }
    }
}
EOF
flags=(-I "$bin")
if [[ ${FREEGLIDE_WITH_WHISPER:-0} == 1 ]]; then
    flags+=(-F "$bin" -framework whisper -Xlinker -rpath -Xlinker "$bin")
fi
swiftc -D FREEGLIDE_SPEECH_ONLY -swift-version 6 -warnings-as-errors -parse-as-library -package-name "$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | tr -c '[:alnum:]\n' '_')" \
    -target arm64-apple-macos26.0 "${flags[@]}" "$bin/FreeglideCore.o" "$bin/FreeglideSpeech.o" \
    "$scratch/isolated.swift" Sources/FreeglideChecks/Speech/*.swift -o "$scratch/isolated"
"$scratch/isolated"
