// The release machine, per app: how release-cron's loop moves from one release to the next, what a
// failed release sets going (the bisect and the fix-first issue), and what a released one leaves to
// do (its record). A specification like workflow.cue's: each rule says where it comes from (#PSource),
// and the derivation below (#Release) is held to the cases of workflow_release_cases.cue. Bonk Chess
// and Studio are the apps today; the facts are read from release-cron's state dir and from
// `~/.cache/pronto/release-active`.
package devflow

import "list"

// A source that may also quote bsoneca/pronto's own files (`pronto:AGENTS.md`, `pronto:docs/release-cron.md`:
// a repository this one does not hold, so those quotes are not read) and the plugin READMEs and code
// release-cron is written in (read, word for word, by tests/unit/devflow_release.cue).
#LocalFile: "release-cron/README.md" | "release-notes/README.md" | "release-cron/cron.js" | "release-cron/release-cron.ts"

#PSource: #Source | {
	file!:  "pronto:AGENTS.md" | "pronto:docs/history/agent-rules.md" | "pronto:docs/release-cron.md" | #LocalFile
	quote!: string & =~"^.{10,240}$"
}

#PRule: {
	says!:  string
	short?: string
	src!:   #PSource
}

// The causes release-cron records for a run (release-cron/schema.cue causes); a run with none has "".
_releaseCauses: ["noVerdict", "rehearsalFailed", "rehearsalStopped", "previewFailed", "previewStopped", "previewNotStarted", "endedBeforeSlot", "signal", "treeMoved", "androidFailed", "preReleaseRefused", "hung"]
#ReleaseCause: or(_releaseCauses)

// The flat facts the top state is decided on, derived from #ReleaseIn (flow.js releaseFactsOf derives the same, held by the cases).
#ReleaseFacts: {
	running: bool
	// The phase of this app's run (release-active, only when its line is this app's), else "".
	phase: "" | "slot" | "rehearse" | "android" | "preview" | "release" | "confirm"
	// The last run's outcome while the loop has not handled it (the release's record, the failure's fix-first issue).
	unhandled: "" | "released" | "failed"
	paused:    bool
	// A run is due: the gap elapsed, no run yet, a CD job's commit, or main moved past a failed commit by a change that concerns it.
	due: bool
}
#ReleaseGuard: {
	eq?: {for k, v in #ReleaseFacts {(k)?: v}}
	ne?: {for k, v in #ReleaseFacts {(k)?: v}}
}

// Whether a guard holds on the release facts.
#RHolds: {
	g: #ReleaseGuard
	F: #ReleaseFacts
	_eq: [if g.eq != _|_ {g.eq}, {}][0]
	_ne: [if g.ne != _|_ {g.ne}, {}][0]
	_missEq: [for k, v in _eq if F[k] != v {k}]
	_missNe: [for k, v in _ne if F[k] == v {k}]
	ok: len(_missEq)+len(_missNe) == 0
}

// The facts the flags and the driver are decided on (flow.js flagFactsOf derives the same, held by the cases): the top state, whether the last
// run gave no verdict (bisect.noVerdictCauses), whether the lead's lease is fresh (touched less than driverLeaseMin ago).
#ReleaseFlagFacts: {
	top: or([for k, _ in workflow.release.states {k}])
	noVerdict:  bool
	leaseFresh: bool
}
#ReleaseFlagGuard: {
	eq?: {for k, v in #ReleaseFlagFacts {(k)?: v}}
	ne?: {for k, v in #ReleaseFlagFacts {(k)?: v}}
}

// Whether a guard holds on the flag facts.
#RFHolds: {
	g: #ReleaseFlagGuard
	F: #ReleaseFlagFacts
	_eq: [if g.eq != _|_ {g.eq}, {}][0]
	_ne: [if g.ne != _|_ {g.ne}, {}][0]
	_missEq: [for k, v in _eq if F[k] != v {k}]
	_missNe: [for k, v in _ne if F[k] == v {k}]
	ok: len(_missEq)+len(_missNe) == 0
}

