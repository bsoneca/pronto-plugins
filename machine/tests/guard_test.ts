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

const tools = await Deno.makeTempDir({ prefix: "guard-tools-" });
addEventListener("unload", () => Deno.removeSync(tools, { recursive: true }));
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
  }
}
// The guard with its stderr in a file (the log), by a shell that execs it.
const withGuard = (c: Case, env: Record<string, string> = {}, ...args: string[]) => {
  c.guard = new Deno.Command("sh", { args: ["-c", `exec '${tools}/guard' "$@" 2>>'${c.logFile}'`, "sh", ...args], env, stdin: "null", stdout: "null", stderr: "null" }).spawn();
  return c.guard;
};
const stopped = (log: string) => log.split("\n").filter((l) => l.includes(" stopped pid="));

Deno.test("the guard's own decisions and what it will not touch: C cases on guard.c's functions", async () => {
  const r = await sh(`'${tools}/${NAME}' 2>/dev/null`);
  assertEquals(r.out.trim().split("\n").pop(), "ok", r.out + r.err);
  assertEquals(r.code, 0);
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

// The install and the way back, in a folder that stands for the machine's root.
const GUARD_OLD = `#!/bin/sh
case "$1" in --version) exit 2 ;; esac
exec sleep 1000
`;
const FAKE_LAUNCHCTL = `#!/bin/sh
# launchctl as the install uses it, over one daemon that is an ordinary process of the test; FAKE_DECOY (a file) makes the
# next start run a process that never says it started.
T=$FAKE_T
alive() { [ -f "$T/pid" ] && ps -p "$(cat "$T/pid")" >/dev/null 2>&1; }
start() {
  if [ -f "$FAKE_DECOY" ]; then rm -f "$FAKE_DECOY"; sleep 1000 </dev/null >/dev/null 2>&1 &
  else GUARD_INTERVAL_US=50000 "$FAKE_BIN" </dev/null >/dev/null 2>>"$FAKE_LOG" & fi
  echo $! > "$T/pid"
}
stop() { if [ -f "$T/pid" ]; then kill "$(cat "$T/pid")" 2>/dev/null; rm -f "$T/pid"; sleep 0.2; fi; }
# A counter file named for a mode makes that many of the next calls misbehave: kickstart-fail (exit 1), kickstart-nothing (exit 0, restarts nothing),
# kickstart-interrupt (the install is sent TERM), kickstart-kill (the new guard starts and the install is sent KILL), bootstrap-fail (exit 1).
use() { f="$T/$1"; [ -f "$f" ] || return 1; n=$(cat "$f"); [ "$n" -gt 0 ] || return 1; echo $((n - 1)) > "$f"; }
case "$1" in
  print) alive || exit 113; printf 'system/dev.pronto.cue-guard = {\\n\\tstate = running\\n\\tprogram = %s\\n\\tpid = %s\\n}\\n' "$FAKE_BIN" "$(cat "$T/pid")" ;;
  kickstart)
    if use kickstart-fail; then exit 1; fi
    if use kickstart-nothing; then exit 0; fi
    if use kickstart-interrupt; then kill -TERM $PPID; sleep 1; exit 0; fi
    if use kickstart-kill; then stop; start; kill -KILL $PPID; exit 0; fi
    stop; start ;;
  bootstrap) if use bootstrap-fail; then exit 1; fi; start ;;
  bootout) stop ;;
esac
`;

class Machine {
  root = Deno.realPathSync(Deno.makeTempDirSync({ prefix: "guard-root-" }));
  fake = `${this.root}/fake-launchctl`;
  bin = `${this.root}/Library/PrivilegedHelperTools/dev.pronto.cue-guard`;
  plist = `${this.root}/Library/LaunchDaemons/dev.pronto.cue-guard.plist`;
  state = `${this.root}/private/var/db/dev.pronto.cue-guard`;
  log = `${this.root}/var/log/dev.pronto.cue-guard.log`;
  env = {
    GUARD_TEST: this.root, GUARD_LAUNCHCTL: this.fake, GUARD_CFLAGS: `-DFIXTURE -DFIXTURE_NAME="${NAME}"`, GUARD_WAIT: "3", FAKE_T: `${this.root}/fake`, FAKE_BIN: this.bin,
    FAKE_LOG: this.log, FAKE_DECOY: `${this.root}/decoy`, HOME: this.root, GUARD_MEMSIZE_GIB: "128", CUE_MEM_GB: "40", TMPDIR: `${this.root}/tmp`, PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
  };
  constructor() {
    for (const d of ["Library/PrivilegedHelperTools", "Library/LaunchDaemons", "private/var/db", "var/log", "fake", "tmp"]) Deno.mkdirSync(`${this.root}/${d}`, { recursive: true, mode: 0o755 });
    Deno.writeTextFileSync(this.fake, FAKE_LAUNCHCTL, { mode: 0o755 });
    Deno.writeTextFileSync(this.bin, GUARD_OLD, { mode: 0o755 });
    Deno.copyFileSync(`${guardDir}dev.pronto.cue-guard.plist`, this.plist);
    Deno.chmodSync(this.plist, 0o644);
    Deno.chmodSync(this.bin, 0o755);
  }
  guard = (...args: string[]) => sh(`sh '${guardDir}install.sh' ${args.join(" ")}`, this.env);
  launchctl = (...args: string[]) => sh(`'${this.fake}' ${args.join(" ")}`, this.env);
  async pid() { return Number((await this.launchctl("print", "system/dev.pronto.cue-guard")).out.match(/pid = (\d+)/)?.[1] ?? 0); }
  sha = async (f: string) => (await sh(`shasum -a 256 '${f}' | cut -d' ' -f1`)).out.trim();
  async done() { await this.launchctl("bootout", "system/dev.pronto.cue-guard"); await Deno.remove(this.root, { recursive: true }).catch(() => {}); }
}

Deno.test("install keeps the old guard, runs the new one, and says so; install again changes nothing; restore goes back", async () => {
  const m = new Machine();
  try {
    await m.launchctl("bootstrap", "system", m.plist);
    const oldPid = await m.pid(), oldSha = await m.sha(m.bin), oldPlist = await m.sha(m.plist);
    assert.ok(oldPid > 0);
    const r = await m.guard("install");
    assertEquals(r.code, 0, r.out + r.err);
    assertMatch(r.out, /guard: built [0-9a-f]{12}: guard sha256 [0-9a-f]{64}, plist sha256 [0-9a-f]{64}/);
    assertMatch(r.out, /kept the old guard \(sha256 [0-9a-f]{64}\)/);
    assertMatch(r.out, /installed and running as pid \d+/);
    const newPid = await m.pid();
    assert.ok(newPid > 0 && newPid !== oldPid, "launchd runs a new process");
    assertEquals(alive(oldPid), false, "the old process is stopped");
    assert.ok((await m.sha(m.bin)) !== oldSha, "the new binary is in place");
    assertEquals(await m.sha(`${m.state}/previous/guard`), oldSha, "the old binary is kept, byte for byte");
    assertEquals(await m.sha(`${m.state}/previous/plist`), oldPlist);
    assertMatch(await Deno.readTextFile(m.log), new RegExp(`started version=[0-9a-f]{12} pid=${newPid} `), "the running process says its version");
    assertEquals((await m.guard("check")).code, 0, "check: current");
    // Again: nothing to do, and the kept guard is still the first one, not the new one copied over it.
    const again = await m.guard("install");
    assertEquals(again.code, 0, again.out + again.err);
    assertMatch(again.out, /already installed and running/);
    assertEquals(await m.pid(), newPid);
    assertEquals(await m.sha(`${m.state}/previous/guard`), oldSha);
    // And back.
    const back = await m.guard("restore");
    assertEquals(back.code, 0, back.out + back.err);
    assertMatch(back.out, /restored the previous guard/);
    assertEquals(await m.sha(m.bin), oldSha);
    const backPid = await m.pid();
    assert.ok(backPid > 0 && backPid !== newPid);
    assertEquals(alive(newPid), false);
    assertEquals((await m.guard("check")).code, 1, "check: not this checkout's any more");
  } finally { await m.done(); }
});

Deno.test("an install whose new guard does not start puts the old one back and says so", async () => {
  const m = new Machine();
  try {
    await m.launchctl("bootstrap", "system", m.plist);
    const oldSha = await m.sha(m.bin);
    await Deno.writeTextFile(m.env.FAKE_DECOY, "the next start runs a process that never says it started");
    const r = await m.guard("install");
    assertEquals(r.code, 1, r.out + r.err);
    assertMatch(r.err, /the guard that runs is not the new one; putting the old one back/);
    assertMatch(r.err, /the old guard is back \(pid \d+\)/);
    assertEquals(await m.sha(m.bin), oldSha, "the old binary is in place");
    const pid = await m.pid();
    assert.ok(pid > 0 && alive(pid), "the old guard runs");
    assertEquals((await m.guard("check")).code, 1);
  } finally { await m.done(); }
});

Deno.test("a changed plist is loaded again, since launchd reads it only when it loads the job", async () => {
  const m = new Machine();
  try {
    await Deno.writeTextFile(m.plist, (await Deno.readTextFile(m.plist)).replace("<integer>2</integer>", "<integer>5</integer>"));
    await m.launchctl("bootstrap", "system", m.plist);
    const oldPid = await m.pid(), oldPlist = await m.sha(m.plist);
    const r = await m.guard("install");
    assertEquals(r.code, 0, r.out + r.err);
    assert.ok((await m.sha(m.plist)) !== oldPlist, "the plist of this checkout is in place");
    assertEquals(await m.sha(`${m.state}/previous/plist`), oldPlist, "and the old one is kept");
    assert.ok((await m.pid()) !== oldPid);
    assertEquals((await m.guard("restore")).code, 0);
    assertEquals(await m.sha(m.plist), oldPlist, "restore brings the old plist back too");
  } finally { await m.done(); }
});

Deno.test("with no guard installed, install installs and restore has nothing to go back to", async () => {
  const m = new Machine();
  try {
    await Deno.remove(m.bin);
    await Deno.remove(m.plist);
    assertEquals((await m.guard("check")).code, 3, "not installed");
    const r = await m.guard("restore");
    assertEquals(r.code, 1);
    assertMatch(r.err, /nothing to go back to/);
    const i = await m.guard("install");
    assertEquals(i.code, 0, i.out + i.err);
    assertEquals((await m.guard("check")).code, 0);
  } finally { await m.done(); }
});

Deno.test("install refuses what a user could swap: a folder others write to, a link, a setuid file, a plist that runs something else", async () => {
  const cases: [string, (m: Machine) => Promise<void> | void, RegExp][] = [
    ["a group-writable folder above the binary", (m) => Deno.chmodSync(`${m.root}/Library/PrivilegedHelperTools`, 0o775), /can be written by its group or others/],
    ["a world-writable folder above the plist", (m) => Deno.chmodSync(`${m.root}/Library/LaunchDaemons`, 0o757), /can be written by its group or others/],
    ["a world-writable folder above the kept files", (m) => Deno.chmodSync(`${m.root}/private/var/db`, 0o777), /can be written by its group or others/],
    ["a setuid binary", (m) => Deno.chmodSync(m.bin, 0o4755), /not installing over it/],
    ["a binary that is writable by its group", (m) => Deno.chmodSync(m.bin, 0o775), /not installing over it/],
    ["a binary that is a link", async (m) => { await Deno.rename(m.bin, `${m.root}/real`); await Deno.symlink(`${m.root}/real`, m.bin); }, /not installing over it/],
    ["a plist with an environment", async (m) => {
      await Deno.writeTextFile(m.plist, (await Deno.readTextFile(m.plist)).replace("<key>KeepAlive</key>", "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/tmp</string></dict><key>KeepAlive</key>"));
    }, /sets EnvironmentVariables/],
    ["a plist that starts another program", async (m) => {
      await Deno.writeTextFile(m.plist, (await Deno.readTextFile(m.plist)).replace("/Library/PrivilegedHelperTools/dev.pronto.cue-guard</string></array>", "/tmp/evil</string></array>"));
    }, /does not start/],
  ];
  for (const [what, setup, why] of cases) {
    const m = new Machine();
    try {
      await m.launchctl("bootstrap", "system", m.plist);
      await setup(m);
      const before = await m.pid();
      const r = await m.guard("install");
      assertEquals(r.code, 1, `${what}: ${r.out}${r.err}`);
      assertMatch(r.err, why, what);
      assertEquals(await m.pid(), before, `${what}: the running guard is not touched`);
      assertEquals((await Deno.stat(`${m.root}/private/var/db`)).isDirectory, true);
      assertEquals(await Deno.stat(`${m.state}/previous`).then(() => true, () => false), false, `${what}: nothing was kept or changed`);
    } finally { await m.done(); }
  }
});

Deno.test("install refuses a limit that is not above the pool's budget, or whose peak does not fit the Mac, before it asks for anything", async () => {
  const m = new Machine();
  try {
    await m.launchctl("bootstrap", "system", m.plist);
    const before = await m.pid();
    for (const [what, env, why] of [
      ["a pool as large as the limit", { CUE_MEM_GB: String(LIMIT) }, /not above the pool's cue memory budget \(44 GiB/],
      ["a pool larger than the limit, from the file", { CUE_MEM_GB: "", PRONTO_CUE_MEM_FILE: `${m.root}/pool-gb` }, /not above the pool's cue memory budget \(52 GiB/],
      ["a Mac with less memory than the limit leaves room for", { GUARD_MEMSIZE_GIB: "100" }, /over what this Mac has left for cue: 100 GiB RAM less 75 GiB for everything else = 25 GiB/],
    ] as const) {
      await Deno.writeTextFile(`${m.root}/pool-gb`, "52\n");
      const r = await sh(`sh '${guardDir}install.sh' install`, { ...m.env, ...env });
      assertEquals(r.code, 1, `${what}: ${r.out}${r.err}`);
      assertMatch(r.err, why, what);
      assertEquals(await m.pid(), before, `${what}: nothing was touched`);
    }
    const ok = await m.guard("limits");
    assertEquals(ok.code, 0, ok.err);
    assertEquals(ok.out.trim(), `pool budget 40 GiB; guard limit ${LIMIT} GiB; peak at 3.5 GiB/s per cue ${LIMIT + numbers.overshoot} GiB; ceiling ${CEILING} GiB (128 GiB RAM less ${numbers.others})`);
  } finally { await m.done(); }
});

Deno.test("the pool's budget the install checks is the one slot.ts computes, in every way it is set", async () => {
  const { cueMemBudget } = await import(new URL("../slot.ts", import.meta.url).href);
  const m = new Machine();
  try {
    const file = `${m.root}/pool-gb`;
    for (const [env, fileVal, ram, reserve] of [
      ["", undefined, 128, ""], ["", undefined, 128, "24"], ["", undefined, 64, ""], ["", undefined, 192, "9.5"],
      ["30", undefined, 128, ""], ["30", "20", 128, ""], ["", "20", 128, ""], ["", "20.5", 128, "24"],
      ["x", "20", 128, ""], ["0", "20", 128, ""], ["-3", "", 128, ""], ["", "abc", 128, "24"], ["", "", 8, "24"],
    ] as const) {
      if (fileVal === undefined) await Deno.remove(file).catch(() => {}); else await Deno.writeTextFile(file, fileVal + "\n");
      // slot.ts's own function, with the same inputs: what the pool admits against.
      const want = cueMemBudget(env, fileVal === undefined ? undefined : fileVal, ram * 2 ** 30, reserve === "" ? 0 : Number(reserve));
      const r = await sh(`sh '${guardDir}install.sh' limits`, { ...m.env, CUE_MEM_GB: env, PRONTO_CUE_MEM_FILE: file, GUARD_MEMSIZE_GIB: String(ram), CUE_VM_RESERVE_GB: reserve });
      const got = Number(/pool budget ([\d.]+) GiB/.exec(r.out)?.[1] ?? NaN);
      assertEquals(got, want, `${JSON.stringify([env, fileVal, ram, reserve])}: ${r.out}${r.err}`);
    }
  } finally { await m.done(); }
});

Deno.test("the install never runs an installed binary: it reads its version from the file, and a binary it does not know is not run", async () => {
  const m = new Machine();
  try {
    // A stand-in that would leave a mark if it were run with any argument.
    await Deno.writeTextFile(m.bin, `#!/bin/sh\ntouch '${m.root}/was-run'\ncase "$1" in --version) exit 2 ;; esac\nexec sleep 1000\n`, { mode: 0o755 });
    await m.launchctl("bootstrap", "system", m.plist); // the daemon of the fake launchctl is the file itself: that run is the fake's, not the install's
    for (let i = 0; i < 40 && !(await Deno.stat(`${m.root}/was-run`).then(() => true, () => false)); i++) await sleep(50); // the fake's start is in the background
    await Deno.remove(`${m.root}/was-run`).catch(() => {});
    const c = await m.guard("check");
    assertEquals(c.code, 1);
    assertMatch(c.out, /installed an unknown version/);
    assertEquals(await Deno.stat(`${m.root}/was-run`).then(() => true, () => false), false, "check did not run it");
    const i = await m.guard("install");
    assertEquals(i.code, 0, i.out + i.err);
    assertEquals(await Deno.stat(`${m.root}/was-run`).then(() => true, () => false), false, "install did not run it either");
  } finally { await m.done(); }
});

// What an install does when launchd misbehaves: the old guard comes back, it runs, and the exit says it failed.
const installFails = async (mode: string, count: number, prepare?: (m: Machine) => Promise<void>) => {
  const m = new Machine();
  try {
    await prepare?.(m);
    await m.launchctl("bootstrap", "system", m.plist);
    const oldSha = await m.sha(m.bin), oldPlist = await m.sha(m.plist);
    await Deno.writeTextFile(`${m.env.FAKE_T}/${mode}`, `${count}\n`);
    const r = await m.guard("install");
    assert.ok(r.code !== 0, `${mode}: ${r.out}${r.err}`);
    assertEquals(await m.sha(m.bin), oldSha, `${mode}: the old binary is back`);
    assertEquals(await m.sha(m.plist), oldPlist, `${mode}: and the old plist`);
    const pid = await m.pid();
    assert.ok(pid > 0 && alive(pid), `${mode}: a guard runs`);
    assertMatch(r.err, /the old guard is back \(pid \d+\)/, `${mode}: ${r.err}`);
    return r;
  } finally { await m.done(); }
};

Deno.test("a kickstart that fails does not skip the rollback", async () => { await installFails("kickstart-fail", 1); });
Deno.test("a kickstart that does nothing is not taken for a start: the old guard is put back", async () => { await installFails("kickstart-nothing", 1); });
Deno.test("a changed plist whose bootstrap fails ten times leaves no guard running only until the old one is put back", async () => {
  await installFails("bootstrap-fail", 10, async (m) => {
    await Deno.writeTextFile(m.plist, (await Deno.readTextFile(m.plist)).replace("<integer>2</integer>", "<integer>5</integer>"));
  });
});
Deno.test("an install told to stop after the swap puts the old guard back", async () => {
  const r = await installFails("kickstart-interrupt", 1);
  assertMatch(r.err, /the install stopped before the new guard was checked/);
});

Deno.test("an install killed after the swap leaves the old guard kept: the next install can finish, or fail back to it", async () => {
  for (const next of ["finishes", "fails"] as const) {
    const m = new Machine();
    try {
      await m.launchctl("bootstrap", "system", m.plist);
      const oldSha = await m.sha(m.bin);
      await Deno.writeTextFile(`${m.env.FAKE_T}/kickstart-kill`, "1\n");
      const killed = await m.guard("install");
      assert.ok(killed.code !== 0, killed.out + killed.err);
      assert.ok((await m.sha(m.bin)) !== oldSha, "the new binary was in place when it died");
      assertEquals(await m.sha(`${m.state}/previous/guard`), oldSha, "and the old one was kept");
      if (next === "finishes") {
        const again = await m.guard("install");
        assertEquals(again.code, 0, again.out + again.err);
        assertEquals(await m.sha(`${m.state}/previous/guard`), oldSha, "the kept guard is still the first, not the new one over it");
      } else {
        await m.launchctl("bootout", "system/dev.pronto.cue-guard"); // the new guard that was running is not, so there is something to do
        await Deno.writeTextFile(m.env.FAKE_DECOY, "the next start never says it started");
        const again = await m.guard("install");
        assertEquals(again.code, 1, again.out + again.err);
        assertMatch(again.err, /the old guard is back/, "it goes back to the kept guard, not to no guard");
        assertEquals(await m.sha(m.bin), oldSha);
        const pid = await m.pid();
        assert.ok(pid > 0 && alive(pid), "a guard runs");
      }
    } finally { await m.done(); }
  }
});

Deno.test("a restore whose restart does nothing does not report the unchanged guard as the restored one", async () => {
  const m = new Machine();
  try {
    await m.launchctl("bootstrap", "system", m.plist);
    assertEquals((await m.guard("install")).code, 0);
    const before = await m.pid();
    await Deno.writeTextFile(`${m.env.FAKE_T}/kickstart-nothing`, "1\n");
    const r = await m.guard("restore");
    assertEquals(r.code, 1, r.out + r.err);
    assertEquals(r.out.includes("restored the previous guard"), false, r.out);
    assertEquals(await m.pid(), before, "nothing was restarted, and it is not called a restore");
  } finally { await m.done(); }
});

Deno.test("check finds a guard's own start line however many stops came after it", async () => {
  const m = new Machine();
  try {
    await m.launchctl("bootstrap", "system", m.plist);
    assertEquals((await m.guard("install")).code, 0);
    const more = Array.from({ length: 120 }, (_, i) => `2027-01-15T09:30:00-0300 t=1799000000 stopped pid=${1000 + i} reason=memory count=2 totalGiB=45.0 limitGiB=44.0 workerGiB=3.0 ppid=1 anc= cwd="" cmd=""`).join("\n");
    await Deno.writeTextFile(m.log, (await Deno.readTextFile(m.log)) + more + "\n");
    assertEquals((await m.guard("check")).code, 0);
  } finally { await m.done(); }
});
