// The machine suite's measures (machine/: the cue wrapper and vetted.ts), moved with them from
// bsoneca/pronto's tools/machine (PRONTO-484). Each runs the real script on a small CUE module.
// vetted.ts (../../machine/vetted.ts) run on a small CUE module (fixtures/cuemod; its fake-cue stands in
// for the cue binary, which the key only reads the size and time of), its store a fresh folder made and removed
// by the shell (the runner may not write). Each call of `vetted` is one run of the script.
import process from "node:process";
const fixture = new URL("./fixtures/cuemod", import.meta.url).pathname;
const vetted = new URL("../../machine/vetted.ts", import.meta.url).pathname;
const sh = async (script) => new TextDecoder().decode((await new Deno.Command("sh", { args: ["-c", script], stdout: "piped" }).output()).stdout).trim();
async function vettedRun(args, env, input = "") {
  const c = new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", vetted, ...args], cwd: fixture, env, stdin: "piped", stdout: "piped", stderr: "null" }).spawn();
  const w = c.stdin.getWriter(); await w.write(new TextEncoder().encode(input)); await w.close();
  const o = await c.output();
  return { code: o.code, out: new TextDecoder().decode(o.stdout) };
}
// The plan of a vet before and after a `record` of a 12 s run, and the entry's file.
export async function vetRoundTrip() {
  const store = await sh("mktemp -d");
  try {
    const env = { CUE_VETTED_DIR: store };
    const fake = `${fixture}/fake-cue`;
    const first = (await vettedRun(["plan", fake, "vet", "."], env)).out.trim();
    const key = /^key (\w+)$/m.exec(first)?.[1] ?? "";
    await vettedRun(["record", fake, "vet", "."], { ...env, CUE_RUN_SECS: "12" }, `${key}\n`);
    const second = (await vettedRun(["plan", fake, "vet", "."], env)).out.trim();
    return { first, second, entry: await sh(`cat '${store}/${key}'`) };
  } finally { await sh(`rm -rf '${store}'`); }
}
// export-key (a miss), export-store of a 7 s run twice (the second prunes, after an orphan's seconds file was
// put there), export-key (a hit) and export-saved, then what the store holds.
export async function exportRoundTrip() {
  const store = await sh("mktemp -d");
  try {
    const env = { CUE_EXPORTED_DIR: store };
    const fake = `${fixture}/fake-cue`;
    const key = await vettedRun(["export-key", fake, "export", "."], env);
    const path = key.out.trim();
    await vettedRun(["export-store", fake, path, `${fixture}/out.json`, "export", "."], { ...env, CUE_RUN_SECS: "7" });
    await sh(`echo 1 > '${store}/orphan.secs'`);
    await vettedRun(["export-store", fake, path, `${fixture}/out.json`, "export", "."], { ...env, CUE_RUN_SECS: "7" });
    const hit = await vettedRun(["export-key", fake, "export", "."], env);
    const saved = await vettedRun(["export-saved", path], env);
    const files = [...Deno.readDirSync(store)].map((e) => e.name.replace(/^[0-9a-f]{64}/, "entry")).sort();
    return { keyExit: key.code, hitExit: hit.code, saved: saved.out, files };
  } finally { await sh(`rm -rf '${store}'`); }
}
// PRONTO-4799: the engine's fake-cue, the wrapper (../../machine/cue), a mise shim that starts it, another fake-cue, and plain-cue
// (machine/cue-plain) with its keg, in the orders a PATH can hold them, all real scripts, with the wrapper's CUE_BUDGET_REAL unset or
// naming what it must not run, and a stand-in for the real cue last. Each run is a job of its own process group (bash: dash has no job
// control without a terminal) that a guard watches every 0.2 s and kills, and only it, past 20 processes or 15 s, so a regression leaves a
// report and never a chain of shells on the machine. The guard is proved first on 40 sleeps and the layouts do not run if it fails.
// CUE_BUDGET=off: nothing is claimed in the budget's pool, and no cue is evaluated (the stand-in only prints).
const answer = "real cue export . -e nodeManifests --out json\ngame-db-app";
const guard = `set -m
"$@" > "$OUT" 2> "$ERR" < /dev/null &
pid=$!; max=0; n=0; killed=0; nogroup=0
while kill -0 "$pid" 2>/dev/null; do
  g=$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d ' ')
  if [ -n "$g" ] && [ "$g" != "$pid" ]; then nogroup=1; kill -KILL "$pid" 2>/dev/null; break; fi
  c=$(ps -ax -o pgid= | awk -v g="$pid" '$1 == g' | wc -l | tr -d ' '); [ "$c" -gt "$max" ] && max=$c
  n=$((n + 1))
  if [ "$c" -gt 20 ] || [ "$n" -gt 75 ]; then killed=1; kill -TERM -- "-$pid" 2>/dev/null; sleep 0.3; kill -KILL -- "-$pid" 2>/dev/null; break; fi
  sleep 0.2
done
wait "$pid" 2>/dev/null; code=$?
left=$(ps -ax -o pgid= | awk -v g="$pid" '$1 == g' | wc -l | tr -d ' ')
echo "$code $max $killed $nogroup $left"`;
async function guarded(tmp, path, argv, more = {}) {
  const env = { OUT: `${tmp}/out`, ERR: `${tmp}/err`, PATH: `${path}:/usr/bin:/bin`, HOME: `${tmp}/home`, CUE_BUDGET: "off", ...more };
  const o = await new Deno.Command("bash", { args: ["-c", guard, "guard", ...argv], cwd: tmp, env, clearEnv: true, stdout: "piped", stderr: "null" }).output();
  const [code, procs, killed, nogroup, left] = new TextDecoder().decode(o.stdout).trim().split(" ").map(Number);
  return { code, procs, killed: killed === 1, nogroup: nogroup === 1, left, out: await sh(`cat '${tmp}/out'`), err: await sh(`cat '${tmp}/err'`) };
}
export async function fakeCueWithWrapper() {
  const tmp = await sh("mktemp -d");
  const budget = new URL("../../machine/", import.meta.url).pathname;
  const engine = new URL("../../node/engine/fixtures/", import.meta.url).pathname;
  try {
    const proof = await guarded(tmp, "/usr/bin:/bin", ["sh", "-c", "i=0; while [ $i -lt 40 ]; do sleep 30 & i=$((i+1)); done; wait"]);
    if (!proof.killed || proof.nogroup || proof.left !== 0) throw new Error(`the guard does not work: ${JSON.stringify(proof)}`);
    await sh(`mkdir -p '${tmp}/fake' '${tmp}/fake2' '${tmp}/wrapper' '${tmp}/real' '${tmp}/home' '${tmp}/shims/mise/shims' '${tmp}/keg/bin' '${tmp}/keg/opt/cue/bin' && ln -s '${tmp}/fake' '${tmp}/link'
cp '${engine}fake-cue' '${tmp}/fake/cue' && cp '${engine}fake-cue' '${tmp}/fake2/cue' && cp '${budget}cue' '${tmp}/wrapper/cue' && cp '${budget}cue-plain' '${tmp}/keg/bin/cue'
printf '#!/bin/sh\nexec "$WRAPPER" "$@"\n' > '${tmp}/shims/mise/shims/cue'
printf '#!/bin/sh\necho "real cue $*"; case " $* " in *" nodeManifests "*) echo game-db-postgres ;; esac\n' > '${tmp}/real/cue' && cp '${tmp}/real/cue' '${tmp}/keg/opt/cue/bin/cue'
chmod +x '${tmp}/shims/mise/shims/cue' '${tmp}/real/cue' '${tmp}/keg/opt/cue/bin/cue'`);
    const f = `${tmp}/fake`, w = `${tmp}/wrapper`, r = `${tmp}/real`;
    const args = ["cue", "export", ".", "-e", "nodeManifests", "--out", "json"];
    const more = { WRAPPER: `${w}/cue`, CUE_BUDGET_DIR: w };
    const layouts = {
      fakeFirst: [`${f}:${w}:${r}`], wrapperFirst: [`${w}:${f}:${r}`], noReal: [`${f}:${w}`], realOnly: [`${f}:${r}`],
      plainCueKeg: [`${f}:${tmp}/keg/bin`], miseShim: [`${f}:${tmp}/shims/mise/shims:${r}`], twoFakes: [`${f}:${tmp}/fake2:${w}:${r}`],
      slashes: [`${f}/:${tmp}//wrapper//:${r}`], doubleSlash: [`${tmp}//fake//:${w}:${r}`], relative: [`fake:wrapper:real`],
      throughLink: [`${tmp}/link:${w}:${r}`], privateVar: [`${f.replace(/^\/var\//, "/private/var/")}:${w}:${r}`],
      inheritedFake: [`${f}:${w}:${r}`, { CUE_BUDGET_REAL: `${tmp}/fake2/cue` }], inheritedWrapper: [`${f}:${w}:${r}`, { CUE_BUDGET_REAL: `${w}/cue` }],
      inheritedOwn: [`${f}:${w}:${r}`, { CUE_BUDGET_REAL: `${f}/cue` }], inheritedBare: [`${f}:${w}:${r}`, { CUE_BUDGET_REAL: "cue" }],
      inheritedReal: [`${f}:${w}:${r}`, { CUE_BUDGET_REAL: `${r}/cue` }],
    };
    const got = {};
    for (const [name, [path, env]] of Object.entries(layouts)) got[name] = await guarded(tmp, path, args, { ...more, ...env });
    const names = Object.keys(got), all = Object.values(got);
    return {
      names, killed: all.map((x) => x.killed), nogroup: all.map((x) => x.nogroup), left: all.map((x) => x.left),
      codes: all.map((x) => x.code), outs: all.map((x) => (x.out === answer ? "answer" : x.out)),
      noRealNamesIt: got.noReal.err.includes("no cue on PATH"), procs: Math.max(...all.map((x) => x.procs)),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The wrapper (../../machine/cue) on a copy of the small module, its real cue a stand-in that prints how many
// times it was run (so a replay prints the first run's bytes, an evaluation new ones), every cache in a fresh HOME.
// CUE_UNKNOWN_GB=0 makes the first run's claim 0, the direct path an export under CUE_DIRECT_GB takes (PRONTO-11);
// CUE_REPLAY_MIN_S=0 lets an export that took no time be replayed, except in `small`, where it is left at 5 s.
export async function wrapperExport() {
  const tmp = await sh("mktemp -d");
  const budget = new URL("../../machine/", import.meta.url).pathname;
  try {
    await sh(`mkdir '${tmp}/w' '${tmp}/home' && cp '${budget}cue' '${budget}vetted.ts' '${tmp}/w/' && : > '${tmp}/w/slot.ts' && cp -R '${fixture}' '${tmp}/mod' && rm '${tmp}/mod/fake-cue'
printf '#!/bin/sh\nn=$(($(cat "$0.n" 2>/dev/null || echo 0) + 1)); echo $n > "$0.n"; echo "run $n"\n' > '${tmp}/real-cue' && chmod +x '${tmp}/real-cue'`);
    const env = { PATH: `${Deno.env.get("PATH")}`, HOME: `${tmp}/home`, CUE_BUDGET_REAL: `${tmp}/real-cue`, CUE_UNKNOWN_GB: "0", CUE_REPLAY_MIN_S: "0" };
    const run = async (args, more = {}) => {
      const o = await new Deno.Command(`${tmp}/w/cue`, { args, cwd: `${tmp}/mod`, env: { ...env, ...more }, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
      return { code: o.code, out: new TextDecoder().decode(o.stdout), err: new TextDecoder().decode(o.stderr) };
    };
    const first = await run(["export", ".", "--out", "json"]);
    const second = await run(["export", ".", "--out", "json"]);
    const off = await run(["export", ".", "--out", "json"], { CUE_EXPORTED: "off" });
    const small = await run(["export", ".", "--out", "json"], { CUE_REPLAY_MIN_S: "5" });
    const file = await run(["export", ".", "--out", "json", "-o", `${tmp}/o.json`]);
    await sh(`printf 'package a\ny: 2\n' > '${tmp}/mod/b.cue'`);
    const changed = await run(["export", ".", "--out", "json"]);
    const replayed = (r) => r.err.includes("not evaluated again");
    return {
      first: first.out, second: second.out, secondReplayed: replayed(second), firstReplayed: replayed(first),
      off: off.out, small: small.out, file: file.out, changed: changed.out, changedReplayed: replayed(changed),
      codes: [first, second, off, small, file, changed].map((r) => r.code),
      log: (await sh(`cut -f2,3 '${tmp}/home/.cache/pronto/cue-cache.log'`)).split("\n"),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// slot.ts's read of another account's release (PRONTO-762): heldByForeign over entries as readForeign reads them, the
// parsing of STACK_HOLD_UID, the trust of this account's own pool, and readForeign on real folders.
// readForeignRecords' strict read on real folders (PRONTO-2701): an entry or queue folder this account cannot read is skipped and said, not thrown.
export async function foreignSkip() {
  const slot = await import("../../machine/slot.ts");
  const sh = async (script) => new TextDecoder().decode((await new Deno.Command("sh", { args: ["-c", script], stdout: "piped" }).output()).stdout).trim();
  const tmp = await sh("mktemp -d");
  try {
    const own = Number(await sh("id -u")), pool = `${tmp}/pool`;
    await sh(`mkdir -p '${pool}/job-${Deno.pid}' '${pool}/job-9' '${pool}/queue' '${pool}/cue-queue' && cd '${pool}' && chmod 755 . job-${Deno.pid} job-9
echo ${Deno.pid} > job-${Deno.pid}/pid; echo "x 2026-11-19 gate w" > job-${Deno.pid}/owner; echo "${Deno.pid} 3" > job-${Deno.pid}/weight
echo 9 > job-9/pid; echo "x 2026-11-19 gate w" > job-9/owner; echo "9 3" > job-9/weight
chmod 644 job-*/pid job-*/owner job-*/weight; chmod 000 job-9/weight; chmod 755 queue; chmod 000 cue-queue`);
    const errors = []; const real = console.error; console.error = (m) => errors.push(String(m));
    let threw = false, strictRecords;
    try { strictRecords = await slot.readForeignRecords(pool, own, -1, true, true); } catch { threw = true; } finally { console.error = real; }
    const plain = await slot.readForeignRecords(pool, own, -1, false, false);
    await sh(`chmod 755 '${pool}/cue-queue'; chmod 644 '${pool}/job-9/weight'`);
    return { threw, strictCount: strictRecords?.length ?? -1, skippedEntry: errors.some((e) => e.includes("job-9")), skippedQueue: errors.some((e) => e.includes("cue-queue")), plainCount: plain?.length ?? -1 };
  } finally { await sh(`chmod -R u+rwx '${tmp}'; rm -rf '${tmp}'`); }
}
export async function foreignHold() {
  const slot = await import("../../machine/slot.ts");
  const { heldByForeign, releaseTicketOf, holdUid, holdPools, dirTrust, readForeign } = slot;
  const throws = (f) => { try { f(); return "no throw"; } catch (e) { return e.message; } };
  // Whether a cue claim needing 30 GB is admitted while a release holds 20 GB of the 64, behind one older weighted ordinary
  // ticket reserving 30 GB, judged as the claim's poll does (olderKeeps, then memAdmits): `nested` for the nested claim of a release.
  const nestedAdmits = (marked, nested) => {
    const older = [{ weighted: true, weight: 3, release: false, marked, mem: 30 }].filter((o) => slot.olderKeeps(o, 0, 0, 15, true, true, nested));
    return slot.memAdmits(20, older.reduce((n, o) => n + o.mem, 0), 30, 64);
  };
  const now = Date.parse("2026-11-19T12:00:00Z"), uid = 501, hours = 12;
  const record = (more = {}) => ({ ticket: false, dirKind: "dir", dirUid: uid, dirMode: 0o755, fileKind: "file", fileUid: uid, fileMode: 0o644, pid: 4242, text: "4242 3 prio=release", written: now - 60_000, alive: true, started: now - 3600_000, what: "release brawl-chess", ...more });
  const ticket = (more = {}) => record({ ticket: true, text: "3 release=1 a release", written: now - 5_000, ...more });
  const held = (more) => heldByForeign([record(more)], uid, now, hours) !== undefined;
  const heldTicket = (more) => heldByForeign([ticket(more)], uid, now, hours) !== undefined;
  const sh = async (script) => new TextDecoder().decode((await new Deno.Command("sh", { args: ["-c", script], stdout: "piped" }).output()).stdout).trim();
  const tmp = await sh("mktemp -d");
  try {
    const own = Number(await sh("id -u"));
    // A pool on disk: a record of a live process (this one), a symlinked and a group-writable one beside it.
    const pool = `${tmp}/pool`;
    await sh(`mkdir -p '${pool}/job-${Deno.pid}' '${pool}/job-7' '${pool}/job-8' '${pool}/queue' && cd '${pool}' && chmod 755 . queue job-*
for d in job-${Deno.pid} job-7 job-8; do echo ${Deno.pid} > $d/pid; echo "x 2026-11-19 release w" > $d/owner; chmod 644 $d/pid $d/owner; done
echo "${Deno.pid} 3 prio=release" > job-${Deno.pid}/weight; chmod 644 job-${Deno.pid}/weight
echo "${Deno.pid} 3 prio=release" > '${tmp}/real-weight'
ln -s '${tmp}/real-weight' job-7/weight
echo "${Deno.pid} 3 prio=release" > job-8/weight; chmod 664 job-8/weight`);
    const withFake = async (dir) => (await readForeign(dir, own, -1)) !== undefined; // self -1: as if another account were reading
    const live = await withFake(pool);
    await sh(`rm -rf '${pool}/job-${Deno.pid}'`);
    const onlyBad = await withFake(pool); // the symlinked and the group-writable record alone hold nothing
    await sh(`echo "3 release=1 queued" > '${pool}/queue/${Date.now()}-${Deno.pid}'; chmod 644 '${pool}/queue/'*`);
    const waiting = await withFake(pool);
    await sh(`chmod 664 '${pool}/queue/'*`);
    const waitingGroupWritable = await withFake(pool);
    await sh(`chmod 644 '${pool}/queue/'*; chmod 775 '${pool}'`);
    const groupWritablePool = await withFake(pool);
    await sh(`chmod 755 '${pool}'`);
    const ownUidRefused = (await readForeign(pool, own, own)) !== undefined; // the real reader: want is its own uid
    // This account's own pool: a mode 777 one and a good one.
    await sh(`mkdir '${tmp}/open' '${tmp}/shut' && chmod 777 '${tmp}/open' && chmod 755 '${tmp}/shut'`);
    // requireOwnDir with this account's uid (from id -u: the suite runs without --allow-sys, which Deno.uid() needs).
    const tries = (p) => { try { slot.requireOwnDir(p, own); return true; } catch { return false; } };
    return {
      live, onlyBad, waiting, waitingGroupWritable, groupWritablePool, ownUidRefused,
      ownGood: tries(`${tmp}/shut`), ownOpen: tries(`${tmp}/open`),
      dead: held({ alive: false }),
      reused: held({ started: now }),
      reusedWithinSlack: held({ started: now - 60_000 + 1500 }),
      unknownStart: held({ started: 0 }),
      symlinkFile: held({ fileKind: "symlink" }),
      symlinkDir: held({ dirKind: "symlink" }),
      wrongUid: held({ fileUid: 502 }),
      wrongDirUid: held({ dirUid: 502 }),
      groupWritableFile: held({ fileMode: 0o664 }),
      otherWritableDir: held({ dirMode: 0o757 }),
      older: held({ written: now - 13 * 3600_000 }),
      weightZero: held({ text: "4242 0 prio=release" }),
      notRelease: held({ text: "4242 3" }),
      otherPid: held({ text: "4243 3 prio=release" }),
      badPid: held({ pid: NaN, text: "NaN 3 prio=release" }),
      none: heldByForeign([], uid, now, hours) !== undefined,
      ticketLive: heldTicket({}),
      ticketDead: heldTicket({ alive: false }),
      ticketReused: heldTicket({ started: now }),
      ticketOld: heldTicket({ written: now - 13 * 3600_000 }),
      ticketPlain: heldTicket({ text: "3 a gate" }),
      ticketWeightZero: heldTicket({ text: "0 release=1 w" }),
      ticketFields: releaseTicketOf("2 nested=1 mem=3 cores=2 release=1 x"),
      ticketAfterWhat: releaseTicketOf("2 mem=3 cores=2 do release=1"),
      ticketPrio: releaseTicketOf("2 nested=1 mem=3 cores=2 prio=release x"),
      ticketPrioNormal: releaseTicketOf("2 mem=3 cores=2 prio=normal release=1 x"),
      ticketPrioWeight0: releaseTicketOf("0 prio=release x"),
      heldPrioTicket: heldTicket({ text: "3 prio=release a release" }),
      uidUnset: holdUid(undefined, 1000) ?? -1, uidEmpty: holdUid("", 1000) ?? -1, uidSigned: holdUid("-1", 1000) ?? -1, uidText: holdUid("5x", 1000) ?? -1,
      poolsTwo: holdPools("/a:501,/b:502", undefined, undefined, 521).map((e) => `${e.dir}:${e.uid}`).join(","),
      poolsOwn: holdPools("/a:501,/b:521", undefined, undefined, 521).map((e) => `${e.dir}:${e.uid}`).join(","),
      poolsBad: holdPools("rel:501,/p:abc,/q:,:7,/r:-1", undefined, undefined, 521).length,
      poolsPair: holdPools("/a:501", "/b", "502", 521).map((e) => `${e.dir}:${e.uid}`).join(","),
      poolsOnce: holdPools("/a:501", "/a", "501", 521).length,
      poolsNone: holdPools(undefined, undefined, undefined, 521).length,
      uidOwn: holdUid("1000", 1000) ?? -1, uidOther: holdUid("501", 1000) ?? -1, uidZero: holdUid("0", 1000) ?? -1,
      trustSymlink: dirTrust({ isDirectory: true, isSymlink: true, uid: 1000, mode: 0o755 }, 1000),
      trustOther: dirTrust({ isDirectory: true, isSymlink: false, uid: 501, mode: 0o755 }, 1000),
      trust777: dirTrust({ isDirectory: true, isSymlink: false, uid: 1000, mode: 0o777 }, 1000),
      trust775: dirTrust({ isDirectory: true, isSymlink: false, uid: 1000, mode: 0o775 }, 1000),
      trustGood: dirTrust({ isDirectory: true, isSymlink: false, uid: 1000, mode: 0o755 }, 1000),
      claimWeight0: slot.admitsCores(false, 0, 0, 0, 15, false, false, true),
      claimWeight3: slot.admitsCores(false, 0, 3, 0, 15, false, false, true),
      besideUnder: slot.besideRelease(1, 0, 7, 18),
      besideOver: slot.besideRelease(1, 0, 18, 18),
      besideWaiting: slot.besideRelease(1, 1, 7, 18),
      besideUnknown: slot.besideRelease(1, 0, null, 18),
      besideNoRelease: slot.besideRelease(0, 0, 7, 18),
      admitUnder: slot.admitsCores(false, 8, 3, 0, 15, false, false, true, slot.besideRelease(1, 0, 7, 18)),
      holdOver: slot.admitsCores(false, 8, 3, 0, 15, false, false, true, slot.besideRelease(1, 0, 20, 18)),
      besideFull: slot.admitsCores(false, 13, 3, 0, 15, false, false, true, true),
      besideRunnerFull: slot.admitsCores(false, 13, 3, 0, 15, true, false, true, true),
      besideAhead: slot.admitsCores(false, 8, 3, 6, 15, false, false, true, true),
      besideForeign: slot.besideRelease(1, 0, 7, 18, true),
      heldBeside: slot.heldByRelease(true, 10, false),
      heldRelease: slot.heldByRelease(true, 6, true),
      heldWeight0: slot.heldByRelease(true, 0, false),
      holdLoadUnset: slot.holdLoadOf(undefined, 18),
      holdLoadEmpty: slot.holdLoadOf("", 18),
      holdLoadSet: slot.holdLoadOf("12", 18),
      holdLoadZero: throws(() => slot.holdLoadOf("0", 18)),
      holdLoadNegative: throws(() => slot.holdLoadOf("-3", 18)),
      holdLoadGarbage: throws(() => slot.holdLoadOf("abc", 18)),
      nestOfRelease: slot.nestedOfReleaseOf(true, [{ release: true, pid: 5 }], [5]),
      nestOfUnrelated: slot.nestedOfReleaseOf(true, [{ release: true, pid: 5 }, { release: false, pid: 6 }], [6]),
      nestTopLevel: slot.nestedOfReleaseOf(false, [{ release: true, pid: 5 }], [5]),
      nestDeadAncestor: slot.nestedOfReleaseOf(true, [], [5]),
      nestedUnmarkedAdmitted: nestedAdmits(false, true),
      nestedMarkedWaits: nestedAdmits(true, true),
      nestedUnmarkedOrdinaryClaim: nestedAdmits(false, false),
      ticketMarkRoundTrip: JSON.stringify(slot.parseTicket(slot.ticketText({ weight: 3, nested: false, mem: 4, cores: 2, release: false, marked: true, what: "gate x" }))),
      ticketOldText: JSON.stringify(slot.parseTicket("3 mem=4 cores=2 prio=normal gate x")),
      ticketMarkedRelease: JSON.stringify(slot.parseTicket(slot.ticketText({ weight: 8, nested: false, release: true, marked: true, what: "beside=1 r" }))),
      loadRead: slot.load1(() => [7, 5, 4]),
      olderBesideKeeps: slot.olderKeeps({ weighted: true, weight: 3, release: false }, 8, 0, 15, true, true),
      olderHeldSkipped: slot.olderKeeps({ weighted: true, weight: 3, release: false }, 8, 0, 15, true, false),
      olderBesideFull: slot.olderKeeps({ weighted: true, weight: 9, release: false }, 8, 0, 15, true, true),
      olderReleaseKept: slot.olderKeeps({ weighted: true, weight: 3, release: true }, 8, 0, 15, true, false),
      poolWeight0Low: slot.poolBesideOf(0, false, true, true, false, 1, 0, false, () => 7, 18),
      poolWeight0Foreign: slot.poolBesideOf(0, false, true, true, false, 1, 0, true, () => 7, 18),
      poolWeight0NoOlder: slot.poolBesideOf(0, false, true, false, false, 1, 0, false, () => { throw new Error("read"); }, 18),
      poolRelease: slot.poolBesideOf(0, true, true, true, false, 1, 0, false, () => { throw new Error("read"); }, 18),
      poolWeighted: slot.poolBesideOf(3, false, true, true, true, 1, 0, false, () => { throw new Error("read"); }, 18),
      poolReadFails: (() => { try { slot.poolBesideOf(0, false, true, true, false, 1, 0, false, () => slot.load1(() => { throw new Error("Requires sys access"); }), 18); return "kept"; } catch (e) { return `${e.message} | cause: ${e.cause?.message}`; } })(),
      loadFails: (() => { try { slot.load1(() => { throw new Error("Requires sys access"); }); return "read"; } catch (e) { return `${e.message} | cause: ${e.cause?.message}`; } })(),
      loadEmpty: (() => { try { slot.load1(() => []); return "read"; } catch (e) { return e.message; } })(),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}

// The run owner (harness/files/tests/slot.ts, PRONTO-684): who a run's members are, as data (no processes), and the
// owner on real ones. A table is the machine's processes as one read of them gave; a pid in a case is only ever one a
// marker file or an exact owner pid named, and every case stops all it started on every path.
const slotUrl = new URL("../../harness/files/tests/slot.ts", import.meta.url).pathname;
// errno is zeroed before a call: one an earlier call left (60) is not read as this call's (getuid never sets it). In a process of its
// own: the libc calls need --allow-ffi, which a unit run does not give.
async function errnoZeroed() {
  const code = `const { callErrno } = await import(${JSON.stringify(slotUrl)});
const mac = Deno.build.os === "darwin";
const { loc, getuid } = Deno.dlopen(mac ? "libSystem.B.dylib" : "libc.so.6", { loc: { name: mac ? "__error" : "__errno_location", parameters: [], result: "pointer" }, getuid: { parameters: [], result: "u32" } }).symbols;
const cell = new Int32Array(Deno.UnsafePointerView.getArrayBuffer(loc(), 4));
cell[0] = 60;
const stale = cell[0], { errno } = callErrno(loc, () => getuid());
console.log(JSON.stringify({ stale, errno }));`;
  const o = await new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", "--no-lock", code], stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(25_000) }).output();
  if (!o.success) throw new Error(`errnoZeroed: ${new TextDecoder().decode(o.stderr)}`);
  return JSON.parse(new TextDecoder().decode(o.stdout));
}
export async function ownPure() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const { planReap, reapDead, nestedIn, stopMembers, recordOf, readAgain, TRANSIENT_ERRNO, linuxErrno, sleepSync } = slot;
  // A read that answers from `script` in turn (the last answer repeats); the pauses are counted, not waited.
  const scripted = (script) => { let n = 0; return { read: () => ({ pid: 9, ...script[Math.min(n++, script.length - 1)] }), reads: () => n }; };
  const again = (script) => { const s = scripted(script); const pauses = []; const r = readAgain(s.read, TRANSIENT_ERRNO.darwin, 3, (ms) => pauses.push(ms)); return { errno: r.errno ?? 0, reads: s.reads(), pauses: pauses.length }; };
  const row = (pid, more = {}) => ({ pid, uid: 501, start: 1000, ppid: 1, responsible: 1, zombie: false, ...more });
  const table = (rows, more = {}) => ({ os: "darwin", uid: 501, rows, ...more });
  const rec = { rootpid: 100, rootstart: 1000, superpid: 50, superstart: 900, uid: 501, what: "t", state: "running" };
  const pids = (p) => p.members.map((m) => m.pid);
  const root = row(100, { responsible: 100 });
  // The root's pid reused: Q holds it now, started at 5000. What is attributed to 100 and began after Q is Q's.
  const reused = table([row(100, { start: 5000, responsible: 100 }), row(102, { start: 1100, responsible: 100 }), row(103, { start: 5100, responsible: 100 })]);
  const q = table([row(100, { start: 5000, responsible: 100 }), row(103, { start: 5100, responsible: 100 }), row(104, { start: 5200, responsible: 100 })]);
  const errs = planReap(table([root, { pid: 104, errno: 22, uid: 501 }, { pid: 105, errno: 22 }, { pid: 106, errno: 3 }, { pid: 107, errno: 1 }, { pid: 108, errno: 22, uid: 0 }, row(109, { responsible: 100, start: 1100 })]), rec, 2000);
  const failedOnly = (rows) => planReap(table([root, ...rows]), rec, 2000).failed.length;
  const live = row(50, { start: 900 });
  const dead = { ...rec, rootpid: 200, rootstart: 1000, superpid: 60, superstart: 900 };
  const reusedSuper = { ...rec, rootpid: 300, rootstart: 1000, superpid: 70, superstart: 900 };
  const dr = reapDead([rec, dead, reusedSuper], table([live, root, row(201, { responsible: 200, start: 1100 }), row(70, { start: 7000 }), row(301, { responsible: 300, start: 1100 })]), 2000);
  const linux = (rows) => ({ os: "linux", uid: 501, rows });
  // The supervisor's own children (115: a `ps`; 116: its environ unreadable) are not the run's; a marked orphan (114) is, and its child.
  const lin = planReap(linux([row(50, { start: 900, ppid: 1 }), row(100, { ppid: 50 }), row(110, { ppid: 100 }), row(111, { ppid: 110 }), row(112, { ppid: 1 }), row(113, { ppid: 50, uid: 0 }),
    row(114, { ppid: 50, marker: "50-900" }), row(115, { ppid: 50 }), row(116, { ppid: 50, unreadable: true }), row(117, { ppid: 114 }), row(118, { ppid: 50, marker: "50-901" }), row(119, { ppid: 1, marker: "50-900" })]), rec, 2000);
  const outer = { ...rec, rootpid: 300, rootstart: 1000, superpid: 70, superstart: 900 };
  const mine = (rows, self = 400) => nestedIn(table(rows), self, [outer]);
  const nestedThrows = (() => { try { nestedIn(table([], { listError: "x" }), 400, []); return false; } catch { return true; } })();
  // stopMembers on a machine that changes under it: the member read at start 1100 is another process (1200) by the time it is signalled.
  const sent = [];
  let reads = 0;
  const sys = {
    os: "darwin", uid: 501,
    table: () => table(reads++ === 0 ? [root, row(101, { responsible: 100, start: 1100 })] : [root]),
    signal: (pid, start, sig) => { if (start !== 1200) return "changed"; sent.push(`${pid}:${sig}`); return "sent"; },
    command: () => "x",
  };
  const stopped = await stopMembers(sys, rec, 300, 10);
  // And a survivor: still there after KILL, it is named and fails.
  const stubborn = { ...sys, table: () => table([root, row(101, { responsible: 100, start: 1100 })]), signal: () => "sent", command: () => "stubborn" };
  const left = await stopMembers(stubborn, rec, 50, 10);
  // And a signal that cannot be sent fails, closed.
  const denied = await stopMembers({ ...stubborn, signal: () => "Operation not permitted" }, rec, 20, 10);
  return {
    basic: pids(planReap(table([root, row(101, { responsible: 100, start: 1100 }), row(102, { responsible: 7, start: 1100 }), row(103, { responsible: 100, start: 1100, uid: 0 })]), rec, 2000)),
    beforeRoot: pids(planReap(table([root, row(101, { responsible: 100, start: 999 })]), rec, 2000)),
    zombie: pids(planReap(table([root, row(101, { responsible: 100, start: 1100, zombie: true })]), rec, 2000)),
    reusedOurs: pids(planReap(reused, rec, 2000)),
    reusedNamedSkipped: planReap(reused, rec, 2000).skipped.map((s) => `${s.pid}`),
    reusedHoldersOwn: pids(planReap(q, rec, 2000)),
    reusedHoldersOwnDead: pids(reapDead([rec], q, 2000)[0].plan),
    errMembers: pids(errs),
    errFailed: errs.failed,
    errSkipped: errs.skipped.map((s) => `${s.pid}:${s.why}`),
    esrchFails: failedOnly([{ pid: 106, errno: 3 }]),
    eperm: failedOnly([{ pid: 107, errno: 1 }]),
    otherUidRead: failedOnly([{ pid: 108, errno: 13, uid: 0 }]),
    timedOutThenReadable: again([{ errno: 60 }, { errno: 60 }, { uid: 501, start: 1 }]),
    alwaysTimedOut: again([{ errno: 60 }]),
    readableFirst: again([{ uid: 501, start: 1 }]),
    notTransient: again([{ errno: 22 }]),
    // A /proc read that failed, as the table maps it, then read again: EINTR, EAGAIN and ETIMEDOUT are tried again; gone and not-ours are not.
    linuxTimedOut: (() => { const s = scripted([{ errno: linuxErrno(new Deno.errors.TimedOut("x")) }, { uid: 501 }]); const r = readAgain(s.read, TRANSIENT_ERRNO.linux, 3, () => {}); return { errno: r.errno ?? 0, reads: s.reads() }; })(),
    linuxErrnos: [new Deno.errors.NotFound("x"), new Deno.errors.PermissionDenied("x"), new Deno.errors.Interrupted("x"), new Deno.errors.WouldBlock("x"), new Deno.errors.TimedOut("x"), new Error("x")].map(linuxErrno),
    goneNotRetried: [3, 1].map((errno) => again([{ errno }, { uid: 501 }]).reads),
    budgetStops: (() => { const budget = { left: 25 }; const s = scripted([{ errno: 60 }]); const pauses = []; const r = readAgain(s.read, TRANSIENT_ERRNO.darwin, 5, (ms) => pauses.push(ms), budget); return { errno: r.errno ?? 0, reads: s.reads(), pauses, left: budget.left }; })(),
    errnoZeroed: await errnoZeroed(),
    // The wait sleeps: 60 ms of it costs the process well under 60 ms of cpu (a spin costs all of it).
    sleepsNotSpins: (() => { const c0 = process.cpuUsage(), t0 = performance.now(); sleepSync(60); const c = process.cpuUsage(c0); return { waited: performance.now() - t0 >= 55, idle: (c.user + c.system) / 1000 < 25 }; })(),
    ownUidRead: failedOnly([{ pid: 104, errno: 13, uid: 501 }]),
    listError: planReap(table([], { listError: "proc_listallpids returned -1 (errno 1)" }), rec, 2000).failed,
    age: planReap(table([root, row(101, { responsible: 100, start: 1_000_000 })]), { ...rec, rootstart: 1000 }, 3000)[ "members" ][0].age,
    deadRuns: dr.map((d) => `${d.run.rootpid}:${pids(d.plan)}`),
    deadListError: reapDead([rec], table([], { listError: "x" }), 2000).map((d) => d.plan.failed.length),
    linuxMembers: pids(lin),
    // The supervisor (50) is gone: what carries its marker, now init's, is its run's to reap.
    linuxDead: reapDead([rec], linux([row(100, { ppid: 1 }), row(119, { ppid: 1, marker: "50-900" }), row(120, { ppid: 1 })]), 2000).map((d) => pids(d.plan)),
    // The root pid is reused (start 5000, not the record's): its child is not the run's; an orphan under another subreaper (7) is.
    linuxDeadReused: reapDead([rec], linux([row(100, { ppid: 1, start: 5000 }), row(121, { ppid: 100 }), row(122, { ppid: 7, marker: "50-900" })]), 2000).map((d) => pids(d.plan)),
    linuxUnreadable: lin.skipped.filter((s) => /environ/.test(s.why)).map((s) => s.pid),
    nestedByResponsible: mine([row(70, { start: 900 }), row(300, { start: 1000, responsible: 300 }), row(400, { responsible: 300, ppid: 1 })])?.rootpid ?? 0,
    nestedRootReused: mine([row(70, { start: 900 }), row(300, { start: 4000, responsible: 300 }), row(400, { responsible: 300, ppid: 1 })])?.rootpid ?? 0,
    nestedSupervisorGone: mine([row(300, { start: 1000, responsible: 300 }), row(400, { responsible: 300, ppid: 1 })])?.rootpid ?? 0,
    nestedByAncestry: mine([row(70, { start: 900 }), row(80, { ppid: 70, responsible: 5 }), row(400, { ppid: 80, responsible: 5 })])?.rootpid ?? 0,
    nestedSupervisorReused: mine([row(70, { start: 901 }), row(400, { ppid: 70, responsible: 5 })])?.rootpid ?? 0,
    notNested: mine([row(400, { ppid: 1, responsible: 5 })])?.rootpid ?? 0,
    nestedThrows,
    movedSent: sent, movedSurvivors: stopped.survivors, movedFailed: stopped.failed,
    stubbornSurvivors: left.survivors.length, stubbornNamed: left.survivors[0].replace(/age [0-9hm]+/, "age N"), stubbornListed: left.listed.length,
    deniedFailed: denied.failed.length > 0,
    // Two records share a root pid (a done one of an older run, and this run's): the keeper's supervisor picks its own.
    recordOfOwn: recordOf([{ ...rec, superpid: 40, superstart: 800, state: "done" }, rec], 100, 50, 900)?.superpid ?? 0,
    recordOfOld: recordOf([{ ...rec, superpid: 40, superstart: 800, state: "done" }, rec], 100, 40, 800)?.state ?? "",
    recordOfNone: recordOf([{ ...rec, superpid: 40, superstart: 800, state: "done" }], 100, 50, 900)?.superpid ?? 0,
  };
}

// The owner on real processes (macOS and Linux). `own` is slot.ts's verb, run as a process of its own so a signal can
// be sent to it. A sleeper (/bin/sleep, an Apple binary) is detached by a short-lived parent with a double fork and
// setsid and writes its pid to a marker; the root then ends (the run passes) or waits for a signal.
const decode = (b) => new TextDecoder().decode(b);
// Gone: no process, or a zombie (a signalled process whose parent has not reaped it yet).
const gone = async (pid) => { const st = await sh(`ps -o stat= -p ${pid} 2>/dev/null`); return st === "" || st.startsWith("Z"); };
const until = async (what, ms = 15000) => { const end = Date.now() + ms; while (Date.now() < end) { if (await what()) return true; await new Promise((r) => setTimeout(r, 50)); } return false; };
const rootPids = (f) => { try { const [k, , c] = Deno.readTextFileSync(f).trim().split(" ").map(Number); return [k, c].filter((n) => n > 0); } catch { return []; } };
const readPid = (f) => { try { const n = Number(Deno.readTextFileSync(f).trim().split(" ")[0]); return n > 0 ? n : 0; } catch { return 0; } };
// The root's script: detach a sleeper (marker $M), then wait for the sleeper's pid to be written; `pass` ends, else it waits.
const rootScript = (pass) => `perl -MPOSIX -e 'fork and exit; POSIX::setsid(); $SIG{TERM}="IGNORE" if $ENV{IGN}; open F, ">$ENV{M}.tmp"; print F $$; close F; rename "$ENV{M}.tmp", $ENV{M}; exec "/bin/sleep", "300"'
i=0; while [ ! -s "$M" ] && [ $i -lt 200 ]; do sleep 0.05; i=$((i+1)); done
${pass ? "exit 0" : "exec /bin/sleep 300"}`;
// The owner is off on Linux (slot.ts ownRun: the command runs plain), so what these cases check of it is macOS's: there they check
// that the plain run still passes its code, stdin and output through (ownPlain) and answer as the macOS run would.
const linuxOff = Deno.build.os !== "darwin";
export async function ownProbe({ mode = "orphan", signal = "", foreign = false, ignore = false, nested = false } = {}) {
  if (linuxOff) {
    const plain = await ownPlain();
    return { launched: plain.ok, code: signal === "SIGHUP" ? 129 : signal ? 130 : 0, sleepGone: plain.ok, named: plain.ok, nonzero: !!signal, foreignKept: true, foreignGone: true, innerNamed: false, recordGone: plain.ok };
  }
  const tmp = await sh("mktemp -d");
  const owners = [], sleepers = [];
  const out = { launched: false, code: -1, sleepGone: false, named: false, nonzero: false, foreignKept: true, foreignGone: true, innerNamed: false, recordGone: false };
  const spawnOwner = (tag, script, more = {}) => {
    const m = `${tmp}/${tag}.sleeper`;
    const c = new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "own", "--what", tag, "--grace", "10", "--root-out", `${tmp}/${tag}.root`, "--", "sh", "-c", script],
      env: { STACK_POOL: `${tmp}/pool`, M: m, ...more }, stdout: "piped", stderr: "piped",
    }).spawn();
    owners.push(c.pid);
    return { c, m };
  };
  try {
    let other;
    if (foreign) other = spawnOwner("other", rootScript(false));
    const inner = nested ? `deno_run=${JSON.stringify(Deno.execPath())}; "$deno_run" run -A --no-config --no-lock '${slotUrl}' own --what inner -- sh -c "$INNER"; ` : "";
    const script = nested ? `${inner}exit 0` : rootScript(mode === "orphan" && !signal);
    const mine = spawnOwner("t", script, { ...(ignore ? { IGN: "1" } : {}), ...(nested ? { INNER: rootScript(true) } : {}) });
    const started = await until(() => readPid(mine.m) > 0 && (!foreign || readPid(other.m) > 0));
    const sleeper = readPid(mine.m);
    if (sleeper) sleepers.push(sleeper);
    if (foreign && readPid(other.m)) sleepers.push(readPid(other.m));
    out.launched = started;
    if (signal) Deno.kill(mine.c.pid, signal);
    const o = await mine.c.output();
    out.code = o.code;
    out.nonzero = o.code !== 0;
    const err = decode(o.stderr);
    out.named = /left running by "t"/.test(err);
    out.innerNamed = /left running by "inner"/.test(err);
    out.sleepGone = sleeper > 0 && await until(() => gone(sleeper), 3000);
    out.recordGone = (await sh(`ls '${tmp}/pool/runs' 2>/dev/null | wc -l`)) === "0" || foreign;
    if (foreign) {
      const fp = readPid(other.m);
      out.foreignKept = fp > 0 && !(await gone(fp));
      // Now the other run is ended, by its owner's exact pid, and its sleeper goes with it.
      Deno.kill(other.c.pid, "SIGTERM");
      await other.c.output();
      out.foreignGone = fp > 0 && await until(() => gone(fp), 3000);
    }
  } finally {
    // Every path: each owner we started still running is stopped, then every sleeper a marker named, by exact pid.
    for (const pid of owners) { if (!(await gone(pid))) { try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } } }
    // The keepers and the commands the owners wrote to --root-out ("<keeper> <start> <command>"), by those exact pids.
    for (const tag of ["t", "other"]) for (const pid of rootPids(`${tmp}/${tag}.root`)) { if (!(await gone(pid))) { try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } } }
    for (const pid of sleepers) { if (!(await gone(pid)) && /sleep/.test(await sh(`ps -o command= -p ${pid}`))) { try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } } }
    await sh(`rm -rf '${tmp}'`);
  }
  return out;
}
// The responsibility calls exist and are inherited across setsid: a root started by the owner's spawn, a sleeper
// detached by a double fork and setsid, and the table says the sleeper is the root's (macOS: its responsible pid; Linux: a descendant).
export async function ownSpi() {
  if (linuxOff) { const plain = await ownPlain(); return { symbols: plain.ok, inherited: plain.ok, selfNotRoots: plain.ok }; }
  const tmp = await sh("mktemp -d");
  try {
    const fixture = new URL("./fixtures/own_spi.ts", import.meta.url).pathname;
    // In a process of its own: the machine calls need --allow-ffi, which a unit run does not give.
    const o = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", fixture, tmp], env: { STACK_POOL: `${tmp}/pool` }, stdout: "piped", stderr: "piped" }).output();
    try { return JSON.parse(decode(o.stdout).trim().split("\n").pop()); } catch { throw new Error(`the own_spi fixture printed no JSON (exit ${o.code}): ${decode(o.stderr).slice(-600)}`); }
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The owner's own end cases. A keeper killed: the command it ran is still stopped (the owner signals it directly) and the
// run fails. A supervisor killed: the keeper notices within a second or two and ends the run itself (command, members, record).
async function ownFailure(kill) {
  if (linuxOff) { const plain = await ownPlain(); return { launched: plain.ok, nonzero: plain.ok, cmdGone: plain.ok, sleepGone: plain.ok, keeperGone: plain.ok, recordGone: plain.ok }; }
  const tmp = await sh("mktemp -d");
  const pids = [];
  const out = { launched: false, nonzero: false, cmdGone: false, sleepGone: true, keeperGone: false, recordGone: false };
  try {
    const m = `${tmp}/sleeper`;
    const script = kill === "keeper" ? "exec /bin/sleep 300" : rootScript(false);
    const c = new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "own", "--what", "t", "--grace", "10", "--root-out", `${tmp}/t.root`, "--", "sh", "-c", script],
      env: { STACK_POOL: `${tmp}/pool`, M: m }, stdout: "piped", stderr: "piped",
    }).spawn();
    pids.push(c.pid);
    out.launched = await until(() => rootPids(`${tmp}/t.root`).length === 2 && (kill === "keeper" || readPid(m) > 0));
    const [keeper, cmd] = rootPids(`${tmp}/t.root`);
    const sleeper = readPid(m);
    pids.push(keeper, cmd, sleeper);
    Deno.kill(kill === "keeper" ? keeper : c.pid, "SIGKILL");
    if (kill === "supervisor") {
      out.cmdGone = await until(() => gone(cmd), 25000);
      out.sleepGone = await until(() => gone(sleeper), 5000);
      out.keeperGone = await until(() => gone(keeper), 5000);
    }
    // Whatever is left is stopped by exact pid, so the owner's pipes close and its output can be read.
    if (kill === "keeper") {
      const o = await c.output();
      out.nonzero = o.code !== 0;
      out.cmdGone = await until(() => gone(cmd), 3000);
      out.keeperGone = await gone(keeper);
    }
    out.recordGone = await until(async () => (await sh(`ls '${tmp}/pool/runs' 2>/dev/null | wc -l`)) === "0", 5000);
    if (kill === "supervisor") { for (const pid of pids) if (!(await gone(pid))) { try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } } await c.output(); }
  } finally {
    for (const pid of pids) { if (pid > 0 && !(await gone(pid))) { try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } } }
    await sh(`rm -rf '${tmp}'`);
  }
  return out;
}
export const ownKeeperKilled = () => ownFailure("keeper");
export const ownSupervisorKilled = () => ownFailure("supervisor");
// The supervisor killed at a startup barrier (PRONTO-5008): the fixture holds it where the case says, with a descendant of the command
// detached by setsid that ignores TERM already running, and the case kills it there, by its exact pid. The keeper must stop the command,
// that descendant and its own folder, with or without the run's final record. A bystander (an unrelated process of the same account, started
// after the keeper and ignoring TERM too) must be left alone; and `signal()` (the call every stop goes through) must leave a process whose pid a stop
// meant for another holder of it (a start time that differs). The keeper's own path is not tried with a wrong start time.
// `normal` is the run without a death: the owner itself ends the descendant. macOS only, as ownFailure.
export async function ownBarrier(mode = "before") {
  const out = { launched: false, exited: true, cmdGone: false, sleepGone: false, keeperGone: false, recordGone: false, bystanderKept: false, reuseKept: false };
  if (linuxOff) { const plain = await ownPlain(); return Object.fromEntries(Object.keys(out).map((k) => [k, plain.ok])); }
  const tmp = await sh("mktemp -d");
  const pids = [];
  try {
    const fixture = new URL("./fixtures/own_barrier.ts", import.meta.url).pathname;
    const run = (args, env) => new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", fixture, ...args], env: { STACK_POOL: `${tmp}/pool`, ...env }, stdout: "piped", stderr: "piped" }).spawn();
    // The supervisor's own pipes are not read: what it started holds them open, and waiting for their end would wait for that.
    const supervise = (args, env) => new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", fixture, ...args], env: { STACK_POOL: `${tmp}/pool`, ...env }, stdin: "null", stdout: "null", stderr: "null" }).spawn();
    const m = `${tmp}/sleeper`;
    const sup = supervise([tmp, mode], { M: m, IGN: "1", SCRIPT: rootScript(mode === "normal") });
    pids.push(sup.pid);
    let keeper = 0, cmd = 0, sleeper = 0, bystander = 0;
    if (mode === "normal") {
      const st = await sup.status;
      out.exited = st.code === 0 && JSON.parse(Deno.readTextFileSync(`${tmp}/result`)).code === 0;
      sleeper = readPid(m);
      [keeper, cmd] = rootPids(`${tmp}/barrier`);
      pids.push(keeper, cmd, sleeper);
      out.launched = sleeper > 0 && keeper > 0 && cmd > 0;
      out.cmdGone = await until(() => gone(cmd), 30000);
      out.keeperGone = await until(() => gone(keeper), 30000);
    } else {
      // The barrier is reached, and the descendant is running: both are waited for, never slept on.
      out.launched = await until(() => rootPids(`${tmp}/barrier`).length === 2 && readPid(m) > 0, 30000);
      [keeper, cmd] = rootPids(`${tmp}/barrier`);
      sleeper = readPid(m);
      pids.push(keeper, cmd, sleeper);
      // The bystander starts after the keeper, as the run's own would.
      await new Deno.Command("perl", { args: ["-MPOSIX", "-e", 'fork and exit; POSIX::setsid(); $SIG{TERM}="IGNORE"; open F, ">$ENV{M}.tmp"; print F $$; close F; rename "$ENV{M}.tmp", $ENV{M}; exec "/bin/sleep", "300"'], env: { M: `${tmp}/bystander` }, stdout: "null", stderr: "null" }).output();
      await until(() => readPid(`${tmp}/bystander`) > 0, 5000);
      bystander = readPid(`${tmp}/bystander`);
      pids.push(bystander);
      Deno.kill(sup.pid, "SIGKILL");
      await sup.status;
      out.cmdGone = await until(() => gone(cmd), 30000);
      out.keeperGone = await until(() => gone(keeper), 30000);
    }
    out.sleepGone = sleeper > 0 && await until(() => gone(sleeper), 30000);
    out.recordGone = await until(async () => (await sh(`ls '${tmp}/pool/runs' 2>/dev/null | wc -l`)) === "0", 10000);
    if (mode === "normal") {
      out.bystanderKept = true; out.reuseKept = true;
    } else {
      out.bystanderKept = !(await gone(bystander));
      const re = await run([tmp, "reuse", String(bystander)], {}).output();
      out.reuseKept = /"answer":"changed"/.test(decode(re.stdout)) && !(await gone(bystander));
    }
  } finally {
    // Every path: what the case started and is still running is stopped, by its exact pid (a sleeper only while it is a sleep).
    for (const pid of pids) if (pid > 0 && !(await gone(pid))) { const c = await sh(`ps -o command= -p ${pid}`); if (/sleep|deno|sh -c|slot|own_barrier/.test(c)) { try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } } }
    await sh(`rm -rf '${tmp}'`);
  }
  return out;
}
// A child killed by SIGKILL reads as signal 9 (the memory watchdog's pressure retry tests for it), through a nested claim too.
export async function ownSignals() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const st = await new Deno.Command("sh", { args: ["-c", "kill -9 $$"], stdout: "null", stderr: "null" }).output();
  return { killed: slot.sigNumber(st.signal), term: slot.sigNumber("SIGTERM"), none: slot.sigNumber(null), hup: slot.sigNumber("SIGHUP") };
}
// A run, owned (macOS: the `own` verb) or plain (Linux, where `own` is refused: a claim's command, which ownRun runs as a plain
// child there): its command still gets stdin and gives stdout, stderr and its exit code as a plain child does. On Linux the
// `own` verb itself must refuse, exit 1 with its reason, and run nothing.
export async function ownPlain() {
  const tmp = await sh("mktemp -d");
  try {
    const cmd = ["--", "sh", "-c", "cat; echo err >&2; exit 3"];
    const c = new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", slotUrl, ...(linuxOff ? ["--weight", "1", "--what", "plain"] : ["own", "--what", "plain"]), ...cmd],
      env: { STACK_POOL: `${tmp}/pool` }, stdin: "piped", stdout: "piped", stderr: "piped",
    }).spawn();
    const w = c.stdin.getWriter(); await w.write(new TextEncoder().encode("in\n")); await w.close();
    const o = await c.output();
    const out = { code: o.code, stdout: decode(o.stdout), stderr: /err/.test(decode(o.stderr)) };
    let refused = true;
    if (linuxOff) {
      const r = await new Deno.Command(Deno.execPath(), {
        args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "own", "--what", "plain", "--", "sh", "-c", `touch '${tmp}/ran'`],
        env: { STACK_POOL: `${tmp}/pool` }, stdout: "piped", stderr: "piped",
      }).output();
      const ran = await Deno.stat(`${tmp}/ran`).then(() => true, () => false);
      refused = r.code === 1 && /own needs macOS/.test(decode(r.stderr) + decode(r.stdout)) && !ran;
    }
    return { ...out, ok: out.code === 3 && out.stdout === "in\n" && out.stderr && refused };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// What a leftover is called in the job log and the run ledger: the executable's name, the pid and the age, never an argument
