// The cue guard (../guard): the daemon against stand-in processes under another name, with its limit scaled (the fixture build:
// a GiB is 4 MiB, so the limit is 4 MiB a GiB and the stand-ins grow at 4 MiB a second for each GiB a second), what it does to
// a process it must not touch, and the install and the way back, in a folder that stands for the machine's root with a launchctl
// that runs the built guard as an ordinary process. Nothing here signals a real cue or the installed guard.
import { strict as assert } from "node:assert";

const assertEquals = (a: unknown, b: unknown, why?: string) => assert.deepStrictEqual(a, b, why);
const assertMatch = (s: string, re: RegExp, why?: string) => assert.match(s, re, why);

const guardDir = new URL("../guard/", import.meta.url).pathname;
const helpers = new URL("./guard/", import.meta.url).pathname;
// Its own name for each run (at most 15 characters), so that two runs on one Mac never stop each other's stand-ins.
const NAME = `cue-t-${crypto.randomUUID().slice(0, 6)}`;
// The numbers of machine/guard/limits, the one place they are written: the fixture is built with the same limit.
const numbers = Object.fromEntries((await Deno.readTextFile(`${guardDir}limits`)).split("\n").flatMap((l) => /^[a-z]+=\d+$/.test(l) ? [l.split("=")] : []).map(([k, v]) => [k, Number(v)]));
const LIMIT = numbers.limit, CEILING = 128 - numbers.others;
const G = 4; // MiB of a stand-in for a GiB of a cue (guard.c's GIB in the fixture build)
const text = (b: Uint8Array) => new TextDecoder().decode(b);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

const sh = async (script: string, env: Record<string, string> = {}) => {
  const o = await new Deno.Command("sh", { args: ["-c", script], env, stdin: "null", stdout: "piped", stderr: "piped" }).output();
  return { code: o.code, out: text(o.stdout), err: text(o.stderr) };
};

// What this run starts ends with this run, however it ends: the stand-ins and the guard look at this process (GUARD_TEST_PID), which a runner that exits on INT or is killed
// cannot remove anything before.
Deno.env.set("GUARD_TEST_PID", String(Deno.pid));
const tools = await Deno.makeTempDir({ prefix: "guard-tools-" });
const cases = new Set<Case>();
// Its end and TERM clean up here; INT and KILL are the processes' own doing (GUARD_TEST_PID).
const cleanup = () => {
  for (const c of cases) c.stopNow();
  try { Deno.removeSync(tools, { recursive: true }); } catch { /* gone */ }
};
addEventListener("unload", cleanup);
// TERM: clean up, then end as TERM ends a process (the listener is removed and the signal sent again), since Deno refuses Deno.exit inside a test.
{ const h = () => { Deno.removeSignalListener("SIGTERM", h); cleanup(); Deno.kill(Deno.pid, "SIGTERM"); }; Deno.addSignalListener("SIGTERM", h); }
const cc = async (src: string, out: string, ...flags: string[]) => {
  const r = await sh(`/usr/bin/cc -O2 -Wall -Wextra -Werror ${flags.join(" ")} -o '${out}' '${src}'`);
  assertEquals(r.code, 0, r.err);
};
await Deno.mkdir(`${tools}/standin`);
const named = `-DFIXTURE_NAME=\\"${NAME}\\"`;
await cc(`${guardDir}guard.c`, `${tools}/guard`, "-DFIXTURE", named, `-DLIMIT_GIB=${LIMIT}`, '-DVERSION=\\"fixture\\"');
await cc(`${helpers}hold.c`, `${tools}/standin/${NAME}`);
await cc(`${helpers}total.c`, `${tools}/total`);
await cc(`${helpers}unit.c`, `${tools}/${NAME}`, "-DFIXTURE", named, `-DLIMIT_GIB=${LIMIT}`);

const alive = (pid: number) => { try { Deno.kill(pid, "SIGCONT"); return true; } catch { return false; } };

