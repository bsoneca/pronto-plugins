// The cue wrapper (../cue, machine/cue: the one a Mac installs, and pronto-fork's runtime root), against a fake cue: what passes through at once,
// what claims memory and cores from the pool, and what it learns. Each case has its own PATH, HOME and pool.
import { strict as assert } from "node:assert";

const assertEquals = (a: unknown, b: unknown, why?: string) => assert.deepStrictEqual(a, b, why);
const assertMatch = (s: string, re: RegExp, why?: string) => assert.match(s, re, why);

const wrapper = new URL("../cue", import.meta.url).pathname;
const runtime = wrapper.replace(/\/cue$/, "");
// Keep tools installed beside deno (especially cue) off the fixtures' PATH.
const deno = await Deno.makeTempDir();
await Deno.symlink(Deno.execPath(), `${deno}/deno`);
addEventListener("unload", () => Deno.removeSync(deno, { recursive: true }));

// A fake cue that says what it was asked, echoes its stdin for `export -`, holds `mb` MB (as RSS: it
// becomes a deno that fills a buffer, one process as cue is) or sleeps `sleep` s, noting a TERM.
const fake = async (dir: string, mb = 0, sleep = 0) => {
  await Deno.mkdir(`${dir}/bin`, { recursive: true });
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh
echo "s $*" >> "${dir}/times"
if [ "$FAKE_HOLD" ]; then
  echo 'fake cue started' >&2
  read -r release || :
fi
echo "real cue $*"
[ "$CUE_BUDGET_WRAPPED" ] && echo wrapped
[ "$GOMAXPROCS" ] && echo "gomaxprocs $GOMAXPROCS"
[ "$2" = - ] && cat
[ ${mb} -gt 0 ] && exec "${deno}/deno" eval 'const a = new Uint8Array(${mb} * 2 ** 20); a.fill(1); await new Promise((r) => setTimeout(r, 1500)); console.log(a[7])'
[ ${sleep} -gt 0 ] && { trap 'echo got TERM >> "${dir}/signals"; exit 143' TERM; sleep ${sleep} & wait; }
echo "e $*" >> "${dir}/times"
exit 0
`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
};

const run = async (dir: string, args: string[], env: Record<string, string> = {}, stdin?: string, cwd = dir) => {
  const child = new Deno.Command(wrapper, {
    args,
    cwd,
    env: { PATH: `${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: dir, STACK_POOL: `${dir}/pool`, CUE_MIN_FREE_PCT: "0", ...env },
    clearEnv: true,
    stdin: stdin === undefined ? "null" : "piped",
    stdout: "piped",
    stderr: "piped",
  }).spawn();
  if (stdin !== undefined) {
    const w = child.stdin.getWriter();
    await w.write(new TextEncoder().encode(stdin));
    await w.close();
  }
  const out = await child.output();
  const text = (b: Uint8Array) => new TextDecoder().decode(b);
  return { code: out.code, stdout: text(out.stdout), stderr: text(out.stderr) };
};

const learned = async (dir: string) => {
  const files = [];
  for await (const e of Deno.readDir(`${dir}/.cache/pronto/cue-mem`)) if (e.isFile && !/\.(cores|secs)$/.test(e.name)) files.push(await Deno.readTextFile(`${dir}/.cache/pronto/cue-mem/${e.name}`));
  return files;
};

Deno.test("a command that evaluates nothing runs at once, and never claims", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const r = await run(dir, ["fmt", "x.cue"]);
  assertEquals(r.code, 0);
  assertMatch(r.stdout, /^real cue fmt x\.cue/);
  assertEquals(r.stderr, "", "no slot line: it never reached the pool");
});

Deno.test("an evaluation never seen claims CUE_UNKNOWN_GB, then learns its peak and runs outside the pool", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir, 64);
  const first = await run(dir, ["export", "./spec"], { CUE_UNKNOWN_GB: "3" });
  assertEquals(first.code, 0);
  assertMatch(first.stderr, /slot: cue \.: weight [0-9.]+ of [0-9.]+ \(cue memory [0-9.]+ GB, [0-9.]+ cores\)/);
  const [peak] = (await learned(dir))[0].split(" ");
  assert.ok(Number(peak) > 0.05 && Number(peak) < 1, `learned ${peak} GB for a cue holding ~64 MB`);
  const second = await run(dir, ["export", "./spec"]);
  assertEquals(second.code, 0);
  assertEquals(second.stderr.includes("slot:"), false, "learned under CUE_DIRECT_GB: no claim");
  assertMatch((await learned(dir))[0], /^0\.[0-9]+ cue export \.\/spec/, "measured again by time");
});

Deno.test("an evaluation learned large claims that memory, a quarter more, from the cue budget", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await run(dir, ["vet", "-c", "./spec"], { CUE_UNKNOWN_GB: "1" });
  const file = (await Array.fromAsync(Deno.readDir(`${dir}/.cache/pronto/cue-mem`))).find((e) => e.isFile)!.name;
  await Deno.writeTextFile(`${dir}/.cache/pronto/cue-mem/${file}`, "2 cue vet -c ./spec\n");
  const r = await run(dir, ["vet", "-c", "./spec"]);
  assertMatch(r.stderr, /slot: cue \.: weight [0-9.]+ of [0-9.]+ \(cue memory 2\.5 GB, [0-9.]+ cores\)/);
});

Deno.test("stdin reaches cue on both paths", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const claimed = await run(dir, ["export", "-"], { CUE_UNKNOWN_GB: "1" }, "a: 1\n");
  assertMatch(claimed.stdout, /a: 1/);
  const direct = await run(dir, ["export", "-"], {}, "b: 2\n");
  assertEquals(direct.stderr.includes("slot:"), false);
  assertMatch(direct.stdout, /b: 2/, "a background command loses its stdin unless kept");
});

Deno.test("a cue run by a cue is its parent's, and a CUE_BUDGET=off one claims nothing", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const inner = await run(dir, ["export", "./spec"], { CUE_BUDGET_WRAPPED: "1" });
  assertEquals(inner.stderr, "");
  const off = await run(dir, ["export", "./spec"], { CUE_BUDGET: "off" });
  assertEquals(off.stderr, "");
});

