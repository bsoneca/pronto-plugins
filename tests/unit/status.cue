// status' rules (../../status/status.js) on the inputs they were written for. Every webhook here is a stand-in.
package unit

_log: """
	2026-12-02T08:00:00-03:00 brawl-chess released 11111111 (took 12 min)
	2026-12-02T09:05:44-03:00 studio released 22222222
	2026-12-02T09:59:22-03:00 brawl-chess failed 33333333 (the preview failed (exit 1): nothing released): 24.8 min
	2026-12-02T10:55:00-03:00 brawl-chess failed 44444444 (again)
	"""

_board: """
	4 of 9 engineer slots busy (PRONTO-1, PRONTO-2), 0 of 1 SRE slots busy
	starving: SRE
	  ready to pull, engineer: PRONTO-90 OBMEP track live (2d); PRONTO-463 Studio hot swap: ship a code change (2d)
	  open, Implementing: PRONTO-471 a status-notify plugin
	  open, Backlog: PRONTO-5 not shown
	"""

_long: "PRONTO-1 Ready 3d (over 3d); PRONTO-2 Ready 3d (over 3d); PRONTO-3 Ready 3d (over 3d); PRONTO-4 Ready 3d (over 3d); PRONTO-5 Ready 3d (over 3d); PRONTO-6 Ready 3d (over 3d)"

_data: {
	board:         {head: "4 of 9 engineer slots busy · starving: SRE…", pending: ["• PRONTO-90 [ready engineer] OBMEP track live (2d)", "• PRONTO-471 [implementing] a status-notify plugin"]}
	releases:      ["• brawl-chess 10:55 failed 44444444 (again)"]
	merged:        ["• #832 pr-slo hold label"]
	flags_changed: ["• studio store → on"]
	flags_off:     {n: 2, lines: ["• brawl-chess: a, b"]}
	prs_open:      ["• pronto#900 clean — a title", "• pronto-plugins#720 blocked — another"]
	load:          "3.10"
}

