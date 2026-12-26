# pronto/exports.nu and pronto/layout.nu against fixture apps: `./saytw --script tools.nu nu common/test.nu`, with the
# pinned cue on the PATH. Counts the cue evaluations each `exports of` costs, with the PATH's mise
# a script that counts the `cue` it is asked to run.

use layout.nu

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"common/test.nu: ($what)"} }
	print $"ok  ($what)"
}

def main [] {
	let here = ($env.PWD | path join common exports.nu)
	let app = (mktemp --directory)
	let run = (mktemp --directory)
	let count = ($run | path join count)
	"" | save $count
	"#!/bin/sh\necho x >> \"$COUNT\"\nshift 2\nexec \"$@\"\n" | save ($run | path join mise)
	chmod +x ($run | path join mise)
	mkdir ($app | path join cue.mod) ($app | path join pronto)
	"module: \"example.com/t@v0\"\nlanguage: version: \"v0.16.1\"\n" | save ($app | path join cue.mod module.cue)
	let program = {|n: int| $"package t\n\njourneys: out: {n: ($n)}\nadsense: publisher: \"pub-1\"\n" }
	do $program 1 | save ($app | path join a.cue)
	"package prontoproject\n" | save ($app | path join pronto journeys.cue)
	"package prontoproject\n" | save ($app | path join pronto ads.cue)
	^git -C $app init -q
	let evals = {|| open $count | lines | length }
	let get = {|name: string, logs: any|
		with-env {SAYT_MISE_BIN: ($run | path join mise), COUNT: $count, SAYT_LOG_DIR: $logs} {
			cd $app
			^$nu.current-exe -c $"use ($here); exports of ($name)" | from json
		}
	}

	let journeys = (do $get journeys $run)
	check "a rule gets its export" ($journeys == {n: 1})
	check "the first rule evaluates once" ((do $evals) == 1)
	let ads = (do $get adsense $run)
	check "another plugin's export comes from the same evaluation" ($ads == {publisher: "pub-1"} and (do $evals) == 1)

	do $program 2 | save --force ($app | path join a.cue)
	let changed = (do $get adsense $run)
	check "a changed file is evaluated again" ($changed == {publisher: "pub-1"} and (do $evals) == 2)
	check "and its result is the changed program's" ((do $get journeys $run) == {n: 2} and (do $evals) == 2)

	let other = (do $get journeys (mktemp --directory))
	check "another run evaluates for itself" ($other == {n: 2} and (do $evals) == 3)
	let unnamed = (do $get journeys "")
	check "with no run directory the process that runs the rules stands for it" ($unnamed == {n: 2} and (do $evals) == 4)
	check "and a second rule of that run reads the first's evaluation" ((do $get adsense "") == {publisher: "pub-1"} and (do $evals) == 4)

	"package prontoproject\n" | save ($app | path join pronto flags.cue)
	let dir2 = (mktemp --directory)
	let fell = (do $get journeys $dir2)
	check "a batch that does not evaluate falls back to the rule's own export" ($fell == {n: 2} and (do $evals) == 6)
	check "and is not tried again in the run" ((do $get adsense $dir2) == {publisher: "pub-1"} and (do $evals) == 7)
	# An older flags plugin, whose flagd has neither `upstream` nor `migration`: both read null, in the same evaluation.
	"package t\n\njourneys: out: {n: 2}\nadsense: publisher: \"pub-1\"\nflagd: {document: {flags: {}}, sql: \"-- sql\"}\n" | save --force ($app | path join a.cue)
	let older = (mktemp --directory)
	let at = (do $evals)
	check "an older flags plugin: no flagd.upstream reads null" ((do $get flagupstream $older) == null)
	check "no flagd.migration reads null" ((do $get flagmigration $older) == null)
	check "its other exports come from the same evaluation" ((do $get flagsql $older) == "-- sql" and (do $evals) == $at + 1)
	# The flags plugin's three exports, with the app not opted in to upstream's flags (flagd.upstream is null): one evaluation for all.
	"package t\n\njourneys: out: {n: 2}\nadsense: publisher: \"pub-1\"\nflagd: {document: {flags: {}}, sql: \"-- sql\", upstream: null, migration: \"680_flags.sql\"}\n" | save --force ($app | path join a.cue)
	let before = (do $evals)
	let dir3 = (mktemp --directory)
	check "an app not opted in to upstream's flags reads null" ((do $get flagupstream $dir3) == null)
	check "a flags migration the app names is read" ((do $get flagmigration $dir3) == "680_flags.sql")
	check "its other exports come from the same evaluation" ((do $get flagsql $dir3) == "-- sql" and (do $get flagd $dir3) == {flags: {}} and (do $evals) == $before + 1)

	# The build graph is read from .pronto/bayt on pronto 1.34's layout: a changed target is a changed program.
	let bayt = (mktemp --directory)
	let b4 = (do $evals)
	do $get journeys $bayt | ignore
	mkdir ($app | path join .pronto bayt targets)
	"{\"a\": 1}\n" | save --force ($app | path join .pronto bayt targets a.json)
	do $get adsense $bayt | ignore
	check "a target under .pronto/bayt is an input of the evaluation" ((do $evals) == $b4 + 2)

	layout-cases
	let write = (^$nu.current-exe bin/write_test.nu | complete)
	if $write.exit_code != 0 { print $write.stdout $write.stderr }
	check "bin/write.nu: its cases pass" ($write.exit_code == 0)
}

