# nslease.nu: one release of a namespace at a time (PRONTO-2273). A coordination.k8s.io Lease `pronto-release` in the release's
# namespace, held from before the release's first write until its record is written (or its undo is done), so a failing release
# never rolls back what another release of the same namespace has since put there. `holderIdentity` is
# `<hostname>/<pid>/<random>`; a Lease whose `renewTime` + `leaseDurationSeconds` is past is a dead release's, and is taken over
# against the resourceVersion read (a conflict means someone else took it first, so the answer is a refusal).
#
# A release killed with -9 leaves the Lease for up to `duration` seconds: the refusal names the holder and when it was last
# renewed, so wait it out rather than delete it. (The registry's Leases, registry.nu, are another mechanism: they guard garbage
# collection, not releases.)

use build.nu [stamp]
use registry.nu [micro-now lease-age lease-get kubectl-stdin]

const lease_name = "pronto-release"
# How long a Lease holds without a renewal before it is taken for a dead release's.
const duration = 1800

def lease-object [ns: string, holder: string]: nothing -> record {
	{
		apiVersion: "coordination.k8s.io/v1", kind: "Lease"
		metadata: {name: $lease_name, namespace: $ns}
		spec: {holderIdentity: $holder, leaseDurationSeconds: $duration, renewTime: (micro-now)}
	}
}

# What a refusal says of the Lease that is held.
def holder-of [held: record]: nothing -> string {
	$"($held | get -o spec.holderIdentity | default 'unknown holder') since ($held | get -o spec.renewTime | default ($held | get -o metadata.creationTimestamp | default 'an unknown time')), expires after ($held | get -o spec.leaseDurationSeconds | default $duration) s without a renewal"
}

# The Lease taken for this release, answering its holder identity. Refuses, naming the holder, while another release's fresh Lease
# is there. With `--fresh-ok` a namespace that does not exist yet answers "" (nothing to hold: take it again once the Namespace is applied).
export def acquire [ns: string, --fresh-ok]: nothing -> any {
	let holder = $"((sys host).hostname)/($nu.pid)/(random chars --length 8 | str lowercase)"
	let made = (kubectl-stdin create (lease-object $ns $holder))
	if $made.exit_code == 0 { return $holder }
	if $fresh_ok and ($made.stderr =~ $'namespaces "($ns)" not found') { return "" }
	if not ($made.stderr =~ "AlreadyExists") { error make {msg: $"taking the release Lease ($lease_name) of ($ns) failed: ($made.stderr | str trim)"} }
	let held = (lease-get $ns $lease_name)
	# it went between the create and the read: once more
	if $held == null { return (acquire $ns --fresh-ok=$fresh_ok) }
	let refusal = $"another release of ($ns) holds ($lease_name) \((holder-of $held)\): wait for it, or for the Lease to expire"
	if (lease-age $held) < ($held | get -o spec.leaseDurationSeconds | default $duration) { error make {msg: $refusal} }
	let swapped = (kubectl-stdin replace (lease-object $ns $holder | upsert metadata.resourceVersion $held.metadata.resourceVersion))
	if $swapped.exit_code == 0 {
		print -e $"node: (stamp) took over the expired ($lease_name) Lease of ($ns) \((holder-of $held)\)"
		return $holder
	}
	if $swapped.stderr =~ "Conflict" { error make {msg: $refusal} }
	error make {msg: $"taking over the expired release Lease ($lease_name) of ($ns) failed: ($swapped.stderr | str trim)"}
}

# Whether this release still holds the Lease. A failed read is an error.
export def held [ns: string, holder: string]: nothing -> bool {
	let l = (lease-get $ns $lease_name)
	$l != null and ($l | get -o spec.holderIdentity) == $holder
}

# The Lease renewed (a failed renewal is a warning). An error when it is no longer this release's (taken over, or gone), so the release stops, as another one has the namespace.
export def renew [ns: string, holder: string] {
	if not (held $ns $holder) { error make {msg: $"this release no longer holds the ($lease_name) Lease of ($ns): another release has taken the namespace"} }
	let r = (^kubectl patch lease $lease_name -n $ns --type merge -p ({spec: {renewTime: (micro-now)}} | to json --raw) | complete)
	# a blip of the API is a warning: the Lease's half hour is the margin, and the next renewal tries again
	if $r.exit_code != 0 { print -e $"node: (stamp) warning: the release Lease ($lease_name) of ($ns) was not renewed: ($r.stderr | str trim)" }
}

# The Lease deleted, only when it is still this release's, and against the uid and resourceVersion just read: one taken over
# between the read and the delete is another release's, and the delete is refused (409), not done.
export def drop [ns: string, holder: string] {
	let l = (lease-get $ns $lease_name)
	if $l == null or ($l | get -o spec.holderIdentity) != $holder { return }
	let options = {kind: "DeleteOptions", apiVersion: "v1", preconditions: {uid: $l.metadata.uid, resourceVersion: $l.metadata.resourceVersion}}
	let path = $"/apis/coordination.k8s.io/v1/namespaces/($ns)/leases/($lease_name)"
	let r = ($options | to json | ^kubectl delete --raw $path -f - | complete)
	if $r.exit_code != 0 and not ($r.stderr =~ "Conflict|NotFound") { error make {msg: $"deleting the release Lease ($lease_name) of ($ns) failed: ($r.stderr | str trim)"} }
}
