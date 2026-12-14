"""Drive the current Python ingest function without starting its HTTP server."""
import json
from pathlib import Path
import runpy
import sqlite3
import sys

collector = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/usage-collector.py"))
prices = collector["load_prices"](Path(sys.argv[2]))
with Path(sys.argv[1]).open("xb"):
    pass
db = sqlite3.connect(sys.argv[1])
db.execute("PRAGMA journal_mode=WAL")
db.executescript(collector["SCHEMA"])
print("ready", flush=True)
for line in sys.stdin.buffer:
    try:
        body = json.loads(line)
        if not isinstance(body, dict):
            raise ValueError
        accepted = collector["ingest"](db, body, prices)
        del body
        print(accepted, flush=True)
    except (ValueError, AttributeError, TypeError, KeyError):
        db.rollback()
        print("rejected", flush=True)
db.close()
