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
const GUARD_OLD = `#!/bin/sh
case "$1" in --version) exit 2 ;; esac
exec sleep 1000
`;
// launchctl as the install uses it, over one process of the test per label. A counter file in FAKE_T named for a mode makes that many of the next
// calls misbehave: bootstrap-fail (exit 1), decoy (the job runs a process that never says it started), die-soon (it dies after a second).
const FAKE_LAUNCHCTL = `#!/bin/sh
T=$FAKE_T
alive() { [ -f "$T/$1.pid" ] && ps -p "$(cat "$T/$1.pid")" >/dev/null 2>&1; }
use() { f="$T/$1"; [ -f "$f" ] || return 1; n=$(cat "$f"); [ "$n" -gt 0 ] || return 1; echo $((n - 1)) > "$f"; }
case "$1" in
  print)
    l=\${2#system/}; alive "$l" || exit 113
    printf 'system/%s = {\\n\\tstate = running\\n\\tprogram = %s\\n\\tpid = %s\\n}\\n' "$l" "$(cat "$T/$l.prog")" "$(cat "$T/$l.pid")" ;;
  bootstrap)
    l=$(plutil -extract Label raw -- "$3"); prog=$FAKE_ROOT$(plutil -extract ProgramArguments.0 raw -- "$3")
    if use bootstrap-fail; then exit 1; fi
    alive "$l" && exit 1
    if use decoy; then sleep 1000 </dev/null >/dev/null 2>&1 &
    elif use die-soon; then sleep 1 </dev/null >/dev/null 2>&1 &
    else GUARD_INTERVAL_US=50000 "$prog" </dev/null >/dev/null 2>>"$FAKE_LOG" & fi
    echo $! > "$T/$l.pid"; echo "$prog" > "$T/$l.prog" ;;
  bootout)
    l=\${2#system/}
    if [ -f "$T/$l.pid" ]; then kill "$(cat "$T/$l.pid")" 2>/dev/null; rm -f "$T/$l.pid"; sleep 0.2; fi ;;
esac
`;

class Machine {
  root = Deno.realPathSync(Deno.makeTempDirSync({ prefix: "guard-root-" }));
  fake = `${this.root}/fake-launchctl`;
  state = `${this.root}/private/var/db/dev.pronto.cue-guard`;
  log = `${this.root}/var/log/dev.pronto.cue-guard.log`;
  bin = (l = L0) => `${this.root}/Library/PrivilegedHelperTools/${l}`;
  plist = (l = L0) => `${this.root}/Library/LaunchDaemons/${l}.plist`;
  env: Record<string, string> = {
    GUARD_TEST: this.root, GUARD_LAUNCHCTL: this.fake, GUARD_CFLAGS: `-DFIXTURE -DFIXTURE_NAME="${NAME}"`, GUARD_WAIT: "3", GUARD_STABLE: "1",
    FAKE_T: `${this.root}/fake`, FAKE_ROOT: this.root, FAKE_LOG: this.log, HOME: this.root, GUARD_MEMSIZE_GIB: "128", CUE_MEM_GB: "40",
    TMPDIR: `${this.root}/tmp`, PATH: "/usr/bin:/bin:/usr/sbin:/sbin",
  };
  constructor() {
    for (const d of ["Library/PrivilegedHelperTools", "Library/LaunchDaemons", "private/var/db", "var/log", "fake", "tmp", "hook"]) Deno.mkdirSync(`${this.root}/${d}`, { recursive: true, mode: 0o755 });
    Deno.writeTextFileSync(this.fake, FAKE_LAUNCHCTL, { mode: 0o755 });
    Deno.writeTextFileSync(this.bin(), GUARD_OLD, { mode: 0o755 });
    Deno.copyFileSync(`${guardDir}dev.pronto.cue-guard.plist`, this.plist());
    Deno.chmodSync(this.plist(), 0o644);
    Deno.chmodSync(this.bin(), 0o755);
  }
  /** The old guard, running as the first guard is. */
  async start() { await this.launchctl("bootstrap", "system", this.plist()); }
  guard = (...args: string[]) => sh(`sh '${guardDir}install.sh' ${args.join(" ")}`, this.env);
  launchctl = (...args: string[]) => sh(`'${this.fake}' ${args.join(" ")}`, this.env);
  async pid(l = L0) { return Number((await this.launchctl("print", `system/${l}`)).out.match(/pid = (\d+)/)?.[1] ?? 0); }
  /** The labels with a live guard. */
  async running() { const r: string[] = []; for (const l of [L0, L1]) { const p = await this.pid(l); if (p > 0 && alive(p)) r.push(l); } return r; }
  sha = async (f: string) => (await sh(`shasum -a 256 '${f}' | cut -d' ' -f1`)).out.trim();
  hook = (step: string, ...sigs: string[]) => Deno.writeTextFile(`${this.root}/hook/${step}`, sigs.join(" "));
  fail = (mode: string, n = 1) => Deno.writeTextFile(`${this.root}/fake/${mode}`, `${n}\n`);
  async current() { return (await Deno.readTextFile(`${this.state}/current`).catch(() => "")).trim(); }
  async done() { for (const l of [L0, L1]) await this.launchctl("bootout", `system/${l}`); await Deno.remove(this.root, { recursive: true }).catch(() => {}); }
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
  assertEquals(await m.current(), r[0], why);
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
    assertMatch(await Deno.readTextFile(m.log), /started version=[0-9a-f]{12} pid=\d+ /, "the new guard has written its start line to the log it shares");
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
const STEPS = ["settled", "put-bin", "put-plist", "bootstrap", "proved", "previous", "current", "retire-old"];
Deno.test("a TERM or a KILL at any step of an install leaves a guard running, and the next install finishes", async () => {
  for (const step of STEPS) {
    for (const sig of ["TERM", "KILL"]) {
      const m = new Machine();
      try {
        await m.start();
        const oldSha = await m.sha(m.bin());
        await m.hook(step, sig);
        const r = await m.guard("install");
        assert.ok(r.code !== 0, `${step} ${sig}: ${r.out}${r.err}`);
        await settled(m, `${step} ${sig}`);
        if (["settled", "put-bin", "put-plist", "bootstrap", "proved", "previous"].includes(step) && sig === "TERM") {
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
  for (const step of ["settled", "put-plist", "bootstrap", "proved", "previous", "current", "retire-old"]) {
    for (const sig of ["TERM", "KILL"]) {
      const m = new Machine();
      try {
        await m.start();
        assertEquals((await m.guard("install")).code, 0);
        const newPid = await m.pid(L1);
        await m.hook(step, sig);
        const r = await m.guard("restore");
        assert.ok(r.code !== 0, `${step} ${sig}: ${r.out}${r.err}`);
        await settled(m, `restore ${step} ${sig}`);
        if (["settled", "put-plist", "bootstrap", "proved", "previous"].includes(step) && sig === "TERM") {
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
    await Deno.writeTextFile(`${silent.state}/previous/guard`, "#!/bin/sh\n# cue-guard-version=abcdefabcdef\nexec sleep 1000\n", { mode: 0o755 });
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
    await Deno.writeTextFile(m.bin(), `#!/bin/sh\ntouch '${m.root}/was-run'\ncase "$1" in --version) exit 2 ;; esac\nexec sleep 1000\n`, { mode: 0o755 });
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
