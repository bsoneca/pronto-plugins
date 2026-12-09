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
		// Whose move it is, and the index of the state's `when` guard that held.
		actor: #Actor
		guard: int & >=0
		// For the cases that name it: the facts holding each item of `before` back, by item.
		blockedBy?: [string]: [...#FactName]
	}
	// The machine's own answer: `want` must be it.
	_d: #Derive & {M: workflow.pr, F: facts}
	want: {state: _d.state, steps: _d.steps, before: _d.before, actor: _d.actor, guard: _d.guard}
	want: blockedBy?: _d.blockedBy
}

// An owner's own pull request that is green and ready, the baseline each case departs from.
_ready: {
	merged:           *false | #Facts.merged
	open:             *true | #Facts.open
	draft:            *false | #Facts.draft
	noAutomerge:      *false | #Facts.noAutomerge
	baseMain:         *true | #Facts.baseMain
	conflict:         *false | #Facts.conflict
	ci:               *"success" | #Facts.ci
	gate:             *"success" | #Facts.gate
	codexSecurity:    *"pass" | #Facts.codexSecurity
	codexPractices:   *"pass" | #Facts.codexPractices
	round:            *1 | #Facts.round
	reviews:          *1 | #Facts.reviews
	githubTouched:    *false | #Facts.githubTouched
	prereviewed:      *true | #Facts.prereviewed
	redOther:         *false | #Facts.redOther
	held:             *false | #Facts.held
	ownerOnlyGithub:  *false | #Facts.ownerOnlyGithub
	ownerYes:         *false | #Facts.ownerYes
	keyed:            *true | #Facts.keyed
	scenarioChanged:  *false | #Facts.scenarioChanged
	scenariosMarked:  *false | #Facts.scenariosMarked
	flagWithoutCases: *false | #Facts.flagWithoutCases
	opusCode:         *true | #Facts.opusCode
	opusSecurity:     *true | #Facts.opusSecurity
	p2Unfiled:        *0 | #Facts.p2Unfiled
	armed:            *true | #Facts.armed
	greenMin:         *5 | #Facts.greenMin
	leadMerges:       *false | #Facts.leadMerges
}