Deno.test("a signal to the wrapper reaches cue on the direct path", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await run(dir, ["eval", "./spec"], { CUE_UNKNOWN_GB: "1" });
  // Learned small now; the next run is direct, and is stopped mid-run.
  await fake(dir, 0, 30);
  const child = new Deno.Command(wrapper, {
    args: ["eval", "./spec"],
    cwd: dir,
    env: { PATH: `${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: dir, STACK_POOL: `${dir}/pool` },
    clearEnv: true,
    stdout: "null",
    stderr: "null",
  }).spawn();
  await new Promise((r) => setTimeout(r, 1500));
  child.kill("SIGTERM");
  await child.status;
  await new Promise((r) => setTimeout(r, 500));
  assertMatch(await Deno.readTextFile(`${dir}/signals`), /got TERM/, "cue would run on, orphaned, unbudgeted");
});

// A stand-in cue that notes its own pid and, with `kid`, starts one child of its own and stops it on a TERM, as a cue that runs a helper would.
const termCue = async (dir: string, kid: boolean) => {
  await Deno.mkdir(`${dir}/bin`, { recursive: true });
  await Deno.writeTextFile(`${dir}/bin/cue`, kid
    ? `#!/bin/sh\necho $$ > "${dir}/cue.pid"\nsleep 60 &\nkid=$!\necho $kid > "${dir}/kid.pid"\ntrap 'kill $kid; exit 143' TERM\nwait\n`
    : `#!/bin/sh\necho $$ > "${dir}/cue.pid"\nexec sleep 60\n`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
};
const alive = async (pid: number) => {
  const o = await new Deno.Command("ps", { args: ["-p", String(pid), "-o", "stat="], stdout: "piped", stderr: "null" }).output();
  const stat = new TextDecoder().decode(o.stdout).trim();
  return stat !== "" && !stat.startsWith("Z");
};
const pidOf = async (file: string) => {
  for (let i = 0; i < 100; i++) {
    const n = parseInt(await Deno.readTextFile(file).catch(() => ""));
    if (n > 0) return n;
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`no pid in ${file}`);
};

for (const kid of [true, false]) {
  Deno.test(`a TERM to the wrapper ends the cue it started${kid ? " and that cue's child" : " that has no child"}, and no other cue`, async () => {
    const dir = await Deno.makeTempDir();
    await fake(dir);
    await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" }); // learned small: the next run takes the direct path
    // An unrelated cue, started here and stopped here by its recorded pid.
    await Deno.mkdir(`${dir}/other`);
    await Deno.writeTextFile(`${dir}/other/cue`, `#!/bin/sh\necho $$ > "${dir}/other.pid"\nexec sleep 60\n`);
    await Deno.chmod(`${dir}/other/cue`, 0o755);
    const other = new Deno.Command(`${dir}/other/cue`, { clearEnv: true, stdin: "null", stdout: "null", stderr: "null", env: { PATH: "/usr/bin:/bin" } }).spawn();
    const started: number[] = [];
    try {
      await termCue(dir, kid);
      // stderr goes to a file: a cue that is not stopped would hold a pipe open and hang the test instead of failing it.
      const wrapperRun = new Deno.Command("sh", { args: ["-c", 'exec "$0" vet ./spec 2>"$1"', wrapper, `${dir}/wrapper.err`], cwd: dir, clearEnv: true, stdin: "null", stdout: "null", stderr: "null",
        env: { PATH: `${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: dir, STACK_POOL: `${dir}/pool`, CUE_MIN_FREE_PCT: "0", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: `${dir}/signals.log` } }).spawn();
      const cue = await pidOf(`${dir}/cue.pid`);
      started.push(cue);
      const child = kid ? await pidOf(`${dir}/kid.pid`) : 0;
      if (kid) started.push(child);
      const otherPid = await pidOf(`${dir}/other.pid`);
      wrapperRun.kill("SIGTERM");
      await wrapperRun.status;
      for (let i = 0; i < 50 && ((await alive(cue)) || (kid && (await alive(child)))); i++) await new Promise((r) => setTimeout(r, 100));
      assertEquals(await alive(cue), false, "the cue the wrapper started is still running");
      if (kid) assertEquals(await alive(child), false, "its child is still running");
      assertEquals(await alive(otherPid), true, "an unrelated cue was stopped");
      const err = await Deno.readTextFile(`${dir}/wrapper.err`);
      assertEquals(err.includes("usage"), false, err);
    } finally {
      for (const pid of started) if (await alive(pid)) Deno.kill(pid, "SIGKILL");
      other.kill("SIGKILL");
      await other.status;
    }
  });
}

Deno.test("a TERM to the wrapper on a machine with no pgrep prints nothing extra and ends", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" }); // learned small: the next run takes the direct path
  // A PATH that holds every tool of the system folders except pgrep.
  await Deno.mkdir(`${dir}/tools`);
  for (const d of ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]) {
    for await (const e of Deno.readDir(d)) if (e.name !== "pgrep") await Deno.symlink(`${d}/${e.name}`, `${dir}/tools/${e.name}`).catch(() => {});
  }
  await termCue(dir, false);
  let cue = 0;
  try {
    const wrapperRun = new Deno.Command("sh", { args: ["-c", 'exec "$0" vet ./spec 2>"$1"', wrapper, `${dir}/wrapper.err`], cwd: dir, clearEnv: true, stdin: "null", stdout: "null", stderr: "null",
      env: { PATH: `${runtime}:${dir}/bin:${deno}:${dir}/tools`, HOME: dir, STACK_POOL: `${dir}/pool`, CUE_MIN_FREE_PCT: "0", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: `${dir}/signals.log` } }).spawn();
    cue = await pidOf(`${dir}/cue.pid`);
    wrapperRun.kill("SIGTERM");
    await wrapperRun.status;
    const err = await Deno.readTextFile(`${dir}/wrapper.err`);
    assert.ok(!/pgrep|not found/.test(err), err);
  } finally {
    if (cue && (await alive(cue))) Deno.kill(cue, "SIGKILL");
  }
});

Deno.test("two wrappers on one PATH (a machine's and a runtime's) claim once and reach cue", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await Deno.mkdir(`${dir}/machine/cue-budget`, { recursive: true });
  await Deno.copyFile(wrapper, `${dir}/machine/cue`);
  await Deno.chmod(`${dir}/machine/cue`, 0o755);
  // The slot pool beside the wrapper: cue-budget/slot.ts in a runtime, slot.ts in machine/.
  const slot = await Deno.stat(`${runtime}/cue-budget/slot.ts`).then(() => `${runtime}/cue-budget/slot.ts`, () => `${runtime}/slot.ts`);
  await Deno.copyFile(slot, `${dir}/machine/cue-budget/slot.ts`);
  // Its own argument, so a loop left behind is found and stopped.
  const spec = `./spec-${crypto.randomUUID()}`;
  const child = new Deno.Command(`${dir}/machine/cue`, {
    args: ["export", spec],
    cwd: dir,
    env: { PATH: `${dir}/machine:${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: dir, STACK_POOL: `${dir}/pool`, CUE_UNKNOWN_GB: "1" },
    clearEnv: true,
    stdout: "piped",
    stderr: "piped",
  }).spawn();
  const out = child.output();
  // Two that skip only themselves exec each other for ever.
  let timer: ReturnType<typeof setTimeout> | undefined;
  const done = await Promise.race([out.then(() => true), new Promise<boolean>((r) => (timer = setTimeout(() => r(false), 20_000)))]);
  clearTimeout(timer);
  if (!done) {
    // exec keeps the pid: the loop is this child, whichever wrapper it is in now.
    try { child.kill("SIGKILL"); } catch { /* gone already */ }
    await out.catch(() => {});
    assert.fail("the wrappers handed cue to each other until killed");
  }
  const { code, stdout, stderr } = await out;
  const text = (b: Uint8Array) => new TextDecoder().decode(b);
  assertEquals(code, 0);
  assertMatch(text(stdout), new RegExp(`^real cue export ${spec.replace(/[.]/g, "\\.")}`));
  assertEquals(text(stderr).match(/slot: cue/g)?.length, 1, "one claim, not one per wrapper");
});

Deno.test("a vet re-vets only the packages whose inputs changed since one passed", async () => {
  // The module is the case's folder: run() puts its bin (the fake cue) on PATH and its HOME there.
  const dir = (await Deno.makeTempDir()) + "/m";
  await Deno.mkdir(dir);
  await fake(dir);
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  for (const p of ["a", "b", "c"]) await Deno.mkdir(`${dir}/${p}`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\n`);
  await Deno.writeTextFile(`${dir}/b/b.cue`, `package b\nimport "t.example/m/a"\ny: a.x\n`);
  await Deno.writeTextFile(`${dir}/c/c.cue`, `package c\nz: _ @embed(file="z.json")\n`);
  await Deno.writeTextFile(`${dir}/c/z.json`, `1`);
  await Deno.writeTextFile(`${dir}/c/notes.cue`, `// no package clause: not a package of its own\n`);
  const vet = (env: Record<string, string> = {}) =>
    run(dir, ["vet", "-c", "./..."], { CUE_DIRECT_GB: "0", CUE_UNKNOWN_GB: "0.1", ...env });
  const first = await vet();
  assertEquals(first.code, 0);
  assertMatch(first.stdout, /real cue vet -c \.\/a \.\/b \.\/c/);
  const again = await vet();
  assertEquals(again.code, 0);
  assertEquals(again.stdout, "", "every package passed before: cue is not run");
  assertMatch(again.stderr, /passed before with these same inputs/);
  // An edit to a reaches b, which imports it; c is untouched.
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 2\n`);
  const edited = await vet();
  assertMatch(edited.stdout, /real cue vet -c \.\/a \.\/b\n/);
  // An embedded file is an input too.
  await Deno.writeTextFile(`${dir}/c/z.json`, `2`);
  assertMatch((await vet()).stdout, /real cue vet -c \.\/c\n/);
  // A vet that fails records nothing; CUE_VETTED=off vets every time.
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh\necho "real cue $*"\nexit 1\n`);
  await Deno.writeTextFile(`${dir}/b/b.cue`, `package b\nimport "t.example/m/a"\ny: a.x + 1\n`);
  assertEquals((await vet()).code, 1);
  assertEquals((await vet()).code, 1, "a failed vet was not recorded");
  await fake(dir);
  assertEquals((await vet()).code, 0);
  assertMatch((await vet({ CUE_VETTED: "off" })).stdout, /real cue vet -c \.\/\.\.\./);
});

Deno.test("an export is printed from a passing one with the same inputs, tags deciding which files count", async () => {
  const dir = (await Deno.makeTempDir()) + "/m";
  await Deno.mkdir(dir);
  await fake(dir);
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  await Deno.mkdir(`${dir}/a`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\n`);
  await Deno.writeTextFile(`${dir}/a/l1.cue`, `@if(l1)\npackage a\ny: 1\n`);
  await Deno.writeTextFile(`${dir}/a/l2.cue`, `@if(l2)\npackage a\ny: 2\n`);
  const env = { CUE_DIRECT_GB: "0", CUE_UNKNOWN_GB: "0.1" };
  const exp = (args: string[], more: Record<string, string> = {}) => run(dir, ["export", "./a", ...args], { ...env, ...more });
  const first = await exp(["-t", "l1", "--out", "json"]);
  assertEquals(first.code, 0);
  assertMatch(first.stdout, /^real cue export \.\/a -t l1 --out json\n/);
  const again = await exp(["-t", "l1", "--out", "json"]);
  assertEquals(again.stdout, first.stdout, "the kept output is printed as cue printed it");
  assertMatch(again.stderr, /printed from a passing export/);
  // A file the tags leave out is not an input; one they keep is.
  await Deno.writeTextFile(`${dir}/a/l2.cue`, `@if(l2)\npackage a\ny: 3\n`);
  assertMatch((await exp(["-t", "l1", "--out", "json"])).stderr, /printed from a passing export/);
  await Deno.writeTextFile(`${dir}/a/l1.cue`, `@if(l1)\npackage a\ny: 4\n`);
  assertEquals((await exp(["-t", "l1", "--out", "json"])).stderr.includes("printed from a passing export"), false);
  // A package importing a's with its major version and package (\`mod@v0:pkg\`, as pronto's reads do) is keyed by a's files.
  await Deno.mkdir(`${dir}/a/obs`);
  await Deno.writeTextFile(`${dir}/a/obs/o.cue`, `package obs\nimport a "t.example/m/a@v0:a"\nr: a.x\n`);
  const obs = () => run(dir, ["export", "./a/obs", "-e", "r"], env);
  await obs();
  assertMatch((await obs()).stderr, /printed from a passing export/);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 5\n`);
  assertEquals((await obs()).stderr.includes("printed from a passing export"), false, "an edit to the imported package is a miss");
  // A failing export keeps nothing; -o and CUE_EXPORTED=off run as asked.
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh\necho "real cue $*"\nexit 1\n`);
  assertEquals((await exp(["-e", "x"])).code, 1);
  assertEquals((await exp(["-e", "x"])).code, 1, "a failed export was not kept");
  await fake(dir);
  assertMatch((await exp(["-e", "x"])).stdout, /^real\ cue\ export\ \.\/a\ \-e\ x\n/);
  assertMatch((await exp(["-e", "x"], { CUE_EXPORTED: "off" })).stdout, /^real\ cue\ export\ \.\/a\ \-e\ x\n/);
  assertMatch((await exp(["-o", "out.json"])).stdout, /^real\ cue\ export\ \.\/a\ \-o\ out\.json\n/);
  assertMatch((await exp(["-o", "out.json"])).stdout, /^real\ cue\ export\ \.\/a\ \-o\ out\.json\n/, "-o is never printed from the cache");
  assertMatch((await exp(["-oout.json"])).stdout, /^real cue export \.\/a -oout\.json\n/);
  assertMatch((await exp(["-oout.json"])).stdout, /^real cue export \.\/a -oout\.json\n/, "nor a glued -o");
});

Deno.test("an export run at once, outside the pool, is printed from a passing one with the same inputs (PRONTO-11)", async () => {
  const dir = (await Deno.makeTempDir()) + "/m";
  await Deno.mkdir(dir);
  await Deno.mkdir(`${dir}/bin`);
  // A cue that prints how many times it ran: a replay prints the first run's bytes, an evaluation new ones.
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh\nn=$(($(cat "${dir}/n" 2>/dev/null || echo 0) + 1)); echo $n > "${dir}/n"; echo "run $n"\n`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
  await Deno.mkdir(`${dir}/cue.mod`);
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  await Deno.writeTextFile(`${dir}/a.cue`, `package a\nx: 1\n`);
  // CUE_UNKNOWN_GB=0: the first run's claim is 0, the direct path an export learned under CUE_DIRECT_GB takes.
  const env = { CUE_UNKNOWN_GB: "0", CUE_REPLAY_MIN_S: "0" };
  const exp = (more: Record<string, string> = {}, args: string[] = []) => run(dir, ["export", ".", "--out", "json", ...args], { ...env, ...more });
  const first = await exp();
  assertEquals([first.code, first.stdout, first.stderr.includes("slot:")], [0, "run 1\n", false]);
  const second = await exp();
  assertEquals(second.stdout, "run 1\n", "the same bytes, not evaluated");
  assertMatch(second.stderr, /not evaluated again/);
  assertEquals((await exp({ CUE_EXPORTED: "off" })).stdout, "run 2\n", "CUE_EXPORTED=off evaluates");
  assertEquals((await exp({ CUE_REPLAY_MIN_S: "5" })).stdout, "run 3\n", "one that took less CPU than a hit costs is evaluated");
  assertEquals((await exp({}, ["-o", "out.json"])).stdout, "run 4\n", "-o evaluates");
  await Deno.writeTextFile(`${dir}/b.cue`, `package a\ny: 2\n`);
  assertEquals((await exp()).stdout, "run 5\n", "a changed input evaluates");
});

// PRONTO-5357: the key is read before cue runs and again after it, so a file that changes and changes back while cue
// evaluates has the same key twice, though cue read the changed one. Each case has a fake cue do something to the
// module in the middle of its run, with the case's own cache folders (never ~/.cache), and checks what is kept.
const during = async (verb: "export" | "vet", path: "claimed" | "direct", change: string, arg?: string) => {
  const root = await Deno.makeTempDir();
  const dir = `${root}/m`;
  const stores = { CUE_EXPORTED_DIR: `${root}/exported`, CUE_VETTED_DIR: `${root}/vetted` };
  await Deno.mkdir(`${root}/bin`);
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  await Deno.mkdir(`${dir}/a`);
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\nz: _ @embed(file="z.json")\nn: _ @embed(file="s1/s2/n.json")\nm: _ @embed(file="s3/s4/m.json")\nk: _ @embed(file="t1/t2/t3/k.json")\n`);
  await Deno.writeTextFile(`${dir}/a/z.json`, `1`);
  await Deno.mkdir(`${dir}/a/s1/s2`, { recursive: true });
  await Deno.writeTextFile(`${dir}/a/s1/s2/n.json`, `1`);
  await Deno.mkdir(`${dir}/a/s3`);
  await Deno.mkdir(`${dir}/a/t1`);
  // A file a tag leaves out, a package behind a link, and a folder with a tab in its name.
  await Deno.writeTextFile(`${dir}/a/l1.cue`, `@if(l1)\npackage a\ny: 1\n`);
  await Deno.mkdir(`${dir}/real`);
  await Deno.writeTextFile(`${dir}/real/r.cue`, `package real\nr: 1\n`);
  await Deno.symlink("real", `${dir}/pk`);
  await Deno.writeTextFile(`${dir}/real/d.json`, `{"d": 1}`);
  await Deno.symlink("real/d.json", `${dir}/lnk.json`);
  await Deno.writeTextFile(`${dir}/o.cue`, `package other\no: 1\n`);
  await Deno.mkdir(`${dir}/a\tb`);
  await Deno.writeTextFile(`${dir}/a\tb/t.cue`, `package t\nt: 1\n`);
  // A cue that prints how many times it ran, and does what the case says in the middle of its run.
  await Deno.writeTextFile(`${root}/bin/cue`, `#!/bin/sh
n=$(($(cat "${root}/n" 2>/dev/null || echo 0) + 1)); echo $n > "${root}/n"; echo "run $n"
if [ -n "$FAKE_DURING" ]; then eval "$FAKE_DURING"; fi
`);
  await Deno.chmod(`${root}/bin/cue`, 0o755);
  const env: Record<string, string> = path === "claimed"
    ? { CUE_DIRECT_GB: "0", CUE_UNKNOWN_GB: "0.1", ...stores }
    : { CUE_UNKNOWN_GB: "0", CUE_REPLAY_MIN_S: "0", ...stores };
  const args = verb === "export" ? ["export", arg ?? "./a", "--out", "json"] : arg ? ["vet", "-c", arg] : ["vet", "-c", "./..."];
  const go = (more: Record<string, string> = {}) => run(root, args, { ...env, ...more }, undefined, dir);
  const kept = async () => {
    const names: string[] = [];
    for (const d of [stores.CUE_EXPORTED_DIR, stores.CUE_VETTED_DIR]) {
      try {
        names.push(...(await Array.fromAsync(Deno.readDir(d))).map((e) => e.name));
      } catch { /* never made */ }
    }
    return names;
  };
  const runs = async () => Number((await Deno.readTextFile(`${root}/n`)).trim());
  const changed = await go({ FAKE_DURING: change });
  assertEquals([changed.code, changed.stdout], [0, "run 1\n"], "the run itself passed");
  return { go, kept, runs, root, dir };
};
const hitRe = /not evaluated again|passed before with these same inputs/;
const cases: [string, string, string?][] = [
  ["a file edited and edited back, the same size", "b=$(mktemp); cp a/a.cue \"$b\"; sed 's/x: 1/x: 2/' \"$b\" > a/a.cue; sleep 0.1; cp \"$b\" a/a.cue; rm -f \"$b\""],
  [
    "an edit undone with the file's modification time put back",
    "b=$(mktemp); ref=$(mktemp); cp a/a.cue \"$b\"; touch -r a/a.cue \"$ref\"; sed 's/x: 1/x: 2/' \"$b\" > a/a.cue; sleep 0.1; cp \"$b\" a/a.cue; touch -r \"$ref\" a/a.cue; rm -f \"$b\" \"$ref\"",
  ],
  ["a file added and removed", "printf 'package a\\ny: 9\\n' > a/new.cue; sleep 0.1; rm a/new.cue"],
  ["a file removed and put back", "mv a/z.json a/z.bak; sleep 0.1; mv a/z.bak a/z.json"],
  ["an embedded file edited and edited back", "printf 2 > a/z.json; sleep 0.1; printf 1 > a/z.json"],
  ["a file made and removed that no key reads, in a folder it reads (it could have been an input)", "printf x > a/scratch.tmp; sleep 0.1; rm a/scratch.tmp"],
  // PRONTO-5357 review: what the key reads without hashing, what stat says of a link, a name with a tab in it.
  ["a file a tag leaves out, its guard taken off and put back", "b=$(mktemp); cp a/l1.cue \"$b\"; sed 1d \"$b\" > a/l1.cue; sleep 0.1; cp \"$b\" a/l1.cue; rm -f \"$b\""],
  ["a file of another package in a parent folder, its package clause changed and changed back", "b=$(mktemp); cp o.cue \"$b\"; sed 's/package other/package a/' \"$b\" > o.cue; sleep 0.1; cp \"$b\" o.cue; rm -f \"$b\""],
  ["a linked data file given as an argument, edited and edited back", "b=$(mktemp); cp real/d.json \"$b\"; printf '{\"d\": 2}' > real/d.json; sleep 0.1; cp \"$b\" real/d.json; rm -f \"$b\"", "./lnk.json"],
  ["a file added to and removed from a linked folder", "printf 'package real\\n' > real/new.cue; sleep 0.1; rm real/new.cue", "./pk"],
  ["an embed's middle folder made and removed (the target is not there)", "mkdir a/s3/s4; printf 1 > a/s3/s4/m.json; sleep 0.1; rm -r a/s3/s4"],
  ["an embed's two missing middle folders made and removed (only the first folder is there)", "mkdir -p a/t1/t2/t3; printf 1 > a/t1/t2/t3/k.json; sleep 0.1; rm -r a/t1/t2"],
  ["an embed's middle folder swapped and put back", "mv a/s1/s2 a/s1/s2.bak; mkdir a/s1/s2; printf 2 > a/s1/s2/n.json; sleep 0.1; rm -r a/s1/s2; mv a/s1/s2.bak a/s1/s2"],
  ["a file made and removed in a folder with a tab in its name", "d=$(printf 'a\\tb'); printf 'package t\\n' > \"$d/new.cue\"; sleep 0.1; rm \"$d/new.cue\"", "./a\tb"],
];
for (const [what, change, arg] of cases) {
  for (const [verb, path] of [["export", "claimed"], ["export", "direct"], ["vet", "claimed"]] as const) {
    Deno.test(`${what} while a ${verb} runs leaves nothing in the cache (${path} path)`, async () => {
      const { go, kept, runs } = await during(verb, path, change, arg);
      assertEquals(await kept(), [], "nothing kept");
      assertEquals((await go()).stdout, "run 2\n", "the changed run left no hit behind: this one evaluates");
      assertMatch((await go()).stderr, hitRe, "and a tree that then stayed as it was hits");
      assertEquals(await runs(), 2, "the hit ran no cue");
    });
  }
}
for (const [what, change] of [
  ["a file written beside the CUE and left there (an output)", "printf x > a/out.json"],
  ["a file written in the module's root and left there", "printf x > out.json"],
  ["a file rewritten in place beside the CUE", "printf x > a/other.json; sleep 0.1; printf y > a/other.json"],
] as const) {
  for (const [verb, path] of [["export", "claimed"], ["export", "direct"], ["vet", "claimed"]] as const) {
    Deno.test(`${what} while a ${verb} runs still keeps the result (${path} path)`, async () => {
      const { go, runs } = await during(verb, path, change);
      assertMatch((await go()).stderr, hitRe);
      assertEquals(await runs(), 1);
    });
  }
}

Deno.test("an export is kept only on the word of the fingerprint written before it ran: none, a cut one or a changed one keeps nothing", async () => {
  const root = await Deno.makeTempDir();
  const dir = `${root}/m`;
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  await Deno.mkdir(`${dir}/a`);
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\n`);
  await Deno.writeTextFile(`${root}/out`, "printed\n");
  const vetted = new URL("../vetted.ts", import.meta.url).pathname;
  const exported = `${root}/exported`;
  const vt = async (cmd: string[], env: Record<string, string> = {}) => {
    const o = await new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", vetted, ...cmd],
      cwd: dir,
      env: { CUE_EXPORTED_DIR: exported, CUE_VETTED_DIR: `${root}/vetted`, PATH: "/usr/bin:/bin", HOME: root, ...env },
      clearEnv: true,
      stdout: "piped",
      stderr: "null",
    }).output();
    return { code: o.code, stdout: new TextDecoder().decode(o.stdout) };
  };
  const keep = async (name: string, inputs: (before: string) => Promise<string | undefined>) => {
    const file = `${root}/inputs-${name}`;
    const key = await vt(["export-key", `${root}/out`, "export", "./a"], { CUE_INPUTS_FILE: file });
    assertEquals(key.code, 1, "a miss");
    const path = key.stdout.trim();
    const mine = await inputs(file);
    await vt(["export-store", `${root}/out`, path, `${root}/out`, "export", "./a"], mine === undefined ? {} : { CUE_INPUTS_FILE: mine });
    return await Deno.stat(path).then(() => true, () => false);
  };
  // the control: the file as export-key wrote it
  assertEquals(await keep("whole", (f) => Promise.resolve(f)), true);
  await Deno.remove(exported, { recursive: true });
  assertEquals(await keep("none", () => Promise.resolve(undefined)), false, "no file named");
  assertEquals(await keep("missing", () => Promise.resolve(`${root}/nowhere`)), false, "a file that is not there");
  assertEquals(await keep("cut", async (f) => {
    const lines = (await Deno.readTextFile(f)).trim().split("\n");
    await Deno.writeTextFile(f, lines.slice(0, -1).join("\n") + "\n");
    return f;
  }), false, "the last line gone");
  assertEquals(await keep("changed", async (f) => {
    await Deno.writeTextFile(f, (await Deno.readTextFile(f)).replace(/files [0-9a-f]/, "files z"));
    return f;
  }), false, "a line changed");
  assertEquals(await keep("empty", async (f) => {
    await Deno.writeTextFile(f, "");
    return f;
  }), false, "empty");
});

// A module for the cases that call vetted.ts or the wrapper themselves.
const module5357 = async () => {
  const root = await Deno.makeTempDir();
  const dir = `${root}/m`;
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  await Deno.mkdir(`${dir}/a`);
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\n`);
  await Deno.writeTextFile(`${root}/out`, "printed\n");
  const vetted = new URL("../vetted.ts", import.meta.url).pathname;
  const vt = async (cmd: string[], env: Record<string, string> = {}, file = vetted) => {
    const o = await new Deno.Command(Deno.execPath(), {
      args: ["run", "-A", "--no-config", "--no-lock", file, ...cmd],
      cwd: dir,
      env: { CUE_EXPORTED_DIR: `${root}/exported`, CUE_VETTED_DIR: `${root}/vetted`, PATH: "/usr/bin:/bin", HOME: root, ...env },
      clearEnv: true,
      stdout: "piped",
      stderr: "piped",
    }).output();
    const text = (b: Uint8Array) => new TextDecoder().decode(b);
    return { code: o.code, stdout: text(o.stdout), stderr: text(o.stderr) };
  };
  // export-key on a miss, then export-store; whether the entry is there.
  const exportKept = async (file = vetted) => {
    const inputs = `${root}/inputs`;
    await Deno.remove(`${root}/exported`, { recursive: true }).catch(() => {});
    const key = await vt(["export-key", `${root}/out`, "export", "./a"], { CUE_INPUTS_FILE: inputs }, file);
    await vt(["export-store", `${root}/out`, key.stdout.trim(), `${root}/out`, "export", "./a"], { CUE_INPUTS_FILE: inputs }, file);
    return await Deno.stat(key.stdout.trim()).then(() => true, () => false);
  };
  // vetted.ts with its stat replaced by a program of the case's: a copy, so no environment can do it.
  const withStat = async (name: string, body: string) => {
    await Deno.writeTextFile(`${root}/${name}`, `#!/bin/sh\n${body}\n`);
    await Deno.chmod(`${root}/${name}`, 0o755);
    const text = await Deno.readTextFile(vetted);
    const from = `[Deno.build.os === "darwin" ? "/usr/bin/stat" : "stat"]`;
    assert.ok(text.includes(from), "vetted.ts names its stat as the case expects");
    await Deno.writeTextFile(`${root}/vetted-${name}.ts`, text.replace(from, JSON.stringify([`${root}/${name}`])));
    return `${root}/vetted-${name}.ts`;
  };
  return { root, dir, vt, exportKept, withStat };
};

Deno.test("a stat that gives no usable answer for a file that is there keeps nothing", async () => {
  const { exportKept, withStat: fake } = await module5357();
  assertEquals(await exportKept(), true, "the system's stat: kept");
  assertEquals(await exportKept(await fake("s1", "exit 0")), false, "prints nothing");
  assertEquals(await exportKept(await fake("s2", "echo 'not a stat line'")), false, "another format");
  assertEquals(await exportKept(await fake("s3", "exit 1")), false, "fails");
  assertEquals(await exportKept(await fake("s4", `/usr/bin/stat "$@" | head -n 1`)), false, "leaves out all but one file");
  // whole seconds (no fraction) or a decimal comma are no answer either
  assertEquals(await exportKept(await fake("s5", `/usr/bin/stat "$@" | sed -E 's/([0-9]+)\\.[0-9]+/\\1/g'`)), false, "times in whole seconds");
  assertEquals(await exportKept(await fake("s6", `/usr/bin/stat "$@" | sed -E 's/([0-9]+)\\.([0-9]+)/\\1,\\2/g'`)), false, "a decimal comma");
  // stat runs in the C locale: this stand-in prints a comma unless LC_ALL=C
  assertEquals(await exportKept(await fake("s7", `[ "$LC_ALL" = C ] && exec /usr/bin/stat "$@"; /usr/bin/stat "$@" | sed -E 's/([0-9]+)\\.([0-9]+)/\\1,\\2/g'`)), true, "LC_ALL=C is set");
});

Deno.test("a file with a newline in its name keeps nothing: stat's lines cannot name it", async () => {
  const { dir, exportKept } = await module5357();
  await Deno.writeTextFile(`${dir}/a/n\nl.cue`, `package a\n`);
  assertEquals(await exportKept(), false);
});

Deno.test("the wrapper never removes a file named in the caller's environment", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const victim = `${dir}/victim`;
  await Deno.writeTextFile(victim, "mine");
  for (const args of [["eval", "./spec"], ["export", "./spec"], ["vet", "-c", "./spec"]]) {
    await run(dir, args, { CUE_UNKNOWN_GB: "1", inputsfile: victim });
    await run(dir, args, { CUE_DIRECT_GB: "9", CUE_UNKNOWN_GB: "0", inputsfile: victim });
  }
  assertEquals(await Deno.readTextFile(victim), "mine");
});

