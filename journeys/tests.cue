package journeys

import (
	"encoding/json"
	"encoding/yaml"
	"list"
	"strings"
)

_j: #Journeys & {
	app:      "shop"
	gestures: {cart: ["pay", "view"], done: ["confirm"], todo: ["create-todo"]}
	spec: {
		checkout: {owner: "payments", moments: ["cart.view", "cart.pay", "done.confirm"], slo: {availability: 99.9, latency: {percent: 95, under: "250ms"}}}
		first: {owner: "growth", moments: ["todo.create-todo"], slo: availability: 99, idle: "2h"}
	}
}
_rules: {for g in _j.rules.groups {(g.name): g.rules}}
_alert: {for n, rs in _rules for r in rs if r.alert != _|_ {"\(n)/\(r.alert)": r}}

// The workbook's three pairs at 28 days, each long window and its short one
// over the same budget.
// Each a plain ratio of the collector's series, no recording rule between:
// Managed Service for Prometheus evaluates none.
_bad: {w: string, out: "(sum(increase(journey_runs_total{journey=\"checkout\",outcome=~\"bad|late_failed|late_refused\"}[\(w)])) or vector(0)) / sum(increase(journey_runs_total{journey=\"checkout\",outcome=~\"good|bad\"}[\(w)]))"}
// An availability burn judges a ratio only over a run: bad over none is +Inf, which would fire.
_runs1h: "sum(increase(journey_runs_total{journey=\"checkout\",outcome=~\"good|bad\"}[1h]))"
_runs6h: "sum(increase(journey_runs_total{journey=\"checkout\",outcome=~\"good|bad\"}[6h]))"
fastPages: _alert["journey-checkout/JourneyAvailabilityBurnFast"].expr & "(\((_bad & {w: "1h"}).out)) > 13.44 * 0.001 and (\((_bad & {w: "5m"}).out)) > 13.44 * 0.001 and \(_runs1h) > 0"
mediumPages: _alert["journey-checkout/JourneyAvailabilityBurnMedium"].expr & "(\((_bad & {w: "6h"}).out)) > 5.6 * 0.001 and (\((_bad & {w: "30m"}).out)) > 5.6 * 0.001 and \(_runs6h) > 0"
noRecords: [for _, rs in _rules for r in rs if r.record != _|_ {r}] & []
slowTickets: _alert["journey-checkout/JourneyAvailabilityBurnSlow"] & {labels: {severity: "ticket", owner: "payments"}}
// 30 days is the workbook's own 14.4×.
_thirty: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first, window: "30d"}
thirtyFast: strings.Contains([for g in _thirty.rules.groups for r in g.rules if r.alert != _|_ if r.alert == "JourneyAvailabilityBurnFast" {r.expr}][0], "> 14.4 * 0.01") & true

// A journey with no latency target has no latency series; every journey has
// the alert that says it is measuring nothing.
firstAvailabilityOnly: len([for r in _rules["journey-first"] if strings.HasPrefix(r.alert, "JourneyLatency") {r}]) & 0
noData: _alert["journey-first/JourneyNoData"].expr & "(sum(increase(journey_runs_total{journey=\"first\"}[1h])) or vector(0)) == 0"
// A journey readers take rarely waits longer before its silence alerts.
_rare: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first & {quiet: "3d"}}
quietRare: strings.Contains([for a in _rare.alerts if a.alert == "JourneyNoData" {a.expr}][0], "[3d]") & true
// A journey too rare to say has no NoData alert (and no rule for one), its other alerts kept.
_never: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first & {quiet: false}}
quietOffNoAlert: len([for a in _never.alerts if a.alert == "JourneyNoData" {a}]) & 0
quietOffNoRule: len([for g in _never.rules.groups for r in g.rules if r.alert == "JourneyNoData" {r}]) & 0
quietOffBurns: len([for a in _never.alerts if a.alert == "JourneyAvailabilityBurnFast" {a}]) & 1

// Arrivals: the counter a journey names, as the page rules and the ticket read it.
_runs: "journey_runs_total{journey=\"checkout\",outcome=~\"good|bad\"}"
_arr:  "perf_loads_total"
_week: {m: string, w: string, k: string, o: string, out: "label_replace(sum(increase(\(m)[\(w)] offset \(o))), \"week\", \"\(k)\", \"\", \"\")"}
_weeks: {m: string, w: *"24h" | string, out: "\((_week & {"m": m, "w": w, k: "1", o: "7d"}).out) or \((_week & {"m": m, "w": w, k: "2", o: "14d"}).out)"}
_arrWeeks: (_weeks & {m: _arr}).out
_arrDay:   (_weeks & {m: _arr, w: "24h"}).out

