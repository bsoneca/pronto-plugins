# nslease.nu: one release of a namespace at a time (PRONTO-2273). A coordination.k8s.io Lease `pronto-release` in the release's
# namespace, held from before the release's first write until its record is written (or its undo is done), so a failing release
# never rolls back what another release of the same namespace has since put there. `holderIdentity` is
# `<hostname>/<pid>/<random>`; a Lease whose `renewTime` + `leaseDurationSeconds` is past is a dead release's, and is taken over
# against the resourceVersion read (a conflict means someone else took it first, so the answer is a refusal).
#
# The Lease's age is read from this Mac's clock against the `renewTime` its holder wrote with its own, so two engines must agree to
# within seconds (NTP): a clock minutes apart takes a live release's Lease for expired, or an expired one for live.
#
# A release killed with -9 leaves the Lease for up to `duration` seconds: the refusal names the holder and when it was last
# renewed, so wait it out rather than delete it. (The registry's Leases, registry.nu, are another mechanism: they guard garbage
# collection, not releases.)

use build.nu [stamp]
use registry.nu [micro-now lease-age lease-get kubectl-stdin]

const lease_name = "pronto-release"
# How long a Lease holds without a renewal at least, before it is taken for a dead release's.
const duration = 1800

# The Lease's duration for a release: every renewal comes after a bounded wait, so it must outlast the longest single one
# (a Job, five rollouts' worth for a runtime service, the primary, the standbys, the quiesce's wait for the writers' pods) twice over,
# plus five minutes. A hook has no time limit of its own (it is renewed after, not during): one that runs longer than the duration
# loses the Lease (node/README.md).
export def duration-for [waits: record, quiesce_seconds: int]: nothing -> int {
	let longest = ([$waits.job ($waits.rollout * 5) $waits.primary $waits.standbys $quiesce_seconds] | math max)
	[$duration (2 * $longest + 300)] | math max
}

def lease-object [ns: string, holder: string, seconds: int]: nothing -> record {
	{
		apiVersion: "coordination.k8s.io/v1", kind: "Lease"
		metadata: {name: $lease_name, namespace: $ns}
		spec: {holderIdentity: $holder, leaseDurationSeconds: $seconds, renewTime: (micro-now)}
	}
}

# What a refusal says of the Lease that is held.
def holder-of [held: record]: nothing -> string {
	$"($held | get -o spec.holderIdentity | default 'unknown holder') since ($held | get -o spec.renewTime | default ($held | get -o metadata.creationTimestamp | default 'an unknown time')), expires after ($held | get -o spec.leaseDurationSeconds | default $duration) s without a renewal"
}

# The Lease taken for this release, answering its holder identity. Refuses, naming the holder, while another release's fresh Lease
# is there. With `--fresh-ok` a namespace that does not exist yet answers "" (nothing to hold: take it again once the Namespace is applied).
export def acquire [ns: string, --seconds: int = 1800, --fresh-ok, --tries: int = 3]: nothing -> any {
	let holder = $"((sys host).hostname)/($nu.pid)/(random chars --length 8 | str lowercase)"
	let made = (kubectl-stdin create (lease-object $ns $holder $seconds))
	if $made.exit_code == 0 { return $holder }
	if $fresh_ok and ($made.stderr =~ $'namespaces "($ns)" not found') { return "" }
	if not ($made.stderr =~ "AlreadyExists") { error make {msg: $"taking the release Lease ($lease_name) of ($ns) failed: ($made.stderr | str trim)"} }
	let held = (lease-get $ns $lease_name)
	# it went between the create and the read: again, three times at most
	if $held == null {
		if $tries <= 1 { error make {msg: $"the release Lease ($lease_name) of ($ns) keeps appearing and disappearing: release again"} }
		return (acquire $ns --seconds $seconds --fresh-ok=$fresh_ok --tries ($tries - 1))
	}
	let refusal = $"another release of ($ns) holds ($lease_name) \((holder-of $held)\): wait for it, or for the Lease to expire"
	if (lease-age $held) < ($held | get -o spec.leaseDurationSeconds | default $duration) { error make {msg: $refusal} }
	let swapped = (kubectl-stdin replace (lease-object $ns $holder $seconds | upsert metadata.resourceVersion $held.metadata.resourceVersion))
	if $swapped.exit_code == 0 {
		print -e $"node: (stamp) took over the expired ($lease_name) Lease of ($ns) \((holder-of $held)\)"
		return $holder
	}
	if $swapped.stderr =~ "Conflict" { error make {msg: $refusal} }
	error make {msg: $"taking over the expired release Lease ($lease_name) of ($ns) failed: ($swapped.stderr | str trim)"}
}

# Whether this release still holds the Lease: "ours", "taken" (another holds it, or it is gone) or "unknown" (the read failed, after `tries`
# reads, 3 s apart, as `unquiesce-retry` does).
export def verdict [ns: string, holder: string, --tries: int = 5, --wait: duration = 3sec]: nothing -> string {
	for attempt in 1..$tries {
		let l = (try { {ok: true, lease: (lease-get $ns $lease_name)} } catch { {ok: false, lease: null} })
		if $l.ok { return (if $l.lease != null and ($l.lease | get -o spec.holderIdentity) == $holder { "ours" } else { "taken" }) }
		if $attempt < $tries { sleep $wait }
	}
	"unknown"
}

# The Lease renewed, against the resourceVersion just read. An error when it is no longer this release's (taken over, gone, or modified
# between the read and the patch), so the release stops, as another one has the namespace. A read or a patch that fails is a warning: the
# Lease's duration is the margin, and the next renewal tries again.
export def renew [ns: string, holder: string] {
	let read = (try { {ok: true, lease: (lease-get $ns $lease_name)} } catch {|e| {ok: false, lease: null, msg: $e.msg} })
	if not $read.ok {
		print -e $"node: (stamp) warning: the release Lease ($lease_name) of ($ns) was not read to renew it: ($read.msg)"
		return
	}
	let l = $read.lease
	let lost = {|| error make {msg: $"this release no longer holds the ($lease_name) Lease of ($ns): another release has taken the namespace"} }
	if $l == null or ($l | get -o spec.holderIdentity) != $holder { do $lost }
	let patch = {metadata: {resourceVersion: $l.metadata.resourceVersion}, spec: {renewTime: (micro-now)}}
	let r = (^kubectl patch lease $lease_name -n $ns --type merge -p ($patch | to json --raw) | complete)
	if $r.exit_code != 0 and ($r.stderr =~ "Conflict") { do $lost }
	if $r.exit_code != 0 { print -e $"node: (stamp) warning: the release Lease ($lease_name) of ($ns) was not renewed: ($r.stderr | str trim)" }
}

# The Lease deleted, only when it is still this release's, and against the uid and resourceVersion just read: one taken over
# between the read and the delete is another release's, and the delete is refused (409), not done.
export def free [ns: string, holder: string] {
	let l = (lease-get $ns $lease_name)
	if $l == null or ($l | get -o spec.holderIdentity) != $holder { return }
	let options = {kind: "DeleteOptions", apiVersion: "v1", preconditions: {uid: $l.metadata.uid, resourceVersion: $l.metadata.resourceVersion}}
	let path = $"/apis/coordination.k8s.io/v1/namespaces/($ns)/leases/($lease_name)"
	let r = ($options | to json | ^kubectl delete --raw $path -f - | complete)
	if $r.exit_code != 0 and not ($r.stderr =~ "Conflict|NotFound") { error make {msg: $"deleting the release Lease ($lease_name) of ($ns) failed: ($r.stderr | str trim)"} }
}