Deno.test("no cue-inputs file is left behind: not when a later mktemp fails, nor after a signal while the key is read", async () => {
  const root = await Deno.makeTempDir();
  const tmp = `${root}/tmp`;
  await Deno.mkdir(tmp);
  const dir = `${root}/m`;
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  await Deno.mkdir(`${dir}/a`);
  await Deno.mkdir(`${root}/bin`);
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\n`);
  await Deno.writeTextFile(`${root}/bin/cue`, `#!/bin/sh\necho run\n`);
  // A mktemp that fails for the export's output and the direct path's measure file, and works for the rest.
  await Deno.writeTextFile(`${root}/bin/mktemp`, `#!/bin/sh\ncase "$*" in *cue-export*|*cue-budget*) exit 1 ;; esac\nexec /usr/bin/mktemp "$@"\n`);
  await Deno.writeTextFile(`${root}/slowstat`, `#!/bin/sh\nsleep 2\nexec /usr/bin/stat "$@"\n`);
  for (const f of ["cue", "mktemp"]) await Deno.chmod(`${root}/bin/${f}`, 0o755);
  await Deno.chmod(`${root}/slowstat`, 0o755);
  const names = async () => (await Array.fromAsync(Deno.readDir(tmp))).map((e) => e.name).filter((n) => n.startsWith("cue-inputs"));
  const stores = { CUE_EXPORTED_DIR: `${root}/exported`, CUE_VETTED_DIR: `${root}/vetted`, TMPDIR: tmp };
  for (const env of [{ CUE_DIRECT_GB: "0", CUE_UNKNOWN_GB: "0.1" }, { CUE_UNKNOWN_GB: "0", CUE_REPLAY_MIN_S: "0" }] as Record<string, string>[]) {
    const r = await run(root, ["export", "./a"], { ...env, ...stores }, undefined, dir);
    assertEquals(r.code, 0);
    assertEquals(await names(), [], "after an export whose later mktemp failed");
  }
  // A key read that fails (exit 1 with no path), on the direct path: its file goes too.
  await Deno.remove(`${root}/bin/mktemp`); // the stand-in that fails would make the wrapper clean up by another path
  const rt0 = `${root}/rt0`;
  await Deno.mkdir(rt0);
  await Deno.copyFile(wrapper, `${rt0}/cue`);
  await Deno.chmod(`${rt0}/cue`, 0o755);
  await Deno.copyFile(`${runtime}/slot.ts`, `${rt0}/slot.ts`);
  await Deno.writeTextFile(`${rt0}/vetted.ts`, "Deno.exit(1);\n");
  const failed = await new Deno.Command(`${rt0}/cue`, {
    args: ["export", "./a"],
    cwd: dir,
    env: { PATH: `${rt0}:${root}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: root, STACK_POOL: `${root}/pool`, CUE_MIN_FREE_PCT: "0", CUE_UNKNOWN_GB: "0", CUE_REPLAY_MIN_S: "0", ...stores },
    clearEnv: true,
    stdout: "null",
    stderr: "null",
  }).output();
  assertEquals([failed.code, await names()], [0, []], "after a direct export whose key read failed");
  // A copy of the runtime whose vetted.ts has a stat that takes 2 s, so a signal can arrive during the key read.
  const rt = `${root}/rt`;
  await Deno.mkdir(rt);
  await Deno.copyFile(wrapper, `${rt}/cue`);
  await Deno.chmod(`${rt}/cue`, 0o755);
  await Deno.copyFile(`${runtime}/slot.ts`, `${rt}/slot.ts`);
  const from = `[Deno.build.os === "darwin" ? "/usr/bin/stat" : "stat"]`;
  const text = await Deno.readTextFile(`${runtime}/vetted.ts`);
  assert.ok(text.includes(from));
  await Deno.writeTextFile(`${rt}/vetted.ts`, text.replace(from, JSON.stringify([`${root}/slowstat`])));
  for (const args of [["export", "./a"], ["vet", "-c", "./..."]]) {
    for (const [sig, code] of [["SIGTERM", 143], ["SIGINT", 130], ["SIGHUP", 129]] as const) {
      const child = new Deno.Command(`${rt}/cue`, {
        args,
        cwd: dir,
        env: { PATH: `${rt}:${root}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: root, STACK_POOL: `${root}/pool`, CUE_MIN_FREE_PCT: "0", CUE_DIRECT_GB: "0", CUE_UNKNOWN_GB: "0.1", ...stores },
        clearEnv: true,
        stdin: "null",
        stdout: "null",
        stderr: "null",
      }).spawn();
      for (let i = 0; i < 200 && (await names()).length === 0; i++) await new Promise((r) => setTimeout(r, 50));
      assertEquals((await names()).length, 1, "the file exists while the key is read");
      child.kill(sig);
      const st = await child.status;
      assertEquals([st.code, await names()], [code, []], `after a ${sig} during the key of ${args[0]}`);
    }
  }
});

Deno.test("a key carries the format of the key, so an entry kept before the fingerprint is never a hit", async () => {
  const { vt, root } = await module5357();
  const r = await vt(["export-key", `${root}/out`, "export", "./a"], { CUE_VETTED_LINES: "1" });
  assertMatch(r.stderr, /^keyversion 2\n/);
});

Deno.test("a partial vet, with a file of the packages it vets edited and edited back, records none of them", async () => {
  const root = await Deno.makeTempDir();
  const dir = `${root}/m`;
  const stores = { CUE_VETTED_DIR: `${root}/vetted` };
  await Deno.mkdir(`${root}/bin`);
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  for (const p of ["a", "b", "c"]) await Deno.mkdir(`${dir}/${p}`);
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\n`);
  await Deno.writeTextFile(`${dir}/b/b.cue`, `package b\nimport "t.example/m/a"\ny: a.x\n`);
  await Deno.writeTextFile(`${dir}/c/c.cue`, `package c\nz: 1\n`);
  await Deno.writeTextFile(`${root}/bin/cue`, `#!/bin/sh
n=$(($(cat "${root}/n" 2>/dev/null || echo 0) + 1)); echo $n > "${root}/n"; echo "run $n"
if [ -n "$FAKE_DURING" ]; then eval "$FAKE_DURING"; fi
`);
  await Deno.chmod(`${root}/bin/cue`, 0o755);
  const go = (more: Record<string, string> = {}) =>
    run(root, ["vet", "-c", "./..."], { CUE_DIRECT_GB: "0", CUE_UNKNOWN_GB: "0.1", ...stores, ...more }, undefined, dir);
  const count = async () => (await Array.fromAsync(Deno.readDir(stores.CUE_VETTED_DIR))).length;
  assertEquals((await go()).stdout, "run 1\n");
  assertEquals(await count(), 3);
  // a and b are to be vetted again (a changed); c passed before and is skipped
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 2\n`);
  const partial = await go({ FAKE_DURING: "b=$(mktemp); cp a/a.cue \"$b\"; sed 's/x: 2/x: 3/' \"$b\" > a/a.cue; sleep 0.1; cp \"$b\" a/a.cue; rm -f \"$b\"" });
  assertMatch(partial.stderr, /1 packages passed before/);
  assertEquals(await count(), 3, "a and b were not recorded");
  assertEquals((await go()).stdout, "run 3\n", "they are vetted again");
  assertEquals(await count(), 5);
  assertMatch((await go()).stderr, hitRe);
});

const sh = async (cwd: string, ...args: string[]) => {
  const o = await new Deno.Command("git", { args, cwd, stdout: "piped", stderr: "piped" }).output();
  assert.equal(o.code, 0, new TextDecoder().decode(o.stderr));
  return new TextDecoder().decode(o.stdout).trim();
};

Deno.test("an evaluation in a temporary copy keeps its id across copies", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir, 64);
  const [a, b] = [await Deno.makeTempDir({ dir: "/tmp", prefix: "copy-" }), await Deno.makeTempDir({ dir: "/tmp", prefix: "copy-" })];
  for (const c of [a, b]) await Deno.mkdir(`${c}/apps/x/spec`, { recursive: true });
  const first = await run(dir, ["export", "./spec"], { CUE_UNKNOWN_GB: "3" }, undefined, `${a}/apps/x`);
  assertMatch(first.stderr, /slot: cue /);
  const second = await run(dir, ["export", "./spec"], {}, undefined, `${b}/apps/x`);
  assertEquals(second.code, 0);
  assertEquals(second.stderr.includes("slot:"), false, "same evaluation: learned, no claim");
  assertEquals((await learned(dir)).length, 1);
  for (const c of [a, b]) await Deno.remove(c, { recursive: true });
});

Deno.test("an absolute path argument in two worktrees of one repository keys as one", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir, 64);
  const repo = await Deno.makeTempDir({ prefix: "repo-" });
  await sh(repo, "init", "-q");
  await Deno.writeTextFile(`${repo}/x.cue`, "a: 1\n");
  await sh(repo, "add", "x.cue");
  await sh(repo, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x");
  const wt = await Deno.makeTempDir({ prefix: "wt-" });
  await sh(repo, "worktree", "add", "-q", "-b", "other", `${wt}/b`);
  const first = await run(dir, ["export", `${repo}/x.cue`], { CUE_UNKNOWN_GB: "3" });
  assertMatch(first.stderr, /slot: cue /);
  const second = await run(dir, ["export", `${wt}/b/x.cue`]);
  assertEquals(second.code, 0);
  assertEquals(second.stderr.includes("slot:"), false, "same repository and place: no claim");
  assertEquals((await learned(dir)).length, 1);
  await Deno.remove(wt, { recursive: true });
  await Deno.remove(repo, { recursive: true });
});

Deno.test("a plain evaluation's id is what it was", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const repo = await Deno.makeTempDir({ dir: new URL(".", import.meta.url).pathname, prefix: "plain-" });
  await sh(repo, "init", "-q");
  await Deno.mkdir(`${repo}/sub/spec`, { recursive: true });
  await run(dir, ["export", "./spec"], { CUE_UNKNOWN_GB: "1" }, undefined, `${repo}/sub`);
  const common = await sh(`${repo}/sub`, "rev-parse", "--path-format=absolute", "--git-common-dir");
  const key = `${common}\nsub/ export ./spec`;
  const { createHash } = await import("node:crypto");
  const id = createHash("md5").update(key).digest("hex");
  const names = [];
  for await (const e of Deno.readDir(`${dir}/.cache/pronto/cue-mem`)) if (e.isFile) names.push(e.name);
  assert.ok(names.includes(id), `${names} should include ${id}`);
  await Deno.remove(repo, { recursive: true });
});

// Two evaluations of ./spec from the given cwds, sharing one HOME: how many ids they learned, and whether the second claimed.
const twice = async (cwdA: string, cwdB: string, argsA = ["export", "./spec"], argsB = argsA) => {
  const dir = await Deno.makeTempDir();
  await fake(dir, 64);
  await run(dir, argsA, { CUE_UNKNOWN_GB: "3" }, undefined, cwdA);
  const second = await run(dir, argsB, {}, undefined, cwdB);
  return { claimed: second.stderr.includes("slot:"), ids: (await learned(dir)).length };
};

