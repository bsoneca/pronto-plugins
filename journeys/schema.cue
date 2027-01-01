// Journeys: an app's critical user journeys, each an ordered list of the
// gestures a reader makes on its screens, with an SLO. From one spec the
// plugin derives the collector that turns the terminal's telemetry into runs,
// the vmalert rules that burn their error budget, and a Grafana dashboard.
//
// This file is written into the app's own package (journeys_plugin.cue), so
// every name here is prefixed: it sits beside the program's.
@experiment(aliasv2)

package journeys

import (
	"list"
	"math"
	"strconv"
	"strings"
)

// A moment is a gesture the terminal reports on a screen: "<screen>.<gesture>",
// a handler by its module or a form by its id, else its data-gesture, else its action and entity
// (omnishell's docs/telemetry.md).
// The gesture keeps a form id's own case: `id="newTodo"` reports `newTodo`.
#JourneyMoment: =~"^[a-z][a-z0-9_-]*\\.[A-Za-z0-9_-]+$"

// The machine transition a gesture drives: "<machine id>.<event>", as
// pronto's reducer names it (`code.state.mecha.reducers`).
#JourneyTransition: =~"^[a-z][a-z0-9_]{0,30}\\.[a-z][a-z0-9_]*$"

// The collector's image, and the same Vector as a host tool (mise's aqua
// backend) for a host launch and the unit tests, as pronto-perf pins it.
#JourneysVector:        "timberio/vector:0.59.0-alpine"
#JourneysVectorVersion: "0.59.0"

#JourneyDuration: =~"^[0-9]+(\\.[0-9]+)?(ms|s)$"

#Journey: {
	owner!:   =~"^[a-z][a-z0-9-]*$"
	moments!: [#JourneyMoment, ...#JourneyMoment]
	slo!: {
		// Percent of valid runs that reach the last moment. A run the reader
		// abandons is not valid; one the app fails is bad.
		availability!: number & >0 & <100
		// Percent of moments that answer under `under`.
		latency?: {
			percent!: number & >0 & <100
			under!:   #JourneyDuration
		}
	}
	// How long a run waits for its next moment before it is abandoned: the
	// reader left, which is no failure of the app's.
	idle: *"30m" | =~"^[1-9][0-9]*(m|h)$"
	// How long without a single run reads as the journey measuring nothing
	// (JourneyNoData): an hour for a journey readers take all day, longer for
	// one they take rarely. `false` is for a journey too rare to say: one a
	// few readers take only now and then has no quiet spell that is not just its normal, and a journey
	// never run is silent on the first evaluation however long the window, so
	// its NoData would mail the operator at once and stay open. Its SLO still
	// burns on the runs it does get.
	quiet: *"1h" | false | =~"^[1-9][0-9]*(m|h|d)$"
	// The fewest runs the quietest of the week-ago windows must hold
	// (`_journeysDrop`) for JourneyDropWithArrivals to page on today's: below it
	// the baseline is a quiet spell, whose half is noise. 200 in a day keeps
	// every journey but the busiest from ever paging; a journey with many
	// readers at any hour can raise it, a rare one has too few runs to page.
	dropFloor: *200 | int & >0
	// The counter of readers arriving, as a PromQL selector with no range
	// (for example `perf_loads_total`). With it the journey has a traffic ticket
	// (JourneyTrafficDrop: 24 h of arrivals under half of a day 1 and 2 weeks
	// ago) and two pages: when runs fell while arrivals held
	// (JourneyDropWithArrivals) and when readers arrived and no run finished
	// (JourneyArrivedNoRun). Without it the journey has no traffic alert at all:
	// runs alone cannot tell few readers sent here from readers who cannot start.
	// Arrivals are app-wide, so name them on the one journey that stands for the
	// app's traffic, not on every journey (one ticket for one fact). A metric name
	// with optional matchers, nothing else (no range, no arithmetic): add a matcher
	// (`perf_loads_total{namespace="<the app's>"}`: the counter has no `app` label, so
	// check that the selector returns series, as a matcher on a label it lacks matches
	// nothing and silences all three alerts) when several apps share a metrics scope,
	// or one app's arrivals are summed with another's and a drop can hide. A
	// browser-reported counter is blind in an outage (its pages report nothing):
	// uptime, the synthetic runs and the burns are what cover that. The three
	// arrivals alerts read it with `increase()`, which
	// misses a load that arrives after a gap: the series reappears with its running
	// value and has no earlier sample in the window, so the load reads 0. The
	// difference is small and all in quiet hours. So they read arrivals low in a
	// quiet hour: JourneyArrivedNoRun may stay silent on a few real arrivals (its
	// floor is read low), JourneyDropWithArrivals may read arrivals as fallen, and a
	// day's sum is a few loads short. The limits were checked against the policy's
	// own expression, the counter's `sum(increase(...[window]))`, not the
	// per-series count.
	arrivals: *"" | =~_journeysArrivals
	// The fewest the burn alerts' long window must hold of what their ratio
	// reads — good and bad runs, or timed moments — before they judge it: below
	// it one failed or slow run is the whole ratio (a journey of a few runs a
	// day paged the fast and medium burns several times in a day on a single slow
	// or refused run, PRONTO-2961). 1 is every
	// journey as before (an availability burn also needs a run in its denominator, `> 0`: it
	// reads `increase()`, which can be a fraction); a journey with few
	// runs sets the count its budget can be read from.
	burnFloor: *1 | int & >0
	// The fewest bad runs the availability burns' long window must hold before they
	// judge it: below it one or two failures are the whole ratio. 1 is every
	// journey as before. A journey with many runs whose failures are rare and its
	// own sets the count a real fault would pass.
	burnBad: *1 | int & >0
	// How long the Medium availability burn stays open after its condition last held ("3h",
	// whole hours, 1h to 18h), or "" for no hold (the default: every expression is unchanged).
	// For a journey whose failures are intermittent and few: the 6 h ratio hovers at its limit
	// while the 30 min window clears between failures, so one intermittent fault opened many
	// alerts (taking Cloud Monitoring's own close, 270 s after the condition was last met; more
	// if an alert closed at once). The hold wraps
	// only the Medium availability burn, not the latency one, as
	// `max_over_time((<condition>)[<hold>:1m])`: the first opening is not delayed, and the alert
	// closes `hold` after the last bad minute (plus that close), so one fault is one alert. The
	// cost: a fault that has really ended pages for up to `hold` longer. And the policy's 2 m
	// duration no longer filters a single true minute: that minute is held for `hold` and opens
	// the alert (the held alert opens at the same minute as the unheld one when its first
	// episode already lasts two minutes, so the hold adds no opening of its own then). Fast and Slow are untouched. Its look-back is the burn's 6 h plus the hold, at
	// most 24 h, so the 25 h of a 60 s evaluation holds with the 2 m retest to spare; its subquery
	// is unconfirmed in Google's documentation
	// (https://docs.cloud.google.com/monitoring/promql/promql-in-alerting), so the first apply
	// checks it.
	burnHold: *"" | =~"^([1-9]|1[0-8])h$"
	// What a server's "no" is. "fault" (the default, as before): a refused move is
	// a bad run. "player": it is the player's own (an illegal move, an expired turn),
	// counted as a `refused` run outside the SLI, and JourneyRefused pages when
	// most attempts are refused. A move that fails (the network, a 5xx) is bad
	// either way. With "fault", the late refusals a form reports after it said ok
	// now count too (PRONTO-3231).
	refusals: *"fault" | "player"
	// Whether a moment that arrives with no open run of this journey is counted
	// as an `unstarted` run. `false` is for a journey whose later moment is one
	// readers make all day outside it (a game's move, which a lobby or a room
	// link only sometimes leads to): each such moment is not a run of this
	// journey at all, so its row counts the runs readers began, not every move.
	unstarted: *true | false
	// The machine transitions each of this journey's moments drives: the
	// moment as key, the transitions it takes as values (each a
	// `<machine id>.<event>`, one of `machines`' events). A transition a
	// reader's gesture cannot send (a "mecha" tier event) is refused, as is
	// one whose machine the app has no. Where a journey names these, the
	// refused alerts say why each transition refuses. Optional and empty by
	// default: a journey that names none is unchanged.
	drives: [#JourneyMoment]: [#JourneyTransition, ...#JourneyTransition]
}

// A machine a journey's moments drive, as projected from pronto's reducer by
// `#JourneysReducer`: each event's tier ("omnishell" a reader's gesture can
// send, "mecha" only the machine's own runtime), each event's transitions
// (the states it may be sent from, the states it takes the machine to, and
// every reason a guard or a `requires` gives for refusing it), and the
// machine's final states.
#JourneyMachine: {
	events: [string]: "omnishell" | "mecha"
	on:     [string]: {
		from:    [...string]
		to:      [...string]
		reasons: [...string]
	}
	final: [...string]
}

// The projection of pronto's reducer (`code.state.mecha.reducers`, a
// `#MechaReducerMachine` as pronto's `#Reducer` writes it) into a
// `#JourneyMachine`: each event's tier, the final states, and for each event
// the states that take it, the states it lands in, and the reasons its guards
// and `requires` give for a refusal — each contract's `reason` and each
// `requires`' `reason`, in order of first appearance.
#JourneysReducer: {
	in: _
	out: #JourneyMachine & {
		let I = in
		// The states in declaration order; every projection keeps that order,
		// so `from`, `to` and `reasons` read in first appearance.
		let names = [for sn, _ in I.states {sn}]
		// The events any state's `on` takes: an event declared but taken by
		// no state is no transition.
		let taken = {for sn in names for ev, _ in I.states[sn].on {(ev): true}}
		events: {for ev, v in I.events {(ev): v.tier}}
		final: [for sn in names if I.states[sn].final {sn}]
		on: {for ev, _ in taken {
			(ev): {
				let arrows = [for sn in names if I.states[sn].on[ev] != _|_ {sn}]
				let targets = [for sn in arrows if I.states[sn].on[ev].target != _|_ {I.states[sn].on[ev].target}]
				// Per arrow, the reason of each guard it names (the rules' guards
				// are tried first), then of each `requires`, as the step refuses.
				let reasons = list.Concat([for sn in arrows {
					list.Concat([
						for g in [if I.states[sn].on[ev].guard != _|_ {I.states[sn].on[ev].guard}, []][0]
						if I.contracts[g] != _|_
						if I.contracts[g].reason != _|_ {
							[I.contracts[g].reason]
						},
						for r in [if I.states[sn].on[ev].requires != _|_ {I.states[sn].on[ev].requires}, []][0] {
							[r.reason]
						},
					])
				}])
				from: arrows
				to: [for i, t in targets if !list.Contains(list.Slice(targets, 0, i), t) {t}]
				"reasons": [for i, r in reasons if !list.Contains(list.Slice(reasons, 0, i), r) {r}]
			}
		}}
	}
}

// The burn-rate pairs of the SRE workbook, as fractions of the budget spent
// in the long window; the factor is derived from the SLO's own window, so a
// 28-day window pages at 13.44× rather than the 30-day 14.4×.
_journeysBurns: [
	{name: "Fast", long: "1h", short: "5m", hours: 1, spend: 0.02, severity: "page"},
	{name: "Medium", long: "6h", short: "30m", hours: 6, spend: 0.05, severity: "page"},
	{name: "Slow", long: "3d", short: "6h", hours: 72, spend: 0.10, severity: "ticket"},
]
// Every window a burn pair reads, each once.
_journeysWindows: {
	let all = [for b in _journeysBurns for w in [b.short, b.long] {w}]
	[for i, w in all if !list.Contains(list.Slice(all, 0, i), w) {w}]
}

