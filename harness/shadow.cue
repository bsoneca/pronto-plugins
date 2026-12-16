// First matching guard wins. A claim never authorizes a skip, only the publication
// of a comparison. A disagreement quarantines the slot for the life of the record.
package harness

#Decision: {
	when: {
		blocked?: bool
		busy?: bool
		hit?: bool
		owned?: bool
		stable?: bool
		green?: bool
		same?: bool
		write?: bool
		incomingBlock?: bool
		newer?: bool
	}
	state: "quarantined" | "busy" | "hit" | "miss" | "fenced" | "discard" | "quarantine" | "publish" | "verified" | "disagree" | "readonly" | "keep" | "replace"
}

shadow: {
	environment: ["HOME", "LANG", "TZ", "CUE", "CUE_BUDGET_REAL", "STACK_SLOT", "STACK_BUDGET", "CUE_MEM_GB"]
	leaseMs: 15 * 60 * 1000
	maxAgeMs: 7 * 24 * 60 * 60 * 1000
	claim: [...#Decision] & [
		{when: {blocked: true}, state: "quarantined"},
		{when: {busy: true}, state: "busy"},
		{when: {hit: true}, state: "hit"},
		{when: {}, state: "miss"},
	]
	finish: [...#Decision] & [
		{when: {owned: false}, state: "fenced"},
		{when: {green: true, stable: false}, state: "discard"},
		{when: {write: false, hit: true, same: false}, state: "disagree"},
		{when: {write: false, hit: true}, state: "verified"},
		{when: {write: false}, state: "readonly"},
		{when: {hit: true, same: false}, state: "quarantine"},
		{when: {green: false}, state: "discard"},
		{when: {}, state: "publish"},
	]
	// Main checks finish out of order. Quarantine wins in either direction.
	merge: [...#Decision] & [
		{when: {blocked: true}, state: "keep"},
		{when: {incomingBlock: true}, state: "replace"},
		{when: {newer: true}, state: "replace"},
		{when: {}, state: "keep"},
	]
}
