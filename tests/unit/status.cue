// status' rules (../../status/status.js) on the inputs they were written for. Every webhook here is a stand-in.
package unit

_log: """
	2026-12-02T08:00:00-03:00 brawl-chess released 11111111 (took 12 min)
	2026-12-02T09:05:44-03:00 studio released 22222222
	2026-12-02T09:59:22-03:00 brawl-chess failed 33333333 (the preview failed (exit 1): nothing released): 24.8 min
	2026-12-02T10:55:00-03:00 brawl-chess failed 44444444 (again)
	"""

// `pronto-devflow status --json`, as far as the board reads it; the key prefix is the board's own.
_board: {
	slots: {engineer: {of: 9, on: ["ACME-1", "ACME-2"]}, SRE: {of: 1, on: []}}
	starving: [{key: "ACME-90", age: "3d"}]
	queue: {engineer: [{key: "ACME-90", title: "OBMEP track live (2d)"}, {key: "ACME-463", title: "Studio hot swap: [x](https://e) **now**"}]}
	issues: {Refine: [], Implementing: ["ACME-471 a status-notify plugin"], Backlog: ["ACME-5 not shown"]}
}

_data: {
	board:         {head: "slots busy: engineer 2/9, SRE 0/1 · starving: 1", pending: ["• ACME-90 [ready engineer] OBMEP track live (2d)", "• ACME-471 [implementing] a status-notify plugin"]}
	releases:      ["• brawl-chess 10:55 failed 44444444 (again)"]
	merged:        ["• pronto#832 pr-slo hold label"]
	flags_changed: ["• studio store → on"]
	flags_off:     {n: 2, lines: ["• brawl-chess: a, b"]}
	prs_open:      ["• pronto#900 clean — a title", "• pronto-plugins#720 blocked — another"]
	load:          "3.10"
}

_pad: "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
_two: {title: "Status", now: "now", sections: ["merged", "prs_open"], limit: *2000 | int, data: {load: "1", merged: ["• m1 \(_pad)"], prs_open: ["• p1 \(_pad)", "• p2 \(_pad)"]}}

