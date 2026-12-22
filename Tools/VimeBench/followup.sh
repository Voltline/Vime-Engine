#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$1
: "${VIME_RESOURCES:?set to iOS Shared/Resources}"
out=.build/out/Products/Release
source Tools/VimeBench/link.sh
for name in Cache Expression Motion Retention; do
    swiftc -O -parse-as-library -module-cache-path "$tmp/modules" -I "$tmp" -I "$out" "${flags[@]}" "Tools/VimeBench/$name.swift" \
        "$tmp/core.o" "${objects[@]}" -lc++ -o "$tmp/$name-study"
done
"$tmp/Expression-study" > "$tmp/expression.csv"
"$tmp/Motion-study" > "$tmp/motion.csv"
"$tmp/Cache-study" Tools/VimeBench/cases.txt --adaptive > "$tmp/admission.csv"
"$tmp/Cache-study" Tools/VimeBench/cases.txt > "$tmp/control.csv"
"$tmp/Retention-study" Tools/VimeBench/cases.txt > "$tmp/retention.csv"
