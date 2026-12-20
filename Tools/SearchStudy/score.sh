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
if [[ "$name" == Session && "${5:-}" == nine ]]; then
    python3 -B -c 'from cases import cases
for row in cases():
    if row[0]=="nine": print(*row)' | VIME_RESOURCES="$2" "$tmp/score" "$2" "$tmp" nine
    exit
fi
if [[ "$name" == Session && "${5:-}" == recovered ]]; then
    python3 -B -c 'from cases import recovered
for row in recovered(): print(*row)' | VIME_RESOURCES="$2" "$tmp/score" "$2" "$tmp"
    exit
fi
if [[ "$name" == Session ]]; then
    python3 -B -c 'from cases import positive_probe, blind, abbreviation_edits, trust
for row in positive_probe():
    if row[0]=="probeClean": print(*row)
for row in list(blind())[:80]:
    if row[0]=="blindClean": print(*row)
for row in [r for r in abbreviation_edits() if r[0]=="abbrRepeat"][:24]: print(*row)
for row in list(trust())[:20]: print(*row)' | VIME_RESOURCES="$2" "$tmp/score" "$2" "$tmp"
    exit
fi
if [[ "$name" == Pool ]]; then
    python3 -B pools.py "$3" "$2/RimeData.bundle" | "$tmp/score" "$2"
    exit
fi
python3 -B -c 'from cases import scoring
for row in scoring(): print(*row)' | "$tmp/score" "$2" "$tmp"
