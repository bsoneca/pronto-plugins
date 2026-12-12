// The what-ifs of change 4b (devflow/whatif.js, pure) on fixed fixtures: the release what-ifs (gap, fixFirst=off: a run's start moved through the loop's own machine), the
// queue's (slots: the Ready queue through flow.js nextReady) and the rounds' (the time of Codex rounds beyond n taken out), and `whatIfOf`, which runs each against today's
// policy first. The oracle comes first in each family: with today's value a simulator returns its input unchanged and `whatIfOf` says `exact`; only then do the cases with a new
// value check what moves, to the minute. Every time below is 2026-12-04 UTC unless it says another day.
package unit

import "list"

import df "github.com/bsoneca/pronto-plugins/devflow"

// A run line of runs.jsonl reduced (events.ts reduceRuns), with why it skipped when it is a skip.
#WL: {
	started!: string
	ended:    *null | string
	outcome!: "released" | "failed" | "skipped" | "dry" | "bisect" | "stopped"
	cause:    *"" | string
	steps: *[["prepare", 10], ["release", 100]] | [...[string, int]]
	gapMin: *null | int
	commit: *null | string
	record: *false | bool
	paused: *false | bool
	skip:   *null | "paused" | "lock" | "unchanged" | "other"
}
_wRel: #WL & {outcome: "released", gapMin: 120, record: true}
_wFail: #WL & {outcome: "failed", cause: "rehearsalFailed", gapMin: 120}
_wPaused: #WL & {outcome: "skipped", paused: true, skip: "paused"}
_wNothing: #WL & {outcome: "skipped", skip: "unchanged"}

// One of each kind of start, in the order they happen: l1 the first run; l2 a tick 4 minutes after the gap ended; l3 an early retry after l2's failure; two skips for nothing new, then l4
// a run 64 minutes after the gap ended (held); l5 a run before the gap ended after a release (a CD job's commit); three pauses over the end of the gap, then l6 5 minutes after the pause
// hold ended (a tick); a lock skip while l6 runs; l7 a run that starts while l6 still runs (pinned).
_wl1: _wRel & {started: "2026-12-04T08:00:00.000Z", ended: "2026-12-04T09:00:00.000Z", commit: "11111111"}
_wl2: _wFail & {started: "2026-12-04T11:04:00.000Z", ended: "2026-12-04T12:00:00.000Z", commit: "22222222"}
_wl3: _wRel & {started: "2026-12-04T12:30:00.000Z", ended: "2026-12-04T13:30:00.000Z", commit: "33333333"}
_wsk1: _wNothing & {started: "2026-12-04T15:40:00.000Z", ended: "2026-12-04T15:40:03.000Z"}
_wsk2: _wNothing & {started: "2026-12-04T16:10:00.000Z", ended: "2026-12-04T16:10:03.000Z"}
_wl4: _wRel & {started: "2026-12-04T16:34:00.000Z", ended: "2026-12-04T17:30:00.000Z", commit: "44444444"}
_wl5: _wRel & {started: "2026-12-04T18:00:00.000Z", ended: "2026-12-04T18:45:00.000Z", commit: "55555555"}
_wp1: _wPaused & {started: "2026-12-04T20:20:00.000Z", ended: "2026-12-04T20:20:05.000Z"}
_wp2: _wPaused & {started: "2026-12-04T20:30:00.000Z", ended: "2026-12-04T20:30:05.000Z"}
_wp3: _wPaused & {started: "2026-12-04T20:40:00.000Z", ended: "2026-12-04T20:40:05.000Z"}
_wl6: _wRel & {started: "2026-12-04T21:00:00.000Z", ended: "2026-12-04T21:30:00.000Z", commit: "66666666"}
_wlock: #WL & {started: "2026-12-04T21:15:00.000Z", ended: "2026-12-04T21:15:01.000Z", outcome: "skipped", skip: "lock"}
_wl7: #WL & {started: "2026-12-04T21:20:00.000Z", ended: "2026-12-04T21:50:00.000Z", outcome: "stopped", cause: "signal", commit: "77777777"}
_wLines: [_wl1, _wl2, _wl3, _wsk1, _wsk2, _wl4, _wl5, _wp1, _wp2, _wp3, _wl6, _wlock, _wl7]
_wOpts: {readAt: "2026-12-05T00:00:00.000Z"}
_wKinds: {first: 1, tick: 2, held: 1, early: 1, forced: 1, pinned: 1}

cases: {
	// --- R1: the oracle, before any case with a new value. ---
	"whatif: today's policy is the identity: no policy, today's gap and early retries on all return the lines unchanged, and name each kind of start": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [_wLines, "brawl-chess", {}, _wOpts]},
		{keep: "r"},
		{get: "runs", expect: _wLines},
		{use: "r"},
		{get: "kinds", expect: _wKinds},
		{use: "r"},
		{get: "bounds", expect: {tickLag: 2, lockBound: 0, earlyUnknown: 0, delayedNoLag: 0, pushedOut: 0}},
		{call: "whatif.releaseWhatIf", args: [_wLines, "brawl-chess", {gapMin: 120}, _wOpts]},
		{get: "runs", expect: _wLines, why: "every line has gap 120"},
		{call: "whatif.releaseWhatIf", args: [_wLines, "brawl-chess", {early: true}, _wOpts]},
		{get: "runs", expect: _wLines},
		{call: "whatif.releaseWhatIf", args: [_wLines, "brawl-chess", {}, {readAt: "2026-12-05T00:00:00.000Z", from: "2026-12-04T10:00:00.000Z"}]},
		{get: "runs", expect: _wLines, why: "lines before `from` are kept as they are"},
	]}
	"whatif: the replay of the lines returned at today's policy is the replay of the lines": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [_wLines, "brawl-chess", {}, _wOpts]},
		{keep: "r"},
		{call: "replay.releaseReplay", args: [_wLines, "brawl-chess", {readAt: "2026-12-05T00:00:00Z"}]},
		{keep: "a"},
		{call: "replay.releaseReplay", args: ["$r.runs", "brawl-chess", {readAt: "2026-12-05T00:00:00Z"}]},
		{keep: "b"},
		{call: "queue.sameJson", args: ["$a", "$b"], expect: true},
	]}

	// --- R3: gap=60. A releases 08:00-10:00; B starts 12:04 (4 minutes after the gap ended), C 14:55 (5 minutes after). ---
	"whatif: gap=60 moves a tick run to the new end of the gap plus its lag, with its duration kept, and the run after it with it": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [[
			_wRel & {started: "2026-12-04T08:00:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wRel & {started: "2026-12-04T12:04:00.000Z", ended: "2026-12-04T12:50:00.000Z"},
			_wRel & {started: "2026-12-04T14:55:00.000Z", ended: "2026-12-04T15:30:00.000Z"},
		], "brawl-chess", {gapMin: 60}, _wOpts]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T08:00:00.000Z", "2026-12-04T11:04:00.000Z", "2026-12-04T12:55:00.000Z"]},
		{use: "r"},
		{get: "runs"},
		{map: {get: "ended"}, expect: ["2026-12-04T10:00:00.000Z", "2026-12-04T11:50:00.000Z", "2026-12-04T13:30:00.000Z"]},
		{use: "r"},
		{get: "runs"},
		{map: {get: "gapMin"}, expect: [60, 60, 60], why: "the spaced lines carry the new gap, so the replay's deadline and waiting-gap follow it"},
		{use: "r"},
		{get: "bounds", holds: {tickLag: 2, earlyUnknown: 0, lockBound: 0, pushedOut: 0}},
	]}

	// --- R4: gap=180 with a held run: two skips for nothing new at 12:00 and 12:30, a start at 12:34. ---
	"whatif: a run that waited for something new starts at the new end of the gap when that is later, and stays when it is earlier; the skips of a tick that is no longer due go": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [[
			_wRel & {started: "2026-12-04T08:00:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wNothing & {started: "2026-12-04T12:00:00.000Z", ended: "2026-12-04T12:00:03.000Z"},
			_wNothing & {started: "2026-12-04T12:30:00.000Z", ended: "2026-12-04T12:30:03.000Z"},
			_wRel & {started: "2026-12-04T12:34:00.000Z", ended: "2026-12-04T13:20:00.000Z"},
		], "brawl-chess", {gapMin: 180}, _wOpts]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T08:00:00.000Z", "2026-12-04T13:00:00.000Z"]},
		{use: "r"},
		{get: "kinds", holds: {held: 1, tick: 0}},
		{call: "whatif.releaseWhatIf", args: [[
			_wRel & {started: "2026-12-04T08:00:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wNothing & {started: "2026-12-04T12:00:00.000Z", ended: "2026-12-04T12:00:03.000Z"},
			_wNothing & {started: "2026-12-04T12:30:00.000Z", ended: "2026-12-04T12:30:03.000Z"},
			_wRel & {started: "2026-12-04T12:34:00.000Z", ended: "2026-12-04T13:20:00.000Z"},
		], "brawl-chess", {gapMin: 60}, _wOpts]},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T08:00:00.000Z", "2026-12-04T12:00:00.000Z", "2026-12-04T12:30:00.000Z", "2026-12-04T12:34:00.000Z"], why: "due at 11:00 under 60, so the loop was due at both ticks too, and the run stays"},
	]}

	// --- R5: an early retry at 10:30 after a failure that ended at 10:00. ---
	"whatif: an early retry keeps its time under a shorter or a longer gap, and a shorter gap that would have run it earlier is counted, not guessed": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [[
			_wFail & {started: "2026-12-04T09:00:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wRel & {started: "2026-12-04T10:30:00.000Z", ended: "2026-12-04T11:15:00.000Z"},
		], "brawl-chess", {gapMin: 60}, _wOpts]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T09:00:00.000Z", "2026-12-04T10:30:00.000Z"]},
		{use: "r"},
		{get: "bounds", holds: {earlyUnknown: 0}},
		{call: "whatif.releaseWhatIf", args: [[
			_wFail & {started: "2026-12-04T09:00:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wRel & {started: "2026-12-04T10:30:00.000Z", ended: "2026-12-04T11:15:00.000Z"},
		], "brawl-chess", {gapMin: 20}, _wOpts]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T09:00:00.000Z", "2026-12-04T10:30:00.000Z"]},
		{use: "r"},
		{get: "bounds", holds: {earlyUnknown: 1}},
		{use: "r"},
		{get: "kinds", holds: {early: 1}},
	]}

	// --- R6: fixFirst=off, the release half: the retry waits for the gap. ---
	"whatif: with early retries off the retry waits for the end of the gap, with no tick lag known": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [[
			_wFail & {started: "2026-12-04T09:00:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wRel & {started: "2026-12-04T10:30:00.000Z", ended: "2026-12-04T11:15:00.000Z"},
		], "brawl-chess", {early: false}, _wOpts]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T09:00:00.000Z", "2026-12-04T12:00:00.000Z"]},
		{use: "r"},
		{get: "runs"},
		{map: {get: "ended"}, expect: ["2026-12-04T10:00:00.000Z", "2026-12-04T12:45:00.000Z"], why: "the run takes the 45 minutes it took"},
		{use: "r"},
		{get: "bounds", holds: {delayedNoLag: 1}},
	]}

	// --- R7: the lock. B ends 13:00, and C, a CD job's commit at 13:30 that no gap decides, would start before B ends once B moves to 15:04. ---
	"whatif: a run kept at its time that would start before the one before it ends starts when it ends, and is counted": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [[
			_wRel & {started: "2026-12-04T08:00:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wRel & {started: "2026-12-04T12:04:00.000Z", ended: "2026-12-04T13:00:00.000Z"},
			_wRel & {started: "2026-12-04T13:30:00.000Z", ended: "2026-12-04T14:15:00.000Z"},
		], "brawl-chess", {gapMin: 300}, _wOpts]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T08:00:00.000Z", "2026-12-04T15:04:00.000Z", "2026-12-04T16:00:00.000Z"]},
		{use: "r"},
		{get: "runs"},
		{map: {get: "ended"}, expect: ["2026-12-04T10:00:00.000Z", "2026-12-04T16:00:00.000Z", "2026-12-04T16:45:00.000Z"]},
		{use: "r"},
		{get: "bounds", holds: {lockBound: 1}},
		{use: "r"},
		{get: "kinds", holds: {forced: 1, tick: 1, first: 1}},
	]}

	// --- R8: a gap so long the last two runs would end after now. ---
	"whatif: runs moved past the instant read are dropped and counted": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [[
			_wRel & {started: "2026-12-04T06:00:00.000Z", ended: "2026-12-04T07:00:00.000Z"},
			_wRel & {started: "2026-12-04T09:05:00.000Z", ended: "2026-12-04T10:00:00.000Z"},
			_wRel & {started: "2026-12-04T12:05:00.000Z", ended: "2026-12-04T13:00:00.000Z"},
			_wRel & {started: "2026-12-04T15:05:00.000Z", ended: "2026-12-04T16:00:00.000Z"},
		], "brawl-chess", {gapMin: 600}, {readAt: "2026-12-04T20:00:00.000Z"}]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T06:00:00.000Z", "2026-12-04T17:05:00.000Z"]},
		{use: "r"},
		{get: "bounds", holds: {pushedOut: 2}},
	]}

	// --- R9: the pause. A releases 08:00-09:00 (due 11:00); the loop is paused from before then, its last paused line at 11:10:05, so the hold lasts to 11:25:05 and B starts at 11:30. ---
	"whatif: a due instant inside a pause starts the run when the pause hold ends, through the machine's paused state": {suite: "devflow", steps: [
		{call: "whatif.releaseWhatIf", args: [_wPausedLines, "brawl-chess", {}, _wOpts]},
		{get: "kinds", holds: {tick: 1, first: 1}},
		{call: "whatif.releaseWhatIf", args: [_wPausedLines, "brawl-chess", {gapMin: 135}, _wOpts]},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T08:00:00.000Z", "2026-12-04T10:50:00.000Z", "2026-12-04T11:00:00.000Z", "2026-12-04T11:10:00.000Z", "2026-12-04T11:30:00.000Z"], why: "due at 11:15, inside the hold of the 11:10:05 line, which ends at 11:25:05: B stays at 11:30, not at 11:20"},
		{call: "whatif.releaseWhatIf", args: [_wPausedLines, "brawl-chess", {gapMin: 150}, _wOpts]},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T08:00:00.000Z", "2026-12-04T10:50:00.000Z", "2026-12-04T11:00:00.000Z", "2026-12-04T11:10:00.000Z", "2026-12-04T11:34:55.000Z"], why: "due at 11:30, past the hold: 11:30 plus the tick lag of 4:55"},
		{call: "whatif.releaseWhatIf", args: [_wPausedLines, "brawl-chess", {gapMin: 60}, _wOpts]},
		{get: "runs"},
		{map: {get: "started"}, expect: ["2026-12-04T08:00:00.000Z", "2026-12-04T10:50:00.000Z", "2026-12-04T11:00:00.000Z", "2026-12-04T11:10:00.000Z", "2026-12-04T10:04:55.000Z"], why: "due at 10:00, before the pause began: the run goes then"},
	]}
}