// The traffic ticket: a journey's arrivals over the last 24 hours below half of the least
// of the same 24 hours 1 and 2 weeks ago, once that least held 100 (PRONTO-3213). A whole
// day holds the same hours on both sides, so the night neither opens nor closes it. A
// journey that names no `arrivals` has no traffic ticket.
_ticket: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first & {arrivals: _arr}}
_ticketAlert: [for a in _ticket.alerts if a.alert == "JourneyTrafficDrop" {a}][0]
trafficDropTickets: _ticketAlert & {severity: "ticket", owner: "growth", for: "2m", hours: 360}
trafficDropExpr: _ticketAlert.expr & "(sum(increase(perf_loads_total[24h])) or vector(0)) < 0.5 * min(\(_arrDay)) and min(\(_arrDay)) >= 100 and count(\(_arrDay)) == 2"
noArrivalsNoTicket: len([for a in _j.alerts if a.alert == "JourneyTrafficDrop" {a}]) & 0
noArrivalsNoTicketEvenQuiet: len([for a in _never.alerts if a.alert == "JourneyTrafficDrop" {a}]) & 0
// `arrivals` is a metric name with optional `label op "value"` matchers, nothing else: a range or
// arithmetic would export PromQL that fails only in Cloud Monitoring. Tested through the field, so
// a case fails if it goes back to a plain string.
_arrivalsSpec: {owner: "x", moments: ["a.b"], slo: availability: 99}
_arrivalsOk: [for a in ["perf_loads_total", "perf_loads_total{namespace=\"shop\"}", "journey:loads", "x{path=~\"/[a-z]+\"}", "x{path=~\"a{2}\"}", "x{a=\"b\",c!=\"d\"}"] if (#Journey & _arrivalsSpec & {arrivals: a}) != _|_ {a}]
arrivalsAccepted: len(_arrivalsOk) & 6
_arrivalsRefused: [for a in ["perf_loads_total[5m]", "a + b", "sum(perf_loads_total)", "x{app=\"x\"}[1h]", "x{+}", "x{app=}", "x{app=shop}", "x{a=\"b\") or vector(1)}"] if (#Journey & _arrivalsSpec & {arrivals: a}) != _|_ {a}]
arrivalsRefused: len(_arrivalsRefused) & 0
// Cloud Monitoring takes it as a ticket policy that looks back 360 h: evaluated every hour.
trafficDropPolicy: [for p in _ticket.alertPolicies if p.name == "shop-first-trafficdrop" {p}][0] & {severity: "ticket", duration: "0s", interval: "3600s"}
// Each limit has a case on each side of it and the same case with the limit loosened one
// step, so a case that stops pinning its limit fails. A ratio is strict (the case at it does
// not fire), a floor is `>=` (the case at it fires, the one under it does not). The limits
// are the rule's own (`_journeysDrop`).
_daily: [string]: {today: number, weeks: [number, ...number], ratio: *_journeysDrop.daily.ratio | number, floor: *_journeysDrop.daily.floor | number, out: today < ratio*list.Min(weeks) && list.Min(weeks) >= floor}
// The ratio: 49 against half of 100 (50) opens, 50 does not, 50 with the ratio at 0.51 does.
_daily: ratioInside: {today: 49, weeks: [100, 300]}
ratioInside: _daily.ratioInside.out & true
_daily: ratioAt: {today: 50, weeks: [100, 300]}
ratioAt: _daily.ratioAt.out & false
_daily: ratioLoosened: {today: 50, weeks: [100, 300], ratio: 0.51}
ratioLoosened: _daily.ratioLoosened.out & true
// The floor (100, `>=`): a baseline of 100 is judged and fires, 99 is a quiet spell; 99 with the floor at 50 is judged.
_daily: floorAt: {today: 0, weeks: [100, 300]}
floorAt: _daily.floorAt.out & true
_daily: floorUnder: {today: 0, weeks: [99, 300]}
floorUnder: _daily.floorUnder.out & false
_daily: floorLoosened: {today: 0, weeks: [99, 300], floor: 50}
floorLoosened: _daily.floorLoosened.out & true
// The least of the weeks is the baseline: a week that ran twice the usual (600) beside a
// normal one (250) makes 200 no drop.
_daily: inflatedWeekQuiet: {today: 200, weeks: [600, 250]}
inflatedWeekQuiet: _daily.inflatedWeekQuiet.out & false
// A policy's evaluation interval follows its look-back (Cloud Monitoring's tiers):
// the traffic ticket's 360 h every hour, the slow burn's 72 h every 5 minutes, the fast burn's 1 h every minute.
slowPolicyFiveMinutes: _policy["shop-checkout-availabilityburnslow"].interval & "300s"
// The floor is a per-journey field with a default; the page that holds it reads it.
_floored: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first & {arrivals: _arr, dropFloor: 5}}
dropFloorDefault: _j.spec.first.dropFloor & 200
dropFloorSpec: strings.Contains([for a in _floored.alerts if a.alert == "JourneyDropWithArrivals" {a.expr}][0], ">= 5 and count(") & true

// A journey that names its arrivals counter also pages on two things runs alone
// cannot tell from few readers: runs fell while arrivals held, and readers arrived
// and no run finished. One that names none has neither (`first` here).
_withArrivals: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first & {arrivals: _arr}}
_pages: {for a in _withArrivals.alerts {(a.alert): a}}
noArrivalsNoPages: len([for a in _j.alerts if a.alert == "JourneyDropWithArrivals" || a.alert == "JourneyArrivedNoRun" {a}]) & 0
dropWithArrivalsPages: _pages.JourneyDropWithArrivals & {severity: "page", owner: "growth", for: "2m", hours: 360}
arrivedNoRunPages: _pages.JourneyArrivedNoRun & {severity: "page", owner: "growth", for: "2h", hours: 12}
_firstRuns: "journey_runs_total{journey=\"first\",outcome=~\"good|bad\"}"
arrivedNoRunExpr: _pages.JourneyArrivedNoRun.expr & "(sum(increase(perf_loads_total[12h])) or vector(0)) >= 30 and (sum(increase(\(_firstRuns)[12h])) or vector(0)) < 0.5"
// The floor is the app's: 30 unless it sets `arrivedFloor`.
_floorSet: #Journeys & {app: "shop", gestures: _j.gestures, arrivedFloor: 80, spec: first: _j.spec.first & {arrivals: _arr}}
arrivedFloorDefault: _withArrivals.arrivedFloor & 30
arrivedFloorOverride: [for a in _floorSet.alerts if a.alert == "JourneyArrivedNoRun" {a.expr}][0] & "(sum(increase(perf_loads_total[12h])) or vector(0)) >= 80 and (sum(increase(\(_firstRuns)[12h])) or vector(0)) < 0.5"
dropWithArrivalsExpr: _pages.JourneyDropWithArrivals.expr & "(sum(increase(\(_firstRuns)[24h])) or vector(0)) < 0.5 * min(\((_weeks & {m: _firstRuns}).out)) and min(\((_weeks & {m: _firstRuns}).out)) >= 200 and count(\((_weeks & {m: _firstRuns}).out)) == 2 and (sum(increase(perf_loads_total[24h])) or vector(0)) >= 0.5 * min(\(_arrWeeks)) and min(\(_arrWeeks)) >= 10 and count(\(_arrWeeks)) == 2"
// Cloud Monitoring holds a `for` on the 12 h look-back (it holds none past 25 h): the hold is 7200 s, evaluated every minute.
arrivedNoRunPolicy: [for p in _withArrivals.alertPolicies if p.name == "shop-first-arrivednorun"{p}][0] & {severity: "page", duration: "7200s", interval: "60s"}
dropWithArrivalsPolicy: [for p in _withArrivals.alertPolicies if p.name == "shop-first-dropwitharrivals"{p}][0] & {severity: "page", duration: "0s", interval: "3600s"}

// Runs fell while arrivals held. Counts in 3 h: runs now and the two weeks before, arrivals now
// and the two weeks before. The limits are the rule's own, each a field a case can loosen.
_held: [string]: {
	runs: number, runWeeks: [number, ...number], loads: number, loadWeeks: [number, ...number]
	ratio: *_journeysDrop.ratio | number, floor: *200 | number, heldRatio: *_journeysDrop.held.ratio | number, heldFloor: *_journeysDrop.held.floor | number
	out: runs < ratio*list.Min(runWeeks) && list.Min(runWeeks) >= floor && loads >= heldRatio*list.Min(loadWeeks) && list.Min(loadWeeks) >= heldFloor
}
// Runs fell to under half while the arrivals held: the page. Runs and arrivals that fell together are the app's traffic: no page.
_held: runsFellArrivalsHeld: {runs: 100, runWeeks: [400, 600], loads: 40, loadWeeks: [40, 80]}
runsFellArrivalsHeld: _held.runsFellArrivalsHeld.out & true
_held: runsFellArrivalsFell: {runs: 100, runWeeks: [400, 600], loads: 10, loadWeeks: [40, 80]}
runsFellArrivalsFell: _held.runsFellArrivalsFell.out & false
// The runs ratio: 99 against half of 200 fires, 100 does not, 100 with the ratio at 0.51 does.
_held: runsRatioInside: {runs: 99, runWeeks: [200, 300], loads: 20, loadWeeks: [20, 30]}
runsRatioInside: _held.runsRatioInside.out & true
_held: runsRatioAt: {runs: 100, runWeeks: [200, 300], loads: 20, loadWeeks: [20, 30]}
runsRatioAt: _held.runsRatioAt.out & false
_held: runsRatioLoosened: {runs: 100, runWeeks: [200, 300], loads: 20, loadWeeks: [20, 30], ratio: 0.51}
runsRatioLoosened: _held.runsRatioLoosened.out & true
// The runs floor (200): a baseline of 200 is judged, 199 is a quiet spell; 199 with the floor at 150 is judged.
_held: runsFloorAt: {runs: 0, runWeeks: [200, 300], loads: 20, loadWeeks: [20, 30]}
runsFloorAt: _held.runsFloorAt.out & true
_held: runsFloorUnder: {runs: 0, runWeeks: [199, 300], loads: 20, loadWeeks: [20, 30]}
runsFloorUnder: _held.runsFloorUnder.out & false
_held: runsFloorLoosened: {runs: 0, runWeeks: [199, 300], loads: 20, loadWeeks: [20, 30], floor: 150}
runsFloorLoosened: _held.runsFloorLoosened.out & true
// Arrivals held (half): 10 against 20 held, 9 did not; 9 with the ratio at 0.4 held.
_held: heldAt: {runs: 0, runWeeks: [300, 300], loads: 10, loadWeeks: [20, 30]}
heldAt: _held.heldAt.out & true
_held: heldUnder: {runs: 0, runWeeks: [300, 300], loads: 9, loadWeeks: [20, 30]}
heldUnder: _held.heldUnder.out & false
_held: heldLoosened: {runs: 0, runWeeks: [300, 300], loads: 9, loadWeeks: [20, 30], heldRatio: 0.4}
heldLoosened: _held.heldLoosened.out & true
// The arrivals floor (10): a baseline of 10 arrivals is judged, 9 judges nothing; 9 with the floor at 5 is judged.
_held: heldFloorAt: {runs: 0, runWeeks: [300, 300], loads: 5, loadWeeks: [10, 12]}
heldFloorAt: _held.heldFloorAt.out & true
_held: heldFloorUnder: {runs: 0, runWeeks: [300, 300], loads: 5, loadWeeks: [9, 12]}
heldFloorUnder: _held.heldFloorUnder.out & false
_held: heldFloorLoosened: {runs: 0, runWeeks: [300, 300], loads: 5, loadWeeks: [9, 12], heldFloor: 5}
heldFloorLoosened: _held.heldFloorLoosened.out & true

// Readers arrived and no run finished: 30 loads and under half a run in 12 h, held 2 h.
_none: [string]: {loads: number, runs: number, floor: *_journeysDrop.arrived.floor | number, runsUnder: *0.5 | number, out: loads >= floor && runs < runsUnder}
// Plenty of loads and no run holds; the same loads with runs in the window do not hold.
_none: noRunHolds: {loads: 60, runs: 0}
noRunHolds: _none.noRunHolds.out & true
_none: runsInWindow: {loads: 60, runs: 20}
runsInWindow: _none.runsInWindow.out & false
// The arrivals floor (30): 30 loads hold, 29 do not; 29 with the floor at 25 holds.
_none: floorAt: {loads: 30, runs: 0}
floorAt: _none.floorAt.out & true
_none: floorUnder: {loads: 29, runs: 0}
floorUnder: _none.floorUnder.out & false
_none: floorLoosened: {loads: 29, runs: 0, floor: 25}
floorLoosened: _none.floorLoosened.out & true
// "No run" is under half a run (an idle counter's increase() reads a fraction): 0.49 holds, 0.5 does not;
// 0.5 with the limit at 1 holds.
_none: runsAt: {loads: 40, runs: 0.49}
runsAt: _none.runsAt.out & true
_none: runsOver: {loads: 40, runs: 0.5}
runsOver: _none.runsOver.out & false
_none: runsLoosened: {loads: 40, runs: 0.5, runsUnder: 1}
runsLoosened: _none.runsLoosened.out & true
// The hold (2 h) and the 12 h window are the policy's: 7200 s every 60 s (arrivedNoRunPolicy above).
holdIsTwoHours: _journeysDrop.arrived.hold & "2h"
windowIsTwelveHours: _journeysDrop.arrived.window & "12h"

// The latency SLI reads a bucket the collector exports, as either exporter
// spells a boundary.
latencyLe: strings.Contains(_alert["journey-checkout/JourneyLatencyBurnFast"].expr, "le=~\"0[.]25([.]0)?\"") & true
// A whole-second target is one boundary, not the spread's 1 beside its 1.0.
_whole: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first & {slo: latency: {percent: 95, under: "1s"}}}
bucketsOnce: len([for b in _whole.collector.sinks.metrics.buckets if b == 1 {b}]) & 1
seriesKept: _j.collector.sinks.metrics.flush_period_secs & 2419200
// Kept that long, a series is exported without its last-update stamp: Google Managed Prometheus rejects a point stamped over about 25h back, so a quiet journey's series is read at the scrape's time (4392).
noStaleStamp: _j.collector.sinks.metrics.suppress_timestamp & true

// The collector: each moment marks its journey, step and whether it closes the
// run; each journey reduces its own runs, abandoned after its idle.
_k: #Journeys & {
	app:      "shop"
	gestures: {cart: ["view"], todo: ["create-todo"]}
	spec: {
		first: {owner: "growth", moments: ["todo.create-todo"], slo: availability: 99}
		invited: {owner: "growth", moments: ["cart.view", "todo.create-todo"], slo: availability: 99, unstarted: false}
	}
}
_moments: _k.collector.transforms.moments.source
idleDefault: _j.collector.transforms["reduce-checkout"].expire_after_ms & 1800000
idleHours: _j.collector.transforms["reduce-first"].expire_after_ms & 7200000
invalidMovesNothing: _j.collector.transforms["runs-checkout"].condition & ".journey == \"checkout\" && .outcome != \"invalid\""
endedFromEveryJourney: list.SortStrings(_j.collector.transforms.ended.inputs) & ["reduce-checkout", "reduce-first"]

