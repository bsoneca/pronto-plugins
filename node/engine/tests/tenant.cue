package tests

import (
	"list"
	"strings"

	"github.com/bsoneca/pronto-plugins/node/engine/schema"
	"github.com/bsoneca/pronto-plugins/node/engine/tests/externalsecret"
)

// A tenant's release (PRONTO-740 S2): the one a namespace's publisher makes, in the namespace its provisioner made, at the one
// host the namespace was given. `cue vet -c ./node/engine/tests` holds each case; node/engine/schema_test.nu holds what it refuses
// (tests/refused) and release_test.nu what the flow does.

_tenantNs:   "studio-owner-game-1a2b3c4d"
_tenantHost: "game-game.example.com"
_tenantBase: {
	name:    "app"
	context: "contabo2"
	api: ssh:          "deploy@node.example"
	hosts: production: _tenantHost
	tenant: {namespace: _tenantNs, host: _tenantHost}
}

// What upstream renders besides the fixture's kinds: its NetworkPolicies, and the Configuration the door's own is copied from.
_tenantExtra: [
	{apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "app-default-netpol", namespace: _tenantNs}},
	{apiVersion: "dapr.io/v1alpha1", kind: "Configuration", metadata: {name: "app-dapr-config", namespace: _tenantNs}, spec: api: allowed: [{name: "invoke", version: "v1.0", protocol: "http"}]},
]

_tenant: schema.#Manifests & {
	release:  schema.#Release & _tenantBase
	app:      {name: "app", namespace: _tenantNs, image: pushed: "database-base": {tag: "18", digest: "sha256:\(_d)"}}
	upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: release.environment.registry}).objects, _tenantExtra])
}

// A tenant's render with `extra` objects beside upstream's: what it is refused for (PRONTO-2146: #TenantExternalSecret).
_tenantRefuse: {
	extra: [...]
	appExtra: {...}
	_m: schema.#Manifests & {
		release:  schema.#Release & _tenantBase
		upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: release.environment.registry}).objects, _tenantExtra, extra])
		app:      {name: "app", namespace: _tenantNs, image: pushed: "database-base": {tag: "18", digest: "sha256:\(_d)"}} & appExtra
	}
	violations: _m.violations
}

_tenantES: externalsecret.#Cases & {ns: _tenantNs}

