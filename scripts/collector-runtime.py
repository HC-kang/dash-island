#!/usr/bin/env python3
"""Change only an existing Dash Island receiver. Never edit a provider or login."""
import argparse
import fcntl
import http.client
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time

LABEL = 'dev.dashisland.usage-collector'
NATIVE = 'dash-island-collector'
SCRIPT = 'usage-collector.py'
BASE = Path(__file__).resolve().parent


def atomic(path, data, mode=0o600):
    if path.is_symlink():
        raise RuntimeError('Refusing an indirect collector path')
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            out.write(data)
            out.flush()
            os.fchmod(out.fileno(), mode)
            os.fsync(out.fileno())
            tmp.replace(path)
        finally:
            tmp.unlink(missing_ok=True)


def version(data):
    match = re.search(rb'^VERSION = (\d+)$', data, re.MULTILINE)
    if not match:
        raise RuntimeError('Unrecognized collector script')
    return int(match[1])


def ready(directory, port, engine, since, timeout=15):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        client = http.client.HTTPConnection('127.0.0.1', port, timeout=1)
        try:
            status = json.loads((directory / 'collector-status.json').read_bytes())
            if status.get('engine') == engine and status.get('startedAt', 0) >= since:
                client.request('GET', '/health')
                if client.getresponse().status == 204:
                    return True
        except (OSError, http.client.HTTPException, ValueError):
            pass
        finally:
            client.close()
        time.sleep(0.1)
    return False


def restart():
    # Keep the same launchd job, port, token and interpreter. No bootstrap,
    # connector run, configuration rewrite or session restart.
    subprocess.run(['launchctl', 'kickstart', '-k', f'gui/{os.getuid()}/{LABEL}'],
                   capture_output=True, check=True, timeout=20)


def switch(home, engine, native, reboot, check=ready):
    directory = home / 'Library/Application Support/DashIsland/tracking'
    plist = home / 'Library/LaunchAgents' / (LABEL + '.plist')
    script = directory / SCRIPT
    if (directory.resolve() != directory or directory.stat().st_uid != os.getuid()
            or directory.stat().st_mode & 0o022 or plist.is_symlink()):
        raise RuntimeError('Unexpected tracking directory or launch agent')
    for name in (SCRIPT, NATIVE, 'collector-token', 'account-usage.sqlite', '.python-only',
                 'collector-status.json', '.native-starting', '.switch.lock', 'runtime-backups'):
        if (directory / name).is_symlink():
            raise RuntimeError('Refusing an indirect collector file')
    job = plistlib.loads(plist.read_bytes())
    args = job.get('ProgramArguments', [])
    if (job.get('Label') != LABEL or job.get('KeepAlive') is not True or len(args) != 6
            or args[1:] != [str(script), '--directory', str(directory), '--port', '43190']
            or not os.access(args[0], os.X_OK)
            or not all((directory / n).is_file() for n in ('collector-token', 'account-usage.sqlite', SCRIPT))):
        raise RuntimeError('Expected an existing connected Dash Island collector')
    with (directory / '.switch.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        new = (BASE / SCRIPT).read_bytes()
        if version(script.read_bytes()) > version(new):
            raise RuntimeError('Refusing to downgrade a newer collector')
        changes = {SCRIPT: new, '.python-only': b'' if engine == 'python' else None,
                   '.native-starting': None}
        if engine == 'rust':
            changes[NATIVE] = native.read_bytes()
        old = {name: (directory / name).read_bytes() if (directory / name).exists() else None
               for name in changes}
        if old == changes and check(directory, 43190, engine, 0, timeout=1):
            return
        backup = directory / 'runtime-backups' / str(time.time_ns())
        backup.mkdir(mode=0o700, parents=True)
        def apply(root, name, data):
            if data is None:
                (root / name).unlink(missing_ok=True)
            else:
                atomic(root / name, data, 0o700 if name == NATIVE else 0o600)
        for name, data in old.items():
            apply(backup, name, data)
        applied = []
        started = False
        try:
            for name, value in changes.items():
                if value != old[name]:
                    apply(directory, name, value)
                    applied.append(name)
            since = time.time()
            started = True
            reboot()
            if not check(directory, 43190, engine, since):
                raise RuntimeError('Receiver health check failed')
        except BaseException:
            for name in reversed(applied):
                apply(directory, name, old[name])
            # Failed native startup can leave this sentinel even when absent before.
            apply(directory, '.native-starting', old['.native-starting'])
            if started:
                reboot()
            raise


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('engine', choices=['rust', 'python'])
    choice = parser.parse_args().engine
    os.umask(0o077)
    native = (BASE.parent / 'Helpers' / NATIVE if BASE.name == 'Resources'
              else BASE.parent / 'collector/target/release' / NATIVE)
    if choice == 'rust':
        subprocess.run(['codesign', '--verify', '--strict', str(native)], check=True)
    switch(Path.home(), choice, native, restart)
    print(f'Collector healthy ({choice}). Provider settings unchanged.')
