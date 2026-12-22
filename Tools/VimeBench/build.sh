#!/bin/bash
# Apple Silicon, SwiftPM Release. Compile instrumented copies outside Sources.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${VIME_RESOURCES:?Set VIME_RESOURCES to the iOS Shared/Resources directory}"
res=$(cd "$VIME_RESOURCES" && pwd -P)
test -s "$res/RimeData.bundle/vime_pinyin.table.bin"
mkdir "$1"
tmp=$(cd "$1" && pwd)
ln -s "$res/RimeData.bundle" "$tmp/RimeData.bundle"
out=.build/out/Products/Release
swift build -c release --target VimeCore -j 6
python3 Tools/VimeBench/overlay.py "$tmp"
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
swiftc -O -parse-as-library -I "$tmp" -I "$out" "${flags[@]}" Tools/VimeBench/Replay.swift \
    "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/replay"
git rev-parse HEAD > "$tmp/revision"
swift --version >> "$tmp/revision"
shasum -a 256 Tools/VimeBench/cases.txt "$res/RimeData.bundle/vime_pinyin.table.bin" >> "$tmp/revision"
shasum -a 256 Tools/VimeBench/phrases.txt "$res"/VimeLMManifestZh*.json >> "$tmp/revision"
