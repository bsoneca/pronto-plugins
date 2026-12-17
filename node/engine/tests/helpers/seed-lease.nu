# A Lease as the API server holds it, seeded into the fake's state: renewed `ago` seconds ago by `holder`.
def seed-lease [w: record, name: string, holder: string, ago: int, --labelled, --duration: int = 3600] {
	mkdir ($w.state | path join lease)
	let at = ((date now) - ($ago * 1sec) | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%S.%6fZ")
	{
		apiVersion: "coordination.k8s.io/v1", kind: "Lease"
		metadata: ({name: $name, namespace: "pronto-registry", creationTimestamp: ((date now) - ($ago * 1sec) | date to-timezone UTC | format date "%Y-%m-%dT%H:%M:%SZ"), resourceVersion: "7", uid: "00000000-0000-0000-0000-000000000007"} | merge (if $labelled { {labels: {"pronto.dev/registry-lease": "true"}} } else { {} }))
		spec: {holderIdentity: $holder, leaseDurationSeconds: $duration, renewTime: $at}
	} | to json | save -f ($w.state | path join lease $name)
}
