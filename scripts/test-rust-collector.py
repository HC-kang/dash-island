"""Install, switch, restart, and fail over using only private test directories."""
import contextlib
import hashlib
import uuid
import http.client
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import socket
import sqlite3
import subprocess
import sys
import tempfile
import time

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("runtime", HERE / "collector-runtime.py")
runtime = importlib.util.module_from_spec(spec)
spec.loader.exec_module(runtime)
native = HERE.parent / 'collector/target/release' / runtime.NATIVE
assert native.is_file(), 'build the Rust collector first'


def test_session_links(root):
    collector = runpy.run_path(str(HERE / runtime.SCRIPT))
    one, two = str(uuid.uuid4()), str(uuid.uuid4())

    def digest(session):
        return hashlib.sha256(('claude-session-v1:' + session).encode()).digest()

    def attributes(fields):
        return [{'key': k, 'value': {'stringValue': v}} for k, v in fields.items()]

    def call(key, session=None, account='a', **extra):
        fields = {'event.name': 'api_request', 'user.account_uuid': account, 'model': 'm',
                  'input_tokens': '1', 'output_tokens': '2', **extra}
        if key:
            fields['request_id'] = key
        if session:
            fields['session.id'] = session
        return {'attributes': attributes(fields), 'timeUnixNano': '1800000000000000000'}

    def batch(*records, common=None):
        resource = {'attributes': attributes({'session.id': common} if common else {})}
        return {'resourceLogs': [{'resource': resource, 'scopeLogs': [{'logRecords': list(records)}]}]}

    frames = [
        batch(call('retry'), call('conflict', one), call('bad', 'not-a-uuid'), call('old')),
        batch(call('retry', one.upper()), call('retry', two, 'b'), call('conflict', two)),
        batch(call('retry', one), call('conflict', one), call('resource'), call('override', two),
              call(None, **{'client_request_id': 'client'}), common=one),
        batch(call(None, one, **{'event.sequence': '007'}),
              call(None, one.upper(), **{'event.sequence': '7'}),
              call(None, one, **{'event.sequence': '-1'}),
              call(None, 'not-a-session', **{'event.sequence': '7'})),
        batch(call(None, one.upper(), **{'event.sequence': '7'})),
    ]
    price = root / 'empty.json'
    price.write_text('{}')
    path = root / 'native.sqlite'
    result = subprocess.run([native, path, price], input=''.join(json.dumps(f) + '\n' for f in frames),
                            text=True, capture_output=True, check=True)
    assert result.stdout.splitlines() == ['ready', '4', '1', '3', '1', '0']
    with contextlib.closing(sqlite3.connect(':memory:')) as db, contextlib.closing(sqlite3.connect(path)) as rust:
        # Upgrade a populated v3 database in place.
        db.executescript(collector['SCHEMA'].split('CREATE TABLE IF NOT EXISTS claude_sessions')[0])
        db.execute("INSERT INTO usage_events VALUES('claude','legacy','pre-v4',100,'m',1,2,0,0,NULL)")
        db.executescript(collector['SCHEMA'])
        assert [collector['ingest'](db, f) for f in frames] == [4, 1, 3, 1, 0]
        assert db.execute("SELECT COUNT(*) FROM usage_events WHERE identity='legacy'").fetchone() == (1,)
        query = "SELECT * FROM usage_events WHERE identity!='legacy' ORDER BY identity,event_id"
        assert db.execute(query).fetchall() == rust.execute(query).fetchall()
        for conn in (db, rust):
            items = dict(((identity, key), value) for identity, key, value in conn.execute(
                'SELECT identity,event_id,digest FROM claude_sessions'))
            a = collector['identity']('claude', 'a')
            b = collector['identity']('claude', 'b')
            fallback = 'session-v4:' + digest(one).hex() + ':7'
            assert items == {(a, fallback): digest(one), (a, 'retry'): digest(one), (b, 'retry'): digest(two),
                             (a, 'conflict'): b'', (a, 'client'): digest(one),
                             (a, 'resource'): digest(one), (a, 'override'): digest(two)}
            conn.execute("DELETE FROM usage_events WHERE provider='claude' AND identity=? AND event_id='retry'", (a,))
            assert conn.execute("SELECT identity FROM claude_sessions WHERE event_id='retry'").fetchall() == [(b,)]
    print('PASS: v3 upgrade, Rust/Python session digests, replay conflicts, account isolation and expiry')


