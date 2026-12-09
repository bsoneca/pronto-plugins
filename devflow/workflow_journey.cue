// The journey of a piece of work (devflow/journey.md, `workflow --journey`): the links between the
// issue's states and the machines drawn as composite states beside it, which no machine's own
// table says. Each link names the workflow keys it relies on (`keys`), a path into workflow.json;
// render.js `journeyDiagram` refuses a workflow that lacks one, and the `devflow` suite holds it.
package devflow

import "list"

workflow: journey: {
	// The machines drawn as one composite state each, entered and left by the links below.
	composites: ["Lane", "PullRequest", "Release", "Flip"]
	// A link's end: an issue state or a composite.
	#Ref: or(list.Concat([workflow.issue.roles, composites]))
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
}
