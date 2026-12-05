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

// A small `flow --json` output as flowStatus gives it: PRONTO-1 completed in the window (moves in `transitions`, still
// Merged), and the open issues in each wait state in `waiting`.
_flowData: {
	window: 7
	stats: {
		count: 2
		lead: {p50: 172800000, p85: 345600000, count: 1}
		leadToMerged: {p50: 129600000, p85: 129600000, count: 1}
		perDay:     0.5
		efficiency: 0.25
		roles: {
			refine: {p50: 3600000, p85: 3600000, share: 0.05}
			implementing: {p50: 43200000, p85: 43200000, share: 0.2}
			backlog: {p50: 7200000, p85: 7200000, share: 0.05}
			ready: {p50: 21600000, p85: 21600000, share: 0.1}
			review: {p50: 21600000, p85: 21600000, share: 0.1}
			merged: {p50: 86400000, p85: 86400000, share: 0.5}
			live: {p50: 0, p85: 0, share: 0}
		}
		biggestWait: {role: "merged", share: 0.5}
	}
	transitions: [
		{key: "PRONTO-1", from: null, to: "Implementing", at: "2026-12-03T12:00:00Z"},
		{key: "PRONTO-1", from: "Implementing", to: "Review", at: "2026-12-04T10:00:00Z"},
		{key: "PRONTO-1", from: "Review", to: "Merged", at: "2026-12-05T20:00:00Z"},
	]
	waiting: [
		{key: "PRONTO-2", state: "Review", role: "review", since: "2026-12-05T08:00:00Z"},
		{key: "PRONTO-3", state: "Review", role: "review", since: "2026-12-05T20:00:00Z"},
		{key: "PRONTO-1", state: "Merged", role: "merged", since: "2026-12-05T20:00:00Z"},
	]
}

