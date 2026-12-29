#!/bin/bash
# Optional local microbenchmark. Requires an unchanged, supported import.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# != 3 || ! "$3" =~ ^[1-9][0-9]{0,2}$ ]]; then
  echo "Usage: bash Tests/check-performance.sh LIBRARY_DIR SOURCE_SNAPSHOT BATCHES" >&2
  exit 2
fi
swiftc -swift-version 5 -target arm64-apple-macos15.0 -module-cache-path .build/Modules \
  -O -parse-as-library -import-objc-header .build/Keyloom.h \
  Mac/AgentPort.swift Mac/Library.swift Mac/Hardware.swift Mac/Runtime.swift Mac/SidePad.swift \
  Mac/ImportedActions.swift Mac/Pointer.swift Mac/Quick.swift Mac/Clipboard.swift \
  Tests/Replay.swift .build/libkeyloom.a -o .build/check-performance
.build/check-performance "$@"
