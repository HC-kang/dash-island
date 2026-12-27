#!/usr/bin/env bash
# Repeat isolated UI cycles in separate processes. Send CSV to stdout.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/check-build.sh
. scripts/check-build.sh
cycles="${1:-100}"
[[ "$cycles" =~ ^[1-9][0-9]{0,3}$ ]] || { echo 'Use 1 to 9999 cycles.' >&2; exit 2; }
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
compile_check scripts/MemoryCycles.swift "$d/MemoryCycles" -O -D ISLAND_PREVIEW
stage_check "$d"
echo 'surface,cycle,phase,footprint_MiB,lifetime_peak_MiB'
for surface in timeline dashboard island; do
  run_check "$d" DASHISLAND_DEMO=1 DASHISLAND_DEMO_COUNT=20 ./MemoryCycles "$surface" "$cycles"
done
