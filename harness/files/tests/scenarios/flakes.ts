// Files a flake on the board (tests/scenarios.ts, schema.cue's `flakes`). A flake is filed only for a scenario that
// stays failed, so the run already exits 1 and nothing is hidden from the gate; but a flake that is never filed is
// lost (no marker, no record, filed again only if the scenario flakes again), so a board that refuses (or is missing)
// is said first, with its whole error and a GitHub warning, and then thrown. The runner collects what filing throws and
// throws it once its selection commit and report are done (scenarios.ts), so the throw cuts nothing short. No marker is
// written then, so the next run tries again. A filed flake whose marker cannot be written is thrown too: an unwritten
// marker would file the same flake every run.
export type Spawned = { success: boolean; stdout: string; stderr: string };
// `signal` ends the command when it aborts (the child is killed and the call rejects), for a read that must not wait on it.
export type Spawn = (cmd: string, args: string[], env: Record<string, string>, signal?: AbortSignal) => Promise<Spawned>;

export const spawn: Spawn = async (cmd, args, env, signal) => {
  const o = await new Deno.Command(cmd, { args, env, stdout: "piped", stderr: "piped", signal }).output();
  return { success: o.success, stdout: new TextDecoder().decode(o.stdout), stderr: new TextDecoder().decode(o.stderr) };
};

// GitHub's workflow-command escapes for an annotation's message.
const escape = (s: string) => s.replace(/%/g, "%25").replace(/\r/g, "%0D").replace(/\n/g, "%0A");

// What tells a flake's two possible causes apart (PRONTO-2416): two scenarios reaching for the same thing on the one stack (contention)
// or a host with no room (load). Taken by the runner (tests/scenarios.ts) at the moment a scenario fails, kept for the filing.
export type Restart = { name: string; restarts: number };
export type Failure = {
  // The failing step: its number as a person counts it (1 for the first), its text, what it waited for, and the seconds it had run against the seconds it had.
  // None when every step passed and the run failed after them (a context that did not close). `timeout` is a number of seconds, or words when the limit
  // is not known (the app's own load wait).
  step?: { index: number; text: string; waited: string; elapsed: number; timeout: number | string };
  beside: string[]; // the ids of the scenarios running at that moment, not itself
  load: number[] | string; // the host's load average over 1, 5 and 15 minutes; a string says why it was not read
  swap: { usedMb: number; totalMb: number } | string; // a string says why it was not read
  restarts: Restart[] | string; // the stack's processes that restarted since the pass began; a string says why they were not read
};
export type Report = { ran: number; commit: string; run: string; failure?: Failure };

// Swap used and total in MB, from macOS's `sysctl -n vm.swapusage` ("total = 61440.00M  used = 59000.50M  free = ...") or Linux's /proc/meminfo
// (SwapTotal and SwapFree, in kB); null for text that is neither. A comma for the decimal point (a Mac set to pt_BR prints "1024,00M") is read as one.
export function parseSwap(text: string): { usedMb: number; totalMb: number } | null {
  const mb = (n: string, unit: string) => Number(n.replace(",", ".")) * (unit === "G" ? 1024 : 1);
  const mac = /total = ([\d.,]+)([MG])\s+used = ([\d.,]+)([MG])/.exec(text);
  if (mac) return { usedMb: mb(mac[3], mac[4]), totalMb: mb(mac[1], mac[2]) };
  const total = /^SwapTotal:\s+(\d+) kB/m.exec(text), free = /^SwapFree:\s+(\d+) kB/m.exec(text);
  return total && free ? { usedMb: (Number(total[1]) - Number(free[1])) / 1024, totalMb: Number(total[1]) / 1024 } : null;
}

// The processes of `now` that restarted since `before`: each one's growth, a process `before` lacks counted whole, one that held left out.
export const restartsSince = (before: Restart[], now: Restart[]): Restart[] =>
  now.map((p) => ({ name: p.name, restarts: p.restarts - (before.find((b) => b.name === p.name)?.restarts ?? 0) })).filter((p) => p.restarts > 0);

// The restart count of each process of the stack's process-compose, from its unix socket (STACK_PC_SOCKET, else process-compose's own PC_SOCKET_PATH), or why
// it cannot be read: a run whose stack does not name its socket says so in the report, never "none".
// It is asked inside the failure's report, so it waits `ms` (5 s) for an answer and no longer: a socket nobody answers on says so.
export async function readRestarts(env: (k: string) => string | undefined = Deno.env.get.bind(Deno.env), run: Spawn = spawn, ms = 5000): Promise<Restart[] | string> {
  const sock = env("STACK_PC_SOCKET") || env("PC_SOCKET_PATH");
  if (!sock) return "no process-compose socket named (STACK_PC_SOCKET, PC_SOCKET_PATH)";
  const signal = AbortSignal.timeout(ms);
  try {
    const out = await run("process-compose", ["-U", "-u", sock, "process", "list", "-o", "json"], { PATH: env("PATH") ?? "" }, signal);
    // Deno ends an aborted command by killing it: the call returns as a failure, it does not reject.
    if (!out.success) return signal.aborted ? `no answer in ${ms / 1000} s` : `process-compose said: ${out.stderr.trim().split("\n")[0] || "no error output"}`;
    return (JSON.parse(out.stdout) as { name: string; restarts: number }[]).map(({ name, restarts }) => ({ name, restarts }));
  } catch (e) {
    return signal.aborted ? `no answer in ${ms / 1000} s` : `process-compose could not be read: ${e instanceof Error ? e.message : String(e)}`;
  }
}

