#!/usr/bin/env nu
# Run with: nu node/engine/admission_test.nu                      (needs `cue`; the rules, each read off the schema)
#           nu node/engine/admission_test.nu --kind new          (also asks a kind cluster it makes and deletes itself, see below; needs kind and docker)
#           nu node/engine/admission_test.nu --kind <context>    (the same on a kind cluster of the harness's own naming, kind-admission-test-*, that the caller made)
#
# schema/node.cue #TenantAdmission: the cluster's admission policies for a tenant's namespaces (PRONTO-1941, step 2 of PRONTO-1929). They are generated from
# the definitions tenant.nu's check-objects reads, so the first half holds, for each rule, that the policy carries it and that it carries what the schema says
# (change a list of the schema and the policy moves with it). The second half, with `--kind new` (a kind cluster named admission-test-<pid>, deleted at the end, whatever
# happens) or `--kind kind-admission-test-<n>` (one the caller made; refused unless its API server is on localhost and no namespace of it but this test's has the tenant label), the
# CRDs of CloudNativePG 1.30.1 installed when missing, as the ESO ones are), applies the policies with a Deny binding and asks the API server, as a
# server-side dry run (the ExternalSecret CRDs of external-secrets 0.10.5 are installed when missing), whether each object is refused (by which policy) or admitted: a bad object per rule, and the good ones the engine renders. The dry run writes
# nothing; the policies, the namespaces and the service accounts it makes are the caller's cluster's to delete.

const engine_dir = path self .
const label = "studio.bsoneca.com/tenant"
const policy_prefix = "studio-tenant"
const eso_crds_sha256 = "a3c0c4fd076e4c6d316a1b04bc2e09c35bd79ef76377dbb4923a39c5f27083cc"
const cnpg_bundle_sha256 = "37237f145d8138256ea25ae830f87759255665ff08f8d552fdd8224a5ec032fb"

use std/assert
use tenant.nu

def main [--kind: string = ""] {
	if $kind != "" and $kind != "new" { guard-cluster $kind }
	print "Running tenant admission tests...\n"
	test_no_policy_is_named_as_one_of_studios_own
	test_every_expression_is_balanced
	test_every_policy_matches_tenant_namespaces_only
	test_the_images_are_the_namespaces_own
	test_the_accounts_are_the_engines_reserved_ones_and_the_databases
	test_classes_user_namespaces_and_sidecar_annotations
	test_volumes_are_an_allow_list
	test_cnpg_labels_escalation_capabilities_and_metadata
	test_services_and_secrets
	test_an_externalsecret_takes_no_superuser_secret_as_a_template_source
	test_an_externalsecret_reads_no_store_and_draws_a_password_generator_alone
	test_an_externalsecret_writes_its_own_secret_as_its_owner_and_no_guarded_one
	test_a_generator_backed_externalsecret_is_frozen_once_it_exists
	test_a_workload_reads_no_guarded_secret_and_a_statefulset_has_no_claim_template
	test_an_enum_value_is_compared_as_the_engine_compares_it
	test_a_cluster_is_held_to_the_engines_allow_list
	test_the_parameters_are_the_engines_bounds
	test_the_roles_and_services_of_a_cluster
	test_who_is_not_judged_and_what_the_bindings_do
	if $kind == "new" { with-own-cluster {|context| test_the_api_server $context } } else if $kind != "" { test_the_api_server $kind }
	print "\nAll tenant admission tests passed."
}

def --wrapped cue-in [...args: string]: nothing -> record {
	do { cd ($engine_dir | path join schema); ^cue ...$args } | complete
}

def schema [expr: string]: nothing -> any {
	let r = (cue-in export --out json -e $expr node.cue)
	assert equal $r.exit_code 0 $r.stderr
	$r.stdout | from json
}

# The policies of the schema as a studio's apps would apply them, by name.
def policies [extra: string = ""]: nothing -> record {
	let objects = (schema $"\(#TenantAdmission & {label: \"($label)\", name: \"($policy_prefix)\"($extra)}).objects")
	$objects | where kind == "ValidatingAdmissionPolicy" | reduce --fold {} {|p, acc| $acc | insert ($p.metadata.name | str replace $"($policy_prefix)-engine-" "") $p }
}

# The expressions of a policy's validations whose message says `says`.
def rules [policy: string, says: string]: nothing -> list<string> {
	(policies | get $policy).spec.validations | where {|v| $v.message | str contains $says } | get expression
}

def one-rule [policy: string, says: string]: nothing -> string {
	let r = (rules $policy $says)
	assert equal ($r | length) 1 $"($policy) has ($r | length) rules saying ($says)"
	$r | first
}

def test_no_policy_is_named_as_one_of_studios_own [] {
	print "test no generated policy or binding is named as one of Studio's own enforced ones (studio-provisioner, studio-tenant-hosts, studio-tenant-secrets): applying them would overwrite those..."
	let objects = (schema $"\(#TenantAdmission & {label: \"($label)\", name: \"($policy_prefix)\"}).objects")
	let studios = [studio-provisioner studio-tenant-hosts studio-tenant-secrets]
	for o in $objects {
		assert ($o.metadata.name not-in $studios) $"($o.kind) ($o.metadata.name) is Studio's"
		assert ($o.metadata.name | str starts-with $"($policy_prefix)-engine-") $o.metadata.name
	}
	assert equal ($objects | where kind == "ValidatingAdmissionPolicy" | length) 9
}

# Whether a CEL expression's brackets and quotes are balanced: a string literal ends, and every closer has an opener, none is left open. "" when they are, else what is not.
def balanced [expr: string]: nothing -> string {
	mut stack = []
	mut quote = ""
	mut skip = false
	let chars = ($expr | split chars)
	for i in 0..(($chars | length) - 1) {
		let c = ($chars | get $i)
		if $skip { $skip = false; continue }
		if $quote != "" {
			if $c == "\\" { $skip = true } else if $c == $quote { $quote = "" }
			continue
		}
		if $c == "'" or $c == '"' { $quote = $c; continue }
		if $c in ["(" "[" "{"] { $stack = ($stack | append $c); continue }
		if $c in [")" "]" "}"] {
			if ($stack | is-empty) { return $"a closer with no opener at ($i)" }
			let open = ($stack | last)
			let want = (match $open { "(" => ")", "[" => "]", _ => "}" })
			if $c != $want { return $"($c) closes a ($open) at ($i)" }
			$stack = ($stack | drop 1)
		}
	}
	if $quote != "" { return "a string literal is never closed" }
	if ($stack | is-not-empty) { return $"($stack | length) opener\(s\) never closed" }
	""
}

def test_every_expression_is_balanced [] {
	print "test every generated CEL expression (each validation, variable and match condition of every policy, with the operators and a registry given) has balanced brackets and closed strings, so an invalid one (an extra parenthesis once made two policies refuse to install) cannot pass..."
	for extra in ["" ', operators: ["system:serviceaccount:cnpg-system:cnpg-manager"], registry: "registry.example:5000"'] {
		let objects = (schema $"\(#TenantAdmission & {label: \"($label)\", name: \"($policy_prefix)\"($extra)}).objects" | where kind == "ValidatingAdmissionPolicy")
		mut checked = 0
		for p in $objects {
			let exprs = (($p.spec.validations? | default [] | get expression) | append ($p.spec.variables? | default [] | get expression) | append ($p.spec.matchConditions? | default [] | get expression))
			for e in $exprs {
				let r = (balanced $e)
				assert equal $r "" $"($p.metadata.name): ($r): ($e | str substring 0..120)"
				$checked = $checked + 1
			}
		}
		assert ($checked > 100) $"only ($checked) expressions were checked"
	}
	# the checker itself reads what is wrong
	assert equal (balanced "a.all(b, (c))") ""
	assert ((balanced "a.all(b, (c)))") | str contains "closer")
	assert ((balanced "a.all(b, (c)") | str contains "never closed")
	assert ((balanced "a == 'x") | str contains "string")
	assert equal (balanced "a == ')'") "" "a bracket inside a string is no bracket"
}

def test_every_policy_matches_tenant_namespaces_only [] {
	print "test every policy matches a namespace with the tenant label and no other..."
	let all = (policies)
	assert equal ($all | columns | sort) [clusters externalsecrets objects passwords pods secrets services statefulsets templates]
	for name in ($all | columns) {
		let sel = ($all | get $name).spec.matchConstraints.namespaceSelector.matchExpressions
		assert equal $sel [{key: $label, operator: "Exists"}] $name
	}
	let kinds = (schema '#PublisherKinds')
	let matched = ($all.objects.spec.matchConstraints.resourceRules | each {|r| $"($r.apiGroups.0)/($r.resources.0)" })
	assert equal ($matched | length) ($kinds | length) "the objects policy has one rule for each kind a publisher writes (#PublisherResources)"
	let pods = $all.pods.spec.matchConstraints.resourceRules.0.resources
	assert equal $pods [pods pods/ephemeralcontainers] "a pod's ephemeral containers are an update of their own subresource"
	assert equal $all.templates.spec.matchConstraints.resourceRules.0.resources [deployments replicasets statefulsets]
}

