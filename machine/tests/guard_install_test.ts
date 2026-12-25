// The cue guard's install, restore and check (../guard/install.sh), in a folder that stands for the machine's root, with a launchctl that runs the
// built guard as an ordinary process, one per label. The guard is one of two launchd labels; a new one starts beside the old and the old stops only when the
// new has proved itself, so the tests ask, after every failure and every signal, whether a guard is running.
import { strict as assert } from "node:assert";

const assertEquals = (a: unknown, b: unknown, why?: string) => assert.deepStrictEqual(a, b, why);
const assertMatch = (s: string, re: RegExp, why?: string) => assert.match(s, re, why);

const guardDir = new URL("../guard/", import.meta.url).pathname;
const text = (b: Uint8Array) => new TextDecoder().decode(b);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const sh = async (script: string, env: Record<string, string> = {}) => {
  const o = await new Deno.Command("sh", { args: ["-c", script], env, stdin: "null", stdout: "piped", stderr: "piped" }).output();
  return { code: o.code, out: text(o.stdout), err: text(o.stderr) };
};
const NAME = `cue-t-${crypto.randomUUID().slice(0, 6)}`; // its own stand-in name: two runs on one Mac never stop each other's
const numbers = Object.fromEntries((await Deno.readTextFile(`${guardDir}limits`)).split("\n").flatMap((l) => /^[a-z]+=\d+$/.test(l) ? [l.split("=")] : []).map(([k, v]) => [k, Number(v)]));
const LIMIT = numbers.limit, CEILING = 128 - numbers.others;
const alive = (pid: number) => { try { Deno.kill(pid, "SIGCONT"); return true; } catch { return false; } };
const exists = (p: string) => Deno.stat(p).then(() => true, () => false);

const L0 = "dev.pronto.cue-guard", L1 = "dev.pronto.cue-guard.b";
// A stand-in guard lives while the process of the test does: a test run that is interrupted or killed leaves nothing behind (GUARD_TEST_PID, whatever the runner does on INT).
const STAND_IN = 'while kill -0 "$GUARD_TEST_PID" 2>/dev/null; do sleep 1; done\n';
const GUARD_OLD = `#!/bin/sh
case "$1" in --version) exit 2 ;; esac
${STAND_IN}`;
// launchctl as the install uses it, over one process of the test per label. A counter file in FAKE_T named for a mode makes that many of the next
// calls misbehave: bootstrap-fail (exit 1), decoy (the job runs a process that never says it started), die-soon (it dies after a second).
const FAKE_LAUNCHCTL = `#!/bin/sh
T=$FAKE_T
alive() { [ -f "$T/$1.pid" ] && ps -p "$(cat "$T/$1.pid")" >/dev/null 2>&1; }
use() { f="$T/$1"; [ -f "$f" ] || return 1; n=$(cat "$f"); [ "$n" -gt 0 ] || return 1; echo $((n - 1)) > "$f"; }
case "$1" in
  print)
    [ -f "$T/print-error" ] && exit 1
    l=\${2#system/}
    if [ -f "$T/$l.idle" ]; then printf 'system/%s = {\\n\\tstate = not running\\n}\\n' "$l"; exit 0; fi
    if [ -f "$T/$l.other" ]; then printf 'system/%s = {\\n\\tstate = running\\n\\tprogram = /bin/sleep\\n\\tpid = %s\\n}\\n' "$l" "$$"; exit 0; fi
    alive "$l" || exit 113
    printf 'system/%s = {\\n\\tstate = running\\n\\tprogram = %s\\n\\tpid = %s\\n}\\n' "$l" "$(cat "$T/$l.prog")" "$(cat "$T/$l.pid")" ;;
  bootstrap)
    l=$(plutil -extract Label raw -- "$3"); prog=$FAKE_ROOT$(plutil -extract ProgramArguments.0 raw -- "$3")
    if use bootstrap-fail; then exit 1; fi
    alive "$l" && exit 1
    if use decoy; then ( while kill -0 "$GUARD_TEST_PID" 2>/dev/null; do sleep 1; done ) </dev/null >/dev/null 2>&1 &
    elif use die-soon; then ( sleep 1 ) </dev/null >/dev/null 2>&1 &
    else GUARD_INTERVAL_US=50000 "$prog" </dev/null >/dev/null 2>>"$FAKE_LOG" & fi
    echo $! > "$T/$l.pid"; echo "$prog" > "$T/$l.prog" ;;
  bootout)
    l=\${2#system/}
    if use bootout-fail; then exit 1; fi
    rm -f "$T/$l.idle" "$T/$l.other"
    if [ -f "$T/$l.pid" ]; then
      p=$(cat "$T/$l.pid")
      # Only a process of this machine: a pid file outlives a process that ended by itself, and the pid may be someone else's now.
      if [ "$p" -gt 1 ] 2>/dev/null; then case "$(ps -o args= -p "$p" 2>/dev/null)" in *"$FAKE_ROOT"*) kill "$p" 2>/dev/null ;; esac; fi
      rm -f "$T/$l.pid"; sleep 0.2
    fi ;;
esac
`;

const machines = new Set<Machine>();
// Whatever ends this run (its end, INT, TERM), the guards the fake launchctl started in the background end with it, found by their pid files.
// A pid is killed only if it is above 1 and its command line is of this machine (its folder is in it): a pid file outlives a process that ended by itself.
// The runner itself exits on INT and is killed with KILL before any of this runs: the stand-ins end by GUARD_TEST_PID then (see STAND_IN, guard.c).
const cleanup = () => {
  for (const m of machines) {
    try {
      for (const e of Deno.readDirSync(`${m.root}/fake`)) {
        if (!e.name.endsWith(".pid")) continue;
        const pid = Number(Deno.readTextFileSync(`${m.root}/fake/${e.name}`).trim());
        if (!(pid > 1)) continue;
        const args = new TextDecoder().decode(new Deno.Command("ps", { args: ["-o", "args=", "-p", String(pid)], stdout: "piped", stderr: "null" }).outputSync().stdout);
        if (args.includes(m.root)) { try { Deno.kill(pid, "SIGKILL"); } catch { /* gone */ } }
      }
    } catch { /* none */ }
    try { Deno.removeSync(m.root, { recursive: true }); } catch { /* gone */ }
  }
};
addEventListener("unload", cleanup);
// TERM: clean up, then end as TERM ends a process (the listener is removed and the signal sent again), since Deno refuses Deno.exit inside a test.
{ const h = () => { Deno.removeSignalListener("SIGTERM", h); cleanup(); Deno.kill(Deno.pid, "SIGTERM"); }; Deno.addSignalListener("SIGTERM", h); }

