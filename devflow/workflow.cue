// The dev flow's workflow as state machines, the specification the JS is held to: where each event
// moves an issue, how a lane pulls from the Ready queue, and what a session does next. The runtime
// stays in flow.js (moveFor, doneAt, mayStart, pullOrder) and queue.ts; tests/unit/devflow_workflow.cue
// holds those to the tables here, so a rule changed in one place and not the other fails a case.
// Every rule says where it comes from (#Source): the line it encodes, quoted from the file that
// holds it, or the owner's decision recorded only here. The rules section of AGENTS.md is to be
// generated from this file, so an owner's rule is written once, below, and never twice.
package devflow

import "list"

// Where a rule comes from. Either it quotes the line it encodes, word for word from the named file
// (`pronto:devflow/devflow.cue` is bsoneca/pronto's own, a repository this one does not hold), or it
// is the owner's decision with its date, and this file is then its only record. A quote that is
// too short to find, or an unknown file, is refused.
#Source: {
	file!:  "AGENTS.md" | "devflow/dev-flow.md" | "devflow/schema.cue" | "devflow/flow.js" | "skills/pronto-sprint-plan/SKILL.md" | "pronto:devflow/devflow.cue" | "pronto:AGENTS.md" | "pronto:docs/history/agent-rules.md" | "pronto:.github/workflows/ci.yml"
	quote!: string & =~"^.{10,240}$"
} | {
	owner!: =~"^\\d{4}-\\d{2}-\\d{2}$"
	says!:  string & !=""
}

#Rule: {
	says!: string
	// A terse wording of `says` for the compact AGENTS.md block (`workflow --md`); `--full` ignores it.
	short?: string
	src!:   #Source
}

// The owner's decisions that more than one rule rests on, written once.
_owner: {
	freshBranch: {owner: "2026-11-16", says: "We don't want idle engineers. Never. While a PR waits on checks the session starts its next key in a fresh branch, and returns to the PR only if a check fails."}
	flagsFifo: {owner: "2026-11-15", says: "I want to keep a FIFO policy for flags: oldest first, one at a time."}
	stages: {owner: "2026-12-04", says: "measure each stage; never idle engineers"}
	usage: {owner: "2026-12-07", says: "About token consumption. Fix the pronto-plugins workflow to support what we said here."}
	onHold: {owner: "2026-12-04", says: "the queue skips an issue labelled on-hold; lifting the label returns it to its place"}
}

