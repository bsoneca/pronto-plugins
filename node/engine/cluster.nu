# cluster.nu: step 4b of release.nu, an app's cluster part (PRONTO-734; schema/node.cue #ClusterPart).
#
# The cluster-scoped objects an app's tenants need (their rights, the admission policies that bind them) are declared in `Node.clusterPart`, never in the app's own
# objects (#ClusterScoped refuses those), and applied here, inside the namespace's Lease and under `--check`, in the live release alone.
#
#   read      every object of the part, and every labelled object of the cluster, once, before any write
#   classify  each object is ours (it carries the part's label, or an earlier apply made it under the part's manager: its first adoption), foreign (the cluster
#             holds the name for someone else) or absent. A foreign object stops the release here, with nothing written.
#   apply     the policies; the wait for each policy's type check at its current generation (a warning fails); then their bindings, then the rights: the Namespace,
#             the ClusterRoles, the ServiceAccounts, the token Secrets (created if absent, never written again), the ClusterRoleBindings
#   retire    the objects that carry the label and left the spec: bindings, policies, ClusterRoleBindings, ClusterRoles, each delete carrying the uid and the
#             resourceVersion that were read, so one that changed since is refused
#
# `--check` reads the same and replaces every write by a server dry run. PRONTO-735's probes (a request the part must deny is denied, and one it must admit is admitted,
# before the rights apply) run after the bindings.
#
# `staged: true` (PRONTO-737) makes the guards a swap, so a failed apply never leaves a mix of old and new rules. Each policy and binding is renamed `<name>-<h10>`, h10 being the
# first ten hex digits of the sha256 of its spec (a binding's after its `policyName` is renamed), so a changed rule is a new object beside the old one, never an overwrite:
#   a  the new policies, unbound and so inert; their type check (a warning fails with the old set still whole)
#   b  the new bindings: old and new both enforce, the stricter of the two; a failure here, or in a probe, deletes the bindings this run created
#   c  the probes, then the swap: the old guards retire, bindings before policies (those of the fixed names an earlier hand made under the manager too)
#   d  the rights, as before

use build.nu [stamp]

# schema/node.cue #ClusterPartKinds: kind, apiVersion, whether it lives in a namespace, plural. cluster_test.nu holds this table equal to the schema's.
export const kinds = {
	Namespace: {apiVersion: "v1", namespaced: false, plural: "namespaces"}
	ServiceAccount: {apiVersion: "v1", namespaced: true, plural: "serviceaccounts"}
	Secret: {apiVersion: "v1", namespaced: true, plural: "secrets"}
	ClusterRole: {apiVersion: "rbac.authorization.k8s.io/v1", namespaced: false, plural: "clusterroles"}
	ClusterRoleBinding: {apiVersion: "rbac.authorization.k8s.io/v1", namespaced: false, plural: "clusterrolebindings"}
	ValidatingAdmissionPolicy: {apiVersion: "admissionregistration.k8s.io/v1", namespaced: false, plural: "validatingadmissionpolicies"}
	ValidatingAdmissionPolicyBinding: {apiVersion: "admissionregistration.k8s.io/v1", namespaced: false, plural: "validatingadmissionpolicybindings"}
}

# The order the part is written in, by kind: policies and bindings first, the rights after the type check.
const guard_kinds = [ValidatingAdmissionPolicy ValidatingAdmissionPolicyBinding]
const rights_kinds = [Namespace ClusterRole ServiceAccount Secret ClusterRoleBinding]

# The objects a staged part renames by content, and the annotation that keeps the name the app gave.
const staged_kinds = [ValidatingAdmissionPolicy ValidatingAdmissionPolicyBinding]
const base_annotation = "pronto.dev/cluster-part-base"

# The order a leftover is retired in: bindings, policies, ClusterRoleBindings, ClusterRoles.
const retire_kinds = [ValidatingAdmissionPolicyBinding ValidatingAdmissionPolicy ClusterRoleBinding ClusterRole]

# --- kubectl ---

# The resource kubectl is told: the plural, and the API group (core has none), so no alias can name another.
def resource-of [kind: string]: nothing -> string {
	let k = ($kinds | get $kind)
	let group = ($k.apiVersion | split row "/" | if ($in | length) > 1 { first } else { "" })
	if ($group | is-empty) { $k.plural } else { $"($k.plural).($group)" }
}

