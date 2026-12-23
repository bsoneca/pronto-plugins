// The PR event log's replay (devflow/replay.js, schema devflow/events.cue) on fixed timelines: a timeline is what devflow/events.ts
// reduces GitHub's history of a pull request to (pushes with their check runs, labels, auto-merge, draft, base, merge and close
// events, each comment as its marker lines), and a replay gives one event for each change of the PR machine's state. The facts
// and the state of every instant are flow.js prFactsOf and prState's; these cases hold the replay to the order of states, to
// its being the same twice and whatever the order of the items, to what it leaves unknown, and to keeping no comment text.
package unit

import (
	"encoding/json"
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
	files: *{hashes: ["0a1b2c3d"], under: [{github: false}], total: 1} | {...}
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

// One push whose Codex review blocks, at the current head: githubTouched decides codex-strict or codex-fix, so it is unknown only when the file list is cut short with no .github/ path in it.
_oneBlock: _tl & {head: _h1, items: [
	{at: "2026-12-04T10:00:05Z", kind: "push", sha: _h1, runs: (#Runs & {s: "2026-12-04T10:00:10Z", ci: "2026-12-04T10:15:00Z", gate: "2026-12-04T10:10:00Z", sec: "2026-12-04T10:12:00Z", prac: "2026-12-04T10:09:00Z", secK: "FAILURE"}).out},
	_codex1,
]}

// The events of _round2, typed: the states in order, round 1 then 2, and what each says it could not know.
_round2Want: [...df.#PrEvent] & [
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:00:00.000Z", from: null, to: "checking", head: "11111111", facts: {ci: "none", round: 0}, unknown: ["conflict"], src: {kind: "push", ref: "11111111"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:15:00.000Z", from: "checking", to: "codex-fix", head: "11111111", facts: {ci: "success", gate: "success", codexSecurity: "block", round: 1}, unknown: ["conflict", "githubTouched"], src: {kind: "check", ref: "ci"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:30:00.000Z", from: "codex-fix", to: "checking", head: "22222222", facts: {ci: "none", round: 1}, unknown: ["conflict"], src: {kind: "push", ref: "22222222"}},
	{machine: "pr", id: "bsoneca/pronto#7", at: "2026-12-04T10:45:00.000Z", from: "checking", to: "codex-fix", head: "22222222", facts: {ci: "success", codexSecurity: "block", round: 2}, unknown: ["conflict", "githubTouched"], src: {kind: "check", ref: "ci"}},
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
_flowStub: {board: {project: {identifier: "PRONTO"}}, prs: {leadMerges: [], checks: {ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"]}}}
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
	"events: githubTouched is unknown only when the file list is cut short with no .github/ path listed": {suite: "devflow", steps: [
		{call: "replay.prReplay", args: [_oneBlock]},
		{get: "1.unknown", expect: ["conflict"], why: "one file listed of one changed: known"},
		{call: "replay.prReplay", args: [_oneBlock & {files: {hashes: ["0a1b2c3d"], under: [{github: false}], total: 3}}]},
		{get: "1.unknown", expect: ["conflict", "githubTouched"], why: "one of three listed, none under .github/: it could be in the other two"},
		{call: "replay.prReplay", args: [_oneBlock & {files: {hashes: ["0a1b2c3d"], under: [{github: true}], total: 3}}]},
		{get: "1.unknown", expect: ["conflict"], why: "a listed path under .github/ already says it is touched"},
	]}
	"events: a history prints reviews beside a codex state when the event has them, else the round": {suite: "devflow", steps: [
		{call: "now.historyLines", args: [[
			{at: "2026-12-04T10:00:00.000Z", to: "codex-strict", facts: {round: 1, reviews: 4}, src: {kind: "check", ref: "ci"}},
			{at: "2026-12-04T11:00:00.000Z", to: "codex-fix", facts: {round: 2}, src: {kind: "check", ref: "ci"}},
		], "2026-12-04T12:00:00Z"], expect: [
			"  history (BRT):",
			"    2026-12-04 07:00 BRT  codex-strict 1h 0m  check ci  reviews 4",
			"    2026-12-04 08:00 BRT  codex-fix    1h 0m (now)  check ci  round 2",
		]},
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

// A merged and a closed pull request as GitHub gives them, and the flow of a checkout whose ci check is named `build`.
_ciPr: (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr
_mergedNodes: [for n in (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes {n}, {"__typename": "MergedEvent", createdAt: "2026-12-04T10:30:00Z"}]
_closedNodes: [for n in (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes {n}, {"__typename": "ClosedEvent", createdAt: "2026-12-04T10:40:00Z"}]
_flowBuild: {board: {project: {identifier: "PRONTO"}}, prs: {leadMerges: [], checks: {ci: "build", gate: "gate", codex: ["review (security)", "review (practices)"]}}}

_droppedNodes: [for n in _suitePages {n}, {"__typename": "MergedEvent", createdAt: "2026-12-04T10:30:00Z"}]
_droppedClosedNodes: [for n in _suitePages {n}, {"__typename": "ClosedEvent", createdAt: "2026-12-04T10:40:00Z"}]
_droppedNote: "bsoneca/pronto#7: a commit's check suites or runs filled the query's page: its ci, gate and Codex checks are unknown for it"
// A pull request with a commit status, a commit whose runs were dropped, a force push, a base change, a comment with edits and one never read, and its merge.
_pinPr: _ghPr
_pinNodes: [
	{"__typename": "PullRequestCommit", commit: {id: "P1", oid: _h3, committedDate: "2026-12-04T08:00:00Z", checkSuites: {pageInfo: {hasNextPage: false}, nodes: [{id: "S1", createdAt: "2026-12-04T10:00:03Z", checkRuns: {pageInfo: {hasNextPage: true, endCursor: "r1"}, nodes: [_run.ci]}}]}, status: {contexts: [{context: "lint", state: "SUCCESS", createdAt: "2026-12-04T10:00:04Z"}]}}},
	{"__typename": "HeadRefForcePushedEvent", createdAt: "2026-12-04T10:30:00Z", afterCommit: {id: "P2", oid: _h1, committedDate: "2026-12-04T10:29:00Z", checkSuites: {pageInfo: {hasNextPage: false}, nodes: []}, status: null}},
	{"__typename": "BaseRefChangedEvent", createdAt: "2026-12-04T10:35:00Z", previousRefName: "main", currentRefName: "release"},
	_ghNodes[3],
	_ghNodes[4],
	{"__typename": "MergedEvent", createdAt: "2026-12-04T10:50:00Z"},
]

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
		{get: "unavailable.0.0", matches: "1 of 1 PRs not read \\(GraphQL budget: 50 points left\\)"},
	]}
	"events: a merged pull request read once is not read again when the flow's ci check is renamed: it is replayed under the new name": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", flow: _flowBuild}]], holds: {reads: [1, 1], states: [["checking", "green", "merged"], ["checking", "merged"]]}},
	]}
	"events: a merged pull request read once is not read again when only the wording of a state changes": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", says: "reworded"}]], holds: {reads: [1, 1], states: [["checking", "green", "merged"], ["checking", "green", "merged"]]}},
	]}
	"events: a closed pull request whose updatedAt has not moved is not read again when the flow's rules change": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _closedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T13:00:00Z", updatedAt: "2026-12-04T10:40:00Z", flow: _flowBuild}]], holds: {reads: [1, 1], states: [["checking", "green", "closed"], ["checking", "closed"]]}},
	]}
	"events: rules A, then B, then A read a pull request once": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", flow: _flowBuild}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 1, 1], states: [["checking", "green", "merged"], ["checking", "merged"], ["checking", "green", "merged"]]}},
	]}
	"events: the cache of another checkout (a pr-*.json of another hash) is left as it is, and unused": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {legacy: {name: "pr-bsoneca%2Fpronto.json", text: "{\"machine\":\"another-checkout\",\"prs\":{}}"}}], holds: {legacyIntact: true, reads: [1], files: [["pr-bsoneca%2Fpronto.json", "timeline-v1-bsoneca%2Fpronto.json"]]}},
	]}
	"events: a run that reads nothing leaves the cache file as it was, and one whose reads all fail writes none": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 1], rewritten: [true, false]}},
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {http5xx: 2}], holds: {reads: [2], files: [[]]}},
	]}
	"events: a kept timeline has the shape a replay needs, else it is dropped and read again once": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", damage: "items"}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 2, 2], states: [["checking", "green", "merged"], ["checking", "green", "merged"], ["checking", "green", "merged"]]}},
	]}
	"events: a kept timeline whose files are not what reduceTimeline writes is dropped and read again once": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", damage: "files"}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 2, 2]}},
	]}
	"events: a replay that really throws (a machine it cannot walk) is unavailable for that run, and is never the reason for a read": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", break: true}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z"}]]},
		{keep: "r"},
		{get: "reads", expect: [1, 1, 1]},
		{use: "r"},
		{get: "states", expect: [["checking", "green", "merged"], [], ["checking", "green", "merged"]]},
		{use: "r"},
		{get: "unavailable.1.length", expect: 1},
		{use: "r"},
		{get: "unavailable.2.length", expect: 0},
	]}
	"events: the cache keeps the 1000 pull requests read last": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8], pad: {count: 999, from: "2026-12-01T00:00:00Z"}, watch: [7, 8, 1000, 1001, 1998]}]], holds: {entries: [{count: 1}, {count: 1000, has: {"7": true, "8": true, "1000": false, "1001": true, "1998": true}}]}},
	]}
	"events: the file of a merged pull request holds its timeline, not the flow's rules, and no comment prose or title": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, [for n in _ghNodes {n}, {"__typename": "MergedEvent", createdAt: "2026-12-04T10:50:00Z"}], [{now: "2026-12-04T10:55:00Z", updatedAt: "2026-12-04T10:50:00Z"}], {extra: {title: "PRONTO-12 a secret title"}, leak: ["secret title", "prose the bot wrote"]}], holds: {leaked: false, files: [["timeline-v1-bsoneca%2Fpronto.json"]], keys: [["armed", "author", "base", "createdAt", "crossRepo", "files", "head", "isDraft", "items", "labels", "n", "readAt", "repo", "updatedAt"]]}},
	]}
	"events: the kept timeline is read with the marker patterns and the query it was reduced with: a change to either needs TIMELINE bumped, or the digest pinned anew": {suite: "devflow", steps: [
		{call: "queue.timelinePin", expect: {version: 1, digest: "f38ade5e0263711631f8f125fcc35615eac571e2d0e4c207f17da215b7d99ba2"}, why: "bump TIMELINE in events.ts when a timeline kept before lacks something the replay now needs (every timeline is then read again); pin the digest anew when what is kept still suffices"},
	]}
	"events: a pull request that merged while the run was reading it is merged in the run that read it, and in the next": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:25:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 1], states: [["checking", "green", "merged"], ["checking", "green", "merged"]]}, why: "the first run began before the merge it read"},
	]}
	"events: a merged pull request whose follow-up read failed is read again once a day at most, and a re-read that fails again keeps what was read": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _droppedNodes, [
			{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"},
			{now: "2026-12-04T20:00:00Z", updatedAt: "2026-12-04T10:40:00Z"},
			{now: "2026-12-05T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"},
			{now: "2026-12-05T12:00:00Z", updatedAt: "2026-12-04T10:40:00Z"},
			{now: "2026-12-06T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z"}
		]], holds: {reads: [1, 1, 2, 2, 3], states: [["green", "merged"], ["green", "merged"], ["green", "merged"], ["green", "merged"], ["green", "merged"]], unavailable: [[_droppedNote], [_droppedNote], [_droppedNote], [_droppedNote], [_droppedNote]]}},
	]}
	"events: a re-read of a merged pull request that gets the page it lacked replaces the timeline": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _droppedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-05T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", follow: _suiteFollow}, {now: "2026-12-06T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 2, 2], unavailable: [[_droppedNote], [], []]}},
	]}
	"events: a merged pull request whose re-read throws keeps its timeline, and is not read again that day": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _droppedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-05T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", readFails: true}, {now: "2026-12-05T12:00:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 2, 2], states: [["green", "merged"], ["green", "merged"], ["green", "merged"]], unavailable: [[_droppedNote], [_droppedNote], [_droppedNote]]}},
	]}
	"events: a commit dropped for a page cap is never read again, whatever its age": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _droppedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", follow: _foreverFollow}, {now: "2026-12-06T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-20T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 1, 1], unavailable: [[_droppedNote], [_droppedNote], [_droppedNote]]}},
	]}
	"events: a kept timeline is replayed with the caller's repository and number, and one kept under another number is dropped": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", repo: "BSONECA/Pronto"}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z", damage: "repo"}]], holds: {reads: [1, 1, 1], ids: [["bsoneca/pronto#7"], ["BSONECA/Pronto#7"], ["bsoneca/pronto#7"]]}},
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", damage: "n"}]], holds: {reads: [1, 2]}},
	]}
	"events: a timeline read or updated after the clock is damaged and read again": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", damage: "future"}]], holds: {reads: [1, 2]}},
	]}
	"events: an open pull request is not read again when the flow's rules change, and is replayed under them": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", flow: _flowBuild}]], holds: {reads: [1, 1], states: [["checking", "green"], ["checking"]]}},
	]}
	"events: prHistory replays a kept timeline under the caller's rules too": {suite: "devflow", steps: [
		{call: "queue.prHistoryRuns", args: [_flowStub, _ciPr, _mergedNodes, [{now: "2026-12-04T10:45:00Z", live: {updatedAt: "2026-12-04T10:40:00Z", head: _h1}}, {now: "2026-12-04T10:46:00Z", live: {updatedAt: "2026-12-04T10:40:00Z", head: _h1}, flow: _flowBuild}]], expect: {reads: [1, 1], states: [["checking", "green", "merged"], ["checking", "merged"]]}},
	]}
	"events: a timeline as reduceTimeline writes it (commit statuses, a force push, edited comments, a base change, dropped runs, null marks) is kept and used as it is": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _pinPr, _pinNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 1]}},
	]}
	"events: the whole output of the reduction is pinned: a change to it needs TIMELINE bumped, or this output pinned anew": {suite: "devflow", steps: [
		{call: "events.reduceTimeline", args: ["bsoneca/pronto", 7, _flowStub, _pinPr, _pinNodes, "2026-12-05T00:00:00Z"], expect: {repo: "bsoneca/pronto", n: 7, readAt: "2026-12-05T00:00:00Z", updatedAt: "2026-12-04T10:40:00Z", createdAt: "2026-12-04T10:00:00Z", author: "bsoneca", crossRepo: false, leadMerges: false, checks: {ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"]}, head: _h1, isDraft: false, base: "main", labels: ["no-automerge"], armed: false, files: {hashes: ["5c66f9f0"], under: [{github: true}], total: 1}, items: [
			{at: "2026-12-04T10:00:03.000Z", kind: "push", sha: _h3, runs: [{name: "ci", startedAt: "2026-12-04T10:00:05Z", completedAt: "2026-12-04T10:20:00Z", conclusion: "SUCCESS"}], statuses: ["lint"], dropped: true},
			{kind: "comment", id: 11, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:10:00Z", at: "2026-12-04T10:10:00Z", marks: ["<!-- codex-review: security -->", "<!-- codex-state: round=1 -->"]},
			{kind: "comment", id: 12, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:20:00Z", at: "2026-12-04T10:20:00Z", marks: null},
			{kind: "comment", id: 11, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:10:00Z", at: "2026-12-04T10:30:00Z", marks: ["<!-- codex-review: security -->", "<!-- codex-state: round=2 -->"]},
			{at: "2026-12-04T10:30:00Z", kind: "push", sha: _h1, runs: []},
			{at: "2026-12-04T10:35:00Z", kind: "base", from: "main", to: "release"},
			{kind: "comment", id: 12, login: "github-actions[bot]", assoc: "NONE", created: "2026-12-04T10:20:00Z", at: "2026-12-04T10:40:00Z", marks: ["<!-- codex-state: round=3 -->"]},
			{at: "2026-12-04T10:50:00Z", kind: "merge"},
		]}},
	]}
	"events: a long run keeps what a later run saved meanwhile: its write merges it, a run on an earlier clock does not read it again, and a time in 2099 is still damage": {suite: "devflow", steps: [
		{call: "queue.overlapRuns", args: [_flowStub, _ciPr, _mergedNodes], expect: {afterA: ["7", "8"], rereadsOf8: 0, readsOf9: 2}},
	]}
	"events: a retry of a merged pull request is not run when the points left are under half the hourly limit": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _droppedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-05T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", remaining: 1000, hourly: 5000}, {now: "2026-12-06T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z", remaining: 4000, hourly: 5000}]], holds: {reads: [1, 1, 2]}},
	]}
	"events: a closed pull request whose follow-up read failed is read again once a day at most": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _droppedClosedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-05T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-05T12:00:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {reads: [1, 2, 2]}},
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
		{call: "queue.replayWide", args: [80], expect: {most: 10, events: 1, fast: true, states: [["green", ["ci", "codexPractices", "codexSecurity", "conflict", "gate", "githubTouched", "greenMin", "held", "redOther", "round"]]]}},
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
		]], holds: {reads: [1, 1, 2, 3]}},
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

