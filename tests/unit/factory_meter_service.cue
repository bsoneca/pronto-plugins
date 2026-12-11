// The factory meter service (factory/meter.ts, ledger tables, substrate.js meterManifests; PRONTO-3361): the relay's pipeline and the state API run
// over a temporary SQLite ledger with a fake upstream and a fake TokenReview, and the manifests `substrate up` applies.
// Every key, token and amount is an invented placeholder; the price of a call is what meter.js settles at list price (opus: $4/M in, $20/M out).
package unit

_mToken: "real-token-for-the-cases"
_mKey:   "run-key-0123456789abcdef0123456789abcdef"
_mRun: {runId: "run-aaaaaaaa-1111", issue: "PRONTO-1", key: _mKey, caps: {attempt: 1, issue: 2, week: 5}}
_mCred: {authorization: "Bearer \(_mKey)", "x-api-key": "an-actor-supplied-key"}
_mAuth: {_mCred, "anthropic-beta": "oauth-2025-04-20,claude-code-20250219"}
// 102 bytes: it reserves 102 x $8/M + 100 x $20/M = $0.002816
_mBody: {model: "claude-opus-5-5", max_tokens: 100, stream: true, messages: [{role: "user", content: "hi"}]}
_mBodyPlain: {model: "claude-opus-5-5", max_tokens: 100, stream: false, messages: [{role: "user", content: "hi"}]}
_mReq: {via: "relay", method: "POST"}
_mPath: "/v1/messages?beta=true"
_mMessages: {_mReq, path: _mPath, headers: _mAuth, body: _mBody}
_mRunAttempt: {runId: "run-aaaaaaaa-1111", issue: "PRONTO-1", key: _mKey, caps: {attempt: 0.001, issue: 2, week: 5}}
_mRunIssue: {runId: "run-aaaaaaaa-1111", issue: "PRONTO-1", key: _mKey, caps: {attempt: 1, issue: 0.002, week: 5}}
_mRunTight: {runId: "run-aaaaaaaa-1111", issue: "PRONTO-1", key: _mKey, caps: {attempt: 0.05, issue: 2, week: 5}}
_mRunEdge: {runId: "run-aaaaaaaa-1111", issue: "PRONTO-1", key: _mKey, caps: {attempt: 0.014, issue: 2, week: 5}}
_mBearer: {authorization: "Bearer \(_mReg.key)"}

_mSse: [
	{type: "message_start", message: {id: "msg_1", usage: {input_tokens: 1000, output_tokens: 1}}},
	{type: "content_block_delta", index: 0, delta: {type: "text_delta", text: "hello"}},
	{type: "message_delta", delta: {stop_reason: "end_turn"}, usage: {output_tokens: 500}},
	{type: "message_stop"},
]

_mReview: {authenticated: true, audiences: ["factory-meter"], username: "system:serviceaccount:pronto-factory:factory-controller"}
_mCtl: {authorization: "Bearer controller-token"}
_mReg: {runId: "run-bbbbbbbb-2222", issue: "PRONTO-2", key: "another-run-key-0123456789abcdefghij", caps: {attempt: 1, issue: 2, week: 5}}

