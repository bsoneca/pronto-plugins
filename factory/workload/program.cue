// Pronto-expressed factory workload app (`package workload`).
// Self-contained CUE v0.16.1 schema modeled on bonisoft3/pronto primitives with zero external imports.
@extern(embed)

package workload

import "list"

#Durability: "tab" | "device" | "offline" | "live" | "server"

#Access: {
	scope:  "private" | "folder" | "public" | "internal"
	owner?: string
	parent?: string
	on?:     string
}

#Field: {
	ordinal: int & >0
	name:    string & =~"^[a-z][a-z0-9_]*$"
	type:    "string" | "bool" | "int32" | "int64" | "double" | "bytes" | "uuid" | "timestamp" | "date" | "time" | "timezone" | "duration" | "decimal" | "json" | "geojson"
	pk?:     bool
	cel?:    string
}

#Entity: {
	id:         string & =~"^0x[0-9a-f]{16}$"
	table:      string & =~"^[a-z][a-z0-9_]*$"
	durability: #Durability
	access:     #Access
	fields:     [#Field, ...#Field]
	_uniqueOrdinals: list.UniqueItems([for f in fields {f.ordinal}]) & true
}

#Path: {
	states:  [string, ...string]
	accepts: [string, ...string]
}

#Screen: {
	title:  string
	route:  string & =~"^/"
	label:  string
	states: [string, ...string]
	paths:  {[string]: #Path}
}

#Test: {
	of:      string
	accepts: [string, ...string]
	cel:     string
}

#App: {
	state: {
		entities: {[string]: #Entity}
	}
	surface: {
		screens: {[string]: #Screen}
		design: {
			preset: string
		}
	}
	meta: {
		name:        string
		description: string
		ir: sha256:  string & =~"^[0-9a-f]{64}$"
		i18n: {
			default: string
			locales: {[string]: path: string}
			catalogues: _
		}
		tests:     {[string]: #Test}
		decisions: {[string]: {note?: string}}
	}
}

_designMd:   _ @embed(file="DESIGN.md", type=text)
_catalogues: _ @embed(glob="messages/*.json")

code: #App & {
	state: entities: {
		FactoryRun: {
			id:         "0xa1b2c3d4e5f60718"
			table:      "factory_run"
			durability: "server"
			access: {scope: "internal"}
			fields: [
				{ordinal: 1, name: "id", type: "uuid", pk: true},
				{ordinal: 2, name: "issue_key", type: "string", cel: "this.matches('^[A-Z]+-[0-9]+$')"},
				{ordinal: 3, name: "cap_usd", type: "double", cel: "this > 0.0"},
				{ordinal: 4, name: "status", type: "string", cel: "this in ['admitted', 'implementing', 'verifying', 'verified', 'refused']"},
			]
		}
		ActorAssignment: {
			id:         "0xb2c3d4e5f6071829"
			table:      "actor_assignment"
			durability: "server"
			access: {scope: "internal"}
			fields: [
				{ordinal: 1, name: "id", type: "uuid", pk: true},
				{ordinal: 2, name: "run_id", type: "uuid"},
				{ordinal: 3, name: "role", type: "string", cel: "this in ['implement', 'verify']"},
				{ordinal: 4, name: "worker_slot", type: "string", cel: "this in ['worker-a', 'worker-b']"},
				{ordinal: 5, name: "inject_credential", type: "bool"},
			]
		}
		IsolationProbe: {
			id:         "0xc3d4e5f60718293a"
			table:      "isolation_probe"
			durability: "server"
			access: {scope: "internal"}
			fields: [
				{ordinal: 1, name: "id", type: "uuid", pk: true},
				{ordinal: 2, name: "run_id", type: "uuid"},
				{ordinal: 3, name: "uid", type: "int32", cel: "this == 1000"},
				{ordinal: 4, name: "ssl_verify_result", type: "int32", cel: "this == 0"},
				{ordinal: 5, name: "all_blocked", type: "bool", cel: "this == true"},
			]
		}
	}

	surface: {
		screens: {
			queue: {
				title:  "Queue"
				route:  "/"
				label:  "nav_queue"
				states: ["empty", "populated"]
				paths: admit: {states: ["empty", "populated"], accepts: ["accept-admit"]}
			}
			detail: {
				title:  "Run Detail"
				route:  "/runs/:id"
				label:  "nav_detail"
				states: ["populated"]
				paths: verify: {states: ["populated", "populated"], accepts: ["accept-placement", "accept-sanitize", "accept-isolation"]}
			}
		}
		design: preset: "press"
	}

	meta: {
		name:        "factory-workload"
		description: "Multi-node Agent Substrate software factory workload."
		ir: sha256:  "2ee30ff76ae02a9e1a193993784eb859dcc2b77f0051f736b250833b57f23723"
		i18n: {
			default: "en"
			locales: {
				en: path: "en"
			}
			catalogues: _catalogues
		}
		tests: {
			"test-admit-cap": {
				of:      "FactoryRun"
				accepts: ["accept-admit"]
				cel:     "input.cap_usd > 0.0"
			}
			"test-actor-split": {
				of:      "ActorAssignment"
				accepts: ["accept-placement"]
				cel:     "input.role == 'verify' ? !input.inject_credential : input.worker_slot == 'worker-a'"
			}
			"test-bundle-sanitize": {
				of:      "FactoryRun"
				accepts: ["accept-sanitize"]
				cel:     "!input.has_github_change && input.secret_findings == 0"
			}
			"test-isolation-verdict": {
				of:      "IsolationProbe"
				accepts: ["accept-isolation"]
				cel:     "input.uid == 1000 && input.ssl_verify_result == 0 && input.all_blocked"
			}
		}
		decisions: {
			"decision-escape-hatches": {note: "none"}
			"decision-least-privilege-egress": {note: "Actor 1 injects OAuth token via atenet-egress; Actor 2 has zero credential access."}
		}
	}
}