// --- Change 2b: issue and release events ---

// The board's states by id, and the role each has in the flow: a triage state the flow names no role for has none.
_issueRoles: {"s-backlog": "backlog", "s-refine": "refine", "s-ready": "ready", "s-impl": "implementing", "s-impl2": "implementing", "s-review": "review", "s-merged": "merged", "s-done": "done"}

// An issue made in Backlog that went through every role to Done, the first move telling where it began (Plane's old_identifier).
_issueTour: {
	key:       "PRONTO-12"
	createdAt: "2026-12-01T09:00:00Z"
	state:     "s-done"
	lane:      "engineer"
	moves: [
		{from: "s-backlog", to: "s-refine", at: "2026-12-01T10:00:00Z"},
		{from: "s-refine", to: "s-ready", at: "2026-12-01T11:00:00Z"},
		{from: "s-ready", to: "s-impl", at: "2026-12-02T09:00:00Z"},
		{from: "s-impl", to: "s-review", at: "2026-12-02T15:00:00Z"},
		{from: "s-review", to: "s-merged", at: "2026-12-02T16:00:00Z"},
		{from: "s-merged", to: "s-done", at: "2026-12-03T10:00:00Z"},
	]
}
_issueTourWant: [...df.#IssueEvent] & [
	{machine: "issue", id: "PRONTO-12", at: "2026-12-01T09:00:00.000Z", from: null, to: "backlog", facts: {lane: "engineer"}, src: {kind: "create"}},
	{machine: "issue", id: "PRONTO-12", at: "2026-12-01T10:00:00.000Z", from: "backlog", to: "refine", facts: {lane: "engineer"}, src: {kind: "move"}},
	{machine: "issue", id: "PRONTO-12", at: "2026-12-01T11:00:00.000Z", from: "refine", to: "ready", facts: {lane: "engineer"}, src: {kind: "move"}},
	{machine: "issue", id: "PRONTO-12", at: "2026-12-02T09:00:00.000Z", from: "ready", to: "implementing", facts: {lane: "engineer"}, src: {kind: "move"}},
	{machine: "issue", id: "PRONTO-12", at: "2026-12-02T15:00:00.000Z", from: "implementing", to: "review", facts: {lane: "engineer"}, src: {kind: "move"}},
	{machine: "issue", id: "PRONTO-12", at: "2026-12-02T16:00:00.000Z", from: "review", to: "merged", facts: {lane: "engineer"}, src: {kind: "move"}},
	{machine: "issue", id: "PRONTO-12", at: "2026-12-03T10:00:00.000Z", from: "merged", to: "done", facts: {lane: "engineer"}, src: {kind: "move"}},
]

