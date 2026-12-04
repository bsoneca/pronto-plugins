// The incident and fingerprint machines of workflow_alerts.cue held to cases, as data: each says what was read
// and the state that follows. `cue vet -c=false ./devflow` fails when #Incident or #Fingerprint gives another
// answer, and refusals says what the inputs must not accept.
package devflow

import "encoding/json"

incidentCases: [string]: {
	in: #IncidentIn
	want: {
		state:  string
		file?:  bool
		phone?: string | null
	}
}

incidentCases: {
	"a read answered 200 with no incident is none": {
		in: {count: 0}
		want: {state: "none", file: false}
	}
	"a 403 is unavailable, never none": {
		in: {read: 403, count: 0}
		want: {state: "unavailable", phone: null}
	}
	"a 401 is unavailable, even though the inbox holds an incident": {
		in: {read: 401, count: 1, class: "bug"}
		want: {state: "unavailable", file: false}
	}
	"a 503 is unavailable": {
		in: {read: 503, count: 0}
		want: {state: "unavailable"}
	}
	"an incident nobody classified is open": {
		in: {count: 1}
		want: {state: "open", file: false}
	}
	"classified as noise it is noise, and nothing is filed": {
		in: {count: 1, class: "noise"}
		want: {state: "noise", file: false}
	}
	"classified as a bug and not on the board it is filed now": {
		in: {count: 1, class: "bug"}
		want: {state: "bug", file: true}
	}
	"a bug the board check finds is filed already, and is not filed again": {
		in: {count: 1, class: "bug", onBoard: true}
		want: {state: "filed", file: false}
	}
	"a bug with its issue open stays filed, though its incident closed": {
		in: {count: 1, class: "bug", issue: "open", closed: true, incident: "CLOSED"}
		want: {state: "filed", file: false}
	}
	"a bug whose issue is Done is fixed": {
		in: {count: 1, class: "bug", issue: "done", closed: true}
		want: {state: "fixed", file: false}
	}
	"the policy fires again after its issue is Done: open again, not fixed": {
		in: {count: 1, issue: "done", recurred: true}
		want: {state: "open", file: false}
	}
	"a recurrence classified as a bug is filed again": {
		in: {count: 1, class: "bug", issue: "done", recurred: true}
		want: {state: "bug", file: true}
	}
	"a recurrence whose new issue the board check finds is filed, not filed again": {
		in: {count: 1, class: "bug", issue: "done", recurred: true, onBoard: true}
		want: {state: "filed", file: false}
	}
	"an unclassified incident that closed is closed": {
		in: {count: 1, closed: true, incident: "CLOSED"}
		want: {state: "closed"}
	}
	"a CRITICAL incident tells the phone its display name and state, nothing else": {
		in: {count: 1, severity: "CRITICAL", display: "brawl-chess API down", incident: "OPEN", class: "bug"}
		want: {state: "bug", phone: "brawl-chess API down: OPEN"}
	}
	"a CRITICAL incident that closed tells the phone CLOSED": {
		in: {count: 1, severity: "CRITICAL", display: "brawl-chess API down", incident: "CLOSED", closed: true}
		want: {state: "closed", phone: "brawl-chess API down: CLOSED"}
	}
	"an ERROR incident tells the phone nothing": {
		in: {count: 1, severity: "ERROR", display: "slow", class: "bug"}
		want: {state: "bug", phone: null}
	}
}

fingerprintCases: [string]: {
	in: #FingerprintIn
	want: {
		state: string
		file?: bool
	}
}

fingerprintCases: {
	"a fingerprint nobody judged is seen, and is filed now": {
		in: {}
		want: {state: "seen", file: true}
	}
	"noise by a CUE rule with its reason and a case is noise": {
		in: {noise: {kind: "rule", reason: "Electric polls before Postgres listens", caseNamed: true}}
		want: {state: "noise", file: false}
	}
	"noise marked one at a time with its reason is noise": {
		in: {noise: {kind: "oneoff", reason: "a probe's own request"}}
		want: {state: "noise", file: false}
	}
	"a bug with an issue and no case written is filed, once": {
		in: {filed: true}
		want: {state: "filed", file: false}
	}
	"the board check finds its issue: filed, not filed again": {
		in: {onBoard: true}
		want: {state: "filed", file: false}
	}
	"its case written, no fix merged, is testFirst": {
		in: {filed: true, testCase: true}
		want: {state: "testFirst"}
	}
	"a fix merged and no release since is fixMerged, not fixed": {
		in: {filed: true, testCase: true, fixMergedAt: "2026-12-04T10:00:00Z"}
		want: {state: "fixMerged"}
	}
	"a release older than the fix does not carry it: still fixMerged": {
		in: {filed: true, testCase: true, fixMergedAt: "2026-12-04T10:00:00Z", releaseAt: "2026-12-04T09:00:00Z", last: "2026-12-04T08:00:00Z"}
		want: {state: "fixMerged"}
	}
	"a release after the fix, and last before it, is fixed": {
		in: {filed: true, testCase: true, fixMergedAt: "2026-12-04T10:00:00Z", releaseAt: "2026-12-04T12:00:00Z", last: "2026-12-04T11:00:00Z"}
		want: {state: "fixed"}
	}
	"a release after the fix, and never seen since, is fixed": {
		in: {filed: true, testCase: true, fixMergedAt: "2026-12-04T10:00:00Z", releaseAt: "2026-12-04T12:00:00Z"}
		want: {state: "fixed"}
	}
	"seen after the release is not fixed: it is regressed": {
		in: {filed: true, testCase: true, fixMergedAt: "2026-12-04T10:00:00Z", releaseAt: "2026-12-04T12:00:00Z", last: "2026-12-04T13:00:00Z"}
		want: {state: "regressed"}
	}
	"a line after the release from revisions no longer running does not undo the fix": {
		in: {filed: true, testCase: true, fixMergedAt: "2026-12-04T10:00:00Z", releaseAt: "2026-12-04T12:00:00Z", last: "2026-12-04T12:05:00Z", running: false}
		want: {state: "fixed"}
	}
}

