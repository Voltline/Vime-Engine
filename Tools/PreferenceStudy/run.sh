#!/bin/bash
set -euo pipefail
: "${VIME_RESOURCES:?Set VIME_RESOURCES to the local resource bundle}"
dest=$(mktemp -d /private/tmp/vime-preference.XXXXXX)
echo "$dest"
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" Tools/PreferenceStudy/Replay.swift "$out"/*.o -lc++ -o "$dest/rank"
if [[ ${1:-} == decision ]]; then
    for split in fresh old; do
        for side in 0 1; do
            "$dest/rank" "$VIME_RESOURCES" "$side" "$split" > "$dest/$split-$side.tsv"
        done
    done
    python3 Tools/PreferenceStudy/decision.py "$dest"
    exit 0
fi
for side in 0 1; do
    "$dest/rank" "$VIME_RESOURCES" "$side" > "$dest/$side.tsv"
done
python3 Tools/PreferenceStudy/report.py "$dest/"[01].tsv
