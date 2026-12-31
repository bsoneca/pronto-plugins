// A slot: one of several local stacks on one machine at once, of this app or any other, each on
// ports of its own. The same file in every app with a local stack, copied unchanged, and frozen: a
// byte-identity guard (tests/lint.ts, guard-slot) fails an app whose copy differs from
// apps/brawl-chess's, and ci checks one app, not all, when only the shared copies change.
//
// It is a static semaphore, nothing more (docs/queue-research-2026-11-07.md): GitHub's runner pools
// cap who may start, this file only keeps stacks off each other's ports and the `cue` evaluations off
// the machine's memory, by what each claims. It measures nothing before it admits: no load, no cores, no
// memory (a cue's own resident size is read while it runs, to correct its claim; the machine's free
// memory is read as a veto on starting another evaluation or a heavy claim).
//
//   Ports. Slot n's ports are STACK_PORT_BASE + 100·(n-1) onward, for STACK_SLOTS slots, each default following
//   the host's ephemeral range (portConfig): the door (CADDY_DOOR_PORT, and
//   CADDY_TLS_HOST_PORT, which ORIGIN names) first, then each ${<VAR>_PORT:-<n>} variable of
//   .bayt/process-compose.yaml by name, then each port a process reads as a literal (`PORT=N`, `--port N`), by number, wherever it appears; a port only a probe or a url names keeps its number. Above the
//   10000-32767 bayt and pronto-identity hash an app's ports into, below the host's ephemeral ports: 33000 x 160
//   on a macOS machine (its ephemerals start at 49152), 61000 x 45 on a stock Ubuntu one (its /proc range is
//   32768-60999, and 61000 is the first base clear of it). Accounts on one machine split that window with
//   STACK_PORT_BASE and STACK_SLOTS: 33000 x 80 and 41000 x 80 on a Mac, 61000 x 22 and 63200 x 23 on Linux. The stack runs from the slot's own copy of the app
//   (<pool>/slot-<n>/app): every entry a link to the checkout's, but .bayt/process-compose.yaml,
//   written with the slot's ports. A slot is held as <pool>/slot-<n>/pid (STACK_POOL, else
//   /tmp/pronto-stacks); STACK_SLOT=<n> asks for one by number (a command run under tests/slot.ts is
//   given its slot there; a claim of its own for that number fails at once, naming the holder).
//
//   Weight. A holder declares its weight, a plain count: a launch ½ (it idles), a stack 1, a gate 3
//   (integrate@local with the few `slow` scenarios throttled: about 2.9 cores on average in a timed Bonk Chess run of
//   2026-11-19, 3555 s of CPU over the 1225 s it held its claim with every scenario, and 2.25-2.6 per gate by app
//   from the machine's busy cores against the live claims over 2026-11-08..19, PRONTO-841), a rehearsal 6, a scenarios pass 6,
//   its Premium lane 2, a unit suite's run (tests/unit.ts claims it when nothing above it holds one) 1 (0.65 to 1.66 cores a suite, median 1.05,
//   over 15 suites, PRONTO-4453); STACK_WEIGHT=<n> or --weight <n> names another. The budget is fixed:
//   STACK_BUDGET, else every core but STACK_RESERVE (3): 15 on an 18-core Mac. A claim is admitted
//   when the weight held, the weight of every live ticket older than its own (they reserve their room)
//   and its own fit the budget; the oldest ticket is admitted on an empty pool whatever it weighs.
//   Backfill (PRONTO-1900): tickets that fit go first come first served; the first one that does not (the head)
//   is the only one protected, and a lighter claim behind it may pass while the room is idle: for the first
//   STACK_HEAD_WAIT seconds (600) whenever it fits now, then only when it also fits beside the head once the
//   release that holds the machine is gone (backfillAhead), counting the wait from when the head's ticket asked.
//   A head that has waited past it drains the line. A release ticket ahead keeps the line first come first served,
//   and a runner job (GITHUB_ACTIONS) is admitted with no release holding, so head protection does not bind it.
//   A heavy claim is never starved: each blocked ticket becomes the head in turn. There is no release
//   lane and no ci lane (STACK_CI_LANE is accepted and ignored, and STACK_RELEASE_LANE only sets, with the release's own weight, the cap on what another pool's ordinary claims count for a release, below): GitHub's runner
//   pools separate release, gate and ci, not this file. The one priority is a release's hold (below).
//
//   Reclaim. Every claim, under the pool's lock, frees what dead pids left: job-<pid> dirs, queue
//   tickets, and slot-<n> dirs whose holder is gone and no port of whose range answers (a stack
//   orphaned by a killed holder keeps its slot until it is down; a claim refused a slot names what
//   listens there, its pid and its parent). On a Mac it also removes the System V shared
//   memory segments dead postgres left (leakedSegments), of which the machine has only 32.
//
//   Run folders. A launch's and a gate's work folders (slot.<pid>.*, gate.<pid>.*) live in STACK_RUNS,
//   else ~/.cache/pronto/stacks, not $TMPDIR, whose old files macOS deletes at 03:35 (PRONTO-851); a
//   claim removes those whose pid is dead and that are a day old.
//
//   Nested. A claim with a live holder above it (by the process tree, or STACK_JOB, the job that ran
//   it, or STACK_SLOT, the slot of the command it runs under) is admitted at once inside that
//   holder's weight: it adds none (its record says weight 0 and `in=<holder>`), takes no ticket, and
//   a stack still gets a free slot of its own, for its ports. A claim that waited for its own holder
//   would wait for ever (2026-11-07 09:22 BRT).
//
//   A release holds the machine (PRONTO-894; the owner, 2026-11-19: "Gates wait"). While a claim made
//   with STACK_PRIORITY=release and a weight above 0 holds or waits (its record says `prio=release`, its
//   ticket `prio=release`), every other claim with a weight above 0 waits, GitHub Actions jobs too (load was
//   90-131 on 2026-11-19 with a rehearsal and runner jobs at once). A waiting claim's STACK_WAIT_MINUTES
//   deadline is reset while a release holds it, and its message names the release. Beside a running rehearsal
//   (the owner, 2026-11-20: "Admit while there's room"): while a release holds a slot and none waits for one, a
//   held claim is admitted, a runner job too, while the machine's load1 (Deno.loadavg, as release-cron reads it) is
//   under STACK_HOLD_LOAD (else one per core: 18 here) and its weight fits the budget beside the holders and the
//   tickets older than its own; at or over it, it waits. A release that waits keeps its room. Not held: weight-0
//   claims (cue memory alone, watches) and nested claims. A release claim waits only for room beside the
//   running holders: it skips the tickets of other claims ahead of it, counting older releases only (so
//   does a claim a release holds, whose own `ahead` is only the releases'). A release counts only
//   while its process started before its record or ticket was written (a pid reused by another process
//   is no release) and for STACK_RELEASE_HOLD_MAX hours (else 12) from that write (a waiting release's ticket, a holding
//   one's pid file, written once at admission: its record's weight is rewritten as its memory changes, so its mtime says
//   nothing of age; and the start is read again at every poll, never kept: PRONTO-974): a hung or stale release
//   stops holding, and the claims it held then fail at STACK_WAIT_MINUTES as before.
//   A release counts every live release against the budget, whichever pool it holds in (PRONTO-2693, PRONTO-2544): with STACK_RELEASE_HOLD_POOLS set
//   (comma-separated `<pool path>:<uid>`; or the single pair STACK_RELEASE_HOLD_POOL and STACK_RELEASE_HOLD_UID; ideally pools that release jobs alone write; a pool PR code can
//   write is only as trusted as its account, since a record proves only its writer's account, and a forged one can stall a release, PRONTO-2573), a release claim adds the weight of the
//   other account's live claims, ordinary ones (gates, ci) as well as releases, and of their release tickets asked before
//   its own to what it waits behind, by the same trust checks; its STACK_WAIT_MINUTES deadline is reset only while they are what it waits on. Two releases that fit together run side by side; two that do not
//   queue, the younger waiting (never refused; of two asked in the same millisecond, the lower pid goes first). Its tickets are read before its
//   holders, and a pool that exists but cannot be read makes the claim wait with the cause, never read as empty. Only a release reads it; the other pool's ordinary claims count as held weight and its release tickets as room ahead, but no PR or ci claim waits on it (PRONTO-2701).
//   Another account's release (PRONTO-762: pull-request jobs run as pronto-pr, with a pool of its own,
//   beside the owner's): STACK_HOLD_POOLS, comma-separated `<pool path>:<uid>` (or the single pair STACK_HOLD_POOL and STACK_HOLD_UID),
//   the numeric uid that must own each pool, make a claim also held by a live release record in any of them, by the same rule and message, with the same wait
//   deadline reset and the same hours cap. It is read-only and follows no link (every dir and file is lstat-ed
//   and must be a real one of that uid; the file is opened and its handle's dev and ino must be the lstat's),
//   reads a few KB of it, and writes nothing there. Its process must live and have started no later than the
//   record, and it reads the release's waiting tickets (queue/, cue-queue/) by the same rules, before its holders (a release
//   publishes its holder, then removes its ticket: read the other way round, one moving between is seen as none). A wait or a
//   status line names such a release by its pid and a fixed label, never its own (a claim's --what is free text). a uid is
//   digits and not this account's; none set: no change. Only a weighted claim that is no release reads
//   it. It is cooperative: it orders honest pull-request jobs, and a job's code can skip its own slot.ts, so it is
//   no security boundary.
//
//   This account's own pool (and its queue/, cue-queue/, slot and job dirs) must be a real directory of this uid
//   that no other account can write, or a claim refuses it and writes nothing (another account could have made
//   the path first, after a reboot, and planted links to write through).
//   Without a release, a claim made inside a GitHub Actions job (GITHUB_ACTIONS=true: ci's checks,
//   gate.yml's gates) is admitted at once on cores, its weight still held: the runner pools are its
//   cap (docs/queue.md), and a job holding a runner while it waits here queues twice. The cue memory
//   budget still applies, and so does the weight budget to a top-level cue's cores (--mem with
//   --weight, PRONTO-761/837): a runner's evaluation waits for them as any other.
//
//   Cue memory (PRONTO-870, which replaced the cue lock: a gate's generate queued 44 of 92 minutes
//   behind it for about one minute of work, on a 128 GB Mac whose learned peaks are p95 0.5 GB, p99
//   2.2 GB, largest 26.7 GB). A job that names --mem <GB> (the cue wrapper, machine/cue: an evaluation
//   of up to tens of GB; 21 at once ran macOS out of memory on 2026-11-05) claims that memory from a
//   budget of its own, CUE_MEM_GB (half the machine's memory; one evaluation at a time where that cannot be read), and --cores-claim <n> of CUE_CORES (every core but
//   STACK_RESERVE): several evaluations run at once while their claims fit. The line is <pool>/cue-queue,
//   nested or not, strictly first come first served: a claim is admitted when the memory held by the live
//   holders, the memory reserved by every ticket older than its own and its own fit the budget, and the
//   same for its cores; the oldest ticket is admitted on an empty pool whatever it claims. A small claim
//   never passes a large one waiting ahead (no starvation). The one exception: a weighted ticket blocked on stack weight keeps its
//   reserved memory against every top-level claim, and only a NESTED claim (the work a holder above it needs to finish before
//   it frees the cores the ticket waits for) passes it (cueReserves, PRONTO-892). A holder's record is
//   "<pid> <weight> cue mem=<GB> cores=<n>", its ticket "<weight> [nested=1 ]mem=<GB> cores=<n> <what>":
//   a record or ticket without mem= (a copy of this file from before the budget) claims the whole of
//   CUE_MEM_GB, which is the old lock. While the job runs it rewrites its record every second with
//   mem=max(claim, resident size), so an evaluation grown past its claim counts at its real size, and
//   writes job-<pid>/child, the process it runs: a holder alive whose child has been dead for 60 s is
//   stuck, counts for no memory, and is logged. While kern.memorystatus_level is under CUE_MIN_FREE_PCT
//   (20) no claim is admitted but the head of the line on a pool holding no cue memory. Cue cores stay
//   outside the stacks' weight budget (PRONTO-838). --weight <n> beside --mem makes it weigh cores in that
//   weight too (an evaluation keeps several busy: a ~9 core one ran at weight 0 on 2026-11-18): one that
//   is not nested is then one ticket in both lines, the cores' and the cue line's, admitted under the
//   pool's lock only when both admit, so it holds nothing while it waits. A nested one (a holder above
//   it) weighs none and waits in the cue line behind the nested tickets older than its own only: waiting
//   behind a top-level ticket that waits for the cores its own holder keeps would wait for ever. A top-level ticket at the head
//   of the cue line that fits by itself and has waited over CUE_HEAD_WAIT seconds (600) is waited for by the nested claims newer than it
//   (PRONTO-775), except those under a holder that keeps stack weight when that ticket is a weighted one that would not be admitted
//   now beside everything held (or that a release or a short memory keeps out): it may wait for that holder, which waits for them
//   (headBlocked, PRONTO-1861). A weighted ticket that would be admitted now is waited for, so a gate's nested evaluations cannot
//   pass it for ever, and it goes next (a heavy ticket, weight 4 or more, behind a heavy holder or other tickets is not: its memory need is unknown). Without
//   --weight a --mem job weighs none, as before. --mem-learn <file> writes its peak (GB) there at the
//   end, for the wrapper's next run; --cores-learn <file> the cores it kept busy at its busiest (the peak of its
//   CPU use over 10 s windows, capped at GOMAXPROCS, once it ran 5 s: a run that failed only raises it);
//   --wait-out <file> the seconds from its ticket to its admission. A job the memory watchdog
//   (machine/watchdog.sh) killed under pressure or for the cues' total, not for its own size, waits its turn
//   again, once, claiming the larger of its claim and the peak it had held.
//
//   Heavy claims and memory (PRONTO-1752). A claim of cores of weight STACK_MEM_MIN_WEIGHT (4) or more, a rehearsal or an
//   integrate@k8s, is also admitted only while the machine has STACK_MIN_FREE_PCT (else CUE_MIN_FREE_PCT, 20) % of its memory
//   free and, once it has run, the memory available (vm_stat) its last peak needed (the resident size of everything it started,
//   kept in ~/.cache/pronto/slot-mem): the kernel killed Studio's helm when swap was full. The head of the line on a pool
//   holding no other heavy claim is never vetoed. A heavy run that is killed (SIGKILL, or exit 137) while the machine fell under STACK_STARVED_PCT (5) %
//   free says "no verdict: memory" and exits 3. A release waits for memory too, and so may miss its gap.
//
//   A claim that does not wait (claim(..., false), as a rehearsal's extra lanes) is asked once, in its
//   place in the line, and gives back no slot when it is not admitted then. The wait has no
//   wall-clock limit but progress: a claim fails after STACK_WAIT_MINUTES (else 120) in which no
//   ticket ahead of it left and no weight held dropped.
//   STACK_CANCEL_FILE=<path> (unset: off): a claim gives up once that file exists, exit 75 and `slot: gave up ...: <path> (STACK_CANCEL_FILE) exists ...`: asked before its first try, at every poll while it
//   queues, and once more when it was admitted (the slot it was granted is given back). The command a claim admits is not given the variable, so a claim it makes itself never sees it.
//   (PRONTO-1076: release-cron names its cancel marker to a preview's `up` in RELEASE_CRON_PREVIEW_CANCEL; the app's command that may be cancelled sets STACK_CANCEL_FILE from it, so a cancelled run does not
//   hold its lock while that command queues, nor start what it was queued for.)
//
//   deno run -A tests/slot.ts <command...>   the command on a slot, in the slot's copy, with
//                                            APP_URL, ORIGIN and every port variable set
//   deno run -A tests/slot.ts launch         the stack itself, as launch@local, until stopped
//   deno run -A tests/slot.ts launch --watch the same, warm: an edit lands without a relaunch
//   deno run -A tests/slot.ts ./saytw launch@local
//   deno run -A tests/slot.ts ./saytw launch@host   the same stack: an app on an upstream pronto runtime, which has no
//                                            integrate-local.ts and no `local` rules, has the host verbs only (PRONTO-1768)
//                                            generate and build in the checkout, then launch
//   deno run -A tests/slot.ts ./saytw integrate@host
//                                            generate and build in the checkout, then integrate@host's
//                                            suites in the slot's copy (an engineer's local gate)
//   deno run -A tests/slot.ts ./saytw integrate@local
//                                            the same host tier, as the gate runs it (PRONTO-470): the
//                                            gate's secrets check, the last release's database, the
//                                            visual lint slowed, and the pass stamped (`gate`, below)
//   deno run -A tests/slot.ts --weight <n> --what "<label>" -- <command...>
//                                            claims <n> of the budget, no stack, no ports moved, runs
//                                            the command where it is, releases on exit (a job is held
//                                            as <pool>/job-<pid>)
//
// A launch is a stack kept up for someone to use, and forgotten: three of them held slots for 16 h
// after their sessions were gone. So it ends after an hour (STACK_LAUNCH_TTL seconds, 3600; 0 =
// none): at the deadline it stops its stack, frees the slot, and logs what it stopped to stderr and
// to the slot's owner file. The deadline is <pool>/slot-<n>/deadline (ms since the epoch);
// `renew [<slot n>|<pid>]` pushes it to now + the TTL. Only a launch has one.
//
//   deno run -A tests/slot.ts status         the slots held: holder, what, since when, deadline
//   deno run -A tests/slot.ts renew [n|pid]  a launch's deadline to now + STACK_LAUNCH_TTL
//   deno run -A tests/slot.ts sweep-browsers playwright's browsers (ms-playwright cache) whose owner is gone
//                                            (ppid 1) and that are older than 30 min, killed and logged
//
// Browsers (PRONTO-450). A claim's release kills every ms-playwright browser in its process tree, and
// every claim sweeps the orphans first (and, for a claim that died, the ones started since it began).
// Only the cache's browsers whose owner is the claim or gone: never the user's own Chrome. The runners
// close their own (tests/browser.ts); this is the machine's side of it.
//
// The run owner (PRONTO-684). A job, a gate and a launch run their command as the root of a run this process owns, and
// when the command ends (passes, fails, times out, or gets INT, TERM or HUP) everything it started ends with it, however
// it hid (a double fork, setsid, a parent that exited first, an Apple binary): the kernel's responsible pid on a Mac, a child
// subreaper on Linux (ownRun, below). What is left after TERM and KILL fails the run, named. A claim inside a live run does not
// own: it runs its command as before, and the outer owner covers it.
//
//   deno run -A tests/slot.ts own [--what <label>] [--grace <s>] [--timeout <s>] [--root-out <file>] -- <command...>
//                                            the owner alone, no claim: ends 130 on INT or TERM, 129 on HUP, 124 on --timeout
//   deno run -A tests/slot.ts detach --what <label> -- <command...>
//                                            a command that joins no run (colima's VM, which outlives the run that started it)
//   deno run -A tests/slot.ts member <root pid> <pid>   exits 0 when <pid> is in the run of <root pid>, 1 when not
//   deno run -A tests/slot.ts leftovers      what runs whose owner is gone left behind (it only reports, for now)
//
// Run inside the app's toolchain (mise exec), which has process-compose, as the verbs are.

const app = new URL("..", import.meta.url).pathname.replace(/\/$/, "");
const defaultPool = "/tmp/pronto-stacks";
const pool = Deno.env.get("STACK_POOL") || defaultPool;
// One pool for the machine (PRONTO-774): a STACK_POOL that is not the default is a second pool, whose
// holders no claim in the default pool sees, so admission counts about half the load. The warning, or
// null when the pool is the default (an empty STACK_POOL reads as the default), or when STACK_HOLD_POOLS or STACK_HOLD_POOL is set:
// an account's runner has its own pool on purpose and reads the others' holds through them (runners/setups.cue).
export const poolWarning = (set: string | undefined, hold?: string): string | null =>
  !set || set === defaultPool || hold ? null
    : `STACK_POOL is ${set}, not ${defaultPool}: its holders are invisible to every claim in the default pool, so admission sees only part of the load; unset STACK_POOL (and STACK_BUDGET) in the shell's startup files`;
let poolWarned = false;
const warnPool = () => {
  const w = poolWarning(Deno.env.get("STACK_POOL"), Deno.env.get("STACK_HOLD_POOLS") || Deno.env.get("STACK_HOLD_POOL"));
  if (w && !poolWarned) { poolWarned = true; say(`warning: ${w}`); }
};
const budget = Number(Deno.env.get("STACK_BUDGET") ?? Math.max(1, navigator.hardwareConcurrency - Number(Deno.env.get("STACK_RESERVE") ?? 3)));
const asked = Number(Deno.env.get("STACK_SLOT") ?? "0");
// The cue memory budget (GB) and cores (PRONTO-870): what the evaluations claimed through --mem and --cores-claim may add up to.
// A value that is not a finite number above 0 is the default.
const positive = (v: string | undefined, def: number) => { const n = v === undefined || v.trim() === "" ? NaN : Number(v); return Number.isFinite(n) && n > 0 ? n : def; };
// The default cue memory budget is half the machine's physical memory minus any VM memory reservation (GB; CUE_MEM_GB
// and ~/.config/pronto/cue-mem-gb override it). Where the memory cannot be read it is one evaluation at a time
// (a budget no claim but the oldest fits in): never a number written for another machine.
export const cueMemDefault = (totalBytes: number | undefined, vmReserveGb = 0): number => {
  if (totalBytes === undefined || !Number.isFinite(totalBytes) || totalBytes <= 0) return 0.001;
  const reserve = Number.isFinite(vmReserveGb) && vmReserveGb > 0 ? vmReserveGb : 0;
  return Math.max(0.1, Math.floor(((totalBytes / 2 ** 30 / 2) - reserve) * 10) / 10);
};
/** Resolves the effective cue memory budget: explicit CUE_MEM_GB env > machine config file (~/.config/pronto/cue-mem-gb) > cueMemDefault. */
export const cueMemBudget = (envVal: string | undefined, fileVal: string | undefined, totalBytes: number | undefined, vmReserveGb = 0): number =>
  positive(envVal, positive(fileVal, cueMemDefault(totalBytes, vmReserveGb)));
