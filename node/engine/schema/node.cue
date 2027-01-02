package schema

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"encoding/yaml"
	"list"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// The node release engine's schema (README.md, "The node release engine"): the release of a pronto
// app onto the Contabo node's k3s, written as the app's own `node/schema/node.cue`. It imports
// nothing of upstream pronto: the app renders upstream's manifests itself,
//
//   upstream: (k8s.#BuildManifests & {release: App, env: Node.environment}).objects
//
// and hands them to #Manifests, which patches, adds to and checks them. The interface with upstream
// is its CUE (k8s.#BuildManifests, k8s.#Environment), and the contract test (node/engine/contract_test.nu)
// pins what a version of it renders.

// The versions of the operators the node runs: one place. The engine installs none of them; their
// owner is the node's own prep, and a bump there is a bump here, in a pin pull request. Each must
// have its row in #Served, or an app's generate fails.
#Operators: {
	dapr:            *"1.16.21" | string
	cnpg:            *"1.30.1" | string
	externalSecrets: *"0.10.5" | string
	envoyGateway:    *"1.2.4" | string
	gatewayAPI:      *"1.2.1" | string
	barmanCloud:     *"0.15.1" | string

	// The (apiVersion/kind) pairs the release may emit: the core ones, and each operator's at the
	// version above. A version without a row is an error (it has not been looked at).
	served: list.Concat([#Served.core, #Served.dapr[dapr], #Served.cnpg[cnpg], #Served.externalSecrets[externalSecrets],
		#Served.envoyGateway[envoyGateway], #Served.gatewayAPI[gatewayAPI], #Served.barmanCloud[barmanCloud]])
}

// What each operator version serves, as `apiVersion/Kind`, from the node's own dry run of
// 2026-11-19 (29 of 29 objects of upstream v1.5.1's aprende accepted).
#Served: {
	core: [
		"v1/Namespace", "v1/Service", "v1/ConfigMap", "v1/Secret", "v1/ResourceQuota", "v1/LimitRange",
		"apps/v1/Deployment", "batch/v1/Job", "batch/v1/CronJob", "v1/ServiceAccount", "networking.k8s.io/v1/NetworkPolicy",
	]
	dapr: "1.16.21":           ["dapr.io/v1alpha1/Configuration", "dapr.io/v1alpha1/Resiliency"]
	cnpg: "1.30.1":            ["postgresql.cnpg.io/v1/Cluster", "postgresql.cnpg.io/v1/ScheduledBackup", "postgresql.cnpg.io/v1/Backup"]
	externalSecrets: "0.10.5": ["external-secrets.io/v1beta1/ExternalSecret", "generators.external-secrets.io/v1alpha1/Password"]
	envoyGateway: "1.2.4":     ["gateway.envoyproxy.io/v1alpha1/BackendTrafficPolicy"]
	gatewayAPI: "1.2.1":       ["gateway.networking.k8s.io/v1/Gateway", "gateway.networking.k8s.io/v1/HTTPRoute"]
	barmanCloud: "0.15.1":     ["barmancloud.cnpg.io/v1/ObjectStore"]
}

// What `retire` may delete, with the resource kubectl is told (kind.group, unambiguous). Never an
// ExternalSecret, an ObjectStore or a ScheduledBackup (they carry the database's credentials and
// archive), a Cluster, a volume claim, a Secret, or anything cluster-scoped.
#RetireKinds: {
	Deployment:           "deployment.apps"
	Service:              "service"
	ConfigMap:            "configmap"
	Job:                  "job.batch"
	CronJob:              "cronjob.batch"
	ServiceAccount:       "serviceaccount"
	HTTPRoute:            "httproute.gateway.networking.k8s.io"
	NetworkPolicy:        "networkpolicy.networking.k8s.io"
	BackendTrafficPolicy: "backendtrafficpolicy.gateway.envoyproxy.io"
}

// What a tenant's release never retires, though an operator's may: a NetworkPolicy and a CronJob (its publisher may not delete them) and a
// ServiceAccount (the provisioner's publisher is one, and its RoleBinding and Role are not retirable kinds at all). Said once here; the
// violation below and the engine's own check (tenant.nu check-retire) both read it.
#TenantNoRetire: ["NetworkPolicy", "CronJob", "ServiceAccount"]

// What no object of a tenant's release may carry or be, read by the engine's own check of the rendered objects (tenant.nu check-objects):
// the metadata fields that hand an object's life to another (an ownerReference to the provisioner's publisher account, which Kubernetes then
// garbage-collects when the owner is not found; a finalizer that holds an object undeletable) -- the engine sets what it needs itself -- and the
// objects the provisioner and the engine own, which a release neither writes nor seeds: the publisher's account, the namespace's record
// of the release and the root CA bundle every namespace gets.
#TenantRefusedMetadata: ["ownerReferences", "finalizers"]

// The namespaces a service's egress may name instead of an address block: the Envoy Gateway's, whose data-plane pods a live release's door
// check dials from the pod it runs in. Another is a change here, never an app's.
#EgressNamespaces: ["envoy-gateway-system"]
#TenantReserved: [
	{kind: "ServiceAccount", name: "publisher"},
	{kind: "ConfigMap", name: "pronto-release"},
	{kind: "ConfigMap", name: "kube-root-ca.crt"},
]

// Kinds that live outside a namespace: never rendered by the engine, an app's release has no
// right to them.
#ClusterScoped: ["ClusterRole", "ClusterRoleBinding", "CustomResourceDefinition", "StorageClass", "PersistentVolume",
	"GatewayClass", "ClusterIssuer", "ClusterSecretStore", "MutatingWebhookConfiguration", "ValidatingWebhookConfiguration",
	"ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding", "IngressClass", "PriorityClass", "Node"]

// The target upstream's #BuildManifests renders for: a #Environment of upstream's, spelled here so
// this file imports nothing. `IfNotPresent` is exact because every image is `repo:tag@digest`
// (a restart never needs the registry).
#Environment: {
	name:             "gke"
	registry:         string & !=""
	gatewayClassName: *"eg" | string
	storageClass:     *"local-path" | string
	imagePullPolicy:  *"IfNotPresent" | "Always"
	domainSuffix:     *"bsoneca.com" | string
	platform:         *"linux/amd64" | string
	policiesLate:     *false | bool
}

// The backups of a production database: Barman Cloud to an S3 bucket, or to Google Cloud Storage when `google` is set. Names are the
// ones the fork made for Studio, so adopting the engine keeps the archiver's timeline.
//
// `gzip` (off until an app turns it on, PRONTO-1982) is the one choice an app has over how the store works. Off, the ObjectStore is written as the engine wrote it before
// (no compression, no sidecar block). On, base backups and WAL are gzip, and the store's retention check runs every `#BackupsCleaningSeconds`: without the block that sets it
// the plugin checks every 5 minutes, which lists the bucket often enough to be the larger part of the bill. The block also makes the API server default the sidecar's `logLevel`,
// which adds `--log-level=info` to its arguments; CloudNativePG's pod comparison ignores container arguments, so the Cluster is unchanged and no pod is replaced for it. The
// argument starts at the next replacement of a pod, and the interval is read from the store at each cycle. Backups already written as gzip stay readable when it is turned off
// again: barman picks each object's decompression from its file extension, so a restore reads plain and gzip objects of one backup alike. Nothing else of the compression
// or the interval can be chosen, in either state.
//
// `google` is a store at Google, in steps that never change the store and the pods in one release (a running primary with the new store
// and no token volume cannot upload, and its old primary then never rejoins):
//   google: {}                          a stored key: the Secret `credentials` (default `<app>-backup-gcs`), its key `keys.applicationCredentials`.
//                                       Against an S3 store only the ObjectStore changes: the Cluster, and so the pods, render exactly as they did.
//   google: {token: {...}}              the same store, and the Cluster gains a projected token volume, its credential file (a ConfigMap) and
//                                       GOOGLE_CLOUD_PROJECT, so the pods are replaced while the key still works.
//   google: {token: {...}, keyless: true}  the store signs in with the token alone and the release reads no Secret. Its Cluster equals the one above's.
// A Google store keeps 21 days, as the design says; S3's keeps 30.
#BackupsCleaningSeconds: 21600
#Backups: {
	_name:    string
	// A bucket's name alone: the scheme and the folder are `path`'s and the store's.
	bucket:   =~"^[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]$"
	path:     string & !=""
	schedule: *"0 0 3 * * *" | string
	gzip:     *false | bool
	google?: {
		token?: {
			// The project, which Google's library reads as GOOGLE_CLOUD_PROJECT.
			project!: =~"^[a-z][a-z0-9-]{4,28}[a-z0-9]$"
			// `projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/<provider>`, and the login the token is traded for.
			provider!:       =~"^projects/[0-9]+/locations/global/workloadIdentityPools/[a-z0-9-]+/providers/[a-z0-9-]+$"
			serviceAccount!: =~"^[a-z0-9-]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$"
			// What the provider admits as the token's audience: the pool's name, one pool for each server (infra/gcp/backups.cue).
			audience: string | *strings.Split(provider, "/")[5]
		}
		// Set (true), the store signs in with the token alone, which a store with no key needs.
		keyless?: true
		if keyless != _|_ {token: _}
	}
	if google == _|_ {
		retention:   *"30d" | =~"^[0-9]+[dwm]$"
		endpoint:    *"https://usc1.contabostorage.com" | string
		credentials: *"\(_name)-backup-s3" | (string & !="")
		keys: {
			accessKeyId:     *"ACCESS_KEY_ID" | string
			secretAccessKey: *"ACCESS_SECRET_KEY" | string
		}
	}
	if google != _|_ {
		retention: *"21d" | =~"^[0-9]+[dwm]$"
	}
	if google != _|_ && google.keyless == _|_ {
		credentials: *"\(_name)-backup-gcs" | (string & !="")
		keys: applicationCredentials: *"credentials.json" | string
	}
	// The Secret the release reads for the store, none when the store signs in with the token alone.
	if google != _|_ && google.keyless != _|_ {
		credentials: null
	}
}

// A tenant's ceiling: the namespace's quota and the defaults a container gets without its own.
#Tenant: {
	quota: {
		requestsCPU:    *"4" | string
		requestsMemory: *"8Gi" | string
		limitsCPU:      *"8" | string
		limitsMemory:   *"16Gi" | string
		pods:           *30 | int
		pvcs:           *6 | int
		storage:        *"20Gi" | string
	}
	limitRange: {
		defaultCPU:           *"500m" | string
		defaultMemory:        *"512Mi" | string
		defaultRequestCPU:    *"50m" | string
		defaultRequestMemory: *"64Mi" | string
		maxCPU:               *"4" | string
		maxMemory:            *"8Gi" | string
	}
	// Egress the namespace may open beyond upstream's own policies: an extra NetworkPolicy.
	egress: *[] | [...{to?: [...{...}], ports?: [...{...}]}]
	// A tenant's own release (PRONTO-740 S2, `release.nu --tenant <namespace> --host <host>`, which passes the tags `tenant` and
	// `tenantHost`): the release runs as the namespace's publisher, a ServiceAccount whose rights are the namespace's alone, in
	// a namespace its provisioner made (with the quota, the limit range and the policies above, which the publisher never writes).
	// Naming the namespace is what makes the release a tenant's: then the host is the one address the namespace was given, the
	// images are under the namespace's own path of the node's registry, and the build is the tenants' sandboxed buildkitd, never
	// the operator's (which has no sandbox and can overwrite any image in the registry).
	namespace?: =~"^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" & !="default" & !~"^(kube|pronto)-"
	host?:      =~"^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?)+$"
	if namespace != _|_ {
		host:     string
		buildkit: *"tcp://buildkitd.pronto-buildkit-tenants.svc:1234" | =~"^tcp://buildkitd\\.pronto-buildkit-tenants\\.svc(\\.cluster\\.local)?:[0-9]{1,5}$"
	}
}

// The kinds a tenant's publisher may write, as `apiVersion/kind`, in the order of #PublisherResources: the subset of `operators.served` that
// the publisher Role grants (#PublisherRole, below, made from the same table). A kind outside it makes a tenant's release refuse before anything is written.
#PublisherKinds: [for k, _ in #PublisherResources {k}]

// What a publisher's Kubernetes Role grants (PRONTO-2123), made from #PublisherResources: the Role is no list of its own, so a kind added to the table reaches it
// with no second edit, and a kind outside the table (an Ingress, a PersistentVolumeClaim) is one the Role cannot hold.
// The verbs on a kind it writes (every kind of the table), and the verbs on what it only reads.
#PublisherVerbs:     ["get", "list", "watch", "create", "update", "patch", "delete"]
#PublisherReadVerbs: ["get", "list", "watch"]

// What the release only reads, never writes. On every release: the database's pods (release.nu `wait-primary`, and `wait-standbys` with more than one instance), the Dapr
// sidecar check and the logs of a Job's pods. When a release fails: `rollout undo`, which lists a Deployment's ReplicaSets (rollback.nu), and the evidence printed first
// (release.nu `rollout-evidence`). The Deployment, the Job and the database operator make these objects: the publisher writes none, so none of these is in
// #PublisherResources. Do not remove one of these as "evidence only".
#PublisherReads: [
	{group: "", resources: ["pods", "pods/log"]},
	{group: "apps", resources: ["replicasets"]},
]

// The Lease that serialises the releases of one namespace (nslease.nu `lease_name`): created to take it, then read, replaced, renewed and deleted by that name alone.
#PublisherLease: {group: "coordination.k8s.io", resource: "leases", name: "pronto-release"}

// The rules of a tenant's publisher Role, as RBAC PolicyRules: `rules` for a game's namespace, and `appRules` for an app's, which leaves out the whole verb set on Secrets
// (an app's Secrets hold its database credentials) for a create and, on the Secrets named in `appSecretNames` alone, a get, update, patch and delete. Studio's Role (apps/studio/spec/tenants.cue) stays a
// separate list until it adopts these, so a kind added to the table does not reach a live Role until then. One rule for each API group of the table, in the order the table first names it.
#PublisherRole: {
	appSecretNames: [string, ...string]
	_groups: {for _, r in #PublisherResources {(r.group): _}}
	rules: [
		for g, _ in _groups {apiGroups: [g], resources: [for _, r in #PublisherResources if r.group == g {r.resource}], verbs: #PublisherVerbs},
		for r in #PublisherReads {apiGroups: [r.group], resources: r.resources, verbs: #PublisherReadVerbs},
		{apiGroups: [#PublisherLease.group], resources: [#PublisherLease.resource], verbs: ["create"]},
		{apiGroups: [#PublisherLease.group], resources: [#PublisherLease.resource], resourceNames: [#PublisherLease.name], verbs: ["get", "update", "patch", "delete"]},
	]
	appRules: [
		for r in rules {
			if r.apiGroups != [""] {r}
			if r.apiGroups == [""] {{apiGroups: r.apiGroups, verbs: r.verbs, resources: [for x in r.resources if x != "secrets" {x}]}}
		},
		{apiGroups: [""], resources: ["secrets"], verbs: ["create"]},
		{apiGroups: [""], resources: ["secrets"], resourceNames: appSecretNames, verbs: ["get", "update", "patch", "delete"]},
	]
}

// The OIDC issuers a tenant's release may name (every `OIDC_*_ISSUER` and `*_INTERNAL` of its auth settings), each as the exact origin: the
// release registers its clients at the issuer from Studio's builder pod, which reaches the node's API and its pods, so a tenant's own
// choice of issuer would make the builder its proxy. Today the one sign-in broker Studio's games use (apps/studio games.cue `signIn`).
#TenantIssuers: ["https://id.bonkchess.com"]

// The node's registry, written once: every reader takes its address from here. `host` is as the node (containerd, buildkitd) names it, which the images' manifests carry;
// `port` is the node-side port the tunnel forwards to, the one in `host`; `podPort` is the port the registry's pod listens on, which a push by port-forward reaches: its own
// number, since the registry's manifest (the node's, not in this repository) sets it and nothing here ties it to `port`. `namespace` is where the registry runs. The schema's
// defaults (#Release's `build.registry`, #TenantAdmission's `registry`) and a tenant's pin read it, and tenant.nu reads it from this schema (`cue export -e '#NodeRegistry'`),
// never from the Node a release exported, to refuse any other registry.
#NodeRegistry: {
	port:      5000
	host:      "127.0.0.1:\(port)"
	podPort:   5000
	namespace: "pronto-registry"
}

// The database images a tenant's Cluster may run (PRONTO-740, Codex): mecha's database image, by digest, as the validated pronto runtimes' generated database stages name it
// (`FROM bonitao/mecha-database:<version>@sha256:...` plus COPYs of the app's SQL, which render.nu's database-base reads). A tenant builds its own database image from its
// own Dockerfile, so running that image in the operator-created instance pod would run tenant code there; the Cluster runs the engine's approved base instead, copied into
// the tenant's own registry path (`<registry>/<namespace>/<app>-database-base:<major>`), and the full tenant image stays with the schema and migration Jobs. `major` is the
// base's PG_MAJOR (`crane config` at the time it is added: 18 for mecha-database 0.36.1, 0.36.2, 0.37.0, 0.44.0, 0.78.0 and 0.83.0). One entry for each mecha database the validated runtimes generate: pronto 1.17 and 1.18
// name 0.36.1, pronto 1.19 names 0.36.2 and pronto 1.21 names 0.37.0 and pronto 1.28 names 0.44.0 and pronto 1.62 names 0.78.0 and pronto 1.66 names 0.83.0 (those of 1.29 to 1.54 are not listed: Studio's toolchain builds a tenant on 1.21.1), so a pin move that adds a runtime adds its mecha digest here in the same change, and keeps the previous runtime's (N and N-1).
#TenantDatabaseImages: [...{name: string, ref: "\(name)@\(digest)", digest: =~"^sha256:[0-9a-f]{64}$", major: =~"^[0-9]+$"}] & [
	{name: "bonitao/mecha-database:0.36.1", digest: "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", major: "18"},
	{name: "bonitao/mecha-database:0.36.2", digest: "sha256:85aa9cd6aa1124570b33e2138fd7f505ea0189592bb7de8f9dcb14c1e3101f58", major: "18"},
	{name: "bonitao/mecha-database:0.37.0", digest: "sha256:40a92d385259c82108de4c56d819b3846eedc6047f135e6d20add650468c42e5", major: "18"},
	{name: "bonitao/mecha-database:0.44.0", digest: "sha256:7c92f9ae1fbf77fd540c7dfe440e65f23e91df8be49db7fe8006f02dd765b9c6", major: "18"},
	{name: "bonitao/mecha-database:0.78.0", digest: "sha256:1decf240bd1b85eedda05e075d4bb98a31f9d92aed5c771be92527eebcfc4108", major: "18"},
	{name: "bonitao/mecha-database:0.83.0", digest: "sha256:2c4564274224644c5d9651e6fd0a4aa851e1767eebc01cdaacd1db4b9af9f752", major: "18"},
]

// The fields a tenant's Cluster may carry (PRONTO-740, Codex): what upstream renders and the engine patches, and nothing else, since a Cluster field is how tenant code or an
// image the tenant chose could reach the operator-created instance pod: imageCatalogRef, postgresql.extensions[].image (image-volume extensions), projectedVolumeTemplate,
// serviceAccountTemplate, plugins, env, envFrom, bootstrap.initdb's postInit*SQL*, import, recovery and externalClusters are all refused, and so is any key not listed.
#TenantClusterSpec: {
	// The first line is what upstream renders and the second what the engine's own #Tune patches in (multi-instance databases, enablePDB).
	keys: ["instances", "postgresql", "imageName", "postgresUID", "postgresGID", "enableSuperuserAccess", "managed", "bootstrap", "storage", "resources", "replicationSlots", "stopDelay", "smartShutdownTimeout", "switchoverDelay",
		"primaryUpdateStrategy", "primaryUpdateMethod", "enablePDB"]
	// The uid and gid of mecha's database image (upstream's own, whose postgres user is 999, not CloudNativePG's 26): the approved base is the one image a tenant's Cluster runs.
	uid: 999
	postgresql: ["parameters", "synchronous"]
	bootstrap: ["initdb"]
	initdb: ["database", "owner", "localeProvider", "icuLocale", "secret"]
}

// The Postgres parameters a tenant's Cluster may set (PRONTO-740, Codex): tuning only, each held to a bound. Every other one is refused, among them each `*_command`
// (archive, restore, recovery_end, ssl_passphrase), `*_library` and `*_preload_libraries`, `archive_*`, `restore_*`, `recovery_*`, and the file and directory settings
// (`data_directory`, `hba_file`, `ssl_*_file`, `unix_socket_directories`), which run a program or read a file in the instance pod. `kind` says how a value reads:
// `int` a plain integer, `mem` an integer with kB, MB, GB or TB, or a bare integer in the setting's own unit (Postgres reads shared_buffers, effective_cache_size and wal_buffers in 8 kB blocks, and max_wal_size, min_wal_size and max_slot_wal_keep_size in MB: `base` is that unit in kB), `ms` an integer with ms, s, min, h or d (ms when none),
// `real` a number, `enum` one of `values`. `min` and `max` are in kB for `mem` and in ms for `ms`: the most a tenant's single database gets.
#TenantParameters: {
	max_connections:                      {kind: "int", min: 1, max: 1000}
	shared_buffers:                       {kind: "mem", base: 8, min: 128, max: 4194304}
	work_mem:                             {kind: "mem", base: 1, min: 64, max: 1048576}
	maintenance_work_mem:                 {kind: "mem", base: 1, min: 1024, max: 2097152}
	effective_cache_size:                 {kind: "mem", base: 8, min: 8, max: 16777216}
	wal_buffers:                          {kind: "mem", base: 8, min: 32, max: 65536}
	max_wal_size:                         {kind: "mem", base: 1024, min: 32768, max: 8388608}
	min_wal_size:                         {kind: "mem", base: 1024, min: 32768, max: 2097152}
	max_slot_wal_keep_size:               {kind: "mem", base: 1024, min: 64, max: 1073741824}
	temp_file_limit:                      {kind: "mem", base: 1, min: 0, max: 16777216}
	checkpoint_completion_target:         {kind: "real", min: 0, max: 1}
	random_page_cost:                     {kind: "real", min: 0, max: 100}
	seq_page_cost:                        {kind: "real", min: 0, max: 100}
	default_statistics_target:            {kind: "int", min: 1, max: 10000}
	effective_io_concurrency:             {kind: "int", min: 0, max: 1000}
	max_worker_processes:                 {kind: "int", min: 1, max: 64}
	max_parallel_workers:                 {kind: "int", min: 0, max: 64}
	max_parallel_workers_per_gather:      {kind: "int", min: 0, max: 16}
	max_parallel_maintenance_workers:     {kind: "int", min: 0, max: 16}
	max_replication_slots:                {kind: "int", min: 0, max: 256}
	max_wal_senders:                      {kind: "int", min: 0, max: 256}
	max_logical_replication_workers:      {kind: "int", min: 0, max: 64}
	max_sync_workers_per_subscription:    {kind: "int", min: 0, max: 64}
	statement_timeout:                    {kind: "ms", min: 0, max: 86400000}
	lock_timeout:                         {kind: "ms", min: 0, max: 86400000}
	idle_in_transaction_session_timeout:  {kind: "ms", min: 0, max: 86400000}
	log_min_duration_statement:           {kind: "ms", min: -1, max: 86400000}
	wal_level:                            {kind: "enum", values: ["replica", "logical"]}
	// What upstream renders, which a tenant may not weaken: durability stays on.
	fsync:                                {kind: "enum", values: ["on"]}
	full_page_writes:                     {kind: "enum", values: ["on"]}
	synchronous_commit:                   {kind: "enum", values: ["on", "local", "remote_write", "remote_apply"]}
}

// Roles a tenant's database may never be made a member of, and never given as its own attributes (superuser, createrole): through them SQL reaches the instance pod
// (COPY ... TO PROGRAM, server-side file reads and writes) or the cluster's own roles. A managed role of a tenant's Cluster and a `database.logins` entry are held to it.
#TenantRefusedRoles: ["postgres", "streaming_replica", "pg_execute_server_program", "pg_read_server_files", "pg_write_server_files", "pg_create_subscription"]

// The prefixes of role names that are never a tenant's: Postgres reserves `pg_`, and CloudNativePG's own roles are `cnpg_*`. Refused as a managed role's name and as the database's owner.
#TenantRefusedRolePrefixes: ["pg_", "cnpg_"]

// The database names that are never a tenant's (besides a name that begins with a #TenantRefusedRolePrefixes entry): the superuser's and Postgres's templates.
#TenantRefusedDatabases: ["postgres", "template0", "template1"]

// The suffixes of the Secrets that hold a database's postgres superuser password (`<cluster>-superuser`, `<app>-db-postgres`): no tenant workload reads them, and no
// ExternalSecret of a tenant takes one as a template source (templateFrom), which would copy the password into a Secret a workload may read. tenant.nu's check-objects holds these suffixes
// and the exact names a Cluster gives (its superuserSecret, a legacy one too); the admission policy, which cannot read the namespace's Clusters, holds the suffixes alone.
#TenantGuardedSecretSuffixes: ["-superuser", #TenantExternalSecret.dbSecretSuffix]

// What a tenant's ExternalSecret may be (PRONTO-2146): a Password generator's value renamed into the release's own Secret, as upstream's `<app>-db-postgres` and the engine's
// database.logins write it, and nothing that reads a store. An ExternalSecret that names a store (`secretStoreRef`, `data[].remoteRef`, `dataFrom[].extract|find`, `sourceRef.storeRef`)
// is read by the operator's external-secrets controller with the store's own credentials, so a tenant that names a ClusterSecretStore (or a SecretStore of another namespace's
// credentials) would copy another tenant's or the operator's secrets into its own namespace. One list, read by the schema's violations, tenant.nu's check-objects and the
// `-engine-externalsecrets` admission policy: a spec holds only the keys of `spec`, no key of `noStore`, no entry in a list of `emptyLists`, and each dataFrom entry holds only the keys of `dataFrom`,
// its sourceRef those of `sourceRef`, its generatorRef those of `generatorRef`, of a kind in `generatorKinds` and (when it says) the `generatorAPIVersion`.
#TenantExternalSecret: {
	generatorAPIVersion: "generators.external-secrets.io/v1alpha1"
	generatorKinds: ["Password"]
	// The keys of `spec` follow the served ESO CRD (#Served.externalSecrets): its schema refuses an unknown key before the policy runs, and defaults some (refreshInterval). A bump of
	// the operator re-checks this list with `admission_test.nu --kind new` (tests/externalsecret/cases.cue names the cases the CRD refuses itself).
	spec: ["refreshInterval", "target", "data", "dataFrom"]
	noStore: ["secretStoreRef"]
	emptyLists: ["data"]
	dataFrom: ["sourceRef", "rewrite"]
	sourceRef: ["generatorRef"]
	generatorRef: ["apiVersion", "kind", "name"]
	// PRONTO-2147: the Secret an ExternalSecret writes is its own name (`target.name` absent or the object's name, as ESO defaults it), created as its Owner (never Merge into a Secret
	// that exists, nor Orphan or None), and never one of the superuser's: a target ending in a guarded suffix other than `dbSecretSuffix` is refused outright, and one ending in it is
	// upstream's `<app>-db-postgres` alone (tenant.nu: exactly `<release>-db-postgres`), whose template takes no templateFrom, holds only `dbSecretKeys` and a password that is one
	// reference to a generated key (`dbSecretPassword`, a regular expression), never a literal the tenant chose.
	creationPolicies: ["Owner"]
	dbSecretSuffix:   "-db-postgres"
	superuserSuffixes: [for x in #TenantGuardedSecretSuffixes if x != dbSecretSuffix {x}]
	dbSecretKeys:     ["username", "password"]
	dbSecretPassword: "^[{][{] *[.][A-Z_]+ *[}][}]$"
	// …and the generator it draws from is upstream's: a Password generator of a tenant sets only `passwordKeys` (no symbolCharacters, with which `symbols` yields a value the tenant
	// chose), is at least `passwordMinLength` long (ESO's default, 24, when absent) and has no symbols. Read by the schema, tenant.nu and the `-engine-passwords` policy.
	// Notes: the admission rules judge the name the request carries and cannot pin it to the release (tenant.nu does: exactly `<release>-db-postgres`); and `Owner` does not stop ESO
	// adopting a Secret that exists with no owner, so the guarded-name list, not the policy, is what keeps a tenant off the database's Secrets.
	passwordKeys: ["length", "digits", "symbols", "noUpper", "allowRepeat"]
	passwordMinLength: 24
	passwordMaxLength: 128
	// the template of an ExternalSecret's Secret is a token controller's to fill when it says so: no service account token type, no `kubernetes.io/service-account.` annotation
	// (tenant.nu's check-objects and the `-engine-externalsecrets` policy both refuse them)
	tokenType:             "kubernetes.io/service-account-token"
	tokenAnnotationPrefix: "kubernetes.io/service-account."
}

// The annotation prefixes no tenant Cluster carries: `cnpg.io/podPatch`, `cnpg.io/validation` and `cnpg.io/reconcilePodSpec` make the operator rewrite the instance pod (its image,
// the superuser's Secret it reads, its service account), which the engine fixes by never letting a tenant's Cluster say so. Read by tenant.nu's check-objects and by the
// cluster's admission policies (#TenantAdmission).
#TenantRefusedClusterAnnotationPrefixes: ["cnpg.io/"]

// The pod fields that give a tenant's pod the node's own namespaces.
#TenantRefusedHostFields: ["hostNetwork", "hostPID", "hostIPC"]

// What a tenant's containers (and init and ephemeral ones) never set in their securityContext or ports, and the settings of a pod or a container that are no tenant's. One list for each rule,
// read by tenant.nu's check-objects and by the cluster's admission policies (#TenantAdmission).
// The securityContext flags a container never sets to true.
#TenantRefusedContainerFlags: ["privileged"]
// The only procMount a container may set (an absent one is the default).
#TenantProcMount: "Default"
// The fields of a container's ports that take a port of the node.
#TenantRefusedPortFields: ["hostPort"]
// The securityContext profiles of a pod and of a container, and the type of each that a tenant never sets.
#TenantProfileFields: ["seccompProfile", "appArmorProfile"]
#TenantRefusedProfileType: "Unconfined"
// The pod annotation prefix that sets a container's AppArmor profile, and the value of it that is no profile (compared without case).
#TenantAppArmorNote: {prefix: "container.apparmor.security.beta.kubernetes.io/", unconfined: "unconfined"}
// An image of a tenant is pinned by its sha256 digest: it ends with this (a regular expression).
#TenantImageDigest: "@sha256:[0-9a-f]{64}$"

// The longest a stopping instance may wait, in seconds (stopDelay and smartShutdownTimeout): a tenant's pod stops in half an hour at most.
#TenantMaxStopSeconds: 1800
// PRONTO-2918: the switchoverDelay a multi-instance Cluster renders. CloudNativePG's default (3600 s) is how long a switchover waits for the old primary's fast shutdown;
// a database could wait that long on it. A tenant's cap is #TenantMaxSwitchoverSeconds, and the release guard (release.nu) refuses an image switchover over a live value past #SwitchoverDelayGuardSeconds.
// The cap on a tenant's switchoverDelay is CloudNativePG's own default, which the API server fills into every stored Cluster (#TenantClusterDefaults), so it cannot be lower.
#TenantMaxSwitchoverSeconds:  3600
#SwitchoverDelaySeconds:      120
#SwitchoverDelayGuardSeconds: 300

// The only keys of a tenant Cluster's `storage`: its size and class, never a pvcTemplate or a resize policy of its own. The one other key a stored Cluster carries is the
// CRD default `resizeInUseVolumes: true` (#TenantClusterDefaults.storage), allowed at that value only: do not narrow the rule back, an update of a stored Cluster would be refused.
#TenantStorageKeys: ["size", "storageClass"]

// The service accounts a tenant's pods never run as: the publisher's and the builder's own, and (#TenantAccountSuffix) the one the database operator makes for each
// Cluster. Read by the engine's own check (tenant.nu check-objects) and by the cluster's admission policies (#TenantAdmission below).
#TenantForbiddenAccounts: ["publisher", "studio-builder", "studio-rc-builder", "studio-provisioner"]
#TenantAccountSuffix:     "-db"

// The volume types a tenant's pod may mount: nothing of the node's (hostPath, and not an nfs, iscsi or csi volume that reaches another system), nothing that
// carries a token but the pod's own (projected, which the API server scopes to its service account).
// No persistentVolumeClaim: a tenant's release writes none (#PublisherKinds), so the claims in its namespace are the database operator's, and a workload that mounts an
// instance's claim reads and writes the live database files whatever the approved image and the SQL roles say (the volume is ReadWriteOnce on a node with one node).
#TenantVolumeTypes: ["configMap", "secret", "emptyDir", "projected", "downwardAPI"]

// Annotations and labels no tenant pod (or the template that makes it) carries: Dapr's sidecar is the platform's (its image, resources and ports), and the cnpg.io/ labels
// mark a database's own pods, which the operator selects and its policies admit by them.
#TenantRefusedAnnotationPrefixes: ["dapr.io/sidecar-"]
#TenantRefusedLabelPrefixes: ["cnpg.io/"]

// The Cluster fields the API server fills in from the CRD's own defaults (as CloudNativePG 1.30 serves them, read from live Clusters): a Cluster an admission policy sees
// carries them whether the author wrote them or not, so they are no more refused there than a field the engine renders. The engine's own check sees the rendered
// object, before the server's defaults, and holds it to #TenantClusterSpec alone.
#TenantClusterDefaults: {
	keys: ["affinity", "failoverDelay", "logLevel", "maxSyncReplicas", "minSyncReplicas", "monitoring", "probes", "startDelay", "switchoverDelay"]
	postgresql: ["syncReplicaElectionConstraint"]
	initdb: ["encoding", "localeCType", "localeCollate"]
	// `resizeInUseVolumes: true`: a stored Cluster carries it, so an update of the spec (PRONTO-2260's migration off the superuser) is judged with it.
	storage: ["resizeInUseVolumes"]
}

// Each kind a tenant's publisher writes, as the API group and resource an admission rule matches: the one table #PublisherKinds is read from.
#PublisherResources: {
	"v1/Service":                                                  {group: "", resource: "services"}
	"v1/ConfigMap":                                                {group: "", resource: "configmaps"}
	"v1/Secret":                                                   {group: "", resource: "secrets"}
	"v1/ServiceAccount":                                           {group: "", resource: "serviceaccounts"}
	"apps/v1/Deployment":                                          {group: "apps", resource: "deployments"}
	"batch/v1/Job":                                                {group: "batch", resource: "jobs"}
	"gateway.networking.k8s.io/v1/Gateway":                        {group: "gateway.networking.k8s.io", resource: "gateways"}
	"gateway.networking.k8s.io/v1/HTTPRoute":                      {group: "gateway.networking.k8s.io", resource: "httproutes"}
	"postgresql.cnpg.io/v1/Cluster":                               {group: "postgresql.cnpg.io", resource: "clusters"}
	"external-secrets.io/v1beta1/ExternalSecret":                  {group: "external-secrets.io", resource: "externalsecrets"}
	"generators.external-secrets.io/v1alpha1/Password":            {group: "generators.external-secrets.io", resource: "passwords"}
	"dapr.io/v1alpha1/Configuration":                              {group: "dapr.io", resource: "configurations"}
	"dapr.io/v1alpha1/Resiliency":                                 {group: "dapr.io", resource: "resiliencies"}
	"gateway.envoyproxy.io/v1alpha1/BackendTrafficPolicy":         {group: "gateway.envoyproxy.io", resource: "backendtrafficpolicies"}
}