workflow: release: {
	// 2 h after a run ends, released or failed (`gap: 120`); the lead's lease is fresh for 30 min.
	gapMin:         120
	driverLeaseMin: 30

	// The loop's top row, one per app. `next` are the states it may go to. A failure never ends the
	// loop: failed goes to its fix-first issue and the next gap starts, so `failed` ends in waiting-gap.
	states: [string]: {
		says!: string
		next!: [...("waiting-gap" | "fetching" | "rehearsing" | "releasing" | "released" | "failed" | "paused")]
		src!: #PSource
	}
	states: {
		"waiting-gap": {
			says: "2 h after the last run ended, released or failed, and no run is due: nothing starts"
			next: ["fetching", "paused"]
			src: {file: "pronto:docs/release-cron.md", quote: "the next, for ever (`gap: 120`"}
		}
		fetching: {
			says: "a run is due: it releases main as it fetches it, never an older commit"
			next: ["rehearsing", "failed", "waiting-gap", "fetching"]
			src: {file: "pronto:docs/release-cron.md", quote: "which releases main as it fetches it (never an older commit)"}
		}
		rehearsing: {
			says: "the rehearsal runs on a slot of the pool (and the preview beside it); its exit status gates the release"
			next: ["releasing", "failed"]
			src: {file: "pronto:docs/release-cron.md", quote: "Its exit status gates the production release"}
		}
		releasing: {
			says: "release, then confirm: the app's release command is run by the loop alone, and a change reaches production when its run releases it"
			next: ["released", "failed"]
			src: {file: "pronto:docs/history/agent-rules.md", quote: "main and its run releases it."}
		}
		released: {
			says: "production serves the commit: the release's record is made, and the gap starts"
			next: ["waiting-gap"]
			src: {file: "release-cron/README.md", quote: "its GitHub Release is made (`release-notes/release-notes.ts <app> publish <revision>`)"}
		}
		failed: {
			says: "the run failed: before its release step (a rehearsal, preview or android failure, a run that ended before its slot) nothing was released; at or after the release or confirm phase the new revision may already be serving, so check which revision is serving before saying what is live. The failure's fix is the first work of the agent that fixes it; the next run waits the gap, or starts at once when main moves past the failed commit by a change that concerns the failure"
			next: ["waiting-gap", "fetching"]
			src: {file: "pronto:docs/history/agent-rules.md", quote: "A failed release's fix is the first work of"}
		}
		paused: {
			says: "the owner paused release-cron (the file `paused`): a run that starts skips, and says so"
			next: ["waiting-gap", "fetching"]
			src: {file: "pronto:docs/release-cron.md", quote: "a paused run started by `cd` skips, and says so in the job's summary."}
		}
	}

	// The loop's top state as an ordered guard table, as the PR machine's states are: the first row whose `when` holds on
	// the #ReleaseFacts is the state (flow.js releaseState reads this, held equal to the CUE by the cases). A guard is a
	// conjunction of `eq` and `ne`; `{}` holds on any facts. A row is tried only after the rows above it failed, so the
	// third row's guard names `paused: false, unhandled: ""`, which the rows above it ruled out for the rows below.
	top: [...{name!: or([for k, _ in states {k}]), when!: [_, ...] & [...#ReleaseGuard]}] & [
		{name: "rehearsing", when: [for p in ["slot", "rehearse", "android", "preview"] {eq: {running: true, phase: p}}]},
		{name: "releasing", when: [for p in ["release", "confirm"] {eq: {running: true, phase: p}}]},
		{name: "fetching", when: [{eq: {running: true}}, {eq: {due: true, paused: false, unhandled: ""}}]},
		{name: "released", when: [{eq: {unhandled: "released"}}]},
		{name: "failed", when: [{eq: {unhandled: "failed"}}]},
		{name: "paused", when: [{eq: {paused: true}}]},
		{name: "waiting-gap", when: [{}]},
	]

	// Who starts the runs: the lead's Claude Code session while its lease (`<state>/driver`) was touched
	// in the last driverLeaseMin minutes, else the `cd` workflow.
	driver: {
		says:  "the lead session starts the runs while `driver` was touched within 30 min, else the cd workflow does; a stale lease hands the runs back by itself"
		short: "the lead session starts the runs while `driver` was touched within 30 min, else the cd workflow; a stale lease hands them back"
		src: #PSource & {file: "pronto:docs/history/agent-rules.md", quote: "fresh `driver` lease in its state dir (touched within 30 min)"}
	}

	// Who drives, as an ordered guard table over the flag facts: the first row whose `when` holds names the driver.
	drivers: [...{name!: "lead" | "cd", when!: [_, ...] & [...#ReleaseFlagGuard]}] & [
		{name: "lead", when: [{eq: {leaseFresh: true}}]},
		{name: "cd", when: [{}]},
	]

	// What a run's state sets going, each a table of guards on the flag facts (a flag is true when some guard of its table holds;
	// flow.js releaseState reads these, held equal to the CUE by the cases). A failed release is bisected unless it said nothing of a
	// commit, and its fix is the first work of the agent that fixes it; a released one has its record to make.
	flags: {
		bisects: [...#ReleaseFlagGuard] & [{eq: {top: "failed", noVerdict: false}}]
		fixFirst: [...#ReleaseFlagGuard] & [{eq: {top: "failed"}}]
		record: [...#ReleaseFlagGuard] & [{eq: {top: "released"}}]
	}

	rules: [...#PRule] & [
		{
			says: "only the loop releases an app that has a release_cron.cue"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "An app with a `release_cron.cue` is released only by its release-cron run"}
		},
		{
			says: "an agent never runs release@gcp or release@k8s for such an app"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "it never runs `release@gcp` or `release@k8s` for that app"}
		},
		{
			says: "nor --rc, --preview=rc or a rollback by hand: a change reaches production once it is on main and its run releases it"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "never `--rc`, `--preview=rc` or a rollback by hand"}
		},
		{
			says: "a release is only of main, as the run fetches it"
			src: {file: "pronto:docs/release-cron.md", quote: "which releases main as it fetches it (never an older commit)"}
		},
		{
			says:  "a run starts 2 h after the last one ended, released or failed (gap: 120)"
			short: "a run starts 2 h after the last one ended, released or failed"
			src: {file: "pronto:docs/release-cron.md", quote: "the next, for ever (`gap: 120`"}
		},
		{
			says:  "one release per app at a time; apps release in parallel"
			short: "one release per app at a time, apps in parallel"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "Releases of different apps run in parallel"}
		},
		{
			says: "the rehearsal's exit status gates the release: a failed rehearsal never releases"
			src: {file: "pronto:docs/release-cron.md", quote: "Its exit status gates the production release"}
		},
		{
			says:  "a failed release's fix is the first work of the agent that fixes it"
			short: "a failed release's fix is its fixer's first work"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "A failed release's fix is the first work of"}
		},
		{
			says:  "a failed release's fix must be high priority for the release engineer: filed as a P1 bug, which jumps the queue"
			short: "a failed release's fix is filed as a P1 bug for the release engineer, which jumps the queue"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "Fixes from production deploy must be high priority for"}
		},
		{
			says:  "a release that must not wait, or must not happen, is the owner's call, made by pausing release-cron, never by racing it"
			short: "a release that must not wait or must not happen is the owner's call: the owner pauses release-cron, never races it"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "A release that must not wait, or must not happen, is the user's"}
		},
		{
			says: "a flaky scenario is a bug fixed at its cause: a retry, a longer timeout or a fixed sleep is not a fix"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "A flaky scenario is a bug in the app or the harness, fixed at its cause"}
		},
		{
			says:  "an ordinary scenario failure is not retried (no RETRY_FAILED): one failure fails the pass; only a wedged browser is run again"
			short: "an ordinary scenario failure is not retried (no RETRY_FAILED): one failure fails the pass; only a wedged browser reruns"
			src: {file: "pronto:docs/release-cron.md", quote: "hand, retries an ordinary scenario failure (no `RETRY_FAILED`): one failure fails the pass; only a wedged browser is run"}
		},
		{
			says:  "after a failed release, at or after the release or confirm phase the new revision may already be serving: check which revision is serving before saying what is live"
			short: "after a failed release, check which revision is serving before saying what is live"
			src: {file: "pronto:docs/release-cron.md", quote: "What is serving is that ref, and empty when there is none"}
		},
		{
			says: "a failed run's next run starts at once, without the gap, when main moves past the failed commit with a change that concerns the failure"
			src: {file: "pronto:docs/release-cron.md", quote: "retried without the gap only when main's change since its commit touches what the failed checks read"}
		},
	]

	forbid: [...#PRule] & [
		{
			says: "release@gcp, release@k8s, --rc, --preview=rc or a rollback by hand for an app the loop releases"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "never `--rc`, `--preview=rc` or a rollback by hand"}
		},
		{
			says: "racing the loop to release sooner"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "A release that must not wait, or must not happen, is the user's"}
		},
		{
			says: "releasing a commit that is not main's as fetched"
			src: {file: "pronto:docs/release-cron.md", quote: "which releases main as it fetches it (never an older commit)"}
		},
		{
			says: "two releases of one app at once"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "A brief to another agent says \"one release per app\", never \"one release at a time\"."}
		},
		{
			says:  "a retry, a longer timeout or a fixed sleep as the fix of a flaky scenario"
			short: "a retry, a longer timeout or a fixed sleep as a flaky scenario's fix"
			src: {file: "pronto:docs/history/agent-rules.md", quote: "A flaky scenario is a bug in the app or the harness, fixed at its cause"}
		},
	]

	// What a failed release sets going besides the fix-first issue (devflow/fixfirst.js): the bisect,
	// a machine of its own. A rehearsal that gave no verdict (exit 3, 124 or 128 and above) is never bisected.
	bisect: {
		states: [string]: {
			says!: string
			next!: [...("skipped" | "running" | "cloud-only" | "inconclusive" | "stopped" | "culprit")]
			src!: #PSource
		}
		states: {
			skipped: {
				says: "flags, time or the machine's load decide the failure: no commit is named, and why is recorded before the first check"
				next: []
				src: {file: "pronto:docs/release-cron.md", quote: "It records why in `bisects.jsonl` and stops, before its first check."}
			}
			running: {
				says: "checks run at the lowest priority, one bisect at a time; it yields to any release-cron run that takes the run's lock, keeping its verdicts"
				next: ["skipped", "running", "cloud-only", "inconclusive", "culprit"]
				src: {file: "pronto:docs/release-cron.md", quote: "it yields to any release-cron run that takes the run's lock"}
			}
			"cloud-only": {
				says: "the check passes on the failing commit: a release failure only the cloud shows, nothing is bisected and the range is told to the lead"
				next: []
				src: {file: "release-cron/README.md", quote: "A release failure that passes there shows only in the cloud: nothing is bisected and the range is told to the lead."}
			}
			inconclusive: {
				says: "a check that judged nothing is written down and the run stays open for the next bisect, twice"
				next: ["running", "stopped"]
				src: {file: "release-cron/README.md", quote: "the third inconclusive check records the bisect as stopped, no commit named."}
			}
			stopped: {
				says: "the third inconclusive check of a run: the bisect is stopped and no commit is named"
				next: []
				src: {file: "release-cron/release-cron.ts", quote: "the third inconclusive check of run"}
			}
			culprit: {
				says: "a merge is named and its pull request told once per culprit"
				next: []
				src: {file: "release-cron/README.md", quote: "The culprit is mapped to its pull request (`Merge pull request #N from …`, or a squash's trailing `(#N)`)"}
			}
		}
		// A culprit is told only once.
		toldOnce: #PRule & {
			says: "a culprit is told once on its pull request"
			src: {file: "release-cron/README.md", quote: "Once per culprit."}
		}
		// The exit codes of a rehearsal that judged no tree.
		noVerdictExits: [3, 124]
		noVerdictFrom: 128
		// The causes release-cron records for a run that says nothing of a commit (cron.js noVerdictRun): a rehearsal
		// that gave no verdict, one stopped because the preview failed first, a signal, a tree that moved, a pre-release check that refused, a rehearsal ended past its ceiling (`hung`), a preview that could not be started (`previewNotStarted`: its cancel marker, the machine's).
		noVerdictCauses: ["noVerdict", "rehearsalStopped", "signal", "treeMoved", "preReleaseRefused", "hung", "previewNotStarted"]
		noVerdict: #PRule & {
			says:  "a rehearsal that gave no verdict (exit 3, 124 or 128 and above), or one ended past its ceiling as `hung`, ends the run as such and is never bisected"
			short: "a rehearsal with no verdict (exit 3, 124 or 128 and above) ends the run as such and is never bisected"
			src: {file: "release-cron/README.md", quote: "A rehearsal that gave no verdict (exit 3, 124 or 128 and above) ends the run as"}
		}
		forbid: [...#PRule] & [
			{
				says: "reverting a merged pull request, from a bisect or on its own"
				src: {file: "release-cron/README.md", quote: "bisect never reverts a merged"}
			},
			{
				says: "releasing from a bisect"
				src: {file: "release-cron/README.md", quote: "it never reverts, never releases and never calls `release@gcp`."}
			},
			{
				says: "release@gcp from a bisect"
				src: {file: "release-cron/README.md", quote: "it never reverts, never releases and never calls `release@gcp`."}
			},
			{
				says: "holding a release up: the bisect yields to any run"
				src: {file: "pronto:docs/release-cron.md", quote: "A bisect never holds a release up"}
			},
		]
	}

	// What a released release leaves to do, each step apart: none changes the outcome, a tag or a
	// Release is never deleted or moved, and a failed one is repaired by hand.
	record: {
		steps: [string]: {
			says!: string
			ends!: [...("published" | "sent" | "told" | "announced" | "failed")]
			src!: #PSource
		}
		steps: {
			notes: {
				says: "the app's release notes are published as a GitHub Release (`published` or `failed (exit N)`)"
				ends: ["published", "failed"]
				src: {file: "release-cron/README.md", quote: "records `notes` (`published` or `failed (exit N)`) and its outcome never changes with it."}
			}
			maps: {
				says: "when the app has pronto-errors, its source maps are sent to GlitchTip (`sent` or `failed (exit N)`)"
				ends: ["sent", "failed"]
				src: {file: "release-cron/README.md", quote: "The run records `maps` (`sent` or `failed (exit N)`)"}
			}
			board: {
				says: "the dev flow's board is told: the app's Merged issues the release holds go Live, a flagless fix Done (`board told` or `board failed`)"
				ends: ["told", "failed"]
				src: {file: "pronto:docs/release-cron.md", quote: "The run's line says `board told` or `board failed"}
			}
			announced: {
				says: "the GitHub Release tagged <app>/<revision> on the released commit"
				ends: ["announced"]
				src: {file: "pronto:docs/release-cron.md", quote: "Each release that goes live gets a GitHub Release, tagged `brawl-chess/<revision>` on the released"}
			}
		}
		rules: [...#PRule] & [
			{
				says:  "no record step changes the release's outcome: a board that cannot be reached, notes or maps that fail leave it released"
				short: "no record step changes the release's outcome: an unreachable board or failing notes or maps leave it released"
				src: {file: "pronto:docs/release-cron.md", quote: "a board that cannot be reached never changes the run's outcome"}
			},
			{
				says: "a tag or a Release is never deleted or moved"
				src: {file: "release-notes/README.md", quote: "A tag or a Release is never deleted or moved."}
			},
			{
				says:  "a failed record is repaired by hand: re-running publish is safe, and an existing Release is edited, not remade"
				short: "a failed record is repaired by hand: re-running publish is safe; an existing Release is edited, not remade"
				src: {file: "release-notes/README.md", quote: "A re-run is safe: a"}
			},
		]
	}
}

