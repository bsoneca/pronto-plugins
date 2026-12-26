# Releases the billing broker to a cluster the operator runs (pronto's envs.Metal: k3s on a node
# reached over SSH, its traffic arriving through the node's Cloudflare Tunnel to Envoy Gateway),
# beside release.nu's Cloud Run, in the shape identity/metal.nu gives the identity broker:
#   bin/pronto-billing-broker metal --ssh user@node --kubeconfig K --domain D --secrets F (or --project P) [--fee N] [--sandbox-tenants RE] [--door-asked]
#
# The broker imports nothing from outside its own files, so no image is built: the pinned Deno image
# runs shared.ts, broker/*.ts and the one vendored Postgres client from a ConfigMap. What it keeps
# between requests (the lock on an account while its Checkout opens, the entitlements' `ver`, its
# limits, the Stripe events it delivered) is in a Postgres of its own, `<name>-db`
# (common/broker_db.nu), which the broker reaches by DATABASE_URL; any replica answers any request
# (broker/store.ts, PRONTO-371). Its secrets: with --secrets, the Secret's manifest in a SOPS file
# (common/sops.nu, PRONTO-155); else read with the operator's gcloud from the project's Secret
# Manager, as Cloud Run's release keeps them. Either way they are piped into a Secret on the node,
# never written to a file: the same signing key, so the entitlements it signs verify as Cloud Run's
# did, and the same webhook secret, so Stripe's one webhook (https://<domain>/stripe) is accepted by
# whichever of the two the name points at.
#
# Stripe only through the airlock's door (PRONTO-270): the airlock beside the broker is always made, and
# holds the Stripe keys the secrets hold, a door each; the broker holds none (but while --door-asked
# moves it, PRONTO-218). Secrets with no Stripe key give a broker with no door, which only serves
# the stand-in on a localhost issuer.

const here = path self .

# The broker's login role and database name: rules.cue's brokerRole, which schema_gen.ts emits into broker/schema.sql's
# `-- broker-role:` line, so the database metal.nu creates, the role the broker connects as and the owner the schema hands
# its tables to are one declaration.
def broker-role []: nothing -> string {
	open --raw $"($here)/broker/schema.sql" | lines | where {|l| $l | str starts-with "-- broker-role: " } | first | str replace "-- broker-role: " "" | str trim
}
use ../common/sops.nu
use ../common/airlock.nu [airlock-objects door_port]
use ../common/broker_db.nu
use ../common/db_backup.nu
use ../common/replicas.nu
const deno = "denoland/deno:distroless-2.5.0@sha256:5c4530d4babe37ded3566803e9498e2b5d643b915cce701d8b7b82f87a86629e"
const port = 8080
# The broker's replicas (PRONTO-371): any of them answers any request, since what it keeps is in its
# database (broker/store.ts), so losing one pod, or a node's drain, costs nothing a caller sees.
const replicas = 3
# The keys the airlock holds instead of the broker, by the door each is the credential of.
const door_keys = [
	{door: "stripe", var: "STRIPE_SECRET_KEY", base: "https://api.stripe.com", scheme: "Bearer", headers: ["Stripe-Version"]}
	{door: "stripe-sandbox", var: "STRIPE_SANDBOX_SECRET_KEY", base: "https://api.stripe.com", scheme: "Bearer", headers: ["Stripe-Version"]}
]
# A ConfigMap's keys hold dots, which a cell path would split: look each up whole.
def at [key: string]: record -> string { transpose k v | where k == $key | get v.0 }
# The broker's files as the image sees them under /app/billing, each a ConfigMap key.
const files = [
	{key: "shared.ts", from: "shared.ts", path: "shared.ts"}
	{key: "rules.ts", from: "rules.ts", path: "rules.ts"}
	{key: "main.ts", from: "broker/main.ts", path: "broker/main.ts"}
	{key: "core.ts", from: "broker/core.ts", path: "broker/core.ts"}
	{key: "stripe.ts", from: "broker/stripe.ts", path: "broker/stripe.ts"}
	{key: "door.ts", from: "broker/door.ts", path: "broker/door.ts"}
	{key: "fake.ts", from: "broker/fake.ts", path: "broker/fake.ts"}
	{key: "store.ts", from: "broker/store.ts", path: "broker/store.ts"}
	{key: "connect_retry.ts", from: "broker/connect_retry.ts", path: "broker/connect_retry.ts"}
	{key: "appstore.ts", from: "broker/appstore.ts", path: "broker/appstore.ts"}
	{key: "postgres.js", from: "broker/vendor/postgres.js", path: "broker/vendor/postgres.js"}
]
# Each variable the Secret `<name>` holds, and the Secret Manager secret it is read from (<service>-<suffix>).
const live_secrets = [
	{var: "BROKER_SECRET", suffix: "secret"}
	{var: "BILLING_SIGNING_KEY", suffix: "signing-key"}
	{var: "STRIPE_SECRET_KEY", suffix: "stripe-key"}
	{var: "STRIPE_WEBHOOK_SECRET", suffix: "webhook-secret"}
]
const sandbox_secrets = [
	{var: "STRIPE_SANDBOX_SECRET_KEY", suffix: "sandbox-stripe-key"}
	{var: "STRIPE_SANDBOX_WEBHOOK_SECRET", suffix: "sandbox-webhook-secret"}
]

