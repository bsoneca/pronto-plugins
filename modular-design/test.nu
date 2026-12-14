# The installer, the build step and the lint against a fresh example app: `./saytw --script tools.nu nu
# modular-design/test.nu` from the repository's root (cue, nu and deno on the PATH). Installs into an app that has
# nothing, runs its generate step (modules/build.nu) and its lint (modules/lint.ts), reruns the installer, then refuses
# an overlap, a cross-module import and a cycle, and holds the unit suites to one chunk each that a check runs.
def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"modular-design/test.nu: ($what)"} }
	print $"ok  ($what)"
}

# The lint's verdict on an app: its exit code and what it said.
def lint [app: path] {
	cd $app
	^deno run --allow-read --allow-run --allow-env modules/lint.ts | complete
}

def modules-cue [app: path, body: string, top: string = ""] {
	$"package modules\n\nmodules: #Modules & {\n\tschema: {}\n($body)\n}\n($top)" | save --force --raw ($app | path join modules/modules.cue)
}

# The app's .bayt/checks.yaml: a check of `test` per suite, each running deno test and then tests/unit.ts for it.
# The first is folded (`>-`) and breaks before its suite name; the rest are one line each.
def checks-yaml [app: path, first: string, rest: list] {
	let lines = [
		"# generated from bayt.cue — do not edit"
		"say:"
		"  test:"
		"    rulemap:"
		$"      unit-($first):"
		"        cmds:"
		"        - do: deno test --allow-read tests/handlers.test.ts"
		"        - do: >-"
		"            deno test --allow-read"
		$"            tests/unit.ts -- ($first)"
	]
	let others = ($rest | each {|s| [
		$"      unit-($s):"
		"        cmds:"
		"        - do: deno test --allow-read tests/handlers.test.ts"
		$"        - do: deno test --allow-read tests/unit.ts -- ($s)"
	]})
	($lines | append ($others | flatten) | str join "\n") ++ "\n" | save --force --raw ($app | path join .bayt/checks.yaml)
}

