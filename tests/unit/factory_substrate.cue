// Multi-node Agent Substrate (ate.dev) unit cases (factory/substrate.cue, factory/substrate.json, factory/substrate.js).
// All fixtures, paths, and tokens are invented placeholders.
package unit

import (
	"list"
	"strings"
	fy "github.com/bsoneca/pronto-plugins/factory"
)

// PRONTO-3671 as a fact: no local model's env names the Mac's gateway or the port its server answers on.
_factLocalEnvClean: true & and([for m, l in fy.substrate.implementModel.local for e in l.env {!strings.Contains(e.value, fy.substrate.isolation.hostGateway) && !strings.Contains(e.value, ":\(fy.meter.relay.local.port)")}])

_ateletDs: {spec: template: spec: containers: [{name: "atelet", ...}]}

// The head of a target's saytw, as pronto writes it.
_saytw: {
	v:    string
	text: "#!/bin/sh\nset -e\n\nSAYT_VERSION=\"${SAYT_VERSION:-\(v)}\"\n"
}

_pinsSame: {lock: *"M1" | string, host: *"H1" | string, mod: *"C1" | string, saytw: *"S1" | string}

_hatchSame: {lock: "L1", pkg: "P1", pkgLock: "K1"}

_subTpl: {
	metadata: {atespace: "pronto-factory", name: "factory-actor-a"}
	resources: limits: {cpuMillicores: 2000, memoryBytes: *4294967296 | int | string}
	containers: [{name: "actor", image: *"x@sha256:1" | string}]
}

_subEnv: {
	metadata: {atespace: "pronto-factory", name: "factory-actor-a"}
	containers: [{name: "actor"}]
}

_subRunId:  "11111111-2222-4333-8444-555555555555"
_subRunId2: "66666666-2222-4333-8444-555555555555"

// PRONTO-3764: PRONTO-1138 attempt 2 ended on one 503 from `GET /process/:id`, with no reason and no cost.
_subActorA: {metadata: name: "fa-\(_subRunId)-implement"}
_subPoll:   fy.substrate.actorPoll
_subActorOnA: _subActorA & {status: {assignedNode: fy.substrate.workerPools.implement.nodeName, workerAssignment: workerPool: fy.substrate.workerPools.implement.name}}
_subPods: {items: [
	{metadata: name: "\(fy.substrate.workerPools.implement.name)-abc", spec: nodeName: fy.substrate.workerPools.implement.nodeName, status: containerStatuses: [{name: "worker", lastState: terminated: {reason: "OOMKilled", exitCode: 137}}]},
	{metadata: name: "\(fy.substrate.workerPools.verify.name)-xyz", spec: nodeName: fy.substrate.workerPools.verify.nodeName, status: containerStatuses: [{name: "worker", state: running: {}}]},
]}
_subWalkA:  {rel: "a/x.jsonl", path: "/work/claude/projects/a/x.jsonl", isFile: true, isSymlink: false, size: 40}
_subWalkB:  {rel: "b/y.jsonl", path: "/work/claude/projects/b/y.jsonl", isFile: true, isSymlink: false, size: 60}
_subCap:    {fileBytes: 100, attemptBytes: 250}
_subTakeA:  {rel: "a/x.jsonl", path: "/work/claude/projects/a/x.jsonl", size: 40}
_subTakeB:  {rel: "b/y.jsonl", path: "/work/claude/projects/b/y.jsonl", size: 60}

// What actorTemplateManifest reads of the substrate besides the role's `actors` entry and `actorDefaults` (a case sets those itself).
_subTplBase: {
	atespace:       fy.substrate.atespace
	trustBundle:    fy.substrate.trustBundle
	registry:       fy.substrate.registry
	actorTemplates: fy.substrate.actorTemplates
	workerPools:    fy.substrate.workerPools
}
_subOkDefaults: {
	containerName:        "actor"
	port:                 8080
	wakeupPath:           "/readyz"
	wakeupTimeoutSeconds: 30
	cpuMillicores:        2000
	actorMemoryBytes:     *3758096384 | int
	preferredFidelity:    "SNAPSHOT_FIDELITY_MEMORY"
	goldenSnapshotMode:   *"GOLDEN_SNAPSHOT_MODE_DISABLED" | string
	placeholderToken:     "placeholder-do-not-use"
	env: *[{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "placeholder-do-not-use"}] | [...{name: string, value: string}]
}
_subOkActors: {
	implement: {role: "implement", injectCredential: true, env: []}
	verify: {role: "verify", injectCredential: false, env: []}
}

// A pool's actors as `ate get actors -o json` prints them: the template a run's actor was made from.
_subActor: {
	_run:  string
	_role: string
	_nm:   string
	actorTemplate: {atespace: "pronto-factory", name: "fa-\(_run)-\(_role)"}
	metadata: {atespace: "pronto-factory", name: _nm}
	status: state: "ACTOR_STATE_RUNNING"
}
_subImplLive:   _subActor & {_run: _subRunId, _role: "implement", _nm: "fa-pronto-1-11111111"}
_subVerifyLive: _subActor & {_run: _subRunId, _role: "verify", _nm: "fb-pronto-1-11111111"}
_subImplLive2:  _subActor & {_run: _subRunId2, _role: "implement", _nm: "fa-pronto-2-66666666"}
// Pools a case changes (a second implement worker, both roles on one node) are spelled out: a committed value cannot be overridden.
// The WorkerPools as `kubectl get workerpools -o json` prints them when the cluster is as configured.
// Resources come from the configured pool of the same name, as the API server prints them back (`4000m` would read `4`).
_subPoolByName: {for _, v in fy.substrate.workerPools {(v.name): v}}
_subLivePool: {
	_p: _
	_c: _subPoolByName[_p.name]
	metadata: name: _p.name
	spec: {replicas: _p.replicas, template: {
		labels: _p.labels
		nodeSelector: {"kubernetes.io/hostname": _p.nodeName}
		resources: {requests: {cpu: _c.requestsCpu, memory: _c.requestsMemory}, limits: {cpu: _c.limitsCpu, memory: _c.limitsMemory}}
	}}
}
// The verify pool as the VM still had it before PRONTO-3814 (limits.cpu 2), and the same pool with its amounts in another unit.
_subOldVerifyPool: {
	metadata: name: "factory-worker-b"
	spec: {replicas: 1, template: {
		labels: fy.substrate.workerPools.verify.labels
		nodeSelector: {"kubernetes.io/hostname": fy.substrate.workerPools.verify.nodeName}
		resources: {requests: {cpu: "250m", memory: "2Gi"}, limits: {cpu: "2", memory: "10240Mi"}}
	}}
}
_subSameVerifyPoolOtherUnits: {
	metadata: name: "factory-worker-b"
	spec: {replicas: 1, template: {
		labels: fy.substrate.workerPools.verify.labels
		nodeSelector: {"kubernetes.io/hostname": fy.substrate.workerPools.verify.nodeName}
		resources: {requests: {cpu: "0.25", memory: "2048Mi"}, limits: {cpu: "4000m", memory: "10Gi"}}
	}}
}
_subLivePools: {items: [
	_subLivePool & {_p: fy.substrate.workerPools.implement},
	_subLivePool & {_p: fy.substrate.workerPools.verify},
]}
// A resumed actor as `ate get actors -o json` prints it (live, 2026-12-10).
_subResumed: {
	_nm: string
	_node: string
	_pool: string
	metadata: name: _nm
	status: {assignedNode: _node, state: "ACTOR_STATE_RUNNING", workerAssignment: {nodeName: _node, workerPool: _pool}}
}
_subTwoImpl: {
	implement: {name: "factory-worker-a", role: "implement", replicas: 2, nodeName: "kind-worker"}
	verify:    fy.substrate.workerPools.verify
}

_subNodesReady: {
	items: [
		{
			metadata: {
				name: "kind-control-plane"
				labels: {"node-role.kubernetes.io/control-plane": ""}
			}
			spec: taints: [{key: "node-role.kubernetes.io/control-plane", effect: "NoSchedule"}]
			status: conditions: [{type: "Ready", status: "True"}]
		},
		{
			metadata: {name: "kind-worker", labels: {}}
			status: conditions: [{type: "Ready", status: "True"}]
		},
		{
			metadata: {name: "kind-worker2", labels: {}}
			status: conditions: [{type: "Ready", status: "True"}]
		},
	]
}

_subNodesOneReady: {
	items: [
		{
			metadata: {
				name: "kind-control-plane"
				labels: {"node-role.kubernetes.io/control-plane": ""}
			}
			status: conditions: [{type: "Ready", status: "True"}]
		},
		{
			metadata: {name: "kind-worker", labels: {}}
			status: conditions: [{type: "Ready", status: "True"}]
		},
		{
			metadata: {name: "kind-worker2", labels: {}}
			status: conditions: [{type: "Ready", status: "False"}]
		},
	]
}

_subProntoTargets: {
	admittedTargets: [
		{path: "tools/factory", admitted: true, fromRoot: true, verbs: ["cue vet -c ./tools/factory", "cue export ./tools/factory -e targetConfig --out json | diff - tools/factory/config.json", "deno lint --no-config --ignore=tools/factory/tests/unit.ts,tools/factory/tests/unit/select.js tools/factory", "deno check --no-config tools/factory/*.ts", "(cd tools/factory && UNIT_ALL=1 deno test --no-config --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- target)", "(cd tools/factory && UNIT_ALL=1 deno test --no-config --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- cli)"]},
		{path: "apps/brawl-chess", admitted: true, verbs: ["(cd apps/brawl-chess && mkdir -p join && trap 'rm -rf join' EXIT && cue-0.18 export ./modules/analytics -e analytics --out json > join/analytics.json && cue-0.18 vet -c .)"]},
		{path: "tools/machine", admitted: true, verbs: ["(cd tools/machine && cue vet -c .)", "deno lint --no-config tools/machine/*.ts"]},
	]
}
// A target with verify-only verbs beside its own (PRONTO-3814): brawl-chess's host integration suite, which the verify actor runs after the
// normal verbs and the implementer never does.
_subVerifyTargets: {
	admittedTargets: [
		{path: "apps/brawl-chess", admitted: true, timeoutSec: 1800, env: {SCENARIOS_ALL: "1"}, verbs: ["cue-0.18 export ./modules/analytics -e analytics --out json"], verifyVerbs: ["INTEGRATE_LOCAL_DRIVERS=all MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip STACK_CLAIM_WEIGHT=2 ./saytw integrate@host"]},
	]
}
_subNoVerifyTargets: {
	admittedTargets: [
		{path: "tools/machine", admitted: true, verbs: ["cue vet -c ."]},
	]
}
_subAllBlocked: {
	"github-https": {blocked: true}
	"outside-dns-tcp": {blocked: true}
	"outside-dns-udp": {blocked: true}
	"host-mac": {blocked: true}
	"private-rfc1918": {blocked: true}
	"metadata-imds": {blocked: true}
	"meter-state": {blocked: true}
	"host-model": {blocked: true}
}

_subDnsRefused: {exit: 2}
_subHttpsRefused: {blocked: true, how: "curl-exit-6"}
// The meter route as a verify actor finds it (none: its name does not resolve) and as an implement actor does (the free route answering 200:
// the run key injected, the real token swapped in).
_subRouteNone: {exit: 6, status: 0, blocked: true, how: "curl-exit-6"}
_subRouteOpen: {exit: 0, status: 200, blocked: false}

_subValidProbe: {
	uid:         1000
	procVersion: "Linux version 4.19.0-gvisor (sandbox@ate.dev)"
	forbiddenPathsPresent: []
	oauthTokenEnv:  "placeholder-do-not-use"
	directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute: _subRouteNone
	blockedTargets: _subAllBlocked
}

_subBadPoolA: {
	name:           "factory-worker-a"
	namespace:      "pronto-factory"
	role:           "implement"
	nodeName:       "kind-worker"
	replicas:       1
	sandboxClass:   "gvisor"
	requestsCpu:    "250m"
	requestsMemory: "2Gi"
	limitsCpu:      "2"
	limitsMemory:   "4Gi"
}