// What a tenant's release may name as its registry (tenant.nu check-pins refuses every row that is `refused`): the node's own, and each field moved alone. The
// moved values are written out here, apart from the schema, so the check cannot be compared with itself.
tenantRegistryPins: [string]: {registry: {host: string, port: int, namespace: string}, refused: bool}
tenantRegistryPins: {
	"the node's own":    {registry: {host: schema.#NodeRegistry.host, port: schema.#NodeRegistry.port, namespace: schema.#NodeRegistry.namespace}, refused: false}
	"another host":      {registry: {host: "evil.example:5000", port: 5000, namespace: "pronto-registry"}, refused: true}
	"another port":      {registry: {host: "127.0.0.1:5000", port: 5001, namespace: "pronto-registry"}, refused: true}
	"another namespace": {registry: {host: "127.0.0.1:5000", port: 5000, namespace: "elsewhere"}, refused: true}
}

// The path an image of a tenant's Deployment or Cluster must begin with (tenant.nu check-objects and approved-cluster-image), for the namespace `ns`: the node's registry and
// the tenant's own namespace. The others are written out, apart from the schema.
tenantImagePrefixes: [string]: {prefix: string, ok: bool}
tenantImagePrefixes: {
	"the node's registry, the tenant's namespace":     {prefix: "\(schema.#NodeRegistry.host)/ns", ok: true}
	"another host, the tenant's namespace":            {prefix: "evil.example:5000/ns", ok: false}
	"another port of the node's host":                 {prefix: "127.0.0.1:5001/ns", ok: false}
	"a longer port that begins as the node's":         {prefix: "127.0.0.1:50000/ns", ok: false}
	"the node's registry, another namespace":          {prefix: "\(schema.#NodeRegistry.host)/other", ok: false}
	"the node's registry, a namespace that continues": {prefix: "\(schema.#NodeRegistry.host)/ns-b", ok: false}
}

cases: {
	"a tenant release lives in its namespace, at its host, under its own path of the registry": {
		_got: {
			ns:       _tenant.release.namespace
			host:     _tenant.release.host
			origin:   _tenant.release.origin
			registry: _tenant.release.environment.registry
		}
		_want: {ns: _tenantNs, host: _tenantHost, origin: "https://\(_tenantHost)", registry: "127.0.0.1:5000/\(_tenantNs)"}
	}
	"the registry's address is written once, in the schema: every default and a tenant's pin are it": {
		_got: {
			operator:  (schema.#Release & {name: "app", context: "contabo2", api: ssh: "deploy@node.example", hosts: production: _tenantHost}).build.registry
			tenant:    _tenant.release.build.registry
			admission: (schema.#TenantAdmission & {label: "x"}).registry
			node:      schema.#NodeRegistry
		}
		// written out, so a change of the node's registry is a change of this case too
		_want: {
			operator:  {host: "127.0.0.1:5000", port: 5000, namespace: "pronto-registry", deployment: "registry", collect: "held"}
			tenant:    _want.operator
			admission: "127.0.0.1:5000"
			node:      {host: "127.0.0.1:5000", port: 5000, podPort: 5000, namespace: "pronto-registry"}
		}
	}
	"a tenant release writes no Namespace and no NetworkPolicy of upstream's": {
		_got:  [for o in _tenant.objects if o.kind == "Namespace" || o.kind == "NetworkPolicy" {o.kind}]
		_want: []
	}
	"every kind a tenant release writes is a publisher's kind, and it is refused for nothing": {
		_got: {
			outside:    [for o in _tenant.objects if !list.Contains(schema.#PublisherKinds, "\(o.apiVersion)/\(o.kind)") {o.kind}]
			violations: _tenant.violations
		}
		_want: {outside: [], violations: []}
	}
	"a tenant's images are under its namespace's path of the registry": {
		_got:  [for o in _tenant.objects if o.kind == "Deployment" for c in o.spec.template.spec.containers if !strings.HasPrefix(c.image, "127.0.0.1:5000/\(_tenantNs)/app-") {c.image}]
		_want: []
	}
	"the door's invoke-only Configuration is written for a tenant too": {
		_got:  [for o in _tenant.objects if o.kind == "Configuration" {o.metadata.name}]
		_want: ["app-dapr-config", "app-caddy-invoke-only"]
	}
	"a tenant's quota, limit range and egress are its provisioner's: none is written": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _tenantBase & {tenant: quota: pods: 12}
			upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: release.environment.registry}).objects, _tenantExtra])
			app:      {name: "app", namespace: _tenantNs, image: pushed: "database-base": {tag: "18", digest: "sha256:\(_d)"}}
		}
		_got:  [for o in _t.objects if o.kind == "ResourceQuota" || o.kind == "LimitRange" || o.kind == "NetworkPolicy" {o.kind}]
		_want: []
	}
	"an operator's tenant ceiling, which names no namespace, still gets its quota": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _base & {tenant: quota: pods: 12}
			upstream: (_fixture & {ns: "app", host: "app.example.com", reg: release.environment.registry}).objects
		}
		_got:  {ns: _t.release.namespace, quota: [for o in _t.objects if o.kind == "ResourceQuota" {o.metadata.name}]}
		_want: {ns: "app", quota: ["app-quota"]}
	}
	"a tenant's release may not replace upstream's workloads (PRONTO-2365)": {
		_got: [for v in (schema.#Manifests & {
			release:  schema.#Release & _tenantBase & {replaces: ["ticker"], services: ticker: port: 9998}
			upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: "127.0.0.1:5000"}).objects, _tenantExtra])
			app:      {name: "app", namespace: _tenantNs, image: pushed: {"database-base": {tag: "18", digest: "sha256:\(_d)"}, ticker: {tag: "release", digest: "sha256:\(_d)"}}}
		}).violations if strings.HasPrefix(v, "a tenant's release replaces none") {v}]
		_want: ["a tenant's release replaces none of upstream's workloads: replaces is for the app's own release"]
	}
	"a tenant's release may not set componentEnv": {
		_got: [for v in (schema.#Manifests & {
			release:  schema.#Release & _tenantBase & {componentEnv: electric: X: "1"}
			upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: "127.0.0.1:5000"}).objects, _tenantExtra])
			app:      {name: "app", namespace: _tenantNs, image: pushed: "database-base": {tag: "18", digest: "sha256:\(_d)"}}
		}).violations if strings.HasPrefix(v, "a tenant's release sets no componentEnv") {v}]
		_want: ["a tenant's release sets no componentEnv: it is for the app's own release"]
	}
	"a tenant keeps its own services' Deployment and Service and writes no NetworkPolicy for them": {
		_t: schema.#Manifests & {
			release: schema.#Release & _tenantBase & {services: flagd: {port: 8693}}
			upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: release.environment.registry}).objects, _tenantExtra, [
				{apiVersion: "v1", kind: "Service", metadata: {name: "crud", namespace: _tenantNs}},
			]])
			app: {name: "app", namespace: _tenantNs, image: pushed: {flagd: {tag: "release", digest: "sha256:\(_d)"}, "database-base": {tag: "18", digest: "sha256:\(_d)"}}}
		}
		_got: {
			deployment: [for o in _t.objects if o.kind == "Deployment" && o.metadata.name == "app-flagd" {o.metadata.name}]
			policies:   [for o in _t.objects if o.kind == "NetworkPolicy" {o.metadata.name}]
		}
		_want: {deployment: ["app-flagd"], policies: []}
	}
	"a tenant's service may set kubeToken false and clusterCa: neither is a violation, and the pod carries them (PRONTO-2275)": {
		_t: schema.#Manifests & {
			release: schema.#Release & _tenantBase & {services: flagd: {port: 8693, kubeToken: false, clusterCa: "/etc/ssl/k8s"}}
			upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: release.environment.registry}).objects, _tenantExtra])
			app: {name: "app", namespace: _tenantNs, image: pushed: {flagd: {tag: "release", digest: "sha256:\(_d)"}, "database-base": {tag: "18", digest: "sha256:\(_d)"}}}
		}
		_pod: [for o in _t.objects if o.kind == "Deployment" && o.metadata.name == "app-flagd" {o.spec.template.spec}][0]
		_got: {violations: _t.violations, automount: [if _pod.automountServiceAccountToken != _|_ {_pod.automountServiceAccountToken}, "absent"][0], ca: [for v in _pod.volumes {v.name}]}
		_want: {violations: [], automount: false, ca: ["cluster-ca"]}
	}
	"a tenant's Cluster runs the approved database base it was pushed, under its own registry path": {
		_t: schema.#Manifests & {
			release:  schema.#Release & _tenantBase
			upstream: list.Concat([(_fixture & {ns: _tenantNs, host: _tenantHost, reg: release.environment.registry}).objects, _tenantExtra])
			app:      {name: "app", namespace: _tenantNs, image: pushed: "database-base": {tag: "17", digest: "sha256:\(_d)"}}
		}
		_got:  [for o in _t.objects if o.kind == "Cluster" {strings.Contains(o.spec.imageName, "\(_tenantNs)/") && strings.Contains(o.spec.imageName, "-database-base")}]
		_want: [true]
	}
	// PRONTO-2323: pronto 1.19's generated database stage names mecha-database 0.36.2, and the previous runtimes' 0.36.1 stays approved (N and N-1)
	// pronto 1.21's names 0.37.0 (PG_MAJOR 18), and 0.36.2 stays approved; pronto 1.28's names 0.44.0 (PG_MAJOR 18), and 0.37.0 stays approved; pronto 1.62's names 0.78.0 (PG_MAJOR 18); pronto 1.66's names 0.83.0 (PG_MAJOR 18)
	"the approved database bases are mecha-database 0.36.1, 0.36.2, 0.37.0, 0.44.0, 0.78.0 and 0.83.0, each by digest, PostgreSQL 18": {
		_got: [for a in schema.#TenantDatabaseImages {{name: a.name, digest: a.digest, major: a.major}}]
		_want: [
			{name: "bonitao/mecha-database:0.36.1", digest: "sha256:5d6f9f38a065c1c001656b4e667f875145a3179c92af0bd07f6f414c75788598", major: "18"},
			{name: "bonitao/mecha-database:0.36.2", digest: "sha256:85aa9cd6aa1124570b33e2138fd7f505ea0189592bb7de8f9dcb14c1e3101f58", major: "18"},
			{name: "bonitao/mecha-database:0.37.0", digest: "sha256:40a92d385259c82108de4c56d819b3846eedc6047f135e6d20add650468c42e5", major: "18"},
			{name: "bonitao/mecha-database:0.44.0", digest: "sha256:7c92f9ae1fbf77fd540c7dfe440e65f23e91df8be49db7fe8006f02dd765b9c6", major: "18"},
			{name: "bonitao/mecha-database:0.78.0", digest: "sha256:1decf240bd1b85eedda05e075d4bb98a31f9d92aed5c771be92527eebcfc4108", major: "18"},
			{name: "bonitao/mecha-database:0.83.0", digest: "sha256:2c4564274224644c5d9651e6fd0a4aa851e1767eebc01cdaacd1db4b9af9f752", major: "18"},
		]
	}
	"a tenant's build is the tenants' buildkitd by default": {
		_got:  _tenant.release.tenant.buildkit
		_want: "tcp://buildkitd.pronto-buildkit-tenants.svc:1234"
	}
	// PRONTO-2146: #TenantExternalSecret, the cases of tests/externalsecret
	for n, c in _tenantES.allowed {
		"a tenant's ExternalSecret that \(n) is refused for nothing": {
			_got:  (_tenantRefuse & {extra: [c.object]}).violations
			_want: c.says
		}
	}
	// PRONTO-2147: a tenant's Password generator
	for n, c in _tenantES.generators.allowed {
		"a tenant's Password generator that \(n) is refused for nothing": {
			_got:  (_tenantRefuse & {extra: [c.object]}).violations
			_want: c.says
		}
	}
	for n, c in _tenantES.generators.refused {
		"a tenant's Password generator that \(n) is refused": {
			_got:  (_tenantRefuse & {extra: [c.object]}).violations
			_want: c.says
		}
	}
	for n, c in _tenantES.refused {
		"a tenant's ExternalSecret that \(n) is refused": {
			_got:  (_tenantRefuse & {extra: [c.object]}).violations
			_want: c.says
		}
	}
}
