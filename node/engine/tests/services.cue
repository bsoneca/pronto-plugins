package tests

import (
	"list"

	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// What a release's services, blob plane and metrics export are as objects, and what is refused of them (the fixture's
// upstream objects are upstream's shapes; the app's own are the engine's).

_pushedImages: {for s in ["crud", "billing", "flagd", "builder", "pulse", "writer", "collector", "analyst", "exporter", "notifier", "ticker", "rclone-s3", "imgproxy"] {(s): {tag: "release", digest: "sha256:\(_d)"}}}

_withServices: {
	release:  {...}
	appExtra: {...}
	// objects of upstream's render beyond the fixture's (PRONTO-2365: the workloads an app replaces)
	upstreamExtra: *[] | [...]
	_m: schema.#Manifests & {
		app:       {name: "app", namespace: "app", image: pushed: _pushedImages} & appExtra
		"release": schema.#Release & _base & {hosts: rc: "rc.example.com"} & {probes: enabled: true} & release
		upstream:  list.Concat([(_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects, upstreamExtra])
	}
	objects:    _m.objects
	violations: _m.violations
	named:      {for o in _m.objects {"\(o.kind)/\(o.metadata.name)": o}}
}

// the same as `_withServices`, for the app named `studio`: its builder alone may set jail, google and egress (PRONTO-1882)
_studioServices: {
	release:  {...}
	appExtra: {...}
	_m: schema.#Manifests & {
		app:       {name: "studio", namespace: "studio", image: pushed: _pushedImages} & appExtra
		"release": schema.#Release & {name: "studio", context: "contabo2", api: ssh: "deploy@node.example", hosts: {production: "app.example.com", rc: "rc.example.com"}} & {probes: enabled: true} & release
		upstream:  (_fixture & {app: "studio", ns: "studio", host: "app.example.com", reg: "127.0.0.1:5000"}).objects
	}
	objects:    _m.objects
	violations: _m.violations
	named:      {for o in _m.objects {"\(o.kind)/\(o.metadata.name)": o}}
}

// a release at the limit of a name, which the cases above (named `app`) cannot reach
_named: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & {name: "a-release-named-at-its-limit", context: "contabo2", api: ssh: "deploy@node.example", hosts: production: "app.example.com"} & release
		upstream:  []
	}
	violations: _m.violations
}

// What upstream's render holds for the three runtime workloads Bonk Chess replaces: a Deployment and a Service each, the clock-less ticker's
// PodDisruptionBudget, and rclone-s3's PersistentVolumeClaim.
_upstreamRuntime: [
	for n in ["ticker", "rclone-s3", "imgproxy"] {
		apiVersion: "apps/v1"
		kind:       "Deployment"
		metadata:   {name: "app-\(n)", namespace: "app"}
		spec: {
			replicas: 1
			template: spec: containers: [{name: n, image: "127.0.0.1:5000/app-\(n):latest@sha256:\(_d)", resources: {requests: {cpu: "50m", memory: "64Mi"}, limits: {cpu: "500m", memory: "256Mi"}}}]
		}
	},
	for n in ["ticker", "rclone-s3", "imgproxy"] {apiVersion: "v1", kind: "Service", metadata: {name: n, namespace: "app"}},
	{apiVersion: "v1", kind: "PersistentVolumeClaim", metadata: {name: "app-rclone-s3", namespace: "app"}},
	{apiVersion: "policy/v1", kind: "PodDisruptionBudget", metadata: {name: "app-ticker", namespace: "app"}},
	for n in ["ticker", "rclone-s3", "imgproxy"] {apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "app-\(n)", namespace: "app"}},
]
_upstreamNoVolume: [for o in _upstreamRuntime if o.kind == "Deployment" || o.kind == "Service" {o}]
_replacingServices: {ticker: {port: 9998, clock: {deployment: true, schedule: "* * * * *", path: "/poke"}}}

_flagd: {port: 8693, env: FLAGD_SOURCES: "x", files: "/etc/flags-live": "app-flags", seed: "app-flags": "flags/flags.json"}