const readCueMemFile = (): string | undefined => {
  const home = Deno.env.get("HOME");
  const file = Deno.env.get("PRONTO_CUE_MEM_FILE") ?? (home ? `${home}/.config/pronto/cue-mem-gb` : undefined);
  if (!file) return undefined;
  try { return Deno.readTextFileSync(file).trim(); } catch { return undefined; }
};
const physicalMemory = (): number | undefined => { try { return Deno.systemMemoryInfo().total; } catch { return undefined; } };
const vmReserveGb = positive(Deno.env.get("CUE_VM_RESERVE_GB"), 0);
const cueMem = cueMemBudget(Deno.env.get("CUE_MEM_GB"), readCueMemFile(), physicalMemory(), vmReserveGb);
// The machine's one-minute load, as release-cron reads it. A failed read throws with its cause: a claim a release holds
// keeps moving its deadline, so a read that failed every poll would hold it through the whole release (PRONTO-1020).
export function load1(read: () => number[] = () => Deno.loadavg()): number {
  let v: number | undefined;
  try {
    v = read()[0];
  } catch (e) {
    throw new Error(`load1 could not be read beside a release (Deno.loadavg): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
  if (!Number.isFinite(v)) throw new Error(`load1 could not be read beside a release (Deno.loadavg): no number, got ${v}`);
  return v as number;
}

// The load1 under which a claim a release holds is admitted beside a running rehearsal: one per core (besideRelease).
// An explicit value that is not a finite number above 0 throws, naming the variable and the value: only unset or empty is the default.
export const holdLoadOf = (v: string | undefined, cores: number): number => {
  if (v === undefined || v.trim() === "") return cores;
  const n = Number(v);
  if (!Number.isFinite(n) || n <= 0) throw new Error(`STACK_HOLD_LOAD must be a number above 0, got ${JSON.stringify(v)}`);
  return n;
};
const holdLoad = holdLoadOf(Deno.env.get("STACK_HOLD_LOAD"), navigator.hardwareConcurrency);
const cueCores = positive(Deno.env.get("CUE_CORES"), Math.max(1, navigator.hardwareConcurrency - Number(Deno.env.get("STACK_RESERVE") ?? 3)));
// How long a top-level cue ticket waits at the head of the cue line before nested claims newer than it wait for it (seconds; PRONTO-775).
const cueHeadWaitMs = positive(Deno.env.get("CUE_HEAD_WAIT"), 600) * 1000;
// How long the head of the cores' line, the first ticket that does not fit, is protected from lighter claims passing it (seconds; PRONTO-1900).
const stackHeadWaitMs = positive(Deno.env.get("STACK_HEAD_WAIT"), 600) * 1000;
// The most cores one cue may use (the wrapper's GOMAXPROCS: CUE_MAX_CORES, 7, at most the stack budget): what --cores-learn is capped at.
const cueGomax = () => positive(Deno.env.get("GOMAXPROCS"), Math.max(1, Math.min(positive(Deno.env.get("CUE_MAX_CORES"), 7), budget)));
const say = (s: string) => console.error(`slot: ${s}`);

// The host's ephemeral (outgoing-connection) ports: macOS's 49152-65535, Linux's from procfs. A Linux host whose
// range cannot be read says so, rather than guessing the stock Ubuntu range and handing out ports the host uses.
export const ephemeralRange = (): { lo: number; hi: number } => {
  if (Deno.build.os !== "linux") return { lo: 49152, hi: 65535 };
  const file = "/proc/sys/net/ipv4/ip_local_port_range";
  let text = "";
  try { text = Deno.readTextFileSync(file); } catch (e) { throw new Error(`cannot read this host's ephemeral port range (${file}: ${(e as Error).message}): set STACK_PORT_BASE and STACK_SLOTS`); }
  const [lo, hi] = text.trim().split(/\s+/).map(Number);
  if (!(Number.isInteger(lo) && Number.isInteger(hi) && lo > 0 && hi > lo)) throw new Error(`this host's ephemeral port range is not "lo hi" (${file}: ${JSON.stringify(text.trim())}): set STACK_PORT_BASE and STACK_SLOTS`);
  return { lo, hi };
};

// Slot ports start at STACK_PORT_BASE and there are STACK_SLOTS slots, so accounts
// on one machine split the window: 33000 x 80 and 41000 x 80 on a Mac, 61000 x 22 and 63200 x 23 on Linux
// (PRONTO-2270, PRONTO-3844). Both defaults follow the host's ephemeral range, not a number of one machine:
// 33000 while its slots end clear of the range (macOS: 160 slots end at 48999), and past it otherwise
// (eph.hi + 1, 61000 on a stock Ubuntu, whose range runs to 60999), with as many slots as fit under 65536
// (45 from 61000). The base is an integer from 32768 (above the 10000-32767 hash range) whose last port,
// base + 100 * slots - 1, is 65535 or below; a window that overlaps the host's ephemeral ports warns. Read on
// first use, so a bad value breaks only what needs ports. `eph` is the host's range, a parameter so a case
// can hold it; the host's own is read only when a default or the warning needs it.
export const portConfig = (baseV: string | undefined, slotsV: string | undefined, warn: (s: string) => void = () => {}, eph?: { lo: number; hi: number }) => {
  const sl = slotsV?.trim(), b = baseV?.trim();
  if (sl && (!/^[0-9]+$/.test(sl) || Number(sl) < 1 || Number(sl) > 160)) throw new Error(`STACK_SLOTS must be an integer from 1 to 160, got ${JSON.stringify(slotsV)}`);
  const want = sl ? Number(sl) : 160;
  // Defaults: 33000 when `want` slots from there end clear of the host's ephemeral ports, else just above them.
  const range = eph ?? (b ? undefined : ephemeralRange());
  const base = b ? Number(b) : (33000 + 100 * want - 1 >= range!.lo && 33000 <= range!.hi ? range!.hi + 1 : 33000);
  // A base given by hand keeps 160 slots unless STACK_SLOTS says otherwise (its range is then checked below);
  // a default base takes as many as fit under 65536.
  const slots = sl ? want : b ? 160 : Math.min(160, Math.floor((65536 - base) / 100));
  const top = 65535 - (100 * slots - 1);
  if (!b && (slots < 1 || base > top)) throw new Error(`this host's ephemeral ports ${range!.lo}-${range!.hi} leave no room for ${want} slots above them: set STACK_PORT_BASE and STACK_SLOTS`);
  if (b && (!/^[0-9]+$/.test(b) || base < 32768 || base > top)) throw new Error(`STACK_PORT_BASE must be an integer from 32768 to ${top} (its ${slots} slots must end at or below 65535), got ${JSON.stringify(baseV)}`);
  // A base by hand is checked against the host's range when it can be read; an unreadable one only skips the warning.
  let r = range;
  if (!r) { try { r = ephemeralRange(); } catch { /* no warning without a range */ } }
  if (r && base <= r.hi && base + 100 * slots - 1 >= r.lo) warn(`STACK_PORT_BASE ${base} with ${slots} slots reaches ${base}-${base + 100 * slots - 1}, into this host's ephemeral ports ${r.lo}-${r.hi}`);
  return { base, slots };
};
let config: { base: number; slots: number } | undefined;
const stackPorts = () => config ??= portConfig(Deno.env.get("STACK_PORT_BASE"), Deno.env.get("STACK_SLOTS"), (m) => console.error(`slot: ${m}`));
// The door of slot n: the first port of its range of 100.
export const doorOf = (n: number, base = stackPorts().base) => base + 100 * (n - 1);

// queued and admitted: when the claim asked for its slot and when it got it (ms since the epoch).
export type Slot = { n: number; dir: string; door: number; env: Record<string, string>; release: () => void; queued: number; admitted: number; free: number };

// The slot's ports, from the app's process-compose: the variables and the literals, each its own.
// `door`: slot n's first port, the base's own unless a case holds it (the unit cases, on any host's range).
export const layout = (compose: string, n: number, door = doorOf(n)) => {
  const base = door;
  const doors = ["CADDY_DOOR_PORT", "CADDY_TLS_HOST_PORT"];
  const vars = [...new Set([...compose.matchAll(/\$\{([A-Z0-9_]+_PORT):-[0-9]+\}/g)].map((m) => m[1]))].filter((v) => !doors.includes(v)).sort();
  // A literal port moves only where a process reads it, and then everywhere it appears (its probe, its url): `PORT=N` (a whole word or a `_PORT` suffix), `ADDR=` and `LISTEN=` (with a
  // host before the port or not), a flag `--port N`, `--port=N`, `--db.port N` (not `--import`, `--export` or `--report`), in an argv list or in a flow sequence. A port that only a probe or
  // a url names (`127.0.0.1:N`, a readiness or liveness probe, however its command is folded) is one no process of the file carries: bayt keeps a port without `env` as it is, and a service that
  // fixes its own listens on it whatever the slot, so moved, its probe would watch a port nothing binds. Those it leaves are `fixed`: the claim refuses a slot while one answers.
  const probes: string[] = [];
  const read = compose.split("\n").filter((l) => !l.includes("bayt microcheck") || (probes.push(l), false)).join("\n")
    .replace(/^( *)(?:readiness|liveness)_probe:[^\n]*(?:\n(?:\1 +[^\n]*|[ ]*))*/gm, (b) => (probes.push(b), ""));
  const num = "([0-9]{4,5})\\b";
  const flag = "--(?:[a-z.-]*[.-])?port";
  const literals = [...new Set([
    ...read.matchAll(new RegExp(`(?<![A-Za-z0-9])(?:[A-Z0-9_]*_)?(?:PORT|ADDR|LISTEN)=(?:(?:\\[[0-9a-f:.]*\\]|[\\w.]*):)?${num}`, "g")),
    ...read.matchAll(new RegExp(`${flag}(?:=|[ ]+|["']?,[ ]*["']?)["']?${num}`, "g")),
    ...read.matchAll(new RegExp(`^[ ]*-[ ]*["']?${flag}["']?[ ]*\\n[ ]*-[ ]*["']?${num}`, "gm")),
  ].map((m) => Number(m[1])))].sort((a, b) => a - b);
  // Fixed: a port a probe of this file checks. A port only a url names (a machine's own service the app reaches) is not the app's to hold.
  const checked = probes.join("\n");
  const named = new Set([
    ...checked.matchAll(/(?:localhost|127\.0\.0\.1):([0-9]{4,5})\b/g),
    ...checked.matchAll(/--[a-z-]*port[= ]+([0-9]{4,5})\b/g),
  ].map((m) => Number(m[1])));
  const fixed = [...named].filter((p) => !literals.includes(p)).sort((a, b) => a - b);
  if (1 + vars.length + literals.length > 100) throw new Error("more than 100 ports in .bayt/process-compose.yaml");
  const ports: Record<string, number> = Object.fromEntries(doors.map((v) => [v, base]));
  vars.forEach((v, i) => ports[v] = base + 1 + i);
  const moved = new Map(literals.map((p, i) => [p, base + 1 + vars.length + i]));
  const text = compose
    .replace(new RegExp(`\\b(${literals.join("|") || "$^"})\\b`, "g"), (p) => String(moved.get(Number(p))))
    .replace(/\$\{([A-Z0-9_]+_PORT):-[0-9]+\}/g, (m, v) => ports[v] ? `\${${v}:-${ports[v]}}` : m);
  return { door: base, ports, moved, text, fixed };
};

// The PATH the children get, with mise on it: their commands run through `mise exec`, and without
// it process-compose exits at once. Where mise is, the way ./saytw finds it: on the PATH; else the
// SAYT_MISE_BIN saytw exported; else the newest (by version, numerically) mise-v* sayt cached, in
// the cache dir of the OS (~/Library/Caches/sayt on a Mac, $XDG_CACHE_HOME or ~/.cache/sayt on Linux),
// whichever of the two the machine has. A process whose PATH is bare, as a game's launch inside Studio
// can be, still finds it; with none of them it says so, naming what it looked in.
export function miseDirIn(env: Record<string, string | undefined>, isMise: (dir: string) => boolean, list: (dir: string) => string[]): { dir: string | null; looked: string[] } {
  const path = env.PATH ?? "";
  if (path.split(":").some((d) => d && isMise(d))) return { dir: null, looked: [] };
  const looked: string[] = [];
  const bin = env.SAYT_MISE_BIN;
  if (bin && bin.includes("/")) {
    const dir = bin.slice(0, bin.lastIndexOf("/"));
    looked.push(bin);
    if (isMise(dir)) return { dir, looked };
  }
  const home = env.HOME ?? "";
  const caches = [...new Set([env.XDG_CACHE_HOME ? `${env.XDG_CACHE_HOME}/sayt` : "", home ? `${home}/Library/Caches/sayt` : "", home ? `${home}/.cache/sayt` : ""].filter(Boolean))];
  const version = (name: string) => name.slice(6).split(".").map(Number);
  const newest = (a: string, b: string) => {
    const [x, y] = [version(a), version(b)];
    for (let i = 0; i < Math.max(x.length, y.length); i++) if ((x[i] ?? 0) !== (y[i] ?? 0)) return (y[i] ?? 0) - (x[i] ?? 0);
    return 0;
  };
  for (const cache of caches) {
    looked.push(cache);
    let names: string[] = [];
    try { names = list(cache).filter((n) => /^mise-v[0-9]/.test(n) && isMise(`${cache}/${n}`)); } catch { /* none cached */ }
    if (names.length) return { dir: `${cache}/${names.sort(newest)[0]}`, looked };
  }
  return { dir: null, looked };
}
const misePath = (): string => {
  const env = Deno.env.toObject();
  const isMise = (dir: string) => { try { return ((Deno.statSync(`${dir}/mise`).mode ?? 0) & 0o111) !== 0; } catch { return false; } };
  const { dir, looked } = miseDirIn(env, isMise, (d) => [...Deno.readDirSync(d)].map((e) => e.name));
  const path = env.PATH ?? "";
  if (dir) return `${dir}:${path}`;
  if (looked.length) { console.error(`mise not found: run ./saytw once, or add mise to PATH (looked in ${looked.join(", ")})`); Deno.exit(1); }
  return path;
};

// kill(pid, 0) answers "no such process" only for a pid that is gone. A holder another account
// started is alive too, though kill(pid, 0) on it fails (EPERM). Asked of libc in this process, not by spawning `kill -0`
// (one process a pid: 4 to 5 ms of CPU each, and a poll asks it of every ticket and holder), and not through ps, which a
// sandbox cannot spawn (setuid). Where the library cannot be opened (a run without --allow-ffi, Windows) the pid is asked
// the old way, through the `kill` program, the reason read in the C locale.
let killProbe: ((pid: number) => boolean) | null | undefined;
const probeKill = (): ((pid: number) => boolean) | null => {
  if (killProbe !== undefined) return killProbe;
  try {
    if (Deno.build.os !== "darwin" && Deno.build.os !== "linux") return killProbe = null;
    // Without --allow-ffi a terminal run would prompt: the spawn answers instead.
    if (Deno.permissions.querySync({ name: "ffi" }).state !== "granted") return killProbe = null;
    const lib = Deno.dlopen(Deno.build.os === "darwin" ? "libSystem.B.dylib" : "libc.so.6", {
      kill: { parameters: ["i32", "i32"], result: "i32" },
      errnoloc: { name: Deno.build.os === "darwin" ? "__error" : "__errno_location", parameters: [], result: "pointer" },
    } as const).symbols;
    // Dead only on ESRCH (3): any other answer, EPERM included, or an errno changed between the two calls, keeps the pid alive (a
    // wrong "alive" costs one more poll, a wrong "dead" would free a live holder's slot).
    killProbe = (pid) => lib.kill(pid, 0) === 0 || new Deno.UnsafePointerView(lib.errnoloc()!).getInt32() !== 3;
  } catch { killProbe = null; }
  return killProbe;
};
const alive = async (pid: number) => {
  // What `kill -0` called illegal (NaN, 0.5, a pid past 2^31 a ticket's name can carry) is no process: dead, never a throw.
  if (!Number.isInteger(pid) || pid < 1 || pid > 0x7fffffff) return false;
  const probe = probeKill();
  if (probe) return probe(pid);
  const { code, stderr } = await new Deno.Command("kill", { args: ["-0", String(pid)], env: { LC_ALL: "C" }, stderr: "piped" }).output();
  return code === 0 || /not permitted/i.test(new TextDecoder().decode(stderr));
};
// Where a stack's and a gate's run folders live: not $TMPDIR, whose files older than 3 days macOS's
// dirhelper deletes at 03:35, and a running stack's served tree (copied keeping old mtimes) lost its
// static files that way (PRONTO-851). The names stay short: a unix-socket path has a length limit.
// A slot's copy of the app: a link to each of the checkout's entries, but .bayt, whose process-compose.yaml the slot
// writes, and the folders pronto's gate (deno-gate.ts) writes its reports into, .pronto/development/batteries: it
// refuses a link on that way, so each is a folder of links here (made when the checkout has none).
export async function stageApp(app: string, copy: string): Promise<void> {
  const folders = [".bayt", ".pronto", ".pronto/development", ".pronto/development/batteries"];
  for (const rel of folders) {
    await Deno.mkdir(`${copy}/${rel}`, { recursive: true });
    let entries: Deno.DirEntry[] = [];
    try { entries = await Array.fromAsync(Deno.readDir(`${app}/${rel}`)); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
    for (const e of entries) {
      const path = `${rel}/${e.name}`;
      if (folders.includes(path) || path === ".bayt/process-compose.yaml") continue;
      await Deno.symlink(`${app}/${path}`, `${copy}/${path}`);
    }
  }
  for await (const e of Deno.readDir(app)) if (!folders.includes(e.name)) await Deno.symlink(`${app}/${e.name}`, `${copy}/${e.name}`);
}

export async function runDir(prefix: string): Promise<string> {
  const base = runsBase();
  await Deno.mkdir(base, { recursive: true });
  return Deno.makeTempDir({ dir: base, prefix: `${prefix}${Deno.pid}.` });
}
const runsBase = () => {
  const home = Deno.env.get("HOME");
  if (!Deno.env.get("STACK_RUNS") && !home) throw new Error("slot: neither STACK_RUNS nor HOME is set, so a run folder has nowhere to live");
  return Deno.env.get("STACK_RUNS") ?? `${home}/.cache/pronto/stacks`;
};
// The pid a run folder's name carries, or undefined where the name is not one runDir makes: <slot|gate|rehearse>.<pid>.<suffix>, the whole
// name, the pid read from its one designated component, the suffix runDir's (letters and digits). `gate.backup.123`, `slot.123.x.y` and
// `slot.123` are not run folders, and nothing here ever reads a pid from anywhere else in a name.
export const runPid = (name: string): number | undefined => {
  const m = /^(?:slot|gate|rehearse)\.([0-9]+)\.[0-9a-z]{6,32}$/.exec(name);
  return m ? Number(m[1]) : undefined;
};
// The run folders whose pid is dead and whose mtime (ms, in `mtimes`) is older than keepMs: a failed launch's log is kept a day.
// Only folders runDir made (runPid) are ever reaped, wherever STACK_RUNS points.
export function staleRuns(names: string[], isDead: (pid: number) => boolean, mtimes: Record<string, number>, now: number, keepMs: number): string[] {
  return names.filter((name) => {
    const pid = runPid(name);
    return pid !== undefined && isDead(pid) && (mtimes[name] ?? now) < now - keepMs;
  });
}
// The folders to remove, oldest first, to bring the run folders' total size (bytes, in `sizes`) under capBytes: only dead ones (a live
// pid's folder is never removed), by mtime, and never the newest `keep` of them. A failed gate keeps its logs (keepFailed), so a run of failures must not fill the disk.
export function overCap(names: string[], isDead: (pid: number) => boolean, sizes: Record<string, number>, mtimes: Record<string, number>, capBytes: number, keep = 0): string[] {
  let total = names.reduce((n, name) => n + (sizes[name] ?? 0), 0);
  const out: string[] = [];
  const dead = names.filter((n) => { const pid = runPid(n); return pid !== undefined && isDead(pid); }).sort((x, y) => (mtimes[x] ?? 0) - (mtimes[y] ?? 0));
  for (const name of dead.slice(0, Math.max(0, dead.length - keep))) {
    if (total <= capBytes) break;
    out.push(name);
    total -= sizes[name] ?? 0;
  }
  return out;
}
// What a failed gate keeps of its run folder: its logs, trimmed. Every `served` folder (the launch's work/served, the gate's bayt-host-*/served), postgres data folder (pg-<pid>-<n>) and initdb.d goes, the bulky parts, and no file stays
// over maxBytes: its last maxBytes do. Nothing is copied in (the folder is 0700 and may hold what the stack read), so no .env file appears.
// The bulky folders go first, before any trimming, so a full disk gets its space back at once; a file that cannot be trimmed leaves no
// temporary file and does not stop the rest, and the failures are reported at the end.
export async function keepFailed(dir: string, maxBytes = 2 * 1024 * 1024): Promise<void> {
  const big: { path: string; st: Deno.FileInfo }[] = [];
  const walk = async (d: string): Promise<void> => {
    const entries: Deno.DirEntry[] = [];
    try { for await (const e of Deno.readDir(d)) entries.push(e); } catch { return; }
    for (const e of entries) {
      const path = `${d}/${e.name}`;
      const st = await Deno.lstat(path).catch(() => null);
      if (!st || st.isSymlink) { if (st) await Deno.remove(path).catch(() => {}); continue; }
      if (st.isDirectory && (e.name === "served" || e.name === "initdb.d" || /^pg-[0-9]/.test(e.name))) await Deno.remove(path, { recursive: true }).catch(() => {});
      else if (st.isDirectory) await walk(path);
      else if (st.isFile && st.size > maxBytes) big.push({ path, st });
    }
  };
  await walk(dir);
  const failed: string[] = [];
  for (const { path, st } of big) {
    // A short name of its own, never the original's: a long name would fail with ENAMETOOLONG.
    const fresh = `${path.slice(0, path.lastIndexOf("/"))}/.keep-${crypto.randomUUID()}`;
    try {
      const f = await Deno.open(path, { read: true });
      try {
        // The file opened is the one measured: a swap between the lstat and the open is skipped.
        const now = await f.stat();
        if (now.dev !== st.dev || now.ino !== st.ino) continue;
        await f.seek(st.size - maxBytes, Deno.SeekMode.Start);
        const tail = new Uint8Array(maxBytes);
        let n = 0;
        while (n < maxBytes) { const r = await f.read(tail.subarray(n)); if (!r) break; n += r; }
        // A fresh private file renamed over the entry, never a write through it: the entry may be a hard link to a file outside the run folder.
        await Deno.writeFile(fresh, tail.subarray(0, n), { createNew: true, mode: 0o600 });
        await Deno.rename(fresh, path);
      } finally { f.close(); }
    } catch (e) {
      await Deno.remove(fresh).catch(() => {});
      failed.push(`${path}: ${(e as Error).message}`);
    }
  }
  if (failed.length) throw new Error(`${failed.length} file(s) not trimmed: ${failed.join("; ")}`);
}
// A folder's size in bytes, summed in-process (a spawned `du` is a binary the studio image would have to hold): links are not followed.
const sizeOf = async (path: string, failed?: { read: boolean }): Promise<number> => {
  let total = 0;
  try {
    for await (const e of Deno.readDir(path)) {
      const st = await Deno.lstat(`${path}/${e.name}`).catch(() => null);
      if (!st) { if (failed) failed.read = true; continue; }
      total += st.isDirectory ? await sizeOf(`${path}/${e.name}`, failed) : st.size;
    }
  } catch { if (failed) failed.read = true; /* gone or unreadable: counted as what was read */ }
  return total;
};
// Removes them; cheap, and never throws.
async function reapRuns(): Promise<void> {
  // A dead run's folder no longer grows, and walking one (thousands of files) cost a claim over a second: its size is kept in
  // <base>/.sizes-<uid>.json, by name and the folder's mtime, so a folder is walked once, not at every claim. A name that
  // is not a run folder's (runPid) is never read from it, so the file is no run folder's.
  const base0 = (() => { try { return runsBase(); } catch { return ""; } })(), sizesFile = `${base0}/.sizes-${Deno.build.os === "windows" ? 0 : Deno.uid()}.json`;
  // Read only a regular file of this account (lstat first: a FIFO or a link planted at the path must not block or steer a claim), and
  // each entry only when its size is finite and not negative.
  const kept: Record<string, { m: number; size: number }> = {};
  if (base0) {
    try {
      const st = await Deno.lstat(sizesFile);
      if (st.isFile && (Deno.build.os === "windows" || st.uid === Deno.uid())) {
        const parsed = JSON.parse(await Deno.readTextFile(sizesFile));
        if (parsed && typeof parsed === "object") for (const [n, v] of Object.entries(parsed as Record<string, { m?: unknown; size?: unknown }>)) {
          if (v && Number.isFinite(v.m) && Number.isFinite(v.size) && (v.size as number) >= 0) kept[n] = { m: v.m as number, size: v.size as number };
        }
      }
    } catch { /* none, or not ours: every folder is walked */ }
  }
  const measured: Record<string, { m: number; size: number }> = {};
  const folderSize = async (path: string, name: string, mtimes: Record<string, number>): Promise<number> => {
    const hit = kept[name];
    if (hit && mtimes[name] !== undefined && hit.m === mtimes[name]) { measured[name] = hit; return hit.size; }
    const failed = { read: false }, size = await sizeOf(path, failed);
    // A walk that hit a read error is a partial size: used this claim, never kept.
    if (mtimes[name] !== undefined && !failed.read) measured[name] = { m: mtimes[name], size };
    return size;
  };
  try {
    const base = runsBase(), names: string[] = [], mtimes: Record<string, number> = {};
    for await (const e of Deno.readDir(base)) {
      // Folders only, of this account, never through a link: a file or a link named like a run folder is not one, and a shared STACK_RUNS holds
      // other accounts' folders that are theirs to reap.
      if (runPid(e.name) === undefined) continue;
      const st = await Deno.lstat(`${base}/${e.name}`).catch(() => null);
      if (!st || !st.isDirectory || st.isSymlink || (Deno.build.os !== "windows" && st.uid !== Deno.uid())) continue;
      names.push(e.name);
      if (st.mtime) mtimes[e.name] = st.mtime.getTime();
    }
    // Only a folder a day old is asked whether its pid lives (a `kill -0` each): fresh ones are kept anyway.
    const now = Date.now(), keep = 24 * 3600_000, old = names.filter((n) => (mtimes[n] ?? now) < now - keep);
    const dead = new Set<number>();
    for (const pid of new Set(old.map((n) => runPid(n)))) {
      if (pid && !await alive(pid)) dead.add(pid);
    }
    // Gone only when the folder is not found: any other answer (a failed removal, an unreadable folder) leaves it stuck.
    const gone = new Set<string>(), stuck = new Set<string>();
    for (const name of staleRuns(old, (pid) => dead.has(pid), mtimes, now, keep)) {
      await Deno.remove(`${base}/${name}`, { recursive: true }).catch(() => {});
      if (await Deno.lstat(`${base}/${name}`).then(() => false, (e) => e instanceof Deno.errors.NotFound)) gone.add(name); else stuck.add(name);
    }
    // Past STACK_RUNS_CAP_GB (2) in all, the oldest dead runs go too, whatever their age, but never the newest 3. A stale folder whose removal
    // failed is no candidate (it would be credited as freed): its bytes are fixed, and the others must fit under what is left of the cap.
    const capGb = Number(Deno.env.get("STACK_RUNS_CAP_GB") || ""), capBytes = (capGb > 0 ? capGb : 2) * 1024 ** 3, left = names.filter((n) => !gone.has(n) && !stuck.has(n));
    let stuckBytes = 0;
    // A folder whose removal failed partway may have lost nested files with its own mtime unchanged: measured, never read from the cache.
    for (const n of stuck) stuckBytes += await sizeOf(`${base}/${n}`);
    const deadNow = new Set<number>(dead);
    for (const pid of new Set(left.filter((n) => !old.includes(n)).map((n) => runPid(n)))) if (pid && !await alive(pid)) deadNow.add(pid);
    // Only dead runs are measured (a `sizeOf` each) and counted: a live run's folder is neither removable nor read.
    const sizes: Record<string, number> = {};
    for (const n of left) { const pid = runPid(n); if (pid !== undefined && deadNow.has(pid)) sizes[n] = await folderSize(`${base}/${n}`, n, mtimes); }
    for (const name of overCap(left, (pid) => deadNow.has(pid), sizes, mtimes, capBytes - stuckBytes, 3)) await Deno.remove(`${base}/${name}`, { recursive: true }).catch(() => {});
  } catch { /* no runs folder, or unreadable: nothing to reap */ }
  // What was measured or kept this claim; a folder overCap just removed leaves it at the next claim. A failed write costs the next claim a walk, nothing else.
  if (base0 && JSON.stringify(measured) !== JSON.stringify(kept)) {
    // An unpredictable name made new (createNew does not follow a link), 0600, then renamed over the path (which replaces a link or a FIFO there).
    const tmp = `${sizesFile}.${crypto.randomUUID()}.tmp`;
    try { await Deno.writeTextFile(tmp, JSON.stringify(measured), { createNew: true, mode: 0o600 }); await Deno.rename(tmp, sizesFile); } catch { await Deno.remove(tmp).catch(() => {}); }
  }
}
// The System V shared memory segments a dead postgres left. Every postgres cluster takes one (its
// interlock), and macOS allows 32 on the whole machine (kern.sysv.shmmni): one killed without its
// cleanup keeps its segment, attached to nothing, until it is removed, and a full machine's next
// postgres then fails at start (a published game's database in Studio's gate, 2026-11-08 15:56 BRT,
// PRONTO-40). From `ipcs -m -o -p` (columns T ID KEY MODE OWNER GROUP NATTCH CPID LPID): the ids of
// `user`'s segments attached to nothing whose creator and last user are both among the `dead` pids.
export function leakedSegments(ipcs: string, user: string, dead: readonly number[]): string[] {
  const gone = (pid: number) => dead.includes(pid);
  const ids: string[] = [];
  for (const line of ipcs.split("\n")) {
    const f = line.trim().split(/\s+/);
    if (f[0] !== "m" || f.length < 9) continue;
    const [, id, , , owner, , nattch, cpid, lpid] = f;
    if (owner === user && nattch === "0" && gone(Number(cpid)) && gone(Number(lpid))) ids.push(id);
  }
  return ids;
}
// Removes them, on a Mac (Linux allows thousands); a failure leaves them for the next claim.
async function reclaimSegments(): Promise<void> {
  if (Deno.build.os !== "darwin") return;
  const user = Deno.env.get("USER") ?? "";
  const out = await new Deno.Command("ipcs", { args: ["-m", "-o", "-p"], stdout: "piped", stderr: "null" }).output().catch(() => null);
  if (!user || !out?.success) return;
  const text = new TextDecoder().decode(out.stdout);
  const dead = new Set<number>();
  for (const line of text.split("\n")) {
    const f = line.trim().split(/\s+/);
    if (f[0] === "m" && f[6] === "0") for (const pid of [Number(f[7]), Number(f[8])]) if (!await alive(pid)) dead.add(pid);
  }
  for (const id of leakedSegments(text, user, [...dead])) {
    await new Deno.Command("ipcrm", { args: ["-m", id], stdout: "null", stderr: "null" }).output().catch(() => {});
  }
}
// The System V segments free on the machine: the limit (kern.sysv.shmmni) less those in use, from
// `ipcs -m` (live and leaked alike). A stack's postgres needs one to start, so a stack waits in line
// while none is free, rather than start a database that exits at once (PRONTO-39: 21 of 32 in use on
// 2026-11-08, 9 held by orphaned stacks; tools/sysv-shm/install.sh raises the limit, once, as root).
export function segmentsFree(ipcs: string, limit: number): number {
  const used = ipcs.split("\n").filter((l) => l.trim().split(/\s+/)[0] === "m").length;
  return limit - used;
}
// A system tool's output, or null when it fails (`sysctl`, `ipcs`: what the image needs is held by its own check).
// sysctl is /usr/sbin/sysctl on a Mac, which a PATH without /usr/sbin (cron's) does not reach. A tool that cannot be started
// is null too: Deno throws from output() itself, before it has a promise to catch.
const run = async (cmd: string, args: string[]) => {
  try {
    const bin = cmd === "sysctl" && Deno.build.os === "darwin" ? "/usr/sbin/sysctl" : cmd;
    const out = await new Deno.Command(bin, { args, stdout: "piped", stderr: "null" }).output();
    return out.success ? new TextDecoder().decode(out.stdout) : null;
  } catch { return null; }
};
async function freeSegments(): Promise<{ free: number; limit: number } | null> {
  if (Deno.build.os !== "darwin") return null;
  const limit = Number((await run("sysctl", ["-n", "kern.sysv.shmmni"]))?.trim());
  const ipcs = await run("ipcs", ["-m"]);
  return limit > 0 && ipcs !== null ? { free: segmentsFree(ipcs, limit), limit } : null;
}
// The share of the machine's memory still available (kern.memorystatus_level, %), on a Mac; null elsewhere or when unreadable.
export const freeMemoryPct = async (): Promise<number | null> => {
  if (Deno.build.os !== "darwin") return null;
  const out = await run("sysctl", ["-n", "kern.memorystatus_level"]);
  const n = out === null ? NaN : Number(out.trim());
  return Number.isFinite(n) ? n : null;
};
// The memory available now (GB: free, inactive and speculative pages of vm_stat) on a Mac; null elsewhere or when unreadable.
const availableMemoryGB = async (): Promise<number | null> => {
  if (Deno.build.os !== "darwin") return null;
  const out = await run("vm_stat", []);
  const size = Number(out?.match(/page size of (\d+) bytes/)?.[1]);
  return out !== null && size > 0 ? availableFrom(out, size) : null;
};
// The weight from which a claim is heavy and its start waits for the machine's memory (STACK_MEM_MIN_WEIGHT, else 4:
// a rehearsal 10, integrate@k8s 8; a gate 3 is not).
const memMinWeight = () => Number(Deno.env.get("STACK_MEM_MIN_WEIGHT") ?? 4);
// What a heavy run of `what` held at its peak last time (GB, the resident size of everything it started), kept per
// label and app in ~/.cache/pronto/slot-mem; 0 when never measured.
const peakFile = async (what: string) => {
  const sha = Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(`${what}\0${Deno.cwd()}`))), (b) => b.toString(16).padStart(2, "0")).join("").slice(0, 24);
  return `${Deno.env.get("HOME")}/.cache/pronto/slot-mem/${sha}`;
};
const learnedPeak = async (what: string) => Number((await Deno.readTextFile(await peakFile(what)).catch(() => "")).split(" ")[0]) || 0;
// Whether the release a record or ticket written at `written` names is real: its process `pid` started before
// the write, and the write is within STACK_RELEASE_HOLD_MAX hours. Asked only of release-marked entries, and read again at
// every poll, never kept: a release that died without cleaning up may have its pid taken by another process, and a verdict
// kept from before would go on holding for it (PRONTO-974).
const warnedPs = new Set<number>();
export const releaseReal = async (pid: number, written: number) => {
  const hours = Number(Deno.env.get("STACK_RELEASE_HOLD_MAX") ?? 12);
  if (!releaseFresh(written, Date.now(), Number.isFinite(hours) ? hours : 12)) return false;
  let ps: { out: string; ok: boolean; error?: string };
  try {
    const r = await new Deno.Command("ps", { args: ["-o", "lstart=", "-p", String(pid)], env: { LC_ALL: "C" }, stdout: "piped", stderr: "piped" }).output();
    ps = { out: new TextDecoder().decode(r.stdout), ok: r.success, error: new TextDecoder().decode(r.stderr).trim() || undefined };
  } catch (e) {
    ps = { out: "", ok: false, error: `ps did not run: ${e instanceof Error ? e.message : e}` };
  }
  const r = psStart(ps, pid, await alive(pid));
  if ("gone" in r) return false;
  if ("unreadable" in r) {
    if (!warnedPs.has(pid)) { warnedPs.add(pid); say(`${r.unreadable}: counted as a release`); }
    return true;
  }
  return startedBefore(r.at, written);
};
// A holder's pid: 0 only when its pid file is not there (nobody holds it, or it is not written yet). A file that is there but cannot
// be read says nothing of whether its holder lives, so it fails loudly, never as a dead holder whose claim is reclaimed.
export const holder = async (name: string) => {
  const file = `${pool}/${name}/pid`;
  let text: string;
  try { text = await Deno.readTextFile(file); } catch (e) {
    if (e instanceof Deno.errors.NotFound) return 0;
    throw new Error(`slot: ${file} cannot be read (${(e as Error).message}): its holder is not known to be gone`);
  }
  const pid = Number(text);
  if (!Number.isInteger(pid) || pid < 0) throw new Error(`slot: ${file} holds ${JSON.stringify(text.slice(0, 40))}, not a pid`);
  return pid;
};
// The weights a holder declares: a launch (idle between the clicks of whoever plays it: 0.32 core on
// average, 0.53 at p90), a stack, a rehearsal, and each lane a rehearsal adds to its own
// (tests/rehearse.ts), a scenarios pass's or Premium's, and a unit suite's run (tests/unit.ts).
export const weights = { launch: 0.5, stack: 1, rehearsal: 6, pass: 6, premium: 2, gate: 3, unit: 1 };
// PRONTO-3245: a job (--weight) holds a weight and runs its command where it is, no stack slot of its own, so a stack verb that starts
// the app's stack on the checkout's own ports (integrate or launch, with no host, @local or @host) started under it would run that stack
// with no slot, beside the claim that was meant to bound it. Refused before the claim, unless the job already runs under a slot
// (STACK_SLOT: a nested claim). Other hosts (@android, @ios, @journeys, @gcp ...) start no such stack and run, verify@local takes its
// own slot and `saytw test` starts no stack: all stay allowed. `timeout ...` and `env ...` before saytw are looked through.
// This is a guard against mistakes, not a boundary. It lets through `env -u NAME`, `saytw --verbose integrate`, `mise exec -- saytw ...`,
// `nice ...`, `sh -c '...'` and any wrapper script.
export const stackVerbRefusal = (cmd: string[], env: Record<string, string | undefined>): string | undefined => {
  let i = 0, slotted = !!env.STACK_SLOT;
  for (;;) {
    const exe = (cmd[i] ?? "").split("/").pop();
    if (exe === "timeout") {
      i++;
      while ((cmd[i] ?? "").startsWith("-")) i += ["-s", "-k", "--signal", "--kill-after"].includes(cmd[i]) ? 2 : 1;
      i++;
    } else if (exe === "env") {
      i++;
      while (cmd[i] !== undefined && (cmd[i].startsWith("-") || /^\w+=/.test(cmd[i]))) { if (/^STACK_SLOT=./.test(cmd[i])) slotted = true; i++; }
    } else break;
  }
  return /(^|\/)saytw$/.test(cmd[i] ?? "") && /^(integrate|launch)(@(local|host))?$/.test(cmd[i + 1] ?? "") && !slotted
    ? `slot: --weight runs ${cmd[i]} ${cmd[i + 1]} with no stack slot: run it under a slot, deno run -A tests/slot.ts ${cmd[i]} ${cmd[i + 1]}`
    : undefined;
};
// What a command run under slot.ts weighs when STACK_WEIGHT names none: a launch, a stack, or, for an
// integrate@local whose pages will run throttled, the stack and those pages (weights.pass). It mirrors
// tests/slow.ts: SLOW named (not 0 or empty) throttles every scenario's pages, weights.pass; SLOW unset
// in the local gate (INTEGRATE_LOCAL_DRIVERS=all, not SCENARIOS_ALL) throttles only the scenarios
// marked `slow`, weights.gate.
export const commandWeight = (args: string[], env: Record<string, string | undefined>) => {
  if (args[0] === "launch") return weights.launch;
  if (!(/(^|\/)saytw$/.test(args[0] ?? "") && args[1] === "integrate@local")) return weights.stack;
  const asked = env.SLOW;
  if (asked === undefined) return env.INTEGRATE_LOCAL_DRIVERS === "all" && !env.SCENARIOS_ALL ? weights.gate : weights.stack;
  return asked !== "" && asked !== "0" ? weights.pass : weights.stack;
};
// What becomes of a passing local gate's tree: stamped as passed, or not, and what is said (PRONTO-1092). The stamp lets a release skip its own slowed gate for that tree, so it must mean that the scenarios the
// release slows were slowed, as hard, and that every one ran: not with SLOW off (`0`, empty) or below the release's own (4,300: `1,0`), not with SCENARIOS_ALL and SLOW unset (every scenario unslowed, by design), not
// with ONLY set, even empty (one scenario is not a full pass), not with ONLY_ABSENT, SCENARIOS_QUEUE, SCENARIO_BLOBS or any FLAG* (FLAGS_TESTER and the rest) set (the run was narrowed, shared, read-only or a flag's), not for a tree that moved during the run or has no key.
// Only the environment this process holds is seen: a SLOW (or any of these) that the app's mise config sets for the command is not. `before` and `after` are the tree's key before and after the run ("" when it has none).
export const gateStamp = (env: Record<string, string | undefined>, before: string, after: string): { stamp: boolean; say: string } => {
  const pair = (env.SLOW ?? "").split(",").map(Number);
  const slowed = env.SLOW === undefined ? !env.SCENARIOS_ALL
    : env.SLOW === "1" || (pair.length === 2 && pair.every(Number.isFinite) && pair[0] >= 4 && pair[1] >= 300);
  if (env.ONLY !== undefined) return { stamp: false, say: `ONLY is set (${env.ONLY}): one scenario is not a full pass, so the pass is not recorded` };
  const narrowed = ["ONLY_ABSENT", "SCENARIOS_QUEUE", "SCENARIO_BLOBS", ...Object.keys(env).filter((k) => k.startsWith("FLAG") && env[k] !== undefined)].find((k) => env[k] !== undefined);
  if (narrowed) return { stamp: false, say: `${narrowed} is set: this run is not the whole gate as a release runs it, so the pass is not recorded` };
  if (!slowed) return { stamp: false, say: `${env.SLOW === undefined ? "SCENARIOS_ALL runs every scenario unslowed" : `SLOW is ${env.SLOW === "" ? "empty" : env.SLOW}, below the release's 4,300`}, so the slowed scenarios were not slowed as a release slows them: the pass is not recorded; unset SLOW (and SCENARIOS_ALL) to record it` };
  if (!before) return { stamp: false, say: "the tree has no key (the runtime keeps no ledger, or it cannot be read): the pass is not recorded" };
  if (before !== after) return { stamp: false, say: "the tree changed during the run: the pass is not recorded" };
  return { stamp: true, say: "" };
};
// A holder's record, "<pid> <weight>[ cue mem=<GB> cores=<n>][ in=<holder>]", its holder's only while the
// pid is the holder's: a holder that wrote none weighs a stack. A cue holder's mem is what it claims (and,
// as it runs, what it holds when that is more). A record "<pid> <weight> mem=<GB>" (no `cue`) is a cue
// holder too, and its number is read; one with no readable mem= (a copy of this file from before the
// budget wrote `cue` alone) claims the whole of `budget`, which is what the lock was, and no cores.
export const weightOf = (text: string, pid: number, budget = cueMem) => {
  const [p, w, ...rest] = text.trim().split(" ");
  if (!(p === String(pid) && w !== undefined && w !== "" && Number(w) >= 0)) return { weight: weights.stack, cue: false, mem: 0, cores: 0 };
  const cue = rest.some((x) => x === "cue" || x.startsWith("mem="));
  const num = (key: string) => { const v = rest.find((x) => x.startsWith(`${key}=`))?.slice(key.length + 1); return v !== undefined && v !== "" && Number(v) >= 0 ? Number(v) : undefined; };
  return { weight: Number(w), cue, mem: cue ? num("mem") ?? budget : 0, cores: cue ? num("cores") ?? 0 : 0 };
};
// A launch's TTL in seconds (STACK_LAUNCH_TTL, else an hour; 0 or less = none), and the deadline it
// gives a claim made or renewed at `now` (ms since the epoch; 0 = none). Only a launch has one.
export const launchTtl = (env: string | undefined = Deno.env.get("STACK_LAUNCH_TTL")) => {
  const t = env === undefined || env.trim() === "" ? 3600 : Number(env);
  return Number.isFinite(t) && t > 0 ? t : 0;
};
export const deadlineOf = (kind: "launch" | "gate" | "job" | "cue", now: number, ttl: number) => kind === "launch" && ttl > 0 ? now + ttl * 1000 : 0;
// A claim is expired when it is a launch with a deadline and the deadline has come.
export const expired = (claim: { kind: "launch" | "gate" | "job" | "cue"; deadline: number }, now: number) =>
  claim.kind === "launch" && claim.deadline > 0 && now >= claim.deadline;
// BRT, as the user reads times.
const brt = (ms: number) => new Date(ms - 3 * 3600_000).toISOString().replace("T", " ").slice(0, 19) + " BRT";
const weighs = async (name: string, pid: number) => weightOf(await Deno.readTextFile(`${pool}/${name}/weight`).catch(() => ""), pid);
const round = (gb: number) => Math.round(gb * 10) / 10;
// The weight the live holders hold, and how many are stacks (a job is no stack).
export const held = (holders: { weight: number; job?: boolean }[]) => ({ live: holders.filter((h) => !h.job).length, used: holders.reduce((n, h) => n + h.weight, 0) });
// The admission rule: a claim of `weight` is admitted when the weight held (`used`) and the weight
// reserved by the tickets older than its own (`ahead`) leave room for it within the `budget`; the
// oldest ticket (`ahead` 0) is admitted on an empty pool whatever its weight.
export const admits = (used: number, weight: number, ahead: number, budget: number) =>
  used + ahead === 0 || used + ahead + weight <= budget;
// The cue memory budget's rule, for memory (GB) and, the same way, for cores: a claim of `mem` is admitted
// when what the live holders hold (`held`) and what the tickets older than its own reserve (`ahead`) leave
// room for it within the `budget`; the oldest ticket (`ahead` 0) is admitted on an empty pool whatever it
// claims. Strictly first come first served: a small claim never passes a large one that waits.
export const memAdmits = (held: number, ahead: number, mem: number, budget: number) =>
  held + ahead === 0 || held + ahead + mem <= budget;
// The live veto: with the machine's free memory (kern.memorystatus_level, in %; null when unknown) under
// `min`, a claim is refused unless it is the head of the line on a pool holding no cue memory.
export const vetoed = (freePct: number | null, min: number, headOfEmptyPool: boolean) =>
  freePct !== null && freePct < min && !headOfEmptyPool;
// The same veto for a heavy claim of cores (weight at least STACK_MEM_MIN_WEIGHT; PRONTO-1752): refused unless it is the head of
// the line on a pool holding no other heavy claim, when the machine's free memory (%) is under `min`, or when the memory
// available (GB; null when unknown) is under what the claim needed the last time it ran (`needGB`, 0 when never measured).
// An unreadable figure vetoes nothing (a Linux runner).
export const memVetoed = (freePct: number | null, min: number, availGB: number | null, needGB: number, headOfEmptyPool: boolean) =>
  !headOfEmptyPool && ((freePct !== null && freePct < min) || (availGB !== null && needGB > 0 && availGB < needGB));
// Whether a heavy claim is the head of the line on a pool holding no other heavy claim, as memVetoed reads it: no holder is heavy, and no
// ticket is ahead of it in the cores' line (a release claim: no older release ticket).
export const memHeadOf = (release: boolean, coresOlder: { release: boolean }[], holders: { weight: number }[]) =>
  !holders.some((h) => h.weight >= memMinWeight()) && (release ? !coresOlder.some((o) => o.release) : coresOlder.length === 0);
// The memory available (GB) in `vm_stat`'s text: free, inactive and speculative pages, each `pageSize` bytes.
export const availableFrom = (text: string, pageSize: number) => {
  let pages = 0;
  for (const m of text.matchAll(/^Pages (?:free|inactive|speculative):\s+(\d+)\./gm)) pages += Number(m[1]);
  return Math.round(pages * pageSize / 2 ** 30 * 100) / 100;
};
// Whether a run that failed died of the machine's memory: the machine's free memory (%, the lowest seen while it ran;
// null when unread) fell under `floor` AND something was killed: the run's root by SIGKILL, or its exit is 137 (128+9, what a
// shell reports for a child the kernel killed). A plain failure under low memory stays a failure, so a real bug is never
// rerun as "no verdict". Not our own stop (124, 129, 130: a signal to this process or a timeout).
export const starvedRun = (minPct: number | null, code: number, signal: string | null, floor: number) =>
  minPct !== null && minPct < floor && (signal === "SIGKILL" || code === 137) && ![124, 129, 130].includes(code);
// A holder whose child has been dead for 60 s or more (`deadSince`, ms since the epoch; 0 = not seen dead)
// is stuck: it holds no memory.
export const stuck = (deadSince: number, now: number) => deadSince > 0 && now - deadSince > 60_000;
// Which line a claim waits in: "none" inside a live holder (`parent`) with no memory, or inside one
// that holds cue memory (`insideCue`: the same evaluation's memory, a `cue` its own job runs; waiting
// for the memory its ancestor holds would wait for ever, as two aprende generates did for 70 min on
// 2026-11-07); "cue" for any other memory claim, nested or not; "cores" otherwise.
export const lineOf = (parent: number, mem: number, insideCue = false) =>
  mem > 0 && !(insideCue && parent > 0) ? "cue" : parent > 0 ? "none" : "cores";
// Whether a claim comes from a GitHub Actions job (GITHUB_ACTIONS): admitted at once on cores, unless a release holds.
export const runnerJob = (env: string | undefined) => env === "true";
// The cores rule: a nested claim is admitted whatever the room, any other by `admits`, a runner job at once.
// A release claim waits only for room (`admits`); while a release holds or waits (`hold`), any other
// claim with a weight waits, a runner job too (PRONTO-894), unless it runs `beside` a rehearsal (besideRelease):
// then it is admitted by `admits` alone, a runner job too, never at once.
export const admitsCores = (nested: boolean, used: number, weight: number, ahead: number, budget: number,
  runner = false, release = false, hold = false, beside = false) =>
  nested || (release ? admits(used, weight, ahead, budget)
                     : beside ? admits(used, weight, ahead, budget)
                     : !(hold && weight > 0) && (runner || admits(used, weight, ahead, budget)));
// Whether a held claim runs beside a rehearsal (the owner, 2026-11-20: "Admit while there's room"): a release
// holds a slot, none waits for one (a waiting release keeps its room), and the machine's load1 (`load`, null when
// unknown) is under `max` (STACK_HOLD_LOAD, else one per core). Its weight must still fit (admitsCores). Never
// beside another account's release (`foreign`, STACK_HOLD_POOL): its weight is not in this pool's, and whether it
// holds or waits is not told apart.
export const besideRelease = (holding: number, waiting: number, load: number | null, max: number, foreign = false) =>
  !foreign && holding > 0 && waiting === 0 && load !== null && load < max;
// Whether a waiting release claim of `weight` could be admitted beside the releases that hold `releaseHeld` (`admits`: a claim
// that may run alone, on nothing held, keeps its priority whatever it weighs): only such a
// claim holds the machine (PRONTO-1898: one that can never fit held every other claim, and so itself, for ever).
export const releaseCanFit = (releaseHeld: number, weight: number, budget: number) => admits(releaseHeld, weight, 0, budget);
// Whether a claim that is not admitted waits for a release (its STACK_WAIT_MINUTES deadline reset): any weighted
// claim but a release's while a release holds or waits, beside a rehearsal or not.
export const heldByRelease = (hold: boolean, weight: number, release: boolean) => hold && weight > 0 && !release;
// Whether the arriving claim is a nested claim of a running release: nested, with a release holder among the live holders above it.
export const nestedOfReleaseOf = (nested: boolean, holders: { release: boolean; pid: number }[], live: number[]) =>
  nested && holders.some((h) => h.release && live.includes(h.pid));
// Whether an older ticket keeps its place ahead of this claim: a weighted one only while its cores would be admitted.
// Judged by the pool's room beside a release (`poolBeside`), never the arriving claim's: a weight-0 claim is never
// beside, and judging an older weighted ordinary ticket by it would skip that ticket and take the memory it reserved.
// `nestedOfRelease`: the arriving claim is a nested claim of a running release. An ordinary weighted ticket without the
// marker (`beside`, ticketText) was written by a copy without it, which this file assumes always waits for the release to
// end. Counting its reserved memory ahead of the release's nested claim would deadlock (the claim waits for it, it waits
// for the release, the release for the claim), so it is skipped. A marked ticket may be admitted beside the release, so its
// memory still counts. Caveat: copies from pronto-plugins#373 up to the marker's commit could already run beside a release
// and write no marker. pronto main never pinned one (its pin predates beside), so the skip is safe only while no pronto pin
// ships a copy between #373 and this commit: every pin moves straight to this commit or later.
export const olderKeeps = (o: { weighted: boolean; weight: number; release: boolean; marked?: boolean }, used: number, reserved: number,
  budget: number, hold: boolean, poolBeside: boolean, nestedOfRelease = false) =>
  !(nestedOfRelease && o.weighted && !o.release && !o.marked) &&
  !(o.weighted && !admitsCores(false, used, o.weight, reserved, budget, false, o.release, hold, poolBeside && !o.release && o.weight > 0));
// The pool's room beside a release for judging older tickets (olderKeeps): the arriving claim's own `beside` when it is
// weighted; false for a release claim, which reads nothing; for a weight-0 one, read only while an older weighted
// ordinary ticket waits (`olderOrdinary`), by the same rule (besideRelease), its load (`load`, called only then) and
// another account's release (`foreign`) included. A read that fails throws, with its cause, and fails the claim through
// the ticket cleanup, as the weighted claim's own read does (load1, pronto-plugins#377): never a silent wait.
export const poolBesideOf = (weight: number, release: boolean, hold: boolean, olderOrdinary: boolean, beside: boolean,
  holding: number, waiting: number, foreign: boolean, load: () => number, max: number): boolean => {
  if (weight > 0) return beside;
  if (release || !hold || !olderOrdinary) return false;
  if (foreign || !holding || waiting) return false;
  return besideRelease(holding, waiting, load(), max, false);
};
// Whether a claim's STACK_PRIORITY makes it a release's.
export const releaseClaim = (priority: string | undefined) => priority === "release";
// Whether a holder's record is a release's: its weight above 0 and `prio=release` (a bare `release` word is not the mark).
export const weightedOf = (text: string, pid: number) => {
  const [p, w] = text.trim().split(" ");
  return p === String(pid) && Number(w) > 0;
};
export const releaseOf = (text: string, pid: number) => {
  const [p, w, ...rest] = text.trim().split(" ");
  return p === String(pid) && Number(w) > 0 && rest.includes("prio=release");
};
// A release record or ticket is real only if its process started no later than the write (`started`, `written`:
// ms since the epoch; a little slack for ps's whole seconds): a pid reused by another process started after it.
export const startedBefore = (started: number, written: number) => started > 0 && started <= written + 2000;
// `ps -o lstart=` in the C locale: "Thu Nov 19 10:00:00 2026" (the day padded with a space under 10), local
// time, in ms since the epoch; NaN for anything else. Parsed here, not by Date.parse, which reads no other locale's.
export const parseLstart = (text: string) => {
  const m = /^[A-Za-z]{3}\s+([A-Za-z]{3})\s+(\d{1,2})\s+(\d{2}):(\d{2}):(\d{2})\s+(\d{4})$/.exec(text.trim());
  const month = m ? ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"].indexOf(m[1]) : -1;
  return m && month >= 0 ? new Date(Number(m[6]), month, Number(m[2]), Number(m[3]), Number(m[4]), Number(m[5])).getTime() : NaN;
};
// When pid `pid` started, from what `ps -o lstart=` gave: { at } in ms; { gone } when the process has exited
// (`alive` false: its record is stale, not a release); { unreadable } with the cause when it is alive and ps did
// not run, failed or printed no C-format date. The caller then counts it a real release (a live release's hold is
// not dropped, nor is every claim on the machine failed for a ps that cannot run), bounded by releaseFresh.
export const psStart = (ps: { out: string; ok: boolean; error?: string }, pid: number, alive: boolean):
  { at: number } | { gone: true } | { unreadable: string } => {
  const at = ps.ok ? parseLstart(ps.out) : NaN;
  if (at > 0) return { at };
  if (!alive) return { gone: true };
  return { unreadable: `release pid ${pid} is alive but its start time cannot be read: ${ps.error ?? (ps.ok ? `ps printed ${JSON.stringify(ps.out.trim())}` : "ps failed")}` };
};
// A ticket's text: "<weight>[ nested=1][ mem=<GB> cores=<n>] prio=<release|normal>[ beside=1] <label>". The priority is a
// fixed field of its own, written after the numbers and before the free-form label, and always written, so
// no label can stand where it is read (a label "release ..." or "prio=release ..." follows `prio=normal`).
// A ticket without it (a copy of this file from before) is ordinary, whatever its label says, but for one whose
// label itself starts with `prio=release`: that copy wrote the label where the field is read, so it reads as a
// release (releaseReal still asks for a live process that started before the write, within the hold's hours).
// `marked` (beside=1, after the priority, where a copy from before reads it as part of the label) says the writer admits
// ordinary claims beside a release (olderKeeps); a ticket without it is from a copy that never does.
export const ticketText = (t: { weight: number; nested: boolean; mem?: number; cores?: number; release: boolean; marked?: boolean; what: string }) =>
  `${t.weight} ${t.nested ? "nested=1 " : ""}${t.mem !== undefined ? `mem=${t.mem} cores=${t.cores ?? 0} ` : ""}prio=${t.release ? "release" : "normal"} ${t.marked ? "beside=1 " : ""}${t.what}`;
// What ticketText wrote. `release` is the marked priority alone: a release is real only with a weight above 0
// (checked here) and a live process that started before the write (releaseReal).
export const parseTicket = (text: string) => {
  const [w, ...rest] = text.split(" ");
  const nested = rest[0] === "nested=1";
  const words = nested ? rest.slice(1) : rest;
  const field = (key: string) => { const v = words[0]?.startsWith(`${key}=`) ? words[0].slice(key.length + 1) : undefined; if (v !== undefined && v !== "" && Number(v) >= 0) { words.shift(); return Number(v); } return undefined; };
  const mem = field("mem"), cores = field("cores");
  const prio = words[0] === "prio=release" || words[0] === "prio=normal" ? words.shift() : undefined;
  const marked = prio !== undefined && words[0] === "beside=1" && (words.shift(), true);
  const weight = w !== "" && Number(w) >= 0 ? Number(w) : weights.stack;
  return { weight, nested, mem, cores, release: prio === "prio=release" && weight > 0, marked, what: words.join(" ") };
};
// The cue tickets a cue claim reserves its memory and cores behind: every older one, but, for a release claim,
// the older ordinary weighted ones: those wait for the release (it holds the machine), and it must not wait for
// them (memory they reserve while waiting for it was a deadlock). Eligible release and nested tickets stay.
export const cueAhead = <T extends { weighted: boolean; release: boolean }>(older: T[], release: boolean) =>
  release ? older.filter((o) => !(o.weighted && !o.release)) : older;
// The older tickets a cue claim reserves behind. `older` is the line without the weighted tickets whose cores would not be admitted now
// (olderKeeps): the bypass that lets a nested claim, the work a holder above it needs to finish before that holder frees the cores
// the ticket waits for, pass such a ticket (PRONTO-761, PRONTO-837). That is an exception for NESTED claims alone. A top-level claim
// reserves behind every older ticket (`inLine`), the ones blocked on stack weight included: their memory is reserved for them, and an
// unrelated job passing them would take it (PRONTO-892).
export const cueReserves = <T extends { name: string; weighted: boolean; release: boolean }>(inLine: T[], older: T[], nested: boolean, release: boolean, blocked: Set<string> = new Set()) =>
  cueAhead(nested ? older.filter((o) => !blocked.has(o.name)) : inLine, release);
// The tickets a NESTED claim must not reserve behind: those blocked on the stack weight its holder owns, directly (the weighted ones olderKeeps
// left out of `kept`) or through another such ticket. A top-level ticket queued after one of them waits behind its reservation (the line is first
// come first served), so keeping it would make the nested work wait for a ticket that waits for the holder that waits for the nested work: a gate
// that holds every stack weight, a weighted cue ticket asking the whole memory budget for it, a zero-weight one asking the whole budget behind it,
// and the gate's own nested evaluation, wait for each other until a timeout (PRONTO-892). A ticket is added when it does not fit beside the
// reservations ahead of it but would without the excluded ones; nested tickets (the holder's own work) are never excluded.
export const blockedOnHolder = <T extends { name: string; nested?: boolean; mem: number; cores: number }>(inLine: T[], kept: T[], memHeld: number, coresHeld: number, memBudget: number, coresBudget: number): Set<string> => {
  const out = new Set(inLine.filter((t) => !kept.includes(t)).map((t) => t.name));
  const fits = (t: T, ahead: T[]) => memAdmits(memHeld, ahead.reduce((n, o) => n + o.mem, 0), t.mem, memBudget) && memAdmits(coresHeld, ahead.reduce((n, o) => n + o.cores, 0), t.cores, coresBudget);
  for (let i = 0; i < inLine.length; i++) {
    const t = inLine[i];
    if (out.has(t.name) || t.nested) continue;
    const before = inLine.slice(0, i);
    if (!fits(t, before) && fits(t, before.filter((b) => !out.has(b.name)))) out.add(t.name);
  }
  return out;
};
// A top-level ticket that has waited too long at the head of the cue line (PRONTO-775): the head of the line, not nested, that fits the cue
// budget by itself (the memory and cores it claims beside what is held, nothing ahead of it) and was queued more than `waitMs` ago. A nested
// claim newer than it may not pass it (nestedBarrier), so a steady stream of nested claims cannot keep a `generate` waiting for ever.
export const agedHead = <T extends { name: string; nested?: boolean; mem: number; cores: number }>(inLine: T[], now: number, waitMs: number,
  memHeld: number, coresHeld: number, memBudget: number, coresBudget: number): T | undefined => {
  const head = inLine[0];
  if (!head || head.nested || !(now - Number(head.name.split("-")[0]) > waitMs)) return undefined;
  return memAdmits(memHeld, 0, head.mem, memBudget) && memAdmits(coresHeld, 0, head.cores, coresBudget) ? head : undefined;
};
// Whether the machine's memory may keep the aged head out (PRONTO-1861). Its own claim makes two checks. The cue line's: the machine's free
// memory under CUE_MIN_FREE_PCT (`cueMin`), the head of the line let through while no cue memory is held (`memHeld`), read as the claim reads it.
// A heavy claim's (weight at least memMinWeight): STACK_MIN_FREE_PCT, and the memory its label used last time, which the ticket does not
// carry and which is kept per checkout, so another claim cannot read it. A heavy head that is not the first of its line (`heavyBehind`: a
// heavy holder beside it, or tickets ahead) is therefore taken as kept, whatever the free memory: the nested claim passes it, as before.
export const headMemoryKept = (free: number | null, cueMin: number, memHeld: number, heavyBehind: boolean) =>
  vetoed(free, cueMin, memHeld === 0) || heavyBehind;
// Whether the aged weighted head is kept out by anything a holder above a nested claim could own, or by anything else that does not end
// by itself (PRONTO-1861). It is not blocked only when it would be admitted now, beside every holder as they are: its weight fits the
// weight held and the weight of the tickets ahead of it on the cores' line (`admits`), and `kept` is false: no release holds the machine
// and the machine's memory does not keep it out (headMemoryKept). A head blocked by the weight of one holder, or by two gates'
// together, must not be waited for: each gate waits for its own nested claim, which would wait for the head, which waits for the gates.
// Holding a nested claim back is safe only when the head goes at once.
export const headBlocked = (head: { weighted: boolean; weight: number }, used: number, aheadOnCores: number, budget: number, kept: boolean) =>
  head.weighted && (kept || !admits(used, head.weight, aheadOnCores, budget));
// The ticket a NESTED claim waits for instead of passing it: the aged head, except when that head is a weighted ticket that is blocked by what
// a holder above the claim keeps (`blocked`, headBlocked; `weightAbove`, the largest weight among the live holders above it): the head then
// waits for weight that holder owns, and the holder waits for this claim, so waiting for the head would wait for ever (the deadlock
// blockedOnHolder keeps out, PRONTO-892). A weighted head that fits beside the holder is waited for as an unweighted one is: a gate's nested
// cues, which always run under weight, would otherwise pass it for ever (PRONTO-1861).
export const nestedBarrier = <T extends { weighted: boolean }>(head: T | undefined, nested: boolean, weightAbove: number, blocked: boolean): T | undefined =>
  nested && head && !(head.weighted && weightAbove > 0 && blocked) ? head : undefined;
// The cores a run kept busy at its busiest (PRONTO-775): the peak of its CPU use averaged over `windowS` seconds, from samples of
// (seconds since the run started, CPU seconds used so far). A window shorter than 5 s measures the start, not the run, so a run shorter
// than that has no peak (0). A run shorter than the window is averaged over its whole length. Samples are in time order: the start of each
// window only moves forward, so a run is one sweep (PRONTO-1861).
export const peakCores = (samples: { t: number; cpu: number }[], windowS = 10): number => {
  let peak = 0, j = 0;
  for (let i = 0; i < samples.length; i++) {
    while (j < i && samples[i].t - samples[j + 1].t >= windowS) j++;
    const span = samples[i].t - samples[j].t;
    if (span >= 5) peak = Math.max(peak, (samples[i].cpu - samples[j].cpu) / span);
  }
  return peak;
};
// What a run teaches the next one (--cores-learn): its peak (peakCores, else its average over the run), at least what an earlier run taught
// when it failed, at most the cap (GOMAXPROCS of a cue the wrapper claims for).
export const coresLearned = (peak: number, average: number, before: number, cap: number) =>
  Math.round(Math.min(Math.max(peak > 0 ? peak : average, before), cap) * 100) / 100;
// A queue directory's entries; a directory not made yet (nobody has queued in the line) is empty, every other
// failure to read it propagates: an unreadable queue is not an empty one, and work must not be admitted on it.
export const readQueue = async (dir: string) => {
  try { return await Array.fromAsync(Deno.readDir(dir)); }
  catch (e) { if (e instanceof Deno.errors.NotFound) return [] as Deno.DirEntry[]; throw e; }
};
// A release holds for `hours` (STACK_RELEASE_HOLD_MAX) from its record's or ticket's write, then no longer.
export const releaseFresh = (written: number, now: number, hours: number) => now - written <= hours * 3600_000;
// The weight a claim waits behind: every older ticket's, but a release claim's, and any claim while a release
// holds, count only the older releases' (the others do not move while it holds).
export const aheadOf = (older: { weight: number; release: boolean }[], release: boolean, hold: boolean) =>
  older.filter((o) => (release || hold ? o.release : true)).reduce((n, o) => n + o.weight, 0);
// The weight a weighted claim waits behind, with backfill (PRONTO-1900): `older` are the tickets ahead of it in order (`queued`: when
// each asked, ms), `used` the weight held, `releaseHeld` the part of it that releases hold. The tickets that fit go first come first
// served; the first that does not is the head, and a ticket after it passes (adds to `passed`) when it fits now and either the head is
// young (under `headWaitMs`, and no release) or it also fits beside the head once the releases are gone. The claim then waits behind
// what fits now and, once the head is aged, the head's room beside what remains after the releases.
export const backfillOf = <T extends { weight: number; release: boolean; queued: number }>(older: T[], used: number, releaseHeld: number,
  budget: number, now: number, headWaitMs: number) => {
  let reserved = 0, passed = 0, before = 0, head: T | undefined;
  for (const o of older) {
    if (!head) {
      if (admits(used, o.weight, reserved, budget)) reserved += o.weight; else { head = o; before = reserved; }
    } else if (used + reserved + o.weight <= budget && (young(head, now, headWaitMs) || used - releaseHeld + before + passed + o.weight + head.weight <= budget)) {
      reserved += o.weight; passed += o.weight;
    }
  }
  // Aged: the head really waited `headWaitMs` since it asked, a release's too (the loop's `young` is false for any release, to decide who passes).
  const aged = head !== undefined && !(now - head.queued < headWaitMs);
  // A release ticket ahead keeps the line first come first served: nothing passes it, so the claim waits behind every older weight.
  // The head and whether it waited that long are still the loop's, for the note: the first ticket that does not fit, release or not.
  if (older.some((o) => o.release)) return { ahead: older.reduce((n, o) => n + o.weight, 0), aged, head };
  return { ahead: aged ? Math.max(reserved, before + passed + head!.weight - releaseHeld) : reserved, aged, head };
};
export const backfillAhead = (...a: Parameters<typeof backfillOf<{ weight: number; release: boolean; queued: number }>>) => backfillOf(...a).ahead;
const young = (head: { release: boolean; queued: number }, now: number, headWaitMs: number) => !head.release && now - head.queued < headWaitMs;
// Whether a release holds the machine: one holds a slot, or one waits.
export const releaseHolds = (holding: number, waiting: number) => holding + waiting > 0;
// What was read of one entry of another account's pool (STACK_HOLD_POOL): a slot-<n> or job-<pid> record (its weight
// file) or a ticket in queue/ or cue-queue/. The kind of its dir and of its file as lstat saw them ("dir", "file",
// "symlink", "other"), their uids and modes, the pid, the file's text, when it was written (a record's pid file's mtime, a
// ticket's name's ms), whether the pid is alive, when its process started (ms; 0 unknown), and what it names.
// What another account's release is called in a wait or a status line: never its own label, which is its owner's free text (a claim's --what) and would
// reach this account's logs (PRONTO-974: a PR job's Actions log). Its pid says which.
export const foreignWhat = "another account's release";
export type ForeignRecord = { ticket: boolean; dirKind: string; dirUid: number; dirMode: number; fileKind: string; fileUid: number; fileMode: number; pid: number; text: string; written: number; alive: boolean; started: number; what: string };
// A ticket's text is a release's when its weight is above 0 and its priority field says so, as the claim's own scan
// reads it (parseTicket: "<weight>[ nested=1][ mem=<GB> cores=<n>] prio=release <what>"), or, written by a copy of
// this file from before the field, `release=1` follows the fields before it ("<weight>[ nested=1][ mem= cores=] release=1 <what>").
export const releaseTicketOf = (text: string) => {
  const [w, ...rest] = text.trim().split(" ");
  if (!(Number(w) > 0)) return false;
  if (parseTicket(text.trim()).release) return true;
  let i = 0;
  if (rest[i] === "nested=1") i++;
  if (rest[i]?.startsWith("mem=")) i++;
  if (rest[i]?.startsWith("cores=")) i++;
  return rest[i] === "release=1";
};
// Whether an entry's dir or file may be believed: a real one (no link), of `uid`, that no other account can write.
export const foreignTrusted = (kind: string, want: string, entryUid: number, mode: number, uid: number) =>
  kind === want && entryUid === uid && (mode & 0o022) === 0;
// The first entry that is a live release of `uid`: real dir and file (no link), that uid's and not group- or
// other-writable, a release record (weight above 0, `prio=release`) or ticket (releaseTicketOf), written within `hours`,
// its process alive and started no later than the write. Anything else is no hold.
export const heldByForeign = (records: ForeignRecord[], uid: number, now: number, hours: number, ordinary = false) =>
  records.find((r) => foreignTrusted(r.dirKind, "dir", r.dirUid, r.dirMode, uid) && foreignTrusted(r.fileKind, "file", r.fileUid, r.fileMode, uid)
    && r.alive && Number.isInteger(r.pid) && r.pid > 0 && (r.ticket ? releaseTicketOf(r.text) : ordinary ? weightedOf(r.text, r.pid) : releaseOf(r.text, r.pid))
    && releaseFresh(r.written, now, hours) && startedBefore(r.started, r.written));
// STACK_HOLD_UID: digits only, and not this account's own (a pool of one's own is not another account's).
export const holdUid = (raw: string | undefined, self: number | null) => {
  if (raw === undefined || !/^[0-9]+$/.test(raw)) return undefined;
  const want = Number(raw);
  return Number.isSafeInteger(want) && want !== self ? want : undefined;
};
// STACK_HOLD_POOLS and STACK_RELEASE_HOLD_POOLS (PRONTO-2544): comma-separated `<pool path>:<uid>` entries, each read as a single STACK_HOLD_POOL and
// STACK_HOLD_UID pair is: the path absolute, the uid digits and not this account's. The single pair, where set, is one more entry (a runner
// whose environment predates the lists). An entry that is not one is no entry (it holds nothing, never everything); order is kept, a repeated pool once.
export const holdPools = (list: string | undefined, dir: string | undefined, uid: string | undefined, self: number | null): { dir: string; uid: number }[] => {
  const out: { dir: string; uid: number }[] = [];
  const add = (d: string, u: string) => {
    const want = holdUid(u, self);
    if (want === undefined || !d.startsWith("/") || out.some((e) => e.dir === d && e.uid === want)) return;
    out.push({ dir: d, uid: want });
  };
  for (const item of (list ?? "").split(",")) { const i = item.lastIndexOf(":"); if (i > 0) add(item.slice(0, i).trim(), item.slice(i + 1).trim()); }
  if (dir) add(dir, uid ?? "");
  return out;
};
// Whether a directory is one only this account can write: a real directory, ours, not group- or other-writable.
export const dirTrust = (st: { isDirectory: boolean; isSymlink: boolean; uid: number | null; mode: number | null }, uid: number | null) =>
  st.isDirectory && !st.isSymlink && (uid === null || st.uid === uid) && ((st.mode ?? 0) & 0o022) === 0;
// Refuses (fails closed, writes nothing) a directory that is not ours alone to write: after a reboot another account
// could have made the pool first, or planted links in it, and this account would write its records through them.
export const requireOwnDir = (path: string, uid: number | null = Deno.uid()) => {
  if (Deno.build.os === "windows") return;
  if (!dirTrust(Deno.lstatSync(path), uid)) throw new Error(`slot: ${path} is not a directory that only this account can write (a link, another account's, or writable by others): refusing to use it`);
};
const kindOf = (st: Deno.FileInfo) => st.isSymlink ? "symlink" : st.isDirectory ? "dir" : st.isFile ? "file" : "other";
// A file of the hold pool read without following a link: lstat, open, fstat the handle (dev and ino as lstat's), at most 4 KB.
const readNoFollow = async (path: string, strict = false): Promise<{ kind: string; uid: number; mode: number; text: string; mtime: number } | undefined> => {
  try {
    const l = await Deno.lstat(path);
    const base = { uid: l.uid ?? -1, mode: l.mode ?? 0o777 };
    if (!l.isFile) return { kind: kindOf(l), ...base, text: "", mtime: 0 };
    const f = await Deno.open(path, { read: true });
    try {
      const st = await f.stat();
      if (st.dev !== l.dev || st.ino !== l.ino || !st.isFile) return undefined;
      const buf = new Uint8Array(4096);
      const n = (await f.read(buf)) ?? 0;
      return { kind: "file", ...base, text: new TextDecoder().decode(buf.subarray(0, n)).replace(/[\u0000-\u001f\u007f]/g, " "), mtime: st.mtime?.getTime() ?? 0 };
    } finally { f.close(); }
  } catch (e) { if (strict && !(e instanceof Deno.errors.NotFound)) throw e; return undefined; }
};
// When a process started, in ms since the epoch (0 when it cannot be read). On Linux from /proc (field 22 of /proc/<pid>/stat, in clock ticks
// after the boot time of /proc/stat: no ps needed, and the same value at every read); elsewhere, and where /proc cannot be read, from
// `ps -o lstart=` in the C locale, whole seconds. Callers compare two reads of the same process, never one platform's against the other's.
export const procStart = (stat: string, btime: string, ticks = 100): number => {
  const rest = stat.slice(stat.lastIndexOf(")") + 2).split(" ");
  const start = Number(rest[19]), boot = Number(/^btime (\d+)$/m.exec(btime)?.[1]);
  return Number.isFinite(start) && start > 0 && Number.isFinite(boot) && boot > 0 ? boot * 1000 + Math.round(start * 1000 / ticks) : 0;
};
export const startOf = async (pid: number, live: boolean): Promise<number> => {
  if (!live) return 0;
  if (Deno.build.os === "linux") {
    try { const t = procStart(await Deno.readTextFile(`/proc/${pid}/stat`), await Deno.readTextFile("/proc/stat")); if (t > 0) return t; } catch { /* no /proc: ps */ }
  }
  const r = await new Deno.Command("ps", { args: ["-o", "lstart=", "-p", String(pid)], env: { LC_ALL: "C" }, stdout: "piped", stderr: "null" }).output().catch(() => undefined);
  return Date.parse(new TextDecoder().decode(r?.stdout ?? new Uint8Array()).trim()) || 0;
};
// The live release in the pool `dir` of account `want` (never this account, `self`), read-only: its slot and job records and
// the tickets waiting in its queue/ and cue-queue/ (a release holds while it waits too, PRONTO-894).
// The tickets are read before the holders, in every read (a release's, PRONTO-2693, and a gate's, PRONTO-974), so a release that moves from
// one to the other (its writer publishes the holder, then removes the ticket) is seen as at least one.
// `strict` (a release's read): a pool that exists but cannot be listed throws, never reads as empty. A pool that is absent, or not this uid's,
// still reads as none.
export const readForeignRecords = async (dir: string, want: number, self: number | null, strict = false, ordinary = false): Promise<ForeignRecord[] | undefined> => {
  if (want === self || Deno.build.os === "windows") return undefined;
  try {
    const top = await Deno.lstat(dir);
    if (!top.isDirectory || top.isSymlink || top.uid !== want || ((top.mode ?? 0o777) & 0o022) !== 0) return undefined;
    const records: ForeignRecord[] = [];
    const dirOf = async (path: string) => { const d = await Deno.lstat(path).catch((e) => { if (strict && !(e instanceof Deno.errors.NotFound)) throw e; return undefined; }); return d ? { kind: kindOf(d), uid: d.uid ?? -1, mode: d.mode ?? 0o777 } : undefined; };
    const tickets = async () => {
      for (const q of ["queue", "cue-queue"]) {
        const d = await dirOf(`${dir}/${q}`);
        if (!d || d.kind !== "dir") continue;
        let names: string[];
        try { names = [...Deno.readDirSync(`${dir}/${q}`)].map((e) => e.name); } catch (e) { if (strict && e instanceof Deno.errors.NotFound) continue; if (strict) console.error(`slot: skipping ${dir}/${q}, which cannot be listed: ${e instanceof Error ? e.message : e}`); continue; }
        for (const name of names) {
          const m = name.match(/^([0-9]+)-([0-9]+)(?:-w)?$/);
          if (!m) continue;
          let f;
          try { f = await readNoFollow(`${dir}/${q}/${name}`, strict); } catch (e) { console.error(`slot: skipping ${dir}/${q}/${name}, which cannot be read: ${e instanceof Error ? e.message : e}`); continue; }
          if (!f) continue;
          const pid = Number(m[2]), live = await alive(pid);
          if (!releaseTicketOf(f.text)) continue;
          records.push({ ticket: true, dirKind: d.kind, dirUid: d.uid, dirMode: d.mode, fileKind: f.kind, fileUid: f.uid, fileMode: f.mode, pid, text: f.text, written: Number(m[1]), alive: live,
            started: await startOf(pid, live), what: foreignWhat });
        }
      }
    };
    await tickets();
    let entries: Deno.DirEntry[];
    try { entries = [...Deno.readDirSync(dir)]; } catch (e) { if (strict) throw e; return undefined; }
    for (const e of entries) {
      if (!/^(slot|job)-[0-9]+$/.test(e.name)) continue;
      let d, pidFile, weight, owner;
      try {
        d = await dirOf(`${dir}/${e.name}`);
        if (!d || d.kind !== "dir") continue;
        [pidFile, weight, owner] = await Promise.all(["pid", "weight", "owner"].map((n) => readNoFollow(`${dir}/${e.name}/${n}`, strict)));
      } catch (err) { console.error(`slot: skipping ${dir}/${e.name}, which cannot be read: ${err instanceof Error ? err.message : err}`); continue; }
      if (!pidFile || !weight || !owner || pidFile.kind !== "file" || pidFile.uid !== want || owner.uid !== want || (pidFile.mode & 0o022) !== 0 || (owner.mode & 0o022) !== 0) continue;
      const pid = Number(pidFile.text.trim());
      if (!Number.isInteger(pid) || pid <= 0 || !(ordinary ? weightedOf(weight.text, pid) : releaseOf(weight.text, pid))) continue;
      const live = await alive(pid);
      records.push({ ticket: false, dirKind: d.kind, dirUid: d.uid, dirMode: d.mode, fileKind: weight.kind, fileUid: weight.uid, fileMode: weight.mode, pid, text: weight.text, written: pidFile.mtime, alive: live,
        started: await startOf(pid, live), what: foreignWhat });
    }
    return records;
  } catch (e) {
    if (strict && !(e instanceof Deno.errors.NotFound)) throw new Error(`${dir} could not be read: ${e instanceof Error ? e.message : e}`, { cause: e });
    return undefined;
  }
};
export const readForeign = async (dir: string, want: number, self: number | null, now = Date.now(), hours = 12, poolBudget = budget): Promise<{ what: string; pid: number } | undefined> => {
  const records = await readForeignRecords(dir, want, self);
  if (!records) return undefined;
  try {
    // A waiting release that could not fit beside the releases that hold holds nothing there either (PRONTO-1898): judged against
    // the weight of the foreign pool's trusted live releases, and its budget (`poolBudget`: STACK_HOLD_BUDGET, else this account's:
    // the other pool's is not readable). A live release itself always holds.
    const heldW = records.filter((r) => !r.ticket && heldByForeign([r], want, now, hours)).reduce((n, r) => n + (Number(r.text.trim().split(" ")[1]) || 0), 0);
    const fits = records.filter((r) => !r.ticket || releaseCanFit(heldW, Number(r.text.trim().split(" ")[0]) || 0, poolBudget));
    const found = heldByForeign(fits, want, now, hours);
    return found ? { what: found.what, pid: found.pid } : undefined;
  } catch { return undefined; }
};
// What another account's live releases take of the machine, for a release claim queued at `queued` (ms) (PRONTO-2693): `held`, the
// weight of its trusted live release records; `ahead`, the weight of its trusted live release tickets asked before `queued`, which
// reserve their room as an older ticket does in this pool. One process counts once (a dual ticket sits in both lines).
// A ticket is ahead of ours when it was asked earlier, and, asked in the same millisecond, when its pid is lower (the local line's
// order: its name is the time, a dash and the pid), so of two equal tickets exactly one waits.
export const foreignReleaseParts = (records: ForeignRecord[], uid: number, now: number, hours: number, queued: number, pid = 0) => {
  const weightOf = (r: ForeignRecord) => Number(r.text.trim().split(" ")[r.ticket ? 0 : 1]) || 0;
  // Ordinary claims (gates, ci) of the other pool count as held weight too, as every holder of this pool does for a release here; only release tickets reserve room.
  const live = records.filter((r) => heldByForeign([r], uid, now, hours, true));
  const sum = (rs: ForeignRecord[]) => [...new Map(rs.map((r) => [r.pid, weightOf(r)])).values()].reduce((n, w) => n + w, 0);
  const held = live.filter((r) => !r.ticket);
  const heldPids = new Set(held.map((r) => r.pid));
  const releasing = held.filter((r) => releaseOf(r.text, r.pid));
  return { release: sum(releasing), ordinary: sum(held.filter((r) => !releaseOf(r.text, r.pid))), ahead: sum(live.filter((r) => r.ticket && (r.written < queued || (r.written === queued && r.pid < pid)) && !heldPids.has(r.pid))) };
};
// The other pool's ordinary claims never count for more than `ordinaryCap`: the budget less the larger of the release lane (STACK_RELEASE_LANE, clamped to the budget) and this
// release's own weight, so a release that fits the budget alone fits beside the capped gates and is never held off for good by honest gate load (AGENTS.md). Release records and tickets are not capped.
// (With several pools the cap is applied once, to their ordinary claims together: foreignReleaseRoom.)
export const foreignReleaseLoad = (records: ForeignRecord[], uid: number, now: number, hours: number, queued: number, pid = 0, ordinaryCap = Infinity) => {
  const p = foreignReleaseParts(records, uid, now, hours, queued, pid);
  return { held: p.release + Math.min(p.ordinary, ordinaryCap), ahead: p.ahead };
};
// The same, read from STACK_RELEASE_HOLD_POOLS (and the single pair STACK_RELEASE_HOLD_POOL, STACK_RELEASE_HOLD_UID), read-only; zeros
// without them. A release claim reads only these, never STACK_HOLD_POOLS' (an ordinary claim's). A record proves only which account wrote
// it, so a pool an account that runs pull-request code can write is only as trusted as that account (PRONTO-2573): name a pool release jobs
// alone write where there is one. An entry this account cannot read is skipped and said on stderr, not a reason to wait for ever.
// A pool that exists and cannot be read (listed, searched or opened) throws, and the claim waits with the cause. A release waiting only on
// another pool still counts as a release in its own pool, so that pool's other claims are held as for any waiting release.
const foreignReleaseRoom = async (queued: number, pid: number, weight: number) => {
  const self = Deno.build.os === "windows" ? null : Deno.uid();
  const pools = holdPools(Deno.env.get("STACK_RELEASE_HOLD_POOLS"), Deno.env.get("STACK_RELEASE_HOLD_POOL"), Deno.env.get("STACK_RELEASE_HOLD_UID"), self);
  const hours = Number(Deno.env.get("STACK_RELEASE_HOLD_MAX") ?? 12);
  const lane = Math.min(budget, Math.max(0, Number(Deno.env.get("STACK_RELEASE_LANE") ?? 8)));
  const room = Math.max(0, budget - Math.max(Number.isFinite(lane) ? lane : 8, weight));
  let release = 0, ordinary = 0, ahead = 0;
  // Each pool is read whole (an unreadable one throws: the claim waits with the cause); the pools' loads add up, and the cap on ordinary claims applies once, to all of them.
  for (const { dir, uid } of pools) {
    const records = await readForeignRecords(dir, uid, self, true, true);
    if (!records) continue;
    const p = foreignReleaseParts(records, uid, Date.now(), Number.isFinite(hours) ? hours : 12, queued, pid);
    release += p.release; ordinary += p.ordinary; ahead += p.ahead;
  }
  const held = release + Math.min(ordinary, room);
  return { held, ahead };
};
// The first live release in any pool of STACK_HOLD_POOLS (and the single STACK_HOLD_POOL, STACK_HOLD_UID pair), read-only.
const foreignHold = async (): Promise<{ what: string; pid: number } | undefined> => {
  const self = Deno.build.os === "windows" ? null : Deno.uid();
  const pools = holdPools(Deno.env.get("STACK_HOLD_POOLS"), Deno.env.get("STACK_HOLD_POOL"), Deno.env.get("STACK_HOLD_UID"), self);
  const hours = Number(Deno.env.get("STACK_RELEASE_HOLD_MAX") ?? 12);
  const theirs = Number(Deno.env.get("STACK_HOLD_BUDGET"));
  for (const { dir, uid } of pools) {
    const found = await readForeign(dir, uid, self, Date.now(), Number.isFinite(hours) ? hours : 12, theirs > 0 ? theirs : budget);
    if (found) return found;
  }
  return undefined;
};
// A slot's directory is stale, to be freed at the next claim, when its holder is gone and no port of
// its range answers: not only its door. A database left by a stack whose door was down kept :33005 from
// 2026-11-06 on while slot 1 was freed and handed out again, and every stack given it failed to start
// its database (Studio #913, #914; PRONTO-41).
// The door a slot was claimed with (<slot>/door), else the one STACK_PORT_BASE gives its number.
export const recordedDoor = (text: string, n: number) => /^[0-9]+$/.test(text.trim()) ? Number(text.trim()) : doorOf(n);
export const staleSlot = (holderAlive: boolean, rangeAnswers: boolean) => !holderAlive && !rangeAnswers;
// The processes listening in [from, to], one per port, lowest first, from `lsof -nP -iTCP
// -sTCP:LISTEN -Fpcn` (a `p<pid>` line, its `c<command>`, then an `n<address>:<port>` line per socket).
export function listenersIn(lsof: string, from: number, to: number): { port: number; pid: number; command: string }[] {
  const by = new Map<number, { port: number; pid: number; command: string }>();
  let pid = 0, command = "";
  for (const line of lsof.split("\n")) {
    const v = line.slice(1);
    if (line[0] === "p") { pid = Number(v); command = ""; }
    else if (line[0] === "c") command = v;
    else if (line[0] === "n") {
      const port = Number(v.slice(v.lastIndexOf(":") + 1));
      if (port >= from && port <= to && !by.has(port)) by.set(port, { port, pid, command });
    }
  }
  return [...by.values()].sort((a, b) => a.port - b.port);
}
// Who holds a range: each listener's port, command and pid, and what started it (`under`), so a
// refusal names what to stop.
export const holdersOf = (ls: { port: number; pid: number; command: string; under?: string }[]) =>
  ls.map((l) => `${l.port} ${l.command} (pid ${l.pid}${l.under ? `, under ${l.under}` : ""})`).join(", ");
// A ticket's name: when it was asked for, in ms, and its pid; names sort in the order of the line.
export const ticketOf = (now: number, pid: number) => `${String(now).padStart(15, "0")}-${pid}`;
const ordinal = (n: number) => `${n}${["th", "st", "nd", "rd"][n % 100 >= 11 && n % 100 <= 13 ? 0 : Math.min(n % 10, 4) % 4]}`;
// Held when something answers there, on either loopback.
const answers = (port: number) => Promise.all(["127.0.0.1", "::1"].map((hostname) =>
  Deno.connect({ hostname, port }).then((c) => (c.close(), true), () => false))).then((a) => a.some(Boolean));
// The ports of the range from `door` that answer, every one of its 100.
const answering = async (door: number) => {
  const range = Array.from({ length: 100 }, (_, i) => door + i);
  const a = await Promise.all(range.map(answers));
  return range.filter((_, i) => a[i]);
};
// What listens in the range from `door`, named: its command, pid and parent (`under`). Without lsof or
// ps (a sandbox), the ports alone.
// lsof is /usr/sbin/lsof on a Mac, which a PATH without /usr/sbin (cron's) does not reach. A tool that cannot be started gives "":
// Deno throws from output() itself, before it has a promise to catch.
export const runOut = async (cmd: string, args: string[]) => {
  try {
    const bin = cmd === "lsof" && Deno.build.os === "darwin" ? "/usr/sbin/lsof" : cmd;
    return new TextDecoder().decode((await new Deno.Command(bin, { args, stdout: "piped", stderr: "null" }).output()).stdout);
  } catch { return ""; }
};
const nameListeners = async (ls: ReturnType<typeof listenersIn>) => {
  const named = [];
  for (const l of ls) {
    const [ppid] = (await runOut("ps", ["-o", "ppid=", "-p", String(l.pid)])).trim().split(/\s+/);
    const parent = Number(ppid) > 1 ? exeName(await runOut("ps", ["-o", "comm=", "-p", ppid])) : "";
    named.push({ ...l, under: parent ? `${ppid} ${parent}` : "" });
  }
  return named;
};
const listening = async (door: number, open: number[]) => {
  const named = await nameListeners(listenersIn(await runOut("lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-Fpcn"]), door, door + 99));
  return named.length ? named : open.map((port) => ({ port, pid: 0, command: "?" }));
};
// Who listens on exactly these ports, by port (not by a slot's range): lsof for each, then its command and parent. A port nothing names is shown by its number.
export const listeningOn = async (ports: number[]) => {
  const out = [];
  for (const p of ports) {
    const named = await nameListeners(listenersIn(await runOut("lsof", ["-nP", `-iTCP:${p}`, "-sTCP:LISTEN", "-Fpcn"]), p, p));
    out.push(...(named.length ? named : [{ port: p, pid: 0, command: "?" }]));
  }
  return out;
};

