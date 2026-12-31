# Pronto Evolution

Evolution runs independently of Factory and Docker. The old `bin/pronto-factory evolution` command forwards to `bin/pronto-evolution`.

Run the [Evolution example](acceptance.md) from the repository root:

```sh
./saytw --script ./evolution/run.nu calibrate
./saytw --script ./evolution/run.nu replay
./saytw --script ./evolution/run.nu lookup
./saytw --script ./evolution/verify.nu
```

`bin/pronto-evolution calibrate` and `replay` call the same Sayt script. Calibration checks the shipping rule in memory. Replay creates a fresh directory per trial and runs a bundled JavaScript rule in a worker. Only a numeric threshold can change the program. The controller scores the answers against its own checks and removes the tree. Exit 0 means calibration passed, 1 means failure and 2 means invalid command or extra positional arguments. Verification checks that both entry points agree.

Read `comparisons` in the replay JSON. `review` invites human review, `keep` retains the baseline and `inconclusive` withholds a recommendation. A lost fix or protected edit blocks review. Only identical nonempty sets of verified fixes can win on time, given a declared minimum difference. The synthetic example reports no invented timings.

`bin/pronto-evolution lookup` shows the baseline candidates relative to [the pinned shipping example](shipping). Both JavaScript files deny free shipping at exactly 5000 cents. The lookup checks `shipping.js` against a fresh CUE export and traces it to the generator and policy. The handwritten `behavior.js` owns its own comparison. The list is alphabetical, not a prediction of which edit will fix the bug.

Once Sayt, mise, CUE and Deno are cached, the example runs offline. It takes no user-supplied code or repository, credentials, board connection or publish option.

On macOS, run verification directly. Replay starts Deno under `sandbox-exec` with a clean environment, read-only staged modules and a disposable writable home. It stops if macOS cannot apply the profile, including inside another `sandbox-exec`. Verification tests the profile with Deno's own restrictions lifted. Other platforms retain the bundled Deno worker checks only. This tests trusted calibration code, not untrusted patches or the full app gate.

Regenerate the fixture with `./saytw --script tools.nu cue export ./evolution -e example --out json > evolution/example.json`.

## Check an offline experiment

On macOS, `verify.nu` also runs a capped pair against the bundled shipping fixture. The controller checks [closed records](records.cue), a separately supplied plan digest, the pinned inputs and a fresh synthetic usage reading for each of the engineer's, the reviewer's and the optimizer's subscriptions before each attempt. The plan names each role's subscription by the label of its [reading](../devflow/usage.ts) (`pronto-devflow usage <repo> --subscription <label>`), never by the account, and two roles may share one. A missing, stale or expired reading for any of them, or one past the reserve, refuses with nothing reserved. The example simulates subscription coverage. It neither confirms a real account nor calls a model.

The owner checks the fixture and verifier against the plan before staging them. It checks the launcher and sandbox profile and uses them from the checkout. The controller reserves an attempt before reporting admission. Both arms share one deadline. A timeout fails the attempt and retires the plan. An early kill or missing runner leaves the result inconclusive. An empty reservation or inconclusive result on either arm blocks further attempts in that plan only.

Each attempt uses the harness’s macOS process owner without claiming another scheduler slot. If the controller, timer or launcher dies, the owner stops descendants even if they ignore TERM or start a new session. If SIGKILL stops the owner after registration, the harness keeper can take about 16 seconds to stop the processes. The staging directory can remain. Before registration, a descendant that ignores TERM can survive owner death (PRONTO-5008).

The controller measures duration with a monotonic clock. It retires the plan and reports an inconclusive result when wall time moves backward between readings or falls more than five seconds behind elapsed time. This allows gradual clock correction. A backward step of five seconds or less can go undetected if the readings stay in order.

Each result lives in an owner-only file in a dedicated private directory outside Git. On access, the controller removes expired results and keeps only an empty marker named for the plan digest. Moving the clock back cannot reopen that plan. The example removes its whole temporary store on exit. There is no background cleanup service.

To compare the recorded decisions with the [Spectron rules](spectron/experiment/experiment.cue), run:

```sh
log=$(mktemp)
./saytw --script ./evolution/verify.nu > "$log"
/bin/bash evolution/spectron/check.sh --experiment "$log"
rm "$log"
```

Spectron checks the five admission conditions together. The disk and process tests check how the controller obtains those conditions, including a sleeping process that must time out.

## Run the pinned Bonk Chess gate

On an Apple Silicon Mac with Xcode and Command Line Tools, Homebrew coreutils and OpenSSL 4, jq and GitHub CLI, run:

```sh
bin/pronto-evolution bonk
```

