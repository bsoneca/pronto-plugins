// The flow's schema (schema.cue) held to what a repository may write: `cue vet -c=false ./devflow`.
// A check that fails is a conflict, so the vet fails; a refusal is a value the schema must make
// an error (`== _|_`). Bind a unification to a field before reading a field off it
// (`_x: #D & {...}`, then `_x.f == _|_`): read inline, cue v0.18 does not terminate.
package devflow

import "encoding/json"

// A repository whose board exists already: no cluster, so `connect plane` installs nothing.
_existing: #DevFlow & {
	board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
	token: project: "acme-prod"
}
existing: {
	noCluster: (_existing.cluster == _|_) & true
	kind:      _existing.board.kind & "plane"
	chart:     _existing.board.chart & "1.8.6"
	// A token with no kind is Secret Manager's, with the default secret.
	token: _existing.token & {kind: "secret-manager", project: "acme-prod", secret: "plane-api-token"}
	// Its states and roles are the flow's.
	states:    len(_existing.states) & 9
	waitLabel: _existing.waitLabel & "waits-release"
	roles: _existing.roles & {backlog: "Backlog", implementing: "Implementing", cancelled: "Cancelled"}
}

// The token read from the environment: the variable PLANE_TOKEN unless it names another.
_env: #DevFlow & {
	board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
	token: kind: "env"
}
_envNamed: #DevFlow & {
	board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
	token: {kind: "env", name: "ACME_PLANE_TOKEN"}
}
// Bound to a name first: a missing field read off a disjunction unified inline and compared to _|_
// (`(#DevFlow & {...}).x == _|_`) does not terminate on cue v0.18.
_needsProject: #DevFlow & {token: kind: "secret-manager"}
envToken: {
	default: _env.token & {kind: "env", name: "PLANE_TOKEN"}
	named: _envNamed.token & {kind: "env", name: "ACME_PLANE_TOKEN"}
	// An env token has no Secret Manager project, and a Secret Manager token needs one.
	noProject: (_env.token.project == _|_) & true
	// The token cannot be exported without it: reading the absent field would be _|_ even if it
	// were optional.
	needsProject: (json.Marshal(_needsProject.token) == _|_) & true
	// Another kind of token is refused.
	refused: ((#DevFlow & {token: kind: "vault"}).token == _|_) & true
}

// States and roles of the repository's own: every role names one of them.
_custom: #DevFlow & {
	board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
	token: kind: "env"
	states: [
		{name: "Intake", group: "backlog", color: "#a3a3a3", means: "waiting"},
		{name: "Triage", group: "unstarted", color: "#60a5fa", means: "being refined"},
		{name: "To do", group: "unstarted", color: "#3b82f6", means: "refined"},
		{name: "In dev", group: "started", color: "#f59e0b", means: "building"},
		{name: "In review", group: "started", color: "#8b5cf6", means: "pull request open"},
		{name: "Merged", group: "completed", color: "#22c55e", means: "merged"},
		{name: "Shipped", group: "completed", color: "#14b8a6", means: "released"},
		{name: "Closed", group: "completed", color: "#15803d", means: "in production"},
		{name: "Dropped", group: "cancelled", color: "#ef4444", means: "will not be done"},
	]
	roles: {backlog: "Intake", refine: "Triage", ready: "To do", implementing: "In dev", review: "In review", live: "Shipped", done: "Closed", cancelled: "Dropped"}
}
customStates: {
	count: len(_custom.states) & 9
	first: _custom.states[0].name & "Intake"
	roles: _custom.roles & {backlog: "Intake", implementing: "In dev", merged: "Merged", done: "Closed"}
	// A role the repository leaves alone keeps the flow's name, which its states hold here.
	kept: _custom.roles.merged & "Merged"
}
// A role naming a state its states do not hold is refused. (A custom list that leaves a default
// role without its state is not an error here but is not concrete: `cue export` refuses it, saying
// which role names none of the states.)
refusals: {
	missingState: ((#DevFlow & {roles: ready: "Nowhere"}).roles == _|_) & true
	// The flow's states with a role renamed to a state that is not among them.
	renamedOnly: ((#DevFlow & {roles: implementing: "In dev"}).roles == _|_) & true
}

// The board's earlier name, plane: it vets, and is a board of kind plane.
_old: #DevFlow & {
	plane: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
	token: {project: "acme-prod", secret: "acme-token"}
}
oldShapes: {
	board: _old.board & {kind: "plane", host: "plane.example.com", workspace: "acme", project: identifier: "ACME", chart: "1.8.6"}
	plane: _old.plane & {kind: "plane"}
	token: _old.token & {kind: "secret-manager", project: "acme-prod", secret: "acme-token"}
	// Writing both is fine while they say the same, and refused when they differ.
	both: ((#DevFlow & {plane: {host: "a.example.com", workspace: "w", project: {name: "n", identifier: "AB"}}, board: host: "a.example.com"}).board.host & "a.example.com")
	differ: ((#DevFlow & {plane: {host: "a.example.com", workspace: "w", project: {name: "n", identifier: "AB"}}, board: host: "b.example.com"}).board == _|_) & true
}

// github-projects: a GitHub Projects (v2) project owned by `workspace` (a GitHub login, upper case
// allowed), its issues in `repository`, on github.com (written or not); another kind is refused.
_gh: #DevFlow & {board: {kind: "github-projects", workspace: "Acme-Co", repository: "Acme-Co/shop", project: {name: "shop", identifier: "SHOP"}}, token: {kind: "env", name: "GH_PROJECTS_TOKEN"}}
boardKinds: {
	gh:      _gh.board.kind & "github-projects"
	ghHost:  _gh.board.host & "github.com"
	ghOwner: _gh.board.workspace & "Acme-Co"
	ghRepo:  _gh.board.repository & "Acme-Co/shop"
	ghElsewhere: ((#DevFlow & {board: {kind: "github-projects", host: "ghe.example.com", workspace: "a", repository: "a/b", project: {name: "b", identifier: "AB"}}}).board == _|_) & true
	ghBadRepo: ((#DevFlow & {board: {kind: "github-projects", workspace: "a", repository: "no-slash", project: {name: "b", identifier: "AB"}}}).board == _|_) & true
	planeLower: ((#DevFlow & {board: {host: "p.example.com", workspace: "Acme", project: {name: "n", identifier: "AB"}}}).board == _|_) & true
	// Read off the definition: a conflicting kind in a unified #DevFlow raises an error the comparison
	// does not catch on cue v0.18 (the board's `if kind == ...` conditions read it).
	refused: ((#DevFlow.board.kind & "jira") == _|_) & true
}

// Priorities: the flow's, and a repository's words for any of them.
_prio: #DevFlow & {priorities: P0: plane: "critical"}
priorities: {
	default: _existing.priorities.P1.plane & "high"
	own:     _prio.priorities.P0.plane & "critical"
	kept:    _prio.priorities.P0.does & _existing.priorities.P0.does
	others:  _prio.priorities.P3.plane & "low"
}

// The queue and its time zone (PRONTO-658): defaults, a repository's own, and a written `sprint`
// that still vets and only lends its time zone.
_queue: #DevFlow & {queue: {starvingDays: 5, mergedDays: 14}, timeZone: "Europe/Lisbon"}
_oldSprint: #DevFlow & {sprint: {ends: "18:00", perPerson: 3, timeZone: "America/New_York"}}
queueFlow: {
	starving: _queue.queue.starvingDays & 5
	merged:   _queue.queue.mergedDays & 14
	timeZone: _queue.timeZone & "Europe/Lisbon"
	carried:  _oldSprint.timeZone & "America/New_York"
	orderDefault: (#DevFlow & {}).queue.order & "ready"
	jumpDefault: (#DevFlow & {}).queue.jump & ["P0", "P1"]
	childrenOff: (#DevFlow & {}).queue.childrenAtUmbrella & false
	orderFiled: (#DevFlow & {queue: {order: "filed", childrenAtUmbrella: true}}).queue.order & "filed"
	orderRefused: ((#DevFlow & {queue: order: "newest"}).queue == _|_) & true
	jumpP0Only: (#DevFlow & {queue: jump: ["P0"]}).queue.jump & ["P0"]
	jumpP2: (#DevFlow & {queue: jump: ["P2"]}).queue.jump & ["P2"]
	jumpRefused: ((#DevFlow & {queue: jump: ["P5"]}).queue == _|_) & true
	starvingRefused: ((#DevFlow & {queue: starvingDays: 0}).queue == _|_) & true
}

// The factory lane (`factory?`): absent, so routing off, in a repository that writes no block; a
// repository that names one gets the schema's defaults for the fields it leaves.
_factory: #DevFlow & {factory: {lanes: 1, modules: ["brawl-chess"]}}
factoryLane: {
	absent: (_existing.factory == _|_) & true
	lanes:  _factory.factory.lanes & 1
	modules: _factory.factory.modules & ["brawl-chess"]
	label:   _factory.factory.label & "factory"
	optOut:  _factory.factory.optOut & "no-factory"
	bugs:    _factory.factory.bugs & ["P3"]
	titles:  _factory.factory.titles & ["^Remove flag ", "^Retire flag ", "^Rename "]
	// A block that names only its modules is off until `lanes` says otherwise.
	offDefault: (#DevFlow & {factory: modules: ["brawl-chess"]}).factory.lanes & 0
	negative: ((#DevFlow & {factory: {lanes: -1, modules: ["a"]}}).factory == _|_) & true
}

// A repository's devflow/devflow.cue, as written at the time of PRONTO-142: it still vets and every
// value it had is what it was, under the new fields (board beside plane, a token of kind
// secret-manager, the flow's roles).
_pronto: #DevFlow & {
	plane: {
		host:      "plane.example.com"
		workspace: "pronto"
		project: {name: "pronto", identifier: "PRONTO"}
	}
	cluster: {
		context: "node"
		ssh:     "pronto@203.0.113.10"
		tunnel:  "00000000-0000-4000-8000-000000000000"
	}
	token: project: "brawl-chess"
	team: {engineers: 4, sre: 1, product: 1}
	sprint: {ends: "18:00", perPerson: 3}
}
pronto: {
	board: _pronto.board & {kind: "plane", host: "plane.example.com", workspace: "pronto", project: {name: "pronto", identifier: "PRONTO"}, chart: "1.8.6"}
	plane: _pronto.plane & {host: "plane.example.com", workspace: "pronto", project: {name: "pronto", identifier: "PRONTO"}, chart: "1.8.6"}
	cluster: _pronto.cluster & {context: "node", ssh: "pronto@203.0.113.10", namespace: "plane", tunnel: "00000000-0000-4000-8000-000000000000", apiPort: 26443}
	token: _pronto.token & {kind: "secret-manager", project: "brawl-chess", secret: "plane-api-token"}
	team: _pronto.team & {engineers: 4, sre: 1, architect: 1, product: 1}
	queue: _pronto.queue & {starvingDays: 3, mergedDays: 7}
	timeZone: _pronto.timeZone & "America/Sao_Paulo"
	infra: _pronto.infra & ["infra"]
	// The architect seat (the owner, 2026-11-14): one by default, its issues in the module design.
	design: _pronto.design & ["design"]
	architectModel: _pronto.architectModel & "opus"
	architectRefused: ((#DevFlow & {team: architect: -1}).team == _|_) & true
	chore: _pronto.chore & "chore"
	states: [for s in _pronto.states {s.name}] & ["Backlog", "Refine", "Ready", "Implementing", "Review", "Merged", "Live", "Done", "Cancelled"]
	roles: _pronto.roles & {backlog: "Backlog", refine: "Refine", ready: "Ready", implementing: "Implementing", review: "Review", merged: "Merged", live: "Live", done: "Done", cancelled: "Cancelled"}
}

// The inbox (PRONTO-544): absent, the board is as it was; present, its defaults hold.
_inbox: #DevFlow & {
	board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
	token: project: "acme-prod"
	suggestions: {project: "SUGEST", from: ["aprende"]}
}
suggestions: {
	absent:  (_existing.suggestions == _|_) & true
	project: _inbox.suggestions.project & "SUGEST"
	from: _inbox.suggestions.from & ["aprende"]
	name:      _inbox.suggestions.name & "Suggestions"
	staleDays: _inbox.suggestions.staleDays & 14
	label:     _inbox.suggestions.label & "suggestion"
	states: [for s in _inbox.suggestions.states {s.name}] & ["Suggested", "Refine", "Cancelled"]
	own: (#DevFlow & {
		board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
		token: project: "acme-prod"
		suggestions: {project: "IDEAS", from: ["a", "b"], staleDays: 7}
	}).suggestions.staleDays & 7
	lowerCase: ((#DevFlow & {suggestions: {project: "sugest", from: ["aprende"]}}).suggestions == _|_) & true
	noApps: ((#DevFlow & {suggestions: {project: "SUGEST", from: []}}).suggestions == _|_) & true
	notPlane: ((#DevFlow & {
		board: {kind: "github-projects", workspace: "acme", repository: "acme/acme", project: {name: "acme", identifier: "ACME"}}
		suggestions: {project: "SUGEST", from: ["aprende"]}
	}).suggestions == _|_) & true
	sameAsBoard: ((#DevFlow & {
		board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}
		suggestions: {project: "ACME", from: ["aprende"]}
	}).suggestions == _|_) & true
}

// The pull request watch: pronto and pronto-plugins, idle after an hour, unless the repository writes its own.
prsWatch: {
	default: _existing.prs & {repos: ["bsoneca/pronto", "bsoneca/pronto-plugins"], idleHours: 1}
	own:     (_existing & {prs: {repos: ["acme/app"], idleHours: 2}}).prs & {repos: ["acme/app"], idleHours: 2}
	// A repository that is not owner/name is refused.
	refused: ((#DevFlow & {prs: repos: ["acme"]}).prs == _|_) & true
}

// The pending-flags watch: bsoneca/pronto's apps, with the one flag the owner holds seeded, unless the repository writes its own.
flagsWatch: {
	default: _existing.flagsRepo & "bsoneca/pronto"
	seeded:  _existing.flagsHeld[0] & {app: "brawl-chess", flag: "capture_fights"}
	own:     (_existing & {flagsHeld: [{app: "acme", flag: "beta", why: "not yet"}]}).flagsHeld[0].app & "acme"
	none:    len((_existing & {flagsHeld: []}).flagsHeld) & 0
}

// The alerts watch: absent unless a repository writes it; its defaults, its projects held to a project id's shape, its priorities.
alertsWatch: {
	absent:   (_existing.alerts == _|_) & true
	_alerts:  (_existing & {alerts: {projects: ["brawl-chess"]}}).alerts
	defaults: _alerts & {flapOpens: 3, flapCloseMin: 30, staleHours: 24, apps: {}, ignore: [], sources: [], priority: {outage: "urgent", flapping: "high", stale: "medium"}}
	own: (_existing & {alerts: {projects: ["brawl-chess", "demo-proj"], flapOpens: 5, staleHours: 12, apps: {battlechess: "brawl-chess"}, ignore: ["ume_rental"], sources: [{prefix: "", cue: "infra/gcp/prodwatch.cue"}], priority: {outage: "high"}}}).alerts & {ignore: ["ume_rental"], flapOpens: 5, staleHours: 12, priority: {outage: "high", flapping: "high", stale: "medium"}, apps: battlechess: "brawl-chess"}
	// A project that is no project id, a threshold that is not above zero, a source whose file is no name: refused.
	badProject:   ((_existing & {alerts: {projects: ["Brawl Chess"]}}).alerts == _|_) & true
	shortProject: ((_existing & {alerts: {projects: ["abc"]}}).alerts == _|_) & true
	badOpens:     ((_existing & {alerts: {projects: ["brawl-chess"], flapOpens: 0}}).alerts == _|_) & true
	badHours:     ((_existing & {alerts: {projects: ["brawl-chess"], staleHours: -1}}).alerts == _|_) & true
	badSource:    ((_existing & {alerts: {projects: ["brawl-chess"], sources: [{prefix: "x", cue: 3}]}}).alerts == _|_) & true
}

// The weekly usage limit (PRONTO-3334): every default holds, and what breaks the stages' order is refused.
_usage: (#DevFlow & {board: {host: "plane.example.com", workspace: "acme", project: {name: "acme", identifier: "ACME"}}}).usage
usageDefaults: {
	stages:        _usage.stages & [{from: 70, engineers: 3}, {from: 85, engineers: 0}]
	pace:          _usage.pace & {points: 10, engineers: 3}
	staleHours:    _usage.staleHours & 3
	contextTokens: _usage.contextTokens & 120000
}
usageRefused: {
	descending:   ((#DevFlow & {usage: stages: [{from: 85, engineers: 0}, {from: 70, engineers: 3}]}).usage == _|_) & true
	risingEngine: ((#DevFlow & {usage: stages: [{from: 70, engineers: 1}, {from: 85, engineers: 2}]}).usage == _|_) & true
	overHundred:  ((#DevFlow & {usage: stages: [{from: 101, engineers: 0}]}).usage == _|_) & true
}

// A Buzz block (PRONTO-3398): a route names a declared channel, a key is 64 hex digits, the secret is a devflow/secrets.*.enc.yaml.
_buzzUuid: "0b1c2d3e-4f50-4a6b-8c7d-9e0f1a2b3c4d"
_buzzKey:  "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
// Each value is a default, so a refusal below overrides one.
_buzzOk: {relay: *"wss://buzz.example.com" | _, bot: {pubkey: _buzzKey, name: "flow"}, owner: *_buzzKey | _, secret: *"devflow/secrets.buzz.enc.yaml" | _, channels: dev: _buzzUuid, routes: {prMerged: "dev", released: *"dev" | _}}
_buzz:           #Buzz & _buzzOk
buzz: {
	routed:     _buzz.routes.prMerged & "dev"
	secret:     _buzz.secret & "devflow/secrets.buzz.enc.yaml"
	listens:    _buzz.listen & ["dev"]
	model:      _buzz.model & "sonnet"
	files:      _buzz.fileIssues & {perDay: 5, state: "Backlog", label: "buzz"}
	// Issues the bot files for the owner go through the board at high priority (the owner, 2026-12-09).
	priority: _buzz.fileIssues.priority & "P1"
	undeclared: ((#Buzz & {_buzzOk, routes: released: "ops"}).routes.released == _|_) & true
	shortKey:   ((#Buzz & {_buzzOk, owner: "0123abcd"}).owner == _|_) & true
	badSecret:  ((#Buzz & {_buzzOk, secret: "secrets/buzz.yaml"}).secret == _|_) & true
	badPeer:    ((#Buzz & {_buzzOk, peers: [{name: "a b", pubkey: _buzzKey, why: "x"}]}).peers == _|_) & true
	perDay:     (#Buzz & {_buzzOk, fileIssues: perDay: 3}).fileIssues.perDay & 3
	noPerDay:   ((#Buzz & {_buzzOk, fileIssues: perDay: 0}).fileIssues == _|_) & true
	notWss:     ((#Buzz & {_buzzOk, relay: "https://buzz.example.com"}).relay == _|_) & true
}
