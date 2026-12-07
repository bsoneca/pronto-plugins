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
	// handful of readers take a few times a month (a Premium review, a Shop
	// purchase) has no quiet spell that is not just its normal, and a journey
	// never run is silent on the first evaluation however long the window, so
	// its NoData would mail the operator at once and stay open. Its SLO still
	// burns on the runs it does get.
	quiet: *"1h" | false | =~"^[1-9][0-9]*(m|h|d)$"
	// The fewest runs the quietest of the week-ago windows must hold
	// (`_journeysDrop`) for JourneyDropWithArrivals to page on today's: below it
	// the baseline is a quiet spell, whose half is noise. 200 in 3 hours keeps
	// every journey of Bonk Chess but play-a-game (the next busiest takes
	// about 40 runs a day) from ever paging; a journey with many readers at
	// any hour can raise it, a rare one has too few runs to page.
	dropFloor: *200 | int & >0
	// The counter of readers arriving, as a PromQL selector with no range
	// (Bonk Chess: `perf_loads_total`). With it the journey has a traffic ticket
	// (JourneyTrafficDrop: 24 h of arrivals under half of a day 1 and 2 weeks
	// ago) and two pages: when runs fell while arrivals held
	// (JourneyDropWithArrivals) and when readers arrived and nobody ran it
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
	// value and has no earlier sample in the window, so the load reads 0. Over
	// 4-7 Dec the per-series count was 316 loads against 308 by `increase()`
	// (about 3%), all of the difference in quiet hours (a load at 21:40 on 6 Dec
	// and one at 00:48 on 7 Dec read 0). So they read arrivals low in a quiet
	// hour: JourneyArrivedNoRun may stay silent on a few real arrivals (its floor is
	// read low, 30), JourneyDropWithArrivals may read arrivals as fallen, and a
	// day's sum is a few loads short. The
	// backtests behind their limits use the policy's own expression, the
	// counter's `sum(increase(...[window]))` read through the Prometheus API, not
	// the per-series count.
	arrivals: *"" | =~_journeysArrivals
	// The fewest the burn alerts' long window must hold of what their ratio
	// reads — good and bad runs, or timed moments — before they judge it: below
	// it one failed or slow run is the whole ratio (Bonk Chess's
	// saga-chapter takes 1-3 runs a day, and a single slow or refused run paged
	// the fast and medium burns four times in a day, PRONTO-2961). 1 is every
	// journey as before (a ratio already needs a run); a journey with few
	// runs sets the count its budget can be read from.
	burnFloor: *1 | int & >0
	// Whether a moment that arrives with no open run of this journey is counted
	// as an `unstarted` run. `false` is for a journey whose later moment is one
	// readers make all day outside it (a game's move, which a lobby or a room
	// link only sometimes leads to): each such moment is not a run of this
	// journey at all, so its row counts the runs readers began, not every move.
	unstarted: *true | false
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

