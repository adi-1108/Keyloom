# Keyloom 1.4 performance

These are local measurements from a single run on December 29, 2026. The Mac had an Apple M5 Pro, 24 GB of memory and macOS 27.2.1 (26B131). The build used Blood 0.0.26 in release mode and Apple Swift 6.4.2 with whole-module optimization.

The [test harness](../Tests/PanelChecks.swift) uses 168 synthetic rules. Eight open apps, six provide editing commands, one is a direct shortcut and 153 are click-only actions in a separate scrollable palette. No hardware input, installed library, live listener or action execution is needed.

## Palette display

| Operation | Observations | Median | 95th percentile |
| --- | ---: | ---: | ---: |
| Reopen the eight-app palette | 60 | 0.213 ms | 0.455 ms |
| Alternate between the app and editing palettes | 60 | 5.876 ms | 7.246 ms |

The first palette in the benchmark process took **34.70 ms** once. That sample includes initial view and icon setup. A previous smoke run can warm operating system caches. This is not a cold-boot measurement.

Timing starts before processing the prefix key-down event and ends after AppKit orders the offscreen panel, lays out its content and calls `displayIfNeeded()`. The harness checks visibility and dimensions. It closes the panel and releases the key outside the interval. The same unscrolled view can be reused until the palette, layout or library revision changes. Version 1.4.1 also releases the hidden panel after 15 seconds. Switching pages rebuilds it.

The measurement uses a 1440 × 900 point test area and the main thread. Real input also involves device polling, macOS event delivery, dispatch to the UI thread, active-app checks and display refresh. The timings do not measure the delay from pressing a physical button to seeing pixels on screen.

## Routing and library loading

| Operation | Observations | Median | 95th percentile |
| --- | ---: | ---: | ---: |
| Control + Option + N down and up | 200 batches of 100 | 0.096 µs | 0.104 µs |
| F16 then N, both down and up | 200 batches of 100 | 0.185 µs | 0.202 µs |
| Decode, validate and compile all 168 rules, group palettes and compute the revision | 30 | 2.419 ms | 2.613 ms |

Routing uses prebuilt CGEvents in memory. Each sequence checks the dispatch result. The routing percentiles describe **batch means**, excluding event creation, drawing and application work. Library measurements start from JSON bytes already in memory. No comparison to a different utility is implied.

## Idle memory

