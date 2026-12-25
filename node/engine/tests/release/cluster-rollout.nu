source ../../release_test.nu
source ../helpers/flow.nu

# The part tests/cluster_part.cue renders for the app named "app", as the Node of the fixture app (aprende) would hold it, its objects labelled for it.
def cluster-part-for [app: string]: nothing -> record {
	let r = (test-data clusterPartRelease.clusterPart)
	assert equal $r.exit_code 0 $r.stderr
	$r.stdout | str replace -a '"app"' $'"($app)"' | str replace -a '"pronto-app"' $'"pronto-($app)"' | from json
}

def test_the_cluster_part_is_applied_at_step_4b_and_checked_by_a_check [] {
	print "test a Node.clusterPart is applied after the server's dry run of the render, and only after the verified record is invalidated; --check only asks the server (PRONTO-734)..."
	let part = (cluster-part-for aprende)
	let w = (sandbox)
	let r = (in-world $w -c (script $w $"(inputs $w) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	let log = (calls $w)
	assert equal $r.exit_code 1 "the fake cluster has no type check to wait on: the release stops there, after the policies"
	assert (has $r.stderr "cluster part") $r.stderr
	let dry = (at $log '^apply --dry-run=server --server-side --force-conflicts --field-manager=pronto-release -f - <- ')
	let policy = (at $log '^apply --server-side --field-manager=pronto-aprende -f - <- ValidatingAdmissionPolicy/')
	let invalidated = (at $log '^patch configmap pronto-release')
	let secrets = (at $log '^apply --server-side --force-conflicts --field-manager=pronto-release -f - <- Secret')
	assert ($dry >= 0 and $dry < $policy) $"the part comes after the render's dry run: ($log | to nuon)"
	assert ($invalidated >= 0 and $invalidated < $policy) $"the record is invalidated before the part changes the cluster, so a release that stops at 4b leaves no record claiming the old cluster: ($log | to nuon)"
	assert (($secrets < 0) or $policy < $secrets) "the part comes before step 5"
	rm -rf $w.dir
	# a check asks the server about the part's writes and writes none
	let c = (sandbox)
	let k = (in-world $c -c (script $c $"(inputs $c) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json) --check"))
	assert equal $k.exit_code 0 $"($k.stdout)\n($k.stderr)"
	assert equal (writes $c) []
	assert ((calls $c) | any {|l| $l =~ '^apply --server-side --field-manager=pronto-aprende --dry-run=server -f - <- ValidatingAdmissionPolicy/' }) "the check did not ask the server about the policy"
	assert (has $k.stdout "check passed")
	rm -rf $c.dir
}

def test_the_engine_refuses_a_cluster_part_for_a_preview_or_a_tenant [] {
	print "test release-app itself refuses a Node.clusterPart for a preview or a tenant, before any call (PRONTO-734)..."
	let part = (cluster-part-for aprende)
	let w = (sandbox)
	let p = (in-world $w -c (script $w $"(inputs $w --preview rc) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json)"))
	assert ($p.exit_code != 0) "a preview applied a cluster part"
	assert (has $p.stderr "live release alone") $p.stderr
	assert equal (calls $w | length) 0 "a call was made for a refused part"
	let t = (in-world $w -c (script $w $"(inputs $w) let node = \($node | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json) --tenant"))
	assert ($t.exit_code != 0) "a tenant applied a cluster part"
	assert (has $t.stderr "live release alone") $t.stderr
	assert equal (calls $w | length) 0 "a call was made for a refused part"
	rm -rf $w.dir
}

# --- quiesce and hooks.beforeJobs (PRONTO-740 S4c) ---

def test_a_cluster_part_that_meets_a_foreign_object_stops_the_release_before_a_client_is_registered [] {
	print "test a Node.clusterPart naming an object that exists and is not its own stops the release before any client is registered and before the verified record is cleared (PRONTO-1823)..."
	let part = (cluster-part-for aprende)
	let policy = ($part.objects | where kind == "ValidatingAdmissionPolicy" | first)
	let resource = "validatingadmissionpolicies.admissionregistration.k8s.io"
	let release = {|w| in-world $w --runtime (runtime-dir-1-28) -c (script $w $"(inputs $w) let node = \($node | upsert waits.primary 1 | upsert waits.standbys 1 | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json)") }
	let w = (sandbox-1-28)
	"let s = (open --raw /dev/stdin | from json); $s | to json --raw" | save -f ($w.dir | path join register.nu)
	mkdir ($w.state | path join live_object $resource)
	{kind: "ValidatingAdmissionPolicy", metadata: {name: $policy.metadata.name}} | to json | save -f ($w.state | path join live_object $resource $policy.metadata.name)
	let r = (do $release $w)
	assert ($r.exit_code != 0) "the release was not stopped"
	assert (has $r.stderr "are not this part's") $r.stderr
	assert (not ($w.dir | path join register_in.log | path exists)) "a client was registered"
	assert equal (calls $w | where {|c| $c =~ '^patch configmap pronto-release' }) [] "the verified record was cleared"
	rm -rf $w.dir
}

def test_a_clustered_release_whose_part_makes_its_own_namespace_passes_its_check_and_its_first_release [] {
	print "test a Node.clusterPart that makes the Namespace its ServiceAccount and token Secret live in passes --check and goes on to apply while the Namespace is absent, naming what the check does not ask the server (a dry run does not store the Namespace) (PRONTO-1823)..."
	let part = (cluster-part-for aprende)
	assert ($part.objects | any {|o| $o.kind == "ServiceAccount" and $o.metadata.namespace == "studio-system" }) "the fixture part has a ServiceAccount in its own Namespace"
	let node = {|w, tail| in-world $w --runtime (runtime-dir-1-28) -c (script $w $"(inputs $w) let node = \($node | upsert waits.primary 1 | upsert waits.standbys 1 | upsert clusterPart (($part | to nuon))\); release-app $app_info $node $meta $compose $facts [] (pushed-json) ($tail)") }
	# the check
	let w = (sandbox-1-28)
	let k = (do $node $w "--check")
	assert equal $k.exit_code 0 $"the check was refused: ($k.stdout)\n($k.stderr)"
	assert (has $k.stdout "a check does not ask the server about ServiceAccount/studio-system/builder") $k.stdout
	assert (has $k.stdout "Secret/studio-system/builder-token") $k.stdout
	let log = (calls $w)
	assert ($log | any {|l| $l =~ '^apply --server-side --field-manager=pronto-aprende --dry-run=server -f - <- Namespace/studio-system' }) "the Namespace itself is still asked"
	assert (not ($log | any {|l| $l =~ 'dry-run=server.*ServiceAccount/builder' })) "a dry run of the ServiceAccount was sent to a server that cannot hold its Namespace"
	assert equal (writes $w) []
	rm -rf $w.dir
	# the release: its pre-check passes, so it goes on to the part itself (the fake has no type check to wait on, as in the first case above)
	let w = (sandbox-1-28)
	let r = (do $node $w "")
	assert (not (has $r.stderr "not found")) $r.stderr
	assert ((calls $w) | any {|l| $l =~ '^apply --server-side --field-manager=pronto-aprende -f - <- ValidatingAdmissionPolicy/' }) "the release did not reach the part's policies"
	rm -rf $w.dir
}
