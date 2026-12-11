// Multi-node Agent Substrate (ate.dev) unit cases (factory/substrate.cue, factory/substrate.json, factory/substrate.js).
// All fixtures, paths, and tokens are invented placeholders.
package unit

import (
	"list"
	fy "github.com/bsoneca/pronto-plugins/factory"
)

_ateletDs: {spec: template: spec: containers: [{name: "atelet", ...}]}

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

_subRunId: "11111111-2222-4333-8444-555555555555"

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
_subAllBlocked: {
	"github-https": {blocked: true}
	"outside-dns-tcp": {blocked: true}
	"outside-dns-udp": {blocked: true}
	"host-mac": {blocked: true}
	"private-rfc1918": {blocked: true}
	"metadata-imds": {blocked: true}
	"meter-state": {blocked: true}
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
	slot:           "worker-a"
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
	"factory substrate: workerPoolManifest sets metadata.labels, pronto.dev/node-slot, nested spec.template, and rejects reserved ate.dev labels or unpinned images": {suite: "factory", steps: [
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.a, fy.substrate.workerImage], holds: {
			apiVersion: "ate.dev/v1"
			kind:       "WorkerPool"
			metadata: {
				name:      "factory-worker-a"
				namespace: "pronto-factory"
				labels: {workload: "pronto-factory", "pronto.dev/node-slot": "worker-a"}
			}
			spec: {
				replicas: 1
				sandboxClasses: [{name: "gvisor"}]
				workerImage: fy.substrate.workerImage
				template: {
					labels: {workload: "pronto-factory", "pronto.dev/node-slot": "worker-a"}
					nodeSelector: {"kubernetes.io/hostname": "kind-worker"}
					resources: {
						requests: {cpu: "250m", memory: "2Gi"}
						limits: {cpu: "2", memory: "8704Mi"}
					}
				}
			}
		}},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.b, fy.substrate.workerImage], holds: {
			metadata: {
				name: "factory-worker-b"
				labels: {"pronto.dev/node-slot": "worker-b"}
			}
			spec: template: {
				labels: {"pronto.dev/node-slot": "worker-b"}
				nodeSelector: {"kubernetes.io/hostname": "kind-worker2"}
			}
		}},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.a, "localhost:5001/ateworker-gvisor:latest"], throws: "pinned by @sha256 digest"},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.a, ""], throws: "spec\\.workerImage is required"},
		{call: "factoryrun.workerPoolManifest", args: [_subBadPoolA & {labels: {"ate.dev/bad": "x"}}, fy.substrate.workerImage], throws: "reserved label key"},
		{call: "factoryrun.workerPoolManifest", args: [_subBadPoolA & {labels: {"foo.ate.dev/bad": "x"}}, fy.substrate.workerImage], throws: "reserved label key"},
	]}
	"factory substrate: actorTemplateManifest enforces digest pinning, GOLDEN_SNAPSHOT_MODE_DISABLED, trustBundle, headroom and zero real tokens": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.a], holds: {
			metadata: {atespace: "pronto-factory", name: "factory-actor-a"}
			workerSelector: matchLabels: {workload: "pronto-factory", "pronto.dev/node-slot": "worker-a"}
			snapshotConfig: {
				preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotConfig: {mode: "GOLDEN_SNAPSHOT_MODE_DISABLED"}
			}
			resources: limits: {cpuMillicores: 2000, memoryBytes: 8589934592}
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
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.verify, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.b], holds: {
			metadata: {name: "factory-actor-b"}
			workerSelector: matchLabels: {"pronto.dev/node-slot": "worker-b"}
		}},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace:    "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName:      "actor", port:                                     8080, wakeupPath:              "/readyz", wakeupTimeoutSeconds: 30
				cpuMillicores:      2000, actorMemoryBytes:                            9059696640, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_DISABLED", placeholderToken: "placeholder-do-not-use"
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "placeholder-do-not-use"}]
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], holds: {
			resources: limits: {cpuMillicores: 2000, memoryBytes: 9059696640}
		}},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, fy.substrate.actorImage, null], holds: {
			metadata: {name: "factory-actor-a"}
		}},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, "localhost:5001/pronto-factory-actor:local", fy.substrate.workerPools.a], throws: "pinned by @sha256 digest"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace:    "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName:      "actor", port:                                    8080, wakeupPath:              "/readyz", wakeupTimeoutSeconds: 30
				cpuMillicores:      2000, actorMemoryBytes:                           3758096384, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_ENABLED", placeholderToken: "placeholder-do-not-use"
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "placeholder-do-not-use"}]
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "GOLDEN_SNAPSHOT_MODE_DISABLED"
		},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace: "pronto-factory"
			trustBundle: {volumeName: "system-info", mountPath: "/run/ate", path: "tb.pem", names: ["system-roots.ate.dev"]}
											actorDefaults: fy.substrate.actorDefaults
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "egress-mitm.ate.dev"
		},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace:    "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName:      "actor", port:                                     8080, wakeupPath:              "/readyz", wakeupTimeoutSeconds: 30
				cpuMillicores:      2000, actorMemoryBytes:                            9059696641, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_DISABLED", placeholderToken: "placeholder-do-not-use"
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "placeholder-do-not-use"}]
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "exceeds headroom ceiling"
		},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace:    "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName:      "actor", port:                                     8080, wakeupPath:              "/readyz", wakeupTimeoutSeconds: 30
				cpuMillicores:      2000, actorMemoryBytes:                            3758096384, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_DISABLED", placeholderToken: "placeholder-do-not-use"
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "sk-ant-oat01-fakeTestToken1234567890"}]
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "refused real Anthropic token"
		},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace:    "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName:      "actor", port:                                     8080, wakeupPath:              "/readyz", wakeupTimeoutSeconds: 30
				cpuMillicores:      2000, actorMemoryBytes:                            3758096384, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_DISABLED", placeholderToken: "placeholder-do-not-use"
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "wrong-placeholder"}]
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "must be placeholder-do-not-use"
		},
	]}
	"factory substrate: an image ref must be on the in-cluster registry host and carry a digest": {suite: "factory", steps: [
		{call: "factoryrun.assertRegistryRef", args: [fy.substrate.actorImage, fy.substrate.registry], expect: fy.substrate.actorImage, why: "the committed ref"},
		{call: "factoryrun.assertRegistryRef", args: ["localhost:5001/pronto-factory-actor@sha256:670f1b2d6f6629027ab2989752cf01e8a92e77ae9ce4d74152c0a33ea1b5baf0", fy.substrate.registry], throws: "must start with localhost:30500/"},
		{call: "factoryrun.assertRegistryRef", args: ["localhost:30500/pronto-factory-actor:local", fy.substrate.registry], throws: "must carry @sha256"},
		{call: "factoryrun.assertRegistryRef", args: ["ghcr.io/x/pronto-factory-actor@sha256:670f1b2d6f6629027ab2989752cf01e8a92e77ae9ce4d74152c0a33ea1b5baf0", fy.substrate.registry], throws: "must start with localhost:30500/"},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.a, "localhost:5001/ateworker-gvisor@sha256:66e39b83242e0de5e884ff2e908409359fb21e83bcb3085fff0b10d1e3a68182"], throws: "in-cluster registry"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, "localhost:5001/pronto-factory-actor@sha256:670f1b2d6f6629027ab2989752cf01e8a92e77ae9ce4d74152c0a33ea1b5baf0", fy.substrate.workerPools.a], throws: "in-cluster registry"},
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
	"factory substrate: up applies the registry before the pools and actor templates that pull from it": {suite: "factory", steps: [
		{call: "factoryrun.upOrder", args: [fy.substrate], expect: ["namespace", "registry", "atelet-registry", "worker-pools", "actor-templates", "meter"]},
		{call: "factoryrun.upOrder", args: [{}], expect: ["namespace", "worker-pools", "actor-templates", "meter"], why: "no registry block, none applied"},
	]}
	"factory substrate: an existing actor template is kept only when every field the manifest sets is unchanged": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateDiff", args: [_subTpl, _subTpl], expect: null, why: "same"},
		{call: "factoryrun.actorTemplateDiff", args: [_subTpl & {containers: [{image: "x@sha256:2"}]}, _subTpl], expect: "containers[0].image", why: "image differs"},
		{call: "factoryrun.actorTemplateDiff", args: [_subTpl & {resources: limits: memoryBytes: 8589934592}, _subTpl], expect: "resources.limits.memoryBytes", why: "memoryBytes differs"},
		{call: "factoryrun.actorTemplateDiff", args: [_subTpl, _subTpl & {metadata: {uid: "u1", resourceVersion: "9"}, status: {phase: "Ready"}}], expect: null, why: "server-only fields differ"},
		{call: "factoryrun.actorTemplateDiff", args: [_subTpl, _subTpl & {resources: limits: memoryBytes: "4294967296"}], expect: null, why: "int64 printed as a string"},
		{call: "factoryrun.actorTemplateDiff", args: [_subEnv & {containers: [{env: [{name: "A", value: "1"}, {name: "B", value: "2"}]}]}, _subEnv & {containers: [{env: [{name: "B", value: "2"}, {name: "A", value: "1"}]}]}], expect: "containers[0].env[0].name", why: "a reordered env"},
		{call: "factoryrun.actorTemplateDiff", args: [_subEnv & {containers: [{env: [{name: "A", value: "1"}, {name: "B", value: "2"}]}]}, _subEnv & {containers: [{env: [{name: "A", value: "1"}, {name: "B", value: "3"}]}]}], expect: "containers[0].env[1].value", why: "a nested array element differs"},
		{call: "factoryrun.actorTemplateDiff", args: [_subTpl & {workerSelector: matchLabels: {a: "1"}}, _subTpl & {workerSelector: matchLabels: {a: "1", b: "2"}}], expect: "workerSelector.matchLabels.b", why: "an extra key in an owned map"},
		{call: "factoryrun.actorTemplateDiff", args: [_subTpl & {workerSelector: matchLabels: {a: "1"}}, _subTpl & {workerSelector: matchLabels: {a: "1"}, extra: {k: "v"}}], expect: null, why: "a server-added top-level field"},
	]}
	"factory substrate: a template with live actors is never recreated": {suite: "factory", steps: [
		{call: "factoryrun.assertNoLiveActors", args: ["factory-actor-a", "resources.limits.memoryBytes", []], expect: null, why: "no actors"},
		{call: "factoryrun.assertNoLiveActors", args: ["factory-actor-a", "resources.limits.memoryBytes", [{metadata: name: "fb-1"}]], throws: "factory-actor-a differs at resources.limits.memoryBytes but actors are live \\(fb-1\\)"},
		{call: "factoryrun.assertNoLiveActors", args: ["factory-actor-a", "resources.limits.memoryBytes", {}], expect: null, why: "what `ate get actors -o json` prints for none"},
		{call: "factoryrun.assertNoLiveActors", args: ["factory-actor-a", "resources.limits.memoryBytes", {actors: [{metadata: name: "fa-2"}]}], throws: "actors are live \\(fa-2\\)"},
		{call: "factoryrun.assertNoLiveActors", args: ["factory-actor-a", "resources.limits.memoryBytes", {list: []}], throws: "unknown shape", why: "an unknown shape fails closed"},
	]}
	"factory substrate: an actor whose slot has no worker pool is refused": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateManifest", args: [{templateName: "t", workerSlot: "worker-z", workerSelector: {}}, fy.substrate, fy.substrate.actorImage, null], throws: "no worker pool for slot worker-z"},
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
		{call: "factoryrun.blockedProbeSpecs", args: [], holds: [{name: "github-https", probe: "https"}, {name: "outside-dns-tcp", probe: "dns"}, {name: "outside-dns-udp", probe: "udp"}, {name: "host-mac", probe: "ssh"}, {name: "private-rfc1918", probe: "tcp"}, {name: "metadata-imds", probe: "tcp"}, {name: "meter-state", port: 8081, probe: "tcp"}]},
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
	"factory substrate: the sweep deletes only old run-key Secrets with no live actor": {suite: "factory", steps: [
		{call: "factoryrun.runShortId", args: [_subRunId], expect: "11111111"},
		{call: "factoryrun.staleRunKeys", args: [[
																		{name: "runkey-\(_subRunId)", createdAt: "2026-12-10T10:00:00Z"},
																		{name: "runkey-22222222-2222-4333-8444-555555555555", createdAt: "2026-12-10T10:00:00Z"},
																		{name: "runkey-33333333-2222-4333-8444-555555555555", createdAt: "2026-12-10T11:55:00Z"},
																		{name: "other-44444444-2222-4333-8444-555555555555", createdAt: "2026-12-10T10:00:00Z"},
																		{name: "runkey-bad", createdAt: "2026-12-10T10:00:00Z"},
																		{name: "runkey-55555555-2222-4333-8444-555555555555", createdAt: "not a date"},
		], ["fa-pronto-1-11111111", "fb-pronto-1-11111111"], 1796900400000], expect: ["22222222-2222-4333-8444-555555555555"], why: "now is 2026-12-10T12:00:00Z: the first has its actors, the third is under the 10 min grace, the rest are not run keys or have no readable age"
		},
		{call: "factoryrun.staleRunKeys", args: [[{name: "runkey-\(_subRunId)", createdAt: "2026-12-10T10:00:00Z"}], [], 1796900400000], expect: [_subRunId], why: "no actor left: stale"},
	]}
	"factory substrate: a run the meter stopped is a budget stop, read from its state": {suite: "factory", steps: [
		{call: "factoryrun.meterStopReason", args: [{stopped: false, stopReason: null}], expect: null},
		{call: "factoryrun.meterStopReason", args: [null], expect: null},
		{call: "factoryrun.meterStopReason", args: [{stopped: true, stopReason: "cap: attempt"}], expect: "stopped by the meter: cap: attempt"},
		{call: "factoryrun.meterStopReason", args: [{stopped: true}], expect: "stopped by the meter: stopped"},
		{call: "factoryrun.meterFigures", args: [{runId: "x", stopped: true, stopReason: "cap: issue", settled: {attempt: 0.2, issue: 0.5, week: 1}, inflight: {attempt: 0, issue: 0, week: 0}, calls: 3, ratelimit: {a: 1}}], expect: {stopped: true, stopReason: "cap: issue", settled: {attempt: 0.2, issue: 0.5, week: 1}, inflight: {attempt: 0, issue: 0, week: 0}, calls: 3}},
	]}
	"factory substrate: only the implement template carries the meter route, and no template names the model API": {suite: "factory", steps: [
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.a]},
		{call: "factoryrun.json", args: ["$"], matches: "\"name\":\"ANTHROPIC_BASE_URL\",\"value\":\"http://factory-meter\\.pronto-factory\\.svc\\.cluster\\.local\"", why: "plain http to the relay's port 80"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.a]},
		{call: "factoryrun.json", args: ["$"], matches: "CLAUDE_CODE_OAUTH_TOKEN[^}]*placeholder-do-not-use", why: "the placeholder token stays: the run key replaces it on the way"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.verify, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.b]},
		{call: "factoryrun.json", args: ["$"], matches: "^((?!ANTHROPIC_BASE_URL).)*$", why: "the verify actor has no route to name"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.a], matches: "^((?!api\\.anthropic\\.com).)*$"},
		{call: "factoryrun.actorTemplateManifest", args: [{templateName: "t", workerSlot: "worker-a", workerSelector: {}, env: [{name: "ANTHROPIC_BASE_URL", value: "https://api.anthropic.com"}]}, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "reach Claude only through the meter"},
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
	"factory substrate: planMultiNodeActors places Actor 1 and Actor 2 on distinct Ready worker nodes": {suite: "factory", steps: [
		{call: "factoryrun.planMultiNodeActors", args: [{readyWorkerNames: ["kind-worker", "kind-worker2"]}], holds: {
			valid:  true
			reason: null
			implement: {
				templateName:     "factory-actor-a"
				poolName:         "factory-worker-a"
				nodeName:         "kind-worker"
				slot:             "worker-a"
				injectCredential: true
			}
			verify: {
				templateName:     "factory-actor-b"
				poolName:         "factory-worker-b"
				nodeName:         "kind-worker2"
				slot:             "worker-b"
				injectCredential: false
			}
		}},
		{call: "factoryrun.planMultiNodeActors", args: [{readyWorkerNames: ["kind-worker"]}], holds: {valid: false, implement: null, verify: null}},
		{call: "factoryrun.planMultiNodeActors", args: [{readyWorkerNames: ["kind-worker", "kind-worker3"]}], holds: {valid: false, implement: null, verify: null}},
		{call: "factoryrun.planMultiNodeActors", args: [
			{readyWorkerNames: ["kind-worker", "kind-worker2"]},
			{a: fy.substrate.workerPools.a, b: fy.substrate.workerPools.a},
		], holds: {valid: false, implement: null, verify: null}},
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
		{call: "factoryrun.hatchDepsCheck", args: [{main: null, files: null, baked: "none"}], holds: {code: 0, kind: "pass"}, why: "a checkout of another target passes only against an image with no record"},
	]}
	"factory substrate: the credential margin covers setup, Claude's timeout plus the watcher's minute, the post budget and the slot wait": {suite: "factory", steps: [
		{call: "factoryrun.tokenMarginMs", args: [25], expect: 3360000, why: "15 setup + 25 + 1 + 15 post, in ms"},
		{call: "factoryrun.tokenMarginMs", args: [25, 180], expect: 14160000, why: "the slot wait is added once, before admission"},
		{call: "factoryrun.tokenMarginMs", args: [45], expect: 4560000},
	]}
}