Deno.test("distinct temporary names stay distinct", async () => {
  const [a, b] = ["/tmp/cuetest-plugins", "/tmp/cuetest-runtime"];
  for (const c of [a, b]) await Deno.mkdir(`${c}/spec`, { recursive: true });
  try {
    const r = await twice(a, b);
    assertEquals(r.ids, 2, "plugins and runtime are two evaluations");
    assertEquals(r.claimed, true);
  } finally {
    for (const c of [a, b]) await Deno.remove(c, { recursive: true });
  }
});

Deno.test("a separator-less random temporary folder keeps one id", async () => {
  const [a, b] = ["/tmp/a1b2c3d4e5", "/tmp/f6e5d4c3b2"];
  for (const c of [a, b]) await Deno.mkdir(`${c}/spec`, { recursive: true });
  try {
    const r = await twice(a, b);
    assertEquals(r.claimed, false);
    assertEquals(r.ids, 1);
  } finally {
    for (const c of [a, b]) await Deno.remove(c, { recursive: true });
  }
});

// release.nu passes `mktemp -t roles.XXXXXX.json` to cue export: Studio's Publish ran ~15 such evaluations, each a new id
// claiming CUE_UNKNOWN_GB in the cue lock, and waited minutes behind large ones for 40 MB evaluations (PRONTO-736).
Deno.test("a mktemp file with its random part in the middle keeps one id; a fixed name stays itself", async () => {
  const d = await Deno.makeTempDir({ dir: "/tmp", prefix: "cuetest-" });
  await Deno.mkdir(`${d}/spec`, { recursive: true });
  const [a, b, c, e] = ["/tmp/roles.c4qN0s.json", "/tmp/roles.awAixC.json", "/tmp/one.tar.json", "/tmp/two.tar.json"];
  for (const f of [a, b, c, e]) await Deno.writeTextFile(f, "{}");
  try {
    const r = await twice(`${d}`, `${d}`, ["export", "./spec", a], ["export", "./spec", b]);
    assertEquals(r.claimed, false, "roles.<random>.json is one file to the key, a random part without a digit (mixed case) too");
    assertEquals(r.ids, 1);
    const fixed = await twice(`${d}`, `${d}`, ["export", "./spec", c], ["export", "./spec", e]);
    assertEquals(fixed.ids, 2, "a middle of one case without a digit is a name, not a random part");
  } finally {
    for (const f of [a, b, c, e]) await Deno.remove(f);
    await Deno.remove(d, { recursive: true });
  }
});

const repoWith = async (path: string, file: string) => {
  await Deno.mkdir(path, { recursive: true });
  await sh(path, "init", "-q");
  await Deno.writeTextFile(`${path}/${file}`, "a: 1\n");
  await sh(path, "add", file);
  await sh(path, "-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "x");
};

Deno.test("a CI runner's clones are one evaluation", async () => {
  const root = await Deno.makeTempDir({ prefix: "runners-" });
  try {
    const [a, b] = [`${root}/actions-runners/r1/_work/p/p`, `${root}/actions-runners/r2/_work/p/p`];
    for (const c of [a, b]) await repoWith(c, "x.cue");
    const r = await twice(root, root, ["export", `${a}/x.cue`], ["export", `${b}/x.cue`]);
    assertEquals(r.claimed, false);
    assertEquals(r.ids, 1);
  } finally {
    await Deno.remove(root, { recursive: true });
  }
});

Deno.test("an output file not yet written keys by its place in the repository", async () => {
  const repo = await Deno.makeTempDir({ prefix: "repo-" });
  const wt = await Deno.makeTempDir({ prefix: "wt-" });
  try {
    await repoWith(repo, "x.cue");
    await sh(repo, "worktree", "add", "-q", "-b", "other", `${wt}/b`);
    const r = await twice(repo, repo, ["export", "-o", `${repo}/out.json`], ["export", "-o", `${wt}/b/out.json`]);
    assertEquals(r.claimed, false);
    assertEquals(r.ids, 1);
  } finally {
    await Deno.remove(wt, { recursive: true });
    await Deno.remove(repo, { recursive: true });
  }
});

// The wrapper claims cue memory and cue cores, never the stacks' weight (PRONTO-838, reverting the weight half of
// PRONTO-761); its parallelism is bounded by GOMAXPROCS. The pool is small (STACK_BUDGET=6) so a full pool is easy to hold.
const poolEnv = { STACK_BUDGET: "6" };
// CUE_MEM_GB is 64 here unless a test says otherwise: the default is half of the machine's memory, which these cases must not depend on.
const envOf = (dir: string, more: Record<string, string> = {}) =>
  ({ PATH: `${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: dir, STACK_POOL: `${dir}/pool`, CUE_MIN_FREE_PCT: "0", CUE_MEM_GB: "64", ...more });
const text = (b: Uint8Array) => new TextDecoder().decode(b);
// Read stderr as it arrives: a ticket alone doesn't mean slot has decided to wait.
const start = (dir: string, args: string[], more: Record<string, string> = {}, command = wrapper) => {
  const child = new Deno.Command(command, { args, cwd: dir, env: envOf(dir, more), clearEnv: true, stdin: more.FAKE_HOLD ? "piped" : "null", stdout: "piped", stderr: "piped" }).spawn();
  let stderr = "";
  let notify = () => {};
  const drain = async () => {
    for await (const chunk of child.stderr.pipeThrough(new TextDecoderStream())) {
      stderr += chunk;
      notify();
    }
  };
  const done = Promise.all([child.status, new Response(child.stdout).text(), drain()]).then(([{ code }, stdout]) => ({ code, stdout, stderr }));
  const observed = async (reason: RegExp) => {
    const matched = new Promise<void>((resolve) => {
      notify = () => { if (reason.test(stderr)) resolve(); };
      notify();
    });
    await within(Promise.race([matched, done]), 20_000);
    assertMatch(stderr, reason);
  };
  return { child, done, observed };
};
// Only the measured holder blocks on stdin. Priming and queued contenders run straight through.
const heldCue = (dir: string, arg: string, env: Record<string, string>) => {
  const p = start(dir, ["export", arg], { ...env, FAKE_HOLD: "1" });
  let closed: Promise<void> | undefined;
  const release = () => closed ??= p.child.stdin.close();
  return { ...p, release, [Symbol.asyncDispose]: release };
};
// What the pool's jobs hold now: their weight records, "<pid> <weight>[ cue][ in=<holder>]".
const jobs = async (dir: string) => {
  const out: string[] = [];
  try { for await (const e of Deno.readDir(`${dir}/pool`)) if (e.name.startsWith("job-")) out.push((await Deno.readTextFile(`${dir}/pool/${e.name}/weight`).catch(() => "")).trim()); } catch { /* no pool yet */ }
  return out;
};
const until = async <T>(f: () => Promise<T | undefined | false>, what: string, ms = 20_000): Promise<T> => {
  for (const end = Date.now() + ms; Date.now() < end;) { const v = await f(); if (v) return v; await new Promise((r) => setTimeout(r, 100)); }
  throw new Error(`timed out waiting for ${what}`);
};
// The learned files of the evaluations a case has seen: their names (the ids), without the cores' and seconds' beside them.
const learnedNames = async (dir: string) => {
  const names: string[] = [];
  try { for await (const e of Deno.readDir(`${dir}/.cache/pronto/cue-mem`)) if (e.isFile && !/\.(cores|secs)$/.test(e.name)) names.push(e.name); } catch { /* none yet */ }
  return names;
};
const learnedName = async (dir: string) => {
  const [name] = await learnedNames(dir);
  if (!name) throw new Error("nothing learned");
  return name;
};
// An evaluation primed: seen once (so its memory is learned), its memory set to `gb` and its cores to `cores`.
const prime = async (dir: string, args: string[], cores?: number, gb = 2) => {
  const before = await learnedNames(dir);
  await run(dir, args, { CUE_UNKNOWN_GB: "1" });
  const name = (await learnedNames(dir)).find((n) => !before.includes(n));
  if (!name) throw new Error("nothing new learned");
  await Deno.writeTextFile(`${dir}/.cache/pronto/cue-mem/${name}`, `${gb} cue ${args.join(" ")}\n`);
  if (cores !== undefined) await Deno.writeTextFile(`${dir}/.cache/pronto/cue-mem/${name}.cores`, `${cores}\n`);
  return name;
};
// A holder of `weight` in the pool: a live process, as slot.ts's own job would be.
const hold = async (dir: string, weight: number) => {
  const sleeper = new Deno.Command("sleep", { args: ["60"], stdout: "null", stderr: "null" }).spawn();
  const d = `${dir}/pool/job-${sleeper.pid}`;
  await Deno.mkdir(d, { recursive: true });
  await Deno.writeTextFile(`${d}/weight`, `${sleeper.pid} ${weight}`);
  await Deno.writeTextFile(`${d}/pid`, String(sleeper.pid));
  return { pid: sleeper.pid, release: async () => { try { sleeper.kill("SIGKILL"); } catch { /* gone */ } await sleeper.status; } };
};

Deno.test("a learned evaluation claims cue memory and cores, weight 0 in the pool, its parallelism capped by GOMAXPROCS", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./spec"], 4);
  await using w = heldCue(dir, "./spec", poolEnv);
  await w.observed(/fake cue started/);
  const [record] = await jobs(dir);
  await w.release();
  assertMatch(record, /^[0-9]+ 0 cue mem=2\.5 cores=4$/);
  const r = await w.done;
  assertEquals(r.code, 0);
  assertMatch(r.stderr, /slot: cue \.: weight 0 of 6 \(cue memory [0-9.]+ GB, [0-9.]+ cores\)/);
  assertMatch(r.stdout, /gomaxprocs 6\n/, "its parallelism is capped at the cap (the budget here, under CUE_MAX_CORES)");
});

Deno.test("GOMAXPROCS is the cap whatever is learned; a set GOMAXPROCS stays", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  // Learned at 5 cores, or never seen: the cap (the budget here, under CUE_MAX_CORES).
  await prime(dir, ["export", "./a"], 5);
  assertMatch((await run(dir, ["export", "./a"], poolEnv)).stdout, /gomaxprocs 6\n/, "learned under the cap: the cap");
  const unseen = await run(dir, ["export", "./b"], { ...poolEnv, CUE_UNKNOWN_GB: "1" });
  assertMatch(unseen.stderr, /weight 0 of 6 \(cue memory [0-9.]+ GB, [0-9.]+ cores\)/);
  assertMatch(unseen.stdout, /gomaxprocs 6\n/, "never seen: the cap");
  // The cap is the smaller of CUE_MAX_CORES and the budget, whatever was learned.
  await prime(dir, ["export", "./big"], 40);
  const big = await run(dir, ["export", "./big"], { ...poolEnv, CUE_MAX_CORES: "3" });
  assertMatch(big.stderr, /weight 0 of 6/);
  assertMatch(big.stdout, /gomaxprocs 3\n/);
  const set = await run(dir, ["export", "./big"], { ...poolEnv, GOMAXPROCS: "2" });
  assertMatch(set.stdout, /gomaxprocs 2\n/, "a GOMAXPROCS already set stays");
});

Deno.test("an evaluation is admitted while the pool's weight is full, and waits only for cue memory", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./spec"], 3);
  // A holder of the whole budget (a runner job, admitted outside it, or a gate) does not block the cue.
  const holder = await hold(dir, 6);
  try {
    const r = await run(dir, ["export", "./spec"], poolEnv);
    assertEquals(r.code, 0);
    assertMatch(r.stderr, /weight 0 of 6 \(cue memory [0-9.]+ GB, [0-9.]+ cores\)/);
    assert.ok(!/waiting:/.test(r.stderr), "it did not wait for the holder's weight");
    assertMatch(r.stdout, /^real cue export \.\/spec/);
  } finally {
    await holder.release();
  }
  // Two evaluations of 2.5 GB each beside a 4 GB budget: the second waits for the first, holding nothing.
  await prime(dir, ["export", "./one"], 3);
  await prime(dir, ["export", "./two"], 3);
  await Deno.remove(`${dir}/times`);
  const small = { ...cueEnv, CUE_MEM_GB: "4" };
  await using first = heldCue(dir, "./one", small);
  await first.observed(/fake cue started/);
  const second = start(dir, ["export", "./two"], small);
  await blockedAgain(dir, second, /waiting: .*cue memory: 2\.5 of 4 GB held/);
  assertEquals((await names(`${dir}/pool/cue-queue`)).length, 1, "the second waits in the cue line");
  assertEquals((await jobs(dir)).filter((j) => / cue mem=/.test(j)).length, 1, "it holds nothing while it waits");
  await first.release();
  const [a, b] = await Promise.all([first.done, second.done]);
  assertEquals([a.code, b.code], [0, 0]);
  const t = await times(dir);
  assert.ok(t["export ./two"].s! > t["export ./one"].e!, "the second started after the first released its memory");
});

Deno.test("an evaluation inside a holder weighs none, and adds none to the pool", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./spec"], 4);
  const holder = await hold(dir, 3);
  try {
    await using w = heldCue(dir, "./spec", { ...poolEnv, STACK_JOB: String(holder.pid) });
    await w.observed(/fake cue started/);
    const both = await jobs(dir);
    await w.release();
    assertEquals(both.length, 2);
    const total = both.reduce((n, r) => n + Number(r.split(" ")[1]), 0);
    assertEquals(total, 3, "the pool's weight stays the holder's");
    assert.ok(both.some((r) => / 0 cue mem=2\.5 cores=4 in=/.test(r) && r.endsWith(` in=${holder.pid}`)), both.join("; "));
    const r = await w.done;
    assertMatch(r.stderr, new RegExp(`weight 0 of 6 \\(inside ${holder.pid}: admitted at once, within its weight\\) \\(cue memory`));
  } finally {
    await holder.release();
  }
});

Deno.test("a cue inside a holder is not stuck behind a cue that waits for that holder", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const slot = await Deno.stat(`${runtime}/cue-budget/slot.ts`).then(() => `${runtime}/cue-budget/slot.ts`, () => `${runtime}/slot.ts`);
  // H holds the whole pool and, after a while, runs a cue of its own (a gate's generate); a top-level cue
  // asked for the lock before that, and so is older in the line.
  const h = new Deno.Command(`${deno}/deno`, {
    args: ["run", "-A", "--no-config", "--no-lock", slot, "--weight", "6", "--what", "H", "--", "sh", "-c", `sleep 3; "${wrapper}" export ./nested`],
    cwd: dir, env: envOf(dir, poolEnv), clearEnv: true, stdin: "null", stdout: "piped", stderr: "piped",
  }).spawn();
  const hDone = h.output();
  await until(async () => (await jobs(dir)).length ? true : undefined, "H's claim");
  const top = start(dir, ["export", "./top"], { ...poolEnv, CUE_UNKNOWN_GB: "1" });
  let timer: ReturnType<typeof setTimeout> | undefined;
  const done = await Promise.race([Promise.all([hDone, top.done]).then(() => true), new Promise<boolean>((r) => (timer = setTimeout(() => r(false), 40_000)))]);
  clearTimeout(timer);
  if (!done) {
    for (const c of [h, top.child]) try { c.kill("SIGKILL"); } catch { /* gone */ }
    await hDone.catch(() => {});
    assert.fail("the nested cue waited behind the top-level one, which waited for H: a deadlock");
  }
  const [hr, tr] = await Promise.all([hDone, top.done]);
  assertEquals([hr.code, tr.code], [0, 0]);
  assertMatch(text(hr.stdout), /real cue export \.\/nested/);
  assertMatch(tr.stdout, /real cue export \.\/top/);
});

// A fake cue that spins two workers for `s` seconds, as a large evaluation does, and notes the cores it really
// kept busy (its CPU seconds over its seconds, ${dir}/self): a loaded machine gives it fewer than two.
const spinner = async (dir: string, s: number) => {
  await Deno.mkdir(`${dir}/bin`, { recursive: true });
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh
exec "${deno}/deno" eval 'const src = "const t = Date.now(); while (Date.now() - t < ${s * 1000}) {}"; const u = URL.createObjectURL(new Blob([src], { type: "text/javascript" })); for (let i = 0; i < 2; i++) new Worker(u, { type: "module" }); await new Promise((r) => setTimeout(r, ${s * 1000 + 200})); const c = Deno.cpuUsage(); Deno.writeTextFileSync("${dir}/self", ((c.user + c.system) / 1e6 / (performance.now() / 1000)).toFixed(2)); Deno.exit(0)'
`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
};
const coresOf = async (dir: string) => Number((await Deno.readTextFile(`${dir}/.cache/pronto/cue-mem/${await learnedName(dir)}.cores`)).trim());
const selfOf = async (dir: string) => Number(await Deno.readTextFile(`${dir}/self`));

Deno.test("the cores an evaluation kept busy are learned, from slot.ts when claimed and from time when run at once", async () => {
  // Claimed: an evaluation of 6 s that keeps two cores busy learns about 2.
  const claimed = await Deno.makeTempDir();
  await spinner(claimed, 6);
  // GOMAXPROCS is what the learned cores are capped at: a small runner's budget would cap them below the two the spinner keeps busy.
  assertEquals((await run(claimed, ["export", "./spec"], { CUE_UNKNOWN_GB: "1", GOMAXPROCS: "7" })).code, 0);
  const c = await coresOf(claimed);
  assert.ok(c > 0 && Math.abs(c - await selfOf(claimed)) < 0.6, `learned ${c} cores for a cue that kept ${await selfOf(claimed)} busy`);
  // At once (learned small, outside the pool): the same, from time's CPU and wall seconds.
  const direct = await Deno.makeTempDir();
  await spinner(direct, 6);
  assertEquals((await run(direct, ["export", "./spec"], { CUE_UNKNOWN_GB: "0" })).code, 0);
  const d = await coresOf(direct);
  assert.ok(d > 0 && Math.abs(d - await selfOf(direct)) < 0.6, `learned ${d} cores from time for a cue that kept ${await selfOf(direct)} busy`);
  // Learned at 2 cores and 30 CPU seconds, it is claimed though it held under CUE_DIRECT_GB.
  const name = await learnedName(direct);
  await Deno.writeTextFile(`${direct}/.cache/pronto/cue-mem/${name}.cores`, "2.5\n");
  await Deno.writeTextFile(`${direct}/.cache/pronto/cue-mem/${name}.secs`, "40\n");
  assertMatch((await run(direct, ["export", "./spec"])).stderr, /slot: cue \./);
  // A run under 5 s teaches nothing.
  const quick = await Deno.makeTempDir();
  await fake(quick);
  await run(quick, ["export", "./spec"], { CUE_UNKNOWN_GB: "1" });
  assertEquals((await Array.fromAsync(Deno.readDir(`${quick}/.cache/pronto/cue-mem`))).filter((e) => e.isFile && e.name.endsWith(".cores")).length, 0);
});

Deno.test("a cue found only as a mise shim is started again through mise exec, once", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await Deno.mkdir(`${dir}/mise/shims`, { recursive: true });
  await Deno.mkdir(`${dir}/stub`);
  await Deno.writeTextFile(`${dir}/mise/shims/cue`, "#!/bin/sh\necho shim; exit 9\n");
  // mise exec: the PATH mise builds (the machine's folder, the tool's cue), then the command.
  await Deno.writeTextFile(`${dir}/stub/mise`, `#!/bin/sh
echo "$CUE_BUDGET_VIA_MISE" >> "${dir}/mise-calls"
[ "$1" = exec ] && shift
[ "$1" = -- ] && shift
PATH="${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin" exec "$@"
`);
  for (const f of [`${dir}/mise/shims/cue`, `${dir}/stub/mise`]) await Deno.chmod(f, 0o755);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/mise/shims:${dir}/stub:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assertMatch(r.stdout, /^real cue export \.\/spec/);
  assertEquals((await Deno.readTextFile(`${dir}/mise-calls`)).trim(), "1", "one mise exec, marked");
  // With the marker already set, a mise that did not help is not asked again.
  const again = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/mise/shims:${dir}/stub:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, CUE_BUDGET_VIA_MISE: "1" });
  assertEquals(again.code, 127);
  assertMatch(again.stderr, /no cue on PATH/);
});

