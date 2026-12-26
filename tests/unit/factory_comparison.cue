package unit

_pass: {verdict: "verified", independent: true, elapsedMs: 100}
_fast: {verdict: "verified", independent: true, elapsedMs: 10}
_fail: {verdict: "failed", independent: false}
_pair: ["first", "second"]

cases: {
	"factory evolution: no gains or speed can hide a lost fix or a protected edit": {suite: "factory", steps: [
		{call: "factoryrun.compareFixes", args: [["a", "b", "c", "d"], {a: _pass, b: _fail, c: _fail, d: _pass}, {d: _fast, c: _fast, b: _fast, a: _fail}, 5], expect: {
			gained: ["b", "c"], lost: ["a"], incomplete: [], rejected: [], retained: ["d"], verdict: "keep"
		}},
		{call: "factoryrun.compareFixes", args: [_pair, {first: _fail, second: _fail}, {first: _pass, second: {verdict: "rejected", independent: false}}], holds: {rejected: ["second"], verdict: "keep"}},
		{call: "factoryrun.compareFixes", args: [_pair, {first: _fail, second: _pass}, {first: _fast, second: _pass}], holds: {gained: ["first"], verdict: "review"}},
	]}
	"factory evolution: missing, unknown and inconclusive results never count as failures to beat": {suite: "factory", steps: [
		{call: "factoryrun.compareFixes", args: [_pair, {first: {verdict: "rejected", independent: null}, second: {verdict: "rejected", independent: false}}, {first: _pass, second: _pass}], holds: {incomplete: _pair, gained: [], verdict: "inconclusive"}},
		{call: "factoryrun.compareFixes", args: [_pair, {first: _fail, second: _fail}, {first: {verdict: "verified"}, second: {verdict: "verified", independent: false}}], holds: {incomplete: _pair, gained: [], verdict: "inconclusive"}},
		{call: "factoryrun.compareFixes", args: [["a", "b", "c", "d"], {a: _fail, b: _pass, c: {verdict: "unknown"}}, {a: _pass, b: {verdict: "inconclusive"}, c: _pass}], holds: {incomplete: ["b", "c", "d"], gained: ["a"], lost: [], verdict: "inconclusive"}},
		{call: "factoryrun.compareFixes", args: [["a"], {a: _fail}, {a: _fail}, 1], holds: {verdict: "inconclusive"}},
	]}
	"factory evolution: timing breaks equal nonempty ties only outside noise": {suite: "factory", steps: [
		{call: "factoryrun.compareFixes", args: [_pair, {first: _pass, second: _pass}, {first: _fast, second: _pass}, 45], holds: {savedMs: 45, verdict: "review"}},
		{call: "factoryrun.compareFixes", args: [_pair, {first: _pass, second: _pass}, {first: _fast, second: _pass}, 46], holds: {savedMs: 45, verdict: "inconclusive"}},
		{call: "factoryrun.compareFixes", args: [["a"], {a: _fast}, {a: _pass}, 10], holds: {savedMs: -90, verdict: "keep"}},
		{call: "factoryrun.compareFixes", args: [["a"], {a: _pass}, {a: {verdict: "verified", independent: true}}, 10], holds: {verdict: "inconclusive"}},
	]}
}