_wPausedLines: [
	_wRel & {started: "2026-12-04T08:00:00.000Z", ended: "2026-12-04T09:00:00.000Z"},
	_wPaused & {started: "2026-12-04T10:50:00.000Z", ended: "2026-12-04T10:50:05.000Z"},
	_wPaused & {started: "2026-12-04T11:00:00.000Z", ended: "2026-12-04T11:00:05.000Z"},
	_wPaused & {started: "2026-12-04T11:10:00.000Z", ended: "2026-12-04T11:10:05.000Z"},
	_wRel & {started: "2026-12-04T11:30:00.000Z", ended: "2026-12-04T12:10:00.000Z"},
]

// --- The queue. Two engineer slots. I0 was in work at `from` (pinned); I1 arrives 08:00 and is claimed at once; I2 arrives 08:30 and waits for I0's slot (09:00); I5 is a P0 filed straight into
// Implementing (pinned); I6 starts out of order while the lane is full (pinned); I4, a fix-first P1 bug arriving 09:10, jumps I3 (09:00) at 12:00, when I1 releases; I3 follows at 13:00. ---
#QF: {
	key!:     string
	sequence: int
	lane:     *"engineer" | "SRE" | "architect"
	bug:      *false | bool
	priority: *"P2" | "P0" | "P1" | "P3" | "none"
	feature:  *false | bool
	filedAt:  *"2026-12-01T00:00:00Z" | string
	fixFirst: *false | bool
}
_qFacts: {
	"ACME-0": #QF & {key: "ACME-0", sequence: 0}
	"ACME-1": #QF & {key: "ACME-1", sequence: 1}
	"ACME-2": #QF & {key: "ACME-2", sequence: 2}
	"ACME-3": #QF & {key: "ACME-3", sequence: 3}
	"ACME-4": #QF & {key: "ACME-4", sequence: 4, bug: true, priority: "P1", fixFirst: true}
	"ACME-5": #QF & {key: "ACME-5", sequence: 5, bug: true, priority: "P0"}
	"ACME-6": #QF & {key: "ACME-6", sequence: 6}
}
_qToday: {slots: {engineer: 2, SRE: 1, architect: 1}, reserved: 0, order: "ready", jump: ["P0", "P1"]}
_qOpts: {from: "2026-12-04T00:00:00Z", readAt: "2026-12-05T00:00:00Z", links: {}}
#QE: #IE & {facts: {lane: "engineer"}}
_qEvents: [
	#QE & {id: "ACME-0", at: "2026-12-03T20:00:00Z", from: null, to: "ready", src: {kind: "create"}},
	#QE & {id: "ACME-0", at: "2026-12-03T22:00:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-0", at: "2026-12-04T09:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-1", at: "2026-12-04T08:00:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-1", at: "2026-12-04T08:05:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-1", at: "2026-12-04T12:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-2", at: "2026-12-04T08:30:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-2", at: "2026-12-04T09:10:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-2", at: "2026-12-04T13:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-3", at: "2026-12-04T09:00:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-3", at: "2026-12-04T13:07:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-3", at: "2026-12-04T16:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-4", at: "2026-12-04T09:10:00Z", from: "refine", to: "ready"},
	#QE & {id: "ACME-4", at: "2026-12-04T12:03:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-4", at: "2026-12-04T15:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-5", at: "2026-12-04T10:00:00Z", from: "backlog", to: "implementing"},
	#QE & {id: "ACME-5", at: "2026-12-04T11:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-6", at: "2026-12-04T10:30:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-6", at: "2026-12-04T10:35:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-6", at: "2026-12-04T11:30:00Z", from: "implementing", to: "review"},
]
// What each issue started at, as the observed starts say.
_qObserved: {
	"ACME-0": {observed: "2026-12-03T22:00:00.000Z", whatif: "2026-12-03T22:00:00.000Z"}
	"ACME-1": {observed: "2026-12-04T08:05:00.000Z", whatif: "2026-12-04T08:05:00.000Z"}
	"ACME-2": {observed: "2026-12-04T09:10:00.000Z", whatif: "2026-12-04T09:10:00.000Z"}
	"ACME-3": {observed: "2026-12-04T13:07:00.000Z", whatif: "2026-12-04T13:07:00.000Z"}
	"ACME-4": {observed: "2026-12-04T12:03:00.000Z", whatif: "2026-12-04T12:03:00.000Z"}
	"ACME-5": {observed: "2026-12-04T10:00:00.000Z", whatif: "2026-12-04T10:00:00.000Z"}
	"ACME-6": {observed: "2026-12-04T10:35:00.000Z", whatif: "2026-12-04T10:35:00.000Z"}
}

cases: {
	// --- Q1: the oracle for the queue. ---
	"whatif: slots at today's value is the identity: the events and every start are returned as they were, with the pinned starts named": {suite: "devflow", steps: [
		{call: "whatif.queueWhatIf", args: [_qEvents, _qFacts, "engineer", {}, _qToday, _qOpts]},
		{keep: "r"},
		{get: "issueEvents", expect: _qEvents},
		{use: "r"},
		{get: "starts", expect: _qObserved},
		{use: "r"},
		{get: "bounds", expect: {pinned: 3, latencyKept: 4, attributesNow: 4, reentry: 0, unread: 0, blocked: 0}},
		{use: "r"},
		{get: "prShift", expect: {}},
		{call: "whatif.queueWhatIf", args: [_qEvents, _qFacts, "engineer", {slots: 2}, _qToday, _qOpts]},
		{get: "issueEvents", expect: _qEvents, why: "today's value, said"},
		{call: "whatif.queueWhatIf", args: [_qEvents, _qFacts, "engineer", {fixFirst: true}, _qToday, _qOpts]},
		{get: "issueEvents", expect: _qEvents},
	]}
	"whatif: the issues the rule holds back at the instant read are the same observed and replayed at today's slots": {suite: "devflow", steps: [
		{call: "whatif.queueWhatIf", args: [_qEvents, _qFacts, "engineer", {}, _qToday, _qOpts]},
		{pick: ["waiting", "observedWaiting"], expect: [0, 0]},
	]}

	// --- Q2: one slot. I1 waits for I0's slot (09:00), then I4 jumps (13:00), then I2 and I3 in turn as each slot is freed. Each keeps the latency it had. ---
	"whatif: slots=1 starts each issue when the rule lets it and a latency later, and holds back the third": {suite: "devflow", steps: [
		{call: "whatif.queueWhatIf", args: [_qEvents, _qFacts, "engineer", {slots: 1}, _qToday, _qOpts]},
		{keep: "r"},
		{get: "starts", holds: {
			"ACME-1": {whatif: "2026-12-04T09:05:00.000Z"} // I0 released at 09:00, 5 minutes
			"ACME-2": {whatif: "2026-12-04T16:10:00.000Z"} // I4 (a jumping bug) took the slot at 13:00 and released it at 16:00; 10 minutes
			"ACME-3": {whatif: "2026-12-04T20:07:00.000Z"} // I2 released at 20:00; 7 minutes
			"ACME-4": {whatif: "2026-12-04T13:03:00.000Z"} // the slot I1 released at 13:00; 3 minutes
		}},
		{use: "r"},
		{get: "bounds", holds: {pinned: 3, latencyKept: 4, blocked: 0}},
	]}

	// --- Q3: seven slots. Everyone who waited starts at arrival plus latency. ---
	"whatif: slots=7 starts an issue that waited on a full lane at its arrival plus the latency it had": {suite: "devflow", steps: [
		{call: "whatif.queueWhatIf", args: [_qEvents, _qFacts, "engineer", {slots: 7}, _qToday, _qOpts]},
		{get: "starts", holds: {
			"ACME-2": {whatif: "2026-12-04T08:40:00.000Z"} // 08:30 and 10 minutes
			"ACME-3": {whatif: "2026-12-04T09:07:00.000Z"} // 09:00 and 7 minutes
			"ACME-4": {whatif: "2026-12-04T09:13:00.000Z"} // 09:10 and 3 minutes
		}},
	]}

	// --- Q5: fixFirst=off, the queue half: the fix-first bug loses its jump, so I3 (09:00) takes I1's slot at 12:00 and I4 follows at 13:00. ---
	"whatif: a fix-first bug that no longer jumps queues in its turn": {suite: "devflow", steps: [
		{call: "whatif.queueWhatIf", args: [_qEvents, _qFacts, "engineer", {fixFirst: false}, _qToday, _qOpts]},
		{get: "starts", holds: {
			"ACME-3": {whatif: "2026-12-04T12:07:00.000Z"} // its own 7 minutes after 12:00
			"ACME-4": {whatif: "2026-12-04T13:03:00.000Z"} // its own 3 minutes after 13:00
		}},
	]}
}