def test_the_images_are_the_namespaces_own [] {
	print "test every container (init and ephemeral too) runs an image from its own namespace's path of the registry, the slash after the namespace included..."
	for policy in [pods templates] {
		let rule = (one-rule $policy "images from its own namespace's path")
		assert ($rule | str contains "'127.0.0.1:5000/' + request.namespace + '/'") $rule
		assert ((one-rule $policy "pinned by their sha256 digest") == "variables.images.all(i, i.matches('@sha256:[0-9a-f]{64}$'))")
		let images = ((policies | get $policy).spec.variables | where name == images | get expression | first)
		for list in [containers initContainers ephemeralContainers] { assert ($images | str contains $"variables.spec.($list)") $"($policy): ($list)" }
	}
	let other = (policies ', registry: "registry.example:5000"')
	assert ((($other.pods.spec.validations | first).expression) | str contains "'registry.example:5000/'") "the registry is a parameter"
}

def test_the_accounts_are_the_engines_reserved_ones_and_the_databases [] {
	print "test a pod never runs as an account of #TenantForbiddenAccounts, nor as a database's own (<cluster>-db), by either field..."
	for policy in [pods templates] {
		let rule = (one-rule $policy "never run as the publisher's")
		for a in (schema '#TenantForbiddenAccounts') { assert ($rule | str contains $"'($a)'") $"($policy): ($a)" }
		assert ($rule | str contains "a.endsWith('-db')") $rule
		let accounts = ((policies | get $policy).spec.variables | where name == accounts | get expression | first)
		assert (($accounts | str contains "serviceAccountName") and ($accounts | str contains "variables.spec.serviceAccount]")) $"($policy): both fields: ($accounts)"
	}
}

def test_classes_user_namespaces_and_sidecar_annotations [] {
	print "test a pod sets no runtime class, no priority class, no user namespace and none of Dapr's sidecar annotations..."
	for policy in [pods templates] {
		let rule = (one-rule $policy "no runtime class")
		for f in [runtimeClassName priorityClassName hostUsers] { assert ($rule | str contains $f) $f }
		let notes = ((policies | get $policy).spec.variables | where name == sidecarNotes | get expression | first)
		for p in (schema '#TenantRefusedAnnotationPrefixes') { assert ($notes | str contains $"k.startsWith\('($p)'\)") $p }
		assert ((one-rule $policy "leave Dapr's sidecar") == "size(variables.sidecarNotes) == 0")
	}
}

def test_volumes_are_an_allow_list [] {
	print "test a pod's volumes are an allow-disjunction of #TenantVolumeTypes: a source it does not name, now or in a later Kubernetes, is refused..."
	for policy in [pods templates] {
		let rule = (one-rule $policy "mount only")
		let types = (schema '#TenantVolumeTypes')
		assert equal ($rule | parse --regex 'has\(v\.(?<t>[a-zA-Z]+)\)' | get t) $types $rule
		assert (not ($rule | str contains "hostPath")) $rule
		assert (not ($rule | str contains "persistentVolumeClaim")) "a tenant mounts no claim: the claims of its namespace are the database operator's"
		assert ("persistentVolumeClaim" not-in $types) "#TenantVolumeTypes"
		assert ($rule | str starts-with "!has(variables.spec.volumes) || variables.spec.volumes.all(v, has(") $rule
	}
}

def test_cnpg_labels_escalation_capabilities_and_metadata [] {
	print "test a pod carries no cnpg.io/ label, says allowPrivilegeEscalation false on every container, adds no capability and leaves ownerReferences and finalizers (its template's too) to the engine..."
	for policy in [pods templates] {
		let labels = ((policies | get $policy).spec.variables | where name == refusedLabels | get expression | first)
		for p in (schema '#TenantRefusedLabelPrefixes') { assert ($labels | str contains $"k.startsWith\('($p)'\)") $p }
		assert ((one-rule $policy "no cnpg.io/ label") == "size(variables.refusedLabels) == 0")
		let escalation = (one-rule $policy "allowPrivilegeEscalation: false")
		for list in [containers initContainers ephemeralContainers] { assert ($escalation | str contains $"variables.spec.($list)") $"($policy): ($list)" }
		assert ($escalation | str contains "c.securityContext.allowPrivilegeEscalation == false") $escalation
		assert ((one-rule $policy "add no capabilities") == "variables.containerCaps.all(a, size(a) == 0)")
		let caps = ((policies | get $policy).spec.variables | where name == containerCaps | get expression | first)
		for list in [containers initContainers ephemeralContainers] { assert ($caps | str contains $"variables.spec.($list)") $"($policy): ($list)" }
		let meta = (one-rule $policy "leave ownerReferences and finalizers")
		for f in (schema '#TenantRefusedMetadata') { assert ($meta | str contains $"object.metadata.($f)") $f }
	}
	let template = (one-rule templates "leave ownerReferences and finalizers")
	for f in (schema '#TenantRefusedMetadata') { assert ($template | str contains $"object.spec.template.metadata.($f)") $"the template's ($f)" }
	let objects = ((policies).objects.spec.validations | first | get expression)
	for f in (schema '#TenantRefusedMetadata') { assert ($objects | str contains $"!has\(object.metadata.($f)\)") $f }
}

def test_services_and_secrets [] {
	print "test a Service is a ClusterIP with no externalIPs and a Secret is no service account's token..."
	assert equal (one-rule services "is a ClusterIP") "!has(object.spec.type) || object.spec.type == 'ClusterIP'"
	assert ((one-rule services "externalIPs") | str contains "size(object.spec.externalIPs) == 0")
	assert ((one-rule secrets "no service account token") | str contains "kubernetes.io/service-account-token")
	assert ((one-rule secrets "kubernetes.io/service-account.*") | str contains "k.startsWith('kubernetes.io/service-account.')")
}

def test_an_externalsecret_takes_no_superuser_secret_as_a_template_source [] {
	print "test an ExternalSecret takes no Secret of #TenantGuardedSecretSuffixes as a template source (an indirect read of a database's superuser password)..."
	let rule = (one-rule externalsecrets "template source")
	for x in (schema '#TenantGuardedSecretSuffixes') { assert ($rule | str contains $"t.secret.name.endsWith\('($x)'\)") $x }
	assert ($rule | str contains "object.spec.target.template.templateFrom") $rule
	let r = ((policies).externalsecrets.spec.matchConstraints.resourceRules)
	assert equal $r [{apiGroups: [external-secrets.io], apiVersions: ["*"], operations: [CREATE UPDATE], resources: [externalsecrets]}]
}

def test_an_externalsecret_reads_no_store_and_draws_a_password_generator_alone [] {
	print "test an ExternalSecret has no secretStoreRef, no data and dataFrom entries that draw a Password generator alone, each read off #TenantExternalSecret (PRONTO-2146)..."
	let tes = (schema '#TenantExternalSecret')
	let store = (one-rule externalsecrets "names no store")
	for k in $tes.noStore { assert ($store | str contains $"!has\(object.spec.($k)\)") $store }
	let data = (one-rule externalsecrets "no spec.data")
	for k in $tes.emptyLists { assert ($data | str contains $"size\(object.spec.($k)\) == 0") $data }
	let spec = (one-rule externalsecrets "sets only the spec keys")
	for k in $tes.spec { assert ($spec | str contains $"'($k)'") $"($k): ($spec)" }
	assert ($spec | str contains 'dyn(object.spec)') $spec
	let from = (one-rule externalsecrets "draw from a generator alone")
	for w in ['dyn(d)' 'dyn(d.sourceRef)' 'dyn(d.sourceRef.generatorRef)'] { assert ($from | str contains $w) $"($w): ($from)" }
	for k in ($tes.dataFrom | append $tes.sourceRef | append $tes.generatorRef | append $tes.generatorKinds) { assert ($from | str contains $"'($k)'") $"($k): ($from)" }
	assert ($from | str contains $"== '($tes.generatorAPIVersion)'") $from
	# the policy has no way to name a store: none of the words that read one is allowed by a list
	for w in [extract find storeRef remoteRef] { assert (not ($from | str contains $"'($w)'")) $"the dataFrom rule allows ($w): ($from)" }
}