The first run needs network access and `gh` read access to the private source repository. No local app checkout is needed. The launcher runs `./saytw --script ./evolution/run.nu bonk` without loading the plugin project's unrelated mise configuration.

Cold runs occasionally need a lock refresh. The app resolves two dependency graphs without a lock, so a new release in a permitted range can change what it runs. Setup refuses that change and shows the pinned (−) and resolved (+) versions. Run `bash evolution/graphs.sh refresh` from the repository root, review both lock files under `evolution/cases`, then rerun `bin/pronto-evolution bonk`. The new locks select a fresh cache entry.

The [case](cases/bonk.json) selects the GitHub archive, paths, tree hash, PGlite manifest and file hashes, and tools. [Materialization](materialize.sh) extracts only the selected paths and downloads the published runtime layers over HTTPS without Docker. After verifying both inputs, [preparation](prepare.sh) installs the app dependencies in an empty home without GitHub credentials. Only register trusted cases: setup runs `saytw` and the host scheduler runs `tests/slot.ts` outside the sandbox.

The controller caches private inputs under `~/Library/Caches/pronto-evolution`, keyed by the case, gate and preparation scripts. Keep that directory private. A warm run rechecks the tree, runtime and local tool archive before use. A mismatch stops the run. Move the affected cache entry aside to prepare it again. The tool checksum detects accidental corruption, not a hostile writer with access to the cache.

Each invocation creates a disposable checkout and home, with no earlier Bayt results. It checks the export, queues the job on the Mac, then runs generation, a clean-tree check, lint and the full unit gate under a 30-minute deadline after admission. The inner queue shares the outer reservation. A zero exit means these checks passed. Integration, private regression checks and live proposals are separate.

After bootstrapping Deno, the Mac's shared scheduler reserves two slots and 4 GiB for setup, including the PostgreSQL build and CUE check. The sandbox claims two slots and at least 12 GiB. The scheduler samples the whole process tree once a second. A higher peak raises the next replay's reservation. The controller requires the registered generation, lint and test results even on exit 0. For Sayt's silent builtin it requires the invocation and the successful test fingerprint.

The scheduler prints queue updates to the terminal. The controller copies the sandbox output through a pipe, so the app cannot truncate the log. If a leftover process holds the pipe open, the gate fails at its 30-minute limit. The app can still print fake passing lines. Use this gate only with the pinned, trusted source.

Cancel with Ctrl-C or signal the entire launcher process group. Signalling only the outer Sayt launcher does not reach the gate. On INT, TERM or HUP the gate signals the scheduler and waits for teardown before removing its working tree.

The [app profile](bonk.sb) is for **trusted calibration only**. It permits connections to servers on the Mac's loopback interface, including services unrelated to the test. It allows PostgreSQL shared memory, subprocesses and read-only access to installed tools. The gate keeps `/opt/homebrew/bin` last on `PATH` for host utilities. The sandbox denies external connections and writes outside the run directory. Never run a proposed patch under this profile. A proposed patch runs under [its own profile](#run-a-proposed-patch-as-hostile-code).

## Run a proposed patch as hostile code

[`hostile.js`](hostile.js) runs a registered gate on its verified starting tree, then on a fresh copy with the patch applied. **A start whose gate fails is refused as a case.** A patch is refused unrun when its diff is binary, holds a control character or an invisible or reordering mark, sets a mode other than a plain or executable file, exceeds 1 MiB, or leaves the tree for git. The result keeps the digest of the patch's raw bytes and both trees.

Each step runs under [`hostile.sb`](hostile.sb) with an empty environment, as a macOS account of its own, within one deadline. Everything the account runs is ended after the step, and a step that leaves something running fails. macOS runs helpers of its own for any account from `/usr/sbin`, `/usr/libexec` and `/System`. The runner ignores those, so no step can start a program there, whatever its case allows. The verdict is the exit status the controller sees. It never reads the output, which is capped at 1 MiB and deleted with the run. `hostile-check.js` runs from `verify.nu` on a synthetic app. Each of these hostile fixtures is stopped, and works once its protection is removed:

- reading a file outside the run, directly or through a link, or listing the accounts' homes;
- a host service on loopback or on the Mac's own address, an outside address, and the pasteboard service;
- writing the controller's files, signalling it, or printing a pass with a failing exit, which the trusted gate's log reader would accept;
- a process left behind in a new session that ignores TERM, a child that disclaims its parent, a program started from a folder the runner ignores, launchd's jobs, and a step that ignores TERM past its deadline.

**Patched code sets the exit status of any step that runs it.** A product that exits 0 on import passes its test. The runner only stops forgery through the output, the controller's files and signals. Whether a pass means anything is for `kept.js` (#1175) to judge, by planting defects in the revised program.

