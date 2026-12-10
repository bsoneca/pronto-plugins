# usage: Claude Code's token usage

How many tokens Claude Code spent, and what they are worth at list price: per day, week, month,
session and model, and the burn of the open 5-hour billing window. It wraps
[ccusage](https://github.com/ccusage/ccusage) (MIT) rather than a tool of our own, pinned in
[`bin/pronto-usage`](../bin/pronto-usage) and run by Deno from npm, so a Mac needs only `deno`. It
reads the local transcripts under `~/.claude/projects` (subagents' included; `CLAUDE_CONFIG_DIR` names other config folders, comma-separated) and only reads.

## Why ccusage

| Tool | Reads local transcripts | Per day, session, model | Live burn | Maintained |
| --- | --- | --- | --- | --- |
| [ccusage](https://github.com/ccusage/ccusage) | yes | yes, `--breakdown` per model, `--json` | 5-hour blocks with a projection | releases every few weeks |
| [Claude-Code-Usage-Monitor](https://github.com/Maciek-roboblog/Claude-Code-Usage-Monitor) | yes | daily and monthly views | a live terminal view against plan limits | no commits for months |
| [ccflare](https://github.com/snipeship/ccflare) | no: a proxy every request goes through | yes | yes | no commits for months |
| [sniffly](https://github.com/chiphuyen/sniffly) | yes | a web dashboard of sessions and errors | no | no commits for over a year |

ccusage is the most used and the most active, has a JSON output for scripts, and needs no proxy
in front of Claude.

## Install

```sh
bin/pronto-usage install          # fetches the pinned ccusage into Deno's cache, prints its version
```

There is nothing else to install: every command fetches the pinned version on first use. To move
the pin, change `version` in `bin/pronto-usage` and check `install` prints the new one.

## Use

```sh
bin/pronto-usage                                  # per day (Claude Code only)
bin/pronto-usage daily --breakdown                # per day, a row per model under each day
bin/pronto-usage weekly                           # per week: the burn to hold against a weekly limit
bin/pronto-usage session --since 20260101         # per session, from a date (YYYYMMDD)
bin/pronto-usage blocks --active --token-limit max  # the open 5-hour window: burn rate and projection,
                                                    # warned against the largest past window
bin/pronto-usage daily --json                     # the same rows as JSON, for a script
bin/pronto-usage -- daily                         # ccusage itself: every coding agent it reads
```

Every option is ccusage's (`bin/pronto-usage daily --help`): `--since`/`--until`, `--breakdown`,
`--json`, `--project`, `--timezone`, `--offline` (prices from ccusage's cache instead of fetching them).

### In Claude Code's status line

In `~/.claude/settings.json`, with the path of your clone:

```json
{ "statusLine": { "type": "command", "command": "<pronto-plugins>/bin/pronto-usage statusline" } }
```

## What it does not show

The plan's weekly and 5-hour limits are not in the transcripts, so no local tool knows them;
`blocks --token-limit` warns against a number you give (or `max`, the largest past window).
Claude Code's own `/usage` shows how much of each limit is used. Costs are list prices
(API-equivalent), not what a subscription bills.

## Privacy

ccusage sends a daily anonymous usage ping unless told not to; `bin/pronto-usage` sets
`DO_NOT_TRACK=1` (and Deno's `DENO_NO_UPDATE_CHECK=1`) on every run, so nothing leaves the machine but
ccusage's packages from npm on first use and the price list's download (none with `--offline`). Nothing from the transcripts is sent.
