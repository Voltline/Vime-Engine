#!/bin/bash
set -eu
cd "$(dirname "$0")"
pkg=$1
swift build --disable-sandbox --package-path "$pkg" -c release -j 6 --target CRime
xcrun clang++ -mmacosx-version-min=14.0 -std=c++17 -O2 -I"$pkg/Sources/CRime/include" bench.cpp "$pkg/.build/out/Products/Release/CRime.o" -o "$2"
