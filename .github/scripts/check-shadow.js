// Cache a verdict, never its setup. Use the unit store and publisher, but
// replay the declared inputs on both sides of the command, not a syscall log.
import { claim, observation } from "../../tests/unit/shadow.js";
import { key, sha } from "../../tests/unit/select.js";
import { join } from "node:path";

const env = (name) => Deno.env.get(name);
const text = (bytes) => new TextDecoder().decode(bytes);

function inputs(paths) {
  const files = new Deno.Command("git", {
    args: ["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ...paths],
  }).outputSync();
  if (!files.success) throw new Error("cannot enumerate check inputs");
  return text(files.stdout).split("\0").filter(Boolean);
}

// The engine checks case coverage. Only exclude a file from a group when
// another group explicitly owns it: every unassigned engine file is shared.
function releasePlan([program, ...args]) {
  const fallback = (reason) => {
    report(`Release plan: ${reason}; running the mandatory full test`);
    return null;
  };
  let reason = "no inventory";
  try {
    Deno.statSync("node/engine/release_groups.cue");
    reason = "planner unavailable";
    const plan = new Deno.Command(program, { args: [...args, "--plan"] }).outputSync();
    if (!plan.success) return fallback(`planner exited ${plan.code}`);
    reason = "invalid JSON";
    const groups = JSON.parse(text(plan.stdout));
    if (!Array.isArray(groups) || !groups.length) return fallback("missing groups");
    reason = "invalid or unreadable inputs";
    const names = new Set();
    const engine = new Set(inputs(["node/engine"]));
    for (const file of engine) {
      if (!Deno.realPathSync(file).startsWith(`${Deno.cwd()}/`)) return fallback("path outside the repository");
      if (!Deno.statSync(file).isFile) return fallback("non-file input");
    }
    for (const { name, paths } of groups) {
      if (typeof name !== "string" || !/^[a-zA-Z0-9_-]+$/.test(name) || names.has(name)) return fallback("invalid or duplicate group");
      names.add(name);
      if (!Array.isArray(paths) || !paths.length) return fallback("missing group inputs");
      for (const path of paths) {
        if (!engine.has(path)) return fallback("path outside the engine inventory");
      }
    }
    const leaves = new Set([...engine].filter((p) => p.startsWith("node/engine/tests/release/")));
    if (leaves.size !== groups.length || groups.some(({ name, paths }) =>
      !paths.includes(`node/engine/tests/release/${name}.nu`))) return fallback("incomplete case files");
    return groups;
  } catch { return fallback(reason); }
}

function independent(spec, path) {
  return spec.independentTests.includes(path) || spec.independent.some((dir) => path.startsWith(`${dir}/`));
}

function reusable(groups) {
  if (env("RELEASE_REUSE") !== "1" || env("GITHUB_EVENT_NAME") !== "pull_request" ||
    env("UNIT_ALL") || env("SCENARIOS_ALL") || env("STACK_PRIORITY") === "release" ||
    !/^[a-f0-9]{64}$/.test(env("RELEASE_INPUTS")) || !/^[a-f0-9]{40}$/.test(env("RELEASE_BASE")) ||
    !env("ImageOS") || !env("ImageVersion") || !env("CHECK_NODE_VERSION") || !env("GITHUB_REPOSITORY_ID")) return false;
  try {
    const spec = JSON.parse(Deno.readTextFileSync(`${env("RUNNER_TEMP")}/check-shadow.json`));
    const diff = new Deno.Command("git", {
      args: ["diff", "--no-renames", "--name-only", "-z", env("RELEASE_BASE"), "HEAD", "--"],
    }).outputSync();
    if (!diff.success) return false;
    const leaves = new Set(groups.map(({ name }) => `node/engine/tests/release/${name}.nu`));
    return text(diff.stdout).split("\0").filter(Boolean).every((p) =>
      leaves.has(p) || independent(spec, p));
  } catch { return false; }
}

function snapshot(root, spec, check, command, exact) {
  const paths = [...spec.common, ...spec.inputs[check]];
  const lines = [];
  for (const name of new Set([...inputs(paths), ...exact])) {
    if (check === "group" && independent(spec, name)) continue;
    const path = join(root, name);
    const stat = Deno.lstatSync(path);
    if (stat.isSymlink && !Deno.realPathSync(path).startsWith(`${root}/`)) return null;
    const link = stat.isSymlink ? Deno.readLinkSync(path) : "";
    lines.push(JSON.stringify([name, stat.mode, link, sha(Deno.readFileSync(path))]));
  }
  if (!lines.length) throw new Error("empty check inputs");
  lines.push(JSON.stringify([command, Deno.version, Deno.build, env("CHECK_NODE_VERSION"), env("CONTRACT_PIN"), env("ImageOS"), env("ImageVersion")]));
  if (env("RELEASE_INPUTS")) lines.push(env("RELEASE_INPUTS"));
  if (env("UNIT_CASES_FROM")) lines.push(sha(Deno.readFileSync(env("UNIT_CASES_FROM"))));
  // Distinguish reusable group verdicts from older shadow-only observations
  // without changing slots (a quarantine must still apply).
  const tree = check === "group" && env("RELEASE_INPUTS") ? join(root, "node/engine") : root;
  return observation(root, { read: {}, dir: {}, stat: {}, tree: { [tree]: key(lines) }, env: {}, cmd: [] });
}

function predict(tmp, name, command, exact) {
  const spec = JSON.parse(Deno.readTextFileSync(`${tmp}/check-shadow.json`));
  const write = env("GITHUB_EVENT_NAME") === "push" && env("GITHUB_REF") === "refs/heads/main";
  const check = name.split(":")[0];
  const slot = sha(JSON.stringify(["ci-command", env("GITHUB_REPOSITORY_ID"), name]));
  const read = () => {
    try { return snapshot(Deno.cwd(), spec, check, command, exact); }
    catch { return null; }
  };
  const before = read();
  let current = before;
  let reason = before ? "cold" : "unavailable";
  const prediction = claim(`${tmp}/unit-shadow`, slot, write, (names) => {
    if (before && names?.tree?.[0] === before.names.tree[0]) reason = "invalidated";
    return current?.hash;
  }, Date.now, spec.leaseMs);
  return {
    state: prediction.state,
    reason,
    finish(green) {
      current = read();
      return prediction.finish?.(green, before) ?? prediction.state;
    },
  };
}

function report(line) {
  console.log(line);
  try { if (env("GITHUB_STEP_SUMMARY")) Deno.writeTextFileSync(env("GITHUB_STEP_SUMMARY"), `- ${line}\n`, { append: true }); }
  catch { console.warn("shadow summary unavailable"); }
}

async function run(name, command, exact = [], reuse = false) {
  let state = "unavailable", result = state, finish, reason;
  try {
    ({ state, finish, reason } = predict(env("RUNNER_TEMP"), name, command, exact));
  } catch { console.warn(`${name}: shadow unavailable`); }

  if (reuse && state === "hit") {
    report(`${name}: prediction=hit actual=skipped result=cached seconds=0 skips=1`);
    return { code: 0, seconds: 0, potential: 0, skipped: true };
  }
  if (reuse && state === "miss") report(`${name}: reason=${reason}`);
  const start = performance.now();
  const [program, ...args] = command;
  const status = await new Deno.Command(program, { args }).spawn().status;
  const seconds = (performance.now() - start) / 1000;
  try { if (finish) result = finish(status.success); }
  catch { console.warn(`${name}: shadow comparison unavailable`); }
  const potential = state === "hit" ? seconds : 0;
  report(`${name}: shadow prediction=${state} actual=${status.success ? "pass" : "fail"} result=${result} seconds=${seconds.toFixed(2)} potential_seconds=${potential.toFixed(2)} skips=0 skipped_seconds=0`);
  return { code: status.code, seconds, potential };
}

if (import.meta.main) {
  const [name, ...command] = Deno.args;
  if (!command.length) command.push("bash", "-e", "-c", await new Response(Deno.stdin.readable).text());
  const start = performance.now();
  const groups = name === "engine:release" && releasePlan(command);
  if (!groups) {
    Deno.exit((await run(name, command)).code);
  }
  const reuse = reusable(groups);
  if (!reuse) report("Release reuse disabled or inputs require a full run");
  const width = Number(env("RELEASE_BENCHMARK") || 1);
  const stop = env("RELEASE_BENCHMARK") && measure(width);
  let code = 0, seconds = 0, potential = 0, skips = 0, failures = 0;
  const pending = groups.values();
  async function worker() {
    for (const group of pending) {
      const result = await run(`group:${group.name}`, [...command, "--group", group.name], group.paths, reuse);
      if (result.skipped) skips++;
      if (result.code) failures++;
      seconds += result.seconds;
      potential += result.potential;
      code ||= result.code;
    }
  }
  await Promise.all(Array.from({ length: width }, worker));
  if (stop) stop(failures);
  const wall = (performance.now() - start) / 1000;
  report(`Release groups total: seconds=${seconds.toFixed(2)} potential_seconds=${potential.toFixed(2)} skips=${skips} wall_seconds=${wall.toFixed(2)}`);
  Deno.exit(code);
}

function measure(width) {
  report(`Benchmark: workers=${width}`);
  const cpu = () => Deno.readTextFileSync("/proc/stat").split("\n")[0].trim().split(/\s+/).slice(1, 9).map(Number);
  const swaps = () => Deno.readTextFileSync("/proc/vmstat").match(/^pswp(?:in|out) \d+/gm).map(line => Number(line.split(" ")[1]));
  const initial = cpu(), pages = swaps();
  let peak = 0, swap = 0;
  function sample() {
    const mem = Deno.readTextFileSync("/proc/meminfo");
    const kib = key => Number(mem.match(new RegExp(`^${key}:\\s+(\\d+)`, "m"))[1]);
    peak = Math.max(peak, kib("MemTotal") - kib("MemAvailable"));
    swap = Math.max(swap, kib("SwapTotal") - kib("SwapFree"));
  }
  sample();
  const timer = setInterval(sample, 1000);
  return failures => {
    clearInterval(timer);
    sample();
    const delta = cpu().map((n, i) => n - initial[i]);
    const busy = 1 - (delta[3] + delta[4]) / delta.reduce((a, b) => a + b);
    const [ins, outs] = swaps().map((n, i) => n - pages[i]);
    report(`Benchmark: workers=${width} cpu_busy_pct=${(100 * busy).toFixed(2)} peak_used_kib=${peak} peak_swap_kib=${swap} swap_in_pages=${ins} swap_out_pages=${outs} failures=${failures}`);
  };
}
