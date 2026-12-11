#!/usr/bin/env nu
# The node's Dapr control plane (README.md, "The node host"), sized from a node's #Host dapr values:
#
#   nu node/host/dapr.nu render <host.json>                       # the objects, as a kubectl List
#   nu node/host/dapr.nu apply <host.json> [--check] [--only <component>] [--placement-to-zero] --node user@host
#
# <host.json> is the node's #Host exported (`cue export -e host --out json`). The objects are the vendored chart of #Dapr.version
# (dapr/<version>.cue, written by dapr-vendor.nu) with #Dapr's replicas and placement's peers (dapr/dapr.cue). The control plane
# was installed by `helm template | kubectl apply --server-side`, so every object's fields belong to the field manager `kubectl`:
# every write and the check use it (`--server-side --field-manager=kubectl`), which takes the objects over with no conflict, and
# what the chart's objects do not send stays with its writers (sentry's trust bundle, the injector's caBundle). Nothing here runs
# `kubectl scale`: it would move `.spec.replicas` to an Update manager, and the next server-side apply would conflict on it.
#
# Before anything else, and with --check too, it reads (never prints) the trust bundle and refuses when the `dapr-trust-bundle`
# Secret is missing or lacks a non-empty ca.crt, issuer.crt or issuer.key (sentry would mint a new CA), and refuses when a workload's
# live `app.kubernetes.io/version` is not #Dapr.version (this sizes the version the node runs; it does not upgrade one).
# --check is `kubectl diff --server-side` and a server dry run of each delete: nothing is written, and it exits 1 when anything
# differs. Without --only, apply writes the objects the components share, then each component's workload in turn, waiting for its
# rollout, then deletes the disruption budgets the chart renders only under HA, each by the uid and resourceVersion it read (a budget
# that was replaced or changed since is refused, never deleted). --only applies one component's workload alone (the README's runbook
# stages them one at a time); a component is one dapr/dapr.cue sizes, so the scheduler is not one and --only scheduler is refused.
#
# Placement keeps its raft log on the `raft-log-dapr-placement-server-<n>` claims, which name the peers it ran with: a write that
# changes the number of peers (a shrink or a grow) is refused unless placement runs 0 replicas and no raft-log claim is left, and
# --check says which. --placement-to-zero is the step that gets there: it applies placement's own StatefulSet with `replicas: 0` and
# its live peers kept (server-side, as `kubectl`, so the next apply owns the count again), waits for its pods to go, and deletes
# nothing: the operator removes the claims (README.md, the Dapr runbook).
#
# Each kubectl is an ssh login of its own (BatchMode, a connect timeout), run as root through sudo; ssh's own failure (255) stops
# the run with no retry, because a failed login gets the Mac banned by the node's CrowdSec. Never called by host.nu apply. --root puts
# the kubectl under it (for the tests). Needs `cue` on the PATH: the values are vetted against #Dapr before anything runs.

use host.nu [sh]

const here = path self | path dirname
const ns = "dapr-system"
const bundle_keys = ["ca.crt" "issuer.crt" "issuer.key"]
const raft_claim = "raft-log-dapr-placement-server-"

# The command each supported launcher runs as: fixed and absolute (a value of the host JSON is never a path).
def kubectl-of [launcher: string, root: string]: nothing -> string {
	match $launcher {
		"k3s kubectl" => $"($root)/usr/local/bin/k3s kubectl"
		"kubectl" => $"($root)/usr/local/bin/kubectl"
		_ => { error make {msg: $"dapr: kubectl ($launcher) is not a supported launcher"} }
	}
}

# One remote command; ssh's own failure stops the run.
def remote [node: string, script: string, what: string, stdin?: string]: nothing -> record {
	let r = (if $stdin == null { sh $node $script } else { sh $node $script $stdin })
	if $r.exit_code == 255 { error make {msg: $"dapr: ssh failed, stopping \(($what)\): ($r.stderr | str trim)"} }
	$r
}

