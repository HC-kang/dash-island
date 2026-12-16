# Work before a reset and usage by session

Task allocation and Group usage keep their existing top-level navigation. The dashboard never redeems a pass or changes the selected login. Only an explicit navigation request can change the visible Orca terminal.

## Task allocation

After checking the applicable limits, current readings, recent activity and task duration, show a start-by time for idle picks with adequate evidence. The earliest reset must be within six hours and after the proposed task. Its remaining fraction must be at least 30%. Use the earlier of exhaustion and reset, minus the task duration and one second, displayed down to a minute. Recheck the readings before relying on a later start.

A weekly pick gets a tie-breaking advantage if both preceding comparable weekly resets left at least 30%. Require consecutive reset boundaries, readings on both sides, the current tier and limit basis, and no legacy sample bridging a change. Preserve idle and Fable preferences. A conditional replay alone does not justify the deadline.

Show a matching expiring pass only within 24 hours and before scheduled recovery. When blocked, require all the blocking windows to be covered, including a positive Fable window identification for Fable tasks. An expiry is a reminder, never evidence of capacity.

## Group usage

Recent sessions reads the last 30 minutes of verified Claude and Codex calls once per minute while the group view is visible. Automatic matching reads local databases only. It never scans transcripts or invokes the Orca CLI. The card requires at least one direct match in the last 15 minutes. A call exactly 15 minutes old belongs to the current window. Calls less than three minutes old rank first, then surges, then volume in the selected unit.

Compare one session on one account over adjacent 15-minute windows. Require a login covering both windows, at least three calls in each, a doubling and a gain of at least 100,000 tokens or USD 1. Any unmatched call for the account or a reader warning suppresses the comparison. A missing price on either side suppresses the cost comparison. The displayed factor is the larger of the change in call count and the change in average per call. A surge alone cannot establish waste or actual billing.

Find in Orca requires a unique local provider link in both directions, a single matching local terminal pane in the correct worktree and a connected terminal of the same provider. Refuse truncated lists, recheck location and identity, then ask Orca to show the terminal. A terminal can still close during navigation. Never send input, start a session or switch accounts. Session IDs stay in memory for matching and the local lookup only.

Expand Projects and sessions to request a local snapshot. The group chart continues updating independently. Refresh the snapshot with its button or reopen the disclosure. Selecting a chart interval closes the snapshot. Expand Projects in selected interval to reload the chart at the pinned cutoff and inspect only that bucket. Recent sessions continues to show the current 15 minutes. The working directory in the Orca index is the project boundary. A matching session may have started outside Orca. Display folder names and per-snapshot numbers, never full paths or raw request IDs. A session spanning multiple accounts has one row per verified account.

Use the existing login-specific match, login cutoff, duplicate removal, chart intervals and price calculation. Open Orca's SQLite session index read-only. Match Codex by conversation UUID. For Claude, prefer the session digest stored by collector v4. A missing or ambiguous Orca match for a stored digest remains unlinked. For records without a digest, try a legacy UUID and sequence key first. Only then load the bounded local JSONL tails once per snapshot and check exact request IDs on assistant records with a matching session UUID. Decode only envelope fields. The dashboard persists neither chat text nor file paths. Keep Grok and Antigravity in the group total without inferred session matches.

For manual Claude lookups, visit events newest first. Limit the candidate files to sessions that could overlap the time between the start of the selection and the latest unresolved request, allowing five minutes of clock skew. Dates only narrow the search. Require a unique owner for an exact request across the collector history, including logins outside the selection. Skip request matches if the ownership check fails or more than 128 Claude identities exist. Automatic matching keeps no transcript candidates.

The percentage always measures linked tokens, including when viewing API estimates. Session matching details separates direct Claude and Codex session matches on calls with output from tokens recovered by request ID. Compare the final hour of the snapshot with the selected period. Unlinked totals include unsupported providers and ambiguous records. Partial readings describe only the data available.

Bounds per snapshot are 5,000 index rows, 500 candidate Claude paths, 2 MiB of complete recent lines per file, 64 MiB total, 60,000 request IDs and 1,024 session-account rows. Unresolved or conflicting mappings stay unlinked. A snapshot is a lower bound on project coverage. Only compare adjacent positive bins with no unmatched calls for that account in either bin. Require a doubling and an increase of at least 100,000 tokens or one USD. Withhold monetary comparisons with missing prices.

