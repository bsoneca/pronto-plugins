package tests

import (
	"encoding/json"
	"list"
	"strings"

	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// One case per behaviour of schema.#Manifests: a release, the upstream objects, and what the
// engine makes of them. `cue vet -c ./node/engine/tests` holds each one.

_base: {
	name:    "app"
	context: "contabo2"
	api: ssh:          "deploy@node.example"
	hosts: production: "app.example.com"
}

_kinds: {[for o in _production.objects {o.kind}]}

_production: schema.#Manifests & {
	release:  schema.#Release & _base
	upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
}

// o, but for its containers' PGRST_DB_POOL (crudPool, which upstream's render does not set): the one thing the engine adds to crud; and for the readiness and liveness
// probes' timing, which the engine tunes (Release.probes, scale_database.cue holds them).
_withoutPool: {
	in: {...}
	out: {
		for k, v in in if k != "spec" {(k): v}
		spec: {
			for k, v in in.spec if k != "template" {(k): v}
			template: {
				for k, v in in.spec.template if k != "spec" {(k): v}
				spec: {
					for k, v in in.spec.template.spec if k != "containers" {(k): v}
					containers: [for c in in.spec.template.spec.containers {
						for k, v in c if k != "env" && k != "readinessProbe" && k != "livenessProbe" {(k): v}
						if c.env != _|_ {env: [for e in c.env if e.name != "PGRST_DB_POOL" {e}]}
					}]
				}
			}
		}
	}
}

