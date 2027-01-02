# machine: specs of any size, one machine

A CUE evaluation of a large spec holds tens of GB: `cue vet -c ./spec` of `apps/aprende` peaks at
16-17 GB for about a minute, and grows by about 2 GB with each ENEM edition. Once, many
`cue` processes together held more than this Mac's memory and macOS ran out of memory and swap. `GOMEMLIMIT` does not help
(the memory is live data), macOS does not enforce `ulimit -v`, and there are no cgroups. Specs are
not slimmed to fit: the tooling makes room for them.

What one Mac holds so that every app's specs, stacks and gates share it (PRONTO-484, formerly
bsoneca/pronto's `tools/cue-budget` and `tools/sysv-shm`). It works on any pronto runtime, upstream
bonisoft3/pronto's too: nothing in an app or in the runtime has to front `cue`, because the
installed wrapper stands first on the PATH of every `mise exec`, `mise run` and mise-activated shell.
A mise shim (`~/.local/share/mise/shims/cue`) does not: it runs the tool's own `cue`, not the PATH's,
so the wrapper, run first by a shell that has the shims, starts it again through `mise exec` once. pronto-fork's runtime still carries
the same wrapper at its root (`cue`, with `cue-budget/slot.ts`); the two claim once between them.
`slot.ts` here is the harness's (`harness/files/tests/slot.ts`, a link), the same file as every app's.

- **The budget** (admission). `cue` here stands first on the PATH mise builds on the Mac (`mise exec`,
  `mise run`, an activated shell, not a shim): the installer puts its folder in the global mise
  config's `env._.path`, which mise puts ahead of every tool (the runtime's wrapper behind it sees
  the claim already made and passes the call through). So every `cue` an app's tooling runs through mise (bayt's generate rules,
  `tools run-cue`, `run-mise exec -- cue`, lint's `cue vet`, unit tests and drivers, the Studio
  builder, a Studio user's own repository, the CI runners on this Mac) comes through it. A command
  that evaluates (`vet`, `export`, `eval`, `def`, `cmd`, `trim`) claims its memory and cores from the
  cue memory budget of the machine-wide pool, `tests/slot.ts --mem <GB> --cores-claim <n>` (the same
  slot.ts every app has, copied beside the wrapper), and waits its turn in line when they are spoken
  for (PRONTO-870: this replaced the cue lock, one evaluation at a time, which kept a gate's generate
  in line for 44 of 92 minutes to do about one minute of work; learned peaks on the 128 GB Mac are
  p95 0.5 GB, p99 2.2 GB, largest 26.7 GB). The budget is `CUE_MEM_GB` (half the machine's memory; one evaluation at a time where that cannot be read) of memory and `CUE_CORES`
  (every core but `STACK_RESERVE`, 3) of cores, so several evaluations run at once while their claims
  fit. The line is strictly first come first served: a claim is admitted when what the live holders
  hold, what every older ticket reserves and its own fit, memory and cores alike; so a small claim never
  passes a large one that waits, and the oldest ticket is admitted on an empty pool whatever it
  claims. The memory claim is the evaluation's peak the last time, a quarter more, learned per
  repository, folder and arguments in `~/.cache/pronto/cue-mem`; an evaluation never seen claims the
  largest peak learned in its folder (`cue-mem/folder/<md5 of repository and folder>`) a quarter more,
  else 16 GB (`CUE_UNKNOWN_GB`). Its cores are what it kept busy the last time (2 when never measured),
  at most the cap below. They are counted in the cue budget's own cores, not in the stacks' weight
  budget (claiming them there, e8e3226 / PRONTO-761, was reverted in PRONTO-838: a local cue waited
  for room while runner jobs, admitted outside it, held more than all of it). One that held under
  1 GB (`CUE_DIRECT_GB`) and every command that evaluates nothing (`fmt`, `mod`, `version`) runs at
  once; one that kept 2 cores busy for 30 CPU seconds is claimed even when it held under 1 GB.
  While it runs, its holder records its resident memory every second, for its next claim and so that
  one grown past its claim counts at its real size; a holder alive whose child has been dead for a
  minute counts for nothing. While the machine's free memory (`kern.memorystatus_level`) is under 20 %
  (`CUE_MIN_FREE_PCT`) the pool admits nothing but the head of the line on a pool holding no cue memory.
  A holder record or ticket without a `mem=` (a `slot.ts` from before the budget) claims the whole
  of `CUE_MEM_GB`: it blocks as the lock did. Its parallelism is bounded, not only claimed: `GOMAXPROCS`
  is set, unless already set, to 7 (`CUE_MAX_CORES`) or the stacks' budget, whichever is smaller.
  Inside a gate, a rehearsal or a stack (a live holder above it in the process tree, or named by
  `STACK_JOB` / `STACK_SLOT`) it waits only in the cue line, never for its holder's cores.
  `CUE_BUDGET=off` skips the budget for one command.
- **Only what changed is vetted** (`vetted.ts`). Every app's lint runs `cue vet -c ./...`, and the
  same CUE used to be evaluated again in each worktree's gate, on each ci runner that checked the pull
  request, on main after the merge, and in every pull request that touched none of it: for aprende,
  20 GB and 5+ minutes each time (the largest load on this Mac). CUE is declarative, so
  a vet's answer depends only on what it reads. A claimed `cue vet` is cut into its packages; each is
  keyed by the SHA-256 of the files vetting it reads (its folder's CUE and its parents' of the same
  package, every module package it imports, transitively, the files their `@embed`s name, cue.mod),
  its flags and the cue binary; a package whose key passed before, anywhere on the machine, is not
  evaluated again, and the rest are vetted in one run whose pass records their keys
  (`~/.cache/pronto/cue-vetted`, kept 30 days). So an unchanged tree vets in a tenth of a second, and
  a pull request re-vets only the packages its change reaches. A vet it can't key (stdin, `-T`, an
  `@embed` it does not read) runs as asked; `CUE_VETTED=off` vets every time.
  Nothing is kept (a vet's keys, an export's output) when a file or folder the key read was written to
  while cue ran, even by a change undone (the key is read before and after, and is the same again): the
  wrapper has `vetted.ts` write a fingerprint of those files' change times and folder listings before cue
  and check it after, and a missing or damaged fingerprint keeps nothing. A file written beside the CUE and
  left there does not count; a file made and removed again in a folder it reads does.
  Known gaps: an input made and removed again in a folder where another new file stayed is not told
  from that file; a folder an `@embed` glob reads loses its hit when an unrelated file is written in it;
  the middle link of a chain of links switched and switched back is not seen, nor a file argument outside
  the module that exists only during the run; a signal between the key read and the run's own traps leaves its
  `cue-inputs.*` file in the temporary folder.
  `install.sh` puts `vetted.ts` in place before `cue`, so no run has the new wrapper with an older `vetted.ts`.
