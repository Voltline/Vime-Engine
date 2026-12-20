#!/bin/bash
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
cd "$1"
out=.build/out/Products/Debug
tmp=$(mktemp -d "$3/score.XXXXXX")
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
name=${4:-Score}
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$out" "${flags[@]}" "$src/$name.swift" "$out"/*.o -lc++ -o "$tmp/score"
cd "$src"
if [[ "$name" == Pool ]]; then
    python3 -B pools.py "$3" "$2/RimeData.bundle" | "$tmp/score" "$2"
    exit
fi
python3 -B -c 'from cases import scoring
for row in scoring(): print(*row)' | "$tmp/score" "$2" "$tmp"
