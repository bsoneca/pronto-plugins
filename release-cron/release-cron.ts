// release-cron: an app released to production on a schedule, by launchd on this Mac, from main.
// pronto-plugins' release-cron/README.md says more. Run from the app's folder, where it is written:
//   deno run -A release-cron/release-cron.ts <app> run         one run now (what launchd runs)
//   deno run -A release-cron/release-cron.ts <app> install     the run's worktree and the scheduler's job (releaseCron.scheduler: launchd, systemd or actions)
//   deno run -A release-cron/release-cron.ts <app> uninstall   the scheduler's job gone (the worktree kept)
//   deno run -A release-cron/release-cron.ts <app> pause|resume  runs skip while paused (and, where the repository has .github/cd/publish-driver.sh or RELEASE_CRON_PUBLISH, tell the other drivers)
//   deno run -A release-cron/release-cron.ts <app> status      the job, the pause, the last runs
//   deno run -A release-cron/release-cron.ts <app> report      every release measured, the newest's phases against those before
//   deno run -A release-cron/release-cron.ts <app> bisect [--dry|--no-notify]  the commit that broke the last failed run (a failed run starts it as it ends)
// RELEASE_CRON_REF names the branch a run takes in place of main (to try a change to
// this script), or the full 40-character id of a commit on main (CD's run for the commit its push carried): a branch is fetched into refs/release-cron/<app>/trial, as main is into refs/release-cron/<app>/main (PRONTO-962); RELEASE_CRON_DRY=1 ends a run once it knows whether it would rehearse (RELEASE_CRON_DRY=android runs only the android step, ending dry with its exit code);
// RELEASE_CRON_NOW=1 starts the run without waiting the gap (a CD job's run for the commit it was pushed for).
// An app whose releaseCron has a `target` (aprende, on Cloudflare Pages, with no release.cue) runs
// its own release and serving commands in place of `./saytw release@gcp` and gcloud, and its probes ask the target's origin.
// launchd wakes it every few minutes; a wake starts a run only once the gap since the last run
// that released or failed is over (release, wait an hour, release again). A run: main fetched into the run's own worktree; skipped when nothing the app's releaseCron
// watches changed since the last run that released; else `./saytw verify@local`, then `./saytw release@gcp`
// on that tree, then production confirmed; one line in the log. An app whose release.cue names
// GCP.rehearsal has its rehearsal in the cloud, inside release@gcp (a Cloud Run job against the rc
// preview): the run then takes no slot and runs nothing heavy here, and records the job's minutes and cost. No step has a time limit (but the rehearsal's optional ceiling, PRONTO-990): a stuck one
// is seen in the log (a line every 5 min while it runs), never killed; a lock keeps two from overlapping. Every run is measured: its
// steps, and inside them the rehearsal's and the release's phases, for `report`.
// A run holds the machine while it works: ~/.cache/pronto/release-active (RELEASE_ACTIVE names another),
// one line of JSON {"app","pid","started","phase"} with phase slot, rehearse, release or confirm, written
// as the run enters its slot, updated at each step and removed when the run ends, on every outcome and
// on a signal. A file whose pid is gone (kill -0) is stale: readers ignore it and may delete it. A reader
// (an app's tests/slot.ts) starts no new heavy work while it is live and polls every 30 s.
// Its state is ~/.cache/pronto/release-cron/<app>/: the lock, the pause, the
// log (release-cron.log, a line a run), last (when the last spaced run ended), runs.jsonl (the same as JSON) and each run's output (runs/).
import process from "node:process";
import { causes, outcomes } from "./causes.js";
import { stopOf, bisectUnit, bindSource, mountedAt, mountedInside, bisectUnitState, previewEnv, previewMarkersGone, previewMarkerReset, previewMarkerWrite, latchStop, ownRefusal, trustedPaths, keychainLocked, gitFailedWhy, lsTreeArgs, mainRefOf, runRef, memoHit, appendWhy, mutates, lockAcquire, lockRelease, liveRun, previewRecordStop, previewRecorded, previewRecord, aliveFromKill, rescueReadStep, failureOf, releaseWhy, ranAfter, ceilingTick, hungTail, stillThere, rehearsalSpawn, flagsBookkeeping, nulPaths, lastFields, schedulerEnv, previewProbes, boardEnv, hookArgv, hooksOf, flagsReleasedDue, recordFlagsReleased, ledgerAppend, jsonlParse, damageAfter, verdictDoubt, planCheck, judge, addedBy, channels, systemdUnits, lowPriority, activeLine, base, behind, bisectLine, changed, detail, due, holds, line, local, merges, next, plist, newFeatureNames, flakedNames, flakeNotices, introducedBy, untold, undecidable, unreproduced, productionErrors, report, served, sessionOf, signature, spaced, retry, landed, rescuable, verdict, releaseModes, rehearsalBase, noVerdictExit, noVerdictRun, besideOutcome, besideTimes, inconclusiveExit, whole, fixedBy, stopsBisect, concerns, failedRehearsal, androidRuns, androidSkip, androidFailed, androidWhy, androidSpawn, endWhenInterrupted, signalStep, servingRetryable, flagsExit, fetchWait, previewPortAddresses, previewRun, rehearseAs, rehearsePool, rehearseDir, rehearseWrapper, wrapSpawn, handoffCode, rehearseInvalid, wrapLabel, wrapStop, holderPid } from "./cron.js";
import { hotSql, touched } from "../tests/scenarios/select.ts";
import { readVerdict } from "../tests/scenarios/verdict.ts";

