// Which unit chunks a change touches (harness/files/tests/unit/select.js `touched`, `reachOf`, `chunk` and pick.ts's helpers,
// PRONTO-3760): the module selection a modular app's gate runs by. The fixtures are small chunks.json documents written inline.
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
// Two chunks, one of them the app, whose app.reads names a module only the app chunk reads.
_appReads: {
	chunks: {app: ["app"], gold: ["gold"]}
	modules: {app: {needs: [], reads: []}, gold: {needs: [], reads: []}}
	app: {reads: ["online"], shared: []}
}

cases: {
	"a change to the academy alone selects the academy and not the economy": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["modules/academy/lessons.cue"]
			records: _records
		}]},
		{get: "chunks", expect: ["academy"]},
	]}
	"a change to the economy's export selects the economy and every chunk that needs or reads it": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _economyMoved}
			files: ["modules/economy/gold.cue"]
			records: _records
		}]},
		{get: "chunks", expect: ["economy", "gold", "premium"]},
	]}
	"a chunk that needs the economy is not selected by a change to another module's export": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _botsMoved}
			files: ["modules/bots/rules.cue"]
			records: _records
		}]},
		{get: "chunks", expect: ["bots"]},
		{call: "harness.reachOf", args: [_chunks, "gold"], expect: ["economy", "gold", "schema"], why: "gold's reach holds the economy it needs, not the bots"},
	]}
	"a file the app shares selects every chunk": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["tests/unit/probes.js"]
			records: _records
		}]},
		{holds: {all: true, chunks: ["academy", "bots", "economy", "gold", "premium"]}},
	]}
	"a change with no chunks.json at the merge base selects every chunk": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: null
			head: _chunks & {exports: _exports}
			files: ["modules/academy/lessons.cue"]
			records: _records
		}]},
		{holds: {all: true, chunks: ["academy", "bots", "economy", "gold", "premium"]}},
	]}
	"a chunk with a suite that has no record is selected for it": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: []
			records: {for s in ["academy", "economy", "gold", "bots"] {(s): ["read tests/fixtures/\(s).json h"]}, premium: []}
		}]},
		{get: "why", expect: {premium: "suite premium has no record"}},
	]}
	"a changed file a green run read selects the chunk of that run's suite": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["tests/fixtures/bots.json"]
			records: _records
		}]},
		{get: "chunks", expect: ["bots"]},
	]}
	"a dash in UNIT_SUITES runs no suite, where an empty value runs every one": {suite: "harness", steps: [
		{call: "harness.chunk", args: [" - ", "gold", ""], expect: "other", why: "no suites.cue read: the listing is empty"},
		{call: "harness.chunk", args: ["", "gold", "\"gold\""], expect: "all"},
	]}
	"a record's module line names a changed file like a read line does": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["hatch-src/src/chess.js"]
			records: {for k, v in _records if k != "academy" {(k): v}, academy: ["module hatch-src/src/chess.js h"]}
		}]},
		{get: "chunks", expect: ["academy"]},
	]}
	"a module whose reads name another module is selected by a change to that module's export": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _economyMoved}
			files: ["modules/economy/gold.cue"]
			records: _records
		}]},
		{get: "chunks", expect: ["economy", "gold", "premium"]},
	]}
	"the app's reads join the reach of the app chunk only": {suite: "harness", steps: [
		{call: "harness.reachOf", args: [_appReads, "gold"], expect: ["gold", "schema"], why: "gold reaches neither the app nor what the app reads"},
		{call: "harness.reachOf", args: [_appReads, "app"], expect: ["app", "online", "schema"]},
	]}
	"a record read line for a file outside every module selects the chunk of that run's suite": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _base
			head: _base
			files: ["config/rules.json"]
			records: {for k, v in _records if k != "gold" {(k): v}, gold: ["read config/rules.json h"]}
		}]},
		{get: "chunks", expect: ["gold"]},
	]}
}

