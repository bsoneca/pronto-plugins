# pronto-flags' live commands (flags/live.nu) on an app that opted in to upstream's flags (flagsUpstream), against a real database
# engine: flagsLive.database is fake_pg.ts, a psql stand-in over PGlite that holds the app's generated SQL (flagd.sql, so the real
# pronto_flags.put_both) and upstream's store (UPSTREAM_STORE_SQL, else the stand-in of standin.ts). Every case reads what the
# database holds afterwards, in both stores. The bucket is a directory (flagsLive.dir), the mirror an ssh stand-in; flagd's
# OFREP answer is fake_ofrep.py. What this does not run: upstream's PL/V8 evaluator (a stand-in answers for it), flagd, a cluster.
#   ./saytw --script tools.nu nu flags/test/upstream_live_test.nu

$env.GIT_AUTHOR_NAME = "t"
$env.GIT_AUTHOR_EMAIL = "t@example.com"
$env.GIT_COMMITTER_NAME = "t"
$env.GIT_COMMITTER_EMAIL = "t@example.com"

const here = path self .
let real = $env.SAYT_MISE_BIN
let dir = (mktemp -d)
let up = $"($dir)/up"
mkdir $up
"package up\n" | save $"($up)/program.cue"
'[tools]
"github:cue-lang/cue" = "0.16.1"
' | save $"($up)/.mise.toml"
^$real trust -q $"($up)/.mise.toml"
^$real exec deno@2.5.0 -- deno run --no-config --allow-read --allow-write $"($here)/../install.ts" $up | ignore
$"package up\nflags: [string]: liveWaived: \"fixture: the cases below flip flags with no production scenario\"\n" | save -f $"($up)/flags_waive.cue"
"package up\nflagsUpstream: true\n" | save -f $"($up)/upstream.cue"

let deno = (^$real exec deno@2.5.0 -- which deno | str trim)
let pgdir = $"($dir)/pgdata"
let pgcmd = $"($deno) run --no-config --allow-read --allow-write --allow-env --allow-net ($here)/fake_pg.ts ($pgdir)"
let bin = $"($dir)/bin"
mkdir $bin
let sent = $"($dir)/ssh-sent"
$"#!/bin/sh\ncase \"$*\" in *\"get deployments\"*) exec python3 ($here)/fake_deployments.py \"$*\" ;; esac\necho \"$@\" >> ($sent).args\ncat > ($sent)\n" | save -f $"($bin)/ssh"
^chmod +x $"($bin)/ssh"
let ustore = $"(($up | path expand))/flagstore"
let jfile = $"($dir)/journal.jsonl"
let acct = "0b0b0b0b-0000-4000-8000-000000000001"

def check [ok: bool, what: string] { if not $ok { error make {msg: $"failed: ($what)"} }; print $"ok: ($what)" }
def flat []: string -> string { $in | str replace -a -r '\s*\n\s*\|?\s*' " " }