class Machine {
  root = Deno.realPathSync(Deno.makeTempDirSync({ prefix: "guard-root-" }));
  fake = `${this.root}/fake-launchctl`;
  state = `${this.root}/private/var/db/dev.pronto.cue-guard`;
  log = `${this.root}/var/log/dev.pronto.cue-guard.log`;
  bin = (l = L0) => `${this.root}/Library/PrivilegedHelperTools/${l}`;
  plist = (l = L0) => `${this.root}/Library/LaunchDaemons/${l}.plist`;
  env: Record<string, string> = {
    GUARD_TEST: this.root, GUARD_LAUNCHCTL: this.fake, GUARD_FIXTURE_NAME: NAME, GUARD_TEST_PID: String(Deno.pid), GUARD_WAIT: "3", GUARD_STABLE: "1",
    FAKE_T: `${this.root}/fake`, FAKE_ROOT: this.root, FAKE_LOG: this.log, HOME: this.root, GUARD_MEMSIZE_GIB: "128", CUE_MEM_GB: "40",
    TMPDIR: `${this.root}/tmp`, PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
  };
  constructor() {
    machines.add(this);
    for (const d of ["Library/PrivilegedHelperTools", "Library/LaunchDaemons", "private/var/db", "var/log", "fake", "tmp", "hook"]) Deno.mkdirSync(`${this.root}/${d}`, { recursive: true, mode: 0o755 });
    Deno.writeTextFileSync(this.fake, FAKE_LAUNCHCTL, { mode: 0o755 });
    Deno.writeTextFileSync(this.bin(), GUARD_OLD, { mode: 0o755 });
    Deno.copyFileSync(`${guardDir}dev.pronto.cue-guard.plist`, this.plist());
    Deno.chmodSync(this.plist(), 0o644);
    Deno.chmodSync(this.bin(), 0o755);
  }
  /** The old guard, running as the first guard is. */
  async start() {
    await this.launchctl("bootstrap", "system", this.plist());
    // The stand-in must be alive before a case goes on: under load a freshly written script has failed to start (its stderr is in the fake's log),
    // and a case that then ran against "no guard" passed or failed for a reason that was not its own.
    for (let i = 0; i < 50; i++) { if ((await this.pid()) > 0 && alive(await this.pid())) return; await sleep(100); }
    throw new Error(`the stand-in guard did not start: ${await Deno.readTextFile(this.log).catch(() => "(no log)")}`);
  }
  guard = (...args: string[]) => sh(`sh '${guardDir}install.sh' ${args.join(" ")}`, this.env);
  launchctl = (...args: string[]) => sh(`'${this.fake}' ${args.join(" ")}`, this.env);
  async pid(l = L0) { return Number((await this.launchctl("print", `system/${l}`)).out.match(/pid = (\d+)/)?.[1] ?? 0); }
  /** The labels with a live guard. */
  async running() { const r: string[] = []; for (const l of [L0, L1]) { const p = await this.pid(l); if (p > 0 && alive(p)) r.push(l); } return r; }
  sha = async (f: string) => (await sh(`shasum -a 256 '${f}' | cut -d' ' -f1`)).out.trim();
  hook = (step: string, ...sigs: string[]) => Deno.writeTextFile(`${this.root}/hook/${step}`, sigs.join(" "));
  fail = (mode: string, n = 1) => Deno.writeTextFile(`${this.root}/fake/${mode}`, `${n}\n`);
  async current() { return (await Deno.readTextFile(`${this.state}/current`).catch(() => "")).trim(); }
  async done() { for (const l of [L0, L1]) await this.launchctl("bootout", `system/${l}`); await Deno.remove(this.root, { recursive: true }).catch(() => {}); machines.delete(this); }
}

// What must hold when an install or a restore ends, however: a guard runs, if one ran before; no label other than the running ones is left.
const settled = async (m: Machine, why: string) => {
  const r = await m.running();
  assert.ok(r.length >= 1, `${why}: no guard runs`);
  return r;
};
const converges = async (m: Machine, why: string) => {
  const again = await m.guard("install");
  assertEquals(again.code, 0, `${why}: ${again.out}${again.err}`);
  const r = await m.running();
  assertEquals(r.length, 1, `${why}: exactly one guard runs: ${r}`);
  assertEquals((await m.guard("check")).code, 0, `${why}: check`);
  // A guard that proved itself but was killed before it was recorded counts as current while it is the first guard's label and runs.
  const named = await m.current();
  if (named !== "" || r[0] !== L0) assertEquals(named, r[0], why);
  return r[0];
};

Deno.test("install starts the new guard beside the old, stops the old when the new has proved itself, keeps it; again changes nothing; restore swaps back", async () => {
  const m = new Machine();
  try {
    await m.start();
    const oldPid = await m.pid(), oldSha = await m.sha(m.bin());
    const r = await m.guard("install");
    assertEquals(r.code, 0, r.out + r.err);
    assertMatch(r.out, /guard: install [0-9a-f]{12} as dev\.pronto\.cue-guard\.b: guard sha256 [0-9a-f]{64}, plist sha256 [0-9a-f]{64}/);
    assertEquals(await m.running(), [L1], "the new guard runs under the other label");
    assertEquals(alive(oldPid), false, "the old process is stopped");
    assertEquals(await exists(m.bin(L0)) || await exists(m.plist(L0)), false, "its files are removed");
    assertEquals(await m.current(), L1);
    assertEquals(await m.sha(`${m.state}/previous/guard`), oldSha, "the old binary is kept, byte for byte");
    assertMatch(await Deno.readTextFile(m.log), new RegExp(`started version=[0-9a-f]{12} pid=${await m.pid(L1)} `));
    assertEquals((await m.guard("check")).code, 0);
    const newSha = await m.sha(m.bin(L1)), newPid = await m.pid(L1);
    const again = await m.guard("install");
    assertEquals(again.code, 0, again.out + again.err);
    assertMatch(again.out, /already installed and running/);
    assertEquals(await m.pid(L1), newPid);
    assertEquals(await m.sha(`${m.state}/previous/guard`), oldSha, "the kept guard is still the first");
    const back = await m.guard("restore");
    assertEquals(back.code, 0, back.out + back.err);
    assertEquals(await m.running(), [L0], "the kept guard runs, under the other label again");
    assertEquals(await m.sha(m.bin(L0)), oldSha);
    assertEquals(await m.current(), L0);
    assertEquals(alive(newPid), false);
    assertEquals(await m.sha(`${m.state}/previous/guard`), newSha, "and the guard it replaced is kept in turn");
    assertEquals((await m.guard("check")).code, 1, "not this checkout's any more");
  } finally { await m.done(); }
});

Deno.test("two guards side by side while one proves itself: both run, and both write to the one log", async () => {
  const m = new Machine();
  try {
    await m.start();
    await m.hook("proved", "pause:4"); // hold the install after the new guard has proved itself, to look at both
    const run = m.guard("install");
    let both: string[] = [];
    for (let i = 0; i < 100 && both.length < 2; i++) { await sleep(100); both = await m.running(); }
    assertEquals(both.sort(), [L0, L1].sort(), "both run at once");
    let said = false;
    for (let i = 0; i < 60 && !said; i++) { said = /started version=[0-9a-f]{12} pid=\d+ /.test(await Deno.readTextFile(m.log).catch(() => "")); if (!said) await sleep(100); }
    assert.ok(said, "the new guard has written its start line to the log it shares");
    assertEquals((await run).code, 0);
    assertEquals(await m.running(), [L1], "and when the install ends, only the new one runs");
  } finally { await m.done(); }
});

