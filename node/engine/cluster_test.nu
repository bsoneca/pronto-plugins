#!/usr/bin/env nu
# Run with: nu node/engine/cluster_test.nu   (needs `cue` and python3; no cluster, no registry)
#
# cluster.nu (PRONTO-734), step 4b of the node release: an app's cluster part read, classified and applied. The part is the one tests/cluster_part.cue renders
# (`clusterPartRelease`), so the schema's output is what the engine is held to; kubectl is fixtures/fake-kubectl-cluster, a small API server that logs every call.
# Held: foreign objects stop the release before any write; the first adoption through the part's manager; the order of the writes; the token Secret created once and
# never written again; a type-check warning (or one that never comes) fails; a leftover is retired by label with its uid and resourceVersion, and nothing without the
# label is deleted; `--check` writes nothing; a failed read stops everything. That an app without a part runs none of this is the contract test's.

const engine_dir = path self .
const cluster_nu = (path self cluster.nu)

use std/assert

const label = "pronto.dev/cluster-part"

def main [] {
	print "Running cluster part tests...\n"
	let part = (cue-part)
	test_the_kinds_table_is_the_schemas
	test_the_part_is_held_to_the_allow_list $part
	test_a_fresh_part_is_written_in_order_after_every_read $part
	test_a_foreign_object_stops_the_release_before_any_write $part
	test_a_foreign_object_stops_a_check_too $part
	test_the_first_adoption_goes_through_the_manager $part
	test_the_token_secret_is_created_once $part
	test_a_type_check_warning_fails_before_the_rights $part
	test_a_type_check_that_never_comes_fails $part
	test_probes_run_after_the_bindings_before_the_rights $part
	test_a_probe_still_in_the_opposite_verdict_is_retried $part
	test_a_probe_that_never_flips_fails_naming_it $part
	test_a_denied_probe_with_another_message_fails $part
	test_a_missing_crd_fails_without_retry $part
	test_a_denial_by_another_policy_fails $part
	test_transient_api_errors_are_retried $part
	test_a_first_grant_probe_waits_for_the_rights $part
	test_a_user_with_no_right_at_all_fails_at_the_deadline $part
	test_a_check_asks_no_probe $part
	test_a_leftover_is_retired_by_label_with_preconditions $part
	test_a_delete_whose_object_changed_is_refused $part
	test_a_check_writes_nothing $part
	test_a_failed_read_stops_before_any_write $part
	test_a_failed_listing_stops_before_any_write $part
	test_an_apply_that_fails_midway_writes_no_rights $part
	test_the_engine_holds_the_label_the_manager_and_the_secrets_to_the_app $part
	test_staged_names_are_content_hashes $part
	test_a_staged_type_check_warning_leaves_the_old_set_bound $part
	test_a_staged_probe_failure_takes_the_new_bindings_back $part
	test_the_swap_retires_the_old_guards_before_any_right $part
	test_fixed_names_the_manager_made_are_retired_and_foreign_ones_stop_the_release $part
	test_a_new_rule_that_admits_what_the_old_one_denies_is_caught_after_the_swap $part
	test_the_old_generations_denial_does_not_meet_the_strict_probe $part
	test_a_failed_put_back_keeps_the_new_bindings $part
	test_a_staged_check_writes_nothing $part
	print "\nAll cluster part tests passed."
}

# --- the world ---

# The part the schema renders for the app "app" (tests/cluster_part.cue): every kind of the allow-list, labelled.
def cue-part []: nothing -> record {
	let r = (do { cd ($engine_dir | path join ../..); ^cue export ./node/engine/tests -e clusterPartRelease.clusterPart --out json } | complete)
	assert equal $r.exit_code 0 $r.stderr
	$r.stdout | from json
}

def world [part: record]: nothing -> record {
	let d = (mktemp -d -t cluster-part.XXXXXX | str trim)
	mkdir ($d | path join bin) ($d | path join state)
	cp ($engine_dir | path join fixtures fake-kubectl-cluster) ($d | path join bin kubectl)
	$part | to json | save -f ($d | path join part.json)
	{dir: $d, state: ($d | path join state), part: ($d | path join part.json)}
}

def kind-plural [kind: string]: nothing -> string { $kind | $in | match $in {
	"Namespace" => "namespaces", "ServiceAccount" => "serviceaccounts", "Secret" => "secrets", "ClusterRole" => "clusterroles", "ClusterRoleBinding" => "clusterrolebindings"
	"ValidatingAdmissionPolicy" => "validatingadmissionpolicies", "ValidatingAdmissionPolicyBinding" => "validatingadmissionpolicybindings"
} }

# An object the cluster already holds.
def seed [w: record, o: record] {
	let dir = ($w.state | path join objs (kind-plural $o.kind))
	mkdir $dir
	$o | to json | save -f ($dir | path join $"(($o.metadata.namespace? | default ''))_($o.metadata.name).json")
}

def held [w: record, kind: string, name: string, --namespace: string = ""]: nothing -> any {
	let f = ($w.state | path join objs (kind-plural $kind) $"($namespace)_($name).json")
	if ($f | path exists) { open $f } else { null }
}

def stored [name: string, kind: string, labels: record, managed: list, --uid: string = "u1", --rv: string = "5", --namespace: string = ""]: nothing -> record {
	{apiVersion: "v1", kind: $kind, metadata: ({name: $name, uid: $uid, resourceVersion: $rv, generation: 1, labels: $labels, managedFields: $managed} | if ($namespace | is-empty) { $in } else { insert namespace $namespace })}
}

def mine []: nothing -> record { {($label): "app"} }
def applied-by [manager: string]: nothing -> list { [{manager: $manager, operation: "Apply"}] }

def --wrapped release-part [w: record, ...flags: string]: nothing -> record {
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let script = $"use ($cluster_nu); open ($w.part) | cluster apply-cluster-part $in app ($flags | str join ' ') | to json --raw"
	with-env {PATH: $path, FAKE_DIR: $w.state} {
		do { ^$nu.current-exe --no-config-file -c $script } | complete
	}
}

