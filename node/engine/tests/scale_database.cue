package tests

import (
	"list"
	"strings"

	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// What a release says of replicas, resources and the database: patches over upstream's Deployments and Cluster
// (the fixture's are upstream's shapes), and refused where they name nothing.

_tuned: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {hosts: rc: "rc.example.com"} & {probes: enabled: true} & release
		upstream:  (_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects
	}
	objects:    _m.objects
	violations: _m.violations
	replicas:   {for o in _m.objects if o.kind == "Deployment" {(o.metadata.name): o.spec.replicas}}
	cluster:    [for o in _m.objects if o.kind == "Cluster" {o}][0]
	crud:       [for o in _m.objects if o.kind == "Deployment" && o.metadata.name == "app-crud" {o}][0]
}
// A Dapr Resiliency as upstream renders it, with the timeout policy and app targets PRONTO-3695 strips.
_resiliency: {
	apiVersion: "dapr.io/v1alpha1"
	kind:       "Resiliency"
	metadata:   {name: "app-resiliency", namespace: "app"}
	spec: {
		policies: timeouts: incoming: "60s", outgoing: "30s"
		targets:  apps: [{name: "app-crud"}]
	}
}
// A ConfigMap, which #Tune must leave alone.
_configmap: {
	apiVersion: "v1"
	kind:       "ConfigMap"
	metadata:   {name: "crud-config", namespace: "app"}
	data:       {"secret": "s"}
}

// _tuned with a ticker whose environment is envFrom alone (a ConfigMap's keys, unknown at render time).
_tunedEnvFrom: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {hosts: rc: "rc.example.com"} & release
		upstream: [for o in (_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects {
			if o.metadata.name != "app-ticker" {o}
			if o.metadata.name == "app-ticker" {
				for k, v in o if k != "spec" {(k): v}
				spec: {
					for k, v in o.spec if k != "template" {(k): v}
					template: spec: containers: [{name: "ticker", image: o.spec.template.spec.containers[0].image, envFrom: [{configMapRef: name: "ticker-env"}]}]
				}
			}
		}]
	}
	violations: _m.violations
}
_tunedPreview: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"} & release
		upstream:  (_fixture & {ns: "app-rc", host: "rc.example.com", reg: "127.0.0.1:5000"}).objects
	}
	replicas: {for o in _m.objects if o.kind == "Deployment" {(o.metadata.name): o.spec.replicas}}
	cluster:  [for o in _m.objects if o.kind == "Cluster" {o}][0]
}

_initdbOf: {
	command: [...string]
	replays: [...string] | *[]
	out: (schema.#TuneInitdb & {release: schema.#Release & _base & {"replays": replays}, in: {
		apiVersion: "batch/v1"
		kind:       "Job"
		metadata:   {name: "app-initdb", namespace: "app"}
		spec: template: spec: containers: [{name: "initdb", image: "i", "command": command}]
	}}).out.spec.template.spec.containers[0]
	// what bash runs: the kubelet reads `$$` in a command as `$` (the engine doubles every `$`, #TuneInitdb)
	ran: strings.Replace(out.command[2], "$$", "$", -1)
}