_incidentChecks: {
	for n, c in incidentCases {
		(n): {
			let got = (#Incident & {in: c.in})
			state: got.state & c.want.state
			if c.want.file != _|_ {
				file: got.file & c.want.file
			}
			if c.want.phone != _|_ {
				phone: got.phone & c.want.phone
			}

			// An incident closing never closes its bug.
			autoClose: got.autoClose & false
		}
	}
}

_fingerprintChecks: {
	for n, c in fingerprintCases {
		(n): {
			let got = (#Fingerprint & {in: c.in})
			state: got.state & c.want.state
			if c.want.file != _|_ {
				file: got.file & c.want.file
			}
		}
	}
}

// Every state a case ends in is a state of its machine.
_incidentStates: {for n, c in incidentCases {((#Incident & {in: c.in}).state): workflow.alerts.incident.states[(#Incident & {in: c.in}).state].says}}
_fingerprintStates: {for n, c in fingerprintCases {((#Fingerprint & {in: c.in}).state): workflow.alerts.fingerprint.states[(#Fingerprint & {in: c.in}).state].says}}

// What the inputs must refuse, each by the one rule under test. `json.Marshal` fails on a required field that is
// not set and succeeds when it is only optional, so noiseMissingReason stops being a refusal when `reason!`
// becomes `reason?`; the ok* lines show the same input, complete, passes. That a watcher never fixes is a
// `forbid`, not an input: nothing read says who fixed.
alertRefusals: {
	noiseMissingReason: (json.Marshal(#NoiseOneoff & {kind: "oneoff"}) == _|_) & true
	okNoise: (json.Marshal(#NoiseOneoff & {kind: "oneoff", reason: "a probe's own request"}) == _|_) & false
	noiseEmptyReason: ((#NoiseOneoff & {kind: "oneoff", reason: ""}).reason == _|_) & true
	ruleMissingReason: (json.Marshal(#NoiseRule & {kind: "rule", caseNamed: true}) == _|_) & true
	ruleEmptyReason: ((#NoiseRule & {kind: "rule", reason: "", caseNamed: true}).reason == _|_) & true
	ruleNoCase: ((#NoiseRule & {kind: "rule", reason: "a reason", caseNamed: false}).caseNamed == _|_) & true
	ruleMissingCase: (json.Marshal(#NoiseRule & {kind: "rule", reason: "a reason"}) == _|_) & true
	fixMergedBeforeItsCase: ((#FingerprintIn & {filed: true, testCase: false, fixMergedAt: "2026-12-04T10:00:00Z"}).fixMergedAt == _|_) & true
	fixMergedAfterItsCase: (#FingerprintIn & {filed: true, testCase: true, fixMergedAt: "2026-12-04T10:00:00Z"}).fixMergedAt == "2026-12-04T10:00:00Z"
	unreadableNeverNone: ((#Incident & {in: {read: 403, count: 0}, state: "none"}).state == _|_) & true
	badTime: ((#FingerprintIn & {releaseAt: "yesterday"}).releaseAt == _|_) & true
	autoCloseRefused: ((#Incident & {in: {count: 1, class: "bug", issue: "open", closed: true}, autoClose: true}).autoClose == _|_) & true
	criticalNeedsDisplay: ((#IncidentIn & {count: 1, severity: "CRITICAL", display: ""}).display == _|_) & true
	criticalWithDisplay: (#IncidentIn & {count: 1, severity: "CRITICAL", display: "API down"}).display == "API down"
	unknownIncidentState: ((workflow.alerts.incident & {states: filed: next: ["nowhere"]}).states == _|_) & true
	shortQuote: ((#ARule & {says: "x", src: {file: "prod-watch/README.md", quote: "too short"}}).src == _|_) & true
	unknownFile: ((#ARule & {says: "x", src: {file: "docs/nowhere.md", quote: "a quote long enough to be found"}}).src == _|_) & true
}