// --- Q6: the pull request moves with its issue. One slot; A runs 08:05-09:00 and merges at 10:00 (its pull request 09:00-10:00); B arrives 08:10, waits for A's slot, starts 09:10 (claimed 09:00, 10 minutes),
// opens its pull request at 10:00 and merges at 11:00. With two slots B is claimed at 08:10 and starts 08:20, 50 minutes earlier. ---
_q6Facts: {"ACME-1": #QF & {key: "ACME-1", sequence: 1}, "ACME-2": #QF & {key: "ACME-2", sequence: 2}}
_q6Today: {slots: {engineer: 1, SRE: 1, architect: 1}, reserved: 0, order: "ready", jump: ["P0", "P1"]}
_q6Events: [
	#QE & {id: "ACME-1", at: "2026-12-04T08:00:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-1", at: "2026-12-04T08:05:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-1", at: "2026-12-04T09:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-1", at: "2026-12-04T10:00:00Z", from: "review", to: "merged"},
	#QE & {id: "ACME-2", at: "2026-12-04T08:10:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-2", at: "2026-12-04T09:10:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-2", at: "2026-12-04T10:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-2", at: "2026-12-04T11:00:00Z", from: "review", to: "merged"},
]
_q6Prs: [
	#PE & {id: "bsoneca/pronto#1", at: "2026-12-04T09:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#1", at: "2026-12-04T10:00:00Z", from: "checking", to: "merged"},
	#PE & {id: "bsoneca/pronto#2", at: "2026-12-04T10:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#2", at: "2026-12-04T11:00:00Z", from: "checking", to: "merged"},
]
_q6Links: {"bsoneca/pronto#1": {keys: ["ACME-1"], apps: []}, "bsoneca/pronto#2": {keys: ["ACME-2"], apps: []}}
_q6Opts: {from: "2026-12-04T00:00:00Z", readAt: "2026-12-05T00:00:00Z", links: _q6Links}
_q6Win: {from: "2026-11-29T00:00:00Z", to: "2026-12-06T00:00:00Z"}

cases: {
	"whatif: a moved issue's pull requests move by the same delta, so work and the pull request stage are kept and only the Ready wait changes": {suite: "devflow", steps: [
		{call: "devflow.leadRows", args: [_q6Events, _q6Prs, [], _q6Links, _q6Win, {cohort: ["ACME-1", "ACME-2"]}]},
		{get: "1.stages", expect: {ready: 3600000, work: 3000000, pr: 3600000, gap: 0, run: 0}, why: "as observed: Ready 08:10-09:10, work 09:10-10:00, PR 10:00-11:00"},
		{call: "whatif.queueWhatIf", args: [_q6Events, _q6Facts, "engineer", {slots: 2}, _q6Today, _q6Opts]},
		{keep: "r"},
		{get: "prShift", expect: {"bsoneca/pronto#2": -3000000}},
		{call: "whatif.shiftEvents", args: [_q6Prs, "$r.prShift"]},
		{keep: "p"},
		{call: "devflow.leadRows", args: ["$r.issueEvents", "$p", [], _q6Links, _q6Win, {cohort: ["ACME-1", "ACME-2"]}]},
		{get: "1.stages", expect: {ready: 600000, work: 3000000, pr: 3600000, gap: 0, run: 0}},
		{call: "whatif.queueWhatIf", args: [_q6Events, _q6Facts, "engineer", {}, _q6Today, _q6Opts]},
		{get: "prShift", expect: {}},
		{call: "whatif.queueWhatIf", args: [_q6Events, _q6Facts, "engineer", {}, _q6Today, _q6Opts]},
		{get: "issueEvents", expect: _q6Events},
	]}
	"whatif: a lane with no slot holds an issue back: its events from its start on are left out and it is counted blocked": {suite: "devflow", steps: [
		{call: "whatif.queueWhatIf", args: [_q6Events, _q6Facts, "engineer", {slots: 0}, _q6Today, _q6Opts]},
		{keep: "r"},
		{get: "bounds", holds: {blocked: 2}},
		{use: "r"},
		{get: "issueEvents"},
		{map: {get: "to"}, expect: ["ready", "ready"], why: "each blocked issue keeps only its entry into Ready"},
	]}
}

// --- D: rounds, on change 3's pull request A (codex-fix rounds 1 and 2, then red once, merged after eight hours) and B (an hour). ---
_dPrs: [
	#PE & {id: "bsoneca/pronto#9", at: "2026-12-01T10:00:00Z", from: null, to: "checking", facts: {round: 0}},
	#PE & {id: "bsoneca/pronto#9", at: "2026-12-01T11:00:00Z", from: "checking", to: "codex-fix", unknown: ["round"]},
	#PE & {id: "bsoneca/pronto#9", at: "2026-12-01T12:00:00Z", from: "codex-fix", to: "checking", unknown: ["round"]},
	#PE & {id: "bsoneca/pronto#9", at: "2026-12-01T13:00:00Z", from: "checking", to: "merged", unknown: ["round"]},
]
// A pull request that touches .github/ stays at round 1 and has 4 reviews: the cap reads the reviews.
_ePrs: [
	#PE & {id: "bsoneca/pronto#10", at: "2026-12-01T10:00:00Z", from: null, to: "checking", facts: {round: 0}},
	#PE & {id: "bsoneca/pronto#10", at: "2026-12-01T11:00:00Z", from: "checking", to: "codex-strict", facts: {round: 1, reviews: 4}},
	#PE & {id: "bsoneca/pronto#10", at: "2026-12-01T12:00:00Z", from: "codex-strict", to: "checking", facts: {round: 1, reviews: 4}},
	#PE & {id: "bsoneca/pronto#10", at: "2026-12-01T13:00:00Z", from: "checking", to: "merged", facts: {round: 1, reviews: 4}},
]
cases: {
	"whatif: rounds=2 cuts a codex-strict stay by its reviews, not its round": {suite: "devflow", steps: [
		{call: "whatif.roundsWhatIf", args: [_ePrs, 2]},
		{get: "cut", expect: {"bsoneca/pronto#10": 7200000}},
	]}
	"whatif: rounds with no cap, or one above every round, is the identity; today's cap is none": {suite: "devflow", steps: [
		{call: "devflow.prMachine", holds: {roundCap: null}},
		{call: "whatif.roundsWhatIf", args: [_ev.pr, null]},
		{get: "prEvents", expect: _ev.pr},
		{call: "whatif.roundsWhatIf", args: [_ev.pr, 5]},
		{keep: "r"},
		{get: "prEvents", expect: _ev.pr},
		{use: "r"},
		{get: "bounds", expect: {unknownRound: 0, recheckCut: 0, untouched: 1}, why: "A has Codex rounds and none above 5"},
	]}
	"whatif: rounds=1 takes out the second round and the recheck after it, and the events after them move earlier by their length": {suite: "devflow", steps: [
		{call: "whatif.roundsWhatIf", args: [[for e in _ev.pr if e.id == _A {e}], 1]},
		{keep: "r"},
		{get: "cut", expect: {"bsoneca/pronto#1": 7200000}, why: "codex-fix 13:00-14:00 and the checking 14:00-15:00"},
		{use: "r"},
		{get: "bounds", expect: {unknownRound: 0, recheckCut: 1, untouched: 0}},
		{use: "r"},
		{get: "prEvents", holds: [
			{id: _A, at: "2026-11-30T10:00:00Z", to: "checking"},
			{id: _A, at: "2026-11-30T11:00:00Z", to: "codex-fix", facts: {round: 1}},
			{id: _A, at: "2026-11-30T12:00:00Z", to: "checking"},
			{id: _A, at: "2026-11-30T13:00:00.000Z", from: "checking", to: "red"},
			{id: _A, at: "2026-11-30T14:00:00.000Z", to: "checking"},
			{id: _A, at: "2026-11-30T15:00:00.000Z", to: "green"},
			{id: _A, at: "2026-11-30T16:00:00.000Z", to: "merged"},
		]},
		{call: "whatif.roundsWhatIf", args: [_ev.pr, 1]},
		{keep: "r"},
		{call: "devflow.machineStats", args: ["$r.prEvents", "pr", _win, {ids: [_A, _B, _C]}]},
		{get: "toMerge", expect: {p50: 3600000, p85: 21600000, count: 2}, why: "A now merges in six hours, B in one"},
	]}
	"whatif: a pull request whose Codex round is unknown is left whole and counted": {suite: "devflow", steps: [
		{call: "whatif.roundsWhatIf", args: [_dPrs, 0]},
		{keep: "r"},
		{get: "prEvents", expect: _dPrs},
		{use: "r"},
		{get: "bounds", holds: {unknownRound: 1}},
	]}
}

// --- W: one issue, one pull request and four runs of brawl-chess. A releases 06:00-07:00; F a failed tick at 09:04; E the early retry at 10:30 (before the gap ends at 12:00), which releases the issue
// (merged at 10:10); G a tick at 13:19. ---
_wFix: {
	now:  "2026-12-06T00:00:00Z"
	days: 7
	runs: "brawl-chess": [
		_wRel & {started: "2026-12-01T06:00:00.000Z", ended: "2026-12-01T07:00:00.000Z", commit: "aaaaaaaa"},
		_wFail & {started: "2026-12-01T09:04:00.000Z", ended: "2026-12-01T10:00:00.000Z", commit: "bbbbbbbb"},
		_wRel & {started: "2026-12-01T10:30:00.000Z", ended: "2026-12-01T11:15:00.000Z", commit: "cccccccc"},
		_wRel & {started: "2026-12-01T13:19:00.000Z", ended: "2026-12-01T14:00:00.000Z", commit: "dddddddd"},
	]
	issueEvents: [
		#QE & {id: "PRONTO-1", at: "2026-12-01T08:00:00Z", from: "backlog", to: "ready"},
		#QE & {id: "PRONTO-1", at: "2026-12-01T08:30:00Z", from: "ready", to: "implementing"},
		#QE & {id: "PRONTO-1", at: "2026-12-01T09:00:00Z", from: "implementing", to: "review"},
		#QE & {id: "PRONTO-1", at: "2026-12-01T10:10:00Z", from: "review", to: "merged"},
	]
	prEvents: [
		#PE & {id: "bsoneca/pronto#1", at: "2026-12-01T09:00:00Z", from: null, to: "checking", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#1", at: "2026-12-01T09:30:00Z", from: "checking", to: "green", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#1", at: "2026-12-01T10:10:00Z", from: "green", to: "merged", facts: {round: 0}},
	]
	links: {"bsoneca/pronto#1": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}
}

cases: {
	// --- R2: the oracle at the top: today's gap says exact, and nothing moves. ---
	"whatif: gap at today's value is exact: the figures of the replayed lines are the observed ones, and no delta": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFix, {param: "gap", value: 120}]},
		{keep: "r"},
		{pick: ["param", "today", "value", "exact", "partial"], expect: ["gap", 120, 120, true, false]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif"]}, expect: [
			["readyToRelease", 11700000, 11700000],
			["gapStage", 1200000, 1200000],
			["released", 1, 1],
			["releaseRun", 2700000, 2700000],
			["waitingGap", 7200000, 7200000],
			["restore", 4500000, 4500000],
		]},
	]}
	"whatif: gap=180 moves the first failed run and with it the early retry (the lock), and the issue is released by that run": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFix, {param: "gap", value: 180}]},
		{keep: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif"]}, expect: [
			["readyToRelease", 11700000, 13500000],
			["gapStage", 1200000, 3000000],
			["released", 1, 1],
			["releaseRun", 2700000, 2700000],
			["waitingGap", 7200000, 10800000],
			["restore", 4500000, 2700000],
		]},
		{use: "r"},
		{get: "bounds", expect: {tickLag: 2, durationsKept: 4, lockBound: 1, startDrift: 3, earlyKept: 1}},
		{use: "r"},
		{get: "drift", expect: {median: 3600000, max: 5400000}, why: "E moves 30 minutes (the lock), F 1h, G 1h30"},
		{use: "r"},
		{get: "exact", expect: true},
	]}
	// --- R6: fixFirst=off. The retry E waits for the gap: it starts at 12:00, 90 minutes later than at 10:30, so the failure's restore time and the issue's Ready to release both grow by exactly 1.5 hours. ---
	"whatif: fixFirst=off makes the retry wait the gap: restore and Ready to release grow by 1.5 hours, with no queue read it is partial": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFix, {param: "fixFirst", value: false}]},
		{keep: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif"]}, expect: [
			["restore", 4500000, 9900000],
			["restoreOpen", 0, 0],
			["readyToRelease", 11700000, 17100000],
			["fixFirstReady", null, null],
		]},
		{use: "r"},
		{get: "bounds", holds: {delayedNoLag: 1, couplingIgnored: 1}},
		{use: "r"},
		{pick: ["exact", "partial", "today", "value"], expect: [true, true, true, false]},
	]}
	"whatif: rounds on a pull request with no Codex round is exact and moves nothing": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFix, {param: "rounds", value: 0}]},
		{keep: "r"},
		{pick: ["exact", "today", "value"], expect: [true, null, 0]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif"]}, expect: [
			["prToMerge", 4200000, 4200000],
			["prStage", 4200000, 4200000],
			["readyToMerge", 7800000, 7800000],
			["readyToRelease", 11700000, 11700000],
		]},
	]}
}

cases: {
	"whatif: a what-if whose replay at today's policy differs from the observed figures is not exact: its values are withheld and the figures that differ are named": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFix & {dropKind: "deadline"}, {param: "gap", value: 60}]},
		{keep: "r"},
		{pick: ["exact", "differs"], expect: [false, ["waitingGap"]]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["whatif", "delta"]}, expect: [[null, null], [null, null], [null, null], [null, null], [null, null], [null, null]]},
		{use: "r"},
		{get: "bounds", expect: {}},
	]}
}

// --- R10 and R11: what `reduceRuns` keeps of why a line skipped, and what `--whatif` accepts. ---
_wRaw: {started: "2026-12-04T10:00:00Z", ended: "2026-12-04T10:00:03Z", outcome: "skipped"}
cases: {
	"whatif: a skipped line's reason is sorted into a fixed name by the words release-cron writes, and the free text is dropped": {suite: "devflow", steps: [
		{call: "queue.reduced", args: [[
			_wRaw & {why: "paused"},
			_wRaw & {why: "run 4242 still going"},
			_wRaw & {why: "nothing under apps/brawl-chess changed since abcdef01, released by a run and serving as 0123456789abcdef"},
			_wRaw & {why: "main abcdef01 is serving as 0123456789abcdef0123456789abcdef01234567"},
			_wRaw & {why: "abcdef01 is behind 12345678, which the last run tried"},
			_wRaw & {why: "/Users/someone/code/x failed"},
			_rawReleased,
		]]},
		{keep: "r"},
		{get: "runs"},
		{map: {get: "skip"}, expect: ["paused", "lock", "unchanged", "unchanged", "unchanged", "other", null]},
		{use: "r"},
		{get: "runs"},
		{map: {get: "paused"}, expect: [true, false, false, false, false, false, false], why: "paused is skip == paused"},
		{call: "queue.jsonHas", args: ["$r", "still going"], expect: false},
		{call: "queue.jsonHas", args: ["$r", "/Users"], expect: false},
	]}
	"whatif: the words of release-cron's skip lines are still in release-cron.ts": {suite: "devflow", steps: [
		{call: "queue.skipWordsInSource", expect: {"still going": true, " is behind ": true, " is serving as ": true, "nothing under ": true, "paused": true}},
	]}
	"whatif: the parameters, lanes and ranges --whatif accepts are the ones stats.cue says": {suite: "devflow", steps: [
		{call: "whatif.whatIfParams", expect: df.whatifParams},
	]}
	"whatif: --whatif parses each parameter on its own, the lane of slots defaulting to engineer, and none as no cap": {suite: "devflow", steps: [
		{call: "whatif.parseWhatIf", args: ["gap=60,slots=SRE:5,rounds=none,fixFirst=off"], expect: {specs: [{param: "gap", value: 60}, {param: "slots", lane: "SRE", value: 5}, {param: "rounds", value: null}, {param: "fixFirst", value: false}]}},
		{call: "whatif.parseWhatIf", args: ["slots=3,rounds=2,fixFirst=on"], expect: {specs: [{param: "slots", lane: "engineer", value: 3}, {param: "rounds", value: 2}, {param: "fixFirst", value: true}]}},
		{call: "whatif.parseWhatIf", args: [" gap=10 , slots = 4 "], expect: {error: "--whatif slots?=?4: not <parameter>=<value> (parameters: fixFirst, gap, slots, rounds)"}, why: "each part is trimmed, not each side of the ="},
		{call: "whatif.parseWhatIf", args: [" gap=10 , slots=4 "], expect: {specs: [{param: "gap", value: 10}, {param: "slots", lane: "engineer", value: 4}]}},
		{call: "whatif.parseWhatIf", args: ["gap=10"], expect: {specs: [{param: "gap", value: 10}]}},
		{call: "whatif.parseWhatIf", args: ["gap=1440"], expect: {specs: [{param: "gap", value: 1440}]}},
	]}
	"whatif: --whatif refuses a value out of range, an unknown lane or parameter, a parameter twice and none, naming the flag and never more of the text than letters and digits": {suite: "devflow", steps: [
		for t in [
			["gap=5", "^--whatif gap=5: a whole number of minutes, 10 to 1440$"],
			["gap=1441", "^--whatif gap=1441: "],
			["gap=1.5", "^--whatif gap=1\\.5: "],
			["gap=-1", "^--whatif gap=-1: "],
			["slots=x:3", "^--whatif slots=x:3: the lane is engineer, SRE, architect, factory$"],
			["slots=engineer:51", "^--whatif slots=engineer:51: "],
			["rounds=21", "^--whatif rounds=21: "],
			["rounds=many", "^--whatif rounds=many: "],
			["fixFirst=maybe", "^--whatif fixFirst=maybe: off, or on"],
			["budget=3", "^--whatif budget: not a parameter"],
			["gap=60,gap=90", "^--whatif gap is given twice"],
			["gap", "^--whatif gap: not <parameter>=<value>"],
			["", "^--whatif needs a value"],
			["true", "^--whatif needs a value"],
			["gap=<script>alert(1)</script>", "^--whatif gap=\\?script\\?alert\\?1\\?\\?\\?script\\?: "],
		] for step in [{call: "whatif.parseWhatIf", args: [t[0]]}, {get: "error", matches: t[1]}] {step},
	]}
}

// --- The reads the slots what-if needs. ---
cases: {
	"whatif: the queue facts keep an issue's number, lane, bug label, priority as P0..P3, feature label, filing time and whether it is a fix-first issue, and no title": {suite: "devflow", steps: [
		{call: "queue.queueFactsRuns", args: [{issues: [
			{seq: 1, name: "fix-first: brawl-chess release abc12345 failed at rehearse", state: "Ready", module: "aprende", priority: "high", bug: true, created: "2026-11-10T10:00:00Z"},
			{seq: 2, name: "a secret title", state: "Ready", module: "aprende", priority: "none", feature: true, created: "2026-11-11T10:00:00Z"},
		]}]},
		{keep: "f"},
		{get: "ACME-1", expect: {key: "ACME-1", sequence: 1, lane: "engineer", bug: true, priority: "P1", feature: false, filedAt: "2026-11-10T10:00:00Z", umbrella: 1, fixFirst: true}},
		{use: "f"},
		{get: "ACME-2", expect: {key: "ACME-2", sequence: 2, lane: "engineer", bug: false, priority: "none", feature: true, filedAt: "2026-11-11T10:00:00Z", umbrella: 2, fixFirst: false}},
		{call: "queue.jsonHas", args: ["$f", "secret"], expect: false},
		{call: "queue.jsonHas", args: ["$f", "brawl-chess"], expect: false},
	]}
	"whatif: issueEvents with full keeps every event of the issues it reads, not only those in the window": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [_issueBoard, 3, 1, {full: true}]},
		{get: "0.events", expect: [
			["ACME-2", null, "backlog", "create", "engineer"],
			["ACME-3", null, "backlog", "create", "engineer"],
			["ACME-2", "backlog", "ready", "move", "engineer"],
			["ACME-2", "ready", "implementing", "move", "engineer"],
			["ACME-3", "backlog", "ready", "move", "engineer"],
		]},
		{call: "queue.issueEventRuns", args: [_issueBoard, 3, 1]},
		{get: "0.events", expect: _boardEvents, why: "without it, as before"},
	]}
}