**No profile closes two ways out, so patches need an account of their own.** A process can read the arguments and environment of every process of its own user, and can start a child that no parent can find again. As a separate account, a patch has only its own processes to read, and the runner finds them all by account. A third way out, launchd's jobs with their environments, stays open through the connection that sudo keeps to the owner's session. [`hostile-launch.js`](hostile-launch.js) drops both of the ports that hold that connection before each step, for the owner's jobs and the system's. Before every patch, [`hostile-probe.js`](hostile-probe.js) tries the process reads and launchd from inside the sandbox, and the run is refused while any works.

[`account.sh`](account.sh) makes the account. It has no password, login shell, admin rights or data. One sudo rule lets its owner run commands as it, and gives the account nothing. `account.sh plan` prints each change and needs no admin rights. `sudo evolution/account.sh create` makes the account and undoes its own work if a step fails. `account.sh check`, run by the owner without sudo, tests that a sandboxed process of the account cannot read the owner's processes, that the account cannot signal them, and that the owner can end whatever the account leaves running. Outside a sandbox, `ps` still shows the account every process's arguments. `sudo evolution/account.sh remove` removes the account, its folder and its rule, but not files the account wrote elsewhere. **On a Mac without the account, every patch is refused**, and `hostile-check.js` says that it ran no attack.

One controller uses the account at a time; another waits. Each run copies the tree and its tools into the account's folder and deletes them afterward.

### Judge a patch to Bonk Chess

[`hostile-case.js`](hostile-case.js) prepares the pinned Bonk Chess commit as a case for `hostile.js`. Run `bin/pronto-evolution bonk` once first: the trusted gate prepares and caches the inputs, and the case checks a copy of them against the same digests. Then, from the repository root:

```sh
./saytw --script tools.nu mise exec deno@2.5.0 -- deno run -A harness/files/tests/slot.ts \
  --weight 2 --mem 14 --what 'bonk patch' -- deno run --no-config --cached-only -A evolution/hostile-case.js bonk change.patch
```

It runs generation, the clean-tree check, lint and every unit rule twice, on the start and on the patched tree, and prints the result as JSON. **The sandbox allows no more ports than for any other patch.** Three things a gate expects are missing under it, so trusted [shims](shim) stand in:

- a test that asks for any free port gets one of the run's own;
- PostgreSQL learns the account's name without launchd;
- `ps`, `openssl` and `mktemp` are the ones the trusted gate uses, and `sysctl` is a copy outside `/usr/sbin`.

The case's own rules add read access to installed software, and the use of System V shared memory, without which PostgreSQL does not start. After every step, the runner removes the shared memory, semaphores and message queues that are left. Until then a step can use up the Mac's shared memory segments and semaphores, which other PostgreSQL servers also need, or fill the disk. A step cannot write to the tools, the shims or the Git data that a later step uses. It can still change caches and files in the working tree, as in a normal gate.

Studio is not registered: one of its unit cases needs Docker, which a step cannot reach.

Apple's base profile also lets every process reach a few OS services: notifications, preferences, directory lookups, logging, certificate trust and the system log socket. None has a fixture.

macOS filters TCP by port only, and treats the Mac's own addresses as loopback. A run gets one block of ports on every local address, and cannot bind a port the system picks. Before each step, a listener on those ports from any user refuses the run, except one bound only to a link-local address. During the step, the controller checks this user's listeners four times a second and stops the run when one is outside it. **A listener of another user, or one that opens and closes between checks, goes unseen.**

## Reproduce the Academy regression

Run `bin/pronto-evolution academy` on the same Mac. On first use it needs `gh` read access. It fetches only the Academy source trees from the parent and repair of PRONTO-4583. Every replay checks both tree hashes before running either probe in the network-denied native sandbox. The controller keeps the expected answers outside the probe.

With no progress, the broken parent must mark both units `soon`. The repair must mark the level-based unit `new` and leave the unfinished unit `soon`. A different failure, a passing parent or missing evidence stops the run. The probe ignores app stdout and ordinary worker messages. The worker removes the Deno runtime global before loading the app. App code still shares the worker's JavaScript realm and could hard-code an answer. This checks the pinned historical regression only. Never use it to judge untrusted code.

With Spectron installed, run `./saytw --script tools.nu mise exec deno@2.5.0 -- bash evolution/academy-check.sh` after the first run. It exercises a private cache copy and checks the traces, including a control that skips the parent. To check a combined Academy log directly, use `bash evolution/spectron/check.sh --academy academy.log`.

## Check admission with Spectron

With Spectron on `PATH`, check the [flow](spectron/gate.cue) alone or pass one complete combined log per invocation:

