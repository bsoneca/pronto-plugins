package spectron

// One audit opening. Each condition comes from outside the ranking under test.
conditions: ["frozen", "unchanged", "gated", "sandboxed", "unused"]
flow: #Flow & {
	name:  "audit_open"
	rules: "v1"
	ir: sha256:           "9226d9518b655aa3b6a0f0e9a948f2a7e961fa722ea509fb3ca710974b3ff2ac"
	coverage: audit: "complete"
	machines: audit: {
		key:       "id"
		spawnedBy: "outside"
		startIn:   ["empty"]
		chart: {
			config: {
				initial: "empty"
				states: {
					empty: on: open: [{target: "retired", guard: "ready"}, {target: "refused"}]
					retired: type: "final"
					refused: type: "final"
				}
			}
			setup: {
				version: 1
				types: {
					context: {type: "object", fields: {id: #Int}}
					input:   {type: "object", fields: {}}
					view:    context
					events: open: {tier: "omnishell", payload: {type: "object", fields: {for c in conditions {(c): #Bool}}}}
				}
				guards: ready: {reads: conditions, reason: "missing_precondition"}
			}
		}
		guards: ready: {spec: all: [for c in conditions {event: c}], note: "One frozen ranking, unchanged with what it was judged against, a gate, a working sandbox and unused audit families."}
	}
	properties: {
		retirement_final: {stays: {machine: "audit", states: ["retired"]}, note: "A used audit family never reopens, whatever it reported. Each opening is keyed by family."}
		refusal_final:    {stays: {machine: "audit", states: ["refused"]}, note: "A refusal spends nothing and is never retried with other inputs."}
		checked:          {every: {machine: "audit", state: "retired"}, tracesTo: {machine: "audit", event: "open", guard: "ready", same: "id"}, note: "Every opening needs all five conditions."}
	}
	bounds: {instances: 1, contacts: [], clock: [0], values: {}}
}
lowered: #Program & (#Lower & {"flow": flow}).out