// The host's swap: macOS's sysctl (given `ms`, 5 s, to answer), else Linux's meminfo; a string says why it could not be read.
export async function readSwap(run: Spawn = spawn, meminfo: () => Promise<string> = () => Deno.readTextFile("/proc/meminfo"), ms = 5000): Promise<{ usedMb: number; totalMb: number } | string> {
  const signal = AbortSignal.timeout(ms);
  let why = "the host does not say (no sysctl vm.swapusage, no /proc/meminfo)";
  try {
    const out = await run("sysctl", ["-n", "vm.swapusage"], { LC_ALL: "C" }, signal);
    const swap = out.success ? parseSwap(out.stdout) : null;
    if (swap) return swap;
    if (signal.aborted) return `no answer in ${ms / 1000} s`;
    if (out.success) why = "sysctl's vm.swapusage was not understood";
  } catch { if (signal.aborted) return `no answer in ${ms / 1000} s`; }
  try { return parseSwap(await meminfo()) ?? why; } catch { return why; }
}

// The host's load average, or why it cannot be read (Deno.loadavg needs --allow-sys, which a runner may lack).
export function readLoad(read: () => number[] = () => Deno.loadavg()): number[] | string {
  try { return read(); } catch (e) { return e instanceof Error ? e.message.split("\n")[0] : String(e); }
}

// The seconds each wait of a page's load takes (scenarios.ts `loaded`): the document's load (Playwright's own 30 s), the terminal's first screen where the app names one,
// the loader's script gone, and the shell's taking a served page over where pages are served first. One place for the numbers, so the wait and the limit a failure names agree.
export const loadWaits = (loaded: { screen?: string; adopted?: boolean }): { load: number; screen?: number; boot: number; adopted?: number } =>
  ({ load: 30, ...(loaded.screen ? { screen: 120 } : {}), boot: 60, ...(loaded.adopted ? { adopted: 120 } : {}) });
// What a failure names as the limit where the app waits its own way (app.ts `loaded`): the number is not the runner's to know.
export const ownLoadWait = "the app's own load wait";

// The seconds a step is given: its own `timeout`, else 30, or 60 for a sign-up, which waits a minute where it names none (scenarios.ts).
export const stepLimit = (st: { timeout?: number; signUp?: unknown }): number => st.timeout ?? ("signUp" in st ? 60 : 30);

const f1 = (n: number) => n.toFixed(1);
const mbs = (n: number) => String(Math.round(n));

// What the filed flake says: the sentence it always had, then what the run saw when the scenario failed.
export function flakeBody(id: string, r: Report): string {
  const head = `Scenario ${id} failed in a pass of ${r.ran} beside others at ${r.commit} (${r.run}) and passed run alone right after, on the same head. A flake is a bug in the app or the harness, fixed at its cause (AGENTS.md); the runner's report is in that run's log.`;
  const f = r.failure;
  if (!f) return head;
  const step = f.step;
  return [head, "", "What the failing run saw, to tell contention from host load:",
    step ? `- failing step ${step.index}: ${step.text}` : "- failing step: none, every step passed (it failed closing)",
    ...(step ? [`- waited for: ${step.waited}`, `- elapsed: ${f1(step.elapsed)}s of ${typeof step.timeout === "string" ? step.timeout : `a ${step.timeout}s timeout`}`] : []),
    `- running at that moment: ${f.beside.length ? f.beside.join(", ") : "nobody else"}`,
    `- host load average (1, 5, 15 min): ${typeof f.load === "string" ? `not read (${f.load})` : f.load.map(f1).join(", ")}`,
    `- swap used: ${typeof f.swap === "string" ? `not read (${f.swap})` : `${mbs(f.swap.usedMb)} of ${mbs(f.swap.totalMb)} MB`}`,
    `- stack restarts since the pass began: ${typeof f.restarts === "string" ? `not read (${f.restarts})` : f.restarts.length ? f.restarts.map((p) => `${p.name} ×${p.restarts}`).join(", ") : "none"}`,
  ].join("\n");
}

export async function fileFlake(o: {
  id: string; cmd: string; args: string[]; marks: string; report: Report; env?: Record<string, string>;
  run?: Spawn; say?: (line: string) => void; github?: boolean;
}): Promise<{ filed: true; said: string }> {
  const say = o.say ?? console.log;
  let out: Spawned;
  try {
    // The title and the body are the report's: the caller's args come first (the repository, --app, --bug, --priority).
    const args = [...o.args, "--title", `Flake: ${o.id} fails under load, passes alone`, "--body", flakeBody(o.id, o.report)];
    out = await (o.run ?? spawn)(o.cmd, args, o.env ?? {});
  } catch (e) {
    out = { success: false, stdout: "", stderr: e instanceof Error ? e.message : String(e) };
  }
  if (!out.success) {
    const error = out.stderr.trim() || "(no error output)";
    say(`  ⚠ flake ${o.id} not filed: the board said:\n${error.split("\n").map((l) => `    | ${l}`).join("\n")}`);
    if (o.github) say(`::warning title=flake not filed::${escape(`flake ${o.id} not filed: the board said: ${error}`)}`);
    throw new Error(`flake ${o.id} not filed: the board said: ${error}`);
  }
  const said = out.stdout.trim().split("\n").at(-1) ?? "";
  say(`  filed: ${said}`);
  await Deno.mkdir(o.marks, { recursive: true });
  await Deno.writeTextFile(`${o.marks}/${o.id}`, said);
  return { filed: true, said };
}
