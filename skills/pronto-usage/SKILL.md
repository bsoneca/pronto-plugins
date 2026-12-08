---
name: pronto-usage
description: "Report Claude Code's token usage and cost on this machine with the usage plugin (ccusage, pinned): per day, week, month, session or model, and the burn of the open 5-hour window. Use when the user asks how many tokens or how much usage was spent, where the tokens went, which model or session burned the most, or how fast the current window is burning."
---

# pronto-usage

Run [usage](../../usage/README.md) from a pronto-plugins clone: `bin/pronto-usage <view> [options]`.

- How much today or this week: `daily` or `weekly`, `--since YYYYMMDD` to narrow.
- Which model: add `--breakdown`.
- Which session: `session --since YYYYMMDD --order desc`.
- How fast now: `blocks --active --token-limit max`.
- For numbers to compute with, add `--json`.

Report tokens and the list-price cost, and say costs are API-equivalent, not the subscription's bill.
The plan's limits are not in the transcripts: for the share of a weekly or 5-hour limit used, point
to Claude Code's `/usage`.
