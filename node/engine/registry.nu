# registry.nu: the node registry's garbage collection, the last step of a release (`prune`). Each release's
# push leaves the one before it untagged, so without it the node's disk only grows. Ported from pronto's
# fork (k8s/release.nu, prune-node-registry), the one mechanism the node's registry has had; it is
# reached through the release's tunnel, and a failure of it is a warning, never a failed release (the
# release is live by then).

use build.nu [stamp]

const lock_name = "registry-gc-lock"
const lease_label = "pronto.dev/registry-lease"
# How long a release's lease holds before it is taken for a dead release's: far past any release.
export const hold_seconds = 3600
# How long the collector's lock holds without a renewal before it is taken for a dead collector's. A whole prune (the
# cluster read, the keep tags, the garbage collection of a 20G registry and its restart) took several minutes on the node,
# and the collector renews the lock between its phases, so ten minutes is a margin over the whole of it, while
# a collector killed mid-prune blocks the node's releases for ten minutes, not an hour (a release waits out a collection, see `lease-acquire`). A lock
# an older engine wrote (leaseDurationSeconds 3600) is honoured for the hold it states, admission and takeover alike.
const lock_hold_seconds = 600
# A renewal is refused this close to the end of the lock's hold: a release that reads the lock at the hold's end must not slip in
# between the collector's read and its patch.
export const renew_margin = 30
# The in-pod watchdog stops the garbage collection once the collector's last confirmed renewal is this old: under the lock's hold
# (600 s) less the margin, the renewal's own latency and the watchdog's poll, so it ends before a release can be admitted.
const gc_deadline_seconds = 500
# What an error says when the collection's end was not confirmed and its lock is therefore not released.
const keep_marker = "[lock kept]"
# The script's last word (its exit status), read from the last line of what the exec printed: null when it was not said, which is all a
# collector knows of an exec that failed or whose stream closed early.
export def gc-done-rc [stdout: string]: nothing -> any {
	let m = ($stdout | lines | where {|l| ($l | str trim) != "" } | last 1 | each {|l| $l | parse --regex '^pronto-gc-done rc=(?<rc>[0-9]+)$' } | flatten)
	if ($m | is-empty) { null } else { $m.0.rc | into int }
}

# What a step that follows a renewal needs left on the renewed hold, counted from the patch's acknowledgement: a bounded request (30 s)
# plus a margin for a keep tag delete, a restart's request (30 s) and rollout wait (120 s) plus a margin for a restart.
const delete_need = 60sec
# The longest a collection is renewed for (a 20G registry took 7 min).
const gc_max = 1hr
const restart_need = 180sec
# What the protection of one live image needs left on the renewed hold: its HEAD, the manifest's GET and its PUT, each bounded (30 s), and a margin.
const tag_need = 100sec
# The annotation on the registry's Deployment that says its restart is owed: a collection deleted blobs and could not restart (its
# lock was lost or not renewed), so a cache that still lists them may serve images that are gone (PRONTO-1868).
const pending_key = "pronto.dev/restart-pending"

# Whether this node's clean-up may collect and delete (`build.registry.collect`, schema/node.cue). Anything but "on", a record
# without the field included, holds it: no `registry garbage-collect` and no keep tag delete.
def held [build: record]: nothing -> bool { ($build.registry | get -o collect | default "held") != "on" }

const accept = "application/vnd.oci.image.index.v1+json,application/vnd.oci.image.manifest.v1+json,application/vnd.docker.distribution.manifest.v2+json,application/vnd.docker.distribution.manifest.list.v2+json"

# The registry's images the cluster still names, by digest: every image of a pod, a ReplicaSet a rollback
# returns to, a workload's template or a database's imageName, read out of their JSON. `host` is the
# registry as the node names it (build.registry.host).
export def in-use [objects: string, host: string]: nothing -> list<record<repo: string, digest: string>> {
	let escaped = ($host | str replace -a '.' '\.')
	$objects
	| parse --regex ($escaped + '/(?<repo>[a-z0-9._/-]+)(?::[A-Za-z0-9._-]+)?@(?<digest>sha256:[0-9a-f]{64})')
	| select repo digest
	| uniq
}

# The tag that holds a digest the cluster names through a prune.
export def keep-tag [digest: string]: nothing -> string {
	$"keep-($digest | str replace 'sha256:' '' | str substring 0..15)"
}

# `digest` in `repo` tagged `tag` too: its manifest put again under the tag.
def tag-digest [registry: string, repo: string, digest: string, tag: string] {
	let got = (http get --max-time 30sec --raw --full --headers {Accept: $accept} $"http://($registry)/v2/($repo)/manifests/($digest)")
	let type = ($got.headers.response | where name == "content-type" | get value.0)
	http put --max-time 30sec --content-type $type $"http://($registry)/v2/($repo)/manifests/($tag)" $got.body | ignore
}

# kubectl's stdout, failing with its own message.
def --wrapped kubectl-out [...args: string]: nothing -> string {
	let r = (^kubectl ...$args | complete)
	if $r.exit_code != 0 { error make {msg: $"kubectl ($args | first 3 | str join ' '): ($r.stderr | str trim)"} }
	$r.stdout
}

# The registry, cut to what is tagged: every digest the cluster names is tagged keep-<digest> first, a
# keep- tag whose digest nothing names any more is deleted, and the registry's garbage collector then
# deletes every untagged manifest and every blob none of the rest reference. `registry` is the
# registry as this release reaches it (127.0.0.1:<fwd.registry>). Garbage collection deletes the blobs
# of a push still in flight, so it is skipped while an upload is open: the next release collects.
# `holder` names the collector (default: a fresh name, `collector-name`): a caller that must free the lock after a failure knows it.
export def prune [registry: string, build: record, own: string = "", --holder: string = ""]: nothing -> string {
	# Everything below happens under the collector's lock, and with no other release in flight: the cluster is read after
	# the lock is held, so the protection of a rollback image is computed from what the cluster names now, and a release
	# that protects a newer digest cannot interleave with this one's deletion of keep tags.
	with-lock $build --holder $holder {|holder|
		let others = (other-releases $build $holder $own)
		if ($others | is-not-empty) {
			print $"node: (stamp) the node's registry has releases in flight \(($others | get name | str join ', ')\): its maintenance waits for the next release"
			"releases are in flight"
		} else {
			protect-live-images $registry $build $holder
			collect-locked $registry $build $build.registry.namespace $"deploy/($build.registry.deployment)" $holder
		}
	}
}