Starting in 1.4.2, closing the library automatically restarts Keyloom in the menu bar when the session can be safely released. The replacement loads the shortcut listener and device mappings without loading the editor. See [close behavior and exceptions](../README.md#keep-idle-memory-low). Both close paths use the same window delegate.

The following observations used the same local library with 167 rules, 135 enabled and 12 mouse mappings. The operating system and Mac were the same as above. The measurements cover one process and use decimal MB. The memory figures come from Darwin's `proc_pid_rusage` counters. The physical footprint is the system's accounting of memory charged to the process. Resident size (RSS) counts pages currently resident, including shared pages. The two counters can move independently.

### Automatic close in 1.4.2

The installed app returned to the menu bar after closing the library with either the red button or **File → Close**. The listener resumed with the same rule revision and all 12 device mappings. We verified the mappings through macOS. These measurements did not exercise the physical switches.

| How the library was closed | Samples | Median physical footprint | Peak physical footprint | Median RSS |
| --- | ---: | ---: | ---: | ---: |
| Red button, then window and status inspection | 90 | 28.5 MB | 30.5 MB | 93.9 MB |
| File → Close, no window or status query during sampling | 120 | 18.9 MB | 29.9 MB | 78.2 MB |

Each run sampled the new process once a second. Sampling began roughly nine seconds after launch in the first run and in the first second of the second run. Physical footprint stayed below 30 MB in 62 of 90 samples in the first run and all 120 in the second. RSS exceeded 30 MB in both runs. Differences in timing and inspection mean these results cannot establish that one close control uses less memory or guarantee a 30 MB ceiling. [View both sets of anonymous byte counts](benchmarks/idle-1.4.2.json).

### Manual restart in 1.4.1

**Both counters stayed under 30 MB for 31 consecutive settled samples** after a restart from the application menu. Over that half-minute, the physical footprint was 17.0 MB and RSS ranged from 20.3 to 25.0 MB. The listener and device mappings were active. This result is specific to this run.

The first two minutes matter. Starting about ten seconds after the final restart, 120 one-second samples showed a 17.0 MB median physical footprint and a 57.3 MB median RSS. RSS peaked at 60.7 MB and fell below 30 MB for the last 13 samples. The separate 31-sample check began about 149 seconds after launch. How quickly macOS reclaims shared pages depends on other activity. [Inspect the anonymous byte counts](benchmarks/idle-1.4.1.json).

### Earlier editor and palette checks

The following shorter checks tracked the editor and palette during development.

| Session | Median physical footprint | Median RSS |
| --- | ---: | ---: |
| 1.4.0, existing session with the library closed | 56.3 MB | 57.0 MB |
| 1.4.1, menu-bar launch with the library never opened | 19.1 MB | 78.2 MB |
| 1.4.1, after opening F16 and dismissing with Escape | 25.5 MB | 91.5 MB |
| 1.4.1, after opening and closing the full library | 51.7 MB | 138.1 MB |

Each row uses 11 samples one second apart. The F16 row uses the last 11 observations of a 31-sample run, after the 15-second reuse interval. The older session had been running longer. RSS varies with process age and system memory pressure, so these figures cannot establish a consistent RSS reduction or a memory ceiling. Physical footprint stayed under **30 MB** in the two menu-bar samples above. RSS exceeded that threshold early in the session. The full editor has a larger working set. Image matching, large palettes, opt-in clipboard history and other actions can change the result.

### Measure your session

Close any active dialogs, close the library and wait for the menu item to return. Let the session settle before measuring. A status query can bring some pages back into memory. In a source checkout run

```sh
pid=$(./keyloom status | python3 -c 'import json, sys; print(json.load(sys.stdin)["live"]["pid"])')
swift Tests/IdleMemory.swift "$pid" 31 | python3 -c '
import json, statistics, sys
rows = json.load(sys.stdin)
for key in rows[0]:
    print(key, round(statistics.median(row[key] for row in rows) / 1_000_000, 2), "MB")
'
```

The [sampler](../Tests/IdleMemory.swift) runs outside the app, accepts up to 120 samples and stops if the process changes. It reads only process resource counters. The app does not collect these measurements.

## Earlier installed app observation (1.4.0)

A separate check opened an installed four-item palette over Finder and dismissed it with Escape. The new window appeared in the macOS window list after approximately **52 ms** in one trial. This includes synthetic event posting and polling. It does not measure a physical key or screen refresh. The underlying library and screenshot are private.

One idle sample of the signed app with Diagnostics visible and the listener running showed **115.2 MiB resident** and **0.0% CPU** using `ps -p PID -o pcpu,rss,etime`. RSS includes shared pages. This is a snapshot, not a peak, a sustained average or a memory limit. To sample your own running copy, read the PID from `./keyloom status` and substitute the number for `PID`.

## Reproduce

Use a Mac with a graphical login and the [build prerequisites](../README.md#build-and-install). In the source directory run

```sh
./build.sh --capture
check=".build/Keyloom-capture.app/Contents/MacOS/Keyloom"
"$check" --benchmark smoke
"$check" --benchmark > .build/timings.json
```

Only the capture build includes this command. [Raw samples](benchmarks/m5-pro.json) use microseconds for every operation. Each value is already divided by its batch size. Use the sample median and nearest-rank 95th percentile. A simple independent calculation follows.

```sh
python3 - .build/timings.json <<'PY'
import json, math, statistics, sys
with open(sys.argv[1]) as report:
    results = json.load(report)
for name, measurement in results.items():
    samples = sorted(measurement["samples"])
    p95 = samples[math.ceil(0.95 * len(samples)) - 1] if len(samples) > 1 else None
    print(name, len(samples), "median µs", statistics.median(samples), "p95 µs", p95)
PY
```

Timing varies with hardware, foreground load, installed apps and macOS. For a new measurement, keep the same fixture and report the machine, operating system and compiler versions alongside the numbers.
