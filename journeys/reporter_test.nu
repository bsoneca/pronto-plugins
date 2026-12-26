# The reporter's error handling, run as a page runs it (reporter_check.js): `./saytw --script tools.nu nu
# journeys/reporter_test.nu`, which needs deno and cue. The scrub cases it checks are data in schema.cue (`scrubCases`),
# exported here and handed to the check; the collector's own cases are made from the same list.
def main [] {
	cd ($env.FILE_PWD | path dirname)
	let cases = (mktemp --suffix .json)
	^cue export ./journeys -e _late.scrubCases --out json | save --force $cases
	let r = (^deno run --no-config --allow-read --allow-write --allow-env journeys/reporter_check.js $cases | complete)
	rm --force $cases
	print --no-newline $r.stdout
	print --no-newline --stderr $r.stderr
	if $r.exit_code != 0 { error make {msg: $"journeys/reporter_check.js exited ($r.exit_code)"} }
}