Deno.test("the watchdog slows a cue outside the pool that keeps many cores busy for two passes, and never one under a holder", async () => {
  const dir = await Deno.makeTempDir();
  const watchdog = new URL("../watchdog.sh", import.meta.url).pathname;
  // Three workers spinning: ~300 % CPU on an idle machine, over the 30 % this test asks for on a loaded one. Its parent is this test, which stands in for a pool holder in the second half.
  const spin = new Deno.Command(`${deno}/deno`, {
    args: ["eval", 'const u = URL.createObjectURL(new Blob(["const t = Date.now(); while (Date.now() - t < 12000) {}"], { type: "text/javascript" })); for (let i = 0; i < 3; i++) new Worker(u, { type: "module" }); await new Promise((r) => setTimeout(r, 12200)); Deno.exit(0)'],
    stdout: "null", stderr: "null",
  }).spawn();
  try {
    await new Promise((r) => setTimeout(r, 2500));
    const pass = async (state: string, pools: string) => {
      const o = await new Deno.Command("bash", {
        args: [watchdog],
        env: { HOME: dir, CUE_WATCHDOG_MAX_GB: "100000", CUE_WATCHDOG_LEVEL: "100", CUE_WATCHDOG_SWAP_GB_NOW: "0", CUE_WATCHDOG_NAME: "deno", CUE_WATCHDOG_ONLY_PIDS: String(spin.pid), CUE_WATCHDOG_DRY: "1", CUE_WATCHDOG_HOT_PCT: "30", CUE_WATCHDOG_LOG: `${dir}/log`, CUE_WATCHDOG_DIR: `${dir}/${state}`, CUE_WATCHDOG_POOLS: pools },
        clearEnv: true, stdout: "piped", stderr: "piped",
      }).output();
      assertEquals(o.code, 0, text(o.stderr));
      return await Deno.readTextFile(`${dir}/log`).catch(() => "");
    };
    assertEquals(await pass("a", `${dir}/none`), "", "hot for one pass: nothing yet");
    assertMatch(await pass("a", `${dir}/none`), /would slow pid=[0-9]+ .*reason=hot cpu=[0-9.]+%/, "hot for two: slowed, logged like a kill");
    const once = await pass("a", `${dir}/none`);
    assertEquals(once.split("\n").filter(Boolean).length, 1, "once, not every pass");
    // Under a live pool holder (the process above it): admitted by the budget, left alone.
    await Deno.mkdir(`${dir}/pool/job-${Deno.pid}`, { recursive: true });
    await Deno.writeTextFile(`${dir}/pool/job-${Deno.pid}/pid`, String(Deno.pid));
    await pass("b", `${dir}/pool`);
    assertEquals((await pass("b", `${dir}/pool`)).split("\n").filter(Boolean).length, 1, "a cue under a holder is never slowed");
  } finally {
    try { spin.kill("SIGKILL"); } catch { /* gone */ }
    await spin.status;
  }
});

const slotPath = await Deno.stat(`${runtime}/cue-budget/slot.ts`).then(() => `${runtime}/cue-budget/slot.ts`, () => `${runtime}/slot.ts`);
const names = async (d: string) => { try { return (await Array.fromAsync(Deno.readDir(d))).map((e) => e.name).sort(); } catch { return []; } };

Deno.test("queued top-level cues wait in the cue line only, reserving no cores in the pool's line", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  for (const k of ["a", "b", "c"]) await prime(dir, ["export", `./${k}`], 7);
  const env = { STACK_BUDGET: "8", CUE_CORES: "10", STACK_WAIT_MINUTES: "1" };
  await using a = heldCue(dir, "./a", env);
  await a.observed(/fake cue started/);
  const queued = ["b", "c"].map((k) => start(dir, ["export", `./${k}`], env));
  const procs = [a, ...queued];
  try {
    await Promise.all(queued.map((p) => p.observed(/waiting: .*cue cores:/)));
    assertEquals((await names(`${dir}/pool/cue-queue`)).length, 2);
    assertEquals(await names(`${dir}/pool/queue`), [], "no cue reserves cores");
    // A job beside them is not held back by the cues: the pool's weight is its own.
    const job = await new Deno.Command(`${deno}/deno`, { args: ["run", "-A", "--no-config", "--no-lock", slotPath, "--weight", "8", "--what", "job", "--", "true"], cwd: dir, env: envOf(dir, env), clearEnv: true, stdout: "piped", stderr: "piped" }).output();
    assertEquals(job.code, 0);
    assert.ok(!/waiting:/.test(text(job.stderr)), text(job.stderr));
    await a.release();
    const results = await Promise.all(procs.map((p) => p.done));
    assertEquals(results.map((r) => r.code), [0, 0, 0]);
  } finally {
    for (const p of procs) try { p.child.kill("SIGKILL"); } catch { /* done */ }
  }
});

Deno.test("a cue inside a holder, through a slot.ts from before the -w tickets, is not made to wait behind a top-level one", async () => {
  const dir = await Deno.makeTempDir();
  const root = new URL("../..", import.meta.url).pathname;
  // A copy from before the -w tickets: this one with the ticket pattern every earlier copy has (ci's checkout is
  // shallow, so no older commit is there to read).
  const current = await Deno.readTextFile(`${root}/harness/files/tests/slot.ts`);
  const old = current.replace("/^[0-9]+-([0-9]+)(?:-w)?$/", "/^[0-9]+-([0-9]+)$/");
  assert(old !== current, "the ticket pattern is where the old copy differs");
  await Deno.mkdir(`${dir}/old/tests`, { recursive: true });
  await Deno.writeTextFile(`${dir}/old/tests/slot.ts`, old);
  const holder = await hold(dir, 3);
  try {
    // A top-level cue waiting in the cue line: older than the claim below, live, and named as a new one names it.
    await Deno.mkdir(`${dir}/pool/cue-queue`, { recursive: true });
    await Deno.writeTextFile(`${dir}/pool/cue-queue/000000000000001-${holder.pid}-w`, "7 cue waiting");
    for (const copy of [`${dir}/old/tests/slot.ts`, slotPath]) {
      const child = new Deno.Command(`${deno}/deno`, {
        args: ["run", "-A", "--no-config", "--no-lock", copy, "--mem", "1", "--what", "nested", "--", "true"],
        cwd: dir, env: envOf(dir, { STACK_BUDGET: "6", STACK_JOB: String(holder.pid) }), clearEnv: true, stdout: "piped", stderr: "piped",
      }).spawn();
      let timer: ReturnType<typeof setTimeout> | undefined;
      const out = child.output();
      const done = await Promise.race([out.then(() => true), new Promise<boolean>((r) => (timer = setTimeout(() => r(false), 30_000)))]);
      clearTimeout(timer);
      if (!done) { child.kill("SIGKILL"); await out; assert.fail(`${copy} waited behind the top-level ticket`); }
      assertEquals((await out).code, 0, copy);
    }
  } finally {
    await holder.release();
  }
});

Deno.test("a gate's nested cue waits for an aged weighted head that fits beside the gate, and passes one the gate's weight blocks (PRONTO-1861)", async () => {
  const dir = await Deno.makeTempDir();
  const holder = await hold(dir, 3);
  try {
    // A top-level weighted cue ticket, aged (queued at the epoch), small enough that the nested claim also fits the cue budget beside it.
    const ticket = `${dir}/pool/cue-queue/000000000000001-${holder.pid}-w`;
    for (const [budget, waits] of [["16", true], ["8", false]] as const) {
      await Deno.mkdir(`${dir}/pool/cue-queue`, { recursive: true });
      await Deno.writeTextFile(ticket, "7 mem=1 cores=1 cue waiting");
      const child = new Deno.Command(`${deno}/deno`, {
        args: ["run", "-A", "--no-config", "--no-lock", slotPath, "--mem", "1", "--what", "nested", "--", "true"],
        cwd: dir, env: envOf(dir, { STACK_BUDGET: budget, STACK_JOB: String(holder.pid), CUE_MEM_GB: "8", CUE_CORES: "10" }), clearEnv: true, stdout: "piped", stderr: "piped",
      }).spawn();
      const out = child.output();
      const finished = async (ms: number) => {
        let timer: ReturnType<typeof setTimeout> | undefined;
        try { return await Promise.race([out.then(() => true), new Promise<boolean>((r) => (timer = setTimeout(() => r(false), ms)))]); } finally { clearTimeout(timer); }
      };
      try {
        if (waits) {
          // Weight 3 held, the head 7 of 16: it fits, so the gate's nested claim waits for it, and goes when it is gone.
          assert(!await finished(6_000), "the nested claim passed a head that fits beside the gate");
          await Deno.remove(ticket);
        }
        assert(await finished(30_000), `budget ${budget}: the nested claim did not run`);
        const r = await out;
        assertEquals(r.code, 0, text(r.stderr));
        if (waits) assertMatch(text(r.stderr), /waited over 600 s at the head of the cue line \(CUE_HEAD_WAIT\)/);
        else assert(!/CUE_HEAD_WAIT/.test(text(r.stderr)), "the head does not fit beside the gate (3 + 7 of 8): nothing to wait for");
      } finally {
        try { child.kill("SIGKILL"); } catch { /* done */ }
        await Deno.remove(ticket).catch(() => {});
      }
    }
  } finally {
    await holder.release();
  }
});

