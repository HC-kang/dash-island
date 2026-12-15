"""Compare synthetic completed requests, storage parity and physical footprint."""
import argparse
import csv
import json
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid

HERE = Path(__file__).resolve().parent
RUST = HERE.parents[1] / "collector/target/release/dash-island-collector"
RATES = {"inputPerMillion": 3, "outputPerMillion": 8,
         "cacheCreationPerMillion": 4, "cacheReadPerMillion": 0.3}


def attrs(values):
    def encode(v):
        kind = {bool: "boolValue", int: "intValue", float: "doubleValue"}.get(type(v), "stringValue")
        return {kind: str(v) if type(v) is int else v}
    return [{"key": k, "value": encode(v)} for k, v in values.items()]


def frame(batch, edge=False):
    rows = []
    for i in range(20):
        common = {"model": "test-20261101", "organization.id": "org"}
        if i % 2:
            data = {"event.name": "claude_code.api_request", "user.account_uuid": f"acct{i}",
                    "request_id": str(batch), "input_tokens": 140, "output_tokens": 60,
                    "cache_creation_tokens": 10, "cache_read_tokens": 50, "cost_usd": 0.03}
        else:
            data = {"event.name": "codex.sse_event", "event.kind": "response.completed",
                    "user.account_id": f"acct{i}", "conversation.id": "test",
                    "input_token_count": 200, "output_token_count": 60,
                    "cache_write_token_count": 10, "cached_token_count": 50}
        if edge:
            if i == 0:
                data["cached_token_count"] = 201
            if i == 1:
                data["input_tokens"] = True
            if i == 2:
                data["model"] = "unpriced"
            if i == 3:
                data.pop("request_id")
                data.update({"session.id": str(uuid.UUID(int=1)), "event.sequence": 0})
            if i == 4:
                data["event.kind"] = "incomplete"
            if i == 5:
                data["dash_island.purpose"] = "auth_refresh"
            if i == 6:
                data["event.timestamp"] = "2026-10-05T08:30:00.123Z"
            if i == 7:
                data["user.account_uuid"] = ""
            if i == 8:
                data["output_token_count"] = -1
        record = {"attributes": attrs(data),
                  "timeUnixNano": "0" if "event.timestamp" in data else str(1700000000000000000 + batch * 10**9)}
        rows.append({"resource": {"attributes": attrs(common)}, "scopeLogs": [{"logRecords": [record]}]})
    return json.dumps({"resourceLogs": rows}, separators=(",", ":")).encode() + b"\n"


def sample(pid):
    result = subprocess.check_output([HERE / "out/footprint", str(pid)], text=True)
    return tuple(map(float, result.split()))


def replay(command, db, prices, frames):
    with subprocess.Popen([*command, db, prices], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as child:
        def send(data, expected):
            child.stdin.write(data)
            child.stdin.flush()
            value = child.stdout.readline().strip()
            if value != expected:
                raise RuntimeError(f"expected {expected}, got {value[:32]}")
        try:
            if child.stdout.readline() != b"ready\n":
                raise RuntimeError("collector startup failed")
            cold, _, start = sample(child.pid)
            for payload in frames:
                send(payload, b"20")
            busy, peak, end = sample(child.pid)
            time.sleep(0.25)
            idle, _, _ = sample(child.pid)
            # Check edge cases separately so they do not alter measured timings.
            send(frames[0], b"0")
            send(b"{invalid}\n", b"rejected")
            send(frame(len(frames), edge=True), b"14")
        finally:
            child.stdin.close()
        if child.wait(timeout=10):
            raise RuntimeError("collector exited abnormally")
    return cold, busy, idle, peak, end - start


def compare(a, b, count):
    with sqlite3.connect(a) as db:
        db.execute("ATTACH DATABASE ? AS other", (str(b),))
        for x, y in [("main", "other"), ("other", "main")]:
            n = db.execute(f"SELECT COUNT(*) FROM {x}.usage_events").fetchone()[0]
            if n != count or db.execute(f"SELECT * FROM {x}.usage_events EXCEPT SELECT * FROM {y}.usage_events LIMIT 1").fetchone():
                raise RuntimeError("usage rows differ")
        if db.execute("SELECT COUNT(*) FROM main.usage_events WHERE dollars IS NULL").fetchone()[0] != 1:
            raise RuntimeError("unexpected missing-price count")


def check_limits():
    """Exercise the lab's file and framing safeguards outside timed runs."""
    with tempfile.TemporaryDirectory() as work:
        db = Path(work) / "events.db"
        prices = Path(work) / "prices.json"
        prices.write_text("{}")
        command = [RUST, db, prices]
        limit = 4 * 1024 * 1024
        largest = b"{}" + b" " * (limit - 2)
        result = subprocess.run(command, input=largest + b"\n[]\n\xff\n{}\n",
                                capture_output=True, check=True, timeout=10)
        if result.stdout.splitlines() != [b"ready", b"0", b"rejected", b"rejected", b"0"]:
            raise RuntimeError("invalid frame handling at payload limit")
        previous = db.read_bytes()
        retry = subprocess.run(command, input=frame(0), capture_output=True, timeout=10)
        if not retry.returncode or db.read_bytes() != previous:
            raise RuntimeError("existing database not protected")
        for i, data in enumerate((largest + b" \n", b"{}")):
            result = subprocess.run([RUST, Path(work) / str(i), prices], input=data,
                                    capture_output=True, timeout=10)
            if not result.returncode or b"invalid frame" not in result.stderr:
                raise RuntimeError("accepted oversized or unterminated input")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--batches", type=int, default=500, choices=range(1, 2001), metavar="1..2000")
    parser.add_argument("--runs", type=int, default=3, choices=range(1, 11))
    args = parser.parse_args()
    check_limits()
    frames = [frame(i) for i in range(args.batches)]
    out = csv.writer(sys.stdout)
    out.writerow(["run", "collector", "events", "start_MiB", "active_MiB", "idle_MiB", "peak_MiB", "cpu_seconds"])
    commands = [("python", [sys.executable, "-I", "-B", HERE / "reference.py"]), ("rust", [RUST])]
    for run in range(1, args.runs + 1):
        with tempfile.TemporaryDirectory() as work:
            root = Path(work)
            prices = root / "prices.json"
            prices.write_text(json.dumps({"schemaVersion": 1, "models": {"test": RATES}}))
            for name, command in commands:
                metrics = replay(command, root / name, prices, frames)
                out.writerow([run, name, 20 * len(frames), *metrics])
            compare(root / "python", root / "rust", 20 * len(frames) + 14)
            commands.reverse()


if __name__ == "__main__":
    main()