cases: {
	"releases: the app's last two outcomes, in the zone, a failure with its reason cut short": {suite: "status", steps: [
		{call: "status.releases", args: ["brawl-chess", _log, "America/Sao_Paulo"]},
		{get: "length", expect: 2},
		{call: "status.releases", args: ["brawl-chess", _log, "America/Sao_Paulo"]},
		{get: "0", expect: "• brawl-chess 09:59 failed 33333333 (the preview failed (exit 1): nothing released)"},
		{call: "status.releases", args: ["brawl-chess", _log, "America/Sao_Paulo"]},
		{get: "1", expect: "• brawl-chess 10:55 failed 44444444 (again)"},
		{call: "status.releases", args: ["studio", _log, "America/Sao_Paulo"], expect: ["• studio 09:05 released 22222222"], why: "one outcome, and none of another app's"},
		{call: "status.releases", args: ["nobody", _log, "America/Sao_Paulo"], expect: ["• nobody: none logged"]},
	]}
	"times are written in the configured zone, whatever offset the log has": {suite: "status", steps: [
		{call: "status.clock", args: ["2026-12-02T12:05:44Z", "America/Sao_Paulo"], expect: "09:05"},
		{call: "status.clock", args: ["2026-12-02T09:05:44-03:00", "Europe/Lisbon"], expect: "12:05"},
		{call: "status.stamp", args: ["2026-12-02T12:05:44Z", "America/Sao_Paulo"], expect: "02/12 09:05"},
	]}
	"open pull requests: repo, number, merge state in lower case, title cut at 60": {suite: "status", steps: [
		{call: "status.prsOpen", args: ["pronto", [{number: 7, title: "a short one", mergeStateStatus: "CLEAN"}, {number: 8, title: "xy", mergeStateStatus: "BLOCKED"}]], expect: ["• pronto#7 clean — a short one", "• pronto#8 blocked — xy"]},
		{call: "status.prsOpen", args: ["pronto", [{number: 9, title: "0123456789012345678901234567890123456789012345678901234567890123456789", mergeStateStatus: "DIRTY"}]]},
		{get: "0", expect: "• pronto#9 dirty — 012345678901234567890123456789012345678901234567890123456789"},
	]}
	"merged pull requests: only those after the cutoff": {suite: "status", steps: [
		{call: "status.prsMerged", args: [[{number: 1, title: "old", mergedAt: "2026-12-02T10:00:00Z"}, {number: 2, title: "new", mergedAt: "2026-12-02T12:30:00Z"}], "2026-12-02T12:00:00Z"], expect: ["• #2 new"]},
		{call: "status.prsMerged", args: [[], "2026-12-02T12:00:00Z"], expect: []},
	]}
	"flags: only a boolean default counts, and a change is what differs from the last read": {suite: "status", steps: [
		{call: "status.flagStates", args: [{flags: {a: {defaultVariant: "on", variants: {on: true, off: false}}, b: {defaultVariant: "off", variants: {on: true, off: false}}, c: {defaultVariant: "x", variants: {x: "text"}}}}], expect: {a: "on", b: "off"}, why: "c is not a boolean"},
		{call: "status.flagsChanged", args: [{app: {a: "off", b: "off"}}, {app: {a: "on", b: "off", c: "on"}}], expect: ["• app a → on", "• app c → on"], why: "a changed and c is new"},
		{call: "status.flagsChanged", args: [null, {app: {a: "on"}}], expect: [], why: "no earlier read, nothing to compare"},
		{call: "status.flagsOff", args: [{x: {a: "off", b: "on", c: "off"}, y: {d: "on"}}], expect: {n: 2, lines: ["• x: a, c"]}},
	]}
	"the board: the slots line with the starving one, and the pending issues in order with their lane": {suite: "status", steps: [
		{call: "status.board", args: [_board]},
		{get: "head", expect: "4 of 9 engineer slots busy (PRONTO-1, PRONTO-2), 0 of 1 SRE slots busy · starving: SRE…"},
		{call: "status.board", args: [_board]},
		{get: "pending", expect: ["• PRONTO-90 [ready engineer] OBMEP track live (2d)", "• PRONTO-463 [ready engineer] Studio hot swap: ship a code change (2d)", "• PRONTO-471 [implementing] a status-notify plugin"], why: "Backlog is not pending work"},
		{call: "status.board", args: ["4 of 9 engineer slots busy\nstarving: \(_long)"]},
		{get: "head.length", near: {value: 160, within: 40}, why: "a starving line of a hundred issues is cut"},
		{call: "status.board", args: ["nothing useful"], expect: {head: null, pending: []}},
	]}
	"load: the one-minute average of uptime's line": {suite: "status", steps: [
		{call: "status.load", args: ["10:55  up 3 days,  2 users,  load averages: 3.10 2.80 2.60"], expect: "3.10"},
		{call: "status.load", args: ["garbage"], expect: "?"},
	]}
	"the message: a header, each section in the order asked, none where a section has nothing": {suite: "status", steps: [
		{call: "status.compose", args: [{title: "Status", now: "02/12 10:55 BRT", sections: ["board", "releases", "merged", "flags_changed", "flags_off", "pending", "prs_open", "load"], limit: 2000, data: _data}], matches: "^\\*\\*Status, 02/12 10:55 BRT\\*\\*\\n\\*\\*Board:\\*\\* 4 of 9 engineer slots busy · starving: SRE… · Mac load 3.10\\n\\n\\*\\*Releases:\\*\\*\\n• brawl-chess 10:55 failed 44444444 \\(again\\)\\n\\n\\*\\*Merged in the last hour:\\*\\*\\n• #832 pr-slo hold label\\n\\n\\*\\*Flags changed since last post:\\*\\*\\n• studio store → on\\n\\n\\*\\*Flags still off in production \\(2\\), to switch:\\*\\*\\n• brawl-chess: a, b\\n\\n\\*\\*Pending features on the board:\\*\\*\\n• PRONTO-90 .*\\n• PRONTO-471 .*\\n\\n\\*\\*Open PRs:\\*\\*\\n• pronto#900 clean — a title\\n• pronto-plugins#720 blocked — another$"},
		{call: "status.compose", args: [{title: "Status", now: "02/12 10:55 BRT", sections: ["merged", "prs_open"], limit: 2000, data: {merged: [], prs_open: ["• one"]}}], matches: "\\*\\*Merged in the last hour:\\*\\*\\n• none\\n\\n\\*\\*Open PRs:\\*\\*\\n• one$", why: "only the sections asked for, an empty one saying none"},
		{call: "status.compose", args: [{title: "Status", now: "now", sections: ["prs_open"], limit: 2000, data: {}}], matches: "Board:\\*\\* unavailable · Mac load \\?", why: "a board that could not be read says so"},
	]}
	"the 2000-character cap: the lowest-priority section is trimmed first, and the last line says how many lines were cut": {suite: "status", steps: [
		{call: "status.compose", args: [{title: "Status", now: "now", sections: ["merged", "prs_open"], limit: 200, data: {load: "1", merged: ["• m1", "• m2"], prs_open: [for i, _ in [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12] {"• pronto#\(i) clean — a pull request with a longish title"}]}}]},
		{keep: "m"},
		{get: "length", near: {value: 190, within: 10}, why: "under the limit, whole lines at a time"},
		{use: "m", matches: "\\*\\*Merged in the last hour:\\*\\*\\n• m1\\n• m2\\n\\n\\*\\*Open PRs:\\*\\*\\n• pronto#0 clean"},
		{use: "m", matches: "… \\d+ lines cut to fit 200 characters$"},
	]}
	"a message that fits is not touched, and one far over keeps its header": {suite: "status", steps: [
		{call: "status.compose", args: [{title: "Status", now: "now", sections: ["prs_open"], limit: 2000, data: {load: "1", prs_open: ["• one"]}}], matches: "^[^…]*$"},
		{call: "status.compose", args: [{title: "Status", now: "now", sections: ["prs_open"], limit: 60, data: {load: "1", prs_open: ["• one", "• two"]}}], matches: "^\\*\\*Status, now\\*\\*\\n"},
		{get: "length", expect: 60},
	]}
	"a webhook is Discord's https URL; a file path, a token or a look-alike host is not": {suite: "status", steps: [
		{call: "status.isWebhook", args: ["https://discord.com/api/webhooks/123456/abc_DEF-ghi"], expect: true},
		{call: "status.isWebhook", args: ["https://discordapp.com/api/webhooks/1/x"], expect: true},
		{call: "status.isWebhook", args: ["http://discord.com/api/webhooks/1/x"], expect: false},
		{call: "status.isWebhook", args: ["https://discord.com.evil.example/api/webhooks/1/x"], expect: false},
		{call: "status.isWebhook", args: ["~/.config/pronto/discord-webhook"], expect: false},
	]}
	"posting: one call with the text and no mention parsed; the URL is the stand-in's alone": {suite: "status", steps: [
		{call: "statusrun.posted", args: [{answers: [{status: 204}], text: "hi @everyone"}], holds: {status: 204, calls: [{content: "hi @everyone", allowed_mentions: {parse: []}}], waits: []}},
	]}
	"posting: a 429 is waited for once, as long as Discord says, and posted again": {suite: "status", steps: [
		{call: "statusrun.posted", args: [{answers: [{status: 429, body: {retry_after: 1.5}}, {status: 204}]}], holds: {status: 204, waits: [1500]}},
		{call: "statusrun.posted", args: [{answers: [{status: 429, body: {}}, {status: 204}]}], holds: {waits: [1000]}, why: "no retry_after: a second"},
		{call: "statusrun.posted", args: [{answers: [{status: 429, body: {retry_after: 600}}, {status: 204}]}], holds: {waits: [30000]}, why: "never longer than half a minute"},
	]}
	"posting: a second 429, or any other refusal, throws with the status alone, and nothing is sent a third time": {suite: "status", steps: [
		{call: "statusrun.posted", args: [{answers: [{status: 429, body: {retry_after: 1}}, {status: 429, body: {retry_after: 1}}]}]},
		{get: "error", expect: "the webhook answered 429"},
		{call: "statusrun.posted", args: [{answers: [{status: 429, body: {retry_after: 1}}, {status: 429, body: {retry_after: 1}}]}]},
		{get: "calls.length", expect: 2},
		{call: "statusrun.posted", args: [{answers: [{status: 401, body: {message: "the secret body"}}]}], holds: {error: "the webhook answered 401", calls: [{content: "hello"}]}},
		{call: "statusrun.posted", args: [{answers: [{status: 401, body: {message: "the secret body"}}]}]},
		{get: "error", matches: "^the webhook answered 401$", why: "the response body is never in the error"},
	]}
}
