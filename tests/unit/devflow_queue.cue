// The Ready queue (PRONTO-658; devflow/queue.ts, its pure rules in devflow/flow.js): Ready is first in,
// first out by when each issue became Ready, a bug at P1 or P0 jumps it, and there are no sprints, so no
// verb touches a cycle. `queue` is a fake Plane (tests/unit/devflow.js) that logs each write, its issues
// `{seq, state, module, priority, bug, ready, created, completed, moves}` and its clock `now`.
package unit

import "list"

// Two issues Done in the window of a week, each moved once.
_flowPair: {now: "2026-11-07T00:00:00Z", issues: [
	{seq: 1, state: "Done", module: "aprende", created: "2026-11-01T00:00:00Z", completed: "2026-11-05T12:00:00Z", updated: "2026-11-05T12:00:00Z", moves: [{state: "Done", at: "2026-11-05T12:00:00Z"}]},
	{seq: 2, state: "Done", module: "aprende", created: "2026-11-04T00:00:00Z", completed: "2026-11-06T12:00:00Z", updated: "2026-11-06T12:00:00Z", moves: [{state: "Done", at: "2026-11-06T12:00:00Z"}]},
]}

cases: {
	"a lane pulls a P1 bug first, then the oldest in Ready, and touches no cycle": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{cycles: [{name: "Sprint 8", issues: [3]}], issues: [
			{seq: 5, name: "fix crash", state: "Ready", module: "aprende", priority: "high", bug: true, ready: "2026-11-16T10:00:00Z"},
			{seq: 3, name: "old", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 2, name: "newer", state: "Ready", module: "aprende", ready: "2026-11-12T10:00:00Z"},
		]}, "engineer", 3]}, {pick: ["started", "writes"], expect: [
			["ACME-5", "ACME-3", "ACME-2"],
			["moveIssue ACME-5 Implementing", "comment i-acme-5", "moveIssue ACME-3 Implementing", "comment i-acme-3", "moveIssue ACME-2 Implementing", "comment i-acme-2"],
		], why: "an open Sprint 8 holds #3 and cycles() says so, but no verb reads or writes a cycle: the writes are the moves and their comments"
		},
	]}
	"priority and number do not order the queue: a later Ready issue never comes before an earlier one": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{issues: [
			{seq: 1, state: "Ready", module: "aprende", priority: "urgent", ready: "2026-11-15T10:00:00Z"},
			{seq: 9, state: "Ready", module: "aprende", priority: "low", ready: "2026-11-14T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-9", "ACME-1"]], why: "a P0 feature, and a P1 one, wait their turn; only a bug jumps"},
		{call: "queue.pulls", args: [{issues: [
			{seq: 1, state: "Ready", module: "aprende", priority: "high", ready: "2026-11-15T10:00:00Z"},
			{seq: 9, state: "Ready", module: "aprende", priority: "none", bug: true, ready: "2026-11-14T10:00:00Z"},
			{seq: 4, state: "Ready", module: "aprende", priority: "high", bug: true, ready: "2026-11-16T10:00:00Z"},
		]}, "engineer", 3]}, {pick: ["started"], expect: [["ACME-4", "ACME-9", "ACME-1"]], why: "a bug that is not P1 does not jump either"},
	]}
	"an issue is as old as its latest move into Ready, else as when it was made": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{issues: [
			{seq: 7, state: "Ready", module: "aprende", created: "2026-11-14T10:00:00Z"},
			{seq: 4, state: "Ready", module: "aprende", created: "2026-11-13T10:00:00Z"},
			{seq: 6, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-13T12:00:00Z"},
			{seq: 8, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-02T10:00:00Z", moves: [{state: "Ready", at: "2026-11-15T10:00:00Z"}]},
		]}, "engineer", 4]}, {pick: ["started"], expect: [["ACME-4", "ACME-6", "ACME-7", "ACME-8"]], why: "7 and 4 were made in Ready; 8 went back to Ready on the 15th, and queues from there"},
	]}
	"order filed: the oldest filed first, whenever each became Ready, and moving into Ready again changes nothing (PRONTO-1538)": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{order: "filed", issues: [
			{seq: 9, state: "Ready", module: "aprende", created: "2026-11-14T10:00:00Z", ready: "2026-11-14T10:00:00Z"},
			{seq: 5, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-15T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-5", "ACME-9"]], why: "a new ask made Ready first sorts after the older issue made Ready later"},
		{call: "queue.pulls", args: [{issues: [
			{seq: 9, state: "Ready", module: "aprende", created: "2026-11-14T10:00:00Z", ready: "2026-11-14T10:00:00Z"},
			{seq: 5, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-15T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-9", "ACME-5"]], why: "the default order, ready, is the old one: first into Ready first"},
		{call: "queue.pulls", args: [{order: "filed", issues: [
			{seq: 5, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-10T10:00:00Z", moves: [{state: "Ready", at: "2026-11-20T10:00:00Z"}]},
			{seq: 6, state: "Ready", module: "aprende", created: "2026-11-05T10:00:00Z", ready: "2026-11-12T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-5", "ACME-6"]], why: "5 went back into Ready on the 20th and keeps its place"},
		{call: "queue.pulls", args: [{order: "ready", issues: [
			{seq: 5, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-10T10:00:00Z", moves: [{state: "Ready", at: "2026-11-20T10:00:00Z"}]},
			{seq: 6, state: "Ready", module: "aprende", created: "2026-11-05T10:00:00Z", ready: "2026-11-12T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-6", "ACME-5"]], why: "order ready: the same issues, the latest move into Ready decides"},
	]}
	"order filed: a design's children sort at their umbrella's place when queue.childrenAtUmbrella is on, at their own when it is off": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: true, issues: [
			{seq: 2, name: "design", state: "Done", module: "design", created: "2026-11-02T10:00:00Z"},
			{seq: 3, state: "Ready", module: "aprende", created: "2026-11-03T10:00:00Z", ready: "2026-11-03T10:00:00Z"},
			{seq: 10, state: "Ready", module: "aprende", created: "2026-11-20T10:00:00Z", ready: "2026-11-20T10:00:00Z", parent: 2},
			{seq: 9, state: "Ready", module: "aprende", created: "2026-11-21T10:00:00Z", ready: "2026-11-21T10:00:00Z", parent: 2},
		]}, "engineer", 3]}, {pick: ["started"], expect: [["ACME-9", "ACME-10", "ACME-3"]], why: "both children sort at the umbrella's creation, before 3 which was filed after it; the siblings by number"},
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: false, issues: [
			{seq: 2, name: "design", state: "Done", module: "design", created: "2026-11-02T10:00:00Z"},
			{seq: 3, state: "Ready", module: "aprende", created: "2026-11-03T10:00:00Z", ready: "2026-11-03T10:00:00Z"},
			{seq: 10, state: "Ready", module: "aprende", created: "2026-11-20T10:00:00Z", ready: "2026-11-20T10:00:00Z", parent: 2},
			{seq: 9, state: "Ready", module: "aprende", created: "2026-11-21T10:00:00Z", ready: "2026-11-21T10:00:00Z", parent: 2},
		]}, "engineer", 3]}, {pick: ["started"], expect: [["ACME-3", "ACME-10", "ACME-9"]], why: "off: each child at its own creation"},
		{call: "queue.pulls", args: [{order: "ready", childrenAtUmbrella: true, issues: [
			{seq: 2, name: "design", state: "Done", module: "design", created: "2026-11-02T10:00:00Z"},
			{seq: 3, state: "Ready", module: "aprende", created: "2026-11-03T10:00:00Z", ready: "2026-11-03T10:00:00Z"},
			{seq: 10, state: "Ready", module: "aprende", created: "2026-11-20T10:00:00Z", ready: "2026-11-20T10:00:00Z", parent: 2},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-3", "ACME-10"]], why: "inheritance is read in order filed alone"},
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: true, issues: [
			{seq: 8, name: "design b", state: "Done", module: "design", created: "2026-11-02T10:00:00Z"},
			{seq: 7, name: "design a", state: "Done", module: "design", created: "2026-11-02T10:00:00Z"},
			{seq: 5, state: "Ready", module: "aprende", created: "2026-11-20T10:00:00Z", ready: "2026-11-20T10:00:00Z", parent: 8},
			{seq: 6, state: "Ready", module: "aprende", created: "2026-11-21T10:00:00Z", ready: "2026-11-21T10:00:00Z", parent: 7},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-6", "ACME-5"]], why: "umbrellas filed at the same moment: the umbrella's number decides, not the child's (5 before 6)"},
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: true, issues: [
			{seq: 3, state: "Ready", module: "aprende", created: "2026-11-03T10:00:00Z", ready: "2026-11-03T10:00:00Z"},
			{seq: 10, state: "Ready", module: "aprende", created: "2026-11-20T10:00:00Z", ready: "2026-11-20T10:00:00Z", parent: 2},
			{seq: 2, name: "design", state: "Ready", module: "aprende", created: "2026-11-02T10:00:00Z", ready: "2026-11-22T10:00:00Z"},
			{seq: 9, state: "Ready", module: "aprende", created: "2026-11-21T10:00:00Z", ready: "2026-11-21T10:00:00Z", parent: 2},
		]}, "engineer", 4]}, {pick: ["started"], expect: [["ACME-2", "ACME-9", "ACME-10", "ACME-3"]], why: "the umbrella itself in Ready: it first, then its children by number, then the next filed"},
		{call: "queue.pulls", args: [{order: "filed", issues: [{seq: 1, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "engineer", 1]}, {pick: ["error", "writes"], expect: ["ACME-1 is Ready but the board gives no creation time to file it by", []], why: "order filed cannot place an undated issue: an error, not a silent last place"},
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: true, issues: [
			{seq: 2, name: "design", state: "Done", module: "design"},
			{seq: 9, state: "Ready", module: "aprende", created: "2026-11-21T10:00:00Z", ready: "2026-11-21T10:00:00Z", parent: 2},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-9"]], why: "an umbrella with no creation time: the child's own"},
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: true, issues: [
			{seq: 3, state: "Ready", module: "aprende", created: "2026-11-03T10:00:00Z", ready: "2026-11-21T10:00:00Z"},
			{seq: 7, state: "Ready", module: "aprende", created: "2026-11-04T10:00:00Z", ready: "2026-11-21T10:00:00Z", parent: 99},
			{seq: 4, state: "Ready", module: "aprende", created: "2026-11-05T10:00:00Z", ready: "2026-11-21T10:00:00Z"},
		]}, "engineer", 3]}, {pick: ["started"], expect: [["ACME-3", "ACME-7", "ACME-4"]], why: "a parent the board did not list: the child's own creation"},
	]}
	"order filed: a bug at P0 or P1 still jumps, a P0's first, and queue.jump says which priorities jump": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{order: "filed", issues: [
			{seq: 1, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-01T10:00:00Z"},
			{seq: 5, state: "Ready", module: "aprende", priority: "high", bug: true, created: "2026-11-19T10:00:00Z", ready: "2026-11-19T10:00:00Z"},
			{seq: 6, state: "Ready", module: "aprende", priority: "urgent", bug: true, created: "2026-11-20T10:00:00Z", ready: "2026-11-20T10:00:00Z"},
		]}, "engineer", 3]}, {pick: ["started"], expect: [["ACME-6", "ACME-5", "ACME-1"]], why: "the P0 bug, the P1 bug, then the oldest filed"},
		{call: "queue.pulls", args: [{order: "filed", jump: ["P0"], issues: [
			{seq: 1, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-01T10:00:00Z"},
			{seq: 5, state: "Ready", module: "aprende", priority: "high", bug: true, created: "2026-11-19T10:00:00Z", ready: "2026-11-19T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-1", "ACME-5"]], why: "the flow lists P0 alone: a P1 bug waits its turn"},
		{call: "queue.pulls", args: [{order: "filed", jump: ["P2"], issues: [
			{seq: 1, state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-01T10:00:00Z"},
			{seq: 5, state: "Ready", module: "aprende", priority: "medium", bug: true, created: "2026-11-19T10:00:00Z", ready: "2026-11-19T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-5", "ACME-1"]], why: "the flow lists P2: a P2 bug jumps"},
	]}
	"a lane pulls its own issues only, and none when its slots are busy": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{modules: ["aprende", "infra"], issues: [{seq: 1, state: "Ready", module: "infra", ready: "2026-11-10T10:00:00Z"}]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["empty"], []], why: "an infra issue is an SRE's"},
		{call: "queue.pulls", args: [{modules: ["aprende", "infra"], issues: [{seq: 1, state: "Ready", module: "infra", ready: "2026-11-10T10:00:00Z"}]}, "SRE", 1]}, {pick: ["started"], expect: [["ACME-1"]]},
		{call: "queue.pulls", args: [{team: {engineers: 1, sre: 1, architect: 1, product: 1}, issues: [
			{seq: 1, state: "Implementing", module: "aprende"},
			{seq: 2, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["waits"], []], why: "the one engineer slot is busy"},
	]}
	"the engineer lane keeps its reserved slots for features, and the feature lane pulls only a feature": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{team: {engineers: 3, sre: 1, architect: 1, product: 1, featureEngineers: 1}, issues: [
			{seq: 1, state: "Implementing", module: "aprende"},
			{seq: 2, state: "Implementing", module: "aprende"},
			{seq: 3, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 4, state: "Ready", module: "aprende", feature: true, ready: "2026-11-11T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-4"]], why: "the engineer lane passes the older bug-or-chore issue, whose slot is kept for features, and takes the feature"},
		{call: "queue.pulls", args: [{team: {engineers: 3, sre: 1, architect: 1, product: 1, featureEngineers: 1}, issues: [
			{seq: 1, state: "Implementing", module: "aprende"},
			{seq: 2, state: "Implementing", module: "aprende"},
			{seq: 3, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 9, state: "Backlog", module: "aprende", feature: true},
		]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["waits"], []], why: "no feature is Ready: the last slot stays free for one (a feature in the Backlog gives the board its label)"},
		{call: "queue.pulls", args: [{issues: [
			{seq: 3, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 4, state: "Ready", module: "aprende", feature: true, ready: "2026-11-11T10:00:00Z"},
		]}, "feature", 1]}, {pick: ["started"], expect: [["ACME-4"]], why: "the older issue is not a feature"},
	]}
	"a team of one engineer never reserves its only slot for features": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{team: {engineers: 1, sre: 1, architect: 1, product: 1}, issues: [
			{seq: 3, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 9, state: "Backlog", module: "aprende", feature: true},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-3"]], why: "three reserved of one engineer is none: a bug or chore still starts"},
	]}
	"status lists each lane's queue in pull order with ages, and flags what starves": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", starvingDays: 3, issues: [
			{seq: 1, name: "busy", state: "Implementing", module: "aprende"},
			{seq: 3, name: "old thing", state: "Ready", module: "aprende", ready: "2026-11-13T12:00:00Z"},
			{seq: 8, name: "new thing", state: "Ready", module: "aprende", ready: "2026-11-17T12:00:00Z"},
			{seq: 5, name: "fix crash", state: "Ready", module: "aprende", priority: "high", bug: true, ready: "2026-11-16T15:00:00Z"},
			{seq: 10, name: "refine me", state: "Refine", module: "aprende"},
			{seq: 11, name: "parked", state: "Backlog"},
		]}]}, {pick: ["0.json.queue.engineer.0.key", "0.json.queue.engineer.1.key", "0.json.queue.engineer.2.key", "0.json.starving", "0.lines"], expect: [
			"ACME-5", "ACME-3", "ACME-8",
			[{key: "ACME-3", age: "4d"}],
			[
				"1 of 6 engineer slots busy (ACME-1), 0 of 1 SRE slots busy, 0 of 1 architect slots busy",
				"queue order: ready, jump: P0/P1 bugs",
				"  ready to pull, engineer: ACME-5 fix crash (P1 bug, 1d); ACME-3 old thing (4d); ACME-8 new thing (3h)",
				"  ready to pull, SRE: none",
				"  ready to pull, architect: none",
				"starving: ACME-3 Ready 4d (over 3d)",
				"stuck: ACME-1 Implementing 16d, no PR, no commits",
				"merged: 0 today, 0 in 7 days; days before today by completed_at",
				"  open, Refine: ACME-10 refine me",
				"  open, Implementing: ACME-1 busy",
				"backlog: 1",
				"Suggestions waiting on the owner: 0",
				"Approved, to file: 0",
			],
		]},
	]}
	"nothing starves while every Ready issue is younger than starvingDays": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", starvingDays: 5, issues: [{seq: 3, state: "Ready", module: "aprende", ready: "2026-11-13T12:00:00Z"}]}]}, {pick: ["0.json.starving"], expect: [[]]},
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", starvingDays: 3, issues: [{seq: 3, state: "Ready", module: "aprende", ready: "2026-11-14T15:00:00Z"}]}]}, {pick: ["0.json.starving"], expect: [[]], why: "exactly 3 days is not over 3"},
	]}
	"status counts merges by the day each merged, not by completed_at, which a later flip rewrites": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", issues: [
			{seq: 1, state: "Merged", module: "aprende", completed: "2026-11-17T12:00:00Z"},
			{seq: 2, state: "Merged", module: "aprende", completed: "2026-11-16T20:00:00Z"},
			{seq: 3, state: "Live", module: "aprende", completed: "2026-11-12T12:00:00Z"},
			{seq: 4, state: "Done", module: "aprende", completed: "2026-11-17T14:00:00Z", moves: [{state: "Merged", at: "2026-11-10T10:00:00Z"}, {state: "Done", at: "2026-11-17T14:00:00Z"}]},
			{seq: 5, state: "Done", module: "aprende", completed: "2026-11-05T14:00:00Z"},
			{seq: 6, state: "Done", module: "aprende", completed: "2026-11-17T13:00:00Z", moves: [{state: "Merged", at: "2026-11-10T10:00:00Z"}, {state: "Review", at: "2026-11-14T10:00:00Z"}, {state: "Merged", at: "2026-11-15T10:00:00Z"}, {state: "Done", at: "2026-11-17T13:00:00Z"}]},
		]}]}, {pick: ["0.json.merged", "0.writes"], expect: [{today: 1, week: 4, byDay: [{day: "2026-11-17", count: 1}, {day: "2026-11-16", count: 1}, {day: "2026-11-15", count: 1}, {day: "2026-11-12", count: 1}]}, []], why: "4 merged on the 10th and was flipped Done today: not this week's; 6 was sent back and merged again on the 15th; 5 is older than a week"},
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", issues: [{seq: 1, state: "Merged", module: "aprende", completed: "2026-11-17T12:00:00Z"}]}]}, {pick: ["0.lines.5"], expect: ["merged: 1 today, 1 in 7 days (2026-11-17 1); days before today by completed_at"], why: "the line names the window queue.mergedDays sets"},
	]}
	"a Ready issue the board cannot date, or whose moves cannot be read, is an error and nothing is written": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{issues: [{seq: 1, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}], failMoves: true}, "engineer", 1]}, {pick: ["started", "error", "writes"], expect: [[], "plane GET activities: 500", []]},
		{call: "queue.pulls", args: [{issues: [{seq: 1, state: "Ready", module: "aprende"}]}, "engineer", 1]}, {pick: ["error", "writes"], expect: ["ACME-1 is Ready but the board gives neither a move into Ready nor a creation time", []], why: "no silent place in the queue"},
	]}
	"a P0 starts past a full lane, a P0 bug before a P1 bug, and a claim another session made first is passed over": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{team: {engineers: 1, sre: 1, architect: 1, product: 1}, issues: [
			{seq: 1, state: "Implementing", module: "aprende"},
			{seq: 2, name: "p1 bug", state: "Ready", module: "aprende", priority: "high", bug: true, ready: "2026-11-10T10:00:00Z"},
			{seq: 3, name: "p0 feature", state: "Ready", module: "aprende", priority: "urgent", ready: "2026-11-16T10:00:00Z"},
			{seq: 4, name: "p3", state: "Ready", module: "aprende", priority: "low", ready: "2026-11-11T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["ACME-3"], ["moveIssue ACME-3 Implementing", "comment i-acme-3"]], why: "the lane is full: the P1 bug waits, the P3 is not tried, the P0 feature starts past the slots"},
		{call: "queue.pulls", args: [{team: {engineers: 1, sre: 1, architect: 1, product: 1}, issues: [
			{seq: 1, state: "Implementing", module: "aprende"},
			{seq: 2, name: "p1 bug", state: "Ready", module: "aprende", priority: "high", bug: true, ready: "2026-11-10T10:00:00Z"},
			{seq: 3, name: "p0 bug", state: "Ready", module: "aprende", priority: "urgent", bug: true, ready: "2026-11-16T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-3"]], why: "a P0 bug that became Ready after a P1 bug still goes first, and past the full lane"},
		{call: "queue.pulls", args: [{issues: [
			{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z", comments: [{html: "<p>claim aaaaaaaa-other</p>", at: "2026-11-17T14:59:00Z"}]},
			{seq: 3, name: "next", state: "Ready", module: "aprende", ready: "2026-11-11T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-3"]], why: "another session's claim on the head issue is earlier than ours: it keeps it, and the pull starts the next"},
		{call: "queue.pulls", args: [{issues: [
			{seq: 6, state: "Ready", module: "aprende", ready: "2026-11-13T12:00:00Z"},
			{seq: 4, state: "Ready", module: "aprende", ready: "2026-11-13T12:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-4", "ACME-6"]], why: "the same Ready time: the number decides"},
	]}
	"a direct start of an on-hold Ready issue writes nothing and says so, claimed or not": {suite: "devflow", steps: [
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "held head", state: "Ready", module: "aprende", hold: true, ready: "2026-11-10T10:00:00Z"}]}, "ACME-2"]}, {pick: ["outcome", "message", "writes"], expect: ["waits", "ACME-2 is on hold: lift the on-hold label first", []]},
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "held head", state: "Ready", module: "aprende", hold: true, ready: "2026-11-10T10:00:00Z"}]}, "ACME-2", true]}, {pick: ["outcome", "writes"], expect: ["waits", []]},
	]}
	"the queue skips an on-hold issue and status lists it; lifting the label returns it to its place (the owner, 2026-12-04)": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{issues: [
			{seq: 2, name: "held head", state: "Ready", module: "aprende", hold: true, ready: "2026-11-10T10:00:00Z"},
			{seq: 3, name: "next", state: "Ready", module: "aprende", ready: "2026-11-11T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started", "writes"], expect: [["ACME-3", "empty"], ["moveIssue ACME-3 Implementing", "comment i-acme-3"]], why: "the older issue is on hold: only the other is pulled, and the held one is never started"},
		{call: "queue.pulls", args: [{issues: [
			{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 3, name: "next", state: "Ready", module: "aprende", ready: "2026-11-11T10:00:00Z"},
			{seq: 9, name: "held elsewhere", state: "Backlog", module: "aprende", hold: true},
		]}, "engineer", 2]}, {pick: ["started"], expect: [["ACME-2", "ACME-3"]], why: "the label exists on the board but is on no Ready issue: the order is as it was, and lifted, the issue is back at its place"},
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", issues: [
			{seq: 2, name: "held head", state: "Ready", module: "aprende", hold: true, ready: "2026-11-10T10:00:00Z"},
			{seq: 3, name: "next", state: "Ready", module: "aprende", ready: "2026-11-17T12:00:00Z"},
			{seq: 4, name: "held too", state: "Ready", module: "aprende", hold: true, ready: "2026-11-11T10:00:00Z"},
		]}]}, {pick: ["0.json.queue.engineer.length", "0.json.queue.engineer.0.key", "0.json.starving", "0.json.held", "0.lines.1", "0.lines.2", "0.lines.5"], expect: [
			1, "ACME-3", [], ["ACME-2", "ACME-4"],
			"queue order: ready, jump: P0/P1 bugs",
			"  ready to pull, engineer: ACME-3 next (3h)",
			"held: ACME-2, ACME-4",
		], why: "a held issue is no part of the queue and never starves, but status says it waits, in the order of the board"
		},
		{call: "queue.statusRuns", args: [{order: "filed", childrenAtUmbrella: true, jump: ["P0"], issues: [{seq: 3, state: "Ready", module: "aprende", created: "2026-11-03T10:00:00Z", ready: "2026-11-03T10:00:00Z"}]}]}, {pick: ["0.lines.1"], expect: ["queue order: filed (children at umbrella), jump: P0 bugs"], why: "status prints the order in force"},
	]}
	"status reads merges from completed_at, and the history only of what was completed today": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", issues: [
			{seq: 1, state: "Done", module: "aprende", completed: "2026-11-14T10:00:00Z", moves: [{state: "Merged", at: "2026-11-10T10:00:00Z"}, {state: "Done", at: "2026-11-14T10:00:00Z"}]},
		]}]}, {pick: ["0.json.merged"], expect: [{today: 0, week: 1, byDay: [{day: "2026-11-14", count: 1}]}], why: "before today the flip's day is the one counted: a day or days late, said on the line, and no history read"},
	]}
	"status stays within a few requests whatever the number of issues: its history reads are kept, and only today's are made": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{issues: list.FlattenN([
			[for n in list.Range(1, 6, 1) {seq: n, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}],
			[for n in list.Range(100, 140, 1) {seq: n, state: "Done", module: "aprende", completed: "2026-11-15T10:00:00Z"}],
			[{seq: 200, state: "Done", module: "aprende", completed: "2026-11-17T12:00:00Z", moves: [{state: "Merged", at: "2026-11-17T11:00:00Z"}, {state: "Done", at: "2026-11-17T12:00:00Z"}]}],
		], 1)
		}, 2]}, {pick: ["0.requests", "0.activity", "1.requests", "1.activity", "1.json.merged.week"], expect: [13, 6, 6, 0, 41], why: "every request counted, the inbox's too: cold has 5 Ready issues' activity reads, today's one Done issue's, and its claim read (it completed within the day, a session may have just left it); warm has none"},
		{call: "queue.statusRuns", args: [{issues: list.FlattenN([
			[for n in list.Range(1, 61, 1) {seq: n, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}],
			[for n in list.Range(100, 400, 1) {seq: n, state: "Done", module: "aprende", completed: "2026-11-15T10:00:00Z"}],
		], 1)
		}, 2]}, {pick: ["1.requests", "1.activity", "1.json.merged.week"], expect: [6, 0, 300], why: "60 Ready and 300 merged issues: a warm status makes the same requests"},
	]}
	"status prints each phase in order, says a failed one, and exits with its failures": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{failMoves: true, failLinks: true, issues: [
			{seq: 1, name: "busy", state: "Implementing", module: "aprende"},
			{seq: 3, name: "old", state: "Ready", module: "aprende", ready: "2026-11-13T12:00:00Z"},
		]}, 1]}, {pick: ["0.failures", "0.lines", "0.json.queue", "0.json.starving", "0.json.stuck", "0.json.merged.week", "0.json.slots.engineer.on"], expect: [
			2,
			[
				"1 of 6 engineer slots busy (ACME-1), 0 of 1 SRE slots busy, 0 of 1 architect slots busy",
				"ready to pull: unavailable (plane GET activities: 500)",
				"stuck: unavailable (plane GET links: 500)",
				"merged: 0 today, 0 in 7 days; days before today by completed_at",
				"  open, Implementing: ACME-1 busy",
				"backlog: 0",
				"Suggestions waiting on the owner: 0",
				"Approved, to file: 0",
			],
			{unavailable: "ready to pull: unavailable (plane GET activities: 500)"},
			{unavailable: "ready to pull: unavailable (plane GET activities: 500)"},
			{unavailable: "stuck: unavailable (plane GET links: 500)"},
			0,
			["ACME-1"],
		], why: "the ready and stuck phases fail, the rest still print, the JSON carries {unavailable} where they failed, and a board's links error is not read as 'no pull request'"
		},
	]}
	"a Ready issue that leaves Ready and returns is read again, once, and queues from its new time": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{nows: ["2026-11-17T15:00:00Z", "2026-11-17T15:00:00Z", "2026-11-17T15:00:00Z", "2026-11-17T15:00:00Z"], touches: [
			{after: 1, seq: 3, state: "Implementing", updated: "2026-11-17T10:00:00Z"},
			{after: 2, seq: 3, state: "Ready", updated: "2026-11-17T13:00:00Z", move: {state: "Ready", at: "2026-11-17T13:00:00Z"}},
		], issues: [
			{seq: 3, name: "old", state: "Ready", module: "aprende", ready: "2026-11-13T12:00:00Z", updated: "2026-11-13T12:00:00Z"},
		]}, 4]}, {pick: ["0.activity", "0.json.queue.engineer.0.readyAt", "1.activity", "2.activity", "3.activity", "3.json.queue.engineer.0.readyAt"], expect: [
			1, "2026-11-13T12:00:00.000Z", 0, 0, 1, "2026-11-17T13:00:00.000Z",
		], why: "read once; kept while unchanged; the issue is Implementing, then Ready again with a new updated_at: one new read and its new Ready time"
		},
	]}
	"an issue's merge day is kept, so it stays on the day it was counted exactly": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{nows: ["2026-11-16T22:00:00Z", "2026-11-17T15:00:00Z"], issues: [
			{seq: 1, state: "Done", module: "aprende", completed: "2026-11-16T20:00:00Z", moves: [{state: "Merged", at: "2026-11-14T10:00:00Z"}, {state: "Done", at: "2026-11-16T20:00:00Z"}]},
		]}, 2]}, {pick: ["0.activity", "0.json.merged.byDay", "1.activity", "1.json.merged.byDay"], expect: [
			1, [{day: "2026-11-14", count: 1}], 0, [{day: "2026-11-14", count: 1}],
		], why: "completed today on the 16th: its history is read, it merged on the 14th; the next day it is yesterday's and the kept answer still holds"
		},
	]}
	"status counts every request, the links of each held issue and the inbox's too": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 1, state: "Implementing", module: "aprende"}, {seq: 2, state: "Implementing", module: "aprende"}, {seq: 3, state: "Review", module: "aprende"},
		]}, 1]}, {pick: ["0.links", "0.requests"], expect: [3, 12], why: "the issue list, states, modules, labels, the inbox's states and issues, 3 links reads and 3 claim reads (the two Implementing issues and the Review one)"},
	]}
	"a direct start of an issue already Implementing answers started and writes nothing, however full its lane (a retried start after a partial move, PRONTO-3639)": {suite: "devflow", steps: [
		{call: "queue.starts", args: [{issues: [for n in [2, 3, 4, 5, 6, 7] {seq: n, name: "work \(n)", state: "Implementing", module: "aprende"}]}, "ACME-2"]}, {pick: ["outcome", "message", "writes"], expect: ["started", "ACME-2 is already Implementing", []]},
	]}
	"a claiming start of an issue already Implementing is a safe retry for the session that holds it and lost for any other (PRONTO-3642)": {suite: "devflow", steps: [
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "mine", state: "Implementing", module: "aprende", comments: [{html: "<p>Ready → Implementing: engineer slot 1 of 6 (claim aaaaaaaa-0001 by factory-run1)</p>", at: "2026-11-16T09:00:00Z"}]}]}, "ACME-2", true, "factory-run1"]}, {pick: ["outcome", "writes"], expect: ["started", []], why: "the claim comment names this session: a start asked again after a cut answers started and writes nothing"},
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "theirs", state: "Implementing", module: "aprende", comments: [{html: "<p>Ready → Implementing: engineer slot 1 of 6 (claim aaaaaaaa-0001 by local_x)</p>", at: "2026-11-16T09:00:00Z"}]}]}, "ACME-2", true, "factory-run1"]}, {pick: ["outcome", "writes"], expect: ["lost", []], why: "another session holds it"},
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "ACME-2", true, "factory-run1"]}, {pick: ["outcome", "said"], expect: ["started", ["<p>Ready → Implementing: engineer slot 1 of 6 (claim nonce-aaaa by factory-run1)</p>"]], why: "a Ready issue moves and writes its claim as before"},
	]}
	"a claim names the session, status shows who holds each key, and a start by hand names it too (PRONTO-2778)": {suite: "devflow", steps: [
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "ACME-2", true, "local_x"]}, {pick: ["outcome", "said"], expect: ["started", ["<p>Ready → Implementing: engineer slot 1 of 6 (claim nonce-aaaa by local_x)</p>"]]},
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "ACME-2", false, "local_x"]}, {pick: ["outcome", "said"], expect: ["started", ["<p>Ready → Implementing: engineer slot 1 of 6 (claim nonce-aaaa by local_x)</p>"]], why: "a start by hand names its session too, without racing"},
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "ACME-2", true]}, {pick: ["said"], expect: [["<p>Ready → Implementing: engineer slot 1 of 6 (claim nonce-aaaa)</p>"]], why: "no session: the claim is as it was"},
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "ACME-2", false]}, {pick: ["said"], expect: [["<p>Ready → Implementing: engineer slot 1 of 6 (claim nonce-aaaa)</p>"]], why: "a start by hand always writes its claim, named or not: status reads who holds a key from it"},
		{call: "queue.starts", args: [{issues: [{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "ACME-2", false, "x</p><b>"]}, {pick: ["error", "writes"], expect: ["a session id is letters, digits, _ . - (at most 64), not \"x</p><b>\"", []], why: "a session id is written into a comment: only a plain id is taken, and nothing is written"},
		{call: "queue.pulls", args: [{issues: [{seq: 2, name: "head", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"}]}, "engineer", 1, "local_x"]}, {pick: ["started", "said"], expect: [["ACME-2"], ["<p>Ready → Implementing: engineer slot 1 of 6 (claim nonce-aaaa by local_x)</p>"]], why: "a pull names its session in its claim"},
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 1, name: "mine", state: "Implementing", module: "aprende", comments: [{html: "<p>Ready → Implementing: engineer slot 1 of 6 (claim aaaaaaaa-0001 by local_x)</p>", at: "2026-11-17T09:00:00Z"}]},
			{seq: 2, name: "by hand", state: "Implementing", module: "aprende"},
		]}, 2]}, {pick: ["0.lines.0", "0.json.holders", "0.reads", "1.reads"], expect: [
			"2 of 6 engineer slots busy (ACME-1 (local_x), ACME-2), 0 of 1 SRE slots busy, 0 of 1 architect slots busy",
			{"ACME-1": "local_x", "ACME-2": null},
			2, 0,
		], why: "the slots line names the session of a key whose claim names one; a key started by hand has none; each issue's comments are read once and kept while it is unchanged"
		},
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 1, name: "just started", state: "Implementing", module: "aprende", updated: "2026-11-17T14:55:00Z"},
			{seq: 2, name: "started long ago", state: "Implementing", module: "aprende", updated: "2026-11-17T08:00:00Z"},
		]}, 2]}, {pick: ["0.reads", "1.reads"], expect: [2, 1], why: "no claim is read yet for an issue that changed minutes ago (its claim comment follows its move): that empty answer is not kept, the older issue's is"},
	]}
	"a session whose last key is in review or done and holds no Implementing key is idle, and status pairs it with the head of its lane's queue (PRONTO-2778)": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 2, name: "in review", state: "Review", module: "aprende", updated: "2026-11-17T10:00:00Z", moves: [{state: "Review", at: "2026-11-17T10:00:00Z"}], comments: [{html: "<p>Ready → Implementing (claim aaaaaaaa-0002 by local_y)</p>", at: "2026-11-17T10:00:00Z"}]},
			{seq: 3, name: "head", state: "Ready", module: "aprende", ready: "2026-11-17T10:00:00Z"},
			{seq: 4, name: "second", state: "Ready", module: "aprende", ready: "2026-11-17T11:00:00Z"},
		]}, 1]}, {pick: ["0.lines.5", "0.json.idle"], expect: ["idle: local_y (ACME-2 in Review) → next ACME-3", [{session: "local_y", key: "ACME-2", role: "review", lane: "engineer", next: "ACME-3"}]], why: "the line follows the queues' lines, and the json carries the same"},
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 2, name: "in review", state: "Review", module: "aprende", updated: "2026-11-17T14:00:00Z", moves: [{state: "Review", at: "2026-11-17T14:00:00Z"}], comments: [{html: "<p>(claim aaaaaaaa-0002 by local_y)</p>", at: "2026-11-14T10:00:00Z"}]},
			{seq: 3, name: "head", state: "Ready", module: "aprende", ready: "2026-11-17T10:00:00Z"},
		]}, 1]}, {pick: ["0.lines.5", "0.json.idle.0.next"], expect: ["idle: local_y (ACME-2 in Review) → next ACME-3", "ACME-3"], why: "claimed three days ago, its pull request opened an hour ago: the session is idle from when the key entered Review, not from the claim"},
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 2, name: "in review", state: "Review", module: "aprende", updated: "2026-11-14T14:00:00Z", moves: [{state: "Review", at: "2026-11-14T14:00:00Z"}], comments: [{html: "<p>(claim aaaaaaaa-0002 by local_y)</p>", at: "2026-11-14T10:00:00Z"}]},
		]}, 1]}, {pick: ["0.json.idle"], expect: [[]], why: "in Review for three days with a claim as old: the session is gone, not idle"},
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 2, name: "in review", state: "Review", module: "aprende", updated: "2026-11-17T10:00:00Z", moves: [{state: "Review", at: "2026-11-17T10:00:00Z"}], comments: [{html: "<p>(claim aaaaaaaa-0002 by local_y)</p>", at: "2026-11-17T09:00:00Z"}]},
			{seq: 3, name: "head", state: "Ready"},
		]}, 1]}, {pick: ["0.lines.1", "0.lines.2", "0.json.idle.0.next"], expect: ["ready to pull: unavailable (ACME-3 is Ready but the board gives neither a move into Ready nor a creation time)", "idle: local_y (ACME-2 in Review) → queue unavailable", null], why: "a queue that could not be read is not an empty one: the idle line says so"},
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 5, name: "in review", state: "Review", module: "aprende", comments: [{html: "<p>(claim aaaaaaaa-0005 by local_z)</p>", at: "2026-11-16T10:00:00Z"}]},
			{seq: 6, name: "building", state: "Implementing", module: "aprende", comments: [{html: "<p>(claim aaaaaaaa-0006 by local_z)</p>", at: "2026-11-17T10:00:00Z"}]},
			{seq: 3, name: "head", state: "Ready", module: "aprende", ready: "2026-11-14T15:00:00Z"},
		]}, 1]}, {pick: ["0.json.idle", "0.lines.0"], expect: [[], "1 of 6 engineer slots busy (ACME-6 (local_z)), 0 of 1 SRE slots busy, 0 of 1 architect slots busy"], why: "a session with an Implementing key is not idle, whatever its Review key"},
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 7, name: "done", state: "Done", module: "aprende", completed: "2026-11-17T09:00:00Z", comments: [{html: "<p>(claim aaaaaaaa-0007 by local_w)</p>", at: "2026-11-16T10:00:00Z"}]},
			{seq: 8, name: "old done", state: "Done", module: "aprende", completed: "2026-11-15T09:00:00Z", comments: [{html: "<p>(claim aaaaaaaa-0008 by local_v)</p>", at: "2026-11-14T10:00:00Z"}]},
		]}, 1]}, {pick: ["0.lines.5", "0.json.idle", "0.reads"], expect: ["idle: local_w (ACME-7 in Done) → nothing Ready", [{session: "local_w", key: "ACME-7", role: "done", lane: "engineer", next: null}], 1], why: "an empty queue says so; a Done issue of the last day counts, one older is not read at all"},
		{call: "queue.statusRuns", args: [{flowLine: {line: "flow 7d: lead p50 2.1d p85 5.0d · throughput 3.4/day · efficiency 31% · biggest wait: merged (38%)", at: "2026-11-15T15:00:00Z"}, issues: [
			{seq: 3, name: "head", state: "Ready", module: "aprende", ready: "2026-11-17T10:00:00Z"},
		]}, 1]}, {pick: ["0.lines.7", "0.json.flow", "0.requests"], expect: ["flow 7d: lead p50 2.1d p85 5.0d · throughput 3.4/day · efficiency 31% · biggest wait: merged (38%) (read 2d ago)", {line: "flow 7d: lead p50 2.1d p85 5.0d · throughput 3.4/day · efficiency 31% · biggest wait: merged (38%)", at: "2026-11-15T15:00:00Z"}, 7], why: "status prints the last flow summary with its age and makes no board call for it: the 7 requests are the six of a status and the one Ready issue's activity"},
	]}
	"flow keeps a read made before `from` was kept (it reads only to and at), and paces the reads it makes": {suite: "devflow", steps: [
		{call: "queue.flowRuns", args: [_flowPair, 7, 1, {kept: {"moves:i-acme-1@2026-11-05T12:00:00Z": "[{\"to\":\"s-acme-Done\",\"at\":\"2026-11-05T12:00:00Z\"}]", "moves:i-acme-2@2026-11-06T12:00:00Z": "[{\"to\":\"s-acme-Done\",\"at\":\"2026-11-06T12:00:00Z\"}]"}, paceMs: 1000}]},
		{pick: ["0.activity", "0.sleeps"], expect: [0, []], why: "both kept entries lack from: flow keeps them"},
		{call: "queue.flowRuns", args: [_flowPair, 7, 1, {paceMs: 1000}]},
		{pick: ["0.activity", "0.sleeps"], expect: [2, [1000]], why: "two cold reads start 1000 ms apart"},
	]}
	"flow reads the issues completed in the window, counts each stage, keeps its reads, and lists every move (PRONTO-2778)": {suite: "devflow", steps: [
		{call: "queue.flowRuns", args: [{now: "2026-11-07T00:00:00Z", issues: [
			{seq: 1, state: "Done", module: "aprende", created: "2026-11-01T00:00:00Z", completed: "2026-11-05T12:00:00Z", updated: "2026-11-05T12:00:00Z", moves: [
				{state: "Ready", at: "2026-11-01T12:00:00Z"}, {state: "Implementing", at: "2026-11-02T00:00:00Z"}, {state: "Review", at: "2026-11-03T00:00:00Z"}, {state: "Merged", at: "2026-11-03T12:00:00Z"}, {state: "Done", at: "2026-11-05T12:00:00Z"},
			]},
			{seq: 2, state: "Done", module: "aprende", created: "2026-11-04T00:00:00Z", completed: "2026-11-06T12:00:00Z", updated: "2026-11-06T12:00:00Z", moves: [
				{state: "Refine", at: "2026-11-04T00:00:00Z"}, {state: "Ready", at: "2026-11-04T06:00:00Z"}, {state: "Implementing", at: "2026-11-04T12:00:00Z"}, {state: "Review", at: "2026-11-05T12:00:00Z"}, {state: "Merged", at: "2026-11-06T00:00:00Z"}, {state: "Done", at: "2026-11-06T12:00:00Z"},
			]},
			{seq: 3, state: "Done", module: "aprende", created: "2026-10-01T00:00:00Z", completed: "2026-10-05T00:00:00Z", updated: "2026-10-05T00:00:00Z", moves: [{state: "Done", at: "2026-10-05T00:00:00Z"}]},
			{seq: 4, state: "Implementing", module: "aprende", created: "2026-11-01T00:00:00Z", updated: "2026-11-06T00:00:00Z", moves: [{state: "Implementing", at: "2026-11-06T00:00:00Z"}]},
		]}, 7, 2]}, {pick: ["0.lines", "1.lines.0", "0.activity", "1.activity", "0.stats.count", "0.transitions.0", "0.transitions.9"], expect: [
			[
				"flow 7d: lead p50 2.5d p85 4.5d · throughput 0.286/day · efficiency 32% · biggest wait: merged (36%)",
				"  refine (work): p50 0.3d p85 0.3d, 4% of time",
				"  implementing (work): p50 1.0d p85 1.0d, 29% of time",
				"  backlog (wait): p50 0.5d p85 0.5d, 7% of time",
				"  ready (wait): p50 0.3d p85 0.5d, 11% of time",
				"  review (wait): p50 0.5d p85 0.5d, 14% of time",
				"  merged (wait): p50 0.5d p85 2.0d, 36% of time",
				"  live (wait): p50 0.0d p85 0.0d, 0% of time",
			],
			"flow 7d: lead p50 2.5d p85 4.5d · throughput 0.286/day · efficiency 32% · biggest wait: merged (36%)",
			2, 0, 2,
			{key: "ACME-1", from: null, to: "Ready", at: "2026-11-01T12:00:00Z"},
			{key: "ACME-2", from: "Review", to: "Merged", at: "2026-11-06T00:00:00Z"},
		], why: "only the two issues completed in the window count (3 is October's, 4 is not done); the second run reads no history; transitions are every move of the counted issues, by state name"
		},
		{call: "queue.flowRuns", args: [{now: "2026-11-07T00:00:00Z", issues: []}, 7]}, {pick: ["0.lines", "0.stats.lead", "0.transitions"], expect: [["flow 7d: nothing reached Merged, Live or Done"], null, []], why: "nothing completed is said so, never a zero lead time"},
	]}
	"flow lists the open issues in each wait state with when they entered it, the second run reading no history again (PRONTO-2786)": {suite: "devflow", steps: [
		{call: "queue.flowRuns", args: [{now: "2026-11-07T00:00:00Z", issues: [
			{seq: 1, state: "Review", module: "aprende", created: "2026-11-01T00:00:00Z", updated: "2026-11-05T00:00:00Z", moves: [{state: "Ready", at: "2026-11-01T12:00:00Z"}, {state: "Implementing", at: "2026-11-02T00:00:00Z"}, {state: "Review", at: "2026-11-04T00:00:00Z"}, {state: "Implementing", at: "2026-11-04T12:00:00Z"}, {state: "Review", at: "2026-11-05T00:00:00Z"}]},
			{seq: 2, state: "Ready", module: "aprende", created: "2026-11-02T00:00:00Z", updated: "2026-11-03T00:00:00Z", moves: [{state: "Ready", at: "2026-11-02T06:00:00Z"}]},
			{seq: 3, state: "Implementing", module: "aprende", created: "2026-11-02T00:00:00Z", updated: "2026-11-03T00:00:00Z", moves: [{state: "Implementing", at: "2026-11-03T00:00:00Z"}]},
		]}, 7, 2]}, {pick: ["0.waiting", "0.activity", "1.activity"], expect: [
			[{key: "ACME-2", state: "Ready", role: "ready", since: "2026-11-02T06:00:00Z"}, {key: "ACME-1", state: "Review", role: "review", since: "2026-11-05T00:00:00Z"}],
			2, 0,
		], why: "an issue in Review again since its latest move into it; Implementing is work, not listed; the cache keeps the second run from reading"
		},
	]}
	"file puts a bug where its priority says and joins no cycle": {suite: "devflow", steps: [
		{call: "queue.filed", args: [{}, {title: "crash", app: "aprende", bug: true, priority: "P1"}]}, {pick: ["key", "state", "module", "madeState", "priority", "labels.length", "writes"], expect: [
			"ACME-100", "Refine", "aprende", "Refine", "high", 1,
			["createLabel bug", "createIssue crash", "addToModule aprende"],
		], why: "no cycles, cycleIssues, addToCycle or createCycle call, though a Sprint cycle may be open"
		},
		{call: "queue.filed", args: [{}, {title: "ui", app: "aprende", bug: true, priority: "P3"}]}, {pick: ["state", "priority"], expect: ["Backlog", "low"]},
		{call: "queue.filed", args: [{}, {title: "idea", app: "aprende"}]}, {pick: ["state", "priority", "labels.length", "writes"], expect: ["Backlog", "none", 0, ["createIssue idea", "addToModule aprende"]]},
		{call: "queue.filed", args: [{}, {title: "idea", app: "nope"}]}, {pick: ["module", "writes"], expect: [null, ["createIssue idea"]]},
	]}
	"file --parent files the issue already linked to its umbrella, and an umbrella the board lacks is refused before anything is filed (PRONTO-1543)": {suite: "devflow", steps: [
		{call: "queue.filed", args: [{issues: [{seq: 7, name: "umbrella", state: "Ready", module: "aprende"}]}, {title: "part", app: "aprende", parent: "ACME-7"}]}, {pick: ["key", "parent", "writes"], expect: ["ACME-101", "i-acme-7", ["createIssue part", "addToModule aprende"]], why: "the made issue carries the umbrella's id, as Plane's parent field takes it"},
		{call: "queue.filed", args: [{issues: [{seq: 7, name: "umbrella", state: "Ready", module: "aprende"}]}, {title: "part", app: "aprende"}]}, {pick: ["parent"], expect: [null], why: "without --parent the issue has none"},
		{call: "queue.filed", args: [{issues: [{seq: 7, name: "umbrella", state: "Ready", module: "aprende"}]}, {title: "orphan", app: "aprende", bug: true, parent: "ACME-99"}]}, {pick: ["refused", "writes"], expect: ["--parent ACME-99: plane GET /workspaces/acme/issues/ACME-99/: 404 {\"detail\":\"Not found.\"}", []], why: "no such umbrella: nothing is created, not the issue, not its bug label or module (the lookup comes before the label)"},
		{call: "queue.filed", args: [{kind: "github-projects", issues: [{seq: 7, name: "umbrella", state: "Ready", module: "aprende"}]}, {title: "part", app: "aprende", bug: true, parent: "ACME-7"}]}, {pick: ["refused", "writes"], expect: ["--parent: this board keeps no parent link between issues", []], why: "a board without parent links refuses first: no bug label made, no issue, no module"},
		{call: "queue.filed", args: [{issues: [{seq: 7, name: "umbrella", state: "Ready", module: "aprende"}]}, {title: "part", app: "aprende", parent: ""}]}, {pick: ["refused", "writes"], expect: ["--parent : plane GET /workspaces/acme/issues//: 404 {\"detail\":\"Not found.\"}", []], why: "an empty parent is a parent asked for, never an unlinked issue"},
	]}
	"restore puts a Cancelled issue back to the state its own history says it left, and nothing else (PRONTO-2046)": {suite: "devflow", steps: [
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Implementing", from: "Ready", at: "2026-11-02T10:00:00Z"}, {state: "Review", from: "Implementing", at: "2026-11-03T10:00:00Z"},
			{state: "Merged", from: "Review", at: "2026-11-04T10:00:00Z"}, {state: "Done", from: "Merged", at: "2026-11-05T10:00:00Z"}, {state: "Cancelled", from: "Done", at: "2026-11-06T10:00:00Z"},
		]}]}, "ACME-4", "cancelled by hand"]}, {pick: ["state", "lines", "error", "said", "writes"], expect: [
			"Done", ["ACME-4 Cancelled → Done"], null, ["<p>Cancelled → Done: restored from its history: cancelled by hand</p>"], ["moveIssue ACME-4 Done", "comment i-acme-4"],
		], why: "a merged issue cancelled by mistake: the history says it was Done, and that is the evidence that puts it there"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Ready", from: "Backlog", at: "2026-11-02T10:00:00Z"}, {state: "Cancelled", from: "Ready", at: "2026-11-03T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "said"], expect: ["Ready", ["<p>Cancelled → Ready: restored from its history</p>"]], why: "any earlier state, not only a merged one"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Done", from: "Merged", at: "2026-11-02T10:00:00Z"}, {state: "Cancelled", from: "Done", at: "2026-11-03T10:00:00Z"},
			{state: "Ready", from: "Cancelled", at: "2026-11-04T10:00:00Z"}, {state: "Cancelled", from: "Ready", at: "2026-11-05T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "error"], expect: ["Ready", null], why: "cancelled twice: the last cancel decides, not the first"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Review", from: "Implementing", at: "2026-11-02T10:00:00Z"}, {state: "Cancelled", from: "Review", at: "2026-11-03T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "error"], expect: ["Review", null], why: "an issue never Done is never put to Done: restore goes back to where it was"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Implementing", from: "Ready", at: "2026-11-02T10:00:00Z"}, {state: "Cancelled", from: "Implementing", at: "2026-11-03T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "error", "writes"], expect: [
			"Cancelled", "ACME-4 is not restored: it was Implementing, and a slot is start's to give: move it Ready, then start it", [],
		], why: "Implementing holds a slot, and only start checks the cap"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Review", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Cancelled", from: "Implementing", at: "2026-11-02T10:00:00Z"}, {state: "Review", from: "Cancelled", at: "2026-11-03T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "error", "writes"], expect: ["Review", "ACME-4 is not restored: it is review, not cancelled", []], why: "an issue that is not Cancelled is left alone"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z"}]}, "ACME-4"]}, {pick: ["state", "error", "writes"], expect: [
			"Cancelled", "ACME-4 is not restored: its history names no state before it was cancelled", [],
		], why: "filed Cancelled: there is no earlier state to put back"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Merged", from: "Review", at: "2026-11-02T10:00:00Z"}, {state: "Done", from: "Merged", at: "2026-11-03T10:00:00Z"}, {state: "Cancelled", from: "Ready", at: "2026-11-05T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "error", "writes"], expect: [
			"Cancelled", "ACME-4 is not restored: its history disagrees with the board", [],
		], why: "a move was lost (Done to Ready is not in the history): the replay says Done, the cancel itself says it left Ready, so Done has no evidence"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Done", from: "Merged", at: "2026-11-02T10:00:00Z"}, {state: "Triage", from: "Done", at: "2026-11-03T10:00:00Z"}, {state: "Cancelled", from: "Triage", at: "2026-11-04T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "error", "writes"], expect: [
			"Cancelled", "ACME-4 is not restored: its history disagrees with the board", [],
		], why: "the cancel left a state the flow names no role for: the replay skips it and says Done, the cancel's own from is not Done"},
		{call: "queue.restored", args: [{issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Done", from: "Merged", at: "2026-11-02T10:00:00Z"}, {state: "Cancelled", from: "Done", at: "2026-11-03T10:00:00Z"},
			{state: "Ready", from: "Cancelled", at: "2026-11-04T10:00:00Z"}, {state: "Cancelled", from: "Ready", at: "not a time"},
		]}]}, "ACME-4"]}, {pick: ["state", "error", "writes"], expect: [
			"Cancelled", "ACME-4 is not restored: its history disagrees with the board", [],
		], why: "the last cancel's time does not parse, so the replay drops it and would restore the first cancel's Done"},
		{call: "queue.restored", args: [{failOnce: "comment", issues: [{seq: 4, name: "fix crash", state: "Cancelled", module: "aprende", created: "2026-11-01T10:00:00Z", moves: [
			{state: "Done", from: "Merged", at: "2026-11-02T10:00:00Z"}, {state: "Cancelled", from: "Done", at: "2026-11-03T10:00:00Z"},
		]}]}, "ACME-4"]}, {pick: ["state", "error", "lines", "writes"], expect: [
			"Done", null, ["ACME-4 Cancelled → Done", "warning: the comment was not written (comment failed once)"], ["moveIssue ACME-4 Done"],
		], why: "the move landed and the comment did not: say so and exit well, a rerun would refuse (it is no longer Cancelled)"},
	]}
	"wait links the merged pull request and moves an Implementing flagless issue to Merged, and refuses what no release would finish (PRONTO-1175)": {suite: "devflow", steps: [
		{call: "queue.waited", args: [{issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "aprende"}]}, "ACME-4", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "links", "lines", "error", "said", "writes"], expect: [
			"Merged", ["https://github.com/acme/repo/pull/9"], ["#4 Implementing → Merged", "ACME-4 holds no slot; its app's next release finishes it"], null,
			["<p>Implementing → Merged: #9 merged its fix under another issue (wait --pr)</p>"],
			["link i-acme-4 https://github.com/acme/repo/pull/9", "moveIssue ACME-4 Merged", "comment i-acme-4"],
		], why: "the fix merged under another issue's pull request: the issue is linked to it and moved as its own merge would have, and the release finishes it"},
		{call: "queue.waited", args: [{issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "aprende", links: ["https://github.com/acme/repo/pull/9"]}]}, "ACME-4", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "writes"], expect: ["Merged", ["moveIssue ACME-4 Merged", "comment i-acme-4"]], why: "a pull request already linked is not linked twice"},
		{call: "queue.waited", args: [{modules: ["aprende", "other"], issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "other"}]}, "ACME-4", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "error", "writes"], expect: [
			"Implementing", "ACME-4 does not wait: it is in no module release-cron releases, so no release would finish it", [],
		], why: "a module release-cron does not release: the merge would sit in Merged for ever"},
		{call: "queue.waited", args: [{modules: ["aprende", "other"], released: ["other"], issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "other"}]}, "ACME-4", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "error"], expect: ["Merged", null], why: "the flow's released modules say which, not the code"},
		{call: "queue.waited", args: [{modules: ["infra"], issues: [{seq: 4, name: "tune the node", state: "Implementing", module: "infra"}]}, "ACME-4", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "lines", "writes"], expect: ["Done", ["#4 Implementing → Done"], ["link i-acme-4 https://github.com/acme/repo/pull/9", "moveIssue ACME-4 Done", "comment i-acme-4"]], why: "an infra issue is Done at its merge"},
		{call: "queue.waited", args: [{modules: ["design"], issues: [{seq: 4, name: "design it", state: "Implementing", module: "design"}]}, "ACME-4", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "error"], expect: ["Done", null], why: "a design issue is Done at its merge"},
		{call: "queue.waited", args: [{modules: ["plugins"], released: [], issues: [{seq: 4, name: "plugin fix", state: "Implementing", module: "plugins"}]}, "ACME-4", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "error"], expect: ["Done", null], why: "a pronto-plugins pull request's issue is Done at its merge"},
		{call: "queue.waited", args: [{issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "aprende"}]}, "ACME-4", "https://github.com/acme/repo/pull/9", {merged: false}]}, {pick: ["state", "error", "writes"], expect: ["Implementing", "ACME-4 does not wait: #9 is not merged", []]},
		{call: "queue.waited", args: [{issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "aprende", links: ["https://github.com/acme/repo/pull/5"]}]}, "ACME-4", "https://github.com/acme/repo/pull/9", {open: ["https://github.com/acme/repo/pull/5"]}]}, {pick: ["state", "error", "writes"], expect: ["Implementing", "ACME-4 does not wait: it has an open pull request", []]},
		{call: "queue.waited", args: [{issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "aprende"}]}, "ACME-4", "https://github.com/acme/repo/pull/9", {repo: "other/thing"}]}, {pick: ["error", "writes"], expect: ["https://github.com/acme/repo/pull/9 is not a pull request of the repository this board serves", []]},
		{call: "queue.waited", args: [{issues: [{seq: 4, name: "fix crash", state: "Implementing", module: "aprende"}]}, "ACME-4", "https://github.com/acme/repo/pull/9", {repoError: "gh repo view: could not resolve to a Repository"}]}, {pick: ["state", "error", "writes"], expect: ["Implementing", "gh repo view: could not resolve to a Repository", []], why: "gh's own words, and nothing written, when the repository cannot be read"},
		{call: "queue.waited", args: [{issues: [{seq: 238, name: "Flip daily_notify on in aprende", state: "Implementing", module: "aprende"}]}, "ACME-238", "https://github.com/acme/repo/pull/9"]}, {pick: ["state", "labels.length", "lines", "said", "writes"], expect: [
			"Implementing", 1, ["ACME-238 waits for the release holding #9: it holds no slot until then"], ["<p>waits for the release holding #9</p>"], ["link i-acme-238 https://github.com/acme/repo/pull/9", "createLabel waits-release", "setLabels ACME-238 l-1", "comment i-acme-238"],
		], why: "a flip issue still waits for the release holding the fix, the label made on first use"},
	]}
	"status names an issue in Review whose pull request merged, with no read beyond the ones it makes for stuck (PRONTO-5039)": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{now: "2026-11-17T15:00:00Z", commit: "2026-11-17T14:00:00Z", issues: [
			{seq: 4, name: "merged under it", state: "Review", module: "aprende", updated: "2026-11-17T09:00:00Z", links: ["https://github.com/acme/app/pull/9"]},
			{seq: 5, name: "closed unmerged", state: "Review", module: "aprende", updated: "2026-11-17T09:00:00Z", links: ["https://github.com/acme/app/pull/10"]},
			{seq: 6, name: "merged, another open", state: "Review", module: "aprende", updated: "2026-11-17T09:00:00Z", links: ["https://github.com/acme/app/pull/11", "https://github.com/acme/app/pull/12"]},
			{seq: 8, name: "merged a minute ago", state: "Review", module: "aprende", updated: "2026-11-17T09:00:00Z", links: ["https://github.com/acme/app/pull/14"]},
			{seq: 7, name: "merged but implementing", state: "Implementing", module: "aprende", updated: "2026-11-17T09:00:00Z", links: ["https://github.com/acme/app/pull/13"]},
		], prRead: {
			"https://github.com/acme/app/pull/9": {read: true, pr: null, merged: "2026-11-17T13:00:00Z"},
			"https://github.com/acme/app/pull/10": {read: true, pr: null},
			"https://github.com/acme/app/pull/11": {read: true, pr: null, merged: "2026-11-17T13:00:00Z"},
			"https://github.com/acme/app/pull/12": {read: true, pr: {ci: "pass", auto: true}},
			"https://github.com/acme/app/pull/14": {read: true, pr: null, merged: "2026-11-17T14:59:00Z"},
			"https://github.com/acme/app/pull/13": {read: true, pr: null, merged: "2026-11-17T13:00:00Z"},
		}}]}, {pick: ["0.json.stuck", "0.links"], expect: [
			[{key: "ACME-4", state: "Review", age: "6h", why: "PR acme/app#9 merged, the board still says Review (the hook did not move it: re-run its job, or it was moved back by hand)"}],
			5,
		], why: "only ACME-4 is named: a closed one, one merged a minute ago (its hook is still on it), one with another open pull request, and an Implementing issue are not, and each issue's links are read once, as before"},
	]}
	"a flip issue waiting for its release holds no slot, is not stuck, and status lists it apart (PRONTO-666)": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{issues: [
			{seq: 1, name: "busy", state: "Implementing", module: "aprende"},
			{seq: 238, name: "Flip daily_notify on in brawl-chess", state: "Implementing", module: "aprende", wait: true, updated: "2026-11-14T15:00:00Z"},
		]}]}, {pick: ["0.lines.0", "0.lines.1", "0.json.stuck.length", "0.links", "0.json.waiting"], expect: [
			"1 of 6 engineer slots busy (ACME-1), 0 of 1 SRE slots busy, 0 of 1 architect slots busy",
			"waiting for release: ACME-238 3d",
			1, 1, [{key: "ACME-238", age: "3d"}],
		], why: "ACME-238 is not in the slots line, has no stuck line and its links were never read"
		},
		{call: "queue.pulls", args: [{team: {engineers: 1, sre: 1, architect: 1, product: 1}, issues: [
			{seq: 1, name: "Flip daily_notify on in brawl-chess", state: "Implementing", module: "aprende", wait: true},
			{seq: 2, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-2"]], why: "the one engineer slot is free: the waiting flip does not hold it"},
		{call: "queue.pulls", args: [{team: {engineers: 1, sre: 1, architect: 1, product: 1}, issues: [
			{seq: 1, name: "plain work", state: "Implementing", module: "aprende", wait: true},
			{seq: 2, state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["waits"]], why: "the label frees a flip issue's slot only"},
	]}
	"a pull reads a bounded number of requests whatever the queue's size: in filed order the list's own fields order it, and no activity is read": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: true, issues: list.Concat([
			[for n in list.Range(1, 501, 1) {seq: n, state: "Ready", module: "aprende", created: "2026-11-10T10:00:00Z", ready: "2026-11-10T10:00:00Z"}],
			[{seq: 600, name: "oldest", state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-12T10:00:00Z"}],
			[{seq: 601, name: "fix crash", state: "Ready", module: "aprende", priority: "high", bug: true, created: "2026-11-15T10:00:00Z", ready: "2026-11-15T10:00:00Z"}],
		])}, "engineer", 1]}, {pick: ["started", "requests", "activity"], expect: [["ACME-601"], 9, 0], why: "501 Ready issues and a P1 bug: the bug jumps and is the one pulled; the 9 requests are the context (states, modules, labels), the issue list, the claim (issue, issue list, move, comment, comments) and no activity read at all; before, 511 with 502 activity reads"},
		{call: "queue.pulls", args: [{order: "filed", childrenAtUmbrella: true, issues: list.Concat([
			[for n in list.Range(1, 501, 1) {seq: n, state: "Ready", module: "aprende", created: "2026-11-10T10:00:00Z", ready: "2026-11-10T10:00:00Z"}],
			[{seq: 600, name: "oldest", state: "Ready", module: "aprende", created: "2026-11-01T10:00:00Z", ready: "2026-11-12T10:00:00Z"}],
		])}, "engineer", 1]}, {pick: ["started", "requests", "activity"], expect: [["ACME-600"], 9, 0], why: "without a bug the oldest filed is pulled, and the cost is the same"},
	]}
	"the factory lane: routed issues are the factory's, `pull --lane factory` names the submit and moves nothing, and a routed issue starves back to the engineer": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x from aprende", state: "Ready", module: "aprende", ready: "2026-11-15T10:00:00Z"},
			{seq: 2, name: "plain work", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
		]}, "engineer", 2]}, {pick: ["started", "writes"], expect: [["ACME-2", "empty"], ["moveIssue ACME-2 Implementing", "comment i-acme-2"]], why: "the routed issue (2d in Ready, not starving) is the factory's: the engineer pull passes it over and takes the next; the second run finds nothing of the engineer's left"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x from aprende", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
			{seq: 2, name: "plain work", state: "Ready", module: "aprende", ready: "2026-11-15T10:00:00Z"},
		]}, "factory", 1]}, {pick: ["lines.0.0", "writes", "said"], expect: ["factory: ACME-1 Remove flag x from aprende (Ready 1d): run bin/pronto-factory substrate submit ACME-1 from pronto-plugins", [], []], why: "the head of the factory lane's Ready queue with its submit command; the board is untouched — the factory's own submit calls start"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Implementing", module: "aprende"},
			{seq: 2, name: "Retire flag y", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
		]}, "factory", 1]}, {pick: ["lines.0.0", "writes"], expect: ["factory: all 1 slots busy", []], why: "the one factory slot holds ACME-1: the next routed issue waits, and nothing is moved"},
		{call: "queue.pulls", args: [{factory: {lanes: 0, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
		]}, "factory", 1]}, {pick: ["lines.0.0", "writes"], expect: ["factory: off", []], why: "lanes 0, the schema's default: routing off, and the lane says so"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 2, name: "plain work", state: "Ready", module: "aprende", ready: "2026-11-11T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["ACME-1"], ["moveIssue ACME-1 Implementing", "comment i-acme-1"]], why: "routed 7d ago, past queue.starvingDays (3): the engineer pull takes it, and it holds the factory's one slot while it runs"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Implementing", module: "aprende"},
			{seq: 2, name: "Retire flag y", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 3, name: "plain work", state: "Ready", module: "aprende", ready: "2026-11-11T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "said"], expect: [["ACME-3"], ["<p>Ready → Implementing: engineer slot 1 of 6 (claim nonce-aaaa)</p>"]], why: "the starving routed issue's factory slot is busy: the engineer passes it over — its waits are the factory's, not the lane's — and takes its own"},
		{call: "queue.statusRuns", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
		]}]}, {pick: ["0.lines.0", "0.lines.5", "0.json.slots.factory.of", "0.json.queue.factory.0.key"], expect: [
			"0 of 6 engineer slots busy, 0 of 1 SRE slots busy, 0 of 1 architect slots busy, 0 of 1 factory slots busy",
			"  ready to pull, factory: ACME-1 Remove flag x (1d)",
			1, "ACME-1",
		], why: "status shows the factory lane like the others: its slots in the slots line and its Ready queue on its own line"},
	]}
	"the factory lane's edges: absent or 0 lanes change no engineer pull, starving is strictly past the days, idle engineers are offered what pull would give, and a waiting flip holds no factory slot": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-15T10:00:00Z"},
			{seq: 2, name: "plain work", state: "Ready", module: "other", ready: "2026-11-16T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "requests", "activity"], expect: [["ACME-1"], 11, 2], why: "no factory block: the baseline of the same board"},
		{call: "queue.pulls", args: [{factory: {lanes: 0, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-15T10:00:00Z"},
			{seq: 2, name: "plain work", state: "Ready", module: "other", ready: "2026-11-16T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "requests", "activity"], expect: [["ACME-1"], 11, 2], why: "lanes 0: the same issue, the same Plane requests and activity calls as without the block"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-14T15:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["empty"], []], why: "routed Ready exactly queue.starvingDays (3) ago: not starving, the factory's"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-14T14:59:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-1"]], why: "a minute past queue.starvingDays: starving, and the engineer takes it"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 1, name: "Remove flag x", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
			{seq: 2, name: "plain work", state: "Ready", module: "other", ready: "2026-11-16T11:00:00Z"},
			{seq: 3, name: "design work", state: "Ready", module: "design", ready: "2026-11-01T11:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "activity"], expect: [["ACME-2"], 2], why: "the engineer pull dates the engineer and factory lanes' Ready issues alone: the other lane's issue is never read"},
		{call: "queue.statusRuns", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 2, name: "Remove flag x", state: "Review", module: "aprende", updated: "2026-11-17T10:00:00Z", moves: [{state: "Review", at: "2026-11-17T10:00:00Z"}], comments: [{html: "<p>Ready → Implementing (claim aaaaaaaa-0002 by local_y)</p>", at: "2026-11-17T10:00:00Z"}]},
			{seq: 3, name: "Retire flag y", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
		]}, 1]}, {pick: ["0.json.idle.0.lane", "0.json.idle.0.next"], expect: ["engineer", null], why: "an engineer session that held a routed issue is an engineer's: a Ready routed issue that does not starve is not offered to it"},
		{call: "queue.statusRuns", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 2, name: "Remove flag x", state: "Review", module: "aprende", updated: "2026-11-17T10:00:00Z", moves: [{state: "Review", at: "2026-11-17T10:00:00Z"}], comments: [{html: "<p>Ready → Implementing (claim aaaaaaaa-0002 by local_y)</p>", at: "2026-11-17T10:00:00Z"}]},
			{seq: 3, name: "Retire flag y", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
			{seq: 4, name: "plain work", state: "Ready", module: "other", ready: "2026-11-16T11:00:00Z"},
		]}, 1]}, {pick: ["0.json.idle.0.next"], expect: ["ACME-4"], why: "its own lane's head"},
		{call: "queue.statusRuns", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 2, name: "Remove flag x", state: "Review", module: "aprende", updated: "2026-11-17T10:00:00Z", moves: [{state: "Review", at: "2026-11-17T10:00:00Z"}], comments: [{html: "<p>Ready → Implementing (claim aaaaaaaa-0002 by local_y)</p>", at: "2026-11-17T10:00:00Z"}]},
			{seq: 3, name: "Retire flag y", state: "Ready", module: "aprende", ready: "2026-11-10T10:00:00Z"},
			{seq: 4, name: "plain work", state: "Ready", module: "other", ready: "2026-11-16T11:00:00Z"},
		]}, 1]}, {pick: ["0.json.idle.0.next"], expect: ["ACME-3"], why: "a routed issue that starves is what the engineer pull would take first here, so it is what the idle line offers"},
		{call: "queue.statusRuns", args: [{factory: {lanes: 1, modules: ["aprende"]}, issues: [
			{seq: 2, name: "Remove flag x", state: "Review", module: "aprende", updated: "2026-11-17T10:00:00Z", moves: [{state: "Review", at: "2026-11-17T10:00:00Z"}], comments: [{html: "<p>Ready → Implementing (claim aaaaaaaa-0002 by factory-run1)</p>", at: "2026-11-17T10:00:00Z"}]},
			{seq: 3, name: "Retire flag y", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
			{seq: 4, name: "plain work", state: "Ready", module: "other", ready: "2026-11-16T11:00:00Z"},
		]}, 1]}, {pick: ["0.json.idle.0.lane", "0.json.idle.0.next"], expect: ["factory", "ACME-3"], why: "a factory-* session stays in the factory lane and is offered the factory queue's head"},
		{call: "queue.pulls", args: [{factory: {lanes: 1, modules: ["aprende"], titles: ["^Flip ", "^Retire flag "]}, issues: [
			{seq: 1, name: "Flip daily_notify on in brawl-chess", state: "Implementing", module: "aprende", wait: true},
			{seq: 2, name: "Retire flag y", state: "Ready", module: "aprende", ready: "2026-11-16T10:00:00Z"},
		]}, "factory", 1]}, {pick: ["lines.0.0"], expect: ["factory: ACME-2 Retire flag y (Ready 1d): run bin/pronto-factory substrate submit ACME-2 from pronto-plugins"], why: "a flip waiting for its release holds no slot (as start counts it): the factory lane is not busy"},
	]}
}

