# The cue guard

A root daemon, `dev.pronto.cue-guard`, that keeps the `cue` processes of a Mac from holding more memory than it has. It is the
last backstop under the cue budget (`../README.md`: the wrapper claims memory before an evaluation starts, the watchdog kills one
that grew past its claim or the machine's pressure). It exists because enough `cue` processes at once, started outside the pool or
grown past what they claimed, once held more than the Mac's memory and brought it down.

## The rule

Every 50 ms it adds up the physical footprint of the processes of one user (uid 501) whose executable is named exactly `cue`.
When the sum is over the **limit** (`limits`, 44 GiB) it stops the largest process, adds up again without it, and goes on until the rest
fit: the fewest processes it takes, largest first (all of them only when one runaway is all there is). A small evaluation beside a runaway one is not touched.

Nothing else counts. Not how many `cue` processes run (many small ones are normal: the wrapper runs an evaluation that held under
1 GiB outside the pool), not whether they came through the budget wrapper, not their environment.

A stop is, in order: measure the victim again (its name, owner and start time must still be the ones the look saw, so a pid reused
since is never touched), read its working directory, command line and ancestors (a few tens of microseconds; they are gone once it
is dead), `SIGKILL`, one log line. **No process is ever frozen or otherwise signalled**, so none can be left stopped if the guard
dies halfway. A victim that exited meanwhile, or whose pid is another program's now, is skipped and not logged.

The log, `/var/log/dev.pronto.cue-guard.log` (one line per event, written by launchd from the guard's stderr):

```
2027-01-15T09:30:00-0300 t=1799000000 started version=6f621d99231a pid=4242 limitGiB=44.0 intervalMs=50
2027-01-15T09:30:01-0300 t=1799000001 stopped pid=6965 reason=memory count=7 totalGiB=47.4 limitGiB=44.0 workerGiB=9.0 ppid=6930 anc=6930,6811,6810 cwd="/path/of/the/run" cmd="cue vet ./..."
```

`count` is the number of `cue` processes in the look, `totalGiB` what they held together, `workerGiB` what the stopped one held, `anc`
its ancestors (so the wrapper can find its own run's line), `cwd` and `cmd` escaped (a quote, a backslash and any control byte are
`\"`, `\\`, `\xNN`), the command line cut at 4 KiB. Every size is in GiB.

## What the person sees

The `cue` wrapper (`../cue`) looks for the line after a run fails: one whose time is not before the run's start and whose `anc` holds
the wrapper's own pid. When it finds one it says on stderr that the guard stopped the run, why, and what the cues held, and leaves the
exit code as the run had it:

```
cue: stopped by the cue guard (dev.pronto.cue-guard, log /var/log/dev.pronto.cue-guard.log): the cues on this Mac together held 47.4 GiB, over its limit of 44.0 GiB (memory), and this one held 9.0 GiB. The exit code stays as the run had it; run it again when other evaluations have finished.
```

A run that went through the pool exits 137 (a killed process). A run outside the pool goes through `/usr/bin/time`, which reports a
killed child as `time: command terminated abnormally` / `time: signal: Invalid argument` and exits **1**, like any failure: that is
how a stop looked before the message. The wrapper waits up to 0.4 s for the line when the exit is 137, since the guard logs after the
kill (within milliseconds), and for any other failure looks only when the log was written since the run began, and then waits at most 0.2 s more: a cue that failed on its own costs one
`stat`, and 0.2 s only when the guard logged something during the run. An exit of 137 with no line of the guard's (the watchdog, the kernel) says nothing.

## Where the numbers come from

`limits` holds them, and is the only place they are written: the limit is compiled into the daemon (it reads no file), the other two
are what `install` checks the limit against. The limit has to sit **above** what the pool admits and what our gates reach, and its
peak **below** what the Mac has left for cue.

**Above.** The pool admits claims up to `cueMem` (slot.ts: `CUE_MEM_GB`, else `~/.config/pronto/cue-mem-gb`, else half the RAM; 40 GiB
here). A claim is what the evaluation held the last time, a quarter more, so a run can grow past it, and slot.ts's `memAdmits` admits the
oldest ticket on an empty pool *whatever it claims*: one evaluation larger than the budget runs, alone. So a limit at the pool's number
stops work the pool admitted, and `install` refuses a limit that is not above the pool's budget. The highest total of cues the guard
has logged is 40.3 GiB (six running together; the first guard stopped at 40, so nothing above it could be seen). The limit is above both.

**Below.** What the rest of the Mac holds, measured at a busy moment (36 samples 5 s apart while the pool was full and the load average
was 10 to 30), every process but `cue`, by footprint: at most 32.7 GiB (WebKit 3.6, the Docker VM that runs now 3.0, deno 2.4,
headless Chrome 2.4, the Actions runners 1.7, postgres 1.7, the rest smaller), plus 5.5 GiB of wired kernel memory, plus the VMs
configured and not running at that moment: the factory VM 24 GiB and the release builder's 12 GiB. That is 74.2, rounded to 75 GiB
(`others`). Of 128 GiB, 53 GiB are left for cue. The most that appears between two looks is the overshoot, measured below: 6 to 8 GiB in most runs with
forty cues growing at 3.5 GiB/s each, 9.5 in the highest of five (`overshoot` is 8). The limit has to be at most 53 − 8 = 45 GiB, and is 44; the highest run, at 53.5 GiB, is over the 53 by 0.5 GiB for about 10 ms, and a limit of 43 would hold it.

**The range**, then, is above 40.3 and at most 45 GiB: not empty, but one the limit has to be chosen in with care. It is empty if cues
grow faster: at 8 GiB/s each the overshoot is 15 to 17.5, the limit would have to be 35 or lower, below the pool's 40; no record of a
real cue comes near that (below).

**A large evaluation.** One that holds more than the limit by itself, such as the 60.8 GiB one in the records, does not fit beside the VMs.
The pool admits it (alone, claiming 76 GiB) and the guard stops it when it reaches 44, as it would any cue. The wrapper says that this evaluation alone held
more than the limit and that it needs a higher limit with the virtual machines off, not to run it again; the exit code is the kill's. It is stopped again at the same
size every time. Running it needs a higher limit while the VMs are down (PRONTO-4905); a spec is never slimmed to fit. A safe Mac was preferred to that one run. With
neither big VM running the ceiling is 128 − 33 − 5.5 = 89 GiB and a limit of 80 would fit.

## What it costs and how fast it is

Measured on a 128 GiB, 18-core Mac with about 1,100 processes of the user, with stand-ins named `cue-test-6841` in the fixture build
(`-DFIXTURE`: a GiB is 4 MiB, so a stand-in growing 14 MiB a second is a cue growing 3.5 GiB a second; the stand-ins' own 1.3 MiB of
runtime is the same in both, which only makes a look of the fixture longer). `../tests/guard_test.ts` reruns them.

| | |
|---|---|
| a look, 40 stand-ins among all the processes | 0.4 ms on average, 0.5 to 3.5 ms at the longest under load |
| the daemon's CPU at 20 looks a second | about 1% of one core |
| reading and stopping one victim | 25 to 45 µs; ten to twenty-five victims in under 1 ms |
| the kernel freeing a stopped process | about 16 ms per GiB, in parallel across victims |
| the fastest a real `cue` grew | 1.0 GiB/s in a 50 ms window (one `vet`, 1.5 GiB in 3.7 s); at most 3.5 GiB/s averaged over a run (65,000 evaluations recorded) |

The most memory that can appear between two looks is `processes × growth × (interval + look + stops)`: 40 × 3.5 × 0.051 = 7 GiB.

A killed process leaves the process table, and so the guard's view, in 1 to 3 ms, but the kernel frees its memory afterwards: about 16 ms a GiB (a 2 GiB
process 33 ms, a 6 GiB one 86 ms, a 12 GiB one 136 ms to be reaped). The sampler of the tests (`../tests/guard/total.c`) therefore counts a process that vanished
(by the same reading the guard makes of one: `proc_pidinfo`, not a zombie, a footprint) as still holding what it held at the last look, draining at 16 ms a GiB, and reports
two peaks: the one the guard sees and the one the Mac holds. A test kills one stand-in under a sampler and holds that the count drains over the time the kernel takes.
Forty cues growing together, limit 44, 50 ms (five runs each; three at 200 ms), highest total the Mac holds, in GiB, and how long it was over the 53 GiB left for cue:

| growth of each | predicted | peak at 50 ms | over 53 GiB | peak at 200 ms |
|---|---|---|---|---|
| 1 GiB/s | 46 | 45.8 to 46.2 | never | |
| 3.5 GiB/s | 51 | 50.2 to 53.5 | once, by 0.5 GiB for 11 ms | 68.0 to 69.2 |
| 8 GiB/s | 60 | 59.0 to 61.5 | 60 to 100 ms, by up to 8.5 GiB | 100.5 to 102.0 |

With forty equal cues the memory still being freed adds up to 1 GiB: the peak comes before the kills, and a round of kills frees faster than the survivors regrow. It is large beside
**one large victim**. Its memory stays held for about 16 ms a GiB after the guard has stopped it, while the growing cues beside it climb back to the limit,
and the guard sees none of it. Forty cues growing at 3.5 GiB/s beside one cue held at a fixed size (ten runs each):

| the large cue | highest total the Mac holds | over the 53 GiB left for cue |
|---|---|---|
| 30 GiB | 64.8 to 67.8 GiB (the guard sees 50.0 to 52.8) | 0.29 to 0.40 s, by up to 14.8 GiB |
| 40 GiB | 75.5 to 79.8 GiB (the guard sees 55.5 to 65.0) | 0.54 to 0.61 s, by up to 26.8 GiB |
| none | 50.2 to 53.5 GiB | once, by 0.5 GiB for 11 ms |

**The 44 GiB limit was chosen on forty equal cues and does not cover this case.** A large evaluation, held while forty unbudgeted cues grow at the fastest rate a real one has
reached, takes the Mac over what is left for cue **by 15 to 27 GiB for about half a second**. With the other 75 GiB held (both VMs on, the rest of the Mac busy) that is 140 to 155 GiB of
128: the Mac swaps and is under pressure for that half second, and the watchdog's pressure rule, not this guard, is what acts if it lasts. No limit fixes it: the range of limits is empty
(at 3.5 GiB/s it would have to be 29 or lower beside a 30 GiB cue and 17 or lower beside a 40 GiB one, below the pool's 40). What would change the case is for the guard to count a stopped
process's memory as held until it is freed, which stops more healthy cues for memory that is about to come back; that is not done here.

The same holds at 8 GiB/s with forty equal cues: 59 to 61.5 GiB, over the 53 for 60 to 100 ms, and the range is empty there too (the limit would have to be 35 or lower). At 200 ms instead of 50 ms
the forty equal cues at 3.5 GiB/s peak at 68 to 69, which is why the interval is 50 ms.

## Install and go back

```sh
bin/pronto-machine guard install    # build guard.c, start the new guard beside the old, stop the old when the new has proved itself
bin/pronto-machine guard restore    # the same with the version that was kept
bin/pronto-machine guard check      # is the installed guard this checkout's? exit 0 current, 1 stale, 3 not installed
bin/pronto-machine guard limits     # the limit, the pool's budget and what the Mac has left; exit 1 when they do not fit
bin/pronto-machine guard build      # only the build
```

Run them as the owner, never with `sudo`: `install` and `restore` ask for sudo themselves, and only for `install`, `mv`, `rm` and
`launchctl` on the fixed paths below. Nothing from this checkout runs as root.

**One at a time.** The script holds an exclusive `flock` itself, on a file in `~/.cache/pronto/cue-guard` (a folder of its own, mode 700; the shared `~/.cache/pronto` is left as it is), taken on descriptor 9 with `perl` (macOS's `lockf` runs a command, which would leave the work in a process that a TERM to the script does not stop); the commands it runs get that descriptor closed. The kernel releases the lock when the script ends, however it ends, and a second `install` or `restore` is refused at once, before it changes anything. The rollback never removes the label `current` names, and a launchctl read that fails for any reason but "no such service" (exit 113) stops the run without touching anything.

**Two labels.** The guard is one of two launchd jobs, `dev.pronto.cue-guard` and `dev.pronto.cue-guard.b`, each with its own binary and plist and the one log. `install` and `restore`
put the new guard under the label that is not the current one, start it, and wait until it has proved itself: the same process alive for `stable` seconds, longer than the plist's
`ThrottleInterval` (2 s) after which launchd would start a guard that died, and, for a guard that says its version, its `started version=` line in the log. Only then, after checking that it still runs, is the guard it replaces staged in `previous/` under another name, the new one recorded as current
(`/private/var/db/dev.pronto.cue-guard/current`, root-owned), the staged copy renamed into place (so a restore's source is replaced only once the new guard is recorded), and the old job stopped and its files removed, with INT, TERM and HUP ignored from the staging on and the old guard stopped only if the new one still runs. Until then the old guard has never been stopped, so a failure,
a signal or a kill at any step leaves a guard running, and the way back is only to stop and remove the new one. The next `install` or `restore` removes whatever the other label still holds
(a leftover of one that did not finish) before it starts, and always loads the new plist afresh, so a plist placed and never loaded is never mistaken for a loaded one.
A guard the owner removed before is not started again: a failed install with no guard before it leaves no file and starts nothing. Before any install the first guard counts as current only while it runs; files that do not run, and a `current` that names a label with no files and no job, are debris, not a guard, and the next install clears them. `install` and `check` compare the installed plist with the one this checkout builds for that label, so a changed plist is installed and a stale one is reported, as well as a changed binary. If the current guard does not run, leftover files with no job are removed and the install repairs from there; if a leftover guard *runs* beside a current one that does not, nothing is touched, since it may be the only guard there is: the run says how to go on. A leftover that runs with both its files is the guard there is: the record is made to name it (or, for the first label, the record of the other is removed) and `bin/pronto-machine guard install` keeps it running until its replacement has proved itself. One that runs without both files cannot be kept, and one that is loaded and idle is not a guard: those are stopped first (`sudo launchctl bootout system/<label>`, a gap with no guard until the next step), together with the removal of a record that names the other label only when that recorded guard lacks a file: one with both its files is not named, since the next install keeps it in `previous/` (with no record it would be removed as debris, copied nowhere). A guard launchd is about to restart (2 seconds after it died) looks idle, so check again before stopping it. A job that will not stop keeps its files.

Two guards run side by side for the seconds a guard proves itself. That does no harm to the Mac: each stops the largest cue while the sum is over its own limit, so the stricter limit applies while both run (a leftover guard of an older version keeps its own, older limits until the next install or restore removes it), a victim the
other has already stopped is found gone and skipped without a line, and both write to the one log (each its own `started` line; a stop is logged by the one that made it).

`previous/` is only ever a guard that had proved itself and been recorded as current, so a build that never ran cannot replace it. `restore` is an install of that guard, and keeps the one it replaces in turn.
A kept guard that no longer starts replaces nothing: the running guard stays.

`install` first checks the limit against the pool's budget and the Mac (above; before sudo is asked). It builds `guard.c` with `cc -Wall -Wextra -Werror -DLIMIT_GIB=<limit>`, version = the first 12 hex digits of the SHA-256 of the source and the limit,
checks that the build it just made runs (`--audit`, `--version`), and prints the SHA-256 of what it will install; each file is checked against that digest before and after its copy. If this version is already current and running it stops there.

**An installed binary is never run to ask its version.** `check`, `install` and `restore` read the version out of the file (a `cue-guard-version=<12 hex>` string built in), and the first guard, which has none, is known by its SHA-256 (`09691c20…`, the one its own installer pins). Its source returns 2 on any argument but `--audit` before it reads a single process, so even run with `--version` it would not have entered its loop; a binary that is neither is an unknown version and is not run.

### What root runs and who can change it

| path | owner and mode | checked |
|---|---|---|
| `/Library/PrivilegedHelperTools/dev.pronto.cue-guard`, `….b` | root:wheel 0755 | before and after: not a link, no setuid, no group or other write, no ACL |
| `/Library/LaunchDaemons/dev.pronto.cue-guard.plist`, `….b.plist` | root:wheel 0644 | the same, and its content: its own label, one argument, its own binary; no environment, other program, user, folder or watch; its log is `/var/log/dev.pronto.cue-guard.log` |
| `/private/var/db/dev.pronto.cue-guard/{current,previous/guard,previous/plist}` | root:wheel 0644, 0755, 0644, in folders 0755 | the same, before they are used |
| every folder above these | owned by root, not writable by the group or others | up to `/`, links resolved |

Every file reaches its place as a root-owned copy beside it (`.<name>.new`), compared with the printed digest, and renamed over the target. The daemon reads and runs nothing a user can write: the process table and the processes' own names, folders and command lines (data it escapes), and the files above; its limit is a number fixed at build. The checkout, the build folder and the wrapper are never run or read by root.
What a same-user attacker can do: swap the build between the build and the copy (the copy is compared with the build's SHA-256, which the install prints
for the owner to compare with the source), or edit this script before it is run: both are the owner's own trust, since sudo asks
for the password. They cannot change what the daemon runs afterwards.

## Tests

`deno test -A machine/tests/guard_test.ts`: the daemon. The guard's decisions in C (which workers, a start time that no longer matches, a name or a user that is not a cue's, a pid that is another program, a process that
exits while it is read, the escaping); stand-ins for a runaway beside a small one, the fewest stopped, thirty small ones left alone, another name left alone; the log's fields and a hostile command line; the sampler's count of memory
still being freed; forty growing stand-ins at 3.5 and 8 GiB/s. Each run names its stand-ins itself, so two runs on one Mac do not touch each other.

`deno test -A machine/tests/guard_install_test.ts`: the install, restore and check, in a folder that stands for the machine's root with a `launchctl` that runs the built guard as an ordinary process, one per label. A TERM or a KILL at each of the
eight steps of an install and seven of a restore (and a second signal during the rollback) with, after each, a guard running and the next install finishing; a new guard that fails to bootstrap, never says it started, or dies after a second; no guard before it; a source or a copy that
changes after its digest was printed; a kept guard or plist that is not root-owned; the refusals above; the limit against the pool's budget (the same figure as slot.ts's `cueMemBudget` in thirteen ways of setting it) and the Mac.

`machine/tests/cue_test.ts` holds the wrapper's messages and the cases where it must stay quiet.
