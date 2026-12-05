// The PR event log's replay (devflow/replay.js, schema devflow/events.cue) on fixed timelines: a timeline is what devflow/events.ts
// reduces GitHub's history of a pull request to (pushes with their check runs, labels, auto-merge, draft, base, merge and close
// events, each comment as its marker lines), and a replay gives one event for each change of the PR machine's state. The facts
// and the state of every instant are flow.js prFactsOf and prState's; these cases hold the replay to the order of states, to
// its being the same twice and whatever the order of the items, to what it leaves unknown, and to keeping no comment text.
package unit

import (
	"list"
	"strings"
	df "github.com/bsoneca/pronto-plugins/devflow"
)

_h1: strings.Repeat("1", 40)
_h2: strings.Repeat("2", 40)
_h3: strings.Repeat("3", 40)
_h4: strings.Repeat("4", 40)
_ha: strings.Repeat("a", 40)

// The four runs that decide a head: ci, gate and the two Codex reviews, all started at `s`, each ending at its own time (null: not
// finished), ci and the security review with the conclusion given.
#Runs: {
	s!:    string
	ci!:   string | null
	gate!: string | null
	sec!:  string | null
	prac!: string | null
	ciK:   *"SUCCESS" | string
	secK:  *"SUCCESS" | string
	out: [
		{name: "ci", startedAt: s, completedAt: ci, conclusion: ciK},
		{name: "gate", startedAt: s, completedAt: gate, conclusion: "SUCCESS"},
		{name: "review (security)", startedAt: s, completedAt: sec, conclusion: secK},
		{name: "review (practices)", startedAt: s, completedAt: prac, conclusion: "SUCCESS"},
	]
}

