#!/bin/bash
# Mac-only field lifecycle checks. First build the Release VIME_EVAL test
# package with -enable-testing and --build-path .build/eval. Compile the
# Android host against that library with no platform preferences or models.
set -euo pipefail
cd "$(dirname "$0")/../.."
L=$(mktemp -d "${TMPDIR:-/tmp}/vime-field-tests.XXXXXXXX")
trap 'rm -rf "$L"' EXIT
mkdir -p "$L/host-home"
cat >"$L/host-settings.swift" <<'SWIFT'
@testable import VimeCore
import Foundation
extension EngineHost {
    static let languageModels = false
    nonisolated static let glideLexicon = GlideLexicon(text: "tea\t1")
    func applyPreferences(to session: any KeyboardInputSession) {}
    static func json(_ value:[String:Any])->String { "{}" }
}
SWIFT
m=$L/engine-host
mkdir -p "$m"
for file in Sources/VimeCore/Android/EngineHost{,+DeleteSteps,+HitCorrection}.swift; do
    grep -q '^#if os(Android)$' <(head -1 "$file")
    grep -q '^#endif$' <(tail -1 "$file")
 { echo '@_spi(Personalization) @testable import VimeCore'; sed '1d;$d' "$file"; } >"$m/${file##*/}"
done
# Replace the storefront preferences write with a no-op for this host.
sed -i '' '/    func syncExclusionPolicy() {/,/^    }/c\
    func syncExclusionPolicy() {}' "$m/EngineHost.swift"
args=()
for module in CRime CVimeABI CSentencePiece;do
 args+=(-Xcc "-fmodule-map-file=$PWD/.build/eval/out/Intermediates.noindex/VimeEngine.build/Release/$module-t.build/$module.modulemap")
done
platform=$(xcrun --sdk macosx --show-sdk-platform-path)
dir="$L/FieldTests.xctest/Contents/MacOS"
mkdir -p "$dir"
xcrun swiftc -swift-version 5 -module-cache-path "$L/cachehost" -I .build/eval/release \
    -I .build/eval/checkouts/swift-numerics/Sources/_NumericsShims/include "${args[@]}" \
    "$m"/*.swift "$L/host-settings.swift" Tests/VimeCoreTests/EngineHostFieldTests.swift \
    .build/eval/release/libVimeCore.a -lc++ -lsqlite3 -lz -D VIME_HOST_TEST \
    -module-name FieldTests -emit-library -F "$platform/Developer/Library/Frameworks" \
    -I "$platform/Developer/usr/lib" -L "$platform/Developer/usr/lib" \
    -Xlinker -rpath -Xlinker "$platform/Developer/Library/Frameworks" -o "$dir/FieldTests"
HOME="$L/host-home" CFFIXED_USER_HOME="$L/host-home" xcrun xctest "$L/FieldTests.xctest"