# One fixture app on each layout, the same program in both: what the resolver answers for each.
def fixture [kind: string]: nothing -> string {
	let app = (mktemp --directory)
	let put = {|rel: string, text: string|
		mkdir ($app | path join $rel | path dirname)
		$text | save --raw ($app | path join $rel)
	}
	if $kind == "old" {
		do $put docker/Caddyfile "(app) {\n}\n"
		do $put shell/shell.json ({tables: ["t"], routes: [{screen: "a"} {screen: "b"}], schema: {t: {x: 1}}} | to json)
		do $put bayt.json ({name: "x", targets: {lint: {n: 1}, test: {n: 2}}} | to json)
		do $put services/database/migrations/005_create_tables.sql "-- baseline\n"
		do $put services/database/migrations/680_flags.sql "-- raw, copied here\n"
		do $put services/database/pgroll/16_a.json "{}\n"
		do $put .pronto/check-inputs.json ({rawMigrations: [{name: "680_flags.sql", src: "flags/flags.sql"}]} | to json)
	} else {
		do $put .pronto/manifest.json ({written: [".pronto/bayt/project.json" ".pronto/docker/Caddyfile" ".pronto/shell/index.json" ".pronto/database/migrations/005_create_tables.sql"]} | to json)
		do $put .pronto/docker/Caddyfile "(app) {\n}\n"
		do $put .pronto/shell/index.json ({_generated_from: "x", tables: ["t"], routeOrder: ["b" "a"], seedTables: []} | to json)
		do $put .pronto/shell/routes/a.json ({screen: "a"} | to json)
		do $put .pronto/shell/routes/b.json ({screen: "b"} | to json)
		do $put .pronto/shell/schema/t.json ({x: 1} | to json)
		do $put .pronto/bayt/project.json ({name: "x"} | to json)
		do $put .pronto/bayt/targets/lint.json ({n: 1} | to json)
		do $put .pronto/bayt/targets/test.json ({n: 2} | to json)
		do $put .pronto/database/migrations/005_create_tables.sql "-- baseline\n"
		do $put .pronto/database/pgroll/16_a.json "{}\n"
		do $put .pronto/check-inputs.json ({rawMigrations: [{name: "680_flags.sql", src: "flags/flags.sql"}]} | to json)
	}
	$app
}

