// The factory meter's facts (PRONTO-3361): the relay between an actor and the model API, which prices every
// call before it goes out (worst case) and after it comes back (actual usage). Written once here and emitted to
// factory/meter.json, which meter.js reads (`cue export ./factory -e meter --out json > factory/meter.json`; the
// `factory` unit suite holds the committed file equal to this one). Prices are not repeated here: meter.js
// reads them from prices.json, and every model named below must have an entry in `prices`.
package factory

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
	}
	// The spend scopes a call is admitted against, in the order a refusal names them.
	scopes: ["attempt", "issue", "week"]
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
	}
	contextTokens: {
		"claude-opus-5-5":   200000
		"claude-sonnet-5-5": 200000
		"claude-sonnet-5":   200000
		"claude-haiku-5-5":  200000
		"claude-fable-5-2":  200000
		"claude-opus-4-8":   200000
	}
}

// A model the meter admits is a model the ledger can price.
_meterPriced: {for m, _ in meter.contextTokens {(m): prices[m]}}
