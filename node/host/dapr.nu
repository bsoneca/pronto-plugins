#!/usr/bin/env nu
# The node's Dapr control plane (README.md, "The node host"), sized from a node's #Host dapr values:
#
#   nu node/host/dapr.nu render <host.json>                       # the objects, as a kubectl List
#   nu node/host/dapr.nu apply <host.json> [--check] [--only operator|sentry|injector|placement] --node user@host
#
# <host.json> is the node's #Host exported (`cue export -e host --out json`). The objects are the vendored chart of #Dapr.version
# (dapr/<version>.cue, written by dapr-vendor.nu) with #Dapr's replicas and placement's peers (dapr/dapr.cue). The control plane
# was installed by `helm template | kubectl apply --server-side`, so every object's fields belong to the field manager `kubectl`:
# both the apply and the check use it (`--server-side --field-manager=kubectl`), which takes the objects over with no conflict, and
# what the chart's objects do not send stays with its writers (sentry's trust bundle, the injector's caBundle).
#
# Before anything else, and with --check too, it reads (never prints) the trust bundle and refuses when the `dapr-trust-bundle`
# Secret is missing or lacks a non-empty ca.crt, issuer.crt or issuer.key (sentry would mint a new CA), and refuses when a workload's
# live `app.kubernetes.io/version` is not #Dapr.version (this sizes the version the node runs; it does not upgrade one).
# --check is `kubectl diff --server-side` and a server dry run of each delete: nothing is written, and it exits 1 when anything
# differs. Without --only, apply writes the objects the components share, then each component's workload in turn, waiting for its
# rollout, then deletes the disruption budgets the chart renders only under HA, each by the uid and resourceVersion it read (a budget
# that was replaced or changed since is refused, never deleted). --only applies one component's workload alone (the README's runbook
# stages them one at a time); the scheduler is not one: the chart runs it at 3 whatever HA says, and --only scheduler is refused.
# Placement keeps its raft log on volumes whose peers are the old ones: a shrink of a running placement is refused until it is
# scaled to 0 and its raft-log claims are removed (the runbook's step).
#
# Each kubectl is an ssh login of its own (BatchMode, a connect timeout), run as root through sudo; ssh's own failure (255) stops
# the run with no retry, because a failed login gets the Mac banned by the node's CrowdSec. Never called by host.nu apply. --root puts
# the kubectl under it (for the tests). Needs `cue` on the PATH: the values are vetted against #Dapr before anything runs.

use host.nu [sh]

const here = path self | path dirname
const ns = "dapr-system"
const sized = ["operator" "sentry" "injector" "placement"]
const bundle_keys = ["ca.crt" "issuer.crt" "issuer.key"]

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

def name-of [key: string]: nothing -> string { $key | split row "/" | last }
def resource-of [key: string]: nothing -> string { $"($key | split row '/' | first | str lowercase)/(name-of $key)" }

# The reads before any write: the trust bundle's keys (never its values), the workloads' versions and placement's size, and the
# budgets to retire. Refusals are errors.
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
		let o = ($live | where {|x| $"($x.kind)/($x.metadata.name)" == $w } | get -o 0)
		if $o == null { error make {msg: $"dapr: refusing: ($w) is not on the node \(this sizes an installed control plane, it installs none\)"} }
		let v = ($o.metadata.labels? | default {} | get -o "app.kubernetes.io/version")
		if $v != $out.version { error make {msg: $"dapr: refusing: ($w) runs ($v | default 'no version'), not ($out.version): this sizes the version the node runs, it upgrades none"} }
	}
	let placement = ($live | where {|x| $"($x.kind)/($x.metadata.name)" == $out.placement.workload } | first)
	let budgets = if ($out.retire | is-empty) { [] } else {
		remote-must $node $"($k) get poddisruptionbudgets ($out.retire | str join ' ') -n ($ns) --ignore-not-found --request-timeout=10s -o json" "reading the disruption budgets" | if ($in | str trim | is-empty) { [] } else { from json | get items }
	}
	{placementReplicas: ($placement.spec.replicas? | default 1), budgets: $budgets}
}