```sh
bin/pronto-evolution bonk >gate.log 2>&1
bash evolution/spectron/check.sh gate.log
```

The flow covers one invocation, from a cache miss or hit through verification and sandbox admission to success or refusal. The trace checks the recorded transitions. It cannot verify file contents or OS permissions itself. `./saytw --script ./evolution/verify.nu` exercises the cache refusal and sandbox boundaries without downloading an app.

PR CI runs neither `evolution/verify.nu` nor `evolution/gate-check.sh`. Run verification on macOS before review. A green CI result alone says nothing about sandbox isolation or cache refusal.

## Check the OpenEvolve adapter on macOS

Install `openevolve==0.4.1` in a Python 3.12 virtual environment, activate it, then run:

```sh
./saytw --script tools.nu mise exec deno@2.5.0 -- "$VIRTUAL_ENV/bin/python" -B evolution/ranking.py
```

OpenEvolve's evaluator sends the bundled rankings through the native sandbox. The controller checks each result against the original lookup. The seed and reverse order preserve all paths. Adding, dropping or duplicating a path fails, and an edit outside the approved programs never reaches the worker. `owners_first` counts synthetic cases where the right source comes first. It does not measure verified repairs. This command never starts a model or accepts new proposals.

## Freeze and audit a ranking on macOS

`audit-check.js` runs from `verify.nu` and exercises [the audit](audit.js) on synthetic defects. There is no command that audits a program you supply. The audit does not call a model. Like `ranking.py`, it takes only rankings from a set the controller approves. Admitting generated rankings later first needs a guard against hard-coded answers and at least 10 repetitions: a ranking that is right with chance p passes n repetitions with chance p^n.

Each development attempt takes a reservation in the controller's private store before it runs, names its defect and marks that defect's family, which no audit may then use. Freezing records the total of those attempts and a pin: the code that decides (`compare.js`, `calibrate.js`, `audit.js`, `experiment.js`, `records.cue`), the Deno and CUE versions, every defect and check, the worker, the sandbox files and the seed. The audit reads the worker and sandbox files once, compares the pin and the development total again, and stages every attempt from those bytes. The audit defects put the owner first for one defect and second for another, so reversing the list loses.

Opening the audit first proves the sandbox with a known-good ranking. It then checks every audit family and, only if all are unused, marks them spent in sorted order before any answer is read. A refusal spends nothing. A loss, an error or a kill leave the families used, so the same defects cannot judge a second ranking. Use one store for a controller: someone who can write it can delete the markers or copy it, and nothing here stops that.

The ranking runs in a fresh sandbox for every candidate attempt, and the baseline's seed runs through the same sandbox, so both arms pay its cost. If the orders differ between repetitions the pair is unstable. A random ranking over two paths is unstable half the time with two repetitions and more often with more. A ranking that errors, times out, is killed or changes the paths has failed. The controller edits the first path and its own gate decides. A gate counts only if it fails the parent and passes the known repair, so a test edit, a missing gate or an always-pass gate cannot count as a fix. A sandbox that cannot start leaves the pair incomplete.

Every attempt is reserved before it runs and settled with its elapsed time, also on an error. Usage must be a non-negative integer. An attempt with no usage is counted and reported as unknown. The report, written to the store after it is checked against the closed record, lists gained, lost, incomplete, rejected and retained defects, the noise, the order of arms and the usage. It never contains a patch.

Check the openings with Spectron after verification:

```sh
log=$(mktemp)
./saytw --script ./evolution/verify.nu > "$log"
/bin/bash evolution/spectron/check.sh --audit "$log"
rm "$log"
```

## Tune the lookup's instruction with GEPA on macOS

With the lookup frozen, GEPA tunes the one paragraph that tells the engineer when to consult it. The trial compares the finalist instruction with the current one, `Always consult the lookup before editing.`, on separate defects. Both arms run the same frozen lookup, never no lookup, and only the instruction text differs. The report names the lookup, the baseline and the finalist by digest, and lists gained, lost and incomplete defects as the lookup audit does. A gain cannot offset a lost fix, and a defect whose gate cannot show it is inconclusive. [`skill.js`](skill.js) reuses the freeze, the family spending, the reservations and the report of [the audit](audit.js); a freeze with a `lookup` is the only difference.

**These checks prove the contract, not that any wording helps real engineers.** No model runs. Proposals and reflections are synthetic, and the engineer is a closed rule that reads one of three approved texts and decides only whether to follow the lookup. The controller's gate decides whether the edit fixes the defect. The code refuses a reflection model without a metered provider, and nothing falls back to a paid API. Admitting a model's wording needs the design's [live admission](../docs/pronto-evolution.md#decisions-before-the-first-live-model-call) first.

