# What burnHold, the refused alerts and the burns' run floor do, run through the pinned promtool against the alerts as
# generated: `./saytw --script tools.nu nu journeys/promtool_test.nu`. It exports the rules and the cases in
# promtool_cases.cue and runs `promtool test rules` on each. Needs promtool (the version journeys/host.cue pins, in mise).
# ci runs it, with the promtool binary of the pinned release.
def main [] {
	cd ($env.FILE_PWD | path dirname)
	let dir = mktemp --directory
	# [rules file, the rules' expression, the cases' expression]
	let cases = [
		[held promtoolHeldRules promtoolBurstHeld]
		[none promtoolNoneRules promtoolBurstNone]
		[small promtoolSmallRules promtoolRefused]
		[small promtoolSmallRules promtoolNoRun]
		[small promtoolSmallRules promtoolFraction]
	]
	for c in $cases {
		^cue export ./journeys -e $c.1 --out yaml | save --force $"($dir)/($c.0).rules.yaml"
		^cue export ./journeys -e $c.2 --out yaml | save --force $"($dir)/($c.2).test.yaml"
	}
	# The cases name their rules file by its short name; vet first, so a pin that fails stops here.
	^cue vet -c ./journeys
	for c in $cases {
		print $"promtool: ($c.2)"
		^promtool test rules $"($dir)/($c.2).test.yaml"
	}
}
