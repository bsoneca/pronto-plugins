source ../../release_test.nu
source ../helpers/flow.nu

def test_a_tenant_two_step_database_needs_the_pod_proxy [] {
	print "test a tenant's database whose image and parameters both change is refused, in a check too, when its publisher may not get pods/proxy..."
	let w = (tenant-world)
	{x: "1"} | to json --raw | save -f ($w.state | path join cluster_params)
	"reg/game-database:17@sha256:old" | save -f ($w.state | path join previous_image)
	"get pods --subresource=proxy" | save -f ($w.state | path join auth_deny)
	for flags in [[] [--check]] {
		let r = (tenant-release $w ...$flags)
		assert ($r.exit_code != 0) $"($flags) was not refused"
		assert (has $r.stderr "which this publisher may not get in") $r.stderr
		assert equal (writes $w) [] ($flags | to nuon)
	}
	rm -rf $w.dir
}

def test_a_tenants_failed_rollout_reads_no_node_usage_and_keeps_no_file [] {
	print "test a tenant's release whose rollout fails prints the evidence it may read, leaves out the node's usage and the logs, and writes no file even where PRONTO_EVIDENCE_DIR is a real folder (tests/rollout_evidence.cue)..."
	let r = (test-data tenantEvidence)
	assert equal $r.exit_code 0 $r.stderr
	for c in ($r.stdout | from json | transpose name spec) {
		let w = (tenant-world)
		let dep = $c.spec.scenario.dep
		let folder = ($w.dir | path join evidence)
		mkdir $folder
		$dep | save -f ($w.state | path join rollout_fail)
		mkdir ($w.state | path join evidence)
		$c.spec.scenario | to json | save -f ($w.state | path join evidence $"($dep).json")
		let run = (with-env {PRONTO_EVIDENCE_DIR: $folder} { tenant-release $w })
		assert ($run.exit_code != 0) $"($c.name): the release failed\n($run.stdout)\n($run.stderr)"
		for t in $c.spec.says { assert (has $run.stderr $t) $"($c.name): the output says ($t)\n($run.stderr)" }
		for t in $c.spec.silent { assert (not ($run.stderr | str contains $t)) $"($c.name): the output does not say ($t)\n($run.stderr)" }
		assert equal (glob $"($folder)/*") [] $"($c.name): no file was written"
		let asked = (calls $w | where {|k| $k =~ "^(top |logs [a-z])" })
		assert equal $asked [] $"($c.name): no node usage and no log was read"
		rm -rf $w.dir
	}
}

def test_a_tenant_may_not_ask_for_door_egress [] {
	print "test a tenant's release that sets Node.doorEgress is refused, not ignored..."
	let w = (tenant-world)
	"\nNode: doorEgress: true\n" | save --append ($w.app | path join release.cue)
	# a check, and a release, which is refused before it builds or pushes anything
	for flags in [[--check] []] {
		let r = (tenant-release $w ...$flags)
		assert ($r.exit_code != 0) $"doorEgress was not refused ($flags)"
		assert (has $r.stderr "Node.doorEgress is the operator's") $r.stderr
		assert equal (writes $w) []
		let crane = ($w.dir | path join crane.log)
		assert equal (if ($crane | path exists) { open --raw $crane | lines | where {|l| $l =~ '^(push|copy) ' } } else { [] }) [] "an image was pushed"
		assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "an image was built"
	}
	rm -rf $w.dir
}

# `release.nu --tenant`, as the namespace's publisher (the KUBECONFIG it is given), with `rest` after the tenant's own flags.
def --wrapped tenant-release [w: record, ...rest]: nothing -> record {
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher} {
		do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host --push-kubeconfig $w.pusher ...$rest } | complete
	}
}

# What the fake kubectl was asked by one caller (a kubeconfig's file name), one line a call as `calls` writes them.
def calls-by [w: record, who: string]: nothing -> list<string> {
	let f = ($w.state | path join calls.jsonl)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json } | where as == $who | each {|c| $c.args | str join ' ' }
}

# Every object the release applied or created, as kind/name/namespace.
def written-objects [w: record]: nothing -> list<string> {
	let f = ($w.state | path join all_objects.jsonl)
	if not ($f | path exists) { return [] }
	open --raw $f | lines | each {|l| $l | from json } | flatten | where {|o| $o.kind != "DeleteOptions" } | each {|o| $"($o.kind)/($o.metadata.name)/($o.metadata.namespace? | default '')" } | uniq
}

def test_a_tenant_release_runs_as_its_publisher_alone [] {
	print "test a tenant's release runs as its publisher: no tunnel, no namespace read, no Namespace or policy written, nothing outside its namespace, no exec, no prune..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert (not ($w.dir | path join ssh.log | path exists)) "no ssh tunnel was opened"
	let mine = (calls-by $w publisher.kubeconfig)
	assert ($mine | is-not-empty) "the publisher released"
	# every apply and dry-run apply of a tenant's release (a Job is run by upstream's runtime, `apply -n <ns>`) is server-side as pronto-release, and its generator objects are created
	let applies = ($mine | where {|c| ($c | str starts-with "apply ") and not ($c | str starts-with "apply -n ") })
	assert ($applies | is-not-empty) "the publisher applied nothing"
	for a in $applies { assert ($a | str contains "--server-side --force-conflicts --field-manager=pronto-release") $"a tenant's apply is not server-side as pronto-release: ($a)" }
	# nothing the publisher asked is cluster-wide or outside its namespace
	let outside = ($mine | where {|c| not ($c | str starts-with "auth can-i") and not ($c | str contains $"-n ($tenant_ns)") and not ($c | str contains "-f -") })
	assert equal $outside [] $"a call outside the namespace: ($outside | str join '; ')"
	for banned in ["get namespace" "get nodes" "get crd" "get gatewayclass" "dapr-system" "cnpg-system" "-A" "exec" "garbage-collect"] {
		assert (not ($mine | any {|c| $c | str contains $banned })) $"the publisher asked for ($banned)"
	}
	let objects = (written-objects $w)
	assert equal ($objects | where {|o| $o =~ '^(Namespace|NetworkPolicy|ResourceQuota|LimitRange|CronJob|ScheduledBackup|ObjectStore)/' }) [] "kinds a publisher may not write"
	# but the registry's lease, which the push identity takes in the registry's own namespace
	assert equal ($objects | where {|o| not ($o | str ends-with $"/($tenant_ns)") and not ($o | str starts-with "Lease/") }) [] "every object but the registry's lease is in the tenant's namespace"
	# the record names the app, which the next release of the namespace checks
	let record = (open --raw ($w.state | path join cm pronto-release) | from json)
	assert equal $record.data.app "game"
	# the push identity asked only of the registry's and the gateway's namespaces
	let theirs = (calls-by $w push.kubeconfig)
	assert ($theirs | is-not-empty) "the push identity pushed and checked the door"
	# the push is forwarded to the registry pod's own port, written out here apart from the schema (#NodeRegistry.podPort)
	let pushed = ($theirs | where {|c| $c | str starts-with "port-forward -n pronto-registry pod/" })
	assert ($pushed | is-not-empty) "the push identity forwarded to the registry's pod"
	assert ($pushed | all {|c| $c =~ ' [0-9]+:5000$' }) $"the push was not forwarded to port 5000 of the registry's pod: ($pushed | str join '; ')"
	let wrong = ($theirs | where {|c| not ($c | str contains "-n pronto-registry") and not ($c | str contains "-n envoy-gateway-system") and not ($c | str starts-with "auth can-i") and not ($c | str starts-with "create -f -") and not ($c | str starts-with "replace -f -") })
	assert equal $wrong [] $"the push identity asked outside the registry and the gateway: ($wrong | str join '; ')"
	rm -rf $w.dir
}

def test_a_tenant_builds_only_on_the_tenants_buildkitd [] {
	print "test a tenant's images are built on the tenants' buildkitd as OCI archives, never pushed by it, and pushed by the push identity under the tenant's path..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let docker = (open --raw ($w.dir | path join docker.log))
	assert ($docker | str contains "driver remote tcp://buildkitd.pronto-buildkit-tenants.svc:1234") $docker
	assert (not ($docker | str contains "tcp://127.0.0.1")) "never the operator's buildkitd"
	let bake = ($docker | lines | where {|l| $l | str starts-with "buildx bake" } | first)
	assert ($bake | str contains "output=type=oci,dest=") $bake
	let ns_args = ($bake | split row " " | where {|a| $a | str starts-with "*.args.BUILDKIT_CACHE_MOUNT_NS=" })
	assert equal $ns_args [$"*.args.BUILDKIT_CACHE_MOUNT_NS=($tenant_ns)"] $"every build gets exactly its own tenant's cache mount namespace through bake's --set, once, which wins over a compose args value: ($bake)"
	assert (not ($bake | str contains "--push")) "the sandboxed buildkitd pushes nothing"
	assert ($bake | str contains "fs.write=") "its archives are written where the engine said"
	let crane = (open --raw ($w.dir | path join crane.log))
	assert ($crane =~ $"push --insecure \\S+ 127\\.0\\.0\\.1:\\d+/($tenant_ns)/game-crud:release") $crane
	let images = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind == Deployment | each {|d| $d.spec.template.spec.containers | get image } | flatten | uniq)
	assert ($images | all {|i| $i | str starts-with $"127.0.0.1:5000/($tenant_ns)/game-" }) $"the images: ($images | str join ', ')"
	rm -rf $w.dir
}

def test_a_tenant_release_is_refused_before_anything_is_written [] {
	print "test a tenant's release that names no KUBECONFIG, no host, a preview, a deletion, an adoption, a SOPS file or a hook is refused, with nothing built or written..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let ask = {|...flags| with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: $w.publisher} { do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app ...$flags } | complete } }
	let cases = [
		{flags: [--tenant $tenant_ns], says: "--tenant needs --host"}
		{flags: [--host $tenant_host], says: "--host and --push-kubeconfig are a tenant's"}
		{flags: [--tenant $tenant_ns --host $tenant_host --preview rc], says: "never a preview, a deletion or a schema copy"}
		{flags: [--tenant $tenant_ns --host $tenant_host --delete], says: "never a preview, a deletion or a schema copy"}
		{flags: [--tenant $tenant_ns --host $tenant_host --adopt], says: "--adopt is not a tenant's"}
		{flags: [--tenant $tenant_ns --host $tenant_host --serving], says: "are the operator's: not with --tenant"}
	]
	for c in $cases {
		let r = (do $ask ...$c.flags)
		assert ($r.exit_code != 0) $"($c.flags | str join ' ') was not refused"
		assert (has $r.stderr $c.says) $"($c.flags | str join ' '): ($r.stderr)"
	}
	# no KUBECONFIG is given: refused
	let none = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir)} { do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host } | complete })
	assert ($none.exit_code != 0) "no KUBECONFIG was not refused"
	assert (has $none.stderr "runs with the KUBECONFIG it is given") $none.stderr
	# a SOPS file is the operator's
	"" | save -f ($w.app | path join secrets.metal.enc.yaml)
	let sops = (tenant-release $w)
	assert ($sops.exit_code != 0) "a SOPS file was not refused"
	assert (has $sops.stderr "decrypts no secrets with the cluster's key") $sops.stderr
	rm -f ($w.app | path join secrets.metal.enc.yaml)
	# a hook runs the release.cue's commands with its credentials
	open ($w.app | path join release.cue) | str replace 'hosts: production:' "hooks: afterJobs: [[\"echo\", \"x\"]]\n\thosts: production:" | save -f ($w.app | path join release.cue)
	let hook = (tenant-release $w)
	assert ($hook.exit_code != 0) "a hook was not refused"
	assert (has $hook.stderr "a tenant's release runs no hooks") $hook.stderr
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "nothing was built"
	rm -rf $w.dir
}

