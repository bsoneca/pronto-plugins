// The event log of the dev flow's machines: one `#Event` each time a pull request, an issue or an app's release
// loop moves from one state of its machine to another, rebuilt from the sources' own history by devflow/replay.js
// (pure) and read by devflow/events.ts. An event holds ids, times, states and facts, never free text: a comment's
// body, a title and a run's `why` are read once, reduced to what a machine reads, and dropped, so a field named
// `body`, `title` or `why` is refused (the cases at the foot).
package devflow

#MachineName: "pr" | "issue" | "release"

// The states of the PR machine, in the words of workflow_pr.cue.
#PrStateName: or([for s in workflow.pr.states {s.name}])

#Event: {
	machine!: #MachineName
	// What the machine is about: a pull request is `owner/repo#n`.
	id!: string
	// The instant of the move: UTC, to the second or finer.
	at!:   =~"^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d(\\.\\d+)?Z$"
	from!: string | null
	to!:   string
	// The version of the thing the facts were read for: a pull request's head, its first 8 hex digits.
	head?: string
	// The index of the guard of the state's `when` that held first (flow.js prState).
	guard?: int & >=0
	// The facts the machine was decided on, those the source could recover for that instant.
	facts?: {...}
	// Facts that decide the state and that the source cannot say for that instant: `to` is then the state with them
	// at the value that blocks least, and a reader shows it as `state?`. Never guessed into `facts`.
	unknown?: [...string]
	// What moved it: the kind, and a short reference (a check's name, a head's 8 hex digits, a label).
	src!: {
		kind!: #PrSrc | #IssueSrc | #ReleaseSrc
		ref?:  =~"^[A-Za-z0-9 ()_.:#-]{1,64}$"
	}
}

#PrSrc:      "push" | "check" | "comment" | "label" | "automerge" | "draft" | "base" | "merge" | "close" | "deadline"
#IssueSrc:   "create" | "move"
#ReleaseSrc: "start" | "step" | "end" | "skip" | "deadline"

#PrEvent: #Event & {
	machine: "pr"
	id:      =~"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#\\d+$"
	from:    null | #PrStateName
	to:      #PrStateName
	// The head the facts were read for: its first 8 hex digits.
	head!:  =~"^[0-9a-f]{8}$"
	facts!: #Partial
	unknown?: [...#FactName]
	src: kind: #PrSrc
}

// An issue's role, as flow.js issueReplay maps the board's state to the flow's words (workflow.issue.roles, and cancelled).
#IssueRole: or(workflow.issue.roles) | "cancelled"

#IssueFacts: {lane?: "engineer" | "SRE" | "architect"}

// An issue moved from one role to another: the first event is its creation (`from: null`, `src.kind: create`); a board that
// does not say where an issue began has no creation event and starts at the first move. The key is the whole of what the issue
// is: nothing of its title, description or comments, nor who moved it, is kept.
#IssueEvent: #Event & {
	machine: "issue"
	// The key: PRONTO-123.
	id:   =~"^[A-Z]{2,12}-\\d+$"
	from: null | #IssueRole
	to:   #IssueRole
	// The lane as read now (flow.js laneOf), not as it was at the move: an issue moved between lanes counts in its current one.
	// The one value the lane-wise measures group by.
	facts?: #IssueFacts
	src: {kind: #IssueSrc}
}

#ReleaseStateName: or([for k, _ in workflow.release.states {k}])

// The names of the steps of a run, as release-cron/schema.cue `steps` writes them.
#ReleaseStep: "prepare" | "slot" | "rehearse" | "android" | "preview" | "rehearse+preview" | "pre-release" | "release" | "confirm" | "error"