_base: _chunks & {exports: _exports}
_args: {base: _base, head: _base, records: _records}
_all: ["academy", "bots", "economy", "gold", "premium"]

cases: "a changed case file selects the chunk of every suite it holds, not only one named after a suite": {suite: "harness", steps: [
	{call: "harness.suitesIn", args: ["cases: \"a\": {suite: \"gold\", steps: []}\ncases: \"b\": {suite: \"bots\"}\ncases: \"c\": {suite: \"gold\"}"], expect: ["bots", "gold"]},
	{call: "harness.touched", args: [_args & {files: ["tests/unit/shared_cases.cue"], caseSuites: {"tests/unit/shared_cases.cue": ["bots", "gold"]}}]},
	{get: "chunks", expect: ["bots", "gold"]},
]}
cases: "a changed case file that names no suite selects every chunk": {suite: "harness", steps: [
	{call: "harness.touched", args: [_args & {files: ["tests/unit/computed.cue"], caseSuites: {"tests/unit/computed.cue": []}}]},
	{holds: {all: true, chunks: _all}},
]}
cases: "a green run's directory and tree lines match any changed file under them, its read lines only the file": {suite: "harness", steps: [
	{call: "harness.lineConcerns", args: ["tree tests/fixtures h", "tests/fixtures/a/b.json"], expect: true},
	{call: "harness.lineConcerns", args: ["dir tests/fixtures h", "tests/fixtures/b.json"], expect: true},
	{call: "harness.lineConcerns", args: ["dir tests/fixtures h", "tests/fixtures2/b.json"], expect: false, why: "a prefix on a path boundary, not a string prefix"},
	{call: "harness.lineConcerns", args: ["read tests/fixtures h", "tests/fixtures/b.json"], expect: false},
	{call: "harness.lineConcerns", args: ["read tests/fixtures/b.json h", "tests/fixtures/b.json"], expect: true},
	{call: "harness.touched", args: [{base: _base, head: _base, files: ["tests/fixtures/deep/new.json"], records: {for k, v in _records if k != "bots" {(k): v}, bots: ["tree tests/fixtures/deep h"]}}]},
	{get: "chunks", expect: ["bots"]},
]}
cases: "a push to main, where the merge base is HEAD, and a forced run say all with their reason": {suite: "harness", steps: [
	{call: "harness.baseVerdict", args: [{mb: "abc", head: "abc"}], expect: "push to main"},
	{call: "harness.baseVerdict", args: [{mb: "abc", head: "def"}], expect: null},
	{call: "harness.baseVerdict", args: [{force: true}], expect: "forced"},
	{call: "harness.pickOutput", args: [{head: _chunks}, "forced"]},
	{get: "suites", expect: "all"},
]}
cases: "a generated file of a module selects the module's chunk like its own files": {suite: "harness", steps: [
	{call: "harness.moduleOf", args: ["hatch-src/src/spec/bots.js"], expect: "bots"},
	{call: "harness.moduleOf", args: ["spec/joined/bots.json"], expect: "bots"},
	{call: "harness.moduleOf", args: ["modules/bots/deps/x.json"], expect: "bots"},
	{call: "harness.touched", args: [_args & {files: ["hatch-src/src/spec/bots.js"]}]},
	{get: "chunks", expect: ["bots"]},
]}
cases: "a tool pin above the app or a file under .github/ selects all, any other file outside the app is ignored": {suite: "harness", steps: [
	{call: "harness.outsideVerdict", args: [["mise.lock"], "apps/x/"]},
	{get: "all", expect: "mise.lock is outside the app and changes every chunk"},
	{call: "harness.outsideVerdict", args: [[".github/workflows/ci.yml"], "apps/x/"]},
	{get: "all", expect: ".github/workflows/ci.yml is outside the app and changes every chunk"},
	{call: "harness.outsideVerdict", args: [["apps/y/mise.lock", "docs/a.md", "apps/x/a.js"], "apps/x/"]},
	{holds: {all: null, ignored: 2}},
]}
