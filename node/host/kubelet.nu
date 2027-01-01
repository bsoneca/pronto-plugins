#!/usr/bin/env nu
# The node's kubelet args (README.md, "The node host"), set from a node's #Host kubelet values:
#
#   KUBECTL='KUBECONFIG=... kubectl' nu node/host/kubelet.nu apply <host.json> [--check] [--node user@host]
#
# <host.json> is the node's #Host exported (`cue export -e host --out json`). It writes them to
# /etc/rancher/k3s/config.yaml.d/max-pods.yaml, the file max-pods already had (a second file with a plain
# kubelet-arg: would replace the list, not add to it), restarts k3s only when that changed, and checks what the
# running kubelet reports (configz). A k3s restart leaves running containers in place: its unit's KillMode is
# process, so only k3s itself is stopped. Run it with no release running. Safe to run again.
#
# Never leaves the only node with a file its kubelet did not take:
# - the file is written whole beside itself (not .yaml, so k3s does not read it), checked by its sha256, then renamed
#   over the live one: a full disk, a short write or a dropped ssh leaves the live file as it was;
# - a pending marker (holding "had" or "none": whether a previous file existed) and a backup of the previous file are
#   made before the rename and removed only once the kubelet is known good: a check passed, or the previous file is back,
#   k3s restarted and the kubelet answers. A run that finds the marker (an earlier run stopped before its check, or k3s
#   is down after a crash) is the earlier run's to finish: it waits for the kubelet and, if it does not take the file,
#   rolls back from the same backup. The marker's existence is what says so; a value other than had or none stops the
#   rollback with the marker kept;
# - the node's name is found first, from the host's addresses (find-own-node), and a list of nodes that was read and does not name
#   exactly one node, or host addresses that could not be read, refuse while this run has written and restarted nothing (an API
#   server that does not answer is an unreadable read);
# - only a configz that was read and differs restarts k3s: an unreadable one (the request failed, or answered nothing,
#   or not a kubelet config) is retried, then the run stops without restarting.
#
# It refuses, before writing, when the kubelet's config cannot be read (a wrong KUBECTL or missing rights would otherwise cost two restarts at every run: it is read first, and nothing is restarted unread), when
# another file under /etc/rancher/k3s/config.yaml{,.d}, the k3s unit (systemctl cat k3s) or its environment files holds
# kubelet-arg (it would replace or be replaced by ours), when another apply holds the node's lock, and when the node's
# disks or inodes are already past the new eviction line (a restart into eviction). The lock is a directory beside the
# file holding the node's boot id; the apply touches it on every poll and before each restart, and it is taken over when
# the node has rebooted since, or when untouched for twice the longest gap between touches. The thresholds bound the damage
# when a disk fills; what prevents it is the cleanup of docker-gc.sh. Worst case an apply restarts k3s twice: once for the
# new file and once for a rollback (an unreadable kubelet costs none).
#
# `cue` must be on the PATH: the values are vetted against #Kubelet before anything else runs.
#
# Needs ssh to the node, whose sudo asks no password, and kubectl on the node: KUBECTL, expanded there by the login
# shell (it names the kubeconfig; this module has no default for a node's own). Every call has a deadline; the ssh is
# never retried (a failed login gets the Mac banned by the node's CrowdSec). --check changes nothing and exits 1 on
# drift. --root puts every path under it (for the tests).

use host.nu [sh must]
use k3s-apply.nu

# host.nu's must, with ssh's own failure (255) kept as its own error for every remote operation: it stops the run, which
# makes no further login (not to release the lock, not to poll), because a failed login is never retried.
def kmust [r: record, what: string]: nothing -> string { k3s-apply rmust "k3s-kubelet" $r $what }

const here = path self | path dirname

const dir = "/etc/rancher/k3s"
const file = "/etc/rancher/k3s/config.yaml.d/max-pods.yaml"
# The kubelet's own and the runtime's image filesystems, whose use the thresholds are about.
const nodefs_dir = "/var/lib/kubelet"
const imagefs_dir = "/var/lib/rancher/k3s/agent/containerd"

# The run's time limits (PRONTO-2099), the only place the numbers are written (the README states what they add up to). Each wait has
# its own, started when that wait starts, so time one wait used never shortens the next: `read` is the read of the kubelet's config
# before anything is written (and before a marker's restart), and again for the read that confirms a file rewritten without a restart;
# `wait` is the wait after a restart for the kubelet to report the args (it always makes one read, and the limit is checked after
# each read, before the pause); `rollback` is the wait for the kubelet to answer after the previous file is back. A limit stops the
# next poll, never a call in flight (a restart is under `timeout 180`, a request under its own timeout).
const limits = {read: 3min, wait: 5min, rollback: 5min}

# A bad value stops the only node's kubelet, so each arg must be one of these, whole.
const allowed = [
	'^max-pods=[1-9][0-9]{2,3}$'
	'^eviction-hard=memory\.available<[1-9][0-9]{1,3}Mi,nodefs\.available<[1-9][0-9]?%,nodefs\.inodesFree<[1-9][0-9]?%,imagefs\.available<[1-9][0-9]?%,imagefs\.inodesFree<[1-9][0-9]?%$'
	'^eviction-minimum-reclaim=nodefs\.available=[1-9][0-9]?Gi,imagefs\.available=[1-9][0-9]?Gi$'
	'^image-gc-high-threshold=[1-9][0-9]?$'
	'^image-gc-low-threshold=[1-9][0-9]?$'
	'^container-log-max-size=[1-9][0-9]{0,3}(Ki|Mi)$'
	'^container-log-max-files=([2-9]|1[0-9]|20)$'
	'^seccomp-default=true$'
	# The kubelet's --kube-reserved / --system-reserved (PRONTO-3783): cpu= and/or memory=, in that order, as the kubelet reads them.
	'^kube-reserved=(cpu=[0-9]+m?(,memory=[1-9][0-9]*(Mi|Gi))?|memory=[1-9][0-9]*(Mi|Gi))$'
	'^system-reserved=(cpu=[0-9]+m?(,memory=[1-9][0-9]*(Mi|Gi))?|memory=[1-9][0-9]*(Mi|Gi))$'
]

# The API server's args this script sets, whole: the admission plugins k3s enables (NodeRestriction) and DenyServiceExternalIPs.
const allowed_apiserver = [
	'^enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs$'
]

# One of the kubelet's --kube-reserved / --system-reserved values (PRONTO-3783), or nothing when the host says none: cpu= and/or
# memory=, in the order the kubelet reads them, and never an empty arg. A reservation over four CPU in total, or in either one, is
# refused here as well as by the schema, so a hand-edited host.json never reaches the node's only kubelet.
def reservation-arg [name: string, r: any]: nothing -> string {
	if $r == null { return "" }
	let cpu = ($r | get -o cpu)
	let mem = ($r | get -o memory)
	# Each half is built apart and then joined: a $"..." written inside an `if` in a list literal is read as a closure.
	let c = (if $cpu != null { "cpu=" + $cpu } else { "" })
	let m = (if $mem != null { "memory=" + $mem } else { "" })
	let parts = ([$c, $m] | where {|p| $p != ""})
	if ($parts | is-empty) { return "" }
	$name + "=" + ($parts | str join ",")
}

