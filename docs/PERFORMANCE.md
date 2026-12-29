# Keyloom 1.4 performance

These are local measurements from a single run on December 29, 2026. The Mac had an Apple M5 Pro, 24 GB of memory and macOS 27.2.1 (26B131). The build used Blood 0.0.26 in release mode and Apple Swift 6.4.2 with whole-module optimization.

The [test harness](../Tests/PanelChecks.swift) uses 168 synthetic rules. Eight open apps, six provide editing commands, one is a direct shortcut and 153 are click-only actions in a separate scrollable palette. No hardware input, installed library, live listener or action execution is needed.

## Palette display

| Operation | Observations | Median | 95th percentile |
| --- | ---: | ---: | ---: |
| Reopen the eight-app palette | 60 | 0.213 ms | 0.455 ms |
| Alternate between the app and editing palettes | 60 | 5.876 ms | 7.246 ms |

The first palette in the benchmark process took **34.70 ms** once. That sample includes initial view and icon setup. A previous smoke run can warm operating system caches. This is not a cold-boot measurement.

Timing starts before processing the prefix key-down event and ends after AppKit orders the offscreen panel, lays out its content and calls `displayIfNeeded()`. The harness checks visibility and dimensions. It closes the panel and releases the key outside the interval. The same unscrolled view can be reused until the palette, layout or library revision changes. Switching pages rebuilds it.

The measurement uses a 1440 × 900 point test area and the main thread. Real input also involves device polling, macOS event delivery, dispatch to the UI thread, active-app checks and display refresh. The timings do not measure the delay from pressing a physical button to seeing pixels on screen.

## Routing and library loading

| Operation | Observations | Median | 95th percentile |
| --- | ---: | ---: | ---: |
| Control + Option + N down and up | 200 batches of 100 | 0.096 µs | 0.104 µs |
| F16 then N, both down and up | 200 batches of 100 | 0.185 µs | 0.202 µs |
| Decode, validate and compile all 168 rules, group palettes and compute the revision | 30 | 2.419 ms | 2.613 ms |

Routing uses prebuilt CGEvents in memory. Each sequence checks the dispatch result. The routing percentiles describe **batch means**, excluding event creation, drawing and application work. Library measurements start from JSON bytes already in memory. No comparison to a different utility is implied.

## Installed app observation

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
