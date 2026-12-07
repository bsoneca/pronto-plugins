#!/usr/bin/env nu
# The node's k3s registries (README.md, "The node host"), written from a node's #Host registries values:
#
#   nu node/host/registries.nu render <host.json>                       # the file as it is written, each password a placeholder
#   nu node/host/registries.nu apply <host.json> [--check] [--node user@host]
#   nu node/host/registries.nu extract --host <registry> --to <file> [--node user@host]
#
# <host.json> is the node's #Host exported (`cue export -e host --out json`). `apply` writes /etc/rancher/k3s/registries.yaml,
# the file k3s reads once, at its start, so a change restarts k3s, and only a change does: a restart stops k3s alone (its unit's
# KillMode is process; kubelet.nu's header says how it was read), and running containers stay. Run it with no release running.
#
# No secret is in the values, in the host.json or on this machine. A config's `passwordFile` names a file on the node, under
# /etc/pronto (mode 0600, root's, one line, in a folder that is root's and that the group and others cannot write); the template
# this sends holds a placeholder for it, and the node's own script substitutes the file's content, as a YAML single-quoted scalar
# (each quote doubled), into a file beside the live one. Nothing prints the content or a hash of it: the node compares the two
# files and says "same" or "differs", and a refusal names the path.
#
# The write-safety is k3s-apply.nu's, shared with kubelet.nu (one lock for both, with the older kubelet lock, and a refusal while the other
# script's marker exists; the backup and the pending marker, the restart, the
# check, the rollback; its header says how), with these differences: k3s must be healthy (its unit active and `k3s crictl info`
# answering) before anything is installed, so a rollback is never to a k3s that was already down; the check is polled whatever the
# restart command returned (a slow start is not a failed one), though a failed restart command whose k3s then answers is not
# taken as loaded unless k3s is a new process (InvocationID, read before and after): else the marker stays and the next apply restarts once more, and the same holds for the restart of a rollback;
# at most two restarts for a change, and one more first when an earlier unchecked file had to be loaded; a live file already as #Host says, in content and in
# mode, restarts nothing, and one whose content is right and mode is wider than 0600 is chmodded
# to 0600 root, with no restart (k3s reads it at start only).
#
# It refuses, before writing anything: a password file that is missing, a link, not mode 0600 and root's, in an unsafe folder, empty,
# of more than one line or holding a control character (a newline cannot be written into a single-quoted scalar and read back as it
# was; a GCP key is one line when it is compact, `jq -c`), a k3s that is not healthy, and another apply holding the lock. Every ssh has
# a connect timeout and none is retried (a failed login can get the operator banned): ssh's own failure (255) stops the
# run, which makes no further login; after the install it also says what was left and to run the same command again.
#
# `extract` moves the password of a `configs` entry written inline into a file of its own, on the node, so the key never
# leaves it: it never overwrites one (a hard link made from a private temporary file does not replace), leaves an existing folder's mode
# alone (a new one is 0700), and reads only the single-quoted form this file writes (one line).
#
# `cue` must be on the PATH: the values are vetted against #Registries first. --root puts every path under it (for the tests).

use host.nu [sh]
use k3s-apply.nu

const here = path self | path dirname

const dir = "/etc/rancher/k3s"
const file = "/etc/rancher/k3s/registries.yaml"
const label = "k3s-registries"
const k3s_lock = "/etc/rancher/k3s/pronto-host.lock"

# host.nu's must, with ssh's own failure (255) kept as its own error for every remote operation.
def rmust [r: record, what: string]: nothing -> string {
	if $r.exit_code == 255 { k3s-apply rmust $label $r $what | ignore }
	if $r.exit_code != 0 { error make {msg: $"($label): ($what) failed: ($r.stderr | str trim)"} }
	$r.stdout
}

