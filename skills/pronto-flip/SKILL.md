---
name: pronto-flip
description: "Flip one flag on in production with pronto-flags and see it through: the checklist before (released, cases, prerequisites, no hold), during (push, production cases) and after (watch window, keep or roll back, the record PR). Use when asked to flip a flag, turn a flag on, work the flags queue (.omc/flags-queue.md), or /flip."
---

# pronto-flip

One flag, one flip, start to finish. The mechanism is [flag-flips.md](../../docs/flag-flips.md); the
commands are in [flags/README.md](../../flags/README.md). `<app>` is the app's folder, `<flag>` its
flag in `flags_spec.cue`. Flip from a clean `main`, one flag at a time, from the top of the queue
(`.omc/flags-queue.md`: oldest first, a `blocked` row is skipped and its reason kept in the row).

## Before: all of it, or the row stays blocked

1. **Nothing holds it.** Not an owner hold (the queue's header and the row), not a legal or
   counsel hold in the spec's notes (`obmep`, `turmas`, `sugestoes` are such), not a flag the
   owner turned off live (a flip back on needs the owner's yes). A flag with a hold is never
   flipped on a general instruction; ask once, name the hold. AGENTS.md: a flag never leaves its
   hold by a deploy or by an agent's guess.
2. **Its code is released.** The merge that added the flag is in the commit production serves
   (live OFREP and the last release's commit say it); a flag flipped before its release answers
   nothing. A release-cron app (Bonk Chess) is never released by you: the row waits for the run.
3. **Its cases exist.** `pronto-flags cases <app-dir> <flag>` lists scenarios and unit cases, and
   a `production` scenario needing no sign-in. Off to on with none is refused (`liveWaived` is the
   owner's words, never yours; `--untested` does not stand in for it).
4. **Its prerequisites are on.** The spec's `after: [...]` flags must be on live first, in their
   own push (a push refuses otherwise, naming them). Also what the flip issue names: secrets,
   sidecars and migrations that exist in the project (a deploy never changes behaviour; the flag's
   migrations only add).
5. **A clean diff.** `pronto-flags show <app-dir>` and `pronto-flags drift <app-dir>`: only
   the intended flag moves, and live and spec agree on the rest (an open record PR is not drift).
6. **A good moment.** A weekday daytime, outside a release run, nobody else flipping that app.

## During

1. `pronto-flags push <app-dir> --flip <flag>` (`--flip <flag>=<value>` for a string or number;
   `--stages 5,25,100` for a flag worth a fractional rollout, one flag). Never two flags without
   `--several "<why>"`.
2. The push does the rest and rolls back on its own: it writes for everyone, waits for every
   flagd pod to answer the new value, runs the flag's `production` scenarios, and refuses a green
   run that exercised nothing (vacuous). Read its report: `cases=` says which ran.
3. A failure, a flagd timeout or a vacuous pass restores the previous version and exits non-zero.
   Do not retry in a loop: read the failure, file the bug, leave the row `blocked` with its reason.
4. By hand, the fast way out is always `pronto-flags rollback <app-dir>` (it runs no cases).

## After

1. **Watch.** If the app names `flagsLive.guardrails`, the push holds the window itself (default
   30 min; a breach rolls back, an inconclusive watch leaves the flag on and needs your call). With
   none, watch by hand for the same 30 minutes: the site answers 200, no new prod-watch
   fingerprint or alert for the app, the probe journeys pass, and the flag's business metric (the
   flip issue names it) has not fallen.
2. **Keep or roll back.** Regression: `pronto-flags rollback <app-dir> <version before>`, file a
   bug naming the flag and the reading, set the row `blocked`. Holds: keep it, no ask.
3. **The record.** The push opened `fix/flags-record-<app>` (auto-merge armed); confirm it merged
   and `pronto-flags drift <app-dir>` exits 0. Never admin-merge it.
4. **Write it down.** The queue row says state, time (BRT), the production case's result, the
   watch window's readings and the record PR. Comment the same on the flip issue, and file the
   removal issue for a week on (code first, then the flag; never reuse the name).
5. Next row.