Deno.test("a new guard that does not prove itself comes out and the old one is never stopped: bootstrap fails, never starts, dies after a second", async () => {
  for (const [what, setup, wait] of [
    ["bootstrap fails ten times", (m: Machine) => m.fail("bootstrap-fail", 10), "1"],
    ["it runs and never says it started", (m: Machine) => m.fail("decoy"), "1"],
    ["it dies after a second, the throttle's time away from a restart", (m: Machine) => m.fail("die-soon"), "3"],
  ] as const) {
    const m = new Machine();
    try {
      await m.start();
      const oldPid = await m.pid(), oldSha = await m.sha(m.bin());
      await setup(m);
      const r = await sh(`sh '${guardDir}install.sh' install`, { ...m.env, GUARD_STABLE: wait });
      assertEquals(r.code, 1, `${what}: ${r.out}${r.err}`);
      assertEquals(await m.pid(), oldPid, `${what}: the same old process, never stopped`);
      assertEquals(await m.sha(m.bin()), oldSha);
      assertEquals(await exists(m.bin(L1)) || await exists(m.plist(L1)), false, `${what}: the new files are removed`);
      assertEquals(await m.current(), "", `${what}: nothing recorded`);
      assertMatch(r.err, /the old one \(dev\.pronto\.cue-guard\) keeps running/, what);
      assertEquals((r.err.match(/the new guard is removed/g) ?? []).length, 1, `${what}: the rollback runs and says so once: ${r.err}`);
    } finally { await m.done(); }
  }
});

Deno.test("with no guard before it, a failed install leaves nothing: no files, nothing started; a good one installs", async () => {
  const m = new Machine();
  try {
    await Deno.remove(m.bin()); await Deno.remove(m.plist());
    assertEquals((await m.guard("check")).code, 3);
    await m.fail("decoy");
    const r = await m.guard("install");
    assertEquals(r.code, 1, r.out + r.err);
    assertEquals(await exists(m.bin(L0)) || await exists(m.plist(L0)) || await exists(m.bin(L1)), false, "no file left");
    assertEquals((await m.running()).length, 0, "nothing was started in place of what was not there");
    assertMatch(r.err, /nothing was installed before it/);
    const restore = await m.guard("restore");
    assertEquals(restore.code, 1);
    assertMatch(restore.err, /nothing to go back to/);
    const ok = await m.guard("install");
    assertEquals(ok.code, 0, ok.out + ok.err);
    assertEquals(await m.running(), [L0]);
    assertEquals((await m.guard("check")).code, 0);
  } finally { await m.done(); }
});

// A signal, or a kill, at each step of an install: a guard runs right after it, and the next install brings it to one current guard.
const STEPS = ["settled", "put-bin", "put-plist", "bootstrap", "proved", "previous", "recorded", "current", "retire-old"];
const PROMOTING = ["previous", "recorded", "current", "retire-old"];
Deno.test("a TERM or a KILL at any step of an install leaves a guard running, and the next install finishes", async () => {
  for (const step of STEPS) {
    for (const sig of ["TERM", "KILL"]) {
      const m = new Machine();
      try {
        await m.start();
        const oldSha = await m.sha(m.bin());
        await m.hook(step, sig);
        const r = await m.guard("install");
        // From the staging of the old guard on, a TERM waits: the install finishes (exit 0); a KILL cannot be caught.
        const ignoresTerm = sig === "TERM" && PROMOTING.includes(step);
        if (ignoresTerm) assertEquals(r.code, 0, `${step} ${sig}: ${r.out}${r.err}`); else assert.ok(r.code !== 0, `${step} ${sig}: ${r.out}${r.err}`);
        await settled(m, `${step} ${sig}`);
        if (["settled", "put-bin", "put-plist", "bootstrap", "proved"].includes(step) && sig === "TERM") {
          assertEquals(await m.current(), "", `${step} TERM: the old guard is still the current one`);
          assertEquals(await exists(m.bin(L1)), false, `${step} TERM: the new files are taken out`);
          assertEquals(await m.sha(m.bin()), oldSha);
        }
        await converges(m, `${step} ${sig}`);
        assertEquals(await m.sha(`${m.state}/previous/guard`), oldSha, `${step} ${sig}: the first guard is the one kept`);
      } finally { await m.done(); }
    }
  }
});

Deno.test("a second signal during the rollback does not cut it short", async () => {
  const m = new Machine();
  try {
    await m.start();
    const oldPid = await m.pid();
    await m.hook("proved", "TERM");
    await m.hook("rollback", "TERM", "INT", "HUP");
    const r = await m.guard("install");
    assert.ok(r.code !== 0, r.out + r.err);
    assertEquals(await m.pid(), oldPid, "the old guard was never stopped");
    assertEquals(await exists(m.bin(L1)) || await exists(m.plist(L1)) || (await m.pid(L1)) > 0, false, "and the new one is out, whole");
  } finally { await m.done(); }
});

Deno.test("a restore: signals at its steps leave a guard running; a kept guard that does not start does not replace the running one", async () => {
  for (const step of ["settled", "put-plist", "bootstrap", "proved", "previous", "recorded", "current", "retire-old"]) {
    for (const sig of ["TERM", "KILL"]) {
      const m = new Machine();
      try {
        await m.start();
        assertEquals((await m.guard("install")).code, 0);
        const newPid = await m.pid(L1);
        const kept = await m.sha(`${m.state}/previous/guard`);
        await m.hook(step, sig);
        const r = await m.guard("restore");
        if (sig === "TERM" && PROMOTING.includes(step)) assertEquals(r.code, 0, `${step} ${sig}: ${r.out}${r.err}`); else assert.ok(r.code !== 0, `${step} ${sig}: ${r.out}${r.err}`);
        await settled(m, `restore ${step} ${sig}`);
        // The guard being restored is replaced in previous/ only once the new current is recorded: before that, an interrupted restore has not lost it.
        if (["settled", "put-plist", "bootstrap", "proved"].includes(step) || (step === "previous" && sig === "KILL")) assertEquals(await m.sha(`${m.state}/previous/guard`), kept, `restore ${step} ${sig}: the kept guard is still there`);
        if (["settled", "put-plist", "bootstrap", "proved"].includes(step) && sig === "TERM") {
          assertEquals(await m.pid(L1), newPid, `${step}: the guard that ran before is the same process`);
          assertEquals(await m.current(), L1);
        }
        const again = await m.guard("restore");
        assertEquals(again.code, 0, `${step} ${sig}: ${again.out}${again.err}`);
        assertEquals((await m.running()).length, 1, `${step} ${sig}`);
      } finally { await m.done(); }
    }
  }
  const dies = new Machine();
  try {
    await dies.start();
    assertEquals((await dies.guard("install")).code, 0);
    const newPid = await dies.pid(L1), keptSha = await dies.sha(`${dies.state}/previous/guard`);
    await dies.fail("die-soon");
    const r = await sh(`sh '${guardDir}install.sh' restore`, { ...dies.env, GUARD_STABLE: "3" });
    assertEquals(r.code, 1, r.out + r.err);
    assertEquals(await dies.pid(L1), newPid, "the running guard was not stopped for a kept one that dies");
    assertEquals(await dies.current(), L1);
    assertEquals(await dies.sha(`${dies.state}/previous/guard`), keptSha, "and what is kept is unchanged");
  } finally { await dies.done(); }
  const silent = new Machine();
  try {
    await silent.start();
    assertEquals((await silent.guard("install")).code, 0);
    const newPid = await silent.pid(L1);
    // The kept guard says it is a version, then never says it started: the restore holds it to its version.
    await Deno.writeTextFile(`${silent.state}/previous/guard`, `#!/bin/sh\n# cue-guard-version=abcdefabcdef\n${STAND_IN}`, { mode: 0o755 });
    const r = await silent.guard("restore");
    assertEquals(r.code, 1, r.out + r.err);
    assertEquals(await silent.pid(L1), newPid, "the running guard stays");
    assertEquals(await exists(silent.bin(L0)), false);
  } finally { await silent.done(); }
});

