// The factory's cost ledger (factory/ledger.js, factory/ledger.ts) on invented transcripts: ids, branches, folders and numbers are made up.
// The prices the cases expect are the ones in factory/prices.cue (Opus 5.5 $4 in, $20 out, 5-minute write $5, 1-hour write $8, read $0.20;
// Haiku 5.5 $0.10 / $0.50, read $0.01, and over 100,000 prompt tokens $0.50 / $2.50, read $0.05), worked out by hand in each case.
package unit

import (
	"list"
	fy "github.com/bsoneca/pronto-plugins/factory"
)

// An assistant record as Claude Code writes it. Streamed, the same id is written again as the message grows.
_asst: {
	type:      "assistant"
	sessionId: "s-1"
	timestamp: *"2026-12-02T15:00:00.000Z" | string
	gitBranch: *"pronto-123/slug" | string | null
	cwd:       *"/work/app" | string
	message: {
		id:    *"msg_a" | string
		model: *"claude-opus-5-5" | string
		role:  "assistant"
		usage: {
			input_tokens:                *0 | int
			output_tokens:               *0 | int
			cache_read_input_tokens:     *0 | int
			cache_creation_input_tokens: *0 | int
			...
		}
	}
}

// The rows of a request's own tokens: 1,000,000 input, 100,000 output on Opus 5.5 is $4 + $2.
_plain: _asst & {message: usage: {input_tokens: 1000000, output_tokens: 100000}}

// The same request streamed three times, each record with more output; the last is the request.
_streamed: [
	_asst & {message: usage: {input_tokens: 1000000, output_tokens: 10}},
	_asst & {message: usage: {input_tokens: 1000000, output_tokens: 60000}},
	_asst & {message: usage: {input_tokens: 1000000, output_tokens: 100000}},
]

// A model priced twice, to check a price change: $1 / $2 until 2026-12-02, $3 / $6 from 2026-12-03.
_table: {"m-test": [
	{from: "2026-11-01", input: 1, output: 2, cacheRead: 0.1, cacheWrite5m: 1.25, cacheWrite1h: 2},
	{from: "2026-12-03", input: 3, output: 6, cacheRead: 0.3, cacheWrite5m: 3.75, cacheWrite1h: 6},
]}