Deno.test("a partial vet does not teach its key's cores", async () => {
  const dir = (await Deno.makeTempDir()) + "/m";
  await Deno.mkdir(dir);
  await fake(dir);
  await Deno.mkdir(`${dir}/cue.mod`, { recursive: true });
  await Deno.writeTextFile(`${dir}/cue.mod/module.cue`, `module: "t.example/m@v0"\nlanguage: version: "v0.16.0"\n`);
  for (const p of ["a", "b"]) await Deno.mkdir(`${dir}/${p}`);
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 1\n`);
  await Deno.writeTextFile(`${dir}/b/b.cue`, `package b\ny: 1\n`);
  const vet = () => run(dir, ["vet", "-c", "./..."], { CUE_DIRECT_GB: "0", CUE_UNKNOWN_GB: "0.1" });
  assertEquals((await vet()).code, 0);
  await Deno.writeTextFile(`${dir}/.cache/pronto/cue-mem/${await learnedName(dir)}.cores`, "5\n");
  await Deno.writeTextFile(`${dir}/a/a.cue`, `package a\nx: 2\n`);
  const partial = await vet();
  assertMatch(partial.stderr, /packages? passed before/);
  assertEquals(await Deno.readTextFile(`${dir}/.cache/pronto/cue-mem/${await learnedName(dir)}.cores`), "5\n", "a part of the vet does not teach its key's cores");
});

// The cue memory budget (PRONTO-870): several evaluations at once while their claims fit, strictly first come first
// served, and a record or ticket from before the budget claims all of it. Compare append order, even within one second.
const times = async (dir: string) => {
  const t: Record<string, { s?: number; e?: number }> = {};
  for (const [at, l] of (await Deno.readTextFile(`${dir}/times`)).trim().split("\n").entries()) {
    const [k, ...rest] = l.split(" ");
    const id = rest.join(" ");
    (t[id] ??= {})[k as "s" | "e"] = at;
  }
  return t;
};
const live = async (dir: string) => (await jobs(dir)).filter((j) => / cue mem=/.test(j));
// A holder of the pool with the record `body` (after its pid): a live process, as a wrapper's slot.ts would be.
const holdRecord = async (dir: string, body: string) => {
  const h = await hold(dir, 0);
  await Deno.writeTextFile(`${dir}/pool/job-${h.pid}/weight`, `${h.pid} ${body}`);
  return h;
};
const cueEnv = { ...poolEnv, CUE_CORES: "10" };

Deno.test("two 3 GB evaluations overlap", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./a"], 2, 3);
  await prime(dir, ["export", "./b"], 2, 3);
  await Deno.remove(`${dir}/times`);
  await using a = heldCue(dir, "./a", cueEnv);
  await using b = heldCue(dir, "./b", cueEnv);
  await Promise.all([a.observed(/fake cue started/), b.observed(/fake cue started/)]);
  await Promise.all([a.release(), b.release()]);
  const [ra, rb] = await Promise.all([a.done, b.done]);
  assertEquals([ra.code, rb.code], [0, 0]);
  assert.ok(!/waiting:/.test(ra.stderr + rb.stderr), "neither waited");
  const t = await times(dir);
  const sa = t["export ./a"].s!, ea = t["export ./a"].e!, sb = t["export ./b"].s!, eb = t["export ./b"].e!;
  assert.ok(sa < eb && sb < ea, `their runs interleave: a ${sa}-${ea}, b ${sb}-${eb}`);
});

// slot reports only changes. After the original wait, move the claim back one place without
// reserving anything. A new position with the same reason proves another poll denied admission.
const blockedAgain = async (dir: string, w: ReturnType<typeof start>, reason: RegExp, position = "2nd") => {
  await w.observed(reason);
  const probe = `${dir}/pool/cue-queue/000000000000002-${Deno.pid}`;
  await Deno.writeTextFile(`${dir}/probe`, "0 mem=0 cores=0 prio=normal probe");
  await Deno.rename(`${dir}/probe`, probe);
  try {
    await w.observed(new RegExp(reason.source.replace("waiting: ", `waiting: ${position} in line`)));
  } finally {
    await Deno.remove(probe);
  }
};

const memoryWait = /waiting: .*cue memory: 20 of 30 GB held/;
const checkMemoryWait = async (command: string) => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./a"], 2, 16);
  await prime(dir, ["export", "./b"], 2, 16);
  await Deno.remove(`${dir}/times`);
  const env = { ...cueEnv, CUE_MEM_GB: "30" };
  await using a = heldCue(dir, "./a", env);
  await a.observed(/fake cue started/);
  const b = start(dir, ["export", "./b"], env, command);
  try {
    await blockedAgain(dir, b, memoryWait);
    assertEquals((await names(`${dir}/pool/cue-queue`)).length, 1);
  } finally {
    await a.release();
    await a.done;
  }
  const [ra, rb] = await Promise.all([a.done, b.done]);
  assertEquals([ra.code, rb.code], [0, 0]);
  const t = await times(dir);
  assert.ok(t["export ./b"].s! >= t["export ./a"].e!, "it began when the first ended");
};

Deno.test("a 20 GB claim waits beside a 20 GB holder under CUE_MEM_GB=30", () => checkMemoryWait(wrapper));

Deno.test("the contention check rejects a wrapper that ignores the memory limit", async () => {
  const broken = `${await Deno.makeTempDir()}/cue`;
  await Deno.writeTextFile(broken, `#!/bin/sh\nCUE_MEM_GB=64 exec "${wrapper}" "$@"\n`, { mode: 0o755 });
  await assert.rejects(checkMemoryWait(broken), (e) =>
    e instanceof assert.AssertionError && e.expected === memoryWait && /weight 0 of 6 \(cue memory 20 GB/.test(String(e.actual)));
});

Deno.test("a small claim waits behind a reserved large one", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./a"], 2, 16);
  await prime(dir, ["export", "./b"], 2, 16);
  await prime(dir, ["export", "./c"], 2, 2);
  await Deno.remove(`${dir}/times`);
  const env = { ...cueEnv, CUE_MEM_GB: "30" };
  await using a = heldCue(dir, "./a", env);
  await a.observed(/fake cue started/);
  const b = start(dir, ["export", "./b"], env);
  await b.observed(memoryWait);
  // C's 2.5 GB would fit beside A's 20 GB, but B ahead of it reserves 20: it waits, whatever its size.
  const c = start(dir, ["export", "./c"], env);
  await blockedAgain(dir, c, /waiting: .*cue memory: 20 of 30 GB held, 20 reserved by those ahead/, "3rd");
  assertEquals((await names(`${dir}/pool/cue-queue`)).length, 2);
  await a.release();
  const [ra, rb, rc] = await Promise.all([a.done, b.done, c.done]);
  assertEquals([ra.code, rb.code, rc.code], [0, 0, 0]);
  const t = await times(dir);
  assert.ok(t["export ./b"].s! > t["export ./a"].e!, "B waited for A");
  assert.ok(t["export ./c"].s! >= t["export ./a"].e!, "C did not pass B while A held its memory");
});

const blockedUntilRelease = async (reason: RegExp, blocker: { record: string } | { ticket: string }, env = cueEnv) => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./a"], 2, 2);
  await Deno.remove(`${dir}/times`);
  const owner = "record" in blocker ? await holdRecord(dir, blocker.record) : await hold(dir, 0);
  try {
    const queue = `${dir}/pool/cue-queue`;
    if ("ticket" in blocker) {
      await Deno.mkdir(queue, { recursive: true });
      await Deno.writeTextFile(`${queue}/000000000000001-${owner.pid}`, blocker.ticket);
    }
    const w = start(dir, ["export", "./a"], env);
    await blockedAgain(dir, w, reason, "ticket" in blocker ? "3rd" : "2nd");
    assertEquals((await names(queue)).length, "ticket" in blocker ? 2 : 1);
    assertEquals((await live(dir)).filter((j) => !j.startsWith(`${owner.pid} `)), [], "no other claim was admitted");
    await Deno.writeTextFile(`${dir}/times`, "e blocker\n", { append: true });
    await owner.release();
    const r = await w.done;
    assertEquals(r.code, 0);
    const t = await times(dir);
    assert.ok(t["export ./a"].s! > t.blocker.e!, "cue started after release");
    return r;
  } finally {
    await owner.release();
  }
};

Deno.test("a legacy holder record or ticket blocks like the lock", async (t) => {
  await t.step("legacy record", async () => {
    await blockedUntilRelease(/waiting: .*cue memory: 64 of 64 GB held/, { record: "0 cue" });
  });
  await t.step("legacy ticket", async () => {
    await blockedUntilRelease(/waiting: .*64 reserved by those ahead/, { ticket: "0 cue waiting" });
  });
});

Deno.test("a dead holder frees its memory", async () => {
  const r = await blockedUntilRelease(/waiting: .*cue memory: 64 of 64 GB held/, { record: "0 cue mem=64 cores=2" });
  assertMatch(r.stderr, /weight 0 of 6 \(cue memory 2\.5 GB/, "admitted once the holder was dead");
});

Deno.test("the cores of the claims add up too", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./a"], 4, 2);
  await prime(dir, ["export", "./b"], 4, 2);
  const env = { ...cueEnv, CUE_CORES: "6" };
  await using a = heldCue(dir, "./a", env);
  await a.observed(/fake cue started/);
  const b = start(dir, ["export", "./b"], env);
  await b.observed(/waiting: .*cue cores: 4 of 6 claimed/);
  // Elapsed time is the input here: the log must account for at least three seconds of contention.
  await new Promise((r) => setTimeout(r, 3000));
  await a.release();
  const [ra, rb] = await Promise.all([a.done, b.done]);
  assertEquals([ra.code, rb.code], [0, 0]);
  // The cache log's 7th column is the seconds waited: B's wait, inside its seconds taken (the 5th).
  const lines = (await Deno.readTextFile(`${dir}/.cache/pronto/cue-cache.log`)).split("\n").filter(Boolean).map((l) => l.split("\t"));
  assert.ok(lines.length >= 4, "the two primings and the two runs");
  lines.splice(0, lines.length - 2);
  assert.ok(lines.every((f) => f.length === 7), "seven columns");
  const waited = Math.max(...lines.map((f) => Number(f[6])));
  assert.ok(waited >= 3 && lines.some((f) => Number(f[6]) === waited && Number(f[4]) >= waited), `B waited ${waited} s of its own`);
});

Deno.test("the budget's rules: memAdmits, weightOf, the veto and a stuck holder", async () => {
  const slot = await import(new URL("../../harness/files/tests/slot.ts", import.meta.url).href);
  const { memAdmits, weightOf, vetoed, stuck } = slot;
  // The oldest ticket is admitted on an empty pool whatever it claims; otherwise held + ahead + claim fit.
  assertEquals(memAdmits(0, 0, 100, 64), true);
  assertEquals(memAdmits(20, 0, 20, 30), false);
  assertEquals(memAdmits(10, 0, 20, 30), true);
  assertEquals(memAdmits(0, 20, 20, 30), false, "tickets ahead reserve their room");
  assertEquals(memAdmits(0, 20, 5, 30), true);
  // A cue record without mem= claims the whole budget, no cores; one with it, what it says.
  assertEquals(weightOf("7 0 cue", 7, 64), { weight: 0, cue: true, mem: 64, cores: 0 });
  assertEquals(weightOf("7 0 cue mem=2.5 cores=4 in=3", 7, 64), { weight: 0, cue: true, mem: 2.5, cores: 4 });
  assertEquals(weightOf("7 2 mem=9", 7, 64), { weight: 2, cue: true, mem: 9, cores: 0 });
  assertEquals(weightOf("7 3", 7, 64), { weight: 3, cue: false, mem: 0, cores: 0 });
  assertEquals(weightOf("8 0 cue mem=2", 7, 64), { weight: 1, cue: false, mem: 0, cores: 0 }, "another pid's record is not this holder's");
  // The veto spares the head of the line on a pool holding no cue memory.
  assertEquals(vetoed(15, 20, false), true);
  assertEquals(vetoed(15, 20, true), false);
  assertEquals(vetoed(40, 20, false), false);
  assertEquals(vetoed(null, 20, false), false);
  // A holder whose child died more than 60 s ago holds nothing.
  assertEquals(stuck(0, 1e9), false);
  assertEquals(stuck(1e9 - 30_000, 1e9), false);
  assertEquals(stuck(1e9 - 61_000, 1e9), true);
});

Deno.test("a top-level cue that weighs cores holds its place on the cores' line while cue holders run beside it", async () => {
  const dir = await Deno.makeTempDir();
  await Deno.mkdir(`${dir}/pool`, { recursive: true });
  // A cue holder (so the old "no cue runs" condition is false) and a holder of the whole weight budget.
  const cueHolder = await holdRecord(dir, "0 cue mem=1 cores=1");
  const full = await hold(dir, 6);
  const env = { ...envOf(dir, poolEnv), CUE_MEM_GB: "64", CUE_CORES: "10" };
  const job = new Deno.Command(`${deno}/deno`, { args: ["run", "-A", "--no-config", "--no-lock", slotPath, "--weight", "2", "--mem", "1", "--cores-claim", "1", "--what", "dual", "--", "true"], cwd: dir, env, clearEnv: true, stdout: "piped", stderr: "piped" }).spawn();
  const done = job.output();
  try {
    const ticket = await until(async () => (await names(`${dir}/pool/queue`)).find((n) => /^[0-9]+-[0-9]+$/.test(n)), "its ticket on the cores' line");
    assert.ok(ticket.endsWith(`-${job.pid}`), `the ticket is the claim's: ${ticket}`);
    await full.release();
    const out = await done;
    assertEquals(out.code, 0, text(out.stderr));
  } finally {
    await full.release();
    await cueHolder.release();
    try { job.kill("SIGKILL"); } catch { /* done */ }
  }
});

Deno.test("an unknown id in a folder that only ran tiny evaluations still claims CUE_UNKNOWN_GB", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir, 64);
  const first = await run(dir, ["export", "./a"], { CUE_UNKNOWN_GB: "1" });
  assertEquals(first.code, 0);
  const folder = `${dir}/.cache/pronto/cue-mem/folder`;
  assert.ok((await names(folder)).length === 1, "the folder's peak was noted");
  assert.ok(Number((await Deno.readTextFile(`${folder}/${(await names(folder))[0]}`)).trim()) < 1, "and it is tiny");
  const second = await run(dir, ["export", "./b"], { CUE_UNKNOWN_GB: "3" });
  assertEquals(second.code, 0);
  assertMatch(second.stderr, /cue memory 3 GB/, "the folder's peak only raises the claim");
});

Deno.test("a ticket with an empty mem= reserves the whole budget, not nothing", async () => {
  await blockedUntilRelease(/waiting: .*64 reserved by those ahead/, { ticket: "0 mem= cores=0 broken" });
});

Deno.test("CUE_MIN_FREE_PCT vetoes a second claim beside a cue holder, and spares the head of an empty pool", async () => {
  if (Deno.build.os !== "darwin") return; // the veto reads kern.memorystatus_level
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await prime(dir, ["export", "./a"], 2, 2);
  const veto = { ...cueEnv, CUE_MIN_FREE_PCT: "101" };
  // The head of an empty pool is admitted whatever the machine has free.
  const lone = await run(dir, ["export", "./a"], veto);
  assertEquals(lone.code, 0, lone.stderr);
  assert.ok(!/waiting:/.test(lone.stderr), "the head of an empty pool did not wait");
  // With a cue holder, the memory fits but the veto holds the claim until the holder ends.
  await blockedUntilRelease(/waiting: .*of its memory free, under 101%/, { record: "0 cue mem=1 cores=1" }, veto);
});

Deno.test("PRONTO-894 review: a ticket's priority is a field of its own, no label can stand in it", async () => {
  const { ticketText, parseTicket } = await import(new URL("../../harness/files/tests/slot.ts", import.meta.url).href);
  const mk = (o: Record<string, unknown>) => ({ weight: 2, nested: false, release: false, what: "x", ...o });
  // A label that starts like the old marker, or like the new one, is an ordinary ticket's label.
  for (const what of ["release=1 gate", "release gate", "prio=release gate", "mem=5 cores=2 gate"]) {
    for (const cue of [false, true]) {
      const t = parseTicket(ticketText(mk({ what, ...(cue ? { mem: 3, cores: 1 } : {}) })));
      assertEquals([t.release, t.what, t.mem], [false, what, cue ? 3 : undefined], `label ${what}, cue ${cue}`);
    }
  }
  // A release's marker, with and without the cue fields, nested or not; the label comes back whole.
  assertEquals(parseTicket(ticketText(mk({ release: true, what: "release@gcp app" }))), { weight: 2, nested: false, mem: undefined, cores: undefined, release: true, marked: false, what: "release@gcp app" });
  assertEquals(parseTicket(ticketText(mk({ release: true, mem: 20, cores: 4 }))), { weight: 2, nested: false, mem: 20, cores: 4, release: true, marked: false, what: "x" });
  assertEquals(parseTicket(ticketText(mk({ nested: true, weight: 0, mem: 1, cores: 1 }))).nested, true);
  // Legacy tickets (#354's `release=1`, any before it) are ordinary.
  assertEquals(parseTicket("2 release=1 gate").release, false);
  assertEquals(parseTicket("2 mem=20 cores=4 release=1 gate").release, false);
  // An older copy's ticket whose label itself starts with `prio=release` reads as a release (releaseReal then bounds it).
  assertEquals(parseTicket("2 prio=release gate").release, true);
  assertEquals(parseTicket("2 mem=20 cores=4 prio=release gate").release, true);
  assertEquals(parseTicket("2 mem=20 cores=4 gate"), { weight: 2, nested: false, mem: 20, cores: 4, release: false, marked: false, what: "gate" });
  // A release needs a positive weight, a memory claim of weight 0 is no release even if marked.
  assertEquals(parseTicket("0 mem=20 cores=4 prio=release cue").release, false);
  assertEquals(parseTicket("prio=release cue").release, false, "no readable weight: a stack's, but the first word was no weight");
});

Deno.test("PRONTO-894 review: cueAhead keeps release and nested tickets, skips ordinary weighted ones for a release", async () => {
  const { cueAhead } = await import(new URL("../../harness/files/tests/slot.ts", import.meta.url).href);
  const older = [{ name: "a", weighted: true, release: false }, { name: "b", weighted: true, release: true }, { name: "c", weighted: false, release: false }];
  assertEquals(cueAhead(older, true).map((o: { name: string }) => o.name), ["b", "c"]);
  assertEquals(cueAhead(older, false).map((o: { name: string }) => o.name), ["a", "b", "c"], "any other claim reserves behind all");
});

// SLOT_TS names another copy of slot.ts for the cases that run it (to run them against an older file).
const slotUnderTest = Deno.env.get("SLOT_TS") ?? slotPath;
const slotRun = (dir: string, args: string[], more: Record<string, string> = {}) =>
  new Deno.Command(`${deno}/deno`, { args: ["run", "-A", "--no-config", "--no-lock", slotUnderTest, ...args], cwd: dir, env: envOf(dir, more), clearEnv: true, stdout: "piped", stderr: "piped" }).spawn();
