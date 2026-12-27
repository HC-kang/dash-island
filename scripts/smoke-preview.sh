#!/usr/bin/env bash
# Starts only our local preview binary, with a fresh home and no provider settings.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=scripts/bundle-checks.sh
. scripts/bundle-checks.sh
app=build-preview/DashIslandPreview.app
home="$(mktemp -d)"
pid=
cleanup() {
  if [[ -n "$pid" ]]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
  fi
  rm -rf "$home"
}
trap cleanup EXIT
env -i HOME="$home" CFFIXED_USER_HOME="$home" PATH=/usr/bin:/bin \
  "$app/Contents/MacOS/DashIslandPreview" -ApplePersistenceIgnoreState YES &
pid=$!
sleep 4
kill -0 "$pid"
support="$home/Library/Application Support"
preview="$support/DashIslandPreview"
grep -q '\[app\] launch' "$preview/logs/dashisland.log"
[[ ! -e "$support/DashIsland" && ! -e "$preview/tracking" && ! -e "$home/.codex" ]] ||
  fail "the preview wrote outside its own folder"
[[ "$(stat -f %Lp "$preview/status.json")" == 600 ]] || fail "status.json is not owner-only"
python3 - "$preview/status.json" <<'PY'
import json
import sys
with open(sys.argv[1]) as stream:
    assert json.load(stream)["accounts"] == []
PY
echo "Preview stayed up with an isolated empty home and empty status file."
# Let the original app appear later. Only a synthetic status export is created.
mkdir -p "$support/DashIsland"
report="$support/DashIsland/status.json"
python3 - "$report" <<'PY'
import datetime
import json
import sys
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
rows = [dict(id=str(n), vendor=vendor, label=vendor, health="ok", stale=False, lastSuccessAt=now,
             windows=[dict(label="wk", usedPercent=32)]) for n, vendor in enumerate(["claude","codex","grok","agy"])]
with open(sys.argv[1], "w") as stream:
    json.dump(dict(version=1, generatedAt=now, accounts=rows), stream)
PY
before="$(shasum -a 256 "$report")"
for ((attempt=0; attempt<20; attempt++)); do
  if grep -q 'overview rows=4 services=4' "$preview/logs/dashisland.log"; then break; fi
  sleep 1
done
kill -0 "$pid"
grep -q 'overview rows=4 services=4' "$preview/logs/dashisland.log"
[[ "$before" == "$(shasum -a 256 "$report")" ]] || fail "the preview changed the source status file"
echo "Overview loaded all four services without changing the source file."
