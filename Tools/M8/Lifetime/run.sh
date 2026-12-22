#!/bin/bash
# Run on a Mac with the normally provisioned Rime data and Chinese model.
set -euo pipefail
cd "$(dirname "$0")/../../.."
: "${VIME_RESOURCES:?Set VIME_RESOURCES to the iOS Shared/Resources directory}"
L=Tools/M8/Lifetime
T=$(mktemp -d /private/tmp/m8-life.XXXXXX)
echo "Output $T"
swift build -c release --target VimeCore --disable-automatic-resolution -Xswiftc -enable-testing -j 5
CONFIG=Release bash "$L/build.sh" "$T" Matrix Drift Life Edges
"$T/Life" >"$T/events.txt"
"$T/Edges" >"$T/edges2.txt"
"$T/Drift" "$VIME_RESOURCES" >"$T/drift.txt"
"$T/Matrix" "$VIME_RESOURCES" >"$T/matrix.txt"
for i in 0 1 2; do
    for m in {0..7}; do
        "$T/Life" $(((m+3*i)%8)) >>"$T/pooled$i.txt"
    done
done
for mask in 0 1 2 7; do
    "$T/Life" "$mask" --paced >"$T/paced$mask.txt"
done
python3 "$L/summary.py" "$T" | tee "$T/summary.txt"
