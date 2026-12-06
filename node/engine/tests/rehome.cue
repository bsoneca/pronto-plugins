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
			names: [for o in _rehomePreview.upstream if o.kind != "Namespace" && o.metadata.name != "app-initdb" {o.metadata.name}]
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
			namespaces: [for o in _pre.upstream if o.kind != "Namespace" {o.metadata.namespace}]
			names:      ["app-rc"]
		}
	}
	"production on the 1.29 shape is no rewrite either: the App's namespace is the release's": {
		_prod: _rehome & {from: "app", rel: {}}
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
}