# The millicores a reservation's cpu names: a whole core is 1000 of them, and an `m` is dropped (the schema reads it the same way).
def millicpu [cpu: string]: nothing -> int {
	let t = ($cpu | str trim)
	if ($t | str ends-with "m") { $t | str replace --regex "m$" "" | into int } else { ($t | into float) * 1000 | math round | into int }
}

# A reservation record with its quantities in one unit each (cpu as millicores, memory as bytes), whatever spelling they came in:
# the kubelet prints 1000m as 1 and may print a Gi as bytes, so the two sides are compared by value, never by text. A key that is
# absent stays absent. A quantity this script cannot read is an error the caller turns into an unreadable answer.
export def normalize-reservation [r: any]: nothing -> any {
	if $r == null { return null }
	let cpu = ($r | get -o cpu)
	let mem = ($r | get -o memory)
	mut out = {}
	if $cpu != null { $out = ($out | insert cpu_m (millicpu ($cpu | into string))) }
	if $mem != null { $out = ($out | insert mem_bytes (mem-bytes ($mem | into string))) }
	$out
}

# The comparison's two sides, each with its reservations normalised (see normalize-reservation).
def normalize-reservations [r: record]: nothing -> record {
	["kubeReserved" "systemReserved"] | reduce --fold $r {|c, acc|
		if ($acc | get -o $c) == null { $acc } else { $acc | update $c (normalize-reservation ($acc | get $c)) }
	}
}

# The bytes a quantity names: a plain integer is bytes, and Ki, Mi and Gi are the binary multiples the API server writes
# (the API's own decimal ones, k, M, G, are not a node's memory size and are refused rather than guessed at).
export def mem-bytes [q: string]: nothing -> int {
	let t = ($q | str trim)
	let m = (try { $t | parse --regex '^(?<n>[0-9]+)(?<u>Ki|Mi|Gi)?$' | first } catch { null })
	if $m == null { error make {msg: $"k3s-kubelet: ($q) is not a memory quantity this script reads"} }
	let n = ($m.n | into int)
	match ($m.u) {
		"Ki" => { $n * 1024 }
		"Mi" => { $n * 1024 * 1024 }
		"Gi" => { $n * 1024 * 1024 * 1024 }
		_ => { $n }
	}
}

# The millicores and bytes of quantities the way the API server writes them: cpu as "500m" or "1" (a plain number is whole cores),
# memory as a mem-bytes quantity. A quantity that is not one of those shapes is an error, never a zero.
export def parse-quantity [cpu: string, mem: string]: nothing -> record {
	let c = (if ($cpu | str trim) == "" { 0 } else { millicpu ($cpu | str trim) })
	{cpu_m: $c, mem_bytes: (if ($mem | str trim) == "" { 0 } else { mem-bytes ($mem | str trim) })}
}

# The sum of pod records' container requests ([{requests: {cpu, memory}}]). An empty list is none.
export def sum-requests [pods: list]: nothing -> record {
	let parsed = ($pods | each {|p| (parse-quantity (($p | get -o requests | get -o cpu) | default "") (($p | get -o requests | get -o memory) | default "")) })
	if ($parsed | is-empty) { return {cpu_m: 0, mem_bytes: 0} }
	{cpu_m: ($parsed | get cpu_m | math sum), mem_bytes: ($parsed | get mem_bytes | math sum)}
}

# Whether the reservations the run would set leave the node's pods what the pods on it already ask for (PRONTO-3783). "" when
# they fit, else what is refused. capacity and requests are {cpu_m, mem_bytes}; reserved is what the kube and the system hold
# back together. A restart that shrinks allocatable under the pods' requests leaves every pod of the node Pending, so this is
# refused before k3s is restarted, whatever the kubelet's own eviction lines say.
export def reservations-fit [capacity: record, reserved: record, requests: record]: nothing -> string {
	let ac = (($capacity.cpu_m | default 0) - ($reserved.cpu_m | default 0))
	let am = (($capacity.mem_bytes | default 0) - ($reserved.mem_bytes | default 0))
	if $ac < ($requests.cpu_m | default 0) {
		return $"the node has ($capacity.cpu_m) millicores, of which the new kube-reserved and system-reserved hold back ($reserved.cpu_m): allocatable ($ac) is under the ($requests.cpu_m) the pods on it ask for"
	}
	if $am < ($requests.mem_bytes | default 0) {
		return $"the node has ($capacity.mem_bytes) bytes of memory, of which the new kube-reserved and system-reserved hold back ($reserved.mem_bytes): allocatable ($am) is under the ($requests.mem_bytes) the pods on it ask for"
	}
	""
}

# The kubelet's args, one key=value each, from the #Host kubelet values.
export def kubelet-args [k: record]: nothing -> list<string> {
	let h = $k.evictionHard
	let r = $k.evictionMinimumReclaim
	let reserved = [
		(do { reservation-arg "kube-reserved" ($k | get -o kubeReserved) })
		(do { reservation-arg "system-reserved" ($k | get -o systemReserved) })
	] | where {|a| $a != "" }
	# A reservation past four CPU, in either one or in the two together, would leave the node's pods less than the node has: the schema
	# refuses it, and this refuses it too for a host that was never vetted (kubelet-config vets, but the args are also read on their own).
	let kc = (if ($k | get -o kubeReserved | get -o cpu) == null { 0 } else { millicpu ($k.kubeReserved.cpu) })
	let sc = (if ($k | get -o systemReserved | get -o cpu) == null { 0 } else { millicpu ($k.systemReserved.cpu) })
	if ($kc + $sc) > 4000 or $kc > 4000 or $sc > 4000 {
		error make {msg: $"k3s-kubelet: kube-reserved and system-reserved ask for ($kc) and ($sc) millicores of CPU, over the 4000 a node may hold back: nothing changed"}
	}
	(([
		$"max-pods=($k.maxPods)"
		$"eviction-hard=memory.available<($h.memory),nodefs.available<($h.nodefs)%,nodefs.inodesFree<($h.nodefsInodes)%,imagefs.available<($h.imagefs)%,imagefs.inodesFree<($h.imagefsInodes)%"
		$"eviction-minimum-reclaim=nodefs.available=($r.nodefs),imagefs.available=($r.imagefs)"
		$"image-gc-high-threshold=($k.imageGC.high)"
		$"image-gc-low-threshold=($k.imageGC.low)"
		$"container-log-max-size=($k.containerLogMaxSize)"
		$"container-log-max-files=($k.containerLogMaxFiles)"
	] ++ $reserved) ++ (if ($k.seccompDefault? | default false) { ["seccomp-default=true"] } else { [] }))
}