// The host: a seat beside pronto's, the schema in the program's package, the
// app's spec and gestures written once.
_h: #Host & {package: "shop"}
seat: strings.HasPrefix(strings.Split(_h.files["pronto/journeys.cue"].text, "\n")[1], "package prontoproject") & true
seatAfterWriter: strings.Contains(_h.files["pronto/journeys.cue"].text, "\"priority\":2") & true
seatOneStep: strings.Contains(_h.files["pronto/journeys.cue"].text, "journeys derive shop click,dblclick,change,submit,keydown,drop; journeys route /telemetry; use ./pronto/exports.nu; exports of journeys | journeys write") & true
schemaInPackage: strings.Contains(_h.files["journeys_plugin.cue"].text, "\npackage shop\n") & true
seeded: list.SortStrings([for p, f in _h.files if f.seed {p}]) & ["journeys_gestures.cue", "journeys_spec.cue"]
// No X.cue the host writes beside a path X it writes: sayt's lint would vet
// one against the other.
_dirs: {for p, _ in _h.files {(strings.Split(p, "/")[0]): true}}
noVetPairs: [for p, _ in _h.files if strings.HasSuffix(p, ".cue") if _dirs[strings.TrimSuffix(p, ".cue")] != _|_ {p}] & []
collectorHatch: strings.Contains(_h.files["journeys_hatch.cue"].text, "kind: \"container\"") & true
collectorBaked: strings.Contains(_h.files["journeys_hatch.cue"].text, "copy: [{srcs: [\"observability/journeys.collector.yaml\"], dst: \"/etc/vector/vector.yaml\"}]") & true
// The step shipped is the module itself, not the line that uses it.
stepShipped: strings.Contains(_h.files["journeys/journeys.nu"].text, "export def derive [package: string, events: string]") & true
// A batch is the whole request body.
wholeBody: _j.collector.sources.telemetry.framing.method & "bytes"
// `sayt launch@journeys` brings the collector up, server or not.
launchRule: json.Unmarshal(_h.files[".say.json"].text).say.launch.rulemap.journeys & {platform: "journeys"}
merged: [for p, f in _h.files if f.merge != _|_ if f.merge {p}] & [".say.json"]
startKept: _j.collector.transforms["reduce-checkout"].merge_strategies.started & "discard"
// A redelivered batch is the same events: dropped before any moment counts.
deduped: _j.collector.transforms.once & {type: "dedupe", fields: match: ["session", "trace", "type", "outcome"]}
// The SLI reads good and bad alone: unstarted and abandoned runs are counted
// apart.
sliValid: strings.Contains(_rules["journey-checkout"][0].expr, "outcome=~\"good|bad\"") & true
// The reporter: a host-DOM hatch on every screen, posting to the endpoint.
reporterHatch: strings.Contains(_h.files["journeys_hatch.cue"].text, "kind:  \"host-dom\"") & true
reporterEverywhere: strings.Contains(_h.files["journeys_hatch.cue"].text, "code: surface: screens: [!~\"^(\\(strings.Join(_journeysOwnHatches, \"|\")))$\"]: hatches: [\"journeys-telemetry\"]") & true
reporterRequired: strings.Contains(_h.files["journeys_hatch.cue"].text, "_journeysUnreported: [for n, s in code.surface.screens if !list.Contains(s.hatches, \"journeys-telemetry\") {n}] & []") & true
reporterPosts: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "const ENDPOINT = \"/telemetry\";") & true
reporterMounts: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "export default function mount(screen, { signal })") & true
// One session's rate is capped, and what is dropped is counted.
throttled: _j.collector.transforms.per_session & {type: "throttle", key_field: "{{ session }}", threshold: 600, window_secs: 60}
dedupeAfterThrottle: _j.collector.transforms.once.inputs & ["per_session"]
throttleExported: list.Contains(_j.collector.sinks.metrics.inputs, "throttled_named") & true
// The sidecar dates counters by process_start_time_seconds, which Vector does not export.
startExported: list.Contains(_j.collector.sinks.metrics.inputs, "process_start") & true
// The local dashboard: parses, scrapes the collector, loads the rules and the
// dashboard, on the app's network.
_dash: yaml.Unmarshal(_h.files["journeys/dashboard.compose.yaml"].text)
dashboardServices: [for k, _ in _dash.services {k}] & ["victoriametrics", "vmalert", "grafana"]
dashboardScrapes: strings.Contains(_dash.configs.scrape.content, "journeys-collector:9598") & true
dashboardRules: _dash.configs.rules.file & "../observability/journeys.rules.yaml"
dashboardOnAppNetwork: _dash.networks.app & {external: true}
launchUp: json.Unmarshal(_h.files[".say.json"].text).say.launch.rulemap.journeys.cmds[0].do & "use ./journeys/journeys.nu; journeys up"
// A batch goes on a timer too: the terminal's screens change without a
// pagehide, and a dashboard is only live if the events arrive.
reporterFlushesOnTime: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "else timer ??= setTimeout(flush, FLUSH_MS);") & true
// What a page holds as it goes is kept for the tab's next load.
reporterKeepsUnsent: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "sessionStorage.setItem(UNSENT, JSON.stringify([...kept, ...queue]));") & true