// What the loop is doing, from the facts release-cron's state holds. A run is going while the pid in
// `<state>/lock` answers `kill -0` (`running`). `active` is `~/.cache/pronto/release-active`'s line, one file for the
// whole machine, so it names the phase of a run of this app only when its `app` is this one (the run writes it at its
// slot and updates it at each step, never `rehearse+preview`; a cloud rehearsal has none until `release`). `lastRun` is the
// last line of `runs.jsonl`: its outcome (causes.js) and cause (`cause`, "" for none), which decide everything about an
// ended run; the process's exit code decides nothing (a released run exits 1 when its flags bookkeeping failed, a skip
// exits 0, a signal 130), so `exit` is carried and never read. `unhandled` is whether the lead's loop has not yet filed
// the failure's fix-first issue or made the release's record. Times are epoch milliseconds: `lastEnd` the end of the last
// run that released or failed (`last`). `mainMovedConcerning`: main moved past the failed commit by a change that
// concerns what failed (release-cron.ts early()); `forceNow` is RELEASE_CRON_NOW.
#ReleaseIn: {
	app:     string
	now:     int
	running: *false | bool
	active: *null | {
		app:   string
		phase: "slot" | "rehearse" | "android" | "preview" | "release" | "confirm"
	}
	lastRun: *null | {
		outcome: "released" | "failed" | "skipped" | "dry" | "bisect" | "stopped"
		cause:   *"" | #ReleaseCause
	}
	unhandled:           *false | bool
	lastEnd:             *null | int
	gapMin:              *workflow.release.gapMin | (int & >0)
	exit:                *0 | int
	paused:              *false | bool
	mainMovedConcerning: *false | bool
	forceNow:            *false | bool
	driverTouched:       *null | int
}

