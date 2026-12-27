package refused

import (
	"list"
	"strings"

	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// Renders the engine refuses: each `objects` is an error, which node/engine/schema_test.nu holds.
// Not vetted with the cases (a package of its own): they fail by design.

_base: {
	name:    "app"
	context: "contabo2"
	api: ssh:          "deploy@node.example"
	hosts: production: "app.example.com"
}

_studio: {
	name:    "studio"
	context: "contabo2"
	api: ssh:          "deploy@node.example"
	hosts: production: "studio.example.com"
}

_ns: {apiVersion: "v1", kind: "Namespace", metadata: name: "app"}

unserved: (schema.#Manifests & {
	release:  schema.#Release & _base
	upstream: [_ns, {apiVersion: "acme.io/v1", kind: "Widget", metadata: {name: "w", namespace: "app"}}]
}).objects

clean: (schema.#Manifests & {
	release:  schema.#Release & _base
	upstream: [_ns]
}).objects

// An operator version nobody looked at: no row in #Served.
unlookedOperator: (schema.#Manifests & {
	release:  schema.#Release & _base & {operators: dapr: "1.99.0"}
	upstream: [_ns]
}).objects

// An app whose own name is not the release's.
// An app asking the node's registry clean-up on for everyone.
collectOn: (schema.#Release & _base & {build: registry: collect: "on"}).build.registry.collect

otherApp: (schema.#Manifests & {
	app:      {name: "other", namespace: "app"}
	release:  schema.#Release & _base
	upstream: [_ns]
}).objects

// A store's compression and cleaning interval are the engine's: an app can turn neither off, and a Google store has no S3 endpoint.
backupsNoGzip:       schema.#Release & _base & {backups: {bucket: "bkt", path: "p", compression: "none"}}
backupsOwnInterval:  schema.#Release & _base & {backups: {bucket: "bkt", path: "p", retentionPolicyIntervalSeconds: 300}}
backupsGoogleS3:     schema.#Release & _base & {backups: {bucket: "bkt", path: "p", google: {}, endpoint: "https://usc1.contabostorage.com"}}
backupsKeylessNoToken: schema.#Release & _base & {backups: {bucket: "bkt", path: "p", google: keyless: true}}
backupsBucketUrl:      schema.#Release & _base & {backups: {bucket: "s3://bkt", path: "p"}}
backupsBucketShort:    schema.#Release & _base & {backups: {bucket: "b", path: "p"}}
backupsEmptySecret:    schema.#Release & _base & {backups: {bucket: "bkt", path: "p", credentials: ""}}
backupsGoogleNoGzip: schema.#Release & _base & {backups: {bucket: "bkt", path: "p", google: {}, compression: "none"}}

// Retiring what must never be: state, credentials, archives, aliases, cluster-wide kinds, option-like names.
retireCluster:        schema.#Release & _base & {retire: [{kind: "Cluster", name: "app-db"}]}
retirePVC:            schema.#Release & _base & {retire: [{kind: "PersistentVolumeClaim", name: "data"}]}
retireAlias:          schema.#Release & _base & {retire: [{kind: "pvc", name: "data"}]}
retireNamespace:      schema.#Release & _base & {retire: [{kind: "ns", name: "app"}]}
retireExternalSecret: schema.#Release & _base & {retire: [{kind: "ExternalSecret", name: "app-auth-secrets"}]}
retireObjectStore:    schema.#Release & _base & {retire: [{kind: "ObjectStore", name: "app-backup"}]}
retireScheduled:      schema.#Release & _base & {retire: [{kind: "ScheduledBackup", name: "app-nightly"}]}
retireClusterRole:    schema.#Release & _base & {retire: [{kind: "ClusterRole", name: "x"}]}
retireFlagName:       schema.#Release & _base & {retire: [{kind: "Service", name: "--all"}]}
sshOption:            schema.#Release & _base & {api: ssh: "-oProxyCommand=x@y"}
sshBareHost:          schema.#Release & _base & {api: ssh: "node.example"}

// A preview must not take the live host: named `production`, or given production's own host.
previewProduction:       schema.#Release & _base & {preview: "production"}
previewOnProductionHost: schema.#Release & _base & {preview: "rc", hosts: rc: "app.example.com"}
previewOwnHost:          schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.example.com"}

