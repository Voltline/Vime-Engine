#!/bin/bash
# Secondary replication, independent of the main matrix; AB/BA, reversed case order.
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$1
mkdir "$out/initials"
export BENCH_LAYOUT=initials
for rep in 0 1 2 3; do
    if (( rep % 2 )); then order='V3 V1'; else order='V1 V3'; fi
    export BENCH_REVERSE=$((rep/2))
    for v in $order; do
        "${REPLAY:-$out/replay}" "$v" Tools/VimeBench/cases.txt >"$out/initials/$v-$rep.jsonl"
    done
done