def calls [w: record]: nothing -> list {
	let f = ($w.state | path join calls.jsonl)
	if ($f | path exists) { open --raw $f | lines | each {|l| $l | from json } } else { [] }
}

def writes [w: record]: nothing -> list { calls $w | where write == true }

# One line a write: the verb, and the objects' kinds and names.
def shape [c: record]: nothing -> string {
	$"($c.args | first) (if ($c.objects | is-empty) { ($c.args | skip 1 | first 3 | str join ' ') } else { $c.objects | each {|o| $'($o.kind)/($o.name)' } | str join ',' })"
}

def done [w: record] { rm -rf $w.dir }

# --- tests ---

def test_the_kinds_table_is_the_schemas [] {
	print "test cluster.nu's table of kinds is the schema's #ClusterPartKinds..."
	use cluster.nu
	let r = (do { cd ($engine_dir | path join schema); ^cue export node.cue -e '#ClusterPartKinds' --out json } | complete)
	assert equal $r.exit_code 0 $r.stderr
	assert equal ($r.stdout | from json | to json) ($cluster.kinds | to json) "the table of cluster.nu differs from #ClusterPartKinds"
}

def test_the_part_is_held_to_the_allow_list [part: record] {
	print "test a kind outside the allow-list, an unlabelled object and a wrong apiVersion are refused before anything is read..."
	use cluster.nu
	let pod = {apiVersion: "v1", kind: "Pod", metadata: {name: "p", namespace: "x", labels: {($label): "app"}}}
	let unlabelled = {apiVersion: "v1", kind: "Namespace", metadata: {name: "x"}}
	let wrong = {apiVersion: "v2", kind: "Namespace", metadata: {name: "x", labels: {($label): "app"}}}
	for o in [$pod $unlabelled $wrong] {
		let r = (try { cluster check-part ($part | update objects [$o]) app; "" } catch {|e| $e.msg })
		assert ($r | str contains "cluster part") $"($o.kind): ($r)"
	}
	let w = (world ($part | update objects [$pod]))
	let r = (release-part $w)
	assert ($r.exit_code != 0) "a Pod was applied"
	assert equal (calls $w | length) 0 "a call was made for a refused part"
	done $w
}