cases: {
	"production: crud gets PGRST_DB_POOL from crudPool, last in its env": {
		_got:  [for o in _production.objects if o.kind == "Deployment" && o.metadata.name == "app-crud" for c in o.spec.template.spec.containers if c.name == "crud" {c.env[len(c.env)-1]}]
		_want: [{name: "PGRST_DB_POOL", value: "32"}]
	}
	"production: the namespace is labelled, nothing else of upstream's changes but the initdb Job's wait (scale_database.cue) and crud's PGRST_DB_POOL (crudPool)": {
		_nsLabels:  [for o in _production.objects if o.kind == "Namespace" {o.metadata.labels}][0]
		_got:       _nsLabels
		_want:      {"pronto.dev/release": "app"}
		_untouched: [for o in _production.objects if o.kind != "Namespace" && o.metadata.name != "app-initdb" {
			if o.kind == "Deployment" {(_withoutPool & {in: o}).out}
			if o.kind != "Deployment" {o}
		}]
		_upstream:  [for o in _production.upstream if o.kind != "Namespace" && o.metadata.name != "app-initdb" {
			if o.kind == "Deployment" {(_withoutPool & {in: o}).out}
			if o.kind != "Deployment" {o}
		}]
		same:       list.MinItems(len(_upstream)) & _untouched
		same:       _upstream
	}
	"production without backups or tenant adds nothing": {
		_got:  len(_production.objects)
		_want: len(_production.upstream)
	}
	"the release's registry and names derive from its parts": {
		_got: {
			ns:       _production.release.namespace
			host:     _production.release.host
			registry: _production.release.environment.registry
			policy:   _production.release.environment.imagePullPolicy
			class:    _production.release.environment.storageClass
		}
		_want: {ns: "app", host: "app.example.com", registry: "127.0.0.1:5000", policy: "IfNotPresent", class: "local-path"}
	}
	"an app that names its registry gets it in every image, with no violation": {
		_custom: schema.#Manifests & {
			release:  schema.#Release & _base & {build: registry: host: "10.0.0.1:5001"}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got:  {registry: _custom.release.environment.registry, violations: _custom.violations}
		_want: {registry: "10.0.0.1:5001", violations: []}
	}
	"the jobs run in jobOrder": {
		_got:  _production.jobs
		_want: ["app-initdb", "app-migrate"]
	}
	"an empty replaysAfterMigrate (the default) renders exactly what a release without the field renders": {
		_empty: schema.#Manifests & {
			release:  schema.#Release & _base & {replaysAfterMigrate: []}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got:  {objects: _empty.objects, jobs: _empty.jobs, violations: _empty.violations}
		_want: {objects: _production.objects, jobs: _production.jobs, violations: _production.violations}
	}
	"PRONTO-740: raw migrations named in replaysAfterMigrate run in the postmigrate Job, after migrate and before restate, in the initdb Job's image": {
		_late: schema.#Manifests & {
			release:  schema.#Release & _base & {replays: ["700_a.sql", "721_actor_reconnect.sql"], replaysAfterMigrate: ["721_actor_reconnect.sql", "700_a.sql"]}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_job:  [for o in _late.objects if o.metadata.name == "app-postmigrate" {o}][0]
		_init: [for o in _late.objects if o.metadata.name == "app-initdb" {o}][0]
		_got: {
			jobs:       _late.jobs
			violations: _late.violations
			image:      _job.spec.template.spec.containers[0].image == _init.spec.template.spec.containers[0].image
			// what bash runs: the kubelet reads `$$` as `$`
			script: strings.Replace(_job.spec.template.spec.containers[0].command[2], "$$", "$", -1)
			others: [for o in _late.objects if o.metadata.name != "app-postmigrate" {o}]
		}
		_want: {
			jobs:       ["app-initdb", "app-migrate", "app-postmigrate"]
			violations: []
			image:      true
			script:     "set -euo pipefail\nexport PGOPTIONS=\"-c pgroll.no_inferred_migrations=TRUE\"\nfor i in $(seq 30); do PGCONNECT_TIMEOUT=2 psql -XtAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done\n  for f in 700_a.sql 721_actor_reconnect.sql; do\n    [ -f /docker-entrypoint-initdb.d/$f ] || { echo \"initdb: $f, a raw migration of the app, is not in the database image\" >&2; exit 1; }\n    for try in 1 2 3; do\n      psql -v ON_ERROR_STOP=1 -Xq -f /docker-entrypoint-initdb.d/$f && break\n      [ $try -lt 3 ] || { echo \"initdb: $f failed three times\" >&2; exit 1; }\n      echo \"initdb: $f failed, trying again\" >&2; sleep 5\n    done\n  done\n"
			others:     _production.objects
		}
	}
	"PRONTO-740: a name in replaysAfterMigrate is left out of the initdb Job's loop and stays in the others'": {
		_script: "marker=x\nif built; then\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh"
		_ran: strings.Replace((schema.#TuneInitdb & {
			release: schema.#Release & _base & {replays: ["680_flags.sql", "721_actor_reconnect.sql"], replaysAfterMigrate: ["721_actor_reconnect.sql"]}
			in: {
				apiVersion: "batch/v1"
				kind:       "Job"
				metadata: {name: "app-initdb", namespace: "app"}
				spec: template: spec: containers: [{name: "initdb", image: "i", command: ["bash", "-c", _script]}]
			}
		}).out.spec.template.spec.containers[0].command[2], "$$", "$", -1)
		_got: {loop: strings.Contains(_ran, "for f in 680_flags.sql; do"), moved: !strings.Contains(_ran, "721_actor_reconnect.sql")}
		_want: {loop: true, moved: true}
	}
	"PRONTO-740: the postmigrate Job is the initdb Job's, renamed, without the selector and the labels the API server adds": {
		_post: schema.#PostMigrateJob & {
			release: schema.#Release & _base & {replays: ["721_a.sql"], replaysAfterMigrate: ["721_a.sql"]}
			in: {
				apiVersion: "batch/v1"
				kind:       "Job"
				metadata: {name: "app-initdb", namespace: "app", labels: {"job-name": "app-initdb", "batch.kubernetes.io/job-name": "app-initdb", "app.kubernetes.io/name": "app"}}
				spec: {
					manualSelector: true
					selector: matchLabels: "batch.kubernetes.io/controller-uid": "x"
					backoffLimit: 0
					template: {
						metadata: labels: {"job-name": "app-initdb", "controller-uid": "x", "app.kubernetes.io/name": "app"}
						spec: containers: [{name: "initdb", image: "i", command: ["bash", "-c", "x"]}]
					}
				}
			}
		}
		_got: {
			name:     _post.out.metadata.name
			labels:   _post.out.metadata.labels
			selector: _post.out.spec.selector == _|_
			manual:   _post.out.spec.manualSelector == _|_
			podLabels: _post.out.spec.template.metadata.labels
			backoff:  _post.out.spec.backoffLimit
		}
		_want: {
			name:      "app-postmigrate"
			labels:    {"app.kubernetes.io/name": "app"}
			selector:  true
			manual:    true
			podLabels: {"app.kubernetes.io/name": "app"}
			backoff:   0
		}
	}
	"PRONTO-740: the default jobOrder runs postmigrate between migrate and restate": {
		_got:  _production.release.jobOrder
		_want: ["initdb", "migrate", "postmigrate", "restate"]
	}
}

