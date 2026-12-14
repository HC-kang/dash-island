#!/bin/bash
# Preview the prototype with the generated synthetic fixture only.
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -x out/notch || ! -s out/fixture.json ]]; then
    echo "Run experiments/resident/run.sh first." >&2
    exit 1
fi
cd out
exec ./notch --demo