def test_a_fresh_part_is_written_in_order_after_every_read [part: record] {
	print "test a fresh part reads everything first, then writes policies, bindings, rights, the Secret created and the bindings of rights last..."
	let w = (world $part)
	let r = (release-part $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let all = (calls $w)
	let first_write = ($all | enumerate | where item.write == true | first | get index)
	assert ($all | first $first_write | all {|c| $c.args.0 == "get" }) "something other than a read came before the first write"
	assert (($all | first $first_write | length) >= ($part.objects | length)) "not every object was read before the first write"
	assert equal (writes $w | each {|c| shape $c }) [
		"apply ValidatingAdmissionPolicy/studio-tenant-hosts"
		"apply ValidatingAdmissionPolicyBinding/studio-tenant-hosts"
		"apply Namespace/studio-system,ClusterRole/studio-tenants,ServiceAccount/builder"
		"create Secret/builder-token"
		"apply ClusterRoleBinding/studio-tenants"
	]
	# every apply is server-side under the part's manager, and nothing is forced over another manager's fields
	for c in (writes $w | where {|c| $c.args.0 == "apply" }) {
		assert ($c.args | any {|a| $a == "--server-side" }) $"($c.args)"
		assert ($c.args | any {|a| $a == "--field-manager=pronto-app" }) $"($c.args)"
		assert (not ($c.args | any {|a| $a == "--force-conflicts" })) "a conflict was forced"
	}
	assert equal (held $w ClusterRole studio-tenants | get metadata.labels) (mine)
	let out = ($r.stdout | lines | last | from json)
	assert equal $out.adopted []
	assert equal $out.retired []
	done $w
}

def test_a_foreign_object_stops_the_release_before_any_write [part: record] {
	print "test an object the cluster holds for someone else stops the release, naming it, with nothing written..."
	for foreign in [
		(stored studio-tenants ClusterRole {} (applied-by "kubectl-client-side-apply"))
		(stored studio-tenants ClusterRole {($label): "other"} (applied-by "pronto-app"))
		(stored studio-tenant-hosts ValidatingAdmissionPolicy {"app.kubernetes.io/managed-by": "helm"} [{manager: "helm", operation: "Update"}])
	] {
		let w = (world $part)
		seed $w $foreign
		let r = (release-part $w)
		assert ($r.exit_code != 0) $"a foreign object did not stop the release: ($r.stdout)"
		assert ($r.stderr | str contains $"($foreign.kind)/($foreign.metadata.name)") $r.stderr
		assert ($r.stderr | str contains "nothing was written") $r.stderr
		assert equal (writes $w | length) 0 $"a write was made: (writes $w | each {|c| shape $c } | str join '; ')"
		assert equal (held $w $foreign.kind $foreign.metadata.name | get metadata.uid) "u1" "the foreign object moved"
		done $w
	}
}

def test_a_foreign_object_stops_a_check_too [part: record] {
	print "test --check refuses a foreign object as the release does..."
	let w = (world $part)
	seed $w (stored builder ServiceAccount {} [{manager: "someone", operation: "Update"}] --namespace studio-system)
	let r = (release-part $w --check)
	assert ($r.exit_code != 0) "the check passed over a foreign object"
	assert ($r.stderr | str contains "ServiceAccount/studio-system/builder") $r.stderr
	assert equal (writes $w | length) 0
	done $w
}

def test_the_first_adoption_goes_through_the_manager [part: record] {
	print "test objects an earlier apply made under the part's manager (no label yet) are adopted and labelled; the Secret is labelled, not recreated..."
	let w = (world $part)
	seed $w (stored studio-tenants ClusterRole {} (applied-by "pronto-app"))
	seed $w (stored studio-tenant-hosts ValidatingAdmissionPolicy {} (applied-by "pronto-app"))
	seed $w (stored builder-token Secret {} [{manager: "pronto-app", operation: "Apply"}] --namespace studio-system)
	let r = (release-part $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let out = ($r.stdout | lines | last | from json)
	assert equal ($out.adopted | sort) (["ClusterRole/studio-tenants" "Secret/studio-system/builder-token" "ValidatingAdmissionPolicy/studio-tenant-hosts"] | sort)
	assert equal (held $w ClusterRole studio-tenants | get metadata.labels) (mine) "the adopted ClusterRole carries the label now"
	assert equal (held $w Secret builder-token --namespace studio-system | get metadata.labels) (mine) "the adopted Secret was labelled"
	assert (not (writes $w | any {|c| $c.args.0 == "create" })) "the existing Secret was created again"
	assert (writes $w | any {|c| $c.args.0 == "label" }) "the Secret was not labelled"
	done $w
}

def test_the_token_secret_is_created_once [part: record] {
	print "test a token Secret the part already made is not written again, and an absent one is created..."
	let w = (world $part)
	let token = (stored builder-token Secret (mine) [{manager: "pronto-app", operation: "Update"}] --rv 77 --namespace studio-system | merge {type: "kubernetes.io/service-account-token", data: {token: "eA=="}})
	seed $w $token
	let r = (release-part $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (not (writes $w | any {|c| $c.objects | any {|o| $o.kind == "Secret" } })) "the Secret was written again"
	assert (not (writes $w | any {|c| $c.args.0 == "label" })) "an owned Secret was labelled again"
	let after = (held $w Secret builder-token --namespace studio-system)
	assert equal $after.metadata.resourceVersion "77"
	assert equal $after.data.token "eA==" "the controller's token moved"
	# a second run over what the first made changes no Secret
	let again = (release-part $w)
	assert equal $again.exit_code 0 $again.stderr
	done $w
	let fresh = (world $part)
	assert equal (release-part $fresh).exit_code 0
	assert (writes $fresh | any {|c| $c.args.0 == "create" and ($c.objects | any {|o| $o.kind == "Secret" }) }) "an absent Secret was not created"
	let twice = (release-part $fresh)
	assert equal $twice.exit_code 0 $twice.stderr
	assert equal (writes $fresh | where {|c| $c.args.0 == "create" } | length) 1 "the Secret was created twice"
	done $fresh
}

def test_a_type_check_warning_fails_before_the_rights [part: record] {
	print "test a policy whose type check warns fails the release, and neither its binding nor a right is written..."
	let w = (world $part)
	"studio-tenant-hosts" | save -f ($w.state | path join typecheck_warn)
	let r = (release-part $w)
	assert ($r.exit_code != 0) "a type-check warning did not fail"
	assert ($r.stderr | str contains "type check of studio-tenant-hosts warns") $r.stderr
	assert ($r.stderr | str contains "HTTPRoute") "the warning's text is shown"
	assert equal (writes $w | each {|c| shape $c }) ["apply ValidatingAdmissionPolicy/studio-tenant-hosts"] "only the policy: no binding makes it enforce before its type check passed"
	assert equal (held $w ValidatingAdmissionPolicyBinding studio-tenant-hosts) null "a binding was written past a failed type check"
	assert equal (held $w ClusterRole studio-tenants) null "a right was applied past a failed type check"
	done $w
}

def test_a_type_check_that_never_comes_fails [part: record] {
	print "test a type check that does not reach the policy's generation fails at the deadline..."
	let w = (world $part)
	"studio-tenant-hosts" | save -f ($w.state | path join typecheck_never)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "a type check that never ran passed"
	assert ($r.stderr | str contains "did not reach generation") $r.stderr
	assert equal (held $w ClusterRole studio-tenants) null
	done $w
}

# --- probes (PRONTO-735) ---

def probes []: nothing -> list {
	[
		{name: "foreign-host", policy: "studio-tenant-hosts", as: "system:serviceaccount:studio-system:builder", expect: "denied", message: "foreign host", object: {apiVersion: "v1", kind: "Namespace", metadata: {name: "probe-foreign"}}}
		{name: "good-host", policy: "studio-tenant-hosts", as: "system:serviceaccount:studio-system:builder", expect: "admitted", object: {apiVersion: "v1", kind: "Namespace", metadata: {name: "probe-good"}}}
	]
}

def verdicts [first: list, then: list = [], --policy: string = "studio-tenant-hosts"]: nothing -> record {
	{"Namespace/probe-foreign": {verdicts: $first, message: "the foreign host is refused", policy: $policy}} | merge (if ($then | is-empty) { {} } else { {"Namespace/probe-good": {verdicts: $then}} })
}

def probe-calls [w: record]: nothing -> list { calls $w | where {|c| $c.args | any {|a| $a | str starts-with "--as=" } } }

def test_probes_run_after_the_bindings_before_the_rights [part: record] {
	print "test each probe is a server dry run as its user, after the bindings and before any right is written..."
	let w = (world ($part | upsert probes (probes)))
	verdicts [denied] | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let all = (calls $w | each {|c| if ($c.args | any {|a| $a | str starts-with "--as=" }) { "probe" } else if $c.write { $"write ($c.objects | first | get -o kind | default '')" } else { "read" } } | where {|x| $x != "read" })
	assert equal ($all | first 3) ["write ValidatingAdmissionPolicy" "write ValidatingAdmissionPolicyBinding" "probe"] ($all | to nuon)
	assert equal ($all | enumerate | where item == "probe" | length) 2
	assert equal ($all | get 3) "probe"
	assert equal ($all | get 4) "write Namespace"
	let first = (probe-calls $w | first)
	assert ($first.args | any {|a| $a == "--as=system:serviceaccount:studio-system:builder" }) $"($first.args)"
	assert ($first.args | any {|a| $a == "--dry-run=server" })
	assert equal $first.write false
	assert equal (held $w Namespace probe-foreign) null "a probe was stored"
	done $w
}

def test_a_probe_still_in_the_opposite_verdict_is_retried [part: record] {
	print "test a probe admitted twice and then denied passes, and the rights wait for it..."
	let w = (world ($part | upsert probes (probes | first 1)))
	verdicts [admitted admitted denied] | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w --deadline 5sec --poll 20ms)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (probe-calls $w | length) 3 "the probe was not retried until its verdict"
	done $w
}

def test_a_probe_that_never_flips_fails_naming_it [part: record] {
	print "test a probe still admitted at the deadline fails naming it, with no right written..."
	let w = (world ($part | upsert probes (probes | first 1)))
	verdicts [admitted] | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "a probe that never denied passed"
	assert ($r.stderr | str contains "probe foreign-host") $r.stderr
	assert ($r.stderr | str contains "still admitted") $r.stderr
	assert (not (writes $w | any {|c| $c.objects | any {|o| $o.kind in [Namespace ClusterRole ServiceAccount Secret ClusterRoleBinding] } })) "a right was written before the probe held"
	assert equal (held $w ClusterRole studio-tenants) null
	done $w
}

def test_a_denied_probe_with_another_message_fails [part: record] {
	print "test a denied probe that does not carry its message fails..."
	let w = (world ($part | upsert probes [(probes | first | update message "the hosts message")]))
	verdicts [denied] | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "a refusal for another reason passed"
	assert ($r.stderr | str contains "not by its message") $r.stderr
	assert ($r.stderr | str contains "probe foreign-host") $r.stderr
	done $w
}

def test_a_missing_crd_fails_without_retry [part: record] {
	print "test an error that is no verdict (a missing CRD) fails at once, never retried or skipped..."
	let w = (world ($part | upsert probes (probes | first 1)))
	"Namespace" | save -f ($w.state | path join probe_nocrd)
	let r = (release-part $w --deadline 5sec --poll 20ms)
	assert ($r.exit_code != 0) "a probe of a missing CRD passed"
	assert ($r.stderr | str contains "no matches for kind") $r.stderr
	assert equal (probe-calls $w | length) 1 "the failure was retried"
	assert equal (held $w ClusterRole studio-tenants) null
	done $w
}

def test_a_denial_by_another_policy_fails [part: record] {
	print "test a denied probe naming its policy is not met by another policy's refusal..."
	let w = (world ($part | upsert probes [(probes | first | update policy "another-policy")]))
	verdicts [denied] | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "another policy's refusal met the probe"
	assert ($r.stderr | str contains "another-policy") $r.stderr
	done $w
}

def test_transient_api_errors_are_retried [part: record] {
	print "test a 429 on a probe is retried inside the deadline, not a failure..."
	let w = (world ($part | upsert probes (probes | first 1)))
	verdicts [denied] | to json | save -f ($w.state | path join probes.json)
	"2" | save -f ($w.state | path join probe_transient)
	let r = (release-part $w --deadline 5sec --poll 20ms)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (probe-calls $w | length) 3
	done $w
}

def test_a_first_grant_probe_waits_for_the_rights [part: record] {
	print "test a probe as a user whose rights this part writes is asked again after the rights, and a first release converges..."
	let user = "system:serviceaccount:studio-system:builder"
	let w = (world ($part | upsert probes (probes | each {|p| $p | update as $user })))
	verdicts [denied] | to json | save -f ($w.state | path join probes.json)
	{($user): "studio-tenants"} | to json | save -f ($w.state | path join probe_rbac.json)
	let r = (release-part $w --deadline 5sec --poll 20ms)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let seq = (calls $w | each {|c| if ($c.args | any {|a| $a | str starts-with "--as=" }) { "probe" } else if $c.write { $"write ($c.objects | first | get -o kind | default '')" } else { "read" } } | where {|x| $x != "read" })
	assert equal ($seq | last) "probe" ($seq | to nuon)
	assert equal ($seq | last 3 | first) "write ClusterRoleBinding" ($seq | to nuon)
	assert equal ($seq | where {|x| $x == "probe" } | length) 4 "each probe was asked once before the rights (forbidden) and once after"
	done $w
}

def test_a_user_with_no_right_at_all_fails_at_the_deadline [part: record] {
	print "test a probe whose user is forbidden even after the rights fails at the deadline, naming it..."
	let user = "system:serviceaccount:studio-system:ghost"
	let w = (world ($part | upsert probes [(probes | first | update as $user)]))
	verdicts [denied] | to json | save -f ($w.state | path join probes.json)
	{($user): "never-written"} | to json | save -f ($w.state | path join probe_rbac.json)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "a forbidden probe passed"
	assert ($r.stderr | str contains "probe foreign-host") $r.stderr
	assert ($r.stderr | str contains "still forbidden") $r.stderr
	done $w
}

def test_a_check_asks_no_probe [part: record] {
	print "test --check asks no probe: its dry run enforces nothing..."
	let w = (world ($part | upsert probes (probes)))
	let r = (release-part $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (probe-calls $w | length) 0
	done $w
}

def test_a_leftover_is_retired_by_label_with_preconditions [part: record] {
	print "test labelled objects that left the spec are retired in order with their uid and resourceVersion, and nothing without the label is deleted..."
	let w = (world $part)
	seed $w (stored old-binding ValidatingAdmissionPolicyBinding (mine) (applied-by "pronto-app") --uid "ub" --rv "11")
	seed $w (stored old-policy ValidatingAdmissionPolicy (mine) (applied-by "pronto-app") --uid "up" --rv "12")
	seed $w (stored old-crb ClusterRoleBinding (mine) (applied-by "pronto-app") --uid "ucb" --rv "13")
	seed $w (stored old-role ClusterRole (mine) (applied-by "pronto-app") --uid "ucr" --rv "14")
	# not the part's: no label, another app's label, another manager's
	seed $w (stored hand-role ClusterRole {} (applied-by "someone") --uid "uh")
	seed $w (stored other-role ClusterRole {($label): "another"} (applied-by "someone") --uid "uo")
	seed $w (stored admin ClusterRole {"kubernetes.io/bootstrapping": "rbac-defaults"} [{manager: "kube-apiserver", operation: "Update"}] --uid "ua")
	let r = (release-part $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let del = (writes $w | where {|c| $c.args.0 == "delete" })
	assert equal ($del | each {|c| $c.args | get 2 | split row "/" | last }) ["old-binding" "old-policy" "old-crb" "old-role"] "retire order: bindings, policies, ClusterRoleBindings, ClusterRoles"
	assert equal ($del | each {|c| $c.body.preconditions }) [{uid: "ub", resourceVersion: "11"} {uid: "up", resourceVersion: "12"} {uid: "ucb", resourceVersion: "13"} {uid: "ucr", resourceVersion: "14"}]
	assert ($del | all {|c| $c.args.1 == "--raw" and ($c.args.2 | str starts-with "/apis/") }) "a delete went by name, not by raw path"
	# the retires come after every apply
	let idx = (writes $w | each {|c| $c.args.0 })
	assert equal ($idx | last 4) [delete delete delete delete]
	for gone in [[ValidatingAdmissionPolicyBinding old-binding] [ValidatingAdmissionPolicy old-policy] [ClusterRoleBinding old-crb] [ClusterRole old-role]] {
		assert equal (held $w $gone.0 $gone.1) null $"($gone.1) stayed"
	}
	for stays in [hand-role other-role admin] { assert ((held $w ClusterRole $stays) | is-not-empty) $"($stays) was deleted" }
	assert equal ($r.stdout | lines | last | from json | get retired | length) 4
	done $w
}

def test_a_delete_whose_object_changed_is_refused [part: record] {
	print "test a retire of an object that changed since it was read is refused by its precondition, and the object stays..."
	let w = (world $part)
	seed $w (stored old-role ClusterRole (mine) (applied-by "pronto-app") --uid "ucr" --rv "14")
	"old-role" | save -f ($w.state | path join change_before_delete)
	let r = (release-part $w)
	assert ($r.exit_code != 0) "a changed object was deleted"
	assert ($r.stderr | str contains "Precondition") $r.stderr
	assert ((held $w ClusterRole old-role) | is-not-empty) "the object is gone"
	done $w
}

def test_a_check_writes_nothing [part: record] {
	print "test --check makes no write: every apply, create, label and delete is a server dry run..."
	let w = (world $part)
	seed $w (stored old-role ClusterRole (mine) (applied-by "pronto-app") --uid "ucr" --rv "14")
	seed $w (stored builder-token Secret {} [{manager: "pronto-app", operation: "Apply"}] --namespace studio-system)
	let r = (release-part $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w | length) 0 $"writes in a check: (writes $w | each {|c| shape $c } | str join '; ')"
	let all = (calls $w)
	assert (($all | where {|c| $c.args.0 in [apply create label] } | length) >= 4) "the check did not ask the server about the writes"
	assert ($all | where {|c| $c.args.0 in [apply create label] } | all {|c| $c.args | any {|a| $a == "--dry-run=server" } }) "a write was not a dry run"
	assert ($all | where {|c| $c.args.0 == "delete" } | all {|c| $c.body.dryRun == ["All"] }) "a delete was not a dry run"
	assert equal (held $w ClusterRole studio-tenants) null "an object exists after a check"
	assert ((held $w ClusterRole old-role) | is-not-empty) "a leftover was deleted by a check"
	assert equal (held $w Secret builder-token --namespace studio-system | get metadata.labels) {} "the Secret was labelled by a check"
	done $w
}

def test_a_failed_read_stops_before_any_write [part: record] {
	print "test a read that fails (denied, API down) stops the release with nothing written, not as an absent object..."
	let w = (world $part)
	"1" | save -f ($w.state | path join get_fail)
	let r = (release-part $w)
	assert ($r.exit_code != 0) "a failed read was taken as absent"
	assert ($r.stderr | str contains "reading") $r.stderr
	assert equal (writes $w | length) 0
	done $w
}

def test_a_failed_listing_stops_before_any_write [part: record] {
	print "test a read by label that fails, while every single read succeeds, stops the release with nothing written..."
	let w = (world $part)
	"1" | save -f ($w.state | path join list_fail)
	let r = (release-part $w)
	assert ($r.exit_code != 0) "a failed listing was taken as no leftovers"
	assert ($r.stderr | str contains "listing") $r.stderr
	assert equal (writes $w | length) 0 $"a write was made: (writes $w | each {|c| shape $c } | str join '; ')"
	done $w
}

def test_an_apply_that_fails_midway_writes_no_rights [part: record] {
	print "test an apply that fails after the policies went in writes no binding, no right and retires nothing..."
	let w = (world $part)
	seed $w (stored old-role ClusterRole (mine) (applied-by "pronto-app") --uid "ucr" --rv "14")
	"ValidatingAdmissionPolicyBinding" | save -f ($w.state | path join apply_fail)
	let r = (release-part $w)
	assert ($r.exit_code != 0) "a failed apply did not stop the release"
	assert equal (writes $w | each {|c| shape $c }) ["apply ValidatingAdmissionPolicy/studio-tenant-hosts" "apply ValidatingAdmissionPolicyBinding/studio-tenant-hosts"] "the failed apply is the last write"
	assert equal (held $w ClusterRole studio-tenants) null "a right was applied after a failed apply"
	assert ((held $w ClusterRole old-role) | is-not-empty) "a leftover was retired after a failed apply"
	done $w
}

def test_the_engine_holds_the_label_the_manager_and_the_secrets_to_the_app [part: record] {
	print "test the engine refuses a label, a manager or a Secret the schema would refuse, whatever the Node says (another app's objects are never adopted or retired)..."
	use cluster.nu
	let token = ($part.objects | where kind == Secret | first)
	let refusals = [
		[other-key ($part | update label.key "app.kubernetes.io/name") "label is"]
		[other-value ($part | update label.value "other-app") "label is"]
		[other-manager ($part | update manager "pronto-other") "manager is"]
		[no-manager ($part | reject manager) "manager is"]
		[opaque ($part | update objects ($part.objects | each {|o| if $o.kind == Secret { $o | update type "Opaque" } else { $o } })) "service-account token"]
		[data ($part | update objects ($part.objects | each {|o| if $o.kind == Secret { $o | insert data {token: "eA=="} } else { $o } })) "carries data"]
		[string-data ($part | update objects ($part.objects | each {|o| if $o.kind == Secret { $o | insert stringData {token: "x"} } else { $o } })) "carries data"]
		[no-account ($part | update objects ($part.objects | each {|o| if $o.kind == Secret { $o | update metadata.annotations {} } else { $o } })) "names no ServiceAccount"]
		[kube-namespace ($part | update objects ($part.objects | append {apiVersion: "v1", kind: "Namespace", metadata: {name: "kube-system", labels: {($label): "app"}}})) "system namespace"]
		[token-other-account ($part | update objects ($part.objects | each {|o| if $o.kind == Secret { $o | update metadata.annotations {"kubernetes.io/service-account.name": "elsewhere"} } else { $o } })) "not a ServiceAccount of the part"]
		[binding-role-outside ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update roleRef.name "cluster-admin" } else { $o } })) "not a ClusterRole of the part"]
		[binding-role-kind ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update roleRef.kind "Role" } else { $o } })) "not a ClusterRole of rbac"]
		[binding-group ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update subjects [{kind: "Group", name: "system:authenticated", apiGroup: "rbac.authorization.k8s.io"}] } else { $o } })) "which is everyone"]
		[binding-anonymous ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update subjects [{kind: "User", name: "system:anonymous", apiGroup: "rbac.authorization.k8s.io"}] } else { $o } })) "which is everyone"]
		[binding-serviceaccounts ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update subjects [{kind: "Group", name: "system:serviceaccounts", apiGroup: "rbac.authorization.k8s.io"}] } else { $o } })) "group of ServiceAccounts"]
		[binding-serviceaccounts-ns ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update subjects [{kind: "Group", name: "system:serviceaccounts:kube-system", apiGroup: "rbac.authorization.k8s.io"}] } else { $o } })) "group of ServiceAccounts"]
		[binding-kube-sa ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update subjects [{kind: "ServiceAccount", name: "default", namespace: "kube-system"}] } else { $o } })) "system namespace"]
		[role-aggregate-label ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRole { $o | update metadata.labels ($o.metadata.labels | insert "rbac.authorization.k8s.io/aggregate-to-admin" "true") } else { $o } })) "aggregates into"]
		[role-aggregation-rule ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRole { $o | insert aggregationRule {clusterRoleSelectors: [{matchLabels: {a: "b"}}]} } else { $o } })) "aggregates into"]
		[binding-user-sa ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update subjects [{kind: "User", name: "system:serviceaccount:kube-system:default", apiGroup: "rbac.authorization.k8s.io"}] } else { $o } })) "a ServiceAccount by username"]
		[binding-group-nodes ($part | update objects ($part.objects | each {|o| if $o.kind == ClusterRoleBinding { $o | update subjects [{kind: "Group", name: "system:nodes", apiGroup: "rbac.authorization.k8s.io"}] } else { $o } })) "group of the system"]
	]
	# an app named for one of the engine's own field managers adopts the objects those applies made
	for a in [release sops runtime oidc] {
		let msg = (try { cluster check-part ($part | update label.value $a | update manager $"pronto-($a)") $a; "" } catch {|e| $e.msg })
		assert ($msg | str contains "own field manager") $"($a): ($msg)"
	}
	for r in $refusals {
		let msg = (try { cluster check-part $r.1 app; "" } catch {|e| $e.msg })
		assert ($msg | str contains $r.2) $"($r.0): ($msg)"
		# and the release over it reads nothing and writes nothing
		let w = (world $r.1)
		let run = (release-part $w)
		assert ($run.exit_code != 0) $"($r.0) was applied"
		assert equal (calls $w | length) 0 $"($r.0): a call was made"
		done $w
	}
	assert equal $token.type "kubernetes.io/service-account-token"
	cluster check-part $part app
}

