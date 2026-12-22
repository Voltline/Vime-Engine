#!/bin/bash
# First two prompts in a fresh process, with the same prompts again after warm-up.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$1
mkdir "$out/startup"
export BENCH_LAYOUT=initials BENCH_KEY_MS=40 BENCH_FINAL_MS=450
unset BENCH_REVERSE
for i in 1 2; do tail -1 Tools/VimeBench/transfer.txt; done > "$out/startup/cases.txt"
for i in 0 1 2 3; do
    order='V1 V7'
    if (( i % 2 )); then order='V7 V1'; fi
    for v in $order; do
        "$out/replay" "$v" "$out/startup/cases.txt" > "$out/startup/$v-$i.jsonl"
    done
done
python3 -B Tools/VimeBench/startup.py "$out/startup"
