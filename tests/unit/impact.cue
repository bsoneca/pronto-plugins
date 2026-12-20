package unit

_impactInputs: {
	price: {hash: "10", inputs: ["source"], output: true}
	shop: {hash: "code", inputs: ["price", "board"]}
	board: {hash: "code", inputs: ["shop"]}
	raw: {hash: "code", inputs: ["price", "source"]}
	isolated: {hash: "code"}
}
_impactA: {_impactInputs, source: {hash: "first"}}
_impactB: {_impactInputs, source: {hash: "second"}}
_impactInventory: ["shop", "board", "raw", "isolated"]
_assetRun: {
	scenarios: [{id: "shop"}, {id: "board"}, {id: "slow", slow: true}]
	records: {for id in ["shop", "board", "slow"] {(id): {commit: "base", rehearsal: "green", env: "e", steps: "s", served: [], assets: {"/\(id)": "same"}}}}
	steps: {shop: "s", board: "s", slow: "s"}
	env: "e"
	changed: {base: ["README.md"]}
	ancestor: {base: true}
	lastFull: {at: "2026-01-01T10:00:00Z", releases: 0}
	now: "2026-01-01T11:00:00Z"
	greenRehearsals: ["green"]
}
_localGraph: {INTEGRATE_LOCAL_DRIVERS: "all", SCENARIOS_BASE: "HEAD"}
cases: {
	"impact: a green from a previous main still sees its old SQL edges and opaque routes": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, change: "fn.sql", text: "-- removed"}]},
		{get: "run", expect: ["a", "c"]},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, change: "handler.ts", text: "v2"}]},
		{get: "run", expect: ["a", "b", "c"]},
	]}
	"impact: the local queue checks a shared asset once even on the same tree": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, missing: true}], expect: {fetched: ["/x.js"], run: ["a"], cached: ["b", "c"]}},
		{call: "harness.ledgerRun", args: [{INTEGRATE_LOCAL_DRIVERS: "all"}, ["a", "b", "c"], [], {assets: {"/x.js": "h2"}}], expect: {fetched: ["/x.js"], run: ["a", "b"], cached: ["c"]}},
		{call: "harness.ledgerRun", args: [{INTEGRATE_LOCAL_DRIVERS: "all"}, ["a", "b", "c"], [], {assets: {}}], expect: {fetched: ["/x.js"], run: ["a", "b"], cached: ["c"]}},
		{call: "harness.ledgerRun", args: [{INTEGRATE_LOCAL_DRIVERS: "all"}, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}}], expect: {fetched: ["/x.js"], run: [], cached: ["a", "b", "c"]}},
		{call: "harness.ledgerRun", args: [{INTEGRATE_LOCAL_DRIVERS: "all", SCENARIOS_ALL: "1"}, ["a", "b", "c"], [], {assets: {}}], expect: {fetched: [], run: ["a", "b", "c"], cached: []}},
	]}
	"impact: an equal export cuts only its own path, not the raw reader": {suite: "graph", steps: [
		{call: "graph.impact", args: [_impactA, _impactB, _impactInventory], expect: {run: ["raw"], skip: ["shop", "board", "isolated"], why: {raw: ["source", "raw"]}}},
	]}
	"impact: dirty exports cross a cycle once, without affecting an unrelated test": {suite: "graph", steps: [
		{call: "graph.impact", args: [_impactA, {for k, v in _impactB if k != "price" {(k): v}, price: {hash: "20", inputs: ["source"], output: true}}, _impactInventory], expect: {run: ["shop", "board", "raw"], skip: ["isolated"], why: {shop: ["price", "shop"], board: ["price", "shop", "board"], raw: ["price", "raw"]}}},
	]}
	"impact: missing evidence, removed edges and mandatory tests run": {suite: "graph", steps: [
		{call: "graph.impact", args: [{a: {hash: "a", inputs: ["x"]}, b: {hash: "b"}, c: {hash: "c", inputs: ["z"]}}, {a: {hash: "a", inputs: []}, b: {hash: "b"}, c: {hash: "c", inputs: ["z"]}}, ["a", "b", "c", "new"], ["b"]], expect: {run: ["a", "b", "c", "new"], skip: [], why: {a: ["a"], b: ["b"], c: ["z", "c"], new: ["new"]}}},
	]}
	"impact: a missing result never counts as a verified skip": {suite: "graph", steps: [
		{call: "graph.compare", args: [{skip: ["a", "b", "c", "d"]}, {a: "fail", c: "changed", d: "pass", ran: "fail"}], expect: {missed: ["a"], changed: ["c"], unknown: ["b"]}},
	]}
	"impact: served bytes invalidate even on an inert diff and the slow scenario stays required": {suite: "graph", steps: [
		{call: "graph.scenarioImpact", args: [{_assetRun, assetsNow: {"/shop": "new", "/board": "same", "/slow": "same"}}]},
		{get: "run", expect: ["shop", "slow"]},
		{call: "graph.scenarioImpact", args: [_assetRun]},
		{get: "skip", expect: []},
	]}
}