- **Only what changed is exported** (`vetted.ts` again). Every `cue export` of one package, claimed or run at once, is
  keyed the same way, plus its `-t` tags (a file an `@if` leaves out is not read), `-e` and `--out`;
  its output is kept in `~/.cache/pronto/cue-exported` (30 days, 8 GB: `CUE_EXPORTED_GB`) and printed
  again for the same key without evaluating. Only a passing export whose inputs held still while it
  ran is kept. A hit costs a deno start (about 0.1 CPU-s), so an export run at once that took less CPU than
  `CUE_REPLAY_MIN_S` (0.3 s) the last time (learned beside its peak, `<id>.secs`) is evaluated, never looked up;
  aprende's unchanged spec build went from 11.5 to 3.6 CPU-s when its modules' exports, each under 1 GB, began to
  be replayed (PRONTO-11); `-o`, stdin and several packages run as asked; `CUE_EXPORTED=off` exports every time.
- **Its caches are measured** (PRONTO-31). Every claimed vet and every export appends a line to
  `~/.cache/pronto/cue-cache.log` (rotated at 10 MB to `cue-cache.log.1`), tab-separated: epoch seconds,
  kind (`vet`|`export`), outcome (vet: `hit` all packages skipped, `partial` some, `miss` none; export:
  `hit`, `miss`; either: `unkeyed`), the folder (the git prefix), the seconds the evaluation took (0 for a
  hit; the wait in the pool included), the seconds saved and the seconds waited in the pool before it was
  admitted (a 7th column, 0 for a hit or one run at once; readers that take the first six columns are
  unaffected). What a hit saves is stored when the entry is: an
  export's `<key>.secs` beside it, a vet's package's file under `cue-vetted` (the run's seconds over its
  packages); a partial vet saves the sum of the skipped packages'. Logging is best effort and never changes
  an exit code or output. bsoneca/pronto's machine dashboard (tools/machine) counts the log per kind and app over 24 h and 7 d.
