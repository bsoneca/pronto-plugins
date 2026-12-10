// The factory meter's pure rules (factory/meter.cue, factory/meter.json, factory/meter.js; PRONTO-3361).
// All keys, models' usage figures and dollar amounts are invented placeholders.
package unit

import (
	fy "github.com/bsoneca/pronto-plugins/factory"
)

_meterStart: {type: "message_start", message: {id: "msg_1", usage: {input_tokens: 1000, cache_read_input_tokens: 0, cache_creation_input_tokens: 0, output_tokens: 1}}}
_meterDelta: {type: "message_delta", delta: {stop_reason: "end_turn"}, usage: {output_tokens: 500}}

_fbBlock: {type: "fallback", from: {model: "claude-opus-5-5"}, trigger: {category: "bio"}}
_fbUsage: {input_tokens: 1000, output_tokens: 100, iterations: [
	{type: "message", model: "claude-opus-5-5", input_tokens: 100000, output_tokens: 0},
	{type: "fallback_message", model: "claude-sonnet-5-5", input_tokens: 1000, output_tokens: 100},
]}

cases: {
	"factory meter: the committed meter.json is what meter.cue exports": {suite: "factory", steps: [
		{call: "factoryrun.meterSame", args: [fy.meter], expect: true},
	]}
	"factory meter: every model with a window has a list price": {suite: "factory", steps: [
		{call: "factoryrun.modelsUnpriced", args: [], expect: []},
	]}
	"factory meter: worstCaseUsd bounds input by body bytes at the dearer cache-write rate plus max_tokens at output": {suite: "factory", steps: [
		// 1000 B x $8/M (opus 1 h write) + 100 x $20/M
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 1000, maxTokens: 100}, "claude-opus-5-5"], near: {value: 0.01, within: 1e-9}},
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 0, maxTokens: 1000}, "claude-opus-5-5"], near: {value: 0.02, within: 1e-9}, why: "an empty body still reserves its output"},
	]}
	"factory meter: worstCaseUsd bounds input by the context window, not the body size": {suite: "factory", steps: [
		// 200000 x $8/M + 64000 x $20/M
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 5000000, maxTokens: 64000}, "claude-opus-5-5"], near: {value: 2.88, within: 1e-9}},
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 200000, maxTokens: 64000}, "claude-opus-5-5"], near: {value: 2.88, within: 1e-9}, why: "a body exactly at the window"},
	]}
	"factory meter: worstCaseUsd prices a long prompt at the model's higher tier past its threshold": {suite: "factory", steps: [
		// haiku: 100000 tokens is not over; 1 h write $0.20/M, output $0.50/M
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 100000, maxTokens: 1000}, "claude-haiku-5-5"], near: {value: 0.0205, within: 1e-9}},
		// 100001 is over: 1 h write $1.00/M, output $2.50/M
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 150000, maxTokens: 1000}, "claude-haiku-5-5"], near: {value: 0.1525, within: 1e-9}},
	]}
	"factory meter: worstCaseUsd refuses what it cannot price": {suite: "factory", steps: [
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 10, maxTokens: 10}, "claude-unknown"], throws: "no window or price"},
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 10, maxTokens: 10}, "constructor"], throws: "no window or price", why: "an own-key lookup, not the prototype's"},
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 10}, "claude-opus-5-5"], throws: "max_tokens"},
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 10, maxTokens: 0}, "claude-opus-5-5"], throws: "max_tokens"},
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: -1, maxTokens: 10}, "claude-opus-5-5"], throws: "bodyBytes"},
	]}
	"factory meter: admitCall admits under every cap and refuses the first scope over": {suite: "factory", steps: [
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 1, issue: 2, week: 3}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 10, issue: 20, week: 50}}], expect: {admitted: true, status: 200, limiting: null, reason: ""}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 9.5, issue: 2, week: 3}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 10, issue: 20, week: 50}}], holds: {admitted: false, status: 402, limiting: "attempt"}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 1, issue: 19.5, week: 3}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 10, issue: 20, week: 50}}], holds: {admitted: false, status: 402, limiting: "issue"}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 1, issue: 2, week: 49.5}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 10, issue: 20, week: 50}}], holds: {admitted: false, status: 402, limiting: "week"}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 9.5, issue: 19.5, week: 49.5}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 10, issue: 20, week: 50}}], holds: {limiting: "attempt"}, why: "the first of the three scopes is the one named"},
	]}
	"factory meter: admitCall counts calls in flight, so parallel calls cannot jointly pass a cap": {suite: "factory", steps: [
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 4, issue: 4, week: 4}, inflight: {attempt: 5, issue: 5, week: 5}, worst: 2, caps: {attempt: 10, issue: 20, week: 50}}], holds: {admitted: false, limiting: "attempt"}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 4, issue: 4, week: 4}, inflight: {attempt: 1, issue: 17, week: 5}, worst: 2, caps: {attempt: 10, issue: 20, week: 50}}], holds: {admitted: false, limiting: "issue"}, why: "other runs' reservations count in the issue scope"},
	]}
	"factory meter: admitCall admits a call that lands exactly on a cap and refuses one cent past it": {suite: "factory", steps: [
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 6, issue: 6, week: 6}, inflight: {attempt: 2, issue: 2, week: 2}, worst: 2, caps: {attempt: 10, issue: 10, week: 10}}], holds: {admitted: true, status: 200}, why: "6 + 2 + 2 = 10: exactly at the cap is admitted"},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 6, issue: 6, week: 6}, inflight: {attempt: 2, issue: 2, week: 2}, worst: 2.01, caps: {attempt: 10, issue: 10, week: 10}}], holds: {admitted: false, status: 402, limiting: "attempt"}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 0.1, issue: 0.1, week: 0.1}, inflight: {attempt: 0.2, issue: 0.2, week: 0.2}, worst: 0, caps: {attempt: 0.3, issue: 0.3, week: 0.3}}], holds: {admitted: true}, why: "0.1 + 0.2 is 0.30000000000000004 in floats, still at the cap"},
	]}
	"factory meter: admitCall fails closed on a missing or invalid figure": {suite: "factory", steps: [
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 1, issue: 1}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 10, issue: 20, week: 50}}], holds: {admitted: false, status: 402, limiting: "week"}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 1, issue: 1, week: 1}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 10, issue: 20}}], holds: {admitted: false, status: 402, limiting: "week"}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 1, issue: 1, week: 1}, inflight: {attempt: 0, issue: 0, week: 0}, worst: "1", caps: {attempt: 10, issue: 20, week: 50}}], holds: {admitted: false, status: 402}},
		{call: "factorymeter.admitCall", args: [{settled: {attempt: 1, issue: 1, week: 1}, inflight: {attempt: 0, issue: 0, week: 0}, worst: 1, caps: {attempt: 0, issue: 20, week: 50}}], holds: {admitted: false, limiting: "attempt"}, why: "a zero cap admits nothing"},
	]}
	"factory meter: usageFromJson reads input, output and cache tokens of a response body": {suite: "factory", steps: [
		{call: "factorymeter.usageFromJson", args: ["{\"id\":\"msg_1\",\"usage\":{\"input_tokens\":12,\"output_tokens\":34,\"cache_read_input_tokens\":5,\"cache_creation_input_tokens\":7}}"], expect: {input: 12, output: 34, cacheRead: 5, cache5m: 7, cache1h: 0}, why: "no breakdown: writes count as 5 minute"},
		{call: "factorymeter.usageFromJson", args: [{usage: {input_tokens: 1, output_tokens: 2, cache_creation_input_tokens: 9, cache_creation: {ephemeral_5m_input_tokens: 4, ephemeral_1h_input_tokens: 5}}}], expect: {input: 1, output: 2, cacheRead: 0, cache5m: 4, cache1h: 5}, why: "the breakdown splits 5 minute and 1 hour writes"},
		{call: "factorymeter.usageFromJson", args: [{usage: {input_tokens: -3, output_tokens: "x"}}], expect: {input: 0, output: 0, cacheRead: 0, cache5m: 0, cache1h: 0}, why: "a bad figure counts zero"},
	]}
	"factory meter: usageFromJson gives null for a body with no usage": {suite: "factory", steps: [
		{call: "factorymeter.usageFromJson", args: ["{\"type\":\"error\",\"error\":{\"type\":\"overloaded_error\"}}"], expect: null},
		{call: "factorymeter.usageFromJson", args: ["not json"], expect: null},
		{call: "factorymeter.usageFromJson", args: [""], expect: null},
		{call: "factorymeter.usageFromJson", args: ["null"], expect: null},
		{call: "factorymeter.usageFromJson", args: ["{\"usage\":[1,2]}"], expect: null},
	]}
	"factory meter: usageFromSse takes message_start's usage and message_delta's cumulative output_tokens, not their sum": {suite: "factory", steps: [
		{call: "factorymeter.usageFromSse", args: [[_meterStart, {type: "content_block_start"}, {type: "message_delta", usage: {output_tokens: 200}}, _meterDelta, {type: "message_stop"}]], expect: {input: 1000, output: 500, cacheRead: 0, cache5m: 0, cache1h: 0}, why: "the last cumulative count wins: 500, not 1 + 200 + 500"},
		{call: "factorymeter.usageFromSse", args: [[
			{type: "message_start", message: {usage: {input_tokens: 10, cache_read_input_tokens: 3, cache_creation_input_tokens: 4, output_tokens: 1}}},
			{type: "message_delta", usage: {output_tokens: 8}},
		]], expect: {input: 10, output: 8, cacheRead: 3, cache5m: 4, cache1h: 0}},
	]}
	"factory meter: usageFromSse reads events given as JSON text": {suite: "factory", steps: [
		{call: "factorymeter.usageFromSse", args: [[
			"{\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":7,\"output_tokens\":1}}}",
			"junk",
			"{\"type\":\"message_delta\",\"usage\":{\"output_tokens\":9}}",
		]], expect: {input: 7, output: 9, cacheRead: 0, cache5m: 0, cache1h: 0}},
	]}
	"factory meter: usageFromSse gives null for a stream cut before message_delta or before message_start": {suite: "factory", steps: [
		{call: "factorymeter.usageFromSse", args: [[_meterStart, {type: "content_block_start"}, {type: "content_block_delta"}]], expect: null},
		{call: "factorymeter.usageFromSse", args: [[_meterDelta]], expect: null},
		{call: "factorymeter.usageFromSse", args: [[]], expect: null},
	]}
	"factory meter: settleCall prices reported usage at list rates, cache read, 5 minute write, 1 hour write and plain input apart": {suite: "factory", steps: [
		// opus 5.5: input $4/M, output $20/M, cache read $0.20/M, 5 m write $5/M, 1 h write $8/M
		{call: "factorymeter.settleCall", args: [{usage: {input: 1000000, output: 0, cacheRead: 0, cache5m: 0, cache1h: 0}, model: "claude-opus-5-5", worst: 9}], holds: {usd: 4, source: "usage"}},
		{call: "factorymeter.settleCall", args: [{usage: {input: 0, output: 1000000, cacheRead: 0, cache5m: 0, cache1h: 0}, model: "claude-opus-5-5", worst: 99}], holds: {usd: 20, source: "usage"}},
		{call: "factorymeter.settleCall", args: [{usage: {input: 0, output: 0, cacheRead: 1000000, cache5m: 0, cache1h: 0}, model: "claude-opus-5-5", worst: 9}], holds: {usd: 0.2, source: "usage"}},
		{call: "factorymeter.settleCall", args: [{usage: {input: 0, output: 0, cacheRead: 0, cache5m: 1000000, cache1h: 0}, model: "claude-opus-5-5", worst: 9}], holds: {usd: 5, source: "usage"}},
		{call: "factorymeter.settleCall", args: [{usage: {input: 0, output: 0, cacheRead: 0, cache5m: 0, cache1h: 1000000}, model: "claude-opus-5-5", worst: 9}], holds: {usd: 8, source: "usage"}},
		{call: "factorymeter.settleCall", args: [{usage: {input: 1000, output: 500, cacheRead: 100000, cache5m: 2000, cache1h: 0}, model: "claude-opus-5-5", worst: 9}]},
		{get: "usd", near: {value: 0.044, within: 1e-9}},
	]}
	"factory meter: settleCall prices a long Haiku prompt at the higher tier, cache tokens counting toward it": {suite: "factory", steps: [
		{call: "factorymeter.settleCall", args: [{usage: {input: 1000, output: 1000, cacheRead: 99000, cache5m: 0, cache1h: 0}, model: "claude-haiku-5-5", worst: 9}]},
		{get: "usd", near: {value: 0.0001 + 0.0005 + 0.00099, within: 1e-9}, why: "100000 prompt tokens: base tier"},
		{call: "factorymeter.settleCall", args: [{usage: {input: 1000, output: 1000, cacheRead: 99001, cache5m: 0, cache1h: 0}, model: "claude-haiku-5-5", worst: 9}]},
		{get: "usd", near: {value: 0.0005 + 0.0025 + 0.99001 * 0.05 / 10, within: 1e-9}, why: "100001: over tier"},
	]}
	"factory meter: settleCall settles a call with no usage at its worst case": {suite: "factory", steps: [
		{call: "factorymeter.settleCall", args: [{usage: null, model: "claude-opus-5-5", worst: 2.5}], expect: {usd: 2.5, source: "worst"}},
		{call: "factorymeter.settleCall", args: [{usage: {input: 1, output: 1, cacheRead: 0, cache5m: 0, cache1h: 0}, model: "claude-unknown", worst: 1.5}], expect: {usd: 1.5, source: "worst"}, why: "unpriced model: charged the reservation"},
	]}
	"factory meter: a stream cut mid-way settles at worst case, a finished one at its usage": {suite: "factory", steps: [
		{call: "factoryrun.settleStream", args: [[_meterStart, {type: "content_block_delta"}], "claude-opus-5-5", 2.5], expect: {usd: 2.5, source: "worst"}},
		{call: "factoryrun.settleStream", args: [[_meterStart, _meterDelta, {type: "message_stop"}], "claude-opus-5-5", 2.5], holds: {source: "usage"}},
		{call: "factoryrun.settleStream", args: [[_meterStart, _meterDelta, {type: "message_stop"}], "claude-opus-5-5", 2.5]},
		{get: "usd", near: {value: 0.014, within: 1e-9}, why: "1000 x $4/M + 500 x $20/M"},
	]}
	"factory meter: settleCall does not cap reported usage at the reservation": {suite: "factory", steps: [
		{call: "factorymeter.settleCall", args: [{usage: {input: 0, output: 1000000, cacheRead: 0, cache5m: 0, cache1h: 0}, model: "claude-opus-5-5", worst: 1}], holds: {usd: 20, source: "usage"}},
	]}
	"factory meter: runFromAuth resolves a bearer run key": {suite: "factory", steps: [
		{call: "factorymeter.runFromAuth", args: ["Bearer rk-abc", {"rk-abc": {run: "r1", issue: "KEY-1"}}], expect: {ok: true, status: 200, run: {run: "r1", issue: "KEY-1"}}},
		{call: "factorymeter.runFromAuth", args: ["bearer  rk-abc ", {"rk-abc": "r1"}], expect: {ok: true, status: 200, run: "r1"}, why: "scheme case and spacing are lenient"},
	]}
	"factory meter: runFromAuth refuses a missing, malformed or unknown key with 403": {suite: "factory", steps: [
		{call: "factorymeter.runFromAuth", args: [null, {"rk-abc": "r1"}], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["", {"rk-abc": "r1"}], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["Bearer", {"rk-abc": "r1"}], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["Bearer rk-other", {"rk-abc": "r1"}], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["Basic rk-abc", {"rk-abc": "r1"}], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["rk-abc", {"rk-abc": "r1"}], expect: {ok: false, status: 403}, why: "no scheme"},
		{call: "factorymeter.runFromAuth", args: ["Bearer rk-abc extra", {"rk-abc": "r1"}], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["Bearer rk-abc", {}], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["Bearer rk-abc", null], expect: {ok: false, status: 403}},
		{call: "factorymeter.runFromAuth", args: ["Bearer constructor", {"rk-abc": "r1"}], expect: {ok: false, status: 403}, why: "own keys only, never the prototype's"},
		{call: "factorymeter.runFromAuth", args: ["Bearer __proto__", {"rk-abc": "r1"}], expect: {ok: false, status: 403}},
	]}
	"factory meter: pathAllowed forwards the model API's paths and ignores the query string": {suite: "factory", steps: [
		{call: "factorymeter.pathAllowed", args: ["/v1/messages", "POST"], expect: {allowed: true, route: "forward", metered: true}},
		{call: "factorymeter.pathAllowed", args: ["/v1/messages?beta=true", "POST"], expect: {allowed: true, route: "forward", metered: true}, why: "Claude Code sends ?beta=true"},
		{call: "factorymeter.pathAllowed", args: ["/v1/messages/count_tokens?beta=true", "POST"], expect: {allowed: true, route: "forward", metered: false}, why: "free and has no max_tokens: forwarded, never reserved"},
		{call: "factorymeter.pathAllowed", args: ["/v1/models", "GET"], expect: {allowed: true, route: "forward", metered: false}, why: "no body to price"},
	]}
	"factory meter: pathAllowed answers HEAD /api/hello locally, never forwarded": {suite: "factory", steps: [
		{call: "factorymeter.pathAllowed", args: ["/api/hello", "HEAD"], expect: {allowed: true, route: "local", status: 200}},
		{call: "factorymeter.pathAllowed", args: ["/api/hello?x=1", "head"], expect: {allowed: true, route: "local", status: 200}, why: "method case and query are ignored"},
		{call: "factorymeter.pathAllowed", args: ["/api/hello", "POST"], expect: {allowed: false, route: null}, why: "only the probe's method"},
		{call: "factorymeter.pathAllowed", args: ["/api/hello", "GET"], expect: {allowed: false, route: null}},
	]}
	"factory meter: pathAllowed refuses every other path with 403": {suite: "factory", steps: [
		{call: "factorymeter.pathAllowed", args: ["/v1/complete", "POST"], expect: {allowed: false, route: null}},
		{call: "factorymeter.pathAllowed", args: ["/v1/messages/", "POST"], expect: {allowed: false, route: null}, why: "no trailing slash"},
		{call: "factorymeter.pathAllowed", args: ["/v1/messagesx", "POST"], expect: {allowed: false, route: null}},
		{call: "factorymeter.pathAllowed", args: ["/v1/messages/../models", "GET"], expect: {allowed: false, route: null}},
		{call: "factorymeter.pathAllowed", args: ["//v1/messages", "POST"], expect: {allowed: false, route: null}},
		{call: "factorymeter.pathAllowed", args: ["/v1/%6Dessages", "POST"], expect: {allowed: false, route: null}, why: "no percent-decoding"},
		{call: "factorymeter.pathAllowed", args: ["/V1/messages", "POST"], expect: {allowed: false, route: null}},
		{call: "factorymeter.pathAllowed", args: ["/state", "GET"], expect: {allowed: false, route: null}},
		{call: "factorymeter.pathAllowed", args: ["", "POST"], expect: {allowed: false, route: null}},
		{call: "factorymeter.pathAllowed", args: [null, "POST"], expect: {allowed: false, route: null}},
	]}
	"factory meter: a call prices every row its usage bills, advisor iterations included": {suite: "factory", steps: [
		// sonnet 5.5 message: 1000 in x $2/M + 100 out x $10/M = 0.003; opus advisor: 2000 x $4/M + 500 x $20/M = 0.018
		{call: "factorymeter.usageFromJson", args: [{usage: {input_tokens: 1000, output_tokens: 100, iterations: [{type: "advisor_message", model: "claude-opus-5-5", input_tokens: 2000, output_tokens: 500}]}}], holds: {input: 1000, output: 100}},
		{call: "factoryrun.settleUsd", args: [{usage: {input: 1000, output: 100, cacheRead: 0, cache5m: 0, cache1h: 0, iterations: [{type: "advisor_message", model: "claude-opus-5-5", input_tokens: 2000, output_tokens: 500}]}, model: "claude-sonnet-5-5", worst: 9}], near: {value: 0.021, within: 1e-9}},
		{call: "factorymeter.settleCall", args: [{usage: {input: 1000, output: 100, cacheRead: 0, cache5m: 0, cache1h: 0, iterations: [{type: "advisor_message", model: "claude-unknown", input_tokens: 5, output_tokens: 5}]}, model: "claude-sonnet-5-5", worst: 9}], expect: {usd: 9, source: "worst"}, why: "a row with no price settles at the reservation"},
		{call: "factoryrun.settleUsd", args: [{usage: {input: 1000, output: 100, cacheRead: 0, cache5m: 0, cache1h: 0, iterations: [{type: "message", input_tokens: 1000, output_tokens: 100}]}, model: "claude-sonnet-5-5", worst: 9}], near: {value: 0.003, within: 1e-9}, why: "a message iteration is the top-level usage again"},
	]}
	"factory meter: the meter and the ledger price a usage block alike": {suite: "factory", steps: [
		{call: "factoryrun.meterVsLedger", args: [{input_tokens: 1000, output_tokens: 100, iterations: [{type: "advisor_message", model: "claude-opus-5-5", input_tokens: 2000, output_tokens: 500}]}, "claude-sonnet-5-5"], expect: true},
		// 9 written in all, 5 of them 1 hour: the 5 minute figure is what is left (4), not the breakdown's own 2
		{call: "factoryrun.meterVsLedger", args: [{input_tokens: 1, output_tokens: 2, cache_creation_input_tokens: 9, cache_creation: {ephemeral_5m_input_tokens: 2, ephemeral_1h_input_tokens: 5}}, "claude-opus-5-5"], expect: true},
		{call: "factorymeter.usageFromJson", args: [{usage: {cache_creation_input_tokens: 9, cache_creation: {ephemeral_5m_input_tokens: 2, ephemeral_1h_input_tokens: 5}}}], expect: {input: 0, output: 0, cacheRead: 0, cache5m: 4, cache1h: 5}},
		{call: "factorymeter.usageFromJson", args: [{usage: {cache_creation_input_tokens: 3, cache_creation: {ephemeral_1h_input_tokens: 5}}}], expect: {input: 0, output: 0, cacheRead: 0, cache5m: 0, cache1h: 3}, why: "the 1 hour figure is capped at the total"},
	]}
	"factory meter: no day prices at today's entry, never a future-dated one": {suite: "factory", steps: [
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 1000, maxTokens: 100}, "claude-opus-5-5", {"claude-opus-5-5": [{from: "2026-11-01", input: 4, output: 20, cacheRead: 0.2, cacheWrite5m: 5, cacheWrite1h: 8}, {from: "2999-01-01", input: 400, output: 2000, cacheRead: 20, cacheWrite5m: 500, cacheWrite1h: 800}]}], near: {value: 0.01, within: 1e-9}},
		{call: "factorymeter.worstCaseUsd", args: [{bodyBytes: 1000, maxTokens: 100}, "claude-opus-5-5", {"claude-opus-5-5": [{from: "2999-01-01", input: 4, output: 20, cacheRead: 0.2, cacheWrite5m: 5, cacheWrite1h: 8}]}], throws: "no window or price", why: "only a future price: none in force"},
	]}
	"factory meter: a stream's message_delta usage overrides the start's, field by field": {suite: "factory", steps: [
		{call: "factorymeter.usageFromSse", args: [[_meterStart, {type: "message_delta", usage: {input_tokens: 1200, output_tokens: 500}}]], expect: {input: 1200, output: 500, cacheRead: 0, cache5m: 0, cache1h: 0}, why: "the delta raised input_tokens"},
		{call: "factorymeter.usageFromSse", args: [[_meterStart, {type: "message_delta", usage: {output_tokens: 500, cache_read_input_tokens: 40, cache_creation_input_tokens: 10}}]], expect: {input: 1000, output: 500, cacheRead: 40, cache5m: 10, cache1h: 0}},
		{call: "factorymeter.usageFromSse", args: [[_meterStart, {type: "message_delta", usage: {output_tokens: 500, iterations: [{type: "advisor_message", model: "claude-opus-5-5", input_tokens: 2000, output_tokens: 500}]}}]], holds: {input: 1000, output: 500}},
	]}
	"factory meter: bodyAllowed refuses server-side tools and the MCP connector": {suite: "factory", steps: [
		{call: "factorymeter.bodyAllowed", args: [{model: "claude-opus-5-5", max_tokens: 10, tools: [{name: "web_search", type: "web_search_20250305"}]}], expect: {allowed: false, status: 403, reason: "tool type \"web_search_20250305\" is not allowed"}},
		{call: "factorymeter.bodyAllowed", args: ["{\"tools\":[{\"type\":\"code_execution_20250522\",\"name\":\"code_execution\"}]}"], holds: {allowed: false, status: 403}, why: "text bodies too"},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, mcp_servers: [{type: "url", url: "https://example.invalid", name: "x"}]}], holds: {allowed: false, status: 403}},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: [{name: "Read", input_schema: {type: "object"}}, {type: "custom", name: "x", input_schema: {type: "object"}}, {type: "bash_20250124", name: "bash"}]}], expect: {allowed: true, status: 200, reason: "", media: false}, why: "client tools: no type, custom, or the client-executed Anthropic ones"},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10}], holds: {allowed: true}},
		{call: "factorymeter.bodyAllowed", args: ["not json"], holds: {allowed: false, status: 403}, why: "fail closed"},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: "web_search_20250305"}], holds: {allowed: false, status: 403}},
	]}
	"factory meter: bodyAllowed allows only a missing type, custom or a dated client tool": {suite: "factory", steps: [
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: [{type: "Web_Search_20250305", name: "w"}]}], holds: {allowed: false, status: 403}, why: "case"},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: [{type: "web_search", name: "w"}]}], holds: {allowed: false, status: 403}, why: "undated"},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: [{type: "mcp_toolset", mcp_server_name: "x"}]}], holds: {allowed: false, status: 403}},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: [{type: 5, name: "w"}]}], holds: {allowed: false, status: 403}},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: ["web_search"]}], holds: {allowed: false, status: 403}},
		{call: "factorymeter.bodyAllowed", args: [{max_tokens: 10, tools: [{type: "bash_20250124"}, {type: "custom", name: "x"}, {name: "y"}]}], holds: {allowed: true}},
	]}
	"factory meter: a declined fallback attempt is billed as the ledger bills it, from a body or a stream": {suite: "factory", steps: [
		// opus declined 100k input with no output (bio), sonnet served: the declined row is billed by its fallback block
		{call: "factoryrun.meterVsLedger", args: [_fbUsage, "claude-opus-5-5", [_fbBlock]], expect: true},
		{call: "factoryrun.meterVsLedgerSse", args: [_fbUsage, "claude-opus-5-5", [_fbBlock]], expect: true},
		{call: "factoryrun.settleUsd", args: [{usage: {input: 1000, output: 100, cacheRead: 0, cache5m: 0, cache1h: 0, iterations: _fbUsage.iterations, hops: [{model: "claude-opus-5-5", category: "bio"}]}, model: "claude-opus-5-5", worst: 9}], near: {value: 0.403, within: 1e-9}},
	]}
}
