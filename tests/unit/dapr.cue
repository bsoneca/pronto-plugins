package unit

import (
	"list"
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

// --- dapr.nu apply on a fake node (tests/unit/dapr.js, dapr_kubectl.js): the node starts as installed with HA (every count 3, owned by
// the server-side apply as kubectl, placement's three peers and their raft-log claims, the four HA budgets) and `start` changes it. ---

// nu wraps a long error message at a space, with `| ` at the start of the next line: a match across a wrap allows both.
_daprW: "(?:\\s|\\|)+"

// The node with HA off already done: every sized count 1, placement's one peer, no claim, no HA budget.
_daprSized: {
	workloads: {
		"Deployment/dapr-operator": replicas:         1
		"Deployment/dapr-sentry": replicas:           1
		"Deployment/dapr-sidecar-injector": replicas: 1
		"StatefulSet/dapr-placement-server": {replicas: 1, peers: 1}
	}
	pdbs: {}
	claims: *[] | [...string]
}

cases: "--check is a server-side diff as kubectl and a dry run of each delete: nothing written, and it exits 1": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [["--check"]]}]},
		{keep: "s"},
		{get: "last.code", expect: 1},
		{use: "s"},
		{get: "last.sent", holds: [
			{verb: "diff"},
			{verb: "delete", dryRun: ["All"], preconditions: {uid: "uid-0", resourceVersion: "000"}},
			{verb: "delete", dryRun: ["All"], preconditions: {uid: "uid-1"}},
			{verb: "delete", dryRun: ["All"], preconditions: {uid: "uid-2"}},
			{verb: "delete", dryRun: ["All"], preconditions: {uid: "uid-3"}},
		]},
		{use: "s"},
		{get: "last.sent.0.kinds", matches: "^(?![\\s\\S]*\\b(Secret|ConfigMap)\\b)", why: "no Secret or ConfigMap is sent"},
		{use: "s"},
		{get: "last.calls", matches: "^(?![\\s\\S]*(^|,)(apply|rollout|wait|scale) )", why: "nothing applied, rolled, waited on or scaled"},
		{use: "s"},
		{get: "last.out", matches: "an apply would refuse: placement's peers change from 3 to 1, and it runs 3 replicas and its raft-log claims are left"},
		{use: "s"},
		{get: "state", holds: {workloads: {"Deployment/dapr-operator": {replicas: 3}, "StatefulSet/dapr-placement-server": {replicas: 3, peers: 3}}, pdbs: {"dapr-operator-disruption-budget": {uid: "uid-0"}}}, why: "the dry runs changed nothing"},
	]
}

cases: "--check exits 0 when nothing differs: an HA node under HA values, a sized node under the defaults": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprHA, runs: [["--check"]]}]},
		{get: "last", holds: {code: 0}},
		{get: "out", matches: "the control plane is as #Dapr says"},
		{call: "dapr.session", args: [{values: _daprDefaults, start: _daprSized, runs: [["--check"]]}]},
		{get: "last", holds: {code: 0}},
		{get: "calls", matches: "^(?![\\s\\S]*delete)", why: "no budget left to try"},
	]
}

cases: "apply writes server-side as kubectl: the shared objects, then operator, sentry, injector, placement, each rolled out, then the budgets by uid": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, start: {workloads: "StatefulSet/dapr-placement-server": replicas: 0, claims: []}, runs: [[]]}]},
		{keep: "s"},
		{get: "last.code", expect: 0},
		{use: "s"},
		{get: "last.sent", holds: [
			{verb: "apply"},
			{verb: "apply", names: ["Deployment/dapr-operator"], replicas: [1]},
			{verb: "apply", names: ["Deployment/dapr-sentry"], replicas: [1]},
			{verb: "apply", names: ["Deployment/dapr-sidecar-injector"], replicas: [1]},
			{verb: "apply", names: ["StatefulSet/dapr-placement-server"], replicas: [1], peers: [1]},
			{verb: "delete", dryRun: null, preconditions: {uid: "uid-0", resourceVersion: "000"}},
			{verb: "delete", dryRun: null, preconditions: {uid: "uid-1", resourceVersion: "100"}},
			{verb: "delete", dryRun: null, preconditions: {uid: "uid-2", resourceVersion: "200"}},
			{verb: "delete", dryRun: null, preconditions: {uid: "uid-3", resourceVersion: "300"}},
		]},
		{use: "s"},
		{get: "last.sent.0.names", matches: "^(?![\\s\\S]*(Deployment/|StatefulSet/dapr-placement-server))", why: "the shared objects hold no sized workload"},
		{use: "s"},
		{get: "last.calls", matches: "rollout status deployment/dapr-operator[\\s\\S]*rollout status deployment/dapr-sentry[\\s\\S]*rollout status deployment/dapr-sidecar-injector[\\s\\S]*rollout status statefulset/dapr-placement-server"},
		{use: "s"},
		{get: "state", holds: {workloads: {"Deployment/dapr-operator": {replicas: 1}, "StatefulSet/dapr-placement-server": {replicas: 1, peers: 1}, "StatefulSet/dapr-scheduler-server": {replicas: 3}}, pdbs: {}}},
	]
}

