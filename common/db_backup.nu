# The off-node backup of a CloudNativePG cluster on a metal node, one definition for every plugin that makes one
# (analytics, errors and the two brokers' databases): an ObjectStore at `s3://bucket/folder` on the S3 endpoint, its
# keys the Secret `<db>-backup-s3` (ACCESS_KEY_ID, ACCESS_SECRET_KEY) that the operator puts in the namespace, a base
# backup nightly at 06:00 UTC (none at once: one taken while the archiver's sidecar restarts the instance fails) and
# the WAL archived as it fills by the barman-cloud plugin, kept 30 days (21 at Google): the node's other databases' backups
# (pronto's database.backup).
#
# The store may be at Google instead, `--backup gs://bucket/folder`, and `--backup-endpoint` then says how the pod signs in:
#   google                            a stored key: the Secret `<db>-backup-gcs`, its key credentials.json. Only the ObjectStore differs
#                                     from an S3 store's: the Cluster, and so the pods, render as they did.
#   google,<provider>,<login>         no key: the pod's own token, traded at the workload identity `provider`
#                                     (projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>) for the
#                                     service account `login`, whose project is GOOGLE_CLOUD_PROJECT. The Cluster gains a projected
#                                     volume and two variables, so its pods are replaced. These four databases have one instance and no backup
#                                     yet, so they go to keyless directly; a database with a running primary and a key in use takes the engine's
#                                     two steps instead (token beside the key, then the store alone: node/engine/schema/node.cue, `#Backups`).
#
# Whatever the store, base backups and WAL are gzip and the plugin checks retention every `cleaning_seconds`: neither is an
# option, since an uncompressed WAL costs many times more to keep, and without the interval the plugin lists the bucket every 5
# minutes, far more often than the cleaning needs.
#
# A cluster that is applied without it loses it, so each plugin's `main` takes the backup as a required pair of
# flags (`require`), or an explicit --no-backup, and checks after the apply that the cluster holds it (`verify`).

export const plugin = "barman-cloud.cloudnative-pg.io"

# How often the plugin lists the store to apply retention: 6 hours, in every store.
export const cleaning_seconds = 21600

# The store a `--backup-endpoint` names: `{kind: s3, endpoint}`, `{kind: key}` or `{kind: keyless, provider, login, project, audience}`.
export def store [endpoint: string]: nothing -> record {
	if $endpoint == "google" { return {kind: "key"} }
	if ($endpoint | str starts-with "google,") {
		let parts = ($endpoint | split row ",")
		let provider = ($parts | get 1? | default "")
		let login = ($parts | get 2? | default "")
		if ($parts | length) != 3 or not ($provider =~ '^projects/[0-9]+/locations/global/workloadIdentityPools/[a-z0-9-]+/providers/[a-z0-9-]+$') or not ($login =~ '^[a-z0-9-]+@[a-z][a-z0-9-]{4,28}[a-z0-9]\.iam\.gserviceaccount\.com$') {
			error make {msg: $"--backup-endpoint is google,projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>,<login>@<project>.iam.gserviceaccount.com, not ($endpoint)"}
		}
		return {kind: "keyless", provider: $provider, login: $login, project: ($login | split row "@" | get 1 | split row "." | first), audience: ($provider | split row "/" | get 5)}
	}
	{kind: "s3", endpoint: $endpoint}
}

# The Secret that holds the store's key and what it must hold, or null when the pod signs in with its token.
export def key-secret [db: string, endpoint: string]: nothing -> any {
	match (store $endpoint).kind {
		"s3" => {name: $"($db)-backup-s3", keys: ["ACCESS_KEY_ID" "ACCESS_SECRET_KEY"]}
		"key" => {name: $"($db)-backup-gcs", keys: ["credentials.json"]}
		_ => null
	}
}