// Which of an app's own fixed ports (layout's `fixed`) answer: another stack of the app is up on them. `answered` is `answers` unless a caller gives its own.
export const fixedHeld = async (fixed: number[], answered: (port: number) => Promise<boolean> = answers): Promise<number[]> => {
  const held: number[] = [];
  for (const p of fixed) if (await answered(p)) held.push(p);
  return held;
};

// The pool's own lock, held only while a slot is chosen; one older than a minute is a crashed
// chooser's.
// Only another chooser holding it is waited for; a lock that cannot be made (a full or read-only disk, a missing pool) fails loudly.
// Whether the chooser a lock's `pid` file names still holds it: its pid lives and the process started when the file says (ps's whole
// seconds, a little slack). An unreadable owner is nobody; a start that cannot be read now, or was not written, is the pid alone (fail closed).
export const chooserOwner = (text: string): { pid: number; start: number } => {
  const [pid, start] = text.trim().split(/\s+/).map(Number);
  return { pid: pid > 0 ? pid : 0, start: start > 0 ? start : 0 };
};
export const sameProcess = (recorded: number, now: number) => recorded <= 0 || now <= 0 || Math.abs(recorded - now) <= 2000;
const chooserLives = async (text: string) => {
  const o = chooserOwner(text);
  if (!(o.pid > 0) || !await alive(o.pid)) return false;
  return sameProcess(o.start, await startOf(o.pid, true));
};
export const choosing = async <T>(f: () => Promise<T>): Promise<T> => {
  const lock = `${pool}/.choosing`;
  for (;;) {
    try { Deno.mkdirSync(lock); Deno.writeTextFileSync(`${lock}/pid`, `${Deno.pid} ${await startOf(Deno.pid, true)}`); break; } catch (e) {
      if (!(e instanceof Deno.errors.AlreadyExists)) throw new Error(`slot: the pool's lock ${lock} cannot be made (${(e as Error).message})`);
    }
    // A lock a minute old is the chooser's no more only once its owner is verified gone: a chooser slow on a long queue still holds it. The
    // owner is a pid and the time that process started (`<pid> <start ms>`), so a pid reused by an unrelated process is not the chooser: the
    // identity is gone, and the lock is reclaimed. One with no readable owner (its maker died between the mkdir and the write, or an older
    // copy made it) is reclaimed by age alone, as it was.
    const age = Date.now() - ((await Deno.stat(lock).catch(() => undefined))?.mtime?.getTime() ?? Date.now());
    if (age > 60_000 && !await chooserLives(await Deno.readTextFile(`${lock}/pid`).catch(() => ""))) await Deno.remove(lock, { recursive: true }).catch(() => {});
    await new Promise((r) => setTimeout(r, 200));
  }
  try { return await f(); } finally { await Deno.remove(lock, { recursive: true }).catch(() => {}); }
};

