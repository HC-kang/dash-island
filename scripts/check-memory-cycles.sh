#!/usr/bin/env bash
# Repeat isolated UI cycles in separate processes. Send CSV to stdout.
set -euo pipefail
cd "$(dirname "$0")/.."
cycles="${1:-100}"
[[ "$cycles" =~ ^[1-9][0-9]{0,3}$ ]] || { echo 'Use 1 to 9999 cycles.' >&2; exit 2; }
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
mkdir "$d/home"
swiftc -j 6 -O -D ISLAND_PREVIEW -target arm64-apple-macos13.0 -parse-as-library \
  -o "$d/MemoryCycles" $(find Sources -name '*.swift' ! -path 'Sources/App/*') scripts/MemoryCycles.swift
cp -R Sources/Resources/{VendorLogos,*.lproj} "$d/"
echo 'surface,cycle,phase,footprint_MiB,lifetime_peak_MiB'
for surface in timeline dashboard island; do
  (cd "$d"; env -i HOME="$d/home" CFFIXED_USER_HOME="$d/home" PATH=/usr/bin:/bin \
    DASHISLAND_DEMO=1 DASHISLAND_DEMO_COUNT=20 ./MemoryCycles "$surface" "$cycles")
done
