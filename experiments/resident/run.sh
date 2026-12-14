#!/bin/bash
# Build the measurement executable and compare the two renderers on saved data.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
cycles=${1:-10}
[[ "$cycles" =~ ^[1-9][0-9]{0,3}$ ]] || { echo "Expected 1-9999 cycles" >&2; exit 2; }
mkdir -p out
out=$PWD/out
(
    cd ../..
    swiftc -j 6 -O -D ISLAND_RESIDENT -D ISLAND_COMPARE -target arm64-apple-macos13.0 -parse-as-library \
      -o "$out/measure" $(find Sources -name '*.swift' ! -path 'Sources/App/*' | sort) experiments/resident/LiveCycles.swift
    cp -R Sources/Resources/{VendorLogos,*.lproj,usage-prices.json} "$out/"
)
python3 -B compare.py "$cycles"
