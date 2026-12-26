// Which unit chunks a change touches (harness/files/tests/unit/select.js `touched`, `reachOf`, `chunk` and pick.ts's helpers,
// PRONTO-3760): the module selection a modular app's gate runs by. The fixtures are small chunks.json documents written inline.
package unit

import "encoding/json"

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
	"a suite's module line for a changed file under modules/ selects its chunk, though no chunk reaches the module": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _chunks & {exports: _exports}
			head: _chunks & {exports: _exports}
			files: ["modules/ghost/a.js"]
			records: {for k, v in _records if k != "academy" {(k): v}, academy: ["module modules/ghost/a.js h"]}
		}]},
		{get: "chunks", expect: ["academy"], why: "ghost is in no chunk's reach: the record's module line alone selects academy"},
	]}
	"a chunk whose needs or reads name the changed module is selected by a change to that module's export": {suite: "harness", steps: [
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
	"a change to the export of a module only the app reads selects the app chunk, not the other": {suite: "harness", steps: [
		{call: "harness.touched", args: [{
			base: _appReads & {exports: {online: "o1"}}
			head: _appReads & {exports: {online: "o2"}}
			files: []
			records: {app: ["read tests/fixtures/app.json h"], gold: ["read tests/fixtures/gold.json h"]}
		}]},
		{get: "chunks", expect: ["app"], why: "gold does not read online, so the export's change does not reach it: app's own reason is \"the export of online changed\""},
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
cases: "a record line whose path holds a space matches the file it names": {suite: "harness", steps: [
	{call: "harness.lineConcerns", args: ["read tests/my dir/b.json h", "tests/my dir/b.json"], expect: true, why: "the path runs to the last space, the hash is what follows"},
	{call: "harness.lineConcerns", args: ["read tests/my dir/b.json h", "tests/my dir/c.json"], expect: false},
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
cases: "an app file no module owns and no record names selects every chunk": {suite: "harness", steps: [
	{call: "harness.touched", args: [_args & {files: ["node/schema/node.cue"]}]},
	{holds: {all: true, chunks: _all}},
]}
cases: "a README or a scenario file selects nothing by the no-owner rule": {suite: "harness", steps: [
	{call: "harness.touched", args: [_args & {files: ["README.md"]}]},
	{holds: {all: false, chunks: []}},
	{call: "harness.touched", args: [_args & {files: ["tests/scenarios/x.cue"]}]},
	{holds: {all: false, chunks: []}},
]}
cases: "an outside file a suite's read record names selects that suite's chunk": {suite: "harness", steps: [
	{call: "harness.touched", args: [{
		base: _base
		head: _base
		files: ["../studio/x.ts"]
		outside: ["../studio/x.ts"]
		records: {for k, v in _records if k != "bots" {(k): v}, bots: ["read ../studio/x.ts h"]}
	}]},
	{get: "chunks", expect: ["bots"]},
]}
cases: "an outside file no record names selects nothing": {suite: "harness", steps: [
	{call: "harness.touched", args: [_args & {files: ["../studio/x.ts"], outside: ["../studio/x.ts"]}]},
	{holds: {all: false, chunks: []}},
]}

// The image guard of tests/lint.ts on a stand-in app that ships tests/unit/select.js (PRONTO-3839): select.js is
// the host tier's, the record paths it names are of a checkout, not files a driver opens in an image.
_selectApp: {
	"bayt.json":               json.Marshal({name: "x"})
	".bayt/bayt.select.json":  json.Marshal({name: "select", compose: {command: ["deno", "run", "tests/unit.ts"]}})
	".bayt/Dockerfile.select": "FROM scratch AS select\nCOPY tests tests\n"
	"tests/unit.ts":           "import { lineConcerns } from \"./unit/select.js\";\nexport const f = lineConcerns;\n"
	"tests/unit/select.js":    "export const chunksFile = \"modules/chunks.json\";\n"
	"modules/chunks.json":     "{}\n"
}
cases: "a check that ships tests/unit/select.js reports no image problem, though select.js names a file the image does not hold": {suite: "harness", steps: [
	{call: "harness.lintIn", args: ["image", _selectApp], expect: {code: 0, out: "lint image: ok", err: ""}, why: "select.js is the host tier's: what it names is not read in an image"},
]}
// The same for tests/scenarios/select.ts (PRONTO-4449): it reads the stack's process file on the host, which no image holds.
_scenSelectApp: {
	"bayt.json":                  json.Marshal({name: "x"})
	".bayt/bayt.scn.json":        json.Marshal({name: "scn", compose: {command: ["deno", "run", "tests/scenarios.ts"]}})
	".bayt/Dockerfile.scn":       "FROM scratch AS scn\nCOPY tests tests\n"
	".bayt/process-compose.yaml": "processes: {}\n"
	"tests/scenarios.ts":         "import { select } from \"./scenarios/select.ts\";\nexport const f = select;\n"
	"tests/scenarios/select.ts":  "export const select = () => Deno.readTextFileSync(\".bayt/process-compose.yaml\");\n"
}
cases: "a check that ships tests/scenarios/select.ts reports no image problem, though select.ts names the stack's process file, which the image does not hold": {suite: "harness", steps: [
	{call: "harness.lintIn", args: ["image", _scenSelectApp], expect: {code: 0, out: "lint image: ok", err: ""}, why: "select.ts is the host tier's: what it names is not read in an image"},
]}
// A host-tier file's imports are still required (PRONTO-4449 review): tests/scenarios.ts imports select.ts, which imports ../impact.js.
_scenImportApp: {
	"bayt.json":                  json.Marshal({name: "x"})
	".bayt/bayt.scn.json":        json.Marshal({name: "scn", compose: {command: ["deno", "run", "tests/scenarios.ts"]}})
	".bayt/Dockerfile.scn":       "FROM scratch AS scn\nCOPY tests/scenarios.ts tests/scenarios.ts\nCOPY tests/scenarios tests/scenarios\n"
	".bayt/process-compose.yaml": "processes: {}\n"
	"tests/scenarios.ts":         "import { select } from \"./scenarios/select.ts\";\nexport const f = select;\n"
	"tests/scenarios/select.ts":  "import { x } from \"../impact.js\";\nexport const select = () => x + Deno.readTextFileSync(\".bayt/process-compose.yaml\");\n"
	"tests/impact.js":            "export const x = 1;\n"
}
cases: "a check whose host-tier select.ts imports a file the image lacks still reports it, and not what select.ts names": {suite: "harness", steps: [
	{call: "harness.lintIn", args: ["image", _scenImportApp], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  scn: tests/impact.js is read by tests/scenarios/select.ts (run from tests/scenarios.ts) but is not in the image"}, why: "the runner would crash at import without impact.js"},
]}
cases: "a file only a tree of the whole app or a dir line names is ownerless, so it selects every chunk": {suite: "harness", steps: [
	{call: "harness.touched", args: [{
		base: _base
		head: _base
		files: ["shell/x.js"]
		records: {for k, v in _records if k != "bots" {(k): v}, bots: ["tree . h", "dir shell h"]}
	}]},
	{holds: {all: true, chunks: _all}},
]}
cases: "namesFile names a file only by a read line, a module line, or a tree line that holds it": {suite: "harness", steps: [
	{call: "harness.namesFile", args: ["tree . h", "shell/x.js"], expect: false},
	{call: "harness.namesFile", args: ["tree shell h", "shell/x.js"], expect: true},
	{call: "harness.namesFile", args: ["dir shell h", "shell/x.js"], expect: false},
	{call: "harness.namesFile", args: ["read a.js h", "a.js"], expect: true},
]}
cases: "a record of the app never matches a path outside it by prefix, while a record of the outside directory does": {suite: "harness", steps: [
	{call: "harness.lineConcerns", args: ["tree . h", "../../docs/x.md"], expect: false},
	{call: "harness.lineConcerns", args: ["tree ../studio h", "../studio/x.ts"], expect: true},
]}
cases: "a scenario .ts that no record names is an input; a scenario .cue is data": {suite: "harness", steps: [
	{call: "harness.touched", args: [_args & {files: ["tests/scenarios/app.ts"]}]},
	{holds: {all: true, chunks: _all}},
	{call: "harness.touched", args: [_args & {files: ["tests/scenarios/x.cue"]}]},
	{holds: {all: false, chunks: []}},
]}
cases: "outsidePaths lists the changed paths outside the app as the app's records name them": {suite: "harness", steps: [
	{call: "harness.outsidePaths", args: [["apps/x/a", "studio/y.ts"], "apps/x/"], expect: ["../../studio/y.ts"]},
	{call: "harness.outsidePaths", args: [["apps/x/a", "studio/y.ts"], ""], expect: []},
]}
cases: "the bundle's hash, pronto's facts and an image's Dockerfile select no chunk (PRONTO-4419)": {suite: "harness", steps: [
	{call: "harness.touched", args: [_args & {files: ["hatch-src/.bundle-sha", ".pronto/facts/artifact.jsonl", ".bayt/Dockerfile.ci"]}]},
	{holds: {all: false, chunks: []}, why: "no whole run reads them: the bundle's sources are the inputs, the facts a log, and units run on the host"},
	{call: "harness.touched", args: [_args & {files: [".bayt/Taskfile.yml"]}]},
	{holds: {all: true, chunks: _all}, why: "the rest of .bayt/ still selects every chunk"},
	{call: "harness.touched", args: [_args & {files: ["flags/flags.json"]}]},
	{holds: {all: true, chunks: _all}, why: "an app file nothing owns or names still selects every chunk"},
]}
cases: "a Dockerfile a suite's green run read selects that suite's chunk (PRONTO-4419)": {suite: "harness", steps: [
	{call: "harness.touched", args: [{base: _base, head: _base, files: [".bayt/Dockerfile.served-source"], records: {for k, v in _records if k != "bots" {(k): v}, bots: ["read tests/fixtures/bots.json h", "read .bayt/Dockerfile.served-source h"]}}]},
	{holds: {all: false, chunks: ["bots"]}, why: "a probe reading a served Dockerfile records the read, and the read rule selects its chunk"},
]}
cases: "a chunks.json whose exports alone changed selects the chunks the moved export reaches, not every chunk (PRONTO-4419)": {suite: "harness", steps: [
	{call: "harness.touched", args: [{base: _base, head: _chunks & {exports: _economyMoved}, files: ["modules/chunks.json"], records: _records}]},
	{holds: {all: false, chunks: ["economy", "gold", "premium"]}, why: "the export rule judged chunks.json; the ownerless rule must not take it again"},
]}
cases: "a module-shaped file of a name that is no module, which no record names, selects every chunk": {suite: "harness", steps: [
	{call: "harness.touched", args: [_args & {files: ["hatch-src/src/spec/ghost.js"]}]},
	{holds: {all: true, chunks: _all}},
]}
cases: "a tree's hash skips pronto's development output by its path from the app, and nothing else named so": {suite: "harness", steps: [
	{call: "harness.treeSkips", args: ["development", ".pronto/development"], expect: true, why: "mecha-coverage.json there changes on every test run"},
	{call: "harness.treeSkips", args: ["other.json", ".pronto/other.json"], expect: false, why: "the rest of .pronto still counts"},
	{call: "harness.treeSkips", args: ["development", "development"], expect: false, why: "a folder named development elsewhere is an input"},
	{call: "harness.treeSkips", args: ["development", "apps/x/.pronto/development"], expect: false},
	{call: "harness.treeSkips", args: ["node_modules", "node_modules"], expect: true},
]}

// The key of the cases' cached export (select.js casesKey, PRONTO-3884).
_entries: [["spec/a.cue", "h1"], ["tests/unit/x.cue", "h2"], ["hatch-src/y.json", "h3"]]
_extra: {files: ["tests/unit/x.cue"], cue: "c1", env: [], unit: "u1", select: "s1"}
cases: "the cases' key changes when one file's sha changes": {suite: "harness", steps: [
	{call: "harness.casesKeyOf", args: [_entries, _extra]},
	{keep: "k"},
	{call: "harness.casesKeyOf", args: [[["spec/a.cue", "h1"], ["tests/unit/x.cue", "h2"], ["hatch-src/y.json", "CHANGED"]], _extra]},
	{call: "harness.differs", args: ["$k", "$"], expect: true},
]}
cases: "the cases' key changes with the case list, the cue, the runner and a file added": {suite: "harness", steps: [
	{call: "harness.casesKeyOf", args: [_entries, _extra]},
	{keep: "k"},
	{call: "harness.casesKeyOf", args: [_entries, {files: ["tests/unit/x.cue", "tests/unit/z.cue"], cue: "c1", env: [], unit: "u1", select: "s1"}]},
	{call: "harness.differs", args: ["$k", "$"], expect: true, why: "another case list"},
	{call: "harness.casesKeyOf", args: [_entries, {files: ["tests/unit/x.cue"], cue: "c2", env: [], unit: "u1", select: "s1"}]},
	{call: "harness.differs", args: ["$k", "$"], expect: true, why: "another cue binary (its contents, not its name)"},
	{call: "harness.casesKeyOf", args: [_entries, {files: ["tests/unit/x.cue"], cue: "c1", env: [], unit: "u1", select: "s2"}]},
	{call: "harness.differs", args: ["$k", "$"], expect: true, why: "another runner"},
	{call: "harness.casesKeyOf", args: [[for e in _entries {e}, ["new.json", "h4"]], _extra]},
	{call: "harness.differs", args: ["$k", "$"], expect: true, why: "a file added"},
]}
cases: "the cases' key changes with a CUE_* variable, and is none without a cue binary": {suite: "harness", steps: [
	{call: "harness.casesKeyOf", args: [_entries, _extra]},
	{keep: "k"},
	{call: "harness.casesKeyOf", args: [_entries, {files: ["tests/unit/x.cue"], cue: "c1", env: ["CUE_EXPERIMENT=embed"], unit: "u1", select: "s1"}]},
	{call: "harness.differs", args: ["$k", "$"], expect: true, why: "CUE_EXPERIMENT added"},
	{call: "harness.casesKeyOf", args: [_entries, {files: ["tests/unit/x.cue"], cue: null, env: [], unit: "u1", select: "s1"}], expect: null, why: "an unresolvable cue: never a key"},
]}
cases: "the CUE_* pairs come sorted, without CUE and CUE_BUDGET_REAL": {suite: "harness", steps: [
	{call: "harness.cueEnvOf", args: [{CUE: "/bin/cue", CUE_BUDGET_REAL: "/real/cue", CUE_Z: "1", CUE_EXPERIMENT: "embed", CUEX: "no", PATH: "/bin", HOME: "/h"}], expect: ["CUE_EXPERIMENT=embed", "CUE_Z=1"]},
	{call: "harness.cueEnvOf", args: [{PATH: "/bin"}], expect: []},
]}
cases: "the cases' key is the same for the same inputs in another order": {suite: "harness", steps: [
	{call: "harness.casesKeyOf", args: [_entries, _extra]},
	{keep: "k"},
	{call: "harness.casesKeyOf", args: [[_entries[2], _entries[0], _entries[1]], _extra]},
	{call: "harness.differs", args: ["$k", "$"], expect: false},
]}

// A suite that is cached exits 0 (PRONTO-3884: its exit from the module's top level, before any await, failed deno test), and ends by
// itself, so deno reports the line it printed (PRONTO-4372: an exit right after the write lost it).
cases: "a suite run twice on one tree is green, then cached, and both runs exit 0": {suite: "harness", steps: [
	{call: "harness.cachedRunExits", expect: {first: {code: 0, cached: false, told: false}, second: {code: 0, cached: true, told: true}}},
]}

// A forced run (--all, UNIT_ALL=1) never reads the shared case cache, so a poisoned one cannot stand in for its cases (PRONTO-3884).
cases: "a forced run ignores a poisoned case cache and runs the cases": {suite: "harness", steps: [
	{call: "harness.forcedRunIgnoresPoisonedCache", expect: {exit: 0, ranCases: true, unchanged: true}},
]}

cases: "only the newest 16 case exports stay, leaving other files and links alone": {suite: "harness", steps: [
	{call: "harness.caseCachePruning", expect: {exit: 0, notes: "notes", link: true, count: 18, oldestGone: true}},
]}

cases: "a linked case cache stays unused": {suite: "harness", steps: [
	{call: "harness.linkedCaseCache", expect: {exit: 0, entries: 0}},
]}
