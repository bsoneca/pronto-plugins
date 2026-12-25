# release-cron

Releases a pronto app to production from `main` on the operator's Mac, so nobody has to ask for a
release: it releases, waits an hour, then releases again. launchd wakes it every 10 minutes
(`poll`), and a wake starts a run once `gap` (60 min by default; an app sets its own in
release_cron.cue) has passed since the end of the last run that released or failed. A skipped run leaves no gap, so a new merge doesn't wait an hour. Nor does one after a
failure: once main has moved past the commit a run failed on, the next wake starts a run; a
retry of the same commit waits the gap.

## What it adds

- `release-cron/release-cron.ts`, the driver (Deno), and `release-cron/cron.js`, its rules, pure and
  held by the cases in [`tests/unit/cron.cue`](../tests/unit/cron.cue). Both regenerated.
- `release_cron_plugin.cue`: `#Cron` and `#Probe` in the app's package, holding `releaseCron` to
  them with their defaults. Regenerated.
- `release_cron.cue`, seeded once, then the app's own: what it watches and what production must
  answer.

The app needs what a run calls: `./saytw verify@local` (its rehearsal) and `./saytw release@gcp`
([gcp](../gcp/README.md)), with `GCP` (project, region, service, name, and domain when one is mapped: without it the probes ask the service's run.app address) in its `release.cue`.

## Use

From a pronto app:

```sh
<this repo>/bin/pronto-release-cron .
deno run -A release-cron/release-cron.ts <app> install
```

Bonk Chess (bsoneca/pronto's `apps/brawl-chess`) is the first: its `release_cron.cue` probes `/`, a
`/player/<id>` link preview and `/table/<unknown room>`. Other apps may set two fields Bonk Chess
leaves at their defaults:

- `ready: [...string]`: Cloud Run services, besides the app's own, that must be Ready in confirm
  (none by default).
- `holder: "verify@local"`: the `what` in a slot's owner line (`tests/slot.ts` writes `<pid> <ISO>
  <app dir> <what> (weight <w>)`) that marks the rehearsal's main slot. An app whose `verify@local` ends in
  `./saytw integrate@local` sets `holder: "./saytw integrate@local"` (read as
  `rehearsal.holder`, below).
- For an app with a command target, the rehearsal's env carries `REHEARSE_LIVE=<the commit that serves>` (never for Cloud Run apps), read once when the rehearsal is started, before its slot wait (20 s at most, no retries; a failed read leaves it out), and, for every app (Cloud Run included), `REHEARSE_COMMIT=<the commit it rehearses>`. Both are provided for the rehearsal's selection. `releaseCron.rehearsal.select` (`"off"` by default, `"shadow"`, `"on"`; PRONTO-3381) adds `REHEARSE_SELECT=shadow` to that env: the rehearse command will compute and log (PRONTO-3381's app half; nothing reads it yet) which scenarios the harness's `rehearsalPlan` would skip and still runs every one, counting what it would have missed. The env carries none of the runner's `SCENARIOS_LEDGER*`, `SCENARIOS_REUSE`, `SCENARIOS_BASE` or `ONLY_ABSENT`: the rehearse command sets `SCENARIOS_LEDGER*` itself, inside the child, on the last slowed pass alone. `"on"` is accepted and behaves as `"shadow"` until the follow-up change that lets a selection skip.

## What an app chooses

Everything below is a field of `releaseCron` with a default that is what an app got before it
existed, so an app that names none of them runs as it did.

- `scheduler`: `{kind: "launchd"}` (the default; the LaunchAgent above), `{kind: "systemd"}` or
  `{kind: "actions"}`. `systemd`: `install` writes `~/.config/systemd/user/<label>.service` (a
  oneshot that runs the script) and `.timer` (`OnUnitActiveSec` = `poll` minutes, `OnBootSec=1min`),
  then `systemctl --user daemon-reload` and `systemctl --user enable --now <label>.timer`;
  `uninstall` disables the timer and removes both. `actions`: `install` writes nothing and says
  that the app's workflow runs `release-cron.ts <app> run` (see "Started by CD"). The units and
  the plist are rendered by pure functions of `cron.js` (`systemdUnits`, `plist`).
- `target`: `{kind: "cloud-run"}` (the default: release.cue's GCP, `./saytw release@gcp`, Cloud Run's
  traffic) or `{kind: "command", release, serving, origin, preview?}` (see "An app off Cloud Run").
  A `target` that names no `kind` is a command's, so an existing one loads unchanged.
- `rehearsal`: `{command: ["./saytw", "verify@local"], slot: true, holder: "verify@local"}`. `command`
  is the rehearsal, run in the app's folder (null: none, the release follows the schedule alone);
  `slot: false` runs it without waiting for a slot of the pool; `holder` is the `what` above, which
  the top-level `holder` still sets. `GCP.rehearsal` (the cloud's) replaces it, as before.
- `notify`: who is told of a bisect's culprit and of the scenarios that flaked or failed new:
  `{kind: "none"}` (the default: the log alone), `{kind: "github-comment"}` (a comment on the pull
  request) or `{kind: "claude-session", lead, notes}` (that comment, a notes file in the author
  session's folder when the PR body names one, else `lead`'s, under `~/<notes>`, and a macOS
  notification, on darwin only). `lead` has no default. An app that still sets `bisect.lead` or
  `bisect.notes` is read as a `claude-session` with them.
- `hooks`: `[{on: "released", command: [...]}]`. After a confirmed release, each hook runs in the
  run's worktree with `<worktree> <app> <commit>` appended to its command (a first word of `deno` is
  the deno running the script; `cue` is found as mise's newest when the PATH has none). A hook that
  fails is logged and recorded (`hooks` in runs.jsonl) and never changes the run's outcome. The dev
  flow's board, which tells the app's Merged issues whose pull request the release holds that they
  are Live, is one:

  ```cue
  releaseCron: hooks: [{on: "released", command: ["deno", "run", "-A",
  	"--reload=https://raw.githubusercontent.com/bsoneca/pronto-plugins/main/devflow/",
  	"https://raw.githubusercontent.com/bsoneca/pronto-plugins/main/devflow/hook.ts", "released"]}]
  ```

- `flagsReleased`: the command that records which flags the served release reads (pronto-flags'
  `released`, which writes `released.json` beside the live flags so a `pronto-flags push` keeps a
  flag the release still reads: PRONTO-680), run in the run's worktree with the app's folder
  appended, once production serves the release's commit and when a run finds main already serving.
  A failure is logged and kept in the run's `flagsReleased`; it never changes the run's outcome or the revision kept in the ledger, but the job exits nonzero (`flagsExit`), so CD sees it, and the next wake writes the marker again on the already-serving path without redeploying. Null by default.

## A run

1. **prepare**: main is fetched into the run's own worktree (`~/.cache/pronto/release-cron/<app>/wt`,
   never a checkout a person or session works in), reset to `refs/release-cron/<app>/main` (the app's own ref, so no two apps' fetches write one ref: PRONTO-962, of a bare repository of its own, `~/pronto-release-cron/<app>/repo.git`, made once from the clone the script is in and fetched from origin's address, PRONTO-4379: a checkout registered in a runner's clone read the token that clone's config holds while a job's checkout runs, and went with the runner's folder; one an earlier release-cron registered there is made again in it) and cleaned. Main
   is compared with the commit of the newest run that **released** (`runs.jsonl`), while the
   revision it confirmed still takes 100% of the traffic. When nothing under the app's `watch`
   paths (the app's folder by default) changed since that commit, the run **skips**. A failed
   run is never that commit, even when its release went live: its change is released again. With
   no such run, or another revision serving (a rollback, a release from elsewhere), it releases.
2. **slot**: `./saytw verify@local` waits for its slot in the machine's pool (`tests/slot.ts`),
   with `STACK_PRIORITY=release`: its claim goes to the head of the line, ahead of every waiting
   gate or launch (an app's `slot.ts` without priorities keeps it first come, first served).
   It waits for the slot as long as it takes (no limit); the run's lock keeps another run from
   starting meanwhile, and the log says it is still waiting every 5 minutes.
3. **rehearse**: the rehearsal, to its verdict (no limit unless the app sets one: below). An ordinary scenario failure is not
   retried (no `RETRY_FAILED`): one failure fails the pass, and only a wedged browser is run again
   (pronto's docs/release-cron.md).
   A failed rehearsal never releases: the run is **failed**. The next run on the same tree
   reruns only the checks that failed, because the rehearsal keeps the ones that passed per tree.
   **Cloud rehearsal**: when the app's `release.cue` names `GCP.rehearsal` (a Cloud Run job, see
   pronto's docs/release-targets.md#gcp), steps 2 and 3 are one: nothing heavy runs here, no slot is
   taken, and `release@gcp` runs the rehearsal in the cloud against the rc preview. The run's
   record then carries the job's minutes and its cost (vCPU- and GiB-seconds at Cloud Run's
   prices), shown in the log line and by `report`, which prices it per run and per month at 16
   releases a day.
   **Ceiling** (PRONTO-990, optional): an app may set `releaseCron.rehearsal.ceiling`, in minutes (10 at the least), the most the rehearsal runs after it holds its slot. Unset (the
   default, and Studio) there is no ceiling. The running time is added up every few seconds, each tick counting at most twice its length, so a sleeping machine or a clock that jumped
   does not count; the wait for the slot does not count either (an app whose `rehearsal.slot` is false counts from the start). Past it the driver ends the rehearsal's own process tree
   (the child it started and what that started, no other process) as a signal does, with the rehearsal's teardown grace (5 minutes), and the run fails with the cause `hung`:
   `the rehearsal outran its ceiling (it ran N min after its slot, the ceiling is M min) and was ended: nothing released`. `hung` follows the no-verdict path (never bisected), is told to
   `notify`, and the record carries `hung: {ranMin, ceilingMin, exit, lastLines}`, the rehearsal's last 40 lines, since the log is rotated.
   **How a stop ends** (the ceiling's, a failed preview beside the rehearsal, and a signal to the driver alike): the child's tree is read, with each process's start time, before TERM and
   every 250 ms while the grace runs, from the child's root and from each process already read that is still there (one that outlived its parent and started more). The run then waits until
   the processes read are gone or the grace is over, and KILLs the ones left (by pid and start time, and the child's own group while it is still the child's), whether or not they hold the
   output, before the run goes on and before its lock is given back. A process read is signalled only while its start time is the one read (`ps` runs in UTC and the C locale, so a change of the machine's zone or language is not a change of start time), so a pid
   another process has taken since is never touched. The child's own pid is its to signal until it ends; a child that has ended (been waited for) is never signalled, whatever a process of that pid
   shows, so a stop that comes late (a signal's, after the ceiling's) does not reach it, while a root that has ended but whose output is still held is still stopped (its grace and the pipes' wait bound the run). A reading of the processes that fails (`ps` exits nonzero or lists
   nothing) is not "nothing is left": it is tried 3 times, then taken as every process read still being there until the grace is over (the lock waits), and a child that has not ended is
   KILLed by its own group then. The output pipes are waited for no longer than the grace and 10 s, so a
   process that left the tree and the group after TERM (out of reach: it stays, and the log says its output is still held) does not hold the run either. A log that cannot be written
   ends the step with that error, after the child it was running is stopped (its teardown grace, for the rehearsal) and settled; the preview's `up` and `down` are never stopped for it: their
   output is read and dropped, and the error goes up when they have exited.
   **The preview's environment** (PRONTO-1076): `up` and `down` run with `STACK_PRIORITY=release` and the run's own slot wait (the plugin never sets `STACK_WAIT_MINUTES`: an app that wants a long wait sets it itself).
   `up` alone gets `RELEASE_CRON_PREVIEW_CANCEL=<state>/preview.cancel.<pid>`, the run's own marker: removed before `up` starts (any failure but "not found" fails the preview before `up`, as `previewNotStarted`, a cause that is no verdict of the tree, so nothing is bisected), written when the preview is cancelled (the rehearsal beside it failed first, or a signal came) and removed again after `down`; the markers of runs that are gone are removed at the next preview's start.
   The driver sets no `STACK_CANCEL_FILE`. The app's `up` sets it, from `RELEASE_CRON_PREVIEW_CANCEL`, on the one command that may be cancelled (its kill rehearsal, say; the slot claim of that command is the one that queues): harness `slot.ts` then gives that claim up with exit 75 and a message when the file exists, before its first try, while it queues, and after it was granted (the slot is given back), and the driver reads the 75 of a stopped run as the cancel, not a new failure. `slot.ts` does not pass `STACK_CANCEL_FILE` to the command it admits, so a claim that command starts never gives up halfway through a deploy.
   **3b. android** (optional, `releaseCron.android.command`): once the rehearsal passed, the app's phone
   scenarios on an emulator, run in the app's folder (no limit; the rehearsal's ceiling does not apply to it). Its exit says pass or
   fail; a failure ends the run **failed** with cause `androidFailed` (`the android step failed (exit N): <scenarios>: nothing
   released`) and its bisect says "not bisected", since the bisect's check (`integrate@local`) runs no
   emulator. Where release-cron does not run on a Mac the step is skipped and the log says so; the
   release goes on. `RELEASE_CRON_DRY=android` runs only this step (no rehearsal, no preview) and ends
   `dry` with its exit code, leaving `last` and the gap as they were and starting no bisect. A dry android run holds the app's lock while it runs, so a run cd starts meanwhile is skipped.
   The step runs in an allowlisted environment (`androidEnv` in cron.js, `clearEnv`): PATH, HOME, the Android SDK, Java, gradle, mise, sayt, `STACK_*` and `PRONTO_*`, never a token or a credential (`GH_TOKEN`, the Google credentials, `CLOUDFLARE_API_TOKEN`).
4. **pre-release**: a `target`'s `preRelease` (a command, a step of its own: `releaseCron.steps.preRelease`, `pre-release`), run right before the release on the tree the
   rehearsal passed, with the run's environment and `STACK_PRIORITY=release`, in the app's folder of the run's checkout, with no time limit of its own (an `ssh` in it carries
   `ServerAliveInterval`, as the release's does). Any non-zero exit, whatever the number, means nothing is released and says nothing of the tree: the run ends `failed` with the cause
   `preReleaseRefused`, and the bisect never takes it up. A check that changed HEAD, the files `git status --porcelain` lists, or what `git diff HEAD` shows is refused the same way (files git ignores are not covered, and a change to the content of a file that was already untracked is not seen), and so is a tree whose `git rev-parse`, `git status` or `git diff` cannot be read: that too is `preReleaseRefused`, never a failed run with no cause. The release command's own exit 3 is not
   read like this (the node engine exits 3 after a release that landed), which is why the check is its own step. The run is a failed run for the gap: it is recorded with its commit, the
   next run waits the gap, and a later change to the app (main moving past that commit by a change that concerns it) waives it, as for any failed run. Studio's apt snapshot age
   is such a check (PRONTO-854, PRONTO-933); Bonk Chess sets none.
5. **release**: `./saytw release@gcp` on the same tree, which reuses the rehearsal's local-gate
   pass and skips the rc preview unless a deploy-shaped file changed.
6. **confirm**: the new revision takes 100% of the traffic and its live record is this tree's,
   each service in `ready` (Bonk Chess: `<service>-render`) is Ready, and the app's `probes` answer as expected (Bonk Chess: `/`, a
   `/player/<id>` link preview with `WhatsApp/2.23`, and `/table/<unknown room>`, which the
   renderer answers with 404). Retried until it is confirmed (no limit); every 5 minutes the log says what is still wrong. A release that changed
   nothing Cloud Run runs (tests, config) keeps the revision, and the log says so: `same image,
   nothing served changed`.

7. **notes**: when the revision is new and the app has [release-notes](../release-notes/README.md),
   its GitHub Release is made (`release-notes/release-notes.ts <app> publish <revision>`). The run
   records `notes` (`published` or `failed (exit N)`) and its outcome never changes with it.

8. **source maps**: when the revision is new and the app has [pronto-errors](../errors/README.md)
   `errors/sourcemaps.ts`, its bundles are built again from the tree released, with their maps, and
   sent to GlitchTip (`errors/sourcemaps.ts upload`). The run records `maps` (`sent` or `failed (exit N)`)
   and its outcome never changes with it.

9. **hooks**: `releaseCron.hooks` on `released`, as above.

Each step's output goes to `runs/<start>.log`. Each run appends one line to `release-cron.log`
(and the same as JSON to `runs.jsonl`). Every time a person reads there (the line, the log's name,
the `paused` file) is Brasília's, with its offset (`cron.js`'s `local`):

```
2026-01-02T03:04:05-03:00 demo released 0123abcd demo-00001-abc: 30.0 min = prepare 0.5, slot 0.0, rehearse 18.0, release 11.0, confirm 0.5
```

## Measured, every release

The reasons release-cron itself gives a failed run are declared once, as `releaseCron.causes` (schema.cue; fixed, like `steps`, and tested in
tests.cue): `noVerdict` "the rehearsal gave no verdict", `rehearsalFailed` "the rehearsal failed", `rehearsalStopped` "the rehearsal was stopped",
`previewFailed` "the release preview failed", `previewStopped` "the preview was stopped", `previewNotStarted` "the preview could not be started", `endedBeforeSlot` "ended before its slot", `signal`
"stopped by a signal", `treeMoved` "the run's tree moved", `androidFailed` "the android step failed", `preReleaseRefused` "the pre-release check refused" and `hung` "the rehearsal outran its ceiling". `release-cron.ts` and `cron.js` build a run's `why` from these phrases (`failureOf` in `cron.js` chooses the reason and key), importing them from `release-cron/causes.js`, which `host.cue` emits from the schema (tests.cue checks the committed file is that text; it is written into the app beside `cron.js`), so neither loads the config for them. The
record carries the key beside it as `run.cause` (`"noVerdict"`, `"rehearsalStopped"`, ...): a reader (the bisect, pronto's tools/metrics) matches
the key; a record written before `cause` existed is read by its `why` and the phrases above. `why` is unchanged, byte for byte.

Each run records its steps, and inside them where the time went: the rehearsal's queue wait
and each check (`~/.cache/pronto/rehearsals/<app>.jsonl`), and the release's phases
(lock, rc, stage, schema, deploy, from `~/.cache/pronto/releases/<name>.jsonl`), as
`detail` in `runs.jsonl`, plus the scenarios that flaked. `report` lists every release and
compares the newest's phases with the median of the ones before, slowest first. The next
change to the release goes where the time is, and the next run's report shows whether it
helped.

No step has a time limit, and none is ever killed for its time, unless the app sets the rehearsal's ceiling (step 3: unset by default, and Studio does not set it): a stuck step must be seen, not
stopped. While a step runs, the run's log (`<state>/runs/<start>.log`) gets a line every 5 minutes
saying it is still running and how long into the run it is (confirm says what is still wrong), and
each step's minutes stay in `runs.jsonl` and `report`, so the slowest phase still shows. Only the
short calls inside prepare (`git fetch`, `gcloud describe`) keep their own hang guards of a few
minutes; a signal (launchd's, `kill`) still stops the run's children, but never a preview's `up` (that would only kill the local ssh, leaving the node running release@k8s): the probes are skipped, `down` runs once `up` has ended, and the lock goes only then. Because nothing ends a stuck
run, stop it by hand (`kill <pid in <state>/lock/pid>`). An app's old `minutes` in release_cron.cue is still accepted but ignored; delete it. There's no overall budget. Runs never overlap:
launchd never starts a job while it's still running, and a lock (`<state>/lock`, a symlink to a staging directory beside it that already holds the run's pid: `symlink(2)` refuses anything at the path, so it never replaces a directory the base driver has just made with `mkdir`, and that driver's `mkdir` fails on the link and reads the pid through it; a holder is dead only when `kill -0` says ESRCH (EPERM is alive, any other error stops the run); a dead holder's lock, when it is a symlink (an older driver's directory or file is never recovered, see below), is removed under an exclusive flock (`<state>/lock.recover.flock`, which goes with the process), only if it is still the one observed, and a holder that cannot be read, a directory with no pid after 10 s, or any other ambiguity stops the run with an error naming the path, for a person to clear; a lock that the run holds and cannot give back is an error too; the release preview's record `<state>/lock.preview` is written, whole, under the lock and before the preview's `up` starts, and removed only after `down` exited 0: a run killed meanwhile leaves it, and the next run that takes the lock gives the lock back and stops (nonzero) naming the record and the cleanup (run its `down`, then delete it); the record is never deleted automatically, readable or not) skips a run started by hand while another is going.

## When the preview runs

An app with a `target.preview` chooses `when` (the field of `preview`, default `"after"`):

- `"after"` (the default): as above, once the rehearsal and the android step passed. A preview that fails has cost a full rehearsal first.
- `"first"`: before the rehearsal takes its slot. A preview that fails ends the run `failed` (a red verdict, as any preview failure) and no
  rehearsal was paid for.
- `"beside"`: the preview starts when the rehearsal starts, and the two run at the same time, the first to fail stopping the other
  (`besideOutcome` in `cron.js`):
  - the preview fails first: the rehearsal's process group is stopped (TERM, then KILL after 300 s so `rehearse.ts` and integrate@k8s tear
    down their stacks and cluster; a signal to the run gives 60 s; the rehearsal records `stopped`, which is no verdict) and the run ends
    `failed`, `the release preview failed: ...; the rehearsal was stopped: nothing released`. That is never bisected (it says nothing of a commit);
  - the rehearsal fails first: the preview's `up` is never cancelled (stopping it would only kill the local ssh, leaving the remote
    release running while `down` starts in the same worktree), so it runs to its end (Bonk Chess's `up` ends with the kill rehearsal, which
    is acceptable); the waits and probes after it are skipped and `down` runs. A failed `down` is tried again after 15 s, 30 s and 60 s (it is idempotent, and ssh's own failure, exit 255, is a dropped connection, not a verdict on the preview), then logged and added to the run's reason.
    The run ends with the rehearsal's own reason, red or no verdict, bisected as ever;
  - both passed: the android step, then the release, once `git rev-parse HEAD` in the run's worktree is still the commit both started from
    (else the run fails, nothing released). `"first"` makes the same check.

  The run's lock covers both, so there is still one release per app. The record has one step for the overlap, `rehearse+preview` (`releaseCron.steps.beside`, the names of every step are declared there) (their wall
  time, so `report`'s sum counts it once), and `run.beside = {slot, rehearse, preview, first}`: `slot` is the rehearsal's slot wait in seconds (from its claim to its
  admission, as the `slot` step is for a run that is not beside, which the overlap writes no step for; `besideTimes` in `cron.js`;
  when the slot was never seen, a rehearsal that passed counts its whole time as `rehearse` (every check was already green) and one that
  did not counts it as `slot`, where a run that is not beside counts both as `slot`),
  `rehearse` its run time in seconds (admission to its end), `preview` the preview's seconds to its end (from the start of both),
  and `first` which ended first. A rehearsal that ended before it had a slot is all `slot`, `rehearse: 0`; one that needed none
  (nothing to wait for, or every check already green for the tree) has `slot: 0`. `release-active` names the phase `rehearse+preview`.

## The release holds the machine

While a run works it keeps `~/.cache/pronto/release-active` (`RELEASE_ACTIVE` names another), one
line of JSON: `{"app":"<app>","pid":<the run's pid>,"started":"<ISO>","phase":"slot|rehearse|release|confirm"}`.
The run writes it (to a temporary file, then renamed) as it enters `slot`, updates `phase` at each
step and removes it when it ends, on every outcome and on a signal. A file whose pid is not alive
(`kill -0`) is stale: a reader ignores it and may delete it.

A job on this Mac checks the file before it starts heavy work and between units of work, and while
it is live starts nothing new: it waits, polling every 30 s. An app's `tests/slot.ts` does this for
every claim without `STACK_PRIORITY=release`; the run's own rehearsal and release carry it, so they
are admitted as before. Work already running keeps its slots. There is one file for the machine: when
releases of two apps overlap, the first run keeps it and the other takes it at its next phase.

`tests/slot.ts` holds the machine for a release too (PRONTO-894): while a release claim holds a slot or
waits, other weighted claims wait. While the release holds a slot and no release waits for one, a claim
is admitted beside it while the machine's load1 is under `STACK_HOLD_LOAD` (one per core) and its weight
fits the budget (`besideRelease`; the owner's rule: admit while there is room).

## A failed run is bisected

A run that **failed** names the commit that broke it and reports it; bisect never reverts a merged
pull request (the user decided against automatic reverts). As it ends (after giving the machine back) it
starts `release-cron.ts <app> bisect` as a process of its own, one at a time (`bisect/lock`), in its
own checkout (`bisect/wt`, never the run's `wt`); `bisect [--dry] [<run's start>]` does it by hand,
`--dry` runs nothing, tells nobody and writes nothing, and `--no-notify` runs the checks and records them but tells nobody. `gh` (and the push) use the run's own login. Under launchd that is the machine owner's gh login, and bisect is detached. Under CD (`GITHUB_ACTIONS`) it is the release job's `GH_TOKEN`: a runner started with `SessionCreate` cannot reach the owner's login in the keychain, and the token dies with the job. So there bisect runs in the foreground once the run's lock is let go, and the job lasts until bisect ends.

On Linux the bisect is a systemd user unit (`<label>-bisect`), which does not get the mounts of the runner's service: a service may map its own deno and mise over files that are empty everywhere else, so the unit would
exit 126 on them. The run puts what is real outside those mounts under `bisect/bin` (a link to the mount's source file when `/proc/self/mountinfo` names it and it is the same file, else a copy renamed into place, at every start;
each is run with `--version` first), starts the unit with that deno and with `bisect/bin` first on its PATH, and sends the unit's output to `bisect/bisect.log` (private, emptied at each start). For a few seconds after
the start the run reads the unit's state: one that ended at once is said in the run's output with its exit and the log's name, and told through `notify` (never the log's text); one that finished with exit 0 or is going
is not; one that cannot be read is said as unknown. None of it fails or delays the run past those seconds. A bisect unit still going from an earlier run is left alone (said, nothing started, its log kept). A tool is resolved to its real path first; with no readable mount table, or inside a directory mounted from elsewhere, it is copied, and each is staged under its own name (mise acts by the name it is called by) before it is renamed into place. Where there is no systemd user manager the bisect is detached as on a Mac.

A bisect started by a cd run reads no GitHub login: the job's token is not handed on (it ends with the job) and the login Keychain is locked with the screen, so git's osxkeychain helper fails with -25308
(PRONTO-888). Its opening fetch then says so and goes on with the commits the failed run fetched into the same repository (`keychainLocked` in `cron.js`); any other fetch failure still stops it.
A squash's trailing `(#N)` is read before the merge form: a squash of a branch titled `Merge pull request #12 …` is its own pull request's, not #12's.

1. The range is the first-parent merges of `main` between the newest run that released and the
   failed run's commit. The failure's signature is its kind (`release`: release@gcp or its confirm;
   else `rehearsal`) and the scenarios its output marks `✗ <name> (…s) at step`.
2. Each merge is read from the records first, as good, bad or unknown: for a failure that names no scenario, pronto's release records
   (`~/.cache/pronto/releases/`: live is good, a failed rc test run bad) for a release failure, the
   rehearsal records (`~/.cache/pronto/rehearsals/`: passed, failed) for a rehearsal failure, a dirty
   tree none; for a failure that names scenarios those records say nothing (they do not say which scenarios ran), so only the verdicts earlier bisects ran count (the same ledger for both: `bisect/verdicts.v3.jsonl`, the v3 ledger: a verdict an older rule saved is never
   read, and the ledger holds `good`, `bad` and `skip`, and a line that cannot be read (an append cut off, two records run together) is skipped and said in the process's output (once per line; the automatic bisect's goes to `bisect/bisect.log` on Linux, nowhere elsewhere), told through `notify` once per set of damaged lines (`bisect/damage-told.jsonl` keeps the sets told), and recorded as `damaged` in the bisect's record: the verdicts that can be read are kept, and a damaged line is neither good nor bad. A damaged `runs.jsonl` line after the last release the bisect read may have been a newer release, so the bisect names nobody and records nothing (the next readable release clears it); a damaged verdict line after verdicts a culprit rests on does the same, for it may hold the newer verdict of a commit. An append starts a line of its own after a tail with no newline, so one torn write damages one line only; a ledger file that cannot be read at all still stops the bisect unrecorded). `runs.jsonl`, `bisect/bisects.jsonl`, `bisect/inconclusive.jsonl` and `flaked.jsonl` are read and appended the same way, and the records of others' files (the rehearsals', the releases') are read the same way: a damaged line is said once per process, skipped and read as no record, never as a run, a settled bisect or a try; a file that cannot be read at all is said and read as empty (`inconclusive.jsonl`'s still stops the bisect).
3. For the middle merge the records leave unknown, `./saytw setup` runs first in that commit's tree (the bisect's checkout is kept across checks, and only setup fetches what a moved pin needs, such as the PGlite runtime:
   a check without it fails on that and would blame an innocent commit; a failed setup is inconclusive, below. Setup runs under the check's own beat and watch, so a run that takes the lock meanwhile is yielded to, and under a 30-minute ceiling that ends its whole process group: one that never ends would hold the bisect's lock for ever), then `#Cron.bisect.command` (`./saytw integrate@local`)
   runs in that commit's tree with `ONLY=<the failed scenarios>`, `SCENARIOS_ALL=1` and `SLOW=1`, as a plain claim on the
   machine's slots (the app's `tests/slot.ts`): it waits for release-active like any job, never holds
   it, never carries `STACK_PRIORITY=release`. Neither a check nor the bisect has a time limit (an old `bisect.minutes` or
   `bisect.check` is accepted and ignored; the bisect log says every 5 minutes that a check is still running). Every failure first runs it on the failing commit, and only a check that fails there too is bisected. A release failure that passes there shows only in the cloud: nothing is bisected and the range is told to the lead. A rehearsal failure that passes there came from the run's conditions (a service stopped from outside the stack, as when every flagd on the machine was killed mid-rehearsal), not from a commit: no pull request is named, and the lead is told so. A cloud-only failure (the
   rc preview) is approximated by the same scenarios run locally.
   What a check is judged by:
   - The check starts clean: nothing inherited narrows or hands it off (`ONLY`, `ONLY_ABSENT`, a scenario queue, a slot or
     stack, `FLAG*`, `INTEGRATE_LOCAL_DRIVERS`), so it never stamps the tree for a release.
   - A named failure is judged by the scenarios' own verdict (`SCENARIOS_VERDICT`, a private temp dir) alone: bad when a named
     scenario failed, good only when every named scenario ran there and passed (none skipped, cached or run by another
     lane). What runs is decided before the check, from the tree's own files (`planCheck`): `ONLY` is the named scenarios the tree's
     export has (a partly absent set runs the present ones alone), and the commit is a **skip** when they cannot run there: no
     `tests/scenarios/verdict.ts`, no scenario folder or `.cue` file, an export that ends with no scenario in it, or none of the named in the export. A skip is never good and
     never bad: it is not tested, the search goes on past it and adjacency counts through it (`git bisect skip`), and it is saved
     in the ledger as `skip`. Only a fact of the tree's own files is saved so: an export that fails is inconclusive (below), however it fails, because
     `cue` exits 1 for a module it could not fetch or a registry that did not answer as for an error in the commit. A tree that has only some of the named scenarios says bad when one it has fails, and is a skip when those pass: good needs every named scenario to have run and passed. For a failure that names scenarios a rehearsal or release record never makes a commit good (it does not say which scenarios ran): only the bisect's own ledger does, so each commit the search rests on is checked here. The last release's commit, which the first commit of the list rests on, is checked once (or read from the ledger) when the result starts at that commit: if its tree lacks a named scenario the result is a range, the release's commit is listed as not tested, and the report says the fault may also be older than that release; if it fails there too, nobody is named. A range that holds skips names no single commit: the report says
     which commits were not tested, and when the last release could not run them and the last commit of the range added them it says so as a note beside the range
     (`X added <id>, which fails there; earlier commits cannot run it`), made from each tree's exported ids (never a text search) and only when every earlier commit of the range and the last release are known to lack the id (a tree whose export cannot be read, or a git failure while reading it, says nothing, so no note; a dry run makes none, it never moves the shared checkout). After a good commit there is no note: an id may have been gone for a while and back. A failing commit the scenarios cannot run on is not
     bisected, and names nobody.
   - A check that judged nothing (a failed `./saytw setup`, exit 3, 124, 126, 127, a signal or 128 and above, an unreadable or missing verdict from a
     tree that writes verdicts, a named check whose scenarios did not all run and pass (one skipped, cached or run by another lane), or a scenario export the run itself broke) is inconclusive: it is written to `bisect/inconclusive.jsonl` and the run stays open for the next
     bisect, twice; the third inconclusive check records the bisect as stopped, no commit named.
   - A scenario an older commit marks as a known gap (`knownGap`) is said apart in the verdict and counts as neither passed nor failed, so a named check over it never reaches "every named scenario passed": it is inconclusive, and three tries end the bisect.
   - A stat of `tests/scenarios/verdict.ts` that fails for any reason but the file not being there, a scenario folder that cannot be read, and an export that fails, is cut short or does not parse are inconclusive too, never a skip; the failing commit's own export is the same (three tries, nothing recorded before).
   - A rehearsal that gave no verdict (exit 3, 124 or 128 and above) ends the run as `the rehearsal gave no verdict`: it is never
     bisected, so the lead is told through `notify` (once for a commit and exit code: the same commit retried says no more; a run only stopped by a signal tells no one).
   - A rehearsal ended past its ceiling (`hung`, step 3) is the same: no verdict of the tree, never bisected.
4. The culprit is mapped to its pull request (`Merge pull request #N from …`, or a squash's trailing `(#N)`). The pull request gets a
   comment; a notes file goes to the author session when the PR body names one (`local_<uuid>`) and
   its notes folder exists, else to `notify.lead`'s
   (`~/Library/Application Support/Claude/side-session-notes/<session>/`); a macOS notification is
   shown. That is `notify: {kind: "claude-session"}`; `github-comment` only comments and `none`
   (the default) only logs. Once per culprit.

Each bisect is a line of `bisect/bisects.jsonl` and a `bisect` line of `runs.jsonl` (`detail.bisect`),
and `report` ends with them; it never reverts, never releases and never calls `release@gcp`.

A failed release's fix is filed as a P1 bug that jumps the dev flow's queue (the owner's rule), once:
`deno run -A <this repo>/devflow/fixfirst_cli.ts <pronto checkout> <app> <commit> <phase> [--notes <url>] [--culprit <PR>]`
(`fixFirstIssue` in `devflow/fixfirst.js`) files it on the flow's board when it has one, unless an open issue already
carries the release's key (an open issue of another release of the app gets a comment instead, so P1s do not pile up).
A flow with a board but no token exits 1, never as if it had no board. It is not wired into the driver yet: a session that sees a failed run runs it, and the driver
may call it as a `failed` hook once `#Hook` names that event. The loop's states and these rules are specified in
[`devflow/workflow_release.cue`](../devflow/workflow_release.cue).

## New-feature scenario failures do not block a release

pronto's gcp release decides this, not release-cron: when only scenarios a release adds fail, it releases
on stable features and prints `released on stable features; new-feature scenarios failed: a, b (absent from <commit8>, live release)`
(older versions printed `new-feature scenarios failed, released anyway: a, b ...`; both are read).
When a run's release output has that line, the run's log line and `report` name the scenarios
(`released; new-feature scenarios failing: a, b`), and the pull request that added each is told once
(`new-feature.jsonl`), through the same path as a bisect's culprit: a comment, and the notes file of
the author session its body names (`local_<uuid>`), else of `notify.lead`. That PR is the first merge
on main's first-parent history since the last released run whose tree has the scenario's file
(`tests/scenarios/<name>.cue`, else a mention of the name in `tests/scenarios/`).

## An app off Cloud Run

An app with no `release.cue`, released elsewhere, sets `releaseCron.target`: `release`, the command
that releases the checked-out tree; `serving`, the command that prints the commit production serves
(its first word is read); and `origin`, the https address the probes ask. Both commands run in the
app's folder. A run then uses them where it would use `./saytw release@gcp` and Cloud Run's traffic:
it skips when `serving` already names main's head, releases with `release`, and confirms when
`serving` names the head and the probes answer. `ready` is not read. aprende, on Cloudflare Pages,
uses it. An app without `target` is `{kind: "cloud-run"}` and runs exactly as before.

Set `target.markVerified` to a command when the deployment keeps a separate verification record.
`serving` then prints the serving commit followed by the verified commit (absent until verified).
After all production probes pass, the driver appends the serving commit to `markVerified` in the
app folder. The command must refuse a changed deployment. The driver reads both commits back.
Missing probes, a failed probe, or an unconfirmed write fails the run and leaves the deployment
in place. The next eligible run retries verification without deploying if the watched tree is
unchanged. Targets without this record keep their existing confirmation loop.

`servingAfterRelease` (default `false`) says that `serving` reads a ref the release command writes only after the
release finished. Only then is a `release` that exits 255 (ssh's own failure, PRONTO-758) read as possibly landed: the
run reads `serving` for about 15 min and goes on to confirm if it names the head. Otherwise 255 fails the release, as
before PRONTO-758. Studio's `refs/released/studio`, written after `release@k8s` succeeds, qualifies; a deployment
worktree's HEAD does not (Bonk Chess's moves before `mise install` and `release@k8s`, so a drop after the checkout would
count as released while the old pods still serve; PRONTO-870).

`preview.origin` is either `http://localhost:<port>` (the default, `http://localhost:18080`), reached through `preview.reach`, a
forward the run starts and kills, which is then required; or a long-lived `https://` origin (scheme, host, optional port: no
userinfo, path, query or fragment, and no loopback host, so `https://rc.bonkchess.com`), already reachable, which has no `reach`.
With no `reach` the run starts no forward and checks no port. After `up` it asks `/` every 5 s until it answers below 500, for
10 min at most (`up` can return before the rollout is done, and the previous rc may still serve), then the probes; `down` always
runs. The probes read a page body (`has`) or a redirect (`location`), not a header: an app that needs the served commit checked
puts it in a page body and names it in a probe's `has`.

## Install, pause, remove

```sh
deno run -A release-cron/release-cron.ts brawl-chess install    # worktree + ~/Library/LaunchAgents/dev.pronto.release-cron.brawl-chess.plist
deno run -A release-cron/release-cron.ts brawl-chess status     # installed? paused? the last runs
deno run -A release-cron/release-cron.ts brawl-chess report     # every release measured; the newest against the rest
deno run -A release-cron/release-cron.ts brawl-chess pause      # runs skip (logged) until resume
deno run -A release-cron/release-cron.ts brawl-chess resume
deno run -A release-cron/release-cron.ts brawl-chess uninstall  # the launchd job (or systemd timer) removed
```
The stop's limits are written once, in `releaseCron.stop` (schema.cue), in seconds: `grace` (60, what a child the driver stops is given before KILL; on a signal, every child's, the rehearsal's too), `teardown` (300, the rehearsal's grace when the driver itself stops it, for the ceiling, a failed preview or a failed log; on a signal it only extends how long the driver waits) and `margin` (240, at least 120: the keyless wrapper's stop, up to 60 s before the grace clock starts, and the end of the run). The scheduler's wait is derived from them, never set: `exitTimeout` = grace + teardown + margin (600 by default), the launchd job's `ExitTimeOut` (PRONTO-3268) and the systemd unit's `TimeoutStopSec`; the driver stops its children by the same `grace` and `teardown`. A change of `stop` on main reaches the driver at its next run, but an installed job keeps its old wait until `install` runs again. A preview's `up` and `down` have no limit of their own (a stop never cuts a remote deployment short), so a run whose stop comes during one can pass `exitTimeout`: the scheduler KILLs the driver, `<state>/lock.preview` stays, and the next run stops on it, printing the record's path and the `down` to run in its directory (PRONTO-1182: an automatic `down` was considered and refused, since a driver that is gone says nothing of the deployment it started over ssh).

Run these from the app's folder (`apps/brawl-chess`), where mise supplies deno and cue.
Pausing is a file, `~/.cache/pronto/release-cron/<app>/paused`, so `touch` and `rm` work too.
The owner can also pause with a latch: a folder only root writes, made the same way on both OSes (`/Library/pronto-cd/pause` on a Mac, `/etc/pronto-cd/pause` on Linux), owned by root, mode 750, with a group the runner
account belongs to, in which any entry named for the app pauses it. The path is a constant of `release-cron.ts` (the framework's, not an app's:
no config value, no environment variable moves it), and where neither the folder nor its parent exists the latch holds nothing, so a machine without it sees no change. A run reads it at its start, beside the private
`paused` file and before the lock, the fetch and any config, whatever ref it is asked for (`RELEASE_CRON_REF`, `RELEASE_CRON_NOW`). It stops the run as the private file does: a skipped run whose reason is exactly
`paused` (the cd job, the session driver and the board match it), the detail on a line of its own, no `last` written (so no gap), no `failed` record, no bisect. The two pauses are independent, each enough alone, and
`pause`, `resume` and the run never write or remove the latch (its maker and remover are the owner's, outside this script). Every doubt is a pause (`cron.js` `latched`), and a doubt holds every app on the machine, not only the one the folder names: a folder or its parent the runner cannot look into (no read, no search, a parent of another
owner's); a folder that is not a real directory (a link is not) of uid 0 with mode 750 (the group may read, nobody else anything); anything at the app's name, a link included; a name that is no app name. Where the app has a
`cd.cue`, every verb refuses an app name other than the one its `releaseCron: "<name>"` names (a CLI name that is another's would take that app's state, lock and pause), before anything reads or writes state. Where it
has none the name cannot be trusted to find the latch, so the folder or its parent existing is a pause (the detail says the app has no cd.cue); with neither, the run goes on. `release-cron/latch_test.sh` and the other
shell tests run a scratch copy of the script whose constant names a folder of their own, so they never read the real one.
`launchctl bootout gui/$(id -u)/dev.pronto.release-cron.brawl-chess` stops the job until the
next `install`. A run whose script changed on the main it just fetched hands over to main's, so a
merged change to the plugin's files applies from the next run.

To try a change before it merges: `RELEASE_CRON_REF=origin/<branch> RELEASE_CRON_DRY=1 … run`
stops once it knows whether it would rehearse.

## Started by CD instead of launchd

A CI/CD job can start the run itself, for the commit its push carried, in place of the launchd job:
`RELEASE_CRON_REF=<commit> RELEASE_CRON_NOW=1 deno run -A release-cron/release-cron.ts <app> run`, `<commit>` being the full 40-character id of a commit on main (a commit that is not on main, or a 7 to 39 character id that is no branch of origin, is refused with exit 1 and nothing written).
`RELEASE_CRON_NOW` skips the gap (the push is the schedule). Everything else is the same run:
the pause, the lock, the skip when nothing watched changed, the release, confirm and the measured
record. A run never goes backwards: a ref that is a strict ancestor of the commit the last run
tried (released or failed) ends as `skipped`, leaving `last` and the gap as they were. bsoneca/pronto's `cd` workflow releases Bonk Chess this way, on its Mac's own runner, so
that app has no launchd job.

## Why launchd

(The default scheduler; `systemd` and `actions` above are the same run on Linux and under CI.)

This Mac already runs its agents through launchd (`~/Library/LaunchAgents`), and launchd
already does what a scheduled release needs. It never runs two copies of a job at once. It
catches up one missed wake after sleep instead of a burst. It keeps running without a
terminal or a Claude session. It doesn't need cron's Full Disk Access. pronto has no
scheduler of its own: its GitHub workflows are off on purpose and can't reach the local
rehearsal stack.


## Tests

[`tests.cue`](tests.cue) checks the written files and #Cron's defaults (scheduler, target, rehearsal, notify, hooks) with `cue vet`; the rules'
cases are suite `cron` of the plugins' unit cases.

```sh
./saytw --script tools.nu cue vet -c ./release-cron
./saytw --script tools.nu cue vet -c -t package=check ./release-cron/export
deno test --no-config --allow-read --allow-write --allow-env --allow-run --allow-net tests/unit.ts -- cron
bash release-cron/pause_test.sh   # pause and resume against a publisher (PRONTO-2575)
bash release-cron/origin_test.sh  # a failed ls-remote, fetch or diff in the wake ends it with exit 0, the state as it was (PRONTO-905)
bash release-cron/prerelease_test.sh  # a target's preRelease check: refused is no verdict and nothing released, passing is followed by the release (PRONTO-933)
bash release-cron/fetchref_test.sh  # a run fetches main into refs/release-cron/<app>/main, so a lock on origin/main does not stop it (PRONTO-962)
bash release-cron/latch_test.sh  # the owner's latch and the private pause each stop a run, neither clearing the other; the app's own name (PRONTO-2544)
```

`deno run -A tests/unit.ts cron` runs the same cases (the runner starts the `deno test` itself); a suite with no cases fails with "no cases ran".

## Lock and older drivers

The lock is made to hold beside the driver from before #433 (which takes it with `mkdir`, then writes `lock/pid`), with no rollout order: the new driver's symlink fails on anything already at the lock path and the old driver's `mkdir` fails on the symlink. A directory with no pid, or a directory or file whose holder is dead, that an old driver left (its crash) is never recovered by the new driver: an old driver may have read the dead holder and be about to write its pid through whatever stands there. It stops the new driver with an error naming the path; stop every old launcher of the app, then remove it by hand. Only a lock the new protocol made (a symlink) is recovered automatically.

## pause and resume with another driver

`pause` and `resume` write and remove the app's `paused` file, under an exclusive flock (`paused.flock`) held for the whole verb. When the repository has a publisher, `RELEASE_CRON_PUBLISH` (set and non-empty: it must
exist, else exit 2, and is made absolute; empty is unset) or else `.github/cd/publish-driver.sh` at its root, they then run it with the app's name (30 s at most; pronto's publishes the driver, the pause and `last`
to where the cd accounts read them, docs/secrets.md of pronto), and succeed only when it does. A failed `pause` keeps the local pause, the safety stop, and exits 1 ("paused locally, NOT published to the other
drivers"). A failed `resume` is undone (the app stays paused), the restored state is published again (best effort), and if that fails too the verb says the drivers may disagree, naming cd's `<app>.paused`; it also
says when the app's lock is held. A publisher can fail after publishing part of the change, which is why the undo publishes again. `resume` on an app that is not paused succeeds (it removes nothing). `status` does not
reconcile the drivers: after a crash between the local write and the publish, run the verb again. With no publisher the verbs are as before. `release-cron/pause_test.sh` checks it.