cases: {
	"factory meter service: an unknown or missing run key is 403 and nothing is forwarded": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "json", body: {}}
			steps: [
				{_mReq, path: _mPath, headers: {authorization: "Bearer not-a-registered-key-0123456789abcdef"}, body: _mBody},
				{_mReq, path: _mPath, headers: {}, body: _mBody},
				{_mReq, path: _mPath, headers: {authorization: "Basic abc"}, body: _mBody},
			]
		}], holds: {steps: [{status: 403}, {status: 403}, {status: 403}], sent: [], calls: [], reservations: 0}},
	]}
	"factory meter service: a call that would pass a cap is 402 with a JSON error and nothing forwarded": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRunAttempt, upstream: {kind: "json", body: {}}
			steps: [_mMessages]
		}], holds: {steps: [{status: 402, json: {type: "error", error: {type: "cap_exceeded", limiting: "attempt"}}}], sent: [], calls: [], reservations: 0}},
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRunIssue, upstream: {kind: "json", body: {}}
			steps: [_mMessages]
		}], holds: {steps: [{status: 402, json: {error: {limiting: "issue"}}}], sent: []}, why: "each scope refuses on its own"},
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRunAttempt, upstream: {kind: "json", body: {}}
			steps: [_mMessages]
		}], holds: {runs: [{stopped: 1, stop_reason: "cap: attempt"}]}, why: "a refusal at admission stops the run, so the controller ends it (exit 5) instead of recording a Claude failure"},
	]}
	"factory meter service: a streamed call settles from its SSE usage, whatever the chunking": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "sse", events: _mSse, chunk: 37}
			steps: [_mMessages]
		}], holds: {steps: [{status: 200}], calls: [{status: 200, source: "usage", error: null}], reservations: 0, runs: [{stopped: 0}]}},
		// 1000 in x $4/M + 500 out x $20/M
		{get: "calls.0.usd", near: {value: 0.014, within: 1e-9}},
	]}
	"factory meter service: a plain JSON answer settles from its usage": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "json", body: {id: "msg_1", content: [], usage: {input_tokens: 2000, output_tokens: 100}}}
			steps: [{_mReq, path: _mPath, headers: _mAuth, body: _mBodyPlain}]
		}], holds: {steps: [{status: 200}], calls: [{source: "usage"}], reservations: 0}},
		// 2000 x $4/M + 100 x $20/M
		{get: "calls.0.usd", near: {value: 0.01, within: 1e-9}},
	]}
	"factory meter service: a stream that crosses a cap is cut, the run is stopped and settled at worst case": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRunTight
			// the stream reports 100000 input tokens ($0.40) though the body was 102 bytes: past the $0.05 cap at its first event
			upstream: {kind: "sse", chunk: 50, events: [{type: "message_start", message: {id: "m", usage: {input_tokens: 100000, output_tokens: 1}}}, _mSse[1], _mSse[2], _mSse[3]]}
			steps: [_mMessages, _mMessages]
		}], holds: {
			steps: [{status: 200, errorEvent: true}, {status: 402, json: {error: {type: "cap_exceeded"}}}]
			calls: [{source: "worst", status: 200}], reservations: 0, runs: [{stopped: 1, stop_reason: "cap: attempt"}]
		}, why: "the second call is refused: a stopped run sends nothing more"},
		{get: "sent.length", expect: 1},
	]}
	"factory meter service: a call that settles at its cap's edge stops the run": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRunEdge, upstream: {kind: "sse", events: _mSse}
			steps: [_mMessages]
		}], holds: {calls: [{source: "usage"}], runs: [{stopped: 1, stop_reason: "cap: attempt"}]}, why: "$0.014 settled is the cap: a cap is the most a scope may spend"},
	]}
	"factory meter service: the real token is swapped in, the actor's credential headers are dropped and the token is never echoed": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "json", leak: true, body: {usage: {input_tokens: 1, output_tokens: 1}}}
			steps: [{_mReq, path: _mPath, headers: _mAuth, body: _mBodyPlain}]
		}], holds: {
			sent: [{url: "https://api.anthropic.com/v1/messages?beta=true", authorization: "Bearer \(_mToken)", beta: "oauth-2025-04-20,claude-code-20250219", apiKey: false}]
			tokenEchoed: false, keyEchoed: false
		}, why: "the upstream's own body carried the token and the relay redacted it"},
	]}
	"factory meter service: a received non-2xx is not billed (settles at nothing) and the error is passed on": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "error", status: 529, leak: true}
			steps: [_mMessages]
		}], holds: {steps: [{status: 529}], calls: [{source: "none", status: 529, usd: 0}], reservations: 0, tokenEchoed: false}},
	]}
	"factory meter service: a fetch that throws with no response settles at worst case, since the API may have processed it": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "throw"}
			steps: [_mMessages]
		}], holds: {steps: [{status: 502}], calls: [{source: "worst", status: null}], reservations: 0}},
		{get: "calls.0.usd", near: {value: 0.002816, within: 1e-9}},
	]}
	"factory meter service: an answer whose body fails mid-read is 502 and never leaks the reservation": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "bodyfail", status: 200}
			steps: [{_mReq, path: _mPath, headers: _mAuth, body: _mBodyPlain}]
		}], holds: {steps: [{status: 502}], calls: [{source: "worst", status: 200}], reservations: 0}, why: "a 2xx that never reported usage settles at worst case"},
		{get: "calls.0.usd", near: {value: 0.002824, within: 1e-9}},
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "bodyfail", status: 529}
			steps: [_mMessages]
		}], holds: {steps: [{status: 502}], calls: [{source: "none", status: 529, usd: 0}], reservations: 0}, why: "a non-2xx whose body fails is still not billed"},
	]}
	"factory meter service: image and document blocks by url or file are refused, and a base64 one reserves a full window": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "throw"}
			steps: [
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [{role: "user", content: [{type: "image", source: {type: "url", url: "https://example.test/a.png"}}]}]}},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [{role: "user", content: [{type: "document", source: {type: "url", url: "https://example.test/a.pdf"}}]}]}},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [{role: "user", content: [{type: "document", source: {type: "file", file_id: "file_1"}}]}]}},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [{role: "user", content: [{type: "tool_result", tool_use_id: "t", content: [{type: "image", source: {type: "url", url: "https://example.test/a.png"}}]}]}]}},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [{role: "user", content: [{type: "image"}]}]}},
			]
		}], holds: {steps: [{status: 403}, {status: 403}, {status: 403}, {status: 403}, {status: 403}], sent: [], reservations: 0}, why: "a nested one too, and one with no source"},
		// 200000 x $8/M + 100 x $20/M = $1.602 past the attempt cap of $1, though the body is a few hundred bytes
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "throw"}
			steps: [{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [{role: "user", content: [{type: "document", source: {type: "base64", media_type: "application/pdf", data: "JVBERi0="}}]}]}}]
		}], holds: {steps: [{status: 402, json: {error: {limiting: "attempt"}}}], sent: []}},
	]}
	"factory meter service: only allow-listed request headers are forwarded, and none of the actor's forwarding or credential headers": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "json", body: {usage: {input_tokens: 1, output_tokens: 1}}}
			steps: [{_mReq, path: _mPath, body: _mBodyPlain, headers: {
				_mCred
				"content-type":              "application/json"
				"anthropic-version":         "2023-06-01"
				"anthropic-beta":            "oauth-2025-04-20,interleaved-thinking-2025-05-14,context-management-2025-06-27,claude-code-20250219"
				"user-agent":                "claude-cli/2.1.0"
				"x-app":                     "cli"
				"x-stainless-lang":          "js"
				"anthropic-dangerous-direct-browser-access": "true"
				"x-forwarded-for":           "10.0.0.9"
				via:                         "1.1 envoy"
				"x-envoy-original-path":     "/v1/messages"
				"x-real-ip":                 "10.0.0.9"
				"x-claude-code-session-id":  "abc"
				cookie:                      "a=b"
			}}]
		}], holds: {sent: [{
			names: ["anthropic-beta", "anthropic-dangerous-direct-browser-access", "anthropic-version", "authorization", "content-type", "user-agent", "x-app", "x-stainless-lang"]
			beta: "oauth-2025-04-20,interleaved-thinking-2025-05-14,context-management-2025-06-27,claude-code-20250219"
			authorization: "Bearer \(_mToken)"
		}]}},
	]}
	"factory meter service: an anthropic-beta feature that pulls unbounded input is refused 403": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "throw"}
			steps: [
				{_mReq, path: _mPath, body: _mBody, headers: {_mCred, "anthropic-beta": "oauth-2025-04-20,files-api-2025-04-14"}},
				{_mReq, path: _mPath, body: _mBody, headers: {_mCred, "anthropic-beta": "MCP-Client-2025-04-04"}},
				{_mReq, path: "/v1/messages/count_tokens", body: _mBody, headers: {_mCred, "anthropic-beta": "code-execution-2025-05-22"}},
			]
		}], holds: {steps: [{status: 403}, {status: 403}, {status: 403}], sent: [], reservations: 0}},
	]}
	"factory meter service: only allow-listed response headers come back, and never the organization id": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "sse", events: _mSse}
			steps: [_mMessages]
		}], holds: {steps: [{headers: {
			"content-type": "text/event-stream", "request-id": "req_1"
			"anthropic-ratelimit-unified-5h-utilization": "0.42", "anthropic-ratelimit-unified-status": "allowed"
		}, headerNames: ["anthropic-ratelimit-unified-5h-utilization", "anthropic-ratelimit-unified-status", "content-type", "request-id"]}]}, why: "x-other and anthropic-organization-id stay behind"},
	]}
	"factory meter service: a body past the size limit is 413 even without a content-length": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "throw"}, maxBodyBytes: 50
			steps: [_mMessages]
		}], holds: {steps: [{status: 413}], sent: [], calls: [], reservations: 0}},
	]}
	"factory meter service: HEAD /api/hello is answered locally, with no key and nothing forwarded": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "throw"}
			steps: [{via: "relay", method: "HEAD", path: "/api/hello"}, {via: "relay", method: "GET", path: "/api/hello"}]
		}], holds: {steps: [{status: 200}, {status: 403}], sent: [], calls: []}, why: "only the HEAD probe is local"},
	]}
	"factory meter service: other paths are 403, and a body with a server-side tool is refused before any reservation": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "throw"}
			steps: [
				{_mReq, path: "/v1/complete", headers: _mAuth, body: _mBody},
				{_mReq, path: "/v1/messages/batches", headers: _mAuth, body: _mBody},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [], tools: [{type: "web_search_20250305", name: "web_search"}]}},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", max_tokens: 100, messages: [], mcp_servers: []}},
				{_mReq, path: _mPath, headers: _mAuth, body: "not json"},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-opus-5-5", messages: []}},
				{_mReq, path: _mPath, headers: _mAuth, body: {model: "claude-unknown", max_tokens: 100, messages: []}},
			]
		}], holds: {steps: [{status: 403}, {status: 403}, {status: 403}, {status: 403}, {status: 403}, {status: 400}, {status: 400}], sent: [], calls: [], reservations: 0}},
	]}
	"factory meter service: count_tokens is forwarded free, with the token swapped": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, upstream: {kind: "json", body: {input_tokens: 12}}
			steps: [{_mReq, path: "/v1/messages/count_tokens", headers: _mAuth, body: _mBody}]
		}], holds: {steps: [{status: 200}], sent: [{url: "https://api.anthropic.com/v1/messages/count_tokens", authorization: "Bearer \(_mToken)"}], calls: [], reservations: 0}},
	]}
	"factory meter service: with no credential mounted the relay refuses 503 and forwards nothing": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			run: _mRun, upstream: {kind: "throw"}, steps: [_mMessages]
		}], holds: {steps: [{status: 503}], sent: [], calls: [], reservations: 0}},
	]}
	"factory meter service: the account's rate-limit headers are recorded and shown by the state API": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, run: _mRun, reviews: {"controller-token": _mReview}, upstream: {kind: "sse", events: _mSse}
			steps: [_mMessages, {via: "state", method: "GET", path: "/v1/runs/run-aaaaaaaa-1111", headers: _mCtl}]
		}], holds: {steps: [{status: 200}, {status: 200, json: {
			runId: "run-aaaaaaaa-1111", stopped: false, calls: 1, caps: {attempt: 1, issue: 2, week: 5}
			ratelimit: {"anthropic-ratelimit-unified-5h-utilization": "0.42", "anthropic-ratelimit-unified-status": "allowed"}
		}}]}, why: "only the unified-* headers are kept; x-other is not"},
		{get: "steps.1.json.settled.attempt", near: {value: 0.014, within: 1e-9}},
	]}
	"factory meter service: the state API needs a reviewed ServiceAccount token with the right audience and user": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			reviews: {
				"controller-token": _mReview
				"other-audience":   {authenticated: true, audiences: ["https://kubernetes.default.svc"], username: _mReview.username}
				"other-account":    {authenticated: true, audiences: ["factory-meter"], username: "system:serviceaccount:pronto-factory:some-actor"}
				"expired":          {authenticated: false}
				"api-down":         "throw"
			}
			steps: [
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222"},
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222", headers: {authorization: "Bearer other-audience"}},
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222", headers: {authorization: "Bearer other-account"}},
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222", headers: {authorization: "Bearer expired"}},
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222", headers: {authorization: "Bearer api-down"}},
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222", headers: _mCtl},
				{via: "state", method: "GET", path: "/v1/nothing", headers: _mCtl},
			]
		}], holds: {steps: [{status: 401}, {status: 403}, {status: 403}, {status: 403}, {status: 503}, {status: 404}, {status: 404}]}},
	]}
	"factory meter service: the state API registers a run key once, reports its status and removes it, after which the relay refuses it": {suite: "factory", steps: [
		{call: "factoryrun.meterRun", args: [{
			token: _mToken, reviews: {"controller-token": _mReview}, upstream: {kind: "sse", events: _mSse}
			steps: [
				{via: "state", method: "POST", path: "/v1/runs", headers: _mCtl, body: _mReg},
				{via: "state", method: "POST", path: "/v1/runs", headers: _mCtl, body: _mReg},
				{via: "state", method: "POST", path: "/v1/runs", headers: _mCtl, body: {runId: "run-cccccccc-3333", issue: "PRONTO-2", key: _mReg.key, caps: _mReg.caps}},
				{via: "state", method: "POST", path: "/v1/runs", headers: _mCtl, body: {runId: "run-eeeeeeee-5555", issue: "PRONTO-2", key: "short", caps: _mReg.caps}},
				{via: "state", method: "POST", path: "/v1/runs", headers: _mCtl, body: {runId: "run-dddddddd-4444", issue: "PRONTO-2", key: "yet-another-key-0123456789abcdefghijk", caps: {attempt: 0, issue: 1, week: 1}}},
				{_mReq, path: _mPath, headers: _mBearer, body: _mBody},
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222", headers: _mCtl},
				{via: "state", method: "DELETE", path: "/v1/runs/run-bbbbbbbb-2222", headers: _mCtl},
				{via: "state", method: "DELETE", path: "/v1/runs/run-bbbbbbbb-2222", headers: _mCtl},
				{_mReq, path: _mPath, headers: _mBearer, body: _mBody},
				{via: "state", method: "GET", path: "/v1/runs/run-bbbbbbbb-2222", headers: _mCtl},
			]
		}], holds: {
			steps: [
				{status: 201}, {status: 200}, {status: 409}, {status: 400}, {status: 400},
				{status: 200},
				{status: 200, json: {stopped: false, keyRemoved: false, calls: 1}},
				{status: 204}, {status: 404},
				{status: 403},
				{status: 200, json: {keyRemoved: true, calls: 1}},
			]
			keyEchoed: false
		}, why: "a second run may not take the first one's key; the removed key's calls stay in the ledger"},
	]}
	"factory meter service: a call left in flight by a restart settles once at worst case": {suite: "factory", steps: [
		{call: "factoryrun.orphanRestart", args: [], holds: {first: 1, second: 0, inflight: 0}},
		{get: "settled", near: {value: 0.25, within: 1e-9}},
	]}
	"factory meter service: the manifests are one non-root replica on a PVC with no hostPath": {suite: "factory", steps: [
		{call: "factoryrun.meterManifestView", args: [], holds: {
			kinds: ["ServiceAccount/factory-meter", "ServiceAccount/factory-controller", "ClusterRoleBinding/factory-meter-auth-delegator", "PersistentVolumeClaim/factory-meter-state", "Deployment/factory-meter", "Service/factory-meter", "NetworkPolicy/factory-meter"]
			namespaces: ["pronto-factory"], hostPath: false, replicas: 1, strategy: "Recreate"
			pvc: "factory-meter-state", pvcDeclared: true
			pod: {runAsNonRoot: true, runAsUser: 1000, fsGroup: 1000}
			container: {readOnlyRootFilesystem: true, allowPrivilegeEscalation: false, capabilities: {drop: ["ALL"]}}
			servicePorts: [[80, "relay"], [8081, "state"]]
			mountPaths: ["/state", "/run/secrets/claude", "/tmp"]
			tokenFile: "/run/secrets/claude/oauth-token"
		}},
	]}
	"factory meter service: the Claude Secret is mounted in the meter only, read-only": {suite: "factory", steps: [
		{call: "factoryrun.meterManifestView", args: [], holds: {
			mountsSecret: ["Deployment/factory-meter"]
			claudeMounts: [{mountPath: "/run/secrets/claude", readOnly: true}]
		}},
		{call: "factoryrun.actorTemplateManifest", args: [{templateName: "t", namePrefix: "t", role: "implement", workerSlot: "worker-a", nodeName: "n", injectCredential: true, workerSelector: {}}], matches: "^((?!claude-oauth).)*$", why: "an actor template never names the Secret"},
	]}
	"factory meter service: the NetworkPolicy lets only the egress gateway reach the relay and only the controller reach the state API": {suite: "factory", steps: [
		{call: "factoryrun.meterManifestView", args: [], holds: {
			policyTypes: ["Ingress"]
			policyRules: [
				{from: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": "ate-system"}}, podSelector: {matchLabels: {app: "atenet-egress"}}}], ports: [{protocol: "TCP", port: 8080}]},
				{from: [{namespaceSelector: {matchLabels: {"kubernetes.io/metadata.name": "pronto-factory"}}, podSelector: {matchLabels: {"pronto.dev/factory-role": "controller"}}}], ports: [{protocol: "TCP", port: 8081}]},
			]
		}, why: "two rules, one source and one port each: no other pod, namespace or port is let in"},
	]}
	"factory meter service: the image is pinned by digest, and `up` applies the meter once it is pinned": {suite: "factory", steps: [
		{call: "factoryrun.imagePending", args: [], expect: false, why: "the image is pushed to the in-cluster registry and pinned, so up applies the meter"},
		{call: "factoryrun.meterManifestView", args: ["registry.example.com/pronto-factory-meter:latest"], throws: "pinned by @sha256"},
		{call: "factoryrun.meterManifestView", args: ["localhost:5001/pronto-factory-meter@sha256:1111111111111111111111111111111111111111111111111111111111111111"], throws: "in-cluster registry", why: "an image on another host is refused"},
		{call: "factoryrun.meterManifestView", args: ["localhost:30500/pronto-factory-meter@sha256:1111111111111111111111111111111111111111111111111111111111111111"], holds: {image: "localhost:30500/pronto-factory-meter@sha256:1111111111111111111111111111111111111111111111111111111111111111"}},
	]}
}
