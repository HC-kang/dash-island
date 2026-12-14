# Dash Island — agent memory

Entry point. Read this first, then open the topic file you need.

## Product

- Multi-vendor multi-account usage notch island (not a codex-island fork).
- Principles: simplicity → practicality → elegance.
- Stack: Swift 6, SwiftUI + AppKit island, in-process `VendorAdapter`s.
- Vendors: Claude, Codex, Grok, Antigravity (`agy`, replaced Gemini). Fake is for dev and tests only.
- Spec: `docs/superpowers/specs/2026-07-19-multi-vendor-usage-island-design.md`

## Reference repos (read-only)

- `~/projects/personal/codex-island` — fetch + notch patterns
- `~/projects/personal/orca` — multi-account managed auth model

## Topic files

- `decisions.md` — locked UX, user choices, burn/polling/auth/usage-detail policy, roadmap. Superseded choices are marked.
- `constraints.md` — hard rules: privacy, credential storage, Keychain and vendor CLI facts, usage attribution, live-machine etiquette, build/test limits.
- `patterns.md` — architecture reference (v1 tasks 1–10, adapters, orchestrator, collector, logging, Phase 1–3 streams) and reusable implementation/test patterns.
- `mistakes.md` — bugs with root causes, user corrections, open Claude auth holes (H1–H10), review findings.

## Top constraints (details in constraints.md)

- The repo is PUBLIC. Never write account IDs, identity hashes, PIDs, session IDs, employer names, spend amounts, or absolute home paths. Use `<acct>` and `~/`.
- Never log tokens, auth headers, or response bodies.
- The managed `.credentials.json` is the Claude source of truth. Never touch the unsuffixed `Claude Code-credentials` Keychain item.
- Never attribute a machine-wide signal (logs, folders, telemetry identity) to an account without an identity match.
- Never restart the user's Orca/CLI sessions, and never rerun the collector connector, without explicit approval.
- Never leave `DASHISLAND_DEMO=1` running. Launch smoke tests with a clean env.
- Run build and tests one after the other. `build.sh` removes `build/`.
- The user works on the same Mac. Wait for an idle pointer and restore it; do not fight concurrent input.
- Claude tests never call `fetchUsage`. Use the gate/ping sandbox.
- Default to inline or low-effort code review. A high-effort `/code-review` hit the session limit (mistakes.md, 2026-09-17).

## Current state (2026-09-24)

- Branch `feat/improve-phase2` holds Phase 1 (`feat/improve-phase1`), Phase 3 adapter tests, and Phase 2. It is not merged into `main` yet.
- Polling: background 15m, scheduler tick 60s, expand re-asks every 60s, Claude minPoll 120s.
- Accounts: cap 20, five visible slots, horizontal scroll.
- Usage details: account-only panel, no source picker.

## Write policy

- Append a new dated entry to the topic file that fits. If unsure, append here and move it later.
- Keep this file short. Move content; do not duplicate it.

## Product review (2026-12-13)

- Reviewed with synthetic accounts only. No app changes. Open findings: total glance pairs a full week with the short reset, parse errors trigger sign-in copy in the glance, and StatusExport checks the last good snapshot for errors so stale values can look fresh.
- Before commercial distribution, verify Claude login and background model calls against provider rules. Reset request IDs are memory-only. The duration-based UI and pricing are proposals, not decisions.

- 2026-12-13 planning review: ~/Downloads/Dash-Island-Plan.html and Dash-Island-Grading.md are local proposals only. Same independent grader scored 48 → 88 → 95 → 96. The time chart is a test candidate. Next validation is read-only Codex account isolation and a three-design user test, not yet run.

- 2026-12-13 implementation: `bash build.sh --preview` builds a separate Codex App Server app, home and ID. Preview disables local call projection as well as collector startup. Keep the original build and user sessions intact. A missing account ID or usage permission must never produce a positive recommendation. The same grader scored the local preview 87 → 93 (held) → 95 (pass).
- Both builds, 396 Swift checks, 9 collector checks, `scripts/check-preview.sh` (20 accounts and 1,000 synthetic schedules), `scripts/verify-preview.sh` and `scripts/smoke-preview.sh` passed locally. The ad-hoc bundle failed the distribution gate as expected. See `docs/notes/work-planner-preview.md` for remaining live-account, accessibility, accuracy, endurance, distribution and business validation. No deployment or payments.