workflow: {
	// An issue's life, from the board's side. The roles are the flow's own words for its states
	// (a repository's names for them are mapped by roleOf and nameOf); an issue is in exactly one,
	// ranked in the order listed, and Cancelled is the one state outside it: a cancelled issue is
	// never moved, so it has no row in `moves`.
	issue: {
		roles: ["backlog", "refine", "ready", "implementing", "review", "merged", "live", "done"]
		events: ["opened", "reopened", "ready_for_review", "merged", "closed", "released", "flipped", "rolledback"]
		// When an issue ends (flow.js doneAt): its flag is on for everyone, its fix is released, or its
		// pull request merged. It decides where `merged` and `released` take an issue, and nothing else.
		dones: ["flip", "release", "merge"]
		// What each way to end means, for whoever reads `moves`.
		doneKinds: {
			[#Done]: #Rule
			flip: {
				says: "the issue names a flag: it ends when the flag is on for everyone"
				src: {file: "devflow/flow.js", quote: "When an issue is Done. With a flag: when the flag is on for everyone"}
			}
			release: {
				says: "a flagless fix: it ends when it is released"
				src: {file: "devflow/dev-flow.md", quote: "it is released: the release that holds its pull request takes it Merged → Done"}
			}
			merge: {
				says: "an infra, design or plugins issue: it ends when its pull request merges"
				src: {file: "devflow/dev-flow.md", quote: "its pull request merges (Review → Done): release-cron ships nothing of it"}
			}
		}

		#Event: or(events)
		#Role:  or(roles)
		#Done:  or(dones)

		_rank: {for i, r in roles {(r): i}}

		// Where an event takes an issue in a role, by how the issue ends: only the moves, as a table
		// `moves[event][from][done]` that holds the target role. A pair that is not here leaves the issue
		// where it is. An event never takes an issue back past where it is: a role is a target only from
		// roles ranked before it, but for `closed` (a pull request closed unmerged, Review back to
		// Implementing) and `rolledback` (a flip undone, Done back to Live).
		#Moves: {[#Event]: [#Role]: [#Done]: #Role}
		moves: #Moves

		// A pull request opened, reopened or marked ready: Review, from any role before it.
		for e in ["opened", "reopened", "ready_for_review"] {
			moves: (e): {
				for r in roles if _rank[r] < _rank["review"] {
					(r): {for d in dones {(d): "review"}}
				}
			}
		}

		// A merge: Done when the issue ends at its merge (infra, plugins and design issues), else Merged.
		moves: merged: {
			for r in roles for d in dones
			let to = [if d == "merge" {"done"}, "merged"][0]
			if _rank[r] < _rank[to] {
				(r): (d): to
			}
		}

		moves: closed: review: {for d in dones {(d): "implementing"}}

		// A release: a flagless fix ends at it (Merged or Live to Done); any other issue is Live.
		moves: released: {
			for d in dones if d == "release" for r in ["merged", "live"] {(r): (d): "done"}
			for d in dones if d != "release" {merged: (d): "live"}
		}

		// A flip that reached everyone. An app released outside release-cron never says "released",
		// so Merged goes straight to Done.
		moves: flipped: {for r in ["merged", "live"] {(r): {for d in dones {(d): "done"}}}}

		moves: rolledback: done: {for d in dones {(d): "live"}}

		rules: [...#Rule] & [
			{
				says: "an issue never moves back past where it is, but for a pull request closed unmerged"
				src: {file: "devflow/flow.js", quote: "but for the two ways back the flow names: a pull request closed unmerged (back to"}
			},
			{
				says: "a flip rolled back puts a Done issue back to Live"
				src: {file: "devflow/flow.js", quote: "and a flip rolled back (back to Live)"}
			},
			{
				says: "a cancelled issue is never moved"
				src: {file: "devflow/flow.js", quote: "A cancelled issue is never moved."}
			},
			{
				says: "hooks and verbs move issues, never a hand on the board"
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "never move an issue on the board by hand"}
			},
			{
				says:  "a blocked issue goes back to the Backlog with its question, out of the queue: a queue operation (board.ts move <repo> <KEY> Backlog --why <question>), not an event of the moves table"
				short: "a blocked issue goes back to the Backlog with its question, out of the queue (`board.ts move <repo> <KEY> Backlog --why <question>`)"
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "A blocked issue does not hold the queue."}
			},
			{
				says:  "an issue with a flag is Done when the flag is on for everyone"
				short: "a flag issue is Done when its flag is on for everyone"
				src: {file: "devflow/flow.js", quote: "When an issue is Done. With a flag: when the flag is on for everyone"}
			},
			{
				says:  "a flagless fix is Done when it is released"
				short: "a flagless fix is Done when released"
				src: {file: "devflow/dev-flow.md", quote: "it is released: the release that holds its pull request takes it Merged → Done"}
			},
			{
				says:  "an infra, design or plugins issue is Done when its pull request merges"
				short: "an infra, design or plugins issue is Done when its PR merges"
				src: {file: "devflow/dev-flow.md", quote: "its pull request merges (Review → Done): release-cron ships nothing of it"}
			},
		]
	}

	// How a lane pulls its Ready issues. `#Next` below is the rule as data.
	queue: {
		rules: [...#Rule] & [
			{
				says: "one queue for everyone, and no sprints"
				src: {file: "devflow/dev-flow.md", quote: "**One queue, no sprints** (the owner, 2026-11-17, PRONTO-658)."}
			},
			{
				says:  "the order in force is the flow's queue.order, filed in this repository, never readiness"
				short: "the order is the flow's queue.order, filed in this repository, never readiness"
				src: {file: "pronto:devflow/devflow.cue", quote: "We are not making features readiness a FIFO"}
			},
			{
				says:  "only a bug at a priority of queue.jump jumps; no other issue is ordered by priority"
				short: "only a queue.jump-priority bug jumps; no other issue is ordered by priority"
				src: {file: "devflow/dev-flow.md", quote: "Priority orders nothing else: a P1 feature waits its turn like any other."}
			},
			{
				says:  "a P0 starts past the slots, so a full lane still starts it"
				short: "a P0 starts past full slots"
				src: {file: "devflow/flow.js", quote: "P0: starts past the slots"}
			},
			{
				says:  "the lead records the weekly usage at each status check (usage <repo> --used <percent> --resets <time>) and starts nothing above the cap"
				short: "the lead records the weekly usage at each status check and starts nothing above the cap"
				src:   _owner.usage
			},
			{
				says:  "from each of usage.stages' percents of the weekly limit used, or when the percent used is usage.pace.points ahead of the share of the week elapsed, at most that many engineers are Implementing at once, the feature slots within them; at 0 the SRE and architect lanes start nothing either, a P0 still starts, and work already Implementing is never stopped; with no reading, or one past its reset, there is no cap"
				short: "at a usage cap, at most that many engineers; at 0 only a P0 starts; running work never stops"
				src:   _owner.usage
			},
			{
				says:  "at a cap of 0: finish what is running, merge what is ready, keep production watch and releases going"
				short: "at a cap of 0: finish what runs, merge what is ready, keep production watch and releases going"
				src:   _owner.usage
			},
			{
				says:  "some engineer slots take only feature issues; the rest take any"
				short: "some engineer slots take only feature issues, the rest any"
				src: {file: "devflow/schema.cue", quote: "How many of the engineer slots take only feature issues"}
			},
			{
				says:  "one issue at a time in Implementing for each person"
				short: "one issue at a time in Implementing per person"
				src: {file: "devflow/dev-flow.md", quote: "**WIP is 1 in Implementing per person**"}
			},
			{
				says: "when an engineer's pull request opens, a fresh agent pulls the next issue"
				src: {file: "devflow/dev-flow.md", quote: "an engineer is never idle after one issue: when its pull request opens, or its issue is cancelled,"}
			},
			{
				says: "an engineer is never idle while the queue holds work"
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "No idle engineer, ever."}
			},
			{
				says:  "an issue that waits longer than queue.starvingDays in Ready is starving, and status says so"
				short: "an issue in Ready longer than queue.starvingDays is starving; status says so"
				src: {file: "devflow/dev-flow.md", quote: "`queue.starvingDays` (default 3) is how long an issue may wait in Ready before `starving:` names it."}
			},
			{
				says:  "an on-hold issue is skipped by the queue and returns to its place when the label is lifted"
				short: "an on-hold issue is skipped and keeps its place until the label is lifted"
				src:   _owner.onHold
			},
			{
				says: "a session starts its next key in a fresh branch while its pull request waits on checks"
				src:  _owner.freshBranch
			},
			{
				says: "flags are flipped oldest first, one at a time"
				src:  _owner.flagsFifo
			},
			{
				says:  "pending flags are listed oldest added first, ties by app and flag, so the next to flip is the head"
				short: "pending flags are listed oldest added first, ties by app and flag; the head flips next"
				src:   _owner.flagsFifo
			},
			{
				says:  "the claim names the session, so status sees who holds each key and who is idle"
				short: "the claim names the session: status sees each key's holder and who is idle"
				src:   _owner.stages
			},
		]
	}

	// Where an issue's time goes (flow.js stagesOf and flowStats; `board.ts flow`). Each role but done is
	// work, an issue being built or refined, or a wait, the issue sitting in a queue, a review or a
	// release. Work and wait together cover every role but done, and no role is both.
	measure: {
		work: ["refine", "implementing"]
		wait: ["backlog", "ready", "review", "merged", "live"]

		_measured: list.Concat([work, wait])
		_unmeasured: [for r in issue.roles if !list.Contains(_measured, r) {r}]
		// Disjoint: no role appears twice; with done, they are exactly the issue's roles.
		_disjoint: list.UniqueItems(_measured) & true
		_covers: _unmeasured & ["done"]
		_known: [for r in _measured {issue.#Role & r}]
	}

	// The lead from Ready to release by stage (flow.js leadRows, bottlenecks): the issue waits in Ready, an agent works, its pull requests'
	// states (workflow.pr.measure decides each: `byState`), it waits for the loop (the gap, whatever the loop is doing) and the run that releases it works.
	// `ready` and `work` are derived from `measure` (the roles `ready` and `implementing`), so the two cannot disagree.
	#K: "wait" | "work"
	lead: stages: close({ready: #K, work: #K, pr: "byState" | #K, gap: #K, run: #K}) & {
		ready: [if list.Contains(measure.work, "ready") {"work"}, if list.Contains(measure.wait, "ready") {"wait"}][0]
		work: [if list.Contains(measure.work, "implementing") {"work"}, if list.Contains(measure.wait, "implementing") {"wait"}][0]
		pr:  "byState"
		gap: "wait"
		run: "work"
	}

	// What an engineer's session is doing, as states: `next` are the states it may go to. A lane
	// has one slot a person, and a session in no state of these is lost.
	lane: {
		// One step of the `implementing` state, in the order the session takes them: `actor` is who does it
		// (`agent` the session itself), `when` says in words when the step applies, `next` the steps it may go to.
		#Step: {
			says!:  string
			next!:  [...string]
			actor!: "agent" | "architect" | "engineer" | "reviewer"
			// The model the actor runs on, where the rules name one (`code-route`: local Qwen4 or Sonnet, as ~/bin/code-route picks for each hand-off).
			model?: "opus" | "sonnet" | "code-route"
			when!:  string & !=""
			src!:   #Source
			// What else the step holds to, each with its source.
			rules?: [...#Rule]
		}
		states: [string]: {
			says!: string
			next!: [...string]
			src!: #Source
			// The state as an ordered sub-machine: its steps in order (the first is where it starts), and the states of
			// the lane any step may leave it for.
			steps?: [string]: #Step
			// Each exit is one of the state's own `next`.
			stepExits?: [...or(next)]
		}
		states: {
			idle: {
				says: "a free slot and no key: the session pulls the first issue of its queue"
				next: ["implementing"]
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "No idle engineer, ever."}
			}
			implementing: {
				says: "one key being built in a branch named for it, its slot taken"
				next: ["prWaiting", "blocked", "stuck"]
				src: {file: "devflow/dev-flow.md", quote: "**WIP is 1 in Implementing per person**"}
				// What the session runs from the pull to a pull request ready to merge, in order. A step goes back to `build` when a gate or a
				// reviewer confirms a problem; past usage.contextTokens an agent hands over at any step (the rule below).
				stepExits: ["blocked", "stuck"]
				steps: {
					_names: or([for n, _ in steps {n}])
					[string]: next: [..._names]
					branch: {
						says:  "a worktree of its own and a branch for the key, the lane's Implementing slot taken"
						next:  ["design", "build"]
						actor: "agent"
						when:  "the first step once the session has pulled the key"
						src:   {file: "pronto:AGENTS.md", quote: "Commit from a git worktree of your own, never in the shared checkout"}
					}
					design: {
						says:  "an Opus architect gives the approach, the files and interfaces, the risks and the checks"
						next:  ["build"]
						actor: "architect"
						model: "opus"
						when:  "before the change is written"
						src:   {file: "pronto:AGENTS.md", quote: "Opus designs before a change and runs the local review passes."}
					}
					build: {
						says:  "local-executor or Sonnet, as code-route picks, writes the change, after reading the app's AGENTS.md and the docs its 'Read before' table names for this change: app facts in CUE emitted by `generate`, tests as cases or scenarios, behaviour behind a flag with its cases"
						next:  ["local-gate"]
						actor: "engineer"
						model: "code-route"
						when:  "after the design, and again whenever a gate or a reviewer confirms a problem"
						src:   {file: "pronto:AGENTS.md", quote: "`local-executor` writes every code change, a release's bug included"}
						rules: [
							{says: "read the app's own AGENTS.md before changing it", src: {file: "pronto:AGENTS.md", quote: "Before changing an app, read its own `AGENTS.md`."}},
							{says: "app facts are written once in CUE and emitted by `generate`", src: {file: "pronto:AGENTS.md", quote: "Design is CUE. What an app *is*"}},
							{says: "a test is a case or a scenario, never code", src: {file: "pronto:AGENTS.md", quote: "Tests are data. A unit test is a case in `tests/unit/*.cue`"}},
							{says: "a change in behaviour merges behind a flag, off where released and on at hand", src: {file: "pronto:AGENTS.md", quote: "`default: false` where the app is released, `local: true` at hand"}},
							{says: "the flag's cases, with its `production: true` scenario, come in the same change", src: {file: "pronto:AGENTS.md", quote: "The pull request that adds a flag adds its cases, never later"}},
						]
					}
					"local-gate": {
						says:  "in the app's folder through tests/slot.ts: `generate`, then `git add` what it wrote, `lint`, `test` with `UNIT_ALL=1`"
						next:  ["open-draft", "build"]
						actor: "agent"
						when:  "after the change is written, before it is pushed"
						src:   {file: "pronto:AGENTS.md", quote: "Never hand-edit a generated file; `git add` what `generate` wrote before you run `test`."}
						rules: [
							{says: "GitHub runs the gate (`generate`, `lint`, every unit suite) on the pull request", src: {file: "pronto:AGENTS.md", quote: "GitHub runs the gate (`generate`, `lint`, every unit suite)"}},
							{says: "the final gate before a merge runs with `UNIT_ALL=1`", src: {file: "pronto:docs/history/agent-rules.md", quote: "final gate before a merge runs with `UNIT_ALL=1`"}},
							{says: "`integrate@host` is optional, to check a running stack before pushing", src: {file: "pronto:AGENTS.md", quote: "To check a running stack before pushing, use `deno run -A tests/slot.ts ./saytw integrate@host`; merging doesn't require it."}},
							{says: "a change that adds or changes a scenario runs it locally first, `INTEGRATE_LOCAL_DRIVERS=all deno run -A tests/slot.ts ./saytw integrate@local` (aprende: `integrate@host`), and says so in its description", src: {file: "pronto:AGENTS.md", quote: "A pull request that adds or changes a scenario runs it locally first, `INTEGRATE_LOCAL_DRIVERS=all deno run -A tests/slot.ts ./saytw integrate@local` (aprende: `integrate@host`), and says so in its description"}},
						]
					}
					"open-draft": {
						says:  "push and open a draft with the key in its title; the issue moves to Review"
						next:  ["pre-review"]
						actor: "agent"
						when:  "once the local gate passes"
						src:   {file: "pronto:AGENTS.md", quote: "The title starts with the issue's key (`PRONTO-n: ...`)."}
						rules: [
							{says: "a draft is asked for the Opus pass with pronto's Codex prompts before it is marked ready", src: {file: "devflow/dev-flow.md", quote: "which a draft is asked for before it is marked ready"}},
							{says: "an opened pull request moves its issue to Review", src: {file: "devflow/dev-flow.md", quote: "PR opened or reopened | item → Review"}},
						]
					}
					"pre-review": {
						says:  "an Opus review and an Opus pass with pronto's Codex prompts on the draft; the opus-review marker is posted once and the codex-pre marker for its head, and what the reviews confirm is fixed, back to build"
						next:  ["ready", "build"]
						actor: "reviewer"
						model: "opus"
						when:  "while the pull request is a draft"
						src:   {file: "pronto:AGENTS.md", quote: "Run its Opus review, then open it ready for review"}
						rules: [
							{says: "the pull request carries a passing opus-review marker before it merges, for its head or, on the owner's own pull request only, an earlier one: one Opus code review a pull request", src: {file: "devflow/dev-flow.md", quote: "no passing `<!-- opus-review: <sha40> code=pass security=pass|n/a -->` marker on this pull request, for its head or, on the owner's own pull request only, any earlier head of it"}},
							{says: "the Opus pass with pronto's Codex prompts leaves the codex-pre marker", src: {file: "devflow/dev-flow.md", quote: "the record of an Opus pass with pronto's Codex prompts"}},
						]
					}
					ready: {
						says:  "mark it ready for review and arm auto-merge, unless it is held or stacked; the lane then starts its next key in a fresh branch"
						next:  []
						actor: "agent"
						when:  "once the opus-review marker (any head on the owner's own pull request, the head's on any other author's) and the codex-pre marker for the head are posted"
						src:   {file: "pronto:AGENTS.md", quote: "then open it ready for review and arm auto-merge (never arm a held or stacked one)"}
					}
				}
			}
			prWaiting: {
				says: "key K is in Review on its checks and the next key K2 is Implementing in a fresh branch"
				next: ["prRed", "implementing", "prWaiting"]
				src: _owner.freshBranch
			}
			prRed: {
				says: "a check of K failed: the session returns to K's pull request until it is green"
				next: ["prWaiting", "implementing"]
				src: _owner.freshBranch
			}
			blocked: {
				says: "the key waits on the owner: it goes back to the Backlog with the question, and the session pulls again"
				next: ["idle"]
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "A blocked issue does not hold the queue."}
			}
			stuck: {
				says: "a key holding a slot that no work moves: no pull request and no recent commit, or a red or unarmed pull request"
				next: ["implementing", "prRed"]
				src: {file: "devflow/flow.js", quote: "Why an issue holding a slot (Implementing or Review) is stuck"}
			}
		}
		// Every state it may go to is a state.
		states: [string]: next: [...("idle" | "implementing" | "prWaiting" | "prRed" | "blocked" | "stuck")]

		rules: [...#Rule] & [
			{
				says: "a red check sends the session back to that pull request until it is green"
				src:  _owner.freshBranch
			},
			{
				says:  "one issue, one agent: the next issue goes to a fresh agent with a short brief, and so does the next pull request to a reviewer; the slot is filled by a fresh agent, not by the same session, and only within the usage cap (this narrows the fresh branch rule)"
				short: "one issue, one agent: the next goes to a fresh agent with a short brief, one reviewer per pull request, within the cap"
				src:   _owner.usage
			},
			{
				says:  "an agent whose context passes usage.contextTokens commits, writes a short handoff and ends; a fresh one continues"
				short: "past usage.contextTokens an agent commits, hands over and ends"
				src:   _owner.usage
			},
			{
				says:  "an agent waits for a test or a check with one background command that ends when it does, never by polling"
				short: "wait for a check with one background command, never by polling"
				src:   _owner.usage
			},
		]

		forbid: [...#Rule] & [
			{
				says:  "starting a newer key while an older one waits at the head of the queue"
				short: "starting a newer key while an older one waits at the queue's head"
				src: {file: "devflow/dev-flow.md", quote: "pulls the oldest filed"}
			},
			{
				says: "two keys Implementing at once for one person"
				src: {file: "devflow/dev-flow.md", quote: "**WIP is 1 in Implementing per person**"}
			},
			{
				says: "idling with Ready work in the queue and a free slot"
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "No idle engineer, ever."}
			},
			{
				says: "waiting for the owner to start work"
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "Never leave a slot empty"}
			},
			{
				says: "next and close: there are no sprints to advance or end"
				src: {file: "skills/pronto-sprint-plan/SKILL.md", quote: "`next` and `close` are gone: they print what"}
			},
		]
	}
}

