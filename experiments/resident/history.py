"""Compare both loopback collectors using the same local usage history.

The original collector deliberately retains no request bodies. Reconstruct
completed events from stored counters, with fresh opaque identity surrogates.
Never read credentials, install a service, write to the source, or log payloads.
"""
import contextlib
import http.client
import json
from pathlib import Path
import secrets
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time

from replay import HERE, RUST, attrs, sample

ROOT = Path.home() / "Library/Application Support/DashIsland"
DB = "account-usage.sqlite"


@contextlib.contextmanager
def receiver(directory, rust):
    with socket.socket() as reserved:
        reserved.bind(("127.0.0.1", 0))
        port = reserved.getsockname()[1]
    command = [RUST] if rust else [sys.executable, "-I", "-B", HERE.parents[1] / "scripts/usage-collector.py"]
    child = subprocess.Popen([*command, "--directory", directory, "--port", str(port)],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    key = (directory / "collector-token").read_text()
    def post(body, *, auth=True, code=200, path="/v1/logs", encoding="identity"):
        client = http.client.HTTPConnection("127.0.0.1", port, timeout=10)
        try:
            client.request("POST", path, body, {"Authorization": "Bearer " + key if auth else "",
                                               "Content-Type": "application/json", "Content-Encoding": encoding})
            response = client.getresponse()
            if response.status != code or (code == 200 and response.read() != b"{}"):
                raise RuntimeError(f"HTTP {response.status}, expected {code}")
        finally:
            client.close()
    try:
        deadline = time.monotonic() + 10
        while True:
            if child.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError("receiver did not start")
            try:
                post(b"", auth=False, code=401)
                break
            except ConnectionRefusedError:
                time.sleep(0.05)
        post(b"", code=404, path="/other")
        post(b"{}", encoding="gzip", code=415)
        post(b"{", code=400)
        post(b"", code=413)
        yield post, child.pid
    finally:
        if child.poll() is None:
            child.terminate()
        child.wait(timeout=10)


def batches(db):
    owners = {}
    cursor = db.execute("""SELECT rowid,provider,identity,timestamp,model,input,output,cache_write,cache_read,dollars
                           FROM usage_events ORDER BY rowid""")
    while rows := cursor.fetchmany(200):
        records = []
        for seq, vendor, key, stamp, model, prompt, result, write, read, cost in rows:
            owner = owners.setdefault((vendor, key), str(len(owners)))
            if vendor == "claude":
                a = {"event.name": "claude_code.api_request", "user.account_uuid": owner,
                     "request_id": str(seq), "input_tokens": prompt, "output_tokens": result,
                     "cache_creation_tokens": write, "cache_read_tokens": read}
                if cost is not None:
                    a["cost_usd"] = cost
            elif vendor == "codex":
                a = {"event.name": "codex.sse_event", "event.kind": "response.completed",
                     "user.account_id": owner, "conversation.id": str(seq),
                     "input_token_count": prompt + write + read, "output_token_count": result,
                     "cached_token_count": read, "cache_write_token_count": write}
            else:
                raise RuntimeError("unsupported provider in usage history")
            a["model"] = model
            records.append({"attributes": attrs(a), "timeUnixNano": str(round(stamp * 1e9))})
        yield json.dumps({"resourceLogs": [{"scopeLogs": [{"logRecords": records}]}]},
                         separators=(",", ":"), allow_nan=False).encode(), len(records)


def verify(root, count):
    with contextlib.closing(sqlite3.connect(root / "python" / DB)) as db:
        db.execute("ATTACH DATABASE ? AS other", (str(root / "rust" / DB),))
        for a, b in [("main", "other"), ("other", "main")]:
            if db.execute(f"SELECT COUNT(*) FROM {a}.usage_events").fetchone()[0] != count:
                raise RuntimeError("event count mismatch")
            if db.execute(f"""SELECT * FROM {a}.usage_events
                              EXCEPT SELECT * FROM {b}.usage_events LIMIT 1""").fetchone():
                fields = ["provider", "identity", "event_id", "timestamp", "model", "input",
                          "output", "cache_write", "cache_read", "dollars"]
                cols = ", ".join(f"SUM(x.{k} IS NOT y.{k})" for k in fields)
                diff = db.execute(f"SELECT {cols} FROM main.usage_events x JOIN other.usage_events y ON x.rowid=y.rowid").fetchone()
                raise RuntimeError(f"collector mismatch counts: {dict(zip(fields, diff))}")


def main():
    with tempfile.TemporaryDirectory() as work, contextlib.ExitStack() as stack:
        root = Path(work)
        path = ROOT / "tracking" / DB
        if path.resolve() != path:
            raise RuntimeError("unexpected history path")
        source = stack.enter_context(contextlib.closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)))
        # Release the live WAL reader before starting the HTTP replays.
        frozen = stack.enter_context(contextlib.closing(sqlite3.connect(root / "history.sqlite")))
        source.backup(frozen, pages=256)
        source.close()
        if (ROOT / "usage-prices.json").is_file():
            (root / "usage-prices.json").write_bytes((ROOT / "usage-prices.json").read_bytes())
        targets = []
        for name in ("python", "rust"):
            directory = root / name
            directory.mkdir(mode=0o700)
            (directory / ".isolated-replay").touch()
            (directory / "collector-token").write_text(secrets.token_hex(32))
            targets.append(directory)
        count = 0
        with contextlib.ExitStack() as running:
            workers = [running.enter_context(receiver(d, d.name == "rust")) for d in targets]
            start = [sample(pid) for _, pid in workers]
            for i, (body, length) in enumerate(batches(frozen)):
                if i == 0:
                    first = body
                for post, _ in workers[::1 if i % 2 == 0 else -1]:
                    post(body)
                count += length
            if not count:
                raise RuntimeError("no stored events, cannot validate")
            time.sleep(0.25)
            for d, (_, pid), before in zip(targets, workers, start):
                idle, peak, cpu = sample(pid)
                print(d.name, "after %.2f MiB, peak %.2f MiB, CPU %.3f s" % (idle, peak, cpu - before[2]), flush=True)
        for directory in targets:
            with receiver(directory, directory.name == "rust") as (post, _):
                post(first)
                status = json.loads((directory / "collector-status.json").read_bytes())
                if status["accepted"] != 0 or status["version"] != 2 or status["lastBatchAt"] < status["startedAt"]:
                    raise RuntimeError("restart or duplicate handling mismatch")
        verify(root, count)
        print("Matched", count, "stored calls after replay, restart and retransmission.")


if __name__ == "__main__":
    main()
