#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out=$1
build() {
  swift build --package-path "$1" --disable-sandbox -c release -j 6 --target CRime
  xcrun clang++ -mmacosx-version-min=14.0 -std=c++17 -O2 -I"$1/Sources/CRime/include" bench.cpp \
    "$1/.build/out/Products/Release/CRime.o" -o "$out/$2"
}
build ../../Dependencies/VimeRime vanilla
python3 overlay.py "$out/pkg"
build "$out/pkg" probe