// --- S: the shapes, the page, the terminal and the verb. ---
_wiWant: df.#WhatIf & {
	param: "gap", today: 120, value: 60, exact: true, partial: false
	figures: [
		{name: "readyToRelease", observed: 11700000, whatif: 10000000, n: [9, 9], delta: -1700000, say: "p50 3.3h → 2.8h (-0.5h, n 9)"},
		{name: "released", observed: 9, whatif: 10, n: [9, 10], delta: 1, say: "9 → 10"},
	]
	bounds: {tickLag: 3, heldAnchor: 1, runsPushedOut: 2}
	poll: 10
}
_wiNot: df.#WhatIf & {
	param: "slots", lane: "engineer", today: 6, value: 7, exact: false, differs: ["waitingAt"], partial: true, missing: ["queue"]
	figures: [{name: "waitingAt", observed: 2, whatif: null, n: [2, 0], delta: null, say: "not exact: values withheld"}]
	bounds: {}
}
_wiRefusals: {
	ok: (_wiWant & {}).param == "gap"
	title: ((df.#WhatIf & _wiWant & {title: "a title"}).param == _|_) & true
	guess: ((df.#WhatIf & _wiWant & {bounds: {guess: 1}}).param == _|_) & true
	param: ((df.#WhatIf & _wiWant & {param: "budget"}).param == _|_) & true
	figure: ((df.#WhatIf & _wiWant & {figures: [{name: "mood", observed: 1, whatif: 1, n: [1, 1], delta: 0, say: "x"}]}).param == _|_) & true
	lane: ((df.#WhatIf & _wiWant & {lane: "boss"}).param == _|_) & true
	snap: ((df.#FlowSnapshot & _snap & {whatif: [_wiWant, _wiNot]}).window == 7) & true
	snapNone: (df.#FlowSnapshot & _snap & {}).window == 7
	restoreOk: (df.#ReleaseStats & _relWant).restore.open == 1
}
_wiSnap: _snap & {whatif: [_wiWant, _wiNot]}

cases: {
	"whatif: a what-if is a closed shape of ids, counts and figures: a title, a guessed assumption, a parameter or a figure the flow does not name is refused, and the snapshot holds it": {suite: "devflow", steps: [
		{value: _wiRefusals, holds: {ok: true, title: true, guess: true, param: true, figure: true, lane: true, snap: true, snapNone: true, restoreOk: true}},
	]}
	"whatif: the page shows each what-if with its badge, its figures and its assumptions, and withholds the values of one that is not exact": {suite: "devflow", steps: [
		{call: "queue.flowHtmlChecks", args: [_wiSnap, {}, [
			"What if", "what if gap=60 (today 120)", "replays today: yes: today's policy replayed gives the observed figures", "Ready to release", "p50 3.3h → 2.8h (-0.5h, n 9)",
			"3 runs keep the lag they had after the gap ended", "2 runs moved past now and are left out",
			"what if slots=engineer:7 (today 6)", "replays today: no, values withheld (held back in Ready) · partial data", "withheld",
		]], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlChecks", args: [_snap, {}, ["What if"]], holds: {missing: ["What if"]}, why: "a snapshot with no what-if has no section"},
		{call: "queue.flowHtmlChecks", args: [_evil & {whatif: [{param: "<p>", value: "<v>", today: "<t>", exact: false, differs: ["<d>"], figures: [{name: "<f>", observed: 1, whatif: 2, n: [1, 1], delta: 1, say: "<s>"}], bounds: {"<b>": 5, tickLag: 1}, partial: true, missing: ["<m>"]}]}, {}, ["(&lt;m&gt; not read)", "what if &lt;p&gt;=&lt;v&gt; (today &lt;t&gt;)", "replays today: no, values withheld (&lt;d&gt;)", "&lt;f&gt;"]], expect: {missing: [], script: false}, why: "every string is escaped, an assumption id the flow does not name is dropped"},
	]}
	"whatif: the terminal prints the what-ifs after the comparison, one line of figures and one of assumptions, and the withheld ones say so": {suite: "devflow", steps: [
		{call: "queue.textLines", args: [_wiSnap]},
		{call: "queue.linesFrom", args: ["$", "what if gap=60 (today 120; replays today: yes):", 3], expect: [
			"what if gap=60 (today 120; replays today: yes):",
			"  Ready to release p50 3.3h → 2.8h (-0.5h, n 9); released, of the window's issues 9 → 10",
			"  assumed: 3 runs keep the lag they had after the gap ended (each start is right to one poll, 10 minutes); 1 run that waited for something new, or for a late machine, keeps its time unless the new gap ends later; 2 runs moved past now and are left out",
		]},
		{call: "queue.textLines", args: [_wiSnap]},
		{call: "queue.linesFrom", args: ["$", "what if slots=engineer:7 (today 6; replays today: no, differs in waitingAt) partial data (queue not read):", 2], expect: ["what if slots=engineer:7 (today 6; replays today: no, differs in waitingAt) partial data (queue not read):", "  values withheld: today's policy replayed does not give the observed figures"]},
	]}
	"whatif: --whatif is a usage error before anything is read, and goes with no --from": {suite: "devflow", steps: [
		{call: "queue.boardCli", args: [["flow", ".", "--whatif", "gap=5"]], holds: {code: 2, stdout: ""}},
		{get: "stderr", matches: "^flow: --whatif gap=5: a whole number of minutes, 10 to 1440\n$"},
		{call: "queue.boardCli", args: [["flow", ".", "--whatif", "slots=x:3"]], holds: {code: 2}},
		{call: "queue.boardCli", args: [["flow", ".", "--whatif"]], holds: {code: 2}},
		{get: "stderr", matches: "^flow: --whatif needs a value"},
		{call: "queue.flowFromSnapshot", args: [_snap, ["--whatif", "gap=60"]], holds: {code: 2, page: null}},
		{get: "stderr", matches: "^flow: --whatif replays events; a saved snapshot holds none"},
	]}
	"whatif: a snapshot saved with what-ifs renders them offline with no read, the same page the verb wrote, and its verdict is the one it holds": {suite: "devflow", steps: [
		{call: "queue.flowFromSnapshot", args: [_wiSnap, []], holds: {code: 0}},
		{get: "page"},
		{call: "queue.verdictOfPage", args: ["$"], expect: _verdict},
		{call: "queue.flowFromSnapshot", args: [_wiSnap, []]},
		{get: "page", matches: "what if gap=60 \\(today 120\\)"},
	]}
}

cases: {
	"whatif: a gap what-if with the board unread still gives the release figures, the lead's being n/a": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [{now: _wFix.now, days: 7, runs: _wFix.runs}, {param: "gap", value: 180}]},
		{keep: "r"},
		{pick: ["exact", "partial", "missing"], expect: [true, true, ["board"]], why: "the lead's figures are null for want of the board, and that is said, as for fixFirst without the queue"},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif"]}, expect: [["readyToRelease", null, null], ["gapStage", null, null], ["released", null, null], ["releaseRun", 2700000, 2700000], ["waitingGap", 7200000, 10800000], ["restore", 4500000, 2700000]]},
	]}
	"whatif: a what-if that cannot be made is named, one that is not exact is named too, and each is against today's alone": {suite: "devflow", steps: [
		{call: "queue.whatIfsFrom", args: [_wFix & {dropKind: "deadline"}, [{param: "gap", value: 60}, {param: "slots", lane: "engineer", value: 3}, {param: "rounds", value: null}]]},
		{keep: "r"},
		{get: "whatif"},
		{map: {pick: ["param", "exact"]}, expect: [["gap", false], ["rounds", true]]},
		{use: "r"},
		{get: "unavailable", expect: [
			"what if gap=60: does not replay today's policy: it differs from the observed in waitingGap: values withheld",
			"what if slots=engineer:3: the issue queue was not read: the board could not be read for every issue",
		]},
		{call: "queue.whatIfsFrom", args: [{now: _wFix.now, days: 7}, [{param: "gap", value: 60}]]},
		{get: "unavailable", expect: ["what if gap=60: no release lines were read (release-cron's runs.jsonl)"]},
	]}
}

// --- S4: determinism. The slots what-if on change 3's case of two issues and a lane of one slot, as a fixture of reads. ---
_wQFix: {
	now:         "2026-12-06T00:00:00Z", days: 7
	// A release line that was read and released none of these issues.
	runs: "brawl-chess": [_wRel & {started: "2026-11-01T06:00:00.000Z", ended: "2026-11-01T07:00:00.000Z", commit: "a0000000"}]
	issueEvents: _q6Events, prEvents:          _q6Prs, links: _q6Links
	queue: {facts: _q6Facts, events: _q6Events, today: _q6Today, unread: 0}
}
cases: {
	"whatif: the figures of a what-if are the same whatever order the lines and events are read in": {suite: "devflow", steps: [
		{call: "queue.whatIfSameReversed", args: [_wFix, {param: "gap", value: 180}], expect: true},
		{call: "queue.whatIfSameReversed", args: [_wFix, {param: "fixFirst", value: false}], expect: true},
		{call: "queue.whatIfSameReversed", args: [_wFix, {param: "rounds", value: 0}], expect: true},
		{call: "queue.whatIfSameReversed", args: [_wQFix, {param: "slots", value: 2}], expect: true},
	]}
	"whatif: slots at today's value is exact, and with two slots the issue that waited starts at its arrival plus its latency, so Ready to merge does not grow": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wQFix, {param: "slots", lane: "engineer", value: 1}]},
		{pick: ["exact", "today", "value", "partial"], expect: [true, 1, 1, false]},
		{call: "queue.whatIfFrom", args: [_wQFix, {param: "slots", lane: "engineer", value: 2}]},
		{keep: "r"},
		{pick: ["exact", "today", "value", "lane"], expect: [true, 1, 2, "engineer"]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif"]}, expect: [["readyStage", 300000, 300000], ["readyToMerge", 7200000, 7200000], ["readyToRelease", null, null], ["waitingAt", 0, 0]], why: "the cohort is the issues that reached Merged in the window: Ready to merge is 2 h either way (B merges at 10:10 with two slots, 08:10 to 10:10), no release log names them, so Ready to release is none"},
		{use: "r"},
		{get: "bounds", expect: {latencyKept: 2, attributesNow: 2}},
	]}
}

cases: {
	"whatif: fixFirst is reported first, the others in the order they were asked": {suite: "devflow", steps: [
		{call: "queue.whatIfsFrom", args: [_wFix, [{param: "gap", value: 180}, {param: "rounds", value: 1}, {param: "fixFirst", value: false}]]},
		{get: "whatif"},
		{map: {get: "param"}, expect: ["fixFirst", "gap", "rounds"]},
	]}
}

cases: {
	"whatif: today's policy is the identity on 400 made-up lanes and 400 made-up sets of release lines, seeded: out-of-order starts, pinned issues, pauses, overlaps, skips, ticks, early retries": {suite: "devflow", steps: [
		{call: "queue.identityFuzz", args: [400], expect: {trials: 400, failures: []}},
	]}
}

cases: {
	"whatif: flowReadsOf reads the queue only when asked: with it, the facts of every issue and the whole events of those updated in the two windows; without it, none; no board, none and it is named": {suite: "devflow", steps: [
		{call: "queue.flowReadsRun", args: [_issueBoard, {days: 3, queue: true}]},
		{keep: "r"},
		{get: "queue", holds: {keys: ["ACME-1", "ACME-2", "ACME-3"], events: 5, today: {slots: {engineer: 6, SRE: 1, architect: 1}, order: "ready", jump: ["P0", "P1"]}, unread: 0}},
		{use: "r"},
		{get: "unavailable", expect: []},
		{call: "queue.flowReadsRun", args: [_issueBoard, {days: 3}]},
		{get: "queue", expect: null},
		{call: "queue.flowReadsRun", args: [_issueBoard, {days: 3, noBoard: true}]},
		{pick: ["issue", "queue", "unavailable"], expect: [null, null, ["board: no token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how)"]]},
	]}
}

// --- Restore, on the lines the loop wrote. Three failures, each retried early (restore 3h, 5h and 9h, p50 5h); with early retries off each retry waits for the gap, so each restore grows by 1.5h, and the
// last retry would end after now: that failure is censored (at least 8h), never dropped, so the p50 can only grow. ---
_wRestoreFix: {
	now: "2026-12-05T05:00:00Z", days: 7
	runs: "brawl-chess": [
		_wRel & {started: "2026-12-04T00:00:00.000Z", ended: "2026-12-04T01:00:00.000Z", commit: "aaaaaaaa"},
		_wFail & {started: "2026-12-04T03:04:00.000Z", ended: "2026-12-04T04:00:00.000Z", commit: "bbbbbbb1"},
		_wRel & {started: "2026-12-04T04:30:00.000Z", ended: "2026-12-04T07:00:00.000Z", commit: "cccccccc"},
		_wFail & {started: "2026-12-04T09:04:00.000Z", ended: "2026-12-04T10:00:00.000Z", commit: "bbbbbbb2"},
		_wRel & {started: "2026-12-04T10:30:00.000Z", ended: "2026-12-04T15:00:00.000Z", commit: "dddddddd"},
		_wFail & {started: "2026-12-04T17:04:00.000Z", ended: "2026-12-04T18:00:00.000Z", commit: "bbbbbbb3"},
		_wRel & {started: "2026-12-04T18:30:00.000Z", ended: "2026-12-05T03:00:00.000Z", commit: "eeeeeeee"},
	]
}
cases: {
	"whatif: fixFirst=off cannot shorten a restore: every failure observed in the window keeps its own, the one whose release moves past now is censored and counted, and the p50 says at least": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wRestoreFix, {param: "fixFirst", value: false}]},
		{keep: "r"},
		{get: "figures.0", holds: {name: "restore", observed: 18000000, whatif: 28800000}, why: "measured from each failure's observed end: 4.5h, 8h and the censored one at 11h"},
		{use: "r"},
		{get: "figures.0.say", matches: "^p50 5\\.0h → ≥ 8\\.0h"},
		{use: "r"},
		{get: "figures.1", holds: {name: "restoreOpen", observed: 0, whatif: 1}},
	]}
}

cases: {
	"whatif: the lane's issues in Ready at now are counted from the events, observed and moved: a blocked issue is waiting, not lost": {suite: "devflow", steps: [
		{call: "whatif.queueWhatIf", args: [_q6Events, _q6Facts, "engineer", {slots: 0}, _q6Today, _q6Opts]},
		{pick: ["observedWaiting", "waiting"], expect: [0, 2]},
		{call: "whatif.queueWhatIf", args: [_q6Events, _q6Facts, "engineer", {}, _q6Today, _q6Opts]},
		{pick: ["observedWaiting", "waiting"], expect: [0, 0]},
	]}
	"whatif: the assumption sentences agree in number, give the real poll and the drift of the runs": {suite: "devflow", steps: [
		{call: "whatif.whatIfLines", args: [{param: "gap", today: 120, value: 60, exact: true, partial: false, poll: 5, drift: {median: 3600000, max: 7200000}, figures: [], bounds: {tickLag: 1, heldAnchor: 2, startDrift: 1, issuesPushedOut: 1, reentryNoSlot: 2}}]},
		{get: "2", matches: "assumed: 1 run keeps the lag it had after the gap ended \\(each start is right to one poll, 5 minutes\\); 2 runs that waited for something new, or for a late machine, keep their time unless the new gap ends later; 1 run starts earlier or later than it did, by a median of 1\\.0h and at most 2\\.0h; 1 issue no longer merges by now and is censored at what it has waited; 2 later stays in Implementing of an issue that went back hold no slot in the simulation"},
	]}
}

// --- Censoring, and the oracle on what is shown. ---
_wFixEarly: {
	now: "2026-12-01T12:00:00Z", days: 7
	runs: "brawl-chess": [_wFix.runs["brawl-chess"][0], _wFix.runs["brawl-chess"][1], _wFix.runs["brawl-chess"][2]]
	issueEvents: _wFix.issueEvents, prEvents: _wFix.prEvents, links: _wFix.links
}
// The same, with the second retry's release failing to land: F3 ends 18:00 and its retry E3 releases at 20:00; now is 20:30.
_wDropFix: {
	now: "2026-12-04T20:30:00Z", days: 7
	runs: "brawl-chess": [
		_wRestoreFix.runs["brawl-chess"][0], _wRestoreFix.runs["brawl-chess"][1], _wRestoreFix.runs["brawl-chess"][2], _wRestoreFix.runs["brawl-chess"][3], _wRestoreFix.runs["brawl-chess"][4], _wRestoreFix.runs["brawl-chess"][5],
		_wRel & {started: "2026-12-04T18:30:00.000Z", ended: "2026-12-04T20:00:00.000Z", commit: "eeeeeeee"},
	]
}
// P fails and is retried early (a 6-hour run), which delays everything after it by 1.5h when early retries are off; F, a tick, fails at 14:00 and R, held (two skips for nothing new), releases at 18:30: held, so R keeps its time and
// the moved failure ends 1.5h later than it did.
_wAbsorbFix: {
	now: "2026-12-05T00:00:00Z", days: 7
	runs: "brawl-chess": [
		_wRel & {started: "2026-12-04T00:00:00.000Z", ended: "2026-12-04T01:00:00.000Z", commit: "aaaaaaaa"},
		_wFail & {started: "2026-12-04T03:04:00.000Z", ended: "2026-12-04T04:00:00.000Z", commit: "bbbbbbb1"},
		_wRel & {started: "2026-12-04T04:30:00.000Z", ended: "2026-12-04T10:30:00.000Z", commit: "cccccccc"},
		_wFail & {started: "2026-12-04T12:34:00.000Z", ended: "2026-12-04T14:00:00.000Z", commit: "bbbbbbb2"},
		_wNothing & {started: "2026-12-04T16:00:00.000Z", ended: "2026-12-04T16:00:03.000Z"},
		_wNothing & {started: "2026-12-04T16:30:00.000Z", ended: "2026-12-04T16:30:03.000Z"},
		_wRel & {started: "2026-12-04T17:34:00.000Z", ended: "2026-12-04T18:30:00.000Z", commit: "dddddddd"},
	]
}

cases: {
	"whatif: an issue whose release the policy moves past now is censored at what it has waited, not dropped: Ready to release and the gap say at least, the count of released falls and the issue is counted": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFixEarly, {param: "gap", value: 300}]},
		{keep: "r"},
		{get: "figures.0", holds: {name: "readyToRelease", observed: 11700000, whatif: 14400000}, why: "08:00 to now, 12:00"},
		{use: "r"},
		{get: "figures.0.say", matches: "^p50 3\\.3h → ≥ 4\\.0h"},
		{use: "r"},
		{get: "figures.1", holds: {name: "gapStage", observed: 1200000, whatif: 6600000}, why: "10:10 to now"},
		{use: "r"},
		{get: "figures.2", holds: {name: "released", observed: 1, whatif: 0}},
		{use: "r"},
		{get: "bounds", holds: {issuesCensored: 1, runsPushedOut: 2}},
		{use: "r"},
		{get: "bounds.issuesPushedOut", matches: "^undefined$", why: "its row is there, with no release: censored, not also left out"},
	]}
	"whatif: a gap still going at now is a waiting-gap sample censored at what it has lasted, and says at least": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFixEarly, {param: "gap", value: 120}]},
		{keep: "r"},
		{get: "figures.4", holds: {name: "waitingGap", observed: 2700000, whatif: 2700000}, why: "E ended at 11:15, now is 12:00; the gap before it lasted 2h"},
		{use: "r"},
		{get: "figures.4.say", matches: "^p50 ≥ 45m → ≥ 45m"},
		{use: "r"},
		{pick: ["exact"], expect: [true]},
	]}
	"whatif: with today's policy what is printed is what was observed, the release figures and the lead's both, and the restore of fixFirst=on is the observed one": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wRestoreFix, {param: "fixFirst", value: true}]},
		{get: "figures.0", holds: {name: "restore", observed: 18000000, whatif: 18000000}},
		{call: "queue.whatIfFrom", args: [_wFixEarly, {param: "gap", value: 120}]},
		{get: "figures"},
		{map: {pick: ["observed", "whatif"]}, expect: [[11700000, 11700000], [1200000, 1200000], [1, 1], [3360000, 3360000], [2700000, 2700000], [4500000, 4500000]]},
	]}
	"whatif: a failure that itself moves past now has no restore to measure: it counts as open and is left out of the samples, not taken as zero": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wDropFix, {param: "fixFirst", value: false}]},
		{keep: "r"},
		{get: "figures.0", holds: {name: "restore", observed: 10800000, whatif: 16200000, n: [3, 2]}},
		{use: "r"},
		{get: "figures.1", holds: {name: "restoreOpen", observed: 0, whatif: 1}},
	]}
	"whatif: a restore is measured from the failure's observed end, so a retry held where it was while the failure moves later does not shorten it": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wAbsorbFix, {param: "fixFirst", value: false}]},
		{keep: "r"},
		{get: "figures.0", holds: {name: "restore", observed: 16200000, whatif: 16200000}, why: "F ends 14:00, R ends 18:30: 4.5h both ways (from the moved end, 15:30, it would be 3h)"},
		{use: "r"},
		{get: "drift.max", expect: 5400000},
	]}
	"whatif: the terminal prints a name from a snapshot as one printable line": {suite: "devflow", steps: [
		{call: "whatif.whatIfLines", args: [{param: "gap", today: 120, value: 60, exact: false, differs: ["a\u001bb"], partial: true, missing: ["c\u001bd"], figures: [], bounds: {}}]},
		{get: "0", expect: "what if gap=60 (today 120; replays today: no, differs in a?b) partial data (c?d not read):"},
	]}
}

