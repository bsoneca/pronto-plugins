// One `why` for an issue (PRONTO-3262; devflow/why.ts, devflow/now.ts stuckCause): the terminal (`board.ts why`, run as a process on a fake Plane and a fake gh, tests/unit/devflow.js `whyIssueCli`), the MCP server's `why`
// and `status`' stuck lines say the same cause for the same issue, linked pull requests and clock (`whySurfaces`). The issue is Implementing, last updated 2026-11-16 10:00 UTC, on the clock 2026-11-17 15:00 UTC; each pull
// request is `acme/app#n` (a repository of the flow's prs.repos) or `other/zzz#n` (not one), and reads as its `kind`: green (open, ci passed, auto-merge armed), red, unarmed, closed or unread (gh cannot read it).
package unit

_acme: "acme/app"
_out:  "other/zzz"

// What each case says: its links in order, the newest commit of a branch naming the key, and what each surface says for them.
_whyLink: {repo: string, n: int, kind: string, as?: string, suffix?: string}
_whyCase: {name: string, links: [..._whyLink], commit: *null | string, cause: string, line: *null | string, failures: *0 | int}
_whyTable: [..._whyCase] & [
	{name: "no pull request and no commit", links: [], cause: "no PR, no commits", line: "stuck: ACME-1 Implementing 1d, no PR, no commits"},
	{name: "no pull request and a commit 30 hours old", links: [], commit: "2026-11-16T09:00:00+00:00", cause: "no PR, last commit 1d ago", line: "stuck: ACME-1 Implementing 1d, no PR, last commit 1d ago"},
	{name: "a red pull request", links: [{repo: _acme, n: 5, kind: "red"}], cause: "PR ci failed", line: "stuck: ACME-1 Implementing 1d, PR ci failed"},
	{name: "a pull request whose auto-merge is not armed", links: [{repo: _acme, n: 5, kind: "unarmed"}], cause: "PR auto-merge not armed", line: "stuck: ACME-1 Implementing 1d, PR auto-merge not armed"},
	{name: "a green pull request", links: [{repo: _acme, n: 5, kind: "green"}], cause: "not stuck", line: null},
	{name: "only a merged pull request", links: [{repo: _acme, n: 5, kind: "closed"}], cause: "no PR, no commits", line: "stuck: ACME-1 Implementing 1d, no PR, no commits"},
	{name: "a pull request gh cannot read before an open one", links: [{repo: _acme, n: 7, kind: "unread"}, {repo: _acme, n: 5, kind: "green"}], cause: "unknown (PR acme/app#7 not read)", line: "stuck: unknown for ACME-1 (PR acme/app#7 not read)", failures: 1},
	{name: "a pull request gh cannot read after an open one", links: [{repo: _acme, n: 5, kind: "green"}, {repo: _acme, n: 7, kind: "unread"}], cause: "not stuck", line: null},
	{name: "only a pull request of another repository", links: [{repo: _out, n: 6, kind: "green"}], cause: "unknown (PR other/zzz#6 is outside the flow's repositories: not read)", line: "stuck: unknown for ACME-1 (PR other/zzz#6 is outside the flow's repositories: not read)", failures: 1},
	{name: "a green pull request of another repository before a red one of the flow's", links: [{repo: _out, n: 6, kind: "green"}, {repo: _acme, n: 5, kind: "red"}], cause: "PR ci failed", line: "stuck: ACME-1 Implementing 1d, PR ci failed"},
	{name: "a red pull request of another repository before a green one of the flow's", links: [{repo: _out, n: 6, kind: "red"}, {repo: _acme, n: 5, kind: "green"}], cause: "not stuck", line: null},
	{name: "a merged pull request before a red one", links: [{repo: _acme, n: 4, kind: "closed"}, {repo: _acme, n: 5, kind: "red"}], cause: "PR ci failed", line: "stuck: ACME-1 Implementing 1d, PR ci failed"},
	{name: "a merged pull request before one of another repository", links: [{repo: _acme, n: 4, kind: "closed"}, {repo: _out, n: 6, kind: "green"}], cause: "unknown (PR other/zzz#6 is outside the flow's repositories: not read)", line: "stuck: unknown for ACME-1 (PR other/zzz#6 is outside the flow's repositories: not read)", failures: 1},
	{name: "a pull request of another repository before one gh cannot read", links: [{repo: _out, n: 6, kind: "green"}, {repo: _acme, n: 7, kind: "unread"}], cause: "unknown (PR acme/app#7 not read)", line: "stuck: unknown for ACME-1 (PR acme/app#7 not read)", failures: 1},
	{name: "a red pull request linked as its files", links: [{repo: _acme, n: 5, kind: "red", suffix: "/files"}], cause: "PR ci failed", line: "stuck: ACME-1 Implementing 1d, PR ci failed"},
	{name: "a red pull request linked as one of its comments", links: [{repo: _acme, n: 5, kind: "red", suffix: "#issuecomment-1"}], cause: "PR ci failed", line: "stuck: ACME-1 Implementing 1d, PR ci failed"},
	{name: "a red pull request linked with a query", links: [{repo: _acme, n: 5, kind: "red", suffix: "?diff=split"}], cause: "PR ci failed", line: "stuck: ACME-1 Implementing 1d, PR ci failed"},
	{name: "a red pull request of the flow's repository spelled in capitals", links: [{repo: _acme, as: "Acme/app", n: 5, kind: "red"}], cause: "PR ci failed", line: "stuck: ACME-1 Implementing 1d, PR ci failed"},
]

