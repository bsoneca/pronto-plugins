package unit

import (
	"encoding/json"
	"strings"
)

// The scenarios' flake filing (harness/files/tests/scenarios/flakes.ts) on a fake board (PRONTO-649): filing
// is said first, then a board that refuses is thrown (the runner throws it after its report), leaving no marker.
cases: "a board that refuses a flake is said with its whole error, then thrown, and leaves no marker": {
	suite: "harness"
	steps: [
		{call: "harness.refused"},
		{keep: "r"},
		{get: "threw", expect: true, why: "an unfiled flake is lost, so the refusal is thrown after it is said"},
		{use: "r"},
		{get: "error", matches: "^flake demo not filed: the board said: Error: board said no"},
		{use: "r"},
		{get: "marker", expect: null, why: "no marker, so the next run files it again"},
		{use: "r"},
		{get: "said", expect: ["  ⚠ flake demo not filed: the board said:\n    | Error: board said no\n    |     at async board.ts:19:21"], why: "every line of the board's stderr, not its last stack frame"},
	]
}
cases: "a board that refuses a flake on GitHub Actions also warns with an annotation": {
	suite: "harness"
	steps: [
		{call: "harness.refused", args: [true]},
		{get: "said"},
		{get: "1", expect: "::warning title=flake not filed::flake demo not filed: the board said: Error: board said no%0A    at async board.ts:19:21"},
	]
}
cases: "a board that is missing is a refusal too, thrown": {
	suite: "harness"
	steps: [
		{call: "harness.missing"},
		{keep: "r"},
		{get: "threw", expect: true},
		{use: "r"},
		{get: "marker", expect: null},
		{use: "r"},
		{get: "said", expect: ["  ⚠ flake demo not filed: the board said:\n    | board: command not found"]},
	]
}
cases: "a board that files a flake gets its marker, holding what it said": {
	suite: "harness"
	steps: [
		{call: "harness.accepted"},
		{keep: "r"},
		{get: "filed", expect: true},
		{use: "r"},
		{get: "marker", expect: "PRONTO-700 https://board/PRONTO-700"},
		{use: "r"},
		{get: "said", expect: ["  filed: PRONTO-700 https://board/PRONTO-700"]},
	]
}
cases: "a filed flake whose marker cannot be written is thrown (the runner throws it after its report)": {
	suite: "harness"
	steps: [
		{call: "harness.unmarked", expect: {threw: true, said: 1}, why: "said before it throws, so the issue key is in the log; not the board's error: an unwritten marker would file the same flake every run"},
	]
}

// What a filed flake carries to tell contention from host load (PRONTO-2416): the failing step, how long it waited against its timeout, who ran beside it,
// the host's load and swap, and the stack's restarts. Read from the title and the body fileFlake hands the board.
_failure: {
	step: {index: 7, text: "{\"click\":\"#seek\"}", waited: "text of #notice: still \"\" after 30s", elapsed: 31.2, timeout: 30}
	beside: ["online_armies", "friends_share"]
	load: [88.1, 70.2, 40]
	swap: {usedMb: 59000, totalMb: 61440}
	restarts: [{name: "api", restarts: 3}]
}
cases: "a filed flake's body names the failing step, what it waited for, and its time against its timeout": {
	suite: "harness"
	steps: [
		{call: "harness.flakeFiled", args: [_failure]},
		{keep: "f"},
		{get: "before", expect: ["REPO", "--app", "bc"], why: "what the caller passed stays ahead of the title and body"},
		{use: "f"},
		{get: "title", expect: "Flake: online fails under load, passes alone"},
		{use: "f"},
		{get: "body", matches: "^Scenario online failed in a pass of 4 beside others at abc1234 \\(a local run\\) and passed run alone right after", why: "the sentence the board always had stays first"},
		{use: "f"},
		{get: "body", matches: "\n- failing step 7: \\{\"click\":\"#seek\"\\}\n", why: "the step's number as a person counts it (the 7th), not its index in the list, with its text"},
		{use: "f"},
		{get: "body", matches: "\n- waited for: text of #notice: still \"\" after 30s\n"},
		{use: "f"},
		{get: "body", matches: "\n- elapsed: 31.2s of a 30s timeout\n", why: "elapsed past the timeout is told as it is"},
	]
}
cases: "a filed flake's body lists who ran beside it at the failure, and the host's load, swap used and the stack's restarts": {
	suite: "harness"
	steps: [
		{call: "harness.flakeFiled", args: [_failure]},
		{keep: "f"},
		{get: "body", matches: "\n- running at that moment: online_armies, friends_share\n", why: "the neighbours, not the failing scenario itself"},
		{use: "f"},
		{get: "body", matches: "\n- host load average \\(1, 5, 15 min\\): 88.1, 70.2, 40.0\n", why: "three distinct numbers, so a swapped order shows"},
		{use: "f"},
		{get: "body", matches: "\n- swap used: 59000 of 61440 MB\n", why: "used, not free (2440)"},
		{use: "f"},
		{get: "body", matches: "\n- stack restarts since the pass began: api ×3$"},
	]
}
cases: "a filed flake's body says what it could not read, never leaves a field out": {
	suite: "harness"
	steps: [
		{call: "harness.flakeFiled", args: [{beside: [], load: [0.5, 0.4, 0.3], swap: "the host does not say", restarts: "no process-compose socket named (STACK_PC_SOCKET)"}]},
		{keep: "f"},
		{get: "body", matches: "\n- failing step: none, every step passed \\(it failed closing\\)\n"},
		{use: "f"},
		{get: "body", matches: "\n- running at that moment: nobody else\n"},
		{use: "f"},
		{get: "body", matches: "\n- swap used: not read \\(the host does not say\\)\n"},
		{use: "f"},
		{get: "body", matches: "\n- stack restarts since the pass began: not read \\(no process-compose socket named \\(STACK_PC_SOCKET\\)\\)$"},
		{call: "harness.flakeFiled", args: [{beside: ["a"], load: [1, 1, 1], swap: {usedMb: 0, totalMb: 0}, restarts: []}]},
		{keep: "g"},
		{get: "body", matches: "\n- swap used: 0 of 0 MB\n", why: "a Mac with no swap file reads 0 of 0, which is a reading"},
		{use: "g"},
		{get: "body", matches: "\n- stack restarts since the pass began: none$", why: "read, and none"},
	]
}
cases: "the swap a host reports is read as used and total in MB, from macOS's sysctl or Linux's meminfo": {
	suite: "harness"
	steps: [
		{call: "harness.swapRead", args: ["total = 61440.00M  used = 59000.50M  free = 2439.50M  (encrypted)\n"], expect: {usedMb: 59000.5, totalMb: 61440}},
		{call: "harness.swapRead", args: ["total = 1024,00M  used = 4,94M  free = 1019,06M  (encrypted)\n"], expect: {usedMb: 4.94, totalMb: 1024}, why: "a Mac in Portuguese writes a comma for the point (this Mac's own sysctl, 2026-12-20); read as 4.94, not 4 or 494"},
		{call: "harness.swapRead", args: ["total = 2.00G  used = 1.50G  free = 0.50G\n"], expect: {usedMb: 1536, totalMb: 2048}, why: "a G is 1024 M"},
		{call: "harness.swapRead", args: ["MemTotal:  1 kB\nSwapTotal:      2097152 kB\nSwapFree:        524288 kB\n"], expect: {usedMb: 1536, totalMb: 2048}, why: "Linux says free (512 MB), not used: 2048 less 512"},
		{call: "harness.swapRead", args: ["nothing useful\n"], expect: null},
	]
}
cases: "a stack's restarts during a run are each process's growth since the run began, none for one that held": {
	suite: "harness"
	steps: [
		{call: "harness.restartsDuring", args: [[{name: "api", restarts: 2}, {name: "db", restarts: 4}], [{name: "api", restarts: 5}, {name: "db", restarts: 4}, {name: "web", restarts: 1}]], expect: [{name: "api", restarts: 3}, {name: "web", restarts: 1}], why: "api went 2 to 5 (3, not 5); db held; web is new and restarted once"},
	]
}
cases: "a step's limit is the time it is given: its own timeout, else 30 s, or 60 s for a sign-up that names none": {
	suite: "harness"
	steps: [
		{call: "harness.limitOf", args: [{click: "#seek", by: "a"}], expect: 30},
		{call: "harness.limitOf", args: [{see: "#n", by: "a", timeout: 5}], expect: 5, why: "its own, below the default"},
		{call: "harness.limitOf", args: [{signUp: true, by: "a"}], expect: 60, why: "a sign-up waits a minute where it names no timeout: 45 s into one is not past a 30 s limit"},
		{call: "harness.limitOf", args: [{signUp: true, by: "a", timeout: 20}], expect: 20, why: "a sign-up that names one is held to it"},
	]
}
cases: "a failure in a page's load names the load wait it was in, not the step's 30 s": {
	suite: "harness"
	steps: [
		{call: "harness.loadWaitsOf", args: [{screen: ".s", adopted: true}], expect: {load: 30, screen: 120, boot: 60, adopted: 120}, why: "the waits loaded() applies, in one place"},
		{call: "harness.loadWaitsOf", args: [{adopted: false}], expect: {load: 30, boot: 60}, why: "no screen named and pages not served first: only those two"},
		{call: "harness.screenWaitFailed", args: [{screen: ".s"}]},
		{keep: "f"},
		{get: "body", matches: "\n- elapsed: 121.0s of a 120s timeout\n", why: "an open that fails after 121 s of the screen wait is past 120 s, not 30"},
		{call: "harness.flakeFiled", args: [{step: {index: 2, text: "{\"reload\":true}", waited: "the app's own hook said no", elapsed: 40, timeout: "the app's own load wait"}, beside: [], load: [1, 1, 1], swap: "not asked", restarts: []}]},
		{keep: "g"},
		{get: "body", matches: "\n- elapsed: 40.0s of the app's own load wait\n", why: "where the app waits its own way the limit is not known, and the report says so instead of a number"},
	]
}
cases: "a load average or a swap that cannot be read says why": {
	suite: "harness"
	steps: [
		{call: "harness.loadRead", args: [false], expect: [1, 2, 3]},
		{call: "harness.loadRead", args: [true], expect: "Requires sys access to \"loadavg\", run again with the --allow-sys flag", why: "a runner without --allow-sys reports it, it does not throw inside the failure's report"},
		{call: "harness.flakeFiled", args: [{beside: [], load: "Requires sys access to \"loadavg\"", swap: {usedMb: 1, totalMb: 2}, restarts: []}]},
		{keep: "f"},
		{get: "body", matches: "\n- host load average \\(1, 5, 15 min\\): not read \\(Requires sys access to \"loadavg\"\\)\n"},
		{call: "harness.swapNotUnderstood", expect: "sysctl's vm.swapusage was not understood", why: "sysctl answered, so the host does say: its text is what failed, not the host's having none"},
	]
}
cases: "a read the failure's report asks for waits 5 s at most and says it got no answer": {
	suite: "harness"
	steps: [
		{call: "harness.unanswered", expect: {restarts: "no answer in 0.05 s", swap: "no answer in 0.05 s", restartsKilled: "no answer in 0.05 s", swapKilled: "no answer in 0.05 s"}, why: "a process-compose socket and a sysctl that never answer, each given 50 ms here, whether the command rejects or (as Deno does) returns a failure when aborted"},
		{call: "harness.refusedRead", expect: "process-compose said: socket refused", why: "a refusal is told as itself, not as a silence"},
		{call: "harness.spawnAborted", expect: {ended: true, killedQuickly: true}, why: "the real spawn: a 30 s command ended by its 50 ms signal, not waited out"},
	]
}
cases: "a scenario asks who runs beside it and is told who runs then, not who ran when it started": {
	suite: "harness"
	steps: [
		{call: "harness.besideWhenAsked", args: [[{id: "a", shares: ["x"]}, {id: "b", shares: ["x"], after: ["a"]}, {id: "c", after: ["b"]}, {id: "d", after: ["b", "c"]}], 3], expect: {a: [], b: ["c", "d"], c: ["d"], d: []}, why: "a starts alone (c and d start after it asked); b starts once a ends (they share x) beside c and d; c asks once b ended, beside d alone; d asks last, beside nobody. A list taken when each started would give c a, and d a and c"},
	]
}

// The unit runner's lock (UNIT_LOCK, PRONTO-973): unset, its runs take no lock flag, so nothing changes; set, deno runs frozen to it.
cases: "a suite with no UNIT_LOCK runs with no lock flag": {
	suite: "harness"
	steps: [
		{call: "harness.lockFlags", args: [null], expect: [], why: "deno's own lookup, as before UNIT_LOCK"},
		{call: "harness.lockFlags", args: [""], expect: []},
	]
}
cases: "a suite held to a lock runs frozen to it, and a module the lock lacks fails": {
	suite: "harness"
	steps: [
		{call: "harness.lockFlags", args: ["/app/builder/deno.lock"], expect: ["--lock=/app/builder/deno.lock", "--frozen"]},
		{call: "harness.lockHonoured"},
		{keep: "r"},
		{get: "frozen", expect: false, why: "the lock names nothing, so frozen deno refuses the import"},
		{use: "r"},
		{get: "said", matches: "lockfile is out of date"},
		{use: "r"},
		{get: "free", expect: true, why: "the same module with no lock flag resolves, and its import is in deno info's graph"},
	]
}

// A unit step against the unit schema (harness/files/tests/unit/schema.cue, PRONTO-3232): one act at most, and the
// two guards that keep what its disjunction refused once an if chain replaced it.
cases: "a unit step holds one act at most, and each act is accepted with its own fields": {
	suite: "harness"
	steps: [
		{call: "harness.unitStepRefused", args: [{call: "a.b", args: [1], throws: "x", expect: 1}], expect: null, why: "a call takes args and throws"},
		{call: "harness.unitStepRefused", args: [{get: "a.0"}], expect: null},
		{call: "harness.unitStepRefused", args: [{pick: ["a", 1]}], expect: null},
		{call: "harness.unitStepRefused", args: [{filter: "f"}], expect: null},
		{call: "harness.unitStepRefused", args: [{map: {get: "z"}}], expect: null},
		{call: "harness.unitStepRefused", args: [{map: {map: {call: "a.b", args: []}}}], expect: null, why: "a map nests"},
		{call: "harness.unitStepRefused", args: [{keep: "k"}], expect: null},
		{call: "harness.unitStepRefused", args: [{use: "u"}], expect: null},
		{call: "harness.unitStepRefused", args: [{value: null}], expect: null},
		{call: "harness.unitStepRefused", args: [{expect: {a: 1}, why: "w"}], expect: null, why: "a check-only step: no act, the value as it is"},
		{call: "harness.unitStepRefused", args: [{near: {value: 1}}], expect: null, why: "a check-only step with near"},
		{call: "harness.unitStepRefused", args: [{}], matches: "steps\\.0: invalid value", why: "an empty step does nothing, so it is refused"},
		{call: "harness.unitStepRefused", args: [{call: "a.b", get: "x"}], matches: "field not allowed", why: "two acts"},
		{call: "harness.unitStepRefused", args: [{get: "x", keep: "k"}], matches: "field not allowed", why: "two acts, neither a call"},
		{call: "harness.unitStepRefused", args: [{args: [1]}], matches: "field not allowed", why: "args are a call's"},
		{call: "harness.unitStepRefused", args: [{get: "x", throws: "y"}], matches: "field not allowed", why: "throws is a call's"},
		{call: "harness.unitStepRefused", args: [{pick: ["a"], filter: "f"}], matches: "field not allowed", why: "two acts: pick, then filter"},
		{call: "harness.unitStepRefused", args: [{filter: "f", map: {get: "z"}}], matches: "field not allowed", why: "two acts: filter, then map"},
		{call: "harness.unitStepRefused", args: [{map: {get: "z"}, keep: "k"}], matches: "field not allowed", why: "two acts: map, then keep"},
		{call: "harness.unitStepRefused", args: [{keep: "k", use: "u"}], matches: "field not allowed", why: "two acts: keep, then use"},
		{call: "harness.unitStepRefused", args: [{use: "u", value: 1}], matches: "field not allowed", why: "two acts: use, then value"},
		{call: "harness.unitStepRefused", args: [{get: "a", expct: 1}], matches: "field not allowed", why: "a misspelt check is an unknown key"},
		{call: "harness.unitStepRefused", args: [{map: {get: "a", expect: 1}}], matches: "field not allowed", why: "a map holds an act, not checks: those are the step's"},
		{call: "harness.unitStepRefused", args: [{why: "w"}], expect: null, why: "a why alone is a check-only step with nothing to check, and does no harm"},
		{call: "harness.unitStepRefused", args: ["a"], matches: "steps\\.0: conflicting values", why: "guard: a scalar step is refused, not passed as no step"},
		{call: "harness.unitStepRefused", args: [{map: "a"}], matches: "steps\\.0\\.map: conflicting values", why: "guard: a map is a struct"},
		{call: "harness.unitStepRefused", args: [{map: {}}], matches: "steps\\.0\\.map: invalid value", why: "guard: a map holds an act"},
	]
}

// The runner on a check-only step (no act): it checks the value the step before left.
cases: "a check-only step checks the value as it is": {
	suite: "harness"
	steps: [
		{value: 5},
		{expect: 5, why: "no act, so the value is as the last step left it"},
		{near: {value: 5, within: 0.1}},
		{matches: "^5$"},
		{value: {a: [1, 2]}},
		{holds: {a: [1, 2]}},
	]
}

// Which files outside the app concern a scenario (harness/files/tests/scenarios/select.ts, PRONTO-870): the
// paths are relative to the app, as the selector sees them. null: none; a string: why it does (fail open).
cases: "a file of a sibling app concerns no scenario, and any other file above the app still concerns every one": {
	suite: "harness"
	steps: [
		{call: "harness.outsideConcerns", args: ["../other/src/page.html"], expect: null, why: "apps/other/… from the top: the selection against a release's commit no longer runs everything for it"},
		{call: "harness.outsideConcerns", args: ["../other/deep/er/x.sql"], expect: null},
		{call: "harness.outsideConcerns", args: ["../other/README.md"], expect: null, why: "documentation"},
		{call: "harness.outsideConcerns", args: ["../../docs/queue.md"], expect: null},
		{call: "harness.outsideConcerns", args: ["../../.github/workflows/gate.yml"], expect: null},
		{call: "harness.outsideConcerns", args: ["../../AGENTS.md"], expect: null},
		{call: "harness.outsideConcerns", args: ["../mise.toml"], expect: "mise.toml is outside the app", why: "a pin in the apps folder is no sibling app's file"},
		{call: "harness.outsideConcerns", args: ["../../mise.lock"], expect: "mise.lock is outside the app", why: "a tool pin above the apps"},
		{call: "harness.outsideConcerns", args: ["../../pronto/runtime.cue"], expect: "pronto/runtime.cue is outside the app", why: "two levels up is the repository's top, not a sibling app"},
		{call: "harness.outsideConcerns", args: ["../../tools/x.nu"], expect: "tools/x.nu is outside the app"},
		{call: "harness.outsideConcerns", args: ["../../apps/other/x.ts"], expect: "apps/other/x.ts is outside the app", why: "a path that climbs to the top and back is not the form the selector gives a sibling"},
		{call: "harness.outsideConcerns", args: ["../.hidden/x"], expect: ".hidden/x is outside the app", why: "a hidden folder is no app"},
		{call: "harness.outsideConcerns", args: ["../other/.hidden/x"], expect: null, why: "a hidden folder inside a sibling app is still the sibling's"},
		{call: "harness.outsideConcerns", args: ["../Makefile"], expect: "Makefile is outside the app", why: "one level up with no directory: fails open"},
		{call: "harness.outsideConcerns", args: ["tests/scenarios/x.ts"], expect: null, why: "inside the app: not this function's to judge"},
	]
}

cases: "an app that reads its siblings lists them, and those fail open again": {
	suite: "harness"
	steps: [
		{call: "harness.outsideConcerns", args: ["../studio/builder/x.ts", ["^\\.\\./[^/]+/"]], expect: "studio/builder/x.ts is outside the app", why: "Studio's builder scans every apps/*"},
		{call: "harness.outsideConcerns", args: ["../other/x.ts", ["^\\.\\./brawl-chess/"]], expect: null, why: "a pattern that does not match the sibling"},
		{call: "harness.outsideConcerns", args: ["../other/README.md", ["^\\.\\./[^/]+/"]], expect: "other/README.md is outside the app", why: "a sibling's documentation the app reads is its input: Studio's builder falls back to README.md for the app card"},
		{call: "harness.outsideConcerns", args: ["../brawl-chess/brief.md", ["^\\.\\./[^/]+/"]], expect: "brawl-chess/brief.md is outside the app", why: "Studio's builder reads a sibling's brief.md for its app card: the opt-in is asked before the documentation rule"},
		{call: "harness.outsideConcerns", args: ["../brawl-chess/brief.md"], expect: null, why: "without the opt-in a sibling's brief is nothing"},
		{call: "harness.outsideConcerns", args: ["../../docs/queue.md", ["^\\.\\./[^/]+/"]], expect: null, why: "the repository's documentation is no sibling's, opt-in or not"},
	]
}

