// The metrics of the dev flow's machines (devflow/flow.js machineStats, leadStages, compareWindows, flowVerdict; schema devflow/stats.cue) on fixed event
// fixtures, and the page that shows them (devflow/render.js flowHtml). The fixtures are real events (checked against #PrEvent, #IssueEvent and
// #ReleaseEvent), the figures are worked out by hand in the comments, and every expected output is vetted against its shape in stats.cue, so a
// figure that is not a count, a time or a share fails the file before it runs. The window is 2026-11-29 to 2026-12-06.
package unit

import (
	"list"
	"strconv"
	df "github.com/bsoneca/pronto-plugins/devflow"
)

_win: {from: "2026-11-29T00:00:00Z", to: "2026-12-06T00:00:00Z"}
// The window of _lead's issue with the run that releases it still going: it ends at 20:00 on the 30th, an hour into the run (19:00 to 21:00).
_winMid: {from: "2026-11-29T00:00:00Z", to: "2026-11-30T20:00:00Z"}
_winPrev: {from: "2026-11-22T00:00:00Z", to: "2026-11-29T00:00:00Z"}

#PE: df.#PrEvent & {head: *"abcdef01" | string, facts: *{} | {...}, src: {kind: *"push" | _}}
#IE: df.#IssueEvent & {src: {kind: *"move" | _}}
#RE: df.#ReleaseEvent & {facts: *{} | {...}}

_A: "bsoneca/pronto#1"
_B: "bsoneca/pronto#2"
_C: "bsoneca/pronto#3"

// A: checking, codex-fix (round 1), checking, codex-fix (round 2), checking, red, checking, green, merged: eight hours.
// B: checking, green, merged: an hour. C: draft, then closed. D merged before the window and E is still open: neither counts.
_ev: pr: [
	#PE & {id: _A, at: "2026-11-30T10:00:00Z", from: null, to: "checking", facts: {round: 0}, unknown: ["held", "conflict"]},
	#PE & {id: _A, at: "2026-11-30T11:00:00Z", from: "checking", to: "codex-fix", facts: {round: 1}},
	#PE & {id: _A, at: "2026-11-30T12:00:00Z", from: "codex-fix", to: "checking", facts: {round: 1}, unknown: ["conflict"]},
	#PE & {id: _A, at: "2026-11-30T13:00:00Z", from: "checking", to: "codex-fix", facts: {round: 2}},
	#PE & {id: _A, at: "2026-11-30T14:00:00Z", from: "codex-fix", to: "checking", facts: {round: 2}},
	#PE & {id: _A, at: "2026-11-30T15:00:00Z", from: "checking", to: "red", facts: {round: 2}},
	#PE & {id: _A, at: "2026-11-30T16:00:00Z", from: "red", to: "checking", facts: {round: 2}},
	#PE & {id: _A, at: "2026-11-30T17:00:00Z", from: "checking", to: "green", facts: {round: 2}},
	#PE & {id: _A, at: "2026-11-30T18:00:00Z", from: "green", to: "merged", facts: {round: 2}},
	#PE & {id: _B, at: "2026-12-01T09:00:00Z", from: null, to: "checking", facts: {round: 0}},
	#PE & {id: _B, at: "2026-12-01T09:30:00Z", from: "checking", to: "green", facts: {round: 0}},
	#PE & {id: _B, at: "2026-12-01T10:00:00Z", from: "green", to: "merged", facts: {round: 0}},
	#PE & {id: _C, at: "2026-12-02T08:00:00Z", from: null, to: "draft"},
	#PE & {id: _C, at: "2026-12-02T09:00:00Z", from: "draft", to: "closed"},
	#PE & {id: "bsoneca/pronto#4", at: "2026-11-20T10:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#4", at: "2026-11-20T11:00:00Z", from: "checking", to: "merged"},
	#PE & {id: "bsoneca/pronto#5", at: "2026-12-03T10:00:00Z", from: null, to: "checking"},
]
// F: merged with no Codex round known; G: red, then closed.
_ev: prRoundUnknown: [
	#PE & {id: "bsoneca/pronto#6", at: "2026-12-01T09:00:00Z", from: null, to: "checking", unknown: ["round"]},
	#PE & {id: "bsoneca/pronto#6", at: "2026-12-01T09:10:00Z", from: "checking", to: "merged", unknown: ["round"]},
]
_ev: prRedClosed: [
	#PE & {id: "bsoneca/pronto#7", at: "2026-12-02T10:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#7", at: "2026-12-02T11:00:00Z", from: "checking", to: "red"},
	#PE & {id: "bsoneca/pronto#7", at: "2026-12-02T12:00:00Z", from: "red", to: "closed"},
]

_prWant: df.#PrStats & {
	count: 3, merged: 2, closed: 1, perDay: 0.286
	// Creation to merge: A eight hours, B one.
	toMerge: {p50: 3600000, p85: 28800000, count: 2}
	// Per PR then over the PRs: checking A 4h, B 30m; codex-fix A 2h; red A 1h; green A 1h, B 30m; draft C 1h. Ten hours in all.
	states: {
		checking: {p50: 1800000, p85: 14400000, count: 2, share: 0.45, unknownShare: 0.222}
		"codex-fix": {p50: 7200000, p85: 7200000, count: 1, share: 0.2, unknownShare: 0}
		draft: {p50: 3600000, p85: 3600000, count: 1, share: 0.1, unknownShare: 0}
		green: {p50: 1800000, p85: 3600000, count: 2, share: 0.15, unknownShare: 0}
		red: {p50: 3600000, p85: 3600000, count: 1, share: 0.1, unknownShare: 0}
	}
	red: {share: 0.333, prs: 1, fix: {p50: 3600000, p85: 3600000, count: 1}, unfixed: 0}
	rounds: {p50: 0, p85: 2, count: 2, max: 2, dist: {"0": 1, "1": 0, "2": 1, "3+": 0}, unknown: 0}
}

// brawl-chess: two released runs (2 h and 1 h), one failed (rehearsalFailed, 40 min, unhandled until the gap's deadline) and one stopped (signal, 5 min).
_ev: release: [
	#RE & {id: "brawl-chess", at: "2026-11-30T08:00:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T10:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T12:00:00Z", from: "fetching", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 12, "rehearse+preview": 6000, release: 1000, confirm: 13}, runSec: 7200}, src: {kind: "end", ref: "released"}},
	#RE & {id: "brawl-chess", at: "2026-12-01T10:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-12-01T11:00:00Z", from: "fetching", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 10, release: 500}, runSec: 3600}, src: {kind: "end", ref: "released"}},
	#RE & {id: "brawl-chess", at: "2026-12-02T10:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-12-02T10:40:00Z", from: "fetching", to: "failed", facts: {outcome: "failed", cause: "rehearsalFailed", steps: {prepare: 10, rehearse: 2000}, runSec: 2400}, unknown: ["unhandled"], src: {kind: "end", ref: "failed"}},
	#RE & {id: "brawl-chess", at: "2026-12-02T12:40:00Z", from: "failed", to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
	#RE & {id: "brawl-chess", at: "2026-12-03T10:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-12-03T10:05:00Z", from: "fetching", to: "waiting-gap", facts: {outcome: "stopped", cause: "signal", steps: {prepare: 5, rehearse: 100}, runSec: 300}, src: {kind: "end", ref: "stopped"}},
]

_relWant: df.#ReleaseStats & {
	runs: 4
	outcomes: {released: 2, failed: 1, stopped: 1}
	causes: {rehearsalFailed: 1, signal: 1}
	success: 0.667
	// 2 h, 1 h, 40 min, 5 min.
	run: {p50: 2400000, p85: 7200000, count: 4}
	steps: {
		confirm: {p50: 13000, p85: 13000, count: 1}
		prepare: {p50: 10000, p85: 12000, count: 4}
		rehearse: {p50: 100000, p85: 2000000, count: 2}
		"rehearse+preview": {p50: 6000000, p85: 6000000, count: 1}
		release: {p50: 500000, p85: 1000000, count: 2}
	}
	// Each stay that ended in the window is a sample. The failed stay (2 h) is an upper bound: its whole time is unknown.
	states: {
		failed: {p50: 7200000, p85: 7200000, count: 1, share: 0.027, unknownShare: 1}
		fetching: {p50: 2400000, p85: 7200000, count: 4, share: 0.051, unknownShare: 0}
		"waiting-gap": {p50: 76800000, p85: 82800000, count: 4, share: 0.922, unknownShare: 0}
	}
	// The one failure (12-02 10:40) came after a release and no release has followed it: no restore time, one open.
	restore: {p50: 0, p85: 0, count: 0, open: 1}
}

// PRONTO-1 and PRONTO-2 (engineer) and PRONTO-3 (SRE) reached Merged in the window; PRONTO-4 before it; PRONTO-5 is in work.
_ev: issue: [
	#IE & {id: "PRONTO-1", at: "2026-11-29T08:00:00Z", from: null, to: "backlog", facts: {lane: "engineer"}, src: {kind: "create"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T12:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T14:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T18:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-12-01T09:00:00Z", from: "merged", to: "live", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-2", at: "2026-12-01T08:00:00Z", from: null, to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-2", at: "2026-12-01T09:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-2", at: "2026-12-02T10:00:00Z", from: "implementing", to: "merged", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-3", at: "2026-12-02T09:00:00Z", from: null, to: "implementing", facts: {lane: "SRE"}},
	#IE & {id: "PRONTO-3", at: "2026-12-03T10:00:00Z", from: "implementing", to: "merged", facts: {lane: "SRE"}},
	#IE & {id: "PRONTO-3", at: "2026-12-04T10:00:00Z", from: "merged", to: "done", facts: {lane: "SRE"}},
	#IE & {id: "PRONTO-4", at: "2026-11-20T10:00:00Z", from: null, to: "merged"},
	#IE & {id: "PRONTO-5", at: "2026-12-03T09:00:00Z", from: null, to: "implementing", facts: {lane: "engineer"}},
]

_issueWant: df.#IssueStats & {lanes: {
	SRE: {done: 1, perDay: 0.143, wip: 0}
	engineer: {done: 2, perDay: 0.286, wip: 2}
}}

// PRONTO-1's way to release: Ready at 10:00, implementing 12:00, the PR opened 14:00 (checking two hours, green two), merged 18:00, and a run of
// brawl-chess from 19:00 to 21:00 released it. A run from 16:00 to 17:00 started before the merge and is not its release.
_lead: issue: [for e in _ev.issue if e.id == "PRONTO-1" {e}]
_lead: pr: [
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T14:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T16:00:00Z", from: "checking", to: "green"},
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T18:00:00Z", from: "green", to: "merged"},
]
_lead: release: [
	#RE & {id: "brawl-chess", at: "2026-11-30T08:00:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T16:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T17:00:00Z", from: "fetching", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 10, release: 100}, runSec: 3600}, src: {kind: "end", ref: "released"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T19:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T21:00:00Z", from: "fetching", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 10, release: 100}, runSec: 7200}, src: {kind: "end", ref: "released"}},
]
_lead: links: {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}, "bsoneca/pronto#12": {keys: [], apps: ["aprende"]}}

_leadWant: df.#LeadStats & {
	count: 1, released: 1, notReleased: 0, noRelease: 0, noRun: 0, unlinked: 0, unread: 0, followUps: 0
	// 10:00 to the merge at 18:00, and to the run's end at 21:00; none is a wait so far (open 0).
	toMerge: {p50: 28800000, p85: 28800000, count: 1, open: 0}
	toRelease: {p50: 39600000, p85: 39600000, count: 1, open: 0}
	// Two hours, two, four, one and two: eleven in all.
	stages: {
		ready: {p50: 7200000, p85: 7200000, count: 1, share: 0.182, unknownShare: 0, open: 0}
		work: {p50: 7200000, p85: 7200000, count: 1, share: 0.182, unknownShare: 0, open: 0}
		pr: {p50: 14400000, p85: 14400000, count: 1, share: 0.363, unknownShare: 0, open: 0}
		gap: {p50: 3600000, p85: 3600000, count: 1, share: 0.091, unknownShare: 0, open: 0}
		run: {p50: 7200000, p85: 7200000, count: 1, share: 0.182, unknownShare: 0, open: 0}
	}
	prStates: {checking: {share: 0.5, unknownShare: 0}, green: {share: 0.5, unknownShare: 0}}
}

// A window against the one before it that has nothing: every metric says it has too few.
_compareWant: df.#Compare & [
	{name: "readyToMerge", cur: 28800000, prev: null, n: [1, 0], delta: null, say: "too few to compare (1 vs 0, floor 7)"},
	{name: "prToMerge", cur: 3600000, prev: null, n: [2, 0], delta: null, say: "too few to compare (2 vs 0, floor 7)"},
	{name: "redShare", cur: 0.333, prev: null, n: [3, 0], delta: null, say: "too few to compare (3 vs 0, floor 7)"},
	{name: "releaseSuccess", cur: 0.667, prev: null, n: [3, 0], delta: null, say: "too few to compare (3 vs 0, floor 7)"},
]

// A bottleneck row: one issue in the cohort, so its percentiles are its own ms.
#BR: df.#Bottleneck & {ms: int, p50: *ms | int, p85: *ms | int, items: *1 | int, unknownShare: *0 | number}

// The ranking of _lead's one issue (Ready 10:00 ... run to 21:00): two hours each of Ready wait, work, checking, green and the run (all fetching in this log), then the
// hour of waiting-gap. 11 hours: 181.8 thousandths each of the five, 90.9 of the gap; the largest remainder (the gap's) gives the one left over thousandths first, and the five's tie goes
// to the first four in rank order, so the run (the last of them) keeps .181 and all add up to 1000.
_bnLeadWant: df.#Bottlenecks & {
	count: 1, total:    39600000, open: 0
	wait:  0.455, work: 0.545, unknown: 0
	byMachine: {issue: 0.364, pr: 0.364, release: 0.272}
	rows: [
		#BR & {machine: "issue", stage: "ready", state: "ready", kind: "wait", ms: 7200000, share: 0.182},
		#BR & {machine: "issue", stage: "work", state: "implementing", kind: "work", ms: 7200000, share: 0.182},
		#BR & {machine: "pr", stage: "pr", state: "checking", kind: "work", ms: 7200000, share: 0.182},
		#BR & {machine: "pr", stage: "pr", state: "green", kind: "wait", ms: 7200000, share: 0.182},
		#BR & {machine: "release", stage: "run", state: "fetching", kind: "work", ms: 7200000, share: 0.181},
		#BR & {machine: "release", stage: "gap", state: "waiting-gap", kind: "wait", ms: 3600000, share: 0.091},
	]
}

