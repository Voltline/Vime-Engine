#!/bin/bash
# Supply the public spelling corpus and a fresh output directory.
set -euo pipefail
data=$(cd "$1" && pwd)
mkdir "$2"
tmp=$(cd "$2" && pwd)
cd "$(dirname "$0")/../../.."
src=Tools/VimeBench/TypingIntent
out=.build/out/Products/Release
source Tools/VimeBench/link.sh
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 -I "$out" "${flags[@]}" "$src"/*.swift \
    "$out/VimeCore.o" "${objects[@]}" -lc++ -o "$tmp/aging"
for mode in english noenglish; do
    "$tmp/aging" "$data" "$tmp/$mode" "$mode"
done
python3 -B "$src/analyze.py" "$tmp" > "$tmp/summary.csv"
