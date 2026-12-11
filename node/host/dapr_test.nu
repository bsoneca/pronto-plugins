#!/usr/bin/env nu
# Run with: nu node/host/dapr_test.nu
#
# dapr.nu against a fake node: ssh runs the remote command here, with sudo and the node's kubectl (k3s under --root) stood in. The
# stand-in kubectl answers the trust bundle's keys, the five workloads and the four HA budgets, and logs every diff, apply, rollout
# and delete with what it was sent. Nothing here touches a node.

use std/assert
use dapr.nu [apply-dapr render-dapr]
use dapr-vendor.nu [vendor-objects]

def main [] {
	print "Running node Dapr tests...\n"
	test_the_defaults_render_one_replica_and_the_scheduler_at_three
	test_check_writes_nothing_and_exits_1_on_a_difference
	test_check_exits_0_when_nothing_differs
	test_apply_is_server_side_as_kubectl_in_order_then_retires_the_budgets
	test_only_applies_one_workload_and_retires_nothing
	test_only_scheduler_is_refused_before_any_login
	test_a_missing_or_incomplete_trust_bundle_refuses
	test_another_live_version_refuses
	test_a_shrink_of_a_running_placement_refuses
	test_an_ssh_failure_stops_the_run_with_no_retry
	test_values_are_vetted_before_anything_runs
	test_the_vendoring_leaves_out_the_trust_bundle_the_caBundle_and_refuses_crds
	print "\nAll node Dapr tests passed."
}

def values [--ha]: nothing -> record {
	let n = if $ha { 3 } else { 1 }
	{version: "1.16.21", ha: $ha, kubectl: "k3s kubectl", replicas: {operator: $n, sentry: $n, injector: $n, placement: $n}, scheduler: 3}
}

# Runs apply-dapr on a fake node. mode: what the stand-in does differently (same, nobundle, partial, oldversion, nobudgets, ssh255diff,
# ssh255bundle); placement: the live placement's replicas.
def scenario [mode: string, d: record, --check, --only: string = "", --placement: int = 0]: nothing -> record {
	let dir = (mktemp -d --tmpdir node-dapr-XXXXXX)
	let root = ($dir | path join root)
	mkdir ($dir | path join bin) ($dir | path join nodebin) ($root | path join usr local bin)
	let shim = {|path, body| $"#!/usr/bin/env bash\n($body)\n" | save --raw $path; chmod 755 $path }
	do $shim ($dir | path join bin ssh) 'd=$(dirname "$0")/..; echo x >>"$d/ssh.count"; while [ "$1" = -o ]; do shift 2; done; shift; export PATH="$d/nodebin:$PATH"; case "$MODE:$1" in ssh255diff:*" diff "*|ssh255bundle:*dapr-trust-bundle*) echo "ssh: connect timed out" >&2; exit 255;; esac; exec bash -c "$1"'
	do $shim ($dir | path join nodebin sudo) 'exec "$@"'
	let workloads = ([[kind name]; [Deployment dapr-operator] [Deployment dapr-sentry] [Deployment dapr-sidecar-injector] [StatefulSet dapr-placement-server] [StatefulSet dapr-scheduler-server]]
		| each {|w| {kind: $w.kind, metadata: {name: $w.name, labels: {"app.kubernetes.io/version": (if $mode == "oldversion" and $w.name == "dapr-sentry" { "1.16.20" } else { "1.16.21" })}}, spec: {replicas: (if $w.name == "dapr-placement-server" { $placement } else { 3 })}} })
	{items: $workloads} | to json | save --raw ($dir | path join workloads.json)
	let budgets = if $mode == "nobudgets" { [] } else {
		["dapr-operator-disruption-budget" "dapr-sentry-budget" "dapr-sidecar-injector-disruption-budget" "dapr-placement-server-disruption-budget"]
		| enumerate | each {|b| {kind: PodDisruptionBudget, metadata: {name: $b.item, uid: $"uid-($b.index)", resourceVersion: $"($b.index)00"}} }
	}
	{items: $budgets} | to json | save --raw ($dir | path join budgets.json)
	# The stand-in k3s: `k3s kubectl <args>`, each call logged as one line, and what it was sent (diff, apply, delete) after it.
	do $shim ($root | path join usr local bin k3s) 'd=$(dirname "$0")/../../../..; shift; echo "kubectl $*" >>"$d/kubectl.log"
case "$*" in
  "get secret dapr-trust-bundle"*) case "$MODE" in nobundle) echo "Error from server (NotFound): secrets \"dapr-trust-bundle\" not found" >&2; exit 1;; partial) printf "ca.crt\nissuer.crt\n";; *) printf "ca.crt\nissuer.crt\nissuer.key\n";; esac;;
  "get deployment/"*) cat "$d/workloads.json";;
  "get poddisruptionbudgets"*) cat "$d/budgets.json";;
  "diff "*) cat >"$d/diff.in"; [ "$MODE" = same ] && exit 0; echo "-  replicas: 3"; echo "+  replicas: 1"; exit 1;;
  "apply "*) { echo "--- apply"; cat; echo; } >>"$d/sent.log"; echo "applied";;
  "rollout status"*) echo "rolled out";;
  "delete --raw"*) { echo "--- delete"; cat; echo; } >>"$d/sent.log";;
  *) echo "unexpected kubectl $*" >&2; exit 2;;
