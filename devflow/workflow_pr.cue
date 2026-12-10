// A pull request's life as a state machine, the "PR machine" of the dev flow: from flat facts read for a
// pull request's current head (devflow/prs.ts prFacts, flow.js prFactsOf), its state is the FIRST state
// below whose guard holds, and each state lists the steps it may take next. The runtime is a generic
// interpreter (flow.js prState) of devflow/workflow_pr.json, this file exported; it holds no rule. Every
// state and step says where it comes from (#Source of workflow.cue): the line of bsoneca/pronto's
// AGENTS.md it encodes, now quoted from its archive (`pronto:docs/history/agent-rules.md`, a repository this one does not hold, so its quotes are not
// checked here: slice 7 does) or the owner's decision with its date. A mismatch between this file and
// the answer of #Derive for a case of workflow_pr_cases.cue fails `cue vet -c=false ./devflow`.
package devflow

import "list"

// The facts a state is decided on, all read for the head the pull request has now.
#Facts: {
	merged:          bool
	open:            bool
	draft:           bool
	noAutomerge:     bool
	baseMain:        bool
	conflict:        bool
	ci:              "none" | "pending" | "success" | "failure"
	gate:            "none" | "pending" | "success" | "failure"
	codexSecurity:   "pass" | "block" | "none"
	codexPractices:  "pass" | "block" | "none"
	round:           int & >=0
	// The distinct heads Codex reviewed on this pull request (its `codex-state` markers, edit history included): ci keeps `round` at 1 for a pull request that touches .github/, so this is the count of reviews it really got.
	reviews: int & >=0
	// The changed files include a path under .github/.
	githubTouched: bool
	// A comment of the owner, a member or a collaborator carries `<!-- codex-pre: <sha40> practices=pass security=pass -->` for a head of this pull request: the agent ran an Opus pass with pronto's Codex prompts before marking it ready.
	prereviewed: bool
	redOther:        bool
	held:            bool
	ownerOnlyGithub: bool
	ownerYes:        bool
	// The step facts: each adds a next step to any open state and guards no state, so the replay never searches them
	// (flow.js prFactsOf says how each is read). The title starts with its issue key; the diff adds or changes a scenario
	// and the head carries no `<!-- scenarios: pass <head40> -->` marker; the diff adds a flag and no case names it.
	keyed:            bool
	scenarioChanged:  bool
	scenariosMarked:  bool
	flagWithoutCases: bool
	opusCode:         bool
	opusSecurity:     bool
	p2Unfiled:        int & >=0
	armed:            bool
	greenMin:         int & >=0
	// The repository is one where the lead merges a `no-automerge` pull request by its sha (schema.cue prs.leadMerges).
	leadMerges: bool
}

#FactName: or([for k, _ in #Facts {k}])
#IntFact: "round" | "reviews" | "p2Unfiled" | "greenMin"

// Some of the facts, each with the value it must have.
#Partial: {for k, v in #Facts {(k)?: v}}

// A conjunction over the facts: each fact of `eq` has that value, each of `ne` has not, each of `min`
// is at least that. `{}` always holds.
#Guard: {
	eq?: #Partial
	ne?: #Partial
	min?: {[#IntFact]: int}
}

// Any of these guards holds (a disjunction of conjunctions).
#When: [_, ...] & [...#Guard]

#Step: {
	name!: string
	says!: string
	src!:  #Source
	// Whose move this step is, when it is not the state's `actor`.
	actor?: #Actor
	// No `when`: always allowed in its state.
	when?: #When
}

// Whose move it is: the agent driving the pull request, the lead (the session that watches every pull request),
// the owner, automerge (the sweep that merges it), or none (nothing is left).
#Actor: "agent" | "lead" | "owner" | "automerge" | "none"

#PrState: {
	name!: string
	says!: string
	// The state's wording in the compact block (`workflowMd`), when it has a line there; `workflowFull` ignores it.
	short?: string
	src!:  #Source
	when!: #When
	// Whose move it is in this state when no step says otherwise: the actor of the first step that holds is the
	// pull request's actor, and a step with no `actor` of its own is this one's. A state with no steps has it alone.
	actor!: #Actor
	steps!: [...#Step]
}

