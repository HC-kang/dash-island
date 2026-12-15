# Dash Island

**[English](#english)** · **[한국어](#한국어)**

macOS notch / menu-bar island for **multi-vendor, multi-account** AI usage limits.

macOS 노치·메뉴바 아일랜드 — **여러 벤더·여러 계정** AI 사용량 한도를 한눈에.

| | |
|--|--|
| Vendors / 벤더 | **Claude** · **Codex** · **Grok** · **Antigravity** |
| Accounts / 계정 | Up to **20** stored, **5** visible at once (scroll for more) |
| Store / 스토어 | **Not** on the Mac App Store — build from source (GitHub) |
| Sign / 서명 | Ad-hoc (`codesign -s -`) |

**Principles / 원칙:** simplicity → practicality → elegance.

---

<a id="english"></a>

## English

### Dashboard and forecasts

Build with `bash build.sh --dashboard` and open `build-dashboard/DashIslandDashboard.app`. When Dash Island is running, the launcher opens its dashboard and exits. Press ⌘R to refresh limits for the filtered accounts, subject to provider cooldowns. When Dash Island is closed, the standalone dashboard reads saved usage and history without starting provider sessions.

**Account** reads Claude, Codex, Grok and Antigravity quotas from the running Dash Island app’s local status report every 15 seconds. When the main app has no accounts yet, choose a service in the dashboard or use **Add an account** in the notch. Manage existing connections in the notch. **More** → **Try example** works offline. Pick a limit. Dash Island estimates usage from recent local readings and marks the forecast with a dashed line. The chart never sends requests or switches accounts. Select a widget, then **Dashboard** to open that account. The notch settings control, dashboard gear and ⌘, all open the same window. Display preferences apply immediately. Account groups and reset passes share a draft until you save or discard it.

Click the grid icon on the expanded notch to open the dashboard. Right-click the icon to switch groups. Choose **Task allocation** at the top of the dashboard. Pick 20, 90 or 180 minutes. The plan separates folders, suggests one account per service and keeps Claude general work and Fable on distinct verified logins. When both need the same login, choose which task gets it. Uncheck busy accounts to try another allocation. A quota-only row has too little history to count as a suggestion. A reset during the task requires a new check. The terminal button copies a command for a suggested account. Select the model in the terminal. Copy again if you change the login before running the command.

Open **Orca** in the dashboard to check a new Claude or Codex task. The optional [Orca status item](docs/notes/orca-preflight.md) checks new terminal launches for a 90 minute task. For verified active Claude and Codex accounts with sustained usage growth, the app can warn up to 45 minutes before projected depletion. Within 20 minutes it checks for an eligible backup. It cannot identify a running session’s account or switch accounts. The plugin runs as a separate Node.js process with your user permissions.

In **Task allocation**, expand **Work replay** before starting a 20, 90 or 180 minute task. Each account replays its largest measured increase for each relevant limit in the last seven days. The tightest margin wins. The time shown is the actual observed span, which can be up to 15 minutes shorter. Orca shows this scenario separately from its recent pace forecast. A replay cannot guarantee completion or switch accounts. Older readings assume unchanged limits. Only readings with recorded plan information can inform the equal-allowance subscription comparison.

In **Group usage**, **Recent sessions** shows Claude and Codex calls matched to local Orca sessions in the last 15 minutes. Switch between tokens and API estimates to see which tasks grew fastest. When usage surges, the row shows whether call count or usage per call grew by a larger factor. **Find in Orca** asks Orca to show the matching open local terminal. It sends no input and cannot reopen closed terminals or chat tabs.

Expand **Projects and sessions** for the whole period or select a bar and expand **Projects in selected interval**. **Export project CSV** includes folder names, token counts and known API estimates in USD. It omits account names, full paths and session IDs. Unmatched usage has a separate row. See [matching rules and limits](docs/notes/reset-and-session-usage.md).

In **Projects and sessions**, expand **Repeated large inputs** to compare complete quarter-hours for the same login, session and model. Select a row for cache reads, tokens and API estimates per call. **Save comparisons** exports matched windows, including increases and cases without a follow-up. Adjacent comparisons can share a window. Never total these rows as savings. **Review before renewal** uses recorded weekly resets and checks for pressure on other limits.

Select a **Token spike** or **API estimate spike** to inspect the model and interval. The baseline is the median of the preceding 5 to 12 active intervals for that account and model. A spike must reach twice the median and exceed it by at least 4.5 median absolute deviations and either 100,000 tokens or USD 1. Missing prices exclude that interval from cost comparisons. The largest excess in the selected range is shown.

In **Group usage** or **Account activity**, click a bar or **Inspect peak** to pin an interval. The interval opens the model breakdown. For the entire group, expand **By account and model** or **By service**. Expand a model for input, output, cache reads and cache writes. The largest increase compares the same model and account across two adjacent intervals with captured activity. Yellow dots flag missing prices. CSV exports include the visible scope and all its models, including collapsed rows. They contain account labels and API-equivalent estimates in USD, not invoices. Select **Full period** to resume live activity updates.

Drag a gauge to a group or use **More** → **Organize accounts** to move several at once. Pick a period or model on the dashboard to see the next resets and track expiring passes. Group usage is weighted by reported limits or published Claude session ratios for unambiguous tiers. The optional Codex Reset alert reads the public tracker every 15 minutes. It never changes individual quotas.


### Requirements

| | |
|--|--|
| Mac | **Apple Silicon** (arm64) |
| OS | macOS **13** Ventura or later |
| Build tools | Xcode Command Line Tools (`swiftc`, `codesign`), Rust and Cargo |

```bash
xcode-select --install   # if swiftc is missing
```

Optional CLIs (only needed when **adding** accounts from the app):

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`)
- [OpenAI Codex](https://github.com/openai/codex) (`codex`)
- [Grok](https://grok.com) CLI (`grok`)

### Build from source

```bash
git clone https://github.com/HC-kang/dash-island.git
cd dash-island
./build.sh
open build/DashIsland.app
```

Produces `build/DashIsland.app`:

- Bundle id: `dev.dashisland.DashIsland`
- Menu-bar agent (`LSUIElement` — no Dock icon)
- Ad-hoc signature for local / GitHub use

#### First open on another Mac

Gatekeeper may block ad-hoc apps:

1. **System Settings → Privacy & Security** → Open Anyway, or  
2. Right-click → **Open**, or  

```bash
xattr -dr com.apple.quarantine build/DashIsland.app
open build/DashIsland.app
```

#### Install (optional)

```bash
cp -R build/DashIsland.app /Applications/
# or ~/Applications/
```

Open **Settings → General** to change **Launch at Login**.

### How to use

1. Hover the island (or the top-center bar on non-notch displays) to expand.
2. **+** / chevron → add Claude, Codex, or Grok.  
   Credentials are stored under a **managed** folder (not your default CLI home):

   ```text
   ~/Library/Application Support/DashIsland/
     accounts.json
     accounts/<uuid>/     # per-account tokens (files only)
   ```

3. **Rings** = quota used or remaining (prefs). **Red needle** = burn pace vs even “cruise”.
4. Gear in the notch ear → display mode, rim accent, target display, launch at login.

Click an account for a persistent detail panel: quota/reset times, Today / 7 days / 30 days, and model-level tokens with expandable input/output/cache totals. Claude, Codex, Grok, and Antigravity read local records. Details show only the clicked account, with no source selector. Codex/Claude totals use completed-call telemetry filtered by provider account ID. Shared historical logs are never assigned to the currently logged-in account. Grok/Antigravity use a dedicated account CLI home. Codex and Claude also show available limit resets (the hover card and the detail panel). **Use** in the detail panel spends one after a confirmation; a spent reset cannot be undone, and a retry after a timeout reuses the same request so it cannot spend twice. Cost figures are API equivalents, not subscription charges; Grok uses recorded API values where available, and missing prices remain unpriced. Usage metadata is retained under `usage-history/` in the app's Application Support folder for 400 days, even if source logs disappear; the collector database uses the same 400-day window. Click the same account again to close its detail panel; click another account to switch. Escape and clicks outside the app also close it. The island's hover margin extends only 20pt below its visible body.

To connect account tracking for both ordinary CLI sessions and Orca sessions, run `python3 scripts/connect-usage.py` (Python 3.11+). It preserves settings, backs up changed files, configures local OTLP/JSON export for Codex/Claude, and installs a login-time collector on `127.0.0.1:43190`. Reopen existing CLI/Orca agent sessions once; already-running processes cannot inherit new startup settings. The collector keeps account identity hashes, model/token/cost metadata, event IDs and hashed Claude session UUIDs in `tracking/account-usage.sqlite`. It does not save prompts, tool outputs or credentials. The app need not remain open. Run the connector again after adding a new custom CLI home. The app replaces an older installed collector by itself (`tracking/collector-status.json` shows the running version). The LaunchAgent needs the Python interpreter used for setup. The bundled launcher replaces its process with the Rust helper. Python stays available for fallback. The status file records the active engine. If the interpreter is removed, run the connector again. Rows older than 400 days are deleted. If a running Claude process has its login changed externally, its reported account identity can stay stale. Reopen it after selecting the account, or launch it with the dedicated `account-cli` command below; historical records cannot prove which account was billed.

For an explicitly selected account in either a normal terminal or an Orca terminal, run `"$HOME/Library/Application Support/DashIsland/tracking/account-cli" <account-id-prefix> [CLI arguments]`. Running it without arguments lists accounts; Grok/Antigravity empty states also provide “Copy command for this account”. This selects the account's CLI home and removes competing API-key and provider-routing variables (`ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL`, `CLAUDE_CODE_USE_BEDROCK`/`VERTEX`/`FOUNDRY`). Other variables, proxies, and files outside that home stay shared. Antigravity reads its login only from `$HOME`, so the whole `agy` session runs with the account folder as `HOME`: git keeps your global config through `GIT_CONFIG_GLOBAL`, but other tools the agent runs do not find their `~` settings. Plain Grok/Antigravity launches outside that home are not attributed to the selected account.

A CLI launched through `account-cli` and the app share the account folder, and both can rotate its refresh token. The app takes an advisory lock (`.dash-refresh.lock` in the folder) and reads the credential file again before each Codex, Grok or Claude token refresh. If the refresh token in the file is newer than the one the app last read, the app uses that file and does not refresh. `account-cli` takes no lock, because the vendor CLIs do not know it. The app yields to the newer file instead.

To undo the connection, run `python3 scripts/connect-usage.py --disconnect`. It removes only the settings it added: a value that existed before connecting comes back, and later edits stay. It also stops and removes the LaunchAgent and deletes the collector token. Captured usage and config backups stay in `tracking/`.

The connector writes the local collector token into each CLI config file (`config.toml`, `settings.json`) and sets those files to mode 0600. The token only allows writes to the loopback collector, but do not commit these files to a dotfiles repository. A symlinked config file is written through its link.

Codex/Claude account figures include captured calls only: a process started before telemetry was configured also omits its **new** calls until reopened. Previously collected shared transcript archives remain on disk, but are not shown in account details. This does not retroactively prove which account paid for a shared call.

Standard builds include the Rust helper. To build without Cargo, run `DASHISLAND_PYTHON_ONLY=1 ./build.sh`. Source-only setup can run Python until the native helper is installed. To switch an existing connection without editing CLI settings, run these commands at the repository root.

```bash
cargo build --release --locked --manifest-path collector/Cargo.toml
python3 scripts/collector-runtime.py rust
```

Run `python3 scripts/collector-runtime.py python` to restore Python. Switching briefly restarts the receiver and checks its local health endpoint. A failed check triggers rollback. Neither command reconnects a provider.

Run `python3 scripts/test-usage-collector.py` and, after compiling the helper, `python3 -B scripts/test-rust-collector.py` to check both engines. Config backups are stored under `tracking/config-backups/`.


#### Claude authentication (important)

| Method | Works for usage meter? |
|--------|------------------------|
| Browser OAuth: `claude auth login --claudeai` (with managed `CLAUDE_CONFIG_DIR`) | **Yes** — needs `user:profile` for `/api/oauth/usage` |
| `claude setup-token` (long-lived, model-only) | **No** — Anthropic returns 403 missing scope |

If access expires, the app prefers a long **token quiet** period (last-good rings stay) over hammering OAuth refresh (which often returns **429**). Use **Reauthenticate** (browser login) for that account — not setup-token. Each Claude account stores credentials in its own managed folder. Claude CLI on macOS writes login tokens to Keychain only; Dash copies that item into the folder once after Add/Reauth, then polls the file.

Codex and Grok use their own managed OAuth/session refresh where supported.

### Demo mode (no real accounts)

```bash
DASHISLAND_DEMO=1 open build/DashIsland.app
DASHISLAND_DEMO=1 DASHISLAND_DEMO_COUNT=5 open build/DashIsland.app
```

`DASHISLAND_DEMO_COUNT` ∈ `1` | `3` | `5` (default `3`).

### Privacy and network

Dash Island has no telemetry and no server of its own. It talks only to:

| What | Hosts |
|--|--|
| Usage readings (your own accounts) | `api.anthropic.com`, `chatgpt.com`, `cli-chat-proxy.grok.com`, `cloudcode-pa.googleapis.com` |
| Token refresh for managed accounts | `console.anthropic.com`, `platform.claude.com`, `auth.openai.com`, `auth.x.ai`, `oauth2.googleapis.com` |
| Vendor status pages | `status.claude.com`, `status.openai.com`, `status.x.ai` |
| Model price catalog (API-equivalent cost), cached daily | `ericjypark.github.io` (codex-island's public catalog; the bundled copy is used offline) |
| USD→KRW rate, only while KRW display is selected, cached daily | `open.er-api.com` |
| Local usage collector (optional) | `127.0.0.1:43190` only |

Credentials stay in `~/Library/Application Support/DashIsland/accounts/` (folders 0700, files 0600). Logs and `status.json` never contain tokens or response bodies.

### Logs

- File: `~/Library/Application Support/DashIsland/logs/dashisland.log` (2 MB × 3 rotation). Also mirrored to the unified log (`log show --predicate 'subsystem == "dev.dashisland.DashIsland"'`).
- Level: `defaults write dev.dashisland.DashIsland DashIsland.logLevel debug` (or `DASHISLAND_LOG=debug` in the env). Values: `debug info warn error`. Default `info`. Restart the app to apply.
- Tail: `scripts/logs.sh`, follow: `scripts/logs.sh -f`, filter: `scripts/logs.sh -f fetch`.
- The log never contains tokens or response bodies.

### Status file

`~/Library/Application Support/DashIsland/status.json` mirrors what the island shows, for scripts (sketchybar, tmux, Raycast). It is rewritten after each update, owner-only (0600), and holds only account id (8 chars), label, vendor, health, window percents, reset times, and freshness. No tokens.

### Tests

With the app running, use `python3 scripts/measure-resources.py --seconds 60` to measure CPU and combined physical footprint once per second. Short spikes can fall between samples. Compare the same account filters and time range.

To compare repeated opens and closes, run `bash scripts/check-memory-cycles.sh 100 > cycles.csv`. One process checks the work timeline for a first-draw memory spike of 100 MiB or more. Two other isolated processes render the dashboard with alternating account and group charts and the notch with 20 sample accounts. Each records physical memory after opening, after closing and three seconds after the last close. The peak column covers the process lifetime. This accelerated check does not measure background polling.

```bash
./scripts/run-tests.sh
# Native rendering + drag regression (briefly opens an isolated fake-widget window).
bash scripts/check-widget-render.sh
```

### Version

Single line in [`VERSION`](VERSION) (`X.Y.Z`). Injected into `Info.plist` by `build.sh`.

### What this repo is *not* (yet)

| | |
|--|--|
| Mac App Store | No |
| Developer ID / notarization | No (ad-hoc only) |
| Sparkle auto-update | Plan only: `docs/notes/SPARKLE-HOMEBREW-PLAN.md` |
| Homebrew cask | Not public yet |

**v0 distribution:** clone → `./build.sh` → `open`.

Optional later: GitHub Release zips → notarized Developer ID → Sparkle → Homebrew.

### Design

- Spec: [`docs/superpowers/specs/2026-07-19-multi-vendor-usage-island-design.md`](docs/superpowers/specs/2026-07-19-multi-vendor-usage-island-design.md)
- Polling: ~15m background; lazy refresh on expand; long quiet after vendor **429**

### License

MIT — see [LICENSE](LICENSE). Third-party code and marks: [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

<a id="한국어"></a>

## 한국어

### 대시보드와 사용량 예측

`bash build.sh --dashboard`로 빌드한 `build-dashboard/DashIslandDashboard.app`을 연다. Dash Island가 실행 중이면 실행기가 기존 앱의 대시보드를 열고 종료한다. ⌘R을 누르면 필터에 맞는 계정 중 서비스별 대기 시간이 지난 계정의 한도를 다시 조회한다. Dash Island가 꺼져 있으면 대시보드는 서비스에 로그인하지 않고 저장된 사용량과 추이를 보여 준다.

**계정**은 기본 앱이 저장한 Claude, Codex, Grok, Antigravity 사용량을 15초마다 읽는다. 기본 앱에 계정이 없으면 대시보드에서 서비스를 고르거나 노치에서 **계정 추가**를 누른다. 기존 연결은 노치에서 관리한다. **더 보기**의 **예시 보기**는 로그인 없이 사용할 수 있다. 한도를 선택하면 최근 기록에서 사용 속도를 구하고 20분, 90분, 180분 뒤의 사용량을 예측한다. 그래프는 서비스에 요청을 보내거나 계정을 바꾸지 않는다.

노치에서 위젯을 누른 뒤 **대시보드**를 누르면 선택한 계정의 사용량을 볼 수 있다. 노치 왼쪽의 설정 버튼, 대시보드의 톱니바퀴, 단축키 ⌘,로 같은 창에서 설정을 연다. 표시 설정은 바꾸는 즉시 적용된다. **계정과 그룹**, **초기화권**에서 바꾼 내용은 한 번에 저장하거나 취소할 수 있다.

펼친 노치에서 격자 아이콘을 누르면 대시보드가 열린다. 아이콘을 우클릭하면 그룹을 바꿀 수 있다. 대시보드 상단에서 **작업 배치**를 선택한다. 20분, 90분, 180분 중 하나를 고르면 그룹마다 서비스별로 계정을 하나씩 제안한다. Claude 일반 작업과 Fable 작업을 동시에 배치하려면 서로 다른 로그인을 확인해야 한다. 한 계정만 쓸 수 있으면 우선할 작업을 고른다. 사용 중인 계정의 체크를 풀면 다시 배치한다. 사용 기록이 부족한 계정은 추천 수에 포함하지 않는다. 작업 중 한도가 초기화되면 다시 확인한다. 추천 계정의 터미널 아이콘을 누르면 실행 명령을 복사한다. 모델은 터미널에서 고른다. 실행 전에 다시 로그인했다면 명령도 다시 복사한다.

대시보드에서 **Orca**를 열면 새 Claude 또는 Codex 작업에 쓸 계정을 점검할 수 있다. [Orca 상태 표시줄 플러그인](docs/notes/orca-preflight.md)을 설치하면 새 터미널 에이전트를 시작할 때 90분 작업을 기준으로 점검한다. 앱은 이 Mac에서 사용 중인 Claude, Codex 계정의 사용률이 연속으로 오르면 예상 소진 시각보다 최대 45분 먼저 경고한다. 소진까지 20분 이내로 남으면 대체 계정을 확인한다. 실행 중인 세션의 계정은 특정할 수 없다. 계정을 자동으로 바꾸지 않는다. 플러그인은 사용자 권한으로 별도 Node.js 프로세스를 실행한다.

**작업 배치**에서 시간을 고르고 아래의 **작업 리허설**을 펼친다. 앱은 계정별로 최근 7일 동안 각 한도에서 사용률이 가장 많이 늘어난 구간을 찾는다. 같은 양을 다시 쓴다고 가정하고 여유가 가장 적은 한도를 표시한다. 실제 관측 구간은 선택한 시간보다 최대 15분 짧을 수 있다. Orca에서는 최근 속도로 예측한 결과와 리허설 결과를 따로 보여 준다. 리허설은 작업 완료를 보장하지 않는다. 과거에 등급 기록이 없으면 당시와 한도가 같다고 가정한다. 구독 수를 비교할 때는 등급 기록이 없는 구간을 제외한다.

**그룹 사용량**의 **최근 작업**에는 지난 15분 동안 로컬 Orca 세션과 연결한 Claude, Codex 호출이 나온다. 로그인 후 30분이 지나고 두 구간에 각각 3회 이상 호출 기록이 있으면 앱이 급증 여부를 판단한다. 급증한 작업에는 직전 15분과 비교해 호출 횟수와 호출당 사용량 중 증가한 배수가 더 큰 쪽을 표시한다. **Orca에서 찾기**를 누르면 앱이 작업과 일치하는 로컬 터미널을 찾아 Orca에 표시를 요청한다. 앱은 터미널에 명령을 입력하지 않는다. 닫힌 터미널과 채팅 탭은 열 수 없다.

전체 기간을 보려면 **프로젝트와 세션**을 펼친다. 특정 시간대만 보려면 막대를 누른 뒤 **이 구간의 프로젝트와 세션**을 펼친다. **프로젝트 CSV 저장**을 누르면 파일에 작업 폴더명, 토큰 수, 단가를 확인한 호출의 미국 달러 기준 API 환산액이 들어간다. 앱은 계정 표시명, 전체 경로, 세션 ID를 제외한다. 앱은 프로젝트를 확인하지 못한 사용량을 별도 행에 표시한다. [연결 기준과 제한 사항](docs/notes/reset-and-session-usage.md)을 참고한다.

**프로젝트와 세션**에서 **반복된 대용량 입력**을 펼친다. 앱은 계정, 세션, 모델이 같은 호출만 묶는다. 매시 0분, 15분, 30분, 45분에 시작하는 구간 중 15분이 온전히 지난 구간만 비교한다. 구간을 누르면 캐시 읽기, 호출당 토큰, 호출당 API 환산액을 볼 수 있다. **비교 내역 CSV 저장**을 누르면 사용량이 늘었거나 비교할 다음 구간이 없는 사례도 파일에 담긴다. 연속된 비교에서 같은 구간을 두 번 쓸 수 있으므로 각 행을 합산하면 안 된다. API 환산액의 변화만으로 실제 요금 절감액을 알 수 없다.

**구독 갱신 전 점검**은 같은 요금제와 한도에서 2주 이상 연속으로 주간 사용률이 30% 미만이고 이번 주도 30% 미만인 계정을 찾는다. 최근 3주 안에 한 가지 한도라도 사용률이 80% 이상이면 후보에서 제외한다. 앱은 구독을 변경하지 않는다.

**토큰 급증**이나 **API 환산액 급증**을 누르면 급증한 구간과 모델이 열린다. 기준은 같은 계정에서 같은 모델을 쓴 직전 5-12개 구간의 중앙값이다. 사용량이 기준의 2배 이상이고 증가폭이 중앙값 절대 편차의 4.5배 이상일 때만 비교한다. 증가폭이 10만 토큰 이상이거나 금액 보기에서 1달러 이상인 구간 중 증가폭이 가장 큰 구간을 표시한다. 단가가 빠진 구간은 금액 비교에서 제외한다.

**그룹 사용량**이나 **계정 사용량**에서 막대를 누르거나 **최대 구간 보기**를 선택한다. 구간을 선택하면 모델별 내역이 열린다. 그룹의 전체 기간 내역은 **계정별 모델 사용량**이나 **서비스별 사용량**을 펼쳐 본다. 모델을 펼치면 입력, 출력, 캐시 읽기, 캐시 쓰기 토큰 수를 볼 수 있다. 앱은 직전 구간과 선택한 구간에 모두 기록이 있는 계정과 모델을 비교해 증가폭이 가장 큰 조합을 표시한다. 노란 점은 단가를 확인할 수 없는 기록이 있는 구간을 나타낸다. **전체 기간**을 누르면 사용량 그래프가 다시 자동으로 갱신된다.

저장 버튼을 누르면 현재 필터와 기간에 속하는 모든 모델의 내역을 CSV로 저장한다. 접힌 행도 포함한다. 파일에는 계정 표시명과 미국 달러 기준 API 환산 추정액이 들어간다. 실제 구독 청구액과 다를 수 있다.

대시보드에서 계정을 그룹으로 끌어 옮긴다. **더 보기**의 **계정 정리**에서 여러 계정을 한 번에 옮길 수 있다. 기간이나 모델을 고르면 계정별 초기화 순서와 초기화권 만료일을 볼 수 있다. 그룹 사용률은 서비스가 알려 준 한도 크기나 Claude가 공개한 5시간 한도 비율로 계산한다. **Codex Reset** 알림을 켜면 15분마다 공개 사이트를 조회한다. [검증 방법과 제한 사항](docs/notes/work-planner-preview.md)을 참고한다.


### 요구 사항

| | |
|--|--|
| Mac | **Apple Silicon** (arm64) |
| OS | macOS **13** Ventura 이상 |
| 빌드 도구 | Xcode Command Line Tools (`swiftc`, `codesign`), Rust, Cargo |

```bash
xcode-select --install   # swiftc 없을 때
```

계정 **추가** 시에만 선택적으로 필요:

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) (`claude`)
- [OpenAI Codex](https://github.com/openai/codex) (`codex`)
- [Grok](https://grok.com) CLI (`grok`)

### 소스에서 빌드

```bash
git clone https://github.com/HC-kang/dash-island.git
cd dash-island
./build.sh
open build/DashIsland.app
```

결과물: `build/DashIsland.app`

- 번들 ID: `dev.dashisland.DashIsland`
- 메뉴바 에이전트 (`LSUIElement` — Dock 아이콘 없음)
- 로컬/GitHub용 **ad-hoc** 서명

#### 다른 Mac에서 처음 열 때

Gatekeeper가 ad-hoc 앱을 막을 수 있습니다.

1. **시스템 설정 → 개인정보 보호 및 보안** → 확인 후 열기, 또는  
2. 우클릭 → **열기**, 또는  

```bash
xattr -dr com.apple.quarantine build/DashIsland.app
open build/DashIsland.app
```

#### 설치 (선택)

```bash
cp -R build/DashIsland.app /Applications/
# 또는 ~/Applications/
```

**설정 → 일반**에서 **로그인 시 실행**을 켤 수 있습니다.

### 사용 방법

1. 아일랜드(또는 노치 없는 디스플레이의 상단 중앙 바)에 호버하면 확장됩니다.
2. **+** / chevron으로 Claude · Codex · Grok 계정을 추가합니다.  
   자격 증명은 **앱 전용 managed 폴더**에 저장됩니다 (기본 CLI 홈이 아님).

   ```text
   ~/Library/Application Support/DashIsland/
     accounts.json
     accounts/<uuid>/     # 계정별 토큰 파일만
   ```

3. **링** = 할당량 사용/잔여(설정). **빨간 바늘** = 고른 소진(cruise) 대비 소진 속도.

계정을 클릭하면 잔량·리셋, 오늘/7일/30일 사용량, 모델별 토큰·비용 상세가 열립니다. 모델 행을 누르면 입력·출력·캐시 구성이 펼쳐집니다. Claude·Codex·Grok·Antigravity의 로컬 기록을 지원합니다. Codex·Claude 계정별 수치는 호출 당시 계정 ID가 포함된 완료 이벤트로 집계합니다. 상세 화면은 선택 상자 없이 클릭한 계정의 사용량만 보여줍니다. 과거 공용 기록은 계정별 수치에 포함하지 않으며, 기존 로그 이력 파일은 보존합니다. Grok·Antigravity는 계정 전용 CLI 홈을 사용합니다. Codex·Claude 리셋권 잔여 횟수도 호버 풍선과 상세 화면에 표시합니다. 상세 화면의 **사용**을 누르면 확인을 거쳐 리셋권 1개를 씁니다. 쓴 리셋권은 되돌릴 수 없습니다. 시간 초과 뒤 재시도는 같은 요청을 다시 보내므로 두 번 쓰지 않습니다. 비용은 구독 청구액이 아닌 API 환산액이고, Grok은 기록된 API 비용을 우선 사용합니다. 가격 미상은 미산정으로 남깁니다. 원본 로그가 지워져도 수집한 이력은 보존됩니다. Escape 또는 바깥 클릭으로 상세를 닫습니다. 호버 유지 범위는 아일랜드 아래 20pt입니다.
4. 노치 귀 톱니 → 표시 모드, 림 색, 디스플레이, 로그인 시 실행.

일반 CLI와 Orca 세션의 계정별 수집을 연결하려면 `python3 scripts/connect-usage.py`를 실행합니다(Python 3.11 이상). 이 스크립트는 기존 설정을 보존하고 바꾸는 파일을 백업합니다. 그리고 Codex/Claude의 로컬 OTLP/JSON 전송과 `127.0.0.1:43190` 수집기(LaunchAgent)를 설치합니다. 이미 실행 중인 CLI/Orca 세션은 한 번 다시 열어야 합니다. 새 CLI 홈을 추가한 뒤에는 다시 실행하세요. 설치된 수집기가 더 오래된 버전이면 앱이 직접 교체합니다(`tracking/collector-status.json`에 실행 중인 버전이 있습니다). LaunchAgent는 연결할 때 쓴 Python으로 수집기를 시작합니다. 앱에 포함된 실행 스크립트는 같은 프로세스에서 Rust 수집기를 시작합니다. Rust를 시작할 수 없으면 Python 수집기를 사용합니다. 상태 파일의 `engine`에서 실행 중인 수집기를 확인할 수 있습니다. Python을 지웠다면 커넥터를 다시 실행하세요. 400일보다 오래된 기록은 삭제합니다.

기본 빌드는 Rust 수집기를 포함합니다. Cargo 없이 빌드하려면 `DASHISLAND_PYTHON_ONLY=1 ./build.sh`를 실행합니다. 저장소의 스크립트로만 연결하면 Python 수집기가 실행될 수 있습니다. 이미 연결한 상태에서 CLI 설정을 그대로 두고 Rust로 바꾸려면 저장소 루트에서 다음 명령을 실행합니다.

```bash
cargo build --release --locked --manifest-path collector/Cargo.toml
python3 scripts/collector-runtime.py rust
```

Python으로 되돌리려면 `python3 scripts/collector-runtime.py python`을 실행합니다. 전환할 때 수집기는 잠시 중단됩니다. 전환 후 수집기가 응답하지 않으면 스크립트가 이전 파일을 복구하고 수집기를 다시 시작합니다.

연결을 해제하려면 `python3 scripts/connect-usage.py --disconnect`를 실행합니다. 커넥터가 추가한 설정만 지웁니다. 연결 전에 있던 값은 되돌리고, 이후에 바꾼 값은 유지합니다. LaunchAgent와 수집기 토큰도 제거합니다. 수집한 사용량과 설정 백업은 `tracking/`에 남습니다.

CLI 설정 파일(`config.toml`, `settings.json`)에는 로컬 수집기 토큰이 기록되고, 파일 권한은 0600이 됩니다. 이 토큰은 루프백 수집기에 쓰는 권한만 있습니다. 그래도 이 파일들을 dotfiles 저장소에 커밋하지 마세요. 심볼릭 링크인 설정 파일은 링크 대상에 씁니다.

특정 계정으로 CLI를 실행하려면 `"$HOME/Library/Application Support/DashIsland/tracking/account-cli" <계정-ID-접두어> [CLI 인수]`를 실행합니다. 이 명령은 계정의 CLI 홈을 선택하고, API 키와 라우팅 변수(`ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL`, `CLAUDE_CODE_USE_BEDROCK`/`VERTEX`/`FOUNDRY`)를 제거합니다. 그 밖의 환경 변수, 프록시, 홈 밖의 파일은 공유됩니다. Antigravity는 `$HOME`에서만 로그인을 찾습니다. 그래서 `agy` 세션 전체가 계정 폴더를 `HOME`으로 봅니다. git은 `GIT_CONFIG_GLOBAL`로 사용자 전역 설정을 유지하지만, 에이전트가 실행하는 다른 도구는 `~` 설정을 찾지 못합니다.

`account-cli`로 실행한 CLI와 앱은 같은 계정 폴더를 사용하고, 둘 다 refresh token을 교체할 수 있습니다. 앱은 Codex, Grok, Claude 토큰을 갱신하기 전에 폴더의 권고 잠금(`.dash-refresh.lock`)을 잡고 자격 증명 파일을 다시 읽습니다. 파일의 refresh token이 앱이 마지막으로 읽은 것과 다르면, 앱은 그 파일을 사용하고 갱신하지 않습니다. `account-cli`는 잠금을 잡지 않습니다. 벤더 CLI가 그 잠금을 모르기 때문입니다. 대신 앱이 더 새로운 파일에 양보합니다.

#### Claude 인증 (중요)

| 방식 | 사용량 미터에 사용 가능? |
|------|--------------------------|
| 브라우저 OAuth: managed `CLAUDE_CONFIG_DIR`에서 `claude auth login --claudeai` | **가능** — `/api/oauth/usage`에 `user:profile` 필요 |
| `claude setup-token` (장기, 모델 전용) | **불가** — Anthropic이 403 (스코프 부족) |

access가 만료되면 앱은 OAuth refresh를 무리하게 두드리지 않고 (**429** 흔함) **token quiet** + 마지막 정상 링을 유지하는 쪽을 택합니다.  
해당 계정으로 Claude Code를 한 번 열거나, **Reauthenticate → 브라우저 로그인**을 쓰세요. setup-token은 쓰지 마세요.

Codex / Grok는 지원되는 범위에서 managed OAuth·세션 refresh를 사용합니다.

### 데모 모드 (실제 계정 없음)

```bash
DASHISLAND_DEMO=1 open build/DashIsland.app
DASHISLAND_DEMO=1 DASHISLAND_DEMO_COUNT=5 open build/DashIsland.app
```

`DASHISLAND_DEMO_COUNT` ∈ `1` | `3` | `5` (기본 `3`).

### 개인정보와 네트워크

Dash Island는 텔레메트리를 보내지 않고, 자체 서버도 없습니다. 앱은 다음 주소와만 통신합니다.

| 용도 | 호스트 |
|--|--|
| 사용량 조회(사용자 본인 계정) | `api.anthropic.com`, `chatgpt.com`, `cli-chat-proxy.grok.com`, `cloudcode-pa.googleapis.com` |
| 관리 계정의 토큰 갱신 | `console.anthropic.com`, `platform.claude.com`, `auth.openai.com`, `auth.x.ai`, `oauth2.googleapis.com` |
| 벤더 상태 페이지 | `status.claude.com`, `status.openai.com`, `status.x.ai` |
| 모델 가격표(API 환산 비용), 하루 한 번 캐시 | `ericjypark.github.io` (codex-island의 공개 가격표; 오프라인에서는 동봉 사본 사용) |
| USD→KRW 환율, KRW 표시를 고른 경우에만, 하루 한 번 캐시 | `open.er-api.com` |
| 로컬 사용량 수집기(선택) | `127.0.0.1:43190`만 사용 |

자격 증명은 `~/Library/Application Support/DashIsland/accounts/`에 저장됩니다(폴더 0700, 파일 0600). 로그와 `status.json`에는 토큰과 응답 본문이 기록되지 않습니다.

### 로그

- 파일: `~/Library/Application Support/DashIsland/logs/dashisland.log` (2 MB × 3 회전). 통합 로그에도 같은 내용이 기록됩니다 (`log show --predicate 'subsystem == "dev.dashisland.DashIsland"'`).
- 레벨: `defaults write dev.dashisland.DashIsland DashIsland.logLevel debug` 또는 환경 변수 `DASHISLAND_LOG=debug`. 값은 `debug info warn error`이고 기본값은 `info`입니다. 앱을 다시 시작해야 적용됩니다.
- 보기: `scripts/logs.sh`, 따라가기: `scripts/logs.sh -f`, 필터: `scripts/logs.sh -f fetch`.
- 로그에는 토큰과 응답 본문이 기록되지 않습니다.

### 상태 파일

`~/Library/Application Support/DashIsland/status.json`에는 island가 보여 주는 값이 기록됩니다. sketchybar, tmux, Raycast 같은 스크립트가 이 파일을 읽을 수 있습니다. 갱신할 때마다 다시 쓰고, 권한은 소유자 전용(0600)입니다. 계정 ID(8자), 라벨, 벤더, 상태, 창별 사용률, 리셋 시각, 갱신 여부만 담고, 토큰은 담지 않습니다.

### 테스트

앱을 실행한 상태에서 `python3 scripts/measure-resources.py --seconds 60`으로 평균 CPU 사용률과 노치, 대시보드의 물리 메모리 합계를 측정한다. 메모리는 1초마다 측정하므로 짧은 순간의 최댓값을 놓칠 수 있다. 두 버전을 비교할 때는 계정 필터와 조회 기간을 같게 맞춘다.

`bash scripts/check-memory-cycles.sh 100 > cycles.csv`를 실행하면 대시보드와 노치를 각각 100번 열고 닫는다. 대시보드에서는 계정별 차트와 그룹별 차트를 번갈아 표시한다. 노치에는 예시 계정 20개를 표시한다. 작업 시간 막대를 처음 그릴 때 메모리가 100 MiB 이상 늘면 검사를 중단한다. 세 화면은 각각 별도 프로세스에서 실행한다. 각 프로세스는 화면을 열 때와 닫을 때, 마지막으로 닫고 3초가 지났을 때 물리 메모리를 기록한다. 최댓값은 각 프로세스를 시작한 뒤부터 측정한다. 이 검사는 백그라운드에서 사용량을 조회할 때의 메모리를 측정하지 않는다.

```bash
./scripts/run-tests.sh
```

### 버전

[`VERSION`](VERSION) 한 줄 (`X.Y.Z`). `build.sh`가 `Info.plist`에 넣습니다.

### 아직 없는 것

| | |
|--|--|
| Mac App Store | 없음 |
| Developer ID / 공증 | 없음 (ad-hoc만) |
| Sparkle 자동 업데이트 | 계획만: `docs/notes/SPARKLE-HOMEBREW-PLAN.md` |
| Homebrew cask | 공개 탭 미연결 |

**v0 배포 모델:** clone → `./build.sh` → `open`.

이후 선택: GitHub Release zip → 공증 Developer ID → Sparkle → Homebrew.

### 설계

- 스펙: [`docs/superpowers/specs/2026-07-19-multi-vendor-usage-island-design.md`](docs/superpowers/specs/2026-07-19-multi-vendor-usage-island-design.md)
- 폴링: 백그라운드 약 15분, 확장 시 lazy refresh, 벤더 **429** 후 긴 quiet

### 라이선스

MIT — [LICENSE](LICENSE)를 보세요. 외부 코드와 상표는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에 있습니다.