# The API server's args, from the same values: DenyServiceExternalIPs, with the plugin k3s enables.
export def apiserver-args [k: record]: nothing -> list<string> {
	if ($k.denyServiceExternalIPs? | default false) { ["enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs"] } else { [] }
}

# The part of the file that sets kube-apiserver-arg, or nothing.
def api-block [t: string]: nothing -> string {
	let i = ($t | str index-of "\nkube-apiserver-arg:")
	if $i < 0 { "" } else { $t | str substring $i.. }
}

# The file's text; errors on an arg that is not one of the allowed shapes.
export def kubelet-config [k: record]: nothing -> string {
	let args = (kubelet-args $k)
	for a in $args {
		if not ($allowed | any {|re| $a =~ $re }) { error make {msg: $"k3s-kubelet: not an arg this script sets: ($a)"} }
	}
	let api = (apiserver-args $k)
	for a in $api {
		if not ($allowed_apiserver | any {|re| $a =~ $re }) { error make {msg: $"k3s-kubelet: not an apiserver arg this script sets: ($a)"} }
	}
	"# node/host/kubelet.nu, from the node's #Host kubelet values. The one file with kubelet-arg and kube-apiserver-arg.\nkubelet-arg:\n" + ($args | each {|a| $"  - \"($a)\"\n"} | str join "") + (if ($api | is-empty) { "" } else { "kube-apiserver-arg:\n" + ($api | each {|a| $"  - \"($a)\"\n"} | str join "") })
}

# What the running kubelet reports when it was started with these (configz' kubeletconfig).
export def want-configz [k: record]: nothing -> record {
	let h = $k.evictionHard
	let want = {
		maxPods: $k.maxPods
		evictionHard: {
			"memory.available": $h.memory
			"nodefs.available": $"($h.nodefs)%"
			"nodefs.inodesFree": $"($h.nodefsInodes)%"
			"imagefs.available": $"($h.imagefs)%"
			"imagefs.inodesFree": $"($h.imagefsInodes)%"
		}
		evictionMinimumReclaim: {"nodefs.available": $k.evictionMinimumReclaim.nodefs, "imagefs.available": $k.evictionMinimumReclaim.imagefs}
		imageGCHighThresholdPercent: $k.imageGC.high
		imageGCLowThresholdPercent: $k.imageGC.low
		containerLogMaxSize: $k.containerLogMaxSize
		containerLogMaxFiles: $k.containerLogMaxFiles
		seccompDefault: ($k.seccompDefault? | default false)
		denyServiceExternalIPs: ($k.denyServiceExternalIPs? | default false)
	}
	# The reservations (PRONTO-3783) are compared too, each only when the host sets it: a kubelet that was started without
	# them reports none, and without them here a change to them would read as "match" and never restart k3s. A field the host
	# does not set stays out of the comparison, so a node that holds back nothing is compared exactly as before.
	($want | merge (configz-reservations $k))
}

# The kubelet's configz fields for --kube-reserved and --system-reserved, present only for the halves the host says: each is a
# map of the resource to the quantity it holds back, as the kubelet prints it ({"cpu": "1", "memory": "1Gi"}).
def configz-reservations [k: record]: nothing -> record {
	let kr = ($k | get -o kubeReserved)
	let sr = ($k | get -o systemReserved)
	let res = {|r|
		if $r == null { {} } else {
			let cpu = ($r | get -o cpu)
			let mem = ($r | get -o memory)
			let parts = ([
				(if $cpu != null { {cpu: $cpu} } else { {} })
				(if $mem != null { {memory: $mem} } else { {} })
			] | flatten)
			if ($parts | is-empty) { {} } else { $parts | into record }
		}
	}
	({} | merge (if ($kr == null) { {} } else { {kubeReserved: (do $res $kr)} }) | merge (if ($sr == null) { {} } else { {systemReserved: (do $res $sr)} }))
}

# The millicores and bytes a record of #Reservation values holds back in all (cpu as the schema reads it, memory as bytes).
def reserved-total [res: record]: nothing -> record {
	let cpu = (if (($res | get -o cpu) == null) { 0 } else { millicpu ($res.cpu) })
	let mem = (if (($res | get -o memory) == null) { 0 } else { mem-bytes ($res.memory) })
	{cpu_m: $cpu, mem_bytes: $mem}
}

# The two together: what the kubelet holds back before a pod is admitted.
def reserved-sum [k: record]: nothing -> record {
	let a = (if (($k | get -o kubeReserved) == null) { {cpu_m: 0, mem_bytes: 0} } else { reserved-total $k.kubeReserved })
	let b = (if (($k | get -o systemReserved) == null) { {cpu_m: 0, mem_bytes: 0} } else { reserved-total $k.systemReserved })
	{cpu_m: ($a.cpu_m + $b.cpu_m), mem_bytes: ($a.mem_bytes + $b.mem_bytes)}
}

# This host's addresses out of `ip -o addr show`'s fourth column, one per line: loopback is never a node's address.
def host-addrs [ips: string]: nothing -> list<string> {
	$ips | lines | each {|l| $l | str trim } | where {|a| $a != "" and $a != "::1" and not ($a | str starts-with "127.") }
}

# The name of the node this kubelet runs on, as the API server knows it: the one node that has an address this host has. The hostname
# is not it: k3s lowercases the hostname, and --node-name (or node-name in the config) sets any name at all. Any answer but exactly one
# node is a refusal, before anything is written or restarted: reading another node's configz would restart k3s for nothing, or never.
# `ips` (this host's addresses, one per line) and `nodes` (one line per node: its name, a tab, its addresses separated by spaces) are
# the two answers the node gave.
export def own-node-name [ips: string, nodes: string]: nothing -> string {
	let mine = (host-addrs $ips)
	let rows = ($nodes | lines | where {|l| ($l | str trim) != "" } | each {|l|
		let p = ($l | split row "\t")
		{name: ($p | get 0 | str trim), addrs: ($p | get -o 1 | default "" | split row " " | where {|a| $a != "" })}
	})
	let found = ($rows | where {|r| $r.addrs | any {|a| $a in $mine } } | get name)
	let listed = ($rows | get name | str join ", ")
	if ($found | length) != 1 {
		let said = (if ($found | is-empty) { "none of the nodes the API server lists has an address this host has" } else { $"($found | str join ', ') all have an address this host has" })
		error make {msg: $"($said) \(nodes: (if $listed == '' { 'none' } else { $listed }); this host's addresses: ($mine | str join ', ')\)"}
	}
	let name = ($found | first)
	if not ($name =~ '^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$') { error make {msg: $"the node's name is not a Kubernetes node name: ($name | to json --raw)"} }
	$name
}