# The app's spec: up_a (the flag the cases flip), up_b (accounts), and up_c where a release adds it.
def uspec [a: bool, c: any = null, retired: any = false, accts: bool = true, fresh: bool = false, bdef: bool = false] {
	let who = if $accts { $"[\"($acct)\"]" } else { "[]" }
	let extra = (if $c == null { "" } else { $"flags: up_c: {default: ($c), local: false}\n" }) + (if $retired == "on" { "flags: up_r: {default: true, local: false}\n" } else if $retired { "flags: up_r: {default: false, local: false}\n" } else { "" }) + (if $fresh { $"flags: up_n: {default: false, local: true, accounts: [\"($acct)\"]}\n" } else { "" })
	$"package up
flags: up_a: {default: ($a), local: true}
flags: up_b: {default: ($bdef), local: false, accounts: ($who)}
($extra)flagsLive: {dir: \"flagstore\", url: \"https://up.example\", database: \"($pgcmd)\", mirrors: [{ssh: \"ops@node.example\", namespace: \"up\", configMap: \"up-flags\"}]}
" | save -f $"($up)/flags_spec.cue"
}
def cue-out [expr: string, kind: string]: nothing -> string {
	let r = (do { cd $up; ^$real exec -- cue export . -e $expr --out $kind } | complete)
	if $r.exit_code != 0 { error make {msg: $"cue export ($expr): ($r.stderr)"} }
	$r.stdout
}
def pg [...args: string] { ^$deno run --no-config --allow-read --allow-write --allow-env --allow-net $"($here)/fake_pg.ts" $pgdir ...$args }
# A release: the migration replayed, then upstream's seed of the release's flags (a flag it adds is unpinned and has no live value).
def release [fresh: bool = false] {
	cue-out flagd.sql text | save -f $"($dir)/flagd.sql"
	cue-out flagd.upstream.document json | save -f $"($dir)/updoc.json"
	if $fresh { pg init $"($dir)/flagd.sql" } else { pg exec $"($dir)/flagd.sql" }
	pg seed $"($dir)/updoc.json"
}
def q [sql: string]: nothing -> list<string> { pg query $sql | lines }
# What the database holds of a flag: ours (the live document's default), upstream's (override and resolved value).
def live-default [f: string]: nothing -> any { let r = (q $"SELECT doc->'flags'->'($f)'->'variants'->>\(doc->'flags'->'($f)'->>'defaultVariant'\) FROM pronto_flags.live"); if ($r | is-empty) or ($r | first | is-empty) { null } else { $r | first } }
def up-value [f: string]: nothing -> string { q $"SELECT pronto_flags.resolved\('($f)', NULL\)->>'value'" | first }
def pinned [f: string]: nothing -> string { q $"SELECT coalesce\(override_variant, '-'\) FROM pronto_flags.definitions WHERE key = '($f)'" | first | default "" }
def both [f: string]: nothing -> string { $"live ((live-default $f)), upstream ((up-value $f))" }
def bucket-default [f: string]: nothing -> any { let d = (open $"($ustore)/flags.json" | get flags | get -o $f); if $d == null { null } else { $d.variants | get $d.defaultVariant } }
def mirror-default [f: string]: nothing -> any { let d = (open --raw $sent | from json | get data."flags.json" | from json | get flags | get -o $f); if $d == null { null } else { $d.variants | get $d.defaultVariant } }
def versions []: nothing -> int { glob $"($ustore)/versions/*.meta.json" | length }

def ulive [args: list<string>, extra: record = {}] {
	with-env ({SAYT_MISE_BIN: $"($here)/fake_mise.sh", REAL_MISE: $real, FAKE_GCLOUD_STATE: $"($dir)/gcloud.json", FLAGS_OFREP_CMD: $"python3 ($here)/fake_ofrep.py", FAKE_OFREP_FILE: $"($ustore)/flags.json", FLAGS_POLL_SEC: "0.01", FLAGS_WAIT_SEC: "0.1", PRONTO_FLAGS_JOURNAL: $jfile, PRONTO_FLAGS_RECORD: "off", PATH: ([$bin] | append $env.PATH)} | merge $extra) {
		^$nu.current-exe $"($here)/../live.nu" ...$args | complete
	}
}
def err [r: record]: nothing -> string { $r.stderr | flat }

# ---- The first push, then a flip, then its rollback: both stores hold what the bucket does, every flag pinned ----
uspec false
release true
let s = (ulive [setup $up])
check ($s.exit_code == 0 and (versions) == 1) "setup: the first push is written"
check ((both up_a) == "live false, upstream false" and (pinned up_a) == "off" and (live-default up_b) == "false") "setup: both stores hold the flags, up_a pinned to its declared value"
check (($s.stdout | flat | str contains "written to the database")) "setup: the write says it reached the database"

uspec true
let f = (ulive [push $up --untested "x" --sync up_a])
check ($f.exit_code == 0 and (both up_a) == "live true, upstream true" and (pinned up_a) == "on" and (bucket-default up_a) == true and (mirror-default up_a) == true) "a flip reaches the bucket, the mirror, our store and upstream's"
let rb = (ulive [rollback $up])
check ($rb.exit_code == 0 and (both up_a) == "live false, upstream false" and (pinned up_a) == "off" and (bucket-default up_a) == false) "a rollback reaches both stores"

# ---- A release that changes a declared default: the pin keeps the live value ----
uspec true
release
check ((up-value up_a) == "false" and (pinned up_a) == "off") "a seed with a changed default leaves the pinned flag at its live value"
check ((q "SELECT pronto_flags.use_store('upstream')" | length) == 1) "and the switch to upstream is accepted: every flag is pinned"
q "SELECT pronto_flags.use_store('live')" | ignore

# ---- A failed flip restored across a release that added a flag, the flag's default on and off ----
for def in [true false] {
	uspec false $def
	release
	let v0 = (versions)
	let live_c = (live-default up_c)
	check ($live_c == null and (up-value up_c) == ($def | into string) and (pinned up_c) == "-") $"a flag a release adds \(default ($def)\): no live value, its declared default applies, unpinned"
	uspec true $def
	let late = (ulive [push $up --untested "x" --sync up_a] {FLAGS_OFREP_CMD: "echo '{\"value\": false}'"})
	check ($late.exit_code != 0 and (err $late | str contains "rolled back to version") and not (err $late | str contains "not rolled back")) $"a flip that is not live in time is rolled back \(up_c default ($def)\)"
	check ((both up_a) == "live false, upstream false" and (pinned up_a) == "off" and (bucket-default up_a) == false and (mirror-default up_a) == false and (versions) == $v0 + 2) $"the restore reached the bucket, the mirror and both stores \(up_c default ($def)\)"
	check ((up-value up_c) == ($def | into string) and (live-default up_c) == null) $"the flag the release added is as it was \(up_c default ($def)\)"
}

# ---- A rollback to the version from before that release ----
let hist = (ulive [history $up --json])
let versions_list = ($hist.stdout | from json)
let oldest = ($versions_list | last | get version)
uspec true false
let rbold = (ulive [rollback $up $oldest])
check ($rbold.exit_code == 0 and (both up_a) == "live false, upstream false" and (up-value up_c) == "false") "a rollback to a version from before a release that added a flag is accepted and reaches both stores"

# ---- An emergency off beside drift on an untouched flag and beside a retired flag, the switch at upstream ----
# up_r is live only: a push wrote it while upstream's flags (the last release's) did not list it; a later spec retires it, and no
# release record names it, so the live entry stays (keep-live).
uspec true null true
let on = (ulive [push $up --untested "x" --sync "up_a,up_r" --several "fixture"])
check ($on.exit_code == 0 and (both up_a) == "live true, upstream true" and (live-default up_r) == "false") "up_a is on, and up_r is written to our store alone (upstream does not list it)"
# The switch is at upstream (its owner-only row: use_store would refuse while the stores differ), a release has added up_c that live
# lacks, up_r is live only: the stores differ in flags this push does not name.
q "UPDATE pronto_flags_switch.chosen SET store = 'upstream'" | ignore
uspec false
let off = (ulive [push $up --untested "x" --sync up_a])
check ($off.exit_code == 0 and (both up_a) == "live false, upstream false" and (bucket-default up_a) == false and (live-default up_r) == "false") "an emergency off goes through with the switch at upstream, beside a flag only upstream has and a retired flag only live has"
check ((err $off | str contains "WARNING: the database") and (err $off | str contains "up_c: only in upstream") and (pinned up_c) == "-") "and the differences are said as warnings, the flag it does not name left alone"
uspec true
let on_again = (ulive [push $up --untested "x" --sync up_a])
check ($on_again.exit_code == 0 and (both up_a) == "live true, upstream true") "an on beside the same differences is accepted too"
q "UPDATE pronto_flags_switch.chosen SET store = 'live'" | ignore

# ---- The database fails after the preflight: an on is put back, an off is kept, the same push writes the database ----
uspec false
ulive [push $up --untested "x" --sync up_a] | ignore
uspec true
let v1 = (versions)
let failon = (ulive [push $up --untested "x" --sync up_a] {FAKE_PG_FAIL_WRITE: "1"})
check ($failon.exit_code != 0 and (err $failon | str contains "the database write through") and (err $failon | str contains "hold version") and (err $failon | str contains "again")) "a database failure after the preflight fails the push, saying which store holds what"
check ((bucket-default up_a) == false and (mirror-default up_a) == false and (both up_a) == "live false, upstream false") "a flip that turned a flag on is put back in the bucket and the mirror: no store serves what the database lacks"
let again = (ulive [push $up --untested "x" --sync up_a])
check ($again.exit_code == 0 and (both up_a) == "live true, upstream true" and (bucket-default up_a) == true) "the same push again sends the database write and succeeds"
uspec false
let failoff = (ulive [push $up --untested "x" --sync up_a] {FAKE_PG_FAIL_WRITE: "1"})
check ($failoff.exit_code != 0 and (err $failoff | str contains "only turns flags off") and (err $failoff | str contains "push again to write the database")) "a database failure on an off fails the push and says the off stands where it landed"
check ((bucket-default up_a) == false and (mirror-default up_a) == false and (both up_a) == "live true, upstream true") "the off is kept in the bucket and the mirror; the database still holds the on"
let again_off = (ulive [push $up --untested "x" --sync up_a])
check ($again_off.exit_code == 0 and (both up_a) == "live false, upstream false") "the same push again writes the off to the database"

# ---- A command that exits 0 on a SQL error ----
uspec true
let nv = (versions)
let z = (ulive [push $up --untested "x" --sync up_a] {FAKE_PG_FAIL_CHECK: "1", FAKE_PG_EXIT_ZERO: "1"})
check ($z.exit_code != 0 and (err $z | str contains "would refuse") and (versions) == $nv and (bucket-default up_a) == false) "a preflight that fails with exit 0 is still a refusal, nothing written"
let z2 = (ulive [push $up --untested "x" --sync up_a] {FAKE_PG_FAIL_WRITE: "1", FAKE_PG_EXIT_ZERO: "1"})
check ($z2.exit_code != 0 and (err $z2 | str contains "did not confirm it") and (both up_a) == "live false, upstream false" and (bucket-default up_a) == false) "a write that fails with exit 0 is taken as failed, and a flip is put back"

# ---- A restore the database refuses: an error naming the flag still changed there, never "rolled back" ----
uspec true
rm -f $"($pgdir).commits"
let nr = (ulive [push $up --untested "x" --sync up_a] {FLAGS_OFREP_CMD: "echo '{\"value\": false}'", FAKE_PG_FAIL_WRITE_AFTER: "1"})
check ($nr.exit_code != 0 and (err $nr | str contains "not rolled back") and (err $nr | str contains "up_a remain changed in the database") and not (err $nr | str contains "rolled back to version")) "a restore the database refuses ends as an error naming the flag still changed there"
check ((both up_a) == "live true, upstream true" and (bucket-default up_a) == false and (mirror-default up_a) == false) "the bucket and the mirror hold the off; the database holds the on, as the error says"
rm -f $"($pgdir).commits"
uspec false
let heal = (ulive [push $up --untested "x" --sync up_a])
check ($heal.exit_code == 0 and (both up_a) == "live false, upstream false") "and the push again heals it"

# ---- A stale checkout: it does not know the opt-in, the database has put_both ----
rm -f $"($up)/upstream.cue"
uspec true
let stale = (ulive [push $up --untested "x" --sync up_a])
check ($stale.exit_code == 0 and (both up_a) == "live true, upstream true") "a checkout that does not know the opt-in still writes both stores of a database that has them"
"package up\nflagsUpstream: true\n" | save -f $"($up)/upstream.cue"
uspec false
ulive [push $up --untested "x" --sync up_a] | ignore

# ---- An off-only push is never stopped by the database: a failed preflight is a warning, and the write follows ----
uspec true
ulive [push $up --untested "x" --sync up_a] | ignore
uspec false
let warn_off = (ulive [push $up --untested "x" --sync up_a] {FAKE_PG_FAIL_CHECK: "1"})
check ($warn_off.exit_code == 0 and (err $warn_off | str contains "the push only turns flags off, so it goes on") and (both up_a) == "live false, upstream false" and (bucket-default up_a) == false) "an off whose database check fails goes on, with a warning, and reaches the bucket and both stores"
uspec true
let on_check = (ulive [push $up --untested "x" --sync up_a] {FAKE_PG_FAIL_CHECK: "1"})
check ($on_check.exit_code != 0 and (err $on_check | str contains "would refuse") and (bucket-default up_a) == false) "while an on with a failed check is still refused"

# ---- A fully-off entry that removes a flag's accounts is an off: kept in the bucket when the database fails ----
uspec false null false true
ulive [push $up --untested "x" --sync up_b] | ignore
check ((q $"SELECT doc::text LIKE '%($acct)%' FROM pronto_flags.live" | first) == "true") "up_b names an account in both the bucket and the database"
uspec false null false false
let strip = (ulive [push $up --untested "x" --sync up_b] {FAKE_PG_FAIL_WRITE: "1"})
check ($strip.exit_code != 0 and (err $strip | str contains "only turns flags off") and not ((open --raw $"($ustore)/flags.json") | str contains $acct) and not ((open --raw $sent) | str contains $acct)) "removing a flag's accounts, fully off, is kept in the bucket and the mirror when the database fails"
check ((q $"SELECT doc::text LIKE '%($acct)%' FROM pronto_flags.live" | first) == "true") "and the database still holds the accounts, as the error says"
let strip2 = (ulive [push $up --untested "x" --sync up_b])
check ($strip2.exit_code == 0 and (q $"SELECT doc::text LIKE '%($acct)%' FROM pronto_flags.live" | first) == "false") "the same push again writes the database"
uspec false null false true
ulive [push $up --untested "x" --sync up_b] | ignore

# ---- turns-on, by what the flags answer: the reviewer's table, run directly ----
def entry [default: bool, accounts: list<string> = [], state: string = "ENABLED"]: nothing -> record {
	let t = if ($accounts | is-empty) { {} } else { {targeting: {if: [{in: [{var: "targetingKey"}, $accounts]}, "local", "default"]}} }
	{state: $state, variants: {default: $default, local: true}, defaultVariant: "default"} | merge $t
}
def turns [o: record, n: record]: nothing -> bool {
	^$nu.current-exe -c $"source ($here)/../live.nu; print \(turns-on ($o | to nuon) ($n | to nuon)\)" | str trim | $in == "true"
}
let a1 = "u1"
let a2 = "u2"
check (not (turns {flags: {p: (entry true [$a1])}} {flags: {p: (entry false [$a1])}})) "turns-on: a partial off (default true to false, accounts kept) is an off"
check (turns {flags: {}} {flags: {n: (entry false [$a1])}}) "turns-on: a new flag on for accounts is an on"
check (not (turns {flags: {}} {flags: {n: (entry false)}})) "turns-on: a new flag fully off is an off"
check (not (turns {flags: {p: (entry true)}} {flags: {p: (entry false)}})) "turns-on: an existing flag turned off is an off"
check (not (turns {flags: {p: (entry true)}} {flags: {}})) "turns-on: a flag removed is an off"
check (turns {flags: {p: (entry false [$a1])}} {flags: {p: (entry false [$a1, $a2])}}) "turns-on: an account gained is an on"
check (turns {flags: {p: (entry true)}} {flags: {p: (entry false), n: (entry false [$a1])}}) "turns-on: an off beside a new flag on is an on"
check (not (turns {flags: {p: (entry true)}} {flags: {p: (entry true [] "DISABLED")}})) "turns-on: a disabled flag is an off"
check (turns {flags: {p: (entry false)}} {flags: {p: (entry true)}}) "turns-on: a default moved to on is an on"
check (not (turns {flags: {p: (entry true [$a1])}} {flags: {p: (entry false)}})) "turns-on: accounts removed with the default off is an off"

# ---- An ordinary off of a flag with accounts (--flip up_b=false: the default moves, the accounts stay) is an off ----
uspec false null false true false true
let nv_b = (versions)
let b_on = (ulive [push $up --untested "x" --sync up_b])
check ($b_on.exit_code == 0 and (bucket-default up_b) == true) "up_b is on by default, with its account"
uspec false
let b_off = (ulive [push $up --untested "x" --flip up_b=false] {FAKE_PG_FAIL_WRITE: "1"})
check ($b_off.exit_code != 0 and (err $b_off | str contains "only turns flags off") and (bucket-default up_b) == false and (mirror-default up_b) == false and ((open --raw $"($ustore)/flags.json") | str contains $acct)) "a database failure after --flip up_b=false keeps the off in the bucket and the mirror, the account kept"
let b_heal = (ulive [push $up --untested "x" --flip up_b=false])
check ($b_heal.exit_code == 0 and (q $"SELECT doc->'flags'->'up_b'->'variants'->>'default' FROM pronto_flags.live" | first) == "false") "the same push again writes the database"
uspec false null false true false true
ulive [push $up --untested "x" --sync up_b] | ignore
uspec false
let b_warn = (ulive [push $up --untested "x" --flip up_b=false] {FAKE_PG_FAIL_CHECK: "1"})
check ($b_warn.exit_code == 0 and (err $b_warn | str contains "the push only turns flags off, so it goes on") and (bucket-default up_b) == false) "the same off with a failed database check warns and goes on"

# ---- A flag new to the live document that is on for accounts is a turn-on, not an off: a failed check refuses the push ----
uspec false null false true true
let nv_n = (versions)
let newacc = (ulive [push $up --untested "x" --sync up_n] {FAKE_PG_FAIL_CHECK: "1"})
check ($newacc.exit_code != 0 and (err $newacc | str contains "would refuse") and (versions) == $nv_n and not ((open --raw $"($ustore)/flags.json") | str contains "up_n")) "a --sync of a new flag with accounts is not an off: the failed check refuses the push and nothing is written"
uspec false

# ---- A rollback has no restore to ask: with the switch at upstream and a flag only live that is on, a rollback that turns up_a on goes through ----
uspec true
ulive [push $up --untested "x" --sync up_a] | ignore
let v_old = ((ulive [history $up --json]).stdout | from json | first | get version)
uspec false null "on"
let only_on = (ulive [push $up --untested "x" --sync "up_a,up_r" --several "fixture"])
check ($only_on.exit_code == 0 and (live-default up_r) == "true" and (both up_a) == "live false, upstream false") "up_r is on in our store alone (upstream does not list it), up_a is off"
q "UPDATE pronto_flags_switch.chosen SET store = 'upstream'" | ignore
let rb_on = (ulive [rollback $up $v_old])
check ($rb_on.exit_code == 0 and (both up_a) == "live true, upstream true" and (live-default up_r) == "false") "a rollback to an older version that turns up_a on goes through beside a flag only live that is on: no restore is asked of it"
q "UPDATE pronto_flags_switch.chosen SET store = 'live'" | ignore
uspec false
ulive [push $up --untested "x" --sync up_a] | ignore

# ---- An off of a flag only live has, which is on, with the switch at upstream: preflighted alone, so it goes through ----
uspec true
ulive [push $up --untested "x" --sync up_a] | ignore
q "UPDATE pronto_flags_switch.chosen SET store = 'upstream'" | ignore
q "DELETE FROM pronto_flags.definitions WHERE key = 'up_a'" | ignore
uspec false
let only = (ulive [push $up --untested "x" --sync up_a])
check ($only.exit_code == 0 and (live-default up_a) == "false" and (bucket-default up_a) == false and (mirror-default up_a) == false) "an off of a flag only live has, on, with the switch at upstream, goes through: the restore is not asked of an off"
check ((q "SELECT pronto_flags.flag_on('up_a')" | first) == "false") "and what the database reads says it is off"
uspec true
let nv2 = (versions)
let onrefused = (ulive [push $up --untested "x" --sync up_a])
check ($onrefused.exit_code != 0 and (err $onrefused | str contains "cannot be pushed on") and (versions) == $nv2) "pushing the same flag on is still refused, nothing written"

rm -rf $dir
print "flags: upstream live commands pass"
