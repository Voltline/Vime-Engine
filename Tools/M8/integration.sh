#!/bin/bash
set -euo pipefail
dest=$(mktemp -d /private/tmp/vime-m8-check.XXXXXX)
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
if [[ "${1:-}" == "--aging" ]]; then
    swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" Tools/M8/AgingProbe.swift "$out"/*.o -lc++ -o "$dest/probe"
    "$dest/probe"
    if [[ -n "${VIME_RIME_DATA:-}" ]]; then "$dest/probe" "$VIME_RIME_DATA"; fi
    exit 0
fi
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" Tools/M8/{Integration,ModelAdapter}.swift "$out"/*.o -lc++ -o "$dest/check"
"$dest/check"
if [[ -n "${VIME_RIME_DATA:-}" ]]; then
    "$dest/check" "$VIME_RIME_DATA" disabled
    "$dest/check" "$VIME_RIME_DATA" enabled
fi
