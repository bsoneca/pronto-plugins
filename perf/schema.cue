// Perf: how a pronto app runs on its readers' devices — frame times, long
// animation frames, interactions, the largest paint, layout shift, WebGL
// contexts lost — measured by a host-DOM hatch on every screen, whatever draws
// it. A game may add what only it knows (draw calls, GPU time, its quality
// tier) as a `pronto:perf` event on its screen. From one spec the plugin
// derives the collector that turns the reports into metrics, the vmalert rules
// that burn each SLO's budget, and a Grafana dashboard by GPU and browser.
//
// This file is written into the app's own package (perf_plugin.cue), so every
// name here is prefixed: it sits beside the program's.
@experiment(aliasv2)

package perf

import (
	"encoding/json"
	"list"
	"math"
	"strconv"
	"strings"
)

// The collector's image, and the same Vector for a host launch and the checks
// (the release that ships a macOS binary).
#PerfVector:        "timberio/vector:0.59.0-alpine"
#PerfVectorVersion: "0.59.0"

#PerfDuration: =~"^[0-9]+(\\.[0-9]+)?(ms|s)$"

// "50ms" → "0.05": a boundary as the collector exports it.
_perfSeconds: {
	in: #PerfDuration
	let s = [
		if strings.HasSuffix(in, "ms") {strconv.ParseFloat(strings.TrimSuffix(in, "ms"), 64) / 1000},
		if !strings.HasSuffix(in, "ms") {strconv.ParseFloat(strings.TrimSuffix(in, "s"), 64)},
	][0]
	value: s
	out:   strconv.FormatFloat(s, 103, -1, 64)
}

// What the reporter measures, each a histogram of its own boundaries: the
// reporter buckets with them, so a report is a few counts, never a frame each.
// The SLOs' boundaries join their metric's spread, so each `le` a rule reads is
// a bucket that exists.
_perfSpread: {
	frame:       [0.008, 0.0167, 0.025, 0.0333, 0.05, 0.1, 0.25]
	gpu:         [0.002, 0.004, 0.008, 0.0167, 0.0333, 0.05, 0.1]
	draws:       [25.0, 50.0, 100.0, 250.0, 500.0, 1000.0, 2000.0, 5000.0]
	interaction: [0.05, 0.1, 0.2, 0.5, 1.0]
	lcp:         [1.0, 2.5, 4.0, 8.0]
	cls:         [0.05, 0.1, 0.25, 0.5]
}
// Each histogram's exported name and the labels it carries. Frames and what a
// game adds are by screen, device class and the game's tier; a page's paint
// and shift by screen and device class.
_perfHistograms: {
	frame:       {name: "perf_frame_seconds", tags: ["screen", "gpu", "browser", "form", "tier"]}
	gpu:         {name: "perf_gpu_seconds", tags: ["screen", "gpu", "browser", "form", "tier"]}
	draws:       {name: "perf_draw_calls", tags: ["screen", "gpu", "browser", "form", "tier"]}
	interaction: {name: "perf_interaction_seconds", tags: ["screen", "gpu", "browser", "form"]}
	lcp:         {name: "perf_lcp_seconds", tags: ["screen", "browser", "form"]}
	cls:         {name: "perf_cls", tags: ["screen", "browser", "form"]}
}
// What a device is reported as: a family, never the renderer string, so a
// label has few values and no device is told apart from its kind.
_perfDims: {
	gpu:     ["apple", "adreno", "mali", "powervr", "intel", "nvidia", "amd", "software", "none", "other"]
	browser: ["chrome", "edge", "firefox", "safari", "samsung", "other"]
	os:      ["android", "ios", "windows", "macos", "linux", "chromeos", "other"]
	form:    ["mobile", "desktop"]
}

_perfBurns: [
	{name: "Fast", long: "1h", short: "5m", hours: 1, spend: 0.02, severity: "page"},
	{name: "Medium", long: "6h", short: "30m", hours: 6, spend: 0.05, severity: "page"},
	{name: "Slow", long: "3d", short: "6h", hours: 72, spend: 0.10, severity: "ticket"},
]
_perfWindows: {
	let all = [for b in _perfBurns for w in [b.short, b.long] {w}]
	[for i, w in all if !list.Contains(list.Slice(all, 0, i), w) {w}]
}
// A first load (the reporter's perf.load): the page's stages, in seconds, and the bytes it fetched by
// then, in megabytes, each a histogram over these boundaries, by whether the browser had been here
// before, its device class, browser and connection. The budget's own boundary joins the seconds'.
_perfLoadSeconds:   [0.5, 1.0, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 20.0, 40.0]
_perfLoadMegabytes: [0.25, 0.5, 1.0, 2.0, 4.0, 8.0, 16.0]
_perfLoadStages:    ["fcp", "menu", "ready", "lcp"]
_perfLoadVisits:    ["first", "returning", "unknown"]
_perfLoadNets:      ["4g", "3g", "2g", "slow-2g", "unknown"]
_perfTitle:         {frames: "Frames", interaction: "Interaction", context: "Context", first_load: "FirstLoad"}