// What a lane pulls next, the queue's rules as data (flow.js pullOrder and mayStart): the Ready issues
// in the order they are pulled, and the one that starts. `in.order` is the flow's queue.order; `jump`
// its queue.jump. An issue jumps when it is a bug at a priority of `jump` (a P0's before a P1's), then
// they go by when each became Ready or was filed (ISO times of one length, so a string compares
// them), in "filed" order by the umbrella's number before their own (an issue with no umbrella is its
// own), then by number. The next is the first of them the lane may start: a P0 starts past the slots; a
// lane with no slots, or with all busy, starts nothing else; and where `reserved` slots take only
// features, any other issue needs one of the slots left open, those not reserved.
// `umbrella` is set by the caller only when queue.childrenAtUmbrella is on (queue.ts filedPlace), so the
// spec reads it as given.
#NextIn: {
	order: *"ready" | "filed"
	jump: *["P0", "P1"] | [...("P0" | "P1" | "P2" | "P3")]
	// The lane's name, for the usage cap: a cap limits the engineer lane to its engineers, and the others to none at 0.
	name: *"engineer" | "SRE" | "architect"
	lane: {
		slots:       int & >=0
		busy:        int & >=0
		reserved:    *0 | (int & >=0)
		featureBusy: *0 | (int & >=0)
		// The usage cap's engineers (flow.js usageCap), none when there is no reading or no limit reached.
		cap: *null | (int & >=0)
	}
	ready: [...#Queued]
}

