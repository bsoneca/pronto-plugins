package spectron

// Both pinned trees must be checked before either result can count.
flow: #Flow & {
	name:  "academy_regression"
	rules: "v1"
	ir: sha256:        "7944bce3e8713e531b1ecb8c5389f66fd4612d1a73060ff5e89b4390cef57c02"
	coverage: academy: "complete"
	machines: academy: {
		key:       "id"
		spawnedBy: "outside"
		startIn:   ["empty"]
		chart: {
			config: {
				initial: "empty"
				states: {
					empty: meta: ignore:      ["parent", "repair"]
					verified: meta: ignore:   ["inputs", "repair"]
					reproduced: meta: ignore: ["inputs", "parent"]
					empty: on: inputs:        [{target: "verified", guard: "matches"}, {target: "refused"}]
					verified: on: parent:     [{target: "reproduced", guard: "matches"}, {target: "refused"}]
					reproduced: on: repair:   [{target: "passed", guard: "matches"}, {target: "refused"}]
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
					events: {for e in ["inputs", "parent", "repair"] {
						(e): {tier: "omnishell", payload: {type: "object", fields: {matched: #Bool}}}
					}}
				}
				guards: matches: {reads: ["matched"], reason: "missing_or_wrong_evidence"}
			}
		}
		guards: matches: {spec: event: "matched", note: "Only exact evidence counts."}
	}
	properties: {
		refusal_final: {stays: {machine: "academy", states: ["refused"]}, note: "Refusal ends the trial."}
		for e in ["inputs", "parent", "repair"] {
			("requires_\(e)"): {every: {machine: "academy", state: "passed"}, tracesTo: {machine: "academy", event: e, guard: "matches", same: "id"}, note: "A pass requires \(e) evidence."}
		}
	}
	bounds: {instances: 1, contacts: [], clock: [0], values: {}}
}
lowered: #Program & (#Lower & {"flow": flow}).out
