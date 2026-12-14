#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
umask 077
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
template=experiments/resident/out/on-demand/DashIsland.app
codesign --verify --strict --deep "$template"
app="$d/Test.app"
ditto "$template" "$app"
contents="$app/Contents"
helper="$contents/Helpers/IslandView.app"
plutil -replace CFBundleIdentifier -string dev.dashisland.SessionCheck "$contents/Info.plist"
"${RUSTC:-rustc}" --edition 2021 --test resident/session.rs -o "$d/session-tests"
"$d/session-tests"
swiftc -j 6 -O -parse-as-library -D ISLAND_COMPARE -D ISLAND_RESIDENT -D ISLAND_SPLIT \
  -target arm64-apple-macos13.0 -import-objc-header resident/session.h \
  experiments/resident/out/on-demand/libsession.a \
  $(find Sources -name '*.swift' ! -path 'Sources/App/*' | sort) experiments/resident/SessionCheck.swift \
  -o "$d/check"
cp "$d/check" "$contents/MacOS/DashIsland"
cp "$d/check" "$helper/Contents/MacOS/IslandView"
codesign --force --sign - --timestamp=none "$helper"
codesign --force --sign - --timestamp=none "$app"
python3 -B experiments/resident/session.py "$app"
