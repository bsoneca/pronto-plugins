// STACK_PORT_BASE and STACK_SLOTS (slot.ts, PRONTO-2270): where slot 1's ports start and how many slots there are.
import { strict as assert } from "node:assert";
import { doorOf, layout, portConfig, recordedDoor } from "../slot.ts";

const slotUrl = new URL("../slot.ts", import.meta.url).href;
const run = async (env: Record<string, string>, code: string) => {
  // A script file run with `deno run`, flags first: the ci deno rejects `-A` after `eval`.
  const script = Deno.makeTempFileSync({ suffix: ".ts" });
  Deno.writeTextFileSync(script, code);
  const o = await new Deno.Command(Deno.execPath(), {
    args: ["run", "--no-config", "--no-lock", "-A", script],
    env: { ...env, STACK_POOL: Deno.makeTempDirSync() }, stdout: "piped", stderr: "piped", clearEnv: false,
  }).output();
  Deno.removeSync(script);
  return { ok: o.success, out: new TextDecoder().decode(o.stdout).trim(), err: new TextDecoder().decode(o.stderr) };
};
// The host's ephemeral ports are a parameter, so these hold on any OS: macOS's, and stock Ubuntu's.
const MAC = { lo: 49152, hi: 65535 }, LINUX = { lo: 32768, hi: 60999 };
const compose = "a: ${DB_PORT:-5432}\nb: ${CADDY_DOOR_PORT:-8080}\n";

Deno.test("unset, empty and blank keep 33000 and 160 slots, silently", () => {
  const warned: string[] = [];
  for (const v of [undefined, "", " "]) assert.deepEqual(portConfig(v, v, (m) => warned.push(m), MAC), { base: 33000, slots: 160 });
  assert.deepEqual(warned, []);
  assert.equal(doorOf(1, 33000), 33000);
  assert.equal(doorOf(3, 33000), 33200);
});

Deno.test("a padded valid base is accepted; the window can be split", () => {
  assert.deepEqual(portConfig("  40000 ", " 80 "), { base: 40000, slots: 80 });
  assert.deepEqual(portConfig("33000", "80"), { base: 33000, slots: 80 });
  assert.deepEqual(portConfig("41000", "80"), { base: 41000, slots: 80 });
  assert.equal(doorOf(80, 33000) + 99, 40999);
  assert.equal(portConfig("32768", undefined).base, 32768);
  assert.equal(portConfig("49536", "160").base, 49536);
});

Deno.test("bad bases and slot counts are refused", () => {
  for (const v of ["abc", "33000.5", "-1", "1e4", "1024", "32767", "65001", "65535", "0x9000"])
    assert.throws(() => portConfig(v, undefined), /STACK_PORT_BASE/, v);
  assert.throws(() => portConfig("49537", "160"), /STACK_PORT_BASE/);
  assert.throws(() => portConfig("60000", "80"), /STACK_PORT_BASE/); // 60000 + 7999 > 65535
  assert.doesNotThrow(() => portConfig("57536", "80"));
  for (const v of ["0", "161", "-1", "x", "1.5"]) assert.throws(() => portConfig(undefined, v), /STACK_SLOTS/, v);
});

Deno.test("a range crossing 49152 warns", () => {
  const warned: string[] = [];
  portConfig("49000", "80", (m) => warned.push(m), MAC);
  assert.equal(warned.length, 1);
  assert.match(warned[0], /49152/);
  portConfig("33000", "160", (m) => warned.push(m), MAC);
  assert.equal(warned.length, 1);
});

Deno.test("on a Linux host the defaults move past the ephemeral ports (PRONTO-3844)", () => {
  assert.deepEqual(portConfig(undefined, undefined, undefined, LINUX), { base: 61000, slots: 45 });
  assert.deepEqual(portConfig(undefined, "20", undefined, LINUX), { base: 61000, slots: 20 });
  assert.deepEqual(portConfig("63200", "23", undefined, LINUX), { base: 63200, slots: 23 });
  // Slots asked for that do not fit above the range, or a range that leaves none, are refused rather than given doors past 65535.
  assert.throws(() => portConfig(undefined, "80", undefined, LINUX), /leave no room for 80 slots/);
  assert.throws(() => portConfig(undefined, undefined, undefined, { lo: 1024, hi: 65535 }), /leave no room for 160 slots/);
  // A base set by hand keeps its 160 slots (and is refused as before when they do not fit); inside the range it warns.
  assert.throws(() => portConfig("61000", undefined, undefined, LINUX), /STACK_PORT_BASE/);
  const warned: string[] = [];
  assert.deepEqual(portConfig("33000", undefined, (m) => warned.push(m), LINUX), { base: 33000, slots: 160 });
  assert.match(warned[0], /into this host's ephemeral ports 32768-60999/);
});

Deno.test("the base and the slots a slot exports read back to the same window (PRONTO-3844)", () => {
  const first = portConfig(undefined, undefined, undefined, LINUX);
  assert.deepEqual(portConfig(String(first.base), String(first.slots), undefined, LINUX), first);
  const mac = portConfig(undefined, undefined, undefined, MAC);
  assert.deepEqual(portConfig(String(mac.base), String(mac.slots), undefined, MAC), mac);
});

Deno.test("a stale-scan case reads the recorded door, else the base's", () => {
  assert.equal(recordedDoor("41200\n", 3), 41200);
  assert.equal(recordedDoor("", 3), doorOf(3));
  assert.equal(recordedDoor("junk", 2), doorOf(2));
});

Deno.test("a process with STACK_PORT_BASE=40000 STACK_SLOTS=80 lays out from 40000", async () => {
  const r = await run({ STACK_PORT_BASE: "40000", STACK_SLOTS: "80" },
    `const m = await import(${JSON.stringify(slotUrl)}); const c = ${JSON.stringify(compose)};
     console.log(JSON.stringify([m.layout(c, 1).door, m.layout(c, 80).door + 99, m.layout(c, 1).ports.DB_PORT]));`);
  assert.ok(r.ok, r.err);
  assert.deepEqual(JSON.parse(r.out), [40000, 47999, 40001]);
  assert.equal(layout(compose, 1).door, doorOf(1)); // this process: default, or the caller's env
});

Deno.test("a bad value breaks only what uses ports", async () => {
  const bad = { STACK_PORT_BASE: "abc" };
  const unused = await run(bad, `await import(${JSON.stringify(slotUrl)}); console.log("imported");`);
  assert.ok(unused.ok, unused.err);
  const used = await run(bad, `const m = await import(${JSON.stringify(slotUrl)}); m.doorOf(1);`);
  assert.equal(used.ok, false);
  assert.match(used.err, /STACK_PORT_BASE/);
});