# --- staged guards (PRONTO-737) ---

# The part staged, its policy and binding carrying `rule` in their specs.
def staged-part [part: record, rule: string]: nothing -> record {
	$part | upsert staged true | update objects ($part.objects | each {|o|
		match $o.kind {
			"ValidatingAdmissionPolicy" => ($o | upsert spec {validations: [{expression: $rule}]})
			"ValidatingAdmissionPolicyBinding" => ($o | upsert spec {policyName: "studio-tenant-hosts", validationActions: ["Deny"]})
			_ => $o
		}
	})
}

def guards-of [p: record]: nothing -> record {
	let staged = (stage-of $p)
	{policy: ($staged.objects | where kind == ValidatingAdmissionPolicy | first), binding: ($staged.objects | where kind == ValidatingAdmissionPolicyBinding | first)}
}

def stage-of [p: record]: nothing -> record {
	use cluster.nu
	cluster stage-names $p
}

# An old generation's guards as the cluster holds them.
def seed-old-set [w: record, old: record] {
	seed $w ((stored $old.policy.metadata.name ValidatingAdmissionPolicy (mine) (applied-by "pronto-app") --uid "up-old" --rv "7") | merge {spec: $old.policy.spec})
	seed $w ((stored $old.binding.metadata.name ValidatingAdmissionPolicyBinding (mine) (applied-by "pronto-app") --uid "ub-old" --rv "8") | merge {spec: $old.binding.spec})
}