cases: {
	"with probes off every container keeps upstream's own readiness and liveness probes, and containerProbes is refused (PRONTO-1982)": {
		_up: (_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects
		_m: schema.#Manifests & {
			"release": schema.#Release & _base & {hosts: rc: "rc.example.com"}
			upstream:  _up
		}
		_c:  {for o in _m.objects if o.kind == "Deployment" {(o.metadata.name): o.spec.template.spec.containers[0]}}
		_u:  {for o in _up if o.kind == "Deployment" {(o.metadata.name): o.spec.template.spec.containers[0]}}
		_bad: (schema.#Manifests & {
			"release": schema.#Release & _base & {hosts: rc: "rc.example.com", containerProbes: crud: readiness: timeout: 2}
			upstream:  _up
		}).violations
		_badNumbers: (schema.#Manifests & {
			"release": schema.#Release & _base & {hosts: rc: "rc.example.com", probes: liveness: timeout: 9}
			upstream:  _up
		}).violations
		_got: {
			crudReady:  _c["app-crud"].readinessProbe
			caddyLive:  _c["app-caddy"].livenessProbe
			electric:   _c["app-electric"].livenessProbe
			bad:        _bad
			badNumbers: _badNumbers
		}
		_want: {
			crudReady: _u["app-crud"].readinessProbe
			caddyLive: _u["app-caddy"].livenessProbe
			electric:  _u["app-electric"].livenessProbe
			bad:       [=~"^containerProbes tunes probes the engine leaves as upstream renders them: set probes.enabled: true"]
			badNumbers: [=~"^probes.readiness and probes.liveness tune probes the engine leaves as upstream renders them: set probes.enabled: true"]
		}
	}
	"invoked apps serve through discovery expiry and daprd shutdown, with time left to exit": {
		_got: {for svc in ["crud", "auth", "plain"] {
			let pod = (schema.#TuneDeployment & {
				release: _base
				in: {
					metadata: name: "app-\(svc)"
					spec: template: {
						if svc != "plain" {metadata: annotations: {"dapr.io/enabled": "true", "dapr.io/app-port": "3000"}}
						if svc == "crud" {metadata: annotations: "dapr.io/block-shutdown-duration": "20s"}
						if svc == "auth" {metadata: annotations: {"dapr.io/block-shutdown-duration": "40s", "dapr.io/graceful-shutdown-seconds": "9"}}
						spec: {
							terminationGracePeriodSeconds: 30
							containers: [{name: svc, lifecycle: preStop: sleep: seconds: 15}]
						}
					}
				}
			}).out.spec.template
			(svc): {
				if svc != "plain" {
					block: pod.metadata.annotations["dapr.io/block-shutdown-duration"]
					graceful: pod.metadata.annotations["dapr.io/graceful-shutdown-seconds"]
				}
				sleep: pod.spec.containers[0].lifecycle.preStop.sleep.seconds
				grace: pod.spec.terminationGracePeriodSeconds
			}
		}}
		_want: {
			crud: {block: "30s", graceful: "5", sleep: >(30+5), grace: >sleep}
			auth: {block: "40s", graceful: "9", sleep: >(40+9), grace: >sleep}
			plain: {sleep: 15, grace: 30}
		}
	}
	"a liveness grace: the app's beats upstream's own probe's, upstream's beats the default, and none is longer than the pod's, which a meshed pod's drain sets (PRONTO-4900)": {
		_tune: {
			_in: {}
			_rel: {...}
			out: (schema.#TuneDeployment & {
				release: _base & {probes: enabled: true} & _rel
				in: {
					metadata: name: "app-crud"
					spec: template: {
						metadata: annotations: {"dapr.io/enabled": "true", "dapr.io/app-port": "3000"}
						spec: containers: [{name: "crud", readinessProbe: {httpGet: {path: "/r", port: 3000}, periodSeconds: 5}, livenessProbe: {httpGet: {path: "/l", port: 3000}, _in}}]
					}
				}
			}).out.spec.template.spec
		}
		_live: {
			default:  (_tune & {_rel: {}}).out.containers[0].livenessProbe.terminationGracePeriodSeconds
			capped:   (_tune & {_rel: probes: liveness: grace: 90}).out.containers[0].livenessProbe.terminationGracePeriodSeconds
			app:      (_tune & {_rel: containerProbes: crud: liveness: grace: 20}).out.containers[0].livenessProbe.terminationGracePeriodSeconds
			upstream: (_tune & {_in: terminationGracePeriodSeconds: 7, _rel: {}}).out.containers[0].livenessProbe.terminationGracePeriodSeconds
			appOver:  (_tune & {_in: terminationGracePeriodSeconds: 7, _rel: containerProbes: crud: liveness: grace: 12}).out.containers[0].livenessProbe.terminationGracePeriodSeconds
			pod:      (_tune & {_rel: {}}).out.terminationGracePeriodSeconds
		}
		_got:  _live
		_want: {default: 10, capped: 51, app: 20, upstream: 7, appOver: 12, pod: 51}
	}
	"an initdb command that is not bash -c script is left as upstream renders it, whatever its length": {
		_got: {
			none:   (_initdbOf & {command: []}).out.command
			one:    (_initdbOf & {command: ["/initdb.sh"]}).out.command
			shell:  (_initdbOf & {command: ["sh", "-x", "y"]}).out.command
			longer: (_initdbOf & {command: ["sh", "-c", "a", "b"]}).out.command
		}
		_want: {
			none:   []
			one:    ["/initdb.sh"]
			shell:  ["sh", "-x", "y"]
			longer: ["sh", "-c", "a", "b"]
		}
	}
	"the initdb Job waits for the database to take a connection before upstream's script, and nothing else of it changes": {
		_job: [for o in (_tuned & {release: {}}).objects if o.kind == "Job" && o.metadata.name == "app-initdb" {o}][0]
		_got: {
			command: [for i, a in _job.spec.template.spec.containers[0].command {[if i == 2 {strings.Replace(a, "$$", "$", -1)}, a][0]}]
			image:   _job.spec.template.spec.containers[0].image
		}
		_want: {
			command: ["bash", "-c", "export PGOPTIONS=\"-c pgroll.no_inferred_migrations=TRUE\"\nfor i in $(seq 30); do PGCONNECT_TIMEOUT=2 psql -XtAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done\nset -euo pipefail\necho built\ndocker_process_init_files /docker-entrypoint-initdb.d/*"]
			image:   =~"app-database:17@sha256:"
		}
	}
	"PRONTO-2251: the initdb Job replays the app's raw migrations after upstream's 005 to 008, on an already built database, before it ends": {
		_script: "marker=x\nif built; then\n  for f in 005_a.sql; do psql -f $f; done\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh\nfresh"
		_got:    (_initdbOf & {command: ["bash", "-c", _script], replays: ["680_flags.sql", "780_turmas.sql"]}).ran
		_want:   "export PGOPTIONS=\"-c pgroll.no_inferred_migrations=TRUE\"\nfor i in $(seq 30); do PGCONNECT_TIMEOUT=2 psql -XtAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done\nmarker=x\nif built; then\n  for f in 005_a.sql; do psql -f $f; done\n  for f in 680_flags.sql 780_turmas.sql; do\n    [ -f /docker-entrypoint-initdb.d/$f ] || { echo \"initdb: $f, a raw migration of the app, is not in the database image\" >&2; exit 1; }\n    for try in 1 2 3; do\n      psql -v ON_ERROR_STOP=1 -Xq -f /docker-entrypoint-initdb.d/$f && break\n      [ $try -lt 3 ] || { echo \"initdb: $f failed three times\" >&2; exit 1; }\n      echo \"initdb: $f failed, trying again\" >&2; sleep 5\n    done\n  done\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh\nfresh"
	}
	"an initdb container of an app with raw migrations carries the keys upstream renders and no others (the anchor check is not emitted, or a server dry run rejects the Job)": {
		_script: "marker=x\nif built; then\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh"
		_got:    list.SortStrings([for k, _ in (_initdbOf & {command: ["bash", "-c", _script], replays: ["680_flags.sql"]}).out {k}])
		_want:   ["command", "image", "name"]
	}
	"PRONTO-2351: raw migrations listed out of order replay sorted by name, as a fresh database runs them": {
		_script: "marker=x\nif built; then\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh"
		_got:    strings.Contains((_initdbOf & {command: ["bash", "-c", _script], replays: ["796_og.sql", "009_api_regrant.sql", "680_flags.sql", "674_session.sql"]}).out.command[2], "for f in 009_api_regrant.sql 674_session.sql 680_flags.sql 796_og.sql; do")
		_want:   true
	}
	"an app with no raw migrations gets upstream's script, only after the wait": {
		_got:  (_initdbOf & {command: ["bash", "-c", "a\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh"]}).ran
		_want: "export PGOPTIONS=\"-c pgroll.no_inferred_migrations=TRUE\"\nfor i in $(seq 30); do PGCONNECT_TIMEOUT=2 psql -XtAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done\na\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh"
	}
	"the initdb script reaches bash byte for byte: the engine doubles every `$`, which the kubelet reads as one (upstream's DO $$ reached psql as DO $, aprende 2026-12-07)": {
		_wait: "export PGOPTIONS=\"-c pgroll.no_inferred_migrations=TRUE\"\nfor i in $$(seq 30); do PGCONNECT_TIMEOUT=2 psql -XtAc 'SELECT 1' >/dev/null 2>&1 && break; sleep 2; done\n"
		_got:  (_initdbOf & {command: ["bash", "-c", "f() { psql \"$@\"; }\nDO $$ BEGIN PERFORM 1; END $$;"]}).out.command[2]
		_want: _wait + "f() { psql \"$$@\"; }\nDO $$$$ BEGIN PERFORM 1; END $$$$;"
	}
	"a script upstream already doubled (bonisoft3/pronto#31) is doubled once, never twice: bash would read a $$ as its process id": {
		_raw:     (_initdbOf & {command: ["bash", "-c", "f() { psql \"$@\"; }\nDO $$ BEGIN PERFORM 1; END $$;"]}).out.command[2]
		_doubled: (_initdbOf & {command: ["bash", "-c", "f() { psql \"$$@\"; }\nDO $$$$ BEGIN PERFORM 1; END $$$$;"]}).out.command[2]
		_got:     _doubled
		_want:    _raw
	}
	"a doubled script still takes the raw migrations' replay before its anchor": {
		_script: "marker=$$x\nif built; then\n  exit 0\nfi\nsource /usr/local/bin/docker-entrypoint.sh"
		_ran:    (_initdbOf & {command: ["bash", "-c", _script], replays: ["680_flags.sql"]}).ran
		_got:    strings.Contains(_ran, "marker=$x\nif built; then\n  for f in 680_flags.sql; do\n") && !strings.Contains(_ran, "$$")
		_want:   true
	}
	"scale sets the named Deployments' replicas and leaves the rest as upstream renders them": {
		_got:  (_tuned & {release: scale: {"app-crud": {replicas: 3, preview: 2}, "app-caddy": {replicas: 2}}}).replicas
		_want: {"app-crud": 3, "app-caddy": 2, "app-ticker": 1, "app-electric": 1}
	}
	"in a preview scale takes its preview number, and a Deployment with none keeps upstream's": {
		_got:  (_tunedPreview & {release: scale: {"app-crud": {replicas: 3, preview: 2}, "app-caddy": {replicas: 3}}}).replicas
		_want: {"app-crud": 2, "app-caddy": 1, "app-ticker": 1, "app-electric": 1}
	}
	"the default replicas apply to every Deployment but a single writer's, which only scale names": {
		_prod: (_tuned & {release: {replicas: 3, scale: "app-ticker": replicas: 2}}).replicas
		_rc:   (_tunedPreview & {release: {replicas: 3, previewReplicas: 2}}).replicas
		_got:  {prod: _prod, rc: _rc}
		_want: {prod: {"app-crud": 3, "app-caddy": 3, "app-ticker": 2, "app-electric": 1}, rc: {"app-crud": 2, "app-caddy": 2, "app-ticker": 1, "app-electric": 1}}
	}
	"a Deployment that joins the mesh gets Dapr's looser sidecar probes unless it sets its own, and one that does not join gets none": {
		_m: (_tuned & {release: {daprProbes: liveness: period: 30}}).objects
		_ann: {for o in _m if o.kind == "Deployment" {(o.metadata.name): [if o.spec.template.metadata != _|_ for k, v in o.spec.template.metadata.annotations if strings.HasPrefix(k, "dapr.io/sidecar-") {k + "=" + v}]}}
		_got:  list.SortStrings(_ann["app-crud"])
		_want: ["dapr.io/sidecar-liveness-probe-period-seconds=30", "dapr.io/sidecar-liveness-probe-threshold=5", "dapr.io/sidecar-liveness-probe-timeout-seconds=5", "dapr.io/sidecar-readiness-probe-period-seconds=10", "dapr.io/sidecar-readiness-probe-threshold=5", "dapr.io/sidecar-readiness-probe-timeout-seconds=5"]
	}
	"a container with a liveness probe gets a startup probe of its handler and the release's timing, one with a readiness probe alone or its own startup probe is left, and Electric alone is Recreate": {
		_m: (_tuned & {release: startupProbe: threshold: 60}).objects
		_d: {for o in _m if o.kind == "Deployment" {(o.metadata.name): o}}
		_got: {
			caddy:    _d["app-caddy"].spec.template.spec.containers[0].startupProbe
			crud:     _d["app-crud"].spec.template.spec.containers[0].startupProbe != _|_
			electricProbe: _d["app-electric"].spec.template.spec.containers[0].startupProbe
			electric: _d["app-electric"].spec.strategy
			ticker:   _d["app-ticker"].spec.strategy
			crudStrategy: _d["app-crud"].spec.strategy != _|_
		}
		_want: {
			caddy: {httpGet: {path: "/health", port: 8080}, periodSeconds: 5, timeoutSeconds: 5, failureThreshold: 60}
			crud:         false
			electricProbe: {tcpSocket: {port: 3000}, failureThreshold: 7}
			electric:     {type: "Recreate"}
			ticker:       {type: "Recreate"}
			crudStrategy: false
		}
	}
	"a preview yields to production: its pods run under the preview class with the preview's CPU, production's keep the app's": {
		_crud: {for n, d in {prod: (_tuned & {release: previewYield: {priorityClass: "yield", requests: {cpu: "40m", memory: "80Mi"}, limits: cpu: "200m", database: requests: cpu: "150m"}}), rc: (_tunedPreview & {release: previewYield: {priorityClass: "yield", requests: {cpu: "40m", memory: "80Mi"}, limits: cpu: "200m", database: requests: cpu: "150m"}})} {(n): [for o in d._m.objects if o.kind == "Deployment" && o.metadata.name == "app-crud" || o.kind == "Deployment" && o.metadata.name == "app-electric" {o}]}}
		_got: {
			rc: [for o in _crud.rc {{name: o.metadata.name, class: o.spec.template.spec.priorityClassName, cpu: o.spec.template.spec.containers[0].resources.requests.cpu, limit: o.spec.template.spec.containers[0].resources.limits.cpu, mem: o.spec.template.spec.containers[0].resources.requests.memory}}]
			prod: [for o in _crud.prod {{class: o.spec.template.spec.priorityClassName != _|_, res: o.spec.template.spec.containers[0].resources != _|_}}]
		}
		_want: {
			rc: [{name: "app-crud", class: "yield", cpu: "40m", limit: "200m", mem: "64Mi"}, {name: "app-electric", class: "yield", cpu: "40m", limit: "200m", mem: "80Mi"}]
			prod: [{class: false, res: true}, {class: false, res: false}]
		}
	}
	"a preview's database is as many instances as previewInstances says, under the preview class and its own CPU; production's stays as the release says": {
		_rc:   (_tunedPreview & {release: {database: {instances: 3, previewInstances: 2}, previewYield: {priorityClass: "yield", requests: {cpu: "40m", memory: "80Mi"}, limits: cpu: "200m", database: requests: cpu: "150m"}}}).cluster.spec
		_prod: (_tuned & {release: database: {instances: 3, previewInstances: 2}}).cluster.spec
		_got: {rc: {n: _rc.instances, class: _rc.priorityClassName, cpu: _rc.resources.requests.cpu}, prod: {n: _prod.instances, class: _prod.priorityClassName != _|_, res: _prod.resources != _|_}}
		_want: {rc: {n: 2, class: "yield", cpu: "150m"}, prod: {n: 3, class: false, res: false}}
	}
	"scale beats the default": {
		_got:  (_tuned & {release: {replicas: 3, crudPool: 10, scale: "app-crud": replicas: 5}}).replicas
		_want: {"app-crud": 5, "app-caddy": 3, "app-ticker": 1, "app-electric": 1}
	}
	"Electric is a single writer: the defaults leave it at one and scale refuses it": {
		_got: {
			default: (_tuned & {release: replicas: 3}).replicas."app-electric"
			scaled:  (_tuned & {release: scale: "app-electric": replicas: 3}).violations
		}
		_want: {default: 1, scaled: [=~"^scale names app-electric, a single writer"]}
	}
	"a login named for one of upstream's roles, or whose objects the render has, is refused": {
		_got: [
			(_tuned & {release: database: logins: electric: inRoles: []}).violations,
			(_tuned & {release: database: logins: postgres: inRoles: []}).violations,
		]
		_want: [[=~"^database.logins names electric, a role of upstream's own"], [=~"^database.logins names postgres, a role of upstream's own"]]
	}
	"scale naming a Deployment the render has not is refused": {
		_got:  (_tuned & {release: scale: "app-nope": replicas: 2}).violations
		_want: [=~"^scale names app-nope, which is no Deployment of the render"]
	}
	"a container's resources replace the fields named and keep upstream's others, in the container alone": {
		_crud: (_tuned & {release: containerResources: crud: {requests: memory: "256Mi", limits: {cpu: "1", memory: "512Mi"}}}).crud
		_got: {
			resources: _crud.spec.template.spec.containers[0].resources
			init:      _crud.spec.template.spec.initContainers[0]
		}
		_want: {
			resources: {requests: {cpu: "50m", memory: "256Mi"}, limits: {cpu: "1", memory: "512Mi"}}
			init:      {name: "wait", image: =~"^127.0.0.1:5000/app-crud:latest@sha256:"}
		}
	}
	"a container with no resources upstream gets what the release names": {
		_got:  [for o in (_tuned & {release: containerResources: ticker: limits: memory: "1Gi"}).objects if o.metadata.name == "app-ticker" {o.spec.template.spec.containers[0].resources}][0]
		_want: {limits: memory: "1Gi"}
	}
	"containerResources naming no container is refused, postgres excepted": {
		_got:  (_tuned & {release: {database: {}, containerResources: {nope: limits: cpu: "1", postgres: limits: cpu: "1"}}}).violations
		_want: ["containerResources names nope, which is no container of the render's Deployments (or postgres)"]
	}
	"componentEnv appends to a container's own variables in upstream's order, and gives a container with none one": {
		_r:   (_tuned & {release: componentEnv: {electric: {CLEANUP_REPLICATION_SLOTS_ON_SHUTDOWN: "true", ELECTRIC_TEMPORARY_REPLICATION_SLOT_USE_RANDOM_NAME: "true"}, crud: CRUD_X: "1"}})
		_env: {for o in _r.objects if o.kind == "Deployment" {(o.metadata.name): [for c in o.spec.template.spec.containers if c.env != _|_ for e in c.env {[if e.value != _|_ {"\(e.name)=\(e.value)"}, e.name][0]}]}}
		_got: {violations: _r.violations, electric: _env["app-electric"], crud: _env["app-crud"], caddy: _env["app-caddy"], kept: _r.crud.spec.template.spec.containers[0].env[0]}
		_want: {
			violations: []
			electric:   ["ELECTRIC_PORT=3000", "CLEANUP_REPLICATION_SLOTS_ON_SHUTDOWN=true", "ELECTRIC_TEMPORARY_REPLICATION_SLOT_USE_RANDOM_NAME=true"]
			crud:       ["CRUD_SECRET", "CRUD_X=1", "PGRST_DB_POOL=32"]
			caddy:      ["PRONTO_DOOR_BIND=0.0.0.0"]
			kept:       {name: "CRUD_SECRET", valueFrom: configMapKeyRef: {name: "crud-config", key: "secret"}}
		}
	}
	"crudPool gives crud's PGRST_DB_POOL, after the container's own variables": {
		_r:   _tuned
		_env: [for c in _r.crud.spec.template.spec.containers if c.env != _|_ for e in c.env {[if e.value != _|_ {"\(e.name)=\(e.value)"}, e.name][0]}]
		_got: {env: _env, violations: _r.violations}
		_want: {
			env:        ["CRUD_SECRET", "PGRST_DB_POOL=32"]
			violations: []
		}
	}
	"crudPool names the pool crud runs with": {
		_got: [for e in (_tuned & {release: crudPool: 16}).crud.spec.template.spec.containers[0].env if e.name == "PGRST_DB_POOL" {e.value}][0]
		_want: "16"
	}
	"crudPool is crud's own: componentEnv may not name the pool": {
		_got:  (_tuned & {release: componentEnv: crud: PGRST_DB_POOL: "5"}).violations
		_want: ["componentEnv.crud names PGRST_DB_POOL: the pool is crudPool's"]
	}
	"a pool past three quarters of max_connections, across crud's replicas and a rollout's surge pod, is refused": {
		_got:  (_tuned & {release: {crudPool: 100, scale: "app-crud": replicas: 3, database: parameters: max_connections: "200"}}).violations
		_want: ["crudPool 100 x 4 crud pods (3 and 1 in a rollout) exceeds three quarters of max_connections (200)"]
	}
	"three quarters of max_connections is 150: 75 with a crud replica and its surge fits, 76 is refused": {
		_got: {
			fits:    (_tuned & {release: {crudPool: 75, scale: "app-crud": replicas: 1, database: parameters: max_connections: "200"}}).violations
			refused: (_tuned & {release: {crudPool: 76, scale: "app-crud": replicas: 1, database: parameters: max_connections: "200"}}).violations
		}
		_want: {fits: [], refused: ["crudPool 76 x 2 crud pods (1 and 1 in a rollout) exceeds three quarters of max_connections (200)"]}
	}
	"Bonk Chess's shape (3 crud, max_connections 200) fits": {
		_got:  (_tuned & {release: {crudPool: 32, scale: "app-crud": replicas: 3, database: parameters: max_connections: "200"}}).violations
		_want: []
	}
	"max_connections the engine cannot read as a whole number is refused, never fallen back from": {
		_got:  (_tuned & {release: {scale: "app-crud": replicas: 1, database: parameters: max_connections: "1e2"}}).violations
		_want: ["database.parameters.max_connections is 1e2: the engine reads a whole number"]
	}
	"the pool is crud's alone: no other container gets a PGRST_DB_POOL": {
		_got: [for o in _tuned.objects if o.kind == "Deployment" for c in o.spec.template.spec.containers if c.name != "crud" if c.env != _|_ for e in c.env if e.name == "PGRST_DB_POOL" {"\(o.metadata.name)/\(c.name)"}]
		_want: []
	}
	"an empty componentEnv for a container with no env adds none": {
		_r:    (_tuned & {release: componentEnv: ticker: {}})
		_got:  {violations: _r.violations, env: [for o in _r.objects if o.metadata.name == "app-ticker" {o.spec.template.spec.containers[0].env != _|_}][0]}
		_want: {violations: [], env: false}
	}
	"componentEnv naming a container whose environment is envFrom is refused": {
		_got:  (_tunedEnvFrom & {release: componentEnv: ticker: X: "1"}).violations
		_want: ["componentEnv names ticker, whose environment comes from envFrom: its names cannot be checked"]
	}
	"componentEnv naming no container is refused": {
		_got:  (_tuned & {release: componentEnv: nope: X: "1"}).violations
		_want: ["componentEnv names nope, which is no container of upstream's Deployments"]
	}
	"componentEnv naming a variable the container already sets is refused, caddy's engine-added ones included": {
		_got: [
			(_tuned & {release: componentEnv: electric: ELECTRIC_PORT: "3001"}).violations,
			(_tuned & {release: componentEnv: caddy: PRONTO_DOOR_BIND: "127.0.0.1"}).violations,
		]
		_want: [
			["componentEnv.electric names ELECTRIC_PORT, which app-electric already sets: componentEnv adds variables, never replaces one"],
			["componentEnv.caddy names PRONTO_DOOR_BIND, which app-caddy already sets: componentEnv adds variables, never replaces one"],
		]
	}
	"componentEnv.auth refuses an OIDC_ variable": {
		_got:  [for v in (_tuned & {release: componentEnv: auth: OIDC_X: "1"}).violations if strings.HasPrefix(v, "componentEnv.auth names") {v}]
		_want: ["componentEnv.auth names OIDC_X: an OIDC_ setting is auth.oidc's, whose clients render.nu registers"]
	}
	"a database that is set but asks for little changes little: one instance, CloudNativePG's own stop settings stay": {
		_c: (_tuned & {release: database: {}}).cluster
		_got: {
			instances: _c.spec.instances
			storage:   _c.spec.storage
			params:    _c.spec.postgresql.parameters
			sync:      _c.spec.postgresql.synchronous != _|_
			smart:     _c.spec.smartShutdownTimeout != _|_
			stop:      _c.spec.stopDelay != _|_
			delay:     _c.spec.switchoverDelay != _|_
			pdb:       _c.spec.enablePDB != _|_
			slots:     _c.spec.replicationSlots != _|_
			update:    _c.spec.primaryUpdateStrategy != _|_
			roles:     len(_c.spec.managed.roles)
		}
		_want: {
			instances: 1
			storage:   {size: "1Gi", storageClass: "local-path"}
			params:    {wal_level: "logical", max_connections: "200", max_replication_slots: "128"}
			sync:      false
			smart:     false
			stop:      false
			delay:     false
			pdb:       false
			slots:     false
			update:    false
			roles:     2
		}
	}
	"a database of three: standbys, synchronous commit, slots, a switchover, a volume and its WAL cap, the app's parameters": {
		_c: (_tuned & {release: database: {instances: 3, storage: "4Gi", parameters: max_connections: "300"}}).cluster
		_got: {
			instances: _c.spec.instances
			size:      _c.spec.storage.size
			class:     _c.spec.storage.storageClass
			params:    _c.spec.postgresql.parameters
			sync:      _c.spec.postgresql.synchronous
			smart:     _c.spec.smartShutdownTimeout
			update:    [_c.spec.primaryUpdateStrategy, _c.spec.primaryUpdateMethod]
			delay:     _c.spec.switchoverDelay
			slots:     _c.spec.replicationSlots
			pdb:       _c.spec.enablePDB
		}
		_want: {
			instances: 3
			size:      "4Gi"
			class:     "local-path"
			params:    {wal_level: "logical", max_connections: "300", max_replication_slots: "128", max_slot_wal_keep_size: "1024MB"}
			sync:      {method: "any", number: 1, dataDurability: "preferred"}
			smart:     0
			update:    ["unsupervised", "switchover"]
			delay:     120
			slots: highAvailability: enabled: true
			pdb: true
		}
	}
	"PRONTO-2918: an input Cluster that names switchoverDelay (3600) renders 120 where there are several instances, and keeps its own value with one": {
		_in: [for o in (_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects if o.kind == "Cluster" {o}][0]
		_with: _in & {spec: switchoverDelay: 3600}
		_out: {
			three: (schema.#TuneCluster & {in: _with, release: schema.#Release & _base & {database: instances: 3}}).out.spec.switchoverDelay
			one:   (schema.#TuneCluster & {in: _with, release: schema.#Release & _base & {database: {}}}).out.spec.switchoverDelay
		}
		_got:  _out
		_want: {three: 120, one: 3600}
	}
	"a database's synchronous settings, PDB, slots and shutdown are the app's to change": {
		_c:    (_tuned & {release: database: {instances: 2, enablePDB: false, haSlots: false, smartShutdown: 30, synchronous: {number: 1, dataDurability: "required"}}}).cluster
		_got:  {pdb: _c.spec.enablePDB, slots: _c.spec.replicationSlots.highAvailability.enabled, smart: _c.spec.smartShutdownTimeout, durability: _c.spec.postgresql.synchronous.dataDurability}
		_want: {pdb: false, slots: false, smart: 30, durability: "required"}
	}
	"the primary Lease's timings are written only where named, and a Cluster that names none renders without the field": {
		_bare:  (_tuned & {release: database: {instances: 3}}).cluster
		_named: (_tuned & {release: database: {instances: 3, primaryLease: {leaseDurationSeconds: 30, renewDeadlineSeconds: 20, retryPeriodSeconds: 5}}}).cluster
		_got: {
			bare:  _bare.spec.primaryLease != _|_
			named: _named.spec.primaryLease
			// everything else is the bare database's, so naming the timings moves nothing else
			rest: {for k, v in _named.spec if k != "primaryLease" {(k): v}} == {for k, v in _bare.spec {(k): v}}
		}
		_want: {
			bare:  false
			named: {leaseDurationSeconds: 30, renewDeadlineSeconds: 20, retryPeriodSeconds: 5}
			rest:  true
		}
	}
	"stopElectric is off unless named, and naming it changes nothing a release renders": {
		_release: schema.#Release & _base
		_got: {
			// read through an interpolation, which resolves a default: an open disjunction would unify with _want and hide a changed default
			off:  "\((_release & {database: {}}).database.stopElectric)"
			on:   "\((_release & {database: stopElectric: true}).database.stopElectric)"
			same: (_tuned & {release: database: stopElectric: true}).objects == (_tuned & {release: database: {}}).objects
		}
		_want: {off: "false", on: "true", same: true}
	}
	"primaryLease timings CloudNativePG would refuse are refused at render": {
		_got: [
			(_tuned & {release: database: primaryLease: {leaseDurationSeconds: 20, renewDeadlineSeconds: 20, retryPeriodSeconds: 5}}).violations,
			(_tuned & {release: database: primaryLease: {leaseDurationSeconds: 30, renewDeadlineSeconds: 6, retryPeriodSeconds: 5}}).violations,
			(_tuned & {release: database: primaryLease: {leaseDurationSeconds: 30, renewDeadlineSeconds: 7, retryPeriodSeconds: 5}}).violations,
		]
		_want: [
			["database.primaryLease 20, 20 and 5 s: CloudNativePG needs leaseDurationSeconds > renewDeadlineSeconds > 1.2 x retryPeriodSeconds"],
			["database.primaryLease 30, 6 and 5 s: CloudNativePG needs leaseDurationSeconds > renewDeadlineSeconds > 1.2 x retryPeriodSeconds"],
			[],
		]
	}
	"postgres's resources go to the Cluster, and without a database set they are refused": {
		_got: {
			resources: (_tuned & {release: {database: {}, containerResources: postgres: {requests: cpu: "500m"}}}).cluster.spec.resources
			refused:   (_tuned & {release: containerResources: postgres: {requests: cpu: "500m"}}).violations
		}
		_want: {resources: {requests: cpu: "500m"}, refused: ["containerResources.postgres needs `database` to be set, even as {}"]}
	}
	"each login is a managed role, a generated password and the Secret the operator reads": {
		_t:      _tuned & {release: database: logins: analytics_reader: inRoles: ["analytics_viewer"]}
		_role:   [for r in _t.cluster.spec.managed.roles if r.name == "analytics_reader" {r}][0]
		_secret: [for o in _t.objects if o.kind == "ExternalSecret" && o.metadata.name == "app-analytics-reader-db" {o}][0]
		_gen:    [for o in _t.objects if o.kind == "Password" {o}][0]
		_got: {
			roles:  [for r in _t.cluster.spec.managed.roles {r.name}]
			role:   _role
			secret: {name: _secret.metadata.name, user: _secret.spec.target.template.data.username, url: _secret.spec.target.template.data.url, from: _secret.spec.dataFrom[0].sourceRef.generatorRef.name, key: _secret.spec.dataFrom[0].rewrite[0].regexp.target}
			gen:    _gen.metadata.name
			clean:  _t.violations
		}
		_want: {
			roles:  ["electric", "authenticator", "analytics_reader"]
			role:   {name: "analytics_reader", ensure: "present", login: true, inherit: true, inRoles: ["analytics_viewer"], passwordSecret: name: "app-analytics-reader-db"}
			secret: {name: "app-analytics-reader-db", user: "analytics_reader", url: "postgres://analytics_reader:{{ .ANALYTICS_READER_PASSWORD }}@database:5432/app?sslmode=disable", from: "app-analytics-reader-password", key: "ANALYTICS_READER_PASSWORD"}
			gen:    "app-analytics-reader-password"
			clean:  []
		}
	}
	"database.backup is the release's backups: one store, one schedule, the archiver on the Cluster": {
		_t: _tuned & {release: database: backup: {bucket: "bkt", path: "app/db"}}
		_got: {
			kinds:  [for o in _t.objects if o.kind == "ObjectStore" || o.kind == "ScheduledBackup" {o.kind}]
			plugin: _t.cluster.spec.plugins[0].parameters.barmanObjectName
			dest:   [for o in _t.objects if o.kind == "ObjectStore" {o.spec.configuration.destinationPath}][0]
		}
		_want: {kinds: ["ObjectStore", "ScheduledBackup"], plugin: "app-backup", dest: "s3://bkt/app/db"}
	}
	"a preview runs as many database instances as it is told, and no backups": {
		_c:    (_tunedPreview & {release: database: {instances: 3, backup: {bucket: "bkt", path: "app/db"}}}).cluster
		_got:  {instances: _c.spec.instances, plugins: _c.spec.plugins != _|_}
		_want: {instances: 3, plugins: false}
	}
	"the migrate Job gets an init container of its own image, environment and mounts that waits for the database (pg_isready, no $( in its command), and its entrypoint is left alone": {
		_job: {
			apiVersion: "batch/v1"
			kind:       "Job"
			metadata: {name: "app-migrate", namespace: "app"}
			spec: template: spec: {
				restartPolicy: "Never"
				containers: [{name: "migrate", image: "m@sha256:1", imagePullPolicy: "IfNotPresent", env: [{name: "PGHOST", value: "database"}], envFrom: [{secretRef: name: "s"}], volumeMounts: [{name: "v", mountPath: "/v"}], securityContext: runAsNonRoot: true}]
			}
		}
		_o: (schema.#TuneJobWait & {in: _job}).out
		_got: {
			init:   [for c in _o.spec.template.spec.initContainers {{name: c.name, image: c.image, env: c.env, policy: c.imagePullPolicy, envFrom: c.envFrom, mounts: c.volumeMounts, security: c.securityContext, waits: strings.Contains(c.command[2], "pg_isready -d") && strings.Contains(c.command[2], "-eq 3 ]") && strings.Contains(c.command[2], "command -v pg_isready") && !strings.Contains(c.command[2], "$(")}}]
			main:   _o.spec.template.spec.containers
			policy: _o.spec.template.spec.restartPolicy
		}
		_want: {
			init:   [{name: "wait-database", image: "m@sha256:1", env: [{name: "PGHOST", value: "database"}], policy: "IfNotPresent", envFrom: [{secretRef: name: "s"}], mounts: [{name: "v", mountPath: "/v"}], security: runAsNonRoot: true, waits: true}]
			main:   [{name: "migrate", image: "m@sha256:1", imagePullPolicy: "IfNotPresent", env: [{name: "PGHOST", value: "database"}], envFrom: [{secretRef: name: "s"}], volumeMounts: [{name: "v", mountPath: "/v"}], securityContext: runAsNonRoot: true}]
			policy: "Never"
		}
	}
	"#Tune puts the wait on the release's migrate Job, ahead of an init container it already has, and on no other Job": {
		_t: _tuned & {release: {}}
		_mig: [for o in _t.objects if o.kind == "Job" && o.metadata.name == "app-migrate" {o}][0]
		_ini: [for o in _t.objects if o.kind == "Job" && o.metadata.name == "app-initdb" {o}][0]
		_air: (schema.#Tune & {release: schema.#Release & _base, in: {
			apiVersion: "batch/v1"
			kind:       "Job"
			metadata: {name: "app-airlock-upgrade", namespace: "app"}
			spec: template: spec: containers: [{name: "airlock-upgrade", image: "a"}]
		}}).out
		_with: (schema.#Tune & {release: schema.#Release & _base, in: {
			apiVersion: "batch/v1"
			kind:       "Job"
			metadata: {name: "app-migrate", namespace: "app"}
			spec: template: spec: {initContainers: [{name: "prior", image: "p"}], containers: [{name: "migrate", image: "m"}]}
		}}).out
		_got: {
			names:   [for c in _mig.spec.template.spec.initContainers {c.name}]
			waits:   _mig.spec.template.spec.initContainers[0].image == _mig.spec.template.spec.containers[0].image
			initdb:  _ini.spec.template.spec.initContainers != _|_
			ordered: [for c in _with.spec.template.spec.initContainers {c.name}]
			airlock: [for c in _air.spec.template.spec.initContainers {c.name}]
		}
		_want: {names: ["wait-database"], waits: true, initdb: false, ordered: ["wait-database", "prior"], airlock: ["wait-database"]}
	}
	"PRONTO-3695: a Dapr Resiliency leaves Dapr empty (spec {policies: {}, targets: {}}) with its apiVersion, kind and metadata, and a ConfigMap passes through unchanged": {
		_res:  (schema.#Tune & {release: schema.#Release & _base, in: _resiliency}).out
		_want: {
			apiVersion: "dapr.io/v1alpha1"
			kind:       "Resiliency"
			metadata: {name: "app-resiliency", namespace: "app"}
			specKeys: ["policies", "targets"]
			policies: []
			targets: []
			cmKind: "ConfigMap"
			cmMeta: {name: "crud-config", namespace: "app"}
			cmData: ["secret=s"]
		}
		_cm:     (schema.#Tune & {release: schema.#Release & _base, in: _configmap}).out
		_got: {
			apiVersion: _res.apiVersion
			kind:       _res.kind
			metadata:   _res.metadata
			specKeys: [for k, _ in _res.spec {k}]
			policies: [for k, _ in _res.spec.policies {k}]
			targets: [for k, _ in _res.spec.targets {k}]
			cmKind: _cm.kind
			cmMeta: _cm.metadata
			cmData: [for k, v in _cm.data {"\(k)=\(v)"}]
		}
	}
	// PRONTO-4900: the app containers' probes. The release's defaults (readiness 5 s period, 3 s timeout, 3 misses; liveness 10 s, 5 s, 3) raise a timeout and fill what upstream left unset; a patient probe keeps its own longer timeout and its period.
	"the probes' defaults raise a short timeout, fill a missing period and threshold, keep a patient probe's own numbers, and add no probe": {
		_m: (_tuned & {release: {}}).objects
		_c: {for o in _m if o.kind == "Deployment" {(o.metadata.name): o.spec.template.spec.containers[0]}}
		_got: {
			caddyLive:     _c["app-caddy"].livenessProbe
			electricLive:  _c["app-electric"].livenessProbe
			crudReady:     _c["app-crud"].readinessProbe
			crudLive:      _c["app-crud"].livenessProbe != _|_
			tickerProbes:  _c["app-ticker"].readinessProbe != _|_ || _c["app-ticker"].livenessProbe != _|_
		}
		_want: {
			caddyLive:    {httpGet: {path: "/health", port: 8080}, initialDelaySeconds: 5, periodSeconds: 10, timeoutSeconds: 5, failureThreshold: 3, terminationGracePeriodSeconds: 10}
			electricLive: {httpGet: {path: "/v1/health", port: 3000}, periodSeconds: 10, timeoutSeconds: 5, failureThreshold: 3, terminationGracePeriodSeconds: 10}
			crudReady:    {httpGet: {path: "/health", port: 3000}, periodSeconds: 30, timeoutSeconds: 30, failureThreshold: 3}
			crudLive:     false
			tickerProbes: false
		}
	}
	"an app's own numbers beat upstream's and the release's, for its container alone": {
		_m: (_tuned & {release: {probes: readiness: timeout: 2, containerProbes: {crud: readiness: {period: 4, timeout: 1, threshold: 6}, caddy: liveness: {timeout: 8, threshold: 5, grace: 4}}}}).objects
		_c: {for o in _m if o.kind == "Deployment" {(o.metadata.name): o.spec.template.spec.containers[0]}}
		_got: {
			crudReady:  _c["app-crud"].readinessProbe
			caddyLive:  _c["app-caddy"].livenessProbe
			electric:   _c["app-electric"].livenessProbe
		}
		_want: {
			crudReady: {httpGet: {path: "/health", port: 3000}, periodSeconds: 4, timeoutSeconds: 1, failureThreshold: 6}
			caddyLive: {httpGet: {path: "/health", port: 8080}, initialDelaySeconds: 5, periodSeconds: 10, timeoutSeconds: 8, failureThreshold: 5, terminationGracePeriodSeconds: 4}
			electric:  {httpGet: {path: "/v1/health", port: 3000}, periodSeconds: 10, timeoutSeconds: 5, failureThreshold: 3, terminationGracePeriodSeconds: 10}
		}
	}
	"a liveness probe is only the one an app names for a container that has none, with a startup probe of its handler: no other container gains one": {
		_m: (_tuned & {release: containerProbes: crud: liveness: {httpGet: {path: "/live", port: 3001}, timeout: 4}}).objects
		_c: {for o in _m if o.kind == "Deployment" {(o.metadata.name): o.spec.template.spec.containers[0]}}
		_got: {
			crudLive:    _c["app-crud"].livenessProbe
			crudStartup: _c["app-crud"].startupProbe
			crudReady:   _c["app-crud"].readinessProbe.periodSeconds
			tickerLive:  _c["app-ticker"].livenessProbe != _|_
		}
		_want: {
			crudLive:    {httpGet: {path: "/live", port: 3001}, periodSeconds: 10, timeoutSeconds: 4, failureThreshold: 3, terminationGracePeriodSeconds: 10}
			crudStartup: {httpGet: {path: "/live", port: 3001}, periodSeconds: 5, timeoutSeconds: 5, failureThreshold: 30}
			crudReady:   30
			tickerLive:  false
		}
	}
	"a liveness probe's grace is the probe's own terminationGracePeriodSeconds, never longer than the pod's": {
		_m: (_tuned & {release: probes: liveness: grace: 90}).objects
		_c: {for o in _m if o.kind == "Deployment" {(o.metadata.name): o.spec.template.spec.containers[0]}}
		_got: {
			caddy:    _c["app-caddy"].livenessProbe.terminationGracePeriodSeconds
			podGrace: [for o in _m if o.kind == "Deployment" && o.metadata.name == "app-caddy" {[if o.spec.template.spec.terminationGracePeriodSeconds != _|_ {o.spec.template.spec.terminationGracePeriodSeconds}, 30][0]}][0]
		}
		_want: {caddy: 30, podGrace: 30}
	}
	"a readiness probe passes whose numbers are upstream's own, equal as they are (timeout and period both 30), and a release that tunes nothing is clean": {
		_got:  (_tuned & {release: {}}).violations
		_want: []
	}
	"a readiness timeout at or over its period is refused by the final numbers: an app's timeout alone, a default that raises it, and a period lowered under it": {
		_got: [
			(_tuned & {release: containerProbes: crud: readiness: timeout: 31}).violations,
			(_tuned & {release: probes: readiness: timeout: 40}).violations,
			(_tuned & {release: containerProbes: crud: readiness: period: 2}).violations,
			(_tuned & {release: containerProbes: crud: readiness: {period: 5, timeout: 5}}).violations,
			(_tuned & {release: containerProbes: crud: readiness: {period: 5, timeout: 4}}).violations,
		]
		_want: [
			[=~"^app-crud: container crud's readiness timeout 31 is not below its period 30"],
			[=~"^app-crud: container crud's readiness timeout 40 is not below its period 30"],
			[=~"^app-crud: container crud's readiness timeout 30 is not below its period 2"],
			[=~"^app-crud: container crud's readiness timeout 5 is not below its period 5"],
			[],
		]
	}
	"an app's httpGet replaces upstream's tcpSocket liveness handler, keeping the other fields, and a tcpSocket for a tcpSocket is refused (PRONTO-4900)": {
		_tcp: {
			live: {...}
			_m: schema.#Manifests & {
				"release": schema.#Release & _base & {hosts: rc: "rc.example.com"} & {probes: enabled: true, containerProbes: auth: liveness: live}
				upstream: list.Concat([(_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects, [{
					apiVersion: "apps/v1", kind: "Deployment", metadata: {name: "app-auth", namespace: "app"}
					spec: {replicas: 1, template: spec: containers: [{name: "auth", image: "127.0.0.1:5000/app-auth:latest@sha256:\(_d)", livenessProbe: {tcpSocket: port: 9999, initialDelaySeconds: 5}, readinessProbe: {tcpSocket: port: 9999}}]}
				}]])
			}
			violations: _m.violations
		}
		_ok:  _tcp & {live: httpGet: {path: "/auth/oidc", port: 9999}, auth: [for o in _ok._m.objects if o.kind == "Deployment" && o.metadata.name == "app-auth" {o.spec.template.spec.containers[0]}][0]}
		_got: {
			violations: _ok.violations
			live:       _ok.auth.livenessProbe.initialDelaySeconds
			livePath:   _ok.auth.livenessProbe.httpGet.path
			liveTcp:    _ok.auth.livenessProbe.tcpSocket != _|_
			liveGrace:  _ok.auth.livenessProbe.terminationGracePeriodSeconds
			startup:    _ok.auth.startupProbe.httpGet
			ready:      _ok.auth.readinessProbe.tcpSocket
			bad:        (_tcp & {live: tcpSocket: port: 9999}).violations
		}
		_want: {
			violations: []
			live:       5
			livePath:   "/auth/oidc"
			liveTcp:    false
			liveGrace:  10
			startup:    {path: "/auth/oidc", port: 9999}
			ready:      {port: 9999}
			bad:        [=~"^containerProbes.auth.liveness names a handler, but container auth has a liveness probe already: only an httpGet may replace a tcpSocket one"]
		}
	}
	"containerProbes refuses what would do nothing: an unknown container, a tuning of a probe the container lacks, a handler for a container that has a liveness probe, and two handlers": {
		_got: [
			(_tuned & {release: containerProbes: nope: readiness: timeout: 2}).violations,
			(_tuned & {release: containerProbes: electric: readiness: timeout: 2}).violations,
			(_tuned & {release: containerProbes: crud: liveness: timeout: 3}).violations,
			(_tuned & {release: containerProbes: caddy: liveness: httpGet: {path: "/x", port: 8080}}).violations,
			(_tuned & {release: containerProbes: crud: liveness: {httpGet: {path: "/live", port: 3001}, tcpSocket: port: 3001}}).violations,
		]
		_want: [
			[=~"^containerProbes names nope, which is no container of the render's Deployments"],
			[=~"^containerProbes.electric.readiness tunes a readiness probe that container electric does not have"],
			[=~"^containerProbes.crud.liveness tunes a liveness probe that container crud does not have: name its handler"],
			[=~"^containerProbes.caddy.liveness names a handler, but container caddy has a liveness probe already"],
			[=~"^containerProbes.crud.liveness names httpGet and tcpSocket: one handler"],
		]
	}
}
