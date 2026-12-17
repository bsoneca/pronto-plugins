source ../../release_test.nu
source ../helpers/flow.nu

def test_the_lease_duration_outlasts_the_longest_wait [] {
	print "test the Lease's duration is at least 1800 s and twice the longest single wait plus five minutes..."
	let w = (sandbox)
	let r = (in-world $w -c ("use " + ($engine_dir | path join nslease.nu) + "; [(nslease duration-for {job: 600, rollout: 180, primary: 300, standbys: 300} 90) (nslease duration-for {job: 60, rollout: 10, primary: 30, standbys: 30} 1200)] | to json --raw"))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | str trim) "[2100,2700]"
	rm -rf $w.dir
}

def test_each_hook_renews_the_lease [] {
	print "test run-hooks renews the namespace's Lease after each hook, not after the list..."
	let w = (sandbox)
	let body = $"use ($engine_dir | path join nslease.nu); let l = \(nslease acquire aprende\); run-hooks [[echo a] [echo b]] . c aprende aprende --lease $l"
	let r = (in-world $w -c (script $w $body))
	assert equal $r.exit_code 0 $r.stderr
	assert equal ((calls $w) | where {|c| $c | str starts-with "patch lease pronto-release" } | length) 2
	rm -rf $w.dir
}
