# Dash Island user guide

[Install and get started](../README.en.md#install) | [한국어](guide.md)

## Account controls

Use the settings button on the notch, the dashboard gear or `⌘,` to select a display, change the rim accent, show used or remaining quota and enable Launch at Login. Display changes take effect immediately. Account groups and reset passes share a draft until you save or discard it.

The rings show quota per window. The needle compares recent usage with an even pace until reset. Hovering up to 20 points below the visible island keeps it open. Select an account to see its reset times and usage for today, seven days or 30 days. Expand a model for input, output and cache totals. Select a different account to switch views. Click the same one, press Escape or click outside the app to close details.

**A spent reset cannot be undone.** Claude and Codex show available resets in hover cards and account details. Choosing **Use** and confirming spends one reset. After an ambiguous timeout the app can reuse its request ID for a retry during the same run. Quitting loses that ID. Check the remaining count before retrying.

## Switch groups on the island

Assign accounts to at least two groups. With the default groups, scroll up on the island for Personal or down for Work. With a mouse wheel, turn it three consecutive clicks in the same direction.

When the island is open, the arrows above and below the cards name the next group in each direction. With the two default groups, Personal shows Work below and Work shows Personal above. When the island is closed, the current group and available directions appear briefly below the notch after a switch.

The cards slide in from the side indicated by the arrow. The switch skips the animation if Reduce Motion or Low Power Mode is on.

If you add more groups, each gesture moves one step in the saved order and skips empty groups. Scrolling stops at the first and last groups. Right-click the grid icon and choose **All groups** to see every account.

Scroll horizontally to see more accounts in the current group. Changing the displayed group leaves your sign-ins and terminal sessions unchanged.

## Login

Use browser OAuth (`claude auth login --claudeai`) for Claude. The usage endpoint requires `user:profile`. A model-only token from `claude setup-token` lacks that scope. When macOS stores the login in the Keychain, the app copies credentials from the scoped item into the account’s own folder and reads that file on subsequent polls.

After certain token refresh failures the app can run `claude -p ok --model haiku --max-turns 1` in the background to refresh the managed login. This can count toward model usage. During a cooldown, gauges may keep the last successful value. Choose **Sign in again** from the account menu if necessary. Codex and Grok use managed session refresh when supported. Antigravity uses `agy` with a dedicated home.

## Dashboard and forecasts

The dashboard reads a local status report every 15 seconds while visible. Background quota checks normally run about every 15 minutes. Expanding the notch requests fresh readings. Press `⌘R` in the dashboard to refresh filtered accounts. Provider cooldowns still apply. Choose **More** → **Try example** to explore sample data offline.

Drag a gauge to a group or use **More** → **Organize accounts** to move several at once. Pick a period or model on the dashboard to see the next resets and track expiring passes. Group usage is weighted by reported limits or published Claude session ratios for unambiguous tiers. The optional Codex Reset alert reads the public tracker every 15 minutes. It never changes individual quotas.

Click the grid icon on the expanded notch to open the dashboard. Right-click the icon to switch groups. Choose **Task allocation** at the top of the dashboard. Pick 20, 90 or 180 minutes. The plan separates folders, suggests one account per service and keeps Claude general work and Fable on distinct verified logins. When both need the same login, choose which task gets it. Uncheck busy accounts to try another allocation. A quota-only row has too little history to count as a suggestion. A reset during the task requires a new check. The terminal button copies a command for a suggested account. Select the model in the terminal. Copy again if you change the login before running the command.

Open **Orca** in the dashboard to check a new Claude or Codex task. The optional [Orca status item](notes/orca-preflight.md) checks new terminal launches for a 90-minute task. For verified active Claude and Codex accounts with sustained usage growth, the app can warn up to 45 minutes before projected depletion. Within 20 minutes it checks for an eligible backup. The selected login alone cannot identify the account behind a running session. Dash Island never switches accounts automatically. The plugin runs as a separate Node.js process with your user permissions.

In **Task allocation**, expand **Work replay** before starting a task lasting 20, 90 or 180 minutes. Each account replays its largest measured increase for each relevant limit in the last seven days. The tightest margin wins. The time shown is the actual observed span, which can be up to 15 minutes shorter. Orca shows this scenario separately from its recent pace forecast. A replay cannot guarantee completion or switch accounts. Older readings assume unchanged limits. Only readings with recorded plan information can inform the equal-allowance subscription comparison.

## Usage and projects

![Example group usage and project breakdown](images/group-usage-en.png)

In **Group usage**, **Recent sessions** shows Claude and Codex calls matched to local Orca sessions in the last 15 minutes. Switch between tokens and API estimates to see which tasks grew fastest. When usage surges, the row shows whether call count or usage per call grew by a larger factor. **Find in Orca** asks Orca to show the matching open local terminal. It sends no input and cannot reopen closed terminals or chat tabs.

Expand **Projects and sessions** for the whole period or select a bar and expand **Projects in selected interval**. **Export project CSV** includes folder names, token counts and known API estimates in USD. It omits account names, full paths and session IDs. Unmatched usage has a separate row. See [matching rules and limits](notes/reset-and-session-usage.md).

In **Projects and sessions**, expand **Repeated large inputs** to compare complete quarter-hours for the same login, session and model. Select a row for cache reads, tokens and API estimates per call. **Save comparisons** exports matched windows, including increases and cases without a follow-up. Adjacent comparisons can share a window. Never total these rows as savings. **Review before renewal** uses recorded weekly resets and checks for pressure on other limits.

Select a **Token spike** or **API estimate spike** to inspect the model and interval. The baseline is the median of the preceding 5 to 12 active intervals for that account and model. A spike must reach twice the median and exceed it by at least 4.5 median absolute deviations and either 100,000 tokens or USD 1. Missing prices exclude that interval from cost comparisons. The largest excess in the selected range is shown.

In **Group usage** or **Account activity**, click a bar or **Inspect peak** to pin an interval. The interval opens the model breakdown. For the entire group, expand **By account and model** or **By service**. Expand a model for input, output, cache reads and cache writes. The largest increase compares the same model and account across two adjacent intervals with captured activity. Yellow dots flag missing prices. CSV exports include the visible scope and all its models, including collapsed rows. They contain account labels and API-equivalent estimates in USD. Actual charges can differ. Select **Full period** to resume live activity updates.

## Optional call tracking

Claude and Codex totals use completed calls with matching provider account IDs. Shared historical logs stay on disk and are excluded from these totals. Grok and Antigravity use the dedicated CLI home. Grok uses recorded API costs where available. Unknown prices remain unpriced.

Install Python 3.11 or later, then choose **Connect tracking** in account details. If the app cannot find that interpreter, run the following command in Terminal.

```bash
python3 /Applications/DashIsland.app/Contents/Resources/connect-usage.py
```

The connector preserves existing settings, backs up changed files, configures local OTLP/JSON export for Codex/Claude, and installs a login-time collector on `127.0.0.1:43190`. Reopen existing CLI/Orca agent sessions once. Already-running processes cannot inherit new startup settings.

The collector keeps account identity hashes, model/token/cost metadata, event IDs and hashed Claude session UUIDs in `tracking/account-usage.sqlite`. It does not save prompts, tool outputs or credentials. The app need not remain open. Run the connector again after adding a new custom CLI home.

The app replaces an older installed collector by itself (`tracking/collector-status.json` shows the running version). The LaunchAgent needs the Python interpreter used for setup. The bundled launcher replaces its process with the Rust helper. Python stays available for fallback. The status file records the active engine. If the interpreter is removed, run the connector again. Rows older than 400 days are deleted.

If a running Claude process has its login changed externally, its reported account identity can stay stale. Reopen it after selecting the account, or launch it with the dedicated `account-cli` command below. Historical records cannot prove which account was billed.

The connector writes the local collector token into each CLI config file (`config.toml`, `settings.json`) and sets those files to mode 0600. The token only allows writes to the loopback collector, but do not commit these files to a dotfiles repository. A symlinked config file is written through its link.

Codex/Claude account figures include captured calls only. A process started before telemetry was configured also omits its **new** calls until reopened. Previously collected shared transcript archives remain on disk, but are not shown in account details. This does not retroactively prove which account paid for a shared call.

### Run a CLI for one account

For an explicitly selected account in either a normal terminal or an Orca terminal, run `"$HOME/Library/Application Support/DashIsland/tracking/account-cli" <account-id-prefix> [CLI arguments]`. Running it without arguments lists accounts. Grok and Antigravity empty states also provide “Copy command for this account”.

This selects the account's CLI home and removes competing API-key and provider-routing variables (`ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL`, `CLAUDE_CODE_USE_BEDROCK`/`VERTEX`/`FOUNDRY`). Other variables, proxies, and files outside that home stay shared. Antigravity reads its login only from `$HOME`, so the whole `agy` session runs with the account folder as `HOME`. Git keeps your global config through `GIT_CONFIG_GLOBAL`, but other tools the agent runs do not find their `~` settings. Plain Grok/Antigravity launches outside that home are not attributed to the selected account.

A CLI launched through `account-cli` and the app share the account folder, and both can rotate its refresh token. The app takes an advisory lock (`.dash-refresh.lock` in the folder) and reads the credential file again before each Codex, Grok or Claude token refresh. If the refresh token in the file is newer than the one the app last read, the app uses that file and does not refresh. `account-cli` takes no lock, because the vendor CLIs do not know it. The app yields to the newer file instead.

### Disconnect

Run `python3 /Applications/DashIsland.app/Contents/Resources/connect-usage.py --disconnect`. The connector restores settings that existed before connection and preserves subsequent user edits. It stops and removes the LaunchAgent and deletes the collector token. Captured usage and config backups stay in `tracking/`.

## Privacy and network access

Credentials stay in `~/Library/Application Support/DashIsland/accounts/` with owner-only permissions (0700 for directories, 0600 for files). Group settings live in `~/Library/Application Support/DashIslandDashboard/groups.json`. Usage archives in `usage-history/` and the local collector database retain up to 400 days of metadata independently of the source logs.

| Purpose | Hosts |
| --- | --- |
| Quotas and account data | `api.anthropic.com`, `chatgpt.com`, `cli-chat-proxy.grok.com` |
| Antigravity quotas | `cloudcode-pa.googleapis.com`, `daily-cloudcode-pa.googleapis.com` |
| Token refresh | `console.anthropic.com`, `platform.claude.com`, `auth.openai.com`, `auth.x.ai`, `oauth2.googleapis.com` |
| Vendor status | `status.claude.com`, `status.openai.com`, `status.x.ai` |
| Daily price catalog with a bundled fallback | `ericjypark.github.io` |
| Daily exchange rate when KRW is selected | `open.er-api.com` |
| Optional global reset feed | `codex-reset.com` |
| Optional local collector | `127.0.0.1:43190` |

Vendor CLIs and browser sign-in can contact additional service endpoints. The app’s log and status file exclude tokens and response bodies.

### Logs and status

The log lives at `~/Library/Application Support/DashIsland/logs/dashisland.log` and rotates at 2 MB with three backups. Events also appear in the unified log (`log show --predicate 'subsystem == "dev.dashisland.DashIsland"'`). Run `scripts/logs.sh` for recent lines or `scripts/logs.sh -f fetch` to follow fetches. Set `DASHISLAND_LOG` or run `defaults write dev.dashisland.DashIsland DashIsland.logLevel debug` and restart. Supported levels are `debug`, `info` (default), `warn` and `error`.

`~/Library/Application Support/DashIsland/status.json` is an owner-only file (0600) for local tools such as sketchybar, tmux and Raycast. It can include short account IDs, labels, providers, plans, health, limits, resets, usage and recent activity times.

## Build and test

The regular app uses bundle ID `dev.dashisland.DashIsland`. Run `xcode-select --install` if command line tools are missing. The regular build removes `build/`, so run these commands sequentially.

```bash
scripts/run-tests.sh
python3 -B scripts/test-usage-collector.py
python3 -B scripts/test-orca-brief.py
node scripts/check-orca-guard.mjs
./build.sh --release
python3 -B scripts/test-rust-collector.py
scripts/package.sh
```

Release builds use `build-release/` to preserve the regular app. Build from a clean commit with Rust, Cargo and Python 3.11 or later. The Orca test uses Node.js. Local and PR builds use an ad hoc signature. `scripts/release.sh` signs with a Developer ID and notarizes on the maintainer’s Mac. The packaging script validates the ZIP and DMG against the app’s signature and launches a copy in a disposable home after ejecting the image. The version in [VERSION](../VERSION) must match the changelog and release tag.

Standard builds include the Rust helper. To build without Cargo, run `DASHISLAND_PYTHON_ONLY=1 ./build.sh`. Source-only setup can run Python until the native helper is installed. To switch an existing connection without editing CLI settings, run these commands at the repository root.

```bash
cargo build --release --locked --manifest-path collector/Cargo.toml
python3 scripts/collector-runtime.py rust
```

Run `python3 scripts/collector-runtime.py python` to restore Python. Switching briefly restarts the receiver and checks its local health endpoint. A failed check triggers rollback. Neither command reconnects a provider.

Run `python3 scripts/test-usage-collector.py` and, after compiling the helper, `python3 -B scripts/test-rust-collector.py` to check both engines. Config backups are stored under `tracking/config-backups/`.

The optional standalone dashboard builds with `bash build.sh --dashboard`. Open `build-dashboard/DashIslandDashboard.app` to show the existing app’s dashboard or read saved data while the app is closed. For local fixtures, launch the regular build with `DASHISLAND_DEMO=1 DASHISLAND_DEMO_COUNT=5 open build/DashIsland.app`. The supported count is 1 to 20, with three by default. Quit the demo before starting a regular session.

Run `bash scripts/check-widget-render.sh` for native drag checks, `bash scripts/check-dashboard-navigation.sh` for navigation and `bash scripts/check-preview.sh "$(mktemp -d)"` for the English and Korean example screenshots.

With the app running, use `python3 scripts/measure-resources.py --seconds 60` to measure CPU and combined physical footprint once per second. Short spikes can fall between samples. Compare the same account filters and time range.

To compare repeated opens and closes, run `bash scripts/check-memory-cycles.sh 100 > cycles.csv`. One process checks the work timeline for a first-draw memory spike of 100 MiB or more. Two other isolated processes render the dashboard with alternating account and group charts and the notch with 20 sample accounts. Each records physical memory after opening, after closing and three seconds after the last close. The peak column covers the process lifetime. This accelerated check does not measure background polling.

[Initial design](superpowers/specs/2026-07-19-multi-vendor-usage-island-design.md) | [Release process in Korean](development.md)
