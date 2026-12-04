// Who is told what, and when: the dev flow's notification routes as a table, not a state machine. A route is
// one event, the one channel it travels by, whom it reaches, the key that makes it once, and what closes it;
// the schema refuses a route with no dedup key, so a notice that could repeat every pass cannot be written.
// devflow/notify.js (routeFor, ownerAsksOf) is held to this file by tests/unit/devflow_notify.cue. Every
// time a route's text shows is in Brasilia time (BRT), never UTC. Each route says where it comes from
// (#NSource): a line quoted word for word, or the owner's decision recorded here alone.
package devflow

// A route's source: #Source's, or a line quoted from one more file; `pronto:AGENTS.md` is bsoneca/pronto's own,
// a repository this one does not hold, so its quotes are not read by the unit cases.
#NSource: #Source | {
	file!:  "devflow/README.md" | "alerts/README.md" | "pronto:AGENTS.md"
	quote!: string & =~"^.{10,240}$"
}

// A route's words: never empty, and no time of the day in UTC (a time is BRT).
#Text: string & !="" & !~"(?i)\\b(utc|gmt)\\b|\\d{2}:\\d{2}(:\\d{2})?Z\\b"

#NRule: {
	says!: string
	src!:  #NSource
}

#Route: {
	// The thing that happened.
	event!: #Text
	// Where the notice is posted or sent.
	channel!: #Text
	// Who reads it.
	audience!: #Text
	// What makes it one notice and not many: no key, no route.
	dedup!: #Text
	// What ends it.
	closedBy!: #Text
	src!:      #NSource
}

_told: {owner: "2026-12-04", says: "the owner is told outcomes and asks, never progress"}

workflow: notify: {
	routes: [string]: #Route
	routes: {
		automerge: {
			event:    "automerge holds, conflicts or retargets a pull request"
			channel:  "PR comment `<!-- automerge: key-sha8 -->`"
			audience: "the PR's agent"
			dedup:    "once per head"
			closedBy: "a new head or the merge"
			src:      _told
		}
		codex: {
			event:    "Codex finds a P1 or a P2 on a pull request"
			channel:  "the one Codex comment"
			audience: "the PR's agent"
			dedup:    "edited each push"
			closedBy: "P1 fixed; P2 replied with its key"
			src: {file: "pronto:AGENTS.md", quote: "Codex P2 never fails `ci`: the pull request's agent files it as an issue and replies on the"}
		}
		releaseCulprit: {
			event:    "a release fails on a culprit, a flake or a new feature"
			channel:  "PR comment and notes file, with a toast"
			audience: "the author's session, else the lead"
			dedup:    "once per culprit"
			closedBy: "the fix PR merged"
			src:      _told
		}
		releaseFailed: {
			event:    "a release fails with no culprit"
			channel:  "notes file"
			audience: "the lead"
			dedup:    "once per run"
			closedBy: "the fix-first issue"
			src:      _told
		}
		criticalAlert: {
			event:    "a CRITICAL alert opens or closes"
			channel:  "ntfy, `<display name>: <state>` only"
			audience: "the owner's phone"
			dedup:    "once per id:state"
			closedBy: "none"
			src: {file: "alerts/README.md", quote: "The phone is told only `<display name>: <state>`, for the severities in `push` (CRITICAL by default)."}
		}
		alertBug: {
			event:    "an alert is classified as a bug"
			channel:  "board bug"
			audience: "the lanes"
			dedup:    "once per policy and class"
			closedBy: "the issue is Done"
			src: {file: "devflow/README.md", quote: "each is filed once as a bug"}
		}
		stuck: {
			event:    "an idle session, a forgotten PR or a stuck issue"
			channel:  "SendMessage"
			audience: "that session, else a new session"
			dedup:    "once per status pass"
			closedBy: "a pull, a push or a move"
			src:      _told
		}
		loopReport: {
			event:    "a loop pass reports"
			channel:  "chat, \"Do not wait for an answer.\""
			audience: "the owner"
			dedup:    "once per pass"
			closedBy: "none"
			src:      _told
		}
		ownerAsk: {
			event:    "the owner must say yes"
			channel:  "chat naming the PR, its head and its diff, and the PR comment `<!-- owner-ask: <kind> <sha8> -->`"
			audience: "the owner"
			dedup:    "once per ask and head"
			closedBy: "the owner's yes for that head; a push voids it"
			src: {file: "pronto:AGENTS.md", quote: "owner's (every agent's) agent asks the owner in chat, naming it, its head SHA and its workflow"}
		}
	}

	// What the owner is asked, and what the owner is never asked. An ask is a PR comment carrying the
	// marker; it is pending until a later comment of the owner says yes for its sha8, and a push (a
	// different head) voids it. notify.js `ownerAsksOf` reads the marker.
	ownerAsk: {
		marker: "<!-- owner-ask: <kind> <sha8> -->"
		kinds: ["held-file", "collaborator-merge", "node-first-apply", "live-waived", "pause-release", "delete-secret", "unpark-app", "framework-pin"]
		never: ["flips", "starting work", "held flags"]
		#Ask: {
			kind: or(kinds)
			sha8: =~"^[0-9a-f]{8}$"
		}
		rules: [...#NRule] & [
			{
				says: "the owner is told outcomes and asks, never progress: a flip, the start of work and a held flag are never asked"
				src:  _told
			},
			{
				says: "a held file is asked in chat, naming the PR, its head SHA and its diff, and merged only on the yes for that head"
				src: {file: "pronto:AGENTS.md", quote: "owner's (every agent's) agent asks the owner in chat, naming it, its head SHA and its workflow"}
			},
			{
				says: "a push after the yes needs a new one"
				src: {file: "pronto:AGENTS.md", quote: "a push after the yes needs a new one."}
			},
		]
	}
}

// What the routes must refuse: a route with no dedup key, an empty one, a time in UTC, a quote too short.
notifyRefusals: {
	_ok: {event: "e", channel: "c", audience: "a", dedup: *"once per head" | string, closedBy: *"x" | string, src: _told}
	emptyDedup: ((#Route & _ok & {dedup: ""}).dedup == _|_) & true
	noDedup: ((#Route & {event: "e", channel: "c", audience: "a", closedBy: "x", src: _told}).dedup == _|_) & true
	utcTime: ((#Route & _ok & {closedBy: "the next pass at 13:00 UTC"}).closedBy == _|_) & true
	zuluTime: ((#Route & _ok & {closedBy: "the pass of 2026-12-04T16:00:00Z"}).closedBy == _|_) & true
	brtTime: (#Route & _ok & {closedBy: "the next pass at 13:00 BRT"}).closedBy == "the next pass at 13:00 BRT"
	shortQuote: ((#Route & _ok & {src: {file: "alerts/README.md", quote: "short"}}).src == _|_) & true
	unknownKind: ((workflow.notify.ownerAsk.#Ask & {kind: "flip", sha8: "0123abcd"}).kind == _|_) & true
	badSha: ((workflow.notify.ownerAsk.#Ask & {kind: "held-file", sha8: "xyz"}).sha8 == _|_) & true
}