def layout-cases [] {
	let old = (fixture old)
	let new = (fixture new)
	check "layout: no manifest is the old layout" ((layout kind --app $old) == "old")
	check "layout: a manifest that lists a moved file is the new" ((layout kind --app $new) == "new")
	let early = (mktemp --directory)
	mkdir ($early | path join .pronto)
	{written: [".pronto/cluster.json"]} | to json | save ($early | path join .pronto manifest.json)
	check "layout: a manifest that lists none is the old" ((layout kind --app $early) == "old")

	check "layout: old Caddyfile" ((layout caddyfile --app $old) == ($old | path join docker Caddyfile))
	check "layout: new Caddyfile" ((layout caddyfile --app $new) == ($new | path join .pronto docker Caddyfile))
	let here = (cd $old; layout caddyfile)
	check "layout: the current folder gives a relative path" ($here == "docker/Caddyfile")
	let none = (mktemp --directory)
	let missing = (try { layout caddyfile --app $none; "found" } catch {|e| $e.msg })
	check "layout: an app with no Caddyfile is an error" ($missing | str contains "docker/Caddyfile")
	let missing_new = (do { rm ($new | path join .pronto docker Caddyfile); try { layout caddyfile --app $new; "found" } catch {|e| $e.msg } })
	check "layout: a new app with none says so" ($missing_new | str contains ".pronto/docker/Caddyfile")
	"(app) {\n}\n" | save --force ($new | path join .pronto docker Caddyfile)

	let shell_old = (layout shell --app $old)
	let shell_new = (layout shell --app $new)
	check "layout: old shell is shell.json" (($shell_old.routes | get screen) == ["a" "b"])
	check "layout: new shell's routes follow routeOrder" (($shell_new.routes | get screen) == ["b" "a"])
	check "layout: new shell's schema is by table, its bookkeeping gone" ($shell_new.schema == {t: {x: 1}} and ("routeOrder" not-in ($shell_new | columns)) and ("_generated_from" not-in ($shell_new | columns)))
	check "layout: both have the declared tables" ($shell_old.tables == $shell_new.tables)
	let noshell = (try { layout shell --app $none; "found" } catch {|e| $e.msg })
	check "layout: no shell is an error" ($noshell | str contains "shell/shell.json")
	rm ($new | path join .pronto shell index.json)
	# Without routeOrder the routes are by name.
	({tables: ["t"]} | to json) | save ($new | path join .pronto shell index.json)
	check "layout: without routeOrder the routes are sorted by name" (((layout shell --app $new).routes | get screen) == ["a" "b"])

	check "layout: old targets" ((layout bayt-targets --app $old) == {lint: {n: 1}, test: {n: 2}})
	check "layout: new targets are the files of targets/" ((layout bayt-targets --app $new) == {lint: {n: 1}, test: {n: 2}})
	check "layout: no bayt.json is no target" ((layout bayt-targets --app $none) == {})

	check "layout: old migrations folder" ((layout migrations-dir --app $old) == ($old | path join services database migrations))
	check "layout: new migrations folder" ((layout migrations-dir --app $new) == ($new | path join .pronto database migrations))
	check "layout: old pgroll folder" ((layout pgroll-dir --app $old) == ($old | path join services database pgroll))
	check "layout: new pgroll folder" ((layout pgroll-dir --app $new) == ($new | path join .pronto database pgroll))
	check "layout: an old raw migration is read where generate copied it" ((layout raw-migration 680_flags.sql --app $old) == ($old | path join services database migrations 680_flags.sql))
	check "layout: a new raw migration is read at its src" ((layout raw-migration 680_flags.sql --app $new) == ($new | path join flags flags.sql))
	let unknown = (try { layout raw-migration 999_x.sql --app $new; "found" } catch {|e| $e.msg })
	check "layout: an undeclared raw migration is an error" ($unknown | str contains "999_x.sql")
}