def test_staged_names_are_content_hashes [part: record] {
	print "test a staged policy and binding are named by the hash of their spec, a binding after its policy's new name, and a changed rule renames both..."
	use cluster.nu
	let a = (guards-of (staged-part $part "rule one"))
	let a2 = (guards-of (staged-part $part "rule one"))
	let b = (guards-of (staged-part $part "rule two"))
	assert equal $a.policy.metadata.name $a2.policy.metadata.name "the same spec gave another name"
	assert ($a.policy.metadata.name =~ '^studio-tenant-hosts-[0-9a-f]{10}$') $a.policy.metadata.name
	assert equal $a.binding.spec.policyName $a.policy.metadata.name "the binding names another policy"
	assert ($a.policy.metadata.name != $b.policy.metadata.name) "a changed rule kept its policy name"
	assert ($a.binding.metadata.name != $b.binding.metadata.name) "a changed rule kept its binding name"
	assert equal $b.binding.spec.policyName $b.policy.metadata.name
	assert equal ($a.policy.metadata.annotations | get "pronto.dev/cluster-part-base") "studio-tenant-hosts"
	# the order of a spec's keys is not part of its hash
	assert equal (cluster content-name x {a: 1, b: {c: 2, d: 3}}) (cluster content-name x {b: {d: 3, c: 2}, a: 1})
	# nor is the order of the keys of records inside a list
	assert equal (cluster content-name x {l: [{a: 1, b: 2}, {c: 3, d: 4}]}) (cluster content-name x {l: [{b: 2, a: 1}, {d: 4, c: 3}]})
	# an unchanged part applied twice writes the same names and retires nothing
	let w = (world (staged-part $part "rule one"))
	assert equal (release-part $w).exit_code 0
	assert ((held $w ValidatingAdmissionPolicy $a.policy.metadata.name) | is-not-empty) "the hashed policy was not written"
	assert equal (held $w ValidatingAdmissionPolicy studio-tenant-hosts) null "the app's name was written"
	assert equal (release-part $w).exit_code 0
	assert equal (calls $w | where {|c| $c.args.0 == "delete" and $c.write } | length) 0 "an unchanged part retired something"
	done $w
}

