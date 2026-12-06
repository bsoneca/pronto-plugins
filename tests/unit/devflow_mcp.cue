// The flow's read-only MCP server (change 4c, devflow/mcp_flow.ts), suite `devflow`: its tools, the inputs it refuses before any read, what it promises never to say (a token, a path, a title, a branch), that it writes
// nothing, and that its reads are `flow`'s (flowReadsOf, with its caps) kept for a few minutes and shared while in flight. The server runs in process on a fake Plane (tests/unit/devflow.js `mcpRun`), a fake gh that logs every call and,
// for `whatif` and `stats`, a whatIfReads fixture (devflow_whatif.cue `_wFix`) standing in for the read. The token the cases try to leak is `tok-secret-0123456789`.
package unit

import df "github.com/bsoneca/pronto-plugins/devflow"

_mSeed: {issues: [{seq: 1, state: "Implementing", name: "SECRET ISSUE TITLE", created: "2026-11-10T00:00:00Z", updated: "2026-11-17T10:00:00Z", moves: [{state: "Implementing", at: "2026-11-17T10:00:00Z"}]}]}

cases: {
	// --- The protocol and the tool list ---
	"mcp: initialize names the server and its tools capability, the version asked for when it is known, else the newest; a notification is not answered": {suite: "devflow", steps: [
		{call: "queue.mcpRpc", args: [[
			{jsonrpc: "2.0", id: 1, method: "initialize", params: {protocolVersion: "2024-11-05"}},
			{jsonrpc: "2.0", method: "notifications/initialized"},
			{jsonrpc: "2.0", id: 2, method: "initialize", params: {protocolVersion: "1999-01-01"}},
			{jsonrpc: "2.0", id: 3, method: "ping"},
		]]},
		{keep: "r"},
		{get: "length", expect: 3, why: "the notification has no answer"},
		{use: "r"},
		{get: "0.result", holds: {protocolVersion: "2024-11-05", serverInfo: {name: "devflow-flow"}, capabilities: {tools: {}}}},
		{use: "r"},
		{get: "1.result.protocolVersion", expect: "2025-06-18"},
		{use: "r"},
		{get: "2.result", expect: {}},
	]}
	"mcp: a line that is no JSON, a method that is none and a tool that is none are refused with the protocol's codes, and nothing breaks the rest": {suite: "devflow", steps: [
		{call: "queue.mcpRpc", args: [[
			"this is not json",
			{jsonrpc: "2.0", id: 1, method: "resources/list"},
			{jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: "plane_delete_issue", arguments: {}}},
			[1, 2],
			{jsonrpc: "2.0", id: 4, method: "tools/list"},
		]]},
		{keep: "r"},
		{map: {pick: ["id", "error.code"]}, expect: [[null, -32700], [1, -32601], [2, -32602], [null, -32600], [4, null]]},
	]}
	"mcp: the tools are now, why, stats and whatif, each marked read only, each closed to arguments it does not name": {suite: "devflow", steps: [
		{call: "queue.mcpRpc", args: [[{jsonrpc: "2.0", id: 1, method: "tools/list"}]]},
		{get: "0.result.tools"},
		{keep: "t"},
		{map: {get: "name"}, expect: ["now", "why", "stats", "whatif"]},
		{use: "t"},
		{map: {pick: ["annotations.readOnlyHint", "annotations.destructiveHint", "inputSchema.additionalProperties"]}, expect: [[true, false, false], [true, false, false], [true, false, false], [true, false, false]]},
	]}
	"mcp: the whatif schema is read from data: its parameters, lanes and ranges are stats.cue's whatifParams, its repositories the flow's, its days 1 to 90": {suite: "devflow", steps: [
		{call: "queue.mcpRpc", args: [[{jsonrpc: "2.0", id: 1, method: "tools/list"}]]},
		{get: "0.result.tools.3.inputSchema.properties"},
		{keep: "p"},
		{get: "changes.items.properties.param.enum", expect: df.whatifParams.params},
		{use: "p"},
		{get: "changes.items.properties.lane.enum", expect: df.whatifParams.lanes},
		{use: "p"},
		{get: "changes.items.x-ranges", expect: df.whatifParams.ranges},
		{use: "p"},
		{get: "repo.enum", expect: ["acme/app", "acme/web"]},
		{use: "p"},
		{get: "days", holds: {minimum: 1, maximum: 90, type: "integer"}},
		{use: "p"},
		{get: "changes", holds: {minItems: 1, maxItems: 4}},
	]}

	// --- Read only ---
	"mcp: no tool writes: the board logs no write and gh is asked only to list or view, over now, why of a pull request and of an issue, stats and whatif": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "now"},
			{tool: "why", args: {target: "acme/app#5"}},
			{tool: "why", args: {target: "ACME-1"}},
			{tool: "stats"},
			{tool: "whatif", args: {changes: [{param: "gap", value: 120}]}},
		], {fix: _wFix, prs: {"acme/app": [5]}, links: {"i-acme-1": ["https://github.com/acme/app/pull/5"]}}]},
		{keep: "r"},
		{get: "writes", expect: []},
		{use: "r"},
		{get: "ghWrites", expect: []},
		{use: "r"},
		{get: "results"},
		{map: {get: "isError"}, expect: [false, false, false, false, false]},
		{use: "r"},
		{get: "files", expect: [], why: "the server's own cache is in memory: nothing is written under the cache directory (the PR event cache is gh reads', and the fake gh answers none)"},
	]}
	"mcp: the source writes nothing, runs no command of its own and reads GitHub only through flowReadsOf, whose caps (the points run cap and the floor) stand": {suite: "devflow", steps: [
		{call: "queue.mcpSource"},
		{keep: "s"},
		{get: "writes", expect: []},
		{use: "s"},
		{get: "ownGitHubRead", expect: []},
		{use: "s"},
		{get: "readsWith", expect: true},
		{use: "s"},
		{get: "caps", expect: {maxPoints: true, floor: true}},
	]}

	// --- Inputs ---
	"mcp: a repo that is none of the flow's prs.repos, or not owner/name, is refused before any read": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "stats", args: {repo: "evil/x"}},
			{tool: "stats", args: {repo: "../etc"}},
			{tool: "now", args: {repo: "acme/app; rm -rf /"}},
			{tool: "whatif", args: {repo: 7, changes: [{param: "gap", value: 60}]}},
			{tool: "stats", args: {repo: "ACME/app"}},
		], {fix: _wFix}]},
		{keep: "r"},
		{get: "results"},
		{map: {pick: ["isError", "text"]}, expect: [
			[true, "repo evil/x is none of the flow's prs.repos (acme/app, acme/web)"],
			[true, "repo is owner/name"],
			[true, "repo is owner/name"],
			[true, "repo is owner/name"],
			[true, "repo ACME/app is none of the flow's prs.repos (acme/app, acme/web)"],
		]},
		{use: "r"},
		{get: "reads", expect: []},
		{use: "r"},
		{get: "ghCalls", expect: []},
	]}
	"mcp: days is a whole number from 1 to 90: 0, 91, 1.5, a string, null and a negative are refused, 1 and 90 are read": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "stats", args: {days: 0}},
			{tool: "stats", args: {days: 91}},
			{tool: "stats", args: {days: 1.5}},
			{tool: "stats", args: {days: "7"}},
			{tool: "stats", args: {days: null}},
			{tool: "stats", args: {days: -3}},
			{tool: "stats", args: {days: 1}},
			{tool: "stats", args: {days: 90}},
		], {fix: _wFix}]},
		{keep: "r"},
		{get: "results"},
		{map: {pick: ["isError", "text"]}, holds: [
			[true, "days is a whole number of days, 1 to 90"],
			[true, "days is a whole number of days, 1 to 90"],
			[true, "days is a whole number of days, 1 to 90"],
			[true, "days is a whole number of days, 1 to 90"],
			[true, "days is a whole number of days, 1 to 90"],
			[true, "days is a whole number of days, 1 to 90"],
			[false],
			[false],
		]},
		{use: "r"},
		{get: "reads"},
		{map: {get: "days"}, expect: [1, 90]},
	]}
	"mcp: why takes a pull request of the flow's repositories as owner/repo#n or an issue key of the flow's project, nothing else, and reads nothing for the rest": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			for t in ["acme/app#0", "acme/app#x", "acme/app#12345678", "other/repo#1", "acme/app#1; rm", "acme/app", "https://github.com/acme/app/pull/1", "acme-1", "ACME-", "ACME-1 ", "ACME-1\n", "ACME_1", "OTHER-1", "../../etc/passwd", "", "ACME-1/../../x"] {
				{tool: "why", args: {target: t}}
			},
			{tool: "why", args: {}},
			{tool: "why", args: {target: 5}},
			{tool: "why", args: {target: "acme/app#1", repo: "acme/app"}},
		], {}]},
		{keep: "r"},
		{get: "results"},
		{map: {get: "isError"}, expect: [true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true]},
		{use: "r"},
		{get: "ghCalls", expect: []},
		{use: "r"},
		{get: "writes", expect: []},
	]}
	"mcp: whatif goes through parseWhatIf: a refusal is the CLI's words, and what is not a whole number, none, on or off never reaches it": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "whatif", args: {changes: [{param: "gap", value: 5}]}},
			{tool: "whatif", args: {changes: [{param: "gap", value: 1441}]}},
			{tool: "whatif", args: {changes: [{param: "slots", lane: "x", value: 3}]}},
			{tool: "whatif", args: {changes: [{param: "slots", value: 51}]}},
			{tool: "whatif", args: {changes: [{param: "budget", value: 3}]}},
			{tool: "whatif", args: {changes: [{param: "gap", value: 60}, {param: "gap", value: 90}]}},
			{tool: "whatif", args: {changes: [{param: "fixFirst", value: "maybe"}]}},
			{tool: "whatif", args: {changes: [{param: "gap", value: "60,slots=9"}]}},
			{tool: "whatif", args: {changes: [{param: "gap", value: 1.5}]}},
			{tool: "whatif", args: {changes: [{param: "rounds", value: 21}]}},
			{tool: "whatif", args: {changes: [{param: "gap", lane: "SRE", value: 60}]}},
			{tool: "whatif", args: {changes: []}},
			{tool: "whatif", args: {changes: "gap=60"}},
			{tool: "whatif", args: {}},
			{tool: "whatif", args: {changes: [{param: "gap", value: 60, extra: 1}]}},
			{tool: "whatif", args: {changes: [{param: "gap=60,slots", value: 3}]}},
			{tool: "whatif", args: {changes: [{param: "gap", value: 60}], from: "/etc/passwd"}},
		], {fix: _wFix}]},
		{keep: "r"},
		{get: "results"},
		{map: {pick: ["isError", "text"]}, expect: [
			[true, "whatif: --whatif gap=5: a whole number of minutes, 10 to 1440"],
			[true, "whatif: --whatif gap=1441: a whole number of minutes, 10 to 1440"],
			[true, "whatif: --whatif slots=x:3: the lane is engineer, SRE, architect"],
			[true, "whatif: --whatif slots=51: a whole number of slots, 0 to 50"],
			[true, "whatif: --whatif budget: not a parameter (fixFirst, gap, slots, rounds)"],
			[true, "whatif: --whatif gap is given twice: each parameter is moved on its own"],
			[true, "whatif: --whatif fixFirst=maybe: off, or on (today's)"],
			[true, "value is a whole number, none, on or off"],
			[true, "value is a whole number, none, on or off"],
			[true, "whatif: --whatif rounds=21: none, or a whole number of rounds, 0 to 20"],
			[true, "lane is for slots only"],
			[true, "changes is a list of 1 to 4 changes"],
			[true, "changes is a list of 1 to 4 changes"],
			[true, "changes is a list of 1 to 4 changes"],
			[true, "unknown argument extra (the arguments are param, lane, value)"],
			[true, "param is one of fixFirst, gap, slots, rounds"],
			[true, "unknown argument from (the arguments are repo, days, changes)"],
		]},
		{use: "r"},
		{get: "reads", expect: [], why: "every refusal came before the read"},
	]}
	"mcp: there is no snapshot path, file or command to give: from, path, file, html, dora and runs are unknown arguments, and no read is made": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			for a in ["from", "path", "file", "html", "dora", "runs", "snapshot", "cwd"] {
				{tool: "stats", args: {"\(a)": "/etc/passwd"}}
			},
			{tool: "now", args: {from: "../x"}},
			{tool: "why", args: {target: "ACME-1", repo: "/Users/x"}},
		], {fix: _wFix}]},
		{keep: "r"},
		{get: "results"},
		{map: {get: "isError"}, expect: [true, true, true, true, true, true, true, true, true, true]},
		{use: "r"},
		{get: "results.0.text", expect: "unknown argument from (the arguments are repo, days)"},
		{use: "r"},
		{get: "reads", expect: []},
		{use: "r"},
		{get: "ghCalls", expect: []},
	]}

	// --- Outputs ---
	"mcp: stats returns the snapshot's verdict, bottlenecks, machines, lead, compare and unavailable, and nothing else": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "stats", args: {days: 7}}], {fix: _wFix}]},
		{get: "results.0.data"},
		{keep: "d"},
		{call: "queue.keysOf", args: ["$d"], expect: ["bottlenecks", "compare", "lead", "machines", "unavailable", "verdict"]},
		{use: "d"},
		{get: "verdict", matches: "."},
	]}
	"mcp: whatif returns each #WhatIf made and what it could not make: today's gap is exact and moves nothing, a gap of 180 is the 4b figures": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "whatif", args: {changes: [{param: "gap", value: 120}]}},
			{tool: "whatif", args: {changes: [{param: "gap", value: 180}]}},
			{tool: "whatif", args: {changes: [{param: "rounds", value: "none"}, {param: "slots", lane: "SRE", value: 2}]}},
		], {fix: _wFix}]},
		{keep: "r"},
		{get: "results.0.data.whatif"},
		{map: {pick: ["param", "today", "value", "exact"]}, expect: [["gap", 120, 120, true]]},
		{use: "r"},
		{get: "results.1.data.whatif"},
		{map: {pick: ["param", "value", "exact"]}, expect: [["gap", 180, true]]},
		{use: "r"},
		{get: "results.2.data"},
		{pick: ["whatif.length", "unavailable.length"], expect: [1, 1], why: "rounds is made, slots has no queue read in the fixture and is named unavailable"},
	]}
	"mcp: nothing a title, a branch or a body says is in any result: the issue and pull request titles and the branch the fakes hold are in none": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "now"},
			{tool: "why", args: {target: "acme/app#5"}},
			{tool: "why", args: {target: "ACME-1"}},
			{tool: "stats"},
			{tool: "whatif", args: {changes: [{param: "gap", value: 120}]}},
		], {fix: _wFix, prs: {"acme/app": [5]}, links: {"i-acme-1": ["https://github.com/acme/app/pull/5"]}}]},
		{get: "results"},
		{call: "queue.jsonHas", args: ["$", "SECRET"], expect: false},
		{call: "queue.jsonHas", args: ["$", "secret-branch"], expect: false},
	]}
	"mcp: now has the verdict first and the open pull requests as nowData gives them, each with its state and actor and none of its text": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "now"}], {prs: {"acme/app": [5], "acme/web": [6]}}]},
		{get: "results.0.data"},
		{keep: "d"},
		{call: "queue.keysOf", args: ["$d"], expect: ["asOf", "idle", "merging", "need", "prs", "rows", "unavailable", "verdict"]},
		{use: "d"},
		{get: "prs"},
		{map: {pick: ["repo", "number"]}, expect: [["acme/app", 5], ["acme/web", 6]]},
		{use: "d"},
		{get: "verdict", matches: "^[0-9]+ merging by themselves, [0-9]+ need someone; none idle$"},
	]}
	"mcp: why of an issue gives its state, its cause and its history and reads a linked pull request of the flow's repositories only: another repository's link is not asked of gh": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "why", args: {target: "ACME-1"}}], {links: {"i-acme-1": ["https://github.com/acme/app/pull/5", "https://github.com/other/zzz/pull/6"]}}]},
		{keep: "r"},
		{get: "results.0.data", holds: {key: "ACME-1", state: "Implementing", cause: "not stuck", prs: [{pr: "acme/app#5"}]}},
		{use: "r"},
		{get: "ghCalls"},
		{call: "queue.jsonHas", args: ["$", "other/zzz"], expect: false},
	]}
	"mcp: why of a pull request gives what whyPrData does, and names a history gh could not read instead of failing": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "why", args: {target: "acme/app#5"}}], {}]},
		{get: "results.0.data", holds: {pr: "acme/app#5", head: "aaaaaaaa", historyUnavailable: "history: unavailable (Error)"}},
	]}

	// --- What no result or error says ---
	"mcp: a token, a home path and a gh credentials file named by gh's own errors are in no line: unavailable lines are cleaned and each error is its class": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "now"},
			{tool: "why", args: {target: "acme/app#5"}},
			{tool: "why", args: {target: "ACME-1"}},
		], {ghErr: "HTTP 401: Bad credentials tok-secret-0123456789 at /Users/someone/.config/gh/hosts.yml (https://api.github.com/graphql) Authorization: Bearer ghp_abcdefghijklmnopqrstuvwxyz0123456789", links: {"i-acme-1": ["https://github.com/acme/app/pull/5"]}}]},
		{keep: "r"},
		{get: "results"},
		{call: "queue.jsonHas", args: ["$", "tok-secret"], expect: false},
		{use: "r"},
		{get: "results"},
		{call: "queue.jsonHas", args: ["$", "/Users/someone"], expect: false},
		{use: "r"},
		{get: "results"},
		{call: "queue.jsonHas", args: ["$", "hosts.yml"], expect: false},
		{use: "r"},
		{get: "results"},
		{call: "queue.jsonHas", args: ["$", "ghp_"], expect: false},
		{use: "r"},
		{get: "results.0.data.unavailable.0", matches: "^gh pr list acme/app: HTTP 401: Bad credentials <secret> at <path> \\(https://api.github.com/graphql\\)"},
		{use: "r"},
		{get: "results.1", holds: {isError: true, text: "why: unavailable (Error)"}},
	]}
	"mcp: a board that cannot be reached is named by Plane's status code and its class, never its body, its token or its path": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "now"},
			{tool: "stats"},
			{tool: "why", args: {target: "ACME-1"}},
		], {fix: _wFix, boardErr: "plane GET /workspaces/acme/projects/: 502 {\"detail\":\"tok-secret-0123456789 /Users/someone/x\"}"}]},
		{keep: "r"},
		{get: "results.0.data.unavailable"},
		{call: "queue.jsonHas", args: ["$", "board: unavailable (Error (HTTP 502)): idle sessions unknown"], expect: true},
		{use: "r"},
		{get: "results.2", holds: {isError: true, text: "why: unavailable (Error (HTTP 502))"}},
		{use: "r"},
		{get: "results"},
		{call: "queue.jsonHas", args: ["$", "tok-secret"], expect: false},
		{use: "r"},
		{get: "results"},
		{call: "queue.jsonHas", args: ["$", "/Users"], expect: false},
	]}
	"mcp: with no board token the idle sessions and the board are named unavailable and the rest is read": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "now"}], {noBoard: true}]},
		{get: "results.0.data.verdict", matches: "idle: unavailable \\(board\\) \\(partial: some sources unavailable\\)$"},
	]}
	"mcp: a failure inside a read is its class name, never its message, and is not kept: the next call reads again": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "stats"}, {tool: "stats"}], {fix: _wFix, readsFail: {times: 1, message: "ENOENT /Users/someone/secret.json tok-secret-0123456789"}}]},
		{keep: "r"},
		{get: "results.0", expect: {isError: true, text: "stats: unavailable (Error)"}},
		{use: "r"},
		{get: "results.1.isError", expect: false},
		{use: "r"},
		{get: "reads.length", expect: 2},
	]}

	// --- The reads: flow's, kept and shared ---
	"mcp: calls that come while a read runs share it: five stats calls make one read, and so do three now calls for the gh list": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{parallel: [{tool: "stats"}, {tool: "stats"}, {tool: "stats"}, {tool: "stats"}, {tool: "stats"}]},
			{parallel: [{tool: "now"}, {tool: "now"}, {tool: "now"}]},
		], {fix: _wFix, prs: {"acme/app": [5]}}]},
		{keep: "r"},
		{get: "reads.length", expect: 1},
		{use: "r"},
		{get: "ghCalls"},
		{call: "queue.countWith", args: ["$", "pr list"], expect: 2, why: "one list for each of the two repositories, once for the three calls"},
	]}
	"mcp: a read is kept five minutes for its repository and window, then made again; the repository and the days make their own": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "stats"},
			{advance: 299000},
			{tool: "stats"},
			{tool: "whatif", args: {changes: [{param: "gap", value: 120}]}},
			{tool: "stats", args: {days: 14}},
			{tool: "stats", args: {repo: "acme/web"}},
			{advance: 2000},
			{tool: "stats"},
		], {fix: _wFix}]},
		{get: "reads"},
		{map: {pick: ["repos", "days", "queue"]}, expect: [
			[["acme/app", "acme/web"], 7, false],
			[["acme/app", "acme/web"], 14, false],
			[["acme/web"], 7, false],
			[["acme/app", "acme/web"], 7, false],
		]},
	]}
	"mcp: a slots or fixFirst what-if reads the queue once, and that read serves the plain calls after it; a plain read does not serve it": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [
			{tool: "stats"},
			{tool: "whatif", args: {changes: [{param: "slots", value: 3}]}},
			{tool: "whatif", args: {changes: [{param: "fixFirst", value: "off"}]}},
			{tool: "stats"},
			{tool: "whatif", args: {changes: [{param: "gap", value: 60}]}},
		], {fix: _wFix}]},
		{get: "reads"},
		{map: {get: "queue"}, expect: [false, true]},
	]}
	"mcp: the read is flowReadsOf's own: a repository narrows the flow it is given to that repository, and a client's window is the one asked": {suite: "devflow", steps: [
		{call: "queue.mcpRun", args: [_mSeed, [{tool: "stats", args: {repo: "acme/app", days: 30}}], {fix: _wFix}]},
		{get: "reads"},
		{map: {pick: ["repos", "days", "board"]}, expect: [[["acme/app"], 30, true]]},
	]}
}