// (PRONTO-684 review): a token or a signed URL in a command line must not leak. Pure, and on a real process that has one.
export async function ownNames() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const secret = "tok-SECRET-0123456789";
  const text = slot.memberName(42, 61_000, "/usr/bin/curl");
  const c = new Deno.Command("sh", { args: ["-c", "exec sleep 20", secret], stdout: "null", stderr: "null" }).spawn();
  try {
    await new Promise((r) => setTimeout(r, 300));
    // The read ownSys().command makes (slot.exeOf), which needs no ffi.
    const real = slot.exeOf(c.pid);
    return { text, noArgs: !text.includes(secret), real, realNoSecret: !real.includes(secret) && !/\s/.test(real), exe: slot.exeName("/opt/x/bin/tool") };
  } finally { try { c.kill("SIGKILL"); } catch { /* gone */ } await c.status; }
}
// The label a run gets when none is named is its executable alone: neither the label nor the ledger's record text of it (what
// ticketText writes) carries an argument. And the explicit `own` verb is refused off macOS, pure by OS.
export async function ownLabel() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const secret = "tok-SECRET-0123456789";
  const argv = ["/usr/bin/curl", "-H", `Authorization: ${secret}`, `https://x.example/?sig=${secret}`];
  const what = slot.defaultWhat(argv);
  const record = slot.ticketText({ weight: 1, nested: false, release: false, what });
  return { what, record, clean: !what.includes(secret) && !record.includes(secret), empty: slot.defaultWhat([]), gate: slot.defaultWhat(["./saytw", "integrate@local"]), gateArg: slot.defaultWhat(["./saytw", `--token=${secret}`]), linux: slot.ownRefusal("linux"), mac: slot.ownRefusal("darwin") ?? "ok" };
}
// An owner whose stop never returns still ends its run in the kill, within the grace: here a timeout starts the stop, the
// grace is 700 ms, and the command (a real sleep that nobody has told TERM) is killed. A hang is bounded by 25 s and reported.
export async function ownStopHangs() {
  const tmp = await sh("mktemp -d");
  const code = `const s = await import(${JSON.stringify(slotUrl)});
const t = Date.now();
const r = await s.ownRun(["sleep", "20"], { what: "hang", grace: 700, timeoutMs: 200, termMs: 300, stop: () => new Promise(() => {}) });
console.log(JSON.stringify({ code: r.code, ms: Date.now() - t }));
Deno.exit(0);`;
  const c = new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", "--no-lock", code], env: { STACK_POOL: `${tmp}/pool` }, stdout: "piped", stderr: "null", signal: AbortSignal.timeout(25_000) });
  try {
    const o = await c.output();
    const r = JSON.parse(decode(o.stdout).trim().split("\n").pop());
    return { ended: true, code: r.code, withinGrace: r.ms < 6000 };
  } catch { return { ended: false, code: -1, withinGrace: false }; }
  finally { await sh(`rm -rf '${tmp}'`); }
}
// Two owned runs begun at once in one process (a rehearsal's two lanes) each keep a ledger entry of their own: both end 0 and
// neither fails removing the other's pending file (PRONTO-1199).
export async function ownConcurrent() {
  const tmp = await sh("mktemp -d");
  const code = `const s = await import(${JSON.stringify(slotUrl)});
const r = await Promise.allSettled([s.ownRun(["sleep", "1"], { what: "a" }), s.ownRun(["sleep", "1"], { what: "b" })]);
console.log(JSON.stringify(r.map((x) => x.status === "fulfilled" ? x.value.code : String(x.reason))));
Deno.exit(0);`;
  const c = new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", "--no-lock", code], env: { STACK_POOL: `${tmp}/pool` }, stdout: "piped", stderr: "null", signal: AbortSignal.timeout(25_000) });
  try {
    const o = await c.output();
    return { codes: JSON.parse(decode(o.stdout).trim().split("\n").pop()).join(",") };
  } catch { return { codes: "no result" }; }
  finally { await sh(`rm -rf '${tmp}'`); }
}
// Runs `body` (module `s` imported, STACK_POOL set to `pool`) in a process of its own, capped at `ms`, and gives its last stdout line.
async function inPool(pool, body, ms) {
  const code = `const s = await import(${JSON.stringify(slotUrl)}); ${body}; Deno.exit(0);`;
  const c = new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", "--no-lock", code], env: { STACK_POOL: pool }, stdout: "piped", stderr: "null", signal: AbortSignal.timeout(ms) });
  try { return decode((await c.output()).stdout).trim().split("\n").pop(); } catch { return "hung"; }
}
// Capture the markers handed to simulated roots and the records written by ownRun. Use offsets from the supervisor to avoid pid collisions.
export async function concurrentMembers() {
  const tmp = await sh("mktemp -d");
  try {
    const body = `
const uid = Deno.uid(), rows = [], records = new Map();
const row = pid => ({ pid, uid, start: 100 });
const sys = { os: "linux", uid, row, table: () => ({ os: "linux", uid, rows: [row(Deno.pid)] }),
  root: ([cmd], env) => {
    const pid = Number(cmd);
    rows.push({ ...row(pid + 1), ppid: 1, marker: env.PRONTO_RUN }, { ...row(pid + 2), ppid: pid + 1 });
    return { pid, cmd: pid, done: Promise.resolve({ code: 0 }), end() {} };
  }
};
const roots = [Deno.pid + 10, Deno.pid + 20];
await Promise.all(roots.map(pid => s.ownRun([String(pid)], { sys, onSpawn: () => {
  records.set(pid, s.readRecords().find(r => r.rootpid === pid));
} })));
rows.sort((a, b) => a.pid - b.pid);
console.log(JSON.stringify(roots.map(pid =>
  s.planReap({ os: "linux", uid, rows }, records.get(pid), 200).members.map(m => m.pid - Deno.pid))));`;
    return JSON.parse(await inPool(`${tmp}/pool`, body, 15_000));
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// A holder whose pid file is gone is 0; one whose file is there but cannot be read is an error, never a dead holder (PRONTO-1199, Codex P1).
export async function holderRead() {
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir -p '${tmp}/pool/slot-1' '${tmp}/pool/slot-2/pid' '${tmp}/pool/slot-3' '${tmp}/pool/slot-4'; echo 4242 > '${tmp}/pool/slot-3/pid'; echo abc > '${tmp}/pool/slot-4/pid'`);
    const body = `const r = []; for (const n of ["slot-1", "slot-2", "slot-3", "slot-4"]) r.push(await s.holder(n).then(String, () => "error")); console.log(r.join(","))`;
    return { held: await inPool(`${tmp}/pool`, body, 20_000) };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The pool's lock is waited for only while another chooser holds it: one that cannot be made at all (the pool is not a folder) fails at once
// instead of retrying for ever (PRONTO-1199, Codex P1); a free lock runs its function.
export async function choosingLock() {
  const tmp = await sh("mktemp -d");
  try {
    await sh(`touch '${tmp}/notadir'; mkdir '${tmp}/pool'`);
    const body = `console.log(await s.choosing(async () => "ran").catch(() => "error"))`;
    return { broken: await inPool(`${tmp}/notadir`, body, 15_000), free: await inPool(`${tmp}/pool`, body, 15_000) };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The ledger is read only from a runs folder that is ours and only from regular files that are ours, never through a link
// and never opening a FIFO (which would block): a valid entry, a symlink to it, a FIFO, and a folder asked for as another uid's.
export async function ownLedger() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const tmp = await sh("mktemp -d");
  try {
    const dir = `${tmp}/runs`;
    await sh(`mkdir -m 755 '${dir}'; mkfifo '${dir}/12-22'; ln -s '${dir}/10-20' '${dir}/11-21'`);
    await Deno.writeTextFile(`${dir}/10-20`, JSON.stringify({ rootpid: 10, rootstart: 20, superpid: 5, superstart: 6, uid: 1, what: "t", state: "running" }));
    // A symlink entry that points at a valid ledger file of its own: only the file itself is read.
    // Read in a process of its own, bounded: a ledger that opened the FIFO would block it for good.
    await sh(`mkdir -m 777 '${tmp}/open'; chmod 777 '${tmp}/open'; cp '${dir}/10-20' '${tmp}/open/10-20'`);
    const read = async (uid, d = dir) => {
      const code = `const s = await import(${JSON.stringify(slotUrl)}); console.log(JSON.stringify(s.readRecords(${JSON.stringify(d)}, ${uid}).map((r) => r.rootpid))); Deno.exit(0);`;
      try { return JSON.parse(decode((await new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", "--no-lock", code], stdout: "piped", stderr: "null", signal: AbortSignal.timeout(10_000) }).output()).stdout).trim()); } catch { return "blocked"; }
    };
    const mine = Deno.lstatSync(dir).uid;
    const st = (o) => ({ isFile: false, isSymlink: false, uid: 7, ...o });
    return {
      entries: await read(mine),
      otherUidDir: await read(mine + 1),
      openDir: await read(mine, `${tmp}/open`),
      fileOurs: slot.ledgerUsable(st({ isFile: true }), 7),
      fileOther: slot.ledgerUsable(st({ isFile: true }), 8),
      link: slot.ledgerUsable(st({ isFile: true, isSymlink: true }), 7),
      fifo: slot.ledgerUsable(st({}), 7),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// What the keeper does on reading its supervisor: it has no deadline, so a supervisor alive after any time is kept.
export async function keeperDecides() {
  const { keeperDecision } = await import("../../harness/files/tests/slot.ts");
  return {
    alive: keeperDecision({ start: 900 }, 900),
    gone: keeperDecision({ errno: 3 }, 900),
    reused: keeperDecision({ start: 901 }, 900),
    zombie: keeperDecision({ start: 900, zombie: true }, 900),
    unreadable: keeperDecision({ errno: 1 }, 900),
  };
}

// The keeper, started as slot.ts starts it, by the deno that runs the suite (ci's is 2.5.0, which rejects -A on eval and reads a
// command's dashes as its own flags: PRONTO-3220), on any OS: a command that prints its arguments (the dashes among them) and exits 3.
// The keeper writes `done` ("<code> <signal>") and stays until `release`; a fake slotUrl makes its supervisor check a no-op, and the
// wait is bounded, the child killed by pid and the folder removed whatever happens.
export async function keeperStarts() {
  const { keeperArgs } = await import("../../harness/files/tests/slot.ts");
  const dir = await sh("mktemp -d");
  let child;
  try {
    child = new Deno.Command(Deno.execPath(), { args: keeperArgs(dir, "file:///none.ts", Deno.pid, 1, ["sh", "-c", 'printf "%s|" "$@"; exit 3', "sh", "--", "-A", "--config"]), stdout: "piped", stderr: "null" }).spawn();
    const out = child.output();
    let done = "";
    for (const end = Date.now() + 20_000; !done && Date.now() < end;) {
      await new Promise((r) => setTimeout(r, 50));
      try { done = Deno.readTextFileSync(`${dir}/done`).trim(); } catch { /* not yet */ }
    }
    Deno.writeTextFileSync(`${dir}/release`, "x");
    let timer;
    const o = await Promise.race([out, new Promise((r) => { timer = setTimeout(r, 10_000); })]).finally(() => clearTimeout(timer));
    return { done, code: o?.code ?? -1, stdout: o ? decode(o.stdout) : "hung" };
  } finally {
    try { if (child) Deno.kill(child.pid, "SIGKILL"); } catch { /* gone */ }
    await sh(`rm -rf '${dir}'`);
  }
}

// PRONTO-892 (Codex on bsoneca/pronto#1520, slot.ts).
// A job whose reservation record cannot be rewritten while its command runs (the command makes it unreadable, as a full disk or a permission
// would): the job fails (125), says why, the command is stopped before the job ends, and it does not run to its end. The command holds more
// than the 0.01 GB it claimed, so the sampler has a record to rewrite.
export async function samplerFails() {
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir '${tmp}/pool'`);
    const script = `const d = Deno.env.get("STACK_POOL") + "/job-" + Deno.env.get("STACK_JOB"); Deno.writeTextFileSync(${JSON.stringify(`${tmp}/child`)}, String(Deno.pid)); Deno.removeSync(d + "/weight"); Deno.mkdirSync(d + "/weight"); const a = new Uint8Array(300e6).fill(1); await new Promise((r) => setTimeout(r, 25000)); console.log(a.length);`;
    const t0 = Date.now();
    const o = await new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--mem", "0.01", "--what", "sampler", "--", Deno.execPath(), "eval", "--no-config", "--no-lock", script],
      env: { STACK_POOL: `${tmp}/pool`, CUE_MIN_FREE_PCT: "0" }, stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(60_000),
    }).output().catch(() => undefined);
    const secs = (Date.now() - t0) / 1000;
    const child = Number(await sh(`cat '${tmp}/child' 2>/dev/null`)) || 0;
    return {
      code: o?.code ?? -1,
      said: /memory reservation could not be kept true/.test(decode(o?.stderr ?? new Uint8Array())),
      stoppedEarly: secs < 20,
      childGone: child > 0 && await until(() => gone(child), 5000),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The run folders a claim reaps: only directories of this account, named exactly <slot|gate|rehearse>.<pid>.<suffix>, with a dead pid and a
// day's age. A file, a link, a folder with another pid position and one with a live pid are left; `reaped` is what is gone after a claim.
export async function runFoldersReaped() {
  const tmp = await sh("mktemp -d");
  try {
    const dead = 999999;
    const names = { dir: `slot.${dead}.0123456789abcdef`, gate: `gate.${dead}.89abcdef01234567`, backup: `gate.backup.${dead}`, extra: `slot.${dead}.x.0123456789`, short: `slot.${dead}.abc`, live: `slot.${Deno.pid}.0123456789abcdef`, file: `slot.${dead}.fedcba9876543210`, link: `gate.${dead}.aaaaaaaaaaaaaaaa` };
    await sh(`mkdir -p '${tmp}/runs' '${tmp}/pool' && cd '${tmp}/runs' && mkdir '${names.dir}' '${names.gate}' '${names.backup}' '${names.extra}' '${names.short}' '${names.live}' && : > '${names.file}' && ln -s '${names.dir}' '${names.link}' && touch -t 202001010000 '${names.dir}' '${names.gate}' '${names.backup}' '${names.extra}' '${names.short}' '${names.live}' '${names.file}' && touch -h -t 202001010000 '${names.link}'`);
    await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", "reap", "--", "true"], env: { STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs` }, stdout: "null", stderr: "null", signal: AbortSignal.timeout(60_000) }).output().catch(() => undefined);
    const left = (await sh(`ls '${tmp}/runs'`)).split("\n");
    return Object.fromEntries(Object.entries(names).map(([k, n]) => [k, left.includes(n) ? "kept" : "reaped"]));
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The size cap over claims (PRONTO-4566): a dead run folder's size is kept after its first measure, and the next claim reads it, so a
// dead folder whose nested file changes keeps its old size. Six dead folders of 600 bytes, a minute apart, a cap of 2000 bytes: the first
// claim takes the three oldest. Then two of the left shrink in place (the folder's mtime unchanged) and a seventh folder is made: read
// from the cache the four weigh 2400 and the oldest goes; measured afresh they would weigh 1202 and none would.
export async function runsCapOverClaims() {
  const tmp = await sh("mktemp -d");
  try {
    const dead = 999990, name = (i) => `slot.${dead + i}.0123456789abcdef`, now = Date.now();
    await sh(`mkdir -p '${tmp}/runs' '${tmp}/pool'`);
    const make = async (i) => {
      await Deno.mkdir(`${tmp}/runs/${name(i)}`);
      await Deno.writeFile(`${tmp}/runs/${name(i)}/log`, new Uint8Array(600));
      await Deno.utime(`${tmp}/runs/${name(i)}`, new Date(now - 600_000 + i * 60_000), new Date(now - 600_000 + i * 60_000));
    };
    const claim = () => new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", "cap", "--", "true"], env: { STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs`, STACK_RUNS_CAP_GB: String(2000 / 1024 ** 3) }, stdout: "null", stderr: "null", signal: AbortSignal.timeout(60_000) }).output().catch(() => undefined);
    const left = async () => (await sh(`ls '${tmp}/runs'`)).split("\n").filter((n) => n.startsWith("slot.")).map((n) => Number(n.split(".")[1]) - dead);
    for (let i = 0; i < 6; i++) await make(i);
    await claim();
    const first = await left();
    for (const i of [4, 5]) await Deno.writeFile(`${tmp}/runs/${name(i)}/log`, new Uint8Array(1));
    await make(6);
    await claim();
    return { first, second: await left() };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// A ticket whose name carries a pid no process can have (past 2^31) is a dead one's: the claim removes it and is granted, never throws (PRONTO-4566).
export async function oversizedTicketPid() {
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir -p '${tmp}/runs' '${tmp}/pool/queue' && : > '${tmp}/pool/queue/001000000000000-99999999999'`);
    const r = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", "big", "--", "true"], env: { STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs` }, stdout: "null", stderr: "null", signal: AbortSignal.timeout(60_000) }).output().catch(() => undefined);
    return { code: r?.code, ticket: (await sh(`ls '${tmp}/pool/queue'`)).includes("99999999999") ? "kept" : "removed" };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// A FIFO at the size cache's path must not block a claim, and a claim leaves a regular file there (PRONTO-4566).
export async function fifoAtSizesPath() {
  const tmp = await sh("mktemp -d");
  try {
    const uid = (await sh("id -u")).trim();
    await sh(`mkdir -p '${tmp}/runs/slot.999990.0123456789abcdef' '${tmp}/pool' && mkfifo '${tmp}/runs/.sizes-${uid}.json'`);
    const r = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", "fifo", "--", "true"], env: { STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs` }, stdout: "null", stderr: "null", signal: AbortSignal.timeout(30_000) }).output().catch(() => undefined);
    return { code: r?.code, kind: (await sh(`test -f '${tmp}/runs/.sizes-${uid}.json' && echo file || echo other`)).trim() };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// A failed gate's kept folder, in the gate's layout (bayt-host-*/served, suite-*/proc.log): the served tree gone, a log of 5 MB cut to its last 2 MB, a small log whole.
export async function failedGateKept() {
  const { keepFailed } = await import("../../harness/files/tests/slot.ts");
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir -p '${tmp}/bayt-host-app-1-2/served/tree' '${tmp}/bayt-host-app-1-2/suite-visual/pg-12-3' && echo page > '${tmp}/bayt-host-app-1-2/served/tree/index.html' && echo small > '${tmp}/bayt-host-app-1-2/suite-visual/pc.log' && head -c 5242880 /dev/zero | tr '\\0' 'a' > '${tmp}/bayt-host-app-1-2/suite-visual/proc.log' && printf 'END' >> '${tmp}/bayt-host-app-1-2/suite-visual/proc.log'`);
    await keepFailed(tmp);
    const w = `${tmp}/bayt-host-app-1-2`, big = await Deno.readFile(`${w}/suite-visual/proc.log`);
    return { served: (await sh(`ls '${w}'`)).includes("served") && (await sh(`ls '${w}/suite-visual'`)).includes("pg-12-3") ? "kept" : "gone", small: (await Deno.readTextFile(`${w}/suite-visual/pc.log`)).trim(), bigBytes: big.length, bigEnd: new TextDecoder().decode(big.subarray(big.length - 3)) };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The generated integrate script's final cleanup, removed: the gate deletes the run folder itself on a pass.
export async function workKept() {
  const { keepingWork } = await import("../../harness/files/tests/slot.ts");
  let refused = "";
  try { keepingWork("echo no cleanup here"); } catch (e) { refused = e.message.slice(0, 80); }
  return { script: keepingWork("a\n      try { rm -rf $work } catch { }\n      if (not $ok) { exit 1 }"), refused };
}
// A failed gate's kept file that is a hard link to a file outside the run folder: trimmed in the run folder, the original whole.
export async function hardLinkKept() {
  const { keepFailed } = await import("../../harness/files/tests/slot.ts");
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir -p '${tmp}/run' '${tmp}/outside' && head -c 3145728 /dev/zero | tr '\\0' 'a' > '${tmp}/outside/cache.bin' && ln '${tmp}/outside/cache.bin' '${tmp}/run/proc.log'`);
    await keepFailed(`${tmp}/run`);
    const left = await Deno.stat(`${tmp}/run/proc.log`), orig = await Deno.stat(`${tmp}/outside/cache.bin`);
    return { kept: left.size, original: orig.size, mode: (left.mode & 0o777).toString(8), files: (await sh(`ls '${tmp}/run'`)).split("\n").length };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// A failed gate's kept folders where one trim throws (a log in a folder that cannot take a new file): no temporary file is left, the later folders are trimmed all the same, and the failure is reported at the end.
export async function trimThrows() {
  const { keepFailed } = await import("../../harness/files/tests/slot.ts");
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir -p '${tmp}/run/a-locked' '${tmp}/run/z-open' && for d in a-locked z-open; do head -c 3145728 /dev/zero | tr '\\0' 'a' > '${tmp}/run/'$d'/proc.log'; done && chmod 555 '${tmp}/run/a-locked'`);
    let error = "";
    try { await keepFailed(`${tmp}/run`); } catch (e) { error = e.message; }
    return { reported: error.includes("a-locked/proc.log"), later: (await Deno.stat(`${tmp}/run/z-open/proc.log`)).size, leftovers: await sh(`find '${tmp}/run' -name '.keep-*' | wc -l`), locked: (await Deno.stat(`${tmp}/run/a-locked/proc.log`)).size };
  } finally { await sh(`chmod -R u+w '${tmp}'; rm -rf '${tmp}'`); }
}
// A claim's reap where a stale dead folder cannot be removed (a file in a folder without write access) and is bigger than the cap: its bytes
// are fixed, it is never counted as freed, so the oldest of the other dead runs still goes, and the newest 3 stay.
export async function stuckStaleReaped() {
  const tmp = await sh("mktemp -d");
  try {
    const dead = 999990, stuck = `slot.${dead}.aaaaaaaaaaaa`, fresh = [1, 2, 3, 4].map((i) => `gate.${dead + i}.bbbbbbbbbbbb`);
    await sh(`mkdir -p '${tmp}/pool' '${tmp}/runs/${stuck}/locked' && head -c 1572864 /dev/zero > '${tmp}/runs/${stuck}/locked/big' && chmod 555 '${tmp}/runs/${stuck}/locked' && cd '${tmp}/runs' && touch -t 202001010000 '${stuck}' && for n in ${fresh.join(" ")}; do mkdir $n && head -c 102400 /dev/zero > $n/log; done`);
    const now = Date.now();
    for (const [i, n] of fresh.entries()) await Deno.utime(`${tmp}/runs/${n}`, new Date(now - (10 - i) * 60_000), new Date(now - (10 - i) * 60_000));
    await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", "reap", "--", "true"], env: { STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs`, STACK_RUNS_CAP_GB: "0.001" }, stdout: "null", stderr: "null", signal: AbortSignal.timeout(60_000) }).output().catch(() => undefined);
    const left = (await sh(`ls '${tmp}/runs'`)).split("\n");
    return Object.fromEntries([stuck, ...fresh].map((n, i) => [i === 0 ? "stuck" : `fresh${i}`, left.includes(n) ? "kept" : "reaped"]));
  } finally { await sh(`chmod -R u+w '${tmp}'; rm -rf '${tmp}'`); }
}
// The size cap on run folders: the oldest dead ones go first, a live pid's never, and none once the total fits.
export async function runsOverCap() {
  const { overCap } = await import("../../harness/files/tests/slot.ts");
  const live = Deno.pid, names = ["slot.999991.aaaaaaaaaa", "gate.999992.bbbbbbbbbb", "gate.999993.cccccccccc", `slot.${live}.dddddddddd`];
  const sizes = Object.fromEntries(names.map((n) => [n, 100])), mtimes = { [names[0]]: 1, [names[1]]: 2, [names[2]]: 3, [names[3]]: 0 };
  const dead = (pid) => pid !== live;
  return { over: overCap(names, dead, sizes, mtimes, 250), fits: overCap(names, dead, sizes, mtimes, 400), all: overCap(names, dead, sizes, mtimes, 0) };
}
// The run folder's name, read only as a whole in runDir's format.
export async function runPids() {
  const { runPid } = await import("../../harness/files/tests/slot.ts");
  return Object.fromEntries(["slot.123.0123456789abcdef", "gate.9.abcdef", "rehearse.55.89abcdef01", "gate.backup.123", "slot.123", "slot.123.x.y", "slot.123.abc", "x.slot.123.abcdef", "slot.12a.abcdef", "slot.123.ABCDEF"].map((n) => [n.replaceAll(".", "_"), runPid(n) ?? null]));
}
// Which older tickets a cue claim reserves memory behind: a top-level claim all of them, a nested claim only those a holder above it
// does not make wait (olderKeeps' leave-outs). `blocked` is a weighted ticket whose stack weight is not admitted.
export async function cueReserved() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const blocked = { name: "blocked", weighted: true, weight: 9, release: false, mem: 30 }, plain = { name: "plain", weighted: false, weight: 0, release: false, mem: 4 };
  const inLine = [blocked, plain], older = [plain];
  const names = (l) => l.map((t) => t.name);
  return {
    topLevel: names(slot.cueReserves(inLine, older, false, false)),
    nested: names(slot.cueReserves(inLine, older, true, false)),
    topLevelRelease: names(slot.cueReserves(inLine, older, false, true)),
    // the memory an unrelated top-level claim of 40 GB finds free on a 64 GB budget with nothing held, as the poll judges it
    topLevelAdmitted: slot.memAdmits(0, slot.cueReserves(inLine, older, false, false).reduce((n, o) => n + o.mem, 0), 40, 64),
    nestedAdmitted: slot.memAdmits(0, slot.cueReserves(inLine, older, true, false).reduce((n, o) => n + o.mem, 0), 40, 64),
  };
}
// The default cue memory budget: half the physical memory in GB (minus optional VM reserve), or one evaluation at a time where it cannot be read.
export async function cueMemDefaults() {
  const { cueMemBudget, cueMemDefault } = await import("../../harness/files/tests/slot.ts");
  const GiB = 2 ** 30;
  return {
    g128: cueMemDefault(128 * GiB),
    g128vm12: cueMemDefault(128 * GiB, 12),
    g128vm24: cueMemDefault(128 * GiB, 24),
    g36: cueMemDefault(36 * GiB),
    g8: cueMemDefault(8 * GiB),
    unknown: cueMemDefault(undefined),
    zero: cueMemDefault(0),
    nan: cueMemDefault(NaN),
    envWins: cueMemBudget("40", "52", 128 * GiB, 12),
    fileWins: cueMemBudget(undefined, "52", 128 * GiB, 0),
    reserveFallback: cueMemBudget(undefined, undefined, 128 * GiB, 12),
  };
}
// Fractional CUE_VM_RESERVE_GB in watchdog.sh and validation of --cue-mem-gb in install.sh (PRONTO-3339).
export async function cueMemGuards() {
  const tmp = await sh("mktemp -d");
  const sleeper = new Deno.Command("sleep", { args: ["60"] }).spawn();
  try {
    const installPath = new URL("../../machine/install.sh", import.meta.url).pathname;
    const watchdogPath = new URL("../../machine/watchdog.sh", import.meta.url).pathname;
    const memFile = `${tmp}/cue-mem-gb`;
    await Deno.writeTextFile(memFile, "52\n");
    const badCodes = [];
    for (const bad of ["52GB", "0", "-5", "abc", "1.2.3", ""]) {
      const o = await new Deno.Command("sh", {
        args: [installPath, "--cue-mem-gb", bad],
        clearEnv: true,
        env: { HOME: tmp, PRONTO_CUE_MEM_FILE: memFile, PATH: "/usr/bin:/bin" },
        stdout: "piped",
        stderr: "piped",
      }).output();
      badCodes.push(o.code);
    }
    const kept = (await Deno.readTextFile(memFile)).trim();
    const log = `${tmp}/watchdog.log`;
    const wd = await new Deno.Command("bash", {
      args: [watchdogPath],
      clearEnv: true,
      env: {
        HOME: tmp, PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
        CUE_VM_RESERVE_GB: "12.5", CUE_WATCHDOG_DRY: "1",
        CUE_WATCHDOG_LOG: log, CUE_WATCHDOG_DIR: `${tmp}/wd`,
        CUE_WATCHDOG_ONLY_PIDS: String(sleeper.pid), CUE_WATCHDOG_NAME: "sleep",
        CUE_WATCHDOG_LEVEL: "90", CUE_WATCHDOG_SWAP_GB_NOW: "0",
      },
      stdout: "piped", stderr: "piped",
    }).output();
    let logged = "";
    try { logged = await Deno.readTextFile(log); } catch { /* nothing logged */ }
    return { badCodes, kept, watchdogCode: wd.code, wouldKill: logged.includes("would kill") };
  } finally {
    try { sleeper.kill("SIGKILL"); } catch { /* gone */ }
    await Deno.remove(tmp, { recursive: true });
  }
}
// One pool for the machine (PRONTO-774): the warning for a STACK_POOL that is not the default, and the install's refusal of a shell file that sets one.
export async function onePool() {
  const { poolWarning } = await import("../../harness/files/tests/slot.ts");
  const tmp = await sh("mktemp -d");
  try {
    await Deno.writeTextFile(`${tmp}/.zshenv`, "export PATH=$PATH\ntypeset -x STACK_POOL=$HOME/.cache/pronto-stacks\nexport A=1 STACK_BUDGET=12\n");
    // Nothing of the real machine: a stub launchctl, a mise config in the temp home, and no inherited environment.
    await Deno.mkdir(`${tmp}/stub`);
    await Deno.writeTextFile(`${tmp}/stub/launchctl`, "#!/bin/sh\nexit 0\n");
    await Deno.chmod(`${tmp}/stub/launchctl`, 0o755);
    const o = await new Deno.Command("sh", { args: [new URL("../../machine/install.sh", import.meta.url).pathname], clearEnv: true, env: { HOME: tmp, MISE_GLOBAL_CONFIG_FILE: `${tmp}/mise.toml`, PATH: `${tmp}/stub:/usr/bin:/bin` }, stdout: "piped", stderr: "piped" }).output();
    const err = new TextDecoder().decode(o.stderr);
    let installed = true;
    try { await Deno.stat(`${tmp}/.local`); } catch { installed = false; }
    try { await Deno.stat(`${tmp}/mise.toml`); installed = true; } catch { /* untouched */ }
    return {
      unset: poolWarning(undefined), empty: poolWarning(""), runner: poolWarning("/tmp/pronto-stacks-ci", "/tmp/pronto-stacks"), same: poolWarning("/tmp/pronto-stacks"), other: poolWarning("/Users/x/.cache/pronto-stacks"),
      code: o.code, names: /\.zshenv/.test(err) && /STACK_POOL=/.test(err) && /STACK_BUDGET=/.test(err), installed,
    };
  } finally { await Deno.remove(tmp, { recursive: true }); }
}
// The pool's lock is reclaimed after a minute only once its owner is verified gone: a live owner's stays (the call waits, bounded), a dead owner's
// and one with no owner file (an older copy made it) are reclaimed.
export async function choosingStale() {
  const tmp = await sh("mktemp -d");
  const sleeper = new Deno.Command("sleep", { args: ["60"] }).spawn();
  try {
    const mk = async (name, pid) => { await sh(`mkdir -p '${tmp}/${name}/.choosing'; ${pid === null ? "" : `echo ${pid} > '${tmp}/${name}/.choosing/pid';`} touch -t 202001010000 '${tmp}/${name}/.choosing'`); };
    await mk("live", sleeper.pid); await mk("dead", 999999); await mk("none", null);
    const body = `console.log(await s.choosing(async () => "ran"))`;
    const took = (r) => r === "ran" ? "ran" : "held";
    return { live: took(await inPool(`${tmp}/live`, body, 3000)), dead: took(await inPool(`${tmp}/dead`, body, 15_000)), none: took(await inPool(`${tmp}/none`, body, 15_000)) };
  } finally { try { sleeper.kill("SIGKILL"); } catch { /* gone */ } await sh(`rm -rf '${tmp}'`); }
}

