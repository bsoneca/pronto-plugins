package spectron

// One findings audit, followed for each family of cases it spends. Each condition
// comes from outside the instruction under test.
opening: ["frozen", "unchanged", "reviewer", "sized", "unused"]
bound: ["unchanged", "reviewer", "sized"]
rule: ["fewer_findings", "no_added_p1", "no_extra_failures", "no_lost_bugs"]
judged: [for list in [bound, ["complete"], rule] for c in list {c}]
judging: [{target: "refused", guard: "changed"}, {target: "waiting", guard: "missing"}, {target: "review", guard: "passes"}, {target: "keep"}]
flow: #Flow & {
	name:  "findings_audit"
	rules: "v1"
	ir: sha256:            "398b0c0525892d166f2676a233fd51ac3146e05a3c30003596820a84393394f3"
	coverage: findings: "complete"
	machines: findings: {
		key:       "id"
		spawnedBy: "outside"
		startIn: ["empty"]
		chart: {
			config: {
				initial: "empty"
				states: {
					empty: meta: ignore:   ["judge"]
					opened: meta: ignore:  ["open"]
					waiting: meta: ignore: ["open"]
					empty: on: open: [{target: "opened", guard: "ready"}, {target: "refused"}]
					opened: on: judge:  judging
					waiting: on: judge: judging
					review: type:  "final"
					keep: type:    "final"
					refused: type: "final"
				}
			}
			setup: {
				version: 1
				types: {
					context: {type: "object", fields: {id: #Int}}
					input: {type: "object", fields: {}}
					view: context
					events: {
						open: {tier: "omnishell", payload: {type: "object", fields: {for c in opening {(c): #Bool}}}}
						judge: {tier: "omnishell", payload: {type: "object", fields: {for c in judged {(c): #Bool}}}}
					}
				}
				guards: {
					ready: {reads: opening, reason: "missing_precondition"}
					changed: {reads: bound, reason: "changed_since_freeze"}
					missing: {reads: ["complete"], reason: "missing_evidence"}
					passes: {reads: judged, reason: "pass_rule"}
				}
			}
		}
		guards: {
			ready: {spec: all: [for c in opening {event: c}], note: "One frozen finalist, unchanged, with the same reviewer and size, and unused cases."}
			changed: {spec: anyOf: [for c in bound {not: event: c}], note: "A changed reviewer, size or judge ends the audit."}
			missing: {spec: not: event: "complete", note: "Missing evidence waits. It never passes."}
			passes: {spec: all: [for c in judged {event: c}], note: "Every condition of the pass rule. A confirmed bug loss alone keeps today's instruction."}
		}
	}
	properties: {
		review_final: {stays: {machine: "findings", states: ["review"]}, note: "A finalist is judged once."}
		keep_final: {stays: {machine: "findings", states: ["keep"]}, note: "A finalist that lost is not judged again on the same cases."}
		refusal_final: {stays: {machine: "findings", states: ["refused"]}, note: "A refused opening spends nothing, and each is its own row. A refusal after the opening is final."}
		earned: {every: {machine: "findings", state: "review"}, tracesTo: {machine: "findings", event: "judge", guard: "passes", same: "id"}, note: "No review with a changed reviewer, a changed size or a confirmed bug loss."}
		checked: {every: {machine: "findings", state: "review"}, tracesTo: {machine: "findings", event: "open", guard: "ready", same: "id"}, note: "No review without an admitted opening."}
	}
	bounds: {instances: 1, contacts: [], clock: [0], values: {}}
}
lowered: #Program & (#Lower & {"flow": flow}).out