cases: {
	"factory ledger: the prices committed are the ones factory/prices.cue exports": {suite: "factory", steps: [
		{call: "factoryrun.pricesSame", args: [fy.prices], expect: true},
	]}
	"factory ledger: a request repeated by streaming is one row, the last record of its id": {suite: "factory", steps: [
		{call: "factoryrun.deduped", args: [_streamed]},
		{get: "length", expect: 1},
		{call: "factoryrun.deduped", args: [_streamed]},
		{get: "0", holds: {id: "msg_a", output: 100000, input: 1000000}},
		{call: "factoryrun.deduped", args: [list.Concat([_streamed, [_asst & {message: {id: "msg_b", usage: {output_tokens: 1}}}]])]},
		{get: "length", expect: 2, why: "another id is another request"},
		{call: "factoryrun.deduped", args: [_streamed]},
		{get: "0.listValue", near: {value: 6, within: 0.000001}, why: "$4 for the input, $2 for the output: the first records' output is not added"},
	]}
	"factory ledger: only an assistant record with an id and usage is a request": {suite: "factory", steps: [
		{call: "factory.rowsOf", args: [{type: "user", message: {role: "user", content: "hi"}}], expect: []},
		{call: "factory.rowsOf", args: [{type: "assistant", message: {id: "msg_x", model: "claude-opus-5-5"}}], expect: []},
		{call: "factory.rowsOf", args: [{type: "assistant", message: {model: "claude-opus-5-5", usage: {input_tokens: 1}}}], expect: [], why: "no id, no key to count it once by"},
	]}
	"factory ledger: cache writes are 5-minute at 1.25x and 1-hour at 2x the input price, split by usage.cache_creation": {suite: "factory", steps: [
		// 1,000,000 of each on Opus 5.5: $5 + $8.
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: usage: {cache_creation_input_tokens: 2000000, cache_creation: {ephemeral_5m_input_tokens: 1000000, ephemeral_1h_input_tokens: 1000000}}}], holds: {cache5m: 1000000, cache1h: 1000000}},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: usage: {cache_creation_input_tokens: 2000000, cache_creation: {ephemeral_5m_input_tokens: 1000000, ephemeral_1h_input_tokens: 1000000}}}]},
		{get: "listValue", near: {value: 13, within: 0.000001}},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: usage: {cache_creation_input_tokens: 1000000, cache_creation: {ephemeral_5m_input_tokens: 0, ephemeral_1h_input_tokens: 1000000}}}]},
		{get: "listValue", near: {value: 8, within: 0.000001}, why: "all 1-hour: twice the $4 input"},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: usage: {cache_creation_input_tokens: 1000000}}], holds: {cache5m: 1000000, cache1h: 0}, why: "no usage.cache_creation: all of it is 5-minute"},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: usage: {cache_creation_input_tokens: 1000000}}]},
		{get: "listValue", near: {value: 5, within: 0.000001}},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: usage: {cache_creation_input_tokens: 1000000, cache_creation: {ephemeral_5m_input_tokens: 0, ephemeral_1h_input_tokens: 400000}}}], holds: {cache5m: 600000, cache1h: 400000}, why: "what usage.cache_creation does not place is 5-minute"},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: usage: {cache_read_input_tokens: 1000000}}]},
		{get: "listValue", near: {value: 0.2, within: 0.000001}, why: "Opus 5.5 reads at $0.20 a million"},
	]}
	"factory ledger: Haiku 5.5 pays higher prices for a prompt over 100,000 tokens, counting cache reads and writes": {suite: "factory", steps: [
		// 50,000 input + 50,000 read = 100,000: the lower prices. $0.005 + $0.0005 + $0.0005.
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: {model: "claude-haiku-5-5", usage: {input_tokens: 50000, cache_read_input_tokens: 50000, output_tokens: 1000}}}]},
		{get: "listValue", near: {value: 0.006, within: 0.0000001}},
		// one token more: the higher prices. $0.025 + $0.00250005 + $0.0025.
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: {model: "claude-haiku-5-5", usage: {input_tokens: 50000, cache_read_input_tokens: 50001, output_tokens: 1000}}}]},
		{get: "listValue", near: {value: 0.03000005, within: 0.0000001}},
		// the same prompt length made of a cache write: 40,000 + 60,000 written 5-minute + 1: over, write at 1.25 x $0.50 = $0.625.
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: {model: "claude-haiku-5-5", usage: {input_tokens: 40000, cache_creation_input_tokens: 60001, output_tokens: 0}}}]},
		{get: "listValue", near: {value: 0.057500625, within: 0.0000001}},
		{call: "factory.promptTokens", args: [{input: 1, output: 9, cacheRead: 2, cache5m: 3, cache1h: 4}], expect: 10, why: "output is no part of the prompt"},
	]}
	"factory ledger: a model with no price is kept with its tokens, list value 0 and the reason unpriced": {suite: "factory", steps: [
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: {model: "<synthetic>", usage: {input_tokens: 5, output_tokens: 7}}}], holds: {listValue: 0, input: 5, output: 7, issue: null, rule: "unpriced", reason: "unpriced"}},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: {model: "qwen3-coder-128k", usage: {input_tokens: 5}}}], holds: {listValue: 0, issue: null, rule: "unpriced"}, why: "its branch names an issue, but nothing was spent"},
		{call: "factoryrun.rowOfRecord", args: [_asst & {message: {model: "deepseek/deepseek-v4-pro", usage: {input_tokens: 5}}}], holds: {listValue: 0, rule: "unpriced"}},
		{call: "factory.priceFor", args: ["claude-opus-5-5", "2026-10-31"], expect: null, why: "before the model's first entry"},
	]}
	"factory ledger: a row on a price's change day, in America/Sao_Paulo, pays the new price; the day before, the old": {suite: "factory", steps: [
		// 1,000,000 input + 1,000,000 output: $1 + $2 before, $3 + $6 from 2026-12-03.
		{call: "factory.priceRow", args: [{model: "m-test", ts: "2026-12-02T12:00:00Z", input: 1000000, output: 1000000, cacheRead: 0, cache5m: 0, cache1h: 0}, _table], holds: {listValue: 3, priceFrom: "2026-11-01"}},
		{call: "factory.priceRow", args: [{model: "m-test", ts: "2026-12-03T02:59:59Z", input: 1000000, output: 1000000, cacheRead: 0, cache5m: 0, cache1h: 0}, _table], holds: {listValue: 3, priceFrom: "2026-11-01"}, why: "23:59:59 on the 2nd in Sao Paulo (UTC-3)"},
		{call: "factory.priceRow", args: [{model: "m-test", ts: "2026-12-03T03:00:00Z", input: 1000000, output: 1000000, cacheRead: 0, cache5m: 0, cache1h: 0}, _table], holds: {listValue: 9, priceFrom: "2026-12-03"}, why: "midnight on the 3rd in Sao Paulo"},
		{call: "factory.priceRow", args: [{model: "m-test", ts: "2026-12-20T12:00:00Z", input: 1000000, output: 0, cacheRead: 0, cache5m: 0, cache1h: 0}, _table], holds: {listValue: 3, priceFrom: "2026-12-03"}, why: "the last entry stays in force"},
		{call: "factory.priceRow", args: [{model: "m-test", ts: "2026-10-31T12:00:00Z", input: 1, output: 1, cacheRead: 0, cache5m: 0, cache1h: 0}, _table], holds: {listValue: 0, unpriced: true}},
		{call: "factory.dayOf", args: ["2026-12-03T02:59:59Z"], expect: "2026-12-02"},
		{call: "factory.dayOf", args: ["not a time"], expect: null},
	]}
	"factory ledger: the issue is the one key of the branch: pronto-123/slug, fix/PRONTO-123-slug, claude/pronto-123-ab12cd": {suite: "factory", steps: [
		{call: "factory.attribute", args: [{branch: "pronto-123/slug"}], holds: {issue: "PRONTO-123", rule: "branch", reason: null}},
		{call: "factory.attribute", args: [{branch: "fix/PRONTO-0045-stale-wait"}], holds: {issue: "PRONTO-45", rule: "branch"}, why: "any case; the number loses its zeros"},
		{call: "factory.attribute", args: [{branch: "claude/pronto-1171-ab12cd"}], holds: {issue: "PRONTO-1171", rule: "branch"}},
		{call: "factory.attribute", args: [{branch: "pronto-123/slug"}, {promptKeys: ["PRONTO-9"]}], holds: {issue: "PRONTO-123", rule: "branch"}, why: "the branch comes before the prompt"},
	]}
	"factory ledger: a bare number in a branch is no issue key": {suite: "factory", steps: [
		{call: "factory.attribute", args: [{branch: "pr412"}], holds: {issue: null, rule: "no key"}, why: "a pull request's number"},
		{call: "factory.attribute", args: [{branch: "fix/ports-4821"}], holds: {issue: null, rule: "no key"}},
		{call: "factory.attribute", args: [{branch: "feat/shop-35"}], holds: {issue: null, rule: "no key"}},
		{call: "factory.attribute", args: [{branch: "pronto-123x/slug"}], holds: {issue: null, rule: "no key"}, why: "a key is a whole word"},
		{call: "factory.attribute", args: [{branch: "MYPRONTO-12/slug"}], holds: {issue: null, rule: "no key"}},
	]}
	"factory ledger: no key on the branch, the first prompt naming exactly one key gives the issue": {suite: "factory", steps: [
		{call: "factory.attribute", args: [{branch: "claude/calm-otter"}, {promptKeys: ["PRONTO-7"]}], holds: {issue: "PRONTO-7", rule: "prompt", reason: null}},
		{call: "factory.attribute", args: [{branch: "main"}, {promptKeys: ["PRONTO-7"]}], holds: {issue: "PRONTO-7", rule: "prompt"}, why: "a session on main that was told its issue"},
		{call: "factory.keysIn", args: ["fix PRONTO-7 and PRONTO-07, not XPRONTO-8 or PRONTO-9z, see pronto-10"], expect: ["PRONTO-7", "PRONTO-10"]},
		{call: "factory.promptOf", args: [{type: "user", message: {role: "user", content: "work on PRONTO-7"}}], expect: "work on PRONTO-7"},
		{call: "factory.promptOf", args: [{type: "user", message: {role: "user", content: [{type: "text", text: "see PRONTO-8"}]}}], expect: "see PRONTO-8"},
		{call: "factory.promptOf", args: [{type: "user", message: {role: "user", content: [{type: "tool_result", content: "PRONTO-8"}]}}], expect: null, why: "a tool result is no prompt"},
		{call: "factory.promptOf", args: [{type: "user", isMeta: true, message: {role: "user", content: "PRONTO-8"}}], expect: null},
	]}
	"factory ledger: several keys, in the branch or in the first prompt, is a reason, not a guess": {suite: "factory", steps: [
		{call: "factory.attribute", args: [{branch: "claude/calm-otter"}, {promptKeys: ["PRONTO-7", "PRONTO-8"]}], holds: {issue: null, rule: "several keys", reason: "several keys"}},
		{call: "factory.attribute", args: [{branch: "fix/pronto-1-and-pronto-2"}, {promptKeys: ["PRONTO-7"]}], holds: {issue: null, rule: "several keys"}},
		{call: "factory.attribute", args: [{branch: "main"}, {promptKeys: ["PRONTO-7", "PRONTO-8"]}], holds: {rule: "several keys"}, why: "before the shared checkout"},
	]}
	"factory ledger: no key anywhere is a named reason: home folder, shared checkout, no branch, no key": {suite: "factory", steps: [
		{call: "factory.attribute", args: [{branch: null, cwd: "/home/dev"}, {home: "/home/dev"}], holds: {issue: null, rule: "home folder", reason: "home folder"}},
		{call: "factory.attribute", args: [{branch: "main", cwd: "/home/dev/"}, {home: "/home/dev"}], holds: {rule: "home folder"}, why: "the home folder itself, before main"},
		{call: "factory.attribute", args: [{branch: "main", cwd: "/home/dev/code/app"}, {home: "/home/dev"}], holds: {rule: "shared checkout", reason: "shared checkout"}, why: "a folder under home is not the home folder"},
		{call: "factory.attribute", args: [{branch: "master", cwd: "/work/app"}, {home: "/home/dev"}], holds: {rule: "shared checkout"}},
		{call: "factory.attribute", args: [{branch: "HEAD", cwd: "/work/app"}], holds: {rule: "no branch", reason: "no branch"}},
		{call: "factory.attribute", args: [{branch: null, cwd: "/work/app"}], holds: {rule: "no branch"}},
		{call: "factory.attribute", args: [{branch: "claude/calm-otter", cwd: "/work/app"}], holds: {rule: "no key", reason: "no key"}},
		{call: "factory.attribute", args: [{branch: "pronto-123/slug"}, {priced: false}], holds: {issue: null, rule: "unpriced"}, why: "unpriced comes first"},
	]}
	"factory ledger: every row has an issue or a reason, never both, never neither": {suite: "factory", steps: [
		{call: "factoryrun.ruleOf", args: [[
			_asst & {message: {id: "m1"}},
			_asst & {message: {id: "m2"}, gitBranch: "main"},
			_asst & {message: {id: "m3"}, gitBranch: null},
			_asst & {message: {id: "m4", model: "<synthetic>"}},
			_asst & {message: {id: "m5"}, gitBranch: "claude/x"},
		]], expect: ["branch", "shared checkout", "no branch", "unpriced", "no key"]},
		{call: "factoryrun.issueOrReason", args: [[
			_asst & {message: {id: "m1"}},
			_asst & {message: {id: "m2"}, gitBranch: "main"},
		]], expect: [["PRONTO-123", null], [null, "shared checkout"]]},
	]}
	"factory ledger: the summary adds list value in whole nano-dollars and says what share has an issue": {suite: "factory", steps: [
		{call: "factory.summarise", args: [[
			{day: "2026-12-01", model: "a", agent: "main", issue: "PRONTO-1", rule: "branch", input: 1, output: 2, cacheRead: 3, cache5m: 4, cache1h: 5, listValue: 0.1},
			{day: "2026-12-01", model: "a", agent: "x", issue: null, rule: "no key", reason: "no key", input: 1, output: 2, cacheRead: 3, cache5m: 4, cache1h: 5, listValue: 0.2},
			{day: "2026-12-02", model: "b", agent: "main", issue: "PRONTO-1", rule: "prompt", input: 1, output: 2, cacheRead: 3, cache5m: 4, cache1h: 5, listValue: 0.3},
			{day: "2026-12-02", model: "b", agent: "main", issue: "PRONTO-2", rule: "branch", input: 1, output: 2, cacheRead: 3, cache5m: 4, cache1h: 5, listValue: 0.4},
		], "day"], holds: {total: {requests: 4, input: 4, output: 8, cacheRead: 12, cache5m: 16, cache1h: 20, listValue: 1}, withIssue: 0.8, groups: [{key: "2026-12-02", requests: 2, listValue: 0.7}, {key: "2026-12-01", requests: 2, listValue: 0.3}], byIssue: [{issue: "PRONTO-1", listValue: 0.4}, {issue: "PRONTO-2", listValue: 0.4}]}, why: "0.1 + 0.2 + 0.3 + 0.4 is exactly 1 here, whatever the order"},
		{call: "factory.summarise", args: [[], "model"], holds: {total: {requests: 0, listValue: 0}, withIssue: 0, groups: [], byIssue: []}},
		{call: "factory.summarise", args: [[], "week"], throws: "cannot group by week"},
	]}
	"factory ledger: cost per merged PR is all the spend in the window over the PRs merged, failed and unattributed work included": {suite: "factory", steps: [
		{call: "factory.perMergedPr", args: [
			100,
			[{issue: "PRONTO-1", listValue: 10}, {issue: "PRONTO-2", listValue: 20}, {issue: "PRONTO-3", listValue: 5}],
			[{number: 1, keys: ["PRONTO-1"], merged: true}, {number: 2, keys: ["PRONTO-1"], merged: true}, {number: 3, keys: ["PRONTO-2"], merged: true}, {number: 4, keys: ["PRONTO-3"], merged: false}, {number: 5, keys: [], merged: true}],
		], holds: {merged: 4, total: 100, perPr: 25, finished: 2, onFinished: 30, perPrFinished: 7.5}, why: "$100 over 4 merged PRs; the narrower figure counts only PRONTO-1 and PRONTO-2, whose PRs merged ($30), PRONTO-3's PR was not"},
		{call: "factory.perMergedPr", args: [10, [{issue: "PRONTO-1", listValue: 10}], []], holds: {merged: 0, total: 10, perPr: null, onFinished: 0, perPrFinished: null}},
	]}
	"factory ledger: a request with no timestamp has no day": {suite: "factory", steps: [
		{call: "factory.dayOf", args: [null], expect: null, why: "not the epoch's day"},
		{call: "factory.dayOf", args: [""], expect: null},
		{call: "factory.rowsOf", args: [{type: "assistant", message: {id: "msg_u", model: "claude-opus-5-5", usage: {input_tokens: 1000000}}}]},
		{get: "0.ts", expect: null},
		{call: "factoryrun.deduped", args: [[{type: "assistant", message: {id: "msg_u", model: "claude-opus-5-5", usage: {input_tokens: 1000000}}}]]},
		{get: "0", holds: {day: null, listValue: 0, rule: "unpriced", issue: null}, why: "no day, no price in force: kept with its tokens, list value 0"},
	]}
	"factory ledger: an iteration of another type is its own row on its model; normal message is not added again, fallback prices both": {suite: "factory", steps: [
		{call: "factoryrun.deduped", args: [[_asst & {message: usage: {input_tokens: 1000000, iterations: [
			{type: "message", input_tokens: 1000000, output_tokens: 0},
			{type: "advisor_message", model: "claude-haiku-5-5", input_tokens: 1000000, output_tokens: 0},
			{type: "compaction", input_tokens: 1000000, output_tokens: 0},
		]}}]]},
		{keep: "rows"},
		{get: "length", expect: 3, why: "top-level + advisor_message + compaction; normal message is covered by top-level"},
		{use: "rows"},
		{get: "0", holds: {id: "msg_a", model: "claude-opus-5-5", input: 1000000}},
		{use: "rows"},
		{get: "1", holds: {id: "msg_a#advisor_message1", model: "claude-haiku-5-5", input: 1000000, listValue: 0.5, rule: "branch", issue: "PRONTO-123"}, why: "Haiku 5.5's $0.50 a million at over 100,000 prompt tokens; the row keeps the request's issue"},
		{use: "rows"},
		{get: "2", holds: {id: "msg_a#compaction2", model: "claude-opus-5-5", input: 1000000, listValue: 4, rule: "branch", issue: "PRONTO-123"}, why: "compaction without its own model inherits the parent message's model"},
		// Documented fallback shape: Fable 5.2 declines mid-output (100k in, 5k out = $0.80 + $0.20 = $1.00), Opus 4.8 serves (100k in, 1k out = $0.50 + $0.025 = $0.525).
		{call: "factoryrun.deduped", args: [[_asst & {message: {model: "claude-fable-5-2", usage: {input_tokens: 100000, output_tokens: 1000, iterations: [
			{type: "message", model: "claude-fable-5-2", input_tokens: 100000, output_tokens: 5000},
			{type: "fallback_message", model: "claude-opus-4-8", input_tokens: 100000, output_tokens: 1000},
		]}}}]]},
		{keep: "fb"},
		{get: "length", expect: 2},
		{use: "fb"},
		{get: "0", holds: {id: "msg_a", model: "claude-opus-4-8", listValue: 0.525}, why: "top-level priced on fallback serving model"},
		{use: "fb"},
		{get: "1", holds: {id: "msg_a#declined0", model: "claude-fable-5-2", listValue: 1}, why: "declined mid-output attempt is kept on its own model"},
		// Zero-output refusal in billed category (bio) via fallback content block: 2 rows ($0.525 + $0.80 = $1.325).
		{call: "factoryrun.deduped", args: [[_asst & {message: {model: "claude-fable-5-2", content: [{type: "fallback", from: {model: "claude-fable-5-2"}, trigger: {category: "bio"}}], usage: {input_tokens: 100000, output_tokens: 1000, iterations: [
			{type: "message", model: "claude-fable-5-2", input_tokens: 100000, output_tokens: 0},
			{type: "fallback_message", model: "claude-opus-4-8", input_tokens: 100000, output_tokens: 1000},
		]}}}]]},
		{keep: "bio"},
		{get: "length", expect: 2},
		{use: "bio"},
		{get: "1", holds: {id: "msg_a#declined0", model: "claude-fable-5-2", listValue: 0.8}, why: "bio zero-output decline is billed"},
		// Zero-output refusal in unbilled category (cyber): 1 row ($0.525).
		{call: "factoryrun.deduped", args: [[_asst & {message: {model: "claude-fable-5-2", content: [{type: "fallback", from: {model: "claude-fable-5-2"}, trigger: {category: "cyber"}}], usage: {input_tokens: 100000, output_tokens: 1000, iterations: [
			{type: "message", model: "claude-fable-5-2", input_tokens: 100000, output_tokens: 0},
			{type: "fallback_message", model: "claude-opus-4-8", input_tokens: 100000, output_tokens: 1000},
		]}}}]]},
		{get: "length", expect: 1, why: "cyber zero-output decline is not billed"},
		// Streamed: fallback block arrives in an earlier record than the final usage record of the same message id.
		{call: "factoryrun.deduped", args: [[
			_asst & {message: {model: "claude-fable-5-2", content: [{type: "fallback", from: {model: "claude-fable-5-2"}, trigger: {category: "reasoning_extraction"}}], usage: {input_tokens: 100000, output_tokens: 0}}},
			_asst & {message: {model: "claude-fable-5-2", content: [{type: "text", text: "ok"}], usage: {input_tokens: 100000, output_tokens: 1000, iterations: [
				{type: "message", model: "claude-fable-5-2", input_tokens: 100000, output_tokens: 0},
				{type: "fallback_message", model: "claude-opus-4-8", input_tokens: 100000, output_tokens: 1000},
			]}}},
		]]},
		{get: "length", expect: 2, why: "fallback trigger collected from earlier streamed record of same message id"},
	]}
	"factory ledger: a line of a file longer than the cap is skipped and counted, the lines around it are read": {suite: "factory", steps: [
		{call: "factoryrun.linesCapped", args: ["one\n" + "x"*50 + "\ntwo\n" + "y"*50, 10], holds: {lines: ["one", "two"], skipped: 2}, why: "a long line in the middle and a long last line without a newline"},
		{call: "factoryrun.linesCapped", args: ["ten chars!\neleven char\n", 10], holds: {lines: ["ten chars!"], skipped: 1}, why: "the cap itself is allowed"},
	]}
	"factory ledger import: a repeated id counts once, an agent's type comes from its meta file, a second import changes nothing, a changed file is read again": {suite: "factory", steps: [
		{call: "factoryrun.importRuns", args: [
			[
				{path: "-work-app/s-1.jsonl", records: [
					{type: "user", message: {role: "user", content: "no key here"}},
					_asst & {message: {id: "m1", usage: {output_tokens: 10}}},
					_asst & {message: {id: "m1", usage: {output_tokens: 20}}},
					_asst & {message: {id: "m2", usage: {input_tokens: 1000000}}, gitBranch: "main"},
				]},
				// the agent's file repeats m2, as a resumed session copies it: one request
				{path: "-work-app/s-1/subagents/agent-a1.jsonl", meta: {agentType: "oh-my-claudecode:executor"}, records: [
					{type: "user", isSidechain: true, message: {role: "user", content: "do PRONTO-77"}},
					_asst & {message: {id: "m2", usage: {input_tokens: 1000000}}, gitBranch: "main"},
					_asst & {message: {id: "m3", usage: {input_tokens: 1000000}}, gitBranch: "main"},
				]},
			],
			{path: "-work-app/s-1.jsonl", records: [
				{type: "user", message: {role: "user", content: "no key here"}},
				_asst & {message: {id: "m1", usage: {output_tokens: 20}}},
				_asst & {message: {id: "m2", usage: {input_tokens: 1000000}}, gitBranch: "main"},
				_asst & {message: {id: "m4", usage: {input_tokens: 1000000}}, gitBranch: "main"},
			]},
		], holds: [
			{read: 2, unchanged: 0, failed: 0, requests: 3, output: 20, listValue: 8.0004, agents: {"oh-my-claudecode:executor": 2, main: 1}, issues: {"PRONTO-123": 0.0004, "PRONTO-77": 8}},
			{read: 0, unchanged: 2, failed: 0, requests: 3, output: 20, listValue: 8.0004, agents: {"oh-my-claudecode:executor": 2, main: 1}, issues: {"PRONTO-123": 0.0004, "PRONTO-77": 8}},
			{read: 1, unchanged: 1, failed: 0, requests: 4, output: 20, listValue: 12.0004},
		], why: "m1 once at its last output (20 x $20 a million = $0.0004); m2 and m3 on the agent's PRONTO-77 prompt: m2 is also in the main file (a branch main, no key), and with the same output the later path, the agent's, keeps the row, so the third import's m2 does not move back"},
	]}
	"factory ledger import: a --since import is not a full one: a later import without it, or with an earlier one, reads the file again": {suite: "factory", steps: [
		{call: "factoryrun.importSeq", args: [[
			{files: [{path: "-work-app/s-1.jsonl", records: [
				_asst & {timestamp: "2026-12-01T15:00:00.000Z", message: {id: "m1", usage: {output_tokens: 1}}},
				_asst & {timestamp: "2026-12-05T15:00:00.000Z", message: {id: "m2", usage: {output_tokens: 1}}},
			]}], since: "2026-12-03"},
			{since: "2026-12-03"},
			{since: "2026-12-04"},
			{since: null},
			{since: null},
			{since: "2026-12-03"},
		]], holds: [
			{read: 1, unchanged: 0, requests: 1},
			{read: 0, unchanged: 1, requests: 1},
			{read: 0, unchanged: 1, requests: 1},
			{read: 1, unchanged: 0, requests: 2},
			{read: 0, unchanged: 1, requests: 2},
			{read: 0, unchanged: 1, requests: 2},
		], why: "the same since reads nothing new; a later one wants fewer rows than were read; no since wants the earlier row, so the file is read again and both rows are held; a full read holds every row any since wants"},
		{call: "factoryrun.importSeq", args: [[
			{files: [{path: "-work-app/s-1.jsonl", records: [
				_asst & {timestamp: "2026-12-01T15:00:00.000Z", message: {id: "m1", usage: {output_tokens: 1}}},
				_asst & {timestamp: "2026-12-03T15:00:00.000Z", message: {id: "m2", usage: {output_tokens: 1}}},
				_asst & {timestamp: "2026-12-05T15:00:00.000Z", message: {id: "m3", usage: {output_tokens: 1}}},
			]}], since: "2026-12-04"},
			{since: "2026-12-02"},
		]], holds: [{read: 1, requests: 1}, {read: 1, requests: 2}], why: "an earlier since reads the file again"},
	]}
	"factory ledger import: an assistant record that holds \"type\":\"user\" before the first prompt is still a request, and the prompt after it still gives the issue": {suite: "factory", steps: [
		{call: "factoryrun.importSeq", args: [[
			{files: [{path: "-work-app/s-1.jsonl", records: [
				_asst & {gitBranch: "claude/x", message: {id: "m1", content: [{type: "tool_use", name: "t", input: {type: "user"}}], usage: {output_tokens: 1}}},
				{type: "user", message: {role: "user", content: "work on PRONTO-5"}},
				_asst & {gitBranch: "claude/x", message: {id: "m2", usage: {output_tokens: 1}}},
			]}], since: null},
		]], holds: [{read: 1, requests: 2, issues: {"PRONTO-5": 0.00004}}], why: "m1 is kept; m1 and m2 both take the prompt's issue (1 token each at $20 a million)"},
	]}
	"factory ledger import: a request with no timestamp is counted as undated, not dropped, also under --since": {suite: "factory", steps: [
		{call: "factoryrun.importSeq", args: [[
			{files: [{path: "-work-app/s-1.jsonl", records: [
				{type: "assistant", sessionId: "s-1", gitBranch: "main", cwd: "/work/app", message: {id: "m1", model: "claude-opus-5-5", usage: {input_tokens: 5, output_tokens: 7}}},
				_asst & {message: {id: "m2", usage: {output_tokens: 1}}},
			]}], since: "2026-12-03"},
		]], holds: [{requests: 1, undated: 1}], why: "m2 is on 2026-12-02, before the since; m1 has no day and is kept"},
	]}
	"factory ledger: cwdKey extracts issue keys from worktree folder names and ignores generic paths": {suite: "factory", steps: [
		{call: "factory.cwdKey", args: ["/work/pp-3336-ledger"], expect: "PRONTO-3336"},
		{call: "factory.cwdKey", args: ["/work/pronto-wt-3337/"], expect: "PRONTO-3337"},
		{call: "factory.cwdKey", args: ["/work/wt-2191"], expect: "PRONTO-2191"},
		{call: "factory.cwdKey", args: ["/work/PRONTO-42-fix"], expect: "PRONTO-42"},
		{call: "factory.cwdKey", args: ["/work/app"], expect: null},
		{call: "factory.cwdKey", args: ["/home/dev"], expect: null},
	]}
	"factory ledger: reflogBranchAt resolves the branch checked out at the request timestamp (including same-second ties, newest first)": {suite: "factory", steps: [
		{call: "factory.reflogBranchAt", args: [[
			"1700000900\tcheckout: moving from pronto-20/second to 0123456789abcdef0123456789abcdef01234567",
			"1700000500\tcheckout: moving from pronto-10/first to pronto-20/second",
			"1700000100\tcheckout: moving from main to pronto-10/first",
		], 1700000300000], expect: "pronto-10/first"},
		{call: "factory.reflogBranchAt", args: [[
			"1700000500\tcheckout: moving from pronto-10/first to pronto-20/second",
			"1700000500\tcheckout: moving from main to pronto-10/first",
		], 1700000500000], expect: "pronto-20/second", why: "newest-first git reflog tie in same second picks the later checkout"},
		{call: "factory.reflogBranchAt", args: [[
			"1700000900\tcheckout: moving from pronto-20/second to 0123456789abcdef0123456789abcdef01234567",
		], 1700000950000], expect: null, why: "detached commit SHA is not a branch"},
	]}
	"factory ledger import: reflog attributes detached HEAD rows, tool split stores allocations (which no longer feed the caps), and losing duplicate rows do not overwrite allocations": {suite: "factory", steps: [
		{call: "factoryrun.importAttributionFlow"},
		{holds: {withIssue: 1, requests: 2, cap11: 0, cap22: 0, cap99: 0, byIssue: {"PRONTO-77": 4, "PRONTO-11": 2.5, "PRONTO-22": 2.5}}},
	]}
	"factory ledger: attribute places detached rows by reflog, worktree cwd, or tool split": {suite: "factory", steps: [
		{call: "factory.attribute", args: [{branch: "HEAD", cwd: "/work/app"}, {reflogBranch: "pronto-77/work"}], expect: {issue: "PRONTO-77", rule: "reflog", reason: null}},
		{call: "factory.attribute", args: [{branch: "HEAD", cwd: "/work/pp-88-fix"}, {}], expect: {issue: "PRONTO-88", rule: "cwd", reason: null}},
		{call: "factory.attribute", args: [{branch: "main", cwd: "/work/app"}, {promptKeys: ["PRONTO-1", "PRONTO-2"], toolKeys: ["PRONTO-2"]}], expect: {issue: "PRONTO-2", rule: "tool split", reason: null}},
	]}
	"factory ledger: toolCallKeysOf and splitSpendByToolKeys split multi-key spend evenly conserving exact nano-dollars": {suite: "factory", steps: [
		{call: "factory.toolCallKeysOf", args: [{type: "assistant", message: {content: [
			{type: "tool_use", name: "run", input: {cmd: "git branch pronto-11/a && echo PRONTO-22"}},
		]}}], expect: ["PRONTO-11", "PRONTO-22"]},
		{call: "factory.splitSpendByToolKeys", args: [10, ["PRONTO-11", "PRONTO-22", "PRONTO-33"]]},
		{get: "length", expect: 3},
		{call: "factory.splitSpendByToolKeys", args: [6, ["PRONTO-11", "PRONTO-22"]]},
		{expect: [{issue: "PRONTO-11", rule: "tool split", listValue: 3}, {issue: "PRONTO-22", rule: "tool split", listValue: 3}]},
	]}
	"factory ledger: cash is kept separate from list value and never summed with it": {suite: "factory", steps: [
		{call: "factory.summarise", args: [[
			{day: "2026-12-05", agent: "main", model: "claude-opus-5-5", input: 0, output: 0, cacheRead: 0, cache5m: 0, cache1h: 0, listValue: 4, cash: 1.5, issue: "PRONTO-9", rule: "branch", reason: null},
			{day: "2026-12-05", agent: "main", model: "claude-opus-5-5", input: 0, output: 0, cacheRead: 0, cache5m: 0, cache1h: 0, listValue: 6, cash: 0, issue: "PRONTO-9", rule: "branch", reason: null},
		], "day"]},
		{get: "total", holds: {listValue: 10, cash: 1.5}},
	]}
	"factory ledger: summariseCompute sums CPU-s and GiB-s and prices only when explicit rates are set": {suite: "factory", steps: [
		{call: "factory.summariseCompute", args: [[{cpuSec: 120, gibSec: 400}, {cpuSec: 80, gibSec: 100}]], expect: {cpuSec: 200, gibSec: 500, computeCost: null}},
		{call: "factory.summariseCompute", args: [[{cpuSec: 100, gibSec: 200}], {cpuPerSec: 0.001, gibPerSec: 0.0005}]},
		{get: "computeCost", near: {value: 0.2, within: 0.000001}},
	]}
}