_prOpts: {repo: "bsoneca/pronto", now: "2026-12-04T12:00:00Z", checks: {ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"]}}

_sha:  "abcdef0123456789abcdef0123456789abcdef01"
_sha2: "0badc0de00000000000000000000000000000000"

// A pull request of the owner's, as `gh pr view` and `gh api .../comments` give it, that departs from `_clean`.
_clean: {
	state:       "OPEN"
	isDraft:     false
	mergeable:   *"MERGEABLE" | string
	baseRefName: *"main" | string
	headRefOid:  *_sha | string
	labels: *[] | [...]
	author: *{login: "bsoneca"} | {...}
	files: *[{path: ".github/workflows/automerge.yml"}, {path: ".github/gcp-engine.pin"}] | [...]
	changedFiles:      *2 | int
	isCrossRepository: *false | bool
	autoMergeRequest: *{mergeMethod: "SQUASH"} | null
	statusCheckRollup: *[
		{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
		{name: "gate", status: "COMPLETED", conclusion: "SKIPPED", completedAt: "2026-12-04T10:30:00Z"},
		{name: "review (security)", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
		{name: "review (practices)", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
	] | [...]
	comments: *[] | [...]
}

// `gh` exports the completion of a run that has not finished as the year 1.
_zero: "0001-01-01T00:00:00Z"

// `gh pr view` output as fixtures, and the facts flow.js prFactsOf reads from each (prs.ts prFacts only calls gh).
_prViews: {
	"the owner's .github change, green for 90 minutes, held for its head by the owner's merge token, reviewed by Opus": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "automerge: changes .github/workflows.\n<!-- automerge: gate-changed-abcdef01 -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
				{body: "<!-- opus-review: \(_sha) code=pass security=n/a -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
			]
		}
		facts: {merged: false, open: true, draft: false, noAutomerge: false, baseMain: true, conflict: false, ci: "success", gate: "success", codexSecurity: "pass", codexPractices: "pass", round: 0, redOther: false, held: true, ownerOnlyGithub: true, ownerYes: false, opusCode: true, opusSecurity: true, p2Unfiled: 0, armed: true, leadMerges: false, greenMin: 90}
	}
	"a rerun of ci that has not finished (gh's zero completion) beats the old pass": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			statusCheckRollup: [
				{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
				{name: "ci", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-04T11:50:00Z", completedAt: _zero},
				{name: "gate", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:30:00Z"},
				{name: "review (security)", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-04T11:50:00Z", completedAt: _zero},
			]
		}
		facts: {ci: "pending", gate: "success", codexSecurity: "none", codexPractices: "none", greenMin: 0}
	}
	"a repository where the lead merges no-automerge pull requests: the fact is set from the opts": {
		opts: _prOpts & {leadMerges: true}
		head: "abcdef01"
		view: _clean & {labels: [{name: "no-automerge"}]}
		facts: {noAutomerge: true, leadMerges: true}
	}
	"commit statuses: ci passed, the gate is pending, a failed lint status is red, its older pass is not": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			statusCheckRollup: [
				{context: "ci", state: "SUCCESS", startedAt: "2026-12-04T10:00:00Z"},
				{context: "gate", state: "PENDING", startedAt: "2026-12-04T11:00:00Z"},
				{context: "lint", state: "ERROR", startedAt: "2026-12-04T08:00:00Z"},
				{context: "lint", state: "SUCCESS", startedAt: "2026-12-04T09:00:00Z"},
				{context: "lint", state: "FAILURE", startedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {ci: "success", gate: "pending", redOther: true, greenMin: 0}
	}
	"a stacked pull request: Codex round 3 from the bot, a cancelled review is none, only the newest run of a name counts, Opus pass revoked by a later fail": {
		opts: _prOpts
		head: "0badc0de"
		view: _clean & {
			mergeable:   "CONFLICTING"
			baseRefName: "pronto-1/base"
			headRefOid:  _sha2
			labels: [{name: "no-automerge"}]
			author: {login: "someone"}
			files: [{path: ".github/a.yml"}, {path: "apps/x/y.cue"}]
			changedFiles:     2
			autoMergeRequest: null
			statusCheckRollup: [
				{name: "ci", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T11:00:00Z"},
				{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T09:00:00Z"},
				{name: "gate", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-04T11:10:00Z", completedAt: _zero},
				{name: "review (security)", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T11:00:00Z"},
				{name: "review (practices)", status: "COMPLETED", conclusion: "CANCELLED", completedAt: "2026-12-04T11:00:00Z"},
				{name: "semgrep", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T10:00:00Z"},
				{name: "semgrep", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T11:00:00Z"},
				{context: "lint", state: "FAILURE", startedAt: "2026-12-04T11:00:00Z"},
				{name: "older", status: "COMPLETED", conclusion: "CANCELLED", completedAt: "2026-12-04T11:00:00Z"},
			]
			comments: [
				{body: "<!-- codex-review: security -->\n<!-- codex-state: head=\(_sha2) round=2 -->\n- **P2** `a.ts:1` old", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T09:10:00Z", updatedAt: "2026-12-04T09:10:00Z"},
				{body: "<!-- codex-review: security -->\n<!-- codex-state: head=\(_sha2) round=3 -->\n- **P1** `a.ts:1` bad\n- **P2** `b.ts:2` meh\n- **P2** `c.ts:3` meh too\n- **P3** `d.ts:4` nit", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T09:10:00Z", updatedAt: "2026-12-04T11:01:00Z"},
				{body: "<!-- codex-review: practices -->\n- **P2** `d.ts:4` practice", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T11:01:00Z"},
				{body: "p2: PRONTO-12 security: b.ts:2", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:05:00Z", updatedAt: "2026-12-04T11:05:00Z"},
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:06:00Z", updatedAt: "2026-12-04T11:06:00Z"},
				{body: "<!-- opus-review: \(_sha2) code=fail security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:08:00Z", updatedAt: "2026-12-04T11:08:00Z"},
				{body: "<!-- opus-review: \(_sha) code=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:09:00Z", updatedAt: "2026-12-04T11:09:00Z"},
			]
		}
		facts: {noAutomerge: true, baseMain: false, conflict: true, ci: "failure", gate: "pending", codexSecurity: "block", codexPractices: "none", round: 3, redOther: true, held: false, ownerOnlyGithub: false, ownerYes: false, opusCode: false, opusSecurity: true, p2Unfiled: 2, armed: false, leadMerges: false, greenMin: 0}
	}
	"forged markers are ignored: a stranger's round, held marker, p2 reply and Opus pass": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- codex-review: security -->\n<!-- codex-state: head=\(_sha) round=2 -->\n- **P2** `b.ts:2` real", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
				{body: "<!-- codex-state: head=\(_sha) round=9 -->", author: {login: "evil"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:01:00Z", updatedAt: "2026-12-04T10:01:00Z"},
				{body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "evil"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:02:00Z", updatedAt: "2026-12-04T10:02:00Z"},
				{body: "p2: PRONTO-13 security: b.ts:2", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:03:00Z", updatedAt: "2026-12-04T10:03:00Z"},
				{body: "<!-- opus-review: \(_sha) code=pass security=pass -->", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:04:00Z", updatedAt: "2026-12-04T10:04:00Z"},
			]
		}
		facts: {round: 2, held: false, opusCode: false, opusSecurity: false, p2Unfiled: 1}
	}
	"the owner's .github change is not owner-only when gh listed fewer files than changed": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {changedFiles: 130}
		facts: {ownerOnlyGithub: false}
	}
	"an owner-yes held-file marker after its ask, for this head, is the owner's yes": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- owner-ask: held-file \(_sha) -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
				{body: "<!-- owner-yes: held-file \(_sha) -->\n> yes, merge it", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
			]
		}
		facts: {ownerYes: true}
	}
	"a stranger's owner-yes marker, or one for another head, is no yes": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- owner-ask: held-file \(_sha) -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
				{body: "<!-- owner-yes: held-file \(_sha) -->\n> yes", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
				{body: "<!-- owner-yes: held-file 0000000000000000000000000000000000000000 -->\n> yes", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:33:00Z", updatedAt: "2026-12-04T10:33:00Z"},
			]
		}
		facts: {ownerYes: false}
	}
	"the owner's .github change from a fork is not owner-only": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {isCrossRepository: true}
		facts: {ownerOnlyGithub: false}
	}
}

_prOpts: {repo: "bsoneca/pronto", now: "2026-12-04T12:00:00Z", checks: {ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"]}}

_sha:  "abcdef0123456789abcdef0123456789abcdef01"
_sha2: "0badc0de00000000000000000000000000000000"

// A pull request of the owner's, as `gh pr view` and `gh api .../comments` give it, that departs from `_clean`.
_clean: {
	state:       "OPEN"
	isDraft:     false
	mergeable:   *"MERGEABLE" | string
	baseRefName: *"main" | string
	headRefOid:  *_sha | string
	labels: *[] | [...]
	author: *{login: "bsoneca"} | {...}
	files: *[{path: ".github/workflows/automerge.yml"}, {path: ".github/gcp-engine.pin"}] | [...]
	changedFiles:      *2 | int
	isCrossRepository: *false | bool
	autoMergeRequest: *{mergeMethod: "SQUASH"} | null
	statusCheckRollup: *[
		{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
		{name: "gate", status: "COMPLETED", conclusion: "SKIPPED", completedAt: "2026-12-04T10:30:00Z"},
		{name: "review (security)", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
		{name: "review (practices)", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
	] | [...]
	comments: *[] | [...]
}

// `gh` exports the completion of a run that has not finished as the year 1.
_zero: "0001-01-01T00:00:00Z"

// `gh pr view` output as fixtures, and the facts flow.js prFactsOf reads from each (prs.ts prFacts only calls gh).
_prViews: {
	"the owner's .github change, green for 90 minutes, held for its head by the owner's merge token, reviewed by Opus": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "automerge: changes .github/workflows.\n<!-- automerge: gate-changed-abcdef01 -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
				{body: "<!-- opus-review: \(_sha) code=pass security=n/a -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
			]
		}
		facts: {merged: false, open: true, draft: false, noAutomerge: false, baseMain: true, conflict: false, ci: "success", gate: "success", codexSecurity: "pass", codexPractices: "pass", round: 0, redOther: false, held: true, ownerOnlyGithub: true, ownerYes: false, opusCode: true, opusSecurity: true, p2Unfiled: 0, armed: true, leadMerges: false, greenMin: 90}
	}
	"a rerun of ci that has not finished (gh's zero completion) beats the old pass": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			statusCheckRollup: [
				{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:00:00Z"},
				{name: "ci", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-04T11:50:00Z", completedAt: _zero},
				{name: "gate", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:30:00Z"},
				{name: "review (security)", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-04T11:50:00Z", completedAt: _zero},
			]
		}
		facts: {ci: "pending", gate: "success", codexSecurity: "none", codexPractices: "none", greenMin: 0}
	}
	"commit statuses: ci passed, the gate is pending, a failed lint status is red, its older pass is not": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			statusCheckRollup: [
				{context: "ci", state: "SUCCESS", startedAt: "2026-12-04T10:00:00Z"},
				{context: "gate", state: "PENDING", startedAt: "2026-12-04T11:00:00Z"},
				{context: "lint", state: "ERROR", startedAt: "2026-12-04T08:00:00Z"},
				{context: "lint", state: "SUCCESS", startedAt: "2026-12-04T09:00:00Z"},
				{context: "lint", state: "FAILURE", startedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {ci: "success", gate: "pending", redOther: true, greenMin: 0}
	}
	"a stacked pull request: Codex round 3 from the bot, a cancelled review is none, only the newest run of a name counts, Opus pass revoked by a later fail": {
		opts: _prOpts
		head: "0badc0de"
		view: _clean & {
			mergeable:   "CONFLICTING"
			baseRefName: "pronto-1/base"
			headRefOid:  _sha2
			labels: [{name: "no-automerge"}]
			author: {login: "someone"}
			files: [{path: ".github/a.yml"}, {path: "apps/x/y.cue"}]
			changedFiles:     2
			autoMergeRequest: null
			statusCheckRollup: [
				{name: "ci", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T11:00:00Z"},
				{name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T09:00:00Z"},
				{name: "gate", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-04T11:10:00Z", completedAt: _zero},
				{name: "review (security)", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T11:00:00Z"},
				{name: "review (practices)", status: "COMPLETED", conclusion: "CANCELLED", completedAt: "2026-12-04T11:00:00Z"},
				{name: "semgrep", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T10:00:00Z"},
				{name: "semgrep", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T11:00:00Z"},
				{context: "lint", state: "FAILURE", startedAt: "2026-12-04T11:00:00Z"},
				{name: "older", status: "COMPLETED", conclusion: "CANCELLED", completedAt: "2026-12-04T11:00:00Z"},
			]
			comments: [
				{body: "<!-- codex-review: security -->\n<!-- codex-state: head=\(_sha2) round=2 -->\n- **P2** `a.ts:1` old", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T09:10:00Z", updatedAt: "2026-12-04T09:10:00Z"},
				{body: "<!-- codex-review: security -->\n<!-- codex-state: head=\(_sha2) round=3 -->\n- **P1** `a.ts:1` bad\n- **P2** `b.ts:2` meh\n- **P2** `c.ts:3` meh too\n- **P3** `d.ts:4` nit", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T09:10:00Z", updatedAt: "2026-12-04T11:01:00Z"},
				{body: "<!-- codex-review: practices -->\n- **P2** `d.ts:4` practice", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T11:01:00Z"},
				{body: "p2: PRONTO-12 security: b.ts:2", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:05:00Z", updatedAt: "2026-12-04T11:05:00Z"},
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:06:00Z", updatedAt: "2026-12-04T11:06:00Z"},
				{body: "<!-- opus-review: \(_sha2) code=fail security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:08:00Z", updatedAt: "2026-12-04T11:08:00Z"},
				{body: "<!-- opus-review: \(_sha) code=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T11:09:00Z", updatedAt: "2026-12-04T11:09:00Z"},
			]
		}
		facts: {noAutomerge: true, baseMain: false, conflict: true, ci: "failure", gate: "pending", codexSecurity: "block", codexPractices: "none", round: 3, redOther: true, held: false, ownerOnlyGithub: false, ownerYes: false, opusCode: false, opusSecurity: true, p2Unfiled: 2, armed: false, leadMerges: false, greenMin: 0}
	}
	"forged markers are ignored: a stranger's round, held marker, p2 reply and Opus pass": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- codex-review: security -->\n<!-- codex-state: head=\(_sha) round=2 -->\n- **P2** `b.ts:2` real", author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
				{body: "<!-- codex-state: head=\(_sha) round=9 -->", author: {login: "evil"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:01:00Z", updatedAt: "2026-12-04T10:01:00Z"},
				{body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "evil"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:02:00Z", updatedAt: "2026-12-04T10:02:00Z"},
				{body: "p2: PRONTO-13 security: b.ts:2", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:03:00Z", updatedAt: "2026-12-04T10:03:00Z"},
				{body: "<!-- opus-review: \(_sha) code=pass security=pass -->", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:04:00Z", updatedAt: "2026-12-04T10:04:00Z"},
			]
		}
		facts: {round: 2, held: false, opusCode: false, opusSecurity: false, p2Unfiled: 1}
	}
	"the owner's .github change is not owner-only when gh listed fewer files than changed": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {changedFiles: 130}
		facts: {ownerOnlyGithub: false}
	}
	"an owner-yes held-file marker after its ask, for this head, is the owner's yes": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- owner-ask: held-file \(_sha) -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
				{body: "<!-- owner-yes: held-file \(_sha) -->\n> yes, merge it", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
			]
		}
		facts: {ownerYes: true}
	}
	"a stranger's owner-yes marker, or one for another head, is no yes": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- owner-ask: held-file \(_sha) -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
				{body: "<!-- owner-yes: held-file \(_sha) -->\n> yes", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
				{body: "<!-- owner-yes: held-file 0000000000000000000000000000000000000000 -->\n> yes", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:33:00Z", updatedAt: "2026-12-04T10:33:00Z"},
			]
		}
		facts: {ownerYes: false}
	}
	"the owner's .github change from a fork is not owner-only": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {isCrossRepository: true}
		facts: {ownerOnlyGithub: false}
	}
}

cases: {
	"devflow workflow: every quote of every machine is in the file it names, word for word (the pronto: ones are checked by `workflow --check-quotes`)": {suite: "devflow", steps: [
		{call: "queue.workflowQuotesMissing", expect: []},
	]}
	"devflow workflow: workflow.json is the one workflow*.cue exports": {suite: "devflow", steps: [
		// Compared with keys sorted: cue lays a struct out in the order of its evaluation, which differs between
		// `cue export ./devflow` and this package, and the content is what must not drift.
		{call: "queue.workflowJsonSame", args: [df.workflow], expect: true},
	]}
	"devflow workflow: workflow.md is what workflowMd renders from workflow.json": {suite: "devflow", steps: [
		{call: "queue.workflowMdDrift", expect: {same: true}},
	]}
	"devflow workflow: quotesOf collects the file quotes at any depth, never an owner's decision": {suite: "devflow", steps: [
		{call: "render.quotesOf", args: [{a: {src: {file: "x.md", quote: "q one"}}, b: [{c: {src: {owner: "2026-12-04", says: "s"}}}, {d: {x: {src: {file: "pronto:y.md", quote: "q two"}}}}]}], expect: [{file: "x.md", quote: "q one"}, {file: "pronto:y.md", quote: "q two"}]},
	]}
	"devflow workflow: quotesMissing says a file it cannot read and a quote it lacks, and leaves an unchecked file alone": {suite: "devflow", steps: [
		{call: "queue.quotesMissingIn", args: [[{file: "a", quote: "x"}, {file: "b", quote: "x"}, {file: "c", quote: "x"}, {file: "d", quote: "y"}], {a: "has x", b: null, d: "has x"}], expect: [{file: "b", quote: "x", why: "file not found"}, {file: "d", quote: "y"}]},
	]}
	"devflow workflow: an AGENTS.md holding only the generated block satisfies none of its quotes, and text outside the block still does": {suite: "devflow", steps: [
		{call: "queue.quotesInOwnBlock", args: ["a line outside the block"], expect: {quotes: true, allMissing: true, extraFound: true, blockHolds: true}},
	]}
	"devflow workflow: a marker counts only as a whole line, a second block is refused, and the block is cut out of the text": {suite: "devflow", steps: [
		{call: "queue.blocksIn", args: ["a\n<!-- devflow:workflow begin -->\nx\n<!-- devflow:workflow end -->\nb\n"], expect: {first: "<!-- devflow:workflow begin -->", threw: false, rest: "a\nb\n"}},
		{call: "queue.blocksIn", args: ["see `<!-- devflow:workflow begin -->` and <!-- devflow:workflow end --> inline\n"], expect: {first: null, threw: false, rest: "see `<!-- devflow:workflow begin -->` and <!-- devflow:workflow end --> inline\n"}},
		{call: "queue.blocksIn", args: ["<!-- devflow:workflow begin -->\n<!-- devflow:workflow end -->\n<!-- devflow:workflow begin -->\n<!-- devflow:workflow end -->\n"], expect: {first: null, threw: true, rest: ""}},
		{call: "queue.blocksIn", args: ["a\n<!-- devflow:workflow begin -->\nx\nb\n"], expect: {first: null, threw: true, rest: "a"}},
	]}
	"devflow workflow: a path with .. or a leading slash is not read": {suite: "devflow", steps: [
		{call: "render.pathOk", args: ["../x"], expect: false},
		{call: "render.pathOk", args: ["a/../x"], expect: false},
		{call: "render.pathOk", args: ["/etc/passwd"], expect: false},
		{call: "render.pathOk", args: ["docs/release-cron.md"], expect: true},
	]}
	"devflow workflow: workflowMd opens and closes with its markers and says where it comes from": {suite: "devflow", steps: [
		{call: "queue.workflowMdShape", expect: {first: "<!-- devflow:workflow begin -->", second: "<!-- Generated from pronto-plugins devflow/workflow*.cue by `pronto-devflow workflow --md`. Not edited by hand. -->", last: "<!-- devflow:workflow end -->"}},
	]}
	"devflow workflow: flowHtml renders a fixed dataset: KPIs, BRT times, no script or external asset": {suite: "devflow", steps: [
		{call: "queue.flowHtmlChecks", args: [_flowData, {now: "2026-12-05T20:00:00Z"}, [
			"lead p50 / p85", "2.0d / 4.0d", "1.5d / 1.5d", "0.5/day", "flow efficiency", "25%", "merged 50%",
			"2026-12-05 05:00 BRT", "2026-12-05 17:00 BRT", "<svg", "prefers-color-scheme:dark", "PRONTO-2", "0.5d", "2026-12-05",
		]], expect: {missing: [], script: false}},
	]}
	"devflow workflow: flow.js measures the work and wait roles workflow.cue says": {suite: "devflow", steps: [
		{call: "devflow.measureOf", args: [], expect: df.workflow.measure},
	]}
	"devflow workflow: flow.js measures the work and wait roles workflow.cue says": {suite: "devflow", steps: [
		{call: "devflow.measureOf", args: [], expect: df.workflow.measure},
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
			{call: "devflow.prState", args: [df.workflow.pr, c.facts], holds: {state: c.want.state, steps: c.want.steps, before: [for b in c.want.before {name: b}], actor: c.want.actor, guard: c.want.guard, if c.want.blockedBy != _|_ {blockedBy: c.want.blockedBy}}},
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
