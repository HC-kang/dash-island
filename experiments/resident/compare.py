"""Render the real island and dashboard, without starting a second poller."""
import contextlib
import csv
import plistlib
import shutil
import sqlite3
import tempfile
import uuid
import json
from pathlib import Path
import statistics
import subprocess
import sys

OUT = Path(__file__).resolve().parent / "out"
SUPPORT = Path.home() / "Library/Application Support"
ROOT = SUPPORT / "DashIsland"


def freeze(home):
    """Only the allowlisted display files, no provider configs or secrets."""
    support = Path(home) / "Library/Application Support"
    root = support / "DashIsland"
    def copy(file):
        if file.is_file():
            if file.resolve() != file:
                raise RuntimeError("Refusing an indirect data file")
            target = support / file.relative_to(SUPPORT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(file, target)
    for name in ("accounts.json", "status.json", "usage-prices.json"):
        copy(ROOT / name)
    copy(SUPPORT / "DashIslandDashboard/groups.json")
    for user in json.loads((root / "accounts.json").read_bytes()):
        ref = user["credentialRef"]
        uuid.UUID(ref)
        for name in ("usage-match", ".dash-island-usage.json"):
            copy(ROOT / "accounts" / ref / name)
    for folder in ("quota-history", "usage-history"):
        for file in (ROOT / folder).glob("*.json"):
            copy(file)
    db = ROOT / "tracking/account-usage.sqlite"
    if db.is_file():
        if db.resolve() != db:
            raise RuntimeError("Unexpected database path")
        (root / "tracking").mkdir()
        with contextlib.closing(sqlite3.connect(db.as_uri()+"?mode=ro", uri=True)) as source, \
                contextlib.closing(sqlite3.connect(root / "tracking" / db.name)) as target:
            source.backup(target, pages=256)
            # A standalone copy has no WAL sidecars. Apple's read-only SQLite
            # may otherwise reject the first query, silently skipping activity.
            target.execute("PRAGMA journal_mode=DELETE").fetchone()
    pref = Path("Library/Preferences/dev.dashisland.DashIsland.plist")
    if (Path.home() / pref).is_file():
        prefs = plistlib.loads((Path.home() / pref).read_bytes())
        (Path(home) / pref).parent.mkdir(exist_ok=True)
        (Path(home) / pref).write_bytes(plistlib.dumps({k: v for k, v in prefs.items()
                                                       if k.startswith("DashIsland.")}))
    return (root / "status.json").read_bytes()


def measure(home, snapshot, surface, count, native):
    args = ["./measure", str(count)]
    if surface == "dashboard":
        args.append("--dashboard")
    if native:
        args.append("--native")
    result = subprocess.run(args, cwd=OUT, input=snapshot, stdout=subprocess.PIPE,
                            check=True, timeout=45 + count * 4,
                            env={"HOME": home, "CFFIXED_USER_HOME": home, "PATH": "/usr/bin:/bin"})
    rows = list(csv.reader(result.stdout.decode().splitlines()))
    expected = ["start"] + ["open", "closed"] * count + ["settled"]
    if [r[2] for r in rows] != expected:
        raise RuntimeError("Incomplete cycle sequence")
    return rows


def compare(home, snapshot, surface, count):
    result = [measure(home, snapshot, surface, count, native) for native in (False, True)]
    rows = json.loads(snapshot)["accounts"]
    print(surface, "accounts", len(rows), "windows", sum(len(row["windows"]) for row in rows))
    with (OUT / (surface + ".csv")).open("w", newline="") as f:
        writer = csv.writer(f)
        writer.writerow(["renderer", "cycle", "phase", "footprint_MiB", "lifetime_peak_MiB"])
        for series in result:
            writer.writerows(series)
            opened = [float(row[3]) for row in series if row[2] == "open"]
            print(series[0][0], "open median %.2f, settled %.2f, peak %.2f MiB" %
                  (statistics.median(opened), float(series[-1][3]), float(series[-1][4])))


if __name__ == "__main__":
    cycles = int(sys.argv[1])
    if not 1 <= cycles <= 9999:
        raise SystemExit("invalid cycle count")
    with tempfile.TemporaryDirectory() as home:
        snapshot = freeze(home)
        compare(home, snapshot, "island", cycles)
        compare(home, snapshot, "dashboard", max(2, min(6, cycles)))
