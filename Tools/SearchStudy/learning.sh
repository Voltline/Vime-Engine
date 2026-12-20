#!/bin/bash
set -eu
cd "$(dirname "$0")"
out="$1/.build/out"
tmp=$(mktemp -d "$2/learning.XXXXXX")
args=("$out"/Intermediates.noindex/VimeRime.build/Release/CRime-t.build/Objects-normal/*/*common-args.resp)
xcrun clang++ @"${args[0]}" -UNDEBUG -mmacosx-version-min=14.0 Learning.cpp "$out/Products/Release/CRime.o" -o "$tmp/check"
"$tmp/check" "$tmp/db"
