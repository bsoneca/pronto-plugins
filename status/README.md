# status: a project's status in a chat channel

Posts one message to a chat webhook (Discord first) of what a project's people and agents look at
by the hour: the board's slots and pending issues, the last release outcomes of each app, the pull
requests merged in the last hour and those open, the production flags that changed since the last
post and those still off, and the Mac's load. It generalizes the local script the owner ran from
launchd (PRONTO-471). It only reads (`gh`, `gsutil cat`, `pronto-devflow status`, `uptime`) and
posts once per run.

## What it adds

- `status/status.ts`, the driver (Deno), and `status/status.js`, its rules, pure and held by the
  cases in [`tests/unit/status.cue`](../tests/unit/status.cue) (suite `status`). Both regenerated.
- `status_plugin.cue`: `#Status` in the project's package, holding `status` to it. Regenerated.
- `status.cue`, seeded once, then the project's own: what it reports and where it goes.

## Turn it on for a project

```sh
bin/pronto-status <project-dir>      # from a pronto-plugins clone
```

This writes files and starts nothing. Edit the seeded `status.cue`, try it with `--dry-run`, post
once by hand, and only then turn a schedule on (below).

## Configure

```cue
package myapp

status: {
	repos: ["bsoneca/pronto", "bsoneca/pronto-plugins"]       // pull requests, open and merged
	apps: [{name: "brawl-chess", flags: "gs://brawl-chess-flags/flags.json"}, {name: "studio"}]
	// release-cron's log is ~/.cache/pronto/release-cron/<name>/release-cron.log unless `releaseLog` says
	board: {plugins: "~/code/bsoneca/pronto-plugins", repo: "~/code/bsoneca/pronto"}
	// The sections, in priority order: the last is trimmed first when the message is too long.
	// default: board releases merged flags_changed flags_off pending prs_open load
	zone: "America/Sao_Paulo"  // default; zoneLabel "BRT"
	target: {kind: "discord", secret: file: "~/.config/pronto/discord-webhook"}
	// target: {kind: "discord", secret: keychain: "pronto-discord-webhook"}
	schedule: {every: "1h", enabled: false}
}
```

**The webhook is a reference, never a value.** `secret` names a file (mode 600) or a macOS Keychain
item, and CUE refuses a file path that looks like a URL. The driver reads it at send time, inside its
own process: never on a command line (`ps` shows nothing), never printed, never in `--dry-run`, never in
an error. A secret that does not hold a Discord webhook URL (https, discord.com or discordapp.com) is not
posted to. Messages never parse mentions.

## Run it

From the project's folder, with `cue` and `deno` on `PATH` (`CUE` names another cue):

```sh
deno run -A status/status.ts --dry-run    # prints the message; reads no secret, posts nothing
deno run -A status/status.ts              # posts once
deno run -A status/status.ts --scheduled  # what a scheduler runs: does nothing while schedule.enabled is false
```

Times are written in the configured zone. The message is capped at the target's limit (Discord's 2000):
the lines of the lowest-priority section go first, then its title, and the last line says how many lines
were cut. Discord's 429 is waited for once, as long as it says (at most 30 s). The last read of each app's
flags is kept in `~/.cache/pronto/status/<project folder>/flags.json` by a real post only, so a dry run
changes nothing a later post will say.

## The schedule is off

`status.schedule.enabled` ships `false`, and nothing here installs a launchd job, a cron line or a CI
schedule. Whoever turns it on (the owner or the lead) sets `enabled: true` and points a scheduler at
`deno run -A status/status.ts --scheduled` every `every`. The owner's hourly post moves from
`~/.claude/bin/discord-status.sh` and its launchd job `com.bsoneca.pronto-discord-status` onto this driver
that way, and the script is retired after one post from the driver matches.

## Other chat targets

`target.kind` is a disjunction with one member. Slack and Telegram join it the same way: their own
limit and request in `status.js`, their own cases.

## Tests

The sections, the cap, the post (on a fake endpoint) and the webhook check are cases in
`tests/unit/status.cue`:

```sh
deno test --allow-read --allow-write --allow-env --allow-run --allow-net tests/unit.ts -- status
```
