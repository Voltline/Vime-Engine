#!/bin/bash
# Context study: frozen menus (Codex's Replay loop) plus cross-sentence cases.
# Usage: VIME_RESOURCES=/path/to/Vime/Shared/Resources bash Tools/PreferenceStudy/study.sh
set -euo pipefail
: "${VIME_RESOURCES:?Set VIME_RESOURCES to the local resource bundle}"
dest=$(mktemp -d /private/tmp/vime-preference-study.XXXXXX)
echo "$dest"
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
swiftc -O -parse-as-library -module-cache-path "$dest/modules" -I "$out" "${flags[@]}" Tools/PreferenceStudy/Study.swift "$out"/*.o -lc++ -o "$dest/study"
for split in old fresh; do
    for side in 0 1; do
        # One at a time: concurrent Core ML loads of the package fail.
        "$dest/study" "$VIME_RESOURCES" "$side" "$split" > "$dest/$split-$side.jsonl"
    done
done
[[ -f Tools/PreferenceStudy/study.py ]] && python3 Tools/PreferenceStudy/study.py "$dest"