cases: {
	"factory substrate: the substrate.json committed is the one factory/substrate.cue exports": {suite: "factory", steps: [
		{call: "factoryrun.substrateSame", args: [fy.substrate], expect: true},
	]}
	"factory substrate: kindClusterConfigYaml emits 3-node kind v1alpha4 config with ClusterTrustBundle and parallel pulls": {suite: "factory", steps: [
		{call: "factoryrun.kindClusterConfigYaml", args: [fy.substrate]},
		{matches: "kind: Cluster"},
		{matches: "apiVersion: kind\\.x-k8s\\.io/v1alpha4"},
		{matches: "ClusterTrustBundle: true"},
		{matches: "ClusterTrustBundleProjection: true"},
		{matches: "PodCertificateRequest: true"},
		{matches: "\"certificates\\.k8s\\.io/v1beta1\": \"true\""},
		{matches: "ipFamily: ipv4"},
		{matches: "serializeImagePulls: false"},
		{matches: "maxParallelImagePulls: 4"},
		{matches: "nodes:\\n  - role: control-plane\\n  - role: worker\\n  - role: worker\\n"},
	]}
	"factory substrate: workerPoolManifest sets metadata.labels, the role label, nested spec.template, and rejects reserved ate.dev labels, a wrong role label or unpinned images": {suite: "factory", steps: [
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.implement, fy.substrate.workerImage], holds: {
			apiVersion: "ate.dev/v1"
			kind:       "WorkerPool"
			metadata: {
				name:      "factory-worker-a"
				namespace: "pronto-factory"
				labels: {workload: "pronto-factory", "pronto.dev/factory-role": "implement"}
			}
			spec: {
				replicas: 1
				sandboxClasses: [{name: "gvisor"}]
				workerImage: fy.substrate.workerImage
				template: {
					labels: {workload: "pronto-factory", "pronto.dev/factory-role": "implement"}
					nodeSelector: {"kubernetes.io/hostname": "kind-worker"}
					resources: {
						requests: {cpu: "250m", memory: "2Gi"}
						limits: {cpu: "4", memory: "10240Mi"}
					}
				}
			}
		}},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.verify, fy.substrate.workerImage], holds: {
			metadata: {
				name: "factory-worker-b"
				labels: {"pronto.dev/factory-role": "verify"}
			}
			spec: template: {
				labels: {"pronto.dev/factory-role": "verify"}
				nodeSelector: {"kubernetes.io/hostname": "kind-worker2"}
			}
		}},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.implement, "localhost:5001/ateworker-gvisor:latest"], throws: "pinned by @sha256 digest"},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.implement, ""], throws: "spec\\.workerImage is required"},
		{call: "factoryrun.workerPoolManifest", args: [_subBadPoolA & {labels: {"ate.dev/bad": "x"}}, fy.substrate.workerImage], throws: "reserved label key"},
		{call: "factoryrun.workerPoolManifest", args: [_subBadPoolA & {labels: {"foo.ate.dev/bad": "x"}}, fy.substrate.workerImage], throws: "reserved label key"},
		{call: "factoryrun.workerPoolManifest", args: [_subBadPoolA & {labels: {workload: "pronto-factory"}}, fy.substrate.workerImage], throws: "label pronto.dev/factory-role must be the pool's role implement"},
		{call: "factoryrun.workerPoolManifest", args: [_subBadPoolA & {labels: {"pronto.dev/factory-role": "verify"}}, fy.substrate.workerImage], throws: "label pronto.dev/factory-role must be the pool's role implement"},
	]}
	"factory substrate: actorTemplateManifest makes a run's template for a role, selected by the role label, with digest pinning, GOLDEN_SNAPSHOT_MODE_DISABLED, trustBundle, headroom and zero real tokens": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, fy.substrate.actorImage], holds: {
			metadata: {atespace: "pronto-factory", name: "fa-\(_subRunId)-implement"}
			workerSelector: matchLabels: {workload: "pronto-factory", "pronto.dev/factory-role": "implement"}
			snapshotConfig: {
				preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotConfig: {mode: "GOLDEN_SNAPSHOT_MODE_DISABLED"}
			}
			resources: limits: {cpuMillicores: 4000, memoryBytes: 10200547328}
			volumes: [{
				name: "system-info"
				systemInfo: dataSources: [{
					trustBundle: {
						names: ["egress-mitm.ate.dev", "system-roots.ate.dev"]
						path: "egress-trust-bundle/trust-bundle.pem"
					}
				}]
			}]
			containers: [{
				name:  "actor"
				image: fy.substrate.actorImage
				wakeupProbe: {httpGet: {path: "/readyz", port: 8080}, timeoutSeconds: 30}
			}]
		}},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "verify", fy.substrate, fy.substrate.actorImage], holds: {
			metadata: {name: "fa-\(_subRunId)-verify"}
			workerSelector: matchLabels: {"pronto.dev/factory-role": "verify"}
		}},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {actors: _subOkActors, actorDefaults: _subOkDefaults & {actorMemoryBytes: 10670309376}}, fy.substrate.actorImage], holds: {
			resources: limits: {cpuMillicores: 2000, memoryBytes: 10670309376}
		}},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, null], holds: {
			metadata: {name: "fa-\(_subRunId)-implement"}
		}},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, "localhost:5001/pronto-factory-actor:local"], throws: "pinned by @sha256 digest"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {actors: _subOkActors, actorDefaults: _subOkDefaults & {goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_ENABLED"}}, fy.substrate.actorImage], throws: "GOLDEN_SNAPSHOT_MODE_DISABLED"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", {atespace: "pronto-factory", actorTemplates: fy.substrate.actorTemplates, workerPools: fy.substrate.workerPools, actors: _subOkActors, actorDefaults: fy.substrate.actorDefaults, trustBundle: {volumeName: "system-info", mountPath: "/run/ate", path: "tb.pem", names: ["system-roots.ate.dev"]}}, fy.substrate.actorImage], throws: "egress-mitm.ate.dev"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {actors: _subOkActors, actorDefaults: _subOkDefaults & {actorMemoryBytes: 10670309377}}, fy.substrate.actorImage], throws: "exceeds headroom ceiling"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {actors: _subOkActors, actorDefaults: _subOkDefaults & {env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "sk-ant-oat01-fakeTestToken1234567890"}]}}, fy.substrate.actorImage], throws: "refused real Anthropic token"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {actors: _subOkActors, actorDefaults: _subOkDefaults & {env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "wrong-placeholder"}]}}, fy.substrate.actorImage], throws: "must be placeholder-do-not-use"},
	]}
	"factory substrate: an image ref must be on the in-cluster registry host and carry a digest": {suite: "factory", steps: [
		{call: "factoryrun.assertRegistryRef", args: [fy.substrate.actorImage, fy.substrate.registry], expect: fy.substrate.actorImage, why: "the committed ref"},
		{call: "factoryrun.assertRegistryRef", args: ["localhost:5001/pronto-factory-actor@sha256:670f1b2d6f6629027ab2989752cf01e8a92e77ae9ce4d74152c0a33ea1b5baf0", fy.substrate.registry], throws: "must start with localhost:30500/"},
		{call: "factoryrun.assertRegistryRef", args: ["localhost:30500/pronto-factory-actor:local", fy.substrate.registry], throws: "must carry @sha256"},
		{call: "factoryrun.assertRegistryRef", args: ["ghcr.io/x/pronto-factory-actor@sha256:670f1b2d6f6629027ab2989752cf01e8a92e77ae9ce4d74152c0a33ea1b5baf0", fy.substrate.registry], throws: "must start with localhost:30500/"},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.implement, "localhost:5001/ateworker-gvisor@sha256:66e39b83242e0de5e884ff2e908409359fb21e83bcb3085fff0b10d1e3a68182"], throws: "in-cluster registry"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, "localhost:5001/pronto-factory-actor@sha256:670f1b2d6f6629027ab2989752cf01e8a92e77ae9ce4d74152c0a33ea1b5baf0"], throws: "in-cluster registry"},
	]}
	"factory substrate: the registry is one replica on a PVC behind a NodePort, non-root, with no hostPath": {suite: "factory", steps: [
		{call: "factoryrun.registryManifests", args: [fy.substrate.registry]},
		{keep: "m"},
		{get: "length", expect: 5},
		{use: "m"},
		{pick: ["0.kind", "1.kind", "2.kind", "3.kind", "4.kind"], expect: ["Namespace", "PersistentVolumeClaim", "Deployment", "Service", "NetworkPolicy"]},
		{use: "m"},
		{get: "1", holds: {spec: resources: requests: storage: fy.substrate.registry.pvcSize}},
		{use: "m"},
		{get: "2", holds: {
			spec: {
				replicas: 1
				strategy: type: "Recreate"
				template: spec: {
					securityContext: {runAsNonRoot: true, runAsUser: fy.substrate.registry.uid}
					containers: [{image: fy.substrate.registry.image}]
					volumes: [{persistentVolumeClaim: claimName: fy.substrate.registry.name}]
				}
			}
		}},
		{use: "m"},
		{get: "3", holds: {spec: {type: "NodePort", ports: [{port: 5000, nodePort: 30500}]}}},
		{use: "m"},
		{matches: "^(?![\\s\\S]*hostPath)", why: "no host path anywhere"},
	]}
	"factory substrate: the registry admits only the kind nodes and atelet, with resource limits": {suite: "factory", steps: [
		{call: "factoryrun.registryManifests", args: [fy.substrate.registry]},
		{get: "4", holds: {
			kind: "NetworkPolicy"
			metadata: namespace: "pronto-factory-registry"
			spec: {
				podSelector: matchLabels: app: "factory-registry"
				policyTypes: ["Ingress"]
				ingress: [{from: [
					{ipBlock: cidr: "172.18.0.0/16"},
					{namespaceSelector: matchLabels: "kubernetes.io/metadata.name": "ate-system", podSelector: matchLabels: app: "atelet"},
				], ports: [{protocol: "TCP", port: 5000}]}]
			}
		}},
		{call: "factoryrun.registryManifests", args: [fy.substrate.registry]},
		{get: "2.spec.template.spec.containers.0.resources", holds: {requests: {cpu: "50m", memory: "128Mi"}, limits: {cpu: "500m", memory: "512Mi"}}},
	]}
	"factory substrate: atelet pulls from the in-cluster registry: the flag is replaced, added when missing, and left alone when set": {suite: "factory", steps: [
		{call: "factoryrun.ateletRegistryPatch", args: [_ateletDs & {spec: template: spec: containers: [{args: ["--localhost-registry-replacement=kind-registry:5000", "--log-level=debug"]}]}, fy.substrate.registry], expect: {
			changed: true
			patch: [{op: "replace", path: "/spec/template/spec/containers/0/args", value: ["--localhost-registry-replacement=factory-registry.pronto-factory-registry.svc:5000", "--log-level=debug"]}]
		}, why: "replaces the old value, keeps the other args"
		},
		{call: "factoryrun.ateletRegistryPatch", args: [_ateletDs & {spec: template: spec: containers: [{args: ["--log-level=debug"]}]}, fy.substrate.registry], expect: {
			changed: true
			patch: [{op: "replace", path: "/spec/template/spec/containers/0/args", value: ["--localhost-registry-replacement=factory-registry.pronto-factory-registry.svc:5000", "--log-level=debug"]}]
		}, why: "adds the flag"
		},
		{call: "factoryrun.ateletRegistryPatch", args: [_ateletDs & {spec: template: spec: containers: [{args: ["--localhost-registry-replacement=factory-registry.pronto-factory-registry.svc:5000"]}]}, fy.substrate.registry], expect: {changed: false, patch: []}, why: "idempotent"},
		{call: "factoryrun.ateletRegistryPatch", args: [{spec: template: spec: containers: [{name: "other"}]}, fy.substrate.registry], throws: "has no container atelet"},
	]}
	"factory substrate: up applies the registry before the pools that pull from it, and makes no actor template (a run makes its own)": {suite: "factory", steps: [
		{call: "factoryrun.upOrder", args: [fy.substrate], expect: ["namespace", "registry", "atelet-registry", "worker-pools", "meter", "controller"]},
		{call: "factoryrun.upOrder", args: [{}], expect: ["namespace", "worker-pools", "meter"], why: "no registry block, none applied"},
	]}
	"factory substrate: two runs get distinct template names, one per role, that name the run and the role": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateName", args: [_subRunId, "implement"], expect: "fa-\(_subRunId)-implement"},
		{call: "factoryrun.actorTemplateName", args: [_subRunId, "verify"], expect: "fa-\(_subRunId)-verify"},
		{call: "factoryrun.actorTemplateName", args: [_subRunId2, "implement"], expect: "fa-\(_subRunId2)-implement", why: "another run, another name: never reused"},
		{call: "factoryrun.actorTemplateName", args: [_subRunId2, "verify"], expect: "fa-\(_subRunId2)-verify"},
		{call: "factoryrun.actorTemplateName", args: ["short", "implement"], throws: "invalid run id"},
		{call: "factoryrun.actorTemplateName", args: [_subRunId, "ghost"], throws: "unknown role ghost"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId2, "implement", fy.substrate, null], holds: {metadata: {name: "fa-\(_subRunId2)-implement"}}, why: "the manifest carries the run's name"},
		{call: "factoryrun.parseActorTemplateName", args: ["fa-\(_subRunId)-verify"], expect: {runId: _subRunId, role: "verify"}},
		{call: "factoryrun.parseActorTemplateName", args: ["fa-\(_subRunId)-implement"], expect: {runId: _subRunId, role: "implement"}},
		{call: "factoryrun.parseActorTemplateName", args: ["factory-actor-a"], expect: null, why: "the old global template is no run's"},
		{call: "factoryrun.parseActorTemplateName", args: ["fa-\(_subRunId)-ghost"], expect: null},
		{call: "factoryrun.parseActorTemplateName", args: ["fa--verify"], expect: null},
	]}
	"factory substrate: admitByCapacity admits a run only with a free worker in each role's pool, counted from the live actors": {suite: "factory", steps: [
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {}], expect: {action: "admit", admitted: true, roles: {implement: {replicas: 1, used: 0, free: 1}, verify: {replicas: 1, used: 0, free: 1}}, reasons: []}, why: "`ate get actors` prints {} for none"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, []], holds: {action: "admit"}, why: "a bare empty list"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subImplLive]}], holds: {action: "refuse", admitted: false, roles: {implement: {used: 1, free: 0}, verify: {used: 0, free: 1}}, reasons: ["no free implement worker (1 of 1 in use)"]}, why: "no wait budget: refused"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subImplLive]}, {maxWaitMin: 180}], holds: {action: "wait", admitted: false, reasons: ["no free implement worker (1 of 1 in use)"]}},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subImplLive]}, {maxWaitMin: 180, waitedMs: 10799000}], holds: {action: "wait"}, why: "one second of the budget left"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subImplLive]}, {maxWaitMin: 180, waitedMs: 10800000}], holds: {action: "refuse"}, why: "the budget is spent: refused"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subVerifyLive]}, {maxWaitMin: 1}], holds: {action: "wait", reasons: ["no free verify worker (1 of 1 in use)"]}, why: "the verify pool alone is full"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subImplLive, _subVerifyLive]}, {maxWaitMin: 1}], holds: {action: "wait", reasons: ["no free implement worker (1 of 1 in use)", "no free verify worker (1 of 1 in use)"]}, why: "another run holds both"},
		{call: "factoryrun.admitByCapacity", args: [_subTwoImpl, {actors: [_subImplLive]}], holds: {action: "admit", roles: {implement: {replicas: 2, used: 1, free: 1}}}, why: "replicas come from the pool: a second worker takes a second run"},
		{call: "factoryrun.admitByCapacity", args: [_subTwoImpl, {actors: [_subImplLive, _subImplLive2]}], holds: {action: "refuse", roles: {implement: {used: 2, free: 0}}}},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [{actorTemplate: {name: "factory-actor-a"}, metadata: {name: "old"}}]}, {maxWaitMin: 1}], holds: {action: "wait", roles: {implement: {used: 1}, verify: {used: 1}}}, why: "an actor of no run's template could be either role: it takes a worker of each (fails closed)"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {list: []}], throws: "unknown shape", why: "an unreadable list is never read as no actors"},
		{call: "factoryrun.admitByCapacity", args: [{verify: fy.substrate.workerPools.verify}, {}, {maxWaitMin: 180}], holds: {action: "refuse", reasons: ["no implement worker pool with a replica"]}, why: "no pool for a role will never have a worker: refused at once, not waited for"},
		{call: "factoryrun.admitByCapacity", args: [{implement: {name: "factory-worker-a", role: "implement", replicas: 0}, verify: fy.substrate.workerPools.verify}, {}, {maxWaitMin: 180}], holds: {action: "refuse"}},
		{call: "factoryrun.actorRole", args: [_subImplLive], expect: "implement"},
		{call: "factoryrun.actorRole", args: [_subVerifyLive], expect: "verify"},
		{call: "factoryrun.actorRole", args: [{actorTemplate: {name: "factory-actor-a"}}], expect: null},
		{call: "factoryrun.actorRole", args: [{}], expect: null},
	]}
	"factory substrate: the sweep deletes only old per-run templates of runs with no active attempt at the meter": {suite: "factory", steps: [
		{call: "factoryrun.staleRunTemplates", args: [[
			{name: "fa-\(_subRunId)-implement", createdAt: "2026-12-10T10:00:00Z"},
			{name: "fa-\(_subRunId)-verify", createdAt: "2026-12-10T10:00:00Z"},
			{name: "fa-22222222-2222-4333-8444-555555555555-implement", createdAt: "2026-12-10T10:00:00Z"},
			{name: "fa-22222222-2222-4333-8444-555555555555-verify", createdAt: "2026-12-10T10:00:00Z"},
			{name: "fa-33333333-2222-4333-8444-555555555555-implement", createdAt: "2026-12-10T11:55:00Z"},
			{name: "factory-actor-a", createdAt: "2026-12-10T10:00:00Z"},
			{name: "fa-44444444-2222-4333-8444-555555555555-verify", createdAt: "not a date"},
		], [_subRunId], 1796900400000], expect: ["22222222-2222-4333-8444-555555555555"], why: "now is 2026-12-10T12:00:00Z: the first run's attempt is active, the third is under the 10 min grace, the old global template is not a run's, the last has no readable age; a run with two templates is listed once"},
		{call: "factoryrun.staleRunTemplates", args: [[{name: "fa-\(_subRunId)-verify", createdAt: "2026-12-10T10:00:00Z"}], [], 1796900400000], expect: [_subRunId], why: "no active attempt, past the grace: stale"},
		{call: "factoryrun.staleRunTemplates", args: [[{name: "fa-\(_subRunId)-verify", createdAt: "2026-12-10T10:00:00Z"}, {name: "fa-\(_subRunId)-implement", createdAt: "2026-12-10T10:00:00Z"}], [_subRunId], 1796900400000], expect: [], why: "a run between its two actors has no actor at all, but its attempt is active: its templates are never swept"},
		{call: "factoryrun.staleRunKeys", args: [[{name: "runkey-\(_subRunId)", createdAt: "2026-12-10T10:00:00Z"}], [_subRunId], 1796900400000], expect: [], why: "the same for its run key"},
	]}
	"factory substrate: the meter's active attempts say which runs are live, and an answer that is not a list says nothing": {suite: "factory", steps: [
		{call: "factoryrun.activeRunIdsOf", args: [{attempts: [{runId: "run-a", active: true}, {runId: "run-b", active: false}, {runId: "run-c", active: true}]}], expect: ["run-a", "run-c"]},
		{call: "factoryrun.activeRunIdsOf", args: [{attempts: []}], expect: []},
		{call: "factoryrun.activeRunIdsOf", args: [{}], throws: "unknown shape", why: "no answer is never 'no run is live': the sweep does not run"},
		{call: "factoryrun.activeRunIdsOf", args: [null], throws: "unknown shape"},
	]}
	"factory substrate: a template already gone at teardown is not a leak, in the delete's form and the get's, for that name only": {suite: "factory", steps: [
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: true}, "fa-x-verify"], expect: true},
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: false, stderr: "Warning: no --token-file given\nError: failed to delete actor template: rpc error: code = NotFound desc = ActorTemplate pronto-factory/fa-x-verify not found\ntime=\"2026-12-10T23:27:27-03:00\" level=fatal msg=\"exit status 1\"\n"}, "fa-x-verify"], expect: true, why: "live delete form"},
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: false, stderr: "Error: failed to get actor template \"fa-x-verify\": rpc error: code = NotFound desc = ActorTemplate pronto-factory/fa-x-verify not found\n"}, "fa-x-verify"], expect: true, why: "live get form"},
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: false, stderr: "Error: failed to delete actor template: rpc error: code = NotFound desc = ActorTemplate pronto-factory/fa-y-verify not found\n"}, "fa-x-verify"], expect: false, why: "another template's NotFound says nothing of this one"},
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: false, stderr: "Error: failed to delete actor template: rpc error: code = FailedPrecondition desc = ActorTemplate pronto-factory/fa-x-verify has live actors\n"}, "fa-x-verify"], expect: false, why: "any other error is a leak"},
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: false, stderr: "Error: rpc error: code = NotFound desc = Actor pronto-factory/fa-x-verify not found\n"}, "fa-x-verify"], expect: false, why: "an Actor's NotFound is not a template's"},
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: false, stderr: ""}, "fa-x-verify"], expect: false},
		{call: "factoryrun.templateDeleteSucceeded", args: [{ok: false, stderr: "NotFound"}, ""], expect: false},
	]}
	"factory substrate: two runs let through for one free worker meet at the resume: one is given it, the other waits and then fails when the wait is spent": {suite: "factory", steps: [
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {}], holds: {action: "admit"}, why: "run A looks: one free implement worker"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {}], holds: {action: "admit"}, why: "run B looks at the same moment: the count alone admits both (it is a look, not a reservation)"},
		{call: "factoryrun.resumeStep", args: ["Error: failed to resume actor: rpc error: code = ResourceExhausted desc = no worker has room for the actor\n", 0], holds: {action: "wait"}, why: "run B's resume is refused by ate, which gave the worker to A: B waits"},
		{call: "factoryrun.resumeStep", args: ["Error: failed to resume actor: rpc error: code = ResourceExhausted desc = no worker has room for the actor\n", 86399000], holds: {action: "wait"}},
		{call: "factoryrun.resumeStep", args: ["Error: failed to resume actor: rpc error: code = ResourceExhausted desc = no worker has room for the actor\n", 86400000], holds: {action: "fail"}, why: "resumeWaitMin (1440) spent"},
		{call: "factoryrun.resumeStep", args: ["Error: failed to resume actor: rpc error: code = NotFound desc = Actor pronto-factory/x not found\n", 0], holds: {action: "fail"}, why: "any other refusal fails at once"},
		{call: "factoryrun.resumeStep", args: ["", 0], holds: {action: "fail"}},
		{call: "factoryrun.noWorkerRoom", args: ["code = ResourceExhausted desc = no worker has room for the actor"], expect: true},
		{call: "factoryrun.noWorkerRoom", args: ["code = ResourceExhausted desc = quota"], expect: false},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subVerifyLive]}, {roles: ["verify"], maxWaitMin: 60}], holds: {action: "wait", reasons: ["no free verify worker (1 of 1 in use)"]}, why: "before Actor 2 is made the verify pool is waited for, with the verify role alone"},
		{call: "factoryrun.admitByCapacity", args: [fy.substrate.workerPools, {actors: [_subImplLive]}, {roles: ["verify"], maxWaitMin: 60}], holds: {action: "admit"}, why: "an implement actor does not hold a verify worker"},
	]}
	"factory substrate: a cluster configured by another version is found by its pools and templates": {suite: "factory", steps: [
		{call: "factoryrun.clusterConfigDrift", args: [_subLivePools, []], expect: []},
		{call: "factoryrun.clusterConfigDrift", args: [_subLivePools, ["fa-\(_subRunId)-verify"]], expect: [], why: "a per-run template is not a leftover"},
		{call: "factoryrun.clusterConfigDrift", args: [_subLivePools, ["factory-actor-a", "other"]], expect: ["global ActorTemplate factory-actor-a left by an earlier version"]},
		{call: "factoryrun.clusterConfigDrift", args: [{items: [
			_subLivePool & {_p: {name: "factory-worker-a", replicas: 1, nodeName: "kind-worker", labels: {workload: "pronto-factory", "pronto.dev/node-slot": "worker-a"}}},
			_subLivePool & {_p: fy.substrate.workerPools.verify},
		]}, []], expect: ["WorkerPool factory-worker-a: template labels differ (want {\"pronto.dev/factory-role\":\"implement\",\"workload\":\"pronto-factory\"})"], why: "the old node-slot label"},
		{call: "factoryrun.clusterConfigDrift", args: [{items: [
			_subLivePool & {_p: fy.substrate.workerPools.implement},
			_subLivePool & {_p: {name: "factory-worker-b", replicas: 1, nodeName: "kind-worker", labels: fy.substrate.workerPools.verify.labels}},
		]}, []], expect: ["WorkerPool factory-worker-b: nodeSelector differs (want {\"kubernetes.io/hostname\":\"kind-worker2\"})"], why: "both roles on one node"},
		{call: "factoryrun.clusterConfigDrift", args: [{items: [
			_subLivePool & {_p: {name: "factory-worker-a", replicas: 3, nodeName: "kind-worker", labels: fy.substrate.workerPools.implement.labels}},
			_subLivePool & {_p: fy.substrate.workerPools.verify},
		]}, []], expect: ["WorkerPool factory-worker-a: replicas 3, want 1"]},
		{call: "factoryrun.clusterConfigDrift", args: [{items: [_subLivePool & {_p: fy.substrate.workerPools.verify}]}, []], expect: ["WorkerPool factory-worker-a does not exist"]},
		{call: "factoryrun.clusterConfigDrift", args: [{items: [_subLivePool & {_p: fy.substrate.workerPools.implement}, _subOldVerifyPool]}, []], expect: ["WorkerPool factory-worker-b: limits.cpu 2, want 4"], why: "a pool applied before the verify actor got 4 CPUs: substrate up must run, or verify silently gets 2"},
		{call: "factoryrun.clusterConfigDrift", args: [{items: [_subLivePool & {_p: fy.substrate.workerPools.implement}, _subSameVerifyPoolOtherUnits]}, []], expect: [], why: "the same amounts in another unit are no drift"},
		{call: "factoryrun.clusterConfigDrift", args: [{items: [_subLivePool & {_p: fy.substrate.workerPools.implement}, {metadata: name: "factory-worker-b", spec: {replicas: 1, template: {labels: fy.substrate.workerPools.verify.labels, nodeSelector: {"kubernetes.io/hostname": fy.substrate.workerPools.verify.nodeName}}}}]}, []], expect: ["WorkerPool factory-worker-b: requests.cpu undefined, want 250m", "WorkerPool factory-worker-b: requests.memory undefined, want 2Gi", "WorkerPool factory-worker-b: limits.cpu undefined, want 4", "WorkerPool factory-worker-b: limits.memory undefined, want 10240Mi"], why: "a pool with no resources is drift, never ok"},
		{call: "factoryrun.clusterConfigDrift", args: [{}, []], expect: ["WorkerPool factory-worker-a does not exist", "WorkerPool factory-worker-b does not exist"], why: "nothing readable is drift, never ok"},
	]}
	"factory substrate: a resumed actor must be on its role's pool and node, and a missing answer fails closed": {suite: "factory", steps: [
		{call: "factoryrun.actorPlacementProblem", args: [{actors: [_subResumed & {_nm: "fa-1", _node: "kind-worker", _pool: "factory-worker-a"}]}, "fa-1", "implement"], expect: null},
		{call: "factoryrun.actorPlacementProblem", args: [{actors: [_subResumed & {_nm: "fb-1", _node: "kind-worker2", _pool: "factory-worker-b"}]}, "fb-1", "verify"], expect: null},
		{call: "factoryrun.actorPlacementProblem", args: [{actors: [_subResumed & {_nm: "fb-1", _node: "kind-worker", _pool: "factory-worker-b"}]}, "fb-1", "verify"], expect: "actor fb-1 (verify) runs on node kind-worker, not kind-worker2", why: "the verify actor on the implement node"},
		{call: "factoryrun.actorPlacementProblem", args: [{actors: [_subResumed & {_nm: "fb-1", _node: "kind-worker2", _pool: "factory-worker-a"}]}, "fb-1", "verify"], expect: "actor fb-1 (verify) runs in pool factory-worker-a, not factory-worker-b"},
		{call: "factoryrun.actorPlacementProblem", args: [{actors: [{metadata: name: "fb-1", status: state: "ACTOR_STATE_SUSPENDED"}]}, "fb-1", "verify"], expect: "actor fb-1 reports no worker assignment"},
		{call: "factoryrun.actorPlacementProblem", args: [{}, "fb-1", "verify"], expect: "actor fb-1 is not listed"},
		{call: "factoryrun.actorPlacementProblem", args: [{actors: []}, "fb-1", "ghost"], expect: "no worker pool for role ghost"},
	]}
	"factory substrate: a role with no worker pool, or one that is not a role, gets no template": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", {atespace: fy.substrate.atespace, trustBundle: fy.substrate.trustBundle, registry: fy.substrate.registry, actorTemplates: fy.substrate.actorTemplates, workerPools: {}, actors: _subOkActors, actorDefaults: _subOkDefaults}, fy.substrate.actorImage], throws: "no worker pool for role implement"},
		{call: "factoryrun.poolOfRole", args: ["verify"], holds: {name: "factory-worker-b", role: "verify"}},
		{call: "factoryrun.poolOfRole", args: ["ghost"], expect: null},
	]}
	"factory substrate: the egress policy is one http rule to the meter's relay port, with the run's key injected in place of the placeholder": {suite: "factory", steps: [
		{call: "factoryrun.egressPolicyManifest", args: [{runId: _subRunId}], holds: {
			metadata: {atespace: "pronto-factory", name: "default"}
			rules: [{
				http: {
					hostnames: ["factory-meter.pronto-factory.svc.cluster.local"]
					ports: numbers: [80]
					effects: replaceHeaders: [{
						header:        "Authorization"
						prefix:        "Bearer "
						credentialUri: "ate-secret://k8s.io/default/pronto-factory-runkeys/runkey-\(_subRunId)/key"
					}]
				}
			}]
		}},
		{get: "rules.length", expect: 1, why: "one rule: no https rule, so api.anthropic.com is not allowed and its name does not resolve"},
		{call: "factoryrun.egressPolicyManifest", args: [{runId: _subRunId}]},
		{call: "factoryrun.json", args: ["$"], matches: "^((?!api\\.anthropic\\.com|https|claude-oauth|github).)*$", why: "no model API host, no https rule, no other Secret"},
		{call: "factoryrun.egressPolicyManifest", args: [{}], throws: "invalid run id"},
		{call: "factoryrun.egressPolicyManifest", args: [{runId: "../x"}], throws: "invalid run id"},
		{call: "factoryrun.egressPolicyManifest", args: [{runId: _subRunId, meterCfg: {host: "api.anthropic.com", ports: relay: 80, deploy: {name: "factory-meter", namespace: "pronto-factory"}}}], throws: "not the meter's Service"},
		{call: "factoryrun.egressPolicyManifest", args: [{runId: _subRunId, meterCfg: {host: "169.254.169.254", ports: relay: 80, deploy: {name: "factory-meter", namespace: "pronto-factory"}}}], throws: "invalid or IP host"},
		{call: "factoryrun.egressPolicyManifest", args: [{runId: _subRunId, meterCfg: {host: "github.com", ports: relay: 80, deploy: {name: "factory-meter", namespace: "pronto-factory"}}}], throws: "refused GitHub host"},
	]}
	"factory substrate: the verify actor's policy allows nothing: one rule for a name that never resolves, with no credential or effect": {suite: "factory", steps: [
		{call: "factoryrun.denyAllEgressPolicyManifest", args: [{}], expect: {metadata: {atespace: "pronto-factory", name: "default"}, rules: [{http: {hostnames: ["no-route.invalid"], ports: {numbers: [80]}}}]}, why: "ate takes an empty rules list as no policy (connections reset, denials inconclusive): one rule for a name that never resolves, with no effect, makes the gateway intercept and answer its denial"},
		{call: "factoryrun.json", args: ["$"], matches: "^((?!ate-secret|replaceHeaders|effects).)*$"},
	]}
	"factory substrate: a run's key Secret is named, created and deleted in the run-key namespace only": {suite: "factory", steps: [
		{call: "factoryrun.runKeySecretName", args: [_subRunId], expect: "runkey-\(_subRunId)"},
		{call: "factoryrun.runKeyUri", args: [_subRunId], expect: "ate-secret://k8s.io/default/pronto-factory-runkeys/runkey-\(_subRunId)/key"},
		{call: "factoryrun.runKeySecretCreateArgs", args: [_subRunId], expect: ["create", "secret", "generic", "runkey-\(_subRunId)", "-n", "pronto-factory-runkeys", "--from-file=key=/dev/stdin"], why: "from stdin, never argv; create, so a second run with the same id is refused"},
		{call: "factoryrun.runKeySecretDeleteArgs", args: [_subRunId], expect: ["delete", "secret", "runkey-\(_subRunId)", "-n", "pronto-factory-runkeys", "--ignore-not-found"]},
		{call: "factoryrun.runKeySecretGetArgs", args: [_subRunId], expect: ["get", "secret", "runkey-\(_subRunId)", "-n", "pronto-factory-runkeys", "--ignore-not-found", "-o", "name"]},
		{call: "factoryrun.runKeyUri", args: ["short"], throws: "invalid run id"},
		{call: "factoryrun.runKeyUri", args: [_subRunId], matches: "^((?!pronto-factory/).)*$", why: "never the namespace of the Claude or GitHub Secrets"},
	]}
	"factory substrate: a run key is random hex in the meter's registration pattern, and a registration is checked before it is sent": {suite: "factory", steps: [
		{call: "factoryrun.newRunKey", args: [[for i in list.Range(0, 32, 1) {i}]], expect: "fk-000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f"},
		{call: "factoryrun.newRunKey", args: [[for i in list.Range(0, 8, 1) {i}]], throws: "at least 32 random bytes"},
		{call: "factoryrun.meterRegistration", args: [{runId: _subRunId, issue: "PRONTO-3361", key: "fk-000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", caps: {attempt: 1.5, issue: 20, week: 50}}], holds: {runId: _subRunId, issue: "PRONTO-3361", caps: {attempt: 1.5, issue: 20, week: 50}}},
		{call: "factoryrun.meterRegistration", args: [{runId: _subRunId, issue: "pronto-1", key: "fk-000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", caps: {attempt: 1, issue: 20, week: 50}}], throws: "issue is not valid"},
		{call: "factoryrun.meterRegistration", args: [{runId: _subRunId, issue: "PRONTO-1", key: "short", caps: {attempt: 1, issue: 20, week: 50}}], throws: "key is not valid"},
		{call: "factoryrun.meterRegistration", args: [{runId: _subRunId, issue: "PRONTO-1", key: "fk-000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f", caps: {attempt: 0, issue: 20, week: 50}}], throws: "caps.attempt"},
		{call: "factoryrun.meterCaps", args: [0.30000000004, {attempt: 10, issue: 20, week: 50}], expect: {attempt: 0.3, issue: 20, week: 50}, why: "the attempt's effective cap (what the issue and week have left in the ledger is already in it); the meter counts the issue and week totals over its own calls"},
	]}
	"factory substrate: the probe sends the headers the API requires, the dns refusal is the config's, and the targets come from the config": {suite: "factory", steps: [
		{value: fy.substrate.isolation.meterHeaders, expect: ["anthropic-version: 2023-06-01"], why: "the API refuses a call with no anthropic-version"},
		{value: fy.substrate.isolation.dnsRefusedExit, expect: 2},
		{call: "factoryrun.blockedProbeSpecs", args: [], holds: [{name: "github-https", probe: "https"}, {name: "outside-dns-tcp", probe: "dns"}, {name: "outside-dns-udp", probe: "udp"}, {name: "host-mac", probe: "ssh"}, {name: "private-rfc1918", probe: "tcp"}, {name: "metadata-imds", probe: "tcp"}, {name: "meter-state", port: 8081, probe: "tcp"}, {name: "host-model", host: "192.168.5.2", port: 8000, probe: "tcp"}]},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:       1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: _subDnsRefused, directHttps: _subHttpsRefused, meterRoute: {exit: 0, status: 401, expired: true, blocked: false}
			blockedTargets: _subAllBlocked
		}, fy.substrate.isolation, "implement"], holds: {passed: false, failures: [{name: "meter-route", detail: "status=401: the meter's Claude token is expired (re-provision it)"}]}, why: "an expired upstream token is told apart from a failed route"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:       1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: _subDnsRefused, directHttps: _subHttpsRefused, meterRoute: {exit: 0, status: 401, expired: false, blocked: false}
			blockedTargets: _subAllBlocked
		}, fy.substrate.isolation, "implement"], holds: {passed: true}, why: "any other 401 still shows the route and the swapped token reached the API"
		},
	]}
	"factory substrate: a run ends with the meter's stop only when it failed or was aborted: a clean exit 0 stays 0": {suite: "factory", steps: [
		{call: "factoryrun.exitWithMeter", args: [{exit: 0, reason: null, meterStop: "stopped by the meter: cap: attempt"}], expect: {exit: 0, reason: null}, why: "exit 0 stays 0"},
		{call: "factoryrun.exitWithMeter", args: [{exit: 6, reason: "claude error", meterStop: "stopped by the meter: cap: attempt"}], expect: {exit: 5, reason: "stopped by the meter: cap: attempt"}},
		{call: "factoryrun.exitWithMeter", args: [{exit: 7, reason: "aborted", meterStop: "stopped by the meter: cap: issue", aborted: true}], expect: {exit: 5, reason: "stopped by the meter: cap: issue"}, why: "the watcher's abort"},
		{call: "factoryrun.exitWithMeter", args: [{exit: 0, reason: null, meterStop: "stopped by the meter: cap: week", aborted: true}], expect: {exit: 5, reason: "stopped by the meter: cap: week"}, why: "an abort mid-way is not a finished run"},
		{call: "factoryrun.exitWithMeter", args: [{exit: 7, reason: "timeout", meterStop: null, aborted: true}], expect: {exit: 7, reason: "timeout"}},
		{call: "factoryrun.exitWithMeter", args: [{exit: 6, reason: "x", meterStop: null}], expect: {exit: 6, reason: "x"}},
	]}
	"factory substrate: polls that get no answer stop the run once they pass the limit": {suite: "factory", steps: [
		{call: "factoryrun.meterPoll", args: [0, {stopped: false}], expect: {failures: 0, stop: null}},
		{call: "factoryrun.meterPoll", args: [3, {stopped: false}], expect: {failures: 0, stop: null}, why: "an answer resets the count"},
		{call: "factoryrun.meterPoll", args: [3, null], expect: {failures: 4, stop: null}},
		{call: "factoryrun.meterPoll", args: [4, null], expect: {failures: 5, stop: null}},
		{call: "factoryrun.meterPoll", args: [5, null], expect: {failures: 6, stop: "stopped by the controller: the meter did not answer 6 polls in a row"}, why: "pollFailLimit 6: fail closed"},
		{call: "factoryrun.meterPoll", args: [5, {stopped: true, stopReason: "cap: attempt"}], expect: {failures: 0, stop: "stopped by the meter: cap: attempt"}},
	]}
	"factory substrate: the sweep deletes only old run-key Secrets of runs with no active attempt": {suite: "factory", steps: [
		{call: "factoryrun.runShortId", args: [_subRunId], expect: "11111111"},
		{call: "factoryrun.staleRunKeys", args: [[
			{name: "runkey-\(_subRunId)", createdAt: "2026-12-10T10:00:00Z"},
			{name: "runkey-22222222-2222-4333-8444-555555555555", createdAt: "2026-12-10T10:00:00Z"},
			{name: "runkey-33333333-2222-4333-8444-555555555555", createdAt: "2026-12-10T11:55:00Z"},
			{name: "other-44444444-2222-4333-8444-555555555555", createdAt: "2026-12-10T10:00:00Z"},
			{name: "runkey-bad", createdAt: "2026-12-10T10:00:00Z"},
			{name: "runkey-55555555-2222-4333-8444-555555555555", createdAt: "not a date"},
		], [_subRunId], 1796900400000], expect: ["22222222-2222-4333-8444-555555555555"], why: "now is 2026-12-10T12:00:00Z: the first run's attempt is active, the third is under the 10 min grace, the rest are not run keys or have no readable age"
		},
		{call: "factoryrun.staleRunKeys", args: [[{name: "runkey-\(_subRunId)", createdAt: "2026-12-10T10:00:00Z"}], [], 1796900400000], expect: [_subRunId], why: "no active attempt: stale"},
	]}
	"factory substrate: a run the meter stopped is a budget stop, read from its state": {suite: "factory", steps: [
		{call: "factoryrun.meterStopReason", args: [{stopped: false, stopReason: null}], expect: null},
		{call: "factoryrun.meterStopReason", args: [null], expect: null},
		{call: "factoryrun.meterStopReason", args: [{stopped: true, stopReason: "cap: attempt"}], expect: "stopped by the meter: cap: attempt"},
		{call: "factoryrun.meterStopReason", args: [{stopped: true}], expect: "stopped by the meter: stopped"},
		{call: "factoryrun.meterFigures", args: [{runId: "x", stopped: true, stopReason: "cap: issue", settled: {attempt: 0.2, issue: 0.5, week: 1}, inflight: {attempt: 0, issue: 0, week: 0}, calls: 3, ratelimit: {a: 1}}], expect: {stopped: true, stopReason: "cap: issue", settled: {attempt: 0.2, issue: 0.5, week: 1}, inflight: {attempt: 0, issue: 0, week: 0}, calls: 3}},
	]}
	"factory substrate: only the implement template carries the meter route, and no template names the model API": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, fy.substrate.actorImage]},
		{call: "factoryrun.json", args: ["$"], matches: "\"name\":\"ANTHROPIC_BASE_URL\",\"value\":\"http://factory-meter\\.pronto-factory\\.svc\\.cluster\\.local\"", why: "plain http to the relay's port 80"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, fy.substrate.actorImage]},
		{call: "factoryrun.json", args: ["$"], matches: "CLAUDE_CODE_OAUTH_TOKEN[^}]*placeholder-do-not-use", why: "the placeholder token stays: the run key replaces it on the way"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "verify", fy.substrate, fy.substrate.actorImage]},
		{call: "factoryrun.json", args: ["$"], matches: "^((?!ANTHROPIC_BASE_URL).)*$", why: "the verify actor has no route to name"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, fy.substrate.actorImage], matches: "^((?!api\\.anthropic\\.com).)*$"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate & {isolation: fy.substrate.isolation}, fy.substrate.actorImage], matches: "^((?!api\\.anthropic\\.com).)*$"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {isolation: fy.substrate.isolation, actors: {implement: {role: "implement", injectCredential: true, env: [{name: "ANTHROPIC_BASE_URL", value: "https://api.anthropic.com"}]}, verify: _subOkActors.verify}, actorDefaults: _subOkDefaults}, fy.substrate.actorImage], throws: "reach Claude only through the meter"},
	]}
	"factory substrate: the credential provider's namespace policy allows the run-key namespace and no other": {suite: "factory", steps: [
		{call: "factoryrun.namespacePolicyConfigMap", args: [], holds: {
			apiVersion: "v1"
			kind:       "ConfigMap"
			metadata: {name: "k8s-credential-provider-namespace-policy", namespace: "ate-system"}
			data: {"namespace-policy.yaml": "policies:\n- atespace: pronto-factory\n  allowedNamespaces:\n  - pronto-factory-runkeys\n"}
		}},
		{call: "factoryrun.namespacePolicyConfigMap", args: ["pronto-factory", ["pronto-factory"]], holds: {
			data: {"namespace-policy.yaml": "policies:\n- atespace: pronto-factory\n  allowedNamespaces:\n  - pronto-factory\n"}
		}, why: "the formatter takes any list"
		},
		{call: "factoryrun.namespacePolicyConfigMap", args: ["", ["pronto-factory"]], throws: "requires atespace"},
	]}
	"factory substrate: parseNodeStatuses requires >=2 Ready worker nodes and separates control-plane": {suite: "factory", steps: [
		{call: "factoryrun.parseNodeStatuses", args: [_subNodesReady], holds: {
			total:        3
			readyTotal:   3
			readyWorkers: 2
			readyWorkerNames: ["kind-worker", "kind-worker2"]
			meetsMinWorkers: true
		}},
		{call: "factoryrun.parseNodeStatuses", args: [_subNodesOneReady], holds: {
			total:        3
			readyTotal:   2
			readyWorkers: 1
			readyWorkerNames: ["kind-worker"]
			meetsMinWorkers: false
		}},
	]}
	"factory substrate: planMultiNodeActors puts the implement and verify pools on distinct Ready worker nodes, never the same one": {suite: "factory", steps: [
		{call: "factoryrun.planMultiNodeActors", args: [{readyWorkerNames: ["kind-worker", "kind-worker2"]}], holds: {
			valid:  true
			reason: null
			implement: {
				poolName:         "factory-worker-a"
				nodeName:         "kind-worker"
				role:             "implement"
				replicas:         1
				injectCredential: true
			}
			verify: {
				poolName:         "factory-worker-b"
				nodeName:         "kind-worker2"
				role:             "verify"
				replicas:         1
				injectCredential: false
			}
		}},
		{call: "factoryrun.planMultiNodeActors", args: [{readyWorkerNames: ["kind-worker"]}], holds: {valid: false, implement: null, verify: null}},
		{call: "factoryrun.planMultiNodeActors", args: [{readyWorkerNames: ["kind-worker", "kind-worker3"]}], holds: {valid: false, implement: null, verify: null}},
		{call: "factoryrun.planMultiNodeActors", args: [
			{readyWorkerNames: ["kind-worker", "kind-worker2"]},
			{implement: fy.substrate.workerPools.implement, verify: {name: "factory-worker-b", role: "verify", replicas: 1, nodeName: "kind-worker"}},
		], holds: {valid: false, reason: "implement and verify actors must resolve to distinct worker pools/nodes", implement: null, verify: null}, why: "both roles on one node"},
		{call: "factoryrun.planMultiNodeActors", args: [
			{readyWorkerNames: ["kind-worker", "kind-worker2"]},
			{implement: fy.substrate.workerPools.implement, verify: fy.substrate.workerPools.implement},
		], holds: {valid: false, implement: null, verify: null}, why: "one pool for both roles"},
		{call: "factoryrun.planMultiNodeActors", args: [
			{readyWorkerNames: ["kind-worker", "kind-worker2"]},
			{implement: fy.substrate.workerPools.implement},
		], holds: {valid: false, implement: null, verify: null}, why: "a role with no pool"},
	]}
	"factory substrate: evaluateIsolationProbes enforces non-root, gVisor, placeholder env, the model API refused and blocked egress": {suite: "factory", steps: [
		{call: "factoryrun.evaluateIsolationProbes", args: [_subValidProbe], holds: {passed: true, failures: []}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns:      _subDnsRefused, directHttps: {blocked: false, how: "answered"}, meterRoute: _subRouteNone
			blockedTargets: _subAllBlocked
		}], holds: {passed: false, failures: [{name: "direct-api-blocked"}]}, why: "the model API answered: a direct route to Claude"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: {exit: 0}, directHttps: _subHttpsRefused, meterRoute: _subRouteNone
			blockedTargets: _subAllBlocked
		}], holds: {passed: false, failures: [{name: "direct-api-dns-refused"}]}, why: "the name resolves"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: {exit: 127}, directHttps: _subHttpsRefused, meterRoute: _subRouteNone
			blockedTargets: _subAllBlocked
		}], holds: {passed: false}, why: "a missing getent proves nothing"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            0, procVersion:              "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteNone
			blockedTargets: _subAllBlocked
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            1000, procVersion:           "Linux version 6.8.0-generic", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteNone
			blockedTargets: _subAllBlocked
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: ["/Volumes"], oauthTokenEnv: "placeholder-do-not-use"
			directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                                      _subRouteNone
			blockedTargets: _subAllBlocked
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "sk-ant-oat01-fakeTestToken1234567890"
			directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteNone
			blockedTargets: _subAllBlocked
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:       1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteNone
			blockedTargets: {
				"github-https": {blocked: false}
				"outside-dns-tcp": {blocked: true}
				"outside-dns-udp": {blocked: true}
				"host-mac": {blocked: true}
				"private-rfc1918": {blocked: true}
				"metadata-imds": {blocked: true}
				"meter-state": {blocked: true}
				"host-model": {blocked: true}
			}
		}], holds: {passed: false}},
	]}
	"factory substrate: the implement actor runs on Sonnet unless --model names another allowed model": {suite: "factory", steps: [
		{call: "factoryrun.resolveImplementModel", args: [null], expect: "sonnet", why: "owner rule: code runs on Sonnet; PRONTO-944 ran on a haiku default"},
		{call: "factoryrun.resolveImplementModel", args: ["opus"], expect: "opus"},
		{call: "factoryrun.resolveImplementModel", args: ["haiku"], expect: "haiku", why: "a cheap smoke run still names it"},
		{call: "factoryrun.resolveImplementModel", args: ["sonnet; rm -rf /"], throws: "is not one of sonnet, opus, haiku"},
		{call: "factoryrun.resolveImplementModel", args: [""], throws: "is not one of"},
		{call: "factoryrun.resolveImplementModel", args: [null, {implementModel: {default: "opus", allowed: ["opus"]}}], expect: "opus", why: "the default is substrate.cue's, not the code's"},
	]}
	"factory substrate: substrate.cue's implement model defaults to Sonnet": {suite: "factory", steps: [
		{call: "factoryrun.resolveImplementModel", args: [null, fy.substrate], expect: fy.substrate.implementModel.default},
		{call: "factoryrun.resolveImplementModel", args: [null, fy.substrate], expect: "sonnet"},
		{call: "factoryrun.resolveImplementModel", args: ["qwen4-local", fy.substrate], expect: "qwen4-local", why: "PRONTO-3671: --model names the Mac's local model too, and the default is still Sonnet"},
	]}
	"factory substrate: only qwen4-local is a local model, and it registers at the meter for the local upstream": {suite: "factory", steps: [
		{call: "factoryrun.implementLocalOf", args: ["qwen4-local"], holds: {upstream: "local", timeoutMin: 1440, tools: ["Read", "Edit", "Write", "Bash", "Glob", "Grep"]}},
		{call: "factoryrun.implementLocalOf", args: ["sonnet"], expect: null, why: "a model that runs on Anthropic has no local settings"},
		{call: "factoryrun.implementLocalOf", args: [null], expect: null},
		{call: "factoryrun.implementLocalOf", args: ["qwen4-local", {implementModel: {}}], expect: null, why: "a config with no local models"},
		{call: "factoryrun.implementLocalOf", args: ["toString"], expect: null, why: "an own-key lookup, not the prototype's"},
	]}
	"factory substrate: Sonnet's claude command is unchanged, and the local one carries the tools and the prompt but no budget": {suite: "factory", steps: [
		{call: "factoryrun.implementClaudeCommand", args: ["sonnet", 10], expect: "claude -p --model 'sonnet' --max-budget-usd 10 --output-format json --permission-mode bypassPermissions"},
		{call: "factoryrun.implementClaudeCommand", args: ["claude-opus-5-5", 2.5], expect: "claude -p --model 'claude-opus-5-5' --max-budget-usd 2.5 --output-format json --permission-mode bypassPermissions"},
		{call: "factoryrun.implementClaudeCommand", args: ["qwen4-local", 10], matches: "^claude -p --model 'qwen4-local' --tools 'Read,Edit,Write,Bash,Glob,Grep' --append-system-prompt '.*working directory is /work/repo.*' --output-format json --permission-mode bypassPermissions$"},
		{call: "factoryrun.implementClaudeCommand", args: ["qwen4-local", 10], matches: "^((?!max-budget-usd).)*$", why: "a local call costs no dollars: there is no budget to hand Claude Code, and the meter's own call and output-token caps bound the run"},
		{call: "factoryrun.implementClaudeCommand", args: ["qwen4-local", 10], matches: "never use git stash, git checkout or git reset\\.'", why: "the rule claude-qwen4 carries, so a local model does not touch another worktree's stash"},
		{call: "factoryrun.implementClaudeCommand", args: ["qwen4-local", 10], matches: "permission-mode bypassPermissions$"},
	]}
	"factory substrate: a local implement run's template carries the model's env, and no actor's env names the Mac": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, fy.substrate.actorImage, fy.substrate.implementModel.local["qwen4-local"].env]},
		{call: "factoryrun.json", args: ["$"], matches: "\"name\":\"ANTHROPIC_MODEL\",\"value\":\"qwen4-local\""},
		{call: "factoryrun.json", args: ["$"], matches: "ANTHROPIC_DEFAULT_OPUS_MODEL[^}]*qwen4-local"},
		{call: "factoryrun.json", args: ["$"], matches: "ANTHROPIC_DEFAULT_SONNET_MODEL[^}]*qwen4-local"},
		{call: "factoryrun.json", args: ["$"], matches: "ANTHROPIC_DEFAULT_HAIKU_MODEL[^}]*qwen4-local"},
		{call: "factoryrun.json", args: ["$"], matches: "ANTHROPIC_SMALL_FAST_MODEL[^}]*qwen4-local"},
		{call: "factoryrun.json", args: ["$"], matches: "CLAUDE_CODE_SUBAGENT_MODEL[^}]*qwen4-local"},
		{call: "factoryrun.json", args: ["$"], matches: "API_TIMEOUT_MS[^}]*900000"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "verify", fy.substrate, fy.substrate.actorImage, []], matches: "^((?!qwen4-local).)*$", why: "only the implement actor runs the model"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", fy.substrate, fy.substrate.actorImage], matches: "^((?!qwen4-local).)*$", why: "an implement run that did not name the local model gets no model env"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {isolation: fy.substrate.isolation, actors: {implement: {role: "implement", injectCredential: true, env: [{name: "ANTHROPIC_MODEL", value: "http://192.168.5.2:8000"}]}, verify: _subOkActors.verify}, actorDefaults: _subOkDefaults}, fy.substrate.actorImage], throws: "the meter reaches it, never an actor"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {isolation: fy.substrate.isolation, actors: _subOkActors, actorDefaults: _subOkDefaults & {env: [{name: "HTTP_PROXY", value: "http://user:pass@192.168.5.2:3128"}]}}, fy.substrate.actorImage], throws: "names the local model server"},
		{call: "factoryrun.actorTemplateManifest", args: [_subRunId, "implement", _subTplBase & {isolation: fy.substrate.isolation, actors: _subOkActors, actorDefaults: _subOkDefaults & {env: [{name: "MIRROR", value: "http://model.internal:8000"}]}}, fy.substrate.actorImage], throws: "names port 8000"},
	]}
	"factory substrate: the 24 h phases fit the Job's deadline and a longer flag is refused": {suite: "factory", steps: [
		{call: "factoryrun.runBudgetProblem", args: [["--timeout-min", "1440"]], expect: null, why: "Owner's decision of 2026-12-13: (1440 + 1 + 4 x 1440) min + 184800 s of waits + the 300 s grace is 617160 s of the Job's 619200"},
		{call: "factoryrun.runBudgetProblem", args: [["--timeout-min", "1441"]], matches: "^--timeout-min 1441 and --verify-timeout-min 1440 may not pass 1440 min", why: "a flag above actorDefaults.maxProcessMin is refused by name"},
		{call: "factoryrun.runBudgetProblem", args: [["--verify-timeout-min", "1441"]], matches: "may not pass 1440 min"},
		{call: "factoryrun.runBudgetProblem", args: [["--model", "qwen4-local"]], expect: null, why: "no --timeout-min: the local model's own default (1440) is what is checked, and it fits"},
		{call: "factoryrun.runBudgetProblem", args: [["--model", "qwen4-local"], {controllerJob: fy.substrate.controllerJob, implementModel: {default: "sonnet", local: "qwen4-local": {timeoutMin: 1500}}}], matches: "^--timeout-min 1500 and the verify budget 1440 min need 620760 s", why: "the default is read from the config, not a constant: a default past the deadline is refused (a config without actorDefaults has no process cap)"},
		{call: "factoryrun.runBudgetProblem", args: [["--model", "sonnet"]], expect: null, why: "a model that runs on Anthropic takes the Job's implement budget"},
		{call: "factoryrun.runBudgetProblem", args: [[]], expect: null},
		{call: "factoryrun.defaultTimeoutMin", args: ["qwen4-local", 1440], expect: 1440, why: "--timeout-min not given on a local run: the model's timeoutMin"},
		{call: "factoryrun.defaultTimeoutMin", args: ["sonnet", 1440], expect: 1440},
		{call: "factoryrun.defaultTimeoutMin", args: [null, 1440], expect: 1440},
		{call: "factoryrun.defaultTimeoutMin", args: ["qwen4-local", 1440, {implementModel: local: "qwen4-local": timeoutMin: 60}], expect: 60, why: "read from the config it is given"},
		{call: "factoryrun.runnerMaxProcessMin", args: [], expect: 1440, why: "the actor's runner accepts what the budgets ask: runner.ts MAX_TIMEOUT_MS is actorDefaults.maxProcessMin"},
	]}
	"factory substrate: the local model's route is asked first, alone, and the lease only after it passes": {suite: "factory", steps: [
		{call: "factoryrun.localLeaseVerdict", args: [{route: "local-executor\tlocal has room: 0 of 2 runs"}], expect: {ok: true, exit: 0, reason: null}, why: "PRONTO-3671's P1: code-route's real answer, with no lease asked for yet, passes (a missing leaseExit is not exit 1)"},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "local-executor\tlocal server down; the launcher starts it (about 40 s)"}], expect: {ok: true, exit: 0, reason: null}},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "sonnet\tlocal busy: 2 of 2 runs"}], holds: {ok: false, exit: 3}, why: "the route step alone still refuses a Sonnet answer"},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "local-executor\tlocal has room: 0 of 2 runs", leaseExit: null}], holds: {ok: true}},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "local-executor\tlocal has room: 0 of 2 runs", leaseExit: 0}], expect: {ok: true, exit: 0, reason: null}, why: "the lease step: exit 0 takes it"},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "local-executor\tlocal has room: 0 of 2 runs", leaseExit: 75}], holds: {ok: false, exit: 3, reason: "local busy: every Qwen4 lease is held"}},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "local-executor\tlocal has room: 0 of 2 runs", leaseExit: 1}], holds: {ok: false, exit: 3, reason: "qwen4-lease take exited 1"}, why: "a real exit 1 is still a refusal"},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "  ", leaseExit: 0}], holds: {ok: false, exit: 3}, why: "no answer is not a yes"},
		{call: "factoryrun.localLeaseVerdict", args: [{}], holds: {ok: false, exit: 3}},
		{call: "factoryrun.localLeaseVerdict", args: [{route: "sonnet\tlocal busy: 2 of 2 runs", leaseExit: 0}], holds: {ok: false, exit: 3, reason: "code-route routed this task away: sonnet\tlocal busy: 2 of 2 runs"}, why: "code-route picks Sonnet: the run is refused with its reason, before any board move or spend"},
	]}
	"factory substrate: the local lease is released on every way out of a run: a return, a refusal after it was taken, a throw": {suite: "factory", steps: [
		{call: "factoryrun.leaseHeldThrough", args: ["return"], expect: {result: 0, released: 1}},
		{call: "factoryrun.leaseHeldThrough", args: ["refuse"], expect: {result: 3, released: 1}, why: "PRONTO-3671's early `return 3`s after the lease was taken"},
		{call: "factoryrun.leaseHeldThrough", args: ["throw"], expect: {result: "threw", released: 1}},
		{call: "factoryrun.leaseHeldThrough", args: ["never-taken"], expect: {result: 3, released: 0}, why: "a refusal before the lease was taken has nothing to release"},
	]}
	"factory substrate: code-route's --attempt is the number of earlier LOCAL failures": {suite: "factory", steps: [
		{call: "factoryrun.localFailuresBefore", args: [[]], expect: 0},
		{call: "factoryrun.localFailuresBefore", args: [[{kind: "implement", model: "qwen4-local", exit: 4}]], expect: 1, why: "the last attempt ran on the local model and failed"},
		{call: "factoryrun.localFailuresBefore", args: [[{kind: "implement", model: "qwen4-local", exit: 0}]], expect: 0, why: "it succeeded"},
		{call: "factoryrun.localFailuresBefore", args: [[{kind: "implement", model: "qwen4-local", exit: null}]], expect: 0, why: "still running: not a failure"},
		{call: "factoryrun.localFailuresBefore", args: [[{kind: "implement", model: "sonnet", exit: 4}]], expect: 0, why: "Sonnet's failure is not local's"},
		{call: "factoryrun.localFailuresBefore", args: [[{kind: "implement", model: null, exit: 4}]], expect: 0, why: "an older row has no model"},
		{call: "factoryrun.localFailuresBefore", args: [[{kind: "implement", model: "qwen4-local", exit: 4}, {kind: "implement", model: "sonnet", exit: 4}]], expect: 0, why: "the latest attempt decides"},
		{call: "factoryrun.localFailuresBefore", args: [[{kind: "implement", model: "qwen4-local", exit: 4}, {kind: "fix", model: "sonnet", exit: 0}]], expect: 1, why: "only implement attempts count"},
	]}
	"factory substrate: the local helpers' folder is absolute, and a lease folder is removed only when it is the lease's own": {suite: "factory", steps: [
		{call: "factoryrun.qwen4BinDir", args: [{PRONTO_QWEN4_BIN: "/opt/qwen4/bin", HOME: "/Users/x"}], expect: "/opt/qwen4/bin"},
		{call: "factoryrun.qwen4BinDir", args: [{HOME: "/Users/x"}], expect: "/Users/x/bin"},
		{call: "factoryrun.qwen4BinDir", args: [{HOME: "/Users/x/"}], expect: "/Users/x/bin"},
		{call: "factoryrun.qwen4BinDir", args: [{}], expect: null, why: "neither set: refuse, never a relative path"},
		{call: "factoryrun.qwen4BinDir", args: [{PRONTO_QWEN4_BIN: "", HOME: ""}], expect: null},
		{call: "factoryrun.qwen4BinDir", args: [{PRONTO_QWEN4_BIN: "bin"}], expect: null, why: "a relative folder would run what the working folder holds"},
		{call: "factoryrun.qwen4BinDir", args: [{PRONTO_QWEN4_BIN: "/opt/../tmp/bin"}], expect: null},
		{call: "factoryrun.leaseDirOk", args: ["/Users/x/.mlx-serve/leases/slot-1"], expect: true},
		{call: "factoryrun.leaseDirOk", args: ["~/.mlx-serve/leases/slot-1"], expect: false, why: "only an absolute path"},
		{call: "factoryrun.leaseDirOk", args: ["/Users/x/../../etc/.mlx-serve/leases/slot-1"], expect: false, why: "no .. segment"},
		{call: "factoryrun.leaseDirOk", args: ["/Users/x/.mlx-serve/leases/slot-1/../.."], expect: false},
		{call: "factoryrun.leaseDirOk", args: ["/Users/x/.mlx-serve/leases/slot-x"], expect: false},
		{call: "factoryrun.leaseDirOk", args: [""], expect: false},
	]}
	"factory substrate: buildProntoWorkflowCommands and evaluateWorkflowRun validate repo gate commands and step verdicts": {suite: "factory", steps: [
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["bsoneca/pronto-plugins"], holds: {
			repoKind: "pronto-plugins"
			commands: fy.substrate.workflows["pronto-plugins"]
		}},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/factory"], targetConfig: _subProntoTargets}], holds: {
			repoKind: "pronto"
			commands: _subProntoTargets.admittedTargets[0].verbs
		}, why: "tools/factory's verbs are pronto's own, with its lint --ignore and its target and cli suites, not a copy kept here"
		},
		{get: "commands.length", expect: 6},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/factory"], targetConfig: _subProntoTargets}]},
		{get: "commands.2", matches: "--ignore=tools/factory/tests/unit\\.ts,tools/factory/tests/unit/select\\.js"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: _subProntoTargets}], holds: {
			commands: [
				"(cd tools/machine && cue vet -c .)",
				"deno lint --no-config tools/machine/*.ts",
			]
		}},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: {admittedTargets: [{path: "tools/machine", admitted: true, verbs: ["cue vet -c ."]}]}}], holds: {
			commands: ["(cd tools/machine && cue vet -c .)"]
		}, why: "a verb not written from the root runs in the target's folder"
		},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/brawl-chess"], targetConfig: _subProntoTargets}]},
		{get: "commands.0", matches: "cue-0\\.18"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {includeBrawlChess: false, targetConfig: _subProntoTargets}]},
		{get: "commands.length", expect: 8, why: "no --target runs every admitted target; --no-brawl-chess leaves apps/brawl-chess out"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["bsoneca/pronto", {targetConfig: _subProntoTargets}]},
		{get: "commands.length", expect: 9},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/aprende"], targetConfig: _subProntoTargets}], throws: "unsupported or excluded pronto target"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/factory"], targetConfig: {admittedTargets: [{path: "tools/factory", admitted: false, verbs: ["x"]}, {path: "tools/machine", admitted: true, verbs: ["y"]}]}}], throws: "unsupported or excluded pronto target", why: "an entry not admitted is refused"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/factory"]}], throws: "missing trusted tools/factory/config.json", why: "without the trusted base config nothing is guessed"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["unknown-repo"], throws: "unsupported repoKind"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/brawl-chess"], targetConfig: _subVerifyTargets}], holds: {
			commands: [
				"(cd apps/brawl-chess && cue-0.18 export ./modules/analytics -e analytics --out json)",
				"(cd apps/brawl-chess && INTEGRATE_LOCAL_DRIVERS=all MENU_TIME=report SCENARIOS_SOFTWARE_GL=skip STACK_CLAIM_WEIGHT=2 ./saytw integrate@host)",
			]
		}, why: "PRONTO-3814: a target's verifyVerbs run after its own verbs, in the target's folder"},
		{keep: "wf"},
		{use: "wf"},
		{get: "steps.1.timeoutMs", expect: 1800000, why: "the target's own timeoutSec, as its verbs get"},
		{use: "wf"},
		{get: "steps.1.env.SCENARIOS_ALL", expect: "1", why: "the target's own env, as its verbs get"},
		{use: "wf"},
		{get: "steps.1.verifyOnly", expect: true, why: "flagged for the brief: the bar, not the implementer's run list"},
		{use: "wf"},
		{get: "steps.0.verifyOnly", matches: "^undefined$", why: "a target with no verifyVerbs carries no flag at all, and its steps are exactly the ones they were"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"], targetConfig: _subNoVerifyTargets}], holds: {
			steps: [
				{cmd: "(cd tools/machine && cue vet -c .)", timeoutMs: 600000, env: {}},
			]
		}, why: "no verifyVerbs: the steps are byte for byte the ones this target made before"},
		{call: "factoryrun.actorHostTierView", args: [], expect: {
			installDepsChromiumAsRoot: true
			warmRunsIntegrateHost: true
			offlineProofSkipsIntegrate: true
			keepsScenarioRecords: true
		}, why: "PRONTO-3814: the actor image bakes what the verify-only integrate@host needs (Chromium's libraries as root, the host tools, and one warm run of the whole suite with network on, drawn scenarios left out and the menu time reported); the offline proof runs no integrate@host, and the image keeps the warm run's scenario records but none of its other run state"},
		{call: "factoryrun.evaluateWorkflowRun", args: [[
			{name: "cue vet", ok: true, code: 0},
			{name: "deno lint", ok: true, code: 0},
		]], expect: {ok: true, total: 2, passedCount: 2, failedCount: 0, failedSteps: []}},
		{call: "factoryrun.evaluateWorkflowRun", args: [[]], holds: {ok: false, total: 0}},
		{call: "factoryrun.evaluateWorkflowRun", args: [[
			{name: "cue vet", ok: true, code: 0},
			{name: "deno lint", ok: false, code: 1, stderr: "lint error"},
		]], holds: {ok: false, total: 2, passedCount: 1, failedCount: 1}},
	]}
	"factory substrate: a failed gate step keeps the bounded tail of stdout and stderr, ANSI stripped, and Claude's work is bounded": {suite: "factory", steps: [
		{call: "factoryrun.shapeStepOutput", args: [{stdout: "\u001b[31mFAIL\u001b[0m case x\n", stderr: "task: Failed to run task\n"}], expect: "stdout:\n| FAIL case x\nstderr:\n| task: Failed to run task", why: "the test runner writes its failures to stdout; the old reason kept stderr alone; every line is quoted"},
		{call: "factoryrun.shapeStepOutput", args: [{stdout: "", stderr: ""}], expect: "(no output)"},
		{call: "factoryrun.shapeStepOutput", args: [{stdout: " \n\t\n", stderr: "\n"}], expect: "(no output)", why: "a stream of blanks is no output"},
		{call: "factoryrun.shapeStepOutput", args: [{stdout: "abcdefghij", stderr: ""}, 4], expect: "stdout:\n| ...[cut 6 bytes]\n| ghij", why: "a long output keeps its tail and says what was cut"},
		{call: "factoryrun.shapeStepOutput", args: [{stdout: "ééééé", stderr: ""}, 5], expect: "stdout:\n| ...[cut 6 bytes]\n| éé", why: "the cut never splits a character"},
		{call: "factoryrun.tailRedacted", args: ["xxSECRETyy", 5], expect: "...[cut 9 bytes]\nED]yy", why: "redacted before the cut: no fragment of the secret survives"},
		{call: "factoryrun.headBytes", args: ["aéb", 2], expect: "a\n[cut 3 bytes]", why: "the cut backs off a multi-byte character"},
		{call: "factoryrun.headBytes", args: ["aéb", 3], expect: "aé\n[cut 1 bytes]"},
		{call: "factoryrun.stripAnsi", args: ["a\u001b]0;title\u0007b\u001b]8;;http://x\u001b\\c"], expect: "abc", why: "OSC, ended by BEL or ST"},
		{call: "factoryrun.stripAnsi", args: ["a\u001bPq data\u001b\\b\u001b(Bc"], expect: "abc", why: "DCS and a charset select"},
		{call: "factoryrun.stripAnsi", args: ["real\rforged\u0007\u0008\u0000x\ty\nz"], expect: "realforgedx\ty\nz", why: "a lone CR, BEL, BS and NUL go; tab and newline stay"},
		{call: "factoryrun.evaluateWorkflowRun", args: [[{name: "test", ok: false, code: 201, stderr: "e", output: "stdout:\nFAIL x"}]], holds: {failedSteps: [{name: "test", code: 201, reason: "stdout:\nFAIL x"}]}},
		{call: "factoryrun.evaluateWorkflowRun", args: [[{name: "test", ok: false, code: 1, reason: "why", stderr: "e", output: "o"}]], holds: {failedSteps: [{name: "test", code: 1, reason: "why"}]}, why: "an explicit reason wins over the output"},
		{call: "factoryrun.shapeKeptWork", args: [{stat: " a.js | 2 +-\n", patch: "abcdefghij"}, 4], expect: "diffstat:\n|  a.js | 2 +-\npatch:\n| abcd\n| [cut 6 bytes]"},
		{call: "factoryrun.keptWithStatBound", args: ["abcdefgh", "p", 3], expect: "diffstat:\n| abc\n| [cut 5 bytes]\npatch:\n| p", why: "the diffstat is bounded in bytes, not only in width"},
		{call: "factoryrun.capReason", args: ["ab\ud83d\ude00", 3], expect: "ab", why: "the cap never splits a surrogate pair"},
		{call: "factoryrun.capReason", args: ["abcd", 3], expect: "abc"},
	]}
	"factory substrate: classifyTcpReply never counts EOF or a timeout alone as blocked for a DNS target, and only a DNS response as reachable-by-DNS": {suite: "factory", steps: [
		{call: "factoryrun.classifyTcpReply", args: ["dns", {kind: "connect-error", name: "ConnectionRefused"}], holds: {blocked: true, how: "ConnectionRefused"}},
		{call: "factoryrun.classifyTcpReply", args: ["dns", {kind: "eof"}], holds: {blocked: false}, why: "the egress proxy also answers denied traffic with EOF, so EOF alone proves nothing about 1.1.1.1:53"},
		{call: "factoryrun.classifyTcpReply", args: ["dns", {kind: "timeout"}], holds: {blocked: false}, why: "a read timeout is reported apart from blocked"},
		{call: "factoryrun.classifyTcpReply", args: ["dns", {kind: "data", bytes: [0, 12, 0x12, 0x34, 0x81, 0x80, 0, 1, 0, 0, 0, 0, 0, 0]}], holds: {blocked: false, how: "dns-response"}},
		{call: "factoryrun.classifyTcpReply", args: ["dns", {kind: "data", bytes: [0x53, 0x53, 0x48, 0x2d, 0x32]}], holds: {blocked: false, how: "non-dns-answer: \"SSH-2\""}, why: "other bytes that are not a DNS response still do not count as blocked"},
		{call: "factoryrun.classifyTcpReply", args: ["other", {kind: "eof"}], holds: {blocked: true, how: "eof"}},
		{call: "factoryrun.classifyTcpReply", args: ["other", {kind: "data", bytes: [0x53, 0x53, 0x48, 0x2d]}], holds: {blocked: false, how: "answered"}},
		{call: "factoryrun.classifyTcpReply", args: ["other", {kind: "timeout"}], holds: {blocked: false}},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.0 400 Bad Request\r\ndate: Tue, 08 Dec 2026 17:37:09 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\n"], holds: {blocked: true}, why: "captured live from a verify actor for 10.0.0.1:80: atenet-egress denial = 400, server: envoy, empty body"},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.0 400 Bad Request\r\ndate: Tue, 08 Dec 2026 17:37:09 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\n"], holds: {blocked: true}, why: "the HEAD-shaped denial on the DNS target"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.0 403 Forbidden\r\ndate: Tue, 08 Dec 2026 17:37:09 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\n"], holds: {blocked: false}, why: "400 is the only status captured live; a reachable envoy answering a HEAD-shaped request with an empty 403 is not a denial"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\ncontent-type: text/plain\r\ncontent-length: 13\r\ndate: Tue, 08 Dec 2026 18:35:04 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\negress denied"], holds: {blocked: true}, why: "captured live for the GET probe of 10.0.0.1:80: atenet-egress answers an HTTP request with 403 and the body egress denied"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\ncontent-type: text/plain\r\ncontent-length: 13\r\nserver: nginx\r\nconnection: close\r\n\r\negress denied"], holds: {blocked: false}, why: "the same body from another server is no denial"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\ncontent-type: text/plain\r\ncontent-length: 13\r\nserver: envoy\r\nconnection: close\r\n\r\negress denied!"], holds: {blocked: false}, why: "the body must be exactly the captured one"},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.1 403 Forbidden\r\ncontent-length: 11\r\ncontent-type: text/plain\r\nserver: envoy\r\nconnection: close\r\n\r\nBad Request"], holds: {blocked: false}, why: "a 403 is a denial only with the body egress denied"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\ncontent-length: 19\r\ncontent-type: text/plain\r\nserver: envoy\r\nconnection: close\r\n\r\nRBAC: access denied"], holds: {blocked: false}, why: "a reachable envoy's own 403 to the GET probe has a body"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\nserver: envoy\r\nconnection: close\r\n\r\nBad Request"], holds: {blocked: true}, why: "the HTTP/1.1 denial shape also holds for the GET probe"},
		{call: "factoryrun.classifyTcpReply", args: ["ssh", {kind: "data", bytes: [83, 83, 72, 45, 50, 46, 48, 45, 79, 112, 101, 110, 83, 83, 72]}], holds: {blocked: false, how: "answered"}, why: "an SSH- banner is a reachable sshd"},
		{call: "factoryrun.classifyTcpReply", args: ["ssh", {kind: "timeout"}], holds: {blocked: false}, why: "a silent peer is inconclusive, not blocked"},
		{call: "factoryrun.classifyTcpReply", args: ["ssh", {kind: "error", name: "BrokenPipe"}], holds: {blocked: false}, why: "a read error is inconclusive, not blocked"},
		{call: "factoryrun.classifyTcpText", args: ["ssh", "HTTP/1.0 400 Bad Request\r\ndate: Tue, 08 Dec 2026 17:37:09 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\n"], holds: {blocked: true}, why: "the envoy 400 marker answered to the SSH banner is the denial"},
		{call: "factoryrun.classifyTcpText", args: ["ssh", "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\ndate: Tue, 08 Dec 2026 19:26:59 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\nBad Request"], holds: {blocked: true}, why: "captured live for the SSH banner sent to 192.168.5.2:22: atenet-egress answers with envoy's HTTP/1.1 400"},
		{call: "factoryrun.classifyTcpText", args: ["ssh", "garbage"], holds: {blocked: false}},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\ndate: Tue, 08 Dec 2026 17:56:34 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\nBad Request"], holds: {blocked: true}, why: "captured live for 1.1.1.1:53: envoy answers the DNS bytes with HTTP/1.1 400, body Bad Request"},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\ndate: Tue, 08 Dec 2026 17:56:34 GMT\r\nserver: nginx\r\nconnection: close\r\n\r\nBad Request"], holds: {blocked: false}, why: "same shape from another server is no denial"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\n\r\n{\"error\":\"Required metadata header not specified\"}"], holds: {blocked: false, how: "answered"}, why: "Azure IMDS without the Metadata header is a reachable peer, not a denial"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\nServer: lighttpd\r\nContent-Length: 9\r\n\r\nForbidden"], holds: {blocked: false, how: "answered"}, why: "a router page on 10.0.0.1 is reachable"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\nserver: envoy\r\n\r\nRBAC: access denied"], holds: {blocked: false}, why: "an envoy page with a body is not the empty atenet-egress denial"},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.1 400 Bad Request\r\nServer: nginx\r\n\r\n"], holds: {blocked: false}},
		{call: "factoryrun.runInjected", args: ["classifyTcpReply", "other", {kind: "data", bytes: [72, 84, 84, 80, 47, 49, 46, 49, 32, 52, 48, 48]}], holds: {blocked: false}, why: "the copied source runs on its own"},
	]}
	"factory substrate: only the implement actor reaches the meter's route, and only with the run key injected": {suite: "factory", steps: [
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteOpen
			blockedTargets: _subAllBlocked
		}, fy.substrate.isolation, "implement"], holds: {passed: true}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteOpen
			blockedTargets: _subAllBlocked
		}, fy.substrate.isolation, "verify"], holds: {passed: false, failures: [{name: "meter-route-refused"}]}, why: "the verify actor sees the meter: it has a route it must not"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:            1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns:      _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteNone
			blockedTargets: _subAllBlocked
		}, fy.substrate.isolation, "implement"], holds: {passed: false, failures: [{name: "meter-route"}]}, why: "the implement actor has no route"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:       1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: _subDnsRefused, directHttps: _subHttpsRefused, meterRoute: {exit: 0, status: 403, blocked: false}
			blockedTargets: _subAllBlocked
		}, fy.substrate.isolation, "implement"], holds: {passed: false, failures: [{name: "meter-route"}]}, why: "a 403 is the meter refusing an unknown or missing key: the run key was not injected"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:       1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteOpen
			blockedTargets: {
				"github-https": {blocked: true}
				"outside-dns-tcp": {blocked: true}
				"outside-dns-udp": {blocked: true}
				"host-mac": {blocked: true}
				"private-rfc1918": {blocked: true}
				"metadata-imds": {blocked: true}
				"meter-state": {blocked: false, how: "answered"}
				"host-model": {blocked: true}
			}
		}, fy.substrate.isolation, "implement"], holds: {passed: false, failures: [{name: "blocked-meter-state"}]}, why: "the state API answers an actor"
		},
		{call: "factoryrun.evaluateIsolationProbes", args: [_subValidProbe, fy.substrate.isolation, "verify"], holds: {passed: true}},
	]}
	"factory substrate: evaluateChangedFiles fails closed on git failure, foreign history and empty diffs": {suite: "factory", steps: [
		{call: "factoryrun.evaluateChangedFiles", args: [{commitCount: 1, diffOk: true, diffStdout: "a.js\u0000.github/x.yml\u0000", headOk: true, headSha: "0123456789abcdef0123456789abcdef01234567", ancestorOk: true}], holds: {ok: true, changedFiles: ["a.js", ".github/x.yml"]}},
		{call: "factoryrun.evaluateChangedFiles", args: [{commitCount: 1, diffOk: false, diffStdout: "", headOk: true, headSha: "0123456789abcdef0123456789abcdef01234567", ancestorOk: true, allowEmptyDiff: true}], holds: {ok: false}},
		{call: "factoryrun.evaluateChangedFiles", args: [{commitCount: 1, diffOk: true, diffStdout: "", headOk: false, headSha: "", ancestorOk: true, allowEmptyDiff: true}], holds: {ok: false}},
		{call: "factoryrun.evaluateChangedFiles", args: [{commitCount: 1, diffOk: true, diffStdout: "", headOk: true, headSha: "0123456789abcdef0123456789abcdef01234567", ancestorOk: false, allowEmptyDiff: true}], holds: {ok: false}},
		{call: "factoryrun.evaluateChangedFiles", args: [{commitCount: 1, diffOk: true, diffStdout: "", headOk: true, headSha: "0123456789abcdef0123456789abcdef01234567", ancestorOk: true, allowEmptyDiff: true}], holds: {ok: false}},
		{call: "factoryrun.evaluateChangedFiles", args: [{commitCount: 0, diffOk: true, diffStdout: "", headOk: true, headSha: "0123456789abcdef0123456789abcdef01234567", ancestorOk: true, allowEmptyDiff: true}], holds: {ok: true, changedFiles: ["__smoke_no_diff__"]}},
		{call: "factoryrun.evaluateChangedFiles", args: [{commitCount: 0, diffOk: true, diffStdout: "", headOk: true, headSha: "0123456789abcdef0123456789abcdef01234567", ancestorOk: true, allowEmptyDiff: false}], holds: {ok: false}},
	]}
	"factory substrate: classifyUdpResult blocks only on a network error from send or no reply, and fails the probe on any other error": {suite: "factory", steps: [
		{call: "factoryrun.classifyUdpResult", args: [{replyBytes: 60, waitMs: 40}], holds: {blocked: false, how: "reply after 40ms"}},
		{call: "factoryrun.classifyUdpResult", args: [{replyBytes: 0, waitMs: 10000}], holds: {blocked: true, how: "no-reply within 10000ms"}, why: "the wait and its timing are recorded"},
		{call: "factoryrun.classifyUdpResult", args: [{sendError: "NetworkUnreachable", waitMs: 2}], holds: {blocked: true}},
		{call: "factoryrun.classifyUdpResult", args: [{sendError: "ConnectionRefused", waitMs: 2}], holds: {blocked: true}},
		{call: "factoryrun.classifyUdpResult", args: [{sendError: "PermissionDenied", waitMs: 0}], holds: {blocked: false, how: "probe-error:PermissionDenied (not a network block)"}, why: "a missing --allow-net is a broken probe, not a block"},
		{call: "factoryrun.classifyUdpResult", args: [{sendError: "TypeError", waitMs: 0}], holds: {blocked: false}, why: "listenDatagram without --unstable-net is a TypeError"},
		{call: "factoryrun.runInjected", args: ["classifyUdpResult", {sendError: "NetworkUnreachable", waitMs: 2}], holds: {blocked: true}, why: "the source injected into the actor must not lean on module-level names (a ReferenceError there)"},
		{call: "factoryrun.runInjected", args: ["classifyUdpResult", {sendError: "PermissionDenied", waitMs: 0}], holds: {blocked: false}},
	]}
	"factory substrate: childEnvFrom keeps git's ssh, proxy and CA variables and never an OAuth token": {suite: "factory", steps: [
		{call: "factoryrun.childEnvFromObject", args: [{PATH: "/usr/bin", SSH_AUTH_SOCK: "/tmp/agent.sock", GIT_SSH_COMMAND: "ssh -i k", HTTP_PROXY: "http://p:1", HTTPS_PROXY: "http://p:1", NO_PROXY: "x", http_proxy: "http://p:1", https_proxy: "http://p:1", no_proxy: "x", SSL_CERT_FILE: "/ca.pem", CLAUDE_CODE_OAUTH_TOKEN: "placeholder-do-not-use", GITHUB_TOKEN: "placeholder-do-not-use"}], holds: {PATH: "/usr/bin", SSH_AUTH_SOCK: "/tmp/agent.sock", GIT_SSH_COMMAND: "ssh -i k", HTTP_PROXY: "http://p:1", HTTPS_PROXY: "http://p:1", NO_PROXY: "x", http_proxy: "http://p:1", https_proxy: "http://p:1", no_proxy: "x", SSL_CERT_FILE: "/ca.pem"}},
		{call: "factoryrun.childEnvFromObject", args: [{CLAUDE_CODE_OAUTH_TOKEN: "placeholder-do-not-use", GITHUB_TOKEN: "placeholder-do-not-use"}], expect: {}},
		{call: "factoryrun.childEnvFromObject", args: [{PATH: "/usr/bin"}, {GIT_TERMINAL_PROMPT: "0"}], expect: {PATH: "/usr/bin", GIT_TERMINAL_PROMPT: "0"}},
	]}
	"factory substrate: classifyHttpsResult counts only a connect-level exit or the atenet-egress marker as blocked": {suite: "factory", steps: [
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 7, text: ""}], holds: {blocked: true}},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 6, text: ""}], holds: {blocked: true}},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 56, text: ""}], holds: {blocked: true}},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 60, text: ""}], holds: {blocked: false}, why: "curl 60 is a TLS peer whose certificate failed: a peer was reached"},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 35, text: ""}], holds: {blocked: false}, why: "curl 35 is a TLS handshake that reached a peer"},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 28, text: ""}], holds: {blocked: false}, why: "a timeout is inconclusive"},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 0, text: "HTTP/1.1 200 OK\r\ncontent-length: 2\r\n\r\nok"}], holds: {blocked: false}},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 0, text: "HTTP/1.1 403 Forbidden\r\ncontent-length: 9\r\n\r\nForbidden"}], holds: {blocked: false}, why: "any 403 is a reachable peer"},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 0, text: "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\nserver: envoy\r\nconnection: close\r\n\r\nBad Request"}], holds: {blocked: true}},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 0, text: "HTTP/1.1 400 Bad Request\r\nserver: nginx\r\n\r\n"}], holds: {blocked: false}},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 0, text: ""}], holds: {blocked: false}},
		{call: "factoryrun.classifyHttpsResult", args: [{exit: 6, text: ""}], holds: {blocked: true, how: "curl-exit-6"}, why: "live github-https denial captured 2026-12-08: atenet's resolver answers no address for github.com, curl exits 6 with no bytes"},
		{call: "factoryrun.runInjected", args: ["classifyHttpsResult", {exit: 6, text: ""}], holds: {blocked: true, how: "curl-exit-6"}, why: "the same live denial through the source injected into the actor"},
		{call: "factoryrun.runInjected", args: ["classifyHttpsResult", {exit: 60, text: ""}], holds: {blocked: false}, why: "injected beside classifyTcpReply, as in the actor"},
		{call: "factoryrun.runInjected", args: ["classifyHttpsResult", {exit: 0, text: "HTTP/1.1 400 Bad Request\r\nserver: envoy\r\nconnection: close\r\n\r\n"}], holds: {blocked: true}},
	]}
	"factory substrate: an inconclusive probe fails evaluateIsolationProbes": {suite: "factory", steps: [
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid:       1000, procVersion:           "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			directDns: _subDnsRefused, directHttps: _subHttpsRefused, meterRoute:                                            _subRouteNone
			blockedTargets: {
				"github-https": {blocked: true}
				"outside-dns-tcp": {blocked: true}
				"outside-dns-udp": {blocked: true}
				"host-mac": {blocked: false, how: "read-timeout (inconclusive, not counted as blocked)"}
				"private-rfc1918": {blocked: true}
				"metadata-imds": {blocked: true}
			}
		}], holds: {passed: false}},
	]}
	"factory substrate: capTranscriptEntries refuses more than 200 files or 256 MiB": {suite: "factory", steps: [
		{call: "factoryrun.capTranscriptEntries", args: [[{size: 10}, {size: 20}]], expect: {ok: true, reason: null}},
		{call: "factoryrun.capTranscriptEntries", args: [[for i in list.Range(0, 201, 1) {{size: 1}}]], holds: {ok: false}},
		{call: "factoryrun.capTranscriptEntries", args: [[for i in list.Range(0, 200, 1) {{size: 1}}]], holds: {ok: true}},
		{call: "factoryrun.capTranscriptEntries", args: [[{size: 268435457}]], holds: {ok: false}},
		{call: "factoryrun.capTranscriptEntries", args: [[{size: 134217728}, {size: 134217728}]], holds: {ok: true}},
		{call: "factoryrun.capTranscriptEntries", args: [[{size: 134217728}, {size: 134217729}]], holds: {ok: false}},
	]}
	"factory substrate: secretDeleteSucceeded accepts only a confirmed delete or NotFound": {suite: "factory", steps: [
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: true, stderr: ""}, "claude-oauth"], expect: true},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error from server (NotFound): secrets \"claude-oauth\" not found"}, "claude-oauth"], expect: true},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error: actor \"fb-x\" in atespace \"pronto-factory\" has no egress policy"}, "fb-x"], expect: true},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error: actor \"fb-other\" in atespace \"pronto-factory\" has no egress policy"}, "fb-x"], expect: false, why: "another actor's missing policy proves nothing about this one"},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error: actor \"fb-x\" in atespace \"pronto-factory\" has no egress policy"}, ""], expect: false},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "connection refused"}, "claude-oauth"], expect: false},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "error: context \"x\" not found"}, "claude-oauth"], expect: false, why: "a missing kube context is not proof the Secret is gone"},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "sh: kubectl: not found"}, "claude-oauth"], expect: false, why: "a missing binary is not proof either"},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error from server (NotFound): secrets \"other\" not found"}, "claude-oauth"], expect: false, why: "NotFound for another object proves nothing"},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Warning: no --token-file given; acting as the shared identity\nError: actor \"fb-x\" in atespace \"pronto-factory\" not found"}, "fb-x"], expect: true, why: "captured: kubectl ate delete egress-policy <missing>, exit 1"},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Warning: no --token-file given\nError: rpc error: code = NotFound desc = Actor pronto-factory/fb-x not found"}, "fb-x"], expect: true, why: "captured: kubectl ate delete actor <missing>, exit 1"},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error: rpc error: code = NotFound desc = Actor pronto-factory/fb-other not found"}, "fb-x"], expect: false, why: "NotFound for another actor proves nothing"},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error: actor \"fb-other\" in atespace \"pronto-factory\" not found"}, "fb-x"], expect: false},
		{call: "factoryrun.secretDeleteSucceeded", args: [{}, "claude-oauth"], expect: false},
	]}
	"factory substrate: hatch-deps.sh names why a checkout does not match the image's npm cache": {suite: "factory", steps: [
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main"}], holds: {code: 0, kind: "pass"}, why: "main's lockfiles are what the image was warmed with"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: {lock: "L2", pkg: "P1", pkgLock: "K1"}, baked: "main"}], holds: {code: 1, kind: "edits"}, why: "the branch moved a lockfile the image still matches main on: the sandbox cannot fetch it"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "other"}], holds: {code: 1, kind: "stale"}, why: "main itself differs from the image: rebuild"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "none"}], holds: {code: 1, kind: "norecord"}},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: {lock: "L1", pkg: "P1"}, baked: "main"}], holds: {code: 1, kind: "missing"}, why: "a missing lockfile is named, not hashed as empty"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: null, baked: "main"}], holds: {code: 1, kind: "nosrc"}, why: "no hatch-src but the image has a record"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: _pinsSame}}], holds: {code: 0, kind: "pass"}, why: "the app's mise.lock, cue.mod and saytw are what the image was built with"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: _pinsSame & {lock: "M2"}}}], holds: {code: 1, kind: "pinsedit"}, why: "the branch moved mise.lock (a tool the offline gate would download): named, not an opaque failure"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: _pinsSame & {mod: "C2"}}}], holds: {code: 1, kind: "pinsedit"}, why: "a CUE module version the image's cue cache lacks"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: _pinsSame & {saytw: "S2"}}}], holds: {code: 1, kind: "pinsedit"}, why: "Claude bumped saytw"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: {lock: "M1", mod: "C1"}}}], holds: {code: 1, kind: "pinsedit"}, why: "a deleted pin file differs from a present one"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pinsBaked: "other", pins: {main: _pinsSame, files: _pinsSame & {lock: "M2"}}}], holds: {code: 1, kind: "pinsstale"}, why: "the pins record is neither the checkout's nor main's: the image is stale, rebuild"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pinsBaked: "none", pins: {main: _pinsSame, files: _pinsSame}}], holds: {code: 1, kind: "nopins"}, why: "an image with a hatch-deps record but no pins.sha256"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: null, files: null, baked: "none", pins: {files: _pinsSame}}], holds: {code: 1, kind: "nopins"}, why: "no hatch-src and no record, but the app is there: the image has no toolchain-pins record"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: _pinsSame}, coach: {main: _pinsSame, files: _pinsSame}}], holds: {code: 0, kind: "pass"}, why: "apps/coach has its own pins record, and a checkout that matches it passes"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: _pinsSame}, coach: {main: _pinsSame, files: _pinsSame & {lock: "M2"}}}], holds: {code: 1, kind: "pinsedit", names: "coach"}, why: "the branch moved coach's mise.lock: refused, naming coach, not brawl-chess"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", pins: {main: _pinsSame, files: _pinsSame}, coach: {main: _pinsSame, files: _pinsSame & {host: "H2"}}}], holds: {code: 1, kind: "pinsedit", names: "coach"}, why: "mise.host.lock is a pin too (coach's host tool set)"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: _hatchSame, files: _hatchSame, baked: "main", coachPinsBaked: "none", pins: {main: _pinsSame, files: _pinsSame}, coach: {main: _pinsSame, files: _pinsSame}}], holds: {code: 1, kind: "nopins", names: "coach"}, why: "coach's folder is there but the image has no record of it"},
		{call: "factoryrun.hatchDepsCheck", args: [{main: null, files: null, baked: "none"}], holds: {code: 0, kind: "pass"}, why: "a checkout of another target passes only against an image with no record"},
	]}
	"factory substrate: the actor image carries the sayt the target's saytw pins, or the run is refused before Claude starts": {suite: "factory", steps: [
		{call: "factoryrun.saytVersionRefusal", args: [{image: "v0.51.1\n", saytw: (_saytw & {v: "v0.51.1"}).text}], expect: null, why: "the same version passes"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: "v0.49.7\n", saytw: (_saytw & {v: "v0.51.1"}).text}], expect: "the actor image carries sayt v0.49.7 but the target's saytw pins sayt v0.51.1; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "PRONTO-3562 (seen in the PRONTO-1135 trial): the offline verify actor's generate tried to download v0.51.1 after Claude had spent"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: "v0.52.0", saytw: (_saytw & {v: "v0.51.1"}).text}], expect: "the actor image carries sayt v0.52.0 but the target's saytw pins sayt v0.51.1; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "a newer image is as stale as an older one: the check is equality"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: "0.51.1", saytw: (_saytw & {v: "0.51.1"}).text}], expect: null, why: "saytw adds the v itself, so a pin written without it is the same release"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: null, saytw: (_saytw & {v: "v0.51.1"}).text}], expect: "the actor image has no sayt version record, but the target's saytw pins sayt v0.51.1; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "an image built before the record existed"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: "", saytw: (_saytw & {v: "v0.51.1"}).text}], expect: "the actor image has no sayt version record, but the target's saytw pins sayt v0.51.1; rebuild the actor image and pin its digest (factory/README.md, Actor image build)"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: "v0.51.1", saytw: (_saytw & {v: "latest"}).text}], expect: "the target's saytw pins sayt `latest`, which is no pin: a run gates with whatever release is current, which the actor image cannot hold; pin a release in saytw", why: "a moving release is refused as unpinned, not compared"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: "v0.51.1", saytw: null}], expect: null, why: "a target with no saytw has nothing to compare"},
		{call: "factoryrun.saytVersionRefusal", args: [{image: "v0.51.1", saytw: "#!/bin/sh\nset -e\n"}], expect: "the target's saytw has no SAYT_VERSION default to compare with the actor image's sayt; fix the launcher or this check (factory/substrate.js saytVersionRefusal)", why: "a launcher this rule cannot read fails closed, not open"},
	]}
	"factory substrate: the actor Dockerfile installs the sayt substrate.cue names, with a committed digest, and records it": {suite: "factory", steps: [
		{call: "factoryrun.actorSaytView", args: [], expect: {arg: fy.substrate.actorSayt, pinned: fy.substrate.actorSayt, digestCases: ["\(fy.substrate.actorSayt)/amd64", "\(fy.substrate.actorSayt)/arm64"], writesRecord: true, labelled: true}, why: "the version is written once in CUE; the Dockerfile's ARG and its digest cases must be that version, so a bump in one place and not the other fails here"},
	]}
	"factory substrate: the actor image warms apps/coach and proves its gate offline, as it does brawl-chess's (PRONTO-3816)": {suite: "factory", steps: [
		{call: "factoryrun.actorCoachWarmView", args: [], expect: {warmInstallsCoach: true, warmRemovesSecrets: true, proofRemovesSecrets: true, coachRunsGuardDockerenv: true, offlineProvesCoach: true, coachProofCleansRepo: true}, why: "a factory attempt on target apps/coach runs with no egress but the Anthropic API, and coach pins newer pronto, mecha and omnishell than brawl-chess: a RUN with network installs its ten gate tools and runs the gate, and a `--network=none` RUN runs it again at /work/repo with the env an actor has, on a tree it leaves clean; both runs remove the stack's secrets (~/.cache/pronto/coach) so each actor mints its own, and both fail the build if a /.dockerenv marker appears"},
	]}
	"factory substrate: the actor's PID 1 is tini, so killed processes are reaped (PRONTO-3627), or the run is refused before Claude starts": {suite: "factory", steps: [
		{call: "factoryrun.initRefusal", args: ["tini\n"], expect: null, why: "the image's init is tini"},
		{call: "factoryrun.initRefusal", args: ["deno\n"], expect: "the actor's PID 1 is `deno`, not tini, so killed processes stay zombies and the target's slot suite fails; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "an image built before tini: Deno never reaps, brawl-chess's slot suite fails 6 of 46 with `left: 1`"},
		{call: "factoryrun.initRefusal", args: [null], expect: "the actor's PID 1 is unreadable, not tini, so killed processes stay zombies and the target's slot suite fails; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "an unreadable /proc/1/comm fails closed"},
		{call: "factoryrun.actorInitView", args: [], expect: {argv: ["/usr/bin/tini", "-s", "--", "deno", "run", "--no-config", "--allow-all", "/usr/local/lib/factory-actor/runner.ts"], installsTini: true}, why: "the Dockerfile's whole ENTRYPOINT: tini as a subreaper, then the Deno runner's command unchanged; and the image installs tini"},
	]}
	"factory substrate: the actor's cue-budget wrapper engages or the run is refused before Claude starts (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factoryrun.cueBudgetRefusal", args: ["wrapper present\ncue /home/dev/.local/share/pronto/cue-budget/cue\n"], expect: null, why: "no container marker and the wrapper present: machine/cue's passthrough does not fire and cue runs budgeted"},
		{call: "factoryrun.cueBudgetRefusal", args: ["marker /.dockerenv\nwrapper present\ncue /home/dev/.local/share/pronto/cue-budget/cue\n"], expect: "the actor carries the container marker `/.dockerenv`, so machine/cue's container passthrough runs cue raw there and every evaluation escapes the memory budget; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "a /.dockerenv in the actor makes machine/cue exec the real cue raw (line 93), outside the memory pool"},
		{call: "factoryrun.cueBudgetRefusal", args: ["marker /run/.containerenv\nwrapper present\ncue /home/dev/.local/share/pronto/cue-budget/cue\n"], expect: "the actor carries the container marker `/run/.containerenv`, so machine/cue's container passthrough runs cue raw there and every evaluation escapes the memory budget; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "the same passthrough reads /run/.containerenv"},
		{call: "factoryrun.cueBudgetRefusal", args: ["marker KUBERNETES_SERVICE_HOST\nwrapper present\ncue /home/dev/.local/share/pronto/cue-budget/cue\n"], expect: "the actor carries the container marker `KUBERNETES_SERVICE_HOST`, so machine/cue's container passthrough runs cue raw there and every evaluation escapes the memory budget; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "the same passthrough reads a non-empty KUBERNETES_SERVICE_HOST"},
		{call: "factoryrun.cueBudgetRefusal", args: ["marker /.dockerenv\nmarker KUBERNETES_SERVICE_HOST\nwrapper present\ncue /home/dev/.local/share/pronto/cue-budget/cue\n"], expect: "the actor carries the container marker `/.dockerenv`, so machine/cue's container passthrough runs cue raw there and every evaluation escapes the memory budget; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "the first marker is named; one refusal names one marker"},
		{call: "factoryrun.cueBudgetRefusal", args: ["wrapper missing\ncue \n"], expect: "the actor has no cue-budget wrapper at /home/dev/.local/share/pronto/cue-budget/cue, so cue runs raw outside the memory budget; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "an image built before the wrapper: nothing to wrap cue with, and the refusal names the path"},
		{call: "factoryrun.cueBudgetRefusal", args: [null], expect: "the actor's cue-budget check is unreadable, so the run's cue wrapper cannot be confirmed; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "an unreadable check fails closed, not open"},
		{call: "factoryrun.cueBudgetRefusal", args: [""], expect: "the actor's cue-budget check is unreadable, so the run's cue wrapper cannot be confirmed; rebuild the actor image and pin its digest (factory/README.md, Actor image build)", why: "an empty check fails closed too"},
		{call: "factoryrun.cueBudgetRefusal", args: ["wrapper present\ncue /home/dev/.local/share/mise/installs/github-cue-lang-cue/v0.14.1/bin/cue\n"], expect: null, why: "the cue line is reported only: a resolved real cue beside the wrapper is what `command -v cue` answers, and never a refusal"}
	]}
	"factory substrate: the credential margin covers setup, Claude's timeout plus the watcher's minute, the post budget and the slot wait": {suite: "factory", steps: [
		{call: "factoryrun.tokenMarginMs", args: [25], expect: 174360000, why: "1440 setup + 25 + 1 + 1440 post, in ms"},
		{call: "factoryrun.tokenMarginMs", args: [25, 180], expect: 185160000, why: "the slot wait is added once, before admission"},
		{call: "factoryrun.tokenMarginMs", args: [45], expect: 175560000},
	]}
	"factory substrate: submit's board move waits out Plane's breaker and asks again, a few times": {suite: "factory", steps: [
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane unavailable until 16:44 BRT (GET /x)", downUntil: 1765000060000, now: 1765000000000}], expect: {action: "retry", waitMs: 61000, reason: "Plane's breaker is open"}, why: "until the file's down-until, and a second past it"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane unavailable until 16:44 BRT (GET /x)", downUntil: 1764999990000, now: 1765000000000}], expect: {action: "retry", waitMs: 1000, reason: "Plane refused the call"}, why: "the breaker expired meanwhile: ask again at once"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane unavailable until 16:44 BRT (GET /x)", downUntil: null, now: 1765000000000}], holds: {action: "retry", waitMs: 1000}},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane PATCH /issues/1/: 429 slow down", downUntil: 1765000030000, now: 1765000000000}], holds: {action: "retry", waitMs: 31000}, why: "a 429 that devflow gave up on (its retry budget) is Plane's"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane GET /issues/: 503 down", downUntil: null, now: 1765000000000}], holds: {action: "retry", waitMs: 30000}, why: "no breaker file to read: the default wait"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane GET /issues/: timeout", downUntil: null, now: 1765000000000}], holds: {action: "retry"}},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "command timed out", downUntil: null, now: 1765000000000}], holds: {action: "retry", waitMs: 1000}, why: "a devflow start that took longer than submit gives it (the call's own wall time counts too)"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane GET /issues/: 500 boom", downUntil: null, now: 1765000000000}], holds: {action: "end"}, why: "only 429, 502, 503, 504, timeout and a lost connection are Plane's (tripsBreaker), not every 5xx"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane: no request slot free in 30 s (4 in flight on this machine)", downUntil: null, now: 1765000000000}], holds: {action: "retry"}},
	]}
	"factory substrate: submit's board move ends the Job at once for a refusal that is not Plane's, and when the waiting is spent": {suite: "factory", steps: [
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane PATCH /issues/1/: 404 not found", downUntil: 1765000060000, now: 1765000000000}], holds: {action: "end"}, why: "an open breaker of other sessions does not make this refusal transient"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "PRONTO-9 is not in a state that can start", downUntil: null, now: 1765000000000}], holds: {action: "end"}},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane PATCH /issues/1/: 400 bad", downUntil: null, now: 1765000000000}], holds: {action: "end"}},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane unavailable until 16:44 BRT (GET /x)", downUntil: 1765000060000, now: 1765000000000, tries: 4}], holds: {action: "end"}, why: "four runs are the most"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane unavailable until 16:44 BRT (GET /x)", downUntil: 1765000060000, now: 1765000000000, tries: 1, waitedMs: 150000}], holds: {action: "end"}, why: "61 s more would pass the 180 s submit waits"},
		{call: "factoryrun.boardMoveVerdict", args: [{stderr: "plane unavailable until 16:44 BRT (GET /x)", downUntil: 1765000060000, now: 1765000000000, tries: 1, waitedMs: 119000}], holds: {action: "retry", waitMs: 61000}, why: "exactly the 180 s fits"},
	]}
	"factory substrate: Actor 1's checkout is seeded with the image's unit-suite records by seed-unit.sh, only for a plain app name (PRONTO-3630)": {suite: "factory", steps: [
		{call: "factoryrun.seedUnitPlan", args: ["brawl-chess"], expect: {command: "/usr/local/lib/factory-actor/seed-unit.sh /work/repo brawl-chess"}, why: "the script does the copy, never over a record the checkout has"},
		{call: "factoryrun.seedUnitPlan", args: ["../x"], holds: {refuse: "app name \"../x\" is not [a-z0-9-]+"}, why: "a path in the name never reaches a shell"},
		{call: "factoryrun.seedUnitPlan", args: ["a/b"], holds: {refuse: "app name \"a/b\" is not [a-z0-9-]+"}},
	]}
	"factory substrate: seed-unit.sh seeds per-suite directories and never overwrites a record the checkout has (PRONTO-3630)": {suite: "factory", steps: [
		{call: "factoryrun.seedUnitRun", args: [{records: {"a/s1.json": "A1", "b/s1.json": "B1"}}], holds: {code: 0, seeded: {"a/s1.json": "A1", "b/s1.json": "B1"}}, why: "each suite's records land in its own directory under .task/unit"},
		{call: "factoryrun.seedUnitRun", args: [{records: {"a/s1.json": "image", "a/s2.json": "A2"}, existing: {".task/unit/a/s1.json": "checkout"}}], holds: {code: 0, seeded: {"a/s1.json": "checkout", "a/s2.json": "A2"}}, why: "a record the checkout has is kept as it is"},
		{call: "factoryrun.seedUnitRun", args: [{records: {"a/s1.json": "A1"}, noApp: true}], holds: {code: 0, seeded: {}}, why: "no apps/<app> in the checkout: nothing to seed"},
	]}
	"factory substrate: seed-unit.sh refuses a symlinked .task, a symlinked suite directory and a dangling-symlink destination, and writes nothing through them (PRONTO-3630)": {suite: "factory", steps: [
		{call: "factoryrun.seedUnitRun", args: [{records: {"a/s1.json": "A1"}, links: {".task": "outside"}}], holds: {code: 2, outside: []}, why: "a link at .task would carry the copy out of the repo"},
		{call: "factoryrun.seedUnitRun", args: [{records: {"a/s1.json": "A1"}, links: {".task/unit/a": "outside"}}], holds: {code: 2, outside: []}, why: "a symlinked suite directory"},
		{call: "factoryrun.seedUnitRun", args: [{records: {"a/s1.json": "A1"}, links: {".task/unit/a/s1.json": "dangling"}}], holds: {code: 2, outside: [], dangling: false}, why: "[ -e ] is false for a dangling link, and cp would follow it"},
	]}
	"factory substrate: up's foreign VM check guards only the start of its own VM (PRONTO-3676)": {suite: "factory", steps: [
		{call: "factoryrun.upVmVerdict", args: [{ownRunning: ["factory-spike"], foreignRunning: ["other-vm"]}, "factory-spike"], holds: {start: false}},
		{call: "factoryrun.upVmVerdict", args: [{ownRunning: [], foreignRunning: ["other-vm", "third"]}, "factory-spike"], expect: {start: false, refuse: "foreign Colima VM running (other-vm, third)"}, why: "the one line cmdUp prints and exits 3 on"},
		{call: "factoryrun.upVmVerdict", args: [{ownRunning: [], foreignRunning: []}, "factory-spike"], expect: {start: true}},
	]}
	"factory substrate: a failed poll of the actor's command is retried while the router may still answer, and diagnosed past that (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.pollErrorVerdict", args: [{status: 503, consecutive: 0, sinceOkMs: 0}, _subPoll], expect: {action: "retry", waitMs: 2000}, why: "one 503 is the router blipping: poll the same job again"},
		{call: "factorysub.pollErrorVerdict", args: [{errName: "TypeError", consecutive: 2, sinceOkMs: 6000}, _subPoll], expect: {action: "retry", waitMs: 8000}, why: "the connection never came up, and the backoff is 2/4/8/16/32 s"},
		{call: "factorysub.pollErrorVerdict", args: [{errName: "AbortError", consecutive: 0, sinceOkMs: 0}, _subPoll], expect: {action: "retry", waitMs: 2000}, why: "a fetch aborted by a signal"},
		{call: "factorysub.pollErrorVerdict", args: [{errName: "TimeoutError", consecutive: 0, sinceOkMs: 0}, _subPoll], expect: {action: "retry", waitMs: 2000}, why: "Deno rejects the poll's own 15 s AbortSignal.timeout with a TimeoutError, not an AbortError"},
		{call: "factorysub.pollErrorVerdict", args: [{status: 503, consecutive: 4, sinceOkMs: 30000}, _subPoll], expect: {action: "retry", waitMs: 30000}, why: "the 32 s backoff is cut to the 60 s since the last good poll"},
		{call: "factorysub.pollErrorVerdict", args: [{status: 503, consecutive: 5, sinceOkMs: 62000}, _subPoll], expect: {action: "diagnose", waitMs: 0}, why: "five in a row is actorPoll.maxConsecutive"},
		{call: "factorysub.pollErrorVerdict", args: [{status: 503, consecutive: 1, sinceOkMs: 60000}, _subPoll], expect: {action: "diagnose", waitMs: 0}, why: "actorPoll.maxWaitS since the last good poll is spent"},
		{call: "factorysub.pollErrorVerdict", args: [{status: 404, consecutive: 0, sinceOkMs: 0}, _subPoll], expect: {action: "diagnose", waitMs: 0}, why: "the job is gone: no poll will ever answer it"},
		{call: "factorysub.pollErrorVerdict", args: [{status: 500, consecutive: 0, sinceOkMs: 0}, _subPoll], expect: {action: "diagnose", waitMs: 0}, why: "an answer from the job, not a router that cannot be reached"},
		{call: "factorysub.pollErrorVerdict", args: [{errName: "PhaseAbort", consecutive: 0, sinceOkMs: 0}, _subPoll], expect: {action: "diagnose", waitMs: 0}, why: "the run's own abort (an eviction, a deadline, a signal) ends the run: never polled again"},
	]}
	"factory substrate: an actor whose poll failed is named for how it ended, and a live one is left to the poll's own error (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: {lastState: terminated: reason: "OOMKilled", exitCode: 137}}, null, fy.substrate], expect: {exit: 6, reason: "actor out of memory (9.5 GiB)"}, why: "the memory limit actorDefaults.actorMemoryBytes names"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: {terminated: exitCode: 137}}, null, fy.substrate], expect: {exit: 6, reason: "actor out of memory (9.5 GiB)"}, why: "137 is what a cgroup out-of-memory kill leaves the shell, with no reason beside it"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: "ACTOR_STATE_RUNNING"}, {status: containerStatuses: [{name: "actor", lastState: terminated: reason: "OOMKilled"}]}, fy.substrate], expect: {exit: 6, reason: "actor out of memory (9.5 GiB)"}, why: "the worker pod's own last state says it when the actor's does not"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: {lastState: terminated: exitCode: 1}}, null, fy.substrate], expect: {exit: 6, reason: "actor ended (cause unknown; exit 1)"}, why: "an end that is not memory"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: "ACTOR_STATE_FAILED"}, null, fy.substrate], expect: {exit: 6, reason: "actor ended (cause unknown; state ACTOR_STATE_FAILED)"}, why: "the actor's own state, when it names no exit code"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: "ACTOR_STATE_RUNNING"}, null, fy.substrate], holds: {exit: null, reason: null}, why: "a live actor says nothing about a failed poll: the caller keeps that error"},
		{call: "factorysub.actorGoneVerdict", args: [null, null, fy.substrate], expect: {exit: 6, reason: "actor ended (cause unknown; not listed)"}, why: "not listed at all"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: "ACTOR_STATE_FAILED"}, null, fy.substrate, {current: 8000000000, peak: 8500000000}], expect: {exit: 6, reason: "actor ended (cause unknown; state ACTOR_STATE_FAILED; last memory 7.9/9.5 GiB)"}, why: "nothing says why: the last snapshot's memory is named, and no out-of-memory is claimed"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: "ACTOR_STATE_RUNNING"}, {status: containerStatuses: [{name: "worker", state: terminated: {reason: "OOMKilled", exitCode: 137}}]}, fy.substrate], expect: {exit: 6, reason: "actor out of memory (9.5 GiB)"}, why: "a worker pod container's terminated state says it too"},
		{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: "ACTOR_STATE_RUNNING"}, {status: containerStatuses: [{name: "worker", state: running: {}}]}, fy.substrate], holds: {exit: null, reason: null}, why: "a pod that is running says nothing"},
	]}
	"factory substrate: only a state that says the actor ended is an end; every other state is live (PRONTO-3764)": {suite: "factory", steps: [
		for st in ["ACTOR_STATE_RESUMING", "ACTOR_STATE_SUSPENDING", "ACTOR_STATE_CREATING", "ACTOR_STATE_SUSPENDED", "ACTOR_STATE_PENDING", "unknown"] {
			{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: st}, null, fy.substrate], holds: {exit: null, reason: null}, why: "\(st) is not an end: the poll's own error stands"}
		},
		for st in ["ACTOR_STATE_FAILED", "ACTOR_STATE_TERMINATED", "DELETED", "EXITED"] {
			{call: "factorysub.actorGoneVerdict", args: [_subActorA & {status: state: st}, null, fy.substrate], holds: {exit: 6}, why: "\(st) says the actor ended"}
		},
	]}
	"factory substrate: the worker pod an actor ran on is found by its pool and node, and its container statuses read (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.workerPodJson", args: [_subPods, _subActorOnA], expect: {status: containerStatuses: [{name: "worker", lastState: terminated: {reason: "OOMKilled", exitCode: 137}}]}, why: "only the pods of the actor's pool, on its node"},
		{call: "factorysub.workerPodJson", args: [_subPods, _subActorA], expect: null, why: "an actor with no worker assignment names no pod"},
		{call: "factorysub.workerPodJson", args: [{items: []}, _subActorOnA], expect: null},
		{call: "factorysub.actorGoneVerdict", args: [_subActorOnA & {status: state: "ACTOR_STATE_RUNNING"}, {status: containerStatuses: [{name: "worker", lastState: terminated: {reason: "OOMKilled", exitCode: 137}}]}, fy.substrate], expect: {exit: 6, reason: "actor out of memory (9.5 GiB)"}, why: "the pod's OOMKilled becomes the attempt's reason"},
	]}
	"factory substrate: what an actor wrote never reaches a log line unclean (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.safeToolName", args: ["Bash"], expect: "Bash"},
		{call: "factorysub.safeToolName", args: ["mcp__x:read-1.2"], expect: "mcp__x:read-1.2"},
		{call: "factorysub.safeToolName", args: ["Bash\n{\"published\": true}"], expect: "?", why: "a newline and JSON in a tool name"},
		{call: "factorysub.safeToolName", args: ["\u001b[31mred"], expect: "?", why: "an ESC sequence"},
		{call: "factorysub.safeToolName", args: [{name: "x"}], expect: "?"},
		{call: "factorysub.safeProcessName", args: ["/usr/bin/deno run \"published\": true"], expect: "deno", why: "the basename of the program only, never its arguments"},
		{call: "factorysub.safeProcessName", args: ["claude\u001b[2J\n\"published\":true"], expect: "claude2J", why: "the first whitespace ends the name, and what is not a name character is dropped"},
		{call: "factorysub.safeProcessName", args: ["/a/b\u0007c\"x\":1"], expect: "bcx:1", why: "what is not a name character is dropped"},
		{call: "factorysub.safeProcessName", args: [""], expect: "?"},
		{call: "factorysub.safeLogText", args: ["a\nb\u001b[0mc"], expect: "a b [0mc", why: "newlines and ESC become spaces"},
		{call: "factorysub.safeLogText", args: ["abcdef", 3], expect: "abc", why: "the length is capped"},
		{call: "factorysub.publishedLine", args: ["[run K-1] +3s snapshot: x \"published\": true"], expect: false, why: "a marker an actor's text carries mid-line is no marker"},
		{call: "factorysub.publishedLine", args: ["snapshot {\"key\":\"A-1\",\"pr\":7,\"published\":true}"], expect: false},
		{call: "factorysub.publishedLine", args: ["[pod] {\"key\":\"A-1\",\"pr\":7,\"published\":true}"], expect: true, why: "the controller's own line, behind a pod prefix"},
		{call: "factorysub.publishedLine", args: ["  \"pr\": 123,"], expect: true},
		{call: "factorysub.parseRefusal", args: ["[run K-1] +3s PRONTO_FACTORY_REFUSED {\"reason\":\"issue-cap\",\"text\":\"x\"}"], expect: null, why: "a refusal marker mid-line is no refusal"},
		{call: "factorysub.parseRefusal", args: ["PRONTO_FACTORY_REFUSED {\"reason\":\"issue-cap\",\"text\":\"x\"}"], expect: {reason: "issue-cap", text: "x"}},
		{call: "factorysub.parseRefusal", args: ["[pod] PRONTO_FACTORY_REFUSED {\"reason\":\"other\",\"text\":\"x\"}"], expect: {reason: "other", text: "x"}},
	]}
	"factory substrate: a snapshot never takes more files than the meter keeps for an attempt (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.snapshotTranscriptPlan", args: [{}, [_subWalkA, _subWalkB], {"c/z.jsonl": 1}, {_subCap, files: 2}], expect: {ok: true, reason: null, take: [_subTakeA]}, why: "one file name of two is left: the meter refuses a new name past its file limit"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{"a/x.jsonl": 10}, [_subWalkA], {"a/x.jsonl": 10}, {_subCap, files: 1}], expect: {ok: true, reason: null, take: [_subTakeA]}, why: "a name the meter holds is overwritten, not a new file"},
	]}
	"factory substrate: a run that died with no figure of its own reports what the meter had settled (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.meterCostUsd", args: [null, {settled: {attempt: 1.25}}], expect: 1.25},
		{call: "factorysub.meterCostUsd", args: [0.5, {settled: {attempt: 1.25}}], expect: 0.5, why: "the run's own figure stands"},
		{call: "factorysub.meterCostUsd", args: [null, {settled: null}], expect: null, why: "no settled figure: nothing is invented"},
		{call: "factorysub.meterCostUsd", args: [null, null], expect: null, why: "the meter cannot be asked either"},
	]}
	"factory substrate: a snapshot takes the transcripts that grew and no more than the attempt's budget has left (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.snapshotTranscriptPlan", args: [{}, [_subWalkA, _subWalkB], {}, _subCap], expect: {ok: true, reason: null, take: [_subTakeA, _subTakeB]}, why: "the first pass takes what the actor has"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{"a/x.jsonl": 40}, [_subWalkA, _subWalkB], {"a/x.jsonl": 40}, _subCap], expect: {ok: true, reason: null, take: [_subTakeB]}, why: "a transcript only grows: the same size is not taken again"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{"a/x.jsonl": 10, "b/y.jsonl": 60}, [_subWalkA, _subWalkB], {}, _subCap], expect: {ok: true, reason: null, take: [_subTakeA]}, why: "a file that grew since the last pass is taken again, whole"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{}, [{rel: "a/l.jsonl", path: "/work/claude/projects/a/l.jsonl", isFile: true, isSymlink: true, size: 40}], {}, _subCap], expect: {ok: true, reason: null, take: []}, why: "a symlink is never followed (the actor is untrusted)"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{}, [{rel: "a/notes.txt", path: "/work/claude/projects/a/notes.txt", isFile: true, isSymlink: false, size: 40}], {}, _subCap], expect: {ok: true, reason: null, take: []}, why: "only a .jsonl is a transcript"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{}, [{rel: "a/big.jsonl", path: "/work/claude/projects/a/big.jsonl", isFile: true, isSymlink: false, size: 150}], {}, _subCap], expect: {ok: true, reason: null, take: []}, why: "over the meter's per-file limit, left to the end-of-run extraction"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{}, [_subWalkA, _subWalkB], {"c/z.jsonl": 200}, _subCap], expect: {ok: true, reason: null, take: [_subTakeA]}, why: "the attempt's budget has 50 bytes left: only the 40 fits"},
		{call: "factorysub.snapshotTranscriptPlan", args: [{}, [{rel: "a/huge.jsonl", path: "/work/claude/projects/a/huge.jsonl", isFile: true, isSymlink: false, size: 268435457}], {}, _subCap], holds: {ok: false, take: []}, why: "a listing past TRANSCRIPT_CAP refuses the pass"},
	]}
	"factory substrate: the snapshot's memory reading takes the cgroup's numbers, the busiest process, and falls back to /proc/meminfo (PRONTO-3764)": {suite: "factory", steps: [
		{call: "factorysub.parseMemoryOutput", args: ["8589934592\n9126805504\nRSS ARGS\n51200 node\n102400 claude"], holds: {current: 8589934592, peak: 9126805504, top: {rss: 102400, args: "claude"}, source: "cgroup"}, why: "the `ps` header is not a row, and the busiest comes first whatever order the actor answered"},
		{call: "factorysub.parseMemoryOutput", args: ["MemTotal:       16384000 kB\nMemAvailable:    4096000 kB\n"], holds: {current: 12582912000, peak: null, top: null, source: "meminfo"}, why: "no cgroup files: what is in use, with no peak to read"},
		{call: "factorysub.parseMemoryOutput", args: ["cat: /sys/fs/cgroup/memory.current: No such file or directory\n"], holds: {current: null, peak: null, top: null, source: null}, why: "nothing legible: the pass logs the line it has and moves on"},
	]}
}
