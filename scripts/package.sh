#!/usr/bin/env bash
# Package the regular app built by ./build.sh --release. Never reuse stale assets.
# With SIGN_IDENTITY and NOTARY_PROFILE (scripts/release.sh), accept only our Developer ID
# signature, then notarize and staple the app and the DMG. Without them (PR checks), stay ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

# macOS ships bash 3.2, where a failed [[ ]] does not trip set -e. Always add || fail.
fail() { echo "error: $*" >&2; exit 1; }

version="$(cat VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "VERSION must be X.Y.Z"
name="DashIsland-$version"
app="build-release/DashIsland.app"
plist="$app/Contents/Info.plist"
commit="$(git rev-parse --short HEAD)"
[[ "$(plutil -extract DashIslandCommit raw "$plist")" == "$commit" ]] || {
  echo "Rebuild from a clean checkout at $commit." >&2
  exit 1
}
codesign --verify --deep --strict "$app"
hash="$(codesign -dvvv "$app" 2>&1 | sed -n 's/^CDHash=//p')"
[[ "$hash" =~ ^[0-9a-f]{40}$ ]] || fail "no CDHash in $app"

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

signing=adhoc
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  [[ -n "${SIGN_IDENTITY:-}" ]] || fail "NOTARY_PROFILE needs SIGN_IDENTITY"
  signing=developer-id
fi
notarize() {
  local report="$stage/notary.json" id
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait --timeout 30m \
    --output-format json > "$report" || { cat "$report" >&2; echo "Could not notarize $1" >&2; exit 1; }
  if [[ "$(plutil -extract status raw "$report")" != Accepted ]]; then
    id="$(plutil -extract id raw "$report")"
    xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    echo "Apple rejected $1" >&2
    exit 1
  fi
}
if [[ $signing == developer-id ]]; then
  # A stapled ticket lets the first launch pass offline. Stapling keeps the CDHash.
  ditto -c -k --keepParent "$app" "$stage/notarize.zip"
  notarize "$stage/notarize.zip"
  rm "$stage/notarize.zip"
  xcrun stapler staple -q "$app"
fi

swift scripts/dmg/background.swift "$stage"
tiffutil -cathidpicheck "$stage/background.png" "$stage/background@2x.png" -out "$stage/background.tiff"
python3 -m venv "$stage/tools"
"$stage/tools/bin/python" -m pip install --disable-pip-version-check --quiet \
  --only-binary=:all: --require-hashes -r scripts/dmg/requirements.txt
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$stage/$name.zip"
"$stage/tools/bin/dmgbuild" -s scripts/dmg/settings.py -D app="$app" \
  -D background="$stage/background.tiff" "Dash Island" "$stage/$name.dmg"
if [[ $signing == developer-id ]]; then
  codesign --sign "$SIGN_IDENTITY" --timestamp "$stage/$name.dmg"
  notarize "$stage/$name.dmg"
  xcrun stapler staple -q "$stage/$name.dmg"
fi
(cd "$stage" && shasum -a 256 "$name.zip" "$name.dmg" > SHA256SUMS)
scripts/verify-release.sh "$stage" "$hash" "$signing"

# Match the exact heading, independent of dots in the version and any release date.
awk -v heading="[$version]" '$1 == "##" {emit = ($2 == heading); next} emit {print}' \
  CHANGELOG.md > "$stage/notes.md"
grep -q '[^[:space:]]' "$stage/notes.md" || { echo "Missing changelog for $version" >&2; exit 1; }
sed -e "s|@VERSION@|$version|g" -e "s|@CDHASH@|$hash|g" \
  -e "s|@REPO@|${GITHUB_REPOSITORY:-HC-kang/dash-island}|g" \
  .github/release-install.md >> "$stage/notes.md"
mkdir -p dist
mv "$stage/$name.zip" "$stage/$name.dmg" "$stage/SHA256SUMS" "$stage/notes.md" dist/
echo "Verified $name.zip and $name.dmg at $commit (CDHash=$hash, $signing)"