// Production: each alert a Cloud Monitoring PromQL policy, named for the app
// and journey, its `for` in seconds, the same expression vmalert reads.
_policy: {for p in _j.alertPolicies {(p.name): p}}
policyPerAlert: len(_j.alertPolicies) & len(_j.alerts)
policyFast: _policy["shop-checkout-availabilityburnfast"] & {
	duration: "120s"
	severity: "page"
	expr:     _alert["journey-checkout/JourneyAvailabilityBurnFast"].expr
	labels: {app: "shop", journey: "checkout"}
}
policyNoData: _policy["shop-first-nodata"].duration & "900s"
policiesOut: _j.out["journeys.alerts.json"] & _j.alertPolicies
// The dashboard: the app's own, a row per journey with its own budget, no
// variable but the datasource.
dashboardUid: _j.dashboard.uid & "journeys-shop"
dashboardRows: [for p in _j.dashboard.panels if p.type == "row" {p.title}] & ["checkout — cart.view → done.confirm (SLO 99.9%)", "first — todo.create-todo → todo.create-todo (SLO 99%)"]
dashboardOnlyDatasource: [for v in _j.dashboard.templating.list {v.name}] & ["datasource"]
_panel: {for p in _j.dashboard.panels {(p.title + "/\(p.gridPos.y)"): p}}
budgetInline: _panel["Error budget left/1"].targets[0].expr & "1 - (\((_bad & {w: "28d"}).out)) / 0.001"
latencyBudget: strings.HasSuffix(_panel["Latency budget left/1"].targets[0].expr, "/ 0.05") & true
noLatencySlo: _panel["Latency budget left/15"].fieldConfig.defaults.noValue & "no latency SLO"
panelIdsUnique: len({for p in _j.dashboard.panels {"\(p.id)": true}}) & len(_j.dashboard.panels)
// A host launch runs the collector too, as a host peer the door reaches, with
// Vector from mise; the alerts and dashboard carry the program's package.
_hatch: _h.files["journeys_hatch.cue"].text
hostPeer: strings.Contains(_hatch, "PRONTO_UPSTREAM_JOURNEYS_COLLECTOR: {peer: \"journeys-collector\", port: \"http\"}") & true
hostCollects: strings.Contains(_hatch, "do:    \"exec nu -c 'use journeys/journeys.nu; journeys collect'\"") & true
hostPorts: strings.Contains(_hatch, "metrics: {port: 9598, env: \"JOURNEYS_METRICS_PORT\"}") & true
appNamed: strings.Contains(_hatch, "journeys: app: \"shop\"") & true
vectorTool: strings.Contains(_h.files["pronto/journeys.cue"].text, "\"github:vectordotdev/vector\":\"0.59.0\"") & true
collectShipped: strings.Contains(_h.files["journeys/journeys.nu"].text, "export def collect []") & true
// The collector's tests run on the host's Vector: no container on a developer's machine.
collectorTestsNative: _j.checks["journeys-collector"] & {verb: "lint", cmds: ["vector test observability/journeys.collector.yaml observability/journeys.collector.test.yaml"]}
// Cloud Monitoring takes no `for` past 25 hours of lookback: the slow burn and
// a long quiet fire on their first holding evaluation.
policySlowNoFor: _policy["shop-checkout-availabilityburnslow"] & {duration: "0s", interval: "300s"}
policyFastEveryMinute: _policy["shop-checkout-availabilityburnfast"].interval & "60s"
policyMediumFor: _policy["shop-checkout-availabilityburnmedium"].duration & "120s"
_rarePolicy: {for p in (_rare & {app: "shop"}).alertPolicies {(p.name): p}}
policyRareNoData: _rarePolicy["shop-first-nodata"].duration & "0s"
// A hatch's own gesture: declared by screen, a moment may name it, and the
// reporter takes it from the screen.
_reported: #Journeys & {app: "shop", gestures: _j.gestures, reported: cart: ["coupon-check"], spec: c: {owner: "payments", moments: ["cart.coupon-check", "cart.pay"], slo: availability: 99}}
reportedMoment: _reported.collector.transforms["reduce-c"].type & "reduce"
reportedKnown: _reported._known.cart & ["pay", "view", "coupon-check"]
reportedOnlyThere: _reported._known.done & ["confirm"]
reporterTakesHatchGestures: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "screen.addEventListener(\"journeys:gesture\"") & true