# The API path of a collection, which a delete with preconditions is sent to.
def path-of [kind: string]: nothing -> string {
	let k = ($kinds | get $kind)
	let base = if ($k.apiVersion | str contains "/") { $"/apis/($k.apiVersion)" } else { $"/api/($k.apiVersion)" }
	$"($base)/($k.plural)"
}

def as-list [objects: list]: nothing -> string {
	{apiVersion: "v1", kind: "List", items: $objects} | to json
}

# One object as the cluster holds it, `null` when it is absent. A failed read (denied, API down) stops the release: absent is only an empty, successful answer.
def read-one [o: record]: nothing -> any {
	let ns = ($o.metadata.namespace? | default "")
	let args = ["get" (resource-of $o.kind) $o.metadata.name "--ignore-not-found" "--show-managed-fields" "-o" "json"] | append (if ($ns | is-empty) { [] } else { ["-n" $ns] })
	let r = (^kubectl ...$args | complete)
	if $r.exit_code != 0 { error make {msg: $"cluster part: reading ($o.kind)/($o.metadata.name) failed: ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-empty) { null } else { $r.stdout | from json }
}

# Every object of a kind that carries the part's label, whatever its name.
def read-labelled [kind: string, label: record]: nothing -> list {
	let r = (^kubectl get (resource-of $kind) -l $"($label.key)=($label.value)" -o json | complete)
	if $r.exit_code != 0 { error make {msg: $"cluster part: listing the ($kind)s labelled ($label.key)=($label.value) failed: ($r.stderr | str trim)"} }
	$r.stdout | from json | get -o items | default []
}

def --wrapped kubectl-ok [...args: string]: any -> nothing {
	let input = $in
	let r = ($input | ^kubectl ...$args | complete)
	if $r.exit_code != 0 { error make {msg: $"cluster part: kubectl ($args | first 3 | str join ' ') failed: ($r.stderr | str trim)"} }
	if ($r.stdout | str trim | is-not-empty) { print ($r.stdout | str trim --right) }
}

# --- classification ---

def label-of [o: record, key: string]: nothing -> any {
	let m = ($o.metadata?.labels? | default {} | items {|k, v| {k: $k, v: $v} } | where k == $key)
	if ($m | is-empty) { null } else { $m | first | get v }
}

# `ours` (the label), `adopted` (no label of the part's key, but an apply under the part's manager made it: the first adoption), `foreign`, or `absent`.
export def classify [live: any, part: record]: nothing -> string {
	if $live == null { return "absent" }
	let mark = (label-of $live $part.label.key)
	if $mark == $part.label.value { return "ours" }
	# another part's label (the same key, another value) is that part's: never adopted, whoever applied it
	if $mark != null { return "foreign" }
	let applied = ($live.metadata?.managedFields? | default [] | where {|f| ($f.manager? | default "") == $part.manager and ($f.operation? | default "") == "Apply" })
	if ($applied | is-not-empty) { "adopted" } else { "foreign" }
}

def name-of [o: record]: nothing -> string {
	let ns = ($o.metadata.namespace? | default "")
	$"($o.kind)/(if ($ns | is-empty) { '' } else { $'($ns)/' })($o.metadata.name)"
}

# The objects held to the allow-list again, whatever schema the Node was loaded with: a kind outside it, or an object that does not carry the label, is never read or written.
export def check-part [part: record, app: string] {
	if ($part.objects | is-empty) { error make {msg: "cluster part: it has no objects"} }
	# the label and the manager are the app's own, whatever the Node says (schema/node.cue #ClusterPart): another's would adopt that app's objects, or a chart's, and retire them
	# every --field-manager=pronto-* the engine uses must be listed here (and in schema/node.cue #ClusterPart)
	if $app in [release sops runtime oidc] { error make {msg: $"cluster part: pronto-($app) is the engine's own field manager; an app of that name cannot hold a cluster part"} }
	if ($part.label? | default {}) != {key: "pronto.dev/cluster-part", value: $app} { error make {msg: $"cluster part: the label is pronto.dev/cluster-part=($app), not ($part.label? | default {} | to nuon)"} }
	if ($part.manager? | default "") != $"pronto-($app)" { error make {msg: $"cluster part: the manager is pronto-($app), not ($part.manager? | default '')"} }
	for o in $part.objects {
		let k = ($kinds | get -o $o.kind)
		if $k == null { error make {msg: $"cluster part: ($o.kind) is not a kind a cluster part may hold: (($kinds | columns) | str join ', ')"} }
		if ($o.apiVersion? | default "") != $k.apiVersion { error make {msg: $"cluster part: (name-of $o) is ($o.apiVersion?), the apiVersion of a ($o.kind) is ($k.apiVersion)"} }
		let ns = ($o.metadata.namespace? | default "")
		if $k.namespaced and ($ns | is-empty) { error make {msg: $"cluster part: (name-of $o) has no namespace"} }
		if (not $k.namespaced) and ($ns | is-not-empty) { error make {msg: $"cluster part: (name-of $o) is cluster-scoped and names a namespace"} }
		if (label-of $o $part.label.key) != $part.label.value { error make {msg: $"cluster part: (name-of $o) does not carry the label ($part.label.key)=($part.label.value)"} }
		if ($o.metadata? | default {} | columns | any {|c| $c in [ownerReferences finalizers] }) { error make {msg: $"cluster part: (name-of $o) has an owner or a finalizer"} }
		# a Secret is an empty service-account token, which the controller fills: a value of its own is never written
		if $o.kind == "Secret" {
			if ($o.type? | default "") != "kubernetes.io/service-account-token" { error make {msg: $"cluster part: (name-of $o) is not a service-account token Secret"} }
			if ($o | columns | any {|c| $c in [data stringData] }) { error make {msg: $"cluster part: (name-of $o) carries data: a token Secret is created empty"} }
			if ($o.metadata.annotations? | default {} | get -o "kubernetes.io/service-account.name" | default "" | is-empty) { error make {msg: $"cluster part: (name-of $o) names no ServiceAccount"} }
		}
		if ($o.metadata.namespace? | default "" | str starts-with "kube-") or ($o.kind == "Namespace" and ($o.metadata.name | str starts-with "kube-")) { error make {msg: $"cluster part: (name-of $o) is in a system namespace"} }
	}
	# a reference never leaves the part (schema/node.cue #ClusterPart): a token names a ServiceAccount of the part, a binding a ClusterRole of the part
	let accounts = ($part.objects | where kind == ServiceAccount | each {|o| $"($o.metadata.namespace)/($o.metadata.name)" })
	let roles = ($part.objects | where kind == ClusterRole | each {|o| $o.metadata.name })
	for o in ($part.objects | where kind == Secret) {
		let ref = ($o.metadata.annotations? | default {} | get -o "kubernetes.io/service-account.name" | default "")
		if $"($o.metadata.namespace)/($ref)" not-in $accounts { error make {msg: $"cluster part: (name-of $o) names ($ref), not a ServiceAccount of the part in its namespace"} }
	}
	for o in ($part.objects | where kind == ClusterRoleBinding) {
		let r = ($o.roleRef? | default {})
		if ($r.kind? | default "") != "ClusterRole" or ($r.apiGroup? | default "") != "rbac.authorization.k8s.io" { error make {msg: $"cluster part: (name-of $o) binds a ($r.kind? | default '') of ($r.apiGroup? | default ''), not a ClusterRole of rbac.authorization.k8s.io"} }
		if ($r.name? | default "") not-in $roles { error make {msg: $"cluster part: (name-of $o) binds ($r.name? | default ''), not a ClusterRole of the part"} }
		for s in ($o.subjects? | default []) {
			let key = $"($s.kind? | default '')/($s.name? | default '')"
			let sa_group = ($s.kind? | default "") == "Group" and (($s.name? | default "") =~ '^system:serviceaccounts(:.*)?$')
			let kube_sa = ($s.kind? | default "") == "ServiceAccount" and (($s.namespace? | default "") | str starts-with "kube-")
			if $sa_group or $kube_sa { error make {msg: $"cluster part: (name-of $o) binds a right to ($key), a group of ServiceAccounts or a ServiceAccount of a system namespace"} }
			if $key in [Group/system:authenticated Group/system:unauthenticated User/system:anonymous] { error make {msg: $"cluster part: (name-of $o) binds a right to ($key), which is everyone"} }
			# a User named system:serviceaccount:<ns>:<name> is that ServiceAccount (RBAC matches a User by username), and every Group named system:* is the system's: the allow-list of those is empty
			let sa_user = ($s.kind? | default "") == "User" and (($s.name? | default "") | str starts-with "system:serviceaccount:")
			let system_group = ($s.kind? | default "") == "Group" and (($s.name? | default "") | str starts-with "system:")
			if $sa_user or $system_group { error make {msg: $"cluster part: (name-of $o) binds a right to ($key), a ServiceAccount by username or a group of the system"} }
		}
	}
	for o in ($part.objects | where kind == ClusterRole) {
		if ($o.aggregationRule? | default null) != null or ($o.metadata.labels? | default {} | columns | any {|c| $c | str starts-with "rbac.authorization.k8s.io/aggregate-to-" }) { error make {msg: $"cluster part: (name-of $o) aggregates into another ClusterRole, by an aggregationRule or an aggregate-to label"} }
	}
	let probes = ($part.probes? | default [])
	for p in $probes {
		if ($p.as? | default "" | is-empty) { error make {msg: $"cluster part: probe ($p.name? | default ''): `as` is empty"} }
		if ($p.expect? | default "") not-in [denied admitted] { error make {msg: $"cluster part: probe ($p.name? | default ''): expect is denied or admitted, not ($p.expect? | default '')"} }
		if ($p.object?.kind? | default "" | is-empty) or ($p.object?.metadata?.name? | default "" | is-empty) { error make {msg: $"cluster part: probe ($p.name? | default ''): its object has no kind or name"} }
		if ($p.expect == "denied") and ($p.message? | default "" | is-empty) and ($p.policy? | default "" | is-empty) { error make {msg: $"cluster part: probe ($p.name): a denied probe names its message or its policy"} }
		if ($p.expect == "admitted") and ($p.message? | default null) != null { error make {msg: $"cluster part: probe ($p.name): an admitted probe has no message"} }
	}
	let pn = ($probes | each {|p| $p.name? | default "" })
	if ($pn | uniq | length) != ($pn | length) { error make {msg: "cluster part: a probe is named twice"} }
	let names = ($part.objects | each {|o| name-of $o })
	if ($names | uniq | length) != ($names | length) { error make {msg: "cluster part: an object is named twice"} }
}

# --- staging (PRONTO-737) ---

# A value with every record's keys sorted, so the hash of a spec does not depend on the order cue or kubectl wrote it in.
def canonical [v: any]: nothing -> any {
	match ($v | describe | str replace -r '<.*' '') {
		"record" => ($v | columns | sort | reduce -f {} {|k, acc| $acc | insert $k (canonical ($v | get $k)) })
		"list" | "table" => ($v | each {|x| canonical $x })
		_ => $v
	}
}

# `<name>-<h10>`: the first ten hex digits of the sha256 of the spec.
export def content-name [name: string, spec: any]: nothing -> string {
	$"($name)-(canonical $spec | to json --raw | hash sha256 | str substring 0..<10)"
}

# The part with its policies and bindings named by content: a binding names its policy's new name, and is hashed after that, so a changed policy renames its binding. A probe's
# `policy` stays the app's name (probe-met matches it as that name followed by `-` or `'`), since during the overlap either generation may be the one that refuses.
export def stage-names [part: record]: nothing -> record {
	let policies = ($part.objects | where kind == ValidatingAdmissionPolicy | reduce -f {} {|o, acc| $acc | insert $o.metadata.name (content-name $o.metadata.name ($o.spec? | default {})) })
	let objects = ($part.objects | each {|o|
		match $o.kind {
			"ValidatingAdmissionPolicy" => ($o | update metadata.name ($policies | get $o.metadata.name) | upsert metadata.annotations {|x| ($x.metadata.annotations? | default {}) | upsert $base_annotation $o.metadata.name })
			"ValidatingAdmissionPolicyBinding" => {
				let base = ($o.spec? | default {})
				let target = ($base.policyName? | default "")
				let spec = if $target in ($policies | columns) { $base | update policyName ($policies | get $target) } else { $base }
				$o | upsert spec $spec | update metadata.name (content-name $o.metadata.name $spec) | upsert metadata.annotations {|x| ($x.metadata.annotations? | default {}) | upsert $base_annotation $o.metadata.name }
			}
			_ => $o
		}
	})
	$part | update objects $objects | upsert probes (($part.probes? | default []) | each {|p| $p | upsert staged true | upsert new_policy ($policies | get -o ($p.policy? | default "") | default "") })
}

# What a failed staged apply takes back: the bindings this run created (absent when it read), so the old ones alone enforce. A policy no binding names enforces nothing and stays.
# Every binding is tried; the failures are reported together.
def unstage [created: list]: nothing -> list<string> {
	mut gone = []
	mut failed = []
	for b in $created {
		let r = (try {
			let live = (read-one $b)
			if $live != null {
				print $"node: (stamp) cluster part: taking back (name-of $b)"
				delete-options $live false | kubectl-ok delete --raw $"(path-of $b.kind)/($b.metadata.name)" -f -
				"taken"
			} else { "" }
		} catch {|e| $"(name-of $b): ($e.msg)" })
		if $r == "taken" { $gone = ($gone | append (name-of $b)) } else if ($r | is-not-empty) { $failed = ($failed | append $r) }
	}
	if ($failed | is-not-empty) { error make {msg: $"taking back failed: ($failed | str join '; ')"} }
	$gone
}

# A binding as it was read, as `create` takes it back: nothing the cluster set.
def restorable [live: record]: nothing -> record {
	$live | reject -o status
	| update metadata {|o| $o.metadata | reject -o uid resourceVersion generation creationTimestamp managedFields selfLink }
}

# The swap of a staged part, in its two halves. The old bindings go first and the probes run again, so that only the new generation can refuse (a probe met by the old guard in the
# overlap proved nothing of the new); if they fail, or a delete does, the old bindings are created again from what step 1 read (their policies still exist) and the new ones taken back.
# The rerun has its own deadline. A probe that names no `policy` cannot tell the generations apart, so a staged part's denied probes name theirs. The old policies are retired by the caller, once this returns. Returns the first-grant probes still deferred, and the old bindings retired.
def swap-bindings [part: record, old: list, created: list, deadline: duration, poll: duration]: nothing -> record {
	let end = ((date now) + $deadline)
	mut deleted = []
	mut failure = ""
	for b in $old {
		if $failure == "" {
			let r = (try { retire-leftovers $part [$b] false | ignore; "" } catch {|e| $e.msg })
			if ($r | is-empty) { $deleted = ($deleted | append $b) } else { $failure = $r }
		}
	}
	let strict = ($part.probes? | default [] | each {|p| $p | upsert only_new true })
	let asked = if $failure == "" { try { {msg: "", deferred: (run-probes $strict $end $poll --first)} } catch {|e| {msg: $e.msg, deferred: []} } } else { {msg: "", deferred: []} }
	if ($asked.msg | is-not-empty) { $failure = $asked.msg }
	let deferred = $asked.deferred
	if $failure != "" {
		mut notes = []
		for b in $deleted {
			let r = (try { print $"node: (stamp) cluster part: putting back (name-of $b)"; as-list [(restorable $b)] | kubectl-ok apply --server-side $"--field-manager=($part.manager)" -f -; "" } catch {|e| $"(name-of $b): ($e.msg)" })
			if ($r | is-not-empty) { $notes = ($notes | append $r) }
		}
		# the new bindings are taken back only once every old one is, so the guards that still enforce are never both gone
		let undone = if ($notes | is-empty) { try { {msg: "", back: (unstage $created | str join ', ')} } catch {|u| {msg: $u.msg, back: ""} } } else { {msg: "", back: ""} }
		if ($undone.msg | is-not-empty) { $notes = ($notes | append $undone.msg) }
		let tail = if ($notes | is-empty) { $"the old bindings were put back, the bindings this run created taken back: ($undone.back)" } else { $"and putting the old guards back failed: ($notes | str join '; '); the new bindings were kept" }
		error make {msg: $"($failure) \(($tail)\)"}
	}
	{deferred: $deferred, retired: ($deleted | each {|b| name-of $b })}
}

# --- the type check ---

# Waits for each policy's type check at its current generation (the controller has observed it); an expression warning fails, naming it.
export def wait-type-check [policies: list, label: record, --deadline: duration = 60sec, --poll: duration = 1sec] {
	for p in $policies {
		let end = ((date now) + $deadline)
		mut checked = false
		while not $checked {
			let live = (read-one $p)
			if $live == null { error make {msg: $"cluster part: ($p.kind)/($p.metadata.name) is gone after it was applied"} }
			let gen = ($live.metadata.generation? | default 0)
			let seen = ($live.status?.observedGeneration? | default 0)
			if $seen >= $gen {
				let warnings = ($live.status?.typeChecking?.expressionWarnings? | default [])
				if ($warnings | is-not-empty) {
					error make {msg: $"cluster part: the type check of ($p.metadata.name) warns: ($warnings | each {|w| $'($w.fieldRef? | default ""): ($w.warning? | default "" | str trim)' } | str join '; ')"}
				}
				$checked = true
			} else if (date now) > $end {
				error make {msg: $"cluster part: the type check of ($p.metadata.name) did not reach generation ($gen) in ($deadline)"}
			} else {
				sleep $poll
			}
		}
	}
}

# --- probes ---

# One probe: a server dry run of creating its object, as `as`. The verdict is `admitted`; `denied` (an admission policy's refusal, `denied request`); `forbidden` (RBAC refused
# the user before admission ran, which a first grant of its rights does until they are written); `transient` (the API server was busy or unreachable for a moment: 429, a
# timeout, a reset connection); or `error`, anything else.
def ask-probe [p: record]: nothing -> record {
	let r = ($p.object | to json | ^kubectl create --dry-run=server $"--as=($p.as)" -f - | complete)
	if $r.exit_code == 0 { return {verdict: "admitted", said: ""} }
	let said = ($r.stderr | str trim)
	let verdict = if ($said | str contains "denied request") { "denied"
	} else if ($said =~ '(?i)\(Forbidden\)|is forbidden:') { "forbidden"
	} else if ($said =~ '(?i)too many requests|TooManyRequests|timeout|timed out|connection reset|connection refused|ServiceUnavailable|EOF|unexpected end') { "transient"
	} else { "error" }
	{verdict: $verdict, said: $said}
}

# Whether an answer is the one the probe expects: a denial carries its message and, when the probe names its policy, that policy's.
def probe-met [p: record, got: record]: nothing -> bool {
	if $got.verdict != $p.expect { return false }
	if $p.expect == "admitted" { return true }
	let msg = ($p.message? | default "")
	let pol = ($p.policy? | default "")
	let by_policy = if ($pol | is-empty) { true } else if ($p.staged? | default false) {
		let named = if ($p.only_new? | default false) { $p.new_policy } else { $pol }
		let tail = if ($p.only_new? | default false) { "'" } else { "(-[0-9a-f]{10})?'" }
		let re = ("ValidatingAdmissionPolicy '" + ($named | str replace -a '.' '\.') + $tail)
		$got.said =~ $re
	} else { $got.said | str contains $"ValidatingAdmissionPolicy '($pol)'" }
	(($msg | is-empty) or ($got.said | str contains $msg)) and $by_policy
}

# Each probe, retried every `poll` until `end` while its verdict is the opposite of what it expects (a binding is enforcing only once every API server's watch has seen it) or
# the API server is briefly failing. An error that is no verdict (a missing CRD, a refused impersonation) fails at once, never a skip. The expected verdict is the probe's,
# never read from a policy. RBAC runs before admission, so with `--first` a probe whose user is forbidden is not failed but returned: it is the probe of a first grant, asked again
# once the rights are written (without `--first`, forbidden is retried like the rest). Returns the probes deferred.
export def run-probes [probes: list, end: datetime, poll: duration, --first]: nothing -> list {
	if ($probes | is-empty) { return [] }
	print $"node: (stamp) cluster part: probing ($probes | get name | str join ', ')"
	mut deferred = []
	for p in $probes {
		let label = $"probe ($p.name) \(($p.expect), as ($p.as)\)"
		mut met = false
		while not $met {
			let got = (ask-probe $p)
			if $got.verdict == "error" { error make {msg: $"cluster part: ($label) failed: ($got.said)"} }
			if $got.verdict == "forbidden" and $first {
				print $"node: (stamp) cluster part: ($p.name): ($p.as) has no right yet, asked again after the rights"
				$deferred = ($deferred | append $p)
				$met = true
			} else if (probe-met $p $got) {
				$met = true
			} else if (date now) > $end {
				let was = if $got.verdict == $p.expect { $"denied, but not by its message ($p.message? | default '' | to nuon) and policy ($p.policy? | default '' | to nuon): ($got.said)" } else { $"still ($got.verdict) at the deadline: ($got.said)" }
				error make {msg: $"cluster part: ($label) is ($was)"}
			} else {
				sleep $poll
			}
		}
	}
	$deferred
}

# --- apply ---

# What a delete with preconditions is sent as: the uid and resourceVersion that were read, so an object that was replaced or changed since is refused (a 409), never deleted.
def delete-options [live: record, check: bool]: nothing -> string {
	{apiVersion: "v1", kind: "DeleteOptions", preconditions: {uid: $live.metadata.uid, resourceVersion: $live.metadata.resourceVersion}}
	| if $check { merge {dryRun: ["All"]} } else { $in }
	| to json
}

# A server dry run stores nothing, so a namespaced object of a Namespace the part itself creates (absent on the server) is refused with `namespaces "..." not found`, as the real
# apply, which creates the Namespace first, is not. A check asks the server about everything else (the Namespace itself, the foreign and label checks) and skips only those objects.
def absent-part-namespaces [part: record, check: bool]: nothing -> list<string> {
	if not $check { return [] }
	$part.objects | where kind == Namespace | get metadata.name | where {|n| (read-one {kind: Namespace, metadata: {name: $n}}) == null }
}

def apply-kinds [part: record, wanted: list<string>, check: bool, label: string, --skip-in: list<string> = []] {
	let all = ($wanted | each {|k| $part.objects | where kind == $k } | flatten)
	let skipped = ($all | where {|o| ($o.metadata.namespace? | default "") in $skip_in })
	if ($skipped | is-not-empty) { print $"node: (stamp) cluster part: a check does not ask the server about ($skipped | each {|o| name-of $o } | str join ', '): its Namespace is made by the part and is not there yet, which a server dry run does not store" }
	let objects = ($all | where {|o| ($o.metadata.namespace? | default "") not-in $skip_in })
	if ($objects | is-empty) { return }
	print $"node: (stamp) cluster part: ($label) ($objects | each {|o| name-of $o } | str join ', ')"
	let dry = if $check { ["--dry-run=server"] } else { [] }
	as-list $objects | kubectl-ok apply --server-side $"--field-manager=($part.manager)" ...$dry -f -
}

# The Secret of a token: created when absent, left as it is (the controller wrote its token) when there. An unlabelled one an earlier apply made is labelled.
def create-only [part: record, secrets: list, states: record, check: bool, --skip-in: list<string> = []] {
	let dry = if $check { ["--dry-run=server"] } else { [] }
	for s in $secrets {
		match ($states | get (name-of $s)) {
			"absent" if ($s.metadata.namespace? | default "") in $skip_in => {
				print $"node: (stamp) cluster part: a check does not ask the server about (name-of $s): its Namespace is made by the part and is not there yet"
			}
			"absent" => {
				print $"node: (stamp) cluster part: creating (name-of $s)"
				as-list [$s] | kubectl-ok create ...$dry -f -
			}
			"adopted" => {
				print $"node: (stamp) cluster part: labelling (name-of $s), made by ($part.manager)"
				kubectl-ok label (resource-of Secret) $s.metadata.name -n $s.metadata.namespace "--overwrite" ...$dry $"($part.label.key)=($part.label.value)"
			}
			_ => {}
		}
	}
}

# What step 4b writes, in its order. A staged part (PRONTO-737) swaps its guards between the probes and the rights: `swap` is the old guards (bindings first), retired there and returned.
def apply-part [part: record, states: record, swap: list, check: bool, deadline: duration, poll: duration]: nothing -> list<string> {
	let staged = ($part.staged? | default false)
	# A policy enforces nothing until a binding names it, so a policy whose type check warns fails the release before any binding is written
	apply-kinds $part [ValidatingAdmissionPolicy] $check "applying policies"
	if not $check {
		wait-type-check ($part.objects | where kind == ValidatingAdmissionPolicy) $part.label --deadline $deadline --poll $poll
	}
	# the bindings this run creates: a staged failure from here to the swap takes them back, so the old guards alone enforce
	let created = ($part.objects | where kind == ValidatingAdmissionPolicyBinding | where {|o| ($states | get (name-of $o)) == "absent" })
	# a server dry run enforces nothing of what is only dry-run, so a check asks no probe; a probe whose user has no right yet waits for the rights
	let end = ((date now) + $deadline)
	let deferred = try {
		apply-kinds $part [ValidatingAdmissionPolicyBinding] $check "applying bindings"
		if $check { [] } else { run-probes ($part.probes? | default []) $end $poll --first }
	} catch {|e|
		if $staged and not $check {
			let back = (try { unstage $created } catch {|u| error make {msg: $"($e.msg); and taking back the new bindings failed: ($u.msg)"} })
			error make {msg: $"($e.msg) \(the bindings this run created were taken back: ($back | str join ', ')\)"}
		}
		error make {msg: $e.msg}
	}
	# staged: the old bindings go, the probes run again for the new generation alone, then the old policies go; all before the first right
	let old_bindings = ($swap | where kind == ValidatingAdmissionPolicyBinding)
	let old_policies = ($swap | where kind == ValidatingAdmissionPolicy)
	let halves = if $staged and not $check { swap-bindings $part $old_bindings $created $deadline $poll } else { {deferred: $deferred, retired: []} }
	let deferred = $halves.deferred
	let swapped = if $staged { $halves.retired | append (retire-leftovers $part (if $check { $swap } else { $old_policies }) $check) } else { [] }
	let absent = (absent-part-namespaces $part $check)
	apply-kinds $part [Namespace ClusterRole ServiceAccount] $check "applying rights" --skip-in $absent
	create-only $part ($part.objects | where kind == Secret) $states $check --skip-in $absent
	apply-kinds $part [ClusterRoleBinding] $check "applying rights bindings"
	# the probes of a first grant: their users had no right to ask before
	run-probes $deferred $end $poll | ignore
	$swapped
}

# Retires what carries the label and is not in the spec, in the order of `retire_kinds`; each delete carries the uid and resourceVersion that were read before any write.
def retire-leftovers [part: record, leftovers: list, check: bool]: nothing -> list<string> {
	mut gone = []
	for live in $leftovers {
		let path = $"(path-of $live.kind)/($live.metadata.name)"
		print $"node: (stamp) cluster part: retiring (name-of $live)"
		delete-options $live $check | kubectl-ok delete --raw $path -f -
		$gone = ($gone | append (name-of $live))
	}
	$gone
}

# Step 4b. Returns what it adopted, applied and retired. Nothing is written when a read fails, or an object is foreign.
export def apply-cluster-part [part: record, app: string, --check, --deadline: duration = 60sec, --poll: duration = 1sec]: nothing -> record {
	check-part $part $app
	let staged = ($part.staged? | default false)
	if $staged {
		# a base name a hashed name still fits in: <name>-<10 hex>, within 253
		for o in ($part.objects | where kind in $staged_kinds) {
			if ($o.metadata.name | str length) > 242 { error make {msg: $"cluster part: (name-of $o) is too long to carry a content hash \(at most 242 characters\)"} }
		}
	}
	# the fixed names an earlier hand or release made: read as they are, and retired by the swap when they are the part's
	let legacy = if $staged { $part.objects | where kind in $staged_kinds } else { [] }
	let part = if $staged { stage-names $part } else { $part }
	# 1. all the reads, before any write
	let states = ($part.objects | reduce -f {} {|o, acc| let live = (read-one $o); $acc | insert (name-of $o) (classify $live $part) })
	let legacy_live = ($legacy | each {|o| {object: $o, live: (read-one $o)} } | where live != null | each {|x| $x | insert state (classify $x.live $part) })
	let foreign = ($states | transpose name state | where state == "foreign" | get name) | append ($legacy_live | where state == "foreign" | each {|x| name-of $x.object })
	if ($foreign | is-not-empty) {
		error make {msg: $"cluster part: ($foreign | str join ', ') exist\(s\) in the cluster and are not this part's \(no ($part.label.key)=($part.label.value), and none was applied by ($part.manager)\): nothing was written, the release stops here. Remove them or give the part other names."}
	}
	let spec_names = ($part.objects | each {|o| name-of $o })
	let labelled = ($retire_kinds | each {|k| read-labelled $k $part.label | where {|l| (label-of $l $part.label.key) == $part.label.value and (name-of ($l | upsert kind $k)) not-in $spec_names } | each {|l| $l | upsert kind $k } } | flatten)
	# the fixed-name guards come before the hashed ones that left the spec, bindings before policies, like the rest
	let from_legacy = ($legacy_live | each {|x| $x.live | upsert kind $x.object.kind } | where {|l| (name-of $l) not-in ($labelled | each {|x| name-of $x }) })
	let leftovers = ($retire_kinds | each {|k| $labelled | append $from_legacy | where kind == $k } | flatten)
	let adopted = ($states | transpose name state | where state == "adopted" | get name)
	if ($adopted | is-not-empty) { print $"node: (stamp) cluster part: adopting ($adopted | str join ', ') \(made by ($part.manager)\)" }
	# 2. the writes
	let swap = ($leftovers | where kind in $staged_kinds)
	let swapped = (apply-part $part $states $swap $check $deadline $poll)
	let retired = ($swapped | append (retire-leftovers $part ($leftovers | where {|l| (name-of $l) not-in $swapped }) $check))
	print $"node: (stamp) cluster part: (if $check { 'checked' } else { 'applied' }) ($part.objects | length) objects, retired ($retired | length)"
	{adopted: $adopted, applied: $spec_names, retired: $retired}
}
