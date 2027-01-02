# journeys

Monitors a pronto app's critical user journeys against SLOs, from the terminal's own telemetry.

## What it adds

A journey is an ordered list of the gestures a reader makes on the app's screens. From one spec the host derives:

- the collector that assembles runs (Vector, as a `container` hatch);
- vmalert rules that burn the error budget (multi-window burn rates, plus a no-data alert per journey; a journey that names its `arrivals` counter also gets a traffic-drop ticket (24 h of arrivals under half of the same day 1 and 2 weeks ago) and pages for runs that fell while readers kept arriving and for readers who arrived and no run finished);
- a Grafana dashboard.

`drives` (per journey: moment to `<machine>.<event>` transitions) names the machine transitions a moment's gesture sends, and `machines` (filled in by the host from the app's `code.state.mecha.reducers`, each projected by `#JourneysReducer`) is what it may name. The refused alerts of a journey that drives some append each transition's refusal reasons (its guards' contract reasons, then its `requires`') to their summary; one that drives none reads as before. `refusals` stays by hand.

How a run ends. A run is `good`, `bad` (a move failed, or was refused where `refusals` is `"fault"`, the default), `refused` (a refusal the player owns, `refusals: "player"`: outside the SLI, read by `JourneyRefused` and `JourneyRefusedDay`, which also read a move refused after its ok), `offline` (a move that failed with the browser offline: outside the SLI), `abandoned` or `unstarted`. A write the form reported after it said ok is a late failure. **For a journey with a single moment** it is counted against availability as `late_failed` (or `late_refused` where refusals are faults), on top of the run already counted good; **a late failure of the last moment of a journey with several moments stays uncounted** (a lobby, then a move, then a failure leaves the journey good). **`refusals` defaults to `"fault"`, so every single-moment journey's late failures and late refusals start to count against its availability when an app takes this change.** An availability burn needs a run in its denominator. `burnBad: 5` holds the availability burns until their long window holds five bad runs, `burnBad` not read by the latency burns. `burnHold: "3h"` (1h to 18h) keeps the Medium availability burn open for that long after its condition last held, so one intermittent fault is one alert instead of a string of them; the cost is that a fault that has ended pages up to that long longer, and a single true minute, which the 2 m retest would filter, now opens it. It does not wrap the latency burn, and its subquery is unconfirmed in Google's documentation, so the first apply checks it.

A host-DOM hatch on every screen ([`telemetry.js`](telemetry.js)) reports each gesture and the outcome the screen's `data-state` shows. It works on the released terminal, which is not changed.

It also reports the page's errors (`error`, `unhandledrejection`): the name alone, and while the error-detail flag is on (`globalThis.__prontoErrorDetail`: the errors hatch asks the app's `detailFlag` and sets it; an app without that flag stays name-only) the name, a message cut to 200 characters and redacted in the page (urls, emails, tokens, digit runs; dropped whole if it holds a chess position or move; sent as the fixed marker `<too long>`, unread, when it is over 2000 characters, as the collector reads it too; a page past ten errors builds no more), the top stack frame, the top five frames (600 characters at most), the screen and a browser tag (`instagram`, `facebook`, `wv` or `other`, parsed from the user agent, which never leaves the page). The collector redacts them (emails, urls, token-like strings, long digit runs), caps them (5 per session and 20 per error, per minute) and writes each as one JSON `ERROR` line on stdout (`frontend <Name>: <message>`, `stack_trace`, `screen`, `browser`, `revision`), which Cloud Logging keeps and [prod-watch](../prod-watch/README.md) fingerprints like a server's error. A bundle's build hash is taken off the frame so one bug stays one fingerprint across releases. An error restored from the previous page (the batch a closing page keeps) is always sent with its name only, whether the flag is on or not.

To report non-Error objects, the app must also set `globalThis.__prontoObjectErrorDetail` to `true` from a separate flag. Until both decisions are on, the reporter leaves object fields unread. When enabled, it scrubs the object's message and validates its script frames. Without a message, it reports only the presence of `error`, `reason`, `code` and `status`, plus the numeric HTTP status if valid.

## Use

From a pronto app:

```sh
<this repo>/bin/pronto-journeys . [endpoint=/telemetry]
./saytw generate        # derives each screen's gestures into journeys_gestures.cue
# write the journeys and SLOs into journeys_spec.cue; declare the two hatches in ir.html
./saytw generate && ./saytw lint
./saytw launch@journeys # the collector, and a local dashboard to watch it in
```

The host is [`host.cue`](host.cue), the schema [`schema.cue`](schema.cue), the generate step [`journeys.nu`](journeys.nu). The [`pronto-journeys` skill](../skills/pronto-journeys/SKILL.md) writes the journeys. Files written and limits: [root README](../README.md#pronto-journeys). Example: [`examples/hello-journeys`](../examples/hello-journeys).

## Tests

- [`tests.cue`](tests.cue): the exported files, checked with `cue vet`. A spec that names a moment no screen has, or a `drives` transition no machine takes, fails `journeys.out` itself (so `generate`), with the violation; `tests.cue` holds those cases, and the reducer projection (`#JourneysReducer`) over a hand-written reducer.
- [`test.nu`](test.nu): the generate step against a fixture app.
- [`reporter_test.nu`](reporter_test.nu) runs [`reporter_check.js`](reporter_check.js) (deno): the reporter loaded with a page's globals stubbed, errors thrown at it, and the beacon read back (name-only when off; messages, headers, queries, paths, tokens and the tag when on). What a message or a frame reads as once scrubbed is data, `scrubCases` in [`schema.cue`](schema.cue) (phones typed with any dash, space or digit, ordinary text that must stay): `reporter_test.nu` exports it with cue for the reporter, and the collector's cases below are made from the same list, so the page and the collector give the same text the same result. The page normalizes (NFKC) after running its rules once on the text as written, so a character that folds to a space and a mark (U+00B4) cannot end an address early; what it folds changes the text it sends (`½` is `1⁄2`, `²` is `2`) and a message is dropped when a move shows up either as written or folded, so `x² + a² = c²` and `score e² ok` (`a2`, `e2`) are lost like a move. The collector cannot normalize: it reads what the page sends.
- [`collector_test.nu`](collector_test.nu) runs the collector's cases (`collectorTests` in `schema.cue`, over the instances in `tests.cue`) with the pinned `vector test`; ci runs it.
- [`promtool_test.nu`](promtool_test.nu) runs the cases in [`promtool_cases.cue`](promtool_cases.cue) through the pinned `promtool test rules` against the alerts as generated: `burnHold` on a made-up burst of intermittent failures, the refused alerts on late refusals, and the burns' run floor. ci runs it, with a pinned promtool.

```sh
./saytw --script tools.nu cue vet -c ./journeys
./saytw --script tools.nu cue vet -c -t package=check ./journeys/export
./saytw --script tools.nu nu journeys/test.nu
./saytw --script tools.nu nu journeys/collector_test.nu   # needs vector
./saytw --script tools.nu nu journeys/promtool_test.nu    # needs promtool
```
