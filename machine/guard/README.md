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
2027-01-15T09:30:00-0300 t=1799000000 started version=6f621d99231a pid=24814 limitGiB=44.0 intervalMs=50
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
(`others`). Of 128 GiB, 53 GiB are left for cue. The most that appears between two looks is the overshoot, measured below: 8 GiB with
forty cues growing at 3.5 GiB/s each (`overshoot`). The limit has to be at most 53 − 8 = 45 GiB, and is 44.

**The range**, then, is above 40.3 and at most 45 GiB: not empty, but one the limit has to be chosen in with care. It is empty if cues
grow faster: at 8 GiB/s each the overshoot is 14 to 17.5, the limit would have to be 35 or lower, below the pool's 40; no record of a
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
process 33 ms, a 12 GiB one 136 ms to be reaped). The sampler of the tests (`../tests/guard/total.c`) therefore counts a process that vanished as still holding
what it held at the last look, draining at that rate, and reports two peaks: the one the guard sees and the one the Mac holds. Forty cues growing together
with the limit at 44 (five runs each at 50 ms; three at 200 ms), highest total of the Mac, in GiB:

| growth of each | predicted | peak at 50 ms | peak at 200 ms |
|---|---|---|---|
| 1 GiB/s | 46 | 46.0 to 47.5 | |
| 3.5 GiB/s | 51 | 50.5 to 51.5 | 67 |
| 8 GiB/s | 60 | 57.5 to 62.5 | 90 to 104 |

Counting the memory still being freed adds at most 0.5 GiB for forty growing cues: the peak comes before the kills, and a round of kills frees faster than the
survivors regrow. It matters only beside **one large victim**, whose memory stays held for about 16 ms a GiB after the guard has stopped it while the growing cues
beside it climb back toward the limit. Measured the same way, forty cues growing at 3.5 GiB/s beside one cue held at a fixed size:

| the large cue | runs | highest total of the Mac | over the 53 GiB left for cue |
|---|---|---|---|
| 30 GiB | 21 | 50.2 to 54.0 in 20 runs, 57.2 in one | in two runs: by 1 GiB for 11 ms, by 4 GiB once |
| 40 GiB | 6 | 51.5 in one; 59.5 to 62.2 in five | by 6.5 to 9 GiB for 18 to 38 ms |
| none | 5 | 50.5 to 51.5 | never |

So in this rare case (a large evaluation and a burst of forty growing cues together) the Mac goes over what is left for cue **for a moment, by up to 9 GiB for
under 40 ms, when both VMs are on**: it is in memory pressure, with 128 GiB in all, not out of memory. The limit cannot go lower to prevent it: the pool admits 40, and the range is empty
for that case (it would have to be 36 or lower).

At every other case measured the peak stays under the 53 GiB. At 200 ms it would not (67 at 3.5 GiB/s), which is why the interval is 50 ms.

## Install and go back

```sh
bin/pronto-machine guard install    # build guard.c, keep the old files, install the new ones, check the new version is the one running
bin/pronto-machine guard restore    # put the kept files back, and check them the same way
bin/pronto-machine guard check      # is the installed guard this checkout's? exit 0 current, 1 stale, 3 not installed
bin/pronto-machine guard limits     # the limit, the pool's budget and what the Mac has left; exit 1 when they do not fit
bin/pronto-machine guard build      # only the build
```

Run them as the owner, never with `sudo`: `install` and `restore` ask for sudo themselves, and only for `install`, `mv`, `rm` and
`launchctl` on the fixed paths below. Nothing from this checkout runs as root.

`install`: first the limit is checked against the pool's budget and the Mac (above; before sudo is asked). It builds `guard.c` with
`cc -Wall -Wextra -Werror -DLIMIT_GIB=<limit>`, version = the first 12 hex digits of the SHA-256 of the source and the limit (so a changed
source or limit is a new version), checks that the build it just made runs (`--audit`, `--version`), and prints the SHA-256 of what it will install. If
this version is already running it stops there. Otherwise it copies the installed binary and plist to
`/private/var/db/dev.pronto.cue-guard/previous/` (one generation: an install of a version already in place keeps the older one), puts the new
ones in place by rename, and restarts the daemon (`launchctl kickstart -k`, or bootout and bootstrap when the plist changed, since launchd
reads a plist only when it loads the job). Then it checks, for up to 20 s, that launchd runs a process other than the one it replaced,
whose program is the installed binary; for up to 10 s more, that the log has that pid's line `started version=<this version>`; and that the
installed file is the built one. If any of that fails it puts the old files back by the same steps and checks them (the same pid test;
the first guard did not say its version, so it is checked by SHA-256). The restart leaves about 2 to 3 seconds (`ThrottleInterval`)
without a guard.

`restore` is the same last step on its own, and works whether or not the new guard runs.

### What root runs and who can change it

| path | owner and mode | checked |
|---|---|---|
| `/Library/PrivilegedHelperTools/dev.pronto.cue-guard` | root:wheel 0755 | before and after: not a link, no setuid, no group or other write, no ACL |
| `/Library/LaunchDaemons/dev.pronto.cue-guard.plist` | root:wheel 0644 | the same, and its content: one argument, the binary above; no environment, other program, user, folder or watch; its log is `/var/log/dev.pronto.cue-guard.log` |
| `/private/var/db/dev.pronto.cue-guard/previous/{guard,plist}` | root:wheel 0755, 0644, in folders 0755 | the same, before they are restored |
| every folder above these | owned by root, not writable by the group or others | up to `/`, links resolved |

Every file reaches its place as a root-owned copy beside it (`.<name>.new`), compared with its source by SHA-256, and renamed over
the target. The daemon reads and runs nothing a user can write: the process table and the processes' own names, folders and command
lines (data it escapes), and the files above; its limit is a number fixed at build. The checkout, the build folder and the wrapper are never run or read by root.
What a same-user attacker can do: swap the build between the build and the copy (the copy is compared with the build's SHA-256, which the install prints
for the owner to compare with the source), or edit this script before it is run: both are the owner's own trust, since sudo asks
for the password. They cannot change what the daemon runs afterwards.

## Tests

`deno test -A machine/tests/guard_test.ts`: the guard's decisions in C (which workers, a start time that no longer matches, a pid that is
another program, a process that exits while it is read, the escaping); stand-ins for a runaway beside a small one, the fewest stopped,
thirty small ones left alone, another name left alone; the log's fields and a hostile command line; forty growing stand-ins at 3.5 and 8
GiB/s; the limit against the pool's budget (the same figure as slot.ts's own `cueMemBudget` in thirteen ways of setting it) and the Mac;
and the install in a folder that stands for the machine's root (with a `launchctl` that runs the built guard as an ordinary process):
install, install again, restore, a new guard that does not start, a changed plist, no guard installed, and each refusal above.
`machine/tests/cue_test.ts` holds the wrapper's message and the cases where it must stay quiet.
