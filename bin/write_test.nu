# bin/write.nu against scratch apps: `nu bin/write_test.nu`. An app reached through a
# symlinked parent takes a file into a new subfolder; a destination that leaves the app,
# through `..` or through a symlink inside it, is refused.

def check [what: string, ok: bool] {
	if not $ok { error make {msg: $"bin/write_test.nu: ($what)"} }
	print $"ok  ($what)"
}

def apply [dir: path, files: record, app: path] {
	let list = ($dir | path join files.json)
	$files | to json | save --force $list
	let write = ($env.FILE_PWD | path join write.nu)
	^$nu.current-exe -c $"source ($write); main ($list) ($app)" | complete
}

def main [] {
	let scratch = (mktemp --directory | path expand)
	let real = ($scratch | path join real)
	let link = ($scratch | path join link)
	let out = ($scratch | path join out)
	mkdir ($real | path join app) $out
	^ln -s $real $link
	let app = ($link | path join app)
	let spec = {text: "x", seed: false}

	let ok = (apply $scratch {"new/dir/a.txt": $spec} $app)
	check "an app under a symlinked parent takes a file into a new subfolder" ($ok.exit_code == 0 and (($real | path join app new dir a.txt) | path exists))

	let up = (apply $scratch {"new/../../escape.txt": $spec} $app)
	check "a destination leaving the app through .. is refused" ($up.exit_code != 0 and not (($real | path join escape.txt) | path exists))

	let up2 = (apply $scratch {"../escape.txt": $spec} $app)
	check "a destination one level up through .. is refused" ($up2.exit_code != 0 and not (($real | path join escape.txt) | path exists))

	^ln -s $out ($real | path join app inside)
	let via = (apply $scratch {"inside/sub/b.txt": $spec} $app)
	check "a symlink inside the app pointing outside is refused" ($via.exit_code != 0 and not (($out | path join sub b.txt) | path exists))

	mkdir ($real | path join app2)
	let sib = (apply $scratch {"../app2/c.txt": $spec} $app)
	check "a sibling folder sharing the app's name prefix is refused" ($sib.exit_code != 0 and not (($real | path join app2 c.txt) | path exists))

	rm -rf $scratch
}