# Every object the broker is on a metal cluster, as YAML documents. `sources` holds each file's text by
# its key; `settings` the broker's plain env; `secrets` the variables its Secret `<name>` holds.
export def manifests [
	--domain: string
	--sources: record
	--settings: list<record> = []
	--secrets: list<string> = []
	--namespace: string = "billing"
	--name: string = "billing-broker"
	--database-only # Only the namespace and the broker's database, which a release brings up before the broker is replaced
	--door-asked # While it moves (PRONTO-218): each call through the door when its tenant asks (its flag), the broker keeping its keys
	--backup: string = ""          # The database's backups, s3://bucket/folder (common/db_backup.nu); none when empty
	--backup-endpoint: string = "" # The bucket's S3 endpoint, https://…; or google, or google,<provider>,<login> for a gs:// bucket (common/db_backup.nu)
]: nothing -> string {
	if ($backup | is-not-empty) and ($backup_endpoint | is-empty) { error make {msg: "--backup needs --backup-endpoint"} }
	let labels = {"app.kubernetes.io/name": $name, "app.kubernetes.io/part-of": "pronto-billing"}
	let lock = $"($name)-airlock"
	let lock_labels = {"app.kubernetes.io/name": $lock, "app.kubernetes.io/part-of": "pronto-billing"}
	# Through the door, the broker's env names no Stripe key, and the airlock's names those it holds.
	let held = ($door_keys | where {|k| $k.var in $secrets })
	let doors = ($held | is-not-empty)
	if $door_asked and not $doors { error make {msg: "--door-asked moves the broker between its Stripe key and the door: the secrets hold no Stripe key"} }
	# While the flag moves it, the broker keeps its keys beside the door; after, the airlock alone holds them.
	let secrets = if $door_asked { $secrets } else { $secrets | where {|v| $v not-in ($held | get var) } }
	let settings = ($settings ++ (if $doors { [{name: "STRIPE_DOOR", value: $"http://($lock):($door_port)"}] } else { [] })
		++ (if $door_asked { [{name: "STRIPE_DOOR_ASKED", value: "1"}] } else { [] }))
	let meta = {namespace: $namespace, labels: $labels}
	# The broker's database (common/broker_db.nu).
	let db = $"($name)-db"
	let backup_objects = (if ($backup | is-empty) { null } else { db_backup objects --db $db --bucket $backup --endpoint $backup_endpoint --namespace $namespace --part-of "pronto-billing" })
	let database = (broker_db objects $namespace $db "pronto-billing" (broker-role) $labels $backup_objects)
	if $database_only { return ([{apiVersion: "v1", kind: "Namespace", metadata: {name: $namespace, labels: $labels}}] ++ $database | each { to yaml } | str join "---\n") }
	# A change to a file is a new pod: the files' digest is the template's.
	let digest = ($files | each {|f| $sources | at $f.key } | str join "\n" | hash sha256 | str substring 0..15)
	# The addresses no public service has: what the broker never needs to reach.
	let private = ["10.0.0.0/8" "172.16.0.0/12" "192.168.0.0/16"]
	[
		{apiVersion: "v1", kind: "Namespace", metadata: {name: $namespace, labels: $labels}}
		{apiVersion: "v1", kind: "ConfigMap", metadata: ($meta | insert name $"($name)-files"), data: ($files | reduce -f {} {|f, acc| $acc | merge {($f.key): ($sources | at $f.key)} })}
		{
			apiVersion: "apps/v1", kind: "Deployment", metadata: ($meta | insert name $name)
			spec: {
				replicas: $replicas
				# A new pod is ready before an old one goes: never fewer than `replicas` answering.
				strategy: {type: "RollingUpdate", rollingUpdate: {maxUnavailable: 0, maxSurge: 1}}
				selector: {matchLabels: $labels}
				template: {
					metadata: {labels: $labels, annotations: {"pronto.dev/files": $digest}}
					spec: {
						automountServiceAccountToken: false
						topologySpreadConstraints: (replicas spread $labels)
						securityContext: {runAsNonRoot: true, runAsUser: 1993, runAsGroup: 1993, seccompProfile: {type: "RuntimeDefault"}}
						containers: [{
							name: "broker"
							image: $deno
							args: ["run" "--allow-net" "--allow-env" "--allow-read=/app" "--allow-write=/deno-dir" "/app/billing/broker/main.ts"]
							ports: [{name: "http", containerPort: $port}]
							env: ([
								{name: "PORT", value: ($port | into string)}
								{name: "DENO_DIR", value: "/deno-dir"}
								{name: "BROKER_ISSUER", value: $"https://($domain)"}
							] ++ $settings ++ ($secrets | each {|v| {name: $v, valueFrom: {secretKeyRef: {name: $name, key: $v}}} }) ++ [(broker_db url-env $db)])
							securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}}
							resources: {requests: {cpu: "50m", memory: "64Mi"}, limits: {memory: "256Mi"}}
							startupProbe: {httpGet: {path: "/health", port: $port}, periodSeconds: 1, failureThreshold: 60}
							readinessProbe: {httpGet: {path: "/health", port: $port}, periodSeconds: 10}
							livenessProbe: {httpGet: {path: "/health", port: $port}, periodSeconds: 20, failureThreshold: 3}
							volumeMounts: [
								{name: "files", mountPath: "/app/billing", readOnly: true}
								{name: "deno-dir", mountPath: "/deno-dir"}
								{name: "tmp", mountPath: "/tmp"}
							]
						}]
						volumes: [
							{name: "files", configMap: {name: $"($name)-files", items: ($files | each {|f| {key: $f.key, path: $f.path} })}}
							{name: "deno-dir", emptyDir: {}}
							{name: "tmp", emptyDir: {}}
						]
					}
				}
			}
		}
		{apiVersion: "v1", kind: "Service", metadata: ($meta | insert name $name), spec: {selector: $labels, ports: [{name: "http", port: $port, targetPort: $port}]}}
		...(replicas budget $meta $name $labels $replicas)
		# Behind the node's tunnel: Cloudflare holds the certificate, Envoy routes by host.
		{
			apiVersion: "gateway.networking.k8s.io/v1", kind: "Gateway", metadata: ($meta | insert name $name)
			spec: {gatewayClassName: "eg", listeners: [{name: "http", protocol: "HTTP", port: 80, hostname: $domain, allowedRoutes: {namespaces: {from: "Same"}}}]}
		}
		{
			apiVersion: "gateway.networking.k8s.io/v1", kind: "HTTPRoute", metadata: ($meta | insert name $name)
			spec: {
				parentRefs: [{name: $name}]
				hostnames: [$domain]
				rules: [{matches: [{path: {type: "PathPrefix", value: "/"}}], backendRefs: [{name: $name, port: $port}]}]
			}
		}
		# Nothing in or out but what it serves and what it asks: requests on its port, DNS, and HTTPS to
		# public addresses (each app's origin it pushes entitlements to), and the airlock's door, the
		# broker's one way to Stripe (PRONTO-270; PRONTO-220 guards against any other).
		{
			apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: ($meta | insert name $name)
			spec: {
				podSelector: {matchLabels: $labels}
				policyTypes: ["Ingress" "Egress"]
				ingress: [{ports: [{protocol: "TCP", port: $port}]}]
				egress: ([
					{ports: [{protocol: "UDP", port: 53} {protocol: "TCP", port: 53}]}
					(broker_db egress $db)
					{to: [{ipBlock: {cidr: "0.0.0.0/0", except: $private}}], ports: [{protocol: "TCP", port: 443}]}
				] ++ [{to: [{podSelector: {matchLabels: $lock_labels}}], ports: [{protocol: "TCP", port: $door_port}]}])
			}
		}
	] ++ $database ++ (airlock-objects $namespace $lock $lock_labels $labels $name $held)
	| each { to yaml } | str join "---\n"
}

