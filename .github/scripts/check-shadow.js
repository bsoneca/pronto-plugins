// Shadow a verdict, never its setup. Use the unit store and publisher, but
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
    const names = new Set(), covered = new Set();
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
        covered.add(path);
      }
    }
    return groups.map(({ name, paths }) => ({
      name, files: () => [...paths, ...inputs(["node/engine"]).filter((p) => !covered.has(p))],
    }));
  } catch { return fallback(reason); }
}

function snapshot(root, paths, command, exact) {
  const lines = [];
  for (const name of [...inputs(paths), ...exact()]) {
    const path = join(root, name);
    const stat = Deno.lstatSync(path);
    if (stat.isSymlink && !Deno.realPathSync(path).startsWith(`${root}/`)) return null;
    const link = stat.isSymlink ? Deno.readLinkSync(path) : "";
    lines.push(JSON.stringify([name, stat.mode, link, sha(Deno.readFileSync(path))]));
  }
  if (!lines.length) throw new Error("empty check inputs");
  lines.push(JSON.stringify([command, Deno.version, Deno.build, env("CHECK_NODE_VERSION"), env("CONTRACT_PIN"), env("ImageOS"), env("ImageVersion")]));
  if (env("UNIT_CASES_FROM")) lines.push(sha(Deno.readFileSync(env("UNIT_CASES_FROM"))));
  // Replay enumerates the whole declaration again, so only its tree digest travels.
  return observation(root, { read: {}, dir: {}, stat: {}, tree: { [root]: key(lines) }, env: {}, cmd: [] });
}

function predict(tmp, name, command, exact) {
  const spec = JSON.parse(Deno.readTextFileSync(`${tmp}/check-shadow.json`));
  const write = env("GITHUB_EVENT_NAME") === "push" && env("GITHUB_REF") === "refs/heads/main";
  const paths = [...spec.common, ...spec.inputs[name.split(":")[0]]];
  const slot = sha(JSON.stringify(["ci-command", env("GITHUB_REPOSITORY_ID"), name]));
  const read = () => {
    try { return snapshot(Deno.cwd(), paths, command, exact); }
    catch { return null; }
  };
  const before = read();
  let current = before;
  const prediction = claim(`${tmp}/unit-shadow`, slot, write, () => current?.hash, Date.now, spec.leaseMs);
  return {
    state: prediction.state,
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

async function run(name, command, exact = () => []) {
  let state = "unavailable", result = state, finish;
  try {
    ({ state, finish } = predict(env("RUNNER_TEMP"), name, command, exact));
  } catch { console.warn(`${name}: shadow unavailable`); }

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
  const groups = name === "engine:release" && releasePlan(command);
  if (!groups) {
    Deno.exit((await run(name, command)).code);
  }
  let seconds = 0, potential = 0, code = 0;
  for (const group of groups) {
    const result = await run(`group:${group.name}`, [...command, "--group", group.name], group.files);
    seconds += result.seconds;
    potential += result.potential;
    code ||= result.code;
  }
  report(`Release groups total: seconds=${seconds.toFixed(2)} potential_seconds=${potential.toFixed(2)} skips=0 skipped_seconds=0`);
  Deno.exit(code);
}