# `--backup` and `--backup-endpoint` together, or a --no-backup that says so: never neither, which is how a
# cluster applied by an older command line silently stopped being backed up.
export def require [backup: string, endpoint: string, no_backup: bool, db: string] {
	if $no_backup {
		if ($backup | is-not-empty) or ($endpoint | is-not-empty) { error make {msg: "--no-backup is for a run with no --backup"} }
		print $"WARNING: ($db) is applied with no backup configured: its WAL stays on the node. An ObjectStore, ScheduledBackup and Secret already in the namespace are left as they are, and so is a plugin another field manager set"
		return
	}
	if ($backup | is-empty) or ($endpoint | is-empty) {
		error make {msg: $"($db) has no backup: pass --backup s3://bucket/folder and --backup-endpoint https://…, or --no-backup to say it has none"}
	}
	let kind = (if ($endpoint | str starts-with "google") { (store $endpoint).kind } else { "s3" })
	if $kind != "s3" {
		if not ($backup =~ '^gs://[a-z0-9._-]+/[A-Za-z0-9._-]+$') { error make {msg: $"--backup is gs://bucket/folder with a Google store, not ($backup)"} }
		return
	}
	# The keys go to whatever these name: an http endpoint would send them in the clear.
	if not ($backup =~ '^s3://[a-z0-9.-]+/[A-Za-z0-9._-]+$') { error make {msg: $"--backup is s3://bucket/folder, not ($backup)"} }
	if not ($endpoint =~ '^https://[A-Za-z0-9.-]+(:[0-9]+)?/?$') { error make {msg: $"--backup-endpoint is https://host, not ($endpoint)"} }
}