// A preview is never named for a tag production's release pushes (`release`, and `check` for --check --build), nor for what reads as production.
previewRelease: schema.#Release & _base & {preview: "release"}
previewCheck:   schema.#Release & _base & {preview: "check"}
previewProd:    schema.#Release & _base & {preview: "prod"}
previewLive:    schema.#Release & _base & {preview: "live"}

// A public host is lowercase RFC 1123 with at least one dot, production's too.
hostUppercase:       schema.#Release & _base & {preview: "rc", hosts: rc: "Bonk.Example"}
hostTrailingDot:     schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.example.com."}
hostNoDot:           schema.#Release & _base & {preview: "rc", hosts: rc: "rc"}
hostUnderscore:      schema.#Release & _base & {preview: "rc", hosts: rc: "rc_1.app.example.com"}
productionUppercase: schema.#Release & _base & {hosts: production: "App.example.com"}
hostNumericTld:      schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.123"}
// 254 characters, and the same at 253 (which holds).
hostTooLong: schema.#Release & _base & {preview: "rc", hosts: rc: strings.Repeat("a", 63) + "." + strings.Repeat("a", 63) + "." + strings.Repeat("a", 63) + "." + strings.Repeat("a", 58) + ".com"}
hostMaxLength: schema.#Release & _base & {preview: "rc", hosts: rc: strings.Repeat("a", 63) + "." + strings.Repeat("a", 63) + "." + strings.Repeat("a", 63) + "." + strings.Repeat("a", 57) + ".com"}

// A preview with no host of its own is served at <namespace>.<domainSuffix>: that is never production's host either, nor is its origin.
// Each of the host and the origin rule has its own case: the host cases name another origin, so only the host rule can refuse them.
previewDefaultHostIsProduction: schema.#Release & {name: "app", context: "contabo2", api: ssh: "deploy@node.example", preview: "rc", environment: domainSuffix: "example.com", hosts: production: "app-rc.example.com", origin: "https://elsewhere.example.com"}
previewOwnHostIsProductionApartFromOrigin: schema.#Release & _base & {preview: "rc", hosts: rc: "app.example.com", origin: "https://elsewhere.example.com"}
previewOriginIsProduction:      schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.example.com", origin: "https://app.example.com"}

