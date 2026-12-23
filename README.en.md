# Dash Island

Check usage limits and reset times for Claude, Codex, Grok and Antigravity at the top of your Mac screen. Choose a task duration in the dashboard to compare accounts before you start.

[Download the DMG](https://github.com/HC-kang/dash-island/releases/download/v0.2.1/DashIsland-0.2.1.dmg) | [Latest release](https://github.com/HC-kang/dash-island/releases/latest) | [User guide](docs/guide.en.md) | [한국어](README.md)

![Example of five accounts in the expanded notch](docs/images/notch-en.png)

## Install

Dash Island requires an Apple Silicon Mac running macOS 13 or later. The app includes the dashboard. You can install it without Xcode or Rust.

1. Download and open the DMG from [GitHub Releases](https://github.com/HC-kang/dash-island/releases/latest).
2. If an earlier version is running, quit Dash Island.
3. Drag `DashIsland.app` to Applications. Replace the old app when upgrading. If you downloaded the ZIP, unzip it first.
4. Eject the disk image, then open Dash Island from Applications. The app runs without a Dock icon.

**First launch**

The app and DMG are signed with a Developer ID and notarized by Apple. If macOS asks whether to open an app downloaded from the internet, choose **Open**. If macOS says it cannot verify the developer or blocks the app, do not open it. [Verify the files](#verify-the-files) first.

## Get started

1. Hover over the top center of the screen, including on displays without a notch.
2. Choose **Try example** to explore without signing in. For live readings, choose **Add an account** and sign in with the CLI for your service.
3. Select an account for details. Click the grid icon to open the dashboard.
4. With accounts in both default groups, scroll up on the island for Personal or down for Work. Arrows above and below the cards show which group you can reach. To see every account, right-click the grid icon and select **All groups**.

| Service | CLI |
| --- | --- |
| [Claude Code](https://docs.anthropic.com/en/docs/claude-code) | `claude` |
| [Codex](https://github.com/openai/codex) | `codex` |
| [Grok](https://grok.com) | `grok` |
| [Antigravity](https://antigravity.google/) | `agy` |

Add up to 20 accounts. The notch shows up to five at a time. Scroll horizontally to see the rest.

## Dashboard

![A sample 90-minute task, quota windows and a weekly trend](docs/images/overview-en.png)

- **Account** shows limits, reset times and the projected time to depletion when recent readings support a forecast.
- **Group usage** breaks down intervals by account, service and model. Select a bar to inspect it. [View an example](docs/images/group-usage-en.png).
- **Task allocation** suggests accounts for 20, 90 or 180 minutes of work. You decide whether to switch accounts.

All screenshots use synthetic data. Forecasts depend on recent activity. API price estimates can differ from subscription charges.

## Accounts and tracking

The app stores account data in `~/Library/Application Support/DashIsland/`. Replacing the app keeps that directory intact.

- Use browser sign-in for Claude. After some token refresh failures, the app can make a short model request through the Claude CLI in the background.
- For per-account token counts in Claude and Codex, install Python 3.11 or later and choose **Connect tracking** in account details. This optional step changes CLI settings and runs a local collector. Quota readings work without tracking.
- **Spending a reset is irreversible.** Selecting **Use** in account details and confirming spends one available reset.

The [user guide](docs/guide.en.md) covers login, tracking, disconnection, storage and network access. The [optional Orca integration](docs/notes/orca-preflight.md) has separate installation steps.

## Verify the files

Put the DMG or ZIP and `SHA256SUMS` from the same release in one directory. In Terminal, switch to that directory and run the following commands.

```bash
shasum -a 256 -c --ignore-missing SHA256SUMS
spctl --assess --verbose=2 /Applications/DashIsland.app
codesign --verify --deep --strict /Applications/DashIsland.app &&
  codesign -dvvv /Applications/DashIsland.app 2>&1 | grep -E '^(CDHash|TeamIdentifier)='
```

1. `shasum` must print `OK` next to your download.
2. `spctl` must print `source=Notarized Developer ID` and `origin=Developer ID Application: Heechan Kang (MVVNA3B434)`.
3. `codesign` must print `TeamIdentifier=MVVNA3B434`. The signed code hash (`CDHash`) must match the value in the release notes.

**Do not open the app if a check fails or the values differ.** Versions up to v0.2.1 used an ad hoc signature, so steps 2 and 3 show no developer for them.

## Build from source

Install Xcode Command Line Tools, Rust and Cargo. A regular build recreates the `build/` directory.

```bash
git clone https://github.com/HC-kang/dash-island.git
cd dash-island
./build.sh
open build/DashIsland.app
```

[Build and test details](docs/guide.en.md#build-and-test) | [Changelog](CHANGELOG.md) | [MIT license](LICENSE) | [Third-party notices](THIRD_PARTY_NOTICES.md)
