# Keyloom

A local shortcut editor and keyboard remapper for Apple Silicon Macs running macOS 15 or later. Group shortcuts by app, build a palette, automate a sequence, or give a mouse button separate tap and hold actions.

**1.5.0 · Apache 2.0 · Source release**

[Use the app](#first-run) · [Permissions](#permissions-and-compatibility) · [Migrate](#switch-over-safely) · [Screenshots](docs/SCREENSHOTS.md) · [Performance](docs/PERFORMANCE.md) · [Agent guide](AGENTS.md) · [Flow map](docs/FLOWS.md) · [Privacy](PRIVACY.md) · [Verification](docs/VERIFY.md)

Keyloom has no account, telemetry, update check, network service or bundled AI model. Recent clipboard history and local live control default to off. Rules and named clips are local, unencrypted files. A rule can explicitly open a website or send text to another app. Read [what is stored](PRIVACY.md) before importing sensitive workflows.

<img src="docs/images/hotkeys.png" alt="Keyloom's Workspace palette with eight Mac apps and a key next to each one" width="576">

Press **F16** to open this example palette, then press **N** for Notes or click its icon. [Create your own palette](#create-a-hotkey-palette) with any available shortcut. The sample palette is optional.

## Build and install

Install Apple Command Line Tools and the [Blood 0.0.26 macOS arm64 toolchain](https://github.com/anomalyco/blood/releases/tag/v0.0.26). Keep the extracted folder intact. The compiler is pinned because Blood is pre-alpha. Set `BLOOD_BIN` to the absolute path to its `blood` executable if it is outside `~/.blood/bin` and your PATH. From the source folder, run the following in Terminal.

```sh
./build.sh
mkdir -p "$HOME/Applications"
# Install only if the destination is unused.
if [ ! -e "$HOME/Applications/Keyloom.app" ]; then
  ditto .build/Keyloom.app "$HOME/Applications/Keyloom.app"
  open "$HOME/Applications/Keyloom.app"
fi
```

For an update, pause and quit the old copy. Keep a backup of the old app and its Application Support folder. Replace only the application in the same location. Launch this copy every time. The default local build uses an ad-hoc signature. A rebuild may need new permission grants. To keep a consistent signing identity, set `SIGN_IDENTITY` to your own code-signing certificate name before building. The source build is not notarized. Use `./build.sh --dev` for a separate identity and development library.

## Control from an agent

Run `./keyloom capabilities`, `./keyloom status` and `./keyloom doctor` to discover the local app. For an installed app without this repository, use **Settings → Copy help command** or the executable below.

```sh
kl="$HOME/Applications/Keyloom.app/Contents/MacOS/Keyloom"
"$kl" capabilities
"$kl" doctor
"$kl" plan quick-note
```

Use [AGENTS.md](AGENTS.md) for safe edits and opt-in live commands. Read the library and revision together with `snapshot`. Treat the contents as private data. Only enable **Local agent control** for trusted tools in your login session.

## First run

Open the installed Keyloom from Applications. The six starter rules are off. Select a row to see its trigger and actions, then click **Edit rule** or double-click the row. Choose **New rule** to start from scratch. For a first macro, turn on **Open Calendar**. On a fresh library the first switch starts the engine unless you previously paused it. Imported libraries wait for **Start**. Allow Accessibility in **Settings**, switch to another app and press **Control + Option + C**. Keyloom ignores macro triggers in its own window.

- A **macro** records a physical shortcut. It can open an application, visit a website, type literal text, press a shortcut or wait. Use the step menu to reorder or remove actions. An app-specific macro takes priority over an all-apps macro with the same shortcut.
- A **key remap** sends one physical key in place of another. For instance, set Caps Lock to Escape, then choose a keyboard model. Ordinary remaps apply across apps. A dedicated USB mouse keypad can also have a separate hold action for one app. When you enable or change a live remap from the editor, try it and choose **Keep remap** within 15 seconds. Otherwise the temporary mapping reverts. Rules saved while paused take effect when you resume. Use **Pause Keyloom** to restore your keys.
- Close the window to leave Keyloom in the menu bar. The menu also has **Stop macro**, **Pause** and **Quit**. **Open at login** in Settings is optional. Quitting stops macros and attempts to restore owned mappings. After an unexpected exit, reopen Keyloom to reconcile the session. Hardware mappings can survive a crash until restored or the device disconnects.

### Automatic memory cleanup

Choose **Settings → Automatic memory cleanup**. It works in the menu bar, even while shortcuts are paused. Keyloom listens for macOS memory warnings without polling.

- **Keyloom only** is the default. At warning or critical pressure, Keyloom drops temporary app names, icons and hidden palettes and asks its allocator to return unused pages. A visible palette stays open. Palettes skip their usual 15-second reuse period until pressure returns to normal.
- **Keyloom + Mac** adds one system-wide request when pressure is critical and macOS reports at least 64 MiB of purgeable pages. macOS may reclaim **all** volatile memory that apps marked as discardable. Apps may take longer to rebuild those caches. The threshold is a trigger, not a limit or a promise of how much RAM will be freed. Requests are at least ten minutes apart, including across menu-bar restarts.
- **Off** disables these extra steps. Normal window cleanup still works.

Cleanup leaves apps, documents, clipboard history, recordings, rules and active shortcuts alone. It requires no administrator access. If Keyloom cannot confirm critical pressure, it skips the Mac-wide request.

### Keep idle memory low

**Close the library window** with the red button or ⌘W. After one second, Keyloom automatically restarts in the menu bar and restores the saved running or paused state. This frees the editor’s memory. Shortcuts and mouse remaps pause briefly during the switch. Open Keyloom again to edit your rules.

- Reopening the window during the delay cancels the restart. Minimizing or hiding the window keeps the editor loaded. **Quit Keyloom** exits completely.
- Keyloom waits for a busy shortcut, held mouse button or open chooser for up to 90 seconds. It keeps the current session if a restart would discard unsaved work, a Quick recording, recent clipboard history or local agent access. A pending error can also prevent the switch.
- **Keyloom → Restart in Menu Bar** remains available when it is safe to restart. **Open at login** already starts without opening the library.

To launch a stopped copy directly in menu-bar mode, run

```sh
open -g "$HOME/Applications/Keyloom.app" --args --menu-bar
```

[Memory measurements](docs/PERFORMANCE.md#idle-memory) cover both the macOS physical footprint and resident size.

### Permissions and compatibility

Open **Diagnostics → Mac permissions**. Select a status to open its guide. Use **Open System Settings** and enable the installed app. Only grant access to a build you trust.

| Permission | Needed for |
| --- | --- |
| Accessibility | Listen for global shortcuts, post keys and verify click targets. Keyloom checks listening and posting separately. |
| Input Monitoring | Device remaps and USB mouse keypad input |
| Screen Recording | Find an image in the target app. The optional diagnostic captures only Keyloom's own window. |

If a switch is on but the guide says access is missing, pause Keyloom. Remove only the stale Keyloom entry using **−** in that pane. Drag the running app from the guide into the list, or use **+** and select the exact path shown. Turn it on. Authenticate directly in macOS if prompted. **Check again**, then **Quit & Reopen** if necessary. The status refreshes as you return. Repeat for each affected permission. Granting access to a different build or terminal cannot substitute for the installed app.

Shortcuts use US physical key positions. A trigger needs Command, Option or Control, or a function key F1–F20. For media-key keyboards, you may need to hold Fn. Keyloom uses the device model's decimal vendor and product IDs. Two keyboards with the same IDs share a rule. A keyboard handled by another driver can present as its virtual keyboard. Avoid mapping the same input in two tools. Importing reads a snapshot and leaves both source apps running.

Keyloom does not install a driver or run arbitrary shell commands. Complex Karabiner profiles still need manual review. It cannot override macOS-reserved shortcuts. The runner stops when focus changes before typing. In a text step, newlines and tabs send Return and Tab, which can submit a form or move the focus. Keep secrets out of text actions. The JSON library stores your rules in plain text on this Mac. Quick Macro recordings exist only in memory during a session.

## Find a rule

**Global** shows all-app macros. Choose an app in the sidebar to see its shortcuts, **Key remaps** for hardware bindings, or **Templates** to make a copy of a starter rule. In **All rules**, collapse sections or use **Go to group**. Search with ⌘F for a name, key, action or app. The filter next to search shows enabled, disabled or missing-app rules. The details pane is hidden in narrow windows. Widen the window to see it.

If an app moved or its bundle ID changed, pause Keyloom, filter by **Missing app**, select the rule and choose **Relink this app…**. Check the proposed change before confirming. It updates matching application scopes and launch actions together. It cannot check whether the new app uses the same shortcuts or layout.

### Create a hotkey palette

1. Choose **New rule → New macro**. Name the rule **Notes**, turn on **Use palette** and enter **Workspace** for the palette name.
2. Under **Open palette**, click **Record shortcut** and press a free function key or shortcut, such as F16 or Control + Option + K. Under **Then press**, record **N**. Leave this field empty for a tile you can click.
3. Set **In** to **All apps**, choose **Open app → Notes**, enable the rule and save. Add Safari with the same palette name, opening shortcut and app scope, then record **S** as its second key.
4. With Keyloom running, switch to another app and press the opening shortcut. Choose a tile or press its key. Escape dismisses the palette. See [the editor and keyboard search](docs/SCREENSHOTS.md).

### Smart groups

Use the folder button next to the filter to save the current search, or click **+** beside **Smart groups**. Combine a search with enabled state, missing targets, rule kind, an action and one or more app scopes. All conditions must match. A rule can belong to any of the selected apps. The summary above the results explains the match. Use **Edit group** to adjust the filters, rename or remove the view. **Apps to fix** initially shows enabled rules with missing targets. Keyloom keeps these views in `smart-groups.json`, separate from the bindings.

### Inspect a macro

For a click, image or drag step, **Test target** gives you three seconds to switch to the chosen app and place the cursor. It checks the app under the target, then marks the click or drag start in orange, the reference or path in teal and the destination in green. It never sends input, runs previous steps or writes to the clipboard. Prepare the target app's workspace first. Preview is available while paused. Accessibility is required for target ownership checks and Screen Recording is required to locate a reference image.

Use **Debug** for a sequential macro. With the rule enabled and Keyloom running, switch to the target app and click **Step** in the floating panel to execute one real action. Click again for the next action. Position the cursor during the initial countdown for a drag. **Close** cancels unfinished work. Interactive choosers and Quick Macro use their own controls. In a narrow library, use the rule's context menu to open the debugger.

### Tap and hold

Edit an existing mouse remap or choose **New key remap** and a specific USB gaming mouse with its own keypad. Turn on **Use a different action when held**. Choose the tap and hold outputs, the app and a delay from 100 to 1000 ms. A second keypad button immediately resolves a pending hold. Holding Shift, Control, Command or Option modifies the other keypad buttons until release. A held ordinary key or extra mouse button sends a down event followed by an up event on release. Outside a selected app, the button sends its original key. Existing single-output remaps have no delay. Keyloom cancels pending holds on app changes, pause or unplug.

## Migrated shortcuts

Keyloom 1.1 and later run converted rules directly. Once converted, the engine needs neither source app nor the original snapshot. Archive the snapshot for recovery. The importer supports normal groups and one-shot palettes with global or single-app scope. It preserves enabled states, physical keys, alternate triggers and source bundle IDs. Some imported actions can only be created through the importer or JSON.

- Press a group prefix outside Keyloom, then press the key or click its tile. Escape, an unmatched key, switching apps or waiting ten seconds closes the palette. A prefix for the front app takes priority over the global prefix. **Run macro** in the menu bar also lists groups, manual commands and clipboard filters.
- **Quick Macro** records keys while its red panel is visible. Press the record shortcut again or click **Stop** to finish. Hold the playback shortcut to repeat. Escape cancels. Recording is limited to 60 seconds and 256 keystrokes. Avoid entering secrets. Pausing or quitting clears recordings. Mouse movements are excluded.
- **Clipboard history** is optional. While running, it keeps up to 30 recent text or image clips in memory, capped at 12 MB. Pausing or quitting clears them. Marked private items are skipped, but an app can leave sensitive content unmarked. Explicitly named clips are stored unencrypted in `saved-clips.json`. Prior clipboard contents, named clips, variables and source app preferences are outside the import. Filters act on the current clipboard. Translate asks before opening Google Translate.
- **Search the web** waits for a query before opening Google. **Trigger macro by name** searches available macros. The application chooser lists running apps and the window chooser lists windows in the current app. macOS can intercept reserved keys.
- Effect rules embed a reference image or use fixed coordinates. Images are matched on demand and a missing or ambiguous match stops the action. Check the layout and pointer destination in a disposable project before relying on a drag. Release the mouse to finish. A pending drag times out after 15 seconds. Effect actions can replace the clipboard.
- A USB gaming mouse with its own keyboard interface can send buttons 4 through 32. Keyloom requires a separate USB keyboard interface paired with a pointer on the same device. It uses shared access and remaps assigned keys only. Standard key outputs use macOS mappings. Buttons and hold layers use raw reports with the original keypad usages mapped to no action. It leaves the mouse pointer interface available and releases held outputs on pause.

### Switch over safely

1. Leave Keyloom paused. Open **Diagnostics** to check permissions, conflicting utilities, missing targets and connected devices. **Refresh** reads the current state without claiming a keyboard. Use **Settings** to grant the required permissions. Reopen the app if macOS asks.
2. Quit Keyboard Maestro Engine and Karabiner-Elements, including its input service. Keep their applications and settings for rollback. Choose **Refresh** and **Run live check**. The local check queues the F16 then V sequence in Keyloom when available. The output check sends a tagged test letter to Keyloom itself. When Screen Recording is permitted, it also checks a small image of the Keyloom window in memory. Accessibility is required to post events. With no conflicts and permission, a temporary listener checks a tagged Control + Option + Shift + Command + F20 shortcut. No user action list is executed.
3. **Test mouse…** needs both utilities stopped, Accessibility and Input Monitoring. Choose **Pause & Test** or **Begin Test** when ready. The timer starts on confirmation. Keyloom claims only the dedicated keypad and suppresses its output. Press and release each assigned button. You can switch apps during the test. It ends on completion, Stop, leaving Diagnostics, closing the window, disconnect or 45 seconds. Choose **Start** afterward. The test checks the input switches. Verify the outputs separately in your destination app.
4. Start Keyloom and test a harmless shortcut, all mouse buttons and the editing actions in a disposable project. Check release, pause and reconnect. Pause to restore the keys before restarting another mapper. Keep the original utilities until your real workflows pass.

### Import or upgrade offline

Keep all files in a private folder outside this repository. Use `snapshot` from the [agent guide](AGENTS.md) to obtain the library and revision together. For a new import put `Keyboard Maestro Macros.plist`, `karabiner.json` and the existing Keyloom export named `Keyloom-before.json` in a fresh timestamped folder. Set `snapshot` to that path. Run `python3 -B Tools/migrate.py "$snapshot"`, review `converted.json`, then validate and apply while paused using the revision from that same snapshot. Unsupported actions and complex Karabiner rules need separate review.

For a 1.0 library with linked actions, use the **original** timestamped snapshot. Before updating, pause the old app, save a private export and its matching revision, then quit. Keep the old build for rollback. Set `currentExport`, `newFile` and `revision` to the export path, an unused output path and that saved revision. With the new build run the following commands.

```sh
python3 -B Tools/migrate.py "$snapshot" --upgrade "$currentExport" --output "$newFile" --exe "$PWD/keyloom"
./keyloom validate "$newFile"
# Inspect the diff before applying.
./keyloom apply "$newFile" --expect "$revision"
```

The upgrade replaces only matching links in the exported library. The current compiler rejects old linked actions. To roll back to a linked library, quit Keyloom and restore the previous build and its matching library together. Keep the original snapshot for that build.

See [feature notes](FEATURES.md) for the controls and the references behind them.

## Development

[Engine](Engine) contains the Blood key catalog, validator, compiler, palette grouping and layout, routing tables, [memory cleanup policy](Engine/memory.blood) and hardware reconciliation. [Mac](Mac) holds the SwiftUI and AppKit interface, macOS memory and device APIs, event tap, runner, storage and JSON CLI. The hot path uses a native library linked at build time.

Run `bash Tests/verify.sh` on a Mac. See [verification and release](docs/VERIFY.md) for targeted tests, synthetic screenshots and device checks. The [flow map](docs/FLOWS.md) lists manual checks separately. Do not publish local app data, screenshots of imported rules, or signing credentials.

## License

Keyloom is distributed under the [Apache License 2.0](LICENSE). See [NOTICE](NOTICE) and the [Blood runtime notices](Resources/Notices). The project is independent of Keyboard Maestro and Karabiner-Elements.
