// The dev flow's notification routes and the owner's asks (devflow/workflow_notify.cue; the pure rules in
// devflow/notify.js) held to cases: every route of the table is the one routeFor answers, every line the
// routes quote is in the file it names, and ownerAsksOf lists the asks of a head as pending until a settle
// marker, posted after the owner's yes in chat, records it. The agents and the owner share one GitHub login, so
// no case lets a comment's author or free text settle anything; a settled list is a record, not approval.
package unit

import (
	df "github.com/bsoneca/pronto-plugins/devflow"
)

_head:  "0123456789abcdef0123456789abcdef01234567"
_head2: "fedcba9876543210fedcba9876543210fedcba98"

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
		{call: "notify.ownerAsksOf", args: [[for k in df.workflow.notify.ownerAsk.kinds {{body: "<!-- owner-ask: \(k) \(_head) -->"}}], _head], expect: {pending: [for k in df.workflow.notify.ownerAsk.kinds {{kind: k, sha: _head}}], settled: []}},
	]}
	"devflow notify: an ask of the head is pending, said on its own line among other words": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "Held: .github/workflows/ci.yml changed.\n<!-- owner-ask: held-file \(_head) -->\nAsked in chat."},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: a settle marker with the owner's quoted words settles its ask, and records the words": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head) -->\n> yes, merge it"},
		], _head], expect: {pending: [], settled: [{kind: "held-file", sha: _head, words: "yes, merge it"}]}},
	]}
	"devflow notify: the agent and the owner share a login: a comment signed as the owner settles nothing": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->", user: "bsoneca"},
			{body: "yes", user: "bsoneca", owner: true},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: free text settles nothing: yes, yes with the sha, yes?, not yes": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "yes"},
			{body: "yes 0123abcd"},
			{body: "yes \(_head)"},
			{body: "yes?"},
			{body: "not yes"},
			{body: "yes held-file"},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: a settle marker with no quote line of the owner's words settles nothing": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head) -->\nyes, merge it"},
			{body: "<!-- owner-yes: held-file \(_head) -->\n>"},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: a settle marker before its ask settles nothing": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-yes: held-file \(_head) -->\n> yes"},
			{body: "<!-- owner-ask: held-file \(_head) -->"},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: one settle marker settles only its own kind: two asks, one settle, one stays pending": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-ask: pause-release \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head) -->\n> yes the held file"},
		], _head], expect: {pending: [{kind: "pause-release", sha: _head}], settled: [{kind: "held-file", sha: _head, words: "yes the held file"}]}},
	]}
	"devflow notify: a settle marker for another head settles nothing": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head2) -->\n> yes"},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: a push voids the ask: a new head has none pending, settled or not": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head) -->\n> yes"},
		], _head2], expect: {pending: [], settled: []}},
	]}
	"devflow notify: the yes of a head is not the yes of the next: the new head's ask is pending": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head) -->\n> yes"},
			{body: "<!-- owner-ask: held-file \(_head2) -->"},
		], _head2], expect: {pending: [{kind: "held-file", sha: _head2}], settled: []}},
	]}
	"devflow notify: the same ask posted twice is one ask, and a settled one is not asked again by a repost": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-ask: held-file \(_head) -->"},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "<!-- owner-yes: held-file \(_head) -->\n> yes"},
			{body: "<!-- owner-ask: held-file \(_head) -->"},
		], _head], expect: {pending: [], settled: [{kind: "held-file", sha: _head, words: "yes"}]}},
	]}
	"devflow notify: a quote-reply of an ask is no new ask, and a quoted settle marker settles nothing": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "> <!-- owner-ask: held-file \(_head) -->\nI will look."},
		], _head], expect: {pending: [], settled: []}},
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
			{body: "> <!-- owner-yes: held-file \(_head) -->\n> > yes"},
		], _head], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: a marker in code is no ask: a fenced block or an inline span": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "Write it as\n```\n<!-- owner-ask: held-file \(_head) -->\n```"},
			{body: "or `<!-- owner-ask: held-file \(_head) -->` inline"},
		], _head], expect: {pending: [], settled: []}},
	]}
	"devflow notify: a marker in the middle of a line is no ask": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "see <!-- owner-ask: held-file \(_head) --> there"},
		], _head], expect: {pending: [], settled: []}},
	]}
	"devflow notify: a kind the flow does not ask is no ask, flips and held flags among them": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: flip \(_head) -->"},
			{body: "<!-- owner-ask: held-flag \(_head) -->"},
			{body: "<!-- owner-ask: start-work \(_head) -->"},
		], _head], expect: {pending: [], settled: []}},
	]}
	"devflow notify: the hex is read in either case, and the sha comes back in lower case": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 0123456789ABCDEF0123456789ABCDEF01234567 -->"},
		], "0123456789abcdef0123456789abcdef01234567"], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file \(_head) -->"},
		], "0123456789ABCDEF0123456789ABCDEF01234567"], expect: {pending: [{kind: "held-file", sha: _head}], settled: []}},
	]}
	"devflow notify: a head that is not 40 hex is an error, never an empty list": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[], "0123abcd"], throws: "40 hex"},
		{call: "notify.ownerAsksOf", args: [[], ""], throws: "40 hex"},
		{call: "notify.ownerAsksOf", args: [[], "0123456789abcdef0123456789abcdef0123456g"], throws: "40 hex"},
	]}
	"devflow notify: an ask that carries only 8 hex is no ask for the head": {suite: "devflow", steps: [
		{call: "notify.ownerAsksOf", args: [[
			{body: "<!-- owner-ask: held-file 01234567 -->"},
		], _head], expect: {pending: [], settled: []}},
	]}
}