def test_a_staged_type_check_warning_leaves_the_old_set_bound [part: record] {
	print "test a policy whose type check warns is applied unbound: the old policy and binding stay, and no binding names the new one..."
	let old = (guards-of (staged-part $part "rule one"))
	let new = (guards-of (staged-part $part "rule two"))
	let w = (world (staged-part $part "rule two"))
	seed-old-set $w $old
	$new.policy.metadata.name | save -f ($w.state | path join typecheck_warn)
	let r = (release-part $w)
	assert ($r.exit_code != 0) "a warning did not stop the release"
	assert ($r.stderr | str contains "type check") $r.stderr
	assert equal (writes $w | each {|c| shape $c }) [$"apply ValidatingAdmissionPolicy/($new.policy.metadata.name)"] "something besides the new, unbound policy was written"
	assert ((held $w ValidatingAdmissionPolicyBinding $old.binding.metadata.name) | is-not-empty) "the old binding is gone"
	assert ((held $w ValidatingAdmissionPolicy $old.policy.metadata.name) | is-not-empty) "the old policy is gone"
	assert equal (held $w ValidatingAdmissionPolicyBinding $new.binding.metadata.name) null "the new binding was written"
	done $w
}

def test_a_staged_probe_failure_takes_the_new_bindings_back [part: record] {
	print "test a probe that fails after the new bindings went in deletes them, leaving the old guards alone enforcing, and no right is written..."
	let old = (guards-of (staged-part $part "rule one"))
	let new = (guards-of (staged-part $part "rule two"))
	let w = (world ((staged-part $part "rule two") | upsert probes (probes | first 1)))
	seed-old-set $w $old
	verdicts [admitted] | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "a failing probe did not stop the release"
	assert ($r.stderr | str contains "taken back") $r.stderr
	assert equal (held $w ValidatingAdmissionPolicyBinding $new.binding.metadata.name) null "the new binding stayed"
	assert ((held $w ValidatingAdmissionPolicyBinding $old.binding.metadata.name) | is-not-empty) "the old binding was taken too"
	assert ((held $w ValidatingAdmissionPolicy $old.policy.metadata.name) | is-not-empty) "the old policy was retired"
	assert equal (held $w Namespace studio-system) null "a right was written"
	done $w
}