#Queued: {
	key:      string
	sequence: int
	bug:      bool
	feature:  *false | bool
	priority: "P0" | "P1" | "P2" | "P3" | "none"
	// ISO times of one length: string order is time order only in this shape.
	readyAt:   =~"^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$"
	filedAt:   =~"^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$"
	umbrella?: int
}

#Next: {
	in: #NextIn

	// Jumping P0 bugs (0), jumping bugs (1), the rest (2); the time and umbrella the order sorts by.
	_rows: [for i in in.ready {
		q: i
		class: [
			if i.bug && list.Contains(in.jump, i.priority) && i.priority == "P0" {0},
			if i.bug && list.Contains(in.jump, i.priority) {1},
			2,
		][0]
		at: [if in.order == "filed" {i.filedAt}, i.readyAt][0]
		umbrella: [
			if in.order == "filed" && i.umbrella != _|_ {i.umbrella},
			if in.order == "filed" {i.sequence},
			0,
		][0]
	}]
	_sorted: list.Sort(_rows, {
		x:    _
		y:    _
		less: x.class < y.class || (x.class == y.class && (x.at < y.at || (x.at == y.at && (x.umbrella < y.umbrella || (x.umbrella == y.umbrella && x.q.sequence < y.q.sequence)))))
	})
	order: [for r in _sorted {r.q.key}]

	// Whether the lane may start each issue (flow.js mayStart).
	// A capped lane has `_limit` slots: an engineer's at most the cap's, the others' all but none at a cap of 0; the reserved
	// slots are within them (at least one open), and a lane at its limit starts only a P0.
	_limit: [
		if in.lane.cap == null {in.lane.slots},
		if in.name == "engineer" {list.Min([in.lane.slots, in.lane.cap])},
		if in.lane.cap == 0 {0},
		in.lane.slots,
	][0]
	_capped: _limit < in.lane.slots
	_reserved: [
		if _capped {list.Min([in.lane.reserved, list.Max([0, _limit-1])])},
		in.lane.reserved,
	][0]
	_open: _limit - list.Min([_reserved, _limit])
	may: {
		for r in _sorted {
			(r.q.key): r.q.priority == "P0" || (in.lane.slots > 0 && in.lane.busy < _limit &&
				!(_reserved > 0 && !r.q.feature && in.lane.busy-in.lane.featureBusy >= _open))
		}
	}
	_startable: [for k in order if may[k] {k}]
	next: string | null
	if len(_startable) > 0 {next: _startable[0]}
	if len(_startable) == 0 {next: null}
}