- **The watchdog** (backstop). `watchdog.sh`, launchd job `dev.pronto.cue-watchdog`, every 10 s:
  kills a `cue` above the whole memory budget (RAM but 32 GB, 96 GB here: `CUE_WATCHDOG_MAX_GB`), which no evaluation can hold on this machine, and, when memory available
  (`kern.memorystatus_level`) is under 10 % and swap in use over 8 GB, the largest `cue`, one per
  pass. Each kill is a line in `~/Library/Logs/pronto/cue-watchdog.log` (BRT, pid, size, reason,
  level, swap, folder, command). A cue killed under pressure, not for its own size, is put in line
  again once by its holder, with its peak as its claim, so it is still evaluated. It also holds the `cue`s together
  to the budget: every pass adds up their resident memory, and over the cue memory budget (`CUE_MEM_GB`, the
  machine's `~/.config/pronto/cue-mem-gb`, else half the RAM) with the cues the pool admitted alone within it, the
  cues no pool holder with a cue memory claim stands above go, largest first, until the total is within it; over the
  ceiling, the unadmitted first and then the admitted. One admitted evaluation over the budget alone is left, since
  the pool admits the oldest claim whatever its size. A pool or holder record it cannot read counts its cues as
  admitted. The holders are read from `$STACK_POOL`, `/tmp/pronto-stacks` and `~/.cache/pronto-stacks`; a pool anywhere else needs `CUE_WATCHDOG_POOLS`, or its cues count as unadmitted. A cue under 1 GB (`CUE_DIRECT_GB`, which the wrapper runs outside the pool) is not killed for the budget while the unadmitted ones that small hold a tenth of the budget at most together (past that they go like the rest), and is killed for the ceiling. An app whose `slot.ts` is older than this one does not queue a total kill again: its job just fails. A killed claim queues again with the larger of its claim and the peak it held. A cue the total rule kills is put in line again once, as after a pressure kill. `ps` leaves out the memory macOS has compressed, so under heavy pressure the total can read low. A `cue` that no
  pool holder is above, and that used over 200 % CPU (`CUE_WATCHDOG_HOT_PCT`) in two passes in a row,
  is moved to background priority (`taskpolicy -b`) and logged, never killed.

- **Shared memory** (`sysv-shm.sh`, as root). Every postgres cluster takes one System V segment and
  macOS allows 32 on the whole machine; a full machine of stacks passes that, and the next database
  exits at start. It raises the limits now and at every boot (launchd `dev.pronto.sysv-shm`).

```sh
bin/pronto-machine install           # install, or update after a change here or to the harness's slot.ts
bin/pronto-machine remove            # take it out (and the plain-cue script below, if it is there)
bin/pronto-machine plain-cue         # make the plain `cue` (Homebrew's) the budget's wrapper; --remove puts Homebrew's back
bin/pronto-machine status            # is what is installed what this checkout installs? exit 0 current, 1 stale, 3 not installed
sudo bin/pronto-machine shm          # shared memory, once per Mac (--remove to undo)
```

Nothing updates the installed copy, so a change here or to `slot.ts` reaches a machine only when someone runs `install`
(PRONTO-4466: a copy installed 12 days earlier still had the pt_BR failure #1047 fixed, and every cue on the Mac went through
it). `status` is the check: run from an up-to-date checkout, it compares the four files `install` copies (`cue`, `slot.ts`,
`vetted.ts`, `watchdog.sh`), the watchdog's plist and whether launchd holds the job, and prints what differs with both
hashes and when the installed file was written. A lead's pass runs it; `install` from the same checkout settles it.

## The cue guard

`machine/guard/` is a root daemon under all of this: it stops the largest `cue` processes when together they hold more than its limit (`guard/limits`), looking every 50 ms,
and the wrapper tells the person when it stopped their run. Its source, rule, measurements, install and way back (`bin/pronto-machine guard install|restore|check`) are in
[guard/README.md](guard/README.md); it is installed apart from the budget above and `install` here does not touch it.

## Tests

`deno test -A machine/tests/guard_test.ts`: the cue guard (above): its decisions, the stand-ins it stops and spares, its log, forty growing stand-ins, and its install and way back in a folder that stands for the machine's root.

`deno test -A machine/tests/slot_wedge_test.ts`: what the wedge detector counts as progress (a scenario's browser under the stack, not the stack's ticks).

`tests/unit/machine.cue` (the `machine` suite) also holds `plain-cue`'s cases: its install and undo against a stand-in Homebrew prefix and
the status line that reports an unbudgeted plain cue.

`deno test -A machine/tests/cue_test.ts`: the wrapper against a fake cue, each case with its own
PATH, HOME and pool: what passes through at once, what claims, what it learns, stdin and signals, two
wrappers on one PATH, what vet and export replay, and the budget (evaluations that overlap or wait,
strict first come first served, legacy holders, dead holders).

## The plain `cue` (PRONTO-3027)

A `cue` run outside mise (a launchd job, a script that sets its own PATH, an agent's tool shell, a login shell without mise's env)
finds Homebrew's `cue`, which claims nothing: enough of them at once hold more memory than the Mac has. The watchdog sees them and
slows one that keeps many cores busy, which is a backstop, not a budget.

`bin/pronto-machine plain-cue` closes that, once per Mac, and is a command of its own: `install` is run again after every change here
and does not touch Homebrew's files. It runs `brew unlink cue`, which takes Homebrew's link out of `<prefix>/bin` and leaves the keg (and
`<prefix>/opt/cue`) in place, and writes `cue-plain` at that name. The script is the wrapper's front door: it hands the wrapper
Homebrew's keg cue as `CUE_BUDGET_REAL` (the cue that ran before, now claiming) and runs it; it stops with 127, never running a cue
unbudgeted, when the wrapper is not installed. Without the keg it puts mise's shims last on the PATH and the wrapper asks `mise exec`
once for the folder's pinned cue. The wrapper itself, when its search finds no cue but passed this script, runs the keg beside it (`<prefix>/opt/cue/bin/cue`): a folder that pins no cue, in a mise shell, still gets a cue, through the budget; a pinned cue ahead of it still wins. The wrapper leaves the script out of its search for the real cue by the same second line it
leaves other wrappers out by, so the two never call each other.

- Undo: `bin/pronto-machine plain-cue --remove` deletes the script and runs `brew link cue`. `bin/pronto-machine remove` does it too,
  and stops before it deletes the budget when the undo failed, since the script at the plain cue's name needs the budget.
- The order keeps a cue at the name throughout: the script is renamed over Homebrew's link, checked (`cue version`, plus the `deno` and
  `slot.ts` the wrapper would use, which `version` never claims), and only then `brew unlink cue` clears Homebrew's link record
  (Homebrew's unlink leaves a file that is no symlink alone). A check that fails puts the link, or the earlier script, back.
- Homebrew and the script: after `brew unlink`, `brew upgrade` and `brew reinstall` only update `opt/cue`, with no conflict, and the
  script keeps the name. A `brew install cue` after a `brew uninstall` links over nothing it owns: Homebrew stops with "Could not
  symlink" (`brew link --overwrite cue` would replace the script, and `status` says so).
- Accounts: the prefix is shared by every macOS account, but the script reads the budget in the home of whoever runs cue
  (`~/.local/share/pronto/cue-budget`). An account that has not run `install` gets exit 127 from `cue` with a message, where Homebrew's cue
  ran before, and never an unbudgeted run. `plain-cue` says so before it changes anything.
- `bin/pronto-machine status` names every plain `cue` (on its PATH, in Homebrew's and `/usr/local`'s bin) that is no wrapper as
  not budgeted, so a Mac where one is back is stale; `CUE_PLAIN_DIRS` replaces those two folders.
- The script is the plain name only. A mise shim run on its own (`~/.local/share/mise/shims/cue`) runs the tool's own cue and is not
  budgeted by it.
