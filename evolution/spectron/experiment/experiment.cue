package spectron

// One dispatch. Each condition comes from outside the proposed workflow.
conditions: ["approved", "covered", "capacity", "budget", "isolated"]
flow: #Flow & {
	name:  "experiment_admission"
	rules: "v1"
	ir: sha256:           "8efa376f16dcdcb91826aa71b6a6c2b4fb0bec9dd80923f0459414fdf9d8cb99"
	coverage: experiment: "complete"
	machines: experiment: {
		key:       "id"
		spawnedBy: "outside"
		startIn:   ["empty"]
		chart: {
			config: {
				initial: "empty"
				states: {
					empty: on: dispatch: [{target: "admitted", guard: "ready"}, {target: "refused"}]
					admitted: type: "final"
					refused: type:  "final"
				}
			}
			setup: {
				version: 1
				types: {
					context: {type: "object", fields: {id: #Int}}
					input:   {type: "object", fields: {}}
					view:    context
					events: dispatch: {tier: "omnishell", payload: {type: "object", fields: {for c in conditions {(c): #Bool}}}}
				}
				guards: ready: {reads: conditions, reason: "missing_precondition"}
			}
		}
		guards: ready: {spec: all: [for c in conditions {event: c}], note: "All five conditions must hold for each dispatch."}
	}
	properties: {
		refusal_final: {stays: {machine: "experiment", states: ["refused"]}, note: "Never retry by falling back to another provider."}
		checked:       {every: {machine: "experiment", state: "admitted"}, tracesTo: {machine: "experiment", event: "dispatch", guard: "ready", same: "id"}, note: "Every admission needs fresh evidence."}
	}
	bounds: {instances: 1, contacts: [], clock: [0], values: {}}
}
lowered: #Program & (#Lower & {"flow": flow}).out