# Asks the node for the two answers own-node-name reads, in one login (the ssh is never retried, and a run makes as few as it can).
# Returns one of {name}; {unreadable: why}, when the API server does not answer (a failed request, no node listed: k3s may be down), which
# is a read like configz's, retried and limited the same way; {refused: why}, when a list was read and does not name exactly one node, or
# this host's addresses could not be read: no wait helps, and the caller decides whether the run may still end on it. ssh failing (255) is
# an error that stops the run.
def find-own-node [node: string]: nothing -> record {
	let kubectl = $env.KUBECTL
	let script = ("ips=$(ip -o addr show 2>&1) || { echo \"$ips\" >&2; exit 97; }; printf '%s\\n' \"$ips\" | awk '{sub(\"/.*\", \"\", $4); print $4}'; echo '--'; " + $kubectl + " get nodes --request-timeout=10s -o jsonpath='{range .items[*]}{.metadata.name}{\"\\t\"}{range .status.addresses[*]}{.address}{\" \"}{end}{\"\\n\"}{end}'")
	let r = (sh $node $script --plain)
	if $r.exit_code == 255 { error make {msg: $"k3s-kubelet: ssh failed, stopping: ($r.stderr | str trim)"} }
	if $r.exit_code == 97 { return {refused: $"this host's addresses could not be read: ($r.stderr | str trim)"} }
	let parts = ($r.stdout | split row "\n--\n")
	# The host's own addresses come first and are checked first: an empty answer is never read as a dead API server.
	if ((host-addrs ($parts | get 0)) | is-empty) { return {refused: "this host's addresses could not be read: ip printed no address but loopback"} }
	if $r.exit_code != 0 { return {unreadable: $"the request failed \(the nodes could not be listed\): ($r.stderr | str trim)"} }
	if ($parts | length) != 2 or ($parts | get 1 | str trim) == "" { return {unreadable: $"the API server listed no node: ($r.stdout | str trim | to json --raw)"} }
	try { {name: (own-node-name ($parts | get 0) ($parts | get 1))} } catch {|e| {refused: $e.msg} }
}

# The error of a run that cannot tell its node and has changed nothing itself (`marked`: an earlier apply's marker is waiting).
def refusal [why: string, marked: bool, pending: string]: nothing -> any {
	let left = (if $marked { $"this run changed nothing; an earlier apply's marker ($pending) is waiting: once the node can be told, apply again" } else { "nothing changed" })
	error make {msg: $"k3s-kubelet: cannot tell which node this kubelet runs on: ($why): ($left)"}
}

# The node's name for a call that needs it before anything is written: the one known, or found now. An error when it cannot be.
def known-node [node: string, name: string, marked: bool, pending: string]: nothing -> string {
	if $name != "" { return $name }
	let f = (find-own-node $node)
	if ($f | get -o name) == null { refusal (($f | get -o refused) | default ($f | get -o unreadable)) $marked $pending }
	$f.name
}

# The kubelet's config as it reports it: {state: "match" | "differs" | "unreadable" | "refused", said, name}. Refused is the node lookup
# (find-own-node) naming no single node: read-settled, and the wait loop, decide whether it ends the run. Unreadable is a failed
# request, an empty answer, or one that is not a kubelet config; none of them is a kubelet that took the args. It is
# the target node's own (by the name find-own-node found for it, on the first read that can), never the first one listed.
def read-configz [node: string, name: string, want: record]: nothing -> record {
	# The name is found on the first read that can (`name` is "" until then) and comes back with every answer, for the run to keep.
	mut n = $name
	if $n == "" {
		let f = (find-own-node $node)
		if ($f | get -o refused) != null { return {state: "refused", said: $f.refused, name: ""} }
		if ($f | get -o name) == null { return {state: "unreadable", said: $f.unreadable, name: ""} }
		$n = $f.name
	}
	read-configz-of $node $n $want | insert name $n
}

def read-configz-of [node: string, name: string, want: record]: nothing -> record {
	let kubectl = $env.KUBECTL
	let r = (sh $node $"($kubectl) get --request-timeout=10s --raw /api/v1/nodes/($name)/proxy/configz" --plain)
	# 255 is ssh's own failure, not a kubelet that is still starting: it stops the run instead of opening more logins.
	if $r.exit_code == 255 { error make {msg: $"k3s-kubelet: ssh failed, stopping: ($r.stderr | str trim)"} }
	if $r.exit_code != 0 { return {state: "unreadable", said: $"the request failed: ($r.stderr | str trim)"} }
	let parsed = (try { $r.stdout | from json } catch { null })
	let cfg = (if $parsed == null { null } else { $parsed | get -o kubeletconfig })
	if ($cfg | describe --detailed).type != "record" { return {state: "unreadable", said: (if ($r.stdout | str trim) == "" { "no answer" } else { $r.stdout | str trim })} }
	# A kubeletconfig without the fields that are compared (an empty one, a partial one) says nothing about the args: unreadable,
	# never "differs" (which allows a restart) and never an answer that passes the rollback's check.
	# seccompDefault and denyServiceExternalIPs are not read from configz: --seccomp-default is a KubeletFlags field (the kubelet ORs it with
	# the config's), so a kubelet running with the flag still prints seccompDefault false there (PRONTO-1935: the first apply was rolled
	# back for it), and the API server's args are not in the kubelet's configz at all. Both are read from the args k3s says it started with,
	# the node's k3s.io/node-args annotation (a JSON list of "--kubelet-arg", "k=v", ... pairs), which k3s writes from its config files
	# before it starts the kubelet. An arg counts as set only as the pair: its flag followed by the whole value, never a substring.
	# A reservation the host says (PRONTO-3783) is not one of those: a kubelet that reports no kubeReserved holds back nothing of
	# the CPU, which is the difference it is compared on, so it is a difference and never an unreadable answer.
	let missing = ($want | columns | where {|c| $c not-in ["seccompDefault" "denyServiceExternalIPs" "kubeReserved" "systemReserved"] and ($cfg | get -o $c) == null })
	if not ($missing | is-empty) { return {state: "unreadable", said: $"the answer lacks ($missing | str join ', ')"} }
	let na = (sh $node $"($kubectl) get node/($name) --request-timeout=10s -o jsonpath='{.metadata.annotations.k3s\\.io/node-args}'" --plain)
	if $na.exit_code == 255 { error make {msg: $"k3s-kubelet: ssh failed, stopping: ($na.stderr | str trim)"} }
	if $na.exit_code != 0 { return {state: "unreadable", said: $"the node's k3s.io/node-args could not be read: ($na.stderr | str trim)"} }
	let args = (try { $na.stdout | from json } catch { null })
	if ($args | describe --detailed).type != "list" { return {state: "unreadable", said: $"the node's k3s.io/node-args is not a list: ($na.stdout | str trim | default 'empty')"} }
	let flags = ($args | each {|a| $a | into string })
	let paired = {|flag, value| $flags | window 2 | any {|w| $w.0 == $flag and $w.1 == $value } }
	let ann = {
		seccompDefault: (do $paired "--kubelet-arg" "seccomp-default=true")
		denyServiceExternalIPs: (do $paired "--kube-apiserver-arg" "enable-admission-plugins=NodeRestriction,DenyServiceExternalIPs")
	}
	let got = ($want | columns | each {|c| {($c): (if $c in ($ann | columns) { $ann | get $c } else { $cfg | get -o $c })}} | into record)
	# The reservations are compared by value: "1" and "1000m" are one CPU, 1Gi and 1073741824 one amount of memory.
	let norm = (try { {got: (normalize-reservations $got), want: (normalize-reservations $want)} } catch {|e| {err: $e.msg} })
	if ($norm | get -o err) != null { return {state: "unreadable", said: $"a reservation is not a quantity this script reads: ($norm.err)"} }
	{state: (if $norm.got == $norm.want { "match" } else { "differs" }), said: ($got | to json --raw)}
}