# What a delete with preconditions is sent as: the uid and resourceVersion that were read (as node/engine/cluster.nu's).
def delete-options [live: record, check: bool]: nothing -> string {
	{apiVersion: "v1", kind: "DeleteOptions", preconditions: {uid: $live.metadata.uid, resourceVersion: $live.metadata.resourceVersion}}
	| if $check { merge {dryRun: ["All"]} } else { $in }
	| to json
}

# Sizes the control plane, or with --check only says. Returns {code: 0 | 1}: 1 when --check finds a difference or a refusal.
export def apply-dapr [d: record, --check, --only: string = "", --node: string = "", --root: string = "", --rollout: duration = 300sec]: nothing -> record {
	if $only != "" and $only not-in $sized {
		error make {msg: $"dapr: --only takes ($sized | str join ', '), not ($only): the scheduler runs at 3 whatever HA says and is not sized here"}
	}
	let out = (render-dapr $d)
	let k = (kubectl-of $d.kubectl $root)
	let pre = (preflight $node $k $out)
	let shrinks = ($only in ["" "placement"]) and $out.placement.replicas < $pre.placementReplicas
	let objects = if $only == "" { $out.objects } else { $out.only | get $only }
	if $check {
		let r = (remote $node $"($k) diff --server-side --field-manager=kubectl --request-timeout=30s -f -" "kubectl diff" (as-list $objects))
		# kubectl diff: 0 is no difference, 1 a difference, anything else an error.
		if $r.exit_code > 1 { error make {msg: $"dapr: kubectl diff failed: ($r.stderr | str trim)"} }
		if $r.exit_code == 1 { print $r.stdout }
		let budgets = if $only == "" { $pre.budgets } else { [] }
		for b in $budgets {
			remote-must $node $"($k) delete --raw /apis/policy/v1/namespaces/($ns)/poddisruptionbudgets/($b.metadata.name) -f -" $"a server dry run of retiring ($b.metadata.name)" (delete-options $b true) | ignore
			print $"would retire PodDisruptionBudget/($b.metadata.name)"
		}
		if $shrinks {
			print $"placement shrinks from ($pre.placementReplicas) to ($out.placement.replicas): scale it to 0 and remove its raft-log claims before the apply \(README.md, the Dapr runbook\)"
		}
		let same = $r.exit_code == 0 and ($budgets | is-empty)
		print (if $same { "the control plane is as #Dapr says" } else { "the control plane differs from #Dapr" })
		return {code: (if $same { 0 } else { 1 })}
	}
	if $shrinks and $pre.placementReplicas > 0 {
		error make {msg: $"dapr: refusing: placement runs ($pre.placementReplicas) members and #Dapr says ($out.placement.replicas): its raft log on the volumes names the old peers, so scale it to 0 and remove its raft-log claims first \(README.md, the Dapr runbook\)"}
	}
	let apply = {|objs, what| remote-must $node $"($k) apply --server-side --field-manager=kubectl --request-timeout=60s -f -" $"applying ($what)" (as-list $objs) | print }
	let wait = {|o| remote-must $node $"($k) rollout status ($o.kind | str lowercase)/($o.metadata.name) -n ($ns) --timeout=($rollout / 1sec | into int)s" $"waiting for ($o.kind)/($o.metadata.name)" | print }
	if $only != "" {
		do $apply $objects $only
		do $wait ($objects | first)
		return {code: 0}
	}
	let workloads = ($sized | each {|c| $out.only | get $c | first })
	let keys = ($workloads | each {|o| $"($o.kind)/($o.metadata.name)" })
	do $apply ($out.objects | where {|o| $"($o.kind)/($o.metadata.name)" not-in $keys }) "the shared objects"
	for c in $sized {
		let o = ($out.only | get $c | first)
		do $apply [$o] $c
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

def "main apply" [host: path, --check, --only: string = "", --node: string = "", --root: string = ""] {
	let r = (apply-dapr (host-dapr $host) --check=$check --only $only --node $node --root $root)
	exit $r.code
}

def main [] {
	print "usage: dapr.nu render <host.json> | dapr.nu apply <host.json> [--check] [--only operator|sentry|injector|placement] --node user@host"
	exit 2
}