// Where the time goes with every state the loop has: Ready 10:00, implementing 12:00, the PR from 14:00 (checking 1 h, codex-fix 1 h, checking 1 h, green 1 h), merged 18:00,
// waiting-gap to 19:00, then a run of 19:00 to 21:00 of fetching 1 minute, rehearsing 89 minutes and releasing 30.
_bn: issue: _lead.issue
_bn: links: _lead.links
_bn: pr: [
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T14:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T15:00:00Z", from: "checking", to: "codex-fix"},
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T16:00:00Z", from: "codex-fix", to: "checking"},
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T17:00:00Z", from: "checking", to: "green"},
	#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T18:00:00Z", from: "green", to: "merged"},
]
_bn: release: [
	#RE & {id: "brawl-chess", at: "2026-11-30T08:00:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T19:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T19:01:00Z", from: "fetching", to: "rehearsing", src: {kind: "step", ref: "rehearse"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T20:30:00Z", from: "rehearsing", to: "releasing", src: {kind: "step", ref: "release"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T21:00:00Z", from: "releasing", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 10, release: 100}, runSec: 7200}, src: {kind: "end", ref: "released"}},
]
// 2 h each of ready, implementing and checking; 89 minutes of rehearsing; 1 h each of codex-fix, green and waiting-gap; 30 minutes of releasing; 1 of fetching: 11 hours. The thousandths
// are 181.8 (x3), 134.8, 90.9 (x3), 45.5 and 1.5: the largest remainders are the three one-hour rows', then rehearsing's, then the first three of the two-hour rows.
_bnWant: df.#Bottlenecks & {
	count: 1, total:    39600000, open: 0
	wait:  0.364, work: 0.636, unknown: 0
	byMachine: {issue: 0.364, pr: 0.364, release: 0.272}
	rows: [
		#BR & {machine: "issue", stage: "ready", state: "ready", kind: "wait", ms: 7200000, share: 0.182},
		#BR & {machine: "issue", stage: "work", state: "implementing", kind: "work", ms: 7200000, share: 0.182},
		#BR & {machine: "pr", stage: "pr", state: "checking", kind: "work", ms: 7200000, share: 0.182},
		#BR & {machine: "release", stage: "run", state: "rehearsing", kind: "work", ms: 5340000, share: 0.135},
		#BR & {machine: "pr", stage: "pr", state: "codex-fix", kind: "work", ms: 3600000, share: 0.091},
		#BR & {machine: "pr", stage: "pr", state: "green", kind: "wait", ms: 3600000, share: 0.091},
		#BR & {machine: "release", stage: "gap", state: "waiting-gap", kind: "wait", ms: 3600000, share: 0.091},
		#BR & {machine: "release", stage: "run", state: "releasing", kind: "work", ms: 1800000, share: 0.045},
		#BR & {machine: "release", stage: "run", state: "fetching", kind: "work", ms: 60000, share: 0.001},
	]
}

