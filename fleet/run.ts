// Written into an app by pronto-plugins' bin/pronto-fleet: do not edit. Its `<verb>@fleet` rule runs it, through
// sayt: `./saytw test@fleet` runs the app's `./saytw test` on a runner of the pool (pronto-plugins' fleet/README.md).
//
// It snapshots the working tree (tracked and untracked files, what .gitignore leaves in) into a commit on top of
// HEAD with .fleet/request.json, pushes it to fleet/<on>/<id>, follows the repository's fleet workflow, prints where
// it ran and the verb's output, deletes the branch and exits with the verb's exit code. The runners are the app's
// (its rule's third argument, from fleet.cue's #App.on); PRONTO_FLEET_ON=mac|linux|any overrides them for one run.
// Nothing comes back into the checkout but that output.
import * as plan from "./plan.js";

const [verb, dir, on = "any"] = Deno.args;
const policy = JSON.parse(await Deno.readTextFile(new URL("./policy.json", import.meta.url)));
const dec = new TextDecoder();
async function run(cmd: string, args: string[], o: { env?: Record<string, string>; stdin?: string } = {}) {
  const p = new Deno.Command(cmd, { args, env: o.env, stdin: o.stdin === undefined ? "null" : "piped", stdout: "piped", stderr: "piped" }).spawn();
  if (o.stdin !== undefined) { const w = p.stdin.getWriter(); await w.write(new TextEncoder().encode(o.stdin)); await w.close(); }
  const r = await p.output();
  return { ok: r.success, out: dec.decode(r.stdout).trim(), err: dec.decode(r.stderr).trim() };
}
async function must(cmd: string, args: string[], o = {}) {
  const r = await run(cmd, args, o);
  if (!r.ok) throw new Error(`${cmd} ${args[0]}: ${r.err}`);
  return r.out;
}
const say = (s: string) => console.error(`fleet: ${s}`);
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

let req;
try {
  req = plan.request(policy, { verb, dir, env: Deno.env.toObject(), on: Deno.env.get("PRONTO_FLEET_ON") || on });
} catch (e) {
  say((e as Error).message);
  Deno.exit(2);
}
const root = await must("git", ["rev-parse", "--show-toplevel"]);
Deno.chdir(root);

// The snapshot: HEAD's tree, then every change and untracked file, in an index of its own (the checkout's stays).
const tmp = await Deno.makeTempDir({ prefix: "fleet-" });
const idx = { GIT_INDEX_FILE: `${tmp}/index` };
let sha: string;
try {
  await must("git", ["read-tree", "HEAD"], { env: idx });
  await must("git", ["add", "-A", "--", "."], { env: idx });
  const blob = await must("git", ["hash-object", "-w", "--stdin"], { stdin: JSON.stringify(req.request, null, 2) + "\n" });
  await must("git", ["update-index", "--add", "--cacheinfo", `100644,${blob},.fleet/request.json`], { env: idx });
  const tree = await must("git", ["write-tree"], { env: idx });
  sha = await must("git", ["commit-tree", tree, "-p", "HEAD", "-m", `fleet: ${req.request.verb} in ${req.request.dir}`]);
} finally {
  await Deno.remove(tmp, { recursive: true });
}

const branch = `${req.prefix}${new Date().toISOString().replace(/[-:]/g, "").replace(/\..*/, "")}-${crypto.randomUUID().slice(0, 8)}`;
const repo = (await must("git", ["remote", "get-url", "origin"])).replace(/^.*github\.com[:/]/, "").replace(/\.git$/, "");
const t0 = Date.now();
const secs = () => `${Math.round((Date.now() - t0) / 1000)}s`;
await must("git", ["push", "-q", "origin", `${sha}:refs/heads/${branch}`]);
say(`${branch} pushed; waiting for a ${policy.label} runner`);

let code = 1;
try {
  let id = "", failures = 0;
  for (let i = 0; !id; i++) {
    if (i >= 120) throw new Error("no fleet run started within 10 minutes");
    await sleep(5000);
    const l = await run("gh", ["run", "list", "-R", repo, "--workflow", "fleet.yml", "--branch", branch, "--json", "databaseId,headSha", "-L", "5"]);
    const step = plan.poll(failures, { ok: l.ok, status: "queued" }, policy.pollLimit);
    if (step.action === "fail") throw new Error(`gh run list failed ${step.failures} times: ${l.err}`);
    failures = step.failures;
    if (l.ok) id = String((JSON.parse(l.out || "[]") as { databaseId: number; headSha: string }[]).find((r) => r.headSha === sha)?.databaseId ?? "");
  }
  say(`run https://github.com/${repo}/actions/runs/${id}`);
  let conclusion = "", started = false;
  for (failures = 0;;) {
    const v = await run("gh", ["run", "view", id, "-R", repo, "--json", "status,conclusion,jobs"]);
    const s = v.ok ? JSON.parse(v.out) as { status: string; conclusion: string; jobs: { status: string }[] } : null;
    const step = plan.poll(failures, { ok: v.ok, status: s?.status }, policy.pollLimit);
    if (step.action === "fail") throw new Error(`gh run view failed ${step.failures} times: ${v.err}`);
    failures = step.failures;
    if (s && !started && s.jobs[0]?.status === "in_progress") { started = true; say(`running after ${secs()}`); }
    if (step.action === "done") { conclusion = s!.conclusion; break; }
    await sleep(5000);
  }
  // The log's lines are `job <tab> step <tab> time line`: the request step's host line, then the run step's output.
  const log = (await must("gh", ["run", "view", id, "-R", repo, "--log"])).split("\n").map((l) => l.split("\t"));
  const text = (l: string[]) => (l[2] ?? "").replace(/^\S+Z /, "");
  const host = log.find((l) => l[1] === "request" && text(l).startsWith("host: "));
  if (host) say(text(host));
  const out = log.filter((l) => l[1] === "run").map(text);
  console.log(out.join("\n"));
  code = plan.exitCode(conclusion, plan.logExit(out));
  say(`${conclusion}, exit ${code} after ${secs()}`);
} catch (e) {
  say((e as Error).message);
  code = 1;
} finally {
  // The branch holds the working tree, untracked files included: a run that leaves it behind fails.
  const d = await run("git", ["push", "-q", "origin", "--delete", branch]);
  if (!d.ok) { say(`${branch} is still on origin; delete it: ${d.err}`); code ||= 1; }
}
Deno.exit(code);
