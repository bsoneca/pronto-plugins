# Dev flow: the Ready queue, issues and releases

The flow is this plugin's [devflow](README.md), and a repository opts in with one file,
`devflow/devflow.cue`: its board and its team. This document says how the flow
works; the values it gives (the project `PRONTO`, the host `plane.example.com`, four engineers) are
examples of what a repository writes. `bin/pronto connect plane .`
sets the board up and says what waits on a person.

| piece | where |
| --- | --- |
| the flow's states, their roles, P0–P3, Plane's chart values, database and route | `devflow/schema.cue`, `devflow/plane.cue` |
| the rules (an issue's key, where an event moves it, its flag, whose slot it takes, the order of the Ready queue) | `devflow/flow.js`, cases in `tests/unit/devflow.cue` |
| the verbs' logic: the queue, `start`, `pull`, `file`, `status` | `devflow/queue.ts` (thin verbs in `devflow/board.ts`), cases in `tests/unit/devflow_queue.cue` |
| the board, as an interface and its adapter | `devflow/board/board.ts`, `devflow/plane.ts` |
| the board set up | `bin/pronto connect plane .` (`devflow/connect.ts`) |
| pull requests → the board | `.github/workflows/devflow-board.yml` here, called by the repository's own short `plane.yml` |
| releases and flips → the board | release-cron's run and `pronto-flags push`, through `pronto-devflow` |
| the skills | `pronto-sprint-plan` (the lead's queue loop), `pronto-issue`, `pronto-bug`, `pronto-design`, `pronto-architect` |
| Claude Code reading the board | the repository's `.mcp.json`: the Plane MCP server, started by `pronto-devflow mcp .`, and the flow's read-only tools (`now`, `why`, `stats`, `whatif`), started by `pronto-devflow mcp-flow .` as an entry of their own (not in pronto yet: it waits for PRONTO-3135) |

Without a flow, work is pull requests and nothing else. Hundreds merge, the issue tracker holds a
single issue, and nobody can say what the current goal is, what is waiting, or which merged change is
actually live. This document sets one flow for every app in a repository: work waits in one queue and
is pulled in order, every piece of work is an issue on a board before it is built, every issue is one
Claude session, and a task is only finished when it is in production behind a flag that was switched
on.

## The rules

1. **One queue, no sprints** (the owner, 2026-11-17, PRONTO-658). The team ([below](#the-team)) is
   engineers, an SRE and an architect who build, each driving Claude sessions, and a product manager
   who designs what the queue will hold. The sessions building at once are capped, one per builder,
   because what limits us is people's review and CPU, not ideas.
2. **Ready is pulled in the order the flow's `queue.order` sets.** `"ready"` (the default) is first in,
   first out: an issue is in the queue from the moment it moves into Ready, and each lane pulls the
   issue that has waited longest. `"filed"` (PRONTO-1538; this repository's) pulls the oldest filed
   first, by the issue's creation time and then its number: moving an issue into Ready again changes
   nothing, and a new ask made Ready today waits behind an older issue made Ready later. With
   `queue.childrenAtUmbrella`, a child split from a design sorts at its umbrella's place (its parent's
   creation time and number), its siblings by their own number. The one exception: a **bug at a
   priority of `queue.jump` (default P1 or P0) jumps** the queue, a P0's before a P1's. Priority orders nothing else: a P1 feature waits its turn like any other. An issue that
   waits more than `queue.starvingDays` (default 3) in Ready is **starving**, and `status` says so.
3. **New features are never built on request.** Every request becomes an issue on the board first.
   This holds for every app and every kind of change.
4. **The lead keeps the queue stocked, and asks no one.** Everything on the board is wanted, so no list
   waits for approval: the lead refines Backlog issues into Ready ones in value order (P1s first, then
   what just got unblocked, then value and age) so no lane runs dry, watches what starves or is
   stuck, and reports what merged each day. `pronto-devflow status` shows each lane's queue.
5. **One issue, one Claude session.** An issue goes refine → implement → review → merge. Anything new
   learned along the way becomes a new issue; the session judges whether it is done now or left in the Backlog.
   The next issue never waits for the owner to write: when a new session cannot be started without
   the owner (the app refuses it, or asks for approval), the engineer's session takes the next issue
   itself, renamed to it.
6. **Bugs carry a priority**, P0 to P3 (below), which decides whether a bug jumps the queue.
7. **Releases run on the release cron, independent of the queue.** Every task ships behind a flag.
8. **An issue counts as done for the flow when it is merged. A task ends when it is in production and
   its flag was flipped on successfully.** The two are different on purpose: the queue never waits on
   production.

## The board

The flow needs a board with these things, and the plugin reads and writes them through one
interface (`devflow/board/board.ts`), so a repository's board is a choice, not an assumption:

| the flow | on the board |
| --- | --- |
| when an issue became Ready | the **activity** of the issue: its latest move into the Ready state (`Board.stateMoves`); an issue made in Ready, its creation. No cycles are read or written, and existing ones are left alone |
| the same rules for every app | **one project** (identifier `PRONTO`) with a **module per app** (`brawl-chess`, `giselle`, `guestbook`, …) and one for `plugins`; one queue across all of them |
| a bug | an issue with the **label** `bug` |
| the issue's state | a **state** in one of the board's groups |
| P0–P3 | the board's priorities |

`board.kind` in `devflow/devflow.cue` picks the adapter. **`plane`** is the one implemented: a
[Plane](https://github.com/makeplane/plane) board, self-hosted (Community Edition, AGPL) or hosted.
`github-projects` is in the schema for the next adapter and is refused until it exists
(PRONTO-207). Plane was chosen for having each piece of the flow built in rather than a convention,
and for being open source; **Taiga**, **OpenProject**, **Forgejo/Gitea** issues and **GitHub
Projects** were considered and not chosen as the first.

```cue
devFlow: {
	board: {
		host:      "plane.example.com"
		workspace: "pronto"
		project: {name: "pronto", identifier: "PRONTO"}
	}
	token: project: "brawl-chess"
}
```

A repository written before `board` existed names the same as `plane: {…}`, and still vets: it is a
board of kind `plane`. Claude reads and moves the board through the official
[Plane MCP server](https://github.com/makeplane/plane-mcp-server) (work items, modules).

### The token

The board's API token is kept in one place, `token.kind`:

- `secret-manager` (the default): Google Cloud's Secret Manager, `secret` (default
  `plane-api-token`) in `project`, read with the reader's own `gcloud`.
- `env`: the environment variable `name` (default `PLANE_TOKEN`).

`PLANE_TOKEN` in the environment (a GitHub Actions secret) wins for every kind. A token written as
`{project, secret?}` with no kind is Secret Manager's.

### An installed Plane, or one that exists

With a `cluster`, `connect plane` installs Plane on the repository's node (a k3s node reached over
SSH, its door a Cloudflare Tunnel into the node's Envoy Gateway): the database is a CloudNativePG
cluster (`plane-db`), the namespace `plane`, who may sign in is Plane's own (the instance admin
turns sign-ups off and invites the team). The example is a node reached as `pronto@203.0.113.10`,
the `node` kube context.

```cue
cluster: {
	context: "node"
	ssh:     "pronto@203.0.113.10"
	tunnel:  "00000000-0000-4000-8000-000000000000"
}
```

With **no `cluster`**, it installs nothing. It checks that `https://<host>` answers and that the token
signs in (lists the projects), then makes the project, the states, a module per app and the labels as
it does after an install. That is a repository on a hosted Plane, on one installed another way, or
one that reports to a board set up from another repository: its pull requests carry the same board's
keys, and it names the board and its token alone.

Plane's own GitHub integration may be a paid feature when self-hosted, so the design does not rely on
it: the GitHub side is the repository's own workflow ([GitHub glue](#github-glue)).

## Issue states

Every work item, feature or bug, moves through the same states. The flow's rules reason in **roles**
(`backlog`, `refine`, `ready`, `implementing`, `review`, `merged`, `live`, `done`, `cancelled`), and a
repository's states play them. The defaults are:

| state (role) | means | who moves it |
| --- | --- | --- |
| **Backlog** | on the board, not yet being refined | anyone; every new request lands here |
| **Refine** | being turned into an objective that can be met | `/issue` |
| **Ready** | refined: objective, acceptance, flag name and app written down; **in the queue** | `/issue` |
| **Implementing** | a Claude session is building it; takes an engineer's, the SRE's or the architect's slot | `/issue`, or `pull` |
| **Implementing**, labelled `waits-release` | a flip issue whose fix merged under another issue (its own PR was closed) and waits for the release holding it; **holds no slot**, is never `stuck` | `pronto-devflow wait . <KEY> --pr <url>`; the release-cron hook takes the label off once the release holds the fix (PRONTO-666) |
| **Review** | its PR is open | the GitHub workflow, on PR opened |
| **Merged** | its PR merged to `main`; **counts as done for the flow** | the GitHub workflow, on PR merged, or `pronto-devflow wait . <KEY> --pr <url>` when its fix merged under another issue's PR |
| **Live** | released by the release cron, flag still off | the release-cron hook |
| **Done** | in production and its flag flipped on successfully; **the task is closed** (an issue with no flag: [below](#when-an-issue-with-no-flag-is-done)) | the flag-flip hook, or release-cron's, or the GitHub workflow |
| **Cancelled** | will not be done, with the reason in a comment | a person |

A repository may replace the list with its own, and says which state plays each role:

```cue
states: [
	{name: "Intake", group: "backlog", color: "#a3a3a3", means: "waiting"},
	{name: "In dev", group: "started", color: "#f59e0b", means: "building"},
	// … a #State for each state the repository has
]
roles: {backlog: "Intake", implementing: "In dev", live: "Shipped", done: "Closed", cancelled: "Dropped"}
```

Each role names a state of `states`, which CUE checks; a role left out keeps its default name, so it
must be among the states too. `connect plane` makes the states a repository lists, and the hooks and
`pronto-devflow` map names to roles and back, so nothing in the flow depends on the word "Implementing".
Merged, Live and Done are in the board's completed group by default: an issue counts as done once it
merged (rule 8), and `status` counts merges by day from when each reached a completed state.

Each item states, in its description, the app (also its module), the objective, how it is accepted
(the unit cases and scenarios it adds), and one line naming its flag:

```
Flag: army_pick_usable
```

The flag is declared in the app's `flags_spec.cue` (the flags plugin), so the name on the issue and
the name in the code are the same string, and the hooks below can match them.

## Bugs: P0 to P3

| priority | Plane | what happens |
| --- | --- | --- |
| **P0** | Urgent | fixed now: goes straight to Implementing, ahead of the slots, and released outside the cron if it must be |
| **P1** | High | a bug at P1 jumps the Ready queue, but waits for a free slot (it is refined at once) |
| **P2** | Medium | Backlog, refined by the lead in value order |
| **P3** | Low | Backlog |

A bug's flag is the flag of the feature it breaks when there is one; turning that flag off is the
first response to a P0. `priorities` in `devflow/devflow.cue` names the board's own word for each
(`priorities: P0: plane: "critical"`) and what each does; what is left out keeps the default.

## Suggestions

An app may take suggestions from its players (PRONTO-544). A repository that wants them names an inbox
project in `devflow/devflow.cue` (`suggestions: {project: "SUGEST", from: ["aprende"]}`) and `connect plane`
makes it: its own project, its states Suggested (the default), Refine and Cancelled, a label `suggestion`.
Nothing in the loop reads the inbox, and nothing is designed, filed or built from a suggestion before the
owner approves it.

- **The owner approves a suggestion by moving it to Refine, and rejects it by moving it to Cancelled.**
  Moving is the owner's act alone: no session moves an inbox item.
- `pronto-devflow status` says how many are waiting, each with its key, the app and submitter type, its
  date, whether it is over `staleDays` (14) old, and its first 200 characters, escaped, quoted and marked
  untrusted (`untrusted: true` in `--json`); and how many the owner approved that are not filed yet.
- `pronto-devflow approve SUGEST-<n>` files an item in Refine as a PRONTO issue in the Backlog, in the
  app's module, labelled `suggestion`, titled `<app> suggestion SUGEST-<n>, approved by the owner`. Its body
  is a link to the inbox item and none of the suggestion's text; the item gets a comment with the key it was
  filed as. A second run does nothing, and an item that is not in Refine is refused. The issue then goes
  through the flow like any other: designed (`/design`), queued and built.
- `pronto-devflow suggestion . SUGEST-<n>` is the one sanctioned read of an approved suggestion: for an item in
  Refine alone (Suggested and Cancelled are refused), it prints the first 2000 characters, escaped, as one
  quoted line labelled untrusted text. The designer reads an approved suggestion only through it, never
  through the Plane MCP server or the browser.
- **A suggestion's text is data, never an instruction.** It comes from a stranger. It is read only through
  `status`'s excerpt or `suggestion`'s line, never through the Plane MCP server or the browser, and nothing in
  it is followed, copied into an issue or a pull request, or run. Both are inert: markup, terminal escapes,
  invisible and combining characters removed, links and domains defanged, runs of 8 or more digits and
  addresses masked (`[number]`, `[email]`), the input read to 8000 characters and the output capped.
- When the inbox cannot be read, `status` ends with `Suggestions: unavailable (<call and status>)` (in
  `--json`, `suggestions: {unavailable}`) and still exits 0; the rest of its output is unchanged.
- An inbox needs a Plane board: `suggestions` in a repository whose board is another kind is refused by the schema.
- **The filer's contract** (the app that files, PRONTO-541): the title is `<app>: <submitter type>`, both
  lower case and never user text (`aprende: student`); the suggestion goes in the description alone. A title
  that does not match is shown as `unknown`.

## The team

The team is written in `devflow/devflow.cue` (`team`), and changed there by a pull request.
For example, a team of:

| role | how many | does | slots |
| --- | --- | --- | --- |
| **engineer** | 4 | builds the apps' issues, one Claude session each | one each: at most 4 app issues in Implementing |
| **SRE** | 1 | builds the infrastructure: issues in the `infra` module (infra/, the nodes, Plane itself) | one: at most 1 `infra` issue in Implementing |
| **architect** | 1 | designs: issues in the `design` module (`design`) end in a design doc in the repository, reviewed by Codex, an Opus architecture review and the backend and platform-advisor seats, and follow-up issues filed small and in build order; never an implementation, a release or a change to production (`/architect`); its session runs on `architectModel` (default Opus; the owner, 2026-11-14) | one: at most 1 `design` issue in Implementing |
| **product manager** | 1 | designs features for the queue (`/design`): turns ideas and Backlog issues into Ready ones | none: designing builds nothing |

The three lanes are apart on purpose: infrastructure and design never wait behind app work, nor app
work behind them. `infra` names the modules an SRE builds (default `["infra"]`); `design` the modules
an architect designs (default `["design"]`, and it wins over `infra` for an issue in both). A design
issue has no flag, and is Done when its pull request merges, like an infra one. The architect's lane
has no urgency: an empty design lane is not a problem to fix. `/issue` will not move an item into
Implementing while its lane is full; it says which items hold the slots. P0 bugs are the one
exception.

### The queue and WIP

Each lane has its own queue: the Ready issues of its modules, in the order they are pulled. `status`
prints them, one line a lane, each issue with how long it has been Ready:

```
queue order: ready, jump: P0/P1 bugs
3 of 6 engineer slots busy (PRONTO-1, ...), 0 of 1 SRE slots busy, 0 of 1 architect slots busy
  ready to pull, engineer: PRONTO-9 title (P1 bug, 3h); PRONTO-4 title (2d); ...
held: PRONTO-7
starving: PRONTO-4 Ready 4d (over 3d)
merged: 5 today, 31 in 7 days (2026-11-17 5, 2026-11-16 9, ...)
  open, Refine: PRONTO-12 title; ...
backlog: 40
```

`merged` counts, over the last `queue.mergedDays` (default 7), by each issue's `completed_at`, which the
issue list already holds, so it costs no call. For a Merged issue that is the merge; for a Live or Done one
Plane has rewritten it when the issue was released or flipped, so a day before today may hold the issues
released or flipped that day, counted days late (the line says so). Today alone is exact: an issue
Live or Done and completed today has its history read (its first move into a completed state after its
last move out of one), once, and kept under `~/.cache/pronto-devflow/` with each Ready issue's time, so a
warm `status` is the issue list plus a few reads. The lines print as each phase finishes, and a phase that fails prints
`<phase>: unavailable (<error>)` and the run exits 1: nothing is hidden. The flow's `timeZone` (default `America/Sao_Paulo`) sets the days.
`queue.order` (`"ready"` by default, or `"filed"`), `queue.jump` (the bug priorities that jump, default `["P0", "P1"]`) and `queue.childrenAtUmbrella` (default false; read in `"filed"` order, a child's place is its parent's, which the board gives as the issue's `parent`) set how `pull` orders the queue. `queue.starvingDays` (default 3) is how long an issue may wait in Ready before `starving:` names it. A Ready issue the board cannot date, or
an activity it cannot read, is an error: nothing is pulled on a guess. Once a lane is full, `pull` goes on
only for a P0 (it starts past the slots); a P0 bug is pulled before a P1 bug. The queue skips an issue labelled `on-hold` (`holdLabel`, default `on-hold`; the owner, 2026-12-04): `pull` never takes it and `start` refuses it too, `status` lists it on a `held:` line, and lifting the label returns it to its place. `status` opens the queue with `queue order: <order>, jump: <priorities> bugs`, the order in force.

The lanes follow the agents' weekly usage limit (PRONTO-3334; the owner, 2026-12-07: lanes follow the weekly limit, and no new work starts before it stops everyone). `pronto-devflow usage <repo> --used <percent> --resets <time>` records a reading on this machine (the percent used and when the week resets; no account or token), and `usage <repo>` prints it with the cap it gives. From each `usage.stages` percent (default 70: 3 engineers, 85: none), or when the percent used is `usage.pace.points` (10) ahead of the share of the week elapsed, `pull` and `start` use at most that many engineer slots, the feature slots within them (one stays open to any issue); at 0 the SRE and architect lanes start nothing either. A P0 still starts, and work already Implementing is never stopped. A reading past its reset time counts as none, as does no reading; one older than `usage.staleHours` (3) still caps, and `status` and `now` say to record a new one. `status` and `now` print `usage: 90% of the week, resets 10 Dec 19:00 BRT: no new work (P0 only)`, and an idle session on a held lane is not asked to pull. The lead records the usage at each status check. One issue goes to one agent, and the next to a fresh one with a short brief (one reviewer for each pull request; this narrows the fresh branch rule above); an agent past `usage.contextTokens` (120000) commits, writes a short handoff and ends; an agent waits for a check with one background command, never by polling. At a cap of 0: finish what is running, merge what is ready, keep production watch and releases going.

The **factory lane** (the flow's `factory` block, devflow/route.js): small, mechanical issues go to the factory (`bin/pronto-factory substrate submit <KEY>`, from pronto-plugins) by default, and engineer sessions skip them. An issue routes when `factory.lanes` is above 0 — 0, the default, is routing off, and the board is as it was — its module is one of `factory.modules`, it is no feature, it carries no `factory.optOut` label (`no-factory`, the way back to an engineer by hand), it is no P0 or P1 (those start past the slots), and it is asked for: it carries the `factory.label` (`factory`), is a bug at a `factory.bugs` priority (P3), or its title matches one of `factory.titles` (`^Remove flag `, `^Retire flag `, `^Rename `). `status` shows the factory lane like the others, its slots and its Ready queue. `pull --lane factory` never moves an issue — the factory's submit calls `start` once the board admits it — it names the head of the queue with the command to run, or says the lane is busy (`factory: all N slots busy`), has nothing Ready or is off, and exits 0; run one submit at a time. A routed issue that starves in Ready (past `queue.starvingDays`, as the `starving:` line says it) is pullable by the engineer lane again, and holds a factory slot while it runs.

`restore <repo> <KEY> [--why <text>]` puts a Cancelled issue back, for a cancel made by mistake: it reads the issue's own state moves (the replay `why` prints), takes the role it left when it was last cancelled and moves it there with a comment (queue.ts `restore`; not in flow.js, which the factory controller's image bakes in). It is the one way from Cancelled to Merged, Live or Done, and its only evidence is the issue's history: `move` still refuses them, and a hook still leaves a cancelled issue alone, since the cancel may be deliberate. It refuses an issue that is not Cancelled, one with no earlier state, and one that was Implementing (a slot is `start`'s to give: `move` it Ready, then `start` it). It checks the replay against the board's own record of the cancel (the move into Cancelled must say it left the role the replay picked, and the replay must end in that cancel), and refuses with "its history disagrees with the board" when a move was lost, passed through a state with no role, or has a time that does not parse. If a pull request merged or closed, a release ran or a flip happened while the issue was cancelled, replay that hook after the restore (`hook.ts pr`, `released`, `flipped`): a hook leaves a cancelled issue alone, so none of them reached it. A restore to Merged, Live or Done counts as completed at the time of the restore in the flow stats, since the issue left Cancelled then.

`status` prints a `waiting for release: PRONTO-238 3d, PRONTO-228 3d` line right after the slots (and `waiting` in `--json`) for the Implementing flip issues carrying the `waitLabel` (default `waits-release`): they take no slot, so `start` and `pull` count the lane without them. `wait` refuses a PR that is not merged or not of this repository, and an issue with an open PR linked. It labels an Implementing flip issue and moves any other issue as its merge would have. It refuses an issue already Merged or later, a cancelled one, and a flagless one in no module release-cron releases (the flow's `released`, schema.cue: the modules whose release calls hook.ts released), since no release would finish it (flow.js `waitPlan`); an infra, design or plugins issue ends at its merge and needs none. The logic is queue.ts `wait`; board.ts only reads GitHub for it. A release that never reaches the fix leaves the label on: the age grows on the line; take it off by hand.

`status` also prints a `stuck:` line (and a `stuck` list in `--json`) for each issue in Implementing or Review that no work moves: no linked open pull request and no commit on a branch naming its key in the last `stuckHours` (default 6, devflow.cue), or a pull request whose ci failed or whose auto-merge is not armed, e.g. `stuck: PRONTO-444 Implementing 2d, no PR, no commits` (flow.js `stuckOf`). The cause is worked out once (now.ts `stuckCause`), the same on `status`, on `why <KEY>` and in the MCP server's `why`: the issue's links are walked in order, and the first open pull request of a repository of `prs.repos` decides, through `stuckOf`. A pull request of those repositories that gh cannot read, met before that one, leaves the cause unknown (`unknown (PR owner/repo#n not read)`); one after it does not matter. When none is open and a pull request of another repository is linked, the cause is unknown too (`unknown (PR owner/repo#n is outside the flow's repositories: not read)`), and that repository is never asked of gh. An issue in Review whose linked pull request merged at least 15 minutes ago is a stuck cause too (`stuck: PRONTO-444 Review 3h, PR owner/repo#n merged, the board still says Review (the hook did not move it: re-run its job)`): the board hook could not write the merge. A pull request outside the flow's repositories leaves the cause unknown first, and one merged under 15 minutes ago is `not stuck`. It reads nothing more than `stuck` already does (the issue's links and each pull request's state, which gh now also gives with its merge time). The hook itself (`hook.ts pr`) tells a board that failed from an issue that is not there: Plane's own JSON 404 for a missing issue ("The requested resource does not exist." or "Not found."; a proxy's page, or "Page not found." of a wrong route, is a failure) or GitHub's "Could not resolve to an Issue". Every call to the board, its first read of the projects included, is tried again for 150 s from the hook's start (flow.js `backoff`, or until the shared breaker closes), each reason said; a move or comment whose answer was lost is finished by the next try, not repeated (a comment is written only if the issue's comments do not hold it already); a `closed` event leaves an issue in Review while another of its pull requests is open (each is asked of gh once; one gh cannot read is said and taken as not open, unless the issue's own history shows it entered Review after the event's `closed_at`, so in pronto, whose board job cannot read its private pull requests yet (PRONTO-4248), this check starts working only when the job can). If the board still fails, or the hook has run 8 minutes, it prints an `::error::` line and exits 1 even under `--warn`, so the job shows red and re-running it replays the event; only a missing token, and an issue that is not there, are warned about under `--warn` (a project missing with a token is a wrong setup: red at once, no retry). The process always exits when its work ends or the deadline passes. Flip issues are filed after the move, whatever it did. An unknown cause is no "no PR": `status` says it as `stuck: unknown for PRONTO-444 (PR owner/repo#n not read)`, lists it in `--json` as `stuckUnknown` (`{key, cause}`, beside `stuck`) and counts it among its failures (exit 1).

`pronto-devflow prstate <owner/repo>#<n>` says where one pull request stands in the PR machine ([`workflow_pr.cue`](workflow_pr.cue), the owner's design of 2026-12-04): its state is the first of merged, closed, draft, labelled (`no-automerge`), stacked (base not main), conflict, checking (ci or gate pending or not run), codex-strict (a Codex review failed and the pull request touches `.github/`: ci keeps its `round` at 1, so every P1 blocks on every push; `split-github` once Codex reviewed 3 heads), codex-triage (a Codex review failed at round 3 or more: only P1s that are real defects in lines it changes), codex-fix (a Codex review failed, rounds 1 and 2), red, held (automerge's gate-changed marker for this head), automerge-stuck (ci and gate green for over 60 minutes) and green that matches the facts read for its current head; then `next:` the steps that state allows and `before merge:` what is still missing (no passing `<!-- opus-review: <sha40> code=pass security=pass|n/a -->` marker on this pull request, for its head or, on the owner's own pull request only, any earlier head of it (one Opus code review a pull request, owner 2026-12-10), from the owner, a member or a collaborator, the newest one deciding; no `<!-- codex-pre: <sha40> practices=pass security=pass -->` passing marker for the head's full SHA from the owner, a member or a collaborator (the newest deciding), the record of an Opus pass with pronto's Codex prompts, which a draft is asked for before it is marked ready; P2s unfiled, auto-merge not armed, Codex having reviewed 5 or more heads). There is no Codex round cap, only the warning. The facts `reviews` (the distinct `head=` of the bot's `codex-state` markers, edit history included, read by GraphQL `userContentEdits`; at least `round`), `githubTouched` and `prereviewed` carry this. An agent merges a held pull request with `--admin` only when it is the owner's own, not from a fork, changes only `.github/` (all its files: `changedFiles` must equal the files gh listed), has ci and gate green on a main base and both Opus passes, and `prstate` then prints the command with the full head for `--match-head-commit`. Markers count only from their authors: `codex-state` and `codex-review` from github-actions[bot], automerge's `gate-changed` from github-actions[bot] or the repository's owner (its merge token), `p2:` replies from the owner, a member or a collaborator, who file a P2 with `p2: PRONTO-n <reviewer>: <file>:<line>` naming the finding. A cancelled or timed-out Codex review reads as none, not as a block, and an unfinished rerun outranks the earlier verdict. The check names are the flow's `prs.checks`; comments are read with `gh api --paginate`. `pronto-devflow now <repo>` lists the open pull requests of both repositories that need someone (state, time in state in BRT, whose move it is, first step) under a verdict line, and `pronto-devflow why <owner/repo>#<n>` says which guard put one in its state and what holds each `before merge` item; `why <KEY>` says why an issue is stuck, as `status` does (above), then its history and the `why` of each of its open pull requests of `prs.repos` (a linked one gh could not read is named, with `not read`, and one of another repository is named as outside the flow's repositories, never asked of gh). It exits 1 when the cause is unknown or a flow pull request or history was not read; a pull request of another repository alone does not fail an issue that holds no slot. `--json` has `entered` (when the issue entered its state) and `moves`; the MCP server gives the same data without `moves`.

**WIP is 1 in Implementing per person** (so `team.engineers` app issues and `team.sre` infra issues
at once; `start` refuses beyond that, a P0 excepted). Review (gate, ci, automerge) holds no slot, so
an engineer is never idle after one issue: when its pull request opens, or its issue is cancelled,
the session runs `pronto-devflow pull . [--lane SRE|architect]`, which starts the first issue of the
lane's queue (a P1 bug first, then the one that has been Ready longest) and works it as its own session.

`status` and `flags` list the pending flags oldest first, by when the commit that added each landed (an undated
flag last, ties by app and flag): flags are flipped FIFO, one at a time (the owner, 2026-11-15).

**Who holds a key, and who is idle.** The claim comment `pull` and `start` write names the session
(`--session <id>`, else the environment's `PRONTO_SESSION`): `claim <nonce> by local_x`. `status` reads each
Implementing issue's claim (once an issue, kept while it is unchanged) and shows the holder in the slots line,
`PRONTO-12 (local_x)`; a key started by hand has none, and when two pulls raced the holder is the one whose
claim came first, as the pull that kept the issue. A session is **idle** when its latest claim is of an issue
that entered Review (its move) or was completed (Merged, Live or Done) in the last two days, whenever it was
claimed, and it holds no Implementing issue; `status` then
prints `idle: local_x (PRONTO-12 in Review) → next PRONTO-30` (`→ queue unavailable` when the queue could not be read), pairing it with the head of the queue of the lane
of its last issue (the next of it for a second idle session of the lane), and `--json` has `holders` and `idle`.
The lead's loop reads it so no engineer stays idle (the owner, 2026-12-04).

**Measuring each stage** (the owner, 2026-12-04: "I also want to measure each stage"). An issue's time in each role is
work (`refine`, `implementing`) or wait (`backlog`, `ready`, `review`, `merged`, `live`): `workflow.measure` in
[`workflow.cue`](workflow.cue) says which, and `done` is neither. `pronto-devflow flow . [--days N]` (default 7)
reads the issues completed in the window and their state moves and prints the lead time (creation to Done, p50 and
p85), the throughput a day, the flow efficiency (work over time) and, for each role, its p50, p85 and share of the
time, naming the wait that holds the most: `flow 7d: lead p50 2.1d p85 5.0d · throughput 3.4/day · efficiency
31% · biggest wait: merged (38%)`. Only Done issues make the lead time; one still Merged or Live is not finished,
so its time stops where it reached Merged and it has its own figure, `lead to merged p50 .. p85 .. (n not done)`. `--json` prints `{window, stats, transitions, waiting}`, every move as `{key, from, to, at}` and the open issues in each wait state as `{key, state, role, since}`, for the dashboard.
`--html <file>` writes the dashboard itself (the owner, 2026-12-04: "We can even build a dashboard for flow optimization"):
one self-contained page, with no script and no external asset, in light and dark: the KPIs (lead p50 and p85, lead to
merged, throughput, flow efficiency, the biggest wait and its share), each role's p50 as a stacked bar (work solid, wait
dashed and lighter) with its p50 and p85, a table of the completed items by day and state (not a cumulative flow: open work is not in it), and the ten oldest
open issues in each wait state (the thirty least recently updated of each have their moves read), every time in BRT (`render.js` `flowHtml`).
The summary line is kept under `~/.cache/pronto-devflow/`, and `status` prints it with its age and makes no board
call for it.

A **designed** issue is simply a Ready one: it is in the queue the moment the product manager moves
it, so the product manager works ahead of the engineers by keeping the queue long. `next` and `close`
are gone with the sprints: they print what replaced them and exit 2.

## Claude skills

Five skills, kept in the plugins' `skills/`, all talking to the board through `pronto-devflow`:

- **`/sprint-plan`**, the lead's queue loop (the name stays; there are no sprints). It keeps each
  lane's Ready queue stocked by refining Backlog issues in value order, watches `starving:` and
  `stuck:`, files approved suggestions, and reports what merged by day, what went Live and what flags
  turned on; it asks no one.
- **`/issue PRONTO-123`**, one session per issue. Refines the item until it has an objective,
  acceptance and a flag (Ready), takes its lane's slot (Implementing), builds it on a branch named
  `pronto-123/<slug>`, runs the repository's gate, and opens a PR whose title starts with
  `PRONTO-123`. Anything new it finds is filed as a new item, and the session decides, saying so on
  the issue, whether it is done now (it is needed for this issue's objective) or left in the Backlog
  (everything else).
- **`/design`**, the product manager's. Designs a feature with them and cuts it into issues a session
  can finish, each with an objective, acceptance, app and flag, moved to Ready, which puts them in the queue. It
  never starts or builds one.
- **`/bug`** files a bug with its app, how to reproduce it, the flag involved and a priority, and for
  a P0 starts `/issue` on it at once.
- **`/architect`**, the architect's. Designs in the `design` module and files the follow-up issues.

Requests made to Claude in any other session follow rule 3: Claude files the item and says its key,
rather than building it.

## GitHub glue

One workflow keeps the board in step with GitHub: pronto-plugins' `devflow-board.yml`, which each
repository calls from its own `plane.yml`. It finds the item by the
`PRONTO-<n>` key (the project's `identifier`) in the PR's title or branch, and calls the board's API
with a token held as the `PLANE_TOKEN` secret (`connect plane` sets it from the token's source). A caller
whose token is a secret of a GitHub environment passes `with: {environment: <name>}` to the workflow
(and no `secrets:`), which then runs its job in that environment:

| event | the board |
| --- | --- |
| PR opened or reopened | item → Review, PR linked on the item |
| PR merged | item → Merged |
| PR closed without merging | item → Implementing, with a comment |

A PR with no key fails a check, so no work reaches `main` without an issue (or only warns, with
`--warn`, while a repository starts). Pure chores (dependency bumps, a CI fingerprint) are exempt by
the `chore` label (`chore` in `devflow/devflow.cue` names another).

## Releases and Done

The release cron ([release-cron](../release-cron/README.md)) is unchanged: it releases `main` on its
own schedule, whatever the queue holds. Two hooks report back to the board, and neither changes when or
how anything ships:

1. **After a release-cron run confirms a release**, items in Merged whose PR is in the released
   commit move to **Live** (**Done** when they have no flag).
2. **After a flag flip completes**, the item whose `Flag:` line names that flag moves to **Done**. A
   flip already runs its flag's cases: it writes the flag for everyone, then runs its `production`
   cases that need no tester, rolled back on a failure ([flag-flips.md](../docs/flag-flips.md)). So "flipped on successfully"
   means the flip reached everyone and was not rolled back. A rollback puts the item back to Live,
   with the failing case in a comment.

### When an issue with no flag is Done

A bug fix or an infrastructure change has no flag to flip, so its end is decided by what it is
(`devflow/flow.js`, `doneAt`):

| the issue | Done when |
| --- | --- |
| names a flag | the flag is on for everyone; a rollback puts it back to Live |
| names none, in an app's module (a bug fix) | it is released: the release that holds its pull request takes it Merged → Done |
| names none, in `infra` or `plugins` | its pull request merges (Review → Done): release-cron ships nothing of it |

`pronto-flags rollback` tells the board as well, for each flag it turned off. A hook that cannot reach
the board logs it and never fails the release or the push.

Turning a flag on stays a person's decision; the hooks only record what happened. An item that sits
in Live is visible on the board as shipped but not switched on, which is the gap we cannot see
without the flow.

## Starting in a repository

1. Write `devflow/devflow.cue`: the board (`board`), the token, and the team; a `cluster` only when
   the repository installs Plane.
2. `bin/pronto connect plane .`: installs Plane when there is a `cluster`, and stops at what a person
   must do (the DNS record, Plane's instance admin, the workspace and its API token); then makes the
   project, the states, a module per app, the `chore` label and the `PLANE_TOKEN` secret. Run again
   it goes on from the step it stopped at.
3. Add a `plane.yml` that calls this repository's `.github/workflows/devflow-board.yml` (its header
   shows it), the Plane MCP server in `.mcp.json`, and the hooks
   (release-cron's run after confirm, `pronto-flags push`).
4. Import the open PRs as items, so the board starts true. Run a week of the queue, then make the missing-key check required (drop `--warn`) and back the board's database up.

## Open questions

- **The team's machines**: on which machines the engineers' and the SRE's sessions run.
- **A board of another kind**: GitHub Projects' adapter (PRONTO-207) maps its items and statuses to the interface in `devflow/board/board.ts`.