Deno.test("what is checked is what is installed: a source or a copy that changes after its digest was printed is refused", async () => {
  for (const [hook, why] of [["settled", /is not what was checked/], ["copy", /the copy of .* is not sha256/]] as const) {
    const m = new Machine();
    try {
      await m.start();
      const oldPid = await m.pid();
      await m.hook(hook, hook === "settled" ? "append-src" : "append-copy");
      const r = await m.guard("install");
      assertEquals(r.code, 1, r.out + r.err);
      assertMatch(r.err, why);
      assertEquals(await m.pid(), oldPid);
      assertEquals(await exists(m.bin(L1)), false, "nothing of the new guard is in place");
    } finally { await m.done(); }
  }
});

Deno.test("restore refuses a kept guard or plist that is not as root-owned as it must be, and touches nothing", async () => {
  for (const [what, change, why] of [
    ["a kept binary others can write", (m: Machine) => Deno.chmod(`${m.state}/previous/guard`, 0o775), /not installing over it/],
    ["a kept binary that is a link", async (m: Machine) => { await Deno.rename(`${m.state}/previous/guard`, `${m.root}/real`); await Deno.symlink(`${m.root}/real`, `${m.state}/previous/guard`); }, /not installing over it/],
    ["a kept plist with an environment", async (m: Machine) => {
      const p = `${m.state}/previous/plist`;
      await Deno.writeTextFile(p, (await Deno.readTextFile(p)).replace("<key>KeepAlive</key>", "<key>EnvironmentVariables</key><dict><key>A</key><string>b</string></dict><key>KeepAlive</key>"));
    }, /sets EnvironmentVariables/],
    ["a kept folder others can write", (m: Machine) => Deno.chmod(`${m.state}/previous`, 0o777), /not installing over it|can be written/],
  ] as const) {
    const m = new Machine();
    try {
      await m.start();
      assertEquals((await m.guard("install")).code, 0);
      const pid = await m.pid(L1);
      await change(m);
      const r = await m.guard("restore");
      assertEquals(r.code, 1, `${what}: ${r.out}${r.err}`);
      assertMatch(r.err, why, what);
      assertEquals(await m.pid(L1), pid, `${what}: the running guard is not touched`);
      assertEquals(await exists(m.bin(L0)), false);
    } finally { await m.done(); }
  }
});

Deno.test("install refuses what a user could swap, before it changes anything", async () => {
  const cases: [string, (m: Machine) => Promise<void> | void, RegExp][] = [
    ["a group-writable folder above the binary", (m) => Deno.chmodSync(`${m.root}/Library/PrivilegedHelperTools`, 0o775), /can be written by its group or others/],
    ["a world-writable folder above the plist", (m) => Deno.chmodSync(`${m.root}/Library/LaunchDaemons`, 0o757), /can be written by its group or others/],
    ["a world-writable folder above the kept files", (m) => Deno.chmodSync(`${m.root}/private/var/db`, 0o777), /can be written by its group or others/],
    ["a setuid binary", (m) => Deno.chmodSync(m.bin(), 0o4755), /not installing over it/],
    ["a binary that is writable by its group", (m) => Deno.chmodSync(m.bin(), 0o775), /not installing over it/],
    ["a binary that is a link", async (m) => { await Deno.rename(m.bin(), `${m.root}/real`); await Deno.symlink(`${m.root}/real`, m.bin()); }, /not installing over it/],
    ["a plist with an environment", async (m) => {
      await Deno.writeTextFile(m.plist(), (await Deno.readTextFile(m.plist())).replace("<key>KeepAlive</key>", "<key>EnvironmentVariables</key><dict><key>PATH</key><string>/tmp</string></dict><key>KeepAlive</key>"));
    }, /sets EnvironmentVariables/],
    ["a plist that starts another program", async (m) => {
      await Deno.writeTextFile(m.plist(), (await Deno.readTextFile(m.plist())).replace("/Library/PrivilegedHelperTools/dev.pronto.cue-guard</string></array>", "/tmp/evil</string></array>"));
    }, /does not start/],
  ];
  for (const [what, setup, why] of cases) {
    const m = new Machine();
    try {
      await m.start();
      await setup(m);
      const before = await m.pid();
      // The case is about a guard that RUNS: one that is gone is debris, which an install clears (see the test on a link); fail here, at the cause.
      assert.ok(before > 0 && alive(before), `${what}: the stand-in guard is not running before the install, so the case would test something else`);
      const r = await m.guard("install");
      assertEquals(r.code, 1, `${what}: ${r.out}${r.err}`);
      assertMatch(r.err, why, what);
      assertEquals(await m.pid(), before, `${what}: the running guard is not touched`);
      assertEquals(await exists(m.bin(L1)), false, `${what}: nothing was put in place`);
    } finally { await m.done(); }
  }
});

Deno.test("install refuses a limit that is not above the pool's budget, or whose peak does not fit the Mac, before it asks for anything", async () => {
  const m = new Machine();
  try {
    await m.start();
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
    await Deno.writeTextFile(m.bin(), `#!/bin/sh\ntouch '${m.root}/was-run'\ncase "$1" in --version) exit 2 ;; esac\n${STAND_IN}`, { mode: 0o755 });
    await m.start(); // the fake launchctl runs the file itself: that run is the fake's, not the install's
    for (let i = 0; i < 40 && !(await exists(`${m.root}/was-run`)); i++) await sleep(50);
    await Deno.remove(`${m.root}/was-run`).catch(() => {});
    const c = await m.guard("check");
    assertEquals(c.code, 1);
    assertMatch(c.out, /installed an unknown version/);
    assertEquals(await exists(`${m.root}/was-run`), false, "check did not run it");
    const i = await m.guard("install");
    assertEquals(i.code, 0, i.out + i.err);
    assertEquals(await exists(`${m.root}/was-run`), false, "install did not run it either");
  } finally { await m.done(); }
});

Deno.test("check finds a guard's own start line however many stops came after it, and says when an install left a label behind", async () => {
  const m = new Machine();
  try {
    await m.start();
    assertEquals((await m.guard("install")).code, 0);
    const more = Array.from({ length: 120 }, (_, i) => `2027-01-15T09:30:00-0300 t=1799000000 stopped pid=${1000 + i} reason=memory count=2 totalGiB=45.0 limitGiB=44.0 workerGiB=3.0 ppid=1 anc= cwd="" cmd=""`).join("\n");
    await Deno.writeTextFile(m.log, (await Deno.readTextFile(m.log)) + more + "\n");
    assertEquals((await m.guard("check")).code, 0);
    await m.launchctl("bootstrap", "system", m.plist(L1)); // already loaded: refused, as launchd does
    await Deno.copyFile(m.plist(L1), m.plist(L0)); // a plist left behind under the other label
    const left = await m.guard("check");
    assertEquals(left.code, 1);
    assertMatch(left.out, /left over by an install that did not finish/);
  } finally { await m.done(); }
});