// The same issue merged at 18:00 while an earlier run (17:00 to 19:30) was rehearsing: it misses that train, waits 1.5 h of rehearsing and 2 h of waiting-gap, and the run of 21:30 releases it.
_missed: issue: _lead.issue
_missed: links: _lead.links
_missed: pr:    _bn.pr
_missed: release: [
	#RE & {id: "brawl-chess", at: "2026-11-30T08:00:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T17:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T17:05:00Z", from: "fetching", to: "rehearsing", src: {kind: "step", ref: "rehearse"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T19:30:00Z", from: "rehearsing", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 10, release: 100}, runSec: 9000}, src: {kind: "end", ref: "released"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T21:30:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T22:30:00Z", from: "fetching", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 10, release: 100}, runSec: 3600}, src: {kind: "end", ref: "released"}},
]
// The first release event comes at 18:30, after the merge: the half hour before it is in no stay.
_noneRelease: [
	#RE & {id: "brawl-chess", at: "2026-11-30T18:30:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
	_bn.release[1], _bn.release[2], _bn.release[3], _bn.release[4],
]
// Two pull requests for PRONTO-1: #11 (checking from 14:00, merged at 18:00) and #13 (opened 15:00 green, closed 17:00).
_bnTwo: list.Concat([[for e in _bn.pr {e}], [
	#PE & {id: "bsoneca/pronto#13", at: "2026-11-30T15:00:00Z", from: null, to: "green"},
	#PE & {id: "bsoneca/pronto#13", at: "2026-11-30T17:00:00Z", from: "green", to: "closed"},
]])
_bnTwoLinks: _lead.links & {"bsoneca/pronto#13": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}
// The green stay entered with a fact that could have changed the state (held), and with the one that is always unknown (conflict).
_bnHeld: list.Concat([_bn.pr[0:3], [#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T17:00:00Z", from: "checking", to: "green", unknown: ["held"]}], _bn.pr[4:5]])
_bnConflict: list.Concat([_bn.pr[0:3], [#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T17:00:00Z", from: "checking", to: "green", unknown: ["conflict"]}], _bn.pr[4:5]])

_verdict: "flow 7d: Ready→release p50 0.5d (1 of 1 released) · biggest wait: issue ready 18% · vs last 7d: Ready→merge too few to compare (1 vs 0, floor 7)"

// What `flow --json` prints: today's flow stats and what the machines add.
_snapBody: {
	at:      "2026-12-05T20:00:00Z"
	summary: "flow 7d: lead p50 2.0d p85 4.0d · lead to merged p50 1.5d p85 1.5d (1 not done) · throughput 0.5/day · efficiency 25% · biggest wait: merged (50%)"
	stateRoles: {Implementing: "implementing", Review: "review", Merged: "merged"}
	machines: {pr: _prWant, release: _relWant, issue: _issueWant}
	previous: {machines: {}, lead: null}
	lead:        _leadWant
	bottlenecks: _bnLeadWant
	compare:     _compareWant
	verdict:     _verdict
	dora: {at: "2026-12-05T18:00:00Z", apps: {"brawl-chess": {leadTimeH: 20.5, leadTimeToProductionH: 26, deployPerWeek: 3.5}}}
}
_snap: df.#FlowSnapshot & _flowData & _snapBody & {unavailable: []}

// The shares of `x` as the page writes them: tenths of a percent.
_pctOf: {for k, v in _snap.stats.roles {(k): strconv.FormatFloat(v.share*100, 102, 1, 64) + "%"}}

// A snapshot of nothing to be trusted: markup in every string a person or a file can put there.
_evil: _flowData & {
	at: "2026-12-05T20:00:00Z"
	unavailable: ["<b onmouseover=x>"]
	dora: {at: "2026-12-05T18:00:00Z", apps: {"<i>": {leadTimeH: 1}}}
	machines: {pr: {count: 1, merged: 1, closed: 0, perDay: 0.1, toMerge: {p50: 1, p85: 1, count: 1}, states: {"<u>": {p50: 1, p85: 1, count: 1, share: 1, unknownShare: 0}}, red: {share: 0, prs: 0, fix: {p50: 0, p85: 0, count: 0}, unfixed: 0}, rounds: {p50: 0, p85: 0, count: 1, max: 0, dist: {"0": 1, "1": 0, "2": 0, "3+": 0}, unknown: 0}}, release: {runs: 1, outcomes: {released: 0, failed: 1, stopped: 0}, causes: {"<s>": 1}, success: 0, run: {p50: 1, p85: 1, count: 1}, steps: {"<q>": {p50: 1, p85: 1, count: 1}}, states: {}}, issue: {lanes: {"<l>": {done: 1, perDay: 0.1, wip: null}}}}
	compare: [{name: "<c>", cur: 1, prev: 1, n: [9, 9], delta: 0, say: "<d>"}]
	bottlenecks: {count: 1, total: 1, wait: 1, work: 0, unknown: 0, byMachine: {issue: 0, pr: 1, release: 0}, rows: [{machine: "<m>", stage: "<g>", state: "<bn>", kind: "wait", ms: 1, share: 1, items: 1, p50: 1, p85: 1, unknownShare: 0}]}
	lead: {count: 1, released: 1, notReleased: 0, noRelease: 0, unlinked: 0, toMerge: {p50: 1, p85: 1, count: 1}, toRelease: {p50: 1, p85: 1, count: 1}, stages: {ready: _evilStage, work: _evilStage, pr: _evilStage, gap: _evilStage, run: _evilStage}, prStates: {"<pp>": {share: 1, unknownShare: 0}}}
}
_evilStage: {p50: 1, p85: 1, count: 1, share: 0.2, unknownShare: 0}

_dashboard: {now: "2026-12-05T18:00:00Z", rows: [
	{app: "brawl-chess", values: {leadTime: 20.5, leadTimeToProduction: "slow", deployFrequency: 3.5, timeToRestore: 2}, notes: "free text a person wrote"},
	{app: "<i>", values: {leadTime: 1}},
	{app: "aprende", values: {}},
]}

// The shape holds the line the data does: a title, a person, a note or a stray key is refused.
_refusals: {
	snapOk: (_snap & {}).window == 7
	snapTitle: ((df.#FlowSnapshot & _snap & {title: "a title"}).window == _|_) & true
	prAuthor: ((df.#PrStats & _prWant & {author: "someone"}).count == _|_) & true
	doraNotes: ((df.#Dora & {at: "2026-12-05T18:00:00Z", apps: {"brawl-chess": {leadTimeH: 1, notes: "free text"}}}).at == _|_) & true
	doraBadApp: ((df.#Dora & {at: "2026-12-05T18:00:00Z", apps: {"<i>": {leadTimeH: 1}}}).at == _|_) & true
	stateTitle: ((df.#StateStat & {p50: 1, p85: 1, count: 1, share: 0.5, unknownShare: 0, title: "t"}).share == _|_) & true
	shareOver1: ((df.#Share & 1.2) == _|_) & true
	unknownState: ((df.#PrStats & _prWant & {states: {mood: {p50: 1, p85: 1, count: 1, share: 0.1, unknownShare: 0}}}).count == _|_) & true
	laneAuthor: ((df.#IssueStats & {lanes: {engineer: {done: 1, perDay: 0.1, wip: null, who: "x"}}}).lanes == _|_) & true
	bnOk: (df.#Bottlenecks & _bnWant).count == 1
	bnTitle: ((df.#Bottleneck & _bnWant.rows[0] & {title: "a title"}).ms == _|_) & true
	bnKind: ((df.#Bottleneck & _bnWant.rows[0] & {kind: "queue"}).ms == _|_) & true
	bnState: ((df.#Bottleneck & _bnWant.rows[0] & {state: "mood"}).ms == _|_) & true
	bnShare: ((df.#Bottleneck & _bnWant.rows[0] & {share: 1.2}).ms == _|_) & true
	bnSnap: ((_snap & {bottlenecks: _bnWant}).window == 7) & true
	bnSnapNull: ((df.#FlowSnapshot & _snap & {bottlenecks: null}).window == 7) & true
}

// A follow-up pull request that reuses PRONTO-1's key two days after it merged.
_followUp: [
	#PE & {id: "bsoneca/pronto#14", at: "2026-12-02T09:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#14", at: "2026-12-02T10:00:00Z", from: "checking", to: "merged"},
]
// PRONTO-1 sent back to Ready once and started again.
_bounce: [
	#IE & {id: "PRONTO-1", at: "2026-11-29T08:00:00Z", from: null, to: "backlog", facts: {lane: "engineer"}, src: {kind: "create"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T11:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T12:00:00Z", from: "implementing", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T13:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T14:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-1", at: "2026-11-30T18:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
]
// What a failed `gh pr list` gives: no events, no links, nothing read.
_failedPr: {prRead: false, prPartial: true, prEvents: [], links: close({}), unavailable: ["gh pr list x: gh: not found"]}
// What `flow` read, as snapshotOf takes it.
_reads: {
	now: "2026-12-05T20:00:00Z", days: 7
	issue: *{stats: _flowData.stats, transitions: _flowData.transitions, waiting: _flowData.waiting, lines: [_snapBody.summary], issueEvents: _ev.issue, open: {engineer: 2}} | null
	stateRoles: {Implementing: "implementing"}
	prEvents: *_ev.pr | [], links: *{(_A): {keys: ["PRONTO-1"], apps: ["brawl-chess"]}, (_B): {keys: ["PRONTO-2", "PRONTO-3"], apps: []}} | close({})
	prRead: *true | bool, prPartial: *false | bool, releaseEvents: *_ev.release | [], releaseRead: *true | bool, dora: null, unavailable: *[] | [...string], notes: ["pronto: 3 of 9 PRs not read"]
}

cases: {
	"stats: the nearest-rank percentile of 1..10 is 5 and 9, and of 1..7 the p85 is 6, below the maximum, which is why the floor is 7": {suite: "devflow", steps: [
		{call: "devflow.percentile", args: [[1, 2, 3, 4, 5, 6, 7, 8, 9, 10], 0.5], expect: 5},
		{call: "devflow.percentile", args: [[10, 9, 8, 7, 6, 5, 4, 3, 2, 1], 0.85], expect: 9},
		{call: "devflow.percentile", args: [[1, 2, 3, 4, 5, 6, 7], 0.85], expect: 6, why: "ceil(0.85 * 7) = 6: not the maximum, 7"},
		{call: "devflow.percentile", args: [[1, 2, 3, 4, 5, 6], 0.85], expect: 6, why: "with six the p85 is the maximum"},
		{call: "devflow.percentile", args: [[], 0.5], expect: 0},
	]}
	"stats: sharesOf rounds by largest remainder, so thirds add up to 1 and nothing gives {}": {suite: "devflow", steps: [
		{call: "devflow.sharesOf", args: [{a: 1, b: 1, c: 1}], expect: {a: 0.334, b: 0.333, c: 0.333}},
		{call: "queue.thousandths", args: [{a: 0.334, b: 0.333, c: 0.333}], expect: 1000},
		{call: "devflow.sharesOf", args: [{}], expect: {}},
		{call: "devflow.sharesOf", args: [{a: 0, b: 0}], expect: {a: 0, b: 0}, why: "no time: no share"},
		{call: "devflow.sharesOf", args: [{a: 1, b: 2, c: 4, d: 7}], expect: {a: 0.071, b: 0.143, c: 0.286, d: 0.5}, why: "1/14 is .0714, 2/14 .1429, 4/14 .2857, 7/14 .5: the remainders give the one thousandth left to the largest"},
		{call: "devflow.sharesOf", args: [{role: 7, other: 5}], expect: {role: 0.583, other: 0.417}},
	]}
	"stats: staysOf takes a stay from each event to the next, and leaves conflict, which is always unknown, out of what is unknown": {suite: "devflow", steps: [
		{call: "devflow.staysOf", args: [[for e in _ev.pr if e.id == _B {e}]], expect: {(_B): [
			{state: "checking", at: "2026-12-01T09:00:00Z", end: "2026-12-01T09:30:00Z", unknown: []},
			{state: "green", at: "2026-12-01T09:30:00Z", end: "2026-12-01T10:00:00Z", unknown: []},
			{state: "merged", at: "2026-12-01T10:00:00Z", end: null, unknown: []},
		]}},
		{call: "devflow.staysOf", args: [[for e in _ev.pr if e.id == _A && e.at < "2026-11-30T13:00:00Z" {e}]]}, {pick: ["bsoneca/pronto#1.0.unknown", "bsoneca/pronto#1.2.unknown"], expect: [["held"], []]},
	]}
	"stats: the PR machine over a window: count, merged, closed, per day, and the pull requests that finished in it with their whole life (D, merged before, and E, still open, are left out)": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [_ev.pr, "pr", _win], expect: _prWant},
	]}
	"stats: a pull request's states carry their p50, p85 and share, and a stay that began with an unknown fact (not conflict alone) counts in that state's unknownShare": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [_ev.pr, "pr", _win]}, {get: "states.checking", expect: {p50: 1800000, p85: 14400000, count: 2, share: 0.45, unknownShare: 0.222}, why: "A's first checking hour began with held and conflict unknown: 1h of 4.5h; its third began with conflict alone, which is always unknown, so it does not count"},
		{call: "devflow.machineStats", args: [_ev.pr, "pr", _win]}, {get: "states"}, {call: "queue.thousandths", args: ["$"], expect: 1000, why: "the states' shares add up to exactly 1"},
	]}
	"stats: a pull request that went red has its share and the time it took to fix; one closed red is unfixed, not fixed": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [_ev.pr, "pr", _win]}, {get: "red", expect: {share: 0.333, prs: 1, fix: {p50: 3600000, p85: 3600000, count: 1}, unfixed: 0}},
		{call: "devflow.machineStats", args: [_ev.prRedClosed, "pr", _win]}, {get: "red", expect: {share: 1, prs: 1, fix: {p50: 0, p85: 0, count: 0}, unfixed: 1}},
	]}
	"stats: Codex rounds are the largest round a merged pull request knew, and one that knew none is unknown, never a round 0": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [_ev.pr, "pr", _win]}, {get: "rounds", expect: {p50: 0, p85: 2, count: 2, max: 2, dist: {"0": 1, "1": 0, "2": 1, "3+": 0}, unknown: 0}},
		{call: "devflow.machineStats", args: [_ev.prRoundUnknown, "pr", _win]}, {get: "rounds", expect: {p50: 0, p85: 0, count: 0, max: 0, dist: {"0": 0, "1": 0, "2": 0, "3+": 0}, unknown: 1}},
	]}
	"stats: a window with no pull request finished gives zeros, never NaN": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [_ev.pr, "pr", _winPrev], holds: {count: 0, merged: 0, perDay: 0, states: {}, red: {share: 0, prs: 0}}},
		{call: "queue.finiteAll", args: ["$"], expect: true},
	]}
	"stats: the release machine: outcomes by the end events, causes of the failed and stopped, success, the run and each step in ms, and the failed stay an upper bound": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [_ev.release, "release", _win], expect: _relWant},
		{call: "devflow.machineStats", args: [_ev.release, "release", _winPrev], holds: {runs: 0, success: null, causes: {}, states: {}}, why: "no run ended before the window: no success rate, never 0"},
	]}
	"stats: the issue machine: done and per day by lane as read now, and WIP from what is open, none (null) when none is given": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [_ev.issue, "issue", _win, {open: {engineer: 2}}], expect: _issueWant},
		{call: "devflow.machineStats", args: [_ev.issue, "issue", _win]}, {pick: ["lanes.engineer.wip", "lanes.SRE.wip", "lanes.engineer.done"], expect: [null, null, 2]},
		{call: "devflow.machineStats", args: [_ev.issue, "issue", _winPrev], expect: {lanes: {}}, why: "PRONTO-4 reached Merged on the 20th, before this window, and the others after it: nothing counts"},
	]}
	"stats: an unknown machine is refused": {suite: "devflow", steps: [
		{call: "devflow.machineStats", args: [[], "flag", _win], throws: "no stats for machine flag"},
	]}
	"lead: Ready 10:00, implementing 12:00, the PR opened at 14:00 and merged at 18:00, a run from 19:00 to 21:00: stages of 2, 2, 4, 1 and 2 hours that add up to the lead, and 11 hours to release": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _win], expect: _leadWant, why: "the run of 16:00 started before the merge, so it is skipped for the next one"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _win]}, {get: "stages"}, {call: "queue.thousandths", args: ["$"], expect: 1000, why: "FLOW-8: the stages' shares add up to exactly 1"},
		{call: "devflow.leadRows", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _win]}, {pick: ["0.key", "0.status", "0.stages", "0.tStart", "0.tEnd"], expect: ["PRONTO-1", "released", {ready: 7200000, work: 7200000, pr: 14400000, gap: 3600000, run: 7200000}, 1796065200000, 1796072400000]},
	]}
	"lead: a pull request with no apps/ path is noRelease, an app with no release event, or an issue already Live with no matching run, is noRun, and adds nothing to the gap or the run": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: []}}, _win]}, {pick: ["released", "noRelease", "stages.gap.count", "stages.run.count", "stages.gap.share", "stages.pr.p50"], expect: [0, 1, 0, 0, 0, 14400000]},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: ["aprende"]}}, _win]}, {pick: ["released", "notReleased", "noRun", "toRelease.count", "stages.gap.count"], expect: [0, 0, 1, 0, 0], why: "aprende has no release event: nothing to wait for (noRun), not a stall"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, [_lead.release[0], _lead.release[1], _lead.release[2]], _lead.links, _win]}, {pick: ["released", "notReleased", "noRun", "stages.gap.count"], expect: [0, 0, 1, 0], why: "the only run began before the merge, and the board had PRONTO-1 Live (12-01 09:00) by the window's end: no run to wait for"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid]}, {pick: ["released", "notReleased", "noRun"], expect: [0, 1, 0], why: "the run ended at 21:00, after this window's end: not released by then, and not yet Live: it waits"},
	]}
	"lead: an issue none of whose pull requests was read is unlinked, and its review and merged entries stand for the pull request": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, [], _lead.release, {}, _win]}, {pick: ["unlinked", "released", "stages.pr.p50", "stages.work.p50", "stages.ready.p50", "prStates"], expect: [1, 0, 14400000, 7200000, 7200000, {}]},
		{call: "devflow.leadStages", args: [_lead.issue, [], _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}, _win]}, {pick: ["unlinked", "unread"], expect: [0, 1], why: "a link whose pull request has no event in the read leaves the issue unread, not unlinked"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winPrev], expect: null, why: "no issue reached Merged in the last window"},
	]}
	"lead: the pr stage splits by the state of the newest open pull request, and a PR with unknown facts shows its unknownShare": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, [
			#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T14:00:00Z", from: null, to: "checking", unknown: ["held"]},
			#PE & {id: "bsoneca/pronto#11", at: "2026-11-30T16:00:00Z", from: "checking", to: "closed"},
			#PE & {id: "bsoneca/pronto#13", at: "2026-11-30T16:00:00Z", from: null, to: "green"},
			#PE & {id: "bsoneca/pronto#13", at: "2026-11-30T18:00:00Z", from: "green", to: "merged"},
		], [], {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}, "bsoneca/pronto#13": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}, _win]}, {pick: ["prStates", "stages.pr.unknownShare", "stages.pr.p50"], expect: [{checking: {share: 0.5, unknownShare: 1}, green: {share: 0.5, unknownShare: 0}}, 0.5, 14400000], why: "#11 is the open one until 16:00, then #13: two hours each; the first two hours began with held unknown"},
	]}
	"compare: below the floor in either window there is no delta, never one (FLOW-9); at the floor there is": {suite: "devflow", steps: [
		{call: "devflow.compareWindows", args: [
			{lead: {toMerge: {p50: 267840000, count: 6}}, machines: {pr: {toMerge: {p50: 7200000, count: 9}, red: {share: 0.2}, count: 9}, release: {success: 0.8, outcomes: {released: 4, failed: 1}}}},
			{lead: {toMerge: {p50: 233280000, count: 9}}, machines: {pr: {toMerge: {p50: 3600000, count: 9}, red: {share: 0.3}, count: 9}, release: {success: 0.5, outcomes: {released: 3, failed: 3}}}},
		], expect: df.#Compare & [
			{name: "readyToMerge", cur: 267840000, prev: 233280000, n: [6, 9], delta: null, say: "too few to compare (6 vs 9, floor 7)"},
			{name: "prToMerge", cur: 7200000, prev: 3600000, n: [9, 9], delta: 3600000, say: "+1.0h"},
			{name: "redShare", cur: 0.2, prev: 0.3, n: [9, 9], delta: -0.1, say: "-10 pts"},
			{name: "releaseSuccess", cur: 0.8, prev: 0.5, n: [5, 6], delta: null, say: "too few to compare (5 vs 6, floor 7)"},
		]},
		{call: "devflow.compareWindows", args: [
			{lead: {toMerge: {p50: 267840000, count: 7}}, machines: {}},
			{lead: {toMerge: {p50: 233280000, count: 7}}, machines: {}},
		]}, {pick: ["0.delta", "0.say", "1.say"], expect: [34560000, "+0.4d", "not read: not compared"], why: "7 and 7 is the floor: a delta of 0.4 days; a machine that was not read is not compared"},
		{call: "devflow.compareWindows", args: [{lead: {toMerge: {p50: 100, count: 7}}}, {lead: {toMerge: {p50: 100, count: 7}}}, 3]}, {pick: ["0.say"], expect: ["0.0h"], why: "the floor is the caller's"},
		{call: "devflow.compareWindows", args: [{machines: {pr: _prWant, release: _relWant}, lead: _leadWant}, {machines: {}, lead: null}], expect: _compareWant},
	]}
	"verdict: one line from the snapshot alone: the lead, the biggest wait and the change, partial when a source was missing": {suite: "devflow", steps: [
		{call: "devflow.flowVerdict", args: [_snap], expect: _verdict},
		{call: "devflow.flowVerdict", args: [_flowData & _snapBody & {unavailable: ["x"]}], expect: _verdict + " (partial: 1 source unavailable)"},
		{call: "devflow.flowVerdict", args: [_flowData & _snapBody & {unavailable: ["x", "y"]}], expect: _verdict + " (partial: 2 sources unavailable)"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 4, released: 0, toMerge: {p50: 172800000}, stages: {ready: {share: 0.5}, work: {share: 0.5}}}, compare: [{name: "readyToMerge", say: "+0.4d"}], unavailable: []}], expect: "flow 7d: Ready→merge p50 2.0d (4) · largest stage: ready 50% · vs last 7d: Ready→merge +0.4d", why: "none released: the lead is to merge; a tie in stages keeps the first"},
		{call: "devflow.flowVerdict", args: [{window: 3, lead: null, compare: [], unavailable: []}], expect: "flow 3d: nothing reached Merged, Live or Done"},
		{call: "devflow.flowVerdict", args: [{window: 3, lead: null, machines: {pr: {}, release: {}}, compare: [], unavailable: []}], expect: "flow 3d: the board was not read: no lead time", why: "machines without the issue machine: the board was not read, which is not nothing reaching Merged"},
		{call: "devflow.flowVerdict", args: [{window: 3, lead: null, machines: {pr: {count: 0}, release: {}}, compare: [], unavailable: ["board: no token"]}], expect: "flow 3d: the board was not read: no lead time (partial: 1 source unavailable)"},
		{call: "devflow.flowVerdict", args: [{window: 3, lead: null, machines: {issue: {count: 0}, pr: {}, release: {}}, compare: [], unavailable: []}], expect: "flow 3d: nothing reached Merged, Live or Done", why: "the board was read and nothing reached"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 146, released: 59, unread: 49, toRelease: {p50: 86400000}, stages: {}}, machines: {issue: {count: 146}, pr: {partial: true}, release: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→release p50 1.0d (59 of 146 released) (partial: 49 issues with pull requests not read)", why: "FLOW-10: the headline rests on pull requests that were not read, and says how many issues"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: 1, unread: 1, toRelease: {p50: 86400000}, stages: {}}, compare: [], unavailable: ["a", "b"]}], expect: "flow 7d: Ready→release p50 1.0d (1 of 3 released) (partial: 1 issue with pull requests not read, 2 sources unavailable)"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: 1, unread: 0, toRelease: {p50: 86400000}, stages: {}}, machines: {issue: {count: 3}, pr: {partial: true}, release: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→release p50 1.0d (1 of 3 released) (partial: pull requests not all read)", why: "the list or the read was partial though no issue is left with none read"},
	]}
	"verdict: the biggest wait is the first wait row of the ranking, and an old snapshot with no ranking keeps the largest stage": {suite: "devflow", steps: [
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 1, released: 0, toMerge: {p50: 3600000}, stages: {ready: {share: 0.9}}}, bottlenecks: {rows: [
			{machine: "pr", state: "checking", kind: "work", share: 0.5}, {machine: "pr", state: "held", kind: "wait", share: 0.304}, {machine: "issue", state: "ready", kind: "wait", share: 0.2}]}, compare: [], unavailable: []}], expect: "flow 7d: Ready→merge p50 0.0d (1) · biggest wait: pr held 30%", why: "the ranking is by ms, so the first wait is the biggest, and the work above it is not a wait"
		},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 1, released: 0, toMerge: {p50: 3600000}, stages: {ready: {share: 0.9}}}, bottlenecks: {rows: [{machine: "pr", state: "checking", kind: "work", share: 1}]}, compare: [], unavailable: []}], expect: "flow 7d: Ready→merge p50 0.0d (1)", why: "no wait row: nothing to name, and not the old part either"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 1, released: 0, toMerge: {p50: 3600000}, stages: {ready: {share: 0.9}}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→merge p50 0.0d (1) · largest stage: ready 90%", why: "a snapshot made before the ranking"},
	]}
	"bottlenecks: the lead of Ready 10:00 to the run's end at 21:00 in rows across the three machines, each a state, ranked by ms, work and wait through the shares, which add up to 1": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _win], expect: _bnLeadWant, why: "ready and green wait, implementing, checking and the run work, the hour before the run is the gap; a tie of ms is ranked by machine, stage and state"},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win], expect: _bnWant, why: "design case 1: the PR states and the release states of the run, 9 rows"},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win]}, {get: "rows"}, {call: "queue.thousandths", args: ["$"], expect: 1000, why: "FLOW-8: the rows add up to exactly 1"},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win]}, {get: "rows"}, {call: "queue.bottleneckStages", args: ["$"], expect: {ready: 7200000, work: 7200000, pr: 14400000, gap: 3600000, run: 7200000}, why: "each stage's rows add up to the lead stage's ms of leadRows"},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win]}, {pick: ["wait", "work", "unknown", "byMachine.issue", "byMachine.pr", "byMachine.release"], expect: [0.364, 0.636, 0, 0.364, 0.364, 0.272]},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win]}, {pick: ["wait", "work", "unknown"]}, {call: "queue.thousandths", args: [{wait: 0.364, work: 0.636, unknown: 0}], expect: 1000, why: "wait, work and unknown are sums of the rows' thousandths"},
		{call: "queue.finiteAll", args: [_bnWant], expect: true},
	]}
	"bottlenecks: whether a state is work or wait is the machine's data: `checking` moved to wait changes its row's kind and no other row": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win, {pr: {measure: {work: ["draft", "conflict", "codex-fix", "red"], wait: ["labelled", "stacked", "held", "automerge-stuck", "green", "checking"]}}}]}, {pick: ["wait", "work", "rows.2.state", "rows.2.kind", "rows.2.ms", "rows.0.kind", "rows.3.kind", "rows.4.kind"], expect: [0.546, 0.454, "checking", "wait", 7200000, "wait", "work", "work"]},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win, {machine: {lead: {stages: {ready: "wait", work: "work", pr: "byState", gap: "work", run: "wait"}}}}]}, {pick: ["rows.3.state", "rows.3.kind", "rows.6.state", "rows.6.kind", "rows.7.kind", "rows.8.kind"], expect: ["rehearsing", "wait", "waiting-gap", "work", "wait", "wait"], why: "the stage's kind is the lead's data too: the gap and the run swapped"},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win, {pr: {measure: {work: ["draft", "conflict", "codex-fix", "red"], wait: ["labelled"]}}}]}, {pick: ["unknown", "wait", "rows.2.state", "rows.2.kind"], expect: [0.273, 0.273, "checking", "unknown"], why: "a state the data names in neither list is unknown (checking and green here), never guessed as work or wait"},
	]}
	"bottlenecks: an issue no pull request names has its whole pr stage in one `pr none` row of unknown kind, and one not yet released adds nothing to the gap and the run": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_lead.issue, [], _lead.release, {}, _win]}, {pick: ["count", "total", "unknown", "wait", "work", "rows.0.machine", "rows.0.state", "rows.0.kind", "rows.0.ms", "rows.0.share", "rows.1.state", "rows.2.state"], expect: [1, 28800000, 0.5, 0.25, 0.25, "pr", "none", "unknown", 14400000, 0.5, "ready", "implementing"]},
		{call: "devflow.bottlenecks", args: [_lead.issue, _lead.pr, [], _lead.links, _win]}, {pick: ["total", "byMachine.release"], expect: [28800000, 0], why: "no run released it: no gap and no run row"},
	]}
	"bottlenecks: the train it missed is a wait: the run in progress at the merge is in the gap as rehearsing and waiting-gap, the run that took it is the run": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_missed.issue, _missed.pr, _missed.release, _missed.links, _win]}, {get: "rows"}, {call: "queue.bottleneckStages", args: ["$"], expect: {ready: 7200000, work: 7200000, pr: 14400000, gap: 12600000, run: 3600000}, why: "3.5 h from the merge at 18:00 to the run at 21:30, then its hour"},
		{call: "devflow.bottlenecks", args: [_missed.issue, _missed.pr, _missed.release, _missed.links, _win]}, {pick: ["rows.3.state", "rows.3.stage", "rows.3.kind", "rows.3.ms", "rows.4.state", "rows.4.kind", "rows.4.ms"], expect: ["waiting-gap", "gap", "wait", 7200000, "rehearsing", "wait", 5400000]},
	]}
	"bottlenecks: a gap the app's first event starts late is covered only from it: the rest is one `release none` row, and the stage still adds up": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _noneRelease, _bn.links, _win]}, {get: "rows"}, {call: "queue.bottleneckStages", args: ["$"], expect: {ready: 7200000, work: 7200000, pr: 14400000, gap: 3600000, run: 7200000}},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _noneRelease, _bn.links, _win]}, {get: "rows"}, {call: "queue.bottleneckNone", args: ["$"], expect: [{machine: "release", stage: "gap", kind: "unknown", ms: 1800000}], why: "the merge at 18:00, the first release event at 18:30"},
	]}
	"bottlenecks: of two linked pull requests the newest open one is the state: #13 (green, 15:00 to 17:00) over #11 (checking) while both are open": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_bn.issue, _bnTwo, _bn.release, _bnTwoLinks, _win]}, {get: "rows"}, {call: "queue.bottleneckStages", args: ["$"], expect: {ready: 7200000, work: 7200000, pr: 14400000, gap: 3600000, run: 7200000}},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bnTwo, _bn.release, _bnTwoLinks, _win]}, {pick: ["rows.0.state", "rows.0.ms", "rows.4.state", "rows.4.ms", "rows.5.state"], expect: ["green", 10800000, "checking", 3600000, "waiting-gap"], why: "#11 is checking 14-15, then #13 (newer) green 15-17, then #11 again, green, 17-18: green 3 h, checking 1 h, and #11's codex-fix hour is hidden by #13"},
	]}
	"bottlenecks: a stay entered with an unknown fact gives its row an unknownShare, and the one fact that is always unknown (conflict) does not": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_bn.issue, _bnHeld, _bn.release, _bn.links, _win]}, {pick: ["rows.5.state", "rows.5.unknownShare", "rows.2.unknownShare"], expect: ["green", 1, 0]},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bnConflict, _bn.release, _bn.links, _win]}, {pick: ["rows.5.state", "rows.5.unknownShare"], expect: ["green", 0]},
	]}
	"bottlenecks: events in any order rank the same, and a window nobody reached Merged in has none": {suite: "devflow", steps: [
		{call: "queue.bottlenecksReversed", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _win], expect: _bnWant},
		{call: "devflow.bottlenecks", args: [_bn.issue, _bn.pr, _bn.release, _bn.links, _winPrev], expect: null},
	]}
	"bottlenecks: the terminal prints the top waits and the top work with the totals, each name through safe": {suite: "devflow", steps: [
		{call: "queue.textLines", args: [_snap]}, {pick: ["0"], expect: [_verdict]},
		{call: "queue.textLinesMissing", args: [_snap, [
					"bottlenecks (share of the lead from Ready, 1 issue; wait 45.5%, work 54.5%, unknown 0.0%):",
					"  wait   1. issue ready               18.2%  p50 2.0h p85 2.0h  (1 issue)",
					"  wait   2. pr green                  18.2%  p50 2.0h p85 2.0h  (1 issue)",
					"  wait   3. release waiting-gap        9.1%  p50 1.0h p85 1.0h  (1 issue)",
					"  work   1. issue implementing        18.2%  p50 2.0h p85 2.0h  (1 issue)",
					"  work   3. release fetching          18.1%  p50 2.0h p85 2.0h  (1 issue)",
		]], expect: [], why: "the same rows the page's tables hold, in the same order"
		},
	]}
	"verdict: the DORA file's figures are the three of each app and nothing else, and a name that is not an app is dropped": {suite: "devflow", steps: [
		{call: "devflow.doraOf", args: [_dashboard], expect: df.#Dora & {at: "2026-12-05T18:00:00.000Z", apps: {"brawl-chess": {leadTimeH: 20.5, deployPerWeek: 3.5}}}, why: "timeToRestore, the string lead time to production, the notes, the app <i> and the app with no figure are all left out"},
		{call: "devflow.doraOf", args: [{rows: []}], expect: null},
		{call: "queue.doraText", args: [{notes: "x"}], expect: {dora: null, why: "it has no `now` that is a time"}},
	]}
	"flow stats: the role shares add up to exactly 100% (FLOW-8) and are the ones the page prints": {suite: "devflow", steps: [
		{call: "devflow.flowStats", args: [[_flowA, _flowB], "2026-11-07T00:00:00Z", 7, _stateRoles]}, {get: "roles"}, {call: "queue.thousandths", args: ["$"], expect: 1000},
		{call: "devflow.flowStats", args: [[_flowA, _flowB], "2026-11-07T00:00:00Z", 7, _stateRoles, {work: ["implementing"], wait: ["backlog", "ready", "review", "merged", "live", "refine"]}]}, {get: "roles"}, {call: "queue.thousandths", args: ["$"], expect: 1000},
		{call: "queue.thousandths", args: [_snap.stats.roles], expect: 1000, why: "the snapshot's own"},
		{call: "queue.flowHtmlHas", args: [_snap, {}, [for k, v in _pctOf {"</td><td>\(v)</td></tr>"}], []], expect: {missing: [], present: []}, why: "each role's share is printed as the JSON has it, to a tenth of a percent"},
	]}
	"page: the verdict first, as of HH:MM BRT, the lead time from Ready, the comparison with too few to compare, the PR and release panels, the DORA box, and still no script or external asset": {suite: "devflow", steps: [
		{call: "queue.flowHtmlChecks", args: [_snap, {}, [
			_verdict, "as of 17:00 BRT", "too few to compare", "Pull requests", "Releases", "rehearsalFailed", "rehearse+preview", "Lead time from Ready", "pronto DORA", "as of 15:00 BRT",
			"Ready wait", "release gap", "release run", "waiting-gap", "an upper bound", "conflict is never recorded", "2026-12-05 17:00 BRT", "Oldest in each wait state", "<svg",
			"Bottlenecks", "Waits", "Work", "<td>1</td><td>issue</td><td>ready</td><td>ready</td><td>18.2%</td><td>2.0h</td>", "<td>3</td><td>release</td><td>gap</td><td>waiting-gap</td><td>9.1%</td>", "<td>3</td><td>release</td><td>run</td><td>fetching</td><td>18.1%</td>", "waiting 45.5%, working 54.5%, unknown 0.0%",
		]], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlChecks", args: [_flowData, {now: "2026-12-05T20:00:00Z"}, ["Lead time from Ready", "No issue reached Merged, Live or Done in the window.", "Pull requests", "Releases"]], expect: {missing: [], script: false}, why: "a snapshot from before change 3 still renders"},
		{call: "queue.flowHtmlChecks", args: [_flowData & {at: "2026-12-05T20:00:00Z", unavailable: ["gh pr list x/y: no network"], machines: {release: _relWant}}, {}, ["Partial: 1 source could not be read", "gh pr list x/y: no network", "Pull requests were not read."]], expect: {missing: [], script: false}, why: "a machine that could not be read is named, not shown as empty"},
	]}
	"page: every untrusted string is escaped: an unavailable line, a DORA app, a state, a cause, a step, a lane, a metric and a stage name (FLOW-11)": {suite: "devflow", steps: [
		{call: "queue.flowHtmlHas", args: [_evil, {}, ["&lt;b onmouseover=x&gt;", "&lt;i&gt;", "&lt;u&gt;", "&lt;s&gt;", "&lt;q&gt;", "&lt;l&gt;", "&lt;c&gt;", "&lt;d&gt;", "&lt;pp&gt;", "&lt;bn&gt;", "&lt;m&gt;", "&lt;g&gt;"], ["<b ", "<i>", "<u>", "<s>", "<q>", "<l>", "<c>", "<d>", "<pp>", "<bn>", "<m>", "<g>"]], expect: {missing: [], present: []}},
		{call: "queue.flowHtmlChecks", args: [_evil, {}, []], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlHas", args: [_flowData & {at: "2026-12-05T20:00:00Z", lead: {count: 1, released: 0, notReleased: 0, noRelease: 0, unlinked: 0, unread: 0, followUps: 0, toMerge: {p50: "boom", p85: null, count: "<z>"}, stages: {ready: {share: "<y>"}}, prStates: {}}}, {}, ["n/a"], ["boom", "<z>", "<y>"]], expect: {missing: [], present: []}, why: "a number that is none is n/a, never printed as it came"},
	]}
	"schema: the snapshot, and each shape of it, refuse a title, a person, a note, a state or an app the machines do not have, and a share over 1": {suite: "devflow", steps: [
		{value: _refusals, holds: {snapOk: true, snapTitle: true, prAuthor: true, doraNotes: true, doraBadApp: true, stateTitle: true, shareOver1: true, unknownState: true, laneAuthor: true, bnOk: true, bnTitle: true, bnKind: true, bnState: true, bnShare: true, bnSnap: true, bnSnapNull: true}},
		{value: df.measureRefusals, holds: {ok: true, leftOut: true, both: true, unknown: true}, why: "workflow_pr.cue measure: a state of the PR machine in neither list, in both, or a name that is no state is refused"},
	]}
	"verb: --from renders a saved snapshot with no read at all (no gh, no gcloud, no cue, no token), needs --html, and refuses a file that is no snapshot": {suite: "devflow", steps: [
		{call: "queue.flowFromSnapshot", args: [_snap, []], holds: {code: 0, stdout: "flow: dashboard written to <dir>/page.html\n"}},
		{call: "queue.flowFromSnapshot", args: [_snap, []]}, {get: "page"}, {call: "queue.verdictOfPage", args: ["$"], expect: _verdict, why: "FLOW-12: the page's verdict is the one the snapshot gives, whoever prints it"},
		{call: "queue.flowFromSnapshot", args: [_snap, ["--no-html"]], holds: {code: 2}},
		{call: "queue.flowFromSnapshot", args: ["not json", []], holds: {code: 1}},
		{call: "queue.flowFromSnapshot", args: ["not json", []]}, {get: "stderr", matches: "flow: --from <dir>/snap.json: it is not JSON"},
		{call: "queue.flowFromSnapshot", args: [{window: 7, stats: {}}, []], holds: {code: 1}, why: "no `at`"},
	]}
	"lead: a pull request opened after its issue merged, reusing the key, is a follow-up and leaves the lead alone": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, list.Concat([_lead.pr, _followUp]), _lead.release, _lead.links & {"bsoneca/pronto#14": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}, _win]}, {pick: ["followUps", "released", "toMerge.p50", "toRelease.p50", "stages.pr.p50"], expect: [1, 1, 28800000, 39600000, 14400000], why: "its merge on the 2nd would have stretched Ready to merge by two days"},
	]}
	"lead: a pull request names every key it carries, so it joins each issue; an issue's Ready wait is from its last Ready and its Implementing the first at or after it": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_bounce, _lead.pr, _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-1", "PRONTO-9"], apps: ["brawl-chess"]}}, _win]}, {pick: ["0.stages.ready", "0.stages.work", "0.stages.pr", "0.status"], expect: [3600000, 3600000, 14400000, "released"]},
		{call: "devflow.leadRows", args: [_lead.issue, _lead.pr, _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-9", "PRONTO-1"], apps: []}}, _win]}, {pick: ["0.status"], expect: ["noRelease"], why: "the second key is the one that matches"},
	]}
	"compare: a partial list suppresses every metric that rests on pull requests, a refusal in the last window only the pull request figures, unread PRs the lead, and a delta that rounds to nothing says 0": {suite: "devflow", steps: [
		{call: "devflow.compareWindows", args: [
			{prPartial: true, lead: {toMerge: {p50: 100, count: 9}}, machines: {pr: {partial: true, toMerge: {p50: 100, count: 9}, red: {share: 0.1}, count: 9}, release: {success: 0.8, outcomes: {released: 8, failed: 2}}}},
			{prPartial: true, lead: {toMerge: {p50: 100, count: 9}}, machines: {pr: {partial: true, toMerge: {p50: 100, count: 9}, red: {share: 0.1}, count: 9}, release: {success: 0.7, outcomes: {released: 7, failed: 3}}}},
		]}, {pick: ["0.say", "0.delta", "1.say", "2.say", "3.say"], expect: ["partial data: not compared", null, "partial data: not compared", "partial data: not compared", "+10 pts"], why: "the release machine is read apart from the pull requests"},
		{call: "devflow.compareWindows", args: [
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {pr: {toMerge: {p50: 100, count: 9}, red: {share: 0.1}, count: 9}}},
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {pr: {partial: true, toMerge: {p50: 100, count: 9}, red: {share: 0.1}, count: 9}}},
		]}, {pick: ["0.say", "1.say", "2.say"], expect: ["0.0h", "partial data: not compared", "partial data: not compared"], why: "pull requests nobody asked for in the last window leave only the pull request figures incomplete: the lead is compared"},
		{call: "devflow.compareWindows", args: [
			{lead: {unread: 1, toMerge: {p50: 3600000, count: 9}}, machines: {issue: {}, pr: {}}},
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {issue: {}, pr: {}}},
		]}, {pick: ["0.say"], expect: ["partial data: not compared"], why: "an issue whose linked pull requests were not read: its lead is a guess"},
		{call: "devflow.compareWindows", args: [
			{lead: {toMerge: {p50: 3599000, count: 9}}, machines: {pr: {red: {share: 0.1996}, count: 9}}},
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {pr: {red: {share: 0.2}, count: 9}}},
		]}, {pick: ["0.say", "2.say", "2.delta"], expect: ["0.0h", "0 pts", 0], why: "no -0.0h and no -0 pts"},
	]}
	"vet: the cue wrapper's slot line is not cue's stderr, any other line is": {suite: "devflow", steps: [
		{call: "queue.cueStderr", args: ["slot: cue .: weight 0 of 15 (cue memory 7.6 GB, 1.6 cores)\n"], expect: ""},
		{call: "queue.cueStderr", args: ["slot: cue .: weight 0 of 15\nboom: field not allowed\n"], expect: "boom: field not allowed\n"},
		{call: "queue.cueStderr", args: ["boom: field not allowed\n"], expect: "boom: field not allowed\n"},
		{call: "queue.cueStderr", args: ["an slot: in the middle\n"], expect: "an slot: in the middle\n"},
	]}
	"unread: one place says which source a snapshot did not read: the board (no issue machine and no lead), the pull requests, the releases; a snapshot with no machines says nothing": {suite: "devflow", steps: [
		{call: "devflow.unreadOf", args: [{machines: {pr: {}, release: {}}, lead: null}], expect: {board: true, pr: false, release: false, prPartial: false}},
		{call: "devflow.unreadOf", args: [{machines: {issue: {}, release: {}}, lead: {count: 1}}], expect: {board: false, pr: true, release: false, prPartial: false}},
		{call: "devflow.unreadOf", args: [{machines: {issue: {}, pr: {partial: true}}, lead: {count: 1}}], expect: {board: false, pr: false, release: true, prPartial: true}},
		{call: "devflow.unreadOf", args: [{machines: {pr: {}, release: {}}, lead: {count: 1}}], expect: {board: false, pr: false, release: false, prPartial: false}, why: "a lead means the board was read"},
		{call: "devflow.unreadOf", args: [{window: 7, lead: null}], expect: {board: false, pr: false, release: false, prPartial: false}, why: "a snapshot saved before the machines"},
		{call: "devflow.unreadOf", args: [null], expect: {board: false, pr: false, release: false, prPartial: false}},
	]}
	"unread: the verdict names pull requests and releases that were not read, beside the sources unavailable": {suite: "devflow", steps: [
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 1, released: 0, toMerge: {p50: 86400000}, stages: {}}, machines: {issue: {}, release: {}}, compare: [], unavailable: ["gh pr list x: gh: not found"]}], expect: "flow 7d: Ready→merge p50 1.0d (1) (partial: pull requests not read, 1 source unavailable)"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 1, released: 0, toMerge: {p50: 86400000}, stages: {}}, machines: {issue: {}, pr: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→merge p50 1.0d (1) (partial: releases not read)", why: "no '0 of 1 released': the releases were not read, not absent"},
	]}
	"unread: with the pull requests or the releases not read the headline says no N of M released, since an issue is tied to a release through its pull request": {suite: "devflow", steps: [
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: 2, toMerge: {p50: 86400000}, toRelease: {p50: 172800000, count: 2}, stages: {}}, machines: {issue: {}, release: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→merge p50 1.0d (3) (partial: pull requests not read)"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: 2, toMerge: {p50: 86400000}, toRelease: {p50: 172800000, count: 2}, stages: {}}, machines: {issue: {}, pr: {}, release: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→release p50 2.0d (2 of 3 released)", why: "both read: unchanged"},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {get: "verdict", matches: "^flow 7d: Ready→merge p50 "},
	]}
	"compare: a machine that was not read is not compared, whatever the counts: not read, never too few": {suite: "devflow", steps: [
		{call: "devflow.compareWindows", args: [
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {issue: {}}},
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {issue: {}}},
		]}, {map: {pick: ["name", "say", "cur", "delta"]}, expect: [["readyToMerge", "0.0h", 3600000, 0], ["prToMerge", "not read: not compared", null, null], ["redShare", "not read: not compared", null, null], ["releaseSuccess", "not read: not compared", null, null]]},
		{call: "devflow.compareWindows", args: [
			{lead: null, machines: {pr: {toMerge: {p50: 1, count: 9}, red: {share: 0}, count: 9}, release: {success: 1, outcomes: {released: 9, failed: 0}}}},
			{lead: null, machines: {}},
		]}, {pick: ["0.say"], expect: ["not read: not compared"], why: "no board"},
	]}
	"snapshot: a source that was not read is said so on every surface: the pull requests, the releases": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {pick: ["compare.0.say", "compare.1.say", "compare.2.say", "verdict"], expect: ["partial data: not compared", "not read: not compared", "not read: not compared", "flow 7d: Ready→merge p50 1.0d (3) · biggest wait: issue ready 5% · vs last 7d: Ready→merge partial data: not compared (partial: pull requests not read, 1 source unavailable)"]},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.textMatching", args: ["$", "with no linked PR|with PRs not read|follow-up PRs|^lead.*[0-9] released|not yet|Ready to release p50"], expect: [], why: "no linked PR and no 0 released are facts when the pull requests were not read: an issue is tied to a release only through its pull request"},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.textMatching", args: ["$", "Ready to release"], expect: ["  Ready to merge p50 1.0d p85 1.1d; Ready to release n/a (pull requests not read)"]},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.textMatching", args: ["$", "^lead from Ready"], expect: ["lead from Ready (3 issues: what was released is not known, the pull requests were not read):"]},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {pick: ["compare.3.say"], expect: ["not read: not compared"]},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.textMatching", args: ["$", "released, |Ready to release"], expect: ["  Ready to merge p50 2.0h p85 8.0h; Ready to release n/a (releases not read)"], why: "no '0 released, 1 not yet' and no p50 of nothing"},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.textMatching", args: ["$", "^lead from Ready"], expect: ["lead from Ready (3 issues: releases not read, 2 with no release app, 0 with no linked PR, 0 with PRs not read; 0 follow-up PRs left out):"]},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
	]}
	"page: a board that was not read shows no empty board: no throughput, no roles at 0, no completed or waiting items, one line says so": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads & {issue: null, unavailable: ["board: no token"]}]}, {call: "queue.flowHtmlHas", args: ["$", {}, ["The board was not read, so there are no role times, completed items, waiting issues or lanes. Times in BRT."], ["throughput", "No completed item in the window.", "No open issue waits in a wait state.", "No lane figures.", "biggest wait", "Oldest in each wait state", "p50 of each role"]], expect: {missing: [], present: []}},
		{call: "queue.snapshotRuns", args: [_reads]}, {call: "queue.flowHtmlHas", args: ["$", {}, ["throughput", "Oldest in each wait state", "items reached Merged, Live or Done"], ["The board was not read"]], expect: {missing: [], present: []}, why: "a board that was read keeps its sections"},
	]}
	"page: pull requests and releases that were not read are said so, and the lead breakdown does not count them as nothing": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.flowHtmlHas", args: ["$", {}, ["Pull requests were not read.", "the pull requests were not read, so what was released is not known, and none is counted as linked"], ["with no linked pull request", "follow-up pull requests", "0 released", "0 not yet released", "were not read, so none"]], expect: {missing: [], present: []}},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.flowHtmlHas", args: ["$", {}, ["Releases were not read.", "releases were not read"], ["0 not yet released", "No release ran in the window."]], expect: {missing: [], present: []}},
	]}
	"page: a saved snapshot's what-if figure and share over no sample show n/a, never 0m or 0.0%": {suite: "devflow", steps: [
		{call: "queue.flowHtmlChecks", args: [_flowData & {whatif: [{param: "slots", lane: "engineer", today: 1, value: 2, exact: true, partial: false, figures: [{name: "fixFirstReady", observed: 0, whatif: 0, n: [0, 0], delta: null, say: "p50 0m → 0m (too few to compare (n 0, floor 7))"}, {name: "released", observed: 0, whatif: 0, n: [0, 0], delta: null, say: "0 → 0"}], bounds: {}}], compare: [{name: "redShare", cur: 0, prev: 0, n: [0, 0], delta: null, say: "too few to compare (0 vs 0, floor 7)"}, {name: "prToMerge", cur: 0, prev: 0, n: [0, 0], delta: null, say: "too few"}]}, {}, ["<td>fix-first Ready</td><td>n/a</td><td>n/a</td>", "<td>released, of the window's issues</td><td>0</td><td>0</td>", "<td>pull requests that went red</td><td>n/a</td><td>n/a</td>", "<td>PR creation to merge, p50</td><td>n/a</td><td>n/a</td>"]], expect: {missing: [], script: false}},
	]}
	"page: the unread-board line ends with the stamp and then the full stop": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads & {issue: null, unavailable: ["board: no token"]}]}, {call: "queue.flowHtmlChecks", args: ["$", {now: "2026-12-05T21:00:00Z"}, ["waiting issues or lanes · generated 2026-12-05 18:00 BRT. Times in BRT."]], expect: {missing: [], script: false}},
	]}
	"page: a saved snapshot's time figure over no sample shows n/a, never 0m": {suite: "devflow", steps: [
		{call: "queue.flowHtmlChecks", args: [_flowData & {lead: {count: 1, released: 0, notReleased: 1, noRelease: 0, unlinked: 0, unread: 0, followUps: 0, toMerge: {p50: 3600000, p85: 3600000, count: 1}, toRelease: {p50: 0, p85: 0, count: 0}, stages: {ready: {p50: 0, p85: 0, count: 0, share: 0.5, unknownShare: 0}}, prStates: {}}}, {}, ["<td>ready (Ready wait, wait)</td><td>n/a</td><td>n/a</td>", "Ready to release p50 n/a p85 n/a (0)"]], expect: {missing: [], script: false}},
	]}
	"snapshot: a saved snapshot's text lines show n/a for a time over no sample": {suite: "devflow", steps: [
		{call: "queue.textMatching", args: [_flowData & {lead: {count: 1, released: 0, notReleased: 1, noRelease: 0, unlinked: 0, unread: 0, followUps: 0, toMerge: {p50: 3600000, p85: 3600000, count: 1}, toRelease: {p50: 0, p85: 0, count: 0}, stages: {ready: {p50: 0, p85: 0, count: 0, share: 0.5, unknownShare: 0}}, prStates: {}}}, "^  (ready:|Ready to merge)"], expect: ["  Ready to merge p50 1.0h p85 1.0h; Ready to release p50 n/a p85 n/a (0)", "  ready: p50 n/a p85 n/a, 50.0% of lead"]},
	]}
	"compare: a window with no sample has no figure: its cur and prev are null, never 0, and the delta too": {suite: "devflow", steps: [
		{call: "devflow.compareWindows", args: [
			{lead: {toMerge: {p50: 0, count: 0}}, machines: {pr: {toMerge: {p50: 0, count: 0}, red: {share: 0}, count: 0}}},
			{lead: {toMerge: {p50: 0, count: 0}}, machines: {pr: {toMerge: {p50: 0, count: 0}, red: {share: 0}, count: 0}}},
		]}, {map: {pick: ["name", "cur", "prev", "delta"]}, expect: [["readyToMerge", null, null, null], ["prToMerge", null, null, null], ["redShare", null, null, null], ["releaseSuccess", null, null, null]]},
	]}
	"snapshot: snapshotOf on fixed reads holds #FlowSnapshot, carries the notes apart from unavailable, and marks the pull requests partial only when the read said so": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads]}, {pick: ["notes", "unavailable", "machines.pr.partial", "previous.machines.pr.partial"], expect: [["pronto: 3 of 9 PRs not read"], [], false, false]},
		{call: "queue.snapshotRuns", args: [_reads]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & {prPartial: true}]}, {pick: ["machines.pr.partial", "previous.machines.pr.partial", "compare.0.say", "compare.3.say"], expect: [true, true, "partial data: not compared", "too few to compare (3 vs 0, floor 7)"]},
		{call: "queue.snapshotRuns", args: [_reads & {prPartial: true}]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & {prRead: false, prPartial: true}]}, {pick: ["machines.pr", "compare.0.say", "compare.1.say"], expect: [null, "partial data: not compared", "not read: not compared"], why: "no list, no links: the lead rests on pull requests that were never read, and the pull request figure is not read"},
		{call: "queue.snapshotRuns", args: [_reads & {prEvents: [], links: close({})}]}, {pick: ["machines.pr.count", "machines.pr.partial", "compare.0.say", "compare.1.say", "unavailable"], expect: [0, false, "too few to compare (3 vs 0, floor 7)", "too few to compare (0 vs 0, floor 7)", []], why: "no repository configured: the pull request source is read and empty (flowReadsOf), nothing was left out, so nothing is partial"},
		{call: "queue.snapshotRuns", args: [_reads & {prEvents: [], links: close({})}]}, {get: "verdict", matches: "^((?!partial).)*$", why: "and no headline says that pull requests were not read"},
		{call: "queue.snapshotRuns", args: [_reads & {prRefused: true}]}, {pick: ["machines.pr.partial", "previous.machines.pr.partial", "compare.0.say", "compare.1.say"], expect: [false, true, "too few to compare (3 vs 0, floor 7)", "partial data: not compared"], why: "a refusal makes only the last window's pull request figures partial"},
		{call: "queue.snapshotRuns", args: [_reads & {prRead: false, issue: null}]}, {pick: ["machines.pr", "lead", "summary"], expect: [null, null, "flow 7d: the board could not be read"]},
		{call: "queue.snapshotRuns", args: [_reads & {issue: null, unavailable: ["board: no token"]}]}, {get: "verdict", expect: "flow 7d: the board was not read: no lead time (partial: 1 source unavailable)", why: "an unread board is not an empty one"},
		{call: "queue.snapshotRuns", args: [_reads & {issue: null, unavailable: ["board: no token"]}]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & {issue: null, unavailable: ["board: no token"]}]}, {call: "queue.textLinesMissing", args: ["$", ["flow 7d: nothing reached Merged, Live or Done"]], expect: ["flow 7d: nothing reached Merged, Live or Done"], why: "the verdict says the board was not read, and no line says that nothing reached Merged"},
		{call: "queue.snapshotRuns", args: [_reads & {issue: null, unavailable: ["board: no token"]}]}, {call: "queue.flowHtmlChecks", args: ["$", {}, ["The board was not read, so there is no lead time."]], expect: {missing: [], script: false}},
	]}
	"page: the unread and follow-up counts, the notes, and a partial pull request panel are shown, and the notes never touch the verdict": {suite: "devflow", steps: [
		{call: "queue.flowHtmlChecks", args: [_evil & {notes: ["pronto: 3 of 9 PRs not read"], machines: {pr: {partial: true}}, lead: {unread: 2, followUps: 1}}, {}, ["Notes on what was read", "pronto: 3 of 9 PRs not read", "2 whose linked pull requests were not read", "1 follow-up pull requests", "Not every pull request was read"]], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlHas", args: [_flowData & {at: "2026-12-05T20:00:00Z", notes: ["pronto: 3 of 9 PRs not read"]}, {}, ["pronto: 3 of 9 PRs not read"], ["(partial:"]], expect: {missing: [], present: []}},
	]}
	"verb: --from takes its flags with no repository first, as `flow --from s.json --html p.html`": {suite: "devflow", steps: [
		{call: "queue.flowFromSnapshot", args: [_snap, ["--no-repo"]], holds: {code: 0}},
	]}
	"wanted: a pull request is read when it was updated in the last window, or names an issue that reached Merged in either window, whatever its own age": {suite: "devflow", steps: [
		{call: "queue.wantedRuns", args: [_ev.issue, "2026-12-05T20:00:00Z", 7, [
										{updatedAt: "2026-12-04T10:00:00Z", keys: []},
										{updatedAt: "2026-11-25T10:00:00Z", keys: ["PRONTO-1"]},
										{updatedAt: "2026-11-25T10:00:00Z", keys: ["PRONTO-9", "PRONTO-3"]},
										{updatedAt: "2026-11-25T10:00:00Z", keys: ["PRONTO-9"]},
										{updatedAt: "2026-11-25T10:00:00Z", keys: ["PRONTO-4"]},
										{updatedAt: "2026-11-25T10:00:00Z", keys: ["PRONTO-5"]},
		]], expect: [true, true, true, false, false, false], why: "PRONTO-1 merged in the last window and its pull request was last updated before it: wanted. PRONTO-4 reached Merged on the 20th, before both windows; PRONTO-5 is in work"
		},
	]}
	"lead: a pull request created exactly when the issue reached Merged stays, one created before it and merged after has its merge capped, and one read plus one unread that is a follow-up is unread": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, [
			#PE & {id: "bsoneca/pronto#15", at: "2026-11-30T18:00:00Z", from: null, to: "checking"},
			#PE & {id: "bsoneca/pronto#15", at: "2026-11-30T18:00:00Z", from: "checking", to: "merged"},
		], _lead.release, {"bsoneca/pronto#15": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}, _win]}, {pick: ["followUps", "released", "unlinked", "stages.pr.count"], expect: [0, 1, 0, 1], why: "at the instant, not after it: the pull request is the issue's, and its PR stage is a zero sample (it was entered, for no time), not a stage never entered"},
		{call: "devflow.leadStages", args: [_lead.issue, [
			#PE & {id: "bsoneca/pronto#16", at: "2026-11-30T14:00:00Z", from: null, to: "checking"},
			#PE & {id: "bsoneca/pronto#16", at: "2026-12-02T10:00:00Z", from: "checking", to: "merged"},
		], _lead.release, {"bsoneca/pronto#16": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}, _win]}, {pick: ["followUps", "toMerge.p50", "stages.pr.p50"], expect: [0, 28800000, 14400000], why: "its merge on the 2nd is capped at the instant the issue reached Merged"},
		{call: "devflow.leadStages", args: [_lead.issue, _followUp, _lead.release, {"bsoneca/pronto#14": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}, "bsoneca/pronto#99": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}, _win]}, {pick: ["followUps", "unread", "unlinked"], expect: [1, 1, 0], why: "the one read is a follow-up and #99 was never read: not a lead from no pull request at all"},
	]}
	"page: a note is escaped like any other string": {suite: "devflow", steps: [
		{call: "queue.flowHtmlHas", args: [_flowData & {at: "2026-12-05T20:00:00Z", notes: ["<script>alert(1)</script>"]}, {}, ["&lt;script&gt;alert(1)&lt;/script&gt;"], ["<script"]], expect: {missing: [], present: []}},
	]}
}

