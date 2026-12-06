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
	count: 1, released: 1, notReleased: 0, noRelease: 0, unlinked: 0, unread: 0, followUps: 0
	// 10:00 to the merge at 18:00, and to the run's end at 21:00.
	toMerge: {p50: 28800000, p85: 28800000, count: 1}
	toRelease: {p50: 39600000, p85: 39600000, count: 1}
	// Two hours, two, four, one and two: eleven in all.
	stages: {
		ready: {p50: 7200000, p85: 7200000, count: 1, share: 0.182, unknownShare: 0}
		work: {p50: 7200000, p85: 7200000, count: 1, share: 0.182, unknownShare: 0}
		pr: {p50: 14400000, p85: 14400000, count: 1, share: 0.363, unknownShare: 0}
		gap: {p50: 3600000, p85: 3600000, count: 1, share: 0.091, unknownShare: 0}
		run: {p50: 7200000, p85: 7200000, count: 1, share: 0.182, unknownShare: 0}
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

_verdict: "flow 7d: Ready→release p50 0.5d (1 of 1 released) · largest stage: pr 36% · vs last 7d: Ready→merge too few to compare (1 vs 0, floor 7)"

// What `flow --json` prints: today's flow stats and what the machines add.
_snapBody: {
	at:      "2026-12-05T20:00:00Z"
	summary: "flow 7d: lead p50 2.0d p85 4.0d · lead to merged p50 1.5d p85 1.5d (1 not done) · throughput 0.5/day · efficiency 25% · biggest wait: merged (50%)"
	stateRoles: {Implementing: "implementing", Review: "review", Merged: "merged"}
	machines: {pr: _prWant, release: _relWant, issue: _issueWant}
	previous: {machines: {}, lead: null}
	lead:    _leadWant
	compare: _compareWant
	verdict: _verdict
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
// What `flow` read, as snapshotOf takes it.
_reads: {
	now: "2026-12-05T20:00:00Z", days: 7
	issue: *{stats: _flowData.stats, transitions: _flowData.transitions, waiting: _flowData.waiting, lines: [_snapBody.summary], issueEvents: _ev.issue, open: {engineer: 2}} | null
	stateRoles: {Implementing: "implementing"}
	prEvents: _ev.pr, links: {(_A): {keys: ["PRONTO-1"], apps: ["brawl-chess"]}, (_B): {keys: ["PRONTO-2", "PRONTO-3"], apps: []}}
	prRead: *true | bool, prPartial: *false | bool, releaseEvents: _ev.release, releaseRead: true, dora: null, unavailable: [], notes: ["pronto: 3 of 9 PRs not read"]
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
	"lead: a pull request with no apps/ path is noRelease, an app with no released run by the window's end is notReleased and adds nothing to the gap or the run": {suite: "devflow", steps: [
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: []}}, _win]}, {pick: ["released", "noRelease", "stages.gap.count", "stages.run.count", "stages.gap.share", "stages.pr.p50"], expect: [0, 1, 0, 0, 0, 14400000]},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, {"bsoneca/pronto#11": {keys: ["PRONTO-1"], apps: ["aprende"]}}, _win]}, {pick: ["released", "notReleased", "toRelease.count", "stages.gap.count"], expect: [0, 1, 0, 0]},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, [_lead.release[0], _lead.release[1], _lead.release[2]], _lead.links, _win]}, {pick: ["released", "notReleased"], expect: [0, 1], why: "the only run began before the merge"},
		{call: "devflow.leadStages", args: [_lead.issue, _lead.pr, _lead.release, _lead.links, {from: "2026-11-29T00:00:00Z", to: "2026-11-30T20:00:00Z"}]}, {pick: ["released", "notReleased"], expect: [0, 1], why: "the run ended at 21:00, after this window's end: not released by then"},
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
		]}, {pick: ["0.delta", "0.say", "1.say"], expect: [34560000, "+0.4d", "too few to compare (0 vs 0, floor 7)"], why: "7 and 7 is the floor: a delta of 0.4 days; a machine that was not read has no sample"},
		{call: "devflow.compareWindows", args: [{lead: {toMerge: {p50: 100, count: 7}}}, {lead: {toMerge: {p50: 100, count: 7}}}, 3]}, {pick: ["0.say"], expect: ["0.0h"], why: "the floor is the caller's"},
		{call: "devflow.compareWindows", args: [{machines: {pr: _prWant, release: _relWant}, lead: _leadWant}, {machines: {}, lead: null}], expect: _compareWant},
	]}
	"verdict: one line from the snapshot alone: the lead, the largest stage and the change, partial when a source was missing": {suite: "devflow", steps: [
		{call: "devflow.flowVerdict", args: [_snap], expect: _verdict},
		{call: "devflow.flowVerdict", args: [_flowData & _snapBody & {unavailable: ["x"]}], expect: _verdict + " (partial: 1 source unavailable)"},
		{call: "devflow.flowVerdict", args: [_flowData & _snapBody & {unavailable: ["x", "y"]}], expect: _verdict + " (partial: 2 sources unavailable)"},
		{call: "devflow.flowVerdict", args: [{window: 7, lead: {count: 4, released: 0, toMerge: {p50: 172800000}, stages: {ready: {share: 0.5}, work: {share: 0.5}}}, compare: [{name: "readyToMerge", say: "+0.4d"}], unavailable: []}], expect: "flow 7d: Ready→merge p50 2.0d (4) · largest stage: ready 50% · vs last 7d: Ready→merge +0.4d", why: "none released: the lead is to merge; a tie in stages keeps the first"},
		{call: "devflow.flowVerdict", args: [{window: 3, lead: null, compare: [], unavailable: []}], expect: "flow 3d: nothing reached Merged, Live or Done"},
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
		]], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlChecks", args: [_flowData, {now: "2026-12-05T20:00:00Z"}, ["Lead time from Ready", "No issue reached Merged, Live or Done in the window.", "Pull requests", "Releases"]], expect: {missing: [], script: false}, why: "a snapshot from before change 3 still renders"},
		{call: "queue.flowHtmlChecks", args: [_flowData & {at: "2026-12-05T20:00:00Z", unavailable: ["gh pr list x/y: no network"], machines: {release: _relWant}}, {}, ["Partial: 1 source could not be read", "gh pr list x/y: no network", "Pull requests could not be read."]], expect: {missing: [], script: false}, why: "a machine that could not be read is named, not shown as empty"},
	]}
	"page: every untrusted string is escaped: an unavailable line, a DORA app, a state, a cause, a step, a lane, a metric and a stage name (FLOW-11)": {suite: "devflow", steps: [
		{call: "queue.flowHtmlHas", args: [_evil, {}, ["&lt;b onmouseover=x&gt;", "&lt;i&gt;", "&lt;u&gt;", "&lt;s&gt;", "&lt;q&gt;", "&lt;l&gt;", "&lt;c&gt;", "&lt;d&gt;", "&lt;pp&gt;"], ["<b ", "<i>", "<u>", "<s>", "<q>", "<l>", "<c>", "<d>", "<pp>"]], expect: {missing: [], present: []}},
		{call: "queue.flowHtmlChecks", args: [_evil, {}, []], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlHas", args: [_flowData & {at: "2026-12-05T20:00:00Z", lead: {count: 1, released: 0, notReleased: 0, noRelease: 0, unlinked: 0, unread: 0, followUps: 0, toMerge: {p50: "boom", p85: null, count: "<z>"}, stages: {ready: {share: "<y>"}}, prStates: {}}}, {}, ["n/a"], ["boom", "<z>", "<y>"]], expect: {missing: [], present: []}, why: "a number that is none is n/a, never printed as it came"},
	]}
	"schema: the snapshot, and each shape of it, refuse a title, a person, a note, a state or an app the machines do not have, and a share over 1": {suite: "devflow", steps: [
		{value: _refusals, holds: {snapOk: true, snapTitle: true, prAuthor: true, doraNotes: true, doraBadApp: true, stateTitle: true, shareOver1: true, unknownState: true, laneAuthor: true}},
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
			{lead: {unread: 1, toMerge: {p50: 3600000, count: 9}}, machines: {}},
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {}},
		]}, {pick: ["0.say"], expect: ["partial data: not compared"], why: "an issue whose linked pull requests were not read: its lead is a guess"},
		{call: "devflow.compareWindows", args: [
			{lead: {toMerge: {p50: 3599000, count: 9}}, machines: {pr: {red: {share: 0.1996}, count: 9}}},
			{lead: {toMerge: {p50: 3600000, count: 9}}, machines: {pr: {red: {share: 0.2}, count: 9}}},
		]}, {pick: ["0.say", "2.say", "2.delta"], expect: ["0.0h", "0 pts", 0], why: "no -0.0h and no -0 pts"},
	]}
	"snapshot: snapshotOf on fixed reads holds #FlowSnapshot, carries the notes apart from unavailable, and marks the pull requests partial only when the read said so": {suite: "devflow", steps: [
		{call: "queue.snapshotRuns", args: [_reads]}, {pick: ["notes", "unavailable", "machines.pr.partial", "previous.machines.pr.partial"], expect: [["pronto: 3 of 9 PRs not read"], [], false, false]},
		{call: "queue.snapshotRuns", args: [_reads]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & {prPartial: true}]}, {pick: ["machines.pr.partial", "previous.machines.pr.partial", "compare.0.say", "compare.3.say"], expect: [true, true, "partial data: not compared", "too few to compare (3 vs 0, floor 7)"]},
		{call: "queue.snapshotRuns", args: [_reads & {prPartial: true}]}, {call: "queue.vetSnapshot", args: ["$"], expect: {ok: true, err: ""}},
		{call: "queue.snapshotRuns", args: [_reads & {prRead: false, prPartial: true}]}, {pick: ["machines.pr", "compare.0.say", "compare.1.say"], expect: [null, "partial data: not compared", "partial data: not compared"], why: "no list, no links: the lead rests on pull requests that were never read"},
		{call: "queue.snapshotRuns", args: [_reads & {prRead: false, links: {}}]}, {pick: ["machines.pr", "compare.0.say", "compare.1.say"], expect: [null, "too few to compare (3 vs 0, floor 7)", "too few to compare (0 vs 0, floor 7)"], why: "no repository configured: nothing was left out, so nothing is partial"},
		{call: "queue.snapshotRuns", args: [_reads & {prRefused: true}]}, {pick: ["machines.pr.partial", "previous.machines.pr.partial", "compare.0.say", "compare.1.say"], expect: [false, true, "too few to compare (3 vs 0, floor 7)", "partial data: not compared"], why: "a refusal makes only the last window's pull request figures partial"},
		{call: "queue.snapshotRuns", args: [_reads & {prRead: false, issue: null}]}, {pick: ["machines.pr", "lead", "summary"], expect: [null, null, "flow 7d: the board could not be read"]},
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
		], _lead.release, {"bsoneca/pronto#15": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}, _win]}, {pick: ["followUps", "released", "unlinked", "stages.pr.count"], expect: [0, 1, 0, 0], why: "at the instant, not after it"},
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