const here = new URL("./", import.meta.url).pathname;
const decode = (b: Uint8Array) => new TextDecoder().decode(b);
// The app's folder from the repository's root (apps/brawl-chess): the one this script was written
// into, the same in every checkout, the run's worktree too.
const top = decode(new Deno.Command("git", { args: ["rev-parse", "--show-toplevel"], cwd: here, stdout: "piped" }).outputSync().stdout).trim();
const appRel = Deno.realPathSync(`${here}..`).slice(Deno.realPathSync(top).length + 1);
const [app, verb = "run"] = Deno.args;
if (!app) throw new Error("name the app: release-cron.ts <app> [run|install|uninstall|pause|resume|status]");
// This script's own app is the one its cd.cue names (`releaseCron:`), where it has a cd.cue: a CLI name that is another's would take that app's state, lock and pause for this app's release (a session could
// pass `studio` to a Bonk Chess script, or the reverse), so a name that differs is refused before anything reads or writes state.
// The owner's pause latch (PRONTO-2544): a folder only root writes, in which a root-made entry named for the app pauses it. The framework's own path, not an app's: nothing is there on a machine without it, and the
// latch holds nothing then. A constant, never read from the environment or the config: the tests run a copy of this script with it replaced.
// Linux has no /Library: the framework keeps such folders under /etc there, so the latch is read at `/etc/pronto-cd/pause`, held to the same checks (cron.js `latched`: root's, mode 750, an entry at the app's name).
const latchDir = Deno.build.os === "linux" ? "/etc/pronto-cd/pause" : "/Library/pronto-cd/pause";
let hasCdCue = false;
{
  let text: string | null = null;
  try { text = decode(Deno.readFileSync(`${top}/${appRel}/cd.cue`)); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
  const why = ownRefusal(text, app);
  if (why) throw new Error(why);
  hasCdCue = text !== null;
}
const home = Deno.env.get("HOME")!;
const state = `${home}/.cache/pronto/release-cron/${app}`;
// The release checkout (and the bisect's) is outside ~/.cache and ~/.local, and its path sorts after the CUE module cache's (~/Library/Caches/cue on a Mac, ~/.cache/cue elsewhere):
// cue orders the declarations of a package by the files' absolute paths, so a checkout whose path sorts before the module cache's byte-wise (where bayt's package lives:
// "." before "L") flips the order of compose.<target>.yaml's `secrets:`, and the generate dirtied the tree. A name that starts with a lowercase letter sorts after both.
// `oldWts` are where the run's checkout used to be (retired by retireWorktree on the first run). The rest of the state stays in `state`.
const share = `${home}/pronto-release-cron/${app}`;
const wt = `${share}/wt`;
const oldWts = [`${state}/wt`, `${home}/.local/share/pronto/release-cron/${app}/wt`];
const label = `dev.pronto.release-cron.${app}`;
const agent = `${home}/Library/LaunchAgents/${label}.plist`;
const units = `${home}/.config/systemd/user/${label}`;
// PRONTO-2544 B: asked to rehearse as a keyless account, the rehearsal and android spawns go through the root wrapper, never as this account.
const keyless = rehearseAs(Deno.env.toObject());
// Set to a name that is no account: fails closed (the rehearsal and android steps end with no verdict), never runs as this account.
const badAs = rehearseInvalid(Deno.env.toObject());
const handoff = "/Library/pronto-handoff";
// A path component the wrapper's chain of trust: root's, a regular file or a directory, and nobody else's to write.
const rootOnly = (p: string, dirOnly: boolean) => { try { const i = Deno.lstatSync(p); return i.uid === 0 && ((i.mode ?? 0o777) & 0o022) === 0 && (dirOnly ? i.isDirectory : i.isFile); } catch { return false; } };
// The wrapper and every directory above it.
const wrapperSafe = () => { if (!rootOnly(rehearseWrapper, false)) return false; for (let d = rehearseWrapper.replace(/\/[^/]*$/, ""); d; d = d.replace(/\/[^/]*$/, "")) if (!rootOnly(d, true)) return false; return rootOnly("/", true); };
// A handoff file read without following a link or blocking: a regular file of root's, no group or other write bit, at most 256 bytes, not older
// than `since` (epoch seconds); else null.
const safeRead = (path: string, since: number): string | null => {
  const r = sh("perl", ["-e", "use Fcntl; sysopen(my $f,$ARGV[0],O_RDONLY|O_NOFOLLOW|O_NONBLOCK) or exit 2; my @s=stat($f); exit 3 unless -f $f && $s[4]==0 && !($s[2]&022); exit 4 if $s[9] < $ARGV[1]; sysread($f,my $b,257); exit 5 if length($b) > 256; print $b", path, String(since)], undefined, {}, 10);
  return r.ok ? r.out : null;
};
const uid = decode(new Deno.Command("id", { args: ["-u"], stdout: "piped" }).outputSync().stdout).trim();
Deno.mkdirSync(`${state}/runs`, { recursive: true });

// `mise trust` is not run: its trust file is written in each mise version's own form and a newer mise rewrites it (PRONTO-3063). The app folder is named to
// every mise this process starts, and (cron.js) to each spawn's own env.
const trust = (dir: string) => Deno.env.set("MISE_TRUSTED_CONFIG_PATHS", trustedPaths(Deno.env.toObject(), Deno.realPathSync(dir)));
// A command and its output, killed (SIGALRM, which survives exec) past `seconds`: a hung fetch or
// gcloud must not hold the run, and its lock, forever.
const sh = (cmd: string, args: string[], cwd?: string, env: Record<string, string> = {}, seconds = 300) => {
  // A spawn that fails (a cwd that is not there reads as a missing binary) is a failed command, never a throw that ends the run.
  try {
    const o = new Deno.Command("perl", { args: ["-e", "alarm shift; exec @ARGV or die $!", String(seconds), cmd, ...args], cwd, env, stdout: "piped", stderr: "piped" }).outputSync();
    return { ok: o.success, code: o.code, out: decode(o.stdout).trim(), err: decode(o.stderr).trim() };
  } catch (e) { return { ok: false, code: 127, out: "", err: `${cmd}: could not be run${cwd ? ` in ${cwd}` : ""}: ${e}` }; }
};
// A checkout that was registered by whichever repository made it (a runner's clone, this one, another): removed by git through its own repository (its files go with it);
// else its folder is removed (these paths are release-cron's alone). That repository's registration is pruned right after a removal, never otherwise. Every failure is said.
// A checkout that holds this script (an installed launchd job or unit points there) is kept this run: `install` again moves the job to `wt`, and the next run retires it.
function retireWorktree(old: string) {
  // A link is unlinked, never followed: git must not remove what it points at.
  let st: Deno.FileInfo;
  try { st = Deno.lstatSync(old); } catch { return; } // not there
  if (st.isSymlink) {
    try { Deno.removeSync(old); console.error(`release-cron: ${old} was a link: unlinked`); } catch (e) { console.error(`release-cron: the link ${old} could not be unlinked (${e}): left alone, never followed`); }
    return;
  }
  if (!exists(old)) return;
  if (here.startsWith(`${old}/`)) { console.error(`release-cron: ${old} holds this script (an installed job points there): kept; run install again to move the job to ${wt}`); return; }
  const common = sh("git", ["-C", old, "rev-parse", "--path-format=absolute", "--git-common-dir"], undefined, {}, 30);
  const repoOf = common.ok && common.out ? common.out : "";
  let removed = false;
  if (!repoOf) console.error(`release-cron: ${old} names no repository (${common.err}): its folder is removed`);
  else {
    const r = sh("git", ["--git-dir", repoOf, "worktree", "remove", "--force", old], undefined, {}, 120);
    removed = r.ok;
    if (!r.ok && exists(old)) console.error(`release-cron: git worktree remove ${old} (in ${repoOf}) failed: ${r.err}; its folder is removed`);
  }
  if (exists(old)) { try { Deno.removeSync(old, { recursive: true }); } catch (e) { console.error(`release-cron: the old checkout ${old} could not be removed: ${e}`); return; } }
  // Pruned only after git itself removed it: a registration whose folder was removed by hand is git's to prune.
  if (removed) { const p = sh("git", ["--git-dir", repoOf, "worktree", "prune"], undefined, {}, 60); if (!p.ok) console.error(`release-cron: git worktree prune in ${repoOf} failed: ${p.err}`); }
}
const must = (cmd: string, args: string[], cwd?: string, env: Record<string, string> = {}, seconds = 300) => {
  const r = sh(cmd, args, cwd, env, seconds);
  if (!r.ok) throw new Error(`${cmd} ${args.join(" ")}${cwd ? ` (in ${cwd})` : ""}: ${r.err || r.out}`);
  return r.out;
};
// A fetch of origin into the bare repository `repo`, tried again when it loses a ref's lock (PRONTO-704: three
// sites fetch, and a lock another git holds for a moment failed a run, or a bisect's halt check). `args` are the
// fetch's own (default: all of origin); `seconds` the alarm of each try. Any other failure is returned at once.
const fetchOrigin = (repo: string, args: string[] = [], seconds = 300) => {
  for (let n = 1;; n++) {
    const r = sh("git", remote(["--git-dir", repo, "fetch", "-q", "origin", ...args]), undefined, {}, seconds);
    const wait = r.ok ? null : fetchWait(n, r.err);
    if (wait === null) return r;
    lockIo.sleep(wait * 1000);
  }
};
// git's arguments for a call that reaches origin. Under CD the job's runner has no user session, so
// the system's osxkeychain helper fails with -25308 (PRONTO-883): with GH_TOKEN set, a request to https://github.com
// asks no other helper (the scoped empty value resets the list for it, the global one included) and reads the token
// from the environment, never from argv; any other host keeps its own helpers and never receives the token, and
// launchd's run keeps the owner's.
const remote = (args: string[]) => Deno.env.get("GH_TOKEN")
  ? ["-c", "credential.https://github.com.helper=", "-c", 'credential.https://github.com.helper=!f() { test "$1" = get && echo username=x-access-token && echo "password=$GH_TOKEN"; }; f', ...args]
  : args;
// The repository of the app's checkouts (PRONTO-4379): a bare one beside them, ~/pronto-release-cron/<app>/repo.git, fetched from origin's address. A checkout used to be
// registered in the clone of whichever runner's job made it, so a job's checkout there (its token is in that clone's config while it runs) was read by git in the
// rehearsal's checkout, and a runner whose folder went took the checkout with it. It is made once, from the clone this script is in (its objects linked, so nothing
// is downloaded twice), through a name of its own and a rename, so a killed run leaves none half made; origin's address is what the clone's origin says.
const ownRepo = `${share}/repo.git`;
const sameDir = (a: string, b: string) => { try { return Deno.realPathSync(a) === Deno.realPathSync(b); } catch { return false; } };
function ownRepository(): string {
  if (exists(`${ownRepo}/HEAD`)) return ownRepo;
  const from = must("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], here);
  const url = must("git", ["--git-dir", from, "remote", "get-url", "origin"]);
  const made = `${ownRepo}.${Deno.pid}.new`;
  Deno.mkdirSync(share, { recursive: true });
  try { Deno.removeSync(made, { recursive: true }); } catch { /* none */ }
  must("git", ["clone", "-q", "--bare", "--", from, made], undefined, {}, 1800);
  must("git", ["--git-dir", made, "remote", "set-url", "origin", url]);
  try { Deno.removeSync(ownRepo, { recursive: true }); } catch { /* none, or a half-made one */ }
  Deno.renameSync(made, ownRepo);
  return ownRepo;
}
// A checkout registered in another repository (a runner's clone, where an earlier release-cron made it) is retired, to be made again in the app's own; one that holds this
// script is kept (retireWorktree), and then its own repository is the one to use.
const repoOfCheckout = (dir: string) => { const r = sh("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], dir, {}, 30); return r.ok && r.out ? r.out : ""; };
function leaveOtherRepository(dir: string): string {
  const found = repoOfCheckout(dir);
  if (!found || sameDir(found, ownRepo)) return found;
  retireWorktree(dir);
  return exists(`${dir}/.git`) ? found : "";
}

// mise, as the shell finds it or sayt's own (which ./saytw installs): a shell or launchd without it on
// the PATH still finds the app's tools through it. Where sayt installs its own is the platform's cache folder:
// ~/Library/Caches/sayt on a Mac, then sayt's cache root as ./saytw reads it, ${XDG_CACHE_HOME:-$HOME/.cache}/sayt
// (on Linux, ~/.cache/sayt); whichever of the two exists is used, and the Mac's is the last resort, so a machine
// with neither behaves as before.
const saytCache = () => { const x = Deno.env.get("XDG_CACHE_HOME"); return x && x.length > 0 ? x : `${home}/.cache`; };
const miseDir = (v: string) => [`${home}/Library/Caches/sayt/${v}/mise`, `${saytCache()}/sayt/${v}/mise`].find((p) => exists(p)) ?? `${home}/Library/Caches/sayt/${v}/mise`;
const mise = sh("sh", ["-c", "command -v mise"]).out || miseDir("mise-v2026.8.11");

// pause and resume tell the repository's other drivers of the app, when it has a publisher: RELEASE_CRON_PUBLISH (set and non-empty: it must exist, and is made absolute; empty is unset), else
// .github/cd/publish-driver.sh at the repository's root, run with the app's name (pronto's: it publishes the driver, then `paused`, then `last`, to where the cd accounts read them, so a failure may leave part
// of it published). A failed RESUME is undone (the app stays paused, and the restored state is published again, best effort); a failed PAUSE keeps the local pause, the safety stop, and fails loudly.
const publisher = () => {
  const e = Deno.env.get("RELEASE_CRON_PUBLISH");
  if (e) {
    if (!exists(e)) { console.error(`${app}: RELEASE_CRON_PUBLISH=${e} does not exist`); Deno.exit(2); }
    return Deno.realPathSync(e);
  }
  const f = `${top}/.github/cd/publish-driver.sh`;
  return exists(f) ? f : null;
};
if (verb === "pause" || verb === "resume") {
  const p = publisher();
  // One pause or resume at a time, for the whole verb: an exclusive flock that goes with the process.
  const flock = Deno.openSync(`${state}/paused.flock`, { create: true, write: true });
  flock.lockSync(true);
  const file = `${state}/paused`, before = exists(file) ? Deno.readTextFileSync(file) : null;
  if (verb === "pause") Deno.writeTextFileSync(file, local(Date.now()) + "\n"); else { try { Deno.removeSync(file); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; } }
  if (p) {
    const r = sh(p, [app], undefined, {}, 30);
    if (!r.ok) {
      const why = r.err || r.out || `exit ${r.code}`;
      if (verb === "pause") {
        console.error(`${app}: paused locally, NOT published to the other drivers: ${p} failed: ${why}`);
        Deno.exit(1);
      }
      let restoreErr: unknown = null;
      try { if (before === null) { try { Deno.removeSync(file); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; } } else Deno.writeTextFileSync(file, before); } catch (e) { restoreErr = e; }
      console.error(`${app}: resume undone, the app stays paused: ${p} could not publish it to the other drivers: ${why}`);
      if (restoreErr) console.error(`${app}: AND the local pause could not be restored: ${restoreErr}`);
      let held = false;
      try { Deno.lstatSync(`${state}/lock`); held = true; } catch { /* no lock */ }
      if (held) console.error(`${app}: ${state}/lock is held now: a run may be in progress`);
      // The publisher may have published part of the resume: publish the restored state again.
      const again = restoreErr ? { ok: false } : sh(p, [app], undefined, {}, 30);
      if (!again.ok) console.error(`${app}: WARNING: the drivers may disagree: the restored pause could not be published; compare ${state}/paused with cd's ${app}.paused and publish again by hand`);
      Deno.exit(1);
    }
  }
  console.log(verb === "pause" ? `${app}: paused${p ? " (published)" : ""}; runs skip until \`resume\`` : `${app}: resumed${p ? " (published)" : ""}`);
  Deno.exit(0);
}
if (verb === "status") {
  const job = exists(`${units}.timer`) ? sh("systemctl", ["--user", "is-enabled", `${label}.timer`]) : sh("launchctl", ["print", `gui/${uid}/${label}`]);
  console.log(`job ${label}: ${job.ok ? "installed" : "not installed"}${exists(`${state}/paused`) ? ", paused" : ""}`);
  console.log(sh("tail", ["-n", "12", `${state}/release-cron.log`]).out);
  Deno.exit(0);
}
// A JSON-lines file as its records (cron.js jsonlParse): no file is no records. A line that cannot be read is said once per process (not once per read),
// skipped, and never read as a record; every one seen is kept in `damagedByFile` for the bisect to tell. A file that cannot be read at all is no records and
// said so once per process, unless `strict`, which throws for the caller to stop on.
type Damaged = { line: number; why: string; text: string };
const damagedByFile = new Map<string, Map<string, Damaged>>();
const damagedSaid = new Set<string>();
const readJsonl = (f: string, shape = "object", strict = false) => {
  let text = "";
  try { text = Deno.readTextFileSync(f); } catch (e) {
    if (e instanceof Deno.errors.NotFound) return jsonlParse("");
    if (strict) throw e;
    if (!damagedSaid.has(f)) { damagedSaid.add(f); console.log(`release-cron: WARNING ${f} could not be read (${e}): treated as having no records`); }
    return jsonlParse("");
  }
  const r = jsonlParse(text, shape);
  for (const d of r.damaged) {
    const k = `${f}:${d.line}:${d.text}`;
    if (!damagedByFile.has(f)) damagedByFile.set(f, new Map());
    damagedByFile.get(f)!.set(`${d.line}:${d.text}`, d);
    if (!damagedSaid.has(k)) { damagedSaid.add(k); console.log(`release-cron: WARNING ${f}:${d.line} is not a record (${d.why}): ${d.text}\nrelease-cron: that line is skipped and decides nothing; the ${r.records.length} readable records are kept. Remove or repair it.`); }
  }
  return r;
};
const jsonl = (f: string, shape = "object", strict = false) => readJsonl(f, shape, strict).records;
// The lock: a directory (made or not, atomically) holding the run's pid, taken by a run. A lock whose holder is gone is
// taken over; one whose holder lives is busy: launchd never overlaps its own job, and this keeps a run started by hand from overlapping it.
const lockPath = `${state}/lock`;
const errCode = (e: unknown) => (e as { code?: string }).code ?? (e instanceof Deno.errors.AlreadyExists ? "EEXIST" : e instanceof Deno.errors.NotFound ? "ENOENT" : undefined);
const wrap = <T>(f: () => T): T => { try { return f(); } catch (e) { const c = errCode(e); if (c && !(e as { code?: string }).code) (e as { code?: string }).code = c; throw e; } };
const lockIo = {
  pid: Deno.pid,
  uuid: () => crypto.randomUUID(),
  now: () => Date.now(),
  sleep: (ms: number) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms),
  mkdir: (p: string) => wrap(() => Deno.mkdirSync(p)),
  writeFile: (p: string, t: string) => wrap(() => Deno.writeTextFileSync(p, t)),
  rename: (a: string, b: string) => wrap(() => Deno.renameSync(a, b)),
  readFile: (p: string) => wrap(() => Deno.readTextFileSync(p)),
  stat: (p: string) => wrap(() => { const st = Deno.statSync(p); return { isFile: st.isFile, mtimeMs: st.mtime?.getTime() ?? 0 }; }),
  lstat: (p: string) => wrap(() => { const st = Deno.lstatSync(p); return { isFile: st.isFile, isLink: st.isSymlink, mtimeMs: st.mtime?.getTime() ?? 0 }; }),
  symlink: (target: string, p: string) => wrap(() => Deno.symlinkSync(target, p)),
  readlink: (p: string) => wrap(() => Deno.readLinkSync(p)),
  unlink: (p: string) => wrap(() => Deno.removeSync(p)),
  link: (a: string, b: string) => wrap(() => Deno.linkSync(a, b)),
  remove: (p: string) => wrap(() => Deno.removeSync(p, { recursive: true })),
  // kill(pid, 0): ESRCH is a holder that is gone, EPERM one alive under another user, any other error propagates (aliveFromKill).
  alive: (pid: number) => { try { process.kill(pid, 0); return aliveFromKill(null); } catch (e) { return aliveFromKill((e as { code?: string }).code ?? "EUNKNOWN"); } },
  // One recovering run at a time: an exclusive flock on a file of its own, which goes with the process (no stale recovery state to clear).
  recovering: <T>(f: () => T): T => {
    const file = wrap(() => Deno.openSync(`${lockPath}.recover.flock`, { create: true, write: true }));
    try { file.lockSync(true); return f(); } finally { try { file.unlockSync(); } catch { /* closed below */ } file.close(); }
  },
};
let heldStage: string | undefined;
const takeLock = (): { got: true } | { got: false; pid: number } => {
  // Taking is cron.js's lockAcquire: a symlink to a staging directory that already holds this run's pid (symlink(2) refuses anything at the
  // path, an empty directory of the base driver included, and the base driver reads lock/pid through it); a stale lock removed only under an
  // exclusive flock and only if it is still the one observed; a holder that cannot be told, a failure to take or an ambiguous state throws,
  // so the run exits nonzero and a person clears it.
  const got = lockAcquire(lockIo, lockPath);
  if (!got.got) return got as { got: false; pid: number };
  heldStage = got.stage;
  // The previous run's preview record, looked for under the lock (a live run's own record is its lock's business, not an error): any record,
  // readable or not, is a preview that may still be running, so the run gives the lock back and stops (nonzero) naming the record and its
  // cleanup (cron.js previewRecordStop); only no record lets it go on. A record is never deleted here.
  const recPath = `${state}/lock.preview`;
  let recErr: string | null = null, recText = "";
  try { recText = Deno.readTextFileSync(recPath); } catch (e) { recErr = errCode(e) ?? "EUNKNOWN"; }
  const stop = previewRecordStop(recErr, recText, recPath);
  if (stop) { dropLock(); throw new Error(stop); }
  return got as { got: true };
};
// Gives the lock back (cron.js lockRelease): a lock this run holds and cannot remove throws.
const dropLock = () => { lockRelease(lockIo, lockPath, heldStage); };
// `install` and `uninstall` stop the scheduler's job, and what launchd or systemd gives a run to stop is bounded (releaseCron.stop.exitTimeout) where a preview's `up` and `down` are not: while a run holds the lock they refuse.
const refuseWhileRunning = (what: string) => {
  const pid = liveRun(lockIo, lockPath);
  if (pid) throw new Error(`${label}: a run is under way (pid ${pid}, its lock ${lockPath}): ${what} would stop it. Try again when it has ended, or stop that run with: kill ${pid} (pause first, so none starts after it: release-cron.ts ${app} pause)`);
};
if (verb === "report") { console.log(report(jsonl(`${state}/runs.jsonl`, "runs"))); Deno.exit(0); }
if (verb === "uninstall") {
  refuseWhileRunning("uninstall");
  // Whichever scheduler installed it: its files say.
  if (exists(`${units}.timer`)) {
    must("systemctl", ["--user", "disable", "--now", `${label}.timer`]);
    for (const f of [`${units}.timer`, `${units}.service`]) { try { Deno.removeSync(f); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; } }
    must("systemctl", ["--user", "daemon-reload"]);
  } else if (exists(agent)) {
    sh("launchctl", ["bootout", `gui/${uid}/${label}`]);
    Deno.removeSync(agent);
  } else throw new Error(`${label}: no launchd job or systemd timer installed (an app on actions installs nothing)`);
  console.log(`${label}: removed (the worktree ${wt} kept)`);
  Deno.exit(0);
}

// Telling a pull request's author, as releaseCron.notify says (cron.js channels): `none` the log alone, `github-comment` the
// PR (a comment), `claude-session` that, a notes file for a session (the author's when the PR body names one and its notes
// folder exists, else the lead's) and, on a Mac, a notification: `gh` with the run's own
// login: under CD the release job's GH_TOKEN (bsoneca/pronto's cd.yml: pull-requests write), which a runner started
// with SessionCreate needs, since it cannot reach the owner's gh login in the keychain; under launchd the owner's.
// Bisect and the new-feature and flaked notices all use it.
type Notify = { kind: "none" } | { kind: "github-comment" } | { kind: "claude-session"; lead: string; notes: string };
const prInfo = (slug: string, pr: number) => { try { return JSON.parse(must("gh", ["pr", "view", String(pr), "-R", slug, "--json", "body,url,title"], undefined, {}, 120)); } catch { return { body: "", url: "", title: "" }; } };
// A note in the lead's folder, or the session's own: the notes file's folder, the lead's when the session has none.
const writeNote = (n: { lead: string; notes: string }, sess: string, note: string, msg: string, title = "release-cron") => {
  const folder = `${home}/${n.notes}/${exists(`${home}/${n.notes}/${sess}`) ? sess : n.lead}`;
  try {
    Deno.mkdirSync(folder, { recursive: true });
    Deno.writeTextFileSync(`${folder}/${note}`, `# ${title}\n\n${msg}\n`);
    return `notes of ${folder.split("/").at(-1)}`;
  } catch { return ""; /* a folder that cannot be written is one channel less */ }
};
const tellPr = (slug: string, n: Notify, pr: number, info: { body: string }, msg: string, note: string, toast: string) => {
  const via = channels(n, Deno.build.os);
  const told: string[] = [];
  if (via.includes("log")) { console.log(`release-cron: ${msg}`); told.push("logged"); }
  if (via.includes("comment") && sh("gh", ["pr", "comment", String(pr), "--body", `${msg}\n\nPosted by release-cron.`, "-R", slug], undefined, {}, 120).ok) told.push(`PR #${pr} comment`);
  if (via.includes("notes") && n.kind === "claude-session") { const w = writeNote(n, sessionOf(info.body) ?? n.lead, note, msg); if (w) told.push(w); }
  if (via.includes("toast")) sh("osascript", ["-e", `display notification ${JSON.stringify(toast)} with title "release-cron"`], undefined, {}, 10);
  return told.join(", ");
};
// A finding with no pull request to comment on: the lead's notes file, or the log.
const tellNote = (n: Notify, msg: string, note: string, title: string) => {
  if (n.kind === "claude-session") return writeNote(n, n.lead, note, msg, title);
  console.log(`release-cron: ${msg}`);
  return "logged";
};

// The deno and mise a Linux bisect's unit runs. The runner's service maps its real deno and mise over files that are empty everywhere else, and the bisect's unit (systemd-run --user) does not get those
// mounts, so Deno.execPath() and the mise on PATH, which the run sees, fail there (exit 126). Each is put in `bin` as what is real outside the mounts: a link to the mount's source file when
// /proc/self/mountinfo names it and it is the same file (device and inode), else a copy, every start. A path is first resolved (a PATH directory may be a link to one the table names); a table that cannot be read,
// or a tool inside a directory mounted from elsewhere, gets a copy. A tool is staged under its own name in a directory of its own (mise chooses what it does by the name it is called by), run there
// (`--version`), and only then renamed into `bin` (a bisect still running keeps its own file). A tool that cannot be made available is said, and the unit goes without it.
const bisectTools = (bin: string) => {
  const said: string[] = [];
  const got: Record<string, string | undefined> = {};
  let mounts: string | null = null;
  try { mounts = Deno.readTextFileSync(Deno.env.get("RELEASE_CRON_MOUNTINFO") ?? "/proc/self/mountinfo"); } catch { /* unread: nothing is linked */ }
  const real = (p: string) => { try { const f = Deno.statSync(p); return f.isFile && f.size > 0; } catch { return false; } };
  const resolved = (p: string) => { try { return Deno.realPathSync(p); } catch { return p; } };
  const same = (a: string, b: string) => { try { const x = Deno.statSync(a), y = Deno.statSync(b); return x.dev === y.dev && x.ino === y.ino; } catch { return false; } };
  const onPath = (name: string) => (Deno.env.get("PATH") ?? "").split(":").filter(Boolean).map((d) => `${d}/${name}`).find(real);
  const stage = `${bin}/.tmp.${Deno.pid}`;
  try { Deno.mkdirSync(bin, { recursive: true, mode: 0o700 }); Deno.removeSync(stage, { recursive: true }); } catch { /* the first fails the next, the second is none */ }
  try { Deno.mkdirSync(stage, { recursive: true, mode: 0o700 }); } catch (e) { return { said: [`${bin} could not be made (${(e as Error).message}): its unit gets the run's deno and mise`], deno: undefined, mise: undefined }; }
  for (const [name, found] of [["deno", Deno.execPath()], ["mise", onPath("mise")]] as const) {
    if (!found) { said.push(`no ${name} on the PATH: its unit gets none`); continue; }
    const from = resolved(found);
    const exact = mounts !== null && mountedAt(mounts, from);
    const source = exact ? bindSource(mounts!, from) : null;
    const copy: ["copy", string] = ["copy", from];
    const ways: ["link" | "copy", string][] = mounts === null || mountedInside(mounts, from) ? [copy] : !exact ? [["link", from]] : [...(source && same(source, from) ? [["link", source] as ["link", string]] : []), copy];
    const tmp = `${stage}/${name}`;
    const why: string[] = [];
    for (const [how, src] of ways) {
      try {
        try { Deno.removeSync(tmp); } catch { /* none */ }
        if (how === "link") Deno.symlinkSync(src, tmp); else { Deno.copyFileSync(src, tmp); Deno.chmodSync(tmp, 0o755); }
        const r = sh(tmp, ["--version"], undefined, {}, 20);
        if (!r.ok) { why.push(`${how} of ${src} did not run (exit ${r.code})`); Deno.removeSync(tmp); continue; }
        Deno.renameSync(tmp, `${bin}/${name}`);
        got[name] = `${bin}/${name}`;
        break;
      } catch (e) { why.push(`${how} of ${src} failed (${(e as Error).message})`); try { Deno.removeSync(tmp); } catch { /* none */ } }
    }
    if (!got[name]) said.push(`${name} could not be made available to its unit (${why.join("; ")}): ${name === "deno" ? "it gets the run's own" : "it gets none"}`);
  }
  try { Deno.removeSync(stage, { recursive: true }); } catch { /* none */ }
  return { said, deno: got.deno, mise: got.mise };
};
// A bisect's setup ends past SETUP_CEILING (it is not a verdict of any commit); a run's lock taken meanwhile is looked for every BISECT_TICK, and what it stops gets BISECT_GRACE to end before KILL.
const SETUP_CEILING = 30 * 60_000, BISECT_TICK = 30_000, BISECT_GRACE = 30_000;
// --- Bisect: `bisect [--dry] [<run's start>]` names the commit that broke a failed run. ---
// Apart from the run and its hold on the machine: its own process (started by a failed run as it
// ends, or by hand), one at a time (bisect/lock), its own checkout (bisect-wt beside the run's wt, never the run's wt).
// Each commit between the last run that released and the failed one is read from the records
// first (rehearsals, releases, and the verdicts of earlier bisects); the failing check is run only
// on a commit none of them covers, in the middle of what is left, as a plain claim on the machine's
// slots (the app's tests/slot.ts, in the pull requests' pool). It never releases, and never holds a
// release up: it runs apart from the run that started it (its own process, never a cd job's), yields to
// any release-cron run that takes the lock (stopping its check, the verdicts so far kept for the next
// bisect), and stops when a later run released or main is green for the failure (cron.js stopsBisect).
// Low priority: the process tree runs under `nice -n 19` and macOS's background QoS (`lowPriority`), so a gate or a release outranks it.
// `--dry` reads the records and says what it would run, running nothing and writing nothing.
if (verb === "bisect") {
  const dry = Deno.args.includes("--dry");
  const quiet = Deno.args.includes("--no-notify"); // checks run and recorded, nobody told (to try it)
  const only = Deno.args.slice(2).find((a) => !a.startsWith("--"));
  const dir = `${state}/bisect`;
  const bwt = `${share}/bisect-wt`;
  Deno.mkdirSync(dir, { recursive: true });
  const say = (s: string) => console.log(`bisect: ${s}`);
  const runsR = readJsonl(`${state}/runs.jsonl`, "runs");
  const runs = runsR.records;
  const bisects = jsonl(`${dir}/bisects.jsonl`, "bisects");
  // The oldest failed run since the last release not yet bisected: each failed run of a streak is
  // bisected in its turn, on the verdicts the ones before it settled, so a culprit the next run fails on too shows twice.
  const since = runs.slice(runs.findLastIndex((r) => r.outcome === outcomes.released) + 1);
  const settled = (r: { started: string }) => bisects.some((b) => b.of === r.started);
  const failed = only ? runs.find((r) => r.started === only) : since.find((r) => r.outcome === outcomes.failed && r.commit && !settled(r) && !noVerdictRun(r.why, r.cause));
  if (failed && noVerdictRun(failed.why, failed.cause)) { say(`run ${failed.started} gave no verdict: nothing to bisect`); Deno.exit(0); }
  if (!failed) { say("no failed run unbisected"); Deno.exit(0); }
  const at = runs.indexOf(failed);
  const green = runs.slice(0, at).filter((r) => r.outcome === outcomes.released && r.commit).at(-1);
  if (runs.slice(at + 1).some((r) => r.outcome === outcomes.released)) { say(`run ${failed.started} was followed by a release: nothing to bisect`); Deno.exit(0); }
  if (!green) { say(`no run released before ${failed.started}: no good commit to start from`); Deno.exit(0); }
  // One bisect at a time: a lock directory holding the pid, a dead holder's taken over.
  if (!dry) {
    // The lock is a file holding the pid, made whole by link(2) (it exists with its content or not at
    // all). A live holder's keeps; a dead holder's is removed only if it is still that pid's, then taken.
    const lock = `${dir}/lock`, tmp = `${dir}/lock.${Deno.pid}`;
    Deno.writeTextFileSync(tmp, String(Deno.pid));
    const take = () => { try { Deno.linkSync(tmp, lock); return true; } catch { return false; } };
    const holder = () => { try { return Number(Deno.readTextFileSync(lock)); } catch { return 0; } };
    let ok = take();
    if (!ok) {
      const pid = holder();
      if (pid && sh("kill", ["-0", String(pid)]).ok) { Deno.removeSync(tmp); say(`bisect ${pid} still going`); Deno.exit(0); }
      if (holder() === pid) { try { Deno.removeSync(lock); } catch { /* another took it */ } }
      ok = take();
    }
    Deno.removeSync(tmp);
    if (!ok) { say("another bisect took the lock"); Deno.exit(0); }
  }
  const unlock = () => { try { if (Deno.readTextFileSync(`${dir}/lock`) === String(Deno.pid)) Deno.removeSync(`${dir}/lock`); } catch { /* none, or not ours */ } };
  // The bisect's old checkout (under ~/.cache) is retired once this bisect holds its lock, and never by a dry run.
  if (!dry) retireWorktree(`${dir}/wt`);
  // The run's lock holder. The run that started this bisect (RELEASE_CRON_BISECT_BY, its pid) lets it go
  // as it ends; any other live holder is a run this bisect yields to, one by hand's too.
  const runHolder = () => { try { return Number(Deno.readTextFileSync(`${state}/lock/pid`)); } catch { return 0; } };
  const starter = Number(Deno.env.get("RELEASE_CRON_BISECT_BY") ?? 0);
  const repo = ownRepository();
  if (exists(`${bwt}/.git`)) leaveOtherRepository(bwt);
  // A bisect started by a cd run has no GitHub login it can read (the job's token is not handed on, and the login Keychain
  // is locked with the screen: -25308, PRONTO-888): it works on what the run that started it fetched into this same
  // repository (the app's own ref, refs/release-cron/<app>/main), which holds every commit between the green one and the failed one, and says so.
  { const f = fetchOrigin(repo, runRef(app).args); if (!f.ok) { if (!keychainLocked(f.err || f.out)) throw new Error(gitFailedWhy("git fetch origin", f.code, f.err || f.out)); say("git fetch origin could not read the Keychain (locked): the bisect goes on with the commits the failed run fetched"); } }
  const slug = must("git", ["--git-dir", repo, "remote", "get-url", "origin"]).replace(/^.*[:/]([^/:]+\/[^/]+?)(\.git)?$/, "$1");
  const { gcp: g, cron } = config(top);
  const gcpName = g?.name as string | undefined;
  const b = cron.bisect;
  const notify = cron.notify;
  const text = (() => { try { return Deno.readTextFileSync(`${state}/runs/${failed.started}.log`); } catch { return ""; } })();
  const sig = signature(failed.why, text, failed.cause);
  type Merge = { sha: string; subject: string; pr: number | null; branch: string | null };
  const list: Merge[] = merges(must("git", ["--git-dir", repo, "log", "--first-parent", "--format=%H %s", `${green.commit}..${failed.commit}`]).split("\n"));
  say(`${failed.started} failed on ${failed.commit.slice(0, 8)} (${sig.kind}${sig.names.length ? `: ${sig.names.join(", ")}` : ""}); last release ${green.commit.slice(0, 8)}; ${list.length} merges between`);
  const home_ = (f: string) => `${home}/.cache/pronto/${f}`;
  // The bisect's own verdict ledger (PRONTO-991): only no file is no verdicts, and a file that cannot be read at all is the machine's and stops the
  // bisect (unrecorded). A line that cannot be read is said, skipped and told (below): the verdicts that can be read are kept, and a damaged
  // line is neither good nor bad (cron.js jsonlParse).
  let lastLedger = jsonlParse("", "verdict");
  const ledger = () => {
    const f = `${dir}/verdicts.v3.jsonl`;
    try { lastLedger = readJsonl(f, "verdict", true); } catch (e) { say(`${f} could not be read (${e}): the bisect stops`); unlock(); Deno.exit(1); }
    return lastLedger.records;
  };
  // Every damaged line any of the bisect's files showed, told through `notify` once per set of lines (damage-told.jsonl keeps the sets told): the
  // automatic bisect has no terminal, so its log lines are not enough. Called before the first early exit, and again before the result.
  const damageList = () => [...damagedByFile].flatMap(([f, m]) => [...m.values()].map((d) => ({ file: f.replace(`${home}/`, "~/"), line: d.line, why: d.why })));
  const tellDamage = () => {
    const all = damageList();
    if (!all.length || dry || quiet) return;
    const key = JSON.stringify(all);
    if (jsonl(`${dir}/damage-told.jsonl`).some((x) => x.key === key)) return;
    tellNote(notify, `release-cron (${app}) bisect: ${all.length} damaged line(s) were skipped and decide nothing: ${all.map((d) => `${d.file}:${d.line} (${d.why})`).join("; ")}. The readable records were kept. Remove or repair the lines.`, `release-cron-damaged-${app}.md`, `release-cron ${app}: damaged lines in the bisect's files`);
    ledgerAppend(`${dir}/damage-told.jsonl`, { key, at: new Date().toISOString() });
  };
  ledger();
  tellDamage();
  // A runs.jsonl line damaged after the last release this run read may have been a newer release: from the older one the bisect would blame a commit
  // a later release already fixed. Nobody is named and nothing is recorded; the next readable release clears it.
  { const greenLine = runsR.lines[runs.indexOf(green)]; const bad = damageAfter(greenLine, runsR.damaged) ? runsR.damaged.find((d) => d.line > greenLine) : undefined;
    if (bad) { say(`${state}/runs.jsonl:${bad.line} is damaged after the last release read (${green.commit.slice(0, 8)}, line ${greenLine}): it may have been a newer release, so no commit is named and run ${failed.started} stays unbisected until a readable release follows`); unlock(); Deno.exit(0); } }
  const evidence = () => ({ strict: releaseModes(cron.rehearsal?.command), rehearsals: jsonl(home_(`rehearsals/${app}.jsonl`)), releases: gcpName ? jsonl(home_(`releases/${gcpName}.jsonl`)) : [], ledger: ledger() });
  const known: Record<string, string> = {};
  // A failure that names scenarios is judged by the bisect's own ledger alone: a rehearsal or release record does not say which scenarios ran (a passed one may have run none of them), so it never makes a commit good (PRONTO-1732).
  // fixedBy keeps the records: a later pass only stops the bisect, it blames nobody.
  const settle = () => { const ev = evidence(); if (sig.names.length) { ev.rehearsals = []; ev.releases = []; } for (const c of list) known[c.sha] ??= "unknown"; for (const c of list) if (known[c.sha] === "unknown") known[c.sha] = verdict(c.sha, sig, ev); known[list.at(-1)!.sha] = "bad"; };
  if (!list.length) { say("no merge between: nothing to bisect"); unlock(); Deno.exit(0); }
  // The bisect's checkout at `sha`, clean and trusted.
  const checkoutAt = (sha: string) => {
    if (!exists(`${bwt}/.git`)) must("git", ["--git-dir", repo, "worktree", "add", "-f", "-q", "--detach", bwt, sha]);
    must("git", ["checkout", "-q", "--detach", "-f", sha], bwt);
    must("git", ["clean", "-ffdq"], bwt);
    trust(`${bwt}/${appRel}`);
  };
  // The scenarios of `sha` as its runner reads them: the CUE export of tests/scenarios in the bisect's checkout at that commit (PRONTO-1732).
  // `all` is the export; without it, `why`, and `sure`: whether that is a fact of the tree's own files (no scenario folder, no .cue file, an export
  // that ran to its end and holds no scenarios) or may be the machine's. A failed export is never sure: `cue` exits 1 for a module it could not fetch
  // or a registry that did not answer as for an error in the commit's files, and no exit code or message tells them apart, so a skip saved for it
  // could hide a good commit for ever. It is inconclusive, and three tries end the bisect.
  const idsBy: Record<string, string[]> = {};
  const scenariosOf = (sha: string): { all?: Record<string, { flags?: string[]; slow?: boolean }>; why: string; sure: boolean } => {
    checkoutAt(sha);
    const sdir = `${bwt}/${appRel}/tests/scenarios`;
    let files: string[] = [];
    try { files = [...Deno.readDirSync(sdir)].filter((f) => f.name.endsWith(".cue")).map((f) => `${sdir}/${f.name}`).sort(); }
    catch (e) { return { why: `${sdir} could not be read (${e})`, sure: e instanceof Deno.errors.NotFound }; }
    if (!files.length) return { why: `${sdir} holds no scenarios`, sure: true };
    const r = sh(mise, ["x", "--", "cue", "export", ...files, "--out", "json"], `${bwt}/${appRel}`, Deno.env.toObject(), 3600);
    const why = `the scenarios of ${sha.slice(0, 8)} do not export (${(r.err || r.out).split("\n")[0]})`;
    if (!r.ok) return { why, sure: false };
    try {
      const all = JSON.parse(r.out).scenarios;
      if (all && typeof all === "object") idsBy[sha] = Object.keys(all);
      return all && typeof all === "object" ? { all, why: "", sure: true } : { why, sure: true };
    } catch { return { why, sure: false }; }
  };
  let ran = 0;
  // A yield is not recorded: the next bisect takes the same failed run up, on the verdicts kept.
  const stop = (why: string, record: "yes" | "no" = "yes") => {
    say(why);
    if (record !== "no" && !/yields/.test(why)) ledgerAppend(`${dir}/bisects.jsonl`, { of: failed.started, kind: sig.kind, names: sig.names, green: green.commit, failing: failed.commit, ran, fromRecords: 0, why });
    unlock(); Deno.exit(0);
  };
  // A check that ended without judging the commit (killed, no verdict, an unreadable one) leaves the run open for the next
  // bisect, twice; the third such check records the bisect as stopped, so one stuck run never holds back the later ones.
  const inconclusiveOf = (sha: string, why: string): never => {
    ledgerAppend(`${dir}/inconclusive.jsonl`, { of: failed.started, commit: sha, why, at: new Date().toISOString() });
    // A line that cannot be read is skipped and said; a file that cannot be read at all stops the bisect, recorded, rather than counting as no attempts.
    let tries: { of?: string }[];
    try { tries = jsonl(`${dir}/inconclusive.jsonl`, "inconclusive", true); }
    catch (e) { return stop(`${why}; ${dir}/inconclusive.jsonl could not be read (${e}): the bisect stops, no commit named`) as never; }
    if (tries.filter((r) => r.of === failed.started).length >= 3) return stop(`${why}: the third inconclusive check of run ${failed.started}, the bisect stops, no commit named`) as never;
    say(`${why}: the bisect stops unrecorded, to be run again`); unlock(); Deno.exit(1);
  };
  // A failure that flags, time or load decide is not the commit's: say so, bisect nothing.
  // The failed commit's scenarios as its runner reads them (the same CUE export, in the bisect's checkout at that commit),
  // asked only for a named rehearsal failure, the one case undecidable reads them for. A flag counts at any depth: the
  // scenario's flags, or a step's flag or unless. A tree whose scenarios do not export cannot say which failure a flag
  // decides: the bisect stops, recorded, so the next failed run is taken up.
  const specs = (() => {
    if (sig.kind !== "rehearsal" || !sig.names.length) return [];
    // A dry run holds no lock: it never touches the shared checkout, so it does not read the failed commit's scenarios.
    if (dry) { say(`dry run: the scenarios of ${failed.commit.slice(0, 8)} are not read (that needs the bisect's checkout), so whether a flag or time decides ${sig.names.join(", ")} is unknown: no plan, no culprit`); Deno.exit(0); }
    // Recorded and stopped: the scenarios could not be read, or do not say what the failure names.
    const unknown = (what: string): never => {
      const why = `${what}: which failures a flag decides is unknown, the bisect stops, no commit named`;
      say(why);
      ledgerAppend(`${dir}/bisects.jsonl`, { of: failed.started, kind: sig.kind, names: sig.names, green: green.commit, failing: failed.commit, ran: 0, fromRecords: 0, why });
      unlock(); Deno.exit(0);
    };
    const found = scenariosOf(failed.commit);
    if (!found.all) { if (!found.sure) inconclusiveOf(failed.commit, `${found.why}, so the failing commit is not judged`); unknown(found.why); }
    const all = found.all!;
    const missing = sig.names.filter((n) => !(n in all));
    if (missing.length) unknown(`${failed.commit.slice(0, 8)} has no scenario ${missing.join(", ")}`);
    const flagged = (v: unknown): boolean => Array.isArray(v) ? v.some(flagged) : v !== null && typeof v === "object" ? Object.entries(v).some(([k, x]) => ((k === "flag" || k === "unless" || k === "flags") && (Array.isArray(x) ? x.length > 0 : !!x)) || flagged(x)) : false;
    return Object.entries(all).map(([id, sc]) => ({ id, flags: flagged(sc), slow: sc.slow === true }));
  })();
  const never = undecidable(sig, text, specs, Deno.loadavg()[0], navigator.hardwareConcurrency, (failed.flaked as string[] | undefined) ?? []);
  if (never) {
    say(never);
    if (!dry) ledgerAppend(`${dir}/bisects.jsonl`, { of: failed.started, kind: sig.kind, names: sig.names, green: green.commit, failing: failed.commit, ran: 0, fromRecords: 0, why: never });
    unlock(); Deno.exit(0);
  }
  settle();
  // Before each check: yield to a run, or stop when a later run released or main went green for it.
  const halt = () => {
    const h = runHolder();
    const after = jsonl(`${state}/runs.jsonl`, "runs").slice(at + 1).find((r) => r.outcome === outcomes.released && r.commit);
    fetchOrigin(repo, runRef(app).args, 120);
    const since = (sh("git", ["--git-dir", repo, "log", "--first-parent", "--format=%H", `${failed.commit}..${mainRefOf(app)}`], undefined, {}, 60).out ?? "").split("\n").filter(Boolean).reverse();
    return stopsBisect(h, starter, h > 0 && sh("kill", ["-0", String(h)]).ok, after?.commit ?? null, fixedBy(since, sig, evidence()));
  };
  const fromRecords = list.filter((c) => known[c.sha] !== "unknown").length;
  let step = next(list, known), why = "";
  // Skipped at the start, not only before a later check: a run holds the lock, a later run released, or main is already green for the failure.
  if (!dry) { const h = halt(); if (h) stop(h); }
  // The check runs the old commits' code as this account, which a keyless rehearsal exists to keep from it: records only, nothing run.
  if (keyless || badAs) stop(`PRONTO_REHEARSE_AS is set: the bisect would run old commits' code as the release account, so it is skipped; no commit named`);
  const verdicts = (sha: string, v: string) => ledgerAppend(`${dir}/verdicts.v3.jsonl`, { commit: sha, kind: sig.kind, names: sig.names, verdict: v, at: new Date().toISOString() });
  // The failing check on a commit's tree: ONLY the failed scenarios, slowed as the rehearsal runs
  // them, in its own process group, with no time limit (a line every 5 minutes says it is still running).
  // A signal stops the check's group (TERM, then KILL after 30 s) and gives the lock back first, so a
  // later bisect never finds the checkout under a check still running.
  let group = 0;
  let verdictDir = "";
  for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] as const) {
    Deno.addSignalListener(signal, async () => {
      if (group) {
        sh("kill", ["-TERM", "--", `-${group}`], undefined, {}, 10);
        for (const t = Date.now(); sh("kill", ["-0", "--", `-${group}`], undefined, {}, 10).ok && Date.now() - t < 30_000;) await new Promise((r) => setTimeout(r, 1000));
        sh("kill", ["-KILL", "--", `-${group}`], undefined, {}, 10);
      }
      if (verdictDir) { try { Deno.removeSync(verdictDir, { recursive: true }); } catch { /* gone */ } }
      unlock();
      Deno.exit(130);
    });
  }
  const check = async (sha: string) => {
    const inconclusive = (why: string): never => inconclusiveOf(sha, why);
    // The commit's testability is decided here, from the tree's own files, before any setup or check (PRONTO-1732): a named check is judged only on
    // the named scenarios the tree has, and a tree where they cannot run is a skip, never good. Only a fact of the tree is saved as a skip.
    let only: string[] = [];
    if (sig.names.length) {
      const sc = scenariosOf(sha);
      // Only a file that is not there is a tree without verdicts; a stat that fails any other way is the machine's.
      const vfile = `${bwt}/${appRel}/tests/scenarios/verdict.ts`;
      let vwhy = "", vabsent = false;
      try { Deno.statSync(vfile); } catch (e) { if (e instanceof Deno.errors.NotFound) vabsent = true; else vwhy = `${vfile} could not be read (${e})`; }
      const plan = planCheck({ ids: sc.all ? Object.keys(sc.all) : null, writesVerdict: !vabsent, unsure: vwhy || (sc.all || sc.sure ? "" : sc.why) }, sig);
      if ("inconclusive" in plan) inconclusive(`${plan.inconclusive}, so ${sha.slice(0, 8)} is not judged`);
      if ("skip" in plan) { say(`${sha.slice(0, 8)}: skipped, ${plan.skip}`); return "skip"; }
      only = plan.only;
    } else checkoutAt(sha);
    // verdicts.v3.jsonl: a check runs its scenarios fresh (SCENARIOS_ALL) and as asked (no inherited ONLY), and a commit is good only when
    // the named scenarios ran and passed on it, so a verdict an earlier rule saved is never read again (PRONTO-683, PRONTO-1732).
    // Nothing inherited narrows or hands off the check (ONLY, ONLY_ABSENT, a SCENARIOS_QUEUE another run claims from), and
    // it runs without INTEGRATE_LOCAL_DRIVERS=all, so integrate@local never stamps the tree for a release (tests/slot.ts
    // stamps only in that mode); SLOW=1 and SCENARIOS_ALL=1 are what that mode would have given the scenarios.
    const inherited = Deno.env.toObject();
    // Nor a slot, stack or runner it was started under (STACK_SLOT, STACK_JOB, the stack's URL, GITHUB_ACTIONS, Studio's
    // INTEGRATE_K8S_SLOTTED): the check outlives the job that started it, so tests/slot.ts claims its own weight. Nor Studio's diagnostic STUDIO_K8S_ONLY, which ends integrate@k8s before Publish, nor STUDIO_K8S_CANDIDATE_REF,
    // which would publish another revision than the one checked out.
    // Nor a flag tester's settings (FLAGS_TESTER and the rest, cleared as the rehearsal clears them): the check runs the
    // flags as the stack has them locally.
    for (const k of Object.keys(inherited)) if (/^FLAG/.test(k)) delete inherited[k];
    for (const k of ["ONLY", "ONLY_ABSENT", "SCENARIOS_QUEUE", "SCENARIOS_VERDICT", "INTEGRATE_LOCAL_DRIVERS", "STACK_SLOT", "STACK_JOB", "STACK_WEIGHT", "APP_URL", "ORIGIN", "PRONTO_GATE_DIR", "STUDIO_K8S_ONLY", "STUDIO_K8S_CANDIDATE_REF", "GITHUB_ACTIONS", "INTEGRATE_K8S_SLOTTED"]) delete inherited[k];
    // A named check is judged on the scenarios' own verdict, in a directory of its own (no other user can take its path).
    verdictDir = only.length ? Deno.makeTempDirSync({ prefix: "bisect-verdict." }) : "";
    const env: Record<string, string> = { ...inherited, MISE_TRUSTED_CONFIG_PATHS: trustedPaths(inherited, Deno.realPathSync(`${bwt}/${appRel}`)), SLOW: "1", STACK_WAIT_MINUTES: "525600", SCENARIOS_ALL: "1", ...(only.length ? { ONLY: only.join(","), SCENARIOS_VERDICT: `${verdictDir}/verdict.json` } : {}) };
    // SCENARIOS_ALL=1: a named scenario runs whatever an older green record of the same inputs says (release runs no
    // longer refresh the selection cache, so it can be stale for exactly the scenario that failed).
    delete env.STACK_PRIORITY;
    const logf = `${dir}/${sha.slice(0, 8)}.log`;
    // What runs now (setup, then the check), in `group`: the beat says it is still going, and a run that takes the lock meanwhile stops it, its group TERM, then KILL after BISECT_GRACE.
    let what = "setup";
    let yielded = 0;
    const t0 = Date.now();
    const beat = setInterval(() => say(`${sha.slice(0, 8)}: ${what} still running, ${Math.round((Date.now() - t0) / 60_000)} min`), 5 * 60_000);
    const endGroup = (g: number) => {
      sh("kill", ["-TERM", "--", `-${g}`], undefined, {}, 10);
      setTimeout(() => sh("kill", ["-KILL", "--", `-${g}`], undefined, {}, 10), BISECT_GRACE);
    };
    const watch = setInterval(() => {
      const h = runHolder();
      if (yielded || !group || !stopsBisect(h, starter, h > 0 && sh("kill", ["-0", String(h)]).ok, null, null)) return;
      yielded = h;
      endGroup(group);
    }, BISECT_TICK);
    // The worktree is kept across checks, and only setup fetches what a moved pin needs (the PGlite runtime integrate@local loads), so a check without it fails on the missing runtime and would blame
    // an innocent commit. Setup first, in the same group, environment, beat and watch as the check, and under a ceiling (a download that never ends would hold the bisect's lock for ever); one that fails
    // judged nothing, so the commit is not judged, and one a run's lock stopped is a yield, never a try.
    {
      const sp = new Deno.Command("perl", { args: ["-e", "setpgrp(0,0); exec @ARGV or die $!", "--", ...lowPriority(["./saytw", "setup"], Deno.build.os)], cwd: `${bwt}/${appRel}`, env, clearEnv: true, stdin: "null", stdout: "piped", stderr: "piped" }).spawn();
      group = sp.pid;
      let capped = false;
      const cap = setTimeout(() => { capped = true; endGroup(sp.pid); }, SETUP_CEILING);
      const so = await sp.output();
      clearTimeout(cap);
      group = 0;
      Deno.writeFileSync(`${dir}/${sha.slice(0, 8)}.setup.log`, new Uint8Array([...so.stdout, ...so.stderr]));
      if (yielded || capped || !so.success) {
        clearInterval(beat); clearInterval(watch);
        if (verdictDir) { Deno.removeSync(verdictDir, { recursive: true }); verdictDir = ""; }
        if (yielded) stop(stopsBisect(yielded, starter, true, null, null)!);
        inconclusive(`./saytw setup in the bisect's checkout of ${sha.slice(0, 8)} ${capped ? `ran past its ceiling (${SETUP_CEILING >= 60_000 ? `${Math.round(SETUP_CEILING / 60_000)} min` : `${Math.round(SETUP_CEILING / 1000)} s`}) and was ended` : `failed (exit ${so.code})`} (${dir}/${sha.slice(0, 8)}.setup.log), so the commit is not judged`);
      }
    }
    what = "check";
    ran++;
    const p = new Deno.Command("perl", { args: ["-e", "setpgrp(0,0); exec @ARGV or die $!", "--", ...lowPriority(["sh", "-c", b.command], Deno.build.os)], cwd: `${bwt}/${appRel}`, env, clearEnv: true, stdin: "null", stdout: "piped", stderr: "piped" }).spawn();
    group = p.pid;
    const f = Deno.openSync(logf, { write: true, create: true, truncate: true });
    await Promise.all([p.stdout, p.stderr].map(async (st) => { for await (const c of st) f.writeSync(c); }));
    f.close();
    const { code } = await p.status;
    clearInterval(beat);
    clearInterval(watch);
    group = 0;
    // No file is no verdict; any other read error is the machine's.
    let unread = "";
    const named = only.length ? await readVerdict(`${verdictDir}/verdict.json`).catch((e) => { if (!(e instanceof Deno.errors.NotFound)) unread = String(e); return undefined; }) : undefined;
    if (verdictDir) { Deno.removeSync(verdictDir, { recursive: true }); verdictDir = ""; }
    if (yielded) stop(stopsBisect(yielded, starter, true, null, null)!);
    // A named check is judged by the scenarios' verdict alone: integrate@local also runs Premium and the other suites, so its exit can fail on
    // something that is not the named scenarios. An unnamed one is judged by its exit, and a command that never judged (killed by a signal, exit 3, 126, 127) is inconclusive too.
    const v = judge({ verdict: named, unread, code, only });
    if (v === "inconclusive") inconclusive(unread ? `the check on ${sha.slice(0, 8)} left a verdict that could not be read (${unread})` : !only.length ? `the check on ${sha.slice(0, 8)} ended without a verdict (exit ${code})` : !named ? `the check on ${sha.slice(0, 8)} left no scenario verdict` : `the check on ${sha.slice(0, 8)} did not run ${only.join(", ")} to an end (skipped, cached, run by another lane or failed on another scenario)`);
    // Good means every named scenario ran and passed: a tree that has only some of them can say bad when one it has fails, but when those pass nothing says the
    // others would have, so it is a skip (a fact of the tree), never good.
    if (v === "good" && only.length < sig.names.length) { say(`${sha.slice(0, 8)}: its tree lacks ${sig.names.filter((n) => !only.includes(n)).join(", ")}, so passing ${only.join(", ")} does not make it good`); return "skip"; }
    return v;
  };
  // The check must fail here on the failing commit too (an explicit failure: a pass or a timeout is
  // not), or there is nothing to bisect with. A release failure shows in the cloud (the rc preview),
  // and its range is told as it stands; a rehearsal failure that does not come back came from the
  // run's conditions (a service killed from outside, the machine), and no commit is named. The
  // failing commit's own ledger verdict stands for it.
  let greenSkip = false, greenRested = false, greenBad = false;
  let reproduced = true;
  if (!dry) {
    const failing = list.at(-1)!.sha;
    const same = (r: { commit: string; kind: string; names?: string[] }) => r.commit === failing && r.kind === sig.kind && (r.names ?? []).join(",") === sig.names.join(",");
    const mine = ledger().filter(same).at(-1)?.verdict;
    let v = mine;
    if (!v) { const h = halt(); if (h) stop(h); }
    if (!v) {
      say(`running the failing commit ${failing.slice(0, 8)} first: the check must fail here too`);
      v = await check(failing);
      verdicts(failing, v);
    }
    const not = unreproduced(sig.kind, v);
    reproduced = !not;
    if (not) { why = not; step = { range: sig.kind === "release" ? list : [] }; }
  }
  if (!dry && reproduced) {
    for (; "test" in step; step = next(list, known)) {
      { const h = halt(); if (h) stop(h); }
      say(`running ${(step.test as { sha: string }).sha.slice(0, 8)} (${sig.names.length ? `ONLY=${sig.names.join(",")}` : "the whole check"})`);
      const v = await check((step.test as { sha: string }).sha);
      known[(step.test as { sha: string }).sha] = v;
      verdicts((step.test as { sha: string }).sha, v);
      say(`${(step.test as { sha: string }).sha.slice(0, 8)}: ${v}`);
    }
    // What the search ends on rests on the commit before the list, the last release's, when it starts at the list's first commit: good only if that tree has every
    // named scenario and they passed there (PRONTO-1732). The ledger's own line for it is used when there is one, else one check. A tree that lacks them is a skip: the result is
    // a range, and the fault may be older than the release. A failed export is inconclusive, as in any check.
    if (sig.names.length && ("culprit" in step || "range" in step)) {
      const head = "culprit" in step ? [step.culprit as { sha: string }] : step.range as { sha: string }[];
      if (head[0].sha === list[0].sha) {
        let v = ledger().filter((r) => r.commit === green.commit && r.kind === sig.kind && (r.names ?? []).join(",") === sig.names.join(",")).at(-1)?.verdict as string | undefined;
        if (!v) {
          { const h = halt(); if (h) stop(h); }
          say(`confirming the last release's commit ${green.commit.slice(0, 8)} (ONLY=${sig.names.join(",")})`);
          v = await check(green.commit);
          verdicts(green.commit, v);
          say(`${green.commit.slice(0, 8)}: ${v}`);
        }
        greenRested = true;
        if (v === "bad") { greenBad = true; why = `the last release's commit ${green.commit.slice(0, 8)} fails ${sig.names.join(", ")} too: no commit named`; step = { range: [] }; }
        if (v === "skip") { greenSkip = true; step = { range: head }; }
      }
    }
  } else if ("test" in step) {
    // What the records leave: the commits the search would test, each answered "bad" to show the bound.
    const plan: string[] = [];
    const copy = { ...known };
    for (let s = step; "test" in s && plan.length < 8; s = next(list, copy)) { const t = s.test as { sha: string; pr: number | null }; plan.push(`${t.sha.slice(0, 8)}${t.pr ? ` (#${t.pr})` : ""}`); copy[t.sha] = "bad"; }
    say(`records cover ${fromRecords} of ${list.length}; would run the check (${sig.names.length ? `ONLY=${sig.names.join(",")}` : "whole"}, SLOW=1) on ${plan[0]} first, about ${Math.ceil(Math.log2(list.length))} checks at most (if each said bad: ${plan.join(", ")})`);
  }
  // A dry run checks nothing, but the ledger may already hold the release's commit: what a real run would do with it is said, and when it holds nothing, that the result is not final.
  if (dry && sig.names.length && ("culprit" in step || "range" in step)) {
    const head = "culprit" in step ? [step.culprit as { sha: string }] : step.range as { sha: string }[];
    if (head[0].sha === list[0].sha) {
      const v = ledger().filter((r) => r.commit === green.commit && r.kind === sig.kind && (r.names ?? []).join(",") === sig.names.join(",")).at(-1)?.verdict as string | undefined;
      greenRested = !!v;
      if (!v) say(`unless the last release's commit ${green.commit.slice(0, 8)} fails ${sig.names.join(", ")} or could not run every one of them: a real run checks it before it names anyone`);
      if (v === "bad") { greenBad = true; why = `the last release's commit ${green.commit.slice(0, 8)} fails ${sig.names.join(", ")} too: no commit named`; step = { range: [] }; }
      if (v === "skip") { greenSkip = true; step = { range: head }; }
    }
  }
  // A damaged verdict line could be newer evidence for a commit this result rests on (a lost "good" leaves an older "bad" standing): nobody is named, nothing recorded.
  if ("culprit" in step || greenSkip || greenBad) { ledger(); if (verdictDoubt(lastLedger.records, lastLedger.lines, lastLedger.damaged, sig, greenRested ? [...list.map((c) => c.sha), green.commit] : list.map((c) => c.sha))) stop(`a damaged line of ${dir}/verdicts.v3.jsonl sits after verdicts this result rests on: it may hold a newer verdict of a commit, so no commit is named (${"culprit" in step ? `${(step.culprit as { sha: string }).sha.slice(0, 8)} stands as the culprit on the readable ones` : "the result stands on the readable ones"}); nothing recorded`, "no"); }
  const result: Record<string, unknown> = { of: failed.started, kind: sig.kind, names: sig.names, green: green.commit, failing: failed.commit, ran, fromRecords, ...(why ? { why } : {}), ...(damageList().length ? { damaged: damageList() } : {}) };
  if ("culprit" in step) {
    const c = step.culprit as { sha: string; pr: number | null; branch: string | null; subject: string };
    Object.assign(result, { culprit: c.sha, pr: c.pr, branch: c.branch, subject: c.subject });
    say(`culprit ${c.sha.slice(0, 8)} ${c.subject}`);
  } else if ("range" in step && (step.range as unknown[]).length) {
    const range = step.range as { sha: string; pr: number | null }[];
    result.range = range.map((c) => c.sha);
    if (greenSkip) { result.olderThanRelease = true; say(`the last release's commit ${green.commit.slice(0, 8)} could not run every named scenario: the fault may also be older than that release`); }
    say(`narrowed to ${range.map((c) => `${c.sha.slice(0, 8)}${c.pr ? ` (#${c.pr})` : ""}`).join(", ")}`);
    // A skip is a commit the named scenarios cannot run on: it was not tested, so the range names no single commit. The commit that added the scenarios
    // is a note beside the range (they fail there, earlier commits cannot run them), never a verdict.
    const chain = greenSkip ? [{ sha: green.commit, pr: null }, ...range] : range;
    const skipped = chain.filter((c) => (greenSkip && c.sha === green.commit) || known[c.sha] === "skip");
    if (skipped.length) {
      result.skipped = skipped.map((c) => c.sha);
      say(`not tested (the named scenarios cannot run there): ${skipped.map((c) => c.sha.slice(0, 8)).join(", ")}`);
      // The exports of each commit decide it (never a text search: `boom` is in `boomerang`); a tree whose export cannot be read says nothing, and then there is no note.
      const idsOf = (sha: string): string[] | undefined => { try { return idsBy[sha] ?? (scenariosOf(sha).all ? idsBy[sha] : undefined); } catch { return undefined; } };
      const hasIds = (sha: string) => { const ids = idsOf(sha); return ids ? Object.fromEntries(sig.names.map((n) => [n, ids.includes(n)])) : undefined; };
      // Only when the release's commit could not run them: after a good commit an id may have been gone for a while and back. A dry run never moves the shared checkout.
      const has = greenSkip && !dry ? Object.fromEntries(range.map((c) => [c.sha, hasIds(c.sha)])) : {};
      const added = greenSkip && !dry ? addedBy(range, known, sig.names, has, hasIds(green.commit)) : [];
      if (added.length) { result.added = added; for (const a of added) say(`${a.sha.slice(0, 8)} added ${a.scenario}, which fails there; earlier commits cannot run it`); }
    }
  }
  if (dry) { say("dry: nothing run, told or written"); Deno.exit(0); }

  // Told, once per culprit: the pull request (a comment) and a session (a notes file the session
  // reads: the author's when the PR body names one, else the lead's), and a macOS notification.
  const prior = bisects;
  const said = prior.some((x) => x.culprit && x.culprit === result.culprit && x.notified);
  if (!result.culprit && (result.range || why) && !quiet) {
    result.notified = tellNote(notify, `release-cron (${app}) failed ${failed.started} on ${failed.commit.slice(0, 8)} (${sig.kind}${sig.names.length ? `: ${sig.names.join(", ")}` : ""}). Bisect: ${why || "no commit left to test"}. ${result.range ? `${result.olderThanRelease ? "The fault is in one of these, or older than the last release (its tree could not run every named scenario)" : "The culprit is one of"}: ${list.filter((c) => (result.range as string[]).includes(c.sha)).map((c) => `${c.sha.slice(0, 8)}${c.pr ? ` #${c.pr}${c.branch ? ` ${c.branch}` : ""}` : ""}`).join(", ")}.${result.skipped ? ` Not tested, the named scenarios cannot run there: ${(result.skipped as string[]).map((x) => x.slice(0, 8)).join(", ")}.` : ""}${(result.added as { sha: string; scenario: string }[] | undefined)?.map((a) => ` ${a.sha.slice(0, 8)} added ${a.scenario}, which fails there; earlier commits cannot run it.`).join("") ?? ""}` : "No commit is blamed: look at what else ran on the machine then."} Log: ${state}/runs/${failed.started}.log`, `release-cron-bisect-${failed.started.replace(/[^0-9A-Za-z-]/g, "")}.md`, "release-cron bisect") || undefined;
  }
  if (result.culprit && result.pr && !said && !quiet) {
    const info = prInfo(slug, result.pr as number);
    const msg = `release-cron (${app}) failed ${failed.started} on ${failed.commit.slice(0, 8)} (${sig.kind}${sig.names.length ? `: ${sig.names.join(", ")}` : ""}). Bisecting main since the last release ${green.commit.slice(0, 8)} names ${(result.culprit as string).slice(0, 8)}, PR #${result.pr}${result.branch ? ` (${result.branch})` : ""} ${info.title}. ${ran} checks run, ${fromRecords} commits settled earlier. Bisect only reports; nothing is reverted. Log: ${state}/runs/${failed.started}.log`;
    result.notified = tellPr(slug, notify, result.pr as number, info, msg, `release-cron-bisect-${failed.started.replace(/[^0-9A-Za-z-]/g, "")}.md`, `PR #${result.pr}${result.branch ? ` (${result.branch})` : ""} broke release-cron ${app}`);
  }
  tellDamage();
  ledgerAppend(`${dir}/bisects.jsonl`, result);
  // In runs.jsonl beside the runs, for `report`; its own outcome, which no rule of the schedule reads.
  ledgerAppend(`${state}/runs.jsonl`, { app, started: local(Date.now()), steps: {}, outcome: outcomes.bisect, commit: failed.commit, detail: { bisect: result } });
  say(bisectLine(result as Parameters<typeof bisectLine>[0]));
  unlock();
  Deno.exit(0);
}

// The run's worktree, at main: its own checkout, never one a person or a session works in.
const { ref, args: refArgs, commit: pinned } = runRef(app, Deno.env.get("RELEASE_CRON_REF") || undefined);
function worktree() {
  // The repository of the checkout that is there. A folder with no repository behind its `.git` (gone, or pointing at a repository that is gone) is retired and made again
  // through this script's own repository; any other failure is thrown, never a reason to delete (install calls this without the run's lock). A folder with no `.git` is retired too.
  let repo = "";
  if (exists(`${wt}/.git`)) {
    const found = sh("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], wt, {}, 30);
    if (found.ok && found.out) repo = leaveOtherRepository(wt);
    else if (/not a git repository|invalid gitfile|not a valid/i.test(found.err)) { console.error(`release-cron: ${wt} has no repository behind it (${found.err}): made again`); retireWorktree(wt); }
    else throw new Error(`git rev-parse in ${wt}: ${found.err || found.out}`);
  } else if (exists(wt)) { console.error(`release-cron: ${wt} is no checkout (no .git): made again`); retireWorktree(wt); }
  if (!repo) repo = ownRepository();
  // A RELEASE_CRON_REF that names no run: nothing runs, the lock goes and the state stays as it was (a failed run would write `last` with no commit).
  const refuseRef = (why: string) => { console.error(`${local(Date.now())} ${app}: RELEASE_CRON_REF ${why}: nothing run, the state as it was`); dropLock(); Deno.exit(1); };
  // A 7 to 39 character hex id is no commit for this run: it is a branch of origin of that name or it is refused.
  if (!pinned && /^[0-9a-f]{7,39}$/i.test((Deno.env.get("RELEASE_CRON_REF") ?? "").replace(/^origin\//, ""))) {
    const short = (Deno.env.get("RELEASE_CRON_REF") ?? "").replace(/^origin\//, "");
    const br = sh("git", remote(["--git-dir", repo, "ls-remote", "--heads", "origin", `refs/heads/${short}`]), undefined, {}, 60);
    if (!br.ok || !br.out) refuseRef(`${short} ${br.ok ? "is no branch of origin: give the full 40-character id of a commit on main" : gitFailedWhy("git ls-remote", br.code, br.err)}`);
  }
  { const f = fetchOrigin(repo, refArgs); if (!f.ok) throw new Error(gitFailedWhy("git fetch origin", f.code, f.err || f.out)); }
  // A commit named by RELEASE_CRON_REF must be on the main just fetched: else nothing runs, and `last` is never written (a failed run would write it with no commit).
  if (pinned) {
    const on = sh("git", ["--git-dir", repo, "merge-base", "--is-ancestor", pinned, mainRefOf(app)], undefined, {}, 60);
    if (!on.ok) { refuseRef(`${pinned.slice(0, 8)} ${on.code === 1 ? "is not on main" : gitFailedWhy("git merge-base --is-ancestor", on.code, on.err)}`); }
  }
  for (const old of oldWts) retireWorktree(old);
  // -f: the registration of a checkout that was removed (git still lists it as missing) is taken over, not refused.
  if (!exists(`${wt}/.git`)) { Deno.mkdirSync(share, { recursive: true }); must("git", ["--git-dir", repo, "worktree", "add", "-f", "-q", "--detach", wt, ref]); }
  must("git", ["checkout", "-q", "--detach", "-f", ref], wt);
  // Clean as main is; what git ignores (builds, caches) is kept, as in any checkout.
  must("git", ["clean", "-ffdq"], wt);
  trust(`${wt}/${appRel}`);
  return must("git", ["rev-parse", "HEAD"], wt);
}

// The app's release and opt-in, read from CUE as prod-watch reads them, held to #Cron with its defaults
// (release_cron_plugin.cue): the three files alone, as the whole package takes a minute to export.
function config(dir: string) {
  const appDir = `${dir}/${appRel}`;
  const registry = Deno.readTextFileSync(`${appDir}/.mise.toml`).match(/^CUE_REGISTRY\s*=\s*['"]([^'"]+)['"]/m)?.[1];
  // The app's own cue, run through mise there: pronto's runtime puts its memory-budget wrapper first
  // (`mise which cue` names it), and the wrapper finds the real cue on the PATH mise gives it; called by
  // its path from a run's own PATH, it finds none (seen with an older pronto runtime). Its memory claim is the
  // run's own (STACK_PRIORITY=release), ahead of the pull requests' evaluations in the budget's line.
  const cue = (args: string[]) => must(mise, ["exec", "--", "cue", ...args], appDir, { STACK_PRIORITY: "release", ...(registry ? { CUE_REGISTRY: registry } : {}) }, 900);
  // An app with no GCP in its release.cue, or no release.cue (a releaseCron.target of kind command, as Bonk Chess on its
  // node since PRONTO-205), has no Cloud Run release: only its opt-in is read.
  // release.cue is loaded whenever the app has one, for the facts the cron's steps share with it (an app's node, its kubeconfig:
  // stated once there); its GCP is read only where it declares one.
  const has = exists(`${appDir}/release.cue`);
  const own = has && /^GCP:/m.test(Deno.readTextFileSync(`${appDir}/release.cue`));
  const { gcp, cron } = JSON.parse(cue(["export", ...(has ? ["release.cue"] : []), "release_cron.cue", "release_cron_plugin.cue", "-e", own ? "{gcp: GCP, cron: releaseCron}" : "{cron: releaseCron}", "--out", "json"]));
  if (!gcp && cron.target.kind === "cloud-run") throw new Error(`${appRel} has no GCP in a release.cue and its releaseCron names no target: nothing to release`);
  return { gcp, cron: { ...cron, watch: cron.watch?.length ? cron.watch : [appRel] } };
}

if (verb === "install") {
  // On actions nothing is installed: the app's workflow is the scheduler.
  if (config(top).cron.scheduler.kind === "actions") {
    console.log(`${label}: nothing to install: releaseCron.scheduler is actions, so the app's workflow runs \`release-cron.ts ${app} run\` itself`);
    Deno.exit(0);
  }
  refuseWhileRunning("install");
  const head = worktree();
  const { cron } = config(wt);
  // The scheduler's environment is bare: the tools the run calls by name are found as the app's mise finds
  // them, and sayt's own mise (which ./saytw installs) is on its PATH for `mise trust`.
  const path = [...new Set([mise.replace(/\/mise$/, ""), `${home}/.local/share/mise/shims`, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])].join(":");
  // gcloud's `pronto` configuration, never this Mac's default one, which is the owner's other work
  // and asks to sign in again where launchd cannot answer (integrate@local's check-secrets).
  const env = { PATH: path, HOME: home, ...schedulerEnv(Deno.env.toObject()) };
  const job = { label, program: Deno.execPath(), args: ["run", "-A", `${wt}/${appRel}/release-cron/release-cron.ts`, app, "run"], poll: cron.poll, exitTimeout: stopOf(cron).exitTimeout };
  if (cron.scheduler.kind === "systemd") {
    const u = systemdUnits({ ...job, log: `${state}/systemd.log`, env });
    Deno.mkdirSync(`${home}/.config/systemd/user`, { recursive: true });
    Deno.writeTextFileSync(`${units}.service`, u.service);
    Deno.writeTextFileSync(`${units}.timer`, u.timer);
    must("systemctl", ["--user", "daemon-reload"]);
    must("systemctl", ["--user", "enable", "--now", `${label}.timer`]);
  } else {
    Deno.mkdirSync(`${home}/Library/LaunchAgents`, { recursive: true });
    Deno.writeTextFileSync(agent, plist({ ...job, log: `${state}/launchd.log`, env }));
    sh("launchctl", ["bootout", `gui/${uid}/${label}`]);
    must("launchctl", ["bootstrap", `gui/${uid}`, agent]);
  }
  console.log(`${label}: a run ${cron.gap} min after the last release, checked every ${cron.poll} min, from ${wt} (main ${head.slice(0, 8)}); ${cron.rehearsal.ceiling ? `the rehearsal's ceiling is ${cron.rehearsal.ceiling} min after its slot, no other step has a time limit` : "no step has a time limit"}`);
  Deno.exit(0);
}
if (verb !== "run") throw new Error(`${verb}: run, install, uninstall, pause, resume, status, report or bisect`);

// --- A run. ---
// The script as this process loaded it: a run that finds it changed on main runs main's (below).
const here_ = (f: string) => { try { return Deno.readTextFileSync(`${here}${f}`); } catch { return ""; } };
const loaded = ["release-cron.ts", "cron.js"].map(here_).join("\0");
const t0 = Date.now();
const started = local(t0);
// RELEASE_CRON_DRY: read before any scheduling decision (mutates, cron.js); `android` runs only the android step, ending dry as well.
const dry = Deno.env.get("RELEASE_CRON_DRY");
let out: Deno.FsFile | undefined;
const log = (b: Uint8Array) => (out ??= Deno.openSync(`${state}/runs/${started}.log`, { write: true, create: true, append: true })).writeSync(b);
const enc = new TextEncoder();
const say = (s: string) => { const l = `release-cron: ${Math.round((Date.now() - t0) / 1000)}s ${s}\n`; log(enc.encode(l)); Deno.stdout.writeSync(enc.encode(l)); };
let head = "";
let gcp: { name: string; service: string; project: string; region: string; domain?: string; rehearsal?: { job: string } } | undefined;
type Command = { release: string[]; preRelease?: string[]; serving: string[]; markVerified?: string[]; servingAfterRelease: boolean; origin: string; preview?: { up: string[]; reach?: string[]; down: string[]; origin: string; when?: "after" | "first" | "beside" } };
let cron!: { stop?: { grace: number; teardown: number; margin: number }; steps: { prepare: string; slot: string; rehearse: string; android: string; preview: string; beside: string; preRelease: string; release: string; confirm: string; error: string }; scheduler: { kind: string }; target: ({ kind: "command" } & Command) | { kind: "cloud-run" }; rehearsal: { command: string[] | null; slot: boolean; holder: string; ceiling?: number; select: "off" | "shadow" | "on" }; android?: { command: string[] }; notify: Notify; hooks: { on: string; command: string[] }[]; flagsReleased: string[] | null; gap: number; poll: number; watch: string[]; ready: string[]; holder: string; bisect: { command: string }; probes: Record<string, { path: string; agent?: string; status: number; has: string[]; location?: string; preview?: false }> };
let before: string | null = null;
const steps: Record<string, number> = {};
let mark = Date.now();
// While the rehearsal and the preview overlap (preview `when: "beside"`) neither is a step of its own: both are the one
// step "rehearse+preview", their wall time, so `report`'s sum of the steps counts the time once.
let overlap = false;
const step = (name: string) => { if (overlap) return; steps[name] = Math.round((Date.now() - mark) / 1000); mark = Date.now(); };
const run: Record<string, unknown> = { app, started, steps };
// The release-active file: written whole to a temporary file then renamed, so a reader never sees half.
const activePath = Deno.env.get("RELEASE_ACTIVE") ?? `${home}/.cache/pronto/release-active`;
const active = (phase: string) => {
  if (overlap) return;
  try {
    // One file for the machine: another app's live run keeps it (releases of different apps run in
    // parallel); this run takes it at its next phase once that run is gone.
    const other = (() => { try { return Number(JSON.parse(Deno.readTextFileSync(activePath)).pid); } catch { return 0; } })();
    if (other > 0 && other !== Deno.pid && sh("kill", ["-0", String(other)]).ok) return;
    Deno.mkdirSync(activePath.replace(/\/[^/]*$/, ""), { recursive: true });
    Deno.writeTextFileSync(`${activePath}.${Deno.pid}.tmp`, activeLine(app, Deno.pid, started, phase));
    Deno.renameSync(`${activePath}.${Deno.pid}.tmp`, activePath);
  } catch (e) { say(`release-active not written: ${(e as Error).message}`); }
};
// Previews not yet torn down (up to the end of their `down`), and whether a signal has come.
let previews = 0, interrupted = false;
// The scenarios the rehearsal's or the release's output named as flaked (passed only on their one retry), and whether they were told.
let flaked: string[] = [];
let flakedTold = false;
// A flake is told to the PR that added or last changed the scenario, once per scenario (its own ledger, apart from the new-feature one):
// the rerun is never a fix. end() calls it last, after the run's record (which holds run.flaked, for the bisect's undecidable) and `last` are
// written, because each notice can take minutes (two gh calls of up to 120 s), and a run killed meanwhile must still have left its record.
// Its lock is dropped only after the notices, so a run killed then keeps it; the next run takes over the lock of a dead run. The gh calls are
// synchronous, so a signal that arrives during the notices is not seen until they finish (no `await` between them: the signal handler would call
// end() again and write a second record). A run already stopped by a signal tells no one. It never throws: whatever is wrong is said, and the run ends.
const tellFlaked = () => {
  if (!flaked.length || flakedTold || !mutates(dry) || !head || interrupted) return;
  flakedTold = true;
  try {
    const repo = must("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], gitHere());
    const slug = must("git", ["--git-dir", repo, "remote", "get-url", "origin"]).replace(/^.*[:/]([^/:]+\/[^/]+?)(\.git)?$/, "$1");
    const ledger = `${state}/flaked.jsonl`;
    const merged = merges(must("git", ["--git-dir", repo, "log", "--first-parent", "--format=%H %s", "-200", head]).split("\n"));
    const touched = Object.fromEntries(flaked.map((name) => [name, Object.fromEntries(merged.map((m: { sha: string }) => [m.sha, sh("git", ["--git-dir", repo, "diff", "--name-only", `${m.sha}^1`, m.sha, "--", `${appRel}/tests/scenarios/${name}.cue`]).out !== ""]))]));
    for (const f of flakeNotices(flaked, merged, touched, jsonl(ledger, "flaked"))) try {
      const info = prInfo(slug, f.pr);
      const msg = `release-cron (${app}): the scenario ${f.scenario} (added or last changed by PR #${f.pr}${f.branch ? `, ${f.branch}` : ""}) flaked, and passed only on its one rerun. Fix it at its cause: the rerun is never a fix. Log: ${state}/runs/${started}.log`;
      const told = tellPr(slug, cron.notify, f.pr, info, msg, `release-cron-flaked-${f.scenario.replace(/[^0-9A-Za-z-]/g, "")}.md`, `scenario ${f.scenario} (PR #${f.pr}) flaked in release-cron ${app}`);
      // Whatever reached someone besides the log is recorded, so it is not told again; a notice that fails leaves the others and the run's end alone.
      if (told.split(", ").some((t) => t && t !== "logged")) ledgerAppend(ledger, { ...f, told, at: local(Date.now()) });
    } catch (e) { say(`flaked scenario ${f.scenario} not told: ${(e as Error).message.split("\n")[0]}`); }
  } catch (e) { say(`flaked scenarios not told: ${(e as Error).message.split("\n")[0]}`); }
};
// A rehearsal with no verdict (exit 3 and the other noVerdictExit codes) releases nothing and starts no bisect, so nobody else would learn of it: the lead is told, once for a commit and exit (the same
// commit retried on the next run says no more; a new commit, or another exit, tells again). A run stopped by a signal tells no one (its rehearsal's 128 and above is the stop's doing), nor does a dry run.
const tellNoVerdict = (why: string, code: number) => {
  if (!mutates(dry) || !head || interrupted) return;
  const told = `${state}/noverdict-told`;
  const key = `${head} ${code}`;
  try { if (Deno.readTextFileSync(told) === key) return; } catch { /* none yet */ }
  tellNote(cron.notify, `release-cron (${app}): ${why} (${head.slice(0, 8)}). It is retried on the next run; nothing is bisected.`, `release-cron-noverdict-${app}.md`, `release-cron ${app}: a rehearsal gave no verdict`);
  try { Deno.writeTextFileSync(told, key); } catch { /* the next run may tell again */ }
};
const end = (outcome: string, why = "", code = 0, cause = "") => {
  // After a signal, whatever the run reaches is the stop's doing, not a verdict (cron.js endWhenInterrupted): no gap, no bisect.
  const mapped = endWhenInterrupted(interrupted, outcome);
  if (mapped !== outcome) { why = `${outcome}: ${why}`; outcome = mapped; code = 130; cause = "signal"; }
  // The machine is given back first, whatever the outcome; only a file this run wrote is removed.
  try { if (JSON.parse(Deno.readTextFileSync(activePath)).pid === Deno.pid) Deno.removeSync(activePath); } catch { /* none, or not ours */ }
  Object.assign(run, { outcome, why: why || undefined, ...(cause ? { cause } : {}), ended: local(Date.now()) });
  if (flaked.length) run.flaked = flaked;
  // Inside the steps: the rehearsal's and the release's own records of this commit, since this run began.
  if (run.commit && (cron && (cron.steps.rehearse in steps || cron.steps.beside in steps || cron.steps.release in steps))) {
    const d = detail(jsonl(`${home}/.cache/pronto/rehearsals/${app}.jsonl`), gcp ? jsonl(`${home}/.cache/pronto/releases/${gcp.name}.jsonl`) : [], run.commit, new Date(t0).toISOString());
    run.detail = d;
    if (d.rehearsal) run.rehearsal = d.rehearsal;
  }
  const l = line(run);
  Deno.writeTextFileSync(`${state}/release-cron.log`, l + "\n", { append: true });
  ledgerAppend(`${state}/runs.jsonl`, run);
  // `last`: the end, the gap, the commit it failed on or "-" (retry, cron.js) and the commit it tried (behind, cron.js).
  if (spaced(outcome)) Deno.writeTextFileSync(`${state}/last`, `${Date.now()} ${(run.gap as number | undefined) ?? 60} ${lastFields(outcome, run.commit as string | undefined).join(" ")}`);
  say(l);
  // A failed run starts its bisect as it ends, after the machine was given back above, so it never holds
  // release-active.
  const bisects = outcome === outcomes.failed && !!run.commit && !Deno.env.get("RELEASE_CRON_NO_BISECT");
  // Never in the cd job's foreground, which held pronto-release, and with it every release, for the
  // bisect's hours (a bisect once held it for hours): its own process in its own session, run from the run's
  // worktree (the job's checkout is the next job's), `gh` with the owner's login, not the job's token,
  // and out of the runner's reach (an empty RUNNER_TRACKING_ID: the runner ends a job's leftovers by it).
  const bisectEnv = () => {
    const env: Record<string, string> = { ...Deno.env.toObject(), RELEASE_CRON_NO_BISECT: "1", RELEASE_CRON_BISECT_BY: String(Deno.pid), RUNNER_TRACKING_ID: "" };
    delete env.STACK_PRIORITY; // the pull requests' pool, never the release lane
    for (const k of ["GH_TOKEN", "GITHUB_TOKEN", "CLOUDSDK_CONFIG", "GOOGLE_APPLICATION_CREDENTIALS", "CLOUDSDK_AUTH_CREDENTIAL_FILE_OVERRIDE", "GOOGLE_GHA_CREDS_PATH"]) delete env[k];
    return env;
  };
  const script = exists(`${wt}/${appRel}/release-cron/release-cron.ts`) ? `${wt}/${appRel}/release-cron/release-cron.ts` : `${here}release-cron.ts`;
  if (bisects && (keyless || badAs)) say("PRONTO_REHEARSE_AS is set: the bisect is not started (it would run old commits' code as the release account)");
  else if (bisects) {
    let bisectBusy = false;
    // Tests set RELEASE_CRON_OS (and RELEASE_CRON_MOUNTINFO, a mount table of their own) to take the Linux path on another machine.
    const hostOs = Deno.env.get("RELEASE_CRON_OS") ?? Deno.build.os;
    let program = Deno.execPath();
    const env = bisectEnv();
    const logf = `${state}/bisect/bisect.log`;
    if (hostOs === "linux") env.XDG_RUNTIME_DIR ??= `/run/user/${uid}`;
    const ctl = (...a: string[]) => sh("systemctl", ["--user", ...a], undefined, { XDG_RUNTIME_DIR: env.XDG_RUNTIME_DIR! }, 5);
    const unitName = `${label}-bisect.service`;
    // A bisect still going (one the run before started) is left alone: a new start would empty its log, and systemd would refuse the name and the bisect be started again detached, beside it.
    if (hostOs === "linux" && bisectUnitState((() => { const r = ctl("show", unitName, "--property=LoadState,ActiveState,Result,ExecMainStatus"); return r.ok ? r.out : null; })()).state === "running") {
      say(`bisect: the unit ${unitName} of an earlier bisect is still going, so no other is started; its output is in ${logf}`);
      bisectBusy = true;
    } else if (hostOs === "linux") {
      // The bisect's unit does not get the runner service's mounts (the service maps its deno and mise over files that are empty elsewhere), so it runs what is real outside them: see bisectTools.
      const t = bisectTools(`${state}/bisect/bin`);
      for (const w of t.said) say(`bisect: ${w}`);
      if (t.deno) program = t.deno;
      if (t.deno || t.mise) env.PATH = `${state}/bisect/bin:${env.PATH ?? "/usr/bin:/bin"}`;
    }
    const argv = lowPriority([program, "run", "-A", script, app, "bisect"], hostOs);
    // On Linux in a unit of its own, so the run's unit ending (KillMode=mixed) does not kill it; where systemd-run is absent, has no user manager to ask or does not answer in 30 s, or on a Mac, detached as before.
    // systemd-run gets the whole environment (clearEnv, the names it passes on are bisectUnit's), with the runtime directory it finds the user manager by.
    let unit = false;
    if (hostOs === "linux" && !bisectBusy) {
      try {
        // The unit's output: a file of its own, empty and private for this bisect (it holds what the check prints).
        Deno.mkdirSync(`${state}/bisect`, { recursive: true });
        Deno.writeTextFileSync(logf, "", { mode: 0o600 });
        Deno.chmodSync(logf, 0o600);
        ctl("reset-failed", unitName); // a failed unit of an earlier bisect would keep the name
        const o = new Deno.Command("perl", { args: ["-e", "alarm shift; exec @ARGV or die $!", "30", "systemd-run", ...bisectUnit(label, argv, env, home, logf)], env, clearEnv: true, stdin: "null", stdout: "null", stderr: "piped" }).outputSync();
        unit = o.success;
        if (!unit) say(`bisect: systemd-run could not start its unit (${o.code === SIGALRM_EXIT ? "no answer in 30 s" : decode(o.stderr).trim().split("\n")[0] || `exit ${o.code}`}): started detached instead`);
      } catch (e) { say(`bisect: systemd-run could not be run (${(e as Error).message}): started detached instead`); }
      // A unit that dies at once (a program that cannot be run exits 126 or 127) says nothing but its exit, and the run's output is where it is looked for: a few seconds' look, never a failure of this run.
      if (unit) {
        try {
          let st = bisectUnitState(null);
          for (const t0 = Date.now(); Date.now() - t0 < 3000;) {
            sh("sleep", ["0.5"], undefined, {}, 5);
            const r = ctl("show", unitName, "--property=LoadState,ActiveState,Result,ExecMainStatus");
            st = bisectUnitState(r.ok ? r.out : null);
            if (st.state !== "running") break;
          }
          if (st.state === "failed") {
            const msg = `release-cron (${app}): the bisect of ${String(run.commit).slice(0, 8)} ended at once (${st.what}) in its unit ${unitName}, so no commit is named. Its output is in ${logf}.`;
            say(`bisect: ${msg}`);
            tellNote(cron.notify, msg, `release-cron-bisect-start-${app}.md`, `release-cron ${app}: the bisect did not run`);
            ctl("reset-failed", unitName);
          } else if (st.state === "unreadable") say(`bisect: its unit ${unitName} could not be read, so whether it started is unknown; its output goes to ${logf}`);
        } catch (e) { say(`bisect: its unit could not be read (${(e as Error).message}), so whether it started is unknown`); }
      }
    }
    if (!unit && !bisectBusy) try { new Deno.Command("perl", { args: ["-e", "use POSIX; setsid(); exec @ARGV or die $!", "--", ...argv], env, clearEnv: true, cwd: home, stdin: "null", stdout: "null", stderr: "null" }).spawn().unref(); } catch (e) { say(`bisect not started: ${(e as Error).message}`); }
  }
  // The last 50 runs' output kept.
  const logs = [...Deno.readDirSync(`${state}/runs`)].map((e) => e.name).sort();
  for (const old of logs.slice(0, -50)) Deno.removeSync(`${state}/runs/${old}`);
  tellFlaked();
  dropLock();
  Deno.exit(code);
};

// Two pauses, each enough alone and neither clearing the other, read here, before the lock, the fetch and any config, whatever ref the run was asked for: the private `paused` file (pause and resume write it) and the
// owner's latch, the folder the framework's owner keeps (cron.js latched, latchStop). The latch is never written or removed here, and nothing in the environment moves it (the tests run a copy of this script with
// the constant replaced). Where the folder and its parent do not exist the latch holds nothing.
if (exists(`${state}/paused`)) end(outcomes.skipped, "paused");
{
  const look = (p: string) => { try { const s = Deno.lstatSync(p); return { isDirectory: s.isDirectory, uid: s.uid, mode: s.mode }; } catch (e) { return e instanceof Deno.errors.NotFound ? "notfound" as const : "error" as const; } };
  const held = latchStop(look, latchDir, app, hasCdCue);
  // The reason is exactly `paused` (the cd job, the session driver and the board match it); the detail has a line of its own. A skipped run: no `failed`, no `last` (no gap), no bisect.
  if (held) { say(held); end(outcomes.skipped, "paused"); }
}

// The lock (takeLock): a directory holding the run's pid. A lock whose run is gone is
// taken over; one whose run lives means this run skips: launchd never overlaps its own job, and
// this keeps a run started by hand from overlapping it.
{
  const taken = takeLock();
  if (!taken.got) {
    // Logged as any run, but the lock is the other run's: left alone.
    const l = line({ app, started, steps: {}, outcome: outcomes.skipped, why: `run ${taken.pid} still going` });
    Deno.writeTextFileSync(`${state}/release-cron.log`, l + "\n", { append: true });
    console.log(l);
    Deno.exit(0);
  }
}
const [lastAt, lastGap, lastFailed, lastTried] = (() => { try { const [a, g, f, t] = Deno.readTextFileSync(`${state}/last`).trim().split(" "); return [Number(a), Number(g), f === "-" ? undefined : f, t === undefined ? (f === "-" ? undefined : f) : t === "-" ? undefined : t]; } catch { return [NaN, NaN, undefined, undefined]; } })();

// A git call whose failure is no answer (moved, judged): its name, exit code and the first `fatal:` or `error:` line of its
// stderr (else its first line), with any credentials of a URL in it cut out (`//token@host` is printed `//host`).
class GitFailed extends Error {}
const gitFailed = (what: string, r: { code: number; err: string }) => new GitFailed(gitFailedWhy(what, r.code, r.err));

// Not due: the wake ends here, with no line (it was no run). The gap is the config of the tree last
// run, kept beside its end; the first run has none.
{
  const [at, gap, failed] = [lastAt, lastGap, lastFailed];
  // After a failed run, main as the remote has it now (git ls-remote, no fetch): moved past the
  // failed commit by a change that concerns what failed (judged), the run starts without the gap. A git call that fails
  // is no answer (PRONTO-905): the wake says so on a line of its own (no outcome line: the drivers read none, and sleep), the lock is released, `retry` and `last` stay as they were, and the gap is waited (exit 0: a network blip is not a failed job).
  const moved = () => { const r = sh("git", remote(["ls-remote", "origin", "refs/heads/main"]), gitHere(), {}, 60); if (!r.ok) throw gitFailed("git ls-remote", r); return r.out.split(/\s/)[0] || null; };
  const early = () => {
    if (!failed) return false;
    try { const head = moved(); return retry(failed, head) && judged(failed, head!) !== null; }
    catch (e) {
      if (!(e instanceof GitFailed)) throw e;
      console.log(`${local(Date.now())} ${app}: main could not be read (${e.message}): the gap is waited`);
      dropLock();
      Deno.exit(0);
    }
  };
  // A run a CD job starts for a commit (RELEASE_CRON_NOW=1) has no gap to wait: the commit's push is its schedule.
  if (!Deno.env.get("RELEASE_CRON_NOW") && !Number.isNaN(at) && !due(Date.now(), at, Number.isNaN(gap) ? 60 : gap) && !early()) {
    dropLock();
    Deno.exit(0);
  }
}

// Whether main's change from the failed commit to `head` concerns what failed (cron.js's concerns): the
// first file that does and why, or null, and the run waits the gap. Judged once per failed commit and
// head (kept in <state>/retry), so the wakes in between fetch nothing; said once in launchd.log. A change
// that cannot be fetched or read is no verdict: it throws GitFailed (fail closed), nothing is kept.
function judged(failed: string, head: string): string | null {
  const memo = `${state}/retry`;
  try {
    const hit = memoHit(Deno.readTextFileSync(memo), failed, head);
    if (hit) return hit.verdict;
  } catch { /* not judged yet */ }
  const verdict = (() => {
    const common = sh("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], gitHere(), {}, 30);
    if (!common.ok || !common.out) throw gitFailed("git rev-parse", common);
    const fetched = fetchOrigin(common.out, runRef(app).args, 120);
    if (!fetched.ok) throw gitFailed("git fetch", fetched);
    const diff = sh("git", ["diff", "--name-only", "-z", "--no-renames", failed, head], gitHere(), {}, 60);
    if (!diff.ok) throw gitFailed("git diff", diff);
    const run = jsonl(`${state}/runs.jsonl`, "runs").reverse().find((r) => r.outcome === outcomes.failed && r.commit === failed);
    const text = (() => { try { return run ? Deno.readTextFileSync(`${state}/runs/${run.started}.log`) : ""; } catch { return ""; } })();
    const sig = signature(run?.why, text, run?.cause as string | undefined), flaked = flakedNames(text);
    const names = sig.names.filter((n) => !flaked.includes(n));
    // A SQL file and the failed scenarios: by what their newest green records touched, at `head`.
    const sqlHot = (file: string) => {
      const ledger = `${home}/.cache/pronto/scenarios/${app}`;
      const served: string[] = [];
      for (const n of names) {
        let newest: { at: number; served: string[] } | undefined;
        try {
          for (const e of Deno.readDirSync(ledger)) {
            if (!e.name.startsWith(`${n}.`)) continue;
            const at = Deno.statSync(`${ledger}/${e.name}`).mtime?.getTime() ?? 0;
            if (!newest || at > newest.at) newest = { at, served: JSON.parse(Deno.readTextFileSync(`${ledger}/${e.name}`)).served ?? [] };
          }
        } catch { return null; }
        if (!newest) return null;
        served.push(...newest.served);
      }
      const listed = sh("git", lsTreeArgs(head, appRel), gitHere(), {}, 60);
      if (!listed.ok) throw gitFailed("git ls-tree", listed);
      const sql: Record<string, string> = {};
      for (const f of listed.out.split("\n").filter((x) => x.endsWith(".sql"))) {
        const t = sh("git", ["show", `${head}:${f}`], gitHere(), {}, 60);
        if (!t.ok) throw gitFailed("git show", t);
        sql[f] = t.out;
      }
      const t = touched(served);
      return hotSql(sql, t.names, t.wild).includes(file);
    };
    const c = concerns(nulPaths(diff.out), appRel, { ...sig, names }, failedRehearsal(text), sqlHot);
    return c ? `${c.file}, ${c.why}` : null;
  })();
  Deno.writeTextFileSync(memo, `${failed} ${head} ${verdict ?? "-"}\n`);
  console.log(`${local(Date.now())} ${app}: main moved from the failed ${failed.slice(0, 8)} to ${head.slice(0, 8)}; ${verdict ? `retried without the gap: ${verdict}` : "nothing it changed concerns what failed: the gap is waited"}`);
  return verdict;
}

// The children running now (the rehearsal and the preview's `up` can run side by side), process group -> tag.
const children = new Map<number, string>();
// The wrapped children alive now, by tag: the wrapper's stop is asked only for these, with this run's app and pid.
const wrappedLive = new Map<string, number>();
const stopWrapped = () => { if (keyless) sh("/usr/bin/sudo", wrapStop(keyless.n, app, Deno.pid), undefined, {}, 60); };
// The ms a stopped child gets before KILL (STOP_GRACE), and TEARDOWN_GRACE: the rehearsal's grace when the driver itself stops it, and on a signal the extra time the driver waits. Neither is time for a preview's `down`, which a signal never stops.
// From releaseCron.stop (schema.cue), set once the config is read; a signal before that is given the schema's defaults (stopOf).
let STOP_GRACE = stopOf(undefined).grace * 1000, TEARDOWN_GRACE = stopOf(undefined).teardown * 1000;
// Stopped: every child's group stopped and gone (killed after a minute) before the run ends and its
// lock goes, so the next run never starts beside what this one started.
// The lock goes last (signalStep): after the children are gone (bounded) and a preview has finished its `up` and its `down` (not bounded: its remote
// operation is never cut off by a signal).
for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"] as const) {
  Deno.addSignalListener(signal, async () => {
    if (interrupted) return;
    interrupted = true;
    markCancelled();
    // The preview's `up` is never stopped (cancel's own rule, previewCheck): killing the local ssh would leave the node running
    // release@k8s while the preview's `down` starts on the same namespace. It runs to its end, the probes are skipped (`interrupted`),
    // `down` runs, and the lock waits for all of it (signalStep).
    const groups = [...children].filter(([, tag]) => tag !== "down" && tag !== "preview").map(([pgid]) => pgid);
    // Wrapped, the rehearsal runs in the keyless account, out of this account's reach: the wrapper stops it.
    if ([...wrappedLive.values()].some((n) => n > 0)) stopWrapped();
    for (const pgid of groups) stop(pgid, STOP_GRACE);
    for (const t = Date.now();;) {
      const s = signalStep(groups.some(reachable), previews, Date.now() - t, STOP_GRACE, TEARDOWN_GRACE);
      if (s === "done") break;
      if (s === "kill") for (const pgid of groups) if (reachable(pgid)) killAll(pgid);
      await new Promise((r) => setTimeout(r, 1000));
    }
    for (const [pgid, tag] of children) if (tag !== "preview" && reachable(pgid)) killAll(pgid);
    end(outcomes.stopped, signal, 130);
  });
}

// A child and everything it started, stopped by a signal: sayt makes a process group of
// its own, so the tree is read from ps (every descendant of the child) and each process and group
// in it is signalled. Its output, both streams, is kept in the run's log, each line given to `watch`.
type Proc = { pid: number; ppid: number; pgid: number; start: string };
// Every process as `ps` reads it, with the start time it had: a pid is only the same process while its start time is. A read that fails (`ps` exits nonzero, or lists nothing, not even this
// process) is null, never an empty list: nothing running and nothing known are not the same. It is tried 3 times before it is given up on (a read that hangs, once). Run in UTC and the C locale: the start time
// `ps` prints is local time in the locale's words, and a change of the machine's zone or language between two readings must not make a process look like another.
// A read that hangs is given PS_LIMIT seconds (not tried again: a `ps` that did not answer in that time is not asked three times over), so a stop's loop, which reads several times, is
// never held for minutes by one.
// The reads that decide a stop (what is left, what is reachable) are given one more try of PS_RETRY seconds when the first one hung: a machine under load answers late, and a stop that reads nothing
// is blind. The sampler (`record`) is not: it reads again in a second.
const PS_LIMIT = 5, PS_RETRY = 15, SIGALRM_EXIT = 142;
const psRows = (out: string): Proc[] | null => {
  const rows = out.split("\n").map((l) => /^\s*(\d+)\s+(\d+)\s+(\d+)\s+(.+?)\s*$/.exec(l)).filter((m): m is RegExpExecArray => !!m).map((m) => ({ pid: Number(m[1]), ppid: Number(m[2]), pgid: Number(m[3]), start: m[4] }));
  return rows.some((r) => r.pid === Deno.pid) ? rows : null;
};
let psRetryOff = false;
const procs = (tries = 3, limit = PS_LIMIT, retry = PS_RETRY): Proc[] | null => {
  for (let i = 0; i < tries; i++) {
    const o = sh("ps", ["-axo", "pid=,ppid=,pgid=,lstart="], undefined, { TZ: "UTC", LC_ALL: "C" }, limit);
    if (o.code === SIGALRM_EXIT) {
      if (retry && !psRetryOff) return procs(1, retry, 0);
      if (!retry) psRetryOff = true; // the retry hung too: the rest of this stop reads once, at PS_LIMIT
      return null;
    }
    if (!o.ok) continue;
    const rows = psRows(o.out);
    if (rows) return rows;
  }
  return null;
};
// The same read for the sampler, without blocking the event loop (the child's output is being relayed meanwhile): once, PS_LIMIT seconds, null when it failed or hung.
const procsAsync = async (): Promise<Proc[] | null> => {
  try {
    const o = await new Deno.Command("perl", { args: ["-e", "alarm shift; exec @ARGV or die $!", String(PS_LIMIT), "ps", "-axo", "pid=,ppid=,pgid=,lstart="], env: { TZ: "UTC", LC_ALL: "C" }, stdout: "piped", stderr: "null" }).output();
    return o.success ? psRows(decode(o.stdout).trim()) : null;
  } catch { return null; }
};
// The children that have ended (waited for), until the next child spawned with that pid: from then on a pid is free for any process, whose tree must never be read as the child's nor be
// signalled. A child that has not ended holds its pid, whatever its start time looks like.
const rootEnded = new Set<number>();
const rootIs = (root: number) => !rootEnded.has(root);
// The processes of `rows` that are one of `roots` or descend from one.
const descendants = (roots: number[], rows: Proc[]) => {
  const pids = new Set(roots);
  for (let grew = true; grew;) { grew = false; for (const r of rows) if (pids.has(r.ppid) && !pids.has(r.pid)) { pids.add(r.pid); grew = true; } }
  return rows.filter((r) => pids.has(r.pid));
};
const treeOf = (root: number, rows: Proc[]) => rootIs(root) ? descendants([root], rows) : [] as Proc[];
// The pids and groups of a child's tree now; empty when ps cannot be read.
const tree = (root: number) => { const rows = procs(); const mine = rows === null ? [] : treeOf(root, rows); return { pids: mine.map((r) => r.pid), groups: [...new Set(mine.map((r) => r.pgid))] }; };
const signalTree = (mine: Proc[], sig: string) => {
  for (const g of new Set(mine.map((r) => r.pgid))) sh("kill", [`-${sig}`, "--", `-${g}`], undefined, {}, 10);
  for (const r of mine) sh("kill", [`-${sig}`, String(r.pid)], undefined, {}, 10);
};
// With ps unreadable a child that has not ended is signalled by its own group (it made one: its pid is its group, and the pid is its own until it is waited for); an ended one is not signalled.
const send = (root: number, sig: string) => {
  const rows = procs();
  if (rows === null) { if (!rootEnded.has(root)) sh("kill", [`-${sig}`, "--", `-${root}`], undefined, {}, 10); return; }
  signalTree(treeOf(root, rows), sig);
};
const HEARTBEAT = 5 * 60_000;
// `grace`: ms before KILL. A signal gets a minute; a rehearsal stopped for the preview's failure or its ceiling gets more, so its own teardown
// (rehearse.ts's stacks, integrate@k8s's cluster) can finish.
// The tree is read before TERM and again every 250 ms while the grace runs: a child that ignores TERM and outlives its parent is re-parented, so the tree read
// after would no longer reach it. A child that is gone is one whose pid and start time are no longer there (`stillThere`): a pid taken again is never signalled.
// `blind`: a reading failed while the stop was under way, so what it holds may lack processes that exist: the run waits for the grace to end (`unknown`) before it believes nothing is left.
const reaches = new Map<number, { before: Proc[]; at: number; grace: number; blind: boolean }>();
const samplers = new Map<number, ReturnType<typeof setInterval>>();
// The tree of each running child, read while it runs (every RECORD_EVERY ms, one read each, never tried again), so a stop that comes after the root has exited still knows what the root left
// running: a stop reads the tree only while the root is there. What is kept is the processes in the root's tree now and those that descend from one read before and still there.
const seen = new Map<number, Proc[]>();
const RECORD_EVERY = 1000;
const record = async (root: number) => {
  while (children.has(root)) {
    const rows = await procsAsync();
    if (rows !== null) seen.set(root, descendants([...stillThere(seen.get(root), rows).map((q) => q.pid), ...(rootIs(root) ? [root] : [])], rows));
    await new Promise((r) => setTimeout(r, RECORD_EVERY));
  }
  seen.delete(root);
};
// Added to the child's reading: the processes now in its tree and those that descend from a process already read and still there (one that outlived its parent and started more).
const remember = (pgid: number) => {
  const r = reaches.get(pgid);
  if (!r) return;
  const rows = procs();
  if (rows === null) { r.blind = true; return; }
  const roots = stillThere(r.before, rows).map((q) => q.pid);
  if (rootIs(pgid)) roots.push(pgid);
  for (const q of descendants(roots, rows)) if (!r.before.some((b) => b.pid === q.pid && b.start === q.start)) r.before.push(q);
};
// The processes of the child read before its stop that are still there (every one when ps cannot be read).
const survivors = (pgid: number) => stillThere(reaches.get(pgid)?.before, procs());
const unknown = (pgid: number) => { const r = reaches.get(pgid); return !!r?.blind && Date.now() < r.at + r.grace; };
// Unreadable counts as alive for a child that has not ended: nothing is known to be gone.
const reachable = (pgid: number) => {
  const rows = procs();
  const live = rows === null ? !rootEnded.has(pgid) : treeOf(pgid, rows).length > 0;
  return live || stillThere(reaches.get(pgid)?.before, rows).length > 0 || unknown(pgid);
};
// KILL: what the child's root still shows, then its group while it is the child's (the root is still the child or one of the processes read is in it: the kernel gives
// no pid to another process while a group holds it, but a process that took the pid after the group ended could make a group of its own), then the processes read, by pid and start time.
// With ps unreadable only a child that has not ended is killed, by its group.
const killAll = (pgid: number) => {
  const rows = procs();
  if (rows === null) { if (!rootEnded.has(pgid)) sh("kill", ["-KILL", "--", `-${pgid}`], undefined, {}, 10); return; }
  signalTree(treeOf(pgid, rows), "KILL");
  const left = stillThere(reaches.get(pgid)?.before, rows);
  if (rows.some((r) => r.pgid === pgid) && (rootIs(pgid) || left.some((r) => r.pgid === pgid))) sh("kill", ["-KILL", "--", `-${pgid}`], undefined, {}, 10);
  for (const r of left) sh("kill", ["-KILL", String(r.pid)], undefined, {}, 10);
};
const killers = new Map<number, ReturnType<typeof setTimeout>>();
function stop(pgid: number, grace = 60_000) {
  psRetryOff = false;
  // A child that child() has finished with has nothing to stop, and its pid may be another process's. One whose root has ended but whose output is still waited for is still in `children`:
  // its stop is recorded, since that bounds the wait (settle, the pipes).
  if (!children.has(pgid)) return;
  // A second stop (a signal while the ceiling's is under way) replaces the first's timers, and keeps what it read.
  clearTimeout(killers.get(pgid));
  clearInterval(samplers.get(pgid));
  const old = reaches.get(pgid);
  reaches.set(pgid, { before: old?.before ?? seen.get(pgid) ?? [], at: Date.now(), grace, blind: old?.blind ?? false });
  remember(pgid);
  send(pgid, "TERM");
  // What the root left running (out of its tree now, read while it ran) is asked to stop as the rest of the tree is, and killed after the grace.
  const rows = procs();
  if (rows !== null) {
    const inTree = new Set(treeOf(pgid, rows).map((r) => r.pid));
    for (const r of stillThere(reaches.get(pgid)!.before, rows)) if (!inTree.has(r.pid)) sh("kill", ["-TERM", String(r.pid)], undefined, {}, 10);
  }
  samplers.set(pgid, setInterval(() => remember(pgid), 250));
  killers.set(pgid, setTimeout(() => { clearInterval(samplers.get(pgid)); killAll(pgid); }, grace));
}
// After a child's root has ended and its pipes closed: what was read before its stop is waited for until it is gone or the grace is over, and KILLed then, so no process
// of it is left when the run goes on (the lock goes after this). The grace is read each time round: a second stop sets a new one.
// The KILL is sent again at every tick of the 3 s after the grace (a `ps` that fails when the grace ends makes the first one miss what is there), and what is left after them is said.
const KILL_RETRY = 3000;
const settle = async (pgid: number) => {
  for (let killedAt = 0;;) {
    const r = reaches.get(pgid);
    if (!r) return;
    const left = survivors(pgid);
    if (!left.length && !unknown(pgid)) return;
    const now = Date.now();
    if (now < r.at + r.grace) killedAt = 0;
    else {
      if (!killedAt) killedAt = now;
      if (now >= killedAt + KILL_RETRY) {
        // The log may be the thing that failed: saying what is left never throws.
        try { say(`${pgid}: still running after the kill: ${left.map((q) => q.pid).join(" ") || "none read"}${unknown(pgid) ? " (ps could not be read)" : ""}`); } catch { /* the log */ }
        return;
      }
      killAll(pgid);
    }
    await new Promise((x) => setTimeout(x, 250));
  }
};
// The rehearsal's newest output lines, kept as evidence when the run ends as hung.
const outputTail: string[] = [];
// How long the pipes of a stopped child are waited for after its grace: what outlived its KILL's reach must not hold the run, and so its lock, for ever.
const PIPES_WAIT = 10_000;
// Every running child that carries `tag` stopped (the loser of the rehearsal and preview's race).
const stopTagged = (tag: string, grace?: number) => { if ((wrappedLive.get(tag) ?? 0) > 0) stopWrapped(); for (const [pgid, t] of children) if (t === tag) stop(pgid, grace); };
async function child(cmd: string, args: string[], cwd: string, env: Record<string, string>, watch: (l: string) => void = () => {}, tag = "", clearEnv = false, stdinFile = "") {
  // Nothing new starts once a signal came, but the preview's `down`, which the handler waits for.
  if (interrupted && tag !== "down") throw new Error(causes.signal);
  const p = new Deno.Command("perl", { args: ["-e", "setpgrp(0,0); exec @ARGV or die $!", "--", cmd, ...args], cwd, env, clearEnv, stdin: stdinFile ? "piped" : "null", stdout: "piped", stderr: "piped" }).spawn();
  // A file given as stdin (the wrapper's git bundle) is piped in and closed.
  if (stdinFile) { const f = Deno.openSync(stdinFile); f.readable.pipeTo(p.stdin).catch(() => {}); }
  children.set(p.pid, tag);
  rootEnded.delete(p.pid);
  // No limit: a line every few minutes says it is still running and for how long.
  const beat = setInterval(() => say(`${wrapLabel(cmd, args)}: still running, ${Math.round((Date.now() - t0) / 60_000)} min into the run`), HEARTBEAT);
  // The preview's `up` and `down` are never stopped by this driver (a signal's own rule): a log that cannot be written leaves them to finish, their output still read and dropped, and the
  // error goes up once they have exited. Any other child is stopped when its log fails (below).
  const undisturbed = tag === "preview" || tag === "down";
  let logFailed: unknown;
  const relay = async (from: ReadableStream<Uint8Array>) => {
    const dec = new TextDecoder();
    let partial = "";
    for await (const chunk of from) {
      if (logFailed === undefined) {
        try { log(chunk); } catch (e) { if (!undisturbed) throw e; logFailed = e; }
      }
      if (logFailed !== undefined) continue;
      const lines = (partial + dec.decode(chunk, { stream: true })).split("\n");
      partial = lines.pop()!;
      if (tag === "rehearsal") { outputTail.push(...lines); outputTail.splice(0, Math.max(0, outputTail.length - 200)); }
      lines.forEach(watch);
    }
  };
  const pipes = Promise.all([relay(p.stdout), relay(p.stderr)]);
  let code = 0, failure: unknown;
  // A relay that throws (the log cannot be written) ends the wait at once, with that error, as it did before the pipes were waited for after the status; the child is not left running:
  // it is stopped (with the grace its teardown gets, if it is the rehearsal) and settled first, whether the root is still there or has exited and left a child holding the output.
  const fail = async (e: unknown) => {
    failure = e;
    if (tag && (wrappedLive.get(tag) ?? 0) > 0) stopWrapped();
    stop(p.pid, tag === "rehearsal" ? TEARDOWN_GRACE : STOP_GRACE);
    await p.status.catch(() => {});
  };
  if (!undisturbed) record(p.pid);
  try {
    try {
      ({ code } = await Promise.race([p.status, pipes.then(() => p.status)]));
    } catch (e) { await fail(e); }
    rootEnded.add(p.pid);
    // The pipes close when the child's whole tree has: one that ignored TERM and outlived its parent holds them. Once the child was stopped they are waited for
    // only until its grace and PIPES_WAIT have passed, which is after its KILL.
    if (failure === undefined) try {
      for (;;) {
        let t: ReturnType<typeof setTimeout> | undefined;
        const closed = await Promise.race([pipes.then(() => true), new Promise<boolean>((r) => { t = setTimeout(() => r(false), 1000); })]);
        clearTimeout(t);
        if (closed) break;
        const s = reaches.get(p.pid);
        if (s && Date.now() > s.at + s.grace + PIPES_WAIT) { say(`${wrapLabel(cmd, args)}: its output is still held open ${Math.round(PIPES_WAIT / 1000)} s after the kill: not waited for`); break; }
      }
    } catch (e) { await fail(e); }
    await settle(p.pid);
  } finally {
    clearInterval(beat);
    clearTimeout(killers.get(p.pid));
    clearInterval(samplers.get(p.pid));
    killers.delete(p.pid);
    samplers.delete(p.pid);
    reaches.delete(p.pid);
    children.delete(p.pid);
  }
  if (failure !== undefined) throw failure;
  if (logFailed !== undefined) throw logFailed;
  return { code };
}

// The release preview (releaseCron.target.preview): the release's whole stack in a namespace of its own on the
// cluster, asked the probes through a port-forward before the release goes ahead, and removed after, whatever it
// said. It proves the images, the migrations replayed over a fresh database and the config on the node before
// any traffic moves. Returns what failed (none: it answered every probe). `cancel.stopped` ends it early (the
// rehearsal beside it failed first): `up` is never cancelled (stopping it would only kill the local ssh, leaving the remote
// release running while `down` starts in the same worktree), so it runs to its end (Bonk Chess's ends with the kill rehearsal);
// the waits and probes after it are skipped, and `down` runs. A failed `down` is always logged.
// The record (cron.js previewRecorded) is written before `up` and removed only after `down` exited 0: a run killed in between leaves it for the next run's take of the lock.
async function previewCheck(pv: NonNullable<Command["preview"]>, dir: string, cancel: { stopped: boolean }): Promise<string[]> {
  let bad: string[] = [];
  await previewRecorded(lockIo, `${state}/lock.preview`, previewRecord(pv, dir, Deno.pid, local(Date.now())), async () => {
    const out: { downCode: number | null } = { downCode: null };
    bad = await previewBody(pv, dir, cancel, out);
    return out;
  });
  return bad;
}
// The cancel marker (previewBody sets its path, one per run): written when the rehearsal beside the preview fails first or a signal comes, so what `up` would still run for a run that is already over can skip itself,
// and a queued slot claim of `up` gives up. A failure to write it is said once and changes nothing else.
let previewCancelFile = "";
const markerTold = { done: false };
// Why the preview was not started (the cancel marker could not be made ready): the machine's fault, not the tree's, so the failure has a cause that is no verdict of it.
let previewNotStarted = "";
const previewFailure = (bad: string[], stopped: boolean) => previewNotStarted ? failureOf("previewNotStarted", { why: previewNotStarted }) : failureOf("previewFailed", { bad, stopped });
const markCancelled = () => {
  if (previewCancelFile) previewMarkerWrite({ write: (f: string, t: string) => Deno.writeTextFileSync(f, t), say }, previewCancelFile, `cancelled ${new Date().toISOString()}\n`, markerTold);
};
async function previewBody(pv: NonNullable<Command["preview"]>, dir: string, cancel: { stopped: boolean }, out: { downCode: number | null }): Promise<string[]> {
  // One marker for this run, its own path; removed before `up` starts if it is there (an error but "not found" stops the preview before `up`), and written by markCancelled when the preview is cancelled (or a signal came), also if that was before this point.
  previewCancelFile = `${state}/preview.cancel.${Deno.pid}`;
  // The markers of runs that are gone (killed before they could remove theirs) go first.
  try { for (const n of previewMarkersGone([...Deno.readDirSync(state)].map((e) => e.name), (pid: number) => lockIo.alive(pid))) Deno.removeSync(`${state}/${n}`); } catch (e) { say(`stale cancel markers not removed: ${(e as Error).message.split("\n")[0]}`); }
  const unready = previewMarkerReset({ remove: (f: string) => Deno.removeSync(f) }, previewCancelFile);
  if (unready) { previewNotStarted = unready; out.downCode = 0; return [unready]; }
  if (cancel.stopped || interrupted) markCancelled();
  // The commands get exactly these environments (clearEnv): the whole of this one, less what previewEnv leaves out, which a merge with the driver's own would bring back.
  const env = previewEnv(Deno.env.toObject(), previewCancelFile, false);
  const upEnv = previewEnv(Deno.env.toObject(), previewCancelFile, true);
  previews++;
  const reachOf = (cmd: string[]) => {
    const proc = new Deno.Command("perl", { args: ["-e", "setpgrp(0,0); exec @ARGV or die $!", "--", ...cmd], cwd: dir, env, clearEnv: true, stdin: "piped", stdout: "null", stderr: "null" }).spawn();
    // Marked ended when its status resolves, the mark cleared at spawn: a stop that comes after it has gone never signals what holds its pid.
    rootEnded.delete(proc.pid);
    proc.status.then(() => rootEnded.add(proc.pid), () => rootEnded.add(proc.pid));
    return { status: proc.status, stop: async () => { send(proc.pid, "TERM"); await proc.stdin.close().catch(() => {}); } };
  };
  try {
    const { bad, downCode } = await previewRun(pv, {
      // A signal ends the preview as `cancel` does: its `down` still runs, and the run's lock waits for it.
      up: () => child(pv.up[0], pv.up.slice(1), dir, upEnv, undefined, "preview", true),
      down: () => child(pv.down[0], pv.down.slice(1), dir, env, undefined, "down", true),
      heldOnce: async () => {
        const held: string[] = [];
        for (const a of previewPortAddresses(pv.origin)) {
          try { const r = await fetch(`${a}/`, { signal: AbortSignal.timeout(5_000) }); await r.body?.cancel(); held.push(`${a}: ${r.status}`); }
          catch (e) { if ((e as Error).name === "TimeoutError") held.push(`${a}: no answer in 5 s`); }
        }
        return held;
      },
      startReach: reachOf,
      ask: async (path: string, spec: { agent?: string; location?: string } | null) => {
        if (!spec) { const r = await fetch(pv.origin + path, { signal: AbortSignal.timeout(15_000) }); await r.body?.cancel(); return { status: r.status, body: "", location: null }; }
        const r = await fetch(`${pv.origin}${path}`, { headers: spec.agent ? { "User-Agent": spec.agent } : {}, redirect: spec.location ? "manual" : "follow", signal: AbortSignal.timeout(60_000) });
        return { status: r.status, body: await r.text(), location: r.headers.get("location") };
      },
      sleep: (ms: number) => new Promise((r) => setTimeout(r, ms)),
      now: () => Date.now(),
      say,
      stopped: () => cancel.stopped || interrupted,
      interrupted: () => interrupted,
    }, previewProbes(cron.probes), causes.signal);
    out.downCode = downCode;
    return bad;
  } finally {
    previews--;
    // The run's marker goes with the preview, once `down` has run (a cancel after this finds none to write).
    const file = previewCancelFile;
    previewCancelFile = "";
    try { Deno.removeSync(file); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) say(`the preview's cancel marker ${file} could not be removed: ${(e as Error).message}`); }
  }
}
const sayPreview = (bad: string[]) => say(bad.length ? `preview failed: ${bad.join("; ")}` : "preview answered every probe");

const gcloud = (args: string[], seconds = 120) => must("gcloud", [...args, "--project", gcp!.project, "--region", gcp!.region, "--format=json"], undefined, {}, seconds);
try {
  // 1. Main, its config, the commit serving.
  head = worktree();
  run.commit = head;
  // Never backwards: a ref older than the commit the last run tried (CD's newest finished ci can be
  // one, when newer runs were cancelled) would meet again what main has since fixed. Not a spaced run.
  // A `last` from before this field names it only for a failed run: runs.jsonl has the other.
  const tried = lastTried ?? jsonl(`${state}/runs.jsonl`, "runs").filter((x) => spaced(x.outcome)).at(-1)?.commit;
  if (tried && behind(sh("git", ["merge-base", "--is-ancestor", head, tried], wt).ok, head, tried)) end(outcomes.skipped, `${head.slice(0, 8)} is behind ${tried.slice(0, 8)}, which the last run tried`);
  // launchd runs the worktree's script, loaded before the worktree moved to main: when main changed
  // it, this run hands over to main's, which takes the lock and goes on, so a merged fix applies to
  // the next run, not the one after. RELEASE_CRON_AGAIN keeps it to one hand-over.
  if (here.startsWith(wt) && !Deno.env.get("RELEASE_CRON_AGAIN") && ["release-cron.ts", "cron.js"].map(here_).join("\0") !== loaded) {
    say("the script changed on main: running main's");
    dropLock();
    const again = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", `${here}release-cron.ts`, ...Deno.args], env: { RELEASE_CRON_AGAIN: "1" }, stdin: "null", stdout: "inherit", stderr: "inherit" }).spawn().status;
    Deno.exit(again.code);
  }
  ({ gcp, cron } = config(wt));
  STOP_GRACE = stopOf(cron).grace * 1000; TEARDOWN_GRACE = stopOf(cron).teardown * 1000;
  run.gap = cron.gap;
  // What production serves: the commit the target's serving command prints, else Cloud Run's traffic.
  const target = cron.target.kind === "command" ? cron.target : undefined;
  // Read over ssh: a transport failure (exit 255, a connect that timed out, PRONTO-758) is tried twice more, 20 s apart, before
  // it fails the run; any other failure fails it at once, with its exit status and stderr (servingRetryable).
  const servingNow = () => {
    for (let i = 1; ; i++) {
      const r = sh(target!.serving[0], target!.serving.slice(1), `${wt}/${appRel}`, Deno.env.toObject(), 120);
      if (r.ok) return r.out.split(/\s+/);
      const why = `${target!.serving.join(" ")} failed (exit ${r.code}): ${r.err || r.out}`;
      if (i >= 3 || !servingRetryable(r.code)) throw Object.assign(new Error(why), { exit: r.code, permanent: !servingRetryable(r.code) });
      say(`serving unread (try ${i} of 3): ${why.split("\n").at(-1)}`); sh("sleep", ["20"], undefined, {}, 30);
    }
  };
  // A deployment can outlive a failed confirm. Retry just the public checks and the
  // conditional write for the served SHA, even when only unrelated files changed.
  const verify = async (sha: string) => {
    if (!target?.markVerified) return;
    active("confirm");
    const wrong = await productionErrors(target.origin, cron.probes, true);
    if (!wrong.length) {
      const [cmd, ...args] = target.markVerified;
      const r = await child(cmd, [...args, sha], `${wt}/${appRel}`, Deno.env.toObject());
      if (r.code !== 0) wrong.push(`markVerified failed (exit ${r.code})`);
      else {
        const [served, recorded] = servingNow();
        if (served !== sha || recorded !== sha) wrong.push(`verification of ${sha} not recorded`);
      }
    }
    step(cron.steps.confirm);
    if (wrong.length) end(outcomes.failed, `deployed, production not verified: ${wrong.join("; ")}`, 1);
    run.verified = sha;
    say(`production verified ${sha}`);
  };
  const [serving, verified] = target ? servingNow() : [whole(JSON.parse(gcloud(["run", "services", "describe", gcp!.service])).status?.traffic)];
  before = serving;
  const live = target ? (sh("git", ["cat-file", "-e", `${before}^{commit}`], wt).ok ? before : undefined) : base(jsonl(`${state}/runs.jsonl`, "runs"), before);
  step(cron.steps.prepare);
  if (live === head) {
    if (mutates(dry) && verified !== live) await verify(live);
    if (mutates(dry)) run.flagsReleased = await flagsReleased(`${wt}/${appRel}`, true) ?? undefined;
    // The marker is written again here when an earlier write failed (flagsReleasedDue), without a deploy; a write that fails again is the job's nonzero exit.
    end(outcomes.skipped, `main ${head.slice(0, 8)} is serving as ${before}${mutates(dry) ? "" : "; flags not recorded (RELEASE_CRON_DRY)"}${flagsExit(run.flagsReleased as string | undefined) ? `; flags bookkeeping ${run.flagsReleased}` : ""}`, flagsExit(run.flagsReleased as string | undefined));
  }
  if (live) {
    const diff = sh("git", ["diff", "--name-only", "-z", live, head], wt);
    if (diff.ok && !changed(nulPaths(diff.out), cron.watch).length) {
      if (mutates(dry) && verified !== live) await verify(live);
      end(outcomes.skipped, `nothing under ${cron.watch.join(", ")} changed since ${live.slice(0, 8)}, released by a run and serving as ${before}`);
    }
  }
  // RELEASE_CRON_DRY=android runs only the android step below, in place of the rehearsal and the preview.
  if (dry && dry !== "android") end(outcomes.dry, `would rehearse and release ${head.slice(0, 8)}: it differs from ${live?.slice(0, 8) ?? "an unknown commit"}, serving as ${before}`);
  say(`${head.slice(0, 8)} differs from what serves (${live ? live.slice(0, 8) : `unknown: no run that released confirmed ${before}`}): rehearsing`);

  const dir = `${wt}/${appRel}`;
  // 2. The rehearsal: it waits for its slot as long as it takes (the lock keeps another run from starting meanwhile), then runs to its verdict.
  // With GCP.rehearsal the rehearsal is release@gcp's own, in the cloud: no slot, nothing run here. A rehearsal.command of
  // null is none at all; rehearsal.slot false runs the command without waiting for a slot.
  const cloud = !!gcp?.rehearsal;
  const rehearse = cron.rehearsal.command;
  const own = !cloud && !!rehearse;
  const wantSlot = own && cron.rehearsal.slot && !dry;
  if (cloud) say(`GCP.rehearsal: the rehearsal runs in the cloud, job ${gcp!.rehearsal!.job}, inside release@gcp`);
  else if (!rehearse) say("no rehearsal: releaseCron.rehearsal.command is null");
  let newFailing: string[] = [];
  // PRONTO-2544 B: a name that is no account, or a wrapper that is not safe, ends the run with no verdict (gate code 3), never a run as this account.
  if ((keyless || badAs) && (own || androidRuns(cron.android, Deno.build.os)) && (badAs || (!dry && !wrapperSafe()))) {
    const f = failureOf("noVerdict", { code: 3, downFailed: "" });
    end(outcomes.failed, `${f.why}: ${badAs ? "keyless account asked, name invalid" : "keyless account asked, wrapper missing"}`, 1, f.cause);
  }
  // The thing run through the wrapper: the commit as a git bundle on stdin (thin over what the account already has, its `.have`), the
  // verdict read back from the account's handoff and believed only when it is fresh, names this commit, this kind and the exit seen.
  const wrapped = async (kind: "rehearsal" | "android", argv: string[], spawn: { env: Record<string, string> }, watch: (l: string) => void, tag: string) => {
    if (!wrapperSafe()) { say(`the ${kind} wrapper is missing or unsafe: no verdict`); return { code: 3 }; }
    const bundle = `${state}/handoff.bundle`;
    const have = (safeRead(`${handoff}/${keyless!.n}/out/${app}.have`, 0) ?? "").trim();
    const thin = /^[0-9a-f]{40}$/.test(have) && have !== head && sh("git", ["cat-file", "-e", `${have}^{commit}`], wt).ok;
    // A bundle needs a ref to carry: a temporary one at the commit, gone after.
    const ref = `refs/pronto/rehearse/${app}/${Deno.pid}`;
    let made = false;
    if (sh("git", ["update-ref", ref, head], wt).ok) {
      made = (thin && sh("git", ["bundle", "create", bundle, `^${have}`, ref], wt, {}, 300).ok) || sh("git", ["bundle", "create", bundle, ref], wt, {}, 300).ok;
      sh("git", ["update-ref", "-d", ref], wt);
    }
    if (!made) { say("the git bundle for the keyless account could not be made"); return { code: 3 }; }
    const w = wrapSpawn(kind, argv, spawn, { ...keyless!, app, appRel, sha: head, lockpid: Deno.pid }) as unknown as { cmd: string; args: string[]; env: Record<string, string>; clearEnv: boolean };
    const started = Math.floor(Date.now() / 1000);
    let code: number;
    wrappedLive.set(tag, (wrappedLive.get(tag) ?? 0) + 1);
    try { ({ code } = await child(w.cmd, w.args, dir, w.env, watch, tag, w.clearEnv, bundle)); }
    finally { wrappedLive.set(tag, wrappedLive.get(tag)! - 1); try { Deno.removeSync(bundle); } catch { /* gone */ } }
    const line = safeRead(`${handoff}/${keyless!.n}/out/${app}.verdict`, started);
    const agreed = handoffCode(line ?? "", head, kind, code);
    if (agreed !== code) say(`the ${kind} verdict ${line === null ? "is missing, stale or not the wrapper's" : /^[0-9a-f]{40} (rehearsal|android) \d+ \d+\s*$/.test(line) ? "disagrees with its exit" : "is unparseable"} (exit ${code}): no verdict`);
    return { code: agreed };
  };
  // The rehearsal to its verdict: its slot waited for, then the command run. `got`: whether the slot was taken (or none was wanted).
  // The rehearsal ended for running past releaseCron.rehearsal.ceiling (PRONTO-990): minutes run after its slot, the ceiling, and its last lines.
  let hung = null as { ranMin: number; ceilingMin: number; lastLines: string[] } | null;
  const rehearsalRun = async () => {
    let got = !wantSlot;
    // When the claim began and when the slot admitted it (no slot wanted: at once), for a beside run's `slot` (besideTimes).
    const began = Date.now();
    let admitted: number | null = got ? began : null;
    if (wantSlot) active("slot");
    else if (own && !dry) { step(cron.steps.slot); active("rehearse"); say("rehearsal.slot is false: run without waiting for a slot"); }
    // The slot is taken once a live slot of the pool names this rehearsal as its owner.
    // Wrapped, the slot is the keyless account's: its pool and its checkout, a holder in another account (no pid of ours).
    const pool = keyless ? rehearsePool(keyless.n) : Deno.env.get("STACK_POOL") || "/tmp/pronto-stacks";
    const holdDir = keyless ? rehearseDir(keyless.n, app, appRel) : dir;
    const look = setInterval(() => {
      if (got) return;
      for (const e of (() => { try { return [...Deno.readDirSync(pool)]; } catch { return []; } })()) {
        if (!/^slot-\d+$/.test(e.name)) continue;
        const owner = (() => { try { return Deno.readTextFileSync(`${pool}/${e.name}/owner`); } catch { return ""; } })();
        const pid = (() => { try { return Deno.readTextFileSync(`${pool}/${e.name}/pid`).trim(); } catch { return ""; } })();
        // The holder alive and started by this run: not a slot a dead or stray rehearsal left.
        const ours = pid && (keyless ? holderPid(pid) && sh("perl", ["-e", "kill(0, $ARGV[0]) or exit($!{EPERM} ? 0 : 1)", pid], undefined, {}, 10).ok : [...children.keys()].some((g) => tree(g).pids.includes(Number(pid))));
        if (ours && holds(owner, holdDir, cron.rehearsal.holder) && owner.startsWith(`${pid} `)) { got = true; admitted = Date.now(); step(cron.steps.slot); active("rehearse"); say(`slot taken: ${e.name}`); return; }
      }
    }, 5000);
    // The ceiling (releaseCron.rehearsal.ceiling, none unless the app sets it): the rehearsal's running time after its slot, added up a tick at a time with each
    // tick counted at twice its length at most (cron.js ranAfter), so a sleep or a clock jump is not time run. Past it the rehearsal's own process tree is ended, as
    // a signal ends it, with the grace its teardown gets; the run then ends as `hung`. A wait for the slot (or a preview beside it) is not running time.
    const ceilingMin = own && !dry ? cron.rehearsal.ceiling : undefined;
    const tickMs = ceilingMin ? ceilingTick(ceilingMin) : 0;
    let ran = 0, tickAt = Date.now();
    const ceiling = ceilingMin ? setInterval(() => {
      const now = Date.now(), dt = now - tickAt;
      tickAt = now;
      if (!got || hung) return;
      ran = ranAfter(ran, dt, tickMs);
      if (ran < ceilingMin * 60_000) return;
      hung = { ranMin: Math.round(ran / 6000) / 10, ceilingMin, lastLines: hungTail(outputTail) };
      say(`the rehearsal has run ${hung.ranMin} min since its slot, past its ceiling of ${ceilingMin} min: ending its process tree; its last lines are kept in the run's record`);
      stopTagged("rehearsal", TEARDOWN_GRACE);
    }, tickMs) : undefined;
    // STACK_PRIORITY=release puts its claim at the head of the pool's line, ahead of every claim a
    // pull request's gate or a launch is waiting with (tests/slot.ts).
    // The rehearsal's own output names the new-feature scenarios it passed on and the ones that flaked on their one retry.
    // What serves is read when the rehearsal is started, before its slot wait (rehearsalBase): once, 20 s at most, no retries; a failed
    // read is unknown. A wait for the slot, or a preview beside it, can still outlast it.
    const readLive = (() => { if (!target || !own || dry) return live; const r = sh(target.serving[0], target.serving.slice(1), `${wt}/${appRel}`, Deno.env.toObject(), 20); const c = r.ok ? r.out.split(/\s+/)[0] : ""; return c && sh("git", ["cat-file", "-e", `${c}^{commit}`], wt).ok ? c : undefined; })();
    const base0 = rehearsalBase(readLive, live, head);
    if (base0.moved) say(`production moved since this run read it: ${live?.slice(0, 8)} then, ${base0.live?.slice(0, 8)} now; the rehearsal takes ${base0.live?.slice(0, 8)} as its baseline`);
    const spawn = rehearsalSpawn(Deno.env.toObject(), base0.live, !!target, base0.rehearsed, Deno.realPathSync(dir), cron.rehearsal.select);
    const watchLine = (l: string) => { newFailing = [...new Set([...newFailing, ...newFeatureNames(l)])]; flaked = [...new Set([...flaked, ...flakedNames(l)])]; };
    const gate = !own || dry ? { code: 0 } : keyless ? await wrapped("rehearsal", rehearse!, spawn, watchLine, "rehearsal") : await child(rehearse![0], rehearse!.slice(1), dir, spawn.env, watchLine, "rehearsal", spawn.clearEnv);
    clearInterval(look);
    clearInterval(ceiling);
    // Every check passed already for this tree: the rehearsal took no slot and waited for none.
    if (!got && gate.code === 0) { got = true; admitted = began; step(cron.steps.slot); active("rehearse"); }
    return { gate, got, began, admitted };
  };
  // The preview's `when` (schema.cue): "after" runs below, once the rehearsal and the android step passed; "first" here, before
  // the rehearsal's slot; "beside" at the same time as the rehearsal, the first to fail stopping the other. RELEASE_CRON_DRY=android
  // runs neither.
  const pv = target?.preview;
  const when = pv ? pv.when ?? "after" : "after";
  if (pv && when === "first" && !dry) {
    active("preview");
    const bad = await previewCheck(pv, dir, { stopped: false });
    step(cron.steps.preview);
    sayPreview(bad);
    if (bad.length) { const f = previewFailure(bad, false); end(outcomes.failed, f.why, 1, f.cause); }
  }
  const beside = !!pv && when === "beside" && !dry;
  let outcome: Awaited<ReturnType<typeof rehearsalRun>>;
  let downFailed = "";
  if (beside) {
    active(cron.steps.beside);
    overlap = true;
    const t = Date.now();
    const cancel = { stopped: false };
    const race: { r?: { code: number; at: number }; p?: { bad: string[]; at: number } } = {};
    let rehearsalStopped = false;
    let rehearsalResult: Awaited<ReturnType<typeof rehearsalRun>> | undefined;
    // Once one has ended, the other is stopped when that is the verdict (cron.js besideOutcome).
    const decide = () => {
      const o = besideOutcome(race.r ?? null, race.p ?? null);
      if (o.stop === "preview") { cancel.stopped = true; markCancelled(); say(`${o.why}`); }
      if (o.stop === "rehearsal") { rehearsalStopped = true; stopTagged("rehearsal", TEARDOWN_GRACE); say(`${o.why}`); }
    };
    const rP = rehearsalRun().then((x) => { rehearsalResult = x; race.r = { code: x.gate.code, at: Date.now() - t }; decide(); });
    const pP = previewCheck(pv!, dir, cancel).then((bad) => { race.p = { bad, at: Date.now() - t }; decide(); });
    try {
      await Promise.all([rP, pP]);
    } catch (e) {
      // One of them threw: the rehearsal is stopped and the preview's `down` awaited before the run's own handler sees it.
      cancel.stopped = true;
      markCancelled();
      stopTagged("rehearsal", TEARDOWN_GRACE);
      await Promise.allSettled([rP, pP]);
      throw e;
    } finally {
      overlap = false;
    }
    // One step, their wall time: the two overlapped, so the sum of the steps must count it once.
    steps[cron.steps.beside] = Math.round((Date.now() - mark) / 1000);
    mark = Date.now();
    const r = race.r!, p = race.p!;
    run.beside = { ...besideTimes(rehearsalResult!.began, rehearsalResult!.admitted, t + r.at), preview: Math.round(p.at / 1000), first: p.at < r.at ? "preview" : "rehearsal" };
    if (!cancel.stopped) sayPreview(p.bad);
    // A rehearsal the preview's failure stopped (it ended without passing) is no verdict of the tree:
    // no bisect (noVerdictRun). One that passed before the stop landed is a verdict.
    const stopped = rehearsalStopped && r.code !== 0;
    const o = besideOutcome(r, p, stopped);
    if (o.failed === "preview") { const f = previewFailure(p.bad, stopped); end(outcomes.failed, f.why, 1, f.cause); }
    // The rehearsal failed first: the preview was cut short, but a failed `down` (a preview left standing) is said in the run's reason.
    if (cancel.stopped) downFailed = p.bad.filter((b) => b.startsWith("removing the preview")).map((b) => `; ${b}`).join("");
    outcome = rehearsalResult!;
  } else outcome = await rehearsalRun();
  const { gate, got } = outcome;
  // A rehearsal ended for its ceiling is no verdict of the tree, whatever its exit: it follows the no-verdict path (nothing released, never bisected) under its own cause, with the last lines it printed kept in the record.
  if (hung) { if (own && !dry && !beside) step(cron.steps.rehearse); run.hung = { ranMin: hung.ranMin, ceilingMin: hung.ceilingMin, exit: gate.code, lastLines: hung.lastLines }; const f = failureOf("hung", { ranMin: hung.ranMin, ceilingMin: hung.ceilingMin, downFailed }); tellNote(cron.notify, `release-cron (${app}): ${f.why} (${head.slice(0, 8)}); the rehearsal's last lines are in the run's record (hung.lastLines).`, `release-cron-hung-${app}.md`, `release-cron ${app}: a rehearsal outran its ceiling`); end(outcomes.failed, f.why, 1, f.cause); }
  // Exit 3 before its slot (a ledger key it could not read, a start mark it could not write) is no verdict as well.
  // So is a rehearsal stopped by a signal (130, or killed: 128 and above), the machine's doing, not the tree's.
  // And a rehearsal its wrapper timed out (124, timeout(1): Studio's integrate@k8s).
  const noVerdict = noVerdictExit(gate.code);
  if (!got) { if (!beside) step(cron.steps.slot); const f = failureOf("beforeSlot", { noVerdict, command: rehearse!.slice(1).join(" ") || rehearse![0], code: gate.code, downFailed }); if (noVerdict) tellNoVerdict(f.why, gate.code); end(outcomes.failed, f.why, 1, f.cause); }
  if (own && !dry && !beside) step(cron.steps.rehearse);
  // Exit 3 is the rehearsal's "no verdict" (a verdict or record it could not read or write, the checkout changed): nothing
  // is released, and the bisect never takes it up (noVerdictRun), since it says nothing of a commit.
  if (noVerdict) { const f = failureOf("noVerdict", { code: gate.code, downFailed, lines: outputTail }); tellNoVerdict(f.why, gate.code); end(outcomes.failed, f.why, 1, f.cause); }
  if (gate.code !== 0) { const f = failureOf("rehearsalFailed", { code: gate.code, downFailed }); end(outcomes.failed, f.why, 1, f.cause); }

  // 2a. The android step (releaseCron.android): the app's phone scenarios on an emulator, on a Mac, once the rehearsal
  // passed. A failure ends the run as a failed rehearsal does, and its bisect says "not bisected" (cron.js).
  if (androidRuns(cron.android, Deno.build.os)) {
    active("android");
    let failedNames: string[] = [];
    const cmd = cron.android!.command;
    // Only what cron.js's androidSpawn lets through: the credentials the bisect's env drops, and a Cloudflare token, are not the step's.
    const { env, clearEnv } = androidSpawn(Deno.env.toObject(), Deno.realPathSync(dir));
    const watchPhone = (l: string) => { failedNames = [...new Set([...failedNames, ...androidFailed(l)])]; };
    const phoneRun = keyless ? await wrapped("android", cmd, { env }, watchPhone, "") : await child(cmd[0], cmd.slice(1), dir, env, watchPhone, "", clearEnv);
    step(cron.steps.android);
    if (dry) end(outcomes.dry, phoneRun.code === 0 ? "the android step passed" : androidWhy(phoneRun.code, failedNames), phoneRun.code === 0 ? 0 : 1);
    if (phoneRun.code !== 0) end(outcomes.failed, androidWhy(phoneRun.code, failedNames), 1, "androidFailed");
  } else {
    const skip = androidSkip(cron.android, Deno.build.os);
    if (skip) say(skip);
    if (dry) end(outcomes.dry, "the android step is not declared, or release-cron is not on a Mac: nothing run");
  }

  // 2b. The release preview (releaseCron.target.preview): the release's whole stack in a namespace of its own on the
  // cluster, asked the probes through a port-forward before the release goes ahead, and removed after, whatever it
  // said. It proves the images, the migrations replayed over a fresh database and the config on the node before
  // any traffic moves; a preview that fails stops the release (nothing released).
  if (pv && when === "after") {
    active("preview");
    const bad = await previewCheck(pv, dir, { stopped: false });
    step(cron.steps.preview);
    sayPreview(bad);
    if (bad.length) { const f = previewFailure(bad, false); end(outcomes.failed, f.why, 1, f.cause); }
  }

  // The tree the rehearsal and the preview ran on is the tree released: the preview ran before or beside the rehearsal, so
  // the worktree must not have moved meanwhile.
  if (pv && when !== "after") {
    const now = must("git", ["rev-parse", "HEAD"], wt);
    if (now !== head) { const f = failureOf("treeMoved", { from: head.slice(0, 8), to: now.slice(0, 8) }); end(outcomes.failed, f.why, 1, f.cause); }
  }

  // 3. The release, on the tree the rehearsal passed. A target's `preRelease` check runs first, as its own step: a non-zero exit, whatever
  // it is, means nothing is released and says nothing of the tree, so the bisect never takes the run up (noVerdictRun). The release
  // command's own exit 3 is not read this way: the node engine exits 3 after a release that landed.
  if (target?.preRelease) {
    // The tree as the check found it: HEAD, what `git status` lists and what `git diff HEAD` shows (a file already modified that the check edits again).
    // Files git ignores are not covered. A tree that cannot be read is refused, never a throw that ends the run with no cause.
    const tree = () => {
      const parts = [["rev-parse", "HEAD"], ["status", "--porcelain"], ["diff", "HEAD"]].map((a) => sh("git", a, wt, {}, 120));
      return parts.every((r) => r.ok) ? parts.map((r) => r.out).join("\n--\n") : null;
    };
    const refuse = (a: { code: number; changed?: boolean; unreadable?: boolean }) => { const f = failureOf("preRelease", a); end(outcomes.failed, f.why, 1, f.cause); };
    const treeBefore = tree();
    if (treeBefore === null) refuse({ code: 0, unreadable: true });
    const pre = await child(target.preRelease[0], target.preRelease.slice(1), dir, { ...Deno.env.toObject(), STACK_PRIORITY: "release" });
    step(cron.steps.preRelease);
    if (pre.code !== 0) refuse({ code: pre.code });
    // A check reads the tree; one that changed it (HEAD, or any file) released a tree nobody rehearsed.
    const treeAfter = tree();
    if (treeAfter === null) refuse({ code: 0, unreadable: true });
    if (treeAfter !== treeBefore) refuse({ code: 0, changed: true });
  }
  active("release");
  // The release's newest output lines, for the engine's own word on why it failed (releaseWhy).
  const releaseLines: string[] = [];
  const rel = await child(target ? target.release[0] : "./saytw", target ? target.release.slice(1) : ["release@gcp"], dir, { ...Deno.env.toObject(), STACK_PRIORITY: "release" }, (l) => { newFailing = [...new Set([...newFailing, ...newFeatureNames(l)])]; flaked = [...new Set([...flaked, ...flakedNames(l)])]; releaseLines.push(l); if (releaseLines.length > 200) releaseLines.shift(); });
  step(cron.steps.release);
  // A flake of the rehearsal or the release is told by end() (tellFlaked), whatever the run's outcome.
  // An ssh that dropped is not a release that failed (PRONTO-758): what the node serves decides, read for about 15 min
  // while the node may still be finishing, only for a target whose `serving` is written after the release (servingAfterRelease, PRONTO-870). Landed, the run goes on to confirm, which checks readiness; else it failed.
  if (rel.code !== 0 && target && rescuable(rel.code, target.servingAfterRelease)) {
    say("the release's ssh exited 255 (its own failure, not the release's): reading what the node serves");
    for (const t = Date.now(); Date.now() - t < 15 * 60_000; await new Promise((r) => setTimeout(r, 30_000))) {
      let now = "";
      try { now = servingNow()[0]; } catch (e) {
        // A failure that is not ssh's own (the serving command ran and failed) says what is wrong at once: the run fails with that exit, not the ssh's.
        const x = e as Error & { exit?: number; permanent?: boolean };
        if (rescueReadStep(x.permanent ? x.exit : 255) === "fail") end(outcomes.failed, `serving (${target!.serving.join(" ")}) failed (exit ${x.exit}) after the release's ssh exited ${rel.code}: ${x.message.split("\n").at(-1)}`, 1);
        say(`serving unread: ${x.message.split("\n").at(-1)}`); continue;
      }
      if (landed(rel.code, now, head, target!.servingAfterRelease)) { run.sshDropped = `the release's ssh exited 255; the node serves ${head.slice(0, 8)}`; say(run.sshDropped as string); break; }
    }
  }
  if (rel.code !== 0 && !run.sshDropped) { const why = releaseWhy(releaseLines); end(outcomes.failed, (target ? `release (${target.release.join(" ")}) failed (exit ${rel.code})` : `release@gcp failed (exit ${rel.code})`) + (why ? `: ${why}` : ""), 1); }
  // pronto's release ships when only new-feature scenarios fail: the run names them, and the PR that added each is told once.
  if (newFailing.length) {
    run.newFailing = newFailing;
    try {
      const repo = must("git", ["rev-parse", "--path-format=absolute", "--git-common-dir"], wt);
      const slug = must("git", ["--git-dir", repo, "remote", "get-url", "origin"]).replace(/^.*[:/]([^/:]+\/[^/]+?)(\.git)?$/, "$1");
      const green = jsonl(`${state}/runs.jsonl`, "runs").filter((r) => r.outcome === outcomes.released && r.commit).at(-1)?.commit as string | undefined;
      const list = merges(must("git", ["--git-dir", repo, "log", "--first-parent", "--format=%H %s", `${green ?? head}..${head}`]).split("\n"));
      const has = (sha: string, name: string) => sh("git", ["--git-dir", repo, "ls-tree", "--name-only", sha, `${appRel}/tests/scenarios/${name}.cue`]).out !== "" || sh("git", ["--git-dir", repo, "grep", "-q", "-F", "-e", name, sha, "--", `${appRel}/tests/scenarios`]).ok;
      const ledger = `${state}/new-feature.jsonl`;
      const found = green ? newFailing.flatMap((name) => {
        const c = introducedBy(list, Object.fromEntries(list.map((m: { sha: string }) => [m.sha, has(m.sha, name)])), has(green, name));
        return c?.pr ? [{ scenario: name, pr: c.pr, branch: c.branch }] : [];
      }) : [];
      for (const f of untold(found, jsonl(ledger, "flaked"))) {
        const info = prInfo(slug, f.pr);
        const msg = `release-cron (${app}) released ${head.slice(0, 8)} on stable features, although the new scenario ${f.scenario} (added by PR #${f.pr}${f.branch ? `, ${f.branch}` : ""}) fails: a release is not held by a new feature's own scenarios. Fix it or take it out. Log: ${state}/runs/${started}.log`;
        const told = tellPr(slug, cron.notify, f.pr, info, msg, `release-cron-new-feature-${f.scenario.replace(/[^0-9A-Za-z-]/g, "")}.md`, `new scenario ${f.scenario} (PR #${f.pr}) fails in release-cron ${app}`);
        if (told.includes("comment")) ledgerAppend(ledger, { ...f, told, at: local(Date.now()) });
      }
    } catch (e) { say(`new-feature scenarios not told: ${(e as Error).message.split("\n")[0]}`); }
  }


  // 4. Production: the revision taking every request is the one this tree's live record names, the `ready` services are
  // ready, the probes answer. Retried until it is confirmed, as a cache or a cold start settles; no limit, a line every few minutes says what is still wrong.
  active("confirm");
  let said = 0;
  let wrong: string[] = [];
  let origin = target ? target.origin : gcp!.domain ? `https://${gcp!.domain}` : "";
  for (;;) {
    wrong = [];
    // A gcloud call that fails is one more thing wrong this round, retried with the rest: the release
    // has happened, and a flake must not log it failed.
    if (target) {
      try {
        const now = servingNow()[0];
        run.revision = now;
        if (now !== head) wrong.push(`serving ${now.slice(0, 8)}, not ${head.slice(0, 8)}`);
      } catch (e) { wrong.push(`serving unread: ${(e as Error).message.split("\n")[0]}`); }
    } else try {
      const svc = JSON.parse(gcloud(["run", "services", "describe", gcp!.service], 60));
      const now = whole(svc.status?.traffic);
      // The probes' address: the domain mapped onto the service, else its run.app one (GCP.domain absent).
      origin = gcp!.domain ? `https://${gcp!.domain}` : svc.status?.url ?? origin;
      run.revision = now;
      wrong.push(...served(now, jsonl(`${home}/.cache/pronto/releases/${gcp!.name}.jsonl`), head));
    } catch (e) { wrong.push(`traffic unread: ${(e as Error).message.split("\n")[0]}`); }
    for (const svc of target ? [] : cron.ready) {
      try {
        const c = JSON.parse(gcloud(["run", "services", "describe", svc], 60)).status?.conditions?.find((c: { type: string }) => c.type === "Ready");
        if (c?.status !== "True") wrong.push(`${svc} not ready`);
      } catch (e) { wrong.push(`${svc} unread: ${(e as Error).message.split("\n")[0]}`); }
    }
    if (target?.markVerified) break;
    wrong.push(...await productionErrors(origin, cron.probes, false));
    if (!wrong.length) break;
    if (Date.now() - said >= HEARTBEAT) { said = Date.now(); say(`confirm: still waiting on production: ${wrong.join("; ")}`); }
    await new Promise((r) => setTimeout(r, 15_000));
  }
  if (wrong.length) end(outcomes.failed, `released, production not confirmed: ${wrong.join("; ")}`, 1);
  if (target?.markVerified) await verify(head);
  else step(cron.steps.confirm);
  // 5b. The flags the release reads (releaseCron.flagsReleased), now that production serves it.
  run.flagsReleased = await flagsReleased(`${wt}/${appRel}`, false) ?? undefined;
  // 6. The release's notes (release-notes/release-notes.ts), when the app has them and the revision is new: a GitHub Release
  // tagged <app>/<revision>. Its output is in the run's log; whatever it does, the run's outcome stays.
  if (run.revision !== before && exists(`${dir}/release-notes/release-notes.ts`)) {
    try {
      // With the run's own GH_TOKEN: under CD the release job's token, which may write Releases (bsoneca/pronto's
      // cd.yml: contents write, pull-requests read). A job started with SessionCreate cannot reach the owner's
      // gh login in the keychain, so that token is the only login there; launchd's run uses the owner's.
      // This run as release-notes reads a released one: end() writes it to runs.jsonl only after the notes, and an app
      // on a command target has no other record of the revision it just made live (PRONTO-205).
      const current = JSON.stringify({ ...run, outcome: outcomes.released, ended: local(Date.now()) });
      const n = await child(Deno.execPath(), ["run", "-A", "release-notes/release-notes.ts", app, "publish", String(run.revision)], dir, { ...Deno.env.toObject(), RELEASE_NOTES_RUN: current });
      run.notes = n.code === 0 ? "published" : `failed (exit ${n.code})`;
    } catch (e) { run.notes = `failed (${(e as Error).message.split("\n")[0]})`; }
    say(`release notes ${run.notes}`);
  }
  // 6b. The release's source maps (pronto-errors: errors/sourcemaps.ts), when the app sends them and the revision is new:
  // the bundles built again from the tree released, with their maps, sent to GlitchTip, so a page's error there shows its
  // original file, function and line. Its output is in the run's log; whatever it does, the run's outcome stays.
  if (run.revision !== before && exists(`${dir}/errors/sourcemaps.ts`)) {
    try {
      const m = await child(Deno.execPath(), ["run", "-A", "--no-config", "errors/sourcemaps.ts", "upload"], dir, Deno.env.toObject());
      run.maps = m.code === 0 ? "sent" : `failed (exit ${m.code})`;
    } catch (e) { run.maps = `failed (${(e as Error).message.split("\n")[0]})`; }
    say(`source maps ${run.maps}`);
  }
  // 7. The hooks (releaseCron.hooks, on `released`), each in the run's worktree with the worktree, the app and the commit
  // appended (the dev flow's board is one: devflow/hook.ts released, which tells the app's Merged issues whose pull request
  // this release holds that they are Live, a flagless fix Done; its token is PLANE_TOKEN or Secret Manager's). The hook finds
  // `cue` as mise's newest when the PATH has none (boardEnv). A hook that fails is logged and never changes the run's outcome.
  const hooked: string[] = [];
  for (const h of hooksOf(cron.hooks, "released")) {
    const argv = hookArgv(h, wt, appRel.split("/").pop()!, head);
    let result: string;
    try {
      const r = await child(argv[0] === "deno" ? Deno.execPath() : argv[0], argv.slice(1), wt, boardEnv(Deno.env.toObject(), Deno.env.get("HOME") ?? "", cueVersions()));
      result = r.code === 0 ? "ok" : `failed (exit ${r.code})`;
    } catch (e) { result = `failed (${(e as Error).message.split("\n")[0]})`; }
    hooked.push(`${h.command.slice(0, 3).join(" ")} ${result}`);
    say(`hook ${h.on} ${h.command.join(" ")}: ${result}`);
  }
  if (hooked.length) run.hooks = hooked;
  // A release that changed nothing Cloud Run runs (tests, config) keeps the revision: said, so it
  // does not read as a deploy that never went out.
  // The revision stays in the ledger as released; failed flag bookkeeping is the job's nonzero exit, retried by the next wake on the already-serving path.
  const flagsFailed = flagsExit(run.flagsReleased as string | undefined);
  end(outcomes.released, (!target && run.revision === before ? `same image, nothing served changed: ${before} kept` : "") + (flagsFailed ? `${!target && run.revision === before ? "; " : ""}flags bookkeeping ${run.flagsReleased}` : ""), flagsFailed);
} catch (e) {
  step(cron?.steps.error ?? "error");
  const why = (e as Error).message.split("\n")[0];
  end(outcomes.failed, appendWhy(run.why as string | undefined, why), 1, why === causes.signal ? "signal" : "");
}

// releaseCron.flagsReleased: records which flags the release now served reads, so a flag push keeps one it still reads
// (pronto-flags `released`). Its outcome never changes the run's outcome or the confirmed revision, but a failure is the job's nonzero exit (flagsExit). The commit
// it succeeded for is kept in `flags-released`: a run that finds main already serving records again only when that is not head.
async function flagsReleased(dir: string, onlyIfDue: boolean): Promise<string | null> {
  const marker = `${state}/flags-released`;
  if (onlyIfDue && !flagsReleasedDue(exists(marker) ? Deno.readTextFileSync(marker) : null, head)) return null;
  const result = await recordFlagsReleased(cron.flagsReleased, dir, { cwd: wt, env: boardEnv(Deno.env.toObject(), Deno.env.get("HOME") ?? "", cueVersions()) });
  if (result === null) return null;
  // A marker that cannot be written is said with its path and recorded as the bookkeeping's failure (run.flagsReleased), apart from the deploy outcome.
  let err: unknown = null;
  if (result === "ok") { try { Deno.writeTextFileSync(marker, head); } catch (e) { err = (e as Error).message ?? e; } }
  const final = flagsBookkeeping(result, marker, err);
  say(`flags released ${cron.flagsReleased!.join(" ")}: ${final}${final === "ok" ? "" : "; the flags' push keeps every live flag until it is recorded"}`);
  return final;
}

function cueVersions(): string[] {
  try {
    return [...Deno.readDirSync(`${Deno.env.get("HOME")}/.local/share/mise/installs/github-cue-lang-cue`)].map((e) => e.name);
  } catch { return []; }
}
// The cwd for git before the run's checkout exists (a new `wt` is made by worktree(), later): a missing cwd reads as a missing binary (`Failed to spawn '/usr/bin/perl'`).
function gitHere() { return exists(`${wt}/.git`) ? wt : here; }
function exists(p: string) { try { Deno.statSync(p); return true; } catch { return false; } }