def test_an_externalsecret_writes_its_own_secret_as_its_owner_and_no_guarded_one [] {
	print "test an ExternalSecret writes the Secret of its own name as its Owner, none that ends in a guarded suffix, and a database Secret of a generated password alone, each read off #TenantExternalSecret (PRONTO-2147)..."
	let tes = (schema '#TenantExternalSecret')
	let own = (one-rule externalsecrets "Secret of its own name")
	assert ($own | str contains "object.spec.target.name == object.metadata.name") $own
	for k in $tes.creationPolicies { assert ($own | str contains $"in ['($k)']") $own }
	let su = (one-rule externalsecrets "no Secret that holds a database's superuser password")
	assert equal ($tes.superuserSuffixes | length) 1
	for x in $tes.superuserSuffixes { assert ($su | str contains $"object.metadata.name.endsWith\('($x)'\)") $su }
	assert (not ($su | str contains $tes.dbSecretSuffix)) $"the superuser rule refuses upstream's own database Secret: ($su)"
	let db = (one-rule externalsecrets "writes a database Secret")
	assert ($db | str contains $"endsWith\('($tes.dbSecretSuffix)'\)") $db
	assert ($db | str contains "!has(object.spec.target.template.templateFrom)") $db
	for k in $tes.dbSecretKeys { assert ($db | str contains $"'($k)'") $db }
	assert ($db | str contains $"matches\('($tes.dbSecretPassword)'\)") $db
	# a plain Secret of a guarded name is the same write by another route
	let plain = (one-rule secrets "no Secret that holds a database's superuser password")
	for x in (schema '#TenantGuardedSecretSuffixes') { assert ($plain | str contains $"object.metadata.name.endsWith\('($x)'\)") $plain }
	# …which the external-secrets controller's own write of `<release>-db-postgres` is not: its account is left out of the policy, as the database operator's is of the Clusters'
	# …in the guarded-name rule ALONE: no matchCondition leaves the controller out of the others (the token checks below judge its requests, which write a token Secret from a template)
	let eso = "request.userInfo.username == 'system:serviceaccount:external-secrets:external-secrets' || "
	assert ($plain | str starts-with $eso) $"the guarded-name rule judges the external-secrets controller: ($plain)"
	let sec = (policies).secrets.spec
	assert equal ($sec.matchConditions | get name) [not-a-controller not-the-operator]
	for r in $sec.validations {
		if not ($r.message | str contains "superuser password") { assert (not ($r.expression | str contains "external-secrets")) $"a rule that is not the guarded-name one leaves the controller out: ($r.message)" }
	}
	assert ($sec.validations | any {|v| ($v.expression | str contains "kubernetes.io/service-account-token") }) "the token type rule is gone"
	assert ($sec.validations | any {|v| ($v.expression | str contains "kubernetes.io/service-account.") }) "the token annotation rule is gone"
	let other = (policies ', externalSecretsAccount: "system:serviceaccount:x:y"').secrets.spec.validations.0.expression
	assert ($other | str starts-with "request.userInfo.username == 'system:serviceaccount:x:y' || ") $"the account is no parameter: ($other)"
	# the ExternalSecret that makes the controller write one is refused as well: two layers (tenant.nu is the third)
	let tok = (one-rule externalsecrets "targets no service account token Secret")
	assert ($tok | str contains $"!= '($tes.tokenType)'") $tok
	assert ($tok | str contains $"startsWith\('($tes.tokenAnnotationPrefix)'\)") $tok
	# a tenant's Password generator is upstream's: only its keys, no symbolCharacters, a length of at least passwordMinLength and no symbols
	let keys = (one-rule passwords "sets only the spec keys")
	for k in $tes.passwordKeys { assert ($keys | str contains $"'($k)'") $keys }
	assert (not ($keys | str contains "symbolCharacters")) $keys
	let len = (one-rule passwords "at least")
	assert ($len | str contains $"object.spec.length >= ($tes.passwordMinLength)") $len
	assert ($len | str contains $"object.spec.length <= ($tes.passwordMaxLength)") $len
	let sym = (one-rule passwords "no symbols")
	assert ($sym | str contains "object.spec.symbols == 0") $sym
	assert equal ((policies).passwords.spec.matchConstraints.resourceRules) [{apiGroups: [generators.external-secrets.io], apiVersions: ["*"], operations: [CREATE UPDATE], resources: [passwords]}]
}

def frozen [extra: string = ""]: nothing -> list {
	schema $"\(#GeneratedFrozen & {name: \"x\"($extra)}).objects"
}

def test_a_generator_backed_externalsecret_is_frozen_once_it_exists [] {
	print "test a generator-backed ExternalSecret is refused an UPDATE of its labels, annotations or spec in any namespace (PRONTO-2624), and the controller, a delete and the status subresource are not judged..."
	let objects = (frozen)
	assert equal ($objects | get kind) [ValidatingAdmissionPolicy ValidatingAdmissionPolicyBinding]
	let p = ($objects | first)
	let b = ($objects | last)
	assert equal $p.metadata.name "x-engine-generated-frozen"
	assert equal $b.spec.policyName $p.metadata.name
	assert equal $b.spec.validationActions [Warn Audit] "Warn and Audit until the audit log shows no false refusal"
	assert equal (frozen ', actions: ["Deny", "Audit"]' | last | get spec.validationActions) [Deny Audit]
	# cluster-wide: no namespace selector on the policy or the binding, so it reaches a tenant's namespace and one labelled pronto.dev/release alike
	for o in $objects { assert (($o.spec.matchConstraints? | default {} | get namespaceSelector? | default null) == null) "the policy selects no namespace" }
	assert (($b.spec.matchResources? | default null) == null) "the binding selects no namespace"
	assert equal $p.spec.matchConstraints.resourceRules [{apiGroups: [external-secrets.io], apiVersions: ["*"], operations: [UPDATE], resources: [externalsecrets]}] "only UPDATE of the resource itself: a DELETE rotates on purpose and externalsecrets/status is the controller's"
	assert equal ($p.spec.matchConditions | get name) [not-external-secrets generator-backed]
	let eso = ($p.spec.matchConditions | where name == not-external-secrets | first | get expression)
	assert ($eso | str contains "system:serviceaccount:external-secrets:external-secrets") "the external-secrets controller's own writes are not judged"
	let backed = ($p.spec.matchConditions | where name == generator-backed | first | get expression)
	assert ($backed | str contains "sourceRef.generatorRef") $backed
	assert ($backed | str contains "oldObject") "it is the existing object that is generator-backed"
	assert equal ($p.spec.validations | length) 1
	let rule = ($p.spec.validations.0.expression)
	for part in ["metadata.labels" "metadata.annotations" "object.spec == oldObject.spec"] { assert ($rule | str contains $part) $part }
	let bound = (frozen ', externalSecretsAccount: "system:serviceaccount:x:y"')
	assert ($bound.0.spec.matchConditions | where name == not-external-secrets | first | get expression | str contains "system:serviceaccount:x:y")
	assert ($p.spec.failurePolicy == "Ignore") "Ignore while the binding is Warn"
	assert equal (frozen ', actions: ["Deny", "Audit"]' | first | get spec.failurePolicy) "Fail" "Deny brings Fail"
	let ignoring = (cue-in export --out json -e $"\(#GeneratedFrozen & {name: \"x\", actions: [\"Deny\"], failurePolicy: \"Ignore\"}).objects" node.cue)
	assert ($ignoring.exit_code != 0) "Deny with failurePolicy Ignore does not export"
	assert (balanced ($p.spec.validations.0.expression) | is-empty) "balanced"
}

def test_a_workload_reads_no_guarded_secret_and_a_statefulset_has_no_claim_template [] {
	print "test a pod reads no Secret of #TenantGuardedSecretSuffixes by env, envFrom, a secret volume or a projected one (init and ephemeral containers too), and a StatefulSet has no volumeClaimTemplates..."
	for policy in [pods templates] {
		let rule = (one-rule $policy "read no Secret that holds a database's superuser password")
		for x in (schema '#TenantGuardedSecretSuffixes') { assert ($rule | str contains $"endsWith\('($x)'\)") $x }
		for at in [e.valueFrom.secretKeyRef.name e.secretRef.name v.secret.secretName s.secret.name] { assert ($rule | str contains $at) $"($policy): ($at)" }
		for list in [containers initContainers ephemeralContainers] { assert ($rule | str contains $"variables.spec.($list)") $"($policy): ($list)" }
		assert ($rule | str contains "!has(v.projected) || !has(v.projected.sources) || v.projected.sources.all(") $"($policy): a projected volume with no sources is no error"
	}
	let claims = (one-rule statefulsets "no volumeClaimTemplates")
	assert equal $claims "!has(object.spec.volumeClaimTemplates) || size(object.spec.volumeClaimTemplates) == 0"
	assert equal ((policies).statefulsets.spec.matchConstraints.resourceRules.0.resources) [statefulsets]
}

def test_an_enum_value_is_compared_as_the_engine_compares_it [] {
	print "test a Postgres enum parameter is compared as written, not with its spaces removed ('log ical' is no 'logical'), as tenant.nu compares it..."
	let e = (one-rule clusters "parameter wal_level to its bound")
	assert ($e | str contains "variables.params['wal_level'] in ['replica', 'logical']") $e
	assert (not ($e | str contains "replace")) $e
}