// The browsers a test run leaves behind (PRONTO-450): playwright's chrome-headless-shell, from its
// ms-playwright cache. A run that threw, was signalled or hung leaves them running, and a Mac under a
// gate's load slows to a crawl (load 155 on 18 cores, 2026-11-12). tests/browser.ts closes a runner's
// own; this is the machine's side: a claim's browsers go with the claim, and the orphans of a run that
// died are swept. Only the cache's browsers, never the user's own Chrome, and only ones whose owner
// is gone (ppid 1) or is the claim being released.
export type Proc = { pid: number; ppid: number; uid: number; age: number; command: string };
// ps's elapsed time, [[dd-]hh:]mm:ss, in ms.
export const etimeMs = (etime: string): number => {
  const m = etime.trim().match(/^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+)$/);
  return m ? (((Number(m[1] ?? 0) * 24 + Number(m[2] ?? 0)) * 60 + Number(m[3])) * 60 + Number(m[4])) * 1000 : 0;
};
// `ps -A -o pid=,ppid=,uid=,etime=,command=`.
export const parseProcs = (out: string): Proc[] => {
  const procs: Proc[] = [];
  for (const line of out.split("\n")) {
    const m = line.trim().match(/^(\d+)\s+(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/);
    if (m) procs.push({ pid: Number(m[1]), ppid: Number(m[2]), uid: Number(m[3]), age: etimeMs(m[4]), command: m[5] });
  }
  return procs;
};
const psArgs = ["-A", "-o", "pid=,ppid=,uid=,etime=,command="];
export const processes = async (): Promise<Proc[]> => {
  try { return parseProcs(new TextDecoder().decode((await new Deno.Command("ps", { args: psArgs, stdout: "piped", stderr: "null" }).output()).stdout)); } catch { return []; }
};
const processesSync = (): Proc[] => {
  try { return parseProcs(new TextDecoder().decode(new Deno.Command("ps", { args: psArgs, stdout: "piped", stderr: "null" }).outputSync().stdout)); } catch { return []; }
};
// A browser from playwright's cache (its chrome-headless-shell, and the helpers it starts from it).
export const playwrightBrowser = (command: string) => /\/ms-playwright\//.test(command) && /chrome-headless-shell/.test(command);
// A process and everything it started, from one ps table.
export const treeOf = (procs: readonly Proc[], root: number): number[] => {
  const out = [root];
  for (let i = 0; i < out.length; i++) for (const p of procs) if (p.ppid === out[i] && !out.includes(p.pid)) out.push(p.pid);
  return out;
};
// The cache's browsers, owned by `uid`, whose ancestry includes `pid`: the roots (their children come with treeOf).
export const browsersUnder = (procs: readonly Proc[], pid: number, uid: number): Proc[] => {
  const under = new Set(treeOf(procs, pid));
  under.delete(pid);
  return procs.filter((p) => under.has(p.pid) && p.uid === uid && playwrightBrowser(p.command));
};
// The cache's browsers nobody owns, owned by `uid`, older than `minAgeMs` and not older than `maxAgeMs`: their parent is init (ppid 1)
// or a live run's owner (`owners`, runOwners): on Linux the owner is a child subreaper, so what its run orphaned is its child, not init's.
export const orphanBrowsers = (procs: readonly Proc[], uid: number, minAgeMs: number, maxAgeMs = Infinity, owners: readonly number[] = []): Proc[] =>
  procs.filter((p) => (p.ppid === 1 || owners.includes(p.ppid)) && p.uid === uid && playwrightBrowser(p.command) && p.age >= minAgeMs && p.age <= maxAgeMs);
// The supervisors of the live runs: a record that says "running" whose supervisor is still the process it named, by pid and start time
// (`startOf`, as the ledger holds it). A stale record, whose pid another process now holds, names no one.
export const runOwners = (records: readonly RunRecord[], startOf: (pid: number) => number | undefined): number[] =>
  records.filter((r) => r.state === "running" && startOf(r.superpid) === r.superstart).map((r) => r.superpid);
// A process's start time in µs since boot as ownSys's rows hold it (Linux; USER_HZ is 100 on every platform that runs this), undefined when it is gone or a zombie.
const startOfLinux = (pid: number): number | undefined => {
  try {
    const text = Deno.readTextFileSync(`/proc/${pid}/stat`);
    const f = text.slice(text.lastIndexOf(")") + 2).split(" ");
    return f[0] === "Z" || f[0] === "X" ? undefined : Number(f[19]) * 1e6 / 100;
  } catch { return undefined; }
};
// The live owners on this machine: none off Linux (launchd takes an orphan there: ppid 1), and none when the ledger cannot be read.
const liveOwners = (): number[] => {
  if (Deno.build.os !== "linux") return [];
  try { return runOwners(readRecords(runsDir(), uidOf()), startOfLinux); } catch { return []; }
};
const killAll = (pids: readonly number[]) => { for (const pid of pids) try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } };
let uid: number | undefined;
// This process's owner, from ps (a program every image holds: not `id`, and a `deno test` has --allow-run but not --allow-sys).
const uidOf = () => uid ??= (() => {
  try { return Number(new TextDecoder().decode(new Deno.Command("ps", { args: ["-o", "uid=", "-p", String(Deno.pid)], stdout: "piped", stderr: "null" }).outputSync().stdout).trim()); } catch { return -1; }
})();
// A claim's browsers killed, at its release (normally, or at its owner's death on the next claim): synchronous, a release is.
export function releaseBrowsers(pid: number, procs: readonly Proc[] = processesSync()): number[] {
  const roots = browsersUnder(procs, pid, uidOf());
  const gone = [...new Set(roots.flatMap((r) => treeOf(procs, r.pid)))];
  killAll(gone);
  if (roots.length) say(`released with ${roots.length} browser(s) of its own still running: killed pid ${roots.map((r) => r.pid).join(", ")}`);
  return gone;
}
const humanAge = (ms: number) => { const m = Math.floor(ms / 60_000); return m >= 60 ? `${Math.floor(m / 60)}h${String(m % 60).padStart(2, "0")}m` : `${m}m`; };
const cwdOf = async (pid: number) => {
  try {
    // Through sh: lsof is a Mac tool the Linux images do not hold (tests/unit/image.cue checks what slot.ts spawns by name), and a cwd is only for the log.
    const out = await new Deno.Command("sh", { args: ["-c", `lsof -a -d cwd -p ${pid} -Fn 2>/dev/null`], stdout: "piped", stderr: "null", signal: AbortSignal.timeout(5000) }).output();
    return new TextDecoder().decode(out.stdout).split("\n").find((l) => l.startsWith("n"))?.slice(1) ?? "?";
  } catch { return "?"; }
};
// The sweep: the cache's browsers whose owner is gone (ppid 1, or a live run's owner, which adopted them) and that are older than `minAgeMs`
// (30 min), killed with what they started, each logged with its pid, age and cwd. Never one with a live
// parent, never Google Chrome. Run at every claim, and alone: `deno run -A tests/slot.ts sweep-browsers`.
// `since`: only browsers started after this time (ms since the epoch), for the orphans of a claim that died.
export async function sweepBrowsers(minAgeMs = 30 * 60_000, since = 0, procs?: readonly Proc[]): Promise<{ pid: number; age: number; cwd: string }[]> {
  const table = procs ?? await processes();
  const now = Date.now();
  const swept: { pid: number; age: number; cwd: string }[] = [];
  for (const p of orphanBrowsers(table, uidOf(), minAgeMs, since ? now - since : Infinity, liveOwners())) {
    const cwd = await cwdOf(p.pid);
    killAll(treeOf(table, p.pid));
    say(`swept an orphaned browser: pid ${p.pid}, age ${humanAge(p.age)}, cwd ${cwd}`);
    swept.push({ pid: p.pid, age: p.age, cwd });
  }
  return swept;
}
// A claim that died holds nothing, and its browsers were left to init: the ones started since it began.
async function reapDeadClaims(): Promise<void> {
  let began = Infinity;
  try {
    for await (const e of Deno.readDir(pool)) {
      const m = e.name.match(/^(slot|job)-([0-9]+)$/);
      if (!m) continue;
      const pid = await holder(e.name).catch(() => 0);
      if (pid > 0 && !await alive(pid)) began = Math.min(began, (await Deno.stat(`${pool}/${e.name}/pid`).catch(() => null))?.mtime?.getTime() ?? Infinity);
    }
  } catch { /* no pool yet */ }
  await sweepBrowsers(30 * 60_000).catch(() => []);
  if (began < Infinity) await sweepBrowsers(0, began - 10_000).catch(() => []);
}

// A slot asked for by number is not waited for when its holder is the asker or above it.
export const heldByAncestor = (holder: number, lineage: number[]) => holder > 0 && lineage.includes(holder);
// A process and its parents, nearest first: one ps of the whole table, not one per level (stops at
// init or a loop). Lenient (the default): without ps (a sandbox) the process alone. Strict: a ps that fails or a table
// that cannot be read throws, for a caller that must know whose process this is (rehearse's release attribution).
export const ancestry = async (pid: number, strict = false) => {
  const out = [pid];
  try {
    const { success, stdout } = await new Deno.Command("ps", { args: ["-A", "-o", "pid=,ppid="], stdout: "piped", stderr: "null" }).output();
    if (!success) throw new Error("ps failed");
    const parent = new Map<number, number>();
    for (const l of new TextDecoder().decode(stdout).split("\n")) {
      const [p, pp] = l.trim().split(/\s+/).map(Number);
      if (p > 0) parent.set(p, pp);
    }
    if (strict && !parent.has(pid)) throw new Error(`process ${pid} is not in the process table`);
    for (let p = pid; out.length < 64;) {
      const up = parent.get(p) ?? 0;
      if (!(up > 1) || out.includes(up)) break;
      out.push(up); p = up;
    }
  } catch (e) { if (strict) throw e; /* alone */ }
  return out;
};
// The live holder among the processes above a claim (0: none): a claim with one is nested, and its cores are not waited for.
// What a claim tells the command it runs (PRONTO-3015): the weight it holds, which the scenarios' runner caps its lanes by. A nested claim
// weighs none (`weight` is 0 by then), so it says nothing and the command keeps the variable its holder's command was given.
export const claimEnv = (weight: number): Record<string, string> => weight > 0 ? { STACK_CLAIM_WEIGHT: String(weight) } : {};
export const nestedUnder = (holders: number[], above: number[]) => holders.find((h) => heldByAncestor(h, above)) ?? 0;

// A claim whose STACK_CANCEL_FILE exists gives up (PRONTO-1076): the run that asked for it was cancelled, and what it would start is not wanted. Checked before the first try and at every poll of the wait
// loop (no timer of its own), and once more when the claim is admitted, whose slot is then given back: a failing rehearsal cancels and frees its slot together, so a claim with room free is the common case.
// Unset (the default): no claim ever gives up for this. The command's exit is 75 (CANCELLED_EXIT), apart from a timeout's 1.
export const CANCELLED_EXIT = 75;
export class ClaimCancelled extends Error {}
// The slot a claim was granted, given back when the cancel came after the grant (`gone`: the message, "" when none came).
export const keptUnlessCancelled = <S extends { release: () => void }>(granted: S, gone: string): S => {
  if (gone) { granted.release(); throw new ClaimCancelled(gone); }
  return granted;
};
// The claim of a command, given up cleanly: the message on stderr and CANCELLED_EXIT, the ticket already gone (claim's own finally).
const orGiveUp = async <T>(f: () => Promise<T>): Promise<T> => {
  try { return await f(); } catch (e) { if (e instanceof ClaimCancelled) { console.error(`slot: ${e.message}`); Deno.exit(CANCELLED_EXIT); } throw e; }
};
export async function claim(pid?: number, what?: string, weight?: number, wait?: true, job?: boolean, mem?: number, cores?: number): Promise<Slot>;
export async function claim(pid: number, what: string, weight: number, wait: false, job?: boolean, mem?: number, cores?: number): Promise<Slot | undefined>;
export async function claim(pid = Deno.pid, what = defaultWhat(Deno.args), weight = Number(Deno.env.get("STACK_WEIGHT") ?? weights.stack), wait = true, job = false, mem = 0, cores = 0): Promise<Slot | undefined> {
  await Deno.mkdir(pool, { recursive: true, mode: 0o755 });
  requireOwnDir(pool);
  // A umask of 077 narrows mkdir's mode, and another account's reader (a release counting this pool) needs to list it: 755, explicitly.
  if (Deno.build.os !== "windows") await Deno.chmod(pool, 0o755);
  const lineage = await ancestry(pid);
  // STACK_SLOT=<n> names the slot of the command this process runs under (tests/slot.ts <command>): a
  // claim for that number from the command itself would wait for ever, its holder above it. Before the
  // ticket, so the head of the line is never a claim that cannot be admitted.
  if (!job && asked) {
    const held = await holder(`slot-${asked}`);
    if (heldByAncestor(held, lineage) && await alive(held)) {
      throw new Error(`slot ${asked} (STACK_SLOT) is held by ${held}, this process or one above it: ${what} runs on the slot it was given and takes none of its own, so it is not run under tests/slot.ts (verify@local takes its own slot: run it directly)`);
    }
  }
  const { parent, live, insideCue } = await enclosingClaim(lineage, job);
  if (parent) weight = 0;
  const release = releaseClaim(Deno.env.get("STACK_PRIORITY")) && weight > 0;
  const line = lineOf(parent, mem, insideCue);
  // A cue claim that weighs cores and is not nested is one ticket in both lines (the cue line's and the
  // cores'), admitted only when both admit; a nested one waits in the cue line behind nested tickets only.
  const dual = line === "cue" && weight > 0;
  const nested = line === "cue" && parent > 0;
  // A job (--weight) brings up no stack: no process-compose, no ports, no slot number.
  const compose = job ? "" : await Deno.readTextFile(`${app}/.bayt/process-compose.yaml`);
  let told = "";
  const queued = Date.now();
  // What it needed last time, read once (a heavy claim only).
  const need = weight >= memMinWeight() ? await learnedPeak(what) : 0;
  const dirOf = line === "cue" ? "cue-queue" : "queue";
  const queue = `${pool}/${dirOf}`;
  const coresQueue = `${pool}/queue`;
  const ticket = ticketOf(queued, pid);
  // A top-level cue's ticket in the cue line is named with a `-w` the copies of this file from before it
  // do not read (their ticket name is digits, a dash and a pid): a nested cue through one of them is
  // not made to wait behind a ticket that waits for its own holder's cores.
  const mine = dual ? `${ticket}-w` : ticket;
  await Deno.mkdir(queue, { recursive: true, mode: 0o755 });
  await Deno.mkdir(coresQueue, { recursive: true, mode: 0o755 });
  requireOwnDir(queue);
  requireOwnDir(coresQueue);
  if (Deno.build.os !== "windows") { await Deno.chmod(queue, 0o755); await Deno.chmod(coresQueue, 0o755); }
  const put = async (file: string, text: string) => { await Deno.writeTextFile(`${file}.${pid}.tmp`, text); await Deno.rename(`${file}.${pid}.tmp`, file); };
  if (line !== "none") await put(`${queue}/${mine}`, ticketText({ weight, nested, mem: line === "cue" ? mem : undefined, cores: line === "cue" ? cores : undefined, release, marked: true, what }));
  const minutes = Number(Deno.env.get("STACK_WAIT_MINUTES") ?? 120);
  const cancelFile = Deno.env.get("STACK_CANCEL_FILE") ?? "";
  const cancelled = async (when: string) => launcherGone?.() ? `gave up ${when}: Sayt exited` : cancelFile ? Deno.stat(cancelFile).then(() => `gave up ${when}: ${cancelFile} (STACK_CANCEL_FILE) exists, so the run that queued this claim was cancelled`, () => "") : "";
  const grant = async (granted: Slot): Promise<Slot> => keptUnlessCancelled(granted, await cancelled("the slot it was granted"));
  let end = Date.now() + minutes * 60_000, fewest = Infinity, fewestCores = Infinity, lightest = Infinity, leanest = Infinity;
  const warned = new Set<string>();
  // What dead postgres left, freed once a claim: the stack this claim starts may need a segment.
  await reclaimSegments();
  await reapRuns();
  await reapDeadClaims();
  let tried = false;
  try {
  for (;;) {
    // Before every try, the first included: a cancelled run's claim is not even tried (a try with room free would be granted).
    const early = await cancelled(tried ? "waiting for a slot" : "before its first try");
    if (early) throw new ClaimCancelled(early);
    tried = true;
    // A poll that admits nothing for a reason that moves no progress counter (all at Infinity: nothing "dropped").
    const waiting = (why: string): { why: string; ahead: number; coresAhead: number; used: number; memHeld: number; held: boolean } =>
      ({ why, ahead: Infinity, coresAhead: Infinity, used: Infinity, memHeld: Infinity, held: false });
    const got = await choosing(async () => {
      // Reclaim, at every claim: the live tickets of this claim's line older than its own (their
      // weights reserved), the dead ones freed; the live holders, the dead jobs and stale slots freed.
      // Each queue directory once per poll: its live tickets, in order (the dead ones freed). A ticket's number is when it
      // was queued; a release ticket whose process started after that, or that is too old, is not a release.
      let unreadable: string | undefined;
      const scan = async (dir: string) => {
        const found: { nested: boolean; name: string; weight: number; mem: number; cores: number; what: string; weighted: boolean; release: boolean; marked: boolean; pid: number }[] = [];
        // A line nobody has queued in has no directory yet (readQueue); a queue that cannot be read admits nothing this poll.
        let entries: Deno.DirEntry[] = [];
        try { entries = await readQueue(dir); } catch (e) { unreadable ??= `${dir}: ${e instanceof Error ? e.message : e}`; }
        for (const e of entries) {
          const m = e.name.match(/^[0-9]+-([0-9]+)(?:-w)?$/);
          if (!m) continue;
          if (!await alive(Number(m[1]))) { await Deno.remove(`${dir}/${e.name}`).catch(() => {}); continue; }
          const t = parseTicket(await Deno.readTextFile(`${dir}/${e.name}`).catch(() => ""));
          // A ticket without mem= (a copy from before the budget) reserves the whole budget; the cores' line's has none.
          const isRelease = t.release && await releaseReal(Number(m[1]), Number(e.name.split("-")[0]));
          found.push({ nested: t.nested, name: e.name, weight: t.weight, mem: t.mem ?? cueMem, cores: t.cores ?? 0, what: t.what, weighted: e.name.endsWith("-w"), release: isRelease, marked: t.marked, pid: Number(m[1]) });
        }
        return found.sort((x, y) => x.name < y.name ? -1 : 1);
      };
      const coresTickets = await scan(`${pool}/queue`), cueTickets = await scan(`${pool}/cue-queue`);
      // An unreadable queue is no empty one: nothing is admitted on it, and the claim fails only if it stays so past its deadline.
      if (unreadable) return waiting(`queue unreadable: ${unreadable}`);
      const before = (all: typeof coresTickets, own: string) => all.filter((t) => t.name < own);
      const inLine = line === "none" ? [] : before(line === "cue" ? cueTickets : coresTickets, mine);
      const holders: { weight: number; cue: boolean; mem: number; cores: number; job: boolean; release: boolean; pid: number }[] = [];
      const releasing: { what: string; pid: number }[] = [];
      for await (const e of Deno.readDir(pool)) {
        const m = e.name.match(/^(slot|job)-([0-9]+)$/);
        if (!m) continue;
        // A pid file that cannot be read says nothing of its holder: nothing is admitted on it, never reclaimed, and the claim fails only past its deadline.
        let pid: number;
        try { pid = await holder(e.name); } catch (err) { return waiting((err as Error).message); }
        if (await alive(pid)) {
          const w = await weighs(e.name, pid);
          // A holder alive whose child has been dead for a minute holds nothing: noted when first seen dead.
          const child = Number(await Deno.readTextFile(`${pool}/${e.name}/child`).catch(() => "0"));
          if (w.mem > 0 && child > 0 && !await alive(child)) {
            const marker = `${pool}/${e.name}/child-dead`;
            let since = Number(await Deno.readTextFile(marker).catch(() => "0"));
            if (!(since > 0)) { since = Date.now(); await Deno.writeTextFile(marker, String(since)).catch(() => {}); }
            if (stuck(since, Date.now())) {
              if (!warned.has(e.name)) { warned.add(e.name); say(`${e.name} (pid ${pid}) is alive but its child ${child} has been dead over 60 s: its ${round(w.mem)} GB counted as free`); }
              w.mem = 0; w.cores = 0;
            }
          }
          const isRelease = releaseOf(await Deno.readTextFile(`${pool}/${e.name}/weight`).catch(() => ""), pid)
            && await releaseReal(pid, (await Deno.stat(`${pool}/${e.name}/pid`).catch(() => undefined))?.mtime?.getTime() ?? 0);
          if (isRelease) releasing.push({ what: (await Deno.readTextFile(`${pool}/${e.name}/owner`).catch(() => "")).trim().split(" ").slice(2).join(" "), pid });
          holders.push({ ...w, job: m[1] === "job", release: isRelease, pid });
        }
        else if (m[1] === "job") await Deno.remove(`${pool}/${e.name}`, { recursive: true }).catch(() => {});
        else if (staleSlot(false, (await answering(recordedDoor(await Deno.readTextFile(`${pool}/${e.name}/door`).catch(() => ""), Number(m[2])))).length > 0)) await Deno.remove(`${pool}/${e.name}`, { recursive: true }).catch(() => {});
      }
      const { used } = held(holders);
      // Another account's live release, read-only (STACK_HOLD_POOL), holds as one of this pool's does.
      const foreign = weight > 0 && !release ? await foreignHold() : undefined;
      if (foreign) releasing.push(foreign);
      // A release holds the machine while one holds a slot or waits, in either line (PRONTO-894). Only a waiting release that
      // could be admitted holds it (PRONTO-1898): one that cannot fit beside the releases that hold (`releaseCanFit`: it may run
      // alone on nothing held, whatever it weighs) is left out, here and, by `readForeign`, in another account's pool; a release
      // that holds a slot always holds.
      const releaseHeld = holders.filter((h) => h.release).reduce((n, h) => n + h.weight, 0);
      const waitingRelease = [...coresTickets, ...cueTickets].filter((t) => t.release && t.name.replace(/-w$/, "") !== ticket && releaseCanFit(releaseHeld, t.weight, budget));
      const hold = releaseHolds(holders.filter((h) => h.release).length + (foreign ? 1 : 0), waitingRelease.length ? 1 : 0);
      const blocker = releasing[0] ?? waitingRelease[0];
      // Room beside a running rehearsal: the machine's one-minute load, as release-cron reads it (Deno.loadavg).
      // Read only when it could admit (a local release holds, none waits). A failed read fails the claim, with its cause,
      // through the ticket cleanup below: a held claim's deadline moves, so a read that kept failing would wait out the release.
      const load = hold && weight > 0 && !release && releasing.length && !waitingRelease.length && !foreign ? load1() : null;
      // Only a weighted ordinary claim runs beside: a weight-0 one (a Studio preview inside its slot's work) is not held at
      // all, and keeps counting only the releases ahead of it.
      const beside = hold && weight > 0 && !release && besideRelease(releasing.length, waitingRelease.length, load, holdLoad, !!foreign);
      // The pool's room beside a release, for judging the older tickets: the arriving claim's own when it is weighted and
      // ordinary; for a weight-0 one, read the same way for its sake whenever an older weighted ordinary ticket waits.
      // A release claim judges none beside, as before.
      const olderOrdinary = !release && hold && inLine.some((o) => o.weighted && !o.release);
      const poolForeign = weight > 0 ? foreign : olderOrdinary ? await foreignHold() : undefined;
      const poolBeside = poolBesideOf(weight, release, hold, olderOrdinary, beside, releasing.length, waitingRelease.length,
        !!poolForeign, () => load1(), holdLoad);
      const taken = heldByRelease(hold, weight, release);
      const memHeld = holders.reduce((n, h) => n + h.mem, 0), coresHeld = holders.reduce((n, h) => n + h.cores, 0);
      // The tickets this claim waits behind, in order, nested or not: all of the older ones but a weighted cue
      // ticket (`-w`) blocked on cores, which waits for cores a holder above a nested claim may keep (PRONTO-761,
      // PRONTO-837: a gate's nested cue behind it, and a zero-weight claim behind that, stalled for ever).
      // A nested claim of a running release (a live holder above it that is a release) skips the unmarked ordinary tickets.
      const nestedOfRelease = nestedOfReleaseOf(nested, holders, live);
      const older: typeof inLine = [];
      for (const o of inLine) {
        const reserved = o.weighted ? before(coresTickets, o.name.replace(/-w$/, "")).reduce((n, c) => n + c.weight, 0) : 0;
        if (olderKeeps(o, used, reserved, budget, hold, poolBeside, nestedOfRelease)) older.push(o);
      }
      const where = `${ordinal(older.length + 1)} in line${older.length ? ` behind ${older.at(-1)!.what} (weight ${older.at(-1)!.weight})` : ""}`;
      // A top-level cue reserves cores only once the cue budget admits it (the memory and cores it claims fit
      // beside the live holders and the tickets ahead): cue holders run side by side, so a claim that waits for
      // the budget reserves none, and one the budget admits holds its place on the cores' line, which is its
      // ticket's name, when it asked.
      const cueOlder = cueReserves(inLine, older, nested, release, nested ? blockedOnHolder(inLine, older, memHeld, coresHeld, cueMem, cueCores) : undefined);
      const cueFits = line === "cue" && memAdmits(memHeld, cueOlder.reduce((n, o) => n + o.mem, 0), mem, cueMem)
        && memAdmits(coresHeld, cueOlder.reduce((n, o) => n + o.cores, 0), cores, cueCores);
      if (dual) {
        if (cueFits) await put(`${coresQueue}/${ticket}`, ticketText({ weight, nested: false, release, marked: true, what }));
        else await Deno.remove(`${coresQueue}/${ticket}`).catch(() => {});
      }
      // The cores a dual ticket waits behind: its older tickets in the cores' line.
      const coresOlder = line === "cue" ? (dual ? before(coresTickets, ticket) : []) : older;
      const backfill = release || (hold && !beside) ? undefined
        : backfillOf(coresOlder.map((t) => ({ weight: t.weight, release: t.release, what: t.what, queued: Number(t.name.split("-")[0]) })),
          used, holders.filter((h) => h.release).reduce((n, h) => n + h.weight, 0), budget, Date.now(), stackHeadWaitMs);
      // A release also counts another account's live releases (PRONTO-2693): their held weight and their older tickets' share
      // this pool's budget, so two releases of different pools queue when together they exceed it, and fit side by side when not.
      let other = { held: 0, ahead: 0 };
      if (release && weight > 0 && !nested) {
        try { other = await foreignReleaseRoom(queued, pid, weight); } catch (e) { return waiting(`another pool's releases cannot be read: ${e instanceof Error ? e.message : e}`); }
      }
      const usedAdm = used + other.held;
      const ahead0 = backfill ? backfill.ahead : aheadOf(coresOlder, release, hold && !beside);
      const ahead = ahead0 + other.ahead;
      // An aged head that is no release, with a release ahead of the claim: the release lets nothing pass, so the line does not drain for the head.
      const agedNote = backfill?.aged
        ? `, behind ${backfill.head!.what}: waited over ${Math.round(stackHeadWaitMs / 1000)} s (STACK_HEAD_WAIT)${coresOlder.some((t) => t.release) && !backfill.head!.release ? ", but a release ahead lets nothing pass" : ", the line drains for it"}`
        : "";
      // `ahead` counts the lock's line, `coresAhead` the cores': a weighted cue ticket at the lock's head still
      // moves while the cores' line drains (PRONTO-837).
      // Not the live load: the line is said again whenever it changes, and the load changes every poll.
      const loadNote = releasing.length && !waitingRelease.length && !foreign ? ` (admitted beside it while load1 < ${holdLoad} and the weight fits: STACK_HOLD_LOAD)` : "";
      // Only a wait the other pool's releases cause resets the deadline: this pool alone would admit, with them it does not.
      const foreignWaits = other.held + other.ahead > 0 && admits(used, weight, ahead0, budget) && !admits(usedAdm, weight, ahead, budget);
      const why = (s: string) => ({ why: taken ? `held: a release (${blocker.what}, pid ${blocker.pid}) ${releasing.length ? "holds the machine" : "waits for it"}${loadNote}: ${where}: ${s}` : `${where}: ${s}`, ahead: older.length, coresAhead: coresOlder.length, used: usedAdm, memHeld, held: taken || foreignWaits });
      // A nested claim does not pass a top-level ticket that has waited over CUE_HEAD_WAIT at the head of the cue line (PRONTO-775).
      const aged = agedHead(inLine, Date.now(), cueHeadWaitMs, memHeld, coresHeld, cueMem, cueCores);
      const weightAbove = Math.max(0, ...holders.filter((h) => live.includes(h.pid)).map((h) => h.weight));
      // Read only when it decides: a nested claim under a holder that keeps weight, behind an aged weighted head. The head is kept out
      // whatever the weight held when a release holds the machine here or in another account's pool, or the machine's memory may veto it
      // (headMemoryKept). A cue-line ticket is always a job's (only --weight/--mem makes one, with job set), so it
      // meets no free-slot, fixed-port or shared-memory refusal. The tickets ahead of it count as its own claim
      // counts them (backfillOf, aheadOf).
      let blocked = false;
      if (nested && aged?.weighted && weightAbove > 0) {
        const headOlder = before(coresTickets, aged.name.replace(/-w$/, ""));
        const headAhead = aged.release ? aheadOf(headOlder, true, false)
          : backfillOf(headOlder.map((t) => ({ weight: t.weight, release: t.release, queued: Number(t.name.split("-")[0]) })),
            used, holders.filter((h) => h.release).reduce((n, h) => n + h.weight, 0), budget, Date.now(), stackHeadWaitMs).ahead;
        const heavyBehind = aged.weight >= memMinWeight() && (headOlder.length > 0 || holders.some((h) => h.weight >= memMinWeight()));
        const kept = hold || nestedOfRelease || (!aged.release && !!await foreignHold())
          || headMemoryKept(await freeMemoryPct(), Number(Deno.env.get("CUE_MIN_FREE_PCT") ?? 20), memHeld, heavyBehind);
        blocked = headBlocked(aged, used, headAhead, budget, kept);
      }
      const barrier = nestedBarrier(aged, nested, weightAbove, blocked);
      if (barrier) return why(`behind ${barrier.what}: a top-level claim that has waited over ${Math.round(cueHeadWaitMs / 1000)} s at the head of the cue line (CUE_HEAD_WAIT)`);
      if (line === "cue") {
        const memAhead = cueOlder.reduce((n, o) => n + o.mem, 0), coresAheadCue = cueOlder.reduce((n, o) => n + o.cores, 0);
        if (!memAdmits(memHeld, memAhead, mem, cueMem)) {
          return why(`cue memory: ${round(memHeld)} of ${cueMem} GB held${memAhead ? `, ${round(memAhead)} reserved by those ahead` : ""}, this needs ${round(mem)} (CUE_MEM_GB)`);
        }
        if (!memAdmits(coresHeld, coresAheadCue, cores, cueCores)) {
          return why(`cue cores: ${round(coresHeld)} of ${cueCores} claimed${coresAheadCue ? `, ${round(coresAheadCue)} reserved by those ahead` : ""}, this needs ${round(cores)} (CUE_CORES)`);
        }
        const min = Number(Deno.env.get("CUE_MIN_FREE_PCT") ?? 20);
        const free = await freeMemoryPct();
        if (vetoed(free, min, cueOlder.length === 0 && memHeld === 0)) return why(`the machine has ${free}% of its memory free, under ${min}% (CUE_MIN_FREE_PCT): waiting for it to recover`);
        // A top-level cue's cores are the machine's, whoever runs it: an Actions job's too, or a runner's evaluation
        // would take cores the budget already gave away. A dual claim is never nested (a nested claim weighs 0).
        if (dual && !admitsCores(false, usedAdm, weight, ahead, budget, false, release, hold, beside)) {
          return why(`weight ${usedAdm} of ${budget} held (STACK_BUDGET)${ahead ? `, ${ahead} reserved by those ahead` : ""}, this needs ${weight}`);
        }
      } else if (!admitsCores(line === "none", usedAdm, weight, ahead, budget, runnerJob(Deno.env.get("GITHUB_ACTIONS")), release, hold, beside)) {
        return why(`weight ${usedAdm} of ${budget} held (STACK_BUDGET)${ahead ? `, ${ahead} reserved by those ahead` : ""}${agedNote}, this needs ${weight}`);
      }
      // A heavy claim of cores waits for the machine's memory too (PRONTO-1752): a rehearsal and an integrate@k8s were admitted by
      // weight alone while other gates held the rest of the memory, and the kernel killed a helm. A release claim obeys it as well.
      if (weight >= memMinWeight() && !nested) {
        const min = Number(Deno.env.get("STACK_MIN_FREE_PCT") ?? Deno.env.get("CUE_MIN_FREE_PCT") ?? 20);
        const free = await freeMemoryPct(), avail = await availableMemoryGB();
        const head = memHeadOf(release, coresOlder, holders) && other.held < memMinWeight();
        if (memVetoed(free, min, avail, need, head)) {
          return why(`the machine has ${free}% of its memory free${avail === null ? "" : ` (${round(avail)} GB available${need > 0 ? `, ${round(need)} GB needed` : ""})`}, under ${min}% (STACK_MIN_FREE_PCT)${need > 0 ? " or what this needed last time" : ""}: waiting for it to recover`);
        }
      }
      if (!job) {
        const shm = await freeSegments();
        if (shm && shm.free < 1) return why(`no shared memory segment free (${shm.limit - shm.free} in use of kern.sysv.shmmni ${shm.limit}): a stack's database needs one; tools/sysv-shm/install.sh raises the limit, once, as root`);
      }
      const tag = `${mem > 0 ? ` cue mem=${mem} cores=${cores}` : ""}${parent ? ` in=${parent}` : ""}${release ? " prio=release" : ""}`;
      if (job) {
        const dir = `${pool}/job-${pid}`;
        await Deno.mkdir(dir, { recursive: true, mode: 0o755 });
        requireOwnDir(dir);
        await Deno.writeTextFile(`${dir}/weight`, `${pid} ${weight}${tag}`);
        await Deno.writeTextFile(`${dir}/pid`, String(pid));
        await Deno.writeTextFile(`${dir}/owner`, `${pid} ${new Date().toISOString()} ${what} (weight ${weight}${mem > 0 ? `, cue memory ${mem} GB` : ""})\n`);
        return { n: 0, dir, door: 0, ports: {}, text: "", free: 0 };
      }
      // The ports the app's own services fix (a probe of its file checks them, no process of it reads them) are the same in every slot, so they are asked once: a stack of the app that
      // answers on one is another's, and this one's probe would pass against it. One refusal, naming what listens on those ports.
      const fixedUp = await fixedHeld(layout(compose, asked || 1).fixed);
      if (fixedUp.length) return why(`the app's own fixed ports answer, another stack of it is up: ${holdersOf(await listeningOn(fixedUp))}`);
      const busy: string[] = [];
      for (const n of asked ? [asked] : Array.from({ length: stackPorts().slots }, (_, i) => i + 1)) {
        if (n > stackPorts().slots) { busy.push(`${n} is beyond STACK_SLOTS (${stackPorts().slots})`); continue; }
        let held: number;
        try { held = await holder(`slot-${n}`); } catch (err) { busy.push(`${n}: ${(err as Error).message}`); continue; }
        if (await alive(held)) { busy.push(`${n} held by ${held}`); continue; }
        const { door, ports, moved, text, fixed } = layout(compose, n);
        // Every port of the slot's range, not only the ones this app's stack derives: a stack another
        // app left behind (a live postgres on its database port, its door long gone) blocks whatever
        // lands on that slot next (slot 1's :33005 from 2026-11-06 on, PRONTO-40, PRONTO-41). The
        // refusal names what listens, so it can be stopped.
        const open = await answering(door);
        for (const p of new Set([...Object.values(ports), ...moved.values()])) if ((p < door || p > door + 99) && await answers(p)) open.push(p);
        if (open.length) { busy.push(`${n}'s ports answer, a stack not down: ${holdersOf(await listening(door, open))}`); continue; }
        // A port the app's own services fix (a probe or a url names it, no process of the file reads it) is not the slot's to move: a stack that answers there is another's, which this one's probe would pass against.
        const dir = `${pool}/slot-${n}`;
        await Deno.mkdir(dir, { recursive: true, mode: 0o755 });
        if (Deno.build.os !== "windows" && !dirTrust(Deno.lstatSync(dir), Deno.uid())) { busy.push(`${n}'s record is not a directory only this account can write: left alone`); continue; }
        await Deno.writeTextFile(`${dir}/weight`, `${pid} ${weight}${tag}`);
        await Deno.writeTextFile(`${dir}/pid`, String(pid));
        await Deno.writeTextFile(`${dir}/door`, String(door));
        await Deno.writeTextFile(`${dir}/owner`, `${pid} ${new Date().toISOString()} ${app} ${what} (weight ${weight})\n`);
        // The first port of the slot's 100 that its process-compose does not use: the door, then each variable, then each moved literal.
        const free = door + 1 + Object.keys(ports).filter((v) => v !== "CADDY_DOOR_PORT" && v !== "CADDY_TLS_HOST_PORT").length + moved.size;
        return { n, dir, door, ports, text, free };
      }
      return why(`slot ${busy.join("; ")}`);
    });
    if (!("why" in got)) {
      const { n, dir, door, ports, text, free } = got;
      const tail = `${parent ? ` (inside ${parent}: admitted at once, within its weight)` : ""}${mem > 0 ? ` (cue memory ${round(mem)} GB, ${round(cores)} cores)` : ""}`;
      if (job) {
        say(`${what}: weight ${weight} of ${budget}${tail}`);
        const release = () => {
          try { Deno.removeSync(dir, { recursive: true }); } catch { /* gone */ }
          releaseBrowsers(pid);
        };
        // What it claimed, for the runner its command starts (PRONTO-3015); a nested claim weighs none and leaves its holder's.
        return await grant({ n, dir, door, env: claimEnv(weight), release, queued, admitted: Date.now(), free: 0 });
      }
      // The slot's copy of the app: links to the checkout, but its process-compose.
      const copy = `${dir}/app`;
      await Deno.remove(copy, { recursive: true }).catch(() => {});
      await stageApp(app, copy);
      await Deno.writeTextFile(`${copy}/.bayt/process-compose.yaml`, text);
      const url = `https://localhost:${door}`;
      say(`slot ${n}: ${url}, ports ${door}-${door + 99}, weight ${weight} of ${budget}${tail}, from ${copy}`);
      // mise reads the copy's .mise.toml, which it trusts as the checkout's.
      const trusted = [Deno.env.get("MISE_TRUSTED_CONFIG_PATHS"), copy].filter(Boolean).join(":");
      // The base the slot's doors came from: the app's own checks read it to tell a stack's door from another's (aprende's tests/scenarios/stack.ts).
      const env = { ...Object.fromEntries(Object.entries(ports).map(([k, v]) => [k, String(v)])), ORIGIN: url, APP_URL: url, STACK_SLOT: String(n), STACK_PORT_BASE: String(stackPorts().base), STACK_SLOTS: String(stackPorts().slots), ...claimEnv(weight), PRONTO_GATE_DIR: app, MISE_TRUSTED_CONFIG_PATHS: trusted };
      const release = () => {
        try { Deno.removeSync(`${dir}/pid`); } catch { /* gone */ }
        releaseBrowsers(pid);
      };
      return await grant({ n, dir: copy, door, env, release, queued, admitted: Date.now(), free });
    }
    if (!wait) { say(`not taken: ${got.why}`); return undefined; }
    // Said again when the reason changes.
    if (got.why !== told) say(`waiting: ${got.why}`);
    told = got.why;
    // Progress: a ticket ahead left (in either line), or the weight or the cue memory held dropped, below the least seen.
    if (got.ahead < fewest || got.coresAhead < fewestCores || got.used < lightest || got.memHeld < leanest) end = Date.now() + minutes * 60_000;
    // A claim a release holds is not stuck: its deadline moves while the release holds it.
    if (got.held) end = Date.now() + minutes * 60_000;
    leanest = Math.min(leanest, got.memHeld);
    fewest = Math.min(fewest, got.ahead);
    fewestCores = Math.min(fewestCores, got.coresAhead);
    lightest = Math.min(lightest, got.used);
    if (Date.now() > end) throw new Error(`no slot, and the line did not move for ${minutes} minutes: ${got.why}`);
    await new Promise((r) => setTimeout(r, 1000));
  }
  } finally {
    if (line !== "none") await Deno.remove(`${queue}/${mine}`).catch(() => {});
    if (dual) await Deno.remove(`${coresQueue}/${ticket}`).catch(() => {});
  }
}


