<!-- devflow:workflow begin -->
<!-- Generated from pronto-plugins devflow/workflow*.cue by `pronto-devflow workflow --full`: the whole text, every state, step, actor, guard and source. Not edited by hand. -->

## The dev flow's rules

### Issue
States, in order: backlog -> refine -> ready -> implementing -> review -> merged -> live -> done.
Ways back: closed: review -> implementing; rolledback: done -> live.
How an issue ends:
- **flip**: the issue names a flag: it ends when the flag is on for everyone (pronto-plugins:devflow/flow.js: "When an issue is Done. With a flag: when the flag is on for everyone")
- **release**: a flagless fix: it ends when it is released (pronto-plugins:devflow/dev-flow.md: "it is released: the release that holds its pull request takes it Merged → Done")
- **merge**: an infra, design or plugins issue: it ends when its pull request merges (pronto-plugins:devflow/dev-flow.md: "its pull request merges (Review → Done): release-cron ships nothing of it")
Where each event takes an issue, by state and how it ends:
- `opened`: backlog/refine/ready/implementing -> review
- `reopened`: backlog/refine/ready/implementing -> review
- `ready_for_review`: backlog/refine/ready/implementing -> review
- `merged`: backlog/refine/ready/implementing/review -> flip: merged, release: merged, merge: done; merged/live -> merge: done
- `closed`: review -> implementing
- `released`: live -> release: done; merged -> flip: live, release: done, merge: live
- `flipped`: merged/live -> done
- `rolledback`: done -> live

Time is work in refine, implementing; wait in backlog, ready, review, merged, live.

Rules:
- an issue never moves back past where it is, but for a pull request closed unmerged (pronto-plugins:devflow/flow.js: "but for the two ways back the flow names: a pull request closed unmerged (back to")
- a flip rolled back puts a Done issue back to Live (pronto-plugins:devflow/flow.js: "and a flip rolled back (back to Live)")
- a cancelled issue is never moved (pronto-plugins:devflow/flow.js: "A cancelled issue is never moved.")
- hooks and verbs move issues, never a hand on the board (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "never move an issue on the board by hand")
- a blocked issue goes back to the Backlog with its question, out of the queue: a queue operation (board.ts move <repo> <KEY> Backlog --why <question>), not an event of the moves table (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "A blocked issue does not hold the queue.")
- an issue with a flag is Done when the flag is on for everyone (pronto-plugins:devflow/flow.js: "When an issue is Done. With a flag: when the flag is on for everyone")
- a flagless fix is Done when it is released (pronto-plugins:devflow/dev-flow.md: "it is released: the release that holds its pull request takes it Merged → Done")
- an infra, design or plugins issue is Done when its pull request merges (pronto-plugins:devflow/dev-flow.md: "its pull request merges (Review → Done): release-cron ships nothing of it")

### Queue
Rules:
- one queue for everyone, and no sprints (pronto-plugins:devflow/dev-flow.md: "**One queue, no sprints** (the owner, 2026-11-17, PRONTO-658).")
- the order in force is the flow's queue.order, filed in this repository, never readiness (devflow/devflow.cue: "We are not making features readiness a FIFO")
- only a bug at a priority of queue.jump jumps; no other issue is ordered by priority (pronto-plugins:devflow/dev-flow.md: "Priority orders nothing else: a P1 feature waits its turn like any other.")
- a P0 starts past the slots, so a full lane still starts it (pronto-plugins:devflow/flow.js: "P0: starts past the slots")
- the lead records the weekly usage at each status check (usage <repo> --used <percent> --resets <time>) and starts nothing above the cap (owner, 2026-12-07: "About token consumption. Fix the pronto-plugins workflow to support what we said here.")
- from each of usage.stages' percents of the weekly limit used, or when the percent used is usage.pace.points ahead of the share of the week elapsed, at most that many engineers are Implementing at once, the feature slots within them; at 0 the SRE and architect lanes start nothing either, a P0 still starts, and work already Implementing is never stopped; with no reading, or one past its reset, there is no cap (owner, 2026-12-07: "About token consumption. Fix the pronto-plugins workflow to support what we said here.")
- at a cap of 0: finish what is running, merge what is ready, keep production watch and releases going (owner, 2026-12-07: "About token consumption. Fix the pronto-plugins workflow to support what we said here.")
- some engineer slots take only feature issues; the rest take any (pronto-plugins:devflow/schema.cue: "How many of the engineer slots take only feature issues")
- one issue at a time in Implementing for each person (pronto-plugins:devflow/dev-flow.md: "**WIP is 1 in Implementing per person**")
- when an engineer's pull request opens, a fresh agent pulls the next issue (pronto-plugins:devflow/dev-flow.md: "an engineer is never idle after one issue: when its pull request opens, or its issue is cancelled,")
- an engineer is never idle while the queue holds work (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "No idle engineer, ever.")
- an issue that waits longer than queue.starvingDays in Ready is starving, and status says so (pronto-plugins:devflow/dev-flow.md: "`queue.starvingDays` (default 3) is how long an issue may wait in Ready before `starving:` names it.")
- an on-hold issue is skipped by the queue and returns to its place when the label is lifted (owner, 2026-12-04: "the queue skips an issue labelled on-hold; lifting the label returns it to its place")
- a session starts its next key in a fresh branch while its pull request waits on checks (owner, 2026-11-16: "We don't want idle engineers. Never. While a PR waits on checks the session starts its next key in a fresh branch, and returns to the PR only if a check fails.")
- flags are flipped oldest first, one at a time (owner, 2026-11-15: "I want to keep a FIFO policy for flags: oldest first, one at a time.")
- pending flags are listed oldest added first, ties by app and flag, so the next to flip is the head (owner, 2026-11-15: "I want to keep a FIFO policy for flags: oldest first, one at a time.")
- the claim names the session, so status sees who holds each key and who is idle (owner, 2026-12-04: "measure each stage; never idle engineers")