# The result of a run that read nothing: code 1, with what it said when a limit ran out (the tests read that).
def stopped [r: record]: nothing -> record {
	if ($r | get -o timedout | default false) { {code: 1, said: $r.said} } else { {code: 1} }
}

# A wait's limit, started now.
# `clock` is {now, nap}: the time, and the pause between polls (the tests' own move the time by it, nothing waits).
def span [clock: record, name: string, limit: duration]: nothing -> record {
	{at: (do $clock.now | $in + $limit), clock: $clock, name: $name, limit: $limit}
}

def beat [node: string, lock: any] { k3s-apply beat "k3s-kubelet" $node $lock }

# Reads until it is not unreadable, up to $polls times, or until the limit ($lim: null, or {at, clock, name, limit}) has passed:
# then it is unreadable and says which wait ran out of time ($lim.name, of $lim.limit), why the last read was unreadable, and timedout, before
# it makes another call.
# A refusal (state "refused": see find-own-node) ends the read only when `refusable`, which the reads before this run has written or restarted
# anything are; after that it is one more unreadable read, for the wait, the rollback and their messages to say.
def read-settled [node: string, name: string, want: record, polls: int, pause: duration, lock: any, lim: any, refusable: bool]: nothing -> record {
	mut r = {state: "unreadable", said: "no read was made", name: $name}
	for _ in 1..$polls {
		if $lim != null and (do $lim.clock.now) >= $lim.at { return {state: "unreadable", said: $"the ($lim.name) ran out of its limit of ($lim.limit); the last read said: ($r.said)", timedout: true, name: $r.name} }
		beat $node $lock
		$r = (read-configz $node $r.name $want)
		if $r.state == "refused" and not $refusable { $r = ($r | update state "unreadable") }
		if $r.state != "unreadable" { break }
		if $lim == null { sleep $pause } else { do $lim.clock.nap $pause }
	}
	$r
}

# The files, other than ours, under the k3s config that set kubelet-arg.
def other-kubelet-arg [node: string, root: string, live: string, k: record]: nothing -> list<string> {
	let base = $root + $dir
	# kube-apiserver-arg is looked for only when this apply sets it: another file's is nothing of ours to replace otherwise.
	let key = (if (apiserver-args $k | is-empty) { "kubelet-arg" } else { "kubelet-arg|kube-apiserver-arg" })
	let envs = [$"($root)/etc/systemd/system/k3s.service.env" $"($root)/etc/default/k3s" $"($root)/etc/sysconfig/k3s"] | each {|f| $"'($f)'"} | str join " "
	# An absent file is skipped; a file that exists and cannot be read (grep's status 2), or a unit systemctl cannot print, is an
	# error, never a clean result. The text of this script holds no parenthesised word nu would run on this machine.
	let scan = $"for f in '($base)/config.yaml' '($base)/config.yaml.d/'*.yaml '($base)/config.yaml.d/'*.yml ($envs); do [ -e \"$f\" ] || continue; [ \"$f\" != '($live)' ] || continue; grep -qE '($key)' \"$f\"; r=$?; [ $r -le 1 ] || { echo \"cannot read $f\" >&2; exit 2; }; [ $r -ne 0 ] || echo \"$f\"; done; u=$\(systemctl cat k3s 2>&1\) || { echo \"cannot read the k3s unit: $u\" >&2; exit 3; }; printf '%s\\n' \"$u\" | grep -qE '($key)' && echo 'the k3s unit'; true"
	let out = (kmust (sh $node $scan) "looking for other kubelet-arg")
	$out | lines | where {|l| $l != ""}
}

# Percent used of the filesystem a path is on.
def disk-used [node: string, path: string, --inodes]: nothing -> int {
	let flag = if $inodes { "-Pi" } else { "-P" }
	let out = (kmust (sh $node $"df ($flag) '($path)' 2>/dev/null | awk 'NR==2 {gsub\(\"%\", \"\", $5\); print $5}'") $"reading the use of ($path)" | str trim)
	if $out == "" { error make {msg: $"k3s-kubelet: cannot read the use of ($path)"} }
	$out | into int
}

# A restart into eviction is refused: the disks are already past the line the kubelet would evict at, and it would take
# pods on its first pass. Past the image GC line only warns (the kubelet collects images, which is what is wanted).
def preflight [node: string, name: string, k: record, root: string]: nothing -> bool {
	let h = $k.evictionHard
	# Memory too: a restart on a node already under twice the memory threshold would evict at once (the kubelet's own memory
	# eviction is part of what this sets). MemAvailable is in kB.
	let avail_mi = (kmust (sh $node $"awk '/^MemAvailable:/ {print int\($2 / 1024\)}' '($root)/proc/meminfo'") "reading MemAvailable" | str trim)
	if $avail_mi == "" { error make {msg: "k3s-kubelet: cannot read MemAvailable"} }
	let mem_thr = ($h.memory | str replace "Mi" "" | into int)
	if ($avail_mi | into int) < (2 * $mem_thr) {
		print --stderr $"k3s-kubelet: the node has ($avail_mi)Mi of memory available, under twice the new memory eviction threshold \(($h.memory)\): free memory first, nothing changed"
		return false
	}
	let n = (disk-used $node $nodefs_dir)
	let i = (disk-used $node $imagefs_dir)
	let ni = (disk-used $node $nodefs_dir --inodes)
	let ii = (disk-used $node $imagefs_dir --inodes)
	let evict_n = (100 - $h.nodefs)
	let evict_i = (100 - $h.imagefs)
	let evict_ni = (100 - $h.nodefsInodes)
	let evict_ii = (100 - $h.imagefsInodes)
	if $n >= $evict_n or $i >= $evict_i or $ni >= $evict_ni or $ii >= $evict_ii {
		print --stderr $"k3s-kubelet: the disks are already past the new eviction line \(nodefs ($n)% used, imagefs ($i)%, inodes ($ni)% and ($ii)%; it evicts at ($evict_n)%, ($evict_i)%, ($evict_ni)% and ($evict_ii)%\): free space first, docker-gc.sh; nothing changed"
		return false
	}
	if $n > $k.imageGC.high or $i > $k.imageGC.high {
		print --stderr $"k3s-kubelet: warning: the disks are past the image GC line \(($k.imageGC.high)%\) [nodefs ($n)%, imagefs ($i)%]: the kubelet collects images at once"
	}
	# And the reservations (PRONTO-3783): a restart that holds CPU or memory back out of the node's allocatable would leave the
	# pods already running there asking for more than the kubelet would give them, and every one of them Pending.
	if (reserved-refusal $node $name $k) != "" { return false }
	true
}

