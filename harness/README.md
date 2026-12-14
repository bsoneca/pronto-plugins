# harness

The test files every pronto app holds byte for byte the same: the one copy of what each app used to
copy by hand from `apps/brawl-chess` (bsoneca/pronto's AGENTS.md, "Tests are data"; PRONTO-480).

| file | what it is |
| --- | --- |
| `tests/slot.ts` | the machine's slots and weight budget: ports for a local stack, cores and memory for a job |
| `tests/unit.ts` | runs an app's unit cases (`tests/unit/*.cue`) as Deno tests, a suite at a time |
| `tests/unit/select.js` | which suites are cached: their inputs as at their last green run |
| `tests/unit/schema.cue` | what a unit case may say |
| `tests/gate/upgrade-from-released.ts` | the last release's database, carried forward for `integrate@local`'s gate (from the runtime that has one, else this copy) |
| `tests/browser.ts` | the browsers a run launches, shut down however it ends |
| `tests/lint.ts` | the release guards `test` runs: generated files, the image's files, the schema, hand-written `*.test.ts`/`*.test.js` (`tests`: tests are data), the size of a Dockerfile instruction's argument (`run [bytes]`, default 65,536; the app's check passes its own ceiling) |
| `tests/scenarios.ts` | runs an app's scenarios (`tests/scenarios/*.cue`) in browsers against its door |
| `tests/scenarios/schema.cue` | what a scenario may say, and the facts the runner reads beside the scenarios |
| `tests/scenarios/select.ts` | which scenarios the runner runs: their inputs as at their last green run |
| `tests/scenarios/early.ts` | a promise the runner starts before the step that awaits it, marked handled |
| `tests/scenarios/gate.ts` | whether a step runs here (`placeOf`: only localhost, `*.localhost`, `127.0.0.1` and `[::1]` are at hand, everything else deployed; the database step asks it too, PRONTO-987. Cost: a Docker check-online run at a bare name skips `on: "local"` steps and stand-in scenarios, and uses the deployed lane count): its place, a read-only blob plane (`blobs: "write"` steps are skipped where `SCENARIO_BLOBS=read`) and kept value are asked before its flags (`unless`, `flag`, and `with`, a second flag the step needs on) |
| `tests/scenarios/flakes.ts` | files a flake on the board; a board that refuses is warned, never the run's failure |
| `tests/scenarios/verdict.ts` | a run's verdict as data (`SCENARIOS_VERDICT=<file>`): the counts a caller reads instead of the summary line; `runShared`, the runner's scheduler: scenarios that share a name (`shares`, schema.cue) never run at once (PRONTO-1290); and `lanesWithin`, how many may run at once under the weight the run's slot claimed (`STACK_CLAIM_WEIGHT`, set by `tests/slot.ts`'s claim; PRONTO-3015) |
| `tests/scenarios/load.ts` | the scenarios as CUE exports them (`loadScenarios(dir, {signal, timeoutMs})`): the one place that finds, exports and parses them, for the runner and for a caller that plans from the same set |
| `tests/scenarios/gap.ts` | a scenario's `knownGap`: which failure it excuses (its step, its text), that a pass of it fails, where it is honoured (at hand only), and what blocks a run beside it |
| `tests/scenarios/gpu.ts` | the browser's WebGL as data (PRONTO-3814): the page's probe (`PROBE`: software or hardware, the renderer), the run's policy from the env (`SCENARIOS_SOFTWARE_GL=skip` leaves drawn scenarios out), and a scenario's outcome (`gpuOutcome`: run, or skipped as "needs a GPU" — never passed, never green to the ledger) |
| `tests/scenarios/session.ts` | a page's session, waited for (`whenSession`): a step's `{actor.id}` or `{actor.token}` asks again until the page holds it, as an http step does, never a fixed sleep |
| `tests/scenarios/stack.ts` | what the runner does before a local stack's first scenario (`stackReady`: loopback door under a slot or a local run, never production) and the presses a guest's sign-up is made of |
| `tests/scenarios/migrations.ts` | where an app keeps its migrations (`migrationDirs(root)`: the defaults and `.pronto/check-inputs.json`'s), read on the host by the rehearsal and passed to `rehearsalPlan`; imported by no driver an image runs, so `guard-image` never sees its path literals |
| `tests/slow.ts` | the throttling a slowed scenario's pages get, as a preview's |

The scenario files above go only to an app that runs scenarios (it has `tests/scenarios.ts`).

An app keeps only its own: `tests/unit/suites.cue`, `tests/unit/registry.js`, `tests/unit/probes.js`,
its cases and its scenarios, and, where its scenarios need them:

- `tests/scenarios/app.cue`: the facts `schema.cue` names with a default the app does not share (the
  screen and locale its actors read it on, its messages, how its pages load, the sources the selection
  judges by bytes, its database, its passkey sign-in, `parallel`), the fields its actors have besides a
  name (`#Actor`), its own step kinds (`#Gestures`) and those a production scenario may not take
  (`#barred`). It is CUE of the scenarios' package: one place, held by the schema.
- `tests/scenarios/app.ts`: what its own step kinds do, and the moments it adds to (a browser's first
  script, a page's load, a sign-up, a payment, a failure's report, a local stack's first scenario: `stackReady`, for the rows its tests need that no initdb step gives it), as `tests/unit/registry.js` is to
  unit cases. Its default export is the runner's `Hooks`; it imports only the runner's types, since
  the runner imports it.

## Use

```sh
<this repo>/bin/pronto-harness <app-dir>...
```

Each file is regenerated, never seeded: an app's copy is never its own, so a change to one is made
here, in `files/`, and written into every app. The files carry no header, so an app's copy, another
app's and this one compare with `cmp`.

bsoneca/pronto pins the commit its apps' copies come from (`.github/harness.pin`), and its ci holds
apps/brawl-chess's copies to that commit; `.github/ci-shared` holds every other app's to
brawl-chess's. To change the harness: change `files/` here and merge; then in pronto move the pin
to that merge and run `bin/pronto-harness` on every app, in one pull request.

This repository's own `tests/unit.ts`, `tests/unit/select.js` and `tests/unit/schema.cue` are the
same files, held to `files/` by ci.

## Tests

Unit suites run by name (`deno test --allow-read --allow-env --allow-run tests/unit.ts -- <suite>`); `UNIT_SUITES="a b"`, space or comma separated, runs only those suites and any other prints a `not this chunk (UNIT_SUITES)` line and exits 0.

`cue vet -c ./harness` holds the host to [`tests.cue`](tests.cue): the six files every app gets,
the scenarios' files only with scenarios, none seeded, no header. ci writes the harness into a
scratch app and compares each file with `cmp`.
