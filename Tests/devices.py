"""Read-only launch-to-device-list timing. Includes CLI startup and output, no input timing."""

import json
import math
import statistics
import subprocess
import sys
import time
from pathlib import Path

home = Path.home()
apps = {
    "Keyloom": [
        str(home / "Applications/Keyloom.app/Contents/MacOS/Keyloom"),
        "devices",
    ],
    "Karabiner": [
        "/Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli",
        "--list-connected-devices",
    ],
}


def read_devices(name):
    start = time.monotonic_ns()
    out = subprocess.check_output(apps[name], timeout=4)
    elapsed = (time.monotonic_ns() - start) / 1e6
    rows = json.loads(out)
    if not rows:
        raise RuntimeError("No devices")
    ids = set()
    for row in rows:
        if name == "Keyloom":
            ids.add(row["id"])
        else:
            d = row["device_identifiers"]
            if d.get("is_keyboard"):
                ids.add(f"{d.get('vendor_id', 0)}:{d.get('product_id', 0)}")
    return elapsed, ids


def main():
    count = int(sys.argv[1])
    target = sys.argv[2]
    samples = {name: [] for name in apps}
    for i in range(count + 1):
        for name in list(apps) if i % 2 else list(reversed(apps)):
            elapsed, ids = read_devices(name)
            if target not in ids:
                raise RuntimeError(f"Device not visible in {name}")
            if i:
                samples[name].append(elapsed)
    for name, values in samples.items():
        print(
            name,
            "samples",
            count,
            "ms median",
            statistics.median(values),
            "p95",
            sorted(values)[math.ceil(0.95 * count) - 1],
        )


if __name__ == "__main__":
    main()
