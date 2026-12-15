#!/usr/bin/env bash
# Exercise the native window and detail button using a disposable report.
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
out="${1:-}"
mkdir "$d/home"
swiftc -j 6 -D ISLAND_RESIDENT -D ISLAND_COMPARE -target arm64-apple-macos13.0 -parse-as-library \
  -o "$d/NavigationCheck" $(find Sources -name '*.swift' ! -path 'Sources/App/*') scripts/NavigationCheck.swift
cp -R Sources/Resources/{VendorLogos,*.lproj,usage-prices.json} "$d/"
cd "$d"
env -i HOME="$d/home" CFFIXED_USER_HOME="$d/home" PATH=/usr/bin:/bin ./NavigationCheck -AppleLanguages '(ko)'
if [[ -n "$out" ]]; then cp continuity.png "$out"; fi