# The values must be what #Registries allows, before anything runs: they become the only node's pull configuration. A registry
# that skips TLS verification with no credentials is allowed and said.
def vet-registries [r: record] {
	let v = (try { $r | to json | do { ^cue vet -c ($here | path join schema host.cue) json: - -d '#Registries' } | complete } catch {
		error make {msg: $"($label): cue is required \(it vets the values against #Registries\) and could not be run"}
	})
	if $v.exit_code != 0 {
		error make {msg: $"($label): the host's registries are not what #Registries allows: ($v.stderr | str trim | str replace --all --regex '"(?:[^"\\]|\\.)*"' '"<redacted>"')"}
	}
	for c in ($r.configs? | default {} | transpose host v) {
		if ($c.v | get -o tls | default {} | get -o insecureSkipVerify) == true and ($c.v | get -o auth) == null {
			print --stderr $"($label): warning: ($c.host) skips TLS verification \(insecureSkipVerify\) and has no credentials: whoever answers is trusted for its images"
		}
	}
}

# The file as it is written, with `@@PW:<n>@@` where password file <n> goes, and those files, each once, in order of first use.
export def template [r: record]: nothing -> record<text: string, files: list<string>> {
	let mirrors = ($r.mirrors? | default {} | transpose host v | sort-by host)
	let configs = ($r.configs? | default {} | transpose host v | sort-by host)
	mut files = []
	mut text = ""
	if not ($mirrors | is-empty) {
		$text += "mirrors:\n"
		for m in $mirrors {
			$text += $"  \"($m.host)\":\n    endpoint: [($m.v.endpoint | each {|e| $'"($e)"' } | str join ',')]\n"
		}
	}
	if not ($configs | is-empty) {
		$text += "configs:\n"
		for c in $configs {
			let auth = ($c.v | get -o auth)
			let tls = ($c.v | get -o tls)
			$text += $"  \"($c.host)\":\n"
			if $auth != null {
				if $auth.passwordFile not-in $files { $files = ($files | append $auth.passwordFile) }
				let n = ($files | enumerate | where item == $auth.passwordFile | get 0.index)
				$text += $"    auth:\n      username: ($auth.username)\n      password: '@@PW:($n)@@'\n"
			}
			if $tls != null { $text += $"    tls:\n      insecure_skip_verify: ($tls.insecureSkipVerify)\n" }
		}
	}
	{text: $text, files: $files}
}


# The awk program that fills the placeholders from PW_<n> in its environment, a value at a time (a replacement is never read as a
# pattern, as sed's or bash's can be). It holds no single quote.
const fill = r#'{ s = $0; o = ""; while ((i = index(s, "@@PW:")) > 0) { r = substr(s, i + 5); j = index(r, "@@"); o = o substr(s, 1, i - 1) ENVIRON["PW_" substr(r, 1, j - 1)]; s = substr(r, j + 2) } print o s }'#

# The shell the node-side scripts share, as plain text (placeholders @X@ are filled by `str replace`, so no quoting of it is needed here).
# dir_ok: a folder, from the password file's up to $base, is a real folder (not a link), root's, and not writable by group or others.
const dir_ok = r#'dir_ok() { d="$1"; while :; do [ -d "$d" ] && [ ! -L "$d" ] && [ "$(stat -c %u "$d")" = "$uid" ] && [ $(( 8#$(stat -c %a "$d") & 022 )) -eq 0 ] || return 1; [ "$d" = "$base" ] && return 0; [ "$d" = / ] && return 1; d=$(dirname "$d"); done; }'#

# One password file: read and vetted, its content as a single-quoted scalar's body in PW_<n>. Never printed.
const read_one = r#'f='@P@'
[ -f "$f" ] && [ ! -L "$f" ] || { echo 'the password file @S@ is missing or not a regular file' >&2; exit 11; }
dir_ok "$(dirname "$f")" || { echo 'the folder of the password file @S@ is not root-owned, or the group or others can write to it' >&2; exit 18; }
[ "$(stat -c %a "$f")" = 600 ] && [ "$(stat -c %u "$f")" = "$uid" ] || { echo 'the password file @S@ is not mode 0600 and root-owned' >&2; exit 12; }
p=$(cat "$f") || { echo 'the password file @S@ cannot be read' >&2; exit 13; }
[ -n "$p" ] || { echo 'the password file @S@ is empty' >&2; exit 14; }
case "$p" in *$'\n'*|*$'\r'*) echo 'the password file @S@ holds more than one line' >&2; exit 15 ;; esac
case "$p" in *[[:cntrl:]]*|*$'\xc2\x85'*|*$'\xe2\x80\xa8'*|*$'\xe2\x80\xa9'*) echo 'the password file @S@ holds a control character' >&2; exit 19 ;; esac
esc=${p//"$q"/"$q$q"}
export PW_@N@="$esc"'#

# The whole stage script. @BUILD@ is one of the two below.
const stage = r#'set -u -o pipefail; umask 077; export LC_ALL=C
live='@LIVE@'; new="$live.new"; uid=$(id -u); q="'"; base='@ROOT@/etc/pronto'
@CLEAN@
@DIROK@
@READS@
@BUILD@
mode=missing
if [ -e "$live" ]; then mode=loose; if [ "$(stat -c %a "$live")" = 600 ] && [ "$(stat -c %u "$live")" = "$uid" ]; then mode=ok; fi; fi
echo "registries: state=$state mode=$mode"'#

# --check: both hashes are made on the node and must be 64 characters (two failed hashes are two empty strings, which are equal and
# say nothing); only the verdict is said.
const build_check = r#'want=$(awk '@FILL@' | sha256sum | cut -d' ' -f1) || { echo 'the new file could not be hashed' >&2; exit 16; }
[ "${#want}" -eq 64 ] || { echo 'the new file could not be hashed' >&2; exit 20; }
state=differs
if [ -e "$live" ]; then
have=$(sha256sum "$live" | cut -d' ' -f1) || { echo 'the live file could not be hashed' >&2; exit 16; }
[ "${#have}" -eq 64 ] || { echo 'the live file could not be hashed' >&2; exit 20; }
[ "$want" != "$have" ] || state=same
fi'#

# The write path compares the bytes with cmp: 0 same, 1 differs, anything else is an error (never "same").
const build_write = r#'awk '@FILL@' >"$new" && sync || { rm -f "$new"; echo 'the new file could not be written' >&2; exit 17; }
state=differs
if [ -e "$live" ]; then
cmp -s "$new" "$live"; c=$?
[ "$c" -le 1 ] || { rm -f "$new"; echo 'the new file and the live one could not be compared' >&2; exit 20; }
[ "$c" -ne 0 ] || state=same
fi'#

# The node-side script that reads and vets each password file, builds the file (beside the live one, or only its hash for --check),
# and says `registries: state=<same|differs> mode=<ok|loose|missing>`: the node compares, and neither a hash nor the content is said.
# The template is its standard input.
def stage-script [files: list<string>, root: string, --check]: nothing -> string {
	let reads = ($files | enumerate | each {|f|
		$read_one | str replace --all '@P@' ($root + $f.item) | str replace --all '@S@' $f.item | str replace --all '@N@' ($f.index | into string)
	} | str join "\n")
	let build = ((if $check { $build_check } else { $build_write }) | str replace --all '@FILL@' $fill)
	# A staged file (it holds the key) an earlier run left is removed first, whatever stops this one; --check writes nothing, so leaves it.
	let clean = if $check { "" } else { 'rm -f "$new"' }
	$stage | str replace '@LIVE@' $"($root)($file)" | str replace '@CLEAN@' $clean | str replace '@ROOT@' $root | str replace '@DIROK@' $dir_ok | str replace '@READS@' $reads | str replace '@BUILD@' $build
}

# What the stage script said: {state, mode}.
def staged [out: string]: nothing -> record {
	let m = ($out | lines | where {|l| $l starts-with "registries: " } | last 1 | get -o 0 | default "" | parse --regex '^registries: state=(?<state>same|differs) mode=(?<mode>ok|loose|missing)$' | get -o 0)
	if $m == null { error make {msg: $"($label): the node's script did not say what it built"} }
	$m
}

# Whether k3s is up and answering: its unit active and its runtime's info read.
def healthy [node: string]: nothing -> bool {
	let r = (sh $node "systemctl is-active --quiet k3s && k3s crictl info >/dev/null 2>&1")
	if $r.exit_code == 255 { error make {msg: $"($label): ssh failed, stopping: ($r.stderr | str trim)"} }
	$r.exit_code == 0
}

# Polls until k3s answers, up to $polls times.
def settled [node: string, polls: int, pause: duration, lock: string]: nothing -> bool {
	for _ in 1..$polls {
		k3s-apply beat $label $node $lock
		if (healthy $node) { return true }
		sleep $pause
	}
	false
}

# Runs `body`; a dropped ssh in it (255) says what was left and to run the same command again, then stops.
def recovering [live: string, root: string, body: closure]: nothing -> record {
	try { do $body } catch {|e|
		if ($e.msg | str starts-with $"($label): ssh failed") { k3s-apply print-recovery $label $live $"($root)($k3s_lock)" $"($root)($dir)/config.yaml.d/max-pods.yaml.pending" "kubelet.nu" }
		error make {msg: $e.msg}
	}
}

# Applies the registries, or with --check only says. Returns {code: 0 | 1}: 1 on drift (--check), a refusal, or a k3s that
# did not take the file. One apply at a time on a node, and none beside kubelet.nu's: one lock, and an unfinished apply of kubelet.nu refuses this.
export def apply-registries [r: record, --check, --node: string = "", --root: string = "", --polls: int = 60, --pause: duration = 2sec]: nothing -> record {
	vet-registries $r
	let t = (template $r)
	if $check { return (apply-locked $t "" --check --node $node --root $root --polls $polls --pause $pause) }
	k3s-apply with-lock $label $node $root $"($root)($dir)" $pause $"($root)($file).pending" $"($root)($dir)/config.yaml.d/max-pods.yaml.pending" "kubelet.nu" {|lock| apply-locked $t $lock --node $node --root $root --polls $polls --pause $pause }
}

def apply-locked [t: record, lock: string, --check, --node: string = "", --root: string = "", --polls: int = 60, --pause: duration = 2sec]: nothing -> record {
	let live = $root + $file
	let prev = $"($live).prev"
	let pending = $"($live).pending"
	let new = $"($live).new"
	let marked = ((rmust (sh $node $"if [ -e '($pending)' ]; then echo yes; fi") "reading the marker" | str trim) == "yes")
	let phase = (if $marked { rmust (sh $node $"cat '($pending)'") "reading the marker" | str trim } else { "" })
	# Only these four are ours: anything else (a marker a hand or a half-finished write left) stops the run before it installs or
	# restarts anything, and the operator looks at it.
	if $marked and not ($phase in ["had" "none" "rollback-had" "rollback-none"]) {
		print --stderr $"($label): ($pending) holds ($phase | to json --raw), none of had, none, rollback-had, rollback-none: nothing changed; check it by hand"
		return {code: 1}
	}
	let settle = (k3s-apply settle-script $live)
	let restart = (k3s-apply restarter $label $node $lock)
	let answers = {|| settled $node $polls $pause $lock }
	let rollback = (k3s-apply roll-backer $label "container runtime" $node $live $"($root)($dir)/config.yaml.d/max-pods.yaml.pending" "kubelet.nu" $restart $answers --poll-anyway)

	if $check {
		if $marked { print $"($pending): an earlier apply was not checked"; return {code: 1} }
		return (say-drift (staged (rmust (sh $node (stage-script $t.files $root --check) $t.text) "reading the files")) $live)
	}
	# An earlier apply's unfinished work comes first: an interrupted rollback is finished, a file that was installed and not checked is
	# loaded by one more restart (so at most two restarts for a change, and this one first when an earlier file was left unchecked).
	let earlier = {||
		if not $marked { return {done: false, code: 0} }
		if ($phase | str starts-with "rollback") {
			print "an earlier rollback did not finish: finishing it"
			return {done: true, code: (do $rollback).code}
		}
		print "an earlier apply installed the file and was not checked: restarting k3s to load it"
		let before = (k3s-apply invocation $label $node)
		let restarted = (do $restart)
		if not (do $answers) { return {done: true, code: (do $rollback).code} }
		if not ($restarted or (k3s-apply new-process $label $node $before)) {
			print --stderr $"($label): the restart command failed, though k3s answers: ($pending) and ($prev) are kept: apply again"
			return {done: true, code: 1}
		}
		rmust (sh $node $settle) $"removing ($pending) and ($prev)" | ignore
		{done: false, code: 0}
	}
	let e = (recovering $live $root $earlier)
	if $e.done { return {code: $e.code} }
	# What a refusal after that says: k3s was restarted once if a marker was found.
	let nothing = if $marked { "k3s was restarted to load the earlier file, and the new file was not installed" } else { "nothing changed" }
	let no_restart = if $marked { "no further restart" } else { "nothing restarted" }
	# From the stage on, a dropped ssh may leave the staged file (it holds the key): it is named, and the next run removes it first.
	let stage = {||
		let sr = (sh $node (stage-script $t.files $root) $t.text)
		if $sr.exit_code == 255 { error make {msg: $"($label): ssh failed, ($new) may hold the staged key \(the next apply removes it\): ($sr.stderr | str trim)"} }
		if $sr.exit_code != 0 {
			print --stderr $"($label): ($nothing): ($sr.stderr | str trim)"
			return {done: true, code: 1}
		}
		let s = (staged $sr.stdout)
		if $s.state == "same" {
			rmust (sh $node $"rm -f '($new)'") "removing the staged file" | ignore
			if $s.mode == "ok" { print $"($live) is as #Host says"; return {done: true, code: 0} }
			# The content is right and the mode is not: no restart, k3s reads it at its start.
			rmust (sh $node $"chmod 600 '($live)' && chown \"$\(id -u\):$\(id -g\)\" '($live)' && sync") "setting the file's mode" | ignore
			print $"($live) is as #Host says in content; its mode is now 0600 and root's, ($no_restart)"
			return {done: true, code: 0}
		}
		print $"($live) differs"
		# A k3s that is already down is not restarted into a file nobody has checked: a rollback would be to a k3s that never answered.
		if not (healthy $node) {
			rmust (sh $node $"rm -f '($new)'") "removing the staged file" | ignore
			print --stderr $"($label): k3s is not healthy \(its unit is not active, or `k3s crictl info` does not answer\): ($nothing), ($no_restart); this script did not install a file: find why k3s is down, start it, then run this again"
			return {done: true, code: 1}
		}
		{done: false, code: 0}
	}
	let st = (try { do $stage } catch {|e|
		if ($e.msg | str starts-with $"($label): ssh failed") and not ($e.msg | str contains "may hold the staged key") { error make {msg: $"($e.msg); ($new) may hold the staged key \(the next apply removes it\)"} }
		error make {msg: $e.msg}
	})
	if $st.done { return {code: $st.code} }
	# The install, then the restart and the check: from the rename on the new file is live and unchecked, and a dropped ssh (even at the
	# install itself, which may have finished) leaves nobody to roll back, so it says what was left and to run the same command again.
	let install = {||
		let make = $"[ -e '($new)' ] || { echo 'the staged file is gone' >&2; exit 1; }"
		let w = (sh $node (k3s-apply install-script $live $make --private))
		if $w.exit_code == 255 { error make {msg: $"($label): ssh failed while writing the file, stopping: ($w.stderr | str trim)"} }
		if $w.exit_code == 4 {
			print --stderr $"($label): the new file is installed but could not be synced: ($w.stderr | str trim); ($pending) and ($prev) are kept: apply again to load and check it"
			return {code: 1}
		}
		if $w.exit_code != 0 {
			print --stderr $"($label): writing the file failed, the live file is as it was: ($w.stderr | str trim)"
			return {code: 1}
		}
		let before = (k3s-apply invocation $label $node)
		let restarted = (do $restart)
		let up = (do $answers)
		if $up and ($restarted or (k3s-apply new-process $label $node $before)) {
			print "k3s answers with the new registries"
			rmust (sh $node $settle) $"removing ($pending) and ($prev) \(k3s took the file, but the marker stays: apply again\)" | ignore
			return {code: 0}
		}
		if $up {
			# k3s answers, but the restart command failed and it is the process it was: it may never have read the new file.
			print --stderr $"($label): the restart command failed, though k3s answers; whether it loaded the new file is not known: ($pending) and ($prev) are kept: apply again"
			return {code: 1}
		}
		print --stderr $"($label): k3s does not answer with the new file"
		do $rollback
	}
	recovering $live $root $install
}

# What --check says: "same" or "differs" only, never a hash or the content. Exit 1 on any drift.
def say-drift [s: record, live: string]: nothing -> record {
	if $s.state == "differs" {
		print $"($live) differs"
		return {code: 1}
	}
	if $s.mode != "ok" {
		print $"($live) is as #Host says in content, but its mode is not 0600 and root's"
		return {code: 1}
	}
	print $"($live) is as #Host says"
	{code: 0}
}

const extract_prog = r#'function unq(s) { if (length(s) >= 2 && (substr(s, 1, 1) == "\"" || substr(s, 1, 1) == Q) && substr(s, length(s), 1) == substr(s, 1, 1)) return substr(s, 2, length(s) - 2); return s }
function undouble(v, o, i) { o = ""; while ((i = index(v, Q Q)) > 0) { o = o substr(v, 1, i); v = substr(v, i + 2) } if (index(v, Q) > 0) return "\001"; return o v }
/^configs:/ { c = 1; next }
c && /^[^ ]/ { c = 0 }
c && /^  [^ ]/ { k = $0; sub(/^  /, "", k); sub(/:[ \t]*$/, "", k); inhost = (unq(k) == H); next }
c && inhost && /^      password:[ \t]/ { v = $0; sub(/^      password:[ \t]*/, "", v); if (length(v) >= 3 && substr(v, 1, 1) == Q && substr(v, length(v), 1) == Q) { u = undouble(substr(v, 2, length(v) - 2)); if (u != "\001") { print u; found = 1; exit } } }
END { if (!found) exit 1 }'#

# The extract script. The password goes to a private temporary file made by mktemp beside its target (removed by a trap whatever
# happens), is linked to the target (`ln` fails when the target exists, with no window between the test and the write) and the
# temporary name is then removed. An existing folder keeps its mode; a new one is 0700.
const extract_script = r#'set -u -o pipefail; umask 077; export LC_ALL=C
live='@LIVE@'; out='@OUT@'; dir=$(dirname "$out"); tmp=''
trap '[ -z "$tmp" ] || rm -f "$tmp"' EXIT
[ -e "$live" ] || { echo 'there is no registries file on the node' >&2; exit 21; }
[ ! -e "$out" ] || { echo 'the file @TO@ exists: never overwritten' >&2; exit 22; }
[ -d "$dir" ] || install -d -m 0700 "$dir" || { echo 'cannot create the folder' >&2; exit 23; }
tmp=$(mktemp "$out.XXXXXX") || { tmp=''; echo 'cannot make a temporary file' >&2; exit 27; }
awk -v H='@H@' -v Q="'" '@PROG@' "$live" >"$tmp" || { echo 'no one-line single-quoted password for @H@ under configs' >&2; exit 24; }
[ -s "$tmp" ] || { echo 'the password is empty' >&2; exit 25; }
if grep -q '[[:cntrl:]]' "$tmp"; then echo 'the password holds a control character' >&2; exit 28; fi
chmod 600 "$tmp" && sync && ln "$tmp" "$out" || { echo 'the file @TO@ could not be made (it exists, or the link failed)' >&2; exit 26; }
rm -f "$tmp"; tmp=''; sync
echo "wrote @TO@: $(wc -c <"$out" | tr -d ' ') bytes, mode 600"'#

# Moves the inline password of the config for $host into $to, on the node, mode 0600 and root's; never prints it.
export def extract-password [host: string, to: string, --node: string = "", --root: string = ""]: nothing -> record {
	if not ($host =~ '^(\*|[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]{1,5})?)$') { error make {msg: $"($label): ($host) is not a registry host"} }
	if not ($to =~ '^/etc/pronto/[A-Za-z0-9._/-]+$') or ($to =~ '//') or ($to =~ '(^|/)\.{1,2}(/|$)') or ($to =~ '/$') {
		error make {msg: $"($label): ($to) is not a path this writes: a file under /etc/pronto, plain"}
	}
	let script = ($extract_script | str replace --all '@LIVE@' $"($root)($file)" | str replace --all '@OUT@' $"($root)($to)" | str replace --all '@TO@' $to | str replace --all '@H@' $host | str replace '@PROG@' $extract_prog)
	let r = (sh $node $script)
	if $r.exit_code == 255 { error make {msg: $"($label): ssh failed, nothing changed: ($r.stderr | str trim)"} }
	if $r.exit_code != 0 {
		print --stderr $"($label): nothing written: ($r.stderr | str trim)"
		return {code: 1}
	}
	print ($r.stdout | str trim)
	{code: 0}
}

def "main render" [host: path] {
	let r = (open $host | get -o registries)
	if $r == null { error make {msg: "k3s-registries: the host holds no registries"} }
	vet-registries $r
	print --no-newline (template $r).text
}

def "main apply" [host: path, --check, --node: string = "", --root: string = "", --polls: int = 60, --pause: duration = 2sec] {
	let r = (open $host | get -o registries)
	if $r == null { error make {msg: "k3s-registries: the host holds no registries"} }
	let res = (apply-registries $r --check=$check --node $node --root $root --polls $polls --pause $pause)
	exit $res.code
}

def "main extract" [--host: string, --to: string, --node: string = "", --root: string = ""] {
	if $host == null or $to == null { error make {msg: "k3s-registries: extract needs --host and --to"} }
	let res = (extract-password $host $to --node $node --root $root)
	exit $res.code
}

def main [] {
	print "usage: registries.nu render <host.json> | apply <host.json> [--check] [--node user@host] | extract --host <registry> --to <file> [--node user@host]"
	exit 2
}