#Release: {
	in: #ReleaseIn

	// A run is due after the gap; at once for the first run, for a CD job's commit (RELEASE_CRON_NOW), and after a failed
	// run once main moved past its commit by a change that concerns the failure.
	_failed: [if in.lastRun != null if in.lastRun.outcome == "failed" {true}, false][0]
	_due: [
		if in.lastEnd == null {true},
		if in.forceNow {true},
		if in.mainMovedConcerning && _failed {true},
		in.now >= in.lastEnd+in.gapMin*60000,
	][0]

	// The phase of this app's run, from release-active only when the line is this app's.
	_phase: [
		if in.active != null if in.active.app == in.app {in.active.phase},
		"",
	][0]

	// The flat facts the top state is decided on.
	facts: #ReleaseFacts & {
		running: in.running
		phase:   _phase
		unhandled: [
			if in.unhandled && in.lastRun != null if in.lastRun.outcome == "released" {"released"},
			if in.unhandled && in.lastRun != null if in.lastRun.outcome == "failed" {"failed"},
			"",
		][0]
		paused: in.paused
		due:    _due
	}

	// The first row of workflow.release.top whose `when` holds on the facts.
	_topHit: [for r in workflow.release.top if len([for g in r.when if (#RHolds & {"g": g, F: facts}).ok {g}]) > 0 {r}]
	top: _topHit[0].name

	// Whether the lead's lease is fresh: touched strictly less than driverLeaseMin ago (cd's `find -mmin -30`).
	_leaseFresh: [if in.driverTouched != null if in.now-in.driverTouched < workflow.release.driverLeaseMin*60000 {true}, false][0]

	// A run that gave no verdict is never bisected (cron.js noVerdictRun); a run skipped, stopped by a signal or dry is none of the states the flags name.
	_noVerdict: [if in.lastRun != null if list.Contains(workflow.release.bisect.noVerdictCauses, in.lastRun.cause) {true}, false][0]

	_flagFacts: #ReleaseFlagFacts & {"top": top, noVerdict: _noVerdict, leaseFresh: _leaseFresh}
	_flag: {for f, tbl in workflow.release.flags {(f): len([for g in tbl if (#RFHolds & {"g": g, F: _flagFacts}).ok {g}]) > 0}}
	_driverHit: [for r in workflow.release.drivers if len([for g in r.when if (#RFHolds & {"g": g, F: _flagFacts}).ok {g}]) > 0 {r}]

	// Who drives: the first row of workflow.release.drivers that holds. The flags: some guard of each table holds.
	driver:   _driverHit[0].name
	bisects:  _flag.bisects
	fixFirst: _flag.fixFirst
	record:   _flag.record
}
