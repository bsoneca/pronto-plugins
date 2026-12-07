# The OpenTofu engine a folder imports: this repository's `infra/`, fetched at the commit the folder's plugin.pin names into cue.mod/pkg
# (git-ignored: the plugin is published as a git repository, not to a CUE registry), and the verbs (.say.cue) with it. A folder keeps a copy of
# this file as its plugin.nu, beside plugin.pin, and runs it by hand, in the folder:
#   ./saytw --script tools.nu nu plugin.nu          fetch the pinned commit: after a checkout, and after a change of the pin
#   ./saytw --script tools.nu nu plugin.nu check    fetch it again to a temporary folder and refuse on any difference: .say.cue, this file and
#                                                   every file of cue.mod/pkg's copy against the pinned commit's (verify@infra and release@infra run it)
# The verbs never fetch: setup, generate and lint only say when the copy is missing. The pin is a full commit id. The fetch asks for that
# commit alone, checks it got that commit (not a tag or another that git resolves to) before it copies a file, and runs nothing it fetched.
# It reads no environment git: every GIT_* variable is hidden from git, no global or system config or attributes are read (a smudge filter
# would alter what is checked out), replace objects are off, only https and file are allowed (file for the cases, which run a copy of this
# script with the constant below rewritten to a local repository), nothing is asked on a terminal, no template is copied, and `--` comes
# before the repository (as pin_git in pronto's .github/pins.sh).
const github = "https://github.com/bsoneca/pronto-plugins"
const version = 2
const base = "cue.mod/pkg/github.com/bsoneca/pronto-plugins"

def pin []: nothing -> string {
	let sha = (try { open --raw plugin.pin | str trim } catch { error make {msg: "plugin.nu: plugin.pin is missing"} })
	if ($sha !~ '^[0-9a-f]{40}$') { error make {msg: $"plugin.nu: plugin.pin does not hold a full commit id: ($sha)"} }
	$sha
}

def is-link [p: string]: nothing -> bool { (^test -L $p | complete).exit_code == 0 }

# Where the copy goes may not be reached through a link: a link in the way would send the swap elsewhere.
def no-links [] {
	for p in ["cue.mod" "cue.mod/pkg" "cue.mod/pkg/github.com" $base $"($base)/infra"] {
		if (is-link $p) { error make {msg: $"plugin.nu: ($p) is a symbolic link: remove it first"} }
	}
}

# The pinned commit's tree in a directory of its own, or one line saying why not. The caller removes the directory.
def fetched [sha: string]: nothing -> string {
	let dir = (mktemp --directory)
	let git = {|...a|
		hide-env --ignore-errors ...($env | columns | where {|k| $k starts-with "GIT_" })
		with-env {GIT_CONFIG_GLOBAL: /dev/null, GIT_CONFIG_NOSYSTEM: "1", GIT_ATTR_NOSYSTEM: "1", GIT_NO_REPLACE_OBJECTS: "1", GIT_ALLOW_PROTOCOL: "https:file", GIT_TERMINAL_PROMPT: "0"} {
			^git -c core.hooksPath=/dev/null -c core.attributesFile=/dev/null -c core.autocrlf=false -C $dir ...$a | complete
		}
	}
	let steps = [
		[init --quiet --template=]
		[fetch --quiet --depth 1 --no-recurse-submodules --no-tags -- $github $sha]
		[checkout --quiet FETCH_HEAD]
	]
	for s in $steps {
		let r = (do $git ...$s)
		if $r.exit_code != 0 {
			rm --recursive --force $dir
			error make {msg: $"plugin.nu: could not fetch ($sha): ($r.stderr | str trim | lines | first)"}
		}
	}
	let got = (do $git rev-parse HEAD).stdout | str trim
	if $got != $sha {
		rm --recursive --force $dir
		error make {msg: $"plugin.nu: fetched ($got), not the pinned ($sha)"}
	}
	for f in [infra/say.cue.txt infra/plugin.nu] {
		if not ($dir | path join $f | path exists) {
			rm --recursive --force $dir
			error make {msg: $"plugin.nu: ($sha) holds no ($f)"}
		}
	}
	$dir
}

def main [] {
	let sha = (pin)
	no-links
	let dir = (fetched $sha)
	mkdir $base
	# The copy and the verbs are made beside their places, under names nobody can predict, and moved in last.
	let next = (mktemp --directory --tmpdir-path $base --suffix .next)
	let verbs = (mktemp --tmpdir-path . --suffix .next .say.cue.XXXXXX)
	try {
		^cp -R $"($dir)/infra/." $next
		cp ($dir | path join infra say.cue.txt) $verbs
		no-links
	} catch {|e|
		rm --recursive --force $dir $next $verbs
		error make {msg: $"plugin.nu: could not copy the plugin: ($e.msg)"}
	}
	rm --recursive --force $"($base)/infra"
	mv $next $"($base)/infra"
	mv --force $verbs .say.cue
	rm --recursive --force $dir
	print $"fetched ($sha) into ($base)/infra"
}

# The paths of the symbolic links under a directory, relative to it.
def links [d: string]: nothing -> list<string> {
	^find $d -type l | lines | each {|l| $l | str replace $"($d)/" "" } | sort
}

def "main check" [] {
	let sha = (pin)
	no-links
	# CUE merges cue.mod/gen and cue.mod/usr into a package with the same path as cue.mod/pkg's: a copy there would add to the pinned one.
	for k in [gen usr] {
		if ($"cue.mod/($k)/github.com/bsoneca/pronto-plugins" | path exists) { error make {msg: $"plugin.nu: cue.mod/($k) holds github.com/bsoneca/pronto-plugins, which CUE merges into the pinned copy: remove it"} }
	}
	let dir = (fetched $sha)
	let same = {|a: string, b: string| (try { (open --raw $a) == (open --raw $b) } catch { false }) }
	let bad = [
		(if not (do $same ($dir | path join infra say.cue.txt) .say.cue) { ".say.cue is not the verbs of plugin.pin: run plugin.nu" })
		(if not (do $same ($dir | path join infra plugin.nu) plugin.nu) { "plugin.nu is not the pinned commit's: copy infra/plugin.nu from it" })
		(if not (($"($base)/infra" | path exists) and (^diff -r ($dir | path join infra) $"($base)/infra" | complete).exit_code == 0) { $"($base)/infra is not plugin.pin's infra/: run plugin.nu" })
		# diff follows a link to a file with the same content: a link the commit does not have is refused whatever it points at.
		(if ($"($base)/infra" | path exists) and ((links $"($base)/infra") != (links ($dir | path join infra))) { $"($base)/infra holds a symbolic link that plugin.pin's infra/ does not: run plugin.nu" })
	] | compact
	rm --recursive --force $dir
	if ($bad | is-not-empty) { error make {msg: ($bad | first)} }
	print "ok  .say.cue, plugin.nu and the fetched plugin are the pinned commit's"
}