// Where a pull request's time goes: every state of the machine (`_S`) but merged and closed is in exactly one of `work` and `wait`.
#Measure: {
	_S: _
	wait: [...string]
	work: [...string]
	_measured: list.Concat([work, wait])
	_disjoint: list.UniqueItems(_measured) & true
	_covers: [for s in _S if !list.Contains(_measured, s) {s}] & ["merged", "closed"]
	_known: [for n in _measured {or(_S) & n}]
}

measureRefusals: {
	ok: (#Measure & {_S: ["a", "merged", "closed"], work: ["a"], wait: []})._covers == ["merged", "closed"]
	leftOut: ((#Measure & {_S: ["a", "b", "merged", "closed"], work: ["a"], wait: []})._covers == _|_) & true
	both: ((#Measure & {_S: ["a", "merged", "closed"], work: ["a"], wait: ["a"]})._disjoint == _|_) & true
	unknown: ((#Measure & {_S: ["a", "merged", "closed"], work: ["a", "z"], wait: []})._known == _|_) & true
}

#Machine: {
	// In the order they are tried: the first whose `when` holds is the pull request's state.
	states!: [...#PrState]
	// What `pronto-devflow prstate` reports beside the state before a merge, and no state itself: the agent's duty,
	// not a gate automerge enforces (automerge.sh checks none of it).
	before!: [...{name!: string, says!: string, short?: string, src!: #Source, when!: #When}]
	// What nobody may do.
	forbid!: [...#Rule]
	// The names of the steps every open state carries from the step facts (`_prFactSteps`), so a drawing lists them once.
	stepFacts!: [...string]
	// Where a pull request's time goes, for the bottleneck ranking (flow.js bottlenecks): `work` is someone or a machine acting on the head,
	// `wait` the head sitting in a hold or a queue. Every state but merged and closed is exactly one of them.
	measure!: {work: [...string], wait: [...string]}
	// The most Codex rounds a pull request goes through, as the policy a what-if moves (flow.js whatif `rounds=<n>`): null is today's, no cap (_pr.rounds).
	roundCap: *null | (int & >=0)
	// The last state holds on any facts, so every facts have a state (#Derive never finds none).
	_catchAll: true & (len(states[len(states)-1].when) == 1 && len(states[len(states)-1].when[0]) == 0)
}

// Whether a guard holds on the facts, and whether any of a list of guards does.
#Holds: {
	g: #Guard
	F: #Facts
	_eq: [if g.eq != _|_ {g.eq}, {}][0]
	_ne: [if g.ne != _|_ {g.ne}, {}][0]
	_mn: [if g.min != _|_ {g.min}, {}][0]
	_missEq: [for k, v in _eq if F[k] != v {k}]
	_missNe: [for k, v in _ne if F[k] == v {k}]
	_missMn: [for k, v in _mn if F[k] < v {k}]
	ok: len(_missEq)+len(_missNe)+len(_missMn) == 0
}

#Any: {
	w: #When
	F: #Facts
	ok: len([for g in w if (#Holds & {"g": g, "F": F}).ok {g}]) > 0
}

// The state of a pull request, the steps it may take and what a merge still misses.
#Derive: {
	M: #Machine
	F: #Facts
	_hit: [for s in M.states if (#Any & {w: s.when, "F": F}).ok {s}]
	state: _hit[0].name
	// The index of the guard of `when` that held first.
	guard: [for i, g in _hit[0].when if (#Holds & {"g": g, "F": F}).ok {i}][0]
	// A step with no `when` is always allowed: the guard `{}` holds on any facts.
	_steps: [for st in _hit[0].steps let w = [if st.when != _|_ {st.when}, [{}]][0] if (#Any & {"w": w, "F": F}).ok {st}]
	steps: [for st in _steps {st.name}]
	// Whose move it is: the first step that holds names it (else the state's), and with no step the state does.
	actor: [for st in _steps {[if st.actor != _|_ {st.actor}, _hit[0].actor][0]}, _hit[0].actor][0]
	before: [for b in M.before if (#Any & {w: b.when, "F": F}).ok {b.name}]
	// For each item of `before`, the facts of its first guard that holds: what holds it back.
	blockedBy: {for b in M.before if (#Any & {w: b.when, "F": F}).ok {
		let _g = [for g in b.when if (#Holds & {"g": g, "F": F}).ok {g}][0]
		(b.name): [for k, _ in [if _g.eq != _|_ {_g.eq}, {}][0] {k}, for k, _ in [if _g.ne != _|_ {_g.ne}, {}][0] {k}, for k, _ in [if _g.min != _|_ {_g.min}, {}][0] {k}]
	}}
}

// The lines of bsoneca/pronto's AGENTS.md the machine encodes, and the owner's decisions of 2026-12-04.
_pr: {
	draft: {file: "pronto:docs/history/agent-rules.md", quote: "A draft or a `no-automerge` label"}
	ciHold: {file: "pronto:.github/workflows/ci.yml", quote: "ci, which main requires, fails while the pull request carries the label"}
	stack: {file: "pronto:docs/history/agent-rules.md", quote: "Stacked PRs merge base first, then the next is retargeted to main and gets a new head"}
	merge: {file: "pronto:docs/history/agent-rules.md", quote: "merges main in, generates and pushes"}
	wait: {file: "pronto:docs/history/agent-rules.md", quote: "both to pass the head, saying on the pull request what it waits for"}
	codex: {file: "pronto:docs/history/agent-rules.md", quote: "A scanner finding or a Codex P1 fails `ci`, so a pull request goes"}
	p2: {file: "pronto:docs/history/agent-rules.md", quote: "review comment with its key"}
	round2: {file: "pronto:docs/history/agent-rules.md", quote: "Past round 2 (the owner, 2026-11-22 07:55 BRT) a pull request fixes only P1s that are real defects"}
	fix: {file: "pronto:docs/history/agent-rules.md", quote: "and fixes what fails: a conflict"}
	false: {file: "pronto:docs/history/agent-rules.md", quote: "is answered where it lives (an allowlist or ignore with its reason)"}
	held: {file: "pronto:docs/history/agent-rules.md", quote: "is held by automerge, except one that only moves"}
	admin: {file: "pronto:docs/history/agent-rules.md", quote: "`gh pr merge <n> --squash --admin --match-head-commit <sha>`, `<sha>` being the head that `ci` and `gate`"}
	adminYes: {file: "pronto:docs/history/agent-rules.md", quote: "merges it with `gh pr merge <n> --squash --admin --match-head-commit <that sha>` only on the owner's"}
	p2never: {file: "pronto:docs/history/agent-rules.md", quote: "Codex P2 never fails `ci`: the pull request's agent files it as an issue and replies on the"}
	yes: {file: "pronto:docs/history/agent-rules.md", quote: "any other held file still needs a yes for that head"}
	stuck: {file: "pronto:docs/history/agent-rules.md", quote: "If automerge fails on a head that passed, the agent fixes"}
	close: {file: "pronto:docs/history/agent-rules.md", quote: "automerge, or closes the pull request with the reason"}
	never: {file: "pronto:docs/history/agent-rules.md", quote: "An agent never merges by hand with `--admin`, not even while"}
	revert: {file: "pronto:docs/history/agent-rules.md", quote: "requests are never reverted on their own."}
	scenarios: {file: "pronto:docs/history/agent-rules.md", quote: "A pull request that adds or changes a scenario runs that scenario locally with"}
	flagCases: {file: "pronto:docs/history/agent-rules.md", quote: "the pull request that adds a feature's flag adds, in the same pull request, a `production: true` scenario naming"}
	stackHold: {file: "pronto:docs/history/agent-rules.md", quote: "A PR whose base is another lane's branch stays a draft, or keeps the `no-automerge` label, until its base is main."}
	titleKey: {owner: "2026-11-08", says: "Every PR title starts with its issue key (PRONTO-1: ...)"}
	leadMerge: {owner: "2026-12-05", says: "in pronto-plugins the no-automerge label is permanent policy: the lead merges those pull requests by sha through the API once ci passes and an Opus marker is posted"}
	opusNotEnforced: {owner: "2026-12-04", says: "the Opus marker is reported by status, not enforced by automerge"}
	opus: {owner: "2026-12-10", says: "We want only one code review per PR: every pull request carries one passing <!-- opus-review: <sha40> code=pass security=pass|n/a --> marker from the owner, a member or a collaborator, for its head or, on the owner's own pull request only (owner 2026-12-10, \"Only my PRs\"), an earlier head of it; the newest one on the pull request decides; no re-review after fixes, Codex rounds or rebases, which ci gates"}
	rounds: {owner: "2026-12-04", says: "no Codex round cap; status warns from round 5"}
	strict: {owner: "2026-12-09", says: "model Codex rounds in the state machine: a PR touching .github/ stays at round 1; split it out (owner: \"Yes, write it\")"}
	method: {owner: "2026-12-04", says: "merge method --auto --squash"}
	armOwner: {owner: "2026-12-05", says: "agents can trigger auto merge"}
	p2line: {owner: "2026-12-04", says: "a P2 counts as filed by a reply line p2: PRONTO-n <reviewer>: <file>:<line>"}
	green: {owner: "2026-12-04", says: "automerge-stuck after 60 minutes of green"}
}

// What lets an agent merge a held pull request itself: the owner's own pull request, not from a fork, held only
// for files under .github/ (all of them: gh lists at most 100, so ownerOnlyGithub needs changedFiles to match), ci and gate passed, its base main, its Opus code and security passes ran.
_adminOk: {eq: {ownerOnlyGithub: true, ci: "success", gate: "success", baseMain: true, opusCode: true, opusSecurity: true}}

// The other way to an agent's admin merge: a held pull request, whatever file holds it, with the owner's yes for this
// head (the owner-yes settle marker of held-file, flow.js prFactsOf), the same ci, gate, base and Opus conditions.
_adminYesOk: {eq: {ownerYes: true, ci: "success", gate: "success", baseMain: true, opusCode: true, opusSecurity: true}}

// The step facts' steps: each is appended to every state a pull request is open in (all but merged and closed), after
// that state's own, so the first step that holds, and with it the actor, is the state's.
_prFactSteps: [
	{name: "retitle", says: "start the title with its issue key (PRONTO-123: ...)", src: _pr.titleKey, actor: "agent", when: [{eq: {keyed: false}}]},
	{name: "run-scenarios", says: "run the changed scenarios with INTEGRATE_LOCAL_DRIVERS=all deno run -A tests/slot.ts ./saytw integrate@local and post <!-- scenarios: pass <head sha40> --> on the pull request", src: _pr.scenarios, actor: "agent", when: [{eq: {scenarioChanged: true, scenariosMarked: false}}]},
	{name: "add-cases", says: "add the flag's cases in this pull request: a production scenario (production: true) naming it in `flags`, and unit or scenario cases for what it changes", src: _pr.flagCases, actor: "agent", when: [{eq: {flagWithoutCases: true}}]},
]

workflow: pr: #Machine & {
	states: [for s in _prStates {
		name:  s.name
		says:  s.says
		if s.short != _|_ {short: s.short}
		src:   s.src
		when:  s.when
		actor: s.actor
		steps: list.Concat([s.steps, [for st in _prFactSteps if s.name != "merged" && s.name != "closed" {name: st.name, says: st.says, src: st.src, actor: st.actor, when: st.when}]])
	}]
	before: _prBefore
	forbid: _prForbid
	stepFacts: [for st in _prFactSteps {st.name}]

	// `checking` is ci and the gate running on the head: a machine acts, so it is work (a runner queue would move it to `wait`).
	measure: #Measure & {
		_S: [for s in states {s.name}]
		wait: ["labelled", "stacked", "held", "automerge-stuck", "green"]
		work: ["draft", "conflict", "checking", "codex-strict", "codex-triage", "codex-fix", "red"]
	}
}

_prStates: [
	{
		name: "merged"
		says: "merged: nothing left to do"
		when: [{eq: {merged: true}}]
		src:   _pr.revert
		actor: "none"
		steps: []
	},
	{
		name: "closed"
		says: "closed without merging"
		when: [{eq: {merged: false, open: false}}]
		src:   _pr.close
		actor: "none"
		steps: []
	},
	{
		name: "draft"
		says: "a draft holds it: automerge never takes it"
		when: [{eq: {draft: true}}]
		src:   _pr.draft
		actor: "agent"
		steps: [
			{name: "pre-review", says: "run an Opus pass with pronto's Codex prompts (.github/codex-review/practices.md and security.md) and post <!-- codex-pre: <head sha40> practices=pass security=pass -->, then mark it ready", src: _pr.strict, when: [{eq: {prereviewed: false}}]},
			{name: "ready", says: "mark it ready for review", src: _pr.draft},
		]
	},
	{
		name:  "labelled"
		short: "in bsoneca/pronto ci fails while the no-automerge label is on, even when every other check passed"
		says: "the no-automerge label holds it. In bsoneca/pronto ci, which main requires, fails while it is on: every ci run reads the label in its last step, and putting it on or taking it off starts a ci run of its own (ci's hold)"
		when: [{eq: {noAutomerge: true}}]
		src:   _pr.ciHold
		actor: "agent"
		steps: [
			// No disarm in a repository where the lead merges by sha (pronto-plugins: no auto-merge there, its pull requests are not armed).
			{name: "disarm", says: "an armed native auto-merge is disarmed (gh pr merge <n> --disable-auto); the sweep does it too", src: _pr.draft, when: [{eq: {armed: true, leadMerges: false}}]},
			{name: "lead-merge", says: "the lead merges it by sha once ci passes its head and an Opus marker is posted: here the label is permanent policy", src: _pr.leadMerge, actor: "lead", when: [{eq: {leadMerges: true, conflict: false, baseMain: true, ci: "success", gate: "success"}}, {eq: {leadMerges: true, conflict: false, baseMain: true, ci: "success", gate: "none"}}]},
			{name: "wait-ci", says: "wait for ci and the gate to pass its head: the lead merges it then", src: _pr.leadMerge, actor: "lead", when: [{eq: {leadMerges: true, conflict: false, baseMain: true, ci: "none"}, ne: {gate: "failure"}}, {eq: {leadMerges: true, conflict: false, baseMain: true, ci: "pending"}, ne: {gate: "failure"}}, {eq: {leadMerges: true, conflict: false, baseMain: true, ci: "success", gate: "pending"}}]},
			{name: "fix-ci", says: "ci or the gate failed on its head: fix what fails and push, the lead merges it once they pass", src: _pr.leadMerge, when: [{eq: {leadMerges: true, conflict: false, baseMain: true, ci: "failure"}}, {eq: {leadMerges: true, conflict: false, baseMain: true, gate: "failure"}}]},
			{name: "merge-main", says: "it conflicts with main: merge main in and push, the lead merges it once ci passes", src: _pr.merge, when: [{eq: {leadMerges: true, conflict: true}}]},
			{name: "retarget", says: "its base is not main: wait for its base to merge, then retarget it to main with a new head", src: _pr.stack, when: [{eq: {leadMerges: true, conflict: false, baseMain: false}}]},
			{name: "remove-label", says: "remove the no-automerge label once its reason is gone", src: _pr.draft, when: [{eq: {leadMerges: false}}]},
			{name: "wait", says: "wait while the label stays", src: _pr.draft, when: [{eq: {leadMerges: false}}]},
		]
	},
	{
		name: "stacked"
		says: "its base is not main: stacked pull requests merge base first"
		when: [{eq: {baseMain: false}}]
		src:   _pr.stack
		actor: "agent"
		steps: [
			// This state is reached only when the pull request is neither a draft nor labelled: it is unheld.
			{name: "hold-it", says: "hold a stacked PR until its base is main: draft it or add no-automerge (disarm auto-merge first), or retarget it", src: _pr.stackHold},
			{name: "wait-base", says: "wait for its base to merge", src: _pr.stack},
			{name: "retarget", says: "retarget it to main once its base merged", src: _pr.stack},
			{name: "new-head", says: "give it a new head, main merged in or an empty commit when main is already in it: retargeting runs neither ci nor gate", src: _pr.stack},
		]
	},
	{
		name: "conflict"
		says: "it conflicts with main"
		when: [{eq: {conflict: true}}]
		src:   _pr.merge
		actor: "agent"
		steps: [
			{name: "merge-main", says: "merge main in and push, and the next pass merges it", src: _pr.merge},
			{name: "regenerate", says: "a conflict only in generated files: the regenerate workflow, or ./saytw generate through tests/slot.ts", src: _pr.merge},
		]
	},
	{
		name: "checking"
		says: "ci or gate has not finished on this head"
		when: [{eq: {ci: "none"}, ne: {gate: "failure"}}, {eq: {ci: "pending"}, ne: {gate: "failure"}}, {eq: {gate: "none"}}, {eq: {gate: "pending"}}]
		src:   _pr.wait
		actor: "automerge"
		steps: [
			{name: "wait", says: "wait for both to pass the head, saying on the pull request what it waits for", src: _pr.wait},
		]
	},
	{
		name: "codex-strict"
		says: "a Codex P1 on a PR that touches .github/: in bsoneca/pronto ci keeps it at round 1, so every P1 blocks on every push"
		when: [{eq: {codexSecurity: "block", githubTouched: true}}, {eq: {codexPractices: "block", githubTouched: true}}]
		src:   _pr.strict
		actor: "agent"
		steps: [
			{name: "split-github", says: "move the .github/ change into a pull request of its own: three or more reviews and it still goes round", src: _pr.strict, when: [{min: {reviews: 3}}]},
			{name: "push-fix", says: "fix each P1 and push: the next run reviews again", src: _pr.codex},
			{name: "file-p2", says: "file each P2 as an issue and reply on its review comment with the key", src: _pr.p2},
		]
	},
	{
		name: "codex-triage"
		says: "a Codex review failed this head past round 2: only P1s that are real defects in lines it changes"
		when: [{eq: {codexSecurity: "block"}, min: {round: 3}}, {eq: {codexPractices: "block"}, min: {round: 3}}]
		src:   _pr.round2
		actor: "agent"
		steps: [
			{name: "push-fix", says: "fix only the P1s that are real defects in lines it changes, and push", src: _pr.round2},
			{name: "link-followup", says: "a P1 about code it only touches, a re-raised retired P2 or a redesign ask becomes a follow-up issue, its key posted on the pull request", src: _pr.round2},
		]
	},
	{
		name: "codex-fix"
		says: "a Codex review failed this head: a P1 to fix"
		when: [{eq: {codexSecurity: "block"}}, {eq: {codexPractices: "block"}}]
		src:   _pr.codex
		actor: "agent"
		steps: [
			{name: "push-fix", says: "fix each P1 and push: the next run reviews again", src: _pr.codex},
			{name: "file-p2", says: "file each P2 as an issue and reply on its review comment with the key", src: _pr.p2},
		]
	},
	{
		name: "red"
		says: "a check failed on this head"
		when: [{eq: {gate: "failure"}}, {eq: {ci: "failure"}}, {eq: {redOther: true}}]
		src:   _pr.fix
		actor: "agent"
		steps: [
			{name: "push-fix", says: "fix what fails and push", src: _pr.fix},
			{name: "allowlist-with-reason", says: "a finding that is false is answered where it lives: an allowlist or ignore with its reason", src: _pr.false},
		]
	},
	{
		name: "held"
		says: "automerge holds it for this head: the workflow gate changed"
		when: [{eq: {held: true}}]
		src:   _pr.held
		actor: "owner"
		steps: [
			{name: "admin-merge", says: "merge with --squash --admin --match-head-commit <head>: the owner's own pull request held only for .github/, ci and gate passed, base main, Opus code and security passes ran", src: _pr.admin, actor: "agent", when: [_adminOk]},
			{name: "admin-merge-yes", says: "merge with --squash --admin --match-head-commit <head>: a pull request held for another file, the owner said yes for this head in chat and an owner-yes held-file marker records it, ci and gate passed, base main, Opus code and security passes ran", src: _pr.adminYes, actor: "agent", when: [_adminYesOk]},
			{name: "review-first", says: "the owner's yes is recorded for this head, or the pull request is the owner's own touching only .github/, but the Opus code and security passes are not: run them and post their marker, then admin-merge-yes or admin-merge", src: _pr.adminYes, actor: "agent", when: [{eq: {ownerYes: true, opusCode: false}}, {eq: {ownerYes: true, opusSecurity: false}}, {eq: {ownerOnlyGithub: true, opusCode: false}}, {eq: {ownerOnlyGithub: true, opusSecurity: false}}]},
			{name: "ask-owner", says: "any other held file still needs the owner's yes for that head: ask in chat, naming the pull request, its head SHA and its workflow diff", src: _pr.yes, actor: "owner", when: [{eq: {ownerYes: false, ownerOnlyGithub: false}}, {eq: {ownerYes: false}, ne: {ci: "success"}}, {eq: {ownerYes: false}, ne: {gate: "success"}}, {eq: {ownerYes: false, baseMain: false}}]},
		]
	},
	{
		name: "automerge-stuck"
		says: "ci and gate passed more than 60 minutes ago and it is not merged"
		when: [{eq: {ci: "success", gate: "success"}, min: {greenMin: 61}}]
		src:   _pr.green
		actor: "agent"
		steps: [
			{name: "fix-automerge", says: "automerge failed on a head that passed: fix automerge", src: _pr.stuck},
			{name: "close-with-reason", says: "or close the pull request with the reason", src: _pr.close},
		]
	},
	{
		name: "green"
		says: "ci and gate passed the head: automerge merges it"
		when: [{}]
		src:   _pr.wait
		actor: "automerge"
		steps: [
			{name: "wait", says: "wait for automerge to merge it", src: _pr.wait},
		]
	},
]

_prBefore: [
	{name: "opus-review", says: "no passing opus-review marker on this pull request, from the owner, a member or a collaborator (the newest decides; an earlier head's counts only on the owner's own pull request, any other author's needs the head's; one Opus review a pull request): the agent posts it after its one Opus review; status reports it, automerge does not check it", short: "no passing marker on this pull request from the owner, a member or a collaborator (newest decides; an earlier head's counts only on the owner's own pull request, any other author's needs the head's): the agent runs its one Opus review and posts the marker before it arms the merge", src: _pr.opusNotEnforced, when: [{eq: {open: true, opusCode: false}}, {eq: {open: true, opusSecurity: false}}]},
	{name: "pre-review", says: "no passing codex-pre marker for this head's full SHA from the owner, a member or a collaborator (the newest decides): the agent runs an Opus pass with pronto's Codex prompts (.github/codex-review/practices.md and security.md) and posts <!-- codex-pre: <head sha40> practices=pass security=pass -->; status reports it, nothing blocks the merge", short: "no codex-pre marker (an Opus pass with pronto's Codex prompts): status reports it, nothing blocks the merge", src: _pr.strict, when: [{eq: {open: true, prereviewed: false}}]},
	{name: "p2-unfiled", says: "a Codex P2 has no reply line p2: PRONTO-n <reviewer>: <file>:<line>: a P2 never fails ci, the agent files it as an issue and replies with its key; status reports it, automerge does not check it", short: "a Codex P2 has no `p2: PRONTO-n <reviewer>: <file>:<line>` reply; a P2 never fails ci: file it as an issue and reply with its key", src: _pr.p2never, when: [{eq: {open: true}, min: {p2Unfiled: 1}}]},
	{name: "auto-merge-unarmed", says: "auto-merge is not armed: the agent arms native auto-merge with gh pr merge <n> --auto --squash on a pull request into main that carries no no-automerge label, the owner's choice; status reports it. It is not armed on a pull request held for a no-automerge label, a fork or the gate's files. A hold goes on an armed pull request in order: disarm it first (gh pr merge <n> --disable-auto), then add the no-automerge label, so native auto-merge is off before the label lands and no green check merges the pull request natively once it is on; between the disarm and the label, the automerge sweep can still merge a pull request whose checks passed, since it needs no arming. In bsoneca/pronto ci also fails while the label is on (labelled), and the label starts the automerge sweep (automerge-signal), which disarms native auto-merge on every pull request it holds for the label, a fork, the gate's files (while ci still runs too), a case fold under apps/ or a ci run of another base", short: "not armed: arm it with `gh pr merge <n> --auto --squash` on a PR into main with no no-automerge label; never on a held one, a fork or the gate's files", src: _pr.armOwner, when: [{eq: {open: true, armed: false, noAutomerge: false, held: false, baseMain: true}}]},
	{name: "armed-off-main", says: "auto-merge is armed on a pull request into a branch other than main (a stacked one): GitHub could merge it there before it is checked against main. The agent disarms it (gh pr merge <n> --disable-auto) and arms it only once it is retargeted to main", short: "armed on a PR into a branch other than main (a stacked one): disarm it (`gh pr merge <n> --disable-auto`), arm only once it is retargeted to main", src: _pr.armOwner, when: [{eq: {open: true, armed: true, baseMain: false}}]},
	{name: "round-warn", says: "Codex reviewed 5 or more heads of this pull request: it keeps going round; status warns, nothing blocks the merge", short: "Codex reviewed 5 or more heads: status warns only", src: _pr.rounds, when: [{eq: {open: true}, min: {reviews: 5}}]},
]

_prForbid: [
	{says: "admin-merge unless a held guard holds: the owner's own pull request touching only .github/, or a held one with the owner's yes recorded for this head; either way ci and gate success, base main, Opus code and security passes", short: "admin-merge unless a held guard holds: the owner's own PR touching only .github/, or a held one with the owner's yes recorded for this head; either way ci and gate success, base main, Opus code and security passes", src: _pr.never},
	{says: "reverting a merged pull request: it is fixed forward", src: _pr.revert},
	{says: "adding the no-automerge label to a pull request whose native auto-merge is armed: disarm it first (gh pr merge <n> --disable-auto), then add the label", short: "adding the no-automerge label to a PR whose native auto-merge is armed: disarm it first (gh pr merge <n> --disable-auto), then add the label", src: _pr.armOwner},
]
