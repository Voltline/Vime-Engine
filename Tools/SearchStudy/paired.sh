#!/bin/bash
# Run after the SwiftPM Release build on an Apple Silicon Mac.
set -euo pipefail
cd "$(dirname "$0")/../.."
dir=$1
out=.build/out/Products/Release
build=.build/out/Intermediates.noindex/VimeEngine.build/Release
cr=$build/CRime-t.build/Objects-normal/arm64
flags=(-I .build/checkouts/swift-numerics/Sources/_NumericsShims/include)
for name in CVimeABI CRime CSentencePiece _NumericsShims; do
    for map in .build/out/Intermediates.noindex/*.build/Release/"$name"-t.build/"$name".modulemap; do
        if [[ -f "$map" ]]; then flags+=(-Xcc "-fmodule-map-file=$PWD/$map"); fi
    done
done
build_core() {
    local tmp=$dir/$1
    mkdir -p "$tmp"
    git archive "$2" Sources/VimeCore Dependencies/VimeRime/Sources/CRime/Bridge.cc | tar -x -C "$tmp"
    local args=("$cr"/*common-args.resp)
    xcrun clang++ @"${args[0]}" -mmacosx-version-min=15.0 -c "$tmp/Dependencies/VimeRime/Sources/CRime/Bridge.cc" -o "$tmp/Bridge.o"
    sed "s|^.*/Bridge.o$|$tmp/Bridge.o|" "$cr/CRime.LinkFileList" >"$tmp/objects"
    xcrun ld -r -arch arm64 -filelist "$tmp/objects" -o "$tmp/CRime.o"
    local files=()
    while IFS= read -r file; do
        case "$file" in
            "$PWD"/Sources/*) files+=("$tmp/${file#"$PWD"/}") ;;
            *) files+=("$file") ;;
        esac
    done < "$build/VimeCore-t.build/Objects-normal/arm64/VimeCore.SwiftFileList"
    swiftc -O -whole-module-optimization -enable-testing -module-name VimeCore -swift-version 5 \
        -enable-upcoming-feature MemberImportVisibility -target arm64-apple-macosx15.0 \
        -emit-module -emit-module-path "$tmp/VimeCore.swiftmodule" -c -o "$tmp/core.o" \
        -I "$out" "${flags[@]}" "${files[@]}"
}
if [[ ${2:-} == build ]]; then
    build_core base 5b186f18d443a18aefc7f74d5177fc4527ffbe71 &
    pid=$!
    build_core change 72505ee86c95fc103f4d2af7ab3739750959eaf4
    wait "$pid"
    exit
fi
objects=()
for obj in "$out"/*.o; do
    case "$obj" in */VimeCore.o|*/CRime.o|*/CABIProbe.o|*/VimeDictionary.o) continue;; esac
    objects+=("$obj")
done
for variant in base change; do
    tmp=$dir/$variant
    swiftc -O -parse-as-library -I "$tmp" -I "$out" "${flags[@]}" "Tools/SearchStudy/$2.swift" \
        "$tmp/core.o" "$tmp/CRime.o" "${objects[@]}" -lc++ -o "$tmp/$2"
done