// --- PRONTO-3133: one lead-time rule. An issue still waiting for a release counts at its wait so far, a zero is a sample, and an issue with no release run to wait for waits for nothing. ---

// _lead's issue with the window ending at 20:00 on the 30th: merged at 18:00 and released by the run that began at 19:00 and ends at 21:00, so at 20:00 it waits. Ready 10:00, implementing 12:00, PR 14:00, merged 18:00.
// Hand-worked, at the window's end: Ready to merge 8 h, Ready to release 10 h (to 20:00, a wait so far), stages 2, 2, 4, 2 and no run: ten hours in all, shares .2, .2, .4, .2 and 0.
_waitWant: df.#LeadStats & {
	count: 1, released: 0, notReleased: 1, noRelease: 0, noRun: 0, unlinked: 0, unread: 0, followUps: 0
	toMerge: {p50: 28800000, p85: 28800000, count: 1, open: 0}
	toRelease: {p50: 36000000, p85: 36000000, count: 1, open: 1}
	stages: {
		ready: {p50: 7200000, p85: 7200000, count: 1, share: 0.2, unknownShare: 0, open: 0}
		work: {p50: 7200000, p85: 7200000, count: 1, share: 0.2, unknownShare: 0, open: 0}
		pr: {p50: 14400000, p85: 14400000, count: 1, share: 0.4, unknownShare: 0, open: 0}
		gap: {p50: 7200000, p85: 7200000, count: 1, share: 0.2, unknownShare: 0, open: 1}
		run: {p50: 0, p85: 0, count: 0, share: 0, unknownShare: 0, open: 0}
	}
	prStates: {checking: {share: 0.5, unknownShare: 0}, green: {share: 0.5, unknownShare: 0}}
}
// Its gap is two hours: the hour of waiting-gap (18:00 to 19:00) and the hour of the run in progress (19:00 to 20:00, fetching), the way a missed train's is.
_bnWaitWant: df.#Bottlenecks & {
	count: 1, total:    36000000, open: 1
	wait:  0.6, work: 0.4, unknown: 0
	byMachine: {issue: 0.4, pr: 0.4, release: 0.2}
	rows: [
		#BR & {machine: "issue", stage: "ready", state: "ready", kind: "wait", ms: 7200000, share: 0.2},
		#BR & {machine: "issue", stage: "work", state: "implementing", kind: "work", ms: 7200000, share: 0.2},
		#BR & {machine: "pr", stage: "pr", state: "checking", kind: "work", ms: 7200000, share: 0.2},
		#BR & {machine: "pr", stage: "pr", state: "green", kind: "wait", ms: 7200000, share: 0.2},
		#BR & {machine: "release", stage: "gap", state: "fetching", kind: "wait", ms: 3600000, share: 0.1},
		#BR & {machine: "release", stage: "gap", state: "waiting-gap", kind: "wait", ms: 3600000, share: 0.1},
	]
}
// brawl-chess paused by the owner from 17:00, with the merge at 18:00: the pause counts as release wait (decided 2026-12-06).
_pausedRelease: [
	#RE & {id: "brawl-chess", at: "2026-11-30T08:00:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
	#RE & {id: "brawl-chess", at: "2026-11-30T17:00:00Z", from: "waiting-gap", to: "paused", src: {kind: "skip", ref: "paused"}},
]
// Three issues with no pull request: Ready waits of 0, 0 and 1 hour (the first two start work at the instant they are ready), each then an hour of work and an hour in Review.
_zeroLead: issue: [
	#IE & {id: "PRONTO-21", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-21", at: "2026-11-30T10:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-21", at: "2026-11-30T11:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-21", at: "2026-11-30T12:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-22", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-22", at: "2026-11-30T10:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-22", at: "2026-11-30T11:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-22", at: "2026-11-30T12:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-23", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-23", at: "2026-11-30T11:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-23", at: "2026-11-30T12:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-23", at: "2026-11-30T13:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
]
// A snapshot saved before this change: zeros for what was not read or not yet released, no `open`, no `noRun`; an issue waiting for a release added nothing to the gap or the run.
_leadOld: df.#LeadStats & {
	count: 1, released: 0, notReleased: 1, noRelease: 0, unlinked: 0, unread: 0, followUps: 0
	toMerge: {p50: 28800000, p85: 28800000, count: 1}
	toRelease: {p50: 0, p85: 0, count: 0}
	stages: {
		ready: {p50: 7200000, p85: 7200000, count: 1, share: 0.25, unknownShare: 0}
		work: {p50: 7200000, p85: 7200000, count: 1, share: 0.25, unknownShare: 0}
		pr: {p50: 14400000, p85: 14400000, count: 1, share: 0.5, unknownShare: 0}
		gap: {p50: 0, p85: 0, count: 0, share: 0, unknownShare: 0}
		run: {p50: 0, p85: 0, count: 0, share: 0, unknownShare: 0}
	}
	prStates: {checking: {share: 0.5, unknownShare: 0}, green: {share: 0.5, unknownShare: 0}}
}
_bnOld: df.#Bottlenecks & {
	count: 1, total:    28800000
	wait:  0.5, work: 0.5, unknown: 0
	byMachine: {issue: 0.5, pr: 0.5, release: 0}
	rows: [
		#BR & {machine: "issue", stage: "ready", state: "ready", kind: "wait", ms: 14400000, share: 0.5},
		#BR & {machine: "issue", stage: "work", state: "implementing", kind: "work", ms: 14400000, share: 0.5},
	]
}
_machinesRead: {pr: _prWant, release: _relWant, issue: _issueWant}
_snapOld: _flowData & {at: "2026-12-05T20:00:00Z", lead: _leadOld, bottlenecks: _bnOld, machines: _machinesRead, compare: [], unavailable: []}
_snapWait: _flowData & {at: "2026-12-05T20:00:00Z", lead: _waitWant, bottlenecks: _bnWaitWant, machines: _machinesRead, compare: [], unavailable: []}

