#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
mkdir "$d/home"
swiftc -j 6 -D ISLAND_PREVIEW -target arm64-apple-macos13.0 -parse-as-library \
  -o "$d/PreviewCheck" $(find Sources -name '*.swift' ! -path 'Sources/App/*') scripts/PreviewCheck.swift
cp -R Sources/Resources/{VendorLogos,*.lproj} "$d/"
for locale in ko en; do
  (cd "$d"; env -i HOME="$d/home" CFFIXED_USER_HOME="$d/home" PATH=/usr/bin:/bin PREVIEW_SMOKE_CLI="${PREVIEW_SMOKE_CLI:-}" ./PreviewCheck -AppleLanguages "($locale)")
  if [[ -n "${1:-}" ]]; then
    mkdir -p "$1"
    for name in notch notch-316 notch-576 risk-316 risk-576 interruption limited-history focus-choice focus-risk focus-unknown; do
      cp "$d/$name.png" "$1/$name-$locale.png"
    done
    cp "$d/dials.png" "$1/dials-$locale.png"
    cp "$d/claude-week.png" "$1/claude-week-$locale.png"
    cp "$d/themes.png" "$1/themes-$locale.png"
    cp "$d/appearance.png" "$1/appearance-$locale.png"
    cp "$d/activity.png" "$1/activity-$locale.png"
    cp "$d/preview.png" "$1/preview-$locale.png"
    cp "$d/groups.png" "$1/groups-$locale.png"
    cp "$d/overview.png" "$1/overview-$locale.png"
    cp "$d/insight.png" "$1/insight-$locale.png"
    cp "$d/group-usage.png" "$1/group-usage-$locale.png"
    cp "$d/group-narrow.png" "$1/group-narrow-$locale.png"
    cp "$d/allocation.png" "$1/allocation-$locale.png"
    cp "$d/replay.png" "$1/replay-$locale.png"
    cp "$d/drilldown.png" "$1/drilldown-$locale.png"
    cp "$d/weekly.png" "$1/weekly-$locale.png"
    cp "$d/overflow.png" "$1/overflow-$locale.png"
    for vendor in codex grok agy; do
      cp "$d/overview-$vendor.png" "$1/overview-$vendor-$locale.png"
    done
  fi
done