esac'
	let r = (with-env {PATH: $"($dir | path join bin):($env.PATH | str join ':')", MODE: $mode} {
		try { apply-dapr $d --check=$check --only $only --node fake --root $root --rollout 5sec } catch {|e| {code: 99, msg: $e.msg} }
	})
	let read = {|f| let p = ($dir | path join $f); if ($p | path exists) { open --raw $p } else { "" } }
	let out = {
		code: $r.code
		msg: ($r | get -o msg | default "")
		kubectl: (do $read kubectl.log | lines)
		sent: (do $read sent.log)
		diff: (do $read diff.in)
		ssh_calls: (do $read ssh.count | lines | length)
	}
	rm -rf $dir
	$out
}

def test_the_defaults_render_one_replica_and_the_scheduler_at_three [] {
	print "test the defaults render one replica of each sized component, the scheduler at 3, no HA budget, and HA renders 3 and the budgets..."
	let r = (render-dapr (values))
	let size = {|o| $r.objects | where {|x| $"($x.kind)/($x.metadata.name)" == $o } | first | get spec.replicas }
	assert equal (do $size "Deployment/dapr-operator") 1
	assert equal (do $size "Deployment/dapr-sentry") 1
	assert equal (do $size "Deployment/dapr-sidecar-injector") 1
	assert equal (do $size "StatefulSet/dapr-placement-server") 1
	assert equal (do $size "StatefulSet/dapr-scheduler-server") 3
	assert equal ($r.objects | where kind == PodDisruptionBudget | get metadata.name) ["dapr-scheduler-server-disruption-budget"]
	assert equal ($r.objects | where kind in [Secret CustomResourceDefinition Namespace] | length) 0
	assert equal ($r.retire | length) 4
	let h = (render-dapr (values --ha))
	assert equal ($h.objects | where kind == PodDisruptionBudget | length) 5
	assert equal $h.retire []
}

def test_check_writes_nothing_and_exits_1_on_a_difference [] {
	print "test --check is a server-side diff as kubectl and a dry run of each delete: nothing applied, rolled or deleted, exit 1..."
	let r = (scenario diff (values) --check)
	assert equal $r.code 1 $r.msg
	assert ($r.kubectl | any {|l| $l =~ ' diff --server-side --field-manager=kubectl ' }) "a server-side diff as kubectl"
	assert (not ($r.kubectl | any {|l| $l =~ ' apply ' or $l =~ 'rollout' })) "no apply, no rollout"
	let deletes = ($r.sent | split row "--- delete" | skip 1 | each {|t| $t | str trim | from json })
	assert equal ($deletes | length) 4
	assert ($deletes | all {|x| $x.dryRun == ["All"] and $x.preconditions.uid starts-with "uid-" }) "every delete is a dry run with its uid"
	let sent = ($r.diff | from json | get items)
	assert equal ($sent | where kind == Deployment | get spec.replicas) [1 1 1]
	assert equal ($sent | where kind in [Secret ConfigMap] | length) 0 "no Secret or ConfigMap is sent"
}

def test_check_exits_0_when_nothing_differs [] {
	print "test --check exits 0 when the diff is empty and no budget is left..."
	let r = (scenario same (values) --check)
	assert equal $r.code 1 "the four budgets are still there"
	let s = (scenario nobudgets (values) --check)
	assert equal $s.code 1 "the diff differs"
	let h = (scenario same (values --ha) --check --placement 3)
	assert equal $h.code 0 $h.msg
	assert (not ($h.kubectl | any {|l| $l =~ 'poddisruptionbudgets' })) "HA reads no budget to retire"
}

