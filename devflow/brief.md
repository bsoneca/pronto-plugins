# devflow brief

## What devflow is today

devflow is the team's working flow, written as CUE state machines and run by one CLI:
- `workflow.cue` covers issues, the Ready queue and lanes.
- `workflow_pr.cue` covers pull requests: their states, next steps and what must be settled before merge.
- `workflow_release.cue` covers release-cron runs.
- `workflow_notify.cue` and `workflow_alerts.cue` cover owner asks, alerts and prod-watch fingerprints.

Every rule quotes its source: a file, or the owner's dated words. `flow.js` runs the machines, and `board.ts` is the CLI. Its verbs are `status`, `start`, `pull`, `move`, `file`, `wait`, `approve`, `suggestion`, `flow`, `prs`, `prstate`, `flags` and `alerts`. `flow --html` draws the stage dashboard.

**What the machines don't do yet:**
- They judge each item only as it stands now. They keep no history.
- No screen says *whose move it is*.
- Metrics exist for issues only. For pull requests, nothing records how long one sat in each state. For release runs, nothing reads `runs.jsonl` against the machine.

The owner asks "status of the merge queue" many times a day, and "why is X stuck" when something stalls. Today each answer is assembled by hand from `gh`, the board and comments.

**Adoption:**
- bsoneca/pronto#2229 puts the generated rules into pronto's AGENTS.md and checks them in ci.
- Sessions get the verbs only after a pronto-plugins release that ships `devflow/`. The installed plugins today are pronto 1.20.0 and pronto-studio 0.4.0, and neither ships it.

## The sprint: metrics, debug and optimize the flow

**Goal (the owner, 2026-12-05):** "build the interface to have metrics, debug and optimize the development flow."

**Primary surface:** the terminal verb the lead runs. `--json` from that verb feeds the other two surfaces, the `flow --html` page and an MCP tool, so nothing is built twice. Every screen opens with a verdict and a name, not a table. Times are shown in BRT.

**Data rule:**
- A derived, disposable event log keyed by `machine|id|at|to`, with CUE as its schema. It is never a new source of truth.
- It stores fact values and ids only, never comment bodies or titles.
- History that can't be recovered (`conflict`, holds from before their markers existed) is shown as unknown, never guessed.

### Change 1: `now` and `why` (useful on its own)

`board.ts now <repo>` answers "what's blocking merges, whose move is it":
- It covers the open pull requests of pronto and pronto-plugins, grouped by PR-machine state.
- It opens with one verdict line: "N merging by themselves, M need someone; idle: …".
- Then it shows one row per PR that needs someone: `repo#n`, state, time in that state, actor, and the first `next:` step.

`board.ts why <owner/repo#n | KEY>` answers "why is X held or stuck":
- For a pull request: its facts, its state, the guard that matched, its steps, and what blocks each before-merge item.
- For an issue: its state and age, which `stuckOf` cause applies, and its moves with BRT times, followed by `why` for each of its open PRs.

**Machine changes:**
- Every PR **step** names its **actor**: agent, lead, owner, automerge or Codex. A state may carry a default actor, which a step without one falls back to, and which applies to a state with no steps.
- `prState` returns the actor of the first step that matches, else the state's default. For example, a `held` PR's `admin-merge`, `admin-merge-yes` and `review-first` belong to the agent, and only `ask-owner` belongs to the owner.
- `prState` and `#Derive` return `guard`, the index of the matched `when`, and `blockedBy`.

**Oracle:** `prCases` gains `actor` and `guard` in `want`, checked by `cue vet`. They cover a held PR with the owner's yes (agent) and one without it (owner). The unit suite runs the same cases through `prState`.

**Done when:** acceptance lines FLOW-1 to FLOW-7, FLOW-10 and FLOW-11 hold against live data.

### Change 2a: the event schema and PR replay

- `events.cue` defines `#Event: {machine, id, at, from, to, guard?, facts?, src}`. For a PR, `facts` reuses `#Facts`.
- A pure `prReplay(timeline)` rebuilds a pull request at each point in its timeline (commits, check runs, comments, labels, auto-merge events), runs `prFactsOf` and `prState` on it, and emits an event on each state change.
- `board.ts events <repo> [--days] --machine pr` prints the log, and `why` gains each pull request's history.

**Oracle:** CUE cases built from fixed timeline fixtures, including a Codex round 2, then red, then green. A replay must end in `merged`, and replaying twice must give the same events.

### Change 2b: issue and release events

- Issue events come from Plane's `stateMoves`, and release events come from `runs.jsonl`.
- Each source's `facts` has a closed CUE schema. A case with free text, such as a `why` shell line or a title, must fail to vet.

**Oracle:** fixture cases for both sources, plus the rejecting case.

**Cost bounds:**
- Pull request replays are cached by number and `updatedAt`, and a merged one is replayed once.
- Plane reads stay within its retry budget, and `--days` bounds the backfill.