// process-compose with its API on a socket in the run's own folder, and its log there, so the
// stack can be brought down whole: a launch stopped by a signal can leave its postgres behind.
//
// Its own process group (detached), so the stack has one way down: this launch's `down`. A signal to
// the launch's group (Studio stops a preview with SIGTERM to it) reached process-compose too, which
// began its own shutdown while `down` asked for another; it ended mid-way ("failed to stop project:
// EOF") with the database, stopped last, never signalled: host.sh and postgres outlived the slot
// (:33005 from 2026-11-06, seven more by 2026-11-08; PRONTO-41). `down` logs apart from `up`, whose log
// it truncated, and after it whatever still listens in the slot's range is this stack's and is
// stopped by its process group: the claim found the range silent.
//
// What each process says (its stdout and stderr, which process-compose prints as `[name\t] line`) is
// kept beside the log, in processes.log: a database that exits as it starts says why only there
// (PRONTO-39: Studio's published game failed with its database's exit and nothing else to go on).
// What `./saytw launch@local` makes before its stack, made for a slot's launch too: the work folder (a
// no-op `task` on the PATH, the certificates, DENO_CERT's ca.pem) and the served folder, the tree
// .bayt/bayt.served.json lists as the image's served layer holds it. Without them caddy served /srv and
// 404ed every static file, and replay read /docker-entrypoint-initdb.d (PRONTO-199). Not a third copy of
// bayt's logic: the lines are the app's own generated .bayt/Taskfile.launch.yaml's, from its work folder
// to the process-compose log it then writes, run with the work folder at $env.SLOT_WORK, printing as JSON
// the environment launch@local gives its stack (its `pc_env` record: the folders, DENO_CERT, MISE_ENV
// host, whose postgres the database runs) and the `task` folder. A Taskfile whose lines are not found
// fails the launch, naming what is missing: a stack without them only 404s later.
// A generated Taskfile's default command, the `nu -c` script bayt writes, unescaped into its lines.
const taskScript = (taskfile: string, name: string): string[] => {
  const block = /^ {4}- \|-\n((?: {6}.*\n?|\n)*)/m.exec(taskfile);
  const missing = (what: string) => new Error(`.bayt/${name} has no ${what}: regenerate it (./saytw generate)`);
  if (!block) throw missing("default task command");
  const cmd = block[1].split("\n").map((l) => l.slice(6)).join("\n");
  // bayt 0.86 wraps the script in its cache run (`{{.BAYTW}} nu -c "..."`): the slot runs the script itself.
  const nu = /^(?:\{\{\.BAYTW\}\} )?nu -c "([\s\S]*)"\s*$/.exec(cmd);
  if (!nu) throw missing("nu -c command");
  return nu[1].replace(/\\([$`"\\\n])/g, "$1").split("\n");
};
export function preparing(taskfile: string): string {
  const missing = (what: string) => new Error(`.bayt/Taskfile.launch.yaml has no ${what}: regenerate it (./saytw generate)`);
  const lines = taskScript(taskfile, "Taskfile.launch.yaml");
  const os = lines.find((l) => /^let os = /.test(l.trim()));
  const from = lines.findIndex((l) => /^let work = /.test(l.trim()));
  const to = lines.findIndex((l, i) => i > from && /^\$"log_location:/.test(l.trim()));
  const env = lines.findIndex((l) => /^let pc_env = .*merge \{$/.test(l.trim()));
  const end = lines.findIndex((l, i) => i > env && /^\}/.test(l.trim()));
  if (!os) throw missing("`let os`");
  if (from < 0 || to < 0) throw missing("work folder lines (`let work` to its process-compose log)");
  if (env < 0 || end < 0) throw missing("`pc_env` record");
  const trim = (ls: string[]) => ls.map((l) => l.replace(/^ {0,2}/, ""));
  return [os.trim(), "let work = $env.SLOT_WORK", ...trim(lines.slice(from + 1, to)),
    "print ({", ...trim(lines.slice(env + 1, end)), "} | merge { TASK_BIN: $wbin } | to json -r)"].join("\n");
}
// integrate@host on a slot: the suites bayt's host integrate runs (.bayt/Taskfile.integrate.yaml's own
// script: each suite a `process-compose run <suite>` of the stack `launch` waits on, on ports it finds
// free), run whole in the slot's copy, whose literal ports (the identity broker's) the slot moved. Not a
// second copy of bayt's logic: the script is the app's generated one, as `preparing`'s lines are.
export const integrating = (taskfile: string): string => taskScript(taskfile, "Taskfile.integrate.yaml").join("\n");
// integrate@local is integrate@host (PRONTO-470): bayt's host integrate under MISE_ENV=host, the host roster
// and its lock, with what only the gate holds around it. The one place a suite is told apart is the
// visual lint, which is measured slowed (SLOW=1, as integrate-local.ts did) while the scenarios are not:
// the suites share one environment, so the generated loop's `load-env` also carries SLOW for `visual`.
export const slowVisual = (script: string): string => {
  const at = "merge { BAYT_LOCAL_WORK_DIR: $sdir })";
  if (!script.includes(at)) throw new Error(".bayt/Taskfile.integrate.yaml has no `load-env` of BAYT_LOCAL_WORK_DIR: regenerate it (./saytw generate), or slot.ts's gate no longer reads its shape");
  return script.replace(at, "merge { BAYT_LOCAL_WORK_DIR: $sdir } | merge (if $suite == 'visual' and (($env.SLOW? | default '') == '') { { SLOW: '1' } } else { {} }))");
};
// The generated script's `try { rm -rf $work } catch { }` runs on a failure too, before the gate sees the exit: it removes the stack's
// logs (PRONTO-821). Removed altogether: the work folder is under the gate's run folder (RUNNER_TEMP, in the gate's env), which the gate
// deletes itself on a pass and trims (keepFailed) on a failure. A pass that deleted it first took the last suite's pc.log with it, and the
// watch's last read (neededGone) found nothing of a service that died in the suite's final second (PRONTO-1743).
export const keepingWork = (script: string): string => {
  const at = "try { rm -rf $work } catch { }";
  if (!script.includes(at)) throw new Error(".bayt/Taskfile.integrate.yaml has no `rm -rf $work`: regenerate it (./saytw generate), or slot.ts's gate no longer reads its shape");
  return script.replace(at, "");
};
// The ports the host integrate's suites bring their stack up on are the slot's own (PRONTO-697). The generated script picks a start by hash and chance
// (15000 + a random block of 200, from `mut next_p`) and walks up to free ports for every `_PORT` variable of the process-compose, one allocation a suite
// that carries `next_p` on: two gates' blocks overlapped, and caddy's bind failed on a port another run held (:26671, 2026-11-17). Here the start is
// the slot's first unused port (`first`, after the door, the variables and the moved literals), every suite starts from it again (a suite's stack is down
// before the next one's), and an allocation that ends past the slot's range (`last`: its 100 ports) fails the suite, naming the range. Three lines of the script
// are the anchors, each found exactly once: a script that is not that shape fails the gate here, never runs on ports of its own choosing.
export const slotPorts = (script: string, n: number, first: number, last: number): string => {
  const missing = (what: string) => new Error(`.bayt/Taskfile.integrate.yaml has no ${what} (found other than once): regenerate it (./saytw generate), or slot.ts's gate no longer reads its shape`);
  if (!Number.isInteger(first) || !Number.isInteger(last) || first < 1 || first > last) throw new Error(`slot ${n} has no port left for the integrate's stack (first free ${first}, last ${last})`);
  const once = (re: RegExp, what: string) => {
    const found = [...script.matchAll(re)];
    if (found.length !== 1) throw missing(what);
    return found[0];
  };
  const start = once(/^( *)mut next_p = \(15000 \+ .*\)$/gm, "`mut next_p = (15000 + ...)` start");
  const alloc = once(/^( *)let alloc = \(/gm, "`let alloc = (` allocation");
  const carry = once(/^( *)\$next_p = \(\$alloc\._next \| into int\)$/gm, "`$next_p = ($alloc._next | into int)` carry");
  const msg = `the integrate stack needs more ports than slot ${n} has (${first}-${last})`;
  // Back to front, so the offsets of the earlier ones stay as they were found.
  return [
    { at: carry.index!, add: `${carry[1]}if ($alloc._next | into int) > ($last_p + 1) { error make {msg: '${msg}'} }\n` },
    { at: alloc.index!, add: `${alloc[1]}$next_p = $first_p\n` },
  ].reduce((t, e) => t.slice(0, e.at) + e.add + t.slice(e.at), script)
    .replace(start[0], () => `${start[1]}let first_p = ${first}\n${start[1]}let last_p = ${last}\n${start[1]}mut next_p = $first_p`);
};
// The gate's own steps around the host integrate, from pronto's runtime (integrate-local.ts's, which the
// rehearsal still runs): the secrets the release reads, the tree's key before and its stamp after
// (gcp/local-gate-key.nu), and the last release's database (upgrade-from-released.ts).
const gate = (app: string) => {
  const env = { ...Deno.env.toObject(), PATH: misePath() };
  const mode = Deno.env.get("INTEGRATE_LOCAL_DRIVERS") ?? "";
  if (mode !== "" && mode !== "all") { console.error(`integrate@local: INTEGRATE_LOCAL_DRIVERS is "${mode}": it is unset or "all"`); Deno.exit(1); }
  const out = async (cmd: string, args: string[], cwd = app) => {
    // Through sh, as every program here is started: the image's programs are listed by name (spec/toolchain.cue).
    const r = await new Deno.Command("sh", { args: ["-c", 'exec "$@"', "sh", cmd, ...args], cwd, env, stdin: "null", stdout: "piped", stderr: "inherit" }).output();
    return { ok: r.success, text: new TextDecoder().decode(r.stdout).trim() };
  };
  const pronto = async () => (await out("mise", ["where", "github:bonisoft3/pronto"])).text;
  // The ledger and the secrets check are the GCP release's, from a runtime that carries gcp/ (the forks'); upstream's has
  // none, and the gate then holds no ledger (a pass is not recorded) and reads no secrets.
  const fromRuntime = async (file: string) => { const dir = await pronto(); return dir !== "" && await Deno.stat(`${dir}/${file}`).then(() => true, () => false) ? `${dir}/${file}` : ""; };
  const keyOf = async (verb: string, key?: string) => {
    const file = await fromRuntime("gcp/local-gate-key.nu");
    return file === "" ? { ok: false, text: "" } : out("mise", ["x", "--", "nu", file, verb, app, ...(key ? [key] : [])]);
  };
  return {
    mode,
    // An app with a GCP release plan reads secrets by name: a missing one fails here, not in release@gcp.
    secrets: async () => {
      const file = await fromRuntime("gcp/secrets.nu");
      if (file === "") { console.error("integrate@local: no secrets check: the runtime has no gcp/secrets.nu (no GCP release to read secrets for)"); return true; }
      return (await new Deno.Command("sh", { args: ["-c", 'exec "$@"', "sh", "mise", "x", "--", "nu", file, "check", app, "--if-gcp"], cwd: app, env, stdout: "inherit", stderr: "inherit" }).output()).success;
    },
    key: async () => { const r = await keyOf("key"); return r.ok ? r.text : ""; },
    stamp: async (key: string) => (await keyOf("stamp", key)).ok,
    // The stack's database is the last release's, carried forward as the release carries it: the slot's
    // process-compose, whose ports the slot moved, is replaced by the file that upgrade makes of it.
    upgrade: async (copy: string, tmp: string) => {
      // upgrade-from-released.ts starts `cue`, `mise` and `git` by name from this process: the gate in GitHub runs
      // slot.ts outside a `mise exec`, so the app's toolchain (cue) is put on PATH here.
      const cue = (await out("mise", ["which", "cue"])).text;
      Deno.env.set("PATH", `${cue ? cue.slice(0, cue.lastIndexOf("/")) + ":" : ""}${misePath()}`);
      // The runtime's own where it has one (the forks'), else the copy every app holds (tests/gate/).
      const { prepare: upgrade } = await import(await fromRuntime("upgrade-from-released.ts") || new URL("./gate/upgrade-from-released.ts", import.meta.url).href);
      const r = await upgrade(copy, app, tmp);
      if ("skip" in r) { console.error(`integrate@local: NOT TESTING THE UPGRADE FROM THE LAST RELEASE: ${r.skip}; the database is built fresh`); return; }
      console.error(`integrate@local: upgrade from the last release: ${r.note}`);
      await Deno.writeTextFile(`${copy}/.bayt/process-compose.yaml`, await Deno.readTextFile(r.file));
    },
  };
};
// Runs them in the slot's copy of the app, into <run>/work: the stack's environment they add.
export const prepare = async (slot: Slot, run: string): Promise<Record<string, string>> => {
  const script = preparing(await Deno.readTextFile(`${slot.dir}/.bayt/Taskfile.launch.yaml`));
  const PATH = misePath();
  const { code, stdout, stderr } = await new Deno.Command("sh", { args: ["-c", 'exec mise x -- nu -c "$1"', "sh", script], cwd: slot.dir, env: { ...slot.env, MISE_ENV: "host", SLOT_WORK: `${run}/work`, PATH }, stdout: "piped", stderr: "piped" }).output();
  if (code) throw new Error(`preparing the launch's work and served folders failed:\n${new TextDecoder().decode(stderr)}`);
  const { TASK_BIN, ...made } = JSON.parse(new TextDecoder().decode(stdout).trim().split("\n").pop()!);
  return { ...made, PATH: `${TASK_BIN}:${PATH}` };
};
export const stack = (slot: Slot, run: string, more: Record<string, string> = {}, owner: { stop?: () => Promise<void> } = {}) => {
  const pc = (more: string[], log = "process-compose.log") => ["-U", "-u", `${run}/pc.sock`, "-L", `${run}/${log}`, ...more];
  const env = { ...slot.env, MISE_LOCKED: "0", PATH: misePath(), ...more };
  // The stack is the root of a run of its own (its own process group, so a signal to the launch's reaches only `down`):
  // when it ends, so does everything it started that `down` left.
  let rootpid = 0;
  // As in launch@host, start only launch and its dependencies. Bare `up` also runs the checks against the rehearsal's stack.
  const status = ownRun(["sh", "-c", 'out=$1; shift; exec "$@" >"$out" 2>/dev/null </dev/null', "sh", `${run}/processes.log`, "process-compose", ...pc(["-f", ".bayt/process-compose.yaml", "up", "--tui=false", "launch"])],
    { what: `launch slot ${slot.n}`, cwd: slot.dir, env, pgroup: true, stop: owner.stop, onSpawn: (pid) => { rootpid = pid; } });
  const child = { status: status.then((r) => ({ code: r.code })), kill: (sig: Deno.Signal) => { if (rootpid) Deno.kill(rootpid, sig); } };
  let exited = false;
  child.status.then(() => exited = true, () => exited = true);
  const down = async () => {
    // Bounded like the run's grace: a `down` that hangs must not hold the slot.
    await new Deno.Command("process-compose", { args: pc(["down"], "down.log"), cwd: slot.dir, env, stdout: "null", stderr: "null", signal: AbortSignal.timeout(120_000) }).output().catch(() => {});
    const stopped = await Promise.race([child.status.then(() => true), new Promise<boolean>((r) => setTimeout(() => r(exited), 60_000))]);
    if (!stopped) { try { child.kill("SIGTERM"); } catch { /* gone */ } await Promise.race([child.status, new Promise((r) => setTimeout(r, 30_000))]); }
    await sweep(slot.door);
  };
  return { child, pc, env, exited: () => exited, down };
};
// deno-lint-ignore no-control-regex
const plain = (t: string) => t.replace(/\x1b\[[0-9;]*m/g, "").replace(/\x1b\][^\x07]*\x07/g, "");
// The processes a stack needs running: each one another process waits on for more than its completion (a condition other than
// process_completed_successfully or process_completed: healthy, started, log ready), read from the file's own depends_on. A one-shot
// (migrate, a build step) is waited on only for its completion; the suites and checks, which nothing waits on (or only a later suite,
// for its completion), are not services either. `launch`, the stack's sentinel that sleeps for ever, is waited on as a service is.
export const needed = (compose: string): Set<string> => {
  const out = new Set<string>();
  let on = false, deps = false, dep = "";
  for (const l of compose.split("\n")) {
    const t = l.trim();
    if (!t || t.startsWith("#")) continue;
    const ind = l.length - l.trimStart().length;
    if (ind === 0) { on = t === "processes:"; deps = false; continue; }
    if (!on) continue;
    if (ind <= 4) { deps = ind === 4 && t === "depends_on:"; continue; }
    if (!deps) continue;
    if (ind === 6) dep = t.replace(/:$/, "").replace(/^"(.*)"$/, "$1");
    else if (ind === 8) {
      const c = /^condition:\s*(\S+)/.exec(t)?.[1];
      if (c && c !== "process_completed_successfully" && c !== "process_completed") out.add(dep);
    }
  }
  return out;
};
// The watch below reads the shape of two things it does not make: the compose file's depends_on and the generated script's run folder
// (bayt-host-*/suite-*/pc.log). Either changed, it would see nothing and say nothing, so a gate whose script or file it cannot read is
// refused before its stack starts, as slotPorts and keepingWork refuse a script they do not know.
export const readsNeeded = (script: string, need: Set<string>): void => {
  const missing = (what: string) => new Error(`.bayt/process-compose.yaml or .bayt/Taskfile.integrate.yaml has ${what}: regenerate it (./saytw generate), or slot.ts's gate no longer reads its shape`);
  if (need.size === 0) throw missing("no process another process waits on (no depends_on it reads)");
  for (const part of ["bayt-host-", "suite-", "pc.log"]) if (!script.includes(part)) throw missing(`no \`${part}\` in the script (its run folder's name)`);
};
// The first needed process that ended while its stack was up, from a suite's process-compose log (pc.log), with the code it ended
// with (0, another, or -1 for a kill from outside). What does not count: an exit process-compose answers with a restart of its own
// (a `Restarting` line, which may come after the project begins to shut down, when a service exits just as the suite ends), and the
// exits after the project begins to shut down (the suite's own end, a signal): the processes it stops end -1 then.
export function neededExit(pcLog: string, need: Set<string>): { process: string; code: number } | undefined {
  const gone = new Map<string, number>();
  let down = false;
  for (const l of plain(pcLog).split("\n")) {
    if (/Shutting down/.test(l)) down = true;
    const exit = /Exited exit_code=(-?\d+) process=(\S+)/.exec(l);
    if (exit && !down && need.has(exit[2])) gone.set(exit[2], Number(exit[1]));
    const again = /Restarting (\S+) in /.exec(l);
    if (again) gone.delete(again[1]);
  }
  const [first] = gone;
  return first && { process: first[0], code: first[1] };
}
// What `neededExit` finds in a gate's run folder (<tmp>/bayt-host-*/suite-*/pc.log, the host integrate's own layout), kept for whoever
// reads the failure: the process's own lines (proc.log) after its exit's, in <tmp>/exited-<process>.log, and the message that names
// the process, its code and that file. Undefined while every needed process runs.
export async function neededGone(tmp: string, need: Set<string>): Promise<{ process: string; code: number; file: string; message: string } | undefined> {
  const dirs: string[] = [];
  try {
    for await (const w of Deno.readDir(tmp)) {
      if (!w.isDirectory || !w.name.startsWith("bayt-host-")) continue;
      for await (const s of Deno.readDir(`${tmp}/${w.name}`)) if (s.isDirectory && s.name.startsWith("suite-")) dirs.push(`${tmp}/${w.name}/${s.name}`);
    }
  } catch { return undefined; }
  for (const dir of dirs.sort()) {
    const found = neededExit(await Deno.readTextFile(`${dir}/pc.log`).catch(() => ""), need);
    if (!found) continue;
    const own = plain(await Deno.readTextFile(`${dir}/proc.log`).catch(() => "")).split("\n").filter((l) => l.includes(`"process":"${found.process}"`));
    const file = `${tmp}/exited-${found.process.replace(/[^\w.-]/g, "_")}.log`;
    const how = found.code === -1 ? "was killed (exit code -1)" : `exited ${found.code}`;
    const head = `${found.process} ${how} while the stack needed it (${dir.slice(dir.lastIndexOf("/") + 1)})`;
    // A full disk may be what killed the process: a log that cannot be written is said, and the process is named all the same.
    const wrote = await Deno.writeTextFile(file, `${head}\n${own.length ? own.slice(-200).join("\n") : "it said nothing"}\n`).then(() => true, () => false);
    return { ...found, file, message: `${head}; ${wrote ? `its log is ${file}` : `its log could not be written to ${file}`}${own.length ? `, its last lines:\n${own.slice(-10).join("\n")}` : ""}` };
  }
  return undefined;
}
// Watches a gate's run folder every `pollMs` and, when a needed process has ended (the same one, seen in two polls in a row: a
// restart's line follows its exit a moment later), says so and calls `stop(1)`. `last` reads once more, for a run that ended between
// two polls or on its own, and says the finding if the watch did not. Ends with `done`.
export const watchNeeded = (tmp: string, need: Set<string>, stop: (code: number) => void, pollMs = 1000) => {
  let seen = "", said: Awaited<ReturnType<typeof neededGone>>, busy = false;
  const report = (g: NonNullable<typeof said>) => { said = g; say(`${g.message}`); };
  const timer = setInterval(async () => {
    if (busy || said) return;
    busy = true;
    try {
      const g = await neededGone(tmp, need);
      const key = g ? `${g.process} ${g.code}` : "";
      if (g && key === seen) { report(g); stop(1); } else seen = key;
    } finally { busy = false; }
  }, pollMs);
  Deno.unrefTimer(timer);
  return {
    last: async () => { clearInterval(timer); while (busy) await new Promise((r) => setTimeout(r, 10)); if (said) return said; const g = await neededGone(tmp, need); if (g) report(g); return g; },
  };
};
// Why a stack ended, from its two logs: each process that exited with a code of its own (not 0, nor the
// -1 of one the shutdown stopped) or never became ready, named with its code and its own last lines
// (processes.log), after the last lines of process-compose's log. Its own lines come last: whoever
// reads a launch's output keeps its end.
export function whyEnded(pcLog: string, processes: string, lines = 20): string {
  const log = plain(pcLog).split("\n"), out = plain(processes).split("\n");
  const failed = new Map<string, string>();
  for (const l of log) {
    const exit = /Exited exit_code=(-?\d+) process=(\S+)/.exec(l);
    if (exit && exit[1] !== "0" && exit[1] !== "-1") failed.set(exit[2], `exited ${exit[1]}`);
    const never = /Process (\S+) was aborted and won't become ready/.exec(l);
    if (never && !failed.has(never[1])) failed.set(never[1], "never became ready");
  }
  const parts = [log.filter((l) => l.trim()).slice(-15).join("\n")];
  for (const [name, how] of failed) {
    const own = out.filter((l) => l.startsWith(`[${name}\t]`) || l.startsWith(`[${name} `) || l.startsWith(`[${name}]`)).slice(-lines);
    parts.push(`${name} ${how}; its last lines:${own.length ? `\n${own.join("\n")}` : " none"}`);
  }
  return parts.filter(Boolean).join("\n");
}

// What still listens in a stack's range once its process-compose is gone, stopped: SIGTERM to each
// listener's process group (host.sh's, which stops its postgres and removes its data), SIGKILL to
// what is left after 30 s. Said, naming each.
export const sweep = async (door: number) => {
  if (!door) return;
  let open = await answering(door);
  if (!open.length) return;
  const left = await listening(door, open);
  say(`the stack's processes outlived its process-compose, stopped: ${holdersOf(left)}`);
  const groupOf = async (pid: number) => Number(new TextDecoder().decode((await new Deno.Command("ps", { args: ["-o", "pgid=", "-p", String(pid)], stdout: "piped", stderr: "null" }).output().catch(() => undefined))?.stdout ?? new Uint8Array()).trim()) || 0;
  // A process group as its negative id, a lone process (no ps) as its pid.
  // Never this launch's own group.
  const own = await groupOf(Deno.pid), targets = new Set<number>();
  for (const l of left) if (l.pid > 0) { const g = await groupOf(l.pid); if (g !== own) targets.add(g > 1 ? -g : l.pid); }
  const signal = (s: Deno.Signal) => { for (const t of targets) try { Deno.kill(t, s); } catch { /* gone */ } };
  signal("SIGTERM");
  for (let i = 0; i < 30 && open.length; i++) { await new Promise((r) => setTimeout(r, 1000)); open = await answering(door); }
  if (open.length) signal("SIGKILL");
};

// The warm stack's dev loop (launch --watch), as `sayt launch --watch` is the docker stack's: a
// service restarts when a path its develop.watch names changes (bayt.<service>.json, from what
// the cluster marks watched: the shell, its screens, handlers and styles, the messages, the
// migrations). The served folder is made again from the checkout (`refresh`, the launch's own
// preparation) before a service restarts, so the door serves the edit and a reload shows it (the
// door copies nothing itself: it serves the folder as it is); the
// database runs its migrations again, each idempotent. A CUE file changed runs generate in the
// checkout first; what it writes into a watched path restarts its service; when the stack's
// own definition changed it says to launch again. Nothing is built again.
export const watch = (slot: Slot, pc: (more: string[]) => string[], env: Record<string, string>, refresh?: () => Promise<unknown>, fail?: (why: string) => Promise<void>) => {
  const services = () => {
    const by = new Map<string, Set<string>>();
    for (const e of Deno.readDirSync(`${app}/.bayt`)) {
      const m = e.name.match(/^bayt\.(.+)\.json$/);
      if (!m) continue;
      let list: { path: string }[] = [];
      try { list = JSON.parse(Deno.readTextFileSync(`${app}/.bayt/${e.name}`))?.compose?.develop?.watch ?? []; } catch { continue; }
      for (const w of list) {
        const p = decodeURIComponent(new URL(w.path, `file://${app}/.bayt/`).pathname).replace(/\/$/, "");
        if (!by.has(p)) by.set(p, new Set());
        by.get(p)!.add(m[1]);
      }
    }
    return by;
  };
  let by = services();
  const pcRun = (more: string[]) => new Deno.Command("process-compose", { args: pc(more).filter((a, i, all) => a !== "-L" && all[i - 1] !== "-L"), cwd: slot.dir, env, stdout: "null", stderr: "piped" }).output();
  const mtime = (p: string) => { try { return Deno.statSync(p).mtime?.getTime() ?? 0; } catch { return 0; } };
  // The CUE files generate itself wrote, at the time it left them: an event on one of them,
  // unchanged since, is generate's own, not an edit, so generate never runs itself again.
  const generated = new Map<string, number>();
  const pending = new Set<string>();
  let timer: ReturnType<typeof setTimeout> | undefined;
  let busy = Promise.resolve();
  const apply = (first: number) => busy = busy.then(async () => {
    const paths = [...pending];
    pending.clear();
    if (paths.some((p) => p.endsWith(".cue"))) {
      say("watch: CUE changed, generate");
      const start = Date.now();
      const gen = await new Deno.Command("./saytw", { args: ["generate"], cwd: app, stdout: "null", stderr: "null" }).output();
      const walk = (d: string) => {
        for (const e of Deno.readDirSync(d)) {
          const f = `${d}/${e.name}`;
          if (e.isDirectory && !["node_modules", ".bayt", ".task", "cue.mod", ".git"].includes(e.name)) walk(f);
          else if (e.isFile && e.name.endsWith(".cue") && mtime(f) >= start) generated.set(f, mtime(f));
        }
      };
      walk(app);
      for (const [f, t] of generated) if (pending.has(f) && mtime(f) === t) pending.delete(f);
      if (!gen.success) { say(`watch: generate exited ${gen.code}, the stack left as it was`); return; }
      say(`watch: generate done, ${Date.now() - first} ms after the edit; what it wrote restarts what serves it`);
      // A definition changed is a relaunch (seconds, on a slot): process-compose 1.122's project
      // update lost the database's place in the run order after a restart and took the stack down.
      const { text } = layout(await Deno.readTextFile(`${app}/.bayt/process-compose.yaml`), slot.n);
      if (text !== await Deno.readTextFile(`${slot.dir}/.bayt/process-compose.yaml`)) {
        say("watch: the stack's definition changed (a service, a port or a static added): stop this launch and launch again");
      }
      by = services();
    }
    const restart = new Set<string>();
    for (const p of paths) for (const [w, s] of by) if (p === w || p.startsWith(`${w}/`)) s.forEach((x) => restart.add(x));
    // A refresh that fails has deleted the served folder: the launch stops (its stack down, its slot
    // released) rather than restart services over an absent or partial tree.
    if (restart.size && refresh) {
      try { await refresh(); } catch (e) {
        const why = `watch: the served folder could not be made again (${(e as Error)?.message ?? e}): the launch stops`;
        if (fail) return await fail(why);
        throw new Error(why);
      }
    }
    for (const s of restart) {
      const r = await pcRun(["process", "restart", s]);
      say(r.success ? `watch: ${s} restarted, ${Date.now() - first} ms after the edit` : `watch: ${s} failed to restart: ${new TextDecoder().decode(r.stderr).trim()}`);
    }
  }).catch((e) => say(`watch: ${e?.message ?? e}; still watching`));
  // The app's folder, not each file: an editor that saves by rename replaces the file a watch held.
  // Events keep coming while generate runs: what it writes into a watched path restarts its service.
  const watcher = Deno.watchFs(app, { recursive: true });
  say(`watch: ${by.size} paths of ${new Set([...by.values()].flatMap((s) => [...s])).size} services, and the app's CUE`);
  let first = 0;
  (async () => {
    for await (const ev of watcher) {
      if (ev.kind === "access") continue;
      const hit = ev.paths.filter((p) => !p.includes("/.bayt/") && !p.includes("/.task/") && !p.includes("/node_modules/") && !p.includes("/cue.mod/") &&
        (p.endsWith(".cue") ? generated.get(p) !== mtime(p) : [...by.keys()].some((w) => p === w || p.startsWith(`${w}/`))));
      if (!hit.length) continue;
      if (!pending.size) first = Date.now();
      hit.forEach((p) => pending.add(p));
      clearTimeout(timer);
      timer = setTimeout(() => apply(first), 150);
    }
  })().catch((e) => say(`watch: stopped: ${e?.message ?? e}`));
  return () => watcher.close();
};

// ps's CPU time, [[dd-]hh:]mm:ss[.cc], in seconds.
export const cpuSeconds = (time: string): number => {
  const m = time.trim().match(/^(?:(\d+)-)?(?:(\d+):)?(\d+):(\d+(?:\.\d+)?)$/);
  return m ? ((Number(m[1] ?? 0) * 24 + Number(m[2] ?? 0)) * 60 + Number(m[3])) * 60 + Number(m[4]) : 0;
};
// A periodic task that never overlaps itself: `tick` starts it unless the last run is still going, `idle` resolves once none is.
export const oneAtATime = (f: () => Promise<void>, onError: (e: unknown) => void) => {
  let running: Promise<void> | undefined;
  return {
    tick: () => { if (!running) running = f().catch(onError).finally(() => { running = undefined; }); },
    idle: async () => { while (running) await running; },
  };
};
// What a process holds in memory now (GB), its resident set, and the CPU seconds it has used; 0 once it is gone.
// The resident size (GB) of a process and everything under it, by parent pid (ps's whole table; 0 once gone).
const treeResidentGB = async (root: number) => {
  const r = await new Deno.Command("ps", { args: ["-axo", "pid=,ppid=,rss="], stdout: "piped", stderr: "null" }).output().catch(() => undefined);
  const kids = new Map<number, number[]>(), rss = new Map<number, number>();
  for (const line of new TextDecoder().decode(r?.stdout ?? new Uint8Array()).split("\n")) {
    const [pid, ppid, kb] = line.trim().split(/\s+/).map(Number);
    if (!(pid > 0)) continue;
    rss.set(pid, kb || 0);
    kids.set(ppid, [...(kids.get(ppid) ?? []), pid]);
  }
  let kb = 0;
  const todo = rss.has(root) ? [root] : [];
  for (const seen = new Set<number>(); todo.length;) {
    const p = todo.pop()!;
    if (seen.has(p)) continue;
    seen.add(p); kb += rss.get(p) ?? 0; todo.push(...(kids.get(p) ?? []));
  }
  return kb / 2 ** 20;
};
const residentOf = async (pid: number) => {
  const r = await new Deno.Command("ps", { args: ["-o", "rss=,time=", "-p", String(pid)], stdout: "piped", stderr: "null" }).output().catch(() => undefined);
  const [rss, time] = new TextDecoder().decode(r?.stdout ?? new Uint8Array()).trim().split(/\s+/);
  return { gb: (Number(rss) || 0) / 2 ** 20, cpu: cpuSeconds(time ?? "") };
};
// Why the memory watchdog (machine/watchdog.sh) killed a pid, if it did: "over" (its own size, past the
// ceiling), "pressure" (the machine's, it the largest) or "total" (the cues together, it among the largest
// of those the rule took). Only the last two did not die for their own size: they are put in line again once.
export const requeues = (why: string) => why === "pressure" || why === "total";
// The claim a killed job queues again with: the larger of what it claimed and the peak it held, so one that grew
// past its claim is not let in beside the same neighbours; null when it is not queued again (a second kill, a kill
// for its own size, a job without a memory claim, or one that did not die of SIGKILL).
export const retryClaim = (attempt: number, claimed: number, signal: string | null, why: string, peak: number): number | null =>
  claimed > 0 && attempt === 1 && signal === "SIGKILL" && requeues(why) ? recordMem(claimed, peak) : null;
// The memory a cue claim's record says (GB, two decimals as the sampler writes it): what it holds when that is more than it
// claimed, and never less than the claim it was admitted with.
export const recordMem = (claimed: number, resident: number) => Math.round(Math.max(claimed, resident) * 100) / 100;
const killedFor = (pid: number) => {
  const dir = Deno.env.get("CUE_WATCHDOG_DIR") ?? `${Deno.env.get("HOME")}/.cache/pronto/cue-watchdog`;
  // Read once and renamed (<pid>.read, which the cue wrapper still finds for its signal line and the watchdog removes after a day): a later process given the same pid is not taken for it.
  try { const why = Deno.readTextFileSync(`${dir}/killed/${pid}`).trim().split(" ")[0]; Deno.renameSync(`${dir}/killed/${pid}`, `${dir}/killed/${pid}.read`); return why; } catch { return ""; }
};

// The run owner (PRONTO-684: every gate stops what it starts). A run is the command a claim runs and everything
// it starts, whatever it does to hide: a double fork, setsid, a parent that exits first, a platform binary.
// Not a process group, not a sample of the tree: the kernel's own attribution, read when the run ends.
//
//   macOS. The root is started by posix_spawn with responsibility_spawnattrs_setdisclaim, so the kernel gives it
//   itself as its responsible pid and every descendant inherits it; none can clear it. The members are the
//   processes of this uid whose responsible pid (responsibility_get_pid_responsible_for_pid) is the root.
//   Linux. This process is made a child subreaper (prctl PR_SET_CHILD_SUBREAPER), so every orphan re-parents to
//   it: the members are its descendants in /proc. As init would, it reaps the orphans that die while the run lives
//   (zombieChildren, below), by pid and never a wildcard: what it started itself is waited for by its own calls, and Deno waits
//   for the Deno.Command children.
//   The root's exit is waited for with waitid(WNOWAIT), so its zombie, and its pid, stay ours until the members
//   are gone: no other process can carry the root's pid as its responsible pid meanwhile. The root is reaped last.
//
// Reads fail closed: a list that cannot be read, a live pid of this uid that cannot be read (but ESRCH, which is
// gone), a library or symbol that cannot be opened, fail the run, with their cause. Another uid's EPERM is skipped.
// The ledger, <pool>/runs/<rootpid>-<rootstart>, says which runs are live: a claim inside one does not own.
const ESRCH = 3, EPERM = 1;
// What one read of the process table may spend waiting in all, over every pid it read again (ms).
const TABLE_RETRY_MS = 200;
// A read that timed out or was interrupted says nothing about the pid: read again, a few times, before it counts.
// macOS: EINTR 4, EAGAIN 35, ETIMEDOUT 60 (2026-11-26: "pid 1644 could not be read (errno 60)" failed a gate after lint
// passed); Linux: EINTR 4, EAGAIN 11, ETIMEDOUT 110. A read that fails every time still fails, closed. `pause` is given
// so a case runs without waiting.
export const TRANSIENT_ERRNO: Readonly<Record<"darwin" | "linux", readonly number[]>> = { darwin: [4, 35, 60], linux: [4, 11, 110] };
// Waits `ms` asleep, not by keeping a core busy: a thread's wait on a value nothing sets ends only at its timeout.
export const sleepSync = (ms: number) => { Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms); };
// `budget.left` (ms) is what one table read may spend waiting in all: a machine whose reads keep timing out is not waited on for
// ever; a pause that would pass it is not taken, and the row stays as it was read, with its errno, so it fails closed.
export function readAgain(read: () => PidRow, transient: readonly number[], tries = 3, pause: (ms: number) => void = sleepSync, budget?: { left: number }): PidRow {
  let r = read();
  for (let i = 1; i < tries && r.errno !== undefined && transient.includes(r.errno); i++) {
    const ms = 10 * i;
    if (budget) { if (ms > budget.left) break; budget.left -= ms; }
    pause(ms); r = read();
  }
  return r;
}
// What a failed read of /proc/<pid> says, as the errno a darwin read gives: a pid gone (ESRCH), one that is not ours to read
// (EPERM), a read interrupted, out of tries or timed out (EINTR 4, EAGAIN 11, ETIMEDOUT 110: read again), anything else -1.
// No errno is never taken for a pid that is gone.
export const linuxErrno = (e: unknown): number =>
  e instanceof Deno.errors.NotFound ? ESRCH : e instanceof Deno.errors.PermissionDenied ? EPERM
  : e instanceof Deno.errors.Interrupted ? 4 : e instanceof Deno.errors.WouldBlock ? 11 : e instanceof Deno.errors.TimedOut ? 110 : -1;
// A foreign call and the errno it left: errno is zeroed just before it, so a value read after it is the call's own and never an
// earlier call's (a pid that exits mid-read must not look like a timeout from before). 0 after a failed call is read as unknown (-1) by the caller.
export function callErrno<T>(errnoloc: () => Deno.PointerValue, call: () => T): { r: T; errno: number } {
  const at = errnoloc() as Deno.PointerObject;
  const cell = new Int32Array(Deno.UnsafePointerView.getArrayBuffer(at, 4));
  cell[0] = 0;
  const r = call();
  return { r, errno: cell[0] };
}
export type PidRow = { pid: number; errno?: number; uid?: number; start?: number; ppid?: number; responsible?: number; zombie?: boolean;
  // Linux, for a child of the supervisor only: the PRONTO_RUN its environ carries, or that it could not be read.
  marker?: string; unreadable?: boolean };
// One read of the machine's processes: `listError` when the list itself failed; a row per listed pid, with the errno
// of what could not be read of it (start in µs: since the epoch on macOS, since boot on Linux).
export type PidTable = { os: "darwin" | "linux"; uid: number; listError?: string; rows: PidRow[] };
export type RunRecord = { rootpid: number; rootstart: number; superpid: number; superstart: number; marker?: string; uid: number; what: string; state: "running" | "done"; run?: string; runner?: string; left?: string[] };
export type Member = { pid: number; start: number; age?: number };
export type Plan = { members: Member[]; skipped: { pid: number; why: string }[]; failed: string[] };
const descendants = (rows: readonly PidRow[], tops: readonly number[]): Set<number> => {
  const kids = new Map<number, number[]>();
  for (const r of rows) if (r.errno === undefined && r.ppid !== undefined) kids.set(r.ppid, [...(kids.get(r.ppid) ?? []), r.pid]);
  const out = new Set<number>(), todo = [...tops];
  for (let p = todo.pop(); p !== undefined; p = todo.pop()) for (const k of kids.get(p) ?? []) if (!out.has(k)) { out.add(k); todo.push(k); }
  return out;
};
// Who a run's members are in `table`, for `record` (pure: the table and the clock are given).
// macOS: this uid's live processes whose responsible pid is the root, started at or after it, and, when the root's pid
// is now held by another process Q (a start time that is not the record's), before Q: what is attributed to a reused
// pid and started after its new holder is the holder's, never ours. Linux: the root's subtree, and the orphans re-parented
// to the supervisor (a subreaper), or to init once it is gone, that carry its PRONTO_RUN marker, with theirs; never the
// supervisor's own children.
// A read error on a live pid of this uid is a failure (fail closed); ESRCH is a pid gone; another uid's, skipped.
export function planReap(table: PidTable, record: RunRecord, now: number): Plan {
  const plan: Plan = { members: [], skipped: [], failed: [] };
  if (table.listError !== undefined) { plan.failed.push(`the process list could not be read: ${table.listError}`); return plan; }
  const root = table.rows.find((r) => r.pid === record.rootpid);
  const holder = root && root.errno === undefined && root.start !== undefined && root.start !== record.rootstart ? root.start : undefined;
  // Older ledger entries predate per-run markers and their children carry only the supervisor's identity.
  const runId = record.marker ?? `${record.superpid}-${record.superstart}`;
  const orphans = table.os === "linux" ? table.rows.filter((r) => r.errno === undefined && r.pid !== record.rootpid && r.pid !== record.superpid && r.marker === runId).map((r) => r.pid) : [];
  // The root's own subtree only while the root is the one the record names (a reused pid's children are not the run's).
  const rootIsOurs = root !== undefined && root.errno === undefined && root.start === record.rootstart;
  const under = table.os === "linux" ? new Set([...descendants(table.rows, [...(rootIsOurs ? [record.rootpid] : []), ...orphans]), ...orphans]) : undefined;
  for (const r of table.rows) {
    if (r.pid === record.rootpid || r.pid === record.superpid) continue;
    if (r.errno !== undefined) {
      if (r.errno === ESRCH) plan.skipped.push({ pid: r.pid, why: "gone" });
      else if ((r.uid !== undefined && r.uid !== table.uid) || (r.uid === undefined && r.errno === EPERM)) plan.skipped.push({ pid: r.pid, why: "another account's" });
      else plan.failed.push(`pid ${r.pid} could not be read (errno ${r.errno})`);
      continue;
    }
    if (r.uid !== table.uid) { plan.skipped.push({ pid: r.pid, why: "another account's" }); continue; }
    if (r.zombie) { plan.skipped.push({ pid: r.pid, why: "a zombie" }); continue; }
    if (r.unreadable) { plan.skipped.push({ pid: r.pid, why: "its environ could not be read" }); continue; }
    if (r.start === undefined) { plan.failed.push(`pid ${r.pid} has no start time`); continue; }
    const mine = under ? under.has(r.pid) : r.responsible === record.rootpid && r.start >= record.rootstart && (holder === undefined || r.start < holder);
    if (mine) plan.members.push({ pid: r.pid, start: r.start, age: table.os === "darwin" ? Math.max(0, now - r.start / 1000) : undefined });
    else if (!under && r.responsible === record.rootpid) plan.skipped.push({ pid: r.pid, why: "started after the root's pid was reused" });
  }
  return plan;
}
const supervisorLive = (table: PidTable, record: RunRecord) => {
  const s = table.rows.find((r) => r.pid === record.superpid);
  return s !== undefined && s.errno === undefined && s.start === record.superstart && !s.zombie;
};
// The runs whose supervisor is gone (its pid and start no longer match), each with what it left (pure). A list that
// cannot be read fails every record, closed.
export function reapDead(records: readonly RunRecord[], table: PidTable, now = Date.now()): { run: RunRecord; plan: Plan }[] {
  return records.filter((r) => r.rootpid > 0 && (table.listError !== undefined || !supervisorLive(table, r))).map((run) => ({
    run,
    plan: planReap(table, run, now),
  }));
}
// The live run a process is inside, if any (pure): macOS, its responsible pid is a root whose record is live; either
// OS, a live supervisor with a record is on its parent chain (which also covers the moment between the spawn and the
// record's final name). Neither reads the environment, so an `unset STACK_JOB` cannot defeat it. Throws on an unreadable table.
export function nestedIn(table: PidTable, self: number, records: readonly RunRecord[]): RunRecord | undefined {
  if (table.listError !== undefined) throw new Error(`the process list could not be read: ${table.listError}`);
  const by = new Map(table.rows.map((r) => [r.pid, r]));
  const me = by.get(self);
  if (!me || me.errno !== undefined) throw new Error(`this process (${self}) could not be read in the process list${me?.errno !== undefined ? ` (errno ${me.errno})` : ""}`);
  if (table.os === "darwin" && me.responsible !== undefined && me.responsible > 0 && me.responsible !== self) {
    const root = by.get(me.responsible);
    const rec = records.find((r) => r.rootpid === me.responsible && root !== undefined && root.errno === undefined && root.start === r.rootstart
      && by.get(r.superpid)?.errno === undefined && by.get(r.superpid)?.start === r.superstart);
    if (rec) return rec;
  }
  for (let p = me.ppid ?? 0, i = 0; p > 1 && i < 64; i++) {
    const row = by.get(p);
    const rec = records.find((r) => r.state === "running" && r.superpid === p && row !== undefined && row.errno === undefined && row.start === r.superstart);
    if (rec) return rec;
    p = row?.ppid ?? 0;
  }
  return undefined;
}

// The keeper's script (macOS), run by `deno eval`: start the command, write its pid to <dir>/cmd and, when it has exited,
// "<code> <signal>" to <dir>/done, and stay until <dir>/release exists (the supervisor lets go). It must be a third-party
// binary, as deno is: under a root that is an Apple one (sh, perl) the kernel makes every non-Apple process a descendant
// execs (deno, bash, postgres) responsible for itself, and with it everything it starts, so a keeper written in perl lost
// all of them (measured 2026-11-20). The signals that end a run are caught here and go to the command, which has them by default.
// If the supervisor dies instead (polled every half second), the keeper ends the run itself (orphaned). It has no deadline of its own: a supervisor that is alive keeps its run.
// What the keeper does on reading its supervisor: "keep" polling while the supervisor is alive, however long, "exit" (end the
// run) once it is gone (no such pid, another process at the pid, or a zombie). A row that could not be read says nothing: keep.
export const keeperDecision = (r: { errno?: number; start?: number; zombie?: boolean }, superstart: number): "keep" | "exit" =>
  r.errno === 3 || (r.errno === undefined && (r.start !== superstart || !!r.zombie)) ? "exit" : "keep";
const KEEPER = String.raw`const [dir, slotUrl, sp, ss, ...cmd] = Deno.args;
const superpid = Number(sp), superstart = Number(ss);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const put = (f, text) => { Deno.writeTextFileSync(dir + "/" + f + ".tmp", text); Deno.renameSync(dir + "/" + f + ".tmp", dir + "/" + f); };
const exists = (f) => { try { Deno.statSync(dir + "/" + f); return true; } catch { return false; } };
for (const s of ["SIGINT", "SIGTERM", "SIGHUP"]) Deno.addSignalListener(s, () => {});
const nums = { SIGHUP: 1, SIGINT: 2, SIGQUIT: 3, SIGKILL: 9, SIGSEGV: 11, SIGPIPE: 13, SIGALRM: 14, SIGTERM: 15 };
let child = null, finished = false, code = 127;
try { child = new Deno.Command(cmd[0], { args: cmd.slice(1), stdin: "inherit", stdout: "inherit", stderr: "inherit" }).spawn(); }
catch (e) { console.error("slot: " + cmd[0] + ": " + e.message); put("cmd", "1"); put("done", "127 0"); finished = true; }
if (child) {
  put("cmd", String(child.pid));
  child.status.then((st) => { code = st.code; put("done", st.code + " " + (st.signal ? (nums[st.signal] ?? 1) : 0)); finished = true; });
}
// The supervisor is gone without letting go (it was killed, or exited with the run pending): this keeper ends the run,
// as the supervisor would: the command told TERM and, after 10 s, KILL; then what the run left; then its record.
const orphaned = async () => {
  const m = await import(slotUrl), sys = m.ownSys();
  if (child && !finished) {
    try { child.kill("SIGTERM"); } catch { /* gone */ }
    await Promise.race([child.status, sleep(10000)]);
    if (!finished) { try { child.kill("SIGKILL"); } catch { /* gone */ } await Promise.race([child.status, sleep(5000)]); }
  }
  // The supervisor may have died before it recorded this keeper as the run's root (PRONTO-5008): the run is then known by what this
  // keeper knows of itself, its pid and its start time, which is all the members are attributed to.
  const mine = sys.row(Deno.pid);
  const rec = m.recordOf(m.readRecords(), Deno.pid, superpid, superstart)
    ?? (mine.errno === undefined && mine.start !== undefined ? { rootpid: Deno.pid, rootstart: mine.start, superpid, superstart, uid: sys.uid, what: "keeper", state: "running" } : undefined);
  const runs = (Deno.env.get("STACK_POOL") || "/tmp/pronto-stacks") + "/runs";
  if (rec) {
    await m.stopMembers(sys, rec);
    try { Deno.removeSync(runs + "/" + rec.rootpid + "-" + rec.rootstart); } catch { /* gone */ }
  }
  // What the dead supervisor left pending, between its spawn and the root's name, is nobody's.
  try { for (const e of Deno.readDirSync(runs)) if (e.name.startsWith("pending-" + superpid + "-" + superstart + "-")) Deno.removeSync(runs + "/" + e.name); } catch { /* none */ }
  try { Deno.removeSync(dir, { recursive: true }); } catch { /* gone */ }
};
let sys, tick = 0;
for (;; await sleep(50)) {
  if (exists("release")) {
    // Let go while the command still runs (the supervisor failed on its way): it is killed, so nothing waits on it.
    if (!finished && child) { try { child.kill("SIGKILL"); } catch { /* gone */ } await Promise.race([child.status, sleep(5000)]); }
    break;
  }
  if (++tick % 10 === 0) {
    try {
      sys ??= (await import(slotUrl)).ownSys();
      if ((await import(slotUrl)).keeperDecision(sys.row(superpid), superstart) === "exit") { await orphaned(); break; }
    } catch (e) { console.error("slot keeper: " + e.message); }
  }
}
Deno.exit(code);
`;
// deno 2.5.0 rejects -A on eval, and without `--` reads the command's dashes as its own flags.
export const keeperArgs = (dir: string, url: string, pid: number, start: number | undefined, cmd: string[]): string[] =>
  ["eval", "--no-config", "--no-lock", KEEPER, "--", dir, url, String(pid), String(start), ...cmd];

// What the owner asks of the machine. The real one is below; the logic above and teardown take any.
export interface Sys {
  os: "darwin" | "linux";
  uid: number;
  table(): PidTable;
  // One signal to one process, after checking its start time is still the one read: "sent", "gone", "changed" (the pid is another process now), or the error.
  signal(pid: number, start: number, sig: "SIGTERM" | "SIGKILL" | "SIGINT" | "SIGHUP"): string;
  command(pid: number): string;
  // Linux: reaps an orphan the subreaper inherited, once it has died.
  reap?(pid: number): void;
}
const sleepMs = (ms: number) => new Promise<void>((r) => setTimeout(r, ms));
const ageText = (ms?: number) => ms === undefined ? "" : `age ${humanAge(ms)}, `;
// The members of a run now, with the failures of the read.
export const listMembers = (sys: Sys, record: RunRecord): Plan => planReap(sys.table(), record, Date.now());
// The executable's name only (`ps -o comm=`, its basename), never an argument: a token or a signed URL in a command line
// must not reach a log or the ledger.
export const exeName = (comm: string): string => comm.trim().split("/").pop() ?? "";
// The label a run carries when none is given: the command's executable alone, never an argument (a token or signed URL in
// one would reach the ledger and the logs). sayt's target is kept (`saytw integrate@local`): a fixed verb, never data,
// which the machine's lanes read (pronto's tools/machine laneOf: a gate is `integrate@local`).
const SAYT_TARGET = /^[a-z][a-z0-9-]*(@[a-z0-9-]+)?$/;
export const defaultWhat = (argv: string[]): string => {
  const exe = exeName(argv[0] ?? "") || "command";
  return /^saytw?$/.test(exe) && SAYT_TARGET.test(argv[1] ?? "") ? `${exe} ${argv[1]}` : exe;
};
// Whether the explicit `own` verb is refused: only macOS owns a run's descendants; ownRun on Linux is a plain child.
export const ownRefusal = (os: string): string | undefined =>
  os === "darwin" ? undefined : "slot: own needs macOS; on Linux a run's descendants are not owned";
export const memberName = (pid: number, age: number | undefined, comm: string): string => `pid ${pid} (${ageText(age)}${exeName(comm) || "?"})`;
const name = (sys: Sys, m: Member) => memberName(m.pid, m.age, sys.command(m.pid));
// Stops what a run left, once its root has exited: list the members, TERM, wait `termMs`, KILL, list again, and again
// (a member may start another as it dies). What is still there after that is `survivors`. `listed` is everything seen.
export async function stopMembers(sys: Sys, record: RunRecord, termMs = 5000, pollMs = 100): Promise<{ listed: string[]; survivors: string[]; failed: string[] }> {
  const listed = new Map<number, string>(), failed: string[] = [];
  const key = (m: Member) => `${m.pid}:${m.start}`;
  const look = () => { const p = listMembers(sys, record); for (const f of p.failed) if (!failed.includes(f)) failed.push(f); for (const m of p.members) if (!listed.has(m.pid)) listed.set(m.pid, name(sys, m)); return p.members; };
  const send = (ms: Member[], sig: "SIGTERM" | "SIGKILL") => { for (const m of ms) { const r = sys.signal(m.pid, m.start, sig); if (!["sent", "gone", "changed"].includes(r)) failed.push(`pid ${m.pid} could not be signalled (${r})`); } };
  let now = look();
  if (now.length) {
    send(now, "SIGTERM");
    const first = new Set(now.map(key));
    for (let waited = 0; waited < termMs; waited += pollMs) {
      await sleepMs(pollMs);
      if (sys.os === "linux") for (const pid of listed.keys()) sys.reap?.(pid);
      now = look().filter((m) => first.has(key(m)));
      if (!now.length) break;
    }
  }
  for (let round = 0; round < 5; round++) {
    now = look();
    if (!now.length) break;
    send(now, "SIGKILL");
    await sleepMs(200);
    if (sys.os === "linux") for (const pid of listed.keys()) sys.reap?.(pid);
  }
  now = look();
  return { listed: [...listed.values()], survivors: now.map((m) => name(sys, m)), failed };
}

// The record of the run a keeper (root pid `rootpid`) belongs to: its supervisor's pid and start must match too, since a
// "done" record of an older run that left survivors can carry the same, reused, root pid.
export const recordOf = (records: readonly RunRecord[], rootpid: number, superpid: number, superstart: number): RunRecord | undefined =>
  records.find((r) => r.rootpid === rootpid && r.superpid === superpid && r.superstart === superstart);
// The ledger: one file a live run, <pool>/runs/<rootpid>-<rootstart> (a `pending-<pid>-<start>-<n>` one between its spawn and its name).
const runsDir = () => `${pool}/runs`;
// Owned runs begun in this process so far: each one's pending entry carries its number, so two runs begun at once in one process (a rehearsal's two lanes) never share one.
let ownedBegun = 0;
// Whether a ledger entry may be read: a regular file (not a link, a FIFO or a device, which are never opened) that is ours.
export const ledgerUsable = (st: { isFile: boolean; isSymlink: boolean; uid: number | null }, uid: number | null) =>
  st.isFile && !st.isSymlink && (uid === null || st.uid === uid);
// Only from a runs folder that is ours alone to write (dirTrust), and only entries that are ours (ledgerUsable), read without following a link.
export function readRecords(dir = runsDir(), uid: number | null = Deno.uid()): RunRecord[] {
  const out: RunRecord[] = [];
  let names: string[];
  try {
    if (!dirTrust(Deno.lstatSync(dir), uid)) return out;
    names = [...Deno.readDirSync(dir)].map((e) => e.name);
  } catch (e) { if (e instanceof Deno.errors.NotFound) return out; throw e; }
  for (const n of names) {
    if (!/^(pending-[0-9]+-[0-9]+-[0-9]+|[0-9]+-[0-9]+)$/.test(n)) continue;
    try {
      const l = Deno.lstatSync(`${dir}/${n}`);
      if (!ledgerUsable(l, uid)) continue;
      const f = Deno.openSync(`${dir}/${n}`, { read: true });
      try {
        const st = f.statSync();
        if (st.dev !== l.dev || st.ino !== l.ino || !st.isFile) continue;
        const buf = new Uint8Array(65536), len = f.readSync(buf) ?? 0;
        const r = JSON.parse(new TextDecoder().decode(buf.subarray(0, len)));
        if (Number.isInteger(r.superpid) && Number.isInteger(r.rootpid)) out.push(r);
      } finally { f.close(); }
    } catch { /* being written, or not ours */ }
  }
  return out;
}
const writeRecord = (file: string, r: RunRecord) => { Deno.writeTextFileSync(`${file}.tmp`, JSON.stringify(r)); Deno.renameSync(`${file}.tmp`, file); };

// The real machine: libSystem on a Mac, glibc's libc.so.6 on Linux (a musl image fails closed, naming it).
export interface RealSys extends Sys {
  // A command started with the responsibility disclaimed (macOS) or as a plain child (Linux).
  spawn(cmd: string[], env: Record<string, string>, cwd: string | undefined, opts?: { disclaim?: boolean; setsid?: boolean; pgroup?: boolean }): number;
  // The root of an owned run (see `Root`).
  root(cmd: string[], env: Record<string, string>, cwd: string | undefined, opts?: { pgroup?: boolean }): Promise<Root>;
  // Waits for the exit of a child, leaving it a zombie (waitid WNOWAIT): its pid stays ours.
  exited(pid: number): Promise<{ code: number; signal: number }>;
  // Reaps a child that exited.
  reap(pid: number): void;
  row(pid: number): PidRow;
}
// The root of a run: `pid` is what the members are attributed to (macOS) or the supervisor's own child (Linux), and
// `cmd` the command, whose exit `done` says. On macOS, the kernel re-points the responsible pid of every descendant to
// itself the moment the process it names exits (measured, 2026-11-20: even while its zombie is held), so the command is
// not the root: a keeper is (a small deno script, disclaimed), the command its child, and the keeper does not exit until
// `end()` lets it go, after the members have been listed and stopped. Linux needs none: orphans re-parent to the subreaper.
export type Root = {
  pid: number; cmd: number; cmdStart?: number;
  done: Promise<{ code: number; signal: number }>;
  // Lets the root go, waits until it has exited, and reaps it: last, so its pid stayed ours throughout.
  end(): Promise<void>;
};
// deno-lint-ignore no-explicit-any
type Fn = (...a: any[]) => any;
let realSys: RealSys | undefined;
// A live process's executable, as `ps -o comm=` names it (its basename, exeName), never its arguments; "" when it is gone.
export function exeOf(pid: number): string {
  try {
    const o = new Deno.Command("ps", { args: ["-o", "comm=", "-p", String(pid)], stdout: "piped", stderr: "null" }).outputSync();
    return exeName(new TextDecoder().decode(o.stdout));
  } catch { return ""; }
}
export function ownSys(): RealSys {
  if (realSys) return realSys;
  const os = Deno.build.os;
  if (os !== "darwin" && os !== "linux") throw new Error(`slot: the run owner supports macOS and Linux, not ${os}`);
  const common = {
    posix_spawn: { parameters: ["buffer", "buffer", "buffer", "buffer", "buffer", "buffer"], result: "i32" },
    posix_spawnattr_init: { parameters: ["buffer"], result: "i32" },
    posix_spawnattr_destroy: { parameters: ["buffer"], result: "i32" },
    posix_spawnattr_setflags: { parameters: ["buffer", "i16"], result: "i32" },
    posix_spawnattr_setsigdefault: { parameters: ["buffer", "buffer"], result: "i32" },
    posix_spawnattr_setsigmask: { parameters: ["buffer", "buffer"], result: "i32" },
    posix_spawn_file_actions_init: { parameters: ["buffer"], result: "i32" },
    posix_spawn_file_actions_destroy: { parameters: ["buffer"], result: "i32" },
    posix_spawn_file_actions_addchdir_np: { parameters: ["buffer", "buffer"], result: "i32" },
    sigemptyset: { parameters: ["buffer"], result: "i32" },
    sigaddset: { parameters: ["buffer", "i32"], result: "i32" },
    waitid: { parameters: ["i32", "u32", "buffer", "i32"], result: "i32" },
    waitid_nb: { name: "waitid", parameters: ["i32", "u32", "buffer", "i32"], result: "i32", nonblocking: true },
    getuid: { parameters: [], result: "u32" },
  } as const;
  let sym: Record<string, Fn>, libName: string;
  try {
    if (os === "darwin") {
      libName = "libSystem.B.dylib";
      sym = Deno.dlopen(libName, {
        ...common,
        responsibility_spawnattrs_setdisclaim: { parameters: ["buffer", "i32"], result: "i32" },
        responsibility_get_pid_responsible_for_pid: { parameters: ["i32"], result: "i32" },
        proc_listallpids: { parameters: ["pointer", "i32"], result: "i32" },
        proc_pidinfo: { parameters: ["i32", "i32", "u64", "buffer", "i32"], result: "i32" },
        errnoloc: { name: "__error", parameters: [], result: "pointer" },
      } as const).symbols as unknown as Record<string, Fn>;
    } else {
      libName = "libc.so.6";
      sym = Deno.dlopen(libName, {
        ...common,
        prctl: { parameters: ["i32", "u64", "u64", "u64", "u64"], result: "i32" },
        syscall: { parameters: ["i64", "i64", "i64", "i64", "i64"], result: "i64" },
        close: { parameters: ["i32"], result: "i32" },
        sysconf: { parameters: ["i32"], result: "i64" },
        errnoloc: { name: "__errno_location", parameters: [], result: "pointer" },
      } as const).symbols as unknown as Record<string, Fn>;
    }
  } catch (e) {
    throw new Error(`slot: the run owner could not open the process library (${os === "darwin" ? "libSystem" : "libc.so.6, glibc"}): ${e instanceof Error ? e.message : String(e)}`, { cause: e });
  }
  const errno = () => new Deno.UnsafePointerView(sym.errnoloc() as Deno.PointerObject).getInt32();
  const uid = sym.getuid() as number;
  const enc = new TextEncoder();
  const ptr = (b: ArrayBufferView) => Deno.UnsafePointer.of(b as Uint8Array<ArrayBuffer>)!;
  const cstr = (s: string) => enc.encode(`${s}\0`);
  const linux = os === "linux";
  const ticks = linux ? Number(sym.sysconf(2)) || 100 : 0;
  // A program found on `path` (the child's, as a shell finds it), or the path as given when it names one.
  const find = (prog: string, path: string): string => {
    if (prog.includes("/")) return prog;
    for (const d of path.split(":")) {
      if (!d) continue;
      try { const st = Deno.statSync(`${d}/${prog}`); if (st.isFile && ((st.mode ?? 0) & 0o111) !== 0) return `${d}/${prog}`; } catch { /* not there */ }
    }
    throw new Error(`slot: ${prog}: command not found (PATH ${path})`);
  };
  const darwinRow = (pid: number): PidRow => {
    const info = new Uint8Array(136);
    const { r: n, errno: err } = callErrno(sym.errnoloc, () => sym.proc_pidinfo(pid, 3, 0n, info, 136) as number);
    if (n !== 136) return { pid, errno: err || -1 };
    const dv = new DataView(info.buffer);
    const row: PidRow = { pid, uid: dv.getUint32(20, true), ppid: dv.getUint32(16, true), zombie: dv.getUint32(4, true) === 5,
      start: Number(dv.getBigUint64(120, true)) * 1e6 + Number(dv.getBigUint64(128, true)) };
    return row;
  };
  const withResponsible = (row: PidRow): PidRow => {
    if (row.errno !== undefined || row.uid !== uid || row.zombie) return row;
    const { r, errno: err } = callErrno(sym.errnoloc, () => sym.responsibility_get_pid_responsible_for_pid(row.pid) as number);
    return r > 0 ? { ...row, responsible: r } : { ...row, errno: err || -1 };
  };
  const linuxRow = (pid: number): PidRow => {
    try {
      const text = Deno.readTextFileSync(`/proc/${pid}/stat`);
      // pid (comm) state ppid ...: comm may hold spaces and parentheses, so from the last ")".
      const f = text.slice(text.lastIndexOf(")") + 2).split(" ");
      const row: PidRow = { pid, uid: Deno.statSync(`/proc/${pid}`).uid ?? undefined, zombie: f[0] === "Z" || f[0] === "X", ppid: Number(f[1]), start: Number(f[19]) * 1e6 / ticks };
      // What carries PRONTO_RUN belongs to a run, whoever its parent is (this process, init, or another subreaper: systemd --user,
      // a container's shim). Every live process of this uid is read; one whose environ cannot be is skipped and said.
      if (row.uid === uid && !row.zombie) {
        try { row.marker = /(?:^|\0)PRONTO_RUN=([^\0]*)/.exec(Deno.readTextFileSync(`/proc/${pid}/environ`))?.[1]; } catch { row.unreadable = true; }
      }
      return row;
    } catch (e) {
      return { pid, errno: linuxErrno(e) };
    }
  };
  const readRow = (pid: number) => linux ? linuxRow(pid) : withResponsible(darwinRow(pid));
  const row = (pid: number) => readAgain(() => readRow(pid), TRANSIENT_ERRNO[os]);
  const table = (): PidTable => {
    if (linux) {
      let pids: number[];
      try { pids = [...Deno.readDirSync("/proc")].filter((e) => /^[0-9]+$/.test(e.name)).map((e) => Number(e.name)); } catch (e) { return { os: "linux", uid, listError: `/proc: ${e instanceof Error ? e.message : e}`, rows: [] }; }
      const budget = { left: TABLE_RETRY_MS };
      return { os: "linux", uid, rows: pids.map((p) => readAgain(() => linuxRow(p), TRANSIENT_ERRNO.linux, 3, sleepSync, budget)) };
    }
    let cap = (sym.proc_listallpids(null, 0) as number);
    if (!(cap > 0)) return { os: "darwin", uid, listError: `proc_listallpids sizing returned ${cap} (errno ${errno()})`, rows: [] };
    const budget = { left: TABLE_RETRY_MS };
    for (let tries = 0; tries < 5; tries++) {
      const buf = new Int32Array(cap + 256 + (cap >> 1));
      const got = sym.proc_listallpids(ptr(buf), buf.byteLength) as number;
      if (got <= 0) return { os: "darwin", uid, listError: `proc_listallpids returned ${got} (errno ${errno()})`, rows: [] };
      if (got < buf.length) return { os: "darwin", uid, rows: [...buf.subarray(0, got)].filter((p) => p > 0).map((p) => readAgain(() => withResponsible(darwinRow(p)), TRANSIENT_ERRNO.darwin, 3, sleepSync, budget)) };
      cap = buf.length * 2;
    }
    return { os: "darwin", uid, listError: "the process list kept growing while it was read", rows: [] };
  };
  const SIG: Record<"SIGTERM" | "SIGKILL" | "SIGINT" | "SIGHUP", number> = { SIGHUP: 1, SIGINT: 2, SIGKILL: 9, SIGTERM: 15 };
  const signal = (pid: number, start: number, sig: keyof typeof SIG): string => {
    const now = row(pid);
    if (now.errno === ESRCH) return "gone";
    if (now.errno !== undefined) return `errno ${now.errno} reading it`;
    if (now.start !== start) return "changed";
    if (now.zombie) return "gone";
    if (linux) {
      const { r: fd, errno: openErr } = callErrno(sym.errnoloc, () => sym.syscall(434n, BigInt(pid), 0n, 0n, 0n) as number | bigint);
      if (Number(fd) < 0) return openErr === ESRCH ? "gone" : `pidfd_open: errno ${openErr}`;
      try {
        // The pid may have been another process when the pidfd was opened: its start time is checked once more, through it.
        if (row(pid).start !== start) return "changed";
        const { r, errno: sendErr } = callErrno(sym.errnoloc, () => Number(sym.syscall(424n, BigInt(fd), BigInt(SIG[sig]), 0n, 0n)));
        return r === 0 ? "sent" : sendErr === ESRCH ? "gone" : `pidfd_send_signal: errno ${sendErr}`;
      } finally { sym.close(Number(fd)); }
    }
    try { Deno.kill(pid, sig); return "sent"; } catch (e) { return e instanceof Deno.errors.NotFound ? "gone" : e instanceof Error ? e.message : String(e); }
  };
  const command = exeOf;
  // The pids this module started with posix_spawn, until they are reaped: they are waited for by `exited` and `reap`, never by the
  // reaper below. (Deno.Command children are waited for by Deno from the moment they start.)
  const spawned = new Set<number>();
  const spawn: RealSys["spawn"] = (cmd, env, cwd, opts = {}) => {
    const path = find(cmd[0], env.PATH ?? "");
    const attr = new Uint8Array(512), fa = new Uint8Array(512), sigs = new Uint8Array(128), none = new Uint8Array(128), out = new Int32Array(1);
    const strings = [...cmd, ...Object.entries(env).map(([k, v]) => `${k}=${v}`)];
    const bytes = strings.map(cstr), total = bytes.reduce((n, b) => n + b.length, 0), arena = new Uint8Array(total);
    const base = Deno.UnsafePointer.value(ptr(arena)) as number | bigint;
    const addrs = new BigUint64Array(strings.length + 2);
    let at = 0;
    bytes.forEach((b, i) => { arena.set(b, at); addrs[i] = BigInt(base) + BigInt(at); at += b.length; });
    // argv: the program as the caller named it, then its arguments; envp: the environment; each ends in a null.
    const argc = cmd.length;
    const argv = new BigUint64Array(argc + 1), envp = new BigUint64Array(strings.length - argc + 1);
    for (let i = 0; i < argc; i++) argv[i] = addrs[i];
    for (let i = argc; i < strings.length; i++) envp[i - argc] = addrs[i];
    const check = (what: string, r: number) => { if (r !== 0) throw new Error(`slot: ${what} failed: ${r} (${Deno.build.os})`); };
    check("posix_spawnattr_init", sym.posix_spawnattr_init(attr));
    check("posix_spawn_file_actions_init", sym.posix_spawn_file_actions_init(fa));
    try {
      // The children start with the signals as Deno.Command gave them: SIGPIPE default (Deno ignores it), none blocked.
      sym.sigemptyset(sigs); sym.sigemptyset(none); sym.sigaddset(sigs, 13);
      sym.posix_spawnattr_setsigdefault(attr, sigs); sym.posix_spawnattr_setsigmask(attr, none);
      // POSIX_SPAWN_SETPGROUP 0x2 (a group of its own), SETSIGDEF 0x4, SETSIGMASK 0x8, and on Linux SETSID 0x80.
      check("posix_spawnattr_setflags", sym.posix_spawnattr_setflags(attr, (opts.pgroup ? 0x2 : 0) | 0x4 | 0x8 | (opts.setsid && linux ? 0x80 : 0)));
      if (opts.disclaim !== false && !linux) check("responsibility_spawnattrs_setdisclaim", sym.responsibility_spawnattrs_setdisclaim(attr, 1));
      if (cwd) check(`chdir to ${cwd}`, sym.posix_spawn_file_actions_addchdir_np(fa, cstr(cwd)));
      const r = sym.posix_spawn(out, cstr(path), fa, attr, argv, envp) as number;
      // The strings argv and envp point into are read by the call: kept reachable until it has returned.
      if (Deno.UnsafePointer.of(arena) === null || addrs.length === 0) throw new Error("slot: spawn arena lost");
      if (r !== 0) throw new Error(`slot: could not start ${cmd[0]}: errno ${r}${r === 2 ? " (no such file)" : r === 13 ? " (permission denied)" : r === 8 ? " (exec format error: a script without #!)" : ""}`);
      spawned.add(out[0]);
      return out[0];
    } finally { sym.posix_spawnattr_destroy(attr); sym.posix_spawn_file_actions_destroy(fa); }
  };
  const siginfo = (info: Uint8Array) => {
    const dv = new DataView(info.buffer), code = dv.getInt32(8, true), status = dv.getInt32(linux ? 24 : 20, true);
    // CLD_EXITED 1: its code; killed (2) or dumped (3): its signal, and 128 + it as a shell reports.
    return code === 1 ? { code: status, signal: 0 } : { code: 128 + status, signal: status };
  };
  const exited = async (pid: number) => {
    const info = new Uint8Array(128);
    // 4 WEXITED, 0x20 (macOS) or 0x01000000 (Linux) WNOWAIT.
    for (let i = 0; i < 5; i++) if ((await sym.waitid_nb(1, pid, info, 4 | (linux ? 0x01000000 : 0x20)) as number) === 0) return siginfo(info);
    throw new Error(`slot: waitid on ${pid} failed`);
  };
  const reap = (pid: number) => { sym.waitid(1, pid, new Uint8Array(128), 4 | 1); spawned.delete(pid); };
  // Linux: a subreaper reaps what it adopts, as init does. An orphan of the run that dies is a zombie child of this process
  // until it is waited for, and a zombie still answers kill(pid, 0): a test or a cleanup of the run that probes for its
  // processes that way reads it as alive for the whole run. The zombie children of this process that it did not start itself:
  // not a `spawned` one, whose exit `exited` waits for (the keepers of this and any other run begun in this process), and not a
  // Deno.Command child, which Deno waits for the moment it starts and which so is never a zombie across two reads, 200 ms apart,
  // with an event loop turn between. What is left is an orphan nobody waits for. (/proc/<tid>/children lists what each thread
  // of this process forked or adopted; a kernel without it reaps nothing here, and the run's end does.)
  const zombieChildren = (): number[] => {
    const out: number[] = [];
    try {
      for (const t of Deno.readDirSync("/proc/self/task")) {
        let kids: string;
        try { kids = Deno.readTextFileSync(`/proc/self/task/${t.name}/children`); } catch { continue; }
        for (const w of kids.split(" ")) {
          const pid = Number(w);
          if (!(pid > 0) || spawned.has(pid)) continue;
          try { const text = Deno.readTextFileSync(`/proc/${pid}/stat`); if (text[text.lastIndexOf(")") + 2] === "Z") out.push(pid); } catch { /* gone */ }
        }
      }
    } catch { /* no /proc/self/task */ }
    return out;
  };
  const root: RealSys["root"] = async (cmd, env, cwd, opts = {}) => {
    // Orphans of the run re-parent to this process (Linux), and are found by their PRONTO_RUN while it lives and after it is gone.
    if (linux && sym.prctl(36, 1n, 0n, 0n, 0n) !== 0) throw new Error(`slot: prctl(PR_SET_CHILD_SUBREAPER) failed: errno ${errno()}`);
    // The keeper talks through two files in a folder of its own: it writes `cmd` (the command's pid) and `done`
    // ("<code> <signal>"), and leaves when `release` appears.
    Deno.mkdirSync(runsDir(), { recursive: true, mode: 0o755 });
    const dir = Deno.makeTempDirSync({ dir: runsDir(), prefix: "k-" });
    const pid = spawn([Deno.execPath(), ...keeperArgs(dir, import.meta.url, Deno.pid, row(Deno.pid).start, cmd)], env, cwd, { pgroup: opts.pgroup });
    let seen = new Set<number>();
    const reaper = linux ? setInterval(() => {
      const now = zombieChildren();
      for (const z of now) if (seen.has(z)) reap(z);
      seen = new Set(now);
    }, 200) : undefined;
    const read = (f: string) => { try { return Deno.readTextFileSync(`${dir}/${f}`).trim(); } catch { return undefined; } };
    const poll = async (f: string, ms: number) => {
      for (const end = Date.now() + ms; Date.now() < end;) {
        const v = read(f);
        if (v) return v;
        await sleepMs(20);
      }
      return undefined;
    };
    const gone = async (why: string) => { clearInterval(reaper); Deno.kill(pid, "SIGKILL"); await exited(pid).catch(() => {}); reap(pid); try { Deno.removeSync(dir, { recursive: true }); } catch { /* gone */ } throw new Error(why); };
    const first = await poll("cmd", 60_000);
    if (!(Number(first) > 0)) return await gone(`slot: the keeper of the run did not start its command (said ${JSON.stringify(first ?? "nothing")})`);
    // The keeper ends before it says "done" only if something killed it.
    const done = (async () => {
      for (;;) {
        const v = read("done");
        if (v) { const [code, signal] = v.split(" ").map(Number); return { code, signal }; }
        if (row(pid).errno === ESRCH || row(pid).zombie) throw new Error("slot: the keeper of the run ended before its command did");
        await sleepMs(20);
      }
    })();
    done.catch(() => {});
    return {
      pid, cmd: Number(first), cmdStart: row(Number(first)).start, done,
      end: async () => {
        clearInterval(reaper);
        Deno.writeTextFileSync(`${dir}/release`, "x");
        await exited(pid);
        reap(pid);
        try { Deno.removeSync(dir, { recursive: true }); } catch { /* gone */ }
      },
    };
  };
  realSys = { os, uid, table, signal, command, row, spawn, root, exited, reap };
  return realSys;
}

// PRONTO-3175: mise refuses a worktree's .mise.toml until it is trusted, in the record format of the mise that reads it, and the
// mises a run can reach (the shims flap between versions) disagree on that record. MISE_TRUSTED_CONFIG_PATHS is read the same by
// every mise, so the command a run launches is given the tracked mise config files of its own worktree through it, for that process
// tree. It writes nothing to mise's trust store or config. The rule is narrow on purpose, because a mise config can run code:
//  - only when this slot.ts is itself inside that worktree (real paths), so the repository whose code already runs is the one trusted;
//    a slot.ts shared from another checkout, run in some other repository or worktree (a clone, a nested worktree), adds nothing;
//  - files, never the folder: the files git tracks (index mode 100644 or 100755, so no link) that mise reads as config, so an ignored
//    folder, a link to a file elsewhere or a nested repository gains nothing; a new config must be `git add`ed first;
//  - git is asked without the inherited GIT_* variables and with fsmonitor off, and the top must hold a .git of its own, so neither a
//    variable nor a core.worktree can move the top to a parent; never `/`, $HOME or a folder holding it; a path with ":" is skipped.
// Setting the variable replaces mise's own trusted_config_paths setting for that command (mise reads one or the other), and the user's
// config is not read here: a folder trusted only there is not trusted under a command that was given files. Nothing is set, and
// so nothing hidden, when there is no file to add.
const real = (p: string): string | undefined => { try { return Deno.realPathSync(p); } catch { return undefined; } };
const MISE_CONFIG = /(^|\/)(\.?mise\.toml|\.?mise\.[^/]+\.toml|\.tool-versions|\.config\/mise\.toml|\.config\/mise\/.+\.toml|\.mise\/.+\.toml)$/;
export function worktreeConfigs(cwd: string, self = real(decodeURIComponent(new URL(import.meta.url).pathname)), home = Deno.env.get("HOME")): string[] {
  if (!self || new URL(import.meta.url).protocol !== "file:") return [];
  const env = Object.fromEntries(Object.entries(Deno.env.toObject()).filter(([k]) => !k.startsWith("GIT_")));
  const git = (dir: string, ...args: string[]) => {
    try {
      const o = new Deno.Command("git", { args: ["-C", dir, "-c", "core.fsmonitor=false", ...args], clearEnv: true, env, stdout: "piped", stderr: "null", stdin: "null" }).outputSync();
      return o.code === 0 ? new TextDecoder().decode(o.stdout) : undefined;
    } catch { return undefined; }
  };
  const top = real(git(cwd, "rev-parse", "--show-toplevel")?.replace(/\r?\n$/, "") ?? "");
  if (!top || top === "/" || !real(`${top}/.git`)) return [];
  const h = home ? real(home) : undefined;
  if (h && (top === h || h.startsWith(top + "/"))) return [];
  if (!self.startsWith(top + "/")) return [];
  // The worktree this slot.ts belongs to must be the one it runs in: a checkout of ours inside a foreign repository, run from that
  // repository's folder, is inside its top but is not it.
  if (real(git(self.slice(0, self.lastIndexOf("/")), "rev-parse", "--show-toplevel")?.replace(/\r?\n$/, "") ?? "") !== top) return [];
  const listed = git(top, "ls-files", "-s", "-z", "--full-name", "--", ":/");
  if (!listed) return [];
  const files: string[] = [];
  for (const e of listed.split("\0")) {
    const m = /^(100644|100755) [0-9a-f]+ 0\t(.+)$/s.exec(e);
    if (!m || !MISE_CONFIG.test(m[2])) continue;
    const f = `${top}/${m[2]}`;
    // A plain file reached through no link, whatever the index says of it now: a folder put in its place is no config.
    if (f.includes(":") || real(f) !== f || !Deno.lstatSync(f).isFile) continue;
    files.push(f);
  }
  return files;
}
// The value of MISE_TRUSTED_CONFIG_PATHS with `files` added: what was there kept, in its order, and no file twice.
export function trustedWith(existing: string | undefined, files: string[]): string | undefined {
  const kept = (existing ?? "").split(":").filter(Boolean);
  const have = new Set(kept.map((e) => real(e) ?? e));
  const add = files.filter((f) => !have.has(f));
  return add.length ? [...kept, ...add].join(":") : existing;
}
const withTrust = (env: Record<string, string>, cwd: string): Record<string, string> => {
  const v = trustedWith(env.MISE_TRUSTED_CONFIG_PATHS, worktreeConfigs(cwd));
  return v === env.MISE_TRUSTED_CONFIG_PATHS || v === undefined ? env : { ...env, MISE_TRUSTED_CONFIG_PATHS: v };
};

export type OwnOpts = {
  what?: string;
  // How long the root has, once it is told to stop, before it is killed (ms; 120 s as every wait for a child here).
  grace?: number;
  // How long the members have to end on TERM, before KILL (ms; 5 s).
  termMs?: number;
  // The run is stopped as a signal would stop it, and ends 124, after this long (ms).
  timeoutMs?: number;
  env?: Record<string, string>;
  cwd?: string;
  // A file the root's "<pid> <start>" is written to as soon as it is started.
  rootOut?: string;
  // Called with the root's pid as soon as it is started.
  onSpawn?: (pid: number) => void;
  // How the caller stops its own run orderly (a stack's `down`), in place of the TERM to the root and its members.
  stop?: () => Promise<void>;
  // Set by ownRun once it can be told: `control.stop(code)` ends the run as a signal would (the command and everything it started stopped, the
  // run ending with `code`). For a caller that must stop its command from the inside (the job's memory sampler), and release its claim after.
  control?: { stop?: (code: number) => void };
  // The root in a process group of its own (a signal to this process's group does not reach it).
  pgroup?: boolean;
  sys?: RealSys;
};
export type OwnResult = { code: number; signal: number; rootpid: number; owned: boolean; leftovers: string[]; failed: string[] };
const SIGNUMS: Record<string, number> = { SIGHUP: 1, SIGINT: 2, SIGQUIT: 3, SIGABRT: 6, SIGKILL: 9, SIGSEGV: 11, SIGPIPE: 13, SIGALRM: 14, SIGTERM: 15 };
// The number of a signal Deno names (a child's `status.signal`), 0 for none.
export const sigNumber = (name: string | null | undefined): number => name ? SIGNUMS[name] ?? 1 : 0;
// 130 for INT and TERM (as every listener here has ended), 129 for HUP, 124 for the timeout.
const signalCode = (s: string) => s === "SIGHUP" ? 129 : 130;
// Calls `on` with the signal's name at the first INT, TERM or HUP; returns what removes the listeners.
const onStop = (on: (sig: string) => void) => {
  const handlers = (["SIGINT", "SIGTERM", "SIGHUP"] as const).map((s) => [s, () => on(s)] as const);
  for (const [s, h] of handlers) Deno.addSignalListener(s, h);
  return () => { for (const [s, h] of handlers) Deno.removeSignalListener(s, h); };
};
// A command run as a plain child, as before the owner: inside a live run, the outer owner covers what it starts.
// `env` is the whole environment (clearEnv): Deno overlays one on the parent's otherwise, and a variable ownRun took out of it (STACK_CANCEL_FILE) would reach the command all the same.
export async function runPlain(cmd: string[], opts: OwnOpts, env: Record<string, string>): Promise<OwnResult> {
  const c = new Deno.Command(cmd[0], { args: cmd.slice(1), cwd: opts.cwd, env, clearEnv: true, stdin: "inherit", stdout: "inherit", stderr: "inherit", detached: opts.pgroup }).spawn();
  opts.onSpawn?.(c.pid);
  if (opts.rootOut) Deno.writeTextFileSync(opts.rootOut, `${c.pid}\n`);
  let stopped = 0;
  const handlers = new Map<string, () => void>();
  const stop = async (code: number) => {
    if (stopped) return;
    stopped = code;
    // The grace runs from here, so a stop that never returns still ends in the kill.
    const grace = sleepMs(opts.grace ?? 120_000).then(() => false);
    if (opts.stop) opts.stop().catch(() => {}); else try { c.kill("SIGTERM"); } catch { /* gone */ }
    const gone = await Promise.race([c.status.then(() => true), grace]);
    if (!gone) try { c.kill("SIGKILL"); } catch { /* gone */ }
  };
  for (const s of ["SIGINT", "SIGTERM", "SIGHUP"] as const) { const h = () => { stop(signalCode(s)); }; handlers.set(s, h); Deno.addSignalListener(s, h); }
  if (opts.control) opts.control.stop = (code) => { void stop(code); };
  const timer = opts.timeoutMs ? setTimeout(() => { stop(124); }, opts.timeoutMs) : undefined;
  try {
    const st = await c.status;
    return { code: stopped || st.code, signal: sigNumber(st.signal), rootpid: c.pid, owned: false, leftovers: [], failed: [] };
  } finally {
    clearTimeout(timer);
    for (const [s, h] of handlers) Deno.removeSignalListener(s as Deno.Signal, h);
  }
}
// Runs `cmd` as the root of a run this process owns, and ends it as the design says: on a pass, a failure, a timeout,
// INT, TERM or HUP, TERM the members (the root too, which has its grace to run its own traps), and once the root has
// exited list what is left, TERM, wait, KILL, list again; what survives that fails the run, named. The root's zombie is
// reaped last. A passing root that left processes running still passes: each is said, as "left running by <what>".
export async function ownRun(cmd: string[], opts: OwnOpts = {}): Promise<OwnResult> {
  const what = opts.what ?? defaultWhat(cmd);
  const env = withTrust({ ...Deno.env.toObject(), ...opts.env }, opts.cwd ?? Deno.cwd());
  // The command a claim admitted is never given STACK_CANCEL_FILE (PRONTO-1076): it names the marker of the one claim that may be cancelled, not of what that command starts.
  delete env.STACK_CANCEL_FILE;
  // Off on Linux until it has been run there: the ci of PR 381 broke the cue wrapper's end-to-end cases on it (stdout lost, nested
  // wrappers looping), which could not be reproduced on a Mac. The command runs as a plain child, as it did before the owner.
  // The leak PRONTO-684 is about is macOS's.
  if (Deno.build.os !== "darwin" && !opts.sys) return await runPlain(cmd, opts, env);
  const sys = opts.sys ?? ownSys();
  // The pool and its ledger folder are ours before the ledger is read, even to decide on a plain run.
  await Deno.mkdir(runsDir(), { recursive: true, mode: 0o755 });
  requireOwnDir(pool);
  requireOwnDir(runsDir());
  if (nestedIn(sys.table(), Deno.pid, readRecords())) return await runPlain(cmd, opts, env);
  // From here, before anything is awaited, a signal is this owner's: one that comes before the root exists is acted on once it does.
  let begin: ((code: number) => void) | undefined, early = 0;
  let removeListeners = onStop((s) => { if (begin) begin(signalCode(s)); else early ||= signalCode(s); });
  if (opts.control) opts.control.stop = (code) => { if (begin) begin(code); else early ||= code; };
  let root: Root | undefined, record: RunRecord | undefined, file = "", finished = false, stopCode = 0, pending = "";
  let timer: ReturnType<typeof setTimeout> | undefined, kill: ReturnType<typeof setTimeout> | undefined;
  const failed: string[] = [];
  // The command told `sig` directly, its pid and start time checked: whatever the table says, and whatever became of the keeper.
  const cmdSignal = (sig: "SIGTERM" | "SIGKILL") => {
    if (!root || root.cmdStart === undefined) return;
    const r = sys.signal(root.cmd, root.cmdStart, sig);
    if (!["sent", "gone", "changed"].includes(r)) say(`${what}: the command could not be told ${sig} (${r})`);
  };
  const cmdAlive = () => { const r = root ? sys.row(root.cmd) : undefined; return !!r && r.errno === undefined && r.start === root?.cmdStart && !r.zombie; };
  // The command, then every member, told `sig`, each after its start time is read again; a list that failed is said.
  const tell = (sig: "SIGTERM" | "SIGKILL") => {
    cmdSignal(sig);
    if (!record) return;
    const p = listMembers(sys, record);
    for (const f of p.failed) say(`${what}: ${f}`);
    for (const m of p.members) sys.signal(m.pid, m.start, sig);
  };
  try {
    const me = sys.row(Deno.pid);
    if (me.errno !== undefined || me.start === undefined) throw new Error(`slot: this process could not be read (errno ${me.errno}): a run cannot be owned`);
    const marker = `${Deno.pid}-${me.start}-${++ownedBegun}`;
    const base = { superpid: Deno.pid, superstart: me.start, marker, uid: sys.uid, what, state: "running" as const, run: env.GITHUB_RUN_ID, runner: env.RUNNER_NAME };
    // The record exists before the root does, so a claim the root makes at once finds the run it is inside.
    pending = `${runsDir()}/pending-${marker}`;
    writeRecord(pending, { ...base, rootpid: 0, rootstart: 0 });
    // PRONTO_RUN marks what this run starts, for the Linux members that re-parent to this process.
    root = await sys.root(cmd, { ...env, PRONTO_RUN: marker }, opts.cwd, { pgroup: opts.pgroup });
    const r = sys.row(root.pid);
    if (r.errno !== undefined || r.start === undefined) throw new Error(`slot: the root ${root.pid} could not be read (errno ${r.errno}): the run is not owned`);
    record = { ...base, rootpid: root.pid, rootstart: r.start };
    file = `${runsDir()}/${root.pid}-${r.start}`;
    writeRecord(file, record);
    Deno.removeSync(pending);
    opts.onSpawn?.(root.cmd);
    if (opts.rootOut) Deno.writeTextFileSync(opts.rootOut, `${root.pid} ${r.start} ${root.cmd}\n`);
    const grace = opts.grace ?? 120_000;
    const go = (code: number) => {
      if (stopCode) return;
      stopCode = code;
      // The grace is armed before the stop is called: a stop that never returns still ends in the kill.
      kill = setTimeout(() => tell("SIGKILL"), grace);
      if (opts.stop) opts.stop().catch((e) => say(`${what}: its own stop failed: ${e instanceof Error ? e.message : e}`));
      // As before the owner: the command first, to run its own traps in order (integrate-local.ts, rehearse.ts); its members
      // are stopped once it has exited, or killed with it when its grace has run out.
      else cmdSignal("SIGTERM");
    };
    begin = go;
    if (early) go(early);
    if (opts.timeoutMs) timer = setTimeout(() => go(124), opts.timeoutMs);
    const status = await root.done;
    clearTimeout(timer); clearTimeout(kill);
    // The root still holds its place: what it started is listed now, and only then is it let go.
    const left = await stopMembers(sys, record, opts.termMs ?? 5000);
    failed.push(...left.failed);
    if (left.listed.length) say(`${what}: ${status.code === 0 && !stopCode ? "passed" : "ended"}, and left running by "${what}": ${left.listed.join("; ")}${left.survivors.length ? "" : " (stopped)"}`);
    for (const s of left.survivors) failed.push(`survived TERM and KILL: ${s}`);
    for (const f of failed) say(`${what}: ${f}`);
    finished = true;
    await root.end();
    if (left.survivors.length) writeRecord(file, { ...record, state: "done", left: left.survivors });
    else Deno.removeSync(file);
    return { code: stopCode || (failed.length ? status.code || 1 : status.code), signal: status.signal, rootpid: root.cmd, owned: true, leftovers: left.listed, failed };
  } finally {
    removeListeners();
    clearTimeout(timer); clearTimeout(kill);
    // An error on the way: what the run started is stopped all the same, and the root let go.
    if (root && !finished) {
      // The command is told TERM, given 5 s, and killed, with or without a record, a keeper or a readable table.
      cmdSignal("SIGTERM");
      for (let i = 0; i < 50 && cmdAlive(); i++) await sleepMs(100);
      tell("SIGKILL");
      if (record) await stopMembers(sys, record, 1000).catch(() => {});
      await root.end().catch(() => {});
      if (file) try { Deno.removeSync(file); } catch { /* gone */ }
    }
    if (pending) try { Deno.removeSync(pending); } catch { /* named, or never written */ }
  }
}

// ---- a wedged run (PRONTO-1896: a rehearsal sat 2 h in check-visual, no deadline, release-cron waiting for ever)
// A run is wedged when the CPU time summed over the command and everything it started has not moved for the window
// (STACK_STALL_MINUTES, 10; 0 turns it off). Not a retry and not a longer timeout: the run is stopped and ends 3 (no verdict).
export type CpuSample = { t: number; cpu: number };
export const stalled = (samples: readonly CpuSample[], windowMs: number) => {
  if (!(windowMs > 0) || samples.length < 2) return false;
  const last = samples[samples.length - 1];
  const start = last.t - windowMs;
  // Fewer samples than the window covers: too early to say.
  if (samples[0].t > start) return false;
  const base = samples.filter((s) => s.t <= start).at(-1)!;
  return [base, ...samples.filter((s) => s.t > start)].every((s) => s.cpu === last.cpu);
};
export const stallWindowMs = (v: string | undefined) => {
  const n = v === undefined || v === "" ? 10 : Number(v);
  if (!Number.isFinite(n) || n < 0) throw new Error(`STACK_STALL_MINUTES must be a number of minutes, 0 or more, got ${JSON.stringify(v)}`);
  return n * 60_000;
};
// A process start as ps prints it in the C locale (lstart: "Thu Jan  1 00:01:40 1970"), in ms. Read as UTC whatever the zone: an identity
// is only ever compared with another read of the same kind, here and in `stopTree`.
export const lstartMs = (t: string) => Date.parse(`${t.trim()} UTC`) || 0;
// One `ps -A -o pid=,ppid=,time=,lstart=,command=` read as rows (a line that is not one is skipped).
export type PsRow = { pid: number; ppid: number; cmd: string; cpu: number; start: number };
export const parsePs = (text: string): PsRow[] => text.split("\n").flatMap((l) => {
  const m = /^\s*(\d+)\s+(\d+)\s+(\S+)\s+(\w{3}\s+\w{3}\s+\d+\s+[\d:]+\s+\d{4})\s+(.*)$/.exec(l);
  return m ? [{ pid: Number(m[1]), ppid: Number(m[2]), cpu: cpuSeconds(m[3]), start: lstartMs(m[4]), cmd: m[5] }] : [];
});
// A process and when it started, read together in one sample: what a later signal is checked against.
export type Identity = { pid: number; start: number };
// What a wedge is read from: the CPU of the drivers under `tops`, not of the stack they test. The integrate's tree holds
// process-compose and its postgres, caddy and standins, which tick whatever the drivers do (PRONTO-1896: check-visual's deno and its
// chrome sat at 0% for 2 h beside a stack that never stopped using CPU). So the CPU is summed over `tops` and their descendants
// but those under a process-compose, except the browsers there: a scenario run by the stack drives its browser from inside it, and a
// browser at work is the run's progress (#1988: fun-fights, 10 min of browser, was called wedged). `members` is the whole tree with the
// start times of this very read, what is told TERM on a stall.
export const isBrowser = (cmd: string) => /chrom(e|ium)|headless[_-]shell|firefox|webkit/i.test(cmd.split(" --")[0]);
export const driverCpu = (rows: readonly PsRow[], tops: readonly number[]): { cpu: number; members: Identity[] } => {
  const tree = new Set([...tops, ...descendants(rows, tops)]);
  const pc = rows.filter((r) => tree.has(r.pid) && /(^|\/)process-compose(\s|$)/.test(r.cmd)).map((r) => r.pid);
  const stack = new Set([...pc, ...descendants(rows, pc)]);
  const inTree = rows.filter((r) => tree.has(r.pid));
  return { cpu: inTree.filter((r) => !stack.has(r.pid) || isBrowser(r.cmd)).reduce((n, r) => n + r.cpu, 0),
    members: inTree.map((r) => ({ pid: r.pid, start: r.start })).sort((a, b) => a.pid - b.pid) };
};
// The members of an earlier sample that are still the same processes in `rows`: same pid and the same start time.
export const stillThere = (rows: readonly PsRow[], members: readonly Identity[]) =>
  members.filter((m) => m.start > 0 && rows.some((r) => r.pid === m.pid && r.start === m.start));
// The watch ends only when the root is gone, nothing it started is left to stop, and the output relays are closed: a descendant
// that holds a pipe open keeps the run waiting after its root exits, and is still stopped.
export const watchDone = (rootGone: boolean, relaysOpen: boolean) => rootGone && !relaysOpen;
// How a wedged or unreadable run is stopped: through the child handle (its own kill, which needs no ps), plus each member whose start
// time was read (a member read as 0 has no identity to check, so is never signalled); and it ends 3, no verdict, whatever ps says.
// Whether the watched root is still the process that was spawned: not once it has been waited for (`rootDone`: its pid may be another
// job's now), and not when its pid carries another start time than the one first sampled (`rootStart`, 0 until sampled).
export const rootAlive = (rows: readonly PsRow[], root: number, rootStart: number, rootDone: boolean) =>
  !rootDone && rows.some((r) => r.pid === root && (rootStart === 0 || r.start === rootStart));
// A run's exit code once the watchdog has fired: 3, no verdict, whatever the child said (it may handle TERM and exit 0 or 143).
export const runCode = (wedged: boolean, code: number) => wedged ? 3 : code;
export const wedgeStop = (members: readonly Identity[]) => ({ child: true, code: 3, members: members.filter((m) => m.start > 0) });
const lstartOf = async (pid: number) => {
  const r = await new Deno.Command("ps", { args: ["-o", "lstart=", "-p", String(pid)], env: { LC_ALL: "C" }, stdout: "piped", stderr: "null" }).output().catch(() => undefined);
  return r?.success ? lstartMs(new TextDecoder().decode(r.stdout)) : 0;
};
// Stops processes by the identity read at sampling time: each told TERM only while its pid still has that start time (checked
// just before the signal), given `termMs`, then each survivor of the same identity told KILL. Returns who survived TERM.
// A pid reused by another process is never signalled; no start time is looked up for an old pid except to compare it.
export const stopTree = async (members: readonly Identity[], termMs = 5000): Promise<Identity[]> => {
  const same = async (m: Identity) => m.start > 0 && await lstartOf(m.pid) === m.start;
  const live = async () => { const out: Identity[] = []; for (const m of members) if (await same(m)) out.push(m); return out; };
  for (const m of members) if (await same(m)) try { Deno.kill(m.pid, "SIGTERM"); } catch { /* gone */ }
  for (let end = Date.now() + termMs; Date.now() < end && (await live()).length; ) await sleepMs(200);
  const left: Identity[] = [];
  for (const m of members) if (await same(m)) { left.push(m); try { Deno.kill(m.pid, "SIGKILL"); } catch { /* gone */ } }
  return left;
};
// Watches the process `root` every `pollMs`; calls `on` once, with the identities of what it started as of the last good sample
// (kept across failed reads, and across the root's exit: its descendants are followed by identity) and why, when the window passes
// without driver CPU (driverCpu), or when the process table cannot be read `maxFails` times in a row (inconclusive, with its cause;
// the caller ends the run 3 all the same, `wedgeStop`). Ends when `watchDone`: the root and what it started gone and no relay open
// (`relaysOpen`); `rootDone` says the root has been waited for. Returns what stops it.
export const watchStall = (root: number, windowMs: number, on: (members: Identity[], why: string) => void, relaysOpen: () => boolean = () => false,
  rootDone: () => boolean = () => false, pollMs = 30_000, maxFails = 5): (() => void) => {
  if (!(windowMs > 0)) return () => {};
  const samples: CpuSample[] = [];
  let busy = false, fails = 0, known: Identity[] = [], rootStart = 0;
  const timer = setInterval(async () => {
    if (busy) return;
    busy = true;
    let why = "", done = false;
    try {
      const r = await new Deno.Command("ps", { args: ["-A", "-o", "pid=,ppid=,time=,lstart=,command="], env: { LC_ALL: "C" }, stdout: "piped", stderr: "null" }).output();
      if (!r.success) throw new Error(`ps ended ${r.code}`);
      const rows = parsePs(new TextDecoder().decode(r.stdout));
      if (!rows.length) throw new Error("ps listed no process");
      fails = 0;
      // The root is the spawned child for its lifetime only: once it has been waited for, or its pid shows another start time, that
      // pid is never followed (it may be another job's); what it started is followed by the identities sampled before.
      if (rootStart === 0 && !rootDone()) rootStart = rows.find((x) => x.pid === root)?.start ?? 0;
      const rootHere = rootAlive(rows, root, rootStart, rootDone());
      const tops = [...(rootHere ? [root] : []), ...stillThere(rows, known).map((m) => m.pid)];
      // Nothing known is left but a relay is still open: whoever holds it was never sampled (the root exited between two polls), and
      // it shows no CPU; the window of flat samples ends in the same stop as any other wedge.
      const open = !tops.length && relaysOpen();
      if (!tops.length && !open) { samples.length = 0; done = watchDone(true, false); }
      else {
        const { cpu, members } = tops.length ? driverCpu(rows, tops) : { cpu: 0, members: [] as Identity[] };
        known = members;
        const now = Date.now();
        samples.push({ t: now, cpu });
        while (samples.length > 2 && samples[1].t <= now - windowMs) samples.shift();
        if (stalled(samples, windowMs)) why = `wedged: no CPU for ${Math.round(windowMs / 6000) / 10} min${open ? " (an output pipe is still held open by what the run started)" : ""}`;
      }
    } catch (e) {
      if (++fails >= maxFails) why = `inconclusive: the process table could not be read ${fails} times in a row (${e instanceof Error ? e.message : e}); no verdict`;
    } finally { busy = false; }
    if (done || why) clearInterval(timer);
    if (why) { say(why); on(known, why); }
  }, pollMs);
  Deno.unrefTimer(timer);
  return () => clearInterval(timer);
};

// ---- the owner's verbs: own, detach, member, leftovers
const splitArgs = (args: string[]) => {
  const at = args.indexOf("--");
  const flags = args.slice(0, at < 0 ? args.length : at);
  return { cmd: at < 0 ? [] : args.slice(at + 1), flag: (n: string) => flags.includes(n) ? flags[flags.indexOf(n) + 1] : undefined };
};
const seconds = (v: string | undefined) => v === undefined ? undefined : Number(v) * 1000;
// Runs one verb and ends the process; a failure of the owner's own (a library, a list) says its cause and ends 1.
export async function ownerVerb(verb: string, args: string[]): Promise<never> {
  const { cmd, flag } = splitArgs(args);
  try {
    if (verb === "own") {
      const refusal = ownRefusal(Deno.build.os);
      if (refusal) { console.error(refusal); Deno.exit(1); }
      if (!cmd.length) { console.error("usage: deno run -A tests/slot.ts own [--what <label>] [--grace <s>] [--timeout <s>] [--root-out <file>] -- <command...>"); Deno.exit(2); }
      const grace = seconds(flag("--grace")), timeoutMs = seconds(flag("--timeout"));
      if ((grace !== undefined && !(grace >= 0)) || (timeoutMs !== undefined && !(timeoutMs > 0))) { console.error("slot own: --grace and --timeout are seconds"); Deno.exit(2); }
      Deno.exit((await ownRun(cmd, { what: flag("--what"), grace, timeoutMs, rootOut: flag("--root-out") })).code);
    }
    if (verb === "detach") {
      // A disclaimed spawn that joins no run (colima's VM outlives the run that started it): its responsible pid is itself, so no owner takes it for a member.
      const what = flag("--what");
      if (!cmd.length || !what) { console.error('usage: deno run -A tests/slot.ts detach --what "<label>" -- <command...>'); Deno.exit(2); }
      const sys = ownSys();
      const pid = sys.spawn(cmd, Deno.env.toObject(), undefined, { disclaim: true, setsid: true });
      say(`detached "${what}": pid ${pid}, in no run`);
      const forward = (s: Deno.Signal) => () => { try { Deno.kill(pid, s); } catch { /* gone */ } };
      for (const s of ["SIGINT", "SIGTERM", "SIGHUP"] as const) Deno.addSignalListener(s, forward(s));
      const st = await sys.exited(pid);
      sys.reap(pid);
      Deno.exit(st.code);
    }
    if (verb === "member") {
      const [root, pid] = [Number(args[0]), Number(args[1])];
      if (!(root > 0) || !(pid > 0)) { console.error("usage: deno run -A tests/slot.ts member <root pid> <pid>"); Deno.exit(2); }
      const t = ownSys().table();
      if (t.listError) { console.error(`slot member: ${t.listError}`); Deno.exit(2); }
      const row = t.rows.find((r) => r.pid === pid);
      if (!row || row.errno !== undefined) Deno.exit(1);
      if (t.os === "darwin") Deno.exit(pid !== root && row.responsible === root ? 0 : 1);
      const rec = readRecords().find((r) => r.rootpid === root);
      Deno.exit(rec && descendants(t.rows, [rec.rootpid]).has(pid) && pid !== root ? 0 : 1);
    }
    if (verb === "leftovers") {
      // Reports what runs whose supervisor is gone left behind; it exits 0 whatever it finds (it does not yet fail a gate).
      const sys = ownSys(), t = sys.table(), dead = reapDead(readRecords(), t);
      let n = 0;
      for (const { run, plan } of dead) {
        for (const m of plan.members) { n++; console.log(`leftover of run ${run.rootpid}-${run.rootstart} "${run.what}" (supervisor ${run.superpid} gone): ${name(sys, m)}`); }
        for (const f of plan.failed) console.log(`run ${run.rootpid}-${run.rootstart} "${run.what}": ${f}`);
      }
      if (t.listError) console.log(`the process list could not be read: ${t.listError}`);
      say(`${n} leftover process(es) of ${dead.length} dead run(s)`);
      Deno.exit(0);
    }
  } catch (e) {
    console.error(e instanceof Error ? e.message : String(e));
    Deno.exit(1);
  }
  Deno.exit(2);
}


// Prep has no STACK_JOB. Check the process tree as well as the holder hints
// inherited by daemons, always against live records in this pool.
async function enclosingClaim(lineage: number[], job: boolean) {
  const above = [...lineage.slice(1), Number(Deno.env.get("STACK_JOB") ?? 0), job && asked ? await holder(`slot-${asked}`) : 0];
  const live: number[] = [];
  let insideCue = false;
  for await (const e of Deno.readDir(pool)) {
    const h = /^(?:slot|job)-[0-9]+$/.test(e.name) ? await holder(e.name) : 0;
    if (h > 0 && above.includes(h) && await alive(h)) {
      live.push(h);
      if ((await weighs(e.name, h)).cue) insideCue = true;
    }
  }
  return { parent: nestedUnder(live, above), live, insideCue };
}

// A queued claim checks for cancellation itself, so its finally removes the
// ticket. While running, stop through the same owner that handles signals.
let launcherGone: (() => boolean) | undefined;
async function runVerb(cmd: string[], opts: OwnOpts = {}) {
  if (!launcherGone) return await ownRun(cmd, opts);
  const control: NonNullable<OwnOpts["control"]> = opts.control ?? {};
  const timer = setInterval(() => {
    if (launcherGone?.()) control.stop?.(130);
  }, 250);
  try { return await ownRun(cmd, { ...opts, control, sys: ownSys() }); }
  finally { clearInterval(timer); }
}

// The launcher can die without signalling the intervening mise and Nu
// processes. Follow its identity, not our immediate parent or a PID alone.
if (import.meta.main && Deno.args.at(0) === "--sayt") {
  Deno.args.shift();
  // @local selects this rule, not the checkout's generate and build.
  if (Deno.args[1] === "integrate@local") {
    Deno.env.delete("SAYT_CLI_PLATFORM");
    Deno.env.delete("SAYT_PLATFORM");
  }
  // The CUE wrapper passes awk's fractional core estimate back to slot.ts.
  // A decimal comma (pt_BR) would make that reservation invalid.
  Deno.env.set(Deno.env.get("LC_ALL") ? "LC_ALL" : "LC_NUMERIC", "C");
  const chain = await ancestry(Deno.pid, true);
  const sys = ownSys();
  // Linux comm is truncated to 15 bytes. Read the executable instead.
  const pid = chain.find((p) => /^sayt-(?:macos|linux)-[\w-]+$/.test(
    sys.os === "linux" ? exeName(Deno.readLinkSync(`/proc/${p}/exe`)) : sys.command(p)));
  if (!pid) throw new Error("slot: Sayt launcher not found");
  const start = sys.row(pid).start;
  if (start === undefined) throw new Error("slot: Sayt launcher disappeared");
  launcherGone = () => keeperDecision(sys.row(pid), start) === "exit";
  if (Deno.args[0] === "--weight") {
    await Deno.mkdir(pool, { recursive: true, mode: 0o755 });
    requireOwnDir(pool);
    if ((await enclosingClaim(chain, true)).parent) {
      Deno.exit((await runVerb(Deno.args.slice(Deno.args.indexOf("--") + 1))).code);
    }
  }
}

if (import.meta.main && ["--weight", "--what", "--mem", "--mem-claim", "--cores-claim", "--wait-out", "--mem-learn", "--cores-learn"].includes(Deno.args[0] ?? "")) {
  // A job: its weight claimed (--mem: cue memory and --cores-claim cores from the cue budget instead), no stack, the command run where it is.
  const split = Deno.args.indexOf("--");
  const opts = Deno.args.slice(0, split < 0 ? Deno.args.length : split);
  const cmd = split < 0 ? [] : Deno.args.slice(split + 1);
  warnPool();
  const opt = (name: string) => opts[opts.indexOf(name) + 1];
  // A number as a wrapper's awk wrote it: under a decimal-comma locale (pt_BR) `printf "%.1f"` says "20,0", which is 20.
  const num = (s: string | undefined) => Number(s?.replace(/^(\d+),(\d+)$/, "$1.$2"));
  // --mem-claim is --mem by its other name (the claim, in GB; either makes the job a cue claim).
  const mem = opts.includes("--mem-claim") ? num(opt("--mem-claim")) : opts.includes("--mem") ? num(opt("--mem")) : 0;
  const cores = opts.includes("--cores-claim") ? num(opt("--cores-claim")) : 0;
  const waitOut = opts.includes("--wait-out") ? opt("--wait-out") : undefined;
  const learn = opts.includes("--mem-learn") ? opt("--mem-learn") : undefined;
  const coresLearn = opts.includes("--cores-learn") ? opt("--cores-learn") : undefined;
  // Without --weight: STACK_WEIGHT, else a --mem job weighs no cores (the wrappers from before it did not name one).
  const weight = num(opts.includes("--weight") ? opt("--weight") : Deno.env.get("STACK_WEIGHT") ?? String(mem > 0 ? 0 : weights.stack));
  if (!cmd.length || !(mem >= 0) || !(cores >= 0) || !(weight > 0 || (weight === 0 && mem > 0))) {
    console.error('usage: deno run -A tests/slot.ts --weight <n> [--mem <GB>] [--cores-claim <n>] [--wait-out <file>] [--mem-learn <file>] --what "<label>" -- <command...>');
    Deno.exit(2);
  }
  const refused = stackVerbRefusal(cmd, Deno.env.toObject());
  if (refused) { console.error(refused); Deno.exit(2); }
  const what = opts.includes("--what") ? opt("--what") : defaultWhat(cmd);
  // Before the command runs (waiting in the line) a signal only gives the claim back; once it runs, its owner (ownRun) ends it.
  let slot: Slot | undefined, owned = false;
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] as const) {
    Deno.addSignalListener(signal, () => {
      if (owned) return;
      slot?.release();
      Deno.exit(signal === "SIGHUP" ? 129 : 130);
    });
  }
  // A heavy run's peak resident size over its whole tree and the machine's lowest free memory while it ran (PRONTO-1752).
  const heavy = weight >= memMinWeight();
  let treePeak = 0, lowestFree: number | null = null;
  const series: { t: number; cpu: number }[] = [];
  let peak = 0, cpu = 0, wall = 0, waited = 0, status: { success: boolean; code: number; signal: string | null };
  let claimMem = mem;
  for (let attempt = 1; ; attempt++) {
    slot = await orGiveUp(() => claim(Deno.pid, what, weight, true, true, claimMem, cores));
    // The seconds from its ticket to its admission, over every attempt, for the wrapper's log.
    waited += (slot.admitted - slot.queued) / 1000;
    if (waitOut) await Deno.writeTextFile(waitOut, `${Math.round(waited)}\n`).catch(() => {});
    const held = slot;
    // What it holds, every second, for its peak: the next run's --mem and a watchdog kill's verdict; and the
    // CPU seconds it has used, for the cores it keeps busy.
    let running = true, spawned = 0, childPid = 0;
    // A cue claim's record also says what it holds if that is more than it claimed, so the budget counts it at its real size.
    const record = `${held.dir}/weight`;
    const claimedMem = claimMem;
    let written = claimedMem;
    // The sampler keeps the reservation true to what the command holds. Only a record that is gone once the run is over (confirmed teardown)
    // says it was released; any other failure (a full disk, a permission, a record gone while the command runs) leaves a smaller claim
    // visible while the command occupies more, so others would be admitted against memory it holds: it is the job's failure. The command
    // is stopped (control.stop) and its claim given back only after that (ownRun waits for what it started).
    let samplerError: Error | undefined;
    const control: { stop?: (code: number) => void } = {};
    const sampleFailed = (e: unknown) => {
      if (samplerError) return;
      samplerError = e instanceof Error ? e : new Error(String(e));
      console.error(`slot: ${what}: its memory reservation could not be kept true (${samplerError.message}): the command is stopped and its claim given back after it`);
      control.stop?.(125);
    };
    const sample = async () => {
      const r = await residentOf(childPid);
      if (!running) return;
      peak = Math.max(peak, r.gb); cpu = Math.max(cpu, r.cpu);
      if (coresLearn) series.push({ t: (Date.now() - spawned) / 1000, cpu });
      if (heavy) {
        treePeak = Math.max(treePeak, await treeResidentGB(childPid));
        const level = await freeMemoryPct();
        if (level !== null) lowestFree = lowestFree === null ? level : Math.min(lowestFree, level);
      }
      const want = recordMem(claimedMem, r.gb);
      if (claimedMem > 0 && want !== written) {
        try {
          const text = await Deno.readTextFile(record);
          if (text.includes(" mem=")) {
            await Deno.writeTextFile(`${record}.${Deno.pid}`, text.replace(/ mem=[0-9.]+/, ` mem=${want}`));
            if (running) { await Deno.rename(`${record}.${Deno.pid}`, record); written = want; } else await Deno.remove(`${record}.${Deno.pid}`);
          }
        } catch (e) {
          if (e instanceof Deno.errors.NotFound && !running) return;
          throw e;
        }
      }
    };
    // At most one sample at a time (oneAtATime): a tick that finds the last one still writing is skipped. Two overlapping samples that both saw a
    // changed reservation would write the same temp file, and the rename of the second would find it gone: a failure that is not one. The claim
    // is given back only after the one in flight (`samples.idle()` below), and a genuine write failure stays the job's.
    const samples = oneAtATime(sample, sampleFailed);
    const tick = samples.tick;
    let sampler: ReturnType<typeof setInterval> | undefined;
    // The command runs as the root of a run this process owns: when it ends, so does everything it started. Its
    // weight is given back only once none of it is running (ownRun waits for that, and KILLs what ignores TERM).
    cpu = 0;
    series.length = 0;
    series.push({ t: 0, cpu: 0 });
    owned = true;
    const ran = await runVerb(cmd, {
      what, env: { ...slot?.env, STACK_JOB: String(Deno.pid) }, control,
      // CI's hour starts at admission, not while waiting behind a release.
      timeoutMs: launcherGone ? Number(Deno.env.get("STACK_JOB_TIMEOUT_MS")) : undefined,
      grace: launcherGone ? 60_000 : undefined,
      onSpawn: (pid) => {
        childPid = pid;
        // The process the claim runs, for a holder that outlives it (a stuck claim holds no memory after a minute).
        Deno.writeTextFileSync(`${held.dir}/child`, String(pid));
        // From its spawn: the wait for the lock and the cores is not its time.
        spawned = Date.now();
        sampler = learn || coresLearn || mem > 0 || heavy ? (tick(), setInterval(tick, 1000)) : undefined;
      },
    }).finally(async () => {
      running = false;
      wall = (Date.now() - spawned) / 1000;
      clearInterval(sampler);
      await samples.idle();
      held.release();
      slot = undefined;
      owned = false;
    });
    status = { success: ran.code === 0, code: ran.code, signal: ran.signal === 9 ? "SIGKILL" : null };
    // A sampler that failed fails the job, whatever the command's own end: its reservation was not true while it ran.
    if (samplerError) status = { success: false, code: 125, signal: null };
    // A signal to this process ended the run (ownRun's 130, 129 or 124): the claim is given back above, and the code is the run's.
    const again = retryClaim(attempt, claimMem, status.signal, attempt === 1 && status.signal === "SIGKILL" ? killedFor(ran.rootpid) : "", peak);
    if (again !== null) {
      claimMem = again;
      say(`${what}: the memory watchdog killed it for the machine's memory (pressure or the cues' total) at ${round(peak)} GB; in line again`);
      continue;
    }
    break;
  }
  // A heavy run's peak, for the next claim of the same label: a run that failed only raises it.
  if (heavy && treePeak > 0) {
    const file = await peakFile(what);
    const prior = status.success ? 0 : await learnedPeak(what);
    await Deno.mkdir(file.replace(/\/[^/]*$/, ""), { recursive: true }).catch(() => {});
    await Deno.writeTextFile(file, `${round(Math.max(treePeak, prior))} ${what}\n`).catch(() => {});
  }
  // A run killed while the machine was out of memory gave no verdict: said so, with the no-verdict exit, so
  // release-cron names the cause (a process it started was probably killed by the kernel, as Studio's helm was).
  const starved = heavy && starvedRun(lowestFree, status.code, status.signal, Number(Deno.env.get("STACK_STARVED_PCT") ?? 5));
  if (starved) console.error(`slot: ${what}: no verdict: memory (the machine fell to ${lowestFree}% free while it ran; a process it started was likely killed by the kernel)`);
  // Its peak, for the next run's claim. A run that failed or was killed may have stopped before its
  // peak (a missing file, a bad flag): its peak only raises what was learned. One that ended before
  // a sample held next to nothing: learned as such, so it runs outside the lock.
  if (learn) {
    if (!(peak > 0)) peak = 0.05;
    const before = status.success ? 0 : Number((await Deno.readTextFile(learn).catch(() => "")).split(" ")[0]) || 0;
    if (learn.includes("/")) await Deno.mkdir(learn.replace(/\/[^/]*$/, ""), { recursive: true }).catch(() => {});
    await Deno.writeTextFile(learn, `${round(Math.max(peak, before))} ${what}\n`).catch(() => {});
  }
  // The cores it kept busy at its busiest (a 10 s average's peak, capped at GOMAXPROCS), for the next run's --weight: only from a run of 5 s or more (a
  // shorter one measures its start), and a run that failed only raises it, as the peak is.
  // A wrapper with nowhere to learn passes /dev/null (pronto's cue, its cache unwritable): nothing is learned.
  if (coresLearn && !coresLearn.startsWith("/dev/null") && wall >= 5 && cpu > 0) {
    // Only a first measurement has nothing before it; a file that cannot be read or written fails the run, so a
    // success means the next run's weight was saved.
    const prior = status.success ? "" : await Deno.readTextFile(coresLearn).catch((e) => { if (e instanceof Deno.errors.NotFound) return ""; throw e; });
    const before = Number(prior.trim()) || 0;
    try {
      // A bare filename has no folder to make (mkdir of it would make a directory of that name).
      const dir = coresLearn.includes("/") ? coresLearn.replace(/\/[^/]*$/, "") : "";
      if (dir) await Deno.mkdir(dir, { recursive: true });
      await Deno.writeTextFile(coresLearn, `${coresLearned(peakCores(series), cpu / wall, before, cueGomax())}\n`);
    } catch (e) {
      console.error(`slot: the measured weight was not saved to ${coresLearn}: ${(e as Error).message}`);
      Deno.exit(status.code || 1);
    }
  }
  Deno.exit(starved ? 3 : status.code);
}

// The stack form of a launch: `./saytw launch@local` (the forks' runtime, which has integrate-local.ts) or `./saytw launch@host`
// (an upstream runtime, which has none: PRONTO-1768, where it ran under the claim as any command and failed in its copy). Both
// are this file's own stack, as `launch`: what `args` of the main below is made from.
export const launchArgs = (argv: string[]): string[] =>
  /(^|\/)saytw$/.test(argv[0] ?? "") && (argv[1] === "launch@local" || argv[1] === "launch@host") ? ["launch", ...argv.slice(2)] : argv;
// What `launch@host` gives its stack beyond `prepare`'s record: the app's own host profile (`mise env` under MISE_ENV=host, as
// `./saytw launch@host` loads it: an app's secrets live there, and the stack started here is not run under mise). PATH and
// MISE_* are the stack's own, and the slot's variables (its ports) stay the slot's: only what the slot does not set is added.
export const hostProfile = (json: string, slotEnv: Record<string, string>): Record<string, string> =>
  Object.fromEntries(Object.entries(JSON.parse(json) as Record<string, string>).filter(([k, v]) => typeof v === "string" && k !== "PATH" && !k.startsWith("MISE_") && !(k in slotEnv)));
// `process-compose process list -o json`, read as the generated host launch reads it for SAYT_LAUNCH_ONCE=1: "ready" when every process
// runs and is ready (a running one with no probe counts) or is done (Completed with exit code 0, Disabled, Skipped), "error" when one
// failed (process-compose reports a process that exited non-zero as Completed, its dependents Skipped), else "wait".
export const stackReady = (json: string): "ready" | "error" | "wait" => {
  const all = JSON.parse(json) as { status?: string; is_ready?: string; exit_code?: number }[];
  if (!Array.isArray(all) || all.length === 0) return "wait";
  if (all.some((p) => p.status === "Error" || (p.status === "Completed" && p.exit_code !== 0))) return "error";
  return all.every((p) => (p.status === "Running" && (p.is_ready === "Ready" || p.is_ready === "-")) || ["Completed", "Disabled", "Skipped"].includes(p.status ?? "")) ? "ready" : "wait";
};
const hostProfileOf = async (slot: Slot): Promise<Record<string, string>> => {
  const { code, stdout, stderr } = await new Deno.Command("sh", { args: ["-c", "exec mise env --json"], cwd: slot.dir, env: { ...slot.env, MISE_ENV: "host", PATH: misePath() }, stdout: "piped", stderr: "piped" }).output();
  if (code) throw new Error(`the app's host profile (mise env under MISE_ENV=host) failed:\n${new TextDecoder().decode(stderr)}`);
  return hostProfile(new TextDecoder().decode(stdout), slot.env);
};
if (import.meta.main) {
  if (!Deno.args.length) { console.error("usage: deno run -A tests/slot.ts launch [--watch] | <command...> | status | renew [n|pid] | sweep-browsers | own | detach | member | leftovers | --weight <n> --what <label> -- <command...>"); Deno.exit(2); }
  if (["own", "detach", "member", "leftovers"].includes(Deno.args[0])) await ownerVerb(Deno.args[0], Deno.args.slice(1));
  if (Deno.args[0] === "sweep-browsers") {
    const swept = await sweepBrowsers();
    say(`${swept.length} orphaned browser(s) swept`);
    Deno.exit(0);
  }
  if (Deno.args[0] === "status" || Deno.args[0] === "renew") {
    warnPool();
    // renew writes deadlines into the pool: only into one that is ours (PRONTO-762), as claim checks.
    if (Deno.args[0] === "renew") requireOwnDir(pool);
    const asked = Deno.args[1] === undefined ? 0 : Number(Deno.args[1]);
    let found = 0;
    const names: string[] = [];
    try { for (const e of Deno.readDirSync(pool)) if (/^(slot|job)-[0-9]+$/.test(e.name)) names.push(e.name); } catch { /* no pool */ }
    if (Deno.args[0] === "status") {
      const f = await foreignHold();
      if (f) console.log(`release hold from ${Deno.env.get("STACK_HOLD_POOLS") || Deno.env.get("STACK_HOLD_POOL")}: pid ${f.pid} ${f.what}`);
    }
    for (const name of names.sort((a, b) => Number(a.split("-")[1]) - Number(b.split("-")[1]))) {
      let pid: number;
      try { pid = await holder(name); } catch (err) { console.log(`${name}: ${(err as Error).message}`); continue; }
      if (!await alive(pid)) continue;
      const owner = (await Deno.readTextFile(`${pool}/${name}/owner`).catch(() => "")).trim();
      const deadline = Number(await Deno.readTextFile(`${pool}/${name}/deadline`).catch(() => "0"));
      if (Deno.args[0] === "status") {
        const w = await weighs(name, pid);
        console.log(`${name} pid ${pid} ${owner}${w.mem > 0 ? ` mem ${round(w.mem)} GB cores ${round(w.cores)}` : ""}${deadline ? ` deadline ${brt(deadline)}` : ""}`);
        continue;
      }
      if (!deadline || (asked && asked !== pid && `slot-${asked}` !== name)) continue;
      const next = deadlineOf("launch", Date.now(), launchTtl());
      if (!next) { say(`${name}: STACK_LAUNCH_TTL is 0, no deadline to push`); continue; }
      await Deno.writeTextFile(`${pool}/${name}/deadline`, String(next));
      say(`${name} (pid ${pid}) renewed to ${brt(next)}`);
      found++;
    }
    if (Deno.args[0] === "renew" && !found) { console.error("no live launch with a deadline" + (asked ? ` for ${asked}` : "")); Deno.exit(1); }
    Deno.exit(0);
  }
  warnPool();
  const args = launchArgs(Deno.args);
  // integrate@host: generate and build here, as its own --generate would, then its suites in the slot's
  // copy (`integrating`): a generate there would write the literal ports back.
  const isSaytw = /(^|\/)saytw$/.test(Deno.args[0]);
  const gated = isSaytw && Deno.args[1] === "integrate@local";
  const hostGate = isSaytw && (Deno.args[1] === "integrate@host" || gated);
  const gateSteps = gated ? gate(app) : undefined;
  if (gateSteps && !await gateSteps.secrets()) { console.error("integrate@local: check-secrets failed: the secrets the app's release reads are not all in place"); Deno.exit(1); }
  // Under a claim of its own (a job: no stack, no ports), so the build takes its weight from the budget
  // like any heavy work; the stack's slot is claimed after, once generate has written its definition.
  if (args !== Deno.args || hostGate) {
    const prep = await orGiveUp(() => claim(Deno.pid, `generate and build for ${defaultWhat(args)}`, weights.stack, true, true));
    let code = 0;
    try {
      for (const verb of ["generate", "build"]) {
        say(`${verb}, in the checkout, as ${hostGate ? "integrate@host" : Deno.args[1] === "launch@host" ? "launch@host" : "launch@local"} does before its stack`);
        code = (await runVerb(["./saytw", verb], { cwd: app })).code;
        if (code) break;
      }
    } finally { prep.release(); }
    if (code) Deno.exit(code);
  }
  // The tree as it is when its stack starts: generate and build have written what they write.
  const before = gateSteps?.mode === "all" ? await gateSteps.key() : "";
  const slot = await orGiveUp(() => claim(Deno.pid, defaultWhat(args), Number(Deno.env.get("STACK_WEIGHT") ?? commandWeight(args, Deno.env.toObject()))));
  let stopping: (() => Promise<void>) | undefined;
  // Where the command was run from: the owner dir an expiry names (the cwd, not the slot's copy).
  const checkout = Deno.cwd();
  // Once its command runs, its owner (ownRun) takes the signal: the command and what it started are ended there, and the code is 130 (129 for HUP).
  let owned = false;
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] as const) {
    Deno.addSignalListener(signal, async () => { if (owned) return; await stopping?.(); slot.release(); await Deno.remove(`${slot.dir.replace(/\/app$/, "")}/deadline`).catch(() => {}); Deno.exit(signal === "SIGHUP" ? 129 : 130); });
  }
  let code: number;
  if (args[0] === "launch") {
    const tmp = await runDir("slot.");
    const made = { ...(Deno.args[1] === "launch@host" ? await hostProfileOf(slot) : {}), ...await prepare(slot, tmp) };
    owned = true;
    const s = stack(slot, tmp, made, { stop: async () => { await stopping?.(); } });
    // The served folder is made anew: omnishell's addressing refuses a tree that already holds its
    // `_immutable-` copies, so a second `prepare` over the first's folder served nothing new.
    const failed = async (why: string) => { say(why); await stopping?.(); slot.release(); await Deno.remove(`${slot.dir.replace(/\/app$/, "")}/deadline`).catch(() => {}); Deno.exit(1); };
    const unwatch = args.includes("--watch") ? watch(slot, s.pc, s.env, async () => { await Deno.remove(`${tmp}/work/served`, { recursive: true }).catch((e) => { if (!(e instanceof Deno.errors.NotFound)) throw e; }); return prepare(slot, tmp); }, failed) : undefined;
    stopping = async () => { say("the stack going down"); unwatch?.(); await s.down(); };
    // The launch ends after its TTL unless renewed (`renew`): the deadline is a file beside the slot's pid.
    const slotDir = slot.dir.replace(/\/app$/, ""), started = brt(Date.now());
    const deadlineFile = `${slotDir}/deadline`;
    const first = deadlineOf("launch", Date.now(), launchTtl());
    if (first) await Deno.writeTextFile(deadlineFile, String(first));
    say(`the stack coming up at ${slot.env.APP_URL}, its log ${tmp}/process-compose.log; stop it with a signal to ${Deno.pid}${first ? `; it ends at ${brt(first)} unless renewed (deno run -A tests/slot.ts renew ${slot.n})` : ""}`);
    // SAYT_LAUNCH_ONCE=1, as the generated launch@host honours it: once the stack is ready it is brought down and the launch ends.
    if (Deno.args[1] === "launch@host" && Deno.env.get("SAYT_LAUNCH_ONCE") === "1") {
      const until = Date.now() + Number(Deno.env.get("STACK_READY_MS") ?? 600_000);
      let state: "ready" | "error" | "wait" = "wait";
      while (state === "wait" && Date.now() < until && !s.exited()) {
        const r = await new Deno.Command("process-compose", { args: s.pc(["process", "list", "-o", "json"], "ready.log"), cwd: slot.dir, env: s.env, stdout: "piped", stderr: "null" }).output().catch(() => undefined);
        if (r?.success) { try { state = stackReady(new TextDecoder().decode(r.stdout)); } catch { /* not yet a list */ } }
        if (state === "wait") await new Promise((res) => setTimeout(res, 2000));
      }
      if (state !== "ready") await failed("launch@host failed to become ready");
      say("ready: SAYT_LAUNCH_ONCE, the stack going down");
      await stopping?.();
      await Deno.remove(tmp, { recursive: true }).catch(() => {});
      slot.release();
      await Deno.remove(`${slot.dir.replace(/\/app$/, "")}/deadline`).catch(() => {});
      Deno.exit(0);
    }
    if (first) {
      const timer = setInterval(async () => {
        const deadline = Number(await Deno.readTextFile(deadlineFile).catch(() => "0"));
        if (!expired({ kind: "launch", deadline }, Date.now())) return;
        clearInterval(timer);
        const line = `the launch timed out and is stopped: ${defaultWhat(args)}, slot ${slot.n}, pid ${Deno.pid}, started ${started}, owner dir ${checkout}`;
        say(line);
        await Deno.writeTextFile(`${slotDir}/owner`, `${line}\n`, { append: true }).catch(() => {});
        await stopping?.();
        slot.release();
        await Deno.remove(deadlineFile).catch(() => {});
        Deno.exit(0);
      }, Number(Deno.env.get("STACK_LAUNCH_POLL_MS") ?? 5000));
      Deno.unrefTimer(timer);
    }
    code = (await s.child.status).code;
    await sweep(slot.door);
    if (code === 0) await Deno.remove(tmp, { recursive: true }).catch(() => {});
    else if (code !== 130 && code !== 129) console.error(whyEnded(await Deno.readTextFile(`${tmp}/process-compose.log`).catch(() => ""), await Deno.readTextFile(`${tmp}/processes.log`).catch(() => "")));
  } else {
    const [cmd, ...rest] = args;
    // Not ORIGIN or APP_URL: a command that brings a stack up (integrate-local.ts) moves every port to
    // a free one, the door's too, and the stack's default origin follows its door; the slot's would name
    // a door nothing binds.
    const { ORIGIN: _o, APP_URL: _u, ...ports } = slot.env;
    const tmp = hostGate || gateSteps ? await runDir("gate.") : "";
    if (gateSteps) await gateSteps.upgrade(slot.dir, tmp);
    // On the slot's own ports (slotPorts): from its first unused port, each suite again, never past its 100.
    const script = hostGate ? keepingWork(slotPorts(integrating(await Deno.readTextFile(`${slot.dir}/.bayt/Taskfile.integrate.yaml`)), slot.n, slot.free, slot.door + 99)) : "";
    const need = hostGate ? needed(await Deno.readTextFile(`${slot.dir}/.bayt/process-compose.yaml`)) : new Set<string>();
    if (hostGate) readsNeeded(script, need);
    // INTEGRATE_LOCAL_RUN marks every host-tier integrate run (integrate@host and its alias), as integrate-local.ts's
    // tag did: Studio's builder reads it to run on the model's recordings and a clone of the repo, not the live model.
    // The command runs as the root of a run this process owns: a signal ends it, and what it started, in ownRun.
    const env = hostGate
      ? { ...ports, PATH: misePath(), TMPDIR: tmp, RUNNER_TEMP: tmp, MISE_ENV: "host", SAYT_PLATFORM: "host", INTEGRATE_LOCAL_RUN: crypto.randomUUID() }
      : { ...ports, PATH: misePath() };
    const argv = hostGate ? ["sh", "-c", 'exec mise x -- nu -c "$1"', "sh", gateSteps ? slowVisual(script) : script] : [cmd, ...rest];
    owned = true;
    // An integrate with no CPU for the window is wedged: stopped, and ends 3 (no verdict), never waited on for ever (PRONTO-1896).
    const control: { stop?: (code: number) => void } = {};
    let unwatch = () => {};
    const stallMs = hostGate || gateSteps ? stallWindowMs(Deno.env.get("STACK_STALL_MINUTES")) : 0;
    // A process the stack needs that ends, with any code, fails the run at once: process-compose's `run` goes on with the suite and no door.
    const watching = hostGate ? watchNeeded(tmp, need, (c) => control.stop?.(c)) : undefined;
    code = (await runVerb(argv, { what: defaultWhat(args), cwd: slot.dir, env, control, onSpawn: (pid) => { unwatch = watchStall(pid, stallMs, () => control.stop?.(3)); } })).code;
    unwatch();
    if (watching && code !== 129 && code !== 130 && await watching.last() && code === 0) code = 1;
    // A failed run keeps its stack logs, trimmed (a signal's end is no failure to read); reapRuns prunes them later, by age and size.
    if (tmp && code !== 0 && code !== 129 && code !== 130) { try { await keepFailed(tmp); say(`${defaultWhat(args)} failed: its logs are kept in ${tmp}`); } catch (e) { say(`${defaultWhat(args)} failed: its logs could not be trimmed (${(e as Error).message}); they stay in ${tmp}`); } }
    else if (tmp) await Deno.remove(tmp, { recursive: true }).catch(() => {});
    // A pass stamps the tree as it was before the run, if it still is (gcp/local-gate-key.nu).
    if (gateSteps?.mode === "all" && code === 0) {
      const after = await gateSteps.key();
      const choice = gateStamp(Deno.env.toObject(), before, after);
      if (choice.say) say(choice.say);
      if (choice.stamp && !await gateSteps.stamp(before)) { say("the pass could not be stamped"); code = 1; }
    }
  }
  slot.release();
  await Deno.remove(`${slot.dir.replace(/\/app$/, "")}/deadline`).catch(() => {});
  Deno.exit(code);
}