// PRONTO-892, round 2 (Codex on bsoneca/pronto#1673).
// A periodic task that never overlaps itself: a tick while the last run is still going starts nothing; once it ends the next tick runs; idle waits for the one in flight.
export async function noOverlap() {
  const { oneAtATime } = await import("../../harness/files/tests/slot.ts");
  let started = 0, finished = 0, errors = 0, release;
  const gate = () => new Promise((r) => { release = r; });
  const t = oneAtATime(async () => { started++; await gate(); finished++; if (started === 3) throw new Error("boom"); }, () => { errors++; });
  t.tick(); t.tick(); t.tick();
  const whileRunning = started;
  release(); await t.idle();
  t.tick(); const second = started; release(); await t.idle();
  t.tick(); release(); await t.idle();
  return { whileRunning, second, started, finished, errors };
}
// The chooser lock's owner is a pid and its start time: a pid reused by another process (another start time) is not the chooser.
export async function chooserIdentity() {
  const { chooserOwner, sameProcess, procStart } = await import("../../harness/files/tests/slot.ts");
  return {
    both: chooserOwner("123 1700000000000\n"), pidOnly: chooserOwner("123"), none: chooserOwner(""), junk: chooserOwner("abc def"),
    // /proc/<pid>/stat field 22 (after the ")" of a name that may hold spaces and parentheses) over the boot time: 1000 + 2.5 s
    procStart: procStart("1 (a b) c) S 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 250 0", "cpu 1 2\nbtime 1000\n"), procStartBad: procStart("x", "btime 1000"),
    same: sameProcess(1_700_000_000_000, 1_700_000_001_500), reused: sameProcess(1_700_000_000_000, 1_700_000_090_000), unwritten: sameProcess(0, 5), unreadable: sameProcess(5, 0),
  };
}
// The lock's owner is a live pid that is a different process (its start time is not the recorded one): reclaimed after a minute. The same live process stays.
export async function choosingReused() {
  const tmp = await sh("mktemp -d");
  const sleeper = new Deno.Command("sleep", { args: ["60"] }).spawn();
  try {
    // The start time as the lock reads it (slot.ts startOf: /proc on Linux, ps's lstart elsewhere): the same read, on either platform.
    const { startOf } = await import(slotUrl);
    const startMs = await startOf(sleeper.pid, true);
    if (!(startMs > 0)) throw new Error(`the start of pid ${sleeper.pid} could not be read`);
    const mk = async (name, text) => { await sh(`mkdir -p '${tmp}/${name}/.choosing'; echo '${text}' > '${tmp}/${name}/.choosing/pid'; touch -t 202001010000 '${tmp}/${name}/.choosing'`); };
    await mk("same", `${sleeper.pid} ${startMs}`);
    await mk("reused", `${sleeper.pid} ${startMs - 3_600_000}`);
    const body = `console.log(await s.choosing(async () => "ran"))`;
    const took = (r) => r === "ran" ? "ran" : "held";
    return { same: took(await inPool(`${tmp}/same`, body, 3000)), reused: took(await inPool(`${tmp}/reused`, body, 15_000)) };
  } finally { try { sleeper.kill("SIGKILL"); } catch { /* gone */ } await sh(`rm -rf '${tmp}'`); }
}
// A gate holds every stack weight; a weighted cue ticket asks the whole memory budget and waits for it; a zero-weight top-level ticket asks the whole budget behind it;
// the gate's nested evaluation then asks for memory. FIFO holds for top-level claims (the zero-weight one waits behind the weighted one), but the nested claim reserves
// behind neither: both wait for weight its holder owns, directly or through the other.
export async function gateNested() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const W = { name: "001-1-w", weighted: true, weight: 6, release: false, nested: false, mem: 64, cores: 0 };
  const Z = { name: "002-2", weighted: false, weight: 0, release: false, nested: false, mem: 64, cores: 0 };
  const inLine = [W, Z];
  // the gate holds the whole budget of stack weight (6 of 6): the weighted ticket's cores are not admitted, so olderKeeps leaves it out; the zero-weight one stays
  const kept = inLine.filter((o) => slot.olderKeeps(o, 6, 0, 6, false, false, false));
  const blocked = slot.blockedOnHolder(inLine, kept, 0, 0, 64, 10);
  const names = (l) => l.map((t) => t.name);
  const behind = (l) => l.reduce((n, o) => n + o.mem, 0);
  const nestedClaim = slot.cueReserves(inLine, kept, true, false, blocked);
  const noBlocked = slot.cueReserves(inLine, kept, true, false);
  return {
    kept: names(kept), blocked: [...blocked].sort(),
    nestedReserves: names(nestedClaim), nestedAdmitted: slot.memAdmits(0, behind(nestedClaim), 10, 64),
    withoutTheFix: names(noBlocked), withoutTheFixAdmitted: slot.memAdmits(0, behind(noBlocked), 10, 64),
    topLevelReserves: names(slot.cueReserves(inLine, kept, false, false, blocked)),
    // a zero-weight ticket that does not wait on the weighted one (it fits beside it) is kept, and so is a nested ticket of the holder
    unrelatedKept: (() => { const z = { ...Z, mem: 0.5 }; return [...slot.blockedOnHolder([{ ...W, mem: 30 }, z], [z], 0, 0, 64, 10)].sort(); })(),
    siblingKept: (() => { const z = { ...Z, nested: true }; return [...slot.blockedOnHolder([W, z], [z], 0, 0, 64, 10)].sort(); })(),
  };
}

