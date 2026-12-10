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
	// path is refused 403. `forward` ones go to the model API, metered. `local` ones are answered by the relay itself
	// with `status`, only for `method`, never forwarded and never charged: Claude Code's `HEAD /api/hello` connectivity probe.
	paths: {
		forward: [#MeterPath, ...#MeterPath]
		local: [{path: #MeterPath, method: "HEAD" | "GET", status: int & >=200 & <300}, ...]
	}
	// Each model's context window in tokens: the most input a request can be priced for, whatever its body size.
	contextTokens: [string]: int & >0
	// The spend scopes a call is admitted against, in the order a refusal names them.
	scopes: ["attempt", "issue", "week"]
}

meter: #Meter & {
	host: "factory-meter.pronto-factory.svc.cluster.local"
	paths: {
		forward: ["/v1/messages", "/v1/messages/count_tokens", "/v1/models"]
		local: [{path: "/api/hello", method: "HEAD", status: 200}]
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