# The objects of the backup of `db`, and what its Cluster's spec gains: `{secret, cluster, objects}`. `secret` is the Secret
# of the store's key, null with a keyless store.
export def objects [
	--db: string
	--bucket: string      # s3://bucket/folder, or gs://bucket/folder
	--endpoint: string    # https://…, or google, or google,<provider>,<login>
	--namespace: string
	--part-of: string     # The plugin, as its labels name it: pronto-analytics
]: nothing -> record {
	let store = $"($db)-backup"
	let kind = (store $endpoint)
	let secret = (key-secret $db $endpoint | get name?)
	let meta = {|name: string| {name: $name, namespace: $namespace, labels: {"app.kubernetes.io/part-of": $part_of, "app.kubernetes.io/name": $name}} }
	# A Google store keeps 21 days, S3's 30.
	let retention = (if $kind.kind == "s3" { "30d" } else { "21d" })
	let configuration = (match $kind.kind {
		"s3" => {
			destinationPath: $bucket
			endpointURL: $endpoint
			s3Credentials: {
				accessKeyId: {name: $secret, key: "ACCESS_KEY_ID"}
				secretAccessKey: {name: $secret, key: "ACCESS_SECRET_KEY"}
			}
		}
		"key" => {destinationPath: $bucket, googleCredentials: {applicationCredentials: {name: $secret, key: "credentials.json"}}}
		# barman-cloud refuses a store with no credentials; `gkeEnvironment` with no key leaves the pod's own GOOGLE_APPLICATION_CREDENTIALS to sign in.
		_ => {destinationPath: $bucket, googleCredentials: {gkeEnvironment: true}}
	} | merge {data: {compression: "gzip"}, wal: {compression: "gzip"}})
	# The plugin's container shares the pod's volumes and variables, so the token and its credential file are the Cluster's.
	let keyless = if $kind.kind == "keyless" {
		{
			projectedVolumeTemplate: {sources: [
				{serviceAccountToken: {path: "token", audience: $kind.audience, expirationSeconds: 3600}}
				{configMap: {name: $"($store)-google", items: [{key: "credentials.json", path: "credentials.json"}]}}
			]}
			env: [
				{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/projected/credentials.json"}
				{name: "GOOGLE_CLOUD_PROJECT", value: $kind.project}
			]
		}
	} else { {} }
	let credential_file = if $kind.kind == "keyless" {
		[{
			apiVersion: "v1", kind: "ConfigMap", metadata: (do $meta $"($store)-google")
			data: {"credentials.json": ({
				type: "external_account"
				audience: $"//iam.googleapis.com/($kind.provider)"
				subject_token_type: "urn:ietf:params:oauth:token-type:jwt"
				token_url: "https://sts.googleapis.com/v1/token"
				credential_source: {file: "/projected/token"}
				service_account_impersonation_url: $"https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/($kind.login):generateAccessToken"
			} | to json)}
		}]
	} else { [] }
	{
		secret: $secret
		cluster: ({plugins: [{name: $plugin, isWALArchiver: true, parameters: {barmanObjectName: $store}}]} | merge $keyless)
		objects: ($credential_file | append [
			{
				apiVersion: "barmancloud.cnpg.io/v1", kind: "ObjectStore", metadata: (do $meta $store)
				spec: {
					retentionPolicy: $retention
					# Without this block the plugin checks retention every 5 minutes. The API server then defaults the sidecar's logLevel, which adds
					# `--log-level=info` to its arguments, so it is stated here; CloudNativePG's pod comparison ignores arguments, so no pod is replaced for it.
					instanceSidecarConfiguration: {retentionPolicyIntervalSeconds: $cleaning_seconds, logLevel: "info"}
					configuration: $configuration
				}
			}
			{
				apiVersion: "postgresql.cnpg.io/v1", kind: "ScheduledBackup", metadata: (do $meta $db)
				spec: {schedule: "0 0 6 * * *", immediate: false, backupOwnerReference: "self", cluster: {name: $db}, method: "plugin", pluginConfiguration: {name: $plugin}}
			}
		])
	}
}

# The backups' keys must be in the namespace before the WAL archiver starts, or every WAL fails to archive. A keyless store has
# none to wait for.
export def keys-present [remote: closure, kubectl: string, namespace: string, db: string, endpoint: string] {
	let want = (key-secret $db $endpoint)
	if $want == null { return }
	let keys = ("" | do $remote $"($kubectl) get secret ($want.name) -n ($namespace) --ignore-not-found -o go-template='{{range $k, $v := .data}}{{$k}} {{end}}'" | split row " " | where {|k| $k != ""})
	if not ($want.keys | all {|k| $k in $keys }) {
		error make {msg: $"($want.name) in ($namespace) lacks ($want.keys | str join ' and '): put the bucket's keys there first"}
	}
}

# After the apply: the live Cluster archives through the plugin, and its ScheduledBackup and ObjectStore are there.
# Fails otherwise, so a run that dropped the backup says so instead of finishing green.
export def verify [remote: closure, kubectl: string, namespace: string, db: string, bucket: string = ""] {
	let plugins = ("" | do $remote $"($kubectl) get cluster.postgresql.cnpg.io/($db) -n ($namespace) -o jsonpath='{.spec.plugins[*].name}'" | str trim)
	if $plugin not-in ($plugins | split row " ") { error make {msg: $"($db) in ($namespace) has no ($plugin) in spec.plugins after the apply: its WAL is not archived off the node"} }
	# It names the ObjectStore this run made, and archives to the bucket this run was given.
	let named = ("" | do $remote $"($kubectl) get cluster.postgresql.cnpg.io/($db) -n ($namespace) -o jsonpath='{.spec.plugins[*].parameters.barmanObjectName}'" | str trim)
	if $named != $"($db)-backup" { error make {msg: $"($db) in ($namespace) archives through ObjectStore '($named)', not ($db)-backup"} }
	if ($bucket | is-not-empty) {
		# The live store's credentials are of the bucket's kind: a gs:// bucket has Google's and no S3 keys, an s3:// bucket the reverse.
		let s3 = ("" | do $remote $"($kubectl) get objectstore.barmancloud.cnpg.io/($db)-backup -n ($namespace) --ignore-not-found -o jsonpath='{.spec.configuration.s3Credentials}'" | str trim)
		let google = ("" | do $remote $"($kubectl) get objectstore.barmancloud.cnpg.io/($db)-backup -n ($namespace) --ignore-not-found -o jsonpath='{.spec.configuration.googleCredentials}'" | str trim)
		let want_google = ($bucket | str starts-with "gs://")
		if $want_google and (($google | is-empty) or ($s3 | is-not-empty)) { error make {msg: $"($db)-backup in ($namespace) archives to ($bucket) but its credentials are not Google's"} }
		if (not $want_google) and (($s3 | is-empty) or ($google | is-not-empty)) { error make {msg: $"($db)-backup in ($namespace) archives to ($bucket) but its credentials are not S3's"} }
		let path = ("" | do $remote $"($kubectl) get objectstore.barmancloud.cnpg.io/($db)-backup -n ($namespace) --ignore-not-found -o jsonpath='{.spec.configuration.destinationPath}'" | str trim)
		if $path != $bucket { error make {msg: $"($db)-backup in ($namespace) archives to '($path)', not ($bucket)"} }
	}
	let sched = ("" | do $remote $"($kubectl) get scheduledbackup.postgresql.cnpg.io/($db) -n ($namespace) -o jsonpath='{.spec.cluster.name}'" | str trim)
	if $sched != $db { error make {msg: $"($db) in ($namespace) has no ScheduledBackup after the apply"} }
	let store = ("" | do $remote $"($kubectl) get objectstore.barmancloud.cnpg.io/($db)-backup -n ($namespace) --ignore-not-found -o jsonpath='{.metadata.name}'" | str trim)
	if $store != $"($db)-backup" { error make {msg: $"($db) in ($namespace) has no ObjectStore ($db)-backup after the apply"} }
	print $"($db): backup configured \(plugin, ScheduledBackup, ObjectStore)"
}