# The broker's files from this checkout, by their ConfigMap keys.
export def sources []: nothing -> record {
	$files | reduce -f {} {|f, acc| $acc | merge {($f.key): (open --raw $"($here)/($f.from)")} }
}

# gcloud on the Python pinned beside it (release.nu says why).
def gc-secret [name: string, project: string]: nothing -> string {
	let r = (with-env {CLOUDSDK_PYTHON: python3.12, CLOUDSDK_PYTHON_SITEPACKAGES: "0"} { ^$env.SAYT_MISE_BIN exec gcloud@589.0.0 python@3.12.11 -- gcloud --quiet secrets versions access latest --secret $name --project $project | complete })
	if $r.exit_code != 0 { error make {msg: $"gcloud secrets versions access ($name): ($r.stderr | str trim)"} }
	let v = ($r.stdout | str trim --right --char "\n")
	if ($v | is-empty) or ($v | str contains "\n") { error make {msg: $"($name) is empty or spans lines, which an env file cannot hold"} }
	$v
}

# A node command's result: its output when it exited 0, else an error naming it, so a failed apply or
# rollout stops the run instead of being printed past (a ssh pipe's failure is no error in nu).
export def checked [r: record, what: string]: nothing -> string {
	if $r.exit_code != 0 { error make {msg: $"($what) failed on the node, exit code ($r.exit_code): ($r.stderr | str trim)"} }
	if ($r.stderr | str trim | is-not-empty) { print --stderr ($r.stderr | str trim) }
	$r.stdout
}