cases: {
	"lead: an issue still waiting for a release counts at its wait so far, up to the window's end: Ready to release and the gap are samples marked open, the run has none until a run is known": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid], expect: _waitWant, why: "gap 18:00 to 20:00 is 2 h (7200000), Ready 10:00 to 20:00 is 10 h (36000000), one waiting; the run adds nothing"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid]}, {get: "stages"}, {call: "queue.thousandths", args: ["$"], expect: 1000, why: "FLOW-8: the shares still add up to exactly 1"},
		{call: "devflow.leadRows", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid]}, {pick: ["0.status", "0.stages", "0.tStart", "0.tEnd", "0.gapStates", "0.runStates"], expect: ["notReleased", {ready: 7200000, work: 7200000, pr: 14400000, gap: 7200000, run: 0}, null, null, {"waiting-gap": {ms: 3600000, unk: 0}, fetching: {ms: 3600000, unk: 0}}, {}], why: "the hour of the run in progress at the window's end is gap, the state the app is in"},
		{call: "queue.leadStagesReversed", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid], expect: _waitWant, why: "the figures do not depend on the order the events were read in"},
	]}
	"lead: the paused app's time counts as release wait, as the gap in the state it is in": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _pausedRelease, _lead.links, _winMid]}, {pick: ["notReleased", "stages.gap.p50", "stages.gap.open", "toRelease.p50", "toRelease.open"], expect: [1, 7200000, 1, 36000000, 1]},
		{call: "devflow.leadRows", args: [_lead.issue, _lead.pr, _pausedRelease, _lead.links, _winMid]}, {pick: ["0.gapStates"], expect: [{paused: {ms: 7200000, unk: 0}}]},
		{call: "devflow.bottlenecks", args: [_lead.issue, _lead.pr, _pausedRelease, _lead.links, _winMid]}, {pick: ["open", "rows.4.machine", "rows.4.stage", "rows.4.state", "rows.4.kind", "rows.4.ms"], expect: [1, "release", "gap", "paused", "wait", 7200000]},
	]}
	"bottlenecks: a waiting issue is in the gap up to the window's end: the rows of each stage add up to the lead's stage (FLOW-13), the shares add up to 1, `open` counts the waiting, and the order read does not matter": {suite: "devflow", steps: [
		{call: "devflow.bottlenecks", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid], expect: _bnWaitWant, why: "ready and green wait, implementing and checking work, the gap is two rows of an hour: waiting-gap and the run in progress"},
		{call: "devflow.bottlenecks", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid]}, {get: "rows"}, {call: "queue.bottleneckStages", args: ["$"], expect: {ready: 7200000, work: 7200000, pr: 14400000, gap: 7200000}, why: "the stages of leadRows: no run row for a waiting issue"},
		{call: "devflow.bottlenecks", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid]}, {get: "rows"}, {call: "queue.thousandths", args: ["$"], expect: 1000},
		{call: "queue.bottlenecksReversed", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _winMid], expect: _bnWaitWant},
	]}
	"lead: an issue with no release run to wait for waits for nothing: an app with no release event, or an issue the board already had Live with no matching run, is noRun with no gap sample": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: ["aprende"]}}, _winMid]}, {pick: ["released", "notReleased", "noRun", "toRelease.count", "stages.gap.count", "stages.gap.open", "stages.gap.share"], expect: [0, 0, 1, 0, 0, 0, 0]},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, [_lead.release[0], _lead.release[1], _lead.release[2]], _lead.links, _win]}, {pick: ["noRun", "notReleased", "toRelease.count", "stages.gap.count"], expect: [1, 0, 0, 0], why: "Live since 12-01 09:00, and the only run began before the merge"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, [_lead.release[0], _lead.release[1], _lead.release[2]], _lead.links, _winMid]}, {pick: ["noRun", "notReleased", "toRelease.open", "stages.gap.count"], expect: [0, 1, 1, 1], why: "the same events, a window that ends before it was Live: it waits"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, _win]}, {pick: ["released", "noRun", "toRelease.open"], expect: [1, 0, 0], why: "a run that released it wins over everything"},
	]}
	"lead: a zero is a sample in every stage the issue passed: Ready waits of 0, 0 and 1 hour have a p50 of 0 over 3, in the stage and in the `issue ready` row": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_zeroLead.issue, [], [], {}, _win]}, {pick: ["count", "unlinked", "stages.ready.p50", "stages.ready.p85", "stages.ready.count", "stages.work.count", "stages.pr.count", "stages.gap.count", "stages.run.count", "toMerge.count"], expect: [3, 3, 0, 3600000, 3, 3, 3, 0, 0, 3], why: "before: p50 1 h over the one that waited"},
		{call: "devflow.bottlenecks", args: [_zeroLead.issue, [], [], {}, _win]}, {pick: ["rows.0.state", "rows.0.items", "rows.2.state", "rows.2.items", "rows.2.p50", "rows.2.p85", "rows.2.ms"], expect: ["implementing", 3, "ready", 3, 0, 3600000, 3600000]},
		{call: "devflow.bottlenecks", args: [[for e in _zeroLead.issue if e.id != "PRONTO-23" {e}], [], [], {}, _win]}, {get: "rows"}, {map: {get: "state"}, expect: ["implementing", "none"], why: "two issues that never waited: the ready row totals 0 ms and is left out"},
	]}
	"lead: with the pull requests or the releases not read, the raw lead fields that rest on them are null, never 0, the snapshot holds its shape, and the page and the terminal cope": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {pick: ["lead.count", "lead.released", "lead.notReleased", "lead.noRelease", "lead.noRun", "lead.unlinked", "lead.unread", "lead.followUps", "lead.toRelease", "lead.toMerge.count"], expect: [3, null, null, null, null, null, null, null, null, 3]},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.flowHtmlHas", args: ["$", {}, ["Pull requests were not read."], ["null", "NaN", "undefined"]], expect: {missing: [], present: []}},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.textMatching", args: ["$", "null|NaN|undefined"], expect: []},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {pick: ["lead.count", "lead.released", "lead.notReleased", "lead.noRelease", "lead.noRun", "lead.unlinked", "lead.unread", "lead.followUps", "lead.toRelease"], expect: [3, null, null, 2, null, 0, 0, 0, null], why: "the pull requests were read: what rests on them alone is a number"},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.flowHtmlHas", args: ["$", {}, ["Releases were not read."], ["null", "NaN", "undefined"]], expect: {missing: [], present: []}},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.textMatching", args: ["$", "null|NaN|undefined"], expect: []},
		{call: "queue.snapshotRuns", args: [_reads]}, {pick: ["lead.released", "lead.noRun", "lead.toRelease.open"], expect: [1, 0, 0], why: "both read: numbers, and `open` is written even at 0"},
		{value: {old: _leadOld.count, oldZero: _leadOld.released, negative: ((df.#LeadStats & _leadOld & {released: -1}).count == _|_) & true, notANumber: ((df.#LeadStats & _leadOld & {noRun: "x"}).count == _|_) & true, openNegative: ((df.#LeadPct & {p50: 1, p85: 1, count: 1, open: -1}).count == _|_) & true}, holds: {old: 1, oldZero: 0, negative: true, notANumber: true, openNegative: true}, why: "a snapshot saved before this change, with zeros and no `open`, is still valid"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: null, notReleased: null, unread: null, toMerge: {p50: 86400000, count: 3}, toRelease: null, stages: {}}, machines: {issue: {}, pr: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→merge p50 1.0d (3) (partial: releases not read)"},
		{call: "devflow.compareWindows", args: [{lead: {unread: null, toMerge: {p50: 3600000, count: 9}}, machines: {issue: {}, pr: {}}}, {lead: {unread: null, toMerge: {p50: 3600000, count: 9}}, machines: {issue: {}, pr: {}}}]}, {pick: ["0.say"], expect: ["0.0h"]},
	]}
	"verdict: an issue waiting for a release leads with Ready to release as a lower bound, even with none released; a snapshot saved before `open` keeps the old line": {suite: "devflow", steps: [
		{call: "devflow.flowVerdict", args: [_snapWait], expect: "flow 7d: Ready→release p50 ≥ 0.4d (0 of 1 released) · biggest wait: issue ready 20%"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: 1, notReleased: 1, toMerge: {p50: 86400000, count: 3}, toRelease: {p50: 172800000, p85: 172800000, count: 2, open: 1}, stages: {}}, machines: {issue: {}, pr: {}, release: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→release p50 ≥ 2.0d (1 of 3 released)"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: 2, notReleased: 0, toMerge: {p50: 86400000, count: 3}, toRelease: {p50: 172800000, p85: 172800000, count: 2, open: 0}, stages: {}}, machines: {issue: {}, pr: {}, release: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→release p50 2.0d (2 of 3 released)", why: "none waiting: no bound"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 3, released: 0, notReleased: 2, toMerge: {p50: 86400000, count: 3}, toRelease: {p50: 0, p85: 0, count: 0}, stages: {}}, machines: {issue: {}, pr: {}, release: {}}, compare: [], unavailable: []}], expect: "flow 7d: Ready→merge p50 1.0d (3)", why: "a snapshot saved before `open`: its toRelease has no waiting issues, so the line is the old one"},
	]}
	"snapshot: a waiting issue is marked on the terminal and the page: Ready to release and the gap say ≥ with the waiting count and how it is counted; a snapshot saved before `open` prints as before": {suite: "devflow", steps: [
		{call: "queue.textMatching", args: [_snapWait, "^lead from Ready|^  (ready:|gap:|Ready to merge)"], expect: [
			"lead from Ready (1 issue: 0 released, 1 still waiting (counted to the window's end), 0 with no release run to wait for, 0 with no release app, 0 with no linked PR, 0 with PRs not read; 0 follow-up PRs left out):",
			"  Ready to merge p50 8.0h p85 8.0h; Ready to release p50 ≥ 10.0h p85 ≥ 10.0h (1, 1 still waiting)",
			"  ready: p50 2.0h p85 2.0h, 20.0% of lead",
			"  gap: p50 ≥ 2.0h p85 ≥ 2.0h, 20.0% of lead (1 issue, 1 still waiting, counted to the window's end)",
		]},
		{call: "queue.flowHtmlChecks", args: [_snapWait, {}, [
			"Ready to release p50 ≥ 10.0h p85 ≥ 10.0h (1, 1 still waiting)", "<td>gap (release gap, wait)</td><td>≥ 2.0h</td><td>≥ 2.0h</td>", "<td>ready (Ready wait, wait)</td><td>2.0h</td><td>2.0h</td>",
			"0 released, 1 still waiting for a release (counted at its wait so far, marked ≥), 0 with no release run to wait for",
			"An issue still waiting for a release counts at its wait so far, up to the end of the window: 1 waiting.",
		]], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlHas", args: [_snapWait, {}, [], ["Time not yet released is not counted"]], expect: {missing: [], present: []}},
		{call: "queue.textMatching", args: [_snapOld, "^lead from Ready|^  (gap:|Ready to merge)|≥"], expect: [
			"lead from Ready (1 issue: 0 released, 1 not yet, 0 with no release app, 0 with no linked PR, 0 with PRs not read; 0 follow-up PRs left out):",
			"  Ready to merge p50 8.0h p85 8.0h; Ready to release p50 n/a p85 n/a (0)",
			"  gap: p50 n/a p85 n/a, 0.0% of lead",
		], why: "a snapshot with no `open`: the old wording, no bound"},
		{call: "queue.flowHtmlHas", args: [_snapOld, {}, ["0 released, 1 not yet released", "Time not yet released is not counted: an unreleased issue adds nothing to the release gap and run."], ["≥", "still waiting"]], expect: {missing: [], present: []}},
		{call: "queue.flowFromSnapshot", args: [_snapOld, []], holds: {code: 0, stdout: "flow: dashboard written to <dir>/page.html\n"}, why: "a saved snapshot with no `open` renders with --from"},
		{call: "queue.flowFromSnapshot", args: [_snapWait, []], holds: {code: 0}},
	]}
}

