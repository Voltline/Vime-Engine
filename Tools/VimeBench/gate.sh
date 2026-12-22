#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export BENCH_LAYOUT=initials,mixed,full,typo BENCH_KEY_MS=40 BENCH_FINAL_MS=150
unset BENCH_REVERSE
export out=$1
mkdir "$out/gate"
printf '%s\n' V1 V7 | xargs -P "${BENCH_JOBS:-1}" -n 1 bash -ec '
    "$out/replay" "$1" Tools/VimeBench/transfer.txt > "$out/gate/$1.jsonl" 2> "$out/gate/$1.log"
' _
python3 -B Tools/VimeBench/transfer.py "$out/gate" --gate
mkdir "$out/short"
export BENCH_REVERSE=1 BENCH_LAYOUT=initials
for v in V7 V1; do
    "$out/replay" "$v" Tools/VimeBench/transfer.txt > "$out/short/$v.jsonl" 2> "$out/short/$v.log"
done
python3 -B Tools/VimeBench/transfer.py "$out/short" --serial --gate
