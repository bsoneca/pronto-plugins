// The metrics of the dev flow's machines (change 3 of the flow metrics sprint): what `board.ts flow --json` prints, built by
// flow.js (machineStats, leadStages, compareWindows, flowVerdict) from the event log (events.cue), and what `flow --html` renders.
// Every shape is closed and holds ids, counts, shares and times in ms, never free text: a field named `title`, `author` or `notes`
// is refused (the cases in tests/unit/devflow_stats.cue), so a title or a comment cannot get into a snapshot, and a snapshot saved to a file
// and rendered later holds nothing a person wrote.
package devflow

// Nearest-rank p50 and p85, in ms, over `count` samples (0 for none).
#Pct: {p50: int & >=0, p85: int & >=0, count: int & >=0}

// A part of a whole, to 0.001: the parts of one whole add up to exactly 1 (flow.js sharesOf).
#Share: number & >=0 & <=1

// One state's time: its percentiles over the items that spent time in it, its share of all the time, and the part of it whose entering event had an unknown fact (conflict, always unknown, is left out).
#StateStat: {#Pct, share: #Share, unknownShare: #Share}

#PrStats: {
	count:  int & >=0
	merged: int & >=0
	closed: int & >=0
	// Merged per day of the window.
	perDay: number & >=0
	// Creation to merge, over the merged pull requests.
	toMerge: #Pct
	// Over all the non-terminal time of the pull requests counted.
	states: {[#PrStateName]: #StateStat}
	// The share of the pull requests that had a red stay; `fix` is each red stay's length when it ended in anything but a close, `unfixed` the red stays that ended in one.
	red: {share: #Share, prs: int & >=0, fix: #Pct, unfixed: int & >=0}
	// The pull requests read left some out (the list's limit, the budget, an error; for the last window also those no issue of the windows names): the figures resting on them are not compared (flow.js compareWindows).
	partial?: bool
	// The Codex round of each merged pull request (the largest it knew); `unknown` those with none known, never counted as 0.
	rounds: {#Pct, max: int & >=0, dist: {"0": int & >=0, "1": int & >=0, "2": int & >=0, "3+": int & >=0}, unknown: int & >=0}
}

#ReleaseStats: {
	runs: int & >=0
	outcomes: {released: int & >=0, failed: int & >=0, stopped: int & >=0}
	// The cause of each failed or stopped run (none: the line names none).
	causes: {[#ReleaseCause | "none"]: int & >=0}
	// released / (released + failed); null when neither happened.
	success: #Share | null
	// The run's length, from facts.runSec.
	run: #Pct
	// Each step's time, from facts.steps.
	steps: {[#ReleaseStep]: #Pct}
	// Each stay is one sample; `failed`'s unknownShare is the part that is an upper bound (the loop had not handled the run yet).
	states: {[#ReleaseStateName]: #StateStat}
	// Time to restore: from the end of the first failed run after a release (or none) to the end of the next released run, over those that ended in the window; `open` are those with no release yet.
	// Absent in a snapshot saved before it was built.
	restore?: {#Pct, open: int & >=0}
}

#Lane: "engineer" | "SRE" | "architect" | "factory" | "none"

// `wip` is the issues in work now, for the current window only: null for a window past.
#IssueStats: {lanes: {[#Lane]: {done: int & >=0, perDay: number & >=0, wip: int & >=0 | null}}}

// A figure of the lead (flow.js leadFigures): a percentile over the issues, some of which may be waits so far. `open` is how many samples are the wait of an issue not yet released, counted to the window's end, so p50 and p85
// are lower bounds when it is above 0 (the page and the terminal say `≥`). A new snapshot always writes it, even 0; a snapshot saved before it was counted has none, and its figures are not comparable with a new one's.
#LeadPct:   {#Pct, open?: int & >=0}
#LeadStage: {#StateStat, open?: int & >=0}

// The lead from Ready to release of the issues that reached Merged, Live or Done in the window, split into stages that add up to it. An issue still waiting for a release counts at its wait so far (`notReleased`), and a
// zero is a sample. A field that rests on a source that was not read (the pull requests, the releases) is null, never 0: a snapshot saved before it was null holds zeros there.
#LeadStats: {
	count: int & >=0
	// Released by a run that ended by the window's end.
	released: int & >=0 | null
	// Still waiting for a release: its app has a release event by the window's end, the board does not have it Live or Done, no run has released it.
	notReleased: int & >=0 | null
	noRelease:   int & >=0 | null
	// Its app has no release event by the window's end, or the board already had it Live or Done: nothing to wait for. Absent in a snapshot saved before it was counted.
	noRun?: int & >=0 | null
	// No pull request names its key.
	unlinked: int & >=0 | null
	// Pull requests name its key, but none was read (the budget, the list's limit).
	unread: int & >=0 | null
	// Pull requests opened after the issue reached Merged that reuse its key: left out of its lead.
	followUps: int & >=0 | null
	// Ready to merge for all of them, Ready to the release run's end for the released (and the wait so far for those still waiting).
	toMerge:   #LeadPct
	toRelease: #LeadPct | null
	// The gap and the run are null when the pull requests or the releases were not read (a 0 would say nothing was waiting).
	stages: {ready: #LeadStage, work: #LeadStage, pr: #LeadStage, gap: #LeadStage | null, run: #LeadStage | null}
	// The split of the `pr` stage by the PR machine's states.
	prStates: {[#PrStateName]: {share: #Share, unknownShare: #Share}}
}

// One row of the bottleneck ranking: the lead time of the cohort in one state of one machine within one stage, work or wait (workflow.lead and workflow.pr.measure decide which;
// `unknown` is a stage's time no state covers, in the state `none`).
#BottleneckKind: "wait" | "work" | "unknown"
#Bottleneck: {
	machine: #MachineName
	stage:   "ready" | "work" | "pr" | "gap" | "run"
	state:   #IssueRole | #PrStateName | #ReleaseStateName | "none"
	kind:    #BottleneckKind
	// Summed over the cohort.
	ms: int & >=0
	// Of all the lead time: the rows add up to 1 (FLOW-8).
	share:        #Share
	items:        int & >=0
	p50:          int & >=0
	p85:          int & >=0
	unknownShare: #Share
}

// The lead time of the cohort split into ranked rows (flow.js bottlenecks), biggest first. `wait`, `work` and `unknown` add up to 1, and so do the machines.
#Bottlenecks: {
	// Issues: lead.count.
	count: int & >=0
	// Issues still waiting for a release, counted at their wait so far in the gap. Absent in a snapshot saved before it was counted.
	// The issues still waiting for a release, counted in the gap at their wait so far; null when the pull requests or the releases were not read (absent in a snapshot saved before it).
	open?: int & >=0 | null
	// ms: the lead stages' total.
	total:   int & >=0
	wait:    #Share
	work:    #Share
	unknown: #Share
	// release is null when the pull requests or the releases were not read.
	byMachine: {issue: #Share, pr: #Share, release: #Share | null}
	rows: [...#Bottleneck]
}

// This window against the last, per headline metric: no delta below the sample floor (FLOW-9).
#Compare: [...{
	name: "readyToMerge" | "prToMerge" | "redShare" | "releaseSuccess"
	cur:  number | null
	prev: number | null
	n: [int & >=0, int & >=0]
	delta: number | null
	say:   string
}]

// What `flow --dora` keeps of pronto's DORA dashboard (tools/metrics/dashboard.ts --json-out): three figures an app, never its notes.
#Dora: {
	at: #Instant
	apps: {[=~"^[a-z0-9-]+$"]: {leadTimeH?: number, leadTimeToProductionH?: number, deployPerWeek?: number}}
}

#Instant: =~"^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d(\\.\\d+)?Z$"

#Machines: {pr?: #PrStats, release?: #ReleaseStats, issue?: #IssueStats}

// What a what-if changes (change 4b, devflow/whatif.js): one parameter of the policy, moved on its own against today's, the lead's figures recomputed from the moved events
// by the same functions. `gap` is the release loop's gap in minutes, `slots` a lane's slots, `rounds` the cap on Codex rounds, `fixFirst` whether a failed release's fix goes first
// (the retry that does not wait the gap, and the fix-first issue that jumps the queue).
#WhatIfParam: "gap" | "slots" | "rounds" | "fixFirst"

// What the replay cannot know and keeps as observed, each counted (never free text): `tickLag` runs that started a poll after due keep their lag; `heldAnchor` runs that waited for something new or a
// late machine keep their time unless the new gap is later; `earlyKept` early retries kept at their time; `earlyUnknown` early retries the new gap would have started earlier, kept; `delayedNoLag` early retries
// moved to the gap's end with no lag known (up to one poll); `lockBound` runs the lock moved to the previous run's end; `durationsKept` runs that take as long and end as they did whenever they start;
// `pinnedStart` issues that started when the rule alone would not have started them, kept at their time; `latencyKept` issues the rule started after the latency observed; `attributesNow` issues
// simulated with the labels and priority they have now; `unread` issues the read left out; `unknownRound` pull requests whose Codex round is unknown, left whole; `recheckCut` rechecks taken
// out with an extra round; `runsPushedOut` runs the change moved past now; `issuesPushedOut` issues of the cohort that no longer reach the end by now; `issuesCensored` issues observed released that have no release by now, counted at what they have waited; `startDrift` runs that start earlier or later than they did (the median and largest shift in `drift`: the lock stacks moved runs behind each other); `reentryNoSlot` later stays in Implementing of an issue that went back, which hold no slot in the simulation; `couplingIgnored` retries whose wait for a later fix is not modelled.
#WhatIfAssumption: "tickLag" | "heldAnchor" | "earlyKept" | "earlyUnknown" | "delayedNoLag" | "lockBound" | "durationsKept" | "pinnedStart" | "latencyKept" | "attributesNow" | "reentryNoSlot" | "unread" | "unknownRound" | "recheckCut" | "runsPushedOut" | "issuesPushedOut" | "issuesCensored" | "startDrift" | "couplingIgnored"

// The figures a what-if compares, one name each.
#WhatIfFigure: "readyToRelease" | "readyToMerge" | "gapStage" | "readyStage" | "prStage" | "prToMerge" | "released" | "releaseRuns" | "releaseRun" | "waitingGap" | "restore" | "restoreOpen" | "fixFirstReady" | "waitingAt"

// The ranges `--whatif` accepts, and the lanes: the one place the CLI and the MCP tool read them from (whatif.js whatIfParams is held equal to this).
whatifParams: {
	params: ["fixFirst", "gap", "slots", "rounds"]
	lanes: ["engineer", "SRE", "architect", "factory"]
	ranges: {gap: {min: 10, max: 1440}, slots: {min: 0, max: 50}, rounds: {min: 0, max: 20}}
}

#WhatIf: {
	param: #WhatIfParam
	// `slots` only.
	lane?: "engineer" | "SRE" | "architect" | "factory"
	// Today's value: the release gap (minutes), the lane's slots, null (no cap on Codex rounds), true (the fix goes first).
	today: int | bool | null
	// The lines of runs.jsonl do not all carry the gap in `today`.
	todayVaries?: bool
	value:        int | bool | null
	// Today's policy replayed gives the observed figures exactly (JSON equal): when not, the values are withheld (null) and `differs` names the figures.
	exact: bool
	differs?: [...#WhatIfFigure]
	// The read left issues or pull requests out: the figures rest on part of the data.
	partial: bool
	// What was not read that a figure the what-if shows needs, when `partial`: the board (every issue figure), the queue (every issue of two windows, for the fix-first issues and the lane), the pull requests (the rounds', and with the release lines the gap, Ready to release and released), the release lines. A source no shown figure needs is not named.
	missing?: [...("board" | "queue" | "pullRequests" | "releaseLines")]
	// How far runs moved (ms) and the poll in minutes the tick lags are right to.
	drift?: {median: int & >=0, max: int & >=0}
	poll?: int & >0
	// `observed` and `whatif` are a p50 in ms or a count; `n` the samples behind each; `delta` is null when either side has fewer than the sample floor, or no value.
	// Issues the policy releases that were not observed released in the window: not produced any more (they are in the cohort, waiting), kept so a saved snapshot still fits.
	releasedOnlyByPolicy?: int & >0
	// No figure, shown or only compared by the oracle (times, counts, runs and outcomes), has an observed sample: the replay of today's policy checked nothing, so `exact` is not evidence.
	empty?: true
	figures: [...{name: #WhatIfFigure, observed: number | null, whatif: number | null, n: [int & >=0, int & >=0], delta: number | null, say: string}]
	bounds: {[#WhatIfAssumption]: int & >=0}
}

// `flow --json`: the snapshot the terminal and the page are both made from.
#FlowSnapshot: {
	at:      #Instant
	window:  int & >=1
	summary: string
	// A state's name on the board to its role: how the page reads the transitions of a snapshot saved earlier.
	stateRoles?: {[string]: string}
	// The issues that reached Merged, Live or Done in the window, by role (flow.js flowStats).
	stats: {
		count:        int & >=0
		lead:         #Pct | null
		leadToMerged: #Pct | null
		perDay:       number & >=0
		efficiency:   #Share | null
		roles: {[string]: {p50: int & >=0, p85: int & >=0, share: #Share}}
		biggestWait: {role: string, share: #Share} | null
	}
	// Every move of those issues, by state name.
	transitions: [...{key: string, from: string | null, to: string, at: string}]
	// The open issues that have waited longest in each wait state.
	waiting: [...{key: string, state: string, role: string, since: string}]
	// A machine that could not be read is absent and named in `unavailable`.
	machines: #Machines
	previous: {machines: #Machines, lead: #LeadStats | null}
	lead: #LeadStats | null
	// The current window only, and absent in a snapshot saved before it was built.
	bottlenecks?: #Bottlenecks | null
	// Only when `--whatif` asked, one entry for each, each against today's policy alone.
	whatif?: [...#WhatIf]
	compare: #Compare
	verdict: string
	unavailable: [...string]
	// What the read left out on purpose or for its budget: never an error, never in the verdict.
	notes?: [...string]
	dora?: #Dora
}