def test_the_swap_retires_the_old_guards_before_any_right [part: record] {
	print "test a changed rule is a new policy and binding beside the old, probed, and the old binding then the old policy retire before the first right..."
	let old = (guards-of (staged-part $part "rule one"))
	let new = (guards-of (staged-part $part "rule two"))
	let w = (world ((staged-part $part "rule two") | upsert probes (probes | first 1)))
	seed-old-set $w $old
	verdicts [denied] --policy $new.policy.metadata.name | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w | each {|c| shape $c }) [
		$"apply ValidatingAdmissionPolicy/($new.policy.metadata.name)"
		$"apply ValidatingAdmissionPolicyBinding/($new.binding.metadata.name)"
		$"delete --raw /apis/admissionregistration.k8s.io/v1/validatingadmissionpolicybindings/($old.binding.metadata.name) -f"
		$"delete --raw /apis/admissionregistration.k8s.io/v1/validatingadmissionpolicies/($old.policy.metadata.name) -f"
		"apply Namespace/studio-system,ClusterRole/studio-tenants,ServiceAccount/builder"
		"create Secret/builder-token"
		"apply ClusterRoleBinding/studio-tenants"
	]
	assert equal (held $w ValidatingAdmissionPolicyBinding $old.binding.metadata.name) null
	assert equal (held $w ValidatingAdmissionPolicy $old.policy.metadata.name) null
	assert ((held $w ValidatingAdmissionPolicy $new.policy.metadata.name) | is-not-empty)
	let out = ($r.stdout | lines | last | from json)
	assert equal ($out.retired | length) 2 ($out | to nuon)
	done $w
}

