#!/usr/bin/env bash
# Preview policy, response ordering and native views. Usage: check-preview.sh [image-folder]
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/check-build.sh
. scripts/check-build.sh
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
compile_check scripts/PreviewCheck.swift "$d/PreviewCheck" -D ISLAND_PREVIEW
stage_check "$d"
for locale in ko en; do
  run_check "$d" PREVIEW_SMOKE_CLI="${PREVIEW_SMOKE_CLI:-}" ./PreviewCheck -AppleLanguages "($locale)"
  if [[ -n "${1:-}" ]]; then
    mkdir -p "$1"
    for name in notch notch-316 notch-576 risk-316 risk-576 interruption limited-history focus-choice focus-risk \
      focus-unknown dials claude-week themes appearance activity preview groups overview insight group-usage \
      group-narrow allocation replay drilldown weekly overflow overview-codex overview-grok overview-agy; do
      cp "$d/$name.png" "$1/$name-$locale.png"
    done
  fi
done