// The stand-ins and the guard of one case; everything it started is stopped by its pid at the end.
class Case {
  dir = Deno.makeTempDirSync({ prefix: "guard-case-" });
  kids: Deno.ChildProcess[] = [];
  logFile = `${this.dir}/guard.log`;
  guard?: Deno.ChildProcess;
  constructor() { cases.add(this); }
  /** Synchronously: what the case started, killed by pid, its folder removed. */
  stopNow() {
    for (const k of this.kids) { try { k.kill("SIGKILL"); } catch { /* gone */ } }
    if (this.guard) { try { this.guard.kill("SIGKILL"); } catch { /* gone */ } }
    try { Deno.removeSync(this.dir, { recursive: true }); } catch { /* gone */ }
  }
  hold(mb: number, rate = 0, most = mb, name = NAME, ...extra: string[]) {
    const c = new Deno.Command(name === NAME ? `${tools}/standin/${NAME}` : name, { args: [String(mb), String(rate), String(most), ...extra], cwd: this.dir, stdin: "null", stdout: "null", stderr: "null" }).spawn();
    this.kids.push(c);
    return c;
  }
  async log() { try { return await Deno.readTextFile(this.logFile); } catch { return ""; } }
  async done() {
    for (const k of this.kids) { try { k.kill("SIGKILL"); } catch { /* gone */ } }
    for (const k of this.kids) await k.status.catch(() => {});
    if (this.guard) { try { this.guard.kill("SIGTERM"); } catch { /* gone */ } await this.guard.status.catch(() => {}); }
    await Deno.remove(this.dir, { recursive: true }).catch(() => {});
    cases.delete(this);
  }
}
// The guard with its stderr in a file (the log), by a shell that execs it.
const withGuard = (c: Case, env: Record<string, string> = {}, ...args: string[]) => {
  c.guard = new Deno.Command("sh", { args: ["-c", `exec '${tools}/guard' "$@" 2>>'${c.logFile}'`, "sh", ...args], env: { GUARD_TEST: c.dir, ...env }, stdin: "null", stdout: "null", stderr: "null" }).spawn();
  return c.guard;
};
const stopped = (log: string) => log.split("\n").filter((l) => l.includes(" stopped pid="));

Deno.test("the guard's own decisions and what it will not touch: C cases on guard.c's functions", async () => {
  const r = await sh(`'${tools}/${NAME}' 2>/dev/null`);
  assertEquals(r.out.trim().split("\n").pop(), "ok", r.out + r.err);
  assertEquals(r.code, 0);
});

Deno.test("a test guard ends by itself when the folder of its test is gone", async () => {
  const c = new Case();
  try {
    withGuard(c);
    for (let i = 0; i < 100 && !(await c.log()).includes(" started version="); i++) await sleep(50);
    assertMatch(await c.log(), / started version=/, "it has started");
    assertEquals(alive(c.guard!.pid), true, "it runs while the folder is there");
    await Deno.remove(c.dir, { recursive: true });
    const status = await Promise.race([c.guard!.status.then((s) => s.code), sleep(3000).then(() => "still running")]);
    assertEquals(status, 0, "and ends within moments of the folder going");
  } finally { await c.done(); }
});

Deno.test("a runaway is stopped and a small evaluation beside it keeps running", async () => {
  const c = new Case();
  try {
    const runaway = c.hold(LIMIT * G * 3 / 2), small = c.hold(5 * G);
    await sleep(600);
    withGuard(c);
    await sleep(800);
    assertEquals(alive(runaway.pid), false, "the runaway is stopped");
    assertEquals(alive(small.pid), true, "the small one is not");
    const lines = stopped(await c.log());
    assertEquals(lines.length, 1, await c.log());
    assertMatch(lines[0], new RegExp(` pid=${runaway.pid} reason=memory count=2 `));
  } finally { await c.done(); }
});