### Change 3: metrics for every machine

- `machineStats(events, machine)` generalizes `flowStats`. It reports:
  - p50 and p85 time in each PR state;
  - Codex rounds per pull request;
  - the share of pull requests that go red, and how long they take to fix;
  - throughput and WIP per lane;
  - release outcomes by cause, and time per release step.
- `flow --html` gains a verdict-first header, PR and release panels, and a lead time broken into stages: Ready wait, then work, then PR states, then the release gap, then the release run. These are read beside pronto's DORA numbers (`tools/metrics/dashboard.ts --json`), never copied from them.
- A comparison of this window with the last one says "too few to compare" below a sample floor.

**Oracle:** unit cases on fixed event fixtures, plus `flowHtmlChecks` extended to cover the new panels (no script tag, no external asset).

**Done when:** FLOW-8, FLOW-9 and FLOW-12 hold.

### Change 4a: bottlenecks

Bottlenecks are ranked by their share of lead time across all three machines, with queue wait kept apart from work.

**Done when:** FLOW-13 holds.

### Change 4b: what-ifs

- `flow --whatif gap=<min>` replays `runs.jsonl` through `releaseState`. That function reads the exported JSON of `#Release` (as `prState` reads `workflow_pr.json`), never a copy of its rules, and passes every case in `workflow_release_cases.cue`.
- `slots=<n>` replays Ready arrivals through `pullOrder` and `mayStart` (as `nextReady`).
- `fixFirst=off` is the first what-if, because 142 of 250 brawl-chess starts were early retries after a failure: the retry waits for the gap, and the fix-first issue does not jump the queue.
- `rounds=<n>` takes out the time spent in rounds beyond N.

**Oracle:** with today's policy, each replay must reproduce the observed figures exactly. The what-if's issue figures are over one cohort (the issues observed released in the window); a stage's zero wait is a sample, not dropped.

**Done when:** FLOW-14 and FLOW-15 hold.

### Change 4c: MCP

- `mcp_flow.ts` offers read-only `now`, `why`, `stats` and `whatif` tools. `mcp.ts` stays the Plane proxy.
- It takes credentials as the CLI does: `gh`'s own login, and the board token from `PLANE_TOKEN` or Secret Manager. It never echoes a token in a tool result or an error.

## Acceptance (walked against live data)

- **FLOW-1:** `now` prints one verdict line first. Its counts match `gh pr list` for both repos at the same moment.
- **FLOW-2:** every row for a pull request that needs someone names a PR-machine state and an actor. No row shows a state the machine does not define.
- **FLOW-3:** a row's age is time in its current state, not the pull request's age. Clock times are in BRT.
- **FLOW-4:** `why <repo>#<n>` ends with exactly the `next:` list that `prstate` prints for the same head.
- **FLOW-5:** for a pull request automerge holds for the gate's files, the actor is the owner while no owner yes is recorded for its head (`ask-owner`). It is the agent once the yes is recorded, or for the owner's own `.github/`-only pull request (`admin-merge`, `admin-merge-yes`, `review-first`).
- **FLOW-6:** for a `stuck` issue, `why` says which cause applies: no PR, no recent commit, or a red or unarmed PR.
- **FLOW-7:** idle sessions appear in the verdict, each with the next Ready key. Otherwise it says "none idle".
- **FLOW-8:** in the time view, the role shares add up to 100% and agree with `flow --json` for the same window.
- **FLOW-9:** below the sample floor, the comparison prints "too few to compare", never a delta.
- **FLOW-10:** when a source is missing (no token, no `gh`, board unreachable), the screen names it, still shows the rest, and exits 1. It never gives a verdict from partial data without saying so.
- **FLOW-11:** all untrusted text goes through the existing escaping, on the terminal and on the page.
- **FLOW-12:** fed one `--json` snapshot, the page shows the same verdict as the verb, with "as of HH:MM BRT".
- **FLOW-13:** in `flow --json`, each stage's bottleneck rows add up to that stage's time in the lead, and the rows' shares add up to exactly 100%, as do wait, work and unknown. The terminal and the page list the same ranking, and the verdict's "biggest wait" is its first wait row. Whether a state is work or wait is read from `workflow.cue` and `workflow_pr.cue`, never decided in JS.
- **FLOW-14:** with today's policy, every what-if says `replays today: yes` (`exact: true` in the JSON) and its figures equal the snapshot's: `flow --days 7 --whatif gap=120,slots=engineer:<today>,rounds=none,fixFirst=on --json` has `exact: true` for each and every delta 0 (or null below the sample floor).
- **FLOW-15:** a what-if that does not replay today's policy shows no values, names the figures that differ, and exits 1; `--whatif` with `--from`, or a value out of range, exits 2, and `--from` renders a saved snapshot's what-ifs with no read.

## Left out on purpose

- No per-person league tables: this is flow data, not a performance review.
- No fourth surface until the verb is trusted.
- No published page with titles or comment text.