def test_apply_is_server_side_as_kubectl_in_order_then_retires_the_budgets [] {
	print "test apply writes server-side as kubectl: the shared objects, then operator, sentry, injector, placement, each rolled out, then the budgets by uid..."
	let r = (scenario diff (values))
	assert equal $r.code 0 $r.msg
	let writes = ($r.kubectl | where {|l| $l =~ ' apply ' or $l =~ 'rollout status' or $l =~ 'delete --raw' })
	assert ($writes | where {|l| $l =~ ' apply ' } | all {|l| $l =~ 'apply --server-side --field-manager=kubectl ' }) "every apply is server-side as kubectl"
	let order = ($writes | each {|l| if $l =~ ' apply ' { "apply" } else if $l =~ 'rollout' { $l | parse --regex 'rollout status (?<w>\S+)' | get 0.w } else { $l | parse --regex 'poddisruptionbudgets/(?<b>\S+)' | get 0.b } })
	assert equal $order [apply apply deployment/dapr-operator apply deployment/dapr-sentry apply deployment/dapr-sidecar-injector apply statefulset/dapr-placement-server dapr-operator-disruption-budget dapr-sentry-budget dapr-sidecar-injector-disruption-budget dapr-placement-server-disruption-budget]
	let applies = ($r.sent | split row "--- apply" | skip 1 | each {|t| $t | split row "--- delete" | first | str trim | from json })
	assert equal ($applies | get 1.items.0.metadata.name) "dapr-operator"
	assert equal ($applies | get 1.items.0.spec.replicas) 1
	assert (not ($applies.0.items | any {|o| $o.kind in [Deployment] or ($o.kind == StatefulSet and $o.metadata.name == "dapr-placement-server") })) "the shared objects hold no sized workload"
	let deletes = ($r.sent | split row "--- delete" | skip 1 | each {|t| $t | str trim | from json })
	assert ($deletes | all {|x| ($x.dryRun? == null) and $x.preconditions.resourceVersion != null }) "real deletes, each with its preconditions"
}

def test_only_applies_one_workload_and_retires_nothing [] {
	print "test --only operator applies the operator's Deployment alone, waits for it, and retires no budget..."
	let r = (scenario diff (values) --only operator --placement 3)
	assert equal $r.code 0 $r.msg
	let applies = ($r.sent | split row "--- apply" | skip 1 | each {|t| $t | str trim | from json })
	assert equal ($applies | length) 1
	assert equal ($applies.0.items | each {|o| $"($o.kind)/($o.metadata.name)" }) ["Deployment/dapr-operator"]
	assert (not ($r.sent | str contains "--- delete")) "no delete"
	assert ($r.kubectl | any {|l| $l =~ 'rollout status deployment/dapr-operator' })
	let c = (scenario diff (values) --only sentry --check --placement 3)
	assert equal $c.code 1
	assert equal ($c.diff | from json | get items | each {|o| $o.metadata.name }) ["dapr-sentry"]
	assert (not ($c.kubectl | any {|l| $l =~ 'delete' })) "--only checks no budget"
}

def test_only_scheduler_is_refused_before_any_login [] {
	print "test --only scheduler (or anything unknown) is refused before any ssh..."
	for o in [scheduler foo] {
		let r = (scenario diff (values) --only $o)
		assert equal $r.code 99
		assert str contains $r.msg "--only takes"
		assert equal $r.ssh_calls 0
	}
}

def test_a_missing_or_incomplete_trust_bundle_refuses [] {
	print "test a missing trust bundle, or one without issuer.key, refuses before any diff or write, with --check too..."
	for m in [nobundle partial] {
		for check in [true false] {
			let r = (scenario $m (values) --check=$check)
			assert equal $r.code 99 $"($m) ($check)"
			assert str contains $r.msg "dapr-trust-bundle"
			assert (not ($r.kubectl | any {|l| $l =~ ' diff | apply |delete' })) "nothing diffed or written"
		}
	}
	let p = (scenario partial (values) --check)
	assert str contains $p.msg "issuer.key"
}

