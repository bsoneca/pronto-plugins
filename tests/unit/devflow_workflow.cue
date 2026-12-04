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

cases: {
	for e in df.workflow.issue.events {
		"devflow workflow: \(e) moves an issue as workflow.cue says, for each role and way to end": {suite: "devflow", steps: [
			for r in _roles for d in df.workflow.issue.dones {
				{call: "devflow.moveFor", args: [e, r, d], expect: [if df.workflow.issue.moves[e][r][d] != _|_ {df.workflow.issue.moves[e][r][d]}, null][0]}
			},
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
				{call: "devflow.mayStart", args: [c.in.lane.busy, c.in.lane.slots, q.priority, "engineer", "P0", {reserved: c.in.lane.reserved, featureBusy: c.in.lane.featureBusy, feature: q.feature}], holds: {ok: (df.#Next & {in: c.in}).may[q.key]}}
			},
		]}
	}
}
