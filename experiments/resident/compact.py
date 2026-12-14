"""Isolated, paired check of the folded host. No labels or IDs in output."""
from compare import freeze, OUT
import csv
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as home:
    snapshot = freeze(home)
    with (OUT / 'compact.csv').open('w', newline='') as file:
        out = csv.writer(file)
        out.writerow(['run', 'host', 'phase', 'footprint_MiB', 'peak_MiB', 'cpu_seconds'])
        for i, names in enumerate([('swiftui', 'compact'), ('compact', 'swiftui')]*2, 1):
            for name in names:
                result = subprocess.run(['./check', '--native', '--' + name], cwd=OUT/'compact-test',
                                        env={'HOME': home, 'CFFIXED_USER_HOME': home, 'PATH': '/usr/bin:/bin'},
                                        timeout=35, input=snapshot, check=True, stdout=subprocess.PIPE)
                rows = list(csv.reader(result.stdout.decode().splitlines()))
                assert len(rows) == 9 and rows[-1][0] == 'settled'
                out.writerows([i, name, *row] for row in rows)
                file.flush()
                print(i, name, 'idle %.2f, settled %.2f, peak %.2f, CPU %.3fs' %
                      (float(rows[0][1]), float(rows[-1][1]), float(rows[-1][2]),
                       float(rows[-2][3])-float(rows[1][3])), flush=True)