Deno.test("it stops as few as bring the rest under the limit: of ten, the largest, then the next, and no more", async () => {
  const c = new Case();
  try {
    const sizes = [6, 6, 6, 6, 6, 6, 6, 6, 6, 9]; // GiB: 63 of data and about 3 of process overhead: over the limit by about 22
    const kids = sizes.map((s) => c.hold(s * G));
    await sleep(1000);
    withGuard(c);
    await sleep(800);
    const lines = stopped(await c.log());
    const dead = kids.filter((k) => !alive(k.pid));
    assert.ok(dead.length >= 2 && dead.length <= 4, `${dead.length} stopped: ${await c.log()}`);
    assertEquals(dead.length, lines.length, "every process that died has its line, and no other has one");
    assertMatch(lines[0], new RegExp(` pid=${kids[9].pid} `), "the largest first");
    assert.ok(kids.length - dead.length >= 6, "most are left running");
  } finally { await c.done(); }
});

Deno.test("many small cues are not a reason: thirty stand-ins, twice the old limit of 15, are left alone", async () => {
  const c = new Case();
  try {
    const kids = Array.from({ length: 30 }, () => c.hold(0));
    await sleep(1000);
    withGuard(c);
    await sleep(1000);
    assertEquals(kids.filter((k) => !alive(k.pid)).length, 0, await c.log());
    assertEquals(stopped(await c.log()).length, 0);
  } finally { await c.done(); }
});

Deno.test("only a process called cue of the guard's user is looked at: another name is left alone however large", async () => {
  const c = new Case();
  try {
    await Deno.copyFile(`${tools}/standin/${NAME}`, `${c.dir}/other-name`);
    await Deno.chmod(`${c.dir}/other-name`, 0o755);
    const other = c.hold(LIMIT * G * 3 / 2, 0, LIMIT * G * 3 / 2, `${c.dir}/other-name`);
    await sleep(600);
    withGuard(c);
    await sleep(600);
    assertEquals(alive(other.pid), true);
    assertEquals(stopped(await c.log()).length, 0);
  } finally { await c.done(); }
});

Deno.test("--audit says what it would stop and stops nothing; --version says its version", async () => {
  const c = new Case();
  try {
    const runaway = c.hold(LIMIT * G * 3 / 2);
    await sleep(600);
    const r = await sh(`'${tools}/guard' --audit`);
    assertMatch(r.out, new RegExp(`^version=fixture workers=1 footprintGiB=6[0-9]\\.[0-9] limitGiB=${LIMIT}\\.0\\nwould-stop pid=\\d+ workerGiB=6[0-9]\\.[0-9]\\n$`));
    assertEquals(alive(runaway.pid), true);
    assertEquals((await sh(`'${tools}/guard' --version`)).out, "fixture\n");
    assertEquals((await sh(`'${tools}/guard' --nonsense`)).code, 2);
  } finally { await c.done(); }
});

Deno.test("a kill is one line with the time, pid, reason, count, total, limit, size, parent, ancestors, folder and command line, escaped", async () => {
  const c = new Case();
  try {
    const hostile = 'a"b\\c\nd stopped pid=1 reason=forged';
    const big = LIMIT * G * 3 / 2, runaway = c.hold(big, 0, big, NAME, hostile);
    await sleep(600);
    withGuard(c);
    await sleep(800);
    const log = await c.log();
    assertMatch(log.split("\n")[0], new RegExp(`^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d[+-]\\d{4} t=\\d+ started version=fixture pid=${c.guard!.pid} limitGiB=${LIMIT}\\.0 intervalMs=50$`));
    const lines = stopped(log);
    assertEquals(lines.length, 1, "the hostile command line made no second line: " + log);
    assertMatch(lines[0], new RegExp(`^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\d[+-]\\d{4} t=\\d+ stopped pid=${runaway.pid} reason=memory count=1 totalGiB=6[0-9]\\.[0-9] limitGiB=${LIMIT}\\.0 workerGiB=6[0-9]\\.[0-9] ppid=${Deno.pid} anc=${Deno.pid},`));
    const real = await Deno.realPath(c.dir);
    assert.ok(lines[0].includes(` cwd="${real}" `), lines[0]);
    assert.ok(lines[0].includes(String.raw`cmd="${tools}/standin/${NAME} ${big} 0 ${big} a\"b\\c\x0ad stopped pid=1 reason=forged"`), lines[0]);
  } finally { await c.done(); }
});