// A pull request of bsoneca/pronto as a timeline gives it, that departs from this.
_tl: {
	repo:       "bsoneca/pronto"
	n:          7
	readAt:     *"2026-12-05T00:00:00Z" | string
	updatedAt:  "2026-12-04T12:00:00Z"
	createdAt:  *"2026-12-04T10:00:00Z" | string
	author:     "bsoneca"
	crossRepo:  false
	leadMerges: false
	checks: {ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"]}
	head:    *_h4 | string
	isDraft: *false | bool
	base:    *"main" | string
	labels: *[] | [...string]
	armed: false
	files: {hashes: ["0a1b2c3d"], under: [{github: false}], total: 1}
	items: [...]
}

// The Codex comment, edited in place: its marker lines at each version.
_codex1: {at: "2026-12-04T10:12:30Z", kind: "comment", id: 1, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:12:30Z", marks: ["<!-- codex-review: security -->", "<!-- codex-state: round=1 -->", "- P2 `0d18d4eb:3`"]}
_codex2: {at: "2026-12-04T10:42:30Z", kind: "comment", id: 1, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:12:30Z", marks: ["<!-- codex-review: security -->", "<!-- codex-state: round=2 -->", "- P2 `0d18d4eb:3`"]}

// Codex round 1 and 2 each block a head, then ci fails a third, then the fourth is green and merges.
_round2: _tl & {items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, runs: (#Runs & {s: "2026-12-04T10:00:10Z", ci: "2026-12-04T10:15:00Z", gate: "2026-12-04T10:10:00Z", sec: "2026-12-04T10:12:00Z", prac: "2026-12-04T10:09:00Z", secK: "FAILURE"}).out},
	_codex1,
	{at: "2026-12-04T10:30:00Z", kind: "push", sha: _h2, runs: (#Runs & {s: "2026-12-04T10:30:10Z", ci: "2026-12-04T10:45:00Z", gate: "2026-12-04T10:40:00Z", sec: "2026-12-04T10:42:00Z", prac: "2026-12-04T10:35:00Z", secK: "FAILURE"}).out},
	_codex2,
	{at: "2026-12-04T11:00:00Z", kind: "push", sha: _h3, runs: (#Runs & {s: "2026-12-04T11:00:10Z", ci: "2026-12-04T11:20:00Z", gate: "2026-12-04T11:10:00Z", sec: "2026-12-04T11:12:00Z", prac: "2026-12-04T11:09:00Z", ciK: "FAILURE"}).out},
	{at: "2026-12-04T11:30:00Z", kind: "push", sha: _h4, runs: (#Runs & {s: "2026-12-04T11:30:10Z", ci: "2026-12-04T11:45:00Z", gate: "2026-12-04T11:40:00Z", sec: "2026-12-04T11:42:00Z", prac: "2026-12-04T11:39:00Z"}).out},
	{at: "2026-12-04T11:50:00Z", kind: "merge"},
	{at: "2026-12-04T11:50:00Z", kind: "close"},
]}

// The events of _round2, typed: the states in order, round 1 then 2, and what each says it could not know.
_round2Want: [...df.#PrEvent] & [
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:00:00.000Z", from: null, to: "checking", head: "11111111", facts: {ci: "none", round: 0}, unknown: ["conflict"], src: {kind: "push", ref: "11111111"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:15:00.000Z", from: "checking", to: "codex-fix", head: "11111111", facts: {ci: "success", gate: "success", codexSecurity: "block", round: 1}, unknown: ["conflict"], src: {kind: "check", ref: "ci"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:30:00.000Z", from: "codex-fix", to: "checking", head: "22222222", facts: {ci: "none", round: 1}, unknown: ["conflict"], src: {kind: "push", ref: "22222222"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:45:00.000Z", from: "checking", to: "codex-fix", head: "22222222", facts: {ci: "success", codexSecurity: "block", round: 2}, unknown: ["conflict"], src: {kind: "check", ref: "ci"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T11:00:00.000Z", from: "codex-fix", to: "checking", head: "33333333", facts: {ci: "none", round: 2}, unknown: ["conflict"], src: {kind: "push", ref: "33333333"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T11:20:00.000Z", from: "checking", to: "red", head: "33333333", facts: {ci: "failure", gate: "success", codexSecurity: "pass"}, unknown: ["conflict"], src: {kind: "check", ref: "ci"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T11:30:00.000Z", from: "red", to: "checking", head: "44444444", facts: {ci: "none"}, unknown: ["conflict"], src: {kind: "push", ref: "44444444"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T11:45:00.000Z", from: "checking", to: "green", head: "44444444", facts: {ci: "success", gate: "success", codexSecurity: "pass", codexPractices: "pass", greenMin: 0}, unknown: ["conflict"], src: {kind: "check", ref: "ci"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T11:50:00.000Z", from: "green", to: "merged", head: "44444444", facts: {merged: true, open: false}, src: {kind: "merge"}},
]

// Green at 10:00 and still not merged when the sixty-first minute comes: the machine's own greenMin deadline, crossed with no read after it.
_stuck: _tl & {createdAt: "2026-12-04T09:40:00Z", head: _h1, items: [
	{at: "2026-12-04T09:40:05Z", kind: "push", sha: _h1, runs: (#Runs & {s: "2026-12-04T09:41:00Z", ci: "2026-12-04T10:00:00Z", gate: "2026-12-04T09:55:00Z", sec: "2026-12-04T09:50:00Z", prac: "2026-12-04T09:50:00Z"}).out},
	{at: "2026-12-04T11:30:00Z", kind: "merge"},
]}

// Before the held marker was written a held pull request cannot be told from a green one; after it, it can.
_beforeHeld: _tl & {createdAt: "2026-11-10T09:40:00Z", readAt: "2026-11-10T10:30:00Z", head: _h1, items: [
	{at: "2026-11-10T09:40:05Z", kind: "push", sha: _h1, runs: (#Runs & {s: "2026-11-10T09:41:00Z", ci: "2026-11-10T10:00:00Z", gate: "2026-11-10T09:55:00Z", sec: "2026-11-10T09:50:00Z", prac: "2026-11-10T09:50:00Z"}).out},
]}
_afterHeld: _tl & {createdAt: "2026-12-01T09:40:00Z", readAt: "2026-12-02T00:00:00Z", head: _h1, items: [
	{at: "2026-12-01T09:40:05Z", kind: "push", sha: _h1, runs: (#Runs & {s: "2026-12-01T09:41:00Z", ci: "2026-12-01T10:00:00Z", gate: "2026-12-01T09:55:00Z", sec: "2026-12-01T09:50:00Z", prac: "2026-12-01T09:50:00Z"}).out},
	{at: "2026-12-01T10:05:00Z", kind: "comment", id: 3, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-01T10:05:00Z", marks: ["<!-- automerge: gate-changed-11111111 -->"]},
]}

// Each hold released: a label put on and taken off, a base changed to main, a draft made ready. The runs are still going.
_pending: (#Runs & {s: "2026-12-04T10:00:10Z", ci: null, gate: null, sec: null, prac: null}).out
_labelled: _tl & {head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, runs: _pending},
	{at: "2026-12-04T10:10:00Z", kind: "label", name: "no-automerge"},
	{at: "2026-12-04T10:20:00Z", kind: "unlabel", name: "no-automerge"},
]}
_stacked: _tl & {head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, runs: _pending},
	{at: "2026-12-04T10:10:00Z", kind: "base", from: "feat/base", to: "main"},
]}
_draft: _tl & {head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, runs: _pending},
	{at: "2026-12-04T10:10:00Z", kind: "ready"},
]}

// One pull request through every hold and out: a draft, labelled, stacked, then green and merged. A conflict is never recorded by GitHub's
// timeline, so it is unknown wherever it could have decided the state.
_tour: _tl & {createdAt: "2026-12-04T10:00:00Z", head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, runs: (#Runs & {s: "2026-12-04T10:30:10Z", ci: "2026-12-04T10:40:00Z", gate: "2026-12-04T10:35:00Z", sec: "2026-12-04T10:35:00Z", prac: "2026-12-04T10:35:00Z"}).out},
	{at: "2026-12-04T10:05:00Z", kind: "ready"},
	{at: "2026-12-04T10:10:00Z", kind: "label", name: "no-automerge"},
	{at: "2026-12-04T10:15:00Z", kind: "unlabel", name: "no-automerge"},
	{at: "2026-12-04T10:20:00Z", kind: "base", from: "main", to: "stack/x"},
	{at: "2026-12-04T10:25:00Z", kind: "base", from: "stack/x", to: "main"},
	{at: "2026-12-04T10:50:00Z", kind: "merge"},
]}

// A body with prose, every marker the machine reads, and the owner's own words under the settle marker.
_body: """
	Codex found issues; this prose must go.
	<!-- codex-review: security -->
	<!-- codex-state: head=abc round=2 -->
	- **P2** `correctness` `apps/x/y.ts:12` a long finding in prose
	- **P1** `z.ts:1` a P1 is no mark
	p2: PRONTO-5 security: apps/x/y.ts:12
	<!-- automerge: gate-changed-abcdef01 -->
	<!-- opus-review: \(_ha) code=pass security=n/a -->
	<!-- owner-ask: held-file \(_ha) -->
	<!-- owner-yes: held-file \(_ha) -->
	> yes, merge it, these are my words
	closing prose
	"""

// What GitHub's timeline answers for a pull request, trimmed to what the reduction reads.
_flowStub: {prs: {leadMerges: [], checks: {ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"]}}}
_ghPr: {createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:40:00Z", state: "OPEN", isDraft: false, baseRefName: "main", headRefOid: _h1, isCrossRepository: false, changedFiles: 1, author: {login: "bsoneca"}, autoMergeRequest: null, labels: *{nodes: [{name: "no-automerge"}]} | {nodes: [...]}, files: {nodes: [{path: ".github/x.yml"}]}}
_ghNodes: [
	{"__typename": "PullRequestCommit", commit: {oid: _h3, committedDate: "2026-12-04T08:00:00Z", checkSuites: {nodes: []}, status: null}},
	{"__typename": "PullRequestCommit", commit: {oid: _h1, committedDate: "2026-12-04T09:00:00Z", checkSuites: {nodes: [{createdAt: "2026-12-04T10:00:03Z", checkRuns: {nodes: [{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-04T10:00:05Z", completedAt: "2026-12-04T10:20:00Z"}]}}]}, status: null}},
	{"__typename": "LabeledEvent", createdAt: "2026-12-04T10:05:00Z", label: {name: "no-automerge"}},
	{"__typename": "IssueComment", databaseId: 11, createdAt: "2026-12-04T10:10:00Z", lastEditedAt: "2026-12-04T10:30:00Z", author: {login: "github-actions", "__typename": "Bot"}, authorAssociation: "NONE", body: "<!-- codex-review: security -->\n<!-- codex-state: round=2 -->\nprose the bot wrote, round two", userContentEdits: {totalCount: 2, nodes: [
		{editedAt: "2026-12-04T10:30:00Z", diff: "<!-- codex-review: security -->\n<!-- codex-state: round=2 -->\nprose the bot wrote, round two"},
		{editedAt: "2026-12-04T10:10:00Z", diff: "<!-- codex-review: security -->\n<!-- codex-state: round=1 -->\nprose the bot wrote, round one"},
	]}},
	{"__typename": "IssueComment", databaseId: 12, createdAt: "2026-12-04T10:20:00Z", lastEditedAt: "2026-12-04T10:40:00Z", author: {login: "github-actions", "__typename": "Bot"}, authorAssociation: "NONE", body: "<!-- codex-state: round=3 -->\nprose the bot wrote, round three", userContentEdits: {totalCount: 5, nodes: [
		{editedAt: "2026-12-04T10:40:00Z", diff: "<!-- codex-state: round=3 -->\nprose the bot wrote, round three"},
	]}},
	{"__typename": "IssueComment", databaseId: 13, createdAt: "2026-12-04T10:25:00Z", lastEditedAt: null, author: {login: "bsoneca", "__typename": "User"}, authorAssociation: "OWNER", body: "only prose, no marker: a person's words", userContentEdits: {totalCount: 0, nodes: []}},
]

cases: {
	"events: Codex round 2, then red, then green, then merged": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_round2]},
		{keep: "ev"},
		{call: "queue.stateOf", args: ["$ev"], expect: ["checking", "codex-fix", "checking", "codex-fix", "checking", "red", "checking", "green", "merged"]},
		{use: "ev", holds: _round2Want},
	]}
	"events: replaying twice gives the same events, and ends merged": {suite: "devflow", steps: [
		{call: "queue.replayTwice", args: [_round2], expect: {same: true, count: 9, last: "merged"}},
	]}
	"events: the items in any order give the same events": {suite: "devflow", steps: [
		{call: "queue.replayShuffled", args: [_round2, 3], expect: {same: true, count: 9}},
		{call: "queue.replayShuffled", args: [_round2, 5], expect: {same: true, count: 9}},
		{call: "queue.replayShuffled", args: [_tour, 2], expect: {same: true, count: 8}},
	]}
	"events: a deadline is crossed with no read after it: green at 10:00, automerge-stuck at 11:01, merged at 11:30": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_stuck]},
		{keep: "ev"},
		{call: "queue.stateOf", args: ["$ev"], expect: ["checking", "green", "automerge-stuck", "merged"]},
		{use: "ev", holds: [
			{to: "checking"},
			{to: "green", at: "2026-12-04T10:00:00.000Z", src: {kind: "check", ref: "ci"}},
			{to: "automerge-stuck", at: "2026-12-04T11:01:00.000Z", src: {kind: "deadline", ref: "greenMin 61"}, facts: {greenMin: 61}},
			{to: "merged", at: "2026-12-04T11:30:00.000Z", src: {kind: "merge"}},
		]},
	]}
	"events: before the held marker's first day a held pull request is unknown, after it the state is held": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_beforeHeld]},
		{keep: "ev"},
		{call: "queue.unknownOf", args: ["$ev"], expect: [["checking", ["conflict"]], ["green", ["conflict", "held"]]]},
		{call: "replay.prReplay", args: [_afterHeld]},
		{keep: "ev"},
		{call: "queue.unknownOf", args: ["$ev"], expect: [["checking", ["conflict"]], ["green", ["conflict"]], ["held", ["conflict"]]]},
		{use: "ev", holds: [{}, {}, {to: "held", at: "2026-12-01T10:05:00.000Z", src: {kind: "comment"}, facts: {held: true}}]},
	]}
	"events: holds released: label on and off, a base changed to main, a draft made ready": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_labelled]},
		{keep: "ev"},
		{call: "queue.stateOf", args: ["$ev"], expect: ["checking", "labelled", "checking"]},
		{use: "ev", holds: [{}, {src: {kind: "label", ref: "no-automerge"}}, {src: {kind: "label", ref: "no-automerge"}}]},
		{call: "replay.prReplay", args: [_stacked]},
		{keep: "ev"},
		{call: "queue.stateOf", args: ["$ev"], expect: ["stacked", "checking"]},
		{use: "ev", holds: [{}, {src: {kind: "base"}}]},
		{call: "replay.prReplay", args: [_draft]},
		{keep: "ev"},
		{call: "queue.stateOf", args: ["$ev"], expect: ["draft", "checking"]},
		{use: "ev", holds: [{}, {src: {kind: "draft"}}]},
	]}
	"events: a conflict is unknown where it could decide the state, and nowhere else": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_tour]},
		{keep: "ev"},
		{call: "queue.unknownOf", args: ["$ev"], expect: [["draft", []], ["checking", ["conflict"]], ["labelled", []], ["checking", ["conflict"]], ["stacked", []], ["checking", ["conflict"]], ["green", ["conflict"]], ["merged", []]]},
	]}
	"events: a comment keeps its marker lines, with the owner's words and every path replaced, and nothing else": {suite: "devflow", steps: [
		{call: "replay.marksOf", args: [_body]},
		{keep: "m"},
		{use: "m", expect: [
			"<!-- codex-review: security -->",
			"<!-- codex-state: round=2 -->",
			"- P2 `0ec494d1:12`",
			"p2: PRONTO-5 security: 0ec494d1:12",
			"<!-- automerge: gate-changed-abcdef01 -->",
			"<!-- opus-review: \(_ha) code=pass security=n/a -->",
			"<!-- owner-ask: held-file \(_ha) -->",
			"<!-- owner-yes: held-file \(_ha) -->",
			"> (recorded)",
		]},
		{call: "queue.jsonHas", args: ["$m", "prose"], expect: false},
		{call: "queue.jsonHas", args: ["$m", "my words"], expect: false},
		{call: "queue.jsonHas", args: ["$m", "apps/x"], expect: false},
		{call: "replay.marksOf", args: ["just prose, a P2 in words, and p2: nothing"], expect: []},
		{call: "replay.marksOf", args: ["<!-- owner-yes: held-file \(_ha) -->"], expect: ["<!-- owner-yes: held-file \(_ha) -->"]},
	]}
	"events: events with the same key are one": {suite: "devflow", steps: [
		{call: "replay.dedupeEvents", args: [[
			{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:00:00.000Z", to: "checking", facts: {ci: "none"}},
			{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:00:00.000Z", to: "checking", facts: {ci: "pending"}},
			{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:00:00.000Z", to: "green"},
			{machine: "pr", id: "bsoneca/pronto#8", at: "2026-12-04T10:00:00.000Z", to: "checking"},
		]]},
		{keep: "e"},
		{call: "queue.stateOf", args: ["$e"], expect: ["checking", "green", "checking"]},
		{use: "e", holds: [{facts: {ci: "none"}}, {}, {id: "bsoneca/pronto#8"}]},
		{call: "replay.eventKey", args: [{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:00:00.000Z", to: "green"}], expect: "pr|bsoneca/pronto#7|2026-12-04T10:00:00.000Z|green"},
	]}
	"events: GitHub's timeline is reduced to ids, times and marks: no comment, no title, a bot named as the PR machine names it": {suite: "devflow", steps: [
		{call: "events.reduceTimeline", args: ["bsoneca/pronto", 7, _flowStub, _ghPr, _ghNodes, "2026-12-05T00:00:00Z"]},
		{keep: "tl"},
		{use: "tl", holds: {
			repo: "bsoneca/pronto", n: 7, head: _h1, isDraft: false, base: "main", labels: ["no-automerge"], armed: false, leadMerges: false
			files: {hashes: ["5c66f9f0"], under: [{github: true}], total: 1}
			// A commit no check suite ran on, pushed with the next, is no push of its own; the push is at its first check suite; a
			// comment is one item for each version, a version never read is a null one, and a comment of prose alone is gone.
			items: [
				{at: "2026-12-04T10:00:03.000Z", kind: "push", sha: _h1, runs: [{name: "ci", conclusion: "SUCCESS", completedAt: "2026-12-04T10:20:00Z"}]},
				{at: "2026-12-04T10:05:00Z", kind: "label", name: "no-automerge"},
				{at: "2026-12-04T10:10:00Z", kind: "comment", id: 11, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:10:00Z", marks: ["<!-- codex-review: security -->", "<!-- codex-state: round=1 -->"]},
				{at: "2026-12-04T10:20:00Z", kind: "comment", id: 12, marks: null},
				{at: "2026-12-04T10:30:00Z", kind: "comment", id: 11, marks: ["<!-- codex-review: security -->", "<!-- codex-state: round=2 -->"]},
				{at: "2026-12-04T10:40:00Z", kind: "comment", id: 12, marks: ["<!-- codex-state: round=3 -->"]},
			]
		}},
		{call: "queue.jsonHas", args: ["$tl", "prose"], expect: false},
		{call: "queue.jsonHas", args: ["$tl", "a person"], expect: false},
	]}
	"events: events.json is the export of events.cue": {suite: "devflow", steps: [
		{call: "queue.eventsJsonSame", args: [df.events], expect: true},
	]}
	"events: a history prints each state, how long it lasted and what moved it, the last marked now": {suite: "devflow", steps: [
		{call: "now.historyLines", args: [[
			{at: "2026-12-04T10:00:00.000Z", to: "checking", facts: {round: 0}, unknown: ["conflict"], src: {kind: "push", ref: "3fa9c2e1"}},
			{at: "2026-12-04T10:42:00.000Z", to: "codex-fix", facts: {round: 1}, src: {kind: "check", ref: "review (security)"}},
			{at: "2026-12-04T11:47:00.000Z", to: "green", facts: {round: 1}, src: {kind: "check", ref: "ci"}},
		], "2026-12-04T12:00:00Z"], expect: [
			"  history (BRT):",
			"    2026-12-04 07:00 BRT  checking?    42m  push 3fa9c2e1  (conflict unknown)",
			"    2026-12-04 07:42 BRT  codex-fix    1h 5m  check review (security)  round 1",
			"    2026-12-04 08:47 BRT  green        13m (now)  check ci",
		]},
	]}
}

// An open pull request as GitHub gives it, with one commit whose ci run `_ciEnd` (null: still going) has or has not ended.
#Open: {
	ciEnd!: string | null
	pages:  *false | bool
	pr: _ghPr & {state: "OPEN", labels: {nodes: []}}
	nodes: [{"__typename": "PullRequestCommit", commit: {oid: _h1, committedDate: "2026-12-04T09:00:00Z", checkSuites: {pageInfo: {hasNextPage: pages}, nodes: [{createdAt: "2026-12-04T10:00:03Z", checkRuns: {pageInfo: {hasNextPage: false}, nodes: [
			{name: "ci", status: [if ciEnd == null {"IN_PROGRESS"}, "COMPLETED"][0], conclusion: [if ciEnd == null {null}, "SUCCESS"][0], startedAt: "2026-12-04T10:00:05Z", completedAt: ciEnd},
			{name: "gate", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-04T10:00:05Z", completedAt: "2026-12-04T10:10:00Z"},
			{name: "review (security)", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-04T10:00:05Z", completedAt: "2026-12-04T10:09:00Z"},
			{name: "review (practices)", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-04T10:00:05Z", completedAt: "2026-12-04T10:09:00Z"},
	]}}]}, status: null
	}}]
}

// A read of a comment's earlier versions that failed, a commit status, a gate that ends after ci, and a page of runs that was full.
_unread: _tl & {head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, runs: _pending},
	{at: "2026-12-04T10:12:00Z", kind: "comment", id: 5, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:12:00Z", marks: null},
	{at: "2026-12-04T10:20:00Z", kind: "label", name: "no-automerge"},
	{at: "2026-12-04T10:30:00Z", kind: "comment", id: 5, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:12:00Z", marks: ["<!-- codex-state: round=1 -->"]},
	{at: "2026-12-04T10:40:00Z", kind: "unlabel", name: "no-automerge"},
]}
_status: _tl & {head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, statuses: ["ci", "gate"], runs: [{name: "review (security)", startedAt: "2026-12-04T10:00:10Z", completedAt: "2026-12-04T10:05:00Z", conclusion: "SUCCESS"}]},
]}
_dropped: _tl & {head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, dropped: true, runs: (#Runs & {s: "2026-12-04T10:00:10Z", ci: "2026-12-04T10:20:00Z", gate: "2026-12-04T10:10:00Z", sec: "2026-12-04T10:09:00Z", prac: "2026-12-04T10:09:00Z"}).out},
]}
_gateLate: _tl & {createdAt: "2026-12-04T09:40:00Z", head: _h1, readAt: "2026-12-04T13:00:00Z", items: [
	{at: "2026-12-04T09:40:05Z", kind: "push", sha: _h1, runs: (#Runs & {s: "2026-12-04T09:41:00Z", ci: "2026-12-04T10:00:00Z", gate: "2026-12-04T10:30:00Z", sec: "2026-12-04T09:50:00Z", prac: "2026-12-04T09:50:00Z"}).out},
]}

cases: {
	"events: every event of a replay is a #PrEvent: its keys, words and facts, and a fact it did not know is no fact": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_round2]},
		{call: "queue.eventShape", args: ["$"], expect: []},
		{call: "replay.prReplay", args: [_tour]},
		{call: "queue.eventShape", args: ["$"], expect: []},
		{call: "replay.prReplay", args: [_gateLate]},
		{call: "queue.eventShape", args: ["$"], expect: []},
		{call: "queue.eventShape", args: [[{machine: "pr", id: "x", at: "now", from: null, to: "paused", head: "zz", facts: {mood: "ok"}, unknown: ["ci"], src: {kind: "dream"}, body: "text"}]], matches: "body"},
	]}
	"events: a comment whose versions were not all read leaves the round and the P2s unknown while it stands": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_unread]},
		{keep: "ev"},
		{call: "queue.stateOf", args: ["$ev"], expect: ["checking", "labelled", "checking"]},
		{call: "queue.absentFacts", args: ["$ev", ["round", "p2Unfiled", "conflict"]], expect: [["p2Unfiled", "conflict"], ["round", "p2Unfiled", "conflict"], ["p2Unfiled", "conflict"]], why: "p2Unfiled is unknown before the P2 reply marker existed (events.json), the round only while the comment is unread"},
		{use: "ev", holds: [{facts: {round: 0}}, {}, {facts: {round: 1}}]},
	]}
	"events: a check read from a commit status is not known for an earlier instant": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_status]},
		{call: "queue.absentFacts", args: ["$", ["ci", "gate", "greenMin", "redOther"]], expect: [["ci", "gate", "greenMin", "redOther"]]},
	]}
	"events: runs the query did not read leave every check unknown": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_dropped]},
		{call: "queue.absentFacts", args: ["$", ["ci", "gate", "codexSecurity", "codexPractices", "redOther", "greenMin", "round"]], expect: [["ci", "gate", "codexSecurity", "codexPractices", "redOther", "greenMin"]]},
	]}
	"events: only files of the head the pull request has now are known": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_round2]},
		{call: "queue.absentFacts", args: ["$", ["ownerOnlyGithub"]], expect: [["ownerOnlyGithub"], ["ownerOnlyGithub"], ["ownerOnlyGithub"], ["ownerOnlyGithub"], ["ownerOnlyGithub"], ["ownerOnlyGithub"], [], [], []]},
	]}
	"events: the deadline counts from the later of ci and the gate": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_gateLate]},
		{keep: "ev"},
		{call: "queue.stateOf", args: ["$ev"], expect: ["checking", "green", "automerge-stuck"]},
		{use: "ev", holds: [{}, {at: "2026-12-04T10:30:00.000Z", src: {kind: "check", ref: "gate"}}, {at: "2026-12-04T11:31:00.000Z", src: {kind: "deadline", ref: "greenMin 61"}}]},
	]}
	"events: a marker that is not in its known shape is kept as a placeholder, never dropped, and free text does not survive": {suite: "devflow", steps: [
		{call: "replay.marksOf", args: ["<!-- opus-review: \(_ha) code=Pass!! security=pass -->"], expect: ["<!-- opus-review: \(_ha) code=other security=pass -->"]},
		{call: "replay.marksOf", args: ["p2: abcdefghijklmnop-1 security: a.ts:3"], expect: ["p2: KEY-0 security: 0d18d4eb:3"]},
		{call: "replay.marksOf", args: ["<!-- codex-review: bad_name! -->\n- P2 **t** `a.ts:3`"], expect: ["<!-- codex-review: reviewer-12d366d4 -->", "- P2 `0d18d4eb:3`"], why: "a reviewer name prFactsOf accepts but marksOf's shape does not keeps a placeholder, so its P2s still count"},
		{call: "replay.marksOf", args: ["<!-- owner-ask: not-a-kind \(_ha) -->\n<!-- owner-yes: not-a-kind \(_ha) -->\n> words"], expect: []},
	]}
	"events: a line of the events log shows no control character of what a cache or a stranger holds": {suite: "devflow", steps: [
		{call: "events.eventLines", args: [[{machine: "pr", id: "a/b#1\u001b[31m", at: "2026-12-04T10:00:00Z", from: "x\u0007", to: "y‮", src: {kind: "k\u0000", ref: "r\u001b"}, unknown: ["z\u009b"], facts: {}}]], expect: ["2026-12-04 07:00 BRT  a/b#1 [31m  x  → y ?  k  r   (z  unknown)"]},
		{call: "events.eventLines", args: [[{machine: "pr", id: "a/b#2", at: "2026-12-04T10:00:00Z", from: null, to: "green", src: {kind: "merge"}, facts: {}}]], expect: ["2026-12-04 07:00 BRT  a/b#2  - → green  merge"]},
	]}
	"events: an open pull request is read again when a check ran on, or it is 15 minutes old, though its updatedAt is the same": {suite: "devflow", steps: [
		// ci still going: every run reads it again, and it stays checking
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: null}).pr, (#Open & {ciEnd: null}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 2], states: [["checking"], ["checking"]]}},
		// all ended: used from the cache until 15 minutes pass, then read again, and the sixty-first minute of green is crossed
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:50:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T11:30:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T11:31:00Z", updatedAt: "2026-12-04T11:00:00Z"}]], holds: {reads: [1, 1, 2, 3], states: [["checking", "green"], ["checking", "green"], ["checking", "green", "automerge-stuck"], ["checking", "green", "automerge-stuck"]]}},
	]}
	"events: what a read leaves out is named, never silent": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {listFails: true}], holds: {states: [[]]}},
		{get: "unavailable.0.0", matches: "gh pr list bsoneca/pronto: boom: no network"},
		// GitHub answers a 5xx now and then: one more try reads the pull request; two in a row leave it unavailable.
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {http5xx: 1}], holds: {reads: [2], states: [["checking", "green"]], unavailable: [[]]}},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {http5xx: 2}], holds: {reads: [2], states: [[]]}},
		{get: "unavailable.0.0", matches: "gh api graphql bsoneca/pronto#7: gh: HTTP 502"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {numbers: [7, 8], limit: 2}]},
		{get: "unavailable.0.0", matches: "2 pull requests, the list's limit"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {forever: true}]},
		{get: "unavailable.0.0", matches: "over 20 pages"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z", pages: true}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z", pages: true}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}]]},
		{get: "unavailable.0.0", matches: "filled the query's page"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {remaining: 50}]},
		{get: "unavailable.0.0", matches: "budget is nearly used: 50 points left"},
	]}
	"events: the reduction marks a commit whose page of runs was full": {suite: "devflow", steps: [
		{call: "events.reduceTimeline", args: ["bsoneca/pronto", 7, _flowStub, (#Open & {ciEnd: null, pages: true}).pr, (#Open & {ciEnd: null, pages: true}).nodes, "2026-12-05T00:00:00Z"]},
		{get: "items.0.dropped", expect: true},
	]}
}

// A commit whose first page of suites was full (the ci run is on the second), and one whose first suite's runs were.
_run: {gate: {name: "gate", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-04T10:00:05Z", completedAt: "2026-12-04T10:10:00Z"}, ci: {name: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-04T10:00:05Z", completedAt: "2026-12-04T10:20:00Z"}}
_suitePages: [{"__typename": "PullRequestCommit", commit: {id: "C1", oid: _h1, committedDate: "2026-12-04T09:00:00Z", status: null, checkSuites: {pageInfo: {hasNextPage: true, endCursor: "s1"}, nodes: [{id: "S1", createdAt: "2026-12-04T10:00:03Z", checkRuns: {pageInfo: {hasNextPage: false}, nodes: [_run.gate]}}]}}}]
_suiteFollow: [{field: "checkSuites", after: "s1", conn: {pageInfo: {hasNextPage: false}, nodes: [{id: "S2", createdAt: "2026-12-04T10:00:04Z", checkRuns: {pageInfo: {hasNextPage: false}, nodes: [_run.ci]}}]}}]
_runPages: [{"__typename": "PullRequestCommit", commit: {id: "C1", oid: _h1, committedDate: "2026-12-04T09:00:00Z", status: null, checkSuites: {pageInfo: {hasNextPage: false}, nodes: [{id: "S1", createdAt: "2026-12-04T10:00:03Z", checkRuns: {pageInfo: {hasNextPage: true, endCursor: "r1"}, nodes: [_run.gate]}}]}}}]
_runFollow: [{field: "checkRuns", after: "r1", conn: {pageInfo: {hasNextPage: false}, nodes: [_run.ci]}}]
_foreverFollow: [{field: "checkSuites", after: "s1", conn: {pageInfo: {hasNextPage: true, endCursor: "s1"}, nodes: []}}]

cases: {
	"events: a full page of a commit's suites is paged on: the ci run on the second page is read, nothing is dropped": {suite: "devflow", steps: [
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, _suitePages, _suiteFollow], expect: {runs: ["gate", "ci"], dropped: false, followCalls: 1}},
	]}
	"events: a full page of a suite's runs is paged on": {suite: "devflow", steps: [
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, _runPages, _runFollow], expect: {runs: ["gate", "ci"], dropped: false, followCalls: 1}},
	]}
	"events: a follow-up that fails, or one past ten pages, leaves the commit dropped": {suite: "devflow", steps: [
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, _suitePages, _suiteFollow, {fail: true}], expect: {runs: ["gate"], dropped: true, followCalls: 1}},
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, _suitePages, _foreverFollow, {forever: true}], expect: {runs: ["gate"], dropped: true, followCalls: 10}},
	]}
}

