// The release hook (devflow/hook.ts tellReleased, devflow/released.ts) over the real Plane adapter on a made-up board in memory
// (tests/unit/devflow_release_hook.js): it reads only the released app's issues, once, whole or not at all; reads each issue again just before it
// writes; makes at most four calls at once; and a run stopped after any write is finished by the next one.
package unit

import "list"

// What a release writes to the made-up board, by the issue it writes.
_released: {
	"14": ["comment i14 <p>Merged → Done: shop released <commit></p>", "move i14 Done"]
	"12": ["comment i12 <p>Merged → Live: shop released <commit></p>", "move i12 Live"]
	"11": ["comment i11 <p>Merged → Live: shop released <commit></p>", "move i11 Live"]
	"5": ["comment i5 <p>Live → Done: shop released <commit></p>", "move i5 Done"]
	"4": ["comment i4 <p>Merged → Live: shop released <commit></p>", "move i4 Live"]
	"2": ["comment i2 <p>Merged → Live: shop released <commit></p>", "move i2 Live"]
	"1": ["comment i1 <p>Merged → Done: shop released <commit></p>", "move i1 Done"]
	"7": ["comment i7 <p>#7 released in shop <commit>: the flip can run</p>", "labels i7 []"]
	bell: (#filed & {n: 15}).out
}
#filed: {
	n: int
	out: ["create Remove flag bell from shop", "link i\(n) https://plane.test/acme/browse/ACME-10/", "module i\(n) shop"]
}
#wrote: {
	without: {[string]: true}
	out: [for k, w in _released if without[k] == _|_ for l in w {l}]
}
_allReleased: (#wrote & {without: {}}).out

cases: {
	"a release moves only the app's issues it holds, and files the removal due": {suite: "devflow", steps: [
		{call: "releasedrun.run", args: [{}], holds: {wrote: _allReleased, most: 4, said: [
			"#14 Merged → Done", "#12 Merged → Live", "#11 Merged → Live", "#5 Live → Done", "#4 Merged → Live", "#2 Merged → Live", "#1 Merged → Done", "#7 no longer waits for a release (#7 released)",
			"bell: filed #15 Remove flag bell from shop (flip ACME-10 Done 2026-01-01T00:00:00Z)",
		]}, why: "a flagless fix ends (from Live too), a flagged one and one also in the infra, design or plugins module go Live; one released pull request of two is enough; a flip whose fix came after the release still waits; one merged after the release, one in no module and one in another app's stay, though the release holds their pull requests; four calls at once, never more"},
		{call: "releasedrun.run", args: [{pages: 5}], holds: {wrote: _allReleased, under120: true}, why: "the same board in pages of five; the step with the most board calls: past 120 the hook's gate makes it wait a real minute, so a larger seed needs larger pages here"},
	]}

	"a board that is not read whole is not written": {suite: "devflow", steps: [
		{call: "releasedrun.run", args: [{pages: 2, fail: "modules/shop/module-issues", failPage: 2}], holds: {wrote: []}, why: "a later page of the app's issues fails"},
		{call: "releasedrun.run", args: [{fail: "modules/infra/module-issues"}], holds: {wrote: []}, why: "the infra module decides where a flagless issue ends"},
		{call: "releasedrun.run", args: [{fail: "issues/i3/links"}], holds: {wrote: []}, why: "an issue's links are read before the first write"},
		{call: "releasedrun.run", args: [{short: 9}], holds: {wrote: []}, why: "Plane says one issue more than it lists, each time"},
		{call: "releasedrun.run", args: [{short: 1}], holds: {wrote: _allReleased}, why: "once: the list changed while it was read, so it is read again"},
	]}

	"an issue that changed since it was read, or cannot be read again, is left for the next release": {suite: "devflow", steps: [
		{call: "releasedrun.run", args: [{fail: "issues/ACME-1/"}], holds: {wrote: (#wrote & {without: "1": true}).out, warned: ["devflow: WARNING: #1 not moved: plane GET /workspaces/acme/issues/ACME-1/: 400 {\"error\":\"no\"}"]}, why: "a read that fails is said, and the others are moved"},
		for what, set in {
			state: state: "Implementing"
			title: name:  "Another"
			labels: labels: ["on-hold"]
			flag: description_html: "<p>Flag: late</p>"
			modules: modules: ["shop", "infra"]
			"pull requests": links: []
		} {
			{call: "releasedrun.run", args: [{change: {n: 1, "set": set}}], holds: {wrote: (#wrote & {without: "1": true}).out, warned: ["devflow: WARNING: #1 not moved: its \(what) changed while the board was read"]}}
		},
		{call: "releasedrun.run", args: [{change: {n: 2, set: modules: ["other"]}}], holds: {wrote: (#wrote & {without: "2": true}).out}, why: "it left the app"},
		{call: "releasedrun.run", args: [{change: {n: 7, set: labels: ["waits-release", "on-hold"]}}], holds: {wrote: (#wrote & {without: "7": true}).out}, why: "writing the labels read first would have taken the new one off"},
	]}

	"a removal is never filed twice": {suite: "devflow", steps: [
		{call: "releasedrun.run", args: [{fail: "search"}], holds: {wrote: (#wrote & {without: bell: true}).out}, why: "a search that fails files nothing"},
		{call: "releasedrun.run", args: [{add: [{n: 15, state: "Cancelled", name: "Remove flag bell from shop"}]}], holds: {wrote: (#wrote & {without: bell: true}).out}, why: "in the app's module, in any state, it was decided already"},
		{call: "releasedrun.run", args: [{add: [{n: 15, state: "Cancelled", name: "Remove flag bell from shop", modules: []}]}], holds: {wrote: [for l in _allReleased if l != "create Remove flag bell from shop" {l}]}, why: "in no module: finished, not filed again"},
		{call: "releasedrun.run", args: [{add: [{n: 15, state: "Backlog", name: "Remove flag bell from shop-two", modules: ["other"]}]}], holds: {wrote: [for l in (#wrote & {without: bell: true}).out {l}, for l in (#filed & {n: 16}).out {l}]}, why: "another app's title that holds this one's"},
	]}

	"a run stopped after any write is finished by the next release's, with nothing written twice": {suite: "devflow", steps: [
		{call: "releasedrun.stopped", args: [], expect: {
			writes: [for _ in list.Range(0, 7, 1) for w in ["comment", "move"] {w}, "comment", "labels", "create", "link", "module"]
			unlike: [], again: []
		}},
		{call: "releasedrun.run", args: [{add: [{n: 15, state: "Merged", prs: [1], comments: ["<p>Merged → Done: shop released 12345678</p>"]}]}], holds: {wrote: ["comment i15 <p>Merged → Done: shop released <commit></p>", "move i15 Done", for l in (#wrote & {without: bell: true}).out {l}, for l in (#filed & {n: 16}).out {l}]}, why: "a comment from before the issue came back to Merged is an earlier release's"},
		{call: "releasedrun.run", args: [{add: [{n: 15, state: "Implementing", prs: [7], name: "Flip lamp on in shop", labels: ["waits-release"], late: ["<p>#7 released in shop-two 12345678: the flip can run</p>"]}]}], holds: {wrote: [for k, w in _released if k != "7" && k != "bell" for l in w {l}, "comment i15 <p>#7 released in shop <commit>: the flip can run</p>", "labels i15 []", for l in _released["7"] {l}, for l in (#filed & {n: 16}).out {l}]}, why: "another app's comment, whose name starts with this one's"},
		for why, left in {
			"its history cannot be read": {issue: {}, spec: fail: "issues/i15/activities", said: "plane GET /workspaces/acme/projects/p/issues/i15/activities/?per_page=100: 400 {\"error\":\"no\"}"}
			"its history is empty": {spec: {}, issue: moves: [], said: "plane: the activity of issue i15 is empty, though it holds at least its creation"}
		} {
			{call: "releasedrun.run", args: [{add: [{n: 15, state: "Merged", prs: [1], late: ["<p>Merged → Done: shop released 12345678</p>"], left.issue}], left.spec}], holds: {wrote: [for l in (#wrote & {without: bell: true}).out {l}, for l in (#filed & {n: 16}).out {l}], warned: ["devflow: WARNING: #15 not moved: \(left.said)"]}, "why": "\(why): a stopped run's comment is there, this issue waits and the others are told"}
		},
	]}

	"the hook's gate holds the calls at once and the calls a minute": {suite: "devflow", steps: [
		{call: "releasedrun.gate", args: [{calls: 125}], expect: {most: 4, began: [for x in list.Range(0, 125, 1) {[if x < 120 {0}, 60][0]}]}, why: "the hook's own: four at once, and 120 of the board's in a minute"},
		{call: "releasedrun.gate", args: [{calls: 7, atOnce: 2, perMinute: 3}], expect: {most: 2, began: [0, 0, 0, 60, 60, 60, 120]}},
		{call: "releasedrun.gate", args: [{calls: 7, atOnce: 2, perMinute: 3, counted: false}], expect: {most: 2, began: [0, 0, 0, 0, 0, 0, 0]}, why: "a call that is not the board's is held only by the first"},
	]}
}