Deno.test("a second install or restore while one runs is refused before it changes anything, and the first one finishes", async () => {
  for (const second of ["install", "restore"]) {
    const m = new Machine();
    try {
      await m.start();
      await m.hook("settled", "pause:4"); // the first holds at its start, the second comes in
      const first = m.guard("install");
      await sleep(1500);
      const r = await m.guard(second);
      assertEquals(r.code, 1, `${second}: ${r.out}${r.err}`);
      assertMatch(r.err, /another install or restore is running/, `${second}: ${r.out}${r.err}`);
      const done = await first;
      assertEquals(done.code, 0, `${second}: ${done.out}${done.err}`);
      assertEquals(await m.running(), [L1], `${second}: the guard the first proved is the one that runs, not rolled back by the second`);
      assertEquals((await m.guard("check")).code, 0);
    } finally { await m.done(); }
  }
});

Deno.test("on a Mac with no guard, a KILL after the binary is placed and before the plist leaves debris the next install removes", async () => {
  const m = new Machine();
  try {
    await Deno.remove(m.bin()); await Deno.remove(m.plist());
    await m.hook("put-bin", "KILL");
    assert.ok((await m.guard("install")).code !== 0);
    assert.ok(await exists(m.bin(L0)) && !(await exists(m.plist(L0))), "a binary without a plist");
    const r = await m.guard("install");
    assertEquals(r.code, 0, r.out + r.err);
    assertEquals((await m.guard("check")).code, 0);
    assertEquals((await m.running()).length, 1);
  } finally { await m.done(); }
});

// Two installs started at different moments, one after the other's start: whoever is refused or finishes, a guard runs and the end is one current guard.
Deno.test("two installs started at several offsets never leave the Mac without a guard", async () => {
  for (const offset of [0, 0.3, 1, 2, 3.5, 5, 8]) {
    const m = new Machine();
    try {
      await m.start();
      const a = m.guard("install");
      await sleep(offset * 1000);
      const b = m.guard("install");
      const [ra, rb] = [await a, await b];
      const msg = `offset ${offset}: A ${ra.code} ${ra.err} | B ${rb.code} ${rb.err}`;
      assert.ok([ra.code, rb.code].includes(0), msg);
      assert.ok((await m.running()).length >= 1, msg);
      const end = await m.guard("install");
      assertEquals(end.code, 0, msg + end.err);
      assertEquals((await m.running()).length, 1, msg);
      assertEquals((await m.guard("check")).code, 0, msg);
    } finally { await m.done(); }
  }
});

Deno.test("with no guard before it, a KILL at any step leaves nothing that blocks the next install", async () => {
  for (const step of ["settled", "put-bin", "put-plist", "bootstrap", "proved", "previous", "recorded", "current"]) {
    const m = new Machine();
    try {
      await Deno.remove(m.bin()); await Deno.remove(m.plist());
      await m.hook(step, "KILL");
      assert.ok((await m.guard("install")).code !== 0, step);
      await converges(m, `no guard, KILL at ${step}`);
    } finally { await m.done(); }
  }
  // A current that names a label with no files and no job is no guard.
  const m = new Machine();
  try {
    await Deno.remove(m.bin()); await Deno.remove(m.plist());
    await sh(`printf '%s\\n' '${L1}' > '${m.state}/current'; chmod 644 '${m.state}/current'`);
    const r = await m.guard("install");
    assertEquals(r.code, 0, r.out + r.err);
    assertEquals(await m.running(), [L0]);
  } finally { await m.done(); }
});

Deno.test("a changed plist is installed, and a stale one is reported", async () => {
  const m = new Machine();
  try {
    await m.start();
    assertEquals((await m.guard("install")).code, 0);
    const p = m.plist(L1);
    await Deno.writeTextFile(p, (await Deno.readTextFile(p)).replace(/(ThrottleInterval<\/key>\s*<integer>)2/, "$15"));
    assert.ok((await Deno.readTextFile(p)).includes(">5<"), "the plist was changed");
    const c = await m.guard("check");
    assertEquals(c.code, 1, c.out);
    assertMatch(c.out, /the plist installed under .* is not the one this checkout builds/);
    const r = await m.guard("install");
    assertEquals(r.code, 0, r.out + r.err);
    assert.ok(!r.out.includes("already installed"), r.out);
    assertEquals(await m.running(), [L0], "installed beside it under the other label");
    assertEquals((await m.guard("check")).code, 0);
  } finally { await m.done(); }
});

Deno.test("the current guard does not run: nothing is touched, whatever runs beside it", async () => {
  const m = new Machine();
  try {
    await m.start();
    assertEquals((await m.guard("install")).code, 0);
    await m.launchctl("bootout", `system/${L1}`); // the current guard dies
    await Deno.copyFile(`${m.state}/previous/guard`, m.bin(L0)); await Deno.chmod(m.bin(L0), 0o755);
    await Deno.copyFile(`${m.state}/previous/plist`, m.plist(L0)); await Deno.chmod(m.plist(L0), 0o644);
    await m.start(); // and an older guard runs under the other label
    const pid = await m.pid(L0), sha = await m.sha(m.bin(L0));
    const r = await m.guard("install");
    assertEquals(r.code, 1, r.out + r.err);
    assertMatch(r.err, /does not run and .* is loaded: not touching either/);
    assertEquals(await m.pid(L0), pid, "the guard that runs is not stopped");
    assertEquals(await m.sha(m.bin(L0)), sha);
  } finally { await m.done(); }
});

Deno.test("the new guard is recorded as current before the old one stops, and the old one is not stopped if the new one no longer runs", async () => {
  const m = new Machine();
  try {
    await m.start();
    await m.hook("retire-old", "pause:3");
    const run = m.guard("install");
    let seen = false;
    for (let i = 0; i < 150 && !seen; i++) { await sleep(100); seen = (await m.current()) === L1; }
    assert.ok(seen, "current names the new guard");
    assert.ok((await m.running()).includes(L0), "while the old one still runs");
    assertEquals((await run).code, 0);
    assertEquals(await m.running(), [L1]);
  } finally { await m.done(); }
  const dies = new Machine();
  try {
    await dies.start();
    await dies.hook("current", "stop-target"); // after the recording, before the old one is stopped
    const r = await dies.guard("install");
    assertEquals(r.code, 1, r.out + r.err);
    assertMatch(r.err, /the new guard stopped running: the old one .* is left running/);
    assertEquals(await dies.running(), [L0], "the old guard was not stopped for a new one that is gone");
    assertEquals(await dies.current(), L0, "current names the guard that runs, not the one that died");
    const again = await dies.guard("install");
    assertEquals(again.code, 0, "a later install is not refused: " + again.out + again.err);
    assertEquals(await dies.running(), [L1]);
    assertEquals((await dies.guard("check")).code, 0);
  } finally { await dies.done(); }
});