cases: "--only applies one component's workload alone, waits for it, and retires no budget; --only scheduler is refused before any login": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [["--only", "operator"]]}]},
		{keep: "s"},
		{get: "last", holds: {code: 0, sent: [{verb: "apply", names: ["Deployment/dapr-operator"], replicas: [1]}]}},
		{get: "calls", matches: "rollout status deployment/dapr-operator"},
		{use: "s"},
		{get: "state.workloads", holds: {"Deployment/dapr-operator": {replicas: 1}, "Deployment/dapr-sentry": {replicas: 3}, "StatefulSet/dapr-placement-server": {replicas: 3}}},
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [["--only", "sentry", "--check"]]}]},
		{get: "last", holds: {code: 1, sent: [{verb: "diff", names: ["Deployment/dapr-sentry"]}]}, why: "--only checks no budget"},
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [["--only", "scheduler"]]}]},
		{get: "last", holds: {code: 1, ssh: 0}},
		{get: "err", matches: "--only\(_daprW)takes"},
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [["--only", "foo"]]}]},
		{get: "last", holds: {code: 1, ssh: 0}},
	]
}

cases: "a missing trust bundle, or one without issuer.key, refuses before any diff or write, with --check too": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, start: {bundle: null}, runs: [["--check"], []]}]},
		{keep: "s"},
		{get: "runs.0", holds: {code: 1, sent: []}},
		{get: "err", matches: "dapr-trust-bundle"},
		{use: "s"},
		{get: "runs.1", holds: {code: 1, sent: []}},
		{call: "dapr.session", args: [{values: _daprDefaults, start: {bundle: ["ca.crt", "issuer.crt"]}, runs: [["--check"], []]}]},
		{keep: "p"},
		{get: "runs.0", holds: {code: 1, sent: []}},
		{get: "err", matches: "lacks\(_daprW)issuer\\.key"},
		{use: "p"},
		{get: "runs.1", holds: {code: 1, sent: []}},
	]
}

cases: "a workload on another version refuses: this sizes, it upgrades nothing": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, start: {versions: "Deployment/dapr-sentry": "1.16.20"}, runs: [["--check"]]}]},
		{get: "last", holds: {code: 1, sent: []}},
		{get: "err", matches: "runs\(_daprW)1\\.16\\.20,\(_daprW)not\(_daprW)1\\.16\\.21"},
	]
}