Export project CSV uses the snapshot cutoff and optional chart bucket. Each folder row counts unique sessions across accounts, calls, input, output, cache writes, cache reads, total tokens and known API equivalents in USD. Unmatched usage contributes only aggregate tokens and known costs. The partial column signals incomplete account readings. The price_coverage column distinguishes complete, partial and unpriced rows. Folder names can identify private projects. Review them before sharing. The separate model CSV includes account labels.

## Input review

The recent card and the optional project report use the existing scan. The live card counts backwards from the latest reading. Historical comparisons use complete UTC quarter-hours for each login, session and model. Include the start and exclude the end. Skip truncated windows at the range edges or login boundary. A window needs six or more calls with at least 64,000 input tokens including cache and no more than 512 output tokens. They must span at least 120 seconds and represent at least 60% of calls. Similar counts cannot prove that the content was identical or that work was unnecessary.

Compare all calls in the flagged window to all calls in the immediately following window of the same stream. The latter needs at least six calls spanning at least 120 seconds. Suppress the affected window on a missing session match and withhold price comparisons if any price is missing or the baseline is zero. The local accumulator stops at 8,192 stream windows or 8,192 gaps. At that limit it discards the review, preserving ordinary totals.

The optional comparison CSV contains folder labels and scan-local session and stream numbers. Ratio columns use (next / baseline) − 1. A blank means the comparison is unavailable. The same interval may be the later window of one comparison and the baseline of the next. These are changes in observed averages, with no evidence about productivity, the cause of a change or actual subscription charges.

## Renewal checks

Require consecutive weekly resets on the current tier and allowance, current readings and a unique login. Flag individual subscriptions below 30% for at least two consecutive measured weeks and the current week. Veto flags at 80% or higher on any observed limit in the past 21 days. A one-fewer scenario requires an idle candidate, a same-group peer on the same service and tier, matching explicit weekly limits and aligned resets. Compare each measured week and the current readings with a 20% reserve. Include a one-point upper bound for rounding when combining positive current readings. Short limits, model availability and concurrent use remain independent checks.

## Collector v4

Rust and the Python fallback use the same SQLite schema. The original usage table stays unchanged. The new claude_sessions table uses the existing identity hash and event ID as its primary key. The digest is SHA-256 of the UTF-8 string `claude-session-v1:` followed by the lowercase hyphenated UUID. Missing or malformed session data leaves a valid request-ID event unlinked. Retries can complete a missing association. Contradictory digests leave a permanent empty blob until that event expires. A trigger deletes the association when the usage event is deleted.

If both request IDs are absent, require a nonzero UUID and an unsigned decimal sequence. Normalize both before deriving the fallback event ID. Reuse the existing v3 key if the same identity already reported the UUID and sequence with different case or zero padding. Do not rewrite historical events or mass import transcripts. Existing duplicates are not repaired. A v3 reader can still read usage totals. Downgrading a writer can lose new session links and its old fallback keys cannot recognize new hashed fallback keys.

The session association is optional. Account authentication boundaries, provider separation and repeated login checks still apply before resolving a project. A hash is a lookup key, never proof of account ownership.

## Checks

- Build with `cargo build --locked --release --manifest-path collector/Cargo.toml`. Run `python3 scripts/test-rust-collector.py` and `python3 scripts/test-usage-collector.py` on isolated data. Compare both engines with `python3 experiments/resident/replay.py --batches 100 --runs 1`.

- Run `bash scripts/run-tests.sh`, `bash scripts/check-dashboard-navigation.sh` and `bash scripts/check-preview.sh`.
- Run `bash scripts/forecast-report.sh` to count distinct local weekdays and weekend days with observed outcomes per service and duration. The final column counts matched accounts with two or more comparable weekly resets. These are evidence counts, not personalized accuracy or a subscription recommendation.
- Check that linked and unlinked tokens add to the group total. Compare the sum of priced parts to the API estimate with rounding tolerance. The API estimate is not a charge.
- Exercise an exhausted account with missing Fable readings, an expired ticket, duplicate logins, inaccessible index, conflicting request IDs, very large transcripts, a missing prior bin and chart changes during loading.