Deno.test("a launchctl read that fails is not 'no guard': nothing is removed, and the running first guard keeps running", async () => {
  const m = new Machine();
  try {
    await m.start();
    const pid = await m.pid(), sha = await m.sha(m.bin());
    await Deno.writeTextFile(`${m.root}/fake/print-error`, "1\n"); // every `launchctl print` now fails with exit 1, not 113
    for (const cmd of ["install", "restore", "check"]) {
      const r = await m.guard(cmd);
      assert.ok(r.code !== 0, `${cmd}: ${r.out}${r.err}`);
      assertEquals(alive(pid), true, `${cmd}: the guard was not stopped`);
      assertEquals(await m.sha(m.bin()), sha, `${cmd}: its files are there`);
    }
    await Deno.remove(`${m.root}/fake/print-error`);
    assertEquals(await m.pid(), pid);
  } finally { await m.done(); }
});

Deno.test("a stale current, base label too, is dropped before the install: a rollback then removes what never proved itself", async () => {
  for (const stale of [L0, L1]) {
    const m = new Machine();
    try {
      await Deno.remove(m.bin()); await Deno.remove(m.plist());
      await sh(`mkdir -p '${m.state}'; printf '%s\\n' '${stale}' > '${m.state}/current'; chmod 644 '${m.state}/current'`);
      assert.ok(await exists(`${m.state}/current`), "the stale record is there");
      await m.fail("decoy"); // the new guard never says it started
      const r = await m.guard("install");
      assertEquals(r.code, 1, `${stale}: ${r.out}${r.err}`);
      assertEquals(await exists(m.bin(L0)) || await exists(m.plist(L0)) || await exists(m.bin(L1)), false, `${stale}: nothing of the new guard is kept`);
      assertEquals((await m.running()).length, 0, stale);
      assertEquals(await exists(`${m.state}/current`), false, `${stale}: and no record of it`);
      assertEquals((await m.guard("install")).code, 0, stale);
    } finally { await m.done(); }
  }
});

Deno.test("a TERM to the install cancels it: it does not go on to replace the guard", async () => {
  const m = new Machine();
  try {
    await m.start();
    const pid = await m.pid(), sha = await m.sha(m.bin());
    await m.hook("settled", "pause:3");
    const child = new Deno.Command("sh", { args: [`${guardDir}install.sh`, "install"], env: m.env, stdin: "null", stdout: "piped", stderr: "piped" }).spawn();
    await sleep(1500);
    child.kill("SIGTERM");
    const out = await child.output();
    assertEquals(out.code, 143);
    assertEquals(await m.pid(), pid, "the guard is the same process");
    assertEquals(await m.sha(m.bin()), sha);
    assertEquals(await exists(m.bin(L1)), false, "nothing was put in place after the TERM");
    const lock = await Deno.stat(`${m.root}/.cache/pronto/cue-guard`);
    assertEquals((lock.mode ?? 0) & 0o777, 0o700, "the lock lives in a folder only the owner can use");
    assertEquals((await m.guard("install")).code, 0, "and the lock was released");
  } finally { await m.done(); }
});

Deno.test("the staged old guard is a pair: a plist-only install killed after it recorded current keeps its plist; a lone staged file is finished too", async () => {
  const m = new Machine();
  try {
    await m.start();
    assertEquals((await m.guard("install")).code, 0); // L1 current, previous = the first guard
    const p = m.plist(L1);
    await Deno.writeTextFile(p, (await Deno.readTextFile(p)).replace(/(ThrottleInterval<\/key>\s*<integer>)2/, "$15")); // the installed plist differs, the binary does not
    await m.hook("recorded", "KILL");
    assert.ok((await m.guard("install")).code !== 0); // installs the same binary under L0 with the checkout's plist
    assertEquals(await m.current(), L0);
    assert.ok(await exists(`${m.state}/previous/plist.next`), "the staged plist waits");
    await m.guard("check"); // any run settles
    assertEquals((await m.guard("install")).code, 0);
    const kept = await Deno.readTextFile(`${m.state}/previous/plist`);
    assert.ok(kept.includes(">5<") && kept.includes(L1), "the kept plist is the one that was installed, with its label");
    assertEquals(await exists(`${m.state}/previous/plist.next`) || await exists(`${m.state}/previous/guard.next`), false);
    // A staged file alone, of a label that is not the current one, is finished; the current's own copy is dropped.
    await Deno.copyFile(`${m.state}/previous/plist`, `${m.state}/previous/plist.next`);
    await sh(`chmod 644 '${m.state}/previous/plist.next'`);
    assertEquals((await m.guard("install")).code, 0);
    assertEquals(await exists(`${m.state}/previous/plist.next`), false);
  } finally { await m.done(); }
});

Deno.test("a restore after the first install was killed once it had recorded current finds what to go back to", async () => {
  const m = new Machine();
  try {
    await m.start();
    await m.hook("recorded", "KILL");
    assert.ok((await m.guard("install")).code !== 0);
    const r = await m.guard("restore");
    assertEquals(r.code, 0, r.out + r.err);
    assertEquals(await m.running(), [L0]);
  } finally { await m.done(); }
});

Deno.test("with the current guard down, an install killed after the binary or the plist is placed does not lock the Mac out: the next install repairs it", async () => {
  for (const step of ["put-bin", "put-plist"]) {
    const m = new Machine();
    try {
      await m.start();
      assertEquals((await m.guard("install")).code, 0); // L1 current
      await m.launchctl("bootout", `system/${L1}`); // the current guard goes down
      assertEquals((await m.running()).length, 0);
      await m.hook(step, "KILL");
      assert.ok((await m.guard("install")).code !== 0, step); // a repairing install, killed on the way: the other label holds files, no job
      assertEquals((await m.running()).length, 0, `${step}: no guard runs`);
      const r = await m.guard("install");
      assertEquals(r.code, 0, `${step}: ${r.out}${r.err}`);
      assertEquals((await m.running()).length, 1, step);
      assertEquals((await m.guard("check")).code, 0, step);
    } finally { await m.done(); }
  }
});