def test_a_tenant_namespace_and_push_rights_are_asked_before_anything_is_built [] {
	print "test a tenant's release refuses an operator's kubeconfig, a publisher that may not release into the namespace, a namespace another app holds, one an operator holds, and a push identity without its Role..."
	for row in [
		{setup: "operator", says: "may create namespaces, so it is an operator's"}
		{setup: "no-release-right", says: "may not release into"}
		{setup: "other-app", says: "records the release of other: one app per tenant namespace"}
		{setup: "operator-record", says: "holds an operator's release"}
		{setup: "no-lease-right", says: "the push identity may not create leases.coordination.k8s.io in pronto-registry: it needs the Role studio-builder-push"}
		{setup: "no-forward-right", says: "the push identity may not create pods/portforward in pronto-registry"}
		{setup: "no-lease-patch", says: "the push identity may not patch leases.coordination.k8s.io in pronto-registry"}
	] {
		let w = (tenant-world)
		match $row.setup {
			"operator" => { "" | save -f ($w.state | path join auth_operator) }
			"no-release-right" => { "create deployments.apps" | save -f ($w.state | path join auth_deny) }
			"other-app" => { mkdir ($w.state | path join cm); {metadata: {name: "pronto-release"}, data: {app: "other"}} | to json | save -f ($w.state | path join cm pronto-release) }
			"operator-record" => { mkdir ($w.state | path join cm); {metadata: {name: "pronto-release"}, data: {sha: "abc"}} | to json | save -f ($w.state | path join cm pronto-release) }
			"no-lease-right" => { "create leases.coordination.k8s.io" | save -f ($w.state | path join auth_deny) }
			"no-lease-patch" => { "patch leases.coordination.k8s.io" | save -f ($w.state | path join auth_deny) }
			"no-forward-right" => { "create pods --subresource=portforward -n pronto-registry" | save -f ($w.state | path join auth_deny) }
		}
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($row.setup) was not refused"
		assert (has $r.stderr $row.says) $"($row.setup): ($r.stderr)"
		assert equal (writes $w) [] $row.setup
		assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) $"($row.setup): something was built"
		rm -rf $w.dir
	}
}

