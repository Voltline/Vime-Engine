#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
dest=${1:?scratch}
mkdir -p "$dest"
config=${CONFIG:-Release}
out=.build/out/Products/$config
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/"$config"/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
for name in "${@:2}"; do
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" "Tools/M8/Lifetime/$name.swift" "$out"/*.o -lc++ -o "$dest/$name"
done
