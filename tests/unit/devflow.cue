// The dev flow's rules (devflow/flow.js): which issue a pull request is, where each event moves an
// issue, an issue's flag, the agent cap, P0..P3, and the queue Ready issues are pulled from (PRONTO-658). They reason in
// roles (backlog, refine, ready, implementing, review, merged, live, done, cancelled); a
// repository's names for its states are mapped to roles and back (roleOf, nameOf).
package unit

// The state ids of the stage cases and the role each plays; `s-gone` plays none.
_stateRoles: {"s-refine": "refine", "s-ready": "ready", "s-impl": "implementing", "s-review": "review", "s-merged": "merged", "s-live": "live", "s-done": "done"}

// Two issues done in the first week of November (A: 4.5d, B: 2.5d), and one sent back from Merged.
_flowA: {key: "A-1", createdAt: "2026-11-01T00:00:00Z", moves: [
	{to: "s-ready", at: "2026-11-01T12:00:00Z"}, {to: "s-impl", at: "2026-11-02T00:00:00Z"}, {to: "s-review", at: "2026-11-03T00:00:00Z"}, {to: "s-merged", at: "2026-11-03T12:00:00Z"}, {to: "s-done", at: "2026-11-05T12:00:00Z"},
]}
_flowB: {key: "A-2", createdAt: "2026-11-04T00:00:00Z", moves: [
	{to: "s-refine", at: "2026-11-04T00:00:00Z"}, {to: "s-ready", at: "2026-11-04T06:00:00Z"}, {to: "s-impl", at: "2026-11-04T12:00:00Z"}, {to: "s-review", at: "2026-11-05T12:00:00Z"}, {to: "s-merged", at: "2026-11-06T00:00:00Z"}, {to: "s-done", at: "2026-11-06T12:00:00Z"},
]}
_flowBounced: {key: "A-3", createdAt: "2026-11-03T00:00:00Z", moves: [
	{to: "s-impl", at: "2026-11-04T00:00:00Z"}, {to: "s-merged", at: "2026-11-04T12:00:00Z"}, {to: "s-impl", at: "2026-11-05T00:00:00Z"}, {to: "s-merged", at: "2026-11-05T12:00:00Z"},
]}

