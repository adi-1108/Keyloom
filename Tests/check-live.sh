#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/12-qa
files=()
for file in Mac/*.swift; do
    if [[ "$file" != Mac/Main.swift ]]; then files+=("$file"); fi
done
swiftc -swift-version 5 -target arm64-apple-macos15.0 -warnings-as-errors -module-cache-path .build/Modules \
    -D LIVE -parse-as-library -import-objc-header .build/Keyloom.h "${files[@]}" \
    Tests/Replay.swift Tests/LiveMac.swift .build/libkeyloom.a -o .build/check-live
.build/check-live "$@"
