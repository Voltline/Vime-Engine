#!/bin/bash
set -euo pipefail
dest=$(mktemp -d /private/tmp/vime-m8-check.XXXXXX)
cp "$1"/Sources/VimeCore/Personalization/Feedback/*.swift "$2"/Sources/VimeCore/Personalization/Model/*.swift "$dest/"
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" "$dest"/*.swift Tools/M8/{Integration,ModelAdapter}.swift "$out"/*.o -lc++ -o "$dest/check"
"$dest/check"
