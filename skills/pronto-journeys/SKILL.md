---
name: pronto-journeys
description: "Add journey monitoring to a pronto app, or refresh it: critical user journeys as gestures on its screens, with SLOs, turned into a Vector collector that assembles runs from the terminal's telemetry, multi-window burn-rate vmalert rules, and a Grafana dashboard. Use when the user wants SLOs, error budgets or user-journey monitoring (an APM's job) for a pronto app."
---

# pronto-journeys

A plugin beside pronto, not part of it: pronto has no journeys, so the
app holds the host's files and its generate step re-applies the door's route
pronto's writer regenerates. The terminal is unchanged: a host-DOM hatch on
every screen reports each gesture, naming it as the markup does, and reads
its outcome from the screen's `data-state`.

## What the app gets

| Path | Owner |
| --- | --- |
| `pronto/journeys.cue` | regenerated: promtool and Vector pinned, the `generate` rule after pronto's writer |
| `journeys_plugin.cue` | regenerated: the schema (`#Journeys`, `#Journey`), in the program's package |
| `journeys_hatch.cue` | regenerated: the `journeys-telemetry` host-DOM hatch on every screen, the `journeys-collector` container hatch with its cluster target and its host peer (a host launch runs `journeys collect`), and `journeys.app` |
| `shell/hatches/journeys/telemetry.js` | regenerated: the reporter |
| `journeys/journeys.nu` | regenerated: the generate step |
| `.say.json` | merged: `launch@journeys` |
| `journeys_spec.cue` | seeded, then the app's: `journeys: #Journeys & {gestures: _journeyGestures, spec: {…}}` |
| `journeys_gestures.cue` | seeded, then rewritten by every generate from the screens' markup |

## Adding it

From a bootstrapped pronto app on pronto 1.1.0 or later (the installer stops on an
older one: the collector is the app's service peer in the `{peer, port}` form; 1.1.0 is
the first release on bayt 0.71.0, whose schema accepts it, and 1.0.10's bayt 0.68.2 rejects
it) whose four verbs are green, with the plugin's
toolchain installed once (`./saytw --script tools.nu mise install` in
`${CLAUDE_PLUGIN_ROOT}`):

```sh
${CLAUDE_PLUGIN_ROOT}/bin/pronto-journeys .
./saytw --script tools.nu cue cmd generate ./pronto
./saytw --script tools.nu nu -c 'with-env {MISE_LOCKED: "0"} { ^mise install }'
./saytw --script tools.nu mise lock
./saytw generate
```

Then:

1. Read `journeys_gestures.cue`: each screen's gestures, a handler by its
   module, a form by its id, else its `data-gesture`, else `action-entity`. Only reader events count
   (click, dblclick, change, submit, keydown, drop); a `data-on-mutation`
   reduce or a machine transition is no gesture. Work a hatch carries out
   itself (a form it holds while it calls a service, a token it hands over by
   fetch) is no submit the reporter sees: the hatch dispatches a
   `journeys:gesture` event on the screen, detail `{gesture, outcome, ms}`
   (outcome ok, failed, refused or invalid), and `journeys_spec.cue` declares
   the name in `reported: <screen>: [...]`.
2. Write the journeys into `journeys_spec.cue` with the user: an owner, the
   ordered `screen.gesture` moments, `slo.availability` (percent of valid runs
   that reach the last moment), optionally `slo.latency: {percent, under}`,
   `idle` (how long before a run is abandoned, default 30m) and `quiet` (how
   long without a run before JourneyNoData, default 1h; longer for a journey
   readers take rarely, or `false` for one too rare to say). `arrivals` names the
   counter of readers arriving (`perf_loads_total`) on the one journey that stands
   for the app's traffic; without it a regenerated app has no traffic ticket and
   no arrivals pages. `arrivedFloor: n` (app level, default 30) sets how many loads in 12 h with no run
   page JourneyArrivedNoRun: an app with more page loads than plays needs a higher one. `refusals: "player"` for a journey whose server "no" is the
   player's own (an illegal move: counted as a `refused` run outside the SLI, read by
   JourneyRefused), the default `"fault"` counts it bad; `burnBad: n` holds the
   availability burns until n runs failed (a journey with many runs whose failures are rare);
   `burnHold: "3h"` keeps the Medium availability burn open that long so an
   intermittent fault is one alert. Optionally `journeys: title: "…"` names the
   dashboard. Ask which journeys are critical and what they promise; never
   invent targets.