// `board.ts move <repo> <KEY> <State> [--why <text>]` (PRONTO-4365): an argument that is no state is a usage error (exit 2, nothing written, no stack trace) that names
// the states `move` sets; Review and the others are the hooks'. `queue.moveCli` runs it as a process on a fake Plane that logs each write.
cases: "move: a state is given after the key; there is no --to, and a stray or unknown word writes nothing": {suite: "devflow", steps: [
	{call: "queue.moveCli", args: [["--to", "In Review"]], holds: {code: 2, stdout: "", writes: []}, why: "the report that began this: --to is no flag of move, and its value was taken for a second state"},
	{get: "stderr", matches: "^move: needs a state after the key: move <repo> <KEY> <State> \\[--why <text>\\] \\(there is no --to\\); it sets Backlog, Refine, Ready or Cancelled\n$", why: "no stack trace: one line that says the syntax and the states"},
	{call: "queue.moveCli", args: [["Ready", "In Review"]], holds: {code: 2, stdout: "", writes: []}, why: "a word after the state that is no flag's value is refused, as the intents' flags refuse it"},
	{get: "stderr", matches: "^move: In Review is no flag: after the state only --why <text> and --if-claimed-by <session>\n$"},
	{call: "queue.moveCli", args: [["Ready", "--to", "In Review"]], holds: {code: 2, stdout: "", writes: []}, why: "a flag move does not read is refused, not ignored: the state would have been set and the --to dropped without a word"},
	{get: "stderr", matches: "^move: --to is no flag of move: after the state only --why <text> and --if-claimed-by <session>\\n$"},
	{call: "queue.moveCli", args: [["In Review"]], holds: {code: 2, stdout: "", writes: []}, why: "a name no state has: Review is the board's name for the state, so this is unknown, not hooks'"},
	{get: "stderr", matches: "^move: no state In Review; it sets Backlog, Refine, Ready or Cancelled\n$"},
	{call: "queue.moveCli", args: [["In_Review"]], holds: {code: 2, stdout: "", writes: []}},
	{get: "stderr", matches: "^move: no state In_Review; it sets Backlog, Refine, Ready or Cancelled\n$"},
	{call: "queue.moveCli", args: [["In%20Review"]], holds: {code: 2, stdout: "", writes: []}},
	{get: "stderr", matches: "^move: no state In%20Review; it sets Backlog, Refine, Ready or Cancelled\n$"},
	{call: "queue.moveCli", args: [["Review"]], holds: {code: 2, stdout: "", writes: []}, why: "the state a pull request's opening sets: the hooks' to set, said so, with what move does set"},
	{get: "stderr", matches: "^move: Review is the hooks' to set \\(a pull request, a release, a flip\\); an issue cancelled by mistake is put back by restore; it sets Backlog, Refine, Ready or Cancelled\n$"},
	{call: "queue.moveCli", args: [["review"]], holds: {code: 2, stdout: "", writes: []}, why: "the role's name is the same refusal"},
	{get: "stderr", matches: "^move: review is the hooks' to set \\(a pull request, a release, a flip\\); an issue cancelled by mistake is put back by restore; it sets Backlog, Refine, Ready or Cancelled\n$"},
]}