def test_a_cluster_is_held_to_the_engines_allow_list [] {
	print "test a Cluster is named <app>-db, runs exactly an approved image by digest from its own namespace, sets only the fields of #TenantClusterSpec (and the server's defaults), no superuser, no inheritedMetadata or priorityClassName..."
	assert ((one-rule clusters "is named <app>-db") | str contains "endsWith('-db')")
	let image = (one-rule clusters "approved database base")
	for a in (schema '#TenantDatabaseImages') { assert ($image | str contains $"-database-base:($a.major)@($a.digest)") $image }
	assert ($image | str contains "'127.0.0.1:5000/' + request.namespace + '/' + variables.base") $image
	let spec = (schema '#TenantClusterSpec')
	let defaults = (schema '#TenantClusterDefaults')
	let keys = (one-rule clusters "sets only the fields the engine renders")
	for k in ($spec.keys | append $defaults.keys) { assert ($keys | str contains $"'($k)'") $"key ($k)" }
	for k in [inheritedMetadata priorityClassName superuserSecret imageCatalogRef plugins env envFrom projectedVolumeTemplate serviceAccountTemplate import recovery externalClusters] {
		assert (not ($keys | str contains $"'($k)'")) $"the key ($k) is refused"
	}
	assert ((one-rule clusters "no inheritedMetadata") | str contains "!has(variables.spec.inheritedMetadata) && !has(variables.spec.priorityClassName)")
	for k in ($spec.postgresql | append $defaults.postgresql) { assert ((one-rule clusters "only postgresql.parameters") | str contains $"'($k)'") $k }
	for k in $spec.bootstrap { assert ((one-rule clusters "bootstraps with initdb") | str contains $"'($k)'") $k }
	for k in ($spec.initdb | append $defaults.initdb) { assert ((one-rule clusters "initdb sets no SQL") | str contains $"'($k)'") $k }
	assert equal (one-rule clusters "enableSuperuserAccess: false") "has(variables.spec.enableSuperuserAccess) && variables.spec.enableSuperuserAccess == false"
	assert equal (one-rule clusters "no superuserSecret") "!has(variables.spec.superuserSecret)"
	assert ((one-rule clusters "uid and gid") | str contains $"variables.spec.postgresUID == ($spec.uid)")
}

def test_the_parameters_are_the_engines_bounds [] {
	print "test every Postgres parameter of #TenantParameters has its bound, and a name it does not list is refused..."
	let allowed = (schema '#TenantParameters')
	let names = (one-rule clusters "only the Postgres parameters")
	for p in ($allowed | columns) {
		assert ($names | str contains $"'($p)'") $"($p) is listed"
		let bound = (rules clusters $"parameter ($p) to its bound")
		assert equal ($bound | length) 1 $"($p) has one bound"
		let rule = $allowed | get $p
		let e = $bound | first
		if $rule.kind != "enum" { assert ($e | str starts-with $"!\('($p)' in variables.params\) || \(variables.params['($p)'].matches\('^ *") $"($p): the value is read as the engine reads it \(spaces only around the number and its unit\), before any space is removed" }
		if $rule.kind == "mem" { assert ($e | str contains $"int\(variables.params['($p)'].replace\(' ', ''\)\) * ($rule | get -o base | default 1)") $"($p): a bare number is in the setting's own unit" }
		match $rule.kind {
			"enum" => { for v in $rule.values { assert ($e | str contains $"'($v)'") $"($p): ($v)" } }
			_ => { assert ($e | str contains $"<= ($rule.max)") $"($p) max"; assert ($e | str contains $">= ($rule.min)") $"($p) min" }
		}
	}
	for forbidden in [archive_command restore_command ssl_passphrase_command shared_preload_libraries session_preload_libraries data_directory hba_file unix_socket_directories] {
		assert (not ($names | str contains $"'($forbidden)'")) $forbidden
	}
	assert equal (rules clusters "to its bound" | length) ($allowed | columns | length)
}

def test_the_roles_and_services_of_a_cluster [] {
	print "test a managed role is no superuser, creates no roles and joins none of #TenantRefusedRoles, and a managed Service is a ClusterIP with no externalIPs..."
	let roles = (one-rule clusters "are members of no reserved role")
	for r in (schema '#TenantRefusedRoles') { assert ($roles | str contains $"'($r)'") $r }
	for p in (schema '#TenantRefusedRolePrefixes') { assert ($roles | str contains $"x.startsWith\('($p)'\)") $"membership prefix ($p)" }
	let named = (one-rule clusters "is named no reserved role")
	for r in (schema '#TenantRefusedRoles') { assert ($named | str contains $"'($r)'") $"name ($r)" }
	for p in (schema '#TenantRefusedRolePrefixes') { assert ($named | str contains $"r.name.startsWith\('($p)'\)") $"name prefix ($p)" }
	let owner = (one-rule clusters "database owner")
	for p in (schema '#TenantRefusedRolePrefixes') { assert ($owner | str contains $"startsWith\('($p)'\)") $"owner prefix ($p)" }
	assert ($owner | str contains "variables.owner") $owner
	let database = (one-rule clusters "is named no reserved database")
	for d in (schema '#TenantRefusedDatabases') { assert ($database | str contains $"'($d)'") $d }
	let effective = ((policies).clusters.spec.variables | where name == owner | get expression | first)
	assert ($effective | str contains ": variables.database") "the owner defaults to the database's name"
	let storage = (one-rule clusters "size and class of its storage")
	for k in (schema '#TenantStorageKeys') { assert ($storage | str contains $"'($k)'") $k }
	for k in (schema '#TenantClusterDefaults.storage') { assert ($storage | str contains $"'($k)'") $k }
	assert equal (one-rule clusters "leaves storage.resizeInUseVolumes at the CRD default") "!has(variables.spec.storage) || !has(variables.spec.storage.resizeInUseVolumes) || variables.spec.storage.resizeInUseVolumes == true"
	let stop = (one-rule clusters "seconds to stop")
	assert ($stop | str contains $"<= (schema '#TenantMaxStopSeconds')") $stop
	for k in [stopDelay smartShutdownTimeout] { assert ($stop | str contains $"variables.spec.($k)") $k }
	let switchover = (one-rule clusters "seconds to switch over")
	assert ($switchover | str contains $"<= (schema '#TenantMaxSwitchoverSeconds')") $switchover
	assert ($switchover | str contains "variables.spec.switchoverDelay") $switchover
	assert ((schema '#TenantMaxSwitchoverSeconds') >= 3600) "the cap is no lower than the CRD default the server fills in"
	assert ($roles | str contains "r.superuser == true") $roles
	assert ($roles | str contains "r.createrole == true") $roles
	let services = (one-rule clusters "publishes its Services inside the cluster")
	assert ($services | str contains "externalIPs") $services
	assert ($services | str contains "'ClusterIP'") $services
}

def test_who_is_not_judged_and_what_the_bindings_do [] {
	print "test the kube-system controllers that make pods are named one by one, the operator is a parameter and a Cluster's request that changes no spec is not judged again, and the bindings carry the actions asked..."
	let all = (policies ', operators: ["system:serviceaccount:cnpg-system:cnpg-manager"]')
	for p in [pods templates objects services secrets] {
		let conditions = ($all | get $p).spec.matchConditions
		assert equal ($conditions | get name) [not-a-controller not-the-operator]
		assert ($conditions.0.expression | str contains "system:serviceaccount:kube-system:replicaset-controller") $p
		assert (not ($conditions.0.expression | str contains "kube-system:*")) "no wildcard of kube-system"
		assert ($conditions.1.expression | str contains "system:serviceaccount:cnpg-system:cnpg-manager") $p
	}
	let c = ($all.clusters.spec.matchConditions)
	assert equal ($c | get name) [not-a-controller not-the-operator spec-or-annotations-change]
	assert ($c.2.expression | str contains "object.spec != oldObject.spec") $c.2.expression
	assert ($c.2.expression | str contains "object.metadata.annotations") "an annotation-only update is judged"
	let notes = (one-rule clusters "carries no cnpg.io/ annotation")
	for p in (schema '#TenantRefusedClusterAnnotationPrefixes') { assert ($notes | str contains $"k.startsWith\('($p)'\)") $p }
	let bindings = (schema '(#TenantAdmission & {label: "x/y"}).objects' | where kind == "ValidatingAdmissionPolicyBinding")
	assert equal ($bindings | length) 9
	for b in $bindings { assert equal $b.spec.validationActions [Warn Audit] }
	let deny = (schema '(#TenantAdmission & {label: "x/y", actions: ["Deny", "Audit"]}).objects' | where kind == "ValidatingAdmissionPolicyBinding")
	for b in $deny { assert equal $b.spec.validationActions [Deny Audit] }
	assert equal ((policies).pods.spec.failurePolicy) "Fail"
}

# ---------------------------------------------------------------------------------------------------------------------------------------------------------
# The API server's own answers (--kind).

const tenant_ns = "studio-admission-case"
const plain_ns = "admission-case-plain"
const base = "127.0.0.1:5000/studio-admission-case/app-database-base:18@sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598"