def test_bundled_update(root):
    resources = root / 'Contents/Resources'
    resources.mkdir(parents=True)
    helpers = resources.parent / 'Helpers'
    helpers.mkdir()
    for name in ('connect-usage.py', runtime.SCRIPT):
        shutil.copyfile(HERE / name, resources / name)
    shutil.copyfile(native, helpers / runtime.NATIVE)
    install = runpy.run_path(str(resources / 'connect-usage.py'))['install_runtime']
    tracking = root / 'tracking'
    tracking.mkdir()
    rollback = tracking / '.python-only'
    rollback.touch()
    (tracking / '.native-starting').touch()
    install(tracking, (resources / runtime.SCRIPT).read_bytes())
    binary = tracking / runtime.NATIVE
    assert binary.stat().st_mode & 0o777 == 0o700
    assert binary.read_bytes() == native.read_bytes()
    assert (tracking / runtime.SCRIPT).read_bytes() == (HERE / runtime.SCRIPT).read_bytes()
    assert rollback.exists() and not (tracking / '.native-starting').exists()
    subprocess.run(['codesign', '--verify', '--strict', binary], check=True)
    print('PASS: bundled install preserves signature, permissions and explicit Python selection')


def test(home):
    home = home.resolve()
    directory = home / 'Library/Application Support/DashIsland/tracking'
    directory.mkdir(parents=True, mode=0o700)
    script = directory / runtime.SCRIPT
    original = (HERE / runtime.SCRIPT).read_bytes()
    script.write_bytes(original)
    token = directory / 'collector-token'
    token.write_text('fake-authorization')
    db = directory / 'account-usage.sqlite'
    legacy = str(uuid.uuid4())
    owner = runpy.run_path(str(HERE / runtime.SCRIPT))['identity']('claude', 'example')
    schema = runpy.run_path(str(HERE / runtime.SCRIPT))['SCHEMA']
    with contextlib.closing(sqlite3.connect(db)) as seeded:
        seeded.executescript(schema.split('CREATE TABLE IF NOT EXISTS claude_sessions')[0])
        seeded.execute("INSERT INTO usage_events VALUES ('claude',?,?,?,'example',26,17,0,0,NULL)",
                       (owner, legacy.upper() + ':004', time.time()))
        seeded.commit()
    agent = home / 'Library/LaunchAgents' / (runtime.LABEL + '.plist')
    agent.parent.mkdir(parents=True)
    args = [sys.executable, str(script), '--directory', str(directory), '--port', '43190']
    config = plistlib.dumps({'Label': runtime.LABEL, 'ProgramArguments': args, 'KeepAlive': True})
    agent.write_bytes(config)
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        port = probe.getsockname()[1]

    child = None
    def stop():
        if child and child.poll() is None:
            child.terminate()
            child.wait(timeout=10)

    def reboot():
        nonlocal child
        stop()
        child = subprocess.Popen([*args[:-1], str(port)], env={'HOME': str(home), 'PATH': '/usr/bin:/bin'})

    def health(root, _, engine, since, **options):
        # Use the real switch timeout, including its short check for an unchanged install.
        started = time.monotonic()
        ready = runtime.ready(root, port, engine, since, **options)
        elapsed = time.monotonic() - started
        if not ready:
            status = root / 'collector-status.json'
            print(f'{engine} not ready after {elapsed:.1f}s: exit={child.poll()}, '
                  f'status_file={status.is_file()}', file=sys.stderr)
        elif elapsed >= 1:
            print(f'{engine} ready after {elapsed:.1f}s')
        return ready

    def read_status():
        return json.loads((directory / 'collector-status.json').read_bytes())

    def submit(index):
        fields = {'event.name': 'api_request', 'request_id': str(index), 'model': 'example',
                  'user.account_uuid': 'example', 'input_tokens': '26', 'output_tokens': '17',
                  'cost_usd': '0.000019'}
        if index is None:
            del fields['request_id']
            fields.update({'session.id': legacy, 'event.sequence': '4'})
        record = {'attributes': [{'key': k, 'value': {'stringValue': v}} for k, v in fields.items()],
                  'timeUnixNano': str(time.time_ns())}
        body = json.dumps({'resourceLogs': [{'scopeLogs': [{'logRecords': [record]}]}]})
        with contextlib.closing(http.client.HTTPConnection('127.0.0.1', port, timeout=9)) as client:
            client.request("POST", "/v1/logs", body, {'Authorization': 'Bearer fake-authorization'})
            reply = client.getresponse()
            assert reply.status == 200 and reply.read() == b'{}'

    try:
        reboot()
        # Allow the same cold start as test-usage-collector.py, still requiring HTTP 204.
        assert health(directory, None, 'python', 0, timeout=30)
        submit(1)
        first = read_status()
        assert first['version'] == runtime.version(original)
        runtime.switch(home, 'rust', native, reboot, health)
        assert read_status()['version'] == first['version']
        assert child.poll() is None and read_status()['lastBatchAt'] == first['lastBatchAt']
        assert not (directory / '.native-starting').exists()
        submit(None)
        assert read_status()['accepted'] == 0
        submit(1)
        assert read_status()['accepted'] == 0
        with socket.create_connection(('127.0.0.1', port), timeout=1):
            submit(2)  # A preceding connection without headers times out.
        assert read_status()['accepted'] == 1
        # Kill after acknowledgment. Reopen the same WAL and reject the retry.
        child.kill()
        child.wait(timeout=10)
        since = time.time()
        reboot()
        assert health(directory, None, 'rust', since)
        submit(2)
        assert read_status()['accepted'] == 0
        runtime.switch(home, 'python', native, reboot, health)
        submit(None)
        assert read_status()['accepted'] == 0
        submit(3)
        assert read_status()['engine'] == 'python'
        # Force the post-restart check to fail. Restore the previous selection.
        since = time.time()
        try:
            runtime.switch(home, 'rust', native, reboot, lambda *a, **kw: False)
            raise AssertionError('rollback was not triggered')
        except RuntimeError as e:
            assert 'health check failed' in str(e)
        assert health(directory, None, 'python', since)
        (directory / '.python-only').unlink()
        (directory / '.native-starting').touch()
        since = time.time()
        reboot()
        assert health(directory, None, 'python', since), 'incomplete native startup must fall back'
        submit(4)
        assert agent.read_bytes() == config and token.read_text() == 'fake-authorization'
        with contextlib.closing(sqlite3.connect(db)) as conn:
            assert conn.execute('PRAGMA integrity_check').fetchone() == ('ok',)
            assert conn.execute('SELECT COUNT(*), SUM(input), SUM(output) FROM usage_events').fetchone() == (5,130,85)
            assert conn.execute('SELECT event_id,digest FROM claude_sessions').fetchall() == [
                (legacy.upper() + ':004', hashlib.sha256(('claude-session-v1:' + legacy).encode()).digest())]
        print('PASS: Python to Rust to Python, crash recovery, dedup, idle timeout, rollback, unchanged configuration')
    finally:
        stop()


with tempfile.TemporaryDirectory() as work:
    test_session_links(Path(work))
    test_bundled_update(Path(work))
    test(Path(work))
