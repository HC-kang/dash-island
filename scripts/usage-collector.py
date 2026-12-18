#!/usr/bin/env python3
"""Local, metadata-only OTLP/JSON sink for account-attributed Codex/Claude usage.

Only completed usage events are stored. Raw OTLP payloads (which may include tool
output) never reach disk. Uses Python's stdlib; runs independently of the UI.
"""
import argparse
from datetime import datetime
import hashlib
import hmac
import json
import math
import os
import shutil
import time
from pathlib import Path
import sqlite3
import uuid


# Bump on every behavior change: connect-usage.py replaces an installed copy with a lower
# VERSION, and collector-status.json reports which copy is running.
VERSION = 5
MAX_BODY = 4 * 1024 * 1024
RETENTION_DAYS = 400  # The app reads at most 30 days; keep a year for comparisons.
LOG_LIMIT = 1024 * 1024  # launchd appends stderr to collector-errors.log forever otherwise.
SCHEMA = """
CREATE TABLE IF NOT EXISTS usage_events (
 provider TEXT NOT NULL, identity TEXT NOT NULL, event_id TEXT NOT NULL,
 timestamp REAL NOT NULL, model TEXT NOT NULL,
 input INTEGER NOT NULL, output INTEGER NOT NULL,
 cache_write INTEGER NOT NULL, cache_read INTEGER NOT NULL,
 dollars REAL, PRIMARY KEY(provider, identity, event_id)
);
CREATE INDEX IF NOT EXISTS usage_events_time ON usage_events(provider, timestamp);
CREATE TABLE IF NOT EXISTS claude_sessions (
 identity TEXT NOT NULL, event_id TEXT NOT NULL, digest BLOB NOT NULL,
 PRIMARY KEY(identity, event_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS claude_legacy_sequence ON usage_events(identity,lower(substr(event_id,1,36)),ltrim(substr(event_id,38),'0'))
WHERE provider='claude' AND substr(event_id,37,1)=':';
CREATE TRIGGER IF NOT EXISTS prune_claude_session AFTER DELETE ON usage_events
WHEN OLD.provider='claude' BEGIN
 DELETE FROM claude_sessions WHERE identity=OLD.identity AND event_id=OLD.event_id;
END;
"""


def identity(provider, account, organization=""):
    if not isinstance(account, str) or not account or len(account) > 512:
        return None
    if not isinstance(organization, str) or len(organization) > 512:
        return None
    return hashlib.sha256((provider + "\0" + account.lower() + "\0" + organization.lower()).encode()).hexdigest()


def attributes(items):
    out = {}
    for item in items or []:
        value = item.get("value", {})
        for kind in ("stringValue", "intValue", "doubleValue", "boolValue"):
            if kind in value:
                out[item.get("key", "")] = value[kind]
                break
    return out


def integer(value):
    if isinstance(value, bool):
        raise ValueError("boolean counter")
    number = float(value)
    if not math.isfinite(number) or not number.is_integer() or not 0 <= number <= 1e12:
        raise ValueError("invalid counter")
    return int(number)


RATE_KEYS = ("inputPerMillion", "outputPerMillion", "cacheCreationPerMillion", "cacheReadPerMillion")


def load_prices(path):
    """The app's cached UsagePriceCatalog as {model: rates}; None when missing or invalid."""
    try:
        catalog = json.loads(path.read_bytes())
        if catalog["schemaVersion"] != 1 or not catalog["models"]:
            return None
        prices = {}
        for model, price in catalog["models"].items():
            rates = [float(price[key]) for key in RATE_KEYS]
            if not all(math.isfinite(rate) and 0 <= rate <= 100_000 for rate in rates):
                return None  # Same rule as UsagePriceCatalog.valid: one bad row rejects the file.
            prices[model] = rates
        return prices
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        return None


def estimate(prices, model, tokens):
    """Mirror UsagePriceCatalog.price(for:).estimate: exact model, else drop a -YYYYMMDD suffix."""
    prices = prices or {}
    rates = prices.get(model)
    suffix = model[-9:]
    if rates is None and len(suffix) == 9 and suffix[0] == "-" and suffix[1:].isascii() and suffix[1:].isdigit():
        rates = prices.get(model[:-9])
    if rates is None:
        return None
    return sum(count * rate for count, rate in zip(tokens, rates)) / 1_000_000


def session_digest(value):
    if not isinstance(value, str) or len(value) != 36:
        return None
    try:
        parsed = uuid.UUID(value)
    except ValueError:
        return None
    if not parsed.int or str(parsed) != value.lower():
        return None
    return hashlib.sha256(('claude-session-v1:' + str(parsed)).encode()).digest()


