#!/bin/bash
# Run through heavy. No downloads, installs or changes to privacy settings.
set -euo pipefail
cd "$(dirname "$0")"
blood="${BLOOD_BIN:-$HOME/.blood/bin/blood}"
if [[ ! -x "$blood" ]]; then blood="$(command -v blood)"; fi
out="$PWD/.build"
bundle="$out/Keyloom.app"
flags=()
case "${1:-}" in
  --capture) bundle="$out/Keyloom-capture.app"; flags+=(-D CAPTURE Tests/Capture.swift Tests/PanelChecks.swift);;
  --cli-only) bundle="$out/Keyloom-cli.app"; flags+=(-D CLI_ONLY);;
  --dev) bundle="$out/Keyloom-dev.app"; flags+=(-D DEVELOPMENT);;
  "") ;;
  *) echo "Usage: ./build.sh [--capture | --cli-only | --dev]" >&2; exit 2;;
esac
bin="$bundle/Contents/MacOS"
res="$bundle/Contents/Resources"
mkdir -p "$bin" "$res" "$out/Modules"
if ! "$blood" --version | grep -q '^blood 0\.0\.26 '; then
  echo "Install Blood 0.0.26 and set BLOOD_BIN to the compiler executable." >&2
  exit 1
fi
# Always rebuild from the complete source set. Blood handles its own incremental compilation.
(cd Engine && "$blood" build keyloom --release --emit staticlib \
  --emit-header "$out/Keyloom.h" -o "$out/libkeyloom.a")
install -m 644 Resources/Info.plist "$bundle/Contents/Info.plist"
install -m 644 Resources/rules.schema.json "$res/rules.schema.json"
mkdir -p "$res/Notices"
install -m 644 LICENSE NOTICE "$res/"
install -m 644 Resources/Notices/* "$res/Notices/"
if [[ ! -s "$res/Keyloom.icns" || Resources/Icon.swift -nt "$res/Keyloom.icns" ]]; then
  swift -module-cache-path "$out/Modules" Resources/Icon.swift "$out/Keyloom.iconset"
  iconutil -c icns -o "$res/Keyloom.icns" "$out/Keyloom.iconset"
fi
id="${KEYLOOM_BUNDLE_ID:-org.keyloom.Keyloom}"
if [[ -n "${1:-}" ]]; then id="$id.${1#--}"; fi
plutil -replace CFBundleIdentifier -string "$id" "$bundle/Contents/Info.plist"
swiftc -swift-version 5 -target arm64-apple-macos15.0 -O -whole-module-optimization \
  -module-cache-path "$out/Modules" -parse-as-library -import-objc-header "$out/Keyloom.h" \
  ${flags[@]+"${flags[@]}"} Mac/*.swift "$out/libkeyloom.a" -o "$out/Keyloom"
install -m 755 "$out/Keyloom" "$bin/Keyloom"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" --timestamp=none "$bundle"
codesign --verify --strict "$bundle"
echo "$bundle"
