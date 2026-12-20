#!/bin/bash
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
cd "$1"
out=.build/out/Products/Release
tmp=$(mktemp -d "$3/flow.XXXXXX")
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Release/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
sources=("$src/Flow.swift")
if [[ ${4:-} == parity ]]; then
    git show dcfb5392b116fa35dda1f98ee76d0dd532d4db2b:Sources/VimeCore/Chinese/ChineseCandidateRanking.swift \
      | sed '/One reordering request/,$d;s/ChineseCandidateRanking/LegacyRanking/g' >"$tmp/base"
    { echo '@testable import VimeCore'; cat "$tmp/base"; echo '}'; } >"$tmp/LegacyRanking.swift"
    sources=("$tmp/LegacyRanking.swift" "$src/FlowParity.swift")
fi
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$out" "${flags[@]}" "${sources[@]}" "$out"/*.o -lc++ -o "$2"
