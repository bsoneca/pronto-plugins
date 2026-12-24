// A supervisor held at a startup barrier, run as a process of its own by the owner's cases (tests/unit/machine.js ownBarrier), which kill it
// there. Args: <dir> <mode>. It runs an owned command (the script in $SCRIPT) and
//   before: stops once the keeper has started the command and the supervisor has not yet recorded the root's identity (no final record);
//   after:  stops once the record is written (the root is registered);
//   normal: does not stop, and runs to the end, writing its result to <dir>/result;
//   reuse:  runs no command: tells the pid in the third argument a KILL meant for another process that held its pid (the start time off by
//           one) and prints what the machine answered ("changed" when it left the process alone).
// A stop is written to <dir>/barrier as "<keeper pid> 0 <command pid>" (the format of --root-out) and then waits for ever, until the case kills this process.
import { ownRun, ownSys } from "../../../harness/files/tests/slot.ts";
const [dir, mode] = Deno.args;
const real = ownSys();
if (mode === "reuse") {
  const pid = Number(Deno.args[2]), start = real.row(pid).start ?? 0;
  console.log(JSON.stringify({ answer: real.signal(pid, start + 1, "SIGKILL") }));
  Deno.exit(0);
}
const hold = (keeper: number, cmd: number) => {
  Deno.writeTextFileSync(`${dir}/barrier.tmp`, `${keeper} 0 ${cmd}`);
  Deno.renameSync(`${dir}/barrier.tmp`, `${dir}/barrier`);
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0);
};
let started: { pid: number; cmd: number } | undefined;
const sys: typeof real = {
  ...real,
  root: async (...a) => { const r = await real.root(...a); started = { pid: r.pid, cmd: r.cmd }; return r; },
  // ownRun reads the root's row right after root() returns and before it writes the record: the window.
  row: (pid) => { if (mode === "before" && started && pid === started.pid) hold(started.pid, started.cmd); return real.row(pid); },
};
const r = await ownRun(["sh", "-c", Deno.env.get("SCRIPT") ?? "exit 0"], {
  sys, what: "barrier", grace: 10_000, termMs: 2000,
  onSpawn: () => { if (mode === "after" && started) hold(started.pid, started.cmd); },
});
Deno.writeTextFileSync(`${dir}/result`, JSON.stringify({ code: r.code, failed: r.failed }));
