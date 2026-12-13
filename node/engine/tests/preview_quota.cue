package tests

import (
	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// PRONTO-3725: a preview is capped where it runs. Its namespace gets a ResourceQuota and a LimitRange
// of the release's own previewYield, its containers a memory limit, and its Dapr sidecars a CPU and a
// memory limit; production's render has none of the three.

_pqRC: {
	release: {...}
	_m: schema.#Manifests & {
		"release": schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"} & release
		upstream:  (_fixture & {ns: "app-rc", host: "rc.example.com", reg: "127.0.0.1:5000"}).objects
	}
	quota: [for o in _m.objects if o.kind == "ResourceQuota" {o}][0]
	limit: [for o in _m.objects if o.kind == "LimitRange" {o}][0]
	crud:  [for o in _m.objects if o.kind == "Deployment" && o.metadata.name == "app-crud" {o}][0]
	// a container upstream sizes for nothing takes the preview's memory limit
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
		}
		_want: {
			quota:     {"limits.cpu": "4", "limits.memory": "8Gi", pods: "60"}
			quotaAt:   {name: "app-preview-quota", namespace: "app-rc"}
			limit:     {type: "Container", default: {cpu: "300m", memory: "512Mi"}, defaultRequest: {cpu: "25m", memory: "64Mi"}}
			limitAt:   "app-preview-limits"
			memory:    "256Mi"
			tickerMem: "512Mi"
			cpu:       "100m"
			sidecar:   "128Mi"
		}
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