# The broker's files ConfigMap, apart from the rest of the objects: it holds every file's text, over the
# 256 KiB a client-side apply's last-applied annotation may be, so it is applied server-side.
export def split-files-configmap [yaml: string, name: string]: nothing -> record<files: string, rest: string> {
	let docs = ($yaml | split row --regex '(?m)^---\n' | where {|d| $d | str trim | is-not-empty })
	let mine = {|d| let o = ($d | from yaml); $o.kind == "ConfigMap" and $o.metadata.name == $"($name)-files" }
	let files = ($docs | where {|d| do $mine $d })
	if ($files | length) != 1 { error make {msg: $"the objects hold ($files | length) ConfigMaps named ($name)-files, not one"} }
	{files: ($files | first), rest: ($docs | where {|d| not (do $mine $d) } | str join "---\n")}
}

# The pod to ask once a rollout is done: a Ready pod of the Deployment's newest ReplicaSet (the one at its
# revision), never one left from before. Takes `kubectl get -o json` of the Deployment, its ReplicaSets and its pods.
export def newest-pod [deploy: record, sets: record, pods: record]: nothing -> record {
	let rev = ($deploy.metadata.annotations | get "deployment.kubernetes.io/revision")
	let set = ($sets.items | where {|r| ($r.metadata.annotations? | default {} | get -o "deployment.kubernetes.io/revision") == $rev })
	if ($set | is-empty) { error make {msg: $"no ReplicaSet at the Deployment's revision ($rev)"} }
	let hash = ($set | first | get metadata.labels.pod-template-hash)
	let ready = ($pods.items | where {|p| ($p.metadata.labels | get -o pod-template-hash) == $hash and ($p.metadata | get -o deletionTimestamp) == null and ($p.status.conditions? | default [] | any {|c| $c.type == "Ready" and $c.status == "True" }) })
	if ($ready | is-empty) { error make {msg: $"no Ready pod in the newest ReplicaSet ($hash)"} }
	{hash: $hash, ip: ($ready | first | get status.podIP), ready: ($ready | length)}
}

