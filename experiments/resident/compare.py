"""Operate only on the two test executables, each in a disposable home."""
import csv
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

from replay import sample

OUT = Path(__file__).resolve().parent / "out"


def measure(command, cycles, csv_path):
    with tempfile.TemporaryDirectory() as home:
        env = {"HOME": home, "CFFIXED_USER_HOME": home, "PATH": "/usr/bin:/bin",
               "ISLAND_LAB_IDLE": "1"}
        if command[0] == "./baseline":
            env.update(DASHISLAND_DEMO="1", DASHISLAND_DEMO_COUNT="20")
        with subprocess.Popen(command, env=env, cwd=OUT, stdout=subprocess.PIPE, text=True) as child:
            rows = []
            try:
                for row in csv.reader(child.stdout):
                    rows.append(row)
                    if row[2] == "settled":
                        break
                if len(rows) != 2 * cycles + 2 or rows[-1][2] != "settled":
                    raise RuntimeError("cycle sequence incomplete")
                begin = sample(child.pid)
                t0 = time.monotonic()
                time.sleep(30)
                end = sample(child.pid)
                cpu = 100 * (end[2] - begin[2]) / (time.monotonic() - t0)
                if child.wait(timeout=10):
                    raise RuntimeError("renderer exited abnormally")
            finally:
                if child.poll() is None:
                    child.kill()
        with csv_path.open("w", newline="") as f:
            out = csv.writer(f)
            out.writerow(["surface", "cycle", "phase", "footprint_MiB", "lifetime_peak_MiB"])
            out.writerows(rows)
        opened = [float(r[3]) for r in rows if r[2] == "open"]
        return [float(rows[0][3]), statistics.median(opened), float(rows[-1][3]), float(rows[-1][4]), cpu]


if __name__ == "__main__":
    count = int(sys.argv[1])
    if not 1 <= count <= 9999:
        raise SystemExit("invalid cycle count")
    with tempfile.TemporaryDirectory() as home:
        result = subprocess.check_output(["./notch", "--empty"], cwd=OUT, text=True,
                                         env={"HOME": home, "CFFIXED_USER_HOME": home, "PATH": "/usr/bin:/bin"})
        (OUT / "empty.csv").write_text(result)
        print("Empty AppKit control:", result.strip().splitlines()[-1])
    values = []
    for name, args in [("swiftui", ["./baseline", "island"]), ("appkit", ["./notch"])]:
        v = measure([*args, str(count)], count, OUT / (name + ".csv"))
        values.append([name, *v])
        print(name, *v, flush=True)
    with (OUT / "renderers.csv").open("w", newline="") as f:
        out = csv.writer(f)
        out.writerow(["renderer", "start_MiB", "open_median_MiB", "settled_MiB", "peak_MiB", "idle_cpu_pct"])
        out.writerows(values)
