#!/bin/bash
# macOS, Xcode, pinned SwiftPM dependencies and the Japanese model bundle.
set -euo pipefail
: "${M4_MODEL_BUNDLE:?Set M4_MODEL_BUNDLE to the absolute model resources directory}"
tools=$(cd "$(dirname "$0")" && pwd)
temp_root=${TMPDIR:-/tmp}
out=$(mktemp -d "${temp_root%/}/vime-ja.XXXXXXXX")
cd "$out"
out=$PWD
echo "Study output in $out"
cleanup() {
    if [[ "$PWD" = "$out" && "$out" == */vime-ja.???????? ]]; then
        rm -rf -- engine AzooKeyKanaKanjiConverter
    fi
}
trap cleanup EXIT
python3 "$tools/prepare.py"
export STUDY_OUT="$out/pool.tsv"
(cd engine && swift test -c release --disable-automatic-resolution -j 6 --filter JapaneseStudy.testPool) >pool.log 2>&1 || { tail -20 pool.log; exit 1; }
test -s pool.tsv
bundle=$(realpath engine/.build/release/VimeCoreTests.xctest)
measure() {
    export STUDY_OUT="$out/$1.tsv" STUDY_MODE="${3:-base}"
    /usr/bin/time -l xcrun xctest -XCTest "VimeCoreTests.JapaneseStudy/$2" "$bundle" >"$1.log" 2>&1 || { tail -20 "$1.log"; exit 1; }
    test -s "$STUDY_OUT"
}
measure learning testLearning
measure mobile testMobile
measure motion testMotion
for mode in base1 wide1 wide2 base2 base3 cap1 cap2 base4 base5 short1 compact1 compact2 short2 base6; do
    measure "cost$mode" testCost "${mode%?}"
done
python3 "$tools/report.py"