cases: "the exact-tree key holds the outside files that concern a scenario, not the sibling apps'": {
	suite: "harness"
	steps: [
		{call: "harness.outsideKeys", args: [["../../mise.lock", "../other/a.ts", "../../docs/x.md", "tests/x.ts", "../../pronto/b.cue"]], expect: ["outside ../../mise.lock h:../../mise.lock", "outside ../../pronto/b.cue h:../../pronto/b.cue"], why: "pins and pronto/ key it, sorted; a sibling, documentation and the app's own file do not"},
		{call: "harness.outsideKeys", args: [["../other/a.ts", "../../mise.lock"], ["^\\.\\./[^/]+/"]], expect: ["outside ../../mise.lock h:../../mise.lock", "outside ../other/a.ts h:../other/a.ts"], why: "an app that reads its siblings keys them too"},
		{call: "harness.declaredKeys", args: [[["../other/brief.md", "b1"], ["../brawl-chess/brief.md", "b2"], ["../../mise.lock", "m"], ["tests/x.ts", "t"]], ["^\\.\\./[^/]+/"]], expect: ["declared ../brawl-chess/brief.md b2", "declared ../other/brief.md b1"], why: "every sibling file the pattern names, as it is now, sorted: the app's own and the root's files are outsideKeys' and the tree's"},
		{call: "harness.declaredKeys", args: [[["../other/brief.md", "b1"], ["../brawl-chess/brief.md", "b3"]], ["^\\.\\./[^/]+/"]], expect: ["declared ../brawl-chess/brief.md b3", "declared ../other/brief.md b1"], why: "only a sibling's brief.md moved on main, no diff against it: the key still changes (bsoneca/pronto#1555)"},
		{call: "harness.declaredKeys", args: [[["../other/brief.md", "b1"]]], expect: [], why: "an app with no pattern keys no sibling (PRONTO-870)"},
	]
}

// A step's own fields against the scenarios' schema (harness/files/tests/scenarios/schema.cue): its common fields
// against those every step takes and the rest against its one kind's shape, each closed (bsoneca/pronto#1555).
cases: "a step keeps its kind's optional field and is refused a field neither its kind nor every step takes": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{play: "e2e4", refused: true, by: "a"}], expect: null, why: "a gesture's optional `refused` and a common `by` are kept"},
		{call: "harness.stepRefused", args: [{play: "e2e4", bogus: 1}], matches: "_checked\\.0\\.shape\\.bogus: field not allowed", why: "a field no kind names was accepted while the whole shape stayed open"},
		{call: "harness.stepRefused", args: [{play: "e2e4", poll: 2}], matches: "_checked\\.0\\.shape\\.poll: field not allowed", why: "an http's `poll` is that kind's alone, not a gesture's"},
	]
}

// A gesture's narrower type for a common field, and the steps the schema holds beside it (PRONTO-1037). The test gestures are
// `tap: {tap: string, by: "a" | "b"}` and `note: {note: string, why?: "x"}`.
cases: "a gesture that narrows a common field holds a step's own value to it": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{tap: "x", by: "b"}], expect: null, why: "a value inside the gesture's set is kept"},
		{call: "harness.stepRefused", args: [{tap: "x", by: "c"}], matches: "_checked\\.0\\.common\\.by", why: "a value outside it passed while the step's `by` was held only to the common string"},
		{call: "harness.stepRefused", args: [{tap: "x"}], matches: "_checked\\.0\\.missing\\.by: .*a tap step needs by", why: "a narrowed field written required is required of the step"},
		{call: "harness.stepRefused", args: [{together: [{tap: "x", by: "c"}]}], matches: "_checked\\.1\\.common\\.by", why: "a step inside `together` is held to it too"},
		{call: "harness.stepRefused", args: [{note: "n", why: "y"}], expect: null, why: "the limit the comment states: a narrowed field written optional is not held"},
		{call: "harness.stepRefused", args: [{note: "n", why: "x"}], expect: null},
		{call: "harness.stepRefused", args: [{must: "n", by: "c"}], expect: null, why: "the limit the comment states: a narrowed field written `by!:` is not held either"},
		{call: "harness.stepRefused", args: [{must: "n"}], expect: null},
	]
}
cases: "a narrowed common field other than by is held too": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{wait: "x", timeout: 3}], matches: "_checked\\.0\\.common\\.timeout", why: "a value outside the gesture's set for `timeout`"},
		{call: "harness.stepRefused", args: [{wait: "x", timeout: 5}], expect: null},
	]
}
cases: "a narrowed common field is held three levels down in together and any": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{together: [{any: [{together: [{tap: "x", by: "c"}]}]}]}], matches: "_checked\\.3\\.common\\.by", why: "the deepest level the schema holds"},
		{call: "harness.stepRefused", args: [{together: [{any: [{together: [{tap: "x", by: "b"}]}]}]}], expect: null},
	]
}
cases: "steps inside together and any are held to their kind at their depth": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{together: [{play: "e2e4", bogus: 1}]}], matches: "_checked\\.1\\.shape\\.bogus: field not allowed", why: "a stray field one level down"},
		{call: "harness.stepRefused", args: [{any: [{together: [{play: "e2e4", bogus: 1}]}]}], matches: "_checked\\.2\\.shape\\.bogus: field not allowed", why: "and two levels down"},
		{call: "harness.stepRefused", args: [{together: [{play: "e2e4", by: "a"}]}], expect: null, why: "a clean one is kept"},
	]
}
cases: "an http step keeps its poll, a repeat is refused one, and a step of common fields alone has no kind": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{http: {path: "/", expect: {status: 200}}, poll: true}], expect: null, why: "`poll` is the http kind's own"},
		{call: "harness.stepRefused", args: [{repeat: {click: "#a"}, until: {see: "#b"}, max: 3, poll: true}], matches: "_checked\\.0\\.shape\\.poll: field not allowed", why: "and no other kind's"},
		{call: "harness.stepRefused", args: [{open: "/", by: "a", timeout: 5, why: "w", flag: "f", unless: "u", with: "w", fresh: true, ifKept: "k", on: "local", blobs: "write"}], expect: null, why: "every common field beside a kind"},
		{call: "harness.stepRefused", args: [{by: "a", timeout: 5, why: "w"}], matches: "_checked\\.0\\.kinds: .*exactly one kind, this one has 0", why: "common fields are no kind"},
	]
}
cases: "a step the schema refuses is said as one line that names the step": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{tap: "x", by: "c"}], matches: "^scenarios\\.t\\._checked[^\\n]*$", why: "a value outside a narrowed set, said as one line"},
		{call: "harness.stepRefused", args: [{tap: "x"}], matches: "^scenarios\\.t\\._checked[^\\n]*$", why: "the line that names the `_checked` path, with none of cue's following lines"},
		{call: "harness.stepRefused", args: [{play: "e2e4", bogus: 1}], matches: "^scenarios\\.t\\._checked[^\\n]*$"},
	]
}

// A scenario green at its last run, then main moves only a sibling's brief.md that Studio reads, then a by-hand run on main:
// its diff against main is empty, so the diff path asks siblingsMoved with the digest the green run recorded (bsoneca/pronto#1555).
cases: "a by-hand run after a sibling file the app reads moved on main runs the scenario, though no diff concerns it": {
	suite: "harness"
	steps: [
		{call: "harness.siblingsMoved", args: ["d1", "d2"], expect: "a sibling file it reads changed since its last green run", why: "brief.md moved on main: the digest differs, the scenario runs"},
		{call: "harness.siblingsMoved", args: ["d1", "d1"], expect: null, why: "the siblings as they were at the green run: nothing to run for them"},
		{call: "harness.siblingsMoved", args: [null, "d1"], expect: "a sibling file it reads changed since its last green run", why: "a record made before the digest was kept runs once"},
		{call: "harness.siblingsMoved", args: [null, ""], expect: null, why: "an app that reads no sibling records and compares nothing"},
		{call: "harness.siblingsMoved", args: ["d1", null], expect: "the sibling files it reads cannot be listed", why: "an unreadable list runs it"},
	]
}

// A sibling's brief.md staged but not committed: Studio's builder clones HEAD, so the run tests the committed brief and
// the key is HEAD's blob; committing the edit then changes the key, so it is no cache hit (bsoneca/pronto#1555).
cases: "a staged sibling edit keys as HEAD holds it until it is committed, then as the new commit": {
	suite: "harness"
	steps: [
		{call: "harness.siblingStaged", expect: {firstIsHead: true, stagedIsHead: true, afterIsNewHead: true}, why: "keyed by HEAD's blob, not the index's"},
	]
}

// The run guard of tests/lint.ts (PRONTO-867): the largest argument of every RUN, CMD, ENTRYPOINT and HEALTHCHECK of a
// Dockerfile, as BuildKit reads it. Linux refuses one argv string over 131072 B, and a shell-form RUN is one.
cases: "a shell-form RUN is one argument, counted in bytes after its keyword": {
	suite: "harness"
	steps: [
		{call: "harness.sizes", args: ["FROM scratch\nRUN echo hi\n"], expect: [[2, "RUN", 7]]},
		{call: "harness.sizes", args: ["RUN echo é"], expect: [[1, "RUN", 7]], why: "UTF-8 bytes, not characters"},
		{call: "harness.ofSize", args: [131072], expect: [131072]},
	]
}
cases: "continuation lines are joined as BuildKit joins them, and comments inside them dropped": {
	suite: "harness"
	steps: [
		{call: "harness.sizes", args: ["RUN a \\\n  && b \\\n# a comment\n  && c\nCMD x"], expect: [[1, "RUN", 15], [5, "CMD", 1]], why: "the line is the instruction's first; the escape and newline go, the comment line too"},
		{call: "harness.sizes", args: ["# escape=`\nRUN a `\n b\\\nRUN c"], expect: [[2, "RUN", 5], [4, "RUN", 1]], why: "with escape=`, a backslash ends nothing"},
		{call: "harness.sizes", args: ["RUN a\n\n# between\nRUN b"], expect: [[1, "RUN", 1], [4, "RUN", 1]]},
	]
}
cases: "an exec form is as large as its largest element, CMD, ENTRYPOINT and HEALTHCHECK CMD count, other instructions do not": {
	suite: "harness"
	steps: [
		{call: "harness.sizes", args: ["CMD [\"a\", \"bcd\"]\nENTRYPOINT [\"ef\"]"], expect: [[1, "CMD", 3], [2, "ENTRYPOINT", 2]]},
		{call: "harness.sizes", args: ["HEALTHCHECK --interval=5s --timeout=2s CMD curl -f x\nHEALTHCHECK NONE"], expect: [[1, "HEALTHCHECK", 9]], why: "flags and CMD are not the argument; NONE has none"},
		{call: "harness.sizes", args: ["RUN --mount=type=cache,target=/c make\nCOPY a b\nENV A=1\nARG B"], expect: [[1, "RUN", 4]], why: "a RUN's flags are not the command"},
		{call: "harness.sizes", args: ["run lower"], expect: [[1, "RUN", 5]], why: "keywords are case-insensitive"},
	]
}
cases: "a heredoc's body is a file for COPY, ADD and a script, an argument for any other RUN": {
	suite: "harness"
	steps: [
		{call: "harness.sizes", args: ["RUN <<EOF\necho very long body here\nEOF\nRUN b"], expect: [[1, "RUN", 25], [4, "RUN", 1]], why: "RUN <<W alone: the body goes to sh -c"},
		{call: "harness.sizes", args: ["RUN <<EOF\n#!/bin/sh\nthe script is a file\nEOF\nRUN b"], expect: [[1, "RUN", 5], [5, "RUN", 1]], why: "a body that starts with #! is run as a script, not passed"},
		{call: "harness.sizes", args: ["COPY <<EOF /f\nlong long long long body\nEOF\nRUN b"], expect: [[4, "RUN", 1]], why: "a COPY heredoc is a file"},
		{call: "harness.sizes", args: ["RUN cat <<-'X' > /f\n\tbody\n\tX\nCMD c"], expect: [[1, "RUN", 22], [4, "CMD", 1]], why: "command, newline, body (tabs stripped by <<-) and the word; a quoted word is the word"},
		{call: "harness.sizes", args: ["CMD cat <<EOF\nbody\nEOF"], expect: [[1, "CMD", 9]], why: "only a RUN's heredoc is passed"},
		{call: "harness.ofHeredoc", args: [70000], expect: [70000], why: "a RUN heredoc body over the ceiling is counted"},
		{call: "harness.sizes", args: ["RUN cat <<EOF > /out\n#!/bin/sh\nbody\nEOF\nCMD c"], expect: [[1, "RUN", 35], [5, "CMD", 1]], why: "an inline command is one argument, so a body that starts with #! still counts"},
		{call: "harness.sizes", args: ["RUN cat <<A > /a && cat <<B > /b\naa\nA\nbbbb\nB\nCMD c"], expect: [[1, "RUN", 40], [6, "CMD", 1]], why: "two heredocs of one command count together: the command, both bodies and both words"},
		{call: "harness.sizes", args: ["RUN <<EOF\n#!/bin/sh\n#!/bin/sh\nEOF"], expect: [[1, "RUN", 5]], why: "a standalone script heredoc with a shebang stays exempt"},
		{call: "harness.sizes", args: ["RUN <<END-SCRIPT\necho very long body here\nEND-SCRIPT\nRUN b"], expect: [[1, "RUN", 25], [4, "RUN", 1]], why: "a hyphenated delimiter is read whole, so its body is measured"},
		{call: "harness.sizes", args: ["RUN <<-'END-SCRIPT'\n\techo very long body here\n\tEND-SCRIPT\nRUN b"], expect: [[1, "RUN", 25], [4, "RUN", 1]], why: "quoted and tab-stripped, still the whole word"},
		{call: "harness.sizes", args: ["RUN <<END-SCRIPT\n#!/bin/sh\nthe script is a file\nEND-SCRIPT\nRUN b"], expect: [[1, "RUN", 12], [5, "RUN", 1]], why: "a hyphenated standalone #! script is still a file, exempt"},
	]
}
cases: "a << that opens no heredoc, or one never closed, swallows nothing": {
	suite: "harness"
	steps: [
		{call: "harness.sizes", args: ["RUN echo $((a<<b))\nRUN y"], expect: [[1, "RUN", 14], [2, "RUN", 1]], why: "a shift is not at the start of a word"},
		{call: "harness.sizes", args: ["RUN echo $((1<<2)) <<<hi\nRUN y"], expect: [[1, "RUN", 20], [2, "RUN", 1]], why: "a here-string opens none"},
		{call: "harness.sizes", args: ["RUN cat <<EOF\nRUN y\nCMD z"], expect: [[1, "RUN", 9], [2, "RUN", 1], [3, "CMD", 1]], why: "no terminator: the instruction ends where it did, the next ones are still read"},
	]
}
cases: "the ceiling is whole bytes, above 0 and under what Linux passes in one string": {
	suite: "harness"
	steps: [
		{call: "harness.parseCeiling", args: ["65536"], expect: 65536},
		{call: "harness.parseCeiling", args: ["131071"], expect: 131071},
		{call: "harness.parseCeiling", args: ["131072"], expect: null, why: "MAX_ARG_STRLEN counts the NUL"},
		{call: "harness.parseCeiling", args: ["0"], expect: null},
		{call: "harness.parseCeiling", args: ["-1"], expect: null},
		{call: "harness.parseCeiling", args: ["abc"], expect: null},
		{call: "harness.parseCeiling", args: [""], expect: null, why: "a check that passes nothing gets the default only by passing no argument"},
		{call: "harness.parseCeiling", args: ["Infinity"], expect: null},
		{call: "harness.parseCeiling", args: ["1e3"], expect: null},
		{call: "harness.parseCeiling", args: ["0x10000"], expect: null},
		{call: "harness.parseCeiling", args: [], expect: 65536, why: "no argument: the default"},
	]
}
cases: "the guard reads .bayt/Dockerfile.* and the root Dockerfile, fails one byte over the ceiling and passes the ceiling itself": {
	suite: "harness"
	steps: [
		{call: "harness.problems", args: [100, 100, 101], expect: ["Dockerfile:1 RUN 101 B > ceiling 100 B"]},
		{call: "harness.problems", args: [100, 101, 100], expect: [".bayt/Dockerfile.x:1 RUN 101 B > ceiling 100 B"]},
		{call: "harness.problems", args: [100, 100, 100], expect: [], why: "exactly the ceiling passes"},
		{call: "harness.linked", args: [100], expect: [".bayt/Dockerfile.link:1 RUN 101 B > ceiling 100 B", ".bayt/Dockerfile.real:1 RUN 101 B > ceiling 100 B"], why: "a symlinked Dockerfile is read too"},
		{call: "harness.unreadable", args: [], expect: [true], why: "a Dockerfile that cannot be read is a problem, not an empty one"},
	]
}
cases: "a served image's RUN names the folders that weigh most, root files as (root)": {
	suite: "harness"
	steps: [
		{call: "harness.served", args: [[["shell/hatches/fala/voz/", "a.ogg"], ["shell/hatches/fala/voz/", "b.ogg"], ["shell/screens/", "play.html"]]], expect: {bytes: 278, heaviest: [["shell/hatches/fala/voz/", 188], ["shell/screens/", 84]]}, why: "four levels at most, the bytes of the statements installing into each"},
		{call: "harness.served", args: [[["", "index.html"]]], expect: {bytes: 64, heaviest: [["(root)", 58]]}},
	]
}

// The scenarios loader (harness/files/tests/scenarios/load.ts, PRONTO-1071): the runner's file list and `cue export`
// command, in one place for the runner and a rehearsal.
cases: "scenario files are the folder's .cue files, sorted, whether or not the folder ends in a slash": {
	suite: "harness"
	steps: [
		{call: "harness.scenarioFiles", args: ["/app/tests/scenarios/", ["b.cue", "notes.md", "a.cue", "c.cue.bak", "app.ts"]]},
		{get: "0", expect: "/app/tests/scenarios/a.cue"},
		{call: "harness.scenarioFiles", args: ["/app/tests/scenarios", ["b.cue", "a.cue"]]},
		{get: "1", expect: "/app/tests/scenarios/b.cue"},
	]
}
cases: "the loader runs cue export on the sorted files with --out json and parses what it prints": {
	suite: "harness"
	steps: [
		{call: "harness.loaded", args: ["for a in \"$@\"; do echo \"$a\"; done > \"$(dirname \"$0\")/args\"; echo '{\"parallel\": 3, \"scenarios\": {}}'"]},
		{keep: "r"},
		{get: "spec.parallel", expect: 3},
		{use: "r"},
		{get: "args", expect: ["export", "<dir>/scenarios/a.cue", "<dir>/scenarios/b.cue", "--out", "json"]},
	]
}
cases: "a cue that fails is the scenarios not exporting, with cue's words": {
	suite: "harness"
	steps: [
		{call: "harness.loaded", args: ["echo 'bad field' >&2; exit 1"]},
		{get: "error", matches: "^the scenarios do not export: bad field"},
	]
}
cases: "a timeout kills a cue that does not answer, and says so": {
	suite: "harness"
	steps: [
		{call: "harness.loaded", args: ["exec sleep 30", {timeoutMs: 300}]},
		{keep: "r"},
		{get: "error", matches: "stopped \\(no answer in 300 ms\\), cue was killed"},
		{use: "r"},
		{get: "fast", expect: true, why: "the child was killed, not waited out"},
	]
}
cases: "an aborted signal kills cue and says so": {
	suite: "harness"
	steps: [
		{call: "harness.loaded", args: ["exec sleep 30", {abortAfterMs: 300}]},
		{keep: "r"},
		{get: "error", matches: "stopped \\(aborted\\), cue was killed"},
		{use: "r"},
		{get: "fast", expect: true},
	]
}
cases: "a deadline rejects at once though a descendant of cue holds its pipes, and leaves that descendant dead": {
	suite: "harness"
	steps: [
		{call: "harness.descendant", args: [{timeoutMs: 1000}]},
		{keep: "r"},
		{get: "error", matches: "stopped \\(no answer in 1000 ms\\), cue was killed"},
		{use: "r"},
		{get: "quick", expect: true, why: "not after the descendant's 30 s, nor its pipes' EOF"},
		{use: "r"},
		{get: "started", expect: true},
		{use: "r"},
		{get: "gone", expect: true, why: "the whole tree is stopped, not only cue"},
	]
}
cases: "a signal already aborted rejects before cue is started": {
	suite: "harness"
	steps: [
		{call: "harness.descendant", args: [{preAborted: true}]},
		{keep: "r"},
		{get: "error", matches: "stopped \\(aborted\\), cue was killed"},
		{use: "r"},
		{get: "quick", expect: true},
		{use: "r"},
		{get: "started", expect: false, why: "cue never ran"},
	]
}
cases: "a descendant that ignores TERM is killed after the grace, the rejection still at once": {
	suite: "harness"
	steps: [
		{call: "harness.descendant", args: [{timeoutMs: 1000, ignoreTerm: true}]},
		{keep: "r"},
		{get: "error", matches: "stopped \\(no answer in 1000 ms\\), cue was killed"},
		{use: "r"},
		{get: "quick", expect: true},
		{use: "r"},
		{get: "started", expect: true},
		{use: "r"},
		{get: "gone", expect: true, why: "KILLed after the 2 s grace (the timer keeps the process alive for it)"},
	]
}