### Lane (one session's turn)
- **idle**: a free slot and no key: the session pulls the first issue of its queue. Next: implementing. (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "No idle engineer, ever.")
- **implementing**: one key being built in a branch named for it, its slot taken. Next: prWaiting | blocked | stuck. (pronto-plugins:devflow/dev-flow.md: "**WIP is 1 in Implementing per person**")
  1. **branch** (agent): a worktree of its own and a branch for the key, the lane's Implementing slot taken. When: the first step once the session has pulled the key. Next: design | build. (AGENTS.md: "Commit from a git worktree of your own, never in the shared checkout")
  2. **design** (architect, opus): an Opus architect gives the approach, the files and interfaces, the risks and the checks. When: before the change is written. Next: build. (AGENTS.md: "Opus designs before a change and runs the local review passes.")
  3. **build** (engineer, code-route): local-executor or Sonnet, as code-route picks, writes the change, after reading the app's AGENTS.md and the docs its 'Read before' table names for this change: app facts in CUE emitted by `generate`, tests as cases or scenarios, behaviour behind a flag with its cases. When: after the design, and again whenever a gate or a reviewer confirms a problem. Next: local-gate. (AGENTS.md: "`local-executor` writes every code change, a release's bug included")
     - read the app's own AGENTS.md before changing it (AGENTS.md: "Before changing an app, read its own `AGENTS.md`.")
     - app facts are written once in CUE and emitted by `generate` (AGENTS.md: "Design is CUE. What an app *is*")
     - a test is a case or a scenario, never code (AGENTS.md: "Tests are data. A unit test is a case in `tests/unit/*.cue`")
     - a change in behaviour merges behind a flag, off where released and on at hand (AGENTS.md: "`default: false` where the app is released, `local: true` at hand")
     - the flag's cases, with its `production: true` scenario, come in the same change (AGENTS.md: "The pull request that adds a flag adds its cases, never later")
  4. **local-gate** (agent): in the app's folder through tests/slot.ts: `generate`, then `git add` what it wrote, `lint`, `test` with `UNIT_ALL=1`. When: after the change is written, before it is pushed. Next: open-draft | build. (AGENTS.md: "Never hand-edit a generated file; `git add` what `generate` wrote before you run `test`.")
     - GitHub runs the gate (`generate`, `lint`, every unit suite) on the pull request (AGENTS.md: "GitHub runs the gate (`generate`, `lint`, every unit suite)")
     - the final gate before a merge runs with `UNIT_ALL=1` (docs/history/agent-rules.md: "final gate before a merge runs with `UNIT_ALL=1`")
     - `integrate@host` is optional, to check a running stack before pushing (AGENTS.md: "To check a running stack before pushing, use `deno run -A tests/slot.ts ./saytw integrate@host`; merging doesn't require it.")
     - a change that adds or changes a scenario runs it locally first, `INTEGRATE_LOCAL_DRIVERS=all deno run -A tests/slot.ts ./saytw integrate@local` (aprende: `integrate@host`), and says so in its description (AGENTS.md: "A pull request that adds or changes a scenario runs it locally first, `INTEGRATE_LOCAL_DRIVERS=all deno run -A tests/slot.ts ./saytw integrate@local` (aprende: `integrate@host`), and says so in its description")
  5. **open-draft** (agent): push and open a draft with the key in its title; the issue moves to Review. When: once the local gate passes. Next: pre-review. (AGENTS.md: "The title starts with the issue's key (`PRONTO-n: ...`).")
     - a draft is asked for the Opus pass with pronto's Codex prompts before it is marked ready (pronto-plugins:devflow/dev-flow.md: "which a draft is asked for before it is marked ready")
     - an opened pull request moves its issue to Review (pronto-plugins:devflow/dev-flow.md: "PR opened or reopened | item → Review")
  6. **pre-review** (reviewer, opus): an Opus review and an Opus pass with pronto's Codex prompts on the draft; the opus-review marker is posted once and the codex-pre marker for its head, and what the reviews confirm is fixed, back to build. When: while the pull request is a draft. Next: ready | build. (AGENTS.md: "Run its Opus review, then open it ready for review")
     - the pull request carries a passing opus-review marker before it merges, for its head or, on the owner's own pull request only, an earlier one: one Opus code review a pull request (pronto-plugins:devflow/dev-flow.md: "no passing `<!-- opus-review: <sha40> code=pass security=pass|n/a -->` marker on this pull request, for its head or, on the owner's own pull request only, any earlier head of it")
     - the Opus pass with pronto's Codex prompts leaves the codex-pre marker (pronto-plugins:devflow/dev-flow.md: "the record of an Opus pass with pronto's Codex prompts")
  7. **ready** (agent): mark it ready for review and arm auto-merge, unless it is held or stacked; the lane then starts its next key in a fresh branch. When: once the opus-review marker (any head on the owner's own pull request, the head's on any other author's) and the codex-pre marker for the head are posted. Next: the lane's next key. (AGENTS.md: "then open it ready for review and arm auto-merge (never arm a held or stacked one)")
  Exits from any step: blocked | stuck.
- **prWaiting**: key K is in Review on its checks and the next key K2 is Implementing in a fresh branch. Next: prRed | implementing | prWaiting. (owner, 2026-11-16: "We don't want idle engineers. Never. While a PR waits on checks the session starts its next key in a fresh branch, and returns to the PR only if a check fails.")
- **prRed**: a check of K failed: the session returns to K's pull request until it is green. Next: prWaiting | implementing. (owner, 2026-11-16: "We don't want idle engineers. Never. While a PR waits on checks the session starts its next key in a fresh branch, and returns to the PR only if a check fails.")
- **blocked**: the key waits on the owner: it goes back to the Backlog with the question, and the session pulls again. Next: idle. (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "A blocked issue does not hold the queue.")
- **stuck**: a key holding a slot that no work moves: no pull request and no recent commit, or a red or unarmed pull request. Next: implementing | prRed. (pronto-plugins:devflow/flow.js: "Why an issue holding a slot (Implementing or Review) is stuck")

Rules:
- a red check sends the session back to that pull request until it is green (owner, 2026-11-16: "We don't want idle engineers. Never. While a PR waits on checks the session starts its next key in a fresh branch, and returns to the PR only if a check fails.")
- one issue, one agent: the next issue goes to a fresh agent with a short brief, and so does the next pull request to a reviewer; the slot is filled by a fresh agent, not by the same session, and only within the usage cap (this narrows the fresh branch rule) (owner, 2026-12-07: "About token consumption. Fix the pronto-plugins workflow to support what we said here.")
- an agent whose context passes usage.contextTokens commits, writes a short handoff and ends; a fresh one continues (owner, 2026-12-07: "About token consumption. Fix the pronto-plugins workflow to support what we said here.")
- an agent waits for a test or a check with one background command that ends when it does, never by polling (owner, 2026-12-07: "About token consumption. Fix the pronto-plugins workflow to support what we said here.")

Never:
- starting a newer key while an older one waits at the head of the queue (pronto-plugins:devflow/dev-flow.md: "pulls the oldest filed")
- two keys Implementing at once for one person (pronto-plugins:devflow/dev-flow.md: "**WIP is 1 in Implementing per person**")
- idling with Ready work in the queue and a free slot (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "No idle engineer, ever.")
- waiting for the owner to start work (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "Never leave a slot empty")
- next and close: there are no sprints to advance or end (pronto-plugins:skills/pronto-sprint-plan/SKILL.md: "`next` and `close` are gone: they print what")

### Pull request
States, in the order their guards are tried:
- **merged**: merged: nothing left to do (docs/history/agent-rules.md: "requests are never reverted on their own.")
- **closed**: closed without merging (docs/history/agent-rules.md: "automerge, or closes the pull request with the reason")
- **draft**: a draft holds it: automerge never takes it. Next: pre-review | ready | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (docs/history/agent-rules.md: "A draft or a `no-automerge` label")
- **labelled**: the no-automerge label holds it. In bsoneca/pronto ci, which main requires, fails while it is on: every ci run reads the label in its last step, and putting it on or taking it off starts a ci run of its own (ci's hold). Next: disarm | lead-merge (lead) | wait-ci (lead) | fix-ci | merge-main | retarget | remove-label | wait | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (.github/workflows/ci.yml: "ci, which main requires, fails while the pull request carries the label")
- **stacked**: its base is not main: stacked pull requests merge base first. Next: hold-it | wait-base | retarget | new-head | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (docs/history/agent-rules.md: "Stacked PRs merge base first, then the next is retargeted to main and gets a new head")
- **conflict**: it conflicts with main. Next: merge-main | regenerate | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (docs/history/agent-rules.md: "merges main in, generates and pushes")
- **checking**: ci or gate has not finished on this head. Next: wait | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: automerge. (docs/history/agent-rules.md: "both to pass the head, saying on the pull request what it waits for")
- **codex-strict**: a Codex P1 on a PR that touches .github/: in bsoneca/pronto ci keeps it at round 1, so every P1 blocks on every push. Next: split-github | push-fix | file-p2 | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (owner, 2026-12-09: "model Codex rounds in the state machine: a PR touching .github/ stays at round 1; split it out (owner: "Yes, write it")")
- **codex-triage**: a Codex review failed this head past round 2: only P1s that are real defects in lines it changes. Next: push-fix | link-followup | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (docs/history/agent-rules.md: "Past round 2 (the owner, 2026-11-22 07:55 BRT) a pull request fixes only P1s that are real defects")
- **codex-fix**: a Codex review failed this head: a P1 to fix. Next: push-fix | file-p2 | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (docs/history/agent-rules.md: "A scanner finding or a Codex P1 fails `ci`, so a pull request goes")
- **red**: a check failed on this head. Next: push-fix | allowlist-with-reason | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (docs/history/agent-rules.md: "and fixes what fails: a conflict")
- **held**: automerge holds it for this head: the workflow gate changed. Next: admin-merge (agent) | admin-merge-yes (agent) | review-first (agent) | ask-owner (owner) | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: owner. (docs/history/agent-rules.md: "is held by automerge, except one that only moves")
- **automerge-stuck**: ci and gate passed more than 60 minutes ago and it is not merged. Next: fix-automerge | close-with-reason | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: agent. (owner, 2026-12-04: "automerge-stuck after 60 minutes of green")
- **green**: ci and gate passed the head: automerge merges it. Next: wait | retitle (agent) | run-scenarios (agent) | add-cases (agent). Default actor: automerge. (docs/history/agent-rules.md: "both to pass the head, saying on the pull request what it waits for")

Reported by `pronto-devflow prstate` before it merges, the agent's duty and no gate automerge enforces:
- **opus-review**: no passing opus-review marker on this pull request, from the owner, a member or a collaborator (the newest decides; an earlier head's counts only on the owner's own pull request, any other author's needs the head's; one Opus review a pull request): the agent posts it after its one Opus review; status reports it, automerge does not check it (owner, 2026-12-04: "the Opus marker is reported by status, not enforced by automerge")
- **pre-review**: no passing codex-pre marker for this head's full SHA from the owner, a member or a collaborator (the newest decides): the agent runs an Opus pass with pronto's Codex prompts (.github/codex-review/practices.md and security.md) and posts <!-- codex-pre: <head sha40> practices=pass security=pass -->; status reports it, nothing blocks the merge (owner, 2026-12-09: "model Codex rounds in the state machine: a PR touching .github/ stays at round 1; split it out (owner: "Yes, write it")")
- **p2-unfiled**: a Codex P2 has no reply line p2: PRONTO-n <reviewer>: <file>:<line>: a P2 never fails ci, the agent files it as an issue and replies with its key; status reports it, automerge does not check it (docs/history/agent-rules.md: "Codex P2 never fails `ci`: the pull request's agent files it as an issue and replies on the")
- **auto-merge-unarmed**: auto-merge is not armed: the agent arms native auto-merge with gh pr merge <n> --auto --squash on a pull request into main that carries no no-automerge label, the owner's choice; status reports it. It is not armed on a pull request held for a no-automerge label, a fork or the gate's files. A hold goes on an armed pull request in order: disarm it first (gh pr merge <n> --disable-auto), then add the no-automerge label, so native auto-merge is off before the label lands and no green check merges the pull request natively once it is on; between the disarm and the label, the automerge sweep can still merge a pull request whose checks passed, since it needs no arming. In bsoneca/pronto ci also fails while the label is on (labelled), and the label starts the automerge sweep (automerge-signal), which disarms native auto-merge on every pull request it holds for the label, a fork, the gate's files (while ci still runs too), a case fold under apps/ or a ci run of another base (owner, 2026-12-05: "agents can trigger auto merge")
- **armed-off-main**: auto-merge is armed on a pull request into a branch other than main (a stacked one): GitHub could merge it there before it is checked against main. The agent disarms it (gh pr merge <n> --disable-auto) and arms it only once it is retargeted to main (owner, 2026-12-05: "agents can trigger auto merge")
- **round-warn**: Codex reviewed 5 or more heads of this pull request: it keeps going round; status warns, nothing blocks the merge (owner, 2026-12-04: "no Codex round cap; status warns from round 5")

Never:
- admin-merge unless a held guard holds: the owner's own pull request touching only .github/, or a held one with the owner's yes recorded for this head; either way ci and gate success, base main, Opus code and security passes (docs/history/agent-rules.md: "An agent never merges by hand with `--admin`, not even while")
- reverting a merged pull request: it is fixed forward (docs/history/agent-rules.md: "requests are never reverted on their own.")
- adding the no-automerge label to a pull request whose native auto-merge is armed: disarm it first (gh pr merge <n> --disable-auto), then add the label (owner, 2026-12-05: "agents can trigger auto merge")

### Release
gap: 120 min · driver lease: 30 min
- **waiting-gap**: 2 h after the last run ended, released or failed, and no run is due: nothing starts. Next: fetching | paused. (docs/release-cron.md: "the next, for ever (`gap: 120`")
- **fetching**: a run is due: it releases main as it fetches it, never an older commit. Next: rehearsing | failed | waiting-gap | fetching. (docs/release-cron.md: "which releases main as it fetches it (never an older commit)")
- **rehearsing**: the rehearsal runs on a slot of the pool (and the preview beside it); its exit status gates the release. Next: releasing | failed. (docs/release-cron.md: "Its exit status gates the production release")
- **releasing**: release, then confirm: the app's release command is run by the loop alone, and a change reaches production when its run releases it. Next: released | failed. (docs/history/agent-rules.md: "main and its run releases it.")
- **released**: production serves the commit: the release's record is made, and the gap starts. Next: waiting-gap. (pronto-plugins:release-cron/README.md: "its GitHub Release is made (`release-notes/release-notes.ts <app> publish <revision>`)")
- **failed**: the run failed: before its release step (a rehearsal, preview or android failure, a run that ended before its slot) nothing was released; at or after the release or confirm phase the new revision may already be serving, so check which revision is serving before saying what is live. The failure's fix is the first work of the agent that fixes it; the next run waits the gap, or starts at once when main moves past the failed commit by a change that concerns the failure. Next: waiting-gap | fetching. (docs/history/agent-rules.md: "A failed release's fix is the first work of")
- **paused**: the owner paused release-cron (the file `paused`): a run that starts skips, and says so. Next: waiting-gap | fetching. (docs/release-cron.md: "a paused run started by `cd` skips, and says so in the job's summary.")

- Driver: the lead session starts the runs while `driver` was touched within 30 min, else the cd workflow does; a stale lease hands the runs back by itself (docs/history/agent-rules.md: "fresh `driver` lease in its state dir (touched within 30 min)")

Rules:
- only the loop releases an app that has a release_cron.cue (docs/history/agent-rules.md: "An app with a `release_cron.cue` is released only by its release-cron run")
- an agent never runs release@gcp or release@k8s for such an app (docs/history/agent-rules.md: "it never runs `release@gcp` or `release@k8s` for that app")
- nor --rc, --preview=rc or a rollback by hand: a change reaches production once it is on main and its run releases it (docs/history/agent-rules.md: "never `--rc`, `--preview=rc` or a rollback by hand")
- a release is only of main, as the run fetches it (docs/release-cron.md: "which releases main as it fetches it (never an older commit)")
- a run starts 2 h after the last one ended, released or failed (gap: 120) (docs/release-cron.md: "the next, for ever (`gap: 120`")
- one release per app at a time; apps release in parallel (docs/history/agent-rules.md: "Releases of different apps run in parallel")
- the rehearsal's exit status gates the release: a failed rehearsal never releases (docs/release-cron.md: "Its exit status gates the production release")
- a failed release's fix is the first work of the agent that fixes it (docs/history/agent-rules.md: "A failed release's fix is the first work of")
- a failed release's fix must be high priority for the release engineer: filed as a P1 bug, which jumps the queue (docs/history/agent-rules.md: "Fixes from production deploy must be high priority for")
- a release that must not wait, or must not happen, is the owner's call, made by pausing release-cron, never by racing it (docs/history/agent-rules.md: "A release that must not wait, or must not happen, is the user's")
- a flaky scenario is a bug fixed at its cause: a retry, a longer timeout or a fixed sleep is not a fix (docs/history/agent-rules.md: "A flaky scenario is a bug in the app or the harness, fixed at its cause")
- an ordinary scenario failure is not retried (no RETRY_FAILED): one failure fails the pass; only a wedged browser is run again (docs/release-cron.md: "hand, retries an ordinary scenario failure (no `RETRY_FAILED`): one failure fails the pass; only a wedged browser is run")
- after a failed release, at or after the release or confirm phase the new revision may already be serving: check which revision is serving before saying what is live (docs/release-cron.md: "What is serving is that ref, and empty when there is none")
- a failed run's next run starts at once, without the gap, when main moves past the failed commit with a change that concerns the failure (docs/release-cron.md: "retried without the gap only when main's change since its commit touches what the failed checks read")

Never:
- release@gcp, release@k8s, --rc, --preview=rc or a rollback by hand for an app the loop releases (docs/history/agent-rules.md: "never `--rc`, `--preview=rc` or a rollback by hand")
- racing the loop to release sooner (docs/history/agent-rules.md: "A release that must not wait, or must not happen, is the user's")
- releasing a commit that is not main's as fetched (docs/release-cron.md: "which releases main as it fetches it (never an older commit)")
- two releases of one app at once (docs/history/agent-rules.md: "A brief to another agent says "one release per app", never "one release at a time".")
- a retry, a longer timeout or a fixed sleep as the fix of a flaky scenario (docs/history/agent-rules.md: "A flaky scenario is a bug in the app or the harness, fixed at its cause")

Bisect of a failed release:
- **skipped**: flags, time or the machine's load decide the failure: no commit is named, and why is recorded before the first check (docs/release-cron.md: "It records why in `bisects.jsonl` and stops, before its first check.")
- **running**: checks run at the lowest priority, one bisect at a time; it yields to any release-cron run that takes the run's lock, keeping its verdicts. Next: skipped | running | cloud-only | inconclusive | culprit. (docs/release-cron.md: "it yields to any release-cron run that takes the run's lock")
- **cloud-only**: the check passes on the failing commit: a release failure only the cloud shows, nothing is bisected and the range is told to the lead (pronto-plugins:release-cron/README.md: "A release failure that passes there shows only in the cloud: nothing is bisected and the range is told to the lead.")
- **inconclusive**: a check that judged nothing is written down and the run stays open for the next bisect, twice. Next: running | stopped. (pronto-plugins:release-cron/README.md: "the third inconclusive check records the bisect as stopped, no commit named.")
- **stopped**: the third inconclusive check of a run: the bisect is stopped and no commit is named (pronto-plugins:release-cron/release-cron.ts: "the third inconclusive check of run")
- **culprit**: a merge is named and its pull request told once per culprit (pronto-plugins:release-cron/README.md: "The culprit is mapped to its pull request (`Merge pull request #N from …`, or a squash's trailing `(#N)`)")

- a culprit is told once on its pull request (pronto-plugins:release-cron/README.md: "Once per culprit.")
- a rehearsal that gave no verdict (exit 3, 124 or 128 and above), or one ended past its ceiling as `hung`, ends the run as such and is never bisected (pronto-plugins:release-cron/README.md: "A rehearsal that gave no verdict (exit 3, 124 or 128 and above) ends the run as")

Never:
- reverting a merged pull request, from a bisect or on its own (pronto-plugins:release-cron/README.md: "bisect never reverts a merged")
- releasing from a bisect (pronto-plugins:release-cron/README.md: "it never reverts, never releases and never calls `release@gcp`.")
- release@gcp from a bisect (pronto-plugins:release-cron/README.md: "it never reverts, never releases and never calls `release@gcp`.")
- holding a release up: the bisect yields to any run (docs/release-cron.md: "A bisect never holds a release up")

Record steps after a release:
- **notes**: the app's release notes are published as a GitHub Release (`published` or `failed (exit N)`). Ends: published | failed. (pronto-plugins:release-cron/README.md: "records `notes` (`published` or `failed (exit N)`) and its outcome never changes with it.")
- **maps**: when the app has pronto-errors, its source maps are sent to GlitchTip (`sent` or `failed (exit N)`). Ends: sent | failed. (pronto-plugins:release-cron/README.md: "The run records `maps` (`sent` or `failed (exit N)`)")
- **board**: the dev flow's board is told: the app's Merged issues the release holds go Live, a flagless fix Done (`board told` or `board failed`). Ends: told | failed. (docs/release-cron.md: "The run's line says `board told` or `board failed")
- **announced**: the GitHub Release tagged <app>/<revision> on the released commit. Ends: announced. (docs/release-cron.md: "Each release that goes live gets a GitHub Release, tagged `brawl-chess/<revision>` on the released")

Rules:
- no record step changes the release's outcome: a board that cannot be reached, notes or maps that fail leave it released (docs/release-cron.md: "a board that cannot be reached never changes the run's outcome")
- a tag or a Release is never deleted or moved (pronto-plugins:release-notes/README.md: "A tag or a Release is never deleted or moved.")
- a failed record is repaired by hand: re-running publish is safe, and an existing Release is edited, not remade (pronto-plugins:release-notes/README.md: "A re-run is safe: a")

### Notify routes
- **automerge**: event: automerge holds, conflicts or retargets a pull request · told: the PR's agent · via: PR comment `<!-- automerge: key-sha8 -->` · once per: once per head · closed by: a new head or the merge (owner, 2026-12-04: "the owner is told outcomes and asks, never progress")
- **codex**: event: Codex finds a P1 or a P2 on a pull request · told: the PR's agent · via: the one Codex comment · once per: edited each push · closed by: P1 fixed; P2 replied with its key (docs/history/agent-rules.md: "Codex P2 never fails `ci`: the pull request's agent files it as an issue and replies on the")
- **releaseCulprit**: event: a release fails on a culprit, a flake or a new feature · told: the author's session, else the lead · via: PR comment and notes file, with a toast · once per: once per culprit · closed by: the fix PR merged (owner, 2026-12-04: "the owner is told outcomes and asks, never progress")
- **releaseFailed**: event: a release fails with no culprit · told: the lead · via: notes file · once per: once per run · closed by: the fix-first issue (owner, 2026-12-04: "the owner is told outcomes and asks, never progress")
- **criticalAlert**: event: a CRITICAL alert opens or closes · told: the owner's phone · via: ntfy, `<display name>: <state>` only · once per: once per id:state · closed by: none (pronto-plugins:alerts/README.md: "The phone is told only `<display name>: <state>`, for the severities in `push` (CRITICAL by default).")
- **alertBug**: event: an alert is classified as a bug · told: the lanes · via: board bug · once per: once per policy and class · closed by: the issue is Done (pronto-plugins:devflow/README.md: "each is filed once as a bug")
- **buzz**: event: a PR opens, merges or closes, a release confirms, a flag flips or rolls back, an alert bug is filed, or an upstream PR opens (prOpened, prMerged, prClosed, released, flipped, rolledback, alertBug, upstreamPr); the hooks call it from PRONTO-3399 on, nothing calls it yet · told: the community and peer bots · via: the Buzz channel routed in devflow.cue `buzz.routes` · once per: once per hook run · closed by: none (owner, 2026-12-09: "I build a community on buzz. How can we make a plugin that our development process post there.")
- **stuck**: event: an idle session, a forgotten PR or a stuck issue · told: that session, else a new session · via: SendMessage · once per: once per status pass · closed by: a pull, a push or a move (owner, 2026-12-04: "the owner is told outcomes and asks, never progress")
- **loopReport**: event: a loop pass reports · told: the owner · via: chat, "Do not wait for an answer." · once per: once per pass · closed by: none (owner, 2026-12-04: "the owner is told outcomes and asks, never progress")
- **ownerAsk**: event: the owner must say yes · told: the owner · via: chat naming the PR, its head and its diff, and the PR comment `<!-- owner-ask: <kind> <sha40> -->` · once per: once per ask and head · closed by: a settle marker `<!-- owner-yes: <kind> <sha40> -->` posted after the owner's yes in chat; a push voids it (docs/history/agent-rules.md: "owner's (every agent's) agent asks the owner in chat, naming it, its head SHA and its workflow")

Rules:
- a loop report is told in chat and never waits for an answer (owner, 2026-12-04: "the owner is told outcomes and asks, never progress")

Owner ask: marker `<!-- owner-ask: <kind> <sha40> -->` · settled by `<!-- owner-yes: <kind> <sha40> -->` · kinds: collaborator-merge, delete-secret, framework-pin, held-file, live-waived, node-first-apply, pause-release, unpark-app · never asked: flips, starting work, held flags
Rules:
- the owner is told outcomes and asks, never progress: a flip, the start of work and a held flag are never asked (owner, 2026-12-04: "the owner is told outcomes and asks, never progress")
- a held file is asked in chat, naming the PR, its head SHA and its diff, and merged only on the yes for that head (docs/history/agent-rules.md: "owner's (every agent's) agent asks the owner in chat, naming it, its head SHA and its workflow")
- the owner-yes marker is posted only after the owner's yes in chat for that ask, with the owner's exact words quoted on the next line (`> ...`), never on an agent's own judgment (docs/history/agent-rules.md: "owner's (every agent's) agent asks the owner in chat, naming it, its head SHA and its workflow")
- a push after the yes needs a new one (docs/history/agent-rules.md: "a push after the yes needs a new one.")
- the owner's yes is standing for the owner's own pull requests held only because they change files under .github/; any other held file still needs a yes for that head (docs/history/agent-rules.md: "yes is standing for the owner's own pull requests held only because they change files under .github/")

### Alerts and errors
Incident (Cloud Monitoring):
- **unavailable**: the read failed (a 401, a 403, a 5xx): nothing is known, which is not that nothing is wrong. Next: none | open. (pronto-plugins:devflow/README.md: "a 401 or 403 is `alerts: unavailable (...)`, never none")
- **none**: the read answered and holds no incident. Next: open. (pronto-plugins:devflow/README.md: "a 401 or 403 is `alerts: unavailable (...)`, never none")
- **open**: an incident Cloud Monitoring opened, one line an id and state in the inbox. Next: noise | bug | filed | fixed | closed. (pronto-plugins:alerts/README.md: "Cloud Monitoring opens an incident when one of an app's policies fires and closes it when it stops.")
- **noise**: classified as no bug: nothing is filed. Next: closed. (pronto-plugins:devflow/README.md: "`alerts.ignore` lists `app` or `owner` labels whose policies are never filed.")
- **bug**: classified as a bug (stale, outage or flapping) and not on the board: it is filed, once. Next: filed. (pronto-plugins:devflow/README.md: "each is filed once as a bug")
- **filed**: a board issue holds it; its incident closing does not close the issue (owner question 7, open). Next: fixed | filed. (pronto-plugins:devflow/README.md: "and a board check comes before every filing.")
- **fixed**: the bug's issue is Done; the policy firing again after that is a recurrence: open again, filed again (alerts.ts). Next: open | bug. (pronto-plugins:devflow/README.md: "each is filed once as a bug")
- **closed**: the incident closed before anything was filed for it: only a fact (pronto-plugins:alerts/README.md: "Cloud Monitoring opens an incident when one of an app's policies fires and closes it when it stops.")

Rules:
- an incident closing does not close its issue (owner question 7, open: nothing closes it on its own) (pronto-plugins:devflow/README.md: "and a board check comes before every filing.")
- a policy that fires again after its issue is Done is a recurrence: it is filed again, as a new bug, once a complete run has seen it clear (pronto-plugins:devflow/README.md: "once a complete run has seen it clear, firing again files a new bug")

Never:
- reading a 401 or a 403 as none (pronto-plugins:devflow/README.md: "a 401 or 403 is `alerts: unavailable (...)`, never none")
- filing without a board check first (pronto-plugins:devflow/README.md: "and a board check comes before every filing.")
- filing an incident's bug twice (pronto-plugins:devflow/README.md: "each is filed once as a bug")
- telling the phone more than the display name and the state (pronto-plugins:alerts/README.md: "The phone is told only `<display name>: <state>`, for the severities in `push` (CRITICAL by default).")
- counting a redelivered line twice (pronto-plugins:alerts/README.md: "the readers keep one per `id:state`")
- the watcher fixing what it finds (docs/history/agent-rules.md: "A watcher never fixes what it finds: it reports it, and the fix goes")

Fingerprint (production error logs):
- **seen**: prod-watch's report holds it, new, regressed or rising, and nobody has judged it. Next: noise | filed. (pronto-plugins:prod-watch/README.md: "or **rising** (open, 5 times or more this run and over twice its rate so far)")
- **noise**: not a bug: a CUE rule with its reason and a case, or a one-off marked with its reason (pronto-plugins:prod-watch/README.md: "A noise rule says, in CUE, a line that is not a bug and why; a case proves it on the line it was")
- **filed**: a bug with an issue on the board, once; its reproducing case is not written yet. Next: testFirst. (pronto-plugins:skills/pronto-prod-watch/SKILL.md: "reproduce it as a test case (tests are data: a case in the app's `tests/unit/*.cue`)")
- **testFirst**: its case is written and fails; the fix is not merged. Next: fixMerged. (pronto-plugins:skills/pronto-prod-watch/SKILL.md: "reproduce it as a test case (tests are data: a case in the app's `tests/unit/*.cue`)")
- **fixMerged**: the fix is merged and no release since has carried it: never fixed before a release. Next: fixed | regressed. (pronto-plugins:skills/pronto-prod-watch/SKILL.md: "never release; release-cron does")
- **fixed**: the serving revision contains the fix commit, and the fingerprint's last is before that release; observable approximation: a release at or after the fix merged (release time >= fix time stands in for "the release's revision contains the fix"). Next: regressed. (pronto-plugins:skills/pronto-prod-watch/SKILL.md: "stopped (its `last` is before that time, or the new revision never has it)")
- **regressed**: seen again after the release, on the running revisions: still there, the fix goes again through its case (prod-watch's own `regressed` is a fingerprint marked fixed and seen after the mark; here it also names one a release did not fix). Next: testFirst. (pronto-plugins:prod-watch/README.md: "A fingerprint whose **last** is after that time and whose revisions are the running ones")

Never:
- the watcher fixing what it finds (docs/history/agent-rules.md: "A watcher never fixes what it finds: it reports it, and the fix goes")
- a noise mark without its reason (pronto-plugins:prod-watch/README.md: "is marked in the ledger with its reason.")
- a noise rule without a case that proves it (pronto-plugins:prod-watch/README.md: "A noise rule says, in CUE, a line that is not a bug and why; a case proves it on the line it was")
- a fix before the case that reproduces it (pronto-plugins:skills/pronto-prod-watch/SKILL.md: "reproduce it as a test case (tests are data: a case in the app's `tests/unit/*.cue`)")
- calling it fixed before a release, or while its last is after the release (pronto-plugins:skills/pronto-prod-watch/SKILL.md: "stopped (its `last` is before that time, or the new revision never has it)")
- releasing from the watch (pronto-plugins:skills/pronto-prod-watch/SKILL.md: "never release; release-cron does")
<!-- devflow:workflow end -->