def remote-must [node: string, script: string, what: string, stdin?: string]: nothing -> string {
	let r = (if $stdin == null { remote $node $script $what } else { remote $node $script $what $stdin })
	if $r.exit_code != 0 { error make {msg: $"dapr: ($what) failed: ($r.stderr | str trim)"} }
	$r.stdout
}

# The values must be what #Dapr allows: they size the only node's control plane.
export def vet-dapr [d: record] {
	let r = (try { $d | to json | do { ^cue vet -c ($here | path join schema host.cue) json: - -d '#Dapr' } | complete } catch {
		error make {msg: "dapr: cue is required (it vets the values against #Dapr) and could not be run"}
	})
	if $r.exit_code != 0 { error make {msg: $"dapr: the host's dapr values are not what #Dapr allows: ($r.stderr | str trim)"} }
}

# The rendering (dapr/dapr.cue's `out`) of vetted values.
export def render-dapr [d: record]: nothing -> record {
	vet-dapr $d
	let files = (glob ($here | path join dapr "*.cue") | sort)
	let r = ({values: $d} | to json | do { ^cue export ...$files json: - -e out --out json } | complete)
	if $r.exit_code != 0 { error make {msg: $"dapr: rendering the chart failed: ($r.stderr | str trim)"} }
	$r.stdout | from json
}

def as-list [objects: list]: nothing -> string { {apiVersion: "v1", kind: "List", items: $objects} | to json }

def host-dapr [host: path]: nothing -> record {
	let d = (open $host | get -o dapr)
	if $d == null { error make {msg: "dapr: the host holds no dapr values"} }
	$d
}

def key-of [o: record]: nothing -> string { $"($o.kind)/($o.metadata.name)" }
def resource-of [key: string]: nothing -> string { $"($key | split row '/' | first | str lowercase)/($key | split row '/' | last)" }

# A placement StatefulSet's peers: the members its first container's `--initial-cluster` names.
def peers-of [o: record]: nothing -> list<string> {
	let args = ($o.spec?.template?.spec?.containers?.0?.args? | default [])
	let at = ($args | enumerate | where item == "--initial-cluster" | get -o 0.index)
	if $at == null or ($at + 1) >= ($args | length) { error make {msg: $"dapr: (key-of $o) names no --initial-cluster"} }
	$args | get ($at + 1) | split row ","
}

# A placement StatefulSet with its peers replaced by `peers`.
def with-peers [o: record, peers: list<string>]: nothing -> record {
	let args = $o.spec.template.spec.containers.0.args
	let at = ($args | enumerate | where item == "--initial-cluster" | get 0.index)
	$o | update spec.template.spec.containers.0.args ($args | update ($at + 1) ($peers | str join ","))
}

