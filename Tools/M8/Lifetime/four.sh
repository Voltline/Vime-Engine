#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
: "${VIME_RESOURCES:?Set VIME_RESOURCES to the local iOS Shared/Resources directory}"
L=Tools/M8/Lifetime
T=$(mktemp -d /private/tmp/m8-four.XXXXXX)
echo "Output $T"
swift build -c release --target VimeCore --disable-automatic-resolution -Xswiftc -enable-testing -j 5
CONFIG=Release bash "$L/build.sh" "$T" FourWay PoolCost
"$T/FourWay" "$VIME_RESOURCES" >"$T/results.txt"
"$T/PoolCost" "$VIME_RESOURCES" >"$T/cost.txt"
python3 "$L/four_report.py" "$T" | tee "$T/summary.txt"
