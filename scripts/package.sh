#!/usr/bin/env bash
# Package the regular app built by ./build.sh --release. Never reuse stale assets.
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(cat VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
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
[[ "$hash" =~ ^[0-9a-f]{40}$ ]]

stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
swift scripts/dmg/background.swift "$stage"
tiffutil -cathidpicheck "$stage/background.png" "$stage/background@2x.png" -out "$stage/background.tiff"
python3 -m venv "$stage/tools"
"$stage/tools/bin/python" -m pip install --disable-pip-version-check --quiet \
  --only-binary=:all: --require-hashes -r scripts/dmg/requirements.txt
ditto -c -k --norsrc --noextattr --noacl --keepParent "$app" "$stage/$name.zip"
"$stage/tools/bin/dmgbuild" -s scripts/dmg/settings.py -D app="$app" \
  -D background="$stage/background.tiff" "Dash Island" "$stage/$name.dmg"
(cd "$stage" && shasum -a 256 "$name.zip" "$name.dmg" > SHA256SUMS)
scripts/verify-release.sh "$stage" "$hash"

# Match the exact heading, independent of dots in the version and any release date.
awk -v heading="[$version]" '$1 == "##" {emit = ($2 == heading); next} emit {print}' \
  CHANGELOG.md > "$stage/notes.md"
grep -q '[^[:space:]]' "$stage/notes.md" || { echo "Missing changelog for $version" >&2; exit 1; }
sed -e "s|@VERSION@|$version|g" -e "s|@CDHASH@|$hash|g" \
  -e "s|@REPO@|${GITHUB_REPOSITORY:-HC-kang/dash-island}|g" \
  .github/release-install.md >> "$stage/notes.md"
mkdir -p dist
mv "$stage/$name.zip" "$stage/$name.dmg" "$stage/SHA256SUMS" "$stage/notes.md" dist/
echo "Verified $name.zip and $name.dmg at $commit (CDHash=$hash)"