// The board of the issue cases: three issues, one of them last updated before a three-day window, each moved once or twice, as Plane's activity says.
_boardNow: "2026-11-10T00:00:00Z"
_issueBoard: {now: _boardNow, issues: [
	{seq: 1, name: "old", state: "Ready", created: "2026-11-01T00:00:00Z", updated: "2026-11-02T00:00:00Z", moves: [{state: "Ready", from: "Backlog", at: "2026-11-02T00:00:00Z"}]},
	{seq: 2, name: "b", state: "Implementing", created: "2026-11-05T00:00:00Z", updated: "2026-11-09T00:00:00Z", moves: [{state: "Ready", from: "Backlog", at: "2026-11-08T00:00:00Z"}, {state: "Implementing", from: "Ready", at: "2026-11-09T00:00:00Z"}]},
	{seq: 3, name: "c", state: "Ready", created: "2026-11-06T00:00:00Z", updated: "2026-11-09T12:00:00Z", moves: [{state: "Ready", from: "Backlog", at: "2026-11-09T12:00:00Z"}]},
]}
// Six issues in the window, each moved into Ready.
_manyBoard: {now: _boardNow, issues: [for n in list.Range(2, 8, 1) {seq: n, name: "m\(n)", state: "Ready", created: "2026-11-06T00:00:00Z", updated: "2026-11-09T12:00:00Z", moves: [{state: "Ready", from: "Backlog", at: "2026-11-09T12:00:00Z"}]}]}
_boardEvents: [["ACME-2", "backlog", "ready", "move", "engineer"], ["ACME-2", "ready", "implementing", "move", "engineer"], ["ACME-3", "backlog", "ready", "move", "engineer"]]

cases: {
	"events: an issue's moves are its roles: created in the role of the first move's from, one event for each change, the same twice and in any order": {suite: "devflow", steps: [
		{call: "queue.issueReplayOf", args: [_issueTour, _issueRoles]},
		{keep: "ev"},
		{use: "ev", holds: {events: _issueTourWant, notes: []}},
		{call: "queue.issueReplayStable", args: [_issueTour, _issueRoles], expect: {same: true, reversed: true, count: 7}},
		{call: "queue.eventShape", args: ["$ev.events"], expect: []},
	]}
	"events: an issue with no moves has one creation event, in the role it has now": {suite: "devflow", steps: [
		{call: "queue.issueReplayOf", args: [{key: "PRONTO-13", createdAt: "2026-12-01T09:00:00Z", state: "s-ready", moves: []}, _issueRoles]},
		{get: "events", holds: [{machine: "issue", id: "PRONTO-13", at: "2026-12-01T09:00:00.000Z", from: null, to: "ready", src: {kind: "create"}}]},
		{call: "queue.issueReplayOf", args: [{key: "PRONTO-13", createdAt: "2026-12-01T09:00:00Z", state: "s-ready", moves: []}, _issueRoles]},
		{get: "events.0.facts", matches: "^undefined$", why: "no lane known: no facts"},
	]}
	"events: a first move that does not say where it came from gives no creation event: the history starts at it, from null": {suite: "devflow", steps: [
		{call: "queue.issueReplayOf", args: [{key: "PRONTO-14", createdAt: "2026-12-01T09:00:00Z", state: "s-impl", moves: [{to: "s-ready", at: "2026-12-01T10:00:00Z"}, {from: "s-ready", to: "s-impl", at: "2026-12-01T11:00:00Z"}]}, _issueRoles]},
		{keep: "ev"},
		{get: "events", holds: [{from: null, to: "ready", src: {kind: "move"}}, {from: "ready", to: "implementing", src: {kind: "move"}}]},
		{call: "queue.eventShape", args: ["$ev.events"], expect: []},
		{call: "queue.issueReplayOf", args: [{key: "PRONTO-14", createdAt: "2026-12-01T09:00:00Z", state: "s-impl", moves: [{to: "s-ready", from: null, at: "2026-12-01T10:00:00Z"}]}, _issueRoles]},
		{get: "events", holds: [{from: null, to: "ready", src: {kind: "move"}}], why: "a null from is no from"},
	]}
	"events: two moves into the same role are one event": {suite: "devflow", steps: [
		{call: "queue.issueReplayOf", args: [{key: "PRONTO-15", createdAt: "2026-12-01T09:00:00Z", state: "s-impl2", moves: [{from: "s-ready", to: "s-impl", at: "2026-12-01T10:00:00Z"}, {from: "s-impl", to: "s-impl2", at: "2026-12-01T11:00:00Z"}]}, _issueRoles]},
		{get: "events", holds: [{from: null, to: "ready", src: {kind: "create"}}, {from: "ready", to: "implementing", at: "2026-12-01T10:00:00.000Z"}]},
		{call: "queue.stateOf", args: ["$"], expect: ["ready", "implementing"]},
	]}
	"events: a move into a state with no role is left out and named, and the next move goes on from the last role": {suite: "devflow", steps: [
		{call: "queue.issueReplayOf", args: [{key: "PRONTO-16", createdAt: "2026-12-01T09:00:00Z", state: "s-ready", moves: [{from: "s-backlog", to: "s-triage", at: "2026-12-01T10:00:00Z"}, {from: "s-triage", to: "s-ready", at: "2026-12-01T11:00:00Z"}]}, _issueRoles]},
		{keep: "r"},
		{get: "events", holds: [{from: null, to: "backlog", src: {kind: "create"}}, {from: "backlog", to: "ready", src: {kind: "move"}, at: "2026-12-01T11:00:00.000Z"}]},
		{use: "r"},
		{get: "notes", expect: ["PRONTO-16: a move into a state the flow names no role for is left out"]},
	]}
	"events: issueEvents reads each issue of the window once: none updated before it, none again from the cache, from, lane and the window's events only": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [_issueBoard, 3, 2]},
		{pick: ["0.events", "0.unavailable", "0.activity", "1.events", "1.unavailable", "1.activity"], expect: [_boardEvents, [], 2, _boardEvents, [], 0]},
	]}
	"events: issueEvents stops at its reads and names each issue it left, the next run reads them from where the cache left off": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [_issueBoard, 3, 2, {maxReads: 1}]},
		{pick: ["0.activity", "0.unavailable", "0.events", "1.activity", "1.unavailable", "1.events"], expect: [1, ["1 issue not read: this run's 1 activity reads are used, and the cache keeps what was read, so run again"], [_boardEvents[0], _boardEvents[1]], 1, [], _boardEvents]},
	]}
	"events: a read that throws names its issue and the others are still returned": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [_issueBoard & {failMovesFor: [3]}, 3, 1]},
		{pick: ["0.events", "0.unavailable"], expect: [[_boardEvents[0], _boardEvents[1]], ["ACME-3: plane GET activities: 500"]]},
	]}
	"events: Plane's 429 stops the reads: the issues left are one summary line, not one each, and no more are asked": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [_manyBoard & {limitAfter: 1}, 3, 1]},
		{pick: ["0.activity", "0.unavailable"], expect: [4, ["5 issues not read: Plane's rate limit or outage (a 429, or the breaker it set) stopped the reads, and the cache keeps what was read, so run again in a minute"]], why: "four workers had asked when the first 429 came; the other two issues were not asked"},
	]}
	"events: the activity reads start one pace apart whichever worker takes them, and an issue not touched in the window is not read": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [_issueBoard, 3, 2, {paceMs: 1300}]},
		{pick: ["0.sleeps", "0.activity", "1.sleeps", "1.activity"], expect: [[1300], 2, [], 0], why: "ACME-1 was updated before the window: no read; the second read waits 1300 ms; the second run reads none, so it waits for none"},
		{call: "queue.issueEventRuns", args: [_manyBoard, 3, 1, {paceMs: 1000}]},
		{pick: ["0.sleeps", "0.activity"], expect: [[1000, 2000, 3000, 4000, 5000], 6]},
	]}
	"events: an issue never updated since it was made is not read: its only event is its creation, in the state it has": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [{now: _boardNow, issues: [{seq: 9, name: "n", state: "Backlog", created: "2026-11-09T00:00:00Z", updated: "2026-11-09T00:00:01Z"}]}, 3, 1]},
		{pick: ["0.events", "0.activity"], expect: [[["ACME-9", null, "backlog", "create", "engineer"]], 0]},
	]}
	"events: a cached read from before `from` was kept is read again": {suite: "devflow", steps: [
		{call: "queue.issueEventRuns", args: [_issueBoard, 3, 1, {kept: {"moves:i-acme-2@2026-11-09T00:00:00Z": "[{\"to\":\"s-acme-Ready\",\"at\":\"2026-11-08T00:00:00Z\"}]", "moves:i-acme-3@2026-11-09T12:00:00Z": "[{\"to\":\"s-acme-Ready\",\"at\":\"2026-11-09T12:00:00Z\",\"from\":\"s-acme-Backlog\"}]"}}]},
		{pick: ["0.events", "0.activity"], expect: [_boardEvents, 1], why: "ACME-2's entry has no from: read again (one read); ACME-3's has it: no read"},
	]}
	"events: an issue's history prints each role, how long and create or move, the last now": {suite: "devflow", steps: [
		{call: "queue.issueReplayOf", args: [_issueTour, _issueRoles]},
		{get: "events"},
		{call: "now.historyLines", args: ["$", "2026-12-04T10:00:00Z"], expect: [
			"  history (BRT):",
			"    2026-12-01 06:00 BRT  backlog      1h 0m  create",
			"    2026-12-01 07:00 BRT  refine       1h 0m  move",
			"    2026-12-01 08:00 BRT  ready        22h 0m  move",
			"    2026-12-02 06:00 BRT  implementing 6h 0m  move",
			"    2026-12-02 12:00 BRT  review       1h 0m  move",
			"    2026-12-02 13:00 BRT  merged       18h 0m  move",
			"    2026-12-03 07:00 BRT  done         1d 0h (now)  move",
		]},
	]}
}

