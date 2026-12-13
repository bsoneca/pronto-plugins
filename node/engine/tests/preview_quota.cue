package tests

import (
	"list"
	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// PRONTO-3725: a preview is capped where it runs. Its namespace gets a ResourceQuota and a LimitRange
// of the release's own previewYield, its containers a memory limit, and its Dapr sidecars a CPU and a
// memory limit; production's render has none of the three.
//
// PRONTO-3784: previewYield.containers raises the CPU of one container of the preview alone (its sidecar's
// too), every other one keeping the preview's defaults, and the guard sums the overrides.

_pqRC: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com", database: instances: 1} & release
		upstream:  (_fixture & {ns: "app-rc", host: "rc.example.com", reg: "127.0.0.1:5000"}).objects
	}
	quota: [for o in _m.objects if o.kind == "ResourceQuota" {o}][0]
	limit: [for o in _m.objects if o.kind == "LimitRange" {o}][0]
	crud:  [for o in _m.objects if o.kind == "Deployment" && o.metadata.name == "app-crud" {o}][0]
	// a container upstream sizes for nothing takes the preview's memory limit
	db:     [for o in _m.objects if o.kind == "Cluster" {o}][0]
	ticker: [for o in _m.objects if o.kind == "Deployment" && o.metadata.name == "app-ticker" {o}][0]
}