// The image guard follows what a driver reads, not the folders it names (PRONTO-870): tests/slot.ts holds ".bayt",
// "cue.mod" and the compose file as strings, load.ts imports it, and the guard asked for them in the image.
cases: "a scenarios runner importing tests/slot.ts, which names .bayt and cue.mod, reports no image problem": {
	suite: "harness"
	steps: [
		{call: "harness.imageGuard", expect: {code: 0, out: "lint image: ok", err: ""}, why: "slot.ts is the host tier's: what it opens is not read in an image"},
	]
}

// The tests guard of tests/lint.ts (instruction diet PP5): tests are data, so a tracked *.test.ts or *.test.js fails.
cases: "a tracked src/foo.test.ts fails the tests guard and is named": {
	suite: "harness"
	steps: [
		{call: "harness.testsGuard", args: [["src/foo.test.ts", "src/foo.ts"]], expect: {code: 1, out: "", err: "lint tests: 1 problem(s)|  src/foo.test.ts: a hand-written test"}, why: "the offending path is listed"},
		{call: "harness.testsGuard", args: [["a/b.test.js"]], expect: {code: 1, out: "", err: "lint tests: 1 problem(s)|  a/b.test.js: a hand-written test"}, why: ".test.js too"},
	]
}

cases: "a tree with a *.test.js only under node_modules or vendor, or with no test file, passes the tests guard": {
	suite: "harness"
	steps: [
		{call: "harness.testsGuard", args: [["node_modules/x/a.test.js", "vendor/y/b.test.ts", "src/foo.ts"]], expect: {code: 0, out: "lint tests: ok", err: ""}, why: "vendored code is not the app's"},
		{call: "harness.testsGuard", args: [["src/foo.ts", "tests/unit/x.cue"]], expect: {code: 0, out: "lint tests: ok", err: ""}, why: "none"},
	]
}

// A step's gate (harness/files/tests/scenarios/gate.ts): its place and kept value are asked before its flags, so a
// step for another place sends the door nothing (a production flip's run: no OFREP request for a local step).
cases: "a local step on production is skipped and asks no flag": {
	suite: "harness"
	steps: [
		{call: "harness.gate", args: [{on: "local", flag: "f"}, {place: "production"}], expect: {run: false, asked: []}},
		{call: "harness.gate", args: [{on: "local", unless: "f"}, {place: "production"}], expect: {run: false, asked: []}},
	]
}
cases: "a local step on a deployed preview is skipped and asks no flag": {
	suite: "harness"
	steps: [
		{call: "harness.gate", args: [{on: "local", flag: "f"}, {place: "deployed"}], expect: {run: false, asked: []}},
	]
}
cases: "a step whose kept value is missing is skipped and asks no flag": {
	suite: "harness"
	steps: [
		{call: "harness.gate", args: [{flag: "f", ifKept: "live"}, {place: "local"}], expect: {run: false, asked: []}},
	]
}
cases: "a local step at hand asks its flag, and an unless step there is skipped once the flag is on": {
	suite: "harness"
	steps: [
		{call: "harness.gate", args: [{on: "local", flag: "f"}, {place: "local"}], expect: {run: true, asked: ["f"]}},
		{call: "harness.gate", args: [{on: "local", unless: "f"}, {place: "local"}], expect: {run: false, asked: ["f"]}},
	]
}
cases: "a production step of the flag a flip tests runs and asks nothing": {
	suite: "harness"
	steps: [
		{call: "harness.gate", args: [{on: "production", flag: "f"}, {place: "production", flip: "f"}], expect: {run: true, asked: []}},
	]
}

// Where a run is (gate.ts's placeOf), asked by a step's `on`, the deployed-app skip and the database step (PRONTO-987). Only the names a stack on this
// machine is reached by are local; a bare name is deployed (a Docker check-online run at `caddy` skips its `on: "local"` steps and uses the deployed lane count).
cases: "a run is at hand only at localhost, *.localhost, 127.0.0.1 and [::1]; any other host is deployed, and a tester's run is production": {
	suite: "harness"
	steps: [
		{call: "harness.placeOf", args: ["localhost", false], expect: "local"},
		{call: "harness.placeOf", args: ["127.0.0.1", false], expect: "local"},
		{call: "harness.placeOf", args: ["[::1]", false], expect: "local"},
		{call: "harness.placeOf", args: ["app.localhost", false], expect: "local"},
		{call: "harness.placeOf", args: ["caddy", false], expect: "deployed", why: "a bare name is not known to be this machine: the Docker check-online door"},
		{call: "harness.placeOf", args: ["prod", false], expect: "deployed", why: "any bare name"},
		{call: "harness.placeOf", args: ["[2001:db8::5]", false], expect: "deployed", why: "a public IPv6 literal"},
		{call: "harness.placeOf", args: ["[::ffff:7f00:1]", false], expect: "deployed", why: "an IPv4-mapped IPv6 address (how a URL spells [::ffff:127.0.0.1])"},
		{call: "harness.placeOf", args: ["localhost.", false], expect: "deployed", why: "a trailing dot is another name"},
		{call: "harness.placeOf", args: ["localhost.example.com", false], expect: "deployed", why: "localhost is only its own last label"},
		{call: "harness.placeOf", args: ["pr-12.preview.example.com", false], expect: "deployed"},
		{call: "harness.placeOf", args: ["10.0.0.5", false], expect: "deployed", why: "an address that is not this machine's loopback is no stack at hand"},
		{call: "harness.placeOf", args: ["localhost", true], expect: "production", why: "a tester's run is production whatever the host"},
	]
}
cases: "the database step runs where a local step does, and refuses every other host": {
	suite: "harness"
	steps: [
		{call: "harness.databaseRefusal", args: ["https://localhost:33001/", false], expect: null},
		{call: "harness.databaseRefusal", args: ["https://127.0.0.1:33001/", false], expect: null},
		{call: "harness.databaseRefusal", args: ["https://[::1]:33001/", false], expect: null},
		{call: "harness.databaseRefusal", args: ["https://app.localhost:33001/", false], expect: null},
		{call: "harness.databaseRefusal", args: ["https://caddy:8443/", false], expect: "a database step runs at hand, not against https://caddy:8443/", why: "a bare name"},
		{call: "harness.databaseRefusal", args: ["https://prod/", false], expect: "a database step runs at hand, not against https://prod/", why: "any bare name"},
		{call: "harness.databaseRefusal", args: ["https://[2001:db8::5]/", false], expect: "a database step runs at hand, not against https://[2001:db8::5]/", why: "a public IPv6 literal"},
		{call: "harness.databaseRefusal", args: ["https://[::ffff:127.0.0.1]/", false], expect: "a database step runs at hand, not against https://[::ffff:127.0.0.1]/", why: "an IPv4-mapped IPv6 address"},
		{call: "harness.databaseRefusal", args: ["https://localhost./", false], expect: "a database step runs at hand, not against https://localhost./", why: "a trailing dot"},
		{call: "harness.databaseRefusal", args: ["https://localhost.example.com/", false], expect: "a database step runs at hand, not against https://localhost.example.com/"},
		{call: "harness.databaseRefusal", args: ["https://pr-12.preview.example.com/", false], expect: "a database step runs at hand, not against https://pr-12.preview.example.com/", why: "a deployed preview is no stack at hand"},
		{call: "harness.databaseRefusal", args: ["https://app.example.com/", true], expect: "a database step runs at hand, not against https://app.example.com/", why: "never production"},
		{call: "harness.databaseRefusal", args: ["https://localhost:33001/", true], expect: "a database step runs at hand, not against https://localhost:33001/", why: "a tester's run is production even at a loopback name"},
	]
}
cases: "the database step's psql is given the stack's own connection, and PGSERVICE, PGSERVICEFILE and PGHOSTADDR of the parent are gone": {
	suite: "harness"
	steps: [
		{call: "harness.psqlSeen", expect: ["PGDATABASE=app", "PGHOST=127.0.0.1", "PGPASSWORD=pw", "PGPORT=33005", "PGUSER=postgres"], why: "a stand-in psql prints its PG* environment: the parent's PGHOST, PGPORT, PGSERVICE, PGSERVICEFILE and PGHOSTADDR (each overrides or redirects PGHOST) leave no trace"},
	]
}

// An `open` step's address: a path or a web address of the app, nothing else, and on production only the app's origin.
cases: "an open step takes a path or a web address, never a file, and on production only the app's origin": {
	suite: "harness"
	steps: [
		{call: "harness.openHref", args: ["/play", "http://localhost:3000/", false], expect: "http://localhost:3000/play"},
		{call: "harness.openHref", args: ["https://other.example/x", "http://localhost:3000/", false], expect: "https://other.example/x", why: "at hand a link to another origin is a page like any"},
		{call: "harness.openHref", args: ["/play", "https://app.example/", true], expect: "https://app.example/play"},
		{call: "harness.openHref", args: ["file:///etc/hosts", "http://localhost:3000/", false], throws: "not an http", why: "never the runner's own files"},
		{call: "harness.openHref", args: ["https://other.example/x", "https://app.example/", true], throws: "only one a production scenario"},
		{call: "harness.openHref", args: ["//other.example/x", "https://app.example/", true], throws: "only one a production scenario", why: "a protocol-relative address is another origin too"},
	]
}

// A step's second flag (`with`, PRONTO-1688): it runs only where both flags are on, and each is asked in turn.
cases: "a step with a flag and a with flag runs only where both are on": {
	suite: "harness"
	steps: [
		{call: "harness.gate", args: [{flag: "a", with: "b"}, {place: "local"}], expect: {run: true, asked: ["a", "b"]}},
		{call: "harness.gate", args: [{flag: "a", with: "b"}, {place: "local", off: ["a"]}], expect: {run: false, asked: ["a"]}, why: "the first flag off: the second is never asked"},
		{call: "harness.gate", args: [{flag: "a", with: "b"}, {place: "local", off: ["b"]}], expect: {run: false, asked: ["a", "b"]}, why: "the second flag off alone skips the step"},
		{call: "harness.gate", args: [{on: "local", flag: "a", with: "b"}, {place: "production"}], expect: {run: false, asked: []}, why: "its place is asked first"},
	]
}
cases: "a flip's flag decides first, and the with flag still has to be on": {
	suite: "harness"
	steps: [
		{call: "harness.gate", args: [{flag: "a", with: "b"}, {place: "production", flip: "a"}], expect: {run: true, asked: ["b"]}},
		{call: "harness.gate", args: [{flag: "a", with: "b"}, {place: "production", flip: "a", off: ["b"]}], expect: {run: false, asked: ["b"]}, why: "a flip tests its own flag alone: the other is never forced on"},
	]
}