// A run line of runs.jsonl reduced (events.ts reduceRuns): UTC times, steps in the order run, no free text.
#Line: {
	started!: string
	ended:    *null | string
	outcome!: "released" | "failed" | "skipped" | "dry" | "bisect" | "stopped"
	cause:    *"" | string
	steps: *[] | [...[string, int]]
	gapMin: *null | int
	commit: *null | string
	record: *false | bool
	paused: *false | bool
}

// A release that ended 90 minutes before the next run started (a CD job's commit forced it before the gap ended, which the loop's log does not say): the gap ends
// during that run, so from then on a run is due.
_relP: #Line & {started: "2026-12-04T14:00:00Z", ended: "2026-12-04T15:07:52Z", outcome: "released", steps: [["prepare", 10], ["release", 600]], gapMin: 120, commit: "aaaaaaaa", record: true}
// The design's real line, reduced: 13:37:52 to 15:49:36 in -03:00.
_relR: #Line & {started: "2026-12-04T16:37:52Z", ended: "2026-12-04T18:49:36Z", outcome: "released", steps: [["prepare", 12], ["rehearse+preview", 6428], ["release", 1187], ["confirm", 13]], gapMin: 120, commit: "b46c894f", record: true}
_relRWant: [...df.#ReleaseEvent] & [
	{machine: "release", id: "brawl-chess", at: "2026-12-04T16:37:52.000Z", from: "waiting-gap", to: "fetching", head: "b46c894f", guard: 0, facts: {running: true, phase: "", unhandled: "", paused: false, due: false}, src: {kind: "start", ref: "b46c894f"}},
	{machine: "release", id: "brawl-chess", at: "2026-12-04T16:38:04.000Z", from: "fetching", to: "rehearsing", head: "b46c894f", guard: 1, facts: {running: true, phase: "rehearse", unhandled: "", paused: false, due: false}, src: {kind: "step", ref: "rehearse"}},
	{machine: "release", id: "brawl-chess", at: "2026-12-04T18:25:12.000Z", from: "rehearsing", to: "releasing", head: "b46c894f", guard: 0, facts: {running: true, phase: "release", unhandled: "", paused: false, due: true}, src: {kind: "step", ref: "release"}},
	{machine: "release", id: "brawl-chess", at: "2026-12-04T18:49:36.000Z", from: "releasing", to: "waiting-gap", head: "b46c894f", guard: 0, facts: {running: false, phase: "", unhandled: "", paused: false, due: false, outcome: "released", cause: "", steps: {prepare: 12, "rehearse+preview": 6428, release: 1187, confirm: 13}, runSec: 7904, gapMin: 120}, src: {kind: "end", ref: "released"}},
	{machine: "release", id: "brawl-chess", at: "2026-12-04T20:49:36.000Z", from: "waiting-gap", to: "fetching", guard: 1, facts: {running: false, phase: "", unhandled: "", paused: false, due: true}, src: {kind: "deadline", ref: "gapMin 120"}},
]

// A rehearsal that failed, with no earlier line: failed at its end, and from the end of the gap on the fix-first issue's filing is unknown.
_relF: #Line & {started: "2026-12-04T10:00:00Z", ended: "2026-12-04T10:40:00Z", outcome: "failed", cause: "rehearsalFailed", steps: [["prepare", 10], ["rehearse", 2000]], gapMin: 120, commit: "c9ecd1f7"}
_relFWant: [...df.#ReleaseEvent] & [
	{machine: "release", id: "brawl-chess", at: "2026-12-04T10:00:00.000Z", from: null, to: "fetching", head: "c9ecd1f7", guard: 0, facts: {running: true, phase: "", unhandled: "", paused: false, due: true}, src: {kind: "start", ref: "c9ecd1f7"}},
	{machine: "release", id: "brawl-chess", at: "2026-12-04T10:00:10.000Z", from: "fetching", to: "rehearsing", head: "c9ecd1f7", guard: 1, facts: {running: true, phase: "rehearse", unhandled: "", paused: false, due: true}, src: {kind: "step", ref: "rehearse"}},
	{machine: "release", id: "brawl-chess", at: "2026-12-04T10:40:00.000Z", from: "rehearsing", to: "failed", head: "c9ecd1f7", guard: 0, facts: {running: false, phase: "", unhandled: "failed", paused: false, due: false, outcome: "failed", cause: "rehearsalFailed", steps: {prepare: 10, rehearse: 2000}, runSec: 2400, gapMin: 120}, src: {kind: "end", ref: "failed"}},
	{machine: "release", id: "brawl-chess", at: "2026-12-04T12:40:00.000Z", from: "failed", to: "fetching", facts: {running: false, phase: "", paused: false, due: true}, unknown: ["unhandled"], src: {kind: "deadline", ref: "gapMin 120"}},
]

// A pause after a release, then a skip past the gap that finds nothing changed.
_relR1: #Line & {started: "2026-12-04T08:00:00Z", ended: "2026-12-04T10:00:00Z", outcome: "released", steps: [["prepare", 10], ["release", 300]], gapMin: 120, commit: "11111111", record: true}
_relPaused: #Line & {started: "2026-12-04T10:20:00Z", ended: "2026-12-04T10:20:05Z", outcome: "skipped", paused: true}
_relNothing: #Line & {started: "2026-12-04T12:10:00Z", ended: "2026-12-04T12:10:03Z", outcome: "skipped"}

// A run a signal stopped, long after the last release: it ends where it began, and the gap does not start.
_relR0: #Line & {started: "2026-12-04T04:00:00Z", ended: "2026-12-04T06:00:00Z", outcome: "released", steps: [["prepare", 10], ["release", 300]], gapMin: 120, commit: "00000000", record: true}
_relStopped: #Line & {started: "2026-12-04T09:00:00Z", ended: "2026-12-04T09:05:00Z", outcome: "stopped", cause: "signal", steps: [["prepare", 5], ["rehearse", 100]], commit: "22222222"}

// The classic order of steps.
_relClassic: #Line & {started: "2026-12-04T10:00:00Z", ended: "2026-12-04T10:11:00Z", outcome: "released", steps: [["prepare", 10], ["slot", 20], ["rehearse", 300], ["preview", 100], ["release", 200], ["confirm", 30]], gapMin: 120, commit: "33333333", record: true}

// Lines the replay leaves out: a bisect's, a skip inside the gap, and a run line that never ended.
_relBisect: #Line & {started: "2026-12-04T10:30:00Z", outcome: "bisect"}
_relPlainSkip: #Line & {started: "2026-12-04T10:40:00Z", ended: "2026-12-04T10:40:02Z", outcome: "skipped"}
_relNoEnd: #Line & {started: "2026-12-04T10:50:00Z", outcome: "failed"}
_relShort: #Line & {started: "2026-12-04T09:50:00Z", ended: "2026-12-04T10:00:00Z", outcome: "released", steps: [["prepare", 10], ["release", 120]], gapMin: 120, commit: "44444444", record: true}

// A release that made no record of its own (no notes): its record is the loop's to make, so after it the loop may be in `released`.
_relBare: #Line & {started: "2026-12-04T09:00:00Z", ended: "2026-12-04T10:00:00Z", outcome: "released", steps: [["prepare", 10], ["release", 300]], gapMin: 120, commit: "55555555"}

