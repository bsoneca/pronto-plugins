// What becomes of what production says, as two state machines: an alert's incident (alerts/, devflow/alerts.ts)
// and an error-log fingerprint (prod-watch/). Each state says where it comes from (#ASource), each thing a
// machine must never do quotes the line that forbids it, and `#Incident` and `#Fingerprint` derive a state
// from what was read, held to cases by workflow_alerts_cases.cue.
//
// Three owner questions are not decided here, and the machines say so:
//   - question 6: the prod-watch skill (skills/pronto-prod-watch/SKILL.md) tells the watcher to "open the PR and
//     merge it yourself"; AGENTS.md says a watcher never fixes what it finds. These machines follow AGENTS.md.
//     That a watcher never fixes is a `forbid` (a rule about who acts), not a derived state: a state is derived
//     from what was read, and nothing read says who fixed.
//   - question 7: whether an alert's bug closes when its incident closes. Open. `incidentClosed` is modelled as
//     a fact and `autoClose` is false: nothing closes the bug on its own.
//   - question 3: "one-off noise needs no case; keep?". A fingerprint judged noise one at a time, with its
//     reason and no CUE rule (prod-watch/README.md), is kept as `oneoff`; a CUE rule needs its reason and a case.
// The `next` lists name the usual paths and document them; the derivations (#Incident, #Fingerprint) are what
// hold, and a case checks every state they give is a state here.
package devflow

// A source of these machines: #NSource's, or a line quoted from the prod-watch README or its skill.
#ASource: #NSource | {
	file!:  "prod-watch/README.md" | "skills/pronto-prod-watch/SKILL.md"
	quote!: string & =~"^.{10,240}$"
}

#ARule: {
	says!:  string
	short?: string
	src!:   #ASource
}

#AState: {
	says!: string
	next!: [...string]
	src!: #ASource
}

// An ISO time of one length, so a string compares as a time does; "" is no time.
#Time: =~"^\\d{4}-\\d{2}-\\d{2}T\\d{2}:\\d{2}:\\d{2}Z$"