// A production scenario's one non-GET call: a flag's evaluation (an anonymous POST to /ofrep/v1/evaluate/flags/<name> with only its
// context), which reads and writes nothing; every other write stays barred (bsoneca/pronto#1600: a flip's check of an enabled flag).
cases: "a production scenario may evaluate a flag by POST and make no other write": {
	suite: "harness"
	steps: [
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/preview_pointer_lock", anon: true, body: {context: {}}, expect: {status: 200, json: {value: true}}}}]], expect: null, why: "an anonymous flag evaluation with its context is a read"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f", anon: true, expect: {status: 200}}}]], expect: null, why: "and needs no body"},
		{call: "harness.productionRefused", args: [[{http: {method: "GET", path: "/anything", anon: true, expect: {status: 200}}}]], expect: null, why: "a GET is as before"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/crud/rpc/billing_grant", anon: true, body: {context: {}}, expect: {status: 200}}}]], matches: "_writes", why: "any other POST is still a write"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f/../../crud/x", anon: true, expect: {status: 200}}}]], matches: "_writes", why: "a path that climbs out of the flag's is another POST"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f?x=1", anon: true, expect: {status: 200}}}]], matches: "_writes", why: "no query"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f", expect: {status: 200}}, by: "a"}]], matches: "_writes", why: "a signed-in evaluation is another session's"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f", anon: true, body: {context: {}, extra: 1}, expect: {status: 200}}}]], matches: "_writes", why: "nothing in the body but the context"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f", anon: true, headers: {authorization: "Bearer x"}, expect: {status: 200}}}]], matches: "_writes", why: "no header of its own"},
		{call: "harness.productionRefused", args: [[{http: {method: "PUT", path: "/ofrep/v1/evaluate/flags/f", anon: true, expect: {status: 200}}}]], matches: "_writes", why: "only POST"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f%2F..%2F..%2Fcrud%2Fx", anon: true, expect: {}}}]], matches: "_writes", why: "no encoded climb"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "https://x.example/ofrep/v1/evaluate/flags/f", anon: true, expect: {}}}]], matches: "_writes", why: "only the door's own path"},
		{call: "harness.productionRefused", args: [[{http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f", anon: true, body: "{}", expect: {}}}]], matches: "_writes", why: "the body is the context object, not text"},
	]
}

// PRONTO-419: a production scenario that signs in as no one may open a page and look at it; the runner's browser aborts what it writes.
cases: "a production scenario that signs in as no one may open a page and only look at it": {
	suite: "harness"
	steps: [
		{call: "harness.productionRefused", args: [[{by: "a", open: "/"}, {by: "a", attached: "#army-pick"}, {by: "a", see: "main"}, {by: "a", hidden: ".gone"}, {by: "a", count: {of: ".army", is: 11}}, {by: "a", text: {of: "h1", has: "x"}}, {by: "a", attr: {of: "a", name: "href", is: "/"}}, {by: "a", attrs: {of: "a", name: "href", are: ["/"]}}]], expect: null, why: "open and the looks"},
		{call: "harness.productionRefused", args: [[{by: "a", open: "/"}, {by: "a", click: "#army-pick"}]], matches: "_page", why: "a click is a gesture"},
		{call: "harness.productionRefused", args: [[{by: "a", fill: {in: "input", value: "x"}}]], matches: "_page", why: "so is a fill"},
		{call: "harness.productionRefused", args: [[{by: "a", signUp: true}]], matches: "_barred", why: "signing up is still barred"},
	]
}
// PRONTO-1297: the production rules hold a step at every level the schema allows (`together` and `any` run against production too).
cases: "a production scenario's write or barred step is refused nested in together or any, at every level": {
	suite: "harness"
	steps: [
		{call: "harness.productionRefused", args: [[{signIn: true}, {together: [{http: {method: "POST", path: "/crud/rpc/x", expect: {status: 200}}}]}]], matches: "_writes", why: "a POST inside together"},
		{call: "harness.productionRefused", args: [[{signIn: true}, {any: [{http: {method: "DELETE", path: "/crud/x", expect: {status: 200}}}]}]], matches: "_writes", why: "a DELETE inside any"},
		{call: "harness.productionRefused", args: [[{signIn: true}, {any: [{together: [{any: [{http: {method: "POST", path: "/crud/rpc/x", expect: {status: 200}}}]}]}]}]], matches: "_writes", why: "three levels down"},
		{call: "harness.productionRefused", args: [[{signIn: true}, {together: [{signUp: true}]}]], matches: "_barred", why: "a barred kind inside together"},
		{call: "harness.productionRefused", args: [[{signIn: true}, {any: [{together: [{pay: true}]}]}]], matches: "_barred", why: "and two levels down"},
		{call: "harness.productionRefused", args: [[{together: [{by: "a", signIn: true}, {by: "a", open: "/"}, {by: "a", click: "#buy"}]}]], matches: "_page", why: "a sign-in nested alone is not one the runner sees: the scenario stays anonymous, and a click is a gesture"},
		{call: "harness.productionRefused", args: [[{any: [{by: "a", signIn: true}, {by: "a", open: "/"}, {by: "a", click: "#buy"}]}]], matches: "_page", why: "and the same in any"},
		{call: "harness.productionRefused", args: [[{by: "a", signIn: true}, {together: [{by: "a", signIn: true}, {by: "a", open: "/"}, {by: "a", click: "#buy"}]}]], expect: null, why: "a nested sign-in beside a top-level one is allowed, as it was"},
		{call: "harness.productionRefused", args: [[{together: [{by: "a", open: "/"}, {by: "a", click: "#x"}]}]], matches: "_page", why: "a gesture nested, with no sign-in anywhere, is a gesture"},
		{call: "harness.productionRefused", args: [[{signIn: true}, {together: [{http: {method: "GET", path: "/x", expect: {status: 200}}}, {http: {method: "POST", path: "/ofrep/v1/evaluate/flags/f", anon: true, body: {context: {}}, expect: {status: 200}}}, {any: [{http: {method: "GET", path: "/y", expect: {status: 200}}}, {http: {method: "POST", path: "/ofrep/v1/evaluate/flags/g", anon: true, expect: {status: 200}}}]}]}]], expect: null, why: "nested reads and flag evaluations still pass"},
	]
}
// A flag as the flag server answers it (gate.ts's ofrepFlag): off from a FLAG_NOT_FOUND 404 and from DISABLED, the value from a 2xx, and a door that
// did not answer (an HTML 404, a 5xx, no body) throws rather than skip. And a run whose every flag was not found fails (flagsAllAbsent, PRONTO-1932).
cases: "a flag server's answers: not found and disabled are off, a door that did not answer is no answer, and a run with none of its flags fails": {
	suite: "harness"
	steps: [
		{call: "harness.ofrep", args: [404, {errorCode: "FLAG_NOT_FOUND"}], expect: "false", why: "the node lacks the flag"},
		{call: "harness.ofrep", args: [404, null], matches: "^threw 404 null", why: "an HTML 404 from a broken /ofrep is a door that did not answer"},
		{call: "harness.ofrep", args: [200, {value: true, reason: "STATIC"}], expect: "true"},
		{call: "harness.ofrep", args: [200, {value: false, reason: "STATIC"}], expect: "false"},
		{call: "harness.ofrep", args: [200, {value: true, reason: "DISABLED"}], expect: "false", why: "disabled is off whatever the value"},
		{call: "harness.ofrep", args: [500, {errorCode: "GENERAL"}], matches: "^threw", why: "a 5xx is no answer"},
		{call: "harness.ofrep", args: [200, null], matches: "^threw 200 null", why: "a body that is no JSON"},
		{call: "harness.ofrep", args: [404, {errorCode: "PARSE_ERROR"}], matches: "^threw", why: "only FLAG_NOT_FOUND is off"},
		{call: "harness.ofrep", args: [404, {error: "no route"}], matches: "^threw 404", why: "a 404 that does not name FLAG_NOT_FOUND"},
		{call: "harness.ofrep", args: [503, {key: "premium", errorCode: "FLAG_NOT_FOUND"}], matches: "^threw 503", why: "a 5xx is never an off, whatever its body says"},
		{call: "harness.ofrep", args: [503, {key: "premium", reason: "DISABLED"}], matches: "^threw 503", why: "nor is a DISABLED answered with a 5xx"},
		{call: "harness.ofrep", args: [502, null], matches: "^threw 502"},
		{call: "harness.ofrep", args: [200, {key: "premium", errorCode: "FLAG_NOT_FOUND"}], matches: "^threw 200", why: "FLAG_NOT_FOUND is a 404's answer"},
		{call: "harness.ofrep", args: [200, {key: "premium", value: "yes"}], matches: "^threw 200.*yes", why: "a value that is no boolean"},
		{call: "harness.ofrep", args: [401, {error: "no"}], matches: "^threw 401"},
		{call: "harness.ofrep", args: [200, {key: "premium", reason: "DISABLED"}], expect: "false", why: "flagd answers a disabled flag with no value: the flag's off"},
		{call: "harness.allAbsent", args: [["a", "b"], ["a", "b"], "local"], holds: {fail: true, say: "the flag server has none of the 2 flags this run asked for (a, b): it answers FLAG_NOT_FOUND for each, so the steps behind them were skipped and what they test was not shown. Load the app's flags into it"}, why: "a flag server with no flags loaded, at hand: the run fails"},
		{call: "harness.allAbsent", args: [["a"], ["a"], "local"], holds: {fail: true, say: "the flag server has none of the 1 flag this run asked for (a): it answers FLAG_NOT_FOUND for each, so the steps behind them were skipped and what they test was not shown. Load the app's flags into it"}, why: "a run that asked for one flag, not found, fails too"},
		{call: "harness.allAbsent", args: [["a", "b"], ["a", "b"], "deployed"], holds: {fail: false, say: "the flag server has none of the 2 flags this run asked for (a, b): it answers FLAG_NOT_FOUND for each, so the steps behind them were skipped and what they test was not shown. Load the app's flags into it"}, why: "a deployed address says it and keeps the verdict"},
		{call: "harness.allAbsent", args: [["a", "b"], ["a", "b"], "production"], holds: {fail: false, say: "the flag server has none of the 2 flags this run asked for (a, b): it answers FLAG_NOT_FOUND for each, so the steps behind them were skipped and what they test was not shown. Load the app's flags into it"}, why: "a release does not push a new flag: its production run is never failed for it"},
		{call: "harness.allAbsent", args: [["a", "b"], ["b"], "local"], expect: null, why: "one flag absent on a node stays off, as before"},
		{call: "harness.allAbsent", args: [["a", "b"], [], "local"], expect: null},
		{call: "harness.allAbsent", args: [[], [], "local"], expect: null, why: "a run that asked for no flag shows nothing wrong"},
	]
}
// The runner's own use of flagsAllAbsent, on a scratch app (tests/unit/harness.js declaredRunOutput, a gate run in a git app with its own HOME, whose server answers /ofrep/):
// the exit, the verdict file, the by-hand records of what ran green, and the line it says. `f` is a flag the loaded server has, `s` one only a server has (the door's client
// selector never serves it, so it is FLAG_NOT_FOUND there too).
_flagdEnv: {INTEGRATE_LOCAL_DRIVERS: "all", HOME: "$DIR/home", SCENARIOS_VERDICT: "$DIR/verdict.json"}
cases: "a run at hand whose flag server has none of its flags fails, writes no verdict and records nothing green": {
	suite: "harness"
	steps: [
		{call: "harness.declaredRunOutput", args: [["gated"], _flagdEnv, "", "empty"], holds: {exit: 1, verdict: null, records: []}, why: "the step behind `f` was skipped for an absent flag: exit 1, no verdict (release-cron's judge reads none as inconclusive), no green record"},
		{keep: "r"},
		{get: "flagsLine", matches: "^✗ the flag server has none of the 1 flag this run asked for \\(f\\)"},
	]
}
cases: "a run whose flag server has its flags runs, passes and records as before": {
	suite: "harness"
	steps: [
		{call: "harness.declaredRunOutput", args: [["gated"], _flagdEnv, "", "loaded"], holds: {exit: 0, verdict: {passed: 1, failed: 0}, records: ["gated."], flagsLine: ""}},
	]
}
cases: "a flag only a server has, asked through unless, is never found and skips nothing: the run is healthy": {
	suite: "harness"
	steps: [
		{call: "harness.declaredRunOutput", args: [["unlessOnly"], _flagdEnv, "", "loaded"], holds: {exit: 0, verdict: {passed: 1, failed: 0}, records: ["unlessOnly."], flagsLine: ""}, why: "the loaded server answers FLAG_NOT_FOUND for `s`, and the step ran: nothing was skipped"},
		{call: "harness.declaredRunOutput", args: [["unlessOnly"], _flagdEnv, "", "empty"], holds: {exit: 0, flagsLine: ""}, why: "an empty server asked only through unless passes: its steps did run"},
	]
}
cases: "a read-only production page's requests: reads pass, a write to /auth or /crud refuses the run, other writes are aborted and ignored": {
	suite: "harness"
	steps: [
		{call: "harness.sentOf", args: ["GET", true, "/crud/army_catalog"], expect: "pass"},
		{call: "harness.sentOf", args: ["POST", true, "/ofrep/v1/evaluate/flags/army_catalog_live"], expect: "pass", why: "a flag's anonymous evaluation is a read"},
		{call: "harness.sentOf", args: ["POST", true, "/ofrep/v1/evaluate/flags/f/../x"], expect: "abort"},
		{call: "harness.sentOf", args: ["POST", false, "/ofrep/v1/evaluate/flags/f"], expect: "abort", why: "only the app's own door"},
		{call: "harness.evaluated", args: ["", "{\"context\":{\"targetingKey\":\"k\"}}"], expect: "pass", why: "as #OfrepEvaluation: the context alone"},
		{call: "harness.evaluated", args: ["?x=1", null], expect: "abort", why: "no query"},
		{call: "harness.evaluated", args: ["", "{\"context\":{},\"extra\":1}"], expect: "abort", why: "nothing in the body but the context"},
		{call: "harness.evaluated", args: ["", "{\"context\":{\"a\":1}}"], expect: "abort", why: "and in it only the targetingKey"},
		{call: "harness.evaluated", args: ["", "nope"], expect: "abort", why: "a body that is not JSON"},
		{call: "harness.sentOf", args: ["POST", true, "/auth/guest"], expect: "refuse", why: "a page that boots a guest is no read"},
		{call: "harness.sentOf", args: ["PATCH", true, "/crud/player"], expect: "refuse"},
		{call: "harness.sentOf", args: ["POST", false, "/crud/player"], expect: "abort", why: "another origin's /crud is not the app's"},
		{call: "harness.sentOf", args: ["POST", true, "/beacon/analytics"], expect: "abort", why: "a beacon is aborted, never a failure"},
	]
}

// PRONTO-892 (Codex on bsoneca/pronto#1520): the browser's and the contexts' closes keep a finished close, a rejected one and a timeout apart,
// and the record, the verdict and the summary share one failed set.
cases: "a close that finished, one Playwright rejected and one that never answers are three different results": {
	suite: "harness"
	steps: [
		{call: "harness.closeOf", args: ["ok"], expect: {state: "closed"}},
		{call: "harness.closeOf", args: ["reject"], expect: {state: "rejected", error: "Target page, context or browser has been closed"}, why: "its first line, the rejection kept: it was once read as a close that finished"},
		{call: "harness.closeOf", args: ["never"], expect: {state: "timeout"}},
	]
}
cases: "a browser that did not close cleanly fails every scenario that ran and records none green, the record and the verdict sharing the set": {
	suite: "harness"
	steps: [
		{call: "harness.settled", args: [{ran: ["a", "b"], browser: {state: "closed"}}], expect: {failedAll: [], green: ["a", "b"]}},
		{call: "harness.settled", args: [{ran: ["a", "b"], browser: {state: "rejected", error: "boom"}}], expect: {failedAll: ["a", "b"], green: []}, why: "all assertions passed and the close was rejected: not a success, and the old green records of both go (the selector deletes those it is told failed)"},
		{call: "harness.settled", args: [{ran: ["a", "b"], browser: {state: "timeout"}}], expect: {failedAll: ["a", "b"], green: []}, why: "every affected id is in the set the record is given, not added after it"},
		{call: "harness.settled", args: [{ran: ["a", "b"], failed: ["b"], browser: {state: "closed"}}], expect: {failedAll: ["b"], green: ["a"]}},
		{call: "harness.settled", args: [{ran: ["a", "b"], pageErrorIds: ["a", "z"], pageErrors: ["x"], browser: {state: "closed"}}], expect: {failedAll: ["a"], green: []}, why: "a scenario whose page threw is failed, and a page error records no green"},
	]
}

// PRONTO-1290: scenarios that share a name never run at once, so two seekers at one clock cannot pair with each other's seeks.
cases: "scenarios sharing a name never overlap; disjoint ones still run together": {
	suite: "harness"
	steps: [
		{call: "harness.sharedRun", args: [[{id: "seek-a", shares: ["seek:5+0"], ms: 30}, {id: "seek-b", shares: ["seek:5+0"], ms: 30}, {id: "seek-c", shares: ["seek:3+2"], ms: 30}, {id: "plain", ms: 30}], 4], holds: {overlaps: ["plain+seek-a", "plain+seek-b", "plain+seek-c", "seek-a+seek-c", "seek-b+seek-c"]}, why: "seek-a and seek-b contend for the 5+0 clock and never meet; every other pair, the other clock's seeker and the one with no name included, ran together"},
		{call: "harness.sharedRun", args: [[{id: "a", shares: ["x"]}, {id: "b", shares: ["x"]}, {id: "c", shares: ["x"]}], 3], holds: {most: 1, order: ["a", "b", "c"]}, why: "width three, one name: one at a time, in the queue's order"},
	]
}
cases: "a held-back scenario lets the next free one run in its place, and the width stays full": {
	suite: "harness"
	steps: [
		{call: "harness.sharedRun", args: [[{id: "a", shares: ["x"], ms: 60}, {id: "b", shares: ["x"], ms: 10}, {id: "c", ms: 10}, {id: "d", ms: 10}], 2], holds: {order: ["a", "c", "d", "b"], most: 2}, why: "b waits for a's name, so c and d take the second place in turn instead of the slot standing empty"},
	]
}
// PRONTO-3015: a run never has more scenarios going than its slot's claim pays for.
cases: "the runner's lanes never weigh more than the claim": {
	suite: "harness"
	steps: [
		{call: "harness.lanes", args: [6, 1, 1, 3], expect: 3, why: "a rehearsal's 6 less its stack's 1 pays for five lanes of 1: the app's three"},
		{call: "harness.lanes", args: [3, 1, 1, 3], expect: 2, why: "a gate's 3 pays for two lanes, not the app's three"},
		{call: "harness.lanes", args: [2, 1, 1, 3], expect: 1, why: "the Premium lane's claim of 2 carries one lane"},
		{call: "harness.lanes", args: [1, 1, 1, 3], expect: 1, why: "never none: a claim that is all stack still runs one"},
		{call: "harness.lanes", args: [20, 1, 1, 3], expect: 3, why: "a claim never raises the app's own parallel"},
		{call: "harness.lanes", args: [null, 1, 1, 3], expect: 3, why: "no claim (a hand run outside the pool): the app's parallel stands"},
	]
}
cases: "a claim tells its command the weight it holds, a nested one says nothing": {
	suite: "harness"
	steps: [
		{call: "harness.claimEnv", args: [6], expect: {STACK_CLAIM_WEIGHT: "6"}, why: "a stack's claim, and a --weight job's, hand the command their weight"},
		{call: "harness.claimEnv", args: [0.5], expect: {STACK_CLAIM_WEIGHT: "0.5"}, why: "a launch's half weight"},
		{call: "harness.claimEnv", args: [0], expect: {}, why: "a nested claim weighs none: it must not overwrite its holder's weight with 0"},
	]
}
cases: "a scenario that throws rejects the run, as before": {
	suite: "harness"
	steps: [
		{call: "harness.sharedRunThrows", expect: "boom"},
	]
}

cases: "a scenario names what it shares: a few plain names, never a space or a path": {
	suite: "harness"
	steps: [
		{call: "harness.sharesRefused", args: [["seek:5+0", "seek:3+2"]], expect: null, why: "a lobby clock is named seek:<base>+<increment>"},
		{call: "harness.sharesRefused", args: [[]], expect: null},
		{call: "harness.sharesRefused", args: [["seek 5+0"]], matches: "shares", why: "a name with a space was accepted"},
		{call: "harness.sharesRefused", args: [[5]], matches: "shares", why: "a name is a string"},
	]
}

// The schema guard of tests/lint.ts (PRONTO-2395): a pgroll migration the live release applied is what that release held.
cases: "a pgroll migration the live release applied and the tree holds with other bytes is edited, one new since or unchanged is not": {
	suite: "harness"
	steps: [
		{call: "harness.editedApplied", args: [{"33_billing_trial": "a", "34_army_table": "b"}, {"33_billing_trial": "a2", "34_army_table": "b", "50_new": "c"}], expect: ["33_billing_trial"]},
		{call: "harness.editedApplied", args: [{"33_billing_trial": "a"}, {"50_new": "c"}], expect: [], why: "a migration the tree no longer holds is no edit; this guard is not the order guard"},
	]
}
cases: "the pgroll sources are read from the COPY lines of the generated Dockerfile.migrate": {
	suite: "harness"
	steps: [
		{call: "harness.migrationSources", args: ["FROM x\nCOPY services/database/pgroll/16_analysis.json /pgroll/16_analysis.json\nCOPY a.sh /migrate.sh\n"], expect: [["16_analysis", "services/database/pgroll/16_analysis.json"]]},
	]
}

_inlineDockerfile: "FROM x\nCOPY <<'PGROLL' /pgroll/34_army_table.json\n{\"operations\":[{\"sql\":{\"up\":\"SELECT 1;\"}}]}\nPGROLL\nCOPY <<'PGROLL' /pgroll/35_trophies.json\n{\"operations\":[\n  {\"sql\": {\"up\": \"SELECT 2;\"}}\n]}\nPGROLL\nCOPY a.sh /migrate.sh\nCOPY services/database/pgroll/36_x.json /pgroll/36_x.json\n"
cases: "a migration a release carries inline is read as data: the guard sees an edit of 34, and a key's order or a space is none": {
	suite: "harness"
	steps: [
		{call: "harness.inlineBodies", args: [_inlineDockerfile], expect: [
			["34_army_table", "{\"operations\":[{\"sql\":{\"up\":\"SELECT 1;\"}}]}"],
			["35_trophies", "{\"operations\":[\n  {\"sql\": {\"up\": \"SELECT 2;\"}}\n]}"],
		], why: "the heredoc's body, not the `<<'PGROLL'` word; the file-COPY form (36_x) is the other reader's"},
		{call: "harness.editedBodies", args: [{"34_army_table": "{\"operations\":[{\"sql\":{\"up\":\"SELECT 1;\"}}]}", "35_trophies": "{\"operations\":[{\"sql\":{\"up\":\"SELECT 2;\"}}]}"}, {"34_army_table": "{\"operations\":[{\"sql\":{\"up\":\"SELECT 1; SELECT 9;\"}}]}", "35_trophies": "{\"operations\": [ {\"sql\": {\"up\": \"SELECT 2;\"}} ]}"}], expect: ["34_army_table"], why: "an edited body is found, the same JSON spaced differently is not"},
	]
}
cases: "a reordered key is no edit at any depth, a changed value is": {
	suite: "harness"
	steps: [
		{call: "harness.editedKeys", args: [{"34_a": "{\"b\":1,\"a\":{\"y\":[{\"q\":1,\"p\":2}],\"x\":0}}"}, {"34_a": "{\"a\":{\"x\":0,\"y\":[{\"p\":2,\"q\":1}]},\"b\":1}"}], expect: [], why: "the same object with every key reordered, nested ones and those inside an array too"},
		{call: "harness.editedKeys", args: [{"34_a": "{\"b\":1,\"a\":{\"y\":[{\"q\":1,\"p\":2}]}}"}, {"34_a": "{\"a\":{\"y\":[{\"p\":2,\"q\":3}]},\"b\":1}"}], expect: ["34_a"], why: "reordered and one nested value changed is still an edit"},
		{call: "harness.editedKeys", args: [{"34_a": "[{\"a\":1},{\"b\":2}]"}, {"34_a": "[{\"b\":2},{\"a\":1}]"}], expect: ["34_a"], why: "an array's order is data: only an object's keys are unordered"},
	]
}
cases: "a migration name already applied is not read again from a live commit": {
	suite: "harness"
	steps: [
		{call: "harness.bytesRead", args: ["COPY AGENTS.md /pgroll/10_a.json\nCOPY README.md /pgroll/11_b.json\n", []], expect: ["10_a", "11_b"], why: "with nothing applied both are read"},
		{call: "harness.bytesRead", args: ["COPY AGENTS.md /pgroll/10_a.json\nCOPY README.md /pgroll/11_b.json\n", ["10_a"]], expect: ["11_b"], why: "10_a is in applied: its file exists and is not read"},
		{call: "harness.bytesRead", args: ["COPY <<'P' /pgroll/12_c.json\n{}\nP\nCOPY <<'P' /pgroll/13_d.json\n{}\nP\n", ["12_c"]], expect: ["13_d"], why: "an inline body already applied is left out too"},
	]
}

// PRONTO-740: a known gap excuses only the failure it names (its step, the text of its error); it is honoured at hand only; a pass of it fails and is
// never run again for the flake report; a page error still blocks; a gap that names no step or says nothing fails the load.
_f58: "✗ guest (12s) at step 58: {\"by\":\"guest\",\"http\":{\"path\":\"/blob-claim/x\"}}\n  POST /x answered 204"
cases: "a known gap excuses a failure of its step with its error text, and no other failure, and a pass of it fails": {
	suite: "harness"
	steps: [
		{call: "harness.gap", args: [{why: "PRONTO-1 ask", step: 58, matches: "answered 204"}, _f58], expect: {kind: "known", why: "PRONTO-1 ask"}},
		{call: "harness.gap", args: [{why: "PRONTO-1 ask", step: 3, matches: "answered 204"}, _f58], expect: {kind: "blocks", reason: "it failed at step 58, the known gap (PRONTO-1 ask) is step 3"}, why: "another step of the scenario failed: that blocks"},
		{call: "harness.gap", args: [{why: "PRONTO-1 ask", step: 58, matches: "answered 500"}, _f58], expect: {kind: "blocks", reason: "its error does not match the known gap's text /answered 500/ (PRONTO-1 ask)"}, why: "the step failed another way"},
		{call: "harness.gap", args: [{why: "PRONTO-1 ask", step: 58, matches: "blob-claim"}, _f58], expect: {kind: "blocks", reason: "its error does not match the known gap's text /blob-claim/ (PRONTO-1 ask)"}, why: "the text is read from the error lines, not the first line, where the step's own JSON names its path"},
		{call: "harness.gap", args: [{why: "PRONTO-1 ask", step: 58, matches: "answered 204"}, "the page threw\n  answered 204"], expect: {kind: "blocks", reason: "its failure names no step, so it is no known gap (PRONTO-1 ask)"}, why: "a failure with no step is never a gap"},
		{call: "harness.gap", args: [{why: "PRONTO-1 ask", step: 58, matches: "answered 204"}, null], expect: {kind: "closed", reason: "its known gap is closed (PRONTO-1 ask): remove knownGap"}, why: "a strict xfail: it passes, so the line goes"},
		{call: "harness.gap", args: [null, _f58], expect: {kind: "none"}},
		{call: "harness.gap", args: [{why: "PRONTO-1 ask", step: 58, matches: "answered 204"}, _f58, false], expect: {kind: "none"}, why: "not honoured: a failure is a failure"},
		{call: "harness.honoured", args: [false, false], expect: true, why: "at hand"},
		{call: "harness.honoured", args: [true, false], expect: false, why: "never on production"},
		{call: "harness.honoured", args: [false, true], expect: false, why: "nor on a deployed app"},
		{call: "harness.split", args: [["a", "b", "c"], ["a", "b"], ["b"]], expect: {blocking: ["b", "c"], knownGaps: ["a"]}, why: "a page error keeps its scenario blocking"},
		{call: "harness.flakeable", args: [["a", "b", "c", "d"], ["a"], ["b"]], expect: ["c", "d"], why: "neither a known gap nor a closed one is run again for the flake report"},
		{call: "harness.gapChecked", args: ["s", {why: "PRONTO-1 ask", step: 2, matches: "answered 200"}], expect: "ok"},
		{call: "harness.gapChecked", args: ["s", {why: "PRONTO-1 ask", matches: "answered 200"}], expect: "scenario s: knownGap needs why, step and matches"},
		{call: "harness.gapChecked", args: ["s", {why: "PRONTO-1 ask", step: 2}], expect: "scenario s: knownGap needs why, step and matches"},
		{call: "harness.gapChecked", args: ["s", {why: "PRONTO-1 ask", step: 2, matches: "("}], expect: "scenario s: knownGap.matches is not a regular expression: Invalid regular expression: /(/: Unterminated group", why: "an invalid regex fails the load, naming the scenario"},
		{call: "harness.gapChecked", args: ["s", {why: "PRONTO-1 ask", step: 2, matches: ".*"}], expect: "scenario s: knownGap.matches /.*/ matches the empty text or \"x\": it must name the failure's own text"},
		{call: "harness.gapChecked", args: ["s", {why: "PRONTO-1 ask", step: 2, matches: "x|y"}], expect: "scenario s: knownGap.matches /x|y/ matches the empty text or \"x\": it must name the failure's own text"},
		{call: "harness.verdictOf", args: [{passed: 1, cached: 0, byOtherLane: 0, skipped: 0, failed: 0, failedIds: [], knownGaps: ["a"]}], expect: {passed: 1, cached: 0, byOtherLane: 0, skipped: 0, failed: 0, failedIds: [], knownGaps: ["a"]}},
		{call: "harness.verdictOf", args: [{passed: 1, cached: 0, byOtherLane: 0, skipped: 0, failed: 0, failedIds: []}], expect: {passed: 1, cached: 0, byOtherLane: 0, skipped: 0, failed: 0, failedIds: [], knownGaps: []}, why: "a verdict from before known gaps has none"},
	]
}

// PRONTO-3814: a drawn scenario is left out only where it needs a GPU, the browser draws in software and the policy says skip; any other env runs, and no probe means no skip.
cases: "a GPU-needing scenario is skipped only on a software browser under the skip policy": {
	suite: "harness"
	steps: [
		{call: "harness.gpuPolicyOf", args: ["skip"], expect: "skip"},
		{call: "harness.gpuPolicyOf", args: [null], expect: "run", why: "no env: the run goes on"},
		{call: "harness.gpuPolicyOf", args: ["yes"], expect: "run", why: "only \"skip\" skips"},
		{call: "harness.gpuOf", args: [true, true, "SwiftShader", "skip"], expect: {kind: "skip", why: "needs a GPU; this browser draws in software (SwiftShader)"}},
		{call: "harness.gpuOf", args: [true, true, "SwiftShader", "run"], expect: {kind: "run"}, why: "the policy runs it anyway"},
		{call: "harness.gpuOf", args: [true, false, "Apple M2", "skip"], expect: {kind: "run"}, why: "the browser draws in hardware"},
		{call: "harness.gpuOf", args: [false, true, "SwiftShader", "skip"], expect: {kind: "run"}, why: "the scenario does not need a GPU"},
		{call: "harness.gpuOf", args: [true, null, "", "skip"], expect: {kind: "run"}, why: "no probe ran"},
	]
}
// PRONTO-740: a stack's test rows are written only to this machine's own stack, run under a slot (at its own port) or a local sayt, and never to production.
cases: "stackReady is given only this machine's own stack: a loopback door at its slot's port, or a local run, never production, and a refusal says why": {
	suite: "harness"
	steps: [
		{call: "harness.target", args: ["https://localhost:33166/", {STACK_SLOT: "2"}], expect: {target: {url: "https://localhost:33166", host: "localhost:33166"}}},
		{call: "harness.target", args: ["https://localhost:16866/", {STACK_SLOT: "2", STACK_PORT_BASE: "16766"}], expect: {target: {url: "https://localhost:16866", host: "localhost:16866"}}, why: "the slot's range from the configured base"},
		{call: "harness.target", args: ["https://localhost:33066", {STACK_SLOT: "2"}], expect: {why: "port 33066 is not slot 2's (33100-33199)"}, why: "another slot's stack is not this one's"},
		{call: "harness.target", args: ["https://localhost:9", {STACK_SLOT: "2", CADDY_DOOR_PORT: "9"}], expect: {target: {url: "https://localhost:9", host: "localhost:9"}}, why: "the door the slot named"},
		{call: "harness.target", args: ["https://127.0.0.1:8443", {SAYT_PLATFORM: "local"}], expect: {target: {url: "https://127.0.0.1:8443", host: "127.0.0.1:8443"}}},
		{call: "harness.target", args: ["https://127.0.0.1:8443", {SAYT_PLATFORM: "host"}], expect: {target: {url: "https://127.0.0.1:8443", host: "127.0.0.1:8443"}}},
		{call: "harness.target", args: ["https://[::1]:8443", {SAYT_PLATFORM: "local"}], expect: {target: {url: "https://[::1]:8443", host: "[::1]:8443"}}},
		{call: "harness.target", args: ["https://localhost:33066", {}], expect: {why: "no STACK_SLOT (tests/slot.ts) and SAYT_PLATFORM is not local or host: not a stack of ours"}},
		{call: "harness.target", args: ["https://localhost:33066", {SAYT_PLATFORM: "ci"}], expect: {why: "no STACK_SLOT (tests/slot.ts) and SAYT_PLATFORM is not local or host: not a stack of ours"}},
		{call: "harness.target", args: ["https://rc.example.com", {STACK_SLOT: "2"}], expect: {why: "rc.example.com is not this machine's loopback"}, why: "a named host is no loopback, whatever the env"},
		{call: "harness.target", args: ["https://localhost.evil.com", {STACK_SLOT: "2"}], expect: {why: "localhost.evil.com is not this machine's loopback"}},
		{call: "harness.target", args: ["https://localhost:33166", {STACK_SLOT: "2"}, true], expect: {why: "this is production"}, why: "never on production"},
		{call: "harness.target", args: ["not a url", {STACK_SLOT: "2"}], expect: {why: "not a url is no address"}},
	]
}
// PRONTO-740: a guest's sign-up is the register button where the strip draws one, else the chip, the passkey way and the go button, each named.
cases: "the sign-up's presses follow what the strip draws, and each is named": {
	suite: "harness"
	steps: [
		{call: "harness.presses", args: [true], expect: [{name: "the register button", selector: "body > nav .shell-register"}]},
		{call: "harness.presses", args: [false], expect: [
			{name: "the sign-in chip", selector: "body > nav .shell-signin"},
			{name: "the passkey way", selector: "body > nav .shell-passkey:not([hidden])"},
			{name: "the passkey step's go button", selector: "body > nav .shell-passkey-form .shell-passkey-go:not([disabled]):not([aria-disabled=\"true\"])"},
		], why: "the go button is waited for until it is enabled"},
	]
}

// PRONTO-740: omnishell 0.40's commitGuest replaces the strip's `.shell-me` with the open step (shell.js:602); the presses are made again.
cases: "a sign-up whose open step is removed presses again, and a step that never comes is named": {
	suite: "harness"
	steps: [
		{call: "harness.signedUp", args: [{}], expect: {presses: ["chip", "way", "go"]}, why: "the step stays: pressed once each"},
		{call: "harness.signedUp", args: [{lost: 1}], expect: {presses: ["chip", "way", "chip", "way", "go"]}, why: "the panel closed after the way: the chip and the way are pressed again"},
		{call: "harness.signedUp", args: [{lost: 2}], expect: {presses: ["chip", "way", "chip", "way", "chip", "way", "go"]}, why: "and again, until the step stays"},
		{call: "harness.signedUp", args: [{goFails: 1}], expect: {presses: ["chip", "way", "go", "go"]}, why: "a go press that did not run is made again, not taken as done"},
		{call: "harness.signedUp", args: [{hasRegister: true, registerFails: true}], expect: {error: "sign-up: the register button (body > nav .shell-register): the press did not run", presses: ["register"]}, why: "and the register button's failure is named"},
		{call: "harness.signedUp", args: [{doneAfter: 2}], expect: {presses: ["chip", "way"]}, why: "a sign-up the strip says is made is not pressed again"},
		{call: "harness.signedUp", args: [{goFirst: true, goFails: 1}], expect: {presses: ["go", "go"]}, why: "a go press that fails before any chip press is retried, and no chip press is called a re-press"},
		{call: "harness.signedUp", args: [{goFirst: true, goFails: 99, deadline: 200}], expect: {error: "sign-up: the passkey step's go button (body > nav .shell-passkey-form .shell-passkey-go:not([disabled]):not([aria-disabled=\"true\"])): not present before the deadline; the passkey step's go button was present at +0.0s, but its press did not run", presses: ["go"]}, why: "the failed press is in the error"},
		{call: "harness.signedUp", args: [{doneAfter: 0}], expect: {presses: ["chip"]}, why: "an account already there: the chip is pressed once, and nothing after it"},
		{call: "harness.signedUp", args: [{auth: "anonymous"}], expect: {presses: ["chip", "way", "go"]}, why: "an anonymous strip is not a made sign-up: the presses go on to the go button"},
		{call: "harness.signedUp", args: [{auth: "guest"}], expect: {presses: ["chip", "way", "go"]}, why: "nor is a guest's"},
		{call: "harness.signedUp", args: [{lost: 1, personAt: 1000}], expect: {presses: ["chip", "way"]}, why: "the panel lost and the account there later: no chip press again"},
		{call: "harness.signedUp", args: [{hasRegister: true}], expect: {presses: ["register"]}, why: "before 0.37, the register button once"},
		{call: "harness.signedUp", args: [{never: true, deadline: 12000}], expect: {error: "sign-up: the passkey step's go button (body > nav .shell-passkey-form .shell-passkey-go:not([disabled]):not([aria-disabled=\"true\"])): not present before the deadline; pressed the sign-in chip +0.0s; pressed the passkey way +0.3s; re-pressed the passkey way +3.3s (the step was gone); re-pressed the passkey way +6.3s (the step was gone); re-pressed the passkey way +9.3s (the step was gone)", presses: ["chip", "way", "way", "way", "way"]}, why: "a step that never comes fails at the deadline and says which presses were made"},
	]
}

cases: "only a person's strip is a made sign-up": {
	suite: "harness"
	steps: [
		{call: "harness.personOf", args: [null], expect: false, why: "before the page boots there is no data-auth"},
		{call: "harness.personOf", args: ["anonymous"], expect: false},
		{call: "harness.personOf", args: ["guest"], expect: false},
		{call: "harness.personOf", args: ["user"], expect: true},
		{call: "harness.personOf", args: [null, true], expect: true, why: "or the person's chip is in the strip"},
		{call: "harness.personOf", args: ["guest", true], expect: true},
	]
}

cases: "a sign-up fills a name of its own before the go press, a different one each time": {
	suite: "harness"
	steps: [
		{call: "harness.signedUp", args: [{probe: true}], expect: {presses: ["chip", "way", "go"], filledBeforeGo: true, fillCount: 1, same: true}, why: "the field is filled, and before the go press"},
		{call: "harness.signedUp", args: [{probe: true, lostAfterFill: 1}], expect: {presses: ["chip", "way", "go", "chip", "way", "go"], filledBeforeGo: true, fillCount: 2, same: true}, why: "the step lost after the fill: chip and way pressed again, and the same name filled again"},
		{call: "harness.signedUp", args: [{probe: true, fillFails: 2}], expect: {presses: ["chip", "way", "go"], filledBeforeGo: true, fillCount: 3, same: true}, why: "a fill that fails is tried again, and go is not pressed on an empty field"},
		{call: "harness.names", args: [], expect: {shape: true, differ: true}, why: "the actor and four base-36 characters, and another for the next sign-up"},
		{call: "harness.signedUp", args: [{probe: true, goFails: 1, goFirst: true}], expect: {presses: ["go", "go"], filledBeforeGo: true, fillCount: 2, same: true}, why: "the same name goes into the retry"},
	]
}
cases: "the other pool's ordinary weight is capped at the budget less the release lane, so heavy gate load still admits a release (PRONTO-2701)": {
	suite: "harness"
	steps: [
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 41, text: "41 6", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 42, text: "42 6", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 43, text: "43 6", written: 999995000, alive: true, started: 999994000, what: "x"}], 501, 1000000000, 12, 1000000000, 0, 7], expect: {held: 7, ahead: 0}, why: "gates holding 18 count for 7 at most: budget 15 less the lane of 8"},
		{call: "harness.admits", args: [7, 8, 0, 15], expect: true, why: "a release of 8 (a rehearsal and its Premium lane) is admitted beside the capped 7 however many gates run: releases and PR queues never wait on each other"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 44, text: "44 4", written: 999995000, alive: true, started: 999994000, what: "x"}], 501, 1000000000, 12, 1000000000, 0, 7], expect: {held: 4, ahead: 0}, why: "below the cap the gates count as they weigh"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 51, text: "51 6", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 52, text: "52 6", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 53, text: "53 6", written: 999995000, alive: true, started: 999994000, what: "x"}], 501, 1000000000, 12, 1000000000, 0, 5], expect: {held: 5, ahead: 0}, why: "for a release of weight 10 the cap is the budget less 10: 5, whatever the gates hold"},
		{call: "harness.admits", args: [5, 10, 0, 15], expect: true, why: "Studio's weight-10 rehearsal is admitted beside gates holding 18 (counted 5): 15 of 15"},
		{call: "harness.admits", args: [7, 10, 0, 15], expect: false, why: "with the lane's cap alone (7) it would not fit (17 of 15): the cap follows the release's weight"},
	]
}
cases: "a release counts the other pool's ordinary claims too, so Studio's rehearsal waits for bruno's gates, and a bare ticket reserves nothing (PRONTO-2701)": {
	suite: "harness"
	steps: [
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 21, text: "21 4", written: 999995000, alive: true, started: 999994000, what: "x"}], 501, 1000000000, 12, 1000000000], expect: {held: 4, ahead: 0}, why: "a gate of weight 4 in bruno's pool, not marked release, is held weight for Studio's release"},
		{call: "harness.admits", args: [4, 10, 0, 15], expect: true, why: "with the gate counted, Studio's weight-10 rehearsal still fits (14 of 15)"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 21, text: "21 4", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 22, text: "22 6", written: 999995000, alive: true, started: 999994000, what: "x"}], 501, 1000000000, 12, 1000000000], expect: {held: 10, ahead: 0}, why: "a second gate of 6 makes 10: a rehearsal of 10 then does not fit"},
		{call: "harness.admits", args: [10, 10, 0, 15], expect: false, why: "Studio's weight-10 rehearsal waits for gates holding 10 (20 of 15)"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: true, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 31, text: "4", written: 999990000, alive: true, started: 999980000, what: "x"}], 501, 1000000000, 12, 1000000000], expect: {held: 0, ahead: 0}, why: "an ordinary ticket waiting in the other pool reserves no room: only release tickets are ahead"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 501, dirMode: 493, fileKind: "file", fileUid: 501, fileMode: 420, pid: 23, text: "23 4", written: 999995000, alive: true, started: 999994000, what: "x"}], 502, 1000000000, 12, 1000000000], expect: {held: 0, ahead: 0}, why: "a record of another uid than the pool's is no weight"},
	]
}
cases: "a release counts every live release of another pool against the budget, and releases that fit run side by side (PRONTO-2693)": {
	suite: "harness"
	steps: [
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 11, text: "11 6 prio=release", written: 999995000, alive: true, started: 999994000, what: "x"}], 502, 1000000000, 12, 1000000000], expect: {held: 6, ahead: 0}, why: "Bonk Chess's weight-6 release holds in its pool"},
		{call: "harness.admits", args: [6, 6, 0, 15], expect: true, why: "a second release of weight 6 fits beside it (12 of 15): both are admitted"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 12, text: "12 10 prio=release", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 18, text: "18 6 prio=release", written: 999995000, alive: true, started: 999994000, what: "x"}], 502, 1000000000, 12, 1000000000], expect: {held: 16, ahead: 0}, why: "the rehearsal of weight 10 and a release of 6 hold: 16 of 15 (an oversized pair is counted whole)"},
		{call: "harness.admits", args: [10, 6, 0, 15], expect: false, why: "a release of 6 behind Studio's rehearsal of 10 does not fit (16 of 15): it waits, it is not refused"},
		{call: "harness.admits", args: [0, 6, 10, 15], expect: false, why: "nor one behind an older foreign ticket of 10: the younger waits"},
		{call: "harness.admits", args: [0, 10, 6, 15], expect: false, why: "the other way round: a rehearsal of 10 behind a ticket of 6 waits too (16 of 15)"},
		{call: "harness.admits", args: [0, 10, 0, 15], expect: true, why: "and is admitted once the other release is gone"},
	]
}
cases: "a foreign release's tickets reserve room by age, a dual ticket counts once, and no PR claim or dead release counts (PRONTO-2693)": {
	suite: "harness"
	steps: [
		{call: "harness.foreignReleaseLoad", args: [[{ticket: true, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 13, text: "6 prio=release x", written: 999997000, alive: true, started: 999996000, what: "x"}, {ticket: true, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 14, text: "6 prio=release x", written: 999999000, alive: true, started: 999998000, what: "x"}], 502, 1000000000, 12, 999998000], expect: {held: 0, ahead: 6}, why: "the ticket asked before ours reserves 6; the one asked after reserves nothing: the older release goes first"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 11, text: "11 6 prio=release", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: true, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 11, text: "6 prio=release x", written: 999997000, alive: true, started: 999996000, what: "x"}, {ticket: true, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 11, text: "6 prio=release x", written: 999997000, alive: true, started: 999996000, what: "x"}], 502, 1000000000, 12, 1000000000], expect: {held: 6, ahead: 0}, why: "a release's ticket and its record are one release, and a release that already holds is no longer ahead"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 15, text: "15 4 prio=normal", written: 999995000, alive: true, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 16, text: "16 6 prio=release", written: 999995000, alive: false, started: 999994000, what: "x"}, {ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 0, fileMode: 420, pid: 17, text: "17 6 prio=release", written: 999995000, alive: true, started: 999994000, what: "x"}], 502, 1000000000, 12, 1000000000], expect: {held: 4, ahead: 0}, why: "a live ordinary claim of the pool is held weight for a release (PRONTO-2701), a PR claim waits on nothing there; a dead release and an untrusted record take nothing: releases and PR queues never wait on each other"},
		{call: "harness.admitsCores", args: [false, 4, 6, 0, 15, false, false, false, false], expect: true, why: "a PR claim beside a release is still admitted by its own pool's room: it never reads the other pool's releases"},
	]
}
cases: "two tickets of different pools asked in the same millisecond: exactly one waits, by pid (PRONTO-2693)": {
	suite: "harness"
	steps: [
		{call: "harness.foreignReleaseLoad", args: [[{ticket: true, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 300, text: "6 prio=release x", written: 1000000000, alive: true, started: 999999000, what: "x"}], 502, 1000000000, 12, 1000000000, 200], expect: {held: 0, ahead: 0}, why: "the other ticket has the higher pid: it waits for ours, ours reserves nothing for it"},
		{call: "harness.foreignReleaseLoad", args: [[{ticket: true, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 100, text: "6 prio=release x", written: 1000000000, alive: true, started: 999999000, what: "x"}], 502, 1000000000, 12, 1000000000, 200], expect: {held: 0, ahead: 6}, why: "its pid is the lower: ours waits for it"},
	]
}
cases: "a foreign release record older than the hours cap counts for nothing (PRONTO-2693)": {
	suite: "harness"
	steps: [
		{call: "harness.foreignReleaseLoad", args: [[{ticket: false, dirKind: "dir", dirUid: 502, dirMode: 493, fileKind: "file", fileUid: 502, fileMode: 420, pid: 11, text: "11 6 prio=release", written: 1000000000, alive: true, started: 999999000, what: "x"}], 502, 1050000000, 12, 1050000000], expect: {held: 0, ahead: 0}, why: "written about 13.9 h before: a stale release stops holding"},
	]
}

