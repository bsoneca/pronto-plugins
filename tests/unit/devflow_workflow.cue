// The dev flow's JS (devflow/flow.js) held to its specification, devflow/workflow.cue: the table of
// where each event moves an issue (moveFor), and the queue cases of devflow/workflow_cases.cue (pullOrder's
// order, mayStart's answer for each issue). The cases are generated from those files, so changing a rule in
// one place and not the other fails here. `next` is the first issue of the order that mayStart allows, and
// `cue vet -c=false ./devflow` holds #Next to it; these cases hold flow.js to the order and to each answer.
package unit

import (
	"list"
	"strings"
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
	"step facts: a title with its key, no scenario, no flag: all quiet": {
		opts: _prOpts & {key: "PRONTO"}
		head: "abcdef01"
		view: _clean & {title: "PRONTO-12: a change", body: "", diff: [{filename: "docs/x.md", status: "modified", patch: "+x"}]}
		facts: {keyed: true, scenarioChanged: false, scenariosMarked: false, flagWithoutCases: false}
	}
	"step facts: a title whose key is not first is not keyed": {
		opts: _prOpts & {key: "PRONTO"}
		head: "abcdef01"
		view: _clean & {title: "a change for PRONTO-12"}
		facts: {keyed: false}
	}
	"step facts: no key configured: keyed": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {title: "a change"}
		facts: {keyed: true}
	}
	"step facts: a changed scenario, the marker for another head does not count": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			diff: [{filename: "apps/studio/tests/scenarios/a.cue", status: "added", patch: "+x"}, {filename: "apps/studio/tests/scenarios/b.cue", status: "removed", patch: "-x"}]
			body: "ran <!-- scenarios: pass \(_sha2) -->"
		}
		facts: {scenarioChanged: true, scenariosMarked: false}
	}
	"step facts: a removed scenario alone changes none": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [{filename: "apps/studio/tests/scenarios/b.cue", status: "removed", patch: "-x"}]}
		facts: {scenarioChanged: false}
	}
	"step facts: the scenarios marker in the body does not count (any editor writes it)": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			diff: [{filename: "apps/studio/tests/scenarios/a.cue", status: "modified", patch: "+x"}]
			body: "ran <!-- scenarios: pass \(_sha) -->"
		}
		facts: {scenarioChanged: true, scenariosMarked: false}
	}
	"step facts: the scenarios marker of this head in a trusted comment counts, in a stranger's not": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			diff: [{filename: "apps/studio/tests/scenarios/a.cue", status: "modified", patch: "+x"}]
			comments: [
				{body: "<!-- scenarios: pass \(_sha) -->", author: {login: "mallory"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
			]
		}
		facts: {scenarioChanged: true, scenariosMarked: false}
	}
	"step facts: the scenarios marker of this head from the owner": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			diff: [{filename: "apps/studio/tests/scenarios/a.cue", status: "modified", patch: "+x"}]
			comments: [
				{body: "<!-- scenarios: pass \(_sha) -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:31:00Z", updatedAt: "2026-12-04T10:31:00Z"},
			]
		}
		facts: {scenarioChanged: true, scenariosMarked: true}
	}
	"step facts: a flag added with no case naming it": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+flags: new_thing: {\n+\tnote: \"x\"\n+\tdefault: false\n+}"}]}
		facts: {flagWithoutCases: true}
	}
	"step facts: a scenario naming the flag without production: true does not cover it": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+flags: new_thing: {\n+\tdefault: false\n+}"},
			{filename: "apps/studio/tests/scenarios/new_thing.cue", status: "added", patch: "@@ -0,0 +1,2 @@\n+\tflags: [\"new_thing\"]"},
		]}
		facts: {flagWithoutCases: true}
	}
	"step facts: a computed flag key with no production scenario naming its expression is reported": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+(spec.hatchFlagName.creatorStudio): {\n+\tdefault: false\n+}"}]}
		facts: {flagWithoutCases: true}
	}
	"step facts: a later key of the line is no flag: flag: \"neat\", see: \"h1\" with no production scenario is reported": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+flags: neat: {\n+\tdefault: false\n+}"},
			{filename: "apps/studio/tests/unit/x.cue", status: "added", patch: "@@ -0,0 +1,1 @@\n+\t{by: \"ana\", flag: \"neat\", see: \"h1\"},"},
		]}
		facts: {flagWithoutCases: true}
	}
	"step facts: a flags list on a line with other keys is read up to its bracket: reported with no production scenario": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+flags: neat: {\n+\tdefault: false\n+}"},
			{filename: "apps/studio/tests/unit/x.cue", status: "added", patch: "@@ -0,0 +1,1 @@\n+\t\"a\": {suite: \"unit\", flags: [\"neat\"], steps: ["},
		]}
		facts: {flagWithoutCases: true}
	}
	"step facts: a computed key is covered by a production scenario naming the same expression": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+(spec.hatchFlagName.x): {\n+\tdefault: false\n+}"},
			{filename: "apps/studio/tests/scenarios/x.cue", status: "added", patch: "@@ -0,0 +1,3 @@\n+\tflags: [spec.hatchFlagName.x]\n+\tproduction: true"},
		]}
		facts: {flagWithoutCases: false}
	}
	"step facts: a case naming a flag by an unquoted expression leaves coverage unknown: not reported": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+flags: new_thing: {\n+\tdefault: false\n+}"},
			{filename: "apps/studio/tests/scenarios/x.cue", status: "added", patch: "@@ -0,0 +1,2 @@\n+\tflag: spec.hatchFlagName.storeList"},
		]}
		facts: {flagWithoutCases: false}
	}
	"step facts: a unit case's flags object is no list of names: the flag stays reported": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+flags: new_thing: {\n+\tdefault: false\n+}"},
			{filename: "apps/studio/tests/unit/x.cue", status: "added", patch: "@@ -0,0 +1,1 @@\n+_a: {flags: {ads: true}}"},
		]}
		facts: {flagWithoutCases: true}
	}
	"step facts: a flag added with a production scenario naming it in flags": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+flags: new_thing: {\n+\tdefault: false\n+}"},
			{filename: "apps/studio/tests/scenarios/new_thing.cue", status: "added", patch: "@@ -0,0 +1,3 @@\n+\tflags: [\"new_thing\"]\n+\tproduction: true"},
		]}
		facts: {flagWithoutCases: false, scenarioChanged: true}
	}
	"step facts: a case of another app does not cover the flag": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+\tother: {\n+\t\tdefault: false\n+\t}"},
			{filename: "apps/aprende/tests/unit/x.cue", status: "added", patch: "@@ -0,0 +1,1 @@\n+\t\"a\": {flags: [\"other\"]}"},
		]}
		facts: {flagWithoutCases: true}
	}
	"step facts: a unit case alone does not cover the flag: the rule asks for a production scenario": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [
			{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -1,2 +1,6 @@\n+\tother: {\n+\t\tdefault: false\n+\t}"},
			{filename: "apps/studio/tests/unit/x.cue", status: "added", patch: "@@ -0,0 +1,1 @@\n+\t\"a\": {flags: [\"other\"]}"},
		]}
		facts: {flagWithoutCases: true}
	}
	"step facts: an edited flag (no added opener) and a block without a default ask nothing": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {diff: [{filename: "apps/studio/flags_spec.cue", status: "modified", patch: "@@ -3,1 +3,1 @@\n-\tdefault: false\n+\tdefault: true\n+flagsLive: {\n+\tproject: \"x\"\n+}"}]}
		facts: {flagWithoutCases: false}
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
	"a stacked pull request: Codex round 3 from the bot, a cancelled review is none, only the newest run of a name counts, the newest Opus marker of the pull request (an earlier head's) decides": {
		opts: _prOpts
		head: "0badc0de"
		view: _clean & {
			mergeable:   "CONFLICTING"
			baseRefName: "pronto-1/base"
			headRefOid:  _sha2
			labels: [{name: "no-automerge"}]
			author: {login: "bsoneca"}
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
		facts: {noAutomerge: true, baseMain: false, conflict: true, ci: "failure", gate: "pending", codexSecurity: "block", codexPractices: "none", round: 3, redOther: true, held: false, ownerOnlyGithub: false, ownerYes: false, opusCode: true, opusSecurity: true, p2Unfiled: 2, armed: false, leadMerges: false, greenMin: 0}
	}
	"one Opus review a pull request: the owner's pass for an earlier head satisfies the head": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=n/a -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {opusCode: true, opusSecurity: true}
	}
	"one Opus review a pull request: a member's or a collaborator's pass for an earlier head counts, the newest marker of the pull request decides": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "m"}, authorAssociation: "MEMBER", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
				{body: "<!-- opus-review: \(_sha2) code=fail security=pass -->", author: {login: "c"}, authorAssociation: "COLLABORATOR", createdAt: "2026-12-04T10:30:00Z", updatedAt: "2026-12-04T10:30:00Z"},
			]
		}
		facts: {opusCode: false, opusSecurity: true}
	}
	"one Opus review a pull request: a non-collaborator's pass for an earlier head is no pass": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {opusCode: false, opusSecurity: false}
	}
	"one Opus review a pull request, owner's own only: the owner's pull request takes a marker of an earlier head": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			author: {login: "bsoneca"}
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {opusCode: true, opusSecurity: true}
	}
	"one Opus review a pull request, owner's own only: another author's pull request takes no marker of an earlier head": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			author: {login: "luisgutobh-dev"}
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {opusCode: false, opusSecurity: false}
	}
	"one Opus review a pull request, owner's own only: another author's pull request takes a marker of its head": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			author: {login: "luisgutobh-dev"}
			comments: [
				{body: "<!-- opus-review: \(_sha) code=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {opusCode: true, opusSecurity: true}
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
	"a stacked pull request: Codex round 3 from the bot, a cancelled review is none, only the newest run of a name counts, the newest Opus marker of the pull request (an earlier head's) decides": {
		opts: _prOpts
		head: "0badc0de"
		view: _clean & {
			mergeable:   "CONFLICTING"
			baseRefName: "pronto-1/base"
			headRefOid:  _sha2
			labels: [{name: "no-automerge"}]
			author: {login: "bsoneca"}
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
		facts: {noAutomerge: true, baseMain: false, conflict: true, ci: "failure", gate: "pending", codexSecurity: "block", codexPractices: "none", round: 3, redOther: true, held: false, ownerOnlyGithub: false, ownerYes: false, opusCode: true, opusSecurity: true, p2Unfiled: 2, armed: false, leadMerges: false, greenMin: 0}
	}
	"one Opus review a pull request: the owner's pass for an earlier head satisfies the head": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=n/a -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {opusCode: true, opusSecurity: true}
	}
	"one Opus review a pull request: a member's or a collaborator's pass for an earlier head counts, the newest marker of the pull request decides": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "m"}, authorAssociation: "MEMBER", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
				{body: "<!-- opus-review: \(_sha2) code=fail security=pass -->", author: {login: "c"}, authorAssociation: "COLLABORATOR", createdAt: "2026-12-04T10:30:00Z", updatedAt: "2026-12-04T10:30:00Z"},
			]
		}
		facts: {opusCode: false, opusSecurity: true}
	}
	"one Opus review a pull request: a non-collaborator's pass for an earlier head is no pass": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {
			comments: [
				{body: "<!-- opus-review: \(_sha2) code=pass security=pass -->", author: {login: "evil"}, authorAssociation: "CONTRIBUTOR", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z"},
			]
		}
		facts: {opusCode: false, opusSecurity: false}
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

// Codex rounds as facts: `reviews` (the distinct heads in the bot's codex-state markers, edit history included), `githubTouched`, `prereviewed`.
_botAt:  {author: {login: "github-actions[bot]"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T11:00:00Z"}
_stateOf: {#h: string, #r: *1 | int, out: "<!-- codex-state: head=\(#h) round=\(#r) -->"}
_prViews: {
	"codex rounds: three heads reviewed at round 1, two of them only in the edit history, one twice: reviews 3": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [
			_botAt & {body: (_stateOf & {#h: "1111111"}).out + "\n<!-- codex-review: security -->", edits: [(_stateOf & {#h: "1111111"}).out, (_stateOf & {#h: "2222222"}).out, (_stateOf & {#h: "1111111"}).out]},
			_botAt & {body: (_stateOf & {#h: "3333333"}).out + "\n<!-- codex-review: practices -->"},
		]}
		facts: {reviews: 3, round: 1, githubTouched: true}
	}
	"codex rounds: the edit history cannot be read: the current bodies' distinct heads": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [
			_botAt & {body: (_stateOf & {#h: "3333333"}).out},
			_botAt & {body: (_stateOf & {#h: "3333333"}).out},
		]}
		facts: {reviews: 1, round: 1}
	}
	"codex rounds: no head in the markers: the round is the floor": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [_botAt & {body: "<!-- codex-state: round=4 -->"}]}
		facts: {reviews: 4, round: 4}
	}
	"codex rounds: no Codex comment: no reviews, and nothing invented": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: []}
		facts: {reviews: 0, round: 0, prereviewed: false}
	}
	"codex rounds: a stranger's codex-state markers count for nothing": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [{body: (_stateOf & {#h: "4444444"}).out, author: {login: "mallory"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:00:00Z", updatedAt: "2026-12-04T10:00:00Z", edits: [(_stateOf & {#h: "5555555"}).out]}]}
		facts: {reviews: 0, round: 0}
	}
	"githubTouched: a changed file under .github/": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {files: [{path: "docs/x.md"}, {path: ".github/workflows/ci.yml"}], changedFiles: 2}
		facts: {githubTouched: true, ownerOnlyGithub: false}
	}
	"githubTouched: only the diff names it (gh lists at most 100 files)": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {files: [{path: "docs/x.md"}], changedFiles: 101, diff: [{filename: ".github/codex-review/memory.sh", status: "modified", patch: "+x"}]}
		facts: {githubTouched: true}
	}
	"githubTouched: no file under .github/ (a path that only contains it is not one)": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {files: [{path: "docs/.github/x.md"}, {path: "apps/a/.github"}], changedFiles: 2}
		facts: {githubTouched: false}
	}
	"prereviewed: the owner's codex-pre marker for the head": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [{body: "<!-- codex-pre: \(_sha) practices=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"}]}
		facts: {prereviewed: true}
	}
	"prereviewed: a marker for an earlier commit of the pull request is not a pass for this head": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {commits: [{oid: _sha2, committedDate: "2026-12-04T09:00:00Z"}], comments: [{body: "<!-- codex-pre: \(_sha2) practices=pass security=pass -->", author: {login: "agent"}, authorAssociation: "COLLABORATOR", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"}]}
		facts: {prereviewed: false}
	}
	"prereviewed: the newest marker for the head decides: a later block revokes an earlier pass": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [
			{body: "<!-- codex-pre: \(_sha) practices=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
			{body: "<!-- codex-pre: \(_sha) practices=block security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:40:00Z", updatedAt: "2026-12-04T10:40:00Z"},
		]}
		facts: {prereviewed: false}
	}
	"prereviewed: a later pass after an earlier block passes": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [
			{body: "<!-- codex-pre: \(_sha) practices=block security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
			{body: "<!-- codex-pre: \(_sha) practices=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:40:00Z", updatedAt: "2026-12-04T10:40:00Z"},
		]}
		facts: {prereviewed: true}
	}
	"prereviewed: a stranger's marker is ignored": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [{body: "<!-- codex-pre: \(_sha) practices=pass security=pass -->", author: {login: "mallory"}, authorAssociation: "NONE", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"}]}
		facts: {prereviewed: false}
	}
	"prereviewed: a marker for another sha, or one that did not pass, is ignored": {
		opts: _prOpts
		head: "abcdef01"
		view: _clean & {comments: [
			{body: "<!-- codex-pre: \(_sha2) practices=pass security=pass -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:32:00Z", updatedAt: "2026-12-04T10:32:00Z"},
			{body: "<!-- codex-pre: \(_sha) practices=pass security=block -->", author: {login: "bsoneca"}, authorAssociation: "OWNER", createdAt: "2026-12-04T10:33:00Z", updatedAt: "2026-12-04T10:33:00Z"},
		]}
		facts: {prereviewed: false}
	}
}

// What `now` and `why` read and print (devflow/now.ts), and the time a pull request has held its state (flow.js prSince).
_names: {ci: "ci", gate: "gate"}
_pushed: [{committedDate: "2026-12-04T10:00:00Z"}]
_run: {
	ciOk: {name: "ci", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T10:20:00Z"}
	gateOk: {name: "gate", status: "COMPLETED", conclusion: "SKIPPED", completedAt: "2026-12-04T10:30:00Z"}
	lintOk: {name: "lint", status: "COMPLETED", conclusion: "SUCCESS", completedAt: "2026-12-04T11:30:00Z"}
}
_nowPrs: [
	{repo: "bsoneca/pronto", number: 1, state: "green", actor: "automerge", since: "2026-12-05T12:00:00.000Z", sinceBy: "check", steps: ["wait"], head: "aaaaaaaa"},
	{repo: "bsoneca/pronto", number: 2, state: "labelled", actor: "agent", since: "2026-12-05T10:00:00.000Z", sinceBy: "push", steps: ["remove-label", "wait"], head: "bbbbbbbb"},
	{repo: "bsoneca/pronto", number: 3, state: "codex-fix", actor: "agent", since: "2026-12-05T11:00:00.000Z", sinceBy: "check", steps: ["push-fix"], head: "cccccccc"},
	{repo: "bsoneca/pronto-plugins", number: 4, state: "labelled", actor: "lead", since: null, sinceBy: null, steps: ["wait-ci"], head: "dddddddd"},
	{repo: "bsoneca/pronto", number: 5, state: "merged", actor: "none", since: null, sinceBy: null, steps: [], head: "eeeeeeee"},
]
_row: {repo: "bsoneca/pronto", number: 5, state: "codex-fix", actor: "agent", since: *"2026-12-05T13:18:00.000Z" | null, sinceBy: *"check" | "push" | null, steps: *["push-fix", "file-p2"] | [...string], head: "abc"}

cases: {
	"devflow workflow: every quote of every machine is in the file it names, word for word (the pronto: ones are checked by `workflow --check-quotes`)": {suite: "devflow", steps: [
		{call: "queue.workflowQuotesMissing", expect: []},
	]}
	"devflow workflow: workflow.json is the one workflow*.cue exports": {suite: "devflow", steps: [
		// Compared with keys sorted: cue lays a struct out in the order of its evaluation, which differs between
		// `cue export ./devflow` and this package, and the content is what must not drift.
		{call: "queue.workflowJsonSame", args: [df.workflow], expect: true},
	]}
	// bin/pronto-devflow with a stub saytw: `why` and `prstate` take an item first and run in the caller's directory; the verbs that take <repo> still `cd` to it.
	"devflow wrapper: why and prstate take no <repo> first and hand the caller's directory to board.ts, the other verbs keep theirs": {suite: "devflow", steps: [
		{call: "queue.wrapperRuns", args: [[
			["why", "PRONTO-2964"],
			["why", "bsoneca/pronto#2258"],
			["why", "PRONTO-2964", "REPO", "--json"],
			["prstate", "bsoneca/pronto#2258"],
			["flow", "REPO", "--days", "3"],
			["status", "REPO", "--json"],
			["pr", "REPO", "--warn"],
			["why"],
		]], expect: [
			"here|repo|devflow/board.ts why PRONTO-2964",
			"here|repo|devflow/board.ts why bsoneca/pronto#2258",
			"here|repo|devflow/board.ts why PRONTO-2964 REPO --json",
			"here|repo|devflow/board.ts prstate bsoneca/pronto#2258",
			"here|none|devflow/board.ts flow REPO --days 3",
			"here|none|devflow/board.ts status REPO --json",
			"here|none|devflow/hook.ts pr REPO --warn",
			"exit 2",
		]},
	]}
	// `flow --from s.json --html p.html` has no <repo> (board.ts renders the saved snapshot); a path after --from, --dora or --runs is the caller's, as after --html.
	"devflow wrapper: flow with a flag first reaches board.ts with no repository, and a relative path after --from, --dora or --runs is the caller's": {suite: "devflow", steps: [
		{call: "queue.wrapperRuns", args: [[
			["flow", "--from", "s.json", "--html", "p.html"],
			["flow", "REPO", "--from", "s.json", "--html", "p.html"],
			["flow", "REPO", "--dora", "d.json", "--runs", "runs"],
			["flow", "REPO", "--from", "/abs/s.json"],
			["flow"],
		]], expect: [
			"here|none|devflow/board.ts flow --from REPO/s.json --html REPO/p.html",
			"here|none|devflow/board.ts flow REPO --from REPO/s.json --html REPO/p.html",
			"here|none|devflow/board.ts flow REPO --dora REPO/d.json --runs REPO/runs",
			"here|none|devflow/board.ts flow REPO --from /abs/s.json",
			"exit 2",
		]},
	]}
	// board.ts itself: a flag first and no --from names no repository, which is a usage error before realPath and before any read, whatever follows.
	"devflow board: flow with a flag first and no --from is a usage error that needs a repository, exit 2, not a crash": {suite: "devflow", steps: [
		{call: "queue.boardCli", args: [["flow", "--days", "3"]], holds: {code: 2, stdout: ""}},
		{get: "stderr", matches: "^flow: needs a repository: board.ts flow <repo> \\[--days N\\] \\[--json\\] \\[--html <file>\\], or flow --from <snapshot.json> --html <file>\n$"},
		{call: "queue.boardCli", args: [["flow", "--json"]], holds: {code: 2, stdout: ""}},
		{get: "stderr", matches: "^flow: needs a repository: board.ts flow <repo> \\[--days N\\] \\[--json\\] \\[--html <file>\\], or flow --from <snapshot.json> --html <file>\n$"},
		{call: "queue.boardCli", args: [["flow", "--days", "3", "."]], holds: {code: 2, stdout: ""}},
		{get: "stderr", matches: "^flow: needs a repository: board.ts flow <repo> \\[--days N\\] \\[--json\\] \\[--html <file>\\], or flow --from <snapshot.json> --html <file>\n$"},
		{call: "queue.boardCli", args: [["flow", "--json", "--days", "3", "."]], holds: {code: 2, stdout: ""}},
		{get: "stderr", matches: "^flow: needs a repository: board.ts flow <repo> \\[--days N\\] \\[--json\\] \\[--html <file>\\], or flow --from <snapshot.json> --html <file>\n$"},
		{call: "queue.boardCli", args: [["flow"]], holds: {code: 2, stdout: ""}},
		{get: "stderr", matches: "^usage: board.ts status\\|flow"},
	]}
	"devflow board: flow --from with a stray argument is an argument error, exit 2, not a stack trace": {suite: "devflow", steps: [
		{call: "queue.boardCli", args: [["flow", "--from", "s.json", "--html", "p.html", "."]], holds: {code: 2, stdout: ""}},
		{get: "stderr", matches: "^flow: a flag and its value: \\.\n$"},
	]}
	// An empty value after --from, --dora or --runs stays empty (board.ts reads it as unreadable, never as the caller's directory); --html's is as before.
	"devflow wrapper: an empty value after --from, --dora or --runs is passed on empty, a relative one is the caller's": {suite: "devflow", steps: [
		{call: "queue.wrapperRuns", args: [[
			["flow", "REPO", "--runs", "", "--days", "3"],
			["flow", "REPO", "--dora", "", "--days", "3"],
			["flow", "--from", "", "--html", "p.html"],
			["flow", "REPO", "--html", "", "--days", "3"],
		]], expect: [
			"here|none|devflow/board.ts flow REPO --runs  --days 3",
			"here|none|devflow/board.ts flow REPO --dora  --days 3",
			"here|none|devflow/board.ts flow --from  --html REPO/p.html",
			"here|none|devflow/board.ts flow REPO --html REPO/ --days 3",
		]},
	]}
	// mcp-flow takes <repo> like mcp: it runs devflow/mcp_flow.ts from the checkout, whatever the caller's PRONTO_DEVFLOW_CWD.
	"devflow wrapper: mcp-flow <repo> runs mcp_flow.ts with the repository, with or without an outer PRONTO_DEVFLOW_CWD": {suite: "devflow", steps: [
		{call: "queue.wrapperRuns", args: [[["mcp-flow", "REPO"]]], expect: ["here|none|devflow/mcp_flow.ts REPO"]},
		{call: "queue.wrapperRuns", args: [[["mcp-flow", "REPO"]], "/elsewhere"], expect: ["here|none|devflow/mcp_flow.ts REPO"]},
	]}
	"devflow wrapper: an outer PRONTO_DEVFLOW_CWD is never read by a verb that takes <repo>, and is the caller's own for why": {suite: "devflow", steps: [
		{call: "queue.wrapperRuns", args: [[["flow", "REPO"], ["why", "PRONTO-2964"], ["flow", "--from", "s.json", "--html", "p.html"]], "/elsewhere"], expect: ["here|none|devflow/board.ts flow REPO", "here|repo|devflow/board.ts why PRONTO-2964", "here|none|devflow/board.ts flow --from REPO/s.json --html REPO/p.html"]},
	]}
	"devflow wrapper: board.ts takes the caller's directory from the variable, the current one when it is unset or empty, and a relative repo is the caller's": {suite: "devflow", steps: [
		{call: "queue.callerRuns", args: [[
			["/caller", "/checkout", null],
			[null, "/checkout", null],
			["", "/checkout", null],
			["/caller", "/checkout", "."],
			["/caller", "/checkout", "sub/repo"],
			["/caller dir", "/checkout", "my repo/x y"],
			["/caller", "/checkout", "/abs/repo"],
			["", "/checkout", "r"],
		]], expect: [
			["/caller", "/caller"],
			["/checkout", "/checkout"],
			["/checkout", "/checkout"],
			["/caller", "/caller"],
			["/caller", "/caller/sub/repo"],
			["/caller dir", "/caller dir/my repo/x y"],
			["/caller", "/abs/repo"],
			["/checkout", "/checkout/r"],
		]},
	]}
	"devflow workflow: workflow.md is what workflowFull renders from workflow.json": {suite: "devflow", steps: [
		{call: "queue.workflowMdDrift", expect: {same: true}},
	]}
	"devflow workflow: pr-machine.md is what prDiagram renders from the PR machine": {suite: "devflow", steps: [
		{call: "queue.prDiagramDrift", expect: {same: true}},
	]}
	"devflow workflow: the mermaid has one node for each state and the decision chain in state order": {suite: "devflow", steps: [
		{call: "queue.prDiagramShape", holds: {states: len(df.workflow.pr.states), allNodes: true, nodeLines: len(df.workflow.pr.states), chain: strings.Join([for i, _ in df.workflow.pr.states if i < len(df.workflow.pr.states)-1 {"d\(i)"}], ","), yes: true, last: true, fences: 2, heading: true, noStepFactsUnderStates: true, stepFactsOnce: true, stepFactsNote: true, guards: true}},
	]}
	"devflow workflow: journey.md is what journeyDiagram renders from workflow.json": {suite: "devflow", steps: [
		{call: "queue.journeyDrift", expect: {same: true}},
	]}
	"devflow workflow: the journey has every issue state, the three done kinds, every composite's inner states and edges (unique ids), the board moves, the pull request as one noted state, and each cross link's keys in the JSON": {suite: "devflow", steps: [
		{call: "queue.journeyShape", expect: {fences: 2, stateDiagram: true, issueStates: [], doneKinds: [], flipEnds: true, innerMissing: [], innerEdges: [], idsUnique: true, compMissing: [], prNote: true, prInner: 0, boardMoves: 0, oneEdgePerPair: true, flipOut: ["  Flip --> i_done: on for everyone"], doneOut: ["  i_done --> [*]"], links: 8, linksMissing: 0, threw: true, heading: true, link: true}},
	]}
	"devflow workflow: the implementing phase is seven ordered steps, each with an actor, a when and a source, whose next are steps, with the exits blocked and stuck": {suite: "devflow", steps: [
		{call: "queue.implementingSteps", holds: {order: "branch,design,build,local-gate,open-draft,pre-review,ready", noSrc: 0, noActor: 0, badNext: 0, exits: "blocked,stuck"}},
	]}
	"devflow workflow: the implementing steps are in --full, in the compact block as one line, and in the journey as the inner states and edges of the Lane's implementing": {suite: "devflow", steps: [
		{call: "queue.implementingSteps", holds: {inFull: 0, compactLine: true, journeyStates: 0, journeyEdges: 0, journeyEntry: true, journeyExit: true, journeyComposite: true}},
	]}
	"devflow workflow: workflowMd is under 1650 words and keeps every State: line, the Owner ask line and, in its own section, every rule, Never line and PR check (by its short or its whole text), each short shorter than its text, and no source quote": {suite: "devflow", steps: [
		{call: "queue.workflowMdCompact", expect: {under: true, missingStateLines: [], missing: [], askMissing: [], missingChecks: [], longShorts: [], missingNeedles: [], cites: false, accepted: true, fullHeader: true}},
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
	"devflow workflow: the kinds the bottleneck ranking reads (each PR state, each lead stage) are the ones the CUE says": {suite: "devflow", steps: [
		{call: "devflow.prMachine", holds: {measure: df.workflow.pr.measure}},
		{call: "devflow.workflowJson", holds: {lead: {stages: df.workflow.lead.stages}}},
		{call: "devflow.prMachine", holds: {measure: {work: ["draft", "conflict", "checking", "codex-strict", "codex-triage", "codex-fix", "red"], wait: ["labelled", "stacked", "held", "automerge-stuck", "green"]}}, why: "checking is work: a machine acts on the head; one line moves it"},
	]}
	for n, c in df.prCases {
		"devflow workflow: PR machine, \(n)": {suite: "devflow", steps: [
			{call: "devflow.prState", args: [df.workflow.pr, c.facts], holds: {state: c.want.state, steps: c.want.steps, before: [for b in c.want.before {name: b}], actor: c.want.actor, guard: c.want.guard, if c.want.blockedBy != _|_ {blockedBy: c.want.blockedBy}}},
		]}
	}
	"devflow workflow: the release machine's top table the JS reads is the one workflow_release.cue exports": {suite: "devflow", steps: [
		{call: "devflow.workflowJson", holds: {release: {top: df.workflow.release.top}}},
		{call: "devflow.releaseState", args: [{app: "brawl-chess", now: 1790000000000}], holds: {state: "fetching", guard: 1, facts: {running: false, phase: "", unhandled: "", paused: false, due: true}}},
	]}
	// Every case of workflow_release_cases.cue goes through flow.js releaseState and holds its whole `want`: the top state, the driver, and the
	// bisect, fix-first and record flags the CUE gives are the ones the JS gives, read from the machine's tables.
	for n, c in df.releaseCases {
		"devflow workflow: release machine, \(n)": {suite: "devflow", steps: [
			{call: "devflow.releaseState", args: [c.in], holds: {state: c.want.top, for k, v in c.want if k != "top" {(k): v}}},
		]}
	}
	"devflow workflow: the release flags and drivers the JS reads are the tables workflow_release.cue exports": {suite: "devflow", steps: [
		{call: "devflow.workflowJson", holds: {release: {flags: df.workflow.release.flags, drivers: df.workflow.release.drivers}}},
	]}
	"devflow workflow: flagFactsOf derives the flag facts from the machine's data: a cause that gave no verdict, and a lease touched less than driverLeaseMin ago": {suite: "devflow", steps: [
		{call: "devflow.flagFactsOf", args: [{app: "brawl-chess", now: 1790000000000, lastRun: {outcome: "failed", cause: "noVerdict"}}, "failed"], expect: {top: "failed", noVerdict: true, leaseFresh: false}},
		{call: "devflow.flagFactsOf", args: [{app: "brawl-chess", now: 1790000000000, lastRun: {outcome: "failed", cause: "previewFailed"}, driverTouched: 1790000000000 - 29*60000}, "failed"], expect: {top: "failed", noVerdict: false, leaseFresh: true}},
		{call: "devflow.flagFactsOf", args: [{app: "brawl-chess", now: 1790000000000, driverTouched: 1790000000000 - 30*60000}, "waiting-gap"], expect: {top: "waiting-gap", noVerdict: false, leaseFresh: false}},
	]}
	"devflow workflow: releaseFactsOf takes the phase from this app's line alone, and a handled or skipped run is no unhandled outcome": {suite: "devflow", steps: [
		{call: "devflow.releaseFactsOf", args: [{app: "studio", now: 1790000000000, running: true, active: {app: "brawl-chess", phase: "release"}}], holds: {running: true, phase: ""}},
		{call: "devflow.releaseFactsOf", args: [{app: "brawl-chess", now: 1790000000000, running: true, active: {app: "brawl-chess", phase: "release"}}], holds: {phase: "release"}},
		{call: "devflow.releaseFactsOf", args: [{app: "brawl-chess", now: 1790000000000, lastEnd: 1789999400000, unhandled: true, lastRun: {outcome: "skipped", cause: ""}}], holds: {unhandled: "", due: false}},
		{call: "devflow.releaseFactsOf", args: [{app: "brawl-chess", now: 1790000000000, lastEnd: 1789999400000, unhandled: true, lastRun: {outcome: "failed", cause: "rehearsalFailed"}}], holds: {unhandled: "failed", due: false}},
		{call: "devflow.releaseFactsOf", args: [{app: "brawl-chess", now: 1790000000000, lastEnd: 1789999400000, mainMovedConcerning: true, lastRun: {outcome: "failed", cause: "rehearsalFailed"}}], holds: {unhandled: "", due: true}, why: "main moved past a failed commit by a change that concerns it: a run is due before the gap ends"},
		{call: "devflow.releaseFactsOf", args: [{app: "brawl-chess", now: 1790000000000, lastEnd: 1789999400000, mainMovedConcerning: true, lastRun: {outcome: "released", cause: ""}}], holds: {due: false}, why: "only after a failed run"},
	]}
	"now: prSince, green dates from ci and the gate, not another check": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [_run.ciOk, _run.gateOk, _run.lintOk]}, [], "green", "abcdef01", "bsoneca/pronto", _names], expect: {at: "2026-12-04T10:30:00.000Z", by: "check"}},
	]}
	"now: prSince, a conflict has no time of its own": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [_run.ciOk]}, [], "conflict", "abcdef01", "bsoneca/pronto", _names], expect: {at: null, by: null}},
	]}
	"now: prSince, a label has no time of its own": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [_run.ciOk]}, [], "labelled", "abcdef01", "bsoneca/pronto", _names], expect: {at: null, by: null}},
	]}
	"now: prSince, red dates from the first failure since the push": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [{name: "lint", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T09:00:00Z"}, {name: "ci", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T10:10:00Z"}, {name: "lint", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T10:20:00Z"}]}, [], "red", "abcdef01", "bsoneca/pronto", _names], expect: {at: "2026-12-04T10:10:00.000Z", by: "check"}},
	]}
	"now: prSince, a Codex fix dates from the first failed review": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [{name: "review (security)", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T10:40:00Z"}, {name: "review (practices)", status: "COMPLETED", conclusion: "FAILURE", completedAt: "2026-12-04T10:25:00Z"}]}, [], "codex-fix", "abcdef01", "bsoneca/pronto", _names], expect: {at: "2026-12-04T10:25:00.000Z", by: "check"}},
	]}
	"now: prSince, held dates from the first marker of the bot or the owner, a stranger's is ignored": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [_run.ciOk]}, [{body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "mallory"}, createdAt: "2026-12-04T10:05:00Z"}, {body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "github-actions[bot]"}, createdAt: "2026-12-04T10:31:00Z"}, {body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "bsoneca"}, createdAt: "2026-12-04T10:50:00Z"}], "held", "abcdef01", "bsoneca/pronto", _names], expect: {at: "2026-12-04T10:31:00.000Z", by: "marker"}},
	]}
	"now: prSince, a fork's held marker dates held too": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [_run.ciOk]}, [{body: "<!-- automerge: fork-abcdef01 -->", author: {login: "github-actions[bot]"}, createdAt: "2026-12-04T10:40:00Z"}], "held", "abcdef01", "bsoneca/pronto", _names], expect: {at: "2026-12-04T10:40:00.000Z", by: "marker"}},
	]}
	"now: prSince, checking dates from the head's commit": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: _pushed, statusCheckRollup: [_run.ciOk]}, [], "checking", "abcdef01", "bsoneca/pronto", _names], expect: {at: "2026-12-04T10:00:00.000Z", by: "push"}},
	]}
	"now: prSince, no commit and no marker is unknown": {suite: "devflow", steps: [
		{call: "devflow.prSince", args: [{commits: [], statusCheckRollup: []}, [], "checking", "abcdef01", "bsoneca/pronto", _names], expect: {at: null, by: null}},
	]}
	"status: a pull request the sweep holds by policy counts as armed, but only on a marker of the bot or the owner": {suite: "devflow", steps: [
		{call: "devflow.heldByPolicy", args: [{labels: [{name: "no-automerge"}], comments: []}, "bsoneca/pronto"], expect: true},
		{call: "devflow.heldByPolicy", args: [{labels: [], headRefOid: _sha, comments: [{body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "github-actions[bot]"}}]}, "bsoneca/pronto"], expect: true},
		{call: "devflow.heldByPolicy", args: [{labels: [], headRefOid: _sha, comments: [{body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "github-actions"}}]}, "bsoneca/pronto"], expect: true},
		{call: "devflow.heldByPolicy", args: [{labels: [], headRefOid: _sha, comments: [{body: "<!-- automerge: fork-abcdef01 -->", author: {login: "Bsoneca"}}]}, "bsoneca/pronto"], expect: true},
		{call: "devflow.heldByPolicy", args: [{labels: [], headRefOid: _sha, comments: [{body: "<!-- automerge: gate-changed-abcdef01 -->", author: {login: "mallory"}}, {body: "<!-- automerge: fork-abcdef01 -->", author: {login: "mallory"}}]}, "bsoneca/pronto"], expect: false},
		{call: "devflow.heldByPolicy", args: [{labels: [], headRefOid: _sha, comments: [{body: "<!-- automerge: gate-changed-0badc0de -->", author: {login: "github-actions[bot]"}}]}, "bsoneca/pronto"], expect: false},
	]}
	"now: a guard as a line": {suite: "devflow", steps: [
		{call: "devflow.guardText", args: [{eq: {ci: "pending"}, ne: {gate: "failure"}, min: {round: 3}}], expect: "ci=pending, gate!=failure, round>=3"},
		{call: "devflow.guardText", args: [{}], expect: "always"},
	]}
	"now: the verdict line": {suite: "devflow", steps: [
		{call: "now.verdictLine", args: [{merging: 3, need: 5, idle: [{session: "local_a", key: "PRONTO-1", next: "PRONTO-9"}, {session: "local_b", key: "PRONTO-2", next: null}], unavailable: []}], expect: "3 merging by themselves, 5 need someone; idle: local_a → PRONTO-9, local_b → nothing Ready"},
		{call: "now.verdictLine", args: [{merging: 1, need: 0, idle: [], unavailable: []}], expect: "1 merging by themselves, 0 need someone; none idle"},
		{call: "now.verdictLine", args: [{merging: 1, need: 0, idle: [], unavailable: ["gh pr list x: boom"]}], expect: "1 merging by themselves, 0 need someone; none idle (partial: some sources unavailable)"},
		{call: "now.verdictLine", args: [{merging: 0, need: 1, idle: null, unavailable: ["no board token"]}], expect: "0 merging by themselves, 1 need someone; idle: unavailable (board) (partial: some sources unavailable)"},
	]}
	"now: a row, with the time in state, since push, or no time": {suite: "devflow", steps: [
		{call: "now.rowLine", args: [_row, "2026-12-05T14:13:00Z"], expect: "bsoneca/pronto#5  codex-fix  55m (2026-12-05 10:18 BRT)  agent  next: push-fix"},
		{call: "now.rowLine", args: [_row & {sinceBy: "push"}, "2026-12-05T16:18:00Z"], expect: "bsoneca/pronto#5  codex-fix  since push 3h 0m (2026-12-05 10:18 BRT)  agent  next: push-fix"},
		{call: "now.rowLine", args: [_row & {since: null, sinceBy: null, steps: []}, "2026-12-05T16:18:00Z"], expect: "bsoneca/pronto#5  codex-fix  since push  agent  next: -"},
	]}
	"now: text a stranger wrote prints nothing a terminal acts on": {suite: "devflow", steps: [
		{call: "now.safe", args: ["a\u001b[31mb"], expect: "a [31mb"},
		{call: "now.safe", args: ["x\u009by"], expect: "x y"},
		{call: "now.safe", args: ["\u202egnp.exe\u2066"], expect: " gnp.exe "},
		{call: "now.safe", args: ["local_x-1.2"], expect: "local_x-1.2"},
	]}
	"now: a length of time and a clock time in BRT": {suite: "devflow", steps: [
		{call: "now.dur", args: [0], expect: "0m"},
		{call: "now.dur", args: [3540000], expect: "59m"},
		{call: "now.dur", args: [11400000], expect: "3h 10m"},
		{call: "now.dur", args: [187200000], expect: "2d 4h"},
		{call: "now.brt", args: ["2026-12-05T15:05:00Z"], expect: "2026-12-05 12:05 BRT"},
		{call: "now.brt", args: ["2026-12-05T03:00:00Z"], expect: "2026-12-05 00:00 BRT"},
		{call: "now.brt", args: ["nope"], expect: "?"},
		{call: "now.brt", args: [null], expect: "?"},
	]}
	"now: the rows are the pull requests that need someone, by state then age; a source down makes it partial and exit 1": {suite: "devflow", steps: [
		{call: "now.nowData", args: [_nowPrs, null, ["gh pr list bsoneca/x: boom"], "2026-12-05T14:00:00Z"], holds: {merging: 1, need: 3, unavailable: ["gh pr list bsoneca/x: boom"], rows: [{number: 2}, {number: 4}, {number: 3}]}},
		{call: "now.exitCode", args: [{unavailable: ["gh pr list bsoneca/x: boom"]}], expect: 1},
		{call: "now.exitCode", args: [{unavailable: []}], expect: 0},
	]}
	"now: why ends with the next: line prstate prints (FLOW-4)": {suite: "devflow", steps: [
		for n in ["the owner's .github change, green for 90 minutes, held for its head by the owner's merge token, reviewed by Opus", "commit statuses: ci passed, the gate is pending, a failed lint status is red, its older pass is not"] {
			{call: "queue.whyNextIsPrstates", args: [_prViews[n].view, _prViews[n].opts], holds: {equal: true}}
		},
	]}
	for n, c in _prViews {
		"devflow workflow: PR facts, \(n)": {suite: "devflow", steps: [
			{call: "devflow.prFactsOf", args: [c.view, c.opts], holds: {head: c.head, facts: c.facts}},
		]}
	}

	// #Next's `next` through the composition: the first of pullOrder that mayStart lets the lane start (flow.js nextReady).
	for n, c in df.queueCases {
		"devflow workflow: nextReady, \(n)": {suite: "devflow", steps: [
			{call: "devflow.nextReady", args: [c.in.ready, c.in.lane, {order: c.in.order, jump: c.in.jump, name: c.in.name}], expect: c.want.next},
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
		let _cap = [if c.in.lane.cap == null {null}, {engineers: c.in.lane.cap, why: "capped"}][0]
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
				{call: "devflow.mayStart", args: [c.in.lane.busy, c.in.lane.slots, q.priority, c.in.name, "P0", {reserved: c.in.lane.reserved, featureBusy: c.in.lane.featureBusy, feature: q.feature}, _cap], holds: {ok: (df.#Next & {in: c.in}).may[q.key]}}
			},
		]}
	}
}
