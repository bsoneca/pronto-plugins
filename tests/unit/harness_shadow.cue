package unit

_sample: {executes: {suite: "sample", steps: [{call: "sample.check", expect: true}]}}

_early: {run: 2, attempt: 5, hash: "first"}
_later: {run: 3, attempt: 1, blocked: false}
_retry: {run: 3, attempt: 2, hash: "retry"}
_blocked: {run: 1, attempt: 1, blocked: true}
_completeVerdict: {at: 10, hash: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef", names: {read: [], dir: [], stat: [], tree: [], env: []}}
_partialVerdict: {at: 10, hash: _completeVerdict.hash, names: {read: [], dir: [], stat: [], tree: []}}

_checkFiles: ["node/engine/source", ".github/workflows/ci.yml", ".github/actions/install-sayt/action.yml", "mise.lock", "harness/files/tests/unit.ts"]
_inventory: "node/engine/release_groups.cue"
_releaseEntry: "node/engine/release_test.nu"
_leafA: "node/engine/tests/release/a.nu"
_leafB: "node/engine/tests/release/b.nu"
_cross: "node/engine/tests/release/cross.nu"
_fixture: "node/engine/fixtures/game/code.cue"
_commonInputs: [_inventory, _releaseEntry, "node/engine/other"]
_engineFiles: [for f in _commonInputs {f}, _fixture, _leafA, _leafB, _cross, "mise.lock", ".github/other", "errors/test.nu", "unknown/file"]
_plan: [for g in [{name: "a", paths: [_leafA]}, {name: "b", paths: [_leafB, _fixture]}, {name: "cross", paths: [_cross, _leafA, _leafB, _fixture]}] {
	name: g.name, paths: [for f in _commonInputs {f}, for f in g.paths {f}]
}]
_groups: ["--group a", "--group b", "--group cross"]
_warm: {reuse: true, plan: _plan, pr: true}
_flags: "tests/unit/devflow_flags.cue"
_plugin: ["devflow/flags.ts", "tests/unit/devflow_flags.js"]
_shared: ["tests/unit/schema.cue", "tests/unit.ts", "tests/unit/select.js", "tests/unit/registry.js", "tests/unit/devflow_new.cue"]
_mandatory: [{off: true}, {force: true}, {scenarios: true}, {rehearsal: true}, {runtime: "new"}, {noInputs: true}, {change: ".github/other"}, {change: "unknown/file"}, {change: "node/engine/other"}, {change: _inventory}, {change: "mise.lock"}]
_driverFiles: [
	"harness/files/tests/scenarios.ts", "docs/selection.md", "tests/unit/harness.js", "tests/unit/impact.cue", "release-cron/typecheck_test.sh",
	"machine/tests/slot_ports_test.ts", "README.md", "bin/pronto-factory", "tests/unit/machine.cue", "tests/unit/machine.js",
	"tests/unit/factory.js", "tests/unit/factory_controller.cue", "tests/unit/factory_controller.js",
	"tests/unit/factory_meter.js", "tests/unit/factory_meter_service.cue",
	"tests/unit/harness.cue", "tests/unit/harness_rehearsal.cue", "tests/unit/harness_select.cue", "tests/unit/harness_shadow.cue",
]
_siblings: ["bin/pronto-other", "tests/unit/machine_new.cue", "tests/unit/factory_new.cue", "tests/unit/harness_new.cue", "common/README.md"]
_oddPath: "other/line\n::warning::##[error]"
_independentDiffs: [
	["README.md", "bin/pronto-factory", "bin/pronto-evolution", "docs/pronto-evolution.md", "factory/README.md", "evolution/run.nu", "tests/unit/evolution_disk.js", "tests/unit/factory.js", "tests/unit/factory_comparison.cue", "tests/unit/factory_evolution.cue"],
	["docs/queue-and-ci.md", "harness/files/tests/slot.ts", "machine/README.md", "machine/watchdog.sh", "tests/unit/machine.cue", "tests/unit/machine.js"],
	["harness/README.md", "harness/files/tests/lint.ts", "tests/unit/harness.cue", "tests/unit/harness.js"],
	[
		"tests/unit/android.cue", "tests/unit/android.js", "tests/unit/native.cue", "tests/unit/native.js", "tests/unit/daprheal.cue", "tests/unit/daprheal.js",
		"react-native/card.js", "react-native/test/gallery/shell/screens/gallery.css",
	],
]
// Next to the independent files, never in them: a sibling of a listed file, a prefix of a listed tree, and the files of node/ that groups do not read but nobody can list: node/proof would arm its parent folder node, which the groups read.
_neighbours: ["tests/unit/android_new.cue", "tests/unit/native_new.js", "tests/unit/daprheal_new.cue", "tests/unit/dapr.js", "react-native-new/card.js", "node/proofs/run.sh", "node/proof/registry-collection/proof.ts", "node/host/dapr-heal.sh", "node/README.md"]
// The selection and the workflow that calls it are inputs of every group, listed by no group and not independent.
_selection: [".github/scripts/check-shadow.cue", ".github/scripts/check-shadow.js", ".github/workflows/ci.yml"]
cases: {
	for action, probe in {
		reading: {readFile: "bin/pronto-factory", path: "bin/pronto-factory"}
		listing: {listDir: "bin", path: "bin"}
		deleting: {deleteFile: "bin/pronto-factory", path: "bin/pronto-factory"}
	} {
		"release read trap fails a green command \(action) \(probe.path) and resets for the next group": {suite: "harness", steps: [
			{call: "harness.checkRuns", args: ["engine:release", [for f in _engineFiles {f}, "bin/pronto-factory", "bin/shared"], [
				{reuse: true, plan: _plan, readFile: _leafA, summary: "actual=pass result=publish"},
				_warm & {summary: "Read trap: active on 4 paths\n- group:a: prediction=hit actual=skipped"},
				probe & {reuse: true, plan: _plan, summary: "group:a: read independent inputs: \"\(probe.path)\""}, _warm,
			]], expect: [[_groups, [], 0], [[], ["a", "b", "cross"], 0], [_groups, [], 1], [["--group a"], ["b", "cross"], 0]]},
		]}
	}
	"a failed main hit with a dead trap quarantines only the failing group": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _engineFiles, [
			{reuse: true, plan: _plan},
			{reuse: true, plan: _plan, deadTrap: true, failGroup: "b"},
			_warm & {summary: "group:b: shadow prediction=quarantined"},
		]], expect: [[_groups, [], 0], [_groups, [], 7], [["--group b"], ["a", "cross"], 0]]},
	]}
	"release read trap unavailable runs everything without publishing or reusing": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _engineFiles, [
			{reuse: true, plan: _plan, deadTrap: true, summary: "read trap unavailable"}, _warm,
			{reuse: true, plan: _plan}, _warm & {deadTrap: true}, _warm,
		]], expect: [[_groups, [], 0], [_groups, [], 0], [_groups, [], 0], [_groups, [], 0], [[], ["a", "b", "cross"], 0]]},
	]}
	"factory, machine and harness diffs reuse every group while shared engine edits run all": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", [for f in _engineFiles {f}, for paths in _independentDiffs for f in paths {f}], [
			{reuse: true, plan: _plan}, for paths in _independentDiffs {_warm & {also: paths}},
			_warm & {also: [_releaseEntry, _inventory], summary: "Release input \"\(_inventory)\": read by all groups\n- Release input \"\(_releaseEntry)\": read by all groups"},
			_warm & {change: "unknown/file", summary: "full run: no group reads these paths and they are not listed as independent: \"unknown/file\""},
		]], expect: [[_groups, [], 0], for _ in _independentDiffs {[[], ["a", "b", "cross"], 0]}, [_groups, [], 0], [_groups, [], 0]]},
	]}
	"files beside the independent ones, and the selection itself, still run every group": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", [for f in _engineFiles {f}, for f in _neighbours {f}, for f in _selection {f}, "tests/unit/native.js"], [
			{reuse: true, plan: _plan},
			_warm & {change: "tests/unit/native.js"},
			for f in _neighbours {_warm & {change: f, summary: "no group reads these paths and they are not listed as independent: \"\(f)\""}},
			for f in _selection {_warm & {change: f, summary: "no group reads these paths and they are not listed as independent: \"\(f)\""}},
		]], expect: [[_groups, [], 0], [[], ["a", "b", "cross"], 0], for _ in _neighbours {[_groups, [], 0]}, for _ in _selection {[_groups, [], 0]}]},
	]}
	"a deleted or renamed file is judged by both its old and new path, and a list that cannot be read runs every group": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", [for f in _engineFiles {f}, "evolution/run.nu", "tests/unit/native.js", "tests/unit/daprheal.js"], [
			{reuse: true, plan: _plan},
			_warm & {moves: [["tests/unit/native.js", null]]},
			_warm & {moves: [["tests/unit/daprheal.js", "evolution/daprheal.js"]]},
			_warm & {moves: [["unknown/file", null]], summary: "no group reads these paths and they are not listed as independent: \"unknown/file\""},
			_warm & {moves: [["unknown/file", "evolution/moved.nu"]], summary: "\"unknown/file\""},
			_warm & {moves: [["evolution/run.nu", "tests/unit/native_moved.js"]], summary: "\"tests/unit/native_moved.js\""},
			_warm & {badBase: true, summary: "Release groups: full run: git diff failed"},
		]], expect: [
			[_groups, [], 0], [[], ["a", "b", "cross"], 0], [[], ["a", "b", "cross"], 0],
			for _ in [1, 2, 3, 4] {[_groups, [], 0]},
		]},
	]}
	"release decisions name shared inputs and quote unlisted paths without admitting future siblings": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", [for f in _engineFiles {f}, for f in _siblings {f}, _oddPath, for f in _shared {f}], [
			{reuse: true, plan: _plan, summary: "not a pull request"},
			for f in _siblings {_warm & {change: f, summary: "not listed as independent: \"\(f)\""}},
			_warm & {also: [_siblings[0], _siblings[1]], summary: "\"bin/pronto-other\", \"tests/unit/machine_new.cue\""},
			_warm & {change: _oddPath, summary: #""other/line\n::warning::\u0023\u0023[error]""#},
			_warm & {also: [for f in _siblings {f}, for f in _shared {f}, _oddPath], summary: "and 1 more"},
			_warm & {change: _inventory, summary: "Release input \"\(_inventory)\": read by all groups"},
		]], expect: [for _ in ["seed", for f in _siblings {f}, "both", "quoted", "capped", "shared"] {[_groups, [], 0]}]},
	]}
	"only fixture readers rerun and independent edits can advance the base": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", [for f in _engineFiles {f}, for f in _driverFiles {f}], [
			{reuse: true, plan: _plan}, _warm & {also: _driverFiles},
			_warm & {change: _fixture, also: _driverFiles, outcome: "fail", summary: "Release input \"\(_fixture)\": read by b, cross"},
			_warm & {baseChange: _driverFiles[0]}, _warm,
		]], expect: [
			[_groups, [], 0], [[], ["a", "b", "cross"], 0],
			[["--group b", "--group cross"], ["a"], 7],
			[[], ["a", "b", "cross"], 0], [[], ["a", "b", "cross"], 0],
		]},
	]}
	"groups need a verified baseline and a failed main hit overrides its last successful pass": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _engineFiles, [
			{reuse: true, plan: _plan}, _warm & {unverified: true, summary: "no verified baseline"}, _warm & {empty: true},
			{reuse: true, plan: _plan, baseChange: "errors/test.nu", failGroup: "b", summary: "prediction=hit actual=fail result=quarantine"},
			_warm & {baseChange: "errors/test.nu", summary: "group:b: shadow prediction=quarantined"},
		]], expect: [
			[_groups, [], 0], [_groups, [], 0], [_groups, [], 0], [_groups, [], 7],
			[["--group b"], ["a", "cross"], 0],
		]},
	]}
	"only named devflow leaves are independent, even when main moved since publication": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", [for f in _engineFiles {f}, _flags, for f in _plugin {f}, for f in _shared {f}], [
			_warm & {change: _flags, summary: "reason=cold"}, {reuse: true, plan: _plan, noInputs: true},
			_warm & {change: _flags, summary: "reason=cold"}, {reuse: true, plan: _plan},
			_warm & {change: _flags}, _warm & {change: _flags, also: _plugin},
			_warm & {change: "tests/unit/devflow_new.cue", omit: "tests/unit/devflow_new.cue", summary: "full run"},
			for f in _shared {_warm & {change: _flags, also: [f], summary: "full run"}},
			for f in _shared {_warm & {change: _flags, baseChange: f, summary: "reason=invalidated"}},
			_warm & {change: _flags, baseChange: _leafA, outcome: "fail"},
		]], expect: [
			[_groups, [], 0], [_groups, [], 0], [_groups, [], 0], [_groups, [], 0],
			[[], ["a", "b", "cross"], 0], [[], ["a", "b", "cross"], 0], [_groups, [], 0],
			for _ in _shared {[_groups, [], 0]}, for _ in _shared {[_groups, [], 0]},
			[["--group a", "--group cross"], ["b"], 7],
		]},
	]}
	"only PR groups green on these inputs skip, and a failed reader still fails CI": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _engineFiles, [
			_warm, {reuse: true, plan: _plan}, _warm & {change: "errors/test.nu"},
			_warm & {change: _leafA, outcome: "fail"},
			for run in _mandatory {_warm & run},
			_warm & {planExit: 1}, {reuse: true, pr: true, plan: [_plan[0]]},
			{reuse: true, plan: _plan},
		]], expect: [
			[_groups, [], 0], [_groups, [], 0], [[], ["a", "b", "cross"], 0],
			[["--group a", "--group cross"], ["b"], 7],
			for _ in _mandatory {[_groups, [], 0]},
			[[""], [], 0], [[""], [], 0], [_groups, [], 0],
		]},
	]}
	"release groups always share the entrypoint, inventory, unowned files and pins": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _engineFiles, [
			{plan: _plan}, {plan: _plan, pr: true, change: _leafA},
			{plan: _plan, pr: true, change: _releaseEntry}, {plan: _plan, pr: true, change: _inventory},
			{plan: _plan, pr: true, change: "node/engine/other"}, {plan: _plan, pr: true, change: "mise.lock"},
			{plan: _plan, pr: true, outcome: "fail"},
		]], expect: [
			[_groups, ["miss", "miss", "miss"], 0], [_groups, ["miss", "hit", "miss"], 0],
			[_groups, ["miss", "miss", "miss"], 0], [_groups, ["miss", "miss", "miss"], 0],
			[_groups, ["miss", "miss", "miss"], 0], [_groups, ["miss", "miss", "miss"], 0],
			[_groups, ["hit", "hit", "hit"], 7],
		]},
	]}
	"without inventory the planner never runs; empty, incomplete or unsafe plans explain the full run": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _engineFiles, [
			{plan: _plan, omit: _inventory, fallback: "no inventory"},
			{plan: _plan, external: _leafA, fallback: "path outside the repository"},
			{plan: [{name: "empty", paths: []}], fallback: "missing group inputs"},
			{plan: [for g in _plan {name: g.name, paths: [for f in g.paths if f != _fixture {f}]}], fallback: "incomplete engine inputs"},
			// The engine refuses incomplete case coverage even if stdout looks like a plan.
			{plan: [_plan[0]], planExit: 1, fallback: "planner exited 1"},
			{invalid: true, fallback: "invalid JSON"},
			{plan: [{name: "unsafe", paths: ["../outside"]}], fallback: "path outside the engine inventory", outcome: "fail"},
		]], expect: [
			[false, true, true, 0], [true, true, true, 0], [true, true, true, 0],
			[true, true, true, 0],
			[true, true, true, 0], [true, true, true, 0], [true, true, true, 7],
		]},
	]}
	"machine rechecks a changed board schema or runner image": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["machine", ["machine/cue", "devflow/schema.cue"], [
			{}, {pr: true}, {pr: true, change: "devflow/schema.cue"}, {pr: true, os: "other"}, {pr: true, image: "two"},
		]], expect: [["miss", "publish", 0], ["hit", "verified", 0], ["miss", "readonly", 0], ["miss", "readonly", 0], ["miss", "readonly", 0]]},
	]}
	"a declared verdict crosses checkouts but no input class can change on a hit": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _checkFiles, [
			{pr: true}, {}, {pr: true}, {force: true},
			for f in _checkFiles {{pr: true, change: f}},
			{pr: true, node: "two"}, {pr: true, outcome: "fail"}, {},
		]], expect: [
			["miss", "readonly", 0], ["miss", "publish", 0], ["hit", "verified", 0], ["hit", "publish", 0],
			for _ in _checkFiles {["miss", "readonly", 0]},
			["miss", "readonly", 0], ["hit", "disagree", 7], ["hit", "publish", 0],
		]},
	]}
	"a mandatory check discards a drifting green and quarantines a failing hit": {suite: "harness", steps: [
		{call: "harness.checkRuns", args: ["engine:release", _checkFiles, [
			{}, {outcome: "drift"}, {}, {outcome: "fail"}, {},
		]], expect: [["miss", "publish", 0], ["hit", "discard", 0], ["miss", "publish", 0], ["hit", "quarantine", 7], ["quarantined", "quarantined", 0]]},
	]}
	"publishers merge out of order without reviving a discarded or quarantined green": {suite: "harness", steps: [
		{call: "harness.shadowMerge", args: [null, _early], expect: _early},
		{call: "harness.shadowMerge", args: [_early, _later], expect: _later},
		{call: "harness.shadowMerge", args: [_later, _early], expect: _later},
		{call: "harness.shadowMerge", args: [_later, _retry], expect: _retry},
		{call: "harness.shadowMerge", args: [_retry, _later], expect: _retry},
		{call: "harness.shadowMerge", args: [_blocked, _retry], expect: _blocked},
		{call: "harness.shadowMerge", args: [_retry, _blocked], expect: _blocked},
	]}
	"only fresh final verdicts go to the publisher": {suite: "harness", steps: [
		{call: "harness.shadowVerdict", args: [_completeVerdict], expect: _completeVerdict},
		{call: "harness.shadowVerdict", args: [_partialVerdict], expect: null},
		{call: "harness.shadowVerdict", args: [_blocked & {at: 10}], expect: null},
		{call: "harness.shadowVerdict", args: [{token: "lease", until: 12}], expect: null},
		{call: "harness.shadowVerdict", args: [{at: 10, hash: "invalid"}], expect: null},
		{call: "harness.shadowVerdict", args: [{at: 10, blocked: true, extra: "private"}], expect: {at: 10, blocked: true}},
	]}
	"only a PR matching both the successful main artifact and the live cache skips": {suite: "harness", steps: [
		{call: "harness.shadowRuns", args: [[
			{copy: "a", event: "push", all: true, publish: "green"},
			for change in [{}, {all: true}, {release: true}, {event: "push"}, {lock: "changed"}, {input: "changed"}] {
				{copy: "b", reader: true, baseline: "green", change}
			},
			{copy: "b", reader: true, baseline: "missing"},
			{copy: "b", reader: true, baseline: "green", input: ""},
		], _sample, false], expect: {results: [
			["miss", "pass", "publish", 0, true], ["hit", "skipped", "cached", 0, false],
			for _ in [1, 2, 3] {["hit", "pass", "verified", 0, true]},
			["miss", "pass", "readonly", 0, true], ["miss", "pass", "readonly", 0, true],
			["hit", "pass", "verified", 0, true], ["miss", "fail", "readonly", 1, true],
		], leaked: false}},
	]}
	"a run skipped on a hit ends by itself, so deno reports its line instead of losing it to an exit (PRONTO-4372)": {suite: "harness", steps: [
		{call: "harness.skipEnds", args: [_sample], expect: [for _ in [1, 2, 3, 4, 5, 6] {[true, true]}]},
	]}
	"a Node filesystem read escapes the Deno trace, so a matching PR still catches the failure": {suite: "harness", steps: [
		{call: "harness.shadowRuns", args: [[
			{copy: "a", event: "push", all: true, publish: "green"},
			{copy: "b", reader: true, baseline: "green", fail: true},
			{copy: "b", fail: true}, {copy: "a", reader: true, baseline: "green"},
		], _sample], expect: {results: [
			["miss", "pass", "publish", 0, true], ["hit", "fail", "disagree", 1, true],
			["hit", "fail", "quarantine", 1, true], ["quarantined", "pass", "quarantined", 0, true],
		], leaked: false}},
	]}
	"node:fs fetched at run time keeps main from publishing, so the PR runs and fails": {suite: "harness", steps: [
		{call: "harness.shadowRuns", args: [[
			{copy: "a", event: "push", all: true, publish: "green"},
			{copy: "b", reader: true, baseline: "green", fail: true},
		], _sample, "builtin"], expect: {results: [
			["miss", "pass", "discard", 0, true], ["miss", "fail", "readonly", 1, true],
		], leaked: false}},
	]}
	"a Worker's reads are unseen, so main publishes nothing and the PR runs and fails": {suite: "harness", steps: [
		{call: "harness.shadowRuns", args: [[
			{copy: "a", event: "push", all: true, publish: "green"},
			{copy: "b", reader: true, baseline: "green", fail: true},
		], _sample, "worker"], expect: {results: [
			["miss", "pass", "discard", 0, true], ["miss", "fail", "readonly", 1, true],
		], leaked: false}},
	]}
	"a hit executes in a fresh checkout, under UNIT_ALL and over a warm local green": {suite: "harness", steps: [
		{call: "harness.shadowRuns", args: [[
			{copy: "a"}, {copy: "b", reader: true, all: true}, {copy: "b"},
			{copy: "b", reader: true, scope: "other"}, {copy: "b", reader: true, lock: "new"},
			{copy: "b", reader: true, zone: "Asia/Tokyo"}, {copy: "b", reader: true, input: "change"},
			{copy: "b", fail: true, all: true}, {copy: "a"},
		], _sample], expect: {results: [
			["miss", "pass", "publish", 0, true], ["hit", "pass", "verified", 0, true], ["hit", "pass", "publish", 0, true],
			["miss", "pass", "readonly", 0, true], ["miss", "pass", "readonly", 0, true],
			["miss", "pass", "readonly", 0, true], ["miss", "pass", "readonly", 0, true],
			["hit", "fail", "quarantine", 1, true], ["quarantined", "pass", "quarantined", 0, true],
		], leaked: false}},
	]}
	"a contending writer cannot claim or finish another owner's lease, even after takeover": {suite: "harness", steps: [
		{call: "harness.shadowClaims", args: [[
			{owner: "a"}, {owner: "b"}, {owner: "b", expire: true}, {owner: "a", green: true},
			{owner: "b", green: true}, {owner: "c"}, {owner: "c", expire: true, green: true}, {owner: "d"},
		]], expect: ["miss", "busy", "miss", "fenced", "publish", "hit", "fenced", "miss"]},
	]}
	"failed, unstable and expired greens never predict hits; readers cannot poison a writer": {suite: "harness", steps: [
		{call: "harness.shadowClaims", args: [[
			{owner: "a"}, {owner: "a", green: false}, {owner: "b"}, {owner: "b", green: true, change: "moved"},
			{owner: "c"}, {owner: "c", green: true}, {owner: "d", readonly: true}, {owner: "d", green: false},
			{owner: "e", readonly: true}, {owner: "f", age: true},
		]], expect: ["miss", "discard", "miss", "discard", "miss", "publish", "hit", "disagree", "hit", "miss"]},
	]}
	"a green hit without observations is discarded, a stable disagreement is quarantined": {suite: "harness", steps: [
		{call: "harness.shadowClaims", args: [[
			{owner: "a"}, {owner: "a", green: true}, {owner: "b"}, {owner: "b", green: true, missing: true},
			{owner: "c"}, {owner: "c", green: true}, {owner: "d"}, {owner: "d", green: true, change: "new", observed: "new"},
			{owner: "e"}, {owner: "f", age: true},
		]], expect: ["miss", "publish", "hit", "discard", "miss", "publish", "hit", "quarantine", "quarantined", "miss"]},
	]}
	"commands, sensitive environment and open inputs stay local": {suite: "harness", steps: [
		{call: "harness.shadowPrivate", args: [["private command"], {}], expect: null},
		{call: "harness.shadowPrivate", args: [[], {TOKEN: "private digest"}], expect: null},
		{call: "harness.shadowPrivate", args: [[], {}, "remote"], expect: null},
	]}
}