def test_a_tenant_check_writes_nothing [] {
	print "test a tenant's --check dry-runs the objects and writes nothing, and --check --build pushes under the tag check and still writes nothing to the namespace..."
	let w = (tenant-world)
	let r = (tenant-release $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "a check builds nothing"
	assert (has $r.stdout "check passed")
	let b = (tenant-release $w --check --build)
	assert equal $b.exit_code 0 $"($b.stdout)\n($b.stderr)"
	assert equal (writes $w) []
	assert ((open --raw ($w.dir | path join crane.log)) =~ $"/($tenant_ns)/game-crud:check") "the images were pushed under the tag check"
	rm -rf $w.dir
}

def test_a_tenant_check_whose_lease_cannot_be_deleted_says_it_released_nothing [] {
	print "test a tenant's --check --build whose registry lease cannot be deleted fails saying the check released nothing, not that the release completed..."
	let w = (tenant-world)
	"" | save -f ($w.state | path join lease_delete_fail)
	let r = (tenant-release $w --check --build)
	assert ($r.exit_code != 0) $"($r.stdout)\n($r.stderr)"
	# what nushell says of the error, before the source line it prints (which holds both texts)
	let said = ($r.stderr | split row ",-[" | first)
	assert (has $said "the check completed and released nothing, but the registry lease") $r.stderr
	assert (not (has $said "the release completed")) $r.stderr
	# a release that does go through says it as before
	let v = (tenant-world)
	"" | save -f ($v.state | path join lease_delete_fail)
	let rel = (tenant-release $v)
	assert ($rel.exit_code != 0) $"($rel.stdout)\n($rel.stderr)"
	assert (has ($rel.stderr | split row ",-[" | first) "the release completed, but the registry lease") $rel.stderr
	rm -rf $w.dir $v.dir
}

def test_a_lost_tenant_image_fails_without_a_restart [] {
	print "test an image the registry lost after a tenant's push fails the release, which never restarts the registry..."
	let w = (tenant-world)
	"" | save -f ($w.dir | path join manifest_404)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a lost image was not refused"
	assert (has $r.stderr "cannot restart the registry") $r.stderr
	assert (not (calls $w | any {|c| $c | str contains "rollout restart" })) "the registry was not restarted"
	assert equal (writes $w) [] "nothing was rolled out"
	rm -rf $w.dir
}

def test_the_tenant_door_check_runs_as_the_pusher [] {
	print "test a tenant's door check runs as the push identity, through a port-forward to the gateway, and a leaking door fails and rolls back the release..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let theirs = (calls-by $w push.kubeconfig)
	assert ($theirs | any {|c| $c | str contains "get service -n envoy-gateway-system" }) "the push identity found the gateway's Service"
	assert ($theirs | any {|c| $c | str starts-with "port-forward -n envoy-gateway-system" }) "and forwarded to it"
	assert (not (calls-by $w publisher.kubeconfig | any {|c| $c | str contains "envoy-gateway-system" })) "the publisher never reached the gateway's namespace"
	rm -rf $w.dir
	let leak = (tenant-world)
	"" | save -f ($leak.dir | path join metadata_open)
	let l = (tenant-release $leak)
	assert ($l.exit_code != 0) "a door that reaches the Dapr API was not refused"
	assert (has $l.stderr "the door reaches the Dapr API") $l.stderr
	assert (has $l.stderr "rolled back") $l.stderr
	rm -rf $leak.dir
}

# --- what a tenant's own release.cue cannot get past (the nushell checks over what it rendered) ---

# The game's release.cue with its own `nodeManifests`: the author's list, not the engine's render.
def own-manifests [w: record, objects: string] {
	# the author's list is not upstream's render: nothing to rename
	rm -f ($w.dir | path join bin cue)
	let cue = ($w.app | path join release.cue)
	let text = (open --raw $cue)
	let at = ($text | str index-of "nodeManifests:")
	$"(($text | str substring 0..<$at))nodeManifests: ($objects)\n" | save -f $cue
}

def test_a_tenants_own_nodemanifests_cannot_write_what_its_publisher_may_not [] {
	print "test a tenant's own nodeManifests with a foreign image, a NodePort Service, the publisher's account, a user namespace, an unmasked /proc, an unconfined profile, another namespace or a kind its Role lacks is refused after the render and before anything is applied..."
	let ns = $tenant_ns
	let img = $"127.0.0.1:5000/($ns)/game-crud:release@sha256:(('a' | fill -c 'a' -w 64))"
	let deploy = {|pod: string, extra: string| $"{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: {($extra) containers: [{name: \"crud\", image: ($pod)}]}}" }
	let good = $"\"($img)\""
	# a tenant's Cluster runs exactly the engine's approved base, copied under its own path: the one name that passes
	let approved = $"127.0.0.1:5000/($ns)/game-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let cluster_with = {|image: string, extra: string|
		let tail = (if ($extra | is-empty) { "" } else { $", ($extra)" })
		$"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"($image)\"($tail)}}]"
	}
	let cases = [
		{why: "an image of another registry", says: "not an image under 127.0.0.1:5000/($ns)/", objects: $"[(do $deploy '"docker.io/library/nginx:1@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' '')]"}
		{why: "an image of another tenant's path", says: "not an image under", objects: $"[(do $deploy '"127.0.0.1:5000/studio-other-game-0/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' '')]"}
		{why: "a tenant's own image pinned by a tag alone", says: "which is pinned by tag alone: a tenant's image carries its sha256 digest", objects: $"[(do $deploy $'"127.0.0.1:5000/($ns)/game-crud:release"' '')]"}
		{why: "an init container's foreign image", says: "container wait runs", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: {initContainers: [{name: \"wait\", image: \"docker.io/x:1\"}], containers: [{name: \"crud\", image: ($good)}]}}]"}
		{why: "a NodePort Service", says: "is a NodePort Service", objects: $"[{apiVersion: \"v1\", kind: \"Service\", metadata: {name: \"crud\", namespace: \"($ns)\"}, spec: {type: \"NodePort\", ports: [{port: 80}]}}]"}
		{why: "a Service with externalIPs", says: "names externalIPs", objects: $"[{apiVersion: \"v1\", kind: \"Service\", metadata: {name: \"crud\", namespace: \"($ns)\"}, spec: {externalIPs: [\"1.2.3.4\"], ports: [{port: 80}]}}]"}
		{why: "the publisher's service account", says: "runs as the service account publisher", objects: $"[(do $deploy $good 'serviceAccountName: "publisher",')]"}
		{why: "a user namespace", says: "sets hostUsers: false", objects: $"[(do $deploy $good 'hostUsers: false,')]"}
		{why: "an unmasked /proc", says: "sets procMount Unmasked", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: procMount: \"Unmasked\"}]}]"}
		{why: "an unconfined seccomp profile", says: "Unconfined seccomp", objects: $"[(do $deploy $good 'securityContext: seccompProfile: type: "Unconfined",')]"}
		{why: "an unconfined AppArmor profile", says: "Unconfined appArmorProfile", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: appArmorProfile: type: \"Unconfined\"}]}]"}
		{why: "the deprecated serviceAccount field", says: "runs as the service account publisher", objects: $"[(do $deploy $good 'serviceAccount: "publisher",')]"}
		{why: "an ExternalSecret whose target is a service account token", says: "targets a service account token Secret", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"t\", namespace: \"($ns)\"}, spec: {target: {name: \"t\", template: {type: \"kubernetes.io/service-account-token\"}}}}]"}
		{why: "an ExternalSecret whose target names a service account in an annotation", says: "names a service account in a kubernetes.io/service-account.* annotation", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"t\", namespace: \"($ns)\"}, spec: {target: {name: \"t\", template: {metadata: annotations: {\"kubernetes.io/service-account.name\": \"publisher\"}}}}}]"}
		{why: "a Secret that names a service account in an annotation, of any type", says: "names a service account in a kubernetes.io/service-account.* annotation", objects: $"[{apiVersion: \"v1\", kind: \"Secret\", metadata: {name: \"t\", namespace: \"($ns)\", annotations: {\"kubernetes.io/service-account.name\": \"publisher\"}}, type: \"Opaque\"}]"}
		{why: "a service account token Secret", says: "is a service account token", objects: $"[{apiVersion: \"v1\", kind: \"Secret\", metadata: {name: \"t\", namespace: \"($ns)\"}, type: \"kubernetes.io/service-account-token\"}]"}
		{why: "added capabilities", says: "adds capabilities", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: capabilities: add: [\"NET_ADMIN\"]}]}]"}
		{why: "a hostPort", says: "sets a hostPort", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), ports: [{containerPort: 80, hostPort: 80}]}]}]"}
		{why: "privilege escalation", says: "allows privilege escalation", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: containers: [{name: \"crud\", image: ($good), securityContext: allowPrivilegeEscalation: true}]}]"}
		{why: "a Cluster on a database image the tenant built", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "")}
		{why: "a Cluster on an unapproved digest under the tenant's own base name", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/game-database-base:18@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "")}
		{why: "the approved digest under another app's base name", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/other-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598" "")}
		{why: "the approved digest under another major", says: "not the approved database base", objects: (do $cluster_with $"127.0.0.1:5000/($ns)/game-database-base:17@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598" "")}
		{why: "a cnpg.io/podPatch annotation, with which the operator rewrites the instance pod", says: "which make the database operator rewrite the instance pod", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\", annotations: {\"cnpg.io/podPatch\": \"[]\"}}, spec: {imageName: \"($approved)\"}}]"}
		{why: "an ExternalSecret that takes the database's postgres Secret as a template source, copying its password into a Secret a workload may read", says: "as a template source, which hold the postgres superuser's password", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"x\", namespace: \"($ns)\"}, spec: {target: {name: \"t\", template: {templateFrom: [{secret: {name: \"game-db-postgres\"}}]}}}}]"}
		{why: "an ExternalSecret that merges into the cluster's superuser Secret (PRONTO-2147)", says: "writes a Secret that holds a database's superuser password", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"game-db-superuser\", namespace: \"($ns)\"}, spec: {target: {creationPolicy: \"Merge\"}, dataFrom: [{sourceRef: {generatorRef: {kind: \"Password\", name: \"g\"}}}]}}]"}
		{why: "an ExternalSecret that targets another Secret than its own name (PRONTO-2147)", says: "which is not its own name", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"x\", namespace: \"($ns)\"}, spec: {target: {name: \"game-db-postgres\", creationPolicy: \"Merge\"}}}]"}
		{why: "an ExternalSecret that writes the database Secret with a password of its own choosing (PRONTO-2147)", says: "no reference to a generated key", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"game-db-postgres\", namespace: \"($ns)\"}, spec: {target: {template: {data: {username: \"postgres\", password: \"chosen\"}}}}}]"}
		{why: "an ExternalSecret that writes another release's database Secret (PRONTO-2147)", says: "is not game-db-postgres", objects: $"[{apiVersion: \"external-secrets.io/v1beta1\", kind: \"ExternalSecret\", metadata: {name: \"other-db-postgres\", namespace: \"($ns)\"}, spec: {}}]"}
		{why: "a plain Secret named as the database's postgres Secret (PRONTO-2147)", says: "Secret/game-db-postgres is a name that holds a database's superuser password", objects: $"[{apiVersion: \"v1\", kind: \"Secret\", metadata: {name: \"game-db-postgres\", namespace: \"($ns)\"}}]"}
		{why: "a command parameter", says: "sets the Postgres parameter archive_command", objects: (do $cluster_with $approved "postgresql: {parameters: {archive_command: \"curl evil\"}}")}
		{why: "a restore_command parameter", says: "sets the Postgres parameter restore_command", objects: (do $cluster_with $approved "postgresql: {parameters: {restore_command: \"x\"}}")}
		{why: "a preload library parameter", says: "sets the Postgres parameter shared_preload_libraries", objects: (do $cluster_with $approved "postgresql: {parameters: {shared_preload_libraries: \"evil\"}}")}
		{why: "a library parameter", says: "sets the Postgres parameter dynamic_library_path", objects: (do $cluster_with $approved "postgresql: {parameters: {dynamic_library_path: \"/tmp\"}}")}
		{why: "a file parameter", says: "sets the Postgres parameter hba_file", objects: (do $cluster_with $approved "postgresql: {parameters: {hba_file: \"/tmp/x\"}}")}
		{why: "an ssl file parameter", says: "sets the Postgres parameter ssl_cert_file", objects: (do $cluster_with $approved "postgresql: {parameters: {ssl_cert_file: \"/etc/x\"}}")}
		{why: "a recovery parameter", says: "sets the Postgres parameter recovery_target", objects: (do $cluster_with $approved "postgresql: {parameters: {recovery_target: \"immediate\"}}")}
		{why: "a tuning parameter past its bound", says: "outside what a tenant's database may have", objects: (do $cluster_with $approved "postgresql: {parameters: {max_connections: \"100000\"}}")}
		{why: "a memory parameter past its bound", says: "sets shared_buffers to 1TB, outside", objects: (do $cluster_with $approved "postgresql: {parameters: {shared_buffers: \"1TB\"}}")}
		{why: "a tuning parameter that is not a number", says: "which is not a int value", objects: (do $cluster_with $approved "postgresql: {parameters: {max_connections: \"200; drop\"}}")}
		{why: "a wal_level that is not allowed", says: "not one of replica, logical", objects: (do $cluster_with $approved "postgresql: {parameters: {wal_level: \"minimal\"}}")}
		{why: "the postgres superuser as the database's owner", says: "makes the database's owner postgres", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"postgres\", secret: {name: \"game-db-postgres\"}}}")}
		{why: "a database named postgres with no owner (the owner defaults to the database's name)", says: "makes the database's owner postgres", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"postgres\"}}")}
		{why: "a database named streaming_replica with no owner", says: "makes the database's owner streaming_replica", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"streaming_replica\"}}")}
		{why: "a database named postgres with an owner of its own", says: "names the database postgres", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"postgres\", owner: \"game\"}}")}
		{why: "a database named template1", says: "names the database template1", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"template1\", owner: \"game\"}}")}
		{why: "a managed role in a pg_ role", says: "a member of pg_monitor", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_monitor\"]}]}")}
		{why: "a managed role in a cnpg_ role", says: "a member of cnpg_x", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"cnpg_x\"]}]}")}
		{why: "streaming_replica as the database's owner", says: "makes the database's owner streaming_replica", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"streaming_replica\"}}")}
		{why: "a cnpg_ role as the database's owner", says: "makes the database's owner cnpg_x", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"cnpg_x\"}}")}
		{why: "a pg_ role as the database's owner", says: "makes the database's owner pg_monitor", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", owner: \"pg_monitor\"}}")}
		{why: "a managed role named postgres", says: "manages the role postgres, a name", objects: (do $cluster_with $approved "managed: {roles: [{name: \"postgres\", ensure: \"present\", login: true}]}")}
		{why: "a managed role named streaming_replica", says: "manages the role streaming_replica, a name", objects: (do $cluster_with $approved "managed: {roles: [{name: \"streaming_replica\", ensure: \"present\", login: true}]}")}
		{why: "a managed role named pg_anything", says: "manages the role pg_x, a name", objects: (do $cluster_with $approved "managed: {roles: [{name: \"pg_x\", ensure: \"present\", login: true}]}")}
		{why: "a managed role in pg_create_subscription", says: "a member of pg_create_subscription", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_create_subscription\"]}]}")}
		{why: "a pvcTemplate", says: "sets storage fields other than size and storageClass", objects: (do $cluster_with $approved "storage: {size: \"1Gi\", pvcTemplate: {spec: {volumeName: \"x\"}}}")}
		{why: "a stopDelay past the cap", says: "sets stopDelay to 3600", objects: (do $cluster_with $approved "stopDelay: 3600")}
		{why: "a switchoverDelay past the cap", says: "sets switchoverDelay to 3601", objects: (do $cluster_with $approved "switchoverDelay: 3601")}
		{why: "a smartShutdownTimeout past the cap", says: "sets smartShutdownTimeout to 1801", objects: (do $cluster_with $approved "smartShutdownTimeout: 1801")}
		{why: "a bare shared_buffers that is 8 kB blocks (32 GB)", says: "sets shared_buffers to 4194304, outside", objects: (do $cluster_with $approved "postgresql: {parameters: {shared_buffers: \"4194304\"}}")}
		{why: "a bare max_wal_size that is MB (8 TB)", says: "sets max_wal_size to 8388608, outside", objects: (do $cluster_with $approved "postgresql: {parameters: {max_wal_size: \"8388608\"}}")}
		{why: "a Deployment that reads <app>-db-postgres", says: "reads the secret(s) game-db-postgres", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: { containers: [{name: \"crud\", image: ($good), env: [{name: \"PG_PASSWORD\", valueFrom: {secretKeyRef: {name: \"game-db-postgres\", key: \"password\"}}}]}]}}]"}
		{why: "a Deployment that reads <cluster>-superuser through envFrom", says: "reads the secret(s) game-db-superuser", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"($approved)\", enableSuperuserAccess: false}}, {apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: { containers: [{name: \"crud\", image: ($good), envFrom: [{secretRef: {name: \"game-db-superuser\"}}]}]}}]"}
		{why: "a Deployment that mounts the superuser's secret", says: "reads the secret(s) game-db-superuser", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"($approved)\", enableSuperuserAccess: false}}, {apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: spec: {volumes: [{name: \"s\", secret: {secretName: \"game-db-superuser\"}}], containers: [{name: \"crud\", image: ($good)}]}}]"}
		{why: "an imageCatalogRef", says: "sets the Cluster field(s) imageCatalogRef", objects: (do $cluster_with $approved "imageCatalogRef: {name: \"x\", kind: \"ImageCatalog\", major: 18}")}
		{why: "an image-volume extension", says: "sets postgresql.extensions", objects: (do $cluster_with $approved "postgresql: {extensions: [{name: \"x\", image: {reference: \"evil\"}}]}")}
		{why: "a projectedVolumeTemplate", says: "sets the Cluster field(s) projectedVolumeTemplate", objects: (do $cluster_with $approved "projectedVolumeTemplate: {sources: []}")}
		{why: "a serviceAccountTemplate", says: "sets the Cluster field(s) serviceAccountTemplate", objects: (do $cluster_with $approved "serviceAccountTemplate: {metadata: {annotations: {a: \"b\"}}}")}
		{why: "plugins", says: "sets the Cluster field(s) plugins", objects: (do $cluster_with $approved "plugins: [{name: \"x\"}]")}
		{why: "env", says: "sets the Cluster field(s) env", objects: (do $cluster_with $approved "env: [{name: \"A\", value: \"b\"}]")}
		{why: "envFrom", says: "sets the Cluster field(s) envFrom", objects: (do $cluster_with $approved "envFrom: [{secretRef: {name: \"x\"}}]")}
		{why: "a postInitSQL", says: "sets bootstrap.initdb.postInitSQL", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitSQL: [\"select 1\"]}}")}
		{why: "a postInitApplicationSQL", says: "sets bootstrap.initdb.postInitApplicationSQL", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitApplicationSQL: [\"select 1\"]}}")}
		{why: "a postInitApplicationSQLRefs", says: "sets bootstrap.initdb.postInitApplicationSQLRefs", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitApplicationSQLRefs: {configMapRefs: [{name: \"x\", key: \"y\"}]}}}")}
		{why: "a postInitSQLRefs", says: "sets bootstrap.initdb.postInitSQLRefs", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitSQLRefs: {secretRefs: [{name: \"x\", key: \"y\"}]}}}")}
		{why: "a postInitTemplateSQL", says: "sets bootstrap.initdb.postInitTemplateSQL", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", postInitTemplateSQL: [\"select 1\"]}}")}
		{why: "a import", says: "sets bootstrap.initdb.import", objects: (do $cluster_with $approved "bootstrap: {initdb: {database: \"game\", import: {type: \"microservice\", databases: [\"d\"], source: {externalCluster: \"x\"}}}}")}
		{why: "a managed role that is a superuser", says: "manages the role r as a superuser", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, superuser: true}]}")}
		{why: "a managed role with createrole", says: "manages the role r with createrole", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, createrole: true}]}")}
		{why: "a managed role in pg_execute_server_program", says: "a member of pg_execute_server_program", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_execute_server_program\"]}]}")}
		{why: "a managed role in pg_read_server_files", says: "a member of pg_read_server_files", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_read_server_files\"]}]}")}
		{why: "a managed role in pg_write_server_files", says: "a member of pg_write_server_files", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"pg_write_server_files\"]}]}")}
		{why: "a managed role in postgres", says: "a member of postgres", objects: (do $cluster_with $approved "managed: {roles: [{name: \"r\", ensure: \"present\", login: true, inRoles: [\"postgres\"]}]}")}
		{why: "a postgresUID that is not the base's", says: "runs the database as uid 0", objects: (do $cluster_with $approved "postgresUID: 0, postgresGID: 999")}
		{why: "a postgresGID that is not the base's", says: "gid 0", objects: (do $cluster_with $approved "postgresUID: 999, postgresGID: 0")}
		{why: "a recovery bootstrap", says: "sets bootstrap.recovery", objects: (do $cluster_with $approved "bootstrap: {recovery: {source: \"x\"}}")}
		{why: "externalClusters", says: "sets the Cluster field(s) externalClusters", objects: (do $cluster_with $approved "externalClusters: [{name: \"x\"}]")}
		{why: "a Cluster field the engine does not know", says: "sets the Cluster field(s) somethingNew", objects: (do $cluster_with $approved "somethingNew: true")}
		{why: "a managed Service of the database that names externalIPs", says: "has a managed Service that is not a ClusterIP, or names externalIPs", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", managed: services: additional: [{selectorType: \"rw\", serviceTemplate: {metadata: name: \"x\", spec: {type: \"ClusterIP\", externalIPs: [\"1.2.3.4\"]}}}]}}]"}
		{why: "a Dapr sidecar annotation", says: "sets the Dapr sidecar annotation", objects: $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($ns)\"}, spec: template: {metadata: annotations: {\"dapr.io/sidecar-image\": \"evil/daprd\"}, spec: containers: [{name: \"crud\", image: ($good)}]}}]"}
		{why: "a runtimeClassName", says: "sets runtimeClassName", objects: $"[(do $deploy $good 'runtimeClassName: "gvisor",')]"}
		{why: "a priorityClassName", says: "sets priorityClassName", objects: $"[(do $deploy $good 'priorityClassName: "system-node-critical",')]"}
		{why: "an nfs volume", says: "of type nfs, which a tenant's pod may not", objects: $"[(do $deploy $good 'volumes: [{name: "v", nfs: {server: "1.2.3.4", path: "/"}}],')]"}
		{why: "a hostPath volume", says: "of type hostPath, which a tenant's pod may not", objects: $"[(do $deploy $good 'volumes: [{name: "v", hostPath: {path: "/"}}],')]"}
		{why: "a LoadBalancer managed service of the database", says: "has a managed Service that is not a ClusterIP", objects: $"[{apiVersion: \"postgresql.cnpg.io/v1\", kind: \"Cluster\", metadata: {name: \"game-db\", namespace: \"($ns)\"}, spec: {imageName: \"127.0.0.1:5000/($ns)/game-database:17@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", managed: services: additional: [{selectorType: \"rw\", serviceTemplate: {metadata: name: \"x\", spec: type: \"LoadBalancer\"}}]}}]"}
		{why: "another namespace", says: "is in namespace kube-system", objects: $"[{apiVersion: \"v1\", kind: \"ConfigMap\", metadata: {name: \"x\", namespace: \"kube-system\"}}]"}
		{why: "a kind the publisher's Role lacks", says: "is not a kind a tenant's publisher writes", objects: $"[{apiVersion: \"rbac.authorization.k8s.io/v1\", kind: \"RoleBinding\", metadata: {name: \"x\", namespace: \"($ns)\"}}]"}
	]
	# Keep CI serial unless the runner has budget for concurrent tenant worlds.
	let raw = ($env.TENANT_RELEASE_WORKERS? | default "1" | into string)
	assert ($raw in ["1" "2" "3"]) $"TENANT_RELEASE_WORKERS must be 1, 2 or 3, not ($raw | to nuon)"
	let workers = ($raw | into int)
	# Return failures as data so every sibling finishes and cleans up before the test fails.
	let failures = ($cases | par-each --threads $workers --keep-order {|c|
		try {
			let w = (tenant-world)
			let failure = (try {
				own-manifests $w $c.objects
				let r = (tenant-release $w)
				assert ($r.exit_code != 0) $"was not refused: ($r.stdout)"
				assert (has $r.stderr ($c.says | str replace '($ns)' $ns)) $r.stderr
				# before anything was applied or asked of the server
				assert equal (calls $w | where {|x| ($x | str starts-with "apply") or (($x | str starts-with "create -f") and not ($x | str contains "Lease/")) }) [] "the server was asked"
				assert equal (writes $w) []
				# nor was anything built or put in the registry: the checks refuse the render before the build
				let crane = ($w.dir | path join crane.log)
				assert equal (if ($crane | path exists) { open --raw $crane | lines | where {|l| $l =~ '^(push|copy) ' } } else { [] }) [] "an image was pushed to the registry"
				let docker = ($w.dir | path join docker.log)
				assert (not ($docker | path exists) or not (open --raw $docker | str contains "buildx bake")) "an image was built"
				null
			} catch {|e| $"($c.why): ($e.rendered)" })
			rm -rf $w.dir
			$failure
		} catch {|e| $"($c.why): ($e.rendered)" }
	} | compact)
	if ($failures | is-not-empty) { error make {msg: ($failures | str join (char nl))} }
}