cases: {
	"a pull request's issue is the key in its title, else its branch, written the board's way": {suite: "devflow", steps: [
		{call: "devflow.keyOf", args: ["PRONTO", "PRONTO-123: army pick lists usable armies", "fix/x"], expect: "PRONTO-123"},
		{call: "devflow.keyOf", args: ["PRONTO", "brawl-chess: a fix", "pronto-0042/army-pick"], expect: "PRONTO-42", why: "branches are lower case; the number loses its zeros"},
		{call: "devflow.keyOf", args: ["PRONTO", "[pronto-7] fix", ""], expect: "PRONTO-7"},
		{call: "devflow.keyOf", args: ["PRONTO", "MYPRONTO-12 is another project's", "PRONTO-123x"], expect: null, why: "a key is a whole word"},
		{call: "devflow.keyOf", args: ["PRONTO", "no key", null], expect: null},
	]}
	"a pull request moves its issue (a role) forward, never back, but for a pull request closed unmerged": {suite: "devflow", steps: [
		{call: "devflow.moveFor", args: ["opened", "implementing"], expect: "review"},
		{call: "devflow.moveFor", args: ["opened", "ready"], expect: "review", why: "a session may open its pull request before the board heard it started"},
		{call: "devflow.moveFor", args: ["merged", "review"], expect: "merged"},
		{call: "devflow.moveFor", args: ["reopened", "merged"], expect: null},
		{call: "devflow.moveFor", args: ["merged", "live"], expect: null, why: "a second pull request for a released issue leaves it Live"},
		{call: "devflow.moveFor", args: ["closed", "review"], expect: "implementing"},
		{call: "devflow.moveFor", args: ["closed", "merged"], expect: null},
		{call: "devflow.moveFor", args: ["merged", "cancelled"], expect: null, why: "a cancelled issue is never moved"},
	]}
	"a release makes Merged Live; a flip makes it Done, and its rollback Live again": {suite: "devflow", steps: [
		{call: "devflow.moveFor", args: ["released", "merged"], expect: "live"},
		{call: "devflow.moveFor", args: ["released", "review"], expect: null},
		{call: "devflow.moveFor", args: ["flipped", "live"], expect: "done"},
		{call: "devflow.moveFor", args: ["flipped", "merged"], expect: "done", why: "an app released outside release-cron never says released"},
		{call: "devflow.moveFor", args: ["flipped", "implementing"], expect: null},
		{call: "devflow.moveFor", args: ["rolledback", "done"], expect: "live"},
		{call: "devflow.moveFor", args: ["rolledback", "live"], expect: null},
	]}
	"an issue with no flag is Done when it is released (a bug fix) or merged (infra, plugins); a flagged one when its flag flips": {suite: "devflow", steps: [
		{call: "devflow.doneAt", args: ["army_pick_usable", ["brawl-chess"], ["infra"]], expect: "flip"},
		{call: "devflow.doneAt", args: [null, ["brawl-chess"], ["infra"]], expect: "release", why: "a bug fix: PRONTO-1, released 2026-11-08 11:45 BRT as c9ecd1f7"},
		{call: "devflow.doneAt", args: [null, [], ["infra"]], expect: "release"},
		{call: "devflow.doneAt", args: [null, ["infra"], ["infra"]], expect: "merge"},
		{call: "devflow.doneAt", args: [null, ["plugins"], ["infra"]], expect: "merge"},
		{call: "devflow.moveFor", args: ["released", "merged", "release"], expect: "done", why: "a flagless bug fix is finished by its release"},
		{call: "devflow.moveFor", args: ["released", "live", "release"], expect: "done"},
		{call: "devflow.moveFor", args: ["released", "review", "release"], expect: null},
		{call: "devflow.moveFor", args: ["released", "merged", "flip"], expect: "live", why: "a flagged issue waits for its flip"},
		{call: "devflow.moveFor", args: ["merged", "review", "merge"], expect: "done", why: "infra and plugins: nothing release-cron ships"},
		{call: "devflow.moveFor", args: ["merged", "review", "release"], expect: "merged"},
		{call: "devflow.moveFor", args: ["merged", "done", "merge"], expect: null},
	]}
	"a GitHub action is the flow's event: a closed pull request that merged is merged": {suite: "devflow", steps: [
		{call: "devflow.prEvent", args: ["closed", true], expect: "merged"},
		{call: "devflow.prEvent", args: ["closed", false], expect: "closed"},
		{call: "devflow.prEvent", args: ["synchronize", false], expect: null},
	]}
	"an issue's flag is its own Flag: line, in HTML or text": {suite: "devflow", steps: [
		{call: "devflow.flagOf", args: ["<p>Objective: x</p><p>Flag: army_pick_usable</p>"], expect: "army_pick_usable"},
		{call: "devflow.flagOf", args: ["Objective\nFlag: `card_chess`\n"], expect: "card_chess"},
		{call: "devflow.flagOf", args: ["<p>The Flag: line is missing</p>"], expect: null},
		{call: "devflow.flagOf", args: [null], expect: null},
	]}
	"an issue starts while its lane has a free slot; a P0 starts regardless": {suite: "devflow", steps: [
		{call: "devflow.mayStart", args: [1, 2, "high", "engineer"], expect: {ok: true, why: "engineer slot 2 of 2"}},
		{call: "devflow.mayStart", args: [2, 2, "medium", "engineer"], expect: {ok: false, why: "all 2 engineer slots are busy"}},
		{call: "devflow.mayStart", args: [0, 0, "high", "SRE"], expect: {ok: false, why: "the team has no SRE"}},
		{call: "devflow.mayStart", args: [0, 1, "high", "architect"], expect: {ok: true, why: "architect slot 1 of 1"}},
		{call: "devflow.mayStart", args: [1, 1, "medium", "architect"], expect: {ok: false, why: "all 1 architect slots are busy"}},
		{call: "devflow.mayStart", args: [9, 2, "urgent", "engineer"]}, {pick: ["ok"], expect: [true]},
	]}
	"a slot reserved for features takes only a feature; the others take any issue": {suite: "devflow", steps: [
		{call: "devflow.mayStart", args: [5, 9, "high", "engineer", "urgent", {reserved: 3, featureBusy: 0, feature: false}], expect: {ok: true, why: "engineer slot 6 of 9"}},
		{call: "devflow.mayStart", args: [6, 9, "high", "engineer", "urgent", {reserved: 3, featureBusy: 0, feature: false}], expect: {ok: false, reserved: true, why: "the 6 engineer slots open to any issue are busy; 3 are kept for feature issues"}},
		{call: "devflow.mayStart", args: [6, 9, "high", "engineer", "urgent", {reserved: 3, featureBusy: 0, feature: true}], expect: {ok: true, why: "engineer slot 7 of 9"}, why: "a feature takes a reserved slot"},
		{call: "devflow.mayStart", args: [8, 9, "high", "engineer", "urgent", {reserved: 3, featureBusy: 3, feature: false}], expect: {ok: true, why: "engineer slot 9 of 9"}, why: "features in three slots: the other six are all that is left, and one is free"},
		{call: "devflow.mayStart", args: [9, 9, "high", "engineer", "urgent", {reserved: 3, featureBusy: 3, feature: true}], expect: {ok: false, why: "all 9 engineer slots are busy"}},
		{call: "devflow.mayStart", args: [9, 9, "urgent", "engineer", "urgent", {reserved: 3, featureBusy: 0, feature: false}]}, {pick: ["ok"], expect: [true], why: "a P0 starts past the slots"},
		{call: "devflow.mayStart", args: [1, 2, "high", "engineer", "urgent", {reserved: 5, featureBusy: 0, feature: false}], expect: {ok: false, reserved: true, why: "the 0 engineer slots open to any issue are busy; 2 are kept for feature issues"}, why: "reserving more than the slots reserves them all"},
		{call: "devflow.featureOf", args: [["l-feature", "l-x"], "l-feature"], expect: true},
		{call: "devflow.featureOf", args: [["l-x"], "l-feature"], expect: false},
		{call: "devflow.featureOf", args: [["l-feature"], null], expect: false, why: "a board with no feature label has no features"},
	]}
	"a lane pulls a P0 bug, then a P1 bug, then the issue that became Ready first": {suite: "devflow", steps: [
		{call: "devflow.pullOrder", args: [[
			{key: "K-3", sequence: 3, jump: false, readyAt: "2026-11-12T10:00:00Z"},
			{key: "K-9", sequence: 9, jump: false, readyAt: "2026-11-10T10:00:00Z"},
			{key: "K-5", sequence: 5, jump: true, readyAt: "2026-11-16T10:00:00Z"},
			{key: "K-1", sequence: 1, jump: false, readyAt: "2026-11-12T10:00:00Z"},
		]]}, {pick: ["0.key", "1.key", "2.key", "3.key"], expect: ["K-5", "K-9", "K-1", "K-3"], why: "the jump first; then Ready time, whatever the number; a tie by number"},
		{call: "devflow.pullOrder", args: [[{key: "K-2", sequence: 2, jump: false}, {key: "K-1", sequence: 1, jump: false, readyAt: "2026-11-12T10:00:00Z"}]]}, {pick: ["0.key"], expect: ["K-1"], why: "an issue with no Ready time comes last"},
		{call: "devflow.pullOrder", args: [[
			{key: "K-2", sequence: 2, jump: true, p0: false, readyAt: "2026-11-10T10:00:00Z"},
			{key: "K-8", sequence: 8, jump: true, p0: true, readyAt: "2026-11-16T10:00:00Z"},
			{key: "K-6", sequence: 6, jump: false, readyAt: "2026-11-11T10:00:00Z"},
			{key: "K-4", sequence: 4, jump: false, readyAt: "2026-11-11T10:00:00Z"},
		]]}, {pick: ["0.key", "1.key", "2.key", "3.key"], expect: ["K-8", "K-2", "K-4", "K-6"], why: "a P0 bug before a P1 bug even if it became Ready later; equal Ready times: the number decides"},
		{call: "devflow.pullOrder", args: [[]], expect: []},
		{call: "devflow.pullOrder", args: [[
			{key: "K-9", sequence: 9, jump: false, readyAt: "2026-11-14T10:00:00Z", filedAt: "2026-11-14T10:00:00Z"},
			{key: "K-5", sequence: 5, jump: false, readyAt: "2026-11-15T10:00:00Z", filedAt: "2026-11-01T10:00:00Z"},
			{key: "K-7", sequence: 7, jump: true, p0: false, readyAt: "2026-11-16T10:00:00Z", filedAt: "2026-11-20T10:00:00Z"},
		], "filed"]}, {pick: ["0.key", "1.key", "2.key"], expect: ["K-7", "K-5", "K-9"], why: "order filed: the jump, then the oldest filed, not the first Ready"},
		{call: "devflow.pullOrder", args: [[
			{key: "K-9", sequence: 9, jump: false, readyAt: "2026-11-14T10:00:00Z", filedAt: "2026-11-14T10:00:00Z"},
			{key: "K-5", sequence: 5, jump: false, readyAt: "2026-11-15T10:00:00Z", filedAt: "2026-11-01T10:00:00Z"},
		], "ready"]}, {pick: ["0.key", "1.key"], expect: ["K-9", "K-5"], why: "order ready ignores filedAt"},
		{call: "devflow.pullOrder", args: [[
			{key: "K-3", sequence: 3, jump: false, filedAt: "2026-11-03T10:00:00Z"},
			{key: "K-10", sequence: 10, umbrella: 2, jump: false, filedAt: "2026-11-02T10:00:00Z"},
			{key: "K-9", sequence: 9, umbrella: 2, jump: false, filedAt: "2026-11-02T10:00:00Z"},
			{key: "K-4", sequence: 4, jump: false},
		], "filed"]}, {pick: ["0.key", "1.key", "2.key", "3.key"], expect: ["K-9", "K-10", "K-3", "K-4"], why: "children at the umbrella's time, siblings by number; no filing time comes last"},
	]}
	"filed order: equal filing times, the umbrella's number decides before the issue's own": {suite: "devflow", steps: [
		{call: "devflow.pullOrder", args: [[
			{key: "K-5", sequence: 5, umbrella: 8, jump: false, filedAt: "2026-11-02T10:00:00Z"},
			{key: "K-6", sequence: 6, umbrella: 7, jump: false, filedAt: "2026-11-02T10:00:00Z"},
		], "filed"]}, {pick: ["0.key", "1.key"], expect: ["K-6", "K-5"]},
	]}
	"filedPlace puts a child at its umbrella's place only when asked, one level, and not on a cycle": {suite: "devflow", steps: [
		{call: "devflow.filedPlace", args: [{id: "c", sequence_id: 9, created_at: "2026-11-21T10:00:00Z", parent: "u"}, [{id: "u", sequence_id: 2, created_at: "2026-11-02T10:00:00Z", parent: "g"}, {id: "g", sequence_id: 1, created_at: "2026-11-01T10:00:00Z"}], true], expect: {filedAt: "2026-11-02T10:00:00Z", umbrella: 2}, why: "one level: the umbrella's, not its parent's"},
		{call: "devflow.filedPlace", args: [{id: "c", sequence_id: 9, created_at: "2026-11-21T10:00:00Z", parent: "u"}, [{id: "u", sequence_id: 2, created_at: "2026-11-02T10:00:00Z"}], false], expect: {filedAt: "2026-11-21T10:00:00Z", umbrella: 9}, why: "off: its own"},
		{call: "devflow.filedPlace", args: [{id: "c", sequence_id: 9, created_at: "2026-11-21T10:00:00Z", parent: "x"}, [], true], expect: {filedAt: "2026-11-21T10:00:00Z", umbrella: 9}, why: "a parent not listed"},
		{call: "devflow.filedPlace", args: [{id: "a", sequence_id: 1, created_at: "2026-11-01T10:00:00Z", parent: "b"}, [{id: "b", sequence_id: 2, created_at: "2026-11-02T10:00:00Z", parent: "a"}], true], expect: {filedAt: "2026-11-02T10:00:00Z", umbrella: 2}, why: "a cycle ends after one step"},
		{call: "devflow.filedPlace", args: [{id: "c", sequence_id: 9, created_at: "2026-11-21T10:00:00Z", parent: "u"}, [{id: "u", sequence_id: 2}], true], expect: {filedAt: "2026-11-21T10:00:00Z", umbrella: 2}, why: "an umbrella with no creation time: the child's own"},
	]}
	"an issue became Ready at its latest move into Ready, else when it was made": {suite: "devflow", steps: [
		{call: "devflow.readySince", args: [[{to: "s-ready", at: "2026-11-10T10:00:00Z"}, {to: "s-impl", at: "2026-11-11T10:00:00Z"}, {to: "s-ready", at: "2026-11-13T09:00:00Z"}], "s-ready", "2026-11-01T00:00:00Z"], expect: "2026-11-13T09:00:00.000Z", why: "bounced back to Ready: the current stay counts"},
		{call: "devflow.readySince", args: [[{to: "s-refine", at: "2026-11-10T10:00:00Z"}], "s-ready", "2026-11-01T00:00:00Z"], expect: "2026-11-01T00:00:00Z", why: "made in Ready, no move into it"},
		{call: "devflow.readySince", args: [[], "s-ready", null], expect: null},
	]}
	"a bug at P0 or P1 jumps the queue, nothing else does": {suite: "devflow", steps: [
		{call: "devflow.jumps", args: ["high", true, ["urgent", "high"]], expect: true},
		{call: "devflow.jumps", args: ["urgent", true, ["urgent", "high"]], expect: true},
		{call: "devflow.jumps", args: ["high", false, ["urgent", "high"]], expect: false, why: "a P1 feature waits its turn"},
		{call: "devflow.jumps", args: ["medium", true, ["urgent", "high"]], expect: false},
		{call: "devflow.jumps", args: ["major", true, ["critical", "major"]], expect: true, why: "the repository's words"},
	]}
	"merges are counted by day in the flow's time zone, the last 7 days": {suite: "devflow", steps: [
		{call: "devflow.mergedByDay", args: [["2026-11-17T12:00:00Z", "2026-11-17T01:00:00Z", "2026-11-16T20:00:00Z", "2026-11-12T12:00:00Z", "2026-11-09T12:00:00Z", "2026-11-18T12:00:00Z"], "2026-11-17T15:00:00Z", "America/Sao_Paulo"], expect: {today: 1, week: 4, byDay: [{day: "2026-11-17", count: 1}, {day: "2026-11-16", count: 2}, {day: "2026-11-12", count: 1}]}, why: "01:00 UTC on the 17th is the 16th in BRT; a moment before 10 Nov and one after now are not counted"},
		{call: "devflow.mergedByDay", args: [[], "2026-11-17T15:00:00Z", "America/Sao_Paulo"], expect: {today: 0, week: 0, byDay: []}},
	]}
	"a design module's issue is an architect's, an infra module's an SRE's, every other an engineer's": {suite: "devflow", steps: [
		{call: "devflow.laneOf", args: [["design"], ["infra"], ["design"]], expect: "architect"},
		{call: "devflow.laneOf", args: [["infra", "design"], ["infra"], ["design"]], expect: "architect", why: "design wins: an architect's issue ends in a doc, whatever it touches"},
		{call: "devflow.laneOf", args: [["infra"], ["infra"], ["design"]], expect: "SRE"},
		{call: "devflow.laneOf", args: [["brawl-chess"], ["infra"], ["design"]], expect: "engineer"},
		{call: "devflow.laneOf", args: [["infra"], ["infra"]], expect: "SRE"},
		{call: "devflow.laneOf", args: [["brawl-chess"], ["infra"]], expect: "engineer"},
		{call: "devflow.laneOf", args: [[], ["infra"]], expect: "engineer"},
	]}
	"P0..P3 are Plane's priorities, and say where a new bug goes (P1: refined at once, queued first once Ready)": {suite: "devflow", steps: [
		{call: "devflow.priorityOf", args: ["p0"], expect: "urgent"},
		{call: "devflow.bugPlace", args: ["P0"], expect: {role: "implementing"}},
		{call: "devflow.bugPlace", args: ["P1"], expect: {role: "refine"}},
		{call: "devflow.bugPlace", args: ["P3"], expect: {role: "backlog"}},
		{call: "devflow.priorityOf", args: ["P4"], throws: "P0, P1, P2 or P3"},
	]}
	"a moment's day is the one in the flow's time zone": {suite: "devflow", steps: [
		{call: "devflow.dayOf", args: ["2026-11-10T02:00:00Z", "America/Sao_Paulo"], expect: "2026-11-09"},
		{call: "devflow.dayOf", args: ["2026-11-10T16:00:00Z", "America/Sao_Paulo"], expect: "2026-11-10"},
	]}
	"a pull request with no issue fails the check, but for a chore or while it only warns": {suite: "devflow", steps: [
		{call: "devflow.missingKey", args: [["chore"], "chore", false, "PRONTO"]}, {pick: ["ok"], expect: [true]},
		{call: "devflow.missingKey", args: [[], "chore", false, "PRONTO"]}, {pick: ["ok"], expect: [false]},
		{call: "devflow.missingKey", args: [[], "chore", true, "PRONTO"]}, {pick: ["ok"], expect: [true]},
	]}
	"a repository's own state names are mapped to roles and back, so the rules hold for any names": {suite: "devflow", steps: [
		{call: "devflow.roleOf", args: [{backlog: "Intake", refine: "Triage", ready: "To do", implementing: "In dev", review: "In review", merged: "Merged", live: "Shipped", done: "Closed", cancelled: "Dropped"}, "In dev"], expect: "implementing"},
		{call: "devflow.roleOf", args: [{backlog: "Intake", refine: "Triage", ready: "To do", implementing: "In dev", review: "In review", merged: "Merged", live: "Shipped", done: "Closed", cancelled: "Dropped"}, "Shipped"], expect: "live"},
		{call: "devflow.roleOf", args: [{backlog: "Intake", refine: "Triage", ready: "To do", implementing: "In dev", review: "In review", merged: "Merged", live: "Shipped", done: "Closed", cancelled: "Dropped"}, "Implementing"], expect: null, why: "a name the repository does not use plays no role: the issue is left alone"},
		{call: "devflow.nameOf", args: [{backlog: "Intake", refine: "Triage", ready: "To do", implementing: "In dev", review: "In review", merged: "Merged", live: "Shipped", done: "Closed", cancelled: "Dropped"}, "review"], expect: "In review"},
		{call: "devflow.nameOf", args: [{backlog: "Intake"}, "nope"], throws: "no such role: nope"},
		{call: "devflow.moveFor", args: ["opened", "implementing"], expect: "review", why: "the role, whatever the repository calls its state"},
		{call: "devflow.moveFor", args: ["released", "merged", "release"], expect: "done"},
		{call: "devflow.moveFor", args: ["opened", null], expect: null, why: "a state no role names is never moved"},
	]}
	"priorities are the repository's words: P0 is urgent in its own, and the order follows P0..P3": {suite: "devflow", steps: [
		{call: "devflow.priorityOf", args: ["P1", {P0: "critical", P1: "major", P2: "minor", P3: "trivial"}], expect: "major"},
		{call: "devflow.bugPlace", args: ["P0", {P0: "critical", P1: "major", P2: "minor", P3: "trivial"}], expect: {role: "implementing"}},
		{call: "devflow.bugPlace", args: ["P4", {P0: "critical", P1: "major", P2: "minor", P3: "trivial"}], throws: "P0, P1, P2 or P3"},
		{call: "devflow.mayStart", args: [9, 2, "critical", "engineer", "critical"]}, {pick: ["ok"], expect: [true]},
		{call: "devflow.mayStart", args: [2, 2, "urgent", "engineer", "critical"]}, {pick: ["ok"], expect: [false], why: "urgent is not P0 where P0 is critical"},
	]}

	// GitHub Projects (devflow/board/github.js): a project's fields in the board's words.
	"a GitHub board's issue key is its repository's issue number": {suite: "devflow", steps: [
		{call: "ghboard.numberOf", args: ["SHOP", "SHOP-123"], expect: 123},
		{call: "ghboard.numberOf", args: ["SHOP", "shop-7"], expect: 7, why: "keys are matched as branches write them"},
		{call: "ghboard.numberOf", args: ["SHOP", "PRONTO-7"], expect: null, why: "another project's key"},
		{call: "ghboard.numberOf", args: ["SHOP", "SHOP-12x"], expect: null},
	]}
	"a Status option is a state: its group and whether new issues start there kept in its description": {suite: "devflow", steps: [
		{call: "ghboard.stateOf", args: [{id: "o1", name: "Ready", color: "BLUE", description: "group:unstarted designed: objective, acceptance"}], expect: {id: "o1", name: "Ready", group: "unstarted", color: "BLUE", default: false}},
		{call: "ghboard.stateOf", args: [{id: "o2", name: "Backlog", color: "GRAY", description: "group:backlog default on the board"}], expect: {id: "o2", name: "Backlog", group: "backlog", color: "GRAY", default: true}},
		{call: "ghboard.stateOf", args: [{id: "o3", name: "Todo", color: "GREEN", description: ""}], expect: {id: "o3", name: "Todo", group: "unstarted", color: "GREEN", default: false}, why: "GitHub's own option, which devflow did not write"},
		{call: "ghboard.describeState", args: ["completed", false, "merged into main"], expect: "group:completed merged into main"},
	]}
	"writing the Status options keeps every option by its id, so no item loses its status": {suite: "devflow", steps: [
		{call: "ghboard.optionsWith", args: [[{id: "o1", name: "Backlog", color: "GRAY", description: "group:backlog default"}], {add: {name: "Ready", group: "unstarted", color: "#3b82f6", description: "designed"}}], expect: [
			{id: "o1", name: "Backlog", color: "GRAY", description: "group:backlog default"},
			{name: "Ready", color: "BLUE", description: "group:unstarted designed"},
		]},
		{call: "ghboard.optionsWith", args: [[{id: "o1", name: "Backlog", color: "GRAY", description: "group:backlog default"}, {id: "o2", name: "Ready", color: "BLUE", description: "group:unstarted designed"}], {defaultId: "o2"}], expect: [
			{id: "o1", name: "Backlog", color: "GRAY", description: "group:backlog"},
			{id: "o2", name: "Ready", color: "BLUE", description: "group:unstarted default designed"},
		], why: "one default: the state new issues start in moves"},
		{call: "ghboard.optionsWith", args: [[{id: "o1", name: "Live", color: "GRAY", description: "group:completed in production"}], {change: {id: "o1", fields: {color: "#22c55e", group: "completed"}}}], expect: [
			{id: "o1", name: "Live", color: "GREEN", description: "group:completed in production"},
		]},
		{call: "ghboard.colorOf", args: ["#ef4444"], expect: "RED"},
		{call: "ghboard.colorOf", args: ["not a colour"], expect: "GRAY"},
	]}
	"a project item is an issue: its state, priority, apps and sprint read from the fields by name": {suite: "devflow", steps: [
		{call: "ghboard.issueOf", args: [{id: "PVTI_1", content: {id: "I_9", number: 9, title: "army pick", body: "<p>Flag: army_pick</p>", labels: {nodes: [{id: "bug"}]}}, fieldValues: {nodes: [
			{optionId: "o5", name: "Implementing", field: {name: "Status"}},
			{optionId: "p2", name: "high", field: {name: "Priority"}},
			{options: [{id: "m1", name: "brawl-chess"}, {id: "m2", name: "plugins"}], field: {name: "Module"}},
			{iterationId: "it3", title: "Sprint 3", field: {name: "Sprint"}},
			{},
		]}}], expect: {id: "I_9", item: "PVTI_1", name: "army pick", sequence_id: 9, state: "o5", priority: "high", description_html: "<p>Flag: army_pick</p>", modules: ["brawl-chess", "plugins"], cycle: "it3", labels: ["bug"]}},
		{call: "ghboard.issueOf", args: [{id: "PVTI_2", content: {id: "I_1", number: 1, title: "t"}, fieldValues: {nodes: []}}], expect: {id: "I_1", item: "PVTI_2", name: "t", sequence_id: 1, state: "", priority: "none", description_html: "", modules: [], cycle: null, labels: []}, why: "an item with no values yet: no state, no priority, no app, no sprint"},
	]}
	"a sprint is an iteration: its end the last day it covers, every iteration kept by its id when one is added": {suite: "devflow", steps: [
		{call: "ghboard.cycleOf", args: [{id: "it1", title: "Sprint 1", startDate: "2026-11-08", duration: 3}], expect: {id: "it1", name: "Sprint 1", start_date: "2026-11-08", end_date: "2026-11-10"}},
		{call: "ghboard.cycleOf", args: [{id: "it2", title: "Sprint 2", startDate: "2026-11-10", duration: 1}], expect: {id: "it2", name: "Sprint 2", start_date: "2026-11-10", end_date: "2026-11-10"}},
		{call: "ghboard.daysFrom", args: ["2026-11-10", "2026-11-10"], expect: 1, why: "a sprint the planner makes for its day lasts that day"},
		{call: "ghboard.addDays", args: ["2026-12-31", 1], expect: "2027-01-01"},
		{call: "ghboard.iterationsWith", args: [[{id: "it1", title: "Sprint 1", startDate: "2026-11-08", duration: 3, extra: true}], {name: "Sprint 2", start: "2026-11-10", end: "2026-11-10"}], expect: [
			{id: "it1", title: "Sprint 1", startDate: "2026-11-08", duration: 3},
			{title: "Sprint 2", startDate: "2026-11-10", duration: 1},
		]},
	]}
	"a link is a comment carrying its address, read back once each": {suite: "devflow", steps: [
		{call: "ghboard.linkComment", args: ["https://github.com/a/b/pull/4", "#4 a <fix>"], expect: "<!-- devflow:link https://github.com/a/b/pull/4 -->\n<p>Linked: <a href=\"https://github.com/a/b/pull/4\">#4 a &lt;fix></a></p>"},
		{call: "ghboard.linksOf", args: [[{body: "<!-- devflow:link https://github.com/a/b/pull/4 -->\nLinked"}, {body: "a comment"}, {body: "<!-- devflow:link https://github.com/a/b/pull/4 -->"}, {body: "<!-- devflow:link https://github.com/a/b/pull/9 -->"}]], expect: [{url: "https://github.com/a/b/pull/4"}, {url: "https://github.com/a/b/pull/9"}]},
	]}
}