# The reads before any write: the trust bundle's keys (never its values), the workloads' versions, placement's size and peers and its
# raft-log claims, and the budgets to retire. Refusals are errors.
def preflight [node: string, k: string, out: record]: nothing -> record {
	let tmpl = '{{range $k, $v := .data}}{{if $v}}{{$k}}{{"\n"}}{{end}}{{end}}'
	let b = (remote $node $"($k) get secret dapr-trust-bundle -n ($ns) --request-timeout=10s -o 'go-template=($tmpl)'" "reading the trust bundle's keys")
	if $b.exit_code != 0 { error make {msg: $"dapr: refusing: the dapr-trust-bundle Secret cannot be read \(sentry would mint a new CA\): ($b.stderr | str trim)"} }
	let have = ($b.stdout | lines | where {|l| $l != ""})
	let missing = ($bundle_keys | where {|x| $x not-in $have })
	if ($missing | is-not-empty) { error make {msg: $"dapr: refusing: the dapr-trust-bundle Secret lacks ($missing | str join ', ') \(sentry would mint a new CA\)"} }
	let names = ($out.workloads | each {|w| resource-of $w } | str join " ")
	let live = (remote-must $node $"($k) get ($names) -n ($ns) --request-timeout=10s -o json" "reading the control plane's workloads" | from json | get items)
	for w in $out.workloads {
		let o = ($live | where {|x| (key-of $x) == $w } | get -o 0)
		if $o == null { error make {msg: $"dapr: refusing: ($w) is not on the node \(this sizes an installed control plane, it installs none\)"} }
		let v = ($o.metadata.labels? | default {} | get -o "app.kubernetes.io/version")
		if $v != $out.version { error make {msg: $"dapr: refusing: ($w) runs ($v | default 'no version'), not ($out.version): this sizes the version the node runs, it upgrades none"} }
	}
	let placement = ($live | where {|x| (key-of $x) == $out.placement.workload } | first)
	let claims = (remote-must $node $"($k) get persistentvolumeclaims -n ($ns) --ignore-not-found --request-timeout=10s -o json" "reading placement's raft-log claims"
		| if ($in | str trim | is-empty) { [] } else { from json | get items | get metadata.name | where {|n| $n starts-with $raft_claim } })
	let budgets = if ($out.retire | is-empty) { [] } else {
		remote-must $node $"($k) get poddisruptionbudgets ($out.retire | str join ' ') -n ($ns) --ignore-not-found --request-timeout=10s -o json" "reading the disruption budgets" | if ($in | str trim | is-empty) { [] } else { from json | get items }
	}
	{placement: $placement, replicas: ($placement.spec.replicas? | default 1), peers: (peers-of $placement), claims: $claims, budgets: $budgets}
}

# Whether a write may change placement's peers: only with no member running and no raft log left. Said, with what is in the way.
def peers-gate [pre: record, want: int]: nothing -> record {
	let live = ($pre.peers | length)
	if $live == $want { return {changes: false, ok: true, said: ""} }
	let blocked = (if $pre.replicas != 0 { [$"it runs ($pre.replicas) replicas"] } else { [] }) ++ (if ($pre.claims | is-empty) { [] } else { [$"its raft-log claims are left: ($pre.claims | str join ', ')"] })
	if ($blocked | is-empty) { return {changes: true, ok: true, said: $"placement's peers change from ($live) to ($want): it runs 0 replicas and no raft-log claim is left, so the apply may"} }
	{changes: true, ok: false, said: $"placement's peers change from ($live) to ($want), and ($blocked | str join ' and '): run `apply --placement-to-zero`, remove the raft-log claims, then apply \(README.md, the Dapr runbook\)"}
}

# What a delete with preconditions is sent as: the uid and resourceVersion that were read (as node/engine/cluster.nu's).
def delete-options [live: record, check: bool]: nothing -> string {
	{apiVersion: "v1", kind: "DeleteOptions", preconditions: {uid: $live.metadata.uid, resourceVersion: $live.metadata.resourceVersion}}
	| if $check { merge {dryRun: ["All"]} } else { $in }
	| to json
}

