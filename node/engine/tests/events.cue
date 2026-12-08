package tests

// An app that runs events (pronto's meta.events): upstream's render has Vector, the lake writer and the writer's volume claim, which pass as upstream
// made them. The claim is served for the lake writer's alone (node.cue's `violations`), and a tenant's publisher writes none (#PublisherKinds). The contract test holds the
// real render against these (node/engine/fixtures/events); release_test.nu what the flow does.

_lakeClaim: {
	ns:    string
	claim: *"app-lake" | string
	out: {
		apiVersion: "v1"
		kind:       "PersistentVolumeClaim"
		metadata:   {name: claim, namespace: ns}
		spec:       {accessModes: ["ReadWriteOnce"], resources: requests: storage: "10Gi", storageClassName: "local-path"}
	}
}

cases: {
	"the lake writer's volume claim is served for an app that runs events, and upstream's own object comes through as it is": {
		_r: _withServices & {appExtra: events: {}, upstreamExtra: [(_lakeClaim & {ns: "app"}).out]}
		_got: {
			violations: _r.violations
			claim:      _r.named["PersistentVolumeClaim/app-lake"] == (_lakeClaim & {ns: "app"}).out
		}
		_want: {violations: [], claim: true}
	}
	"a tenant's release that runs events is refused for the volume claim: its publisher writes none": {
		_got:  (_tenantRefuse & {extra: [(_lakeClaim & {ns: _tenantNs}).out], appExtra: events: {}}).violations
		_want: ["PersistentVolumeClaim/app-lake is not a kind a tenant's publisher writes (#PublisherKinds)"]
	}
	"a volume claim of upstream's other workloads (redis's, an unreplaced rclone-s3's) is still refused, with events or without": {
		_redis: (_lakeClaim & {ns: "app", claim: "app-redis"}).out
		_got: {
			plain:  (_withServices & {upstreamExtra: [_redis]}).violations
			events: (_withServices & {appExtra: events: {}, upstreamExtra: [_redis]}).violations
			// the lake's name without events is no excuse either
			noEvents: (_withServices & {upstreamExtra: [(_lakeClaim & {ns: "app"}).out]}).violations
		}
		_want: {
			plain:    ["v1 PersistentVolumeClaim/app-redis is not served by the node's operators (1.16.21 dapr, 1.30.1 cnpg, 0.10.5 external-secrets, 1.2.4 envoy-gateway)"]
			events:   _want.plain
			noEvents: ["v1 PersistentVolumeClaim/app-lake is not served by the node's operators (1.16.21 dapr, 1.30.1 cnpg, 0.10.5 external-secrets, 1.2.4 envoy-gateway)"]
		}
	}
}