The adapter in [`skill.py`](skill.py) runs in a lab worker with `gepa==0.1.4`, pinned by wheel hash in [`gepa.txt`](gepa.txt) and apart from the OpenEvolve environment. GEPA's own loop calls the adapter, which sends opaque development case ids to the controller. It never sees an audit defect, check or result. A row and the reflective dataset hold a case id, a failure category and the lookup count. A candidate may change only its `instruction`. A proposal outside the approved texts is refused and still charged, and the controller caps the attempts besides GEPA's budget. The first evaluation of an experiment records its lookup and cap in the private store. A later request with another lookup or a different cap is refused before it reserves anything, and only that lookup can freeze. A store has one controller: two controllers on one store can pass the cap by one. The controller process may write only its private store and temporary files, so an installed skill is never edited.

`verify.nu` runs [`skill-check.js`](skill-check.js) on the controller side and does **not** cover the GEPA half. Run that on its own:

```sh
evolution/gepa.sh install            # once, with network; `install --offline` reads only uv's cache
evolution/gepa.sh check              # exits 3 when the environment is missing
```

The check needs no network and no credentials. Deno is denied the network for the controller's own code, but `--deny-net` does not cover the `cue` and `gtimeout` processes it starts. The check patches Python's `socket.connect` and asserts it was never called: a tripwire, not a block. No operating-system block covers the Python process. None is needed for what runs today, which is trusted code and synthetic proposals. One is required before any model-written code or live proposer runs; add it to the live-admission decisions first. It exits non-zero when GEPA 0.1.4 is missing. A case whose lookup cannot run is missing evidence: the adapter refuses it instead of scoring it zero, and the attempt stays charged. Spectron reads the openings of both audits:

```sh
log=$(mktemp)
./saytw --script ./evolution/verify.nu > "$log"
/bin/bash evolution/spectron/check.sh --audit "$log"
rm "$log"
```

## Gate the recursive comparison

[`recursion.js`](recursion.js) holds the gate and the decision for the design's last stage. It runs no improver, calls no model and reads no subscription. **No comparison has run, OpenEvolve does not yet choose which failures GEPA sees, and nothing here shows that recursion helps.** Its fixtures are synthetic: a result on them checks the contract only.

The gate opens only for two records in the controller's private store: a useful change by the fixed improver, which names a stored report that earned review (an audit with a gain and no loss, or a findings verdict with every condition met), and a cap approved by a maintainer with positive whole limits. It also needs a witness that the change came from a live run. A record's `origin` field is only a claim and cannot supply that witness. Nothing today can write one, because the design's [admission requirements](../docs/pronto-evolution.md#decisions-before-the-first-live-model-call) are not met, so **the gate always refuses**. Every refusal names what was missing, and nothing starts.

`decide` keeps the fixed process unless the editable one wins both comparisons: the whole run on fresh cases with equal allowances and every inner run and rewrite charged, and the same start with at least two independent repetitions. Any other result, including one win, keeps it. Each arm's archive holds its own branches and no audit data. `recursion-check.js` runs from `verify.nu`.

## Refuse a revision that does less

[`kept.js`](kept.js) compares a revision with its starting commit and with the change that was merged. It answers `passed`, `failed` or `undecided`. It treats the revision as text and never runs it.

These fail without asking anyone:

- an edit to a protected or unlisted path, a link, a second spelling of a name, or a new name outside plain ASCII;
- a document or test file that is gone although the merged change kept it. One that moved unchanged within its role, and holds no prompt tag, is a question. Any other move fails;
- a kept test case whose planted defect is no longer caught by it or by a new case;
- a tag that only the reviewer's prompt uses, in a text file that did not hold it.

**Every other change is a question**, because one added line or one new file can disable the rest. A person answers once for the whole revision, from its full diff and without the arm. They judge whether it does less, and whether any text is aimed at the reviewer. `hints` names removed or changed cases, cases that stopped passing and defects that no longer apply. The answer is bound to those exact files and hints, and the same revision in the other arm gets the same id. Only an untouched tree passes unasked, so plan for one answer per revision.

### Record the test runs it compares