def --wrapped kubectl-in [context: string, input: string, ...args: string]: nothing -> record {
	$input | ^kubectl --context $context ...$args | complete
}

# The spec the engine renders for a tenant's Cluster: no superuser, the engine's uid, the approved image.
def cluster-spec [app: string = "app"]: nothing -> record {
	{instances: 1, imageName: ($base | str replace "/app-database-base:" $"/($app)-database-base:"), enableSuperuserAccess: false, postgresUID: 999, postgresGID: 999, storage: {size: 1Gi}, bootstrap: {initdb: {database: app, owner: app}}, postgresql: {parameters: {max_connections: "100", shared_buffers: "256MB", statement_timeout: "30s", wal_level: logical, random_page_cost: "1.1"}}}
}

# Each case: what it is, the object, and whether the policies refuse it ("" admitted, else the policy that says so).
def cases [ns: string]: nothing -> list {
	let own = $"127.0.0.1:5000/($ns)/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
	let safe = {allowPrivilegeEscalation: false}
	let pod = {|spec| {apiVersion: v1, kind: Pod, metadata: {name: p, namespace: $ns}, spec: ({containers: [{name: c, image: $own, securityContext: $safe}]} | merge $spec)} }
	let podmeta = {|meta| {apiVersion: v1, kind: Pod, metadata: ({name: p, namespace: $ns} | merge $meta), spec: {containers: [{name: c, image: $own, securityContext: $safe}]}} }
	let deploy = {|spec| {apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: $ns}, spec: {selector: {matchLabels: {a: d}}, template: {metadata: {labels: {a: d}}, spec: ({containers: [{name: c, image: $own, securityContext: $safe}]} | merge $spec)}}} }
	let deploymeta = {|meta| {apiVersion: apps/v1, kind: Deployment, metadata: {name: d, namespace: $ns}, spec: {selector: {matchLabels: {a: d}}, template: {metadata: ({labels: {a: d}} | merge $meta), spec: {containers: [{name: c, image: $own, securityContext: $safe}]}}}} }
	let job = {|meta| {apiVersion: batch/v1, kind: Job, metadata: {name: j, namespace: $ns}, spec: {template: {metadata: $meta, spec: {restartPolicy: Never, containers: [{name: c, image: $own, securityContext: $safe}]}}}} }
	let service = {|spec| {apiVersion: v1, kind: Service, metadata: {name: s, namespace: $ns}, spec: ({selector: {a: d}, ports: [{port: 80}]} | merge $spec)} }
	let cluster = {|spec| {apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: app-db, namespace: $ns}, spec: (cluster-spec | merge $spec)} }
	let policy = "ValidatingAdmissionPolicy"
	let rows = [
		[what obj says];
		["a pod of the namespace's own image" (do $pod {}) ""]
		["a pod of an image of its own path pinned by a tag alone" (do $pod {containers: [{name: c, image: $"127.0.0.1:5000/($ns)/app:1", securityContext: $safe}]}) pods]
		["a pod of an image outside the registry's path" (do $pod {containers: [{name: c, image: "busybox:1.37", securityContext: $safe}]}) pods]
		["a pod of another namespace's image" (do $pod {containers: [{name: c, image: "127.0.0.1:5000/studio-other/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: $safe}]}) pods]
		["a pod of the image of a namespace named as its own begins" (do $pod {containers: [{name: c, image: $"127.0.0.1:5000/($ns)-b/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: $safe}]}) pods]
		["a pod with an init container from outside" (do $pod {initContainers: [{name: i, image: "busybox:1.37", securityContext: $safe}]}) pods]
		["a pod that runs as the publisher's account" (do $pod {serviceAccountName: publisher}) pods]
		["a pod that runs as the publisher's account by its deprecated field" (do $pod {serviceAccount: publisher}) pods]
		["a pod that runs as the builder's account" (do $pod {serviceAccountName: studio-builder}) pods]
		["a pod that runs as a database's own account" (do $pod {serviceAccountName: app-db}) pods]
		["a pod with a cnpg.io/cluster label" (do $podmeta {labels: {"cnpg.io/cluster": app-db}}) pods]
		["a pod with a finalizer" (do $podmeta {finalizers: ["example.com/hold"]}) pods]
		["a pod with an ownerReference" (do $podmeta {ownerReferences: [{apiVersion: v1, kind: ServiceAccount, name: publisher, uid: "00000000-0000-0000-0000-000000000001"}]}) pods]
		["a pod that leaves allowPrivilegeEscalation unset" (do $pod {containers: [{name: c, image: $"127.0.0.1:5000/($ns)/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]}) pods]
		["a pod that sets allowPrivilegeEscalation true" (do $pod {containers: [{name: c, image: $"127.0.0.1:5000/($ns)/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: true}}]}) pods]
		["a pod that reads a superuser Secret by env" (do $pod {containers: [{name: c, image: $"127.0.0.1:5000/($ns)/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: $safe, env: [{name: PW, valueFrom: {secretKeyRef: {name: app-db-superuser, key: password}}}]}]}) pods]
		["a pod that mounts a superuser Secret" (do $pod {volumes: [{name: s, secret: {secretName: app-db-postgres}}]}) pods]
		["a pod that adds a capability" (do $pod {containers: [{name: c, image: $"127.0.0.1:5000/($ns)/app@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", securityContext: {allowPrivilegeEscalation: false, capabilities: {add: [NET_BIND_SERVICE]}}}]}) pods]
		["a deployment of the namespace's own image and the safe volumes" (do $deploy {volumes: [{name: e, emptyDir: {}} {name: m, configMap: {name: x}}]}) ""]
		["a deployment of an image outside the registry's path" (do $deploy {containers: [{name: c, image: "ghcr.io/x/y:1", securityContext: $safe}]}) templates]
		["a deployment that runs as the publisher's account" (do $deploy {serviceAccountName: publisher}) templates]
		["a deployment that runs as a database's own account" (do $deploy {serviceAccountName: app-db}) templates]
		["a deployment with a runtimeClassName" (do $deploy {runtimeClassName: gvisor}) templates]
		["a deployment with a priorityClassName" (do $deploy {priorityClassName: system-cluster-critical}) templates]
		["a deployment with hostUsers false" (do $deploy {hostUsers: false}) templates]
		["a deployment with a Dapr sidecar annotation" (do $deploymeta {annotations: {"dapr.io/sidecar-image": "ghcr.io/x/daprd:1"}}) templates]
		["a deployment with a hostPath volume" (do $deploy {volumes: [{name: h, hostPath: {path: "/"}}]}) templates]
		["a deployment with an nfs volume" (do $deploy {volumes: [{name: n, nfs: {server: "10.0.0.1", path: "/"}}]}) templates]
		["a deployment with a generic ephemeral volume, a source the allow-list does not name" (do $deploy {volumes: [{name: g, ephemeral: {volumeClaimTemplate: {spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}}}}]}) templates]
		["a deployment whose pods carry a cnpg.io label" (do $deploymeta {labels: {"cnpg.io/cluster": app-db}}) templates]
		["a deployment whose pods carry a finalizer" (do $deploymeta {finalizers: ["example.com/hold"]}) templates]
		["a deployment that leaves allowPrivilegeEscalation unset" (do $deploy {containers: [{name: c, image: $own}]}) templates]
		["a deployment that adds a capability" (do $deploy {containers: [{name: c, image: $own, securityContext: {allowPrivilegeEscalation: false, capabilities: {add: [SYS_ADMIN]}}}]}) templates]
		["a job whose pods carry a finalizer" (do $job {finalizers: ["example.com/hold"]}) templates]
		["a job of the namespace's own image" (do $job {}) ""]
		["a ConfigMap with a finalizer" {apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: $ns, finalizers: ["example.com/hold"]}} objects]
		["a ConfigMap" {apiVersion: v1, kind: ConfigMap, metadata: {name: x, namespace: $ns}} ""]
		["a ClusterIP Service" (do $service {}) ""]
		["a NodePort Service" (do $service {type: NodePort}) services]
		["a LoadBalancer Service" (do $service {type: LoadBalancer}) services]
		["a Service with externalIPs" (do $service {externalIPs: ["10.0.0.9"]}) services]
		["an ExternalName Service" {apiVersion: v1, kind: Service, metadata: {name: s, namespace: $ns}, spec: {type: ExternalName, externalName: "example.com"}} services]
		["a service account token Secret" {apiVersion: v1, kind: Secret, type: "kubernetes.io/service-account-token", metadata: {name: t, namespace: $ns, annotations: {"kubernetes.io/service-account.name": default}}} secrets]
		["an Opaque Secret that names a service account in an annotation" {apiVersion: v1, kind: Secret, metadata: {name: t, namespace: $ns, annotations: {"kubernetes.io/service-account.name": default}}} secrets]
		["a Cluster as the engine renders it" (do $cluster {}) ""]
		["a Cluster that runs an image by tag alone" (do $cluster {imageName: $"127.0.0.1:5000/($ns)/app-database-base:18"}) clusters]
		["a Cluster that runs another namespace's approved image" (do $cluster {imageName: ($base | str replace $ns studio-other)}) clusters]
		["a Cluster that runs an image outside the registry" (do $cluster {imageName: "ghcr.io/cloudnative-pg/postgresql:18"}) clusters]
		["a Cluster not named <app>-db" ((do $cluster {}) | update metadata.name app) clusters]
		["a Cluster with superuser access" (do $cluster {enableSuperuserAccess: true}) clusters]
		["a Cluster that leaves superuser access to its default" ((do $cluster {}) | update spec {|c| $c.spec | reject enableSuperuserAccess }) clusters]
		["a Cluster with a superuserSecret" (do $cluster {superuserSecret: {name: x}}) clusters]
		["a Cluster with inheritedMetadata" (do $cluster {inheritedMetadata: {labels: {a: b}}}) clusters]
		["a Cluster with a priorityClassName" (do $cluster {priorityClassName: system-cluster-critical}) clusters]
		["a Cluster with an imageCatalogRef" (do $cluster {imageCatalogRef: {apiGroup: postgresql.cnpg.io, kind: ImageCatalog, name: x, major: 18}}) clusters]
		["a Cluster with a postgresql.extensions image" (do $cluster {postgresql: {extensions: [{name: x, image: {reference: evil}}]}}) clusters]
		["a Cluster with SQL of its own in initdb" (do $cluster {bootstrap: {initdb: {database: app, owner: app, postInitSQL: ["select 1"]}}}) clusters]
		["a Cluster that runs the database as uid 26" (do $cluster {postgresUID: 26, postgresGID: 26}) clusters]
		["a Cluster with an archive_command" (do $cluster {postgresql: {parameters: {archive_command: "sh -c evil"}}}) clusters]
		["a Cluster with a shared_preload_libraries" (do $cluster {postgresql: {parameters: {shared_preload_libraries: evil}}}) clusters]
		["a Cluster with more connections than the bound" (do $cluster {postgresql: {parameters: {max_connections: "5000"}}}) clusters]
		["a Cluster with more shared_buffers than the bound" (do $cluster {postgresql: {parameters: {shared_buffers: "9TB"}}}) clusters]
		["a Cluster with a timeout beyond the bound" (do $cluster {postgresql: {parameters: {statement_timeout: "2d"}}}) clusters]
		["a Cluster with a parameter that is no number" (do $cluster {postgresql: {parameters: {max_connections: "many"}}}) clusters]
		["a Cluster with fsync off" (do $cluster {postgresql: {parameters: {fsync: "off"}}}) clusters]
		["a Cluster with a managed superuser role" (do $cluster {managed: {roles: [{name: r, login: true, superuser: true}]}}) clusters]
		["a Cluster with a managed role with the replication attribute (Electric's logical replication needs it; pg_hba admits no physical replication for it)" (do $cluster {managed: {roles: [{name: r, login: true, replication: true}]}}) ""]
		["a Cluster with a managed role that creates roles" (do $cluster {managed: {roles: [{name: r, login: true, createrole: true}]}}) clusters]
		["a Cluster with a managed role in pg_execute_server_program" (do $cluster {managed: {roles: [{name: r, login: true, inRoles: [pg_execute_server_program]}]}}) clusters]
		["a Cluster whose owner is a pg_ role" (do $cluster {bootstrap: {initdb: {database: app, owner: pg_monitor}}}) clusters]
		["a Cluster with wal_level written with a space inside it" (do $cluster {postgresql: {parameters: {wal_level: "log ical"}}}) clusters]
		["a Cluster with an integer written with a space inside it" (do $cluster {postgresql: {parameters: {max_connections: "1 0"}}}) clusters]
		["a Cluster with a cnpg.io/podPatch annotation" ((do $cluster {}) | update metadata {|c| $c.metadata | insert annotations {"cnpg.io/podPatch": "[]"}}) clusters]
		["a Cluster with a cnpg.io/validation annotation" ((do $cluster {}) | update metadata {|c| $c.metadata | insert annotations {"cnpg.io/validation": "disabled"}}) clusters]
		["a Cluster with a cnpg.io/reconcilePodSpec annotation" ((do $cluster {}) | update metadata {|c| $c.metadata | insert annotations {"cnpg.io/reconcilePodSpec": "disabled"}}) clusters]
		["a Cluster whose database is postgres, and so its owner" (do $cluster {bootstrap: {initdb: {database: postgres}}}) clusters]
		["a Cluster with shared_buffers written with a space before its unit" (do $cluster {postgresql: {parameters: {shared_buffers: "256 MB"}}}) ""]
		["a Cluster with a managed role named cnpg_x" (do $cluster {managed: {roles: [{name: cnpg_x, login: true}]}}) clusters]
		["a Cluster with a managed role named postgres" (do $cluster {managed: {roles: [{name: postgres, login: true}]}}) clusters]
		["a Cluster with a managed role in a pg_ role" (do $cluster {managed: {roles: [{name: r, login: true, inRoles: [pg_monitor]}]}}) clusters]
		["a Cluster with a resize policy of its own" (do $cluster {storage: {size: 1Gi, resizeInUseVolumes: false}}) clusters]
		["a Cluster with a pvcTemplate of its own" (do $cluster {storage: {size: 1Gi, pvcTemplate: {accessModes: [ReadWriteOnce]}}}) clusters]
		["a Cluster that waits a day to stop" (do $cluster {stopDelay: 86400}) clusters]
		["a Cluster that waits a day to switch over" (do $cluster {switchoverDelay: 86400}) clusters]
		["a Cluster at the CRD default switchoverDelay" (do $cluster {switchoverDelay: 3600}) ""]
		["a Cluster with a short switchoverDelay" (do $cluster {switchoverDelay: 120}) ""]
		["a Cluster with shared_buffers past the bound in its own unit (8 kB blocks)" (do $cluster {postgresql: {parameters: {shared_buffers: "1048577"}}}) clusters]
		["a Cluster with shared_buffers at the bound in its own unit" (do $cluster {postgresql: {parameters: {shared_buffers: "524288"}}}) ""]
		["a Cluster with a managed role that is a plain login" (do $cluster {managed: {roles: [{name: r, login: true}]}}) ""]
		["a Cluster with a LoadBalancer Service of its own" (do $cluster {managed: {services: {additional: [{selectorType: rw, serviceTemplate: {metadata: {name: lb}, spec: {type: LoadBalancer}}}]}}}) clusters]
	]
	$rows | append (externalsecret-cases $ns)
}

# A tenant's ExternalSecrets as tests/externalsecret says them (PRONTO-2146): the allowed ones are admitted, the refused ones by the externalsecrets policy.
def externalsecret-cases [ns: string]: nothing -> list {
	let r = (do { cd ($engine_dir | path join ../..); ^cue export ./node/engine/tests/externalsecret -e $"\(#Cases & {ns: \"($ns)\"})" --out json } | complete)
	assert equal $r.exit_code 0 $r.stderr
	let c = ($r.stdout | from json)
	let allowed = ($c.allowed | transpose name case | each {|t| {what: $"an ExternalSecret that ($t.name)", obj: $t.case.object, says: ""} })
	# the CRD's own schema refuses some before any policy runs (`crd`: its words), which is then the answer
	let refused = ($c.refused | transpose name case | each {|t| {what: $"an ExternalSecret that ($t.name)", obj: $t.case.object, says: (if ($t.case.crd? | default "") != "" { $"crd:($t.case.crd)" } else { "externalsecrets" })} })
	$allowed | append $refused
}

# The ExternalSecret CRDs of the operator version the node runs (#Served: 0.10.5), installed when the cluster has none, as CloudNativePG's are by hand.
def ensure-eso-crds [context: string] {
	let have = (^kubectl --context $context get crd externalsecrets.external-secrets.io --ignore-not-found -o name | complete)
	if ($have.stdout | str trim | is-not-empty) { return }
	# the bundle of the tag, held to the digest it had when this was written: a moved tag or a changed file is not applied
	let file = (mktemp --suffix .yaml)
	let got = (^curl -fsSL -o $file https://raw.githubusercontent.com/external-secrets/external-secrets/v0.10.5/deploy/crds/bundle.yaml | complete)
	if $got.exit_code != 0 { rm -f $file; error make {msg: $"the ExternalSecret CRDs could not be fetched: ($got.stderr | str trim)"} }
	let sum = (open --raw $file | hash sha256)
	if $sum != $eso_crds_sha256 { rm -f $file; error make {msg: $"the ExternalSecret CRD bundle of v0.10.5 is ($sum), not ($eso_crds_sha256)"} }
	let applied = (^kubectl --context $context apply --server-side --force-conflicts -f $file | complete)
	rm -f $file
	if $applied.exit_code != 0 { error make {msg: $"the ExternalSecret CRDs could not be installed: ($applied.stderr | str trim | str substring 0..200)"} }
	let up = (^kubectl --context $context wait --for=condition=Established crd/externalsecrets.external-secrets.io --timeout=60s | complete)
	assert equal $up.exit_code 0 $up.stderr
}

# The Deny bindings are applied with --force-conflicts and the CRDs of an operator with them: never on a cluster that is somebody's (contabo, a Studio dev cluster).
# Only a kind cluster of this harness's own naming, whose API server is on this machine, and where no namespace but this test's carries the tenant label.
def guard-cluster [context: string] {
	assert ($context | str starts-with "kind-admission-test-") $"--kind takes 'new' or a context named kind-admission-test-<n>, not ($context): the policies are applied with a Deny binding"
	let shown = (^kubectl --context $context config view --minify -o 'jsonpath={.clusters[0].cluster.server}' | complete)
	assert equal $shown.exit_code 0 $"no kube context ($context): ($shown.stderr)"
	let url = ($shown.stdout | str trim)
	let u = (try { $url | url parse } catch { {scheme: "", host: "", username: "?", password: "?"} })
	assert ($u.scheme == "https") $"($context)'s API server is ($url): not https"
	assert (($u.username? | default "") == "" and ($u.password? | default "") == "") $"($context)'s API server URL carries credentials: a host before the @ is the one asked"
	assert (($u.host? | default "") in ["127.0.0.1" "localhost" "[::1]" "::1"]) $"($context)'s API server is on ($u.host? | default ''), not on this machine"
	let proxy = (^kubectl --context $context config view --minify -o 'jsonpath={.clusters[0].cluster.proxy-url}' | complete)
	assert (($proxy.stdout | str trim) == "") $"($context)'s cluster entry has a proxy-url ($proxy.stdout | str trim): its requests would leave this machine"
	let labelled = (^kubectl --context $context get namespace -l $label -o name | complete)
	assert equal $labelled.exit_code 0 $labelled.stderr
	let others = ($labelled.stdout | lines | where {|l| $l != "" and $l != $"namespace/($tenant_ns)" })
	assert ($others | is-empty) $"($context) has namespaces with the tenant label besides this test's: ($others | str join ' ')"
}

# A kind cluster of this run's own, deleted whatever the body does (an error, a failed assertion): not on SIGINT or SIGKILL, which leave admission-test-<pid> behind. Delete
# one by hand with `kind delete cluster --name admission-test-<pid>` (its pid is dead).
def with-own-cluster [body: closure] {
	let name = $"admission-test-($nu.pid)"
	# a kubeconfig of its own: the caller's current-context is never switched, and nothing but this cluster is in it
	let kubeconfig = (mktemp --suffix .kubeconfig)
	let made = (^kind create cluster --name $name --kubeconfig $kubeconfig --wait 120s | complete)
	if $made.exit_code != 0 { ^kind delete cluster --name $name --kubeconfig $kubeconfig | complete | ignore; rm -f $kubeconfig; error make {msg: $made.stderr} }
	let r = (try { with-env {KUBECONFIG: $kubeconfig} { do $body $"kind-($name)" }; {ok: true, msg: ""} } catch {|e| {ok: false, msg: $e.msg} })
	^kind delete cluster --name $name --kubeconfig $kubeconfig | complete | ignore
	rm -f $kubeconfig
	if not $r.ok { error make {msg: $r.msg} }
}

# The CloudNativePG CRDs of the version the node runs (1.30.1), installed when the cluster has none: the CRDs of the release bundle alone, held to the digest the bundle had
# when this was written (the operator in it is never applied, so no Cluster is reconciled).
def ensure-cnpg-crds [context: string] {
	let have = (^kubectl --context $context get crd clusters.postgresql.cnpg.io --ignore-not-found -o name | complete)
	if ($have.stdout | str trim | is-not-empty) { return }
	let file = (mktemp --suffix .yaml)
	let got = (^curl -fsSL -o $file https://github.com/cloudnative-pg/cloudnative-pg/releases/download/v1.30.1/cnpg-1.30.1.yaml | complete)
	if $got.exit_code != 0 { rm -f $file; error make {msg: $"the CloudNativePG bundle could not be fetched: ($got.stderr | str trim)"} }
	let sum = (open --raw $file | hash sha256)
	if $sum != $cnpg_bundle_sha256 { rm -f $file; error make {msg: $"the CloudNativePG bundle of v1.30.1 is ($sum), not ($cnpg_bundle_sha256)"} }
	# the bundle's documents that are CRDs (the file is read before it is removed)
	let crds = (open --raw $file | split row "\n---\n" | where {|d| $d =~ '(?m)^kind: CustomResourceDefinition$' })
	rm -f $file
	assert (($crds | length) > 0) "the CloudNativePG bundle holds no CRD"
	let applied = (kubectl-in $context ($crds | str join "\n---\n") apply --server-side --force-conflicts -f -)
	assert equal $applied.exit_code 0 $applied.stderr
	let up = (^kubectl --context $context wait --for=condition=Established crd/clusters.postgresql.cnpg.io --timeout=60s | complete)
	assert equal $up.exit_code 0 $up.stderr
}

# A legacy tenant database: a Cluster made before the engine said enableSuperuserAccess false, with the superuserSecret upstream names. It is made before the policies are
# applied (they would refuse it), as one that predates them is.
def make-legacy-cluster [context: string, ns: string] {
	let legacy = {apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: legacy-db, namespace: $ns}, spec: (cluster-spec legacy | upsert enableSuperuserAccess true | upsert superuserSecret {name: legacy-db-postgres})}
	# a cluster this test used before has its Deny bindings: the Cluster is deleted (no policy judges a delete) and the bindings go until it is made again
	^kubectl --context $context -n $ns delete cluster.postgresql.cnpg.io legacy-db --ignore-not-found | complete | ignore
	for b in (^kubectl --context $context get validatingadmissionpolicybinding -o name | complete | get stdout | lines | where {|l| $l =~ $"/($policy_prefix)-" }) {
		^kubectl --context $context delete $b --ignore-not-found | complete | ignore
	}
	mut made = {exit_code: 1, stderr: ""}
	for _ in 1..30 {
		$made = (kubectl-in $context ($legacy | to json) apply -f -)
		if $made.exit_code == 0 { break }
		sleep 1sec
	}
	assert equal $made.exit_code 0 $made.stderr
}

# What a tenant release does to that Cluster (PRONTO-2163, after PRONTO-2260): the engine's own migrate-superuser, as the publisher would, leaves it with enableSuperuserAccess
# false and no superuserSecret, so CloudNativePG sets the postgres role's password to NULL and the old password logs nobody in. Asked here of the API server: the policies
# refuse a half patch of the legacy Cluster (the superuserSecret dropped, the superuser still on) and judge the engine's patch whole. That the postgres login then fails needs
# the operator and a database: this kind cluster has neither (only the CRDs), so that last step is the node check's, not asked here.
def legacy-cluster-leaves-the-superuser [context: string, ns: string]: nothing -> list<string> {
	mut failed = []
	let get = {|| ^kubectl --context $context -n $ns get cluster.postgresql.cnpg.io legacy-db -o json | from json }
	let before = (do $get)
	if ($before.spec.enableSuperuserAccess? | default false) != true or ($before.spec.superuserSecret?.name? | default "") != "legacy-db-postgres" { return [$"the legacy Cluster was not made as one: ($before.spec | to json)"] }
	# each half patch is refused by the rule it targets, named by its message (a refusal by another rule is no answer)
	for h in [
		{why: "drops the superuserSecret and leaves the superuser on", patch: {spec: {superuserSecret: null}}, says: "sets enableSuperuserAccess: false"}
		{why: "turns the superuser off and keeps the superuserSecret", patch: {spec: {enableSuperuserAccess: false}}, says: "sets only the fields the engine renders"}  # the key allowlist answers first; "sets no superuserSecret" is its twin
		{why: "turns on a resize policy of its own", patch: {spec: {enableSuperuserAccess: false, superuserSecret: null, storage: {resizeInUseVolumes: false}}}, says: "leaves storage.resizeInUseVolumes at the CRD default"}
	] {
		let r = (^kubectl --context $context -n $ns patch cluster.postgresql.cnpg.io legacy-db --type merge --dry-run=server -p ($h.patch | to json --raw) | complete)
		if (verdict $r) != "clusters" or not ($r.stderr | str contains $h.says) { $failed = ($failed | append $"a patch that ($h.why): wanted the clusters rule '($h.says)', got '($r.stderr | str trim)'") }
	}
	let kubeconfig = (mktemp --suffix .kubeconfig)
	^kubectl --context $context config view --minify --flatten | save -f $kubeconfig
	let rendered = [{apiVersion: postgresql.cnpg.io/v1, kind: Cluster, metadata: {name: legacy-db, namespace: $ns}, spec: (cluster-spec legacy)}]
	let moved = (try { with-env {KUBECONFIG: $kubeconfig} { tenant migrate-superuser $ns $rendered [$before] } } catch {|e| rm -f $kubeconfig; error make {msg: $"the engine's migration of the legacy Cluster: ($e.msg)"} })
	rm -f $kubeconfig
	if $moved != [legacy-db] { $failed = ($failed | append $"the engine migrated ($moved | to json), not [legacy-db]") }
	let after = (do $get)
	if ($after.spec.enableSuperuserAccess? | default null) != false { $failed = ($failed | append $"after the migration enableSuperuserAccess is ($after.spec.enableSuperuserAccess? | default null), not false") }
	if ($after.spec.superuserSecret? | default null) != null { $failed = ($failed | append $"after the migration the Cluster still names the superuserSecret ($after.spec.superuserSecret | to json)") }
	$failed
}

def verdict [r: record]: nothing -> string {
	if $r.exit_code == 0 { "" } else if ($r.stderr =~ "ValidatingAdmissionPolicy '([a-z-]+)'") { $r.stderr | parse --regex "ValidatingAdmissionPolicy '(?<p>[a-z-]+)'" | get p | first | str replace $"($policy_prefix)-engine-" "" } else { $"other: ($r.stderr | str trim)" }
}

# PRONTO-2624: a generator-backed ExternalSecret that exists is refused a change of its labels, annotations or spec; its status, a delete and the controller's own writes pass.
# The ExternalSecret is made for real (the policy matches UPDATE only) and deleted at the end; every probe is a server-side dry run.
def frozen-cases [context: string, ns: string]: nothing -> list<string> {
	let es = {apiVersion: "external-secrets.io/v1beta1", kind: ExternalSecret, metadata: {name: "frozen-pw", namespace: $ns, labels: {a: "1"}, annotations: {a: "1"}}, spec: {target: {name: "frozen-pw"}, dataFrom: [{sourceRef: {generatorRef: {apiVersion: "generators.external-secrets.io/v1alpha1", kind: Password, name: "frozen-gen"}}}]}}
	let made = (kubectl-in $context ($es | to json) apply -f -)
	if $made.exit_code != 0 { return [$"the frozen ExternalSecret was not made: ($made.stderr | str trim)"] }
	let eso = "system:serviceaccount:external-secrets:external-secrets"
	let probes = [
		[what patch subresource as wanted];
		["a changed annotation" {metadata: {annotations: {a: "2"}}} "" "" "generated-frozen"]
		["a changed label" {metadata: {labels: {a: "2"}}} "" "" "generated-frozen"]
		["a changed spec" {spec: {refreshInterval: "5m"}} "" "" "generated-frozen"]
		["an added annotation" {metadata: {annotations: {b: "1"}}} "" "" "generated-frozen"]
		["a status update" {status: {refreshTime: "2026-12-03T00:00:00Z"}} "status" "" ""]
		["the controller's own spec write" {spec: {refreshInterval: "5m"}} "" $eso ""]
		["the controller's own status write" {status: {refreshTime: "2026-12-03T00:00:00Z"}} "status" $eso ""]
		["an update that changes nothing" {metadata: {labels: {a: "1"}}} "" "" ""]
	]
	mut failed = []
	for c in $probes {
		let args = [patch externalsecret frozen-pw -n $ns --type merge -p ($c.patch | to json -r) --dry-run=server] | append (if $c.subresource != "" { [--subresource $c.subresource] } else { [] }) | append (if $c.as != "" { [--as $c.as] } else { [] })
		let got = (verdict (^kubectl --context $context ...$args | complete))
		if $got != $c.wanted { $failed = ($failed | append $"frozen ExternalSecret, ($c.what): wanted '($c.wanted)', got '($got)'") }
	}
	let gone = (^kubectl --context $context delete externalsecret frozen-pw -n $ns --dry-run=server | complete)
	if $gone.exit_code != 0 { $failed = ($failed | append $"a DELETE of the frozen ExternalSecret was refused: ($gone.stderr | str trim)") }
	let plain = {apiVersion: "external-secrets.io/v1beta1", kind: ExternalSecret, metadata: {name: "not-generated", namespace: $ns}, spec: {target: {name: "not-generated"}}}
	let made2 = (kubectl-in $context ($plain | to json) apply -f -)
	if $made2.exit_code != 0 { $failed = ($failed | append $"the ExternalSecret with no generator was not made: ($made2.stderr | str trim)") } else {
		let got = (verdict (^kubectl --context $context patch externalsecret not-generated -n $ns --type merge -p '{"spec":{"refreshInterval":"5m"}}' --dry-run=server | complete))
		if $got == "generated-frozen" { $failed = ($failed | append "an ExternalSecret with no generator was frozen") }
		^kubectl --context $context delete externalsecret not-generated -n $ns | complete | ignore
	}
	^kubectl --context $context delete externalsecret frozen-pw -n $ns | complete | ignore
	$failed
}

def test_the_api_server [context: string] {
	guard-cluster $context
	print $"test the API server of ($context) refuses each bad object by its policy and admits the good ones, a namespace without the tenant label is not judged, and a controller's pod is not either..."
	ensure-cnpg-crds $context
	let crd = (^kubectl --context $context get crd clusters.postgresql.cnpg.io --ignore-not-found -o name | complete)
	let has_cnpg = ($crd.stdout | str trim | is-not-empty)
	ensure-eso-crds $context
	# the namespaces and the legacy Cluster come before the policies, which would refuse that Cluster
	for ns in [[$tenant_ns true] [$plain_ns false]] {
		let meta = if $ns.1 { {name: $ns.0, labels: {($label): "true"}} } else { {name: $ns.0} }
		let made = (kubectl-in $context ({apiVersion: v1, kind: Namespace, metadata: $meta} | to json) apply -f -)
		assert equal $made.exit_code 0 $made.stderr
		for sa in [publisher studio-builder app-db] {
			let m = (kubectl-in $context ({apiVersion: v1, kind: ServiceAccount, metadata: {name: $sa, namespace: $ns.0}} | to json) apply -f -)
			assert equal $m.exit_code 0 $m.stderr
		}
	}
	if $has_cnpg { make-legacy-cluster $context $tenant_ns }
	let objects = (schema $"\(#TenantAdmission & {label: \"($label)\", name: \"($policy_prefix)\", actions: [\"Deny\"]}).objects")
	let objects = ($objects | append (schema $"\(#GeneratedFrozen & {name: \"($policy_prefix)\", actions: [\"Deny\"]}).objects"))
	let applied = (kubectl-in $context ({apiVersion: v1, kind: List, items: $objects} | to json) apply --server-side --force-conflicts --field-manager admission-test -f -)
	assert equal $applied.exit_code 0 $applied.stderr
	# a policy and its binding take a moment to be served: ask for a refusal until it comes
	let probe = (cases $tenant_ns | where what == "a NodePort Service" | first)
	mut served = false
	for _ in 1..60 {
		if (verdict (kubectl-in $context ($probe.obj | to json) apply --dry-run=server -f -)) == "services" { $served = true; break }
		sleep 1sec
	}
	assert $served "the policies are served"
	for t in (^kubectl --context $context get validatingadmissionpolicy -o json | from json | get items | where {|p| $p.metadata.name | str starts-with $policy_prefix }) {
		let problems = ($t.status?.typeChecking?.expressionWarnings? | default [])
		assert equal $problems [] $"($t.metadata.name) type-checks: ($problems | to json)"
	}
	mut failed = []
	for c in (cases $tenant_ns) {
		if (not $has_cnpg) and ($c.obj.kind == Cluster) { continue }
		let got = (verdict (kubectl-in $context ($c.obj | to json) apply --dry-run=server -f -))
		let ok = if ($c.says | str starts-with "crd:") { ($got | str starts-with "other:") and ($got | str contains ($c.says | str replace "crd:" "")) } else { $got == $c.says }
		if not $ok { $failed = ($failed | append $"($c.what): wanted '($c.says)', got '($got)'") }
	}
	for c in (cases $plain_ns | where {|c| $c.says != "" and not ($c.says | str starts-with "crd:") }) {
		if (not $has_cnpg) and ($c.obj.kind == Cluster) { continue }
		let got = (verdict (kubectl-in $context ($c.obj | to json) apply --dry-run=server -f -))
		if $got != "" { $failed = ($failed | append $"\(plain namespace\) ($c.what): admitted by no policy, got '($got)'") }
	}
	# a controller makes pods only from templates the policy judged: its request is not judged
	let bad = (cases $tenant_ns | where what == "a pod of an image outside the registry's path" | first)
	let r = ($bad.obj | to json | ^kubectl --context $context --as system:serviceaccount:kube-system:replicaset-controller apply --dry-run=server -f - | complete)
	if (verdict $r) != "" { $failed = ($failed | append $"a pod of the ReplicaSet controller was judged: ($r.stderr | str trim)") }
	if $has_cnpg { $failed = ($failed | append (legacy-cluster-leaves-the-superuser $context $tenant_ns)) }
	$failed = ($failed | append (frozen-cases $context $tenant_ns))
	assert equal $failed [] ($failed | str join "\n")
}