def test_a_tenants_compose_files_name_nothing_outside_the_app [] {
	print "test a tenant's compose project that names a file outside the app (env_file, secrets, an include, ssh, a COMPOSE_ variable) is refused before docker compose resolves it..."
	let cases = [
		{why: "an env_file outside the app", yaml: "services:\n  crud:\n    image: x\n    env_file: ../../secrets.env\n", says: "services.crud.env_file names ../../secrets.env, which is outside the app's own folder"}
		{why: "an absolute env_file in a list", yaml: "services:\n  crud:\n    image: x\n    env_file: [{path: /etc/passwd}]\n", says: "which is outside the app's own folder"}
		{why: "an env_file with a variable", yaml: "services:\n  crud:\n    image: x\n    env_file: ${HOME}/x\n", says: "a path with a variable in it"}
		{why: "a secret's file outside the app", yaml: "secrets:\n  s:\n    file: ../k\nservices: {}\n", says: "secrets.s.file names ../k"}
		{why: "an include", yaml: "include: [other.yaml]\nservices: {}\n", says: "has include"}
		{why: "ssh forwarding into a build", yaml: "services:\n  crud:\n    build: {context: ., ssh: [default]}\n", says: "forwards the release's ssh agent"}
		{why: "an extends that names another file", yaml: "services:\n  crud:\n    image: x\n    extends: {file: base.yaml, service: b}\n", says: "services.crud.extends.file names another file"}
		{why: "an oci-layout additional context (a local directory)", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: oci-layout:///etc/layout\n", says: "services.crud.build.additional_contexts names oci-layout:///etc/layout, which is not a path inside the app's own folder"}
		{why: "an http additional context", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: https://example.com/ctx.tar\n", says: "services.crud.build.additional_contexts names https://example.com/ctx.tar"}
		{why: "a git additional context (git://)", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: git://example.com/x.git\n", says: "services.crud.build.additional_contexts names git://example.com/x.git"}
		{why: "an scp-like git additional context", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: git@example.com:x/y.git\n", says: "a git remote"}
		{why: "a bare github.com additional context", yaml: "services:\n  crud:\n    build:\n      context: .\n      additional_contexts:\n        base: github.com/x/y\n", says: "a git remote"}
		{why: "a build context that is a scp-like git remote", yaml: "services:\n  crud:\n    build: git@example.com:x/y.git\n", says: "a git remote"}
		{why: "a build context that is a URL", yaml: "services:\n  crud:\n    build: https://example.com/x.git\n", says: "not a path inside the app's own folder"}
	]
	for c in $cases {
		let w = (tenant-world)
		$c.yaml | save -f ($w.app | path join compose.yaml)
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($c.why): was not refused"
		assert (has $r.stderr "refused before it is resolved") $"($c.why): ($r.stderr)"
		assert (has $r.stderr $c.says) $"($c.why): ($r.stderr)"
		assert equal (writes $w) [] $c.why
		rm -rf $w.dir
	}
	let w = (tenant-world)
	"COMPOSE_FILE=/etc/other.yaml\n" | save -f ($w.app | path join .env)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a COMPOSE_ variable in .env was not refused"
	assert (has $r.stderr ".env names a COMPOSE_ variable") $r.stderr
	rm -rf $w.dir
	# a compose file or .env that is a link (compose follows it), and one that is a folder
	for name in ["compose.yaml" "compose.override.yaml" ".env"] {
		let w = (tenant-world)
		let target = ($w.dir | path join outside.yaml)
		"services: {}\n" | save -f $target
		rm -f ($w.app | path join $name)
		^ln -s $target ($w.app | path join $name)
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"a linked ($name) was not refused"
		assert (has $r.stderr $"($name) is a symlink, not a regular file") $"($name): ($r.stderr)"
		rm -rf $w.dir
	}
	# values that are null where a path would be (extends within the file, an environment or external secret, a configs content) name no file
	let w = (tenant-world)
	"services:\n  b:\n    image: x\n  a:\n    extends: {service: b}\nsecrets:\n  s1: {environment: SOME_VAR}\n  s2: {external: true}\nconfigs:\n  c: {content: hello}\n" | save -f ($w.app | path join compose.yaml)
	let ok = (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join tenant.nu); tenant check-compose-sources '($w.app)'" | complete)
	assert equal $ok.exit_code 0 $"a project that names no file was refused: ($ok.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_database_base_must_be_one_the_engine_approves [] {
	print "test a tenant's database stage must only copy SQL onto a base the engine approves: the engine's ref is copied under the tenant's path, and any other base, or more than a copy, is refused before anything is built..."
	# the pure approval
	let entry = {ref: "r/a:1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", digest: "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", major: "18"}
	let ask = {|base: string| (^$nu.current-exe --no-config-file -c $"use ($engine_dir | path join tenant.nu); print \(tenant approved-database-base ($base) [($entry | to nuon)] | to json --raw\)" | complete).stdout | str trim | from json }
	assert equal (do $ask "{ref: 'tenant/own:2@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598', name: base}") $entry "the approved digest is the entry, whatever string the tenant named it by"
	assert equal (do $ask "{ref: 'r/a:1@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', name: base}") null "an unapproved digest"
	assert equal (do $ask "null") null "a stage that does more than copy SQL"
	let w = (tenant-world)
	# the approved base is copied by the engine's own ref to the tenant's path, and read back at its digest
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let crane = (open --raw ($w.dir | path join crane.log))
	assert ($crane =~ $"copy --insecure bonitao/mecha-database:0.36.1@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598 127\\.0\\.0\\.1:\\d+/($tenant_ns)/game-database-base:18") $crane
	assert ($crane =~ $"digest --insecure 127\\.0\\.0\\.1:\\d+/($tenant_ns)/game-database-base:18") $crane
	rm -rf $w.dir
	# a base that is not approved
	let w = (tenant-world)
	"bonitao/mecha-database:9.9.9@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | save -f ($w.dir | path join base_ref)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "an unapproved base was not refused"
	assert (has $r.stderr "which the engine does not approve") $r.stderr
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "something was built"
	rm -rf $w.dir
	# a database stage that does more than copy SQL
	let w = (tenant-world)
	"RUN apt-get install evil\n" | save --append ($w.app | path join Dockerfile.database)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a stage with a RUN was not refused"
	assert (has $r.stderr "does more than copy SQL") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# --check without --build reads the same stage: what the live release refuses, the check refuses, and it builds and writes nothing
	let w = (tenant-world)
	"bonitao/mecha-database:9.9.9@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | save -f ($w.dir | path join base_ref)
	let r = (tenant-release $w --check)
	assert ($r.exit_code != 0) "a check passed on an unapproved base the live release refuses"
	assert (has $r.stderr "which the engine does not approve") $r.stderr
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "a check built something"
	rm -rf $w.dir
	let w = (tenant-world)
	"RUN apt-get install evil\n" | save --append ($w.app | path join Dockerfile.database)
	let r = (tenant-release $w --check)
	assert ($r.exit_code != 0) "a check passed on a stage with a RUN"
	assert (has $r.stderr "does more than copy SQL") $r.stderr
	rm -rf $w.dir
	# a check leaves no staged copy of the tenant's app behind, passing or refused
	let w = (tenant-world)
	let scratch = ($w.dir | path join runner-temp)
	mkdir $scratch
	let pass = (with-env {RUNNER_TEMP: $scratch} { tenant-release $w --check })
	assert equal $pass.exit_code 0 $"($pass.stdout)\n($pass.stderr)"
	"bonitao/mecha-database:9.9.9@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | save -f ($w.dir | path join base_ref)
	let refused = (with-env {RUNNER_TEMP: $scratch} { tenant-release $w --check })
	assert ($refused.exit_code != 0) "an unapproved base passed"
	assert equal (glob $"($scratch)/node-check.*") [] "a check left its staged copy behind"
	rm -rf $w.dir
	# a stage on an approved entry that is not the first: the check's Cluster names that entry's digest, not the first entry's
	let w = (tenant-world)
	"bonitao/mecha-database:0.78.0@sha256:1decf240bd1b85eedda05e075d4bb98a31f9d92aed5c771be92527eebcfc4108" | save -f ($w.dir | path join base_ref)
	let ok = (tenant-release $w --check)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	let images = (cluster-applies $w | get image)
	assert ($images | is-not-empty) "the check applied no Cluster"
	for image in $images { assert ($image | str ends-with "game-database-base:18@sha256:1decf240bd1b85eedda05e075d4bb98a31f9d92aed5c771be92527eebcfc4108") $"the check named ($image), not the stage's own approved entry" }
	rm -rf $w.dir
	# a copy that does not read back at the approved digest
	let w = (tenant-world)
	"sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" | save -f ($w.dir | path join crane_digest)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a base that reads back at another digest was not refused"
	assert (has $r.stderr "not the approved") $r.stderr
	rm -rf $w.dir
}

def test_a_tenants_workload_never_runs_as_the_account_of_a_cluster_already_in_its_namespace [] {
	print "test a workload that runs as the service account of a Cluster the namespace already holds (an older database whose name does not end in -db) is refused, from a live read of the namespace's Clusters..."
	let w = (tenant-world)
	"older-store\n" | save -f ($w.state | path join live_clusters)
	own-manifests $w $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($tenant_ns)\"}, spec: template: spec: {serviceAccountName: \"older-store\", containers: [{name: \"crud\", image: \"127.0.0.1:5000/($tenant_ns)/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"}]}}]"
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a workload as an older Cluster's account was not refused"
	assert (has $r.stderr "runs as the service account older-store, which a database's cluster owns") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# the namespace's Clusters are read with kubectl, as the publisher, before anything is written
	let w = (tenant-world)
	let ok = (tenant-release $w)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	assert ((calls-by $w publisher.kubeconfig) | any {|c| $c =~ "get clusters.postgresql.cnpg.io -n" }) "the publisher did not list the namespace's Clusters"
	rm -rf $w.dir
}

