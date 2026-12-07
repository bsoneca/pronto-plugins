# The collector's own cases (`collectorTests` of the `_late` and `_lateMulti` instances in tests.cue), run with
# `vector test`: `./saytw --script tools.nu nu journeys/collector_test.nu`. Needs vector (the version
# journeys/host.cue pins, in mise or on the PATH) and cue.
def main [] {
	cd ($env.FILE_PWD | path dirname)
	let dir = mktemp --directory
	for instance in ["_late" "_lateMulti"] {
		^cue export ./journeys -e $"($instance).collector" --out yaml | save --force $"($dir)/($instance).collector.yaml"
		^cue export ./journeys -e $"($instance).collectorTests" --out yaml | save --force $"($dir)/($instance).tests.yaml"
		print $"vector test: ($instance)"
		^vector test $"($dir)/($instance).collector.yaml" $"($dir)/($instance).tests.yaml"
	}
}