// --- PRONTO-3133, second pass: only a stage the issue entered is a sample; an unread source gives no figure; the rules of the wait are held case by case. ---

// Four issues on 11-30 with no pull request and no release. 31 was made in Review (10:00, merged 12:00): it never entered Ready or Implementing. 32 was made in Implementing (10:00, Review 13:00, merged 14:00):
// it never entered Ready. 33 went Ready 10:00, Implementing 11:00, Review 12:00, merged 14:00. 34 went Ready and Implementing at 10:00 (a Ready of 0), Review 11:00, merged 11:30.
_enter: issue: [
	#IE & {id: "PRONTO-31", at: "2026-11-30T10:00:00Z", from: null, to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-31", at: "2026-11-30T12:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-32", at: "2026-11-30T10:00:00Z", from: null, to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-32", at: "2026-11-30T13:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-32", at: "2026-11-30T14:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-33", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-33", at: "2026-11-30T11:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-33", at: "2026-11-30T12:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-33", at: "2026-11-30T14:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-34", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-34", at: "2026-11-30T10:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-34", at: "2026-11-30T11:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-34", at: "2026-11-30T11:30:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
]

// One issue, one pull request and brawl-chess, for the rules of the wait. PRONTO-51: Ready 10:00, Implementing 11:00, Review 12:00, merged 14:00 on 11-30; its pull request #51 from 12:00 to 14:00.
_m: issue: [
	#IE & {id: "PRONTO-51", at: "2026-11-30T10:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-51", at: "2026-11-30T11:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-51", at: "2026-11-30T12:00:00Z", from: "implementing", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-51", at: "2026-11-30T14:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
]
_m: pr: [
	#PE & {id: "bsoneca/pronto#51", at: "2026-11-30T12:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#51", at: "2026-11-30T14:00:00Z", from: "checking", to: "merged"},
]
_m: links: {"bsoneca/pronto#51": {keys: ["PRONTO-51"], apps: ["brawl-chess"]}}
// Its second twin, whose app has no release log at all.
_m: issue2: [for e in _m.issue {#IE & {id: "PRONTO-52", at: e.at, from: e.from, to: e.to, facts: {lane: "engineer"}}}]
_m: pr2: [for e in _m.pr {#PE & {id: "bsoneca/pronto#52", at: e.at, from: e.from, to: e.to}}]
_m: links2: {"bsoneca/pronto#52": {keys: ["PRONTO-52"], apps: ["aprende"]}}
_mLogAt: {
	for t in ["2026-11-30T08:00:00Z", "2026-11-30T20:00:00Z", "2026-11-30T21:00:00Z"] {
		"\(t)": [#RE & {id: "brawl-chess", at: t, from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}}]
	}
}
_mTo20: {from: "2026-11-29T00:00:00Z", to: "2026-11-30T20:00:00Z"}

cases: {
	"lead: a stage is a sample only for an issue that entered it: Ready needs a Ready entry, work an Implementing entry, the PR stage a pull request or a Review entry; an entered stage of no time is a 0, a stage never entered is no sample": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_enter.issue, [], [], {}, _win]}, {map: {pick: ["key", "entered"]}, expect: [
			["PRONTO-31", {ready: false, work: false, pr: true}],
			["PRONTO-32", {ready: false, work: true, pr: true}],
			["PRONTO-33", {ready: true, work: true, pr: true}],
			["PRONTO-34", {ready: true, work: true, pr: true}],
		], why: "31 was made in Review, 32 in Implementing"},
		{call: "devflow.leadStages", args: [_enter.issue, [], [], {}, _win]}, {pick: ["count", "stages.ready.count", "stages.ready.p50", "stages.ready.p85", "stages.work.count", "stages.work.p50", "stages.work.p85", "stages.pr.count", "stages.pr.p50", "stages.pr.p85", "toMerge.count", "toMerge.p50", "toMerge.p85"], expect: [4, 2, 0, 3600000, 3, 3600000, 10800000, 4, 3600000, 7200000, 4, 7200000, 14400000], why: "Ready: 33 an hour, 34 a 0 (n 2). Work: 33 and 34 an hour, 32 three. PR: 2 h, 1 h, 2 h, 30 min. Ready to merge: 2, 4, 4 and 1.5 h from the first known instant. Before: Ready n 4, p50 0 (two zeros that never waited)"},
		{call: "devflow.bottlenecks", args: [_enter.issue, [], [], {}, _win]}, {get: "rows"}, {call: "queue.bottleneckRow", args: ["$", "issue", "ready"], expect: {items: 2, ms: 3600000, p50: 0}, why: "two issues entered Ready, one for an hour and one for no time: the zero counts, the two that never entered do not"},
		{call: "devflow.bottlenecks", args: [_enter.issue, [], [], {}, _win]}, {get: "rows"}, {call: "queue.bottleneckRow", args: ["$", "issue", "implementing"], expect: {items: 3, ms: 18000000, p50: 3600000}, why: "32, 33 and 34 entered Implementing: 3, 1 and 1 h"},
		{call: "queue.leadStagesReversed", args: [_enter.issue, [], [], {}, _win]}, {pick: ["stages.ready.count", "stages.work.count", "stages.pr.count"], expect: [2, 3, 4], why: "the order the events were read in does not matter"},
	]}
	"lead: with the pull requests or the releases not read, the gap, the run and the waiting count are null, not 0: the schema allows it, the terminal and the page say which source was not read, and an old snapshot with no `open` is not taken for one": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {pick: ["lead.stages.gap", "lead.stages.run", "bottlenecks.open", "lead.stages.ready.count"], expect: [null, null, null, 2], why: "before: zeros (gap and run) and bottlenecks.open 0. PRONTO-3 was made in Implementing, so Ready has 2 samples"},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.textMatching", args: ["$", "^  (gap|run):"], expect: ["  gap: n/a (pull requests not read)", "  run: n/a (pull requests not read)"]},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.flowHtmlChecks", args: ["$", {}, ["<td>gap (release gap, wait)</td><td>n/a (pull requests not read)</td>", "<td>run (release run, work)</td><td>n/a (pull requests not read)</td>", "Time waiting for a release is not known: the pull requests were not read."]], expect: {missing: [], script: false}},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.flowHtmlHas", args: ["$", {}, [], ["0 waiting", "Time not yet released is not counted", "0.0% of lead", "NaN", "undefined", "null"]], expect: {missing: [], present: []}},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {pick: ["lead.stages.gap", "lead.stages.run", "bottlenecks.open", "lead.stages.pr.count"], expect: [null, null, null, 3]},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.textMatching", args: ["$", "^  (gap|run):"], expect: ["  gap: n/a (releases not read)", "  run: n/a (releases not read)"]},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.flowHtmlChecks", args: ["$", {}, ["<td>gap (release gap, wait)</td><td>n/a (releases not read)</td>", "Time waiting for a release is not known: the releases were not read."]], expect: {missing: [], script: false}},
		{call: "queue.snapshotRuns", args: [_reads]}, {pick: ["lead.stages.gap.open", "bottlenecks.open"], expect: [0, 0], why: "both read: numbers, and `open` is written even at 0"},
		{call: "queue.textMatching", args: [_snapOld, "^  (gap|run):"], expect: ["  gap: p50 n/a p85 n/a, 0.0% of lead", "  run: p50 n/a p85 n/a, 0.0% of lead"], why: "a snapshot saved before this change has no `open` anywhere: its zeros print as they did"},
		{call: "queue.flowHtmlHas", args: [_snapOld, {}, ["Time not yet released is not counted"], ["is not known"]], expect: {missing: [], present: []}},
	]}
	"lead: the app's release log counts at the window's end, not after it: an event exactly at `to` is a log (the issue waits), an event after `to` is not (the issue has no run to wait for)": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_m.issue, _m.pr, _mLogAt["2026-11-30T20:00:00Z"], _m.links, _mTo20]}, {pick: ["0.status", "0.stages.gap"], expect: ["notReleased", 21600000], why: "the log starts at 20:00 = to: waiting, gap 14:00 to 20:00 is 6 h"},
		{call: "devflow.leadRows", args: [_m.issue, _m.pr, _mLogAt["2026-11-30T21:00:00Z"], _m.links, _mTo20]}, {pick: ["0.status", "0.stages.gap"], expect: ["noRun", 0], why: "the log starts at 21:00, after the previous window's end: nothing to wait for then"},
		{call: "devflow.leadRows", args: [_m.issue, _m.pr, _mLogAt["2026-11-30T08:00:00Z"], _m.links, _mTo20]}, {pick: ["0.status"], expect: ["notReleased"], why: "a log before `to`: waiting"},
	]}
	"lead: what the board had at the window's end ends the wait: Live at exactly `to` or Done before it, the issue waits for nothing": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [[for e in _m.issue {e}, #IE & {id: "PRONTO-51", at: "2026-11-30T20:00:00Z", from: "merged", to: "live", facts: {lane: "engineer"}}], _m.pr, _mLogAt["2026-11-30T08:00:00Z"], _m.links, _mTo20]}, {pick: ["0.status", "0.stages.gap"], expect: ["noRun", 0], why: "Live at 20:00 = to: the board has it Live at `to`"},
		{call: "devflow.leadRows", args: [[for e in _m.issue {e}, #IE & {id: "PRONTO-51", at: "2026-11-30T15:00:00Z", from: "merged", to: "done", facts: {lane: "engineer"}}], _m.pr, _mLogAt["2026-11-30T08:00:00Z"], _m.links, _mTo20]}, {pick: ["0.status", "0.stages.gap"], expect: ["noRun", 0], why: "Done at 15:00 ends the wait as Live does"},
		{call: "devflow.leadRows", args: [[for e in _m.issue {e}, #IE & {id: "PRONTO-51", at: "2026-11-30T20:00:01Z", from: "merged", to: "live", facts: {lane: "engineer"}}], _m.pr, _mLogAt["2026-11-30T08:00:00Z"], _m.links, _mTo20]}, {pick: ["0.status"], expect: ["notReleased"], why: "Live a second after `to`: still waiting at `to`"},
	]}
	"lead: of several apps the first logged one by name gives the gap's states, and an app with no log is passed over": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_m.issue, _m.pr, [
			#RE & {id: "aprende", at: "2026-11-30T08:00:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
			#RE & {id: "brawl-chess", at: "2026-11-30T08:00:00Z", from: null, to: "fetching", src: {kind: "start"}},
		], {"bsoneca/pronto#51": {keys: ["PRONTO-51"], apps: ["brawl-chess", "aprende"]}}, _mTo20]}, {pick: ["0.status", "0.gapStates"], expect: ["notReleased", {"waiting-gap": {ms: 21600000, unk: 0}}], why: "aprende is first by name: its 6 h of waiting-gap, not brawl-chess's fetching"},
		{call: "devflow.leadRows", args: [_m.issue, _m.pr, _mLogAt["2026-11-30T08:00:00Z"], {"bsoneca/pronto#51": {keys: ["PRONTO-51"], apps: ["aprende", "brawl-chess"]}}, _mTo20]}, {pick: ["0.status", "0.gapStates"], expect: ["notReleased", {"waiting-gap": {ms: 21600000, unk: 0}}], why: "aprende has no log: brawl-chess, the only one logged, gives the states"},
	]}
	"lead: a run that ends exactly at the window's end released the issue": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_m.issue, _m.pr, [
			#RE & {id: "brawl-chess", at: "2026-11-30T08:00:00Z", from: null, to: "waiting-gap", src: {kind: "deadline", ref: "gapMin 120"}},
			#RE & {id: "brawl-chess", at: "2026-11-30T19:00:00Z", from: "waiting-gap", to: "fetching", src: {kind: "start"}},
			#RE & {id: "brawl-chess", at: "2026-11-30T20:00:00Z", from: "fetching", to: "waiting-gap", facts: {outcome: "released", cause: "", steps: {prepare: 10, release: 100}, runSec: 3600}, src: {kind: "end", ref: "released"}},
		], _m.links, _mTo20]}, {pick: ["0.status", "0.stages.gap", "0.stages.run"], expect: ["released", 18000000, 3600000], why: "the run 19:00 to 20:00 ends at `to`: gap 14:00 to 19:00 is 5 h, run 1 h"},
	]}
	"bottlenecks: `open` counts the issues still waiting, not those with no run to wait for": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [[for e in _m.issue {e}, for e in _m.issue2 {e}], [for e in _m.pr {e}, for e in _m.pr2 {e}], _mLogAt["2026-11-30T08:00:00Z"], {for k, v in _m.links {"\(k)": v}, for k, v in _m.links2 {"\(k)": v}}, _mTo20]}, {map: {get: "status"}, expect: ["notReleased", "noRun"], why: "brawl-chess has a log, aprende has none"},
		{call: "devflow.bottlenecks", args: [[for e in _m.issue {e}, for e in _m.issue2 {e}], [for e in _m.pr {e}, for e in _m.pr2 {e}], _mLogAt["2026-11-30T08:00:00Z"], {for k, v in _m.links {"\(k)": v}, for k, v in _m.links2 {"\(k)": v}}, _mTo20]}, {get: "open", expect: 1},
	]}
}