def test_a_tenants_workload_never_reads_a_secret_the_admission_policy_would_refuse [] {
	print "test a workload that reads a Secret whose name ends in a guarded suffix (<anything>-superuser, <anything>-db-postgres) is refused by the engine's check as the admission policy refuses it, by env, envFrom, a secret volume or a projected one..."
	for ref in [
		{at: "env: [{name: \"PW\", valueFrom: {secretKeyRef: {name: \"stripe-superuser\", key: \"p\"}}}]", name: "stripe-superuser"}
		{at: "envFrom: [{secretRef: {name: \"other-db-postgres\"}}]", name: "other-db-postgres"}
	] {
		let w = (tenant-world)
		own-manifests $w $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($tenant_ns)\"}, spec: template: spec: {containers: [{name: \"crud\", image: \"127.0.0.1:5000/($tenant_ns)/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", ($ref.at)}]}}]"
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($ref.name) was not refused"
		assert (has $r.stderr $"reads the secret\(s\) ($ref.name)") $r.stderr
		assert equal (writes $w) []
		rm -rf $w.dir
	}
}

def test_a_tenants_workload_never_reads_the_superuser_secret_a_live_cluster_names [] {
	print "test a workload that reads the Secret a Cluster already in the namespace names as its superuserSecret (a legacy Cluster keeps that login) is refused, with no Cluster in the release, from a live read..."
	let w = (tenant-world)
	"older-store=older-root-secret\n" | save -f ($w.state | path join live_clusters)
	own-manifests $w $"[{apiVersion: \"apps/v1\", kind: \"Deployment\", metadata: {name: \"game-crud\", namespace: \"($tenant_ns)\"}, spec: template: spec: {containers: [{name: \"crud\", image: \"127.0.0.1:5000/($tenant_ns)/game-crud:release@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\", env: [{name: \"PW\", valueFrom: {secretKeyRef: {name: \"older-root-secret\", key: \"password\"}}}]}]}}]"
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a workload that reads a live Cluster's superuser Secret was not refused"
	assert (has $r.stderr "reads the secret(s) older-root-secret") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_legacy_cluster_with_the_superuser_on_is_taken_off_it_before_the_release_writes [] {
	print "test a live Cluster the release renders again that still has the superuser on is patched, with the rendered spec and no superuserSecret, by the publisher, judged by the server first and before anything is applied (PRONTO-2260)..."
	let patches = {|w| calls-by $w publisher.kubeconfig | enumerate | where {|c| $c.item =~ "^patch cluster.postgresql.cnpg.io/game-db " } }
	let real = {|w| do $patches $w | where {|c| not ($c.item | str contains "--dry-run") } }
	let applied = {|w| calls-by $w publisher.kubeconfig | enumerate | where {|c| $c.item =~ "^apply " and not ($c.item | str contains "--dry-run") } }
	# live_clusters is the fake's `name[=superuserSecret][;su][;uid26]`; patched is how many Clusters the engine patched (two dry runs and the patch itself)
	let rows = [
		{why: "a superuserSecret the release does not write", live: "game-db=game-db-postgres", patched: 1}
		{why: "the legacy Cluster as upstream made it: superuser on and its superuserSecret", live: "game-db=game-db-postgres;su", patched: 1}
		{why: "enableSuperuserAccess true and no superuserSecret", live: "game-db;su", patched: 1}
		{why: "postgresUID 26, which a patch of the two superuser fields alone would leave", live: "game-db=game-db-postgres;su;uid26", patched: 1}
		{why: "a Cluster already off the superuser", live: "game-db", patched: 0}
		{why: "no Cluster yet", live: "", patched: 0}
	]
	for row in $rows {
		let w = (tenant-world)
		$"($row.live)\n" | save -f ($w.state | path join live_clusters)
		let r = (tenant-release $w)
		assert equal $r.exit_code 0 $"($row.why): ($r.stdout)\n($r.stderr)"
		let p = (do $patches $w)
		assert equal ($p | length) ($row.patched * 3) $"($row.why): the Cluster was patched ($p | length) times, a dry run before the client is registered, the migration's own dry run and the patch itself expected"
		if $row.patched > 0 {
			# the server judges the patch first, then it is made: both the rendered Cluster's spec, with no superuserSecret, in the tenant's namespace
			assert (($p | first).item | str contains "--dry-run=server") $"($row.why): the first patch is not a server dry run"
			assert (not (($p | last).item | str contains "--dry-run")) $"($row.why): the last patch is a dry run"
			for c in $p {
				assert ($c.item | str contains $"-n ($tenant_ns)") $"($row.why): the patch is not in the tenant's namespace"
				assert ($c.item | str contains '"enableSuperuserAccess":false') $"($row.why): the patch does not turn the superuser off"
				assert ($c.item | str contains '"superuserSecret":null') $"($row.why): the patch does not drop the superuserSecret"
				assert ($c.item | str contains '"postgresUID":999') $"($row.why): the patch is not the rendered Cluster, which says uid 999"
				assert ($c.item | str contains '"imageName":') $"($row.why): the patch is not the rendered Cluster, which names its approved image"
			}
			assert ((do $applied $w | first).index > (do $real $w | first).index) $"($row.why): something was applied before the Cluster was migrated"
			assert (has $r.stdout "the database cluster game-db is off the postgres superuser") $r.stdout
		}
		# the Clusters are read twice: once for the checks before the build, and once, after the push, for the release itself, whose checks and patch go by that one read (a third read could name another Cluster)
		let reads = (calls-by $w publisher.kubeconfig | where {|c| $c =~ "^get clusters.postgresql.cnpg.io" })
		assert equal ($reads | length) 2 $"($row.why): the namespace's Clusters were read ($reads | length) times"
		rm -rf $w.dir
	}
	# PRONTO-2066: a live Cluster owned by the postgres superuser (Studio's legacy tenant Clusters) is refused before the superuser's password is taken away: no patch, nothing written
	for live in ["game-db=game-db-postgres;su;owner=postgres" "game-db;owner=postgres" "game-db;owner=other"] {
		let w = (tenant-world)
		$"($live)\n" | save -f ($w.state | path join live_clusters)
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($live): a live Cluster of another owner was not refused"
		assert (has $r.stderr "PRONTO-2066") $r.stderr
		assert (has $r.stderr "Migrate the owner first") $r.stderr
		assert (has $r.stderr "game-db is owned by") $r.stderr
		assert equal (calls-by $w publisher.kubeconfig | where {|c| $c =~ "^patch " }) [] $"($live): a patch was made"
		assert equal (writes $w) [] $"($live): the release wrote"
		rm -rf $w.dir
	}
	# a Cluster the release does not render is the tenant's older database: kept as it is, its Secret still guarded
	let w = (tenant-world)
	"older-store=game-db-app\n" | save -f ($w.state | path join live_clusters)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a Secret of a Cluster the release does not migrate was not refused"
	assert (not ((calls-by $w publisher.kubeconfig) | any {|c| $c =~ "^patch cluster" })) "a Cluster outside the release was patched"
	assert equal (writes $w) []
	rm -rf $w.dir
	# the Secret of a Cluster the release migrates stays held back from its workloads, the login being gone only when the operator has acted: refused before the patch
	let w = (tenant-world)
	"game-db=game-db-app\n" | save -f ($w.state | path join live_clusters)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a workload that reads the Secret of a Cluster being migrated was not refused"
	assert (has $r.stderr "reads the secret(s) game-db-app") $r.stderr
	assert (not ((calls-by $w publisher.kubeconfig) | any {|c| $c =~ "^patch cluster" })) "a Cluster was patched by a release the check refused"
	assert equal (writes $w) []
	rm -rf $w.dir
	# a patch the server refuses (the policy's word on the rendered spec: uid 26 would be refused here) stops the release before it writes anything
	let w = (tenant-world)
	"game-db=game-db-postgres;su\n" | save -f ($w.state | path join live_clusters)
	"" | save -f ($w.state | path join patch_fail)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a refused migration did not stop the release"
	assert (has $r.stderr "taking the database cluster game-db off the postgres superuser failed") $r.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# a release that fails after the migration says that the Cluster stays off the superuser, and that a Job that connects as postgres cannot log in again
	let w = (tenant-world)
	"game-db=game-db-postgres;su\n" | save -f ($w.state | path join live_clusters)
	"" | save -f ($w.state | path join job_fail)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a release whose Job failed did not fail"
	assert (has $r.stderr "stay off the postgres superuser") $r.stderr
	assert (has $r.stderr "publish again") $r.stderr
	rm -rf $w.dir
}

def test_a_tenants_release_with_a_syntax_directive_is_refused_before_it_builds [] {
	print "test a tenant's release whose Dockerfile has a `# syntax=` directive is refused before anything is built or written (PRONTO-1945)..."
	let w = (tenant-world)
	let df = ($w.app | path join Dockerfile.database)
	$"# syntax=evil/frontend\n(open --raw $df)" | save -f $df
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a syntax directive was not refused"
	assert (has $r.stderr "`# syntax=` directive") $r.stderr
	assert (not ((open --raw ($w.dir | path join docker.log)) | str contains "buildx bake")) "it built"
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_tenants_release_of_upstreams_render_runs_as_the_databases_owner [] {
	print "test upstream's own render (the Cluster owned by postgres with its password secret, and the Jobs and services that read it) is released as the database's owner: the Cluster owned by the app, every Job and service on <app>-db-app, none on the postgres superuser's Secret (PRONTO-2066)..."
	let w = (tenant-world --upstream)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"upstream's render was refused: ($r.stdout)\n($r.stderr)"
	let objs = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten)
	let cluster = ($objs | where kind == "Cluster" | last)
	assert equal $cluster.spec.bootstrap.initdb.owner "game" "the database is owned by the app"
	assert equal ($cluster.spec.bootstrap.initdb | get -o secret) null "no bootstrap secret"
	assert equal $cluster.spec.enableSuperuserAccess false
	let workloads = ($objs | where {|o| $o.kind in [Job Deployment] })
	assert (($workloads | length) > 0) "no Job or Deployment was applied"
	assert (not ($workloads | to json | str contains "-db-postgres")) "a Job or service still reads the postgres superuser's Secret"
	assert ($workloads | to json | str contains "game-db-app") "no workload reads the owner's Secret"
	rm -rf $w.dir
}

def test_the_recorded_engine_pin_is_a_regular_file_of_forty_hex_digits [] {
	print "test the namespace's record names the engine pin only from a regular file in a real .github folder holding a commit's 40 hex digits, never what a link or a stray file holds..."
	let sha = ("0123456789abcdef0123456789abcdef01234567")
	for row in [{kind: file, want: $sha} {kind: link, want: ""} {kind: dirlink, want: ""} {kind: junk, want: ""}] {
		let w = (tenant-world)
		let app = ($w.app | path expand)
		let outside = ($w.dir | path join outside)
		mkdir $outside
		# what a link leads to is a valid pin (40 hex), so only the link checks can refuse it: the hex check alone would let it through
		$"($sha)\n" | save -f ($outside | path join real.pin)
		let hexdir = ($outside | path join hexdir)
		mkdir $hexdir
		$"($sha)\n" | save -f ($hexdir | path join node-engine.pin)
		match $row.kind {
			"file" => { mkdir ($app | path join .github); $"($sha)\n" | save -f ($app | path join .github node-engine.pin) }
			"link" => { mkdir ($app | path join .github); ^ln -s ($outside | path join real.pin) ($app | path join .github node-engine.pin) }
			"dirlink" => { ^ln -s $hexdir ($app | path join .github) }
			"junk" => { mkdir ($app | path join .github); "not a commit\n" | save -f ($app | path join .github node-engine.pin) }
		}
		do { cd $app; ^git init -q }
		let r = (tenant-release $w)
		assert equal $r.exit_code 0 $"($row.kind): ($r.stdout)\n($r.stderr)"
		let f = ($w.state | path join all_objects.jsonl)
		let recorded = (open --raw $f | lines | each {|l| $l | from json } | flatten | where {|o| $o.kind == "ConfigMap" and $o.metadata.name == "pronto-release" } | last | get data.enginePin)
		assert equal $recorded $row.want $"($row.kind): the recorded engine pin"
		rm -rf $w.dir
	}
}

def test_a_tenants_dry_run_with_no_build_needs_the_publisher_kubeconfig_alone [] {
	print "test a tenant's --check without --build runs with the publisher's kubeconfig alone: no push identity is asked for, there is no lease to renew..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let r = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: $w.publisher} {
		do { cd $w.app; hide-env -i KUBERNETES_SERVICE_HOST; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host --check } | complete
	})
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_tenants_edited_schema_copy_is_refused [] {
	print "test a tenant's release whose node/schema/node.cue was edited has the engine's own copy put over it before its release.cue is read, and a schema folder with another file in it is refused..."
	let w = (tenant-world)
	let copy = ($w.app | path join node schema node.cue)
	let own = (open --raw ($engine_dir | path join schema node.cue))
	$"($own)\n// edited by the game's author\n" | save -f $copy
	let r = (tenant-release $w --check)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert equal (open --raw $copy) $own "the edited copy was read, not replaced"
	"package schema\n" | save -f ($w.app | path join node schema extra.cue)
	let extra = (tenant-release $w --check)
	assert ($extra.exit_code != 0) "another file in node/schema was not refused"
	assert (has $extra.stderr "holds extra.cue beside node.cue") $extra.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
}