Deno.test("with a leftover guard running beside a current one that is down, nothing is touched, the message says how to go on, and that way works for either label", async () => {
  for (const leftover of [L0, L1]) {
    const m = new Machine();
    try {
      await m.start();
      assertEquals((await m.guard("install")).code, 0); // L1 current, previous = the first guard
      if (leftover === L1) {
        // The other way round: L0 current and down, L1 the guard that runs.
        assertEquals((await m.guard("restore")).code, 0); // L0 current again
        await m.launchctl("bootout", `system/${L0}`);
        await Deno.copyFile(m.bin(L0), m.bin(L1)); await Deno.chmod(m.bin(L1), 0o755);
        await Deno.copyFile(m.plist(L0), m.plist(L1));
        await sh(`plutil -replace Label -string ${L1} '${m.plist(L1)}' && plutil -replace ProgramArguments -json '["/Library/PrivilegedHelperTools/${L1}"]' '${m.plist(L1)}'; chmod 644 '${m.plist(L1)}'`);
        await m.launchctl("bootstrap", "system", m.plist(L1));
      } else {
        await m.launchctl("bootout", `system/${L1}`);
        await Deno.copyFile(`${m.state}/previous/guard`, m.bin(L0)); await Deno.chmod(m.bin(L0), 0o755);
        await Deno.copyFile(`${m.state}/previous/plist`, m.plist(L0)); await Deno.chmod(m.plist(L0), 0o644);
      }
      if (leftover === L0) await m.start();
      const pid = await m.pid(leftover);
      assert.ok(pid > 0 && alive(pid), `${leftover} runs`);
      const r = await m.guard("install");
      assertEquals(r.code, 1, `${leftover}: ${r.out}${r.err}`);
      assertMatch(r.err, /does not run and .* is loaded: not touching either/);
      if (leftover === L0) {
        assertMatch(r.err, new RegExp(`do not stop it\\. Remove the record of the other one \\(sudo rm -f ${m.state.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}/current\\)`));
        assert.ok(!r.err.includes("launchctl bootout"), "the only guard is not told to be stopped");
      } else {
        assertMatch(r.err, /dev\.pronto\.cue-guard\.b may be the only guard there is: do not stop it\. Record it as the current one \(/);
        assert.ok(!r.err.includes("launchctl bootout"), "the only guard is not told to be stopped");
      }
      assertEquals(await m.pid(leftover), pid, "nothing was touched");
      if (leftover === L0) await Deno.remove(`${m.state}/current`); // the step the message gives
      else assertEquals((await sh(r.err.match(/Record it as the current one \((.*?)\), then run/)![1].replace(/sudo /g, ""))).code, 0);
      assertEquals(alive(pid), true, "the guard was never down");
      const fixed = await m.guard("install");
      assertEquals(fixed.code, 0, `${leftover}: ${fixed.out}${fixed.err}`);
      assertEquals((await m.running()).length, 1, leftover);
      assertEquals((await m.guard("check")).code, 0, leftover);
    } finally { await m.done(); }
  }
});

Deno.test("a rollback says no guard is running when none is, and says the old one keeps running only when it does", async () => {
  const m = new Machine();
  try {
    await m.start();
    assertEquals((await m.guard("install")).code, 0); // L1 current
    await m.launchctl("bootout", `system/${L1}`); // and down
    await m.fail("decoy");
    const r = await m.guard("install");
    assertEquals(r.code, 1, r.out + r.err);
    assertMatch(r.err, /is not running either: no guard is running; run bin\/pronto-machine guard install again/);
    assert.ok(!r.err.includes("keeps running"), r.err);
    assertEquals((await m.running()).length, 0);
    assertEquals((await m.guard("install")).code, 0, "and the next install repairs it");
  } finally { await m.done(); }
});

Deno.test("a launchctl read that fails from the proof onwards leaves no work folder, and the next install cleans up", async () => {
  const m = new Machine();
  try {
    await m.start();
    await m.hook("bootstrap", "break-launchctl");
    const r = await m.guard("install");
    assert.ok(r.code !== 0, r.out + r.err);
    const left = [];
    for await (const e of Deno.readDir(`${m.root}/tmp`)) if (e.name.startsWith("cue-guard.")) left.push(e.name);
    assertEquals(left, [], "no work folder is left behind");
    await Deno.remove(`${m.root}/fake/print-error`);
    assert.ok((await m.running()).includes(L0), "the old guard was never stopped: it still runs");
    const again = await m.guard("install");
    assertEquals(again.code, 0, again.out + again.err);
    assertEquals((await m.running()).length, 1);
  } finally { await m.done(); }
});

Deno.test("test mode builds only a stand-in named cue-t- and six of 0-9a-f, whatever flags the caller has: nothing else is built, and nothing is touched", async () => {
  const m = new Machine();
  try {
    await m.start();
    const pid = await m.pid();
    const flagsOnly = { GUARD_CFLAGS: `-DFIXTURE_NAME="cue" -UFIXTURE` }; // flags of a caller are not read at all
    for (const [what, env] of [
      ["no name", { GUARD_FIXTURE_NAME: "" }], ["the name cue", { GUARD_FIXTURE_NAME: "cue" }], ["a name of another shape", { GUARD_FIXTURE_NAME: "x" }],
      ["capitals", { GUARD_FIXTURE_NAME: "cue-t-ABCDEF" }], ["too short", { GUARD_FIXTURE_NAME: "cue-t-abcde" }], ["too long", { GUARD_FIXTURE_NAME: "cue-t-abcdef0" }],
      ["a name with a quote", { GUARD_FIXTURE_NAME: 'cue-t-abc"ef' }], ["flags and no name", { GUARD_FIXTURE_NAME: "", ...flagsOnly }],
    ] as const) {
      // `build`, not `install`: if the check ever regressed, this must not start a guard.
      const r = await sh(`sh '${guardDir}install.sh' build`, { ...m.env, ...env });
      assertEquals(r.code, 2, `${what}: ${r.out}${r.err}`);
      assertMatch(r.err, /refusing to build a guard that could be the production one/, what);
      assertEquals(await m.pid(), pid, `${what}: nothing was touched`);
    }
    const none = await sh(`env -u GUARD_FIXTURE_NAME sh '${guardDir}install.sh' build`, m.env);
    assertEquals(none.code, 2, none.out + none.err);
    // Flags of a caller change nothing: the guard built is the stand-in with the name asked for.
    const ok = await sh(`sh '${guardDir}install.sh' build`, { ...m.env, ...flagsOnly });
    assertEquals(ok.code, 0, ok.out + ok.err);
    const dir = ok.out.trim();
    try { assertMatch((await sh(`strings '${dir}/guard' | grep -c '^cue-t-'`)).out.trim(), /^[1-9]/); assertEquals((await sh(`'${dir}/guard' --audit`)).out.includes("version="), true); } finally { await Deno.remove(dir, { recursive: true }).catch(() => {}); }
  } finally { await m.done(); }
});

Deno.test("the first guard loaded but not running, with no current record: the message says to stop the job, not to remove a record that is not there, and that way works", async () => {
  const m = new Machine();
  try {
    await Deno.writeTextFile(`${m.root}/fake/${L0}.idle`, "1\n"); // loaded, idle: launchctl says "state = not running"
    assert.ok(!(await exists(`${m.state}/current`)), "there is no current record");
    const r = await m.guard("install");
    assertEquals(r.code, 1, r.out + r.err);
    assertMatch(r.err, /dev\.pronto\.cue-guard is loaded and no guard is recorded as current: not touching it\. To go on: dev\.pronto\.cue-guard is loaded and is not running its own binary \(idle, or another program; [^)]*check again first\): then stop it \(sudo launchctl bootout system\/dev\.pronto\.cue-guard\), and run: bin\/pronto-machine guard install/);
    assert.ok(!r.err.includes("Remove the record"), "no record to remove is named");
    await m.launchctl("bootout", `system/${L0}`); // the step the message gives
    const fixed = await m.guard("install");
    assertEquals(fixed.code, 0, fixed.out + fixed.err);
    assertEquals((await m.running()).length, 1);
    assertEquals((await m.guard("check")).code, 0);
  } finally { await m.done(); }
});

