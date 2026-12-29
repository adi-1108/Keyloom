# Privacy and local data

Keyloom runs on the Mac. It has no telemetry, crash uploader, analytics SDK, account, update polling, cloud synchronization, background model or network listener. It does not maintain a typing log, an event cache, a screenshot cache or a disk file for live status. Build tools and macOS may maintain their own caches, preferences and diagnostic logs.

## Data used while running

- Palettes use app icons supplied by macOS and built-in symbols for actions. Website icons do not require network requests. The last palette can be reused for up to 15 seconds after dismissal. Keyloom clears its own app name and icon lookups on library close. This creates no disk cache. The release app excludes the screenshot and benchmark tools.
- [Automatic memory cleanup](README.md#automatic-memory-cleanup) uses macOS pressure notifications. The optional Mac-wide mode checks aggregate purgeable page counts and pressure before asking macOS to discard volatile objects. It never reads other apps’ memory contents or closes apps. Local preferences keep the selected mode and the time of the last Mac-wide attempt to prevent repeated requests.
- The event tap matches physical key codes and modifier flags. A match dispatches a compiled action. The runner checks the frontmost app and secure input before typing. Avoid recording sensitive information.
- Quick Macro is explicit and shows a recording panel. Its keystrokes stay in memory for the session. Pause or quit to clear recordings. Normal shortcut handling does not start recording.
- Recent clipboard history defaults to off. While enabled and listening, it polls for changes, keeps at most 30 items totaling up to 12 MB in memory, and clears on pause, quit or disable. It skips recognized private, transient, promised and remote markers. Unmarked secrets can still be copied. Named clips persist separately.
- An image rule stores its reference in the library. Searching captures the target application's windows in memory and stops on an ambiguous match. The screen diagnostic tests only the Keyloom window. The app does not request microphone access or record audio.
- The mouse listener requests a shared connection to a separate USB keypad. Only configured inputs are routed. The diagnostic keeps counts for the assigned buttons and suppresses their original output for at most 45 seconds. The test can stay active while another app has focus.
- Session status travels through a local Mach message port. **Local agent control** is off initially and resets at quit. While enabled, any process in the login session with access to the port can issue allowed commands. Only enable this when you trust local processes. Library access follows normal user file permissions independently of this switch.

The optional [idle sampler](Tests/IdleMemory.swift) runs separately from the app. It reads the requested process's resident size and physical footprint once per second and prints byte counts to standard output. It never reads rule or clipboard contents.

## Persistent files

The release library is under `~/Library/Application Support/Keyloom/`. Keep the whole folder private. Local file permissions do not protect secrets from other software running as the same user. Files can be included in backups.

| File | Purpose |
| --- | --- |
| `rules.json`, `rules.previous.json` | Current library and one previous version, including literal text, app IDs, URLs and image references |
| `.lock` | Empty advisory lock for concurrent writers |
| `smart-groups.json` | Saved filters |
| `saved-clips.json` | Explicitly named, unencrypted clips, up to 50 entries and 16 MB encoded |
| `active-hardware.json` | Same-boot recovery of mappings Keyloom owns. Can remain empty of pairs after a restore. |
| `hardware-recovery-*.json` | An unreadable mapping journal kept for inspection |
| `Imports/` | Optional private source snapshots, backups or reports kept by the user |

macOS also stores preferences, window position, login item registration if selected, and system privacy grants. Development builds use a separate library and identity. The test capture utility writes PNG files only on explicit invocation.

## External actions

Opening a URL, searching Google or accepting the Google Translate prompt sends the chosen content through the browser. A URL can appear in browser history. Launch and typing actions can pass data to another app. Inspect imported rules and agent changes before enabling them. Keyloom never uploads your configuration to an AI service. A separate agent may share whatever you give it or allow it to read.

## Stop or uninstall

Pause and verify the remaps are gone. Turn off Open at login, quit, and revoke the app's entries in System Settings if desired. Keep a trusted backup of the library for rollback. Reopen the same copy to reconcile mappings after a crash. Reconnect the affected device if needed. Avoid removing the recovery journal while mappings may still be active.
