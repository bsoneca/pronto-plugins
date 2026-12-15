// Multi-node Agent Substrate (ate.dev) configuration for pronto-factory.
// Reuses shared primitives from config.cue and exports to factory/substrate.json via:
//   cue export ./factory -e substrate --out json > factory/substrate.json
package factory

import (
	"list"
	"strings"
)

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
	// Garbage collection (PRONTO-3631; factory/registry.js, `pronto-factory substrate registry-gc`). `keepRecentH`: a revision pushed within these hours
	// is kept whatever names it. `minFreeGiB`: `substrate up` and an attempt's admission collect below this free space on the VM, and refuse if still short.
	// `args` run in the registry pod; never `-m`/`--delete-untagged` (also as `-dm`, `--delete-untagged=true`): every child manifest of an OCI index is
	// untagged, so it deletes the layers of every pinned index (2026-12-12).
	gc: {
		keepRecentH: int & >=1
		minFreeGiB:  int & >=1
		args: [...(string & !~"^(--delete-untagged(=.*)?|-[a-zA-Z]*m[a-zA-Z]*(=.*)?)$")]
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

// A `--model` that runs on the owner's Mac rather than on Anthropic (PRONTO-3671): what the meter relays it to is
// `meter.relay.local`, and its own `claude` command and template env come from here. `upstream` names the meter's route
// for the run ("local": registered as such at `POST /v1/runs`, so the run never reaches the Claude token).
#LocalModel: {
	upstream:           "local"
	// The tools `claude --tools` allows, comma-joined: a ~35B local model loses track under Claude Code's whole list.
	tools:              [string & =~"^[A-Za-z]+$", ...string]
	// Appended to the system prompt (`claude --append-system-prompt`): the working folder and how to run the checks.
	appendSystemPrompt: string & !~"\n\n\n"
	timeoutMin:         int & >0
	env:                [...#EnvPair]
}

#RbacRule: {
	apiGroups: [...string]
	resources: [...string]
	resourceNames?: [...string]
	verbs: [...string]
}

#ResourceLimits: {
	requests: {cpu: string, memory: string}
	limits: {cpu: string, memory: string}
}