# The broker's plain settings (its Secrets aside): BILLING_TUNNEL_ADDRESS is on, as every request reaches the node's broker through the tunnel.
export def broker-settings [fee: int, sandbox_tenants: string]: nothing -> list<record<name: string, value: string>> {
	([{name: "BILLING_FEE_PERCENT", value: ($fee | into string)} {name: "BILLING_TUNNEL_ADDRESS", value: "1"}]
		++ (if ($sandbox_tenants | is-not-empty) { [{name: "BILLING_SANDBOX_TENANTS", value: $sandbox_tenants}] } else { [] }))
}

export def main [
	--ssh: string                  # The node, as the app's envs.Metal names it: user@203.0.113.7
	--kubeconfig: string           # The cluster's kubeconfig on the node
	--domain: string               # Where the broker answers, its issuer: billing.example.com
	--project: string = ""         # The Google Cloud project whose Secret Manager holds the broker's secrets
	--secrets: string = ""         # Or the SOPS file holding the Secret <service>, in a pronto checkout (its services/billing-broker/secrets.metal.enc.yaml)
	--fee: int = 0                 # The share of each payment the platform keeps, in percent
	--sandbox-tenants: string = "" # As release.nu: the tenants that buy through Stripe's sandbox
	--namespace: string = "billing"
	--service: string = "billing-broker" # The secrets' names in Secret Manager are <service>-<suffix>, as release.nu stores them
	--door-asked # Each call through the door when its tenant asks (the app's flag, told by its billing service); the broker keeps its keys until a deploy without it (PRONTO-218)
	--backup: string = ""          # The database's backups, s3://bucket/folder: required, as --backup-endpoint, unless --no-backup
	--backup-endpoint: string = "" # The bucket's S3 endpoint, https://…; or google, or google,<provider>,<login> for a gs:// bucket (common/db_backup.nu)
	--no-backup                    # Apply the database with no off-node backup: a cluster that had one loses it
] {
	if ([$ssh $kubeconfig $domain] | any { is-empty }) { error make {msg: "--ssh, --kubeconfig and --domain are all required"} }
	db_backup require $backup $backup_endpoint $no_backup $"($service)-db"
	if ($project | is-empty) == ($secrets | is-empty) { error make {msg: "name where the secrets are: --secrets <file>, or --project <Secret Manager's project>"} }
	if not ($fee >= 0 and $fee < 100) { error make {msg: "--fee is a percentage under 100"} }
	let sandbox = ($sandbox_tenants | is-not-empty)
	let keys = ($live_secrets ++ (if $sandbox { $sandbox_secrets } else { [] }))
	let settings = (broker-settings $fee $sandbox_tenants)
	let kubectl = $"env KUBECONFIG=($kubeconfig) kubectl"
	let remote = {|cmd: string| let r = ($in | ^ssh -o BatchMode=yes $ssh $cmd | complete); checked $r $cmd }
	let yaml = (manifests --domain $domain --sources (sources) --settings $settings --secrets ($keys | get var) --namespace $namespace --name $service --door-asked=$door_asked --backup $backup --backup-endpoint $backup_endpoint)
	# The namespace first, so the Secret has somewhere to go before the pod that reads it.
	$"apiVersion: v1\nkind: Namespace\nmetadata:\n  name: ($namespace)\n" | do $remote $"($kubectl) apply -f -" | print
	# The secrets through ssh's stdin alone: never a file, never an argument.
	if ($secrets | is-not-empty) {
		sops decrypt $secrets | sops secret-manifests $service $namespace ($keys | get var) | do $remote (sops apply-command $kubectl $namespace) | print
	} else {
		let secret_env = ($keys | each {|s| $"($s.var)=(gc-secret $"($service)-($s.suffix)" $project)" } | str join "\n")
		$"($secret_env)\n" | do $remote $"($kubectl) create secret generic ($service) -n ($namespace) --from-env-file=/dev/stdin --dry-run=client -o yaml | ($kubectl) apply -f -" | print
	}
	# The broker's database first, and its wait: the broker is replaced only once what it keeps is there to read
	# (its login's Secret is made in the cluster, then the cluster starts).
	# The backup's keys are there before the archiver starts, and the database is applied with the backup both times.
	if not $no_backup { db_backup keys-present $remote $kubectl $namespace $"($service)-db" $backup_endpoint }
	manifests --database-only --domain $domain --sources (sources) --namespace $namespace --name $service --backup $backup --backup-endpoint $backup_endpoint | do $remote $"($kubectl) apply -f -" | print
	do $remote $"($kubectl) wait --for=condition=Ready cluster.postgresql.cnpg.io/($service)-db -n ($namespace) --timeout=300s" | print
	# The broker's tables, from broker/schema.sql (add-only, idempotent), on the database's primary, before the
	# broker is replaced: the broker runs no DDL and fails at start when they are missing.
	let primary = (do $remote $"($kubectl) get cluster.postgresql.cnpg.io/($service)-db -n ($namespace) -o jsonpath='{.status.currentPrimary}'" | str trim)
	if ($primary | is-empty) { error make {msg: $"the broker's database ($service)-db names no primary"} }
	open --raw $"($here)/broker/schema.sql" | do $remote $"($kubectl) exec -i -n ($namespace) ($primary) -c postgres -- psql -X -v ON_ERROR_STOP=1 -U postgres -d (broker-role)" | print
	# The files ConfigMap first and server-side, under its own field manager (the default `kubectl` one keeps writing the oversized last-applied annotation) (--force-conflicts takes it over from the client-side apply that made it,
	# for this field manager only); then the rest.
	let parts = (split-files-configmap $yaml $service)
	$parts.files | do $remote $"($kubectl) apply --server-side --force-conflicts --field-manager=pronto-billing -f -" | print
	$parts.rest | do $remote $"($kubectl) apply -f -" | print
	if not $no_backup { db_backup verify $remote $kubectl $namespace $"($service)-db" $backup }
	do $remote $"($kubectl) rollout restart deployment/($service)-airlock -n ($namespace) >/dev/null && ($kubectl) rollout status deployment/($service)-airlock -n ($namespace) --timeout=300s" | print
	do $remote $"($kubectl) rollout restart deployment/($service) -n ($namespace) >/dev/null && ($kubectl) rollout status deployment/($service) -n ($namespace) --timeout=120s" | print
	# Only a finished rollout gets here (a failed one stopped the run). Ask a pod of the new ReplicaSet itself, then
	# the gateway: the broker answers, signing with the key the domain's current broker publishes.
	let get = {|what: string| "" | do $remote $"($kubectl) get ($what) -n ($namespace) -o json" | from json }
	let pod = (newest-pod (do $get $"deployment/($service)") (do $get $"rs -l app.kubernetes.io/name=($service)") (do $get $"pods -l app.kubernetes.io/name=($service)"))
	let pod_health = ("" | do $remote $"curl -sS --max-time 10 -o /dev/null -w '%{http_code}' http://($pod.ip):($port)/health" | str trim)
	if $pod_health != "200" { error make {msg: $"the new pod ($pod.ip) of ReplicaSet ($pod.hash) answered ($pod_health) on /health"} }
	let gateway = (do $remote $"($kubectl) get svc -n envoy-gateway-system pronto-gateway -o jsonpath='{.spec.clusterIP}'" | str trim)
	let health = (do $remote $"curl -fsS --max-time 10 -o /dev/null -w '%{http_code}' -H 'Host: ($domain)' http://($gateway)/health" | str trim)
	if $health != "200" { error make {msg: $"the broker behind the gateway answered ($health) on /health"} }
	let node_keys = (do $remote $"curl -fsS --max-time 10 -H 'Host: ($domain)' http://($gateway)/jwks" | from json | get keys.kid)
	let live_keys = (http get $"https://($domain)/jwks" | get keys.kid)
	if $node_keys != $live_keys { error make {msg: $"the node's broker signs with ($node_keys | str join ','), https://($domain) with ($live_keys | str join ',')"} }
	print $"billing: the broker answers on the node for ($domain) behind the gateway, signing with ($node_keys | str join ','); point ($domain) at the tunnel to serve it"
}
