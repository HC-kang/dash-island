"""What the collector tests share: loading a script, telemetry payloads and a local port."""
import contextlib
import http.client
import importlib.util
from pathlib import Path
import socket


def load(name):
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def attributes(fields):
    return [{'key': k, 'value': {'stringValue' if isinstance(v, str) else 'intValue': v}} for k, v in fields.items()]


def log_record(fields, nanos='1789200000000000000'):
    return {'timeUnixNano': nanos, 'attributes': attributes(fields)}


def payload(*records, **resource):
    """One export request body. `resource` holds attributes every record inherits."""
    logs = {'scopeLogs': [{'logRecords': list(records)}]}
    if resource:
        logs['resource'] = {'attributes': attributes(resource)}
    return {'resourceLogs': [logs]}


def free_port():
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


def post(port, token, body, **headers):
    """Sends one export. The timeout is longer than the collector's own for a silent client."""
    with contextlib.closing(http.client.HTTPConnection('127.0.0.1', port, timeout=9)) as client:
        client.request('POST', '/v1/logs', body, {'Authorization': 'Bearer ' + token, **headers})
        reply = client.getresponse()
        return reply.status, reply.read()
