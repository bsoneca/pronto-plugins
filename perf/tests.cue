package perf

import (
	"list"
	"strings"
)

_p: #Perf & {}
_rules: _p.rules.groups[0].rules
_alert: {for r in _rules if r.alert != _|_ {(r.alert): r}}

// Every SLO burns as the workbook's three pairs at 28 days.
framesFast: _alert.PerfFramesBurnFast.expr & "perf:frames_errors:ratio_rate1h > 13.44 * 0.05 and perf:frames_errors:ratio_rate5m > 13.44 * 0.05"
contextSlow: _alert.PerfContextBurnSlow & {labels: {severity: "ticket", slo: "context"}}
interactionMedium: _alert.PerfInteractionBurnMedium.labels.severity & "page"
noData: _alert.PerfNoData.expr & "(sum(increase(perf_sessions_total[6h])) or vector(0)) == 0"
// The frame SLI reads the bucket at its budget, as either exporter spells it.
framesLe: strings.Contains([for r in _rules if r.record != _|_ if r.record == "perf:frames_errors:ratio_rate5m" {r.expr}][0], "le=~\"0[.]05([.]0)?\"") & true

// A budget off the spread joins it, once and in order; the reporter buckets
// with the same boundaries the collector labels.
_odd: #Perf & {slo: frames: {percent: 99, under: "40ms"}}
oddJoins: _odd.buckets.frame & [0.008, 0.0167, 0.025, 0.0333, 0.04, 0.05, 0.1, 0.25]
_whole: #Perf & {slo: interaction: {percent: 75, under: "1s"}}
wholeOnce: len([for b in _whole.buckets.interaction if b == 1 {b}]) & 1
reporterBuckets: _odd.reporter.buckets.frame & _odd.buckets.frame
collectorLabels: strings.Contains(_odd.collector.transforms.reports.source, "les = [\"0.008\",\"0.0167\",\"0.025\",\"0.0333\",\"0.04\",\"0.05\",\"0.1\",\"0.25\",\"+Inf\"]") & true

// An SLO set to null has no series and no alert.
_noContext: #Perf & {slo: context: null}
noContextRules: len([for r in _noContext.rules.groups[0].rules if r.labels.slo != _|_ if r.labels.slo == "context" {r}]) & 0

// The collector: one session's rate capped, a redelivered report counted once,
// every report's labels from its few values.
throttled: _p.collector.transforms.per_session & {type: "throttle", key_field: "{{ session }}", threshold: 120, window_secs: 60}
deduped: _p.collector.transforms.once & {type: "dedupe", fields: match: ["session", "id"]}
metricsShaped: _p.collector.transforms.counters & {type: "log_to_metric", all_metrics: true}
familiesOnly: strings.Contains(_p.collector.transforms.reports.source, "d.gpu = if includes([\"apple\",\"adreno\",\"mali\",\"powervr\",\"intel\",\"nvidia\",\"amd\",\"software\",\"none\",\"other\"], .gpu)") & true
wholeBody: _p.collector.sources.perf.framing.method & "bytes"
seriesKept: _p.collector.sinks.metrics.flush_period_secs & 2419200
// A series kept that long is exposed without its last-update stamp: Google Managed Prometheus rejects a point stamped over about 25h back, so an idle series is read at the scrape's time (4392).
noStaleStamp: _p.collector.sinks.metrics.suppress_timestamp & true
throttleExported: list.Contains(_p.collector.sinks.metrics.inputs, "throttled_named") & true
// The sidecar dates counters by process_start_time_seconds, which Vector does not export.
startExported: list.Contains(_p.collector.sinks.metrics.inputs, "process_start") & true

// The host: a seat beside pronto's, the schema in the program's package, the
// app's spec and reporter settings written once.
_h: #Host & {package: "shop"}
seat: strings.HasPrefix(strings.Split(_h.files["pronto/perf.cue"].text, "\n")[1], "package prontoproject") & true
seatOneStep: strings.Contains(_h.files["pronto/perf.cue"].text, "perf route /perf; use ./pronto/exports.nu; exports of perf | perf write") & true
seatTools: strings.Contains(_h.files["pronto/perf.cue"].text, "\"github:vectordotdev/vector\":\"0.59.0\"") & true
schemaInPackage: strings.Contains(_h.files["perf_plugin.cue"].text, "\npackage shop\n") & true
seeded: list.SortStrings([for p, f in _h.files if f.seed {p}]) & ["perf_spec.cue", "shell/hatches/perf/config.js"]
_dirs: {for p, _ in _h.files {(strings.Split(p, "/")[0]): true}}
noVetPairs: [for p, _ in _h.files if strings.HasSuffix(p, ".cue") if _dirs[strings.TrimSuffix(p, ".cue")] != _|_ {p}] & []
reporterPosts: strings.Contains(_h.files["shell/hatches/perf/perf.js"].text, "const ENDPOINT = \"/perf\";") & true
reporterMounts: strings.Contains(_h.files["shell/hatches/perf/perf.js"].text, "export default function mount(screen, { signal })") & true
reporterEverywhere: strings.Contains(_h.files["perf_hatch.cue"].text, "code: surface: screens: [!~\"^(\\(strings.Join(_perfOwnHatches, \"|\")))$\"]: hatches: [\"perf\"]") & true
reporterRequired: strings.Contains(_h.files["perf_hatch.cue"].text, "_perfUnreported: [for n, s in code.surface.screens if !list.Contains(s.hatches, \"perf\") {n}] & []") & true
reporterServesConfig: strings.Contains(_h.files["perf_hatch.cue"].text, "files: [\"shell/hatches/perf/perf.js\", \"shell/hatches/perf/config.js\"]") & true
collectorBaked: strings.Contains(_h.files["perf_hatch.cue"].text, "copy: [{srcs: [\"observability/perf.collector.yaml\"], dst: \"/etc/vector/vector.yaml\"}]") & true
collectorPeer: strings.Contains(_h.files["perf_hatch.cue"].text, "PRONTO_UPSTREAM_PERF_COLLECTOR: {peer: \"perf-collector\", port: \"http\"}") & true
// The seeded settings are the defaults' own.
seedSettings: strings.Contains(_h.files["shell/hatches/perf/config.js"].text, "\"frame\":[0.008,0.0167,0.025,0.0333,0.05,0.1,0.25]") & true
stepShipped: strings.Contains(_h.files["perf/perf.nu"].text, "export def route [endpoint: string]") & true