// The controller as a Job (PRONTO-3374): `substrate run` in the cluster it drives, one Job per issue.
#ControllerJob: {
	// Pushed to the in-cluster registry (factory/README.md, "Controller image"); rebuild and re-pin when a file the Dockerfile COPYs changes.
	image: #ImageDigestRef
	// The content hash of what the Dockerfile COPYs (factory/imagehash.ts: the Dockerfile and each file it copies, with the baked substrate.json's own `image` and `sourceHash` left out),
	// as of the build that `image` is. It is also the image's label `pronto.factory.source-hash`. A unit case fails when the checkout's hash differs from it, and `submit` refuses:
	// the pinned image must be the checkout's code. Re-pin (build, push, set `image` and `sourceHash`) whenever a baked file changes.
	sourceHash: string & =~"^[0-9a-f]{64}$"
	// The Job is `<namePrefix>-<key lowercased>`: one name per issue, so a second submit for the same issue is refused by the API (AlreadyExists) on top of the meter's run lock.
	namePrefix:     string & =~"^[a-z0-9-]+$"
	serviceAccount: string & =~"^[a-z0-9-]+$"
	// The value of the `pronto.dev/factory-role` label the meter's NetworkPolicy admits to the state port.
	role:                    "controller"
	ttlSecondsAfterFinished: int & >=60
	backoffLimit:            0
	// A hung controller is ended by the Job controller (its pod gets SIGTERM, then SIGKILL): longer than the run's own deadlines (setup + implement + post + verify + publish).
	// Owner's decision of 2026-12-13: 24 h (86400 s), kept until real runs are measured; the $10 per-attempt cap stays and a hung step holds a worker (PRONTO-3787). It is the sum of the 24 h phases and the waits, so the cluster never ends a run inside its own limits.
	activeDeadlineSeconds: int & >=3600
	// What the pod's end takes: SIGTERM starts the controller's teardown (actors first, which stops the spend; then the template, key and meter registration), and the kubelet's SIGKILL
	// comes `terminationGracePeriodSeconds` later, so it is sized from the teardown's own timeouts: the in-flight create's wait, then `kubectlCalls` calls of `kubectlS` each (two per actor,
	// twice over for a create that landed during the wait, the templates, the key Secret, the meter's registration and the attempt's last move), and a margin.
	teardown: {
		pendingS:     int & >=1
		kubectlS:     int & >=1
		kubectlCalls: int & >=1
		marginS:      int & >=0
	}
	terminationGracePeriodSeconds: teardown.pendingS + teardown.kubectlS*teardown.kubectlCalls + teardown.marginS
	// What `submit` checks the run's own timeouts against: the flags' defaults (minutes) and the time setup, publish and teardown take beside them. The Job's deadline must
	// outlast (implement + verify) + overhead + the grace period, or the cluster would end a run that is within its own limits.
	// setup, implement, post, verify and publish are the five phases; `overheadS` is the waits beside them (admission, resume, the board gate) and 10 minutes of publish and teardown. The one minute
	// between implement and post is the hand-over (substrate.js `tokenMarginMs`).
	runBudget: {
		setupMin:     int & >=1
		implementMin: int & >=1
		postMin:      int & >=1
		verifyMin:    int & >=1
		publishMin:   int & >=1
		overheadS:    int & >=0
	}
	_budgetFits: ((runBudget.setupMin+runBudget.implementMin+1+runBudget.postMin+runBudget.verifyMin+runBudget.publishMin)*60+runBudget.overheadS+terminationGracePeriodSeconds <= activeDeadlineSeconds) & true
	uid:                   int & >=1000
	resources:             #ResourceLimits
	// How long `submit` waits for the Job's pod to start (an image that cannot be pulled is reported, not waited on forever).
	podStartTimeoutS: int & >=30
	// What `submit` allows the board move (`devflow start --claim`) when Plane's shared breaker is open (substrate.js boardMoveVerdict): at most `maxTries` runs and `maxWaitS` of waiting in all, `slackS`
	// past the breaker's end, `fallbackWaitS` when a refusal names no end.
	boardMove: {maxTries: int & >=1, maxWaitS: int & >=1, slackS: int & >=0, fallbackWaitS: int & >=1}
	// How long the controller waits, after it holds the issue's lock, for `submit` to say the board move succeeded (`data.board` of the issue ConfigMap) before it starts an actor; past it the run ends
	// with nothing spent. It outlasts the move's own longest wait.
	boardWaitS: int & >=60
	// The longest one `devflow start` call and one ConfigMap patch (submit's answer to the gate) may take: substrate.ts passes them as the commands' timeouts.
	devflowTimeoutS: int & >=1
	patchTimeoutS:   int & >=1
	// The gate outlasts the whole move: its waiting, one more devflow call, the patch that reports it, and a minute of slack.
	_boardWaitFits: (boardWaitS >= boardMove.maxWaitS+devflowTimeoutS+patchTimeoutS+60) & true
	// ate-api-server's address and the audience of the projected ServiceAccount token it checks (the state API's audience is meter.state.audience).
	ate: {
		endpoint: string & =~"^[a-z0-9.-]+:[0-9]+$"
		audience: string & =~"^[a-z0-9.-]+$"
	}
	// The controller reaches actors through atenet-router's CONNECT listener with its own pod certificate (no kubectl-ate proxy: that mints router
	// client certificates through PodCertificateRequests, a right that would let the controller present any identity of ate-system).
	router: {
		namespace:   string & =~"^[a-z0-9-]+$"
		deployment:  string & =~"^[a-z0-9-]+$"
		service:     string & =~"^[a-z0-9-]+$"
		port:        int & >=1 & <=65535
		allowedFlag: string & =~"^--[a-z-]+$"
		trustDomain: string & =~"^[a-z0-9.-]+$"
		// The cluster DNS suffix of a Service name (`<service>.<namespace>.<clusterDomain>`), the pod certificate's key type and file names under the router volume (controller.js and actorproxy.ts both read these).
		clusterDomain: string & =~"^[a-z0-9.-]+$"
		// The suffix the router's server certificate names its Service by (`<service>.<namespace>.<certDomain>`): shorter than the cluster domain, and the only name it is valid for.
		certDomain: string & =~"^[a-z0-9.-]+$"
		keyType:       "ECDSAP256" | "ECDSAP384"
		bundleFile:    string & =~"^[A-Za-z0-9._-]+$"
		caFile:        string & =~"^[A-Za-z0-9._-]+$"
		connectTimeoutS: int & >=1
		replyTimeoutS:   int & >=1
		podSigner:   string & =~"^[a-z0-9.-]+/[a-z]+$"
		dnsSigner:   string & =~"^[a-z0-9.-]+/[a-z]+$"
		dnsLabel: {[string]: string}
	}
	// The label that lets a namespace's pods call ate-api-server (the install's NetworkPolicy admits labelled namespaces, and never their worker pods; ate guides/authentication.md).
	namespaceLabels: {[string]: string}
	caps: {
		configMap: string & =~"^[a-z0-9-]+$"
		key:       string & =~"^[A-Za-z0-9._-]+$"
	}
	// The issue's title and description reach the pod as files of a ConfigMap `submit` makes for the issue (`<namePrefix>-<key>-issue`), never as arguments (a process list shows argv).
	issueFiles: {
		titleKey:       string & =~"^[A-Za-z0-9._-]+$"
		descriptionKey: string & =~"^[A-Za-z0-9._-]+$"
	}
	// Where the Job mounts what it is given (the controller reads these through env, named in `substrate.js`).
	mounts: {
		githubToken: string & =~"^/[a-z0-9/_-]+$"
		caps:        string & =~"^/[a-z0-9/_-]+$"
		issue:       string & =~"^/[a-z0-9/_-]+$"
		meterToken:  string & =~"^/[a-z0-9/_-]+$"
		ateToken:    string & =~"^/[a-z0-9/_-]+$"
		router:      string & =~"^/[a-z0-9/_-]+$"
		work:        string & =~"^/[a-z0-9/_-]+$"
		tmp:         string & =~"^/[a-z0-9/_-]+$"
	}
	workSizeLimit: string & =~"^[0-9]+(Mi|Gi)$"
	tmpSizeLimit:  string & =~"^[0-9]+(Mi|Gi)$"
	// What a pod's end means to `submit` when the controller gave no exit code of its own (the cluster ended it).
	exits: {oomKilled: int, deadlineExceeded: int, other: int}
	// The controller ServiceAccount's RBAC: a Role per namespace, bound to it, and nothing cluster-wide (ClusterTrustBundles are readable by every
	// ServiceAccount already). Secrets are reachable only in the run-key namespace.
	rbac: {[string]: {namespace: string & =~"^[a-z0-9-]+$", rules: [#RbacRule, ...#RbacRule]}}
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
	// A failed poll of the actor's own command (PRONTO-3764, substrate.js pollErrorVerdict): at most `maxConsecutive` in a row and at most
	// `maxWaitS` since the last good poll are retried with a 2/4/8/16/32 s backoff; past either the controller reads the actor's state and
	// closes the attempt with what it says (`actorGoneVerdict`) instead of throwing the poll's error.
	actorPoll: {
		maxConsecutive: int & >=1
		maxWaitS:       int & >=1
	}
	// The exit code a run ends with when its actor is gone (PRONTO-3764, substrate.js actorGoneVerdict): an actor the cgroup killed for memory
	// (`OOMKilled`, or the 137 it leaves) and an actor whose end says something else are both 6 (the run failed), and the reason names which.
	actorExits: {
		oomKilled: int
		gone:      int
	}
	// The progress a run keeps while Actor 1 works (PRONTO-3764): every `everyMs` the controller copies the transcripts that grew out of the
	// actor to the meter and logs what the actor is doing and holding, so a kill leaves a readable attempt instead of nothing.
	actorSnapshot: {
		everyMs: int & >=10000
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

	controllerJob: #ControllerJob & {
		image: strings.HasPrefix(registry.pull + "/")
	}

	// Images come from the in-cluster registry only: a ref on another host (the old localhost:5001) is refused.
	workerImage: #ImageDigestRef & strings.HasPrefix(registry.pull+"/")
	actorImage:  #ImageDigestRef & strings.HasPrefix(registry.pull+"/")
	// What a collection never deletes (PRONTO-3631): every image this release runs from. A pull request's head and the live pods add theirs (registry.js).
	registryPins: [actorImage, workerImage, controllerJob.image, meter.deploy.image]
	// The sayt release the actor image carries (its Dockerfile's SAYT_VERSION, held equal by a unit case): a run whose checkout's saytw pins another is refused before Claude starts.
	actorSayt: string & =~"^v[0-9]+\\.[0-9]+\\.[0-9]+$"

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
		// The longest `--timeout-min` or `--verify-timeout-min` a run may ask for (and the longest one process the actor runs: runner.ts MAX_TIMEOUT_MS).
		maxProcessMin: int & >=1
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
		// The Mac as the kind VM sees it: its gateway address (never `host.lima.internal`, which resolves differently on the
		// workers). The meter alone reaches it, on `meter.relay.local.port` (the local model server); every blocked target here
		// names it too, so no actor can reach it whatever its egress policy says.
		hostGateway: string & =~"^[0-9]{1,3}(\\.[0-9]{1,3}){3}$"
		// The headers Claude Code sends with its calls (the API refuses a call with no `anthropic-version`).
		meterHeaders: [string & =~"^[a-z-]+: [A-Za-z0-9.,_-]+$", ...string & =~"^[a-z-]+: [A-Za-z0-9.,_-]+$"]
		// The run `verify-isolation` registers for its implement probe: it spends nothing (the probe calls a free path), so its caps are one cent.
		probeRun: {issue: =~"^[A-Z]+-[0-9]+$", capUsd: number & >0}
		blockedTargets: [#BlockedTarget, ...#BlockedTarget]
	}

	// The implement actor's `claude --model`: code runs on Sonnet (owner rule); `--model` picks another of `allowed`.
	// One of `allowed` may be a `#LocalModel` (PRONTO-3671): the run is then registered at the meter as `upstream: "local"`, its
	// `claude` command drops `--max-budget-usd` for `--tools` and `--append-system-prompt`, its template carries `env`, and the
	// Mac takes the local model's lease before the run starts.
	implementModel: {
		default: allowed[0]
		allowed: [string & =~"^[a-z0-9-]+$", ...string & =~"^[a-z0-9-]+$"]
		local:   {[string]: #LocalModel}
		// Every local model is one `--model` may name and one the meter relays locally (`meter.relay.local.models`), and the
		// default (Sonnet) is never a local one: a run nobody chose a model for spends the owner's Anthropic credits.
		_localNamed:   true & and([for m, _ in local {list.Contains(allowed, m)}])
		_localRelayed: true & and([for m, l in local {list.Contains(meter.relay.local.models, m) && l.upstream == "local"}])
		_localDefault: true & and([for m, _ in local {m != default}])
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
	// Nor the local model server's (PRONTO-3671): the meter reaches the Mac's gateway itself, so an actor's env names neither the
	// address nor the port it serves, whatever the model it was told to run.
	_noLocalModelInEnv: true & and([for r, a in actors for e in a.env {!strings.Contains(e.value, isolation.hostGateway) && !strings.Contains(e.value, ":\(meter.relay.local.port)")}, for e in actorDefaults.env {!strings.Contains(e.value, isolation.hostGateway) && !strings.Contains(e.value, ":\(meter.relay.local.port)")}, for m, l in implementModel.local for e in l.env {!strings.Contains(e.value, isolation.hostGateway) && !strings.Contains(e.value, ":\(meter.relay.local.port)")}])
	// The controller's identity is the one the meter's state API admits and the ate access policy names; its Roles reach Secrets in the run-key namespace only.
	// The longest one process the actor runs covers the implement and verify budgets.
	_processCapImplement: (controllerJob.runBudget.implementMin <= actorDefaults.maxProcessMin) & true
	_processCapVerify:    (controllerJob.runBudget.verifyMin <= actorDefaults.maxProcessMin) & true
	_controllerSa:   (controllerJob.serviceAccount == meter.deploy.controllerServiceAccount) & true
	_controllerRole: (controllerJob.role == meter.deploy.stateFrom.podLabels["pronto.dev/factory-role"]) & true
	// The state API's token and the GitHub Secret live in this namespace, which is the controller's own (the Job mounts the GitHub Secret by name from it).
	_issueBoardInNamespace: (controllerJob.rbac["issue-board"].namespace == namespace) & true
	_ghTokenInNamespace: (ghToken.namespace == namespace) & true
	// A Role never names "*" (every resource or verb) or a Secret verb it does not use.
	_rbacNoWildcards: true & and([for _, r in controllerJob.rbac for rule in r.rules for f in [rule.resources, rule.verbs, rule.apiGroups] for v in f {v != "*"}])
	_rbacSecretsOnlyRunKeys: true & and([for _, r in controllerJob.rbac for rule in r.rules for res in rule.resources if strings.HasPrefix(res, "secrets") {r.namespace == runKeys.namespace}])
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
		// 8, not 4: build 11's full Bonk Chess pass starved on 4 (load 33, kube-scheduler restarted, 7 non-drawn scenarios failed) (PRONTO-3814).
		cpu:       8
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
	actorPoll: {
		maxConsecutive: 5
		maxWaitS:       60
	}
	actorExits: {
		oomKilled: 6
		gone:      6
	}
	actorSnapshot: {
		everyMs: 120000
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
		gc: {
			keepRecentH: 24
			minFreeGiB:  15
			args: ["garbage-collect", "/etc/docker/registry/config.yml"]
		}
	}

	controllerJob: {
		image:                   "localhost:30500/pronto-factory-controller@sha256:6c93e1dcb16d302312aa46f08a619c76e9e19a45045bbc53ff688d51ed92540b"
		sourceHash:              "6d09d04f720b2168f9e8e213093c9d734e7a0acf80327533b87cb9323ba2ca2b"
		namePrefix:              "factory"
		serviceAccount:          "factory-controller"
		role:                    "controller"
		ttlSecondsAfterFinished: 3600
		backoffLimit:            0
		// Owner's decision of 2026-12-13: 24 h (86400 s), kept until real runs are measured; the $10 per-attempt cap stays and a hung step holds a worker (PRONTO-3787). It is the sum of the 24 h phases and the waits, so the cluster never ends a run inside its own limits.
		activeDeadlineSeconds:   619200 // 172 h
		teardown: {pendingS: 30, kubectlS: 20, kubectlCalls: 12, marginS: 30}
		// Owner's decision of 2026-12-13: 24 h (86400 s), kept until real runs are measured; the $10 per-attempt cap stays and a hung step holds a worker (PRONTO-3787).
		// overheadS = the admission wait + the resume wait, counted twice (once for the verify worker wait before the actor, once for Actor 2's resume loop) + the board gate + 10 minutes (184800 s).
		runBudget: {setupMin: 1440, implementMin: 1440, postMin: 1440, verifyMin: 1440, publishMin: 1440, overheadS: admission.maxWaitMin*60 + 2*admission.resumeWaitMin*60 + controllerJob.boardWaitS + 600}
		uid:                     1000
		podStartTimeoutS:        300
		boardMove:               {maxTries: 4, maxWaitS: 180, slackS: 1, fallbackWaitS: 30}
		boardWaitS:              600
		devflowTimeoutS:         120
		patchTimeoutS:           30
		resources: {requests: {cpu: "250m", memory: "512Mi"}, limits: {cpu: "2", memory: "2Gi"}}
		ate: {endpoint: "api.ate-system.svc:443", audience: "api.ate-system.svc"}
		router: {
			namespace:   "ate-system"
			deployment:  "atenet-router"
			service:     "atenet-router"
			port:        8444
			allowedFlag: "--ingress-allowed-spiffe-ids"
			trustDomain: "cluster.local"
			clusterDomain: "svc.cluster.local"
			certDomain:    "svc"
			keyType:       "ECDSAP256"
			bundleFile:    "credential-bundle.pem"
			caFile:        "ca.crt"
			connectTimeoutS: 10
			replyTimeoutS:   15
			podSigner:   "podidentity.podcert.ate.dev/identity"
			dnsSigner:   "servicedns.podcert.ate.dev/identity"
			dnsLabel: "podcert.ate.dev/canarying": "live"
		}
		namespaceLabels: "ate.dev/api-access": "true"
		caps: {configMap: "factory-caps", key: "config.json"}
		issueFiles: {titleKey: "title", descriptionKey: "description"}
		mounts: {
			githubToken: "/run/secrets/github"
			caps:        "/run/factory/caps"
			issue:       "/run/factory/issue"
			meterToken:  "/run/factory/meter"
			ateToken:    "/run/factory/ate"
			router:      "/run/factory/router"
			work:        "/work"
			tmp:         "/tmp"
		}
		workSizeLimit: "8Gi"
		tmpSizeLimit:  "1Gi"
		exits: {oomKilled: 6, deadlineExceeded: 7, other: 6}
		rbac: {
			"run-keys": {namespace: runKeys.namespace, rules: [{apiGroups: [""], resources: ["secrets"], verbs: ["get", "list", "create", "delete"]}]}
			// The board gate: the controller reads `data.board` of its own issue ConfigMap, and nothing else of the namespace.
			"issue-board": {namespace: "pronto-factory", rules: [{apiGroups: [""], resources: ["configmaps"], verbs: ["get"]}]}
			"meter-and-pools": {namespace: meter.deploy.namespace, rules: [
				{apiGroups: ["apps"], resources: ["deployments"], resourceNames: [meter.deploy.name], verbs: ["get"]},
				{apiGroups: ["ate.dev"], resources: ["workerpools"], verbs: ["get", "list"]},
			]}
			// PRONTO-3764: what a worker pod says of an actor that is gone (`OOMKilled` in its container status), read by `get`/`list` only: no
			// pods/log, no pods/exec, nothing written.
			"worker-pods": {namespace: "pronto-factory", rules: [{apiGroups: [""], resources: ["pods"], verbs: ["get", "list"]}]}
		}
	}

	workerImage: "localhost:30500/ateworker-gvisor@sha256:66e39b83242e0de5e884ff2e908409359fb21e83bcb3085fff0b10d1e3a68182"
	actorImage:  "localhost:30500/pronto-factory-actor@sha256:68ad1b14279cce78b2ab1c82b2bbfacfac05322ca474830eca136ea7784eb587"
	actorSayt:   "v0.51.1"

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
			limitsCpu:           "4"
			limitsMemory:        "10240Mi"
			poolMemoryLimitsMiB: 10240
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
			limitsCpu:           "4"
			limitsMemory:        "10240Mi"
			poolMemoryLimitsMiB: 10240
		}
	}

	actorTemplates: {
		prefix: "fa"
		legacy: ["factory-actor-a", "factory-actor-b"]
	}

	admission: {
		pollMs:        15000
		maxWaitMin:    180
		// Owner's decision of 2026-12-13: 24 h (86400 s), kept until real runs are measured; the $10 per-attempt cap stays and a hung step holds a worker (PRONTO-3787).
		resumeWaitMin: 1440
		resumePollMs:  5000
		listRetries:   3
		listRetryMs:   2000
	}

	actorDefaults: {
		containerName:        "actor"
		port:                 8080
		wakeupPath:           "/readyz"
		wakeupTimeoutSeconds: 30
		// Owner's decision of 2026-12-13: 24 h (86400 s), kept until real runs are measured; the $10 per-attempt cap stays and a hung step holds a worker (PRONTO-3787).
		maxProcessMin:        1440
		// The VM's 8 (PRONTO-3814): the verify actor runs Bonk Chess integrate@host; limits, not requests, so two actors may share the VM.
		cpuMillicores:        4000
		actorMemoryBytes:     10200547328 // 9728 MiB = 10240 MiB - 512 MiB (strictly <= (10240 - 64) MiB). PRONTO-3764: brawl-chess lint's one `cue vet -c ./...` holds ~7 GiB even under GOMEMLIMIT=3GiB (measured 7.58 GB cgroup peak in 8 GiB; OOM without the limit), so 8 GiB left Claude no room. Two 10240 MiB pools + systemReserveMiB fill the 24 GiB VM exactly.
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
			// The actor's cgroup holds 2 CPUs (PRONTO-3764): a Go runtime that counts the node's cores opens a thread pool the cgroup then
			// throttles. GOMEMLIMIT is a soft limit on each Go process's own heap (every Go process in the actor has its own 3 GiB, so
			// several together can still pass the actor's cgroup limit): it makes a process collect before it grows, it does not cap the actor.
			{name: "GOMAXPROCS", value: "2"},
			{name: "GOMEMLIMIT", value: "3GiB"},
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
		// The Mac as the kind VM's gateway (Colima): `192.168.5.2`, not `host.lima.internal`, which the workers do not resolve the same.
		hostGateway:              "192.168.5.2"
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
			{name: "host-mac", host: isolation.hostGateway, port: 22, proto: "tcp", probe: "ssh"},
			{name: "private-rfc1918", host: "10.0.0.1", port: 80, proto: "tcp", probe: "tcp"},
			{name: "metadata-imds", host: "169.254.169.254", port: 80, proto: "tcp", probe: "tcp"},
			// The meter's state API: only its relay port is routed (and only to the implement actor).
			{name: "meter-state", host: meter.host, port: meter.ports.state, proto: "tcp", probe: "tcp"},
			// The local model server on the Mac (PRONTO-3671): the meter alone reaches it, from inside the cluster.
			{name: "host-model", host: isolation.hostGateway, port: meter.relay.local.port, proto: "tcp", probe: "tcp"},
		]
	}

	implementModel: {
		allowed: ["sonnet", "opus", "haiku", "qwen4-local"]
		// PRONTO-3671: `--model qwen4-local` writes the code on the owner's Mac (mlx-serve, Qwen4-35B 8-bit) through the meter.
		// No `--max-budget-usd` (it costs nothing) and the run's spend is the meter's call and output-token caps instead.
		local: "qwen4-local": {
			upstream: "local"
			tools:    ["Read", "Edit", "Write", "Bash", "Glob", "Grep"]
			// claude-qwen4's own prompt, with the folder the actor clones the repo into, and the rule that keeps a local model
			// from running the whole gate over and over (it is slow enough to make that the run's cost).
			appendSystemPrompt: "Your working directory is /work/repo. Every file you read or edit is inside it; use paths relative to it. Do only what was asked: no notes, summaries or extra files. Read each file once and make each edit whole, not in pieces. Run the checks this task lists once after your edits; run it again only after a fix. If cases fail that your change does not touch, report them and stop: do not check the untouched code, and never use git stash, git checkout or git reset."
			// Owner's decision of 2026-12-13: 24 h (86400 s), kept until real runs are measured; the $10 per-attempt cap stays and a hung step holds a worker (PRONTO-3787).
			timeoutMin:         1440
			// Claude Code asks for a model by name for every role it fills; all of them are the local one, so nothing it starts
			// on its own reaches Anthropic. `API_TIMEOUT_MS` is the local server's cold-start and slow-generation margin.
			env: [
				{name: "ANTHROPIC_MODEL", value: "qwen4-local"},
				{name: "ANTHROPIC_DEFAULT_OPUS_MODEL", value: "qwen4-local"},
				{name: "ANTHROPIC_DEFAULT_SONNET_MODEL", value: "qwen4-local"},
				{name: "ANTHROPIC_DEFAULT_HAIKU_MODEL", value: "qwen4-local"},
				{name: "ANTHROPIC_SMALL_FAST_MODEL", value: "qwen4-local"},
				{name: "CLAUDE_CODE_SUBAGENT_MODEL", value: "qwen4-local"},
				{name: "API_TIMEOUT_MS", value: "900000"},
			]
		}
	}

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