def parse_record(record, resource, prices=None):
    a = dict(resource)
    a.update(attributes(record.get("attributes")))
    if a.get("dash_island.purpose") == "auth_refresh":
        return None
    name = a.get("event.name") or (record.get("body") or {}).get("stringValue", "")
    stamp = int(record.get("timeUnixNano") or 0)
    if stamp > 0:
        timestamp = stamp / 1e9
    else:
        # Rust tracing leaves the OTLP timestamp at zero; use its event time,
        # never the collector receive time (which changes on exporter retries).
        stamp = a.get("event.timestamp", "")
        date = datetime.fromisoformat(stamp.replace("Z", "+00:00"))
        if date.tzinfo is None:
            return None
        timestamp = date.timestamp()
    legacy = None
    if name in ("claude_code.api_request", "api_request"):
        provider = "claude"
        owner = identity(provider, a.get("user.account_uuid"), a.get("organization.id", ""))
        tokens = [integer(a[k]) for k in ("input_tokens", "output_tokens")]
        tokens += [integer(a.get(k, 0)) for k in ("cache_creation_tokens", "cache_read_tokens")]
        event_id = a.get("request_id") or a.get("client_request_id")
        if not event_id:
            session, sequence = a.get("session.id"), a.get("event.sequence")
            digest = session_digest(session)
            seq = str(sequence)
            if not digest or len(seq) > 20 or not seq.isascii() or not seq.isdigit() or int(seq) >= 2**64:
                return None
            legacy = (owner, session.lower(), str(int(seq)))
            event_id = f"session-v4:{digest.hex()}:{int(seq)}"
        dollars = a.get("cost_usd")
        if dollars is not None:
            dollars = float(dollars)
            if not math.isfinite(dollars) or not 0 <= dollars <= 1e6:
                dollars = None
    elif name == "codex.sse_event" and a.get("event.kind") == "response.completed":
        # Codex emits this completion event for both SSE and WebSocket transports.
        provider = "codex"
        owner = identity(provider, a.get("user.account_id"))
        full_input = integer(a["input_token_count"])
        output = integer(a["output_token_count"])
        read = integer(a.get("cached_token_count", 0))
        write = integer(a.get("cache_write_token_count", 0))
        if read + write > full_input:
            return None
        tokens = [full_input - read - write, output, write, read]
        session = a.get("conversation.id")
        if not session:
            return None
        event_id = str(session) + ":" + str(stamp)
        dollars = None  # Priced below, once the model is known.
    else:
        return None
    if not owner or not isinstance(event_id, str) or not 0 < len(event_id) <= 1024:
        return None
    model = a.get("model") or a.get("slug")
    if not isinstance(model, str) or not 0 < len(model) <= 256:
        return None
    if not math.isfinite(timestamp) or timestamp <= 0 or sum(tokens) == 0:
        return None
    if provider == "codex":
        # Codex reports no cost. Store the API-equivalent price the detail panel would show,
        # so projection learns from Codex too. Unknown models stay NULL (read-time pricing).
        dollars = estimate(prices, model, tokens)
        if dollars is not None and not 0 <= dollars <= 1e6:
            dollars = None
    digest = session_digest(a.get('session.id')) if provider == 'claude' else None
    return (provider, owner, event_id, timestamp, model, *tokens, dollars), digest, legacy


def ingest(db, payload, prices=None):
    accepted = 0
    for resource in payload.get("resourceLogs", []):
        common = attributes(resource.get("resource", {}).get("attributes"))
        for scope in resource.get("scopeLogs", []):
            for record in scope.get("logRecords", []):
                try:
                    parsed = parse_record(record, common, prices)
                except (ValueError, TypeError, KeyError, OverflowError, AttributeError):
                    continue
                if parsed:
                    row, digest, legacy = parsed
                    if legacy:
                        prior = db.execute("""SELECT event_id FROM usage_events WHERE provider='claude' AND substr(event_id,37,1)=':'
 AND identity=? AND lower(substr(event_id,1,36))=? AND ltrim(substr(event_id,38),'0')=ltrim(?,'0')
 AND length(event_id)>37 LIMIT 1""", legacy).fetchone()
                        if prior:
                            row = (*row[:2], prior[0], *row[3:])
                    cursor = db.execute("INSERT OR IGNORE INTO usage_events VALUES (?,?,?,?,?,?,?,?,?,?)", row)
                    accepted += cursor.rowcount
                    if digest is not None:
                        db.execute("""INSERT INTO claude_sessions(identity,event_id,digest) VALUES (?,?,?)
ON CONFLICT(identity,event_id) DO UPDATE SET digest=X'' WHERE digest<>excluded.digest""", (row[1], row[2], digest))
    db.commit()
    return accepted


def prune(db, now, days=RETENTION_DAYS):
    newest = db.execute("SELECT MAX(timestamp) FROM usage_events").fetchone()[0]
    if newest is None:
        return 0
    # Age counts from the newest row too, so a clock set far ahead cannot erase history.
    cursor = db.execute("DELETE FROM usage_events WHERE timestamp < ?", (min(now, newest) - days * 86400,))
    db.commit()
    return cursor.rowcount