// The first load: no budget, no alert; a budget alerts on the share of first visits within it, on its device and
// connection, and its boundary joins the seconds' spread once and in order.
noFirstLoadAlert: len([for r in _rules if r.alert != _|_ if r.alert == "PerfFirstLoadOverBudget" {r}]) & 0
_budgeted: #Perf & {firstLoad: {under: "5s", form: "mobile", net: "4g"}}
_budgetedRules: _budgeted.rules.groups[0].rules
firstLoadAlert: [for r in _budgetedRules if r.alert != _|_ if r.alert == "PerfFirstLoadOverBudget" {r.labels.severity}] & ["ticket"]
firstLoadReadsBucket: strings.Contains([for r in _budgetedRules if r.alert != _|_ if r.alert == "PerfFirstLoadOverBudget" {r.expr}][0], "stage=\"menu\",visit=\"first\",form=\"mobile\",net=\"4g\",le=~\"5([.]0)?\"") & true
firstLoadBoundaryJoins: _budgeted.loadSeconds & [0.5, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 8.0, 12.0, 20.0, 40.0]
firstLoadBoundaryOnce: (#Perf & {firstLoad: {under: "6s"}}).loadSeconds & [0.5, 1.0, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0, 20.0, 40.0]
firstLoadCollected: strings.Contains(_p.collector.transforms.reports.source, "perf_first_load_seconds_bucket") & true

// The door's Caddyfile is read through pronto/layout.nu, which sits beside exports.nu in the app: the step's import is rewritten from the source's path to the app's.
layoutShipped: strings.Contains(_h.files["pronto/layout.nu"].text, "export def caddyfile [") & true
layoutImported: strings.Contains(_h.files["perf/perf.nu"].text, "use ../pronto/layout.nu\n") & true
layoutNotSourcePath: !strings.Contains(_h.files["perf/perf.nu"].text, "common/layout.nu") & true

// The budget window's records (28d: a scan of the whole window) are a group of their own, every 4m; the burn alerts' group keeps its 30s and the five shorter
// windows. The dashboard divides the 28d records by their budgets.
_groups: _p.rules.groups
windowGroup: _groups[1] & {name: "perf-window", interval: "4m"}
windowOnly: len(_groups) & 2
windowRecords: [for r in _groups[1].rules {r.record}] & ["perf:frames_errors:ratio_rate28d", "perf:interaction_errors:ratio_rate28d", "perf:context_errors:ratio_rate28d"]
// Each over the window itself, and labelled with its own SLO (the dashboard joins `on(slo)`).
windowFrames:      _groups[1].rules[0].expr & "1 - sum(increase(perf_frame_seconds_bucket{le=~\"0[.]05([.]0)?\"}[28d])) / sum(increase(perf_frame_seconds_count[28d]))"
windowInteraction: _groups[1].rules[1].expr & "1 - sum(increase(perf_interaction_seconds_bucket{le=~\"0[.]2([.]0)?\"}[28d])) / sum(increase(perf_interaction_seconds_count[28d]))"
windowContext:     _groups[1].rules[2].expr & "(sum(increase(perf_webgl_context_lost_total[28d])) or vector(0)) / sum(increase(perf_sessions_total[28d]))"
windowSlo:         [for r in _groups[1].rules {r.labels.slo}] & ["frames", "interaction", "context"]
fastGroup:         _groups[0].interval & "30s"
// The fast group: the five shorter windows of every SLO, and the three budgets, and no 28d.
fastWindows: [for r in _rules if r.record != _|_ if r.labels.slo == "frames" if strings.Contains(r.record, "ratio_rate") {strings.TrimPrefix(r.record, "perf:frames_errors:ratio_rate")}] & ["5m", "1h", "30m", "6h", "3d"]
fastWindowsInteraction: len([for r in _rules if r.record != _|_ if r.labels.slo == "interaction" if strings.Contains(r.record, "ratio_rate") {r}]) & 5
fastWindowsContext: len([for r in _rules if r.record != _|_ if r.labels.slo == "context" if strings.Contains(r.record, "ratio_rate") {r}]) & 5
fastKeepsBudgets: len([for r in _rules if r.record != _|_ if strings.HasSuffix(r.record, "_budget") {r}]) & 3
// A window that is one of the five has no group of its own.
_threeDays: #Perf & {window: "3d"}
shortWindowOneGroup: len(_threeDays.rules.groups) & 1
// With no SLO there is nothing to record: no empty group.
_noSlo: #Perf & {slo: {frames: null, interaction: null, context: null}}
noSloNoWindowGroup: len([for g in _noSlo.rules.groups if len(g.rules) == 0 {g}]) & 0
