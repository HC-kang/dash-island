#!/usr/bin/env python3
"""Measure the running macOS island and dashboard together. No account data needed."""

import argparse
import math
import re
import statistics
import subprocess
import time


def processes():
    rows = subprocess.check_output(["ps", "-x", "-o", "pid=,time=,comm=", "-ww"], text=True)
    result = {}
    for row in rows.splitlines():
        if not re.search(r"/MacOS/DashIsland(Dashboard)?$", row):
            continue
        pid, cpu, _ = row.split(None, 2)
        seconds = 0.0
        for part in cpu.split(":"):
            seconds = seconds * 60 + float(part)
        result[pid] = seconds
    return result


def footprint(pid):
    output = subprocess.check_output(["footprint", "-p", pid], text=True)
    match = re.search(r"Footprint:\s+([\d.]+)\s+([KMGT]?B)\b", output)
    if not match:
        raise SystemExit("Cannot read physical footprint. Check macOS process permissions.")
    return float(match[1]) * 1024 ** (["B", "KB", "MB", "GB", "TB"].index(match[2]) - 2)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=60)
    duration = parser.parse_args().seconds
    if duration < 1:
        parser.error("--seconds must be positive")
    initial = processes()
    if not initial:
        raise SystemExit("Start Dash Island first.")
    start = time.monotonic()
    samples = []
    while time.monotonic() - start < duration:
        samples.append(sum(footprint(pid) for pid in initial))
        time.sleep(max(0, start + len(samples) - time.monotonic()))
    final = processes()
    elapsed = time.monotonic() - start
    if initial.keys() != final.keys():
        raise SystemExit("App processes changed during measurement. Repeat with a stable set.")
    cpu = 100 * (sum(final.values()) - sum(initial.values())) / elapsed
    p95 = sorted(samples)[math.ceil(0.95 * len(samples)) - 1]
    print(f"{len(initial)} process(es), {len(samples)} samples over {elapsed:.1f}s, "
          f"CPU {cpu:.1f}% of one core")
    print(f"Combined footprint (MiB): median {statistics.median(samples):.1f}, "
          f"p95 {p95:.1f}, sampled max {max(samples):.1f}")


if __name__ == "__main__":
    main()
