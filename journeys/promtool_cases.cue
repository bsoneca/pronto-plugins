package journeys

import (
	"list"
	"strings"
)

// What burnHold does to the Medium availability burn, and what the refused and burn alerts read, run
// through the pinned promtool against the alerts as generated (`./saytw --script tools.nu nu
// journeys/promtool_test.nu` exports the rules and the cases below, then runs `promtool test rules`; ci
// runs it with the pinned promtool).
//
// The burst is made up: raw counters every 60 s from minute 0, one run a minute in `good`, and from minute
// 300 to 1200 a burst of 3 failures every 60 minutes in `late_failed` (an intermittent fault: the 6 h
// ratio stays over its limit while the 30 min window clears between bursts). `late_failed` has no sample
// before the first failure, as a counter that has not been seen. Each case asks the alert at every 15th
// minute from 360 to 1665 whether it fires; the expectations are what the expression gave on that data,
// so promtool checks the generated expression against them. promtool's alert fires on the third true
// minute (its `for: 2m`) and clears at once; Cloud Monitoring closes 270 s after the last true minute.
// A sample would be left out (`_burstEdges`) where the condition begins or ends within a minute of it
// (promtool's own evaluation runs one minute ahead of the series' own minutes, and that minute would decide it);
// none does here, so the list is empty.
_burstMinutes: list.Range(0, 1701, 1)
_burstEdges: []
_burstSamples: [for t in list.Range(360, 1666, 15) if !list.Contains(_burstEdges, t) {t}]
_burstLastTrue: 1229
_burstFailures: [for t in _burstMinutes {3 * len([for m in list.Range(300, 1201, 60) if m <= t {m}])}]
_burstSeries: [
	{series: "journey_runs_total{journey=\"play-a-game\",outcome=\"good\"}", values: strings.Join([for t in _burstMinutes {"\(t)"}], " ")},
	{series: "journey_runs_total{journey=\"play-a-game\",outcome=\"late_failed\"}", values: strings.Join([for t in _burstMinutes {if t < 300 {"_"}, if t >= 300 {"\(_burstFailures[t])"}}], " ")},
]
// Does the alert fire at each sample, without a hold and with a 3 h hold.
_burstNone: [false, false, false, false, false, false, false, false, false, false, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, true, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false]
_burstHeld: [false, false, false, false, false, false, false, false, false, false, false, false, false, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, true, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false, false]

// One alert's expected state at each sample.
_expectAt: {
	alert: string, text: string, fires: [...bool]
	out: [for i, t in _burstSamples {
		eval_time: "\(t)m", alertname: alert
		exp_alerts: [if fires[i] {exp_labels: {journey: "play-a-game", owner: "growth", severity: "page"}, exp_annotations: summary: text}]
	}]
}
_mediumSummary: [for a in _lat.alerts if a.journey == "play-a-game" && a.alert == "JourneyAvailabilityBurnMedium" {a.summary}][0]

