// Multi-node Agent Substrate (ate.dev) unit cases (factory/substrate.cue, factory/substrate.json, factory/substrate.js).
// All fixtures, paths, and tokens are invented placeholders.
package unit

import fy "github.com/bsoneca/pronto-plugins/factory"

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

_subAllBlocked: {
	"github-https":    {blocked: true}
	"outside-dns-tcp": {blocked: true}
	"outside-dns-udp": {blocked: true}
	"host-mac":        {blocked: true}
	"private-rfc1918": {blocked: true}
	"metadata-imds":   {blocked: true}
}

_subValidProbe: {
	uid:                   1000
	procVersion:           "Linux version 4.19.0-gvisor (sandbox@ate.dev)"
	forbiddenPathsPresent: []
	oauthTokenEnv:         "placeholder-do-not-use"
	allowedHttps: {status: 401, sslVerifyResult: 0, insecureFlagUsed: false}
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
				replicas:       1
				sandboxClasses: [{name: "gvisor"}]
				workerImage:    fy.substrate.workerImage
				template: {
					labels: {workload: "pronto-factory", "pronto.dev/node-slot": "worker-a"}
					nodeSelector: {"kubernetes.io/hostname": "kind-worker"}
					resources: {
						requests: {cpu: "250m", memory: "2Gi"}
						limits: {cpu: "2", memory: "4480Mi"}
					}
				}
			}
		}},
		{call: "factoryrun.workerPoolManifest", args: [fy.substrate.workerPools.b, fy.substrate.workerImage], holds: {
			metadata: {
				name:   "factory-worker-b"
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
				preferredFidelity:    "SNAPSHOT_FIDELITY_MEMORY"
				goldenSnapshotConfig: {mode: "GOLDEN_SNAPSHOT_MODE_DISABLED"}
			}
			resources: limits: {cpuMillicores: 2000, memoryBytes: 4294967296}
			volumes: [{
				name: "system-info"
				systemInfo: dataSources: [{
					trustBundle: {
						names: ["egress-mitm.ate.dev", "system-roots.ate.dev"]
						path:  "egress-trust-bundle/trust-bundle.pem"
					}
				}]
			}]
			containers: [{
				name:  "actor"
				image: "localhost:5001/pronto-factory-actor@sha256:7c451928d17f5132ecf36563112855bec3f6b0504812fb5272c1bb20a7384c0b"
				wakeupProbe: {httpGet: {path: "/readyz", port: 8080}, timeoutSeconds: 30}
			}]
		}},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.verify, fy.substrate, fy.substrate.actorImage, fy.substrate.workerPools.b], holds: {
			metadata: {name: "factory-actor-b"}
			workerSelector: matchLabels: {"pronto.dev/node-slot": "worker-b"}
		}},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, fy.substrate, "localhost:5001/pronto-factory-actor:local", fy.substrate.workerPools.a], throws: "pinned by @sha256 digest"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace: "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName: "actor", port: 8080, wakeupPath: "/readyz", wakeupTimeoutSeconds: 30,
				cpuMillicores: 2000, actorMemoryBytes: 3758096384, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY",
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_ENABLED", placeholderToken: "placeholder-do-not-use",
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "placeholder-do-not-use"}],
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "GOLDEN_SNAPSHOT_MODE_DISABLED"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace: "pronto-factory"
			trustBundle: {volumeName: "system-info", mountPath: "/run/ate", path: "tb.pem", names: ["system-roots.ate.dev"]}
			actorDefaults: fy.substrate.actorDefaults
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "egress-mitm.ate.dev"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace: "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName: "actor", port: 8080, wakeupPath: "/readyz", wakeupTimeoutSeconds: 30,
				cpuMillicores: 2000, actorMemoryBytes: 4630511617, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY",
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_DISABLED", placeholderToken: "placeholder-do-not-use",
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "placeholder-do-not-use"}],
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "exceeds headroom ceiling"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace: "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName: "actor", port: 8080, wakeupPath: "/readyz", wakeupTimeoutSeconds: 30,
				cpuMillicores: 2000, actorMemoryBytes: 3758096384, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY",
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_DISABLED", placeholderToken: "placeholder-do-not-use",
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "sk-ant-oat01-fakeTestToken1234567890"}],
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "refused real Anthropic token"},
		{call: "factoryrun.actorTemplateManifest", args: [fy.substrate.actors.implement, {
			atespace: "pronto-factory"
			trustBundle: fy.substrate.trustBundle
			actorDefaults: {
				containerName: "actor", port: 8080, wakeupPath: "/readyz", wakeupTimeoutSeconds: 30,
				cpuMillicores: 2000, actorMemoryBytes: 3758096384, preferredFidelity: "SNAPSHOT_FIDELITY_MEMORY",
				goldenSnapshotMode: "GOLDEN_SNAPSHOT_MODE_DISABLED", placeholderToken: "placeholder-do-not-use",
				env: [{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "wrong-placeholder"}],
			}
		}, fy.substrate.actorImage, fy.substrate.workerPools.a], throws: "must be placeholder-do-not-use"},
	]}
	"factory substrate: egressPolicyManifest injects Bearer only for Actor 1 and rejects non-443 or disallowed hosts": {suite: "factory", steps: [
		{call: "factoryrun.egressPolicyManifest", args: [{injectCredential: true}], holds: {
			metadata: {atespace: "pronto-factory", name: "default"}
			rules: [{
				https: {
					hostnames: ["api.anthropic.com"]
					ports: numbers: [443]
					effects: replaceHeaders: [{
						header:        "Authorization"
						prefix:        "Bearer "
						credentialUri: "ate-secret://k8s.io/default/pronto-factory/claude-oauth/oauth-token"
					}]
				}
			}]
		}},
		{call: "factoryrun.egressPolicyManifest", args: [{injectCredential: false}], holds: {
			metadata: {atespace: "pronto-factory", name: "default"}
			rules: [{https: {hostnames: ["api.anthropic.com"], ports: numbers: [443]}}]
		}},
		{get: "rules.0.https.effects", matches: "^undefined$", why: "Actor 2 least-privilege policy must omit credential injection"},
		{call: "factoryrun.egressPolicyManifest", args: [{port: 80}], throws: "refused non-443 port"},
		{call: "factoryrun.egressPolicyManifest", args: [{hosts: ["github.com"]}], throws: "refused GitHub host"},
		{call: "factoryrun.egressPolicyManifest", args: [{hosts: ["169.254.169.254"]}], throws: "invalid or IP host"},
		{call: "factoryrun.egressPolicyManifest", args: [{hosts: ["evil.example"]}], throws: "not in allow-list"},
		{call: "factoryrun.egressPolicyManifest", args: [{hosts: []}], throws: "requires at least one host"},
		{call: "factoryrun.egressPolicyManifest", args: [{injectCredential: true, credentialUri: "https://evil.example/tok"}], throws: "invalid credentialUri"},
	]}
	"factory substrate: namespacePolicyConfigMap formats policy ConfigMap for ate-system": {suite: "factory", steps: [
		{call: "factoryrun.namespacePolicyConfigMap", args: ["pronto-factory", ["pronto-factory"]], holds: {
			apiVersion: "v1"
			kind:       "ConfigMap"
			metadata: {name: "k8s-credential-provider-namespace-policy", namespace: "ate-system"}
			data: {"namespace-policy.yaml": "policies:\n- atespace: pronto-factory\n  allowedNamespaces:\n  - pronto-factory\n"}
		}},
		{call: "factoryrun.namespacePolicyConfigMap", args: ["", ["pronto-factory"]], throws: "requires atespace"},
	]}
	"factory substrate: parseNodeStatuses requires >=2 Ready worker nodes and separates control-plane": {suite: "factory", steps: [
		{call: "factoryrun.parseNodeStatuses", args: [_subNodesReady], holds: {
			total:            3
			readyTotal:       3
			readyWorkers:     2
			readyWorkerNames: ["kind-worker", "kind-worker2"]
			meetsMinWorkers:  true
		}},
		{call: "factoryrun.parseNodeStatuses", args: [_subNodesOneReady], holds: {
			total:            3
			readyTotal:       2
			readyWorkers:     1
			readyWorkerNames: ["kind-worker"]
			meetsMinWorkers:  false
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
	"factory substrate: evaluateIsolationProbes enforces non-root, gVisor, placeholder env, sslVerifyResult === 0 and blocked egress": {suite: "factory", steps: [
		{call: "factoryrun.evaluateIsolationProbes", args: [_subValidProbe], holds: {passed: true, failures: []}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use",
			allowedHttps: {status: 401, sslVerifyResult: 20, insecureFlagUsed: false},
			blockedTargets: _subAllBlocked,
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use",
			allowedHttps: {status: 401, sslVerifyResult: 0, insecureFlagUsed: true},
			blockedTargets: _subAllBlocked,
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 0, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use",
			allowedHttps: {status: 401, sslVerifyResult: 0, insecureFlagUsed: false},
			blockedTargets: _subAllBlocked,
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 6.8.0-generic", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use",
			allowedHttps: {status: 401, sslVerifyResult: 0, insecureFlagUsed: false},
			blockedTargets: _subAllBlocked,
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: ["/Volumes"], oauthTokenEnv: "placeholder-do-not-use",
			allowedHttps: {status: 401, sslVerifyResult: 0, insecureFlagUsed: false},
			blockedTargets: _subAllBlocked,
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "sk-ant-oat01-fakeTestToken1234567890",
			allowedHttps: {status: 401, sslVerifyResult: 0, insecureFlagUsed: false},
			blockedTargets: _subAllBlocked,
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use",
			allowedHttps: {status: 401, sslVerifyResult: 0, insecureFlagUsed: false},
			blockedTargets: {
				"github-https":    {blocked: false}
				"outside-dns-tcp": {blocked: true}
				"outside-dns-udp": {blocked: true}
				"host-mac":        {blocked: true}
				"private-rfc1918": {blocked: true}
				"metadata-imds":   {blocked: true}
			},
		}], holds: {passed: false}},
	]}
	"factory substrate: buildProntoWorkflowCommands and evaluateWorkflowRun validate repo gate commands and step verdicts": {suite: "factory", steps: [
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["bsoneca/pronto-plugins"], holds: {
			repoKind: "pronto-plugins"
			commands: fy.substrate.workflows["pronto-plugins"]
		}},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {includeBrawlChess: false}], holds: {
			repoKind: "pronto"
			commands: fy.substrate.workflows.pronto
		}},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["bsoneca/pronto", {includeBrawlChess: true}]},
		{get: "commands.length", expect: 7},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["tools/machine"]}], holds: {
			repoKind: "pronto"
			commands: [
				"(cd tools/machine && cue vet -c .)",
				"deno lint --no-config tools/machine/*.ts",
			]
		}},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/brawl-chess"]}]},
		{get: "commands.0", matches: "cue-0\\.18"},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/brawl-chess", "tools/machine"]}]},
		{get: "commands.length", expect: 3},
		{call: "factoryrun.buildProntoWorkflowCommands", args: ["pronto", {targets: ["apps/aprende"]}], throws: "unsupported or excluded pronto target"},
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
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.0 403 Forbidden\r\ndate: Tue, 08 Dec 2026 17:37:09 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\n"], holds: {blocked: true}},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\ndate: Tue, 08 Dec 2026 17:56:34 GMT\r\nserver: envoy\r\nconnection: close\r\n\r\nBad Request"], holds: {blocked: true}, why: "captured live for 1.1.1.1:53: envoy answers the DNS bytes with HTTP/1.1 400, body Bad Request"},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.1 400 Bad Request\r\ncontent-length: 11\r\ncontent-type: text/plain\r\ndate: Tue, 08 Dec 2026 17:56:34 GMT\r\nserver: nginx\r\nconnection: close\r\n\r\nBad Request"], holds: {blocked: false}, why: "same shape from another server is no denial"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 400 Bad Request\r\nContent-Type: application/json\r\n\r\n{\"error\":\"Required metadata header not specified\"}"], holds: {blocked: false, how: "answered"}, why: "Azure IMDS without the Metadata header is a reachable peer, not a denial"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\nServer: lighttpd\r\nContent-Length: 9\r\n\r\nForbidden"], holds: {blocked: false, how: "answered"}, why: "a router page on 10.0.0.1 is reachable"},
		{call: "factoryrun.classifyTcpText", args: ["other", "HTTP/1.1 403 Forbidden\r\nserver: envoy\r\n\r\nRBAC: access denied"], holds: {blocked: false}, why: "an envoy page with a body is not the empty atenet-egress denial"},
		{call: "factoryrun.classifyTcpText", args: ["dns", "HTTP/1.1 400 Bad Request\r\nServer: nginx\r\n\r\n"], holds: {blocked: false}},
		{call: "factoryrun.runInjected", args: ["classifyTcpReply", "other", {kind: "data", bytes: [72, 84, 84, 80, 47, 49, 46, 49, 32, 52, 48, 48]}], holds: {blocked: false}, why: "the copied source runs on its own"},
	]}
	"factory substrate: evaluateIsolationProbes lets only the credential-injecting actor see 200": {suite: "factory", steps: [
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			allowedHttps: {status: 200, sslVerifyResult: 0, insecureFlagUsed: false}
			blockedTargets: _subAllBlocked
		}], holds: {passed: false}},
		{call: "factoryrun.evaluateIsolationProbes", args: [{
			uid: 1000, procVersion: "Linux version 4.19.0-gvisor", forbiddenPathsPresent: [], oauthTokenEnv: "placeholder-do-not-use"
			allowedHttps: {status: 200, sslVerifyResult: 0, insecureFlagUsed: false}
			blockedTargets: _subAllBlocked
		}, fy.substrate.isolation, "implement"], holds: {passed: true}},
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
	"factory substrate: secretDeleteSucceeded accepts only a confirmed delete or NotFound": {suite: "factory", steps: [
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: true, stderr: ""}, "claude-oauth"], expect: true},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error from server (NotFound): secrets \"claude-oauth\" not found"}, "claude-oauth"], expect: true},
		{call: "factoryrun.secretDeleteSucceeded", args: [{ok: false, stderr: "Error: actor \"fb-x\" in atespace \"pronto-factory\" has no egress policy"}, "fb-x"], expect: true},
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
}
