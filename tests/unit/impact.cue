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
_launchStack: "processes:\n  crud:\n    entrypoint: [postgrest]\n  launch:\n    depends_on:\n      crud:\n        condition: process_healthy\n    entrypoint: [nu, -c, \"loop { sleep 1hr }\"]\n"
_checkRunning: {n: string, out: "  \(n):\n    depends_on:\n      launch:\n        condition: process_healthy\n    entrypoint: [sh, -c, \"cue export ./prod_watch.cue\"]\n"}
_stack: ".bayt/process-compose.yaml"
_cleanStack: "processes:\n  crud:\n    entrypoint: [mise, x, --, nu, -c, exec postgrest]\n"
_mod: "module: \"local.dev/app@v0\"\n"
_importApp: {
	(_stack):               _cleanStack
	"tests/gate/upgrade-from-released.ts": _gateRelease
	"cue.mod/module.cue":   _mod
	"release.cue":          "package app\nimport (\n\t\"local.dev/app/site\"\n\tnode \"local.dev/app/node/schema\"\n)\nx: 1\n"
	"prod_watch.cue":       "package app\nprodWatch: noise: {}\n"
	"node/schema/node.cue": "package schema\nn: 1\n"
	"site/site.cue":        "package site\ns: 1\n"
}
_gateRelease: "const cue = (e: string) => run([\"cue\", \"export\", \"-e\", e, \"./release.cue\"]);\n"
_runnerFlags: "const flagsSpec = await Deno.readTextFile(here(\"../flags_spec.cue\")).catch(() => null);\n"
cases: {
	"impact: a green from a previous main still sees its old SQL edges and opaque routes": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, change: "fn.sql", text: "-- removed"}]},
		{get: "run", expect: ["a", "c"]},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, change: "handler.ts", text: "v2"}]},
		{get: "run", expect: ["a", "b", "c"]},
	]}
	"impact: the process that runs the scenarios keeps its own cue call in the scan, another check's is left out (PRONTO-4517)": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {(_stack): _launchStack + (_checkRunning & {n: "check-online"}).out, "cue.mod/module.cue": _mod, "prod_watch.cue": "prodWatch: noise: {}\n"}, change: "prod_watch.cue", text: "prodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "check-online, the process that runs the scenarios, evaluates prod_watch.cue: what it reads is read while they run"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {(_stack): _launchStack + (_checkRunning & {n: "check-other"}).out + "  check-online:\n    depends_on:\n      launch:\n        condition: process_healthy\n    entrypoint: [true]\n", "cue.mod/module.cue": _mod, "prod_watch.cue": "prodWatch: noise: {}\n"}, change: "prod_watch.cue", text: "prodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: [], cached: ["a", "b", "c"]}, why: "control: another check runs cue after launch and nothing waits for it"},
	]}
	"impact: ops-only CUE no process reads selects no scenario, CUE a process or the runner reads selects them all (PRONTO-4449)": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {(_stack): _cleanStack, "cue.mod/module.cue": _mod, "prod_watch.cue": "prodWatch: noise: {}\n"}, change: "prod_watch.cue", text: "prodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: [], cached: ["a", "b", "c"]}, why: "prod_watch.cue only: what the scenarios exercised did not move"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {"prod_watch.cue": "prodWatch: noise: {}\n"}, change: "prod_watch.cue", text: "prodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "no process file: the readers cannot be determined, so it fails open"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {(_stack): "processes:\n  t:\n    entrypoint: [mise, x, --, cue, export, .]\n", "prod_watch.cue": "prodWatch: noise: {}\n"}, change: "prod_watch.cue", text: "prodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "a process of the stack runs cue"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, runner: _runnerFlags, extra: {(_stack): _cleanStack, "cue.mod/module.cue": _mod, "flags_spec.cue": "flagsLive: url: \"https://a.example\"\n"}, change: "flags_spec.cue", text: "flagsLive: url: \"https://b.example\"\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "the runner reads flags_spec.cue"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, runner: _runnerFlags, extra: {(_stack): _cleanStack, "cue.mod/module.cue": _mod, "prod_watch.cue": "prodWatch: noise: {}\n"}, change: "prod_watch.cue", text: "prodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: [], cached: ["a", "b", "c"]}, why: "the same runner, another file: only the file it names concerns"},
	]}
	"impact: CUE the gate evaluates to build the stack selects every scenario (release.cue, cue.mod), though no process names it (PRONTO-4449)": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {(_stack): _cleanStack, "cue.mod/module.cue": _mod, "release.cue": "GCP: name: \"a\"\n", "tests/gate/upgrade-from-released.ts": _gateRelease}, change: "release.cue", text: "GCP: name: \"b\"\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "gate/upgrade-from-released.ts names release.cue"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {(_stack): _cleanStack, "cue.mod/module.cue": "module: \"x.test/a\"\n", "tests/gate/upgrade-from-released.ts": _gateRelease}, change: "cue.mod/module.cue", text: "module: \"x.test/b\"\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "the module file is a pin"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: {(_stack): _cleanStack, "cue.mod/module.cue": _mod, "prod_watch.cue": "prodWatch: noise: {}\n", "tests/gate/upgrade-from-released.ts": _gateRelease}, change: "prod_watch.cue", text: "prodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: [], cached: ["a", "b", "c"]}, why: "the same gate code, an ops-only file"},
	]}
	"impact: a CUE file a package imported by release.cue holds selects every scenario, like release.cue; ops-only CUE still selects none (PRONTO-4449)": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: _importApp & {"site/site.cue": "package site\ns: 1\n"}, change: "site/site.cue", text: "package site\ns: 2\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "release.cue imports site; the gate evaluates release.cue"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: _importApp & {"node/schema/node.cue": "package schema\nn: 1\n"}, change: "node/schema/node.cue", text: "package schema\nn: 2\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "a package two levels in"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: _importApp & {"tests/gate/more.ts": "run([\"cue\", \"export\", ...files]);\n"}, change: "prod_watch.cue", text: "package app\nprodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: ["a", "b", "c"], cached: []}, why: "a cue call whose arguments the code cannot show and no cue-reads declares: fails open"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, extra: _importApp, change: "prod_watch.cue", text: "package app\nprodWatch: noise: {x: 1}\n"}], expect: {fetched: ["/x.js"], run: [], cached: ["a", "b", "c"]}, why: "outside every closure: the control"},
	]}
	"impact: a page-spec CUE change selects through the generated asset it moved, and no further": {suite: "graph", steps: [
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h2"}, client: ["web/"], extra: {(_stack): _cleanStack, "cue.mod/module.cue": _mod, "spec/gold.cue": "gold: 1\n", "web/x.js": "export const gold = 1;\n"}, change: "spec/gold.cue", text: "gold: 2\n", also: {"web/x.js": "export const gold = 2;\n"}}], expect: {fetched: ["/x.js"], run: ["a", "b"], cached: ["c"]}, why: "a and b loaded /x.js and the live stack serves other bytes than they recorded"},
		{call: "harness.ledgerRun", args: [_localGraph, ["a", "b", "c"], [], {assets: {"/x.js": "h1"}, client: ["web/"], extra: {(_stack): _cleanStack, "cue.mod/module.cue": _mod, "spec/gold.cue": "gold: 1\n", "web/x.js": "export const gold = 1;\n"}, change: "spec/gold.cue", text: "gold: 2\n"}], expect: {fetched: ["/x.js"], run: [], cached: ["a", "b", "c"]}, why: "the CUE moved but generated nothing a scenario loaded differently"},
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
