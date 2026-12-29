#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="$PWD/.build/Keyloom-session.app"
if [[ "${1:-}" != --reuse ]]; then
  files=()
  for file in Mac/*.swift; do
    if [[ "$file" != Mac/Main.swift ]]; then files+=("$file"); fi
  done
  mkdir -p "$bundle/Contents/MacOS"
  install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string "org.keyloom.fixture.$(uuidgen)" "$bundle/Contents/Info.plist"
  swiftc -swift-version 5 -target arm64-apple-macos15.0 -warnings-as-errors -module-cache-path .build/Modules \
    -parse-as-library -import-objc-header .build/Keyloom.h "${files[@]}" \
    Tests/SessionChecks.swift .build/libkeyloom.a -o "$bundle/Contents/MacOS/Keyloom"
  codesign --force --sign - --timestamp=none "$bundle"
else
  shift
fi
"$bundle/Contents/MacOS/Keyloom" "$@"