cases: {
	"events: a release run replays to its states: start, rehearsing from the first step, releasing, then the gap, and its deadline (the design's real line)": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relP, _relR], "brawl-chess", {since: "2026-12-04T16:00:00Z"}]},
		{keep: "r"},
		{use: "r", holds: {events: _relRWant, notes: []}},
		{call: "queue.eventShape", args: ["$r.events"], expect: []},
	]}
	"events: a failed run is failed at its end, and from the end of the gap the fix-first issue's filing is unknown: fetching with unhandled unknown": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relF], "brawl-chess"]},
		{keep: "r"},
		{use: "r", holds: {events: _relFWant}},
		{call: "queue.eventShape", args: ["$r.events"], expect: []},
		{call: "queue.unknownOf", args: ["$r.events"], expect: [["fetching", []], ["rehearsing", []], ["failed", []], ["fetching", ["unhandled"]]]},
	]}
	"events: a pause after a release, and a skip past the gap that finds nothing changed: paused at the first line, over 1.5 polls after the last, fetching when the gap ends": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relR1, _relPaused, _relNothing], "brawl-chess", {since: "2026-12-04T09:59:00Z"}]},
		{keep: "r"},
		{get: "events", holds: [
			{to: "waiting-gap", at: "2026-12-04T10:00:00.000Z", src: {kind: "end", ref: "released"}},
			{from: "waiting-gap", to: "paused", at: "2026-12-04T10:20:05.000Z", src: {kind: "skip", ref: "paused"}, facts: {paused: true}},
			{from: "paused", to: "waiting-gap", at: "2026-12-04T10:35:05.000Z", src: {kind: "deadline", ref: "paused hold 15"}, facts: {paused: false}},
			{from: "waiting-gap", to: "fetching", at: "2026-12-04T12:00:00.000Z", src: {kind: "deadline", ref: "gapMin 120"}, facts: {due: true}},
		]},
		{call: "queue.eventShape", args: ["$r.events"], expect: []},
	]}
	"events: a run a signal stopped gives no failed and no deadline: its end is still an event, with its outcome": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relR0, _relStopped], "brawl-chess", {since: "2026-12-04T08:30:00Z"}]},
		{keep: "r"},
		{get: "events", holds: [
			{from: "fetching", to: "rehearsing", at: "2026-12-04T09:00:05.000Z", src: {kind: "step", ref: "rehearse"}},
			{from: "rehearsing", to: "fetching", at: "2026-12-04T09:05:00.000Z", src: {kind: "end", ref: "stopped"}, facts: {outcome: "stopped", cause: "signal", steps: {prepare: 5, rehearse: 100}}},
		]},
		{call: "queue.jsonHas", args: ["$r.events", "deadline"], expect: false},
		{call: "queue.jsonHas", args: ["$r.events", "\"failed\""], expect: false},
		{call: "queue.jsonHas", args: ["$r.events", "gapMin"], expect: false, why: "a stopped line's gap is none"},
		{call: "queue.eventShape", args: ["$r.events"], expect: []},
	]}
	"events: the classic order of steps: rehearsing from the end of prepare, releasing from the end of the preview": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relClassic], "brawl-chess"]},
		{keep: "r"},
		{get: "events", holds: [
			{to: "fetching", at: "2026-12-04T10:00:00.000Z", src: {kind: "start", ref: "33333333"}},
			{to: "rehearsing", at: "2026-12-04T10:00:10.000Z", src: {kind: "step", ref: "slot"}},
			{to: "releasing", at: "2026-12-04T10:07:10.000Z", src: {kind: "step", ref: "release"}},
			{to: "waiting-gap", at: "2026-12-04T10:11:00.000Z", src: {kind: "end", ref: "released"}},
			{to: "fetching", at: "2026-12-04T12:11:00.000Z", src: {kind: "deadline", ref: "gapMin 120"}},
		]},
		{call: "queue.eventShape", args: ["$r.events"], expect: []},
	]}
	"events: a bisect line and a skip with no pause give no event, and a run line with no end is named, not read": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relShort, _relBisect, _relPlainSkip, _relNoEnd], "brawl-chess", {readAt: "2026-12-04T11:00:00Z"}]},
		{keep: "r"},
		{get: "events", holds: [{to: "fetching"}, {to: "releasing"}, {to: "waiting-gap"}]},
		{use: "r"},
		{get: "notes", expect: ["brawl-chess: a run line with no end time is left out"]},
	]}
	"events: the gap runs from the newest released or failed line: an older line's deadline that falls after it is none": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[#Line & {started: "2026-12-04T09:00:00Z", ended: "2026-12-04T10:00:00Z", outcome: "failed", cause: "rehearsalFailed", steps: [["prepare", 10], ["rehearse", 100]], gapMin: 120, commit: "66666666"}, #Line & {started: "2026-12-04T10:30:00Z", ended: "2026-12-04T11:00:00Z", outcome: "failed", cause: "rehearsalFailed", steps: [["prepare", 10], ["rehearse", 100]], gapMin: 120, commit: "77777777"}], "brawl-chess", {since: "2026-12-04T10:01:00Z"}]},
		{keep: "r"},
		{get: "events", holds: [
			{from: "failed", to: "fetching", at: "2026-12-04T10:30:00.000Z", src: {kind: "start", ref: "77777777"}},
			{to: "rehearsing", at: "2026-12-04T10:30:10.000Z"},
			{to: "failed", at: "2026-12-04T11:00:00.000Z", src: {kind: "end", ref: "failed"}},
			{from: "failed", to: "fetching", at: "2026-12-04T13:00:00.000Z", src: {kind: "deadline", ref: "gapMin 120"}, unknown: ["unhandled"]},
		]},
	]}
	"events: a release that made no record of its own leaves unhandled unknown at its end: waiting-gap, marked": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relBare], "brawl-chess"]},
		{keep: "r"},
		{call: "queue.unknownOf", args: ["$r.events"], expect: [["fetching", []], ["releasing", []], ["waiting-gap", ["unhandled"]], ["fetching", ["unhandled"]]]},
		{use: "r"},
		{get: "events.2.facts.unhandled", matches: "^undefined$"},
		{call: "queue.eventShape", args: ["$r.events"], expect: []},
	]}
	"events: no instant after the read is replayed": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relR], "brawl-chess", {readAt: "2026-12-04T17:00:00Z"}]},
		{get: "events"},
		{call: "queue.stateOf", args: ["$"], expect: ["fetching", "rehearsing"]},
	]}
	"events: replaying the same runs twice gives the same events": {suite: "devflow", steps: [
		{call: "queue.releaseReplayTwice", args: [[_relP, _relR, _relF, _relR1, _relPaused, _relNothing, _relBare], "brawl-chess"], holds: {same: true}},
	]}
	"events: the steps events.json takes a phase for are the steps release-cron writes": {suite: "devflow", steps: [
		{call: "queue.releaseStepNames", holds: {same: true}},
	]}
}

// A line of runs.jsonl as release-cron writes it, with the free text a `why` holds (a local path, the words of a failure) and the commit in full.
_rawReleased: {app: "brawl-chess", started: "2026-12-04T13:37:52-03:00", ended: "2026-12-04T15:49:36-03:00", gap: 120, steps: {prepare: 12, "rehearse+preview": 6428, release: 1187, confirm: 13}, outcome: "released", commit: strings.Repeat("b4", 20), revision: strings.Repeat("b4", 20), notes: "published", maps: "sent", why: "ran /Users/someone/code/x && the rehearsal failed (exit 1)"}
_rawFailed: {app: "brawl-chess", started: "2026-12-04T10:00:00Z", ended: "2026-12-04T10:40:00Z", steps: {error: 3}, outcome: "failed", cause: null, commit: "c9ecd1f7", why: "the rehearsal failed (exit 1): nothing released"}
_rawPaused: {app: "brawl-chess", started: "2026-12-04T11:00:00Z", ended: "2026-12-04T11:00:01Z", outcome: "skipped", why: "paused"}
_rawText: ["not json at all", {started: "x", outcome: "skipped"}, {started: "2026-12-04T12:00:00Z", ended: "2026-12-04T12:00:01Z", outcome: "skipped", steps: {prepare: "x"}}, {started: "2026-12-04T12:00:00Z", outcome: "mood"}, {started: "2026-12-04T12:00:00Z", outcome: "skipped", steps: {deploy: 3}}]