// --- One timeline for a restore, one count for an issue, and the lead's cohort followed one by one. ---
// A gap that shrinks along a chain of five spaced runs moves the failure F far earlier (obs end 16:00, moved 06:50), and R, a tick after it, ends at 07:30: measured from F's observed end that restore would be negative.
_wChainFix: {
	now: "2026-12-05T00:00:00Z", days: 7
	runs: "brawl-chess": [
		_wRel & {started: "2026-12-04T00:00:00.000Z", ended: "2026-12-04T01:00:00.000Z", commit: "a0000001"},
		_wRel & {started: "2026-12-04T03:04:00.000Z", ended: "2026-12-04T04:00:00.000Z", commit: "a0000002"},
		_wRel & {started: "2026-12-04T06:04:00.000Z", ended: "2026-12-04T07:00:00.000Z", commit: "a0000003"},
		_wRel & {started: "2026-12-04T09:04:00.000Z", ended: "2026-12-04T10:00:00.000Z", commit: "a0000004"},
		_wRel & {started: "2026-12-04T12:04:00.000Z", ended: "2026-12-04T13:00:00.000Z", commit: "a0000005"},
		_wFail & {started: "2026-12-04T15:04:00.000Z", ended: "2026-12-04T16:00:00.000Z", commit: "a0000006"},
		_wRel & {started: "2026-12-04T18:04:00.000Z", ended: "2026-12-04T18:30:00.000Z", commit: "a0000007"},
	]
}
// An issue merged at 05:30 that no run released by now (12:00): the loop wrote no line after B, whose tick at 04:04 was before the merge. With a gap of 240 minutes B moves to 06:04, after the merge, and releases it.
_wLateFix: {
	now: "2026-12-01T12:00:00Z", days: 7
	runs: "brawl-chess": [
		_wRel & {started: "2026-12-01T00:00:00.000Z", ended: "2026-12-01T02:00:00.000Z", commit: "a0000001"},
		_wRel & {started: "2026-12-01T04:04:00.000Z", ended: "2026-12-01T05:00:00.000Z", commit: "a0000002"},
	]
	issueEvents: [
		#QE & {id: "PRONTO-1", at: "2026-12-01T03:00:00Z", from: "backlog", to: "ready"},
		#QE & {id: "PRONTO-1", at: "2026-12-01T03:30:00Z", from: "ready", to: "implementing"},
		#QE & {id: "PRONTO-1", at: "2026-12-01T04:00:00Z", from: "implementing", to: "review"},
		#QE & {id: "PRONTO-1", at: "2026-12-01T05:30:00Z", from: "review", to: "merged"},
	]
	prEvents: [
		#PE & {id: "bsoneca/pronto#1", at: "2026-12-01T04:00:00Z", from: null, to: "checking", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#1", at: "2026-12-01T05:30:00Z", from: "checking", to: "merged", facts: {round: 0}},
	]
	links: {"bsoneca/pronto#1": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}
}

