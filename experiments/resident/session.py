"""Measure both window lifecycles using one frozen copy of the current accounts."""
from pathlib import Path
import csv
import json
import subprocess
import sys
import tempfile
from compare import freeze, OUT

app = Path(sys.argv[1]).resolve()
binary = app / "Contents/MacOS/DashIsland"
with tempfile.TemporaryDirectory() as home:
    snapshot = freeze(home)
    root = Path(home) / "Library/Application Support/DashIsland"
    (root / "isolated").touch()
    print("Account count:", len(json.loads(snapshot)["accounts"]))
    with (OUT / "sessions.csv").open("w", newline="") as log:
        writer = csv.writer(log)
        writer.writerow(["mode", "phase", "cycle", "island_MiB", "dashboard_MiB", "total_MiB", "cycle_cpu_seconds"])
        for mode in ("inline", "split"):
            result = subprocess.run([binary, "--native", "--" + mode], check=True, timeout=65,
                                    env={"HOME": home, "CFFIXED_USER_HOME": home, "PATH": "/usr/bin:/bin"},
                                    stdout=subprocess.PIPE)
            rows = list(csv.reader(result.stdout.decode().splitlines()))
            assert [r[0] for r in rows] == ["before"] + ["open", "closed"] * 3 + ["settled"]
            totals = []
            cpu_seconds = []
            for phase, cycle, island, view, *cpu in rows:
                if phase == "closed":
                    cpu_seconds.append(round(float(cpu[0]), 4))
                total = float(island) + float(view)
                writer.writerow([mode, phase, cycle, island, view, total, cpu[0] if cpu else ""])
                totals.append(round(total, 2))
            print(mode, "before", totals[0], "open", totals[1:-1:2], "closed", totals[2:-1:2],
                  "settled", totals[-1], "CPU seconds", cpu_seconds, flush=True)
