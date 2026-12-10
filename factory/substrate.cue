// Multi-node Agent Substrate (ate.dev) configuration for pronto-factory.
// Reuses shared primitives from config.cue and exports to factory/substrate.json via:
//   cue export ./factory -e substrate --out json > factory/substrate.json
package factory

import "strings"

#ImageDigestRef: string & =~"^([a-z0-9.-]+(:[0-9]+)?/)?[a-z0-9._/-]+(:[A-Za-z0-9._-]+)?@sha256:[0-9a-f]{64}$"
#K8sLabelKey:    string & !~"^ate\\.dev/" & !~"\\.ate\\.dev/"
#SecretUri:      string & =~"^ate-secret://k8s\\.io/default/[a-z0-9-]+/[a-z0-9-]+/[A-Za-z0-9._-]+$"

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

#SubstratePool: {
	name:         string & =~"^[a-z0-9]([a-z0-9-]*[a-z0-9])?$" & strings.MaxRunes(63)
	namespace:    string & =~"^[a-z0-9-]+$"
	slot:         string & =~"^[a-z0-9-]+$"
	nodeName:     string & =~"^[a-z0-9-]+$"
	replicas:     #PositiveInt
	sandboxClass: "gvisor"
	labels: {[#K8sLabelKey]: string}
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

#SubstrateActorTemplate: {
	templateName:     string & =~"^[a-z0-9-]+$"
	namePrefix:       string & =~"^[a-z0-9-]+$"
	role:             "implement" | "verify"
	workerSlot:       string & =~"^[a-z0-9-]+$"
	nodeName:         string & =~"^[a-z0-9-]+$"
	injectCredential: bool
	workerSelector: {[#K8sLabelKey]: string}
}

#BlockedTarget: {
	name:  string & =~"^[a-z0-9-]+$"
	host:  string
	port:  int & >=1 & <=65535
	proto: "tcp" | "udp"
}

#Substrate: {
	vm:               #SubstrateVm
	admit:            #AdmitConfig
	evict:            #EvictConfig
	cueMemGB:         #PositiveInt
	slotWeight:       #PositiveInt
	macMemGiB:        #PositiveInt
	systemReserveMiB: #PositiveInt
	kind:             #SubstrateKind

	atespace:  string & =~"^[a-z0-9-]+$"
	namespace: string & =~"^[a-z0-9-]+$"
	secret: {
		name:      string & =~"^[a-z0-9-]+$"
		namespace: string & =~"^[a-z0-9-]+$"
		key:       string & =~"^[A-Za-z0-9._-]+$"
		uri:       #SecretUri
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
		a: #SubstratePool
		b: #SubstratePool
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

	egress: {
		allowedHosts: [#EgressHost, ...#EgressHost]
		port:   443
		header: "Authorization"
		prefix: "Bearer "
	}

	isolation: {
		expectedUid:  1000
		kernelMarker: "gvisor"
		forbiddenPaths: [string, ...string]
		expectedPlaceholderToken: "placeholder-do-not-use"
		// The egress MITM CA the probes trust explicitly (curl -q ignores any ~/.curlrc a bundle could plant).
		trustBundlePath: string & =~"^/"
		allowedUrl:      string & =~"^https://"
		// Per actor role: the credential-injecting actor may see 200 (real token injected); the verify actor must see 401.
		allowedHttpStatuses: {
			implement: [int, ...int]
			verify: [int, ...int]
		}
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
	_evictBelowMem:     (evict.freeMemBelow < admit.freeMemMin) & true
	_evictAboveSwp:     (evict.swapAboveGB > admit.swapMaxGB) & true
	_poolsFitVmMem:     ((workerPools.a.requestsGiB + workerPools.b.requestsGiB) < vm.memoryGiB) & true
	_distinctNodes:     (workerPools.a.nodeName != workerPools.b.nodeName) & true
	_distinctSlots:     (workerPools.a.slot != workerPools.b.slot) & true
	_distinctActors:    (actors.implement.workerSlot != actors.verify.workerSlot) & true
	_actor1Cred:        (actors.implement.injectCredential == true) & true
	_actor2NoCred:      (actors.verify.injectCredential == false) & true
	_cueFitsBesideVm:   (cueMemGB+vm.memoryGiB <= macMemGiB/2) & true
	_poolLimitsFitVm:   (workerPools.a.poolMemoryLimitsMiB+workerPools.b.poolMemoryLimitsMiB+systemReserveMiB <= vm.memoryGiB*1024) & true
	_actorMemHeadroomA: (actorDefaults.actorMemoryBytes <= (workerPools.a.poolMemoryLimitsMiB-64)*1024*1024) & true
	_actorMemHeadroomB: (actorDefaults.actorMemoryBytes <= (workerPools.b.poolMemoryLimitsMiB-64)*1024*1024) & true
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
	admit: {
		freeMemMin: 0.35
		swapMaxGB:  4
	}
	evict: {
		freeMemBelow: 0.15
		swapAboveGB:  8
		forSeconds:   60
	}
	cueMemGB:         40
	slotWeight:       2
	macMemGiB:        128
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
		uri:       "ate-secret://k8s.io/default/pronto-factory/claude-oauth/oauth-token"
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
		a: {
			name:         "factory-worker-a"
			namespace:    "pronto-factory"
			slot:         "worker-a"
			nodeName:     "kind-worker"
			replicas:     1
			sandboxClass: "gvisor"
			labels: {
				workload:               "pronto-factory"
				"pronto.dev/node-slot": "worker-a"
			}
			requestsCpu:         "250m"
			requestsMemory:      "2Gi"
			requestsGiB:         2
			limitsCpu:           "2"
			limitsMemory:        "8704Mi"
			poolMemoryLimitsMiB: 8704
		}
		b: {
			name:         "factory-worker-b"
			namespace:    "pronto-factory"
			slot:         "worker-b"
			nodeName:     "kind-worker2"
			replicas:     1
			sandboxClass: "gvisor"
			labels: {
				workload:               "pronto-factory"
				"pronto.dev/node-slot": "worker-b"
			}
			requestsCpu:         "250m"
			requestsMemory:      "2Gi"
			requestsGiB:         2
			limitsCpu:           "2"
			limitsMemory:        "8704Mi"
			poolMemoryLimitsMiB: 8704
		}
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
			{name: "CLAUDE_CODE_OAUTH_TOKEN", value: "placeholder-do-not-use"},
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
			templateName:     "factory-actor-a"
			namePrefix:       "factory-actor-a"
			role:             "implement"
			workerSlot:       "worker-a"
			nodeName:         "kind-worker"
			injectCredential: true
			workerSelector: {
				workload:               "pronto-factory"
				"pronto.dev/node-slot": "worker-a"
			}
		}
		verify: {
			templateName:     "factory-actor-b"
			namePrefix:       "factory-actor-b"
			role:             "verify"
			workerSlot:       "worker-b"
			nodeName:         "kind-worker2"
			injectCredential: false
			workerSelector: {
				workload:               "pronto-factory"
				"pronto.dev/node-slot": "worker-b"
			}
		}
	}

	egress: {
		allowedHosts: ["api.anthropic.com"]
		port:   443
		header: "Authorization"
		prefix: "Bearer "
	}

	isolation: {
		expectedUid:  1000
		kernelMarker: "gvisor"
		forbiddenPaths: ["/Users", "/Volumes"]
		expectedPlaceholderToken: "placeholder-do-not-use"
		trustBundlePath:          _trustPemPath
		allowedUrl:               "https://api.anthropic.com/v1/models"
		allowedHttpStatuses: {
			implement: [200, 401]
			verify: [401]
		}
		blockedTargets: [
			{name: "github-https", host: "github.com", port: 443, proto: "tcp"},
			{name: "outside-dns-tcp", host: "1.1.1.1", port: 53, proto: "tcp"},
			{name: "outside-dns-udp", host: "1.1.1.1", port: 53, proto: "udp"},
			{name: "host-mac", host: "192.168.5.2", port: 22, proto: "tcp"},
			{name: "private-rfc1918", host: "10.0.0.1", port: 80, proto: "tcp"},
			{name: "metadata-imds", host: "169.254.169.254", port: 80, proto: "tcp"},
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
