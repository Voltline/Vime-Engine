#!/bin/bash
set -euo pipefail
: "${VIME_RESOURCES:?Set VIME_RESOURCES to the local resource bundle}"
dest=$(mktemp -d /private/tmp/vime-m8-check.XXXXXX)
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" Tools/M8/RankingProbe.swift "$out"/*.o -lc++ -o "$dest/rank"
"$dest/rank" "$VIME_RESOURCES"
for round in {1..5}; do
    for mode in standard double probation; do
        /usr/bin/time -l "$dest/rank" "$mode" 2>&1 | grep -E '^(standard|double|probation)|maximum resident|peak memory'
    done
done
for round in {1..3}; do
    for mode in standard double probation; do
        /usr/bin/time -l "$dest/rank" "$VIME_RESOURCES" "$mode" 2>&1 | grep -E '^combined|maximum resident|peak memory'
    done
done
