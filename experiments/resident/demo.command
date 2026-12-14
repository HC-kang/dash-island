#!/bin/bash
# This is the live app. Never run a second account owner or fall back to fixtures.
set -euo pipefail
cd "$(dirname "$0")"
app="$PWD/out/live/DashIsland.app"
installed="$PWD/../../build/DashIsland.app"
if [[ -f "$installed/Contents/Info.plist" ]] && cmp -s "$installed/Contents/MacOS/DashIsland" "$app/Contents/MacOS/DashIsland"; then
    app="$(cd "$installed" && pwd -P)"
fi
if [[ ! -x "$app/Contents/MacOS/DashIsland" ]]; then
    (cd ../.. && bash build.sh --resident)
fi
codesign --verify --strict "$app"
if pgrep -x DashIsland >/dev/null; then
    if ps -x -o comm= | grep -Fx "$app/Contents/MacOS/DashIsland" >/dev/null; then
        open "$app"
        exit
    fi
    echo '기존 Dash Island가 실행 중입니다. 두 앱이 동시에 계정을 갱신하지 않도록 기존 앱을 종료한 다음 다시 실행해 주세요.'
    exit 1
fi
unset DASHISLAND_DEMO DASHISLAND_DEMO_COUNT
open "$app"