cases: {
	for t in _whyTable {
		"why: the same issue with \(t.name) has the same cause on the terminal and in the MCP server, and status' stuck line says it; another repository is never asked of gh": {suite: "devflow", steps: [
			{call: "queue.whySurfaces", args: [{links: t.links, commit: t.commit}]},
			{pick: ["terminal.cause", "mcp.cause", "status.line", "status.failures", "terminal.outside", "mcp.outside", "status.outside"], expect: [t.cause, t.cause, t.line, t.failures, [], [], []]},
		]}
	}
}

cases: {
	"why: the terminal exits 1 when a cause is unknown, a pull request not read or outside the flow's repositories, and 0 for no pull request": {suite: "devflow", steps: [
		{call: "queue.whySurfaces", args: [{links: [], commit: null}]},
		{pick: ["terminal.code"], expect: [0]},
		{call: "queue.whySurfaces", args: [{links: [{repo: _out, n: 6, kind: "green"}], commit: null}]},
		{pick: ["terminal.code"], expect: [1]},
		{call: "queue.whySurfaces", args: [{links: [{repo: _acme, n: 7, kind: "unread"}], commit: null}]},
		{pick: ["terminal.code"], expect: [1]},
	]}
	"why: the terminal's --json keeps the moves and says when the issue entered its state; the MCP server's gives the same data with the entry and no moves": {suite: "devflow", steps: [
		{call: "queue.whyIssueCli", args: ["PRONTO-1", {json: true}]},
		{get: "json"},
		{call: "queue.keysOf", args: ["$"], expect: ["age", "cause", "entered", "history", "key", "moves", "prs", "since", "state", "stuck"]},
		{call: "queue.whyIssueCli", args: ["PRONTO-1", {json: true}]},
		{pick: ["json.entered", "json.moves", "json.cause", "json.stuck"], expect: ["2026-11-16T10:00:00Z", [{to: "Implementing", at: "2026-11-16T10:00:00Z"}], "no PR, no commits", "no PR, no commits"]},
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "why", args: {target: "ACME-1"}}], {}]},
		{get: "results.0.data"},
		{call: "queue.keysOf", args: ["$"], expect: ["age", "cause", "entered", "history", "key", "prs", "since", "state", "stuck"]},
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "why", args: {target: "ACME-1"}}], {}]},
		{pick: ["results.0.data.entered", "results.0.data.cause"], expect: ["2026-11-17T10:00:00Z", "not stuck"]},
	]}
	"why: a pull request gh cannot read is a block of its own on the terminal and in the MCP server, not an empty list": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "why", args: {target: "ACME-1"}}], {links: {"i-acme-1": ["https://github.com/acme/app/pull/7"]}, kinds: {"acme/app#7": "unread"}}]},
		{pick: ["results.0.data.cause", "results.0.data.prs"], expect: ["unknown (PR acme/app#7 not read)", [{pr: "acme/app#7", unavailable: "not read"}]]},
	]}
	"why: status says an unknown cause beside the stuck lines, in its JSON apart from them, and counts it among its failures; an issue that is not stuck says nothing": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{links: {"i-acme-1": ["https://github.com/acme/app/pull/7"], "i-acme-2": ["https://github.com/other/zzz/pull/6"], "i-acme-3": ["https://github.com/acme/app/pull/5"]}, prRead: {"https://github.com/acme/app/pull/7": {read: false}, "https://github.com/acme/app/pull/5": {read: true, pr: {ci: "pass", auto: true}}}, issues: [
			{seq: 1, name: "a", state: "Implementing", module: "aprende", updated: "2026-11-16T10:00:00Z"},
			{seq: 2, name: "b", state: "Implementing", module: "aprende", updated: "2026-11-16T10:00:00Z"},
			{seq: 3, name: "c", state: "Review", module: "aprende", updated: "2026-11-16T10:00:00Z"},
		]}]},
		{pick: ["0.failures", "0.json.stuck", "0.json.stuckUnknown", "0.asked"], expect: [1, [], [
			{key: "ACME-1", cause: "unknown (PR acme/app#7 not read)"},
			{key: "ACME-2", cause: "unknown (PR other/zzz#6 is outside the flow's repositories: not read)"},
		], ["https://github.com/acme/app/pull/7", "https://github.com/acme/app/pull/5"]], why: "ACME-3's open pull request decides it: not stuck; ACME-2's outside pull request was never asked"},
	]}
}