cases: {
	"events: a runs.jsonl line is reduced to times, steps, outcome, cause, gap, 8 hex of the commit and two bits, and its why is dropped": {suite: "devflow", steps: [
		{call: "queue.reduced", args: [[_rawReleased, _rawFailed, _rawPaused]]},
		{keep: "r"},
		{use: "r", holds: {invalid: [], runs: [
			{started: "2026-12-04T16:37:52.000Z", ended: "2026-12-04T18:49:36.000Z", outcome: "released", cause: "", steps: [["prepare", 12], ["rehearse+preview", 6428], ["release", 1187], ["confirm", 13]], gapMin: 120, commit: "b4b4b4b4", record: true, paused: false},
			{started: "2026-12-04T10:00:00.000Z", ended: "2026-12-04T10:40:00.000Z", outcome: "failed", cause: "", steps: [["error", 3]], gapMin: null, commit: "c9ecd1f7", record: false, paused: false},
			{outcome: "skipped", record: false, paused: true, commit: null},
		]}},
		{call: "queue.jsonHas", args: ["$r", "/Users"], expect: false},
		{call: "queue.jsonHas", args: ["$r", "rehearsal failed"], expect: false},
		{call: "queue.jsonHas", args: ["$r", "nothing released"], expect: false},
		{call: "queue.jsonHas", args: ["$r", "published"], expect: false, why: "notes says only that a record was made"},
		{call: "queue.jsonHas", args: ["$r", "revision"], expect: false},
	]}
	"events: a line that is not JSON, or has no start, an unknown outcome, a step it has not, or a step time that is no number, is named by its number, never by its content": {suite: "devflow", steps: [
		{call: "queue.reduced", args: [_rawText]},
		{get: "invalid", expect: [
			"brawl-chess line 1: not JSON",
			"brawl-chess line 2: no start time",
			"brawl-chess line 3: a step time that is not a number",
			"brawl-chess line 4: no outcome the loop names",
			"brawl-chess line 5: a step the loop has not",
		]},
	]}
	"events: the release events of a state directory: the whole file is replayed, the window cuts what is shown, a missing file or a bad line is named, and no why is kept": {suite: "devflow", steps: [
		{call: "queue.releaseEventsRuns", args: [{"brawl-chess": _rawText[0] + "\n" + "\(json.Marshal(_rawFailed))" + "\n", studio: null, other: "\(json.Marshal(_rawReleased))\n"}, null, 30, "2026-12-05T00:00:00Z", "rehearsal failed"]},
		{keep: "r"},
		{get: "events", expect: [
			["brawl-chess", null, "fetching", "start"],
			["brawl-chess", "fetching", "failed", "end"],
			["brawl-chess", "failed", "fetching", "deadline"],
			["other", null, "fetching", "start"],
			["other", "fetching", "rehearsing", "step"],
			["other", "rehearsing", "releasing", "step"],
			["other", "releasing", "waiting-gap", "end"],
			["other", "waiting-gap", "fetching", "deadline"],
		]},
		{use: "r"},
		{get: "unavailable", expect: ["brawl-chess line 1: not JSON: left out"]},
		{use: "r"},
		{get: "leaked", expect: false},
		{call: "queue.releaseEventsRuns", args: [{"brawl-chess": "\(json.Marshal(_rawFailed))\n", studio: null}, ["studio", "brawl-chess"], 1, "2026-12-04T11:00:00Z"]},
		{keep: "w"},
		{get: "unavailable", expect: ["studio: cannot read <dir>/studio/runs.jsonl: no such file"]},
		{use: "w"},
		{get: "events", expect: [["brawl-chess", null, "fetching", "start"], ["brawl-chess", "fetching", "failed", "end"]], why: "a missing app is named and the other is still read; the deadline is after the read"},
	]}
	"events: eventShape refuses an issue or release event with a free-text field, a role or state the machine has not, or a step it has not": {suite: "devflow", steps: [
		{call: "queue.eventShape", args: [[{machine: "issue", id: "PRONTO-1", at: "2026-12-04T10:00:00Z", from: null, to: "paused", title: "x", src: {kind: "move"}}]], matches: "title"},
		{call: "queue.eventShape", args: [[{machine: "release", id: "brawl-chess", at: "2026-12-04T10:00:00Z", from: null, to: "deploying", facts: {why: "x", steps: {deploy: 1}}, src: {kind: "end"}}]], matches: "fact why"},
		{call: "queue.eventShape", args: [[{machine: "release", id: "brawl-chess", at: "2026-12-04T10:00:00Z", from: null, to: "deploying", facts: {steps: {deploy: 1}}, src: {kind: "end"}}]], matches: "step deploy"},
	]}
}

// A pause, then a gap, then a run: the pause ends one and a half polls after its last line, and no run event says paused.
_relPause1: #Line & {started: "2026-12-04T10:20:00Z", ended: "2026-12-04T10:20:05Z", outcome: "skipped", paused: true}
_relPause2: #Line & {started: "2026-12-04T10:30:00Z", ended: "2026-12-04T10:30:05Z", outcome: "skipped", paused: true}
_relPausedB: #Line & {started: "2026-12-04T10:30:00Z", ended: "2026-12-04T10:30:06Z", outcome: "skipped", paused: true}
_relPausedC: #Line & {started: "2026-12-04T10:40:00Z", ended: "2026-12-04T10:40:07Z", outcome: "skipped", paused: true}
_relPausedD: #Line & {started: "2026-12-04T10:50:00Z", ended: "2026-12-04T10:50:08Z", outcome: "skipped", paused: true}
_relAfterPause: #Line & {started: "2026-12-04T12:10:00Z", ended: "2026-12-04T12:30:00Z", outcome: "released", steps: [["prepare", 10], ["rehearse", 300], ["release", 100]], gapMin: 120, commit: "88888888", record: true}
// A failed run, a run that starts the second it ended, and a skip written in that same second.
_relSame1: #Line & {started: "2026-12-04T09:00:00Z", ended: "2026-12-04T10:00:00Z", outcome: "failed", cause: "rehearsalFailed", steps: [["prepare", 10], ["rehearse", 300]], gapMin: 120, commit: "aaaa0001"}
_relSame2: #Line & {started: "2026-12-04T10:00:00Z", ended: "2026-12-04T10:20:00Z", outcome: "released", steps: [["prepare", 10], ["release", 100]], gapMin: 120, commit: "bbbb0002", record: true}
_relSkipTie: #Line & {started: "2026-12-04T10:00:00Z", ended: "2026-12-04T10:00:00Z", outcome: "skipped"}