cases: {
	"whatif: under gap a restore is measured on the moved timeline, so a shorter gap along a chain of spaced runs never gives a negative one": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wChainFix, {param: "gap", value: 10}]},
		{keep: "r"},
		{get: "figures.5", holds: {name: "restore", observed: 9000000, whatif: 2400000}, why: "F ends 06:50 moved, R 07:30: 40 minutes; observed 16:00 to 18:30"},
		{use: "r"},
		{get: "figures.5.delta", matches: "^(null|-\\d+)$"},
	]}
	"whatif: an issue still waiting for a release is in the cohort at its wait so far, and the policy that releases it shows the wait ending: with a gap of 240 minutes the run that was before the merge moves after it": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wLateFix, {param: "gap", value: 240}]},
		{keep: "r"},
		{pick: ["exact", "partial"], expect: [true, false]},
		{use: "r"},
		{get: "figures.0", holds: {name: "readyToRelease", observed: 32400000, whatif: 14400000, n: [1, 1]}, why: "03:00 to now (12:00) is 9 h, a wait so far; B moves to 06:04 and ends 07:00: 4 h"},
		{use: "r"},
		{get: "figures.1", holds: {name: "gapStage", observed: 23400000, whatif: 2040000, n: [1, 1]}, why: "05:30 to now is 6.5 h; 05:30 to 06:04 is 34 minutes"},
		{use: "r"},
		{get: "figures.2", holds: {name: "released", observed: 0, whatif: 1, n: [0, 1]}},
		{use: "r"},
		{get: "releasedOnlyByPolicy", matches: "^undefined$", why: "an issue only the policy releases is in the cohort, waiting: no longer counted apart"},
		{use: "r"},
		{get: "figures.0.say", matches: "^p50 ≥ 9\\.0h → 4\\.0h "},
	]}
	"whatif: the sentence of a change says which side is a lower bound, and in which direction it bounds the change: today's open side bounds the change from above (at most when it grew, at least X less when it fell), the what-if's from below, both is so far, and neither is the plain change": {suite: "devflow", steps: [
		// The change is what-if minus today. Today's side open (a lower bound of what was observed): the true change is at most the one shown. The what-if's side open: at least the one shown. Both: neither bounds it.
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 14400000, n: 9, atLeast: true, read: true}, {x: 36000000, n: 9, atLeast: false, read: true}, 7], expect: "p50 ≥ 4.0h → 10.0h (at most +6.0h, n 9)", why: "today open, a rise"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 36000000, n: 9, atLeast: true, read: true}, {x: 14400000, n: 9, atLeast: false, read: true}, 7], expect: "p50 ≥ 10.0h → 4.0h (at least 6.0h less, n 9)", why: "today open, a fall: before it said at most -6.0h, which reads backwards"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 36000000, n: 9, atLeast: true, read: true}, {x: 36000000, n: 9, atLeast: false, read: true}, 7], expect: "p50 ≥ 10.0h → 10.0h (at most +0m, n 9)", why: "today open, no change"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 14400000, n: 9, atLeast: false, read: true}, {x: 36000000, n: 9, atLeast: true, read: true}, 7], expect: "p50 4.0h → ≥ 10.0h (at least +6.0h, n 9)", why: "what-if open, a rise"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 36000000, n: 9, atLeast: false, read: true}, {x: 14400000, n: 9, atLeast: true, read: true}, 7], expect: "p50 10.0h → ≥ 4.0h (at most 6.0h less, n 9)", why: "what-if open, a fall"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 36000000, n: 9, atLeast: false, read: true}, {x: 36000000, n: 9, atLeast: true, read: true}, 7], expect: "p50 10.0h → ≥ 10.0h (at least +0m, n 9)", why: "what-if open, no change"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 32400000, n: 9, atLeast: true, read: true}, {x: 36000000, n: 9, atLeast: true, read: true}, 7], expect: "p50 ≥ 9.0h → ≥ 10.0h (so far +1.0h, n 9)", why: "both open, a rise"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 36000000, n: 9, atLeast: true, read: true}, {x: 32400000, n: 9, atLeast: true, read: true}, 7], expect: "p50 ≥ 10.0h → ≥ 9.0h (so far -1.0h, n 9)", why: "both open, a fall"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 14400000, n: 9, atLeast: false, read: true}, {x: 18000000, n: 9, atLeast: false, read: true}, 7], expect: "p50 4.0h → 5.0h (+1.0h, n 9)", why: "neither a bound: the plain change"},
		{call: "whatif.sayOf", args: ["readyToRelease", {x: 18000000, n: 9, atLeast: false, read: true}, {x: 14400000, n: 9, atLeast: false, read: true}, 7], expect: "p50 5.0h → 4.0h (-1.0h, n 9)", why: "neither a bound, a fall"},
	]}
	"whatif: the sentence for an issue censored at what it has waited says so, and a name the terminal prints is made of printable characters": {suite: "devflow", steps: [
		{call: "whatif.whatIfLines", args: [{param: "gap", today: 120, value: 60, exact: true, partial: false, figures: [{name: "released", observed: 1, whatif: 0, n: [1, 0], delta: -1, say: "1 → 0\u001b"}], bounds: {issuesCensored: 2}}]},
		{get: "2", expect: "  assumed: 2 issues observed released have no release by now: counted at what they have waited so far"},
		{call: "whatif.whatIfLines", args: [{param: "gap", today: 120, value: 60, exact: true, partial: false, figures: [{name: "released", observed: 1, whatif: 0, n: [1, 0], delta: -1, say: "1 → 0\u001b"}], bounds: {}}]},
		{get: "1", expect: "  released, of the window's issues 1 → 0?"},
	]}
	"whatif: slots=0 holds back the cohort's issue: it has no row, is counted once as no longer merging, and its release is censored at what it has waited": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wSlotFix, {param: "slots", lane: "engineer", value: 0}]},
		{keep: "r"},
		{get: "bounds.issuesPushedOut", expect: 1},
		{use: "r"},
		{get: "figures.2.say", matches: "^p50 3\\.3h → ≥ "},
		{use: "r"},
		{get: "figures.0.say", matches: "^p50 ≥? ?30m → ≥ "},
		{use: "r"},
		{get: "figures.1.say", matches: "^p50 2\\.2h → ≥ ", why: "readyToMerge and readyStage are censored too, not null"},
	]}
	"whatif: the lead's figures are over the cohort's issues, the same on every side: the ships (issues observed released or waiting) are taken from the observed rows, so a policy that releases another issue does not make it a release sample": {suite: "devflow", steps: [
		{call: "devflow.leadFigures", args: [{keys: ["A", "B"], ships: ["A"], entered: _entAB}, [_lfA, _lfBWait], [_lfA, _lfBDone], 20]},
		{pick: ["figs.toRelease.count", "figs.toRelease.p50", "figs.gap.count", "figs.run.count", "figs.toMerge.count", "figs.ready.count", "figs.ready.p50", "released", "pushed", "absent"], expect: [1, 2, 1, 1, 2, 2, 0, 1, 0, 0], why: "B is no ship (it has no run to wait for): the run the policy gives it is in no release figure, and its zero Ready wait is a sample"},
		{call: "devflow.leadFigures", args: [{keys: ["A", "B"], ships: ["A", "B"], entered: _entAB}, [_lfA, _lfBWait], [_lfA, _lfBWait], 20]},
		{pick: ["figs.toRelease.p50", "figs.toRelease.p85", "figs.toRelease.open", "figs.gap.p85", "figs.gap.open", "figs.run.count", "released", "pushed"], expect: [2, 20, 1, 19, 1, 1, 1, 0], why: "the observed side: A released at 2, B still waiting, counted at 20 - 0 and 20 - 1, open"},
		{call: "devflow.leadFigures", args: [{keys: ["A", "B"], ships: ["A", "B"], entered: _entAB}, [_lfA, _lfBWait], [_lfA, _lfBDone], 20]},
		{pick: ["figs.toRelease.p50", "figs.toRelease.p85", "figs.toRelease.open", "figs.gap.p85", "figs.gap.open", "released", "pushed"], expect: [2, 4, 0, 2, 0, 2, 0], why: "an issue observed waiting that the policy releases ends its wait: a sample, not a bound, and not pushed"},
	]}
	"whatif: an issue of the cohort whose release the policy moves past now is censored at what it has waited, and one with no row is absent and censored from its observed Ready": {suite: "devflow", steps: [
		{call: "devflow.leadFigures", args: [{keys: ["A"], ships: ["A"], entered: _entA}, [{key: "A", tReady: 0, tImpl: 0, tPr: 0, tMerge: 2, tStart: 4, tEnd: 5, stages: {ready: 0, work: 0, pr: 2, gap: 2, run: 1}}], [{key: "A", tReady: 0, tImpl: 0, tPr: 0, tMerge: 2, tStart: null, tEnd: null, stages: {ready: 0, work: 0, pr: 2, gap: 0, run: 0}}], 20]},
		{pick: ["released", "pushed", "absent", "figs.toRelease.p50", "figs.toRelease.open", "figs.gap.p50", "figs.gap.open", "figs.run.count", "figs.run.open"], expect: [0, 1, 0, 20, 1, 18, 1, 0, 0], why: "the run has no sample until a releasing run is known, and it is not a bound either"},
		{call: "devflow.leadFigures", args: [{keys: ["A"], ships: ["A"], entered: _entA}, [{key: "A", tReady: 0, tImpl: 0, tPr: 0, tMerge: 1, tStart: 1, tEnd: 2, stages: {ready: 0, work: 0, pr: 1, gap: 0, run: 1}}], [], 20]},
		{pick: ["absent", "pushed", "figs.toRelease.count", "figs.toRelease.p50", "figs.gap.count", "figs.gap.p50", "figs.toMerge.p50", "figs.toMerge.open"], expect: [1, 0, 1, 20, 1, 19, 20, 1], why: "the gap is censored from its observed merge too"},
	]}
	"whatif: the sentence for issues that no longer merge says they are censored, and a figure named like an object's own property prints its name, not a function": {suite: "devflow", steps: [
		{call: "whatif.whatIfLines", args: [{param: "gap", today: 120, value: 60, exact: true, partial: false, figures: [{name: "constructor", observed: 1, whatif: 0, n: [1, 0], delta: -1, say: "1 → 0"}], bounds: {issuesPushedOut: 2}}]},
		{pick: ["1", "2"], expect: ["  constructor 1 → 0", "  assumed: 2 issues no longer merge by now and are censored at what they have waited"]},
	]}
	"whatif: the line and bidi separators, as well as control characters, print as a question mark": {suite: "devflow", steps: [
		{call: "whatif.whatIfLines", args: [{param: "gap", today: 120, value: 60, exact: true, partial: false, figures: [{name: "released", observed: 1, whatif: 0, n: [1, 0], delta: -1, say: "a\u202eb\u2066c\u2028d\u2029e"}], bounds: {}}]},
		{get: "1", expect: "  released, of the window's issues a?b?c?d?e"},
	]}
	"whatif: the observed release figures are taken on the lines as written, not on today's replay of them, so a world that moved a failure's release shows against them": {suite: "devflow", steps: [
		{call: "queue.restoreAgainstObserved", args: [_wFix], expect: {observed: 4500000, moved: 9900000}},
	]}
}

// Every issue of these hand cohorts entered Ready, Implementing and the PR stage.
_entAB: {ready: ["A", "B"], work: ["A", "B"], pr: ["A", "B"]}
_entA: {ready: ["A"], work: ["A"], pr: ["A"]}
_entB: {ready: ["B"], work: ["B"], pr: ["B"]}

// Rows of the lead, reduced to what the figures read: A released by a run from 1 to 2; B observed waiting at the window's end (20), and B as a policy that releases it at 4 would have it.
_lfA: {key: "A", tReady: 0, tImpl: 0, tPr: 0, tMerge: 1, tStart: 1, tEnd: 2, stages: {ready: 0, work: 0, pr: 1, gap: 0, run: 1}}
_lfBWait: {key: "B", tReady: 0, tImpl: 0, tPr: 0, tMerge: 1, tStart: null, tEnd: null, stages: {ready: 0, work: 0, pr: 1, gap: 19, run: 0}}
_lfBDone: {key: "B", tReady: 0, tImpl: 0, tPr: 0, tMerge: 1, tStart: 3, tEnd: 4, stages: {ready: 0, work: 0, pr: 1, gap: 2, run: 1}}

// --- 4: the issues behind the figures are the same on every side, for every parameter. ---
_wOldFix: {
	now:  _wFix.now, days: 7
	runs: _wFix.runs
	issueEvents: list.Concat([[
		#QE & {id: "PRONTO-0", at: "2026-11-26T08:00:00Z", from: "backlog", to: "ready"},
		#QE & {id: "PRONTO-0", at: "2026-11-26T08:30:00Z", from: "ready", to: "implementing"},
		#QE & {id: "PRONTO-0", at: "2026-11-26T09:00:00Z", from: "implementing", to: "review"},
		#QE & {id: "PRONTO-0", at: "2026-11-27T10:00:00Z", from: "review", to: "merged"},
	], _wFix.issueEvents])
	prEvents: list.Concat([[
		#PE & {id: "bsoneca/pronto#0", at: "2026-11-26T09:00:00Z", from: null, to: "checking", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#0", at: "2026-11-27T10:00:00Z", from: "checking", to: "merged", facts: {round: 0}},
	], _wFix.prEvents])
	links: {"bsoneca/pronto#0": {keys: ["PRONTO-0"], apps: ["brawl-chess"]}, "bsoneca/pronto#1": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}
}
_wOldSlotFix: _wOldFix & {
	queue: {facts: {"PRONTO-0": #QF & {key: "PRONTO-0", sequence: 0}, "PRONTO-1": #QF & {key: "PRONTO-1", sequence: 1}}, events: _wOldFix.issueEvents, today: {slots: {engineer: 1, SRE: 1, architect: 1}, reserved: 0, order: "ready", jump: ["P0", "P1"]}, unread: 0}
}
_wSlotFix: _wFix & {
	queue: {facts: {"PRONTO-1": #QF & {key: "PRONTO-1", sequence: 1}}, events: _wFix.issueEvents, today: {slots: {engineer: 1, SRE: 1, architect: 1}, reserved: 0, order: "ready", jump: ["P0", "P1"]}, unread: 0}
}
cases: {
	"whatif: for every parameter every issue figure is taken over the same set of issues on the observed, today's and the what-if's side, and that set is the cohort (the issues that reached Merged, Live or Done in the window; the ships for the release figures): one merged before the window is not in it, one still waiting is": {suite: "devflow", steps: [
		{call: "queue.issueSetCheck", args: [_wOldFix, {param: "gap", value: 300}], holds: {cohort: ["PRONTO-1"], ships: ["PRONTO-1"], same: true, equalCohort: true, figures: ["ready", "work", "pr", "gap", "run", "toMerge", "toRelease", "fixFirstReady"]}, why: "PRONTO-0 merged on 11-27, before the window: it is not in the cohort"},
		{call: "queue.issueSetCheck", args: [_wOldFix, {param: "rounds", value: 0}], holds: {cohort: ["PRONTO-1"], same: true, equalCohort: true, figures: ["ready", "work", "pr", "gap", "run", "toMerge", "toRelease", "fixFirstReady"]}},
		{call: "queue.issueSetCheck", args: [_wOldSlotFix, {param: "slots", lane: "engineer", value: 3}], holds: {cohort: ["PRONTO-1"], same: true, equalCohort: true, figures: ["ready", "work", "pr", "gap", "run", "toMerge", "toRelease", "fixFirstReady"]}},
		{call: "queue.issueSetCheck", args: [_wOldSlotFix, {param: "fixFirst", value: false}], holds: {cohort: ["PRONTO-1"], same: true, equalCohort: true, figures: ["ready", "work", "pr", "gap", "run", "toMerge", "toRelease", "fixFirstReady"]}},
		{call: "queue.issueSetCheck", args: [_wFixEarly, {param: "gap", value: 300}], holds: {cohort: ["PRONTO-1"], same: true, equalCohort: true, figures: ["ready", "work", "pr", "gap", "run", "toMerge", "toRelease", "fixFirstReady"]}, why: "even when the policy moves the release past now"},
		{call: "queue.issueSetCheck", args: [_wLateFix, {param: "gap", value: 240}], holds: {cohort: ["PRONTO-1"], ships: ["PRONTO-1"], same: true, equalCohort: true}, why: "an issue released only by the policy is in the cohort, waiting"},
	]}
}

cases: {
	"whatif: releasedOnlyByPolicy is in the shape (a count above zero), and the page prints it on its own line, escaped": {suite: "devflow", steps: [
		{value: {ok: (df.#WhatIf & _wiWant & {releasedOnlyByPolicy: 2}).param == "gap", zero: ((df.#WhatIf & _wiWant & {releasedOnlyByPolicy: 0}).param == _|_) & true}, holds: {ok: true, zero: true}},
		{call: "queue.flowHtmlChecks", args: [_snap & {whatif: [_wiWant & {releasedOnlyByPolicy: 2}]}, {}, ["releasedOnlyByPolicy: 2 issues the policy would also release (not in the figures)"]], expect: {missing: [], script: false}},
		{call: "queue.flowHtmlChecks", args: [_evil & {whatif: [{param: "<p>", value: 1, today: 1, exact: true, releasedOnlyByPolicy: "<i>", figures: [], bounds: {}}]}, {}, ["what if &lt;p&gt;=1"]], expect: {missing: [], script: false}, why: "a count that is no integer prints nothing"},
	]}
}

// --- Where each figure ends, and which pull requests it is over. B starts at 08:20 with two slots and merges at 10:10; with one slot it starts at 09:10 and would merge at 11:00, after now (10:30): implemented, not merged. ---
_wImplFix: {
	now: "2026-12-04T10:30:00Z", days: 7
	runs: "brawl-chess": [_wRel & {started: "2026-12-04T10:11:00.000Z", ended: "2026-12-04T10:25:00.000Z", commit: "a0000001"}]
	issueEvents: _q6ImplEvents, prEvents: _q6ImplPrs, links: {"bsoneca/pronto#1": {keys: ["ACME-1"], apps: ["brawl-chess"]}, "bsoneca/pronto#2": {keys: ["ACME-2"], apps: ["brawl-chess"]}}
	queue: {facts: _q6Facts, events: _q6ImplEvents, today: {slots: {engineer: 2, SRE: 1, architect: 1}, reserved: 0, order: "ready", jump: ["P0", "P1"]}, unread: 0}
}
_q6ImplEvents: [
	#QE & {id: "ACME-1", at: "2026-12-04T08:00:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-1", at: "2026-12-04T08:05:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-1", at: "2026-12-04T09:00:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-1", at: "2026-12-04T10:00:00Z", from: "review", to: "merged"},
	#QE & {id: "ACME-2", at: "2026-12-04T08:10:00Z", from: "backlog", to: "ready"},
	#QE & {id: "ACME-2", at: "2026-12-04T08:20:00Z", from: "ready", to: "implementing"},
	#QE & {id: "ACME-2", at: "2026-12-04T09:10:00Z", from: "implementing", to: "review"},
	#QE & {id: "ACME-2", at: "2026-12-04T10:10:00Z", from: "review", to: "merged"},
]
_q6ImplPrs: [
	#PE & {id: "bsoneca/pronto#1", at: "2026-12-04T09:00:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#1", at: "2026-12-04T10:00:00Z", from: "checking", to: "merged"},
	#PE & {id: "bsoneca/pronto#2", at: "2026-12-04T09:10:00Z", from: null, to: "checking"},
	#PE & {id: "bsoneca/pronto#2", at: "2026-12-04T10:10:00Z", from: "checking", to: "merged"},
]

cases: {
	"whatif: an issue with no row that has started by now is a sample of the stage that ends at Implementing, and censored only in the figures that end at the merge": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wImplFix, {param: "slots", lane: "engineer", value: 1}]},
		{keep: "r"},
		{get: "figures.0.say", matches: "^p50 5m → 5m "},
		{use: "r"},
		{get: "figures.1.say", matches: "→ ≥ "},
		{use: "r"},
		{get: "bounds.issuesPushedOut", expect: 1},
		{call: "devflow.leadFigures", args: [{keys: ["B"], ships: ["B"], entered: _entB}, [{key: "B", tReady: 0, tImpl: 3, tPr: 3, tMerge: 6, tStart: 7, tEnd: 8, stages: {ready: 3, work: 0, pr: 3, gap: 1, run: 1}}], [], 20, {events: [{id: "B", to: "implementing", at: "1970-01-01T00:00:00.007Z"}]}]},
		{pick: ["figs.ready.p50", "figs.ready.open", "figs.toMerge.p50", "figs.toMerge.open"], expect: [7, 0, 20, 1], why: "ends at Implementing at 7, not merged"},
	]}
	"whatif: the pull requests behind prToMerge are those that finished in the window, the snapshot's own set, so one merged before the window of an issue released in it is not counted": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wOldFix, {param: "rounds", value: 0}]},
		{get: "figures.0", holds: {name: "prToMerge", n: [1, 1]}, why: "PR 0 merged on 11-27, before the window: only PR 1 finished in it"},
		{call: "queue.snapshotPrToMerge", args: [_wOldFix], expect: {p50: 4200000, count: 1}, why: "the snapshot's machines.pr over the same reads"},
	]}
	"whatif: fixFirst=off on an old issue and a queue replays today's policy": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wOldSlotFix, {param: "fixFirst", value: false}]},
		{get: "exact", expect: true},
	]}
}

