# Writes the files a host's `cue export ./<host>/export -e files --out json`
# lists into an app: each path from the app's root, overwritten unless it is
# seeded and already there, so a file the app has made its own survives a
# regeneration. A `merge` file is JSON several hosts share (sayt reads one
# .say.json): this host's keys are merged into it, its lists replaced whole,
# and the other hosts' keys kept.
# A path's canonical form when part of it does not exist yet: the deepest ancestor
# that exists is resolved through its symlinks, the components below it are kept
# as written. A `..` below it is refused, since nothing there can be resolved.
def canonical [path: string] {
	let abs = if ($path | str starts-with "/") { $path } else { $env.PWD | path join $path }
	mut base = $abs
	mut rest = []
	while not ($base | path exists) {
		# A link that points to nothing reads as missing, and where it leads is unknown.
		if (^test -L $base | complete | get exit_code) == 0 { error make {msg: $"($path) goes through a link that points to nothing"} }
		let up = ($base | path dirname)
		if $up == $base or $up == "" { error make {msg: $"($path) cannot be resolved"} }
		$rest = ($rest | prepend ($base | path basename))
		$base = $up
	}
	if ($rest | any {|c| $c == ".." }) { error make {msg: $"($path) cannot be resolved"} }
	$rest | reduce --fold ($base | path expand) {|c, acc| $acc | path join $c }
}

def main [files: path, app: path] {
	open --raw $files | from json | transpose path spec | each {|f|
		let dest = $app | path join $f.path
		# A symlink inside the app must not carry a write out of it.
		let root = canonical $app
		let dir = canonical ($dest | path dirname)
		if not ($dir == $root or ($dir | str starts-with ($root | path join ""))) { error make {msg: $"($f.path) resolves outside the app"} }
		if $f.spec.seed and ($dest | path exists) {
			print $"kept    ($f.path)"
		} else if ($f.spec.merge? | default false) and ($dest | path exists) {
			open --raw $dest | from json | merge deep --strategy=overwrite ($f.spec.text | from json) | to json --indent 2 | $"($in)\n" | save --force --raw $dest
			print $"merged  ($f.path)"
		} else {
			mkdir ($dest | path dirname)
			$f.spec.text | save --force --raw $dest
			print $"wrote   ($f.path)"
		}
	} | ignore
}