// A browser error is no moment: it leaves as an ERROR line on stdout that prod-watch reads, after
// its own rate caps (a session's, then one error's across sessions) and the collector's redaction.
errorsLogged: _j.collector.sinks.errors & {type: "console", inputs: ["errors_log"], target: "stdout", encoding: codec: "json"}
errorsCappedPerSession: _j.collector.transforms.errors_per_session & {type: "throttle", key_field: "{{ session }}", threshold: 5, window_secs: 60}
errorsCappedPerError: _j.collector.transforms.errors_per_error & {type: "throttle", key_field: "{{ fingerprint }}", threshold: 20, window_secs: 60}
errorsRedactedBeforeCap: _j.collector.transforms.errors_per_error.inputs & ["errors_clean"]
// An error kept for the next page has no message, so the message is no part of what says two errors are one.
errorsDeduped: _j.collector.transforms.errors_once & {type: "dedupe", fields: match: ["session", "t", "kind", "name"]}
errorsOnlyErrors: _j.collector.transforms.errors_in.condition & ".type == \"error\""
// The reporter sends the name, a trimmed message, the top frame, a few frames, a fixed browser tag and the screen; a page reports a few, once each.
reporterSendsError: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "const event = { type: \"error\", kind, name: nameOf(thrown), message, frame: frames[0] ?? \"\", stack: frames.join(\"\\n\").slice(0, STACK_TEXT), browser: browserOf(), screen: current };") & true
reporterScrubsPath: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "hideCodes(scrubPath(path, maskFile))") & true
reporterSendsNameAlone: strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "if (!detailOn()) {") & strings.Contains(_h.files["shell/hatches/journeys/telemetry.js"].text, "globalThis.__prontoErrorDetail === true") & true

// A journey may count no unstarted runs: each moment says which, and the run
// it reduces to is dropped when it began past the first moment.
_k: #Journeys & {
	app:      "shop"
	gestures: {cart: ["view"], todo: ["create-todo"]}
	spec: {
		first: {owner: "growth", moments: ["todo.create-todo"], slo: availability: 99}
		invited: {owner: "growth", moments: ["cart.view", "todo.create-todo"], slo: availability: 99, unstarted: false}
	}
}
_moments: _k.collector.transforms.moments.source
unstartedCounted: strings.Contains(_moments, "\"journey\": \"first\", \"step\": 0, \"started\": true, \"unstarted\": true,") & true
unstartedDropped: strings.Contains(_moments, "\"journey\": \"invited\", \"step\": 1, \"started\": false, \"unstarted\": false,") & true
unstartedKept: _k.collector.transforms["reduce-invited"].merge_strategies.unstarted & "discard"
unstartedAborts: strings.Contains(_k.collector.transforms.ended.source, "if .started != true && .unstarted == false { abort }") & true
// A moment's tens of milliseconds read as a number: finer buckets below 50 ms.
finerBuckets: _j.collector.sinks.metrics.buckets[0:4] & [0.005, 0.01, 0.025, 0.05]

