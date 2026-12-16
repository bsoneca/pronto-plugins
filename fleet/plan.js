// fleet's rules (README.md), pure: what a request may be, what exit a finished run means, when the client stops
// polling, and what the pool's controller does with a replica given what it saw. run.ts and launch.ts do what
// these decide; the cases are tests/unit/fleet.cue's.

// A request from an app's `<verb>@fleet`: the verb, the app's folder, the allowed variables of the caller's env
// that are set, and the runners (`on`). Throws on anything the policy (fleet.cue's `request`) does not allow.
export function request(policy, { verb, dir, env = {}, on = "any" }) {
  if (!Object.hasOwn(policy.verbs, verb)) throw new Error(`fleet runs ${Object.keys(policy.verbs).join(", ")}, not ${verb}`);
  if (!policy.on.includes(on)) throw new Error(`PRONTO_FLEET_ON is ${policy.on.join(", ")}, not ${on}`);
  if (!dir || dir.startsWith("/") || dir.split("/").includes("..")) throw new Error(`${dir} is not a folder of the repository`);
  const kept = Object.fromEntries(policy.env.filter((k) => typeof env[k] === "string" && env[k] !== "").map((k) => [k, env[k]]));
  return { request: { dir, verb, env: kept }, prefix: `fleet/${on}/` };
}

// The command's exit, from the job's log: the workflow prints `fleet-exit=<n>` after it. The last one counts,
// since the command's own output comes before it.
export function logExit(lines) {
  let code = null;
  for (const l of lines) {
    const m = /(?:^|\s)fleet-exit=(\d+)\s*$/.exec(l);
    if (m) code = Number(m[1]);
  }
  return code;
}

// The client's exit: 0 only when GitHub says the run succeeded. A failed run keeps the command's own code when the
// log has one, else 1: no line of output can turn a failure into a success.
export function exitCode(conclusion, code) {
  if (conclusion === "success") return 0;
  return code && code > 0 ? code : 1;
}

// One poll of the run: a failed `gh` call counts toward `limit` in a row, then the client gives up (and cleans up);
// a call that answers resets the count.
export function poll(failures, answer, limit) {
  if (!answer.ok) return failures + 1 >= limit ? { action: "fail", failures: failures + 1 } : { action: "wait", failures: failures + 1 };
  return { action: answer.status === "completed" ? "done" : "wait", failures: 0 };
}

// What the controller does with a replica, from its probe: `wait` for a running container, `start` one only when
// the host answered that it is not running, and `retry` (touch nothing) when the probe itself failed.
export function replica(probe) {
  if (!probe.ok) return "retry";
  return probe.running ? "wait" : "start";
}

// A container the controller started that ended: when it failed within `graceS` of starting it never took a job
// (a runner waits for one), so its registration is removed and the replica backs off. A wait that the connection
// cut is no end at all: the controller probes again.
export function ended(w, graceS) {
  if (!w.ok) return "probe";
  return w.exit !== 0 && w.secs < graceS ? "crashed" : "done";
}

// The wait after a crash: 30 s, doubling to 10 min, as a Deployment's pod backs off.
export function backoff(prevMs) {
  return Math.min(prevMs ? prevMs * 2 : 30_000, 600_000);
}
