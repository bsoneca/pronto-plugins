// The event log of the dev flow's machines: one `#Event` each time a pull request (later an issue or a
// release, change 2b) moves from one state of its machine to another, rebuilt from the sources' own history
// by devflow/replay.js (pure) and read by devflow/events.ts. An event holds ids, times, states and facts, never
// free text: a comment's body and a title are read once, reduced to the marker lines the PR machine reads, and
// dropped, so a field named `body` or `title` is refused (the cases at the foot).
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
		kind!: "push" | "check" | "comment" | "label" | "automerge" | "draft" | "base" | "merge" | "close" | "deadline"
		ref?:  =~"^[A-Za-z0-9 ()_.:#-]{1,64}$"
	}
}

#PrEvent: #Event & {
	machine: "pr"
	id:      =~"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#\\d+$"
	from:    null | #PrStateName
	to:      #PrStateName
	// The head the facts were read for: its first 8 hex digits.
	head!:  =~"^[0-9a-f]{8}$"
	facts!: #Partial
	unknown?: [...#FactName]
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
		for k in ["merged", "open", "draft", "noAutomerge", "baseMain", "conflict", "redOther", "held", "ownerOnlyGithub", "ownerYes", "opusCode", "opusSecurity", "armed", "leadMerges"] {(k): [true, false]}
		ci: ["none", "pending", "success", "failure"]
		gate: ["none", "pending", "success", "failure"]
		codexSecurity: ["pass", "block", "none"]
		codexPractices: ["pass", "block", "none"]
	}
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
