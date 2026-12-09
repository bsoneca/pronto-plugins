// The journey of a piece of work (devflow/journey.md, `workflow --journey`): the links between the
// issue's states and the machines drawn as composite states beside it, which no machine's own
// table says. Each link names the workflow keys it relies on (`keys`), a path into workflow.json;
// render.js `journeyDiagram` refuses a workflow that lacks one, and the `devflow` suite holds it.
package devflow

import "list"

workflow: journey: {
	// The machines drawn as one composite state each, entered and left by the links below: `id` is its
	// mermaid id and the prefix of its inner states', `machine` the key of workflow whose `states` it
	// draws (an object of states with `next` becomes the composite's inner states, a list of guarded
	// states one noted state; none: a state of its own), `detail` the file that holds the rest.
	#Composite: {
		id!:      =~"^[A-Za-z]+$"
		label!:   string & !=""
		machine?: "lane" | "pr" | "release"
		detail?:  string
	}
	composites: [...#Composite]
	composites: [
		{id: "Lane", label: "Lane", machine: "lane"},
		{id: "PullRequest", label: "Pull request", machine: "pr", detail: "pr-machine.md"},
		{id: "Release", label: "Release", machine: "release"},
		{id: "Flip", label: "Flag flip"},
	]
	// A link's end: an issue state or a composite.
	#Ref: or(list.Concat([workflow.issue.roles, [for c in composites {c.id}]]))
	#Link: {
		from!: #Ref
		to!:   #Ref
		says!: string & !=""
		keys!: [string, ...string]
	}
	links: [...#Link]
	links: [
		{from: "ready", to: "Lane", says: "the session pulls the issue", keys: ["issue.moves.opened.ready", "lane.states"]},
		{from: "Lane", to: "review", says: "pull request opened", keys: ["lane.states", "issue.moves.opened.implementing"]},
		{from: "review", to: "PullRequest", says: "checks and automerge", keys: ["issue.moves.merged.review", "pr.states"]},
		{from: "PullRequest", to: "merged", says: "merged", keys: ["pr.states", "issue.moves.merged.review"]},
		{from: "merged", to: "Release", says: "release-cron", keys: ["issue.moves.released.merged", "release.states"]},
		{from: "Release", to: "live", says: "released", keys: ["release.states", "issue.moves.released.merged"]},
		{from: "live", to: "Flip", says: "flag turned on", keys: ["issue.moves.flipped.live", "issue.doneKinds"]},
		{from: "Flip", to: "done", says: "on for everyone", keys: ["issue.moves.flipped.live", "issue.dones"]},
	]
	// What moves an issue up the board before it has a pull request: not a webhook event, so not in
	// `issue.moves`, but the board's own moves, each citing where it is written.
	#BoardMove: {
		from!: or(workflow.issue.roles)
		to!:   or(workflow.issue.roles)
		says!: string & !=""
		src!:  #Source
	}
	boardMoves: [...#BoardMove]
	boardMoves: [
		{from: "backlog", to: "refine", says: "the lead refines it", src: {file: "devflow/dev-flow.md", quote: "the lead refines Backlog issues into Ready ones in value order"}},
		{from: "refine", to: "ready", says: "objective and acceptance written", src: {file: "devflow/dev-flow.md", quote: "refined: objective, acceptance, flag name and app written down"}},
		{from: "ready", to: "implementing", says: "a lane pulls it", src: {file: "devflow/dev-flow.md", quote: "an issue is in the queue from the moment it moves into Ready"}},
	]
}
