package spectron

// One invocation. A cache hit skips acquisition, never verification.
flow: #Flow & {
	name:  "native_gate"
	rules: "v1"
	ir: sha256:     "b10aa94e1fcd23fbddbd5d4d648878275edb99ca9ee059a783ab74b8f8f4600e"
	coverage: gate: "complete"
	machines: gate: {
		key:       "id"
		spawnedBy: "outside"
		startIn:   ["empty"]
		chart: {
			config: {
				initial: "empty"
				states: {
					empty: meta: ignore:     ["verify", "prepared", "sandbox", "pass", "fail"]
					preparing: meta: ignore: ["verify", "miss", "hit", "sandbox", "pass"]
					staged: meta: ignore:    ["miss", "hit", "prepared", "sandbox", "pass"]
					verified: meta: ignore:  ["verify", "miss", "hit", "prepared", "pass"]
					running: meta: ignore:   ["verify", "miss", "hit", "prepared", "sandbox"]
					empty: on: {
						miss: [{target: "preparing"}]
						hit:  [{target: "staged"}]
					}
					preparing: on: prepared: [{target: "staged"}]
					staged: on: verify:      [{target: "verified", guard: "matches"}, {target: "refused"}]
					verified: on: sandbox:   [{target: "running"}]
					running: on: pass:       [{target: "passed"}]
					for s in ["preparing", "staged", "verified", "running"] {
						(s): on: fail: [{target: "refused"}]
					}
					passed: type:  "final"
					refused: type: "final"
				}
			}
			setup: {
				version: 1
				types: {
					context: {type: "object", fields: {id: #Int}}
					input:   {type: "object", fields: {}}
					view:    context
					events: {
						for e in ["miss", "hit", "prepared", "sandbox", "pass", "fail"] {
							(e): {tier: "omnishell", payload: {type: "object", fields: {}}}
						}
						verify: {tier: "omnishell", payload: {type: "object", fields: {source: #Bool, runtime: #Bool}}}
					}
				}
				guards: matches: {reads: ["source", "runtime"], reason: "wrong_inputs"}
			}
		}
		guards: matches: {spec: all: [{event: "source"}, {event: "runtime"}], note: "Both pins must match."}
	}
	properties: {
		refusal_final:       {stays: {machine: "gate", states: ["refused"]}, note: "A refused invocation cannot run or pass."}
		verified_before_run: {every: {machine: "gate", state: "running"}, tracesTo: {machine: "gate", event: "verify", guard: "matches", same: "id"}, note: "Each invocation must verify its own inputs."}
	}
	bounds: {instances: 1, contacts: [], clock: [0], values: {}}
}

lowered: #Program & (#Lower & {"flow": flow}).out
