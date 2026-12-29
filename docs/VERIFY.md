# Verify and release Keyloom

## Local checks

Use an Apple Silicon Mac with a graphical login, Command Line Tools, Python 3.10+ and [Blood 0.0.26](https://github.com/anomalyco/blood/releases/tag/v0.0.26). The macOS arm64 archive used for this release has SHA-256 `d057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028`. Optional Python packages `jsonschema` and `ruff` enable schema comparison and Python lint. The workflow installs both.

From a fresh source checkout run `bash Tests/verify.sh`. A filtered run accepts one of `build`, `engine`, `native`, `cli`, `session` or `lint`. Build first for native checks. The test host uses a unique bundle identifier, disposable directories and disabled actions. Hardware recovery tests use fake services. No installed app, private import, network or privacy grants are needed for the core tests after the tools are installed.

For a focused check use `python3 -B -m unittest Tests.integration.Contract.test_schema_contract`, `bash Tests/check-native.sh gestures` or `bash Tests/check-session.sh mouse`.

## UI and devices

```sh
./build.sh --capture
.build/Keyloom-capture.app/Contents/MacOS/Keyloom --capture .build/screens
```

See the [sample gallery](SCREENSHOTS.md) and [repeatable benchmark](PERFORMANCE.md). Set `KEYLOOM_EDITOR_ONLY=1` on the capture command to render only the shortcut editor, palette editor and search panel.

The capture app renders real SwiftUI views in an isolated window. Review light and dark views, rule editors, palettes, settings and all three permission sheets. Setting `KEYLOOM_CAPTURE_LIBRARY` to a local library directory exercises the long list, last-row selection, app groups and advanced panels. These extra screenshots may contain private content. Never include them in public artifacts.

With the installed app paused, follow the [switch checklist](../README.md#switch-over-safely). A live pass covers an AppKit shortcut, a process-targeted output, a synthetic global chord and a self-window image when authorized. The separate mouse test requires a press and release on each assigned physical button. Verify real outputs, focus changes, pause, unplug/reconnect and restart with a disposable document. Test login separately. No automated test certifies all third-party apps, hardware or display layouts.

## Menu-bar memory and restart

Run `bash Tests/check-session.sh memory` for automatic cleanup. It uses a simulated Mac backend, disposable preferences and a disabled library. Blood tests cover scope, pressure, size and cooldown boundaries. After a capture build, `KEYLOOM_MEMORY_ONLY=1 .build/Keyloom-capture.app/Contents/MacOS/Keyloom --capture .build/memory-screens` checks visible and hidden palettes and renders Settings at two window sizes. These tests do not create system pressure or request Mac-wide reclamation.

Run `bash Tests/check-session.sh idle` for the editor cleanup and restart guards. The fixture keeps all example rules disabled. See the [sampling instructions](PERFORMANCE.md#idle-memory) for the separate memory probe. When comparing results, record the sample count, session age, enabled rules, active mappings and whether a library, palette or chooser has been opened.

Start with a disposable, paused development copy. Check the expected bundle ID and use the executable inside that copy for each status query. Test the installed app with its normal mappings only after confirming the paused case.

1. Check `status`. Close the library with the red button or ⌘W. Wait for the replacement to answer. Expect a new PID, the same rule revision, the original running or paused state and the expected number of mapped devices. The replacement has no library window.
2. Reopen the app, close the library and reopen within one second. Confirm the editor stays open with the same PID. Minimize and hide separately. Neither should trigger a restart.
3. Enable local agent control in the disposable copy and close the library. Confirm the same PID and session stay available. Reopen and disable control. Verify that active input delays the transition and that a quick recording or recent clipboard data is retained.
4. Quit during the one-second delay and check that the app stays closed. A waiting replacement must also exit if the previous process quits without approving it. Check **Restart in Menu Bar** separately. Sample memory only after the new PID is stable.

## Optional import checks

Use private, unchanged snapshots supported by the importer. The replay fixture assumes the original physical bindings and group metadata are available. It deliberately fails if expected source rules were renamed, removed or retargeted.

```sh
bash Tests/check-live.sh "$library" "$snapshot" usb
.build/check-live "$library" "$snapshot" shortcuts
.build/check-live "$library" "$snapshot" windows
bash Tests/check-performance.sh "$library" "$snapshot" 10
```

`library` contains the active rules file. `snapshot` contains the original source exports. The descriptor check never opens the keypad for exclusive control. Shortcut tests replay the original sequences inside a local AppKit window. The window check uses harmless waits and a hold timer. Avoid changing focus during the window check.

The performance test reports median and p95 of 100-sequence batch means, with 10 batches per shortcut in this example. It measures local routing and excludes event creation, OS delivery, UI rendering and action execution. Device enumeration timings from `Tests/devices.py` include command startup. Avoid using these figures as physical key latency. `Tests/PaletteProbe.swift` is an opt-in historical experiment that sends F16 and Escape to the session. It is excluded from the normal suite.

## Publication checklist

- Review the [flow map](FLOWS.md), confirm the intended version in Resources/Info.plist and keep the dependency pin and notices together.
- Confirm the staged tree contains only source, tests, documentation, the workflow and licenses. Exclude imports, keys, app bundles, build products, private reports, personal screen captures and user profiles. Only the reviewed sample screenshots and synthetic benchmark belong in this tree.
- Verify a clean build, check the signature, run the local suite and record any manual checks outstanding. GitHub Actions runs after publication. Treat its outcome as unknown until it completes.
- Publish only the standalone source repository. It includes Apache 2.0, NOTICE and third-party notices. A downloadable public app requires a separate distribution process, appropriate signing, timestamping and notarization. The local build script signs without a timestamp and has no publishing step.
