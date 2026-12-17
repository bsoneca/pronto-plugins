source ../../release_test.nu
source ../helpers/flow.nu
source ../helpers/namespace.nu

# The namespace's release Lease as another release left it: held by `holder`, last renewed `age` ago.
def ns-lease [w: record, holder: string, age: duration] {
	mkdir ($w.state | path join lease)
	let at = ((date now) - $age | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%S%.6fZ")
	{apiVersion: "coordination.k8s.io/v1", kind: "Lease", metadata: {name: "pronto-release", namespace: "aprende", resourceVersion: "50", uid: "00000000-0000-0000-0000-000000000050", creationTimestamp: $at}, spec: {holderIdentity: $holder, leaseDurationSeconds: 1800, renewTime: $at}}
		| to json | save -f ($w.state | path join lease pronto-release)
}

def lease-release-app [w: record]: nothing -> record {
	in-world $w -c (script $w $"(inputs $w) release-app $app_info $node $meta $compose $facts [] (pushed-json)")
}

def test_a_second_release_of_a_namespace_is_refused_before_any_write [] {
	print "test a release while another's fresh pronto-release Lease is held is refused, naming the holder, before any write..."
	let w = (sandbox)
	ns-lease $w "other-host/42/abcd1234" 1min
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "another release of aprende holds pronto-release \(other-host/42/abcd1234 since") $r.stderr
	assert equal (writes $w) []
	assert equal (open --raw ($w.state | path join lease pronto-release) | from json | get spec.holderIdentity) "other-host/42/abcd1234" "the other release's Lease is left alone"
	rm -rf $w.dir
}

def test_an_expired_namespace_lease_is_taken_over [] {
	print "test an expired pronto-release Lease is taken over against its resourceVersion, and the release runs and leaves none..."
	let w = (sandbox)
	ns-lease $w "dead-host/1/deadbeef" 2hr
	let r = (lease-release-app $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (has $r.stderr "took over the expired pronto-release Lease of aprende") $r.stderr
	assert ((calls $w) | any {|c| $c | str starts-with "replace -f - <- Lease/pronto-release" })
	assert (not (ns-lease-path $w | path exists)) "the release's Lease is deleted at the end"
	rm -rf $w.dir
}

def test_a_takeover_that_loses_the_race_is_refused [] {
	print "test a takeover that finds the Lease modified (another release took it first) is refused before any write..."
	let w = (sandbox)
	ns-lease $w "dead-host/1/deadbeef" 2hr
	"" | save -f ($w.state | path join lease_conflict)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "another release of aprende holds pronto-release") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_failing_release_whose_lease_was_taken_over_undoes_nothing [] {
	print "test a failing release whose Lease another release took over rolls back nothing and leaves that release's Lease..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	"" | save -f ($w.state | path join lease_steal)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	# the renewal after the first rollout finds the Lease gone: that is the failure, and nothing is undone
	assert (has $r.stderr "no longer holds the pronto-release Lease of aprende") $r.stderr
	assert (has $r.stderr "another release holds the pronto-release Lease of aprende: nothing is rolled back") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	assert equal (open --raw (ns-lease-path $w) | from json | get spec.holderIdentity) "other-host/7/thief" "the other release keeps its Lease"
	rm -rf $w.dir
}

def test_a_release_leaves_no_namespace_lease_and_a_failed_one_drops_its_own [] {
	print "test the Lease is held for the whole release (created before the first write, deleted after the record) and a failed release deletes its own after the undo..."
	let w = (sandbox)
	let r = (lease-release-app $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let at = {|pat| $log | enumerate | where {|e| $e.item =~ $pat } | get index }
	assert ((do $at "create -f - <- Lease/pronto-release" | first) < (do $at "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende" | first)) "the Lease is created before the first write"
	assert ((do $at "patch lease pronto-release -n aprende" | is-not-empty)) "the Lease is renewed after the long phases"
	assert ((do $at "ConfigMap/pronto-release" | last) < (do $at "delete --raw /apis/coordination.k8s.io/v1/namespaces/aprende/leases/pronto-release" | last)) "the Lease goes after the record"
	assert (not (ns-lease-path $w | path exists)) "no Lease is left"
	rm -rf $w.dir
	let f = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($f.state | path join revision $"aprende-($n)") }
	"aprende-electric" | save -f ($f.state | path join rollout_fail)
	let failed = (lease-release-app $f)
	assert ($failed.exit_code != 0)
	let flog = (calls $f)
	let undo = ($flog | enumerate | where {|e| $e.item =~ "^rollout undo" } | get index | last)
	let dropped = ($flog | enumerate | where {|e| $e.item =~ "delete --raw /apis/coordination.k8s.io/v1/namespaces/aprende/leases/pronto-release" } | get index | last)
	assert ($undo < $dropped) "the undo comes before the Lease is let go"
	assert (not (ns-lease-path $f | path exists)) "a failed release leaves no Lease"
	rm -rf $f.dir
}

def test_a_steal_during_a_job_is_noticed_at_the_next_step_and_undoes_nothing [] {
	print "test a Lease taken over during a Job is noticed when the Job ends: the release stops there, no Deployment is rolled out or undone..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"" | save -f ($w.state | path join lease_steal_job)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "no longer holds the pronto-release Lease of aprende") $r.stderr
	assert (has $r.stderr "another release holds the pronto-release Lease of aprende: nothing is rolled back") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	assert (not ((writes $w) | any {|c| $c | str contains "Deployment/" })) "no Deployment was applied after the steal"
	assert equal (open --raw (ns-lease-path $w) | from json | get spec.holderIdentity) "other-host/7/thief"
	rm -rf $w.dir
}

def test_a_lease_that_cannot_be_read_is_a_warning_and_the_catch_undoes_nothing [] {
	print "test a Lease that cannot be read is a warning at each renewal, and a failing release that cannot read it says so and undoes nothing..."
	let w = (sandbox)
	for n in [crud electric auth caddy] { "3" | save -f ($w.state | path join revision $"aprende-($n)") }
	"aprende-electric" | save -f ($w.state | path join rollout_fail)
	"" | save -f ($w.state | path join lease_get_fail)
	let r = (lease-release-app $w)
	assert ($r.exit_code != 0)
	assert (has $r.stderr "was not read to renew it") $r.stderr
	assert (not (has $r.stderr "no longer holds")) "an unreadable Lease is not a lost one"
	assert ((calls $w) | any {|c| $c | str starts-with "rollout status" }) "the release reached its rollout"
	assert (has $r.stderr "could not read the pronto-release Lease of aprende: nothing is rolled back") $r.stderr
	assert (not ((calls $w) | any {|c| $c | str starts-with "rollout undo" })) "nothing was undone"
	rm -rf $w.dir
}

def test_a_fresh_namespace_takes_the_lease_once_its_namespace_exists [] {
	print "test a namespace that does not exist yet has its Namespace applied and then the Lease taken..."
	let w = (sandbox)
	"" | save -f ($w.state | path join lease_ns_missing)
	let r = (lease-release-app $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let log = (calls $w)
	let ns_at = ($log | enumerate | where {|e| $e.item =~ "apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Namespace/aprende" } | get index | first)
	let lease_at = ($log | enumerate | where {|e| $e.item =~ "create -f - <- Lease/pronto-release" } | get index)
	assert equal ($lease_at | length) 2 "taken twice: once refused, once held"
	assert (($lease_at | last) > $ns_at) "the Lease that is held comes after the Namespace"
	assert (not (ns-lease-path $w | path exists))
	rm -rf $w.dir
}
