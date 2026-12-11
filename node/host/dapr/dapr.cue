// The Dapr control plane as dapr.nu applies it (README.md, "The node host"): the vendored chart of `values.version`
// (<version>.cue, written by dapr-vendor.nu) with the sizes of the node's #Dapr. dapr.nu vets the values against #Dapr and
// exports `out` with them; nothing here is a default, so a value missing is an error, never a size the node did not say.
package dapr

import (
	"list"
	"strings"
)

// The node's #Host.dapr, vetted (schema/host.cue).
values: {
	version: string
	ha:      bool
	replicas: {
		operator:  int
		sentry:    int
		injector:  int
		placement: int
	}
	scheduler: 3
	...
}

chart: [string]: {
	sha256: string
	order: [...string]
	objects: [string]: {...}
}

// The four components #Dapr sizes, each its workload and the disruption budget the chart renders for it only under HA.
// The scheduler is none of them: its StatefulSet and budget are the chart's, unchanged.
components: {
	operator: {workload: "Deployment/dapr-operator", budget: "dapr-operator-disruption-budget"}
	sentry: {workload: "Deployment/dapr-sentry", budget: "dapr-sentry-budget"}
	injector: {workload: "Deployment/dapr-sidecar-injector", budget: "dapr-sidecar-injector-disruption-budget"}
	placement: {workload: "StatefulSet/dapr-placement-server", budget: "dapr-placement-server-disruption-budget"}
}

_chart: chart[values.version]
_budgets: [for _, c in components {"PodDisruptionBudget/\(c.budget)"}]
_workloads: [for _, c in components {c.workload}]

// Placement's peers: `--initial-cluster` names exactly the members the StatefulSet runs (raft would wait for a quorum of
// members that never start). Each member is written as the chart writes the first of its three.
_placement: _chart.objects[components.placement.workload]
_args:      _placement.spec.template.spec.containers[0].args
// Where the value of `--initial-cluster` is: one flag, and its value after it.
_at: [for i, a in _args if a == "--initial-cluster" {i + 1}]
_at: [int]
_first: strings.Split(_args[_at[0]], ",")[0]
_tail:  strings.TrimPrefix(_first, "dapr-placement-server-0=dapr-placement-server-0")
_tail:  !=_first
_peers: {
	n: int
	text: strings.Join([for i in list.Range(0, n, 1) {"dapr-placement-server-\(i)=dapr-placement-server-\(i)\(_tail)"}], ",")
}
// The chart's own value is the three-member list this writes: a chart whose shape differs fails here, not on the node.
_chartPeers: _args[_at[0]] & (_peers & {n: 3}).text

// An object with its spec.replicas set.
_sized: {
	o: {...}
	n: int
	out: {
		for f, v in o if f != "spec" {(f): v}
		spec: {
			for f, v in o.spec if f != "replicas" {(f): v}
			replicas: n
		}
	}
}

_objects: {
	for k, o in _chart.objects if !list.Contains(_workloads, k) && (!list.Contains(_budgets, k) || values.ha) {(k): o}
	for name, c in components if name != "placement" {
		(c.workload): (_sized & {o: _chart.objects[c.workload], n: values.replicas[name]}).out
	}
	(components.placement.workload): {
		let s = (_sized & {o: _placement, n: values.replicas.placement}).out
		for f, v in s if f != "spec" {(f): v}
		spec: {
			for f, v in s.spec if f != "template" {(f): v}
			template: {
				for f, v in s.spec.template if f != "spec" {(f): v}
				spec: {
					for f, v in s.spec.template.spec if f != "containers" {(f): v}
					containers: [for i, c in s.spec.template.spec.containers {
						if i == 0 {
							for f, v in c if f != "args" {(f): v}
							args: [for j, a in c.args {
								if j == _at[0] {(_peers & {n: values.replicas.placement}).text}
								if j != _at[0] {a}
							}]
						}
						if i > 0 {c}
					}]
				}
			}
		}
	}
}

out: {
	version: values.version
	// What dapr.nu applies, in the chart's order: every object, a component's workload alone (--only), or nothing of the scheduler's
	// beyond the chart's.
	objects: [for k in _chart.order if _objects[k] != _|_ {_objects[k]}]
	only: {for name, c in components {(name): [_objects[c.workload]]}}
	// The budgets dapr.nu deletes when HA is off (each by the uid and resourceVersion it read), and the workloads whose
	// app.kubernetes.io/version it checks before any write.
	retire: [if !values.ha for _, c in components {c.budget}]
	workloads: list.Concat([_workloads, ["StatefulSet/dapr-scheduler-server"]])
	placement: {
		workload: components.placement.workload
		replicas: values.replicas.placement
	}
}