// --- PRONTO-3132: the what-ifs count the pull requests the snapshot counts, and unread is never shown as empty. ---
_wNoBoard: {now: _wFix.now, days: 7, runs: _wFix.runs, prEvents: _wFix.prEvents, links: _wFix.links}
_wEmpty: {now: _wFix.now, days: 7, runs: _wFix.runs, issueEvents: [], prEvents: [], links: {}}

cases: {
	"whatif: with the board unread the pull request figure is still over the pull requests that finished in the window, as the snapshot counts them, and the lead's figures are n/a with the board named": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNoBoard, {param: "rounds", value: null}]},
		{keep: "r"},
		{pick: ["exact", "partial", "missing"], expect: [true, true, ["board"]]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "n", "say"]}, expect: [
			["prToMerge", 4200000, 4200000, [1, 1], "p50 1.2h → 1.2h (too few to compare (n 1, floor 7))"],
			["prStage", null, null, [0, 0], "n/a"],
			["readyToMerge", null, null, [0, 0], "n/a"],
			["readyToRelease", null, null, [0, 0], "n/a"],
		]},
		{call: "queue.snapshotPrToMerge", args: [_wNoBoard], expect: {p50: 4200000, count: 1}},
	]}
	"whatif: a board read with nothing in the window gives null figures that say none in the window, never 0m, and the replay is not checked": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wEmpty, {param: "rounds", value: 0}]},
		{keep: "r"},
		{pick: ["exact", "empty", "partial"], expect: [true, true, false]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "n", "delta", "say"]}, expect: [
			["prToMerge", null, null, [0, 0], null, "none in the window"],
			["prStage", null, null, [0, 0], null, "none in the window"],
			["readyToMerge", null, null, [0, 0], null, "none in the window"],
			["readyToRelease", null, null, [0, 0], null, "none in the window"],
		]},
		{use: "r"},
		{call: "whatif.whatIfLines", args: ["$"]},
		{get: "0", matches: "replays today: not checked \\(no samples\\)"},
	]}
	"whatif: a what-if with a sample on the observed side is not empty": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFix, {param: "rounds", value: 0}]},
		{pick: ["empty"], expect: [null]},
	]}
	"whatif: empty is in the shape, only as true": {suite: "devflow", steps: [
		{value: {ok: (df.#WhatIf & _wiWant & {empty: true}).param == "gap", no: ((df.#WhatIf & _wiWant & {empty: false}).param == _|_) & true}, holds: {ok: true, no: true}},
		{call: "queue.flowHtmlChecks", args: [_snap & {whatif: [_wiWant & {empty: true}]}, {}, ["not checked (no samples)"]], expect: {missing: [], script: false}},
	]}
}

// --- PRONTO-3132 (Opus review): any source not read is said to be unread, never shown as empty. ---
_wNoRel: {now: _wFix.now, days: 7, issueEvents: _wFix.issueEvents, prEvents: _wFix.prEvents, links: _wFix.links}
_wNoPr: {now: _wFix.now, days: 7, runs: _wFix.runs, issueEvents: _wFix.issueEvents, prEvents: [], links: {}, prRead: false, prPartial: true}
_wNoPrRead: {now: _wFix.now, days: 7, runs: _wFix.runs, issueEvents: _wFix.issueEvents, prEvents: [], links: {}, prRead: true, prPartial: true}
_wRuns: {now: _wFix.now, days: 7, issueEvents: [], prEvents: [], links: {}, runs: "brawl-chess": [_wFix.runs["brawl-chess"][0], _wFix.runs["brawl-chess"][2], _wFix.runs["brawl-chess"][3]]}
// A run at 22:30-23:30 the day before the window and a tick after it (56 minutes): a gap of 1440 puts the tick past now.
_wPush: {now: _wFix.now, days: 1, issueEvents: [], prEvents: [], links: {}, runs: "brawl-chess": [
	_wRel & {started: "2026-12-04T22:30:00.000Z", ended: "2026-12-04T23:30:00.000Z", commit: "aaaaaaaa"},
	_wRel & {started: "2026-12-05T01:34:00.000Z", ended: "2026-12-05T02:30:00.000Z", commit: "bbbbbbbb"},
]}
// Two pull requests with no board: one merged exactly at the window's start (in), one exactly at its end (out).
_wEdge: {now: _wFix.now, days: 7, prEvents: [
	#PE & {id: "bsoneca/pronto#7", at: "2026-11-28T23:00:00Z", from: null, to: "checking", facts: {round: 0}},
	#PE & {id: "bsoneca/pronto#7", at: "2026-11-29T00:00:00Z", from: "checking", to: "merged", facts: {round: 0}},
	#PE & {id: "bsoneca/pronto#8", at: "2026-12-05T22:00:00Z", from: null, to: "checking", facts: {round: 0}},
	#PE & {id: "bsoneca/pronto#8", at: "2026-12-06T00:00:00Z", from: "checking", to: "merged", facts: {round: 0}},
], links: {}}

cases: {
	"whatif: releases unread: the figures that rest on the release lines are n/a with releaseLines named, never none in the window, and the what-if is partial; Ready to merge and the PR stage no longer rest on them": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNoRel, {param: "rounds", value: 0}]},
		{keep: "r"},
		{pick: ["partial", "missing", "empty"], expect: [true, ["releaseLines"], null]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "say"]}, expect: [["prToMerge", 4200000, "p50 1.2h → 1.2h (too few to compare (n 1, floor 7))"], ["prStage", 4200000, "p50 1.2h → 1.2h (too few to compare (n 1, floor 7))"], ["readyToMerge", 7800000, "p50 2.2h → 2.2h (too few to compare (n 1, floor 7))"], ["readyToRelease", null, "n/a"]], why: "the cohort is the issues that reached Merged, from the board alone: the PR stage and Ready to merge are numbers, only Ready to release needs the release lines"},
	]}
	"whatif: pull requests unread (gh failed): the issue figures and released are n/a, pullRequests is named, and the what-if is partial": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNoPr, {param: "gap", value: 60}]},
		{keep: "r"},
		{pick: ["partial", "missing"], expect: [true, ["pullRequests"]]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "say"]}, expect: [["readyToRelease", null, "n/a"], ["gapStage", null, "n/a"], ["released", null, "n/a"], ["releaseRun", 2700000, "p50 45m → 45m (too few to compare (n 4, floor 7))"], ["waitingGap", 7200000, "p50 2.0h → 1.0h (too few to compare (n 3, floor 7))"], ["restore", 4500000, "p50 1.3h → 2.3h (too few to compare (n 1, floor 7))"]], why: "the release figures were read and are shown"},
	]}
	"whatif: pull requests listed but none read (budget): what rests on the pull requests is n/a, not none in the window, and partial; the board's own figures are numbers": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNoPrRead, {param: "rounds", value: 0}]},
		{keep: "r"},
		{pick: ["partial", "missing", "empty"], expect: [true, ["pullRequests"], null], why: "the issue's Ready to merge is a sample, so something was compared"},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "say"]}, expect: [["prToMerge", null, null, "n/a"], ["prStage", 4200000, null, _wRoundsWithheld], ["readyToMerge", 7800000, null, _wRoundsWithheld], ["readyToRelease", null, null, "n/a"]], why: "the pull requests were read in part, so no figure that rounds would move can be taken on them: the observed value stays, the what-if's is withheld (it said p50 1.2h → 1.2h, as if rounds moved nothing)"},
	]}
	"whatif: an unread what-if says not checked only when nothing at all was compared: three released runs make a fixFirst what-if checked": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wRuns, {param: "fixFirst", value: true}]},
		{pick: ["exact", "empty"], expect: [true, null], why: "releaseRuns is compared by the oracle: three released runs, though no shown figure has a sample"},
		{call: "queue.whatIfFrom", args: [_wEmpty, {param: "rounds", value: 0}]},
		{pick: ["exact", "empty"], expect: [true, true]},
	]}
	"whatif: none in the window is said only when both sides are empty: a policy that pushes the only waiting-gap past now says p50 2.0h → none": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wPush, {param: "gap", value: 1440}]},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "say"]}, expect: [
			["readyToRelease", null, null, "none in the window"],
			["gapStage", null, null, "none in the window"],
			["released", 0, 0, "0 → 0"],
			["releaseRun", 3360000, 3360000, "p50 56m → 56m (too few to compare (n 1, floor 7))"],
			["waitingGap", 7200000, null, "p50 2.0h → none"],
			["restore", null, null, "none in the window"],
		]},
	]}
	"whatif: the pull request cohort is [from, to): one finished exactly at from is in, one exactly at to is out, as the snapshot counts them": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wEdge, {param: "rounds", value: 0}]},
		{get: "figures.0", holds: {name: "prToMerge", observed: 3600000, whatif: 3600000, n: [1, 1]}},
		{call: "queue.snapshotPrToMerge", args: [_wEdge], expect: {p50: 3600000, count: 1}},
	]}
}

// --- PRONTO-3132 (second review): a real what-if zero is a zero on a partial read; no repository is a read, empty source. ---
cases: {
	"whatif: a pull request read in part does not turn a what-if's real zero into n/a: the observed side decides, so released says 1 → 0": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wFixPart, {param: "gap", value: 1440}]},
		{keep: "r"},
		{pick: ["partial", "missing"], expect: [true, ["pullRequests"]]},
		{use: "r"},
		{get: "figures.2", holds: {name: "released", observed: 1, whatif: 0, say: "1 → 0"}},
	]}
	"whatif: no repository configured is a read, empty pull request source": {suite: "devflow", steps: [
		{call: "queue.flowReadsRun", args: [_issueBoard, {days: 3}]},
		{pick: ["prRead"], expect: [true]},
	]}
	"whatif: a repository whose list fails makes the pull requests unread, whichever order the repositories are in": {suite: "devflow", steps: [
		{call: "queue.flowReadsRun", args: [_issueBoard, {days: 3, repos: ["acme/bad", "acme/good"], failing: "acme/bad"}]},
		{pick: ["prRead", "prPartial", "unavailable"], expect: [false, true, ["gh pr list acme/bad: gh: boom"]], why: "the failing one first"},
		{call: "queue.flowReadsRun", args: [_issueBoard, {days: 3, repos: ["acme/good", "acme/bad"], failing: "acme/bad"}]},
		{pick: ["prRead", "prPartial", "unavailable"], expect: [false, true, ["gh pr list acme/bad: gh: boom"]], why: "the failing one last: a later good list does not make it read"},
		{call: "queue.flowReadsRun", args: [_issueBoard, {days: 3, repos: ["acme/good", "acme/other"], failing: "acme/none"}]},
		{pick: ["prRead", "prPartial", "unavailable"], expect: [true, false, []], why: "both list"},
	]}
}
// One issue merged at 01:00 and released by the tick at 01:34 (_wPush's runs): a gap of 1440 puts that run past now.
_wFixPart: {now: _wFix.now, days: 1, runs: _wPush.runs, prRead: true, prPartial: true
	issueEvents: [
		#QE & {id: "PRONTO-1", at: "2026-12-05T00:00:00Z", from: "backlog", to: "ready"},
		#QE & {id: "PRONTO-1", at: "2026-12-05T00:10:00Z", from: "ready", to: "implementing"},
		#QE & {id: "PRONTO-1", at: "2026-12-05T00:20:00Z", from: "implementing", to: "review"},
		#QE & {id: "PRONTO-1", at: "2026-12-05T01:00:00Z", from: "review", to: "merged"},
	]
	prEvents: [
		#PE & {id: "bsoneca/pronto#1", at: "2026-12-05T00:20:00Z", from: null, to: "checking", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#1", at: "2026-12-05T01:00:00Z", from: "checking", to: "merged", facts: {round: 0}},
	]
	links: {"bsoneca/pronto#1": {keys: ["PRONTO-1"], apps: ["brawl-chess"]}}
}

