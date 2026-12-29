#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swiftc -swift-version 5 -target arm64-apple-macos15.0 -module-cache-path .build/Modules \
  -parse-as-library -import-objc-header .build/Keyloom.h \
  Mac/AgentPort.swift Mac/Library.swift Mac/Hardware.swift Mac/Runtime.swift Mac/SidePad.swift Mac/ImportedActions.swift Mac/Pointer.swift Mac/Quick.swift Mac/Clipboard.swift Tests/NativeChecks.swift Tests/HardwareChecks.swift .build/libkeyloom.a \
  -o .build/check-native
.build/check-native "$@"