// A preview's namespace and host, and no backups in it.
_withBackups: _base & {backups: {bucket: "bkt", path: "app/db", gzip: true}}
_preview: schema.#Manifests & {
	release:  schema.#Release & _withBackups & {preview: "rc", hosts: rc: "rc.example.com"}
	upstream: (_fixture & {ns: "app-rc", host: "rc.example.com", reg: release.environment.registry}).objects
}
_previewNoHost: schema.#Release & _base & {preview: "pr-3"}
_prodBackups: schema.#Manifests & {
	release:  schema.#Release & _withBackups
	upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
}

// The same store with `gzip` off, which an app has until it turns it on (PRONTO-1982).
_prodBackupsOff: schema.#Manifests & {
	release:  schema.#Release & _base & {backups: {bucket: "bkt", path: "app/db"}}
	upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
}

// The same database's backups at Contabo, at Google with a stored key, with the token beside the key, and with the token alone.
_google: {provider: "projects/1/locations/global/workloadIdentityPools/backup-node/providers/node-k3s", serviceAccount: "backup-app@proj-1.iam.gserviceaccount.com", project: "proj-1"}
_googleKey: schema.#Manifests & {
	release:  schema.#Release & _base & {backups: {bucket: "bkt", path: "app/db", gzip: true, google: {}}}
	upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
}
_googleBoth: schema.#Manifests & {
	release:  schema.#Release & _base & {backups: {bucket: "bkt", path: "app/db", gzip: true, google: {token: _google}}}
	upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
}
_googleKeyless: schema.#Manifests & {
	release:  schema.#Release & _base & {backups: {bucket: "bkt", path: "app/db", gzip: true, google: {token: _google, keyless: true}}}
	upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
}
_of: {
	kind: string
	m:    _
	out:  [for o in m.objects if o.kind == kind {o}][0]
}