Deno.test("the sampler counts the memory of a killed process until the kernel has freed it, even while its parent has not collected it", async () => {
  const c = new Case();
  try {
    const big = LIMIT * G; // MiB: a cue of the limit's size, freed at 16 ms a GiB
    // The parent never waits for its child, so a killed child stays in the process table as a zombie with no memory for as long as the parent lives.
    const parent = new Deno.Command("perl", { args: ["-e", "$p = fork; exec @ARGV unless $p; sleep 30", `${tools}/standin/${NAME}`, String(big)], stdin: "null", stdout: "null", stderr: "null" }).spawn();
    c.kids.push(parent);
    await sleep(1000);
    const ps = (await sh(`ps -axo pid,ppid,comm | awk '$2 == ${parent.pid} && $3 ~ /${NAME}$/ { print $1 }'`)).out.trim();
    assert.ok(ps, "the stand-in runs under the perl that does not wait for it");
    const sample = new Deno.Command(`${tools}/total`, { args: [NAME, "1.5", String(LIMIT * G), String(G)], stdout: "piped" }).spawn();
    await sleep(300);
    Deno.kill(Number(ps), "SIGKILL");
    const out = text((await sample.output()).stdout);
    const flight = Number(/max_inflight_MiB=([\d.]+)/.exec(out)![1].replace(",", "."));
    const seconds = Number(/inflight_s=([\d.]+)/.exec(out)![1].replace(",", "."));
    assert.ok(flight > big / 2, `the killed process's memory was counted as still held: ${out}`);
    // 44 GiB at 16 ms a GiB are some 0.7 s of it still being freed.
    assert.ok(seconds > LIMIT * 0.016 * 0.5, `and for as long as the kernel takes to free it: ${out}`);
  } finally { await c.done(); }
});

// The burst that crashed a Mac, scaled: forty cues growing at once, `rate` GiB a second each. The peak is what the Mac must have room for.
// CEILING is what the Mac has left for cue at a busy moment (limits: RAM less what everything else holds); the numbers measured are in README.md.
const burst = async (rate: number) => {
  const c = new Case();
  try {
    withGuard(c);
    await sleep(300);
    const sample = new Deno.Command(`${tools}/total`, { args: [NAME, "4", String(LIMIT * G), String(G)], stdout: "piped" }).spawn();
    for (let i = 0; i < 40; i++) c.hold(0, rate * G, 1000);
    const out = text((await sample.output()).stdout);
    // What the Mac holds: the sizes the guard sees and, until the kernel has freed it, the memory of the processes it killed.
    const peak = Number(/max_real_MiB=([\d.]+)/.exec(out)![1].replace(",", ".")) / G;
    return { peak, stops: stopped(await c.log()).length, out };
  } finally { await c.done(); }
};

Deno.test("forty cues growing at once, at the fastest the records show (3.5 GiB/s each): the peak stays within what the Mac has left", async () => {
  const peaks: number[] = [];
  for (let i = 0; i < 3; i++) {
    const r = await burst(3.5);
    assert.ok(r.stops > 0, "it stopped some: " + r.out);
    peaks.push(r.peak);
  }
  peaks.sort((a, b) => a - b);
  assert.ok(peaks[1] <= CEILING, `the median peak of ${peaks.map((p) => p.toFixed(1))} GiB is over the ${CEILING} GiB the Mac has left for cue`);
});

Deno.test("forty cues growing at more than twice that (8 GiB/s each) are still stopped before the machine is out of memory", async () => {
  const r = await burst(8);
  assert.ok(r.stops > 0, r.out);
  assert.ok(r.peak < 128, `peak ${r.peak} GiB of 128: ${r.out}`);
});