cases: {
	"releases: the app's last two outcomes, in the zone, a failure with its reason cut short": {suite: "status", steps: [
		{call: "status.releases", args: ["brawl-chess", _log, "America/Sao_Paulo"]},
		{get: "length", expect: 2},
		{call: "status.releases", args: ["brawl-chess", _log, "America/Sao_Paulo"]},
		{get: "0", expect: "• brawl-chess 09:59 failed 33333333 (the preview failed \\(exit 1\\): nothing released)"},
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
		{call: "status.prsMerged", args: ["pronto", [{number: 1, title: "old", mergedAt: "2026-12-02T10:00:00Z"}, {number: 2, title: "new", mergedAt: "2026-12-02T12:30:00Z"}], "2026-12-02T12:00:00Z"], expect: ["• pronto#2 new"]},
		{call: "status.prsMerged", args: ["pronto", [], "2026-12-02T12:00:00Z"], expect: []},
	]}
	"flags: only a boolean default counts, and a change is what differs from the last read": {suite: "status", steps: [
		{call: "status.flagStates", args: [{flags: {a: {defaultVariant: "on", variants: {on: true, off: false}}, b: {defaultVariant: "off", variants: {on: true, off: false}}, c: {defaultVariant: "x", variants: {x: "text"}}}}], expect: {a: "on", b: "off"}, why: "c is not a boolean"},
		{call: "status.flagsChanged", args: [{app: {a: "off", b: "off"}}, {app: {a: "on", b: "off", c: "on"}}], expect: ["• app a → on", "• app c → on"], why: "a changed and c is new"},
		{call: "status.flagsChanged", args: [null, {app: {a: "on"}}], expect: [], why: "no earlier read, nothing to compare"},
		{call: "status.flagsOff", args: [{x: {a: "off", b: "on", c: "off"}, y: {d: "on"}}], expect: {n: 2, lines: ["• x: a, c"]}},
	]}
	"the board: each lane's slots and the starving count, and the pending issues in order with their lane and the board's own key prefix, titles inert": {suite: "status", steps: [
		{call: "status.board", args: [_board]},
		{get: "head", expect: "slots busy: engineer 2/9, SRE 0/1 · starving: 1"},
		{call: "status.board", args: [_board]},
		{get: "pending", expect: ["• ACME-90 [ready engineer] OBMEP track live \\(2d\\)", "• ACME-463 [ready engineer] Studio hot swap: \\[x\\]\\(https://e\\) \\*\\*now\\*\\*", "• ACME-471 [implementing] a status-notify plugin"], why: "Backlog is not pending work"},
		{call: "status.board", args: [{}], expect: {head: null, pending: []}, why: "a board that gave nothing"},
	]}
	"a board with a phase devflow could not read is unavailable, whole, and a lane that is no list is skipped": {suite: "status", steps: [
		{call: "status.board", args: [{slots: _board.slots, queue: {unavailable: "x"}, starving: {unavailable: "x"}}], expect: {head: null, pending: []}},
		{call: "status.board", args: [{slots: {unavailable: "x"}, queue: {}, starving: []}], expect: {head: null, pending: []}},
		{call: "status.board", args: [{slots: _board.slots, queue: {}}], expect: {head: null, pending: []}, why: "no starving list"},
		{call: "status.board", args: ["unavailable"], expect: {head: null, pending: []}},
		{call: "status.board", args: [{slots: _board.slots, starving: [], queue: {engineer: {unavailable: "x"}, SRE: [{key: "ACME-1", title: "one"}]}, issues: {Refine: "x"}}], expect: {head: "slots busy: engineer 2/9, SRE 0/1", pending: ["• ACME-1 [ready SRE] one"]}},
	]}
	"an issue in the queue and in an open state is listed once, and a title's newlines are flattened": {suite: "status", steps: [
		{call: "status.board", args: [{slots: _board.slots, starving: [], queue: {engineer: [{key: "ACME-1", title: "one"}], feature: [{key: "ACME-1", title: "one"}]}, issues: {Refine: ["ACME-1 one", "ACME-2 two\nline"], Merged: ["ACME-3 merged"]}}]},
		{get: "pending", expect: ["• ACME-1 [ready engineer] one", "• ACME-2 [refine] two line"]},
	]}
	"a command whose grandchildren hold its output answers at its deadline, timed out, and its whole process group is gone": {suite: "status", steps: [
		{call: "statusrun.hung", args: [{ms: 300}], holds: {ok: false, err: "timed out", quick: true, left: 0}},
	]}
	"a title a stranger wrote is shown as typed: masked links, bold, mentions and headings are escaped": {suite: "status", steps: [
		{call: "status.esc", args: ["[x](https://e) **b** @everyone # h"], expect: "\\[x\\]\\(https://e\\) \\*\\*b\\*\\* \\@everyone \\# h"},
		{call: "status.prsOpen", args: ["pronto", [{number: 1, title: "[x](https://e) **b**", mergeStateStatus: "CLEAN"}]], expect: ["• pronto#1 clean — \\[x\\]\\(https://e\\) \\*\\*b\\*\\*"]},
		{call: "status.prsMerged", args: ["pronto", [{number: 2, title: "[x](https://e) **b**", mergedAt: "2026-12-02T12:30:00Z"}], "2026-12-02T12:00:00Z"], expect: ["• pronto#2 \\[x\\]\\(https://e\\) \\*\\*b\\*\\*"]},
		{call: "status.releases", args: ["a", "2026-12-02T08:00:00-03:00 a failed 11111111 (see [x](https://e))", "America/Sao_Paulo"], expect: ["• a 08:00 failed 11111111 (see \\[x\\]\\(https://e\\))"], why: "release-cron's reason goes to the channel too"},
	]}
	"load: the one-minute average of uptime's line": {suite: "status", steps: [
		{call: "status.load", args: ["10:55  up 3 days,  2 users,  load averages: 3.10 2.80 2.60"], expect: "3.10"},
		{call: "status.load", args: ["garbage"], expect: "?"},
	]}
	"the message: a header, each section in the order asked, none where a section has nothing": {suite: "status", steps: [
		{call: "status.compose", args: [{title: "Status", now: "02/12 10:55 BRT", sections: ["board", "releases", "merged", "flags_changed", "flags_off", "pending", "prs_open", "load"], limit: 2000, data: _data}], matches: "^\\*\\*Status, 02/12 10:55 BRT\\*\\*\\n\\*\\*Board:\\*\\* slots busy: engineer 2/9, SRE 0/1 · starving: 1 · Mac load 3.10\\n\\n\\*\\*Releases:\\*\\*\\n• brawl-chess 10:55 failed 44444444 \\(again\\)\\n\\n\\*\\*Merged in the last hour:\\*\\*\\n• pronto#832 pr-slo hold label\\n\\n\\*\\*Flags changed since last post:\\*\\*\\n• studio store → on\\n\\n\\*\\*Flags still off in production \\(2\\), to switch:\\*\\*\\n• brawl-chess: a, b\\n\\n\\*\\*Pending features on the board:\\*\\*\\n• ACME-90 .*\\n• ACME-471 .*\\n\\n\\*\\*Open PRs:\\*\\*\\n• pronto#900 clean — a title\\n• pronto-plugins#720 blocked — another$"},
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
		{call: "statusrun.posted", args: [{answers: [{status: 204}], text: "hi @everyone"}], holds: {status: 204, calls: [{content: "hi @everyone", allowed_mentions: {parse: []}, flags: 4}], waits: []}},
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
	"a trimmed section keeps its title and what is left, never says none, and the note counts one line in the singular": {suite: "status", steps: [
		{call: "status.compose", args: [_two & {limit: 240}], matches: "\\*\\*Open PRs:\\*\\*\\n• p1 x+\\n… 1 line cut to fit 240 characters$"},
		{call: "status.compose", args: [_two & {limit: 215}], matches: "\\*\\*Open PRs:\\*\\*\\n… 2 lines cut to fit 215 characters$"},
		{call: "status.compose", args: [_two & {limit: 215}], matches: "^(?![\\s\\S]*none)"},
	]}
	"trimming goes from the last section: its lines, then its title, then the lines of the one before, its title kept": {suite: "status", steps: [
		{call: "status.compose", args: [_two & {limit: 170}], matches: "Merged in the last hour:\\*\\*\\n• m1 x+\\n… 3 lines cut to fit 170 characters$"},
		{call: "status.compose", args: [_two & {limit: 170}], matches: "^(?![\\s\\S]*Open PRs)"},
		{call: "status.compose", args: [_two & {limit: 150}], matches: "Merged in the last hour:\\*\\*\\n… 4 lines cut to fit 150 characters$"},
	]}
	"the header cut to fit still ends with the whole note": {suite: "status", steps: [
		{call: "status.compose", args: [_two & {limit: 60}], matches: "… \\d+ lines? cut to fit 60 characters$"},
	]}
	"the rules leave their input alone": {suite: "status", steps: [
		{call: "statusrun.composedTwice", args: [_two & {limit: 100}], holds: {same: true, untouched: true}},
	]}
	"a failed post saves nothing for the next message to compare with; a post that went through does": {suite: "status", steps: [
		{call: "statusrun.delivered", args: [{fail: true}], holds: {saves: 0, error: "refused"}},
		{call: "statusrun.delivered", args: [{fail: false}], holds: {saves: 1}},
	]}
	"a secret file is private to its owner: group or other bits refuse it": {suite: "status", steps: [
		{call: "status.privateMode", args: [0o100600], expect: true},
		{call: "status.privateMode", args: [0o100400], expect: true},
		{call: "status.privateMode", args: [0o100640], expect: false},
		{call: "status.privateMode", args: [0o100604], expect: false},
	]}
	"the driver while the schedule is off: --scheduled does nothing, posts nothing and succeeds": {suite: "status", steps: [
		{call: "statusrun.driver", args: [{args: ["--scheduled"]}], holds: {code: 0, err: ""}},
		{call: "statusrun.driver", args: [{args: ["--scheduled"]}]},
		{get: "out", matches: "the schedule is off"},
	]}
	"the driver's dry run reads no secret: with no secret file it still prints the message": {suite: "status", steps: [
		{call: "statusrun.driver", args: [{args: ["--dry-run"]}], holds: {code: 0, err: ""}},
		{call: "statusrun.driver", args: [{args: ["--dry-run"]}]},
		{get: "out", matches: "^\\*\\*Status, "},
	]}
	"the driver refuses a secret others can read, and one that is no Discord webhook, before any post": {suite: "status", steps: [
		{call: "statusrun.driver", args: [{args: [], secret: {content: "https://stand-in.invalid/api/webhooks/1/x", mode: 0o644}}], holds: {code: 2}},
		{call: "statusrun.driver", args: [{args: [], secret: {content: "https://stand-in.invalid/api/webhooks/1/x", mode: 0o644}}]},
		{get: "err", matches: "readable by others"},
		{call: "statusrun.driver", args: [{args: [], secret: {content: "not a webhook", mode: 0o600}}], holds: {code: 2}},
		{call: "statusrun.driver", args: [{args: [], secret: {content: "not a webhook", mode: 0o600}}]},
		{get: "err", matches: "does not hold a Discord webhook URL"},
	]}
}