workflow: alerts: {
	// An incident of Cloud Monitoring, as the alerts inbox or the incidents API says it.
	incident: {
		states: [string]: #AState
		states: {
			unavailable: {
				says: "the read failed (a 401, a 403, a 5xx): nothing is known, which is not that nothing is wrong"
				next: ["none", "open"]
				src: {file: "devflow/README.md", quote: "a 401 or 403 is `alerts: unavailable (...)`, never none"}
			}
			none: {
				says: "the read answered and holds no incident"
				next: ["open"]
				src: {file: "devflow/README.md", quote: "a 401 or 403 is `alerts: unavailable (...)`, never none"}
			}
			open: {
				says: "an incident Cloud Monitoring opened, one line an id and state in the inbox"
				next: ["noise", "bug", "filed", "fixed", "closed"]
				src: {file: "alerts/README.md", quote: "Cloud Monitoring opens an incident when one of an app's policies fires and closes it when it stops."}
			}
			noise: {
				says: "classified as no bug: nothing is filed"
				next: ["closed"]
				src: {file: "devflow/README.md", quote: "`alerts.ignore` lists `app` or `owner` labels whose policies are never filed."}
			}
			bug: {
				says: "classified as a bug (stale, outage or flapping) and not on the board: it is filed, once"
				next: ["filed"]
				src: {file: "devflow/README.md", quote: "each is filed once as a bug"}
			}
			filed: {
				says: "a board issue holds it; its incident closing does not close the issue (owner question 7, open)"
				next: ["fixed", "filed"]
				src: {file: "devflow/README.md", quote: "and a board check comes before every filing."}
			}
			fixed: {
				says: "the bug's issue is Done; the policy firing again after that is a recurrence: open again, filed again (alerts.ts)"
				next: ["open", "bug"]
				src: {file: "devflow/README.md", quote: "each is filed once as a bug"}
			}
			closed: {
				says: "the incident closed before anything was filed for it: only a fact"
				next: []
				src: {file: "alerts/README.md", quote: "Cloud Monitoring opens an incident when one of an app's policies fires and closes it when it stops."}
			}
		}
		states: [string]: next: [...("unavailable" | "none" | "open" | "noise" | "bug" | "filed" | "fixed" | "closed")]

		rules: [...#ARule] & [
			{
				says: "an incident closing does not close its issue (owner question 7, open: nothing closes it on its own)"
				src: {file: "devflow/README.md", quote: "and a board check comes before every filing."}
			},
			{
				says:  "a policy that fires again after its issue is Done is a recurrence: it is filed again, as a new bug, once a complete run has seen it clear"
				short: "a policy firing again after its issue is Done is filed again once a complete run has seen it clear"
				src: {file: "devflow/README.md", quote: "once a complete run has seen it clear, firing again files a new bug"}
			},
		]

		forbid: [...#ARule] & [
			{
				says: "reading a 401 or a 403 as none"
				src: {file: "devflow/README.md", quote: "a 401 or 403 is `alerts: unavailable (...)`, never none"}
			},
			{
				says: "filing without a board check first"
				src: {file: "devflow/README.md", quote: "and a board check comes before every filing."}
			},
			{
				says: "filing an incident's bug twice"
				src: {file: "devflow/README.md", quote: "each is filed once as a bug"}
			},
			{
				says: "telling the phone more than the display name and the state"
				src: {file: "alerts/README.md", quote: "The phone is told only `<display name>: <state>`, for the severities in `push` (CRITICAL by default)."}
			},
			{
				says: "counting a redelivered line twice"
				src: {file: "alerts/README.md", quote: "the readers keep one per `id:state`"}
			},
			{
				says: "the watcher fixing what it finds"
				src: {file: "pronto:docs/history/agent-rules.md", quote: "A watcher never fixes what it finds: it reports it, and the fix goes"}
			},
		]
	}

	// A fingerprint of prod-watch's error-log ledger.
	fingerprint: {
		states: [string]: #AState
		states: {
			seen: {
				says: "prod-watch's report holds it, new, regressed or rising, and nobody has judged it"
				next: ["noise", "filed"]
				src: {file: "prod-watch/README.md", quote: "or **rising** (open, 5 times or more this run and over twice its rate so far)"}
			}
			noise: {
				says: "not a bug: a CUE rule with its reason and a case, or a one-off marked with its reason"
				next: []
				src: {file: "prod-watch/README.md", quote: "A noise rule says, in CUE, a line that is not a bug and why; a case proves it on the line it was"}
			}
			filed: {
				says: "a bug with an issue on the board, once; its reproducing case is not written yet"
				next: ["testFirst"]
				src: {file: "skills/pronto-prod-watch/SKILL.md", quote: "reproduce it as a test case (tests are data: a case in the app's `tests/unit/*.cue`)"}
			}
			testFirst: {
				says: "its case is written and fails; the fix is not merged"
				next: ["fixMerged"]
				src: {file: "skills/pronto-prod-watch/SKILL.md", quote: "reproduce it as a test case (tests are data: a case in the app's `tests/unit/*.cue`)"}
			}
			fixMerged: {
				says: "the fix is merged and no release since has carried it: never fixed before a release"
				next: ["fixed", "regressed"]
				src: {file: "skills/pronto-prod-watch/SKILL.md", quote: "never release; release-cron does"}
			}
			fixed: {
				says: "the serving revision contains the fix commit, and the fingerprint's last is before that release; observable approximation: a release at or after the fix merged (release time >= fix time stands in for \"the release's revision contains the fix\")"
				next: ["regressed"]
				src: {file: "skills/pronto-prod-watch/SKILL.md", quote: "stopped (its `last` is before that time, or the new revision never has it)"}
			}
			regressed: {
				says: "seen again after the release, on the running revisions: still there, the fix goes again through its case (prod-watch's own `regressed` is a fingerprint marked fixed and seen after the mark; here it also names one a release did not fix)"
				next: ["testFirst"]
				src: {file: "prod-watch/README.md", quote: "A fingerprint whose **last** is after that time and whose revisions are the running ones"}
			}
		}
		states: [string]: next: [...("seen" | "noise" | "filed" | "testFirst" | "fixMerged" | "fixed" | "regressed")]

		forbid: [...#ARule] & [
			{
				says: "the watcher fixing what it finds"
				src: {file: "pronto:docs/history/agent-rules.md", quote: "A watcher never fixes what it finds: it reports it, and the fix goes"}
			},
			{
				says: "a noise mark without its reason"
				src: {file: "prod-watch/README.md", quote: "is marked in the ledger with its reason."}
			},
			{
				says: "a noise rule without a case that proves it"
				src: {file: "prod-watch/README.md", quote: "A noise rule says, in CUE, a line that is not a bug and why; a case proves it on the line it was"}
			},
			{
				says: "a fix before the case that reproduces it"
				src: {file: "skills/pronto-prod-watch/SKILL.md", quote: "reproduce it as a test case (tests are data: a case in the app's `tests/unit/*.cue`)"}
			},
			{
				says: "calling it fixed before a release, or while its last is after the release"
				src: {file: "skills/pronto-prod-watch/SKILL.md", quote: "stopped (its `last` is before that time, or the new revision never has it)"}
			},
			{
				says: "releasing from the watch"
				src: {file: "skills/pronto-prod-watch/SKILL.md", quote: "never release; release-cron does"}
			},
		]
	}
}