def trim_log(path, limit=LOG_LIMIT):
    # launchd holds the file open with O_APPEND, so truncating in place is safe.
    try:
        if path.stat().st_size > limit:
            shutil.copyfile(path, path.with_name(path.name + ".1"))
            os.truncate(path, 0)
    except OSError:
        pass


def write_status(directory, status):
    temp = directory / "collector-status.tmp"
    temp.write_text(json.dumps(status))
    temp.replace(directory / "collector-status.json")


def launch_native(directory, port):
    """Replace this process, never leave a Python parent or a second listener."""
    native = directory / 'dash-island-collector'
    marker = directory / '.native-starting'
    if (directory.resolve() != Path(__file__).resolve().parent or not native.is_file()
            or native.is_symlink() or (directory / '.python-only').exists()):
        return
    try:
        if directory.stat().st_mode & 0o022 or native.stat().st_mode & 0o022:
            return
        # Removed by Rust only after binding and opening the DB. A failed
        # exec or crash during startup leaves the *next* launch in Python.
        with marker.open('xb'):
            pass
        os.execv(native, [str(native), '--directory', str(directory), '--port', str(port), '--installed'])
    except OSError:
        return


def serve(directory, port):
    from http.server import BaseHTTPRequestHandler, HTTPServer
    from socketserver import TCPServer
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    token = (directory / "collector-token").read_text().strip()
    db = sqlite3.connect(directory / "account-usage.sqlite")
    db.execute("PRAGMA journal_mode=WAL")
    db.executescript(SCHEMA)
    try:
        status = json.loads((directory / "collector-status.json").read_text())
    except (OSError, ValueError):
        status = {}
    if not isinstance(status, dict):
        status = {}
    # Keep lastBatchAt across restarts; version/startedAt say which copy is running.
    status.update(version=VERSION, engine="python", startedAt=time.time())
    write_status(directory, status)
    catalog = directory.parent / "usage-prices.json"  # Written by the app (LocalUsageStore).
    cached = {"stamp": None, "prices": None}

    def current_prices():
        try:
            stamp = catalog.stat().st_mtime_ns
        except OSError:
            return None
        if stamp != cached["stamp"]:
            cached.update(stamp=stamp, prices=load_prices(catalog))
        return cached["prices"]

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass  # Do not log bodies, request headers, URLs, or usage identities.

        def do_GET(self):
            self.send_response(204 if self.path == "/health" else 404)
            self.end_headers()

        def do_POST(self):
            if self.path != "/v1/logs":
                self.send_error(404)
                return
            if not hmac.compare_digest(self.headers.get("Authorization", ""), "Bearer " + token):
                self.send_error(401)
                return
            try:
                length = int(self.headers.get("Content-Length", "0"))
                if not 0 < length <= MAX_BODY or self.headers.get("Transfer-Encoding"):
                    self.send_error(413)
                    return
                if self.headers.get("Content-Encoding", "identity") != "identity":
                    self.send_error(415)
                    return
                raw = self.rfile.read(length)
                if len(raw) != length:
                    self.send_error(400)
                    return
                payload = json.loads(raw)
                if not isinstance(payload, dict):
                    raise ValueError("object required")
                accepted = ingest(db, payload, current_prices())
                status.update(lastBatchAt=time.time(), accepted=accepted)
                write_status(directory, status)
            except (ValueError, TypeError, KeyError, AttributeError, TimeoutError):
                db.rollback()
                self.send_error(400)
                return
            except sqlite3.Error:
                db.rollback()
                self.send_error(503)  # Exporter may retry; event IDs prevent duplicate totals.
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", "2")
            self.end_headers()
            self.wfile.write(b"{}")

    class CollectorServer(HTTPServer):
        maintained = 0

        def server_bind(self):
            # HTTPServer resolves the host before listening. On macOS that can block
            # even on 127.0.0.1. This receiver only needs its numeric loopback address.
            TCPServer.server_bind(self)
            self.server_name, self.server_port = self.server_address[:2]

        def service_actions(self):
            # serve_forever calls this between requests (about every 0.5 s); hourly is enough.
            now = time.time()
            if now - self.maintained < 3600:
                return
            self.maintained = now
            try:
                prune(db, now)
            except sqlite3.Error:
                db.rollback()
            trim_log(directory / "collector-errors.log")

        def get_request(self):
            connection, address = super().get_request()
            # Apply before BaseHTTPRequestHandler reads the request line/headers.
            # A body-only timeout leaves every later export blocked by an idle client.
            connection.settimeout(5)
            return connection, address

    # ponytail: serial requests bound memory and SQLite writes; a queue is only needed at higher local throughput.
    server = CollectorServer(("127.0.0.1", port), Handler)
    server.serve_forever()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--port", type=int, default=43190)
    args = parser.parse_args()
    os.umask(0o077)
    launch_native(args.directory, args.port)
    serve(args.directory, args.port)