def test_fixed_names_the_manager_made_are_retired_and_foreign_ones_stop_the_release [part: record] {
	print "test the guards an earlier hand applied under the app's names (no label, the part's manager) are retired by the first staged release, and another's stop it before any write..."
	let new = (guards-of (staged-part $part "rule one"))
	let w = (world (staged-part $part "rule one"))
	seed $w (stored studio-tenant-hosts ValidatingAdmissionPolicyBinding {} (applied-by "pronto-app") --uid "ub1")
	seed $w (stored studio-tenant-hosts ValidatingAdmissionPolicy {} (applied-by "pronto-app") --uid "up1")
	let r = (release-part $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (held $w ValidatingAdmissionPolicyBinding studio-tenant-hosts) null "the fixed-name binding stayed"
	assert equal (held $w ValidatingAdmissionPolicy studio-tenant-hosts) null "the fixed-name policy stayed"
	assert ((held $w ValidatingAdmissionPolicy $new.policy.metadata.name) | is-not-empty)
	done $w
	let f = (world (staged-part $part "rule one"))
	seed $f (stored studio-tenant-hosts ValidatingAdmissionPolicy {"app.kubernetes.io/managed-by": "helm"} [{manager: "helm", operation: "Update"}])
	let r = (release-part $f)
	assert ($r.exit_code != 0) "a foreign fixed name did not stop the release"
	assert ($r.stderr | str contains "ValidatingAdmissionPolicy/studio-tenant-hosts") $r.stderr
	assert equal (writes $f | length) 0 "a write was made"
	done $f
}

def test_a_staged_check_writes_nothing [part: record] {
	print "test --check of a staged part makes only server dry runs and keeps the old guards..."
	let old = (guards-of (staged-part $part "rule one"))
	let w = (world (staged-part $part "rule two"))
	seed-old-set $w $old
	let r = (release-part $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w | length) 0 (writes $w | each {|c| shape $c } | str join '; ')
	assert ((held $w ValidatingAdmissionPolicy $old.policy.metadata.name) | is-not-empty)
	done $w
}

def test_a_new_rule_that_admits_what_the_old_one_denies_is_caught_after_the_swap [part: record] {
	print "test a probe the old guard denies in the overlap, that the new rule would admit, fails once only the new generation answers: the old bindings are put back, no policy or right goes..."
	let old = (guards-of (staged-part $part "rule one"))
	let new = (guards-of (staged-part $part "rule two"))
	let w = (world ((staged-part $part "rule two") | upsert probes (probes | first 1)))
	seed-old-set $w $old
	# denied by the old policy while both are bound, admitted once only the new one is
	verdicts [denied admitted] --policy $old.policy.metadata.name | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "a new rule that admits what it must deny passed"
	assert ($r.stderr | str contains "put back") $r.stderr
	assert ((held $w ValidatingAdmissionPolicyBinding $old.binding.metadata.name) | is-not-empty) "the old binding was not put back"
	assert ((held $w ValidatingAdmissionPolicy $old.policy.metadata.name) | is-not-empty) "the old policy was retired"
	assert equal (held $w ValidatingAdmissionPolicyBinding $new.binding.metadata.name) null "the new binding stayed"
	assert equal (held $w Namespace studio-system) null "a right was written"
	assert equal (calls $w | where {|c| $c.write and ($c.args | any {|a| $a | str contains "validatingadmissionpolicies/" }) } | length) 0 "an old policy was deleted"
	done $w
}

def test_the_old_generations_denial_does_not_meet_the_strict_probe [part: record] {
	print "test an old hashed policy that still refuses after the swap (a lagging watch) does not meet the strict probe: the release fails and the old bindings are put back..."
	let old = (guards-of (staged-part $part "rule one"))
	let new = (guards-of (staged-part $part "rule two"))
	let w = (world ((staged-part $part "rule two") | upsert probes (probes | first 1)))
	seed-old-set $w $old
	verdicts [denied] --policy $old.policy.metadata.name | to json | save -f ($w.state | path join probes.json)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "the old generation's denial passed the strict probe"
	assert ((held $w ValidatingAdmissionPolicyBinding $old.binding.metadata.name) | is-not-empty) "the old binding was not put back"
	assert equal (held $w ValidatingAdmissionPolicyBinding $new.binding.metadata.name) null "the new binding stayed"
	assert equal (held $w Namespace studio-system) null "a right was written"
	done $w
}

def test_a_failed_put_back_keeps_the_new_bindings [part: record] {
	print "test when an old binding cannot be put back, the new bindings are kept, so the guards that still enforce are not removed too..."
	let old = (guards-of (staged-part $part "rule one"))
	let new = (guards-of (staged-part $part "rule two"))
	let w = (world ((staged-part $part "rule two") | upsert probes (probes | first 1)))
	seed-old-set $w $old
	verdicts [denied admitted] --policy $old.policy.metadata.name | to json | save -f ($w.state | path join probes.json)
	"ValidatingAdmissionPolicyBinding" | save -f ($w.state | path join apply_fail_after_delete)
	let r = (release-part $w --deadline 300ms --poll 20ms)
	assert ($r.exit_code != 0) "the release passed"
	assert ($r.stderr | str contains "the new bindings were kept") $r.stderr
	assert ((held $w ValidatingAdmissionPolicyBinding $new.binding.metadata.name) | is-not-empty) "the new binding was taken back with the old gone"
	done $w
}