cases: "SLOW=0 turns slowing off, as tests/slow.ts's header says, and a bad SLOW still throws (PRONTO-1092)": {
	suite: "harness"
	steps: [
		{call: "harness.slowOf", args: [null], expect: {threw: false, slow: "", gate: false}, why: "unset: nothing slowed, outside the local gate"},
		{call: "harness.slowOf", args: ["0"], expect: {threw: false, slow: "", gate: false}, why: "SLOW=0 is off, not an error"},
		{call: "harness.slowOf", args: ["1"], expect: {threw: false, slow: "a CPU 4 times slower and 300 ms on every request", gate: false}},
		{call: "harness.slowOf", args: ["2,50"], expect: {threw: false, slow: "a CPU 2 times slower and 50 ms on every request", gate: false}},
		{call: "harness.slowOf", args: ["0.5"], expect: {threw: true, said: true}, why: "a CPU factor under 1 is still refused"},
		{call: "harness.slowOf", args: ["x"], expect: {threw: true, said: true}},
		{call: "harness.slowOf", args: ["Infinity,0"], expect: {threw: true, said: true}, why: "the pair is two finite numbers"},
		{call: "harness.slowOf", args: ["1,2,3"], expect: {threw: true, said: true}, why: "exactly two"},
		{call: "harness.slowOf", args: ["2,"], expect: {threw: true, said: true}, why: "a missing latency is no zero"},
	]
}
cases: "the local gate (INTEGRATE_LOCAL_DRIVERS=all, from tests/scenarios.ts) slows an unset SLOW as the release's gate does, and SLOW=0 turns that off (PRONTO-1092)": {
	suite: "harness"
	steps: [
		{call: "harness.slowOf", args: [null, true], expect: {threw: false, slow: "a CPU 4 times slower and 300 ms on every request", gate: true}, why: "unset in the local gate: slowed, and a gate"},
		{call: "harness.slowOf", args: ["0", true], expect: {threw: false, slow: "", gate: false}, why: "SLOW=0 in the local gate: off, no throw"},
		{call: "harness.slowOf", args: ["", true], expect: {threw: false, slow: "", gate: false}, why: "an empty SLOW is off too"},
	]
}

// pronto 1.34 moved what lint reads: the build graph (bayt.json -> .pronto/bayt/project.json and targets/*.json) and the database's SQL
// (services/database/migrations -> .pronto/database/migrations, each raw migration staying at its src). tests/lint.ts is one file for every
// app, so it holds both: an app is on the new layout when .pronto/manifest.json lists a file under a moved folder.
_layManifest: json.Marshal({written: [".pronto/bayt/project.json", ".pronto/bayt/targets/integrate.json", ".pronto/database/migrations/005_create_tables.sql"]})
_layRows: "CREATE FUNCTION public.f() RETURNS TABLE (a int) AS $$ SELECT 1 $$ LANGUAGE sql;\n"
_layDropped: "DROP FUNCTION IF EXISTS public.f;\n" + _layRows

