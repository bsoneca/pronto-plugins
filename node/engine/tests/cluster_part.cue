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
	{apiVersion: "rbac.authorization.k8s.io/v1", kind: "ClusterRoleBinding", metadata: name: "studio-tenants", roleRef: {apiGroup: "rbac.authorization.k8s.io", kind: "ClusterRole", name: "studio-tenants"}, subjects: [{kind: "ServiceAccount", name: "builder", namespace: "studio-system"}]},
	{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicy", metadata: name: "studio-tenant-hosts"},
	{apiVersion: "admissionregistration.k8s.io/v1", kind: "ValidatingAdmissionPolicyBinding", metadata: name: "studio-tenant-hosts"},
]

clusterPartRelease: schema.#Release & _base & {
	clusterPart: {
		objects: _clusterPartObjects
	}
}

// every kind of the allow-list is accepted, and each object carries the part's label (the app's name, a fixed value)
clusterPartLabelled: true & (len([for o in clusterPartRelease.clusterPart.objects if o.metadata.labels["pronto.dev/cluster-part"] == "app" {o}]) == 7)

// the label and the manager are the app's, not the Node's choice
clusterPartManager: true & (clusterPartRelease.clusterPart.manager == "pronto-app")
clusterPartLabelKey: true & (clusterPartRelease.clusterPart.label == {key: "pronto.dev/cluster-part", value: "app"})

// an app without a cluster part has none, and a preview of it is as before
noClusterPart: true & (schema.#Release & _base & {preview: "rc", hosts: rc: "rc.example.com"}).clusterPart == _|_

// PRONTO-737: the guards are applied in place unless the part asks to stage them
clusterPartStagedDefault: true & (clusterPartRelease.clusterPart.staged == false)
clusterPartStaged: true & ((schema.#Release & _base & {clusterPart: {objects: _clusterPartObjects, staged: true}}).clusterPart.staged == true)
