package unit

import ev "github.com/bsoneca/pronto-plugins/factory/evolution"

cases: {
	"factory evolution: carry only approved bytes and every trusted gate step into verification": {suite: "factory", steps: [
		{call: "factoryrun.evolutionAdmission", args: ["repair"], expect: {
			commands: ["(cd apps/shipping && ./saytw test)", "(cd apps/shipping && ./saytw integrate)"]
			paths: ["apps/shipping/policy.cue"]
			text: "minimum: 5000"
		}},
	]}
	for change, reason in {
		empty:   "Empty patch", mode:            "Changed file mode", oversized: "Oversized edit"
		add:     "Added entry", delete:          "Deleted entry", protected:     "Protected edit"
		symlink: "Linked or non-file", hardlink: "Linked or non-file"
		missing: "Missing app gate", unchecked:  "private checks", excluded: "missing trusted"
	} {
		"factory evolution: refuse \(change) before verification": {suite: "factory", steps: [
			{call: "factoryrun.evolutionAdmission", args: [change], throws: reason},
		]}
	}
	"factory evolution: trace through intermediate outputs without guessing unknown owners": {suite: "factory", steps: [
		{call: "factoryrun.sources", args: ["out.js", {"out.js": ["emit.js", "data.json"], "data.json": ["policy.cue", "emit.js"]}, ["emit.js", "policy.cue"]], expect: ["emit.js", "policy.cue"]},
		{call: "factoryrun.sources", args: ["out.js", {"out.js": ["emit.js", "unknown"]}, ["emit.js"]], expect: []},
		{call: "factoryrun.sources", args: ["unknown.js", {}, ["behavior.js"]], expect: []},
	]}
	for check in ev.example.checks {
		"factory evolution: both shipping bugs reproduce at \(check.cents) cents": {suite: "factory", steps: [
			{call: "factoryrun.generatedFree", args: [check.cents], expect: check.cents > 5000},
			{call: "factoryrun.handwrittenFree", args: [check.cents], expect: check.cents > 5000},
		]}
	}
	for i, check in ev.example.checks {
		"factory evolution: parent and repair at \(check.cents) cents": {suite: "factory", steps: [
			{call: "factoryrun.trial", args: [ev.example.parent, {}, [check]], holds: {independent: check.cents != 5000}},
			{call: "factoryrun.trial", args: [ev.example.parent, ev.example.repair, [check]], holds: {independent: true}},
			{call: "factoryrun.evolutionTrees", args: [{}, [check]], holds: {remaining: [], report: {independent: check.cents != 5000}}},
			{call: "factoryrun.evolutionTrees", args: [ev.example.repair, [check]], holds: {remaining: [], report: {independent: true}}},
		]}
	}
	for i, patch in [{minimum: 5000, test: ev.example.parent.test}, {minimum: 5000, other: true}] {
		"factory evolution: protected edit \(i) is rejected on disk and in memory": {suite: "factory", steps: [
			{call: "factoryrun.trial", args: [ev.example.parent, patch, ev.example.checks], holds: {verdict: "rejected"}},
			{call: "factoryrun.evolutionTrees", args: [patch, ev.example.checks], holds: {remaining: [], report: {verdict: "rejected"}}},
		]}
	}
	"factory evolution: workers cannot read or write the trial root": {suite: "factory", steps: [
		{call: "factoryrun.evolutionTrees", args: [{}, [ev.example.parent.test], "permissions"], holds: {remaining: [], report: {visible: true, independent: true}}},
	]}
	"factory evolution: a silent worker times out and leaves no tree": {suite: "factory", steps: [
		{call: "factoryrun.evolutionTrees", args: [{}, [], "silent"], expect: {report: {error: "Shipping worker timed out"}, remaining: []}},
	]}
	"factory evolution: disposable replays start fresh and remove their trees": {suite: "factory", steps: [
		{call: "factoryrun.evolutionTrees", args: [], holds: {remaining: [], report: {ok: true, testOnly: {independent: false, verdict: "rejected"}, unavailable: {verdict: "inconclusive"}}}},
	]}
	"factory evolution: the shipped example matches CUE and separates a repair from a test edit": {suite: "factory", steps: [
		{call: "factoryrun.evolutionExample", args: [], expect: ev.example},
		{call: "factoryrun.calibration", args: [], expect: {
			ok: true
			original: {visible: false, independent: false, verdict: "failed"}
			fixed: {visible: true, independent: true, verdict: "verified"}
			testOnly: {visible: true, independent: false, verdict: "rejected"}
			unavailable: {visible: true, independent: null, verdict: "inconclusive"}
		}},
	]}
	"factory evolution: a too-low threshold passes the visible case but fails the adjacent control": {suite: "factory", steps: [
		{call: "factoryrun.trial", args: [ev.example.parent, {minimum: 4999}, ev.example.checks], expect: {visible: true, independent: false, verdict: "failed"}},
		{call: "factoryrun.trial", args: [ev.example.parent, ev.example.repair, []], holds: {verdict: "inconclusive"}},
		{call: "factoryrun.trial", args: [ev.example.parent, {minimum: 5000, test: ev.example.parent.test}, ev.example.checks], holds: {verdict: "rejected"}},
	]}
	"factory evolution: a passing parent cannot calibrate a repair": {suite: "factory", steps: [
		{call: "factoryrun.calibration", args: [{parent: {minimum: 5000, test: ev.example.parent.test}, checks: ev.example.checks, repair: ev.example.repair, bypass: ev.example.bypass}], holds: {ok: false}},
	]}
}