cases: "the replay check reads services/database/migrations on the old layout and .pronto/database/migrations, with each raw migration's src, on the new": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["schema", {"services/database/migrations/005_create_tables.sql": _layRows}], expect: {code: 1, out: "", err: "lint schema: 1 problem(s)|  services/database/migrations/005_create_tables.sql: public.f returns rows and is created without a DROP FUNCTION IF EXISTS before it"}, why: "the old layout, as it always was"},
		{call: "harness.lintIn", args: ["schema", {"services/database/migrations/005_create_tables.sql": _layDropped}], expect: {code: 0, out: "lint schema: ok", err: ""}},
		{call: "harness.lintIn", args: ["schema", {".pronto/manifest.json": _layManifest, ".pronto/database/migrations/005_create_tables.sql": _layRows}], expect: {code: 1, out: "", err: "lint schema: 1 problem(s)|  .pronto/database/migrations/005_create_tables.sql: public.f returns rows and is created without a DROP FUNCTION IF EXISTS before it"}, why: "the emitted baseline is replayed where pronto 1.34 writes it"},
		{call: "harness.lintIn", args: ["schema", {".pronto/manifest.json": _layManifest, ".pronto/database/migrations/005_create_tables.sql": _layDropped, ".pronto/check-inputs.json": json.Marshal({rawMigrations: [{name: "680_flags.sql", src: "flags/680_flags.sql"}]}), "flags/680_flags.sql": _layRows}], expect: {code: 1, out: "", err: "lint schema: 1 problem(s)|  flags/680_flags.sql: public.f returns rows and is created without a DROP FUNCTION IF EXISTS before it"}, why: "a raw migration is no longer copied into the emitted folder: its src is replayed"},
		{call: "harness.lintIn", args: ["schema", {".pronto/manifest.json": _layManifest, ".pronto/database/migrations/005_create_tables.sql": _layDropped, ".pronto/check-inputs.json": json.Marshal({rawMigrations: [{name: "680_flags.sql", src: "flags/680_flags.sql"}]}), "flags/680_flags.sql": _layDropped, "services/database/migrations/old.sql": _layRows}], expect: {code: 0, out: "lint schema: ok", err: ""}, why: "a new app's old folder is not read, and a clean baseline and raw migration pass"},
	]
}

_layImageApp: {
	".bayt/bayt.integrate.json": json.Marshal({name: "integrate", compose: {command: ["deno", "run", "tests/run.ts"]}})
	".bayt/Dockerfile.integrate": "FROM x-base AS integrate\nCOPY tests tests\n"
	".bayt/Dockerfile.base":      "FROM scratch AS base\nCOPY lib lib\n"
	".bayt/bayt.base.json":       json.Marshal({outs: []})
	"tests/run.ts":               "import \"../lib/h.ts\";\n"
	"lib/h.ts":                   "export {};\n"
}
cases: "the image check takes the project's name from bayt.json on the old layout and from .pronto/bayt/project.json on the new, to follow a parent image": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _layImageApp & {"bayt.json": json.Marshal({name: "x", targets: {}})}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "lib/ is in the parent image x-base, found by the project's name"},
		{call: "harness.lintIn", args: ["image", _layImageApp & {".pronto/manifest.json": _layManifest, ".pronto/bayt/project.json": json.Marshal({name: "x"}), ".pronto/bayt/targets/integrate.json": "{}"}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "the same, on the new layout"},
		{call: "harness.lintIn", args: ["image", _layImageApp & {".pronto/manifest.json": _layManifest, ".pronto/bayt/project.json": "{}"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  integrate: lib/h.ts is read by tests/run.ts but is not in the image"}, why: "a project with no name finds no parent, so the file is missing: the new layout is what is read"},
	]
}

// A service image holds what its COPYs put where its entrypoint runs, not what `COPY --parents ... ./` puts in /monorepo for the build's
// hash (PRONTO-1832, #1847: Studio's builder imported shell/hatches/interview/project.js, which its image did not hold, and crashed at its
// first start). Its roots are every script the stage starts or caches (builder.ts by ENTRYPOINT, job.ts by `RUN deno cache`).
_svcProject: "shell/hatches/interview/project.js"
_svcApp: {
	"bayt.json":              json.Marshal({name: "x"})
	"builder/builder.ts":     "export {};\n"
	"builder/job.ts":         "import { project } from \"../shell/hatches/interview/project.js\";\nexport const p = project;\n"
	(_svcProject):            "export const project = 1;\n"
}
_svcBuilder: """
	FROM denoland/deno:debian-2.9.7 AS builder
	WORKDIR /monorepo
	WORKDIR ./${BAYT_DIR}
	COPY builder/*.ts /app/builder/
	%s
	RUN deno cache --no-config /app/builder/builder.ts /app/builder/job.ts
	ENTRYPOINT ["deno","run","--no-config","/app/builder/builder.ts"]

	FROM busybox:musl AS builder_ctxs
	COPY --parents builder/*.ts shell/hatches/interview/project.js ./

	"""
_svcMissing: "lint image: 1 problem(s)|  builder: builder/job.ts imports ../shell/hatches/interview/project.js: shell/hatches/interview/project.js is not in the image (/app/shell/hatches/interview/project.js)"
cases: "a service image that lacks a file its script imports fails, and names the service, the import and the missing file": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcApp & {".bayt/Dockerfile.builder": strings.Replace(_svcBuilder, "%s", "COPY --parents builder/*.ts ./", 1)}], expect: {code: 1, out: "", err: _svcMissing}, why: "#1847: job.ts is a root only because the image caches it; its import is in no COPY"},
		{call: "harness.lintIn", args: ["image", _svcApp & {".bayt/Dockerfile.builder": strings.Replace(_svcBuilder, "%s", "COPY --parents builder/*.ts shell/hatches/interview/project.js ./", 1)}], expect: {code: 1, out: "", err: _svcMissing + "; the image holds it only at /monorepo/shell/hatches/interview/project.js, not where /app/builder/job.ts runs"}, why: "control: held under /monorepo (and in the _ctxs stage) is not held where the entrypoint runs"},
		{call: "harness.lintIn", args: ["image", _svcApp & {".bayt/Dockerfile.builder": strings.Replace(_svcBuilder, "%s", "COPY shell/hatches/interview/project.js /app/shell/hatches/interview/", 1)}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "the file in a folder of /app: the import resolves"},
		{call: "harness.lintIn", args: ["image", _svcApp & {".bayt/Dockerfile.builder": strings.Replace(_svcBuilder, "%s", "COPY shell/hatches/interview/project.js /app/shell/hatches/interview/project.js", 1)}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "the file to its own name"},
		{call: "harness.lintIn", args: ["image", _svcApp & {".bayt/Dockerfile.builder": strings.Replace(_svcBuilder, "%s", "COPY shell/hatches/interview/*.js /app/shell/hatches/interview/", 1), ".dockerignore": "shell/hatches/interview/project.js\n"}], expect: {code: 1, out: "", err: _svcMissing}, why: ".dockerignore still applies to a COPY glob"},
		{call: "harness.lintIn", args: ["image", _svcApp & {".bayt/Dockerfile.builder": strings.Replace(_svcBuilder, "%s", "COPY shell/hatches/interview/project.js /app/elsewhere.js", 1)}], expect: {code: 1, out: "", err: _svcMissing + "; the image holds it only at /app/elsewhere.js, not where /app/builder/job.ts runs"}, why: "a file copied to a new name is not at its own"},
	]
}

_svcKeys: """
	FROM denoland/deno:alpine-2.5.0 AS keys
	COPY keys/main.ts /app/keys/
	ENTRYPOINT ["sh","-c","exec deno run --no-config --allow-net /app/keys/main.ts"]
	"""
cases: "a script inside sh -c is read, and so are export-from, import() with a literal and a deno.json import map; a computed import() and a bare name no map resolves are told": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": "export * from \"./lib.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./lib.ts: keys/lib.ts is not in the image (/app/keys/lib.ts)"}, why: "wrapped in sh -c, through export ... from"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": "const m = await import(\"./lib.ts\");\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./lib.ts: keys/lib.ts is not in the image (/app/keys/lib.ts)"}, why: "import() with a literal path"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": "import { x } from \"@lib/x.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports \"@lib/x.ts\", which deno cannot resolve in the image"}, why: "--no-config: no map"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": strings.Replace(strings.Replace(_svcKeys, "--no-config", "--config /app/deno.json", 1), "COPY keys/main.ts /app/keys/", "COPY keys/main.ts /app/keys/\n\tCOPY deno.json /app/", 1), "deno.json": json.Marshal({imports: {"@lib/": "./lib/"}}), "keys/main.ts": "import { x } from \"@lib/x.ts\";\n", "lib/x.ts": "export const x = 1;\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports @lib/x.ts: /app/lib/x.ts is not in the image"}, why: "the import map resolves the bare name, and the file it names is not copied"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": "const f = \"a\"; await import(`./${f}.ts`); await import(f);\n"}], expect: {code: 0, out: "lint image: ok\nlimit: keys: keys/main.ts:1 imports a computed path; not followed", err: ""}, why: "a computed import() is a limit, said on every run"},
	]
}

// A string after a property named from or import is not a module (Array.from("abc")); a type-only import is erased before deno runs a file,
// so its target need not be in the image unless the image type-checks that script (deno check, --check). `import { type T }` is not erased.
_svcFrom: "const a = Array.from(\"abc\"); const b = Uint8Array.from(\"abc\", (c) => c.length); const d = x.import(\"y\"); export {};\n"
_svcTypes: "import type { T } from \"./types.ts\";\nexport type { U } from \"./types.ts\";\nimport type * as N from \"./types.ts\";\nexport {};\n"
cases: "Array.from(\"abc\") is no import, a type-only import is skipped unless the image type-checks, and a real missing import beside them still fails": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": _svcFrom}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "properties named from and import take strings that are no module"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": _svcFrom + "import \"./real.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./real.ts: keys/real.ts is not in the image (/app/keys/real.ts)"}, why: "beside them, a real missing import fails"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": _svcTypes, "keys/types.ts": "export type T = 1; export type U = 1;\n"}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "deno run runs main.ts without types.ts: import type, export type ... from, import type * are erased"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys, "keys/main.ts": _svcTypes + "import { type V } from \"./types.ts\";\n", "keys/types.ts": "export type V = 1;\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./types.ts: keys/types.ts is not in the image (/app/keys/types.ts)"}, why: "import { type T } is still loaded by deno run (checked against deno 2.9), so its file is needed"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys + "RUN deno check --no-config /app/keys/main.ts\n", "keys/main.ts": _svcTypes, "keys/types.ts": "export type T = 1; export type U = 1;\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./types.ts: keys/types.ts is not in the image (/app/keys/types.ts)"}, why: "a script the image type-checks needs its types"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys + "RUN deno cache --check --no-config /app/keys/main.ts\n", "keys/main.ts": _svcTypes, "keys/types.ts": "export type T = 1; export type U = 1;\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./types.ts: keys/types.ts is not in the image (/app/keys/types.ts)"}, why: "deno cache --check too"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.keys": _svcKeys + "RUN deno cache --no-config /app/keys/main.ts\n", "keys/main.ts": _svcTypes, "keys/types.ts": "export type T = 1; export type U = 1;\n"}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "plain deno cache does not type-check (checked against deno 2.9)"},
	]
}

// The module graph is deno's own (deno info over the image laid out at its container paths), so what the image runs from is what counts.
_svcX: {"bayt.json": json.Marshal({name: "x"})}
_svcHead: "FROM denoland/deno:alpine-2.5.0 AS keys\n"
_svcRunKeys: "ENTRYPOINT [\"deno\",\"run\",\"--no-config\",\"/app/keys/main.ts\"]\n"
_svcLib: "export {};\n"
_svcNoLib: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./lib.ts: keys/lib.ts is not in the image (/app/keys/lib.ts)"
_svcDeep: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./sub/lib.ts: keys/sub/lib.ts is not in the image (/app/keys/sub/lib.ts)"
cases: "a literal cd before deno moves what is relative, in sh -c and in RUN; a computed cd is a limit": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nCOPY --parents keys/lib.ts ./\nENTRYPOINT [\"sh\",\"-c\",\"cd /app && exec deno run --no-config keys/main.ts\"]\n", "keys/main.ts": "import \"./lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcNoLib + "; the image holds it only at /keys/lib.ts, not where /app/keys/main.ts runs"}, why: "lib.ts is under /monorepo only; the script is found through the cd"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nRUN cd /app && deno cache --no-config keys/main.ts\nENTRYPOINT [\"true\"]\n", "keys/main.ts": "import \"./lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcNoLib}, why: "a script the image caches is a root even when the entrypoint is no script"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nENTRYPOINT [\"sh\",\"-c\",\"cd $DIR && exec deno run --no-config keys/main.ts\"]\n", "keys/main.ts": "import \"./lib.ts\";\n"}], expect: {code: 0, out: "lint image: ok\nlimit: keys: a `cd $DIR` is computed: scripts after it that are relative are not read\nlimit: keys: keys/main.ts is relative to a computed `cd`: not read\nlimit: keys: ENTRYPOINT `sh -c cd $DIR exec deno run --no-config keys/main.ts` is not a script this check reads", err: ""}, why: "said, not passed over"},
	]
}

cases: "a folder COPY keeps its structure with or without a trailing slash, in JSON form, from the context root and from another stage; ** without --parents is * and flattens a matched folder": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys /app/keys\n" + _svcRunKeys, "keys/main.ts": "import \"./sub/lib.ts\";\n", "keys/sub/lib.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "COPY keys /app/keys"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY [\"keys/\", \"/app/keys/\"]\n" + _svcRunKeys, "keys/main.ts": "import \"./sub/lib.ts\";\n", "keys/sub/lib.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "JSON form, trailing slashes"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY . /app\n" + _svcRunKeys, "keys/main.ts": "import \"./sub/lib.ts\";\n", "keys/sub/lib.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "COPY . /app"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY --from=x-src /out/keys /app/keys\n" + _svcRunKeys, ".bayt/Dockerfile.src": "FROM busybox:musl AS src\nCOPY keys /out/keys\n", ".bayt/bayt.src.json": json.Marshal({outs: []}), "keys/main.ts": "import \"./sub/lib.ts\";\n", "keys/sub/lib.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "COPY --from a stage of the app, folder without a slash"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/** /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"./sub/lib.ts\";\n", "keys/sub/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcDeep + "; the image holds it only at /app/keys/lib.ts, not where /app/keys/main.ts runs"}, why: "BuildKit: without --parents `**` is `*`, and sub's contents land in /app/keys (checked with a docker build)"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/*.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"./sub/lib.ts\";\n", "keys/sub/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcDeep}, why: "`*` stays in one level"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY --parents keys/** /app/\n" + _svcRunKeys, "keys/main.ts": "import \"./sub/lib.ts\";\n", "keys/sub/lib.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "with --parents the structure is kept"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY --parents shell/./keys/ /app/\n" + _svcRunKeys, "shell/keys/main.ts": "import \"./lib.ts\";\n", "shell/keys/lib.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "the /./ pivot"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY --exclude=*.test.ts keys /app/keys\n" + _svcRunKeys, "keys/main.ts": "import \"./a.test.ts\";\n", "keys/a.test.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./a.test.ts: keys/a.test.ts is not in the image (/app/keys/a.test.ts)"}, why: "--exclude is relative to the copied folder"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/ /app/keys/\n" + _svcRunKeys, ".dockerignore": "/keys/lib.ts\n", "keys/main.ts": "import \"./lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcNoLib}, why: ".dockerignore with a leading slash"},
	]
}

cases: "join(import.meta.dirname, \"f\") is a read; other uses of dirname, filename and import.meta.resolve are limits; script arguments are no scripts": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import { join } from \"node:path\";\nconst p = join(import.meta.dirname!, \"seed.ts\");\n", "keys/seed.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts reads seed.ts: keys/seed.ts is not in the image (/app/keys/seed.ts)"}, why: "Studio's builder starts seedsayt.ts this way"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/seed.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import { join } from \"node:path\";\nconst p = join(import.meta.dirname!, \"seed.ts\");\n", "keys/seed.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "present"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "const p = import.meta.dirname + \"/seed.ts\"; const q = import.meta.resolve(\"./y.ts\");\n"}], expect: {code: 0, out: "lint image: ok\nlimit: keys: keys/main.ts:1 uses import.meta.dirname; not followed\nlimit: keys: keys/main.ts:1 uses import.meta.resolve; not followed", err: ""}, why: "a limit"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nENTRYPOINT [\"deno\",\"run\",\"--no-config\",\"/app/keys/main.ts\",\"--out\",\"other.js\"]\n", "keys/main.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "other.js is an argument of main.ts"},
	]
}

cases: "an arithmetic << is no heredoc, so the entrypoint after it is read; the limit text names what starts the service": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "RUN echo $((1<<3))\nCOPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"./lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcNoLib}, why: "the ENTRYPOINT was hidden"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.migrate": "FROM busybox:musl AS migrate\nENTRYPOINT [\"/migrate.sh\"]\nCMD [\"/pgroll\"]\n", ".bayt/bayt.migrate.json": json.Marshal({entrypoint: {do: "x"}})}], expect: {code: 0, out: "lint image: ok\nlimit: migrate: ENTRYPOINT `/migrate.sh` is not a script this check reads", err: ""}, why: "ENTRYPOINT starts it, CMD is its argument"},
	]
}

cases: "no service is skipped silently: no ENTRYPOINT of its own, a stage another name, an entrypoint and WORKDIR from a parent stage": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.electric": "FROM docker.io/electricsql/electric:1 AS electric\nEXPOSE 3000\n", ".bayt/bayt.electric.json": json.Marshal({entrypoint: {do: "x"}})}], expect: {code: 0, out: "lint image: ok\nlimit: electric: no ENTRYPOINT or CMD of its own or from a parent stage in the app: it runs docker.io/electricsql/electric:1's, not read", err: ""}, why: "a stage with no ENTRYPOINT or CMD"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.foo": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, ".bayt/bayt.foo.json": json.Marshal({entrypoint: {do: "x"}}), "keys/main.ts": "import \"./lib.ts\";\n"}], expect: {code: 0, out: "lint image: ok\nlimit: foo: .bayt/Dockerfile.foo has no stage named foo (it has keys): not read", err: ""}, why: "a stage named differently from its target"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.zbase": "FROM busybox:musl AS zbase\nWORKDIR /app\nCOPY keys/main.ts /app/keys/\nENTRYPOINT [\"deno\",\"run\",\"--no-config\",\"keys/main.ts\"]\n", ".bayt/Dockerfile.app": "FROM x-zbase AS app\nEXPOSE 1\n", ".bayt/bayt.app.json": json.Marshal({entrypoint: {do: "x"}}), "keys/main.ts": "import \"./lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 2 problem(s)|  app: keys/main.ts imports ./lib.ts: keys/lib.ts is not in the image (/app/keys/lib.ts)"}, why: "the child stage starts what its parent starts, from the parent's WORKDIR (the parent itself fails too)"},
	]
}

cases: "an import deno resolves outside the image is mapped to its container path, never read from the host; deno info failing fails the check; a deno.json outside the image is not used": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"/app/lib.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports /app/lib.ts: /app/lib.ts is not in the image"}, why: "an absolute import"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/lib.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"/app/keys/lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "an absolute import the image holds is followed"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"/etc/hosts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports /etc/hosts: /etc/hosts is not in the image"}, why: "a file the host has is not the image's"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"../../../../../etc/x.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ../../../../../etc/x.ts: /etc/x.ts is not in the image"}, why: "`..` stops at / in the container"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts deno.json /app/\nENTRYPOINT [\"deno\",\"run\",\"--config\",\"/app/deno.json\",\"/app/keys/main.ts\"]\n", "deno.json": "{ not json", "keys/main.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: its script /app/keys/main.ts is not in the image"}, why: "the root is missing (main.ts landed in /app): said, never read as no missing modules"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nCOPY deno.json /app/\nENTRYPOINT [\"deno\",\"run\",\"--config\",\"/app/deno.json\",\"/app/keys/main.ts\"]\n", "deno.json": "{ not json", "keys/main.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: deno info could not read the graph of /app/keys/main.ts"}, why: "deno's own failure is the check's, with its message"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + "ENTRYPOINT [\"deno\",\"run\",\"/app/keys/main.ts\"]\n", "deno.json": json.Marshal({imports: {"@lib/": "./lib/"}}), "lib/x.ts": _svcLib, "keys/main.ts": "import \"@lib/x.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports \"@lib/x.ts\", which deno cannot resolve in the image"}, why: "the app's deno.json is not in the image, so it does not resolve the name"},
	]
}

// Reviewed holes of the module walk: a script a module loads is read too, letter case counts, an unreadable start is said even when a RUN gave
// a root, deno eval follows its cd and its config, two roots keep their own configs, and no scratch folder is left behind.
_svcCopy2: "COPY keys/main.ts keys/seed.ts /app/keys/\n"
cases: "a script a service loads (a read, a Worker) has its own imports checked": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + _svcCopy2 + _svcRunKeys, "keys/main.ts": "import { join } from \"node:path\";\nconst p = join(import.meta.dirname!, \"seed.ts\");\n", "keys/seed.ts": "import \"./nope.ts\";\n", "keys/nope.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/seed.ts imports ./nope.ts: keys/nope.ts is not in the image (/app/keys/nope.ts)"}, why: "Studio's builder starts seedsayt.ts this way: present is not enough"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + _svcCopy2 + _svcRunKeys, "keys/main.ts": "new Worker(new URL(\"./seed.ts\", import.meta.url));\n", "keys/seed.ts": "import \"./nope.ts\";\n", "keys/nope.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/seed.ts imports ./nope.ts: keys/nope.ts is not in the image (/app/keys/nope.ts)"}, why: "a Worker"},
	]
}