// Rising edges of a list: how many alerts it opens.
#Openings: {l: [...bool], out: len([for i, x in l if x if i == 0 {i}]) + len([for i, x in l if x if i > 0 if !l[i-1] {i}])}
burstOpeningsNone:  (#Openings & {l: _burstNone}).out
burstOpeningsHeld:  (#Openings & {l: _burstHeld}).out
// One fault is one alert with the hold, and several without it.
burstHeldOne: burstOpeningsHeld & 1
burstNoneSeveral: [if burstOpeningsNone >= 5 {true}] & [true]
// The hold does not delay the first opening: the first sample that fires is the same.
_firstNone: [for i, x in _burstNone if x {_burstSamples[i]}][0]
_firstHeld: [for i, x in _burstHeld if x {_burstSamples[i]}][0]
burstFirstSame: _firstHeld & _firstNone
// It closes within 3 h of the last bad minute: the last sample that fires is no later than that, and the next
// sample, 15 minutes on, would be past 3 h less a sample.
_lastHeld: list.Max([for i, x in _burstHeld if x {_burstSamples[i]}])
burstHeldCloses: [if _lastHeld <= _burstLastTrue + 180 && _lastHeld + 15 > _burstLastTrue + 180 - 15 {true}] & [true]

// The same data to promtool: the rules the Medium burn is in, with and without the hold.
promtoolBurstHeld: {
	rule_files: ["held.rules.yaml"], evaluation_interval: "1m"
	tests: [{interval: "1m", input_series: _burstSeries, alert_rule_test: (_expectAt & {alert: "JourneyAvailabilityBurnMedium", text: _mediumSummary, fires: _burstHeld}).out}]
}
promtoolBurstNone: {
	rule_files: ["none.rules.yaml"], evaluation_interval: "1m"
	tests: [{interval: "1m", input_series: _burstSeries, alert_rule_test: (_expectAt & {alert: "JourneyAvailabilityBurnMedium", text: _mediumSummary, fires: _burstNone}).out}]
}
promtoolHeldRules: _hold.rules
promtoolNoneRules: _lat.rules

// The refused alerts read `late_refused` too, a move refused after the optimistic ok (its run is already in
// `good`, so the denominator holds it). Every move refused late fires JourneyRefused; healthy play does not.
_lateSummary: {for a in _late.alerts {"\(a.journey)/\(a.alert)": a.summary}}
promtoolRefused: {
	rule_files: ["small.rules.yaml"], evaluation_interval: "1m"
	tests: [
		{
			interval: "1m"
			input_series: [
				{series: "journey_runs_total{journey=\"play-a-game\",outcome=\"good\"}", values: "0+1x120"},
				{series: "journey_runs_total{journey=\"play-a-game\",outcome=\"late_refused\"}", values: "0+1x120"},
			]
			alert_rule_test: [{
				eval_time: "100m", alertname: "JourneyRefused"
				exp_alerts: [{exp_labels: {journey: "play-a-game", owner: "growth", severity: "page"}, exp_annotations: summary: _lateSummary["play-a-game/JourneyRefused"]}]
			}]
		},
		{
			interval: "1m"
			input_series: [{series: "journey_runs_total{journey=\"play-a-game\",outcome=\"good\"}", values: "0+1x120"}]
			alert_rule_test: [{eval_time: "100m", alertname: "JourneyRefused", exp_alerts: []}]
		},
	]
}

// An availability burn judges a ratio only over a run: a late failure whose ok was lost is bad over nothing (+Inf),
// which stays quiet; with the runs beside it the same failures fire the Fast burn of a default journey (`browse`).
promtoolNoRun: {
	rule_files: ["small.rules.yaml"], evaluation_interval: "1m"
	tests: [
		{
			interval: "1m"
			input_series: [
				{series: "journey_runs_total{journey=\"browse\",outcome=\"good\"}", values: "5+0x120"},
				{series: "journey_runs_total{journey=\"browse\",outcome=\"late_failed\"}", values: "0+1x120"},
			]
			alert_rule_test: [{eval_time: "100m", alertname: "JourneyAvailabilityBurnFast", exp_alerts: []}]
		},
		{
			interval: "1m"
			input_series: [
				{series: "journey_runs_total{journey=\"browse\",outcome=\"good\"}", values: "0+1x120"},
				{series: "journey_runs_total{journey=\"browse\",outcome=\"late_failed\"}", values: "0+1x120"},
			]
			alert_rule_test: [{
				eval_time: "100m", alertname: "JourneyAvailabilityBurnFast"
				exp_alerts: [{exp_labels: {journey: "browse", owner: "growth", severity: "page"}, exp_annotations: summary: _lateSummary["browse/JourneyAvailabilityBurnFast"]}]
			}]
		},
	]
}
// `increase()` can read a fraction: a late failure over a `good` that grew by less than one in the hour is still a ratio
// over a run (the floor is `> 0`, not `>= 1`), so it fires.
promtoolFraction: {
	rule_files: ["small.rules.yaml"], evaluation_interval: "1m"
	tests: [{
		interval: "1m"
		input_series: [
			{series: "journey_runs_total{journey=\"browse\",outcome=\"good\"}", values: "5+0.001x120"},
			{series: "journey_runs_total{journey=\"browse\",outcome=\"late_failed\"}", values: "0+1x120"},
		]
		alert_rule_test: [{
			eval_time: "100m", alertname: "JourneyAvailabilityBurnFast"
			exp_alerts: [{exp_labels: {journey: "browse", owner: "growth", severity: "page"}, exp_annotations: summary: _lateSummary["browse/JourneyAvailabilityBurnFast"]}]
		}]
	}]
}
promtoolSmallRules: _late.rules