// A run that is interrupted or killed leaves nothing: a child run of each file is sent INT, and another KILL, once its stand-ins and its built guard exist (the runner exits on
// INT before its own cleanup, and cannot be caught on KILL). The child has a TMPDIR of its own, so what is left is found by it: by the command lines that hold the folder's name, and
// by the pids in the fake launchctl's files (a `sleep` has no folder in its command line, and `ps -E` does not show the environment of /bin/sleep).
const machineDir = new URL("../", import.meta.url).pathname;
const leftOf = async (tmp: string) => (await sh(`ps -axo pid=,args= | grep -F '${tmp.split("/").pop()}' | grep -v -F 'grep -F'`)).out.trim();
// The pids the child's machines recorded (the .pid files of the fake launchctl, under its TMPDIR).
const recordedPids = async (tmp: string) => {
  const pids: number[] = [];
  try { for await (const r of Deno.readDir(tmp)) if (r.name.startsWith("guard-root-")) for await (const f of Deno.readDir(`${tmp}/${r.name}/fake`)) if (f.name.endsWith(".pid")) { const n = Number((await Deno.readTextFile(`${tmp}/${r.name}/fake/${f.name}`)).trim()); if (n > 1) pids.push(n); } } catch { /* none yet */ }
  return pids;
};
const stillRuns = async (pid: number, tmp: string) => {
  const args = (await sh(`ps -o args= -p ${pid}`)).out.trim();
  return args !== "" && (args.includes(tmp.split("/").pop()!) || args.startsWith("sleep") || args.startsWith("/bin/sleep"));
};
for (const [file, filter, seen] of [
  ["tests/guard_test.ts", "forty cues growing at once, at the fastest", "/standin/"],
  // paused after the new guard has proved itself: the first guard and the built one both run
  ["tests/guard_install_test.ts", "two guards side by side while one proves itself", "/Library/PrivilegedHelperTools/dev.pronto.cue-guard.b"],
] as const) {
  for (const sig of ["SIGINT", "SIGKILL"] as const) {
    Deno.test(`a run of ${file} that is sent ${sig} leaves no guard and no stand-in`, async () => {
      const tmp = await Deno.makeTempDir({ prefix: "guard-nested-" });
      const child = new Deno.Command(Deno.execPath(), { args: ["test", "-A", "--no-lock", file, "--filter", filter], cwd: machineDir, env: { TMPDIR: tmp }, stdin: "null", stdout: "null", stderr: "null" }).spawn();
      let pids: number[] = [];
      try {
        let there = "";
        for (let i = 0; i < 1200 && !there.includes(seen); i++) { await sleep(100); there = await leftOf(tmp); }
        assert.ok(there.includes(seen), `the child run started its processes: ${there}`);
        pids = await recordedPids(tmp);
        if (file.includes("install")) assert.ok(pids.length >= 2, `the first guard and the built one are both recorded: ${pids}`);
        child.kill(sig);
        await child.status;
        let left = "", still: number[] = [];
        for (let i = 0; i < 100; i++) {
          left = await leftOf(tmp);
          still = []; for (const p of pids) if (await stillRuns(p, tmp)) still.push(p);
          if (!left && !still.length) break;
          await sleep(100);
        }
        for (const l of [...left.split("\n").filter(Boolean).map((x) => Number(x.trim().split(/\s+/)[0])), ...still]) { try { Deno.kill(l, "SIGKILL"); } catch { /* gone */ } }
        assertEquals(left, "", `${sig}: what the run started is still running ten seconds after it`);
        assertEquals(still, [], `${sig}: guards the run recorded are still running ten seconds after it`);
      } finally { try { child.kill("SIGKILL"); } catch { /* gone */ } await Deno.remove(tmp, { recursive: true }).catch(() => {}); }
    });
  }
}
