#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$1
out=.build/out/Products/Release
source Tools/VimeBench/link.sh
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$tmp" -I "$out" "${flags[@]}" Tools/VimeBench/Cache.swift \
    "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/cache"
"$tmp/cache" Tools/VimeBench/cases.txt > "$tmp/cache.csv"
swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$tmp" -I "$out" "${flags[@]}" Tools/VimeBench/Feedback.swift \
    "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/feedback"
"$tmp/feedback" Tools/VimeBench/cases.txt > "$tmp/feedback.csv"
