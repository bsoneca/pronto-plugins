package tests

import (
	"list"

	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// Upstream 1.29 makes `#ReleaseSpec.namespace` the App's name, so a preview's or a tenant's release gets upstream's objects in the App's namespace
// and the engine moves them to the release's (`#Manifests` `rehome`), keeping every name. The 1.21 shape (the App says the release's namespace)
// is left alone, and an object in any other namespace is refused. `cue vet -c ./node/engine/tests` holds each case.

_rehomeBase: {
	name:    "app"
	context: "contabo2"
	api: ssh:          "deploy@node.example"
	hosts: production: "app.example.com"
}

// A render of the fixture app whose upstream objects are in `from` (what the App's namespace says), with `extra` beside them.
_rehome: {
	from: string
	rel: {...}
	base:  *_rehomeBase | {...}
	appExtra: *{} | {...}
	extra: [...]
	_m: schema.#Manifests & {
		release:  schema.#Release & base & rel
		app:      {name: "app", namespace: from} & appExtra
		upstream: list.Concat([(_fixture & {ns: from, host: release.host, reg: release.environment.registry}).objects, extra])
	}
	violations: _m.violations
	upstream:   _m.upstream
	objects:    _m.objects
}

_rehomePreview: _rehome & {from: "app", rel: preview: "rc"}

_rehomeTenant: _rehome & {from: "app", base: _tenantBase, appExtra: image: pushed: "database-base": {tag: "18", digest: "sha256:\(_d)"}}

