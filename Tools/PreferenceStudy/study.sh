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
# Public phrase weights from the compiled pinyin table (for weigh.py).
bash -c 'args=(.build/out/Intermediates.noindex/VimeEngine.build/Debug/CRime-t.build/Objects-normal/*/*common-args.resp)
    xcrun clang++ @"${args[0]}" -mmacosx-version-min=14.0 Tools/PreferenceStudy/Weights.cpp .build/out/Products/Debug/CRime.o -o "$0/weights"' "$dest" 2>/dev/null
cat Tools/PreferenceStudy/pairs.txt Tools/PreferenceStudy/fresh.txt | awk '{print $1, $2; print $1, $4}' \
    | "$dest/weights" "$VIME_RESOURCES/RimeData.bundle/vime_pinyin.table.bin" > "$dest/weights.tsv"
# Optional natural contexts: TATOEBA=/path/to/cmn_sentences.tsv (the Tatoeba
# per-language export, https://downloads.tatoeba.org/exports/per_language/cmn/).
if [[ -n "${TATOEBA:-}" ]]; then
    bash -c 'args=(.build/out/Intermediates.noindex/VimeEngine.build/Debug/CRime-t.build/Objects-normal/*/*common-args.resp)
        xcrun clang++ @"${args[0]}" -mmacosx-version-min=14.0 -I Dependencies/VimeRime/Sources/CRime/include \
            Tools/PreferenceStudy/Simplify.cpp .build/out/Products/Debug/CRime.o -o "$0/simplify"' "$dest" 2>/dev/null
    "$dest/simplify" "$VIME_RESOURCES/RimeData.bundle" < "$TATOEBA" > "$dest/cmn_simplified.tsv"
    python3 -I Tools/PreferenceStudy/natural.py "$dest/cmn_simplified.tsv" "$dest/natural.tsv"
    for split in old fresh; do
        for side in 0 1; do
            "$dest/study" "$VIME_RESOURCES" "$side" "$split" "$dest/natural.tsv" > "$dest/natural-$split-$side.ndjson"
        done
    done
fi
[[ -f Tools/PreferenceStudy/study.py ]] && python3 Tools/PreferenceStudy/study.py "$dest" && python3 Tools/PreferenceStudy/weigh.py "$dest"
if [[ -n "${TATOEBA:-}" ]]; then python3 Tools/PreferenceStudy/naturalweigh.py "$dest"; fi
