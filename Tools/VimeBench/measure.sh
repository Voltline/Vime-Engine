#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
out=$1
src=Tools/VimeBench
: "${VIME_RESOURCES:?set to iOS Shared/Resources}"
: "${BENCH_JOBS:=1}"
: "${BENCH_KEY_MS:=40}"
: "${BENCH_FINAL_MS:=150}"
export BENCH_KEY_MS BENCH_FINAL_MS
mkdir "$out/traces"
printf 'jobs=%s key_ms=%s final_ms=%s\n' "$BENCH_JOBS" "$BENCH_KEY_MS" "$BENCH_FINAL_MS" > "$out/traces/config"
export out src
printf '%s\n' V1 V3 V0 V2 V4 V5 | xargs -n 1 -P "$BENCH_JOBS" bash -ec '
    /usr/bin/time -l "$out/replay" "$1" "$src/cases.txt" > "$out/traces/$1.jsonl" 2> "$out/traces/$1.log"
    echo "$1 complete"
' _
