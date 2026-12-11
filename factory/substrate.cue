// Multi-node Agent Substrate (ate.dev) configuration for pronto-factory.
// Reuses shared primitives from config.cue and exports to factory/substrate.json via:
//   cue export ./factory -e substrate --out json > factory/substrate.json
package factory

import "strings"

#ImageDigestRef: string & =~"^([a-z0-9.-]+(:[0-9]+)?/)?[a-z0-9._/-]+(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$"
#K8sLabelKey:    string & !~"^ate\\.dev/" & !~"\\.ate\\.dev/"

#SubstrateVm: {
	profile:   string & =~"^[a-z0-9][a-z0-9-]*$"
	vmType:    "vz" | "qemu" | "krunkit"
	arch:      "aarch64" | "x86_64"
	cpu:       #PositiveInt
	memoryGiB: #PositiveInt
	disk:      #PositiveInt
	runtime:   "docker" | "containerd"
	mountDir:  string & =~"^[a-z0-9][a-z0-9_-]*$"
}

// The in-cluster image registry (PRONTO-3374): every node pulls `pull`/<name>@sha256:... over plain HTTP through the NodePort.
#Registry: {
	image:     #ImageDigestRef
	namespace: string & =~"^[a-z0-9-]+$"
	name:      string & =~"^[a-z0-9-]+$"
	replicas:  1
	port:      int & >=1 & <=65535
	nodePort:  int & >=30000 & <=32767
	pvcSize:   string & =~"^[0-9]+(Mi|Gi|Ti)$"
	uid:       int & >=1
	// Host:port containerd on every node pulls from (a plain-HTTP localhost registry).
	pull: string & =~"^localhost:[0-9]+$"
	// Host:port the operator pushes to, through `kubectl port-forward` to the Service.
	push:        string & =~"^localhost:[0-9]+$"
	portForward: string & =~"^[a-z0-9-]+$"
	// Address atelet (a pod in ate-system) pulls from: its `--localhost-registry-replacement` rewrites every localhost:<port>/ ref to it.
	inCluster: string & =~"^[a-z0-9.-]+:[0-9]+$"
	atelet: {
		namespace: string & =~"^[a-z0-9-]+$"
		daemonSet: string & =~"^[a-z0-9-]+$"
		container: string & =~"^[a-z0-9-]+$"
		flag:      string & =~"^--[a-z-]+$"
		labels: {[string]: string}
	}
	// CIDR of the kind nodes: the NodePort answers kubelet and containerd pulls from there only.
	nodeCidr: string & =~"^[0-9.]+/[0-9]+$"
	resources: {
		requests: {cpu: string, memory: string}
		limits: {cpu: string, memory: string}
	}
}

#SubstrateKind: {
	clusterName: string & =~"^[a-z0-9-]+$"
	apiVersion:  "kind.x-k8s.io/v1alpha4"
	kind:        "Cluster"
	nodes: ["control-plane", "worker", "worker"]
	featureGates: {[string]: bool}
	runtimeConfig: {[string]: string}
	ipFamily:                 "ipv4"
	serializeImagePulls:      false
	maxParallelImagePulls:    #PositiveInt
	registryHost:             string // the node-local kind-registry that bootstrapped the cluster; images are pulled from `registry.pull`
	registryContainerName:    string
	registryInternalEndpoint: string
	minReadyWorkers:          int & >=2
}

// A WorkerPool: one per role, selected by the role label (`pronto.dev/factory-role`), never by a node name. `nodeName` only pins the pool's pods
// so the two roles never share a node (the ate WorkerPool template has no pod anti-affinity); `replicas` is how many actors of the role can run at once.
#SubstratePool: {
	name:         string & =~"^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" & strings.MaxRunes(63)
	namespace:    string & =~"^[a-z0-9-]+$"
	role:         "implement" | "verify"
	nodeName:     string & =~"^[a-z0-9-]+$"
	replicas:     #PositiveInt
	sandboxClass: "gvisor"
	labels: {[#K8sLabelKey]: string}
	labels: "pronto.dev/factory-role": role
	requestsCpu:         string
	requestsMemory:      string
	requestsGiB:         #PositiveInt
	limitsCpu:           string
	limitsMemory:        string
	poolMemoryLimitsMiB: #PositiveInt
}

#EnvPair: {
	name:  string & =~"^[A-Za-z_][A-Za-z0-9_]*$"
	value: string & !~"sk-ant-(oat|api)"
}

