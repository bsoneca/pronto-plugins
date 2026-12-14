# The app's modules (modules/modules.cue), each exported on its own, in the order of their `needs`, through the cue on
# PATH (the cue wrapper keeps what a passing export printed, keyed by the files it reads: an unchanged module is printed
# again without evaluating, and its export stays byte-identical, so the keys of what reads it stay the same too).
# A module's checks are hidden fields of what it exports, so exporting it is vetting it. Independent modules run side by
# side. An export is written where the package that joins them reads it (`join`) and next to each module that needs it
# (modules/<name>/deps/<dep>.json: cue refuses an @embed of a parent folder). When modules.cue has an `app`, the suites of
# tests/unit/suites.cue are chunked too and written to modules/chunks.json. Run from the app's folder, before anything
# evaluates the package that joins the modules.
# Written by pronto-modular-design (modular-design/build.nu in pronto-plugins): regenerated, do not edit.

def export-one [name: string, all: record] {
	let m = ($all | get $name)
	let args = (if ($m.expr? | is-empty) { [] } else { ["-e" $m.expr] })
	let r = (^cue export $"./modules/($name)" ...$args --out json | complete)
	if $r.exit_code != 0 { error make {msg: $"module ($name): ($r.stderr)"} }
	let readers = ($all | columns | where {|c| $name in (($all | get $c).needs) })
	let dests = ($readers | each {|c| $"modules/($c)/deps/($name).json" } | append (if ($m.join? | is-empty) { [] } else { [$m.join] }))
	for d in $dests {
		mkdir ($d | path dirname)
		$r.stdout | save --force $d
	}
	{digest: ($r.stdout | hash sha256), text: $r.stdout}
}

# The names of the SQL objects (tables, views, functions) a module's export creates: every string value of the export is
# searched (its keys are not), the export's JSON text read for its string literals, which is linear in its size.
def sql-names [text: string] {
	# Triggers and types are not /crud targets, so they are left out.
	let part = '(?:[a-z_][a-z0-9_]*|"[^"]+")'
	let re = ('(?i)create\s+(?:or\s+replace\s+)?(?:table|(?:materialized\s+)?view|function)\s+(?:if\s+not\s+exists\s+)?(?<name>P(?:\.P)*)' | str replace --all 'P' $part)
	$text | parse --regex '("(?:[^"\\]|\\.)*")(:?)' | where {|l| ($l.capture1 == "") and ($l.capture0 =~ "(?i)create") } | each {|l|
		let sql = ($l.capture0 | from json | str replace --all --regex '(?s)/\*.*?\*/' ' ' | str replace --all --regex '--[^\n]*' ' ')
		$sql | parse --regex $re | get name | each {|n| $n | split row "." | last | str trim --char '"' | str downcase }
	} | flatten
}

export def main [] {
	let r = (^cue export ./modules --out json | complete)
	if $r.exit_code != 0 { error make {msg: $"modules/modules.cue: ($r.stderr)"} }
	let doc = ($r.stdout | from json)
	let all = ($doc | get modules)
	mut done = ["schema"]
	mut digests = {}
	mut texts = {}
	mut left = ($all | columns | where {|n| $n != "schema" })
	while ($left | is-not-empty) {
		let level = ($left | where {|n| ($all | get $n).needs | all {|d| $d in $done } })
		if ($level | is-empty) { error make {msg: $"modules: a cycle among ($left | str join ', ')"} }
		let got = ($level | par-each {|n| {name: $n, ...(export-one $n $all)} })
		for g in $got {
			$digests = ($digests | insert $g.name $g.digest)
			$texts = ($texts | insert $g.name $g.text)
		}
		$done = ($done | append $level)
		$left = ($left | where {|n| $n not-in $level })
	}
	# The chunks of the unit suites (tests/unit/suites.cue): the tests each module owns, and `app`, the suites no
	# module owns. Written only when the app has an `app`, which is what turns the chunks on (modules/lint.ts).
	if "app" in ($doc | columns) {
		let s = (^cue eval tests/unit/suites.cue -e '#Suite' | complete)
		if $s.exit_code != 0 { error make {msg: $"tests/unit/suites.cue: ($s.stderr)"} }
		let suites = ($s.stdout | lines | parse --regex '"(?<suite>[^"]*)"' | get suite | sort)
		mut pairs = []
		for n in ($all | columns | append ["app"] | sort) {
			let tests = (if $n == "app" { $doc.app.tests } else if ("tests" in ($all | get $n)) { $all | get $n | get tests } else { [] })
			if ($tests | is-not-empty) { $pairs = ($pairs | append [[$n ($tests | sort)]]) }
		}
		mut chunks = {}
		for p in $pairs { $chunks = ($chunks | insert ($p | get 0) (($p | get 1) | sort)) }
		let exports = ($digests | transpose k v | sort-by k | reduce --fold {} {|it, acc| $acc | insert $it.k $it.v })
		let mods = ($all | columns | sort | reduce --fold {} {|n, acc|
			let m = ($all | get $n)
			$acc | insert $n {needs: ($m.needs | sort), reads: (($m.reads? | default []) | sort)}
		})
		let app = {reads: (($doc.app.reads? | default []) | sort), shared: (($doc.app.shared? | default []) | sort)}
		# The SQL names each module's export creates, in the order the modules are listed; a name in two modules stays with the first.
		mut sql = {}
		for n in ($all | columns) {
			if $n == "schema" { continue }
			for name in (sql-names ($texts | get $n) | uniq) {
				if $name in ($sql | columns) {
					print $"warning: sql name ($name) is in ($sql | get $name) and ($n); keeping ($sql | get $name)"
				} else { $sql = ($sql | insert $name $n) }
			}
		}
		let sql = ($sql | transpose k v | sort-by k | reduce --fold {} {|it, acc| $acc | insert $it.k $it.v })
		{
			"//": "written by modules/build.nu from modules/modules.cue and tests/unit/suites.cue: do not edit"
			suites: $suites
			chunks: $chunks
			exports: $exports
			modules: $mods
			app: $app
			sql: $sql
		} | to json --indent 2 | $"($in)\n" | save --force --raw modules/chunks.json
	}
}