# The cluster's images tagged keep-<digest>, and the keep tags of digests nothing names any more deleted. Under the lock,
# renewed (strictly: any failure stops the prune before it deletes a tag) after the cluster is read, after the tagging, before each
# repository's tags are listed and before each keep tag is deleted.
def protect-live-images [registry: string, build: record, holder: string] {
	let kinds = ["pods" "replicasets" "deployments" "statefulsets" "daemonsets" "jobs" "cronjobs" "clusters.postgresql.cnpg.io"]
	# A kind whose CRD is not on the node names no image; any other failure of a read stops the prune, since
	# an image its objects name would look unused and be collected.
	# (a `for`, not `each`: nushell reports an error raised inside an `each` closure as "Eval block failed" once a `try` catches it)
	# The lock is renewed between the reads, and between the images below, whenever a renewal period has gone by: how long a read of the cluster
	# or a request to the registry takes depends on the node's load and on how many images it names, so the renewals keep the hold from running out across the steps. Each single
	# command still has to fit in the hold: one that outlasts it stops the prune (before any delete), with the step named.
	let began = (date now)
	mut last = $began
	mut parts = []
	for k in $kinds {
		let reading = (date now)
		let r = (^kubectl get $k -A -o json | complete)
		if $r.exit_code == 0 { $parts = ($parts | append $r.stdout) } else if not ($r.stderr =~ "the server doesn't have a resource type") {
			error make {msg: $"kubectl get ($k) -A failed, so the prune stops before it deletes anything: ($r.stderr | str trim)"}
		}
		$last = (renew-after $build $holder $last $"the read of ($k)" $reading)
	}
	let objects = ($parts | str join "\n")
	let used = (in-use $objects $build.registry.host)
	print $"node: (stamp) the prune read the cluster: ($kinds | length) kinds, ($used | length) live images, (seconds-since $began) s"
	$last = (renew-after $build $holder $last "the reads of the cluster" $began --force)
	let tagging = $last
	mut tagged = 0
	for it in $used {
		let tagging_one = (date now)
		# 200: protect it. 404: the registry does not hold it, so there is nothing to protect. Any other answer (a 503) means
		# a live image was not confirmed protected, and nothing is deleted.
		let there = (http head --max-time 30sec --full --allow-errors --headers {Accept: $accept} $"http://($registry)/v2/($it.repo)/manifests/($it.digest)" | get status)
		if $there == 200 { tag-digest $registry $it.repo $it.digest (keep-tag $it.digest); $tagged += 1 } else if $there != 404 {
			error make {msg: $"the registry answered ($there) for the live image ($it.repo)@($it.digest), so the prune stops before it deletes anything"}
		}
		# Renewed after each image whenever a renewal period has gone by, so a lock that is lost or refused stops the prune before the next
		# keep tag is written (and, since a delete renews first, before any delete).
		$last = (renew-after $build $holder $last "the protection of a live image" $tagging_one $tag_need)
	}
	print $"node: (stamp) the prune protected the live images: ($tagged) of ($used | length) tagged, (seconds-since $tagging) s"
	renew-after $build $holder $last "the protection of the live images" $tagging --force | ignore
	if (held $build) {
		print $"node: (stamp) the node's registry clean-up is held \(build.registry.collect is not \"on\"\): no keep tag is deleted"
		return
	}
	let sweeping = (date now)
	mut deleted = 0
	let catalog = (http get --max-time 30sec $"http://($registry)/v2/_catalog?n=1000" | get repositories)
	mut swept = $sweeping
	for repo in $catalog {
		renew-after $build $holder $swept "the sweep of the keep tags so far" $swept $delete_need --force | ignore
		$swept = (date now)
		let tags = (tag-list $registry $repo)
		let kept = ($used | where repo == $repo | each {|it| keep-tag $it.digest })
		for t in ($tags | where {|t| ($t starts-with "keep-") and not ($t in $kept) }) {
			# The lease is renewed before each delete, the last included, with the delete's own time (its 30 s bound and a margin) left on the
			# renewed hold after the acknowledgement, and a delete is bounded (30 s): a
			# repository of many tags, or a slow registry, never carries the snapshot past the lock's hold, where a release admitted
			# meanwhile may have tagged a rollback image this snapshot does not know. A lapsed lock stops the prune here.
			renew-after $build $holder $swept $"the listing or the delete before ($t)" $swept $delete_need --force | ignore
			$swept = (date now)
			# a delete that timed out or failed may still be applied by the registry: the lock is kept to expire, not released under it
			try { http delete --max-time 30sec $"http://($registry)/v2/($repo)/manifests/($t)" | ignore } catch {|e| error make {msg: $"($keep_marker) the delete of ($repo):($t) did not complete, and may still be applied, so the lock is kept until it expires: ($e.msg)"} }
			$deleted += 1
		}
	}
	print $"node: (stamp) the prune swept the keep tags: ($catalog | length) repositories, ($deleted) deleted, (seconds-since $sweeping) s"
}

# The lock renewed after `step`, which began at `began`: strictly (a lock that is no longer this collector's, one past its hold, and one that
# cannot be renewed all stop the prune), with `need` left of its new hold. Only when `last`, the latest renewal, is a renewal period
# (`renew-seconds`) old, or with `--force`. A renewal that fails says which step it follows and how long that step took, so a step that outlasts the
# hold is named. Answers the time of the latest renewal.
def renew-after [build: record, holder: string, last: datetime, step: string, began: datetime, need: duration = 0sec, --force]: nothing -> datetime {
	if not $force and ((date now) - $last) < (renew-seconds) { return $last }
	# The hold runs from the renewTime lock-renew writes, which it takes before its patch is sent: the time kept is taken before the call too,
	# so a slow acknowledgement never makes a renewal that is due look recent.
	let at = (date now)
	try { lock-renew $build $holder --strict --need $need } catch {|e|
		# The step comes first, since what a release records is the start of this message; the marker of a lock kept on purpose stays the very first.
		let kept = ($e.msg | str starts-with $keep_marker)
		let why = if $kept { $e.msg | str substring ($keep_marker | str length).. | str trim } else { $e.msg }
		error make {msg: $"(if $kept { $keep_marker + ' ' } else { '' })after ($step), which took (seconds-since $began) s \(last renewed (seconds-since $last) s ago\): ($why)"}
	}
	$at
}