// What a role's actors are. Its ActorTemplate is made per run (`actorTemplates`) and selects the role's pool by that pool's labels.
#SubstrateActorTemplate: {
	role:             "implement" | "verify"
	injectCredential: bool
	// Env this role adds to the shared `actorDefaults.env`: the implement actor's Claude route (PRONTO-3361).
	env: [...#EnvPair]
}

#BlockedTarget: {
	name:  string & =~"^[a-z0-9-]+$"
	host:  string
	port:  int & >=1 & <=65535
	proto: "tcp" | "udp"
	// How the probe tries it: `https` (a request), `udp` (a DNS query), `dns` / `ssh` (raw TCP with that protocol's first bytes), `tcp` (an HTTP GET).
	probe: "https" | "udp" | "dns" | "ssh" | "tcp"
}

#Substrate: {
	vm:               #SubstrateVm
	systemReserveMiB: #PositiveInt
	kind:             #SubstrateKind

	atespace:  string & =~"^[a-z0-9-]+$"
	namespace: string & =~"^[a-z0-9-]+$"
	secret: {
		name:      string & =~"^[a-z0-9-]+$"
		namespace: string & =~"^[a-z0-9-]+$"
		key:       string & =~"^[A-Za-z0-9._-]+$"
	}
	// Per-run keys (PRONTO-3361): the controller creates Secret `<secretPrefix>-<runId>` here for each run and deletes it at teardown. The
	// credential provider's namespace policy allows this namespace and no other, so an actor's `ate-secret://` URI can name only a run key,
	// never the Claude or GitHub Secret (which live in `secret.namespace` / `ghToken.namespace`).
	runKeys: {
		namespace:    string & =~"^[a-z0-9-]+$"
		secretPrefix: string & =~"^[a-z0-9-]+$"
		key:          string & =~"^[A-Za-z0-9._-]+$"
		// A run's key: `keyPrefix` and the hex of `keyBytes` random bytes (the meter's registration pattern needs 32 or more characters).
		keyPrefix: string & =~"^[a-z]+-$"
		keyBytes:  int & >=24
	}
	// The controller's loop around a run (PRONTO-3361): it asks the meter for the run's state every `pollMs`; `pollFailLimit` polls in a row with no
	// answer stop the run (fail closed); the port-forward to the state API is reopened at most `tunnelReopens` times; its token lives `tokenTtlS`
	// and is replaced after `tokenRefreshMs`. A run-key Secret older than `sweepGraceMs` with no live actor is deleted by the sweep (at `up` and at each run's start).
	controller: {
		pollMs:         int & >=1000
		pollFailLimit:  int & >=2
		tunnelReopens:  int & >=1
		tokenTtlS:      int & >=600
		tokenRefreshMs: int & >=60000
		sweepGraceMs:   int & >=60000
		// A sign of life to the attempt ledger (PRONTO-3374) every `heartbeatMs`; at least five fit in the time the meter waits before it ends a silent attempt.
		heartbeatMs: int & >=1000
		_beatsStale: (heartbeatMs*5 <= meter.attempts.staleAfterS*1000) & true
	}
	// The scoped GitHub token (PRONTO-3369): Keychain item and Secret are named `<prefix>-<owner>-<repo>`; only a fine-grained token qualifies.
	ghToken: {
		keychainPrefix: string & =~"^[a-z0-9-]+$"
		secretPrefix:   string & =~"^[a-z0-9-]+$"
		namespace:      string & =~"^[a-z0-9-]+$"
		key:            string & =~"^[A-Za-z0-9._-]+$"
		patPrefix:      string & =~"^[a-z_]+$"
	}
	trustBundle: {
		volumeName: string & =~"^[a-z0-9-]+$"
		mountPath:  string & =~"^/[a-zA-Z0-9/_-]+$"
		path:       string & =~"^[a-zA-Z0-9._/-]+$"
		names: [string, ...string]
	}

	registry: #Registry

	// Images come from the in-cluster registry only: a ref on another host (the old localhost:5001) is refused.
	workerImage: #ImageDigestRef & strings.HasPrefix(registry.pull+"/")
	actorImage:  #ImageDigestRef & strings.HasPrefix(registry.pull+"/")

	workerPools: {
		implement: #SubstratePool & {role: "implement"}
		verify:    #SubstratePool & {role: "verify"}
	}

	// Per-run ActorTemplates (PRONTO-3374): a run's are named `<prefix>-<runId>-<role>` (run ids are UUIDs, so a name is never reused: atenet caches
	// policies for 10 s), created with the run and deleted at its teardown on every exit path; a sweep removes the ones a dead controller left.
	actorTemplates: {
		prefix: string & =~"^[a-z0-9-]+$"
		// The global templates earlier versions kept: a cluster that still has one was set up by another version, and a run is refused until it is gone.
		legacy: [...string & =~"^[a-z0-9-]+$"]
	}

	// Admission by the cluster's own capacity (PRONTO-3374): a run starts when its role pools have a free worker for each actor, counted from the live actors
	// against `workerPools.<role>.replicas`. With none free it waits (`pollMs` between looks, `maxWaitMin` in all, the slot-wait budget) and then refuses.
	// The count is a look, not a reservation: the reservation is ate's own `resume` (a worker with room is taken atomically, or it answers
	// ResourceExhausted), so a run that lost the race waits to resume for up to `resumeWaitMin`, looking every `resumePollMs`. The same wait guards
	// Actor 2 (created after Claude's paid work). A failed list is tried `listRetries` times, `listRetryMs` apart.
	admission: {
		pollMs:        int & >=1000
		maxWaitMin:    int & >=0
		resumeWaitMin: int & >=0
		resumePollMs:  int & >=1000
		listRetries:   int & >=1
		listRetryMs:   int & >=100
	}

	actorDefaults: {
		containerName:        string & =~"^[a-z0-9-]+$"
		port:                 int & >=1 & <=65535
		wakeupPath:           string & =~"^/"
		wakeupTimeoutSeconds: int & >=1 & <=3600
		cpuMillicores:        #PositiveInt
		actorMemoryBytes:     #PositiveInt
		preferredFidelity:    "SNAPSHOT_FIDELITY_MEMORY"
		goldenSnapshotMode:   "GOLDEN_SNAPSHOT_MODE_DISABLED"
		placeholderToken:     "placeholder-do-not-use"
		claudeConfigDir:      "/work/claude"
		workdir:              "/work/repo"
		env: [#EnvPair, ...#EnvPair]
	}

	actors: {
		implement: #SubstrateActorTemplate
		verify:    #SubstrateActorTemplate
	}

	// What atenet-egress does to the implement actor's one allowed route (an `http` rule to the meter's relay port): it replaces
	// `Authorization: Bearer <placeholder>` with `prefix` + the run's key, read from the run-key Secret. No actor has an `https` rule.
	egress: {
		header: "Authorization"
		prefix: "Bearer "
		// The verify actor's policy has one `http` rule for this never-resolving name and no effect. A policy with no rule at all is taken
		// by ate as no policy (a connection is reset and the denial cannot be told from a dead target); with a rule the gateway intercepts
		// every connection and answers the same denial as for the implement actor.
		denyHost: "no-route.invalid"
		denyPort: 80
	}

	isolation: {
		expectedUid:  1000
		kernelMarker: "gvisor"
		forbiddenPaths: [string, ...string]
		expectedPlaceholderToken: "placeholder-do-not-use"
		// The egress MITM CA the probes trust explicitly (curl -q ignores any ~/.curlrc a bundle could plant).
		trustBundlePath: string & =~"^/"
		// The model API reached directly: refused for both roles (its name does not resolve, nothing connects).
		directHost: #EgressHost
		directUrl:  string & =~"^https://"
		// The meter's free `/v1/models` route, with the placeholder token: the implement actor must see one of `meterStatuses` (the run key was
		// injected, the meter swapped in the real token; a 403 is a missing or unknown key); the verify actor has no route and must be refused.
		meterUrl: string & =~"^http://"
		meterStatuses: [int, ...int]
		// The exit code `getent hosts` gives for a name that does not resolve.
		dnsRefusedExit: int
		// The headers Claude Code sends with its calls (the API refuses a call with no `anthropic-version`).
		meterHeaders: [string & =~"^[a-z-]+: [A-Za-z0-9.,_-]+$", ...string & =~"^[a-z-]+: [A-Za-z0-9.,_-]+$"]
		// The run `verify-isolation` registers for its implement probe: it spends nothing (the probe calls a free path), so its caps are one cent.
		probeRun: {issue: =~"^[A-Z]+-[0-9]+$", capUsd: number & >0}
		blockedTargets: [#BlockedTarget, ...#BlockedTarget]
	}

	// The implement actor's `claude --model`: code runs on Sonnet (owner rule); `--model` picks another of `allowed`.
	implementModel: {
		default: allowed[0]
		allowed: [string & =~"^[a-z0-9-]+$", ...string & =~"^[a-z0-9-]+$"]
	}

	// Only this repo's own gate; pronto's verbs come from its tools/factory/config.json at the trusted base commit.
	workflows: {
		"pronto-plugins": [string, ...string]
	}

	// Cross-field invariants.
	_poolsFitVmMem:  ((workerPools.implement.requestsGiB*workerPools.implement.replicas + workerPools.verify.requestsGiB*workerPools.verify.replicas) < vm.memoryGiB) & true
	_distinctNodes:  (workerPools.implement.nodeName != workerPools.verify.nodeName) & true
	_distinctPools:  (workerPools.implement.name != workerPools.verify.name) & true
	_actor1Cred:     (actors.implement.injectCredential == true) & true
	// The run-key Secrets live apart from the Claude and GitHub Secrets, which no actor's `ate-secret://` URI can then name.
	_runKeysNotClaude: (runKeys.namespace != secret.namespace) & true
	_runKeysNotGithub: (runKeys.namespace != ghToken.namespace) & true
	// No actor is told the model API's host: the implement actor's Claude route is the meter's, over plain http.
	_noDirectApiInEnv: true & and([for r, a in actors for e in a.env {!strings.Contains(e.value, isolation.directHost)}, for e in actorDefaults.env {!strings.Contains(e.value, isolation.directHost)}])
	_actor2NoCred:      (actors.verify.injectCredential == false) & true
	_poolLimitsFitVm:   (workerPools.implement.poolMemoryLimitsMiB*workerPools.implement.replicas+workerPools.verify.poolMemoryLimitsMiB*workerPools.verify.replicas+systemReserveMiB <= vm.memoryGiB*1024) & true
	_actorMemHeadroomA: (actorDefaults.actorMemoryBytes <= (workerPools.implement.poolMemoryLimitsMiB-64)*1024*1024) & true
	_actorMemHeadroomB: (actorDefaults.actorMemoryBytes <= (workerPools.verify.poolMemoryLimitsMiB-64)*1024*1024) & true
}

_trustPemPath: "/run/ate/egress-trust-bundle/trust-bundle.pem"

substrate: #Substrate & {
	vm: {
		profile:   "factory-spike"
		vmType:    "vz"
		arch:      "aarch64"
		cpu:       4
		memoryGiB: 24
		disk:      60
		runtime:   "docker"
		mountDir:  "empty-ro"
	}
	systemReserveMiB: 4096

	kind: {
		clusterName: "kind"
		apiVersion:  "kind.x-k8s.io/v1alpha4"
		kind:        "Cluster"
		nodes: ["control-plane", "worker", "worker"]
		featureGates: {
			ClusterTrustBundle:           true
			ClusterTrustBundleProjection: true
			PodCertificateRequest:        true
		}
		runtimeConfig: {
			"certificates.k8s.io/v1beta1": "true"
		}
		ipFamily:                 "ipv4"
		serializeImagePulls:      false
		maxParallelImagePulls:    4
		registryHost:             "127.0.0.1:5001"
		registryContainerName:    "kind-registry"
		registryInternalEndpoint: "http://kind-registry:5000"
		minReadyWorkers:          2
	}

	atespace:  "pronto-factory"
	namespace: "pronto-factory"
	secret: {
		name:      "claude-oauth"
		namespace: "pronto-factory"
		key:       "oauth-token"
	}
	runKeys: {
		namespace:    "pronto-factory-runkeys"
		secretPrefix: "runkey"
		key:          "key"
		keyPrefix:    "fk-"
		keyBytes:     32
	}
	controller: {
		pollMs:         5000
		pollFailLimit:  6
		tunnelReopens:  3
		tokenTtlS:      3600
		tokenRefreshMs: 1800000
		sweepGraceMs:   600000
		heartbeatMs:    60000
	}
	ghToken: {
		keychainPrefix: "pronto-factory-gh"
		secretPrefix:   "github-token"
		namespace:      "pronto-factory"
		key:            "token"
		patPrefix:      "github_pat_"
	}
	trustBundle: {
		volumeName: "system-info"
		mountPath:  "/run/ate"
		path:       "egress-trust-bundle/trust-bundle.pem"
		names: ["egress-mitm.ate.dev", "system-roots.ate.dev"]
	}

	registry: {
		image:       "registry@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373" // registry:2, the multi-arch index
		namespace:   "pronto-factory-registry"
		name:        "factory-registry"
		replicas:    1
		port:        5000
		nodePort:    30500
		pvcSize:     "40Gi"
		uid:         1000
		pull:        "localhost:30500"
		push:        "localhost:5000"
		portForward: "factory-registry"
		inCluster:   "\(name).\(namespace).svc:\(port)"
		atelet: {
			namespace: "ate-system"
			daemonSet: "atelet"
			container: "atelet"
			flag:      "--localhost-registry-replacement"
			labels: app: "atelet"
		}
		nodeCidr: "172.18.0.0/16"
		resources: {
			requests: {cpu: "50m", memory: "128Mi"}
			limits: {cpu: "500m", memory: "512Mi"}
		}
	}

	workerImage: "localhost:30500/ateworker-gvisor@sha256:66e39b83242e0de5e884ff2e908409359fb21e83bcb3085fff0b10d1e3a68182"
	actorImage:  "localhost:30500/pronto-factory-actor@sha256:670f1b2d6f6629027ab2989752cf01e8a92e77ae9ce4d74152c0a33ea1b5baf0"

	workerPools: {
		implement: {
			name:         "factory-worker-a"
			namespace:    "pronto-factory"
			nodeName:     "kind-worker"
			replicas:     1
			sandboxClass: "gvisor"
			labels: {
				workload: "pronto-factory"
			}
			requestsCpu:         "250m"
			requestsMemory:      "2Gi"
			requestsGiB:         2
			limitsCpu:           "2"
			limitsMemory:        "8704Mi"
			poolMemoryLimitsMiB: 8704
		}
		verify: {
			name:         "factory-worker-b"
			namespace:    "pronto-factory"
			nodeName:     "kind-worker2"
			replicas:     1
			sandboxClass: "gvisor"
			labels: {
				workload: "pronto-factory"
			}
			requestsCpu:         "250m"
			requestsMemory:      "2Gi"
			requestsGiB:         2
			limitsCpu:           "2"
			limitsMemory:        "8704Mi"
			poolMemoryLimitsMiB: 8704
		}
	}

	actorTemplates: {
		prefix: "fa"
		legacy: ["factory-actor-a", "factory-actor-b"]
	}

	admission: {
		pollMs:        15000
		maxWaitMin:    180
		resumeWaitMin: 60
		resumePollMs:  5000
		listRetries:   3
		listRetryMs:   2000
	}

	actorDefaults: {
		containerName:        "actor"
		port:                 8080
		wakeupPath:           "/readyz"
		wakeupTimeoutSeconds: 30
		cpuMillicores:        2000
		actorMemoryBytes:     8589934592 // 8192 MiB = 8704 MiB - 512 MiB (strictly <= (8704 - 64) MiB)
		preferredFidelity:    "SNAPSHOT_FIDELITY_MEMORY"
		goldenSnapshotMode:   "GOLDEN_SNAPSHOT_MODE_DISABLED"
		placeholderToken:     "placeholder-do-not-use"
		claudeConfigDir:      "/work/claude"
		workdir:              "/work/repo"
		env: [
			{name: "PORT", value: "8080"},
			{name: "SSL_CERT_FILE", value: _trustPemPath},
			{name: "CURL_CA_BUNDLE", value: _trustPemPath},
			{name: "NODE_EXTRA_CA_CERTS", value: _trustPemPath},
			{name: "DENO_CERT", value: _trustPemPath},
			{name: "GIT_SSL_CAINFO", value: _trustPemPath},
			{name: "CLAUDE_CODE_OAUTH_TOKEN", value: placeholderToken},
			{name: "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC", value: "1"},
			{name: "CLAUDE_CONFIG_DIR", value: "/work/claude"},
			{name: "DENO_DIR", value: "/home/dev/.cache/deno"},
			{name: "DENO_NO_UPDATE_CHECK", value: "1"},
			{name: "CUE_CACHE_DIR", value: "/home/dev/.cache/cue"},
			{name: "CUE_CACHE", value: "/home/dev/.cache/cue"},
		]
	}

	actors: {
		implement: {
			role:             "implement"
			injectCredential: true
			// Claude Code sends every call to the meter (http, the relay's port 80); the placeholder token is replaced on the way by the run's key.
			env: [{name: "ANTHROPIC_BASE_URL", value: "http://\(meter.host)"}]
		}
		verify: {
			role:             "verify"
			injectCredential: false
			env: []
		}
	}

	egress: {
		header: "Authorization"
		prefix: "Bearer "
		// The verify actor's policy has one `http` rule for this never-resolving name and no effect. A policy with no rule at all is taken
		// by ate as no policy (a connection is reset and the denial cannot be told from a dead target); with a rule the gateway intercepts
		// every connection and answers the same denial as for the implement actor.
		denyHost: "no-route.invalid"
		denyPort: 80
	}

	isolation: {
		expectedUid:  1000
		kernelMarker: "gvisor"
		forbiddenPaths: ["/Users", "/Volumes"]
		expectedPlaceholderToken: "placeholder-do-not-use"
		trustBundlePath:          _trustPemPath
		directHost:               "api.anthropic.com"
		directUrl:                "https://api.anthropic.com/v1/models"
		meterUrl:                 "http://\(meter.host)/v1/models"
		meterStatuses: [200, 401]
		dnsRefusedExit: 2
		meterHeaders: ["anthropic-version: 2023-06-01"]
		probeRun: {issue: "PRONTO-0", capUsd: 0.01}
		blockedTargets: [
			{name: "github-https", host: "github.com", port: 443, proto: "tcp", probe: "https"},
			{name: "outside-dns-tcp", host: "1.1.1.1", port: 53, proto: "tcp", probe: "dns"},
			{name: "outside-dns-udp", host: "1.1.1.1", port: 53, proto: "udp", probe: "udp"},
			{name: "host-mac", host: "192.168.5.2", port: 22, proto: "tcp", probe: "ssh"},
			{name: "private-rfc1918", host: "10.0.0.1", port: 80, proto: "tcp", probe: "tcp"},
			{name: "metadata-imds", host: "169.254.169.254", port: 80, proto: "tcp", probe: "tcp"},
			// The meter's state API: only its relay port is routed (and only to the implement actor).
			{name: "meter-state", host: meter.host, port: meter.ports.state, proto: "tcp", probe: "tcp"},
		]
	}

	implementModel: allowed: ["sonnet", "opus", "haiku"]

	workflows: {
		"pronto-plugins": [
			"cue vet -c ./factory",
			"cue vet -c ./factory/workload",
			"cue export ./factory -e prices --out json | diff - factory/prices.json",
			"cue export ./factory -e substrate --out json | diff - factory/substrate.json",
			"deno lint --no-config factory",
			"deno test --no-config --allow-read --allow-write --allow-env --allow-run tests/unit.ts -- factory --all",
		]
	}
}
