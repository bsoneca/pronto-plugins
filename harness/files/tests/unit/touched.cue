// Which unit chunks a change touches (tests/unit/select.js `touched` and `reachOf`, PRONTO-3760): the module
// selection a modular app's gate runs by. Like selection.cue's, these cases belong to the `selection` suite and
// are the same in every app; the fixtures are small chunks.json documents written inline.
package unit

// Five chunks: gold needs economy, premium reads it, bots and academy stand apart; every suite of
// every chunk has a green record of files no case below changes.
_chunks: {
	chunks: {academy: ["academy"], economy: ["economy"], gold: ["gold"], premium: ["premium"], bots: ["bots"]}
	modules: {
		academy: {needs: [], reads: []}
		economy: {needs: [], reads: []}
		gold: {needs: ["economy"], reads: []}
		premium: {needs: [], reads: ["economy"]}
		bots: {needs: [], reads: []}
	}
	app: {reads: [], shared: ["tests/unit/probes.js"]}
}
_exports: {academy: "a1", economy: "e1", bots: "b1"}
_economyMoved: {academy: "a1", economy: "e2", bots: "b1"}
_botsMoved: {academy: "a1", economy: "e1", bots: "b2"}
_records: {for s in ["academy", "economy", "gold", "premium", "bots"] {(s): ["read tests/fixtures/\(s).json h"]}}

cases: {
	"a change to the academy alone selects the academy and not the economy": {suite: "selection", steps: [
		{call: "select.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["modules/academy/lessons.cue"]
			records: _records
		}]},
		{get: "chunks", expect: ["academy"]},
	]}
	"a change to the economy's export selects the economy and every chunk that needs or reads it": {suite: "selection", steps: [
		{call: "select.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _economyMoved}
			files: ["modules/economy/gold.cue"]
			records: _records
		}]},
		{get: "chunks", expect: ["economy", "gold", "premium"]},
	]}
	"a chunk that needs the economy is not selected by a change to another module's export": {suite: "selection", steps: [
		{call: "select.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _botsMoved}
			files: ["modules/bots/rules.cue"]
			records: _records
		}]},
		{get: "chunks", expect: ["bots"]},
		{call: "select.reachOf", args: [_chunks, "gold"], expect: ["economy", "gold", "schema"], why: "gold's reach holds the economy it needs, not the bots"},
	]}
	"a file the app shares selects every chunk": {suite: "selection", steps: [
		{call: "select.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["tests/unit/probes.js"]
			records: _records
		}]},
		{holds: {all: true, chunks: ["academy", "bots", "economy", "gold", "premium"]}},
	]}
	"a change with no chunks.json at the merge base selects every chunk": {suite: "selection", steps: [
		{call: "select.touched", args: [{
			base: null
			head: _chunks & {exports: _exports}
			files: ["modules/academy/lessons.cue"]
			records: _records
		}]},
		{holds: {all: true, chunks: ["academy", "bots", "economy", "gold", "premium"]}},
	]}
	"a chunk with a suite that has no record is selected for it": {suite: "selection", steps: [
		{call: "select.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: []
			records: {for s in ["academy", "economy", "gold", "bots"] {(s): ["read tests/fixtures/\(s).json h"]}, premium: []}
		}]},
		{get: "why", expect: {premium: "suite premium has no record"}},
	]}
	"a changed file a green run read selects the chunk of that run's suite": {suite: "selection", steps: [
		{call: "select.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["tests/fixtures/bots.json"]
			records: _records
		}]},
		{get: "chunks", expect: ["bots"]},
	]}
	"a dash in UNIT_SUITES runs no suite, where an empty value runs every one": {suite: "selection", steps: [
		{call: "select.chunk", args: [" - ", "gold", "\"gold\""], expect: "other"},
		{call: "select.chunk", args: ["", "gold", "\"gold\""], expect: "all"},
	]}
}