cases: {
	"a retire entry that names an object the release renders is refused, and one that names what it does not render is not (PRONTO-1982)": {
		_bad: (_withServices & {release: {services: pulse: {port: 9998, clock: {}}, retire: [{kind: "CronJob", name: "app-pulse-clock"}]}}).violations
		_ok:  (_withServices & {release: {services: pulse: {port: 9998, clock: {deployment: true}}, retire: [{kind: "CronJob", name: "app-pulse-clock"}]}}).violations
		_got: {bad: _bad, ok: _ok}
		_want: {bad: [=~"^retire names CronJob/app-pulse-clock, which this release renders"], ok: []}
	}
	"a clock with deployment off is the CronJob the engine rendered before PRONTO-3841, and no Deployment (PRONTO-1982)": {
		_m:  _withServices & {release: services: pulse: {port: 9998, clock: {schedule: "*/5 * * * *", path: "/purga"}}}
		_cj: _m.named["CronJob/app-pulse-clock"]
		_pod: _cj.spec.jobTemplate.spec.template.spec
		_got: {
			deployments: [for o in _m.objects if o.kind == "Deployment" && o.metadata.name == "app-pulse-clock" {o.kind}]
			schedule:    _cj.spec.schedule
			zone:        _cj.spec.timeZone
			policy:      _cj.spec.concurrencyPolicy
			deadline:    _cj.spec.startingDeadlineSeconds
			history:     [_cj.spec.successfulJobsHistoryLimit, _cj.spec.failedJobsHistoryLimit]
			job:         {backoff: _cj.spec.jobTemplate.spec.backoffLimit, active: _cj.spec.jobTemplate.spec.activeDeadlineSeconds, ttl: _cj.spec.jobTemplate.spec.ttlSecondsAfterFinished}
			restart:     _pod.restartPolicy
			links:       _pod.enableServiceLinks
			args:        _pod.containers[0].command[3:]
			env:         _pod.containers[0].env
			limits:      _pod.containers[0].resources
			component:   _cj.metadata.labels["app.kubernetes.io/component"]
		}
		_want: {
			deployments: []
			schedule:    "*/5 * * * *"
			zone:        "Etc/UTC"
			policy:      "Forbid"
			deadline:    50
			history:     [1, 3]
			job:         {backoff: 0, active: 60, ttl: 600}
			restart:     "Never"
			links:       false
			args:        ["clock", "/purga"]
			env:         [{name: "SERVICE_JWT", valueFrom: secretKeyRef: {name: "app-service-token", key: "SERVICE_JWT"}}]
			limits:      {limits: {cpu: "100m", memory: "32Mi"}}
			component:   "pulse-clock"
		}
	}
	"a service is a Deployment and a Service in the mesh, its image the one pushed, its environment the release's and its own": {
		_s:  (_withServices & {release: services: billing: {port: 8688, env: BILLING_BROKER: "https://b.example"}}).named
		_d1: _s["Deployment/app-billing"]
		_c:  _d1.spec.template.spec.containers[0]
		_got: {
			image:    _c.image
			replicas: _d1.spec.replicas
			strategy: _d1.spec.strategy != _|_
			app:      _d1.spec.template.metadata.annotations["dapr.io/app-id"]
			appPort:  _d1.spec.template.metadata.annotations["dapr.io/app-port"]
			config:   _d1.spec.template.metadata.annotations["dapr.io/config"]
			env:      [for e in _c.env {e.name}]
			origin:   [for e in _c.env if e.name == "ORIGIN" {e.value}]
			token:    [for e in _c.env if e.name == "SERVICE_JWT" {e.valueFrom.secretKeyRef}]
			selector: _d1.spec.selector.matchLabels
			service:  _s["Service/billing"].spec.ports
			pods:     _d1.spec.template.metadata.labels["app.kubernetes.io/component"]
		}
		_want: {
			image:    "127.0.0.1:5000/app-billing:release@sha256:\(_d)"
			replicas: 1
			strategy: false
			app:      "billing"
			appPort:  "8688"
			config:   "app-dapr-config"
			env:      ["BILLING_BROKER", "PORT", "ORIGIN", "SERVICE_JWT", "OTEL_DENO", "OTEL_SERVICE_NAME", "OTEL_EXPORTER_OTLP_ENDPOINT"]
			origin:   ["https://app.example.com"]
			token:    [{name: "app-service-token", key: "SERVICE_JWT"}]
			selector: {"app.kubernetes.io/name": "app", "app.kubernetes.io/component": "billing"}
			service:  [{name: "http", port: 8688, targetPort: 8688, protocol: "TCP"}]
			pods:     "billing"
		}
	}
	"an app's own service takes the probes' defaults and a liveness the app names, and is a container containerProbes may name (PRONTO-4900)": {
		_s: (_withServices & {release: {services: billing: port: 8688, containerProbes: billing: liveness: {httpGet: {path: "/health", port: 8688}}}})
		_c: _s.named["Deployment/app-billing"].spec.template.spec.containers[0]
		_got: {
			violations: _s.violations
			ready:      _c.readinessProbe
			live:       _c.livenessProbe
		}
		_want: {
			violations: []
			ready:      {periodSeconds: 5, tcpSocket: {port: 8688}, timeoutSeconds: 3, failureThreshold: 3}
			live:       {httpGet: {path: "/health", port: 8688}, periodSeconds: 10, timeoutSeconds: 5, failureThreshold: 3, terminationGracePeriodSeconds: 10}
		}
	}
	"a service's default render is unchanged by clusterCa and kubeToken: no volume, no mount, no automount setting (PRONTO-2275)": {
		_default: (_withServices & {release: services: billing: port: 8688}).named["Deployment/app-billing"]
		_explicit: (_withServices & {release: services: billing: {port: 8688, kubeToken: true}}).named["Deployment/app-billing"]
		_spec: _default.spec.template.spec
		_got: {
			same:      _default == _explicit
			automount: _spec.automountServiceAccountToken != _|_
			volumes:   _spec.volumes != _|_
			mounts:    _spec.containers[0].volumeMounts != _|_
		}
		_want: {same: true, automount: false, volumes: false, mounts: false}
	}
	"clusterCa adds exactly the kube-root-ca.crt volume and a read-only mount at that directory, and nothing else (PRONTO-2275)": {
		_base: (_withServices & {release: services: billing: port: 8688}).named["Deployment/app-billing"].spec.template.spec
		_with: (_withServices & {release: services: billing: {port: 8688, clusterCa: "/etc/ssl/k8s"}}).named["Deployment/app-billing"].spec.template.spec
		_got: {
			volumes:   _with.volumes
			mounts:    _with.containers[0].volumeMounts
			automount: _with.automountServiceAccountToken != _|_
			rest:      {for k, v in _with if k != "volumes" && k != "containers" {(k): v}} == {for k, v in _base if k != "volumes" && k != "containers" {(k): v}}
		}
		_want: {
			volumes:   [{name: "cluster-ca", configMap: name: "kube-root-ca.crt"}]
			mounts:    [{name: "cluster-ca", mountPath: "/etc/ssl/k8s", readOnly: true}]
			automount: false
			rest:      true
		}
	}
	"kubeToken false sets automountServiceAccountToken false on the pod and changes nothing else (PRONTO-2275)": {
		_base: (_withServices & {release: services: billing: port: 8688}).named["Deployment/app-billing"].spec.template.spec
		_off:  (_withServices & {release: services: billing: {port: 8688, kubeToken: false}}).named["Deployment/app-billing"].spec.template.spec
		_got: {
			automount: [if _off.automountServiceAccountToken != _|_ {_off.automountServiceAccountToken}, "absent"][0]
			rest:      {for k, v in _off if k != "automountServiceAccountToken" {(k): v}} == {for k, v in _base {(k): v}}
		}
		_want: {automount: false, rest: true}
	}
	"a release that replaces upstream's ticker, rclone-s3 and imgproxy renders its own and none of upstream's Deployment, Service, PersistentVolumeClaim or PodDisruptionBudget of those names (PRONTO-2365)": {
		_r: _withServices & {
			upstreamExtra: _upstreamRuntime
			release: {replaces: ["ticker", "rclone-s3", "imgproxy"], services: _replacingServices, blobs: _blobs}
		}
		_got: {
			violations: _r.violations
			// upstream's has no image; the engine's is the one pushed
			ticker:  _r.named["Deployment/app-ticker"].spec.template.spec.containers[0].image
			rclone:  _r.named["Deployment/app-rclone-s3"].spec.template.spec.containers[0].image
			imgprox: _r.named["Deployment/app-imgproxy"].spec.template.spec.containers[0].image
			gone:    [for k in ["PersistentVolumeClaim/app-rclone-s3", "PodDisruptionBudget/app-ticker", "NetworkPolicy/app-ticker", "NetworkPolicy/app-rclone-s3", "NetworkPolicy/app-imgproxy"] if _r.named[k] != _|_ {k}]
			crud:    _r.named["Deployment/app-crud"].metadata.name
		}
		_want: {
			violations: []
			ticker:     "127.0.0.1:5000/app-ticker:release@sha256:\(_d)"
			rclone:     "127.0.0.1:5000/app-rclone-s3:release@sha256:\(_d)"
			imgprox:    "127.0.0.1:5000/app-imgproxy:release@sha256:\(_d)"
			gone: []
			crud: "app-crud"
		}
	}
	"without `replaces` the same render is still refused for each object it would emit twice, and replacing one name leaves the other names' upstream objects (PRONTO-2365)": {
		_none: (_withServices & {upstreamExtra: _upstreamNoVolume, release: {services: _replacingServices}}).violations
		_one:  (_withServices & {upstreamExtra: _upstreamNoVolume, release: {replaces: ["ticker"], services: _replacingServices}}).violations
		_got: {none: _none, one: _one}
		_want: {
			none: [
				"services, blobs or metricsExport would emit Deployment/app-ticker, which the render already has",
				"services, blobs or metricsExport would emit Service/ticker, which the render already has",
			]
			// rclone-s3's and imgproxy's upstream objects stay, and the app's own services do not collide with them
			one: []
		}
	}
	"replaces naming a workload the app's services and blobs do not emit is refused (PRONTO-2365)": {
		_got:  (_withServices & {upstreamExtra: _upstreamNoVolume, release: replaces: ["ticker"]}).violations
		_want: ["replaces names ticker, but services and blobs emit no Deployment/app-ticker to take its place"]
	}
	"a service's readiness probe is a TCP connect on its port unless it names a health path, then an HTTP GET of that path on the same port; the startup probe stays a TCP connect (PRONTO-2361)": {
		_default: (_withServices & {release: services: billing: port: 8688}).named["Deployment/app-billing"].spec.template.spec.containers[0]
		_health:  (_withServices & {release: services: billing: {port: 8688, health: "/auth/keyguard"}}).named["Deployment/app-billing"].spec.template.spec.containers[0]
		_got: {
			defaultReady: _default.readinessProbe
			healthReady:  _health.readinessProbe
			startup:      _health.startupProbe == _default.startupProbe
			rest:         {for k, v in _health if k != "readinessProbe" {(k): v}} == {for k, v in _default if k != "readinessProbe" {(k): v}}
		}
		_want: {
			defaultReady: {tcpSocket: port: 8688, periodSeconds: 5}
			healthReady: {httpGet: {path: "/auth/keyguard", port: 8688}, periodSeconds: 5}
			startup: true
			rest:    true
		}
	}
	"the origin is the release's host, a preview's own, unless the service names it": {
		_prod:  [for e in (_withServices & {release: services: billing: port: 8688}).named["Deployment/app-billing"].spec.template.spec.containers[0].env if e.name == "ORIGIN" {e.value}]
		_named: [for e in (_withServices & {release: services: billing: {port: 8688, env: ORIGIN: "https://o.example"}}).named["Deployment/app-billing"].spec.template.spec.containers[0].env if e.name == "ORIGIN" {e.value}]
		_got:   {prod: _prod, named: _named}
		_want:  {prod: ["https://app.example.com"], named: ["https://o.example"]}
	}
	"files are mounted read-only from their ConfigMap, one volume a ConfigMap, and the seed is what the release makes it from": {
		_r: (_withServices & {release: services: flagd: _flagd & {files: "/etc/more": "app-flags"}}).named["Deployment/app-flagd"].spec.template.spec
		_got: {
			mounts:   list.SortStrings([for m in _r.containers[0].volumeMounts {m.mountPath}])
			readonly: [for m in _r.containers[0].volumeMounts {m.readOnly}]
			volumes:  _r.volumes
		}
		_want: {
			mounts:   ["/etc/flags-live", "/etc/more"]
			readonly: [true, true]
			volumes:  [{name: "files-app-flags", configMap: name: "app-flags"}]
		}
	}
	"a seed for a ConfigMap no directory reads is refused": {
		_got:  (_withServices & {release: services: flagd: {port: 8693, seed: "other": "flags/flags.json"}}).violations
		_want: ["services.flagd.seed names the ConfigMap other, which no directory of its files reads"]
	}
	"secrets are read from their Secret under the variable's name, and one named in env too is refused": {
		_s:   (_withServices & {release: services: notifier: {port: 8698, secrets: VAPID_PRIVATE_KEY: "notify-vapid-private-key"}}).named["Deployment/app-notifier"].spec.template.spec.containers[0].env
		_dup: (_withServices & {release: services: notifier: {port: 8698, env: VAPID_PRIVATE_KEY: "x", secrets: VAPID_PRIVATE_KEY: "notify-vapid-private-key"}}).violations
		_got: {
			secret: [for e in _s if e.name == "VAPID_PRIVATE_KEY" {e.valueFrom.secretKeyRef}]
			dup:    _dup
		}
		_want: {
			secret: [{name: "notify-vapid-private-key", key: "VAPID_PRIVATE_KEY"}]
			dup:    ["services.notifier.env and secrets both name VAPID_PRIVATE_KEY"]
		}
	}
	"a database login is the URL of the login's own Secret, with a policy to reach the database": {
		_r:   (_withServices & {release: {database: logins: reader: inRoles: ["viewer"], services: exporter: {port: 9399, database: {login: "reader", env: "TARGET_DSN"}}}})
		_env: [for e in _r.named["Deployment/app-exporter"].spec.template.spec.containers[0].env if e.name == "TARGET_DSN" {e.valueFrom.secretKeyRef}]
		_np:  _r.named["NetworkPolicy/app-exporter-database-egress"].spec
		_got: {
			env:    _env
			target: _np.egress[0].to
			port:   _np.egress[0].ports
		}
		_want: {
			env:    [{name: "app-reader-db", key: "url"}]
			target: [{podSelector: matchLabels: "cnpg.io/cluster": "app-db"}]
			port:   [{port: 5432, protocol: "TCP"}]
		}
	}
	"a login the release does not declare, or a variable the login fills that env names, is refused": {
		_got: [
			(_withServices & {release: services: exporter: {port: 9399, database: login: "reader"}}).violations,
			(_withServices & {release: {database: logins: reader: inRoles: [], services: exporter: {port: 9399, env: DATABASE_URL: "x", database: login: "reader"}}}).violations,
		]
		_want: [
			["services.exporter.database names the login reader, which database.logins does not declare"],
			["services.exporter.env names DATABASE_URL, which its database login fills"],
		]
	}
	"metrics are annotated for the scrapers, on the Service, and admitted by the services' policy": {
		_r:   (_withServices & {release: services: collector: {port: 8687, metrics: port: 9599}}).named
		_pol: _r["NetworkPolicy/app-services-netpol"].spec
		_got: {
			annotations: {for k, v in _r["Deployment/app-collector"].spec.template.metadata.annotations if k =~ "^prometheus" {(k): v}}
			ports:       _r["Service/collector"].spec.ports
			scrapers:    [for i in _pol.ingress if i.from[0].namespaceSelector != _|_ {i.ports}]
		}
		_want: {
			annotations: {"prometheus.io/scrape": "true", "prometheus.io/port": "9599", "prometheus.io/path": "/metrics"}
			ports:       [{name: "http", port: 8687, targetPort: 8687, protocol: "TCP"}, {name: "metrics", port: 9599, targetPort: 9599, protocol: "TCP"}]
			scrapers:    [[{port: 9090, protocol: "TCP"}, {port: 9599, protocol: "TCP"}]]
		}
	}
	"a clock is one Deployment that pokes the service with the service role's token (PRONTO-3841)": {
		_d:   (_withServices & {release: services: pulse: {port: 9998, clock: {deployment: true}}}).named["Deployment/app-pulse-clock"]
		_c:   _d.spec.template.spec.containers[0]
		_got: {
			replicas:   _d.spec.replicas
			strategy:   _d.spec.strategy.type
			image:      _c.image
			cmd:        _c.command[2]
			args:       _c.command[3:]
			mount:      _c.volumeMounts
			volume:     _d.spec.template.spec.volumes
			labels:     _d.spec.template.metadata.labels["app.kubernetes.io/name"]
			component:  _d.spec.template.metadata.labels["app.kubernetes.io/component"]
			dapr:       [if _d.spec.template.metadata.annotations != _|_ for k, _ in _d.spec.template.metadata.annotations if k =~ "^dapr.io/" {k}]
			requests:   _c.resources.requests
			grace:      _d.spec.template.spec.terminationGracePeriodSeconds
			noCronJob:  [for o in (_withServices & {release: services: pulse: {port: 9998, clock: {deployment: true}}}).objects if o.kind == "CronJob" {o.metadata.name}]
		}
		_want: {
			replicas: 1
			strategy: "Recreate"
			image:    =~"^docker.io/curlimages/curl:[0-9.]+@sha256:[0-9a-f]{64}$"
			// the address, the wait for the policy once, a trap that stops a poke in flight, the boundary sleep, the token read at each tick, no SERVICE_JWT env
			cmd: =~"u=http://pulse.app.svc.cluster.local:9998\n" & =~"trap 'kill \\$p 2>/dev/null; exit 0' TERM INT" & =~"sleep \\$\\(\\(\\$2 - \\$\\(date \\+%s\\) % \\$2\\)\\)" & =~"cat /var/run/clock/SERVICE_JWT" & =~"\"\\$u\\$1\\?caller=k8s-cronjob\"" & !~"/poke"
			args:      ["clock", "/poke", "60"]
			mount:     [{name: "service-token", mountPath: "/var/run/clock", readOnly: true}]
			volume:    [{name: "service-token", secret: secretName: "app-service-token"}]
			labels:    "app"
			component: "pulse-clock"
			dapr:      []
			requests:  {cpu: "5m", memory: "8Mi"}
			grace:     5
			noCronJob: []
		}
	}
	"a clock's path reaches the script as an argument, never inside it (PRONTO-2272)": {
		_c: (_withServices & {release: services: pulse: {port: 9998, clock: {deployment: true, path: "/a/b-c_d.e~f"}}}).named["Deployment/app-pulse-clock"]
		_got: {
			cmd:  _c.spec.template.spec.containers[0].command[2]
			args: _c.spec.template.spec.containers[0].command[3:]
		}
		_want: {
			cmd:  !~"/a/b-c_d"
			args: ["clock", "/a/b-c_d.e~f", "60"]
		}
	}
	"a clock's schedule is its interval in seconds, on a boundary of the hour (PRONTO-3841)": {
		_i: {for sched in ["* * * * *", "*/1 * * * *", "*/5 * * * *", "*/12 * * * *", "*/30 * * * *"] {
			(sched): (_withServices & {release: services: pulse: {port: 9998, clock: {deployment: true, schedule: sched}}}).named["Deployment/app-pulse-clock"].spec.template.spec.containers[0].command[5]
		}}
		_got: _i
		_want: {"* * * * *": "60", "*/1 * * * *": "60", "*/5 * * * *": "300", "*/12 * * * *": "720", "*/30 * * * *": "1800"}
	}
	"a clock whose Deployment name would pass 52 characters is refused": {
		_got:  [for v in (_named & {release: services: "a-service-with-long-name": {port: 9998, clock: {}}}).violations if v =~ "clock would be" {v}]
		_want: [=~"^services.a-service-with-long-name.clock would be the Deployment a-release-named-at-its-limit-a-service-with-long-name-clock, "]
	}
	"a service named for a Service CloudNativePG makes for the database Cluster is refused, a near miss is not (PRONTO-2058)": {
		_names: ["app-db-r", "app-db-ro", "app-db-rw", "app-db-any", "db", "x-db", "app-db-rwx", "app-db-r2", "app-db"]
		_got: {for n in _names {
			(n): [for v in (_withServices & {appExtra: image: pushed: (n): {tag: "release", digest: "sha256:\(_d)"}, release: services: (n): port: 9998}).violations {v}]
		}}
		_want: {
			"app-db-r":  ["services, blobs or metricsExport would emit Service/app-db-r, which CloudNativePG makes for cluster app-db (its -r Service): name the service otherwise"]
			"app-db-ro": ["services, blobs or metricsExport would emit Service/app-db-ro, which CloudNativePG makes for cluster app-db (its -ro Service): name the service otherwise"]
			"app-db-rw": ["services, blobs or metricsExport would emit Service/app-db-rw, which CloudNativePG makes for cluster app-db (its -rw Service): name the service otherwise"]
			"app-db-any": ["services, blobs or metricsExport would emit Service/app-db-any, which CloudNativePG makes for cluster app-db (its -any Service): name the service otherwise"]
			// the Deployment `app-db` is another kind than the Cluster, and the Service is `db`, not `app-db`: nothing collides
			"db": []
			"x-db": []
			"app-db-rwx": []
			"app-db-r2": []
			"app-db": []
		}
	}
	"a clock is one pod: scale cannot name it (PRONTO-3841)": {
		_got:  [for v in (_withServices & {release: {services: pulse: {port: 9998, clock: {deployment: true}}, scale: "app-pulse-clock": replicas: 3}}).violations if v =~ "a clock" {v}]
		_want: ["scale names app-pulse-clock, a clock: it is one pod, and two would poke at once (PRONTO-3841)"]
	}
	"a single writer keeps the Recreate strategy and the release's default replicas leave it at one": {
		_r: (_withServices & {release: {replicas: 3, services: {writer: {port: 9998, singleWriter: true}, billing: port: 8688}}})
		_got: {
			strategy: _r.named["Deployment/app-writer"].spec.strategy
			replicas: {writer: _r.named["Deployment/app-writer"].spec.replicas, billing: _r.named["Deployment/app-billing"].spec.replicas}
		}
		_want: {strategy: type: "Recreate", replicas: {writer: 1, billing: 3}}
	}
	"scale and containerResources take a service's Deployment and container by name": {
		_r:  (_withServices & {release: {services: billing: port: 8688, scale: "app-billing": {replicas: 2, preview: 1}, containerResources: billing: limits: memory: "512Mi"}})
		_d1: _r.named["Deployment/app-billing"]
		_got: {
			replicas:  _d1.spec.replicas
			resources: _d1.spec.template.spec.containers[0].resources
		}
		_want: {
			replicas:  2
			resources: {requests: {cpu: "50m", memory: "64Mi"}, limits: {cpu: "500m", memory: "512Mi"}}
		}
	}
	"a service's resources are the app's, else the shared default": {
		_app:  (_withServices & {release: services: billing: port: 8688, appExtra: resources: {requests: {cpu: "100m", memory: "128Mi"}, limits: {cpu: "1", memory: "1Gi"}}}).named["Deployment/app-billing"].spec.template.spec.containers[0].resources
		_got:  _app
		_want: {requests: {cpu: "100m", memory: "128Mi"}, limits: {cpu: "1", memory: "1Gi"}}
	}
	"scale naming a service that is not declared is refused": {
		_got:  (_withServices & {release: scale: "app-billing": replicas: 2}).violations
		_want: [=~"^scale names app-billing, which is no Deployment of the render"]
	}
	"a service named for one of upstream's, or whose objects the render has, is refused": {
		_got: (_withServices & {release: services: crud: port: 3000}).violations
		_want: [
			"services, blobs or metricsExport would emit Deployment/app-crud, which the render already has",
			"services, blobs or metricsExport would emit Service/crud, which the render already has",
		]
	}
	"componentEnv naming a service is refused: its environment is services.<n>.env": {
		_got:  (_withServices & {release: {services: billing: port: 8688, componentEnv: billing: X: "1"}}).violations
		_want: ["componentEnv names billing, a service of the release's own: its environment is services.billing.env"]
	}
	"a service whose image the build did not push is refused for its digest": {
		_got:  (_withServices & {release: services: other: port: 8000}).violations
		_want: ["image 127.0.0.1:5000/app-other:latest is not pinned by digest"]
	}
	"with the policy off a service has no policy of its own": {
		_r:    (_withServices & {release: services: billing: port: 8688, appExtra: networkPolicy: enabled: false})
		_got:  [for k, _ in _r.named if k =~ "^NetworkPolicy/" {k}]
		_want: []
	}
	"the services' policy selects them and the blob plane, and admits the mesh, the door and the ports of each": {
		_pol: (_withServices & {release: {services: billing: port: 8688, blobs: _blobs}}).named["NetworkPolicy/app-services-netpol"].spec
		_got: {
			selected: _pol.podSelector.matchExpressions[0].values
			ports:    _pol.ingress[0].ports
		}
		_want: {
			selected: ["billing", "rclone-s3", "imgproxy"]
			ports:    [{port: 8688, protocol: "TCP"}, {port: 3900, protocol: "TCP"}, {port: 8081, protocol: "TCP"}, {port: 50002, protocol: "TCP"}, {port: 3500, protocol: "TCP"}]
		}
	}
	"the blob plane is rclone and imgproxy, signed in through the pod's token with no key": {
		_r:  (_withServices & {release: blobs: _blobs}).named
		_rc: _r["Deployment/app-rclone-s3"].spec.template
		_got: {
			kinds:       list.SortStrings([for k, _ in _r if k =~ "blobs$|rclone|imgproxy" {k}])
			account:     _rc.spec.serviceAccountName
			rclone:      _rc.spec.containers[0].image
			imgproxy:    _r["Deployment/app-imgproxy"].spec.template.spec.containers[0].image
			upstreams:   [for e in _rc.spec.containers[0].env if e.name == "RCLONE_CONFIG_OBJECTS_UPSTREAMS" {e.value}]
			credentials: _json
			audience:    _rc.spec.volumes[1].projected.sources[0].serviceAccountToken.audience
			app:         _rc.metadata.annotations["dapr.io/app-id"]
		}
		_json: _r["ConfigMap/app-blobs"].data["credentials.json"]
		_want: {
			kinds:       ["ConfigMap/app-blobs", "Deployment/app-imgproxy", "Deployment/app-rclone-s3", "Service/imgproxy", "Service/rclone-s3", "ServiceAccount/app-blobs"]
			account:     "app-blobs"
			rclone:      "127.0.0.1:5000/app-rclone-s3:release@sha256:\(_d)"
			imgproxy:    "127.0.0.1:5000/app-imgproxy:release@sha256:\(_d)"
			upstreams:   ["mecha-objects=gcs:app-blobs-bucket"]
			credentials: =~"\"audience\":\"//iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q\""
			audience:    "contabo-k3s"
			app:         "rclone-s3"
		}
	}
	"the blob plane and a runtime service of upstream's of the same name are refused": {
		_got:  (_withServices & {release: {blobs: _blobs, services: "rclone-s3": port: 3900}}).violations
		_want: ["services, blobs and metricsExport would emit Deployment/app-rclone-s3 twice", "services, blobs and metricsExport would emit Service/rclone-s3 twice"]
	}
	"the metrics export scrapes each service's metrics port and signs in with no key": {
		_r:   (_withServices & {release: {services: {collector: {port: 8687, metrics: port: 9599}, billing: port: 8688}, metricsExport: _export}}).named
		_cm:  _r["ConfigMap/app-metrics-export"].data
		_pod: _r["Deployment/app-metrics-export"].spec.template.spec
		_got: {
			config:  _cm["config.yaml"]
			image:   _pod.containers[0].image
			account: _pod.serviceAccountName
		}
		_want: {
			config:  =~"job_name: collector"
			image:   =~"^docker.io/otel/opentelemetry-collector-contrib:[0-9.]+@sha256:[0-9a-f]{64}$"
			account: "app-metrics-export"
		}
	}
	"the metrics export is one pod, scale refuses it, and a service it scrapes runs one": {
		_got: [
			(_withServices & {release: {services: collector: {port: 8687, metrics: port: 9599}, metricsExport: _export, replicas: 3}}).violations,
			(_withServices & {release: {services: collector: {port: 8687, metrics: port: 9599}, metricsExport: _export, replicas: 3, scale: "app-collector": replicas: 1}}).violations,
			(_withServices & {release: {services: collector: {port: 8687, metrics: port: 9599}, metricsExport: _export, scale: "app-metrics-export": replicas: 2}}).violations,
			[(_withServices & {release: {services: collector: {port: 8687, metrics: port: 9599}, metricsExport: _export, replicas: 3, scale: "app-collector": replicas: 1}}).named["Deployment/app-metrics-export"].spec.strategy.type],
		]
		_want: [
			["metricsExport scrapes services.collector through its Service, which mixes the counters of its pods: it must run one (scale names it)"],
			[],
			["scale names app-metrics-export, a single writer: two collectors would write the same series"],
			["Recreate"],
		]
	}
	"a seed that names a ConfigMap the release writes, and a secret the database login fills, are refused": {
		_got: [
			(_withServices & {release: services: flagd: {port: 8693, files: "/etc/f": "pronto-release", seed: "pronto-release": "flags/flags.json"}}).violations,
			(_withServices & {release: {blobs: _blobs, services: flagd: {port: 8693, files: "/etc/f": "app-blobs", seed: "app-blobs": "flags/flags.json"}}}).violations,
			(_withServices & {release: {database: logins: reader: inRoles: [], services: exporter: {port: 9399, secrets: DSN: "x", database: {login: "reader", env: "DSN"}}}}).violations,
		]
		_want: [
			["services.flagd.seed names the ConfigMap pronto-release, which the release writes itself"],
			["services.flagd.seed names the ConfigMap app-blobs, which the release writes itself"],
			["services.exporter.secrets names DSN, which its database login fills"],
		]
	}
	"a jail service runs in a user namespace with an unmasked /proc and AppArmor and seccomp unconfined; one without keeps the defaults": {
		_j:     (_studioServices & {release: services: builder: {port: 8690, jail: true}}).named["Deployment/studio-builder"].spec.template.spec
		_plain: (_withServices & {release: services: billing: port: 8688}).named["Deployment/app-billing"].spec.template.spec
		_got: {
			hostUsers: _j.hostUsers
			pod:       _j.securityContext
			proc:      _j.containers[0].securityContext
			plain: {
				hostUsers: _plain.hostUsers != _|_
				pod:       _plain.securityContext != _|_
				container: _plain.containers[0].securityContext != _|_
			}
		}
		_want: {
			hostUsers: false
			pod:       {appArmorProfile: type: "Unconfined", seccompProfile: type: "Unconfined"}
			proc: procMount: "Unmasked"
			plain: {hostUsers: false, pod: false, container: false}
		}
	}
	"google gives the service an account of its own, <app>-<name>, with a token projected for the audience at the path the credential names": {
		_r: (_studioServices & {release: services: builder: {port: 8690, google: {provider: _blobs.provider, serviceAccount: "builder@proj.iam.gserviceaccount.com", audience: "contabo-k3s"}}}).named
		_p: _r["Deployment/studio-builder"].spec.template.spec
		_got: {
			account: _p.serviceAccountName
			sa:      _r["ServiceAccount/studio-builder"].metadata.name
			mount:   _p.containers[0].volumeMounts
			volumes: _p.volumes
		}
		_want: {
			account: "studio-builder"
			sa:      "studio-builder"
			mount:   [{name: "google-token", mountPath: "/var/run/secrets/gcp", readOnly: true}]
			volumes: [{name: "google-token", projected: sources: [{serviceAccountToken: {path: "token", audience: "contabo-k3s", expirationSeconds: 3600}}]}]
		}
	}
	"a google audience is the workload identity's own unless named, and a service without google has no account of its own": {
		_a:    (_studioServices & {release: services: builder: {port: 8690, google: {provider: _blobs.provider, serviceAccount: "builder@proj.iam.gserviceaccount.com"}}}).named["Deployment/studio-builder"].spec.template.spec.volumes[0].projected.sources[0].serviceAccountToken.audience
		_none: (_withServices & {release: services: billing: port: 8688}).named
		_got: {
			audience: _a
			account:  _none["Deployment/app-billing"].spec.template.spec.serviceAccountName != _|_
			sa:       _none["ServiceAccount/app-billing"] != _|_
		}
		_want: {
			audience: "https://iam.googleapis.com/projects/1/locations/global/workloadIdentityPools/p/providers/q"
			account:  false
			sa:       false
		}
	}
	"scratch is an emptyDir a folder, sized as stated, beside the files and the token": {
		_p: (_studioServices & {release: services: builder: {port: 8690, scratch: "/workspace": "8Gi", files: "/etc/f": "app-flags", google: {provider: _blobs.provider, serviceAccount: "builder@proj.iam.gserviceaccount.com"}}}).named["Deployment/studio-builder"].spec.template.spec
		_got: {
			mounts:  [for m in _p.containers[0].volumeMounts {m.mountPath}]
			scratch: [for v in _p.volumes if v.emptyDir != _|_ {v.emptyDir}]
			volumes: [for v in _p.volumes {v.name}]
			joined:  [for m in _p.containers[0].volumeMounts if m.mountPath == "/workspace" {m.name}] == [for v in _p.volumes if v.emptyDir != _|_ {v.name}]
		}
		_want: {
			mounts:  ["/etc/f", "/workspace", "/var/run/secrets/gcp"]
			scratch: [{sizeLimit: "8Gi"}]
			volumes: ["files-app-flags", =~"^scratch-[0-9a-f]{12}$", "google-token"]
			joined:  true
		}
	}
	"egress is a policy of the service's own, one rule an address block and a port, over the services'": {
		_r: (_studioServices & {
			release: services: builder: {port: 8690, egress: [
				{cidr: "203.0.113.7/32", port: 6443},
				{cidr: "0.0.0.0/0", except: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"], port: 80},
			]}
		}).named
		_np: _r["NetworkPolicy/studio-builder-egress"].spec
		_got: {
			select: _np.podSelector
			types:  _np.policyTypes
			rules:  _np.egress
		}
		_want: {
			select: matchLabels: {"app.kubernetes.io/name": "studio", "app.kubernetes.io/component": "builder"}
			types: ["Egress"]
			rules: [
				{to: [{ipBlock: cidr: "203.0.113.7/32"}], ports: [{port: 6443, protocol: "TCP"}]},
				{to: [{ipBlock: {cidr: "0.0.0.0/0", except: ["10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"]}}], ports: [{port: 80, protocol: "TCP"}]},
			]
		}
	}
	"egress may name the pods of a namespace instead of an address block": {
		_r: (_studioServices & {
			release: services: builder: {port: 8690, egress: [
				{namespace: "envoy-gateway-system", podLabels: {"gateway.envoyproxy.io/owning-gatewayclass": "eg"}, port: 10080},
			]}
		}).named
		_got:  _r["NetworkPolicy/studio-builder-egress"].spec.egress
		_want: [{
			to: [{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": "envoy-gateway-system", podSelector: matchLabels: "gateway.envoyproxy.io/owning-gatewayclass": "eg"}]
			ports: [{port: 10080, protocol: "TCP"}]
		}]
	}
	"with the policy off a service's egress emits no policy, and with none it has none": {
		_off:  [for k, _ in (_studioServices & {release: services: builder: {port: 8690, egress: [{cidr: "10.0.0.0/8", port: 80}]}, appExtra: networkPolicy: enabled: false}).named if k =~ "^NetworkPolicy/" {k}]
		_none: (_withServices & {release: services: builder: port: 8690}).named["NetworkPolicy/app-builder-egress"] != _|_
		_got:  {off: _off, none: _none}
		_want: {off: [], none: false}
	}
	"jail, google and egress are refused on any service of an app but Studio's builder, through the objects themselves": {
		_g:    {provider: _blobs.provider, serviceAccount: "builder@proj.iam.gserviceaccount.com"}
		_e:    [{cidr: "10.0.0.0/8", port: 80}]
		_msg:  "which only Studio's builder (app studio, service builder) may (PRONTO-1882)"
		_got: {
			tenantJail:   (_withServices & {release: services: builder: {port: 8690, jail: true}}).violations
			tenantGoogle: (_withServices & {release: services: builder: {port: 8690, google: _g}}).violations
			tenantEgress: (_withServices & {release: services: builder: {port: 8690, egress: _e}}).violations
			studioOther: [
				(_studioServices & {release: services: billing: {port: 8688, jail: true}}).violations,
				(_studioServices & {release: services: billing: {port: 8688, google: _g}}).violations,
				(_studioServices & {release: services: billing: {port: 8688, egress: _e}}).violations,
			]
			studioBuilder: (_studioServices & {release: services: builder: {port: 8690, jail: true, google: _g, egress: _e}}).violations
		}
		_want: {
			tenantJail:   ["service builder of app sets jail, google or egress, \(_msg)"]
			tenantGoogle: ["service builder of app sets jail, google or egress, \(_msg)"]
			tenantEgress: ["service builder of app sets jail, google or egress, \(_msg)"]
			studioOther: [
				["service billing of studio sets jail, google or egress, \(_msg)"],
				["service billing of studio sets jail, google or egress, \(_msg)"],
				["service billing of studio sets jail, google or egress, \(_msg)"],
			]
			studioBuilder: []
		}
	}
	"a metrics export with nothing to scrape is refused": {
		_got:  (_withServices & {release: {services: billing: port: 8688, metricsExport: _export}}).violations
		_want: ["metricsExport needs a service with `metrics` to scrape"]
	}
	"a release with every service, the blob plane and the metrics export is refused for nothing: the engine's own external images are pinned": {
		_got:  (_withServices & {release: {services: {collector: {port: 8687, metrics: port: 9599}, pulse: {port: 9998, clock: {deployment: true}}}, blobs: _blobs, metricsExport: _export}}).violations
		_want: []
	}
	// PRONTO-1884: the door's egress admits the Dapr sidecar and not a service's own port, and upstream names a door's sidecar address
	// only for the ids of its `doors`, so a service of the release's own would be dialled directly and refused.
	"the door reaches each service of the release through its Dapr sidecar, whether or not the door is retargeted": {
		// no shared Dapr Configuration upstream: the door is not retargeted
		_plain: (_withServices & {release: services: {billing: {port: 8688}, flagd: _flagd}}).named["Deployment/app-caddy"].spec.template.spec.containers[0].env
		// with it: the door is retargeted, and its environment still gets them
		_dapr: (schema.#Manifests & {
			release: schema.#Release & _base & {services: {billing: {port: 8688}, flagd: _flagd}}
			app: {name: "app", namespace: "app", image: pushed: _pushedImages}
			upstream: [
				{apiVersion: "v1", kind: "Namespace", metadata: name: "app"},
				{apiVersion: "dapr.io/v1alpha1", kind: "Configuration", metadata: {name: "app-dapr-config", namespace: "app", labels: {"app.kubernetes.io/name": "app"}}, spec: {tracing: samplingRate: "1", metric: enabled: true}},
				{
					apiVersion: "apps/v1"
					kind:       "Deployment"
					metadata:   {name: "app-caddy", namespace: "app"}
					spec: {replicas: 1, template: {metadata: {labels: component: "caddy", annotations: {"dapr.io/enabled": "true", "dapr.io/app-id": "caddy", "dapr.io/config": "app-dapr-config"}}, spec: containers: [{name: "caddy", image: "127.0.0.1:5000/app-caddy:latest@sha256:\(_d)"}]}}
				},
			]
		}).objects
		_retargeted: [for o in _dapr if o.kind == "Deployment" && o.metadata.name == "app-caddy" {o}][0]
		_got: {
			plain:      list.SortStrings([for e in _plain {"\(e.name)=\(e.value)"}])
			retargeted: list.SortStrings([for e in _retargeted.spec.template.spec.containers[0].env {"\(e.name)=\(e.value)"}])
			config:     _retargeted.spec.template.metadata.annotations."dapr.io/config"
		}
		_want: {
			plain:      ["PRONTO_DOOR_BIND=0.0.0.0", "PRONTO_UPSTREAM_BILLING=localhost:3500", "PRONTO_UPSTREAM_FLAGD=localhost:3500"]
			retargeted: ["PRONTO_DOOR_BIND=0.0.0.0", "PRONTO_UPSTREAM_BILLING=localhost:3500", "PRONTO_UPSTREAM_FLAGD=localhost:3500"]
			config:     "app-caddy-invoke-only"
		}
	}
	// PRONTO-669: doorguard binds the door's Caddyfile to loopback unless PRONTO_DOOR_BIND says otherwise, and a pod bound to loopback
	// is unreachable (its Service, its probes and the gateway dial the pod's address), so the production would go down.
	"a release with no service sets only PRONTO_DOOR_BIND=0.0.0.0 on the door: a pod bound to loopback is unreachable": {
		_c: (_withServices & {release: {}}).named["Deployment/app-caddy"].spec.template.spec.containers[0]
		_got:  [for e in _c.env {"\(e.name)=\(e.value)"}]
		_want: ["PRONTO_DOOR_BIND=0.0.0.0"]
	}
	"a door whose upstream Deployment binds to loopback is made to listen on every interface": {
		_m: schema.#Manifests & {
			app:       {name: "app", namespace: "app", image: pushed: _pushedImages}
			"release": schema.#Release & _base
			upstream: [for o in (_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects {
				if !(o.kind == "Deployment" && o.metadata.name == "app-caddy") {o}
				if o.kind == "Deployment" && o.metadata.name == "app-caddy" {
					for k, v in o if k != "spec" {(k): v}
					spec: {
						for k, v in o.spec if k != "template" {(k): v}
						template: spec: containers: [{
							for k, v in o.spec.template.spec.containers[0] {(k): v}
							env: [{name: "PRONTO_DOOR_BIND", value: "127.0.0.1"}, {name: "OTHER", value: "x"}]
						}]
					}
				}
			}]
		}
		_env: [for o in _m.objects if o.kind == "Deployment" && o.metadata.name == "app-caddy" for e in o.spec.template.spec.containers[0].env {"\(e.name)=\(e.value)"}]
		_got:  _env
		_want: ["OTHER=x", "PRONTO_DOOR_BIND=0.0.0.0"]
	}
	"a variable the door already has for a service is left as it is": {
		_m: schema.#Manifests & {
			app:       {name: "app", namespace: "app", image: pushed: _pushedImages}
			"release": schema.#Release & _base & {hosts: rc: "rc.example.com", services: flagd: _flagd}
			upstream: [for o in (_fixture & {ns: "app", host: "app.example.com", reg: "127.0.0.1:5000"}).objects {
				if !(o.kind == "Deployment" && o.metadata.name == "app-caddy") {o}
				if o.kind == "Deployment" && o.metadata.name == "app-caddy" {
					for k, v in o if k != "spec" {(k): v}
					spec: {
						for k, v in o.spec if k != "template" {(k): v}
						template: spec: containers: [{
							for k, v in o.spec.template.spec.containers[0] {(k): v}
							env: [{name: "PRONTO_UPSTREAM_FLAGD", value: "flagd:8693"}, {name: "OTHER", value: "x"}]
						}]
					}
				}
			}]
		}
		_env: [for o in _m.objects if o.kind == "Deployment" && o.metadata.name == "app-caddy" for e in o.spec.template.spec.containers[0].env {"\(e.name)=\(e.value)"}]
		_got:  _env
		_want: ["PRONTO_UPSTREAM_FLAGD=flagd:8693", "OTHER=x", "PRONTO_DOOR_BIND=0.0.0.0"]
	}
}

_blobs:  {bucket: "app-blobs-bucket", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "blobs@proj.iam.gserviceaccount.com", audience: "contabo-k3s"}
_export: {project: "my-project", provider: "projects/1/locations/global/workloadIdentityPools/p/providers/q", serviceAccount: "metrics@proj.iam.gserviceaccount.com"}