// PRONTO-775: a top-level ticket that waited over CUE_HEAD_WAIT at the head of the cue line is waited for by newer nested claims.
export async function headBarrier() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const now = 10_000_000;
  const top = (queued, o = {}) => ({ name: `${queued}-7-w`, weighted: true, weight: 7, nested: false, mem: 10, cores: 2, ...o });
  const old = top(now - 11 * 60_000), fresh = top(now - 9 * 60_000);
  const head = (line, held = [0, 0]) => slot.agedHead(line, now, 600_000, held[0], held[1], 64, 10);
  return {
    aged: head([old])?.name, fresh: head([fresh])?.name ?? null,
    notAtHead: head([{ ...old, name: `${now - 20 * 60_000}-8`, nested: true }, old])?.name ?? null,
    doesNotFit: head([old], [60, 0])?.name ?? null,
    nestedWaits: slot.nestedBarrier(head([old]), true, 0, false)?.name,
    topLevelNever: slot.nestedBarrier(head([old]), false, 0, false)?.name ?? null,
    // A gate holds 6 of 64 and the head (7) fits beside it: its nested claim waits for the head (it passed it for ever before PRONTO-1861).
    underWeightedHolder: slot.nestedBarrier(head([old]), true, 6, slot.headBlocked(old, 6, 0, 64, false))?.name ?? null,
    unweightedUnderHolder: slot.nestedBarrier(head([top(now - 11 * 60_000, { weighted: false })]), true, 6, false)?.name,
    noHead: slot.nestedBarrier(undefined, true, 0, false) ?? null,
  };
}
// PRONTO-1861: a nested claim passes an aged weighted head only while that head is kept out by what a holder keeps, never when waiting for
// it could end in a deadlock between gates. Budget 64; the head weighs 7, claims 10 GB and 2 cores of a 64 GB, 10 core cue budget.
export async function headBarrierHolders() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const now = 10_000_000;
  const old = { name: `${now - 11 * 60_000}-7-w`, weighted: true, weight: 7, nested: false, mem: 10, cores: 2 };
  const agedAt = (memHeld = 0, coresHeld = 0) => slot.agedHead([old], now, 600_000, memHeld, coresHeld, 64, 10);
  // What a nested claim under a gate of `above` weight does, the pool holding `used` weight, `ahead` weight of tickets before the head
  // on the cores' line, `kept` a release or a short memory.
  const nestedUnder = (above, used, { ahead = 0, kept = false, memHeld = 0, coresHeld = 0 } = {}) => {
    const h = agedAt(memHeld, coresHeld);
    return slot.nestedBarrier(h, true, above, h ? slot.headBlocked(h, used, ahead, 64, kept) : false)?.name ?? null;
  };
  return {
    // One gate (6) holds: the head fits beside it, so the nested claim waits and the head goes next.
    oneGateHeadFits: nestedUnder(6, 6),
    // One gate (60) holds: the head (7) does not fit beside it (67 > 64), so the nested claim passes, as before.
    oneGateHeadBlocked: nestedUnder(60, 60),
    // Two gates (A 30, B 30), the head fits beside A alone (37) and beside B alone, not beside both (67): both nested claims pass, or the
    // gates, the head and the nested claims would wait for each other. Each gate's view is the same.
    twoGatesBothPass: [nestedUnder(30, 60), nestedUnder(30, 60)],
    // The same two gates once A has finished: the head fits (37), so B's nested claim waits for it.
    twoGatesOneLeft: nestedUnder(30, 30),
    // A gate (6) and an unrelated run (58) hold 64: blocked, the nested claim passes though the gate alone would leave room.
    gateAndOtherRun: nestedUnder(6, 64),
    // Tickets ahead of the head on the cores' line reserve the room: 6 held, 55 ahead, the head does not fit.
    ticketsAheadBlock: nestedUnder(6, 6, { ahead: 55 }),
    // A release that holds the machine or a short memory keeps a head out whatever the weight held.
    keptOut: nestedUnder(6, 6, { kept: true }),
    // The machine's memory. 30% free; the cue line's limit (CUE_MIN_FREE_PCT) keeps the head out above it (with the stack's limit, which a
    // light head never meets, read first it was missed). A heavy head behind another heavy holder or tickets is taken as kept: its need is not
    // in its ticket. The head of an empty pool is let through the cue line's check while no cue memory is held.
    memory: {
      cueLimitAbove: slot.headMemoryKept(30, 40, 4, false),
      cueLimitBelow: slot.headMemoryKept(30, 20, 4, false),
      heavyBehind: slot.headMemoryKept(60, 20, 4, true),
      cueHeadOfEmptyPool: slot.headMemoryKept(30, 40, 0, false),
      unreadable: slot.headMemoryKept(null, 40, 4, false),
    },
    // The cue budget: the head must fit it by itself to be aged at all. By memory it does not (60 of 64 GB held, it claims 10): no head, the
    // nested claim passes; by cores it does not (9 of 10 held, it claims 2): the same. It fits, with weight blocking it: passes.
    cueMemoryShort: nestedUnder(6, 6, { memHeld: 60 }),
    cueCoresShort: nestedUnder(6, 6, { coresHeld: 9 }),
    cueFitsWeightBlocks: nestedUnder(60, 60, { memHeld: 50 }),
    cueFitsWeightFits: nestedUnder(6, 6, { memHeld: 50 }),
    // The gate dies while the barrier is up: its weight and its place above the claim go. Blocked while it lived (60 held), the claim then
    // passed; with the gate gone nothing is above the claim and nothing is held, so the claim waits for the head, which fits and goes.
    holderDies: { alive: nestedUnder(60, 60), gone: slot.nestedBarrier(agedAt(), true, 0, slot.headBlocked(old, 0, 0, 64, false))?.name ?? null },
    // The gate dies while the claim waits behind the head (6 held, then 0): still the head's, until the head goes.
    holderDiesWaiting: { alive: nestedUnder(6, 6), gone: slot.nestedBarrier(agedAt(), true, 0, slot.headBlocked(old, 0, 0, 64, false))?.name ?? null },
  };
}
// PRONTO-775: cores learned are the peak of a 10 s moving average, capped at GOMAXPROCS.
export async function coresPeak() {
  const slot = await import("../../harness/files/tests/slot.ts");
  // PRONTO-1861: one sweep gives what the window of each sample, found from the start, gives (20k samples, uneven spacing, bursts).
  const long = Array.from({ length: 20_000 }, (_, i) => ({ t: i * 0.5 + (i % 7) * 0.01, cpu: i * 0.9 + (i % 50 < 10 ? i % 50 * 3 : 0) + Math.floor(i / 1000) * 40 }));
  const naive = (samples, windowS = 10) => {
    let peak = 0;
    for (let i = 0; i < samples.length; i++) {
      let j = 0;
      while (j < i && samples[i].t - samples[j + 1].t >= windowS) j++;
      const span = samples[i].t - samples[j].t;
      if (span >= 5) peak = Math.max(peak, (samples[i].cpu - samples[j].cpu) / span);
    }
    return peak;
  };
  // 20 s: busy at 7 cores for 10 s, then 1 core: the whole-run average is 4, the peak 7
  const series = Array.from({ length: 21 }, (_, t) => ({ t, cpu: t <= 10 ? 7 * t : 70 + (t - 10) }));
  return {
    peak: slot.peakCores(series), average: series.at(-1).cpu / 20,
    longSameAsFromStart: slot.peakCores(long) === naive(long) && naive(long) > 0,
    short: slot.peakCores([{ t: 0, cpu: 0 }, { t: 3, cpu: 9 }]),
    wholeRun: slot.peakCores([{ t: 0, cpu: 0 }, { t: 6, cpu: 12 }]),
    learned: slot.coresLearned(slot.peakCores(series), 4, 0, 7),
    capped: slot.coresLearned(9, 4, 0, 7),
    failedKeepsBefore: slot.coresLearned(2, 2, 5, 7),
    noPeakUsesAverage: slot.coresLearned(0, 3.456, 0, 7),
  };
}

