---
name: pronto-flip
description: "Flip one flag on in production and see it through: the checklist before (released, cases, prerequisites, no hold), during (push, production cases) and after (an hour's watch, keep or turn off, the record PR). Use when asked to flip a flag, turn a flag on, or work the flag lane (pronto-devflow flags). Invoked as /pronto-studio:pronto-flip."
---

# pronto-flip

One flag, one flip, start to finish. Rules: pronto's AGENTS.md (read it from `origin/main`: `git show
origin/main:AGENTS.md`, the paragraph "A deploy never changes behaviour"). Mechanism:
[flag-flips.md](../../docs/flag-flips.md). Flags: [flags/README.md](../../flags/README.md).

Run every command through the repo's pinned entry point, `tools/flags/pronto-flags` (`.github/flags.pin`
names the commit it runs). Never a bare `pronto-flags` or a clone: an old one can turn retired flags off
live. `<app>` is the app's folder, `<flag>` its flag in `flags_spec.cue`. A flip needs nobody's approval.

The lane takes the pending flags (`pronto-devflow flags`) one at a time, and goes to the next once one is
settled. `.omc/flags-queue.md` is only pronto's local log of that list.

## Before

1. **Owner holds are left alone.** AGENTS.md: the lane "leaves a flag the owner holds, and one whose spec
   note says the owner turns it on". Only the owner lifts a hold; never ask about one, skip it.
2. **Its code is released.** The merge that added the flag is in the commit production serves. A flag
   waiting for a release does not hold the lane; go to the next. A release-cron app (Bonk Chess,
   Studio) is never released by you.
3. **Its cases exist.** `tools/flags/pronto-flags cases <app>` lists them. A flag with none is not
   skipped: write its cases as the PR that added the flag would have (a `production` scenario where an
   anonymous read can tell the flag on, else a local scenario or unit case naming it), merge them, and
   flip once a release carries them. Never `--untested`, never `liveWaived` (the owner's word alone).
   The production check is one anonymous, read-only actor that buys and writes nothing, and applies only
   to a bool going off to on.
4. **Its prerequisites are on.** A spec `after: [...]` makes the push refuse until those flags are on
   live, naming them; turn them on first, in their own push. That refusal comes with pp#717 /
   PRONTO-416 and applies once the repo's `.github/flags.pin` includes it (151ebaa; the pin was
   c2bbc231 when this was written). Until then check the prerequisites by hand with `history <app>`.
   Also what the flip issue names: secrets, sidecars and migrations in every project.
5. **A clean diff.** `tools/flags/pronto-flags show <app> --flip <flag>`: only that flag moves. `drift
   <app>` exits 1 when any flag's reach differs between the spec and live, with or without an open record
   PR (it names the PR if there is one); metadata, definition, new and retired differences are listed but
   do not set the exit code. Read every line before pushing.
6. **Not in a release run, and nobody else flipping that app.** One release or flip per app at a time.
7. **No stuck watch.** A version marked `cases: watching` blocks every push. Its way out is a
   `rollback`, or the watch resumed: `bin/pronto-flags` does not dispatch `watch` yet (PRONTO-2504), so
   from a pronto-plugins checkout at the pinned commit run
   `./saytw --script tools.nu nu flags/live.nu watch <app-dir> --resume`.
8. **An app with no `flagsLive`** (no flag service) flips by merging `default: true` to main and
   letting `cd` release it; there is no push. Skip During, and watch as below after the release. An
   app with `flagsLive` (aprende's bucket included) flips through `push`.

## During

1. `tools/flags/pronto-flags push <app> --flip <flag>` (`--flip <flag>=<value>` for a string or number).
   One flag; two need `--several "<why>"`. `--stages 5,25,100` takes one flag through a fractional
   rollout: percentages rise and end at 100, a `client` flag needs `--keyed "<why every reader has a
   key>"`, and each stage dwells `--dwell` (10min by default).
2. The push writes for everyone, waits for every flagd pod to answer the new value, runs the production
   cases and rolls back by itself on a failure, a timeout or a vacuous pass. Which cases ran: the
   "running its production cases (<names>)" line, and `history`'s cases column. A pass that shows none
   ran nothing: not evidence.
3. A failing case: the push restored the old version. Treat it as a regression (After, 2).

## After

1. **Watch an hour.** Production for one hour after the push, against the hour before: prod-watch's
   error logs, the journeys' error budgets and uptime. This is not the guardrail window
   (`flagsLive.guardrails`, 30 minutes by default); it may run inside it, and the hour is the lane's.
2. **A regression, or a failing case:** turn it off with `--flip <flag>=false` (no cases), file a P1 bug
   for what broke, and put the flag back in the lane to flip again once that bug's fix is merged.
   `rollback <app> [version]` is the emergency exit only. Before rolling back a flip the owner is
   checking at a timer, ask the lead first.
3. **No regression:** the flag stays on, and its retirement follows (a PR that deletes the flag and keeps
   what the on path did; never reuse the name).
4. **The record.** The push opened `fix/flags-record-<app>` with auto-merge armed. If the push printed no "recorded in the spec by <PR>", run
   `tools/flags/pronto-flags record <app>`. Confirm it merged;
   never admin-merge it.
5. Write the outcome (time in BRT, cases, the hour's readings, record PR) on the flip issue, then go to
   the next flag.