_refsNetpol: {
	apiVersion: "networking.k8s.io/v1"
	kind:       "NetworkPolicy"
	metadata: {name: "app-refs", namespace: "app"}
	spec: {
		podSelector: {}
		policyTypes: ["Egress"]
		egress: [
			{to: [{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": "app"}]},
			{to: [{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": "dapr-system"}]},
		]
	}
}
_refsConfigMap: {
	apiVersion: "v1"
	kind:       "ConfigMap"
	metadata: {name: "app-refs-cm", namespace: "app"}
	data: {
		DB:    "postgres://app-db-rw.app.svc.cluster.local:5432/app"
		CRUD:  "http://app-crud.app.svc:8080"
		OTHER: "http://jaeger.observability.svc.cluster.local:4318"
		NAME:  "app"
	}
}

cases: {
	"a 1.29 preview: upstream's objects move from the App's namespace to <app>-rc, no name changes, nothing is refused": {
		_got: {
			violations: _rehomePreview.violations
			namespaces: [for o in _rehomePreview.objects if o.kind != "Namespace" {o.metadata.namespace}]
			namespace:  [for o in _rehomePreview.objects if o.kind == "Namespace" {o.metadata.name}]
			names:      [for o in _rehomePreview.objects if o.kind != "Namespace" && o.metadata.name != "app-initdb" {o.metadata.name}]
		}
		_want: {
			violations: []
			namespaces: [for o in _rehomePreview.objects if o.kind != "Namespace" {"app-rc"}]
			namespace: ["app-rc"]
			names: list.Concat([
				[for o in _rehomePreview.upstream if o.kind != "Namespace" && o.metadata.name != "app-initdb" {o.metadata.name}],
				// PRONTO-3725's quota and limits, asserted in preview_quota.cue
				["app-preview-quota", "app-preview-limits"],
			])
		}
	}
	"a 1.29 preview: its Namespace keeps upstream's labels and gets the release's and the preview's": {
		_got:  [for o in _rehomePreview.objects if o.kind == "Namespace" {o.metadata.labels}][0]
		_want: {"pronto.dev/release": "app", "pronto.dev/preview": "rc"}
	}
	"a 1.29 tenant: upstream's objects move from the App's namespace to the tenant's, its Namespace and policies are not written": {
		_got: {
			violations: _rehomeTenant.violations
			namespaces: [for o in _rehomeTenant.objects if o.kind != "Namespace" {o.metadata.namespace}]
			kinds:      [for o in _rehomeTenant.objects if o.kind == "Namespace" || o.kind == "NetworkPolicy" {o.kind}]
		}
		_want: {
			violations: []
			namespaces: [for o in _rehomeTenant.objects if o.kind != "Namespace" {_tenantNs}]
			// the tenant's own egress policy is the engine's, upstream's are the provisioner's
			kinds: [for o in _rehomeTenant.objects if o.kind == "NetworkPolicy" {o.kind}]
		}
	}
	"the 1.21 shape is no rewrite: an App that names the release's namespace keeps upstream's objects as they are": {
		_pre: _rehome & {from: "app-rc", rel: preview: "rc"}
		_got: {
			violations: _pre.violations
			namespaces: [for o in _pre.objects if o.kind != "Namespace" {o.metadata.namespace}]
			names:      [for o in _pre.objects if o.kind == "Namespace" {o.metadata.name}]
		}
		_want: {
			violations: []
			namespaces: list.Concat([
				[for o in _pre.upstream if o.kind != "Namespace" {o.metadata.namespace}],
				// PRONTO-3725's quota and limits, asserted in preview_quota.cue
				["app-rc", "app-rc"],
			])
			names:      ["app-rc"]
		}
	}
	"production on the 1.29 shape is no rewrite either: the App's namespace is the release's": {
		_prod: _rehome & {from: "app", rel: {}, base: _rehomeBase}
		_got:  [for o in _prod.objects if o.kind != "Namespace" {o.metadata.namespace}]
		_want: [for o in _prod.upstream if o.kind != "Namespace" {o.metadata.namespace}]
	}
	"a 1.29 preview: an object in a namespace that is neither the App's nor the release's stays there and is refused": {
		_got: (_rehomePreview & {extra: [{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "c", namespace: "other"}}]}).violations
		_want: ["ConfigMap/c is in namespace other, not app-rc"]
	}
	"a 1.29 tenant: an object in another namespace is refused": {
		_got: (_rehomeTenant & {extra: [{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "c", namespace: "other"}}]}).violations
		_want: ["ConfigMap/c is in namespace other, not \(_tenantNs)"]
	}
	"a 1.29 preview: a Namespace that is not the App's is refused, as the release's alone is written": {
		_got: (_rehomePreview & {extra: [{apiVersion: "v1", kind: "Namespace", metadata: name: "kube-system"}]}).violations
		_want: ["Namespace/kube-system is not the release's namespace app-rc"]
	}
	// References inside a spec (PRONTO-740): the App's namespace is production's, and an rc's or a tenant's must never point at it.
	"a 1.29 preview: a namespaceSelector on the App's namespace and a `.app.svc` address come out pointing at app-rc": {
		_p: _rehomePreview & {extra: [_refsNetpol, _refsConfigMap]}
		_netpol: [for o in _p.objects if o.metadata.name == "app-refs" {o.spec.egress[0].to[0].namespaceSelector.matchLabels}][0]
		_other:  [for o in _p.objects if o.metadata.name == "app-refs" {o.spec.egress[1].to[0].namespaceSelector.matchLabels}][0]
		_data:   [for o in _p.objects if o.metadata.name == "app-refs-cm" {o.data}][0]
		// `==`, not unification: a field more fails
		_got: {
			violations: _p.violations
			netpol:     _netpol == {"kubernetes.io/metadata.name": "app-rc"}
			other:      _other == {"kubernetes.io/metadata.name": "dapr-system"}
			data:       _data == {DB: "postgres://app-db-rw.app-rc.svc.cluster.local:5432/app", CRUD: "http://app-crud.app-rc.svc:8080", OTHER: "http://jaeger.observability.svc.cluster.local:4318", NAME: "app"}
		}
		_want: {violations: [], netpol: true, other: true, data: true}
	}
	"a 1.29 tenant: the same references come out pointing at the tenant's namespace": {
		_p: _rehomeTenant & {extra: [_refsConfigMap]}
		_got:  [for o in _p.objects if o.metadata.name == "app-refs-cm" {o.data.CRUD}][0]
		_want: "http://app-crud.\(_tenantNs).svc:8080"
	}
	"a 1.29 preview: a reference of a form the engine does not rewrite is refused, not left pointing at production": {
		_got: (_rehomePreview & {extra: [
			{apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "expr", namespace: "app"}, spec: ingress: [{from: [{namespaceSelector: matchExpressions: [{key: "kubernetes.io/metadata.name", operator: "In", values: ["app"]}]}]}]},
			{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "ref", namespace: "app"}, data: ref: "x"},
			{apiVersion: "external-secrets.io/v1beta1", kind: "ExternalSecret", metadata: {name: "es", namespace: "app"}, spec: secretStoreRef: {name: "s", namespace: "app"}},
		]}).violations
		_want: [
			"NetworkPolicy/expr names the App's namespace app in its spec (a matchExpressions In on kubernetes.io/metadata.name), not app-rc",
			"ExternalSecret/es names the App's namespace app in its spec (a namespace field), not app-rc",
		]
	}
	"a 1.29 preview: every other form that still names the App's namespace is refused": {
		_np: {apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "n", namespace: "app"}}
		_cm: {apiVersion: "v1", kind: "ConfigMap", metadata: {name: "c", namespace: "app"}}
		_got0: [for e in [
			_np & {spec: ingress: [{from: [{namespaceSelector: matchExpressions: [{values: ["app"], operator: "In", key: "kubernetes.io/metadata.name"}]}]}]},
			_np & {spec: ingress: [{from: [{namespaceSelector: matchExpressions: [{key: "kubernetes.io/metadata.name", operator: "In", values: ["x", "app"]}]}]}]},
			_cm & {data: u: "http://app-crud.app:8080"},
			_cm & {data: u: "http://app-crud.app/x"},
			_cm & {data: u: "/v1.0/invoke/crud.app/method/x"},
			_cm & {data: u: "crud.app"},
			{apiVersion: "gateway.networking.k8s.io/v1", kind: "HTTPRoute", metadata: {name: "r", namespace: "app"}, spec: {parentRefs: [{name: "g", namespace: "app"}], rules: [{backendRefs: [{name: "s", namespace: "app"}]}]}},
			{apiVersion: "rbac.authorization.k8s.io/v1", kind: "RoleBinding", metadata: {name: "rb", namespace: "app"}, roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "Role", name: "r"}, subjects: [{kind: "ServiceAccount", name: "sa", namespace: "app"}]},
			_cm & {data: u: "x", namespaces: ["a", "app"]},
		] {(_rehomePreview & {extra: [e]}).violations}]
		_got: _got0
		_want: [
			["NetworkPolicy/n names the App's namespace app in its spec (a matchExpressions In on kubernetes.io/metadata.name), not app-rc"],
			["NetworkPolicy/n names the App's namespace app in its spec (a matchExpressions In on kubernetes.io/metadata.name), not app-rc"],
			["ConfigMap/c names the App's namespace app in its spec (a short address ending in .app), not app-rc"],
			["ConfigMap/c names the App's namespace app in its spec (a short address ending in .app), not app-rc"],
			["ConfigMap/c names the App's namespace app in its spec (a short address ending in .app), not app-rc"],
			["ConfigMap/c names the App's namespace app in its spec (a short address ending in .app), not app-rc"],
			["HTTPRoute/r names the App's namespace app in its spec (a namespace field), not app-rc"],
			// (a RoleBinding is also a kind the node's operators do not serve)
			["RoleBinding/rb names the App's namespace app in its spec (a namespace field), not app-rc", =~"^rbac.authorization.k8s.io/v1 RoleBinding/rb is not served"],
			["ConfigMap/c names the App's namespace app in its spec (a namespaces list), not app-rc"],
		]
	}
	"a 1.29 preview: a NotIn expression and an unrelated label of the same value are not references": {
		_got: (_rehomePreview & {extra: [{apiVersion: "networking.k8s.io/v1", kind: "NetworkPolicy", metadata: {name: "n", namespace: "app"}, spec: ingress: [{from: [
			{namespaceSelector: matchExpressions: [{key: "kubernetes.io/metadata.name", operator: "NotIn", values: ["app"]}]},
			{namespaceSelector: matchLabels: {team: "app"}},
		]}]}]}).violations
		_want: []
	}
	"a 1.29 preview: names that only look like the App's namespace are not refused": {
		_got: (_rehomePreview & {extra: [{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "c", namespace: "app"}, data: {a: "http://x.app-rc.svc:80", b: "svc.myapp:80", c: "app.example.com", d: "http://a.app-rc:80/", e: "https://x.example.com/app/y"}}]}).violations
		_want: []
	}
	"a short address needs a one-label host: a registry, a fully qualified name or an image is no reference, in any namespace named like a TLD": {
		_cm: {data: {a: "x.svc.cluster.local:80", b: "https://cdn.example.com/x"}}
		_got: [
			(schema.#Stray & {ns: "io", in: {spec: containers: [{image: "ghcr.io/org/img:1@sha256:abc"}], data: _cm.data}}).out,
			(schema.#Stray & {ns: "local", in: {data: {a: "http://x.svc.cluster.local:80/y"}}}).out,
		]
		_want: [[], []]
	}
	"a short address `cdn.app` is refused for a namespace app, as an in-cluster one cannot be told from a public name of two labels (documented in #Stray)": {
		_got:  (_rehomePreview & {extra: [{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "c", namespace: "app"}, data: u: "https://cdn.app/x"}]}).violations
		_want: ["ConfigMap/c names the App's namespace app in its spec (a short address ending in .app), not app-rc"]
	}
	"a render that is not rehomed is not rewritten, nor refused, for its references": {
		_p: (_rehome & {from: "app", rel: {}, base: _rehomeBase}) & {extra: [_refsNetpol, _refsConfigMap]}
		_got: {
			violations: _p.violations
			same:       [for o in _p.objects if o.metadata.name == "app-refs" || o.metadata.name == "app-refs-cm" {o}] == [for o in _p.upstream if o.metadata.name == "app-refs" || o.metadata.name == "app-refs-cm" {o}]
		}
		_want: {violations: [], same: true}
	}
}