// --- PRONTO-3133, third pass: the rules of "entered" held case by case, and the release machine's share is n/a when it was not read. ---

// A fix-first issue made in Implementing never entered Ready, so its Ready wait is no sample of the fix-first figure: of A (Ready 3600000 ms) and B (no Ready), the fix-first Ready has 1 sample.
_ffRows: [
	{key: "A", tReady: 0, tImpl: 3600000, tPr: 3600000, tMerge: 7200000, tStart: null, tEnd: null, stages: {ready: 3600000, work: 0, pr: 3600000, gap: 0, run: 0}},
	{key: "B", tReady: 0, tImpl: 0, tPr: 0, tMerge: 7200000, tStart: null, tEnd: null, stages: {ready: 0, work: 0, pr: 7200000, gap: 0, run: 0}},
]
// PRONTO-35 was made straight in Merged: no Ready, no Implementing, no Review, no pull request. PRONTO-36: Ready 09:00, Implementing 10:00, back to Ready 11:00, Review 12:00, merged 13:00 (the Implementing entry is before its last Ready).
_entMerged: issue: [#IE & {id: "PRONTO-35", at: "2026-11-30T10:00:00Z", from: null, to: "merged", facts: {lane: "engineer"}}]
_entBack: issue: [
	#IE & {id: "PRONTO-36", at: "2026-11-30T09:00:00Z", from: "backlog", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-36", at: "2026-11-30T10:00:00Z", from: "ready", to: "implementing", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-36", at: "2026-11-30T11:00:00Z", from: "implementing", to: "ready", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-36", at: "2026-11-30T12:00:00Z", from: "ready", to: "review", facts: {lane: "engineer"}},
	#IE & {id: "PRONTO-36", at: "2026-11-30T13:00:00Z", from: "review", to: "merged", facts: {lane: "engineer"}},
]

cases: {
	"lead: the fix-first Ready wait is a sample only for a fix-first issue that entered Ready": {suite: "devflow", steps: [
		{call: "devflow.leadFigures", args: [{keys: ["A", "B"], ships: [], entered: {ready: ["A"], work: ["A"], pr: ["A", "B"]}}, _ffRows, _ffRows, 7200000, {fixKeys: ["A", "B"]}]}, {pick: ["figs.fixFirstReady.count", "figs.fixFirstReady.p50", "figs.ready.count"], expect: [1, 3600000, 1], why: "B was made in Implementing: no Ready, so no sample (and no zero)"},
	]}
	"lead: an issue made straight in Merged entered no stage: it is no sample of Ready, work or the PR stage, only of Ready to merge": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_entMerged.issue, [], [], {}, _win]}, {pick: ["0.entered"], expect: [{ready: false, work: false, pr: false}]},
		{call: "devflow.leadStages", args: [_entMerged.issue, [], [], {}, _win]}, {pick: ["count", "stages.ready.count", "stages.work.count", "stages.pr.count", "toMerge.count"], expect: [1, 0, 0, 0, 1]},
	]}
	"lead: work counts the Implementing entry at or after the last Ready: an issue sent back to Ready and not implemented again did no work, and its Ready is the wait since the last entry": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_entBack.issue, [], [], {}, _win]}, {pick: ["0.entered", "0.stages.ready", "0.stages.work", "0.stages.pr"], expect: [{ready: true, work: false, pr: true}, 3600000, 0, 3600000], why: "Ready 11:00 to Review 12:00 is an hour of Ready; the Implementing of 10:00 is before it"},
		{call: "devflow.leadStages", args: [_entBack.issue, [], [], {}, _win]}, {pick: ["stages.ready.count", "stages.work.count", "stages.pr.count"], expect: [1, 0, 1]},
	]}
	"lead: the release machine's share of the bottlenecks is n/a (null), not 0.0%, when the releases or the pull requests were not read; an old snapshot keeps its number": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {pick: ["bottlenecks.byMachine.release", "bottlenecks.byMachine.issue"]}, {call: "queue.isNullThenNumber", args: ["$"], expect: true},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.flowHtmlChecks", args: ["$", {}, ["release n/a. Whether a row"]], expect: {missing: [], script: false}},
		{call: "queue.snapshotRuns", args: [_reads & _failedPr]}, {call: "queue.flowHtmlHas", args: ["$", {}, [], ["release 0.0%", "NaN", "undefined", "null"]], expect: {missing: [], present: []}},
		{call: "queue.snapshotRuns", args: [_reads & {releaseRead: false, releaseEvents: [], unavailable: ["release-cron: cannot read x"]}]}, {call: "queue.flowHtmlChecks", args: ["$", {}, ["release n/a. Whether a row"]], expect: {missing: [], script: false}},
		{call: "queue.snapshotRuns", args: [_reads]}, {get: "bottlenecks.byMachine.release"}, {call: "queue.isNumber", args: ["$"], expect: true, why: "both read: a share"},
		{call: "queue.flowHtmlHas", args: [_snapOld, {}, ["release 0.0%"], ["n/a. Whether"]], expect: {missing: [], present: []}, why: "a snapshot saved before this change has its 0 and prints it"},
	]}
}