cases: "an import in the wrong letter case fails, as in the Linux container": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/lib.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"./Lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports ./Lib.ts: keys/Lib.ts is not in the image (/app/keys/Lib.ts)"}, why: "lib.ts is there, Lib.ts is not (the scratch folder ignores case on a Mac, so this proves the fix only on a disk that ignores case)"},
	]
}

_svcRunOk: "COPY keys/ok.ts keys/main.ts /app/keys/\nRUN deno cache --no-config /app/keys/ok.ts\n"
cases: "a start command that gave no root is said or read even when a RUN gave one": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + _svcRunOk + "ENTRYPOINT [\"/start.sh\"]\n", "keys/ok.ts": _svcLib, "keys/main.ts": _svcLib}], expect: {code: 0, out: "lint image: ok\nlimit: keys: ENTRYPOINT `/start.sh` is not a script this check reads", err: ""}, why: "said"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + _svcRunOk + "ENTRYPOINT [\"/usr/bin/deno\",\"run\",\"--no-config\",\"/app/keys/main.ts\"]\n", "keys/ok.ts": _svcLib, "keys/main.ts": "import \"./lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcNoLib}, why: "a path ending in /deno is deno"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + _svcRunOk + "ENTRYPOINT [\"deno\"]\nCMD [\"run\",\"--no-config\",\"/app/keys/main.ts\"]\n", "keys/ok.ts": _svcLib, "keys/main.ts": "import \"./lib.ts\";\n", "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: _svcNoLib}, why: "ENTRYPOINT and CMD are one command"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": "FROM nginx:1 AS keys\nEXPOSE 80\n"}], expect: {code: 0, out: "lint image: ok\nlimit: keys: no ENTRYPOINT or CMD of its own or from a parent stage in the app: it runs nginx:1's, not read", err: ""}, why: "a stage with no start and no JSON is said"},
	]
}

cases: "deno eval follows the cd in force and its config; two roots keep their own configs": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nRUN cd /app && deno eval --no-config 'import \"./keys/lib.ts\"'\n" + _svcRunKeys, "keys/main.ts": _svcLib, "keys/lib.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: its script /app/keys/lib.ts is not in the image"}, why: "relative to the cd before it"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nRUN cd $D && deno eval --no-config 'import \"./keys/lib.ts\"'\n" + _svcRunKeys, "keys/main.ts": _svcLib}], expect: {code: 0, out: "lint image: ok\nlimit: keys: a `cd $D` is computed: scripts after it that are relative are not read\nlimit: keys: deno eval imports ./keys/lib.ts, relative to a computed `cd`: not read", err: ""}, why: "a computed cd is a limit"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/ /app/keys/\nCOPY a.json b.json /app/\nCOPY ax /app/ax\nRUN deno cache --config /app/a.json /app/keys/a.ts\nRUN deno cache --config /app/b.json /app/keys/b.ts\nENTRYPOINT [\"true\"]\n", "a.json": json.Marshal({imports: {"@x/": "./ax/"}}), "b.json": json.Marshal({imports: {"@x/": "./bx/"}}), "keys/a.ts": "import \"@x/f.ts\";\n", "keys/b.ts": "import \"@x/f.ts\";\n", "ax/f.ts": _svcLib, "bx/f.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/b.ts imports @x/f.ts: /app/bx/f.ts is not in the image"}, why: "guard: the same name resolves through each root's own deno.json"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY <<../../../../x.ts /app/\nCOPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"/x.ts\";\n"}], expect: {code: 0, out: "lint image: ok\nlimit: keys: /x.ts is written inline; its imports are not checked", err: ""}, why: "a heredoc name climbing out stays inside the image"},
	]
}

cases: "no scratch folder is left behind, when the check passes or fails": {
	suite: "harness"
	steps: [
		{call: "harness.lintLeft", args: [_svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": _svcLib}], expect: {code: 0, left: []}, why: "guard: nothing is left after a pass"},
		{call: "harness.lintLeft", args: [_svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\n" + _svcRunKeys, "keys/main.ts": "import \"./lib.ts\";\n"}], expect: {code: 1, left: []}, why: "guard: nothing is left after a failure"},
	]
}

// The last round of review: a flag is no `deno`, a code file read as data is no program, a loaded script runs under its entry's config,
// and a child stage's ENTRYPOINT clears its parent's CMD.
cases: "a flag whose value ends in /deno does not reset the command's own flags": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts /app/keys/\nCOPY deno.json /app/\nCOPY lib /app/lib\nENTRYPOINT [\"deno\",\"run\",\"--no-config\",\"--allow-run=/usr/bin/deno\",\"/app/keys/main.ts\"]\n", "deno.json": json.Marshal({imports: {"@lib/": "./lib/"}}), "lib/x.ts": _svcLib, "keys/main.ts": "import \"@lib/x.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/main.ts imports \"@lib/x.ts\", which deno cannot resolve in the image"}, why: "--no-config holds: the image's deno.json must not resolve the name (it did, and hid the failure)"},
	]
}

cases: "a code file read as data is not run as a program; a Worker's script is": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/app.js /app/keys/\nENTRYPOINT [\"deno\",\"run\",\"--no-config\",\"--allow-read\",\"/app/keys/main.ts\"]\n", "keys/main.ts": "const t = await Deno.readTextFile(new URL(\"./app.js\", import.meta.url));\n", "keys/app.js": "import \"./nope.js\";\n"}], expect: {code: 0, out: "lint image: ok\nlimit: keys: keys/main.ts reads ./app.js, a code file, as data: its imports are not checked", err: ""}, why: "a browser file read as text: its imports are the browser's (false failure before)"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/app.js /app/keys/\nENTRYPOINT [\"deno\",\"run\",\"--no-config\",\"--allow-read\",\"/app/keys/main.ts\"]\n", "keys/main.ts": "import { join } from \"node:path\";\nconst t = await Deno.readTextFile(join(import.meta.dirname!, \"app.js\"));\n", "keys/app.js": "import \"./nope.js\";\n"}], expect: {code: 0, out: "lint image: ok\nlimit: keys: keys/main.ts reads app.js, a code file, as data: its imports are not checked", err: ""}, why: "the same through join inside a Deno read call"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/w.ts /app/keys/\nENTRYPOINT [\"deno\",\"run\",\"--no-config\",\"/app/keys/main.ts\"]\n", "keys/main.ts": "new Worker(new URL(\"./w.ts\", import.meta.url), { type: \"module\" });\n", "keys/w.ts": "import \"./nope.ts\";\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: keys/w.ts imports ./nope.ts: keys/nope.ts is not in the image (/app/keys/nope.ts)"}, why: "a Worker's script is a program: its missing import fails"},
	]
}

_svcWorker: "new Worker(new URL(\"../w/w.ts\", import.meta.url), { type: \"module\" });\n"
cases: "a Worker runs under its entry script's deno.json, not the nearest one to its own file": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/deno.json /app/keys/\nCOPY w /app/w\nCOPY ax /app/ax\nENTRYPOINT [\"deno\",\"run\",\"/app/keys/main.ts\"]\n", "keys/deno.json": json.Marshal({imports: {"@x/": "../bx/"}}), "keys/main.ts": _svcWorker, "w/w.ts": "import \"@x/f.ts\";\n", "w/deno.json": json.Marshal({imports: {"@x/": "../ax/"}}), "ax/f.ts": _svcLib}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  keys: w/w.ts imports @x/f.ts: /app/bx/f.ts is not in the image"}, why: "false pass before: w/'s own map found ax/, the entry's map says bx/"},
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.keys": _svcHead + "COPY keys/main.ts keys/deno.json /app/keys/\nCOPY w /app/w\nCOPY ax /app/ax\nENTRYPOINT [\"deno\",\"run\",\"/app/keys/main.ts\"]\n", "keys/deno.json": json.Marshal({imports: {"@x/": "../ax/"}}), "keys/main.ts": _svcWorker, "w/w.ts": "import \"@x/f.ts\";\n", "w/deno.json": "{}", "ax/f.ts": _svcLib}], expect: {code: 0, out: "lint image: ok", err: ""}, why: "false failure before: w/'s empty deno.json resolved nothing, the entry's map resolves the name"},
	]
}

cases: "a child stage's ENTRYPOINT clears the CMD it inherits": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", _svcX & {".bayt/Dockerfile.zbase": "FROM busybox:musl AS zbase\nCOPY keys/main.ts /app/keys/\nENTRYPOINT [\"true\"]\nCMD [\"deno\",\"run\",\"--no-config\",\"/app/keys/main.ts\"]\n", ".bayt/Dockerfile.app": "FROM x-zbase AS app\nENTRYPOINT [\"/start.sh\"]\n", "keys/main.ts": _svcLib}], expect: {code: 0, out: "lint image: ok\nlimit: app: ENTRYPOINT `/start.sh` is not a script this check reads", err: ""}, why: "the child runs /start.sh, not the parent's CMD"},
	]
}

cases: "an image built outside the app is a stated limit when it is a library or plugin image, and a failure when it is unknown": {
	suite: "harness"
	steps: [
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.auth": "FROM libraries_mecha-auth-image AS auth\nWORKDIR /app\nENTRYPOINT [\"deno\",\"run\",\"/app/main.ts\"]\n"}], expect: {code: 0, out: "lint image: ok\nlimit: auth: entrypoint /app/main.ts is in image libraries_mecha-auth-image (built outside this app: its files are not in the checkout); its imports are not checked", err: ""}, why: "named, with its reason"},
		{call: "harness.lintIn", args: ["image", {"bayt.json": json.Marshal({name: "x"}), ".bayt/Dockerfile.auth": "FROM somewhere/else:1 AS auth\nWORKDIR /app\nENTRYPOINT [\"deno\",\"run\",\"/app/main.ts\"]\n"}], expect: {code: 1, out: "", err: "lint image: 1 problem(s)|  auth: entrypoint /app/main.ts is in image somewhere/else:1, an image this check does not know how to read: teach tests/lint.ts to read it, or build it from the app's own files"}, why: "a new unreadable image does not pass unnoticed"},
	]
}

_layHistory: {srcs: defaultExclude: "pronto-history": glob: ".pronto/proto-baseline.json"}
cases: "the generated check leaves out the history a target excludes, read from bayt.json on the old layout and from .pronto/bayt/targets on the new": {
	suite: "harness"
	steps: [
		{call: "harness.generatedIn", args: [{"bayt.json": json.Marshal({name: "x", targets: {lint: _layHistory}}), ".pronto/check-inputs.json": "{}"}, {".pronto/proto-baseline.json": "{}"}], expect: []},
		{call: "harness.generatedIn", args: [{"bayt.json": json.Marshal({name: "x", targets: {lint: {}}}), ".pronto/check-inputs.json": "{}"}, {".pronto/proto-baseline.json": "{}"}], expect: [".pronto/proto-baseline.json  (new, not added)"], why: "no target excludes it: an unstaged file under .pronto/ is generate's"},
		{call: "harness.generatedIn", args: [{".pronto/manifest.json": _layManifest, ".pronto/bayt/project.json": json.Marshal({name: "x"}), ".pronto/bayt/targets/lint.json": json.Marshal(_layHistory)}, {".pronto/proto-baseline.json": "{}"}], expect: [], why: "the new layout's target says the same"},
		{call: "harness.generatedIn", args: [{".pronto/manifest.json": _layManifest, ".pronto/bayt/project.json": json.Marshal({name: "x"}), ".pronto/bayt/targets/lint.json": "{}"}, {".pronto/proto-baseline.json": "{}"}], expect: [".pronto/proto-baseline.json  (new, not added)"]},
	]
}

// What a killed generate's derive leaves in the app's folder (PRONTO-4643): staged or tracked, it fails and is named; loose it is not the guard's (a
// generate may be running); an app's own file that only looks like it (a deeper path, another name) passes.
cases: "a staged pronto_derive*.cue or .pronto-derive*/ fails the generated check and is named once": {
	suite: "harness"
	steps: [
		{call: "harness.generatedIn", args: [{"pronto_derive_1.cue": "package x\n_deriving: true\n", "program.cue": "package x\n"}, {}], expect: ["pronto_derive_1.cue  (a killed generate's derive left it)"], why: "the file joins the app's package and can switch the spec off"},
		{call: "harness.generatedIn", args: [{"pronto_derive.cue": "package x\n"}, {}], expect: ["pronto_derive.cue  (a killed generate's derive left it)"], why: "the fixed name an older pronto wrote"},
		{call: "harness.generatedIn", args: [{".pronto-derive-ab12/one.json": "{}", ".pronto-derive-ab12/two.json": "{}", ".pronto-derive/x": "{}"}, {}], expect: [".pronto-derive  (a killed generate's derive left it)", ".pronto-derive-ab12  (a killed generate's derive left it)"], why: "a folder is named once, not once per file"},
		{call: "harness.generatedIn", args: [{"program.cue": "package x\n"}, {"pronto_derive_1.cue": "package x\n", ".pronto-derive-ab12/one.json": "{}"}], expect: [], why: "loose, not staged: a generate of this app may be running"},
		{call: "harness.generatedIn", args: [{"src/pronto_derive_1.cue": "package x\n", "pronto_derived.txt": "x", "pronto_derived.cue": "package x\n", ".pronto-derived/x": "{}", "my_pronto_derive.cue": "package x\n"}, {}], expect: [], why: "only the app's own folder, and only those names"},
	]
}

// The plugins' own resolver (common/layout.ts, written into the apps that read a Caddyfile, the shell, the build graph or the baseline's SQL as
// pronto/layout.ts; common/layout.nu is the same for the nu readers, held by common/test.nu): the same answers on both layouts.
_layOld: {
	"docker/Caddyfile":                                 "(app) {\n}\n"
	"shell/shell.json":                                 json.Marshal({tables: ["t"], routes: [{screen: "a"}, {screen: "b"}], schema: {t: {x: 1}}})
	"bayt.json":                                        json.Marshal({name: "x", targets: {lint: {n: 1}, test: {n: 2}}})
	"services/database/migrations/005_create_tables.sql": "--\n"
	"services/database/migrations/680_flags.sql":       "--\n"
	".pronto/check-inputs.json":                        json.Marshal({rawMigrations: [{name: "680_flags.sql", src: "flags/flags.sql"}]})
}
_layNew: {
	".pronto/manifest.json":                          _layManifest
	".pronto/docker/Caddyfile":                       "(app) {\n}\n"
	".pronto/shell/index.json":                       json.Marshal({_generated_from: "x", tables: ["t"], routeOrder: ["b", "a"], seedTables: []})
	".pronto/shell/routes/a.json":                    json.Marshal({screen: "a"})
	".pronto/shell/routes/b.json":                    json.Marshal({screen: "b"})
	".pronto/shell/schema/t.json":                    json.Marshal({x: 1})
	".pronto/bayt/project.json":                      json.Marshal({name: "x"})
	".pronto/bayt/targets/lint.json":                 json.Marshal({n: 1})
	".pronto/bayt/targets/test.json":                 json.Marshal({n: 2})
	".pronto/database/migrations/005_create_tables.sql": "--\n"
	".pronto/check-inputs.json":                      json.Marshal({rawMigrations: [{name: "680_flags.sql", src: "flags/flags.sql"}]})
}
cases: "the resolver tells the layout from the manifest, and answers the Caddyfile, the baseline's folders and a raw migration on each": {
	suite: "harness"
	steps: [
		{call: "harness.layoutAt", args: ["layoutOf", _layOld], expect: "old"},
		{call: "harness.layoutAt", args: ["layoutOf", _layNew], expect: "new"},
		{call: "harness.layoutAt", args: ["layoutOf", {".pronto/manifest.json": json.Marshal({written: [".pronto/cluster.json"]})}], expect: "old", why: "a manifest that lists no moved file is no sign of the new layout"},
		{call: "harness.layoutAt", args: ["caddyfilePath", _layOld], expect: "docker/Caddyfile"},
		{call: "harness.layoutAt", args: ["caddyfilePath", _layNew], expect: ".pronto/docker/Caddyfile"},
		{call: "harness.layoutAt", args: ["caddyfilePath", {}], expect: {error: "the app has no docker/Caddyfile: its generate writes the door's Caddyfile"}, why: "neither layout has one: an error, never a guess"},
		{call: "harness.layoutAt", args: ["caddyfilePath", {".pronto/manifest.json": _layManifest}], expect: {error: "the app has no .pronto/docker/Caddyfile: its generate writes the door's Caddyfile"}},
		{call: "harness.layoutAt", args: ["migrationsDir", _layOld], expect: "services/database/migrations"},
		{call: "harness.layoutAt", args: ["migrationsDir", _layNew], expect: ".pronto/database/migrations"},
		{call: "harness.layoutAt", args: ["pgrollDir", _layOld], expect: "services/database/pgroll"},
		{call: "harness.layoutAt", args: ["pgrollDir", _layNew], expect: ".pronto/database/pgroll"},
		{call: "harness.layoutAt", args: ["rawMigrationPath", _layOld, "680_flags.sql"], expect: "services/database/migrations/680_flags.sql", why: "generate copied it into the folder"},
		{call: "harness.layoutAt", args: ["rawMigrationPath", _layNew, "680_flags.sql"], expect: "flags/flags.sql", why: "it stays at its src"},
		{call: "harness.layoutAt", args: ["rawMigrationPath", _layNew, "999_x.sql"], expect: {error: "the app declares no raw migration 999_x.sql (.pronto/check-inputs.json rawMigrations)"}},
	]
}
cases: "the resolver reads the build graph's targets and the shell the same from either layout, the shell as upstream's loadShell assembles it": {
	suite: "harness"
	steps: [
		{call: "harness.layoutAt", args: ["baytTargets", _layOld], expect: {lint: {n: 1}, test: {n: 2}}},
		{call: "harness.layoutAt", args: ["baytTargets", _layNew], expect: {lint: {n: 1}, test: {n: 2}}},
		{call: "harness.layoutAt", args: ["baytTargets", {}], expect: {}},
		{call: "harness.layoutAt", args: ["loadShell", _layOld], expect: {tables: ["t"], routes: [{screen: "a"}, {screen: "b"}], schema: {t: {x: 1}}}},
		{call: "harness.layoutAt", args: ["loadShell", _layNew], expect: {tables: ["t"], routes: [{screen: "b"}, {screen: "a"}], schema: {t: {x: 1}}}, why: "routeOrder gives the routes' order; the index's bookkeeping is gone"},
		{call: "harness.layoutAt", args: ["loadShell", {".pronto/shell/index.json": json.Marshal({tables: ["t"]}), ".pronto/shell/schema/t.json": "{}", ".pronto/shell/routes/b.json": json.Marshal({screen: "b"}), ".pronto/shell/routes/a.json": json.Marshal({screen: "a"})}], expect: {tables: ["t"], routes: [{screen: "a"}, {screen: "b"}], schema: {t: {}}}, why: "with no routeOrder, by name"},
		{call: "harness.layoutAt", args: ["loadShell", {".pronto/shell/index.json": json.Marshal({tables: ["t"]})}], expect: {error: ".pronto/shell: missing schema/ directory for tables: t"}, why: "a declared table with no schema is upstream's own error"},
		{call: "harness.layoutAt", args: ["loadShell", {}], expect: {error: ".: missing .pronto/shell/index.json (or shell/shell.json); regenerate the application"}, why: "neither layout has a shell"},
	]
}

// A literal port moves with a slot only where a process reads it; one only a probe or a url names is a service's own fixed port, which it listens on whatever the slot.
_slotCompose: """
	processes:
	  api:
	    entrypoint: [mise, x, --, serve, --port 24706]
	    readiness_probe:
	      exec:
	        command: bayt microcheck httpcheck http://127.0.0.1:24706/health
	  lake:
	    environment:
	    - LAKE_CATALOG=postgresql://lake@127.0.0.1:${DATABASE_PG_PORT:-30976}/lake
	    readiness_probe:
	      exec:
	        command: bayt microcheck httpcheck http://127.0.0.1:8700/health
	  vector:
	    readiness_probe:
	      exec:
	        command: bayt microcheck portcheck --port 8686
	  caddy:
	    environment:
	    - PRONTO_UPSTREAM_EVENTS=127.0.0.1:8686
	"""
// PRONTO-740: pronto 1.53's gate writes its reports under .pronto/development/batteries and refuses a link on the way
// (deno-gate.ts), so a slot's copy holds those as folders of links; Bonk Chess's mecha-native check failed on a linked .pronto.
cases: "a slot's copy holds .pronto and its report folders as folders of links, and every other entry as a link": {
	suite: "harness"
	steps: [
		{call: "harness.stagedKinds", expect: {
			kinds: {".pronto": "folder", ".pronto/development": "folder", ".pronto/development/batteries": "folder", ".pronto/a.json": "link", ".pronto/development/r.json": "link", "tests": "link", ".bayt": "folder", ".bayt/b.json": "link", ".bayt/process-compose.yaml": "absent"}
			walks:   true
			through: "r"
		}, why: "the gate's walk meets no link, and what the checkout holds is still read through one"},
	]
}

