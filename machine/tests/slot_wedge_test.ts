// The wedge detector (slot.ts, PRONTO-1896, #1988): what counts as the run's progress. A scenario's browser runs under the stack's
// process-compose, so its CPU must count, while the stack's own ticking (postgres, caddy) must not.
import { strict as assert } from "node:assert";
import { driverCpu, isBrowser, type PsRow, stalled } from "../slot.ts";

const row = (pid: number, ppid: number, cmd: string, cpu: number): PsRow => ({ pid, ppid, cmd, cpu, start: 1 });
// root (sh) > deno driver; root > process-compose > postgres, caddy, a scenario's deno > chrome-headless-shell.
const tree = (o: { driver: number; stack: number; browser: number }) => [
  row(10, 1, "sh -c integrate", 0), row(11, 10, "deno run check-visual", o.driver),
  row(20, 10, "/usr/bin/process-compose up", o.stack), row(21, 20, "postgres", o.stack), row(22, 20, "caddy run", o.stack),
  row(23, 20, "deno run scenarios.ts", 0), row(24, 23, "/x/chrome-headless-shell --headless --no-sandbox", o.browser),
];
const window = 10 * 60_000;
// One CPU reading per minute for 12 minutes.
const samples = (cpu: (i: number) => number) => Array.from({ length: 13 }, (_, i) => ({ t: i * 60_000, cpu: cpu(i) }));
const sum = (o: { driver: number; stack: number; browser: number }) => driverCpu(tree(o), [10]).cpu;

Deno.test("a browser under the stack counts as progress", () => {
  assert.equal(isBrowser("/x/chrome-headless-shell --headless"), true);
  assert.equal(isBrowser("/x/Google Chrome for Testing --remote-debugging-port=0"), true);
  assert.equal(isBrowser("deno run check-visual --browser chrome"), false);
  assert.equal(isBrowser("postgres"), false);
  // Only the browser's CPU moves for 12 minutes (the drivers and the stack sit still): not wedged.
  assert.equal(stalled(samples((i) => sum({ driver: 5, stack: 5, browser: i * 20 })), window), false);
});

Deno.test("a run whose drivers and browsers are flat is wedged, whatever the stack ticks", () => {
  assert.equal(stalled(samples(() => sum({ driver: 5, stack: 5, browser: 7 })), window), true);
  // The stack ticks every minute (postgres, caddy): still wedged, as in PRONTO-1896.
  assert.equal(stalled(samples((i) => sum({ driver: 5, stack: i, browser: 7 })), window), true);
});