# Whole seconds since `t`.
def seconds-since [t: datetime]: nothing -> int { ((date now) - $t) // 1sec }

# The blob descriptor cache the registry serves with (storage.cache.blobdescriptor): the deployment's env
# override, else the config the image runs on. `none` when it is disabled. Reads only.
export def blob-cache [build: record]: nothing -> string {
	let ns = $build.registry.namespace
	let target = $"deploy/($build.registry.deployment)"
	let vars = (kubectl-out get deployment $build.registry.deployment -n $ns -o json | from json | get spec.template.spec.containers.0.env? | default [])
	let set = ($vars | where name == "REGISTRY_STORAGE_CACHE_BLOBDESCRIPTOR" | get -o value.0)
	if ($set | is-not-empty) { return $set }
	let config = (kubectl-out exec -n $ns $target -- cat /etc/distribution/config.yml)
	$config | parse --regex '(?m)^\s*blobdescriptor:\s*(?<v>\S+)' | get -o v.0 | default "none"
}

# Garbage collection of the registry, then its restart when it caches blob descriptors: the cache keeps
# answering "this layer exists" for a blob the collector deleted, and a push that reuses it would then
# point at nothing. It runs under the collector's lock and only while no other release holds a lease (a
# release's lease spans its push), so a collection never meets a release's layers uploaded and not yet
# published; a push outside the leases (an open upload) is still checked for.
export def collect [build: record, own: string = ""]: nothing -> string {
	let ns = $build.registry.namespace
	let target = $"deploy/($build.registry.deployment)"
	with-lock $build {|holder|
		let others = (other-releases $build $holder $own)
		if ($others | is-not-empty) {
			print $"node: (stamp) the node's registry has releases in flight \(($others | get name | str join ', ')\): its garbage collection waits for the next release"
			"releases are in flight"
		} else {
			# no registry address: nothing is deleted by digest first, and the flagless collection alone is safe
			collect-locked "" $build $ns $target $holder
		}
	}
}

# `body` run under the collector's lock, given the lock's holder identity to renew it with (lock-renew) between its phases: only one collector at a time, and (the body checks) only while no other release
# holds a lease: the collector takes the lock first and then looks for leases, a release takes its lease first and then
# looks for the lock, so one of them always sees the other. Answers the body's result, or "another release is collecting"
# when the lock is held. A failure of the lock's release is never hidden: it joins the body's error, or, when the body
# succeeded, fails the call saying the work was done.
def with-lock [build: record, body: closure, --holder: string = ""]: nothing -> string {
	let holder = (lock-take $build $holder)
	if ($holder | is-empty) {
		print $"node: (stamp) another release is collecting the node's registry: its maintenance waits for the next release"
		return "another release is collecting"
	}
	let outcome = (try { {ok: (do $body $holder)} } catch {|e| {err: $e.msg} })
	# A body that could not confirm its garbage collection ended leaves the lock to expire (and the in-pod watchdog to stop it): a
	# lock deleted under a collection that still runs admits a push the collection can sweep.
	let keep = (lock-kept ($outcome | get -o err | default ""))
	let released = if $keep { null } else { try { lock-release $build $holder; null } catch {|e| $e.msg } }
	if ($outcome | get -o err) != null {
		let why = ($outcome | get err)
		let msg = if $released != null { $"($why); the lock was not released either: ($released)" } else { $why }
		error make {msg: $msg}
	}
	if $released != null { error make {msg: $"the maintenance ran \(($outcome.ok | default 'done')\), but the lock was not released: ($released)"} }
	$outcome.ok
}

# Leases and the lock are coordination.k8s.io Leases of the registry's namespace: the holder's name in
# `spec.holderIdentity`, its last renewal in `spec.renewTime` (written by the writer's own clock, and read against the
# reader's: the engines, on a Mac or a Linux runner or builder pod, agree to within seconds. The 30 s renewal margin is the allowance for their difference before a patch
# and for a patch that fails; a patch that succeeds is accepted up to the full hold), which is what a lease's or the lock's age is read from, and the API server's `resourceVersion`, which a
# takeover of a stale lock is made against.

export def micro-now []: nothing -> string { micro-at (date now) }

def micro-at [t: datetime]: nothing -> string { $t | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%S%.6fZ" }

def lease-object [name: string, ns: string, holder: string, labelled: bool, seconds: int]: nothing -> record {
	{
		apiVersion: "coordination.k8s.io/v1", kind: "Lease"
		metadata: ({name: $name, namespace: $ns} | merge (if $labelled { {labels: {($lease_label): "true"}} } else { {} }))
		spec: {holderIdentity: $holder, leaseDurationSeconds: $seconds, renewTime: (micro-now)}
	}
}

# How long a Lease holds without a renewal, as its writer stated it (an older collector's lock says 3600 and is never renewed):
# a Lease that states none holds for the longest hold there is.
def lease-hold [item: record]: nothing -> int { $item | get -o spec.leaseDurationSeconds | default $hold_seconds }

# When a Lease's hold ends: its last renewal (its creation when it never was) plus the hold it states.
def lease-deadline [item: record]: nothing -> datetime {
	let at = ($item | get -o spec.renewTime | default ($item | get -o metadata.creationTimestamp | default ""))
	if ($at | is-empty) { return (date now) }
	($at | into datetime) + ((lease-hold $item) * 1sec)
}

# Seconds since a Lease was last renewed (its creation when it never was).
export def lease-age [item: record]: nothing -> int {
	let at = ($item | get -o spec.renewTime | default ($item | get -o metadata.creationTimestamp | default ""))
	if ($at | is-empty) { return $hold_seconds }
	((date now) - ($at | into datetime)) | into int | $in / 1_000_000_000 | into int
}

# The releases other than `own` that hold a lease, looked for under the lock: the look is renewed after, naming itself, so a slow list is not
# blamed on the step that follows it.
def other-releases [build: record, holder: string, own: string]: nothing -> list<record<name: string, age: int>> {
	let looking = (date now)
	let others = (leases $build | where {|l| $l.name != $own })
	renew-after $build $holder $looking "the look for other releases" $looking | ignore
	$others
}

# The registry's namespace's leases that are releases', with their age: {name, age}, the stale ones left out.
def leases [build: record]: nothing -> list<record<name: string, age: int>> {
	let ns = $build.registry.namespace
	let r = (kubectl-out get leases -n $ns -l $lease_label -o json | from json)
	$r.items | each {|l| {name: $l.metadata.name, age: (lease-age $l)} } | where age < $hold_seconds
}

# A Lease by name, or null when it does not exist (a failed read is an error).
export def lease-get [ns: string, name: string]: nothing -> any {
	let r = (kubectl-out get lease $name -n $ns --ignore-not-found -o json --request-timeout=20s)
	if ($r | str trim | is-empty) { null } else { $r | from json }
}

export def kubectl-stdin [verb: string, object: record]: nothing -> record {
	$object | to json | ^kubectl $verb -f - | complete
}

# A collector's name, the lock's `spec.holderIdentity`.
export def collector-name []: nothing -> string { $"collector-(random chars --length 8 | str lowercase)" }

# Whether an error says the lock was kept on purpose: the work it guards may still be running, so only its hold ending frees it.
export def lock-kept [why: string]: nothing -> bool { $why | str starts-with $keep_marker }

# The collector's lock, as its holder's identity (`named`, else a new one each call): "" when another's fresh one is held. A stale one is
# replaced against the resourceVersion read, so a lock renewed or taken over in between wins and this call gets "".
def lock-take [build: record, named: string = ""]: nothing -> any {
	let ns = $build.registry.namespace
	if ($named | is-not-empty) and not ($named =~ '^collector-[a-z0-9]{8}$') { error make {msg: "the collector's name is not one collector-name makes"} }
	let holder = if ($named | is-empty) { collector-name } else { $named }
	let made = (kubectl-stdin create (lease-object $lock_name $ns $holder false $lock_hold_seconds))
	if $made.exit_code == 0 { return $holder }
	if not ($made.stderr =~ "AlreadyExists") { error make {msg: $"taking the registry's collection lock failed: ($made.stderr | str trim)"} }
	let held = (lease-get $ns $lock_name)
	if $held == null { return (lock-take $build $named) }
	if (lease-age $held) < (lease-hold $held) { return "" }
	let mine = (lease-object $lock_name $ns $holder false $lock_hold_seconds | upsert metadata.resourceVersion $held.metadata.resourceVersion)
	let swapped = (kubectl-stdin replace $mine)
	if $swapped.exit_code == 0 { return $holder }
	if $swapped.stderr =~ "Conflict" { return "" }
	error make {msg: $"taking over the registry's stale collection lock failed: ($swapped.stderr | str trim)"}
}

# The lock renewed by its holder, against the resourceVersion just read: between the phases of the work it guards, so a live
# collector's lock never ages past its hold however long the work runs. An error when the lock is no longer this collector's
# (taken over as a dead one's, or gone), so the work stops before it deletes anything more. A read or a patch that fails
# otherwise is a warning: the hold is the margin, and the next phase renews again. With `--strict` (right before the garbage
# collection and the restart, which a release's push must never meet) any failure is an error: the lock is not known fresh.
export def lock-renew [build: record, holder: string, --strict, --need: duration = 0sec] {
	let ns = $build.registry.namespace
	let read = (try { {ok: true, lock: (lease-get $ns $lock_name)} } catch {|e| {ok: false, lock: null, msg: $e.msg} })
	if not $read.ok {
		if $strict { error make {msg: $"the registry's collection lock was not read to renew it, so the collection stops: ($read.msg)"} }
		print -e $"node: (stamp) warning: the registry's collection lock was not read to renew it: ($read.msg)"
		return
	}
	let l = $read.lock
	let lost = {|| error make {msg: "this collector no longer holds the registry's collection lock (another took it over as a dead one's): the collection stops before it deletes anything more"} }
	if $l == null or ($l | get -o spec.holderIdentity) != $holder { do $lost }
	# A lock past its own hold was open to a release's admission, which does not touch it: renewing it would only look like
	# ownership, and what the collector read before (the leases, the protected images) is stale. It stops; the next run starts over.
	let hold = (lease-hold $l)
	let margin = ([$renew_margin ($hold // 2)] | math min)
	if (lease-age $l) >= ($hold - $margin) { error make {msg: $"this collector no longer holds the registry's collection lock \(its hold of ($hold) s ran out, or is within ($margin) s of it, before it was renewed, so a release may have been admitted\): the collection stops before it deletes anything more, and the next run starts over with a fresh lock"} }
	# The previous hold's end, kept to check against after the patch: a patch that stalls past it can succeed over a release admitted
	# meanwhile (admission only reads the lock, so its resourceVersion still matches), and is not an ownership.
	let deadline = (lease-deadline $l)
	# The renewed hold starts at the renewTime written, before the patch is sent: a slow acknowledgement eats into it, so what is left
	# of it is checked after the acknowledgement against what the next step (`--need`) takes.
	let at = (date now)
	let renewed_end = $at + ($lock_hold_seconds * 1sec)
	let patch = {metadata: {resourceVersion: $l.metadata.resourceVersion}, spec: {renewTime: (micro-at $at), leaseDurationSeconds: $lock_hold_seconds}}
	let r = (^kubectl patch lease $lock_name -n $ns --type merge -p ($patch | to json --raw) --request-timeout=20s | complete)
	if $r.exit_code == 0 and ($renewed_end - (date now)) < $need { error make {msg: $"the registry's collection lock was renewed too late to cover the next step \(under ($need) of its new hold left after the acknowledgement\): the collection stops before it deletes or restarts anything more, and the next run starts over"} }
	if $r.exit_code == 0 and (date now) >= $deadline { error make {msg: $"this collector no longer holds the registry's collection lock \(its renewal came back after the previous hold of ($hold) s had ended, so a release may have been admitted\): the collection stops before it deletes anything more, and the next run starts over with a fresh lock"} }
	if $r.exit_code != 0 and ($r.stderr =~ "Conflict") { do $lost }
	if $r.exit_code != 0 and $strict { error make {msg: $"the registry's collection lock was not renewed, so the collection stops: ($r.stderr | str trim)"} }
	if $r.exit_code != 0 { print -e $"node: (stamp) warning: the registry's collection lock was not renewed: ($r.stderr | str trim)" }
}

# The lock released, only when it is still this collector's, and deleted against the uid and resourceVersion just read: a
# lock taken over between the read and the delete is another collector's now, and the delete is refused (409), not done.
# A failed read, and any other failed delete, are errors: a lock left behind blocks the node's releases until its hold runs out.
# Exported for a caller that frees the lock of a prune that failed, except one kept on purpose (`lock-kept`): a lock that is gone or
# another's is left alone, so it is safe to ask twice.
export def lock-release [build: record, holder: string] {
	let ns = $build.registry.namespace
	let held = (lease-get $ns $lock_name)
	if $held == null or ($held | get -o spec.holderIdentity) != $holder { return }
	let options = {kind: "DeleteOptions", apiVersion: "v1", preconditions: {uid: $held.metadata.uid, resourceVersion: $held.metadata.resourceVersion}}
	let path = $"/apis/coordination.k8s.io/v1/namespaces/($ns)/leases/($lock_name)"
	let r = ($options | to json | ^kubectl delete --raw $path -f - --request-timeout=20s | complete)
	if $r.exit_code != 0 and ($r.stderr =~ "Conflict") { print -e $"node: (stamp) warning: the collection lock changed hands before this collector deleted it: left to its new holder" }
	if $r.exit_code != 0 and not ($r.stderr =~ "Conflict|NotFound") { error make {msg: $"deleting the registry's collection lock failed: ($r.stderr | str trim)"} }
}

# A release's lease on the registry, taken before it pushes: its own Lease (labelled in the one call that makes it), then a
# look for the collector's lock, waited out and else a failure, since a push under a collection could lose its layers. Releases of
# different apps run in parallel on the node, so another app's collection can begin after this release started: the wait is as long as
# a collection may run (`gc_max`, 3600 s, which the renewer stops it at) plus the lock's hold (600 s) and a margin for the work the collector does before its collection (600 s), so a live collector
# does not fail a release, and a dead one is taken over at the hold's end. The wait (4800 s, 80 min) allows 600 s for that work, which renews the lock between its steps and can take longer on a busy node: a prune that outlasts the 80 minutes makes a waiting release fail cleanly, and the wait is not lengthened for it. The release's own lease is renewed every minute of the
# wait and before it returns, so a wait past its hold never leaves the release unseen by a collector that takes the lock next.
export def lease-acquire [build: record, app: string, namespace: string, --wait: int = 4800]: nothing -> string {
	let ns = $build.registry.namespace
	let name = $"registry-lease-($namespace)-(random chars --length 6 | str lowercase)"
	let made = (kubectl-stdin create (lease-object $name $ns $name true $hold_seconds))
	if $made.exit_code != 0 { error make {msg: $"taking the registry lease ($name) failed: ($made.stderr | str trim)"} }
	mut waited = 0
	loop {
		let lock = (try { lease-get $ns $lock_name } catch {|e| release-and-fail $build $name $e.msg })
		if $lock == null or (lease-age $lock) >= (lease-hold $lock) { if $waited > 0 { renew-or-release $build $name }; break }
		if $waited >= $wait {
			release-and-fail $build $name $"the node's registry is being collected and still was after ($wait) s: retry the release"
		}
		sleep 5sec
		$waited += 5
		if ($waited mod 60) == 0 { renew-or-release $build $name }
	}
	$name
}

# The release's lease renewed while it waits; a failure that goes on deletes it first, as the wait's other failures do: a lease left behind blocks the collection for its whole hold.
def renew-or-release [build: record, name: string] {
	try { lease-renew-tries $build $name } catch {|e| release-and-fail $build $name $e.msg }
}

# The lease deleted and the error `why` raised; a delete that fails too is said beside it, never in its place.
def release-and-fail [build: record, name: string, why: string] {
	let gone = (try { lease-release $build $name; null } catch {|e| $e.msg })
	error make {msg: (if $gone == null { $why } else { $"($why); the registry lease ($name) was not deleted either: ($gone)" })}
}

# The longest a renewal can take between writing its renewTime and answering: `kubectl patch` makes two requests of up to 20 s each. What a batch starts with is the hold
# less this, and a renewal is refused within `renew_margin` of the hold's end.
export const renew_worst = 40

# Whether a batch that runs `limit` still ends inside the hold, with the renewal before it at its worst and the margin of the next one left.
export def batch-fits [limit: duration]: nothing -> bool {
	(($limit / 1sec) + $renew_worst + $renew_margin) < $hold_seconds
}

# The lease renewed: before each batch of the build and each retry of one, after the push and after each long phase, so a release that outlives
# the hour is not taken for dead. Only a lease that is still this release's is renewed, against the resourceVersion just read: one that is gone, that
# another holder has taken, or whose hold has run out (a collector may have been admitted since: it ignores a lease past its hold) is never
# written again, as a renewal would only make it look held, and the release stops with the reason. A read that fails is an error too; the caller
# decides whether that is a warning.
export def lease-renew [build: record, name: string] {
	let ns = $build.registry.namespace
	let l = (lease-get $ns $name)
	if $l == null { error make {msg: $"the registry lease ($name) no longer exists \(deleted, or never made\), so it is not renewed: this release no longer holds the registry"} }
	let holder = ($l | get -o spec.holderIdentity)
	if $holder != $name { error make {msg: $"the registry lease ($name) is held by another now \(($holder | default 'no holder')\), so it is not renewed: this release no longer holds the registry"} }
	let hold = (lease-hold $l)
	let margin = ([$renew_margin ($hold // 2)] | math min)
	if (lease-age $l) >= ($hold - $margin) { error make {msg: $"the registry lease ($name) was last renewed (lease-age $l) s ago and its hold of ($hold) s is out or within ($margin) s of it, so it is not renewed: a collection may have begun since, and this release no longer holds the registry"} }
	let patch = {metadata: {resourceVersion: $l.metadata.resourceVersion}, spec: {renewTime: (micro-now)}}
	# The hold the read lease had ends here: a renewal that comes back after it (kubectl patch makes two requests of 20 s each, more than the margin)
	# may have been admitted over by a collector, so it counts as lost and is not tried again.
	let deadline = (lease-deadline $l)
	let r = (^kubectl patch lease $name -n $ns --type merge -p ($patch | to json --raw) --request-timeout=20s | complete)
	# A patch that failed this late may still land: sent before the hold's end, it can reach the server after it, when a collector may have been admitted, and a
	# next try would read it as fresh and renew it. Within the margin of the hold's end a failed patch is a lost lease, not tried again.
	if $r.exit_code != 0 and (date now) >= ($deadline - ($margin * 1sec)) { error make {msg: $"the registry lease ($name) was not renewed and its hold of ($hold) s is out or within ($margin) s of it, so the patch may still land after it: a collection may have begun, and this release no longer holds the registry: ($r.stderr | str trim)"} }
	# A conflict is not a lost lease: this release's own earlier patch, timed out at the client, may have landed after the read. The next try reads the lease
	# again, and refuses it if it is really another's.
	if $r.exit_code != 0 and ($r.stderr =~ "Conflict") { error make {msg: $"the registry lease ($name) changed between its read and its renewal: ($r.stderr | str trim)"} }
	if $r.exit_code != 0 { error make {msg: $"kubectl patch lease ($name): ($r.stderr | str trim)"} }
	if (date now) >= $deadline { error make {msg: $"the registry lease ($name) was renewed after its previous hold of ($hold) s had ended, so a collection may have begun: this release no longer holds the registry"} }
}

# The lease renewed where a failure stops the release (before a batch is built, before anything is live): a blip of the API is not the lease's end, so
# three attempts, a second and two apart. None after a NotFound or a lease that is no longer this release's (gone, another's, or past its hold:
# `lease-renew` says "no longer holds the registry"; a retry cannot bring it back, and nothing is written). Fails with the last attempt's error.
export def lease-renew-tries [build: record, name: string] {
	mut last = ""
	for attempt in 1..3 {
		let r = (try { lease-renew $build $name; null } catch {|e| $e.msg | default "unknown error" })
		if $r == null { return }
		$last = $r
		if ($r =~ "NotFound|no longer holds the registry") or $attempt == 3 { break }
		print -e $"node: (stamp) the registry lease ($name) was not renewed \(attempt ($attempt) of 3\), trying again: ($r)"
		sleep ($attempt * 1sec)
	}
	error make {msg: $last}
}

# The release's own lease deleted, by name.
export def lease-release [build: record, name: string] {
	kubectl-out delete lease $name -n $build.registry.namespace --ignore-not-found --request-timeout=20s | ignore
}

# The registry restarted and waited for: its in-memory blob descriptor cache starts empty. A rollout that does not finish in 120 s
# fails the release with the lock released: the registry may still be rolling when the next release takes its lease (a window: that
# release's first request meets a pod that is not ready, and its own check fails clearly, never a rollout of broken images).
export def restart [build: record] {
	let target = $"deploy/($build.registry.deployment)"
	# A restart that fails (its request timed out, its rollout wait ran out) may still be applied or go on rolling: whoever holds the
	# lock keeps it to expire (the restart's need left it at least that long), not released under a rollout that cuts a push.
	try {
		kubectl-out rollout restart -n $build.registry.namespace $target --request-timeout=30s | ignore
		kubectl-out rollout status -n $build.registry.namespace $target --timeout=120s | ignore
	} catch {|e| error make {msg: $"($keep_marker) the registry's restart did not finish, so its lock is kept until it expires: ($e.msg)"} }
	# the cache is empty now: no restart is owed (a failure to clear only costs one more restart)
	^kubectl annotate deployment $build.registry.deployment -n $build.registry.namespace $"($pending_key)-" --request-timeout=30s | complete | ignore
}

# Whether a collection left the registry's restart owed.
def restart-pending [build: record]: nothing -> bool {
	let d = (kubectl-out get deployment $build.registry.deployment -n $build.registry.namespace -o json | from json)
	($d | get -o metadata.annotations | default {} | get -o $pending_key) != null
}

# The renewer's period: 60 s, or a test's (PRONTO_TEST_REGISTRY_RENEW_SECONDS, a whole number of seconds).
def renew-seconds []: nothing -> duration {
	let raw = ($env | get -o PRONTO_TEST_REGISTRY_RENEW_SECONDS | default "60" | into string)
	if not ($raw =~ '^[1-9][0-9]*$') { error make {msg: $"PRONTO_TEST_REGISTRY_RENEW_SECONDS is '($raw)': a whole number of seconds, 1 or more"} }
	($raw | into int) * 1sec
}

# What runs in the registry's pod as this collector's garbage collection, read from /proc/<pid>/environ (NUL-separated, so tr makes
# lines of it: busybox's grep reads a C string). The watchdog's shell carries `PRONTO_GC_HOLDER=<holder>` and the collection itself,
# its child, also `PRONTO_GC_CHILD=<holder>`: `kill` and `kill9` signal only the child (the watchdog must outlive it, to see it go and to
# stop it if a signal is late), and `count` counts either, failing while any remains. `kill` fails when it signalled none.
def gc-procs [ns: string, target: string, holder: string, action: string]: nothing -> record {
	let mark = if $action == "count" { "PRONTO_GC_(HOLDER|CHILD)" } else { "PRONTO_GC_CHILD" }
	let tail = match $action { "kill" => 'kill ${p#/proc/} && n=$((n+1))', "kill9" => 'kill -9 ${p#/proc/} && n=$((n+1))', _ => 'n=$((n+1))' }
	let test = if $action == "count" { 'test $n -eq 0' } else { 'test $n -gt 0' }
	let script = (r#'n=0; for p in /proc/[0-9]*; do if tr '\0' '\n' < $p/environ 2>/dev/null | grep -qxE "@MARK@=@HOLDER@"; then @TAIL@; fi; done; @TEST@'# | str replace "@MARK@" $mark | str replace "@HOLDER@" $holder | str replace "@TAIL@" $tail | str replace "@TEST@" $test)
	let r = (^kubectl exec -n $ns $target --request-timeout=20s -- sh -c $script | complete)
	# a pod that is not there runs nothing: nothing of the collection is left in it
	if $r.exit_code != 0 and ($r.stderr =~ "NotFound") { return {stdout: "", stderr: $r.stderr, exit_code: (if $action == "count" { 0 } else { 1 })} }
	$r
}

def kill-gc [ns: string, target: string, holder: string]: nothing -> record { gc-procs $ns $target $holder "kill" }

# The registry's pod, by name, resolved once: the collection, its stamps, the kill and the count must all reach the same pod, and a
# `deploy/<name>` target resolves a pod on every call. The name comes from the API (the Deployment's selector), never from the pod's
# `hostname`: the node's registry runs on the host's network, where the hostname is the node's, not a pod's (`pod/<node>`
# was NotFound, the clock was never read, and every release ended "maintenance failed"). Exactly one pod, running and not terminating:
# with two (a rollout), which one collects is a guess, so the collection waits for the next release.
def registry-pod [ns: string, target: string]: nothing -> string {
	let name = ($target | str replace "deploy/" "")
	let labels = (kubectl-out get deployment $name -n $ns -o json | from json | get -o spec.selector.matchLabels | default {})
	if ($labels | is-empty) { error make {msg: $"the registry's Deployment ($name) names no pod selector, so its pod cannot be found"} }
	let selector = ($labels | transpose k v | each {|l| $"($l.k)=($l.v)" } | str join ",")
	let pods = (kubectl-out get pods -n $ns -l $selector -o json | from json | get -o items | default []
		| where {|p| ($p | get -o metadata.deletionTimestamp) == null and (($p | get -o status.phase | default "Running") == "Running") })
	if ($pods | length) != 1 { error make {msg: $"the registry has ($pods | length) running pods for ($selector), not one: the collection does not start"} }
	$"pod/($pods | first | get metadata.name)"
}

# The shell that writes a stamp: the pod's clock less `elapsed` seconds (how long ago the renewal it stands for was made), atomically.
export def stamp-command [file: string, epoch: int]: nothing -> string {
	$"cur=$\(cat ($file) 2>/dev/null || echo 0\); if [ ($epoch) -gt $cur ]; then echo ($epoch) > ($file).tmp.$$ && mv ($file).tmp.$$ ($file); fi"
}

# The pod's clock, in epoch seconds, or null when it cannot be read: sampled before a renewal, so the stamp it later dates is a time
# the renewal had not yet begun (the delivery of any command to the pod, however late, never moves a deadline forward).
def pod-clock [ns: string, pod: string]: nothing -> any {
	let r = (^kubectl exec -n $ns $pod --request-timeout=20s -- date +%s | complete)
	if $r.exit_code == 0 and ($r.stdout | str trim) =~ '^[0-9]+$' { $r.stdout | str trim | into int } else { null }
}

# Where the in-pod watchdog reads the collector's last confirmed renewal (epoch seconds, the pod's clock).
def gc-stamp-file [holder: string]: nothing -> string { $"/tmp/gc-renewed-($holder)" }

# The garbage collection's script, run in the pod. It starts only if the stamp file (written before it, by a command of its own: the
# pod's clock sampled before the renewal that confirmed the lock) is at most `deadline` seconds old, and never rewrites it: the stamp
# is the renewer's, so a late start cannot replace a newer confirmed renewal with an older one. The collection runs in the background
# with `PRONTO_GC_CHILD=<holder>` of its own, and a watchdog that kills it once the stamp is older than `deadline` seconds. A collector
# that loses the API (no renewal, no kill) still has its collection stopped before its lock can be admitted over; and a start delivered
# late is refused by that same age, which the lock's hold outlives. Every end prints `pronto-gc-done rc=<n>` last: a collector that does
# not read it knows nothing of how this ended. Exits 2 when it was not started and 143 when the watchdog stopped it.
export def gc-script [file: string, deadline: int]: nothing -> string {
	r#'f=@FILE@
fin() { echo "pronto-gc-done rc=$1"; exit $1; }
last=$(cat $f 2>/dev/null || echo 0)
if [ $(( $(date +%s) - last )) -gt @DEADLINE@ ]; then echo "garbage collection not started: its lock was last confirmed more than @DEADLINE@ s ago" >&2; fin 2; fi
PRONTO_GC_CHILD="$PRONTO_GC_HOLDER" registry garbage-collect /etc/distribution/config.yml &
gc=$!
while kill -0 $gc 2>/dev/null; do
  last=$(cat $f 2>/dev/null || echo 0)
  if [ $(( $(date +%s) - last )) -gt @DEADLINE@ ]; then
    kill $gc; i=0
    while kill -0 $gc 2>/dev/null && [ $i -lt 5 ]; do sleep 1; i=$((i+1)); done
    kill -9 $gc 2>/dev/null; wait $gc 2>/dev/null; rm -f $f
    echo "garbage collection stopped by its watchdog: no confirmed lock renewal for @DEADLINE@ s" >&2
    fin 143
  fi
  sleep 2
done
wait $gc; rc=$?; rm -f $f; fin $rc'# | str replace -a "@FILE@" $file | str replace -a "@DEADLINE@" ($deadline | into string)
}

# The registry restarted when it can be, for the release that holds `own` as its lease: only while the blob descriptor cache is
# on (else a restart brings nothing back), and, under the collector's lock, only while no other release holds a lease (a restart
# cuts the pushes in flight, so one release's restart never lands on another's bake, and two releases never both restart).
# A push that holds no lease (an older fork's release) is seen only as an open upload, so one open refuses the restart too.
# Answers "" when it restarted, else why it did not.
export def restart-alone [build: record, own: string = ""]: nothing -> string {
	let target = $"deploy/($build.registry.deployment)"
	let cache = (blob-cache $build)
	if $cache in ["none" "disabled"] { return $"its blob descriptor cache is ($cache), so a restart would not bring the images back" }
	with-lock $build {|holder|
		let others = (leases $build | where {|l| $l.name != $own })
		if ($others | is-not-empty) {
			$"other releases are in flight \(($others | get name | str join ', ')\), and a restart would cut their pushes: release again once they end"
		} else {
			let uploads = (open-upload $build.registry.namespace $target)
			if ($uploads | is-not-empty) {
				"an upload is open (a push outside the leases), and a restart would cut it: release again once it ends"
			} else {
				lock-renew $build $holder --strict --need $restart_need
				restart $build
				""
			}
		}
	}
}

# The path of an upload that is open in the registry ("" when none): a push in flight, or a dead one.
def open-upload [ns: string, target: string]: nothing -> string {
	let repos = "/var/lib/registry/docker/registry/v2/repositories"
	kubectl-out exec -n $ns $target -- find $repos -mindepth 1 -maxdepth 4 -path "*/_uploads/*" -print -quit | str trim
}

# One GET of the registry: {status, body}. A curl that fails (a refused or cut-off connection, a body cut short: exit 18, 15 s
# of silence) is an error, never an absence: a registry that is down or broken is not a stale cache.
def probe [url: string]: nothing -> record {
	let r = (^curl -sS --max-time 15 -H $"Accept: ($accept)" -w "\n%{http_code}" $url | complete)
	if $r.exit_code != 0 { error make {msg: $"asking the registry for ($url) failed \(curl exit ($r.exit_code)\): ($r.stderr | str trim)"} }
	let lines = ($r.stdout | lines)
	{status: ($lines | last | str trim), body: ($lines | drop 1 | str join (char nl))}
}

def unexpected [url: string, status: string] {
	error make {msg: $"the registry answered ($status) for ($url) after its push: it is not serving the images just pushed"}
}

# A blob asked its first byte: {exit, status, size, stderr}, size being the bytes that came. The caller reads the exit code: a
# registry on distribution 3.1.2 or older whose descriptor cache still lists a layer the collector deleted answers 206 with a
# Content-Length of 1 and no body (the file reader of a missing file is empty), which curl reports as exit 18 with 0 bytes.
def probe-blob [url: string]: nothing -> record {
	let r = (^curl -sS --max-time 15 -H $"Accept: ($accept)" -o /dev/null -r 0-0 -w "\n%{http_code} %{size_download}" $url | complete)
	let last = ($r.stdout | lines | last 1 | each {|l| $l | str trim | split row " " } | get -o 0 | default [])
	{exit: $r.exit_code, status: ($last | get -o 0 | default ""), size: ($last | get -o 1 | default "0" | into int), stderr: ($r.stderr | str trim)}
}

# What of an image the registry does not serve (404, or a blob that answers with nothing: see probe-blob): the manifest, an index's
# children's, and the config and every layer of each image, read from the manifest's body and each asked for the first byte. A layer
# the collector deleted is still vouched for by a stale descriptor cache, so buildkit skips it and the manifest answers 200 over a
# blob that is gone. Any other answer, and any other curl failure, is an error. 416 is the answer for an empty blob (size 0).
def manifest-gaps [registry: string, repo: string, digest: string]: nothing -> list<record<repo: string, digest: string>> {
	let url = $"http://($registry)/v2/($repo)/manifests/($digest)"
	let m = (probe $url)
	if $m.status == "404" { return [{repo: $repo, digest: $digest}] }
	if $m.status != "200" { unexpected $url $m.status }
	let doc = (try { $m.body | from json } catch { error make {msg: $"the registry's manifest ($url) is not JSON"} })
	let kids = ($doc | get -o manifests | default [] | each {|c| $c.digest })
	# `for` and not `each`: an error raised inside an `each` closure reaches the release's catch as a generic "Eval block failed" message.
	mut gone = []
	for c in $kids { $gone = ($gone | append (manifest-gaps $registry $repo $c)) }
	if ($kids | is-not-empty) { return $gone }
	let blobs = ([($doc | get -o config)] | append ($doc | get -o layers | default []) | compact | each {|d| {digest: $d.digest, size: ($d | get -o size | default (-1))} })
	for b in $blobs {
		let burl = $"http://($registry)/v2/($repo)/blobs/($b.digest)"
		let r = (probe-blob $burl)
		let cut = ($r.exit == 18 and $r.status in ["200" "206"] and $r.size == 0)
		if $r.exit != 0 and not $cut { error make {msg: $"asking the registry for ($burl) failed \(curl exit ($r.exit)\): ($r.stderr)"} }
		if $cut or $r.status == "404" {
			$gone = ($gone | append {repo: $repo, digest: $b.digest})
		} else if $r.status == "416" and $b.size == 0 {
		} else if $r.status not-in ["200" "206"] {
			unexpected $burl $r.status
		}
	}
	$gone
}

# The pushed images (`{repo, digest}`) the registry does not serve whole, as `repo@digest` of what is gone (PRONTO-1868).
export def lost-images [registry: string, images: list<record<repo: string, digest: string>>]: nothing -> list<record<repo: string, digest: string>> {
	mut gone = []
	for i in $images { $gone = ($gone | append (manifest-gaps $registry $i.repo $i.digest)) }
	$gone | uniq
}

# The tags of `repo`. A repository that has revisions and was never tagged answers 404 (NAME_UNKNOWN): it has no tag. Any other answer but 200 is an error.
def tag-list [registry: string, repo: string]: nothing -> list<string> {
	let got = (http get --max-time 30sec --full --allow-errors $"http://($registry)/v2/($repo)/tags/list")
	if $got.status == 404 { return [] }
	if $got.status != 200 { error make {msg: $"the registry answered ($got.status) listing the tags of ($repo), so nothing is deleted"} }
	$got.body | get -o tags | default []
}

# The registry's tags of `repo` and what they reach, as digests: each tag's manifest (a keep- tag too: `protect-live-images` has just written
# one for every image the cluster names) and, for an index, its children, down through indexes of indexes. A manifest the registry cannot
# read stops everything: what a tag reaches is then not known, and nothing may be deleted on a guess.
def reachable [registry: string, repo: string]: nothing -> list<string> {
	mut seen = []
	mut todo = (tag-list $registry $repo)
	while ($todo | is-not-empty) {
		let ref = ($todo | first)
		$todo = ($todo | skip 1)
		let got = (http get --max-time 30sec --raw --full --allow-errors --headers {Accept: $accept} $"http://($registry)/v2/($repo)/manifests/($ref)")
		if $got.status != 200 { error make {msg: $"the registry answered ($got.status) for ($repo)/($ref), so what its tags reach is not known and nothing is deleted"} }
		let digest = if ($ref | str starts-with "sha256:") { $ref } else { $got.headers.response | where name == "docker-content-digest" | get -o value.0 | default "" }
		if ($digest | is-empty) { error make {msg: $"the registry sent no digest for ($repo)/($ref), so what its tags reach is not known and nothing is deleted"} }
		if $digest in $seen { continue }
		$seen = ($seen | append $digest)
		# an index: each child is reached, and a child that is an index itself is read in its turn
		for c in ($got.body | into string | from json | get -o manifests | default []) {
			if ($c.digest in $seen) { continue }
			if ($c | get -o mediaType | default "" | str contains "index") or ($c | get -o mediaType | default "" | str contains "manifest.list") { $todo = ($todo | append $c.digest) } else { $seen = ($seen | append $c.digest) }
		}
	}
	$seen
}

# Every revision a repository's own tags do not reach deleted by digest, repository by repository, before the collection, which then runs
# without --delete-untagged. The collection with that flag keeps such a revision when another repository marks its digest, and then, if
# its repository is visited first, still removes the layer links the revision needs: the revision answers and its layers do not. Without the
# flag every revision that is left is marked at its own repository's visit, so its links stay, in any order of repositories. This protects only
# once every engine that collects is this one: an older engine's `--delete-untagged` can still make such a revision of one a later release leaves untagged.
# The revisions come from one `find` in the pod, the tags and manifests from the registry's API (the reach of every repository is read first,
# so a manifest that cannot be read stops the step before it deletes anything). Deletes are bounded and idempotent (a revision already gone
# answers 404), and any partial state is safe for the collection that follows, which marks what remains. Needs `storage.delete.enabled`, asked of
# the registry before the first delete. Answers the time of the last renewal of the lock.
def delete-unreachable [registry: string, build: record, ns: string, target: string, holder: string, last: datetime]: nothing -> datetime {
	mut last = $last
	let repos = "/var/lib/registry/docker/registry/v2/repositories"
	let listing = (date now)
	let r = (^kubectl exec -n $ns $target --request-timeout=60s -- find $repos -path "*/_manifests/revisions/sha256/*" -name link -type f | complete)
	if $r.exit_code != 0 { error make {msg: $"listing the registry's revisions failed: ($r.stderr | str trim)"} }
	$last = (renew-after $build $holder $last "the listing of the registry's revisions" $listing)
	let revisions = ($r.stdout | lines | parse --regex '/repositories/(?<repo>.+)/_manifests/revisions/sha256/(?<hex>[0-9a-f]{64})/link$' | each {|x| {repo: $x.repo, digest: $"sha256:($x.hex)"} })
	let reading = (date now)
	mut doomed = []
	for repo in ($revisions | get repo | uniq) {
		let reach = (reachable $registry $repo)
		$doomed = ($doomed | append ($revisions | where repo == $repo | where {|x| $x.digest not-in $reach }))
		$last = (renew-after $build $holder $last $"the read of what the tags of ($repo) reach" $reading)
	}
	print $"node: (stamp) the prune read what the tags of ($revisions | get repo | uniq | length) repositories reach: ($revisions | length) revisions, ($doomed | length) to delete, (seconds-since $reading) s"
	if ($doomed | is-empty) { return $last }
	# one delete of a digest no repository has answers 404 when the registry may delete, 405 when it may not
	let probe = (http delete --max-time 30sec --full --allow-errors $"http://($registry)/v2/($doomed.0.repo)/manifests/sha256:('0' | fill -c '0' -w 64)" | get status)
	if $probe == 405 { error make {msg: "the registry does not allow deleting a manifest (storage.delete.enabled is off), so the revisions no tag reaches are not deleted and nothing is collected"} }
	if $probe != 404 { error make {msg: $"the registry answered ($probe) to a test delete, so the revisions no tag reaches are not deleted and nothing is collected"} }
	let sweeping = (date now)
	mut swept = $sweeping
	mut deleted = 0
	for d in $doomed {
		# the lock is renewed before each delete, as before each keep tag delete: a lock that is lost or refused stops the step before the next one
		$last = (renew-after $build $holder $swept $"the delete of ($d.repo)@($d.digest)" $swept $delete_need --force)
		$swept = (date now)
		let got = (try { http delete --max-time 30sec --full --allow-errors $"http://($registry)/v2/($d.repo)/manifests/($d.digest)" } catch {|e| error make {msg: $"($keep_marker) the delete of ($d.repo)@($d.digest) did not complete, and may still be applied, so the lock is kept until it expires: ($e.msg)"} })
		# 404: already gone (an earlier run stopped halfway), or a revision link whose blob is not there
		if $got.status in [200 202] { $deleted += 1 } else if $got.status != 404 { error make {msg: $"the registry answered ($got.status) deleting ($d.repo)@($d.digest), so the step stops and nothing is collected; the next prune goes on"} }
	}
	print $"node: (stamp) the prune deleted ($deleted) revisions no tag of their repository reaches, (seconds-since $sweeping) s"
	$last
}

# The collection itself, under the lock and with no other lease, the lock renewed before the garbage collection, every minute
# while it runs (one `registry garbage-collect` is the longest step, and its length grows with the registry), and before the restart.
def collect-locked [registry: string, build: record, ns: string, target: string, holder: string]: nothing -> string {
	# The hold comes first: nothing below it runs while the clean-up is held, not the scan for uploads, not the restart an earlier
	# collection owes (its mark stays on the Deployment). The answer is a reason, so the release records the collection as deferred
	# (`pending`), which the node's cd job accepts and retries without failing a release.
	if (held $build) {
		let du = (^kubectl exec -n $ns $target --request-timeout=20s -- du -sh /var/lib/registry | complete)
		let size = if $du.exit_code == 0 { $"the registry holds ($du.stdout | split row "\t" | first)" } else { "its size was not read" }
		let why = $"the clean-up is held \(build.registry.collect is not \"on\"\), so nothing is collected or deleted: ($size)"
		print $"node: (stamp) the node's registry: ($why); the release goes on"
		return $why
	}
	# `find` itself is checked (no pipe to hide its exit): a scan that fails stops the collection, it does not read as no upload.
	# A registry that has never been pushed to has no repositories directory: nothing to collect.
	let repos = "/var/lib/registry/docker/registry/v2/repositories"
	# The lock was renewed just before (the prune's last renewal) or taken just before (a collection alone); what runs before the renewal that
	# opens the collection (its scans of the registry's pod, and the `du` of its disk, which a busy node answers slowly) is renewed between
	# its commands, as the prune is: the steps together may outlast the hold, but each single command still has to fit in it, and one that does
	# not stops the collection, naming the step.
	let began = (date now)
	mut last = $began
	let has_repos = (^kubectl exec -n $ns $target -- find $repos -maxdepth 0 -print -quit | complete)
	if $has_repos.exit_code != 0 {
		if ($has_repos.stderr =~ "No such file or directory") {
			print $"node: (stamp) the node's registry has no repositories yet: nothing to collect"
			return ""
		}
		error make {msg: $"looking for the registry's repositories failed: ($has_repos.stderr | str trim)"}
	}
	$last = (renew-after $build $holder $last "the scan of the registry's repositories" $began)
	let scanning = (date now)
	let uploads = (open-upload $ns $target)
	if ($uploads | is-not-empty) {
		let why = "an upload is open (a push outside the leases, or a dead one)"
		print $"node: (stamp) the node's registry: ($why): its garbage collection waits for the next release"
		return $why
	}
	$last = (renew-after $build $holder $last "the scan for open uploads" $scanning)
	let reading = (date now)
	let cache = (blob-cache $build)
	let cached = ($cache != "none" and $cache != "disabled")
	$last = (renew-after $build $holder $last "the read of the registry's blob cache" $reading)
	# A restart an earlier collection could not make is made now, first: under the lock, with no lease and no open upload.
	let owing = (date now)
	let owed = ($cached and (restart-pending $build))
	$last = (renew-after $build $holder $last "the read of the restart owed" $owing)
	if $owed {
		$last = (renew-after $build $holder $last "the checks of the registry" $began $restart_need --force)
		print $"node: (stamp) the node's registry: an earlier collection left its restart owed, restarting it first"
		let restarting = (date now)
		restart $build
		$last = (renew-after $build $holder $last "the restart owed" $restarting)
	}
	let sizing = (date now)
	let before = (kubectl-out exec -n $ns $target -- du -sh /var/lib/registry | split row "\t" | first)
	$last = (renew-after $build $holder $last "the size of the registry's disk (du)" $sizing)
	if ($registry | is-not-empty) { $last = (delete-unreachable $registry $build $ns $target $holder $last) }
	# The pod's clock is sampled before the renewal that confirms the lock: the collection's first stamp, a time the renewal had not
	# yet begun, so that however late the command reaches the pod it never dates the deadline later than the renewal.
	let looking = (date now)
	let pod = (registry-pod $ns $target)
	$last = (renew-after $build $holder $last "the lookup of the registry's pod" $looking)
	let sampling = (date now)
	let first_stamp = (pod-clock $ns $pod)
	$last = (renew-after $build $holder $last "the read of the pod's clock" $sampling)
	if $first_stamp == null { error make {msg: "the registry pod's clock was not read, so the collection does not start"} }
	print $"node: (stamp) the prune checked the registry before its collection: (seconds-since $began) s"
	renew-after $build $holder $last "the checks of the registry before its collection" $began --force | ignore
	# The first stamp is written here, before the renewer starts and by a command of its own: the collection's script only reads it, so
	# a start delivered late cannot replace a newer renewal's stamp with this older one. Without it the collection does not start.
	let stamp_file = (gc-stamp-file $holder)
	let first = (^kubectl exec -n $ns $pod --request-timeout=20s -- sh -c (stamp-command $stamp_file $first_stamp) | complete)
	if $first.exit_code != 0 { error make {msg: $"the collection's deadline stamp was not written, so the collection does not start: ($first.stderr | str trim)"} }
	# Owed from here on: whatever ends this collection before its restart (a lost lock, a crash) leaves it on the Deployment.
	if $cached { kubectl-out annotate deployment $build.registry.deployment -n $ns $"($pending_key)=(micro-now)" --overwrite | ignore }
	# The renewer stops the collection (its process in the pod is killed) when the lock is lost, or when three renewals in a row
	# fail: a collection whose lock is not known fresh could be deleting under a release's push. It tells the main job why.
	let every = (renew-seconds)
	let me = (job id)
	let began_gc = (date now)
	let renewer = (job spawn {
		mut failed = 0
		loop {
			sleep $every
			# A collection that outlasts its bound (a hung exec stream, a runaway) is not renewed any more: its stamp ages out and the
			# watchdog stops it, and the lock then runs out, instead of a stuck collector holding the node's releases for ever.
			if ((date now) - $began_gc) > $gc_max {
				print -e $"node: (stamp) warning: the collection has run for over ($gc_max): its lock is no longer renewed, so its watchdog stops it"
				break
			}
			# the pod's clock is read before the renewal, and that reading is what a confirmed renewal stamps
			let sampled = (pod-clock $ns $pod)
			let r = (try { lock-renew $build $holder --strict; null } catch {|e| $e.msg })
			if $r == null {
				$failed = 0
				# The watchdog's deadline moves only on a confirmed renewal, to a time fixed before it began: a stamp delivered late
				# (or never) cannot extend the collection past the lock's hold, only fail to extend it.
				if $sampled == null {
					print -e $"node: (stamp) warning: the collection's deadline was not extended: the pod's clock was not read"
				} else {
					let t = (^kubectl exec -n $ns $pod --request-timeout=20s -- sh -c (stamp-command $stamp_file $sampled) | complete)
					if $t.exit_code != 0 { print -e $"node: (stamp) warning: the collection's deadline was not extended: ($t.stderr | str trim)" }
				}
				continue
			}
			$failed += 1
			print -e $"node: (stamp) warning: ($r)"
			if ($r =~ "no longer holds") or $failed >= 3 {
				# only a collection that was killed is stopped: when none was (the kill failed), the renewing goes on
				let k = (kill-gc $ns $pod $holder)
				if $k.exit_code == 0 { {stopped: $r} | job send $me; break }
				print -e $"node: (stamp) warning: the collection could not be stopped, renewing goes on: ($k.stderr | str trim)"
			}
		}
	})
	let gc = (do { ^kubectl exec -n $ns $pod -- env $"PRONTO_GC_HOLDER=($holder)" sh -c (gc-script $stamp_file $gc_deadline_seconds) } | complete)
	# A collection that ended badly may have been killed by the renewer, whose word comes just after: wait for it.
	let wait = if $gc.exit_code != 0 { 5sec } else { 0sec }
	let stopped = (try { job recv --timeout $wait | get stopped } catch { null })
	# a renewer that stopped the collection is gone already
	try { job kill $renewer }
	# An exec that ended without the script's last word (`pronto-gc-done`, even on exit 0: a stream can close with a status it never got) may not have delivered its command yet: the collection can
	# still start, and a count of its processes now says only that none runs at this instant. The lock is kept until it expires, past the
	# stamp's age the script's start is refused beyond (the renewer is stopped, so no newer stamp comes), before any push is admitted.
	let ended = (gc-done-rc $gc.stdout)
	if $ended == null {
		kill-gc $ns $pod $holder | ignore
		error make {msg: $"($keep_marker) the node's registry garbage collection's exec failed \(($gc.stderr | str trim)\) and its command may still be delivered, so its lock is kept until it expires: the script refuses to start on a stamp that old"}
	}
	# A collection that did not end cleanly (a dropped stream, a dead exec) may still run in the pod: kill it, and confirm none of its
	# processes remains. Unconfirmed, the lock is not released: it expires, and the watchdog stops the collection before it does.
	if $ended != 0 {
		kill-gc $ns $pod $holder | ignore
		# a killed process takes a moment to go: asked up to three times, and killed outright from the second
		mut left = {exit_code: 1, stderr: ""}
		for i in 1..3 {
			if $i == 2 { gc-procs $ns $pod $holder "kill9" | ignore }
			sleep 2sec
			$left = (gc-procs $ns $pod $holder "count")
			if $left.exit_code == 0 { break }
		}
		if $left.exit_code != 0 {
			error make {msg: $"($keep_marker) the node's registry garbage collection did not end cleanly and its stop was not confirmed \(($left.stderr | str trim)\), so its lock is kept until it expires: its in-pod watchdog stops it first"}
		}
	}
	if $stopped != null { error make {msg: $"the node's registry garbage collection was stopped, since its lock is not known fresh: ($stopped). Its restart is owed: the next collection or restart-alone run makes it"} }
	if $ended != 0 { error make {msg: $"the node's registry garbage collection failed \(its exit status ($ended)\): ($gc.stderr | lines | last 5 | str join (char nl))"} }
	let after = (kubectl-out exec -n $ns $target -- du -sh /var/lib/registry | split row "\t" | first)
	print $"node: (stamp) the node's registry: ($before) before its garbage collection, ($after) after"
	if $cached {
		# the blobs are deleted by now, and a cache that still lists them loses images silently (PRONTO-1868), but a restart cuts
		# the pushes in flight: it runs only on a lock known fresh. Without it (lost, expired or not renewed) a release may be
		# pushing, so nothing is restarted here: the restart stays owed (the annotation above), and the next collection, or a restart-alone
		# run, makes it under the lock, with no lease and no open upload.
		let renewed = (try { lock-renew $build $holder --strict --need $restart_need; null } catch {|e| $e.msg })
		if $renewed != null {
			error make {msg: $"the registry was collected but not restarted, so its ($cache) blob cache may still list collected layers: ($renewed). Its restart is owed: the next collection or restart-alone run makes it under the lock"}
		}
		restart $build
		print $"node: (stamp) the node's registry restarted, so its ($cache) blob cache holds no collected layer"
	}
	""
}