cases: {
	"why: every linked pull request is named: one of another repository is said outside the flow's repositories, never asked of gh, whether or not the issue holds a slot": {suite: "devflow", steps: [
		{call: "queue.whyIssueRun", args: [{links: ["https://github.com/other/zzz/pull/6"], kinds: {"other/zzz#6": "green"}}]},
		{pick: ["lines", "prs", "ghCalls", "failed"], expect: [
			["ACME-1 Implementing, 1d (entered 2026-11-16 07:00 BRT)", "  stuck: unknown (PR other/zzz#6 is outside the flow's repositories: not read)", "  history (BRT):", "    2026-11-16 07:00 BRT  implementing 1d 5h (now)  move", "  other/zzz#6 outside the flow's repositories: not read"],
			[{pr: "other/zzz#6", unavailable: "outside the flow's repositories"}], [], true,
		]},
		{call: "queue.whyIssueRun", args: [{state: "Merged", links: ["https://github.com/other/zzz/pull/6"], kinds: {"other/zzz#6": "green"}}]},
		{pick: ["lines.1", "last", "prs", "ghCalls", "failed"], expect: ["  stuck: stuckOf does not apply: Merged holds no slot", "  other/zzz#6 outside the flow's repositories: not read", [{pr: "other/zzz#6", unavailable: "outside the flow's repositories"}], [], false], why: "an outside pull request alone does not fail an issue that holds no slot: it is by design not read, while a flow pull request gh cannot read fails whatever the state"},
	]}
	"why: none linked, none open and the rest are told apart": {suite: "devflow", steps: [
		{call: "queue.whyIssueRun", args: [{links: []}]},
		{pick: ["last"], expect: ["  open pull requests: none linked"]},
		{call: "queue.whyIssueRun", args: [{links: ["https://github.com/acme/app/pull/5"], kinds: {"acme/app#5": "closed"}}]},
		{pick: ["last"], expect: ["  open pull requests: none open"]},
	]}
	"why: a pull request gh cannot read fails the run whether it comes before or after the open one, and is a block of its own": {suite: "devflow", steps: [
		{call: "queue.whyIssueRun", args: [{links: ["https://github.com/acme/app/pull/5", "https://github.com/acme/app/pull/7"], kinds: {"acme/app#5": "green", "acme/app#7": "unread"}, timeline: _mTimeline}]},
		{pick: ["cause", "failed", "last"], expect: ["not stuck", true, "  acme/app#7 unavailable (not read)"]},
		{call: "queue.whyIssueRun", args: [{links: ["https://github.com/acme/app/pull/5"], kinds: {"acme/app#5": "green"}, timeline: _mTimeline}]},
		{pick: ["failed"], expect: [false], why: "the same issue with the unread one gone: the history is read, so nothing failed"},
	]}
	"why: why <KEY> ends with exactly the next: line prstate prints for the open pull request (FLOW-4)": {suite: "devflow", steps: [
		{call: "queue.whyIssueRun", args: [{links: ["https://github.com/acme/app/pull/5"], kinds: {"acme/app#5": "green"}, timeline: _mTimeline}]},
		{pick: ["sameNext", "last"], expect: [true, "    next: wait | retitle"]},
	]}
}
