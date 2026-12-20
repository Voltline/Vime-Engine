#!/bin/bash
set -euo pipefail
src=$(cd "$(dirname "$0")" && pwd)
cd "$1"
tmp=$(mktemp -d "$3/replay.XXXXXX")
out=.build/out/Products/Debug
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Debug/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
objects=()
for file in "$out"/*.o; do
    if [[ "$file" != */CRime.o ]]; then objects+=("$file"); fi
done
xcrun clang++ -std=c++17 -O2 -mmacosx-version-min=14.0 -c "$src/toggle.cpp" -o "$tmp/toggle.o"
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$out" "${flags[@]}" "$src/Replay.swift" "$src/Assess.swift" "$src/InitialsPolicy.swift" "$src/Generation.swift" \
    "${objects[@]}" "$tmp/toggle.o" "$3/pkg/.build/out/Products/Release/CRime.o" -lc++ -o "$tmp/replay"
cd "$src"
mode=${4:-admission}
runner=${mode/edits/trust}
runner=${runner/blind/duplicate}
runner=${runner/verify/duplicate}
runner=${runner/probe/duplicate}
runner=${runner/pauses/duplicate}
python3 -B - "$mode" <<'PYTHON' | "$tmp/replay" "$2" "$tmp" "$runner"
from cases import cases, scoring, holdout, trust, abbreviation_edits, repeat_controls, blind, positive_probe, pauses
import sys
mode=sys.argv[1]
if mode=='admission':
    rows=[*cases(),*holdout()]
elif mode in ('generation','correction','budget','batch','prefix'):
    rows=[*scoring(),*holdout()]
elif mode in ('trust','secondary','reserve','segments'):
    rows=[*trust(),*scoring(),*holdout()]
    if mode in ('reserve','segments'):
        rows.extend(repeat_controls())
elif mode=="pauses":
    rows=list(pauses())
elif mode=="probe":
    rows=list(positive_probe())
elif mode=="blind":
    rows=list(blind())
elif mode in ('duplicate','verify','joint'):
    rows=[*repeat_controls(),*abbreviation_edits(),*(r for r in trust() if r[0]=='abbr'),
          *(r for r in cases() if r[0]=='short')]
    if mode in ('verify','joint'):
        rows.extend(blind())
        rows.extend(positive_probe())
elif mode=='edits':
    rows=list(abbreviation_edits())
else:
    raise ValueError(mode)
for row in rows:
    print(*row)
PYTHON
