# Interface and automation map

Each row connects a visible control to its code path and a way to check it. “Manual” means the outcome depends on macOS, the target app, a device or a person's approval. A compiled plan alone cannot prove that outcome.

| Entry | What to verify | Implementation and checks |
| --- | --- | --- |
| First launch and menu bar | Six examples off on a fresh library. Open, close, reopen, Start, Pause, Stop macro, Quit. Closing keeps the menu item. | AppDelegate, AppModel · integration examples, session fixture, manual window and login check |
| Close library and Restart in Menu Bar | Close with ⌘W or the red button. Verify one replacement and the saved running or paused state. Check immediate reopen, Quit during launch, active gestures and protected session data. | AppDelegate, AppModel, AgentPort · session, palette, gesture and isolated CLI checks, [live verification](VERIFY.md#menu-bar-memory-and-restart) |
| All rules | Expand or collapse groups, jump to group, scroll to the last row, select with keyboard, double-click to edit. Search with ⌘F. | Views · capture, bottom-row assertion on an imported library |
| Global, Macros and Applications | Filter enabled, disabled and missing targets. App-specific shortcuts take priority. Narrow windows hide the detail pane. | Views, Library, AppModel · routing, palette, scoped-new and compact capture |
| Smart groups | Save a search, combine conditions, change a filter, remove just the group. Check counts after edits. | SmartGroups · session fixture and capture |
| Apps to fix | Pause and choose Relink to update launch targets, scopes and group filters. Review proposed changes. | Library, AppModel · native relink fixture and manual app picker |
| Templates and New rule | Copy a starter, capture a shortcut or choose a physical key, add and reorder steps, resolve a collision, cancel or save. | Editor · template compilation, command tests, session fixture, manual recorder |
| Rule options | Enable, disable, edit, duplicate and remove. A conflicting edit must fail safely. | AppModel, Library · session fixture, stale revision, malformed library and CLI transaction tests |
| Key remaps | Select model, swap keys, preview a live edit, Keep or wait 15 seconds. Pause, reconnect and quit must restore only owned changes. | Hardware, SidePad · synthetic recovery tests and manual device check |
| Tap and hold | Tap, hold, layer another keypad press, release, change focus and unplug. | SidePad · gestures fixture, live hold timer, manual USB test |
| Palettes and Run macro | Turn on Use palette. Record a prefix, add a second key or leave it blank. Enable two entries with the same name and scope. Open the prefix, click a tile, use an alias, escape or switch apps. Check commands without a shortcut in the menu bar. | Editor, Palette, Runtime · session, Blood layout, CLI alias test, capture and optional imported replay |
| Debug and Test target | Preview is read-only. Step runs one real operation. Close cancels. Test missing and ambiguous image matches. | Debugger, Pointer · matcher, coordinate and live window checks. Manual target required |
| Automatic memory cleanup | Choose Off, Keyloom only or Keyloom + Mac. Verify pressure, recovery, visible and hidden palettes, and cooldown across launches. | memory.blood, MemoryCleanup, Palette · Blood, session and capture checks with simulated Mac requests |
| Settings | Open at login, clipboard history, session control, each permission guide, keyboard list, Finder and copy help command. | Editor, Permissions, AgentPort · capture and session tests. Manual login, drag, authentication and restart |
| Diagnostics | Refresh without claiming a device. Check unknown, granted and denied states. Run the self-test paused, then Test mouse. Cancel before starting, or confirm and press each physical button within 45 seconds. Choose Start to resume. | Doctor, LiveCheck · CLI privacy, status probes, live keyboard and physical tests |

## Actions

The editor offers common steps. Advanced steps can also come from an offline import or a validated JSON rule. Use the [CLI reference](../AGENTS.md) to inspect and simulate a rule first.

| JSON kind | Behavior | Verification |
| --- | --- | --- |
| `app`, `previous` | Open by bundle ID or return to the previous app | Compile and relink tests. Check real foreground handoff manually |
| `text`, `key`, `wait` | Type literal Unicode, send a chord or wait in milliseconds | Packet, modifier and timing tests. Use an unsaved document for live output |
| `url`, `chrome`, `webSearch` | Use the default browser, Chrome or a submitted Google query | URL validation and chooser tests. Opening a web page is an explicit external action |
| `clipboard`, `filter` | Copy a value or transform the current clipboard. Includes image operations, OCR and confirmed translation | Transform and private marker tests. Use disposable local content for manual checks |
| `history`, `savedClips` | Pick a recent clip, name it, restore it or remove the saved copy | Size limits, duplicate handling, save/forget tests. Check opt-in, paste and pause manually |
| `findMacro`, `switchApp`, `switchWindow` | Search and choose by name, use arrows, Return or Escape | Panel filtering and selection tests. Manually confirm activation and window ownership |
| `quick` | Record visible keyboard input and use its separate playback binding | Buffer limits, alias and replay checks. Manually verify cancel, repeat and pause |
| `clickAt`, `imageClick`, `dragFrom` | Click at a position or reference, or drag to the initial cursor position | Synthetic image and coordinate tests. Preview and run inside a disposable project at the intended scale |

## Permission and recovery paths

If a permission badge is stale, select it, check the installed path and follow [the setup guide](../README.md#permissions-and-compatibility). If a device goes missing, pause and reconnect it. After a forced quit, launch Keyloom again before enabling another mapper. If a saved library fails validation, Keyloom keeps its last valid in-memory version. Compare `status` with `doctor`, review a private backup and apply a validated copy with a matching revision.