// A journey's burnFloor gates its burn alerts on the long window's count of what
// each ratio reads (runs for availability, timed moments for latency): a
// journey with a few runs a day must not page on one slow or refused run
// (PRONTO-2961), and one with runs enough still pages. The default (1) leaves
// every expression as it was (fastPages above holds it exactly).
_floored: #Journeys & {app: "shop", gestures: _j.gestures, spec: first: _j.spec.first & {burnFloor: 20, slo: latency: {percent: 95, under: "5s"}}}
_flooredAlert: {for a in _floored.alerts {"\(a.alert)": a.expr}}
flooredFast: strings.HasSuffix(_flooredAlert["JourneyAvailabilityBurnFast"], " and sum(increase(journey_runs_total{journey=\"first\",outcome=~\"good|bad\"}[1h])) >= 20") & true
flooredSlow: strings.HasSuffix(_flooredAlert["JourneyAvailabilityBurnSlow"], " and sum(increase(journey_runs_total{journey=\"first\",outcome=~\"good|bad\"}[3d])) >= 20") & true
flooredLatency: strings.HasSuffix(_flooredAlert["JourneyLatencyBurnMedium"], " and sum(increase(journey_moment_seconds_count{journey=\"first\"}[6h])) >= 20") & true
// The availability floor still counts good and bad runs, while the latency
// floor (flooredLatency above) counts the timed moments (PRONTO-2974).
flooredAvailabilityRuns: strings.HasSuffix(_flooredAlert["JourneyAvailabilityBurnMedium"], " and sum(increase(journey_runs_total{journey=\"first\",outcome=~\"good|bad\"}[6h])) >= 20") & true
unflooredPlain: strings.Contains(_alert["journey-checkout/JourneyLatencyBurnFast"].expr, ">=") & false
// The gate's arithmetic as the operators read it: the ratio over its limit
// pages only with the floor's runs in the window.
_burn: [string]: {bad: number, runs: number, limit: number, floor: number, out: bad/runs > limit && runs >= floor}
// One refused run of one: over the limit, under the floor.
_burn: oneRunQuiet: {bad: 1, runs: 1, limit: 0.0672, floor: 20}
oneRunQuiet: _burn.oneRunQuiet.out & false
// Three of three refused: still no page.
_burn: threeRunsQuiet: {bad: 3, runs: 3, limit: 0.0672, floor: 20}
threeRunsQuiet: _burn.threeRunsQuiet.out & false
// Two in 40 (5%) is under the limit; 4 in 40 (10%) is a real burn above the floor.
_burn: underLimitQuiet: {bad: 2, runs: 40, limit: 0.0672, floor: 20}
underLimitQuiet: _burn.underLimitQuiet.out & false
_burn: realBurnFires: {bad: 4, runs: 40, limit: 0.0672, floor: 20}
realBurnFires: _burn.realBurnFires.out & true

// The collector's own cases, on an app shaped like a game: play-a-game takes one move
// (a form), online-match ends on that same move, `view` is a single moment whose refusals
// stay faults (PRONTO-3231).
_late: #Journeys & {
	app:      "shop"
	gestures: {cart: ["view"], todo: ["create-intent"]}
	spec: {
		"play-a-game": {owner: "growth", moments: ["todo.create-intent"], slo: availability: 99.5, refusals: "player", burnBad: 5}
		"online-match": {owner: "growth", moments: ["cart.view", "todo.create-intent"], slo: availability: 99, unstarted: false, refusals: "player"}
		browse: {owner: "growth", moments: ["cart.view"], slo: availability: 99}
	}
}

// What counts against availability. A journey whose refusals are faults counts a bad run, a failure
// the form reported after it said ok, and a late refusal; one whose refusals are the player's own
// leaves the late refusal out. Neither adds to the denominator (those runs were counted good).
_lateAlert: {for a in _late.alerts {"\(a.journey)/\(a.alert)": a}}
_availNum: {w: string, m: string, j: string, out: "(sum(increase(journey_runs_total{journey=\"\(j)\",outcome=~\"\(m)\"}[\(w)])) or vector(0)) / sum(increase(journey_runs_total{journey=\"\(j)\",outcome=~\"good|bad\"}[\(w)]))"}
lateFaultNumerator: strings.Contains(_lateAlert["browse/JourneyAvailabilityBurnFast"].expr, (_availNum & {w: "1h", m: "bad|late_failed|late_refused", j: "browse"}).out) & true
latePlayerNumerator: strings.Contains(_lateAlert["play-a-game/JourneyAvailabilityBurnFast"].expr, (_availNum & {w: "1h", m: "bad|late_failed", j: "play-a-game"}).out) & true
// burnBad 5 holds the availability burns' long window to five bad runs; the default holds none,
// and the latency burns never read it.
_badFloor: "sum(increase(journey_runs_total{journey=\"play-a-game\",outcome=~\"bad|late_failed\"}[1h])) >= 5"
burnBadFast: strings.HasSuffix(_lateAlert["play-a-game/JourneyAvailabilityBurnFast"].expr, " and \(_badFloor)") & true
burnBadMedium: strings.HasSuffix(_lateAlert["play-a-game/JourneyAvailabilityBurnMedium"].expr, " and \(strings.Replace(_badFloor, "[1h]", "[6h]", 1))") & true
burnBadDefaultNone: len([for k, a in _lateAlert if strings.HasPrefix(k, "browse/") if strings.Contains(a.expr, "late_refused\"}[1h])) >= ") {a}]) & 0
// The refused alerts are for refusals the player owns: play-a-game and online-match, not browse.
refusedAlerts: [for k, a in _lateAlert if strings.HasPrefix(a.alert, "JourneyRefused") {k}] & ["play-a-game/JourneyRefused", "play-a-game/JourneyRefusedDay", "online-match/JourneyRefused", "online-match/JourneyRefusedDay"]
refusedPage: _lateAlert["play-a-game/JourneyRefused"] & {severity: "page", for: "2m", hours: 1, expr: "(sum(increase(journey_runs_total{journey=\"play-a-game\",outcome=~\"refused|late_refused\"}[1h])) or vector(0)) / sum(increase(journey_runs_total{journey=\"play-a-game\",outcome=~\"good|bad|refused\"}[1h])) > 0.8 and sum(increase(journey_runs_total{journey=\"play-a-game\",outcome=~\"good|bad|refused\"}[1h])) >= 20"}
refusedTicket: _lateAlert["play-a-game/JourneyRefusedDay"] & {severity: "ticket", hours: 24, expr: "(sum(increase(journey_runs_total{journey=\"play-a-game\",outcome=~\"refused|late_refused\"}[24h])) or vector(0)) / sum(increase(journey_runs_total{journey=\"play-a-game\",outcome=~\"good|bad|refused\"}[24h])) > 0.5 and sum(increase(journey_runs_total{journey=\"play-a-game\",outcome=~\"good|bad|refused\"}[24h])) >= 10"}

