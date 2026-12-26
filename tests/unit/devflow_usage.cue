// The dev flow's lanes follow the agents' weekly usage limit (PRONTO-3334; devflow/flow.js usageCap, usageLine, usageParse and mayStart,
// devflow/usage.ts, devflow/queue.ts, devflow/now.ts). The clock is 2026-12-07 15:00 UTC (12:00 BRT) unless a case says another. A reading is
// `{used, resets, at}`; `_usWeek1` resets a day after the clock (the week is 85.7% elapsed, so the pace cap needs 95.7% used and the stages
// stand alone), `_usHalf` resets 3.5 days after it (the week is exactly half elapsed). The stages and pace are the schema's defaults.
package unit

_usNow: "2026-12-07T15:00:00Z"
_usCfg: {stages: [{from: 70, engineers: 3}, {from: 85, engineers: 0}], pace: {points: 10, engineers: 3}, staleHours: 3, contextTokens: 120000}
_usWeek1: "2026-12-08T15:00:00Z"
_usHalf:  "2026-12-11T03:00:00Z"
_usRead: {at: _usNow}

cases: {
	"usage stages: a percent below the first stage is no cap, the stage's own percent is its cap, and the higher stage wins from its own": {suite: "devflow", steps: [
		{call: "devflow.usageCap", args: [{used: 69.9, resets: _usWeek1, _usRead}, _usCfg, _usNow]}, {expect: null, why: "just under 70 and not ahead of the week's pace"},
		{call: "devflow.usageCap", args: [{used: 70, resets: _usWeek1, _usRead}, _usCfg, _usNow]}, {expect: {engineers: 3, why: "70% of the week, resets 8 Dec 12:00 BRT"}},
		{call: "devflow.usageCap", args: [{used: 84.9, resets: _usWeek1, _usRead}, _usCfg, _usNow]}, {pick: ["engineers"], expect: [3]},
		{call: "devflow.usageCap", args: [{used: 85, resets: _usWeek1, _usRead}, _usCfg, _usNow]}, {expect: {engineers: 0, why: "85% of the week, resets 8 Dec 12:00 BRT"}},
		{call: "devflow.usageCap", args: [{used: 100, resets: _usWeek1, _usRead}, _usCfg, _usNow]}, {pick: ["engineers"], expect: [0]},
	]}
	"pace cap: used points ahead of the share of the week elapsed caps the engineers, one tenth of a point short does not": {suite: "devflow", steps: [
		{call: "devflow.usageCap", args: [{used: 60, resets: _usHalf, _usRead}, _usCfg, _usNow]}, {expect: {engineers: 3, why: "60% of the week, resets 11 Dec 00:00 BRT"}, why: "half the week is gone and 60% is used: exactly the 10 points of the pace"},
		{call: "devflow.usageCap", args: [{used: 59.9, resets: _usHalf, _usRead}, _usCfg, _usNow]}, {expect: null},
		{call: "devflow.usageCap", args: [{used: 12, resets: "2026-12-14T15:00:00Z", _usRead}, _usCfg, _usNow]}, {pick: ["engineers"], expect: [3], why: "a week just begun: 12% is ahead of the 0% elapsed"},
		{call: "devflow.usageCap", args: [{used: 90, resets: _usHalf, _usRead}, _usCfg, _usNow]}, {pick: ["engineers"], expect: [0], why: "the pace says 3 and the stage 0: the lowest wins"},
		{call: "devflow.usageCap", args: [{used: 80, resets: _usHalf, _usRead}, {stages: [{from: 70, engineers: 3}, {from: 85, engineers: 0}], pace: {points: 10, engineers: 1}, staleHours: 3, contextTokens: 120000}, _usNow]}, {pick: ["engineers"], expect: [1], why: "the stage says 3 and the pace 1"},
	]}
	"no reading is no cap, and a reading past its reset time counts as none": {suite: "devflow", steps: [
		{call: "devflow.usageCap", args: [null, _usCfg, _usNow]}, {expect: null},
		{call: "devflow.usageCap", args: [{used: 99, resets: "2026-12-07T14:00:00Z", at: "2026-12-07T13:00:00Z"}, _usCfg, _usNow]}, {expect: null, why: "the week reset an hour ago"},
		{call: "devflow.usageCap", args: [{used: 99, resets: _usNow, at: "2026-12-07T13:00:00Z"}, _usCfg, _usNow]}, {expect: null, why: "at the reset time itself"},
		{call: "devflow.usageLine", args: [{used: 99, resets: "2026-12-07T14:00:00Z", at: "2026-12-07T13:00:00Z"}, _usCfg, _usNow]}, {expect: null},
		{call: "devflow.usageLine", args: [null, _usCfg, _usNow]}, {expect: null},
	]}
	"an old reading is said to be old and its cap still holds until its reset time": {suite: "devflow", steps: [
		{call: "devflow.usageLine", args: [{used: 90, resets: _usWeek1, at: "2026-12-07T10:00:00Z"}, _usCfg, _usNow]}, {expect: "usage: 90% of the week, resets 8 Dec 12:00 BRT: no new work (P0 only) (read 5h ago: record a new one with usage <repo> --used <percent> --resets <time>)"},
		{call: "devflow.usageCap", args: [{used: 90, resets: _usWeek1, at: "2026-12-01T10:00:00Z"}, _usCfg, _usNow]}, {pick: ["engineers"], expect: [0], why: "six days old, before its reset: it still caps"},
		{call: "devflow.usageLine", args: [{used: 90, resets: _usWeek1, at: "2026-12-07T12:00:00Z"}, _usCfg, _usNow]}, {expect: "usage: 90% of the week, resets 8 Dec 12:00 BRT: no new work (P0 only)", why: "three hours is not older than three hours"},
	]}
	"the usage line says the cap: none, some engineers, or no new work": {suite: "devflow", steps: [
		{call: "devflow.usageLine", args: [{used: 40, resets: _usWeek1, _usRead}, _usCfg, _usNow]}, {expect: "usage: 40% of the week, resets 8 Dec 12:00 BRT: no cap"},
		{call: "devflow.usageLine", args: [{used: 75, resets: _usWeek1, _usRead}, _usCfg, _usNow]}, {expect: "usage: 75% of the week, resets 8 Dec 12:00 BRT: at most 3 engineers at once"},
		{call: "devflow.usageLine", args: [{used: 90, resets: _usWeek1, _usRead}, {stages: [{from: 70, engineers: 1}], pace: {points: 10, engineers: 3}, staleHours: 3, contextTokens: 120000}, _usNow]}, {expect: "usage: 90% of the week, resets 8 Dec 12:00 BRT: at most 1 engineer at once"},
	]}
	"a reading file is a closed shape: a percent, a reset time and a read time, nothing else": {suite: "devflow", steps: [
		{call: "devflow.usageParse", args: ["{\"used\":50,\"resets\":\"2026-12-08T15:00:00Z\",\"at\":\"2026-12-07T15:00:00Z\"}"]}, {expect: {reading: {used: 50, resets: "2026-12-08T15:00:00.000Z", at: "2026-12-07T15:00:00.000Z"}}},
		{call: "devflow.usageParse", args: ["not json"]}, {pick: ["error"], expect: ["not JSON"]},
		{call: "devflow.usageParse", args: ["{\"used\":101,\"resets\":\"2026-12-08T15:00:00Z\",\"at\":\"2026-12-07T15:00:00Z\"}"]}, {pick: ["error"], expect: ["used is not a percent from 0 to 100"]},
		{call: "devflow.usageParse", args: ["{\"used\":\"50\",\"resets\":\"2026-12-08T15:00:00Z\",\"at\":\"2026-12-07T15:00:00Z\"}"]}, {pick: ["error"], expect: ["used is not a percent from 0 to 100"]},
		{call: "devflow.usageParse", args: ["{\"used\":50,\"resets\":\"soon\",\"at\":\"2026-12-07T15:00:00Z\"}"]}, {pick: ["error"], expect: ["resets is not a time"]},
		{call: "devflow.usageParse", args: ["{\"used\":50,\"resets\":\"2026-12-08T15:00:00Z\",\"at\":\"2026-12-07T15:00:00Z\",\"account\":\"x\"}"]}, {pick: ["error"], expect: ["not {used, resets, at}"], why: "no account name or token can ride along"},
	]}
	"the usage verb records a reading atomically, prints it with its cap, and an unusable file is said and caps nothing": {suite: "devflow", steps: [
		{call: "queue.usageRuns", args: [[{flags: {}, at: _usNow}]]}, {pick: ["runs.0.lines", "runs.0.code", "error"], expect: [["usage: none recorded: no cap"], 0, null]},
		{call: "queue.usageRuns", args: [[{flags: {used: "75", resets: _usWeek1}, at: _usNow}, {flags: {}, at: "2026-12-07T16:00:00Z"}]]}, {pick: ["runs.0.lines", "runs.1.lines", "reading", "file"], expect: [
			["usage: 75% of the week, resets 8 Dec 12:00 BRT: at most 3 engineers at once"],
			["usage: 75% of the week, resets 8 Dec 12:00 BRT: at most 3 engineers at once"],
			{used: 75, resets: "2026-12-08T15:00:00.000Z", at: "2026-12-07T15:00:00.000Z"},
			"{\"used\":75,\"resets\":\"2026-12-08T15:00:00.000Z\",\"at\":\"2026-12-07T15:00:00.000Z\"}",
		], why: "the file holds those three fields and no more"},
		{call: "queue.usageRuns", args: [[{flags: {used: "75", resets: "2026-12-07T14:00:00Z"}, at: _usNow}, {flags: {}, at: _usNow}]]}, {pick: ["runs.0.lines", "runs.1.lines"], expect: [["usage: recorded, but 2026-12-07T14:00:00.000Z is already past: it counts as none"], ["usage: the reading is past its reset time: it counts as none"]]},
		{call: "queue.usageRuns", args: [[{flags: {used: "150", resets: _usWeek1}, at: _usNow}]]}, {pick: ["runs.0.code", "reading"], expect: [2, null], why: "a percent over 100 is refused and nothing is written"},
		{call: "queue.usageRuns", args: [[{flags: {used: "50"}, at: _usNow}]]}, {pick: ["runs.0.code"], expect: [2], why: "a percent with no reset time"},
		{call: "queue.usageRuns", args: [[{raw: "{\"used\":50,\"token\":\"x\"}"}, {flags: {}, at: _usNow}]]}, {pick: ["runs.0.code", "runs.0.lines.0", "reading"], expect: [1, "usage: usage-acme-ACME.json is no usage reading (not {used, resets, at}): it caps nothing", null]},
	]}
	"a named subscription keeps a reading of its own beside the board's, caps no lane, and its label can be no account's name (PRONTO-5153)": {suite: "devflow", steps: [
		{call: "queue.usageRuns", args: [[{flags: {subscription: "team", used: "75", resets: _usWeek1}, at: _usNow}, {flags: {subscription: "team"}, at: "2026-12-07T16:00:00Z"}, {flags: {}, at: _usNow}, {flags: {subscription: "tuning"}, at: _usNow}]]}, {pick: ["runs.0.lines", "runs.1.lines", "runs.2.lines", "runs.3.lines", "reading", "file"], expect: [
			["usage team: 75% of the week, resets 8 Dec 12:00 BRT, read 7 Dec 12:00 BRT"],
			["usage team: 75% of the week, resets 8 Dec 12:00 BRT, read 7 Dec 12:00 BRT"],
			["usage: none recorded: no cap"],
			["usage tuning: none recorded"],
			null, null,
		], why: "the subscription's 75% is kept and read back, and the board's reading stays absent: it caps no lane"},
		{call: "queue.usageRuns", args: [[{flags: {used: "40", resets: _usWeek1}, at: _usNow}, {flags: {subscription: "team", used: "90", resets: _usWeek1}, at: _usNow}]]}, {pick: ["runs.0.lines", "runs.1.lines", "reading", "team"], expect: [
			["usage: 40% of the week, resets 8 Dec 12:00 BRT: no cap"],
			["usage team: 90% of the week, resets 8 Dec 12:00 BRT, read 7 Dec 12:00 BRT"],
			{used: 40, resets: "2026-12-08T15:00:00.000Z", at: "2026-12-07T15:00:00.000Z"},
			"{\"used\":90,\"resets\":\"2026-12-08T15:00:00.000Z\",\"at\":\"2026-12-07T15:00:00.000Z\"}",
		], why: "a subscription's reading leaves the board's as it was, and its own file holds those three fields and no more"},
		{call: "queue.usageRuns", args: [[{flags: {subscription: "someone@example.com", used: "10", resets: _usWeek1}, at: _usNow}, {flags: {subscription: "true"}, at: _usNow}, {flags: {subscription: "Team"}, at: _usNow}]]}, {pick: ["runs.0.code", "runs.1.code", "runs.2.code", "runs.0.lines.0"], expect: [2, 2, 2, "usage: --subscription <name> is a label of lowercase letters, digits and hyphens, never the account's name"], why: "an email, a bare flag and capitals are refused before anything is written"},
	]}
	"a lane below its usage cap pulls up to it and then waits, naming the percent and the reset time; work running is never stopped": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 75, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 1, name: "running", state: "Implementing", module: "aprende"},
			{seq: 2, name: "running too", state: "Implementing", module: "aprende"},
			{seq: 5, name: "a", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
			{seq: 6, name: "b", state: "Ready", module: "aprende", ready: "2026-12-07T11:00:00Z"},
		]}, "engineer", 3]}, {pick: ["started", "writes"], expect: [["ACME-5", "waits", "waits"], ["moveIssue ACME-5 Implementing", "comment i-acme-5"]], why: "cap 3 of 6 slots, 2 busy: one more, then none"},
		{call: "queue.starts", args: [{now: _usNow, reading: {used: 75, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 1, name: "running", state: "Implementing", module: "aprende"},
			{seq: 2, name: "running too", state: "Implementing", module: "aprende"},
			{seq: 3, name: "running three", state: "Implementing", module: "aprende"},
			{seq: 6, name: "b", state: "Ready", module: "aprende", ready: "2026-12-07T11:00:00Z"},
		]}, "ACME-6"]}, {pick: ["outcome", "message", "writes"], expect: ["waits", "ACME-6 waits: usage is 75% of the week, resets 8 Dec 12:00 BRT: at most 3 engineers at once; 3 of 6 engineer slots busy", []]},
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 75, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 1, name: "r1", state: "Implementing", module: "aprende"},
			{seq: 2, name: "r2", state: "Implementing", module: "aprende"},
			{seq: 3, name: "r3", state: "Implementing", module: "aprende"},
			{seq: 4, name: "r4", state: "Implementing", module: "aprende"},
			{seq: 5, name: "a", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["waits"], []], why: "a lane already above its cap (4 of a cap of 3) starts nothing, and nothing running is moved"},
	]}
	"without a reading, with one past its reset or below every limit the lane pulls as it did": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{now: _usNow, issues: [
			{seq: 1, name: "r1", state: "Implementing", module: "aprende"},
			{seq: 2, name: "r2", state: "Implementing", module: "aprende"},
			{seq: 3, name: "r3", state: "Implementing", module: "aprende"},
			{seq: 5, name: "a", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-5"]], why: "no reading"},
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 99, resets: "2026-12-07T14:00:00Z", at: "2026-12-07T13:00:00Z"}, issues: [
			{seq: 1, name: "r1", state: "Implementing", module: "aprende"},
			{seq: 2, name: "r2", state: "Implementing", module: "aprende"},
			{seq: 3, name: "r3", state: "Implementing", module: "aprende"},
			{seq: 5, name: "a", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-5"]], why: "a reading past its reset time"},
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 40, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 1, name: "r1", state: "Implementing", module: "aprende"},
			{seq: 2, name: "r2", state: "Implementing", module: "aprende"},
			{seq: 3, name: "r3", state: "Implementing", module: "aprende"},
			{seq: 5, name: "a", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started"], expect: [["ACME-5"]], why: "a reading that reaches no stage and is not ahead of the pace"},
	]}
	"at a cap of 0 a P0 still starts, past an older issue that waits, and the SRE and architect lanes start nothing": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 90, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 6, name: "older", state: "Ready", module: "aprende", ready: "2026-12-07T09:00:00Z"},
			{seq: 5, name: "urgent", state: "Ready", module: "aprende", priority: "urgent", ready: "2026-12-07T10:00:00Z"},
		]}, "engineer", 1]}, {pick: ["started", "writes"], expect: [["ACME-5"], ["moveIssue ACME-5 Implementing", "comment i-acme-5"]]},
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 90, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 5, name: "infra work", state: "Ready", module: "infra", ready: "2026-12-07T10:00:00Z"},
		]}, "SRE", 1]}, {pick: ["started", "writes"], expect: [["waits"], []], why: "the SRE lane has a free slot and no work running, and the cap is 0"},
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 90, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 5, name: "design work", state: "Ready", module: "design", ready: "2026-12-07T10:00:00Z"},
		]}, "architect", 1]}, {pick: ["started", "writes"], expect: [["waits"], []]},
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 75, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 5, name: "infra work", state: "Ready", module: "infra", ready: "2026-12-07T10:00:00Z"},
		]}, "SRE", 1]}, {pick: ["started"], expect: [["ACME-5"]], why: "a cap above 0 limits the engineers alone"},
	]}
	"the feature slots stay within the cap, and one slot is always open to any issue": {suite: "devflow", steps: [
		{call: "queue.pulls", args: [{now: _usNow, reading: {used: 75, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 5, name: "plain", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
			{seq: 7, name: "plain too", state: "Ready", module: "aprende", ready: "2026-12-07T10:30:00Z"},
			{seq: 6, name: "feature", state: "Ready", module: "aprende", feature: true, ready: "2026-12-07T11:00:00Z"},
		]}, "engineer", 3]}, {pick: ["started"], expect: [["ACME-5", "ACME-6", "waits"]], why: "cap 3: of the three slots two are kept for features (the three reserved are cut to leave one open to any): the plain issue takes the open one, the feature a kept one, and the second plain issue waits for a feature"},
	]}
	"status says the usage after the slots, and an idle session on a lane held by the cap is not paired with a next key": {suite: "devflow", steps: [
		{call: "queue.statusRuns", args: [{now: _usNow, reading: {used: 90, resets: _usWeek1, at: _usNow}, issues: [
			{seq: 2, name: "in review", state: "Review", module: "aprende", updated: "2026-12-07T10:00:00Z", moves: [{state: "Review", at: "2026-12-07T10:00:00Z"}], comments: [{html: "<p>Ready → Implementing (claim aaaaaaaa-0002 by local_y)</p>", at: "2026-12-07T10:00:00Z"}]},
			{seq: 3, name: "head", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
		]}, 1]}, {pick: ["0.lines.0", "0.lines.1", "0.json.usage", "0.json.idle"], expect: [
			"0 of 6 engineer slots busy, 0 of 1 SRE slots busy, 0 of 1 architect slots busy",
			"usage: 90% of the week, resets 8 Dec 12:00 BRT: no new work (P0 only)",
			{reading: {used: 90, resets: _usWeek1, at: _usNow}, cap: {engineers: 0, why: "90% of the week, resets 8 Dec 12:00 BRT"}, line: "usage: 90% of the week, resets 8 Dec 12:00 BRT: no new work (P0 only)"},
			[{session: "local_y", key: "ACME-2", role: "review", lane: "engineer", next: null, held: true}],
		]},
		{call: "queue.statusRuns", args: [{now: _usNow, issues: [
			{seq: 3, name: "head", state: "Ready", module: "aprende", ready: "2026-12-07T10:00:00Z"},
		]}, 1]}, {pick: ["0.lines.1", "0.json.usage"], expect: ["queue order: ready, jump: P0/P1 bugs", null], why: "no reading: no line and no field, the status as it was"},
	]}
	"now says the usage line after its verdict, and an idle session the cap holds is not sent to a next key": {suite: "devflow", steps: [
		{call: "queue.nowUsageLines", args: [[{session: "local_y", key: "ACME-2", next: null, held: true}], "usage: 90% of the week, resets 8 Dec 12:00 BRT: no new work (P0 only)"]}, {expect: [
			"0 merging by themselves, 0 need someone; idle: local_y → held by the usage cap",
			"usage: 90% of the week, resets 8 Dec 12:00 BRT: no new work (P0 only)",
		]},
		{call: "queue.nowUsageLines", args: [[{session: "local_y", key: "ACME-2", next: null}], null]}, {expect: ["0 merging by themselves, 0 need someone; idle: local_y → nothing Ready"], why: "no reading: the line is as it was"},
	]}
	"the workflow carries the usage rules: the cap, the lead's reading, one agent for one issue, the handover and the background wait": {suite: "devflow", steps: [
		{call: "queue.workflowRuleHas", args: ["records the weekly usage at each status check"]}, {expect: true},
		{call: "queue.workflowRuleHas", args: ["at most that many engineers are Implementing at once"]}, {expect: true},
		{call: "queue.workflowRuleHas", args: ["at a cap of 0: finish what is running, merge what is ready, keep production watch and releases going"]}, {expect: true},
		{call: "queue.workflowRuleHas", args: ["one issue, one agent"]}, {expect: true},
		{call: "queue.workflowRuleHas", args: ["commits, writes a short handoff and ends"]}, {expect: true},
		{call: "queue.workflowRuleHas", args: ["one background command that ends when it does, never by polling"]}, {expect: true},
	]}
}
