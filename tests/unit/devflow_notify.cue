// The dev flow's notification routes and the owner's asks (devflow/workflow_notify.cue; the pure rules in
// devflow/notify.js) held to cases: every route of the table is the one routeFor answers, every line the
// routes quote is in the file it names, and ownerAsksOf keeps an ask pending until the owner's yes for that
// head and drops it when the head moves.
package unit

import (
	df "github.com/bsoneca/pronto-plugins/devflow"
)

_ask: {kind: string, sha: string, body: "<!-- owner-ask: \(kind) \(sha) -->"}

// Every source of the routes and the asks that quotes a file.
_notifyQuotes: [
	for _, r in df.workflow.notify.routes if r.src.quote != _|_ {r.src},
	for r in df.workflow.notify.ownerAsk.rules if r.src.quote != _|_ {r.src},
]

cases: {
	"devflow notify: every quote is in the file it names, word for word": {suite: "devflow", steps: [
		{call: "queue.quotesMissing", args: [[for s in _notifyQuotes {file: s.file, quote: s.quote}]], expect: []},
	]}
	"devflow notify: routeFor answers the table of workflow_notify.cue for every event": {suite: "devflow", steps: [
		for id, r in df.workflow.notify.routes {
			{call: "notify.routeFor", args: [id], expect: {channel: r.channel, audience: r.audience, dedup: r.dedup, closedBy: r.closedBy}}
		},
	]}
	"devflow notify: an event with no route has none": {suite: "devflow", steps: [
		{call: "notify.routeFor", args: ["progress"], expect: null},
		{call: "notify.routeFor", args: ["toString"], expect: null},
	]}
	"devflow notify: the kinds the marker takes are workflow_notify.cue's": {suite: "devflow", steps: [
		{value: df.workflow.notify.ownerAsk.kinds},
		{call: "notify.ownerAsksOf", args: [[for k in df.workflow.notify.ownerAsk.kinds {{body: "<!-- owner-ask: \(k) 0123abcd -->"}}], "0123abcdef0123456789"], expect: [for k in df.workflow.notify.ownerAsk.kinds {{kind: k, sha8: "0123abcd"}}]},
	]}
	"devflow notify: an ask of the head is pending": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "Held: .github/workflows/ci.yml changed.\n<!-- owner-ask: held-file 0123abcd -->"},
		], "0123abcdef0123456789"], expect: [{kind: "held-file", sha8: "0123abcd"}]},
	]}
	"devflow notify: the owner's yes for that sha8 settles it": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
			{owner: true, body: "Yes, 0123abcd"},
		], "0123abcdef0123456789"], expect: []},
	]}
	"devflow notify: a yes that names another sha8 settles nothing": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
			{owner: true, body: "yes 99999999"},
		], "0123abcdef0123456789"], expect: [{kind: "held-file", sha8: "0123abcd"}]},
	]}
	"devflow notify: an owner comment with no yes settles nothing": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
			{owner: true, body: "not yet, 0123abcd"},
		], "0123abcdef0123456789"], expect: [{kind: "held-file", sha8: "0123abcd"}]},
	]}
	"devflow notify: a yes before the ask does not settle it": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{owner: true, body: "yes 0123abcd"},
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
		], "0123abcdef0123456789"], expect: [{kind: "held-file", sha8: "0123abcd"}]},
	]}
	"devflow notify: a push voids the ask: a new head has none pending": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
		], "fedcba9876543210"], expect: []},
	]}
	"devflow notify: the yes of a head is not the yes of the next: the new head's ask is pending": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
			{owner: true, body: "yes 0123abcd"},
			{body: "<!-- owner-ask: held-file fedcba98 -->"},
		], "fedcba9876543210"], expect: [{kind: "held-file", sha8: "fedcba98"}]},
	]}
	"devflow notify: two kinds on one head are two asks, each settled by its own yes": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
			{body: "<!-- owner-ask: pause-release 0123abcd -->"},
		], "0123abcdef0123456789"], expect: [{kind: "held-file", sha8: "0123abcd"}, {kind: "pause-release", sha8: "0123abcd"}]},
	]}
	"devflow notify: the same ask posted twice is one ask": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
		], "0123abcdef0123456789"], expect: [{kind: "held-file", sha8: "0123abcd"}]},
	]}
	"devflow notify: an ask settled is not asked again by a repost": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
			{owner: true, body: "yes 0123abcd"},
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
		], "0123abcdef0123456789"], expect: []},
	]}
	"devflow notify: a kind the flow does not ask is no ask, flips and held flags among them": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: flip 0123abcd -->"},
			{body: "<!-- owner-ask: held-flag 0123abcd -->"},
			{body: "<!-- owner-ask: start-work 0123abcd -->"},
		], "0123abcdef0123456789"], expect: []},
	]}
	"devflow notify: a marker in the owner's own comment is no ask": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{owner: true, body: "<!-- owner-ask: held-file 0123abcd -->"},
		], "0123abcdef0123456789"], expect: []},
	]}
	"devflow notify: a head given in capitals is the same head": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123abcd -->"},
		], "0123ABCDEF"], expect: [{kind: "held-file", sha8: "0123abcd"}]},
	]}
}
