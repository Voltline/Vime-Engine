#!/bin/bash
set -euo pipefail
export VIME_RESOURCES="$1"
dest=$(mktemp -d /private/tmp/vime-m8-replay.XXXXXX)
echo "$dest"
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" Tools/M8/Replay.swift "$out"/*.o -lc++ -o "$dest/session"
"$dest/session" "$VIME_RESOURCES" "$dest" <"$2" >"$dest/flags"