// The facts of a release event: the machine's own (#ReleaseFacts) and, on a run's `end` event, what its line says.
#ReleaseEventFacts: {
	for k, v in #ReleaseFacts {(k)?: v}

	// On a run's `end` event only. Change 3 reads outcomes and step time from here, never from the time spent in a state.
	outcome?: "released" | "failed" | "stopped"
	cause?:   #ReleaseCause | ""
	// Seconds each step took, as the line has them.
	steps?: {[#ReleaseStep]: int & >=0}
	gapMin?: int & >0
	// How long the run took, in seconds: its start is not always an event (after a gap's deadline the loop is already fetching), so the end carries it.
	runSec?: int & >=0
}

// An app's release loop moved from one state of workflow.release.top to another. Built from the app's runs.jsonl, whose `why` (free text,
// often a shell line holding local paths) is never kept.
#ReleaseEvent: #Event & {
	machine: "release"
	// The app: `brawl-chess`.
	id:   =~"^[a-z0-9][a-z0-9-]{0,62}$"
	from: null | #ReleaseStateName
	to:   #ReleaseStateName
	// The commit of the run, its first 8 hex digits.
	head?: =~"^[0-9a-f]{8}$"
	// The index of the guard of the matched row of workflow.release.top that held first.
	guard?: int & >=0
	facts!: #ReleaseEventFacts
	unknown?: [..."unhandled"]
	// start: the run's commit; step: the phase entered; end: the outcome; skip: `paused`; deadline: `gapMin 120`.
	src: {kind: #ReleaseSrc}
}

// What a replay reads that no timeline event records, and from when it can read the rest. Each marker's start is
// the date the commit that began to write it reached main (UTC: a squash commit's date, or the merge commit's); a fact that comes from a marker is unknown before that instant, never
// false. `held` is the automerge held marker, `opus` the Opus review marker, `p2` the reply that files a P2,
// `ownerYes` the owner's settle marker and `codexState` the Codex round marker.
events: {
	markerSince: {
		held: {at: "2026-11-18T18:21:36Z", commit: "bsoneca/pronto f91c096d5 (merge of #1463, PRONTO-683, into main)", src: {file: "devflow/flow.js", quote: "`<!-- automerge: gate-changed-<head8> -->` only from github-actions[bot] or the repository's owner"}}
		opus: {at: "2026-12-04T17:30:32Z", commit: "bsoneca/pronto-plugins c40261d (squash merge of #750, PRONTO-2782: the PR machine)", src: {file: "devflow/flow.js", quote: "`<!-- opus-review: <head40> code=pass security=pass|n/a -->`"}}
		p2: {at: "2026-12-04T17:30:32Z", commit: "bsoneca/pronto-plugins c40261d (squash merge of #750, PRONTO-2782: the PR machine)", src: {file: "devflow/flow.js", quote: "`p2: PRONTO-n <reviewer>: <file>:<line>` reply only from the owner"}}
		ownerYes: {at: "2026-12-04T19:04:28Z", commit: "bsoneca/pronto-plugins d145cdd (squash merge, PRONTO-2784: owner-ask marker)", src: {file: "devflow/flow.js", quote: "The owner's yes for a held file is a settle marker of a trusted comment for the full head"}}
		codexState: {at: "2026-11-22T11:39:21Z", commit: "bsoneca/pronto 9d4d3ed93 (merge of #1633, Codex memory and rounds, into main)", src: {file: "devflow/flow.js", quote: "`<!-- codex-state: ... round=N -->` or `<!-- codex-review: <name> -->` comment"}}
	}
	// The values the booleans and enums of #Facts take, for the replay to try each when a fact is unknown. A fact not
	// listed is a whole number: its values are 0 and each `min` of a guard of the machine.
	domains: {
		for k in ["merged", "open", "draft", "noAutomerge", "baseMain", "conflict", "redOther", "held", "ownerOnlyGithub", "githubTouched", "prereviewed", "ownerYes", "keyed", "scenarioChanged", "scenariosMarked", "flagWithoutCases", "opusCode", "opusSecurity", "armed", "leadMerges"] {(k): [true, false]}
		ci: ["none", "pending", "success", "failure"]
		gate: ["none", "pending", "success", "failure"]
		codexSecurity: ["pass", "block", "none"]
		codexPractices: ["pass", "block", "none"]
	}
}

// What the replay of a release (replay.js releaseReplay) reads that the log of runs does not say.
events: release: {
	// The release-active phase each step ran under (release-cron.ts active() calls); null keeps the previous one. `prepare` runs before any phase: "".
	stepPhase: {prepare: "", slot: "slot", rehearse: "rehearse", "rehearse+preview": "rehearse", android: "android", preview: "preview", "pre-release": null, release: "release", confirm: "confirm", error: null}
	// The two facts the log never says. They are taken as false at every instant, never listed as unknown: their only effect is to start a run before
	// the gap ends (`forceNow`: RELEASE_CRON_NOW; `mainMovedConcerning`: main moved past a failed commit by a change that concerns it), and every run start
	// is in the log. The replay can miss at most one tick (poll, 10 minutes) of `fetching` before such a run. Listing them unknown would put `?` on every gap.
	assumed: {forceNow: false, mainMovedConcerning: false, pausedTickMin: 10, pausedHold: 1.5, tickWindow: 1.5}
	// `tickWindow`: a run that starts up to this many polls after the loop was due, with no skip written between, is read as a tick whose lag is kept by the release what-ifs (whatif.js); later, it waited for something new.
	// `paused` is held from the newest paused line for `pausedHold` polls: a paused loop writes a line every poll, a second or so more than the poll apart, so a hold of exactly one
	// poll would flicker while the pause is on. The poll is the one given to the replay, else `pollMin` for the app (release-cron's `poll`, per app: neither runs.jsonl nor the log
	// says it, so this holds only what is written here), else the median spacing of the app's paused lines (three pairs within an hour), else `pausedTickMin`, release-cron's default.
	// A run's start proves the pause over. The error left: a pause lifted inside the gap shows for up to 1.5 polls, and the loop's `paused` file is never read.
	pollMin: {[string]: number & >0}
	// The causes a run's `cause` may name (#ReleaseCause): any other is read as none.
	causes: _releaseCauses
	// The values `unhandled` (the loop has not handled the last run) is tried at when it is unknown.
	unknownDomains: {unhandled: [false, true]}
}

// Each listed value is one its fact takes.
_domainsOk: {for k, vs in events.domains for i, v in vs {"\(k)/\(i)": #Facts[k] & v}}

// A body or a title in an event, or free text in its facts, or a state the machine has not, is refused.
_prEvent: {
	machine: "pr"
	id:      "bsoneca/pronto#1"
	at:      "2026-12-04T10:00:00Z"
	from:    null
	to:      "checking"
	head:    "abcdef01"
	facts: {ci: "pending"}
	src: {kind: "push", ref: "abcdef01"}
}
eventRefusals: {
	ok: (#PrEvent & _prEvent).to == "checking"
	body: ((#PrEvent & _prEvent & {body: "a comment"}).to == _|_) & true
	title: ((#PrEvent & _prEvent & {title: "a title"}).to == _|_) & true
	factsFreeText: ((#PrEvent & _prEvent & {facts: {why: "a shell line"}}).to == _|_) & true
	unknownState: ((#PrEvent & _prEvent & {to: "paused"}).to == _|_) & true
	unknownFact: ((#PrEvent & _prEvent & {unknown: ["mood"]}).to == _|_) & true
	badTime: ((#PrEvent & _prEvent & {at: "yesterday"}).to == _|_) & true
}

// An issue's and a release's events: a title, a free-text fact, a key that is none, a role or state the machine has not, a fact or step it has not, a head
// that is not 8 hex digits are refused.
_issueEvent: {
	machine: "issue"
	id:      "PRONTO-12"
	at:      "2026-12-04T10:00:00Z"
	from:    "ready"
	to:      "implementing"
	facts: {lane: "engineer"}
	src: {kind: "move"}
}
_issueCreate: {machine: "issue", id: "PRONTO-12", at: "2026-12-04T09:00:00Z", from: null, to: "backlog", src: {kind: "create"}}
_releaseEvent: {
	machine: "release"
	id:      "brawl-chess"
	at:      "2026-12-04T15:49:36Z"
	from:    "releasing"
	to:      "waiting-gap"
	head:    "b46c894f"
	guard:   0
	facts: {running: false, phase: "", unhandled: "", paused: false, due: false, outcome: "released", cause: "", steps: {prepare: 12, "rehearse+preview": 6428, release: 1187, confirm: 13}, gapMin: 120}
	src: {kind: "end", ref: "released"}
}
eventRefusals: {
	issueOk:       (#IssueEvent & _issueEvent).to == "implementing"
	issueOkCreate: (#IssueEvent & _issueCreate).from == null
	issueTitle: ((#IssueEvent & _issueEvent & {title: "a title"}).to == _|_) & true
	issueFactsFreeText: ((#IssueEvent & _issueEvent & {facts: {why: "a shell line"}}).to == _|_) & true
	issueBadId: ((#IssueEvent & _issueEvent & {id: "pronto-1"}).to == _|_) & true
	issueUnknownRole: ((#IssueEvent & _issueEvent & {to: "paused"}).to == _|_) & true
	issueBadSrc: ((#IssueEvent & _issueEvent & {src: {kind: "push"}}).to == _|_) & true
	releaseOk: (#ReleaseEvent & _releaseEvent).to == "waiting-gap"
	releaseWhy: ((#ReleaseEvent & _releaseEvent & {facts: {why: "the rehearsal failed (exit 1): nothing released"}}).to == _|_) & true
	releaseTitle: ((#ReleaseEvent & _releaseEvent & {title: "a title"}).to == _|_) & true
	releaseUnknownState: ((#ReleaseEvent & _releaseEvent & {to: "deploying"}).to == _|_) & true
	releaseUnknownFact: ((#ReleaseEvent & _releaseEvent & {unknown: ["mood"]}).to == _|_) & true
	releaseStepNotAStep: ((#ReleaseEvent & _releaseEvent & {facts: {steps: {deploy: 3}}}).to == _|_) & true
	releaseBadHead: ((#ReleaseEvent & _releaseEvent & {head: "b46c894fabc"}).to == _|_) & true
	releaseBadSrc: ((#ReleaseEvent & _releaseEvent & {src: {kind: "merge"}}).to == _|_) & true
}