def test_another_live_version_refuses [] {
	print "test a workload on another version refuses: this sizes, it upgrades nothing..."
	let r = (scenario oldversion (values) --check)
	assert equal $r.code 99
	assert str contains $r.msg "Deployment/dapr-sentry runs 1.16.20, not 1.16.21"
	assert (not ($r.kubectl | any {|l| $l =~ ' diff | apply ' }))
}

def test_a_shrink_of_a_running_placement_refuses [] {
	print "test placement running 3 is not shrunk by apply (its raft log names three peers); at 0 it is, and --check says so..."
	let r = (scenario diff (values) --placement 3)
	assert equal $r.code 99
	assert str contains $r.msg "scale it to 0"
	assert equal $r.sent ""
	let o = (scenario diff (values) --only placement --placement 3)
	assert equal $o.code 99
	let z = (scenario diff (values) --only placement --placement 0)
	assert equal $z.code 0 $z.msg
	let c = (scenario diff (values) --check --placement 3)
	assert equal $c.code 1
}

def test_an_ssh_failure_stops_the_run_with_no_retry [] {
	print "test ssh's own failure (255) stops the run at once, with no further login..."
	let r = (scenario ssh255diff (values) --check)
	assert equal $r.code 99
	assert str contains $r.msg "ssh failed"
	assert equal $r.ssh_calls 4 "bundle, workloads, budgets, the failed diff: nothing after"
	let b = (scenario ssh255bundle (values))
	assert equal $b.code 99
	assert str contains $b.msg "ssh failed"
	assert equal $b.ssh_calls 1
}

def test_values_are_vetted_before_anything_runs [] {
	print "test values #Dapr refuses never reach the node: a scheduler other than 3, an even placement, HA with one replica, another version..."
	for bad in [
		((values) | update scheduler 1)
		((values) | update replicas.placement 2)
		((values --ha) | update replicas.operator 1)
		((values) | update version "1.17.0")
		((values) | update kubectl "/tmp/kubectl")
	] {
		let r = (scenario diff $bad --check)
		assert equal $r.code 99
		assert str contains $r.msg "not what #Dapr allows"
		assert equal $r.ssh_calls 0
	}
}

def test_the_vendoring_leaves_out_the_trust_bundle_the_caBundle_and_refuses_crds [] {
	print "test dapr-vendor.nu drops the trust bundle, the default namespace's secret reader and the webhook's caBundle, and refuses a CRD or a Secret left..."
	let doc = {|o| $o | to yaml }
	let base = [
		{apiVersion: v1, kind: Secret, metadata: {name: dapr-trust-bundle, namespace: dapr-system}}
		{apiVersion: v1, kind: ConfigMap, metadata: {name: dapr-trust-bundle, namespace: dapr-system}}
		{apiVersion: "rbac.authorization.k8s.io/v1", kind: Role, metadata: {name: secret-reader, namespace: default}}
		{apiVersion: "rbac.authorization.k8s.io/v1", kind: RoleBinding, metadata: {name: dapr-secret-reader, namespace: default}}
		{apiVersion: v1, kind: ServiceAccount, metadata: {name: dapr-operator, namespace: dapr-system}}
		{apiVersion: "admissionregistration.k8s.io/v1", kind: MutatingWebhookConfiguration, metadata: {name: dapr-sidecar-injector}, webhooks: [{name: a, clientConfig: {caBundle: "Zm9v", service: {name: dapr-sidecar-injector}}}]}
	]
	let rendered = ($base | each {|o| do $doc $o } | str join "---\n")
	let kept = (vendor-objects $rendered)
	assert equal ($kept | each {|o| $"($o.kind)/($o.metadata.name)" }) ["ServiceAccount/dapr-operator" "MutatingWebhookConfiguration/dapr-sidecar-injector"]
	assert equal ($kept.1.webhooks.0.clientConfig) {service: {name: dapr-sidecar-injector}}
	let crd = (try { vendor-objects ($rendered + "---\n" + (do $doc {apiVersion: "apiextensions.k8s.io/v1", kind: CustomResourceDefinition, metadata: {name: components.dapr.io}})); "none" } catch {|e| $e.msg })
	assert str contains $crd "--include-crds"
	let secret = (try { vendor-objects ($rendered + "---\n" + (do $doc {apiVersion: v1, kind: Secret, metadata: {name: other, namespace: dapr-system}})); "none" } catch {|e| $e.msg })
	assert str contains $secret "a Secret is left"
}