// burnHold wraps the Medium burn alone, as a subquery of its own condition; no hold leaves every
// expression as it was (`_late` has none). The burst it is for, the first opening and the close are in promtool_cases.cue.
// A journey with a latency target (play-a-game here has one): burnBad and burnHold are for failures, not slowness.
_lat: #Journeys & {app: "shop", gestures: _late.gestures, spec: {for n, j in _late.spec {(n): j}, "play-a-game": slo: latency: {percent: 95, under: "1s"}}}
_hold: #Journeys & {app: "shop", gestures: _late.gestures, spec: {for n, j in _lat.spec {(n): j}, "play-a-game": burnHold: "3h"}}
_latAlert: {for a in _lat.alerts {"\(a.journey)/\(a.alert)": a}}
_holdAlert: {for a in _hold.alerts {"\(a.journey)/\(a.alert)": a}}
holdMedium: _holdAlert["play-a-game/JourneyAvailabilityBurnMedium"].expr & "max_over_time((\(_latAlert["play-a-game/JourneyAvailabilityBurnMedium"].expr))[3h:1m])"
holdFastSame: _holdAlert["play-a-game/JourneyAvailabilityBurnFast"].expr & _latAlert["play-a-game/JourneyAvailabilityBurnFast"].expr
holdSlowSame: _holdAlert["play-a-game/JourneyAvailabilityBurnSlow"].expr & _latAlert["play-a-game/JourneyAvailabilityBurnSlow"].expr
holdOtherJourneysSame: [for k, a in _holdAlert if !strings.HasPrefix(k, "play-a-game/") {a.expr}] & [for k, a in _latAlert if !strings.HasPrefix(k, "play-a-game/") {a.expr}]
// Its look-back is the burn's 6 h plus the hold, evaluated every minute with the policy's 2 m duration.
holdPolicy: [for p in _hold.alertPolicies if p.name == "shop-play-a-game-availabilityburnmedium" {p}][0] & {duration: "120s", interval: "60s"}
holdHours: [for a in _hold.alerts if a.journey == "play-a-game" && a.alert == "JourneyAvailabilityBurnMedium" {a.hours}] & [9]
noHoldHours: [for a in _late.alerts if a.journey == "play-a-game" && a.alert == "JourneyAvailabilityBurnMedium" {a.hours}] & [6]
// A hold is whole hours.
holdRefused: len([for h in ["3", "30m", "0h", "3h30m", "-1h"] if (#Journey & {owner: "x", moments: ["a.b"], slo: availability: 99, burnHold: h}) != _|_ {h}]) & 0
// The hold wraps the availability Medium burn alone: the latency Medium burn of the same journey is as without it.
holdLatencyMediumSame: _holdAlert["play-a-game/JourneyLatencyBurnMedium"].expr & _latAlert["play-a-game/JourneyLatencyBurnMedium"].expr
holdLatencyMediumHours: _holdAlert["play-a-game/JourneyLatencyBurnMedium"].hours & 6
// burnBad is for failures too: no latency burn reads it, nor the late failures.
burnBadLatencyAlone: len([for k, a in _latAlert if strings.HasPrefix(k, "play-a-game/JourneyLatency") if strings.Contains(a.expr, "late_failed") || strings.Contains(a.expr, ">= 5") {k}]) & 0
// A hold is at most 18 h: with the 6 h burn that is 24, under the 25 h of a 60 s evaluation with the retest.
holdCapRefused: len([for h in ["19h", "20h", "24h"] if (#Journey & {owner: "x", moments: ["a.b"], slo: availability: 99, burnHold: h}) != _|_ {h}]) & 0
holdCapAccepted: len([for h in ["1h", "18h"] if (#Journey & {owner: "x", moments: ["a.b"], slo: availability: 99, burnHold: h}) != _|_ {h}]) & 2

// The same app where no single-moment journey shares online-match's last moment: a late failure of it with no run
// open opens nothing (the collector's cases for it can then fail on any output; `_late` shares the moment with play-a-game).
_lateMulti: #Journeys & {
	app:      "shop"
	gestures: {cart: ["view"], todo: ["create-intent"]}
	spec: {
		"online-match": {owner: "growth", moments: ["cart.view", "todo.create-intent"], slo: availability: 99, unstarted: false, refusals: "player"}
		browse: {owner: "growth", moments: ["cart.view"], slo: availability: 99}
	}
}

// The door's Caddyfile is read through pronto/layout.nu, which sits beside exports.nu in the app: the step's import is rewritten from the source's path to the app's.
layoutShipped: strings.Contains(_h.files["pronto/layout.nu"].text, "export def caddyfile [") & true
layoutImported: strings.Contains(_h.files["journeys/journeys.nu"].text, "use ../pronto/layout.nu\n") & true
layoutNotSourcePath: !strings.Contains(_h.files["journeys/journeys.nu"].text, "common/layout.nu") & true

// A spec's own check: a moment the app has no gesture for fails `out` itself, with the
// violation's text, so `generate` (which exports `journeys.out`) stops where `cue vet` of
// the spec alone would pass. A good spec exports. `_try` holds the spec in a `let`, so the
// refused instance is read for its violations and its export alone, never vetted itself.
_try: {
	in: _
	let J = #Journeys & in
	violations: J._violations
	outcome:    [if J.out != _|_ {"exported"}, "refused"][0]
	summaries:  [if J.out != _|_ for a in J.alerts if a.alert == "JourneyRefused" {a.summary}]
	reasons:    J._journeysReasons
}
_momentApp: {app: "shop", gestures: {cart: ["pay", "view"], done: ["confirm"]}}
_momentCases: {m: [...string], out: (_try & {in: _momentApp & {spec: checkout: {owner: "payments", moments: m, slo: availability: 99.9}}})}
_momentNoGesture: (_momentCases & {m: ["cart.nope"]}).out
_momentNoScreen: (_momentCases & {m: ["lobby.view"]}).out
_momentRepeated: (_momentCases & {m: ["cart.view", "cart.view"]}).out
_momentGood: (_momentCases & {m: ["cart.view", "cart.pay"]}).out
momentNoGestureMessage: _momentNoGesture.violations & ["journey checkout moment cart.nope names no gesture nope on screen cart; it has pay, view"]
momentNoGestureRefused: _momentNoGesture.outcome & "refused"
momentNoScreenMessage: _momentNoScreen.violations & ["journey checkout moment lobby.view names no screen lobby"]
momentNoScreenRefused: _momentNoScreen.outcome & "refused"
momentRepeatedMessage: _momentRepeated.violations & ["journey checkout repeats a moment"]
momentRepeatedRefused: _momentRepeated.outcome & "refused"
momentGoodNoViolation: _momentGood.violations & []
momentGoodExports: _momentGood.outcome & "exported"

// A journey's `drives`: the machine transitions a moment's gesture sends, checked against
// the app's machines (pronto's reducers, projected). The reducer here is written by hand,
// as `code.state.mecha.reducers.<machine>.reducer` holds it.
_reducer: {
	events: {move: tier: "omnishell", resign: tier: "omnishell", start: tier: "mecha"}
	contracts: {
		yourMove:  {reads: ["x"], reason: "not_your_move"}
		legalMove: {reads: ["x"], reason: "illegal_move"}
		full:      {reads: ["x"]}
	}
	states: {
		waiting: {final: false, on: start: {target: "playing"}}
		playing: {final: false, on: {
			move: {target: "playing", guard: ["yourMove", "legalMove"], requires: [{sql: "true", reason: "guest"}]}
			resign: {target: "finished", guard: ["full"]}
		}}
		finished: {final: true, on: {}}
	}
}
_machine: (#JourneysReducer & {in: _reducer}).out
projectsMove:   (_machine.on.move == {from: ["playing"], to: ["playing"], reasons: ["not_your_move", "illegal_move", "guest"]}) & true
projectsResign: (_machine.on.resign == {from: ["playing"], to: ["finished"], reasons: []}) & true
projectsStart:  (_machine.on.start == {from: ["waiting"], to: ["playing"], reasons: []}) & true
projectsTier:   _machine.events.start & "mecha"
projectsFinal:  _machine.final & ["finished"]
// A target several states share, a reason several guards share: each once, in first appearance.
_dup: (#JourneysReducer & {in: {
	events: go: tier: "omnishell"
	contracts: {a: {reads: [], reason: "r"}, b: {reads: [], reason: "r"}}
	states: {
		s1: {final: false, on: go: {target: "t", guard: ["a", "b"]}}
		s2: {final: false, on: go: {target: "t", guard: ["b"]}}
		t: {final: true, on: {}}
	}
}}).out
projectsDeduped: (_dup.on.go == {from: ["s1", "s2"], to: ["t"], reasons: ["r"]}) & true

_drives: {moments: [...string], d: _, out: (_try & {in: {app: "shop", gestures: {play: ["create-intent", "view"]}, machines: chess_match: _machine, spec: play: {owner: "games", "moments": moments, refusals: "player", drives: d, slo: availability: 99.9}}})}
_driveGood: (_drives & {moments: ["play.create-intent"], d: {"play.create-intent": ["chess_match.move"]}}).out
_driveMachine: (_drives & {moments: ["play.create-intent"], d: {"play.create-intent": ["chess_game.move"]}}).out
_driveEvent: (_drives & {moments: ["play.create-intent"], d: {"play.create-intent": ["chess_match.castle"]}}).out
_driveMecha: (_drives & {moments: ["play.create-intent"], d: {"play.create-intent": ["chess_match.start"]}}).out
_driveMoment: (_drives & {moments: ["play.create-intent"], d: {"play.lobby": ["chess_match.move"]}}).out
_driveQuiet: (_drives & {moments: ["play.create-intent"], d: {"play.create-intent": ["chess_match.resign"]}}).out
_driveNone: (_drives & {moments: ["play.create-intent"], d: {}}).out
driveGoodNoViolation: _driveGood.violations & []
driveGoodExports: _driveGood.outcome & "exported"
// The refused alerts say why the machine refuses; a journey that drives nothing, or a transition that
// gives no reason, reads as before.
driveGoodSummary: strings.Contains(_driveGood.summaries[0], "chess_match.move refuses: not_your_move, illegal_move, guest") & true
driveGoodReasons: (_driveGood.reasons == {play: ["chess_match.move refuses: not_your_move, illegal_move, guest"]}) & true
driveQuietNoReasons: (_driveQuiet.reasons == {}) & true
driveQuietSummary: strings.Contains(_driveQuiet.summaries[0], "refuses") & false
driveNoneSummaryUnchanged: (_driveNone.summaries[0] == _driveQuiet.summaries[0]) & true
driveMachineMessage: _driveMachine.violations & ["journey play drives chess_game.move, which names no machine; the app has chess_match"]
driveMachineRefused: _driveMachine.outcome & "refused"
driveEventMessage: _driveEvent.violations & ["journey play drives chess_match.castle, which is no transition of machine chess_match; it takes move, resign, start"]
driveEventRefused: _driveEvent.outcome & "refused"
driveMechaMessage: _driveMecha.violations & ["journey play drives chess_match.start, whose event is a mecha tier one: no reader's gesture sends it"]
driveMechaRefused: _driveMecha.outcome & "refused"
driveMomentMessage: _driveMoment.violations & ["journey play drives a moment play.lobby that is not one of its moments; it has play.create-intent"]
driveMomentRefused: _driveMoment.outcome & "refused"
// A transition is `<machine>.<event>`: lower snake case, one dot.
driveFormats: [for t in ["Chess.move", "chess_match", "a.b.c", "chess-match.move", "chess_match.move"] if (t & #JourneyTransition) != _|_ {t}] & ["chess_match.move"]
// Machines alone change nothing a journey that drives none exports.
_noMachines: #Journeys & _momentApp & {spec: checkout: {owner: "payments", moments: ["cart.view", "cart.pay"], slo: availability: 99.9}}
_withMachines: #Journeys & _momentApp & {machines: chess_match: _machine, spec: checkout: _noMachines.spec.checkout}
machinesNoDrift: (_withMachines.rules == _noMachines.rules) & true
machinesNoDriftAlerts: (_withMachines.alerts == _noMachines.alerts) & true
noMachinesIsEmpty: (_noMachines.machines == {}) & true
// The host's generated journeys_hatch.cue fills `machines` from the app's reducers.
hostMachines: strings.Contains(_h.files["journeys_hatch.cue"].text, "journeys: machines:") & true