// slot.ts's backfill (PRONTO-1900): whether a claim of `w` is admitted behind `older` tickets with `used` held, `releaseHeld` of it by releases
// (budget 15, head wait 600 s). A ticket is { weight, young } (young: asked 1 s ago, else 700 s ago), a release one { release: true }.
export async function backfill() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const now = 10_000_000, wait = 600_000;
  const tickets = (older) => older.map((o) => ({ weight: o.weight, release: !!o.release, queued: now - (o.young ? 1000 : 700_000) }));
  const ahead = (used, releaseHeld, older) => slot.backfillAhead(tickets(older), used, releaseHeld, 15, now, wait);
  const admitted = (used, releaseHeld, older, w) => slot.admits(used, w, ahead(used, releaseHeld, older), 15);
  const young = (weight) => ({ weight, young: true }), aged = (weight) => ({ weight });
  // The memory veto's head flag as the claim computes it (memHeadOf): no heavy holder and nothing older in the cores' line.
  const vetoed = (coresOlder) => slot.memVetoed(5, 20, null, 0, slot.memHeadOf(false, Array(coresOlder).fill({ release: false }), []));
  // A release claim's head flag as the claim computes it: only older release tickets are ahead of it.
  const releaseVetoed = (older) => slot.memVetoed(5, 20, null, 0, slot.memHeadOf(true, older, []));
  const sh = async (script) => new TextDecoder().decode((await new Deno.Command("sh", { args: ["-c", script], stdout: "piped" }).output()).stdout).trim();
  return {
    incident: admitted(10, 10, [young(10)], 1),
    fillsRoomOnly: admitted(10, 10, [young(10), young(2), young(2)], 2),
    fillsRoomFirst: admitted(10, 10, [young(10), young(2)], 2),
    shadowAdmits: admitted(11, 8, [aged(6)], 4),
    shadowRefuses: admitted(13, 4, [aged(6)], 1),
    youngNoRelease: admitted(12, 0, [young(6)], 1),
    agedNoRelease: admitted(12, 0, [aged(6)], 1),
    fitsBeforeHeadYoung: admitted(5, 0, [young(3), young(10), young(2)], 3),
    fitsBeforeHeadAged: admitted(5, 0, [young(3), aged(10), young(2)], 3),
    headAheadYoung: ahead(5, 0, [young(3), young(10), young(2)]),
    headAheadAged: ahead(5, 0, [young(3), aged(10), young(2)]),
    overBudgetHead: admitted(0, 0, [], 20),
    overBudgetHeadAged: admitted(0, 0, [aged(20)], 1),
    emptyLine: ahead(7, 0, []),
    releaseHeadAged: admitted(10, 10, [{ weight: 10, release: true, young: true }], 6),
    releaseClaimUnchanged: slot.aheadOf([{ weight: 3, release: false }, { weight: 4, release: true }], true, false),
    heldUnchanged: slot.admitsCores(false, 10, 1, slot.aheadOf([{ weight: 3, release: false }], false, true), 15, false, false, true, false),
    vetoNotHead: vetoed(1),
    vetoHead: vetoed(0),
    releaseBehindOrdinaryVetoed: releaseVetoed([{ release: false }, { release: false }]),
    releaseBehindReleaseVetoed: releaseVetoed([{ release: true }]),
    releaseTicketAhead: ahead(5, 0, [{ weight: 3, release: true, young: true }, young(10), young(1)]),
    shadowCountsReserve: ahead(4, 0, [young(3), aged(10), young(1)]),
    releaseAheadAgedHead: ((r) => r.aged && r.head.weight === 6 && !r.head.release)(slot.backfillOf(tickets([aged(6), { weight: 10, release: true, young: true }]), 10, 10, 15, now, wait)),
    memHeadHeavyHolder: slot.memHeadOf(false, [], [{ weight: 10 }]),
    releaseHeadYoungNotAged: slot.backfillOf(tickets([{ weight: 10, release: true, young: true }]), 10, 10, 15, now, wait).aged,
    // The claim end to end (slot.ts as the gate runs it): a pool where a live release holds 10 of 15 and a weight-10 ticket waits,
    // then the same with no release, the head aged (STACK_HEAD_WAIT=1).
    ...await (async () => {
      const tmp = await sh("mktemp -d");
      const procs = [];
      try {
        const sleeper = () => { const p = new Deno.Command("sleep", { args: ["120"] }).spawn(); procs.push(p); return p.pid; };
        const run = async (env, ms) => {
          const c = new Deno.Command(Deno.execPath(), { args: ["run", "-A", slotUrl, "--weight", "1", "--what", "backfill probe", "--", "true"],
            clearEnv: true, env: { PATH: Deno.env.get("PATH") ?? "", HOME: tmp, STACK_POOL: `${tmp}/pool`, STACK_BUDGET: "15", STACK_HOLD_LOAD: "100000", STACK_RESERVE: "0", ...env }, stdout: "null", stderr: "null" }).spawn();
          const t = setTimeout(() => { try { c.kill("SIGTERM"); } catch { /* done */ } }, ms);
          const code = (await c.status).code; clearTimeout(t);
          return code;
        };
        const setup = async (release) => {
          await sh(`rm -rf '${tmp}/pool' && mkdir -p '${tmp}/pool/queue' && chmod 755 '${tmp}/pool' '${tmp}/pool/queue'`);
          const holder = sleeper(), headPid = sleeper();
          await new Promise((r) => setTimeout(r, 1500));
          await sh(`mkdir -p '${tmp}/pool/slot-1' && echo ${holder} > '${tmp}/pool/slot-1/pid' && echo 'x 2026 release holder' > '${tmp}/pool/slot-1/owner'
echo '${holder} 10${release ? " prio=release" : ""}' > '${tmp}/pool/slot-1/weight' && chmod 755 '${tmp}/pool/slot-1' && chmod 644 '${tmp}/pool/slot-1/'*
echo '10 prio=normal head gate' > '${tmp}/pool/queue/'$(printf '%015d' $(( $(date +%s) * 1000 - ${release ? 1000 : 5000} )))-${headPid} && chmod 644 '${tmp}/pool/queue/'*`);
        };
        await setup(true);
        const beside = await run({}, 20_000);
        await setup(false);
        const drains = await run({ STACK_HEAD_WAIT: "1" }, 6_000);
        return { e2eBeside: beside, e2eDrains: drains !== 0 };
      } finally { for (const p of procs) { try { p.kill("SIGKILL"); } catch { /* gone */ } } await sh(`rm -rf '${tmp}'`); }
    })(),
  };
}

