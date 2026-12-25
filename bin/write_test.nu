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
	try { cases $scratch } catch {|e| rm -rf $scratch; error make {msg: $e.msg} }
	rm -rf $scratch
}

def cases [scratch: path] {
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
	check "a dangling link inside the app, as a folder on the way, is refused" ($dang.exit_code != 0 and ($dang.stderr | str contains "points to nothing or to itself") and not (($out | path join missing) | path exists))
	let dang2 = (apply $scratch {"gone/d.txt": $spec} $app)
	check "a dangling link inside the app, as the last folder before the file, is refused" ($dang2.exit_code != 0 and ($dang2.stderr | str contains "points to nothing or to itself") and not (($out | path join missing) | path exists))

	# A relative app path, none of whose parts exist yet, is written and does not loop.
	{"e.txt": $spec} | to json | save --force ($scratch | path join files.json)
	let rel = (do { cd $scratch; ^$nu.current-exe -c $"source ($env.FILE_PWD | path join write.nu); main ($scratch | path join files.json) nowhere/app" | complete })
	check "a relative app path that does not exist is a result, not a loop" ($rel.exit_code == 0 and (($scratch | path join nowhere app e.txt) | path exists))
	let none = (apply $scratch {"f.txt": $spec} ($scratch | path join no such app))
	check "an app folder that does not exist is written, below its own root" ($none.exit_code == 0 and (($scratch | path join no such app f.txt) | path exists))

	# `..` read as text, as mkdir and save read it: a link on the way does not change where it leads.
	mkdir ($real | path join app r s) ($real | path join app ins)
	^ln -s ($real | path join app r s) ($real | path join app l)
	let viaup = (apply $scratch {"l/../../new/x.txt": $spec} $app)
	check "a destination through an inside link and .. that leaves the app is refused" ($viaup.exit_code != 0 and not (($real | path join new x.txt) | path exists))
	let back = (apply $scratch {"new/../ins/x.txt": $spec} $app)
	check "a destination that goes down and back up inside the app is written" ($back.exit_code == 0 and (($real | path join app ins x.txt) | path exists))
	let nowhere = (apply $scratch {"../x.txt": $spec} ($scratch | path join nothing app))
	check "a destination one level up from an app folder that does not exist is refused" ($nowhere.exit_code != 0 and not (($scratch | path join nothing x.txt) | path exists))

	# A folder that does not exist yet, then .., then a link that leads out: the link is resolved, nothing is made in out.
	let ghost = (apply $scratch {"missing/../inside/x.txt": $spec} $app)
	check "a missing folder, .., then a link out of the app is refused" ($ghost.exit_code != 0 and (ls $out | where name =~ "x.txt|missing" | is-empty))
	# mkdir must get the collapsed parent: `...` is ../.., so n is made in out only if the parent is not collapsed.
	mkdir ($real | path join app p)
	^ln -s $out ($real | path join app p ins2)
	let nn = (apply $scratch {"p/ins2/n/...": $spec} $app)
	check "a destination whose ... cancels a new folder behind a link out fails and makes nothing in out" ($nn.exit_code != 0 and (ls $out | where name =~ "/n$" | is-empty))
	# The app itself is not a file's place.
	let self = (apply $scratch {".": $spec} ($scratch | path join gone app))
	check "a destination equal to the app folder is refused" ($self.exit_code != 0 and not (($scratch | path join gone) | path exists))

	# A link that stays inside the app works, with a new subfolder below it.
	^ln -s ($real | path join app ins) ($real | path join app good)
	let good = (apply $scratch {"good/sub/y.txt": $spec} $app)
	check "an inside link with a new subfolder below it is written" ($good.exit_code == 0 and (($real | path join app ins sub y.txt) | path exists))

	# A file that is itself a link out of the app: written, seeded or merged through, it would leave.
	"{}" | save --force ($out | path join target.json)
	^ln -s ($out | path join target.json) ($real | path join app filelink.json)
	let fl = (apply $scratch {"filelink.json": $spec} $app)
	check "a file link pointing outside the app is refused" ($fl.exit_code != 0 and (open --raw ($out | path join target.json)) == "{}")
	let seed = (apply $scratch {"filelink.json": {text: "x", seed: true}} $app)
	check "a seeded file link pointing outside the app is refused" ($seed.exit_code != 0)
	let merge = (apply $scratch {"filelink.json": {text: "{\"k\": 1}", seed: false, merge: true}} $app)
	check "a merged file link pointing outside the app is refused" ($merge.exit_code != 0 and (open --raw ($out | path join target.json)) == "{}")
	^ln -s ($out | path join nothing.json) ($real | path join app dangle.json)
	let dseed = (apply $scratch {"dangle.json": {text: "x", seed: true}} $app)
	check "a seeded link to nothing outside the app is refused" ($dseed.exit_code != 0 and not (($out | path join nothing.json) | path exists))

	let seeded = (apply $scratch {"fresh.txt": {text: "s", seed: true}} $app)
	check "a seed file that is missing is written" ($seeded.exit_code == 0 and (open --raw ($real | path join app fresh.txt)) == "s")
	"old" | save --force ($real | path join app target.txt)
	^ln -s ($real | path join app target.txt) ($real | path join app inlink.txt)
	let il = (apply $scratch {"inlink.txt": $spec} $app)
	check "a file link to an existing file inside the app is written" ($il.exit_code == 0 and (open --raw ($real | path join app target.txt)) == "x")

	# The branches themselves: a seeded file is kept, a merge file is merged, each inside the app.
	"old" | save --force ($real | path join app kept.txt)
	let kept = (apply $scratch {"kept.txt": {text: "new", seed: true}} $app)
	check "a seeded file that is already there is kept" ($kept.exit_code == 0 and (open --raw ($real | path join app kept.txt)) == "old")
	'{"a": 1, "n": {"p": 1, "q": 2}, "l": [1, 2, 3]}' | save --force ($real | path join app m.json)
	let merged = (apply $scratch {"m.json": {text: "{\"n\": {\"q\": 9, \"r\": 3}, \"l\": [4]}", seed: false, merge: true}} $app)
	check "a merge file merges nested keys, replaces a list whole and keeps the other keys" ($merged.exit_code == 0 and (open ($real | path join app m.json)) == {a: 1, n: {p: 1, q: 9, r: 3}, l: [4]})
}