3. Add both hatches to `ir.html`'s Decisions — `<p id="journeys-telemetry"
   data-kind="hatch">…</p>` and `<p id="journeys-collector"
   data-kind="hatch">…</p>`, saying what each is — and re-pin
   `meta.ir.sha256`. A screen that declares hatches of its own names the
   reporter among them (`hatches: ["game", "journeys-telemetry"]`) and is
   listed in `journeys_spec.cue`'s `_journeysOwnHatches: ["play"]`; vet names
   any screen left without the reporter.
4. `./saytw generate && ./saytw lint && ./saytw test`.

A moment naming no gesture fails `generate` (`journeys.out`) with the gestures the screen
has, so write the spec after the first generate has derived them.

A journey whose gestures send a machine's events can say which, so the refused
alerts name why the server says no: `drives: {"board.move": ["chess_match.move"]}`,
a moment of the journey as key and `<machine>.<event>` transitions as values.
`machines` is the app's reducers, read from `code.state.mecha.reducers` by the host
(each event's tier, its states and the reasons its guards and `requires` give), so
the transition must be a real one of a machine the app has, and an event of the
"mecha" tier, which no reader sends, is refused; `generate` fails with the machines
or events it has. A journey that drives nothing reads as before. `refusals` is still
written by hand: it is not read from the reducer. Re-run `bin/pronto-journeys` to refresh; the spec is kept.

## Running it

`./saytw launch@journeys`, after `./saytw launch`, brings up the collector and
a local dashboard beside it — VictoriaMetrics scraping the collector, vmalert
with the generated rules, Grafana with the generated dashboard — and prints
the app's, Grafana's and vmalert's addresses. Use the app and watch the
journeys move; `journeys down` (in `journeys/journeys.nu`) stops it all. In a
deployed cluster the same files go to its own VictoriaMetrics, vmalert and
Grafana.

## Production

`observability/` holds what production reads: `journeys.alerts.json` (one
Cloud Monitoring PromQL policy per alert) and `journeys.dashboard.json`
(Grafana, a Prometheus data source). Every expression is plain PromQL on the
collector's series, so Managed Service for Prometheus, which evaluates no
recording rules, reads them as they are.

1. In `release.cue`: `sidecars: "journeys-collector": {port: 8686, metrics:
   port: 9598, apart: {}}`; Managed Prometheus scrapes it.
2. In the operator's pronto-infra state: a `notificationChannels` entry and
   `alertPolicies: "<app>-journeys": {file:
   "<path to the app>/observability/journeys.alerts.json", channels: [...]}`;
   the dashboard as a `#Secret.file` mounted into a Grafana `runServices`
   entry whose `sidecars` hold Managed Prometheus's query frontend.

## Limits

- Outcomes are read, not reported: a handler is ok unless the screen enters
  `network-error` within 1.5 s, a form is ok on `success` or when the reader
  leaves, and a withdrawal within 5 s of a form's ok is a refusal on its trace (one error
  withdraws one form, the most recent).
- A run is good once its last moment is ok; a failure or refusal arriving after that is
  counted on the moment, and as a `late_failed` or `late_refused` run of a journey with a single moment
  (a longer journey's last moment stays uncounted).
- The collector keeps runs in memory: a restart drops runs in flight. A
  counter is born at its first run, so the rules take ratios of `increase()`,
  which VictoriaMetrics counts from a series' first sample; on Prometheus,
  whose `increase()` does not, a journey's first run of each outcome is
  missed.
- The reporter flushes every 2 s and on leaving; what a page holds when it
  goes is kept for the tab's next load, so a reload loses nothing.
- `/telemetry` is unauthenticated. The door refuses a batch past 64 KB (413);
  the collector drops a session's events past `journeys.limit` (default 600
  per 60 s) and counts them as `journey_telemetry_throttled_total`. The limit
  is per session, which a client mints itself: it bounds a misbehaving
  reader, not a determined flood, for which the door would need a rate-limit
  module stock Caddy lacks.
- A pages-only release has no door and no collector: the no-data alert fires.

## Done

The four verbs exit 0, `observability/` holds the three files, and a gesture
made in the running app moves `journey_runs_total` on the collector's
`/metrics`.