cases: {
	"events: a pause lifted in the gap ends one and a half polls after its last line, and a run's start proves it over": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relR1, _relPause1, _relPause2, _relAfterPause], "brawl-chess", {since: "2026-12-04T09:59:00Z"}]},
		{keep: "r"},
		{get: "events.2", holds: {from: "paused", to: "waiting-gap", at: "2026-12-04T10:45:05.000Z", src: {kind: "deadline", ref: "paused hold 15"}, facts: {paused: false}}},
		{use: "r"},
		{get: "events.3", holds: {from: "waiting-gap", to: "fetching", at: "2026-12-04T12:00:00.000Z", src: {kind: "deadline", ref: "gapMin 120"}}},
		{use: "r"},
		{get: "events.4", holds: {to: "rehearsing", at: "2026-12-04T12:10:10.000Z", facts: {running: true, paused: false}}},
		{use: "r"},
		{get: "events"},
		{filter: "facts.paused"},
		{get: "length", expect: 1, why: "only the paused state's own event says paused: no run event does"},
		{use: "r"},
		{call: "queue.eventShape", args: ["$r.events"], expect: []},
	]}
	"events: paused lines a second or so more than ten minutes apart hold the pause on: no flicker, and it ends 1.5 polls after the last": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relR1, _relPaused, _relPausedB, _relPausedC, _relPausedD], "brawl-chess", {since: "2026-12-04T09:59:00Z"}]},
		{keep: "r"},
		{call: "queue.stateOf", args: ["$r.events"], expect: ["waiting-gap", "paused", "waiting-gap", "fetching"]},
		{use: "r"},
		{get: "events.2", holds: {at: "2026-12-04T11:05:09.500Z", src: {kind: "deadline", ref: "paused hold 15"}}},
	]}
	"events: a poll of 15 minutes holds lines 15 minutes and a second apart, and the default poll of 10 would flicker": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relR1, #Line & {started: "2026-12-04T10:20:00Z", ended: "2026-12-04T10:20:05Z", outcome: "skipped", paused: true}, #Line & {started: "2026-12-04T10:35:00Z", ended: "2026-12-04T10:35:06Z", outcome: "skipped", paused: true}, #Line & {started: "2026-12-04T10:50:00Z", ended: "2026-12-04T10:50:07Z", outcome: "skipped", paused: true}], "brawl-chess", {since: "2026-12-04T09:59:00Z", pollMin: 15}]},
		{get: "events"},
		{call: "queue.stateOf", args: ["$"], expect: ["waiting-gap", "paused", "waiting-gap", "fetching"]},
		{call: "queue.releaseReplayOf", args: [[_relR1, #Line & {started: "2026-12-04T10:20:00Z", ended: "2026-12-04T10:20:05Z", outcome: "skipped", paused: true}, #Line & {started: "2026-12-04T10:35:00Z", ended: "2026-12-04T10:35:06Z", outcome: "skipped", paused: true}, #Line & {started: "2026-12-04T10:50:00Z", ended: "2026-12-04T10:50:07Z", outcome: "skipped", paused: true}], "brawl-chess", {since: "2026-12-04T09:59:00Z"}]},
		{get: "events"},
		{call: "queue.stateOf", args: ["$"], expect: ["waiting-gap", "paused", "waiting-gap", "paused", "waiting-gap", "paused", "waiting-gap", "fetching"]},
	]}
	"events: a run that starts the second the last ended gives its own start event, and the one before keeps its end facts, head and outcome": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relSame1, _relSame2], "brawl-chess", {since: "2026-12-04T09:59:00Z"}]},
		{keep: "r"},
		{get: "events.0", holds: {at: "2026-12-04T10:00:00.000Z", from: "rehearsing", to: "failed", src: {kind: "end", ref: "failed"}, head: "aaaa0001", facts: {outcome: "failed", cause: "rehearsalFailed", steps: {prepare: 10, rehearse: 300}}}},
		{use: "r"},
		{get: "events.1", holds: {at: "2026-12-04T10:00:00.000Z", from: "failed", to: "fetching", src: {kind: "start", ref: "bbbb0002"}, head: "bbbb0002", facts: {running: true}}},
	]}
	"events: a skip written the second a failed run ended does not hide the failure": {suite: "devflow", steps: [
		{call: "queue.releaseReplayOf", args: [[_relSame1, _relSkipTie], "brawl-chess", {since: "2026-12-04T09:59:00Z"}]},
		{get: "events.0", holds: {to: "failed", at: "2026-12-04T10:00:00.000Z", src: {kind: "end", ref: "failed"}, facts: {unhandled: "failed"}}},
	]}
	"events: a cause outside #ReleaseCause is read as none and said, and the causes are release-cron/schema.cue's": {suite: "devflow", steps: [
		{call: "queue.reduced", args: [[{started: "2026-12-04T12:00:00Z", ended: "2026-12-04T12:10:00Z", outcome: "failed", cause: "mood"}, {started: "2026-12-04T13:00:00Z", ended: "2026-12-04T13:10:00Z", outcome: "failed", cause: "signal"}]]},
		{pick: ["runs.0.cause", "runs.1.cause", "notes", "invalid"], expect: ["", "signal", ["brawl-chess line 1: a cause this version does not know is read as none"], []]},
		{call: "queue.releaseStepNames", holds: {causesSame: true}},
	]}
	"events: the state directory is printed as ~/.cache/pronto/release-cron, never expanded": {suite: "devflow", steps: [
		{call: "queue.releaseEventsRuns", args: [{studio: null}, ["studio"], 1, "2026-12-04T11:00:00Z", null, true]},
		{pick: ["unavailable", "leaked"], expect: [["studio: cannot read ~/.cache/pronto/release-cron/studio/runs.jsonl: no such file"], false]},
	]}
	"events: Plane's breaker: a 429 writes what Retry-After says up to 2 minutes, else a minute, and never shortens a longer one": {suite: "devflow", steps: [
		{call: "queue.breakerWrites", args: [null, [{failure: 429, retryAfter: 5000, now: 1000000}, {failure: 429, retryAfter: 300000, now: 2000000}, {failure: 429, now: 3000000}]], expect: [5000, 120000, 60000]},
	]}
	"events: a 429 shorter than the breaker already open leaves it, and a 5xx writes 30 seconds": {suite: "devflow", steps: [
		{call: "queue.breakerWrites", args: [1090000, [{failure: 429, retryAfter: 5000, now: 1000000}, {failure: 502, now: 1100000}]], expect: [90000, 30000]},
	]}
	"events: a Plane call that gets a 429 writes the shared breaker and goes on after Retry-After": {suite: "devflow", steps: [
		{call: "queue.plane429", expect: {fetches: 2, ok: true, wrote: true}},
	]}
	"Plane diagnostic: HTTP 503": {suite: "devflow", steps: [
		{call: "queue.planeDiagnostic", args: [503], expect: {lines: ["plane: http 503 elapsed=Nms POST /workspaces/:id/projects/:id/issues/:id/comments/ page=1 breaker=open until=1000000030000"], fetches: 1, status: "rejected", duration: 30000}},
	]}
	"Plane diagnostic: HTTP 500 does not trip": {suite: "devflow", steps: [
		{call: "queue.planeDiagnostic", args: [500], expect: {lines: ["plane: http 500 elapsed=Nms POST /workspaces/:id/projects/:id/issues/:id/comments/ page=1 breaker=no-trip"], fetches: 1, status: "rejected", duration: null}},
	]}
	"Plane diagnostic: HTTP 429 retries page two after Retry-After": {suite: "devflow", steps: [
		{call: "queue.planeDiagnostic", args: [429], expect: {lines: ["plane: http 429 elapsed=Nms GET /workspaces/:id/projects/:id/issues/ page=2 breaker=open until=1000000000020"], fetches: 3, status: "fulfilled", duration: 20}},
	]}
	"Plane diagnostic: timeout": {suite: "devflow", steps: [
		{call: "queue.planeDiagnostic", args: ["timeout"], expect: {lines: ["plane: timeout elapsed=Nms POST /workspaces/:id/projects/:id/issues/:id/comments/ page=1 breaker=open until=1000000030000"], fetches: 1, status: "rejected", duration: 30000}},
	]}
	"Plane diagnostic: transport": {suite: "devflow", steps: [
		{call: "queue.planeDiagnostic", args: ["network"], expect: {lines: ["plane: transport elapsed=Nms POST /workspaces/:id/projects/:id/issues/:id/comments/ page=1 breaker=no-trip"], fetches: 1, status: "rejected", duration: null}},
	]}
	"Plane diagnostic: local-slot": {suite: "devflow", steps: [
		{call: "queue.planeDiagnostic", args: ["slot"], expect: {lines: ["plane: local-slot elapsed=Nms POST /workspaces/:id/projects/:id/issues/:id/comments/ page=1 breaker=no-trip"], fetches: 0, status: "rejected", duration: null}},
	]}
	"events: Plane gives waiting reads a turn before the next page and releases a failed request": {suite: "devflow", steps: [
		{call: "queue.planeQueue", args: [200], expect: {order: ["projects", "states", "labels", "next"], results: ["fulfilled", "fulfilled", "fulfilled"], slots: 0}},
		{call: "queue.planeQueue", args: [400], expect: {order: ["projects", "states", "labels"], results: ["rejected", "fulfilled", "fulfilled"], slots: 0}},
		{call: "queue.planeTickets", expect: {during: ["call-1", "live"], after: ["live"]}},
	]}
	"events: the events of every replay fixture pass cue vet against #IssueEvent and #ReleaseEvent, so the JS shape check cannot drift": {suite: "devflow", steps: [
		{call: "queue.issueReplayOf", args: [_issueTour, _issueRoles]},
		{get: "events"},
		{call: "queue.vetEvents", args: ["#IssueEvent", "$"], holds: {ok: true, count: 7}},
		{call: "queue.releaseReplayOf", args: [[_relP, _relR, _relF, _relR1, _relPause1, _relPause2, _relAfterPause, _relSame1, _relSame2], "brawl-chess"]},
		{get: "events"},
		{call: "queue.vetEvents", args: ["#ReleaseEvent", "$"], holds: {ok: true}},
		{call: "queue.releaseReplayOf", args: [[_relR0, _relStopped, _relClassic, _relBare], "other"]},
		{get: "events"},
		{call: "queue.vetEvents", args: ["#ReleaseEvent", "$"], holds: {ok: true}},
	]}
}

