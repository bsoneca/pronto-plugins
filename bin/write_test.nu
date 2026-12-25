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

	# A link to nothing inside the app, pointing outside: on the way, and as the last folder.
	^ln -s ($out | path join missing) ($real | path join app gone)
	let dang = (apply $scratch {"gone/sub/d.txt": $spec} $app)
	check "a dangling link inside the app, as a folder on the way, is refused" ($dang.exit_code != 0 and ($dang.stderr | str contains "points to nothing") and not (($out | path join missing) | path exists))
	let dang2 = (apply $scratch {"gone/d.txt": $spec} $app)
	check "a dangling link inside the app, as the last folder before the file, is refused" ($dang2.exit_code != 0 and ($dang2.stderr | str contains "points to nothing") and not (($out | path join missing) | path exists))

	# A relative app path, none of whose parts exist yet, ends in a refusal and not a loop.
	{"e.txt": $spec} | to json | save --force ($scratch | path join files.json)
	let rel = (do { cd $scratch; ^$nu.current-exe -c $"source ($env.FILE_PWD | path join write.nu); main ($scratch | path join files.json) nowhere/app" | complete })
	check "a relative app path that does not exist is a result, not a loop" ($rel.exit_code == 0 and (($scratch | path join nowhere app e.txt) | path exists))
	let none = (apply $scratch {"f.txt": $spec} ($scratch | path join no such app))
	check "an app folder that does not exist is written, below its own root" ($none.exit_code == 0 and (($scratch | path join no such app f.txt) | path exists))

	rm -rf $scratch
}