// Thirteen facts unknown at once, and 160 instants: the guard facts among them are searched in full (a few thousand combinations, remembered), so it stays fast.
cases: {
	"events: a replay with a dozen unknown facts and many instants is fast and lists only the facts that decide the state": {suite: "devflow", steps: [
		{call: "queue.replayWide", args: [80], expect: {most: 8, events: 1, fast: true, states: [["green", ["ci", "codexPractices", "codexSecurity", "conflict", "gate", "greenMin", "held", "redOther"]]]}},
	]}
	"events: a dropped commit (ci, gate, both Codex checks, conflict, redOther, greenMin unknown) is green, and ci is unknown: the exact search, not a climb that stops at red": {suite: "devflow", steps: [
		{call: "queue.decideCase", args: [{}, ["ci", "codexPractices", "codexSecurity", "conflict", "gate", "greenMin", "redOther"]], expect: {state: "green", unknown: ["ci", "codexPractices", "codexSecurity", "conflict", "gate", "greenMin", "redOther"], same: true}},
		{call: "queue.decideCase", args: [{gate: "success"}, ["ci", "conflict", "held", "redOther"]], expect: {state: "green", unknown: ["ci", "conflict", "held", "redOther"], same: true}},
	]}
	"events: decide agrees with a plain exhaustive reference on 400 sampled cases of up to four unknown facts": {suite: "devflow", steps: [
		{call: "queue.decideGrid", args: [400], expect: {count: 400, wrong: []}},
	]}
	"events: why --json says history is null, and why, when it could not be read": {suite: "devflow", steps: [
		{call: "queue.whyHistory", args: [_prViews["a rerun of ci that has not finished (gh's zero completion) beats the old pass"].view, _prViews["a rerun of ci that has not finished (gh's zero completion) beats the old pass"].opts, null, "gh: boom"], expect: {history: null, unavailable: "gh: boom"}},
		{call: "queue.whyHistory", args: [_prViews["a rerun of ci that has not finished (gh's zero completion) beats the old pass"].view, _prViews["a rerun of ci that has not finished (gh's zero completion) beats the old pass"].opts, [], null], expect: {history: [], unavailable: null}},
	]}
	"events: a cached open read is not used for a newer updatedAt or another head the caller has just read": {suite: "devflow", steps: [
		{call: "queue.prHistoryRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [
			{now: "2026-12-04T10:45:00Z", live: {updatedAt: "2026-12-04T10:40:00Z", head: _h1}},
			{now: "2026-12-04T10:46:00Z", live: {updatedAt: "2026-12-04T10:40:00Z", head: _h1}},
			{now: "2026-12-04T10:47:00Z", live: {updatedAt: "2026-12-04T10:46:00Z", head: _h1}},
			{now: "2026-12-04T10:48:00Z", live: {updatedAt: "2026-12-04T10:46:00Z", head: _h2}},
		]], expect: {reads: [1, 1, 2, 3]}},
	]}
	"events: a closed pull request whose updatedAt has not moved is used from the cache however old its read": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, [for n in (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes {n}, {"__typename": "ClosedEvent", createdAt: "2026-12-04T10:40:00Z"}], [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T13:00:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T13:01:00Z", updatedAt: "2026-12-04T12:00:00Z"}]], holds: {reads: [1, 1, 2]}},
	]}
}

