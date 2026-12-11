package unit

import (
	hostschema "github.com/bsoneca/pronto-plugins/node/host/schema"
	engineschema "github.com/bsoneca/pronto-plugins/node/engine/schema"
	"github.com/bsoneca/pronto-plugins/node/host/dapr"
	"github.com/bsoneca/pronto-plugins/node/host/dapr/fixtures"
)

// The node's Dapr control plane (node/host/dapr.nu, PRONTO-3569): the vendored chart (node/host/dapr/1.16.21.cue) sized by #Dapr.
// tests/unit/dapr.js runs `dapr.nu render` in nu, the vetting included; the fixtures are what a live install runs, and the rendering
// is held to them below in CUE, so a vendored file that drifts from the installed one fails the cases' own evaluation.

_daprDefaults: hostschema.#Dapr & {}
_daprHA: hostschema.#Dapr & {ha: true}

// Values as a hand-edited host.json may hold them, each field changeable alone: only #Dapr, in dapr.nu, says which are refused.
_daprWith: {
	version:   *"1.16.21" | string
	ha:        *false | bool
	scheduler: *3 | int
	operator:  *1 | int
	placement: *1 | int
	out: {
		"version": version
		"ha":      ha
		kubectl:   "k3s kubectl"
		replicas: {"operator": operator, sentry: operator, injector: operator, "placement": placement}
		"scheduler": scheduler
	}
}

// The rendering of the defaults, as CUE evaluates it (dapr.nu exports the same `out`).
_daprRendered: {for o in (dapr & {values: _daprDefaults}).out.objects {("\(o.kind)/\(o.metadata.name)"): o}}

// Each fixture unified with what the defaults render: a field both set must agree, a list must have as many elements. What the API
// server adds (its defaults) the rendering leaves out, and false the server drops (readOnly: false) unifies with its absence.
// The scheduler is the chart's at every size: its StatefulSet and both Services.
_daprLive: {
	schedulerStatefulSet: _daprRendered["StatefulSet/dapr-scheduler-server"] & fixtures.live.schedulerStatefulSet
	schedulerService:     _daprRendered["Service/dapr-scheduler-server"] & fixtures.live.schedulerService
	schedulerServiceA:    _daprRendered["Service/dapr-scheduler-server-a"] & fixtures.live.schedulerServiceA
	// A change of size leaves the pod template as the live one, so the pod that stays is not restarted.
	operatorTemplate: _daprRendered["Deployment/dapr-operator"].spec.template & fixtures.live.operatorTemplate
	sentryTemplate:   _daprRendered["Deployment/dapr-sentry"].spec.template & fixtures.live.sentryTemplate
	injectorTemplate: _daprRendered["Deployment/dapr-sidecar-injector"].spec.template & fixtures.live.injectorTemplate
}

cases: "the defaults: one replica of the operator, sentry, the injector and placement, and the scheduler at 3": {
	suite: "dapr"
	steps: [
		{value: _daprDefaults, holds: {ha: false, replicas: {operator: 1, sentry: 1, injector: 1, placement: 1}, scheduler: 3}},
		{call: "dapr.render", args: [{values: _daprDefaults}], holds: {code: 0}},
		{pick: [
			"objects.Deployment/dapr-operator.spec.replicas",
			"objects.Deployment/dapr-sentry.spec.replicas",
			"objects.Deployment/dapr-sidecar-injector.spec.replicas",
			"objects.StatefulSet/dapr-placement-server.spec.replicas",
			"objects.StatefulSet/dapr-scheduler-server.spec.replicas",
		], expect: [1, 1, 1, 1, 3]},
	]
}

cases: "HA gives 3 everywhere and the four budgets the chart renders under HA": {
	suite: "dapr"
	steps: [
		{call: "dapr.render", args: [{values: _daprHA}], holds: {code: 0}},
		{keep: "r"},
		{pick: [
			"objects.Deployment/dapr-operator.spec.replicas",
			"objects.Deployment/dapr-sentry.spec.replicas",
			"objects.Deployment/dapr-sidecar-injector.spec.replicas",
			"objects.StatefulSet/dapr-placement-server.spec.replicas",
			"objects.StatefulSet/dapr-scheduler-server.spec.replicas",
		], expect: [3, 3, 3, 3, 3]},
		{use: "r"},
		{pick: [
			"objects.PodDisruptionBudget/dapr-operator-disruption-budget.kind",
			"objects.PodDisruptionBudget/dapr-sentry-budget.kind",
			"objects.PodDisruptionBudget/dapr-sidecar-injector-disruption-budget.kind",
			"objects.PodDisruptionBudget/dapr-placement-server-disruption-budget.kind",
			"objects.PodDisruptionBudget/dapr-scheduler-server-disruption-budget.kind",
		], expect: ["PodDisruptionBudget", "PodDisruptionBudget", "PodDisruptionBudget", "PodDisruptionBudget", "PodDisruptionBudget"]},
		{use: "r"},
		{call: "dapr.peers", args: ["$r.objects"], expect: [
			"dapr-placement-server-0=dapr-placement-server-0.dapr-placement-server.dapr-system.svc.cluster.local:8201",
			"dapr-placement-server-1=dapr-placement-server-1.dapr-placement-server.dapr-system.svc.cluster.local:8201",
			"dapr-placement-server-2=dapr-placement-server-2.dapr-placement-server.dapr-system.svc.cluster.local:8201",
		], why: "the chart's own three peers"
		},
	]
}