// JourneyDropWithArrivals's numbers (and the ticket's weeks), once. Runs are bursty (a busy journey swings from
// none to hundreds in 3 hours, and has whole hours with none), so
// the rate is read over `window`, a whole day, and held against the same
// window `weeks` ago, never a shorter one. A 3 h window let one burst arm the
// rule: 177 of a week's 216 runs came in one hour, so that week alone held the
// baseline over its floor, and any quiet 3 h after it fell under half of it
// (PRONTO-3469). A day holds the same hours on both sides, so a night neither
// opens nor closes it, and a burst is one hour of a day's baseline, not all
// of it. The alert judges only when EVERY one of the `weeks` has data (a count of the tagged weeks equals their
// number): a journey with one week of history would be held to that week alone,
// which may be the busy one. The baseline is the MINIMUM of
// those weeks, the conservative pick: a median of three still paged
// on ordinary bursts, and a real drop below half
// of even the quietest recent week is a drop whichever week is taken.
// Two weeks, not three: the look-back is 14 days and 24 hours (360 h), inside
// Cloud Monitoring's 1 hour evaluation tier (`_journeysTiers`); a third week
// would be 528 h, the 2 hour tier. That is acceptable: traffic-drop is no
// fast outage signal (uptime, the heartbeat, the availability burns and
// JourneyArrivedNoRun are), so noticing a drop within the hour is enough. The
// cost of the day is that a stop of runs pages about half a day in, when the
// day's sum has fallen under half of its baseline.
// `ratio` is the fraction of the baseline below which it pages: 0.5 pages an
// 80% drop with room to spare.
_journeysDrop: {
	window: "24h"
	ratio:  0.5
	weeks:  [1, 2]
	// JourneyDropWithArrivals: arrivals held when the arrivals in `window` are at
	// least `held.ratio` of the least of the same window `weeks` ago, which
	// itself held `held.floor`. A drop of runs with the arrivals fallen alongside is
	// the app's traffic, not a fault, and does not page (PRONTO-3213).
	held: {ratio: 0.5, floor: 10}
	// JourneyTrafficDrop, the ticket: the last `daily.window` of arrivals against the
	// least of the same window `weeks` ago, under `daily.ratio` of it, once that least
	// held `daily.floor` arrivals. A whole day holds the same hours on both sides, so
	// a night cannot open or close it. A lasting drop closes it after about a week:
	// the low days become the one-week baseline, so a ticket open for a week has done
	// its job. It reads arrivals, not runs: the same 24 h test on runs opened often,
	// because a day's runs are a few heavy players and swing widely from day to day.
	daily: {window: "24h", ratio: 0.5, floor: 100}
	// JourneyArrivedNoRun: `floor` arrivals and no run in `window`, held for
	// `hold`. A release's rollout can leave arrivals with no run
	// for a while, so a hold of 2 h pages on a lasting stop and a rollout pages
	// nothing. In an outage arrivals and runs both read 0, so it does not hold:
	// uptime and the synthetic runs page within minutes.
	arrived: {window: "12h", floor: 30, hold: "2h"}
}

// JourneyRefused's numbers, for a journey whose `refusals` are the player's own: a refused run is
// no fault, so no burn reads it, but nearly every attempt refused is a server saying no to
// everyone (a rule shipped wrong, an expired token everywhere). Over `window` the share of
// attempts (good, bad and refused runs) that were refused, once there were `floor` attempts;
// the page is a short window and a high share, the ticket a day and half. The floors are the
// design's (20 in an hour, 10 in a day), not backtested: a busy journey has many attempts a day,
// but a rare one has few, so a higher floor would leave the ticket useless for it; the page's
// 20 in an hour is out of a rare journey's reach on most days. No refused run was ever
// recorded before this alert (the collector counted them bad or dropped them), so neither is
// calibrated against past refusals. The limits are a judgement.
// `late_refused` exists only for a journey with a single moment, so for one with several, online-match among them,
// both alerts see on-time refusals alone: a late refusal of its last move is not counted, whatever the floor.
_journeysRefused: {
	page:   {window: "1h", ratio: 0.8, floor: 20}
	ticket: {window: "24h", ratio: 0.5, floor: 10}
}

// What `arrivals` may be: a metric name with optional matchers, no range and no arithmetic.
// The matchers are `label op "value"` pairs, each value quoted, so a brace or a bracket in a value is no escape.
_journeysArrivals: "^[a-zA-Z_:][a-zA-Z0-9_:]*(\\{ *([a-zA-Z_][a-zA-Z0-9_]*(=~|!~|!=|=)\"([^\"\\\\]|\\\\.)*\" *(, *[a-zA-Z_][a-zA-Z0-9_]*(=~|!~|!=|=)\"([^\"\\\\]|\\\\.)*\" *)*,? *)?\\})?$"

// How often Cloud Monitoring evaluates a PromQL alerting policy, by how far
// back its query looks (`hours`): up to 25 h every 30 s (60 s kept here), up to
// 8 d every 5 min, up to 16 d every hour, up to 32 d every 2 hours. A longer
// look-back has no tier and is refused.
_journeysTiers: [
	{upto: 25, seconds: "60s"},
	{upto: 192, seconds: "300s"},
	{upto: 384, seconds: "3600s"},
	{upto: 768, seconds: "7200s"},
]

// "3s" → "3", "250ms" → "0.25": the `le` a latency SLI reads.
_journeysLe: {
	in: #JourneyDuration
	let seconds = [
		if strings.HasSuffix(in, "ms") {strconv.ParseFloat(strings.TrimSuffix(in, "ms"), 64) / 1000},
		if !strings.HasSuffix(in, "ms") {strconv.ParseFloat(strings.TrimSuffix(in, "s"), 64)},
	][0]
	out: strconv.FormatFloat(seconds, 103, -1, 64)
}

_journeysTitle: {availability: "Availability", latency: "Latency"}

// A `quiet` in hours: "30m" → 0.5, "1d" → 24.
_journeysHours: {
	in: string
	let n = strconv.Atoi(strings.TrimRight(in, "mhd"))
	out: [
		if strings.HasSuffix(in, "m") {n / 60},
		if strings.HasSuffix(in, "h") {n},
		if strings.HasSuffix(in, "d") {n * 24},
	][0]
}