const within = async <T>(p: Promise<T>, ms: number) => {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try { return await Promise.race([p, new Promise<null>((r) => (timer = setTimeout(() => r(null), ms)))]); }
  finally { clearTimeout(timer); }
};

Deno.test("PRONTO-894 review: two cue claims that fit alone but not together do not deadlock a release against an older ordinary ticket", async () => {
  // 20 GB each under 30: the older ordinary weighted ticket waits for the release (which holds the machine), so
  // the release must not wait for the memory that ticket reserves while it waits.
  const dir = await Deno.makeTempDir();
  await Deno.mkdir(`${dir}/pool/cue-queue`, { recursive: true });
  const owner = await hold(dir, 0);
  await Deno.writeTextFile(`${dir}/pool/cue-queue/000000000000001-${owner.pid}-w`, "2 mem=20 cores=1 prio=normal older gate cue");
  const job = slotRun(dir, ["--weight", "2", "--mem", "20", "--cores-claim", "1", "--what", "release cue", "--", "true"],
    { STACK_BUDGET: "6", CUE_MEM_GB: "30", CUE_CORES: "10", STACK_PRIORITY: "release", STACK_WAIT_MINUTES: "1" });
  const done = job.output();
  try {
    const out = await within(done, 20_000);
    assert.ok(out !== null, "the release was admitted, not left waiting for the older ticket");
    assertEquals(out.code, 0, text(out.stderr));
  } finally {
    try { job.kill("SIGKILL"); } catch { /* done */ }
    await owner.release();
  }
});

// A `ps` on the PATH that does what `script` says, ahead of the system's.
const fakePs = async (dir: string, script: string) => {
  await Deno.mkdir(`${dir}/bin`, { recursive: true });
  await Deno.writeTextFile(`${dir}/bin/ps`, `#!/bin/sh\n${script}\n`);
  await Deno.chmod(`${dir}/bin/ps`, 0o755);
};
for (const [what, script] of [["exits 1 and prints nothing", "exit 1"], ["prints a non-C date", 'echo "qui 19 nov 10:00:00 2026"']]) {
  Deno.test(`PRONTO-894 review: a ps that ${what} does not fail claims while a live release waits: they wait, a weight-0 claim runs, nothing is left`, async () => {
    const dir = await Deno.makeTempDir();
    await fakePs(dir, script);
    await Deno.mkdir(`${dir}/pool/queue`, { recursive: true });
    const release = await hold(dir, 0);
    const ticketName = `${String(Date.now()).padStart(15, "0")}-${release.pid}`;
    await Deno.writeTextFile(`${dir}/pool/queue/${ticketName}`, "6 prio=release rehearsal");
    const env = { STACK_BUDGET: "6", STACK_WAIT_MINUTES: "1", CUE_MEM_GB: "30", CUE_CORES: "10" };
    const weighted = slotRun(dir, ["--weight", "2", "--what", "gate", "--", "true"], env);
    const weightedDone = weighted.output();
    try {
      // A weight-0 claim (cue memory alone) is not held.
      const zero = slotRun(dir, ["--weight", "0", "--mem", "1", "--cores-claim", "1", "--what", "cue", "--", "true"], env);
      const z = await within(zero.output(), 20_000);
      assert.ok(z !== null, "the weight-0 claim was admitted");
      assertEquals(z.code, 0, text(z.stderr));
      // The weighted claim waits, held by the release: it has not ended, and has not errored.
      assertEquals(await within(weightedDone, 3000), null, "the weighted claim is still waiting");
      // The release ends: its ticket's process is gone, and the waiter goes through.
      await release.release();
      const w = await within(weightedDone, 20_000);
      assert.ok(w !== null, "the weighted claim ran once the release ended");
      assertEquals(w.code, 0, text(w.stderr));
      assertMatch(text(w.stderr), /waiting: held: a release \(rehearsal, pid [0-9]+\) waits for it/);
      assert.ok(!/cannot be read|did not run/.test(text(w.stderr)) || /counted as a release/.test(text(w.stderr)), "a ps that cannot be read is logged, not thrown");
      assertEquals(await names(`${dir}/pool/queue`), [], "no ticket left in the cores' line");
      assertEquals(await names(`${dir}/pool/cue-queue`), [], "no ticket left in the cue line");
      assert.ok(!(await names(`${dir}/pool`)).includes(".choosing"), "no .choosing lock left");
    } finally {
      try { weighted.kill("SIGKILL"); } catch { /* done */ }
      await release.release();
    }
  });
}

Deno.test("PRONTO-894 review: only a queue not yet made reads as empty", async () => {
  const { readQueue } = await import(new URL("../../harness/files/tests/slot.ts", import.meta.url).href);
  const dir = await Deno.makeTempDir();
  assertEquals(await readQueue(`${dir}/nobody-queued`), [], "not yet created: empty");
  await Deno.mkdir(`${dir}/q`);
  await Deno.writeTextFile(`${dir}/q/000-1`, "1 x");
  assertEquals((await readQueue(`${dir}/q`)).map((e: Deno.DirEntry) => e.name), ["000-1"]);
  await Deno.writeTextFile(`${dir}/file`, "not a directory");
  await assert.rejects(readQueue(`${dir}/file`), "a path that is no directory is an error, not an empty line");
  if (Deno.build.os !== "windows" && Deno.uid() !== 0) {
    await Deno.mkdir(`${dir}/denied`);
    await Deno.chmod(`${dir}/denied`, 0o000);
    try { await assert.rejects(readQueue(`${dir}/denied`), "an unreadable queue is an error, not an empty line"); }
    finally { await Deno.chmod(`${dir}/denied`, 0o700); }
  }
});

Deno.test("PRONTO-894 review: ps's C date is parsed by hand; a live release whose start is unreadable is reported, not thrown", async () => {
  const { psStart, parseLstart } = await import(new URL("../../harness/files/tests/slot.ts", import.meta.url).href);
  const t = new Date(2026, 10, 19, 10, 0, 0).getTime();
  assertEquals(parseLstart("Thu Nov 19 10:00:00 2026\n"), t);
  assertEquals(parseLstart("Mon Nov  9 08:05:01 2026"), new Date(2026, 10, 9, 8, 5, 1).getTime(), "a day under 10 is padded with a space");
  for (const bad of ["qui 19 nov 10:00:00 2026", "", "garbage", "Thu Xyz 19 10:00:00 2026"]) assert.ok(Number.isNaN(parseLstart(bad)), bad);
  assertEquals(psStart({ out: "Thu Nov 19 10:00:00 2026\n", ok: true }, 7, true), { at: t });
  // Exited: stale, whatever ps said.
  assertEquals(psStart({ out: "", ok: false }, 7, false), { gone: true });
  assertEquals(psStart({ out: "", ok: false, error: "ps did not run: spawn" }, 7, false), { gone: true });
  assertEquals(psStart({ out: "garbage", ok: true }, 7, false), { gone: true });
  // Alive and unreadable: the cause, naming the pid (the caller counts it a release and says so once).
  const un = (ps: { out: string; ok: boolean; error?: string }) => (psStart(ps, 4242, true) as { unreadable: string }).unreadable;
  assertMatch(un({ out: "", ok: false, error: "ps did not run: EPERM" }), /pid 4242.*EPERM/);
  assertMatch(un({ out: "", ok: false }), /pid 4242.*ps failed/);
  assertMatch(un({ out: "qui 19 nov 10:00:00 2026\n", ok: true }), /pid 4242.*"qui 19 nov/);
});

Deno.test("PRONTO-894 review: an unreadable queue is a wait reason, not an error, and the claim goes through once it can be read", async () => {
  if (Deno.uid() === 0) return; // root reads a 000 directory
  const dir = await Deno.makeTempDir();
  await Deno.mkdir(`${dir}/pool/cue-queue`, { recursive: true });
  await Deno.chmod(`${dir}/pool/cue-queue`, 0o000);
  const job = slotRun(dir, ["--weight", "2", "--what", "gate", "--", "true"], { STACK_BUDGET: "6", STACK_WAIT_MINUTES: "1" });
  const done = job.output();
  try {
    assertEquals(await within(done, 3000), null, "it waits: nothing admitted on a queue it cannot read, and no error");
    await Deno.chmod(`${dir}/pool/cue-queue`, 0o700);
    const out = await within(done, 20_000);
    assert.ok(out !== null, "admitted once the queue can be read");
    assertEquals(out.code, 0, text(out.stderr));
    assertMatch(text(out.stderr), /waiting: queue unreadable: .*cue-queue/);
    assertEquals(await names(`${dir}/pool/queue`), []);
    assert.ok(!(await names(`${dir}/pool`)).includes(".choosing"), "no .choosing lock left");
  } finally {
    try { job.kill("SIGKILL"); } catch { /* done */ }
    await Deno.chmod(`${dir}/pool/cue-queue`, 0o700).catch(() => {});
  }
});

// A Mac whose plain `cue` is the budget's front door (machine/cue-plain at Homebrew's name, its keg beside it): `prefix/bin/cue` and
// `prefix/opt/cue/bin/cue`, the keg a fake that says it is the keg. The budget's own folder stands first on the PATH, as mise puts it.
const plainMac = async (dir: string, keg = true) => {
  await Deno.mkdir(`${dir}/prefix/bin`, { recursive: true });
  await Deno.copyFile(new URL("../cue-plain", import.meta.url).pathname, `${dir}/prefix/bin/cue`);
  await Deno.chmod(`${dir}/prefix/bin/cue`, 0o755);
  if (keg) {
    await Deno.mkdir(`${dir}/prefix/opt/cue/bin`, { recursive: true });
    await Deno.writeTextFile(`${dir}/prefix/opt/cue/bin/cue`, `#!/bin/sh\necho "keg cue $*"\n`);
    await Deno.chmod(`${dir}/prefix/opt/cue/bin/cue`, 0o755);
  }
};
const sysPath = "/usr/bin:/bin:/usr/sbin:/sbin";

Deno.test("with the plain cue installed and no pinned cue, the keg beside the plain cue runs, through the budget", async () => {
  const dir = await Deno.makeTempDir();
  await plainMac(dir);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/prefix/bin:${deno}:${sysPath}`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assertMatch(r.stdout, /^keg cue export \.\/spec/);
  assertMatch(r.stderr, /slot: cue /, "claimed from the pool: not run unbudgeted");
});

Deno.test("a pinned cue ahead of the plain cue still wins", async () => {
  const dir = await Deno.makeTempDir();
  await plainMac(dir);
  await fake(dir);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/bin:${dir}/prefix/bin:${deno}:${sysPath}`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assertMatch(r.stdout, /^real cue export \.\/spec/);
});

Deno.test("with the plain cue but no keg and no pin, it stops with 127 and says so, never running a cue unbudgeted", async () => {
  const dir = await Deno.makeTempDir();
  await plainMac(dir, false);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/prefix/bin:${deno}:${sysPath}`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 127);
  assertMatch(r.stderr, /no cue on PATH beside the budget's wrappers/);
  assertEquals(r.stdout, "");
});

Deno.test("on a PATH without /sbin and /usr/sbin (cron's) the wrapper learns under a real id and prints no missing tool", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/bin:${deno}:/usr/bin:/bin`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assert.ok(!/command not found|Failed to spawn/.test(r.stderr), r.stderr);
  const names = (await Array.fromAsync(Deno.readDir(`${dir}/.cache/pronto/cue-mem`))).filter((e) => e.isFile && !/\.(cores|secs)$/.test(e.name)).map((e) => e.name);
  assertEquals(names.length, 1);
  assertMatch(names[0], /^[0-9a-f]{32}$/, "the learned peak's id is the md5 of its key");
});

Deno.test("slot.ts reads the memory level and names a listener on a PATH without /usr/sbin, and a tool that cannot start gives the fallback, no crash", async () => {
  const probe = `const s = await import(${JSON.stringify(new URL("../slot.ts", import.meta.url).href)});
    console.log(JSON.stringify({ level: await s.freeMemoryPct(), listeners: await s.listeningOn([1]), missing: await s.runOut("/nonexistent/tool", []) }))`;
  const o = await new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", "--no-lock", probe], env: { PATH: "/usr/bin:/bin", HOME: await Deno.makeTempDir() }, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
  assertEquals(o.code, 0, new TextDecoder().decode(o.stderr));
  const r = JSON.parse(new TextDecoder().decode(o.stdout));
  if (Deno.build.os === "darwin") assert.ok(r.level >= 0 && r.level <= 100, `the level read as ${r.level}`);
  else assertEquals(r.level, null);
  assertEquals(r.missing, "", "a tool that cannot be started answers nothing");
  assertEquals(r.listeners.map((l: { port: number }) => l.port), [1], "listeningOn names what it can and shows the port alone otherwise");
});

Deno.test("a plain cue without a keg ahead of one with a keg is passed over", async () => {
  const dir = await Deno.makeTempDir();
  await plainMac(dir, false);
  await Deno.rename(`${dir}/prefix`, `${dir}/nokeg`);
  await plainMac(dir);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/nokeg/bin:${dir}/prefix/bin:${deno}:${sysPath}`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assertMatch(r.stdout, /^keg cue export \.\/spec/);
});

// A stand-in deno a test puts on the PATH (a script that prints something of its own) is no runtime: the budget and the
// export cache run on a real deno, found behind it, so what cue answers does not depend on what a test fakes.
const standIn = async (dir: string) => {
  await Deno.mkdir(`${dir}/standin`, { recursive: true });
  await Deno.writeTextFile(`${dir}/standin/deno`, `#!/bin/sh\necho "stand-in deno $*"\nexit 0\n`);
  await Deno.chmod(`${dir}/standin/deno`, 0o755);
};

Deno.test("a stand-in deno first on the PATH changes nothing: cue's output returns and the evaluation is still claimed", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await standIn(dir);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/bin:${dir}/standin:${deno}:${sysPath}`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assertMatch(r.stdout, /^real cue export \.\/spec/);
  assert.ok(!/stand-in/.test(r.stdout + r.stderr), r.stdout + r.stderr);
  assertMatch(r.stderr, /slot: cue /, "claimed from the pool: not run unbudgeted");
});

Deno.test("with only a stand-in deno on the PATH, the deno mise installed is the runtime", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await standIn(dir);
  await Deno.mkdir(`${dir}/.local/share/mise/installs/github-denoland-deno/2.5.0`, { recursive: true });
  await Deno.symlink(Deno.execPath(), `${dir}/.local/share/mise/installs/github-denoland-deno/2.5.0/deno`);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/bin:${dir}/standin:${sysPath}`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assertMatch(r.stdout, /^real cue export \.\/spec/);
  assertMatch(r.stderr, /slot: cue /, "claimed from the pool: not run unbudgeted");
});

Deno.test("with no real deno anywhere, cue runs as asked and says it is unbudgeted", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await standIn(dir);
  const r = await run(dir, ["export", "./spec"], { PATH: `${runtime}:${dir}/bin:${dir}/standin:${sysPath}`, CUE_UNKNOWN_GB: "1" });
  assertEquals(r.code, 0, r.stderr);
  assertMatch(r.stdout, /^real cue export \.\/spec/);
  assertMatch(r.stderr, /no deno for the memory budget; running unbudgeted/);
});