# Why the reservations do not fit the node, or "" when they do (the pods on it read from the API server, which is refused
# as an error rather than read as none: a run that cannot see the pods must not restart the only kubelet blind).
def reserved-refusal [node: string, name: string, k: record]: nothing -> string {
	let kubectl = $env.KUBECTL
	let read = {|what, cmd|
		let r = (sh $node $cmd --plain)
		if $r.exit_code == 255 { error make {msg: $"k3s-kubelet: ssh failed, stopping: ($r.stderr | str trim)"} }
		if $r.exit_code != 0 { error make {msg: $"k3s-kubelet: ($what) could not be read: ($r.stderr | str trim)"} }
		$r.stdout
	}
	# The node's capacity is what the kubelet gives its pods before anything is held back.
	let cap_out = (do $read "the node's capacity" $"($kubectl) get node/($name) --request-timeout=20s -o jsonpath='{.status.capacity.cpu}|{.status.capacity.memory}'")
	let cap = ($cap_out | str trim | split row "|")
	if ($cap | length) != 2 or (($cap | get 0) | str trim) == "" or (($cap | get 1) | str trim) == "" {
		error make {msg: $"k3s-kubelet: the node's capacity is not what this script reads \(($cap_out | str trim)\)"}
	}
	# cpu is a plain number of cores or an `m` quantity; memory is a plain number of bytes (kubectl prints the node's capacity
	# as it holds it), so both are read from the one answer.
	let capacity = (parse-quantity ($cap | get 0 | str trim) ($cap | get 1 | str trim))
	# What the pods on this node ask for, every container of every pod the scheduler put there.
	let req_out = (do $read "the pods' requests" $"($kubectl) get pods --all-namespaces --field-selector spec.nodeName=($name) --request-timeout=30s -o jsonpath='{range .items[*]}{range .spec.containers[*]}{.resources.requests.cpu}{\"\\t\"}{.resources.requests.memory}{\"\\n\"}{end}{end}'")
	let rows = ($req_out | lines | where {|l| ($l | str trim) != ""} | each {|l|
		let parts = ($l | split row "\t")
		{requests: {cpu: ($parts | get -o 0 | default ""), memory: ($parts | get -o 1 | default "")}}
	})
	let requests = (sum-requests $rows)
	let bad = (reservations-fit $capacity (reserved-sum $k) $requests)
	if $bad == "" { return "" }
	print --stderr $"k3s-kubelet: the new kube-reserved and system-reserved leave the node's pods less than they ask for \($bad\): lower them, nothing restarted"
	$bad
}

# The values must be what #Kubelet allows, before anything runs: they become the kubelet's args on the only node.
def vet-kubelet [k: record] {
	let f = (mktemp --tmpdir node-kubelet-vet-XXXXXX.json)
	$k | to json | save --force --raw $f
	let r = (try { do { ^cue vet -c ($here | path join schema host.cue) $f -d '#Kubelet' } | complete } catch {
		rm -f $f
		error make {msg: "k3s-kubelet: cue is required (it vets the values against #Kubelet) and could not be run"}
	})
	rm -f $f
	if $r.exit_code != 0 { error make {msg: $"k3s-kubelet: the host's kubelet values are not what #Kubelet allows: ($r.stderr | str trim)"} }
}

# Applies the kubelet's args, or with --check only says. Returns {code: 0 | 1}: 1 on drift (--check), a refusal, or a
# kubelet that did not take them. One apply at a time on a node.
export def apply-kubelet [k: record, --check, --node: string = "", --root: string = "", --polls: int = 60, --pause: duration = 2sec, --limits: record = $limits, --clock: any = null]: nothing -> record {
	if ($env.KUBECTL? | default "") == "" { error make {msg: "k3s-kubelet: set KUBECTL to the kubectl the node's shell runs, with its kubeconfig (expanded on the node)"} }
	vet-kubelet $k
	let config = (kubelet-config $k)
	if $check { return (apply-locked $k $config "" --check --node $node --root $root --polls $polls --pause $pause --limits $limits --clock $clock) }
	# One lock for every apply that restarts k3s (k3s-apply.nu), the registries' too.
	k3s-apply with-lock "k3s-kubelet" $node $root $"($root)($dir)/config.yaml.d" $pause $"($root)($dir)/config.yaml.d/max-pods.yaml.pending" $"($root)($dir)/registries.yaml.pending" "registries.nu" {|lock| apply-locked $k $config $lock --node $node --root $root --polls $polls --pause $pause --limits $limits --clock $clock }
}