// A service is only what #Service says: no field it does not know, no reserved variable, no seed out of the app.
serviceUnknownField:    schema.#Release & _base & {services: billing: {port: 8688, privileged: true}}
serviceScratchClimbs:   schema.#Release & _base & {services: billing: {port: 8688, scratch: "/a/../b": "1Gi"}}
serviceScratchSize:     schema.#Release & _base & {services: billing: {port: 8688, scratch: "/workspace": "lots"}}
serviceEgressNoPort:    schema.#Release & _base & {services: billing: {port: 8688, egress: [{cidr: "10.0.0.0/8"}]}}
serviceEgressBadCIDR:   schema.#Release & _base & {services: billing: {port: 8688, egress: [{cidr: "everywhere", port: 80}]}}
serviceEgressBoth:         schema.#Release & _base & {services: billing: {port: 8688, egress: [{cidr: "10.0.0.0/8", namespace: "envoy-gateway-system", podLabels: {a: "b"}, port: 80}]}}
serviceEgressNeither:      schema.#Release & _base & {services: billing: {port: 8688, egress: [{port: 80}]}}
serviceEgressNamespace:    schema.#Release & _base & {services: billing: {port: 8688, egress: [{namespace: "kube-system", podLabels: {a: "b"}, port: 80}]}}
serviceEgressNoLabels:     schema.#Release & _base & {services: billing: {port: 8688, egress: [{namespace: "envoy-gateway-system", port: 80}]}}
serviceEgressExceptNs:     schema.#Release & _base & {services: billing: {port: 8688, egress: [{namespace: "envoy-gateway-system", podLabels: {a: "b"}, except: ["10.0.0.0/8"], port: 80}]}}
serviceGoogleProvider:schema.#Release & _base & {services: billing: {port: 8688, google: {provider: "x", serviceAccount: "b@p.iam.gserviceaccount.com"}}}
// PRONTO-1882: jail, google and egress are Studio's builder's alone, refused through #Manifests (the objects themselves).
_google: {provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "b@p.iam.gserviceaccount.com"}
_egress: [{cidr: "10.0.0.0/8", port: 80}]
_nsStudio: {apiVersion: "v1", kind: "Namespace", metadata: name: "studio"}
tenantJail:   (schema.#Manifests & {release: schema.#Release & _base & {services: builder: {port: 8690, jail: true}}, upstream: [_ns]}).objects
tenantGoogle: (schema.#Manifests & {release: schema.#Release & _base & {services: builder: {port: 8690, google: _google}}, upstream: [_ns]}).objects
tenantEgress: (schema.#Manifests & {release: schema.#Release & _base & {services: builder: {port: 8690, egress: _egress}}, upstream: [_ns]}).objects
studioOtherServiceJail:   (schema.#Manifests & {release: schema.#Release & _studio & {services: billing: {port: 8688, jail: true}}, upstream: [_nsStudio]}).objects
studioOtherServiceGoogle: (schema.#Manifests & {release: schema.#Release & _studio & {services: billing: {port: 8688, google: _google}}, upstream: [_nsStudio]}).objects
studioOtherServiceEgress: (schema.#Manifests & {release: schema.#Release & _studio & {services: billing: {port: 8688, egress: _egress}}, upstream: [_nsStudio]}).objects
studioBuilder: (schema.#Manifests & {release: schema.#Release & _studio & {services: builder: {port: 8690, jail: true, google: _google, egress: _egress}}, upstream: [_nsStudio]}).objects
serviceJailNotBool:     schema.#Release & _base & {services: billing: {port: 8688, jail: "yes"}}
serviceReservedEnv:     schema.#Release & _base & {services: billing: {port: 8688, env: SERVICE_JWT: "x"}}
serviceSeedClimbs:      schema.#Release & _base & {services: billing: {port: 8688, files: "/etc/f": "cm", seed: cm: "../x.json"}}
servicePrivilegedPort:  schema.#Release & _base & {services: billing: port: 80}
blobsUnknownField:      schema.#Release & _base & {blobs: {bucket: "b-blobs", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "b@p.iam.gserviceaccount.com", key: "x"}}
serviceDaprPort:        schema.#Release & _base & {services: billing: port: 3500}
serviceMetricsDaprPort: schema.#Release & _base & {services: billing: {port: 8688, metrics: port: 9090}}
serviceSecretReserved:  schema.#Release & _base & {services: billing: {port: 8688, secrets: PORT: "x"}}
serviceFilesDotDot:     schema.#Release & _base & {services: billing: {port: 8688, files: "/etc/../x": "cm"}}
serviceSeedAbsolute:    schema.#Release & _base & {services: billing: {port: 8688, files: "/etc/f": "cm", seed: cm: "/etc/passwd"}}
serviceNamedClock:      schema.#Release & _base & {services: "pulse-clock": port: 8688}
replacesDatabase:       schema.#Release & _base & {replaces: ["database"], services: database: port: 8688} // PRONTO-2365: a core Service is not droppable
replacesCrud:           schema.#Release & _base & {replaces: ["crud"], services: crud: port: 8688}
serviceHealthRelative:  schema.#Release & _base & {services: billing: {port: 8688, health: "auth/keyguard"}} // PRONTO-2361
serviceHealthQuery:     schema.#Release & _base & {services: billing: {port: 8688, health: "/x?a=b"}}
serviceHealthQuote:     schema.#Release & _base & {services: billing: {port: 8688, health: "/x\"; id; \""}}
// PRONTO-2058: a service named for a Service CloudNativePG makes for the release's database Cluster (`<cluster>-r`, `-ro`, `-rw`); `serviceNearDb` is the same release with a name that collides with nothing
_dbCluster: {apiVersion: "postgresql.cnpg.io/v1", kind: "Cluster", metadata: {name: "app-db", namespace: "app"}, spec: {instances: 1}}
_pushedImage: {tag: "release", digest: "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
serviceNamedDbRw: (schema.#Manifests & {
	app:      {name: "app", namespace: "app", image: pushed: "app-db-rw": _pushedImage}
	release:  schema.#Release & _base & {services: "app-db-rw": port: 8688}
	upstream: [_ns, _dbCluster]
}).objects
serviceNearDb: (schema.#Manifests & {
	app:      {name: "app", namespace: "app", image: pushed: "x-db": _pushedImage}
	release:  schema.#Release & _base & {services: "x-db": port: 8688}
	upstream: [_ns, _dbCluster]
}).objects
clockPathQuote:         schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/x\"; id; \""}} // PRONTO-2272
clockPathSubshell:      schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/x$(id)"}}
clockPathBacktick:      schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/x`id`"}}
clockPathSpace:         schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/x y"}}
clockPathQuery:         schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/x?a=b"}}
clockPathDot:           schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/."}} // PRONTO-2304: no . or .. segment
clockPathDotDotFirst:   schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/../x"}}
clockPathDotDotLast:    schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/a/.."}}
clockPathDotMiddle:     schema.#Release & _base & {services: pulse: {port: 8688, clock: path: "/a/./b"}}
clockPathsOk: [for p in ["/poke", "/a.b", "/..a", "/a/b.c/..d", "/"] {(schema.#Release & _base & {services: pulse: {port: 8688, clock: path: p}}).services.pulse.clock.path}]
clockScheduleDaily:     schema.#Release & _base & {services: pulse: {port: 8688, clock: schedule: "0 3 * * *"}} // PRONTO-3841: an interval of the hour only
clockScheduleSeven:     schema.#Release & _base & {services: pulse: {port: 8688, clock: schedule: "*/7 * * * *"}}
clockScheduleWeekdays:  schema.#Release & _base & {services: pulse: {port: 8688, clock: schedule: "* * * * 1-5"}}
plainOrigin:            schema.#Release & _base & {origin: "http://localhost:18080"} // a passkey is bound to an https origin
authHttpIssuer:         schema.#Release & _base & {auth: oidc: OIDC_GOOGLE_ISSUER: "http://id.example.com"} // an issuer is an https origin
authIssuerPath:         schema.#Release & _base & {auth: oidc: OIDC_GOOGLE_INTERNAL: "https://id.example.com/auth"} // and names no path
authClientSecret:       schema.#Release & _base & {auth: oidc: OIDC_G_CLIENT_SECRET: "x"} // a secret is never a setting
authBareHttpIssuer:     schema.#Release & _base & {auth: oidc: OIDC_ISSUER: "http://id.example.com"} // the bare name is an issuer too
authForeignKey:         schema.#Release & _base & {auth: oidc: PATH: "/tmp"} // only OIDC_* settings
authDoorProduction:     schema.#Release & _base & {auth: {origin: "https://localhost:*", rpId: "localhost"}} // production never takes the dev door (PRONTO-2503)
authDoorRpIdProduction: schema.#Release & _base & {auth: rpId: "localhost"}
authDoorPreviewOther:   schema.#Release & _base & {preview: "pr-7", hosts: "pr-7": "pr-7.app.example.com", auth: origin: "https://localhost:*"} // and no preview but the rc
authDoorForeignOrigin:  schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.example.com", auth: origin: "https://evil.example"} // the one origin is the dev door's
authDoorForeignRpId:    schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.example.com", auth: rpId: "app.example.com"}
metricsExportUnknown:   schema.#Release & _base & {metricsExport: {project: "my-project", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "m@p.iam.gserviceaccount.com", key: "x"}}

// A tenant's release (PRONTO-740 S2): the one a namespace's publisher makes, in the namespace its provisioner made. What it may not
// write or ask is refused (the text of each is held by schema_test.nu); a clean one is `tenantClean`.
_tns:  "studio-owner-game-1a2b3c4d"
_thost: "game-game.example.com"
_tbase: {
	name:    *"app" | string
	context: "contabo2"
	api: ssh:          "deploy@node.example"
	hosts: production: _thost
	tenant: {namespace: _tns, host: _thost}
}
_d: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
_tdeploy: {apiVersion: "apps/v1", kind: "Deployment", metadata: {name: "app-crud", namespace: _tns}, spec: template: spec: containers: [{name: "crud", image: "127.0.0.1:5000/\(_tns)/app-crud:release@sha256:\(_d)"}]}
_tgateway: {apiVersion: "gateway.networking.k8s.io/v1", kind: "Gateway", metadata: {name: "app-gateway", namespace: _tns}, spec: listeners: [{name: "http", port: 80, protocol: "HTTP", hostname: _thost}]}
_tm: {
	extra: [...]
	rel: {...}
	_m: schema.#Manifests & {
		release:  schema.#Release & _tbase & rel
		upstream: list.Concat([[_tdeploy, _tgateway], extra])
	}
	objects: _m.objects
}

tenantClean: (_tm & {extra: [], rel: {}}).objects
// A tenant's Cluster with no approved database base pushed (PRONTO-740, Codex): its image is the engine's approved base or nothing.
tenantClusterNoBase: (_tm & {extra: [{apiVersion: "postgresql.cnpg.io/v1", kind: "Cluster", metadata: {name: "app-db", namespace: _tns}, spec: {imageName: "127.0.0.1:5000/\(_tns)/app-database:17@sha256:\(_d)"}}], rel: {}}).objects
// A tenant's database login that is a member of a role that reaches the instance pod or the cluster (#TenantRefusedRoles).
tenantLoginRole: (_tm & {extra: [], rel: {database: logins: reader: inRoles: ["pg_read_server_files"]}}).objects
tenantPreview: (_tm & {extra: [], rel: {preview: "rc", hosts: rc: "rc.example.com"}}).objects
tenantBackups: (_tm & {extra: [], rel: {backups: {bucket: "bkt", path: "p"}}}).objects
tenantCeilingEgress: (_tm & {extra: [], rel: {tenant: egress: [{ports: [{port: 443}]}]}}).objects
tenantStudioBuilderJail: (schema.#Manifests & {
	release:  schema.#Release & _tbase & {name: "studio", services: builder: {port: 8690, jail: true}}
	app:      {name: "studio", namespace: _tns}
	upstream: [{apiVersion: "apps/v1", kind: "Deployment", metadata: {name: "studio-crud", namespace: _tns}, spec: template: spec: containers: [{name: "crud", image: "127.0.0.1:5000/\(_tns)/studio-crud:release@sha256:\(_d)"}]}]
}).objects
tenantClock: (_tm & {extra: [], rel: {services: tick: {port: 9990, clock: {}}}}).objects
tenantBlobs: (_tm & {extra: [], rel: {blobs: {bucket: "bkt-blobs", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "b@p.iam.gserviceaccount.com"}}}).objects
tenantRetireNetworkPolicy: (_tm & {extra: [], rel: {retire: [{kind: "NetworkPolicy", name: "old"}]}}).objects
tenantRetireServiceAccount: (_tm & {extra: [], rel: {retire: [{kind: "ServiceAccount", name: "publisher"}]}}).objects
tenantGatewayHTTPS: (_tm & {extra: [{apiVersion: "gateway.networking.k8s.io/v1", kind: "Gateway", metadata: {name: "other", namespace: _tns}, spec: listeners: [{name: "https", port: 443, protocol: "HTTPS", hostname: _thost}]}], rel: {}}).objects
tenantUnservedKind: (_tm & {extra: [{apiVersion: "v1", kind: "ResourceQuota", metadata: {name: "q", namespace: _tns}}], rel: {}}).objects
tenantExternalImage: (_tm & {extra: [{apiVersion: "apps/v1", kind: "Deployment", metadata: {name: "app-x", namespace: _tns}, spec: template: spec: containers: [{name: "x", image: "docker.io/library/nginx:1@sha256:\(_d)"}]}], rel: {}}).objects
tenantOrigin: (_tm & {extra: [], rel: {origin: "https://other.example.com"}}).objects
// What the schema itself refuses: the buildkitd that is not the tenants', a registry moved, a namespace that is the system's, a namespace with no host.
tenantBuildkitOperator:    schema.#Release & _tbase & {tenant: buildkit: "tcp://127.0.0.1:1234"}
tenantBuildkitOperatorSvc: schema.#Release & _tbase & {tenant: buildkit: "tcp://buildkitd.pronto-buildkit.svc:1234"}
tenantRegistryMoved:       schema.#Release & _tbase & {build: registry: host: "evil.example:5000"}
tenantNamespaceKube:       schema.#Release & _tbase & {tenant: namespace: "kube-system"}
tenantNamespaceRegistry:   schema.#Release & _tbase & {tenant: namespace: "pronto-registry"}
tenantNamespaceDefault:    schema.#Release & _tbase & {tenant: namespace: "default"}
tenantHostMissing:         schema.#Release & {name: "app", context: "contabo2", api: ssh: "deploy@node.example", hosts: production: _thost, tenant: namespace: _tns}

// PRONTO-2251: raw migrations to replay and an initdb script without the text they go before (upstream changed it): refused, not quietly replayed by none.
noAnchor: (schema.#TuneInitdb & {
	release: schema.#Release & _base & {replays: ["680_flags.sql"]}
	in: {
		apiVersion: "batch/v1"
		kind:       "Job"
		metadata: {name: "app-initdb", namespace: "app"}
		spec: template: spec: containers: [{name: "initdb", image: "i", command: ["bash", "-c", "set -e\necho built"]}]
	}
}).out

// PRONTO-2066: a tenant's initdb script without the text its roles step goes in place of (upstream changed it): refused, not run with the superuser-only statements in it.
tenantNoRolesAnchor: (schema.#TuneInitdb & {
	release: schema.#Release & _tbase
	in: {
		apiVersion: "batch/v1"
		kind:       "Job"
		metadata: {name: "app-initdb", namespace: "app"}
		spec: template: spec: containers: [{name: "initdb", image: "i", command: ["bash", "-c", "set -e\necho built"]}]
	}
}).out

// PRONTO-2351: a replay name that is not NNN_snake_case.sql (its collation order and byte order could differ from a fresh database's): refused.
replayBadName:    schema.#Release & _base & {replays: ["680_Flags.sql"]}
replayNoPrefix:   schema.#Release & _base & {replays: ["flags.sql"]}
replayWidePrefix: schema.#Release & _base & {replays: ["0680_flags.sql"]}
replayHyphen:     schema.#Release & _base & {replays: ["680_my-flags.sql"]}
replayDot:        schema.#Release & _base & {replays: ["680_a.b.sql"]}
// A shared prefix: the collation and byte orders of 680_a and 680_b could differ once a name like 680_a_b joins them.
replaySharedPrefix: schema.#Release & _base & {replays: ["680_a.sql", "680_b.sql"]}
// PRONTO-740: the after-migrate list is held to the same name rule.
replayLateBadName:    schema.#Release & _base & {replays: ["721_actor.sql"], replaysAfterMigrate: ["721_Actor.sql"]}


// An app's cluster part (PRONTO-734): only the kinds of #ClusterPartKinds, objects of a namespace or of none as their kind is, a token Secret that
// carries no data, a label nobody else's, no owner or finalizer, a name once, and never a preview's or a tenant's.
_cpObject: {apiVersion: "v1", kind: "Namespace", metadata: name: "studio-system"}
_cp: {objects: [_cpObject]}
clusterPartOk: schema.#Release & _base & {clusterPart: _cp}
clusterPartKindOutside: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "apiextensions.k8s.io/v1", kind: "CustomResourceDefinition", metadata: name: "widgets.acme.io"}]}}
clusterPartPod: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v1", kind: "Pod", metadata: {name: "p", namespace: "x"}}]}}
clusterPartWrongAPI: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v2", kind: "Namespace", metadata: name: "x"}]}}
clusterPartNamespacedWithout: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v1", kind: "ServiceAccount", metadata: name: "x"}]}}
clusterPartClusterScopedInNamespace: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRole", metadata: {name: "x", namespace: "y"}}]}}
clusterPartSecretOpaque: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v1", kind: "Secret", type: "Opaque", metadata: {name: "x", namespace: "y", annotations: "kubernetes.io/service-account.name": "z"}}]}}
clusterPartSecretData: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v1", kind: "Secret", type: "kubernetes.io/service-account-token", data: token: "eA==", metadata: {name: "x", namespace: "y", annotations: "kubernetes.io/service-account.name": "z"}}]}}
clusterPartOwner: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v1", kind: "Namespace", metadata: {name: "x", ownerReferences: [{kind: "Node", name: "n"}]}}]}}
clusterPartFinalizer: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v1", kind: "Namespace", metadata: {name: "x", finalizers: ["x/y"]}}]}}
clusterPartForeignLabel: schema.#Release & _base & {clusterPart: {objects: [{apiVersion: "v1", kind: "Namespace", metadata: {name: "x", labels: "pronto.dev/cluster-part": "other"}}]}}
clusterPartDuplicate: schema.#Release & _base & {clusterPart: {objects: [_cpObject, _cpObject]}}
clusterPartEmpty: schema.#Release & _base & {clusterPart: {objects: []}}
_probeBase: {name: "p1", as: *"system:serviceaccount:app:builder" | string, object: {apiVersion: "v1", kind: "Namespace", metadata: name: "probe"}}
_probe: _probeBase & {expect: "denied", message: "refused"}
clusterPartProbeOk: schema.#Release & _base & {clusterPart: {objects: [_cpObject], probes: [_probe, {name: "p2", as: "system:serviceaccount:app:builder", expect: "admitted", object: {apiVersion: "v1", kind: "Namespace", metadata: name: "probe2"}}]}}
clusterPartProbeTwice: schema.#Release & _base & {clusterPart: {objects: [_cpObject], probes: [_probe, _probe]}}
clusterPartProbeAdmittedMessage: schema.#Release & _base & {clusterPart: {objects: [_cpObject], probes: [_probeBase & {expect: "admitted", message: "refused"}]}}
clusterPartProbeUnnamed: schema.#Release & _base & {clusterPart: {objects: [_cpObject], probes: [_probeBase & {expect: "denied"}]}}
clusterPartProbeNoUser: schema.#Release & _base & {clusterPart: {objects: [_cpObject], probes: [_probeBase & {as: "", expect: "denied"}]}}
clusterPartProbeExpect: schema.#Release & _base & {clusterPart: {objects: [_cpObject], probes: [_probeBase & {expect: "maybe"}]}}
clusterPartPreview: schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com", clusterPart: _cp}
clusterPartTenant: schema.#Release & _base & {tenant: {namespace: "t-1", host: "t1.example.com"}, clusterPart: _cp}

