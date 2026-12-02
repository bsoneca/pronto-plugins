package tests

import (
	"github.com/bsoneca/pronto-plugins/node/engine/schema"
)

// An app's cluster part (PRONTO-734): what #Release.clusterPart takes, labels and refuses. The refused shapes are in tests/refused.

_clusterPartObjects: [
	{apiVersion: "v1", kind: "Namespace", metadata: name: "studio-system"},
	{apiVersion: "v1", kind: "ServiceAccount", metadata: {name: "builder", namespace: "studio-system"}},
	{
		apiVersion: "v1"
		kind:       "Secret"
		type:       "kubernetes.io/service-account-token"
		metadata: {name: "builder-token", namespace: "studio-system", annotations: "kubernetes.io/service-account.name": "builder"}
	},
	{apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRole", metadata: name: "studio-tenants", rules: [{apiGroups: [""], resources: ["namespaces"], verbs: ["get"]}]},
	{apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRoleBinding", metadata: name: "studio-tenants"},
	{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicy", metadata: name: "studio-tenant-hosts"},
	{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicyBinding", metadata: name: "studio-tenant-hosts"},
]

clusterPartRelease: schema.#Release & _base & {
	clusterPart: {
		manager: "pronto-studio"
		objects: _clusterPartObjects
	}
}

// every kind of the allow-list is accepted, and each object carries the part's label (the app's name, by default)
clusterPartLabelled: true & (len([for o in clusterPartRelease.clusterPart.objects if o.metadata.labels["pronto.dev/cluster-part"] == "app" {o}]) == 7)

// a label of the app's own
clusterPartOwnLabel: schema.#Release & _base & {
	clusterPart: {
		label: key: "studio.example/part"
		manager: "pronto-studio"
		objects: [_clusterPartObjects[0]]
	}
	_check: true & (clusterPart.objects[0].metadata.labels["studio.example/part"] == "app")
}

// an app without a cluster part has none, and a preview of it is as before
noClusterPart: true & (schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"}).clusterPart == _|_