def apply-locked [k: record, config: string, lock: any, --check, --node: string = "", --root: string = "", --polls: int = 60, --pause: duration = 2sec, --limits: record = $limits, --clock: any = null]: nothing -> record {
	let clock = (if $clock == null { {now: {|| date now}, nap: {|d| sleep $d}} } else { $clock })
	let want = (want-configz $k)
	# The node's name, found by the first read of the kubelet's config that can (read-configz) and kept from then on.
	mut name = ""
	let live = $root + $file
	let prev = $"($live).prev"
	let pending = $"($live).pending"
	let tmp = $"($live).new"
	let others = (other-kubelet-arg $node $root $live $k)
	if not ($others | is-empty) {
		let key = (if (apiserver-args $k | is-empty) { "kubelet-arg" } else { "kubelet-arg or kube-apiserver-arg" })
		print --stderr $"k3s-kubelet: another file sets ($key), which would replace or be replaced by ours: ($others | str join ', '): nothing changed"
		return {code: 1}
	}
	# The kubelet's --seccomp-default needs k3s v1.27 (its kubelet's feature gate is beta and on from there): an older one would not start.
	if ($k.seccompDefault? | default false) {
		let v = (kmust (sh $node "k3s --version 2>/dev/null | head -1") "reading the k3s version" | str trim)
		let m = ($v | parse --regex 'v(?<maj>[0-9]+)\.(?<min>[0-9]+)\.' | get -o 0)
		if $m == null {
			print --stderr $"k3s-kubelet: cannot read the k3s version \(($v | to json --raw)\), which seccompDefault needs to be v1.27 or later: nothing changed"
			return {code: 1}
		}
		if ($m.maj | into int) < 1 or (($m.maj | into int) == 1 and ($m.min | into int) < 27) {
			print --stderr $"k3s-kubelet: seccompDefault needs k3s v1.27 or later, this node runs ($v): nothing changed"
			return {code: 1}
		}
	}
	let current = (kmust (sh $node $"if [ -e '($live)' ]; then cat '($live)'; fi") "reading the file")
	# The marker's existence says an earlier apply was not checked; what it holds only says what the rollback does.
	let marked = ((kmust (sh $node $"if [ -e '($pending)' ]; then echo yes; fi") "reading the marker" | str trim) == "yes")
	# What the marker holds: had or none (a file this run or an earlier one installed, and whether there was a previous one), or
	# rollback-had / rollback-none (a rollback that began: the previous file is being, or has been, put back).
	let phase = (if $marked { kmust (sh $node $"cat '($pending)'") "reading the marker" | str trim } else { "" })
	# Only these four are ours. Anything else (a marker a hand or a half-finished write left) stops the run before it installs or
	# restarts anything: the operator looks at it.
	if $marked and not ($phase in ["had" "none" "rollback-had" "rollback-none"]) {
		print --stderr $"k3s-kubelet: ($pending) holds ($phase | to json --raw), none of had, none, rollback-had, rollback-none: nothing changed; check it by hand"
		return {code: 1}
	}
	mut changed = $marked
	# What this run did, for what it says when a limit runs out (an earlier run's marker says nothing of either): whether it installed
	# the file, and its restart: "no", "restarted" or "failed" (the command's own answer).
	mut installed = false
	mut restarted = "no"
	# What the kubelet reported before anything was written: when it already runs these args, a change to the file's text needs
	# no restart.
	mut before = ""
	# Settled, restart and rollback are k3s-apply.nu's, as the registries' are: the marker goes first, then the backup; a restart is under a
	# timeout; a rollback puts the previous file back by a rename, restarts k3s and checks the kubelet answers.
	let settle = (k3s-apply settle-script $live)
	let restart = (k3s-apply restarter "k3s-kubelet" $node $lock)
	# A rollback that runs out of its own limit is an error, never a success: the marker and the backup stay, and the message says what
	# was left.
	let read_lim = {|what| span $clock $what $limits.read }
	# The rollback's wait is built for the name the run knows by then ("" when it does not: found by the wait's own reads).
	let make_rollback = {|nm|
		let answers = {||
			let r = (read-settled $node $nm $want $polls $pause $lock (span $clock "rollback" $limits.rollback) false)
			if ($r | get -o timedout | default false) {
				# What is on disk depends on whether there was a previous file: the marker says (rollback-had or rollback-none).
				# A marker read that fails never replaces this message; only ssh failing to start does, because sh throws. ssh's own failure (255)
				# starts the message as an ssh failure, so the run makes no further login.
				let m = (sh $node $"cat '($pending)'")
				let phase = ($m.stdout | str trim)
				let left = (if $m.exit_code != 0 { $"what is on disk could not be read \(($m.stderr | str trim)\): check ($pending) and ($prev) by hand" } else if $phase == "rollback-had" { $"the previous file is back and ($pending) and ($prev) are kept" } else if $phase == "rollback-none" { $"the new file is removed \(there was no previous file\) and ($pending) is kept" } else { $"the marker holds ($phase | to json --raw), so what is on disk is not known: check ($pending) and ($prev) by hand" })
				let head = (if $m.exit_code == 255 { "ssh failed, stopping: " } else { "" })
				error make {msg: $"k3s-kubelet: ($head)the rollback ran out of time \(its limit is ($limits.rollback)\): k3s was restarted, but the kubelet was not seen answering \(($r.said)\); ($left): apply again once k3s is up"}
			}
			if $r.state == "unreadable" { print --stderr $"k3s-kubelet: the kubelet was not seen answering after the rollback's restart: ($r.said)" }
			$r.state != "unreadable"
		}
		k3s-apply roll-backer "k3s-kubelet" "kubelet" $node $live $"($root)($dir)/registries.yaml.pending" "registries.nu" $restart $answers
	}
	# An earlier apply's marker: the node is looked up once before anything is finished. A list that was read and does not name this node
	# refuses here, before any restart (this run has changed nothing); an API server that does not answer lets the rollback go on.
	if $marked and not $check {
		let f = (find-own-node $node)
		if ($f | get -o refused) != null { refusal $f.refused true $pending }
		if ($f | get -o name) != null { $name = $f.name }
	}
	# An interrupted rollback is finished before anything else: no new install, no check of the config that was rejected.
	if $marked and not $check and ($phase | str starts-with "rollback") {
		print "an earlier rollback did not finish: finishing it"
		return (do (do $make_rollback $name))
	}

	if $current == $config {
		print $"($live) is as #Host says"
		if $check {
			if $marked { print $"($pending): an earlier apply was not checked"; return {code: 1} }
			# The file matching is not the kubelet running it: a file copied in without a restart passes only if configz agrees.
			let r = (read-settled $node $name $want $polls $pause "" null true)
			if $r.state == "refused" { refusal $r.said false $pending }
			$name = $r.name
			if $r.state != "match" {
				print --stderr $"k3s-kubelet: the file is as #Host says, but the kubelet does not report #Host's args \(($r.state)\): ($r.said)"
				return {code: 1}
			}
			return {code: 0}
		}
		# With the marker the earlier run's check is ours to finish, and a kubelet that is down (k3s crashed after the
		# rename) must reach the rollback below, so there is no early return then.
		if not $marked {
			let r = (read-settled $node $name $want $polls $pause $lock (do $read_lim "first read of the kubelet's config") true)
			if $r.state == "refused" { refusal $r.said $marked $pending }
			$name = $r.name
			if $r.state == "unreadable" {
				print --stderr $"k3s-kubelet: the kubelet's config could not be read: ($r.said); nothing restarted"
				return (stopped $r)
			}
			if $r.state == "differs" {
				print "the kubelet does not run with it yet"
				if not (preflight $node $name $k $root) { return {code: 1} }
				$restarted = (if (do $restart) { "restarted" } else { "failed" })
			}
		} else {
			# An earlier apply installed the file and stopped: if it died before its restart, the kubelet still runs the old args
			# (readable, differing), and restarting it is that apply's next step. A kubelet that is down falls through to the wait and
			# the rollback below.
			let r = (read-settled $node $name $want $polls $pause $lock (do $read_lim "first read of the kubelet's config") true)
			if $r.state == "refused" { refusal $r.said $marked $pending }
			$name = $r.name
			if $r.state == "differs" {
				print "an earlier apply installed the file but the kubelet does not run it: restarting"
				if not (preflight $node $name $k $root) { return {code: 1} }
				$restarted = (if (do $restart) { "restarted" } else { "failed" })
			}
		}
	} else {
		print $"($live) differs"
		if $check { return {code: 1} }
		# The kubelet's config is read before anything is written or restarted: a wrong KUBECTL, missing rights or a node-name
		# mismatch must cost no restart. (With the marker an earlier run's rollback is due, whatever it reads of the kubelet; but a list of nodes that was read and does not name this node refuses first, and with the file differing from #Host and the API server down the preflight stops the run before the rollback.)
		if not $marked {
			let r = (read-settled $node $name $want $polls $pause $lock (do $read_lim "first read of the kubelet's config") true)
			if $r.state == "refused" { refusal $r.said $marked $pending }
			$name = $r.name
			if $r.state == "unreadable" {
				print --stderr $"k3s-kubelet: the kubelet's config could not be read: ($r.said); nothing changed"
				return (stopped $r)
			}
			$before = $r.state
			# The API server's args are not in the kubelet's configz: a kubelet that already reports #Host's args says nothing of them, so a
			# change to them (added, removed or different) restarts k3s whatever it reads.
			if $before == "match" and (api-block $current) != (api-block $config) {
				print "the API server's args change: k3s must restart for them"
				$before = "differs"
			}
		}
		let sum = ($config | hash sha256)
		if $before == "match" {
			# The kubelet already runs these args: only the file's text differs (a comment, an older spelling). It is replaced whole and
			# atomically, with no marker and no backup (nothing is restarted, so nothing can be rejected), and checked again.
			let plain = $"rm -f '($tmp)' && tee '($tmp)' >/dev/null && sync && [ \"$\(sha256sum '($tmp)' | cut -d' ' -f1\)\" = ($sum) ] || { rm -f '($tmp)'; exit 1; }; mv -f '($tmp)' '($live)' || { rm -f '($tmp)'; exit 1; }; sync || { echo 'the new file is installed but sync failed' >&2; exit 4; }"
			let w = (sh $node $plain $config)
			if $w.exit_code == 255 { error make {msg: $"k3s-kubelet: ssh failed while writing the file, stopping: ($w.stderr | str trim)"} }
			if $w.exit_code == 4 {
				print --stderr $"k3s-kubelet: the new file is installed but could not be synced: ($w.stderr | str trim); it needs verifying: apply again"
				return {code: 1}
			}
			if $w.exit_code != 0 {
				print --stderr $"k3s-kubelet: writing the file failed, the live file is as it was: ($w.stderr | str trim)"
				return {code: 1}
			}
			let again = (read-settled $node $name $want $polls $pause $lock (do $read_lim "read of the kubelet's config after the rewrite") false)
			$name = $again.name
			if $again.state != "match" {
				let what = (if $again.state == "unreadable" { "the kubelet's args could not be confirmed" } else { "the kubelet no longer reports #Host's args" })
				print --stderr $"k3s-kubelet: the file is rewritten, but ($what) \(($again.state)\): ($again.said)"
				return (stopped $again)
			}
			print "the kubelet already runs #Host's args: the file is rewritten, nothing restarted"
			return {code: 0}
		}
		$name = (known-node $node $name $marked $pending)
		if not (preflight $node $name $k $root) { return {code: 1} }
		$changed = true
		$installed = true
		# The backup, the marker, the write and the rename are k3s-apply.nu's install: the new file is written from this script's input and
		# checked by its sha256 before the rename.
		let install = (k3s-apply install-script $live $"rm -f '($tmp)' && tee '($tmp)' >/dev/null && sync && [ \"$\(sha256sum '($tmp)' | cut -d' ' -f1\)\" = ($sum) ]")
		let w = (sh $node $install $config)
		if $w.exit_code == 255 { error make {msg: $"k3s-kubelet: ssh failed while writing the file, stopping: ($w.stderr | str trim)"} }
		if $w.exit_code == 4 {
			print --stderr $"k3s-kubelet: the new file is installed but could not be synced: ($w.stderr | str trim); ($pending) and ($prev) are kept: apply again to verify it or roll it back"
			return {code: 1}
		}
		if $w.exit_code != 0 {
			print --stderr $"k3s-kubelet: writing the file failed, the live file is as it was: ($w.stderr | str trim)"
			return {code: 1}
		}
		$restarted = (if (do $restart) { "restarted" } else { "failed" })
	}

	# Also when the file did not change: an earlier restart may have failed. The API answers again within a minute of a restart.
	mut last = {state: "unreadable", said: "no read was made"}
	mut late = false
	let wait = (span $clock "wait for the kubelet to report #Host's args" $limits.wait)
	# The limit is checked after a read and before the pause: the wait always reads once, and a limit that passes during the pause
	# still gets one more read before anything is rolled back.
	for _ in 1..$polls {
		beat $node $lock
		$last = (read-configz $node $name $want)
		# A refusal ends the run while it has written and restarted nothing; after that it is one more unreadable read.
		if $last.state == "refused" {
			if not $installed and $restarted == "no" { refusal $last.said $marked $pending }
			$last = ($last | update state "unreadable")
		}
		$name = $last.name
		if $last.state == "match" {
			print "the kubelet runs with #Host's args"
			if $changed { kmust (sh $node $settle) $"removing ($pending) and ($prev) \(the kubelet runs the file, but the marker stays: apply again\)" | ignore }
			return {code: 0}
		}
		if (do $clock.now) >= $wait.at { $late = true; break }
		do $clock.nap $pause
	}
	# Said exactly, whichever ended the wait (its limit or the cap of polls): whether this run restarted k3s, and what is on disk (a marker
	# is written before the file is renamed, so an earlier run's marker means it may have installed it).
	let ks = (match $restarted { "restarted" => "this run restarted k3s", "failed" => "this run's restart command failed", _ => "this run did not restart k3s" })
	let file = (if $installed { "this run installed the new file" } else if $marked { "an earlier run's marker is waiting: it may have installed the file" } else { "the file is as it was" })
	let ending = (if $changed { "rolling back to the previous file, which has its own limit of " + ($limits.rollback | into string) } else { "nothing to roll back" })
	let why = (if $late { $"the wait for the kubelet to report #Host's args ran out of its limit of ($limits.wait)" } else { $"the kubelet does not report #Host's args after ($polls) reads" })
	let said = $"k3s-kubelet: ($why): ($ks); ($file); last read: ($last.said); ($ending)"
	print --stderr $said
	let out = {code: 1, said: $said}
	if not $changed { return $out }

	# The lock is checked once more before the file is put back: another apply may have taken it over while this one waited.
	beat $node $lock
	$out | merge (do (do $make_rollback $name))
}

def "main apply" [host: path, --check, --node: string = "", --root: string = "", --polls: int = 60, --pause: duration = 2sec] {
	let k = (open $host | get -o kubelet)
	if $k == null { error make {msg: "k3s-kubelet: the host holds no kubelet values"} }
	let r = (apply-kubelet $k --check=$check --node $node --root $root --polls $polls --pause $pause)
	exit $r.code
}

def main [] {
	print "usage: KUBECTL=... kubelet.nu apply <host.json> [--check] [--node user@host]"
	exit 2
}
