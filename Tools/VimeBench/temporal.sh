#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$1
out=.build/out/Products/Release
source Tools/VimeBench/link.sh
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$tmp" -I "$out" "${flags[@]}" Tools/VimeBench/Temporal.swift \
    "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/temporal"
"$tmp/temporal" V7 > "$tmp/temporal.csv"
grep -Fq 'shared = ChinesePersonalRankingCache(directory: nil)' "$tmp/ChinesePersonalRankingCache.swift"
for mode in ordinary space tap; do
    "$tmp/temporal" V7 "$mode"
done