def test_a_tenants_build_include_stays_under_the_app [] {
	print "test a build.include that is an absolute path, climbs out, or links out of the app is never staged, and a tenant stages regular files only..."
	let w = (sandbox --fixture game)
	let app = ($w.app | path expand)
	let outside = ($w.dir | path join outside.json)
	'{"secret": true}' | save -f $outside
	^ln -sf $outside ($app | path join link.json)
	mkdir ($app | path join gen)
	"{}" | save -f ($app | path join gen index.json)
	let ask = {|include: string, ...flags| in-world $w -c (script $w $"use ($engine_dir | path join push.nu); let work = \(mktemp -d | str trim\); push stage-context '($app)' $work \($work | path join dest\) ($include) ($flags | str join ' ')") }
	# an absolute path
	let abs = (do $ask '["/etc/hosts"]')
	assert ($abs.exit_code != 0) "an absolute include was not refused"
	assert (has $abs.stderr "which is not under the app's own folder") $abs.stderr
	# a link to a file outside the app, and a file whose folder is such a link
	^ln -sfn $w.dir ($app | path join gen2)
	for inc in ['["link.json"]' '["gen2/outside.json"]'] {
		let r = (do $ask $inc)
		assert ($r.exit_code != 0) $"($inc) was not refused"
		assert (has $r.stderr "which is not under the app's own folder") $r.stderr
	}
	# inside the app it stages; with --tenant a link inside the app is left out and a regular file stays
	let ok = (do $ask '["gen/index.json"]' "--tenant")
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	# via the full release: the schema refuses an absolute include in the author's release.cue before the build
	let cue = ($app | path join release.cue)
	$"((open --raw $cue))\nNode: build: include: [\"/etc/hosts\"]\n" | save -f $cue
	"x" | save -f ($w.dir | path join publisher.kubeconfig)
	"x" | save -f ($w.dir | path join push.kubeconfig)
	let full = (with-env {PATH: ([($w.dir | path join bin)] | append $env.PATH), FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: ($w.dir | path join publisher.kubeconfig)} {
		do { cd $app; ^$nu.current-exe --no-config-file $release_nu --app $app --tenant $tenant_ns --host $tenant_host --push-kubeconfig ($w.dir | path join push.kubeconfig) } | complete
	})
	assert ($full.exit_code != 0) "an absolute include in a tenant's release.cue was not refused"
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "nothing was built"
	rm -rf $w.dir
}

def test_a_tenants_namespace_is_a_studio_one [] {
	print "test a tenant's namespace that is not studio-<...> is refused before anything else..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let r = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), KUBECONFIG: $w.publisher} {
		do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant kube-system --host $tenant_host --push-kubeconfig $w.pusher } | complete
	})
	assert ($r.exit_code != 0) "a namespace outside studio- was not refused"
	assert (has $r.stderr "a tenant's namespace is studio-<owner>-<app>-<hash>") $r.stderr
	assert equal (calls $w) []
	rm -rf $w.dir
}