// --- PRONTO-3133: one lead-time rule. The snapshot's lead figures and the what-if's observed ones are the same figures over the same issues, whichever parameter is asked. ---
cases: {
	"whatif: the snapshot's lead figures (the stages, Ready to merge and Ready to release by p50, n and open) and the issues behind them are the what-if's observed ones, on every fixture and for each of the four parameters": {suite: "devflow", steps: [
		for fx in [_wFix, _wOldFix, _wLateFix, _wFixEarly] for spec in [{param: "gap", value: 180}, {param: "rounds", value: 0}, {param: "fixFirst", value: false}] for step in [{call: "queue.snapshotVsWhatIf", args: [fx, spec], holds: {same: true, diffs: []}}] {step},
		for fx in [_wSlotFix, _wOldSlotFix, _wQFix, _wImplFix] for step in [{call: "queue.snapshotVsWhatIf", args: [fx, {param: "slots", lane: "engineer", value: 2}], holds: {same: true, diffs: []}}] {step},
		{call: "queue.snapshotVsWhatIf", args: [_wLateFix, {param: "gap", value: 240}], holds: {same: true, keys: ["PRONTO-1"]}, why: "the waiting issue is in both, open in both"},
		{call: "queue.snapshotVsWhatIf", args: [_wOldFix, {param: "gap", value: 180}], holds: {keys: ["PRONTO-1"]}, why: "PRONTO-0 merged before the window is in neither"},
		{call: "queue.snapshotVsWhatIf", args: [_wNoRel, {param: "rounds", value: 0}], holds: {same: true}, why: "with the releases not read both say the same"},
		{call: "queue.snapshotVsWhatIf", args: [_wNoPr, {param: "gap", value: 60}], holds: {same: true}, why: "and with the pull requests not read"},
	]}
	"whatif: the same figures on 60 seeded made-up reads (issues in every state, with and without a pull request or an app, waiting, Live, released) for gap, rounds, slots and fixFirst": {suite: "devflow", steps: [
		{call: "queue.leadFuzz", args: [60], expect: {trials: 60, failures: []}},
	]}
	"whatif: a what-if with an issue waiting for a release is the same whatever the order the events are read in": {suite: "devflow", steps: [
		{call: "queue.whatIfSameReversed", args: [_wLateFix, {param: "gap", value: 240}], expect: true},
		{call: "queue.whatIfSameReversed", args: [_wFixEarly, {param: "gap", value: 300}], expect: true},
		{call: "queue.whatIfSameReversed", args: [_wImplFix, {param: "slots", lane: "engineer", value: 1}], expect: true},
		{call: "queue.whatIfSameReversed", args: [_wLateFix, {param: "fixFirst", value: false}], expect: true},
	]}
	"whatif: missing follows the figures a parameter shows: Ready to merge and the PR stage need the board only, Ready to release the board, the pull requests and the release lines": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNoRel, {param: "rounds", value: 0}], holds: {missing: ["releaseLines"]}, why: "rounds shows Ready to release too"},
		{call: "queue.whatIfFrom", args: [_wNoPr, {param: "gap", value: 60}], holds: {missing: ["pullRequests"]}},
		{call: "queue.whatIfFrom", args: [{now: _wFix.now, days: 7, runs: _wFix.runs}, {param: "gap", value: 180}], holds: {missing: ["board"]}},
	]}
}

// --- PRONTO-3133, second pass. ---
_wRoundsWithheld: "values withheld: the pull requests were not read in full, so what rounds would change for this figure is not known"

// Nine issues, each Ready 10:00, Implementing 11:00, Review 12:00 and merged 18:00 on 12-01, each with a pull request: checking from 12:00, a Codex fix of round 1 from 13:00 to 16:00 (3 h), the recheck from 16:00 to 17:00 (1 h),
// green, merged 18:00; and a released run of brawl-chess from 19:00 to 20:00. rounds=0 takes out the fix and the recheck: each pull request merges at 14:00.
_nineN: list.Range(41, 50, 1)
_nineIssue: [for n in _nineN for step in [
	{at: "2026-12-01T10:00:00Z", from: "backlog", to: "ready"},
	{at: "2026-12-01T11:00:00Z", from: "ready", to: "implementing"},
	{at: "2026-12-01T12:00:00Z", from: "implementing", to: "review"},
	{at: "2026-12-01T18:00:00Z", from: "review", to: "merged"},
] {#QE & step & {id: "PRONTO-\(n)"}}]
_ninePr: [for n in _nineN for step in [
	{at: "2026-12-01T12:00:00Z", from: null, to: "checking", facts: {round: 0}},
	{at: "2026-12-01T13:00:00Z", from: "checking", to: "codex-fix", facts: {round: 1}},
	{at: "2026-12-01T16:00:00Z", from: "codex-fix", to: "checking", facts: {round: 1}},
	{at: "2026-12-01T17:00:00Z", from: "checking", to: "green", facts: {round: 1}},
	{at: "2026-12-01T18:00:00Z", from: "green", to: "merged", facts: {round: 1}},
] {#PE & step & {id: "bsoneca/pronto#\(n)"}}]
_nineRuns: "brawl-chess": [_wRel & {started: "2026-12-01T19:00:00.000Z", ended: "2026-12-01T20:00:00.000Z", commit: "99999999"}]
_wNine: {now: "2026-12-06T00:00:00Z", days: 7, runs: _nineRuns, issueEvents: _nineIssue, prEvents: _ninePr, links: {for n in _nineN {"bsoneca/pronto#\(n)": {keys: ["PRONTO-\(n)"], apps: ["brawl-chess"]}}}}
// None of the pull requests read (the list failed), and 2 of the 9 read (the budget ran out).
_wNineNone: {now: _wNine.now, days: 7, runs: _nineRuns, issueEvents: _nineIssue, prEvents: [], links: {}, prRead: false, prPartial: true}
_wNineSome: {now: _wNine.now, days: 7, runs: _nineRuns, issueEvents: _nineIssue, prEvents: [for e in _ninePr if e.id == "bsoneca/pronto#41" || e.id == "bsoneca/pronto#42" {e}], links: {"bsoneca/pronto#41": _wNine.links["bsoneca/pronto#41"], "bsoneca/pronto#42": _wNine.links["bsoneca/pronto#42"]}, prRead: true, prPartial: true}

// Three issues on 12-01, each merged at 10:00 with a pull request and released by the run of 11:00 to 12:00. 61 was made in Review (08:00), 62 in Implementing (07:00, Review 08:30), 63 went Ready 06:00, Implementing 07:00, Review 08:00.
_wEnter: {
	now:  "2026-12-06T00:00:00Z"
	days: 7
	runs: "brawl-chess": [_wRel & {started: "2026-12-01T11:00:00.000Z", ended: "2026-12-01T12:00:00.000Z", commit: "61616161"}]
	issueEvents: [
		#QE & {id: "PRONTO-61", at: "2026-12-01T08:00:00Z", from: null, to: "review"},
		#QE & {id: "PRONTO-61", at: "2026-12-01T10:00:00Z", from: "review", to: "merged"},
		#QE & {id: "PRONTO-62", at: "2026-12-01T07:00:00Z", from: null, to: "implementing"},
		#QE & {id: "PRONTO-62", at: "2026-12-01T08:30:00Z", from: "implementing", to: "review"},
		#QE & {id: "PRONTO-62", at: "2026-12-01T10:00:00Z", from: "review", to: "merged"},
		#QE & {id: "PRONTO-63", at: "2026-12-01T06:00:00Z", from: "backlog", to: "ready"},
		#QE & {id: "PRONTO-63", at: "2026-12-01T07:00:00Z", from: "ready", to: "implementing"},
		#QE & {id: "PRONTO-63", at: "2026-12-01T08:00:00Z", from: "implementing", to: "review"},
		#QE & {id: "PRONTO-63", at: "2026-12-01T10:00:00Z", from: "review", to: "merged"},
	]
	prEvents: [
		#PE & {id: "bsoneca/pronto#61", at: "2026-12-01T08:00:00Z", from: null, to: "checking", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#61", at: "2026-12-01T10:00:00Z", from: "checking", to: "merged", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#62", at: "2026-12-01T08:30:00Z", from: null, to: "checking", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#62", at: "2026-12-01T10:00:00Z", from: "checking", to: "merged", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#63", at: "2026-12-01T08:00:00Z", from: null, to: "checking", facts: {round: 0}},
		#PE & {id: "bsoneca/pronto#63", at: "2026-12-01T10:00:00Z", from: "checking", to: "merged", facts: {round: 0}},
	]
	links: {
		"bsoneca/pronto#61": {keys: ["PRONTO-61"], apps: ["brawl-chess"]}
		"bsoneca/pronto#62": {keys: ["PRONTO-62"], apps: ["brawl-chess"]}
		"bsoneca/pronto#63": {keys: ["PRONTO-63"], apps: ["brawl-chess"]}
	}
}

cases: {
	"whatif: a stage is a sample only for an issue that entered it, the same set on every side: of an issue made in Review, one made in Implementing and one that went through Ready, Ready has 1 sample, work 2 and the PR stage 3": {suite: "devflow", steps: [
		{call: "queue.leadOfFix", args: [_wEnter]}, {pick: ["stages.ready.count", "stages.ready.p50", "stages.work.count", "stages.work.p50", "stages.work.p85", "stages.pr.count", "stages.pr.p50"], expect: [1, 3600000, 2, 3600000, 5400000, 3, 7200000], why: "Ready: 63 an hour (06:00 to 07:00). Work: 63 an hour, 62 an hour and a half. PR: 2 h, 1.5 h, 2 h. Before: Ready n 3 with two zeros"},
		{call: "queue.issueSetCheck", args: [_wEnter, {param: "gap", value: 120}], holds: {cohort: ["PRONTO-61", "PRONTO-62", "PRONTO-63"], entered: {ready: ["PRONTO-63"], work: ["PRONTO-62", "PRONTO-63"], pr: ["PRONTO-61", "PRONTO-62", "PRONTO-63"]}, same: true, equalCohort: true}},
		{call: "queue.issueSetCheck", args: [_wEnter, {param: "rounds", value: 0}], holds: {same: true, equalCohort: true}},
		{call: "queue.snapshotVsWhatIf", args: [_wEnter, {param: "gap", value: 180}], holds: {same: true, diffs: []}},
		{call: "queue.snapshotVsWhatIf", args: [_wEnter, {param: "rounds", value: 0}], holds: {same: true, diffs: []}},
	]}
	"whatif: rounds=0 with all nine pull requests read moves every issue figure that rests on them: Ready to merge 8 h to 4 h, the PR stage 6 h to 2 h, the pull request 6 h to 2 h, Ready to release unchanged": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNine, {param: "rounds", value: 0}]},
		{keep: "r"},
		{pick: ["exact", "partial", "missing"], expect: [true, false, null]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "delta", "n", "say"]}, expect: [
			["prToMerge", 21600000, 7200000, -14400000, [9, 9], "p50 6.0h → 2.0h (-4.0h, n 9)"],
			["prStage", 21600000, 7200000, -14400000, [9, 9], "p50 6.0h → 2.0h (-4.0h, n 9)"],
			["readyToMerge", 28800000, 14400000, -14400000, [9, 9], "p50 8.0h → 4.0h (-4.0h, n 9)"],
			["readyToRelease", 36000000, 36000000, 0, [9, 9], "p50 10.0h → 10.0h (+0m, n 9)"],
		]},
	]}
	"whatif: rounds=0 with none of the pull requests read gives no what-if value for any issue figure: the observed value stays (the review and merged entries stand for the pull requests), the PR stage is n/a, and the delta is withheld": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNineNone, {param: "rounds", value: 0}]},
		{keep: "r"},
		{pick: ["exact", "partial", "missing"], expect: [true, true, ["pullRequests"]]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "delta", "n", "say"]}, expect: [
			["prToMerge", null, null, null, [0, 0], "n/a"],
			["prStage", null, null, null, [0, 0], "n/a"],
			["readyToMerge", 28800000, null, null, [9, 0], _wRoundsWithheld],
			["readyToRelease", null, null, null, [0, 0], "n/a"],
		], why: "before: readyToMerge 8.0h → 8.0h (+0m, n 9)"},
	]}
	"whatif: rounds=0 with 2 of the 9 pull requests read does not say +0m at full n: every issue figure's what-if is withheld, the observed one stays, and the pull request figure of the two read is still computed": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNineSome, {param: "rounds", value: 0}]},
		{keep: "r"},
		{pick: ["exact", "partial", "missing"], expect: [true, true, ["pullRequests"]]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "delta", "n", "say"]}, expect: [
			["prToMerge", 21600000, 7200000, null, [2, 2], "p50 6.0h → 2.0h (too few to compare (n 2, floor 7))"],
			["prStage", 21600000, null, null, [9, 0], _wRoundsWithheld],
			["readyToMerge", 28800000, null, null, [9, 0], _wRoundsWithheld],
			["readyToRelease", 36000000, null, null, [2, 0], _wRoundsWithheld],
		], why: "before: readyToMerge 8.0h → 8.0h (+0m, n 9), the 2 that moved lost among the 7 that could not"},
	]}
}

// --- PRONTO-3133, third pass: at today's value rounds moves nothing, so its figures are kept on a partial read. ---
// 8 of the 9 pull requests read.
_wNineEight: {now: _wNine.now, days: 7, runs: _nineRuns, issueEvents: _nineIssue, prEvents: [for e in _ninePr if e.id != "bsoneca/pronto#49" {e}], links: {for n in list.Range(41, 49, 1) {"bsoneca/pronto#\(n)": _wNine.links["bsoneca/pronto#\(n)"]}}, prRead: true, prPartial: true}

cases: {
	"whatif: rounds=none is today's policy: on a partial read (8 of 9 pull requests) every figure is kept with its change 0, and with none read the PR stage stays n/a": {suite: "devflow", steps: [
		{call: "queue.whatIfFrom", args: [_wNineEight, {param: "rounds", value: null}]},
		{keep: "r"},
		{pick: ["exact", "partial", "missing"], expect: [true, true, ["pullRequests"]]},
		{use: "r"},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "delta", "n", "say"]}, expect: [
			["prToMerge", 21600000, 21600000, 0, [8, 8], "p50 6.0h → 6.0h (+0m, n 8)"],
			["prStage", 21600000, 21600000, 0, [9, 9], "p50 6.0h → 6.0h (+0m, n 9)"],
			["readyToMerge", 28800000, 28800000, 0, [9, 9], "p50 8.0h → 8.0h (+0m, n 9)"],
			["readyToRelease", 36000000, 36000000, 0, [8, 8], "p50 10.0h → 10.0h (+0m, n 8)"],
		], why: "before: the what-if values and deltas were withheld (null) at today's value"},
		{call: "queue.whatIfFrom", args: [_wNineNone, {param: "rounds", value: null}]},
		{get: "figures"},
		{map: {pick: ["name", "observed", "whatif", "delta", "say"]}, expect: [
			["prToMerge", null, null, null, "n/a"],
			["prStage", null, null, null, "n/a"],
			["readyToMerge", 28800000, 28800000, 0, "p50 8.0h → 8.0h (+0m, n 9)"],
			["readyToRelease", null, null, null, "n/a"],
		]},
		{call: "queue.whatIfFrom", args: [_wNineEight, {param: "rounds", value: 0}]},
		{get: "figures.2.say", expect: _wRoundsWithheld, why: "a value other than today's is still withheld on a partial read"},
	]}
}
