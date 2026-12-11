// The factory meter's facts (PRONTO-3361): the relay between an actor and the model API, which prices every
// call before it goes out (worst case) and after it comes back (actual usage). Written once here and emitted to
// factory/meter.json, which meter.js reads (`cue export ./factory -e meter --out json > factory/meter.json`; the
// `factory` unit suite holds the committed file equal to this one). Prices are not repeated here: meter.js
// reads them from prices.json, and every model named below must have an entry in `prices`.
package factory

import "strings"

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
		}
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
			claim:     =~"^[a-z0-9-]+$"
			size:      =~"^[0-9]+(Mi|Gi)$"
			mountPath: =~"^/[a-z]+$"
			db:        =~"^/[a-z/.]+$"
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
		upstream:     "https://api.anthropic.com"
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
		}
	}
	deploy: {
		name:      "factory-meter"
		namespace: substrate.namespace
		// Pushed to the in-cluster registry (factory/README.md, "In-cluster registry"; PRONTO-3374); rebuild and re-pin when meter.ts, meter.js, ledger.ts, ledger.js, prices.json or meter.json's fields other than this `image` line change (the check is the contents, not byte-identical digests: COPY keeps timestamps).
		image:     "localhost:30500/pronto-factory-meter@sha256:022f63cce010039b9af50f823e582e78c689cbcd3e5002197da6cd1fa7b5b133"
		replicas:  1
		uid:       1000
		relayPort: 8080
		statePort: 8081
		stateVolume: {claim: "factory-meter-state", size: "1Gi", mountPath: "/state", db: "/state/ledger.sqlite"}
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
	}

	// The image comes from the in-cluster registry only, as substrate.cue's workerImage and actorImage do.
	deploy: image: strings.HasPrefix(substrate.registry.pull + "/")
}

// A model the meter admits is a model the ledger can price.
_meterPriced: {for m, _ in meter.contextTokens {(m): prices[m]}}