// the label's key and the manager are the app's (a key or manager of another's would adopt and retire that app's objects), and a reference never leaves the part
_cpSA: {apiVersion: "v1", kind: "ServiceAccount", metadata: {name: "b", namespace: "sys"}}
_cpToken: {apiVersion: "v1", kind: "Secret", type: "kubernetes.io/service-account-token", metadata: {name: "t", namespace: "sys", annotations: "kubernetes.io/service-account.name": "b"}}
_cpRole: {apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRole", metadata: name: "r"}
_cpBinding: {apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRoleBinding", metadata: name: "rb", roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: "r"}}
clusterPartRefsOk: schema.#Release & _base & {clusterPart: objects: [_cpSA, _cpToken, _cpRole, _cpBinding]}
clusterPartOtherKey: schema.#Release & _base & {clusterPart: {label: key: "app.kubernetes.io/name", objects: [_cpObject]}}
clusterPartOtherManager: schema.#Release & _base & {clusterPart: {manager: "pronto-other", objects: [_cpObject]}}
clusterPartTokenNoAccount: schema.#Release & _base & {clusterPart: objects: [_cpToken]}
clusterPartTokenOtherNamespace: schema.#Release & _base & {clusterPart: objects: [_cpSA, {apiVersion: "v1", kind: "Secret", type: "kubernetes.io/service-account-token", metadata: {name: "t", namespace: "elsewhere", annotations: "kubernetes.io/service-account.name": "b"}}]}
clusterPartBindingRoleOutside: schema.#Release & _base & {clusterPart: objects: [_cpBinding]}
clusterPartBindingClusterAdmin: schema.#Release & _base & {clusterPart: objects: [_cpRole, {apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRoleBinding", metadata: name: "rb", roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: "cluster-admin"}}]}
clusterPartBindingWrongRoleKind: schema.#Release & _base & {clusterPart: objects: [_cpRole, {apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRoleBinding", metadata: name: "rb", roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "Role", name: "r"}}]}
// no name in the base: a name of _base would be refused on the conflict, not on the reserved-name rule
_cpRel: {context: "contabo2", api: ssh: "deploy@node.example"}
clusterPartAppNamedRelease: schema.#Release & _cpRel & {name: "release", hosts: production: "release.example.com", clusterPart: _cp}
clusterPartAppNamedSops: schema.#Release & _cpRel & {name: "sops", hosts: production: "sops.example.com", clusterPart: _cp}
clusterPartAppNamedRuntime: schema.#Release & _cpRel & {name: "runtime", hosts: production: "runtime.example.com", clusterPart: _cp}
clusterPartAppNamedOidc: schema.#Release & _cpRel & {name: "oidc", hosts: production: "oidc.example.com", clusterPart: _cp}
_cpBindTo: {apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRoleBinding", metadata: name: "rb", roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: "r"}, subjects: [...]}
clusterPartBindingAuthenticated: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "Group", name: "system:authenticated", apiGroup: "rbac.authorization.k8s.io"}]}]}
clusterPartBindingUnauthenticated: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "Group", name: "system:unauthenticated", apiGroup: "rbac.authorization.k8s.io"}]}]}
clusterPartBindingAnonymous: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "User", name: "system:anonymous", apiGroup: "rbac.authorization.k8s.io"}]}]}
clusterPartBindingServiceAccounts: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "Group", name: "system:serviceaccounts", apiGroup: "rbac.authorization.k8s.io"}]}]}
clusterPartBindingServiceAccountsNs: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "Group", name: "system:serviceaccounts:kube-system", apiGroup: "rbac.authorization.k8s.io"}]}]}
clusterPartBindingKubeSA: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "ServiceAccount", name: "default", namespace: "kube-system"}]}]}
clusterPartRoleAggregateLabel: schema.#Release & _base & {clusterPart: objects: [{apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRole", metadata: {name: "r", labels: "rbac.authorization.k8s.io/aggregate-to-admin": "true"}}]}
clusterPartRoleAggregationRule: schema.#Release & _base & {clusterPart: objects: [{apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRole", metadata: name: "r", aggregationRule: clusterRoleSelectors: [{matchLabels: a: "b"}]}]}
clusterPartBindingUserSA: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "User", name: "system:serviceaccount:kube-system:default", apiGroup: "rbac.authorization.k8s.io"}]}]}
clusterPartBindingGroupNodes: schema.#Release & _base & {clusterPart: objects: [_cpRole, _cpBindTo & {subjects: [{kind: "Group", name: "system:nodes", apiGroup: "rbac.authorization.k8s.io"}]}]}
clusterPartKubeNamespace: schema.#Release & _base & {clusterPart: objects: [{apiVersion: "v1", kind: "Namespace", metadata: name: "kube-system"}]}
clusterPartKubeNamespacedObject: schema.#Release & _base & {clusterPart: objects: [{apiVersion: "v1", kind: "ServiceAccount", metadata: {name: "x", namespace: "kube-system"}}]}

