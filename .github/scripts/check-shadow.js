// Cache a verdict, never its setup. Use the unit store and publisher, but
// replay the declared inputs on both sides of the command, not a syscall log.
import { claim, observation } from "../../tests/unit/shadow.js";
import { key, sha } from "../../tests/unit/select.js";
import { dirname, join } from "node:path";

const env = (name) => Deno.env.get(name);
const text = (bytes) => new TextDecoder().decode(bytes);

function inputs(paths, trackedOnly = false) {
  const files = new Deno.Command("git", {
    args: ["ls-files", "-z", "--cached", ...(trackedOnly ? [] : ["--others", "--exclude-standard"]), "--", ...paths],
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
    const covered = new Set(groups.flatMap(({ paths }) => paths));
    if (covered.size !== engine.size) return fallback("incomplete engine inputs");
    if (groups.some(({ paths }) => !paths.includes("node/engine/release_groups.cue") ||
      !paths.includes("node/engine/release_test.nu"))) return fallback("missing shared inputs");
    return groups;
  } catch { return fallback(reason); }
}

function independent(spec, path) {
  return spec.independentFiles.includes(path) || spec.independent.some((dir) => path.startsWith(`${dir}/`));
}

// Reset only atime. A read or directory listing advances it under relatime;
// a pure existence check (stat) is invisible.
function arm(paths) {
  if (!paths.size) return () => [];
  const args = ["-ahc", "-t", "200001010000", "--", ...paths];
  if (!new Deno.Command("touch", { args, env: { TZ: "UTC" } }).outputSync().success) throw new Error("cannot reset atime");
  return () => [...paths].filter((p) => {
    try { return Deno.lstatSync(p).atime?.getTime() !== Date.UTC(2000, 0, 1); }
    catch (error) {
      if (!(error instanceof Deno.errors.NotFound)) throw error;
      paths.delete(p); // Attribute a deletion only to the group that removed it.
      return true;
    }
  });
}

function readTrap() {
  try {
    const dir = Deno.makeTempDirSync({ dir: "." }), file = join(dir, "probe");
    try {
      Deno.writeTextFileSync(file, "probe");
      const reads = arm(new Set([file, dir]));
      if (reads().length) throw new Error("cannot arm canary");
      Deno.readFileSync(file);
      Array.from(Deno.readDirSync(dir));
      if (reads().length !== 2) throw new Error("atime unavailable");
    } finally { Deno.removeSync(dir, { recursive: true }); }
    const spec = JSON.parse(Deno.readTextFileSync(`${env("RUNNER_TEMP")}/check-shadow.json`));
    const paths = new Set(inputs([], true).filter((p) => independent(spec, p)));
    for (const p of paths) if (dirname(p) !== ".") paths.add(dirname(p));
    report(`Read trap: active on ${paths.size} paths`);
    return paths;
  } catch {
    const warning = "read trap unavailable; running all groups without reuse or publication";
    console.log(`::warning::${warning}`);
    report(`Warning: ${warning}`);
    return null;
  }
}

// Actions also recognizes legacy ##[commands] in the middle of a line.
const quoted = (path) => JSON.stringify(path).replaceAll("##[", "\\u0023\\u0023[");

function reusable(groups) {
  const full = (reason) => {
    report(`Release groups: full run: ${reason}`);
    return new Set();
  };
  if (env("GITHUB_EVENT_NAME") !== "pull_request") return full("not a pull request");
  if (env("RELEASE_REUSE") !== "1") return full("reuse off");
  if (!env("UNIT_BASELINE_DIR")) return full("no verified baseline");
  if (env("UNIT_ALL")) return full("UNIT_ALL set");
  if (env("SCENARIOS_ALL")) return full("SCENARIOS_ALL set");
  if (env("STACK_PRIORITY") === "release") return full("release rehearsal");
  if (!/^[a-f0-9]{64}$/.test(env("RELEASE_INPUTS"))) return full("missing or invalid release inputs");
  if (!/^[a-f0-9]{40}$/.test(env("RELEASE_BASE"))) return full("missing or invalid PR base");
  for (const name of ["ImageOS", "ImageVersion", "CHECK_NODE_VERSION", "GITHUB_REPOSITORY_ID"]) {
    if (!env(name)) return full(`missing ${name}`);
  }
  let failure = "unreadable check spec";
  try {
    const spec = JSON.parse(Deno.readTextFileSync(`${env("RUNNER_TEMP")}/check-shadow.json`));
    failure = "git diff failed";
    const diff = new Deno.Command("git", {
      args: ["diff", "--no-renames", "--name-only", "-z", env("RELEASE_BASE"), "HEAD", "--"],
    }).outputSync();
    if (!diff.success) return full(failure);
    failure = "unreadable check spec";
    const eligible = new Set(groups);
    const unlisted = [];
    for (const path of text(diff.stdout).split("\0")) {
      if (!path || independent(spec, path)) continue;
      const readers = groups.filter((group) => group.paths.includes(path));
      // An unknown path (including a deletion absent from HEAD) has no proof of independence.
      if (!readers.length) {
        unlisted.push(path);
        continue;
      }
      const names = readers.length === groups.length ? "all groups" : readers.map((g) => g.name).join(", ");
      report(`Release input ${quoted(path)}: read by ${names}`);
      for (const group of readers) eligible.delete(group);
    }
    if (unlisted.length) {
      const shown = unlisted.slice(0, 10).map(quoted);
      const more = unlisted.length - shown.length;
      return full(`no group reads these paths and they are not listed as independent: ${shown.join(", ")}${more ? ` and ${more} more` : ""}`);
    }
    if (!eligible.size) return full("changed inputs cover all groups");
    return eligible;
  } catch { return full(failure); }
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

function predict(tmp, name, command, exact, reuse, canPublish) {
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
  const acquire = (writable) => claim(`${tmp}/unit-shadow`, slot, writable, (names) => {
    if (before && names?.tree?.[0] === before.names.tree[0]) reason = "invalidated";
    return current?.hash;
  }, Date.now, spec.leaseMs);
  // A writable claim replaces the pass with a lease. Without a trap, only
  // a failure needs a write, so a pass never leaves an unfinished lease.
  const prediction = acquire(write && canPublish);
  // As in tests/unit.ts, a rolling hit also needs the successful run's own pass.
  if (reuse && prediction.state === "hit" && claim(env("UNIT_BASELINE_DIR"), slot, false, () => before.hash).state !== "hit") {
    return { state: "miss", reason: "no matching main verdict" };
  }
  return {
    state: prediction.state,
    reason,
    finish(green) {
      const verdict = write && !canPublish && !green ? acquire(true) : prediction;
      current = read();
      return verdict.finish?.(green, before) ?? verdict.state;
    },
  };
}

function report(line) {
  console.log(line);
  try { if (env("GITHUB_STEP_SUMMARY")) Deno.writeTextFileSync(env("GITHUB_STEP_SUMMARY"), `- ${line}\n`, { append: true }); }
  catch { console.warn("shadow summary unavailable"); }
}

async function run(name, command, exact = [], reuse = false, trap = new Set()) {
  let state = "unavailable", result = state, finish, reason;
  try {
    ({ state, finish, reason } = predict(env("RUNNER_TEMP"), name, command, exact, reuse, !!trap));
  } catch { console.warn(`${name}: shadow unavailable`); }

  if (trap && reuse && state === "hit") {
    report(`${name}: prediction=hit actual=skipped result=cached seconds=0 skips=1`);
    return { code: 0, seconds: 0, potential: 0, skipped: true };
  }
  if (reuse && state === "miss") report(`${name}: reason=${reason}`);
  const start = performance.now();
  const [program, ...args] = command;
  const reads = arm(trap ?? new Set());
  const status = await new Deno.Command(program, { args }).spawn().status;
  const touched = reads();
  if (touched.length) report(`${name}: read independent inputs: ${touched.map(quoted).join(", ")}`);
  const code = status.code || Number(touched.length > 0);
  const seconds = (performance.now() - start) / 1000;
  try { if (finish && (trap || code !== 0)) result = finish(code === 0); }
  catch { console.warn(`${name}: shadow comparison unavailable`); }
  const potential = state === "hit" ? seconds : 0;
  report(`${name}: shadow prediction=${state} actual=${code ? "fail" : "pass"} result=${result} seconds=${seconds.toFixed(2)} potential_seconds=${potential.toFixed(2)} skips=0 skipped_seconds=0`);
  return { code, seconds, potential };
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
  const trap = readTrap();
  let seconds = 0, potential = 0, code = 0, skips = 0;
  for (const group of groups) {
    const result = await run(`group:${group.name}`, [...command, "--group", group.name], group.paths, reuse.has(group), trap);
    if (result.skipped) skips++;
    seconds += result.seconds;
    potential += result.potential;
    code ||= result.code;
  }
  const wall = (performance.now() - start) / 1000;
  report(`Release groups total: seconds=${seconds.toFixed(2)} potential_seconds=${potential.toFixed(2)} skips=${skips} wall_seconds=${wall.toFixed(2)}`);
  Deno.exit(code);
}