prCases: {
	"merged: nothing to do": {
		facts: _ready & {merged: true, open: false}
		want: {state: "merged", steps: [], before: [], actor: "none", guard: 0}
	}
	"closed unmerged: nothing to do": {
		facts: _ready & {open: false}
		want: {state: "closed", steps: [], before: [], actor: "none", guard: 0}
	}
	"a draft is marked ready": {
		facts: _ready & {draft: true}
		want: {state: "draft", steps: ["ready"], before: [], actor: "agent", guard: 0}
	}
	"the no-automerge label holds it, and an armed auto-merge is disarmed first": {
		facts: _ready & {noAutomerge: true, armed: true}
		want: {state: "labelled", steps: ["disarm", "remove-label", "wait"], before: [], actor: "agent", guard: 0}
	}
	"labelled and not armed: nothing to disarm, no arm reminder": {
		facts: _ready & {noAutomerge: true, armed: false}
		want: {state: "labelled", steps: ["remove-label", "wait"], before: [], actor: "agent", guard: 0}
	}
	"pronto-plugins: the label is policy, ci green: the lead merges it": {
		facts: _ready & {noAutomerge: true, leadMerges: true}
		want: {state: "labelled", steps: ["lead-merge"], before: [], actor: "lead", guard: 0}
	}
	"pronto-plugins: the label is policy, ci running: wait for ci": {
		facts: _ready & {noAutomerge: true, leadMerges: true, ci: "pending"}
		want: {state: "labelled", steps: ["wait-ci"], before: [], actor: "lead", guard: 0}
	}
	"pronto-plugins: the label is policy, ci failed: fix it": {
		facts: _ready & {noAutomerge: true, leadMerges: true, ci: "failure"}
		want: {state: "labelled", steps: ["fix-ci"], before: [], actor: "agent", guard: 0}
	}
	"pronto-plugins: the label is policy, no gate check: the lead merges it": {
		facts: _ready & {noAutomerge: true, leadMerges: true, gate: "none"}
		want: {state: "labelled", steps: ["lead-merge"], before: [], actor: "lead", guard: 0}
	}
	"pronto-plugins: the label is policy, gate running: wait": {
		facts: _ready & {noAutomerge: true, leadMerges: true, gate: "pending"}
		want: {state: "labelled", steps: ["wait-ci"], before: [], actor: "lead", guard: 0}
	}
	"pronto-plugins: the label is policy, gate failed: fix it": {
		facts: _ready & {noAutomerge: true, leadMerges: true, gate: "failure"}
		want: {state: "labelled", steps: ["fix-ci"], before: [], actor: "agent", guard: 0}
	}
	"pronto-plugins: the label is policy, a conflict: merge main in": {
		facts: _ready & {noAutomerge: true, leadMerges: true, conflict: true}
		want: {state: "labelled", steps: ["merge-main"], before: [], actor: "agent", guard: 0}
	}
	"pronto-plugins: the label is policy, base not main: retarget": {
		facts: _ready & {noAutomerge: true, leadMerges: true, baseMain: false, armed: false}
		want: {state: "labelled", steps: ["retarget"], before: [], actor: "agent", guard: 0}
	}
	"held and not armed: no arm reminder": {
		facts: _ready & {held: true, armed: false}
		want: {state: "held", steps: ["ask-owner"], before: [], actor: "owner", guard: 0}
	}
	"stacked beats everything else open": {
		facts: _ready & {baseMain: false, conflict: true, ci: "failure", gate: "pending", codexSecurity: "block", redOther: true, held: true}
		want: {state: "stacked", steps: ["hold-it", "wait-base", "retarget", "new-head"], before: ["armed-off-main"], actor: "agent", guard: 0}
	}
	"a draft beats the label and a stacked base": {
		facts: _ready & {draft: true, noAutomerge: true, baseMain: false, armed: false}
		want: {state: "draft", steps: ["ready"], before: [], actor: "agent", guard: 0}
	}
	"a stacked pull request is not asked to arm": {
		facts: _ready & {baseMain: false, armed: false}
		want: {state: "stacked", steps: ["hold-it", "wait-base", "retarget", "new-head"], before: [], actor: "agent", guard: 0}
	}
	"conflict beats checking": {
		facts: _ready & {conflict: true, ci: "pending", gate: "none"}
		want: {state: "conflict", steps: ["merge-main", "regenerate"], before: [], actor: "agent", guard: 0}
	}
	"queued ci is checking, and never admin-merge": {
		facts: _ready & {ci: "pending", held: true, ownerOnlyGithub: true}
		want: {state: "checking", steps: ["wait"], before: [], actor: "automerge", guard: 1}
	}
	"a gate that has not run is checking": {
		facts: _ready & {gate: "none", armed: false}
		want: {state: "checking", steps: ["wait"], before: ["auto-merge-unarmed"], actor: "automerge", guard: 2, blockedBy: {"auto-merge-unarmed": ["open", "armed", "noAutomerge", "held", "baseMain"]}}
	}
	"codex fix, round 1 with a P1: no follow-up issue yet": {
		facts: _ready & {ci: "failure", codexSecurity: "block", round: 1}
		want: {state: "codex-fix", steps: ["push-fix", "file-p2"], before: [], actor: "agent", guard: 0}
	}
	"codex triage, round 3: only real defects, a follow-up issue is allowed": {
		facts: _ready & {ci: "failure", codexPractices: "block", round: 3, reviews: 3, p2Unfiled: 2}
		want: {state: "codex-triage", steps: ["push-fix", "link-followup"], before: ["p2-unfiled"], actor: "agent", guard: 1, blockedBy: {"p2-unfiled": ["open", "p2Unfiled"]}}
	}
	"codex triage, five reviews: warns": {
		facts: _ready & {ci: "failure", codexSecurity: "block", round: 5, reviews: 5}
		want: {state: "codex-triage", steps: ["push-fix", "link-followup"], before: ["round-warn"], actor: "agent", guard: 0, blockedBy: {"round-warn": ["open", "reviews"]}}
	}
	"codex fix, round 2 is still codex-fix": {
		facts: _ready & {ci: "failure", codexSecurity: "block", round: 2, reviews: 2}
		want: {state: "codex-fix", steps: ["push-fix", "file-p2"], before: [], actor: "agent", guard: 0}
	}
	"codex strict: a .github/ pull request at round 1, first review: no split yet": {
		facts: _ready & {ci: "failure", codexSecurity: "block", githubTouched: true, round: 1, reviews: 1}
		want: {state: "codex-strict", steps: ["push-fix", "file-p2"], before: [], actor: "agent", guard: 0}
	}
	"codex strict: three reviews at round 1 and it still goes round: split the .github/ change out": {
		facts: _ready & {ci: "failure", codexPractices: "block", githubTouched: true, round: 1, reviews: 3}
		want: {state: "codex-strict", steps: ["split-github", "push-fix", "file-p2"], before: [], actor: "agent", guard: 1}
	}
	"codex strict wins over triage: a .github/ pull request at round 3": {
		facts: _ready & {ci: "failure", codexSecurity: "block", githubTouched: true, round: 3, reviews: 3}
		want: {state: "codex-strict", steps: ["split-github", "push-fix", "file-p2"], before: [], actor: "agent", guard: 0}
	}
	"codex strict, round 1 but five reviews: warns on the reviews, not the round": {
		facts: _ready & {ci: "failure", codexSecurity: "block", githubTouched: true, round: 1, reviews: 19}
		want: {state: "codex-strict", steps: ["split-github", "push-fix", "file-p2"], before: ["round-warn"], actor: "agent", guard: 0, blockedBy: {"round-warn": ["open", "reviews"]}}
	}
	"a .github/ pull request with no Codex block is not strict": {
		facts: _ready & {githubTouched: true, reviews: 4}
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
	"a draft that no Opus pass with Codex's prompts reviewed: pre-review before ready": {
		facts: _ready & {draft: true, prereviewed: false}
		want: {state: "draft", steps: ["pre-review", "ready"], before: ["pre-review"], actor: "agent", guard: 0, blockedBy: {"pre-review": ["open", "prereviewed"]}}
	}
	"an open green pull request never pre-reviewed: reported, blocks nothing": {
		facts: _ready & {prereviewed: false}
		want: {state: "green", steps: ["wait"], before: ["pre-review"], actor: "automerge", guard: 0, blockedBy: {"pre-review": ["open", "prereviewed"]}}
	}
	"round 5 alone no longer warns: it is the reviews": {
		facts: _ready & {round: 5, reviews: 2}
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
	"a failed gate is red": {
		facts: _ready & {gate: "failure"}
		want: {state: "red", steps: ["push-fix", "allowlist-with-reason"], before: [], actor: "agent", guard: 0}
	}
	"a failed gate is red though ci is still running": {
		facts: _ready & {ci: "pending", gate: "failure"}
		want: {state: "red", steps: ["push-fix", "allowlist-with-reason"], before: [], actor: "agent", guard: 0}
	}
	"another failed check is red": {
		facts: _ready & {redOther: true}
		want: {state: "red", steps: ["push-fix", "allowlist-with-reason"], before: [], actor: "agent", guard: 2}
	}
	"held, the owner's .github change, green and reviewed by Opus: admin-merge": {
		facts: _ready & {held: true, ownerOnlyGithub: true}
		want: {state: "held", steps: ["admin-merge"], before: [], actor: "agent", guard: 0}
	}
	"held without the Opus security pass: review first": {
		facts: _ready & {held: true, ownerOnlyGithub: true, opusSecurity: false}
		want: {state: "held", steps: ["review-first"], before: ["opus-review"], actor: "agent", guard: 0, blockedBy: {"opus-review": ["open", "opusSecurity"]}}
	}
	"held, not only .github: ask the owner": {
		facts: _ready & {held: true}
		want: {state: "held", steps: ["ask-owner"], before: [], actor: "owner", guard: 0}
	}
	"held for another file with the owner's yes for this head: admin-merge": {
		facts: _ready & {held: true, ownerYes: true}
		want: {state: "held", steps: ["admin-merge-yes"], before: [], actor: "agent", guard: 0}
	}
	"held with the owner's yes but no Opus pass: review first": {
		facts: _ready & {held: true, ownerYes: true, opusSecurity: false}
		want: {state: "held", steps: ["review-first"], before: ["opus-review"], actor: "agent", guard: 0, blockedBy: {"opus-review": ["open", "opusSecurity"]}}
	}
	"green for 60 minutes is not stuck yet": {
		facts: _ready & {greenMin: 60}
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
	"green for 61 minutes is stuck": {
		facts: _ready & {greenMin: 61}
		want: {state: "automerge-stuck", steps: ["fix-automerge", "close-with-reason"], before: [], actor: "agent", guard: 0}
	}
	"green, with a missing review marker and no auto-merge": {
		facts: _ready & {opusCode: false, armed: false}
		want: {state: "green", steps: ["wait"], before: ["opus-review", "auto-merge-unarmed"], actor: "automerge", guard: 0, blockedBy: {"opus-review": ["open", "opusCode"], "auto-merge-unarmed": ["open", "armed", "noAutomerge", "held", "baseMain"]}}
	}
	"an unkeyed title: retitle comes after the state's own step": {
		facts: _ready & {keyed: false}
		want: {state: "green", steps: ["wait", "retitle"], before: [], actor: "automerge", guard: 0}
	}
	"a keyed title: no retitle": {
		facts: _ready & {keyed: true}
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
	"a changed scenario with no marker for this head: run it": {
		facts: _ready & {scenarioChanged: true}
		want: {state: "green", steps: ["wait", "run-scenarios"], before: [], actor: "automerge", guard: 0}
	}
	"a changed scenario with its marker: nothing to run": {
		facts: _ready & {scenarioChanged: true, scenariosMarked: true}
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
	"no changed scenario: a marker alone asks nothing": {
		facts: _ready & {scenarioChanged: false, scenariosMarked: false}
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
	"a flag without cases: add them": {
		facts: _ready & {flagWithoutCases: true}
		want: {state: "green", steps: ["wait", "add-cases"], before: [], actor: "automerge", guard: 0}
	}
	"a flag with its cases: nothing to add": {
		facts: _ready & {flagWithoutCases: false}
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
	"the step facts add to a red state, in order, and the actor stays the state's": {
		facts: _ready & {gate: "failure", keyed: false, scenarioChanged: true, flagWithoutCases: true}
		want: {state: "red", steps: ["push-fix", "allowlist-with-reason", "retitle", "run-scenarios", "add-cases"], before: [], actor: "agent", guard: 0}
	}
	"a draft with an unkeyed title: retitle too": {
		facts: _ready & {draft: true, keyed: false}
		want: {state: "draft", steps: ["ready", "retitle"], before: [], actor: "agent", guard: 0}
	}
	"a merged pull request has no step fact steps": {
		facts: _ready & {merged: true, open: false, keyed: false, scenarioChanged: true, flagWithoutCases: true}
		want: {state: "merged", steps: [], before: [], actor: "none", guard: 0}
	}
	"a stacked, unheld pull request is told to hold it": {
		facts: _ready & {baseMain: false, armed: false, keyed: false}
		want: {state: "stacked", steps: ["hold-it", "wait-base", "retarget", "new-head", "retitle"], before: [], actor: "agent", guard: 0}
	}
	"green": {
		facts: _ready
		want: {state: "green", steps: ["wait"], before: [], actor: "automerge", guard: 0}
	}
}
