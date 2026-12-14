"""Install, switch, restart, and fail over using only private test directories."""
import contextlib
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
    db.touch()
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

    def health(root, _, engine, since, timeout=5):
        return runtime.ready(root, port, engine, since, timeout)

    def read_status():
        return json.loads((directory / 'collector-status.json').read_bytes())

    def submit(index):
        fields = {'event.name': 'api_request', 'request_id': str(index), 'model': 'example',
                  'user.account_uuid': 'example', 'input_tokens': '26', 'output_tokens': '17',
                  'cost_usd': '0.000019'}
        record = {'attributes': [{'key': k, 'value': {'stringValue': v}} for k, v in fields.items()],
                  'timeUnixNano': str(time.time_ns())}
        body = json.dumps({'resourceLogs': [{'scopeLogs': [{'logRecords': [record]}]}]})
        with contextlib.closing(http.client.HTTPConnection('127.0.0.1', port, timeout=9)) as client:
            client.request("POST", "/v1/logs", body, {'Authorization': 'Bearer fake-authorization'})
            reply = client.getresponse()
            assert reply.status == 200 and reply.read() == b'{}'

    try:
        reboot()
        assert health(directory, None, 'python', 0)
        submit(1)
        first = read_status()
        runtime.switch(home, 'rust', native, reboot, health)
        assert child.poll() is None and read_status()['lastBatchAt'] == first['lastBatchAt']
        assert not (directory / '.native-starting').exists()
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
            assert conn.execute('SELECT COUNT(*), SUM(input), SUM(output) FROM usage_events').fetchone() == (4,104,68)
        print('PASS: Python to Rust to Python, crash recovery, dedup, idle timeout, rollback, unchanged configuration')
    finally:
        stop()


with tempfile.TemporaryDirectory() as work:
    test_bundled_update(Path(work))
    test(Path(work))