// JourneyDropWithArrivals's numbers (and the ticket's weeks), once. Runs are bursty (play-a-game swings from
// 0 to 839 in 3 hours, and has whole hours with none in the afternoon), so
// the rate is read over `window`, long enough to ride a burst out, and held
// against the same window `weeks` ago, never a single one: a week that ran
// twice the usual (11-18..24 did, 1,100-1,670 runs a day against 557-726)
// would page for a fortnight of normal traffic, so the alert judges only when
// EVERY one of the `weeks` has data (a count of the tagged weeks equals their
// number): a journey with one week of history would be held to that week alone,
// which may be the busy one. The baseline is the MINIMUM of
// those weeks, the conservative pick: a median of three still paged 19 times in a
// week of data (3h window, 0.5, checked every 5 minutes), the minimum of two weeks
// evaluated hourly 3 times (3 incidents in 8 days), and a real drop below half
// of even the quietest recent week is a drop whichever week is taken.
// Two weeks, not three: the look-back is 14 days and 3 hours (339 h), inside
// Cloud Monitoring's 1 hour evaluation tier (`_journeysTiers`); a third week
// would be 507 h, the 2 hour tier. That is acceptable: traffic-drop is no
// fast outage signal (uptime, the heartbeat and the availability burns are),
// so noticing a drop within the hour is enough.
// `ratio` is the fraction of the baseline below which it pages: 0.5 pages an
// 80% drop with room to spare.
_journeysDrop: {
	window: "3h"
	ratio:  0.5
	weeks:  [1, 2]
	// JourneyDropWithArrivals: arrivals held when the arrivals in `window` are at
	// least `held.ratio` of the least of the same window `weeks` ago, which
	// itself held `held.floor`. Over 23 Nov to 7 Dec (every hour, 2026-12-07
	// backtest, PRONTO-3213) it fires once, 4 Dec 21:00 (136 runs against 319,
	// 18 arrivals against 29); the 6 Dec drops had arrivals fall with runs.
	held: {ratio: 0.5, floor: 10}
	// JourneyTrafficDrop, the ticket: the last `daily.window` of arrivals against the
	// least of the same window `weeks` ago, under `daily.ratio` of it, once that least
	// held `daily.floor` arrivals. A whole day holds the same hours on both sides, so
	// a night cannot open or close it. A lasting drop closes it after about a week:
	// the low days become the one-week baseline (the 77 arrivals of the 24 h to
	// 6 Dec 16:00 are the baseline on 13 Dec, under the floor), so a ticket open for
	// a week has done its job. It reads arrivals, not runs: the same 24 h test on
	// runs opened 5 times in the 14 days to 7 Dec at every floor from 0 to 300
	// (the 1 Dec opening moves to 13:00 once the floor passes its 172 baseline), because
	// a day's runs are a few heavy players (daily runs swing from 242 to 1,268). At
	// floor 100, which gives the same rows up to 172:
	//   opens (BRT)   open for  runs now / baseline (24 h)
	//   1 Dec 10:00   14 h      69 / 172
	//   2 Dec 17:00   3 h       287 / 604
	//   3 Dec 05:00   6 h       212 / 467
	//   3 Dec 21:00   21 h      284 / 730
	//   6 Dec 15:00   10 h      591 / 1,242
	// On arrivals it opens once, 6 Dec 16:00 for 9 h, after the ads were paused on
	// 4 Dec at 18:00 (arrivals 24 h baseline: least 66, median 216, most 276).
	daily: {window: "24h", ratio: 0.5, floor: 100}
	// JourneyArrivedNoRun: `floor` arrivals and no run in `window`, held for
	// `hold`. Since 9 Nov it holds on 14 Nov 13:00, 16 Nov 11:00-12:00 and 4 Dec
	// 08:00-11:00; the first two overlapped a release (12:26-12:56, 11:18-12:00),
	// so a hold of 2 h pages on the 4 Dec window alone and a release's rollout
	// (30 to 120 minutes) pages nothing. On 27 Nov's outage (01:19-10:52, loads
	// and runs both at 0) it does not hold: uptime and the synthetic runs page
	// within 2 to 5 minutes.
	arrived: {window: "12h", floor: 30, hold: "2h"}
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
	let J_app = app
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
	// One budget window for the app's journeys, so the dashboard reads one
	// series per journey.
	window: *"28d" | =~"^[1-9][0-9]*d$"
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
	])
	_refusal: [if len(_violations) == 0 {true}, error(_violations[0])][0]

	// The SLIs, one per journey and kind. `errors` is a PromQL ratio of bad to
	// valid over the range `w`, which each record unifies in; a journey that has
	// never failed has no bad series, and reads 0 rather than no data.
	_slis: [for n, j in J_spec for s in [
		{
			kind:   "availability"
			count:  "sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"good|bad\"}[$W]))"
			budget: (100 - j.slo.availability) / 100
			// `self` here is this one-line struct, not the definition's: it resolves on cue 0.16.1 and 0.18.0 (the definition's own fields are read through the top-level lets above).
			errors: {let W = self, w: string, expr: "(sum(increase(journey_runs_total{journey=\"\(n)\",outcome=\"bad\"}[\(W.w)])) or vector(0)) / sum(increase(journey_runs_total{journey=\"\(n)\",outcome=~\"good|bad\"}[\(W.w)]))"}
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
		let judged = [if s.floor > 1 {" and \(seen)"}, ""][0] {
			alert:    "Journey\(_journeysTitle[s.kind])Burn\(b.name)"
			hours:    b.hours
			journey:  s.journey
			owner:    s.owner
			severity: b.severity
			for:      "2m"
			expr:     "(\(_ratio["\(s.journey)/\(s.kind)/\(b.long)"])) > \(limit) and (\(_ratio["\(s.journey)/\(s.kind)/\(b.short)"])) > \(limit)\(judged)"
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
		// opens it nor closes it (the 3 h run count with a floor opened an incident on
		// 2026-12-06 at 22:42 BRT and closed it at 00:42 on the 7th while no run had
		// come back, PRONTO-3213). A lasting drop closes it after about a week: the low
		// days become the baseline. Short or partial load failures (a page that
		// hangs for 26 minutes) cannot halve a day's sum: the uptime checks and the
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
		// and has every week's data. After the 4 Dec 18:00 pause it paged once, at
		// 21:00 (arrivals held); the 6 Dec drops had arrivals fall with the runs: no page. It keeps the runs
		// baseline and its floor of 200, so it can still close overnight the way the
		// old runs alert did, when the baseline slides under the floor.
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
		// Readers arrived and nobody ran the journey: the page. `arrived.floor`
		// arrivals and no run in `arrived.window`, held `arrived.hold`. No
		// baseline, so nothing slides under a floor and closes it: it closes when
		// a run comes, or when the 12 h of arrivals fall under the floor, even if play
		// is still broken. It pages about 14 h after play breaks (12 h of arrivals to
		// reach the floor of runs read as none, plus the 2 h hold). `increase()` reads a fraction on an idle counter (0.1), so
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
			expr:     "(sum(increase(\(a)[\(w)])) or vector(0)) >= \(_journeysDrop.arrived.floor) and (sum(increase(\(runs)[\(w)])) or vector(0)) < 0.5"
			summary:  "\(n): \(_journeysDrop.arrived.floor) or more readers arrived in the last \(w) and no run finished: readers arrive and cannot play"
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
			// A beacon can be delivered twice: the same session, instant and error.
			errors_once: {
				type:   "dedupe"
				inputs: ["errors_per_session"]
				fields: match: ["session", "t", "kind", "name", "message"]
			}
			errors_clean: {
				type:   "remap"
				inputs: ["errors_once"]
				source: #"""
					name = slice(string(.name) ?? "Error", 0, 60) ?? "Error"
					if !match(name, r'^[A-Za-z0-9_.$]+$') { name = "Error" }
					message = string(.message) ?? ""
					message = replace(message, r'[^\s@]+@[^\s@]+', "<email>")
					message = replace(message, r'(?i)https?://[^\s)]*', "<url>")
					message = replace(message, r'[?#&][^\s?#&=]*=\S*', "")
					message = replace(message, r'[A-Za-z0-9_+/=-]{24,}', "<token>")
					message = replace(message, r'(\+\d{1,3}[\s.\-]?)?\(\d{2,4}\)[\s.\-]?\d[\d\s.\-]{4,}\d', "<number>")
					message = replace(message, r'\d[\d.\-/ ]{6,}\d', "<number>")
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
					frame = replace(frame, r'\d[\d.\-/ ]{6,}\d', "<number>")
					frame = slice(frame, 0, 200) ?? ""
					stack = replace(string(.stack) ?? "", r'(?i)https?://[^/\s)]*', "")
					stack = replace(stack, r'[?#]\S*?(:\d+:\d+\)?)(\n|$)', "${1}${2}")
					stack = replace(stack, r'\?[^\s):]*', "")
					stack = replace(stack, r'\.[0-9a-fA-F]{6,}\.(m?js)', ".${1}")
					stack = replace(stack, r'#[^\s):]*', "")
					stack = replace(stack, r'[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+', "<email>")
					stack = replace(stack, r'(^|[^A-Za-z0-9_-])eyJ[A-Za-z0-9_-]*\.[A-Za-z0-9_.-]*', "${1}<token>")
					stack = replace(stack, r'[A-Za-z0-9_+=-]{24,}', "<token>")
					stack = replace(stack, r'\d[\d.\-/ ]{6,}\d', "<number>")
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
						"bad = .outcome == \"refused\" || .outcome == \"failed\"",
						"base = { \"session\": .session, \"trace\": .trace, \"moment\": m, \"outcome\": .outcome, \"bad\": bad, \"late\": .type == \"refusal\" }",
						"if is_integer(.ms) || is_float(.ms) { base.seconds = to_float!(.ms) / 1000.0 }",
						"out = []"],
					[for k in _mark {
						"if m == \"\(k.moment)\" { out = push(out, merge(base, { \"journey\": \"\(k.journey)\", \"step\": \(k.step), \"started\": \(k.step == 0), \"unstarted\": \(J_spec[k.journey].unstarted), \"closed\": bad || (\(k.last) && .outcome == \"ok\") })) }"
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
					merge_strategies: {journey: "retain", closed: "retain", bad: "retain", outcome: "retain", step: "max", late: "discard", started: "discard", unstarted: "discard"}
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
					if .late == true { abort }
					if .started != true && .unstarted == false { abort }
					.run = if .started != true { "unstarted" } else if .closed != true { "abandoned" } else if .bad == true { "bad" } else { "good" }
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
		type:    "gesture"
		outcome: "ok"
		ms:      40
		...
	}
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
		[for c in [
			{name: "a run from its first moment to its last ok is good", fields: {started: true, closed: true, bad: false}, run: "good"},
			{name: "a run closed by a refused or failed moment is bad", fields: {started: true, closed: true, bad: true}, run: "bad"},
			{name: "a run idle past its window is abandoned", fields: {started: true, closed: false, bad: false}, run: "abandoned"},
			{name: "a run begun past its first moment is unstarted", fields: {started: false, closed: true, bad: false}, run: "unstarted"},
		] {
			name:    c.name
			inputs:  [{insert_at: "ended", type: "log", log_fields: c.fields & {journey: "j", late: false}}]
			outputs: [{extract_from: "ended", conditions: [{type: "vrl", source: ".run == \"\(c.run)\""}]}]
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
		[{
			name:            "a run a late refusal opened is no run"
			inputs:          [{insert_at: "ended", type: "log", log_fields: {journey: "j", late: true, started: false, closed: true, bad: true}}]
			no_outputs_from: ["ended"]
		}, {
			name:            "a run begun past its first moment is no run of a journey that counts no unstarted"
			inputs:          [{insert_at: "ended", type: "log", log_fields: {journey: "j", late: false, started: false, unstarted: false, closed: true, bad: false}}]
			no_outputs_from: ["ended"]
		}, {
			name:    "a run from its first moment is a run of a journey that counts no unstarted"
			inputs:  [{insert_at: "ended", type: "log", log_fields: {journey: "j", late: false, started: true, unstarted: false, closed: true, bad: false}}]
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
					targets: [{refId: "A", expr: "sum by (moment, outcome) (increase(journey_moments_total{\(sel),outcome=~\"refused|failed\"}[1h]))", legendFormat: "{{moment}} {{outcome}}", interval: "1h"}]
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
		"journeys.rules.yaml":          rules
		"journeys.collector.yaml":      collector
		"journeys.collector.test.yaml": collectorTests
		"journeys.dashboard.json":      dashboard
		"journeys.alerts.json":         alertPolicies
	}
}
