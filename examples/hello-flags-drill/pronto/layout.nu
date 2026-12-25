# Where upstream pronto wrote an app's files, on both layouts, for every plugin that reads one. Written by each
# plugin that does (pronto/layout.nu); regenerated, do not edit.
#
# Up to pronto 1.32 the writer put the door's Caddyfile in docker/, the build graph in bayt.json, the database's SQL in
# services/database/migrations and its pgroll migrations in services/database/pgroll, and the shell in
# shell/shell.json. From 1.34 it writes them under .pronto/ (docker/Caddyfile, bayt/project.json and
# bayt/targets/*.json, database/migrations and database/pgroll, shell/index.json with routes/*.json and
# schema/*.json) and records every file it wrote in .pronto/manifest.json. An app is on the new layout when that
# manifest lists a file under one of the moved folders; any other is on the old one, so an app that has not moved
# reads exactly what it always read. Every command takes `--app <dir>` (the app's folder, default the current one)
# and answers a path relative to it, as the folder is given.

# The folders the new layout moved: a manifest that lists none of their files is no sign of it.
const moved = [".pronto/bayt/" ".pronto/shell/" ".pronto/docker/" ".pronto/database/"]

def at [app: string, rel: string]: nothing -> string {
	if $app == "." { $rel } else { $app | path join $rel }
}

# "new" when the app's writer is pronto 1.34 or later (.pronto/manifest.json lists a moved file), else "old".
export def kind [--app: string = "."]: nothing -> string {
	let manifest = (at $app ".pronto/manifest.json")
	if not ($manifest | path exists) { return "old" }
	let written = (open --raw $manifest | from json | get -o written | default [])
	if ($written | any {|f| $moved | any {|p| $f | str starts-with $p } }) { "new" } else { "old" }
}

# The door's Caddyfile. An error when the app has none, in the layout it is on.
export def caddyfile [--app: string = "."]: nothing -> string {
	let rel = if (kind --app $app) == "new" { ".pronto/docker/Caddyfile" } else { "docker/Caddyfile" }
	let path = (at $app $rel)
	if not ($path | path exists) { error make {msg: $"the app has no ($rel): its generate writes the door's Caddyfile"} }
	$path
}

# The app's shell as upstream's loadShell assembles it (load-shell.ts): the index without its bookkeeping, `routes` in
# routeOrder (else by name) and `schema` by table. The seed is not read here. An error when the app has neither.
export def shell [--app: string = "."]: nothing -> record {
	if (kind --app $app) == "old" {
		let path = (at $app "shell/shell.json")
		if not ($path | path exists) { error make {msg: "the app has no shell/shell.json: regenerate the application"} }
		return (open --raw $path | from json)
	}
	let dir = (at $app ".pronto/shell")
	let index = (open --raw ($dir | path join index.json) | from json)
	let names = if ($index | get -o routeOrder | describe | str starts-with "list") {
		$index.routeOrder | each {|s| $"($s).json" }
	} else {
		glob ($dir | path join routes *.json) | each {|f| $f | path basename } | sort
	}
	let routes = ($names | each {|n| open --raw ($dir | path join routes $n) | from json })
	let schema = (glob ($dir | path join schema *.json) | sort | each {|f| [($f | path basename | str replace -r '\.json$' '') (open --raw $f | from json)] } | into record)
	$index | reject -o _generated_from routeOrder seedTables | merge {routes: $routes, schema: $schema}
}

# The build graph's targets by name: bayt.json's, or .pronto/bayt/targets/<name>.json each.
export def bayt-targets [--app: string = "."]: nothing -> record {
	if (kind --app $app) == "old" {
		let path = (at $app "bayt.json")
		if not ($path | path exists) { return {} }
		return (open --raw $path | from json | get -o targets | default {})
	}
	glob (at $app ".pronto/bayt/targets/*.json") | sort | each {|f| [($f | path basename | str replace -r '\.json$' '') (open --raw $f | from json)] } | into record
}

# The folder of the app's database SQL, the baseline's migrations.
export def migrations-dir [--app: string = "."]: nothing -> string {
	at $app (if (kind --app $app) == "new" { ".pronto/database/migrations" } else { "services/database/migrations" })
}

# The folder of the app's pgroll migrations.
export def pgroll-dir [--app: string = "."]: nothing -> string {
	at $app (if (kind --app $app) == "new" { ".pronto/database/pgroll" } else { "services/database/pgroll" })
}

# The source of one raw migration the app declares (code: state: rawMigrations, which generate records in
# .pronto/check-inputs.json). On the old layout generate copied each into the migrations folder, which is where it is
# read; on the new one it stays at its `src`. An error when the app declares no such name.
export def raw-migration [name: string, --app: string = "."]: nothing -> string {
	if (kind --app $app) == "old" { return ((migrations-dir --app $app) | path join $name) }
	let inputs = (at $app ".pronto/check-inputs.json")
	let raw = if ($inputs | path exists) { open --raw $inputs | from json | get -o rawMigrations | default [] } else { [] }
	let found = ($raw | where name == $name)
	if ($found | is-empty) { error make {msg: $"the app declares no raw migration ($name) \(.pronto/check-inputs.json rawMigrations\)"} }
	at $app ($found | first | get src)
}
