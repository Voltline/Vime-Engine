#!/bin/bash
# Apple Silicon, SwiftPM Release layout shared with Tools/M4/link.sh.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${VIME_RIME_DATA:?Set VIME_RIME_DATA to RimeData.bundle}"
: "${M4_MODEL_BUNDLE:?Set M4_MODEL_BUNDLE to the local model resources}"
results=${1:?Provide an unused results directory}
mkdir "$results"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Rime opens the explicit path, but sentence correction resolves its
# character readings through Bundle.main beside the replay executable.
VIME_RIME_DATA="$(cd "$VIME_RIME_DATA" && pwd -P)"
if [[ ! -s "$VIME_RIME_DATA/vime_pinyin.table.bin" ]]; then
    echo "Missing vime_pinyin.table.bin in VIME_RIME_DATA" >&2
    exit 1
fi
ln -s "$VIME_RIME_DATA" "$tmp/RimeData.bundle"
out=.build/out/Products/Release
swift build --build-tests -c release
python3 Tools/M7/overlay.py "$PWD" "$tmp"
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Release/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
files=()
while IFS= read -r file; do
    if [[ -f "$tmp/${file##*/}" ]]; then file="$tmp/${file##*/}"; fi
    files+=("$file")
done < .build/out/Intermediates.noindex/VimeEngine.build/Release/VimeCore-t.build/Objects-normal/arm64/VimeCore.SwiftFileList
swiftc -O -whole-module-optimization -enable-testing -module-name VimeCore -swift-version 5 \
    -enable-upcoming-feature MemberImportVisibility -target arm64-apple-macosx15.0 \
    -emit-module -emit-module-path "$tmp/VimeCore.swiftmodule" -c -o "$tmp/core.o" \
    -I "$out" "${flags[@]}" "${files[@]}"
objects=()
for obj in "$out"/*.o; do
    if [[ "$obj" != "$out/VimeCore.o" ]]; then objects+=("$obj"); fi
done
if [[ ${2:-pilot} == motion || ${2:-pilot} == pairs ]]; then
    swiftc -O -parse-as-library -I "$tmp" -I "$out" "${flags[@]}" Tools/M7/Motion.swift \
        "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/Motion"
    cat Tools/M7/publish.txt Tools/M7/motion-extra.txt > "$tmp/inputs"
    if [[ $2 == pairs ]]; then
        cat Tools/M7/pairs.txt >> "$tmp/inputs"
        for pair in 1 0; do
            M7_MODE=B M7_STEADY=1 M7_PAIR=$pair "$tmp/Motion" "$tmp/inputs" > "$results/$pair.jsonl"
        done
        python3 Tools/M7/motion.py "$results/0.jsonl" "$results/1.jsonl" --pairs
        exit 0
    fi
    for steady in 0 1; do
        M7_MODE=B M7_PAIR=0 M7_STEADY=$steady "$tmp/Motion" "$tmp/inputs" > "$results/$steady.jsonl"
    done
    python3 Tools/M7/motion.py "$results/0.jsonl" "$results/1.jsonl"
    exit 0
fi
if [[ ${2:-pilot} == publication ]]; then
    for source in Start Publish; do
        swiftc -O -parse-as-library -I "$tmp" -I "$out" "${flags[@]}" "Tools/M7/$source.swift" \
            "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/$source"
    done
    bash Tools/M7/start.sh "$tmp/Start" "$results"
    M7_MODE=B "$tmp/Publish" Tools/M7/publish.txt > "$results/publish.jsonl"
    python3 Tools/M7/publication.py "$results"
    exit 0
fi
if [[ ${2:-pilot} == stress ]]; then
    for source in Context Pilot; do
        swiftc -O -parse-as-library -I "$tmp" -I "$out" "${flags[@]}" "Tools/M7/$source.swift" \
            "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/$source"
    done
    bash Tools/M7/stress.sh "$tmp/Context" Tools/M7 "$results"
    bash Tools/M7/cold.sh "$tmp/Pilot" "$results"
    mkdir "$results/long"
    M7_LONG=1 bash Tools/M7/cold.sh "$tmp/Pilot" "$results/long"
    python3 Tools/M7/stress.py "$results"
    exit 0
fi
source=Pilot
modes="B A C D"
if [[ ${2:-pilot} == context ]]; then
    source=Context
    modes="A C D"
    mkdir "$results/neutral"
fi
swiftc -O -parse-as-library -I "$tmp" -I "$out" "${flags[@]}" "Tools/M7/$source.swift" \
    "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/run"
for mode in $modes; do
    if [[ $source == Context ]]; then
        M7_MODE="$mode" "$tmp/run" Tools/M7/cases.txt > "$results/$mode.jsonl"
        M7_MODE="$mode" "$tmp/run" Tools/M7/cases.txt 我想看看 > "$results/neutral/$mode.jsonl"
    else
        M7_MODE="$mode" "$tmp/run" > "$results/$mode.jsonl"
    fi
done
if [[ $source == Context ]]; then
    python3 Tools/M7/context_report.py "$results"
    python3 Tools/M7/context_report.py "$results/neutral"
else
    python3 Tools/M7/report.py "$results"
fi