cases: {
	"devflow token: the gcloud configuration whose project is the token's is used for the secrets call alone": {suite: "devflow", steps: [
		{call: "queue.tokenRuns", args: [[{name: "default", project: "other", active: true}, {name: "pronto", project: "tok-a"}], "tok-a"], expect: {calls: [["list", null], ["access", "pronto"]], got: true}},
	]}
	"devflow token: a configuration the environment already names is left alone, and no list is read": {suite: "devflow", steps: [
		{call: "queue.tokenRuns", args: [[{name: "pronto", project: "tok-b"}], "tok-b", "mine"], expect: {calls: [["access", null]], got: true}},
	]}
	"devflow token: with no configuration of that project gcloud is called as before": {suite: "devflow", steps: [
		{call: "queue.tokenRuns", args: [[{name: "default", project: "other", active: true}], "tok-c"], expect: {calls: [["list", null], ["access", null]], got: true}},
	]}
	"devflow token: when the active configuration is the token's project's, no override is added, however many others have it": {suite: "devflow", steps: [
		{call: "queue.tokenRuns", args: [[{name: "first", project: "tok-d"}, {name: "mine", project: "tok-d", active: true}], "tok-d"], expect: {calls: [["list", null], ["access", null]], got: true}},
	]}
	"devflow token: an override whose read fails is tried once more with none": {suite: "devflow", steps: [
		{call: "queue.tokenRuns", args: [[{name: "default", project: "other", active: true}, {name: "pronto", project: "tok-e"}], "tok-e", null, {failUnder: "pronto"}], expect: {calls: [["list", null], ["access", "pronto"], ["access", null]], got: true}},
	]}
	"devflow token: the choice is kept for the process: the second call lists nothing": {suite: "devflow", steps: [
		{call: "queue.tokenRuns", args: [[{name: "default", project: "other", active: true}, {name: "pronto", project: "tok-f"}], "tok-f", null, {times: 2}], expect: {calls: [["list", null], ["access", "pronto"], ["access", "pronto"]], got: true}},
	]}
	"events: flow keeps what it read when a later read hits Plane's limit": {suite: "devflow", steps: [
		{call: "queue.flowLimited", args: [_flowPair & {limitAfter: 1}], expect: {threw429: true, saves: 1, held: 1}},
	]}

	"links: the list's title, branch and paths are reduced at once to the issue key and the apps, and none of them reaches the result or the cache": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {extra: {title: "PRONTO-12 a secret title", headRefName: "feat/secret-slug", files: [{path: "apps/brawl-chess/x.ts"}, {path: "apps/aprende/y.ts"}, {path: "apps/brawl-chess/z.ts"}, {path: "docs/private-notes.md"}]}, leak: ["secret title", "feat/secret-slug", "private-notes", "x.ts"]}], holds: {links: [{"bsoneca/pronto#7": {keys: ["PRONTO-12"], apps: ["aprende", "brawl-chess"]}}], leaked: false}},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {extra: {title: "a chore", headRefName: "pronto-9/slug", files: []}}], holds: {links: [{"bsoneca/pronto#7": {keys: ["PRONTO-9"], apps: []}}]}, why: "the branch names the key when the title does not"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {extra: {title: "a chore", headRefName: "chore/x"}}], holds: {links: [{"bsoneca/pronto#7": {keys: [], apps: []}}]}, why: "no key and no files: a link with neither"},
	]}
	"full: opts.full returns every event of the pull requests read, not only those of the window": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-10T00:00:00Z", updatedAt: "2026-12-04T10:40:00Z"}]], holds: {states: [[]]}},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-10T00:00:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {full: true}], holds: {states: [["checking", "green", "automerge-stuck"]]}},
	]}
	"coverage: a read says what it left out: the limit, the budget, a skip on purpose, and a pull request nobody needs; the budget is one line for all of them": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {numbers: [7, 8], limit: 2}], holds: {coverage: [{listed: true, limitHit: true, partial: true}]}, why: "the list filled its limit: older pull requests are not in it"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {numbers: [7, 8, 9], remaining: 50}], holds: {reads: [0], coverage: [{read: 0, total: 3, partial: true}]}},
		{get: "unavailable.0.length", expect: 1, why: "three pull requests, one line"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {numbers: [7, 8, 9], remaining: 50}]},
		{get: "unavailable.0.0", matches: "3 of 3 PRs not read \\(GraphQL budget: 50 points left\\)"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {options: {maxPoints: 0}}], holds: {reads: [0], coverage: [{partial: true}]}, why: "a run that may spend no points reads nothing new"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {options: {terminalOnly: true}}], holds: {reads: [0], coverage: [{partial: false, total: 1}]}, why: "an open pull request that is not cached is skipped on purpose: no gap"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {wantedNone: true}], holds: {reads: [0], coverage: [{partial: false, refused: 1}]}, why: "a pull request that belongs to no issue of the window is not read: counted as refused, which makes only the last window partial (flowsnap), not the list"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {wantedNone: true}]},
		{get: "unavailable.0.0", matches: "none belongs to an issue of the window"},
	]}
	"links: a title or branch that names two issues links the pull request to both, once each": {suite: "devflow", steps: [
		{call: "devflow.keysOf", args: ["PRONTO", "PRONTO-3 and pronto-4 (PRONTO-3)", "feat/pronto-5/x"], expect: ["PRONTO-3", "PRONTO-4", "PRONTO-5"]},
		{call: "devflow.keysOf", args: ["PRONTO", "a chore", null], expect: []},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}], {extra: {title: "PRONTO-3 and PRONTO-4: both", headRefName: "pronto-5/slug", files: []}}], holds: {links: [{"bsoneca/pronto#7": {keys: ["PRONTO-3", "PRONTO-4", "PRONTO-5"], apps: []}}]}},
	]}
	"budget: the points cap is the run's, shared by repositories; a cached pull request is no gap under an exhausted budget": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8]}], {sharedCost: true, costPerRead: 1, options: {maxPoints: 1}}], holds: {reads: [1, 1], cost: {spent: 1, reads: 1, cached: 0}, coverage: [{partial: false}, {partial: true, refused: 0}]}, why: "the second repository finds the run's one point spent"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8]}], {sharedCost: true, costPerRead: 1, rateFails: true, options: {maxPoints: 1}}], holds: {reads: [1, 1], cost: {spent: 1}}, why: "with the rate limit unreadable, the run's spending is still the cost of the answers it received"},
		{call: "queue.prEventsRuns", args: [_flowStub, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).pr, (#Open & {ciEnd: "2026-12-04T10:20:00Z"}).nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z"}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", remaining: 50}], {sharedCost: true}], holds: {reads: [1, 1], coverage: [{partial: false}, {partial: false}], cost: {reads: 1, cached: 1}}, why: "the second run is served from the cache: no gap though the budget is exhausted; the progress counts it apart"},
	]}
	"points: two windows alternating: maxPoints stops at the right read": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8]}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [9]}, {now: "2026-12-04T10:48:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [10]}, {now: "2026-12-04T10:49:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [11]}, {now: "2026-12-04T10:50:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [12]}], {sharedCost: true, cost: 100, windows: [3787, 4068], options: {maxPoints: 350}}], holds: {reads: [1, 2, 3, 4, 4, 4], cost: {spent: 400, reads: 4, cached: 0}}, why: "answers that alternate between two windows of the rate limit: the run counts 100 points a read and stops at the fourth, which passes 350"},
	]}
	"points: another session's spending is not this run's": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8]}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [9]}, {now: "2026-12-04T10:48:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [10]}, {now: "2026-12-04T10:49:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [11]}, {now: "2026-12-04T10:50:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [12]}], {sharedCost: true, cost: 10, elsewhere: 300, options: {maxPoints: 35}}], holds: {reads: [1, 2, 3, 4, 4, 4], cost: {spent: 40, reads: 4, cached: 0}}, why: "another session spends 300 points between two answers: that is not this run"},
	]}
	"points: six reads in parallel count each point once": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7,8,9,10,11,12]}], {sharedCost: true, cost: 5, windows: [3787, 4068]}], holds: {reads: [6], cost: {spent: 30, reads: 6, cached: 0}}, why: "six reads in parallel: each point once"},
	]}
	"points: two repositories sharing one cost count each point once": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{repo: "bsoneca/pronto", now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7,8,9]}, {repo: "bsoneca/other", now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7,8,9]}], {sharedCost: true, cost: 5, windows: [3787, 4068]}], holds: {reads: [3, 6], cost: {spent: 30, reads: 6, cached: 0}}, why: "two repositories sharing one cost: each point once"},
	]}
	"points: an answer with no cost adds 0": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7,8]}], {sharedCost: true, noCost: true, costPerRead: 50}], holds: {reads: [2], cost: {spent: 0, reads: 2, cached: 0}}, why: "an answer with no cost adds 0, whatever fell in what is left"},
	]}
	"points: the rate-limit question counts": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}], {sharedCost: true, cost: 1, rateCost: 2}], holds: {reads: [1], cost: {spent: 3, reads: 1, cached: 0}}, why: "the rate-limit question itself counts"},
	]}
	"points: a pull request whose read fails after answers still counts them": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}], {sharedCost: true, cost: 1, forever: true}], holds: {reads: [20], cost: {spent: 20, reads: 1, cached: 0}}, why: "a pull request whose read fails after answers: the answers cost their points"},
	]}
	"points: a call that fails with no answer adds nothing": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7], readFails: true}], {sharedCost: true, cost: 1}], holds: {reads: [1], cost: {spent: 0, reads: 1, cached: 0}}, why: "a call that fails with no answer: its cost is unknown, nothing is added"},
	]}
	"points: the follow-up query of suites counts": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _droppedNodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7], follow: _suiteFollow}], {sharedCost: true, cost: 3, followCost: 5}], holds: {reads: [1], cost: {spent: 8, reads: 1, cached: 0}}, why: "the follow-up query of suites counts"},
	]}
	"points: the follow-up query of runs counts": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _ciPr, _runPages, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7], follow: _runFollow}], {sharedCost: true, cost: 3, followCost: 7}], holds: {reads: [1], cost: {spent: 10, reads: 1, cached: 0}}, why: "the follow-up query of runs counts"},
	]}
	"points: the LOW floor still stops a run": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8]}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [9]}], {sharedCost: true, cost: 1, elsewhere: 1000, remaining: 3500, options: {maxPoints: 100000}}], holds: {reads: [1, 2, 2], cost: {spent: 2}}, why: "the LOW floor still stops a run, on the lowest remaining seen"},
	]}
	"points: the half-of-the-hourly-limit floor still stops a run": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{hourly: 6000, now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {hourly: 6000, now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8]}], {sharedCost: true, cost: 1, elsewhere: 1000, remaining: 5000, options: {maxPoints: 100000}}], holds: {reads: [1, 1], cost: {spent: 1}}, why: "the half-of-the-hourly-limit floor still stops a run, on the lowest remaining seen"},
	]}
	"points: error answers count their cost: the run stops at maxPoints and reports what was charged": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7]}, {now: "2026-12-04T10:46:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [8]}, {now: "2026-12-04T10:47:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [9]}, {now: "2026-12-04T10:48:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [10]}, {now: "2026-12-04T10:49:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [11]}, {now: "2026-12-04T10:50:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [12]}, {now: "2026-12-04T10:51:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [13]}, {now: "2026-12-04T10:52:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [14]}, {now: "2026-12-04T10:53:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [15]}, {now: "2026-12-04T10:54:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [16]}, {now: "2026-12-04T10:55:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [17]}, {now: "2026-12-04T10:56:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [18]}], {sharedCost: true, cost: 10, errorBody: true, okEvery: 4, options: {maxPoints: 100}}], holds: {reads: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 10, 10], cost: {spent: 100, reads: 10, cached: 0}}, why: "three reads in four fail with errors (gh exits 1 and prints the body): their 10 points each are charged, and the run stops after the tenth read"},
	]}
	"points: error answers say how many points are left: the LOW floor stops the run": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7, 8, 9, 10, 11, 12, 13, 14]}], {sharedCost: true, errorBody: true, errorRemaining: 100}], holds: {reads: [4], cost: {reads: 4}}, why: "every read fails saying 100 points are left (LOW is 200): the four in flight finish, the other four are not read"},
	]}
	"points: a negative cost adds 0": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7, 8]}], {sharedCost: true, cost: -5, rateCost: -1}], holds: {reads: [2], cost: {spent: 0, reads: 2, cached: 0}}, why: "a cost below zero is no cost"},
	]}
	"points: the lowest points left in the main read is kept: a low figure followed by a high one still refuses the next read": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7, 8, 9, 10, 11, 12]}], {sharedCost: true, cost: 1, windows: [4000, 4000, 100, 4000, 4000, 4000, 4000]}], holds: {reads: [4], cost: {spent: 4, reads: 4, cached: 0}}, why: "the rate limit and the first read say 4000, the second read 100 (under LOW), the next ones 4000: the last figure is not the floor"},
	]}
	"points: maxPoints with no shared cost counts this call's own spending": {suite: "devflow", steps: [
		{call: "queue.prEventsRuns", args: [_flowStub, _okOpen.pr, _okOpen.nodes, [{now: "2026-12-04T10:45:00Z", updatedAt: "2026-12-04T10:40:00Z", numbers: [7, 8, 9, 10, 11, 12, 13, 14]}], {cost: 100, options: {maxPoints: 150}}], holds: {reads: [4], coverage: [{partial: true}]}, why: "the four in flight spend 400 and the other four are not read"},
	]}
}

_okOpen: #Open & {ciEnd: "2026-12-04T10:20:00Z"}
