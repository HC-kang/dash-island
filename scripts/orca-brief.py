#!/usr/bin/env python3
"""Read-only local preflight. Never serialize Orca records or provider errors."""
import argparse
import datetime
import json
import math
import os
import shutil
import subprocess
import time

PROVIDERS = {"claude": "Claude", "codex": "Codex", "grok": "Grok", "antigravity": "Antigravity"}
WINDOWS = {"session": "세션", "weekly": "주간", "monthly": "월간", "fableWeekly": "Fable 주간"}
REASONS = {"unavailable": "한도를 조회할 수 없습니다.", "stale": "조회한 지 5분이 지났거나 시각이 정확하지 않습니다.",
           "unknown": "한도 수치가 없습니다.", "mismatch": "선택 계정과 조회 계정이 다릅니다."}


def record(value):
    return value if isinstance(value, dict) else {}


def number(value):
    return type(value) in (int, float) and 0 <= value < 10**14 and math.isfinite(value)


def inspect(data, name, now, minutes):
    info = record(record(data.get("rateLimits")).get(name))
    if info.get("provider") != name or info.get("status") != "ok" or info.get("error"):
        return {"state": "unavailable"}
    at = info.get("updatedAt")
    if not number(at) or not 0 <= now-at <= 300_000:
        return {"state": "stale"}
    selected = record(record(data.get(name)).get("activeAccountIdsByRuntime")).get("host")
    reading = record(record(info.get("usageMetadata")).get("readingAccount"))
    matched = False
    if isinstance(selected, str) and selected and reading.get("accountId"):
        if reading.get("runtime") != "host" or selected != reading["accountId"]:
            return {"state": "mismatch"}
        matched = name in ("claude", "codex")
    end = now + minutes * 60_000
    windows = {}
    for key in WINDOWS:
        window = record(info.get(key))
        used = window.get("usedPercent")
        reset = window.get("resetsAt")
        if not number(used) or used > 100:
            continue
        if not number(reset) or reset <= now:
            windows[key] = {"state": "check"}
            continue
        state = "limit" if used >= 100 else "reset" if reset <= end else "observed"
        windows[key] = {"state": state, "used": used, "reset": reset}
    if not windows:
        return {"state": "unknown"}
    return {"state": "matched" if matched else "provider", "ageSeconds": int((now-at)/1000), "windows": windows}


def query(*args):
    exe = os.environ.get("ORCA_CLI_COMMAND") or shutil.which("orca") or "/usr/local/bin/orca"
    try:
        raw = subprocess.run([exe, *args, "--json"], check=True, timeout=8, stdin=subprocess.DEVNULL,
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
        return record(record(json.loads(raw)).get("result"))
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def activity(result):
    agents = result.get("agents")
    if not isinstance(agents, list) or result.get("truncated") is not False:
        return None
    counts = {"working": {}, "attention": {}}
    for agent in agents:
        item = record(agent)
        provider = item.get("agent")
        if not isinstance(provider, str) or provider not in PROVIDERS:
            continue
        state = item.get("state")
        if state not in ("working", "blocked", "waiting"):
            continue
        group = counts["working" if state == "working" else "attention"]
        group[provider] = group.get(provider, 0) + 1
    return counts


def render(report):
    print(f"Orca  /  다음 {report['minutes']}분 동안의 한도 점검")
    print("선택 계정은 새 작업 기준입니다. 초기화 시각만으로 작업 완주 여부를 알 수 없습니다.")
    for name, data in report["providers"].items():
        print("\n" + PROVIDERS[name], end="   ")
        if data["state"] in REASONS:
            print(REASONS[data["state"]])
            continue
        scope = "선택 계정 일치" if data["state"] == "matched" else "서비스 기준, 계정 미확인"
        print(f"{scope}   {data['ageSeconds']}초 전 조회")
        for key, w in data["windows"].items():
            if w["state"] == "check":
                print("  ", WINDOWS[key], "초기화 시각을 다시 확인하세요.")
                continue
            when = datetime.datetime.fromtimestamp(w["reset"]/1000).strftime("%m/%d %H:%M")
            note = {"limit": "한도 도달", "reset": "작업 중 초기화 예정", "observed": ""}[w["state"]]
            print(f"   {WINDOWS[key]}   {w['used']:g}% 사용   {when} 초기화   {note}".rstrip())
    if "activity" in report:
        counts = report["activity"]
        if counts is None:
            print("\n작업 목록이 불완전해 집계를 생략했습니다.")
        else:
            print("\nOrca 로컬 작업   계정 구분 없이 서비스별로 집계합니다.")
            for key, label in [("attention", "응답 대기"), ("working", "실행 중")]:
                summary = "   ".join(f"{PROVIDERS[p]} {n}개" for p, n in counts[key].items())
                print("  ", label, "  ", summary or "집계된 작업이 없습니다.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--minutes", type=int, choices=[20, 90, 180], default=90)
    parser.add_argument("--agents", action="store_true", help="Include local counts by provider")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    data = query("account", "list")
    counts = activity(query("agent", "list", "--environment", "local")) if args.agents else None
    now = int(time.time()*1000)
    report = {"minutes": args.minutes, "providers": {p: inspect(data, p, now, args.minutes) for p in PROVIDERS}}
    if args.agents:
        report["activity"] = counts
    if args.json:
        print(json.dumps(report))
    else:
        render(report)
    return 0 if record(data.get("rateLimits")) else 1


if __name__ == "__main__":
    raise SystemExit(main())