#Perf: {
	let P_days = _days
	let P_buckets = buckets
	let P_firstLoad = firstLoad
	let P_limit = limit
	let P_owner = owner
	let P_sample = sample
	let P_slo = slo
	let P_window = window

	// The fraction of sessions that report, decided once per tab.
	sample: *1 | number & >0 & <=1
	owner:  *"app" | =~"^[a-z][a-z0-9-]*$"
	// One budget window for every SLO.
	window: *"28d" | =~"^[1-9][0-9]*d$"
	// How many reports one session may post per window before the collector
	// drops the rest. A reporter sends a handful each 30 seconds.
	limit: {
		events:  *120 | int & >0
		seconds: *60 | int & >0
	}
	slo: {
		// Percent of the frames drawn under `under`, across every reader.
		frames: *{percent: 95, under: "50ms"} | null | {
			percent!: number & >0 & <100
			under!:   #PerfDuration
		}
		// Percent of the interactions answered under `under` (INP's measure).
		interaction: *{percent: 75, under: "200ms"} | null | {
			percent!: number & >0 & <100
			under!:   #PerfDuration
		}
		// Percent of sessions that lose no WebGL context: a lost one is a
		// blank game, and Chrome blocks WebGL for a page that loses too many.
		context: *{percent: 99.5} | null | {
			percent!: number & >0 & <100
		}
	}

	// A budget for the first load: `percent` of the first visits, on `form` devices over `net`
	// connections, reach `stage` within `under`; a release that breaks it alerts. None by default.
	firstLoad: *null | {
		stage:   *"menu" | "fcp" | "ready" | "lcp"
		percent: *75 | number & >0 & <100
		under!:  #PerfDuration
		form:    *"mobile" | "desktop"
		net:     *"4g" | "3g" | "2g" | "slow-2g"
		// Fewer first visits than this in the window is no verdict.
		min: *20 | int & >0
	}

	_days:         strconv.Atoi(strings.TrimSuffix(P_window, "d"))
	// The budget window's own ratio is read only by the dashboard's budget panels and scans the whole window: a group of its own, every 4m,
	// keeps it out of the burn alerts' 30s cycle.
	_windowOnly: [if !list.Contains(_perfWindows, P_window) {P_window}]

	// Each histogram's boundaries, the SLO's own among them, ascending.
	buckets: {
		for k, spread in _perfSpread {
			let target = [
				if k == "frame" && P_slo.frames != null {[(_perfSeconds & {in: P_slo.frames.under}).value]},
				if k == "interaction" && P_slo.interaction != null {[(_perfSeconds & {in: P_slo.interaction.under}).value]},
				[],
			][0]
			(k): list.Sort(list.Concat([[for b in spread if !list.Contains(target, b) {b}], target]), list.Ascending)
		}
	}
	// A first load's seconds, the budget's boundary among them, ascending.
	loadSeconds: list.Sort(list.Concat([
		[if P_firstLoad == null for b in _perfLoadSeconds {b}],
		[if P_firstLoad != null for b in _perfLoadSeconds if b != (_perfSeconds & {in: P_firstLoad.under}).value {b}],
		[if P_firstLoad != null {(_perfSeconds & {in: P_firstLoad.under}).value}],
	]), list.Ascending)
	_loadLes: {
		seconds:   list.Concat([[for b in loadSeconds {strconv.FormatFloat(b, 103, -1, 64)}], ["+Inf"]])
		megabytes: list.Concat([[for b in _perfLoadMegabytes {strconv.FormatFloat(b, 103, -1, 64)}], ["+Inf"]])
	}
	// The same, as the `le` labels the collector writes.
	_les: {for k, bs in buckets {(k): list.Concat([[for b in bs {strconv.FormatFloat(b, 103, -1, 64)}], ["+Inf"]])}}

	// The SLIs: a PromQL ratio of bad to all over the range `w`.
	_slis: list.Concat([
		[if P_slo.frames != null {
			let le = strings.Replace((_perfSeconds & {in: P_slo.frames.under}).out, ".", "[.]", -1) + "([.]0)?"
			kind:   "frames"
			budget: (100 - P_slo.frames.percent) / 100
			// `self` here is this one-line struct, not the definition's: it resolves on cue 0.16.1 and 0.18.0 (the definition's own fields are read through the top-level lets above).
			errors: {let W = self, w: string, expr: "1 - sum(increase(perf_frame_seconds_bucket{le=~\"\(le)\"}[\(W.w)])) / sum(increase(perf_frame_seconds_count[\(W.w)]))"}
		}],
		[if P_slo.interaction != null {
			let le = strings.Replace((_perfSeconds & {in: P_slo.interaction.under}).out, ".", "[.]", -1) + "([.]0)?"
			kind:   "interaction"
			budget: (100 - P_slo.interaction.percent) / 100
			// `self` here is this one-line struct, not the definition's: it resolves on cue 0.16.1 and 0.18.0 (the definition's own fields are read through the top-level lets above).
			errors: {let W = self, w: string, expr: "1 - sum(increase(perf_interaction_seconds_bucket{le=~\"\(le)\"}[\(W.w)])) / sum(increase(perf_interaction_seconds_count[\(W.w)]))"}
		}],
		[if P_slo.context != null {
			kind:   "context"
			budget: (100 - P_slo.context.percent) / 100
			// Losses per session: a session that loses twice spends twice.
			// `self` here is this one-line struct, not the definition's: it resolves on cue 0.16.1 and 0.18.0 (the definition's own fields are read through the top-level lets above).
			errors: {let W = self, w: string, expr: "(sum(increase(perf_webgl_context_lost_total[\(W.w)])) or vector(0)) / sum(increase(perf_sessions_total[\(W.w)]))"}
		}],
	])

	rules: groups: [{
		name:     "perf"
		interval: "30s"
		rules: list.Concat([
			[for s in _slis {
				record: "perf:\(s.kind)_budget"
				expr:   "vector(\(s.budget))"
				labels: slo: s.kind
			}],
			[for s in _slis for w in _perfWindows {
				record: "perf:\(s.kind)_errors:ratio_rate\(w)"
				expr:   (s.errors & {"w": w}).expr
				labels: slo: s.kind
			}],
			[for s in _slis for b in _perfBurns
			let factor = strconv.FormatFloat(math.Round(b.spend*_days*24/b.hours*1000)/1000, 103, -1, 64) {
				alert:  "Perf\(_perfTitle[s.kind])Burn\(b.name)"
				expr:   "perf:\(s.kind)_errors:ratio_rate\(b.long) > \(factor) * \(s.budget) and perf:\(s.kind)_errors:ratio_rate\(b.short) > \(factor) * \(s.budget)"
				for:    "2m"
				labels: {slo: s.kind, owner: P_owner, severity: b.severity}
				annotations: summary: "\(s.kind) is spending its budget at \(factor)× (\(strconv.FormatFloat(b.spend*100, 103, -1, 64))% of \(P_window) in \(b.long))"
			}],
			// The first load's budget, if the app set one: the share of first visits on the
			// device and connection that reach the stage within it, over six hours, with
			// enough visits to say.
			[if P_firstLoad != null {
				let sel = "stage=\"\(P_firstLoad.stage)\",visit=\"first\",form=\"\(P_firstLoad.form)\",net=\"\(P_firstLoad.net)\""
				let le = strings.Replace((_perfSeconds & {in: P_firstLoad.under}).out, ".", "[.]", -1) + "([.]0)?"
				alert:  "PerfFirstLoadOverBudget"
				expr:   "(sum(increase(perf_first_load_seconds_bucket{\(sel),le=~\"\(le)\"}[6h])) / sum(increase(perf_first_load_seconds_count{\(sel)}[6h])) < \(P_firstLoad.percent/100)) and sum(increase(perf_first_load_seconds_count{\(sel)}[6h])) >= \(P_firstLoad.min)"
				for:    "30m"
				labels: {owner: P_owner, severity: "ticket"}
				annotations: summary: "fewer than \(P_firstLoad.percent)% of first visits on \(P_firstLoad.form) over \(P_firstLoad.net) reach \(P_firstLoad.stage) within \(P_firstLoad.under)"
			}],
			// No session reported reads as no data, never as healthy: a
			// collector down, or a release with nowhere to post, say so here.
			[{
				alert:  "PerfNoData"
				expr:   "(sum(increase(perf_sessions_total[6h])) or vector(0)) == 0"
				for:    "15m"
				labels: {owner: P_owner, severity: "ticket"}
				annotations: summary: "no session has reported for six hours: the perf SLOs are measuring nothing"
			}],
		])
	}, for w in _windowOnly if len(_slis) > 0 {
		name:     "perf-window"
		interval: "4m"
		rules: [for s in _slis {
			record: "perf:\(s.kind)_errors:ratio_rate\(w)"
			expr:   (s.errors & {"w": w}).expr
			labels: slo: s.kind
		}]
	}]

	// The collector: Vector, reading the reporter's batches and writing each
	// report as the counters it adds to. A report is validated field by field:
	// a label is one of its few values or none, a count a bounded integer, and
	// anything else is dropped rather than exported.
	let _dimsVrl = strings.Join([for d, vs in _perfDims {
		"d.\(d) = if includes(\(json.Marshal(vs)), .\(d)) { string!(.\(d)) } else { \"other\" }"
	}], "\n")
	let _histVrl = strings.Join([for k, h in _perfHistograms {
		"""
			if .metric == "\(k)" {
				les = \(json.Marshal(_les[k]))
				tags = {\(strings.Join([for t in h.tags {"\"\(t)\": d.\(t)"}], ", "))}
				if length(counts) != length(les) { abort }
				acc = 0
				for_each(les) -> |i, le| {
					c = get(counts, [i]) ?? 0
					c = if is_integer(c) { int!(c) } else { 0 }
					if c < 0 || c > 1000000 { c = 0 }
					acc = acc + c
					out = push(out, {"name": "\(h.name)_bucket", "kind": "incremental", "tags": merge(tags, {"le": le}), "counter": {"value": to_float(acc)}})
				}
				out = push(out, {"name": "\(h.name)_count", "kind": "incremental", "tags": tags, "counter": {"value": to_float(acc)}})
				out = push(out, {"name": "\(h.name)_sum", "kind": "incremental", "tags": tags, "counter": {"value": sum}})
			}
			"""
	}], "\n")
	let _loadVrl = """
		visit = if includes(\(json.Marshal(_perfLoadVisits)), .visit) { string!(.visit) } else { "unknown" }
		net = if includes(\(json.Marshal(_perfLoadNets)), .net) { string!(.net) } else { "unknown" }
		tags = {"visit": visit, "form": d.form, "browser": d.browser, "net": net}
		out = push(out, merge(one, {"name": "perf_loads_total", "tags": tags}))
		les = \(json.Marshal(_loadLes.seconds))
		for_each(\(json.Marshal(_perfLoadStages)))  -> |_i, stage| {
			v = get(., [stage]) ?? null
			if is_integer(v) || is_float(v) {
				x = to_float(v) ?? -1.0
				if x >= 0.0 && x <= 600.0 {
					stage_tags = merge(tags, {"stage": stage})
					for_each(les) -> |_j, le| {
						bound = if le == "+Inf" { 1000000.0 } else { to_float(le) ?? 0.0 }
						if x <= bound {
							out = push(out, {"name": "perf_first_load_seconds_bucket", "kind": "incremental", "tags": merge(stage_tags, {"le": le}), "counter": {"value": 1.0}})
						}
					}
					out = push(out, {"name": "perf_first_load_seconds_count", "kind": "incremental", "tags": stage_tags, "counter": {"value": 1.0}})
					out = push(out, {"name": "perf_first_load_seconds_sum", "kind": "incremental", "tags": stage_tags, "counter": {"value": x}})
				}
			}
		}
		mb = get(., ["mb"]) ?? null
		if is_integer(mb) || is_float(mb) {
			y = to_float(mb) ?? -1.0
			if y >= 0.0 && y <= 10000.0 {
				mles = \(json.Marshal(_loadLes.megabytes))
				for_each(mles) -> |_k, le| {
					bound = if le == "+Inf" { 1000000.0 } else { to_float(le) ?? 0.0 }
					if y <= bound {
						out = push(out, {"name": "perf_first_load_megabytes_bucket", "kind": "incremental", "tags": merge(tags, {"le": le}), "counter": {"value": 1.0}})
					}
				}
				out = push(out, {"name": "perf_first_load_megabytes_count", "kind": "incremental", "tags": tags, "counter": {"value": 1.0}})
				out = push(out, {"name": "perf_first_load_megabytes_sum", "kind": "incremental", "tags": tags, "counter": {"value": y}})
			}
		}
		"""
	collector: {
		sources: perf: {
			type:    "http_server"
			address: "0.0.0.0:8687"
			path:    "/perf"
			method:  "POST"
			framing: method: "bytes"
			decoding: codec: "bytes"
		}
		transforms: {
			// A batch is a JSON array; an array at the root is one event each.
			events: {
				type:   "remap"
				inputs: ["perf"]
				source: ". = parse_json!(string!(.message))"
			}
			per_session: {
				type:        "throttle"
				inputs:      ["events"]
				key_field:   "{{ session }}"
				threshold:   P_limit.events
				window_secs: P_limit.seconds
			}
			// A beacon can be delivered twice; each report carries an id of its own.
			once: {
				type:   "dedupe"
				inputs: ["per_session"]
				fields: match: ["session", "id"]
			}
			// Each report, as the counter events it adds to.
			reports: {
				type:          "remap"
				inputs:        ["once"]
				drop_on_abort: true
				source: """
					d = {}
					\(_dimsVrl)
					d.screen = if is_string(.screen) && match(string!(.screen), r'^[a-z][a-z0-9_-]{0,31}$') { string!(.screen) } else { "other" }
					d.tier = if is_string(.tier) && match(string!(.tier), r'^[a-z0-9-]{1,16}$') { string!(.tier) } else { "none" }
					out = []
					one = {"kind": "incremental", "counter": {"value": 1.0}}
					if .type == "perf.device" {
						out = push(out, merge(one, {"name": "perf_sessions_total", "tags": {"gpu": d.gpu, "browser": d.browser, "os": d.os, "form": d.form}}))
					} else if .type == "perf.context" {
						name = if .event == "restored" { "perf_webgl_context_restored_total" } else { "perf_webgl_context_lost_total" }
						out = push(out, merge(one, {"name": name, "tags": {"gpu": d.gpu, "browser": d.browser, "os": d.os, "screen": d.screen}}))
					} else if .type == "perf.long" {
						n = if is_integer(.count) { to_float!(.count) } else { 0.0 }
						if n <= 0 || n > 100000 { abort }
						out = push(out, {"name": "perf_long_frames_total", "kind": "incremental", "tags": {"screen": d.screen, "gpu": d.gpu, "browser": d.browser, "form": d.form, "tier": d.tier}, "counter": {"value": n}})
					} else if .type == "perf.loaf" {
						source = if is_string(.source) && match(string!(.source), r'^(shell|other|render|hatch-[a-z0-9_-]{1,32})$') { string!(.source) } else { "other" }
						n = if is_integer(.count) { to_float!(.count) } else { 0.0 }
						if n <= 0 || n > 100000 { abort }
						ms = if is_integer(.ms) || is_float(.ms) { to_float!(.ms) } else { -1.0 }
						if ms < 0 || ms > 3600000 { abort }
						tags = {"screen": d.screen, "source": source, "browser": d.browser, "form": d.form}
						out = push(out, {"name": "perf_loaf_total", "kind": "incremental", "tags": tags, "counter": {"value": n}})
						out = push(out, {"name": "perf_loaf_blocking_seconds_total", "kind": "incremental", "tags": tags, "counter": {"value": ms / 1000.0}})
					} else if .type == "perf.load" {
						\(_loadVrl)
					} else if .type == "perf.hist" {
						counts = if is_array(.counts) { array!(.counts) } else { abort }
						sum = if is_integer(.sum) || is_float(.sum) { to_float!(.sum) } else { -1.0 }
						if sum < 0 || sum > 100000000 { abort }
					\(strings.Replace(_histVrl, "\n", "\n\t", -1))
					}
					if length(out) == 0 { abort }
					. = out
					"""
			}
			counters: {
				type:        "log_to_metric"
				inputs:      ["reports"]
				all_metrics: true
				metrics:     []
			}
			// The throttle's own count of what it dropped.
			throttled: {
				type:      "filter"
				inputs:    ["collector"]
				condition: ".name == \"component_discarded_events_total\" && .tags.component_id == \"per_session\""
			}
			throttled_named: {
				type:   "remap"
				inputs: ["throttled"]
				source: ".name = \"perf_reports_throttled_total\"\ndel(.namespace)\n.tags = {}"
			}
			// The process's start, once, as process_start_time_seconds: the gauge
			// Managed Prometheus' sidecar reads to date each counter's start, or it
			// warns on every scrape. Vector exports none; the Lua hook takes the
			// clock when the process starts and rewrites the uptime heartbeat to it.
			uptime: {
				type:      "filter"
				inputs:    ["collector"]
				condition: ".name == \"uptime_seconds\""
			}
			process_start: {
				type:    "lua"
				version: "2"
				inputs:  ["uptime"]
				hooks:   {init: "init", process: "process"}
				source:  "function init() started = os.time() end\nfunction process(event, emit)\n  event.metric.name = \"process_start_time_seconds\"\n  event.metric.namespace = nil\n  event.metric.tags = nil\n  event.metric.gauge.value = started\n  emit(event)\nend"
			}
		}
		sources: collector: {
			type:                 "internal_metrics"
			scrape_interval_secs: 15
		}
		sinks: metrics: {
			type:    "prometheus_exporter"
			inputs:  ["counters", "throttled_named", "process_start"]
			address: "0.0.0.0:9599"
			// A quiet series stays exported across the budget window, so a
			// burn reads it rather than a gap.
			flush_period_secs: P_days * 86400
			// Without its last-update stamp: Vector stamps each sample with
			// the series' last update, and Google Managed Prometheus drops a
			// point stamped over about 25h back (4392), so a kept series is
			// read at the scrape's time instead.
			suppress_timestamp: true
		}
	}

	// The collector's unit tests, run by `vector test` beside it.
	_report: {
		session: "s"
		id:      "r"
		gpu:     *"mali" | string
		browser: "chrome"
		os:      "android"
		form:    "mobile"
		screen:  "play"
		...
	}
	_frameCounts: [for i, _ in _les.frame {[if i == 0 {3}, 1][0]}]
	collectorTests: tests: [{
		name:   "a frame histogram is cumulative, ending at its count"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.hist", metric: "frame", tier: "high", counts: _frameCounts, sum: 0.5}}]
		outputs: [{
			extract_from: "reports"
			conditions: [{type: "vrl", source: """
				.name == "perf_frame_seconds_bucket" && .tags.le == "+Inf" && .counter.value == \(len(_les.frame)+2).0 && .tags.gpu == "mali" && .tags.tier == "high" && .tags.screen == "play"
				"""}]
		}]
	}, {
		name:            "a histogram with the wrong number of buckets is dropped"
		inputs:          [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.hist", metric: "frame", counts: [1, 2], sum: 0.1}}]
		no_outputs_from: ["reports"]
	}, {
		name:   "a frame histogram's first bucket holds its own count alone"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.hist", metric: "frame", counts: _frameCounts, sum: 0.5}}]
		outputs: [{
			extract_from: "reports"
			conditions:   [{type: "vrl", source: ".name == \"perf_frame_seconds_bucket\" && .tags.le == \"0.008\" && .counter.value == 3.0 && .tags.tier == \"none\""}]
		}]
	}, {
		name:   "a device is a session, its labels only the families allowed"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.device", gpu: "PowerVR D-Series DXT-48-1536"}}]
		outputs: [{
			extract_from: "reports"
			conditions:   [{type: "vrl", source: ".name == \"perf_sessions_total\" && .tags.gpu == \"other\" && .tags.os == \"android\""}]
		}]
	}, {
		name:   "a lost context is counted by its GPU family"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.context", event: "lost", gpu: "powervr"}}]
		outputs: [{
			extract_from: "reports"
			conditions:   [{type: "vrl", source: ".name == \"perf_webgl_context_lost_total\" && .tags.gpu == \"powervr\" && .counter.value == 1.0"}]
		}]
	}, {
		name:   "long animation frames are counted and their blocking time summed by source"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.loaf", source: "hatch-battle", count: 4, ms: 250}}]
		outputs: [{
			extract_from: "reports"
			conditions:   [{type: "vrl", source: ".name == \"perf_loaf_blocking_seconds_total\" && .tags.source == \"hatch-battle\" && .counter.value == 0.25"}]
		}]
	}, {
		name:   "a source that is no hatch's or the shell's is other"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.loaf", source: "https://elsewhere.example/x.js", count: 1, ms: 60}}]
		outputs: [{
			extract_from: "reports"
			conditions:   [{type: "vrl", source: ".tags.source == \"other\""}]
		}]
	}, {
		name:   "the process's start is exported as process_start_time_seconds, untagged"
		inputs: [{insert_at: "uptime", type: "metric", metric: {name: "uptime_seconds", namespace: "vector", kind: "absolute", gauge: value: 7.0}}]
		outputs: [{
			extract_from: "process_start"
			conditions: [{type: "vrl", source: """
				.name == "process_start_time_seconds" && .type == "gauge" && .kind == "absolute" && !exists(.namespace) && (.tags == null || .tags == {})
				"""}]
		}]
	}, {
		name:   "a first load is counted by visit, device and connection, each stage a cumulative histogram of seconds"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.load", visit: "first", net: "4g", fcp: 0.9, menu: 3.2, ready: 7.5, lcp: 2.1, mb: 1.3}}]
		outputs: [{
			extract_from: "reports"
			conditions: [{type: "vrl", source: """
				.name == "perf_first_load_seconds_bucket" && .tags.stage == "menu" && .tags.visit == "first" && .tags.net == "4g" && .tags.form == "mobile" && .tags.le == "4" && .counter.value == 1.0
				"""}]
		}]
	}, {
		name:   "a first load with no stage still counts the load"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.load", visit: "returning", net: "3g"}}]
		outputs: [{
			extract_from: "reports"
			conditions: [{type: "vrl", source: """
				.name == "perf_loads_total" && .tags.visit == "returning" && .tags.net == "3g" && .counter.value == 1.0
				"""}]
		}]
	}, {
		name:   "a visit or connection that is not one of the few is unknown, a stage out of range is dropped"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.load", visit: "Mozilla/5.0", net: "wifi", menu: 99999}}]
		outputs: [{
			extract_from: "reports"
			conditions: [{type: "vrl", source: """
				.name == "perf_loads_total" && .tags.visit == "unknown" && .tags.net == "unknown"
				"""}]
		}]
	}, {
		name:   "the bytes a first load fetched are a histogram of megabytes"
		inputs: [{insert_at: "reports", type: "log", log_fields: _report & {type: "perf.load", visit: "first", net: "4g", mb: 1.3}}]
		outputs: [{
			extract_from: "reports"
			conditions: [{type: "vrl", source: """
				.name == "perf_first_load_megabytes_bucket" && .tags.le == "2" && .counter.value == 1.0
				"""}]
		}]
	}, {
		name:            "an unknown report is dropped"
		inputs:          [{insert_at: "reports", type: "log", log_fields: _report & {type: "gesture"}}]
		no_outputs_from: ["reports"]
	}]

	// One dashboard, broken down by GPU family and browser.
	dashboard: {
		uid:           "pronto-perf"
		title:         "Performance"
		schemaVersion: 39
		time:          {from: "now-24h", to: "now"}
		refresh:       "30s"
		let ds = {type: "prometheus", uid: "${datasource}"}
		templating: list: [{
			name:  "datasource"
			type:  "datasource"
			query: "prometheus"
		}, {
			name:       "screen"
			type:       "query"
			datasource: ds
			query:      "label_values(perf_frame_seconds_count, screen)"
			multi:      true
			includeAll: true
			current:    {text: "All", value: "$__all"}
		}]
		let budgetSteps = {mode: "absolute", steps: [{color: "text", value: null}, {color: "red", value: -1e9}, {color: "orange", value: 0.2}, {color: "green", value: 0.5}]}
		let sel = "screen=~\"$screen\""
		let q = {
			p:      string
			by:     string
			metric: string
			expr:   "histogram_quantile(\(p), sum by (\(by), le) (rate(\(metric)_bucket{\(sel)}[$__rate_interval])))"
		}
		let fl = {stage: string, visit: string, p: string, by: string, expr: "histogram_quantile(\(p), sum by (\(by), le) (increase(perf_first_load_seconds_bucket{stage=\"\(stage)\",visit=\"\(visit)\"}[$__rate_interval])))"}
		panels: list.Concat([
			[for i, s in _slis {
				id:         1 + i
				type:       "stat"
				title:      "\(_perfTitle[s.kind]) budget left (\(P_window))"
				datasource: ds
				gridPos:    {x: i * 6, y: 0, w: 6, h: 4}
				fieldConfig: defaults: {unit: "percentunit", min: 0, max: 1, thresholds: budgetSteps}
				targets: [{refId: "A", expr: "1 - perf:\(s.kind)_errors:ratio_rate\(P_window) / on(slo) perf:\(s.kind)_budget"}]
			}],
			[{
				id:         10
				type:       "stat"
				title:      "Sessions"
				datasource: ds
				gridPos:    {x: 18, y: 0, w: 6, h: 4}
				targets:    [{refId: "A", expr: "sum(increase(perf_sessions_total[$__range]))"}]
			}, {
				id:         11
				type:       "timeseries"
				title:      "Frame time p95 by GPU"
				datasource: ds
				gridPos:    {x: 0, y: 4, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: (q & {p: "0.95", by: "gpu", metric: "perf_frame_seconds"}).expr, legendFormat: "{{gpu}}"}]
			}, {
				id:         12
				type:       "timeseries"
				title:      "Frame time p95 by browser"
				datasource: ds
				gridPos:    {x: 12, y: 4, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: (q & {p: "0.95", by: "browser", metric: "perf_frame_seconds"}).expr, legendFormat: "{{browser}}"}]
			}, {
				id:         13
				type:       "bargauge"
				title:      "Long frames per minute by GPU"
				datasource: ds
				gridPos:    {x: 0, y: 12, w: 8, h: 8}
				targets:    [{refId: "A", expr: "sum by (gpu) (rate(perf_long_frames_total{\(sel)}[$__range])) * 60", legendFormat: "{{gpu}}"}]
			}, {
				id:         14
				type:       "bargauge"
				title:      "WebGL contexts lost per session"
				datasource: ds
				gridPos:    {x: 8, y: 12, w: 8, h: 8}
				fieldConfig: defaults: unit: "percentunit"
				targets: [{refId: "A", expr: "sum by (gpu, browser) (increase(perf_webgl_context_lost_total[$__range])) / ignoring(gpu, browser) group_left sum(increase(perf_sessions_total[$__range]))", legendFormat: "{{gpu}} · {{browser}}"}]
			}, {
				id:         15
				type:       "bargauge"
				title:      "Main-thread blocking by source (long animation frames)"
				datasource: ds
				gridPos:    {x: 16, y: 12, w: 8, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: "sum by (source) (increase(perf_loaf_blocking_seconds_total{\(sel)}[$__range]))", legendFormat: "{{source}}"}]
			}, {
				id:         16
				type:       "timeseries"
				title:      "Draw calls p95 by tier"
				datasource: ds
				gridPos:    {x: 0, y: 20, w: 12, h: 8}
				targets:    [{refId: "A", expr: (q & {p: "0.95", by: "tier", metric: "perf_draw_calls"}).expr, legendFormat: "{{tier}}"}]
			}, {
				id:         17
				type:       "timeseries"
				title:      "GPU time p95 by GPU (games that measure it)"
				datasource: ds
				gridPos:    {x: 12, y: 20, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: (q & {p: "0.95", by: "gpu", metric: "perf_gpu_seconds"}).expr, legendFormat: "{{gpu}}"}]
			}, {
				id:         18
				type:       "stat"
				title:      "Interaction p75 (INP)"
				datasource: ds
				gridPos:    {x: 0, y: 28, w: 8, h: 4}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: "histogram_quantile(0.75, sum by (le) (increase(perf_interaction_seconds_bucket{\(sel)}[$__range])))"}]
			}, {
				id:         19
				type:       "stat"
				title:      "Largest paint p75 (LCP)"
				datasource: ds
				gridPos:    {x: 8, y: 28, w: 8, h: 4}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: "histogram_quantile(0.75, sum by (le) (increase(perf_lcp_seconds_bucket{\(sel)}[$__range])))"}]
			}, {
				id:         20
				type:       "stat"
				title:      "Layout shift p75 (CLS)"
				datasource: ds
				gridPos:    {x: 16, y: 28, w: 8, h: 4}
				targets:    [{refId: "A", expr: "histogram_quantile(0.75, sum by (le) (increase(perf_cls_bucket{\(sel)}[$__range])))"}]
			}, {
				id:         21
				type:       "piechart"
				title:      "Sessions by GPU"
				datasource: ds
				gridPos:    {x: 0, y: 32, w: 12, h: 8}
				targets:    [{refId: "A", expr: "sum by (gpu) (increase(perf_sessions_total[$__range]))", legendFormat: "{{gpu}}"}]
			}, {
				id:         22
				type:       "piechart"
				title:      "Sessions by browser"
				datasource: ds
				gridPos:    {x: 12, y: 32, w: 12, h: 8}
				targets:    [{refId: "A", expr: "sum by (browser) (increase(perf_sessions_total[$__range]))", legendFormat: "{{browser}}"}]
			}],
			// The first load: how long a browser waits the first time it comes (empty cache), against a
			// returning one, by stage, device and connection. The page's own marks say the menu and
			// the readiness; the browser's, the first and the largest paint.
			[{
				id:         30
				type:       "stat"
				title:      "First visits"
				datasource: ds
				gridPos:    {x: 0, y: 40, w: 6, h: 4}
				targets:    [{refId: "A", expr: "sum(increase(perf_loads_total{visit=\"first\"}[$__range]))"}]
			}, {
				id:         31
				type:       "stat"
				title:      "First paint p75, first visit"
				datasource: ds
				gridPos:    {x: 6, y: 40, w: 6, h: 4}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: "histogram_quantile(0.75, sum by (le) (increase(perf_first_load_seconds_bucket{stage=\"fcp\",visit=\"first\"}[$__range])))"}]
			}, {
				id:         32
				type:       "stat"
				title:      "Title menu p75, first visit"
				datasource: ds
				gridPos:    {x: 12, y: 40, w: 6, h: 4}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: "histogram_quantile(0.75, sum by (le) (increase(perf_first_load_seconds_bucket{stage=\"menu\",visit=\"first\"}[$__range])))"}]
			}, {
				id:         33
				type:       "stat"
				title:      "Ready to play p75, first visit"
				datasource: ds
				gridPos:    {x: 18, y: 40, w: 6, h: 4}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: "histogram_quantile(0.75, sum by (le) (increase(perf_first_load_seconds_bucket{stage=\"ready\",visit=\"first\"}[$__range])))"}]
			}, {
				id:         34
				type:       "timeseries"
				title:      "Title menu, first visit: p50 / p75 / p95"
				datasource: ds
				gridPos:    {x: 0, y: 44, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: (fl & {stage: "menu", visit: "first", p: "0.5", by: "visit"}).expr, legendFormat: "p50"}, {refId: "B", expr: (fl & {stage: "menu", visit: "first", p: "0.75", by: "visit"}).expr, legendFormat: "p75"}, {refId: "C", expr: (fl & {stage: "menu", visit: "first", p: "0.95", by: "visit"}).expr, legendFormat: "p95"}]
			}, {
				id:         35
				type:       "timeseries"
				title:      "Title menu, returning visit: p50 / p75 / p95"
				datasource: ds
				gridPos:    {x: 12, y: 44, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: (fl & {stage: "menu", visit: "returning", p: "0.5", by: "visit"}).expr, legendFormat: "p50"}, {refId: "B", expr: (fl & {stage: "menu", visit: "returning", p: "0.75", by: "visit"}).expr, legendFormat: "p75"}, {refId: "C", expr: (fl & {stage: "menu", visit: "returning", p: "0.95", by: "visit"}).expr, legendFormat: "p95"}]
			}, {
				id:         36
				type:       "timeseries"
				title:      "Ready to play, first visit, p75 by device"
				datasource: ds
				gridPos:    {x: 0, y: 52, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: (fl & {stage: "ready", visit: "first", p: "0.75", by: "form"}).expr, legendFormat: "{{form}}"}]
			}, {
				id:         37
				type:       "timeseries"
				title:      "Ready to play, first visit, p75 by connection"
				datasource: ds
				gridPos:    {x: 12, y: 52, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: (fl & {stage: "ready", visit: "first", p: "0.75", by: "net"}).expr, legendFormat: "{{net}}"}]
			}, {
				id:         38
				type:       "timeseries"
				title:      "Largest paint, first visit vs returning, p75"
				datasource: ds
				gridPos:    {x: 0, y: 60, w: 12, h: 8}
				fieldConfig: defaults: unit: "s"
				targets: [{refId: "A", expr: "histogram_quantile(0.75, sum by (visit, le) (increase(perf_first_load_seconds_bucket{stage=\"lcp\",visit=~\"first|returning\"}[$__rate_interval])))", legendFormat: "{{visit}}"}]
			}, {
				id:         39
				type:       "timeseries"
				title:      "Bytes fetched by the first load, p75 (MB)"
				datasource: ds
				gridPos:    {x: 12, y: 60, w: 12, h: 8}
				targets:    [{refId: "A", expr: "histogram_quantile(0.75, sum by (visit, le) (increase(perf_first_load_megabytes_bucket{visit=~\"first|returning\"}[$__rate_interval])))", legendFormat: "{{visit}}"}]
			}],
		])
	}

	// The program's own checks, unified as `loop: surface: checks: perf.checks`.
	checks: {
		"perf": {
			verb: "lint"
			cmds: ["promtool check rules observability/perf.rules.yaml"]
			note: "the perf SLO rules parse as Prometheus rules, every expression included"
		}
		"perf-collector": {
			verb: "lint"
			cmds: [
				"vector validate --no-environment observability/perf.collector.yaml",
				"vector test observability/perf.collector.yaml observability/perf.collector.test.yaml",
			]
			note: "the collector's config is one Vector accepts, and its report validation passes its own unit tests"
		}
	}

	// What the reporter is given: the sample and each histogram's boundaries.
	reporter: {
		sample:  P_sample
		buckets: P_buckets
	}

	out: {
		"perf.rules.yaml":          rules
		"perf.collector.yaml":      collector
		"perf.collector.test.yaml": collectorTests
		"perf.dashboard.json":      dashboard
		"perf.reporter.json":       reporter
	}
}