cases: "move: a state and a reason with a space in it reach the board whole": {suite: "devflow", steps: [
	{call: "queue.moveCli", args: [["Ready", "--why", "two words"]], holds: {code: 0, stdout: "PRONTO-1 Implementing → Ready\n"}},
	{get: "writes", expect: ["PATCH /workspaces/pronto/projects/p1/issues/i-1/ {\"state\":\"s-Ready\"}", "POST /workspaces/pronto/projects/p1/issues/i-1/comments/ {\"comment_html\":\"<p>Implementing → Ready: two words</p>\"}"], why: "the control: a state move does write, the state and the reason each one argument"},
]}

cases: "move: --if-claimed-by moves an issue still Implementing under that session and leaves one another session holds": {suite: "devflow", steps: [
	{call: "queue.moveCli", args: [["Ready", "--if-claimed-by", "s1", "--why", "released"]], holds: {code: 0, stdout: "PRONTO-1 Implementing → Ready\n"}},
	{get: "writes.0", expect: "PATCH /workspaces/pronto/projects/p1/issues/i-1/ {\"state\":\"s-Ready\"}", why: "the flag pull and the factory pass is accepted and the claim holds, so the issue moves"},
	{call: "queue.moveCli", args: [["Ready", "--if-claimed-by", "s2"]], holds: {code: 0, stdout: "PRONTO-1 not moved: it is Implementing, claimed by s1, not Implementing under s2\n", writes: []}, why: "another session's claim: not moved, nothing written"},
]}

cases: "move: a refused move needs no board token, so it says the usage line where there is none, and a state that is fine says there is no token": {suite: "devflow", steps: [
	{call: "queue.moveCli", args: [["--to", "In Review"], {noToken: true}], holds: {code: 2, stdout: "", writes: []}, why: "PRONTO-4365 review: the check ran after the board's token was looked for, so with none the refusal was `no board token`"},
	{get: "stderr", matches: "^move: needs a state after the key: .*it sets Backlog, Refine, Ready or Cancelled\n$"},
	{call: "queue.moveCli", args: [["Review"], {noToken: true}], holds: {code: 2, stdout: "", writes: []}},
	{get: "stderr", matches: "^move: Review is the hooks' to set .*it sets Backlog, Refine, Ready or Cancelled\n$"},
	{call: "queue.moveCli", args: [["Ready"], {noToken: true}], holds: {code: 2, stdout: "", writes: []}, why: "the control: a good move does look for the token, and this process has none"},
	{get: "stderr", matches: "^no board token: PLANE_TOKEN, or Secret Manager's"},
]}
