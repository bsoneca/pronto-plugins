// The factory meter's facts (PRONTO-3361): the relay between an actor and the model API, which prices every
// call before it goes out (worst case) and after it comes back (actual usage). Written once here and emitted to
// factory/meter.json, which meter.js reads (`cue export ./factory -e meter --out json > factory/meter.json`; the
// `factory` unit suite holds the committed file equal to this one). Prices are not repeated here: meter.js
// reads them from prices.json, and every model named below must have an entry in `prices`.
package factory

import "list"

import "strings"

#AttemptState: "open" | "running" | "publishing" | "closed" | "stopped" | "failed"

#MeterPath: =~"^/[a-z0-9_/.-]*$" & !~"//" & !~"\\.\\." & !~"/$"

#Meter: {
	// The in-cluster name actors reach (ANTHROPIC_BASE_URL), and the two ports: the relay actors may reach, and
	// the state API they may not.
	host: #EgressHost
	ports: {relay: 80, state: 8081}
	// Request paths, matched on the URL pathname whole (a query string such as `?beta=true` is ignored); every other
	// path is refused 403. `forward` ones go to the model API; `metered` ones are priced and reserved (they carry a
	// `max_tokens` body), the others are free and forwarded as they are (`count_tokens`, the model list). `local` ones are
	// answered by the relay itself with `status`, only for `method`, never forwarded and never charged: Claude Code's
	// `HEAD /api/hello` connectivity probe.
	paths: {
		forward: [{path: #MeterPath, metered: bool}, ...]
		local: [{path: #MeterPath, method: "HEAD" | "GET", status: int & >=200 & <300}, ...]
	}
	// Each model's context window in tokens: the most input a request can be priced for, whatever its body size.
	contextTokens: [string]: int & >0
	// What a metered request body may not declare, since the reservation (body bytes in, `max_tokens` out) is no upper bound
	// for it: a server-side tool runs on Anthropic's side, feeds its results back as input the body never held and may charge
	// per use. A tool whose `type` is `<name>_<YYYYMMDD>` is Anthropic-defined: only a missing type, `plainTypes`, and the client-executed ones in `clientTools`
	// (the call comes back to the actor, nothing runs server-side) pass. `mcp_servers` (the connector) is server-side too.
	bodyRules: {
		toolType: string
		plainTypes: [...string]
		clientTools: [...string]
		deniedKeys: [...string]
		// Media blocks (`image`, `document`, anywhere in the body): a token count the body's size does not bound. A `source.type` in
		// `deniedSources` (`url`, `file`: the API fetches it, a few bytes of body can pull a whole window) is refused 403; a `base64` one is
		// priced as a full context window of input.
		mediaTypes: [...string]
		deniedSources: [...string]
	}
	// The spend scopes a call is admitted against, in the order a refusal names them.
	scopes: ["attempt", "issue", "week"]
	// The relay (factory/meter.ts): where a forwarded call goes, how much body it reads, which request headers it never passes on
	// (the actor's credential is replaced, never forwarded) and which response headers it records (the account's rate limit).
	// `charsPerToken` is the stream's running estimate of output tokens (text characters / it, rounded down: a lower bound, so a
	// stream is cut late rather than early; the reported `output_tokens` wins when larger). `weekDays` is the `week` scope's
	// rolling window.
	relay: {
		upstream:     =~"^https://[a-z0-9.-]+$"
		// The local model server a run registered `upstream: "local"` is relayed to (PRONTO-3671): the Mac's mlx-serve, on the
		// kind VM's gateway, plain http to an IP (never a name: `substrate.isolation.hostGateway`, which no actor may name either).
		// `key` is what the meter puts in `Authorization` (mlx-serve accepts any token; it is not a credential), and `caps` what a
		// local run may spend on it: calls and output tokens, since a local call costs no dollars and a dollar cap would never bind.
		local: {
			url:          string & =~"^http://[0-9]{1,3}(\\.[0-9]{1,3}){3}:[0-9]+$"
			port:         int & >=1 & <=65535
			models:       [string, ...string]
			key:          =~"^[A-Za-z0-9._-]+$"
			// `inflight`: calls at once (a call past it is refused 429, which is not a stop: the actor retries); `maxBodyBytes`: a
			// local run's request body (413 above it); `maxTokens`: the most one call may ask for in `max_tokens` (400 above it, or
			// without one), reserved against `outputTokens` while the call runs.
			caps:         {calls: int & >0, outputTokens: int & >0, inflight: int & >0, maxBodyBytes: int & >0, maxTokens: int & >0}
		}
		maxBodyBytes: int & >0
		// Allow-lists: a request header passes only when named in `requestHeaders.allow` or starting with one of its `prefixes`, a response header
		// likewise through `responseHeaders` (the run key, the actor's credentials, forwarding and proxy headers never do, nor do headers
		// a Connection header names). `betaDeny` are `anthropic-beta` feature prefixes the call is refused 403 for: they pull inputs the body does not bound.
		requestHeaders: {allow: [...=~"^[a-z0-9-]+$"], prefixes: [...=~"^[a-z0-9-]+$"]}
		responseHeaders: {allow: [...=~"^[a-z0-9-]+$"], prefixes: [...=~"^[a-z0-9-]+$"]}
		betaDeny: [...=~"^[a-z0-9-]+$"]
		ratelimitPrefix: =~"^[a-z0-9-]+$"
		charsPerToken:   int & >0
		weekDays:        int & >0
	}
	// The state API (port `ports.state`): callers are checked by TokenReview, and must hold a projected ServiceAccount token whose
	// audience is `audience` and whose user is one of `serviceAccounts`. `registration` is what a run key's registration may carry.
	state: {
		audience: =~"^[a-z0-9-]+$"
		serviceAccounts: [...=~"^system:serviceaccount:[a-z0-9-]+:[a-z0-9-]+$"]
		registration: {
			runId:     string
			issue:     string
			key:       string
			maxCapUsd: number & >0
			// Which upstream the run's calls go to (`relay.upstream` or `relay.local`), bound to the run at registration and
			// never changed by a second registration of the same run id (409). Absent means `upstreamDefault`.
			upstream?: or(upstreams)
		}
		// The upstreams a run may be registered for (read by validateRegistration and registerRun, never listed in code).
		upstreams:       ["anthropic", "local"]
		upstreamDefault: "anthropic"
	}
	// The attempt ledger (PRONTO-3374): the meter is the one writer of the attempts table, and an open attempt is the run lock. An
	// attempt moves open -> running -> publishing -> closed, and may end `stopped` (a cap, a deadline, an interrupt) or `failed` from any
	// state before; a terminal state is final. One attempt per issue may be `active` at a time (a unique partial index in the ledger):
	// opening a second is refused 409, unless the first has gone `staleAfterS` seconds without a sign of life (a heartbeat, a transition
	// or a status poll of its run), when it is ended `failed` and the new one opens (a controller that died must not wedge the issue).
	// `exitStates` says which terminal state a finished run's exit code means; any other exit is `otherExit`.
	attempts: {
		kinds: [string, ...string]
		initial: #AttemptState
		active: [#AttemptState, ...#AttemptState]
		terminal: [#AttemptState, ...#AttemptState]
		transitions: {[#AttemptState]: [...#AttemptState]}
		exitStates: {[string]: #AttemptState}
		otherExit:   #AttemptState
		staleAfterS: int & >0
		// A move to one of these must say why (`reason`); an attempt the meter ends for silence is `takeoverExit` (the run's own "failed" exit).
		reasonRequired: [...#AttemptState]
		takeoverExit: int & >=0 & <=255
		// A transcript is a file named for its run: at most `maxBytes` each, `maxFiles` and `maxTotalBytes` per attempt, under `runsDir`/<runId>/;
		// a name is `nameMax` characters of `name` at most. They share the state volume with the SQLite ledger, so the volume is held to a budget:
		// the transcripts of the newest `retainAttempts` finished attempts that ended within `retainDays` are kept (the sweep runs at start and every
		// `sweepEveryS`, and deletes a leftover temporary file older than `tmpGraceS`), and a PUT that would take the folder past `storeBytes`
		// (the volume less `headroomMi` for SQLite) is refused 507. `_storeFits`: the budget holds `retainAttempts` finished attempts plus two
		// running ones at `maxTotalBytes` each.
		transcripts: {
			nameMax:        int & >0
			name:           string
			maxBytes:       int & >0
			maxFiles:       int & >0
			maxTotalBytes:  int & >0
			retainDays:     int & >0
			retainAttempts: int & >0
			sweepEveryS:    int & >0
			tmpGraceS:      int & >0
			storeBytes:     int & >0
			_storeFits:     ((retainAttempts+2)*maxTotalBytes <= storeBytes) & true
		}
		// `sha`: what a head or pushed head may look like; `body`: the most a JSON request body may hold.
		fields: {reason: int & >0, session: int & >0, sha: string, body: int & >0}
		// A terminal state has no way out, and an attempt starts in an active state.
		_terminalFinal: {for s in terminal {(s): transitions[s] & []}}
		_initialActive: list.Contains(active, initial) & true
	}
	// What `substrate up` applies (factory/substrate.js meterManifests): one replica that keeps the whole ledger on a PVC (Recreate,
	// so two never hold the database), the Claude Secret mounted here and nowhere else, and a NetworkPolicy that lets only
	// the egress gateway's pods reach the relay port and only the controller's pods reach the state port. The container ports are
	// unprivileged (the Service maps 80 onto `relayPort`), so the process runs as `uid` with a read-only root.
	deploy: {
		name:      =~"^[a-z0-9-]+$"
		namespace: =~"^[a-z0-9-]+$"
		image:     #ImageDigestRef
		replicas:  1
		uid:       int & >=1000
		relayPort: int & >=1024
		statePort: int & >=1024
		stateVolume: {
			claim:      =~"^[a-z0-9-]+$"
			size:       =~"^[0-9]+(Mi|Gi)$"
			mountPath:  =~"^/[a-z]+$"
			db:         =~"^/[a-z/.]+$"
			runsDir:    =~"^/[a-z/]+$"
			sizeGi:     int & >0
			headroomMi: int & >0
		}
		claudeSecret: {
			name:      =~"^[a-z0-9-]+$"
			namespace: =~"^[a-z0-9-]+$"
			key:       =~"^[A-Za-z0-9._-]+$"
			mountPath: =~"^/[a-z/]+$"
		}
		serviceAccount: =~"^[a-z0-9-]+$"
		// The ServiceAccount the controller's token belongs to (the state API's caller); `substrate up` creates it beside the meter's. Not part of the image: meter.ts does not read it, so a change to it is not a re-pin (#911's rule should exclude `deploy.controllerServiceAccount`).
		controllerServiceAccount: =~"^[a-z0-9-]+$"
		relayFrom: {namespace: =~"^[a-z0-9-]+$", podLabels: {[string]: string}}
		stateFrom: {podLabels: {[string]: string}}
		resources: {requests: {cpu: string, memory: string}, limits: {cpu: string, memory: string}}
	}
	// A host is `<deploy.name>.<deploy.namespace>.svc.cluster.local`: the Service actors reach.
	_hostIsService: (host == "\(deploy.name).\(deploy.namespace).svc.cluster.local") & true
	_claudeInNs:    (deploy.claudeSecret.namespace == deploy.namespace) & true
	// The local upstream is the Mac the kind VM's gateway names, and nothing else on it: the port the VM's gateway serves the model server on.
	_localIsGateway: (relay.local.url == "http://\(substrate.isolation.hostGateway):\(relay.local.port)") & true
	// Every model relayed locally costs nothing (prices.cue `_zeroOnlyLocal` is the other half: a zero rate belongs to a local model alone).
	_localFree: true & and([for m in relay.local.models for e in prices[m] {e.input == 0 && e.output == 0 && e.cacheRead == 0}])
}

meter: #Meter & {
	host: "factory-meter.pronto-factory.svc.cluster.local"
	paths: {
		forward: [
			{path: "/v1/messages", metered: true},
			{path: "/v1/messages/count_tokens", metered: false},
			{path: "/v1/models", metered: false},
		]
		local: [{path: "/api/hello", method: "HEAD", status: 200}]
	}
	bodyRules: {
		plainTypes: ["custom"]
		toolType: "^([a-z][a-z0-9_]*)_[0-9]{8}$"
		clientTools: ["bash", "text_editor", "computer", "memory"]
		deniedKeys: ["mcp_servers"]
		mediaTypes: ["image", "document"]
		deniedSources: ["url", "file"]
	}
	relay: {
		upstream: "https://api.anthropic.com"
		// The Mac's mlx-serve, on the kind VM's gateway (PRONTO-3671). Reached by the meter only: an actor's one route is this relay,
		// and the gateway's port 8000 is a blocked target for both actors (substrate.cue `isolation.blockedTargets`).
		local: {
			url:    "http://\(substrate.isolation.hostGateway):8000"
			port:   8000
			models: ["qwen4-local"]
			key:    "local"
			caps:   {calls: 800, outputTokens: 600000, inflight: 2, maxBodyBytes: 4194304, maxTokens: 32000}
		}
		maxBodyBytes: 33554432
		requestHeaders: {
			allow: ["content-type", "accept", "anthropic-version", "anthropic-beta", "user-agent", "x-app", "anthropic-dangerous-direct-browser-access"]
			prefixes: ["x-stainless-"]
		}
		responseHeaders: {
			allow: ["content-type", "request-id", "retry-after", "x-should-retry", "cache-control", "x-accel-buffering"]
			prefixes: ["anthropic-ratelimit-"]
		}
		betaDeny: ["files-api", "mcp-client", "code-execution", "web-fetch", "skills"]
		ratelimitPrefix: "anthropic-ratelimit-unified-"
		charsPerToken:   4
		weekDays:        7
	}
	state: {
		audience: "factory-meter"
		serviceAccounts: ["system:serviceaccount:\(deploy.namespace):\(deploy.controllerServiceAccount)"]
		registration: {
			runId:     "^[a-z0-9][a-z0-9-]{7,62}$"
			issue:     "^[A-Z]+-[0-9]+$"
			key:       "^[A-Za-z0-9._~-]{32,200}$"
			maxCapUsd: 1000
			upstream:  "anthropic"
		}
	}
	attempts: {
		kinds: ["implement", "fix", "review", "probe"]
		initial: "open"
		active: ["open", "running", "publishing"]
		terminal: ["closed", "stopped", "failed"]
		transitions: {
			open: ["running", "stopped", "failed"]
			running: ["publishing", "closed", "stopped", "failed"]
			publishing: ["closed", "stopped", "failed"]
			closed: []
			stopped: []
			failed: []
		}
		// 0 finished, 5 the meter stopped it (a cap), 7 a deadline or an interrupt; every other exit failed.
		exitStates: {"0": "closed", "5": "stopped", "7": "stopped"}
		otherExit:   "failed"
		staleAfterS: 1800
		reasonRequired: ["failed", "stopped"]
		takeoverExit: 6
		transcripts: {
			nameMax:        128
			name:           "^[A-Za-z0-9][A-Za-z0-9._-]{0,\(nameMax-1)}$"
			maxBytes:       16777216
			maxFiles:       64
			maxTotalBytes:  67108864
			retainDays:     7
			retainAttempts: 8
			sweepEveryS:    3600
			tmpGraceS:      3600
			storeBytes:     deploy.stateVolume.sizeGi*1073741824 - deploy.stateVolume.headroomMi*1048576
		}
		fields: {reason: 2000, session: 200, sha: "^[0-9a-f]{7,64}$", body: 16384}
	}
	deploy: {
		name:      "factory-meter"
		namespace: substrate.namespace
		// Pushed to the in-cluster registry (factory/README.md, "In-cluster registry"; PRONTO-3374); rebuild and re-pin when meter.ts, meter.js, ledger.ts, ledger.js, prices.json or meter.json's fields other than this `image` line change (the check is the contents, not byte-identical digests: COPY keeps timestamps).
		image:     "localhost:30500/pronto-factory-meter@sha256:ccb40e67da0be65d19c998dcafe52d7b8deecc1cbce49ad29051aef36a93926f"
		replicas:  1
		uid:       1000
		relayPort: 8080
		statePort: 8081
		stateVolume: {claim: "factory-meter-state", sizeGi: 1, headroomMi: 256, size: "\(sizeGi)Gi", mountPath: "/state", db: "/state/ledger.sqlite", runsDir: "/state/runs"}
		claudeSecret: {
			name:      substrate.secret.name
			namespace: substrate.secret.namespace
			key:       substrate.secret.key
			mountPath: "/run/secrets/claude"
		}
		serviceAccount:           "factory-meter"
		controllerServiceAccount: "factory-controller"
		relayFrom: {namespace: "ate-system", podLabels: {app: "atenet-egress"}}
		stateFrom: {podLabels: {"pronto.dev/factory-role": "controller"}}
		resources: {requests: {cpu: "100m", memory: "128Mi"}, limits: {cpu: "1", memory: "512Mi"}}
	}
	contextTokens: {
		"claude-opus-5-5":   200000
		"claude-sonnet-5-5": 200000
		"claude-sonnet-5":   200000
		"claude-haiku-5-5":  200000
		"claude-fable-5-2":  200000
		"claude-opus-4-8":   200000
		// The local model's window is what the server accepts, not a price bound: its calls cost nothing, so the reservation
		// it holds (and the dollar caps it is admitted against) are zero however large the body is.
		"qwen4-local": 200000
	}

	// The image comes from the in-cluster registry only, as substrate.cue's workerImage and actorImage do.
	deploy: image: strings.HasPrefix(substrate.registry.pull + "/")
}

// A model the meter admits is a model the ledger can price.
_meterPriced: {for m, _ in meter.contextTokens {(m): prices[m]}}
