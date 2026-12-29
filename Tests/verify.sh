#!/bin/bash
# Run from a fresh source tree. No import, permission grants or device changes.
set -euo pipefail
cd "$(dirname "$0")/.."
blood="${BLOOD_BIN:-$HOME/.blood/bin/blood}"
if [[ ! -x "$blood" ]]; then blood="$(command -v blood)"; fi
export BLOOD_BIN="$blood" BLOOD_NO_VERDICT_CACHE=1
unset KEYLOOM_HOME KEYLOOM_TEST_EXE KEYLOOM_CAPTURE_LIBRARY KEYLOOM_BIN
part="${1:-all}"
case "$part" in
  all|build|engine|native|cli|session|lint) ;;
  *) echo 'Usage: bash Tests/verify.sh [build | engine | native | cli | session | lint]' >&2; exit 2 ;;
esac
if [[ "$part" == build || "$part" == all ]]; then
  ./build.sh
  codesign --verify --deep --strict .build/Keyloom.app
fi
if [[ "$part" == engine || "$part" == all ]]; then
  (cd Engine && "$blood" check && "$blood" lint && "$blood" test)
fi
if [[ "$part" == native || "$part" == all ]]; then bash Tests/check-native.sh; fi
if [[ "$part" == cli || "$part" == all ]]; then
  python3 -B -m unittest Tests/integration.py Tests/test_import.py
fi
if [[ "$part" == session || "$part" == all ]]; then bash Tests/check-session.sh; fi
if [[ "$part" == lint || "$part" == all ]]; then
  plutil -lint Resources/Info.plist
  python3 -B -m json.tool Resources/rules.schema.json >/dev/null
  for file in build.sh keyloom Tests/*.sh; do bash -n "$file"; done
  if command -v ruff >/dev/null; then ruff check --no-cache Tests Tools; fi
  xcrun swift-format lint --strict Mac/*.swift Tests/*.swift Resources/Icon.swift
  swiftc -typecheck -warnings-as-errors -swift-version 5 -target arm64-apple-macos15.0 \
    -module-cache-path .build/Modules -parse-as-library -import-objc-header .build/Keyloom.h \
    -D CAPTURE Tests/Capture.swift Tests/PanelChecks.swift Mac/*.swift
fi