// slot.ts's release hold (PRONTO-974, an external review round): the four things the hold read wrongly, each on real folders.
// A pool of another account (as readForeign reads it, self -1): a release record of this process and a ticket of it, in a temp folder.
async function foreignPool(sh, tmp, { holder = true, ticket = false, owner = "x DATE release private-label-1" } = {}) {
  const pool = `${tmp}/pool`;
  await sh(`mkdir -p '${pool}/queue' && chmod 755 '${pool}' '${pool}/queue'`);
  if (holder) {
    await sh(`mkdir -p '${pool}/job-${Deno.pid}' && cd '${pool}/job-${Deno.pid}' && echo ${Deno.pid} > pid && echo '${owner}' > owner && echo "${Deno.pid} 3 prio=release" > weight && chmod 755 . && chmod 644 pid owner weight`);
  }
  if (ticket) await sh(`echo "3 prio=release private-label-2" > '${pool}/queue/${Date.now()}-${Deno.pid}' && chmod 644 '${pool}/queue/'*`);
  return pool;
}
export async function holdRead() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const own = Number(await sh("id -u"));
  const tmp = await sh("mktemp -d");
  try {
    // The age of a holding release is its pid file's, written once at admission, never its weight file's: a release's sampler rewrites
    // that as its memory changes. The reader is called 3 h on, with a 1 h cap, the weight rewritten 10 minutes before that.
    const pool = await foreignPool(sh, tmp);
    const later = Date.now() + 3 * 3600_000;
    const rewritten = (later - 600_000) / 1000;
    await Deno.utime(`${pool}/job-${Deno.pid}/weight`, rewritten, rewritten);
    const rewrittenWeightHolds = (await slot.readForeign(pool, own, -1, later, 1)) !== undefined;
    const withinCapHolds = (await slot.readForeign(pool, own, -1, later, 12)) !== undefined;
    // What a wait names of a release of another account: its pid and a fixed label, never the label its owner gave it.
    const holder = await slot.readForeign(pool, own, -1, Date.now(), 12);
    await sh(`rm -rf '${pool}/job-${Deno.pid}'`);
    await foreignPool(sh, tmp, { holder: false, ticket: true });
    const waiting = await slot.readForeign(pool, own, -1, Date.now(), 12);
    // Its tickets are read before its holders, in every read: a release that moves from one to the other is seen as at least one.
    await sh(`rm -f '${pool}/queue/'*`);
    await foreignPool(sh, tmp, { ticket: true });
    const records = await slot.readForeignRecords(pool, own, -1, false, false);
    return {
      rewrittenWeightHolds, withinCapHolds,
      holderWhat: holder?.what, waitingWhat: waiting?.what, pidsSaid: holder?.pid === Deno.pid && waiting?.pid === Deno.pid,
      order: records?.map((r) => r.ticket ? "ticket" : "holder"),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// Whether a release is real is read again at each ask (releaseReal): a process that is gone between two polls is no release at the second,
// whatever the first said.
export async function releaseAsked() {
  const slot = await import("../../harness/files/tests/slot.ts");
  const p = new Deno.Command("sleep", { args: ["120"] }).spawn();
  try {
    await new Promise((r) => setTimeout(r, 1200));
    const written = Date.now();
    const first = await slot.releaseReal(p.pid, written);
    p.kill("SIGKILL"); await p.status;
    const second = await slot.releaseReal(p.pid, written);
    return { first, second };
  } finally { try { p.kill("SIGKILL"); } catch { /* gone */ } }
}
// The claim end to end, in a pool where a live release holds 10 of 15 (a sleeper, its record written once) and nothing but the hold could keep a
// weight-1 claim waiting (STACK_HOLD_LOAD tiny, so the room beside a release is never offered): it waits while the release is within its hours cap
// (killed after 5 s: not 0), and runs (0) once the pid file is older than the cap although the record's weight was rewritten just now, as a sampler does.
export async function holdAge() {
  const tmp = await sh("mktemp -d");
  const procs = [];
  try {
    const holder = new Deno.Command("sleep", { args: ["120"] }).spawn(); procs.push(holder);
    await sh(`mkdir -p '${tmp}/pool/queue' && chmod 755 '${tmp}/pool' '${tmp}/pool/queue'`);
    await new Promise((r) => setTimeout(r, 1500));
    await sh(`mkdir -p '${tmp}/pool/slot-1' && cd '${tmp}/pool/slot-1' && echo ${holder.pid} > pid && echo 'x DATE release holder' > owner && echo '${holder.pid} 10 prio=release' > weight && chmod 755 . && chmod 644 pid owner weight`);
    const run = async (env) => {
      const c = new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", "hold probe", "--", "true"],
        clearEnv: true, env: { PATH: Deno.env.get("PATH") ?? "", HOME: tmp, STACK_POOL: `${tmp}/pool`, STACK_BUDGET: "15", STACK_HOLD_LOAD: "0.001", STACK_RESERVE: "0", ...env }, stdout: "null", stderr: "null" }).spawn();
      const t = setTimeout(() => { try { c.kill("SIGTERM"); } catch { /* done */ } }, 5000);
      const code = (await c.status).code; clearTimeout(t);
      return code;
    };
    const within = await run({});
    // Past the cap (0.0028 h, 10 s) since the pid file was written, the weight rewritten now.
    await new Promise((r) => setTimeout(r, 6000));
    await sh(`echo '${holder.pid} 10 prio=release' > '${tmp}/pool/slot-1/weight'`);
    const past = await run({ STACK_RELEASE_HOLD_MAX: "0.0028" });
    return { withinHolds: within !== 0, pastRuns: past === 0 };
  } finally { for (const p of procs) { try { p.kill("SIGKILL"); } catch { /* gone */ } } await sh(`rm -rf '${tmp}'`); }
}