def main [] {
	let root = ($env.CURRENT_FILE | path dirname | path dirname)
	let dir = (mktemp --directory | path expand)
	let app = ($dir | path join app)
	mkdir ($app | path join cue.mod)
	"package demo\n" | save --raw ($app | path join program.cue)
	"module: \"demo.example/app@v0\"\nlanguage: {\n\tversion: \"v0.16.1\"\n}\n" | save --raw ($app | path join cue.mod/module.cue)

	cd $root
	^sh bin/pronto-modular-design $app
	for f in ["pronto/modular_design.cue" "modular_design_plugin.cue" "modular_design_spec.cue" "modules/modules_plugin.cue" "modules/build.nu" "modules/lint.ts" "modules/modules.cue" "modules/schema/schema.cue" "modules/example/example.cue" "join/join.cue"] {
		check $"the installer writes ($f)" (($app | path join $f) | path exists)
	}
	let gitignore = (open --raw ($app | path join .gitignore))
	check "the exports are ignored: each module's deps/ and the join's file" (($gitignore | str contains "/modules/*/deps/") and ($gitignore | str contains "/join/example.json"))
	check "the generate rule runs before pronto's writer" ((open --raw ($app | path join pronto/modular_design.cue)) | str contains "\"priority\":-2")

	# Generate: the build step exports each module and writes the exports where they are read.
	cd $app
	^$nu.current-exe modules/build.nu
	check "generate writes the example's export for the join" (($app | path join join/example.json) | path exists)
	check "the join reads it" (((^cue export ./join --out json | from json).items | length) == 2)
	check "the lint passes on a fresh app" ((lint $app).exit_code == 0)

	# A rerun changes only what is missing or regenerated: the app's own files are kept.
	"// the app's own\n" | save --append --raw ($app | path join modules/modules.cue)
	"// the app's own\n" | save --append --raw ($app | path join modular_design_spec.cue)
	let mine = (open --raw ($app | path join modules/modules.cue))
	let gi = (open --raw ($app | path join .gitignore))
	cd $root
	^sh bin/pronto-modular-design $app
	check "a rerun keeps modules.cue" ((open --raw ($app | path join modules/modules.cue)) == $mine)
	check "a rerun keeps modular_design_spec.cue" ((open --raw ($app | path join modular_design_spec.cue)) | str ends-with "// the app's own\n")
	check "a rerun does not touch the schema module or the example" (not ((open --raw ($app | path join modules/schema/schema.cue)) | str contains "own"))
	check "a rerun leaves .gitignore as it was" ((open --raw ($app | path join .gitignore)) == $gi)

	# The lint refuses two modules that own overlapping paths.
	mkdir ($app | path join modules/other)
	"package other\n\nx: 1\n" | save --force --raw ($app | path join modules/other/other.cue)
	let example = "\texample: {needs: [\"schema\"], expr: \"out\", join: \"join/example.json\", owns: [\"items.example\"]}"
	modules-cue $app $"($example)\n\tother: {needs: [\"schema\"], owns: [\"items.example.x\"]}"
	let overlap = (lint $app)
	check "the lint refuses an overlap" (($overlap.exit_code != 0) and ($overlap.stderr | str contains "two modules never write the same field"))
	modules-cue $app $"($example)\n\tother: {needs: [\"schema\"], owns: [\"items.other\"]}"
	check "owning a sibling path is no overlap" ((lint $app).exit_code == 0)
	modules-cue $app $"($example)\n\tother: {needs: [\"schema\"], owns: [\"items.*\"]}"
	check "a wildcard overlaps the path it covers" ((lint $app).exit_code != 0)

	# The lint refuses a `reads` that names no listed module, and a module that reads itself.
	modules-cue $app "\texample: {needs: [\"schema\"], reads: [\"ghost\"], expr: \"out\", join: \"join/example.json\", owns: [\"items.example\"]}"
	let ghost = (lint $app)
	check "the lint refuses a read of a module not listed" (($ghost.exit_code != 0) and ($ghost.stderr | str contains "example reads ghost, which is not listed"))
	modules-cue $app "\texample: {needs: [\"schema\"], reads: [\"example\"], expr: \"out\", join: \"join/example.json\", owns: [\"items.example\"]}"
	let selfread = (lint $app)
	check "the lint refuses a module that reads itself" (($selfread.exit_code != 0) and ($selfread.stderr | str contains "example reads itself"))

	# The lint refuses a module that imports another module's CUE, and lets the schema be imported.
	modules-cue $app $"($example)\n\tother: {needs: [\"schema\"], owns: [\"items.other\"]}"
	"package other\n\nimport e \"demo.example/app/modules/example\"\n\nx: e.items\n" | save --force --raw ($app | path join modules/other/other.cue)
	let imp = (lint $app)
	check "the lint refuses a cross-module import" (($imp.exit_code != 0) and ($imp.stderr | str contains "imports the CUE of module example"))
	"package other\n\nimport s \"demo.example/app/modules/schema\"\n\nx: s.#Item & {id: \"a\", n: 1}\n" | save --force --raw ($app | path join modules/other/other.cue)
	check "importing the schema is allowed" ((lint $app).exit_code == 0)

	# And a `needs` cycle.
	modules-cue $app "\texample: {needs: [\"schema\", \"other\"], expr: \"out\", join: \"join/example.json\", owns: [\"items.example\"]}\n\tother: {needs: [\"example\"], owns: [\"items.other\"]}"
	let cycle = (lint $app)
	check "the lint refuses a needs cycle" (($cycle.exit_code != 0) and ($cycle.stderr | str contains "needs has a cycle"))
	check "the build refuses a needs cycle too" ((do { cd $app; ^$nu.current-exe modules/build.nu } | complete).exit_code != 0)

	# The unit suites in chunks: `app` in modules.cue turns the chunks on, every suite is in exactly one chunk, a check
	# of `test` runs it, and the build writes modules/chunks.json.
	mkdir ($app | path join tests/unit)
	"package unit\n\n// The app's unit suites: a chunk lists every one of them.\n#Suite: \"a\" | \"b\" | \"c\"\n" | save --force --raw ($app | path join tests/unit/suites.cue)
	mkdir ($app | path join .bayt)
	checks-yaml $app a [b c]
	let exampleLine = "\texample: {needs: [\"schema\"], expr: \"out\", join: \"join/example.json\", owns: [\"items.example\"], tests: [\"a\", \"b\"]}"
	let otherLine = "\tother: {needs: [\"schema\"], owns: [\"items.other\"]}"
	let appLine = "\napp: #App & {tests: [\"c\"]}\n"
	modules-cue $app $"($exampleLine)\n($otherLine)" $appLine
	let chunked = (lint $app)
	check "the lint passes with every suite in one chunk a check runs" (($chunked.exit_code == 0) and ($chunked.stdout | str contains "no cycle, every suite in one chunk and run by a check"))
	check "the build passes with the suites chunked" ((do { cd $app; ^$nu.current-exe modules/build.nu } | complete).exit_code == 0)
	# Once there is an `app`, every evaluated scenario names its module.
	mkdir ($app | path join tests/scenarios)
	"package scenarios\n\nscenarios: one: {name: \"one\"}\n" | save --force --raw ($app | path join tests/scenarios/one.cue)
	let nomod = (lint $app)
	check "the lint refuses a scenario that names no module" (($nomod.exit_code != 0) and ($nomod.stderr | str contains "scenario one names no module"))
	"package scenarios\n\nscenarios: one: {module: \"example\", name: \"one\"}\n" | save --force --raw ($app | path join tests/scenarios/one.cue)
	let withmod = (lint $app)
	check "the lint passes a scenario that names a listed module" (($withmod.exit_code == 0) and ($withmod.stdout | str contains "reads name listed modules, scenarios name their module"))
	"package scenarios\n\nscenarios: one: {module: \"ghost\", name: \"one\"}\n" | save --force --raw ($app | path join tests/scenarios/one.cue)
	let badmod = (lint $app)
	check "the lint refuses a scenario that names a module not listed" (($badmod.exit_code != 0) and ($badmod.stderr | str contains "scenario one names module ghost, which modules.cue does not list"))
	# A file that holds no scenario is no problem, and a module a second file names is the same scenario's.
	"package scenarios\n\nhelper: 1\n" | save --force --raw ($app | path join tests/scenarios/helpers.cue)
	"package scenarios\n\nscenarios: one: {module: \"example\", name: \"one\"}\n" | save --force --raw ($app | path join tests/scenarios/one.cue)
	check "the lint passes when a file holds no scenario" ((lint $app).exit_code == 0)
	"package scenarios\n\nscenarios: one: name: \"one\"\n" | save --force --raw ($app | path join tests/scenarios/one.cue)
	"package scenarios\n\nscenarios: one: module: \"example\"\n" | save --force --raw ($app | path join tests/scenarios/two.cue)
	check "the lint passes a scenario whose module another file names" ((lint $app).exit_code == 0)
	rm -f ($app | path join tests/scenarios/two.cue)
	"package scenarios\n\nscenarios: one: {module: \"example\", name: missing}\n" | save --force --raw ($app | path join tests/scenarios/one.cue)
	let broken = (do { cd $app; ^deno run --allow-read --allow-run --allow-env modules/lint.ts } | complete)
	check "the lint refuses scenarios that do not evaluate" (($broken.exit_code != 0) and ($broken.stderr | str contains "missing"))
	"package scenarios\n\nscenarios: \"x\"\n" | save --force --raw ($app | path join tests/scenarios/one.cue)
	let notobj = (do { cd $app; ^deno run --allow-read --allow-run --allow-env modules/lint.ts } | complete)
	check "the lint refuses scenarios that are not an object" (($notobj.exit_code != 0) and ($notobj.stderr | str contains "not an object of scenarios"))
	rm ($app | path join tests/scenarios/one.cue)
	glob ($app | path join tests/scenarios/*.cue) | each {|f| rm $f }
	"package scenarios\n\nhelper: 1\n" | save --force --raw ($app | path join tests/scenarios/helpers.cue)
	let wrap = ($app | path join cue-wrap)
	$"#!/bin/sh\necho 'slot: cue: weight 2' >&2\nexec (which cue | get path.0) \"$@\"\n" | save --force --raw $wrap
	chmod +x $wrap
	let onlyhelpers = (do { cd $app; with-env {CUE: $wrap} { ^deno run --allow-read --allow-run --allow-env modules/lint.ts } } | complete)
	check "a folder with no scenarios field passes, though cue's wrapper writes first" ($onlyhelpers.exit_code == 0)
	rm $wrap
	rm -rf ($app | path join tests/scenarios)
	let written = (open --raw ($app | path join modules/chunks.json))
	let chunks = ($written | from json)
	check "the build writes the chunks: every suite once, in the sorted chunks, with its note" (($chunks | get "//" | str contains "do not edit") and ($chunks.suites == ["a" "b" "c"]) and ($chunks.chunks == {app: ["c"], example: ["a" "b"]}) and ($chunks.chunks | columns) == ["app" "example"] and ($written | str ends-with "}\n"))
	# A second build gives the same exports, and an export's digest is the sha256 of the bytes written for the join.
	let first = $chunks.exports
	(do { cd $app; ^$nu.current-exe modules/build.nu } | complete) | ignore
	let again = (open ($app | path join modules/chunks.json))
	check "two builds give the same exports" (($again.exports == $first) and ((open --raw ($app | path join modules/chunks.json)) == $written))
	check "an export's digest is the sha256 of its bytes" ($again.exports.example == (open --raw ($app | path join join/example.json) | hash sha256))
	check "chunks.json lists each module's needs and reads, the app's, and sql" (($again.modules.example.needs == ["schema"]) and ($again.modules.example.reads == []) and ($again.app == {reads: [], shared: []}) and ($again.sql == {}))
	# The sql map names what each module's export creates, a multi-line statement and a schema prefix included; a name in two modules keeps the first.
	let otherCue = (open --raw ($app | path join modules/other/other.cue))
	$"($otherCue)\nddl: \"create or replace\\n  view Public.Foo_v as select 1;\\nCREATE TABLE IF NOT EXISTS bar \(a int\)\"\nnote: \"CREATE index foo_v\"\nline: \"-- create table ghost\\ncreate table \\\"Quoted\\\" \(a int\)\"\nblock: \"/* create view ghost2 */ create materialized view mv as select 1\"\n" | save --force --raw ($app | path join modules/other/other.cue)
	let sqlRun = (do { cd $app; ^$nu.current-exe modules/build.nu } | complete)
	let sqlMap = (open ($app | path join modules/chunks.json)).sql
	check "the sql map names the objects an export creates, skips comments, reads quoted and materialized names, lowercases" (($sqlRun.exit_code == 0) and ($sqlMap == {bar: "other", foo_v: "other", mv: "other", quoted: "other"}))
	$otherCue | save --force --raw ($app | path join modules/other/other.cue)
	(do { cd $app; ^$nu.current-exe modules/build.nu } | complete) | ignore
	modules-cue $app $"($exampleLine)\n($otherLine)" "\napp: #App & {tests: []}\n"
	let orphan = (lint $app)
	check "the lint refuses a suite in no chunk" (($orphan.exit_code != 0) and ($orphan.stderr | str contains "the suite c is in no chunk"))
	modules-cue $app $"($exampleLine)\n\tother: {needs: [\"schema\"], owns: [\"items.other\"], tests: [\"a\"]}" $appLine
	let twice = (lint $app)
	check "the lint refuses a suite in two chunks" (($twice.exit_code != 0) and ($twice.stderr | str contains "the suite a is in 2 chunks (example, other)"))
	modules-cue $app $"\texample: {needs: [\"schema\"], expr: \"out\", join: \"join/example.json\", owns: [\"items.example\"], tests: [\"a\", \"b\", \"z\"]}\n($otherLine)" $appLine
	let unknown = (lint $app)
	check "the lint refuses a suite tests/unit/suites.cue does not list" (($unknown.exit_code != 0) and ($unknown.stderr | str contains "example tests z, which tests/unit/suites.cue does not list"))
	checks-yaml $app a [b]
	let unrun = (lint $app)
	check "the lint refuses a suite no check runs" (($unrun.exit_code != 0) and ($unrun.stderr | str contains "the suite c has no test check"))
	checks-yaml $app a [b c]
	modules-cue $app $"($exampleLine)\n($otherLine)\n\tapp: {needs: [\"schema\"], owns: [\"items.app\"]}"
	let named = (lint $app)
	check "the lint refuses a module named app" (($named.exit_code != 0) and ($named.stderr | str contains "app is the chunk of the suites no module owns (app.tests), not a module's name"))
	modules-cue $app $"($exampleLine)\n($otherLine)"
	let appless = (lint $app)
	check "the lint refuses tests with no app.tests" (($appless.exit_code != 0) and ($appless.stderr | str contains "example name tests, but modules.cue has no app.tests"))
	modules-cue $app $"\texample: {needs: [\"schema\"], expr: \"out\", join: \"join/example.json\", owns: [\"items.example\"]}\n($otherLine)"
	check "with no app and no tests the lint passes as before" ((lint $app).exit_code == 0)
	rm -f ($app | path join modules/chunks.json)
	let plain = (do { cd $app; ^$nu.current-exe modules/build.nu } | complete)
	check "with no app the build passes and writes no chunks.json" (($plain.exit_code == 0) and (not (($app | path join modules/chunks.json) | path exists)))
	rm -rf $dir
}