#Journeys: {
	let J_days = _days
	let J_idleMs = _idleMs
	let J_known = _known
	let J_machines = machines
	let J_app = app
	let J_arrivedFloor = arrivedFloor
	let J_buckets = buckets
	let J_errors = errors
	let J_limit = limit
	let J_spec = spec
	let J_title = title
	let J_window = window

	// The app, as its alerts and dashboard are named where several apps'
	// share one Grafana and one Cloud Monitoring: the program's package,
	// which the host fills in (journeys_hatch.cue), and a title for people.
	app!:  =~"^[a-z][a-z0-9_-]*$"
	title: *app | string & !=""
	// Each screen's gestures, derived from its markup by the plugin's generate
	// step (journeys_gestures.cue): what a moment must name.
	gestures: [string]: [...string]
	// Gestures a hatch reports itself (a "journeys:gesture" event, telemetry.js),
	// by screen: work the terminal never sees as a submit, such as a form a
	// hatch holds while it calls a service, or a token it hands over by fetch.
	reported: [string]: [...=~"^[A-Za-z0-9_-]+$"]
	// What a moment may name: the markup's gestures and the reported ones.
	_known: {
		for s, _ in {for s, _ in gestures {(s): _}, for s, _ in reported {(s): _}} {
			(s): list.Concat([[if gestures[s] != _|_ for g in gestures[s] {g}], [if reported[s] != _|_ for g in reported[s] {g}]])
		}
	}
	spec: [string & =~"^[a-z][a-z0-9-]*$"]~(Name,_): #Journey
	// The app's machines, projected from its reducers by `#JourneysReducer`
	// (journeys_hatch.cue fills this in from `code.state.mecha.reducers`): a
	// journey's `drives` name one of these.
	machines: [string]: #JourneyMachine
	// One budget window for the app's journeys, so the dashboard reads one
	// series per journey.
	window: *"28d" | =~"^[1-9][0-9]*d$"
	// JourneyArrivedNoRun's floor: the loads in its window that no run follows, before
	// it pages. One number for the app, the default for any that sets none: an app with
	// more page loads than plays needs a higher floor.
	arrivedFloor: *_journeysDrop.arrived.floor | int & >0
	// How many events one session may post per window before the collector
	// drops the rest. The door caps each batch's size; this caps their rate,
	// which the door's stock Caddy cannot. A keydown gesture is an event per
	// key, so the default leaves room for typing.
	limit: {
		events:  *600 | int & >0
		seconds: *60 | int & >0
	}
	// The browser errors the collector writes as log lines for prod-watch: one session's
	// share per window, and one error's (its name and top frame) across all sessions,
	// past which the rest are dropped and counted.
	errors: {
		perSession: *5 | int & >0
		perError:   *20 | int & >0
		seconds:    *60 | int & >0
	}
	_days: strconv.Atoi(strings.TrimSuffix(J_window, "d"))
	// The ratio windows: every burn window, and the budget window once even
	// where it is one of them.
	_ratioWindows: list.Concat([_journeysWindows, [if !list.Contains(_journeysWindows, J_window) {J_window}]])

	_violations: list.Concat([
		[for n, j in J_spec for m in j.moments
		let p = strings.Split(m, ".")
		if J_known[p[0]] == _|_ {
			"journey \(n) moment \(m) names no screen \(p[0])"
		}],
		[for n, j in J_spec for m in j.moments
		let p = strings.Split(m, ".")
		if J_known[p[0]] != _|_
		if !list.Contains(J_known[p[0]], p[1]) {
			"journey \(n) moment \(m) names no gesture \(p[1]) on screen \(p[0]); it has \(strings.Join(J_known[p[0]], ", "))"
		}],
		[for n, j in J_spec if len({for m in j.moments {(m): true}}) != len(j.moments) {
			"journey \(n) repeats a moment"
		}],
		[for n, j in J_spec for d, _ in j.drives if !list.Contains(j.moments, d) {
			"journey \(n) drives a moment \(d) that is not one of its moments; it has \(strings.Join(j.moments, ", "))"
		}],
		[for n, j in J_spec for t in list.Concat([for d, ts in j.drives {ts}])
		let p = strings.Split(t, ".")
		if J_machines[p[0]] == _|_ {
			"journey \(n) drives \(t), which names no machine; the app has \(strings.Join(list.SortStrings([for m, _ in J_machines {m}]), ", "))"
		}],
		[for n, j in J_spec for t in list.Concat([for d, ts in j.drives {ts}])
		let p = strings.Split(t, ".")
		if J_machines[p[0]] != _|_
		if J_machines[p[0]].on[p[1]] == _|_ {
			"journey \(n) drives \(t), which is no transition of machine \(p[0]); it takes \(strings.Join(list.SortStrings([for e, _ in J_machines[p[0]].on {e}]), ", "))"
		}],
		[for n, j in J_spec for t in list.Concat([for d, ts in j.drives {ts}])
		let p = strings.Split(t, ".")
		if J_machines[p[0]] != _|_
		if J_machines[p[0]].on[p[1]] != _|_
		if J_machines[p[0]].events[p[1]] == "mecha" {
			"journey \(n) drives \(t), whose event is a mecha tier one: no reader's gesture sends it"
		}],
	])
	_refusal: [if len(_violations) == 0 {true}, error(_violations[0])][0]

	// Each driven transition of a journey that its machine gives reasons for
	// refusing, "<machine>.<event> refuses: r1, r2", each once, in the order
	// the journey names them, so the refused alerts can say why the server
	// said no. A transition with no reason has no entry; a journey with none
	// has none, and its alerts read as before.
	_journeysReasons: {
		for n, j in J_spec {
			let all = list.Concat([for m in j.moments if j.drives[m] != _|_ {j.drives[m]}])
			let ts = [for i, t in all if !list.Contains(list.Slice(all, 0, i), t) {t}]
			let lines = [for t in ts
			let p = strings.Split(t, ".")
			if J_machines[p[0]] != _|_
			if J_machines[p[0]].on[p[1]] != _|_
			if len(J_machines[p[0]].on[p[1]].reasons) > 0 {
				"\(t) refuses: \(strings.Join(J_machines[p[0]].on[p[1]].reasons, ", "))"
			}]
			if len(lines) > 0 {(n): lines}
		}
	}

	// The SLIs, one per journey and kind. `errors` is a PromQL ratio of bad to
	// valid over the range `w`, which each record unifies in; a journey that has
	// never failed has no bad series, and reads 0 rather than no data.
	_slis: [for n, j in J_spec for s in [
		{
			kind: "availability"
			// What counts against it: a bad run, a failure the form reported after it said ok
			// (`late_failed`, its run already good) and, where a refusal is a fault, a late
			// refusal. Those two are in no denominator: their run was counted good.
			let badMatch = [if j.refusals == "fault" {"bad|late_failed|late_refused"}, "bad|late_failed"][0]
			bad:    "sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"\(badMatch)\"}[$W]))"
			count:  "sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"good|bad\"}[$W]))"
			budget: (100 - j.slo.availability) / 100
			// `self` here is this one-line struct, not the definition's: it resolves on cue 0.16.1 and 0.18.0 (the definition's own fields are read through the top-level lets above).
			errors: {let W = self, w: string, expr: "(sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"\(badMatch)\"}[\(W.w)])) or vector(0)) / sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"good|bad\"}[\(W.w)]))"}
		},
		if j.slo.latency != _|_ {
			kind:  "latency"
			// What the ratio reads, the timed moments: a run's count differs
			// from it both ways (a refused run records no timing, a run of
			// several moments records each), so the floor reads the ratio's
			// own denominator (PRONTO-2974).
			count: "sum(increase(journey_moment_seconds_count{journey=\"\(n)\"}[$W]))"
			le:   (_journeysLe & {in: j.slo.latency.under}).out
			// Prometheus 3 ingests a whole-second boundary as "3.0", an older
			// exporter as "3": the matcher takes either.
			let leMatch = strings.Replace(le, ".", "[.]", -1) + "([.]0)?"
			budget: (100 - j.slo.latency.percent) / 100
			// `self` here is this one-line struct, not the definition's: it resolves on cue 0.16.1 and 0.18.0 (the definition's own fields are read through the top-level lets above).
			errors: {let W = self, w: string, expr: "1 - sum(increase(journey_moment_seconds_bucket{journey=\"\(n)\",le=~\"\(leMatch)\"}[\(W.w)])) / sum(increase(journey_moment_seconds_count{journey=\"\(n)\"}[\(W.w)]))"}
		},
	] {
		journey: n
		owner:   j.owner
		floor:   j.burnFloor
		minBad:  j.burnBad
		hold:    j.burnHold
		s
	}]

	// Every latency SLI's `le`, ascending by value as histogram boundaries
	// must be: the collector buckets at each, so the matcher has a bucket to
	// read.
	buckets: list.Sort([for le, _ in {for s in _slis if s.kind == "latency" {(s.le): true}} {le}],
		{x: string, y: string, less: strconv.ParseFloat(x, 64) < strconv.ParseFloat(y, 64)})

	// Each SLI's error ratio over a window, as plain PromQL on the collector's
	// own series: no recording rule stands between them, so the same
	// expression reads a local VictoriaMetrics and Google Cloud Managed Service
	// for Prometheus, where nothing evaluates recording rules.
	_ratio: {for s in _slis for w in _ratioWindows {"\(s.journey)/\(s.kind)/\(w)": (s.errors & {"w": w}).expr}}

	// The alerts, once: vmalert's rule file reads them locally, and
	// journeys.alerts.json carries them to Cloud Monitoring's PromQL alerting
	// policies in production (pronto-plugins' infra, `alerts`).
	alerts: list.Concat([
		[for s in _slis for b in _journeysBurns
		let factor = strconv.FormatFloat(math.Round(b.spend*_days*24/b.hours*1000)/1000, 103, -1, 64)
		let limit = "\(factor) * \(s.budget)"
		let seen = "\(strings.Replace(s.count, "$W", b.long, -1)) >= \(s.floor)"
		let heldBad = [if s.kind == "availability" && s.minBad > 1 {" and \(strings.Replace(s.bad, "$W", b.long, -1)) >= \(s.minBad)"}, ""][0]
		// An availability ratio needs a run in its denominator: a late failure whose ok was lost is
		// bad over nothing, +Inf, which would fire.
		let minRuns = [if s.floor > 1 {" and \(seen)"}, if s.kind == "availability" {" and \(strings.Replace(s.count, "$W", b.long, -1)) > 0"}, ""][0]
		let judged = minRuns + heldBad
		let held = s.hold != "" && b.name == "Medium" && s.kind == "availability"
		let condition = "(\(_ratio["\(s.journey)/\(s.kind)/\(b.long)"])) > \(limit) and (\(_ratio["\(s.journey)/\(s.kind)/\(b.short)"])) > \(limit)\(judged)" {
			alert:    "Journey\(_journeysTitle[s.kind])Burn\(b.name)"
			hours:    [if held {b.hours + (_journeysHours & {in: s.hold}).out}, b.hours][0]
			journey:  s.journey
			owner:    s.owner
			severity: b.severity
			for:      "2m"
			expr:     [if held {"max_over_time((\(condition))[\(s.hold):1m])"}, condition][0]
			summary:  "\(s.journey) is spending its \(s.kind) budget at \(factor)× (\(strconv.FormatFloat(b.spend*100, 103, -1, 64))% of \(J_window) in \(b.long))"
		}],
		// A journey no run reaches reads as no data, never as healthy: a
		// collector down, a release without telemetry, an app with nowhere to
		// post all say so here rather than in a green dashboard. The exporter
		// keeps a quiet counter for the whole window, so absence alone would
		// miss a collector that is up and hears nothing: no increase is no run.
		// A journey readers take rarely says how long a quiet spell may be
		// (`quiet`), so its silence is no false alarm, and one too rare to say
		// has none (`quiet: false`).
		[for n, j in J_spec if j.quiet != false {
			alert:    "JourneyNoData"
			hours:    (_journeysHours & {in: j.quiet}).out
			journey:  n
			owner:    j.owner
			severity: "ticket"
			for:      "15m"
			expr:     "(sum(increase(journey_runs_total{journey=\"\(n)\"}[\(j.quiet)])) or vector(0)) == 0"
			summary:  "\(n) has reported no run for \(j.quiet): its SLO is measuring nothing"
		}],
		// A slow loss of readers burns no budget and moves no run ratio: NoData waits
		// out `quiet`. So the journey's arrivals over the last
		// `_journeysDrop.daily.window` are held against the least of the same window
		// 1 and 2 weeks ago, and falling below `ratio` of it is a ticket,
		// once that least held `floor` arrivals and every one of the weeks has data
		// (each is tagged `week` so `or` keeps all; a week with no series is no week
		// of zero, and one with a week missing is not judged at all). A ticket,
		// because arrivals alone say fewer readers arrived, not that anything
		// broke: the pages are JourneyDropWithArrivals and JourneyArrivedNoRun. A
		// whole day compares the same hours on both sides, so the night neither
		// opens it nor closes it (the 3 h run count with a floor opened an incident and
		// closed it overnight while no run had come back, PRONTO-3213). A lasting drop closes it after about a week: the low
		// days become the baseline. Short or partial load failures (a page that
		// hangs for a while) cannot halve a day's sum: the uptime checks and the
		// synthetic runs are what catch them. A journey with no `arrivals` has no
		// traffic ticket: runs alone are too bursty to hold to a day (see `_journeysDrop`).
		[for n, j in J_spec if j.arrivals != "" {
			let w = _journeysDrop.daily.window
			let a = j.arrivals
			let now = "(sum(increase(\(a)[\(w)])) or vector(0))"
			let weeks = strings.Join([for k in _journeysDrop.weeks {"label_replace(sum(increase(\(a)[\(w)] offset \(k*7)d)), \"week\", \"\(k)\", \"\", \"\")"}], " or ")
			let before = "min(\(weeks))"
			let have = "count(\(weeks)) == \(len(_journeysDrop.weeks))"
			let ratio = strconv.FormatFloat(_journeysDrop.daily.ratio, 103, -1, 64)
			alert:    "JourneyTrafficDrop"
			hours:    list.Max(_journeysDrop.weeks)*7*24 + (_journeysHours & {in: w}).out
			journey:  n
			owner:    j.owner
			severity: "ticket"
			for:      "2m"
			expr:     "\(now) < \(ratio) * \(before) and \(before) >= \(_journeysDrop.daily.floor) and \(have)"
			summary:  "\(n): arrivals in the last \(w) are under \(strconv.FormatFloat(_journeysDrop.daily.ratio*100, 103, -1, 64))% of the least of the same \(w) \(strings.Join([for k in _journeysDrop.weeks {"\(k)"}], " and ")) weeks ago: fewer arrivals reported: check the ads, then the page and the perf collector"
		}],
		// Runs fell while readers kept arriving: the page. The runs half is held to
		// `dropFloor` (a baseline under it is a quiet spell),
		// and arrivals held is the same window's arrivals at least `held.ratio`
		// of the least of the same window `weeks` ago, which held `held.floor`
		// and has every week's data. When arrivals held it pages; when arrivals fell
		// with the runs it does not. The runs baseline keeps its floor of 200, now a
		// day's runs: a whole day has the same hours on both sides, so a night no
		// longer slides it under the floor.
		[for n, j in J_spec if j.arrivals != "" {
			let w = _journeysDrop.window
			let runs = "journey_runs_total{journey=\"\(n)\",outcome=~\"good|bad\"}"
			let now = "(sum(increase(\(runs)[\(w)])) or vector(0))"
			let weeks = strings.Join([for k in _journeysDrop.weeks {"label_replace(sum(increase(\(runs)[\(w)] offset \(k*7)d)), \"week\", \"\(k)\", \"\", \"\")"}], " or ")
			let before = "min(\(weeks))"
			let have = "count(\(weeks)) == \(len(_journeysDrop.weeks))"
			let ratio = strconv.FormatFloat(_journeysDrop.ratio, 103, -1, 64)
			let a = j.arrivals
			let arrNow = "(sum(increase(\(a)[\(w)])) or vector(0))"
			let arrWeeks = strings.Join([for k in _journeysDrop.weeks {"label_replace(sum(increase(\(a)[\(w)] offset \(k*7)d)), \"week\", \"\(k)\", \"\", \"\")"}], " or ")
			let arrBefore = "min(\(arrWeeks))"
			let arrHave = "count(\(arrWeeks)) == \(len(_journeysDrop.weeks))"
			let held = strconv.FormatFloat(_journeysDrop.held.ratio, 103, -1, 64)
			alert:    "JourneyDropWithArrivals"
			hours:    list.Max(_journeysDrop.weeks)*7*24 + (_journeysHours & {in: w}).out
			journey:  n
			owner:    j.owner
			severity: "page"
			for:      "2m"
			expr:     "\(now) < \(ratio) * \(before) and \(before) >= \(j.dropFloor) and \(have) and \(arrNow) >= \(held) * \(arrBefore) and \(arrBefore) >= \(_journeysDrop.held.floor) and \(arrHave)"
			summary:  "\(n) has run under \(strconv.FormatFloat(_journeysDrop.ratio*100, 103, -1, 64))% as often in the last \(w) as the least of the same \(w) \(strings.Join([for k in _journeysDrop.weeks {"\(k)"}], " and ")) weeks ago while readers kept arriving: they arrive and cannot play"
		}],
		// Readers arrived and no run finished: the page. `arrivedFloor`
		// arrivals and no run in `arrived.window`, held `arrived.hold`. No
		// baseline, but an arrivals floor: it closes when a run finishes, or when 12 h
		// of arrivals fall under `arrivedFloor`, even if play is still broken. It pages about 14 h
		// after play breaks: 12 h is the time for the last finished run to leave the
		// window, plus the 2 h hold. `increase()` reads a fraction on an idle counter (0.1), so
		// "no run" is under half a run.
		[for n, j in J_spec if j.arrivals != "" {
			let w = _journeysDrop.arrived.window
			let runs = "journey_runs_total{journey=\"\(n)\",outcome=~\"good|bad\"}"
			let a = j.arrivals
			alert:    "JourneyArrivedNoRun"
			hours:    (_journeysHours & {in: w}).out
			journey:  n
			owner:    j.owner
			severity: "page"
			for:      _journeysDrop.arrived.hold
			expr:     "(sum(increase(\(a)[\(w)])) or vector(0)) >= \(J_arrivedFloor) and (sum(increase(\(runs)[\(w)])) or vector(0)) < 0.5"
			summary:  "\(n): \(J_arrivedFloor) or more readers arrived in the last \(w) and no run finished: readers arrive and cannot play"
		}],
		// A journey whose refusals are the player's own is not burned by them; most of its
		// attempts refused is the server saying no to everyone (see `_journeysRefused`).
		// Where the journey drives a machine transition (`drives`), the summary
		// says which refusals the machine gives (`_journeysReasons`); a
		// journey that names none reads as before, byte for byte.
		[for n, j in J_spec if j.refusals == "player"
		for t in [{alert: "JourneyRefused", severity: "page", l: _journeysRefused.page}, {alert: "JourneyRefusedDay", severity: "ticket", l: _journeysRefused.ticket}] {
			let w = t.l.window
			let all = "sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"good|bad|refused\"}[\(w)]))"
			// `late_refused` too: a move refused after the optimistic ok is a refused attempt whose run is
			// already in `good`, so it is in the denominator already.
			let refused = "(sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"refused|late_refused\"}[\(w)])) or vector(0))"
			let why = [if _journeysReasons[n] != _|_ {". \(strings.Join(_journeysReasons[n], "; "))"}, ""][0]
			alert:    t.alert
			hours:    (_journeysHours & {in: w}).out
			journey:  n
			owner:    j.owner
			severity: t.severity
			for:      "2m"
			expr:     "\(refused) / \(all) > \(strconv.FormatFloat(t.l.ratio, 103, -1, 64)) and \(all) >= \(t.l.floor)"
			summary:  "\(n): over \(strconv.FormatFloat(t.l.ratio*100, 103, -1, 64))% of the last \(w)'s attempts were refused: the server is saying no to the players\(why)"
		}],
	])

	// vmalert's rule file, one group per journey.
	rules: groups: [for n, j in J_spec {
		name:     "journey-\(n)"
		interval: "30s"
		rules: [for a in alerts if a.journey == n {
			alert:  a.alert
			expr:   a.expr
			for:    a.for
			labels: {journey: n, owner: a.owner, severity: a.severity}
			annotations: summary: a.summary
		}]
	}]

	// The same alerts as Cloud Monitoring takes them: one PromQL alerting
	// policy each, named for its journey and alert, its `for` in seconds. Cloud
	// Monitoring holds no `for` on a query that looks back past 25 hours (the
	// slow burn's 3 days, a rare journey's quiet), so those fire on the first
	// evaluation that holds, their long window being slow to move anyway, and
	// evaluates them as often as the look back's tier allows (`_journeysTiers`).
	_seconds: {"2m": "120s", "15m": "900s", "2h": "7200s"}
	alertPolicies: [for a in alerts {
		name:          "\(J_app)-\(a.journey)-\(strings.ToLower(strings.TrimPrefix(a.alert, "Journey")))"
		displayName:   "\(J_title): \(a.journey) \(a.alert)"
		expr:          a.expr
		duration:      [if a.hours > 25 {"0s"}, _seconds[a.for]][0]
		interval:      [for t in _journeysTiers if a.hours <= t.upto {t.seconds}][0]
		severity:      a.severity
		documentation: "\(a.summary) (owner: \(a.owner))"
		labels:        {journey: a.journey, owner: a.owner, severity: a.severity, app: J_app}
	}]

	// The collector: Vector, reading the terminal's telemetry batches and
	// assembling each session's runs of each journey. A moment opens or extends
	// a run; a refused or failed moment closes it bad; the last moment ok
	// closes it good; a run idle past its journey's `idle` is abandoned. A
	// refusal that opens a run belongs to one already closed, so it is counted
	// on its moment and not as a run of its own. `invalid` — the reader's own input refused by a form — neither moves nor
	// closes a run.
	_mark: [for n, j in J_spec for i, m in j.moments {
		journey: n
		moment:  m
		step:    i
		last:    i == len(j.moments)-1
	}]
	_idleMs: {
		for n, j in J_spec {
			let v = strconv.Atoi(strings.TrimRight(j.idle, "mh"))
			(n): v * [if strings.HasSuffix(j.idle, "h") {3600000}, 60000][0]
		}
	}
	collector: {
		sources: telemetry: {
			type:    "http_server"
			address: "0.0.0.0:8686"
			path:    "/telemetry"
			method:  "POST"
			// A batch is the whole body, however it is laid out: newline framing
			// would split a pretty-printed one into lines no parser takes.
			framing: method: "bytes"
			decoding: codec: "bytes"
		}
		transforms: {
			// A batch is a JSON array; an array at the root is one event each.
			events: {
				type:   "remap"
				inputs: ["telemetry"]
				source: ". = parse_json!(string!(.message))"
			}
			// One session's rate, past which its events are dropped and counted.
			per_session: {
				type:        "throttle"
				inputs:      ["events"]
				key_field:   "{{ session }}"
				threshold:   J_limit.events
				window_secs: J_limit.seconds
			}
			// A beacon can be delivered twice; a trace is minted once per gesture,
			// so a repeat of (session, trace, type, outcome) is the same event.
			once: {
				type:   "dedupe"
				inputs: ["per_session"]
				fields: match: ["session", "trace", "type", "outcome"]
			}
			// A browser error is no moment: it leaves as a log line (errors_log), which
			// prod-watch reads like a server error's. One session's share is capped
			// first, then the text is trimmed and redacted here, the one place, so
			// nothing a reader typed reaches a log (emails, urls and their queries,
			// token-like strings and long digit runs such as documents and phones
			// are taken out), then one error's share across all sessions is capped.
			// What is dropped is dropped: an error past its share is the same line again.
			errors_in: {
				type:      "filter"
				inputs:    ["events"]
				condition: ".type == \"error\""
			}
			errors_per_session: {
				type:        "throttle"
				inputs:      ["errors_in"]
				key_field:   "{{ session }}"
				threshold:   J_errors.perSession
				window_secs: J_errors.seconds
			}
			// A beacon can be delivered twice: the same session, instant and error. A page that closes sends its queue
			// and keeps it, and the kept copy of an error carries no message (the page cannot tell yet whether the
			// detail flag is on), so the message is no part of the match and the first copy to arrive is the one kept.
			// Two different errors of one name in one millisecond count as one; with the flag off they always did.
			errors_once: {
				type:   "dedupe"
				inputs: ["errors_per_session"]
				fields: match: ["session", "t", "kind", "name"]
			}
			errors_clean: {
				// What separates the digits of one number, spelled out so the page's reporter (journeys/telemetry.js, which
				// normalizes its text first) and this collector, which cannot, read the same text the same way: every dash
				// (\p{Pd}, and the minus sign U+2212, which is not one), "." and "/", and every space (the Unicode White_Space
				// list and the byte order mark; JavaScript's \s and Rust's differ on two of them). Normalizing alone leaves
				// U+2010 to U+2015 and U+2212 as they are. The digits are \p{Nd}, which is what \d means here.
				let ws = #"\t-\r \x{85}\x{a0}\x{1680}\x{2000}-\x{200a}\x{2028}\x{2029}\x{202f}\x{205f}\x{3000}\x{feff}"#
				let dash = #"\p{Pd}\x{2212}"#
				let sep = #".\#(dash)/\#(ws)"#
				// Keep the original long-run scrub before the cut. Count decimal digits, not separators, after it.
				let codes = #"\p{Nd}(?:[\#(sep)]*\p{Nd}){3,}"#
				// A long run is joined by the spaces NFKC turns into " ", as it was by " " alone; a tab or a line break is for `codes`.
				let long = #"\p{Nd}[\p{Nd}.\#(dash)/ \x{a0}\x{2000}-\x{200a}\x{202f}\x{205f}\x{3000}]{6,}\p{Nd}"#
				let phone = #"(\+\p{Nd}{1,3}[\#(ws).\#(dash)]?)?\(\p{Nd}{2,4}\)[\#(ws).\#(dash)]?\p{Nd}[\p{Nd}\#(ws).\#(dash)]{4,}\p{Nd}"#
				// Only exempt script coordinates short enough to have survived the old scrub.
				let frameCodes = #"(?m)(?P<location>\.m?js:[0-9]{1,7}:[0-9]{1,7}\)?$)|\#(codes)"#
				type:   "remap"
				inputs: ["errors_once"]
				source: #"""
					name = slice(string(.name) ?? "Error", 0, 60) ?? "Error"
					if !match(name, r'^[A-Za-z0-9_.$]+$') { name = "Error" }
					message = string(.message) ?? ""
					if strlen(message) > 2000 { message = "<too long>" }
					message = replace(message, r'[^\s@]+@[^\s@]+', "<email>")
					message = replace(message, r'(?i)https?://[^\s)]*', "<url>")
					message = replace(message, r'[?#&][^\s?#&=]*=\S*', "")
					message = replace(message, r'[A-Za-z0-9_+/=-]{24,}', "<token>")
					message = replace(message, r'\#(phone)', "<number>")
					message = replace(message, r'\#(long)', "<number>")
					message = slice(message, 0, 200) ?? ""
					message = replace(message, r'\#(codes)', "<number>")
					message = slice(message, 0, 200) ?? ""
					frame = string(.frame) ?? ""
					frame = replace(frame, r'(?i)https?://[^/\s)]*', "")
					frame = replace(frame, r'[?#]\S*?(:\d+:\d+\)?)(\n|$)', "${1}${2}")
					frame = replace(frame, r'\?[^\s):]*', "")
					frame = replace(frame, r'\.[0-9a-fA-F]{6,}\.(m?js)', ".${1}")
					frame = replace(frame, r'#[^\s):]*', "")
					frame = replace(frame, r'[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', "<email>")
					frame = replace(frame, r'(^|[^A-Za-z0-9_-])eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_.-]*', "${1}<token>")
					frame = replace(frame, r'[A-Za-z0-9_+=-]{24,}', "<token>")
					frame = replace(frame, r'\#(long)', "<number>")
					frame = slice(frame, 0, 200) ?? ""
					frame = replace_with(frame, r'\#(frameCodes)') -> |m| { string(m.location) ?? "<number>" }
					frame = slice(frame, 0, 200) ?? ""
					stack = replace(string(.stack) ?? "", r'(?i)https?://[^/\s)]*', "")
					stack = replace(stack, r'[?#]\S*?(:\d+:\d+\)?)(\n|$)', "${1}${2}")
					stack = replace(stack, r'\?[^\s):]*', "")
					stack = replace(stack, r'\.[0-9a-fA-F]{6,}\.(m?js)', ".${1}")
					stack = replace(stack, r'#[^\s):]*', "")
					stack = replace(stack, r'[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', "<email>")
					stack = replace(stack, r'(^|[^A-Za-z0-9_-])eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_.-]*', "${1}<token>")
					stack = replace(stack, r'[A-Za-z0-9_+=-]{24,}', "<token>")
					stack = replace(stack, r'\#(long)', "<number>")
					stack = slice(stack, 0, 600) ?? ""
					stack = replace_with(stack, r'\#(frameCodes)') -> |m| { string(m.location) ?? "<number>" }
					stack = slice(stack, 0, 600) ?? ""
					browser = string(.browser) ?? ""
					if !includes(["instagram", "facebook", "wv", "other"], browser) { browser = "" }
					screen = string(.screen) ?? ""
					if !match(screen, r'^[A-Za-z0-9_/-]{1,60}$') { screen = "" }
					kind = if .kind == "rejection" { "rejection" } else { "error" }
					text = "frontend " + name
					if message != "" { text = text + ": " + message }
					. = {
						"severity": "ERROR",
						"message": text,
						"source": "frontend",
						"kind": kind,
						"screen": screen,
						"browser": browser,
						"revision": get_env_var("K_REVISION") ?? "",
						"fingerprint": name + " " + replace(frame, r':\d+', ""),
					}
					if stack != "" { .stack_trace = "    at " + replace(stack, "\n", "\n    at ") } else if frame != "" { .stack_trace = "    at " + frame }
					"""#
			}
			errors_per_error: {
				type:        "throttle"
				inputs:      ["errors_clean"]
				key_field:   "{{ fingerprint }}"
				threshold:   J_errors.perError
				window_secs: J_errors.seconds
			}
			errors_log: {
				type:   "remap"
				inputs: ["errors_per_error"]
				source: "del(.fingerprint)"
			}
			// Each gesture or late refusal, once per journey it is a moment of.
			moments: {
				type:          "remap"
				inputs:        ["once"]
				drop_on_abort: true
				source: strings.Join(list.Concat([
					["if .type != \"gesture\" && .type != \"refusal\" { abort }",
						"m = (string(.screen) ?? \"\") + \".\" + (string(.gesture) ?? \"\")",
						"o = string(.outcome) ?? \"\"",
						"if o == \"failed\" && .offline == true { o = \"offline\" }",
						"if !includes([\"ok\", \"failed\", \"refused\", \"invalid\", \"offline\"], o) { abort }",
						"base = { \"session\": .session, \"trace\": .trace, \"moment\": m, \"outcome\": o, \"late\": .type == \"refusal\" }",
						"if is_integer(.ms) || is_float(.ms) { base.seconds = to_float!(.ms) / 1000.0 }",
						"out = []"],
					[for k in _mark {
						"if m == \"\(k.moment)\" { v = if o == \"offline\" { \"offline\" } else if o == \"failed\" { \"bad\" } else if o == \"refused\" { \"\([if J_spec[k.journey].refusals == "player" {"refused"}, "bad"][0])\" } else { \"ok\" }; out = push(out, merge(base, { \"journey\": \"\(k.journey)\", \"step\": \(k.step), \"started\": \(k.step == 0), \"unstarted\": \(J_spec[k.journey].unstarted), \"single\": \(len(J_spec[k.journey].moments) == 1), \"refusals\": \"\(J_spec[k.journey].refusals)\", \"verdict\": v, \"closed\": v != \"ok\" || (\(k.last) && o == \"ok\") })) }"
					}],
					["if length(out) == 0 { abort }", ". = out"],
				]), "\n")
			}
			for n, _ in J_spec {
				"runs-\(n)": {
					type:      "filter"
					inputs:    ["moments"]
					condition: ".journey == \"\(n)\" && .outcome != \"invalid\""
				}
				"reduce-\(n)": {
					type:             "reduce"
					inputs:           ["runs-\(n)"]
					group_by:         ["session"]
					ends_when:        ".closed == true"
					expire_after_ms:  J_idleMs[n]
					merge_strategies: {journey: "retain", closed: "retain", verdict: "retain", outcome: "retain", step: "max", late: "discard", started: "discard", unstarted: "discard", single: "discard", refusals: "discard"}
				}
			}
			ended: {
				type:          "remap"
				inputs:        [for n, _ in J_spec {"reduce-\(n)"}]
				drop_on_abort: true
				// A run is the journey from its first moment. One a late refusal
				// opened is none: that refusal is counted on its moment. One that
				// began past the first moment — a reader repeating the last gesture
				// after the run closed, or a later batch overtaking an earlier one —
				// is `unstarted`: outside the SLI, which reads good and bad alone,
				// but counted, so how often moments arrive out of order is a number
				// rather than a silence. A journey whose `unstarted` is false counts
				// none: there such a run is a moment readers make outside it.
				source: """
					if .late == true {
						if .single != true || (.verdict != "bad" && .verdict != "refused") { abort }
						.run = if .outcome == "refused" { "late_refused" } else { "late_failed" }
					} else {
						if .started != true && .unstarted == false { abort }
						.run = if .started != true { "unstarted" } else if .closed != true { "abandoned" } else if .verdict == "bad" { "bad" } else if .verdict == "refused" { "refused" } else if .verdict == "offline" { "offline" } else { "good" }
					}
					"""
			}
			run_metrics: {
				type:    "log_to_metric"
				inputs:  ["ended"]
				metrics: [{type: "counter", field: "run", name: "journey_runs_total", tags: {journey: "{{ journey }}", outcome: "{{ run }}"}}]
			}
			// One transform per field: log_to_metric drops an event whole when any
			// of its metrics lacks its field, and a refusal has no duration.
			moment_metrics: {
				type:    "log_to_metric"
				inputs:  ["moments"]
				metrics: [{type: "counter", field: "outcome", name: "journey_moments_total", tags: {journey: "{{ journey }}", moment: "{{ moment }}", outcome: "{{ outcome }}"}}]
			}
			timed: {
				type:      "filter"
				inputs:    ["moments"]
				condition: "exists(.seconds)"
			}
			latency_metrics: {
				type:    "log_to_metric"
				inputs:  ["timed"]
				metrics: [{type: "histogram", field: "seconds", name: "journey_moment_seconds", tags: {journey: "{{ journey }}", moment: "{{ moment }}"}}]
			}
		}
		// The throttle's own count of what it dropped, exported beside the
		// journeys' series as journey_telemetry_throttled_total.
		sources: collector: {
			type:                 "internal_metrics"
			scrape_interval_secs: 15
		}
		transforms: throttled: {
			type:      "filter"
			inputs:    ["collector"]
			condition: ".name == \"component_discarded_events_total\" && .tags.component_id == \"per_session\""
		}
		transforms: throttled_named: {
			type:   "remap"
			inputs: ["throttled"]
			source: ".name = \"journey_telemetry_throttled_total\"\ndel(.namespace)\n.tags = {}"
		}
		// The process's start, as process_start_time_seconds: the gauge Managed
		// Prometheus' sidecar reads to date each counter's start, or it warns on
		// every scrape. Vector exports none; the Lua hook takes the clock when the
		// process starts and rewrites the uptime heartbeat to it.
		transforms: uptime: {
			type:      "filter"
			inputs:    ["collector"]
			condition: ".name == \"uptime_seconds\""
		}
		transforms: process_start: {
			type:    "lua"
			version: "2"
			inputs:  ["uptime"]
			hooks:   {init: "init", process: "process"}
			source:  "function init() started = os.time() end\nfunction process(event, emit)\n  event.metric.name = \"process_start_time_seconds\"\n  event.metric.namespace = nil\n  event.metric.tags = nil\n  event.metric.gauge.value = started\n  emit(event)\nend"
		}
		// The errors, one JSON line each on stdout: Cloud Run reads `severity` and
		// `message` from it, and prod-watch reads the line like a server's.
		sinks: errors: {
			type:   "console"
			inputs: ["errors_log"]
			target: "stdout"
			encoding: codec: "json"
		}
		sinks: metrics: {
			type:    "prometheus_exporter"
			inputs:  ["run_metrics", "moment_metrics", "latency_metrics", "throttled_named", "process_start"]
			address: "0.0.0.0:9598"
			// A series not updated within this is dropped from the export, which
			// would read a quiet journey's counters as gaps across its budget
			// window: keep them as long as the window itself.
			flush_period_secs: J_days * 86400
			// Without its last-update stamp: Vector stamps each sample with the
			// series' last update, and Google Managed Prometheus drops a point
			// stamped over about 25h back (4392), so a quiet journey's series
			// is read at the scrape's time instead.
			suppress_timestamp: true
			// The latency SLIs' boundaries among a general spread, so each `le`
			// a rule reads is a bucket that exists.
			// Floats throughout: list.Contains holds an int 1 apart from a parsed
			// 1.0, and a "1s" target would export its boundary twice.
			let slo = [for x in J_buckets {strconv.ParseFloat(x, 64)}]
			buckets: list.Sort(list.Concat([
				[for b in [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0] if !list.Contains(slo, b) {b}],
				slo,
			]), list.Ascending)
		}
	}

	// The collector's own unit tests, run by `vector test` beside it: what
	// each journey's first and last moments map to, how a reduced run is named,
	// and that a redelivered event counts once. The VRL above is checked by
	// executing it, not by reading it.
	_event: {
		session: "s"
		trace:   "00-t-s-01"
		type:    *"gesture" | string
		outcome: *"ok" | string
		ms:      40
		...
	}
	// What an error message or frame must read as once scrubbed, one list for both scrubbers: the page's
	// (reporter_check.js, which `reporter_test.nu` hands this list) and the collector's (`collectorTests`
	// below). The same text gives the same result on both; `pageOut` is the one place it may not (the page
	// drops a message that names a chess position or a move, the collector has no such rule) and `only` names
	// a case the page alone can hold (the collector cannot normalize text, so a full-width "@" is the page's).
	// A message case has `in` and `out`; a frame case has `frame` and `outFrame` (its message is "m"). Numbers here are made up.
	_dashes: {
		"U+2010": "\u2010", "U+2011": "\u2011", "U+2012": "\u2012", "U+2013": "\u2013", "U+2014": "\u2014", "U+2015": "\u2015"
		"U+2212": "\u2212", "U+058A": "\u058a", "U+FE58": "\ufe58", "U+FE63": "\ufe63", "U+FF0D": "\uff0d"
	}
	_spaces: {"U+00A0": "\u00a0", "U+2003": "\u2003", "U+2009": "\u2009", "U+202F": "\u202f", "U+3000": "\u3000"}
	scrubCases: [...{name: string, in: *"m" | string, out: *"m" | string, pageOut?: string, frame: *"" | string, outFrame: *"" | string, only: *"both" | "page"}] & list.Concat([
		[for f in ["(212) 555-0123", "(212)555-0123", "+1 (212) 555-0123", "212.555.0123", "212-555-0123", "(11) 91234-5678", "+55 (11) 91234 5678"] {
			name: "a formatted phone is gone: \(f)"
			in:   "call \(f) now"
			out:  "call <number> now"
		}],
		[for n, d in _dashes {
			name: "\(n) between a phone's digits does not keep them"
			in:   "call 212\(d)555\(d)0123 now"
			out:  "call <number> now"
		}],
		[for n, d in _dashes {
			name: "\(n) after a parenthesized area code does not keep the digits"
			in:   "call (212) 555\(d)0123 now"
			out:  "call <number> now"
		}],
		[for n, d in _dashes {
			name: "\(n) inside a path segment does not keep the digits"
			frame:    "f (/call/212\(d)555\(d)0123/a.js:1:2)"
			outFrame: "f (/call/<number>/a.js:1:2)"
		}],
		[for n, s in _spaces {
			name: "\(n) between a phone's digits does not keep them"
			in:   "call 212\(s)555\(s)0123 now"
			out:  "call <number> now"
		}],
		[
			{name: "full-width digits are a phone too", in: "call ２１２-５５５-０１２３ now", out: "call <number> now"},
			{name: "Arabic-Indic digits are a phone too", in: "call ٢١٢-٥٥٥-٠١٢٣ now", out: "call <number> now"},
			{name: "a full-width phone with its own dashes and spaces", in: "call ２１２\u2011５５５\u3000０１２３ now", out: "call <number> now"},
			{name: "a full-width parenthesized area code", in: "call （２１２）５５５\u2011０１２３ now", out: "call <number> now", only: "page"},
			{name: "a full-width address is an address", in: "mail ana＠example.com now", out: "mail <email> now", only: "page"},
			{name: "a full-width url is a url", in: "see ｈｔｔｐｓ：//example.org/p now", out: "see <url> now", only: "page"},
			{name: "a full-width move is a move", in: "played ｅ２ｅ４ now", out: "", only: "page"},
			// Text main hides stays hidden: some characters fold to a space and a mark (U+00B4, U+00A8), where an address or a
			// query would end, so the rules run on the text as written too. A move beside such a character is a move.
			{name: "an address does not end at a character that folds to a space and a mark", in: "see https://x.example/reset\u00b4hunter2 end", out: "see <url> end", only: "page"},
			{name: "another character that folds to a space and a mark", in: "see https://x.example/a\u00a8hunter2 end", out: "see <url> end", only: "page"},
			{name: "a query does not end at such a character", in: "GET /login?name=Jos\u00e9\u00b4hunter2 end", out: "GET /login end", only: "page"},
			{name: "a combining mark after a query key leaves its value hidden", in: "call?token=\u0301s1 end", out: "call end", only: "page"},
			{name: "an address in a path segment does not end at such a character, nor when percent-encoded", frame: "f (/https:%2F%2Fx.example%2Fa%C2%B4hunter2/a.js:1:2)", outFrame: "f (/<url>/a.js:1:2)", only: "page"},
			{name: "a move before a character that folds to letters is a move", in: "Nf3\u2122", out: "", only: "page"},
			{name: "a move before a fraction is a move", in: "play e4\u00bd", out: "", only: "page"},
			{name: "a move after an ordinal indicator is a move", in: "\u00bae4 played", out: "", only: "page"},
		],
		// A message longer than 2000 characters is never scanned: it is a fixed marker, so no cut can leave part of a credential.
		[
			{name: "a message past 2000 characters is a marker", in: strings.Repeat("x ", 1001), out: "<too long>"},
			{name: "a message of 2001 characters is a marker", in: strings.Repeat("x ", 1000) + "x", out: "<too long>"},
			{name: "an emoji is one character: a long query of them is cut, not a marker", in: "call?k=" + strings.Repeat("\U0001F600", 1500), out: "call"},
			{name: "a long run of a credential is a marker, not its token", in: "key " + strings.Repeat("k", 2100), out: "<too long>"},
			{name: "a message of exactly 2000 characters is still read and cut", in: strings.Repeat("x ", 1000), out: strings.Repeat("x ", 100)},
		],
		// Ordinary text reads as it did: ids, versions, levels, times, dates, ranges, a word's own dash.
		[
			{name: "a level, a time and a move count are kept; a date is a code", in: "level 12 at 14:32:05 move 7 of 40 on 2030-01-02", out: "level 12 at 14:32:05 move 7 of 40 on <number>"},
			{name: "a version and a build are kept", in: "v1.2.3 build 45 (rc-2)", out: "v1.2.3 build 45 (rc-2)"},
			{name: "an id with a short number is kept", in: "item-42 of list-7 failed", out: "item-42 of list-7 failed"},
			{name: "words with a dash and a long dash are kept", in: "x \u2014 y \u2013 z, well-known \u2212 end", out: "x \u2014 y \u2013 z, well-known \u2212 end"},
			{name: "a short range is kept", in: "pages 3\u20135 of 9", out: "pages 3\u20135 of 9"},
			{name: "a chess move", in: "played e2e4 then", out: "played e2e4 then", pageOut: ""},
			{name: "a chess piece move", in: "then Nf3 and O-O", out: "then Nf3 and O-O", pageOut: ""},
			{name: "a position", in: "at rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq", out: "at <token> w KQkq", pageOut: ""},
		],
	])

	collectorTests: tests: list.Concat([
		[for k in _mark if k.step == 0 || k.last {
			let p = strings.SplitN(k.moment, ".", 2)
			name:   "\(k.moment) is step \(k.step) of \(k.journey)"
			inputs: [{insert_at: "moments", type: "log", log_fields: _event & {screen: p[0], gesture: p[1]}}]
			outputs: [{
				extract_from: "moments"
				conditions:   [{type: "vrl", source: ".journey == \"\(k.journey)\" && .step == \(k.step) && .started == \(k.step == 0) && .unstarted == \(J_spec[k.journey].unstarted) && .closed == \(k.last) && .seconds == 0.04"}]
			}]
		}],
		// How a reduced run is named: the verdict of its last moment (ok, bad, refused or
		// offline), whether it closed, began at its first moment, or was opened by a late
		// refusal of a single-moment journey (PRONTO-3231).
		[for c in [
			{name: "a run from its first moment to its last ok is good", fields: {started: true, closed: true, verdict: "ok", outcome: "ok"}, run: "good"},
			{name: "a run closed by a failed moment is bad", fields: {started: true, closed: true, verdict: "bad", outcome: "failed"}, run: "bad"},
			{name: "a refused move of a journey that counts refusals as faults is bad", fields: {started: true, closed: true, verdict: "bad", outcome: "refused", refusals: "fault"}, run: "bad"},
			{name: "a refused move of a journey whose refusals are the player's own is refused, outside the SLI", fields: {started: true, closed: true, verdict: "refused", outcome: "refused", refusals: "player"}, run: "refused"},
			{name: "a move that failed while the browser was offline is offline, outside the SLI", fields: {started: true, closed: true, verdict: "offline", outcome: "offline"}, run: "offline"},
			{name: "a run idle past its window is abandoned", fields: {started: true, closed: false, verdict: "ok", outcome: "ok"}, run: "abandoned"},
			{name: "a run begun past its first moment is unstarted", fields: {started: false, closed: true, verdict: "ok", outcome: "ok"}, run: "unstarted"},
			{name: "a late failure of a single-moment journey is late_failed: its run is already good", fields: {late: true, single: true, started: true, closed: true, verdict: "bad", outcome: "failed"}, run: "late_failed"},
			{name: "a late refusal of a single-moment journey is late_refused", fields: {late: true, single: true, started: true, closed: true, verdict: "refused", outcome: "refused"}, run: "late_refused"},
		] {
			name:    c.name
			inputs:  [{insert_at: "ended", type: "log", log_fields: {journey: "j", late: *false | bool, single: *false | bool, refusals: *"fault" | "player"} & c.fields}]
			outputs: [{extract_from: "ended", conditions: [{type: "vrl", source: ".run == \"\(c.run)\""}]}]
		}],
		// A late refusal opens no run of a journey with several moments, and none that went offline.
		[for c in [
			{name: "a late failure of a journey with several moments opens no run", fields: {late: true, single: false, started: false, closed: true, verdict: "bad", outcome: "failed"}},
			{name: "a late failure while offline opens no run", fields: {late: true, single: true, started: true, closed: true, verdict: "offline", outcome: "offline"}},
		] {
			name:            c.name
			inputs:          [{insert_at: "ended", type: "log", log_fields: {journey: "j"} & c.fields}]
			no_outputs_from: ["ended"]
		}],
		// Each journey through the moments transform and the reduce, as an app's own spec has it.
		// A single moment: a failure the form reports late is a late_failed run of that journey, one
		// that went offline is offline, a late refusal under "player" is late_refused.
		[for n, j in J_spec if len(j.moments) == 1
		let p = strings.SplitN(j.moments[0], ".", 2) {
			name: "\(n): a late failure is a late_failed run, and only of this journey's own single moment"
			inputs: [{insert_at: "moments", type: "log", log_fields: _event & {type: "refusal", outcome: "failed", screen: p[0], gesture: p[1]}}]
			outputs: [{extract_from: "ended", conditions: [{type: "vrl", source: ".journey == \"\(n)\" && .run == \"late_failed\""}]}]
		}],
		[for n, j in J_spec if len(j.moments) == 1
		let p = strings.SplitN(j.moments[0], ".", 2) {
			name: "\(n): a failure while the browser was offline is an offline run, not a bad one"
			inputs: [{insert_at: "moments", type: "log", log_fields: _event & {outcome: "failed", offline: true, screen: p[0], gesture: p[1]}}]
			outputs: [{extract_from: "ended", conditions: [{type: "vrl", source: ".journey == \"\(n)\" && .run == \"offline\""}]}]
		}],
		// A beacon is anyone's: an event whose outcome the reporter never sends is dropped, not read as ok.
		[for n, j in J_spec
		let p = strings.SplitN(j.moments[0], ".", 2) {
			name:            "\(n): an event with an outcome the reporter never sends is no moment"
			inputs:          [{insert_at: "moments", type: "log", log_fields: _event & {outcome: "forged", screen: p[0], gesture: p[1]}}]
			no_outputs_from: ["moments"]
		}],
		[for n, j in J_spec if len(j.moments) == 1
		let p = strings.SplitN(j.moments[0], ".", 2) {
			name: "\(n): a refused move on time counts as its refusals setting says (\(j.refusals))"
			inputs: [{insert_at: "moments", type: "log", log_fields: _event & {outcome: "refused", screen: p[0], gesture: p[1]}}]
			outputs: [{extract_from: "ended", conditions: [{type: "vrl", source: ".journey == \"\(n)\" && .run == \"\([if j.refusals == "player" {"refused"}, "bad"][0])\""}]}]
		}],
		// Several moments: a failure the form reports late closes a run that is open, as an
		// on-time one does, and opens none when no run is open (a bot game's move is no
		// failure of online-match).
		[for n, j in J_spec if len(j.moments) > 1
		let first = strings.SplitN(j.moments[0], ".", 2)
		let last = strings.SplitN(j.moments[len(j.moments)-1], ".", 2) {
			name: "\(n): a late failure closes its open run as bad"
			inputs: [
				{insert_at: "moments", type: "log", log_fields: _event & {screen: first[0], gesture: first[1]}},
				{insert_at: "moments", type: "log", log_fields: _event & {type: "refusal", outcome: "failed", screen: last[0], gesture: last[1]}},
			]
			outputs: [{extract_from: "ended", conditions: [{type: "vrl", source: ".journey == \"\(n)\" && .run == \"bad\""}]}]
		}],
		// A late failure with no run open opens none. Where a single-moment journey shares that last moment
		// its own late_failed run is an output of the same transform, so the case is for a spec where none does
		// (`_lateMulti`), and an output of any kind fails it.
		[for n, j in J_spec if len(j.moments) > 1
		let lastMoment = j.moments[len(j.moments)-1]
		let last = strings.SplitN(lastMoment, ".", 2)
		if len([for m, k in J_spec if len(k.moments) == 1 && k.moments[0] == lastMoment {m}]) == 0 {
			name:            "\(n): a late failure with no run open opens none"
			inputs:          [{insert_at: "moments", type: "log", log_fields: _event & {type: "refusal", outcome: "failed", screen: last[0], gesture: last[1]}}]
			no_outputs_from: ["ended"]
		}],
		[for c in [
			{
				name: "a browser error becomes an ERROR line with its name, message, top frame and screen"
				in:   {name: "TypeError", message: "x is not a function", frame: "render (/assets/app.js:10:5)", screen: "board", kind: "error"}
				check: #"""
					.severity == "ERROR" && .message == "frontend TypeError: x is not a function" && .source == "frontend" && .screen == "board" && .kind == "error" && .stack_trace == "    at render (/assets/app.js:10:5)" && .fingerprint == "TypeError render (/assets/app.js)"
					"""#
			},
			{
				name: "a browser error's origin, query and build hash are taken off its frame"
				in:   {name: "Error", message: "", frame: "f (https://x.example/a.1a2b3c4d.js?v=1:3:4)"}
				check: #"""
					.stack_trace == "    at f (/a.js:3:4)" && .message == "frontend Error"
					"""#
			},
			{
				name: "a browser error's message loses emails, urls, tokens and long numbers"
				in:   {name: "Error", message: "bad ana@example.com at https://x.example/p?q=1 token abcdefghijklmnopqrstuvwxyz0123 doc 123.456.789-09"}
				check: #"""
					.message == "frontend Error: bad <email> at <url> token <token> doc <number>"
					"""#
			},
			{
				name: "short and grouped decimal codes leave the error message"
				in:   {name: "Error", message: "err 1234,12345,123456,1234567,123 456,123-456,１２３４５６,١٢-٣٤; attempt 123"}
				check: #"""
					.message == "frontend Error: err <number>,<number>,<number>,<number>,<number>,<number>,<number>,<number>; attempt 123"
					"""#
			},
			{
				name: "shorter masks cannot expose text beyond message, frame or stack budgets"
				in:   {name: "Error", message: strings.Repeat("1\t", 100) + "TAIL", frame: strings.Repeat("2\t", 100) + "TAIL", stack: strings.Repeat("3\t", 300) + "TAIL"}
				check: #"""
					.message == "frontend Error: <number>\t" && .fingerprint == "Error <number>\t" && .stack_trace == "    at <number>\t"
					"""#
			},
			{
				name: "a raw build hash with four consecutive digits and its reporter form share a fingerprint"
				in:   {name: "Error", frame: "render (/assets/index.4f3a9012e.js:1:12345)", stack: "render (/assets/index.4f3a9012e.js:1:12345)\nrender (/assets/index.js:1:12345)"}
				check: #"""
					.fingerprint == "Error render (/assets/index.js)" && .stack_trace == "    at render (/assets/index.js:1:12345)\n    at render (/assets/index.js:1:12345)"
					"""#
			},
			{
				name: "short codes leave the frame without splitting a bundle fingerprint"
				in:   {name: "Error", frame: "f1234 (/12345/x123456/y1234567/z123 456/w123-456/u１２３４５６/app.ab123456cd.js:12345:67890)"}
				check: #"""
					.fingerprint == "Error f<number> (/<number>/x<number>/y<number>/z<number>/w<number>/u<number>/app.js)" && .stack_trace == "    at f<number> (/<number>/x<number>/y<number>/z<number>/w<number>/u<number>/app.js:12345:67890)"
					"""#
			},
			{
				name: "each stack line keeps script coordinates only"
				in:   {name: "Error", stack: "f1234 (/12345/x123456/y1234567/a.123456.js:12345:67890)\ng (/123 456/x123-456/u１２３４５６/b.mjs:4567:1234)\nerr:1234:5678"}
				check: #"""
					.stack_trace == "    at f<number> (/<number>/x<number>/y<number>/a.js:12345:67890)\n    at g (/<number>/x<number>/u<number>/b.mjs:4567:1234)\n    at err:<number>:<number>"
					"""#
			},
			{
				name: "long numbers already hidden in coordinates stay hidden"
				in:   {name: "Error", frame: "f (/a.js:12345678:1)"}
				check: #"""
					.stack_trace == "    at f (/a.js:<number>:1)"
					"""#
			},
			{
				name: "a browser error's name and message are trimmed"
				in:   {name: "not a name!", message: strings.Repeat("ab ", 200)}
				check: #"""
					strlen(string!(.message)) == 216 && starts_with(string!(.message), "frontend Error: ab ab")
					"""#
			},
			{
				name: "a browser error's stack keeps its top frames without origins, queries or build hashes"
				in:   {name: "Error", message: "m", frame: "f (https://x.example/a.js:1:1)", stack: "f (https://x.example/a.1a2b3c4d.js?v=1:3:4)\ng (https://x.example/b.js:5:6)"}
				check: #"""
					.stack_trace == "    at f (/a.js:3:4)\n    at g (/b.js:5:6)"
					"""#
			},
			{
				name: "a browser error's stack loses the emails and tokens its first line repeats from the message"
				in:   {name: "Error", message: "m", stack: "Error: auth failed\nat bob@x.com eyJhbGciOiJIUzI1NiJ9.e30.abc\nf (/a.js:3:4)"}
				check: #"""
					!contains(string!(.stack_trace), "bob") && !contains(string!(.stack_trace), "eyJ") && contains(string!(.stack_trace), "<email>") && contains(string!(.stack_trace), "f (/a.js:3:4)")
					"""#
			},
			{
				name: "a url fragment is taken off a frame and a stack, where a token may sit"
				in:   {name: "Error", message: "m", frame: "f (https://x.example/play#t=eyJhbGciOiJIUzI1NiJ9.e30.abc:3:4)", stack: "f (https://x.example/play#t=eyJhbGciOiJIUzI1NiJ9.e30.abc:3:4)"}
				check: #"""
					.stack_trace == "    at f (/play:3:4)" && !contains(string!(.fingerprint), "eyJ") && !contains(string!(.fingerprint), "#")
					"""#
			},
			{
				name: "a Firefox or Safari frame keeps its function and file"
				in:   {name: "Error", message: "m", frame: "fn@https://x.example/a.js:3:4", stack: "fn@https://x.example/a.js:3:4"}
				check: #"""
					.stack_trace == "    at fn@/a.js:3:4"
					"""#
			},
			{
				name: "a frame's query is taken off whole, whatever colons it holds"
				in:   {name: "Error", message: "m", frame: "f (https://x.example/a.js?state=prefix:private-value:3:4)", stack: "f (https://x.example/a.js?state=prefix:private-value:3:4)\ng (https://x.example/b.js#p:q:5:6)"}
				check: #"""
					.stack_trace == "    at f (/a.js:3:4)\n    at g (/b.js:5:6)" && !contains(string!(.fingerprint), "private")
					"""#
			},
			{
				name: "a frame's query holding a closing parenthesis is taken off whole"
				in:   {name: "Error", message: "m", frame: "f (https://x.example/app.js?state=x)private:3:4)", stack: "f (https://x.example/app.js?state=x)private:3:4)"}
				check: #"""
					.stack_trace == "    at f (/app.js:3:4)" && !contains(string!(.fingerprint), "private")
					"""#
			},
			{
				name: "a long legitimate path and a file named keyJson.js are kept in a frame"
				in:   {name: "Error", message: "m", frame: "f (/shell/hatches/journeys/telemetry.js:3:4)", stack: "f (/shell/hatches/journeys/telemetry.js:3:4)\ng (/assets/keyJson.js:5:6)"}
				check: #"""
					.stack_trace == "    at f (/shell/hatches/journeys/telemetry.js:3:4)\n    at g (/assets/keyJson.js:5:6)"
					"""#
			},
			{
				name: "a mixed-case scheme and any relative query or fragment lose their value in a message"
				in:   {name: "Error", message: "see HTTPS://example.org/?invite=blue-fox and Http://x.example/a?k=v and /path?token=secret#frag and page.html?token=s1 and ?token=s2 and #access_token=s3 and /a+b?k=s4 and /caf\u00e9?k=s5"}
				check: #"""
					!contains(string!(.message), "blue-fox") && !contains(string!(.message), "token=") && !contains(string!(.message), "secret") && !contains(string!(.message), "s1") && !contains(string!(.message), "s2") && !contains(string!(.message), "s3") && !contains(string!(.message), "s4") && !contains(string!(.message), "s5") && contains(string!(.message), "<url>")
					"""#
			},
			{
				name: "a formatted phone number is gone from a message, a level or a time is not"
				in:   {name: "Error", message: "call (212) 555-0123 or +1 (212) 555-0123 or 212.555.0123 or 212-555-0123 at level 12 time 14:32:05 move 7"}
				check: #"""
					!contains(string!(.message), "212") && !contains(string!(.message), "555") && !contains(string!(.message), "0123") && contains(string!(.message), "level 12") && contains(string!(.message), "14:32:05") && contains(string!(.message), "move 7")
					"""#
			},
			{
				name: "a browser error names an in-app browser by a fixed tag, never a user agent"
				in:   {name: "Error", message: "m", browser: "instagram"}
				check: #"""
					.browser == "instagram"
					"""#
			},
			{
				name: "a browser tag outside the fixed list is dropped"
				in:   {name: "Error", message: "m", browser: "Mozilla/5.0 (secret)"}
				check: #"""
					.browser == ""
					"""#
			},
			{
				name: "a screen that is no screen's name is dropped"
				in:   {name: "Error", message: "m", screen: "<script>"}
				check: #"""
					.screen == ""
					"""#
			},
		] {
			name:    c.name
			inputs:  [{insert_at: "errors_clean", type: "log", log_fields: {session: "s", t: 1, type: "error"} & c.in}]
			outputs: [{extract_from: "errors_clean", conditions: [{type: "vrl", source: c.check}]}]
		}],
		// The scrubbers' shared cases (`scrubCases`): the same text, the same result as the page's.
		[for c in scrubCases if c.only != "page" {
			name: c.name
			inputs: [{insert_at: "errors_clean", type: "log", log_fields: {session: "s", t: 1, type: "error", name: "Error", message: c.in, frame: c.frame, stack: c.frame}}]
			let _check = [
				if c.frame != "" {".stack_trace == \"    at \(c.outFrame)\""},
				if c.out == "" {".message == \"frontend Error\""},
				".message == \"frontend Error: \(c.out)\"",
			][0]
			outputs: [{extract_from: "errors_clean", conditions: [{type: "vrl", source: _check}]}]
		}],
		// A page that closes keeps its queue and sends it, so one error can arrive twice: once whole, once as its
		// restored copy, which carries no message. The first to arrive is the one kept.
		[{
			name: "an error and its restored copy without the message count once"
			inputs: [{insert_at: "errors_once", type: "log", log_fields: {session: "s", t: 1, type: "error", kind: "error", name: "TypeError", message: "x"}}, {insert_at: "errors_once", type: "log", log_fields: {session: "s", t: 1, type: "error", kind: "error", name: "TypeError"}}]
			outputs: [{extract_from: "errors_once", conditions: [{type: "vrl", source: ".message == \"x\""}]}]
		}, {
			name: "errors at another instant or of another name are still two"
			inputs: [{insert_at: "errors_once", type: "log", log_fields: {session: "s", t: 1, type: "error", kind: "error", name: "TypeError", message: "x"}}, {insert_at: "errors_once", type: "log", log_fields: {session: "s", t: 2, type: "error", kind: "error", name: "TypeError"}}, {insert_at: "errors_once", type: "log", log_fields: {session: "s", t: 1, type: "error", kind: "error", name: "RangeError"}}]
			outputs: [{extract_from: "errors_once", conditions: [{type: "vrl", source: ".t == 2 && .name == \"TypeError\""}]}, {extract_from: "errors_once", conditions: [{type: "vrl", source: ".t == 1 && .name == \"RangeError\""}]}]
		}],
		[{
			name:            "a run begun past its first moment is no run of a journey that counts no unstarted"
			inputs:          [{insert_at: "ended", type: "log", log_fields: {journey: "j", late: false, started: false, unstarted: false, closed: true, verdict: "ok", outcome: "ok"}}]
			no_outputs_from: ["ended"]
		}, {
			name:    "a run from its first moment is a run of a journey that counts no unstarted"
			inputs:  [{insert_at: "ended", type: "log", log_fields: {journey: "j", late: false, started: true, unstarted: false, closed: true, verdict: "ok", outcome: "ok"}}]
			outputs: [{extract_from: "ended", conditions: [{type: "vrl", source: ".run == \"good\""}]}]
		}, {
			name:            "a gesture that is no moment of any journey is dropped"
			inputs:          [{insert_at: "moments", type: "log", log_fields: _event & {screen: "nowhere", gesture: "nothing"}}]
			no_outputs_from: ["moments"]
		}, {
			name:   "the process's start is exported as process_start_time_seconds, untagged"
			inputs: [{insert_at: "uptime", type: "metric", metric: {name: "uptime_seconds", namespace: "vector", kind: "absolute", gauge: value: 7.0}}]
			outputs: [{
				extract_from: "process_start"
				conditions: [{type: "vrl", source: """
					.name == "process_start_time_seconds" && .type == "gauge" && .kind == "absolute" && !exists(.namespace) && (.tags == null || .tags == {})
					"""}]
			}]
		}],
	])

	// One Grafana row per journey, each panel its journey's own PromQL with its
	// own budget in it: no variable or recording rule to resolve, so the
	// dashboard reads the same in a local VictoriaMetrics and in Managed
	// Service for Prometheus. Named for the app, as several apps' dashboards
	// share one Grafana.
	_names:     list.SortStrings([for n, _ in J_spec {n}])
	_rowHeight: 14
	dashboard: {
		uid:           "journeys-\(J_app)"
		title:         "\(J_title) journeys"
		tags:          ["journeys", J_app]
		schemaVersion: 39
		time:          {from: "now-24h", to: "now"}
		refresh:       "1m"
		templating: list: [{
			name:  "datasource"
			type:  "datasource"
			query: "prometheus"
		}]
		let ds = {type: "prometheus", uid: "${datasource}"}

		// Grafana colours a panel's noValue with the base step, so the base is
		// neutral and red starts below any budget a journey can overspend.
		let budgetSteps = {mode: "absolute", steps: [{color: "text", value: null}, {color: "red", value: -1e9}, {color: "orange", value: 0.2}, {color: "green", value: 0.5}]}
		panels: list.Concat([for i, n in _names
		let j = J_spec[n]
		let top = i * _rowHeight
		let base = i * 10
		let avail = [for s in _slis if s.journey == n if s.kind == "availability" {s}][0]
		let lat = [for s in _slis if s.journey == n if s.kind == "latency" {s}]
		let sel = "journey=\"\(n)\"" {
			[
				{id: base + 1, type: "row", title: "\(n) — \(j.moments[0]) → \(j.moments[len(j.moments)-1]) (SLO \(j.slo.availability)%)", gridPos: {x: 0, y: top, w: 24, h: 1}, collapsed: false, panels: []},
				{
					id:          base + 2
					type:        "stat"
					title:       "Success rate (\(J_window))"
					datasource:  ds
					gridPos:     {x: 0, y: top + 1, w: 5, h: 5}
					description: "Runs that reached \(j.moments[len(j.moments)-1]) of the runs the reader finished or the app failed; the target is \(j.slo.availability)%."
					fieldConfig: defaults: {unit: "percentunit", decimals: 3, noValue: "no runs", thresholds: {mode: "absolute", steps: [{color: "red", value: null}, {color: "green", value: j.slo.availability / 100}]}}
					targets: [{refId: "A", expr: "1 - (\(_ratio["\(n)/availability/\(J_window)"]))"}]
				},
				{
					id:         base + 3
					type:       "stat"
					title:      "Error budget left"
					datasource: ds
					gridPos:    {x: 5, y: top + 1, w: 5, h: 5}
					fieldConfig: defaults: {unit: "percentunit", min: 0, max: 1, noValue: "no runs", thresholds: budgetSteps}
					targets: [{refId: "A", expr: "1 - (\(_ratio["\(n)/availability/\(J_window)"])) / \(avail.budget)"}]
				},
				{
					id:         base + 4
					type:       "stat"
					title:      "Burn rate 1h"
					datasource: ds
					gridPos:    {x: 10, y: top + 1, w: 4, h: 5}
					fieldConfig: defaults: {unit: "x", noValue: "no runs", thresholds: {mode: "absolute", steps: [{color: "green", value: null}, {color: "orange", value: 1}, {color: "red", value: 6}]}}
					targets: [{refId: "A", expr: "(\(_ratio["\(n)/availability/1h"])) / \(avail.budget)"}]
				},
				{
					id:         base + 5
					type:       "stat"
					title:      "Moment latency p95 (\(J_window))"
					datasource: ds
					gridPos:    {x: 14, y: top + 1, w: 5, h: 5}
					fieldConfig: defaults: {unit: "s", decimals: 2, noValue: "no timings"}
					targets: [{refId: "A", expr: "histogram_quantile(0.95, sum by (le) (increase(journey_moment_seconds_bucket{\(sel)}[\(J_window)])))"}]
				},
				{
					id:         base + 6
					type:       "stat"
					title:      "Latency budget left"
					datasource: ds
					gridPos:    {x: 19, y: top + 1, w: 5, h: 5}
					if len(lat) > 0 {
						description: "Moments under \(j.slo.latency.under): the target is \(j.slo.latency.percent)%."
						fieldConfig: defaults: {unit: "percentunit", min: 0, max: 1, noValue: "no timings", thresholds: budgetSteps}
						targets: [{refId: "A", expr: "1 - (\(_ratio["\(n)/latency/\(J_window)"])) / \(lat[0].budget)"}]
					}
					if len(lat) == 0 {
						fieldConfig: defaults: {noValue: "no latency SLO", color: {mode: "fixed", fixedColor: "text"}}
						targets: []
					}
				},
				{
					id:         base + 7
					type:       "timeseries"
					title:      "Runs by outcome"
					datasource: ds
					gridPos:    {x: 0, y: top + 6, w: 8, h: 8}
					fieldConfig: defaults: {unit: "short", custom: {drawStyle: "bars", stacking: mode: "normal"}}
					targets: [{refId: "A", expr: "sum by (outcome) (increase(journey_runs_total{\(sel)}[1h]))", legendFormat: "{{outcome}}", interval: "1h"}]
				},
				{
					id:         base + 8
					type:       "timeseries"
					title:      "Moment latency p50 / p95"
					datasource: ds
					gridPos:    {x: 8, y: top + 6, w: 8, h: 8}
					fieldConfig: defaults: unit: "s"
					targets: [
						{refId: "A", expr: "histogram_quantile(0.5, sum by (le) (increase(journey_moment_seconds_bucket{\(sel)}[1h])))", legendFormat: "p50", interval: "1h"},
						{refId: "B", expr: "histogram_quantile(0.95, sum by (le) (increase(journey_moment_seconds_bucket{\(sel)}[1h])))", legendFormat: "p95", interval: "1h"},
					]
				},
				{
					id:         base + 9
					type:       "timeseries"
					title:      "Failed moments"
					datasource: ds
					gridPos:    {x: 16, y: top + 6, w: 8, h: 8}
					fieldConfig: defaults: unit: "short"
					targets: [{refId: "A", expr: "sum by (moment, outcome) (increase(journey_moments_total{\(sel),outcome=~\"refused|failed|offline\"}[1h]))", legendFormat: "{{moment}} {{outcome}}", interval: "1h"}]
				},
			]
		}])
	}

	// The program's own checks, unified as `loop: surface: checks:
	// journeys.checks`.
	checks: {
		"journeys": {
			verb: "lint"
			cmds: ["promtool check rules observability/journeys.rules.yaml"]
			note: "the journeys' SLO rules parse as Prometheus rules, every expression included"
		}
		// Vector's own binary, a host tool, executes the run assembly.
		"journeys-collector": {
			verb: "lint"
			cmds: ["vector test observability/journeys.collector.yaml observability/journeys.collector.test.yaml"]
			note: "the collector's run assembly, executed by Vector against its own unit tests"
		}
	}

	out: {
		// The spec's own check: a bad moment (or a bad `drives`) fails the
		// export here, with the first violation's text, where `out` alone
		// would pass it. Hidden, so the exported keys are unchanged.
		_journeysValid: _refusal
		"journeys.rules.yaml":          rules
		"journeys.collector.yaml":      collector
		"journeys.collector.test.yaml": collectorTests
		"journeys.dashboard.json":      dashboard
		"journeys.alerts.json":         alertPolicies
	}
}
