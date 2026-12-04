// The dev flow's JS (devflow/flow.js) held to its specification, devflow/workflow.cue: the table of
// where each event moves an issue (moveFor), and the queue cases of devflow/workflow_cases.cue (pullOrder's
// order, mayStart's answer for each issue). The cases are generated from those files, so changing a rule in
// one place and not the other fails here. `next` is the first issue of the order that mayStart allows, and
// `cue vet -c=false ./devflow` holds #Next to it; these cases hold flow.js to the order and to each answer.
package unit

import (
	"list"
	df "github.com/bsoneca/pronto-plugins/devflow"
)

// Every role an issue may be in, and Cancelled, which no event moves.
_roles: list.Concat([df.workflow.issue.roles, ["cancelled"]])

// The words Plane gives each priority (the flow's `priorities`).
_board: {P0: "urgent", P1: "high", P2: "medium", P3: "low", none: "none"}

// Every source of the workflow that quotes a file, held to the file it quotes.
_quotes: [
	for r in df.workflow.issue.rules if r.src.quote != _|_ {r.src},
	for r in df.workflow.queue.rules if r.src.quote != _|_ {r.src},
	for _, st in df.workflow.lane.states if st.src.quote != _|_ {st.src},
	for r in df.workflow.lane.forbid if r.src.quote != _|_ {r.src},
]