Deno.test("a link at the binary's path is never taken for the running guard: refused while a guard runs; with none running it is removed as debris, and what it pointed to is left alone", async () => {
  const m = new Machine();
  try {
    await m.start();
    await Deno.rename(m.bin(), `${m.root}/real`); await Deno.symlink(`${m.root}/real`, m.bin());
    const realSha = await m.sha(`${m.root}/real`);
    const refused = await m.guard("install");
    assertEquals(refused.code, 1, refused.out + refused.err);
    assertMatch(refused.err, /not installing over it/);
    assertEquals((await Deno.lstat(m.bin())).isSymlink, true, "the link is as it was");
    await m.launchctl("bootout", `system/${L0}`); // no guard runs now
    const r = await m.guard("install");
    assertEquals(r.code, 0, r.out + r.err);
    assertMatch(r.out, /removing the files of dev\.pronto\.cue-guard, left by an install that did not finish/);
    assertEquals((await Deno.lstat(m.bin())).isSymlink, false, "what stands there now is a file the install wrote");
    assertEquals(await m.sha(`${m.root}/real`), realSha, "the link's target was never touched");
    assertEquals((await m.guard("check")).code, 0);
  } finally { await m.done(); }
});

Deno.test("the current guard is down and the other label is loaded but idle, or runs another program: nothing is touched, the message says loaded (not runs), and its way works", async () => {
  for (const kind of ["idle", "other"]) {
    const m = new Machine();
    try {
      await m.start();
      assertEquals((await m.guard("install")).code, 0); // L1 current, previous = the first guard
      await m.launchctl("bootout", `system/${L1}`); // the current guard goes down
      await Deno.copyFile(`${m.state}/previous/guard`, m.bin(L0)); await Deno.chmod(m.bin(L0), 0o755);
      await Deno.copyFile(`${m.state}/previous/plist`, m.plist(L0)); await Deno.chmod(m.plist(L0), 0o644);
      await Deno.writeTextFile(`${m.root}/fake/${L0}.${kind}`, "1\n");
      const downSha = await m.sha(m.bin(L1));
      const r = await m.guard("install");
      assertEquals(r.code, 1, `${kind}: ${r.out}${r.err}`);
      assertMatch(r.err, /does not run and dev\.pronto\.cue-guard is loaded: not touching either/, kind);
      assert.ok(!r.err.includes("does not run and dev.pronto.cue-guard does"), "it does not say the label runs");
      assert.ok(!r.err.includes("no guard runs now"), "and does not claim no guard runs");
      assertMatch(r.err, /is not running its own binary \(idle, or another program; a guard launchd is about to restart looks the same for 2 seconds, so check again first\): then stop it/, kind);
      assert.ok(!r.err.includes("remove the record"), `${kind}: the record of a guard with both its files is not to be removed`);
      await m.launchctl("bootout", `system/${L0}`); // the step the message gives
      const fixed = await m.guard("install");
      assertEquals(fixed.code, 0, `${kind}: ${fixed.out}${fixed.err}`);
      assertEquals((await m.guard("check")).code, 0);
      assertEquals(await m.sha(`${m.state}/previous/guard`), downSha, `${kind}: the recorded guard was kept in previous/`);
    } finally { await m.done(); }
  }
});

Deno.test("a recorded guard that is down and lacks a file: the message names its record for removal beside the other label's stop, and those steps work", async () => {
  const m = new Machine();
  try {
    await m.start();
    assertEquals((await m.guard("install")).code, 0); // L1 current
    await m.launchctl("bootout", `system/${L1}`);
    await Deno.remove(m.plist(L1)); // the recorded guard lacks its plist
    await Deno.copyFile(`${m.state}/previous/guard`, m.bin(L0)); await Deno.chmod(m.bin(L0), 0o755);
    await Deno.copyFile(`${m.state}/previous/plist`, m.plist(L0)); await Deno.chmod(m.plist(L0), 0o644);
    await Deno.writeTextFile(`${m.root}/fake/${L0}.idle`, "1\n");
    const r = await m.guard("install");
    assertEquals(r.code, 1, r.out + r.err);
    assertMatch(r.err, /and remove the record of dev\.pronto\.cue-guard\.b \(sudo rm -f /);
    await m.launchctl("bootout", `system/${L0}`); await Deno.remove(`${m.state}/current`);
    const fixed = await m.guard("install");
    assertEquals(fixed.code, 0, fixed.out + fixed.err);
    assertEquals((await m.guard("check")).code, 0);
  } finally { await m.done(); }
});


Deno.test("a guard that runs with a record naming the other label: the message says to record it as current, and that command works, with the state folder there or not; with a file missing it says it cannot be kept, and stopping it works", async () => {
  for (const how of ["record", "no-state", "no-plist"]) {
    const m = new Machine();
    try {
      await m.start();
      assertEquals((await m.guard("install")).code, 0); // L1 current and running, L0 gone
      if (how === "no-state") await Deno.remove(m.state, { recursive: true });
      else await Deno.writeTextFile(`${m.state}/current`, `${L0}\n`); // a record of a first label whose files are gone
      if (how === "no-plist") await Deno.remove(m.plist(L1));
      const pid = await m.pid(L1);
      const r = await m.guard("install");
      assertEquals(r.code, 1, `${how}: ${r.out}${r.err}`);
      assertEquals(await m.pid(L1), pid, `${how}: nothing was touched`);
      if (how === "no-plist") {
        assertMatch(r.err, /runs, but its binary or its plist is missing, so it cannot be kept: stop it \(sudo launchctl bootout system\/dev\.pronto\.cue-guard\.b; no guard runs until the next step\) and remove the record of dev\.pronto\.cue-guard \(sudo rm -f /);
        await m.launchctl("bootout", `system/${L1}`); await Deno.remove(`${m.state}/current`);
      } else {
        assertMatch(r.err, /may be the only guard there is: do not stop it\. Record it as the current one \(/);
        assert.ok(!r.err.includes("launchctl bootout"), `${how}: the only guard is not told to be stopped`);
        const cmd = r.err.match(/Record it as the current one \((.*?)\), then run/)![1].replace(/sudo /g, "");
        assertEquals((await sh(cmd)).code, 0, `${how}: ${cmd}`);
        assertEquals((await Deno.readTextFile(`${m.state}/current`)).trim(), L1);
        assertEquals(await m.pid(L1), pid, `${how}: the guard was never down`);
      }
      const fixed = await m.guard("install");
      assertEquals(fixed.code, 0, `${how}: ${fixed.out}${fixed.err}`);
      assertEquals((await m.running()).length, 1, how);
      assertEquals((await m.guard("check")).code, 0, how);
    } finally { await m.done(); }
  }
});

Deno.test("a leftover job that will not stop keeps its files, so the loaded job is never left with nothing to run", async () => {
  const m = new Machine();
  try {
    await m.start();
    assertEquals((await m.guard("install")).code, 0); // L1 current and running
    await Deno.copyFile(`${m.state}/previous/guard`, m.bin(L0)); await Deno.chmod(m.bin(L0), 0o755);
    await Deno.copyFile(`${m.state}/previous/plist`, m.plist(L0)); await Deno.chmod(m.plist(L0), 0o644);
    await Deno.writeTextFile(`${m.root}/fake/${L0}.idle`, "1\n"); // the leftover is loaded
    await m.fail("bootout-fail", 100);
    const r = await m.guard("install");
    assert.ok(r.code !== 0, r.out + r.err);
    assertMatch(r.err, /could not be stopped or removed/);
    assertEquals(await exists(m.bin(L0)), true, "its binary is kept");
    assertEquals(await exists(m.plist(L0)), true, "its plist is kept");
  } finally { await m.done(); }
});
