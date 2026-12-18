#!/usr/bin/env bash
# Verify a built or downloaded release against the checked-out commit.
# Usage: scripts/verify-release.sh <asset-directory> <expected-CDHash>
set -euo pipefail
assets="$(cd "$1" && pwd)"
hash="$2"
cd "$(dirname "$0")/.."
version="$(cat VERSION)"
commit="$(git rev-parse --short HEAD)"
name="DashIsland-$version"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$hash" =~ ^[0-9a-f]{40}$ ]]

# Generate the two expected lines instead of accepting arbitrary paths from the manifest.
(cd "$assets" && shasum -a 256 "$name.zip" "$name.dmg" | cmp - SHA256SUMS)
hdiutil verify -quiet "$assets/$name.dmg"
stage="$(mktemp -d)"
mount="$stage/disk"
pid=
mounted=false
cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  if $mounted; then
    hdiutil detach -quiet "$mount" || { echo "Could not detach $mount" >&2; exit 1; }
  fi
  rm -rf "$stage"
}
trap cleanup EXIT
mkdir "$mount" "$stage/zip" "$stage/Applications" "$stage/home"
ditto -x -k "$assets/$name.zip" "$stage/zip"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mount" "$assets/$name.dmg"
mounted=true
[[ "$(readlink "$mount/Applications")" == /Applications ]]
for resource in .DS_Store .background.tiff .VolumeIcon.icns; do
  [[ -s "$mount/$resource" ]] || { echo "Missing DMG resource $resource" >&2; exit 1; }
done

installed="$stage/Applications/DashIsland.app"
ditto "$mount/DashIsland.app" "$installed"
for app in "$stage/zip/DashIsland.app" "$mount/DashIsland.app" "$installed"; do
  [[ -d "$app" && ! -L "$app" ]]
  codesign --verify --deep --strict "$app"
  signature="$(codesign -dvvv "$app" 2>&1)"
  for field in "CDHash=$hash" "Identifier=dev.dashisland.DashIsland" "Signature=adhoc"; do
    printf '%s\n' "$signature" | grep -Fxq "$field" || { echo "Missing $field in $app" >&2; exit 1; }
  done
  plist="$app/Contents/Info.plist"
  [[ "$(plutil -extract CFBundleIdentifier raw "$plist")" == dev.dashisland.DashIsland ]]
  [[ "$(plutil -extract CFBundleExecutable raw "$plist")" == DashIsland ]]
  [[ "$(plutil -extract CFBundleShortVersionString raw "$plist")" == "$version" ]]
  [[ "$(plutil -extract CFBundleVersion raw "$plist")" == "$version" ]]
  [[ "$(plutil -extract DashIslandCommit raw "$plist")" == "$commit" ]]
  [[ "$(plutil -extract LSMinimumSystemVersion raw "$plist")" == 13.0 ]]
  for binary in MacOS/DashIsland Helpers/dash-island-collector; do
    file="$app/Contents/$binary"
    [[ -x "$file" && "$(lipo -archs "$file")" == arm64 ]]
    if LC_ALL=C grep -aFq "$HOME/" "$file"; then
      echo "Build machine home directory embedded in $binary" >&2
      exit 1
    fi
    codesign --verify --strict "$file"
  done
  for file in AppIcon.icns LICENSE THIRD_PARTY_NOTICES.md Collector-Licenses.txt usage-prices.json \
    {ko,en}.lproj/Localizable.strings VendorLogos/{claude,openai,grok,agy}.png \
    account-cli.py connect-usage.py usage-collector.py collector-runtime.py; do
    [[ -s "$app/Contents/Resources/$file" ]] || { echo "Missing $file" >&2; exit 1; }
  done
done
hdiutil detach -quiet "$mount"
mounted=false

# Start the installed copy after ejecting. No provider logins or live collector setup.
home="$stage/home"
env -i HOME="$home" CFFIXED_USER_HOME="$home" PATH=/usr/bin:/bin \
  "$installed/Contents/MacOS/DashIsland" -ApplePersistenceIgnoreState YES &
pid=$!
support="$home/Library/Application Support/DashIsland"
for ((attempt=0; attempt<15; attempt++)); do
  sleep 1
  kill -0 "$pid"
  if [[ $attempt -ge 2 && -s "$support/status.json" ]]; then break; fi
done
grep -Fq "[app] launch version=$version commit=$commit " "$support/logs/dashisland.log"
[[ "$(stat -f %Lp "$support/status.json")" == 600 && ! -e "$support/tracking/collector-token" ]]
python3 -c 'import json, sys
with open(sys.argv[1]) as report:
    if json.load(report)["accounts"] != []:
        raise SystemExit("Unexpected accounts in isolated launch")' "$support/status.json"
echo "Verified SHA-256, signatures, DMG layout, isolated installation and launch ($version, $commit)."
