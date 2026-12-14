#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
out="$PWD/experiments/resident/out/compact-test"
mkdir -p "$out"
swiftc -j 6 -O -D ISLAND_RESIDENT -D ISLAND_COMPARE -D ISLAND_COMPACT -target arm64-apple-macos13.0 \
  -parse-as-library -o "$out/check" $(find Sources -name '*.swift' ! -path 'Sources/App/*' | sort) \
  experiments/resident/CompactCheck.swift
cp -R Sources/Resources/{VendorLogos,*.lproj,usage-prices.json} "$out/"
python3 -B experiments/resident/compact.py