// PRONTO-3175: the command a job launches is given the tracked mise config files of its own git worktree in MISE_TRUSTED_CONFIG_PATHS, and
// only when the slot.ts that runs is itself inside that worktree: never a folder, a link, an ignored file, a foreign repository, a nested
// worktree, or a top that git settings moved. Each probe runs slot.ts's --weight job as a process, its command printing what it was given.
export async function miseTrust() {
  const tmp = await sh("mktemp -d");
  const rp = (p) => Deno.realPathSync(p);
  const git = (dir, ...a) => sh(`git -C '${dir}' -c user.email=t@example.invalid -c user.name=t ${a.join(" ")}`);
  const probe = async (slot, cwd, { trusted, home = `${tmp}/home`, more = {} } = {}) => {
    const base = Deno.env.toObject();
    delete base.MISE_TRUSTED_CONFIG_PATHS;
    const o = await new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", slot, "--weight", "1", "--what", "mise trust probe", "--", "sh", "-c", 'printf "%s" "$MISE_TRUSTED_CONFIG_PATHS"'],
      cwd, clearEnv: true, env: { ...base, STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs`, HOME: home, ...(trusted === undefined ? {} : { MISE_TRUSTED_CONFIG_PATHS: trusted }), ...more },
      stdout: "piped", stderr: "null", signal: AbortSignal.timeout(120_000),
    }).output();
    return decode(o.stdout);
  };
  const list = (v) => (v === "" ? [] : v.split(":"));
  try {
    await sh(`mkdir -p '${tmp}/home' '${tmp}/plain' '${tmp}/main' && git -C '${tmp}/main' init -q && : > '${tmp}/main/f'`);
    await git(`${tmp}/main`, "add", "f");
    await git(`${tmp}/main`, "commit", "-q", "-m", "x");
    const wt = `${tmp}/a worktree`, colon = `${tmp}/a:colon`, foreign = `${tmp}/foreign`;
    await git(`${tmp}/main`, "worktree", "add", "-q", `'${wt}'`, "-b", "w");
    await git(`${tmp}/main`, "worktree", "add", "-q", `'${colon}'`, "-b", "c");
    // The slot.ts of each worktree is a copy of this one, as the apps carry theirs.
    const copy = async (dir) => { await sh(`mkdir -p '${dir}/tests' && cp '${slotUrl}' '${dir}/tests/slot.ts'`); return `${dir}/tests/slot.ts`; };
    const mine = await copy(wt), shared = slotUrl;
    // Tracked: two configs, one of them in a folder, one linked to a file outside. Not tracked: an ignored folder's config and a new one.
    await sh(`cd '${wt}' && mkdir -p sub/dir ignored && printf '[tools]\n' > .mise.toml && printf '[tools]\n' > sub/mise.toml && printf '[tools]\n' > sub/notes.toml && printf '[env]\n' > '${tmp}/outside.toml' && ln -s '${tmp}/outside.toml' sub/dir/.mise.toml && printf 'ignored/\n' > .gitignore && printf '[tools]\n' > ignored/.mise.toml && printf '[tools]\n' > new.mise.toml.untracked && printf '[tools]\n' > mise.new.toml`);
    await git(wt, "add", ".gitignore", ".mise.toml", "sub/mise.toml", "sub/notes.toml", "sub/dir/.mise.toml", "-f");
    const top = rp(wt);
    const files = [`${top}/.mise.toml`, `${top}/sub/mise.toml`];
    // A foreign repository: someone else's clone with a config that must not run, run under the shared slot.ts, and under this worktree's own.
    await sh(`mkdir -p '${foreign}' && git -C '${foreign}' init -q && printf '[tools]\\n' > '${foreign}/.mise.toml'`);
    await git(foreign, "add", ".mise.toml");
    // A foreign repository that holds a checkout of ours, run from its folder: inside its top, but not its worktree's own slot.ts.
    const holder = `${tmp}/holder`;
    await sh(`mkdir -p '${holder}' && git -C '${holder}' init -q && printf '[tools]\\n' > '${holder}/.mise.toml'`);
    await git(holder, "add", ".mise.toml");
    await sh(`mkdir -p '${holder}/vendor/ours' && git -C '${holder}/vendor/ours' init -q`);
    const inHolder = await copy(`${holder}/vendor/ours`);
    // A nested repository's own slot.ts, run from the outer worktree's top: inside that top, but not its worktree's own slot.ts.
    await sh(`mkdir -p '${wt}/inner' && git -C '${wt}/inner' init -q && printf '[tools]\\n' > '${wt}/inner/.mise.toml'`);
    await git(`${wt}/inner`, "add", ".mise.toml");
    const innerSlot = await copy(`${wt}/inner`);
    // A tracked config path replaced by a folder: the untracked config below it is not trusted.
    await sh(`cd '${wt}' && mkdir -p asdir && printf '[tools]\\n' > asdir/.mise.toml`);
    await git(wt, "add", "asdir/.mise.toml");
    await sh(`cd '${wt}/asdir' && rm .mise.toml && mkdir -p .mise.toml/evil && printf '[tools]\\n' > .mise.toml/evil/.mise.toml`);
    // A worktree nested in this one, with a config of its own.
    await git(wt, "worktree", "add", "-q", `'${wt}/nested'`, "-b", "n");
    await sh(`printf '[tools]\n' > '${wt}/nested/mise.nested.toml'`);
    await git(`${wt}/nested`, "add", "mise.nested.toml");
    const got = {
      own: await probe(mine, wt),
      ownSub: await probe(mine, `${wt}/sub/dir`),
      shared: await probe(shared, wt),
      foreign: await probe(shared, foreign),
      foreignUnderMine: await probe(mine, foreign),
      nested: await probe(mine, `${wt}/nested`),
      outer: await probe(inHolder, holder),
      inner: await probe(innerSlot, wt),
      kept: await probe(mine, wt, { trusted: "/keep/one:/keep/two" }),
      twice: await probe(mine, wt, { trusted: files.join(":") }),
      outside: await probe(shared, `${tmp}/plain`),
      outsideKept: await probe(shared, `${tmp}/plain`, { trusted: "/keep/one" }),
      gitVars: await probe(mine, wt, { more: { GIT_DIR: `${tmp}/main/.git`, GIT_WORK_TREE: tmp } }),
      home: await probe(mine, wt, { home: top }),
    };
    const colonCopy = await copy(colon);
    await sh(`printf '[tools]\n' > '${colon}/.mise.toml'`);
    await git(colon, "add", ".mise.toml");
    got.colon = await probe(colonCopy, colon, { trusted: "/keep/one" });
    return {
      ownIsTheTrackedFiles: list(got.own).sort().join(":") === [...files].sort().join(":"),
      ownSubSame: got.ownSub === got.own,
      sharedNothing: got.shared,
      foreignNothing: got.foreign,
      foreignUnderMineNothing: got.foreignUnderMine,
      nestedNothing: got.nested,
      outerNothing: got.outer,
      innerNothing: got.inner,
      kept: got.kept.startsWith("/keep/one:/keep/two:") && list(got.kept).slice(2).sort().join(":") === files.join(":"),
      twiceNotAgain: got.twice === files.join(":"),
      outside: got.outside, outsideKept: got.outsideKept,
      gitVarsSame: got.gitVars === got.own,
      homeNothing: got.home,
      colon: got.colon,
    };
  } finally { await sh(`git -C '${tmp}/main' worktree prune; rm -rf '${tmp}'`); }
}

// PRONTO-3245: a --weight job refuses a stack verb (integrate, launch) of saytw started with no slot: exit 2, before the claim, the
// command never run. A nested claim (STACK_SLOT set), verify@local and `saytw test` run.
export async function stackVerbJob() {
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir -p '${tmp}/bin' && printf '#!/bin/sh\\necho ran\\n' > '${tmp}/bin/saytw' && chmod +x '${tmp}/bin/saytw'`);
    const base = Deno.env.toObject();
    delete base.STACK_SLOT;
    const run = async (verb, more = {}, before = []) => {
      const o = await new Deno.Command(Deno.execPath(), {
        args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", "stack verb probe", "--", ...before, `${tmp}/bin/saytw`, verb],
        clearEnv: true, env: { ...base, STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs`, ...more }, stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(120_000),
      }).output();
      return { code: o.code, ran: decode(o.stdout).includes("ran"), err: decode(o.stderr) };
    };
    const [integrate, launch, verify, test, nested] = [await run("integrate@local"), await run("launch@local"), await run("verify@local"), await run("test"), await run("integrate@local", { STACK_SLOT: "3" })];
    const [bare, hostHost, timed, envd, envSlot] = [await run("integrate"), await run("launch@host"), await run("integrate@local", {}, ["timeout", "60"]), await run("launch@local", {}, ["env", "-i", "A=b"]), await run("integrate@local", {}, ["env", "STACK_SLOT=3"])];
    // The other hosts start no stack on the checkout's ports: they run under --weight.
    const others = {};
    for (const [v, k] of [["integrate@android", "android"], ["launch@android", "launchAndroid"], ["launch@ios", "ios"], ["launch@journeys", "journeys"], ["integrate@gcp", "gcp"], ["integrate@gcp-eu", "gcpEu"]]) { const r = await run(v); others[k] = r.code === 0 && r.ran; }
    return {
      integrateCode: integrate.code, integrateRan: integrate.ran, integrateSaid: /no stack slot/.test(integrate.err) && /tests\/slot\.ts .*saytw integrate@local/.test(integrate.err),
      launchCode: launch.code, bareCode: bare.code, hostHostCode: hostHost.code, ...others,
      verifyCode: verify.code, verifyRan: verify.ran, testCode: test.code, testRan: test.ran,
      nestedNotRefused: !/no stack slot/.test(nested.err),
      timedCode: timed.code, envCode: envd.code, envSlotNotRefused: !/no stack slot/.test(envSlot.err),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// PRONTO-1076: a claim whose STACK_CANCEL_FILE exists gives up, exit 75 and a message naming the file: a queued one (budget 1, held by a job of its own) once the file exists and not before, one with room free
// before its first try, and not with the variable unset (an existing file changes nothing); a command a claim admitted is never given the variable. The children are not CI jobs (GITHUB_ACTIONS empty: a job
// there is admitted at once), their output goes nowhere (nothing reads it), and the holder is waited for in the pool.
export async function queuedGivesUp() {
  const tmp = await sh("mktemp -d");
  const pool = `${tmp}/pool`;
  const nap = (ms) => new Promise((r) => setTimeout(r, ms));
  const run = (what, more, cancel, budget = "1", quiet = false) => new Deno.Command(Deno.execPath(), {
    args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--weight", "1", "--what", what, "--", ...more],
    env: { STACK_POOL: pool, STACK_BUDGET: budget, GITHUB_ACTIONS: "", ...(cancel ? { STACK_CANCEL_FILE: cancel } : {}) }, stdout: quiet ? "null" : "piped", stderr: quiet ? "null" : "piped",
  }).spawn();
  const kids = [];
  const text = (o) => ({ code: o.code, out: decode(o.stdout), err: decode(o.stderr) });
  try {
    // The holder's output goes nowhere (a pipe cancelled but still open would end it on its next write, and the claim behind it would be admitted).
    const holder = run("holder", ["sleep", "40"], "", "1", true); kids.push(holder);
    for (let i = 0; i < 300 && !await Deno.stat(`${pool}/job-${holder.pid}`).then(() => true, () => false); i++) await nap(100);
    const queued = run("queued", ["echo", "ran"], `${tmp}/cancel`); kids.push(queued);
    let ended = false; const done = queued.output().then((o) => { ended = true; return o; });
    await nap(5000);
    // Still waiting, and what it waits behind is alive.
    const waitingBefore = !ended && await sh(`kill -0 ${holder.pid} 2>/dev/null && echo y`) === "y";
    await Deno.writeTextFile(`${tmp}/cancel`, "");
    const o = text(await done);
    // Unset: the same queued claim keeps waiting although a file of that name exists.
    const plain = run("plain", ["echo", "ran"], ""); kids.push(plain);
    let plainEnded = false; plain.output().then(() => { plainEnded = true; });
    await nap(5000);
    const unsetWaits = !plainEnded;
    try { plain.kill("SIGKILL"); } catch { /* gone */ }
    try { holder.kill("SIGKILL"); } catch { /* gone */ }
    await holder.status.catch(() => {});
    // Room free (the holder is gone, the budget 3): the cancelled claim is not granted, whatever the room.
    const roomy = text(await run("roomy", ["echo", "ran"], `${tmp}/cancel`, "3").output());
    // The admitted command is not given the variable, whatever file it names.
    const kept = text(await run("kept", ["sh", "-c", 'echo "cancel=${STACK_CANCEL_FILE-unset}"'], `${tmp}/never`, "3").output());
    return {
      waitingBefore, code: o.code, ran: o.out.includes("ran"), says: /gave up waiting for a slot: .*cancel \(STACK_CANCEL_FILE\) exists/.test(o.err), unsetWaits,
      roomCode: roomy.code, roomRan: roomy.out.includes("ran"), roomSays: /gave up before its first try: .*cancel \(STACK_CANCEL_FILE\) exists/.test(roomy.err), keptCode: kept.code, keptSays: kept.out.trim(),
    };
  } finally {
    for (const k of kids) { try { k.kill("SIGKILL"); } catch { /* gone */ } }
    await sh(`rm -rf '${tmp}'`);
  }
}
// The slot granted to a claim that was cancelled meanwhile is given back, and the claim gives up; with no cancel the slot is kept.
export async function grantedThenCancelled() {
  const slot = await import("../../harness/files/tests/slot.ts");
  let released = 0;
  const granted = { n: 1, release: () => { released++; } };
  let said = "";
  try { slot.keptUnlessCancelled(granted, "gave up the slot it was granted: /x exists"); } catch (e) { said = e instanceof slot.ClaimCancelled ? e.message : `other: ${e}`; }
  const afterCancel = released;
  const kept = slot.keptUnlessCancelled(granted, "") === granted;
  return { said, afterCancel, kept, releasedInAll: released };
}
// PRONTO-1076: a command run as a plain child (every claim on Linux, a nested one on macOS) is given exactly the environment it is passed: a STACK_CANCEL_FILE the process itself holds does not reach it.
export async function plainKeepsNoCancel() {
  const code = `import { runPlain } from "${slotUrl}"; Deno.env.set("STACK_CANCEL_FILE", "/held"); await runPlain(["sh", "-c", 'echo "cancel=\${STACK_CANCEL_FILE-unset} keep=\${KEEP-unset}"'], {}, { PATH: Deno.env.get("PATH") ?? "", KEEP: "yes" });`;
  const o = await new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", "--no-lock", code], stdout: "piped", stderr: "piped" }).output();
  return { code: o.code, said: decode(o.stdout).trim() };
}
// PRONTO-1092: what becomes of a passing local gate's tree (slot.ts gateStamp, the one function the stamp line asks): [stamp, said].
export async function stampChoice(env, before = "k1", after = "k1") {
  const slot = await import("../../harness/files/tests/slot.ts");
  const c = slot.gateStamp(env, before, after);
  return { stamp: c.stamp, said: c.say.split(/, so|: /)[0] };
}
// PRONTO-1092: the release's local pre-gate runs the gate's own command (gcp/engine/release.nu) with INTEGRATE_LOCAL_DRIVERS=all and never the caller's SLOW:
// that line run against a ./saytw that says what it saw, with SLOW=0 exported.
export async function releaseGateEnv() {
  const src = await Deno.readTextFile(new URL("../../gcp/engine/release.nu", import.meta.url));
  const m = src.match(/\^sh -c '(\( cd "\$1" && [^']*integrate@local \); echo "@@gate-exit \$\?")'/);
  if (!m) return { found: false };
  const dir = await Deno.makeTempDir();
  try {
    await Deno.writeTextFile(`${dir}/saytw`, '#!/bin/sh\necho "slow=${SLOW-unset} all=${SCENARIOS_ALL-unset} only=${ONLY-unset} absent=${ONLY_ABSENT-unset} queue=${SCENARIOS_QUEUE-unset} tester=${FLAGS_TESTER-unset} drivers=$INTEGRATE_LOCAL_DRIVERS"\n');
    await Deno.chmod(`${dir}/saytw`, 0o755);
    const o = await new Deno.Command("sh", { args: ["-c", m[1], "sh", dir], env: { SLOW: "1", SCENARIOS_ALL: "1", ONLY: "x", ONLY_ABSENT: "pass", SCENARIOS_QUEUE: "/q", FLAGS_TESTER: "t", PATH: Deno.env.get("PATH") }, clearEnv: true, stdout: "piped" }).output();
    return { found: true, said: new TextDecoder().decode(o.stdout).trim().split("\n") };
  } finally { await Deno.remove(dir, { recursive: true }); }
}

// The scenario runner's flake filer runs devflow/board.ts at the commit harness/files/tests/scenarios/schema.cue pins
// (`flakes.file`). That commit's devflow/schema.cue must be main's: a repository's devflow.cue newer than the pinned
// schema fails the filing, so a flake fails the whole run (the `released` field, PRONTO-740). Compared with origin/main's,
// not this tree's, so a pull request that changes the schema is green and the pin moves after it merges. What the checkout
// lacks is fetched into a temporary repository of its own, removed after: a depth-limited fetch in the checkout would make
// the whole clone, and every worktree sharing it, shallow.
export function flakeBoardPin() {
  const cwd = new URL("../../", import.meta.url).pathname;
  const text = Deno.readTextFileSync(new URL("../../harness/files/tests/scenarios/schema.cue", import.meta.url));
  const shas = [...text.matchAll(/pronto-plugins\/([0-9a-f]{40})\/devflow\/board\.ts/g)].map((m) => m[1]);
  // An inherited GIT_DIR (a git hook sets one) overrides the directory a command runs in.
  const env = Object.fromEntries(Object.entries(Deno.env.toObject()).filter(([k]) => !["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_OBJECT_DIRECTORY"].includes(k)));
  const gitIn = (dir, ...args) => {
    const o = new Deno.Command("git", { args, cwd: dir, env, clearEnv: true, stdout: "piped", stderr: "piped" }).outputSync();
    return o.success ? new TextDecoder().decode(o.stdout).trim() : `error: ${new TextDecoder().decode(o.stderr).trim()}`;
  };
  const tmp = Deno.makeTempDirSync();
  try {
    gitIn(tmp, "init", "-q");
    const url = gitIn(cwd, "remote", "get-url", "origin");
    if (url.startsWith("error")) throw new Error(`flakeBoardPin: no origin address to fetch from (${url})`);
    gitIn(tmp, "fetch", "-q", "--no-tags", "--depth=1", url, "main");
    const main = gitIn(tmp, "rev-parse", "FETCH_HEAD:devflow/schema.cue");
    const blob = (sha) => {
      const b = gitIn(cwd, "rev-parse", `${sha}:devflow/schema.cue`);
      if (!b.startsWith("error")) return b;
      gitIn(tmp, "fetch", "-q", "--no-tags", "--depth=1", url, sha);
      return gitIn(tmp, "rev-parse", `${sha}:devflow/schema.cue`);
    };
    return { pins: shas.length, current: shas.map((s) => !main.startsWith("error") && blob(s) === main) };
  } finally { Deno.removeSync(tmp, { recursive: true }); }
}
// PRONTO-5174: flakeBoardPin, as a copy of this file inside a worktree of a full throwaway clone (the code finds its checkout
// by its own location), whose throwaway origin has moved on from the pinned commit the clone lacks. The clone and its
// worktree stay complete: not shallow, with the history they had.
export async function flakeBoardPinKeepsClone() {
  const tmp = await sh("mktemp -d");
  const shg = (script) => sh(`unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY; ${script}`);
  try {
    const git = (dir, ...a) => shg(`git -C '${dir}' -c user.email=t@example.invalid -c user.name=t -c commit.gpgsign=false ${a.join(" ")}`);
    const origin = `${tmp}/origin`, clone = `${tmp}/clone`, wt = `${tmp}/wt`;
    await shg(`mkdir -p '${origin}/devflow' && git -C '${origin}' init -q -b main && git -C '${origin}' config uploadpack.allowAnySHA1InWant true`);
    await Deno.writeTextFile(`${origin}/devflow/schema.cue`, "schema: 1\n");
    await git(origin, "add", "-A"); await git(origin, "commit", "-q", "-m", "one");
    await shg(`git clone -q 'file://${origin}' '${clone}'`);
    await Deno.writeTextFile(`${origin}/note`, "x\n");
    await git(origin, "add", "-A"); await git(origin, "commit", "-q", "-m", "pinned");
    const pinned = await shg(`git -C '${origin}' rev-parse HEAD`);
    await Deno.writeTextFile(`${origin}/note`, "y\n");
    await git(origin, "commit", "-qam", "two");
    await git(clone, "worktree", "add", "-q", `'${wt}'`, "-b", "w");
    await sh(`mkdir -p '${wt}/harness/files/tests/scenarios'`);
    await Deno.writeTextFile(`${wt}/harness/files/tests/scenarios/schema.cue`, `https://x/pronto-plugins/${pinned}/devflow/board.ts\n`);
    const before = await shg(`git -C '${clone}' rev-list --count --all`);
    await sh(`mkdir -p '${wt}/tests/unit'`);
    await Deno.copyFile(new URL(import.meta.url), `${wt}/tests/unit/machine.js`);
    const r = (await import(`${wt}/tests/unit/machine.js`)).flakeBoardPin();
    return {
      current: r.current,
      cloneShallow: await shg(`git -C '${clone}' rev-parse --is-shallow-repository`),
      worktreeShallow: await shg(`git -C '${wt}' rev-parse --is-shallow-repository`),
      history: (await shg(`git -C '${clone}' rev-list --count --all`)) === before,
      pinnedFetchedIntoClone: (await shg(`git -C '${clone}' cat-file -t ${pinned} 2>&1 || true`)).startsWith("commit"),
    };
  } finally { await shg(`git -C '${tmp}/clone' worktree prune 2>/dev/null; rm -rf '${tmp}'`); }
}
// The script integrate@local runs on a slot, read from a generated .bayt/Taskfile.integrate.yaml (slot.ts `integrating`):
// its lines, or the refusal's message.
export async function integratingOf({ taskfile }) {
  const slot = await import("../../harness/files/tests/slot.ts");
  try { return { script: slot.integrating(taskfile) }; } catch (e) { return { error: e.message }; }
}
// PRONTO-4360: a decimal-comma locale (pt_BR). slot.ts's job form (--mem, --cores-claim, --weight) reads a number a
// wrapper's awk wrote as "20,0"; a value that is no number at all still ends in the usage (exit 2). Each run claims 1 GB
// from a pool of its own.
export async function slotJobComma() {
  const tmp = await sh("mktemp -d");
  try {
    const run = async (...args) => {
      const o = await new Deno.Command(Deno.execPath(), {
        args: ["run", "-A", "--no-config", "--no-lock", slotUrl, ...args, "--what", "comma probe", "--", "echo", "ran"],
        clearEnv: true, env: { PATH: Deno.env.get("PATH") ?? "", HOME: tmp, STACK_POOL: `${tmp}/pool`, STACK_RUNS: `${tmp}/runs`, CUE_MEM_GB: "8" }, stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(120_000),
      }).output();
      return { code: o.code, ran: decode(o.stdout).includes("ran") };
    };
    return {
      point: await run("--mem", "1.5", "--cores-claim", "1.5"),
      comma: await run("--mem", "1,5", "--cores-claim", "1,5"),
      weightComma: await run("--weight", "0,5"),
      claimComma: await run("--mem-claim", "1,5"),
      garbage: await run("--mem", "1,5,5"),
      two: await run("--mem", "x,y"),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// The wrapper (../../machine/cue) under LANG=pt_BR.UTF-8 with LC_NUMERIC set and LC_ALL unset, as a Mac in Brazil runs it,
// its real cue a stand-in and slot.ts a stand-in that records the claim it was given and "learns" a peak of 8.40 GB and
// 1.50 cores, as the real one writes them. The claims it was given are read as the first run (nothing learned: CUE_UNKNOWN_GB,
// 2) and the second (8.40 GB a quarter more, 1.50 cores) make them; a claim with a comma, which slot.ts refused, would show.
// The stand-in cue sees the caller's locale, not the awk's.
export async function wrapperLocale() {
  const tmp = await sh("mktemp -d");
  const budget = new URL("../../machine/", import.meta.url).pathname;
  try {
    await sh(`mkdir '${tmp}/w' '${tmp}/home' && cp -L '${budget}cue' '${budget}vetted.ts' '${tmp}/w/'
printf '#!/bin/sh\necho "ran lc=$LC_ALL:$LC_NUMERIC"\n' > '${tmp}/real-cue' && chmod +x '${tmp}/real-cue'
printf 'package a\nx: 1\n' > '${tmp}/a.cue'`);
    await Deno.writeTextFile(`${tmp}/w/slot.ts`, `const a = Deno.args, i = a.indexOf("--"), at = (n) => a[a.indexOf(n) + 1];
Deno.writeTextFileSync(Deno.env.get("FAKE_CLAIMS"), a.slice(0, i).join(" ") + "\\n", { append: true });
Deno.writeTextFileSync(at("--mem-learn"), "8.40 cue export a.cue\\n");
Deno.writeTextFileSync(at("--cores-learn"), "1.50\\n");
const o = new Deno.Command(a[i + 1], { args: a.slice(i + 2), stdout: "piped" }).outputSync();
await Deno.stdout.write(o.stdout);
Deno.exit(o.code);
`);
    const deno = Deno.execPath().replace(/\/[^/]*$/, "");
    const env = { PATH: `${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: `${tmp}/home`, TMPDIR: tmp, LANG: "pt_BR.UTF-8", LC_NUMERIC: "pt_BR.UTF-8", CUE_BUDGET_REAL: `${tmp}/real-cue`, STACK_BUDGET: "8", CUE_UNKNOWN_GB: "2", CUE_EXPORTED: "off", FAKE_CLAIMS: `${tmp}/claims` };
    const run = async (more = {}) => {
      const o = await new Deno.Command(`${tmp}/w/cue`, { args: ["export", "a.cue"], cwd: tmp, env: { ...env, ...more }, clearEnv: true, stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(120_000) }).output();
      return { code: o.code, out: decode(o.stdout).trim() };
    };
    const first = await run(), second = await run();
    // The unclaimed path (CUE_UNKNOWN_GB=0) measures by time, which prints "0,30 real" under pt_BR: what it learned has points.
    const direct = await run({ CUE_UNKNOWN_GB: "0", HOME: `${tmp}/home2` });
    return {
      first, second, direct,
      claims: (await sh(`cat '${tmp}/claims'`)).split("\n").map((l) => /--mem (\S+) --cores-claim (\S+)/.exec(l)?.slice(1).join(" ")),
      commaFiles: await sh(`grep -rl ',' '${tmp}/home2/.cache/pronto/cue-mem' 2>/dev/null | wc -l | tr -d ' '`),
      secs: await sh(`cat '${tmp}'/home2/.cache/pronto/cue-mem/*.secs 2>/dev/null`),
    };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// PRONTO-1743: a process the stack needs that ends fails the gate's run. `needed` and `neededExit` are pure (slot.ts), read here
// from a compose text and a suite's process-compose log as the host integrate writes them.
export async function neededProcesses({ compose }) {
  const { needed } = await import("../../harness/files/tests/slot.ts");
  return { set: [...needed(compose)].sort().join(" ") };
}
export async function neededExits({ compose, log }) {
  const { needed, neededExit } = await import("../../harness/files/tests/slot.ts");
  return neededExit(log, needed(compose)) ?? { process: "", code: 0 };
}
// The watch over a run folder with one suite (bayt-host-app/suite-replay: pc.log and proc.log), polled every 20 ms for 400 ms:
// the codes it asked the run to stop with, what it said, and the log it kept. `later` is added to pc.log 100 ms in, as a process ends mid-run.
export async function neededWatch({ log, later = "", proc = "", second = "", poll = 20, laterMs = 100, wait = 400, readonly = false }) {
  const { watchNeeded } = await import("../../harness/files/tests/slot.ts");
  const tmp = await sh("mktemp -d");
  const said = [], realError = console.error;
  console.error = (m) => said.push(String(m));
  try {
    const dir = `${tmp}/bayt-host-app-1-2/suite-replay`;
    await sh(`mkdir -p '${dir}'`);
    await Deno.writeTextFile(`${dir}/pc.log`, log);
    await Deno.writeTextFile(`${dir}/proc.log`, proc);
    if (second) { await sh(`mkdir -p '${tmp}/bayt-host-app-1-2/suite-visual'`); await Deno.writeTextFile(`${tmp}/bayt-host-app-1-2/suite-visual/pc.log`, second); }
    if (readonly) await sh(`mkdir '${tmp}/exited-caddy.log'`);
    const stops = [];
    const w = watchNeeded(tmp, new Set(["caddy", "database"]), (c) => stops.push(c), poll);
    if (later) setTimeout(() => Deno.writeTextFile(`${dir}/pc.log`, log + later), laterMs);
    await new Promise((r) => setTimeout(r, wait));
    const last = await w.last();
    const files = (await sh(`ls '${tmp}'`)).split("\n").filter((f) => f.startsWith("exited-")).join(" ");
    const kept = files && !readonly ? await Deno.readTextFile(`${tmp}/${files}`) : "";
    return { stops: stops.join(","), said: said.join("\n").replaceAll(tmp, "<run>"), files, kept: kept.replaceAll(tmp, "<run>"), last: last ? `${last.process} ${last.code}` : "", foreign: kept.includes("not caddy") };
  } finally { console.error = realError; await sh(`rm -rf '${tmp}'`); }
}
// The watch refuses a gate it could not read: a compose file with no process waited on, a script without the run folder's names.
export async function readsNeededRefusals({ script, compose }) {
  const { needed, readsNeeded } = await import("../../harness/files/tests/slot.ts");
  try { readsNeeded(script, needed(compose)); return { refused: "" }; } catch (e) { return { refused: e.message }; }
}
// The generated script's cleanup (stood in for by a shell function that deletes the work folder where the real one's `try { rm -rf $work }` does)
// run as it is and as keepingWork leaves it, then the watch's last read of what is left: the final suite's pc.log shows a service that ended in
// its last second only if the cleanup is gone.
export async function cleanupThenLast({ keep }) {
  const { keepingWork, watchNeeded } = await import("../../harness/files/tests/slot.ts");
  const tmp = await sh("mktemp -d");
  const realError = console.error; console.error = () => {};
  try {
    const work = `${tmp}/bayt-host-app-1-2`;
    const script = [
      'try() { rm -rf "$work"; }',
      'mkdir -p "$work/suite-replay"',
      'printf "%s\\n" "26-12-23 04:16:39.900 INF Exited exit_code=0 process=caddy" "26-12-23 04:16:40.000 INF Exited exit_code=0 process=replay" "26-12-23 04:16:40.000 INF Process replay exited with code 0. Shutting down project..." > "$work/suite-replay/pc.log"',
      "try { rm -rf $work } catch { }",
    ].join("\n");
    const run = keep ? keepingWork(script) : script;
    await Deno.writeTextFile(`${tmp}/run.sh`, run);
    await new Deno.Command("sh", { args: [`${tmp}/run.sh`], env: { work }, stdout: "null", stderr: "null" }).output();
    const w = watchNeeded(tmp, new Set(["caddy"]), () => {}, 60_000);
    const last = await w.last();
    return { last: last ? `${last.process} ${last.code}` : "" };
  } finally { console.error = realError; await sh(`rm -rf '${tmp}'`); }
}

// PRONTO-4466: `bin/pronto-machine status` against a budget folder of a home of its own: a copy of this checkout's machine/
// files (current), one whose cue wrapper has an older line (stale), one without slot.ts, one with launchd not holding the job
// or an older plist, and a folder with nothing in it. launchctl is a stand-in that says whether the job is loaded.
export async function machineStatus() {
  const tmp = await sh("mktemp -d");
  const machine = new URL("../../machine/", import.meta.url).pathname;
  try {
    await sh(`mkdir -p '${tmp}/bin' '${tmp}/home/Library/LaunchAgents' && printf '#!/bin/sh\n[ -z "$FAKE_UNLOADED" ]\n' > '${tmp}/bin/launchctl' && chmod +x '${tmp}/bin/launchctl'
for d in current stale missing; do mkdir '${tmp}/'$d; for f in cue slot.ts vetted.ts watchdog.sh; do cp -L '${machine}'$f '${tmp}/'$d/$f; done; done
echo '# an older wrapper' >> '${tmp}/stale/cue'; rm '${tmp}/missing/slot.ts'; mkdir '${tmp}/none'
sed -e "s|__DIR__|${tmp}/home/.local/share/pronto/cue-budget|g" -e "s|__HOME__|${tmp}/home|g" '${machine}dev.pronto.cue-watchdog.plist' > '${tmp}/home/Library/LaunchAgents/dev.pronto.cue-watchdog.plist'`);
    const run = async (dir, env = {}) => {
      const o = await new Deno.Command("/bin/sh", {
        args: [`${machine}status.sh`], clearEnv: true,
        env: { PATH: `${tmp}/bin:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: `${tmp}/home`, CUE_BUDGET_DIR: `${tmp}/${dir}`, CUE_PLAIN_DIRS: "", ...env }, stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(60_000),
      }).output();
      return { code: o.code, out: decode(o.stdout), err: decode(o.stderr) };
    };
    const plist = `${tmp}/home/Library/LaunchAgents/dev.pronto.cue-watchdog.plist`;
    const current = await run("current");
    const stale = await run("stale");
    const missing = await run("missing");
    const unloaded = await run("current", { FAKE_UNLOADED: "1" });
    // Under mise the tool's own cue stands on the PATH behind the wrapper: it is what the wrapper runs, not a plain cue (PRONTO-3027).
    await sh(`mkdir -p '${tmp}/mise/installs/github-cue-lang-cue/0.16.1' && printf '#!/bin/sh\\n' > '${tmp}/mise/installs/github-cue-lang-cue/0.16.1/cue' && chmod +x '${tmp}/mise/installs/github-cue-lang-cue/0.16.1/cue'`);
    const mise = `${tmp}/mise/installs/github-cue-lang-cue/0.16.1`;
    const rest = `${tmp}/bin:/usr/bin:/bin:/usr/sbin:/sbin`;
    const behindWrapper = await run("current", { PATH: `${tmp}/current:${mise}:${rest}` });
    const noWrapper = await run("current", { PATH: `${mise}:${rest}` });
    const bothStale = await run("stale", { PATH: `${mise}:${rest}` });
    await Deno.writeTextFile(plist, (await Deno.readTextFile(plist)).replace("<integer>10</integer>", "<integer>30</integer>"));
    const oldPlist = await run("current");
    return { current, stale, missing, unloaded, oldPlist, none: await run("none"), behindWrapper, noWrapper, bothStale };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// PRONTO-3027: `bin/pronto-machine plain-cue` against a prefix, a budget folder and a home of its own, Homebrew's
// cue a stand-in (its link, its keg, a brew that unlinks and links as brew does and refuses to link over a file that is
// no link). It takes the plain cue over, the script calls the wrapper with that keg's cue (stdin, arguments and the
// exit code pass through, the claim is made), it fails closed without the wrapper, it finds no loop when the keg is
// gone and mise has to give the cue, `status` says when the plain cue is unbudgeted, and `--remove` puts Homebrew's back.
export async function plainCue() {
  const tmp = await sh("mktemp -d");
  const machine = new URL("../../machine/", import.meta.url).pathname;
  const prefix = `${tmp}/prefix`;
  const home2 = `${tmp}/home2`;
  try {
    await sh(`mkdir -p '${prefix}/bin' '${prefix}/Cellar/cue/0.18.0/bin' '${tmp}/budget' '${tmp}/home' '${tmp}/tools' '${tmp}/nodeno' '${tmp}/mise/shims' '${tmp}/work' '${home2}/.local/share/pronto'
for f in cue slot.ts vetted.ts watchdog.sh; do cp -L '${machine}'$f '${tmp}/budget/'$f; done
ln -s '${Deno.execPath()}' '${tmp}/tools/deno'
mkdir -p '${prefix}/opt' && ln -s ../Cellar/cue/0.18.0 '${prefix}/opt/cue'
ln -s ../Cellar/cue/0.18.0/bin/cue '${prefix}/bin/cue' && touch '${prefix}/.linked'
printf '#!/bin/sh\\nexit 0\\n' > '${tmp}/tools/launchctl'
printf '#!/bin/sh\\necho "$*" >> "$FAKE_BREW_LOG"\\nP=$FAKE_PREFIX\\ncase "$1" in\\n  --prefix) [ -n "$FAKE_PREFIX_FAIL" ] && exit 1; echo "$P" ;;\\n  list) [ -n "$FAKE_LIST_FAIL" ] && exit 1; echo "cue 0.18.0" ;;\\n  unlink) [ -n "$FAKE_UNLINK_FAIL" ] && exit 1; rm -f "$P/.linked"; [ -L "$P/bin/cue" ] && rm "$P/bin/cue"; exit 0 ;;\\n  link) [ -n "$FAKE_LINK_FAIL" ] && exit 1; [ -e "$P/.linked" ] && { echo "Already linked" >&2; exit 0; }; [ -e "$P/bin/cue" ] && { echo "Could not symlink bin/cue" >&2; exit 1; }; ln -s ../Cellar/cue/0.18.0/bin/cue "$P/bin/cue" && touch "$P/.linked" ;;\\nesac\\n' > '${tmp}/tools/brew'
chmod +x '${tmp}/tools/brew' '${tmp}/tools/launchctl'
ln -s '${tmp}/tools/brew' '${tmp}/nodeno/brew'`);
    // The keg's cue: prints what it was asked and its stdin, exits FAKE_EXIT, or holds (FAKE_HOLD) until a TERM, which it notes.
    await Deno.writeTextFile(`${prefix}/Cellar/cue/0.18.0/bin/cue`, `#!/bin/sh
if [ -n "$FAKE_HOLD" ]; then
  sleep 20 & s=$!
  trap 'echo TERM >> "$FAKE_HOLD.signals"; kill $s; exit 143' TERM
  echo started > "$FAKE_HOLD.started"
  wait
fi
echo "real cue ($0) $*"
[ "$3" = - ] && cat
exit "\${FAKE_EXIT:-0}"
`);
    await sh(`chmod +x '${prefix}/Cellar/cue/0.18.0/bin/cue'`);
    // mise exec, as the wrapper starts it again: the budget's folder, then Homebrew's keg, first on the PATH; and mise's shims dir has a cue shim.
    await Deno.writeTextFile(`${tmp}/tools/mise`, `#!/bin/sh\necho x >> '${tmp}/mise-calls'\n[ "$1" = exec ] && shift\n[ "$1" = -- ] && shift\nPATH='${tmp}/budget:${prefix}/Cellar/cue/0.18.0/bin:${tmp}/tools:/usr/bin:/bin:/usr/sbin:/sbin' exec "$@"\n`);
    await Deno.writeTextFile(`${tmp}/mise/shims/cue`, "#!/bin/sh\necho shim; exit 9\n");
    await sh(`chmod +x '${tmp}/tools/mise' '${tmp}/mise/shims/cue'`);
    const env = (more = {}) => ({
      PATH: `${tmp}/tools:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: `${tmp}/home`, STACK_POOL: `${tmp}/pool`, CUE_MIN_FREE_PCT: "0", CUE_UNKNOWN_GB: "1",
      CUE_BUDGET_DIR: `${tmp}/budget`, CUE_SHIM_DIR: `${prefix}/bin`, MISE_DATA_DIR: `${tmp}/mise`, FAKE_BREW_LOG: `${tmp}/brew.log`, FAKE_PREFIX: prefix, CUE_PLAIN_DIRS: "", ...more,
    });
    const run = async (cmd, args, more = {}, stdin = "") => {
      const c = new Deno.Command(cmd, { args, cwd: `${tmp}/work`, clearEnv: true, env: env(more), stdin: "piped", stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(30_000) }).spawn();
      const w = c.stdin.getWriter(); await w.write(new TextEncoder().encode(stdin)); await w.close();
      const o = await c.output();
      return { code: o.code, out: decode(o.stdout), err: decode(o.stderr) };
    };
    const installer = (more = {}, ...a) => run("/bin/sh", [`${machine}plain-cue.sh`, ...a], more);
    const plainPath = `${prefix}/bin:${tmp}/tools:/usr/bin:/bin:/usr/sbin:/sbin`;
    const plain = (more, stdin) => run(`${prefix}/bin/cue`, ["export", "./spec", "-"], { PATH: plainPath, ...more }, stdin);
    const status = () => run("/bin/sh", [`${machine}status.sh`], { PATH: plainPath });
    const brewLog = async () => (await Deno.readTextFile(`${tmp}/brew.log`).catch(() => "")).trim().split("\n").filter(Boolean);
    const clearLog = () => Deno.writeTextFile(`${tmp}/brew.log`, "");
    // Homebrew's state as at the start: its link, its record, no script.
    const reset = async () => { await sh(`rm -f '${prefix}/bin/cue' '${prefix}/bin/.cue.prev'; ln -s ../Cellar/cue/0.18.0/bin/cue '${prefix}/bin/cue'; touch '${prefix}/.linked'`); await clearLog(); };
    const isScript = () => sh(`cmp '${machine}cue-plain' '${prefix}/bin/cue' >/dev/null 2>&1 && echo script || echo no`);
    const out = {};
    out.unbudgeted = await status();
    out.install = await installer();
    out.afterInstallLog = await brewLog();
    out.same = (await sh(`cmp '${machine}cue-plain' '${prefix}/bin/cue' && echo same`));
    out.isLink = await sh(`[ -L '${prefix}/bin/cue' ] && echo link || echo file`);
    out.notice = out.install.err;
    out.again = await installer();
    out.againLog = await brewLog();
    out.run = await plain({ FAKE_EXIT: "7" }, "from stdin\n");
    out.statusAfter = await status();
    out.statusAfterClean = !/not budgeted/.test(out.statusAfter.out);
    out.closed = await plain({ CUE_BUDGET_DIR: `${tmp}/nobudget` });
    // A CUE_BUDGET_REAL that is the script, or a wrapper, is no real cue: the two would run each other for ever (the 30 s limit ends a loop in a 143).
    out.loopSelf = await plain({ CUE_BUDGET_REAL: `${prefix}/bin/cue` });
    out.loopWrapper = await plain({ CUE_BUDGET_REAL: `${tmp}/budget/cue` });
    out.loopInstall = await installer({ CUE_BUDGET_REAL: `${prefix}/bin/cue` });
    out.loopBare = await plain({ CUE_BUDGET_REAL: "cue" });
    // A caller's CUE_BUDGET_REAL that is a real cue is the one that runs (a guard that dropped every value would pass the cases above).
    await sh(`mkdir '${tmp}/other' && printf '#!/bin/sh\\necho "other cue $*"\\n' > '${tmp}/other/cue' && chmod +x '${tmp}/other/cue'`);
    out.callerReal = await plain({ CUE_BUDGET_REAL: `${tmp}/other/cue` });
    // A TERM to the script reaches cue: the script is the wrapper's process (exec), which stops its cue.
    await Deno.remove(`${tmp}/hold.started`).catch(() => {});
    const held = new Deno.Command(`${prefix}/bin/cue`, { args: ["export", "./hold"], cwd: `${tmp}/work`, clearEnv: true, env: env({ PATH: plainPath, CUE_UNKNOWN_GB: "0", FAKE_HOLD: `${tmp}/hold` }), stdin: "null", stdout: "piped", stderr: "piped" }).spawn();
    for (let i = 0; i < 150; i++) { if (await Deno.stat(`${tmp}/hold.started`).then(() => true, () => false)) break; await new Promise((r) => setTimeout(r, 100)); }
    held.kill("SIGTERM");
    const heldOut = await held.output();
    out.term = { code: heldOut.code, signals: (await Deno.readTextFile(`${tmp}/hold.signals`).catch(() => "")).trim() };
    // Without deno or slot.ts the wrapper would run everything unbudgeted, and `cue version` would not show it: nothing is changed.
    await reset();
    out.noDeno = await installer({ PATH: `${tmp}/nodeno:/usr/bin:/bin:/usr/sbin:/sbin` });
    out.noDenoLog = await brewLog();
    out.noDenoLink = await sh(`readlink '${prefix}/bin/cue'`);
    // A script named deno is no runtime: the check passes it over, as the wrapper does, and finds none.
    await sh(`mkdir -p '${tmp}/standin' && ln -sf '${tmp}/tools/brew' '${tmp}/standin/brew' && printf '#!/bin/sh\\necho stand-in\\n' > '${tmp}/standin/deno' && chmod +x '${tmp}/standin/deno'`);
    out.standInDeno = await installer({ PATH: `${tmp}/standin:/usr/bin:/bin:/usr/sbin:/sbin` });
    out.standInDenoLink = await sh(`readlink '${prefix}/bin/cue'`);
    // The check fails (a budget whose cue fails): before anything of Homebrew's is touched, so no brew call, and the link stays.
    await sh(`mkdir '${tmp}/badbudget' && printf '#!/bin/sh\\nexit 1\\n' > '${tmp}/badbudget/cue' && cp '${tmp}/budget/slot.ts' '${tmp}/badbudget/' && chmod +x '${tmp}/badbudget/cue'`);
    out.firstFail = await installer({ CUE_BUDGET_DIR: `${tmp}/badbudget` });
    out.firstFailLink = await sh(`readlink '${prefix}/bin/cue'`);
    out.firstFailLog = await brewLog();
    out.firstFailLeft = await sh(`ls -A '${prefix}/bin' | tr '\\n' ' '`);
    // A second install whose check fails leaves the earlier script, never an empty name.
    await installer();
    out.secondFail = await installer({ CUE_BUDGET_DIR: `${tmp}/badbudget` });
    out.secondFailKept = await isScript();
    out.secondFailLeft = await sh(`ls -A '${prefix}/bin' | tr '\\n' ' '`);
    // The unlink fails after the script is in place: the name is the working script, and the message says the command.
    await reset();
    out.unlinkFail = await installer({ FAKE_UNLINK_FAIL: "1" });
    out.unlinkFailKept = await isScript();
    out.unlinkFailRun = await plain({});
    // ... and --remove then, with Homebrew's record still saying linked, clears it and links.
    out.midRemove = await installer({}, "--remove");
    out.midLink = await sh(`readlink '${prefix}/bin/cue'`);
    // A link that fails on --remove is an exit 1 that names the command, never a silent 0.
    await reset();
    await installer();
    out.removeLinkFail = await installer({ FAKE_LINK_FAIL: "1" }, "--remove");
    out.removeLinkFailKept = await isScript();
    // A leftover .cue.new that cannot be written over: removed, and the install goes on; one that cannot be removed stops it before the name is touched.
    await reset();
    await sh(`printf x > '${prefix}/bin/.cue.new'; chmod 444 '${prefix}/bin/.cue.new'`);
    out.readonlyLeft = await installer();
    out.readonlyLeftScript = await isScript();
    await reset();
    await sh(`mkdir -p '${prefix}/bin/.cue.new/sub'`);
    out.dirLeft = await installer();
    out.dirLeftLink = await sh(`readlink '${prefix}/bin/cue'`);
    out.dirLeftLog = await brewLog();
    await sh(`rm -rf '${prefix}/bin/.cue.new'`);
    // --remove with an unlink that fails, or a list that fails, while the keg is on disk: the script is put back, never a name with no cue.
    await reset();
    await installer({ FAKE_UNLINK_FAIL: "1" });
    out.removeUnlinkFail = await installer({ FAKE_UNLINK_FAIL: "1" }, "--remove");
    out.removeUnlinkFailKept = await isScript();
    await reset();
    await installer();
    out.removeListFail = await installer({ FAKE_LIST_FAIL: "1" }, "--remove");
    out.removeListFailKept = await isScript();
    // The keg is gone (brew uninstall cue keeps this script): mise's shims go last on the PATH, mise exec gives the cue, once, no loop.
    await reset();
    await installer();
    await sh(`rm '${prefix}/opt/cue' 2>/dev/null; rm -rf '${prefix}/opt'`);
    out.noKeg = await plain({});
    out.miseCalls = (await Deno.readTextFile(`${tmp}/mise-calls`).catch(() => "")).trim().split("\n").filter(Boolean).length;
    await sh(`mkdir -p '${prefix}/opt' && ln -s ../Cellar/cue/0.18.0 '${prefix}/opt/cue'`);
    await clearLog();
    out.remove = await installer({}, "--remove");
    out.removeLog = await brewLog();
    out.afterRemove = await sh(`readlink '${prefix}/bin/cue'`);
    out.removeAgain = await installer({}, "--remove");
    // An install that stopped after the unlink (an earlier version's order): nothing at the name, the keg in place.
    await sh(`rm -f '${prefix}/bin/cue' '${prefix}/.linked'`);
    await clearLog();
    out.stopped = await installer({}, "--remove");
    out.stoppedLog = await brewLog();
    out.stoppedLink = await sh(`readlink '${prefix}/bin/cue'`);
    await sh(`rm -f '${prefix}/bin/cue' '${prefix}/.linked'`);
    out.stoppedNoLink = await installer({ FAKE_LINK_FAIL: "1" }, "--remove");
    // A cue that is neither Homebrew's link nor this script is left alone, by both.
    await sh(`rm -f '${prefix}/bin/cue'; printf '#!/bin/sh\\necho mine\\n' > '${prefix}/bin/cue'; chmod +x '${prefix}/bin/cue'`);
    out.foreign = await installer();
    out.foreignRemove = await installer({}, "--remove");
    out.foreignKept = await sh(`cat '${prefix}/bin/cue'`);
    // `pronto-machine remove` (install.sh --remove) puts Homebrew's cue back before it deletes the budget, and stops before when it cannot.
    const home2budget = `${home2}/.local/share/pronto/cue-budget`;
    const removeEnv = { HOME: home2, CUE_BUDGET_DIR: home2budget, MISE_GLOBAL_CONFIG_FILE: `${home2}/mise.toml` };
    const stage = async () => { await reset(); await sh(`rm -rf '${home2budget}'; mkdir -p '${home2budget}'; cp -L '${tmp}/budget/'* '${home2budget}/'`); await installer(removeEnv); };
    await stage();
    out.fullRemove = await run("/bin/sh", [`${machine}install.sh`, "--remove"], removeEnv);
    out.fullRemoveLink = await sh(`readlink '${prefix}/bin/cue'`);
    out.fullRemoveBudget = await sh(`[ -e '${home2budget}' ] && echo kept || echo gone`);
    await stage();
    out.failedRemove = await run("/bin/sh", [`${machine}install.sh`, "--remove"], { ...removeEnv, FAKE_LINK_FAIL: "1" });
    out.failedRemoveBudget = await sh(`[ -e '${home2budget}' ] && echo kept || echo gone`);
    out.failedRemoveScript = await isScript();
    // The same under `pronto-machine remove`: with the record still saying linked and the unlink failing, the budget stays.
    await reset();
    await sh(`rm -rf '${home2budget}'; mkdir -p '${home2budget}'; cp -L '${tmp}/budget/'* '${home2budget}/'`);
    await installer({ ...removeEnv, FAKE_UNLINK_FAIL: "1" });
    out.removeUnlinkFull = await run("/bin/sh", [`${machine}install.sh`, "--remove"], { ...removeEnv, FAKE_UNLINK_FAIL: "1" });
    out.removeUnlinkBudget = await sh(`[ -e '${home2budget}' ] && echo kept || echo gone`);
    // brew --prefix fails (a deleted current folder does it) while the script stands: remove cannot tell, so the budget and the script stay.
    await reset();
    await sh(`rm -rf '${home2budget}'; mkdir -p '${home2budget}'; cp -L '${tmp}/budget/'* '${home2budget}/'`);
    await installer(removeEnv);
    out.prefixFail = await run("/bin/sh", [`${machine}install.sh`, "--remove"], { ...removeEnv, CUE_SHIM_DIR: "", FAKE_PREFIX_FAIL: "1" });
    out.prefixFailBudget = await sh(`[ -e '${home2budget}' ] && echo kept || echo gone`);
    out.prefixFailScript = await isScript();
    // plain-cue never ran and someone unlinked Homebrew's cue on purpose: remove does not link it back.
    await reset();
    await sh(`rm -f '${prefix}/bin/cue' '${prefix}/.linked'; rm -rf '${home2budget}'; mkdir -p '${home2budget}'; cp -L '${tmp}/budget/'* '${home2budget}/'`);
    out.neverRan = await run("/bin/sh", [`${machine}install.sh`, "--remove"], removeEnv);
    out.neverRanLog = await brewLog();
    out.neverRanName = await sh(`[ -e '${prefix}/bin/cue' ] || [ -L '${prefix}/bin/cue' ] && echo stands || echo absent`);
    out.neverRanBudget = await sh(`[ -e '${home2budget}' ] && echo kept || echo gone`);
    return out;
  } finally { await sh(`rm -rf '${tmp}'`); }
}
// One pass of watchdog.sh (../../machine/watchdog.sh) on a process table given as data (CUE_WATCHDOG_PS_FILE), its pool
// a folder of holders, its kill a stand-in that only writes the pid it was called with: no real process is looked at or
// signalled. `table` rows are [pid, ppid, GB resident, cpu %, name]; `holders` are {dir, pid, weight} (weight null: no
// record; the text is the record as slot.ts writes it); `pool` is "absent" or "unreadable" for a pool that is not there
// or cannot be read; `file` is the machine's cue-mem-gb file; `stand` false leaves the stand-in out. It answers the pids
// killed in order, the log's lines and the markers left.
export async function watchdogPass({ table, holders = [], pool = "", file = "", env = {}, stand = true }) {
  const tmp = await sh("mktemp -d");
  const script = new URL("../../machine/watchdog.sh", import.meta.url).pathname;
  try {
    await sh(`mkdir -p '${tmp}/home/.config/pronto'`);
    await Deno.writeTextFile(`${tmp}/table`, table.map(([p, pp, gb, cpu, comm]) => `${p} ${pp} ${Math.round(gb * 1048576)} ${cpu} ${comm}`).join("\n") + "\n");
    await Deno.writeTextFile(`${tmp}/stand`, `#!/bin/sh\necho "$1" >> '${tmp}/kills'\n`);
    await sh(`chmod +x '${tmp}/stand'`);
    if (file) await Deno.writeTextFile(`${tmp}/home/.config/pronto/cue-mem-gb`, file);
    if (pool !== "absent") {
      await sh(`mkdir -p '${tmp}/pool'`);
      for (const h of holders) {
        await sh(`mkdir -p '${tmp}/pool/${h.dir}'`);
        await Deno.writeTextFile(`${tmp}/pool/${h.dir}/pid`, String(h.pid));
        if (h.weight !== null && h.weight !== undefined) await Deno.writeTextFile(`${tmp}/pool/${h.dir}/weight`, h.weight);
      }
      if (pool === "unreadable") await sh(`chmod 000 '${tmp}/pool'`);
    }
    const run = async () => (await new Deno.Command("bash", {
      args: [script], clearEnv: true, stdout: "null", stderr: "null",
      env: { HOME: `${tmp}/home`, CUE_WATCHDOG_PS_FILE: `${tmp}/table`, ...(stand ? { CUE_WATCHDOG_KILL: `${tmp}/stand` } : {}),
        CUE_WATCHDOG_LEVEL: "100", CUE_WATCHDOG_SWAP_GB_NOW: "0", CUE_WATCHDOG_MAX_GB: "96", CUE_WATCHDOG_LOG: `${tmp}/log`, CUE_WATCHDOG_DIR: `${tmp}/state`,
        CUE_WATCHDOG_POOLS: `${tmp}/pool`, ...env },
    }).output()).code;
    const code = await run();
    const read = (f) => Deno.readTextFile(`${tmp}/${f}`).then((t) => t.split("\n").filter(Boolean), () => []);
    return {
      code, killed: (await read("kills")).map(Number), count: (await read("kills")).length, log: await read("log"),
      markers: (await sh(`ls '${tmp}/state/killed' 2>/dev/null | sort -n`)).split("\n").filter(Boolean).map(Number),
    };
  } finally { await sh(`chmod -R u+rwx '${tmp}' 2>/dev/null; rm -rf '${tmp}'`); }
}
// Which watchdog markers put a killed claim in line again (slot.ts): pressure and total, never a cue's own size.
export async function watchdogRequeue() {
  const { requeues } = await import("../../harness/files/tests/slot.ts");
  const { retryClaim, recordMem } = await import("../../harness/files/tests/slot.ts");
  return {
    total: requeues("total"), pressure: requeues("pressure"), over: requeues("over"), none: requeues(""),
    // A 16 GB claim that peaked at 80 queues again with 80; its second kill, a kill for its own size and a job without a memory claim end the job.
    first: retryClaim(1, 16, "SIGKILL", "total", 80), grown: retryClaim(1, 16, "SIGKILL", "pressure", 4), second: retryClaim(2, 80, "SIGKILL", "total", 80),
    // What the second attempt's record says while the job holds 5, 17 and 90 GB (it was admitted with 80): never less than 80.
    record: [5, 17, 90].map((gb) => recordMem(retryClaim(1, 16, "SIGKILL", "total", 80), gb)),
    // The peak is rounded to two decimals before it is a claim.
    rounded: retryClaim(1, 16, "SIGKILL", "total", 80.12345),
    overKill: retryClaim(1, 16, "SIGKILL", "over", 80), noMem: retryClaim(1, 0, "SIGKILL", "total", 80), exited: retryClaim(1, 16, null, "total", 80),
  };
}
// A job the watchdog killed for the total, queued again (PRONTO-4721): the retry's record, read while its command runs, still says
// what it was admitted with (the first attempt's peak), not what the command holds now. The first attempt holds 150 MB, writes the
// marker the watchdog leaves for its own pid and kills itself; the second (told apart by a flag file) idles and copies its own record.
export async function retryRecord() {
  const tmp = await sh("mktemp -d");
  try {
    await sh(`mkdir -p '${tmp}/pool' '${tmp}/home' '${tmp}/wd/killed'`);
    const script = `
      const t = ${JSON.stringify(tmp)}, d = Deno.env.get("STACK_POOL") + "/job-" + Deno.env.get("STACK_JOB");
      const second = (() => { try { Deno.statSync(t + "/flag"); return true; } catch { return false; } })();
      if (!second) {
        Deno.writeTextFileSync(t + "/flag", "1");
        const a = new Uint8Array(150 * 1024 * 1024); for (let i = 0; i < a.length; i += 4096) a[i] = 1;
        await new Promise((r) => setTimeout(r, 2500));
        // The buffer is read after the wait, so it is live (and resident) until the kill: unread, it can be collected and Linux gives its pages back.
        if (a[4096] !== 1) throw new Error("buffer lost");
        Deno.writeTextFileSync(t + "/wd/killed/" + Deno.pid, "total 0.1\\n");
        Deno.kill(Deno.pid, "SIGKILL");
        await new Promise((r) => setTimeout(r, 10000));
      } else {
        await new Promise((r) => setTimeout(r, 3000));
        Deno.copyFileSync(d + "/weight", t + "/record");
      }`;
    const o = await new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", slotUrl, "--mem", "0.01", "--what", "retry record", "--", Deno.execPath(), "eval", "--no-config", "--no-lock", script],
      env: { STACK_POOL: `${tmp}/pool`, HOME: `${tmp}/home`, CUE_WATCHDOG_DIR: `${tmp}/wd`, CUE_MIN_FREE_PCT: "0" }, stdout: "piped", stderr: "piped", signal: AbortSignal.timeout(90_000),
    }).output().catch(() => undefined);
    const record = await sh(`cat '${tmp}/record' 2>/dev/null`);
    const mem = / mem=([0-9.]+)/.exec(record)?.[1];
    // The number, not only whether it is enough: a record with no mem= and one with a small mem= must not look alike.
    return { code: o?.code ?? -1, said: /in line again/.test(decode(o?.stderr ?? new Uint8Array())), held: Number(mem) >= 0.1 ? true : `mem=${mem ?? "none"} record=${record.slice(0, 120)}` };
  } finally { await sh(`rm -rf '${tmp}'`); }
}