// The cue guard (machine/guard) kills a cue with SIGKILL and logs the line after it, with the ancestors of the process it killed
// (anc=). The fake cue here does both to itself: the line first, naming its ancestors as the process table does (the wrapper is
// among them), or another wrapper's, or from before this run, or no line at all; then SIGKILL.
type Line = "own" | "other" | "stale" | "none" | "alone" | "rounded" | "only";
const guardKilled = async (dir: string, line: Line) => {
  await Deno.mkdir(`${dir}/bin`, { recursive: true });
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh
p=$$; anc=
for i in 1 2 3 4 5 6 7 8; do p=$(ps -o ppid= -p $p | tr -d ' '); [ "\${p:-0}" -gt 1 ] || break; anc="$anc\${anc:+,}$p"; done
[ ${line === "other" ? 1 : 0} = 1 ] && anc=999999,999998
t=$(date +%s); [ ${line === "stale" ? 1 : 0} = 1 ] && t=$((t - 3600))
[ ${line === "none" ? 1 : 0} = 1 ] || echo "2027-01-15T09:30:00-0300 t=$t stopped pid=$$ reason=memory count=${line === "only" ? 1 : 3} totalGiB=${line === "alone" ? "50.0" : line === "rounded" ? "44.4" : line === "only" ? "44.1" : "47.4"} limitGiB=44.0 workerGiB=${line === "alone" ? "50.0" : line === "rounded" ? "44.0" : line === "only" ? "44.1" : "9.0"} ppid=1 anc=$anc cwd=\"/x\" cmd=\"cue vet\"" >> "${dir}/guard.log"
kill -9 $$
`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
};
// `time` (the run outside the pool) reports a killed child as exit 1; the claimed run exits 137, as a killed process does.
const killedCode = (path: string) => path === "claimed" ? 137 : Deno.build.os === "darwin" ? 1 : 137;

for (const [path, env] of [["claimed", { CUE_UNKNOWN_GB: "1" }], ["direct", {}]] as const) {
  // A fresh folder per case: what the first run learned would send the next down the other path.
  const fresh = async () => {
    const dir = await Deno.makeTempDir();
    await fake(dir);
    if (path === "direct") await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" }); // learned small: the next one is run at once
    return dir;
  };

  Deno.test(`a cue the guard stopped says so on stderr, and keeps the exit code it had (${path} path)`, async () => {
    const dir = await fresh();
    await guardKilled(dir, "own");
    const r = await run(dir, ["vet", "./spec"], { ...env, CUE_GUARD_LOG: `${dir}/guard.log` });
    assertEquals(r.code, killedCode(path), r.stderr);
    assertMatch(r.stderr, /cue: stopped by the cue guard \(dev\.pronto\.cue-guard, log .*\/guard\.log\): the cues on this Mac together held 47\.4 GiB, over its limit of 44\.0 GiB \(memory\), and this one held 9\.0 GiB\. The exit code stays as the run had it; run it again when other evaluations have finished\./);
  });

  // The log rounds to a tenth of a GiB: a run of 44.0 beside a limit of 44.0 held the limit, and the only cue stopped did it alone.
  for (const line of ["alone", "rounded", "only"] as const) {
    Deno.test(`a cue that alone held the limit is not told to run again, but that it needs a higher limit: ${line} (${path} path)`, async () => {
      const dir = await fresh();
      await guardKilled(dir, line);
      const r = await run(dir, ["vet", "./spec"], { ...env, CUE_GUARD_LOG: `${dir}/guard.log` });
      assertEquals(r.code, killedCode(path), r.stderr);
      assertMatch(r.stderr, /cue: stopped by the cue guard \(dev\.pronto\.cue-guard, log .*\/guard\.log\): this evaluation alone held \d\d\.\d GiB, which reaches the guard's limit of 44\.0 GiB, so running it again stops it again\. It needs a higher limit with the virtual machines off \(PRONTO-4905\)\./);
      assertEquals(r.stderr.includes("run it again when"), false, r.stderr);
    });
  }

  for (const line of ["other", "stale", "none"] as const) {
    Deno.test(`a kill the guard did not cause is not blamed on it: ${line === "other" ? "another run's line" : line === "stale" ? "a line from before this run" : "no line"} (${path} path)`, async () => {
      const dir = await fresh();
      await guardKilled(dir, line);
      const r = await run(dir, ["vet", "./spec"], { ...env, CUE_GUARD_LOG: `${dir}/guard.log` });
      assertEquals(r.code, killedCode(path), r.stderr);
      assertEquals(r.stderr.includes("cue guard"), false, r.stderr);
    });
  }
}

Deno.test("a failing cue that no guard touched pays nothing for the guard's log", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" });
  await Deno.writeTextFile(`${dir}/guard.log`, "old\n");
  await Deno.utime(`${dir}/guard.log`, new Date(0), new Date(0));
  await Deno.writeTextFile(`${dir}/bin/cue`, "#!/bin/sh\nexit 1\n");
  const t0 = performance.now();
  const r = await run(dir, ["vet", "./spec"], { CUE_GUARD_LOG: `${dir}/guard.log` });
  assertEquals(r.code, 1);
  assertEquals(r.stderr.includes("cue guard"), false);
  assert.ok(performance.now() - t0 < 1500, "no wait for a line that cannot be there");
});

// A run that ends by a signal leaves one line in cue-signals.log and says so; an exit of 1 is no signal, a run that does not fail is not looked at.
const signalKilled = async (dir: string, sig: string) => {
  await Deno.mkdir(`${dir}/bin`, { recursive: true });
  await Deno.writeTextFile(`${dir}/bin/cue`, sig === "none" ? "#!/bin/sh\nexit 1\n" : `#!/bin/sh\nkill -${sig} $$\n`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
};
for (const [path, env] of [["claimed", { CUE_UNKNOWN_GB: "1" }], ["direct", {}]] as const) {
  for (const sig of ["TERM", "SEGV", "KILL"]) {
    // Outside the pool `time` reports a SIGKILL as exit 1; its own "command terminated abnormally" tells it from a failure.
    Deno.test(`a run ended by ${sig} is logged and said on stderr, exit code kept (${path} path)`, async () => {
      const dir = await Deno.makeTempDir();
      await fake(dir);
      if (path === "direct") await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" });
      await signalKilled(dir, sig);
      const r = await run(dir, ["vet", "./spec"], { ...env, CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: `${dir}/signals.log`, CUE_WATCHDOG_DIR: `${dir}/wd` });
      const text = await Deno.readTextFile(`${dir}/signals.log`).catch(() => "");
      const code = ({ TERM: 143, SEGV: 139, KILL: path === "direct" && Deno.build.os === "darwin" ? 1 : 137 } as Record<string, number>)[sig];
      assertEquals(r.code, code, r.stderr);
      assertMatch(r.stderr, new RegExp(`cue: ended by signal ${sig} \\(exit ${code}\\)`));
      const lines = text.trim().split("\n");
      assertEquals(lines.length, 1, text);
      const f = lines[0].split("\t");
      assertEquals(f.length, 10, text);
      assertMatch(f[0], /^\d+$/); assertMatch(f[1], /^\d{4}-\d\d-\d\dT/);
      assertMatch(f[2], /^\d+$/); assertEquals(f[3], sig);
      assertMatch(f[4], new RegExp(`${dir.split("/").pop()}$`));
      assertEquals(f[5], "vet ./spec");
      assertMatch(f[6], /^\d+:/, "its parents");
      assertEquals(f[8], "none"); assertEquals(f[9], "no");
      assertEquals((await Deno.stat(`${dir}/signals.log`)).mode! & 0o777, 0o600, "arguments can hold values: the log is the user's alone");
    });
  }
}

Deno.test("the watchdog's marker written during the run is in the line, and a run the guard stopped says it in the guard's words only", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await signalKilled(dir, "KILL");
  await Deno.mkdir(`${dir}/wd/killed`, { recursive: true });
  await Deno.writeTextFile(`${dir}/wd/killed/4242`, "total 9.5\n");
  const r = await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: `${dir}/signals.log`, CUE_WATCHDOG_DIR: `${dir}/wd` });
  assertEquals(r.code, 137);
  assertEquals((await Deno.readTextFile(`${dir}/signals.log`)).split("\t")[8], "4242:total");
  const gd = await Deno.makeTempDir(); // a folder of its own: what the first run learned would send this one outside the pool
  await fake(gd);
  await guardKilled(gd, "own");
  const g = await run(gd, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_GUARD_LOG: `${gd}/guard.log`, CUE_SIGNAL_LOG: `${gd}/signals2.log`, CUE_WATCHDOG_DIR: `${gd}/none` });
  assertMatch(g.stderr, /stopped by the cue guard/);
  assertEquals(g.stderr.includes("ended by signal"), false, g.stderr);
  assertEquals((await Deno.readTextFile(`${gd}/signals2.log`)).trim().split("\t")[9], "guard");
});

Deno.test("a watchdog marker is found by the pid of the cue that was killed, after slot.ts has read it for its retry", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await Deno.mkdir(`${dir}/wd/killed`, { recursive: true });
  // The fake cue writes the marker the watchdog would, named by its own pid, and is killed.
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh\nprintf 'total 9.5\\n' > "${dir}/wd/killed/$$"\nkill -9 $$\n`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
  const r = await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: `${dir}/signals.log`, CUE_WATCHDOG_DIR: `${dir}/wd` });
  assertEquals(r.code, 137, r.stderr);
  const names: string[] = [];
  for await (const e of Deno.readDir(`${dir}/wd/killed`)) names.push(e.name);
  assert.ok(names.some((n) => n.endsWith(".read")), `slot.ts renamed a marker it read: ${names}`);
  const lines = (await Deno.readTextFile(`${dir}/signals.log`)).trim().split("\n");
  assertMatch(lines[lines.length - 1].split("\t")[8], /^\d+:total/, lines.join("|"));
});

Deno.test("the newest markers are the ones in the line: the run's own is there beside eight older ones", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await Deno.mkdir(`${dir}/wd/killed`, { recursive: true });
  for (let i = 0; i < 8; i++) { const f = `${dir}/wd/killed/${900000 + i}.read`; await Deno.writeTextFile(f, "total 1\n"); await Deno.utime(f, new Date(Date.now() - 20000 - i * 1000), new Date(Date.now() - 20000 - i * 1000)); }
  await Deno.writeTextFile(`${dir}/bin/cue`, `#!/bin/sh\nsleep 1\nprintf 'over 9.5\\n' > "${dir}/wd/killed/$$"\nkill -9 $$\n`);
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
  for (let k = 0; k < 3; k++) {
    await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: `${dir}/signals.log`, CUE_WATCHDOG_DIR: `${dir}/wd` });
    const last = (await Deno.readTextFile(`${dir}/signals.log`)).trim().split("\n").pop()!.split("\t")[8];
    assert.ok(/(^| )\d+:over/.test(last), `the run's own marker is in: ${last}`);
  }
});

Deno.test("outside the pool, a caller with stderr closed still gets its run", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" });
  const o = await new Deno.Command("sh", { args: ["-c", '"$0" vet ./spec 2>&-', wrapper], cwd: dir, clearEnv: true, stdin: "null", stdout: "piped", stderr: "null",
    env: { PATH: `${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: dir, STACK_POOL: `${dir}/pool`, CUE_MIN_FREE_PCT: "0" } }).output();
  assertEquals(o.code, 0);
  assertMatch(new TextDecoder().decode(o.stdout), /^real cue vet \.\/spec/);
});

for (const [path, env] of [["claimed", { CUE_UNKNOWN_GB: "1" }], ["direct", {}]] as const) {
  for (const sig of ["TERM", "HUP", "INT"]) {
    Deno.test(`a ${sig} to the wrapper is logged as that signal, sent to the wrapper (${path} path)`, async () => {
      const dir = await Deno.makeTempDir();
      await fake(dir);
      if (path === "direct") await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" });
      await fake(dir, 0, 30);
      const before = (await Deno.readTextFile(`${dir}/times`).catch(() => "")).split("\n").length;
      const child = new Deno.Command(wrapper, { args: ["vet", "./spec"], cwd: dir, clearEnv: true, stdin: "null", stdout: "null", stderr: "null", // not piped: the fake's own sleep outlives it and would hold a pipe open
        env: { PATH: `${runtime}:${dir}/bin:${deno}:/usr/bin:/bin:/usr/sbin:/sbin`, HOME: dir, STACK_POOL: `${dir}/pool`, CUE_MIN_FREE_PCT: "0", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: `${dir}/signals.log`, ...env } }).spawn();
      for (let i = 0; i < 100 && (await Deno.readTextFile(`${dir}/times`).catch(() => "")).split("\n").length <= before; i++) await new Promise((r) => setTimeout(r, 100)); // until this fake cue has started
      child.kill(`SIG${sig}` as Deno.Signal);
      const out = await child.status;
      const log = await Deno.readTextFile(`${dir}/signals.log`).catch(() => "");
      assertMatch(log.split("\t")[3] ?? "", new RegExp(`^${sig}\\(sent-to-the-wrapper\\)$`), `${out.code} ${log}`);
    });
  }
}

Deno.test("the log is the user's alone after a rotation, an older wide one is narrowed, the parents list is whole, and SIGPIPE leaves no line", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await signalKilled(dir, "KILL");
  const log = `${dir}/signals.log`;
  await Deno.writeTextFile(log, "x".repeat(1100000), { mode: 0o644 });
  await Deno.chmod(log, 0o644);
  const r = await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: log });
  assertEquals(r.code, 137);
  assertEquals((await Deno.stat(log)).mode! & 0o777, 0o600, "the new log");
  assertEquals((await Deno.stat(`${log}.1`)).mode! & 0o777, 0o600, "the rotated one is narrowed too");
  const parents = (await Deno.readTextFile(log)).trim().split("\t")[6].split(" ");
  assert.ok(parents.length >= 3 && parents.every((x) => /^\d+:\S+/.test(x)), parents.join(" "));
  await signalKilled(dir, "PIPE");
  await Deno.remove(log);
  const p = await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: log });
  assertEquals(p.code, 141);
  assertEquals(await Deno.stat(log).then(() => true, () => false), false);
  assertEquals(p.stderr.includes("ended by signal"), false);
});

Deno.test("an exported timekilled does not make a passing run a killed one, and a log that cannot be written is not said to be there", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  const ok = await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", timekilled: "1", CUE_SIGNAL_LOG: `${dir}/signals.log` });
  assertEquals(ok.code, 0);
  assertEquals(await Deno.stat(`${dir}/signals.log`).then(() => true, () => false), false);
  await signalKilled(dir, "KILL");
  const bad = await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_GUARD_LOG: `${dir}/none.log`, CUE_SIGNAL_LOG: "/dev/null/x/signals.log" });
  assertEquals(bad.code, Deno.build.os === "darwin" ? 1 : 137, bad.stderr); // learned small by the run above: outside the pool
  assertMatch(bad.stderr, /cue: ended by signal KILL \(exit \d+\); the line for it could not be written/);
});

Deno.test("an ordinary failure and a success leave no signal line", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await signalKilled(dir, "none");
  const r = await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1", CUE_SIGNAL_LOG: `${dir}/signals.log` });
  assertEquals(r.code, 1);
  assertEquals(await Deno.stat(`${dir}/signals.log`).then(() => true, () => false), false);
});

Deno.test("outside the pool the caller's stderr is cue's own, whole and in order, and a cue that fails by itself is not taken for a killed one", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await run(dir, ["vet", "./spec"], { CUE_UNKNOWN_GB: "1" }); // learned small: the next runs go outside the pool
  // It even prints time's own words: they are cue's, in the caller's stderr, and prove nothing.
  await Deno.writeTextFile(`${dir}/bin/cue`, "#!/bin/sh\necho one >&2\necho 'time: command terminated abnormally' >&2\necho three >&2\nexit 1\n");
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
  const r = await run(dir, ["vet", "./spec"], { CUE_SIGNAL_LOG: `${dir}/signals.log`, CUE_GUARD_LOG: `${dir}/none.log` });
  assertEquals(r.code, 1);
  assertEquals(r.stderr, "one\ntime: command terminated abnormally\nthree\n");
  assertEquals(await Deno.stat(`${dir}/signals.log`).then(() => true, () => false), false);
});

Deno.test("outside the pool, a killed export (the branch with the output kept) is logged too, and its stderr comes through", async () => {
  const dir = await Deno.makeTempDir();
  await fake(dir);
  await run(dir, ["export", "./spec", "--out", "json"], { CUE_UNKNOWN_GB: "1" });
  await Deno.writeTextFile(`${dir}/bin/cue`, "#!/bin/sh\necho partial\necho before >&2\nkill -9 $$\n");
  await Deno.chmod(`${dir}/bin/cue`, 0o755);
  const r = await run(dir, ["export", "./spec", "--out", "json"], { CUE_SIGNAL_LOG: `${dir}/signals.log`, CUE_GUARD_LOG: `${dir}/none.log` });
  assertMatch(r.stderr, /^before\n/);
  assertEquals(r.stderr.includes("slot:"), false, "run outside the pool");
  assertMatch(r.stderr, /cue: ended by signal KILL/);
  assertEquals((await Deno.readTextFile(`${dir}/signals.log`)).split("\t")[3], "KILL");
});
