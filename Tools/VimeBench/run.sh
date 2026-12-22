#!/bin/bash
# One fresh output directory per run. Nothing is installed.
set -euo pipefail
cd "$(dirname "$0")/../.."
t=Tools/VimeBench
o=${1:?absolute output path required}
[[ "$o" = /* ]] || exit 2
unset BENCH_LAYOUT BENCH_REVERSE REPLAY
export BENCH_KEY_MS=40 BENCH_FINAL_MS=150
python3 -B "$t/test_bench.py"
bash "$t/build.sh" "$o"
bash "$t/measure.sh" "$o"
bash "$t/cache.sh" "$o"
bash "$t/checks.sh" "$o"
bash "$t/confirm.sh" "$o"
python3 -B "$t/analyze.py" "$o/traces"
python3 -B "$t/checks.py" "$o"
python3 -B "$t/confirm.py" "$o"