// A flag merged off gets its flip issue (PRONTO-265): the flags a merge added off, their notes, the
// flip issue's title, and the one a flip finishes.
cases: {
	"a merge's added flags are those new in its flagd file whose default is off": {suite: "devflow", steps: [
		{call: "devflow.addedFlags", args: [
			{flags: {ads: {variants: {default: false, local: true}, defaultVariant: "default"}}},
			{flags: {
				ads: {variants: {default: false, local: true}, defaultVariant: "default"}
				shop: {variants: {default: false, local: true}, defaultVariant: "default"}
				premium: {variants: {default: true}, defaultVariant: "default"}
				grants: {variants: {default: "[]"}, defaultVariant: "default"}
			}}], expect: ["shop"], why: "ads was there; premium is on where released; grants is no switch"},
		{call: "devflow.addedFlags", args: [null, {flags: {b: {variants: {default: false}, defaultVariant: "default"}, a: {variants: {default: false}, defaultVariant: "default"}}}], expect: ["a", "b"], why: "a new flagd file: all its off flags, sorted"},
		{call: "devflow.addedFlags", args: [{flags: {a: {variants: {default: false}, defaultVariant: "default"}}}, {flags: {}}], expect: [], why: "a flag removed is no flip"},
	]}
	"a flag's note is read from flags_spec.cue, in either way a flag is written": {suite: "devflow", steps: [
		{call: "devflow.flagNote", args: ["flags: {\n\tpremium: {\n\t\tnote: \"\"\"\n\t\t\tPlus and Premium:\n\t\t\tthe offer.\n\t\t\t\"\"\"\n\t\tdefault: true\n\t}\n}\n", "premium"], expect: "Plus and Premium: the offer."},
		{call: "devflow.flagNote", args: ["flags: ads: {\n\tnote: \"\"\"\n\t\tRewarded ads.\n\t\t\"\"\"\n\tdefault: false\n}\n", "ads"], expect: "Rewarded ads."},
		{call: "devflow.flagNote", args: ["flags: a: {\n\tdefault: false\n}\nflags: b: {\n\tnote: \"\"\"\n\t\tB's.\n\t\t\"\"\"\n}\n", "a"], expect: null, why: "a flag without a note never takes the next flag's"},
		{call: "devflow.flagNote", args: ["flags: {}\n", "ads"], expect: null},
	]}
	"a flip issue is titled for its flag and app, and found by title and module, whatever its state": {suite: "devflow", steps: [
		{call: "devflow.flipTitle", args: ["ads", "brawl-chess"], expect: "Flip ads on in brawl-chess"},
		{call: "devflow.flipOf", args: ["Flip ads on in Bonk Chess"], expect: "ads", why: "PRONTO-225, filed by hand"},
		{call: "devflow.flipOf", args: ["Flip `ads` on in Bonk Chess"], expect: "ads"},
		{call: "devflow.flipOf", args: ["Ads: rewarded ads for reviews"], expect: null},
		{call: "devflow.flipIssueOf", args: [[{name: "Flip ads on in Bonk Chess", modules: ["brawl-chess"], key: 225}], "ads", "brawl-chess"], expect: {name: "Flip ads on in Bonk Chess", modules: ["brawl-chess"], key: 225}, why: "the one filed by hand is reused, not filed twice"},
		{call: "devflow.flipIssueOf", args: [[{name: "Flip ads on in Bonk Chess", modules: ["brawl-chess"]}], "ads", "studio"], expect: null, why: "another app's flag of the same name"},
		{call: "devflow.flipIssueOf", args: [[{name: "Ads in the shop", modules: ["brawl-chess"]}], "ads", "brawl-chess"], expect: null},
	]}
	"a flip finishes the flag's flip issue from wherever it waits": {suite: "devflow", steps: [
		{call: "devflow.flipIssueMove", args: ["backlog"], expect: "done", why: "it waits in the Backlog for the owner's go"},
		{call: "devflow.flipIssueMove", args: ["implementing"], expect: "done"},
		{call: "devflow.flipIssueMove", args: ["done"], expect: null},
		{call: "devflow.flipIssueMove", args: ["cancelled"], expect: null, why: "a flag the owner said stays off"},
	]}
	"a flag on for everyone for a week gets one removal issue, found by title and module, whatever its state": {suite: "devflow", steps: [
		{call: "devflow.removeTitle", args: ["ads", "brawl-chess"], expect: "Remove flag ads from brawl-chess"},
		{call: "devflow.removeOf", args: ["Remove flag ads from brawl-chess"], expect: "ads"},
		{call: "devflow.removeOf", args: ["Remove flag `ads` from Bonk Chess"], expect: "ads"},
		{call: "devflow.removeOf", args: ["Flip ads on in brawl-chess"], expect: null},
		{call: "devflow.removeIssueOf", args: [[{name: "Remove flag ads from brawl-chess", modules: ["brawl-chess"], state: "done"}], "ads", "brawl-chess"], expect: {name: "Remove flag ads from brawl-chess", modules: ["brawl-chess"], state: "done"}, why: "a removal issue already Done is reused, never filed again"},
		{call: "devflow.removeIssueOf", args: [[{name: "Remove flag ads from brawl-chess", modules: ["brawl-chess"]}], "ads", "studio"], expect: null, why: "another app's flag of the same name"},
	]}
	"seven days on for everyone is the line, at an injected now": {suite: "devflow", steps: [
		{call: "devflow.onForDays", args: ["2026-11-04T12:00:00Z", "2026-11-11T12:00:00Z"], expect: true, why: "exactly 7 days"},
		{call: "devflow.onForDays", args: ["2026-11-04T12:00:01Z", "2026-11-11T12:00:00Z"], expect: false, why: "a second short"},
		{call: "devflow.onForDays", args: [null, "2026-11-11T12:00:00Z"], expect: false, why: "no Done time is never old enough"},
		{call: "devflow.onForDays", args: ["not a time", "2026-11-11T12:00:00Z"], expect: false},
	]}
	"the removal issues due are the app's flip issues Done 7 days ago with none filed yet": {suite: "devflow", steps: [
		{call: "devflow.removalsDue", args: [[
			{name: "Flip ads on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-03T10:00:00Z"},
			{name: "Flip shop on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-09T10:00:00Z"},
			{name: "Flip menu on in brawl-chess", modules: ["brawl-chess"], state: "backlog", doneAt: ""},
			{name: "Flip trophies on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-01T10:00:00Z"},
			{name: "Remove flag trophies from brawl-chess", modules: ["brawl-chess"], state: "cancelled"},
			{name: "Flip ads on in studio", modules: ["studio"], state: "done", doneAt: "2026-10-01T10:00:00Z"},
			{name: "Flip friends on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-10-30T10:00:00Z"},
		], "brawl-chess", "2026-11-11T12:00:00Z"], expect: [
			{flag: "ads", flip: {name: "Flip ads on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-03T10:00:00Z"}},
			{flag: "friends", flip: {name: "Flip friends on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-10-30T10:00:00Z"}},
		], why: "shop is 2 days Done, menu waits in the Backlog, trophies has a removal issue, studio is another app"},
		{call: "devflow.removalsDue", args: [[{name: "Flip ads on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-03T10:00:00Z"}, {name: "Remove flag ads from brawl-chess", modules: ["brawl-chess"], state: "backlog"}], "brawl-chess", "2026-11-11T12:00:00Z"], expect: [], why: "a second run files nothing"},
	]}
	"a flip issue may name several flags, each one its own removal": {suite: "devflow", steps: [
		{call: "devflow.flipFlagsOf", args: ["Flip ads on in brawl-chess"], expect: ["ads"]},
		{call: "devflow.flipFlagsOf", args: ["Flip trial_banner and roman_army on for everyone where Bonk Chess is released"], expect: ["trial_banner", "roman_army"], why: "PRONTO-44, filed by hand"},
		{call: "devflow.flipFlagsOf", args: ["Flip `a`, b and c on in brawl-chess"], expect: ["a", "b", "c"]},
		{call: "devflow.flipFlagsOf", args: ["Flip the menu on in brawl-chess"], expect: [], why: "words that are no flag name"},
		{call: "devflow.flipFlagsOf", args: ["Remove flag ads from brawl-chess"], expect: []},
	]}
	"a flag on by default counts from when the released history turned it on": {suite: "devflow", steps: [
		{call: "devflow.onSince", args: [[
			{at: "2026-11-08T10:00:00Z", flags: {flags: {a: {variants: {on: true, off: false}, defaultVariant: "on"}, b: {variants: {on: true, off: false}, defaultVariant: "on"}, c: {variants: {on: true, off: false}, defaultVariant: "off"}, grants: {variants: {default: [1]}, defaultVariant: "default"}}}},
			{at: "2026-11-05T10:00:00Z", flags: {flags: {a: {variants: {on: true, off: false}, defaultVariant: "on"}, b: {variants: {on: true, off: false}, defaultVariant: "off"}}}},
			{at: "2026-11-01T10:00:00Z", flags: {flags: {a: {variants: {on: true, off: false}, defaultVariant: "on"}, b: {variants: {on: true, off: false}, defaultVariant: "on"}}}},
		]], expect: {a: "2026-11-01T10:00:00Z", b: "2026-11-08T10:00:00Z"}, why: "b was off on 11-05, so its run starts 11-08; c is off; an object variant is no flag"},
		{call: "devflow.onSince", args: [[]], expect: {}, why: "no history, nothing on"},
	]}
	"a removal is filed only for a flag production still has on: held, off, unknown, gone and unread ones are left out with a reason": {suite: "devflow", steps: [
		{call: "removals.removalsChecked", args: [[{flag: "plain", since: "2026-11-01T10:00:00Z"}], "shop", [], {plain: true}, ["plain"]], expect: {file: [{flag: "plain", since: "2026-11-01T10:00:00Z"}], left: []}, why: "an ordinary flag, on in production, is still filed"},
		{call: "removals.removalsChecked", args: [[{flag: "waits", since: "2026-11-01T10:00:00Z"}], "shop", [{app: "shop", flag: "waits", why: "the owner has not said"}], {waits: true}, ["waits"]], expect: {file: [], left: [{flag: "waits", why: "held in flagsHeld: the owner has not said"}]}, why: "a held flag is never filed, though production has it on"},
		{call: "removals.removalsChecked", args: [[{flag: "waits", since: "2026-11-01T10:00:00Z"}], "shop", [{app: "other", flag: "waits", why: "x"}], {waits: true}, ["waits"]], expect: {file: [{flag: "waits", since: "2026-11-01T10:00:00Z"}], left: []}, why: "a hold on the same name in another app is no hold here"},
		{call: "removals.removalsChecked", args: [[{flag: "turned_off", flip: {name: "Flip turned_off on in shop", state: "done", doneAt: "2026-11-01T10:00:00Z"}}], "shop", [], {turned_off: false}, ["turned_off"]], expect: {file: [], left: [{flag: "turned_off", why: "off in production"}]}, why: "its flip issue is Done, but it was turned off after: a removal would make the off path permanent"},
		{call: "removals.removalsChecked", args: [[{flag: "answers_text", since: "2026-11-01T10:00:00Z"}], "shop", [], {answers_text: "blue"}, ["answers_text"]], expect: {file: [], left: [{flag: "answers_text", why: "production answers \"blue\", not on"}]}, why: "only true is on"},
		{call: "removals.removalsChecked", args: [[{flag: "server_side", since: "2026-11-01T10:00:00Z"}, {flag: "server_two", flip: {name: "Flip server_two on in shop", state: "done", doneAt: "2026-11-01T10:00:00Z"}}], "shop", [], {server_side: null, server_two: null}, ["server_side", "server_two"]], expect: {file: [], left: [{flag: "server_side", why: "server flag: check the live store by hand"}, {flag: "server_two", why: "server flag: check the live store by hand"}]}, why: "flags.json can say on while the flag is off live: a flag OFREP does not know is never filed"},
		{call: "removals.removalsChecked", args: [[{flag: "retired", since: "2026-11-01T10:00:00Z"}], "shop", [], {}, ["other"]], expect: {file: [], left: [{flag: "retired", why: "already removed from the app"}]}, why: "the live store keeps a retired flag, the newest flags.json no longer has it"},
		{call: "removals.removalsChecked", args: [[{flag: "plain", since: "2026-11-01T10:00:00Z"}], "shop", [], {plain: true}, null], expect: {file: [{flag: "plain", since: "2026-11-01T10:00:00Z"}], left: []}, why: "no flags.json history read: no flag is judged removed"},
		{call: "removals.removalsChecked", args: [[{flag: "a", since: "2026-11-01T10:00:00Z"}, {flag: "b", flip: {name: "Flip b on in shop", state: "done", doneAt: "2026-11-01T10:00:00Z"}}], "shop", [], null, ["a", "b"]], expect: {file: [], left: [{flag: "a", why: "production's flags could not be read"}, {flag: "b", why: "production's flags could not be read"}]}, why: "production unread: every due flag is said, none filed"},
	]}
	"fileRemovals on a fake board and a fake production files only what production confirms": {suite: "devflow", steps: [
		{call: "removalsrun.run", args: [{}], expect: {filed: ["Remove flag live_one from shop"], said: ["gone_one: removal left out (already removed from the app)", "held_one: removal left out (held in flagsHeld: waits for the owner)", "off_one: removal left out (off in production)", "server_one: removal left out (server flag: check the live store by hand)"]}, why: "a healthy read: one filed, a held, an off, a server and a retired flag left out with their reasons"},
		{call: "removalsrun.run", args: [{fetch: "fail"}], holds: {filed: []}, why: "a failed read files nothing, and does not throw"},
		{call: "removalsrun.run", args: [{fetch: "404"}], holds: {filed: []}, why: "OFREP answering 404 for everything files nothing"},
	]}
	"flags with no Done flip issue go by the released history; one with a Done flip goes by the flip": {suite: "devflow", steps: [
		{call: "devflow.removalsDue", args: [[
			{name: "Flip trial_banner and roman_army on for everyone where Bonk Chess is released", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-03T10:00:00Z"},
			{name: "Flip shop on in brawl-chess", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-09T10:00:00Z"},
			{name: "Flip army_fights on in brawl-chess", modules: ["brawl-chess"], state: "cancelled", doneAt: ""},
			{name: "Remove flag premium from brawl-chess", modules: ["brawl-chess"], state: "backlog"},
		], "brawl-chess", "2026-11-11T12:00:00Z", 7, {
			shop: "2026-10-01T10:00:00Z", premium: "2026-10-28T10:00:00Z", birosca_army: "2026-11-04T12:00:00Z",
			army_fights: "2026-11-01T10:00:00Z", menu_first: "2026-11-07T10:00:00Z", roman_army: "2026-11-08T10:00:00Z",
		}], expect: [
			{flag: "army_fights", since: "2026-11-01T10:00:00Z"},
			{flag: "birosca_army", since: "2026-11-04T12:00:00Z"},
			{flag: "roman_army", flip: {name: "Flip trial_banner and roman_army on for everyone where Bonk Chess is released", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-03T10:00:00Z"}},
			{flag: "trial_banner", flip: {name: "Flip trial_banner and roman_army on for everyone where Bonk Chess is released", modules: ["brawl-chess"], state: "done", doneAt: "2026-11-03T10:00:00Z"}},
		], why: "shop's flip is 2 days Done, which wins over its history; premium has its removal issue; menu_first is 4 days on; a cancelled flip leaves the history to say"},
	]}

	// PRONTO-341: a board call that never answered held a verb for ever, and two pulls both took PRONTO-298.
	"a board call is asked again only where asking twice is safe": {suite: "devflow", steps: [
		{call: "devflow.askAgain", args: ["GET", "timeout", 0], expect: 2000, why: "a read that never answered is asked again"},
		{call: "devflow.askAgain", args: ["PATCH", 502, 1], expect: 4000, why: "moving an issue twice moves it once"},
		{call: "devflow.askAgain", args: ["DELETE", "network", 0], expect: 2000},
		{call: "devflow.askAgain", args: ["POST", 429, 0], expect: 2000, why: "a 429 never ran, so even a comment is asked again"},
		{call: "devflow.askAgain", args: ["POST", "timeout", 0], expect: null, why: "a comment or an issue that got no answer may have been made: asked twice, it would be two"},
		{call: "devflow.askAgain", args: ["POST", 503, 0], expect: null},
		{call: "devflow.askAgain", args: ["GET", 404, 0], expect: null, why: "an answer that says no is not asked again"},
		{call: "devflow.askAgain", args: ["GET", "timeout", 3], expect: null, why: "four calls in all, then the verb fails and says so"},
		{call: "devflow.askAgain", args: ["get", 429, 2, 4], expect: 8000, why: "the wait doubles with each try"},
		{call: "devflow.backoff", args: [0], expect: 2000},
		{call: "devflow.backoff", args: [3], expect: 16000},
		{call: "devflow.backoff", args: [4], expect: 30000, why: "capped at 30 s"},
		{call: "devflow.backoff", args: [10], expect: 30000},
		{call: "devflow.retryVerdict", args: ["GET", 503, 0, 0, 6], expect: 2000, why: "within the budget it is asked again"},
		{call: "devflow.retryVerdict", args: ["GET", 503, 0, 5, 6], expect: 2000, why: "the last retry of the budget"},
		{call: "devflow.retryVerdict", args: ["GET", 503, 0, 6, 6], expect: null, why: "budget spent: the failure is final, not hidden by another wait"},
		{call: "devflow.retryVerdict", args: ["POST", 429, 0, 6, 6], expect: null, why: "a 429 is final too once the budget is spent"},
		{call: "devflow.retryVerdict", args: ["POST", 503, 0, 0, 6], expect: null, why: "the budget never makes a POST that may have run safe to ask again"},
		{call: "devflow.tripsBreaker", args: [503], expect: true},
		{call: "devflow.tripsBreaker", args: [504], expect: true},
		{call: "devflow.tripsBreaker", args: ["timeout"], expect: true},
		{call: "devflow.tripsBreaker", args: [429], expect: false, why: "a 429 is the token's limit, not Plane down"},
		{call: "devflow.tripsBreaker", args: [404], expect: false},
		{call: "devflow.breakerOpen", args: [2000, 1000], expect: true, why: "before down-until, a call fails at once"},
		{call: "devflow.breakerOpen", args: [2000, 2000], expect: false},
		{call: "devflow.breakerOpen", args: [null, 1000], expect: false, why: "no down-until file"},
	]}
	"of two pulls racing for one issue, the first claim keeps it": {suite: "devflow", steps: [
		{call: "devflow.claimText", args: ["5f0c2a9e-1111-4222-8333-944455556666"], expect: "claim 5f0c2a9e-1111-4222-8333-944455556666"},
		{call: "devflow.claimWinner", args: [[
			{html: "<p>Ready → Implementing: engineer slot 3 of 6 (claim bbbbbbbb-0000)</p>", at: "2026-11-11T22:00:05Z"},
			{html: "<p>Ready → Implementing: engineer slot 3 of 6 (claim aaaaaaaa-0000)</p>", at: "2026-11-11T22:00:03Z"},
		], "2026-11-11T22:00:06Z"], expect: "aaaaaaaa-0000", why: "the one made first, whatever order the board lists them in"},
		{call: "devflow.claimWinner", args: [[
			{html: "<p>(claim bbbbbbbb-0000)</p>", at: "2026-11-11T22:00:03Z"},
			{html: "<p>(claim aaaaaaaa-0000)</p>", at: "2026-11-11T22:00:03Z"},
		], "2026-11-11T22:00:06Z"], expect: "aaaaaaaa-0000", why: "at the same moment, the smaller nonce: both pulls agree on one"},
		{call: "devflow.claimWinner", args: [[
			{html: "<p>Ready → Implementing (claim oldoldol-0000)</p>", at: "2026-11-11T20:00:00Z"},
			{html: "<p>Implementing → Ready: refined</p>", at: "2026-11-11T21:00:00Z"},
			{html: "<p>Ready → Implementing (claim newnewne-0000)</p>", at: "2026-11-11T22:00:00Z"},
		], "2026-11-11T22:00:02Z"], expect: "newnewne-0000", why: "a claim from an earlier pull, long past, does not count"},
		{call: "devflow.claimWinner", args: [[{html: "<p>Refine → Ready: refined</p>", at: "2026-11-11T22:00:00Z"}], "2026-11-11T22:00:02Z"], expect: null},
		{call: "devflow.claimText", args: ["5f0c2a9e-1111-4222-8333-944455556666", "local_x"], expect: "claim 5f0c2a9e-1111-4222-8333-944455556666 by local_x", why: "a pull that knows its session names it"},
		{call: "devflow.claimWinner", args: [[
			{html: "<p>(claim bbbbbbbb-0000 by local_y)</p>", at: "2026-11-11T22:00:05Z"},
			{html: "<p>(claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:03Z"},
		], "2026-11-11T22:00:06Z"], expect: "aaaaaaaa-0000", why: "a claim that names its session is still read for its nonce, and the first still wins"},
		{call: "devflow.claimWinner", args: [[
			{html: "<p>(claim bbbbbbbb-0000)</p>", at: "2026-11-11T22:00:05Z"},
			{html: "<p>(claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:03Z"},
		], "2026-11-11T22:00:06Z"], expect: "aaaaaaaa-0000", why: "claims with and without a session race as before"},
	]}
	"the holder of a key is the session its latest claim names; a key started by hand has none": {suite: "devflow", steps: [
		{call: "devflow.holderOf", args: [[{html: "<p>Ready → Implementing (claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:00Z"}]], expect: "local_x"},
		{call: "devflow.holderOf", args: [[
			{html: "<p>Ready → Implementing (claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:00Z"},
			{html: "<p>Implementing → Ready: refined</p>", at: "2026-11-11T23:00:00Z"},
			{html: "<p>Ready → Implementing (claim bbbbbbbb-0000 by local_y)</p>", at: "2026-11-12T09:00:00Z"},
		]], expect: "local_y", why: "the later claim, whatever order the board lists them in"},
		{call: "devflow.holderOf", args: [[
			{html: "<p>(claim bbbbbbbb-0000 by local_y)</p>", at: "2026-11-12T09:00:00Z"},
			{html: "<p>(claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:00Z"},
		]], expect: "local_y"},
		{call: "devflow.holderOf", args: [[
			{html: "<p>(claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:00Z"},
			{html: "<p>(claim bbbbbbbb-0000)</p>", at: "2026-11-12T09:00:00Z"},
		]], expect: null, why: "the latest claim is of a pull with no session: nobody is named, and the older one is not the holder"},
		{call: "devflow.holderOf", args: [[
			{html: "<p>Ready → Implementing (claim bbbbbbbb-0000 by local_y)</p>", at: "2026-11-11T22:00:05Z"},
			{html: "<p>Ready → Implementing (claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:03Z"},
		]], expect: "local_x", why: "two pulls raced: the first claim keeps the issue (as claimWinner says), and the pull that lost is not its holder, though its claim is the latest"},
		{call: "devflow.holderOf", args: [[
			{html: "<p>(claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:03Z"},
			{html: "<p>(claim bbbbbbbb-0000 by local_y)</p>", at: "2026-11-11T22:30:00Z"},
		]], expect: "local_y", why: "claims more than ten minutes apart are not a race: the later pull took it after the first was given up"},
		{call: "devflow.holderOf", args: [[{html: "<p>(claim aaaaaaaa-0000)</p>", at: "2026-11-11T22:00:00Z"}]], expect: null, why: "a claim with no session names nobody"},
		{call: "devflow.holderOf", args: [[{html: "<p>Refine → Ready: refined</p>", at: "2026-11-11T22:00:00Z"}]], expect: null},
		{call: "devflow.holderOf", args: [[]], expect: null},
		{call: "devflow.claimOf", args: [[{html: "<p>(claim aaaaaaaa-0000 by local_x)</p>", at: "2026-11-11T22:00:00Z"}]], expect: {session: "local_x", at: "2026-11-11T22:00:00.000Z"}},
	]}
	"a session is idle when its latest key is in review or done and it holds no Implementing key, and each idle session gets the next of its lane's queue (the owner, 2026-12-04)": {suite: "devflow", steps: [
		{call: "devflow.idleSessions", args: [[{key: "ACME-2", role: "review", lane: "engineer", session: "local_y", at: "2026-11-17T10:00:00Z"}], "2026-11-17T15:00:00Z"], expect: [{session: "local_y", key: "ACME-2", role: "review", lane: "engineer"}]},
		{call: "devflow.idleSessions", args: [[
			{key: "ACME-5", role: "review", lane: "engineer", session: "local_z", at: "2026-11-16T10:00:00Z"},
			{key: "ACME-6", role: "implementing", lane: "engineer", session: "local_z", at: "2026-11-17T10:00:00Z"},
		], "2026-11-17T15:00:00Z"], expect: [], why: "an Implementing key holds the session"},
		{call: "devflow.idleSessions", args: [[
			{key: "ACME-5", role: "review", lane: "engineer", session: "local_v", at: "2026-11-17T10:00:00Z"},
			{key: "ACME-6", role: "implementing", lane: "engineer", session: "local_v", at: "2026-11-10T10:00:00Z"},
		], "2026-11-17T15:00:00Z"], expect: [], why: "an old claim on an Implementing key still holds it"},
		{call: "devflow.idleSessions", args: [[
			{key: "ACME-3", role: "review", lane: "engineer", session: "local_w", at: "2026-11-16T10:00:00Z"},
			{key: "ACME-7", role: "done", lane: "engineer", session: "local_w", at: "2026-11-17T09:00:00Z"},
			{key: "ACME-8", role: "live", lane: "SRE", session: "local_a", at: "2026-11-16T09:00:00Z"},
		], "2026-11-17T15:00:00Z"], expect: [{session: "local_a", key: "ACME-8", role: "live", lane: "SRE"}, {session: "local_w", key: "ACME-7", role: "done", lane: "engineer"}], why: "the latest claim is the key it left last; sessions in order"},
		{call: "devflow.idleSessions", args: [[{key: "ACME-2", role: "review", lane: "engineer", session: "local_y", at: "2026-11-14T10:00:00Z"}], "2026-11-17T15:00:00Z"], expect: [], why: "a claim of more than two days ago is a session that is gone, not one that is idle"},
		{call: "devflow.idleSessions", args: [[{key: "ACME-2", role: "review", lane: "engineer", session: "local_y", at: "2026-11-14T10:00:00Z", since: "2026-11-17T14:00:00Z"}], "2026-11-17T15:00:00Z"], expect: [{session: "local_y", key: "ACME-2", role: "review", lane: "engineer"}], why: "a claim three days old whose pull request opened an hour ago: idle, the window is from when the key entered its role"},
		{call: "devflow.idleSessions", args: [[{key: "ACME-2", role: "review", lane: "engineer", session: "local_y", at: "2026-11-17T10:00:00Z", since: "2026-11-14T14:00:00Z"}], "2026-11-17T15:00:00Z"], expect: [], why: "a recent claim on a key that has been in Review for three days is not idle"},
		{call: "devflow.pairIdle", args: [[
			{session: "a", key: "K-1", role: "review", lane: "engineer"}, {session: "b", key: "K-2", role: "done", lane: "engineer"},
			{session: "c", key: "K-3", role: "review", lane: "engineer"}, {session: "d", key: "K-4", role: "live", lane: "SRE"},
		], {engineer: ["K-10", "K-11"], SRE: []}], expect: [
			{session: "a", key: "K-1", role: "review", lane: "engineer", next: "K-10"}, {session: "b", key: "K-2", role: "done", lane: "engineer", next: "K-11"},
			{session: "c", key: "K-3", role: "review", lane: "engineer", next: null}, {session: "d", key: "K-4", role: "live", lane: "SRE", next: null},
		], why: "each idle session of a lane takes the next of its queue; none left is null"},
	]}
	"a stage is the time an issue spent in a role, measured from its state moves, work apart from waiting (the owner, 2026-12-04: measure each stage)": {suite: "devflow", steps: [
		{call: "devflow.stagesOf", args: [[
			{to: "s-refine", at: "2026-11-10T12:00:00Z"}, {to: "s-ready", at: "2026-11-11T00:00:00Z"}, {to: "s-impl", at: "2026-11-12T00:00:00Z"}, {to: "s-review", at: "2026-11-13T00:00:00Z"}, {to: "s-merged", at: "2026-11-14T00:00:00Z"},
		], _stateRoles, "2026-11-10T00:00:00Z", "2026-11-15T00:00:00Z"], expect: {backlog: 43200000, refine: 43200000, ready: 86400000, implementing: 86400000, review: 86400000, merged: 86400000}, why: "the stay before the first move counts from creation in backlog; the last stay ends at doneAt"},
		{call: "devflow.stagesOf", args: [[
			{to: "s-review", at: "2026-11-12T00:00:00Z"}, {to: "s-impl", at: "2026-11-11T00:00:00Z"}, {to: "s-impl", at: "2026-11-13T00:00:00Z"}, {to: "s-review", at: "2026-11-14T00:00:00Z"},
		], _stateRoles, "2026-11-10T00:00:00Z", "2026-11-15T00:00:00Z"], expect: {backlog: 86400000, implementing: 86400000 + 86400000 + 0, review: 86400000 + 86400000}, why: "moves in any order are read in time order; a role visited twice adds up (impl 11th-12th is the first, 13th-14th the second)"},
		{call: "devflow.stagesOf", args: [[{to: "s-impl", at: "2026-11-09T00:00:00Z"}, {to: "s-gone", at: "2026-11-11T00:00:00Z"}, {to: "s-review", at: "2026-11-20T00:00:00Z"}], _stateRoles, "2026-11-10T00:00:00Z", "2026-11-15T00:00:00Z"], expect: {implementing: 86400000}, why: "a move before creation starts at creation; a state of no role is not counted; a move after doneAt adds nothing"},
		{call: "devflow.stagesOf", args: [[], _stateRoles, "2026-11-10T00:00:00Z", "2026-11-12T00:00:00Z"], expect: {backlog: 172800000}, why: "an issue with no moves was in backlog throughout"},
		{call: "devflow.stagesOf", args: [[], _stateRoles, "?", "2026-11-12T00:00:00Z"], expect: {}, why: "no creation time, no stages"},
		{call: "devflow.stagesOf", args: [[], _stateRoles, "2026-11-10T00:00:00Z", null], expect: {}},
	]}
	"flow stats count the issues that reached Merged, Live or Done in the window: lead time, each stage's share, throughput, efficiency and the biggest wait": {suite: "devflow", steps: [
		{call: "devflow.flowStats", args: [[_flowA, _flowB], "2026-11-07T00:00:00Z", 7, _stateRoles], expect: {
			count:         2
			lead:          {p50: 216000000, p85: 388800000, count: 2}
			leadToMerged:  null
			perDay:     0.286
			efficiency: 0.322
			roles: {
				refine:       {p50: 21600000, p85: 21600000, share: 0.036}
				implementing: {p50: 86400000, p85: 86400000, share: 0.286}
				backlog:      {p50: 43200000, p85: 43200000, share: 0.071}
				ready:        {p50: 21600000, p85: 43200000, share: 0.107}
				review:       {p50: 43200000, p85: 43200000, share: 0.143}
				merged:       {p50: 43200000, p85: 172800000, share: 0.357}
				live:         {p50: 0, p85: 0, share: 0}
			}
			biggestWait: {role: "merged", share: 0.357}
		}, why: "leads 4.5d and 2.5d: p50 is the nearest rank, the smaller, p85 the larger; work is implementing 1d twice and refine 6h of 7d in all"},
		{call: "devflow.flowStats", args: [[_flowA, _flowB], "2026-11-07T00:00:00Z", 7, _stateRoles, {work: ["implementing"], wait: ["backlog", "ready", "review", "merged", "live", "refine"]}]}, {pick: ["efficiency", "biggestWait"], expect: [0.286, {role: "merged", share: 0.357}], why: "the measure is the caller's: refine as a wait is no work"},
		{call: "devflow.flowStats", args: [[_flowA, _flowB], "2026-11-04T00:00:00Z", 7, _stateRoles]}, {pick: ["count"], expect: [1], why: "the window ends at now: an issue first merged after it is not yet counted (B merged on the 6th, A on the 3rd)"},
		{call: "devflow.flowStats", args: [[_flowA, _flowB], "2026-11-15T00:00:00Z", 7, _stateRoles]}, {pick: ["count", "lead", "perDay", "efficiency", "biggestWait"], expect: [0, null, 0, null, null], why: "both merged before the window: none, never a zero lead time"},
		{call: "devflow.flowStats", args: [[_flowBounced], "2026-11-07T00:00:00Z", 7, _stateRoles]}, {pick: ["count", "lead", "leadToMerged"], expect: [1, null, {p50: 216000000, p85: 216000000, count: 1}], why: "an issue sent back from Merged and merged again counts from its last entry; it is not Done, so it is no lead time, and its time stops where it reached Merged (created the 3rd, merged the 5th at noon)"},
		{call: "devflow.flowStats", args: [[_flowBounced], "2026-11-07T00:00:00Z", 7, _stateRoles]}, {pick: ["roles.merged", "roles.implementing", "efficiency"], expect: [{p50: 43200000, p85: 43200000, share: 0.2}, {p50: 86400000, p85: 86400000, share: 0.4}, 0.4], why: "no wait runs to now: Merged is the 12 hours before it was sent back"},
		{call: "devflow.flowStats", args: [[_flowA, _flowBounced], "2026-11-07T00:00:00Z", 7, _stateRoles]}, {pick: ["count", "lead", "leadToMerged"], expect: [2, {p50: 388800000, p85: 388800000, count: 1}, {p50: 216000000, p85: 216000000, count: 1}], why: "the Done issue alone is the lead time; the one still Merged has its own figure"},
		{call: "devflow.flowLines", args: [{count: 2, lead: {p50: 388800000, p85: 388800000, count: 1}, leadToMerged: {p50: 216000000, p85: 216000000, count: 1}, perDay: 0.286, efficiency: null, roles: {}, biggestWait: null}, 7], expect: ["flow 7d: lead p50 4.5d p85 4.5d · lead to merged p50 2.5d p85 2.5d (1 not done) · throughput 0.286/day · efficiency n/a"], why: "unfinished issues have their own figure and an efficiency with no time reads n/a"},
		{call: "devflow.flowLines", args: [{count: 1, lead: null, leadToMerged: {p50: 216000000, p85: 216000000, count: 1}, perDay: 0.143, efficiency: 0.4, roles: {}, biggestWait: {role: "merged", share: 0.2}}, 7], expect: ["flow 7d: lead n/a (none Done) · lead to merged p50 2.5d p85 2.5d (1 not done) · throughput 0.143/day · efficiency 40% · biggest wait: merged (20%)"]},
		{call: "devflow.flowLines", args: [{count: 0}, 7], expect: ["flow 7d: nothing reached Merged, Live or Done"]},
	]}

	// An issue holding a slot that no work is moving is stuck (2026-11-14: 5 of 6 slots busy for two days, every session ended).
	"an issue holding a slot is stuck when no PR and no commit moved it for hours, or its PR cannot land": {suite: "devflow", steps: [
		{call: "devflow.stuckOf", args: [{key: "PRONTO-1", state: "Implementing", since: "2026-11-14T10:00:00Z", pr: null, commit: null}, "2026-11-14T12:00:00Z"], expect: null, why: "fresh work, started two hours ago, is not stuck"},
		{call: "devflow.stuckOf", args: [{key: "PRONTO-2", state: "Implementing", since: "2026-11-12T10:00:00Z", pr: null, commit: "2026-11-14T09:00:00Z"}, "2026-11-14T12:00:00Z"], expect: null, why: "old issue, but a commit on its branch three hours ago"},
		{call: "devflow.stuckOf", args: [{key: "PRONTO-444", state: "Implementing", since: "2026-11-12T12:00:00Z", pr: null, commit: null}, "2026-11-14T12:00:00Z"], expect: {key: "PRONTO-444", state: "Implementing", age: "2d", why: "no PR, no commits"}, why: "two days idle"},
		{call: "devflow.stuckOf", args: [{key: "PRONTO-5", state: "Implementing", since: "2026-11-12T12:00:00Z", pr: null, commit: "2026-11-13T12:00:00Z"}, "2026-11-14T12:00:00Z"], expect: {key: "PRONTO-5", state: "Implementing", age: "2d", why: "no PR, last commit 1d ago"}},
		{call: "devflow.stuckOf", args: [{key: "PRONTO-6", state: "Review", since: "2026-11-14T11:00:00Z", pr: {ci: "fail", auto: true}, commit: null}, "2026-11-14T12:00:00Z"], expect: {key: "PRONTO-6", state: "Review", age: "1h", why: "PR ci failed"}, why: "a failed ci is stuck however fresh"},
		{call: "devflow.stuckOf", args: [{key: "PRONTO-7", state: "Review", since: "2026-11-14T11:00:00Z", pr: {ci: "pending", auto: false}, commit: null}, "2026-11-14T12:00:00Z"], expect: {key: "PRONTO-7", state: "Review", age: "1h", why: "PR auto-merge not armed"}},
		{call: "devflow.stuckOf", args: [{key: "PRONTO-8", state: "Review", since: "2026-11-10T11:00:00Z", pr: {ci: "pending", auto: true}, commit: null}, "2026-11-14T12:00:00Z"], expect: null, why: "a PR with ci running and auto-merge armed is on its way"},
		{call: "devflow.stuckOf", args: [{key: "PRONTO-9", state: "Implementing", since: "2026-11-14T08:00:00Z", pr: null, commit: null}, "2026-11-14T12:00:00Z", 3], expect: {key: "PRONTO-9", state: "Implementing", age: "4h", why: "no PR, no commits"}, why: "the hours come from devflow.cue"},
		{call: "devflow.stuckLine", args: [{key: "PRONTO-444", state: "Implementing", age: "2d", why: "no PR, no commits"}], expect: "stuck: PRONTO-444 Implementing 2d, no PR, no commits"},
	]}
	"a flip issue waits for the release holding its fix (PRONTO-666); any other issue whose fix merged under another's PR moves to Merged (PRONTO-1050)": {suite: "devflow", steps: [
		{call: "devflow.waitsRelease", args: ["implementing", "Flip daily_notify on in brawl-chess", ["l-wait"], "l-wait"], expect: true, why: "PRONTO-238: its own PRs closed, the fix merged under PRONTO-617"},
		{call: "devflow.waitsRelease", args: ["implementing", "Flip daily_notify on in brawl-chess", [], "l-wait"], expect: false, why: "no label: it holds its slot"},
		{call: "devflow.waitsRelease", args: ["implementing", "fix the crash", ["l-wait"], "l-wait"], expect: false, why: "only a flip issue waits"},
		{call: "devflow.waitsRelease", args: ["review", "Flip daily_notify on in brawl-chess", ["l-wait"], "l-wait"], expect: false, why: "Review holds no slot anyway"},
		{call: "devflow.waitsRelease", args: ["implementing", "Flip daily_notify on in brawl-chess", ["l-wait"], null], expect: false, why: "the board has no such label"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: true, done: "flip", modules: ["brawl-chess"]}], expect: {wait: true}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "review", flip: true, done: "flip", modules: ["brawl-chess"]}], expect: {refused: "only an Implementing flip waits"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: false, openPr: false, role: "implementing", flip: true, done: "flip", modules: ["brawl-chess"]}], expect: {refused: "#1449 is not merged"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: true, role: "implementing", flip: false, done: "release", modules: ["brawl-chess"], released: ["brawl-chess", "studio"]}], expect: {refused: "it has an open pull request"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "release", modules: ["brawl-chess"], released: ["brawl-chess", "studio"]}], expect: {to: "merged"}, why: "PRONTO-432: #1501 closed unmerged; the fix merged in #1449"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "ready", flip: false, done: "release", modules: ["brawl-chess"], released: ["brawl-chess", "studio"]}], expect: {to: "merged"}, why: "PRONTO-857/854: shipped in #1494, never started"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "refine", flip: false, done: "release", modules: ["brawl-chess"], released: ["brawl-chess", "studio"]}], expect: {to: "merged"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "flip", modules: []}], expect: {to: "merged"}, why: "the flip finishes it; no module needed"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "merge", modules: ["plugins"]}], expect: {to: "done"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "release", modules: [], released: ["brawl-chess", "studio"]}], expect: {refused: "it is in no module release-cron releases, so no release would finish it"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "release", modules: ["aprende"], released: ["brawl-chess", "studio"]}], expect: {refused: "it is in no module release-cron releases, so no release would finish it"}, why: "an app release-cron does not release: its merge is never released, so nothing would take the issue to Done"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "release", modules: ["aprende", "studio"], released: ["brawl-chess", "studio"]}], expect: {to: "merged"}, why: "one of its modules is released"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "release", modules: ["studio"]}], expect: {refused: "it is in no module release-cron releases, so no release would finish it"}, why: "a flow that names no released module refuses; the answer is read from the flow, not from a list in the code"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "merge", modules: ["infra"], released: ["brawl-chess"]}], expect: {to: "done"}, why: "an infra issue is Done at its merge; no release is needed"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "merge", modules: ["design"], released: ["brawl-chess"]}], expect: {to: "done"}, why: "a design issue is Done at its merge"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "implementing", flip: false, done: "merge", modules: ["plugins"], released: []}], expect: {to: "done"}, why: "a plugins issue (wait is used for pronto-plugins pull requests) is Done at its merge, whatever the flow releases"},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "live", flip: false, done: "release", modules: ["brawl-chess"], released: ["brawl-chess", "studio"]}], expect: {refused: "it is live already"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: "cancelled", flip: false, done: "release", modules: ["brawl-chess"], released: ["brawl-chess", "studio"]}], expect: {refused: "a cancelled issue is never moved"}},
		{call: "devflow.waitPlan", args: [{key: "#1449", merged: true, openPr: false, role: null, flip: false, done: "release", modules: ["brawl-chess"], released: ["brawl-chess", "studio"]}], expect: {refused: "its state plays no role in the flow"}},
		{call: "devflow.fixReleased", args: [[{merged: true, held: true}]], expect: true},
		{call: "devflow.fixReleased", args: [[{merged: true, held: true}, {merged: true, held: false}]], expect: false, why: "an older fix is held, the newer one is not: the release is not the fix's yet"},
		{call: "devflow.fixReleased", args: [[]], expect: false},
		{call: "devflow.fixReleased", args: [[{merged: false, held: false}]], expect: false},
		{call: "devflow.fixReleased", args: [[{read: true, merged: true, held: true}, {read: false, merged: false, held: false}]], expect: false, why: "a linked pull request gh could not read may be a fix not yet released"},
		{call: "devflow.unwaited", args: [["l-bug", "l-wait", "l-on-hold"], "l-wait"], expect: ["l-bug", "l-on-hold"], why: "only the wait label goes; bug and on-hold stay"},
	]}
	// Tonight's rollups (bsoneca/pronto#2788, 2026-12-20): every run of a check is in gh's statusCheckRollup, so `ci` is listed twice,
	// the hold run that failed (22:34:26) and the run that passed (22:37:02), both on head fbf71a02 (committed 22:31:35).
	"a failed ci hold run older than the run that passed is no red (#2788)": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 2788, isDraft: false, commits: [{committedDate: "2026-12-20T22:31:35Z"}], comments: [], reviews: [], checks: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:36:56Z", completedAt: "2026-12-20T22:37:02Z"},
			{name: "security", workflowName: "ci", status: "COMPLETED", conclusion: "CANCELLED", startedAt: "2026-12-20T22:33:16Z", completedAt: "2026-12-20T22:33:46Z"},
			{name: "security", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:34:29Z", completedAt: "2026-12-20T22:34:57Z"},
		]}], "2026-12-20T22:50:00Z", 1], expect: [], why: "the failed hold run came first; the newer run of ci passed"},
	]}
	"a rollup listed newest run first reads the same: the newest run is the one that started last (#2788)": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 2788, isDraft: false, commits: [{committedDate: "2026-12-20T22:31:35Z"}], comments: [], reviews: [], checks: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:36:56Z", completedAt: "2026-12-20T22:37:02Z"},
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
		]}], "2026-12-20T22:50:00Z", 1], expect: [], why: "the rollup's order is no run order: the newest run is read by when it started"},
	]}
	"a newer ci run still going is not red, and a pull request it drives is not listed (#2791)": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 2791, isDraft: false, commits: [{committedDate: "2026-12-20T22:31:35Z"}], comments: [], reviews: [], checks: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
			{name: "ci", workflowName: "ci", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-20T22:36:56Z", completedAt: "0001-01-01T00:00:00Z"},
		]}], "2026-12-20T22:50:00Z", 1], expect: [], why: "a newer run of ci is still going: the old failure is not red, and the pull request is driven"},
	]}
	"a newer ci run still going shows as pending, not red, on a pull request idle for two hours (#2791)": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 2791, isDraft: false, commits: [{committedDate: "2026-12-20T21:00:00Z"}], comments: [], reviews: [], checks: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
			{name: "ci", workflowName: "ci", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-20T22:36:56Z", completedAt: "0001-01-01T00:00:00Z"},
		]}], "2026-12-21T01:00:00Z", 1], expect: [{repo: "bsoneca/pronto", number: 2791, age: "2h", why: "idle 2h; pending: ci"}], why: "idle for two hours with the newer run going: it shows as pending, not red"},
	]}
	"a ci re-run still queued, with no time at all, stands over the failure it replaces and shows as pending (#2791)": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 2791, isDraft: false, commits: [{committedDate: "2026-12-20T21:00:00Z"}], comments: [], reviews: [], checks: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
			{name: "ci", workflowName: "ci", status: "QUEUED", conclusion: "", startedAt: "0001-01-01T00:00:00Z", completedAt: "0001-01-01T00:00:00Z"},
		]}], "2026-12-21T01:00:00Z", 1], expect: [{repo: "bsoneca/pronto", number: 2791, age: "2h", why: "idle 2h; pending: ci"}], why: "gh gives a run that has not started the zero time, which is no time, not the oldest one: the failure it replaces is no red"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 2791, isDraft: false, commits: [{committedDate: "2026-12-20T22:31:35Z"}], comments: [], reviews: [], checks: [
			{name: "ci", workflowName: "ci", status: "QUEUED", conclusion: "", startedAt: "0001-01-01T00:00:00Z", completedAt: "0001-01-01T00:00:00Z"},
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
		]}], "2026-12-20T22:50:00Z", 1], expect: [], why: "the same in the other order of the rollup, and not idle: nothing is listed"},
	]}
	"control: a pass older than the failure does not clear it": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 9, isDraft: false, commits: [{committedDate: "2026-12-20T22:31:35Z"}], comments: [], reviews: [], checks: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:30:00Z", completedAt: "2026-12-20T22:30:30Z"},
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
		]}], "2026-12-20T22:50:00Z", 1], expect: [{repo: "bsoneca/pronto", number: 9, age: "0h", why: "red: ci 0h, no push since"}], why: "control: a pass that is older than the failure does not clear it"},
	]}
	"control: the gate's changed check and ci's changed check are two checks": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 10, isDraft: false, commits: [{committedDate: "2026-12-20T22:31:35Z"}], comments: [], reviews: [], checks: [
			{name: "changed", workflowName: "gate", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:36:00Z", completedAt: "2026-12-20T22:36:30Z"},
			{name: "changed", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:37:00Z", completedAt: "2026-12-20T22:37:10Z"},
		]}], "2026-12-20T22:50:00Z", 1], holds: [{repo: "bsoneca/pronto", number: 10}], why: "control: the gate's `changed` is another check than ci's `changed`, so a pass of one does not clear the other"},
	]}
	"pronto-devflow prs reads every run of a check from gh and lists no pull request whose newest ci run passed": {suite: "devflow", steps: [
		{call: "queue.watchPrsRun", args: [{commits: [{committedDate: "2026-12-20T22:31:35Z"}], rollup: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:36:56Z", completedAt: "2026-12-20T22:37:02Z"},
			{name: "gate", workflowName: "gate", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:37:04Z", completedAt: "2026-12-20T22:37:09Z"},
		]}, "2026-12-20T22:50:00Z"]}, {pick: ["line"], expect: ["forgotten PRs: none"], why: "#2788 as gh printed it"},
		{call: "queue.watchPrsRun", args: [{commits: [{committedDate: "2026-12-20T22:31:35Z"}], rollup: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:34:26Z"},
			{name: "ci", workflowName: "ci", status: "IN_PROGRESS", conclusion: "", startedAt: "2026-12-20T22:36:56Z", completedAt: "0001-01-01T00:00:00Z"},
		]}, "2026-12-20T22:50:00Z"]}, {pick: ["line"], expect: ["forgotten PRs: none"], why: "#2791 as gh printed it: the failed hold run and the run going, which only startedAt tells apart"},
		{call: "queue.watchPrsRun", args: [{commits: [{committedDate: "2026-12-20T22:31:35Z"}], rollup: [
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "FAILURE", startedAt: "2026-12-20T22:34:19Z", completedAt: "2026-12-20T22:40:00Z"},
			{name: "ci", workflowName: "ci", status: "COMPLETED", conclusion: "SUCCESS", startedAt: "2026-12-20T22:36:56Z", completedAt: "2026-12-20T22:37:02Z"},
		]}, "2026-12-20T22:50:00Z"]}, {pick: ["line"], expect: ["forgotten PRs: none"], why: "the newest run is the one that started last, not the one that finished last: an older run that ends after it is no red (only startedAt says so)"},
	]}
	"a pull request nobody drives is forgotten: no activity for an hour, or a failed check with no push since": {suite: "devflow", steps: [
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 1, isDraft: false, commits: [{committedDate: "2026-11-22T11:30:00Z"}], comments: [], reviews: [], checks: [{name: "ci", conclusion: "SUCCESS", completedAt: "2026-11-22T11:40:00Z"}]}], "2026-11-22T12:00:00Z", 1], expect: [], why: "a check completed 20 minutes ago"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 2, isDraft: false, commits: [{committedDate: "2026-11-22T09:00:00Z"}], comments: [{createdAt: "2026-11-22T09:30:00Z"}], reviews: [], checks: [{name: "ci", conclusion: "SUCCESS", completedAt: "2026-11-22T09:20:00Z"}]}], "2026-11-22T12:00:00Z", 1], expect: [{repo: "bsoneca/pronto", number: 2, age: "2h", why: "idle 2h"}], why: "the last thing, a comment, was two and a half hours ago"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 3, isDraft: true, commits: [], comments: [], reviews: [], checks: []}], "2026-11-22T12:00:00Z", 1], expect: [], why: "a draft is never listed"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 1647, isDraft: false, commits: [{committedDate: "2026-11-22T08:00:00Z"}], comments: [], reviews: [], checks: [{name: "review (security)", conclusion: "FAILURE", completedAt: "2026-11-22T10:00:00Z"}, {name: "ci", conclusion: "SUCCESS", completedAt: "2026-11-22T09:50:00Z"}]}], "2026-11-22T12:00:00Z", 1], expect: [{repo: "bsoneca/pronto", number: 1647, age: "2h", why: "idle 2h; red: review (security) 2h, no push since"}], why: "PR 1647: Codex red two hours, no commit after it"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 4, isDraft: false, commits: [{committedDate: "2026-11-22T11:50:00Z"}], comments: [], reviews: [], checks: [{name: "ci", conclusion: "FAILURE", completedAt: "2026-11-22T11:00:00Z"}]}], "2026-11-22T12:00:00Z", 1], expect: [], why: "a push after the failure: it is being driven"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 5, isDraft: false, commits: [{committedDate: "2026-11-22T11:10:00Z"}], comments: [], reviews: [], checks: [{name: "ci", conclusion: "FAILURE", completedAt: "2026-11-22T11:30:00Z"}, {name: "lint", conclusion: "CANCELLED", completedAt: "2026-11-22T11:30:00Z"}, {name: "x", conclusion: "SKIPPED", completedAt: "2026-11-22T11:30:00Z"}]}], "2026-11-22T12:00:00Z", 1], expect: [{repo: "bsoneca/pronto", number: 5, age: "0h", why: "red: ci 0h, no push since"}], why: "failed half an hour ago and not idle; cancelled and skipped checks are no failure"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto-plugins", number: 6, isDraft: false, commits: [{committedDate: "2026-11-22T10:00:00Z"}], comments: [], reviews: [{submittedAt: "2026-11-22T10:30:00Z"}], checks: []}], "2026-11-22T12:00:00Z", 2], expect: [], why: "idleHours 2: a review 90 minutes ago is activity"},
		{call: "devflow.forgottenPrs", args: [[{repo: "bsoneca/pronto", number: 7, isDraft: false, commits: [], comments: [], reviews: [], checks: []}], "2026-11-22T12:00:00Z", 1], expect: [{repo: "bsoneca/pronto", number: 7, age: "?", why: "idle ?"}], why: "nothing at all is dated"},
		{call: "devflow.forgottenLine", args: [[]], expect: "forgotten PRs: none"},
		{call: "devflow.forgottenLine", args: [[{repo: "bsoneca/pronto", number: 2, age: "2h", why: "idle 2h"}, {repo: "bsoneca/pronto-plugins", number: 9, age: "1d", why: "idle 1d"}]], expect: "forgotten PRs: bsoneca/pronto#2 (2h) idle 2h | bsoneca/pronto-plugins#9 (1d) idle 1d"},
	]}
	"a flag merged and off in production is pending, unless the owner holds it; one live while the spec says off is drift; --new reports each once": {suite: "devflow", steps: [
		{call: "devflow.pendingFlags", args: [[{app: "brawl-chess", flags: {ads: {default: false, note: "Rewarded ads (ir decision-ads).\nOff where released."}, premium: {default: true}}, live: {ads: false}, added: {ads: "2026-11-19T12:00:00Z"}, cases: {ads: "production"}}], [], "2026-11-22T12:00:00Z"], expect: [{app: "brawl-chess", flag: "ads", age: "3d", note: "Rewarded ads (ir decision-ads).", cases: "production"}], why: "default false and live false: pending, with its note's first line and its case; a flag on by default is not"},
		{call: "devflow.pendingFlags", args: [[{app: "studio", flags: {a: {default: false}, b: {default: false}}, live: {a: true, b: null}, added: {a: "2026-11-01T00:00:00Z", b: null}, cases: {a: "production", b: "unit only"}}], [], "2026-11-22T12:00:00Z"], expect: [{app: "studio", flag: "b", age: "?", note: "", cases: "unit only"}], why: "live true is flipped; a flag OFREP does not answer (null) is pending, undated, with no note and no case"},
		{call: "devflow.pendingFlags", args: [[{app: "studio", flags: {c: {default: false}}, live: {}, added: {c: "2026-11-22T09:30:00Z"}, cases: {}}], [], "2026-11-22T12:00:00Z"], expect: [{app: "studio", flag: "c", age: "2h", note: "", cases: "none"}], why: "a flag missing from the live answers is pending; a case missing is none"},
		{call: "devflow.pendingFlags", args: [[{app: "brawl-chess", flags: {capture_fights: {default: false, note: "boring fights"}, ads: {default: false}}, live: {capture_fights: false, ads: false}, added: {capture_fights: "2026-11-10T00:00:00Z", ads: "2026-11-10T00:00:00Z"}, cases: {}}], [{app: "brawl-chess", flag: "capture_fights", why: "the owner holds it"}], "2026-11-22T12:00:00Z"], expect: [{app: "brawl-chess", flag: "ads", age: "12d", note: "", cases: "none"}], why: "capture_fights is held and never listed"},
		{call: "devflow.pendingFlags", args: [[{app: "studio", flags: {capture_fights: {default: false}}, live: {}, added: {}, cases: {}}], [{app: "brawl-chess", flag: "capture_fights", why: "x"}], "2026-11-22T12:00:00Z"], expect: [{app: "studio", flag: "capture_fights", age: "?", note: "", cases: "none"}], why: "a hold is of one app's flag, not of the name"},
		{call: "devflow.pendingFlags", args: [[{app: "studio", flags: {n: {default: "x"}, z: {default: false}, m: {default: false}}, live: {}, added: {}, cases: {}}], [], "2026-11-22T12:00:00Z"], expect: [{app: "studio", flag: "m", age: "?", note: "", cases: "none"}, {app: "studio", flag: "z", age: "?", note: "", cases: "none"}], why: "a flag whose default is not false is never pending; undated flags tie by app, then by name"},
		{call: "devflow.pendingFlags", args: [[
			{app: "aprende", flags: {obmep: {default: false}}, live: {}, added: {obmep: "2026-11-20T00:00:00Z"}, cases: {}},
			{app: "brawl-chess", flags: {zeta: {default: false}, alpha: {default: false}, ads: {default: false}}, live: {}, added: {zeta: "2026-11-10T00:00:00Z", alpha: "2026-11-20T00:00:00Z", ads: null}, cases: {}},
			{app: "studio", flags: {late: {default: false}}, live: {}, added: {late: "2026-11-25T00:00:00Z"}, cases: {}},
		], [], "2026-11-26T00:00:00Z"]}, {map: {get: "flag"}, expect: ["zeta", "obmep", "alpha", "late", "ads"], why: "oldest added first, whatever the app or name: brawl-chess/zeta (the 10th) before aprende/obmep; obmep and alpha were added together, so the app decides; the undated ads last (the owner, 2026-11-15: flags FIFO)"},
		{call: "devflow.pendingFlags", args: [[], [], "2026-11-22T12:00:00Z"], expect: []},
		{call: "devflow.driftFlags", args: [[{app: "brawl-chess", flags: {seek_notify: {default: false}, daily_notify: {default: false}, ads: {default: false}, premium: {default: true}}, live: {seek_notify: true, daily_notify: true, ads: false, premium: true, birosca_army: true, roman_army: true}, added: {}, cases: {}}]], expect: [{app: "brawl-chess", flag: "daily_notify"}, {app: "brawl-chess", flag: "seek_notify"}], why: "live true over a spec's default false is drift; live keys that are no flag of the spec (armiesLive rows) and a default true are not"},
		{call: "devflow.driftFlags", args: [[{app: "studio", flags: {a: {default: false}}, live: {a: false}, added: {}, cases: {}}]], expect: []},
		{call: "devflow.newPending", args: [[{app: "a", flag: "x"}, {app: "a", flag: "y"}, {app: "b", flag: "x"}], ["pending:a/x"]], expect: [{app: "a", flag: "y"}, {app: "b", flag: "x"}], why: "a/x was reported; the same name in another app is new"},
		{call: "devflow.newPending", args: [[{app: "a", flag: "x"}], ["pending:a/x", "pending:a/gone"]], expect: []},
		{call: "devflow.newPending", args: [[{app: "a", flag: "x"}], ["pending:a/x"], "drift"], expect: [{app: "a", flag: "x"}], why: "a flag reported as pending, then flipped and not recorded, is a new report as drift"},
		{call: "devflow.newPending", args: [[{app: "a", flag: "x"}], ["pending:a/x", "drift:a/x"], "drift"], expect: []},
		{call: "devflow.pendingFlags", args: [[{app: "aprende", flags: {obmep: {default: false}}, live: {}, added: {}, cases: {obmep: null}}], [], "2026-11-22T12:00:00Z"], expect: [{app: "aprende", flag: "obmep", age: "?", note: "", cases: null}], why: "cases that could not be read are unknown, not none"},
		{call: "devflow.pendingLine", args: [[{app: "aprende", flag: "obmep", age: "?", cases: null}]], expect: "pending flags: aprende/obmep (?, cases: ?)", why: "unknown cases read ?, never no"},
		{call: "devflow.pendingLine", args: [[]], expect: "pending flags: none"},
		{call: "devflow.unavailableLines", args: [[{app: "aprende", reason: "ofrep https://aprende.bsoneca.com geografia_6_9: 405"}, {app: "studio", reason: "cue export . in x: boom"}]], expect: ["pending flags: aprende unavailable (ofrep https://aprende.bsoneca.com geografia_6_9: 405)", "pending flags: studio unavailable (cue export . in x: boom)"], why: "an app whose flags cannot be read is its own line, so the others are still reported"},
		{call: "devflow.unavailableLines", args: [[]], expect: []},
		{call: "devflow.pendingLine", args: [[], true], expect: "pending flags: none new", why: "--new with nothing new does not read as no flag pending"},
		{call: "devflow.pendingLine", args: [[{app: "brawl-chess", flag: "ads", age: "3d", cases: "production"}, {app: "studio", flag: "a", age: "1d", cases: "waived"}, {app: "studio", flag: "b", age: "?", cases: "unit only"}, {app: "studio", flag: "c", age: "?", cases: "scenario only"}, {app: "studio", flag: "d", age: "?", cases: "none"}]], expect: "pending flags: brawl-chess/ads (3d, cases: production) | studio/a (1d, cases: waived) | studio/b (?, cases: unit only (push refuses)) | studio/c (?, cases: no production scenario (push refuses)) | studio/d (?, cases: none (push refuses))", why: "only a production scenario or the owner's waiver reads as a flag push accepts: unit cases alone read unit only, as push's production check refuses them"},
		{call: "devflow.pendingLine", args: [[], false, [{app: "brawl-chess", flag: "seek_notify"}, {app: "brawl-chess", flag: "daily_notify"}]], expect: "pending flags: none; drift: brawl-chess/seek_notify live=true spec=false | brawl-chess/daily_notify live=true spec=false", why: "drift is its own part of the line, so the lead opens a record PR"},
	]}
}