cases: {
	"a preview has its own namespace and host, and the namespace says it is one": {
		_got: {
			ns:     _preview.release.namespace
			host:   _preview.release.host
			labels: [for o in _preview.objects if o.kind == "Namespace" {o.metadata.labels}][0]
		}
		_want: {ns: "app-rc", host: "rc.example.com", labels: {"pronto.dev/release": "app", "pronto.dev/preview": "rc"}}
	}
	"a preview's origin is https, its own host's (a passkey is bound to it), and a service of its own is told it": {
		_svc: schema.#Manifests & {
			release:  schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com", services: billing: port: 8688}
			upstream: (_fixture & {ns: "app-rc", host: "rc.example.com", reg: release.environment.registry}).objects
			app:      {name: "app", namespace: "app-rc", image: pushed: billing: {tag: "release", digest: "sha256:\(_d)"}}
		}
		_got: {
			origin:  _preview.release.origin
			noHost:  _previewNoHost.origin
			service: [for o in _svc.objects if o.kind == "Deployment" && o.metadata.name == "app-billing" for e in o.spec.template.spec.containers[0].env if e.name == "ORIGIN" {e.value}]
		}
		_want: {origin: "https://rc.example.com", noHost: "https://app-pr-3.bsoneca.com", service: ["https://rc.example.com"]}
	}
	"a preview without a host is served at <namespace>.<domainSuffix>": {
		_got:  _previewNoHost.host
		_want: "app-pr-3.bsoneca.com"
	}
	"backups are emitted in production alone": {
		_got: {
			production: [for o in _prodBackups.objects if o.kind == "ObjectStore" || o.kind == "ScheduledBackup" {o.kind}]
			preview:    [for o in _preview.objects if o.kind == "ObjectStore" || o.kind == "ScheduledBackup" {o.kind}]
			rcPlugins:  [for o in _preview.objects if o.kind == "Cluster" {o.spec.plugins != _|_}][0]
		}
		_want: {production: ["ObjectStore", "ScheduledBackup"], preview: [], rcPlugins: false}
	}
	"backups name the store, the archiver and the credentials as the fork did": {
		_store: [for o in _prodBackups.objects if o.kind == "ObjectStore" {o}][0]
		_sched: [for o in _prodBackups.objects if o.kind == "ScheduledBackup" {o}][0]
		_db:    [for o in _prodBackups.objects if o.kind == "Cluster" {o}][0]
		_got: {
			store:    _store.metadata.name
			dest:     _store.spec.configuration.destinationPath
			secret:   _store.spec.configuration.s3Credentials.accessKeyId.name
			retain:   _store.spec.retentionPolicy
			schedule: _sched.metadata.name
			method:   _sched.spec.method
			plugin:   _db.spec.plugins[0].parameters.barmanObjectName
			wal:      _db.spec.plugins[0].isWALArchiver
		}
		_want: {store: "app-backup", dest: "s3://bkt/app/db", secret: "app-backup-s3", retain: "30d", schedule: "app-nightly", method: "plugin", plugin: "app-backup", wal: true}
	}
	"every store is gzip for base backups and WAL and is cleaned every 6 hours, whatever the store": {
		_got: [for m in [_prodBackups, _googleKey, _googleBoth, _googleKeyless] {
			let o = (_of & {kind: "ObjectStore", "m": m}).out
			true & (({data: o.spec.configuration.data, wal: o.spec.configuration.wal, sidecar: o.spec.instanceSidecarConfiguration}) == (_gzipEvery))
		}]
		// logLevel is what the API server adds: stated, so the file equals the live object.
		_gzipEvery: {data: {compression: "gzip"}, wal: {compression: "gzip"}, sidecar: {retentionPolicyIntervalSeconds: 21600, logLevel: "info"}}
		_want: [true, true, true, true]
	}
	"with gzip off the store has no compression and no sidecar block, as the engine wrote it before, and the Cluster is the one gzip on gives (PRONTO-1982)": {
		_store: (_of & {kind: "ObjectStore", m: _prodBackupsOff}).out
		_got: {
			dataCompression: [if _store.spec.configuration.data != _|_ {_store.spec.configuration.data}]
			walCompression:  [if _store.spec.configuration.wal != _|_ {_store.spec.configuration.wal}]
			sidecar:         [if _store.spec.instanceSidecarConfiguration != _|_ {_store.spec.instanceSidecarConfiguration}]
			keys:            [for k, _ in _store.spec {k}]
			cluster:         true & (((_of & {kind: "Cluster", m: _prodBackupsOff}).out) == ((_of & {kind: "Cluster", m: _prodBackups}).out))
		}
		_want: {dataCompression: [], walCompression: [], sidecar: [], keys: ["configuration", "retentionPolicy"], cluster: true}
	}
	"a store at Contabo renders as before, apart from gzip and its cleaning interval": {
		_store: (_of & {kind: "ObjectStore", m: _prodBackups}).out
		_got:   true & ((_store) == (_expected))
		_expected: {
			apiVersion: "barmancloud.cnpg.io/v1"
			kind:       "ObjectStore"
			metadata: {name: "app-backup", namespace: "app"}
			spec: {
				configuration: {
					destinationPath: "s3://bkt/app/db"
					endpointURL:     "https://usc1.contabostorage.com"
					s3Credentials: {
						accessKeyId:     {name: "app-backup-s3", key: "ACCESS_KEY_ID"}
						secretAccessKey: {name: "app-backup-s3", key: "ACCESS_SECRET_KEY"}
					}
					data: compression: "gzip"
					wal: compression:  "gzip"
				}
				retentionPolicy: "30d"
				instanceSidecarConfiguration: {retentionPolicyIntervalSeconds: 21600, logLevel: "info"}
			}
		}
		_want: true
	}
	"a stored key at Google changes only the store: the Cluster renders exactly as it did at Contabo, so no pod is replaced": {
		_store: (_of & {kind: "ObjectStore", m: _googleKey}).out.spec
		_got: {
			cluster: true & (((_of & {kind: "Cluster", m: _googleKey}).out) == ((_of & {kind: "Cluster", m: _prodBackups}).out))
			others:  true & (([for o in _googleKey.objects if o.kind != "ObjectStore" {o}]) == ([for o in _prodBackups.objects if o.kind != "ObjectStore" {o}]))
			store:   true & ((_store) == (_expected))
		}
		// A Google store keeps 21 days; Contabo's keeps 30.
		_expected: {
			configuration: {
				destinationPath: "gs://bkt/app/db"
				googleCredentials: applicationCredentials: {name: "app-backup-gcs", key: "credentials.json"}
				data: compression: "gzip"
				wal: compression:  "gzip"
			}
			retentionPolicy: "21d"
			instanceSidecarConfiguration: {retentionPolicyIntervalSeconds: 21600, logLevel: "info"}
		}
		_want: {cluster: true, others: true, store: true}
	}
	"the token beside the key changes only the Cluster and adds the credential file: its store is the stored key's": {
		_c:   (_of & {kind: "Cluster", m: _googleBoth}).out
		_k:   (_of & {kind: "Cluster", m: _prodBackups}).out
		_cfg: (_of & {kind: "ConfigMap", m: _googleBoth}).out
		_got: {
			store:  true & (((_of & {kind: "ObjectStore", m: _googleBoth}).out) == ((_of & {kind: "ObjectStore", m: _googleKey}).out))
			// the Cluster is Contabo's but for the two fields the token needs
			spec:   true & (({for k, v in _c.spec if k != "projectedVolumeTemplate" && k != "env" {(k): v}}) == (_k.spec))
			volume: true & ((_c.spec.projectedVolumeTemplate) == (_volume))
			env:    true & ((_c.spec.env) == (_env))
			// the ConfigMap the volume asks for is the one that is rendered
			asked:  _c.spec.projectedVolumeTemplate.sources[1].configMap.name
			made:   _cfg.metadata.name
			file:   _cfg.data."credentials.json"
			secret: _googleBoth.release.backups.credentials
		}
		_volume: sources: [
			{serviceAccountToken: {path: "token", audience: "backup-node", expirationSeconds: 3600}},
			{configMap: {name: "app-backup-google", items: [{key: "credentials.json", path: "credentials.json"}]}},
		]
		_env: [
			{name: "GOOGLE_APPLICATION_CREDENTIALS", value: "/projected/credentials.json"},
			{name: "GOOGLE_CLOUD_PROJECT", value: "proj-1"},
		]
		_want: {
			store: true, spec: true, volume: true, env: true
			asked: "app-backup-google"
			made:  "app-backup-google"
			file: json.Marshal({
				type:               "external_account"
				audience:           "//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/backup-node/providers/node-k3s"
				subject_token_type: "urn:ietf:params:oauth:token-type:jwt"
				token_url:          "https://sts.googleapis.com/v1/token"
				credential_source: file: "/projected/token"
				service_account_impersonation_url: "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/backup-app@proj-1.iam.gserviceaccount.com:generateAccessToken"
			})
			secret: "app-backup-gcs"
		}
	}
	"the token alone switches the store to the pod's own sign-in and the release reads no Secret: its Cluster is the token and key's": {
		// barman-cloud refuses a Google store with no `googleCredentials`; `gkeEnvironment` and no key leave the pod's own environment to sign in.
		_store: (_of & {kind: "ObjectStore", m: _googleKeyless}).out.spec
		_got: {
			cluster: true & (((_of & {kind: "Cluster", m: _googleKeyless}).out) == ((_of & {kind: "Cluster", m: _googleBoth}).out))
			file:    true & (((_of & {kind: "ConfigMap", m: _googleKeyless}).out) == ((_of & {kind: "ConfigMap", m: _googleBoth}).out))
			store:   true & ((_store) == (_expected))
			secret:  _googleKeyless.release.backups.credentials
		}
		_expected: {
			configuration: {
				destinationPath: "gs://bkt/app/db"
				googleCredentials: gkeEnvironment: true
				data: compression: "gzip"
				wal: compression:  "gzip"
			}
			retentionPolicy: "21d"
			instanceSidecarConfiguration: {retentionPolicyIntervalSeconds: 21600, logLevel: "info"}
		}
		_want: {cluster: true, file: true, store: true, secret: null}
	}
	"a Google store under database.backup, the path Studio takes, is the same store": {
		_t: _tuned & {release: database: backup: {bucket: "bkt", path: "app/db", google: {token: _google, keyless: true}}}
		_got: {
			dest:  [for o in _t.objects if o.kind == "ObjectStore" {o.spec.configuration.destinationPath}][0]
			creds: [for o in _t.objects if o.kind == "ObjectStore" {o.spec.configuration.googleCredentials}][0]
			env:   [for e in _t.cluster.spec.env {e.name}]
			maps:  [for o in _t.objects if o.kind == "ConfigMap" && o.metadata.name == "app-backup-google" {o.metadata.name}]
		}
		_want: {dest: "gs://bkt/app/db", creds: {gkeEnvironment: true}, env: ["GOOGLE_APPLICATION_CREDENTIALS", "GOOGLE_CLOUD_PROJECT"], maps: ["app-backup-google"]}
	}
	"a tenant gets a quota, a limit range and no more": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _base & {tenant: quota: pods: 12}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got: {
			added: [for o in _t.objects if o.kind == "ResourceQuota" || o.kind == "LimitRange" {"\(o.kind)/\(o.metadata.name)"}]
			pods:  [for o in _t.objects if o.kind == "ResourceQuota" {o.spec.hard.pods}][0]
			count: len(_t.objects)
		}
		_want: {added: ["ResourceQuota/app-quota", "LimitRange/app-quota"], pods: 12, count: len(_production.upstream) + 2}
	}
	"a tenant's extra egress is one more NetworkPolicy": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _base & {tenant: egress: [{ports: [{port: 443}]}]}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got:  [for o in _t.objects if o.kind == "NetworkPolicy" {o.metadata.name}]
		_want: ["app-tenant-egress"]
	}
	// The rc's Google start answered 500: upstream's backends policy left auth no egress to its broker.
	"a sign-in broker past the cluster gives auth, alone, TCP 443 to the internet and nothing private: production's live policy": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _base & {auth: oidc: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com", OIDC_GOOGLE_INTERNAL: "https://id.bonkchess.com"}}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got: [for o in _t.objects if o.kind == "NetworkPolicy" {{name: o.metadata.name, labels: o.metadata.labels, spec: o.spec}}]
		_want: [{
			name:   "app-auth-oidc-egress"
			labels: {"app.kubernetes.io/name": "app", "app.kubernetes.io/instance": "app", "app.kubernetes.io/managed-by": "cue"}
			spec: {
				podSelector: matchLabels: {"app.kubernetes.io/component": "auth", "app.kubernetes.io/name": "app"}
				policyTypes: ["Egress"]
				egress: [{
					ports: [{port: 443, protocol: "TCP"}]
					to:    [{ipBlock: {cidr: "0.0.0.0/0", except: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16"]}}]
				}]
			}
		}]
	}
	"auth gets no egress of its own without a broker: no auth.oidc, or one naming no issuer": {
		_none: schema.#Manifests & {
			release:  schema.#Release & _base
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_noIssuer: schema.#Manifests & {
			release:  schema.#Release & _base & {auth: oidc: OIDC_LEGACY_COOKIE: "off"}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got: {
			none:     [for o in _none.objects if o.kind == "NetworkPolicy" && o.metadata.name == "app-auth-oidc-egress" {o}]
			noIssuer: [for o in _noIssuer.objects if o.kind == "NetworkPolicy" && o.metadata.name == "app-auth-oidc-egress" {o}]
		}
		_want: {none: [], noIssuer: []}
	}
	// The rc's /e/ and analytics answered 502: upstream's caddy policy has no egress past the cluster.
	"a door with https upstreams gives caddy, alone, TCP 443 to the internet and nothing private": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _base & {doorEgress: true}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got: [for o in _t.objects if o.kind == "NetworkPolicy" {{name: o.metadata.name, spec: o.spec}}]
		_want: [{
			name: "app-caddy-egress"
			spec: {
				podSelector: matchLabels: {"app.kubernetes.io/component": "caddy", "app.kubernetes.io/name": "app"}
				policyTypes: ["Egress"]
				egress: [{
					ports: [{port: 443, protocol: "TCP"}]
					to:    [{ipBlock: {cidr: "0.0.0.0/0", except: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16"]}}]
				}]
			}
		}]
	}
	"a door without https upstreams gets no egress of its own": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _base
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got:  [for o in _t.objects if o.kind == "NetworkPolicy" && o.metadata.name == "app-caddy-egress" {o}]
		_want: []
	}
	"retire names a kind and a name, never a Cluster": {
		_ok:   schema.#Release & _base & {retire: [{kind: "Deployment", name: "app-old"}]}
		_got:  len(_ok.retire)
		_want: 1
	}
	"the door gets a Dapr configuration of its own, with invocation alone allowed: the shared one stays for crud and the rest": {
		_dapr: (schema.#Manifests & {
			release: schema.#Release & _base
			upstream: [
				{apiVersion: "v1", kind: "Namespace", metadata: name: "app"},
				{apiVersion: "dapr.io/v1alpha1", kind: "Configuration", metadata: {name: "app-dapr-config", namespace: "app", labels: {"app.kubernetes.io/name": "app"}}, spec: {tracing: samplingRate: "1", metric: enabled: true}},
				for n in ["caddy", "crud"] {
					apiVersion: "apps/v1"
					kind:       "Deployment"
					metadata:   {name: "app-\(n)", namespace: "app"}
					spec:       {replicas: 1, template: {metadata: {labels: component: n, annotations: {"dapr.io/enabled": "true", "dapr.io/app-id": n, "dapr.io/config": "app-dapr-config"}}, spec: containers: [{name: n, image: "127.0.0.1:5000/app-\(n):latest@sha256:\(_digest)"}]}}
				},
			]
		}).objects
		_digest: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
		_caddy:  [for o in _dapr if o.kind == "Deployment" && o.metadata.name == "app-caddy" {o}][0]
		_crud:   [for o in _dapr if o.kind == "Deployment" && o.metadata.name == "app-crud" {o}][0]
		_shared: [for o in _dapr if o.kind == "Configuration" && o.metadata.name == "app-dapr-config" {o}][0]
		_own:    [for o in _dapr if o.kind == "Configuration" && o.metadata.name == "app-caddy-invoke-only" {o}][0]
		_got: {
			caddyConfig:  _caddy.spec.template.metadata.annotations."dapr.io/config"
			caddyOtherOK: _caddy.spec.template.metadata.annotations."dapr.io/app-id"
			crudConfig:   _crud.spec.template.metadata.annotations."dapr.io/config"
			sharedHasAPI: _shared.spec.api != _|_
			allowed:      _own.spec.api.allowed
			tracing:      _own.spec.tracing.samplingRate
			count:        len(_dapr)
		}
		_want: {
			caddyConfig:  "app-caddy-invoke-only"
			caddyOtherOK: "caddy"
			crudConfig:   "app-dapr-config"
			sharedHasAPI: false
			allowed:      [{name: "invoke", version: "v1.0", protocol: "http"}, {name: "invoke", version: "v1.0", protocol: "grpc"}]
			tracing:      "1"
			count:        5
		}
	}
	"without the shared Dapr configuration upstream emits, the door is neither retargeted nor given one": {
		_none: (schema.#Manifests & {
			release: schema.#Release & _base
			upstream: [
				{apiVersion: "v1", kind: "Namespace", metadata: name: "app"},
				{
					apiVersion: "apps/v1"
					kind:       "Deployment"
					metadata:   {name: "app-caddy", namespace: "app"}
					spec:       {replicas: 1, template: {metadata: {labels: component: "caddy", annotations: {"dapr.io/config": "elsewhere"}}, spec: containers: [{name: "caddy", image: "127.0.0.1:5000/app-caddy:latest@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]}}
				},
			]
		}).objects
		_got: {
			count:  len(_none)
			config: [for o in _none if o.kind == "Deployment" {o.spec.template.metadata.annotations."dapr.io/config"}][0]
		}
		_want: {count: 2, config: "elsewhere"}
	}
	"a Deployment or a Configuration with fields absent is given what the door needs, not refused": {
		_bare: (schema.#Manifests & {
			release: schema.#Release & _base
			upstream: [
				{apiVersion: "v1", kind: "Namespace", metadata: name: "app"},
				{apiVersion: "dapr.io/v1alpha1", kind: "Configuration", metadata: {name: "app-dapr-config", namespace: "app"}},
				{
					apiVersion: "apps/v1"
					kind:       "Deployment"
					metadata:   {name: "app-caddy", namespace: "app"}
					spec:       {replicas: 1, template: {metadata: labels: component: "caddy", spec: containers: [{name: "caddy", image: "127.0.0.1:5000/app-caddy:latest@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}]}}
				},
			]
		}).objects
		_got: {
			config: [for o in _bare if o.kind == "Deployment" {o.spec.template.metadata.annotations."dapr.io/config"}][0]
			labels: [for o in _bare if o.kind == "Deployment" {o.spec.template.metadata.labels.component}][0]
			guard:  [for o in _bare if o.kind == "Configuration" && o.metadata.name == "app-caddy-invoke-only" {o.spec.api.allowed[0].name}][0]
		}
		_want: {config: "app-caddy-invoke-only", labels: "caddy", guard: "invoke"}
	}
}

// Every case's `got` holds `want`. A regular field, so `cue vet` sees an incomplete or failing case (cue 0.16 reports nothing of a hidden one).
held: {for n, c in cases {(n): c._got & c._want}}

// Node.auth.oidc (PRONTO-740 H0c): Bonk's override holds, and a release without one has no `auth` at all (every other app's render is as it was).
authOverride: (schema.#Release & _base & {auth: oidc: {OIDC_GOOGLE_ISSUER: "https://id.bonkchess.com", OIDC_GOOGLE_INTERNAL: "https://id.bonkchess.com", OIDC_LEGACY_COOKIE: "off"}}).auth.oidc
authAbsent:   true & ((schema.#Release & _base).auth == _|_)

// Node.auth.origin and rpId (PRONTO-2503): the dev door, on the rc alone. The rc carries both, and a release that names none, an rc included, has no `auth`.
authDoorRc:     true & ((schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.example.com", auth: {origin: "https://localhost:*", rpId: "localhost"}}).auth == {origin: "https://localhost:*", rpId: "localhost"})
authDoorAbsent: true & ((schema.#Release & _base & {preview: "rc", hosts: rc: "rc.app.example.com"}).auth == _|_)
