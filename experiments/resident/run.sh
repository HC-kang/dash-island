#!/bin/bash
# Run from a checkout on macOS. No app installation or access to live accounts.
set -euo pipefail
cd "$(dirname "$0")"
cycles=${1:-100}
[[ "$cycles" =~ ^[1-9][0-9]{0,3}$ ]] || { echo "Expected 1-9999 cycles" >&2; exit 2; }
umask 077
mkdir -p out
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
out=$PWD/out
cargo build --release --locked --manifest-path collector/Cargo.toml
clang -O2 -Wall -Werror footprint.c -o out/footprint
clang -O2 -Wall -Wextra -Werror -Wno-deprecated-declarations -fobjc-arc \
  -mmacosx-version-min=13.0 -framework AppKit -framework QuartzCore Notch.m -o out/notch
(
    cd ../..
    swiftc -j 6 -O -D ISLAND_PREVIEW -target arm64-apple-macos13.0 -parse-as-library \
      -o "$out/baseline" $(find Sources -name '*.swift' ! -path 'Sources/App/*' | sort) scripts/MemoryCycles.swift
    cp -R Sources/Resources/{VendorLogos,*.lproj} "$out/"
)
(
    cd out
    env -i HOME="$tmp" CFFIXED_USER_HOME="$tmp" PATH=/usr/bin:/bin ./baseline fixture 20 > fixture.json
    env -i HOME="$tmp" CFFIXED_USER_HOME="$tmp" PATH=/usr/bin:/bin ./notch --snapshot
)
python3 -B replay.py --runs 5 > "$tmp/collector.csv"
python3 -B compare.py "$cycles"
cp "$tmp/collector.csv" out/collector.csv
cat out/collector.csv