// What an incident's read and the incident say, and the state that follows. `read` is the HTTP status of the
// read (the inbox is read as 200 while its heartbeat is fresh); `count` the incidents it returned; `class` what
// flow.js alertClass said (stale, outage and flapping are bugs; an ignored policy is noise); `onBoard` that the
// board check found an issue for this policy and class; `issue` the state of the issue filed for it; `recurred`
// that the policy fired again after that issue was Done. A CRITICAL incident has a display name, the phone's text.
#IncidentIn: {
	read:     *200 | (int & >=100 & <600)
	count:    int & >=0
	class:    *"unclassified" | "noise" | "bug"
	onBoard:  *false | bool
	issue:    *"none" | "open" | "done"
	recurred: *false | bool
	closed:   *false | bool
	severity: *"ERROR" | "CRITICAL" | "WARNING"
	display:  *"" | string
	incident: *"OPEN" | "CLOSED"
	if severity == "CRITICAL" {display: !=""}
}

#Incident: {
	in:  #IncidentIn
	_ok: in.read >= 200 && in.read < 300
	state: [
		if !_ok {"unavailable"},
		if in.count == 0 {"none"},
		if in.issue == "done" && !in.recurred {"fixed"},
		if in.issue == "open" || in.onBoard {"filed"},
		if in.class == "bug" {"bug"},
		if in.closed {"closed"},
		if in.class == "noise" {"noise"},
		"open",
	][0]
	// Filed now: a bug the board check did not find. Never when it is already there.
	file: state == "bug"
	// The incident closing is a fact the bug does not follow (owner question 7, open): nothing auto-closes.
	incidentClosed: in.closed
	autoClose:      false
	// The phone is told `<display name>: <state>` of a CRITICAL incident, and nothing else.
	phone: string | null
	if in.severity == "CRITICAL" && state != "unavailable" && state != "none" {phone: "\(in.display): \(in.incident)"}
	if in.severity != "CRITICAL" || state == "unavailable" || state == "none" {phone: null}
}

// What a fingerprint's ledger and report say. `noise` is how it was judged: a CUE rule needs its reason and a
// case, a one-off its reason; `filed` and `onBoard` that an issue holds it (the board check); `testCase` that
// the case reproducing it is written; `fixMergedAt`, `releaseAt` (the release that carried the fix) and `last`
// (the fingerprint's latest line) are times, "" for none; `running` that its last lines are of the running revisions.
#NoiseRule: {kind: "rule", reason!: string & !="", caseNamed!: true}
#NoiseOneoff: {kind: "oneoff", reason!: string & !=""}

// A fix cannot be merged before its case is written: with no `testCase`, no `fixMergedAt` is accepted.
#FingerprintIn: {
	noise?:      #NoiseRule | #NoiseOneoff
	filed:       *false | bool
	onBoard:     *false | bool
	testCase:    *false | bool
	fixMergedAt: *"" | #Time
	releaseAt:   *"" | #Time
	last:        *"" | #Time
	running:     *true | bool
	if !testCase {fixMergedAt: ""}
}

#Fingerprint: {
	in: #FingerprintIn
	state: [
		if in.noise != _|_ {"noise"},
		if !in.filed && !in.onBoard {"seen"},
		if !in.testCase {"filed"},
		if in.fixMergedAt == "" {"testFirst"},
		if in.releaseAt == "" || in.releaseAt < in.fixMergedAt {"fixMerged"},
		if in.last > in.releaseAt && in.running {"regressed"},
		"fixed",
	][0]
	// File it now: seen, judged by nobody, with no issue on the board.
	file: state == "seen"
}
