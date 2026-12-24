#!/usr/bin/env bash
# Build, sign with Developer ID, notarize and publish the version in VERSION from this Mac.
# The signing key and the notary credential stay in this Mac's keychain, never in CI.
# First merge the VERSION and CHANGELOG.md change, then check out origin/main here.
# Usage: GH_TOKEN="$(gh auth token --user HC-kang)" scripts/release.sh [--dry-run]
# --dry-run signs, notarizes and verifies dist/ from any clean commit, and publishes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."

repo=HC-kang/dash-island
head="$(git rev-parse HEAD)"
version="$(git show "$head:VERSION")"
tag="v$version"
export SIGN_IDENTITY="${SIGN_IDENTITY:-Developer ID Application: Heechan Kang (MVVNA3B434)}"
export NOTARY_PROFILE="${NOTARY_PROFILE:-dash-island-notary}"
fail() { echo "error: $*" >&2; exit 1; }
# Anything unknown must not fall through to a real release.
case "$#:${1:-}" in
  0:) dry=false ;;
  1:--dry-run) dry=true ;;
  *) fail "usage: scripts/release.sh [--dry-run]" ;;
esac

[[ -z "$(git status --porcelain)" ]] || fail "uncommitted changes"
security find-identity -v -p codesigning | grep -F "$SIGN_IDENTITY" >/dev/null || fail "no $SIGN_IDENTITY in the keychain"
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null || fail "cannot use notary profile $NOTARY_PROFILE"
if ! $dry; then
  [[ -n "${GH_TOKEN:-}" ]] || fail "set GH_TOKEN for the account that owns $repo"
  git fetch -q origin main --tags
  [[ "$head" == "$(git rev-parse origin/main)" ]] || fail "HEAD is not origin/main"
  ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null || fail "$tag already exists"
  checks="$(gh run list --repo "$repo" --workflow pr-checks.yml --commit "$head" --json conclusion --jq '.[0].conclusion')"
  [[ "$checks" == success ]] || fail "PR checks have not passed on $head (${checks:-no run})"
fi

# build.sh compiles and copies whatever it finds, so build from a fresh clone of the commit.
# Nothing else in this directory, tracked or not, can reach the release.
out="$PWD/dist"
work="$(mktemp -d)"
cleanup() {
  trap '' HUP INT TERM  # A second Ctrl-C must not stop the cleanup.
  cd /
  # swiftc starts compilers in their own process groups, so signals to ours miss them.
  kill $(lsof -t -a -d cwd "$work/repo" 2>/dev/null) 2>/dev/null || true
  rm -rf "$work"
}
trap cleanup EXIT
# Run one step at a time and let it end before the cleanup, or it recreates $work.
trap 'exit 1' HUP INT TERM
git clone -q --no-hardlinks --no-checkout . "$work/repo"
cd "$work/repo"
git checkout -q --detach "$head"

scripts/run-tests.sh
python3 -B scripts/test-usage-collector.py
./build.sh --release
python3 -B scripts/test-rust-collector.py
scripts/package.sh
mkdir -p "$out"
cp dist/* "$out/"
if $dry; then echo "Dry run: dist/ is ready, nothing published."; exit 0; fi

name="DashIsland-$version"
gh release create "$tag" --repo "$repo" --target "$head" --title "Dash Island $tag" \
  --notes-file dist/notes.md "dist/$name.dmg" "dist/$name.zip" dist/SHA256SUMS
