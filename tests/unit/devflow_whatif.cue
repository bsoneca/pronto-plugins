// The what-ifs of change 4b (devflow/whatif.js, pure) on fixed fixtures: the release what-ifs (gap, fixFirst=off: a run's start moved through the loop's own machine), the
// queue's (slots: the Ready queue through flow.js nextReady) and the rounds' (the time of Codex rounds beyond n taken out), and `whatIfOf`, which runs each against today's
// policy first. The oracle comes first in each family: with today's value a simulator returns its input unchanged and `whatIfOf` says `exact`; only then do the cases with a new
// value check what moves, to the minute. Every time below is 2026-12-04 UTC unless it says another day.
package unit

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
		{get: "bounds", expect: {pinned: 3, latencyKept: 4, unread: 0, blocked: 0}},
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
cases: {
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
			["releaseRuns", 4, 4],
			["releaseRun", 2700000, 2700000],
			["waitingGap", 7200000, 7200000],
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
			["releaseRuns", 4, 4],
			["releaseRun", 2700000, 2700000],
			["waitingGap", 7200000, 10800000],
		]},
		{use: "r"},
		{get: "bounds", expect: {tickLag: 2, earlyKept: 1, lockBound: 1, durationsKept: 4}},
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
			["releaseRuns", 4, 4],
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
		{call: "whatif.parseWhatIf", args: ["gap=10"], expect: {specs: [{param: "gap", value: 10}]}},
		{call: "whatif.parseWhatIf", args: ["gap=1440"], expect: {specs: [{param: "gap", value: 1440}]}},
	]}
	"whatif: --whatif refuses a value out of range, an unknown lane or parameter, a parameter twice and none, naming the flag and never more of the text than letters and digits": {suite: "devflow", steps: [
		for t in [
			["gap=5", "^--whatif gap=5: a whole number of minutes, 10 to 1440$"],
			["gap=1441", "^--whatif gap=1441: "],
			["gap=1.5", "^--whatif gap=1\\.5: "],
			["gap=-1", "^--whatif gap=-1: "],
			["slots=x:3", "^--whatif slots=x:3: the lane is engineer, SRE, architect$"],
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
