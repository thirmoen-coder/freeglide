#!/bin/bash
# paced = original WAVs, pause = add 240 ms silence, burst = throughput only.
# Only read existing model files. No downloads or microphone.
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
export FREEGLIDE_WITH_WHISPER=1
scratch=${FREEGLIDE_SCRATCH_PATH:-.build-speech}
audio=$scratch/nora
mkdir -p "$audio"
mode=${1:-paced}
[[ $mode == paced || $mode == burst || $mode == pause || $mode == prepare ]] || exit 2
shift || true
swift build --scratch-path "$scratch" --target FreeglideSpeech -Xswiftc -warnings-as-errors
bin=$(swift build --scratch-path "$scratch" --show-bin-path)
swiftc -O -swift-version 6 -warnings-as-errors -parse-as-library -package-name "$(basename "$PWD" | tr '[:upper:]' '[:lower:]' | tr -c '[:alnum:]\n' '_')" \
    -target arm64-apple-macos26.0 -I "$bin" -F "$bin" -framework whisper \
    -Xlinker -rpath -Xlinker "$bin" "$bin/FreeglideCore.o" "$bin/FreeglideSpeech.o" \
    Tools/Speech/Benchmark.swift -o "$scratch/benchmark"
if ! cmp -s Tools/Speech/commands.txt "$audio/commands.txt" || [[ ! -s "$audio/67.wav" ]]; then
    i=0
    while IFS= read -r line; do
        say -v Nora -o "$audio/$i.aiff" "$line"
        afconvert -f WAVE -d LEI16@16000 -c 1 "$audio/$i.aiff" "$audio/$i.wav"
        i=$((i + 1))
    done < Tools/Speech/commands.txt
    cp Tools/Speech/commands.txt "$audio/commands.txt"
fi
[[ $mode != prepare ]] || exit 0
if [[ $# == 0 ]]; then set -- small large; fi
for model in "$@"; do
    case "$model" in
        small) path=${NB_SMALL_PATH:-"$HOME/Library/Application Support/app.freeglide.Freeglide/Speech/nb-whisper-small-q5_0.bin"} ;;
        large) path=${NB_LARGE_PATH:?Set the path of a local NB-Whisper Large Q5_0 file} ;;
        turbo) path=${TURBO_PATH:?Set the path of a local Whisper Large v3 Turbo Q5_0 file} ;;
        *) exit 2 ;;
    esac
    stem="$scratch/$model-$mode"
    {
        uptime
        top -l 1 | head || true
        sysctl vm.swapusage
        ioreg -r -c AGXAccelerator -d 1 | grep 'PerformanceStatistics' | grep -oE '"Device Utilization %"=[0-9]+' || true
    } | tee "$stem.load"
    "$scratch/benchmark" "$model" "$path" "$audio" "$mode" | tee "$stem.tsv"
done
