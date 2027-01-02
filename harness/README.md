# harness

The harness adds four rules in `.say.cue` beside the program's `.say.json`. Run `./saytw generate`, `./saytw lint`,
`./saytw test` and `./saytw integrate@local` directly. Sayt starts the app's pinned Deno
through mise. The first three run Bayt under a job in the machine pool; a live enclosing
claim covers them instead when nested. Integration prepares the checkout under one job,
releases it, then takes a stack with its own ports. CUE still claims memory separately.

Cancellation is asynchronous. If only the launcher dies, the holder checks its PID and
start time every 250 ms while the command runs, stops the command tree, then releases.
In local measurements TERM reached the leaf in about 250 ms and the claim was free in
about 450 ms. Those are observations, not deadlines. A stopped launcher retains its claim.

The test files every pronto app holds byte for byte the same: the one copy of what each app used to
copy by hand from `apps/brawl-chess` (bsoneca/pronto's AGENTS.md, "Tests are data"; PRONTO-480).

| file | what it is |
| --- | --- |
| `tests/slot.ts` | the machine's slots and weight budget: ports for a local stack, cores and memory for a job |
| `tests/unit.ts` | runs an app's unit cases (`tests/unit/*.cue`) as Deno tests, a suite at a time; its cases run as a job of `tests/slot.ts` (`weights.unit`, 1: about a core a suite, PRONTO-4453), which weighs 0 under a holder above it (the gate, `saytw test`) and holds nothing for a copy with no `tests/slot.ts` beside it |
| `tests/unit/select.js` | which suites are cached: their inputs as at their last green run |
| `tests/unit/shadow.js`, `tests/unit/shadow.json` | compares shared predictions to real exits, using the machine in `harness/shadow.cue` |
| `tests/unit/schema.cue` | what a unit case may say, among it a `sessions` step: real Postgres sessions with overlap (see below) |
| `tests/gate/upgrade-from-released.ts` | the last release's database, carried forward for `integrate@local`'s gate (from the runtime that has one, else this copy) |
| `tests/browser.ts` | the browsers a run launches, shut down however it ends |
| `tests/lint.ts` | the release guards `test` runs: generated files, the image's files (a check driver's reads, and each service image's own imports: what its entrypoint and `deno cache` roots import must be where a COPY puts it; what the check cannot read it prints as `limit:` lines, and an unknown image fails), the schema, hand-written `*.test.ts`/`*.test.js` (`tests`: tests are data), the size of a Dockerfile instruction's argument (`run [bytes]`, default 65,536; the app's check passes its own ceiling) |
| `tests/scenarios.ts` | runs an app's scenarios (`tests/scenarios/*.cue`) in browsers against its door |
| `tests/scenarios/schema.cue` | what a scenario may say, and the facts the runner reads beside the scenarios |
| `tests/scenarios/select.ts` | which scenarios the runner runs: their inputs as at their last green run |
| `tests/scenarios/early.ts` | a promise the runner starts before the step that awaits it, marked handled |
| `tests/scenarios/gate.ts` | whether a step runs here (`placeOf`: only localhost, `*.localhost`, `127.0.0.1` and `[::1]` are at hand, everything else deployed; the database step asks it too, PRONTO-987. Cost: a Docker check-online run at a bare name skips `on: "local"` steps and stand-in scenarios, and uses the deployed lane count): its place, a read-only blob plane (`blobs: "write"` steps are skipped where `SCENARIO_BLOBS=read`) and kept value are asked before its flags (`unless`, `flag`, and `with`, a second flag the step needs on); `ofrepFlag` reads a flag as flagd answers it (a FLAG_NOT_FOUND 404 or DISABLED is off, a door that did not answer throws), and `flagsAllAbsent` fails a run at hand (`placeOf` says local) whose flag server had none of the flags it asked for, since the steps behind those flags were then skipped and what they test was not shown (only when a step was skipped for an absent flag: a server-only flag, asked through `unless`, is never found and skips nothing; such a run writes no verdict); at a deployed or production address it only warns, since a release does not push a new flag and its production run may find none, and one flag absent among others found stays off |
| `tests/scenarios/flakes.ts` | files a flake on the board, its body naming the failing step, who ran beside it, the host's load and swap and the stack's restarts since the pass began (PRONTO-2416); a board that refuses is warned, never the run's failure |
| `tests/scenarios/pageerrors.ts` | the page errors a scenario counts, under SES too (PRONTO-4724): SES calls preventDefault on `error` and `unhandledrejection`, so Playwright's `pageerror` never fires; a capture-phase listener installed before the page's scripts reports window errors and unhandled rejections, once each beside `pageerror`, and `flush` waits for the reports in flight before a page closes |
| `tests/scenarios/verdict.ts` | a run's verdict as data (`SCENARIOS_VERDICT=<file>`): the counts a caller reads instead of the summary line; `runShared`, the runner's scheduler: scenarios that share a name (`shares`, schema.cue) never run at once (PRONTO-1290); and `lanesWithin`, how many may run at once under the weight the run's slot claimed (`STACK_CLAIM_WEIGHT`, set by `tests/slot.ts`'s claim; PRONTO-3015) |
| `tests/scenarios/load.ts` | the scenarios as CUE exports them (`loadScenarios(dir, {signal, timeoutMs})`): the one place that finds, exports and parses them, for the runner and for a caller that plans from the same set |
| `tests/scenarios/gap.ts` | a scenario's `knownGap`: which failure it excuses (its step, its text), that a pass of it fails, where it is honoured (at hand only), and what blocks a run beside it |
| `tests/scenarios/gpu.ts` | the browser's WebGL as data (PRONTO-3814): the page's probe (`PROBE`: software or hardware, the renderer), the run's policy from the env (`SCENARIOS_SOFTWARE_GL=skip` leaves drawn scenarios out), and a scenario's outcome (`gpuOutcome`: run, or skipped as "needs a GPU" — never passed, never green to the ledger) |
| `tests/scenarios/session.ts` | a page's session, waited for (`whenSession`): a step's `{actor.id}` or `{actor.token}` asks again until the page holds it, as an http step does, never a fixed sleep |
| `tests/scenarios/answer.ts` | what an http step's `expect.jsonTypes` asks of the JSON answer (`typeMisses`): each named field is a top-level field of the answer, there and of the given type (`string`, `number`, `boolean`, `object`, `array`), whatever its value; missing, null, another type, or only nested or named in a message fails, saying what was wanted and what came back. `expect.json` still compares values and is never a type check, so an object with a field called `type` is compared as before |
| `tests/scenarios/redirect.ts` | what an http step does with a redirect it was answered: a write is asked again only after a 301, 302 or 303 (as GET), any other 3xx is its answer, decided before the Location is read; a read follows |
| `tests/scenarios/blocked.ts` | what a `block` step refused, by the method, full address and body of each aborted request, and what a `blocked` step asks of it: a refused navigation leaves the browser's error page, so the request is read, not the page; the pattern is tried on path and query, and on the body, each alone, and the body is never printed |
| `tests/scenarios/stack.ts` | what the runner does before a local stack's first scenario (`stackReady`: loopback door under a slot or a local run, never production) and the presses a guest's sign-up is made of |
| `tests/scenarios/migrations.ts` | where an app keeps its migrations (`migrationDirs(root)`: the defaults and `.pronto/check-inputs.json`'s), read on the host by the rehearsal and passed to `rehearsalPlan`; imported by no driver an image runs, so `guard-image` never sees its path literals |
| `tests/slow.ts` | the throttling a slowed scenario's pages get, as a preview's |

`tests/lint.ts image` reads a service from the script its image's own ENTRYPOINT or CMD starts, and from the scripts that Dockerfile caches. A command that replaces the entrypoint from outside the image is not read: a compose `command:` or `entrypoint:`, a Kubernetes container `command`/`args`, a Cloud Run job's `command`/`args` (infra/gcp `runJobs`). Compose has such commands only on check drivers (`check-*`, `integrate`), which the driver check covers; the node engine's manifests take their commands from compose or run external images; one Cloud Run job, Studio's `studio-check`, runs `/app/builder/job.ts` through its args, and is covered only because the builder's Dockerfile also caches that file. A script started that way must also be a `RUN deno cache` root of its image, or its imports go unchecked.

How a service image is read (`tests/lint.ts image`, the `service images` section): the stage's files are laid out in a scratch folder at their container paths (COPY of files, folders, globs as BuildKit expands them, `--parents`, `--exclude`, `.dockerignore`, heredocs, JSON form, parent stages and `COPY --from` of the app), and `deno info --json --no-remote --no-npm` runs there for each script the stage starts or caches, with that command's own `--config`/`--import-map`/`--no-config`. The check fetches nothing and runs no app code. Its limits, besides the ones it prints as `limit:` lines on every run:

- The host's deno reads the graph, not the image's: a different deno version can resolve differently (a service on an older deno image is read by whatever deno runs the gate).
- Files a `RUN` creates or removes, `ADD` of archives or URLs, a per-Dockerfile ignore file (`Dockerfile.x.dockerignore`), `COPY --chmod/--chown/--link`, symlinks, and a `cd` into a computed path are not modelled.
- A `package.json` in the image is not read (a bare name it names does not resolve); `deno.json` `scopes` are deno's own.
- Only files deno reads are copied (code and JSON); any other file is an empty one, so a service that reads an asset's content at start is checked for its presence only.
- Reads other than `new URL("./f", import.meta.url)` and `join(import.meta.dirname, "f")` (a string path passed to `Deno.readFile`, an `open`, a script argument) are not followed; `import.meta.dirname/filename/resolve` otherwise, and a computed `import()`, are limits.

The scenario files above go only to an app that runs scenarios (it has `tests/scenarios.ts`).

### The `sessions` step

A claim about concurrency ("two commits at once settle one place", "a backfill beside a held row neither deadlocks nor waits") is a case in `tests/unit/*.cue`, since PGlite has one connection. A `sessions` step starts a throwaway Postgres of its own (initdb in a temp folder, a unix socket in it, no port; one cluster a case, about 0.9 s: roles are cluster-wide, so a shared cluster would leak between cases), runs the `setup` SQL (`files` of the app's folder, so a change to one reruns the suite, then `sql`), then each step on a named session that stays open:

```cue
{sessions: {
	setup: files: ["spec/seats.sql"]
	steps: [
		{as: "a", sql: "BEGIN; INSERT INTO seat VALUES (1, 'ana');"},
		{as: "b", sql: "BEGIN; INSERT INTO seat VALUES (1, 'bia');", until: "blocked"},
		{as: "a", sql: "COMMIT;"},
		{as: "b", sql: "COMMIT;"},
	]
	read: "SELECT n || ':' || who FROM seat"
}},
{holds: {halted: null, steps: [{state: "done"}, {state: "blocked", blockedBy: ["a"]}], errors: "23505": ["b"], read: ["1:ana"]}},
```

`until` is what a step expects: `done` (it answers and was not seen waiting), `blocked` (`pg_blocking_pids` names another session of the case; the statement stays pending until a later step releases it) or `settled` (every statement sent so far has answered, whatever it waited for: a deadlock's victim is Postgres's to choose). Nothing sleeps for the sake of order: the run asks a monitor session until the statement answers or is seen blocked, with a few milliseconds between two asks so a long statement does not keep a core busy. A step that sees the other than it expects fails the case at once and names the step; a case that expects it (`halts: true`) keeps the value, where `halted: {step, as, wanted, got}` says which. The value is `{steps: [{as, state, blockedBy, out, errors}], errors: {sqlstate: [sessions]}, read, halted}`: `out` the statement's output lines (a row of one column is one line), `errors` its SQLSTATEs (`40P01`, `55P03`, `23505`), never message text, so "exactly one of a and b got 40P01" is `get: "errors.40P01.length", expect: 1`; `read` the lines of the query run after everything answered (a NULL prints as an empty line). One deadline (`timeout`, 30 s) holds setup, steps, monitor and read: at it the case fails, naming the phase and the sessions still waiting with their last wait. `halts: true` fails the case when nothing halted. A statement that psql does not end (an open parenthesis, a `BEGIN ATOMIC` without `END`) fails the run, naming the session. A session that Postgres terminates (SQLSTATE 57P01) ends its psql, which fails the run: it cannot be an expected result. A psql that ends before it answers (`\q`, no connection left) fails the case too. The cluster is initdb'd as the apps' stack is (`--locale-provider=icu --icu-locale=und --locale=C`), so text order is the same on a Mac and on Linux, and setup SQL may not `\i` a file (name it in `setup.files`). No PG* variable of the caller reaches a process the step starts: each gets only PATH and its own.

The Postgres is the one the app pins (`github:theseus-rs/postgresql-binaries` in its `.mise.toml`, or `.mise.host.toml` with `MISE_ENV=host`), as `mise which initdb` says, never one on the PATH; `PGBIN` names a bin folder instead. Missing binaries fail the case, never skip it, and so does a run as root (initdb refuses). A suite with a `sessions` step records the pin files and the `initdb` it found as inputs, so a changed pin reruns it. The cluster lives in a supervisor that stops it by its pid file and removes its folder when the test ends, by any signal that reaches the test alone, SIGKILL included, and on success, failure and timeout. Killing the whole process group with SIGKILL also kills the supervisor, and leaves the cluster.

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

A slowed pass (`SLOW`) reports each page's longest in-page screen navigation against the terminal's 15 s bound, after a
passed scenario and in the report of a scenario that failed at a step (`navigation <actor> <path>: 3.6 s, 11.4 s under the 15 s bound`), and a
navigation still under way when the scenario failed (`under way for N s`). A document's first load has no bound and is
left out; a navigation that starts before the last has ended replaces it and reads its own time. A value close to or over
15 s may be a timeout; after an in-place sign-up or sign-out, or a redirect while the page boots with no served screen, the terminal sets no
bound and a long one is no timeout.

CI checks this repository's `tests/unit.ts` and `tests/unit/{select.js,shadow.js,shadow.json,schema.cue}`
against the harness installed in an app.

## Compare the impact graph against real executions

Use two disposable, generated app checkouts with no `.task/unit` records, the same toolchain and the app's pinned CUE on PATH. From pronto-plugins:

```sh
deno run --no-config -A harness/impact.js /path/to/base /path/to/head
```

The command vets and exports each tree, runs the base, prints the predicted run and skip lists, then forces the head and compares exits and observations. Append suite names to limit **both** runs to a sample. CI exercises a sample when the experiment changes. A miss, changed trace, unknown outcome or failed execution exits nonzero. The CLI reports selection milliseconds separately from per-suite execution. Neither run skips tests, so these timings do not measure a faster gate.

`tests/unit/impact.js` builds the [reverse graph](../docs/test-impact-graph.md) from registry imports, each suite's evaluated cases, and local observations. The runner treats a subprocess or an unresolved input as a reason to run. Never upload the local records.

The local integration gate (`INTEGRATE_LOCAL_DRIVERS=all ./saytw integrate@local`) uses `tests/impact.js` before queuing scenarios. It checks each recorded asset path once against the running stack, even when the checkout matches. Changed or unavailable bytes put their consumers back in the queue.

Each local pass also records a digest of the backend and of the SQL files reachable from its requests. That catches changes since the last pass even when the diff against main is empty. Unattributed backend changes run all candidates. Opaque routes, direct database steps and computed queries depend on all SQL. A graph hit cannot cancel a run required by the diff or environment checks. `SCENARIOS_ALL=1` bypasses reuse. The rehearsal adapter in `tests/scenarios/impact.js` remains advisory and does not change release policy.

## PRs reuse the last successful main run

For a pull request into main, CI downloads the unit verdicts from the latest successful
`ci.yml` push to main, by run ID and attempt. It never runs the base to build this baseline.
The ordinary unit step vets and exports all cases and checks the entire inventory. A suite
prints `actual=skipped result=cached` only when both the artifact and the rolling snapshot
match the current inputs. The snapshot alone can contain results from failed workflows;
the artifact alone cannot see later quarantines. Neither is enough on its own.

Missing evidence runs the suite. A new runner, image, toolchain or changed input also runs it.
Node filesystem calls bypass the Deno observer, so only content-hashed modules and the pinned
`node:path` and `node:crypto` builtins qualify. A reached file with a computed `import(` runs too,
and a run that uses `process.env`, `process.getBuiltinModule` or `Deno.env.toObject` publishes
nothing. Main always runs in full. Set the repository
variable `UNIT_REUSE=off` to force the full PR unit step without changing the workflow.
The separate paired graph check above still verifies predictions when the planner changes.

Set `UNIT_SHADOW_DIR` to a dedicated directory outside the checkout and `UNIT_SHADOW_SCOPE` to
the same repository, app and trust domain in both checkouts. Give only trusted producers write
access and `UNIT_SHADOW_WRITE=1`. The directory needs advisory locks and atomic rename. For example,
run this here, then in a second checkout with the same directory and without `UNIT_SHADOW_WRITE`:

```sh
UNIT_ALL=1 UNIT_SHADOW_DIR="$HOME/.cache/pronto/unit-shadow" UNIT_SHADOW_SCOPE=plugins/local \
  UNIT_SHADOW_WRITE=1 deno test --no-config -A tests/unit.ts -- fingerprint
```

`prediction=hit actual=pass result=verified` means the reader ran every case and reproduced the
writer's inputs. Without `UNIT_BASELINE_DIR`, shadow mode forces execution even without `UNIT_ALL`.
With it, a PR skips only as the section above says. A writer quarantines a hit
that fails or observes different stable inputs. A green run without stable observations is discarded.
A reader reports `disagree` without changing trusted state. Writers prune records after seven days.
Busy or expired leases never authorize publication. A missing or broken store or baseline runs the suite,
so the real exit stays in charge.

The static slot adds scope, target and tool fingerprints to the local selector's inputs. Readers
resolve hashed dependency names locally and recheck their aggregate SHA. Commands, remote access,
unresolved paths and nonempty variables outside the machine's allowlist prevent publication.
Never share `.task/unit`: those local records can include command arguments and absolute paths.

This repository restores one GitHub Actions snapshot before host vetting. PRs only read, and reuse it
only when its key exists on main: a PR's own cache scope can hold a key with the same prefix.
For commands with subprocesses, `.github/scripts/check-shadow.cue` declares the source trees
and shared inputs. `check-shadow.js` fingerprints their names, modes, links and contents before
and after the command, including the workflow, tool pins and runner image version. The three
declared unit suites also fingerprint the exported cases. Other suites still use observed inputs.
The machine suite includes the local `devflow/schema.cue`. Its `flakeBoardPin` case also
fetches `origin/main` and compares that remote schema with the pinned commit. That live
comparison sits outside the fingerprint and must always run, even on a predicted hit.

The node release groups have a separate reuse policy. Set the
repository variable `NODE_RELEASE_REUSE` to `off` to force execution. Main, `UNIT_ALL`,
`SCENARIOS_ALL` and release rehearsals always run everything. Other checks, including
the engine contracts, still run on a hit.

`release_test.nu --plan` checks each case has one owner and reports each group's inputs.
Nu reports the modules each group loads, including transitive test helpers. For data
read at runtime, `release_groups.cue` names the readers. For example, a game fixture
edit reruns `tenant`, `tenant-release`, `push` and `release`. Keep fixture copies,
test package exports and host reads behind `release-input` so a new reader missing
from the inventory fails its group, and `--plan` fails on a line of `release_test.nu`
or the group and helper files that reads guarded data without `release-input`. Shared
engine code, unassigned files and every root or nested engine module belong to every
group. An invalid plan runs the original full command.

Before the engine runs, CI checks the restored key belongs to a main push of this
repository's CI workflow. Each skip needs matching inputs in both that cache and
the latest successful main run's artifact. An independent change can advance the
base without losing passes. A failed main rerun on the same inputs quarantines the
group even while the artifact is green. Missing provenance, a workflow, tool or
inventory change, or an unknown path forces a full run. Outside
the engine, only the directories and exact paths reviewed in `check-shadow.cue`
can change without invalidating every group. These include `machine/`, the harness
templates, the root README, `bin/pronto-factory` and named unit files; the selector
and store that CI imports remain shared. The summary names the setting or paths
that forced a full run, or the groups that read each changed input.

Before each group that runs, CI resets access times on exempt tracked files and
their parent directories up to but excluding the repository root. Reading a file
or listing a directory, even a mixed one like `bin`, fails the group and prevents
publication. The trap cannot see existence checks (`stat`), reads from Git objects
(`git show HEAD:path`), or listings of the repository root. If the canary cannot
detect both file reads and directory listings on the checkout filesystem, CI warns
once and runs every group without reusing or publishing passes. A failed main
rerun still quarantines a matching pass.

CI installs the tools and resolves fixture modules before comparing any group. It hashes
the installed tools, runtimes and CUE cache, then runs against that cache offline. The
release summary reports actual skips and wall time including planning. On eligible PRs,
`cold` means there was no fresh green for this group in the reusable format, even if a
cache restored. `invalidated` means a fresh green had different inputs. Compare with
a full run on the same inputs. `potential_seconds` measures executed hits only.

Main checks run in parallel and upload their verdicts, even on test failure. Only the publisher
queues: it merges those verdicts into the latest snapshot by workflow run number and attempt.
Quarantine wins in either order. Its seven days start when it is set; seeing it again does not
refresh the timestamp. If restore misses, the publisher seeds only after the caches API confirms
there are no matching main snapshots. Eviction (seven days unused or cache capacity pressure) can
erase quarantines as well as greens. Without a restored snapshot, PRs run all unit suites.
Refresh the machine here with
`cue export ./harness/export -e files | jq -j '.["tests/unit/shadow.json"].text' > tests/unit/shadow.json`.

## Picking unit chunks (pick.ts)

For a modular app (one with `modules/chunks.json`, PRONTO-3760), `tests/unit/pick.ts` says which unit chunks a change needs. Run it from the app's folder:

```sh
deno run -A tests/unit/pick.ts [--base <ref>]
```

It prints one JSON object, `{"chunks": [...], "suites": [...] | "all", "why": {<chunk>: <reason>}}`. The base is `origin/main` unless `--base` names another; the files are `git diff --name-only <merge-base>...HEAD` inside the app. `FORCE` set to anything prints `suites: "all"`. The rule is `touched()` in `tests/unit/select.js`: a chunk is selected for its own files (`modules/<chunk>/`, its suites' `tests/unit/<suite>.cue`), a changed export (`exports` in chunks.json) in its reach, a changed file a green record under `.task/unit` (under 7 days old) of one of its suites read, or a suite with no record. The reach of a chunk is itself, what it `needs` and `reads` and the schema (`reachOf()`); `app.reads` joins the app chunk's reach only, each chunk selecting on the modules its own `reads` list. A file of the app that no module owns and no green record names selects every chunk, because a child process may import it unrecorded; the `.md` files, `tests/scenarios/**`, `journal/**`, `docs/**`, `.gitignore`, the bundle's hash `hatch-src/.bundle-sha`, pronto's `.pronto/facts/**` and the images' `.bayt/Dockerfile*` are not inputs of a whole run and are exempt (`nonInputs` in select.js, globs), from this rule and from the select-everything list; a suite that reads one records the read, which selects its chunk. Files under `modules/` are exempt too, since a module owns them, and so is `modules/chunks.json`, whose exports the export rule already judged. A changed file outside the app selects the chunk of the suite whose record names it by its `../` path; a file outside with no record is still ignored, apart from tool pins and `.github/`.

Everything runs (`suites: "all"`) when the change cannot be judged narrowly:
- no chunks.json at the merge base, or `.task/unit` cannot be read, or git cannot say;
- a change to chunks.json beyond its `exports`, or to a file of `app.shared`;
- a toolchain, harness or modules-tooling file: mise.lock, .mise.toml, deno.json(c), deno.lock, package.json, hatch-src/package*.json, cue.mod/, saytw, program.cue, .say.cue, .bayt/, tests/unit.ts, tests/unit/{select.js,pick.ts,schema.cue,suites.cue,registry.js}, tests/scenarios/{schema.cue,select.ts}, modules/{modules.cue,modules_plugin.cue,build.nu,lint.ts,schema/}, spec/schema.js.

An app without `modules/chunks.json` is not modular: the output is `{"suites":"all"}`, and the scenarios are selected as ever.

`UNIT_SUITES=-` names no suite: every suite prints `not this chunk` and exits 0 (unset or empty still means all).

```sh
deno run -A tests/unit/pick.ts lint [--suggest]
```

Exits 0 when clean (and with no chunks.json), else 1 with a line a violation on stderr. Two checks:
1. A suite's reach, as `tests/unit.ts` keys it (the registry's graph, the namespaces its cases call; `app.shared` files are not entered): a reached `hatch-src/src/spec/<m>.js`, `spec/joined/<m>.json` or `modules/<m>/...` whose module is not in its chunk's reach fails as `suite <s> (chunk <X>) reaches <file>, module <m> is not in its reach; add <m> to modules.<X>.reads`.
2. A scenario (tests/scenarios/*.cue) declares `module`, a chunk of chunks.json, or fails as `scenario <id> names no module that is a chunk`; each `/crud/<n>` or `/crud/rpc/<n>` in an http step maps through `sql[<n>]` to a module that must be in the reach of its module, or `scenario <id> reads <n>, module <m> is not in the reach of its module <module>`.

`--suggest` prints the `modules.<X>.reads += <m>` that would fix each violation instead, and exits 0.

By hand (`INTEGRATE_LOCAL_DRIVERS=all`), `tests/scenarios/select.ts` reports when the existing rules select a scenario even though its module was untouched. A module label alone never permits reuse. The scenario's `module?` field is in `tests/scenarios/schema.cue`.

The cases for `touched()`, `reachOf()` and `UNIT_SUITES=-` are in `tests/unit/harness_select.cue` (suite `harness`).

## Tests

Unit suites run by name (`deno test --allow-read --allow-env --allow-run tests/unit.ts -- <suite>`); `UNIT_SUITES="a b"`, space or comma separated, runs only those suites and any other prints a `not this chunk (UNIT_SUITES)` line and exits 0.

`cue vet -c ./harness` holds the host to [`tests.cue`](tests.cue): the six files every app gets,
the scenarios' files only with scenarios, none seeded, no header. ci writes the harness into a
scratch app and compares each file with `cmp`.