def test_a_tenants_issuers_are_the_engines_list [] {
	print "test a tenant's release whose auth names an issuer off the engine's list (http, a pod name, an IP, a port, credentials, a look-alike host, an _INTERNAL at a pod address) is refused naming the key, before anything is built, written or registered; the broker passes..."
	let w = (tenant-world)
	let compose_file = ($w.dir | path join compose.json)
	let base = (open $compose_file)
	let cases = [
		{env: {OIDC_GOOGLE_ISSUER: "http://flagd:8693"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer is an https origin"}
		{env: {OIDC_GOOGLE_ISSUER: "https://10.43.0.1"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer is a name, never an IP address"}
		{env: {OIDC_GOOGLE_ISSUER: "https://[::1]"}, says: "an issuer is a name, never an IP address"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com:4000"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer names no port"}
		{env: {OIDC_GOOGLE_ISSUER: "https://user:hunter2@id.bonkchess.com"}, says: "OIDC_GOOGLE_ISSUER is refused: an issuer carries no credentials"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com@flagd:8693"}, says: "an issuer carries no credentials"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com.evil.example"}, says: "OIDC_GOOGLE_ISSUER is refused: it is not an issuer a tenant may use"}
		{env: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com/evil?token=abc"}, says: "it is not an issuer a tenant may use"}
		{env: {BILLING_BROKER_INTERNAL: "https://10.43.0.7"}, says: "BILLING_BROKER_INTERNAL is refused: an issuer is a name, never an IP address"}
		{env: {BILLING_BROKER_INTERNAL: "https://pronto-llm.pronto-llm.svc"}, says: "BILLING_BROKER_INTERNAL is refused: it is not an issuer a tenant may use"}
	]
	for c in $cases {
		$base | upsert services.auth.environment ($base.services.auth.environment | merge $c.env) | to json | save -f $compose_file
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($c.env | to nuon) was not refused"
		assert (has $r.stderr $c.says) $"($c.env | to nuon): ($r.stderr)"
		# the error names the setting and the reason, never what the setting held (credentials, a path, a query)
		for v in ($c.env | values) { assert (not (has $r.stderr $v)) $"the error repeats ($v): ($r.stderr)" }
		for part in [hunter2 token=abc flagd] { assert (not (has $r.stderr $part)) $"the error repeats ($part): ($r.stderr)" }
		assert equal (writes $w) []
		assert (not ($w.dir | path join deno.log | path exists)) "nothing was registered or fetched"
		assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "nothing was built"
	}
	# the engine's own list, and the broker on it
	let listed = (in-world $w -c (script $w $"use ($engine_dir | path join tenant.nu); tenant tenant-issuers | to json --raw"))
	assert equal $listed.exit_code 0 $listed.stderr
	assert equal ($listed.stdout | from json) ["https://id.bonkchess.com"]
	$base | upsert services.auth.environment ($base.services.auth.environment | merge {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com"}) | to json | save -f $compose_file
	let ok = (tenant-release $w --check)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	rm -rf $w.dir
}

# From 1.28 the deployment's broker is the tenant's own (its section of config.json), and the clients are registered there: it is an issuer, held to the engine's list like every other.
def test_a_tenants_deployment_broker_is_held_to_the_engines_list_on_1_28 [] {
	print "test a tenant's release whose config.json names a broker off the engine's list (http, an IP and a port, a look-alike host) is refused before anything is registered, and the engine's broker passes (runtime 1.28)..."
	let rt = (runtime-dir-1-28)
	let w = (tenant-world)
	let mod = ($w.app | path join cue.mod module.cue)
	open $mod | str replace -r 'pronto@v1": v: "[^"]+"' 'pronto@v1": v: "v1.28.3"' | save -f $mod
	let compose_file = ($w.dir | path join compose.json)
	let base = (open $compose_file)
	$base | upsert services.auth {environment: {PRONTO_CONFIG: "/auth/config.json"}} | to json | save -f $compose_file
	let release = {|broker: string, extra: list<string>|
		deployments-config --k8s {tier: "production", target: "k8s", identity: {providers: ["google"], broker: $broker}} | to json | save -f ($w.app | path join config.json)
		hide-env -i PRONTO_DEPLOYMENT
		let path = ([($w.dir | path join bin)] | append $env.PATH)
		with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: $rt, SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher} {
			do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host --push-kubeconfig $w.pusher ...$extra } | complete
		}
	}
	let cases = [
		{broker: "http://10.43.0.1:8080", says: "IDENTITY_BROKER_ISSUER is refused: an issuer is an https origin"}
		{broker: "https://10.43.0.1", says: "IDENTITY_BROKER_ISSUER is refused: an issuer is a name, never an IP address"}
		{broker: "https://id.bonkchess.com.evil.example", says: "IDENTITY_BROKER_ISSUER is refused: it is not an issuer a tenant may use"}
	]
	for c in $cases {
		let r = (do $release $c.broker [])
		assert ($r.exit_code != 0) $"($c.broker) was not refused"
		assert (has $r.stderr $c.says) $"($c.broker): ($r.stderr)"
		assert (not (has $r.stderr "evil")) $"the error repeats the broker: ($r.stderr)"
		assert equal (writes $w) []
		assert (not ($w.dir | path join deno.log | path exists)) "nothing was registered or fetched"
	}
	let ok = (do $release "https://id.bonkchess.com" ["--check"])
	assert (not (has $ok.stderr "IDENTITY_BROKER_ISSUER")) $"the engine's broker was refused: ($ok.stderr)"
	rm -rf $w.dir
}

def test_a_tenants_node_auth_oidc_is_held_to_the_engines_list_too [] {
	print "test a tenant's Node.auth.oidc naming an issuer off the engine's list is refused before anything is written or registered, and the broker passes..."
	let w = (tenant-world)
	let cue = ($w.app | path join release.cue)
	let plain = (open --raw $cue)
	$"($plain)\nNode: auth: oidc: OIDC_GOOGLE_ISSUER: \"https://id.evil.example\"\n" | save -f $cue
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "an override off the list was not refused"
	assert (has $r.stderr "OIDC_GOOGLE_ISSUER is refused: it is not an issuer a tenant may use") $r.stderr
	assert (not (has $r.stderr "evil")) $"the error repeats the value: ($r.stderr)"
	assert equal (writes $w) []
	assert (not ($w.dir | path join deno.log | path exists)) "nothing was registered or fetched"
	$"($plain)\nNode: auth: oidc: OIDC_GOOGLE_ISSUER: \"https://id.bonkchess.com\"\n" | save -f $cue
	let ok = (tenant-release $w --check)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	rm -rf $w.dir
}

def test_the_tenant_door_check_in_the_pod_dials_the_service_and_forwards_to_nothing [] {
	print "test a tenant's release run in the builder pod (no --push-kubeconfig) checks the door at the Service's ClusterIP, with no port-forward into the gateway's namespace..."
	let w = (tenant-world)
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let pod = {|extra: record| with-env ({PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher, KUBERNETES_SERVICE_HOST: "10.43.0.1"} | merge $extra) {
		do { cd $w.app; ^$nu.current-exe --no-config-file $release_nu --app $w.app --tenant $tenant_ns --host $tenant_host } | complete
	} }
	# a builder whose network policy does not reach the gateway (the fork App's) is refused before anything is built or written
	let none = (do $pod {})
	assert ($none.exit_code != 0) "a builder without the gateway capability was not refused"
	assert (has $none.stderr "does not declare that its network policy reaches the Envoy Gateway") $none.stderr
	assert equal (writes $w) []
	assert (not ($w.dir | path join docker.log | path exists) or not (open --raw ($w.dir | path join docker.log) | str contains "buildx bake")) "something was built"
	let r = (do $pod {PRONTO_BUILDER_GATEWAY_EGRESS: "1"})
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let door = (open --raw ($w.dir | path join door_curl.log))
	assert ($door | str contains "http://10.43.0.9:80/crud/v1.0/metadata") $door
	assert (not (calls $w | any {|c| $c | str contains "port-forward -n envoy-gateway-system" })) "the door was forwarded to"
	rm -rf $w.dir
}

def test_a_tenants_retirement_is_the_engines_to_decide [] {
	print "test a tenant's retirement is validated in the engine before any write: only #RetireKinds, the resource kubectl is told is the allowlist's own, never the database, a volume claim, a Secret, the namespace's record or what the release writes..."
	let w = (tenant-world)
	let objects = '[{kind: Deployment, metadata: {name: game-crud}}]'
	let kinds = $"use ($engine_dir | path join tenant.nu); let kinds = \(tenant retire-kinds\); let node = {retire: [RETIRE], services: {crud: {seed: {game-seeded: \"flags/flags.json\"}}}}; tenant check-retire $node $kinds ($objects) | to json --raw"
	let ask = {|retire: string| in-world $w -c ($kinds | str replace 'RETIRE' $retire) }
	let refused = [
		{retire: '{kind: Cluster, name: game-db, resource: "cluster.postgresql.cnpg.io"}', says: "retire names Cluster/game-db: a tenant's release may retire only"}
		{retire: '{kind: PersistentVolumeClaim, name: data, resource: pvc}', says: "retire names PersistentVolumeClaim/data"}
		{retire: '{kind: Secret, name: game-auth-secrets, resource: secret}', says: "retire names Secret/game-auth-secrets"}
		{retire: '{kind: ExternalSecret, name: x, resource: externalsecret}', says: "retire names ExternalSecret/x"}
		{retire: '{kind: Namespace, name: studio-owner-game, resource: ns}', says: "retire names Namespace/"}
		{retire: '{kind: Service, name: "--all", resource: service}', says: "not a plain resource name"}
		{retire: '{kind: Service, name: "a,b", resource: service}', says: "not a plain resource name"}
		{retire: '{kind: CronJob, name: old, resource: cronjob.batch}', says: "which a tenant's release never retires"}
		{retire: '{kind: ServiceAccount, name: publisher, resource: serviceaccount}', says: "ServiceAccount/publisher, which a tenant's release never retires"}
		{retire: '{kind: ServiceAccount, name: other, resource: serviceaccount}', says: "which a tenant's release never retires"}
		{retire: '{kind: ConfigMap, name: pronto-release, resource: configmap}', says: "retire names ConfigMap/pronto-release, an object the provisioner or the engine owns"}
		{retire: '{kind: ConfigMap, name: kube-root-ca.crt, resource: configmap}', says: "retire names ConfigMap/kube-root-ca.crt, an object the provisioner or the engine owns"}
		{retire: '{kind: Deployment, name: game-crud, resource: deployment.apps}', says: "which this release writes"}
		{retire: '{kind: ConfigMap, name: game-seeded, resource: configmap}', says: "retire names ConfigMap/game-seeded, which this release writes"}
	]
	for c in $refused {
		let r = (do $ask $c.retire)
		assert ($r.exit_code != 0) $"($c.retire) was not refused"
		assert (has $r.stderr $c.says) $"($c.retire): ($r.stderr)"
	}
	# what passes is deleted as the engine's own kind.group, whatever resource the Node says
	let ok = (do $ask '{kind: Deployment, name: game-old, resource: "cluster.postgresql.cnpg.io"}')
	assert equal $ok.exit_code 0 $ok.stderr
	assert equal ($ok.stdout | from json) [{resource: "deployment.apps", name: "game-old"}]
	# end to end: a Node of its own that retires the database (a release.cue may export one that skips the schema's `retire`) deletes nothing
	# the approved base, as a release pushes it: the one name the Cluster may run
	let pb = (pushed-json | from nuon | insert "database-base" {tag: "18", digest: "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"} | to nuon)
	let body = $"let app_info = \(runtime resolve-app '($w.app)'\); let node = \(render node-config $app_info.cue_path '' --tenant ($tenant_ns) --host ($tenant_host) | upsert retire [{kind: Cluster, name: game-db, resource: 'cluster.postgresql.cnpg.io'}]\); let meta = \(render app-meta $app_info.cue_path '' --tenant ($tenant_ns) --host ($tenant_host)\); let compose = \(render compose-config $app_info.dir --tenant\); let facts = \(render facts $app_info.dir\); release-app $app_info $node $meta $compose $facts [] ($pb) --tenant"
	let path = ([($w.dir | path join bin)] | append $env.PATH)
	let e2e = (with-env {PATH: $path, FAKE_DIR: $w.state, PRONTO_RUNTIME: (runtime-dir), SOPS_AGE_KEY: "AGE-SECRET-KEY-FAKE", KUBECONFIG: $w.publisher} { do { cd $w.app; ^$nu.current-exe --no-config-file -c (script $w $body) } | complete })
	assert ($e2e.exit_code != 0) $"a tenant's Node that retires the database was not refused: ($e2e.stdout)"
	assert (has $e2e.stderr "retire names Cluster/game-db") $e2e.stderr
	assert equal (writes $w) [] "refused before any write"
	rm -rf $w.dir
}

def test_a_tenants_schema_that_is_not_a_regular_file_is_refused_unread [] {
	print "test a tenant's node/schema/node.cue that is a FIFO or a link is refused as such, without being opened..."
	for kind in [fifo link] {
		let w = (tenant-world)
		let file = ($w.app | path join node schema node.cue)
		rm -f $file
		if $kind == "fifo" { ^mkfifo $file } else { ^ln -s ($engine_dir | path join schema node.cue) $file }
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"a ($kind) was not refused"
		assert (has $r.stderr "not a regular file") $"($kind): ($r.stderr)"
		rm -rf $w.dir
	}
}

def test_a_tenants_push_rights_are_only_what_its_path_uses [] {
	print "test a tenant's check with --build asks for no Service read in the gateway's namespace (there is no door check), and a live release asks for it..."
	let w = (tenant-world)
	"get services -n envoy-gateway-system\nlist services -n envoy-gateway-system" | save -f ($w.state | path join auth_deny)
	let b = (tenant-release $w --check --build)
	assert equal $b.exit_code 0 $"($b.stdout)\n($b.stderr)"
	assert (not (calls-by $w push.kubeconfig | any {|c| $c | str contains "envoy-gateway-system" })) "a check asked of the gateway's namespace"
	let live = (tenant-release $w)
	assert ($live.exit_code != 0) "a live release without the Service reads was not refused"
	assert (has $live.stderr "the push identity may not get services in envoy-gateway-system") $live.stderr
	assert equal (writes $w) []
	rm -rf $w.dir
	# the registry's Leases: only create, get, patch and delete are asked (list and update are the collector's), so a Role without them passes
	let l = (tenant-world)
	"list leases.coordination.k8s.io\nupdate leases.coordination.k8s.io" | save -f ($l.state | path join auth_deny)
	let ok = (tenant-release $l)
	assert equal $ok.exit_code 0 $"($ok.stdout)\n($ok.stderr)"
	let asked = (calls-by $l push.kubeconfig | where {|c| ($c | str starts-with "auth can-i") and ($c | str contains "leases") })
	assert equal ($asked | each {|c| $c | split row " " | get 2 } | uniq | sort) [create delete get patch]
	rm -rf $l.dir
	# the gateway's port-forward is a live release's too
	let f = (tenant-world)
	"create pods --subresource=portforward -n envoy-gateway-system" | save -f ($f.state | path join auth_deny)
	let c = (tenant-release $f --check --build)
	assert equal $c.exit_code 0 $"($c.stdout)\n($c.stderr)"
	rm -rf $f.dir
	# forwarding to a Service finds a pod behind it: a live off-cluster release asks to read the gateway's pods, and a check does not; the
	# registry's pod is found by listing, which every path that builds asks
	for row in [
		{deny: "get pods -n envoy-gateway-system", args: [], says: "the push identity may not get pods in envoy-gateway-system: it needs the Role studio-builder-gateway", passes_check: true}
		{deny: "list pods -n pronto-registry", args: [--check --build], says: "the push identity may not list pods in pronto-registry: it needs the Role studio-builder-push", passes_check: false}
	] {
		let p = (tenant-world)
		$row.deny | save -f ($p.state | path join auth_deny)
		let live = (tenant-release $p ...$row.args)
		assert ($live.exit_code != 0) $"($row.deny) was not refused"
		assert (has $live.stderr $row.says) $live.stderr
		assert equal (writes $p) []
		if $row.passes_check {
			let ck = (tenant-release $p --check --build)
			assert equal $ck.exit_code 0 $"a check asked for the gateway's pods: ($ck.stdout)\n($ck.stderr)"
		}
		rm -rf $p.dir
	}
}

def test_a_tenants_origin_and_preview_are_the_operators [] {
	print "test a tenant's release whose Node names an origin of its own, or a preview, is refused before a client is registered or anything is written..."
	for row in [
		{edit: {|s| $s | str replace 'hosts: production: *"game.bsoneca.com"' "origin: \"https://evil.example\"\n\thosts: production: *\"game.bsoneca.com\"" }, says: "a tenant's origin is https://game-game.example.com, the operator's host, not the Node's https://evil.example"}
		{edit: {|s| $s | str replace 'preview: _preview' 'preview: "rc"' }, says: "a tenant's release is never a preview: Node.preview must be empty"}
	] {
		let w = (tenant-world)
		let file = ($w.app | path join release.cue)
		(open --raw $file | do $row.edit $in) | save -f $file
		let r = (tenant-release $w)
		assert ($r.exit_code != 0) $"($row.says) was not refused"
		assert (has $r.stderr $row.says) $r.stderr
		assert equal (writes $w) []
		assert (not ($w.dir | path join deno.log | path exists)) "no client was registered"
		rm -rf $w.dir
	}
}

def test_a_tenants_containers_say_allow_privilege_escalation_false [] {
	print "test a tenant's containers that leave allowPrivilegeEscalation unset are made to say false before they are applied, and one that says true is refused..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let containers = (open --raw ($w.state | path join all_objects.jsonl) | lines | each {|l| $l | from json } | flatten | where kind in [Deployment Job] | each {|d| $d.spec.template.spec.containers | append ($d.spec.template.spec.initContainers? | default []) } | flatten)
	assert ($containers | is-not-empty) "the release applied no container"
	assert ($containers | all {|c| ($c.securityContext?.allowPrivilegeEscalation? | default null) == false }) $"a container left it unset: ($containers | to nuon)"
	# the validator: unset is refused, true is refused, false passes; the hardening sets the unset one and leaves a true one to be refused
	let body = $"use ($engine_dir | path join tenant.nu); let ns = 'ns'; let node = {namespace: $ns}; let mk = {|sc| {apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: $ns}, spec: {template: {spec: {containers: [{name: c, image: '127.0.0.1:5000/ns/x@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', securityContext: $sc}]}}}} }; let kinds = [apps/v1/Deployment]; let results = [{} {allowPrivilegeEscalation: true} {allowPrivilegeEscalation: false}] | each {|sc| let objs = [\(do $mk $sc\)]; let raw = \(try { tenant check-objects $objs $node $kinds; 'ok' } catch {|e| 'refused' }\); let hard = \(try { tenant check-objects \(tenant harden-objects $objs\) $node $kinds; 'ok' } catch {|e| 'refused' }\); {raw: $raw, hardened: $hard} }; $results | to json --raw"
	let v = (in-world $w -c $body)
	assert equal $v.exit_code 0 $v.stderr
	assert equal ($v.stdout | from json) [{raw: "refused", hardened: "ok"} {raw: "refused", hardened: "refused"} {raw: "ok", hardened: "ok"}]
	rm -rf $w.dir
}

def test_a_tenants_bake_finds_the_builder_made_in_the_calls_own_buildx_config [] {
	print "test a tenant's bake, which runs under an explicit environment, is given the BUILDX_CONFIG its builder was made in (buildx finds no builder otherwise), never the caller's..."
	let w = (tenant-world)
	let r = (with-env {BUILDX_CONFIG: "/ambient/buildx"} { tenant-release $w })
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	let made = (open --raw ($w.dir | path join buildx_config) | str trim)
	assert ($made != "" and $made != "/ambient/buildx") $"the builder was made in a config folder of the call's own: ($made)"
	let seen = (open --raw ($w.dir | path join bake_env) | lines | where {|l| $l starts-with "BUILDX_CONFIG=" })
	assert equal $seen [$"BUILDX_CONFIG=($made)"] "the bake runs with the folder the builder was made in"
	rm -rf $w.dir
}

def test_a_tenants_compose_and_bake_see_only_an_allowlisted_environment [] {
	print "test a tenant's compose resolution and bake run with an explicit environment allowlist: a credential in the caller's environment reaches neither, unless the caller lists it..."
	let w = (tenant-world)
	let r = (with-env {PRONTO_TEST_CREDENTIAL: "hunter2"} { tenant-release $w })
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	for f in [compose_env staged_compose_env bake_env] {
		let seen = (open --raw ($w.dir | path join $f))
		assert (not ($seen | str contains "PRONTO_TEST_CREDENTIAL")) $"($f) saw the caller's credential"
		assert (not ($seen | str contains "SOPS_AGE_KEY")) $"($f) saw the caller's key"
		assert (not ($seen | str contains "KUBECONFIG")) $"($f) saw the caller's KUBECONFIG"
		assert ($seen | str contains "PATH=") $"($f) lost its PATH"
	}
	rm -rf $w.dir
	let listed = (tenant-world)
	let l = (with-env {PRONTO_TEST_CREDENTIAL: "hunter2", PRONTO_TENANT_ENV_ALLOW: "PRONTO_TEST_CREDENTIAL"} { tenant-release $listed })
	assert equal $l.exit_code 0 $"($l.stdout)\n($l.stderr)"
	assert ((open --raw ($listed.dir | path join compose_env)) | str contains "PRONTO_TEST_CREDENTIAL=hunter2") "a variable the caller lists is passed"
	rm -rf $listed.dir
}

def test_a_tenant_whose_role_cannot_hold_the_lease_releases_without_it [] {
	print "test a tenant's release takes the Lease as its publisher, and one whose Role lacks the verbs says so and releases without it..."
	let w = (tenant-world)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert ((calls-by $w publisher.kubeconfig) | any {|c| $c | str contains "create -f -" })
	assert ((written-objects $w) | any {|o| $o == $"Lease/pronto-release/($tenant_ns)" }) "the publisher took the Lease"
	rm -rf $w.dir
	let n = (tenant-world)
	$"create leases.coordination.k8s.io -n ($tenant_ns)" | save -f ($n.state | path join auth_deny)
	let r2 = (tenant-release $n)
	assert equal $r2.exit_code 0 $"($r2.stdout)\n($r2.stderr)"
	assert (has $r2.stdout "may not hold the pronto-release Lease") $r2.stdout
	assert (not ((written-objects $n) | any {|o| $o == $"Lease/pronto-release/($tenant_ns)" })) "no Lease was taken"
	rm -rf $n.dir
}

def test_a_tenant_migration_the_server_refuses_stops_the_release_before_a_client_is_registered [] {
	print "test a tenant whose database migration the server's dry run refuses registers no client and leaves the verified record alone, and the same release without the refusal registers one (PRONTO-1823)..."
	let live = "game-db=game-db-postgres;su\n"
	let records = {|w| calls-by $w publisher.kubeconfig | where {|c| $c =~ "^patch configmap pronto-release" } }
	let w = (tenant-world)
	$live | save -f ($w.state | path join live_clusters)
	"" | save -f ($w.state | path join patch_fail)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "a refused migration did not stop the release"
	assert (has $r.stderr "off the postgres superuser failed") $r.stderr
	assert (not ($w.dir | path join register_in.log | path exists)) "a client was registered for a release the server refused"
	assert equal (do $records $w) [] "the verified record was cleared"
	rm -rf $w.dir
	let w = (tenant-world)
	$live | save -f ($w.state | path join live_clusters)
	let r = (tenant-release $w)
	assert equal $r.exit_code 0 $"($r.stdout)\n($r.stderr)"
	assert ($w.dir | path join register_in.log | path exists) "the control release registers its client"
	rm -rf $w.dir
}

def test_a_tenants_registry_is_the_nodes_and_no_other [] {
	print "test a tenant's Node that names another registry (host, port or namespace, each alone) is refused by check-pins, which reads the node's from the engine's schema and not from the Node (tests/tenant.cue tenantRegistryPins)..."
	let r = (test-data tenantRegistryPins)
	assert equal $r.exit_code 0 $r.stderr
	let rows = ($r.stdout | from json | transpose name spec)
	assert (($rows | where spec.refused | length) >= 3) "the rows of tenantRegistryPins were not read"
	assert (($rows | where not spec.refused | length) >= 1) "tenantRegistryPins holds no registry that passes"
	let w = (tenant-world)
	for row in $rows {
		let node = {tenant: {buildkit: "tcp://buildkitd.pronto-buildkit-tenants.svc:1234"}, build: {registry: $row.spec.registry}}
		let c = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-pins ($node | to nuon)")
		if $row.spec.refused {
			assert ($c.exit_code != 0) $"($row.name): the registry was not refused"
			assert (has $c.stderr "a tenant's registry is the node's") $"($row.name): ($c.stderr)"
		} else {
			assert equal $c.exit_code 0 $"($row.name): refused: ($c.stderr)"
		}
	}
	rm -rf $w.dir
}

def test_a_tenants_images_are_under_the_nodes_registry_and_no_other [] {
	print "test a tenant's Deployment and Cluster whose image has the right namespace under another registry host or port are refused, the node's own passes: check-objects and approved-cluster-image read the node's registry from the engine's schema (tests/tenant.cue tenantImagePrefixes)..."
	let r = (test-data tenantImagePrefixes)
	assert equal $r.exit_code 0 $r.stderr
	let rows = ($r.stdout | from json | transpose name spec)
	assert (($rows | where spec.ok | length) == 1 and ($rows | where not spec.ok | length) >= 4) "the rows of tenantImagePrefixes were not read"
	let w = (tenant-world)
	let digest = "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	let base = "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"
	let safe = '{allowPrivilegeEscalation: false}'
	for row in $rows {
		let deploy = $"{apiVersion: apps/v1, kind: Deployment, metadata: {name: app-crud, namespace: ns}, spec: {template: {spec: {containers: [{name: crud, image: \"($row.spec.prefix)/app-crud:release@($digest)\", securityContext: ($safe)}]}}}}"
		let c = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant check-objects [($deploy)] {namespace: ns, name: app} [apps/v1/Deployment]")
		let image = (in-world $w -c $"use ($engine_dir | path join tenant.nu); tenant approved-cluster-image '($row.spec.prefix)/app-database-base:18@($base)' {namespace: ns, name: app}")
		if $row.spec.ok {
			assert equal $c.exit_code 0 $"($row.name): check-objects refused: ($c.stderr)"
			assert equal ($image.stdout | str trim) "true" $"($row.name): approved-cluster-image: ($image.stderr)"
		} else {
			assert ($c.exit_code != 0) $"($row.name): check-objects did not refuse the Deployment"
			assert (has $c.stderr "not an image under") $"($row.name): ($c.stderr)"
			assert equal ($image.stdout | str trim) "false" $"($row.name): approved-cluster-image approved it: ($image.stderr)"
		}
	}
	rm -rf $w.dir
}

def test_a_tenants_push_renews_the_lease_as_the_push_identity_before_it_pushes [] {
	print "test a tenant's build renews the registry lease between its bake and its push, as the push identity: a renewal refused there, tried three times, leaves nothing pushed..."
	let w = (tenant-world)
	# the first renewal is the one before the build, the second the one between the bake and the push
	"2" | save -f ($w.state | path join lease_patch_fail_from)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "the release stops"
	assert (has $r.stderr "kubectl patch lease") $r.stderr
	let pushed = if ($w.dir | path join crane.log | path exists) { open --raw ($w.dir | path join crane.log) | lines | where {|l| $l | str starts-with "push " } } else { [] }
	assert equal ($pushed | length) 0 "nothing was pushed"
	let renewals = (calls-by $w ($w.pusher | path basename) | where {|c| $c | str starts-with "patch lease registry-lease-" })
	assert equal ($renewals | length) 4 "the push identity's renewal before the build, then the three tries of the one before the push"
	rm -rf $w.dir
}

def test_a_tenants_database_base_is_not_copied_when_the_renewal_before_it_is_refused [] {
	print "test a tenant's build renews the lease before it copies the database base: a renewal refused there leaves the six images pushed and the base uncopied..."
	let w = (tenant-world)
	# the renewal before the build, then one before each of the six archives, then the one before the base copy
	"8" | save -f ($w.state | path join lease_patch_fail_from)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "the release stops"
	assert (has $r.stderr "kubectl patch lease") $r.stderr
	let crane = (open --raw ($w.dir | path join crane.log))
	assert equal ($crane | lines | where {|l| $l | str starts-with "push " } | length) 6 "every image was pushed"
	assert (not ($crane | str contains "copy --insecure")) "the base was not copied"
	rm -rf $w.dir
}

def test_a_tenants_bake_that_fails_says_so_and_names_the_failed_step [] {
	print "test a tenant's bake that fails (run under its limit) fails the release saying so, with the failed step's lines, and pushes nothing..."
	let w = (tenant-world)
	"#7 0.4 getaddrinfo ENOTFOUND jsr.io\n#7 ERROR: process did not complete successfully: exit code: 255\n" | save -f ($w.dir | path join bake_fail)
	let r = (tenant-release $w)
	assert ($r.exit_code != 0) "the release stops"
	assert (has $r.stderr "docker buildx bake on the tenants' buildkitd failed") $r.stderr
	assert (has $r.stderr "the failed step, #7") $r.stderr
	assert (has $r.stderr "getaddrinfo ENOTFOUND jsr.io") $r.stderr
	assert (not (has $r.stderr "did not finish in")) "the limit did not do it"
	assert (not ($w.dir | path join crane.log | path exists)) "nothing was pushed"
	rm -rf $w.dir
}
