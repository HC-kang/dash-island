#!/usr/bin/env bash
# Exercise the native window and detail button using a disposable report.
# Usage: check-dashboard-navigation.sh [image-file]
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/check-build.sh
. scripts/check-build.sh
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
compile_check scripts/NavigationCheck.swift "$d/NavigationCheck" -D ISLAND_RESIDENT -D ISLAND_COMPARE
stage_check "$d"
cp Sources/Resources/usage-prices.json "$d/"
run_check "$d" ./NavigationCheck -AppleLanguages '(ko)'
if [[ -n "${1:-}" ]]; then cp "$d/continuity.png" "$1"; fi