// The cluster's admission policies for a tenant's namespaces (PRONTO-1941, step 2 of PRONTO-1929): what the engine's own check of the rendered objects
// (tenant.nu check-objects) refuses before a release writes anything, refused again by the API server for a publisher's token applied directly. Every rule reads the
// definitions above (#TenantClusterSpec, #TenantParameters, #TenantRefusedRoles, #TenantRefusedMetadata, #TenantVolumeTypes, #TenantDatabaseImages ...), so
// the two cannot drift apart. What differs is the app's: `label` marks a tenant's namespaces (the policies match no other), and who is not judged, where the
// registry is and what the bindings do are parameters. `objects` are the ValidatingAdmissionPolicies and their bindings, to apply with the node
// (`cue export ./node/schema -e '(#TenantAdmission & {label: ...}).objects'`).
//
// Not judged: `controllers`, the kube-system controllers that make pods (a ReplicaSet's, a StatefulSet's, a Job's) and ReplicaSets (a Deployment's) from a template the
// policy already judged, and Dapr's injected sidecar with them; and `operators`, the database operator's account, which makes a database's pods, Jobs, Services and Secrets,
// only because its Cluster is judged (studio-tenant-clusters: a request that changes nothing of a Cluster's spec is not judged again, so an operator's own metadata
// write on an older Cluster is never refused).
#TenantAdmission: {
	label:    string & !=""
	name:     *"tenant" | (string & !="")
	registry: *#NodeRegistry.host | string
	controllers: [...string] | *[
		"system:serviceaccount:kube-system:replicaset-controller",
		"system:serviceaccount:kube-system:statefulset-controller",
		"system:serviceaccount:kube-system:job-controller",
		"system:serviceaccount:kube-system:deployment-controller",
	]
	operators: [...string] | *[]
	// The external-secrets controller's account (PRONTO-2147): it writes the Secrets of a tenant's ExternalSecrets, `<release>-db-postgres` among them, so the `-engine-secrets` rule on
	// a guarded name leaves its requests out. Only a request made as this account is skipped; a tenant's own write of such a Secret is judged.
	externalSecretsAccount: *"system:serviceaccount:external-secrets:external-secrets" | string
	// Warn and Audit while a namespace's violations are read, then Deny with Audit: only Deny refuses a request, and `failurePolicy` Fail makes an expression that errors
	// the binding's too.
	actions:       [...("Warn" | "Audit" | "Deny")] & [_, ...] | *["Warn", "Audit"]
	failurePolicy: *"Fail" | "Ignore"

	_prefix: name
	_fp:     failurePolicy
	_selector: matchExpressions: [{key: label, operator: "Exists"}]
	_ops: ["CREATE", "UPDATE"]
	_isController: "request.userInfo.username in [\(strings.Join([for u in controllers {"'\(u)'"}], ", "))]"
	_isOperator:   "request.userInfo.username in [\(strings.Join([for u in operators {"'\(u)'"}], ", "))]"
	_notJudged: [{name: "not-a-controller", expression: "!(\(_isController))"}, {name: "not-the-operator", expression: "!(\(_isOperator))"}]
	_quoted: {
		accounts:    strings.Join([for a in #TenantForbiddenAccounts {"'\(a)'"}], ", ")
		parameters:  strings.Join([for p, _ in #TenantParameters {"'\(p)'"}], ", ")
		roles:       strings.Join([for r in #TenantRefusedRoles {"'\(r)'"}], ", ")
		databases:   strings.Join([for d in #TenantRefusedDatabases {"'\(d)'"}], ", ")
		storage:     strings.Join([for k in list.Concat([#TenantStorageKeys, #TenantClusterDefaults.storage]) {"'\(k)'"}], ", ")
		clusterKeys: strings.Join([for k in list.Concat([#TenantClusterSpec.keys, #TenantClusterDefaults.keys]) {"'\(k)'"}], ", ")
		pgKeys:      strings.Join([for k in list.Concat([#TenantClusterSpec.postgresql, #TenantClusterDefaults.postgresql]) {"'\(k)'"}], ", ")
		bootKeys:    strings.Join([for k in #TenantClusterSpec.bootstrap {"'\(k)'"}], ", ")
		initdbKeys:  strings.Join([for k in list.Concat([#TenantClusterSpec.initdb, #TenantClusterDefaults.initdb]) {"'\(k)'"}], ", ")
		images:      strings.Join([for a in #TenantDatabaseImages {"'\(registry)/' + request.namespace + '/' + variables.base + '-database-base:\(a.major)@\(a.digest)'"}], ", ")
	}
	_prefixed: {
		annotations: strings.Join([for p in #TenantRefusedAnnotationPrefixes {"k.startsWith('\(p)')"}], " || ")
		labels:      strings.Join([for p in #TenantRefusedLabelPrefixes {"k.startsWith('\(p)')"}], " || ")
	}
	// A role name `n` (a CEL expression) is reserved: one of #TenantRefusedRoles, or begins with one of #TenantRefusedRolePrefixes.
	_reserved: {
		#n: string
		out: "(\(#n) in [\(_quoted.roles)] || \(strings.Join([for p in #TenantRefusedRolePrefixes {"\(#n).startsWith('\(p)')"}], " || ")))"
	}
	// A Secret name `n` (a CEL expression) is one that holds a database's superuser password, by suffix (#TenantGuardedSecretSuffixes): the policy cannot read the namespace's
	// Clusters, so a legacy Cluster's own superuserSecret under another name is the engine's check alone.
	_guarded: {
		#n: string
		out: "(\(strings.Join([for x in #TenantGuardedSecretSuffixes {"\(#n).endsWith('\(x)')"}], " || ")))"
	}
	// No container (init and ephemeral too) reads a guarded Secret by env or envFrom, and no volume mounts one (secret or projected).
	_containerSecrets: {
		#l: string
		out: "\(#l).all(c, (!has(c.env) || c.env.all(e, !has(e.valueFrom) || !has(e.valueFrom.secretKeyRef) || !\((_guarded & {#n: "e.valueFrom.secretKeyRef.name"}).out))) && (!has(c.envFrom) || c.envFrom.all(e, !has(e.secretRef) || !\((_guarded & {#n: "e.secretRef.name"}).out))))"
	}
	_volumes: strings.Join([for t in #TenantVolumeTypes {"has(v.\(t))"}], " || ")
	// A CEL condition `#p` (on a container `c`) held by every container, init and ephemeral ones too. An absent list or securityContext is no error: a field a container does not set is not one it sets.
	_eachContainer: {
		#p: string
		out: "variables.spec.containers.all(c, \(#p)) && (!has(variables.spec.initContainers) || variables.spec.initContainers.all(c, \(#p))) && (!has(variables.spec.ephemeralContainers) || variables.spec.ephemeralContainers.all(c, \(#p)))"
	}
	// `c.securityContext.<f>` is absent, or `ok` says it is allowed (`#v` stands for the field).
	_ctxField: {
		#f:  string
		#ok: string
		out: "(!has(c.securityContext) || !has(c.securityContext.\(#f)) || \(strings.Replace(#ok, "#v", "c.securityContext.\(#f)", -1)))"
	}

	// Whether a Postgres setting `v` (a string) holds to the bound of its #TenantParameters rule, said in CEL as `parameter-value` reads it (tenant.nu): an integer, a number, a
	// size in kB (kB, MB, GB, TB), a time in ms (ms, s, min, h, d), or one of a few words.
	_bound: {
		for p, r in #TenantParameters {
			let raw = "variables.params['\(p)']"
			let v = "\(raw).replace(' ', '')"
			let base = [if r.base != _|_ {r.base}, 1][0]
			let mem = "(\(v).endsWith('TB') ? int(\(v).substring(0, size(\(v)) - 2)) * 1073741824 : \(v).endsWith('GB') ? int(\(v).substring(0, size(\(v)) - 2)) * 1048576 : \(v).endsWith('MB') ? int(\(v).substring(0, size(\(v)) - 2)) * 1024 : \(v).endsWith('kB') ? int(\(v).substring(0, size(\(v)) - 2)) : int(\(v)) * \(base))"
			let ms = "(\(v).endsWith('ms') ? int(\(v).substring(0, size(\(v)) - 2)) : \(v).endsWith('min') ? int(\(v).substring(0, size(\(v)) - 3)) * 60000 : \(v).endsWith('s') ? int(\(v).substring(0, size(\(v)) - 1)) * 1000 : \(v).endsWith('h') ? int(\(v).substring(0, size(\(v)) - 1)) * 3600000 : \(v).endsWith('d') ? int(\(v).substring(0, size(\(v)) - 1)) * 86400000 : int(\(v)))"
			(p): [
				if r.kind == "int" {"\(raw).matches('^ *-?[0-9]+ *$') && int(\(v)) >= \(r.min) && int(\(v)) <= \(r.max)"},
				if r.kind == "real" {"\(raw).matches('^ *-?[0-9]+([.][0-9]+)? *$') && double(\(v)) >= \(r.min) && double(\(v)) <= \(r.max)"},
				if r.kind == "mem" {"\(raw).matches('^ *[0-9]+ *(kB|MB|GB|TB)? *$') && \(mem) >= \(r.min) && \(mem) <= \(r.max)"},
				if r.kind == "ms" {"\(raw).matches('^ *-?[0-9]+ *(ms|s|min|h|d)? *$') && \(ms) >= \(r.min) && \(ms) <= \(r.max)"},
				if r.kind == "enum" {"\(raw) in [\(strings.Join([for x in r.values {"'\(x)'"}], ", "))]"},
			][0]
		}
	}

	// The pod rules, for a pod (`spec` is its own) and for what makes pods from a template (`spec` is the template's): two policies, so CEL type-checks each kind.
	_pod: {
		#name: string
		#spec: string
		#meta: string
		#metas: [...string]
		#rules: [...string]
		#resources: [...{apiGroups: [...string], apiVersions: ["*"], operations: _ops, resources: [...string]}]
		policy: {
			metadata: name: "\(_prefix)-engine-\(#name)"
			spec: {
				failurePolicy: _fp
				matchConstraints: {namespaceSelector: _selector, resourceRules: #resources}
				matchConditions: _notJudged
				variables: [
					{name: "spec", expression: #spec},
					{name: "images", expression: "variables.spec.containers.map(c, c.image) + (has(variables.spec.initContainers) ? variables.spec.initContainers.map(c, c.image) : []) + (has(variables.spec.ephemeralContainers) ? variables.spec.ephemeralContainers.map(c, c.image) : [])"},
					{name: "accounts", expression: "(has(variables.spec.serviceAccountName) ? [variables.spec.serviceAccountName] : []) + (has(variables.spec.serviceAccount) ? [variables.spec.serviceAccount] : [])"},
					{name: "sidecarNotes", expression: "has(\(#meta).annotations) ? \(#meta).annotations.filter(k, \(_prefixed.annotations)) : []"},
					{name: "containerCaps", expression: "variables.spec.containers.map(c, has(c.securityContext) && has(c.securityContext.capabilities) && has(c.securityContext.capabilities.add) ? c.securityContext.capabilities.add : []) + (has(variables.spec.initContainers) ? variables.spec.initContainers.map(c, has(c.securityContext) && has(c.securityContext.capabilities) && has(c.securityContext.capabilities.add) ? c.securityContext.capabilities.add : []) : []) + (has(variables.spec.ephemeralContainers) ? variables.spec.ephemeralContainers.map(c, has(c.securityContext) && has(c.securityContext.capabilities) && has(c.securityContext.capabilities.add) ? c.securityContext.capabilities.add : []) : [])"},
					{name: "refusedLabels", expression: "has(\(#meta).labels) ? \(#meta).labels.filter(k, \(_prefixed.labels)) : []"},
				]
				validations: [
					{expression: "variables.images.all(i, i.startsWith('\(registry)/' + request.namespace + '/'))", message: "a tenant's containers run images from its own namespace's path in the node's registry alone"},
					{expression: "variables.images.all(i, i.matches('\(#TenantImageDigest)'))", message: "a tenant's containers run images pinned by their sha256 digest"},
					{expression: "variables.accounts.all(a, !(a in [\(_quoted.accounts)]) && !a.endsWith('\(#TenantAccountSuffix)'))", message: "a tenant's pods never run as the publisher's, the builder's or the provisioner's account, nor as a database's own (<cluster>\(#TenantAccountSuffix))"},
					{expression: "!has(variables.spec.runtimeClassName) && !has(variables.spec.priorityClassName) && (!has(variables.spec.hostUsers) || variables.spec.hostUsers)", message: "a tenant's pods set no runtime class, no priority class and no user namespace"},
					{expression: "size(variables.sidecarNotes) == 0", message: "a tenant's pods leave Dapr's sidecar (its image, resources and ports) to the platform"},
					{expression: "size(variables.refusedLabels) == 0", message: "a tenant's pods carry no cnpg.io/ label, which marks a database's own"},
					{expression: "!has(variables.spec.volumes) || variables.spec.volumes.all(v, \(_volumes))", message: "a tenant's pods mount only \(strings.Join(#TenantVolumeTypes, ", ")) volumes"},
					{expression: "variables.spec.containers.all(c, has(c.securityContext) && has(c.securityContext.allowPrivilegeEscalation) && c.securityContext.allowPrivilegeEscalation == false) && (!has(variables.spec.initContainers) || variables.spec.initContainers.all(c, has(c.securityContext) && has(c.securityContext.allowPrivilegeEscalation) && c.securityContext.allowPrivilegeEscalation == false)) && (!has(variables.spec.ephemeralContainers) || variables.spec.ephemeralContainers.all(c, has(c.securityContext) && has(c.securityContext.allowPrivilegeEscalation) && c.securityContext.allowPrivilegeEscalation == false))", message: "a tenant's containers say allowPrivilegeEscalation: false"},
					{expression: "\((_containerSecrets & {#l: "variables.spec.containers"}).out) && (!has(variables.spec.initContainers) || \((_containerSecrets & {#l: "variables.spec.initContainers"}).out)) && (!has(variables.spec.ephemeralContainers) || \((_containerSecrets & {#l: "variables.spec.ephemeralContainers"}).out)) && (!has(variables.spec.volumes) || variables.spec.volumes.all(v, (!has(v.secret) || !\((_guarded & {#n: "v.secret.secretName"}).out)) && (!has(v.projected) || !has(v.projected.sources) || v.projected.sources.all(s, !has(s.secret) || !\((_guarded & {#n: "s.secret.name"}).out)))))", message: "a tenant's pods read no Secret that holds a database's superuser password, by env, envFrom or volume (#TenantGuardedSecretSuffixes)"},
					{expression: "variables.containerCaps.all(a, size(a) == 0)", message: "a tenant's containers add no capabilities"},
					{expression: strings.Join([for f in #TenantRefusedHostFields {"(!has(variables.spec.\(f)) || !variables.spec.\(f))"}], " && "), message: "a tenant's pods use none of the node's namespaces (\(strings.Join(#TenantRefusedHostFields, ", ")))"},
					{expression: (_eachContainer & {#p: strings.Join([for f in #TenantRefusedContainerFlags {(_ctxField & {#f: f, #ok: "!#v"}).out}], " && ")}).out, message: "a tenant's containers set no securityContext flag of \(strings.Join(#TenantRefusedContainerFlags, ", ")) to true"},
					{expression: (_eachContainer & {#p: (_ctxField & {#f: "procMount", #ok: "#v == '\(#TenantProcMount)'"}).out}).out, message: "a tenant's containers set no procMount but \(#TenantProcMount)"},
					{expression: (_eachContainer & {#p: "(!has(c.ports) || c.ports.all(p, \(strings.Join([for f in #TenantRefusedPortFields {"!has(p.\(f))"}], " && "))))"}).out, message: "a tenant's containers publish no port on the node (\(strings.Join(#TenantRefusedPortFields, ", ")))"},
					for f in #TenantProfileFields {
						{expression: "(!has(variables.spec.securityContext) || !has(variables.spec.securityContext.\(f)) || variables.spec.securityContext.\(f).type != '\(#TenantRefusedProfileType)') && \((_eachContainer & {#p: (_ctxField & {#f: f, #ok: "#v.type != '\(#TenantRefusedProfileType)'"}).out}).out)", message: "a tenant's pods and containers set no \(#TenantRefusedProfileType) \(f)"}
					},
					{expression: "(!has(\(#meta).annotations) || \(#meta).annotations.all(k, !k.startsWith('\(#TenantAppArmorNote.prefix)') || \(#meta).annotations[k].lowerAscii() != '\(#TenantAppArmorNote.unconfined)'))", message: "a tenant's pods set no \(#TenantAppArmorNote.unconfined) AppArmor annotation (\(#TenantAppArmorNote.prefix)<container>)"},
					{expression: strings.Join([for m in #metas {"(\(strings.Join([for f in #TenantRefusedMetadata {"!has(\(m).\(f))"}], " && ")))"}], " && "), message: "a tenant's pods leave \(strings.Join(#TenantRefusedMetadata, " and ")) to the engine"},
				]
			}
		}
	}
	
	_policies: [
		(_pod & {
			#name: "pods", #spec: "object.spec", #meta: "object.metadata", #metas: ["object.metadata"]
			#resources: [{apiGroups: [""], apiVersions: ["*"], operations: _ops, resources: ["pods", "pods/ephemeralcontainers"]}]
		}).policy,
		(_pod & {
			#name: "templates", #spec: "object.spec.template.spec", #meta: "object.spec.template.metadata", #metas: ["object.metadata", "object.spec.template.metadata"]
			#resources: [
				{apiGroups: ["apps"], apiVersions: ["*"], operations: _ops, resources: ["deployments", "replicasets", "statefulsets"]},
				{apiGroups: ["batch"], apiVersions: ["*"], operations: _ops, resources: ["jobs"]},
			]
		}).policy,
		// What an object of any kind a publisher writes leaves to the engine: the metadata that hands its life to another (an ownerReference to the provisioner's publisher account,
		// which Kubernetes garbage-collects when the owner is not found; a finalizer that holds it undeletable).
		{
			metadata: name: "\(_prefix)-engine-objects"
			spec: {
				failurePolicy: _fp
				matchConstraints: {
					namespaceSelector: _selector
					resourceRules: [for _, r in #PublisherResources {apiGroups: [r.group], apiVersions: ["*"], operations: _ops, resources: [r.resource]}]
				}
				matchConditions: _notJudged
				validations: [{
					expression: strings.Join([for f in #TenantRefusedMetadata {"!has(object.metadata.\(f))"}], " && ")
					message:    "a tenant's objects leave \(strings.Join(#TenantRefusedMetadata, " and ")) to the engine"
				}]
			}
		},
		{
			metadata: name: "\(_prefix)-engine-services"
			spec: {
				failurePolicy: _fp
				matchConstraints: {namespaceSelector: _selector, resourceRules: [{apiGroups: [""], apiVersions: ["*"], operations: _ops, resources: ["services"]}]}
				matchConditions: _notJudged
				validations: [
					{expression: "!has(object.spec.type) || object.spec.type == 'ClusterIP'", message: "a tenant's Service is a ClusterIP: a NodePort, LoadBalancer or ExternalName one reaches past its namespace"},
					{expression: "!has(object.spec.externalIPs) || size(object.spec.externalIPs) == 0", message: "a tenant's Service names no externalIPs (CVE-2020-8554)"},
				]
			}
		},
		// A StatefulSet declares persistent storage apart from its pod template (spec.volumeClaimTemplates), which its controller adds as claim volumes to the pods it makes (exempt): a tenant's
		// release writes no claim, so no StatefulSet of a tenant has one.
		{
			metadata: name: "\(_prefix)-engine-statefulsets"
			spec: {
				failurePolicy: _fp
				matchConstraints: {namespaceSelector: _selector, resourceRules: [{apiGroups: ["apps"], apiVersions: ["*"], operations: _ops, resources: ["statefulsets"]}]}
				matchConditions: _notJudged
				validations: [{
					expression: "!has(object.spec.volumeClaimTemplates) || size(object.spec.volumeClaimTemplates) == 0"
					message:    "a tenant's StatefulSet has no volumeClaimTemplates: the claims of its namespace are the database operator's"
				}]
			}
		},
		// An ExternalSecret reads another Secret of its namespace as a template source (target.template.templateFrom[].secret) and writes the result to a target Secret: a source that
		// holds a database's superuser password would copy it into a Secret a workload may read.
		{
			metadata: name: "\(_prefix)-engine-externalsecrets"
			spec: {
				failurePolicy: _fp
				matchConstraints: {namespaceSelector: _selector, resourceRules: [{apiGroups: ["external-secrets.io"], apiVersions: ["*"], operations: _ops, resources: ["externalsecrets"]}]}
				matchConditions: _notJudged
				validations: [{
					expression: "!has(object.spec.target) || !has(object.spec.target.template) || !has(object.spec.target.template.templateFrom) || object.spec.target.template.templateFrom.all(t, !has(t.secret) || !(\(strings.Join([for x in #TenantGuardedSecretSuffixes {"t.secret.name.endsWith('\(x)')"}], " || "))))"
					message:    "a tenant's ExternalSecret takes no database superuser Secret as a template source (#TenantGuardedSecretSuffixes)"
				}, {
					// PRONTO-2146: no store of any kind, and a Password generator's value alone (#TenantExternalSecret)
					expression: strings.Join([for k in #TenantExternalSecret.noStore {"!has(object.spec.\(k))"}], " && ")
					message:    "a tenant's ExternalSecret names no store: no spec.secretStoreRef (#TenantExternalSecret)"
				}, {
					expression: strings.Join([for k in #TenantExternalSecret.emptyLists {"(!has(object.spec.\(k)) || size(object.spec.\(k)) == 0)"}], " && ")
					message:    "a tenant's ExternalSecret has no spec.data: a lookup in a store is the operator's (#TenantExternalSecret)"
				}, {
					expression: "dyn(object.spec).all(k, k in [\(strings.Join([for k in #TenantExternalSecret.spec {"'\(k)'"}], ", "))])"
					message:    "a tenant's ExternalSecret sets only the spec keys of #TenantExternalSecret.spec: a key it does not list reads or writes what the operator's store would"
				}, {
					expression: "!has(object.spec.dataFrom) || object.spec.dataFrom.all(d, dyn(d).all(k, k in [\(strings.Join([for k in #TenantExternalSecret.dataFrom {"'\(k)'"}], ", "))]) && has(d.sourceRef) && dyn(d.sourceRef).all(k, k in [\(strings.Join([for k in #TenantExternalSecret.sourceRef {"'\(k)'"}], ", "))]) && has(d.sourceRef.generatorRef) && dyn(d.sourceRef.generatorRef).all(k, k in [\(strings.Join([for k in #TenantExternalSecret.generatorRef {"'\(k)'"}], ", "))]) && d.sourceRef.generatorRef.kind in [\(strings.Join([for k in #TenantExternalSecret.generatorKinds {"'\(k)'"}], ", "))] && (!has(d.sourceRef.generatorRef.apiVersion) || d.sourceRef.generatorRef.apiVersion == '\(#TenantExternalSecret.generatorAPIVersion)'))"
					message:    "a tenant's ExternalSecret has spec.dataFrom entries that draw from a generator alone (#TenantExternalSecret): no extract, find or storeRef"
				}, {
					// PRONTO-2147: the Secret it writes. The superuserSecret of a legacy Cluster is a name only tenant.nu (which reads the namespace's Clusters) can hold.
					expression: "!has(object.spec.target) || ((!has(object.spec.target.name) || object.spec.target.name == object.metadata.name) && (!has(object.spec.target.creationPolicy) || object.spec.target.creationPolicy in [\(strings.Join([for k in #TenantExternalSecret.creationPolicies {"'\(k)'"}], ", "))]))"
					message:    "a tenant's ExternalSecret writes the Secret of its own name, as its Owner (#TenantExternalSecret): no spec.target.name of another name, no creationPolicy Merge, Orphan or None"
				}, {
					expression: "!(\(strings.Join([for x in #TenantExternalSecret.superuserSuffixes {"object.metadata.name.endsWith('\(x)')"}], " || ")))"
					message:    "a tenant's ExternalSecret writes no Secret that holds a database's superuser password (#TenantGuardedSecretSuffixes)"
				}, {
					expression: "!object.metadata.name.endsWith('\(#TenantExternalSecret.dbSecretSuffix)') || !has(object.spec.target) || !has(object.spec.target.template) || (!has(object.spec.target.template.templateFrom) && (!has(object.spec.target.template.data) || dyn(object.spec.target.template.data).all(k, k in [\(strings.Join([for k in #TenantExternalSecret.dbSecretKeys {"'\(k)'"}], ", "))] && (k != 'password' || object.spec.target.template.data[k].matches('\(#TenantExternalSecret.dbSecretPassword)')))))"
					message:    "a tenant's ExternalSecret writes a database Secret (\(#TenantExternalSecret.dbSecretSuffix)) of username and a generated password alone, no templateFrom (#TenantExternalSecret)"
				}, {
					// the Secret the controller writes is no token controller's (tenant.nu holds the same; the Secrets policy leaves the controller's own requests out of its guarded-name rule only)
					expression: "!has(object.spec.target) || !has(object.spec.target.template) || ((!has(object.spec.target.template.type) || object.spec.target.template.type != '\(#TenantExternalSecret.tokenType)') && (!has(object.spec.target.template.metadata) || !has(object.spec.target.template.metadata.annotations) || size(dyn(object.spec.target.template.metadata.annotations).filter(k, k.startsWith('\(#TenantExternalSecret.tokenAnnotationPrefix)'))) == 0))"
					message:    "a tenant's ExternalSecret targets no service account token Secret and names no service account in a kubernetes.io/service-account.* annotation of its template: the token controller would fill it"
				}]
			}
		},
		// PRONTO-2147: a tenant's Password generator is upstream's (#TenantExternalSecret): the `-db-postgres` password an ExternalSecret draws from one is generated only while the
		// generator cannot be made to yield a value the tenant chose (`symbols` with a one-character `symbolCharacters`, a short `length`).
		{
			metadata: name: "\(_prefix)-engine-passwords"
			spec: {
				failurePolicy: _fp
				matchConstraints: {namespaceSelector: _selector, resourceRules: [{apiGroups: ["generators.external-secrets.io"], apiVersions: ["*"], operations: _ops, resources: ["passwords"]}]}
				matchConditions: _notJudged
				validations: [{
					expression: "!has(object.spec) || dyn(object.spec).all(k, k in [\(strings.Join([for k in #TenantExternalSecret.passwordKeys {"'\(k)'"}], ", "))])"
					message:    "a tenant's Password generator sets only the spec keys of #TenantExternalSecret.passwordKeys: no symbolCharacters"
				}, {
					expression: "!has(object.spec) || !has(object.spec.length) || (object.spec.length >= \(#TenantExternalSecret.passwordMinLength) && object.spec.length <= \(#TenantExternalSecret.passwordMaxLength))"
					message:    "a tenant's Password generator is at least \(#TenantExternalSecret.passwordMinLength) and at most \(#TenantExternalSecret.passwordMaxLength) long (#TenantExternalSecret.passwordMinLength)"
				}, {
					expression: "!has(object.spec) || !has(object.spec.symbols) || object.spec.symbols == 0"
					message:    "a tenant's Password generator has no symbols (#TenantExternalSecret)"
				}]
			}
		},
		{
			metadata: name: "\(_prefix)-engine-secrets"
			spec: {
				failurePolicy: _fp
				matchConstraints: {namespaceSelector: _selector, resourceRules: [{apiGroups: [""], apiVersions: ["*"], operations: _ops, resources: ["secrets"]}]}
				matchConditions: _notJudged
				validations: [
					// the external-secrets controller alone may write a guarded name (`<release>-db-postgres`): only this rule leaves it out, every other rule below judges its requests
					{expression: "request.userInfo.username == '\(externalSecretsAccount)' || !(\(strings.Join([for x in #TenantGuardedSecretSuffixes {"object.metadata.name.endsWith('\(x)')"}], " || ")))", message: "a tenant's Secret is named no Secret that holds a database's superuser password (#TenantGuardedSecretSuffixes)"},
					{expression: "!has(object.type) || object.type != 'kubernetes.io/service-account-token'", message: "a tenant writes no service account token"},
					{expression: "!has(object.metadata.annotations) || size(object.metadata.annotations.filter(k, k.startsWith('kubernetes.io/service-account.'))) == 0", message: "a tenant's Secret names no service account in a kubernetes.io/service-account.* annotation: the token controller would fill it"},
				]
			}
		},
		// A tenant's Cluster, held to the allowlist the engine holds it to: the whole of what runs in the operator-made instance pod is the engine's, and the cnpg-manager that makes the pod
		// is exempt elsewhere only because of this. The operator's own writes to a Cluster are not judged, nor is a request that changes neither `spec` nor an annotation.
		{
			metadata: name: "\(_prefix)-engine-clusters"
			spec: {
				failurePolicy: _fp
				matchConstraints: {namespaceSelector: _selector, resourceRules: [{apiGroups: ["postgresql.cnpg.io"], apiVersions: ["*"], operations: _ops, resources: ["clusters"]}]}
				matchConditions: [{name: "not-a-controller", expression: "!(\(_isController))"}, {name: "not-the-operator", expression: "!(\(_isOperator))"}, {name: "spec-or-annotations-change", expression: "request.operation == 'CREATE' || object.spec != oldObject.spec || dyn(has(object.metadata.annotations) ? object.metadata.annotations : {}) != dyn(has(oldObject.metadata.annotations) ? oldObject.metadata.annotations : {})"}]
				variables: [
					{name: "spec", expression: "dyn(object.spec)"},
					{name: "base", expression: "object.metadata.name.endsWith('\(#TenantAccountSuffix)') ? object.metadata.name.substring(0, size(object.metadata.name) - \(len(#TenantAccountSuffix))) : ''"},
					{name: "params", expression: "has(variables.spec.postgresql) && has(variables.spec.postgresql.parameters) ? variables.spec.postgresql.parameters : {}"},
					{name: "database", expression: "has(variables.spec.bootstrap) && has(variables.spec.bootstrap.initdb) && has(variables.spec.bootstrap.initdb.database) ? variables.spec.bootstrap.initdb.database : 'app'"},
					{name: "owner", expression: "has(variables.spec.bootstrap) && has(variables.spec.bootstrap.initdb) && has(variables.spec.bootstrap.initdb.owner) && variables.spec.bootstrap.initdb.owner != '' ? variables.spec.bootstrap.initdb.owner : variables.database"},
					{name: "roles", expression: "has(variables.spec.managed) && has(variables.spec.managed.roles) ? variables.spec.managed.roles : []"},
				]
				validations: list.Concat([[
					{expression: "object.metadata.name.endsWith('\(#TenantAccountSuffix)')", message: "a tenant's Cluster is named <app>\(#TenantAccountSuffix): its database is the release's own"},
					{expression: "!has(object.metadata.annotations) || size(dyn(object.metadata.annotations).filter(k, \(strings.Join([for p in #TenantRefusedClusterAnnotationPrefixes {"k.startsWith('\(p)')"}], " || ")))) == 0", message: "a tenant's Cluster carries no cnpg.io/ annotation: podPatch, validation and reconcilePodSpec make the operator rewrite the instance pod (#TenantRefusedClusterAnnotationPrefixes)"},
					{expression: "has(variables.spec.imageName) && variables.spec.imageName in [\(_quoted.images)]", message: "a tenant's Cluster runs the engine's approved database base, from its own namespace's path in the node's registry, pinned by its digest"},
					{expression: "variables.spec.all(k, k in [\(_quoted.clusterKeys)])", message: "a tenant's Cluster sets only the fields the engine renders (#TenantClusterSpec): its image and what runs in its pod are the engine's"},
					{expression: "!has(variables.spec.inheritedMetadata) && !has(variables.spec.priorityClassName)", message: "a tenant's Cluster sets no inheritedMetadata and no priorityClassName"},
					{expression: "!has(variables.spec.postgresql) || variables.spec.postgresql.all(k, k in [\(_quoted.pgKeys)])", message: "a tenant's Cluster sets only postgresql.parameters and postgresql.synchronous"},
					{expression: "!has(variables.spec.bootstrap) || variables.spec.bootstrap.all(k, k in [\(_quoted.bootKeys)])", message: "a tenant's Cluster bootstraps with initdb alone"},
					{expression: "!has(variables.spec.bootstrap) || !has(variables.spec.bootstrap.initdb) || variables.spec.bootstrap.initdb.all(k, k in [\(_quoted.initdbKeys)])", message: "a tenant's Cluster's initdb sets no SQL of its own"},
					{expression: "has(variables.spec.enableSuperuserAccess) && variables.spec.enableSuperuserAccess == false", message: "a tenant's Cluster sets enableSuperuserAccess: false: its database has no superuser access"},
					{expression: "!has(variables.spec.superuserSecret)", message: "a tenant's Cluster sets no superuserSecret"},
					{expression: "(!has(variables.spec.postgresUID) || variables.spec.postgresUID == \(#TenantClusterSpec.uid)) && (!has(variables.spec.postgresGID) || variables.spec.postgresGID == \(#TenantClusterSpec.uid))", message: "a tenant's Cluster runs the database as the approved base's uid and gid (\(#TenantClusterSpec.uid))"},
					{expression: "variables.roles.all(r, !(has(r.superuser) && r.superuser == true) && !(has(r.createrole) && r.createrole == true) && (!has(r.inRoles) || r.inRoles.all(x, !\((_reserved & {#n: "x"}).out))))", message: "a tenant's managed roles are no superuser, create no roles and are members of no reserved role (#TenantRefusedRoles, #TenantRefusedRolePrefixes)"},
					{expression: "variables.roles.all(r, !\((_reserved & {#n: "r.name"}).out))", message: "a tenant's managed role is named no reserved role (#TenantRefusedRoles, #TenantRefusedRolePrefixes)"},
					{expression: "!\((_reserved & {#n: "variables.owner"}).out)", message: "a tenant's database owner (the database's name when none is named) is no reserved role: CloudNativePG sets its password from the bootstrap secret"},
					{expression: "!(variables.database in [\(_quoted.databases)]) && !\((_reserved & {#n: "variables.database"}).out)", message: "a tenant's database is named no reserved database or role (#TenantRefusedDatabases)"},
					{expression: "!has(variables.spec.storage) || variables.spec.storage.all(k, k in [\(_quoted.storage)])", message: "a tenant's Cluster sets only the size and class of its storage (#TenantStorageKeys), besides the CRD default resizeInUseVolumes (#TenantClusterDefaults)"},
					{expression: "!has(variables.spec.storage) || !has(variables.spec.storage.resizeInUseVolumes) || variables.spec.storage.resizeInUseVolumes == true", message: "a tenant's Cluster leaves storage.resizeInUseVolumes at the CRD default, true"},
					{expression: "(!has(variables.spec.stopDelay) || (variables.spec.stopDelay >= 0 && variables.spec.stopDelay <= \(#TenantMaxStopSeconds))) && (!has(variables.spec.smartShutdownTimeout) || (variables.spec.smartShutdownTimeout >= 0 && variables.spec.smartShutdownTimeout <= \(#TenantMaxStopSeconds)))", message: "a tenant's Cluster waits at most \(#TenantMaxStopSeconds) seconds to stop (#TenantMaxStopSeconds)"},
					{expression: "!has(variables.spec.switchoverDelay) || (variables.spec.switchoverDelay >= 0 && variables.spec.switchoverDelay <= \(#TenantMaxSwitchoverSeconds))", message: "a tenant's Cluster waits at most \(#TenantMaxSwitchoverSeconds) seconds to switch over (#TenantMaxSwitchoverSeconds)"},
					{expression: "!has(variables.spec.managed) || !has(variables.spec.managed.services) || !has(variables.spec.managed.services.additional) || variables.spec.managed.services.additional.all(a, !has(a.serviceTemplate) || !has(a.serviceTemplate.spec) || ((!has(a.serviceTemplate.spec.type) || a.serviceTemplate.spec.type == 'ClusterIP') && (!has(a.serviceTemplate.spec.externalIPs) || size(a.serviceTemplate.spec.externalIPs) == 0)))", message: "a tenant's Cluster publishes its Services inside the cluster alone"},
					{expression: "variables.params.all(k, k in [\(_quoted.parameters)])", message: "a tenant's Cluster sets only the Postgres parameters #TenantParameters lists"},
				], [for p, b in _bound {
					{expression: "!('\(p)' in variables.params) || (\(b))", message: "a tenant's Cluster holds the Postgres parameter \(p) to its bound"}
				}]])
			}
		},
	]

	objects: list.Concat([[for p in _policies {
		{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicy", metadata: p.metadata, spec: p.spec}
	}], [for p in _policies {
		{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicyBinding", metadata: p.metadata, spec: {policyName: p.metadata.name, validationActions: actions}}
	}]])
}

// PRONTO-2624: a generator-backed ExternalSecret (dataFrom[].sourceRef.generatorRef) is frozen once it exists. A re-apply that touches its labels, annotations or spec makes
// external-secrets generate a new password (0.10.5 has no CreatedOnce), which rotated the databases' and sign-in Secrets behind their users (the publisher's own namespace).
// Cluster-wide, not tenant-only: it names no namespace, because what it matches (an UPDATE of an ExternalSecret that already has a generatorRef) is the same in a tenant's namespace and in
// an app's (`studio`, `aprende`, `brawl-chess`). Only UPDATE of `externalsecrets` is matched, so DELETE (how a Secret is rotated on purpose) and the `externalsecrets/status`
// subresource pass, and external-secrets' own account (`externalSecretsAccount`) is not judged. `objects` are the policy and its binding, applied once per node, with the node.
#GeneratedFrozen: {
	name: *"pronto" | (string & !="")
	// Warn and Audit first: the CEL has not run against a busy cluster, and a wrong rule would block external-secrets' writes on every app. Deny is the later step, one change here
	// (`["Deny", "Audit"]`), once the audit log shows no false refusal over a full cycle of releases.
	// Kubernetes refuses a binding that asks for Deny and Warn together, so the list is of Warn and Audit or of Deny and Audit.
	actions: ([...("Warn" | "Audit")] | [...("Deny" | "Audit")]) & [_, ...] | *["Warn", "Audit"]
	externalSecretsAccount: *"system:serviceaccount:external-secrets:external-secrets" | string
	// Ignore while the binding is Warn: whether an evaluation error under Fail denies despite Warn is unproven (PRONTO-2635). Deny is paired with Fail, set when it is wired.
	failurePolicy:          *"Ignore" | "Fail"
	if list.Contains(actions, "Deny") {
		failurePolicy: "Fail"
	}
	_prefix:                name
	_policy: {
		metadata: name: "\(_prefix)-engine-generated-frozen"
		spec: {
			"failurePolicy": failurePolicy
			matchConstraints: resourceRules: [{apiGroups: ["external-secrets.io"], apiVersions: ["*"], operations: ["UPDATE"], resources: ["externalsecrets"]}]
			matchConditions: [
				{name: "not-external-secrets", expression: "request.userInfo.username != '\(externalSecretsAccount)'"},
				{name: "generator-backed", expression: "has(oldObject.spec) && has(oldObject.spec.dataFrom) && oldObject.spec.dataFrom.exists(d, has(d.sourceRef) && has(d.sourceRef.generatorRef))"},
			]
			validations: [{
				expression: "dyn(has(object.metadata.labels) ? object.metadata.labels : {}) == dyn(has(oldObject.metadata.labels) ? oldObject.metadata.labels : {}) && dyn(has(object.metadata.annotations) ? object.metadata.annotations : {}) == dyn(has(oldObject.metadata.annotations) ? oldObject.metadata.annotations : {}) && object.spec == oldObject.spec"
				message:    "an ExternalSecret that draws from a generator is not changed once it exists: its labels, annotations and spec are frozen, since external-secrets would generate a new password. Delete it to rotate on purpose"
			}]
		}
	}
	objects: [
		{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicy", metadata: _policy.metadata, spec: _policy.spec},
		{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicyBinding", metadata: _policy.metadata, spec: {policyName: _policy.metadata.name, validationActions: actions}},
	]
}

// The database's replicas and settings, as patches over upstream's CloudNativePG Cluster (`<app>-db`). Each field
// is a patch: where `database` is not set, upstream's Cluster is applied as it renders.
#Database: {
	// One primary and instances-1 standbys; the operator keeps their PodDisruptionBudget. A preview runs as many, or `previewInstances` where that is set
	// (a preview needs one standby to rehearse a failover, not production's whole quorum).
	instances:        int & >=1 | *1
	previewInstances?: int & >=1
	// The volume of each instance. Each replication slot may hold a quarter of it in WAL (max_slot_wal_keep_size,
	// below), so a hung replica gives its slot up before it fills the disk.
	storage?:       =~"^[1-9][0-9]*(Mi|Gi|Ti)$"
	slotWalKeepMB?: int & >=64
	// Postgres parameters of the app's own over upstream's.
	parameters: {[string]: string}
	// Seconds a stopping instance waits for its sessions (CloudNativePG's smartShutdownTimeout) before a fast
	// shutdown. With standbys none: no standby is promoted while the old primary waits. Below the Cluster's
	// stopDelay (120): the operator reads one at or past it as 0.
	// Set only when named or with standbys (then 0): else CloudNativePG's own stop settings stay, and nothing
	// restarts the primary for them. Setting either writes stopDelay 120 beside it.
	smartShutdown?: int & >=0 & <120
	// With standbys, quorum-based synchronous replication: a commit waits for `number` standbys, and a primary
	// that lost them keeps writing under "preferred".
	synchronous: {
		method:         *"any" | "first"
		number:         int & >=1 | *1
		dataDurability: *"preferred" | "required"
	}
	// Replication slots kept on every instance, so a standby promoted keeps the others' (with standbys, `false`
	// is written too; with one instance only `true` is).
	haSlots: bool | *(instances > 1)
	// CloudNativePG's own PodDisruptionBudgets (on by default; with one instance a budget blocks a drain).
	enablePDB: bool | *true
	// Stop Electric before a release restarts the database or rolls its pod (a new image, a parameter that differs, or another stopDelay: naming or removing smartShutdown). A fast shutdown waits for
	// every walsender, and the logical one Electric holds does not finish while Electric stays connected: the stop lasts as long
	// as the Pod's grace (CloudNativePG's stopDelay: 1800 s, or 120 s where smartShutdown is named or there are standbys), then ends in an immediate shutdown and
	// a crash recovery. CloudNativePG has no hook that ends a walsender first; the release has: it scales `<name>-electric` to 0
	// (its replicas recorded in pronto.dev/quiesced-replicas, its pods waited for), applies the Cluster, and puts Electric back
	// once the database is ready. After an in-place restart Electric keeps its slot and resumes from it (after a switchover the
	// logical slot is on the old primary unless failover-slot sync is on). Not named: the release does not touch Electric.
	// Not covered: a restart CloudNativePG starts on its own (a node drain, an operator upgrade), and a change that rolls the pods
	// with no new image, no parameter that differs and no other stopDelay (resources, affinity, priorityClassName, a
	// removed parameter): Electric stays up for those and the stop can hang as before. Where no image changes, Electric comes back
	// once every instance runs the new configuration (a new hash where a parameter changed) and its pod has the grace the Cluster's stopDelay asks and is not
	// terminating (a stopDelay change deletes and recreates the pod, after the reload that gives the old pod its new hash), so an unhealthy cluster fails that release (Electric back, parameters applied).
	// A release killed part-way leaves Electric at 0 until the next release or --unquiesce, and its slot keeps WAL meanwhile: name
	// `storage` or `slotWalKeepMB` with this, or max_slot_wal_keep_size is unbounded. A tenant's release refuses it.
	stopElectric: bool | *false
	// The timings, in seconds, of the primary's Lease (CloudNativePG's spec.primaryLease): the primary renews it every
	// `retryPeriodSeconds` and gives up after `renewDeadlineSeconds`; a replica takes it over after `leaseDurationSeconds`
	// unchanged. Not named: nothing is written and CloudNativePG's own (15, 10 and 2) stay, so the render is the same as
	// before this field. Named, all three together, so that CloudNativePG's checks (lease > renew deadline > 1.2 x retry)
	// hold on what is written, not on a mix with its defaults. Longer values tolerate a slow API server and renew less
	// often, but a primary lost without releasing its Lease is replaced later. A primary reads them when it acquires the
	// Lease, so a running one takes them after its pod next restarts.
	primaryLease?: {
		leaseDurationSeconds: int & >=1
		renewDeadlineSeconds: int & >=1
		retryPeriodSeconds:   int & >=1
	}
	// Logins of the app's own (a service's `database.login`): each a LOGIN role, a member of the roles the app's
	// migrations made, its password generated in the namespace (Secret `<app>-<login, dashes>-db`, which
	// also carries the `url` a service reads) and set by the operator.
	logins: {[=~"^[a-z][a-z0-9_]*$"]: {inRoles: [...string]}}
	// The nightly backups: the same as `Release.backups` (set one, not both unequal).
	backup?: #Backups
}

// The requests and limits of a container, as patches over upstream's: a field named replaces upstream's, the rest stay.
#ContainerResources: {
	requests?: {[string]: string}
	limits?:   {[string]: string}
}

// The images the engine itself emits that are not the app's: the metrics export's collector and a clock's curl, pinned by
// digest and pulled from where they are published, not built on the node's buildkitd. Nothing else may leave the registry.
#External: [
	"docker.io/otel/opentelemetry-collector-contrib:0.160.0@sha256:799dc6cf12c96192af37b5bdba804da8c10b3bc563b43cb90c3f3c58d9572ad6",
	"docker.io/curlimages/curl:8.22.0@sha256:58adaa4e8dca9c988bae2aba4ab3434a0bb2da16bbe3f92dec39ec7785166777",
]

// What a pod's sidecar listens on (Dapr's HTTP and gRPC APIs, its internal gRPC, its metrics and its profiler): never a service's.
#FreePort: int & !=3500 & !=3501 & !=9090 & !=50001 & !=50002 & !=7777

// A Deployment of the app's own beside upstream's (billing, a collector, a flag server: a service of its compose project that
// upstream does not render), built and pushed as upstream's images are, in the mesh under its name. Its environment is stated
// here, whole: the compose project's is not read.
#Service: {
	port!: int & >1024 & <65536 & #FreePort
	// PORT, SERVICE_JWT and the telemetry's variables are the engine's (the port above, the service role's token from `<app>-service-token`); ORIGIN
	// is the release's public origin unless named here.
	env: {[=~"^[A-Z_][A-Z0-9_]*$" & !~"^(PORT|SERVICE_JWT|OTEL_DENO|OTEL_SERVICE_NAME|OTEL_EXPORTER_OTLP_ENDPOINT)$"]: string}
	// Variables read from a Secret of the namespace, each under its variable's name (a sender's VAPID key): from the SOPS
	// file or put there by hand, and the pod does not start until it is there.
	secrets: {[=~"^[A-Z_][A-Z0-9_]*$" & !~"^(PORT|SERVICE_JWT|ORIGIN|OTEL_DENO|OTEL_SERVICE_NAME|OTEL_EXPORTER_OTLP_ENDPOINT)$"]: =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"}
	// Files read from a ConfigMap of the namespace, mounted read-only at each directory, its keys the file names (flagd's live
	// flags, which `pronto-flags push` writes): the pod does not start until it is there, and a change reaches the files in
	// about a minute.
	files: {[=~"^/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$" & !~"(^|/)\\.\\.?(/|$)"]: =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" & strings.MaxRunes(50)}
	// The cluster's CA bundle (the ConfigMap kube-root-ca.crt that Kubernetes puts in every namespace), mounted read-only at this directory
	// as `ca.crt`, for a service that calls the API server or another in-cluster endpoint over TLS. Its own field: `files` names no ConfigMap with a dot.
	clusterCa?: =~"^/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$" & !~"(^|/)\\.\\.?(/|$)"
	// Whether the pod gets its service account's token mounted (Kubernetes' default). False sets automountServiceAccountToken: false,
	// for a service that never calls the API server; a `google` token is a projected volume of its own and still mounts.
	kubeToken: *true | bool
	// A path the readiness probe asks over HTTP on the service's port (a 2xx or 3xx is Ready), where the default is a TCP connect: for a service
	// whose port opens before it serves (pronto-keys' /auth/keyguard answers 204 without a token). The startup probe stays a TCP connect.
	health?: =~"^/[A-Za-z0-9._~/-]*$"
	// What a ConfigMap of `files` is made from when it is not there yet, by name: a file of the app, its key the file's name.
	// Once, on the release that finds it missing; a release never writes over one that exists (a push owns it after).
	seed: {[=~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"]: =~"^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$" & !~"(^|/)\\.\\.(/|$)"}
	// Where it exports Prometheus metrics, scraped by the node's VictoriaMetrics and by `metricsExport`.
	metrics?: {
		port!: int & >1024 & <65536 & #FreePort
		path:  *"/metrics" | =~"^/"
	}
	// Something that POSTs to `path` on its port at each `schedule` (UTC) with the service role's token as its bearer, as Cloud Scheduler
	// pokes mecha's ticker on Cloud Run. A missed tick is the next one's: no retry, no catch-up. With `deployment` off it is the CronJob
	// `<release>-<service>-clock`, as the engine rendered it before PRONTO-3841. With `deployment` on (PRONTO-3841; off until an app turns it on, PRONTO-1982) it is one
	// Deployment of that name, one pod that sleeps to the next boundary, never two pokes at once: a CronJob made a pod for every tick (1,728 a day for Bonk Chess and
	// Aprende), each with its sandbox, network-policy wait and Job and Event objects in the datastore. The release hands a clock over from the CronJob to the Deployment
	// when it turns on, and back (the Deployment scaled to 0, the CronJob applied running, then the Deployment deleted) when it turns off again, so one clock pokes at any time. The schedule is an
	// interval the loop can hold: every minute, or every N minutes for an N that divides the hour.
	clock?: {
		deployment: *false | bool
		schedule: *"* * * * *" | =~"^(\\*|\\*/(1|2|3|4|5|6|10|12|15|20|30)) \\* \\* \\* \\*$"
		// No quote, $, backtick, space, ? or # (PRONTO-2272): the script also gets it as an argument, never inside it. No `.` or `..` segment (PRONTO-2304), as in `files`.
		path:     *"/poke" | (=~"^/[A-Za-z0-9._~/-]*$" & !~"(^|/)\\.\\.?(/|$)")
	}
	// Connects to the app's own database as one of `database.logins`, its URL in the variable `env` (an exporter's
	// SQLEXPORTER_TARGET_DSN), read from the login's Secret.
	database?: {
		login!: string
		env:    *"DATABASE_URL" | (=~"^[A-Z_][A-Z0-9_]*$" & !~"^(PORT|SERVICE_JWT|ORIGIN|OTEL_DENO|OTEL_SERVICE_NAME|OTEL_EXPORTER_OTLP_ENDPOINT)$")
	}
	// One writer: a Recreate strategy, which the release's default replicas leave at one (mecha's ticker; two would fire a
	// timer twice). Only `scale` changes its count.
	singleWriter: *false | bool
	// A service that runs others' code in a bubblewrap jail of its own (Studio's builder): its pod in a user namespace of
	// its own (hostUsers: false, its root no one on the node), a /proc the jail can mount afresh (procMount Unmasked), and
	// AppArmor and seccomp unconfined, since a node that restricts unprivileged user namespaces (Ubuntu's
	// apparmor_restrict_unprivileged_userns) and the runtime's default seccomp refuse the jail's own namespaces. Each less
	// fails bwrap.
	jail: *false | bool
	// A Google identity of the service's own, with no key, as `blobs` and `metricsExport` have: its pod runs as the service
	// account `<app>-<name>` (subject system:serviceaccount:<namespace>:<app>-<name>), whose projected token (`audience`) is
	// at /var/run/secrets/gcp/token, for the service to trade at the workload identity `provider` for `serviceAccount`'s.
	google?: {
		provider!:       =~"^projects/[0-9]+/locations/global/workloadIdentityPools/[a-z0-9-]+/providers/[a-z0-9-]+$"
		serviceAccount!: =~"^[a-z0-9-]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$"
		audience:        string | *"https://iam.googleapis.com/\(provider)"
	}
	// Where the service may connect beyond the services' own policy (the mesh, and the internet on 443): each an address
	// block, what it leaves out, and a TCP port (the node's API server for a service that provisions namespaces, the
	// internet on 80 for a mirror). A NetworkPolicy of its own, which adds to the services'.
	// Or, instead of an address block, the pods of a namespace (the Envoy Gateway's data plane, which a live release's door check dials):
	// `namespace` and the labels its pods carry, as a namespaceSelector with a podSelector.
	egress: *[] | [...{
		cidr?:      =~"^[0-9.]+/[0-9]+$"
		except:     *[] | [...=~"^[0-9.]+/[0-9]+$"]
		namespace?: or([for n in #EgressNamespaces {n}])
		podLabels:  *{} | {[string]: string}
		port!:      int & >0 & <65536
		// exactly one of an address block and a namespace
		_one: true & (len([if cidr != _|_ {1}, if namespace != _|_ {1}]) == 1)
		// a namespace's rule names the pods it admits (never every pod of it), and leaves out nothing; `except` belongs to an address block
		if namespace != _|_ {
			_labelled: true & (len(podLabels) > 0)
			except:    []
		}
	}]
	// Folders of the pod's own, empty at each start, by path, with the most each may hold (a builder's workspace: clones,
	// toolchains, a game's checks): an emptyDir each.
	scratch: *{} | {[=~"^/[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$" & !~"(^|/)\\.\\.?(/|$)"]: =~"^[0-9]+(Mi|Gi)$"}
}

// The blob plane mecha's profile pictures live on (the door's /blobs and /img): rclone serving the Cloud Storage `bucket` as
// the S3 bucket every app names, and imgproxy over it, in the mesh as the app-ids rclone-s3 and imgproxy, built from the
// app's compose services of those names. rclone signs in with no key: the token of the service account `<app>-blobs`
// (subject system:serviceaccount:<namespace>:<app>-blobs) is traded at the workload identity `provider` for
// `serviceAccount`'s, which may read and write the bucket.
#Blobs: {
	bucket!:         =~"^[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]$"
	provider!:       =~"^projects/[0-9]+/locations/global/workloadIdentityPools/[a-z0-9-]+/providers/[a-z0-9-]+$"
	serviceAccount!: =~"^[a-z0-9-]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$"
	audience:        string | *"https://iam.googleapis.com/\(provider)"
}

// The services' metrics (`services.<n>.metrics`) sent on to Google Cloud Monitoring's Managed Service for Prometheus, where
// Cloud Run's sidecars send theirs: an OpenTelemetry collector of the app's own scrapes them and writes them under `project`,
// `location` and `cluster`. It signs in with no key, as the blob plane does: the token of the service account
// `<app>-metrics-export` is traded at a workload identity `provider` that trusts the node's issuer for `serviceAccount`'s.
#MetricsExport: {
	project!:        =~"^[a-z][a-z0-9-]{4,28}[a-z0-9]$"
	provider!:       =~"^projects/[0-9]+/locations/global/workloadIdentityPools/[a-z0-9-]+/providers/[a-z0-9-]+$"
	serviceAccount!: =~"^[a-z0-9-]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$"
	audience:        string | *"https://iam.googleapis.com/\(provider)"
	location:        string | *"europe-west3"
	cluster:         string | *"metal"
	interval:        =~"^[0-9]+s$" | *"30s"
}

// A public host as DNS and a certificate take it: lowercase RFC 1123 labels, at least two (a bare name routes nowhere), no trailing dot,
// a last label that is not all digits (it would read as an IPv4 address), at most 253 characters.
#PublicHost: =~"^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?(\\.[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?)+$" & !~"\\.[0-9]+$" & strings.MaxRunes(253)

// What `probes` holds when an app sets nothing (PRONTO-4900); written once, read by the field's defaults and by the refusal of numbers set while probes are off.
#ProbesDefault: {
	readiness: {period: 5, timeout: 3, threshold: 3}
	liveness:  {period: 10, timeout: 5, threshold: 3, grace: 10}
}

// #Release is an app on the node.
#Release: {
	// The app's name: its compose project's, and the release's own Kubernetes names.
	name: =~"^[a-z]([-a-z0-9]{0,28}[a-z0-9])?$"
	// A pull request's or the rc's own copy of the app, in a namespace of its own beside the
	// release's (`--preview=rc`, the engine passes `-t preview=<name>`).
	// Never `production`, nor `metal` (it would name production's SOPS file), and its host (below) never production's: a preview must not take the live host.
	// Nor `release` or `check`: they are the image tags production's release and `--check --build` push, so a preview of either name would overwrite production's tag. Nor `prod` or `live`, which read as production's.
	preview: *"" | (=~"^[a-z0-9]([-a-z0-9]{0,14}[a-z0-9])?$" & !="production" & !="metal" & !="release" & !="check" & !="prod" & !="live")
	// The kubectl context of the node, and how its API is reached: an ssh tunnel from the
	// Mac, a free local port of the release's own to the node's 127.0.0.1:<remotePort>.
	context: string & !=""
	api: {
		// user@host: never a bare host or an option (ssh would read `-oProxyCommand=...` as one).
		ssh:        =~"^[A-Za-z_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*$"
		remotePort: *6443 | int & >0 & <65536
	}
	// Where the release builds and pushes: the node's operator buildkitd and its registry, both on the
	// node's loopback alone (pronto's tools/machine/node.cue hostAccess), reached through the release's own
	// ssh tunnel (tunnel.nu). An app writes nothing here.
	build: {
		registry: {
			// as the node (containerd, buildkitd) names it: the images' manifests carry it
			host: *#NodeRegistry.host | string & !=""
			// the node-side port the tunnel forwards to
			port:       *#NodeRegistry.port | int & >0 & <65536
			namespace:  *#NodeRegistry.namespace | string
			deployment: *"registry" | string
			// Whether a release's clean-up of the registry may garbage-collect and delete keep tags. The registry is the node's, one
			// for every app, so this is the engine's to set, once, for all of them (once every app's engine copy is this version: an older
			// copy ignores it, and until then the server's hold, not this setting, holds the registry): "held" collects nothing and deletes no tag, says so
			// in the release output, and lets the release finish. An app's release.cue cannot change it ("on" conflicts with it). Turning
			// the clean-up on is a change of this line, here, with every app's engine pin moved to it together.
			collect: "held"
		}
		// Files git ignores that the images' Dockerfiles COPY (what the app's `generate` writes and keeps out of
		// the repository): staged though ignored, each one exact (no glob, no `..`), and a release fails when
		// one is missing, so a build that needs `generate` says so before it uploads anything.
		include: *[] | [...=~"^(\\.?[A-Za-z0-9_][A-Za-z0-9_.-]*)(/\\.?[A-Za-z0-9_][A-Za-z0-9_.-]*)*$"]
		buildkit: {
			port:       *1234 | int & >0 & <65536
			namespace:  *"pronto-buildkit" | string
			deployment: *"buildkitd" | string
		}
		// Where the images are built: "node" on the operator's buildkitd above (through the tunnel), "local" on the machine that runs the
		// release (a buildx docker-container builder, linux/amd64 by the environment's platform), pushed to the registry through the
		// tunnel. The node's CPUs are not a build farm: an app opts into "local" once it has been released that way. A tenant's
		// release never reads it (its builds are the tenants' sandboxed buildkitd's).
		builder: *"node" | "local"
	}
	// Public hosts: production's, and each preview's that has one. A preview without one is served
	// at <namespace>.<domainSuffix>, which nothing routes to.
	hosts: {
		production: #PublicHost
		[string]:   #PublicHost
	}
	// A preview whose resolved host is production's is refused (the conflict is the error): its own `hosts` entry, or the default
	// <namespace>.<domainSuffix> when it has none, and its origin, which may be set apart from the host. A tenant's release is the
	// operator's: its host is the tenant's, and a preview of it is refused by the engine with its own message.
	_previewHostIsNotProduction: true & [if preview != "" if !_publisher {host != hosts.production}, true][0]
	_previewOriginIsNotProduction: true & [if preview != "" if !_publisher {origin != "https://\(hosts.production)"}, true][0]
	// A tenant's release (`tenant.namespace`): the one a namespace's publisher makes, in the namespace its provisioner made.
	_publisher: [if tenant != _|_ if tenant.namespace != _|_ {true}, false][0]
	if _publisher {
		// The node's registry as the publisher's push reaches it: pinned, so a release.cue cannot move where a tenant's images go.
		build: registry: {host: #NodeRegistry.host, port: #NodeRegistry.port, namespace: #NodeRegistry.namespace}
	}
	namespace: [if _publisher {tenant.namespace}, if preview == "" {name}, "\(name)-\(preview)"][0]
	host: [
		if _publisher {tenant.host},
		if preview == "" {hosts.production},
		if hosts[preview] != _|_ {hosts[preview]},
		"\(namespace).\(environment.domainSuffix)",
	][0]
	// The public origin of the release, a preview's included, always https (a passkey is bound to its origin, and a browser
	// offers one only on https): what the services' ORIGIN says and what release-cron's preview is asked at. The node's
	// cloudflared terminates TLS and dials the Gateway over plain HTTP, so the Gateway has no TLS listener of its own.
	origin:      *"https://\(host)" | =~"^https://[^/]+$"
	// The auth settings that win over the ones the engine derives from the app's compose and program (render.nu's release-data), before
	// the issuers' clients are registered: for an app whose sign-in broker is not the one its compose names (Bonk's id.bonkchess.com).
	// Only OIDC_* keys, and no *_CLIENT_SECRET (a secret goes to its own Secret, never into a manifest); an *_ISSUER or *_INTERNAL is an https origin with no path (a tenant's are held to #TenantIssuers besides, in tenant.nu).
	auth?: {
		oidc?: {
			[=~"^OIDC_[A-Z0-9_]+$" & !~"_CLIENT_SECRET$"]: string
			[=~"^OIDC_([A-Z0-9_]*_)?(ISSUER|INTERNAL)$"]: =~"^https://[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]+)?$"
		}
		// The dev door (PRONTO-2503): a passkey is bound to the page's origin, so the rc reached through a port-forward at
		// https://localhost:<port> (release-cron's kill rehearsal) needs the auth service's own dev door, mecha's `WEBAUTHN_ORIGIN=https://localhost:*`
		// with `WEBAUTHN_RP_ID=localhost`, which it answers at the Host the forward names. They become the auth Deployment's WEBAUTHN_ORIGIN and
		// WEBAUTHN_RP_ID (upstream's release.auth.origin and rpId), and only these two values, and only on the rc: production, or any other preview,
		// never takes localhost as its origin.
		origin?: "https://localhost:*"
		rpId?:   "localhost"
	}
	if auth != _|_ if auth.origin != _|_ || auth.rpId != _|_ {
		_devDoorIsTheRcsAlone: true & (preview == "rc")
	}
	// A tenant's images are under its namespace's own path of the registry (`<registry>/<namespace>/<app>-<service>`), which the
	// image check below then holds every one of its images to.
	environment: #Environment & {registry: [if _publisher {"\(build.registry.host)/\(tenant.namespace)"}, build.registry.host][0]}

	// Seconds each wait takes: the primary database on its image, a Job, a rollout.
	waits: {
		primary: *300 | int & >0
		// for a database with standbys, after the primary: every instance ready on the image (its own wait)
		standbys: *300 | int & >0
		rollout:  *180 | int & >0
		job:      *600 | int & >0
	}
	operators: #Operators
	backups?:  #Backups & {_name: name}
	if database != _|_ if database.backup != _|_ {
		backups: database.backup
	}

	// How many pods each Deployment of upstream's render runs, in production and in a preview: `replicas` and
	// `previewReplicas` for every one, `scale` for the one named (its full name, `<app>-caddy`). A Deployment
	// that upstream renders with a Recreate strategy (one writer) is left at one by the defaults and scaled
	// by `scale` alone. Absent a number for the case, upstream's own count stays.
	replicas?:        int & >=1
	previewReplicas?: int & >=1
	scale:            {[=~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"]: {replicas?: int & >=1, preview?: int & >=1}}
	// The probes of the Dapr sidecar on every Deployment of upstream's render that joins the mesh, as pod annotations (dapr.io/sidecar-*-probe-*). Dapr's own
	// (liveness and readiness every 6 s, a 3 s timeout, 3 misses) fail on a node whose load outruns its cores: a daprd that misses them is restarted or taken out
	// of every Service, and each restart asks the control plane again, which adds to the load. Looser ones let a busy node stay as it is. A tenant's pods are
	// refused these annotations (#TenantRefusedAnnotationPrefixes), so a tenant's release leaves them unset.
	daprProbes: {
		liveness:  {period: int & >=1 | *20, timeout: int & >=1 | *5, threshold: int & >=1 | *5}
		readiness: {period: int & >=1 | *10, timeout: int & >=1 | *5, threshold: int & >=1 | *5}
	}
	// The startup probe of every container of upstream's Deployments that has a liveness probe and no startup probe of its own: the same handler (the HTTP path or
	// TCP port the liveness probe asks), asked every `period` seconds for up to `period` x `threshold` seconds (150 s: under the release's 180 s rollout wait, so a container that never starts is restarted once before the wait ends) before the kubelet
	// gives up and restarts the container; the liveness and readiness probes begin only once it passes. On a node whose load outruns its cores a container under its CPU limit
	// takes a minute to start (Caddy, Electric's BEAM: PRONTO-3647), longer than the liveness window upstream's probes allow (about 35 s), so each start was killed before
	// it listened, and the restart began the slow start again. A container that starts at once passes it on its first ask: nothing is delayed.
	startupProbe: {period: int & >=1 | *5, timeout: int & >=1 | *5, threshold: int & >=1 | *30}
	// The readiness and liveness probes of every container of upstream's Deployments that has them (PRONTO-4900): their timeout is at least `timeout` (a probe
	// that already waits longer, such as a patient one, keeps its own), and a period or threshold upstream left unset is the one here. A pod leaves its Service after about
	// `max(period, timeout)` x (`threshold` - 1) + `timeout` seconds of misses (`period` more at the latest). A liveness probe also states its `grace`, the probe's own terminationGracePeriodSeconds, which the kubelet
	// uses as the container's grace when this probe kills it (it does not cap it at the pod's: the engine does, below). The kill runs the container's preStop hook first and takes
	// its time off the grace, then gives the stop at least 2 s: a container with no preStop gets SIGTERM at once and is killed `grace` seconds later, even if a hung process
	// ignores SIGTERM; one whose preStop sleeps at least `grace` seconds (the engine's Dapr drain on a meshed service) keeps sleeping until the grace ends, gets SIGTERM only
	// then, and is killed 2 s later. So a hung container restarts after `max(period, timeout)` x (`threshold` - 1) + `timeout` + `grace` (+ 2 s with such a sleep) seconds at the soonest, and
	// `period` more than that at the latest. The grace the engine renders is never longer than the pod's own.
	// A readiness probe whose final timeout is not below its final period is refused, unless upstream itself has it so and nothing here changed it.
	//
	// `enabled` is off until an app turns it on (PRONTO-1982): with it off the engine leaves every container's readiness and liveness probe exactly as upstream renders it, so an app's
	// render is what it was before this field existed, and `containerProbes` is refused (it would tune probes nothing touches). Turning it on rolls every Deployment of the app that has a
	// probe (their pod templates change), so an app turns it on in a release of its own; turning it off again puts upstream's probes back, which rolls them once more.
	probes: {
		enabled: *false | bool
		readiness: {period: int & >=1 | *#ProbesDefault.readiness.period, timeout: int & >=1 | *#ProbesDefault.readiness.timeout, threshold: int & >=1 | *#ProbesDefault.readiness.threshold}
		liveness:  {period: int & >=1 | *#ProbesDefault.liveness.period, timeout: int & >=1 | *#ProbesDefault.liveness.timeout, threshold: int & >=1 | *#ProbesDefault.liveness.threshold, grace: int & >=1 | *#ProbesDefault.liveness.grace}
	}
	// One container's own tunings, by the name of a container of upstream's Deployments: any of `period`, `timeout` and `threshold` of its readiness probe, and of
	// its liveness probe with `grace`, replace what upstream's probe and `probes` give it. `liveness` may also name the handler of a liveness probe (`httpGet: {path, port}`
	// or `tcpSocket: {port}`, one of them) for a container that has none: only a handler that answers while the process is up, and reads no database or other service, so that
	// a stall of one of them restarts none. The engine adds no liveness probe of its own; a container with a readiness probe alone keeps no liveness until its app names one
	// here. An `httpGet` also replaces upstream's `tcpSocket` liveness handler (auth's): a frozen process still accepts TCP connections, so a `tcpSocket` probe, readiness or
	// liveness, never detects a hang; the app's own services have a TCP readiness probe only unless they name a `health` path. A name that is no container of the render,
	// a tuning of a probe the container does not have, and a handler for a container that has a liveness probe already (other than an httpGet over a tcpSocket) are refused: each would do nothing.
	containerProbes: {[=~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"]: {
		readiness?: {period?: int & >=1, timeout?: int & >=1, threshold?: int & >=1}
		liveness?:  {period?: int & >=1, timeout?: int & >=1, threshold?: int & >=1, grace?: int & >=1, httpGet?: {path: string, port: int | string}, tcpSocket?: {port: int | string}}
	}}
	// A preview yields to production on the one node they share. Its pods run under a PriorityClass below every other pod's (the engine applies the class before the
	// preview's objects), so the scheduler and the kubelet's eviction give way to production's; and each of its containers states its CPU: the request and the limit
	// below replace the app's own (a preview's budget is what the node's other tenants leave, not what production is sized for), and a container with no memory
	// request gets one. The database's instances take `database` (the Cluster's resources, where the app names none for `postgres`). A priority only orders a node's
	// evictions: a preview whose containers run away still fills the memory the node has and takes production with it. So a preview's containers get a memory limit,
	// its Dapr sidecars a CPU and a memory limit of their own (the injector adds none, and a sidecar per pod is what a preview multiplies), and its namespace a
	// ResourceQuota and a LimitRange, so the whole preview is capped at what the node can spare and a container upstream sized for nothing is admitted with a bound.
	// The numbers are sized so the brawl-chess preview (about 16 Deployments x 2 replicas, two database instances, electric at 2Gi) is admitted: a pod's CPU
	// limit is 150m and its sidecar's 50m, so a pod bounds at 200m and the preview's 60 pods at about 12 CPU of limits only where every one runs flat out; the quota
	// (8 CPU, 24Gi) is what the node can spare, and the sum of the limits the render emits is held to it (`violations`: a render over its quota is refused, not
	// left for the API server to refuse at admission). The guard sums the Deployments' containers x replicas, one daprd sidecar limit per replica of a meshed
	// one, and the database's instances; Jobs and init containers (short and sequential) are not counted. A tenant's preview has its own quota and limits, so gets no
	// ResourceQuota or LimitRange of these. Production's objects are untouched. (PRONTO-3725)
	previewYield: {
		priorityClass: *"pronto-preview" | (string & =~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$" & !~"^system-")
		// Fixed: Kubernetes refuses to change a PriorityClass's value once it exists, and the class is the node's, shared by every app that names it.
		priority: -1000
		requests: {cpu: *"25m" | =~"^[0-9]+m$", memory: *"64Mi" | =~"^[1-9][0-9]*(Mi|Gi)$"}
		limits: {cpu: *"150m" | =~"^[0-9]+m$", memory: *"512Mi" | =~"^[1-9][0-9]*(Mi|Gi)$"}
		sidecar: {
			cpu: *"50m" | =~"^[0-9]+m$", memory: *"128Mi" | =~"^[1-9][0-9]*(Mi|Gi)$"
			// the sidecar's requests, which the injector would otherwise set at its limits
			requests: {cpu: *"10m" | =~"^[0-9]+m$", memory: *"32Mi" | =~"^[1-9][0-9]*(Mi|Gi)$"}
		}
		// CPU per container, by container name (PRONTO-3784), each of `requests`, `limits` and `sidecar.cpu` above the preview's for that one container, the rest of the
		// preview's containers staying at their defaults: a release raises the path it needs (the sign-up one, caddy, crud, auth, electric) and leaves the render's rest
		// at the 150m that holds the preview under its quota. A name no container of the render has is refused.
		containers: {[=~"^[a-z][-a-z0-9]*$"]: {requests?: {cpu: =~"^[0-9]+m$"}, limits?: {cpu: =~"^[0-9]+m?$"}, sidecar?: {cpu: =~"^[0-9]+m$"}}}
		quota: {cpu: *"8" | =~"^[0-9]+m?$", memory: *"24Gi" | =~"^[1-9][0-9]*(Mi|Gi)$", pods: *60 | int & >=1}
		database: {
			requests: {cpu: *"100m" | =~"^[0-9]+m$", memory: *"256Mi" | =~"^[1-9][0-9]*(Mi|Gi)$"}
			limits: {cpu: *"500m" | =~"^[0-9]+m?$", memory: *"1Gi" | =~"^[1-9][0-9]*(Mi|Gi)$"}
		}
	}
	// Requests and limits by container name (crud, caddy, ...), and `postgres` for the database's. `previewYield.containers` takes the same names.
	containerResources: {[string]: #ContainerResources}
	// Variables added to a container of upstream's Deployments, by container name as containerResources
	// (crud, auth, electric, caddy, render): literal values, appended after upstream's. A variable the
	// container already sets is refused, never replaced; a service of the release's own states its
	// environment in services.<n>.env.
	componentEnv: {[=~"^[a-z][-a-z0-9]*$"]: {[=~"^[A-Z_][A-Z0-9_]*$" & !~"^(PORT|SERVICE_JWT|OTEL_DENO|OTEL_SERVICE_NAME|OTEL_EXPORTER_OTLP_ENDPOINT)$"]: string}}
	// PostgREST's db-pool for upstream's crud container, emitted as PGRST_DB_POOL. Each pooled connection is a Postgres backend of the app's own Cluster (upstream sets max_connections 200), shared with electric, auth and the rest. PRONTO-3734 measured pool 10 at 32 clients costing 6-10x CPU per request.
	crudPool: *32 | int & >=1 & <=100
	// `backup` is complete as it stands: the Secret of its keys is named for the release
	database?: #Database & {backup?: _name: name}
	tenant?:   #Tenant
	// The app's own Deployments beside upstream's, by name (`<app>-<name>`, in the mesh as `<name>`), and the blob plane and
	// the metrics export, which are emitted as services of the engine's own. `scale` and `containerResources` take their names.
	services:       {[=~"^[a-z]([-a-z0-9]{0,22}[a-z0-9])?$" & !~"-clock$"]: #Service}
	blobs?:         #Blobs
	metricsExport?: #MetricsExport
	// The door (caddy) proxies to https upstreams past the cluster (a Caddyfile's `reverse_proxy https://...`: Bonk's umami and errors
	// hosts). Upstream's caddy policy has no egress past the cluster, so these answered 502 (the rc): true adds
	// `<app>-caddy-egress`, caddy's TCP 443 to the internet and nothing private, link-local or the metadata address.
	doorEgress: *false | bool
	// The SOPS file applied into the namespace; absent, `secrets.metal.enc.yaml` when it exists.
	// A preview ignores this and refuses it set: it reads only `secrets.<preview>.enc.yaml` (PRONTO-2271). The engine also refuses a preview
	// whose own file is `secrets.metal.enc.yaml` or the file production reads (this, or the default, even through a link), before sops runs.
	secrets?: string
	// The order the schema Jobs run in. A rendered Job not named here refuses the release: a new
	// upstream Job is noticed, never skipped.
	jobOrder: *["initdb", "migrate", "postmigrate", "restate"] | [...string]
	// Named deletions after a release that left them behind, never a Cluster, a volume claim, a Secret.
	// Only what upstream's render makes and nothing that holds state or is cluster-wide: the kinds of
	// #RetireKinds, each deleted as kind.group so no alias (ns, pvc, all, clusters) can name another.
	retire: *[] | [...{
		kind:     or([for k, _ in #RetireKinds {k}])
		name:     =~"^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$"
		resource: #RetireKinds[kind]
	}]
	// The app's raw migrations (its `rawMigrations`, which generate writes to .pronto/check-inputs.json and render.nu hands in), by file name in the database
	// image's /docker-entrypoint-initdb.d, in the order the app lists them. Upstream's initdb Job replays only 005 to 008 and the mecha actors' file on a database it
	// already built, so a raw migration (flags, the app's own functions) never reached a node's database after its first release; #TuneInitdb replays these too, after
	// those, on every release. Each is idempotent by the rule (CREATE ... IF NOT EXISTS, DROP FUNCTION IF EXISTS before CREATE): the same rule the gcp target's
	// `replays` rests on. A name is a file name, never a path, since it is written into the Job's script, and is NNN_snake_case.sql with a
	// 3-digit prefix of its own (one initdb slot each): the image's collation skips `_` and `.` on its first pass, so names that share a prefix (100_a, 100_a_b, 100_ab)
	// sort differently from byte order, and distinct prefixes are what make the two orders agree. Replayed sorted by name (#TuneInitdb).
	replays: *[] | list.UniqueItems() & [...=~"^[0-9]{3}_[a-z0-9_]+\\.sql$"]
	// The raw migrations, named in `replays`, that replay after the migrate Job instead of in the initdb Job (PRONTO-740), set by the app in its release.cue (upstream's `rawMigrations` entry is closed to name and src, so the
	// app says it here): the ones that must have the last word on what the migrate Job leaves, since upstream's migrate runs pgroll, then the app's pgroll SQL files (an `engines.sql` of CREATE OR REPLACE FUNCTION among them)
	// and a CREATE OR REPLACE resets a function's SECURITY clause and SET options that an initdb replay had set. Run by the `postmigrate` Job (#PostMigrateJob), the initdb Job's image, environment and replay loop,
	// between migrate and restate, and left out of the initdb Job's loop (`_initReplays`); `replays` (so release data's `applied`) still holds them, so both lists never share a prefix. A fresh database's initdb glob runs every
	// file all the same; the file is replayed again afterwards. A name `replays` does not hold, a raw migration the app does not declare, is refused (a violation of the render: the release's own file is evaluated before the app's data names them). Empty (the default), the release renders exactly as it did without the field.
	replaysAfterMigrate: *[] | list.UniqueItems() & [...=~"^[0-9]{3}_[a-z0-9_]+\\.sql$"]
	_initReplays: [for r in replays if !list.Contains(replaysAfterMigrate, r) {r}]
	_replayPrefixes: list.UniqueItems() & [for r in replays {strings.SliceRunes(r, 0, 3)}]
	// Upstream's runtime workloads the app replaces with its own (PRONTO-2365): its render emits a Deployment and Service `<name>` for ticker,
	// rclone-s3 and imgproxy (and a PersistentVolumeClaim for rclone-s3, whose storage no node operator serves: a claim is refused but the lake writer's), and the app states them in `services` or
	// `blobs` instead. Only these three names exist here, so no core Service (`database`, `crud`) can be dropped. For each name the engine leaves out
	// upstream's Deployment, PersistentVolumeClaim, PodDisruptionBudget and NetworkPolicy `<app>-<name>` and Service `<name>` and renders the app's own
	// (the object names use the release's name, a preview's included: a preview's namespace differs, not its names); a name the app does not emit
	// itself, or a tenant's release, is refused. The engine never prunes: a release that first replaces a name lists the live upstream objects in `retire`, names it no longer renders (an entry that names an object it renders is refused).
	// A render that has an object of the app's own beside upstream's of a name not listed here is still refused (`violations`).
	replaces: *[] | list.UniqueItems() & [..."ticker" | "rclone-s3" | "imgproxy"]
	// The app's cluster part (PRONTO-734): the cluster-scoped objects the app's tenants need (rights, admission policies), which an app's own
	// objects may never be (#ClusterScoped), applied by the engine at step 4b (cluster.nu) through this operator-only channel. Only the live
	// release applies it: a preview or a tenant's release refuses it. Absent, step 4b does nothing.
	clusterPart?: #ClusterPart & {_app: name}
	_clusterPartIsTheLiveReleasesAlone: true & [if clusterPart != _|_ {preview == "" && !_publisher}, true][0]
	hooks: {
		// Commands run after copy-schema and before the schema Jobs (and after `quiesce` has stopped its writers).
		beforeJobs: *[] | [...[...string]]
		afterJobs:  *[] | [...[...string]]
	}
	// Deployments held at 0 from just before `hooks.beforeJobs` until step 12 rolls them out again (PRONTO-740 S4c). The engine
	// records each one's replicas in the annotation pronto.dev/quiesced-replicas and puts them back on every failure path, in the next
	// release's first write step and with `release.nu --unquiesce`. `when` is asked first and prints one word: `quiesce` (do it),
	// `skip` (not now: nothing is scaled, the hooks still run) or `busy` (fail the release, nothing scaled). Empty `deployments`
	// is no quiesce at all.
	quiesce: {
		deployments: *[] | [...=~"^[a-z0-9]([-a-z0-9]*[a-z0-9])?$"]
		when?: [string, ...string]
		seconds: *90 | int & >0
	}
}

// --- the cluster part (PRONTO-734) ---

// What an app's cluster part may hold, with the apiVersion of each, whether it lives in a namespace, and its plural (the resource of kubectl and of the
// API path). cluster.nu holds the objects to this table again before it reads the cluster, so no kind outside it is ever written at step 4b.
#ClusterPartKinds: {
	Namespace:                        {apiVersion: "v1", namespaced: false, plural: "namespaces"}
	ServiceAccount:                   {apiVersion: "v1", namespaced: true, plural: "serviceaccounts"}
	Secret:                           {apiVersion: "v1", namespaced: true, plural: "secrets"}
	ClusterRole:                      {apiVersion: "rbac.authorization.k8s.io/v1", namespaced: false, plural: "clusterroles"}
	ClusterRoleBinding:               {apiVersion: "rbac.authorization.k8s.io/v1", namespaced: false, plural: "clusterrolebindings"}
	ValidatingAdmissionPolicy:        {apiVersion: "admissionregistration.k8s.io/v1", namespaced: false, plural: "validatingadmissionpolicies"}
	ValidatingAdmissionPolicyBinding: {apiVersion: "admissionregistration.k8s.io/v1", namespaced: false, plural: "validatingadmissionpolicybindings"}
}

// An app's cluster part: `objects`, each labelled with `label` (what makes it the part's own, and what retiring one that left the spec goes by), applied by
// `manager`. A foreign object (a name the cluster holds without the label, and not first adopted through `manager`) stops the release before any write.
#ClusterPart: {
	// not a name the engine's own field managers carry (pronto-release, -sops, -runtime, -oidc): an app of that name would adopt the objects those applies made, as its own
	// every --field-manager=pronto-* the engine uses must be listed here (and in cluster.nu's check-part)
	_app: string & !="release" & !="sops" & !="runtime" & !="oidc"
	// Both come from the app, never a choice of the Node: a key or a manager of another's would adopt that app's objects (or a chart's) as this part's, and retire
	// them. cluster.nu holds them to the same two values again.
	label: {key: "pronto.dev/cluster-part", value: _app & =~"^[a-z0-9]([-a-z0-9_.]{0,61}[a-z0-9])?$"}
	// The field manager of the part's server-side applies. The objects an earlier hand's or release's apply made under this name (operation Apply) are adopted
	// once, as the part's own.
	manager: "pronto-\(_app)"
	objects: [_, ...] & [...#ClusterPartObject & {metadata: labels: (label.key): label.value}]
	// Requests the part's policies must judge as `expect` once they are enforced (PRONTO-735), asked after the bindings and before any right is granted. An app writes
	// each probe's object from the same facts as the policy it proves, so the two cannot drift.
	probes: *[] | [...#ClusterProbe]
	// PRONTO-737: the guards (policies and bindings) are named by the hash of their spec and swapped in stages, so a failed apply never leaves a mix of old and new rules
	// (cluster.nu's header). Off, they are applied in place under the names the app gave.
	staged: *false | bool
	_probeNames: list.UniqueItems() & [for p in probes {p.name}]
	// one object of a kind and name (in its namespace) once
	_keys: list.UniqueItems() & [for o in objects {"\(o.kind)/\(o.metadata.namespace | *"") \(o.metadata.name)"}]
	// A token Secret names a ServiceAccount of the part in its own namespace, and a ClusterRoleBinding a ClusterRole of the part: a reference that leaves the part would
	// bind a right, or mint a token, for something the part does not own. (An undefined field here is the refusal.)
	_accounts: {for o in objects if o.kind == "ServiceAccount" {"\(o.metadata.namespace)/\(o.metadata.name)": true}}
	_roles: {for o in objects if o.kind == "ClusterRole" {(o.metadata.name): true}}
	_tokenAccounts: [for o in objects if o.kind == "Secret" {_accounts["\(o.metadata.namespace)/\(o.metadata.annotations["kubernetes.io/service-account.name"])"]}]
	_bindingRoles: [for o in objects if o.kind == "ClusterRoleBinding" {_roles[o.roleRef.name]}]
	// Removing the part from the Node, or an object from it, retires nothing but the labelled policies, bindings, ClusterRoleBindings and ClusterRoles: a Namespace, a
	// ServiceAccount or a token Secret it made stays until someone deletes it by hand, and so do its rights if the whole part is dropped (no part, no step 4b).
}

// A probe: the engine asks the API server, as `as`, for a server dry run of creating `object`, and waits (retrying while the verdict is the opposite) until it is
// `expect`: a policy's type check can pass while an API server's watch has not yet made its binding enforce. A `denied` probe that names a `message` is only met by a
// refusal carrying it, and one that names its `policy` only by that policy's. A denied probe names a message or a policy. RBAC runs before admission, so a user whose rights this part
// writes is refused as forbidden on a first grant: that probe is asked again after the rights. Anything else (a CRD that is missing, an impersonation refused, a name that exists) fails the release at once. The object is never written.
#ClusterProbe: {
	name:   =~"^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$"
	policy?: =~"^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$"
	as:     string & !=""
	object: {apiVersion: string, kind: string, metadata: {name: string, namespace?: string, ...}, ...}
	expect:   "denied" | "admitted"
	message?: string & !=""
	if expect == "admitted" {
		message?: _|_
	}
	// a refusal for any other reason (an older policy, a typo) would otherwise meet it: a denied probe names what must have refused it
	_deniedNamed: true & (expect != "denied" || message != _|_ || policy != _|_)
}

#ClusterPartObject: {
	apiVersion: string
	kind:       or([for k, _ in #ClusterPartKinds {k}])
	apiVersion: #ClusterPartKinds[kind].apiVersion
	metadata: {
		name:       =~"^[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?$"
		namespace?: =~"^[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?$" & !~"^kube-"
		labels: {[string]: string}
		annotations?: {[string]: string}
		// an owner or a finalizer would tie a cluster-wide object to something the part does not control
		ownerReferences?: _|_
		finalizers?:      _|_
	}
	if #ClusterPartKinds[kind].namespaced {
		metadata: namespace: string
	}
	if !#ClusterPartKinds[kind].namespaced {
		metadata: namespace?: _|_
	}
	// the system's namespaces are never the part's
	if kind == "Namespace" {
		metadata: name: !~"^kube-"
	}
	// a ClusterRole that aggregates into (or from) another would widen that one's rights: an aggregate-to label or an aggregationRule is never the part's
	if kind == "ClusterRole" {
		aggregationRule?: _|_
		metadata: labels: {[=~"^rbac\\.authorization\\.k8s\\.io/aggregate-to-"]: _|_}
	}
	if kind == "ClusterRoleBinding" {
		roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: string}
		// never everyone: the groups every caller (or no caller) belongs to, and the anonymous user, are not the part's to bind a right to
		// (a User named system:serviceaccount:<ns>:<name> is that ServiceAccount, and every Group named system:* is the system's, none the part's: the allow-list of those is empty)
		// (and not the groups of every ServiceAccount, nor a ServiceAccount of a system namespace)
		subjects?: [...({kind: "ServiceAccount", namespace: string & !~"^kube-", ...} | {kind: "User", name: !="system:anonymous" & !~"^system:serviceaccount:", ...} | {kind: "Group", name: !~"^system:", ...})]
	}
	// A token Secret only: the controller fills it, and the engine creates it once and never writes it again (a value of its own would be overwritten, or leaked)
	if kind == "Secret" {
		type: "kubernetes.io/service-account-token"
		metadata: annotations: "kubernetes.io/service-account.name": string
		data?:       _|_
		stringData?: _|_
	}
	...
}

// #Manifests: what the engine applies. `upstream` is upstream's own render of the app; `objects`
// is that, patched and added to as the tables below say, and refused (the field is an error) when
// `violations` is not empty.
#Manifests: {
	app:      {name: string, namespace: string, ...}
	release:  #Release
	upstream: [...{apiVersion: string, kind: string, metadata: {name: string, namespace?: string, ...}, ...}]

	let production = release.preview == ""
	let publisher = release._publisher

	// From upstream 1.29 the App's namespace is its name, whatever the release's: upstream's objects come out in `app.name`, and a preview
	// (`<name>-rc`) or a tenant (its provisioner's namespace) is released into `release.namespace`, keeping every object's name (the rc's
	// Secrets, a tenant's databases). So the objects in the App's namespace are moved to the release's, and the Namespace named after it
	// is renamed; an object in any other namespace is left where it is, and refused below. An App that names its namespace as the release's
	// (upstream before 1.29: `namespace: Node.namespace`) is not rewritten: its objects already are there.
	let rehome = [if app.name != _|_ if app.namespace != _|_ if app.namespace == app.name if app.namespace != release.namespace {true}, false][0]
	let _up0 = [for o in upstream {
		[
			if rehome if o.kind == "Namespace" if o.metadata.name == app.namespace {
				{
					for k, v in o if k != "metadata" {(k): v}
					metadata: {
						for k, v in o.metadata if k != "name" {(k): v}
						name: release.namespace
					}
				}
			},
			if rehome if o.kind != "Namespace" if o.metadata.namespace != _|_ if o.metadata.namespace == app.namespace {
				{
					for k, v in o if k != "metadata" {(k): v}
					metadata: {
						for k, v in o.metadata if k != "namespace" {(k): v}
						namespace: release.namespace
					}
				}
			},
			o,
		][0]
	}]
	// The App's namespace also names things INSIDE a spec (a NetworkPolicy's namespaceSelector, a service's `<name>.<ns>.svc` address), and a
	// rehomed render would leave those pointing at production's namespace: an rc's pods allowed to reach, or configured to call, production's
	// database and services. So the two forms upstream writes are rewritten to the release's namespace, by exact pattern on the object's JSON:
	// the `.<ns>.svc` host suffix and a `kubernetes.io/metadata.name` label value. What is still left in an object is refused in `violations` (`#Stray`):
	// a `namespace` field (an ExternalSecret's secretStoreRef, a parentRef, backendRef or RoleBinding subject) or a `namespaces` list holding the
	// namespace, a `kubernetes.io/metadata.name` matchExpressions with it among its values (either key order), and a short address `<x>.<ns>` followed
	// by `:`, `/` or the end of the string (`svc.ns:8080`, Dapr's `/v1.0/invoke/crud.ns/method/x`). Any other form is not recognised. A render
	// that is not rehomed is not touched.
	let _up = [for o in _up0 {
		if rehome {(#Reref & {in: o, from: app.namespace, to: release.namespace}).out}
		if !rehome {o}
	}]
	// A tenant's release writes no backups (the operator's): its refusal is in `violations`.
	let withBackups = release.backups != _|_ && production && !publisher
	let backupName = "\(release.name)-backup"

	// What the engine changes in upstream's objects, and nothing else.
	// The door (caddy) dials its own Dapr sidecar for every upstream, and Dapr answers its own API paths (metadata, secrets,
	// state, publish, shutdown) before it routes by `dapr-app-id`, so the public door would expose the sidecar's API. Caddy gets
	// a Configuration of its own, the app's plus an allowlist of invocation alone; crud, auth and the rest keep the shared one,
	// which they need as it is.
	let caddyName = "\(release.name)-caddy"
	let caddyConfig = "\(release.name)-caddy-invoke-only"
	let sharedConfig = "\(release.name)-dapr-config"

	// Only when upstream's shared Configuration exists to copy: the door is retargeted exactly when its own is emitted.
	let retarget = len([for o in _up if o.kind == "Configuration" && o.metadata.name == sharedConfig {o}]) > 0

	// The database's base image, where the release pushed one (render.nu's database-base): the primary runs it, and the
	// schema Jobs keep upstream's full image, which carries the app's SQL. So a change to the SQL, or to anything else the
	// full image copies, moves the Jobs' image and leaves the Cluster's: CloudNativePG recreates the instance on any change
	// to `imageName` (PRONTO-615, as PRONTO-537 for Bonk Chess).
	let dbBase = [
		if app.image != _|_ if app.image.pushed != _|_ if app.image.pushed["database-base"] != _|_ {
			"\(release.environment.registry)/\(release.name)-database-base:\(app.image.pushed["database-base"].tag)@\(app.image.pushed["database-base"].digest)"
		},
	]
	// The door reaches each of the app's own services (`services`) through its Dapr sidecar, as upstream's render does for its own
	// (PRONTO_UPSTREAM_<NAME>=localhost:3500): the door's egress admits the sidecar's port and not a service's own, so a door that
	// dials `flagd:8693` itself is refused. Upstream sets the variable only for the ids of its `doors`, which a release fills from
	// the app's cluster.json, so a service the app declares here would have none (PRONTO-1884: aprende's /ofrep answered 502).
	let serviceNames = [for n, _ in release.services {n}]
	// A tenant's namespace is its provisioner's and so are its policies: upstream's Namespace and NetworkPolicies are not written.
	let replaced = {for n in release.replaces {
		"Deployment/\(release.name)-\(n)":              true
		"Service/\(n)":                                  true
		"PersistentVolumeClaim/\(release.name)-\(n)":   true
		"PodDisruptionBudget/\(release.name)-\(n)":     true
		"NetworkPolicy/\(release.name)-\(n)":           true
	}}
	_patched: [for o in _up if !(publisher && (o.kind == "Namespace" || o.kind == "NetworkPolicy")) if replaced["\(o.kind)/\(o.metadata.name)"] == _|_ {
		if !(o.kind == "Deployment" && o.metadata.name == caddyName) {
			[
				if o.kind == "Cluster" if len(dbBase) > 0 {
					{
						for k, v in o if k != "spec" {(k): v}
						spec: {
							for k, v in o.spec if k != "imageName" {(k): v}
							imageName: dbBase[0]
						}
					}
				},
				o,
			][0]
			if o.kind == "Namespace" {
				metadata: labels: "pronto.dev/release": release.name
				if !production {metadata: labels: "pronto.dev/preview": release.preview}
			}
			if o.kind == "Cluster" && withBackups {
				spec: plugins: [{
					name:          "barman-cloud.cloudnative-pg.io"
					isWALArchiver: true
					parameters: barmanObjectName: backupName
				}]
				// The pod's token and the file that trades it, at /projected, which the plugin's container shares.
				if release.backups.google != _|_ if release.backups.google.token != _|_ {
					spec: projectedVolumeTemplate: sources: [
						{serviceAccountToken: {path: "token", audience: release.backups.google.token.audience, expirationSeconds: 3600}},
						{configMap: {name: backupName + "-google", items: [{key: "credentials.json", path: "credentials.json"}]}},
					]
					spec: env: [
						{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/projected/credentials.json"},
						{name: "GOOGLE_CLOUD_PROJECT", value: release.backups.google.token.project},
					]
				}
			}
		}
		if retarget && o.kind == "Deployment" && o.metadata.name == caddyName {
			(#AddUpstreams & {in: (#RetargetDapr & {in: o, config: caddyConfig}).out, names: serviceNames}).out
		}
		if !retarget && o.kind == "Deployment" && o.metadata.name == caddyName {
			(#AddUpstreams & {in: o, names: serviceNames}).out
		}
	}]

	// What it adds.
	_added: list.Concat([
		[for o in _up if o.kind == "Configuration" && o.metadata.name == sharedConfig {
			apiVersion: o.apiVersion
			kind:       "Configuration"
			metadata: {
				name:      caddyConfig
				namespace: o.metadata.namespace
				if o.metadata.labels != _|_ {labels: o.metadata.labels}
			}
			// The app's configuration as it is, but for `api`, built here: its own other fields kept, `allowed` the door's alone.
			spec: {
				if o.spec != _|_ {
					for k, v in o.spec if k != "api" {(k): v}
				}
				api: {
					if o.spec != _|_ if o.spec.api != _|_ {
						for k, v in o.spec.api if k != "allowed" {(k): v}
					}

					// Invoke is allowed and not exploitable: every route to the sidecar sets `dapr-app-id` with `header_up` (the
					// generated Caddyfile), and Dapr resolves the target from that header before it reads a `/v1.0/invoke/<id>/`
					// path, so a client-chosen path is only the method on `crud`. The release's door probes
					// (`door-probes` in release.nu) are the proof: they ask the public door for those paths and fail the release
					// when one reaches the sidecar or another service.
					allowed: [
						{name: "invoke", version: "v1.0", protocol: "http"},
						{name: "invoke", version: "v1.0", protocol: "grpc"},
					]
				}
			}
		}],
		[if !production if release.tenant == _|_ {
			apiVersion: "v1"
			kind:       "ResourceQuota"
			metadata:   {name: "\(release.name)-preview-quota", namespace: release.namespace}
			spec: hard: {
				"limits.cpu":    release.previewYield.quota.cpu
				"limits.memory": release.previewYield.quota.memory
				pods:            "\(release.previewYield.quota.pods)"
			}
		}],
		[if !production if release.tenant == _|_ {
			apiVersion: "v1"
			kind:       "LimitRange"
			metadata:   {name: "\(release.name)-preview-limits", namespace: release.namespace}
			spec: limits: [{
				type:           "Container"
				default:        {cpu: release.previewYield.limits.cpu, memory: release.previewYield.limits.memory}
				defaultRequest: {cpu: release.previewYield.requests.cpu, memory: release.previewYield.requests.memory}
			}]
		}],
		[if release.tenant != _|_ if !publisher {
			apiVersion: "v1"
			kind:       "ResourceQuota"
			metadata:   {name: "\(release.name)-quota", namespace: release.namespace}
			spec: hard: {
				"requests.cpu":         release.tenant.quota.requestsCPU
				"requests.memory":      release.tenant.quota.requestsMemory
				"limits.cpu":           release.tenant.quota.limitsCPU
				"limits.memory":        release.tenant.quota.limitsMemory
				pods:                   release.tenant.quota.pods
				persistentvolumeclaims: release.tenant.quota.pvcs
				"requests.storage":     release.tenant.quota.storage
			}
		}],
		[if release.tenant != _|_ if !publisher {
			apiVersion: "v1"
			kind:       "LimitRange"
			metadata:   {name: "\(release.name)-quota", namespace: release.namespace}
			spec: limits: [{
				type:           "Container"
				default:        {cpu: release.tenant.limitRange.defaultCPU, memory: release.tenant.limitRange.defaultMemory}
				defaultRequest: {cpu: release.tenant.limitRange.defaultRequestCPU, memory: release.tenant.limitRange.defaultRequestMemory}
				max:            {cpu: release.tenant.limitRange.maxCPU, memory: release.tenant.limitRange.maxMemory}
			}]
		}],
		[if release.tenant != _|_ if !publisher if len(release.tenant.egress) > 0 {
			apiVersion: "networking.k8s.io/v1"
			kind:       "NetworkPolicy"
			metadata:   {name: "\(release.name)-tenant-egress", namespace: release.namespace}
			spec: {
				podSelector: {}
				policyTypes: ["Egress"]
				egress:      release.tenant.egress
			}
		}],
		[if release.doorEgress if !publisher {
			apiVersion: "networking.k8s.io/v1"
			kind:       "NetworkPolicy"
			metadata: {
				name:      "\(release.name)-caddy-egress"
				namespace: release.namespace
				labels: {"app.kubernetes.io/name": release.name, "app.kubernetes.io/instance": release.name, "app.kubernetes.io/managed-by": "cue"}
			}
			spec: {
				podSelector: matchLabels: {"app.kubernetes.io/component": "caddy", "app.kubernetes.io/name": release.name}
				policyTypes: ["Egress"]
				egress: [{
					ports: [{port: 443, protocol: "TCP"}]
					to: [{ipBlock: {cidr: "0.0.0.0/0", except: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16"]}}]
				}]
			}
		}],
		// A sign-in broker past the cluster (Node.auth.oidc's ISSUER or INTERNAL, Bonk's id.bonkchess.com): auth fetches its discovery
		// and keys, but upstream's backends policy gives auth no egress past the cluster, so the fetch is refused and Google's start answers
		// 500 (the rc's preview). auth gets TCP 443 to the internet and nothing private, link-local or the metadata
		// address, under the name of production's live policy (PRONTO-6's, made by hand), which this adopts.
		[if release.auth != _|_ if release.auth.oidc != _|_ if !publisher
			if len([for k, _ in release.auth.oidc if k =~ "^OIDC_([A-Z0-9_]*_)?(ISSUER|INTERNAL)$" {k}]) > 0 {
			apiVersion: "networking.k8s.io/v1"
			kind:       "NetworkPolicy"
			metadata: {
				name:      "\(release.name)-auth-oidc-egress"
				namespace: release.namespace
				labels: {"app.kubernetes.io/name": release.name, "app.kubernetes.io/instance": release.name, "app.kubernetes.io/managed-by": "cue"}
			}
			spec: {
				podSelector: matchLabels: {"app.kubernetes.io/component": "auth", "app.kubernetes.io/name": release.name}
				policyTypes: ["Egress"]
				egress: [{
					ports: [{port: 443, protocol: "TCP"}]
					to: [{ipBlock: {cidr: "0.0.0.0/0", except: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16"]}}]
				}]
			}
		}],
		[if withBackups {
			apiVersion: "barmancloud.cnpg.io/v1"
			kind:       "ObjectStore"
			metadata:   {name: backupName, namespace: release.namespace}
			spec: {
				configuration: {
					if release.backups.google == _|_ {
						destinationPath: "s3://\(release.backups.bucket)/\(release.backups.path)"
						endpointURL:     release.backups.endpoint
						s3Credentials: {
							accessKeyId:     {name: release.backups.credentials, key: release.backups.keys.accessKeyId}
							secretAccessKey: {name: release.backups.credentials, key: release.backups.keys.secretAccessKey}
						}
					}
					if release.backups.google != _|_ {
						destinationPath: "gs://\(release.backups.bucket)/\(release.backups.path)"
						// Without `googleCredentials` barman-cloud refuses the store ("no credentials defined") and is not told it is Google's. With
						// `gkeEnvironment` and no key the plugin leaves the environment alone, so the pod's own GOOGLE_APPLICATION_CREDENTIALS is what signs in.
						if release.backups.google.keyless == _|_ {
							googleCredentials: applicationCredentials: {name: release.backups.credentials, key: release.backups.keys.applicationCredentials}
						}
						if release.backups.google.keyless != _|_ {
							googleCredentials: gkeEnvironment: true
						}
					}
					// With `gzip` on, fixed for every store: no app picks another compression.
					if release.backups.gzip {
						data: compression: "gzip"
						wal: compression:  "gzip"
					}
				}
				retentionPolicy: release.backups.retention
				// The API server adds logLevel: info, so it is stated: a store written without it differs from the live one.
				if release.backups.gzip {
					instanceSidecarConfiguration: {retentionPolicyIntervalSeconds: #BackupsCleaningSeconds, logLevel: "info"}
				}
			}
		}],
		// The workload identity's credential file of a keyless store, which the Cluster's projected volume carries beside the token.
		[if withBackups if release.backups.google != _|_ if release.backups.google.token != _|_ {
			apiVersion: "v1"
			kind:       "ConfigMap"
			metadata:   {name: backupName + "-google", namespace: release.namespace, labels: {"app.kubernetes.io/name": release.name, "app.kubernetes.io/managed-by": "cue"}}
			data: "credentials.json": json.Marshal({
				type:               "external_account"
				audience:           "//iam.googleapis.com/\(release.backups.google.token.provider)"
				subject_token_type: "urn:ietf:params:oauth:token-type:jwt"
				token_url:          "https://sts.googleapis.com/v1/token"
				credential_source: file: "/projected/token"
				service_account_impersonation_url: "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/\(release.backups.google.token.serviceAccount):generateAccessToken"
			})
		}],
		[if withBackups {
			apiVersion: "postgresql.cnpg.io/v1"
			kind:       "ScheduledBackup"
			metadata:   {name: "\(release.name)-nightly", namespace: release.namespace}
			spec: {
				schedule:             release.backups.schedule
				backupOwnerReference: "self"
				method:               "plugin"
				cluster: name:             "\(release.name)-db"
				pluginConfiguration: name: "barman-cloud.cloudnative-pg.io"
			}
		}],
	])

	// What each of the database's logins needs: a generated password, and the Secret the operator and a service read.
	_logins: [if release.database != _|_ for l, _ in release.database.logins for o in (#LoginObjects & {"release": release, login: l}).out {o}]

	// Then the tunings of the release: replicas, the database's settings, the containers' resources, over everything
	// above (a Deployment or the Cluster, whoever added it).
	// The app's own services, the blob plane and the metrics export: Deployments, Services, a clock's Deployment and what they read.
	_services: [for o in (#ServiceObjects & {"release": release, "app": app}).out if !(publisher && o.kind == "NetworkPolicy") {o}]

	// The managed roles a tenant's Cluster is rendered with (#TuneClusterOwner), which its initdb waits for. A database login's own role follows later, with its Secret.
	_managedRoles: [for o in _with if o.kind == "Cluster" if release._publisher if o.spec.managed != _|_ if o.spec.managed.roles != _|_ for r in (#TuneClusterOwner & {in: o, "release": release}).out.spec.managed.roles {r.name}]

	_pre:  list.Concat([_patched, _added])
	// The Job that replays `replaysAfterMigrate`: upstream's initdb Job, renamed, with the replay loop as its script (#PostMigrateJob). None where the list is empty.
	_postMigrate: [for o in _pre if len(release.replaysAfterMigrate) > 0 if o.kind == "Job" && o.metadata.name == "\(release.name)-initdb" {(#PostMigrateJob & {in: o, "release": release}).out}]
	_with: list.Concat([_pre, _services, _postMigrate])
	_all:  list.Concat([[for o in _with {(#Tune & {in: o, "release": release, "roles": _managedRoles}).out}], _logins])

	// The images a pod template or a database names.
	_images: list.Concat([
		[for o in _all if o.kind == "Deployment" || o.kind == "Job" for c in o.spec.template.spec.containers {c.image}],
		[for o in _all if o.kind == "Deployment" || o.kind == "Job" if o.spec.template.spec.initContainers != _|_ for c in o.spec.template.spec.initContainers {c.image}],
		[for o in _all if o.kind == "CronJob" for c in o.spec.jobTemplate.spec.template.spec.containers {c.image}],
		[for o in _all if o.kind == "Cluster" if o.spec.imageName != _|_ {o.spec.imageName}],
	])

	// What of upstream's objects still names the App's namespace after the rewrite (`#Stray`). Over upstream's objects, as `rehome` left them, not the engine's
	// own (which name the release's); and apart from `violations`, as cue 0.16 does not evaluate `#Stray` of the engine's finished objects there.
	_strays: [if rehome for o in _up if o.kind != "Namespace" let st = (#Stray & {in: o, ns: app.namespace}) for why in st.out {"\(o.kind)/\(o.metadata.name) names the App's namespace \(app.namespace) in its spec (\(why)), not \(release.namespace)"}]
	// crud's connections against the database's: crudPool in each crud pod a rollout runs, the rolling update's surge pod
	// (maxSurge 25%, rounded up) counted with them, against three quarters of max_connections, the rest being electric's, auth's and
	// everything else's. The replicas are the rendered crud Deployment's, so a preview counts as production; one where it renders
	// none, and the app's own max_connections or upstream's 200 where it is unset.
	_crudReplicas: [for o in _all if o.kind == "Deployment" && o.metadata.name == "\(release.name)-crud" if o.spec.replicas != _|_ {o.spec.replicas}, 1]
	_hasCrud:      len([for o in _all if o.kind == "Deployment" && o.metadata.name == "\(release.name)-crud" for c in o.spec.template.spec.containers if c.name == "crud" {c}]) > 0
	let _maxOf     = [if release.database != _|_ for k, v in release.database.parameters if k == "max_connections" {v}]
	let _maxDigits = [for v in _maxOf if regexp.Match("^([0-9]+)$", v) {strconv.Atoi(v)}]
	_crudMax:      [if len(_maxDigits) > 0 {_maxDigits[0]}, 200]
	// Why a render is refused: every entry says which object and what.
	violations: list.Concat([
		[if app.name != _|_ if app.name != release.name {"the app is named \(app.name), the release \(release.name)"}],
		// (the App's namespace is the release's, or, from upstream 1.29, its name, which `rehome` moved to the release's)
		[if app.namespace != _|_ if app.namespace != release.namespace if app.namespace != app.name {"the app's namespace is \(app.namespace), the release's \(release.namespace)"}],
		[for o in _all if o.kind != "Namespace" if o.metadata.namespace == _|_ {"\(o.kind)/\(o.metadata.name) has no namespace"}],
		[for o in _all if o.kind != "Namespace" if o.metadata.namespace != _|_ if o.metadata.namespace != release.namespace {
			"\(o.kind)/\(o.metadata.name) is in namespace \(o.metadata.namespace), not \(release.namespace)"
		}],
		[for o in _all if o.kind == "Namespace" if o.metadata.name != release.namespace {
			"Namespace/\(o.metadata.name) is not the release's namespace \(release.namespace)"
		}],
		// A rehomed render that still names the App's namespace (production's, for an rc or a tenant) in a spec: refused, never pointed at production.
		_strays,
		[for o in _all if list.Contains(#ClusterScoped, o.kind) {"\(o.kind)/\(o.metadata.name) is cluster scoped"}],
		// A volume claim is served for one thing only: the lake writer's `<app>-lake` of an app that runs events (upstream's other claims, redis's and an unreplaced rclone-s3's, need
		// storage no node operator serves). A tenant's publisher writes none (#PublisherKinds).
		[for o in _all if !list.Contains(release.operators.served, "\(o.apiVersion)/\(o.kind)") if !(o.kind == "PersistentVolumeClaim" && o.apiVersion == "v1" && app.events != _|_ && o.metadata.name == "\(release.name)-lake") {
			"\(o.apiVersion) \(o.kind)/\(o.metadata.name) is not served by the node's operators (\(release.operators.dapr) dapr, \(release.operators.cnpg) cnpg, \(release.operators.externalSecrets) external-secrets, \(release.operators.envoyGateway) envoy-gateway)"
		}],
		[for n in release.replaysAfterMigrate if !list.Contains(release.replays, n) {
			"replaysAfterMigrate names \(n), which is not one of the app's raw migrations"
		}],
		[if len(release.replaysAfterMigrate) > 0 if len(_postMigrate) == 0 {
			"replaysAfterMigrate names raw migrations, but the render has no \(release.name)-initdb Job to make the postmigrate Job from"
		}],
		[for o in _all if o.kind == "Job" if !list.Contains(release.jobOrder, strings.TrimPrefix(o.metadata.name, "\(release.name)-")) {
			"Job/\(o.metadata.name) is not in jobOrder (\(strings.Join(release.jobOrder, ", ")))"
		}],
		[for o in _all if o.kind == "Gateway" for l in o.spec.listeners if l.hostname != release.host {
			"Gateway/\(o.metadata.name) listens for \(l.hostname), not the release's host \(release.host)"
		}],
		[for n, _ in release.scale if n == "\(release.name)-electric" {
			"scale names \(n), a single writer: Electric holds one replication slot and advisory lock per database, so more than one pod needs per-pod slots and sticky routing, which upstream does not render"
		}],
		[if release.database != _|_ for l, _ in release.database.logins if list.Contains(["postgres", "streaming_replica", "electric", "authenticator"], l) {
			"database.logins names \(l), a role of upstream's own"
		}],
		[for o in _logins if len([for u in _pre if u.kind == o.kind && u.metadata.name == o.metadata.name {u}]) > 0 {
			"database.logins would emit \(o.kind)/\(o.metadata.name), which the render already has"
		}],
		[if len(release.quiesce.deployments) > 0 if release.quiesce.when == _|_ {
			"quiesce names deployments but no `when`, the command that says quiesce, skip or busy"
		}],
		[for n in release.quiesce.deployments if len([for o in _with if o.kind == "Deployment" if o.metadata.name == n {o}]) == 0 {
			"quiesce names \(n), which is no Deployment of the render (\(strings.Join([for o in _with if o.kind == "Deployment" {o.metadata.name}], ", ")))"
		}],
		[for n in release.quiesce.deployments for o in _all if o.kind == "Deployment" && o.metadata.name == n if o.spec.replicas == _|_ {
			"quiesce names \(n), which renders no spec.replicas (set scale or replicas), so nothing says how many pods come back"
		}],
		[for n in release.quiesce.deployments if n == "\(release.name)-electric" || n == "\(release.name)-metrics-export" {
			"quiesce names \(n), which the release keeps running: Electric holds the replication slot and the metrics export is not a writer"
		}],
		[for n, _ in release.scale if len([for o in _with if o.kind == "Deployment" if o.metadata.name == n {o}]) == 0 {
			"scale names \(n), which is no Deployment of the render (\(strings.Join([for o in _with if o.kind == "Deployment" {o.metadata.name}], ", ")))"
		}],
		[for n, _ in release.containerResources if n != "postgres" if len([for o in _with if o.kind == "Deployment" for c in o.spec.template.spec.containers if c.name == n {c}]) == 0 {
			"containerResources names \(n), which is no container of the render's Deployments (or postgres)"
		}],
		[for n, _ in release.previewYield.containers if len([for o in _with if o.kind == "Deployment" for c in o.spec.template.spec.containers if c.name == n {c}]) == 0 {
			"previewYield.containers names \(n), which is no container of the render's Deployments"
		}],
		// one daprd per pod, and the sidecar's CPU is taken from the Deployment's one container's name: a Deployment of several containers has none to name
		[for n, o in release.previewYield.containers if o.sidecar != _|_ if o.sidecar.cpu != _|_ for d in _all if d.kind == "Deployment" for c in d.spec.template.spec.containers if c.name == n if len(d.spec.template.spec.containers) > 1 {
			"previewYield.containers.\(n).sidecar.cpu: \(d.metadata.name) has more than one container, so its sidecar CPU cannot be set per container"
		}],
		[if publisher if len(release.componentEnv) > 0 {
			"a tenant's release sets no componentEnv: it is for the app's own release"
		}],
		[for n, _ in release.componentEnv if release.services[n] != _|_ {
			"componentEnv names \(n), a service of the release's own: its environment is services.\(n).env"
		}],
		[for n, _ in release.componentEnv if release.services[n] == _|_ if len([for o in _pre if o.kind == "Deployment" for c in o.spec.template.spec.containers if c.name == n {c}]) == 0 {
			"componentEnv names \(n), which is no container of upstream's Deployments"
		}],
		[for n, _ in release.componentEnv for o in _pre if o.kind == "Deployment" for c in o.spec.template.spec.containers if c.name == n if c.envFrom != _|_ {
			"componentEnv names \(n), whose environment comes from envFrom: its names cannot be checked"
		}],
		[for n, vars in release.componentEnv for o in _pre if o.kind == "Deployment" for c in o.spec.template.spec.containers if c.name == n if c.env != _|_ for e in c.env if vars[e.name] != _|_ {
			"componentEnv.\(n) names \(e.name), which \(o.metadata.name) already sets: componentEnv adds variables, never replaces one"
		}],
		[if release.componentEnv["auth"] != _|_ for v, _ in release.componentEnv["auth"] if strings.HasPrefix(v, "OIDC_") {
			"componentEnv.auth names \(v): an OIDC_ setting is auth.oidc's, whose clients render.nu registers"
		}],
		[for n, vars in release.componentEnv if n == "crud" if vars["PGRST_DB_POOL"] != _|_ {
			"componentEnv.crud names PGRST_DB_POOL: the pool is crudPool's"
		}],
		[if release.database != _|_ for k, v in release.database.parameters if k == "max_connections" if !regexp.Match("^([0-9]+)$", v) {
			"database.parameters.max_connections is \(v): the engine reads a whole number"
		}],
		[if release.database != _|_ if release.database.primaryLease != _|_ let p = release.database.primaryLease if p.leaseDurationSeconds <= p.renewDeadlineSeconds || p.renewDeadlineSeconds*5 <= p.retryPeriodSeconds*6 {
			"database.primaryLease \(p.leaseDurationSeconds), \(p.renewDeadlineSeconds) and \(p.retryPeriodSeconds) s: CloudNativePG needs leaseDurationSeconds > renewDeadlineSeconds > 1.2 x retryPeriodSeconds"
		}],
		[if _hasCrud let r = _crudReplicas[0] let surge = div(r+3, 4) let total = r + surge if release.crudPool * total * 4 > _crudMax[0] * 3 {
			"crudPool \(release.crudPool) x \(total) crud pods (\(r) and \(surge) in a rollout) exceeds three quarters of max_connections (\(_crudMax[0]))"
		}],
		// The probes' final numbers (PRONTO-4900): a readiness timeout at or over its period is two probes at once. Refused unless upstream's own probe is so and has not been changed here.
		[if release.probes.enabled for o in _with if o.kind == "Deployment" for c in o.spec.template.spec.containers if c.readinessProbe != _|_
			let mine = [if c.name != _|_ if release.containerProbes[c.name] != _|_ if release.containerProbes[c.name].readiness != _|_ {release.containerProbes[c.name].readiness}, {}][0]
			let final = (#TuneProbe & {in: c.readinessProbe, def: release.probes.readiness, own: mine, podGrace: 0}).out
			let upT = [if c.readinessProbe.timeoutSeconds != _|_ {c.readinessProbe.timeoutSeconds}, -1][0]
			let upP = [if c.readinessProbe.periodSeconds != _|_ {c.readinessProbe.periodSeconds}, -1][0]
			if final.timeoutSeconds >= final.periodSeconds
			if !(final.timeoutSeconds == upT && final.periodSeconds == upP) {
			"\(o.metadata.name): container \(c.name)'s readiness timeout \(final.timeoutSeconds) is not below its period \(final.periodSeconds): a slow answer would be two probes at once"
		}],
		// containerProbes does something or is refused: probes on, a container of the render, a probe it has, one handler.
		// probes' numbers are read only with probes on: a number set while it is off would be ignored in silence.
		[if !release.probes.enabled if release.probes.readiness != #ProbesDefault.readiness || release.probes.liveness != #ProbesDefault.liveness {
			"probes.readiness and probes.liveness tune probes the engine leaves as upstream renders them: set probes.enabled: true"
		}],
		[if !release.probes.enabled if len(release.containerProbes) > 0 {
			"containerProbes tunes probes the engine leaves as upstream renders them: set probes.enabled: true"
		}],
		[for n, _ in release.containerProbes if len([for u in _with if u.kind == "Deployment" for uc in u.spec.template.spec.containers if uc.name == n {uc}]) == 0 {
			"containerProbes names \(n), which is no container of the render's Deployments"
		}],
		[for n, cp in release.containerProbes if cp.readiness != _|_ if len([for u in _with if u.kind == "Deployment" for uc in u.spec.template.spec.containers if uc.name == n if uc.readinessProbe != _|_ {uc}]) == 0 if len([for u in _with if u.kind == "Deployment" for uc in u.spec.template.spec.containers if uc.name == n {uc}]) > 0 {
			"containerProbes.\(n).readiness tunes a readiness probe that container \(n) does not have"
		}],
		[for n, cp in release.containerProbes if cp.liveness != _|_ if cp.liveness.httpGet != _|_ && cp.liveness.tcpSocket != _|_ {
			"containerProbes.\(n).liveness names httpGet and tcpSocket: one handler"
		}],
		[for n, cp in release.containerProbes if cp.liveness != _|_ if cp.liveness.httpGet != _|_ || cp.liveness.tcpSocket != _|_
			let has = [for u in _with if u.kind == "Deployment" for uc in u.spec.template.spec.containers if uc.name == n if uc.livenessProbe != _|_ {uc}]
			if len(has) > 0
			if !(cp.liveness.httpGet != _|_ && len([for uc in has if uc.livenessProbe.tcpSocket != _|_ {uc}]) == len(has)) {
			"containerProbes.\(n).liveness names a handler, but container \(n) has a liveness probe already: only an httpGet may replace a tcpSocket one"
		}],
		[for n, cp in release.containerProbes if cp.liveness != _|_ if cp.liveness.httpGet == _|_ && cp.liveness.tcpSocket == _|_
			if len([for u in _with if u.kind == "Deployment" for uc in u.spec.template.spec.containers if uc.name == n {uc}]) > 0
			if len([for u in _with if u.kind == "Deployment" for uc in u.spec.template.spec.containers if uc.name == n if uc.livenessProbe != _|_ {uc}]) == 0 {
			"containerProbes.\(n).liveness tunes a liveness probe that container \(n) does not have: name its handler (httpGet or tcpSocket)"
		}],
		[if release.database == _|_ if release.containerResources["postgres"] != _|_ {
			"containerResources.postgres needs `database` to be set, even as {}"
		}],
		[if release.database != _|_ if len(release.database.logins) > 0 if app.externalSecrets != _|_ if app.externalSecrets.enabled {
			"database.logins generate their passwords in the namespace, which the app's externalSecrets store does not do yet"
		}],
		// What a tenant's release (a namespace's publisher) may not write or ask (PRONTO-740 S2).
		[if publisher if release.database != _|_ for l, v in release.database.logins for r in v.inRoles if list.Contains(#TenantRefusedRoles, r) {
			"database.logins.\(l) is a member of \(r), which a tenant's database never is (#TenantRefusedRoles)"
		}],
		// PRONTO-2066: the database's owner is a managed role of the same name, so no other role of the Cluster (electric, authenticator, a token role) may be the app's name.
		[if publisher for o in _with if o.kind == "Cluster" if o.spec.managed != _|_ if o.spec.managed.roles != _|_ for r in o.spec.managed.roles for n in list.Concat([[r.name], [if r.inRoles != _|_ for t in r.inRoles {t}]]) if n == release.name {
			"a tenant named \(release.name) is the name of a role of the database (\(n)): the database's owner is a role of the app's name"
		}],
		[if publisher if len(dbBase) == 0 for o in _all if o.kind == "Cluster" {"Cluster/\(o.metadata.name) has no approved database base pushed: a tenant's Cluster runs the engine's approved image (#TenantDatabaseImages), copied to its own registry path"}],
		[if publisher if !production {"a tenant's release (\(release.namespace)) is never a preview"}],
		[if publisher if release.backups != _|_ {"a tenant's release writes no backups: database.backup and backups are the operator's"}],
		[if publisher if len(release.tenant.egress) > 0 {"a tenant's release writes no NetworkPolicy: tenant.egress is its namespace's provisioner's"}],
		[if publisher for n, s in release.services if s.clock != _|_ {"a tenant's service \(n) sets clock, which a tenant's release does not get: it was a CronJob its publisher may not write, and as a standing pod it is not allowed to a tenant until the operator decides it"}],
		[if publisher if release.blobs != _|_ {"a tenant's release runs no blob plane: it signs in to Google as the operator's account"}],
		[if publisher if release.metricsExport != _|_ {"a tenant's release runs no metrics export: it signs in to Google as the operator's account"}],
		[if publisher if app.externalSecrets != _|_ if app.externalSecrets.enabled {"a tenant's release reads no ClusterSecretStore: the app's externalSecrets must be off"}],
		// PRONTO-2146: a tenant's ExternalSecret reads no store (#TenantExternalSecret); tenant.nu's check-objects and the `-engine-externalsecrets` policy hold the same list.
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ for k in #TenantExternalSecret.noStore if o.spec[k] != _|_ {
			"ExternalSecret/\(o.metadata.name) sets spec.\(k), which names a store: a tenant's ExternalSecret reads none (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ for k, _ in o.spec if !list.Contains(#TenantExternalSecret.spec, k) if !list.Contains(#TenantExternalSecret.noStore, k) {
			"ExternalSecret/\(o.metadata.name) sets spec.\(k), which a tenant's ExternalSecret may not (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ for k in #TenantExternalSecret.emptyLists if o.spec[k] != _|_ if len(o.spec[k]) > 0 {
			"ExternalSecret/\(o.metadata.name) sets spec.\(k), a lookup in a store: a tenant's ExternalSecret reads none (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom for k, _ in e if !list.Contains(#TenantExternalSecret.dataFrom, k) {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)] sets \(k), which a tenant's ExternalSecret may not (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom if e.sourceRef == _|_ {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)] has no sourceRef.generatorRef (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom if e.sourceRef != _|_ for k, _ in e.sourceRef if !list.Contains(#TenantExternalSecret.sourceRef, k) {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)].sourceRef sets \(k), a store: a tenant's ExternalSecret draws from a generator alone (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom if e.sourceRef != _|_ if e.sourceRef.generatorRef == _|_ {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)].sourceRef has no generatorRef (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom if e.sourceRef != _|_ if e.sourceRef.generatorRef != _|_ for k, _ in e.sourceRef.generatorRef if !list.Contains(#TenantExternalSecret.generatorRef, k) {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)].sourceRef.generatorRef sets \(k), which a tenant's ExternalSecret may not (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom if e.sourceRef != _|_ if e.sourceRef.generatorRef != _|_ if e.sourceRef.generatorRef.kind == _|_ {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)] draws from a generator with no kind (#TenantExternalSecret.generatorKinds)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom if e.sourceRef != _|_ if e.sourceRef.generatorRef != _|_ if e.sourceRef.generatorRef.kind != _|_ if !list.Contains(#TenantExternalSecret.generatorKinds, e.sourceRef.generatorRef.kind) {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)] draws from a generator of kind \(e.sourceRef.generatorRef.kind), which is no Password (#TenantExternalSecret.generatorKinds)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.dataFrom != _|_ for i, e in o.spec.dataFrom if e.sourceRef != _|_ if e.sourceRef.generatorRef != _|_ if e.sourceRef.generatorRef.apiVersion != _|_ if e.sourceRef.generatorRef.apiVersion != #TenantExternalSecret.generatorAPIVersion {
			"ExternalSecret/\(o.metadata.name) spec.dataFrom[\(i)] draws from a generator of \(e.sourceRef.generatorRef.apiVersion), not \(#TenantExternalSecret.generatorAPIVersion) (#TenantExternalSecret)"
		}],
		// PRONTO-2147: the Secret an ExternalSecret writes (#TenantExternalSecret)
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.target != _|_ if o.spec.target.name != _|_ if o.spec.target.name != o.metadata.name {
			"ExternalSecret/\(o.metadata.name) sets spec.target.name \(o.spec.target.name), which is not its own name: a tenant's ExternalSecret writes the Secret of its own name (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.target != _|_ if o.spec.target.creationPolicy != _|_ if !list.Contains(#TenantExternalSecret.creationPolicies, o.spec.target.creationPolicy) {
			"ExternalSecret/\(o.metadata.name) sets spec.target.creationPolicy \(o.spec.target.creationPolicy): a tenant's ExternalSecret creates its Secret as its Owner alone (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" for x in #TenantExternalSecret.superuserSuffixes if strings.HasSuffix(o.metadata.name, x) {
			"ExternalSecret/\(o.metadata.name) writes a Secret that holds a database's superuser password (#TenantGuardedSecretSuffixes)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if strings.HasSuffix(o.metadata.name, #TenantExternalSecret.dbSecretSuffix) if o.metadata.name != "\(release.name)\(#TenantExternalSecret.dbSecretSuffix)" {
			"ExternalSecret/\(o.metadata.name) writes a database Secret that is not \(release.name)\(#TenantExternalSecret.dbSecretSuffix): a tenant's database is the release's own (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if strings.HasSuffix(o.metadata.name, #TenantExternalSecret.dbSecretSuffix) if o.spec != _|_ if o.spec.target != _|_ if o.spec.target.template != _|_ if o.spec.target.template.templateFrom != _|_ {
			"ExternalSecret/\(o.metadata.name) sets spec.target.template.templateFrom on a database Secret (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if strings.HasSuffix(o.metadata.name, #TenantExternalSecret.dbSecretSuffix) if o.spec != _|_ if o.spec.target != _|_ if o.spec.target.template != _|_ if o.spec.target.template.data != _|_ for k, _ in o.spec.target.template.data if !list.Contains(#TenantExternalSecret.dbSecretKeys, k) {
			"ExternalSecret/\(o.metadata.name) sets spec.target.template.data.\(k) on a database Secret, which holds only username and password (#TenantExternalSecret)"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if strings.HasSuffix(o.metadata.name, #TenantExternalSecret.dbSecretSuffix) if o.spec != _|_ if o.spec.target != _|_ if o.spec.target.template != _|_ if o.spec.target.template.data != _|_ if o.spec.target.template.data.password != _|_ if o.spec.target.template.data.password !~ #TenantExternalSecret.dbSecretPassword {
			"ExternalSecret/\(o.metadata.name) sets a database Secret's password that is no reference to a generated key, but a value of its own (#TenantExternalSecret)"
		}],
		// a Password generator of upstream's shape (#TenantExternalSecret.passwordKeys)
		[if publisher for o in _all if o.kind == "Password" if o.spec != _|_ for k, _ in o.spec if !list.Contains(#TenantExternalSecret.passwordKeys, k) {
			"Password/\(o.metadata.name) sets spec.\(k), which a tenant's generator may not (#TenantExternalSecret.passwordKeys)"
		}],
		[if publisher for o in _all if o.kind == "Password" if o.spec != _|_ if o.spec.length != _|_ if o.spec.length < #TenantExternalSecret.passwordMinLength || o.spec.length > #TenantExternalSecret.passwordMaxLength {
			"Password/\(o.metadata.name) sets spec.length outside \(#TenantExternalSecret.passwordMinLength) to \(#TenantExternalSecret.passwordMaxLength) (#TenantExternalSecret.passwordMinLength)"
		}],
		// an ExternalSecret's template is no token controller's (the Secret type and annotations a tenant's ExternalSecret may not set)
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.target != _|_ if o.spec.target.template != _|_ if o.spec.target.template.type != _|_ if o.spec.target.template.type == #TenantExternalSecret.tokenType {
			"ExternalSecret/\(o.metadata.name) targets a service account token Secret"
		}],
		[if publisher for o in _all if o.kind == "ExternalSecret" if o.spec != _|_ if o.spec.target != _|_ if o.spec.target.template != _|_ if o.spec.target.template.metadata != _|_ if o.spec.target.template.metadata.annotations != _|_ for k, _ in o.spec.target.template.metadata.annotations if strings.HasPrefix(k, #TenantExternalSecret.tokenAnnotationPrefix) {
			"ExternalSecret/\(o.metadata.name) names a service account in a kubernetes.io/service-account.* annotation: the token controller would fill it"
		}],
		[if publisher for o in _all if o.kind == "Password" if o.spec != _|_ if o.spec.symbols != _|_ if o.spec.symbols != 0 {
			"Password/\(o.metadata.name) sets spec.symbols, which a tenant's generator has none of (#TenantExternalSecret)"
		}],
		// a plain Secret of a guarded name is the same write by another route
		[if publisher for o in _all if o.kind == "Secret" for x in #TenantGuardedSecretSuffixes if strings.HasSuffix(o.metadata.name, x) {
			"Secret/\(o.metadata.name) is a name that holds a database's superuser password: a tenant's release writes no such Secret (#TenantGuardedSecretSuffixes)"
		}],
		[if publisher for o in _all if !list.Contains(#PublisherKinds, "\(o.apiVersion)/\(o.kind)") {
			"\(o.kind)/\(o.metadata.name) is not a kind a tenant's publisher writes (#PublisherKinds)"
		}],
		// A retire entry that names an object this release renders would delete it after the release applied it (a CronJob of a clock, its only clock).
		[for r in release.retire for o in _all if o.kind == r.kind && o.metadata.name == r.name {
			"retire names \(r.kind)/\(r.name), which this release renders: it would delete it after applying it"
		}],
		[if publisher for r in release.retire if list.Contains(#TenantNoRetire, r.kind) {
			"retire names \(r.kind)/\(r.name), which a tenant's publisher may not delete"
		}],
		[if publisher for o in _all if o.kind == "Gateway" for l in o.spec.listeners if l.port != 80 || l.protocol != "HTTP" {
			"Gateway/\(o.metadata.name) listens on \(l.port)/\(l.protocol); a tenant's gateway listens on 80/HTTP alone"
		}],
		[if publisher if release.origin != "https://\(release.host)" {"a tenant's origin is https://\(release.host), not \(release.origin)"}],
		// `jail`, `google` and `egress` of a service are Studio's builder's alone (PRONTO-1882): they weaken the pod (a user namespace, an
		// unmasked /proc, AppArmor and seccomp off), hand it a Google identity and open the network past the mesh, which a tenant's app
		// must never ask. Here, with the engine's other refusals, so the objects themselves are refused, not only a whole release. A
		// tenant's release (a game named studio included) never has them.
		[for n, s in release.services if s.jail || s.google != _|_ || len(s.egress) > 0 if publisher || release.name != "studio" || n != "builder" {
			"service \(n) of \(release.name) sets jail, google or egress, which only Studio's builder (app studio, service builder) may (PRONTO-1882)"
		}],
		[if publisher if len(release.replaces) > 0 {"a tenant's release replaces none of upstream's workloads: replaces is for the app's own release"}],
		[for n in release.replaces if len([for o in _services if o.kind == "Deployment" && o.metadata.name == "\(release.name)-\(n)" {o}]) == 0 {
			"replaces names \(n), but services and blobs emit no Deployment/\(release.name)-\(n) to take its place"
		}],
		// what an app's services may not be
		[for i, o in _services for j, p in _services if j > i if o.kind == p.kind && o.metadata.name == p.metadata.name {
			"services, blobs and metricsExport would emit \(o.kind)/\(o.metadata.name) twice"
		}],
		[for o in _services if len([for u in _pre if u.kind == o.kind && u.metadata.name == o.metadata.name {u}]) > 0 {
			"services, blobs or metricsExport would emit \(o.kind)/\(o.metadata.name), which the render already has"
		}],
		// PRONTO-2058: CloudNativePG owns a Service `<cluster>-r`, `-ro`, `-rw` and `-any` for each Cluster, which the render does not hold, so the rule above cannot see them (`-any` is off by default, but the
		// operator checks the name on every pass and stops reconciling when a Service of that name is not its own: v1.30.1, internal/controller/cluster_create.go). A service's Service is named `<name>` alone, so the names
		// that collide are those four; a Deployment, `<app>-<name>`, is another kind, and `db` or `x-db` collides with nothing. `db` is safe only while no service but Studio's builder may set `google`, which renders
		// ServiceAccount `<app>-<name>`, and CloudNativePG makes the ServiceAccount `<app>-db`.
		[for c in _pre if c.kind == "Cluster" for o in _services if o.kind == "Service" for x in ["r", "ro", "rw", "any"] if o.metadata.name == "\(c.metadata.name)-\(x)" {
			"services, blobs or metricsExport would emit Service/\(o.metadata.name), which CloudNativePG makes for cluster \(c.metadata.name) (its -\(x) Service): name the service otherwise"
		}],
		[for n, s in release.services if s.database != _|_ if release.database == _|_ || release.database.logins[s.database.login] == _|_ {
			"services.\(n).database names the login \(s.database.login), which database.logins does not declare"
		}],
		[for n, s in release.services for cm, _ in s.seed if len([for _, c in s.files if c == cm {c}]) == 0 {
			"services.\(n).seed names the ConfigMap \(cm), which no directory of its files reads"
		}],
		[for n, s in release.services for v, _ in s.secrets if s.env[v] != _|_ {
			"services.\(n).env and secrets both name \(v)"
		}],
		[for n, s in release.services if s.database != _|_ if s.env[s.database.env] != _|_ {
			"services.\(n).env names \(s.database.env), which its database login fills"
		}],
		[for n, s in release.services if s.clock != _|_ if len("\(release.name)-\(n)-clock") > 52 {
			"services.\(n).clock would be the Deployment \(release.name)-\(n)-clock, whose name stays within 52 characters, the limit the CronJob's pods had"
		}],
		[for n, _ in release.scale for sn, sv in release.services if sv.clock != _|_ if n == "\(release.name)-\(sn)-clock" {
			"scale names \(n), a clock: it is one pod, and two would poke at once (PRONTO-3841)"
		}],
		[for n, _ in release.scale if n == "\(release.name)-metrics-export" {
			"scale names \(n), a single writer: two collectors would write the same series"
		}],
		[if release.metricsExport != _|_ for n, s in release.services if s.metrics != _|_ for o in _all if o.kind == "Deployment" && o.metadata.name == "\(release.name)-\(n)" if o.spec.replicas > 1 {
			"metricsExport scrapes services.\(n) through its Service, which mixes the counters of its pods: it must run one (scale names it)"
		}],
		[for n, s in release.services for v, _ in s.secrets if s.database != _|_ if s.database.env == v {
			"services.\(n).secrets names \(v), which its database login fills"
		}],
		[for n, s in release.services for cm, _ in s.seed if cm == "pronto-release" || len([for o in _all if o.kind == "ConfigMap" && o.metadata.name == cm {o}]) > 0 {
			"services.\(n).seed names the ConfigMap \(cm), which the release writes itself"
		}],
		[if release.metricsExport != _|_ if len([for _, s in release.services if s.metrics != _|_ {s}]) == 0 {
			"metricsExport needs a service with `metrics` to scrape"
		}],
		[for i in _images if publisher || !list.Contains(#External, i) if !strings.HasPrefix(i, release.environment.registry+"/") {
			"image \(i) is not in \(release.environment.registry)"
		}],
		[for i in _images if !strings.Contains(i, "@sha256:") {"image \(i) is not pinned by digest"}],
		_quotaViolations,
		cpuAsk,
		scAsk,
	])

	// A preview's ResourceQuota refuses a pod over it at admission, which a release finds out as a rollout that never finishes. So the render holds the same sum: the CPU and
	// memory limits of every Deployment's containers x its replicas, one sidecar limit (the pod's dapr.io/sidecar-*-limit) per replica, and each database instance's limits (the
	// Cluster's, else the LimitRange's default), against the quota, and the pod count. Not counted: Jobs and init containers, which run briefly and one after another.
	let _quotaOn = release.preview != "" && release.tenant == _|_
	let _q = release.previewYield
	let _deployPods = [if _quotaOn for o in _all if o.kind == "Deployment" {
		let r = [if o.spec.replicas != _|_ {o.spec.replicas}, 1][0]
		let ann = [if o.spec.template.metadata != _|_ if o.spec.template.metadata.annotations != _|_ {o.spec.template.metadata.annotations}, {}][0]
		let sc = [if ann["dapr.io/enabled"] != _|_ if ann["dapr.io/enabled"] == "true" {ann}]
		// a meshed Deployment's daprd: the CPU the pod itself asks the injector for, the Deployment's dapr.io/sidecar-cpu-limit (#TuneDeployment fills it from the
		// container's `sidecar.cpu` in previewYield.containers (PRONTO-3784), else the preview's), and the preview's where the pod names none
		let sidecars = [for a in sc {cpu: (#Millis & {in: [if a["dapr.io/sidecar-cpu-limit"] != _|_ {a["dapr.io/sidecar-cpu-limit"]}, _q.sidecar.cpu][0]}).out}]
		let cs = [for c in o.spec.template.spec.containers {
			// the container's own CPU in previewYield.containers, where the render names one (PRONTO-3784), else the preview's for every container
			cpu: (#Millis & {in: [if c.resources != _|_ if c.resources.limits != _|_ if c.resources.limits.cpu != _|_ {c.resources.limits.cpu},
				if c.name != _|_ if _q.containers[c.name] != _|_ if _q.containers[c.name].limits != _|_ if _q.containers[c.name].limits.cpu != _|_ {_q.containers[c.name].limits.cpu},
				_q.limits.cpu][0]}).out
			mem: (#Bytes & {in: [if c.resources != _|_ if c.resources.limits != _|_ if c.resources.limits.memory != _|_ {c.resources.limits.memory}, _q.limits.memory][0]}).out
		}]
		pods: r
		cpu:  r * (list.Sum([for c in cs {c.cpu}]) + list.Sum([for a in sidecars {a.cpu}]))
		mem:  r * (list.Sum([for c in cs {c.mem}]) + list.Sum([for a in sc {(#Bytes & {in: [if a["dapr.io/sidecar-memory-limit"] != _|_ {a["dapr.io/sidecar-memory-limit"]}, _q.sidecar.memory][0]}).out}]))
	}]
	let _dbPods = [if _quotaOn for o in _all if o.kind == "Cluster" {
		let lm = [if o.spec.resources != _|_ if o.spec.resources.limits != _|_ {o.spec.resources.limits}, {}][0]
		pods: o.spec.instances
		cpu:  o.spec.instances * (#Millis & {in: [if lm.cpu != _|_ {lm.cpu}, _q.limits.cpu][0]}).out
		mem:  o.spec.instances * (#Bytes & {in: [if lm.memory != _|_ {lm.memory}, _q.limits.memory][0]}).out
	}]
	let _sumCPU = list.Sum([for p in list.Concat([_deployPods, _dbPods]) {p.cpu}])
	let _sumMem = list.Sum([for p in list.Concat([_deployPods, _dbPods]) {p.mem}])
	let _sumPods = list.Sum([for p in list.Concat([_deployPods, _dbPods]) {p.pods}])
	let _quotaCPU = (#Millis & {in: _q.quota.cpu}).out
	let _quotaMem = (#Bytes & {in: _q.quota.memory}).out
	// What previewYield.containers asks for: Kubernetes refuses a pod whose CPU request is over its limit, so an override asking one is refused here, the request and the
	// limit both as #YieldResources takes them (the override's, else the preview's). A daprd sidecar asks its `dapr.io/sidecar-cpu-request` and takes previewYield.containers'
	// `sidecar.cpu` for its limit, so a sidecar under its own request is refused too. Each is one string per container that asks over its limit, and both are
	// part of `violations`.
	cpuAsk: [for n, o in _q.containers
		let rq = (#Millis & {in: [if o.requests != _|_ if o.requests.cpu != _|_ {o.requests.cpu}, _q.requests.cpu][0]}).out
		let lm = (#Millis & {in: [if o.limits != _|_ if o.limits.cpu != _|_ {o.limits.cpu}, _q.limits.cpu][0]}).out
		if rq > lm {"previewYield.containers.\(n) requests \(rq)m of CPU, over its limit \(lm)m"}]
	scAsk: [for n, o in _q.containers
		let lm = (#Millis & {in: [if o.sidecar != _|_ if o.sidecar.cpu != _|_ {o.sidecar.cpu}, _q.sidecar.cpu][0]}).out
		let rq = (#Millis & {in: _q.sidecar.requests.cpu}).out
		if lm < rq {"previewYield.containers.\(n).sidecar.cpu: its sidecar limits at \(lm)m, under the \(rq)m it requests"}]
	_quotaViolations: [
		if _quotaOn if _sumCPU > _quotaCPU {"the preview's pods' CPU limits sum to \(_sumCPU)m, over its quota's \(_quotaCPU)m (previewYield.quota.cpu \(_q.quota.cpu))"},
		if _quotaOn if _sumMem > _quotaMem {"the preview's pods' memory limits sum to \(div(_sumMem, 1048576))Mi, over its quota's \(div(_quotaMem, 1048576))Mi (previewYield.quota.memory \(_q.quota.memory))"},
		if _quotaOn if _sumPods > _q.quota.pods {"the preview runs \(_sumPods) pods, over its quota's \(_q.quota.pods) (previewYield.quota.pods)"},
	]
	// what the guard summed, for the tests and for a release's log
	quotaSums: {cpuMillis: _sumCPU, memoryMi: div(_sumMem, 1048576), pods: _sumPods}

	// The objects: refused whole while `violations` is not empty.
	_gate:   "" & strings.Join(violations, "; ")
	objects: [for o in _all {o, if len(_gate) >= 0 {}}]
	// The Jobs, in the order they run.
	jobs: [for j in release.jobOrder for o in _all if o.kind == "Job" if o.metadata.name == "\(release.name)-\(j)" {o.metadata.name}]
}

// #Reref: an object with the references to namespace `from` that upstream writes in a spec moved to `to`: the `.<from>.svc` suffix of a
// service address and the value of a `kubernetes.io/metadata.name` label. Exact patterns only, on the object's compact JSON. The JSON round trip
// makes a rehomed object concrete: its defaults are fixed, and its hidden and optional fields are dropped.
#Reref: {
	in:   _
	from: string
	to:   string
	let j = json.Marshal(in)
	let k = "\"kubernetes.io/metadata.name\":\""
	out: json.Unmarshal(strings.Replace(strings.Replace(j, ".\(from).svc", ".\(to).svc", -1), "\(k)\(from)\"", "\(k)\(to)\"", -1))
}

// #Stray: why an object still names namespace `ns` in its spec, one entry for each form: an address `.<ns>.svc`, a `kubernetes.io/metadata.name`
// label value, a `namespace` field or a `namespaces` list holding it, a `matchExpressions` item `In` on the label with it among its values (any order of its
// fields; a `NotIn`, or another label of the same value, is no reference), and a short in-cluster address `<host>.<ns>` where `<host>` is one lowercase DNS
// label that starts a string, a URL's host (after `/` or `@`) and `<ns>` ends at `:`, `/` or the string's end (`crud.ns:8080`, `http://crud.ns/x`, Dapr's `/v1.0/invoke/crud.ns/method/x`).
// So a fully qualified host (`x.svc.cluster.local`, `ghcr.io/...`: images are not read) is no short address; but a public URL of two labels whose last is the namespace
// (`https://cdn.app/x` for a namespace `app`) cannot be told from an in-cluster one, and is refused: a tenant named like a TLD keeps its external URLs fully qualified or unnamed.
// Not recognised, and so not refused: uppercase, a space or a newline in the address.
// (An object's own `metadata.namespace` was moved before this, so a `namespace` field is a reference to another object's.)
#Stray: {
	in: _
	ns: string
	_j:   json.Marshal(in)
	_q:   regexp.QuoteMeta(ns)
	_key: "\"key\":\"kubernetes\\.io/metadata\\.name\""
	_op:  "\"operator\":\"In\""
	_vals: "\"values\":\\[[^\\]]*\"\(_q)\""
	// one matchExpressions item with that key, operator In and the namespace among its values, in any order of the three
	_expr: "\\{[^{}]*" + strings.Join([for p in [[_key, _op, _vals], [_key, _vals, _op], [_op, _key, _vals], [_op, _vals, _key], [_vals, _key, _op], [_vals, _op, _key]] {strings.Join(p, "[^{}]*")}], "[^{}]*|\\{[^{}]*") + "[^{}]*\\}"
	// the images name registries (`ghcr.io/..`), which no namespace is
	_noImages: regexp.ReplaceAll("\"(image|imageName)\":\"[^\"]*\"", _j, "\"$1\":\"\"")
	out: [
		if strings.Contains(_j, ".\(ns).svc") {"a .\(ns).svc address"},
		if strings.Contains(_j, "\"kubernetes.io/metadata.name\":\"\(ns)\"") {"a kubernetes.io/metadata.name label value"},
		if strings.Contains(_j, "\"namespace\":\"\(ns)\"") {"a namespace field"},
		if regexp.Match("\"namespaces\":\\[[^\\]]*\"\(_q)\"", _j) {"a namespaces list"},
		if regexp.Match(_expr, _j) {"a matchExpressions In on kubernetes.io/metadata.name"},
		if regexp.Match("([\"/@])[a-z0-9-]+\\.\(_q)([:/\"])", _noImages) {"a short address ending in .\(ns)"},
	]
}

// A Deployment with its pod template's `dapr.io/config` annotation set to `config`, whatever it was.
#RetargetDapr: {
	in:     _
	config: string
	// missing metadata or annotations are added; a Deployment with no spec or template is passed on as it is, for the API server to refuse
	out: {
		for k, v in in if k != "spec" {(k): v}
		if in.spec != _|_ {
			spec: {
				for k, v in in.spec if k != "template" {(k): v}
				if in.spec.template != _|_ {
					template: {
						for k, v in in.spec.template if k != "metadata" {(k): v}
						metadata: {
							if in.spec.template.metadata != _|_ {
								for k, v in in.spec.template.metadata if k != "annotations" {(k): v}
							}
							annotations: {
								if in.spec.template.metadata != _|_ if in.spec.template.metadata.annotations != _|_ {
									for k, v in in.spec.template.metadata.annotations if k != "dapr.io/config" {(k): v}
								}
								"dapr.io/config": config
							}
						}
					}
				}
			}
		}
	}
}

// A door Deployment whose `caddy` container has `PRONTO_UPSTREAM_<NAME>=localhost:3500` (the Dapr sidecar) for each of `names`
// that its environment does not already name: one already there is left as it is. A Deployment with no spec, pod template or
// containers is passed on as it is, for the API server to refuse.
#AddUpstreams: {
	in:    _
	names: [...string]
	out: {
		for k, v in in if k != "spec" {(k): v}
		if in.spec != _|_ {
			spec: {
				for k, v in in.spec if k != "template" {(k): v}
				if in.spec.template != _|_ {
					template: {
						for k, v in in.spec.template if k != "spec" {(k): v}
						if in.spec.template.spec != _|_ {
							spec: {
								for k, v in in.spec.template.spec if k != "containers" {(k): v}
								if in.spec.template.spec.containers != _|_ {
									containers: [for c in in.spec.template.spec.containers {
										if c.name != "caddy" {c}
										if c.name == "caddy" {
											let have = [if c.env != _|_ for e in c.env {e.name}]
											let add = [for n in names for var in ["PRONTO_UPSTREAM_\(strings.ToUpper(strings.Replace(n, "-", "_", -1)))"] if !list.Contains(have, var) {name: var, value: "localhost:3500"}]
											// PRONTO-669: the door's Caddyfile binds to loopback unless PRONTO_DOOR_BIND says otherwise (doorguard), and a pod
											// bound to loopback is unreachable for its Service, its probes and the gateway. The pod's door listens on every
											// interface, whatever upstream's Deployment carries, so any value it has is replaced.
											for k, v in c if k != "env" {(k): v}
											env: list.Concat([[if c.env != _|_ for e in c.env if e.name != "PRONTO_DOOR_BIND" {e}], add, [{name: "PRONTO_DOOR_BIND", value: "0.0.0.0"}]])
										}
									}]
								}
							}
						}
					}
				}
			}
		}
	}
}

// What a login's password and Secret are, as upstream makes the database roles' own: a Password generator and an
// ExternalSecret that renames its value into a basic-auth Secret, with the URL a service reads beside it.
#LoginObjects: {
	release: #Release
	login:   string
	let dashed = strings.Replace(login, "_", "-", -1)
	let generator = "\(release.name)-\(dashed)-password"
	let key = "\(strings.ToUpper(login))_PASSWORD"
	let labels = {"app.kubernetes.io/name": release.name, "app.kubernetes.io/instance": release.name, "app.kubernetes.io/managed-by": "cue"}
	out: [{
		apiVersion: "generators.external-secrets.io/v1alpha1"
		kind:       "Password"
		metadata:   {name: generator, namespace: release.namespace, "labels": labels}
		spec:       {length: 32, digits: 8, symbols: 0, noUpper: false, allowRepeat: true}
	}, {
		apiVersion: "external-secrets.io/v1beta1"
		kind:       "ExternalSecret"
		metadata:   {name: "\(release.name)-\(dashed)-db", namespace: release.namespace, "labels": labels}
		spec: {
			refreshInterval: "0"
			target: {
				name:           "\(release.name)-\(dashed)-db"
				creationPolicy: "Owner"
				template: {
					type: "kubernetes.io/basic-auth"
					data: {
						username: login
						password: "{{ .\(key) }}"
						url:      "postgres://\(login):{{ .\(key) }}@database:5432/\(release.name)?sslmode=disable"
					}
				}
			}
			dataFrom: [{
				sourceRef: generatorRef: {apiVersion: "generators.external-secrets.io/v1alpha1", kind: "Password", name: generator}
				rewrite: [{regexp: {source: "password", target: key}}]
			}]
		}
	}]
}

// What the release's services, blob plane and metrics export are as objects, by the shapes upstream's own Deployments have:
// in the mesh (a Dapr sidecar under the app's shared Configuration), reached by name, a policy of the services' own. `app`
// is upstream's ReleaseSpec, read for the pushed images (`image.pushed`) and the shared resources.
#ServiceObjects: {
	release: #Release
	app:     {...}
	let ns = release.namespace
	let appLabels = {"app.kubernetes.io/name": release.name, "app.kubernetes.io/instance": release.name, "app.kubernetes.io/managed-by": "cue"}
	let selects = {component: string, out: {"app.kubernetes.io/name": release.name, "app.kubernetes.io/component": component}}
	let origin = release.origin
	let netpol = [if app.networkPolicy != _|_ if app.networkPolicy.enabled != _|_ {app.networkPolicy.enabled}, true][0]
	let podResources = [if app.resources != _|_ {app.resources}, {requests: {cpu: "50m", memory: "64Mi"}, limits: {cpu: "500m", memory: "256Mi"}}][0]
	let blobsPorts = {rcloneS3: 3900, imgproxy: 8081}

	// The image the build pushed for `svc`: by digest, which the render refuses to go without.
	let imageOf = {
		svc: string
		let ref = [
			if app.image != _|_ if app.image.pushed != _|_ if app.image.pushed[svc] != _|_ {":\(app.image.pushed[svc].tag)@\(app.image.pushed[svc].digest)"},
			if app.image != _|_ if app.image.tag != _|_ {":\(app.image.tag)"},
			":latest",
		]
		out: "\(release.environment.registry)/\(release.name)-\(svc)\(ref[0])"
	}

	// Every pod joins the mesh, as upstream's do: its sidecar under the shared Configuration.
	let sidecar = {
		id:   string
		port: int
		out: {
			"dapr.io/enabled":                 "true"
			"dapr.io/app-id":                  id
			"dapr.io/app-port":                "\(port)"
			"dapr.io/config":                  "\(release.name)-dapr-config"
			"dapr.io/enable-metrics":          "true"
			"dapr.io/metrics-port":            "9090"
		}
	}

	// A Google identity with no key: the projected token of the pod's service account, traded at the workload identity.
	let credentials = {
		provider:       string
		serviceAccount: string
		out: {
			type:               "external_account"
			audience:           "//iam.googleapis.com/\(provider)"
			subject_token_type: "urn:ietf:params:oauth:token-type:jwt"
			token_url:          "https://sts.googleapis.com/v1/token"
			credential_source: file: "/var/run/secrets/gcp/token"
			service_account_impersonation_url: "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/\(serviceAccount):generateAccessToken"
		}
	}

	let serviceObjs = [for n, s in release.services for o in list.Concat([
		[{
			apiVersion: "apps/v1"
			kind:       "Deployment"
			metadata:   {name: "\(release.name)-\(n)", namespace: ns, labels: appLabels & {"app.kubernetes.io/component": n}}
			spec: {
				replicas: 1
				if s.singleWriter {strategy: type: "Recreate"}
				selector: matchLabels: (selects & {component: n}).out
				template: {
					metadata: {
						labels:      appLabels & {"app.kubernetes.io/component": n}
						annotations: (sidecar & {id: n, port: s.port}).out
						if s.metrics != _|_ {
							annotations: {
								"prometheus.io/scrape": "true"
								"prometheus.io/port":   "\(s.metrics.port)"
								"prometheus.io/path":   s.metrics.path
							}
						}
					}
					spec: {
						// A Service's links would give AUTH_PORT=tcp://... to a pod that reads AUTH_PORT as its port.
						enableServiceLinks: false
						if !s.kubeToken {automountServiceAccountToken: false}
						if s.google != _|_ {serviceAccountName: "\(release.name)-\(n)"}
						if s.jail {
							hostUsers: false
							securityContext: {
								appArmorProfile: type: "Unconfined"
								seccompProfile: type:  "Unconfined"
							}
						}
						containers: [{
							name: n
							if s.jail {securityContext: procMount: "Unmasked"}
							image:           (imageOf & {svc: n}).out
							imagePullPolicy: release.environment.imagePullPolicy
							ports: [{name: "http", containerPort: s.port}, if s.metrics != _|_ if s.metrics.port != s.port {{name: "metrics", containerPort: s.metrics.port}}]
							env: list.Concat([
								[for k, v in s.env if k != "ORIGIN" {name: k, value: v}],
								[
									{name: "PORT", value: "\(s.port)"},
									{name: "ORIGIN", value: [if s.env["ORIGIN"] != _|_ {s.env["ORIGIN"]}, origin][0]},
									{name: "SERVICE_JWT", valueFrom: secretKeyRef: {name: "\(release.name)-service-token", key: "SERVICE_JWT"}},
									for k, v in s.secrets {name: k, valueFrom: secretKeyRef: {name: v, key: k}},
									if s.database != _|_ {{name: s.database.env, valueFrom: secretKeyRef: {name: "\(release.name)-\(strings.Replace(s.database.login, "_", "-", -1))-db", key: "url"}}},
									// Deno's spans, to the node's Jaeger.
									{name: "OTEL_DENO", value: "true"},
									{name: "OTEL_SERVICE_NAME", value: n},
									{name: "OTEL_EXPORTER_OTLP_ENDPOINT", value: "http://jaeger.observability.svc.cluster.local:4318"},
								],
							])
							startupProbe:   {tcpSocket: port: s.port, periodSeconds: 2, failureThreshold: 60}
							readinessProbe: {
								periodSeconds: 5
								if s.health != _|_ {httpGet: {path: s.health, port: s.port}}
								if s.health == _|_ {tcpSocket: port: s.port}
							}
							"resources":    podResources
							if len(s.files) > 0 || len(s.scratch) > 0 || s.google != _|_ || s.clusterCa != _|_ {
								volumeMounts: list.Concat([
									[for dir, cm in s.files {name: "files-\(cm)", mountPath: dir, readOnly: true}],
									[for dir, _ in s.scratch {name: "scratch-\(strings.SliceRunes(hex.Encode(sha256.Sum256(dir)), 0, 12))", mountPath: dir}],
									[if s.google != _|_ {{name: "google-token", mountPath: "/var/run/secrets/gcp", readOnly: true}}],
									[if s.clusterCa != _|_ {{name: "cluster-ca", mountPath: s.clusterCa, readOnly: true}}],
								])
							}
						}]
						if len(s.files) > 0 || len(s.scratch) > 0 || s.google != _|_ || s.clusterCa != _|_ {
							volumes: list.Concat([
								// one volume a ConfigMap, whatever directories read it
								[for cm, _ in {for _, c in s.files {(c): true}} {name: "files-\(cm)", configMap: "name": cm}],
								[for dir, size in s.scratch {name: "scratch-\(strings.SliceRunes(hex.Encode(sha256.Sum256(dir)), 0, 12))", emptyDir: sizeLimit: size}],
								[if s.clusterCa != _|_ {{name: "cluster-ca", configMap: "name": "kube-root-ca.crt"}}],
								[if s.google != _|_ {{name: "google-token", projected: sources: [{serviceAccountToken: {path: "token", audience: s.google.audience, expirationSeconds: 3600}}]}}],
							])
						}
					}
				}
			}
		}, {
			apiVersion: "v1"
			kind:       "Service"
			metadata:   {name: n, namespace: ns, labels: appLabels & {"app.kubernetes.io/component": n}}
			spec: {
				type:     "ClusterIP"
				selector: (selects & {component: n}).out
				ports:    [{name: "http", port: s.port, targetPort: s.port, protocol: "TCP"}, if s.metrics != _|_ if s.metrics.port != s.port {{name: "metrics", port: s.metrics.port, targetPort: s.metrics.port, protocol: "TCP"}}]
			}
		}],
		// The service's own account, whose token the pod trades for its Google identity.
		[if s.google != _|_ {
			apiVersion: "v1"
			kind:       "ServiceAccount"
			metadata:   {name: "\(release.name)-\(n)", namespace: ns, labels: appLabels & {"app.kubernetes.io/component": n}}
		}],
		// The service's own egress past the services' policy: policies add up.
		[if netpol if len(s.egress) > 0 {
			apiVersion: "networking.k8s.io/v1"
			kind:       "NetworkPolicy"
			metadata:   {name: "\(release.name)-\(n)-egress", namespace: ns, labels: appLabels}
			spec: {
				podSelector: matchLabels: (selects & {component: n}).out
				policyTypes: ["Egress"]
				egress: [for e in s.egress {
					to: [
						if e.cidr != _|_ {{ipBlock: {cidr: e.cidr, if len(e.except) > 0 {except: e.except}}}},
						if e.namespace != _|_ {{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": e.namespace, podSelector: matchLabels: e.podLabels}},
					]
					ports: [{port: e.port, protocol: "TCP"}]
				}]
			}
		}],
		// The clock as a CronJob (`clock.deployment` off): a pod that POSTs to the service's path with the service role's token each schedule, as the engine rendered it before PRONTO-3841.
		[if s.clock != _|_ if !s.clock.deployment {
			apiVersion: "batch/v1"
			kind:       "CronJob"
			metadata:   {name: "\(release.name)-\(n)-clock", namespace: ns, labels: appLabels & {"app.kubernetes.io/component": "\(n)-clock"}}
			spec: {
				schedule:                   s.clock.schedule
				timeZone:                   "Etc/UTC"
				concurrencyPolicy:          "Forbid"
				startingDeadlineSeconds:    50
				successfulJobsHistoryLimit: 1
				failedJobsHistoryLimit:     3
				jobTemplate: spec: {
					backoffLimit:            0
					activeDeadlineSeconds:   60
					ttlSecondsAfterFinished: 600
					template: {
						// It carries the app's name label, which the services' network policy admits on their ports.
						metadata: labels: appLabels & {"app.kubernetes.io/component": "\(n)-clock"}
						spec: {
							restartPolicy:      "Never"
							enableServiceLinks: false
							containers: [{
								name:  "poke"
								image: #External[1]
								env:   [{name: "SERVICE_JWT", valueFrom: secretKeyRef: {name: "\(release.name)-service-token", key: "SERVICE_JWT"}}]
								// A new pod's address reaches the network policies a few seconds after it starts (k3s's
								// kube-router refuses it until then): it waits, up to 30s, for the service to take a connection,
								// then pokes once.
								command: ["sh", "-c", """
									u=http://\(n).\(ns).svc.cluster.local:\(s.port)
									for i in $(seq 10); do [ "$(curl -s -o /dev/null -m 1 -w '%{http_code}' "$u/")" != 000 ] && break; sleep 2; done
									exec curl -fsS -m 50 -X POST -H "Authorization: Bearer $SERVICE_JWT" "$u$1?caller=k8s-cronjob"
									""", "clock", s.clock.path]
								resources: limits: {cpu: "100m", memory: "32Mi"}
							}]
						}
					}
				}
			}
		}],
		// The clock as a Deployment (`clock.deployment` on): one pod that POSTs to the service's path with the service role's token at each tick (PRONTO-3841).
		[if s.clock != _|_ if s.clock.deployment {
			let sched = s.clock.schedule
			let seconds = [if sched == "* * * * *" {60}, strconv.Atoi(strings.TrimPrefix(strings.Split(sched, " ")[0], "*/")) * 60][0]
			apiVersion: "apps/v1"
			kind:       "Deployment"
			metadata:   {name: "\(release.name)-\(n)-clock", namespace: ns, labels: appLabels & {"app.kubernetes.io/component": "\(n)-clock"}}
			spec: {
				// One pod, and the old one gone before the new starts: no two pokes at once, a release included.
				replicas: 1
				strategy: type: "Recreate"
				selector: matchLabels: (selects & {component: "\(n)-clock"}).out
				template: {
					// It carries the app's name label, which the services' network policy admits on their ports. No Dapr annotation: a bare pod that dials the Service.
					metadata: labels: appLabels & {"app.kubernetes.io/component": "\(n)-clock"}
					spec: {
						enableServiceLinks:           false
						automountServiceAccountToken: false
						// TERM stops the loop and a poke in flight (the trap below); a quiesce waits for the pod to be gone.
						terminationGracePeriodSeconds: 5
						containers: [{
							name:  "poke"
							image: #External[1]
							// A new pod's address reaches the network policies a few seconds after it starts (k3s's kube-router refuses it
							// until then): it waits once, up to 30s, for the service to take a connection. Then each tick: sleep to the next
							// multiple of the interval (UTC, so a tick that ran long, or a restart, skips the ticks it missed), read the token
							// again (the Secret's file is refreshed by the kubelet: a rotated key reaches the loop without a restart), poke once.
							command: ["sh", "-c", """
								trap 'kill $p 2>/dev/null; exit 0' TERM INT
								u=http://\(n).\(ns).svc.cluster.local:\(s.port)
								for i in $(seq 10); do [ "$(curl -s -o /dev/null -m 1 -w '%{http_code}' "$u/")" != 000 ] && break; sleep 2; done
								while :; do
								  sleep $(($2 - $(date +%s) % $2)) &
								  p=$!; wait $p
								  curl -fsS -m 50 -o /dev/null -X POST -H "Authorization: Bearer $(cat /var/run/clock/SERVICE_JWT)" "$u$1?caller=k8s-cronjob" &
								  p=$!; wait $p || echo "clock: the poke of $1 failed"
								done
								""", "clock", s.clock.path, "\(seconds)"]
							// Small requests so it is not a BestEffort pod (the limits are the CronJob's).
							resources: {requests: {cpu: "5m", memory: "8Mi"}, limits: {cpu: "100m", memory: "32Mi"}}
							volumeMounts: [{name: "service-token", mountPath: "/var/run/clock", readOnly: true}]
						}]
						volumes: [{name: "service-token", secret: secretName: "\(release.name)-service-token"}]
					}
				}
			}
		}],
		// The service's own reach of the database: a policy of its own, since policies add up.
		[if netpol if s.database != _|_ {
			apiVersion: "networking.k8s.io/v1"
			kind:       "NetworkPolicy"
			metadata:   {name: "\(release.name)-\(n)-database-egress", namespace: ns, labels: appLabels}
			spec: {
				podSelector: matchLabels: (selects & {component: n}).out
				policyTypes: ["Egress"]
				egress: [{
					to:    [{podSelector: matchLabels: "cnpg.io/cluster": "\(release.name)-db"}]
					ports: [{port: 5432, protocol: "TCP"}]
				}]
			}
		}],
	]) {o}]

	// The blob plane: rclone over the bucket, and imgproxy over rclone (on the cluster network, not through the mesh, whose
	// invoke path would be part of what the S3 client signs).
	let blobsObjs = [if release.blobs != _|_ {
		let x = release.blobs
		let blobsName = "\(release.name)-blobs"
		let cred = (credentials & {provider: x.provider, serviceAccount: x.serviceAccount}).out
		let rcloneLabels = appLabels & {"app.kubernetes.io/component": "rclone-s3"}
		let imgproxyLabels = appLabels & {"app.kubernetes.io/component": "imgproxy"}
		[{
			apiVersion: "v1"
			kind:       "ServiceAccount"
			metadata:   {name: blobsName, namespace: ns, labels: rcloneLabels}
		}, {
			apiVersion: "v1"
			kind:       "ConfigMap"
			metadata:   {name: blobsName, namespace: ns, labels: rcloneLabels}
			data: "credentials.json": json.Marshal(cred)
		}, {
			apiVersion: "apps/v1"
			kind:       "Deployment"
			metadata:   {name: "\(release.name)-rclone-s3", namespace: ns, labels: rcloneLabels}
			spec: {
				replicas: 1
				selector: matchLabels: (selects & {component: "rclone-s3"}).out
				template: {
					metadata: {
						labels:      rcloneLabels
						annotations: (sidecar & {id: "rclone-s3", port: blobsPorts.rcloneS3}).out
						// A changed credential rolls the pods.
						annotations: "pronto.dev/config": hex.Encode(sha256.Sum256(json.Marshal(cred)))
					}
					spec: {
						serviceAccountName: blobsName
						enableServiceLinks: false
						containers: [{
							name:            "rclone-s3"
							image:           (imageOf & {svc: "rclone-s3"}).out
							imagePullPolicy: release.environment.imagePullPolicy
							command:         ["rclone"]
							args:            ["serve", "s3", "--addr=0.0.0.0:\(blobsPorts.rcloneS3)", "--vfs-cache-mode=off", "objects:"]
							ports: [{name: "http", containerPort: blobsPorts.rcloneS3}]
							// mecha's blob plane over the bucket: a combine remote names its root mecha-objects, and the pod's
							// service account reaches it with no key.
							env: [
								{name: "RCLONE_CONFIG_OBJECTS_TYPE", value: "combine"},
								{name: "RCLONE_CONFIG_OBJECTS_UPSTREAMS", value: "mecha-objects=gcs:\(x.bucket)"},
								{name: "RCLONE_CONFIG_GCS_TYPE", value: "google cloud storage"},
								{name: "RCLONE_CONFIG_GCS_ENV_AUTH", value: "true"},
								{name: "RCLONE_CONFIG_GCS_BUCKET_POLICY_ONLY", value: "true"},
								{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/etc/gcp/credentials.json"},
							]
							startupProbe: {tcpSocket: port: blobsPorts.rcloneS3, periodSeconds: 2, failureThreshold: 60}
							"resources":  podResources
							volumeMounts: [
								{name: "credentials", mountPath: "/etc/gcp", readOnly: true},
								{name: "token", mountPath: "/var/run/secrets/gcp", readOnly: true},
							]
						}]
						volumes: [
							{name: "credentials", configMap: "name": blobsName},
							{name: "token", projected: sources: [{serviceAccountToken: {path: "token", audience: x.audience, expirationSeconds: 3600}}]},
						]
					}
				}
			}
		}, {
			apiVersion: "v1"
			kind:       "Service"
			metadata:   {name: "rclone-s3", namespace: ns, labels: rcloneLabels}
			spec: {
				type:     "ClusterIP"
				selector: (selects & {component: "rclone-s3"}).out
				ports:    [{name: "http", port: blobsPorts.rcloneS3, targetPort: blobsPorts.rcloneS3, protocol: "TCP"}]
			}
		}, {
			apiVersion: "apps/v1"
			kind:       "Deployment"
			metadata:   {name: "\(release.name)-imgproxy", namespace: ns, labels: imgproxyLabels}
			spec: {
				replicas: 1
				selector: matchLabels: (selects & {component: "imgproxy"}).out
				template: {
					metadata: {
						labels:      imgproxyLabels
						annotations: (sidecar & {id: "imgproxy", port: blobsPorts.imgproxy}).out
					}
					spec: {
						enableServiceLinks: false
						containers: [{
							name:            "imgproxy"
							image:           (imageOf & {svc: "imgproxy"}).out
							imagePullPolicy: release.environment.imagePullPolicy
							ports: [{name: "http", containerPort: blobsPorts.imgproxy}]
							// As the app's compose: mecha's presets alone, no key signs a URL.
							env: [
								{name: "IMGPROXY_USE_S3", value: "true"},
								{name: "IMGPROXY_S3_ENDPOINT", value: "http://rclone-s3.\(ns).svc.cluster.local:\(blobsPorts.rcloneS3)"},
								// The store takes any key pair; imgproxy's S3 client insists on one.
								{name: "AWS_ACCESS_KEY_ID", value: "GK000000000000000000000000"},
								{name: "AWS_SECRET_ACCESS_KEY", value: "0000000000000000000000000000000000000000000000000000000000000000"},
								{name: "AWS_REGION", value: "rclone"},
								{name: "IMGPROXY_BIND", value: ":\(blobsPorts.imgproxy)"},
								{name: "IMGPROXY_MAX_SRC_RESOLUTION", value: "50"},
								// The store and Google's photo host, as mecha's #ImgproxySources.
								{name: "IMGPROXY_ALLOWED_SOURCES", value: "s3://mecha-objects/,https://lh3.googleusercontent.com/"},
								{name: "IMGPROXY_ONLY_PRESETS", value: "true"},
								{name: "IMGPROXY_PRESETS", value: "thumb=rs:fill:128:128/f:webp,avatar=rs:fill:256:256/f:webp,picture=rs:fit:1024:1024/f:webp"},
								{name: "IMGPROXY_MAX_RESULT_DIMENSION", value: "1024"},
								{name: "IMGPROXY_SET_CANONICAL_HEADER", value: "false"},
								{name: "IMGPROXY_CACHE_CONTROL_PASSTHROUGH", value: "true"},
							]
							startupProbe: {tcpSocket: port: blobsPorts.imgproxy, periodSeconds: 2, failureThreshold: 60}
							"resources":  podResources
						}]
					}
				}
			}
		}, {
			apiVersion: "v1"
			kind:       "Service"
			metadata:   {name: "imgproxy", namespace: ns, labels: imgproxyLabels}
			spec: {
				type:     "ClusterIP"
				selector: (selects & {component: "imgproxy"}).out
				ports:    [{name: "http", port: blobsPorts.imgproxy, targetPort: blobsPorts.imgproxy, protocol: "TCP"}]
			}
		}]
	}]

	// The metrics export: an OpenTelemetry collector scraping each service's metrics port through its Service and writing to
	// Managed Service for Prometheus, signed in through workload identity.
	let exportObjs = [if release.metricsExport != _|_ {
		let x = release.metricsExport
		let exportName = "\(release.name)-metrics-export"
		let labels = appLabels & {"app.kubernetes.io/component": "metrics-export"}
		let cred = (credentials & {provider: x.provider, serviceAccount: x.serviceAccount}).out
		let config = {
			receivers: prometheus: config: scrape_configs: [for sn, s in release.services if s.metrics != _|_ {
				job_name:        sn
				scrape_interval: x.interval
				metrics_path:    s.metrics.path
				static_configs:  [{targets: ["\(sn).\(ns).svc.cluster.local:\(s.metrics.port)"]}]
			}]
			processors: {
				resource: attributes: [
					{key: "cloud.region", value: x.location, action: "upsert"},
					{key: "k8s.cluster.name", value: x.cluster, action: "upsert"},
					{key: "k8s.namespace.name", value: ns, action: "upsert"},
				]
				batch: {}
			}
			exporters: googlemanagedprometheus: project: x.project
			service: pipelines: metrics: {
				receivers:  ["prometheus"]
				processors: ["resource", "batch"]
				exporters:  ["googlemanagedprometheus"]
			}
		}
		[{
			apiVersion: "v1"
			kind:       "ServiceAccount"
			metadata:   {name: exportName, namespace: ns, "labels": labels}
		}, {
			apiVersion: "v1"
			kind:       "ConfigMap"
			metadata:   {name: exportName, namespace: ns, "labels": labels}
			data: {
				"config.yaml":      yaml.Marshal(config)
				"credentials.json": json.Marshal(cred)
			}
		}, {
			apiVersion: "apps/v1"
			kind:       "Deployment"
			metadata:   {name: exportName, namespace: ns, "labels": labels}
			spec: {
				// one collector: two would write the same series
				replicas: 1
				strategy: type:        "Recreate"
				selector: matchLabels: (selects & {component: "metrics-export"}).out
				template: {
					metadata: {
						"labels": labels
						// A changed config rolls the collector.
						annotations: "pronto.dev/config": hex.Encode(sha256.Sum256(yaml.Marshal(config) + json.Marshal(cred)))
					}
					spec: {
						serviceAccountName: exportName
						enableServiceLinks: false
						containers: [{
							name:        "otelcol"
							image:       #External[0]
							args:        ["--config=/etc/otelcol/config.yaml"]
							env:         [{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/etc/otelcol/credentials.json"}]
							"resources": podResources
							volumeMounts: [
								{name: "config", mountPath: "/etc/otelcol", readOnly: true},
								{name: "token", mountPath: "/var/run/secrets/gcp", readOnly: true},
							]
						}]
						volumes: [
							{name: "config", configMap: "name": exportName},
							{name: "token", projected: sources: [{serviceAccountToken: {path: "token", audience: x.audience, expirationSeconds: 3600}}]},
						]
					}
				}
			}
		}]
	}]

	// What each takes and reaches: the door's requests on its port and the mesh's, the node's metrics scrapers on the metrics
	// ports, the mesh, Jaeger, and the internet on 443 (a broker). The backends' policy of upstream's holds the cluster's own.
	let components = list.Concat([[for n, _ in release.services {n}], [if release.blobs != _|_ for c in ["rclone-s3", "imgproxy"] {c}]])
	let metricPorts = [for _, s in release.services if s.metrics != _|_ {port: s.metrics.port, protocol: "TCP"}]
	let policyObjs = [if netpol if len(components) > 0 {
		apiVersion: "networking.k8s.io/v1"
		kind:       "NetworkPolicy"
		metadata:   {name: "\(release.name)-services-netpol", namespace: ns, labels: appLabels}
		spec: {
			podSelector: matchExpressions: [{key: "app.kubernetes.io/component", operator: "In", values: components}]
			policyTypes: ["Ingress", "Egress"]
			ingress: list.Concat([
				[{
					from: [{podSelector: matchLabels: "app.kubernetes.io/name": release.name}]
					ports: list.Concat([
						[for _, s in release.services {port: s.port, protocol: "TCP"}],
						[if release.blobs != _|_ for _, p in blobsPorts {port: p, protocol: "TCP"}],
						[{port: 50002, protocol: "TCP"}, {port: 3500, protocol: "TCP"}],
					])
				}, {
					from:  [{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": "observability"}]
					ports: list.Concat([[{port: 9090, protocol: "TCP"}], metricPorts])
				}],
				// the metrics export's own scrape
				[if len(metricPorts) > 0 {
					from:  [{podSelector: matchLabels: (selects & {component: "metrics-export"}).out}]
					ports: metricPorts
				}],
			])
			egress: [
				{ports: [{port: 53, protocol: "UDP"}, {port: 53, protocol: "TCP"}]},
				{
					to:    [{podSelector: matchLabels: "app.kubernetes.io/name": release.name}]
					ports: list.Concat([[{port: 50002, protocol: "TCP"}, {port: 3500, protocol: "TCP"}], [if release.blobs != _|_ {{port: blobsPorts.rcloneS3, protocol: "TCP"}}]])
				},
				{
					to:    [{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": "observability"}]
					ports: [{port: 4317, protocol: "TCP"}, {port: 4318, protocol: "TCP"}, {port: 9411, protocol: "TCP"}]
				},
				{
					to:    [{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": "dapr-system"}]
					ports: [for p in [4000, 50001, 50005, 50006, 6500] {port: p, protocol: "TCP"}]
				},
				{
					to:    [{ipBlock: {cidr: "0.0.0.0/0", except: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]}}]
					ports: [{port: 443, protocol: "TCP"}]
				},
			]
		}
	}]

	out: list.Concat([serviceObjs, list.Concat(blobsObjs), list.Concat(exportObjs), policyObjs])
}

// The release's tunings of one object of the render: a Deployment's replicas and containers' resources, the
// database Cluster's replicas and settings. Anything else passes as it is. Upstream's values are concrete, so
// each field a tuning sets is rebuilt without upstream's, never unified with it.
#Tune: {
	in:      _
	release: #Release
	roles:   [...string] | *[]
	let tuned = [
		// PRONTO-3695 (dapr/dapr#10371): daprd panics with a nil pointer in pkg/api/http directmessaging when a
		// service invocation runs under a Resiliency timeout policy and the caller hangs up mid-copy. A Resiliency
		// leaves Dapr empty, so every hop stays bounded outside Dapr: caddy's per-upstream timeouts, the gateway,
		// Postgres statement limits, Electric's hold.
		if in.kind == "Resiliency" if in.apiVersion == "dapr.io/v1alpha1" {apiVersion: in.apiVersion, kind: in.kind, metadata: in.metadata, spec: {policies: {}, targets: {}}},
		if in.kind == "Deployment" {(#TuneDeployment & {"in": in, "release": release}).out},
		if in.kind == "Cluster" if release.database != _|_ {(#TuneCluster & {"in": (#TuneClusterOwner & {"in": in, "release": release}).out, "release": release}).out},
		if in.kind == "Cluster" {(#TuneClusterOwner & {"in": in, "release": release}).out},
		if in.kind == "Job" if in.metadata.name == "\(release.name)-initdb" {(#TuneInitdb & {"in": in, "release": release, "roles": roles}).out},
		in,
	][0]
	// The login first, so the migrate Job's wait copies the environment the Job really connects with (a tenant's is its owner's, never the superuser's).
	let logged = [
		if tuned.kind == "Deployment" || tuned.kind == "Job" {(#TuneDatabaseLogin & {in: tuned, "release": release}).out},
		tuned,
	][0]
	out: [
		if logged.kind == "Job" if logged.metadata.name == "\(release.name)-migrate" || logged.metadata.name == "\(release.name)-airlock-upgrade" {(#TuneJobWait & {in: logged}).out},
		logged,
	][0]
}

// PRONTO-2066: a tenant's pods connect to its database as the database's owner, never as the postgres superuser (a superuser's SQL reaches the instance pod: COPY ... TO PROGRAM).
// Upstream's schema Jobs (initdb, airlock-upgrade, migrate) and its runtime services connect as `postgres` with the password of `<app>-db-postgres`, a Secret a tenant's Cluster
// does not have and its workloads may not read. Each container of a tenant's Deployment or Job (upstream's, whatever made it) is rewritten to the owner's login instead, which
// CloudNativePG keeps in `<app>-db-app` (keys username and password): the password reference moves to that Secret, a `postgres` user (PGUSER, POSTGRES_USER) becomes its username, and a
// connection URL names `$(PGUSER)` (PGUSER is added first when the container has none). Anything else passes as it is. A release that is not a tenant's is left as upstream renders it.
#TuneDatabaseLogin: {
	in:      _
	release: #Release
	let own = "\(release.name)-db-app"
	let superuser = "\(release.name)\(#TenantExternalSecret.dbSecretSuffix)"
	let url = "://postgres:$(PGPASSWORD)@"
	let login = {
		c: _
		let reads = [if c.env != _|_ for e in c.env if e.valueFrom != _|_ if e.valueFrom.secretKeyRef != _|_ if e.valueFrom.secretKeyRef.name == superuser {e}]
		let urls = [if c.env != _|_ for e in c.env if e.value != _|_ if strings.Contains(e.value, url) {e}]
		// a PGUSER of the container's own that is not upstream's `postgres` stays where it is
		let ownUser = [if c.env != _|_ for e in c.env if e.name == "PGUSER" if e.value == _|_ || e.value != "postgres" {e}]
		// PGUSER comes first, so every $(PGUSER) after it reads a defined variable (Kubernetes leaves one defined later as it is)
		let first = len(ownUser) == 0 && (len(reads) > 0 || len(urls) > 0)
		out: {
			for k, v in c if k != "env" {(k): v}
			if c.env != _|_ {
				env: list.Concat([
					[if first {name: "PGUSER", valueFrom: secretKeyRef: {name: own, key: "username"}}],
					[for e in c.env if !(first && e.name == "PGUSER") {
						[
							if e.valueFrom != _|_ if e.valueFrom.secretKeyRef != _|_ if e.valueFrom.secretKeyRef.name == superuser {name: e.name, valueFrom: secretKeyRef: {name: own, key: e.valueFrom.secretKeyRef.key}},
							if e.value != _|_ if e.name == "POSTGRES_USER" || e.name == "PGUSER" if e.value == "postgres" {name: e.name, valueFrom: secretKeyRef: {name: own, key: "username"}},
							if e.value != _|_ if strings.Contains(e.value, url) {name: e.name, value: strings.Replace(e.value, url, "://$(PGUSER):$(PGPASSWORD)@", -1)},
							e,
						][0]
					}],
				])
			}
		}
	}
	out: [
		if release._publisher if in.kind == "Deployment" || in.kind == "Job" {
			for k, v in in if k != "spec" {(k): v}
			spec: {
				for k, v in in.spec if k != "template" {(k): v}
				template: {
					for k, v in in.spec.template if k != "spec" {(k): v}
					spec: {
						for k, v in in.spec.template.spec if k != "containers" {(k): v}
						containers: [for c in in.spec.template.spec.containers {(login & {"c": c}).out}]
					}
				}
			}
		},
		in,
	][0]
}

// The initdb Job's pod is new, and k3s's kube-router refuses a new pod's address for a few seconds (the clock's poke below
// waits for it the same way): upstream's script ran psql at once, was refused ("Connection refused" from the database
// Service, whose primary was healthy), and the Job, which never retries, failed the release. Its script is run after a wait,
// up to a minute, for the database to take a connection; a database that never does fails it as before. The migrate Job
// connects at once too, from its image's own entrypoint: #TuneJobWait waits for it in an init container.
#TuneInitdb: {
	in:      _
	release: #Release
	// the managed roles a tenant's initdb waits for (#Tune hands the Cluster's)
	roles: [...string] | *[]
	// Where the script of an already built database ends its replays of 005 to 008: the raw migrations go just before this. The text is upstream's (pronto/k8s/schema),
	// so a release whose script no longer holds it fails here, named, instead of quietly replaying none.
	let anchor = "  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh"
	// The names replay sorted, whatever order the app lists its rawMigrations in. A fresh database runs the initdb files by a bash glob (docker_process_init_files), which orders
	// them by the image's collation (en_US.utf8), not by byte. The two orders agree when every name has a distinct 3-digit prefix and is NNN_snake_case.sql, which `replays`
	// enforces, so a sorted replay matches a fresh run.
	// Every tuned script runs with pgroll's capture off (PGOPTIONS, exported in `wait` below), as the gcp target's whole script does: on a database with pgroll installed every DDL of a
	// replay, upstream's 005 to 008 included, would otherwise be recorded as an inferred migration, a chain that grows with each release. A raw migration whose replay fails is tried up
	// to three times, five seconds apart (a migration that sets a short lock_timeout while the old pods still serve loses a lock race once and wins the next try); the Job fails on the third.
	let replayLoop = (#ReplayLoop & {names: release._initReplays}).out

	// PRONTO-2066: a tenant's initdb runs as the database's owner, who may not create or alter a role (CREATEROLE), grant a role it is not the admin of, or set a role's password. Those are the operator's:
	// the Cluster's managed roles (#TuneClusterOwner) are the owner itself (login, BYPASSRLS, a member of the token roles), the token roles, `electric` and `authenticator`, with their attributes, memberships and
	// passwords from the namespace's Secrets. The tuned script first waits for them all to exist (`roles`, the managed names the Cluster is rendered with), then runs a copy of the image's initdb directory, without
	// 899's passwords and without the statements of the roles migration (`*_roles.sql`) that restate what the managed roles already are (ALTER ROLE ... LOGIN | BYPASSRLS | REPLICATION | SET | PASSWORD, and the
	// grant of the token roles to authenticator): its CREATE ROLE are guarded by IF NOT EXISTS, so the managed roles are left as they are, and the grants the owner may make (on its own tables, ALTER DEFAULT
	// PRIVILEGES) still run. Any other ALTER or DROP ROLE left in that file fails the Job, named. A role's own timeouts (ALTER ROLE ... SET) are not applied for a tenant (the operator has no path to set them):
	// the database carries them instead (ALTER DATABASE ... SET, run as the owner before anything else, on a built database too), so an anonymous query is bounded all the same. Any other statement a
	// superuser alone may run (an untrusted extension, an event trigger) fails the Job with Postgres's own refusal, naming it.
	let rolesAnchor = "docker_process_init_files /docker-entrypoint-initdb.d/*"
	let rolesStep = """
		initdir=$(mktemp -d)
		cp /docker-entrypoint-initdb.d/* "$initdir"/
		rm -f "$initdir"/899_role_passwords.sh
		for f in "$initdir"/*_roles.sql; do
		  [ -f "$f" ] || continue
		  sed -E -i.orig '/^ALTER ROLE [a-z_]+ (LOGIN|BYPASSRLS|REPLICATION|PASSWORD)/d;/^ALTER ROLE [a-z_]+ SET (statement_timeout|lock_timeout|idle_in_transaction_session_timeout) /d;/^GRANT [a-z_, ]+ TO authenticator;/d' "$f"
		  if grep -nE '^(ALTER|DROP) ROLE ' "$f"; then echo "initdb: $f has a role statement only a superuser may run, which the managed roles do not state" >&2; exit 1; fi
		done
		docker_process_init_files "$initdir"/*
		"""
	let roleNames = [for r in roles if regexp.Match("^[a-z_][a-z0-9_]*$", r) {r}]
	let rolesList = strings.Join([for r in roleNames {"'\(r)'"}], ",")
	let waitRoles = """
		want=\(len(roleNames))
		for i in $(seq 30); do have=$(psql -XtAc "SELECT count(*) FROM pg_roles WHERE rolname IN (\(rolesList))" 2>/dev/null || true); [ "$have" = "$want" ] && break; sleep 2; done
		[ "$have" = "$want" ] || { echo "initdb: the database's managed roles are not all there ($have of $want): the operator has not made them" >&2; exit 1; }
		psql -Xq -v ON_ERROR_STOP=1 -v db="$PGDATABASE" <<'SQL' || { echo "initdb: the database's timeouts were not set" >&2; exit 1; }
		ALTER DATABASE :"db" SET statement_timeout = '30s';
		ALTER DATABASE :"db" SET lock_timeout = '5s';
		ALTER DATABASE :"db" SET idle_in_transaction_session_timeout = '60s';
		SQL

		"""
	let wait = #ReplayWait
	// The kubelet reads a container's command as it reads `$(NAME)` references: `$$` becomes `$`. Upstream's script (pronto 1.32 on) embeds initdb.#Functions, whose
	// `DO $$ ... END $$;` reached psql as `DO $` and failed the Job (aprende's 1.32.1 release). The engine hands the kubelet the script with every `$` doubled,
	// so bash gets it byte for byte. Upstream's fix (bonisoft3/pronto#31) doubles them itself: a script with no lone `$` is read as already doubled and undoubled first,
	// so the tuning below works on the script bash will run and the result is doubled once, never twice (a `$$` reaching bash would be its process id). A heuristic:
	// every upstream script from 1.32 to 1.35 has a lone `$` (`"$@"`, `$f`, `$(psql`); a raw one with none would be undoubled wrongly, and the cases would show it.
	let lone = "(^|[^$])(\\$\\$)*\\$([^$]|$)"
	out: {
		for k, v in in if k != "spec" {(k): v}
		spec: {
			for k, v in in.spec if k != "template" {(k): v}
			template: {
				for k, v in in.spec.template if k != "spec" {(k): v}
				spec: {
					for k, v in in.spec.template.spec if k != "containers" {(k): v}
					containers: [for c in in.spec.template.spec.containers {
						for k, v in c if k != "command" {(k): v}
						if c.command != _|_ {
							// ["bash", "-c", script]: the script is the one to wait before; any other shape is left alone
							if len(c.command) == 3 if c.command[1] == "-c" {
								let script = [if regexp.Match(lone, c.command[2]) {c.command[2]}, strings.Replace(c.command[2], "$$", "$", -1)][0]
								let replayed = [if len(release._initReplays) > 0 {strings.Replace(script, anchor, replayLoop + anchor, 1)}, script][0]
								if len(release._initReplays) > 0 {
									// hidden: it constrains (the initdb script has the text the raw migrations' replay goes before, node.cue #TuneInitdb anchor) without being emitted into the container
									_initdbScriptHasAnchor: true & strings.Contains(script, anchor)
								}
								if release._publisher {
									// hidden, likewise: the script has the text a tenant's roles step goes in place of (node.cue #TuneInitdb rolesAnchor)
									_rolesAnchor: true & strings.Contains(script, rolesAnchor)
								}
								command: [c.command[0], "-c", strings.Replace(wait + [if release._publisher {waitRoles + strings.Replace(replayed, rolesAnchor, rolesStep, 1)}, replayed][0], "$", "$$", -1)]
							}
							if len(c.command) != 3 {command: c.command}
							if len(c.command) == 3 if c.command[1] != "-c" {command: c.command}
						}
					}]
				}
			}
		}
	}
}

// The replay of raw migrations, as the initdb Job's script and the postmigrate Job's both run it: each name (sorted) must be in the database image's /docker-entrypoint-initdb.d, or the Job fails, named
// (fail closed: a file the image lacks is never skipped); a failed replay is tried up to three times, five seconds apart, and the Job fails on the third.
#ReplayLoop: {
	names: [...string]
	out: "  for f in \(strings.Join(list.SortStrings(names), " ")); do\n    [ -f /docker-entrypoint-initdb.d/$f ] || { echo \"initdb: $f, a raw migration of the app, is not in the database image\" >&2; exit 1; }\n    for try in 1 2 3; do\n      psql -v ON_ERROR_STOP=1 -Xq -f /docker-entrypoint-initdb.d/$f && break\n      [ $try -lt 3 ] || { echo \"initdb: $f failed three times\" >&2; exit 1; }\n      echo \"initdb: $f failed, trying again\" >&2; sleep 5\n    done\n  done\n"
}

// What a tuned script starts with: pgroll's capture off, then a wait of up to a minute for the database to take a connection.
#ReplayWait: "export PGOPTIONS=\"-c pgroll.no_inferred_migrations=TRUE\"\nfor i in $(seq 30); do PGCONNECT_TIMEOUT=2 psql -XtAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done\n"

// The Job that replays `replaysAfterMigrate`, run by jobOrder's `postmigrate` after the migrate Job and before restate: upstream's initdb Job (`in`, as upstream renders it: its image holds the
// database's initdb directory, its environment is the psql connection, which #Tune gives a tenant's owner's login as it does the initdb Job's) under the name `<app>-postmigrate`, its script the wait and the
// replay loop alone. The script is handed to the kubelet with every `$` doubled (#TuneInitdb says why).
#PostMigrateJob: {
	in:      _
	release: #Release
	let script = strings.Replace("set -euo pipefail\n" + #ReplayWait + (#ReplayLoop & {names: release.replaysAfterMigrate}).out, "$", "$$", -1)
	// What the API server adds to a Job it created (the selector and its labels) is not copied: the new Job gets its own, never the initdb Job's.
	let own = {
		in: _
		out: {for k, v in in if k != "job-name" && k != "controller-uid" && !strings.HasPrefix(k, "batch.kubernetes.io/") {(k): v}}
	}
	out: {
		for k, v in in if k != "metadata" && k != "spec" {(k): v}
		metadata: {
			for k, v in in.metadata if k != "name" && k != "labels" {(k): v}
			name: "\(release.name)-postmigrate"
			if in.metadata.labels != _|_ {labels: (own & {"in": in.metadata.labels}).out}
		}
		spec: {
			for k, v in in.spec if k != "template" && k != "selector" && k != "manualSelector" {(k): v}
			template: {
				for k, v in in.spec.template if k != "spec" && k != "metadata" {(k): v}
				if in.spec.template.metadata != _|_ {
					metadata: {
						for k, v in in.spec.template.metadata if k != "labels" {(k): v}
						if in.spec.template.metadata.labels != _|_ {labels: (own & {"in": in.spec.template.metadata.labels}).out}
					}
				}
				spec: {
					for k, v in in.spec.template.spec if k != "containers" {(k): v}
					containers: [for c in in.spec.template.spec.containers {
						for k, v in c if k != "command" {(k): v}
						command: ["bash", "-c", script]
					}]
				}
			}
		}
	}
}

// The migrate Job's pod (and the airlock-upgrade Job's: the same kind of Job, with no command of its own) is new too, and k3s's kube-router refuses a new pod's address for a few
// seconds: upstream's Job runs its entrypoint at once, was refused ("Connection refused" from the database Service, whose primary was healthy), and the Job, which never retries
// (backoffLimit 0), failed the release (Bonk's rc preview, 2026-12-01 12:12 and 12:37 BRT: job/brawl-chess-migrate did not complete, the pod ran 2 s). An init container of the
// Job's own image, environment and mounts waits, up to two minutes (30 tries of up to 2 s connect and 2 s sleep), until the database is accepting connections (`pg_isready`, at the DATABASE_URL the entrypoint will use where set,
// else the PG* variables), so the entrypoint is never touched and its own errors, an authentication failure among them, still come from it; a database that never answers fails the
// Job as before, and an image without `pg_isready`, or parameters it cannot use (exit 3), fails it at once, saying so. It runs after #TuneDatabaseLogin (see #Tune), so a tenant's init container carries the owner's login.
// Upstream's own Jobs carry a `wait-database` of their own from 1.66 (pg_isready on the database Service, up to two minutes): that one stands, since a pod with two init containers of one name is refused.
// The command has no `$(` (the kubelet expands `$(NAME)` in a command), and contract_test.nu holds this exact shape as the declared patch.
#TuneJobWait: {
	in: _
	out: {
		for k, v in in if k != "spec" {(k): v}
		spec: {
			for k, v in in.spec if k != "template" {(k): v}
			template: {
				for k, v in in.spec.template if k != "spec" {(k): v}
				spec: {
					for k, v in in.spec.template.spec if k != "initContainers" {(k): v}
					let main = in.spec.template.spec.containers[0]
					let given = [if in.spec.template.spec.initContainers != _|_ {in.spec.template.spec.initContainers}, []][0]
					initContainers: list.Concat([[if !list.Contains([for c in given {c.name}], "wait-database") {
						name:  "wait-database"
						image: main.image
						for k in ["imagePullPolicy", "env", "envFrom", "volumeMounts", "securityContext"] if main[k] != _|_ {(k): main[k]}
						command: ["sh", "-c", "command -v pg_isready >/dev/null || { echo 'pg_isready is not in this image: the wait for the database cannot run' >&2; exit 1; }; i=0; while [ \"$i\" -lt 30 ]; do pg_isready -d \"${DATABASE_URL:-}\" -t 2; r=$?; [ \"$r\" -eq 0 ] && exit 0; [ \"$r\" -eq 3 ] && { echo 'pg_isready was given parameters it cannot use (the DATABASE_URL?): no wait can run' >&2; exit 1; }; i=`expr $i + 1`; sleep 2; done; echo 'the database took no connection in two minutes' >&2; exit 1"]
					}], given])
				}
			}
		}
	}
}

// A quantity in bytes (integer, with or without a Ki Mi Gi k M G suffix), so Mi and Gi compare. A decimal or an exponent is not one the engine reads.
#Bytes: {
	in: string
	let m = regexp.FindSubmatch("^([0-9]+)(Ki|Mi|Gi|k|M|G)?$", in)
	let mult = {"": 1, Ki: 1024, Mi: 1048576, Gi: 1073741824, k: 1000, M: 1000000, G: 1000000000}
	out: strconv.Atoi(m[1]) * mult[m[2]]
}

// A CPU quantity in millicores (`4` is 4000, `150m` 150).
#Millis: {
	in: string
	let m = regexp.FindSubmatch("^([0-9]+)(m?)$", in)
	out: [if m[2] == "m" {strconv.Atoi(m[1])}, strconv.Atoi(m[1]) * 1000][0]
}

// A preview container's resources (Release.previewYield): its CPU request and limit are the preview's, its memory the app's or, with none, the preview's. The container's
// name picks the release's own CPU for that container out of previewYield.containers (PRONTO-3784), where it names one; memory stays the preview's for every container.
#YieldResources: {
	in: {requests?: {[string]: string}, limits?: {[string]: string}, ...}
	y: {requests: {cpu: string, memory: string}, limits: {cpu: string, memory: string}, containers?: {...}, ...}
	name: =~"^[a-z][-a-z0-9]*$"
	let over = [if y.containers != _|_ if y.containers[name] != _|_ {y.containers[name]}, {}][0]
	let rq = [if in.requests != _|_ {in.requests}, {}][0]
	let lm = [if in.limits != _|_ {in.limits}, {}][0]
	let cpuReq = [if over.requests != _|_ if over.requests.cpu != _|_ {over.requests.cpu}, y.requests.cpu][0]
	let cpuLim = [if over.limits != _|_ if over.limits.cpu != _|_ {over.limits.cpu}, y.limits.cpu][0]
	out: {
		requests: {
			for k, v in rq if k != "cpu" {(k): v}
			cpu: cpuReq
			if rq.memory == _|_ {memory: y.requests.memory}
		}
		limits: {
			for k, v in lm if k != "cpu" {(k): v}
			cpu: cpuLim
			// Kubernetes refuses a limit under the request: with no limit of the app's, it is the larger of the container's request and the preview's.
			if lm.memory == _|_ {
				let reqMem = [if rq.memory != _|_ {rq.memory}, y.requests.memory][0]
				memory: [if (#Bytes & {in: reqMem}).out > (#Bytes & {in: y.limits.memory}).out {reqMem}, y.limits.memory][0]
			}
		}
	}
}

// One probe as the engine leaves it: upstream's handler and fields kept, the timeout raised to the release's where it is lower, a period or threshold upstream left
// unset filled from the release's, and the app's own number for a container (`own`) beating all of these (PRONTO-4900). A liveness probe also gets its own
// terminationGracePeriodSeconds (the app's `grace`, else one upstream's probe sets, else the release's), never longer than the pod's (`podGrace`).
#TuneProbe: {
	in:       {...}
	def:      {period: int, timeout: int, threshold: int, grace?: int}
	own:      {period?: int, timeout?: int, threshold?: int, grace?: int, ...}
	liveness: *false | bool
	podGrace: int
	out: {
		for k, v in in if !list.Contains(["periodSeconds", "timeoutSeconds", "failureThreshold", "terminationGracePeriodSeconds"], k) {(k): v}
		periodSeconds:    [if own.period != _|_ {own.period}, if in.periodSeconds != _|_ {in.periodSeconds}, def.period][0]
		timeoutSeconds:   [if own.timeout != _|_ {own.timeout}, list.Max([def.timeout, if in.timeoutSeconds != _|_ {in.timeoutSeconds}])][0]
		failureThreshold: [if own.threshold != _|_ {own.threshold}, if in.failureThreshold != _|_ {in.failureThreshold}, def.threshold][0]
		if liveness {
			terminationGracePeriodSeconds: list.Min([podGrace, [if own.grace != _|_ {own.grace}, if in.terminationGracePeriodSeconds != _|_ {in.terminationGracePeriodSeconds}, def.grace][0]])
		}
	}
}

#TuneDeployment: {
	in:      _
	release: #Release
	let production = release.preview == ""
	let n = in.metadata.name

	// single writers: a Recreate strategy, and Electric (one replication slot and advisory lock per database)
	let recreate = n == "\(release.name)-electric" || len([if in.spec.strategy != _|_ if in.spec.strategy.type == "Recreate" {true}]) > 0
	let sc = [if release.scale[n] != _|_ {release.scale[n]}]
	let dp = release.daprProbes
	let daprProbeAnnotations = {
		"dapr.io/sidecar-liveness-probe-period-seconds":   "\(dp.liveness.period)"
		"dapr.io/sidecar-liveness-probe-timeout-seconds":  "\(dp.liveness.timeout)"
		"dapr.io/sidecar-liveness-probe-threshold":        "\(dp.liveness.threshold)"
		"dapr.io/sidecar-readiness-probe-period-seconds":  "\(dp.readiness.period)"
		"dapr.io/sidecar-readiness-probe-timeout-seconds": "\(dp.readiness.timeout)"
		"dapr.io/sidecar-readiness-probe-threshold":       "\(dp.readiness.threshold)"
	}

	// The sidecar's own budget (Release.previewYield.sidecar), which the injector sets at the app's own and so takes from it. The annotations are per Deployment, so the
	// CPU comes from the Deployment's own container's `sidecar.cpu` in previewYield.containers where it sets one (PRONTO-3784), the rest staying at the preview's.
	let appContainers = [if in.spec.template.spec.containers != _|_ for c in in.spec.template.spec.containers {c}]
	// (one flat chain of conditions: a block that holds the last one would be an empty struct, not nothing, for a container whose override sets no sidecar)
	let sidecarCPU = [if len(appContainers) == 1 if appContainers[0].name != _|_ if release.previewYield.containers[appContainers[0].name] != _|_ if release.previewYield.containers[appContainers[0].name].sidecar != _|_ if release.previewYield.containers[appContainers[0].name].sidecar.cpu != _|_ {release.previewYield.containers[appContainers[0].name].sidecar.cpu}, release.previewYield.sidecar.cpu][0]
	let sidecarLimitAnnotations = {
		"dapr.io/sidecar-cpu-limit":      sidecarCPU
		"dapr.io/sidecar-memory-limit":   release.previewYield.sidecar.memory
		"dapr.io/sidecar-cpu-request":    release.previewYield.sidecar.requests.cpu
		"dapr.io/sidecar-memory-request": release.previewYield.sidecar.requests.memory
	}

	// the first that applies: the Deployment's own number for the case, then the release's default for it
	let wanted = [
		if production if len(sc) > 0 if sc[0].replicas != _|_ {sc[0].replicas},
		if !production if len(sc) > 0 if sc[0].preview != _|_ {sc[0].preview},
		if production if release.replicas != _|_ if !recreate {release.replicas},
		if !production if release.previewReplicas != _|_ if !recreate {release.previewReplicas},
	]
	out: {
		for k, v in in if k != "spec" {(k): v}
		spec: {
			for k, v in in.spec if k != "replicas" && k != "template" && k != "strategy" {(k): v}
			// Electric holds one replication slot and advisory lock per database: a rolling update starts the new pod beside the old, which still holds the lock, and
			// the new one waits on it until the old is gone, restarting under its probes on the way (PRONTO-3647). Recreate stops the old first.
			if n == "\(release.name)-electric" {strategy: {type: "Recreate"}}
			if n != "\(release.name)-electric" if in.spec.strategy != _|_ {strategy: in.spec.strategy}
			if len(wanted) > 0 {replicas: wanted[0]}
			if len(wanted) == 0 if in.spec.replicas != _|_ {replicas: in.spec.replicas}
			template: {
				for k, v in in.spec.template if k != "spec" && k != "metadata" {(k): v}
				// Dapr's sidecar probes (Release.daprProbes), on a pod that asks for a sidecar and says nothing of its own about them.
				let meta = [if in.spec.template.metadata != _|_ {in.spec.template.metadata}, {}][0]
				let ann = [if meta.annotations != _|_ {meta.annotations}, {}][0]
				let enabled = [if ann["dapr.io/enabled"] != _|_ {ann["dapr.io/enabled"]}, "false"][0] == "true"
				let mesh = enabled && !release._publisher
				// Dapr 1.16's resolverCacheTTL starts at the last DNS lookup, not at deletion.
				// Allow for EndpointSlice propagation and CoreDNS's Kubernetes TTL before that lookup.
				let invoked = enabled && ann["dapr.io/app-port"] != _|_
				let addressCache = 20
				let dnsTTL = 5
				let propagation = 5
				let second = time.ParseDuration("1s")
				let block = list.Max([propagation + dnsTTL + addressCache, if ann["dapr.io/block-shutdown-duration"] != _|_ {div(time.ParseDuration(ann["dapr.io/block-shutdown-duration"])+second-1, second)}])
				let graceful = list.Max([5, if ann["dapr.io/graceful-shutdown-seconds"] != _|_ {strconv.Atoi(ann["dapr.io/graceful-shutdown-seconds"])}])
				let appSleep = list.Max([block + graceful + 1, for c in appContainers if c.lifecycle.preStop.sleep.seconds != _|_ {c.lifecycle.preStop.sleep.seconds}])
				// The pod's own grace period (what a normal rollout waits): the one set below, upstream's, or Kubernetes's 30 s.
				let podWait = [if invoked {list.Max([appSleep + 15, if in.spec.template.spec.terminationGracePeriodSeconds != _|_ {in.spec.template.spec.terminationGracePeriodSeconds}])}, if in.spec.template.spec.terminationGracePeriodSeconds != _|_ {in.spec.template.spec.terminationGracePeriodSeconds}, 30][0]
				if in.spec.template.metadata != _|_ {
					metadata: {
						for k, v in meta if k != "annotations" {(k): v}
						if mesh || meta.annotations != _|_ {
							annotations: {
								if mesh for k, v in daprProbeAnnotations if ann[k] == _|_ {(k): v}
								if mesh if !production for k, v in sidecarLimitAnnotations if ann[k] == _|_ {(k): v}
								if invoked {
									"dapr.io/block-shutdown-duration": "\(block)s"
									"dapr.io/graceful-shutdown-seconds": "\(graceful)"
								}
								for k, v in ann if !invoked || (k != "dapr.io/block-shutdown-duration" && k != "dapr.io/graceful-shutdown-seconds") {(k): v}
							}
						}
					}
				}
				spec: {
					for k, v in in.spec.template.spec if k != "containers" && (production || k != "priorityClassName") && (!invoked || k != "terminationGracePeriodSeconds") {(k): v}
					if invoked {
						terminationGracePeriodSeconds: list.Max([appSleep + 15, if in.spec.template.spec.terminationGracePeriodSeconds != _|_ {in.spec.template.spec.terminationGracePeriodSeconds}])
					}
					if !production {priorityClassName: release.previewYield.priorityClass}
					containers: [for c in in.spec.template.spec.containers {
						for k, v in c if k != "resources" && k != "env" && (!release.probes.enabled || (k != "readinessProbe" && k != "livenessProbe")) && (!invoked || k != "lifecycle") {(k): v}
						// The app container's readiness and liveness probes (Release.probes, Release.containerProbes), PRONTO-4900.
						let mine = [if c.name != _|_ if release.containerProbes[c.name] != _|_ {release.containerProbes[c.name]}, {}][0]
						let ownReady = [if mine.readiness != _|_ {mine.readiness}, {}][0]
						let ownLive = [if mine.liveness != _|_ {mine.liveness}, {}][0]
						let addedHandler = {for k, v in ownLive if k == "httpGet" || k == "tcpSocket" {(k): v}}
						// An app's handler replaces upstream's tcpSocket one (a frozen process still accepts TCP connections, so a tcpSocket liveness never sees a hang): upstream's
						// other fields stay, its handler goes.
						let upLiveBase = [if c.livenessProbe != _|_ {{for k, v in c.livenessProbe if !list.Contains(["httpGet", "tcpSocket", "exec", "grpc"], k) {(k): v}}}, {}][0]
						let liveIn = [if len(addedHandler) > 0 {upLiveBase & addedHandler}, if c.livenessProbe != _|_ {c.livenessProbe}][0]
						if release.probes.enabled if c.readinessProbe != _|_ {
							readinessProbe: (#TuneProbe & {in: c.readinessProbe, def: release.probes.readiness, own: ownReady, podGrace: podWait}).out
						}
						if release.probes.enabled if liveIn != _|_ {
							livenessProbe: (#TuneProbe & {in: liveIn, def: release.probes.liveness, own: ownLive, liveness: true, podGrace: podWait}).out
						}
						if invoked {
							lifecycle: {
								if c.lifecycle != _|_ for k, v in c.lifecycle if k != "preStop" {(k): v}
								if c.lifecycle.preStop != _|_ if c.lifecycle.preStop.sleep == _|_ {preStop: error("cannot replace a custom preStop with the Dapr drain")}
								preStop: sleep: seconds: appSleep
							}
						}
						// Only a container with a liveness probe: one with a readiness probe alone (the lake writer's "patient" one, vector, a daprd on a TCP port) is not one a probe kills, and stays so.
						if c.startupProbe == _|_ if liveIn != _|_ {
							startupProbe: {
								for k, v in liveIn if !list.Contains(["initialDelaySeconds", "periodSeconds", "timeoutSeconds", "failureThreshold", "successThreshold", "terminationGracePeriodSeconds"], k) {(k): v}
								periodSeconds:    release.startupProbe.period
								timeoutSeconds:   release.startupProbe.timeout
								failureThreshold: release.startupProbe.threshold
							}
						}
						let added = [if release.componentEnv[c.name] != _|_ for k, v in release.componentEnv[c.name] {name: k, value: v},
							// crud's pool (crudPool), where the container states none of its own: upstream's k8s render sets no PGRST_DB_POOL, so crud ran PostgREST's default of 10.
							if c.name != _|_ if c.name == "crud" if len([if c.env != _|_ for e in c.env if e.name == "PGRST_DB_POOL" {e}]) == 0 {name: "PGRST_DB_POOL", value: "\(release.crudPool)"}]
						// The dev door (Node.auth.origin, PRONTO-2503): auth reads the origin from the request's Host, and Dapr's service invocation rewrites it to the app's own
						// address (127.0.0.1:9999; measured on daprd 1.16.1), which the door refuses. So caddy dials the auth Service itself, without the sidecar, which leaves the
						// Host the page sent (caddy's reverse_proxy keeps it). Upstream's caddy sets every PRONTO_UPSTREAM_* to the sidecar (localhost:3500), the Caddyfile's own
						// default for auth being the Service: the door replaces that one variable, and nothing else of the container, where it renders the door itself.
						let door = len([if release.auth != _|_ if release.auth.origin != _|_ {true}]) > 0
						let direct = door && c.name == "caddy" && c.env != _|_
						if c.env != _|_ || len(added) > 0 {
							env: list.Concat([[if c.env != _|_ for e in c.env {
								if direct && e.name == "PRONTO_UPSTREAM_AUTH" {{name: e.name, value: "auth:9999"}}
								if !(direct && e.name == "PRONTO_UPSTREAM_AUTH") {e}
							}], added])
						}
						let given = release.containerResources[c.name]
						let tuned = [
							if given == _|_ if c.resources != _|_ {c.resources},
							if given != _|_ {{
								for sec in ["requests", "limits"] if c.resources[sec] != _|_ || given[sec] != _|_ {
									(sec): {
										if c.resources[sec] != _|_ for k, v in c.resources[sec] if given[sec] == _|_ || given[sec][k] == _|_ {(k): v}
										if given[sec] != _|_ for k, v in given[sec] {(k): v}
									}
								}
							}},
							{},
						][0]
						if production {
							if given == _|_ {if c.resources != _|_ {resources: c.resources}}
							if given != _|_ {resources: tuned}
						}
						if !production {resources: (#YieldResources & {in: tuned, y: release.previewYield, name: [if c.name != _|_ {c.name}, ""][0]}).out}
					}]
				}
			}
		}
	}
}

// PRONTO-2066: a tenant's database is owned by a role of its own, not by the postgres superuser upstream makes its owner: CloudNativePG creates it with a generated password in
// `<app>-db-app`, which the schema Jobs and the runtime services connect with (#TuneDatabaseLogin); it needs no bootstrap secret of ours. A tenant's token roles (the ones authenticator
// is a member of: upstream lists them in its inRoles) are made by the operator, as managed roles, since the owner may not create a role: NOLOGIN, and BYPASSRLS for `service`, as the
// roles migration (001_roles.sql) states it. A role the list already names is not repeated. The owner is excluded from the token roles it is made a member of by its own name. A Cluster that is not a tenant's passes as it is.
#TuneClusterOwner: {
	in:      _
	release: #Release
	let named = [if in.spec.managed != _|_ if in.spec.managed.roles != _|_ for r in in.spec.managed.roles {r.name}]
	let tokens = [if in.spec.managed != _|_ if in.spec.managed.roles != _|_ for r in in.spec.managed.roles if r.name == "authenticator" if r.inRoles != _|_ for t in r.inRoles {t}]
	let tokenManaged = [
		for t in tokens if !list.Contains(named, t) && t != release.name {
			name:      t
			ensure:    "present"
			login:     false
			bypassrls: t == "service"
		},
	]
	// The owner is a managed role too, with no passwordSecret (CloudNativePG keeps the generated one in `<app>-db-app`): it bypasses RLS and is a member of the token roles, which a
	// superuser did before it (seeds under FORCE ROW LEVEL SECURITY, the validation migration, the auth service's SET LOCAL ROLE).
	let ownerManaged = [{
		name:      release.name
		ensure:    "present"
		login:     true
		bypassrls: true
		inRoles:   [for t in tokens if t != release.name {t}]
	}]
	out: [
		if release._publisher {
			for k, v in in if k != "spec" {(k): v}
			spec: {
				for k, v in in.spec if !list.Contains(["bootstrap", "managed"], k) {(k): v}
				if in.spec.bootstrap != _|_ {
					bootstrap: {
						for k, v in in.spec.bootstrap if k != "initdb" {(k): v}
						if in.spec.bootstrap.initdb != _|_ {
							initdb: {
								for k, v in in.spec.bootstrap.initdb if k != "owner" && k != "secret" {(k): v}
								owner: release.name
							}
						}
					}
				}
				if in.spec.managed != _|_ {
					managed: {
						for k, v in in.spec.managed if k != "roles" {(k): v}
						if in.spec.managed.roles != _|_ {roles: list.Concat([in.spec.managed.roles, tokenManaged, ownerManaged])}
					}
				}
			}
		},
		in,
	][0]
}

#TuneCluster: {
	in:      _
	release: #Release
	let db = release.database
	let production = release.preview == ""
	// A preview's instances (Database.previewInstances), else the release's.
	let n = [if !production if db.previewInstances != _|_ {db.previewInstances}, db.instances][0]

	// a quarter of the volume, in MB, for each slot's WAL
	let sizeOf = [if db.storage != _|_ {regexp.FindSubmatch("^([0-9]+)(Mi|Gi|Ti)$", db.storage)}]
	let slotKeep = [
		if db.slotWalKeepMB != _|_ {db.slotWalKeepMB},
		if len(sizeOf) > 0 {div(strconv.Atoi(sizeOf[0][1])*{Mi: 1, Gi: 1024, Ti: 1048576}[sizeOf[0][2]], 4)},
	]
	let smart = [if db.smartShutdown != _|_ {db.smartShutdown}, if n > 1 {0}]
	let own = {
		if len(slotKeep) > 0 {max_slot_wal_keep_size: "\(list.Max([64, slotKeep[0]]))MB"}
		db.parameters
	}
	out: {
		for k, v in in if k != "spec" {(k): v}
		spec: {
			// switchoverDelay is the render's where there is more than one instance (set below): an input that names it (3600, CloudNativePG's default, say) is not copied, or it could not unify with 120.
			for k, v in in.spec if !list.Contains(["instances", "storage", "postgresql", "managed"], k) if production || !list.Contains(["resources", "priorityClassName"], k) if k != "switchoverDelay" || n == 1 {(k): v}
			instances: n
			storage: {
				for k, v in in.spec.storage if k != "size" {(k): v}
				if db.storage != _|_ {size: db.storage}
				if db.storage == _|_ if in.spec.storage.size != _|_ {size: in.spec.storage.size}
			}
			postgresql: {
				for k, v in in.spec.postgresql if k != "parameters" {(k): v}
				parameters: {
					for k, v in in.spec.postgresql.parameters if own[k] == _|_ {(k): v}
					for k, v in own {(k): v}
				}
				if n > 1 {synchronous: db.synchronous}
			}
			managed: {
				for k, v in in.spec.managed if k != "roles" {(k): v}
				roles: list.Concat([in.spec.managed.roles, [for l, d in db.logins {
					name:    l
					ensure:  "present"
					login:   true
					inherit: true
					inRoles: d.inRoles
					passwordSecret: name: "\(release.name)-\(strings.Replace(l, "_", "-", -1))-db"
				}]])
			}
			// A change the primary must restart for promotes a synchronised standby first and restarts the old
			// primary after it; one instance has no standby to promote.
			if n > 1 {
				primaryUpdateStrategy: "unsupervised"
				primaryUpdateMethod:   "switchover"
			}
			if n > 1 || db.haSlots {replicationSlots: highAvailability: enabled: db.haSlots}
			if n > 1 || !db.enablePDB {enablePDB: db.enablePDB}
			if db.primaryLease != _|_ {primaryLease: db.primaryLease}

			// A stop is bounded: a smart shutdown for `smartShutdown` seconds, a fast one after, the pod killed at
			// stopDelay. Written only where named or with standbys; else CloudNativePG's defaults stay.
			if len(smart) > 0 {
				smartShutdownTimeout: smart[0]
				stopDelay:            120
			}
			// PRONTO-2918: an image switchover waits up to switchoverDelay for the old primary to stop (CloudNativePG's default is 3600 s).
			if n > 1 {switchoverDelay: #SwitchoverDelaySeconds}
			if release.containerResources["postgres"] != _|_ {resources: release.containerResources["postgres"]}
			// A preview's database yields to production's (Release.previewYield).
			if !production {
				priorityClassName: release.previewYield.priorityClass
				if release.containerResources["postgres"] == _|_ {resources: {requests: release.previewYield.database.requests, limits: release.previewYield.database.limits}}
			}
		}
	}
}
