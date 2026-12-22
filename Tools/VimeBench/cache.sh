#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$1
out=.build/out/Products/Release
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Release/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
objects=()
for obj in "$out"/*.o; do
    if [[ "$obj" != "$out/VimeCore.o" ]]; then objects+=("$obj"); fi
done
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$tmp" -I "$out" "${flags[@]}" Tools/VimeBench/Cache.swift \
    "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/cache"
"$tmp/cache" Tools/VimeBench/cases.txt > "$tmp/cache.csv"
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$tmp" -I "$out" "${flags[@]}" Tools/VimeBench/Feedback.swift \
    "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/feedback"
"$tmp/feedback" Tools/VimeBench/cases.txt > "$tmp/feedback.csv"