- 2026-12-13 user correction: include Claude, Codex, Grok and Antigravity in hands-on previews. The overview reads the main app's status.json every 15 s without starting duplicate provider sessions. Manual scenarios never drive recommendations. The installed preview was opened alongside the original island. The standard build is a separate local archive, not a replacement of the running app.
- Four-service review 87 → 94 after fixing monthly failure caching and tick jitter, equal model quotas and integer endpoints. 407 optimized Swift checks passed. Older exports can round near-full to 100%. Long-run accuracy, new sign-ins and distribution remain unverified. See docs/notes/work-planner-preview.md.

- 2026-12-13 user correction: preserve the black instrument cluster. Grouping should be a direct drag or batch move with undo. Avoid forms for tier weights and manual speed sliders. The dashboard uses matched local readings to populate tiers and trends. Never infer a specific Max multiplier from a generic tier or apply the Claude session ratio to weekly or model limits.
- The standalone dashboard (`bash build.sh --dashboard`) has its own bundle, no provider login or collector, and a shared owner-only group file. The preview, standalone dashboard and regular build share the same dashboard views. Keep already open user windows intact. Third-party global reset reports are opt-in and never update account quota. No reset credits were spent. Earlier history lacks explicit reset boundaries across restarts. Validate longer sessions, notification delivery and signing before distribution.
- Local review of the redesigned board scored 85 then 94 after fixing filtered selections, stable move and inventory targets, observed reset boundaries and blocking-period labels. 424 optimized checks passed. On-device example checks covered multi-select, move, undo and search. No deployment.
- 2026-12-13 user correction: retire the installed DashIslandPreview, keep the notch and dashboard. At 80pt, a shortened hand reads as a floating fragment. Use the full tapered hand from a raised pivot, one percentage below the pivot and the period outside the rings. Inspect both stops with 0%, 7%, 85% and 100% via scripts/check-preview.sh.
- Last 180s of locally captured Claude and Codex calls drive the activity indicator and hand only, never quota or forecasts. Missing forecast inputs must not dim fresh readings.
- 2026-12-13 user correction supersedes the raised-pivot note: the needle cap, hand, ticks and rings must share the exact center. Move the number, never the pivot. Prioritize white usage digits, then the account name, then quieter period, tier and reset labels. PreviewCheck samples the red center pixel at 80pt and 96pt.
- 2026-12-13 user correction: avoid legacy scroll gutters on the dashboard. Use overflow-only paging controls and edge fades on the account rail and both columns. Test with a crowded fixture, not only five examples. The open lower dial sector keeps the centered hub, period and large percentages separate. The outer arc matches the displayed period; retain quieter arcs for the other readings.
- 2026-12-13 user correction: show measured quota history together with a distinct projection in the dashboard. Default to seven days. Keep 31 days going forward. Never backfill missing observations or estimate across resets or a new login. A weekly-only forecast does not certify account readiness. The standalone dashboard uses a local usage-match digest for account activity.
- Both local apps updated and checked on real accounts. Four time ranges and three forecast durations verified, 434 tests passed, local review 95/100. Long-term forecast accuracy and alert delivery still need observation.
- 2026-12-13 group usage uses current group membership and the visible vendor/search filters across the selected time range. Count matched provider streams once, keep unknown prices out of dollars, and display quota trends separately. An older usage-match file after reauthentication is pending, not proof of an empty history.
- Installed both local builds. 437 tests and bilingual previews passed. In the live dashboard, group totals reconciled with service subtotals in four ranges. Missing matches and unpriced models still limit coverage.
- 2026-12-14 user correction: keep the native traffic lights, provider tabs and trailing controls on one centerline. A blank unified toolbar can hide the entire first row without clearing the hosting controller's safe area. Recheck the titled window at both widths with scripts/check-preview.sh. Borderless fixtures missed this.
- For always-on memory work, compare the island alone at startup, a visible dashboard at rest and rapid interaction separately. The agy executable copy alone accounted for a transient ~250 MiB here. Use scripts/measure-resources.py for combined 1s samples and vmmap for individual lifetime peaks. Keep Swift and profile before considering a Rust port.
- Installed both local builds. The dashboard launcher now reuses the running island, or shows saved data alone when the island is closed. 439 tests passed. Korean and English native title-bar checks passed at 850 and 1060 pt, including AppKit hit targets. AX button changes worked. Direct coordinate automation was inconclusive while the window was inactive. Long-run memory, alert delivery and missing price coverage remain open.
- 2026-12-14 user needs active accounts to stand out even at a glance. Mint waveform = recent matched call. Amber chart = newly observed quota increase. Both expire after 180s independently of the smoothed hand. Compare the same provider model and exclude calls before login. One 3.2s opening sweep preserves the persistent color without constant redraws.
- Installed and inspected the live expanded notch, 445 tests and bilingual preview checks passed. Two 12s expanded samples before/after stopping continuous animation showed 239→53 MiB median, 23.3→0.5% of one CPU core. Not a limit on graphics peaks. The isolated Swift/Rust benchmark (before the activity UI change) showed faster aggregation but no measurable peak footprint benefit with SwiftUI. Rust stayed out of the builds. Revisit transient graphics allocations, long-term RAM, unpriced history and alert delivery.
- 2026-12-14 design correction. Offer only a curated base and a single accent. Do not expose per-event colors, glow settings or a free picker. This supersedes mint and amber activity colors. A small top line and waveform or rising chart share the saved rim accent, while health and vendor colors keep their meanings. Graphite is the fallback. Keep the physical notch surround black.
- Both local builds updated. 446 tests and Korean and English render checks passed, including three base tones and activity expiry. Verified the live base switch preserves the accent. Long-run memory, graphics peaks, incomplete readings, price coverage and alert delivery remain separate.
- 2026-12-14 Claude correction supersedes the idle null five_hour assumption in patterns.md. Prefer reported sessions including numeric zero. When no session is reported, promote seven_day, keep Fable separate and never invent a session from the plan name. Weekly-only evidence travels to planning via the snapshot/export. Legacy ambiguous cached zeros are display-only until refreshed. Mixed 5h totals omit weekly-only accounts.
- Installed both local builds. 450 tests and Korean and English preview checks passed. Verified live weekly and Fable labels alongside an actual Pro session zero. Existing stale accounts, pricing gaps, long-run memory and alert delivery remain separate.
- Codex: require explicit permission for a lone 604800s primary with no secondary to count as weekly-only. Do not infer availability from a fallback secondary. Denials trump quota. Account cards may retain a 17-minute reading while task recommendations still require 5 minutes. TaskFit checks every relevant window, not just the selected chart. A manual reset can keep the exact same reset date. Weekly review skips missing boundary evidence and known early resets.
- Both local builds updated. 456 tests and both locale checks passed. In a 125 s folded sample, process footprint median 71 MiB, lifetime high 387 MiB, CPU 2.02% of one core. A timed sample found local Claude project directory traversal in recentSignal on the one-minute burst. Use Mach timebase conversion for proc_pid_rusage CPU on arm64, ri_energy_nj is an estimate. 2,880 synthetic batches are not an all-day soak. Future work: measure scan reduction, startup peak and full-day footprint, actual alert delivery with opt-in, unmatched prices and stale accounts.
- Both local builds updated. Core Graphics gauge layers and file-level Claude activity invalidation passed 459 tests (repeated), Korean and English previews and the 5h-zero ring check. The 20 s expand sample max fell from 282.3 to 57.2 MiB, new process peak 60.3 MiB. Fresh folded launch over 125 s: 26.3 MiB median, 1.06% of one core, estimated 22.8 mW. Earlier folded sample followed UI use so memory baselines differ. Still open: long-run memory, signed-in freshness, missing prices and opt-in system alert delivery.
- Dashboard charts now share the Core Graphics bitmap renderer with gauges. In 100 accelerated cycles the dashboard process peak fell from 254.8 to 44.5 MiB. The 20-account notch measured 33.5 then 37.0 MiB. Compare late closed samples with early ones. Use scripts/check-memory-cycles.sh with isolated fixtures, not live accounts. The real app peaked at 70.1 MiB opening both account and group views. Both apps installed, 459 checks, both preview locales and the new script smoke passed. A one-off 24h observation of this particular app run started at 17:49 KST on 2026-12-14. Check ~/Downloads/Dash-Island-Memory-24h.csv for duration and stop reason. No launch agent or auto-restart. Actual alerts, unmatched prices and stale account readings are separate.
- 2026-12-14: Isolated resident prototypes under experiments/resident, baseline d36097d. After 100 synthetic cycles SwiftUI/AppKit settled at 25.17/12.00 MiB. Python/Rust ingest medians after 10k events were 17.42/2.27 MiB. See experiments/resident/README.md for excluded features. No installed changes. Keep the 24h observation running. Verify HTTP, retention and restart parity before any collector switch.
- 2026-12-14 correction: prototypes must run the real app with the same accounts and behavior. Do not present fixture-only savings as product gains. perf/live-resident build 0f32ede uses regular app entry points with AppKit bitmap storage and shares static dial layers. Separate NSViews per hand raised memory and missed drawing in scroll views. Restoring old Claude caches for comparison requires restoredForDisplay. Rust replay needed float_roundtrip and compensated price summation for parity. Rust remains isolated. See experiments/resident/README.md.
- User approved terminating the first memory run for replacement. Installed at the original build path, verified fresh status with matching account list and order, 459 Swift checks, ring coverage and Python collector tests. Backup ~/Downloads/Dash-Island-Before-Resident-20261214.zip. New one-off 24h observation started 2026-12-14 18:35:41 KST, ~/Downloads/Dash-Island-Resident-24h.csv. Inspect elapsed duration and stop reason after Dec 15 18:36 KST. No restart on app exit. Existing stale readings, opt-in alerts and price gaps remain separate.
- 2026-12-14: Replaced the connected Claude/Codex receiver with Rust on perf/rust-collector. Standard builds now package it. The existing Python launcher execs the helper in-place. Use scripts/collector-runtime.py rust or python to switch existing tracking without editing CLI configs. Same-data replay matched 426,182 calls. All 426,212 pre-switch rows survived and both providers sent new events. Short live collector medians 21.53 to 2.88 MiB under different loads.
- Installed resident build b3a3efd at the existing app path. The 10pt WorkTimeline Canvas alone triggered a ~197 MiB first-draw allocation. DashboardCanvas eliminated that spike. scripts/check-memory-cycles.sh now covers it. 459 Swift checks, both preview languages and collector recovery passed. The previous observation ended on replacement. Separate one-off app and receiver observations began 18:56 KST. After Dec 15 18:57 KST check ~/Downloads/Dash-Island-Rust-24h.csv and ~/Downloads/Dash-Island-Collector-Rust-24h.csv for duration and stop reason. Both stop on process exit. Prior app backup ~/Downloads/Dash-Island-Before-Rust-UI-20261214.zip. Account freshness, actual alert delivery and price gaps remain separate.
- 2026-12-14: Installed ~/Applications/DashIslandDashboard.app from c8c98aa. Its launcher reopened the running b3a3efd island with one visible dashboard. Sources and build.sh match. Both 18:56 KST observations continued through dashboard use.
- 2026-12-14: Local comparison ~/Downloads/Dash-Island-Before-After-20261214.zip. No single app-wide baseline. Same 12-account snapshot, 8 opens in reversed pairs. Versus a3ef463 the notch open median fell 225.8 to 30.4 MiB, CPU time fell 4.4% but average utilization rose 17.69% to 18.94% of a core. Dashboard uses the saved pre-optimization source because a3ef463 lacked it. Disable expand refresh in both offline harnesses. The earlier 125s folded trace and current after-use run differ in polling load. Keep 24h observations separate.
- 2026-12-14: On perf/on-demand-dashboard, --on-demand builds an optional dashboard child with Rust process/socket management. Same frozen 12 accounts, native renderer on both sides. After closing, 44.89→25.88 MiB. Open median 55.67→79.55 MiB combined. Two normal open/close cycles used 0.457→0.822 CPU seconds, excluding the forced exit. Do not claim an across-the-board reduction. Rust unit checks, 459 Swift tests, session recovery and missing helper fallback passed. ~/Downloads/Dash-Island-On-Demand.zip and .csv are staged. The running b3a3efd island and both original observations continue. No live alert delivery test.