_commits: [for i in list.Range(0, 5, 1) {"__typename": "PullRequestCommit", commit: {id: "C\(i)", oid: strings.Repeat("\(i)", 40), committedDate: "2026-12-04T09:00:00Z", status: null, checkSuites: {pageInfo: {hasNextPage: true, endCursor: "s1"}, nodes: [{id: "S\(i)", createdAt: "2026-12-04T10:00:03Z", checkRuns: {pageInfo: {hasNextPage: false}, nodes: [_run.gate]}}]}}}]
_nullFollow: [{field: "checkSuites", after: "s1", conn: {pageInfo: {hasNextPage: false}, nodes: null}}]

cases: {
	"events: follow-up reads are capped for a whole pull request, and stop when the points left are few": {suite: "devflow", steps: [
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, _commits, _foreverFollow, {forever: true}], expect: {runs: ["gate"], dropped: true, followCalls: 40}},
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, _commits, _foreverFollow, {forever: true, left: 100}], expect: {runs: ["gate"], dropped: true, followCalls: 1}},
	]}
	"events: a commit seen twice is paged once, and a follow-up page with null nodes does not throw": {suite: "devflow", steps: [
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, list.Concat([_suitePages, _suitePages]), _suiteFollow], expect: {runs: ["gate", "ci"], dropped: false, followCalls: 1}},
		{call: "queue.pagedRead", args: [_flowStub, (#Open & {ciEnd: null}).pr, _suitePages, _nullFollow], expect: {runs: ["gate"], dropped: false, followCalls: 1}},
	]}
}