# Sizes the control plane, or with --check only says. Returns {code: 0 | 1}: 1 when --check finds a difference.
export def apply-dapr [d: record, --check, --only: string = "", --placement-to-zero, --node: string = "", --root: string = "", --rollout: duration = 300sec]: nothing -> record {
	let out = (render-dapr $d)
	let components = ($out.only | columns)
	if $only != "" and $only not-in $components {
		error make {msg: $"dapr: --only takes ($components | str join ', '), not ($only): the scheduler runs at 3 whatever HA says and is not sized here"}
	}
	if $placement_to_zero and $only != "" { error make {msg: "dapr: --placement-to-zero is a step of its own: give it no --only"} }
	let k = (kubectl-of $d.kubectl $root)
	let pre = (preflight $node $k $out)
	let timeout = $"--timeout=($rollout / 1sec | into int)s"
	let apply = {|objs, what| remote-must $node $"($k) apply --server-side --field-manager=kubectl --request-timeout=60s -f -" $"applying ($what)" (as-list $objs) | print }
	let diff = {|objs|
		let r = (remote $node $"($k) diff --server-side --field-manager=kubectl --request-timeout=30s -f -" "kubectl diff" (as-list $objs))
		# kubectl diff: 0 is no difference, 1 a difference, anything else an error (a field another manager owns among them).
		if $r.exit_code > 1 { error make {msg: $"dapr: kubectl diff failed: ($r.stderr | str trim)"} }
		if $r.exit_code == 1 { print $r.stdout }
		$r.exit_code == 0
	}

	if $placement_to_zero {
		# Placement's own object, at 0, with the peers it runs: only the count changes, and it stays the field manager kubectl's.
		let zero = (with-peers ($out.only.placement | first) $pre.peers | update spec.replicas 0)
		if $check {
			let same = (do $diff [$zero])
			print (if $same { "placement runs 0 replicas, applied as kubectl" } else { "placement would go to 0 replicas" })
			return {code: (if $same { 0 } else { 1 })}
		}
		do $apply [$zero] "placement at 0 replicas"
		remote-must $node $"($k) wait --for=delete pod -l app=dapr-placement-server -n ($ns) ($timeout)" "waiting for placement's pods to go" | print
		print $"placement runs 0 replicas; its raft-log claims are left for the operator: (if ($pre.claims | is-empty) { 'none' } else { $pre.claims | str join ', ' })"
		return {code: 0}
	}

	let gate = if $only in ["" "placement"] { peers-gate $pre $out.placement.replicas } else { {changes: false, ok: true, said: ""} }
	let objects = if $only == "" { $out.objects } else { $out.only | get $only }
	if $check {
		let same = (do $diff $objects)
		let budgets = if $only == "" { $pre.budgets } else { [] }
		for b in $budgets {
			remote-must $node $"($k) delete --raw /apis/policy/v1/namespaces/($ns)/poddisruptionbudgets/($b.metadata.name) -f -" $"a server dry run of retiring ($b.metadata.name)" (delete-options $b true) | ignore
			print $"would retire PodDisruptionBudget/($b.metadata.name)"
		}
		if $gate.changes { print (if $gate.ok { $gate.said } else { $"an apply would refuse: ($gate.said)" }) }
		let clean = $same and ($budgets | is-empty) and not $gate.changes
		print (if $clean { "the control plane is as #Dapr says" } else { "the control plane differs from #Dapr" })
		return {code: (if $clean { 0 } else { 1 })}
	}
	if not $gate.ok { error make {msg: $"dapr: refusing: ($gate.said)"} }
	let wait = {|o| remote-must $node $"($k) rollout status ($o.kind | str lowercase)/($o.metadata.name) -n ($ns) ($timeout)" $"waiting for (key-of $o)" | print }
	if $only != "" {
		do $apply $objects $only
		do $wait ($objects | first)
		return {code: 0}
	}
	let workloads = ($components | each {|c| $out.only | get $c | first })
	let keys = ($workloads | each {|o| key-of $o })
	do $apply ($out.objects | where {|o| (key-of $o) not-in $keys }) "the shared objects"
	for o in $workloads {
		do $apply [$o] (key-of $o)
		do $wait $o
	}
	for b in $pre.budgets {
		remote-must $node $"($k) delete --raw /apis/policy/v1/namespaces/($ns)/poddisruptionbudgets/($b.metadata.name) -f -" $"retiring ($b.metadata.name)" (delete-options $b false) | ignore
		print $"retired PodDisruptionBudget/($b.metadata.name)"
	}
	{code: 0}
}

def "main render" [host: path] {
	print (as-list (render-dapr (host-dapr $host)).objects)
}

def "main apply" [host: path, --check, --only: string = "", --placement-to-zero, --node: string = "", --root: string = ""] {
	let r = (apply-dapr (host-dapr $host) --check=$check --only $only --placement-to-zero=$placement_to_zero --node $node --root $root)
	exit $r.code
}

def main [] {
	print "usage: dapr.nu render <host.json> | dapr.nu apply <host.json> [--check] [--only operator|sentry|injector|placement] [--placement-to-zero] --node user@host"
	exit 2
}
