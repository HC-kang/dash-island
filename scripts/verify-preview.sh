#!/usr/bin/env bash
# Offline bundle checks. Never installs, launches, signs, or submits an app.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/bundle-checks.sh
. scripts/bundle-checks.sh
app="${1:-build-preview/DashIslandPreview.app}"
res="$app/Contents/Resources"
plutil -lint "$app/Contents/Info.plist" "$res"/{ko,en}.lproj/Localizable.strings
expect_plist "$app" CFBundleIdentifier dev.dashisland.Preview
expect_plist "$app" CFBundleExecutable DashIslandPreview
expect_arm64 "$app/Contents/MacOS/DashIslandPreview"
[[ -z "$(find "$res" -name '*.py' -print -quit)" ]] || fail "the preview must not carry collector scripts"
codesign --verify --deep --strict --verbose=2 "$app"
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
ditto "$app" "$d/Test.app"
echo 'changed' >> "$d/Test.app/Contents/Resources/THIRD_PARTY_NOTICES.md"
if codesign --verify --deep --strict "$d/Test.app" 2>/dev/null; then
  fail "Verification accepted a modified resource"
fi
echo "Local bundle verified. Modified copy rejected."
if [[ "${2:-}" == --distribution ]]; then
  # A valid local ad-hoc signature alone is insufficient for release.
  codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and identifier "dev.dashisland.Preview"' "$app"
  xcrun stapler validate "$app"
  spctl --assess --type execute "$app"
fi
