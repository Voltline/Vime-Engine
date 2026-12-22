#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
o=$1
t=Tools/VimeBench
mkdir -p "$o/checks"
case "${2:-all}" in
    all|phrases|timing) ;;
    *) exit 2 ;;
esac
if [[ ${2:-all} != phrases ]]; then
    "$o/replay" V1 "$t/cases.txt" > "$o/checks/repeat.jsonl"
    BENCH_FINAL_MS=450 "$o/replay" V1 "$t/cases.txt" > "$o/checks/long.jsonl"
fi
if [[ ${2:-all} != timing ]]; then
    for v in V0 V1; do
        "$o/replay" "$v" "$t/phrases.txt" > "$o/checks/phrase-$v.jsonl"
    done
fi
