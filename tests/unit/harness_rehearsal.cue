// The rehearsal's plan (harness/files/tests/scenarios/select.ts, rehearsalPlan, PRONTO-3381) on plain data: no git, no file system.
// Three scenarios a, b, c, each last green at `b1`, steps and env as now, the last full rehearsal an hour ago; each case changes one thing.
package unit

_rhRec: {commit: *"b1" | string, tree: "t", rehearsal: *"r1" | string, env: *"e" | string, steps: "s", served: *["GET /"] | [...string], assets: *{} | {[string]: string}}
_rhAll: ["a", "b", "c"]

cases: {
	"a change that is only documentation skips every scenario": {suite: "harness", steps: [
		{call: "harness.plan", expect: {run: [], skip: _rhAll, full: null}},
		{call: "harness.whyOf", args: [{}, "a"], expect: "no file changed since its last green rehearsal concerns it"},
		{call: "harness.plan", args: [{changed: {b1: ["docs/x.md", "journal/a.html", "tests/unit/a.cue", "tests/scenarios/other.cue", "../other/src/page.html", "../../docs/a.html"]}}], expect: {run: [], skip: _rhAll, full: null}, why: "docs, unit cases, another scenario's CUE, a sibling app and the repository's docs are the selector's own inert files"},
	]}
	"a file nothing names is attributed to no scenario, and every one runs": {suite: "harness", steps: [
		{call: "harness.plan", args: [{changed: {b1: ["src/x.go"]}}], expect: {run: _rhAll, skip: [], full: null}},
		{call: "harness.whyOf", args: [{changed: {b1: ["src/x.go"]}}, "a"], expect: "src/x.go is attributed to no scenario"},
	]}
	"a file a scenario's request named is the reason that scenario runs": {suite: "harness", steps: [
		{call: "harness.whyOf", args: [{changed: {b1: ["public/menu.html"]}, records: {a: _rhRec, b: _rhRec & {served: ["GET /menu.html"]}, c: _rhRec}}, "b"], expect: "public/menu.html is named by a request it made"},
	]}
	"the app's declared inert prefixes skip, and so do derived ones": {suite: "harness", steps: [
		{call: "harness.plan", args: [{changed: {b1: ["deploy/x.yaml"]}, inert: ["^deploy/"]}], expect: {run: [], skip: _rhAll, full: null}},
		{call: "harness.plan", args: [{changed: {b1: ["spec/a.cue"]}, derived: ["spec/"]}], expect: {run: [], skip: _rhAll, full: null}, why: "derived is judged as the diff judges it (its generated file is in the same change): not a reason to run all in v1"},
	]}
	"the runner, a helper, a pin or a fixture concerns every scenario that has a record": {suite: "harness", steps: [
		{call: "harness.plan", args: [{changed: {b1: ["tests/scenarios.ts"]}}], expect: {run: _rhAll, skip: [], full: null}},
		{call: "harness.plan", args: [{changed: {b1: ["mise.lock"]}}], expect: {run: _rhAll, skip: [], full: null}},
	]}
	"a scenario with no record runs alone, the others are judged": {suite: "harness", steps: [
		{call: "harness.plan", args: [{records: {a: _rhRec, b: null, c: _rhRec}}], expect: {run: ["b"], skip: ["a", "c"], full: null}},
		{call: "harness.whyOf", args: [{records: {a: _rhRec, b: null, c: _rhRec}}, "b"], expect: "it has no record of a green rehearsal"},
	]}
	"a scenario whose steps changed runs": {suite: "harness", steps: [
		{call: "harness.plan", args: [{steps: {a: "s", b: "other", c: "s"}}], expect: {run: ["b"], skip: ["a", "c"], full: null}},
	]}
	"a record whose commit is not an ancestor of HEAD, or whose change git cannot say, runs": {suite: "harness", steps: [
		{call: "harness.plan", args: [{records: {a: _rhRec, b: _rhRec & {commit: "b2"}, c: _rhRec}, changed: {b1: [], b2: []}, ancestor: {b1: true, b2: false}}], expect: {run: ["b"], skip: ["a", "c"], full: null}},
		{call: "harness.plan", args: [{records: {a: _rhRec, b: _rhRec & {commit: "b2"}, c: _rhRec}, changed: {b1: [], b2: null}, ancestor: {b1: true, b2: true}}], expect: {run: ["b"], skip: ["a", "c"], full: null}},
	]}
	"each scenario is judged from its own base commit": {suite: "harness", steps: [
		{call: "harness.plan", args: [{records: {a: _rhRec, b: _rhRec & {commit: "b2"}, c: _rhRec}, changed: {b1: ["src/x.go"], b2: ["README.md"]}, ancestor: {b1: true, b2: true}}], expect: {run: ["a", "c"], skip: ["b"], full: null}},
	]}
	"a record of another runner makes every scenario run": {suite: "harness", steps: [
		{call: "harness.plan", args: [{records: {a: _rhRec, b: _rhRec & {env: "x"}, c: _rhRec}}], expect: {run: _rhAll, skip: [], full: "the runner, schema, SLOW, Deno or shared scenario CUE is not as at a record's rehearsal"}},
		{call: "harness.plan", args: [{env: "now"}], expect: {run: _rhAll, skip: [], full: "the runner, schema, SLOW, Deno or shared scenario CUE is not as at a record's rehearsal"}},
	]}
	"a database migration, a flags file, and a tool pin or file outside the app run everything": {suite: "harness", steps: [
		{call: "harness.plan", args: [{changed: {b1: ["services/database/migrations/0002.sql"]}}], expect: {run: _rhAll, skip: [], full: "services/database/migrations/0002.sql is a database migration"}},
		{call: "harness.plan", args: [{changed: {b1: ["raw-migrations/700_x.sql"]}}], expect: {run: _rhAll, skip: [], full: "raw-migrations/700_x.sql is a database migration"}},
		{call: "harness.plan", args: [{changed: {b1: [".pronto/database/migrations/016_a.sql"]}}], expect: {run: _rhAll, skip: [], full: ".pronto/database/migrations/016_a.sql is a database migration"}},
		{call: "harness.plan", args: [{changed: {b1: [".pronto/database/pgroll/0100_b.json"]}}], expect: {run: _rhAll, skip: [], full: ".pronto/database/pgroll/0100_b.json is a database migration"}},
		{call: "harness.plan", args: [{changed: {b1: ["apps/x/raw-migrations/1.sql"]}}], expect: {run: _rhAll, skip: [], full: "apps/x/raw-migrations/1.sql is a database migration"}, why: "under any folder"},
		{call: "harness.plan", args: [{changed: {b1: ["db/m/1.sql"]}, migrations: ["db/m/"]}], expect: {run: _rhAll, skip: [], full: "db/m/1.sql is a database migration"}, why: "the prefixes can be given"},
		{call: "harness.plan", args: [{changed: {b1: ["raw-migrations/1.sql"]}, migrations: ["db/m/"]}], expect: {run: _rhAll, skip: [], full: null}, why: "given, the list is the list (the file is then unattributed)"},
		{call: "harness.whyOf", args: [{changed: {b1: ["raw-migrations/1.sql"]}, migrations: ["db/m/"]}, "a"], expect: "raw-migrations/1.sql is SQL that cannot be read", why: "judged as any other file: SQL nobody gave"},
		{call: "harness.plan", args: [{changed: {b1: ["services/database/sql/011_x.sql"]}}], expect: {run: _rhAll, skip: [], full: "services/database/sql/011_x.sql is a database migration"}, why: "Studio's raw migrations"},
		{call: "harness.plan", args: [{changed: {b1: ["services/database/pgroll/1.json"]}}], expect: {run: _rhAll, skip: [], full: "services/database/pgroll/1.json is a database migration"}},
		{call: "harness.plan", args: [{changed: {b1: ["flags/flags.sql"]}, migrations: ["flags/flags.sql"]}], expect: {run: _rhAll, skip: [], full: "flags/flags.sql is a database migration"}, why: "a declared file entry"},
		{call: "harness.plan", args: [{changed: {b1: ["flags/flags.sql.md"]}, migrations: ["flags/flags.sql"]}], expect: {run: [], skip: _rhAll, full: null}, why: "a file entry matches exactly"},
		{call: "harness.plan", args: [{changed: {b1: ["db/m/1.sql"]}, migrations: ["^db/m"]}], expect: {run: _rhAll, skip: [], full: "db/m/1.sql is a database migration"}, why: "a leading ^ is dropped, a folder gets its slash"},
		{call: "harness.plan", args: [{changed: {b1: ["db/mx/1.sql"]}, migrations: ["/db/m"]}], expect: {run: _rhAll, skip: [], full: null}, why: "a leading / is dropped; db/m is not db/mx"},
		{call: "harness.plan", args: [{changed: {b1: ["xraw-migrations/a.sql", "raw-migrations.md"]}}], expect: {run: _rhAll, skip: [], full: null}, why: "near misses are no migration (unattributed files run, no full)"},
		{call: "harness.plan", args: [{changed: {b1: ["db/anywhere/1.sql"]}, migrations: null}], expect: {run: _rhAll, skip: [], full: "db/anywhere/1.sql is a database migration"}, why: "no list given: every .sql file counts, a full run, never none"},
		{call: "harness.plan", args: [{changed: {b1: [".pronto/database/pgroll/0100_b.json"]}, migrations: null}], expect: {run: _rhAll, skip: [], full: ".pronto/database/pgroll/0100_b.json is a database migration"}, why: "no list given: a pgroll migration is JSON, and counts"},
		{call: "harness.plan", args: [{changed: {b1: ["docs/x.md"]}, migrations: null}], expect: {run: [], skip: _rhAll, full: null}, why: "no list given: a file that is no SQL is judged as any other"},
		{call: "harness.plan", args: [{changed: {b1: ["../other/raw-migrations/x.sql"]}}], expect: {run: [], skip: _rhAll, full: null}, why: "a sibling app's migration is not this app's"},
		{call: "harness.plan", args: [{changed: {b1: ["flags_spec.cue"]}}], expect: {run: _rhAll, skip: [], full: "flags_spec.cue holds the flags"}},
		{call: "harness.plan", args: [{changed: {b1: ["flags/flags.json"]}}], expect: {run: _rhAll, skip: [], full: "flags/flags.json holds the flags"}},
		{call: "harness.plan", args: [{changed: {b1: ["../../mise.lock"]}}], expect: {run: _rhAll, skip: [], full: "../../mise.lock is outside the app"}},
		{call: "harness.plan", args: [{changed: {b1: ["../../tools/x.nu"]}}], expect: {run: _rhAll, skip: [], full: "../../tools/x.nu is outside the app"}},
		{call: "harness.plan", args: [{changed: {b1: ["../other/x.ts"]}}], expect: {run: [], skip: _rhAll, full: null}, why: "a sibling app's file concerns none"},
	]}
	"a full rehearsal is due every 24 hours or 6 releases, never on record, or when asked": {suite: "harness", steps: [
		{call: "harness.plan", args: [{lastFull: {at: "2026-12-08T11:59:00Z", releases: 1}}], expect: {run: _rhAll, skip: [], full: "the last full rehearsal is older than 24 h"}},
		{call: "harness.plan", args: [{lastFull: {at: "2026-12-08T12:00:00Z", releases: 1}}], expect: {run: [], skip: _rhAll, full: null}, why: "exactly 24 h is not older"},
		{call: "harness.plan", args: [{lastFull: {at: "2026-12-09T11:00:00Z", releases: 6}}], expect: {run: _rhAll, skip: [], full: "6 releases since the last full rehearsal (every 6)"}},
		{call: "harness.plan", args: [{lastFull: {at: "2026-12-09T11:00:00Z", releases: 5}}], expect: {run: [], skip: _rhAll, full: null}},
		{call: "harness.plan", args: [{lastFull: {at: null, releases: 0}}], expect: {run: _rhAll, skip: [], full: "no full rehearsal on record"}},
		{call: "harness.plan", args: [{fullEvery: {hours: 1, releases: 6}, lastFull: {at: "2026-12-09T09:00:00Z", releases: 1}}], expect: {run: _rhAll, skip: [], full: "the last full rehearsal is older than 1 h"}, why: "the intervals are parameters"},
		{call: "harness.plan", args: [{forceFull: true}], expect: {run: _rhAll, skip: [], full: "REHEARSE_FULL is set"}},
	]}
	"what failed before, production, slow and kill scenarios always run": {suite: "harness", steps: [
		{call: "harness.plan", args: [{failedBefore: ["a"], scenarios: [{id: "a"}, {id: "b", production: true}, {id: "c", slow: true}, {id: "d", kill: true}, {id: "e"}, {id: "f"}], records: {a: _rhRec, b: _rhRec, c: _rhRec, d: _rhRec, e: _rhRec, f: _rhRec}, steps: {a: "s", b: "s", c: "s", d: "s", e: "s", f: "s"}, kill: ["e"]}], expect: {run: ["a", "b", "c", "d", "e"], skip: ["f"], full: null}},
		{call: "harness.whyOf", args: [{failedBefore: ["a"]}, "a"], expect: "it failed in an earlier rehearsal"},
		{call: "harness.whyOf", args: [{scenarios: [{id: "a", production: true}]}, "a"], expect: "it is a production scenario"},
	]}
	"a client source is judged by the bytes of the assets a scenario recorded": {suite: "harness", steps: [
		{call: "harness.plan", args: [{changed: {b1: ["web/app.js"]}, client: ["web/"], records: {a: _rhRec & {assets: {"/app.js": "h1"}}, b: _rhRec & {assets: {"/app.js": "h0"}}, c: _rhRec}, assetsNow: {"/app.js": "h1"}}], expect: {run: ["b", "c"], skip: ["a"], full: null}, why: "a is as it was, b's asset moved, c recorded none"},
		{call: "harness.whyOf", args: [{changed: {b1: ["web/app.js"]}, client: ["web/"], records: {a: _rhRec & {assets: {"/app.js": "h1"}}, b: _rhRec, c: _rhRec}}, "a"], expect: "web/app.js is a client source whose bytes are not known here"},
	]}
	"a scenario on the exact tree of its record is skipped whatever else changed, once its base is known an ancestor": {suite: "harness", steps: [
		{call: "harness.plan", args: [{tree: "t", changed: {b1: ["src/x.go"]}}], expect: {run: [], skip: _rhAll, full: null}},
		{call: "harness.plan", args: [{tree: "t", changed: {b1: ["src/x.go"]}, ancestor: {b1: false}}], expect: {run: _rhAll, skip: [], full: null}, why: "a record on another history is no evidence, whatever its tree key"},
		{call: "harness.plan", args: [{tree: "t", changed: {b1: null}}], expect: {run: _rhAll, skip: [], full: null}},
	]}
	"only a record of a rehearsal the caller calls green counts": {suite: "harness", steps: [
		{call: "harness.plan", args: [{greenRehearsals: ["r1"]}], expect: {run: [], skip: _rhAll, full: null}},
		{call: "harness.plan", args: [{greenRehearsals: ["r0"]}], expect: {run: _rhAll, skip: [], full: null}},
		{why: "no list of green rehearsals given: no record counts", call: "harness.plan", args: [{greenRehearsals: null}], expect: {run: _rhAll, skip: [], full: null}},
		{call: "harness.plan", args: [{greenRehearsals: ["r1"], records: {a: _rhRec, b: _rhRec & {rehearsal: "r9"}, c: _rhRec & {rehearsal: ""}}}], expect: {run: ["b", "c"], skip: ["a"], full: null}},
		{call: "harness.whyOf", args: [{greenRehearsals: ["r1"], records: {a: _rhRec & {rehearsal: ""}, b: _rhRec, c: _rhRec}}, "a"], expect: "it has no record of a green rehearsal"},
	]}
	"a malformed record never skips": {suite: "harness", steps: [
		{call: "harness.plan", args: [{records: {a: {env: "e", steps: "s"}, b: _rhRec, c: _rhRec}}], expect: {run: ["a"], skip: ["b", "c"], full: null}, why: "no commit: not an ancestor of anything"},
		{call: "harness.plan", args: [{records: {a: {rehearsal: "r1"}, b: _rhRec, c: _rhRec}}], expect: {run: _rhAll, skip: [], full: "the runner, schema, SLOW, Deno or shared scenario CUE is not as at a record's rehearsal"}, why: "no env: not the env now"},
	]}
	"a last full rehearsal dated in the future forces a full run": {suite: "harness", steps: [
		{call: "harness.plan", args: [{lastFull: {at: "2026-12-09T13:00:00Z", releases: 0}}], expect: {run: _rhAll, skip: [], full: "the last full rehearsal is dated in the future"}},
	]}
	"flags files are found by name anywhere, and the list can be given": {suite: "harness", steps: [
		{call: "harness.plan", args: [{changed: {b1: ["spec/flags.cue"]}}], expect: {run: _rhAll, skip: [], full: "spec/flags.cue holds the flags"}},
		{call: "harness.plan", args: [{changed: {b1: ["flags_spec.cue"]}}], expect: {run: _rhAll, skip: [], full: "flags_spec.cue holds the flags"}},
		{call: "harness.plan", args: [{changed: {b1: ["spec/flags.cue"]}, flagFiles: ["other.cue"]}], expect: {run: _rhAll, skip: [], full: null}, why: "given, the list is the list (the file is then unattributed, not the flags)"},
	]}
	"SQL a scenario's requests did not touch is skipped, what they did is run": {suite: "harness", steps: [
		{call: "harness.plan", args: [{changed: {b1: ["db/a.sql"]}, sql: {"db/a.sql": "create table other_t (id int);"}, records: {a: _rhRec & {served: ["GET /crud/menu"]}, b: _rhRec & {served: ["GET /crud/other_t"]}, c: _rhRec & {served: ["GET /crud/menu"]}}}], expect: {run: ["b"], skip: ["a", "c"], full: null}},
		{call: "harness.plan", args: [{changed: {b1: ["db/a.sql"]}}], expect: {run: _rhAll, skip: [], full: null}, why: "SQL that cannot be read runs everything"},
	]}
	"the ledger: a failed scenario's record is removed, a green one written only when nothing objects": {suite: "harness", steps: [
		{call: "harness.ledgerPlan", args: [{commit: "c1", rehearsal: "r1", ran: ["a", "b", "c"], failed: ["b"]}], expect: {write: ["a", "c"], remove: ["b"], skipped: null}},
		{call: "harness.ledgerPlan", args: [{commit: "c1", rehearsal: "r1", clean: false, ran: ["a", "b"], failed: ["b"]}], expect: {write: [], remove: ["b"], skipped: "the app folder has uncommitted or untracked changes"}, why: "a failure's record goes whatever else"},
		{call: "harness.ledgerPlan", args: [{commit: "c2", rehearsal: "r1", ran: ["a"]}], expect: {write: [], remove: [], skipped: "HEAD is not SCENARIOS_LEDGER_COMMIT"}},
		{call: "harness.ledgerPlan", args: [{commit: "c1", head: null, rehearsal: "r1", ran: ["a"]}], expect: {write: [], remove: [], skipped: "HEAD is not SCENARIOS_LEDGER_COMMIT"}, why: "git cannot say"},
		{call: "harness.ledgerPlan", args: [{commit: "c1", ran: ["a"]}], expect: {write: [], remove: [], skipped: "SCENARIOS_LEDGER_REHEARSAL is not set"}},
		{call: "harness.ledgerPlan", args: [{commit: "c1", rehearsal: "", ran: ["a"]}], expect: {write: [], remove: [], skipped: "SCENARIOS_LEDGER_REHEARSAL is not set"}},
		{call: "harness.ledgerPlan", args: [{rehearsal: "r1", ran: ["a"]}], expect: {write: [], remove: [], skipped: "SCENARIOS_LEDGER_COMMIT is not set"}},
		{call: "harness.ledgerPlan", args: [{commit: "c1", rehearsal: "r1", treeSame: false, ran: ["a"], failed: ["z"]}], expect: {write: [], remove: ["z"], skipped: "the tree changed during the run"}},
	]}
	"a ledger path is a scenario id's file and nothing else": {suite: "harness", steps: [
		{call: "harness.ledgerPathOf", args: ["/l", "menu_1.x-y"], expect: "/l/menu_1.x-y.json"},
		{call: "harness.ledgerPathOf", args: ["/l", "../x"], expect: "refused: not a scenario id for the ledger: ../x"},
		{call: "harness.ledgerPathOf", args: ["/l", "a/b"], expect: "refused: not a scenario id for the ledger: a/b"},
		{call: "harness.ledgerPathOf", args: ["/l", ".."], expect: "refused: not a scenario id for the ledger: .."},
		{call: "harness.ledgerPathOf", args: ["/l", ""], expect: "refused: not a scenario id for the ledger: "},
	]}
	"the by-hand diff's per-file rule, which the plan shares": {suite: "harness", steps: [
		{call: "harness.concern", args: ["README.md"], expect: null},
		{call: "harness.concern", args: ["tests/slow.ts"], expect: "tests/slow.ts is the runner's, a helper, a fixture or a pin"},
		{call: "harness.concern", args: ["web/app.js", [], {client: ["web/"]}], expect: {client: "web/app.js"}},
		{call: "harness.concern", args: ["web/a.mp3", [], {client: ["web/"]}], expect: "web/a.mp3 is a client source whose bytes are not judged"},
		{call: "harness.concern", args: ["menu.html", ["GET /menu.html"]], expect: "menu.html is named by a request it made"},
		{call: "harness.concern", args: ["src/x.go", ["GET /"]], expect: "src/x.go is attributed to no scenario"},
		{call: "harness.concern", args: ["store.go", [], {live: ["^store"]}], expect: "store.go is run by the app while the scenario does"},
	]}
	"which mode select() runs in: the gate as always, the ledger alone in a release pass, else none": {suite: "harness", steps: [
		{call: "harness.modeOf", args: [{drivers: "all"}], expect: "gate"},
		{call: "harness.modeOf", args: [{reuse: "1"}], expect: "gate"},
		{call: "harness.modeOf", args: [{drivers: "all", ledger: "/l", ledgerCommit: "c", ledgerRehearsal: "r"}], expect: "gate", why: "both: the gate is the mode, the ledger is written beside it"},
		{call: "harness.modeOf", args: [{ledger: "/l", ledgerCommit: "c", ledgerRehearsal: "r"}], expect: "ledger"},
		{call: "harness.modeOf", args: [{ledger: "/l", ledgerCommit: "c"}], expect: "off", why: "no rehearsal id: nothing could be written"},
		{call: "harness.modeOf", args: [{ledger: "/l", ledgerRehearsal: "r"}], expect: "off"},
		{call: "harness.modeOf", args: [{}], expect: "off"},
		{call: "harness.modeOf", args: [{local: false, drivers: "all"}], expect: "off", why: "a deployed door is never selected"},
		{call: "harness.modeOf", args: [{local: false, ledger: "/l", ledgerCommit: "c", ledgerRehearsal: "r"}], expect: "off", why: "a deployed door: no ledger either"},
		{call: "harness.modeOf", args: [{local: false, reuse: "1"}], expect: "off"},
	]}
	"ledger mode: a release pass under SCENARIOS_ALL with no drivers writes the green ids' ledger, drops the failed, skips nothing and writes no by-hand record": {suite: "harness", steps: [
		{call: "harness.ledgerRun", args: [{SCENARIOS_ALL: "1", SCENARIOS_LEDGER: "$DIR/ledger", SCENARIOS_LEDGER_COMMIT: "$HEAD", SCENARIOS_LEDGER_REHEARSAL: "r1"}, ["a", "b"], ["b"]]},
		{keep: "r"},
		{get: "run", expect: ["a", "b", "c"], why: "nothing selected, nothing skipped"},
		{use: "r"},
		{get: "cached", expect: []},
		{use: "r"},
		{get: "ledger", expect: ["a.json"], why: "a written, b's older record removed, c did not run"},
		{use: "r"},
		{get: "byHand", expect: [], why: "the by-hand cache is not written in this mode"},
		{use: "r"},
		{get: "served", expect: ["GET /x.js"]},
		{use: "r"},
		{get: "assets", expect: {"/x.js": "h1"}},
		{use: "r"},
		{get: "commitOk", expect: true},
		{use: "r"},
		{get: "steps", expect: true, why: "the steps hash is the one stepsHash gives a caller"},
	]}
	"a ledger that cannot be written is said and passed over, never thrown: the by-hand side is untouched": {suite: "harness", steps: [
		{call: "harness.ledgerRun", args: [{INTEGRATE_LOCAL_DRIVERS: "all", SCENARIOS_ALL: "1", SCENARIOS_LEDGER: "$DIR/ledger", SCENARIOS_LEDGER_COMMIT: "$HEAD", SCENARIOS_LEDGER_REHEARSAL: "r1"}, ["a"], ["b"], {blocked: true}]},
		{keep: "r"},
		{get: "said", expect: ["scenarios: the rehearsal ledger is not written: <error>", "scenarios: the rehearsal ledger is not written: <error>"], why: "the ledger folder cannot be made (a file is there): the removal of b's record and the write of a's each fail and are said as failures, not as the decision's skips (those lines keep their reasons); nothing throws"},
		{use: "r"},
		{get: "byHand", expect: ["a."], why: "the gate's own record is written as ever"},
	]}
	"a setup failure in ledger mode is said, nothing is thrown, and every scenario runs": {suite: "harness", steps: [
		{call: "harness.ledgerRun", args: [{SCENARIOS_ALL: "1", SCENARIOS_LEDGER: "$DIR/ledger", SCENARIOS_LEDGER_COMMIT: "$HEAD", SCENARIOS_LEDGER_REHEARSAL: "r1"}, ["a"], [], {more: {outside: ["("]}}]},
		{keep: "r"},
		{get: "said", expect: ["scenarios: the rehearsal ledger is not written: <error>"], why: "a pattern that is no regular expression, found while keying the tree"},
		{use: "r"},
		{get: "run", expect: ["a", "b", "c"]},
		{use: "r"},
		{get: "ledger", expect: ["b.json"], why: "nothing written or removed"},
		{use: "r"},
		{get: "byHand", expect: []},
	]}
	"an id the ledger refuses is skipped with a line, the other ids are still written": {suite: "harness", steps: [
		{call: "harness.ledgerRun", args: [{SCENARIOS_ALL: "1", SCENARIOS_LEDGER: "$DIR/ledger", SCENARIOS_LEDGER_COMMIT: "$HEAD", SCENARIOS_LEDGER_REHEARSAL: "r1"}, ["a", "bad/id"], [], {ids: ["a", "bad/id"]}]},
		{keep: "r"},
		{get: "said", expect: ["scenarios: the rehearsal ledger is not written: not a scenario id for the ledger: bad/id"]},
		{use: "r"},
		{get: "ledger", expect: ["a.json", "b.json"], why: "a written, the seeded b.json untouched"},
		{use: "r"},
		{get: "byHand", expect: []},
	]}
	"ledger mode off: no ledger variables, and a run with SCENARIOS_ALL alone does what it did": {suite: "harness", steps: [
		{call: "harness.ledgerRun", args: [{SCENARIOS_ALL: "1"}, ["a", "b"], ["b"]]},
		{keep: "r"},
		{get: "ledger", expect: ["b.json"], why: "the ledger is untouched"},
		{use: "r"},
		{get: "byHand", expect: []},
		{use: "r"},
		{get: "run", expect: ["a", "b", "c"]},
	]}
	"the by-hand gate still writes its records, and the ledger beside them when named": {suite: "harness", steps: [
		{call: "harness.ledgerRun", args: [{INTEGRATE_LOCAL_DRIVERS: "all", SCENARIOS_ALL: "1", SCENARIOS_LEDGER: "$DIR/ledger", SCENARIOS_LEDGER_COMMIT: "$HEAD", SCENARIOS_LEDGER_REHEARSAL: "r1"}, ["a"], ["b"]]},
		{keep: "r"},
		{get: "byHand", expect: ["a."], why: "a green id's by-hand record (its env hash stripped), none for the failed"},
		{use: "r"},
		{get: "ledger", expect: ["a.json"]},
	]}
	"the steps hash is the sha-256 of the scenario's JSON": {suite: "harness", steps: [
		{call: "harness.stepsOf", args: [{id: "a"}], expect: "8489a5deb454a360345c7868bca8672de92b446caf3d3b014af6a56e3d549d30"},
	]}
	"migrationDirs: the defaults, and what the app declares in .pronto/check-inputs.json": {suite: "harness", steps: [
		{call: "harness.migrationDirsOf", args: [null], expect: [".pronto/database/migrations/", ".pronto/database/pgroll/", "raw-migrations/", "services/database/migrations/", "services/database/pgroll/", "services/database/sql/"], why: "no file declares nothing"},
		{call: "harness.migrationDirsOf", args: ["{not json"], expect: [".pronto/database/migrations/", ".pronto/database/pgroll/", "raw-migrations/", "services/database/migrations/", "services/database/pgroll/", "services/database/sql/"], why: "a malformed file declares nothing"},
		{call: "harness.migrationDirsOf", args: [#"{"rawMigrations": [{"src": "sql/009.sql"}, {"src": "flags/flags.sql"}, {"src": "raw-migrations/1.sql"}, {"src": "../x/y.sql"}, {"src": "services/database/sql/2.sql"}, {"name": "no src"}, {"src": 3}]}"#], expect: [".pronto/database/migrations/", ".pronto/database/pgroll/", "flags/flags.sql", "raw-migrations/", "raw-migrations/1.sql", "services/database/migrations/", "services/database/pgroll/", "services/database/sql/", "services/database/sql/2.sql", "sql/", "sql/009.sql"], why: "each src exactly, the folder of one named sql or *migrations whole (flags/ is not), a sibling's and a malformed entry left out"},
		{call: "harness.migrationDirsOf", args: [#"{"rawMigrations": "no"}"#], expect: [".pronto/database/migrations/", ".pronto/database/pgroll/", "raw-migrations/", "services/database/migrations/", "services/database/pgroll/", "services/database/sql/"]},
	]}
	"ONLY: unset runs every scenario, an absent id fails, ONLY_ABSENT=pass says it and goes on": {suite: "harness", steps: [
		{call: "harness.onlyOf", args: [null, ["a", "b"], false], expect: {only: null, absent: [], fail: false}},
		{call: "harness.onlyOf", args: ["a", ["a", "b"], false], expect: {only: ["a"], absent: [], fail: false}},
		{call: "harness.onlyOf", args: ["a,x", ["a", "b"], false], expect: {only: ["a", "x"], absent: ["x"], fail: true}, why: "a real absent id still fails as before"},
		{call: "harness.onlyOf", args: ["a,x", ["a", "b"], true], expect: {only: ["a", "x"], absent: ["x"], fail: false}},
	]}
	"an empty ONLY with ONLY_ABSENT=pass is zero scenarios, not an absent id, and does not fail": {suite: "harness", steps: [
		{call: "harness.onlyOf", args: ["", ["a", "b"], true], expect: {only: [], absent: [], fail: false}, why: "the bisect's list of failing ids may be empty"},
		{call: "harness.onlyOf", args: ["a,,b", ["a", "b"], true], expect: {only: ["a", "b"], absent: [], fail: false}},
		{call: "harness.onlyOf", args: ["", ["a", "b"], false], expect: {only: [""], absent: [""], fail: true}, why: "without ONLY_ABSENT it fails as today"},
	]}
}