cases: {
	"PRONTO-3725: a preview's namespace carries the ResourceQuota and LimitRange of its release's previewYield, and a preview container has a memory limit and its Dapr sidecar the limit annotations": {
		_crud: _pqRC.crud
		// every value is read through an interpolation, which resolves a default: a disjunction left open would unify with _want and hide a changed default
		_q: _pqRC.quota.spec.hard
		_l: _pqRC.limit.spec.limits[0]
		_a: _crud.spec.template.metadata.annotations
		_got: {
			quota:     {"limits.cpu": "\(_q["limits.cpu"])", "limits.memory": "\(_q["limits.memory"])", pods: "\(_q.pods)"}
			quotaAt:   {name: "\(_pqRC.quota.metadata.name)", namespace: "\(_pqRC.quota.metadata.namespace)"}
			limit:     {type: "\(_l.type)", default: {cpu: "\(_l.default.cpu)", memory: "\(_l.default.memory)"}, defaultRequest: {cpu: "\(_l.defaultRequest.cpu)", memory: "\(_l.defaultRequest.memory)"}}
			limitAt:   "\(_pqRC.limit.metadata.name)"
			memory:    "\(_crud.spec.template.spec.containers[0].resources.limits.memory)"
			tickerMem: "\(_pqRC.ticker.spec.template.spec.containers[0].resources.limits.memory)"
			cpu:       "\(_a["dapr.io/sidecar-cpu-limit"])"
			sidecar:   "\(_a["dapr.io/sidecar-memory-limit"])"
			cpuReq:    "\(_a["dapr.io/sidecar-cpu-request"])"
			memReq:    "\(_a["dapr.io/sidecar-memory-request"])"
			cpuLimit:  "\(_crud.spec.template.spec.containers[0].resources.limits.cpu)"
			db:        {cpu: "\(_pqRC.db.spec.resources.limits.cpu)", memory: "\(_pqRC.db.spec.resources.limits.memory)"}
		}
		_want: {
			quota:     {"limits.cpu": "8", "limits.memory": "24Gi", pods: "60"}
			quotaAt:   {name: "app-preview-quota", namespace: "app-rc"}
			limit:     {type: "Container", default: {cpu: "150m", memory: "512Mi"}, defaultRequest: {cpu: "25m", memory: "64Mi"}}
			limitAt:   "app-preview-limits"
			memory:    "256Mi"
			tickerMem: "512Mi"
			cpu:       "50m"
			sidecar:   "128Mi"
			cpuReq:    "10m"
			memReq:    "32Mi"
			cpuLimit:  "150m"
			db:        {cpu: "500m", memory: "1Gi"}
		}
	}
	"PRONTO-3784: previewYield.containers gives one container the CPU the release names, another the preview's, and its sidecar the CPU it names": {
		// every value is read through an interpolation, which resolves a default: a disjunction left open would unify with _want and hide a changed default
		_o: _pqRaised.objects
		_got: {
			crud:     {cpu: "\([for o in _o if o.kind == "Deployment" && o.metadata.name == "app-crud" {o.spec.template.spec.containers[0].resources.limits.cpu}][0])", sidecar: "\([for o in _o if o.kind == "Deployment" && o.metadata.name == "app-crud" {o.spec.template.metadata.annotations["dapr.io/sidecar-cpu-limit"]}][0])"}
			caddy:    "\([for o in _o if o.kind == "Deployment" && o.metadata.name == "app-caddy" {o.spec.template.spec.containers[0].resources.limits.cpu}][0])"
			electric: "\([for o in _o if o.kind == "Deployment" && o.metadata.name == "app-electric" {o.spec.template.spec.containers[0].resources.requests.cpu}][0])"
		}
		_want: {crud: {cpu: "500m", sidecar: "150m"}, caddy: "150m", electric: "25m"}
	}
	// The sidecar's limit the guard sums is the pod's own dapr.io/sidecar-cpu-limit, which the render fills from the release's override or the preview's.
	"PRONTO-3784: the guard's CPU sum grows by the per-container overrides: the override's extra CPU per crud pod times crud's replicas": {
		// crud 500m−150m and its sidecar 150m−50m, over the fixture's crud Deployment; every value is read through an interpolation, which resolves a default
		_o:    _pqRaised.objects
		_crud: [for o in _o if o.kind == "Deployment" && o.metadata.name == "app-crud" {o}][0]
		_got:  _pqRaised._m.quotaSums.cpuMillis - _pqYield._m.quotaSums.cpuMillis
		_want: _crud.spec.replicas * ((500 - 150) + (150 - 50))
	}
	// The refusals of previewYield.containers, each through the whole previewYield the release sets: the render's own defaults hold the values the message names, and a
	// field set alone leaves the guard's sum unfinished, so the render would give no violations at all
	"PRONTO-3784: previewYield.containers naming no container of the render is refused": {
		_y:    {requests: cpu: "25m", limits: cpu: "150m", sidecar: cpu: "50m", containers: nope: {limits: cpu: "500m"}}
		_got:  (_pqYield & {release: previewYield: _y})._m.violations
		_want: ["previewYield.containers names nope, which is no container of the render's Deployments"]
	}
	"PRONTO-3784: previewYield.containers naming the database's container is refused, as no Deployment has one": {
		_y:    {requests: cpu: "25m", limits: cpu: "150m", sidecar: cpu: "50m", containers: postgres: {limits: cpu: "500m"}}
		_got:  (_pqYield & {release: previewYield: _y})._m.violations
		_want: ["previewYield.containers names postgres, which is no container of the render's Deployments"]
	}
	// The two asks a previewYield.containers override makes over its own limit — a CPU request above the container's CPU limit, and a sidecar's CPU limit under the request
	// the injector gives it — are refused by the render, each in the same words for every release. They are held here and asserted below, so a render whose own sum the
	// override pushes over its quota still holds the message beside it and not the sum
	_askCPU:   "previewYield.containers.crud requests 600m of CPU, over its limit 150m"
	_askSide:  "previewYield.containers.crud.sidecar.cpu: its sidecar limits at 5m, under the 10m it requests"
	_cpuYield: {requests: cpu: "25m", limits: cpu: "150m", sidecar: cpu: "50m", containers: crud: {requests: cpu: "600m"}}
	_scYield:  {requests: cpu: "25m", limits: cpu: "150m", sidecar: cpu: "50m", containers: crud: {sidecar: cpu: "5m"}}
	"PRONTO-3784: a previewYield.containers CPU request over its limit is refused": {
		_got:  (_pqYield & {release: previewYield: _cpuYield})._m.violations
		_want: [_askCPU]
	}
	"PRONTO-3784: a previewYield.containers sidecar CPU under the sidecar's request is refused": {
		_got:  (_pqYield & {release: previewYield: _scYield})._m.violations
		_want: [_askSide]
	}
	"PRONTO-3784: a previewYield.containers override of the request alone leaves its sidecar at the preview's CPU and renders without a violation": {
		_r: (_pqYield & {release: previewYield: {requests: cpu: "25m", limits: cpu: "150m", sidecar: cpu: "50m", containers: crud: {requests: cpu: "100m"}}})
		_got: {violations: _r._m.violations, sidecar: "\([for o in _r.objects if o.kind == "Deployment" && o.metadata.name == "app-crud" {o.spec.template.metadata.annotations["dapr.io/sidecar-cpu-limit"]}][0])"}
		_want: {violations: [], sidecar: "50m"}
	}
	"PRONTO-3784: a misspelt field inside a previewYield.containers override is refused": {
		_y:    {requests: cpu: "25m", limits: cpu: "150m", sidecar: cpu: "50m", containers: crud: {limit: cpu: "500m"}}
		_got:  {refused: (schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"} & {previewYield: _y}) == _|_}
		_want: {refused: true}
	}
	"PRONTO-3784: the guard sums a meshed Deployment's sidecar from its own dapr.io/sidecar-cpu-limit annotation, not the preview's default": {
		_got:  _pqUpAnn._m.quotaSums.cpuMillis - _pqYield._m.quotaSums.cpuMillis
		_want: _pqUpAnn.replicas * (1000 - 50)
	}
	"PRONTO-3784: a previewYield.containers sidecar CPU on a container of a Deployment of several is refused, no one container to take it from": {
		_y:    {requests: cpu: "25m", limits: cpu: "150m", sidecar: cpu: "50m", containers: crud: {sidecar: cpu: "150m"}}
		_got:  (_pqRenderTwo & {release: previewYield: _y})._m.violations
		_want: ["previewYield.containers.crud.sidecar.cpu: app-crud has more than one container, so its sidecar CPU cannot be set per container"]
	}
	"PRONTO-3725: a production render has no ResourceQuota or LimitRange and no dapr sidecar limit annotation": {
		_got: {
			quotas:  [for o in _production.objects if o.kind == "ResourceQuota" {o.metadata.name}]
			limit:   [for o in _production.objects if o.kind == "LimitRange" {o.metadata.name}]
			sidecar: [for o in _production.objects if o.kind == "Deployment" if o.spec.template.metadata != _|_ if o.spec.template.metadata.annotations != _|_ for k, _ in o.spec.template.metadata.annotations if k == "dapr.io/sidecar-cpu-limit" || k == "dapr.io/sidecar-memory-limit" {o.metadata.name}]
		}
		_want: {quotas: [], limit: [], sidecar: []}
	}
}

cases: {
	"PRONTO-3725: an app memory request of 1Gi with no limit yields a 1Gi limit, a 256Mi one the preview's 512Mi, and an app's own limit stays": {
		_y:    _yieldDefaults
		_a:    (schema.#YieldResources & {in: {requests: memory: "1Gi"}, y: _y, name: "crud"}).out
		_b:    (schema.#YieldResources & {in: {requests: memory: "256Mi"}, y: _y, name: "crud"}).out
		_c:    (schema.#YieldResources & {in: {requests: memory: "1Gi", limits: memory: "2Gi"}, y: _y, name: "crud"}).out
		_got:  {a: "\(_a.limits.memory)", b: "\(_b.limits.memory)", c: "\(_c.limits.memory)"}
		_want: {a: "1Gi", b: "512Mi", c: "2Gi"}
	}
	"PRONTO-3784: #YieldResources takes the CPU of previewYield.containers for the container it is told of, and the preview's for another": {
		_y:    _yieldDefaults & {containers: crud: {requests: cpu: "80m", limits: cpu: "600m"}}
		_a:    (schema.#YieldResources & {in: {}, y: _y, name: "crud"}).out
		_b:    (schema.#YieldResources & {in: {}, y: _y, name: "caddy"}).out
		_got:  {crud: "\(_a.requests.cpu)/\(_a.limits.cpu)", caddy: "\(_b.requests.cpu)/\(_b.limits.cpu)"}
		_want: {crud: "80m/600m", caddy: "25m/150m"}
	}
	"PRONTO-3725: a tenant's release (a tenant is never a preview) renders its own quota and limits and none of the preview's": {
		_got:  {names: [for o in _tenant.objects if o.kind == "ResourceQuota" || o.kind == "LimitRange" {o.metadata.name}]}
		_want: {names: []}
	}
	"PRONTO-3725: a brawl-chess-sized preview (16 Deployments (electric at 1 replica, the rest 2), two database instances, electric at 2Gi) sums under its quota": {
		_got:  {cpu: _pqBig.m.quotaSums.cpuMillis, memoryMi: _pqBig.m.quotaSums.memoryMi, pods: _pqBig.m.quotaSums.pods, ok: len(_pqBig.m.violations) == 0}
		_want: {cpu: _pqBig.wantCPU, memoryMi: _pqBig.wantMem, pods: 33, ok: true}
	}
}
_pqYield: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"} & release
		upstream:  (_fixture & {ns: "app-rc", host: "rc.example.com", reg: "127.0.0.1:5000"}).objects
	}
	objects: _m.objects
}
// the same preview render with crud's CPU and its sidecar's raised to the CPU the release names
_pqRaised: _pqYield & {release: previewYield: containers: crud: {limits: cpu: "500m", sidecar: cpu: "150m"}}
// The preview render over an upstream whose crud Deployment holds two meshed containers, so no one container names its sidecar's CPU. It is the render's crud
// Deployment named whole: a field set alone leaves the render's own tests of the object open over the value beside it, and the case would then be refused for that
_pqUpTwo: [
	_pqUpObjects.two,
	for o in _fixtureObjects if o.kind == "Cluster" {o},
]
_pqRenderTwo: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"} & release
		upstream:  _pqUpTwo
	}
	objects: _m.objects
}
// the preview render over an upstream whose crud Deployment annotates its own sidecar CPU limit at "1"
_pqUpAnn: {
	_c:       [for o in _fixtureObjects if o.kind == "Deployment" && o.metadata.name == "app-crud" {o}][0]
	replicas: _c.spec.replicas
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"}
		upstream:  list.Concat([[for o in _fixtureObjects if !(o.kind == "Deployment" && o.metadata.name == "app-crud") {o}], [_c & {spec: template: metadata: annotations: "dapr.io/sidecar-cpu-limit": "1"}]])
	}
}
_yieldDefaults:  (schema.#Release & _base).previewYield
_fixtureObjects: (_fixture & {ns: "app-rc", host: "rc.example.com", reg: "127.0.0.1:5000"}).objects
_pqUpObjects: {
	// the same Deployment with a second container, and an init container of its own so its pod template is not the fixture's
	two: {
		apiVersion: "apps/v1"
		kind:       "Deployment"
		metadata:   {name: "app-crud", namespace: "app-rc"}
		spec: {
			replicas: 1
			template: metadata: annotations: "dapr.io/enabled": "true"
			template: spec: initContainers: [{name: "wait", image: "127.0.0.1:5000/app-crud:latest@sha256:\(_d)"}]
			template: spec: containers:     [{name: "crud", image: "127.0.0.1:5000/app-crud:latest@sha256:\(_d)"}, {name: "sidekick", image: "127.0.0.1:5000/app-sidekick:latest@sha256:\(_d)"}]
		}
	}
}
// What a preview of brawl-chess's size renders (PRONTO-3725): 16 meshed Deployments of 2 replicas, one container each of the app's limits (electric 2Gi, render 1Gi,
// caddy, crud, auth and analyst 512Mi, the rest 256Mi, CPU the preview's 150m) and two database instances.
_pqBig: {
	_names: ["electric", "render", "caddy", "crud", "auth", "analyst", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8", "a9", "a10"]
	_mem:   {electric: "2Gi", render: "1Gi", caddy: "512Mi", crud: "512Mi", auth: "512Mi", analyst: "512Mi"}
	m: schema.#Manifests & {
		release: schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com", previewReplicas: 2, database: {instances: 2, previewInstances: 2}}
		upstream: [
			{apiVersion: "v1", kind: "Namespace", metadata: name: "app-rc"},
			for n in _names {
				apiVersion: "apps/v1"
				kind:       "Deployment"
				metadata:   {name: "app-\(n)", namespace: "app-rc"}
				spec: {
					replicas: 1
					template: metadata: annotations: "dapr.io/enabled": "true"
					template: spec: containers: [{name: n, image: "127.0.0.1:5000/app-\(n):latest@sha256:\(_d)", resources: limits: memory: [if _mem[n] != _|_ {_mem[n]}, "256Mi"][0]}]
				}
			},
			(_fixture & {ns: "app-rc", host: "rc.example.com", reg: "127.0.0.1:5000"}).objects[2],
		]
	}
	// electric is one writer (Recreate) so stays at one replica: 31 pods at (150m + 50m sidecar) and the two database instances at 500m
	wantCPU: 31*200 + 2*500
	// the app's limits and a 128Mi sidecar each pod, the databases at 1Gi
	wantMem: 2048 + 2*(1024+4*512+10*256) + 31*128 + 2*1024
}