cases: "placement's peers change only with no member running and no raft-log claim left: a shrink, at 0 with claims left, a grow 1 to 3": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [[], ["--only", "placement"]]}]},
		{keep: "running"},
		{get: "runs.0", holds: {code: 1, sent: []}, why: "nothing is written before the refusal, not even the shared objects"},
		{get: "err", matches: "peers\(_daprW)change\(_daprW)from\(_daprW)3\(_daprW)to\(_daprW)1,\(_daprW)and\(_daprW)it\(_daprW)runs\(_daprW)3\(_daprW)replicas"},
		{use: "running"},
		{get: "runs.1", holds: {code: 1, sent: []}},
		{call: "dapr.session", args: [{values: _daprDefaults, start: {workloads: "StatefulSet/dapr-placement-server": replicas: 0}, runs: [["--only", "placement"], ["--check"]]}]},
		{keep: "claims"},
		{get: "runs.0", holds: {code: 1, sent: []}, why: "at 0, but pod 0's log still names three peers"},
		{get: "err", matches: "raft-log\(_daprW)claims\(_daprW)are\(_daprW)left"},
		{use: "claims"},
		{get: "runs.1.out", matches: "an apply would refuse: placement's peers change from 3 to 1, and its raft-log claims are left: raft-log-dapr-placement-server-0"},
		{use: "claims"},
		{get: "runs.1.out", matches: "^(?![\\s\\S]*dapr-scheduler-data-dir)", why: "the scheduler's claims are not placement's"},
		{call: "dapr.session", args: [{values: _daprDefaults, start: {workloads: "StatefulSet/dapr-placement-server": replicas: 0, claims: []}, runs: [["--check"], ["--only", "placement"]]}]},
		{keep: "ready"},
		{get: "runs.0.out", matches: "peers change from 3 to 1: it runs 0 replicas and no raft-log claim is left, so the apply may"},
		{use: "ready"},
		{get: "runs.1", holds: {code: 0, sent: [{verb: "apply", replicas: [1], peers: [1]}]}},
		{use: "ready"},
		{get: "state.workloads.StatefulSet/dapr-placement-server", holds: {replicas: 1, peers: 1}},
		{call: "dapr.session", args: [{values: _daprHA, start: _daprSized & {claims: ["raft-log-dapr-placement-server-0"]}, runs: [["--only", "placement"], ["--check"]]}]},
		{keep: "grow"},
		{get: "runs.0", holds: {code: 1, sent: []}, why: "a grow is a change of peers too: the one member's log names one"},
		{get: "err", matches: "peers\(_daprW)change\(_daprW)from\(_daprW)1\(_daprW)to\(_daprW)3"},
		{use: "grow"},
		{get: "runs.1.out", matches: "an apply would refuse: placement's peers change from 1 to 3, and it runs 1 replicas and its raft-log claims are left"},
	]
}

cases: "--placement-to-zero applies placement at 0 with its live peers, as kubectl, deletes no claim, and the apply after the claims go owns the count": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [
			["--placement-to-zero", "--check"],
			["--placement-to-zero"],
			{operator: "remove-claims"},
			["--only", "placement"],
		]}]},
		{keep: "s"},
		{get: "runs.0", holds: {code: 1, sent: [{verb: "diff", names: ["StatefulSet/dapr-placement-server"], replicas: [0], peers: [3]}]}},
		{use: "s"},
		{get: "runs.1", holds: {code: 0, sent: [{verb: "apply", names: ["StatefulSet/dapr-placement-server"], replicas: [0], peers: [3]}]}, why: "only the count changes: the template is the live one"},
		{use: "s"},
		{get: "runs.1.calls", matches: "wait --for=delete pod -l app=dapr-placement-server"},
		{use: "s"},
		{get: "runs.1.calls", matches: "^(?![\\s\\S]*(delete --raw|delete pvc|delete persistentvolumeclaim))", why: "the claims are the operator's to remove"},
		{use: "s"},
		{get: "runs.1.out", matches: "raft-log claims are left for the operator: raft-log-dapr-placement-server-0, raft-log-dapr-placement-server-1, raft-log-dapr-placement-server-2"},
		{use: "s"},
		{get: "runs.3", holds: {code: 0, sent: [{verb: "apply", replicas: [1], peers: [1]}]}},
		{use: "s"},
		{get: "state.workloads.StatefulSet/dapr-placement-server", holds: {replicas: 1, peers: 1, owner: "kubectl/Apply"}},
		{call: "dapr.session", args: [{values: _daprDefaults, runs: [["--placement-to-zero", "--only", "placement"]]}]},
		{get: "last", holds: {code: 1, ssh: 0}},
	]
}

cases: "a count another manager owns (`kubectl scale` is kubectl/Update) is a conflict the apply and the check stop on": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, start: {workloads: "StatefulSet/dapr-placement-server": {replicas: 0, owner: "kubectl/Update"}, claims: []}, runs: [["--only", "placement"], ["--check"], ["--placement-to-zero"], ["--only", "placement"]]}]},
		{keep: "s"},
		{get: "runs.0.code", expect: 1},
		{use: "s"},
		{get: "runs.0.err", matches: "conflict\(_daprW)with\(_daprW)\"kubectl\"\(_daprW)using\(_daprW)apps/v1\(_daprW)\\(Update\\)"},
		{use: "s"},
		{get: "runs.1.code", expect: 1},
		{use: "s"},
		{get: "runs.1.err", matches: "kubectl\(_daprW)diff\(_daprW)failed[\\s\\S]*conflict"},
		{use: "s"},
		{get: "runs.3.code", expect: 1, why: "applying the same 0 shares the count with the scale's manager, it does not take it: never scale by hand"},
		{use: "s"},
		{get: "state.workloads.StatefulSet/dapr-placement-server", holds: {replicas: 0}},
	]
}

