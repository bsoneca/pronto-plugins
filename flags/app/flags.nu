# The flags host's generate step, run by the rule pronto/flags.cue adds,
# after pronto's writer. Written by pronto-flags; regenerated, do not edit.

const begin = "  # pronto-flags:begin — the app's feature flags, to flagd's remote evaluation (OFREP)"
const end = "  # pronto-flags:end"

# A file rewritten only when its text changes, so a generate that changes
# nothing leaves every watch and build cache where it was.
def save-changed [path: path] {
	let text = $in
	if not ($path | path exists) or (open --raw $path) != $text {
		mkdir ($path | path dirname)
		# Replaced in one rename: a reader (a gate beside a stack's generate) never sees it half-written.
		let tmp = $"($path).($nu.pid).tmp"
		$text | save --force --raw $tmp
		mv --force $tmp $path
	}
}

# The door's route to flagd, which pronto's writer regenerates without it. An
# earlier run's goes first. The door tells flagd which host a request reached,
# and which account it is from, over whatever a page sent: the flags' `local`
# values and `accounts` are the door's word, never the page's.
export def route [] {
	let route = [
		$begin
		"  handle /ofrep/* {"
		# An evaluation's context is a few fields; a kilobyte is plenty.
		"    request_body {"
		"      max_size 16KB"
		"    }"
		# `route`, so these run as written (Caddy orders directives by its own table).
		"    route {"
		# The account is the session's, the auth service's word, never the page's. forward_auth's
		# copy_headers drops a page's header too when the service names none, but the route says so
		# itself. flagd takes a body's targetingKey when the header is absent or empty, so a request
		# the session names no one for gets "no session", which no account id (no spaces) can be.
		# /auth/door always answers 2xx, which is what keeps a signed-out page's flags.
		"      request_header -X-Pronto-Account"
		"      forward_auth {$PRONTO_UPSTREAM_AUTH:auth:9999} {"
		"        uri /auth/door"
		"        header_up dapr-app-id auth"
		"        copy_headers X-Pronto-Account"
		"      }"
		"      @anon not header X-Pronto-Account *"
		"      request_header @anon X-Pronto-Account \"no session\""
		"      reverse_proxy {$PRONTO_UPSTREAM_FLAGD:flagd:8693} {"
		"        header_up dapr-app-id flagd"
		"        header_up Host {upstream_hostport}"
		"        header_up X-Pronto-Host {host}"
		# Only the flags marked `client` are a page's to read (PRONTO-1518). header_up sets the value, replacing
		# a page's own. An absent or empty selector (`flagSetId=` empty) returns flagd's default set, which holds
		# the server-only flags, so the door always sets it. Billing reaches flagd over the dapr mesh with no
		# selector, so it keeps reading everything.
		"        header_up Flagd-Selector \"flagSetId=client\""
		"      }"
		"    }"
		"  }"
		$end
	]
	# Where the keys plugin is installed (its rule, pronto/keys.cue), the session is read from the keys service's
	# /auth/door, the one a mecha without its own serves. The Dapr header names the keys service too: on k8s the upstream is the door's sidecar, which routes by it, and
	# without one a client's own would choose the app.
	let route = if ("pronto/keys.cue" | path exists) {
		$route
		| each {|l| $l | str replace '{$PRONTO_UPSTREAM_AUTH:auth:9999}' '{$PRONTO_UPSTREAM_KEYS:keys:8702}' | str replace "header_up dapr-app-id auth" "header_up dapr-app-id keys"}
	} else { $route }
	let all = open --raw docker/Caddyfile | lines
	let from = $all | enumerate | where item == $begin | get index.0?
	let to = $all | enumerate | where item == $end | get index.0?
	let lines = if $from == null or $to == null { $all } else { [...($all | first $from) ...($all | skip ($to + 1))] }
	# Into the (app) snippet every listener imports, before its first route and
	# the comment that route carries.
	let at = $lines | enumerate | where {|l| $l.item | str starts-with "  handle /auth/*"} | get index.0?
	if $at == null { error make {msg: "docker/Caddyfile has no `handle /auth/*` to place the flags route before"} }
	# Another host's block ends with its end marker, which is no comment of this route's.
	let start = $at - ($lines | first $at | reverse | take while {|l| ($l | str starts-with "  #") and not ($l | str ends-with ":end")} | length)
	[...($lines | first $start) ...$route ...($lines | skip $start)] | str join "\n" | $"($in)\n" | save-changed docker/Caddyfile
}

# flagd's flag definitions, from the program's `flagd.document`, into the file
# the flagd image carries and a launch on the host reads.
export def write [] {
	$in | from json | to json --indent 2 | $"($in)\n" | save-changed flags/flags.json
}

# The flags in the app's database (the program's `flagd.sql`), into flags/flags.sql, which an app with a
# database lists among its raw migrations.
export def sql [] {
	$in | from json | save-changed flags/flags.sql
}

# The app's flags in the form upstream pronto's built-in flags validate (the program's `flagd.upstream.document`),
# into flags.flagd.json beside program.cue; only where the app opted in (`flagsUpstream: true` in a .cue file of
# its own), else nothing is evaluated or written. A client flag naming accounts stops it: upstream would send
# those ids to every page.
export def upstream [] {
	let opted = (glob **/*.cue --exclude [**/node_modules/** **/.task/** **/.git/** **/.omc/** **/.claude/** **/flags_plugin.cue]
		| any {|f| (open --raw $f | lines | any {|l| $l =~ '^\s*flagsUpstream:\s*true\s*(//.*)?$' }) })
	if not $opted { return }
	let mise = ($env.SAYT_MISE_BIN? | default "mise")
	let r = (do { ^$mise exec -- cue export . -e flagd.upstream --out json } | complete)
	if $r.exit_code != 0 {
		print -e $r.stderr
		error make {msg: "cue export . -e flagd.upstream failed"}
	}
	let up = ($r.stdout | from json)
	if ($up.refused | is-not-empty) {
		error make {msg: $"pronto-flags: flagsUpstream cannot carry ($up.refused | str join ', '): a client flag with accounts would send those account ids to every page. Make the flag not client, or drop its accounts."}
	}
	$up.document | to json --indent 2 | $"($in)\n" | save-changed flags.flagd.json
}
