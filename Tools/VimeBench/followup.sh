#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$1
: "${VIME_RESOURCES:?set to iOS Shared/Resources}"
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
for name in Cache Expression Motion; do
    swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$tmp" -I "$out" "${flags[@]}" "Tools/VimeBench/$name.swift" \
        "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/$name-study"
done
"$tmp/Expression-study" > "$tmp/expression.csv"
"$tmp/Motion-study" > "$tmp/motion.csv"
"$tmp/Cache-study" Tools/VimeBench/cases.txt --adaptive > "$tmp/admission.csv"
"$tmp/Cache-study" Tools/VimeBench/cases.txt > "$tmp/control.csv"
