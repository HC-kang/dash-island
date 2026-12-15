# Work before a reset and usage by session

Task allocation and Group usage keep their existing top-level navigation. This iteration does not redeem a pass, change the selected login, modify Orca or alter the collector.

## Task allocation

After checking the applicable limits, current readings, recent activity and task duration, show a start-by time for idle picks with adequate evidence. The earliest reset must be within six hours and after the proposed task. Its remaining fraction must be at least 30%. Use the earlier of exhaustion and reset, minus the task duration and one second, displayed down to a minute. Recheck the readings before relying on a later start.

A weekly pick gets a tie-breaking advantage if both preceding comparable weekly resets left at least 30%. Require consecutive reset boundaries, readings on both sides, the current tier and limit basis, and no legacy sample bridging a change. Preserve idle and Fable preferences. A conditional replay alone does not justify the deadline.

Show a matching expiring pass only within 24 hours and before scheduled recovery. When blocked, require all the blocking windows to be covered, including a positive Fable window identification for Fable tasks. An expiry is a reminder, never evidence of capacity.

## Group usage

Expand Projects and sessions to request a local snapshot. The group chart continues updating independently. Refresh the snapshot with its button or reopen the disclosure. Selecting a chart interval closes the snapshot. The working directory in the Orca index is the project boundary. A matching session may have started outside Orca. Display folder names and per-snapshot numbers, never full paths or raw request IDs. A session spanning multiple accounts has one row per verified account.

Use the existing login-specific match, login cutoff, duplicate removal, chart intervals and price calculation. Open Orca's SQLite session index read-only. Match Codex by conversation UUID and Claude by the collector's session-sequence fallback or exact request ID from an assistant record with the same session UUID. Decode only envelope fields from recent local JSONL records. Store no chat text, paths or join tables on disk. Keep Grok and Antigravity in the group total without inferred session matches.

Bounds per snapshot are 5,000 index rows, 500 candidate Claude paths, 2 MiB of complete recent lines per file, 64 MiB total, 60,000 request IDs and 1,024 session-account rows. Unresolved or conflicting mappings stay unlinked. A snapshot is a lower bound on project coverage. Only compare adjacent positive bins with no unmatched calls for that account in either bin. Require a doubling and an increase of at least 100,000 tokens or one USD. Withhold monetary comparisons with missing prices.

## Checks

- Run `bash scripts/run-tests.sh`, `bash scripts/check-dashboard-navigation.sh` and `bash scripts/check-preview.sh`.
- Run `bash scripts/forecast-report.sh` to count distinct local weekdays and weekend days with observed outcomes per service and duration. The final column counts matched accounts with two or more comparable weekly resets. These are evidence counts, not personalized accuracy or a subscription recommendation.
- Check that linked and unlinked tokens add to the group total. Compare the sum of priced parts to the API estimate with rounding tolerance. The API estimate is not a charge.
- Exercise an exhausted account with missing Fable readings, an expired ticket, duplicate logins, inaccessible index, conflicting request IDs, very large transcripts, a missing prior bin and chart changes during loading.