cases: "a slot moves a port a process reads, wherever it appears, and leaves a fixed port a service listens on as it is": {
	suite: "harness"
	steps: [
		{call: "harness.layoutMoved", args: [_slotCompose, 1], expect: {"24706": 33002}, why: "the api's --port is read by a process: it moves, after the one variable the file names"},
		{call: "harness.layoutText", args: [_slotCompose, 1]},
		{keep: "l"},
		{use: "l", matches: "http://127\\.0\\.0\\.1:33002/health"},
		{use: "l", matches: "--port 33002\\b"},
		{use: "l", matches: "http://127\\.0\\.0\\.1:8700/health", why: "lake's probe names the port the writer fixes for itself: no process of the file carries it"},
		{use: "l", matches: "portcheck --port 8686\\b", why: "vector's probe, the same"},
		{use: "l", matches: "PRONTO_UPSTREAM_EVENTS=127\\.0\\.0\\.1:8686\\b"},
		{use: "l", matches: "\\$\\{DATABASE_PG_PORT:-33001\\}", why: "a port variable moves by name, as before"},
	]
}

// What counts as a process reading a port (a slot moves only those), and what is only named by a probe or a url (the app's fixed ports).
_readers: """
	    entrypoint: [srv, --port=9000]
	    entrypoint: [srv, --db.port 9001]
	    entrypoint: [srv, "--port", "9006"]
	    entrypoint:
	    - srv
	    - --port
	    - "9002"
	    environment:
	    - LISTEN_ADDR=127.0.0.1:9003
	    - SRV_PORT=9004
	    - PORT=9005
	"""
_notReaders: """
	    entrypoint: [x, --import 12345, --export 12346, --report 12347]
	    environment:
	    - TRANSPORT=4317
	    - SUPPORT=4318
	"""
cases: "a slot moves a port a flag, an argv list, PORT=, ADDR= or LISTEN= gives a process, in every spelling": {
	suite: "harness"
	steps: [
		{call: "harness.layoutMoved", args: [_readers, 1], expect: {"9000": 33001, "9001": 33002, "9002": 33003, "9003": 33004, "9004": 33005, "9005": 33006, "9006": 33007}},
	]
}
cases: "a slot keeps what only looks like a port flag or variable: --import, --export, --report, TRANSPORT=": {
	suite: "harness"
	steps: [
		{call: "harness.layoutMoved", args: [_notReaders, 1], expect: {}},
		{call: "harness.layoutFixed", args: [_notReaders, 1], expect: []},
	]
}
cases: "a probe's command, folded over lines or not, names no port a process reads, and the ports left are the app's fixed ones": {
	suite: "harness"
	steps: [
		{call: "harness.layoutMoved", args: [_slotCompose + "\n  folded:\n    readiness_probe:\n      exec:\n        command: >-\n          bayt microcheck portcheck\n          --port 8688\n      period_seconds: 1\n    entrypoint: [srv]\n", 1], expect: {"24706": 33002}, why: "the folded --port is the probe's, not a process's"},
		{call: "harness.layoutFixed", args: [_slotCompose, 1], expect: [8686, 8700], why: "the lake's and Vector's, which a stack of the app holds whatever its slot"},
	]
}
cases: "a claim finds an app's fixed port held when something answers on it": {
	suite: "harness"
	steps: [
		{call: "harness.fixedAnswering", expect: true, why: "the listening port is held, the free one is not"},
	]
}

// Only a port a probe checks is the app's fixed one: a url a process reads (a machine's own service) is left alone, and never blocks a claim.
_urlOnly: _slotCompose + """

	  app:
	    environment:
	    - OLLAMA=http://127.0.0.1:11434
	"""
cases: "a url alone leaves a port out of the app's fixed ports; a probe's port is in": {
	suite: "harness"
	steps: [
		{call: "harness.layoutFixed", args: [_urlOnly, 1], expect: [8686, 8700]},
		{call: "harness.layoutMoved", args: [_urlOnly, 1], expect: {"24706": 33002}},
	]
}
// The other spellings: single-quoted argv items, and a *_ADDR with no host.
_quoted: """
	    entrypoint:
	    - srv
	    - '--port'
	    - '9010'
	    entrypoint: [srv, '--db.port', '9011']
	    environment:
	    - HTTP_ADDR=:9003
	    - GRPC_ADDR=[::1]:9012
	"""
cases: "a slot moves a port given as a single-quoted argv item or by an ADDR with no host": {
	suite: "harness"
	steps: [
		{call: "harness.layoutMoved", args: [_quoted, 1], expect: {"9003": 33001, "9010": 33002, "9011": 33003, "9012": 33004}},
	]
}
cases: "a held fixed port is named by its own port, not through a slot's range": {
	suite: "harness"
	steps: [
		{call: "harness.holderByPort", expect: true},
	]
}

// A step's `{actor.id}` waits for the page's session (scenarios/session.ts), as an http step does: asked again until the page holds it, never a fixed sleep.
cases: "a session the page has not minted yet is waited for, and one that never comes is said with the last read's words": {
	suite: "harness"
	steps: [
		{call: "harness.sessionWaited", args: [0]},
		{get: "value", expect: {id: "u1"}, why: "a page that has it answers at the first read"},
		{call: "harness.sessionWaited", args: [3]},
		{get: "value", expect: {id: "u1"}, why: "minted as the page boots: the ask after the third miss finds it"},
		{call: "harness.sessionWaited", args: [3]},
		{get: "reads", expect: 4},
		{call: "harness.sessionWaited", args: [1000, 2]},
		{get: "error", expect: "pax's session: still \"pax has no session yet\" after 2s", why: "the time runs out with what the last read said"},
	]
}

// A `block` step keeps the address of each request it refuses, and a `blocked` step asks about it (scenarios/blocked.ts): the page that pressed a
// provider's sign-in is gone once the refused navigation commits the browser's error page, so the step reads the request, whose query carries the
// choice the page made (a return path holding an invite).
_blockedAsk: "https://app.example/auth/oidc/google/start?return=%2F%3Fref%3DABCD1234"
_blockedPath: "/auth/oidc/google/start"
cases: "a refused navigation is judged by its address, query included, and a step that matches none is refused": {
	suite: "harness"
	steps: [
		{call: "harness.blockedAsked", args: [[_blockedAsk], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "holds", expect: true, why: "the return path holds the invite"},
		{call: "harness.blockedAsked", args: [[_blockedAsk], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "reasons", expect: ["blockedbyclient"], why: "the request is still refused, as a network that is down refuses it"},
		{call: "harness.blockedAsked", args: [["https://app.example/auth/oidc/google/start?return=%2F"], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "holds", expect: false, why: "a return path without the invite is not the one asked for"},
		{call: "harness.blockedAsked", args: [["https://app.example/auth/oidc/google/start?return=%2F"], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "at", expect: ["GET /auth/oidc/google/start?return=%2F"], why: "the failure can say what was refused at that path: its method, path and query"},
		{call: "harness.blockedAsked", args: [["https://app.example/auth/oidc/google/start?return=%2F%3Fref%3DWXYZ9999", _blockedAsk], _blockedPath, "ref%3DABCD1234$"]},
		{get: "holds", expect: true, why: "any refused request of the path may be the one"},
		{call: "harness.blockedAsked", args: [["https://app.example/other?next=/auth/oidc/google/start&ref%3DABCD1234"], _blockedPath, "ref%3DABCD1234"]},
		{get: "holds", expect: false, why: "the path is the request's path, not text in another one's query"},
		{call: "harness.blockedAsked", args: [[], _blockedPath, ".*"]},
		{get: "holds", expect: false, why: "strict: no refused request is no match, whatever the pattern"},
		{call: "harness.blockedAfterNewTab", args: [["https://app.example/auth/oidc/google/start?return=%2F"], [_blockedAsk], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "holds", expect: true, why: "a new tab starts the actor's list anew, and the handler registered before it still records into the new one"},
		{call: "harness.blockedAfterNewTab", args: [[_blockedAsk], [], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "holds", expect: false, why: "what a tab before the swap refused is not the new tab's"},
	]
}

// The sign-in a guest with saved work starts is a POST whose body carries the return path and the guest's token (the shell fetches it, so its address
// has no query): `blocked` reads the body too, each of path-and-query and body alone, and never prints a body.
_blockedPost: {method: "POST", url: *"https://app.example/auth/oidc/google/start" | string, body: *"id_token_hint=SECRET-GUEST-TOKEN&return=%2F%3Fref%3DABCD1234" | string}
cases: "a refused post is judged by its body, each part alone, and a failure never prints the body": {
	suite: "harness"
	steps: [
		{call: "harness.blockedAsked", args: [[_blockedPost], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "holds", expect: true, why: "the return path is in the body of the post, not in its address"},
		{call: "harness.blockedAsked", args: [[_blockedPost & {body: "id_token_hint=SECRET-GUEST-TOKEN&return=%2F"}], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "holds", expect: false, why: "a post whose body lacks the invite is not the one asked for"},
		{call: "harness.blockedAsked", args: [[_blockedPost & {body: "id_token_hint=SECRET-GUEST-TOKEN&return=%2F"}], _blockedPath, "return=%2F%3Fref%3DABCD1234", "SECRET-GUEST-TOKEN"]},
		{get: "at", expect: ["POST /auth/oidc/google/start (body not shown)"], why: "the failure says the method, the path and that there was a body"},
		{call: "harness.blockedAsked", args: [[_blockedPost & {body: "id_token_hint=SECRET-GUEST-TOKEN&return=%2F"}], _blockedPath, "return=%2F%3Fref%3DABCD1234", "SECRET-GUEST-TOKEN"]},
		{get: "leaks", expect: false, why: "the token in the body is in no failure text"},
		{call: "harness.blockedAsked", args: [[_blockedPost], _blockedPath, "return=%2F%3Fref%3DABCD1234", "SECRET-GUEST-TOKEN"]},
		{get: "leaks", expect: false, why: "nor when the post matches"},
		{call: "harness.blockedAsked", args: [[_blockedPost & {url: "https://app.example/other"}], _blockedPath, "return=%2F%3Fref%3DABCD1234"]},
		{get: "holds", expect: false, why: "a body counts only at the path asked for"},
		{call: "harness.blockedAsked", args: [[{method: "POST", url: "https://app.example/auth/oidc/google/start?a=x", body: "y=1"}], _blockedPath, "a=xy=1"]},
		{get: "holds", expect: false, why: "the query and the body are tested apart: no pattern holds across the two joined"},
		{call: "harness.blockedAsked", args: [[{method: "POST", url: "https://app.example/auth/oidc/google/start?a=x", body: "y=1"}], _blockedPath, "y=1"]},
		{get: "holds", expect: true, why: "each alone still holds: the body"},
		{call: "harness.blockedAsked", args: [[{method: "POST", url: "https://app.example/auth/oidc/google/start?a=x", body: "y=1"}], _blockedPath, "a=x"]},
		{get: "holds", expect: true, why: "each alone still holds: the address, whatever the body"},
		{call: "harness.blockedAsked", args: [[{method: "GET", url: "https://app.example/auth/oidc/google/start?a=x"}], _blockedPath, "null"]},
		{get: "holds", expect: false, why: "no body is no text: a request without one is not tested as \"null\""},
		{call: "harness.blockedAsked", args: [[{method: "GET", url: "https://app.example/auth/oidc/google/start?a=x"}], _blockedPath, "undefined"]},
		{get: "holds", expect: false, why: "nor as \"undefined\""},
		{call: "harness.blockedAsked", args: [[_blockedPost, {method: "GET", url: "https://app.example/auth/oidc/google/start?a=x"}], _blockedPath, "a=x"]},
		{get: "recordedFirst", expect: true, why: "each request is kept before it is refused, so a step that polls sees it as soon as the page has left"},
		{call: "harness.blockedAsked", args: [[{method: "GET", url: "https://app.example/auth/oidc/google/start?a=x", body: ""}], _blockedPath, "a=x"]},
		{get: "at", expect: ["GET /auth/oidc/google/start?a=x"], why: "an empty body is no body"},
	]
}

// What an http step does with a redirect it was answered (harness/files/tests/scenarios/redirect.ts): a write is never sent again by a
// 307, 308 or any 3xx but 301, 302 and 303; a 303, or a 301/302 after a write, asks again as GET; a read follows.
cases: "an http step asks a write again only after a 301, 302 or 303, as GET; any other 3xx is its answer, even with a Location that is no address": {
	suite: "harness"
	steps: [
		{call: "harness.redirect", args: [307, "POST", "/x"], expect: "answer", why: "a 307 would send the write again with its body"},
		{call: "harness.redirect", args: [308, "DELETE", "http://door.test:9/x"], expect: "answer", why: "a 308 too, onto another port"},
		{call: "harness.redirect", args: [307, "PUT", "http://["], expect: "answer", why: "the Location is not read: no address is no failure"},
		{call: "harness.redirect", args: [300, "POST", "/x"], expect: "answer", why: "any other 3xx"},
		{call: "harness.redirect", args: [304, "PATCH", "/x"], expect: "answer"},
		{call: "harness.redirect", args: [305, "POST", "http://id.door.test/x"], expect: "answer"},
		{call: "harness.redirect", args: [307, "POST"], expect: "answer", why: "no Location: its answer, as before"},
		{call: "harness.redirect", args: [303, "POST", "/x"], expect: "GET http://door.test/x", why: "a 303 asks again as GET, no body"},
		{call: "harness.redirect", args: [301, "POST", "/x"], expect: "GET http://door.test/x", why: "a 301 after a write"},
		{call: "harness.redirect", args: [302, "DELETE", "c"], expect: "GET http://door.test/a/c", why: "a 302 after a write, a relative Location"},
		{call: "harness.redirect", args: [307, "GET", "/x"], expect: "same http://door.test/x", why: "a read follows a 307"},
		{call: "harness.redirect", args: [308, "HEAD", "/x"], expect: "same http://door.test/x"},
		{call: "harness.redirect", args: [300, "GET", "/x"], expect: "same http://door.test/x", why: "and any other 3xx"},
		{call: "harness.redirect", args: [303, "GET", "/x"], expect: "GET http://door.test/x"},
		{call: "harness.redirect", args: [302, "GET", "/x"], expect: "same http://door.test/x", why: "a read stays a read"},
	]
}

// An http step's `expect.jsonTypes` (harness/files/tests/scenarios/answer.ts, schema.cue): a top-level field of the JSON answer that is there and of the
// given type, whatever its value; every other answer says what was wanted and what came back, and `expect.json` keeps comparing values.
cases: "an http step's jsonTypes holds a top-level field of the answer to a type, and a miss says what was wanted and what came back": {
	suite: "harness"
	steps: [
		{call: "harness.jsonTypeMisses", args: [{value: false, reason: "STATIC"}, {value: "boolean"}], expect: [], why: "false is a boolean, whatever it is"},
		{call: "harness.jsonTypeMisses", args: [{value: true}, {value: "boolean"}], expect: []},
		{call: "harness.jsonTypeMisses", args: [{a: "x", b: 1.5, c: [], d: {}}, {a: "string", b: "number", c: "array", d: "object"}], expect: [], why: "each of the five types"},
		{call: "harness.jsonTypeMisses", args: [{reason: "x"}, {value: "boolean"}], expect: ["value: a boolean, but the answer has no top-level value"], why: "missing"},
		{call: "harness.jsonTypeMisses", args: [{value: null}, {value: "boolean"}], expect: ["value: a boolean, but it is null null"], why: "null is no boolean"},
		{call: "harness.jsonTypeMisses", args: [{value: "true"}, {value: "boolean"}], expect: ["value: a boolean, but it is string \"true\""], why: "the text of a boolean is a string"},
		{call: "harness.jsonTypeMisses", args: [{value: 1}, {value: "boolean"}], expect: ["value: a boolean, but it is number 1"]},
		{call: "harness.jsonTypeMisses", args: [{value: []}, {value: "object"}], expect: ["value: an object, but it is array []"], why: "an array is never an object"},
		{call: "harness.jsonTypeMisses", args: [{value: null}, {value: "object"}], expect: ["value: an object, but it is null null"], why: "null is never an object"},
		{call: "harness.jsonTypeMisses", args: [{value: {}}, {value: "array"}], expect: ["value: an array, but it is object {}"]},
		{call: "harness.jsonTypeMisses", args: [{flag: {value: true}}, {value: "boolean"}], expect: ["value: a boolean, but the answer has no top-level value"], why: "only nested"},
		{call: "harness.jsonTypeMisses", args: [{message: "the value is true"}, {value: "boolean"}], expect: ["value: a boolean, but the answer has no top-level value"], why: "only named in a message"},
		{call: "harness.jsonTypeMisses", args: [{}, {constructor: "object"}], expect: ["constructor: an object, but the answer has no top-level constructor"], why: "an inherited name is no field"},
		{call: "harness.jsonTypeMisses", args: [[{value: true}], {value: "boolean"}], expect: ["value: a boolean, but the answer is array, not an object with fields"], why: "a list answer has no top-level field"},
		{call: "harness.jsonTypeMisses", args: [null, {value: "boolean"}], expect: ["value: a boolean, but the answer is null, not an object with fields"], why: "the JSON `null`"},
		{call: "harness.jsonTypeMisses", args: ["\u0000none", {value: "boolean"}], expect: ["value: a boolean, but the answer is not JSON"], why: "text that is no JSON has its own sentence"},
		{call: "harness.jsonTypeMisses", args: [{$parse: "{\"v\":1e999}"}, {v: "string"}], expect: ["v: a string, but it is number Infinity"], why: "a number JSON.stringify would print as null is said as it is"},
		{call: "harness.jsonTypeMisses", args: [{value: 1, ok: true}, {value: "boolean", ok: "boolean"}], expect: ["value: a boolean, but it is number 1"], why: "each field on its own: only the miss is said"},
	]
}

cases: "jsonTypes in a scenario's http step is refused unless it names a field and a type the runner knows, and `json` with a field `type` stays a comparison": {
	suite: "harness"
	steps: [
		{call: "harness.stepRefused", args: [{http: {path: "/x", expect: {jsonTypes: {value: "boolean"}}}}], expect: null},
		{call: "harness.stepRefused", args: [{http: {path: "/x", expect: {json: {value: true}, jsonTypes: {value: "boolean"}}}}], expect: null, why: "both on one field: the answer must satisfy both"},
		{call: "harness.stepRefused", args: [{http: {path: "/x", expect: {json: {type: "boolean"}}}}], expect: null, why: "a field called `type` is still a value to compare"},
		{call: "harness.stepRefused", args: [{http: {path: "/x", expect: {jsonTypes: {value: "bool"}}}}], matches: "jsonTypes", why: "a type that is none"},
		{call: "harness.stepRefused", args: [{http: {path: "/x", expect: {jsonTypes: {value: true}}}}], matches: "jsonTypes", why: "a value is not a type"},
		{call: "harness.stepRefused", args: [{http: {path: "/x", expect: {jsonTypes: {}}}}], matches: "_named", why: "no field is no check"},
		{call: "harness.stepRefused", args: [{http: {path: "/x", expect: {jsonTypes: "boolean"}}}], matches: "jsonTypes", why: "a bare type has no field"},
	]
}

// The runner's own use of `expect.jsonTypes` (tests/unit/harness.js declaredRunOutput, a scratch app whose server answers /answer with {value: false, nested: {other: 1}}): a step that
// holds passes, and each miss fails the step with what was wanted and what came back, even where `expect.json` holds.
cases: "the runner holds an http step to jsonTypes: what holds passes, and every miss fails saying what was wanted and what came back": {
	suite: "harness"
	steps: [
		{call: "harness.declaredRunOutput", args: [["typesHeld"]], holds: {exit: 0}, why: "json and jsonTypes both hold"},
		{call: "harness.declaredRunOutput", args: [["typesWrong"]], holds: {exit: 1}},
		{keep: "r"},
		{get: "out", matches: "\\[expected a top-level value: a string, but it is boolean false\\]", why: "the type is wrong"},
		{call: "harness.declaredRunOutput", args: [["typesJsonHolds"]], holds: {exit: 1}, why: "the values `json` names hold and the type does not: still a failure"},
		{keep: "r"},
		{get: "out", matches: "\\[expected a top-level value: a number, but it is boolean false\\]"},
		{call: "harness.declaredRunOutput", args: [["typesMissing"]], holds: {exit: 1}},
		{keep: "r"},
		{get: "out", matches: "\\[expected a top-level other: a number, but the answer has no top-level other\\]", why: "only nested"},
		{call: "harness.declaredRunOutput", args: [["typesAway"]], holds: {exit: 1}, why: "an answer from another origin"},
		{keep: "r"},
		{get: "out", matches: "^(?![\\s\\S]*\"value\":false)[\\s\\S]*(another origin's answer, not quoted; wanted jsonTypes value: string)", why: "says what the step wanted, never what the other origin answered"},
		{call: "harness.declaredRunOutput", args: [["typesNotJson"]], holds: {exit: 1}},
		{keep: "r"},
		{get: "out", matches: "\\[expected a top-level value: a boolean, but the answer is not JSON\\]", why: "a text that only says `value: false`"},
	]
}