// PRONTO-3725: a preview whose containers' limits (and Dapr sidecars', and databases') sum over its quota: two meshed pods, each 150m / 512Mi and a 50m / 128Mi sidecar, against a 300m / 256Mi quota.
_quotaDeploy: {
	apiVersion: "apps/v1"
	kind:       "Deployment"
	metadata: {name: "app-crud", namespace: "app-rc"}
	spec: {
		replicas: 2
		template: metadata: annotations: "dapr.io/enabled": "true"
		template: spec: containers: [{name: "crud", image: "127.0.0.1:5000/app-crud:latest@sha256:0000000000000000000000000000000000000000000000000000000000000000"}]
	}
}
// A preview of PRONTO-3784: crud's CPU is raised alone, its sidecar's too, the rest of the render keeping the preview's defaults.
previewContainerCPU: (schema.#Manifests & {
	release:  schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com", previewYield: containers: crud: {limits: cpu: "500m", sidecar: cpu: "150m"}}
	upstream: [{apiVersion: "v1", kind: "Namespace", metadata: name: "app-rc"}, _quotaDeploy, _quotaCaddy]
}).objects
// the same, with a name no container of the render has
previewContainerCPUUnknown: (schema.#Manifests & {
	release:  schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com", previewYield: containers: nope: {limits: cpu: "500m"}}
	upstream: [{apiVersion: "v1", kind: "Namespace", metadata: name: "app-rc"}, _quotaDeploy, _quotaCaddy]
}).objects
// a second Deployment of the preview's render, off the mesh (no sidecar annotations to set)
_quotaCaddy: {
	apiVersion: "apps/v1"
	kind:       "Deployment"
	metadata: {name: "app-caddy", namespace: "app-rc"}
	spec: {
		replicas: 2
		template: spec: containers: [{name: "caddy", image: "127.0.0.1:5000/app-caddy:latest@sha256:0000000000000000000000000000000000000000000000000000000000000000"}]
	}
}
previewOverQuota: (schema.#Manifests & {
	release:  schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com", previewYield: quota: {cpu: "300m", memory: "256Mi"}}
	upstream: [{apiVersion: "v1", kind: "Namespace", metadata: name: "app-rc"}, _quotaDeploy]
}).objects
previewUnderQuota: (schema.#Manifests & {
	release:  schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"}
	upstream: [{apiVersion: "v1", kind: "Namespace", metadata: name: "app-rc"}, _quotaDeploy]
}).objects
