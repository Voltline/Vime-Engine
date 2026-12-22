#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
t=Tools/VimeBench
out=$1
export BENCH_KEY_MS=40 BENCH_FINAL_MS=150 BENCH_LAYOUT=initials,mixed,full,typo
unset BENCH_REVERSE
mkdir "$out/transfer"
export out t
printf '%s\n' V1 V4 V3 V6 | xargs -P "${BENCH_JOBS:-1}" -n 1 bash -ec '
    "$out/replay" "$1" "$t/transfer.txt" > "$out/transfer/$1.jsonl" 2> "$out/transfer/$1.log"
' _
python3 -B "$t/transfer.py" "$out/transfer"
mkdir "$out/serial"
export BENCH_LAYOUT=initials,mixed BENCH_REVERSE=1
for v in V6 V1; do
    "$out/replay" "$v" "$t/transfer.txt" > "$out/serial/$v.jsonl" 2> "$out/serial/$v.log"
done
python3 -B "$t/transfer.py" "$out/serial" --serial
