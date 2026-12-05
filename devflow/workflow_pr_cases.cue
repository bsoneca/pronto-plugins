// The PR machine of workflow_pr.cue held to cases, as data: each says the facts of a pull request's head and
// the state and next steps (and what a merge still misses) the machine gives. `cue vet -c=false ./devflow`
// fails when #Derive answers otherwise, and tests/unit/devflow_workflow.cue runs the same cases through
// flow.js (prState), so the JSON the JS reads and this file cannot drift apart.
package devflow

prCases: [string]: {
	facts: #Facts
	want: {
		state: string
		steps: [...string]
		before: [...string]
	}
	// The machine's own answer: `want` must be it.
	_d: #Derive & {M: workflow.pr, F: facts}
	want: {state: _d.state, steps: _d.steps, before: _d.before}
}

// An owner's own pull request that is green and ready, the baseline each case departs from.
_ready: {
	merged:          *false | #Facts.merged
	open:            *true | #Facts.open
	draft:           *false | #Facts.draft
	noAutomerge:     *false | #Facts.noAutomerge
	baseMain:        *true | #Facts.baseMain
	conflict:        *false | #Facts.conflict
	ci:              *"success" | #Facts.ci
	gate:            *"success" | #Facts.gate
	codexSecurity:   *"pass" | #Facts.codexSecurity
	codexPractices:  *"pass" | #Facts.codexPractices
	round:           *1 | #Facts.round
	redOther:        *false | #Facts.redOther
	held:            *false | #Facts.held
	ownerOnlyGithub: *false | #Facts.ownerOnlyGithub
	ownerYes:        *false | #Facts.ownerYes
	opusCode:        *true | #Facts.opusCode
	opusSecurity:    *true | #Facts.opusSecurity
	p2Unfiled:       *0 | #Facts.p2Unfiled
	armed:           *true | #Facts.armed
	greenMin:        *5 | #Facts.greenMin
}

prCases: {
	"merged: nothing to do": {
		facts: _ready & {merged: true, open: false}
		want: {state: "merged", steps: [], before: []}
	}
	"closed unmerged: nothing to do": {
		facts: _ready & {open: false}
		want: {state: "closed", steps: [], before: []}
	}
	"a draft is marked ready": {
		facts: _ready & {draft: true}
		want: {state: "draft", steps: ["ready"], before: []}
	}
	"the no-automerge label holds it, and an armed auto-merge is disarmed first": {
		facts: _ready & {noAutomerge: true, armed: true}
		want: {state: "labelled", steps: ["disarm", "remove-label", "wait"], before: []}
	}
	"labelled and not armed: nothing to disarm, no arm reminder": {
		facts: _ready & {noAutomerge: true, armed: false}
		want: {state: "labelled", steps: ["remove-label", "wait"], before: []}
	}
	"held and not armed: no arm reminder": {
		facts: _ready & {held: true, armed: false}
		want: {state: "held", steps: ["ask-owner"], before: []}
	}
	"stacked beats everything else open": {
		facts: _ready & {baseMain: false, conflict: true, ci: "failure", gate: "pending", codexSecurity: "block", redOther: true, held: true}
		want: {state: "stacked", steps: ["wait-base", "retarget", "new-head"], before: ["armed-off-main"]}
	}
	"a draft beats the label and a stacked base": {
		facts: _ready & {draft: true, noAutomerge: true, baseMain: false, armed: false}
		want: {state: "draft", steps: ["ready"], before: []}
	}
	"a stacked pull request is not asked to arm": {
		facts: _ready & {baseMain: false, armed: false}
		want: {state: "stacked", steps: ["wait-base", "retarget", "new-head"], before: []}
	}
	"conflict beats checking": {
		facts: _ready & {conflict: true, ci: "pending", gate: "none"}
		want: {state: "conflict", steps: ["merge-main", "regenerate"], before: []}
	}
	"queued ci is checking, and never admin-merge": {
		facts: _ready & {ci: "pending", held: true, ownerOnlyGithub: true}
		want: {state: "checking", steps: ["wait"], before: []}
	}
	"a gate that has not run is checking": {
		facts: _ready & {gate: "none", armed: false}
		want: {state: "checking", steps: ["wait"], before: ["auto-merge-unarmed"]}
	}
	"codex fix, round 1 with a P1: no follow-up issue yet": {
		facts: _ready & {ci: "failure", codexSecurity: "block", round: 1}
		want: {state: "codex-fix", steps: ["push-fix", "file-p2"], before: []}
	}
	"codex fix, round 3: a follow-up issue is allowed": {
		facts: _ready & {ci: "failure", codexPractices: "block", round: 3, p2Unfiled: 2}
		want: {state: "codex-fix", steps: ["push-fix", "file-p2", "link-followup"], before: ["p2-unfiled"]}
	}
	"codex fix, round 5: warns": {
		facts: _ready & {ci: "failure", codexSecurity: "block", round: 5}
		want: {state: "codex-fix", steps: ["push-fix", "file-p2", "link-followup"], before: ["round-warn"]}
	}
	"a failed gate is red": {
		facts: _ready & {gate: "failure"}
		want: {state: "red", steps: ["push-fix", "allowlist-with-reason"], before: []}
	}
	"a failed gate is red though ci is still running": {
		facts: _ready & {ci: "pending", gate: "failure"}
		want: {state: "red", steps: ["push-fix", "allowlist-with-reason"], before: []}
	}
	"another failed check is red": {
		facts: _ready & {redOther: true}
		want: {state: "red", steps: ["push-fix", "allowlist-with-reason"], before: []}
	}
	"held, the owner's .github change, green and reviewed by Opus: admin-merge": {
		facts: _ready & {held: true, ownerOnlyGithub: true}
		want: {state: "held", steps: ["admin-merge"], before: []}
	}
	"held without the Opus security pass: review first": {
		facts: _ready & {held: true, ownerOnlyGithub: true, opusSecurity: false}
		want: {state: "held", steps: ["review-first"], before: ["opus-review"]}
	}
	"held, not only .github: ask the owner": {
		facts: _ready & {held: true}
		want: {state: "held", steps: ["ask-owner"], before: []}
	}
	"held for another file with the owner's yes for this head: admin-merge": {
		facts: _ready & {held: true, ownerYes: true}
		want: {state: "held", steps: ["admin-merge-yes"], before: []}
	}
	"held with the owner's yes but no Opus pass: review first": {
		facts: _ready & {held: true, ownerYes: true, opusSecurity: false}
		want: {state: "held", steps: ["review-first"], before: ["opus-review"]}
	}
	"green for 60 minutes is not stuck yet": {
		facts: _ready & {greenMin: 60}
		want: {state: "green", steps: ["wait"], before: []}
	}
	"green for 61 minutes is stuck": {
		facts: _ready & {greenMin: 61}
		want: {state: "automerge-stuck", steps: ["fix-automerge", "close-with-reason"], before: []}
	}
	"green, with a missing review marker and no auto-merge": {
		facts: _ready & {opusCode: false, armed: false}
		want: {state: "green", steps: ["wait"], before: ["opus-review", "auto-merge-unarmed"]}
	}
	"green": {
		facts: _ready
		want: {state: "green", steps: ["wait"], before: []}
	}
}