_prOpts: {repo: "bsoneca/pronto", now: "2026-12-04T12:00:00Z", checks: {ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"]}}

// `gh pr view` output as fixtures, and the facts flow.js prFactsOf reads from each (prs.ts prFacts only calls gh).
_prViews: {
	"the owner's .github change, green for 90 minutes, held for its head, reviewed by Opus": {
		opts: _prOpts
		head: "abcdef01"
		view: {
			state:       "OPEN"
			isDraft:     false
			mergeable:   "MERGEABLE"
			baseRefName: "main"
			headRefOid:  "abcdef0123456789abcdef0123456789abcdef01"
			labels: []
			author: {login: "bsoneca"}
			files: [{path: ".github/workflows/automerge.yml"}, {path: ".github/gcp-engine.pin"}]
			autoMergeRequest: {mergeMethod: "SQUASH"}
			statusCheckRollup: [
				{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
				{name: "gate", status: "COMPLETED", conclusion: "SKIPPED", completedAt: "2026-12-04T10:30:00Z"},
				{name: "review (security)", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
				{name: "review (practices)", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
			]
			comments: [
				{body: "<!-- automerge: gate-changed-abcdef01 -->", authorAssociation: "NONE", createdAt: "2026-12-04T10:31:00Z"},
				{body: "<!-- opus-review: abcdef01 code=pass security=n/a -->", authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z"},
			]
		}
		facts: {merged: false, open: true, draft: false, baseMain: true, conflict: false, ci: "success", gate: "success", codexSecurity: "pass", codexPractices: "pass", round: 0, redOther: false, held: true, ownerOnlyGithub: true, opusCode: true, opusSecurity: true, p2Unfiled: 0, armed: true, greenMin: 90}
	}
	"a stacked pull request, a Codex block in round 3 with two P2 and one filed, a marker for another head and a failing scanner": {
		opts: _prOpts
		head: "0badc0de"
		view: {
			state:       "OPEN"
			isDraft:     false
			mergeable:   "CONFLICTING"
			baseRefName: "pronto-1/base"
			headRefOid:  "0badc0de00000000000000000000000000000000"
			labels: [{name: "no-automerge"}]
			author: {login: "someone"}
			files: [{path: ".github/a.yml"}, {path: "apps/x/y.cue"}]
			autoMergeRequest: null
			statusCheckRollup: [
				{name: "ci", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T11:00:00Z"},
				{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T09:00:00Z"},
				{name: "gate", status: "IN_PROGRESS", conclusion: "", completedAt: ""},
				{name: "review (security)", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T11:00:00Z"},
				{name: "review (practices)", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T11:00:00Z"},
				{name: "semgrep", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T11:00:00Z"},
				{name: "older", status: "COMPLETED", conclusion: "CANCELLED", completedAt: "2026-12-04T11:00:00Z"},
			]
			comments: [
				{body: "<!-- codex-state: head=0badc0de round=2 -->", authorAssociation: "NONE", createdAt: "2026-12-04T09:10:00Z"},
				{body: "<!-- codex-state: head=0badc0de round=3 -->\n- **P1** a.ts:1 bad\n- **P2** b.ts:2 meh\n2. P2 c.ts:3 meh too\n- P3 d.ts:4 nit", authorAssociation: "NONE", createdAt: "2026-12-04T11:01:00Z"},
				{body: "p2: PRONTO-12 codex: b.ts:2", authorAssociation: "OWNER", createdAt: "2026-12-04T11:05:00Z"},
				{body: "<!-- opus-review: 11111111 code=pass security=pass -->", authorAssociation: "OWNER", createdAt: "2026-12-04T11:06:00Z"},
				{body: "<!-- opus-review: 0badc0de code=pass security=pass -->", authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T11:07:00Z"},
			]
		}
		facts: {merged: false, open: true, draft: false, noAutomerge: true, baseMain: false, conflict: true, ci: "failure", gate: "pending", codexSecurity: "block", codexPractices: "pass", round: 3, redOther: true, held: false, ownerOnlyGithub: false, opusCode: false, opusSecurity: false, p2Unfiled: 1, armed: false, greenMin: 0}
	}
}

cases: {
	"devflow workflow: every quote is in the file it names, word for word": {suite: "devflow", steps: [
		{call: "queue.quotesMissing", args: [[for s in _quotes {file: s.file, quote: s.quote}]], expect: []},
	]}
	for e in df.workflow.issue.events {
		"devflow workflow: \(e) moves an issue as workflow.cue says, for each role and way to end": {suite: "devflow", steps: [
			for r in _roles for d in df.workflow.issue.dones {
				{call: "devflow.moveFor", args: [e, r, d], expect: [if df.workflow.issue.moves[e][r][d] != _|_ {df.workflow.issue.moves[e][r][d]}, null][0]}
			},
		]}
	}

	"devflow workflow: the PR machine the JS reads is the one workflow_pr.cue exports": {suite: "devflow", steps: [
		{call: "devflow.prMachine", expect: df.workflow.pr},
	]}
	for n, c in df.prCases {
		"devflow workflow: PR machine, \(n)": {suite: "devflow", steps: [
			{call: "devflow.prState", args: [df.workflow.pr, c.facts], holds: {state: c.want.state, steps: c.want.steps, before: [for b in c.want.before {name: b}]}},
		]}
	}
	for n, c in _prViews {
		"devflow workflow: PR facts, \(n)": {suite: "devflow", steps: [
			{call: "devflow.prFactsOf", args: [c.view, c.opts], holds: {head: c.head, facts: c.facts}},
		]}
	}

	for n, c in df.queueCases {
		let pulls = [for q in c.in.ready {
			key:      q.key
			sequence: q.sequence
			jump:     q.bug && list.Contains(c.in.jump, q.priority)
			p0:       jump && q.priority == "P0"
			readyAt:  q.readyAt
			filedAt:  q.filedAt
			if q.umbrella != _|_ {umbrella: q.umbrella}
		}]
		"devflow workflow: queue, \(n)": {suite: "devflow", steps: [
			if c.want.order != _|_ {
				{call: "devflow.pullOrder", args: [pulls, c.in.order]}
			},
			if c.want.order != _|_ {
				{map: {get: "key"}, expect: c.want.order}
			},
			for q in c.in.ready {
				{call: "devflow.jumps", args: [_board[q.priority], q.bug, [for j in c.in.jump {_board[j]}]], expect: q.bug && list.Contains(c.in.jump, q.priority)}
			},
			for q in c.in.ready {
				{call: "devflow.mayStart", args: [c.in.lane.busy, c.in.lane.slots, q.priority, "engineer", "P0", {reserved: c.in.lane.reserved, featureBusy: c.in.lane.featureBusy, feature: q.feature}], holds: {ok: (df.#Next & {in: c.in}).may[q.key]}}
			},
		]}
	}
}