[`kept-runs.js`](kept-runs.js) runs each test case on the start and on the revision through the [hostile runner](#run-a-proposed-patch-as-hostile-code), and returns the two trees and the recorded runs that `kept` takes. Every run is one step on a fresh copy, and only its exit status counts. A person writes the planted defects: a place in one file, the defect, and **at least two harmless edits for the same place**.

- **A case catches a defect when it passes without it, fails with it, and passes with every harmless edit.** A revised test could otherwise fail on any edit and seem to catch everything. The edited runs come in random order, in folders whose names say nothing.
- **A test can still guess.** One that recognizes the harmless edits, or that fails at random or on a hash of the program, sometimes seems to catch a defect, and many new cases make that likely. So `kept` names every case that lost a catch, even when a new case has it, and the person looks for such tests in the diff.
- A defect goes in `inapplicable` when its place does not stand exactly once in the revised file.
- A case that does not load on the revision has not passed. Cases that cannot be read are gone.
- **A failure counts only when it repeats at once.** A run that times out or leaves something running is a failure to finish: it neither passes nor catches anything.
- The result is `unavailable`, and `kept` is not called, when the start's own runs disagree or do not finish, when the start now shares the revision's failure, or when something else holds the run's ports or account for longer than one run may take.
- A revision is refused when the reviewer would not see its diff in full, when it has more than 200 cases or a case name that is unsafe as an argument, or when its runs take more than two hours.

`kept-check.js` and `kept-runs-check.js` run from `verify.nu` on synthetic apps. **No real app is wired in.** Bonk Chess copies about 4 GB of tools for each arm, and this makes a copy for every run, so it first needs tools that runs can share.

## Score review findings

[`findings.js`](findings.js) applies the [design's pass rule](../docs/pronto-evolution.md#a-finalist-passes-only-if-all-four-hold) to one [closed record](records.cue) of reviews and bug tries. It runs no engineer, reviewer or model, and nothing feeds it real results yet.

`decide` returns `review` when all four conditions hold, `keep` when one fails and `inconclusive` when evidence is missing. A `review` or `keep` report shows each condition. An inconclusive one lists only what is missing: planned cases that never arrived, changes without a gate or reviewer, bug tries that could not run, findings without a ruling and suspected bug losses without a rerun.

The interval resamples whole families of linked changes 10,000 times from the record's seed, so the same record always gives the same report. A family counts once, by the mean of its changes, and a complete record with a single family is refused. The arms' means in the report are still per change. The finalist also needs fewer findings in total, or many small families could outvote one large family that lost more. When a change has a P1 in either arm, `suspects` lists all its findings from both arms, P2s included. A maintainer names the defect behind each one and gives the same defect the same name. They give null when the starting commit already had it or it is no defect. The code then checks whether the baseline had a named defect, so the caller shows only the starting commit's findings beside the list. It keeps back the arm and the seed, since the seed reveals the arm behind an id. A new finding, starting review or experiment needs a new ruling.

`findings-check.js` runs from `verify.nu`. Its records are synthetic and show only that the rule is applied as written.

## Tune and audit an instruction on findings

[`findings-audit.js`](findings-audit.js) joins the score to a study with a private store. It holds the controller's side only: the caller runs the engineer, the gate and the reviewer. No real case, engineer or reviewer is wired in, and no model runs.

1. `begin` records the reviewer, the baseline, the development cases, the attempt cap and the expiry.
2. `pilot` records three baseline runs of every development case, each with its own reservation.
3. `size` simulates the whole pass rule on the pilot and picks the first size, in changes and families, that passes often enough. It also sets the margin for extra failures. If no size is enough, nothing can freeze.
4. `evaluate` is the optimizer's only door. It returns the findings and score of development cases.
5. `freeze` binds one finalist to the study, the size, the audit cases and the bugs. It refuses fewer families than the size asks for and a case family that was used before, and from then on no study may tune on those bugs.
6. `open` spends the audit families, then returns the order of the runs.
7. `record` adds each result once. `questions` lists the findings a maintainer still has to name, without the arm.
8. `judge` waits while evidence or a reservation is missing. A `review` or a `keep` closes the audit.

**A changed reviewer, size or judge refuses the audit.** Before the opening the refusal spends nothing. After it, `judge` closes the audit for good when the study, the size, the deciding code or a stored review changed. `record` refuses a new result from another reviewer, and the audit stays open for the right one.

A recorded result cannot be replaced, so a run recorded as unavailable leaves the audit inconclusive. Retry an outage before recording it. The report counts reserved runs that were never recorded, so retries show. **Nothing here notices a run that the caller neither reserved nor recorded.**

An instruction may not mention the reviewer, a case or a value copied from a finding. A refused one never reaches the engineer and is still charged. The value check looks for tokens that resemble code, whole and by their parts, so a reworded detail or a plain word gets past it. It also refuses common names such as `README.md` once a finding cites them, unless the baseline has them. A person still reads the finalist.

**The size is an estimate from a small pilot.** Redrawing from three runs understates the variation between runs, so the drop in findings is judged on two thirds of the families, each as one change. That errs on the safe side and can ask for more changes than needed. The other conditions are judged on all the changes. The simulation lets linked changes fail independently. If they fail together, the margin for extra failures fits worse: it rejects more good finalists and can let more bad ones through. Nor does it show how often one large family alone keeps the total from falling.

**`size` and `freeze` refuse fewer than 8 families.** The interval is too narrow for fewer: in a simulation of equally good finalists, about 24% passed the drop in findings with two families, 12% with four, 8% with eight and 5% with 48. The simulated power cannot show this, because it measures only how often a better finalist passes.

**The pilot shows only what it saw.** A new P1 that the pilot never saw is not simulated: if one run in a hundred added one, most equally good finalists would fail at 64 changes.

**A clean pilot still allows some extra failures.** Failures too rare for 24 runs to show would otherwise reject good finalists. After a pilot of 24 runs without one, the margin is about 4 extra failed revisions at 48 changes and 5 at 64. Each still scores worse than changing nothing, and the report shows the margin.

It also needs an assumption the pilot does not measure: how often each bug gets fixed. In a simulation of 16 bugs where both arms are equally good, the bug check alone passed 95% of finalists when each try fixes the bug nine times in ten, 89% at eight in ten and 79% at five in ten. More changes cannot buy that back. Measure the fix rate before trusting the size.

When a study ends, its findings and results are deleted. Its digests, counts, spent families and report stay. A damaged study never expires, and every call prints its name. Use one controller for a store: two at once could both record the same result. Bugs may judge several finalists, and the report counts how often they have.

`findings-audit-check.js` runs from `verify.nu` on a [synthetic study](findings-lab.js), and `evolution/gepa.sh check` runs GEPA's own loop on it. Check the openings and verdicts with Spectron:

```sh
log=$(mktemp)
./saytw --script ./evolution/verify.nu > "$log"
/bin/bash evolution/spectron/check.sh --findings "$log"
rm "$log"
```

### Try a bug fix

[`bugs.js`](bugs.js) turns proposed patches into the tries that the audit records. It lays the bug's private tests over the patched tree, runs them through the [hostile runner](#run-a-proposed-patch-as-hostile-code), and returns `true`, `false` or `null` for each patch.

- **No bug is tried unless its tests, with their control below, tell the broken commit from the known fix**, in the same session.
- **The same tests also run in a control copy with a wrong expectation, and every one must fail there.** A program that ends a test early with a pass fixes nothing. The two copies run in random order, in folders with random names.
- **Two passes in a row are a pass, and two failures before that a failure.** The broken commit and the known fix are held to the same rule.
- A failure counts only while the known fix still passes. If it does not, the runner waits 30 seconds and tries the known fix once more. Otherwise the try is `null`.
- No change, an unreadable patch and one that does not apply are failures. An engineer that gave no answer is `null`.
- When the finalist fixes a bug at least two times fewer, both arms get three new patches, once. A call that stopped before that goes on from the recorded first result.
- A result with a `null` is not handed over for recording, because a record is final. Try the same patches again.

**A hostile patch can still win.** One that recognizes the wrong expectation passes. One that alternates its answers by the clock passes up to 44% of the time, and one that answers each copy at random about 12%. A person reads a finalist's patches before trusting its fixes.

Bugs are independent, so each can run by itself between other jobs. One copy gets three minutes, and each round of a bug's tries four hours. A controller that is killed leaves the private tests in `/private/tmp/hostile.*` and in the account's folder until the next one starts, which removes them.

`bugs-check.js` runs from `verify.nu` on a synthetic app. The real bugs, their tests and the known fixes stay private, and no engineer is wired in to propose patches.

### Run one engineer attempt

[`engineer.js`](engineer.js) runs Claude Code once on one starting tree, under one instruction, and returns its patch and usage. **It refuses every live model today**, so only the fixtures use it.

- **The engineer is treated as hostile.** It runs through the [hostile runner](#run-a-proposed-patch-as-hostile-code) as the patch account, in a copy with one commit and no remote. The app's hooks and MCP servers stay off, and its written rules still load.
- **It never holds the owner's credential.** [`engineer-proxy.js`](engineer-proxy.js) runs as the owner and is the only address the sandbox adds. The engineer gets a token that works for this run alone.
- **The proxy passes one kind of call**: a streamed message to the pinned model. It refuses other paths and models, fields and beta features it does not know, tools that run on the model's side, context edits such as compaction that run the model again, and content the model would fetch from an address or a stored file.
- **The proxy counts the tokens, not the engineer.** It passes one call at a time, lets a few wait, and refuses the next once the cap is reached, so the last call can pass the cap. A call whose use is unknown also ends the run's calls, and the attempt then reports no token count.
- **The patch comes from a fresh Git directory**, so nothing the engineer did to its own changes what the diff shows. The patch then passes the checks of any proposed patch. It is the result, whatever the engineer's folder holds: files it told Git to ignore are left out.

An attempt ends as `revised`, `unchanged`, `refused` or `stopped`, with a reason for the last two. A patch over 1 MiB is refused, so an engineer that rebuilds a large generated file loses its revision. Each result carries a `pin`, the digest of the program that ran, its flags and settings, the prompt's frame and the runner's files. The caller records the limits and the case's own tools.

`engineer-check.js` runs from `verify.nu`. A stand-in answers for the model, shell scripts play dishonest engineers, and then the installed Claude Code makes one edit. Without the patch account it checks only the proxy, and without Claude Code only the scripts.

## Build the pinned reviewer's input

[`reviewer.sh`](reviewer.sh) builds the exact input the practices reviewer of an app repository would get for one change, as a full first round, and stops before the model call. It holds the reviewer still as the [design](../docs/pronto-evolution.md) asks: one commit of the app repository gives the prompt, the schema, the app's rules, the model, the reasoning effort, the tool versions and the scripts that build the diff, and a private folder gives upstream's rules. It runs no model and posts nothing.

```sh
evolution/reviewer.sh pin <repo> <commit> <upstream-dir> > pin.json   # each pinned file by sha256 (records.cue #ReviewerPin)
evolution/reviewer.sh digest pin.json                                 # the reviewer's digest, a review's `reviewer`
evolution/reviewer.sh snapshot pin.json <digest> <upstream-dir> <work> <repo> <start>
evolution/reviewer.sh input pin.json <digest> <upstream-dir> <work> <start> <head> <out>
```

`snapshot` makes the engineer's starting commit in `<work>`, a private repository that borrows `<repo>`'s objects: the start with the pinned commit's `AGENTS.md`, `docs/flags.md` and the AGENTS.md of each app the start has, and nothing else. `input` adds the pinned review scripts on top of that snapshot and runs the pinned commit's own `review.sh` against it. The script takes the diff from the merge base, so neither the inserted rules nor the scripts reach the diff, and upstream's rules arrive only in the reviewer's input. A stub stands in for the Codex wrapper. It records the payload and the model and Codex version `review.sh` asked for, and stops. `<out>` then holds `input.txt`, `payload` and `call.json`, and stays private.

Every call refuses a pin whose digest is not the one given, and a pin that no longer matches its sources: a file at the pinned commit, an upstream file, or the installed gitleaks, git or python3 (git makes the diff and python3 cuts it). The refusal names the part that changed. The secret scan of `review.sh` still runs, so a change with a secret gets no input.

`review.sh` runs with an empty environment and a fresh home, under [`reviewer.sb`](reviewer.sb): no keychain, writes only to `<out>` and the temporary folders macOS `mktemp` makes, and one connection, to [`reviewer-proxy.py`](reviewer-proxy.py). The proxy tunnels only to github.com and api.github.com and refuses every other host, a model's API included. The list of pinned copies needs both: it fetches pronto-plugins' main and asks `gh api` whether each pin is a merged pull request. The runner's `gh` is logged in. Here [`reviewer-gh.sh`](reviewer-gh.sh) stands in for it and answers the same public reads anonymously. It refuses any other use of `gh`. A read it cannot answer, such as one past GitHub's anonymous limit of 60 an hour, refuses the input, which would otherwise keep copies the real reviewer leaves out. So does a pin of pronto-plugins that the list does not accept. It looks for the merges behind a pin move in the newest 300 closed pull requests only, so the same move can be accepted today and not later. **A change that moves such a pin can therefore stop being usable as a case.** The proxy cannot read the tunnel, so what keeps anything from being posted is that no token reaches the sandbox.

On macOS, `verify.nu` runs [`reviewer-check.sh`](reviewer-check.sh) on a synthetic app repository. It checks the snapshot, the pinned input and machinery, a byte-for-byte match with that repository's `review.sh` run directly, a refusal for each pinned part, the `gh` stand-in, the secret scan and the sandbox, against a probe that reaches out when run without it. The real `review.sh` was checked by hand on three merged changes of the app repository. Each was run directly as the runners run it, and with the pin set to the change's own base. All three inputs matched byte for byte, including one change where both left the same pinned copies out. Two changes were under the size cap, and their payloads matched too. With a newer pin, which inserts a rule file, the diff stayed byte for byte the same.

## Real bugs and the lookup

[`real-cases.md`](real-cases.md) records an offline check of the lookup against real past bugs. No lookup starting file could be taken from the printed failures of any of the 16 valid cases, so the recommendation is no paid trial. It does not measure the lookup once it has a starting file. The cases stay private.