cases: "ssh's own failure (255) stops the run at once, with no further login": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: _daprDefaults, ssh255: "diff --server-side", runs: [["--check"]]}]},
		{get: "last", holds: {code: 1, ssh: 5}, why: "the bundle, the workloads, the claims, the budgets, then the failed diff: nothing after"},
		{get: "err", matches: "ssh\(_daprW)failed"},
		{call: "dapr.session", args: [{values: _daprDefaults, ssh255: "dapr-trust-bundle", runs: [[]]}]},
		{get: "last", holds: {code: 1, ssh: 1, sent: []}},
	]
}

cases: "values #Dapr refuses never reach the node": {
	suite: "dapr"
	steps: [
		{call: "dapr.session", args: [{values: (_daprWith & {scheduler: 1}).out, runs: [["--check"]]}]},
		{get: "last", holds: {code: 1, ssh: 0}},
		{get: "err", matches: "not\(_daprW)what\(_daprW)#Dapr\(_daprW)allows"},
		{call: "dapr.session", args: [{values: (_daprWith & {placement: 2}).out, runs: [[]]}]},
		{get: "last", holds: {code: 1, ssh: 0}},
		{call: "dapr.session", args: [{values: (_daprWith & {version: "1.17.0"}).out, runs: [[]]}]},
		{get: "last", holds: {code: 1, ssh: 0}},
	]
}

_daprChartSample: [
	{apiVersion: "v1", kind: "Secret", metadata: {name: "dapr-trust-bundle", namespace: "dapr-system"}},
	{apiVersion: "v1", kind: "ConfigMap", metadata: {name: "dapr-trust-bundle", namespace: "dapr-system"}},
	{apiVersion: "rbac.authorization.k8s.io/v1", kind: "Role", metadata: {name: "secret-reader", namespace: "default"}},
	{apiVersion: "rbac.authorization.k8s.io/v1", kind: "RoleBinding", metadata: {name: "dapr-secret-reader", namespace: "default"}},
	{apiVersion: "v1", kind: "ServiceAccount", metadata: {name: "dapr-operator", namespace: "dapr-system"}},
	{apiVersion: "admissionregistration.k8s.io/v1", kind: "MutatingWebhookConfiguration", metadata: name: "dapr-sidecar-injector", webhooks: [{name: "a", clientConfig: {caBundle: "Zm9v", service: name: "dapr-sidecar-injector"}}]},
]

cases: "dapr-vendor.nu drops the trust bundle, the default namespace's secret reader and the webhook's caBundle, and refuses a CRD or a Secret left": {
	suite: "dapr"
	steps: [
		{call: "dapr.vendor", args: [{objects: _daprChartSample}]},
		{holds: {code: 0, kept: ["ServiceAccount/dapr-operator", "MutatingWebhookConfiguration/dapr-sidecar-injector"], webhooks: [[{name: "a", clientConfig: {service: name: "dapr-sidecar-injector"}}]]}},
		{get: "webhooks.0.0.clientConfig.caBundle", matches: "^undefined$"},
		{call: "dapr.vendor", args: [{objects: list.Concat([_daprChartSample, [{apiVersion: "apiextensions.k8s.io/v1", kind: "CustomResourceDefinition", metadata: name: "components.dapr.io"}]])}]},
		{holds: {code: 1}},
		{get: "err", matches: "--include-crds"},
		{call: "dapr.vendor", args: [{objects: list.Concat([_daprChartSample, [{apiVersion: "v1", kind: "Secret", metadata: {name: "other", namespace: "dapr-system"}}]])}]},
		{holds: {code: 1}},
		{get: "err", matches: "a\(_daprW)Secret\(_daprW)is\(_daprW)left"},
	]
}