cases: "with HA off the four HA budgets are not rendered, the scheduler's is": {
	suite: "dapr"
	steps: [
		{call: "dapr.render", args: [{values: _daprDefaults}], holds: {code: 0}},
		{get: "objects.PodDisruptionBudget/dapr-operator-disruption-budget", matches: "^undefined$"},
		{value: [for k, _ in _daprRendered if k =~ "^PodDisruptionBudget/" {k}], expect: ["PodDisruptionBudget/dapr-scheduler-server-disruption-budget"]},
	]
}

cases: "a scheduler of anything but 3, an even placement or HA with fewer replicas is refused, before any node is asked": {
	suite: "dapr"
	steps: [
		{call: "dapr.render", args: [{values: (_daprWith).out}], holds: {code: 0}, why: "the base every refusal below changes one field of"},
		{call: "dapr.render", args: [{values: (_daprWith & {scheduler: 1}).out}], holds: {code: 1}},
		{get: "err", matches: "not what #Dapr allows"},
		{call: "dapr.render", args: [{values: (_daprWith & {scheduler: 5}).out}], holds: {code: 1}},
		{get: "err", matches: "not what #Dapr allows"},
		{call: "dapr.render", args: [{values: (_daprWith & {placement: 2}).out}], holds: {code: 1}, why: "a raft group of two loses its quorum with either member"},
		{get: "err", matches: "not what #Dapr allows"},
		{call: "dapr.render", args: [{values: (_daprWith & {ha: true, operator: 3, placement: 1}).out}], holds: {code: 1}, why: "HA is 3 of each"},
		{get: "err", matches: "not what #Dapr allows"},
		{call: "dapr.render", args: [{values: (_daprWith & {version: "1.17.0"}).out}], holds: {code: 1}, why: "no other chart is vendored"},
		{get: "err", matches: "not what #Dapr allows"},
	]
}

cases: "#Dapr's version is the engine's #Operators.dapr": {
	suite: "dapr"
	steps: [
		{value: _daprDefaults.version, expect: (engineschema.#Operators & {}).dapr},
		{value: [for v, _ in dapr.chart {v}], expect: [_daprDefaults.version], why: "the one chart vendored is that version"},
	]
}

cases: "no Secret, ConfigMap, CRD or Namespace is rendered, and the webhook carries no caBundle": {
	suite: "dapr"
	steps: [
		{call: "dapr.render", args: [{values: _daprDefaults}], holds: {code: 0, caBundle: false}},
		{get: "kinds", matches: "^(?![\\s\\S]*\\b(Secret|ConfigMap|CustomResourceDefinition|Namespace)\\b)"},
		{call: "dapr.render", args: [{values: _daprHA}], holds: {code: 0, caBundle: false}},
		{get: "kinds", matches: "^(?![\\s\\S]*\\b(Secret|ConfigMap|CustomResourceDefinition|Namespace)\\b)"},
	]
}

cases: "placement's --initial-cluster names exactly the members it runs": {
	suite: "dapr"
	steps: [
		{call: "dapr.render", args: [{values: _daprDefaults}], holds: {code: 0}},
		{keep: "one"},
		{call: "dapr.peers", args: ["$one.objects"], expect: ["dapr-placement-server-0=dapr-placement-server-0.dapr-placement-server.dapr-system.svc.cluster.local:8201"]},
		{call: "dapr.render", args: [{values: (_daprWith & {placement: 3}).out}], holds: {code: 0}},
		{keep: "three"},
		{call: "dapr.peers", args: ["$three.objects"]},
		{get: "length", expect: 3},
	]
}

cases: "the scheduler's StatefulSet and Services and the three Deployments' pod templates are the live ones": {
	suite: "dapr"
	steps: [
		{value: _daprLive.schedulerStatefulSet.spec.replicas, expect: 3, why: "the scheduler is the live one at 3"},
		{value: _daprLive.schedulerService.spec.clusterIP, expect: "None"},
		{value: _daprLive.schedulerServiceA.spec.ports[0].port, expect: 443},
		{value: [_daprLive.operatorTemplate.spec.containers[0].image, _daprLive.sentryTemplate.spec.containers[0].image, _daprLive.injectorTemplate.spec.containers[0].image], expect: ["ghcr.io/dapr/operator:1.16.21", "ghcr.io/dapr/sentry:1.16.21", "ghcr.io/dapr/injector:1.16.21"]},
	]
}
