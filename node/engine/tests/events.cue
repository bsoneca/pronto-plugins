package tests

// An app that runs events (pronto's meta.events): upstream's render has Vector, the lake writer and the writer's volume claim, which pass as upstream
// made them. The claim is a kind the node serves (#Served.core), and a tenant's publisher writes none (#PublisherKinds). The contract test holds the
// real render against these (node/engine/fixtures/events); release_test.nu what the flow does.

_lakeClaim: {
	ns: string
	out: {
		apiVersion: "v1"
		kind:       "PersistentVolumeClaim"
		metadata:   {name: "app-lake", namespace: ns}
		spec:       {accessModes: ["ReadWriteOnce"], resources: requests: storage: "10Gi", storageClassName: "local-path"}
	}
}

cases: {
	"the lake writer's volume claim is a kind the node serves, and upstream's own object comes through as it is": {
		_r: _withServices & {upstreamExtra: [(_lakeClaim & {ns: "app"}).out]}
		_got: {
			violations: _r.violations
			claim:      _r.named["PersistentVolumeClaim/app-lake"] == (_lakeClaim & {ns: "app"}).out
		}
		_want: {violations: [], claim: true}
	}
	"a tenant's release that runs events is refused for the volume claim: its publisher writes none": {
		_got:  (_tenantRefuse & {extra: [(_lakeClaim & {ns: _tenantNs}).out]}).violations
		_want: ["PersistentVolumeClaim/app-lake is not a kind a tenant's publisher writes (#PublisherKinds)"]
	}
}
