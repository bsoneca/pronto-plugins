// The harness's flake filing (harness/files/tests/scenarios/flakes.ts) on a fake board: one that
// refuses, one that is missing, one that files. Each call is one filing into a fresh marks folder.
import * as flakes from "../../harness/files/tests/scenarios/flakes.ts";
// The first line of what `cue vet` printed, which is cue's own error: the memory budget's wrapper may print its "slot: ..." status line before it.
function cueErrorLine(stderr) {
  return new TextDecoder().decode(stderr).split("\n").find((l) => !l.startsWith("slot: ")) ?? "";
}
const { fileFlake } = flakes;
// What a filing says of the run (flakes.ts fileFlake's `report`), without a failure's facts.
const report = { ran: 4, commit: "abc1234", run: "a local run" };
import { casesKey, cueEnv, lockArgs, sha } from "../../harness/files/tests/unit/select.js";
import { claim, observation } from "./shadow.js";
import machine from "./shadow.json" with { type: "json" };
export { merge as shadowMerge, verdict as shadowVerdict } from "./shadow.js";

// Exercise the workflow entry point in independent repositories. The switches
// outside each checkout simulate a failing command or a mid-run source edit.
export async function checkRuns(name, files, runs) {
  const tmp = await Deno.makeTempDir();
  const scripts = new URL("../../.github/scripts/", import.meta.url).pathname;
  const decode = (bytes) => new TextDecoder().decode(bytes);
  try {
    const spec = await new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["export", `${scripts}check-shadow.cue`] }).output();
    if (!spec.success) throw new Error(decode(spec.stderr));
    await Deno.writeFile(`${tmp}/check-shadow.json`, spec.stdout);
    await Deno.mkdir(`${tmp}/unit-shadow`);
    // A touch that cannot arm the canary, without changing the host filesystem.
    await Deno.writeTextFile(`${tmp}/touch`, '#!/bin/sh\n[ "$1" = -ahc ] && exit 1\nexec /usr/bin/touch "$@"\n', { mode: 0o755 });
    const results = [];
    for (const [i, run] of runs.entries()) {
      const cwd = `${tmp}/${i}`;
      if (!(await new Deno.Command("git", { args: ["init", "-q", cwd] }).output()).success) throw new Error("git init");
      for (const path of files) {
        if (run.omit === path) continue;
        await Deno.mkdir(`${cwd}/${path.slice(0, path.lastIndexOf("/") + 1)}`, { recursive: true });
        if (run.external === path) await Deno.symlink(`${tmp}/check-shadow.json`, `${cwd}/${path}`);
        else await Deno.writeTextFile(`${cwd}/${path}`, path === run.baseChange || (!run.reuse && path === run.change) ? "changed" : "original");
      }
      const git = async (...args) => {
        const r = await new Deno.Command("git", { cwd, args }).output();
        if (!r.success) throw new Error(decode(r.stderr));
        return decode(r.stdout).trim();
      };
      let base;
      if (run.reuse) {
        await git("add", ".");
        base = await git("write-tree");
        for (const path of [run.change, ...(run.also ?? [])].filter(Boolean)) await Deno.writeTextFile(`${cwd}/${path}`, "changed");
        await git("add", ".");
        await git("-c", "user.name=fixture", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false", "commit", "-qam", "head");
      }
      const env = {
        PATH: (run.deadTrap ? `${tmp}:` : "") + Deno.env.get("PATH"), HOME: tmp, RUNNER_TEMP: tmp, GITHUB_REPOSITORY_ID: "fixture",
        READ_FILE: run.readFile ?? "", LIST_DIR: run.listDir ?? "", DELETE_FILE: run.deleteFile ?? "",
        ImageOS: run.os ?? "ubuntu", ImageVersion: run.image ?? "one", GITHUB_STEP_SUMMARY: `${tmp}/summary-${i}`,
        PLAN: run.invalid ? "{" : JSON.stringify(run.plan ?? []), PLAN_EXIT: String(run.planExit ?? 0),
        GITHUB_EVENT_NAME: run.pr ? "pull_request" : "push", GITHUB_REF: "refs/heads/main",
        GITHUB_SHA: base ?? "", RELEASE_REUSE: run.reuse && !run.off ? "1" : "0", RELEASE_BASE: base ?? "",
        UNIT_BASELINE_DIR: run.unverified ? "" : `${tmp}/${run.empty ? "empty" : "baseline"}`,
        FAIL_GROUP: run.failGroup ?? "",
        RELEASE_INPUTS: run.noInputs ? "" : sha(run.runtime ?? "pinned"),
        SCENARIOS_ALL: run.scenarios ? "1" : "", STACK_PRIORITY: run.rehearsal ? "release" : "",
        CHECK_NODE_VERSION: run.node ?? "one", UNIT_ALL: run.force ? "1" : "", OUTCOME: run.outcome ?? "pass",
      };
      const command = `
        if [ "$1" = --plan ]; then touch .git/planned; echo "$PLAN"; exit "$PLAN_EXIT"; fi
        echo "ran:$UNIT_ALL"
        echo "args:$*"
        if [ "$2" = a ]; then
          if [ -n "$READ_FILE" ]; then cat "$READ_FILE" >/dev/null || exit 8; fi
          if [ -n "$LIST_DIR" ]; then ls "$LIST_DIR" >/dev/null || exit 8; fi
          if [ -n "$DELETE_FILE" ]; then rm "$DELETE_FILE" || exit 8; fi
        fi
        if [ -n "$FAIL_GROUP" ] && [ "$2" = "$FAIL_GROUP" ]; then exit 7; fi
        case "$OUTCOME" in fail) exit 7;; drift) echo edit >> node/engine/source;; esac`;
      const r = await new Deno.Command(Deno.execPath(), { cwd, env, clearEnv: true,
        args: ["run", "--no-config", "-A", `${scripts}check-shadow.js`, name, "sh", "-c", command, "check"],
      }).output();
      const out = decode(r.stdout);
      if (run.reuse) {
        if (!run.pr && r.success) {
          await Deno.mkdir(`${tmp}/baseline`, { recursive: true });
          for (const f of Deno.readDirSync(`${tmp}/unit-shadow`)) {
            if (f.name.endsWith(".json")) await Deno.copyFile(`${tmp}/unit-shadow/${f.name}`, `${tmp}/baseline/${f.name}`);
          }
        }
        const args = [...out.matchAll(/^args:(.*)$/gm)].map((a) => a[1]);
        const skipped = [...out.matchAll(/group:([\w-]+): prediction=hit actual=skipped/g)].map((a) => a[1]);
        if (run.summary) {
          const summary = await Deno.readTextFile(env.GITHUB_STEP_SUMMARY);
          if (!summary.includes(run.summary)) throw new Error(summary);
          if (run.deadTrap && (!out.includes("\n::warning::read trap unavailable") || summary.includes("::warning::"))) {
            throw new Error(`expected a log-only read trap annotation: ${out}\n${summary}`);
          }
        }
        results.push([args, skipped, r.code]);
        continue;
      }
      const m = /prediction=(\w+) actual=\w+ result=(\w+) seconds=([\d.]+) potential_seconds=([\d.]+) skips=0 skipped_seconds=0/.exec(out);
      if (!m || !out.includes(`ran:${env.UNIT_ALL}\n`) || Number(m[4]) !== (m[1] === "hit" ? Number(m[3]) : 0)) throw new Error(out + decode(r.stderr));
      if (run.fallback) {
        const summary = await Deno.readTextFile(env.GITHUB_STEP_SUMMARY);
        const planned = [...Deno.readDirSync(`${cwd}/.git`)].some((e) => e.name === "planned");
        results.push([planned, summary.includes(`Release plan: ${run.fallback};`), out.includes("args:\n"), r.code]);
      } else if (run.plan) {
        const args = [...out.matchAll(/^args:(.*)$/gm)].map((a) => a[1]);
        const predictions = [...out.matchAll(/shadow prediction=(\w+)/g)].map((p) => p[1]);
        results.push([args, predictions, r.code]);
      } else results.push([m[1], m[2], r.code]);
    }
    return results;
  } finally { await Deno.remove(tmp, { recursive: true }); }
}

// Interleave owners of one real file. Time advances only at the calls named by the case.
export function shadowClaims(events) {
  const dir = Deno.makeTempDirSync();
  const claims = {};
  let now = 1, input = "original";
  try {
    return events.map(({ owner, expire, age, change, green, readonly, missing, observed }) => {
      if (expire) now += machine.leaseMs;
      if (age) now += machine.maxAgeMs;
      if (change) input = change;
      if (green !== undefined) return claims[owner].finish(green, missing ? null : observed ? { hash: sha(observed), names: {} } : claims[owner].snapshot);
      const c = claim(dir, sha("suite"), !readonly, () => sha(input), () => now);
      claims[owner] = { ...c, snapshot: { hash: sha(input), names: {} } };
      return c.state;
    });
  } finally { Deno.removeSync(dir, { recursive: true }); }
}

export function shadowPrivate(cmd, env, open) {
  return observation("/app", { read: {}, stat: {}, dir: {}, tree: {}, cmd, env, open });
}

// Two independent copies of the runner. The fixture's unobserved switch simulates
// a false prediction without changing the cases, modules or observed inputs.
export async function shadowRuns(runs, cases, node = true, outs = []) {
  const root = await Deno.makeTempDir();
  const shared = `${root}/shared`;
  try {
    await Deno.writeTextFile(`${root}/cases`, JSON.stringify({ c: cases, j: {} }));
    for (const copy of ["a", "b"]) {
      const cwd = `${root}/${copy}`;
      await Deno.mkdir(`${cwd}/tests/unit`, { recursive: true });
      for (const f of ["unit.ts", "unit/select.js", "unit/shadow.js", "unit/shadow.json", "unit/schema.cue"]) {
        await Deno.writeFile(`${cwd}/tests/${f}`, await Deno.readFile(new URL(`../${f}`, import.meta.url)));
      }
      // node: true imports node:fs, "builtin" fetches it at run time, which deno info cannot list.
      // "worker" reads the switch in a Worker's isolate, which the runner's patches never reach.
      const exists = node === "builtin" ? "process.getBuiltinModule('node:fs').existsSync" : "existsSync";
      const base = "Deno.readTextFileSync('input').length > 0 && !!Deno.env.get('TZ')";
      await Deno.writeTextFile(`${cwd}/tests/unit/worker.js`, "self.onmessage = () => { let ok = false; try { Deno.statSync('fail'); } catch { ok = true; } self.postMessage(ok); };");
      const check = node === "worker"
        ? `() => new Promise((done) => { const w = new Worker(new URL('./worker.js', import.meta.url), { type: 'module' }); w.onmessage = (e) => { w.terminate(); done(${base} && e.data); }; w.postMessage(0); })`
        : `() => ${base}${node ? ` && !${exists}('fail')` : ""}`;
      await Deno.writeTextFile(`${cwd}/tests/unit/registry.js`, `${node === true ? "import { existsSync } from 'node:fs';" : ""}
export const registry = (_suite) => ({ sample: { check: ${check} } });`);
    }
    const results = [];
    for (const { copy, all, reader, input, fail, scope, zone, lock, publish, baseline, event, release } of runs) {
      const cwd = `${root}/${copy}`;
      await Deno.writeTextFile(`${cwd}/input`, input ?? "sample");
      await Deno.writeTextFile(`${cwd}/mise.lock`, lock ?? "pin");
      if (fail) await Deno.writeTextFile(`${cwd}/fail`, "");
      const env = { CUE: Deno.env.get("CUE"), PATH: Deno.env.get("PATH"), TMPDIR: root, TZ: zone ?? "Etc/UTC",
        UNIT_CASES_FROM: `${root}/cases`, UNIT_SHADOW_DIR: shared, UNIT_SHADOW_SCOPE: scope ?? "fixture", UNIT_SHADOW_WRITE: reader ? "0" : "1",
        UNIT_BASELINE_DIR: baseline ? `${root}/${baseline}` : "", GITHUB_EVENT_NAME: event ?? "pull_request", STACK_PRIORITY: release ? "release" : "",
        UNIT_ALL: all ? "1" : "", NO_COLOR: "1" };
      const r = await new Deno.Command(Deno.execPath(), { args: ["test", "--no-config", "-A", "tests/unit.ts", "--", "sample"], cwd, env, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
      if (publish && r.success) {
        await Deno.mkdir(`${root}/${publish}`);
        for (const f of Deno.readDirSync(shared)) if (f.name.endsWith(".json")) await Deno.copyFile(`${shared}/${f.name}`, `${root}/${publish}/${f.name}`);
      }
      const out = new TextDecoder().decode(r.stdout);
      outs.push(out);
      const m = /(?:shadow|main) prediction=(\w+) actual=(\w+) result=(\w+)/.exec(out);
      if (!m) throw new Error(`no comparison: exit ${r.code} signal ${r.signal} ${out} ${new TextDecoder().decode(r.stderr)}`);
      results.push([m[1], m[2], m[3], r.code, /^sample > executes \.\.\. (ok|FAILED)/m.test(out)]);
    }
    const records = [...Deno.readDirSync(shared)].filter((f) => f.name.endsWith(".json")).map((f) => Deno.readTextFileSync(`${shared}/${f.name}`));
    return { results, leaked: records.some((s) => /Etc\/UTC|sample|input|TMPDIR|fixture|TZ/.test(s) || s.includes(root)) };
  } finally { await Deno.remove(root, { recursive: true }); }
}

const endedByItself = (out) => /^ok \| 0 passed \| 0 failed/m.test(out) && !/Deno\.exit/.test(out);

// A run that is skipped on a hit says so and ends by itself, so deno finishes reporting it: its stdout holds the line, deno's own
// summary after it, and no note about an exit. A Deno.exit right after the write ends the run before the reporter has the line:
// deno 2.5.0 (ci's) loses it about one run in 250 under load and prints no summary, deno 2.9 keeps it and notes the exit
// (PRONTO-4372, "no comparison:"). Each of six skipped runs is [said, ended by itself].
export async function skipEnds(cases) {
  const outs = [];
  const hit = { copy: "b", reader: true, baseline: "green" };
  await shadowRuns([{ copy: "a", event: "push", all: true, publish: "green" }, hit, hit, hit, hit, hit, hit], cases, false, outs);
  return outs.slice(1).map((o) => [/main prediction=hit actual=skipped result=cached/.test(o), endedByItself(o)]);
}

// The unit runner's lock flags (UNIT_LOCK, PRONTO-973), and what deno does with them: `deno info` on a module importing one
// served here on 127.0.0.1 (no registry, a fresh DENO_DIR), against a lock that names nothing, with the flags lockArgs
// gives, and without any.
export const lockFlags = (lock) => lockArgs(lock);
export async function lockHonoured() {
  const ac = new AbortController();
  const server = Deno.serve({ hostname: "127.0.0.1", port: 0, signal: ac.signal, onListen() {} }, () => new Response("export const x = 1;\n", { headers: { "content-type": "application/typescript" } }));
  const served = `http://127.0.0.1:${server.addr.port}/x.ts`;
  const dir = await Deno.makeTempDir();
  try {
    await Deno.writeTextFile(`${dir}/m.ts`, `import "${served}";\n`);
    await Deno.writeTextFile(`${dir}/deno.lock`, '{"version":"5"}\n');
    const info = (args) => new Deno.Command(Deno.execPath(), { args: ["info", "--no-config", "--allow-import=127.0.0.1", ...args, `${dir}/m.ts`], env: { DENO_DIR: `${dir}/cache` }, stdout: "piped", stderr: "piped" }).output();
    const frozen = await info(lockArgs(`${dir}/deno.lock`));
    const free = await info(lockArgs(undefined));
    const text = (b) => new TextDecoder().decode(b);
    return { frozen: frozen.success, said: text(frozen.stderr), free: free.success && text(free.stdout).includes(served) };
  } finally {
    ac.abort();
    await server.finished;
    await Deno.remove(dir, { recursive: true });
  }
}
// The scenario selector's rule for files outside the app (select.ts), called by the cases as harness.outsideConcerns.
import { outsideConcerns, outsideKeys as keys } from "../../harness/files/tests/scenarios/select.ts";
export { outsideConcerns };
// outsideKeys with a hash that is the file's name, so a case can name what it keys.
export const outsideKeys = (files, reads) => keys(files, (f) => `h:${f}`, reads);
export { declaredKeys, siblingsMoved } from "../../harness/files/tests/scenarios/select.ts";

// A scenario step's gate (harness/files/tests/scenarios/gate.ts) with a flagOn that records what it is asked and answers true.
import { stepGate } from "../../harness/files/tests/scenarios/gate.ts";
export { openHref } from "../../harness/files/tests/scenarios/gate.ts";
// Where a run is, and whether a database step may run there (gate.ts: the one rule the runner's `on` and its database step both ask, PRONTO-987).
import { databaseRefusal as refusal } from "../../harness/files/tests/scenarios/gate.ts";
import { psqlEnv } from "../../harness/files/tests/scenarios/gate.ts";
export { placeOf } from "../../harness/files/tests/scenarios/gate.ts";
export const databaseRefusal = (url, onProduction) => refusal(url, onProduction) ?? null;
export async function gate(st, here) {
  const asked = [];
  // `here.off` lists the flags the door answers off.
  const g = await stepGate(st, { kept: () => undefined, ...here }, (f) => { asked.push(f); return Promise.resolve(!(here.off ?? []).includes(f)); });
  return { run: g.run, asked };
}

async function filing(run, github = false) {
  const marks = await Deno.makeTempDir();
  const said = [];
  try {
    const r = await fileFlake({ id: "demo", cmd: "board", args: [], marks, report, run, github, say: (l) => said.push(l) }).then((r) => ({ threw: false, filed: r.filed, error: null }), (e) => ({ threw: true, filed: null, error: e.message }));
    const marker = await Deno.readTextFile(`${marks}/demo`).catch(() => null);
    return { ...r, marker, said };
  } finally { await Deno.remove(marks, { recursive: true }); }
}
export const refused = (github) => filing(() => Promise.resolve({ success: false, stdout: "", stderr: "Error: board said no\n    at async board.ts:19:21\n" }), github);
export const missing = () => filing(() => Promise.reject(new Deno.errors.NotFound("board: command not found")));
export const accepted = () => filing(() => Promise.resolve({ success: true, stdout: "noise\nPRONTO-700 https://board/PRONTO-700\n", stderr: "" }));
// A board that files, but a marks folder that cannot be made (a file stands where it would go).
export async function unmarked() {
  const blocker = await Deno.makeTempFile();
  const said = [];
  try {
    return await fileFlake({ id: "demo", cmd: "board", args: [], marks: `${blocker}/marks`, report, say: (l) => said.push(l), run: () => Promise.resolve({ success: true, stdout: "PRONTO-700\n", stderr: "" }) })
      .then((r) => ({ threw: false, filed: r.filed, said: said.length }), () => ({ threw: true, said: said.length }));
  } finally { await Deno.remove(blocker); }
}

// What a read-only production page's request becomes (scenarios/gate.ts's sentOf).
export { sentOf };
export const evaluated = (search, body) => sentOf("POST", true, "/ofrep/v1/evaluate/flags/f", search, body);
import { sentOf } from "../../harness/files/tests/scenarios/gate.ts";

// What a flag server's answer is to the runner (scenarios/gate.ts's ofrepFlag): the flag's value, or what it says when the door did not answer.
import { flagsAllAbsent, ofrepFlag } from "../../harness/files/tests/scenarios/gate.ts";
export const allAbsent = (asked, absent, place) => flagsAllAbsent(asked, absent, place);
export const ofrep = (status, body) => { try { return String(ofrepFlag(status, body)); } catch (e) { return `threw ${e.message}`; } };

// One step of a scenario held to the scenarios' schema (harness/files/tests/scenarios/schema.cue), with a gesture
// `play: {play: string, refused?: true}` declared as an app declares its own, and two that narrow a field every step takes
// (`tap`'s `by` regular, `note`'s `why` optional, `must`'s `by` required with `!`, `wait`'s `timeout`): the schema and the scenario copied to a fresh folder and evaluated by
// the cue on PATH (CUE, where set). What cue refused, as its first line that names a `_checked` path, else its first line; or null.
const schema = new URL("../../harness/files/tests/scenarios/schema.cue", import.meta.url).pathname;
export async function stepRefused(step) {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.copyFile(schema, `${dir}/schema.cue`);
    await Deno.writeTextFile(`${dir}/app.cue`, `package scenarios\n#Gestures: {play: {play: string, refused?: true}, tap: {tap: string, by: "a" | "b"}, note: {note: string, why?: "x"}, must: {must: string, by!: "a" | "b"}, wait: {wait: string, timeout: 1 | 5}}\nscenarios: t: {accepts: [], actors: {a: {name: "a"}}, steps: [${JSON.stringify(step)}]}\n`);
    const r = await new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["eval", "-e", "scenarios.t._checked", "."], cwd: dir, stdout: "null", stderr: "piped" }).output();
    if (r.success) return null;
    const lines = new TextDecoder().decode(r.stderr).split("\n");
    return lines.find((l) => l.includes("_checked")) ?? lines[0];
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// One step of a unit case held to the unit schema (harness/files/tests/unit/schema.cue), the schema copied to a fresh
// folder and the case evaluated by the cue on PATH (CUE, where set), concrete. The first line of what cue refused, or null.
const unitSchema = new URL("../../harness/files/tests/unit/schema.cue", import.meta.url).pathname;
export async function unitStepRefused(step) {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.writeTextFile(`${dir}/schema.cue`, await Deno.readTextFile(unitSchema)); // read, not copied: the runner's cache sees it as an input
    await Deno.writeTextFile(`${dir}/app.cue`, `package unit\ncases: t: {suite: "x", steps: [${JSON.stringify(step)}]}\n`);
    const r = await new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["vet", "-c", "."], cwd: dir, stdout: "null", stderr: "piped" }).output();
    return r.success ? null : cueErrorLine(r.stderr);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// Steps of a scenario marked `production`, held to the schema the same way: the first line of what cue refused, or null.
export async function productionRefused(steps) {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.copyFile(schema, `${dir}/schema.cue`);
    await Deno.writeTextFile(`${dir}/app.cue`, `package scenarios\n#Gestures: {}\nscenarios: t: {accepts: [], production: true, actors: {}, steps: ${JSON.stringify(steps)}}\n`);
    const r = await new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["vet", "-c", "."], cwd: dir, stdout: "null", stderr: "piped" }).output();
    return r.success ? null : cueErrorLine(r.stderr);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// siblingFiles on a small repository of two apps: the sibling's brief.md committed, then edited and staged, then committed.
// Each step reports the blob siblingFiles keys the brief by and the blob HEAD and the index hold for it.
import { siblingFiles } from "../../harness/files/tests/scenarios/select.ts";
export async function siblingStaged() {
  const dir = Deno.realPathSync(await Deno.makeTempDir()); // real path, so the run keeps its scratch as its own
  const git = async (...a) => new TextDecoder().decode((await new Deno.Command("git", { args: ["-C", dir, "-c", "user.name=t", "-c", "user.email=t@t", ...a], stdout: "piped", stderr: "null" }).output()).stdout).trim();
  const keyed = () => Object.fromEntries(siblingFiles(`${dir}/apps/studio`) ?? [])["../other/brief.md"];
  try {
    await git("init", "-q");
    await Deno.mkdir(`${dir}/apps/studio`, { recursive: true });
    await Deno.mkdir(`${dir}/apps/other`, { recursive: true });
    await Deno.writeTextFile(`${dir}/apps/studio/a.ts`, "a");
    await Deno.writeTextFile(`${dir}/apps/other/brief.md`, "one");
    await git("add", "-A"); await git("commit", "-qm", "one");
    const committed = await git("rev-parse", "HEAD:apps/other/brief.md");
    const first = keyed();
    await Deno.writeTextFile(`${dir}/apps/other/brief.md`, "two");
    await git("add", "-A");
    const staged = keyed();
    await git("commit", "-qm", "two");
    const after = keyed();
    const head = await git("rev-parse", "HEAD:apps/other/brief.md");
    return { firstIsHead: first === committed, stagedIsHead: staged === committed, afterIsNewHead: after === head && after !== committed };
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// The run guard of the shared tests/lint.ts (PRONTO-867): the largest argument of every RUN, CMD,
// ENTRYPOINT and HEALTHCHECK of a Dockerfile, as BuildKit joins them. `sizes` keeps what a case reads.
import { argSizes, heaviest } from "../../harness/files/tests/lint.ts";
export const sizes = (dockerfile) => argSizes(dockerfile, "Dockerfile.x").map((a) => [a.line, a.instruction, a.bytes]);
// A RUN of `n` bytes of one install -D chain, the shape pronto emits for a served image: its size and heaviest folders.
export function served(files) {
  const run = "RUN set -e; " + files.map(([dir, name]) => `install -D -m 644 '/src/${dir}${name}' '/served/${dir}${name}'`).join("; ");
  return { bytes: argSizes(run)[0].bytes, heaviest: heaviest(run.slice(4), 2) };
}
// One RUN of exactly `n` bytes after its keyword.
export const ofSize = (n) => argSizes("RUN " + "x".repeat(n)).map((a) => a.bytes);
// A RUN heredoc whose body is `n` bytes.
export const ofHeredoc = (n) => argSizes("RUN <<EOF\n" + "x".repeat(n - 1) + "\nEOF\n").map((a) => a.bytes);
export { parseCeiling } from "../../harness/files/tests/lint.ts";
// runArgProblems on a temp app folder: a .bayt/Dockerfile.x and a root Dockerfile of `bayt` and `root` bytes of command.
import { runArgProblems } from "../../harness/files/tests/lint.ts";
async function inApp(fill, ceiling) {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.mkdir(`${dir}/.bayt`);
    await fill(dir);
    return await runArgProblems(ceiling, dir);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}
export const problems = (ceiling, bayt, root) => inApp(async (d) => {
  await Deno.writeTextFile(`${d}/.bayt/Dockerfile.x`, "RUN " + "x".repeat(bayt) + "\n");
  await Deno.writeTextFile(`${d}/Dockerfile`, "RUN " + "x".repeat(root) + "\n");
}, ceiling);
export const linked = (ceiling) => inApp(async (d) => {
  await Deno.writeTextFile(`${d}/.bayt/Dockerfile.real`, "RUN " + "x".repeat(ceiling + 1) + "\n");
  await Deno.symlink("Dockerfile.real", `${d}/.bayt/Dockerfile.link`);
}, ceiling);
export const unreadable = () => inApp(async (d) => {
  await Deno.symlink("nowhere", `${d}/.bayt/Dockerfile.gone`);
}, 100).then((p) => [p.length === 1 && p[0].startsWith(".bayt/Dockerfile.gone: cannot be read")]);

// The scenarios loader (load.ts, PRONTO-1071): which files of a folder are scenarios, and, with a fake `cue` (a script CUE
// names), the command it runs and what an abort or a timeout does to it.
import { loadScenarios, scenarioFiles } from "../../harness/files/tests/scenarios/load.ts";
export { scenarioFiles };
export async function loaded(script, opts) {
  const dir = await Deno.makeTempDir();
  const prev = Deno.env.get("CUE");
  try {
    await Deno.mkdir(`${dir}/scenarios`);
    for (const n of ["b.cue", "a.cue", "notes.md", "c.cue.bak"]) await Deno.writeTextFile(`${dir}/scenarios/${n}`, "");
    await Deno.writeTextFile(`${dir}/cue.sh`, `#!/bin/sh\n${script}\n`);
    await Deno.chmod(`${dir}/cue.sh`, 0o755);
    Deno.env.set("CUE", `${dir}/cue.sh`);
    const started = Date.now();
    const ac = new AbortController();
    if (opts?.abortAfterMs) setTimeout(() => ac.abort(), opts.abortAfterMs);
    try {
      const spec = await loadScenarios(`${dir}/scenarios/`, { signal: opts?.abortAfterMs ? ac.signal : undefined, timeoutMs: opts?.timeoutMs });
      return { spec, args: (await Deno.readTextFile(`${dir}/args`).catch(() => "")).split("\n").slice(0, -1).map((a) => a.replace(dir, "<dir>")), error: null, fast: Date.now() - started < 5000 };
    } catch (e) {
      const fast = Date.now() - started < 5000; // at the rejection, not once settled
      await e.settled;
      return { spec: null, error: String(e.message), fast };
    }
  } finally {
    if (prev === undefined) Deno.env.delete("CUE"); else Deno.env.set("CUE", prev);
    await Deno.remove(dir, { recursive: true });
  }
}

// A cue that starts a descendant holding its pipes (the wrapper's slot job does), under a deadline: how soon it rejects,
// and whether the descendant (its pid is in a file; opts.ignoreTerm: one that ignores TERM) is gone within 4 s.
export async function descendant(opts) {
  const dir = await Deno.makeTempDir();
  const prev = Deno.env.get("CUE");
  try {
    await Deno.mkdir(`${dir}/scenarios`);
    await Deno.writeTextFile(`${dir}/cue.sh`, `#!/bin/sh\n${opts.ignoreTerm ? "sh -c 'trap \"\" TERM; while :; do sleep 1; done' &" : "sleep 30 &"}\necho $! > "$(dirname "$0")/pid"\nwait\n`);
    await Deno.chmod(`${dir}/cue.sh`, 0o755);
    Deno.env.set("CUE", `${dir}/cue.sh`);
    const started = Date.now();
    const ac = new AbortController();
    if (opts.preAborted) ac.abort();
    let error = null, settled;
    try { await loadScenarios(`${dir}/scenarios`, { signal: opts.preAborted ? ac.signal : undefined, timeoutMs: opts.timeoutMs }); } catch (e) { error = String(e.message); settled = e.settled; }
    const ms = Date.now() - started;
    await settled;
    const pid = Number((await Deno.readTextFile(`${dir}/pid`).catch(() => "0")).trim());
    const alive = (p) => { try { Deno.kill(p, "SIGCONT"); return true; } catch { return false; } };
    let gone = true;
    if (pid) { for (let i = 0; i < 40 && alive(pid); i++) await new Promise((r) => setTimeout(r, 100)); gone = !alive(pid); if (!gone) Deno.kill(pid, "SIGKILL"); }
    return { error, quick: ms < 2500, started: pid > 0, gone };
  } finally {
    if (prev === undefined) Deno.env.delete("CUE"); else Deno.env.set("CUE", prev);
    await Deno.remove(dir, { recursive: true });
  }
}

// The image guard of the shared tests/lint.ts on a stand-in app (PRONTO-870): a scenarios runner whose loader imports
// tests/slot.ts, which names ".bayt", "cue.mod" and the compose file. `lint image` runs in the app's folder, as the gate does.
export async function imageGuard() {
  const dir = await Deno.makeTempDir();
  const lint = new URL("../../harness/files/tests/lint.ts", import.meta.url).pathname;
  const put = async (path, text) => {
    await Deno.mkdir(`${dir}/${path.split("/").slice(0, -1).join("/") || "."}`, { recursive: true });
    await Deno.writeTextFile(`${dir}/${path}`, text);
  };
  try {
    await put("bayt.json", JSON.stringify({ name: "x" }));
    await put(".bayt/bayt.integrate.json", JSON.stringify({ name: "integrate", compose: { command: ["deno", "run", "tests/scenarios.ts"] } }));
    await put(".bayt/Dockerfile.integrate", "FROM scratch AS integrate\nCOPY tests tests\n");
    await put(".bayt/process-compose.yaml", "processes: {}\n");
    await put("cue.mod/module.cue", "module: \"x.test\"\n");
    await put("tests/scenarios.ts", 'import "./scenarios/load.ts";\n');
    await put("tests/scenarios/load.ts", 'import { treeOf } from "../slot.ts";\nexport const t = treeOf;\n');
    await put("tests/slot.ts", 'export const treeOf = () => [".bayt", "cue.mod", ".bayt/process-compose.yaml"];\n');
    const out = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", lint, "image"], cwd: dir, stdout: "piped", stderr: "piped" }).output();
    const say = new TextDecoder();
    return { code: out.code, out: say.decode(out.stdout).trim(), err: say.decode(out.stderr).trim() };
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// The tests guard of the shared tests/lint.ts: `lint tests` in a stand-in git app holding `files` (tracked).
export async function testsGuard(files) {
  const dir = await Deno.makeTempDir();
  const lint = new URL("../../harness/files/tests/lint.ts", import.meta.url).pathname;
  try {
    for (const f of files) {
      await Deno.mkdir(`${dir}/${f.split("/").slice(0, -1).join("/") || "."}`, { recursive: true });
      await Deno.writeTextFile(`${dir}/${f}`, "x\n");
    }
    const git = (...args) => new Deno.Command("git", { args, cwd: dir, stdout: "null", stderr: "null" }).output();
    await git("init", "-q");
    await git("add", "-f", "-A");
    const out = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", lint, "tests"], cwd: dir, stdout: "piped", stderr: "piped" }).output();
    const say = new TextDecoder();
    return { code: out.code, out: say.decode(out.stdout).trim(), err: say.decode(out.stderr).split("\n").slice(0, 2).join("|") };
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// The shared tests/lint.ts on a stand-in app of either layout (pronto's writer up to 1.32 put the build graph in bayt.json and the SQL in
// services/database/migrations; from 1.34 they are under .pronto/, listed in .pronto/manifest.json): `lint <which>` run in the app's folder
// over `files` (path -> text), and, for `generated`, over a git repository whose tracked files are `files` and whose untracked ones are `loose`.
const lintFile = new URL("../../harness/files/tests/lint.ts", import.meta.url).pathname;
async function standIn(files, run) {
  const dir = await Deno.makeTempDir();
  try {
    for (const [path, text] of Object.entries(files)) {
      await Deno.mkdir(`${dir}/${path.split("/").slice(0, -1).join("/") || "."}`, { recursive: true });
      await Deno.writeTextFile(`${dir}/${path}`, text);
    }
    return await run(dir);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}
export const lintIn = (which, files) => standIn(files, async (dir) => {
  const out = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", lintFile, which], cwd: dir, stdout: "piped", stderr: "piped" }).output();
  const say = new TextDecoder();
  return { code: out.code, out: say.decode(out.stdout).trim(), err: say.decode(out.stderr).split("\n").slice(0, 2).join("|") };
});
// `lint image` on a stand-in app with a TMPDIR of its own: the exit code, and what the run left in that folder (its scratch folder goes, ok or not).
export const lintLeft = (files) => standIn(files, async (dir) => {
  const tmp = await Deno.makeTempDir();
  try {
    const out = await new Deno.Command(Deno.execPath(), { args: ["run", "-A", "--no-config", lintFile, "image"], cwd: dir, env: { TMPDIR: tmp }, stdout: "null", stderr: "null" }).output();
    return { code: out.code, left: [...Deno.readDirSync(tmp)].map((e) => e.name) };
  } finally {
    await Deno.remove(tmp, { recursive: true });
  }
});
export const generatedIn = (tracked, loose) => standIn({ ...tracked, ...loose }, async (dir) => {
  const git = (...args) => new Deno.Command("git", { args, cwd: dir, stdout: "null", stderr: "null" }).output();
  await git("init", "-q");
  await git("add", "-f", ...Object.keys(tracked));
  const script = `import { generated } from ${JSON.stringify("file://" + lintFile)}; console.log(JSON.stringify(await generated()));`;
  const out = await new Deno.Command(Deno.execPath(), { args: ["eval", "--no-config", script], cwd: dir, stdout: "piped", stderr: "piped" }).output();
  return JSON.parse(new TextDecoder().decode(out.stdout));
});

// The plugins' resolver of where pronto wrote a file (common/layout.ts, which pronto/layout.ts is in an app): `fn` called on a stand-in app holding
// `files` (path -> text), the app's folder made relative in what it answers, or the error's message as {error}.
import * as layout from "../../common/layout.ts";
export const layoutAt = (fn, files, ...args) => standIn(files, async (dir) => {
  const rel = (v) => JSON.parse(JSON.stringify(v ?? null).replaceAll(`${dir}/`, ""));
  try {
    return rel(await layout[fn](dir, ...args));
  } catch (e) {
    return { error: String(e.message).replaceAll(`${dir}/`, "").replaceAll(dir, ".") };
  }
});

// How a close ends (harness/files/tests/scenarios/verdict.ts closing): a close that finishes, one Playwright rejects (with a stack behind its
// first line) and one that never answers, waited for 20 ms.
import { closing, settleRun } from "../../harness/files/tests/scenarios/verdict.ts";
export function closeOf(kind) {
  const p = kind === "ok" ? Promise.resolve() : kind === "reject" ? Promise.reject(new Error("Target page, context or browser has been closed\n    at stack")) : new Promise(() => {});
  return closing(p, 20);
}
// The ids a run reports failed and records green once the browser's close is known (verdict.ts settleRun), as sorted lists.
export function settled(o) {
  const r = settleRun({ failed: [], pageErrorIds: [], pageErrors: [], ...o });
  return { failedAll: [...r.failedAll].sort(), green: r.green };
}

// PRONTO-1290: the runner's scheduler. Each scenario "runs" for its `ms`, recording which started and ended when, so a case reads
// the overlaps: who ran beside whom, and the most that ran at once.
import { lanesWithin, runShared } from "../../harness/files/tests/scenarios/verdict.ts";
export async function sharedRun(scenarios, width) {
  const live = new Set(), overlaps = [], order = [];
  let most = 0;
  const queue = scenarios.map((s) => ({ ...s }));
  await runShared(queue, width, async (s) => {
    for (const other of live) overlaps.push([other, s.id].sort().join("+"));
    live.add(s.id); order.push(s.id); most = Math.max(most, live.size);
    await new Promise((r) => setTimeout(r, s.ms ?? 10));
    live.delete(s.id);
  });
  return { overlaps: [...new Set(overlaps)].sort(), order, most };
}
export const lanes = (claimed, stack, perLane, asked) => lanesWithin(claimed, stack, perLane, asked);

// PRONTO-2416: who runs beside a scenario when it asks. A scenario with `after` waits until those have asked (and ended), then asks `beside()`
// and ends, so a case can make a neighbour start or end before a scenario asks. Returns what each saw, sorted.
export async function besideWhenAsked(scenarios, width) {
  const seen = {}, asked = {}, open = {};
  for (const s of scenarios) asked[s.id] = new Promise((r) => { open[s.id] = r; });
  const queue = scenarios.map((s) => ({ id: s.id, shares: s.shares }));
  await runShared(queue, width, async (s, beside) => {
    const after = scenarios.find((x) => x.id === s.id).after ?? [];
    // One with nothing to wait for asks at once, before the scenarios behind it start; the others let those they wait for end first, so
    // the neighbours are those still running when they ask.
    if (after.length) { await Promise.all(after.map((id) => asked[id])); await new Promise((r) => setTimeout(r, 5)); }
    seen[s.id] = beside().map((x) => x.id).sort();
    open[s.id]();
  });
  return seen;
}

// PRONTO-2416: the body of the flake filed for a scenario that failed with `failure`, as the board is handed it (--title, --body), and what came before them.
export async function flakeFiled(failure) {
  const marks = await Deno.makeTempDir();
  let args = [];
  try {
    await fileFlake({ id: "online", cmd: "board", args: ["REPO", "--app", "bc"], marks, report: { ...report, failure }, say: () => {}, run: (_c, a) => { args = a; return Promise.resolve({ success: true, stdout: "PRONTO-700\n", stderr: "" }); } });
    const at = (flag) => args[args.indexOf(flag) + 1];
    return { before: args.slice(0, args.indexOf("--title")), title: at("--title"), body: at("--body") };
  } finally { await Deno.remove(marks, { recursive: true }); }
}
export const loadWaitsOf = (loaded) => flakes.loadWaits(loaded);
// An `open` that failed in the screen wait of a page whose app names a screen: the limit it names is that wait's, from loadWaits, as scenarios.ts's loaded() sets it.
export const screenWaitFailed = (loaded) => flakeFiled({ step: { index: 1, text: "{\"open\":\"/\"}", waited: "locator.waitFor: Timeout 120000ms exceeded", elapsed: 121, timeout: flakes.loadWaits(loaded).screen }, beside: [], load: [1, 1, 1], swap: "not asked", restarts: [] });
// The load average as a runner without --allow-sys has it: the read throws.
export const loadRead = (denied) => flakes.readLoad(denied ? () => { throw new Error("Requires sys access to \"loadavg\", run again with the --allow-sys flag\n    at loadavg"); } : () => [1, 2, 3]);
// A sysctl that answers with text that is no swap, on a host with no /proc/meminfo.
export const swapNotUnderstood = () => flakes.readSwap(() => Promise.resolve({ success: true, stdout: "garbage\n", stderr: "" }), () => Promise.reject(new Error("no meminfo")), 50);
export const limitOf = (st) => flakes.stepLimit(st);
// A read that nobody answers (a fake whose command waits for its signal), given 50 ms: what each reader says.
const silent = (_c, _a, _e, signal) => new Promise((_, reject) => signal.addEventListener("abort", () => reject(signal.reason)));
// The same, as Deno really ends an aborted command: it returns a failure with nothing said, it does not reject.
const killed = (_c, _a, _e, signal) => new Promise((resolve) => signal.addEventListener("abort", () => resolve({ success: false, stdout: "", stderr: "" })));
export const unanswered = async () => {
  const sock = (k) => k === "STACK_PC_SOCKET" ? "/nowhere.sock" : undefined, none = () => Promise.reject(new Error("no meminfo"));
  return { restarts: await flakes.readRestarts(sock, silent, 50), swap: await flakes.readSwap(silent, none, 50), restartsKilled: await flakes.readRestarts(sock, killed, 50), swapKilled: await flakes.readSwap(killed, none, 50) };
};
export const refusedRead = () => flakes.readRestarts((k) => k === "STACK_PC_SOCKET" ? "/x.sock" : undefined, () => Promise.resolve({ success: false, stdout: "", stderr: "socket refused\n" }), 50);
export async function spawnAborted() {
  const at = Date.now();
  const out = await flakes.spawn("sleep", ["30"], {}, AbortSignal.timeout(50)).then((o) => o, () => ({ success: true }));
  return { ended: !out.success, killedQuickly: Date.now() - at < 5000 };
}
export const swapRead = (text) => flakes.parseSwap(text);
export const restartsDuring = (before, now) => flakes.restartsSince(before, now);
export async function sharedRunThrows() {
  // The scenario that rejects takes the run down at once; the other one still ends, and is waited for, so no timer outlives the case.
  let other;
  const message = await runShared([{ id: "a" }, { id: "b", shares: ["x"] }], 2, (s) => s.id === "a" ? Promise.reject(new Error("boom")) : (other = new Promise((r) => setTimeout(r, 5)))).then(() => "no error", (e) => e.message);
  await other;
  return message;
}

// A scenario's `shares` held to the schema (PRONTO-1290): the first line of what cue refused, or null.
export async function sharesRefused(shares) {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.copyFile(schema, `${dir}/schema.cue`);
    await Deno.writeTextFile(`${dir}/app.cue`, `package scenarios\n#Gestures: {}\nscenarios: t: {accepts: [], shares: ${JSON.stringify(shares)}, actors: {}, steps: []}\n`);
    const r = await new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["vet", "-c", "."], cwd: dir, stdout: "null", stderr: "piped" }).output();
    return r.success ? null : cueErrorLine(r.stderr);
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}

// The applied-migration guard of tests/lint.ts (PRONTO-2395): the pgroll sources a generated Dockerfile.migrate copies,
// and which of the live release's, by name, the tree holds with other bytes.
import { edited, sources } from "../../harness/files/tests/lint.ts";
export const migrationSources = (dockerfile) => [...sources(dockerfile)];
export const editedApplied = (released, current) => edited(new Map(Object.entries(released)), new Map(Object.entries(current)));
// A release's image holds its migrations inline (COPY <<'PGROLL' /pgroll/<name>.json), and a key's order is no edit.
import { inline } from "../../harness/files/tests/lint.ts";
export const inlineBodies = (dockerfile) => [...inline(dockerfile)];
export const editedBodies = (released, current) => edited(new Map(Object.entries(released)), new Map(Object.entries(current)));
// A key's order is no edit, a changed value is, at any depth.
export const editedKeys = (released, current) => edited(new Map(Object.entries(released)), new Map(Object.entries(current)));
// The names migrationBytes reads from the tree (cwd is the repo root), less those in `skip`: an applied name costs no read.
import { migrationBytes } from "../../harness/files/tests/lint.ts";
export const bytesRead = async (dockerfile, skip) => [...await migrationBytes(dockerfile, null, new Set(skip))].map(([n]) => n);

// A known gap (scenarios/gap.ts): which failures it excuses, what a pass of it does, where it is honoured, and what blocks a run beside it.
import { checkGap, flakeCandidates, gapHonoured, gapOutcome, splitFailures } from "../../harness/files/tests/scenarios/gap.ts";
import { parseVerdict } from "../../harness/files/tests/scenarios/verdict.ts";
export const gap = (g, failure, honoured = true) => gapOutcome(g, failure, honoured);
export const honoured = (onProduction, isDeployed) => gapHonoured(onProduction, isDeployed);
export const split = (failedAll, gapped, pageErrorIds) => splitFailures(failedAll, new Set(gapped), new Set(pageErrorIds));
export const flakeable = (failed, gapped, closed) => flakeCandidates(failed, new Set(gapped), new Set(closed));
// The gap as written, checked at load: what it throws (its message), or "ok".
export const gapChecked = (id, g) => { try { checkGap(id, g); return "ok"; } catch (e) { return e.message; } };
export const verdictOf = (v) => parseVerdict(JSON.stringify(v));
// GPU detection (scenarios/gpu.ts): the policy the env gives, and a scenario's outcome against the browser's WebGL.
import { gpuOutcome, gpuPolicy } from "../../harness/files/tests/scenarios/gpu.ts";
export const gpuPolicyOf = (env) => gpuPolicy(env);
export const gpuOf = (needs, software, renderer, policy) => gpuOutcome(needs, software === null ? null : { software, renderer }, policy);

// What the runner does before a local stack's first scenario (scenarios/stack.ts): the address it may write to, from the door's URL and the env.
import { NAME_FIELD, personStrip, signUp, signUpPresses, stackTarget } from "../../harness/files/tests/scenarios/stack.ts";
export const target = (url, env, onProduction = false) => stackTarget(url, { get: (k) => env[k] }, onProduction);
export const presses = (hasRegister) => signUpPresses(hasRegister);

// The sign-up run against a strip that loses its open step `lost` times (omnishell 0.40's commitGuest replacing `.shell-me`), or never shows one: on a clock the
// fake advances itself. Gives the presses made, or the error's message.
// Names that are the same on every run: a counter in base 36.
let seq = 0;
const seededFour = () => (seq++).toString(36).padStart(4, "0");
export const signedUp = async ({ lost = 0, never = false, deadline = 60000, hasRegister = false, goFails = 0, registerFails = false, doneAfter = null, goFirst = false, auth = "anonymous", personAt = null, actor = "ula", probe = false, keep = false, lostAfterFill = 0, fillFails = 0, seeded = false }) => {
  let t = 0, open = false, step = goFirst, left = lost, failing = goFails, losing = lostAfterFill, refusing = fillFails;
  const presses = [], events = [], fills = [];
  const d = {
    has: (sel) => Promise.resolve(sel.includes("passkey-go") ? step : sel.includes("shell-passkey:") ? open : true),
    fill: (sel, value) => {
      fills.push(value); events.push("fill");
      if (refusing > 0) { refusing--; return Promise.resolve(false); }
      if (losing > 0) { losing--; open = false; step = false; }
      return Promise.resolve(sel === NAME_FIELD);
    },
    press: (sel) => {
      events.push(sel.includes("passkey-go") ? "go" : "other");
      if (sel.includes("passkey-go") && !step) { presses.push("go"); return Promise.resolve(false); }
      presses.push(sel.includes("passkey-go") ? "go" : sel.includes("shell-passkey") ? "way" : sel.includes("shell-signin") ? "chip" : "register");
      if (sel.includes("passkey-go") && failing > 0) { failing--; return Promise.resolve(false); }
      if (sel.includes("shell-register") && registerFails) return Promise.resolve(false);
      if (sel.includes("shell-signin")) open = !open;
      else if (sel.includes("shell-passkey:") ) { if (never) return Promise.resolve(true); if (left > 0) { left--; open = false; step = false; } else step = true; }
      return Promise.resolve(true);
    },
    expanded: () => Promise.resolve(open),
    finished: () => Promise.resolve(personStrip({ auth: (doneAfter !== null && presses.length >= doneAfter) || (personAt !== null && t >= personAt) ? "user" : auth })),
    sleep: (ms) => { t += ms; return Promise.resolve(); },
    now: () => t,
  };
  try { await signUp(d, hasRegister, deadline, 3000, 250, actor, seeded ? seededFour : undefined); return { presses, ...(probe ? { filledBeforeGo: events.indexOf("fill") !== -1 && events.indexOf("fill") < events.indexOf("go"), ...(keep ? { name: fills[0] } : {}), fillCount: fills.length, same: new Set(fills).size === 1 } : {}) }; } catch (e) { return { error: e.message, presses, ...(probe ? { fillCount: fills.length } : {}) }; }
};

// The strip's data-auth and person, as the sign-up reads them.
export const personOf = (auth, hasPerson = false) => personStrip({ auth, hasPerson });

// Two sign-ups' names: each the actor's and four base-36 characters, and unlike each other.
export const names = async () => {
  const one = (await signedUp({ probe: true, keep: true, seeded: true })).name, two = (await signedUp({ probe: true, keep: true, seeded: true })).name;
  return { shape: [one, two].every((n) => /^ula-[0-9a-z]{4}$/.test(n)), differ: one !== two };
};

// The scheduler's rules (harness/files/tests/slot.ts): what other pools' releases take of a release claim's budget, and the admission rule.
export { foreignReleaseLoad, admits, admitsCores, claimEnv } from "../../harness/files/tests/slot.ts";
import { layout as slotLayout, doorOf as slotDoorOf } from "../../harness/files/tests/slot.ts";
// A slot's layout of a stand-in .bayt/process-compose.yaml: the literal ports it moved (by number), and the text it wrote.
export const layoutMoved = (compose, n) => Object.fromEntries(slotLayout(compose, n, slotDoorOf(n, 33000)).moved);
export const layoutText = (compose, n) => slotLayout(compose, n, slotDoorOf(n, 33000)).text;
export const layoutFixed = (compose, n) => slotLayout(compose, n, slotDoorOf(n, 33000)).fixed;
import { fixedHeld, listeningOn } from "../../harness/files/tests/slot.ts";
import { stageApp } from "../../harness/files/tests/slot.ts";
// A slot's copy of a stand-in app: what each path is there (a folder, a link or absent), whether pronto's gate's walk
// to its report folder (deno-gate.ts: each step a folder, never a link) passes, and the text read through a link.
export async function stagedKinds() {
  const root = await Deno.makeTempDir(), app = `${root}/app`, copy = `${root}/copy`;
  try {
    for (const [path, text] of [[".pronto/a.json", "a"], [".pronto/development/r.json", "r"], ["tests/t.ts", "t"], [".bayt/process-compose.yaml", "pc"], [".bayt/b.json", "b"]]) {
      await Deno.mkdir(`${app}/${path.replace(/\/[^/]*$/, "")}`, { recursive: true });
      await Deno.writeTextFile(`${app}/${path}`, text);
    }
    await stageApp(app, copy);
    const kind = async (path) => { try { const s = await Deno.lstat(`${copy}/${path}`); return s.isSymlink ? "link" : s.isDirectory ? "folder" : "file"; } catch { return "absent"; } };
    const paths = [".pronto", ".pronto/development", ".pronto/development/batteries", ".pronto/a.json", ".pronto/development/r.json", "tests", ".bayt", ".bayt/b.json", ".bayt/process-compose.yaml"];
    let walk = ".", walks = true;
    for (const step of [".pronto", "development", "batteries"]) { walk += `/${step}`; if (!(await Deno.lstat(`${copy}/${walk}`)).isDirectory) walks = false; }
    return { kinds: Object.fromEntries(await Promise.all(paths.map(async (p) => [p, await kind(p)]))), walks, through: await Deno.readTextFile(`${copy}/.pronto/development/r.json`) };
  } finally { await Deno.remove(root, { recursive: true }); }
}
// Whether the holder lookup by exact port names the one port asked, whatever else listens (lsof and ps may be missing: then it is the port alone).
export async function holderByPort() {
  const up = Deno.listen({ hostname: "127.0.0.1", port: 0 });
  try { const r = await listeningOn([up.addr.port]); return r.length === 1 && r[0].port === up.addr.port; } finally { up.close(); }
}
// Whether a claim finds held the listening one of a listening port and a free one, and only it: a stack of the app is up on the first.
export async function fixedAnswering() {
  const up = Deno.listen({ hostname: "127.0.0.1", port: 0 });
  const free = Deno.listen({ hostname: "127.0.0.1", port: 0 });
  const [upPort, freePort] = [up.addr.port, free.addr.port];
  free.close();
  try { const held = await fixedHeld([upPort, freePort]); return held.length === 1 && held[0] === upPort; } finally { up.close(); }
}

// The database step's psql as scenarios.ts starts it (clearEnv, gate.ts's psqlEnv over the parent's environment), a stand-in psql printing its PG* variables.
export async function psqlSeen() {
  const dir = await Deno.makeTempDir();
  try {
    const psql = `${dir}/psql`;
    await Deno.writeTextFile(psql, "#!/bin/sh\nenv | grep '^PG' | sort\n");
    await Deno.chmod(psql, 0o755);
    const parent = { PATH: "/usr/bin:/bin", PGHOST: "db.example.com", PGPORT: "5432", PGSERVICE: "svc", PGSERVICEFILE: `${dir}/service`, PGHOSTADDR: "203.0.113.9" };
    const r = await new Deno.Command(psql, { clearEnv: true, env: psqlEnv(parent, "33005", "app", "pw"), stdout: "piped" }).output();
    return new TextDecoder().decode(r.stdout).trim().split("\n");
  } finally { await Deno.remove(dir, { recursive: true }); }
}

// What tests/slow.ts makes of SLOW (PRONTO-1092): a fresh deno imports it with SLOW as given (null: unset) and no gate variables, and says the `slow` text it exported, or that the import threw.
export async function slowOf(slowEnv, fromGate = false) {
  const dir = await Deno.makeTempDir();
  try {
    const mod = new URL("../../harness/files/tests/slow.ts", import.meta.url).href;
    // From a file named tests/scenarios.ts with INTEGRATE_LOCAL_DRIVERS=all: the local gate, where an unset SLOW is slowed (`gate`).
    const file = fromGate ? `${dir}/tests/scenarios.ts` : `${dir}/m.ts`;
    if (fromGate) await Deno.mkdir(`${dir}/tests`);
    await Deno.writeTextFile(file, `import { slow, gate } from "${mod}";\nconsole.log(JSON.stringify({ slow, gate }));\n`);
    const env = { ...Deno.env.toObject() };
    for (const k of ["SLOW", "SLOW_GATE", "INTEGRATE_LOCAL_DRIVERS", "SCENARIOS_ALL"]) delete env[k];
    if (slowEnv != null) env.SLOW = slowEnv;
    if (fromGate) env.INTEGRATE_LOCAL_DRIVERS = "all";
    const r = await new Deno.Command(Deno.execPath(), { args: ["run", "--no-config", "-A", file], env, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
    const text = (b) => new TextDecoder().decode(b);
    if (!r.success) return { threw: true, said: text(r.stderr).includes("SLOW is 0 (off), 1 or <cpu>,<latency ms>, not ") };
    const o = JSON.parse(text(r.stdout));
    return { threw: false, slow: o.slow, gate: o.gate };
  } finally { await Deno.remove(dir, { recursive: true }); }
}

// The rehearsal's plan (select.ts rehearsalPlan, PRONTO-3381) on plain data, and the runner's ONLY selection (onlySelection).
import { rehearsalPlan, onlySelection as onlySel } from "../../harness/files/tests/scenarios/select.ts";
import { migrationDirs as defaultMigs } from "../../harness/files/tests/scenarios/migrations.ts";
const rec = (commit, over = {}) => ({ commit, tree: "t", rehearsal: "r1", env: "e", steps: "s", served: ["GET /"], assets: {}, ...over });
// Three scenarios a, b, c, each last green at base `b1`, steps and env as now, last full run an hour ago: `over` changes the input.
// The caller passes migrationDirs(root) (here an app with no check-inputs.json: the defaults); `migrations: null` is a caller that gave none.
const planAll = (over = {}) => {
  const r = rehearsalPlan({
    migrations: defaultMigs("/nonexistent-app"),
    scenarios: [{ id: "a" }, { id: "b" }, { id: "c" }],
    records: { a: rec("b1"), b: rec("b1"), c: rec("b1") },
    greenRehearsals: ["r1"],
    steps: { a: "s", b: "s", c: "s" },
    env: "e",
    changed: { b1: ["README.md"] },
    ancestor: { b1: true },
    lastFull: { at: "2026-12-09T11:00:00Z", releases: 1 },
    now: "2026-12-09T12:00:00Z",
    ...over,
    ...(over.migrations === null ? { migrations: undefined } : {}),
  });
  return { run: r.run, skip: r.skip, full: r.full, why: r.why };
};
export const plan = (over = {}) => {
  const { run, skip, full } = planAll(over);
  return { run, skip, full };
};
// One scenario's reason, as a string.
export const whyOf = (over, id) => planAll(over).why[id];
export const onlyOf = (raw, known, absentPass) => onlySel(raw ?? undefined, known, absentPass);
import { ledgerDecision, ledgerPath, fileConcern } from "../../harness/files/tests/scenarios/select.ts";
export const ledgerPlan = (i) => ledgerDecision({ head: "c1", clean: true, treeSame: true, ran: [], failed: [], ...i });
export const ledgerPathOf = (dir, id) => { try { return ledgerPath(dir, id); } catch (e) { return `refused: ${e.message}`; } };
// The by-hand diff's per-file rule (select()'s skippable asks it) with no SQL files and no app facts.
export const concern = (f, served = [], c = {}) => fileConcern(f, served, { sql: () => null, ...c });
// The same for an app CUE file (PRONTO-4449), given the stack's process file text (null: unreadable) and the runner's sources.
import * as selectTs from "../../harness/files/tests/scenarios/select.ts";
export const cueConcern = (f, compose, sources = [], c = {}) => fileConcern(f, [], { sql: () => null, ...c, cue: selectTs.cueReaders?.(compose, sources) });
// The same naming the caller's own processes (`own`: Premium's check-premium, the scenarios' check-online), which stay in the scan.
export const cueConcernOwn = (f, compose, own) => fileConcern(f, [], { sql: () => null, cue: selectTs.cueReaders?.(compose, [], undefined, own) });
// With the import closure of the named files, over `files` (path: text) and the module's path (null: unknown).
export const cueConcernImports = (f, compose, sources, files, module) => fileConcern(f, [], { sql: () => null, cue: selectTs.cueReaders?.(compose, sources, (names, dirs) => selectTs.cueClosure(names, files, module, dirs)) });
// cueClosureOf on a scratch git app holding `files` (path: text), `module` as cue.mod/module.cue's text (null: no file); the sorted closure, or null.
export async function closureOfApp(files, module, names, dirs = []) {
  const dir = await Deno.makeTempDir({ dir: await Deno.realPath(Deno.env.get("TMPDIR") ?? "/tmp") });
  try {
    const all = { ...files, ...(module === null ? {} : { "cue.mod/module.cue": module }) };
    for (const [f, t] of Object.entries(all)) { await Deno.mkdir(`${dir}/${f.split("/").slice(0, -1).join("/") || "."}`, { recursive: true }); await Deno.writeTextFile(`${dir}/${f}`, t); }
    const sh = async (...a) => { const o = await new Deno.Command("git", { args: a, cwd: dir, stdout: "piped", stderr: "piped" }).output(); if (!o.success) throw new Error(new TextDecoder().decode(o.stderr)); };
    await sh("init", "-q"); await sh("add", "-A");
    const c = selectTs.cueClosureOf(dir)(new Set(names), dirs);
    return c === null ? null : [...c].sort();
  } finally { await Deno.remove(dir, { recursive: true }); }
}
export const closureOf = (names, files, module) => { const c = selectTs.cueClosure(new Set(names), files, module); return c === null ? null : [...c].sort(); };
import { selectMode, stepsHash } from "../../harness/files/tests/scenarios/select.ts";
export const modeOf = (i) => selectMode({ local: true, ...i });
export const stepsOf = (s) => stepsHash(s);
// The ledger mode end to end on a scratch app (a git repo, its own scenarios CUE): select() with the env a release pass has, ids a and b green or
// failed as `failed` says, run twice over the same tree; what it wrote where.
export async function ledgerRun(env, ran, failed, opts = {}) {
  const sh = async (cwd, ...a) => { const o = await new Deno.Command("git", { args: a, cwd, stdout: "piped", stderr: "piped" }).output(); if (!o.success) throw new Error(new TextDecoder().decode(o.stderr)); return new TextDecoder().decode(o.stdout).trim(); };
  // Under the real path of the temp folder: select() reads the app by its real path, and the unit runner leaves out what it sees under its own scratch only by that name.
  const dir = await Deno.makeTempDir({ dir: await Deno.realPath(Deno.env.get("TMPDIR") ?? "/tmp") });
  const home = `${dir}/home`;
  const saved = Object.fromEntries(["HOME", ...Object.keys(env)].map((k) => [k, Deno.env.get(k)]));
  try {
    const app = `${dir}/app`;
    await Deno.mkdir(`${app}/tests/scenarios`, { recursive: true });
    await Deno.writeTextFile(`${app}/tests/scenarios.ts`, opts.runner ?? "// runner\n");
    await Deno.writeTextFile(`${app}/tests/scenarios/schema.cue`, "package scenarios\n");
    await Deno.writeTextFile(`${app}/tests/scenarios/a.cue`, 'package scenarios\nx: 1\n');
    await Deno.writeTextFile(`${app}/tests/slow.ts`, "// slow\n");
    for (const [f, t] of Object.entries(opts.extra ?? {})) {
      await Deno.mkdir(`${app}/${f.split("/").slice(0, -1).join("/") || "."}`, { recursive: true });
      await Deno.writeTextFile(`${app}/${f}`, t);
    }
    if (opts.change) {
      await Deno.writeTextFile(`${app}/handler.ts`, "v1");
      await Deno.writeTextFile(`${app}/entry.sql`, "create view orders as select * from items;");
      await Deno.writeTextFile(`${app}/trigger.sql`, "create trigger adjust after insert on items execute function recalc();");
      await Deno.writeTextFile(`${app}/fn.sql`, "create function recalc() returns trigger language plpgsql as 'begin return new; end';");
      await Deno.writeTextFile(`${app}/inbox.sql`, "create table inbox (id int);");
    }
    await sh(app, "init", "-q"); await sh(app, "add", "-A");
    await sh(app, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qm", "x");
    const head = await sh(app, "rev-parse", "HEAD");
    for (const k of Object.keys(env)) Deno.env.set(k, env[k].replace("$HEAD", head).replace("$DIR", dir));
    Deno.env.set("HOME", home);
    const { select } = await import("../../harness/files/tests/scenarios/select.ts");
    // `opts.blocked`: a file where the ledger folder should be; `opts.ids`: the scenarios' ids.
    if (opts.blocked) await Deno.writeTextFile(`${dir}/ledger`, "not a folder");
    else { await Deno.mkdir(`${dir}/ledger`, { recursive: true }); await Deno.writeTextFile(`${dir}/ledger/b.json`, "{}"); }
    const scenarios = (opts.ids ?? ["a", "b", "c"]).map((id) => ({ id }));
    const said = [];
    const log = console.log; console.log = (...a) => { said.push(a.join(" ")); };
    let sel;
    try {
      sel = select(`file://${app}/tests/scenarios.ts`, "http://localhost:1/", scenarios, opts.client ?? [], opts.more ?? {});
      sel.observe("a", "GET", "/x.js", "h1");
      if (opts.assets) sel.observe("b", "GET", "/x.js", "h1");
      if (opts.missing) sel.observe("a", "GET", "/missing.js");
      if (opts.change) {
        sel.observe("a", "GET", "/crud/orders");
        sel.observe("b", "GET", "/crud/inbox");
        sel.observe("c", "POST", "/custom");
      }
      sel.commit(ran, failed);
      if (opts.change) {
        for (const [f, t] of Object.entries({ [opts.change]: opts.text, ...(opts.also ?? {}) })) {
          await Deno.mkdir(`${app}/${f.split("/").slice(0, -1).join("/") || "."}`, { recursive: true });
          await Deno.writeTextFile(`${app}/${f}`, t);
        }
        await sh(app, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-qam", "next");
      }
      if (opts.assets) {
        const fetched = [];
        const next = select(`file://${app}/tests/scenarios.ts`, "http://localhost:1/", scenarios, opts.client ?? [], opts.more ?? {});
        await next.verify((path) => { fetched.push(path); return Promise.resolve(opts.assets[path] ?? null); });
        return { fetched, run: next.run.map(s => s.id), cached: next.cached.map(s => s.id) };
      }
    } finally { console.log = log; }
    const list = (d) => { try { return [...Deno.readDirSync(d)].map((e) => e.name).sort(); } catch { return []; } };
    const rec = await Deno.readTextFile(`${dir}/ledger/a.json`).then((t) => JSON.parse(t), () => null);
    return { said: said.filter((l) => l.startsWith("scenarios: the rehearsal ledger")).map((l) => (/not a scenario id|is not set|HEAD is not|uncommitted|tree changed/.test(l) ? l : "scenarios: the rehearsal ledger is not written: <error>")), run: sel.run.map((s) => s.id), cached: sel.cached.map((s) => s.id), ledger: list(`${dir}/ledger`), byHand: (list(`${home}/.cache/pronto/scenarios/app`)).map((n) => n.replace(/\.[0-9a-f]{12}$/, ".")), served: rec?.served ?? null, assets: rec?.assets ?? null, commitOk: rec?.commit === head, steps: rec?.steps === stepsHash(scenarios[0]) };
  } finally {
    for (const [k, v] of Object.entries(saved)) { if (v === undefined) Deno.env.delete(k); else Deno.env.set(k, v); }
    await Deno.remove(dir, { recursive: true });
  }
}
import { migrationDirs as migDirs } from "../../harness/files/tests/scenarios/migrations.ts";
// migrationDirs on an app folder holding `.pronto/check-inputs.json` with `text` (null: no file).
export async function migrationDirsOf(text) {
  const dir = await Deno.makeTempDir({ dir: await Deno.realPath(Deno.env.get("TMPDIR") ?? "/tmp") });
  try {
    if (text !== null) { await Deno.mkdir(`${dir}/.pronto`); await Deno.writeTextFile(`${dir}/.pronto/check-inputs.json`, text); }
    return migDirs(dir);
  } finally { await Deno.remove(dir, { recursive: true }); }
}

// A page's session waited for (scenarios/session.ts): a read that finds none `missing` times and then the session, on a clock the fake pause advances.
// Gives the value and the reads made, or the error's message.
import { whenSession } from "../../harness/files/tests/scenarios/session.ts";
export const sessionWaited = async (missing, seconds = 30) => {
  let t = 0, reads = 0, pauses = 0;
  try {
    const value = await whenSession("pax's session", seconds, () => { reads++; return reads <= missing ? Promise.reject(new Error("pax has no session yet")) : Promise.resolve({ id: "u1" }); }, (s) => { pauses++; t += s * 1000; return Promise.resolve(); }, () => t);
    return { value, reads, pauses };
  } catch (e) { return { error: e.message, reads, pauses }; }
};

// What a `block` step refused (scenarios/blocked.ts): a refused navigation leaves the browser's error page, so a `blocked` step reads the refused
// request, not the page. `asked` is the page's requests as the browser made them (a GET's address, or {method, url, body}), each given to the
// handler as a route; then what the step holds. `leaks` is whether the failure text (`at`) or anything the handler or the step logged holds `secret`;
// `recordedFirst` whether each request was already kept when the handler refused it.
import { blockedHolds, refuse } from "../../harness/files/tests/scenarios/blocked.ts";
const routeOf = (ask, reasons = [], onAbort = () => {}) => {
  const r = typeof ask === "string" ? { url: ask } : ask;
  return { request: () => ({ url: () => r.url, method: () => r.method ?? "GET", postData: () => r.body ?? null }), abort: (reason) => { reasons.push(reason); onAbort(); return Promise.resolve(); } };
};
export const blockedAsked = async (asked, path, matches, secret = "") => {
  const seen = [], reasons = [], handler = refuse(() => seen), recorded = [], logged = [];
  const kinds = ["log", "info", "warn", "error", "debug", "trace"], real = kinds.map((k) => console[k]);
  kinds.forEach((k) => { console[k] = (...args) => { logged.push(args.map(String).join(" ")); }; });
  let holds, at;
  try {
    for (const [k, ask] of asked.entries()) await handler(routeOf(ask, reasons, () => recorded.push(seen.length === k + 1)));
    [holds, at] = blockedHolds(seen, path, matches);
  } finally { kinds.forEach((k, n) => { console[k] = real[n]; }); }
  const said = JSON.stringify(at);
  return { holds, at, refused: seen.length, reasons: [...new Set(reasons)], recordedFirst: recorded.every(Boolean), leaks: secret !== "" && [said, ...logged].some((t) => t.includes(secret)) };
};
// The handler registered once, then the actor's list swapped as a new tab does (a `revisit`): what is refused afterwards is read from the new list.
export const blockedAfterNewTab = async (before, after, path, matches) => {
  const actor = { blocked: [] }, handler = refuse(() => actor.blocked), route = (url) => handler(routeOf(url));
  for (const url of before) await route(url);
  actor.blocked = [];
  for (const url of after) await route(url);
  const [holds, at] = blockedHolds(actor.blocked, path, matches);
  return { holds, at };
};

// The unit chunks a change touches (select.js `touched`, PRONTO-3760) and its helpers, called by harness_select.cue as harness.<name>.
export { touched, reachOf, chunk, suitesIn, moduleOf, lineConcerns, treeSkips, namesFile, outsidePaths, outsideVerdict, baseVerdict, pickOutput } from "../../harness/files/tests/unit/select.js";

// The cases' cache key (select.js casesKey, PRONTO-3884) and whether two of them differ.
export const casesKeyOf = (entries, extra) => casesKey(entries, extra);
export const differs = (a, b) => a !== b;
export const cueEnvOf = (env) => cueEnv(env);

// The unit runner on a tiny app, run twice (PRONTO-3884): `deno test tests/unit.ts -- a` of the harness's own copy, in a fresh
// folder with one case, and the exit of each run. The second finds the suite cached and exits from the module's top level,
// which deno fails (exit 1, "Cannot evaluate module") when nothing was awaited before the exit.
export async function cachedRunExits() {
  const dir = await Deno.makeTempDir();
  try {
    const from = (p) => new URL(`../../harness/files/tests/${p}`, import.meta.url);
    await Deno.mkdir(`${dir}/tests/unit`, { recursive: true });
    for (const f of ["unit.ts", "unit/select.js", "unit/schema.cue"]) await Deno.writeFile(`${dir}/tests/${f}`, await Deno.readFile(from(f))); // read, so the run records the sources as inputs
    // deno test can lose pre-test output on exit. Mark execution in the case itself instead.
    await Deno.writeTextFile(`${dir}/tests/unit/registry.js`, `export const registry = (_suite) => ({
      one: { plus: (a, b) => { Deno.writeTextFileSync("marker", "ran"); return a + b; } },
    });\n`);
    await Deno.writeTextFile(`${dir}/tests/unit/a.cue`, 'package unit\ncases: "adds": {suite: "a", steps: [{call: "one.plus", args: [1, 2], expect: 3}]}\n');
    const env = { ...Deno.env.toObject() };
    for (const k of ["UNIT_ALL", "UNIT_SUITES", "UNIT_CASES_FROM", "UNIT_OBSERVED_TO", "UNIT_LOCK"]) delete env[k];
    env.NO_COLOR = "1";
    const run = async () => {
      await Deno.writeTextFile(`${dir}/marker`, "pending");
      const r = await new Deno.Command(Deno.execPath(), { args: ["test", "--no-config", "-A", "tests/unit.ts", "--", "a"], cwd: dir, env, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
      const out = new TextDecoder().decode(r.stdout);
      // told: its line and deno's summary after it, as a run that ends by itself leaves them (PRONTO-4372).
      return { code: r.code, cached: r.success && await Deno.readTextFile(`${dir}/marker`) === "pending", told: /: cached, its 1 cases were green/.test(out) && endedByItself(out) };
    };
    const first = await run();
    const second = await run();
    return { first, second };
  } finally { await Deno.remove(dir, { recursive: true }); }
}

// Run the real harness against one case in an isolated app.
async function withCaseCache(check) {
  const dir = await Deno.makeTempDir();
  try {
    const from = (p) => new URL(`../../harness/files/tests/${p}`, import.meta.url);
    await Deno.mkdir(`${dir}/tests/unit`, { recursive: true });
    for (const f of ["unit.ts", "unit/select.js", "unit/schema.cue"]) await Deno.writeFile(`${dir}/tests/${f}`, await Deno.readFile(from(f))); // read, so the run records the sources as inputs
    await Deno.writeTextFile(`${dir}/tests/unit/registry.js`, "export const registry = (_suite) => ({ one: { plus: (a, b) => a + b } });\n");
    await Deno.writeTextFile(`${dir}/tests/unit/a.cue`, 'package unit\ncases: "adds": {suite: "a", steps: [{call: "one.plus", args: [1, 2], expect: 3}]}\n');
    const env = { ...Deno.env.toObject() };
    for (const k of ["UNIT_ALL", "UNIT_SUITES", "UNIT_CASES_FROM", "UNIT_OBSERVED_TO", "UNIT_LOCK"]) delete env[k];
    const run = (extra) => new Deno.Command(Deno.execPath(), { args: ["test", "--no-config", "-A", "tests/unit.ts", "--", "a"], cwd: dir, env: { ...env, ...extra }, clearEnv: true, stdout: "piped", stderr: "piped" }).output();
    return await check(`${dir}/.task/unit/_cases`, run);
  } finally { await Deno.remove(dir, { recursive: true }); }
}

export function forcedRunIgnoresPoisonedCache() {
  return withCaseCache(async (cache, run) => {
    const first = await run({});
    if (!first.success) throw new Error(`cache setup failed: ${new TextDecoder().decode(first.stderr)}`);
    const poisoned = [...Deno.readDirSync(cache)].filter((e) => e.name.endsWith(".json"));
    if (poisoned.length === 0) throw new Error("no case cache written");
    const empty = '{"c":{},"j":{}}';
    for (const e of poisoned) Deno.writeTextFileSync(`${cache}/${e.name}`, empty);
    const second = await run({ UNIT_ALL: "1", NO_COLOR: "1" });
    const unchanged = poisoned.every((e) => Deno.readTextFileSync(`${cache}/${e.name}`) === empty);
    return { exit: second.code, ranCases: /^a > adds \.\.\. ok/m.test(new TextDecoder().decode(second.stdout)), unchanged };
  });
}

export function caseCachePruning() {
  return withCaseCache(async (cache, run) => {
    Deno.mkdirSync(cache, { recursive: true });
    const record = (i) => `${cache}/${i.toString(16).padStart(64, "0")}.json`;
    for (let i = 0; i < 16; i++) {
      Deno.writeTextFileSync(record(i), "{}");
      Deno.utimeSync(record(i), 100 + i, 100 + i);
    }
    const other = `${cache}/notes.json`;
    Deno.writeTextFileSync(other, "notes");
    Deno.utimeSync(other, 1, 1);
    Deno.symlinkSync(other, record(16));
    const result = await run({});
    const entries = [...Deno.readDirSync(cache)];
    return { exit: result.code, notes: Deno.readTextFileSync(other), link: Deno.lstatSync(record(16)).isSymlink,
      count: entries.length, oldestGone: !entries.some((e) => `${cache}/${e.name}` === record(0)) };
  });
}

export function linkedCaseCache() {
  return withCaseCache(async (cache, run) => {
    const target = `${cache}-unused`;
    Deno.mkdirSync(target, { recursive: true });
    Deno.symlinkSync(target, cache);
    const result = await run({});
    return { exit: result.code, entries: [...Deno.readDirSync(target)].length };
  });
}

// What the scenario runner counts as a page error (harness/files/tests/scenarios/pageerrors.ts, PRONTO-4724): a real Chromium
// on a stand-in page, with or without SES's lockdown (native/ses.umd.min.js, the file omnishell ships), its `script` run in the page.
// `reported` is what the runner counts; `native` is Playwright's own pageerror, which is all the runner saw before. `nav` runs
// `script` and then navigates away at once; `close` closes the page right after, the way a scenario's end does; `flush` is what the runner learns of the page at the end.
import { watchPageErrors } from "../../harness/files/tests/scenarios/pageerrors.ts";
const ses = Deno.readTextFileSync(new URL("../../native/ses.umd.min.js", import.meta.url));
export async function pageErrors({ script, ses: locked = false, nav = false, close = false, hang = false, dead = false, want = 0, busy = 0 }) {
  const handle = (r) => {
    const path = new URL(r.url).pathname;
    if (path === "/frame") return new Response(`<script>setTimeout(() => { throw new Error("frame") }, 10)</script>`, { headers: { "content-type": "text/html" } });
    if (path === "/worker.js") return new Response(`setTimeout(() => { throw new Error("worker") }, 10)`, { headers: { "content-type": "text/javascript" } });
    if (path === "/handled") return new Response(`<script>addEventListener("error", (e) => e.preventDefault()); setTimeout(() => { throw new Error("handled by its frame") }, 10)</script>`, { headers: { "content-type": "text/html" } });
    if (path === "/srcdocframe") return new Response("<script>const f = document.createElement('iframe'); f.srcdoc = '<script>addEventListener(\"error\", (e) => e.preventDefault()); setTimeout(() => { throw new Error(\"srcdoc on another port\") }, 10)</' + 'script>'; document.documentElement.append(f)</script>", { headers: { "content-type": "text/html" } });
    if (path.startsWith("/missing")) return new Response("no", { status: 404 });
    return new Response("<!doctype html><p>x", { headers: { "content-type": "text/html" } });
  };
  const server = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, handle);
  // The same host on another port: a preview or a game the app opens.
  const other = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, handle);
  // Playwright is loaded here, so the other cases of the suite run where it cannot (it reads the home folder: --allow-sys). On CI the runner's own Chrome is used.
  const { chromium } = await import("npm:playwright@1.65.1");
  const browser = await chromium.launch(Deno.env.get("CI") ? { channel: "chrome" } : {});
  try {
    const page = await browser.newPage();
    const native = [], reported = [];
    page.on("pageerror", (e) => native.push(e.message));
    const watch = await watchPageErrors(page, (m) => reported.push(m), `http://127.0.0.1:${server.addr.port}`);
    await page.goto(`http://127.0.0.1:${server.addr.port}/`);
    if (locked) { await page.addScriptTag({ content: ses }); await page.addScriptTag({ content: `lockdown({ errorTaming: "unsafe" });` }); }
    if (nav) await page.addScriptTag({ content: `setTimeout(() => { setTimeout(() => { ${script} }, 0); setTimeout(() => { location.href = "about:blank" }, 0) }, 0)` }).then(() => page.waitForURL("about:blank"));
    else await page.addScriptTag({ content: script.replaceAll("__OTHER__", String(other.addr.port)) });
    // Until the errors the case expects have arrived (`want`), up to 5 s; a case that expects none waits a fixed 150 ms, as only that shows an absence.
    if (want > 0) { for (let i = 0; i < 100 && reported.length < want; i++) await page.waitForTimeout(50).catch(() => {}); }
    else if (!nav && !close) await page.waitForTimeout(150);
    if (dead) await browser.close();
    // `hang`: the page runs a loop that never ends, so it cannot answer; the flush says so after 300 ms.
    if (hang) void page.evaluate("while (true) {}").catch(() => {});
    // `busy`: the page runs a task of that many ms right after the script, which the flush must wait out (the default bound, as the runner uses it).
    if (busy) await page.addScriptTag({ content: `setTimeout(() => { const t = Date.now(); while (Date.now() - t < ${busy}); }, 0)` });
    const flush = await (hang ? watch.flush(300) : busy ? watch.flush() : watch.flush(5000));
    if (dead) return { native, reported, flush };
    if (close) await page.close();
    return { native, reported, flush };
  } finally { await (hang || dead ? browser.close().catch(() => {}) : browser.close()); await server.shutdown(); await other.shutdown(); }
}

// expectPageErrors' {run}: the declared messages as this run counts them (scenarios/pageerrors.ts declaredErrors), and whether a thrown message is one of them.
import { declaredErrors } from "../../harness/files/tests/scenarios/pageerrors.ts";
export const declaredMatches = (declared, run, thrown) => declaredErrors(declared, run).includes(thrown);
export const declaredNever = (declared, run, thrown) => declaredErrors(declared, run).filter((m) => !thrown.includes(m));

// What a run does with the page errors it counted (pageerrors.ts settlePageErrors), and what the schema says of pageErrors.reportOnly.
import { flakeRerunAllowed, settlePageErrors } from "../../harness/files/tests/scenarios/pageerrors.ts";
export const pageErrorsSettled = (entries, reportOnly) => settlePageErrors(entries, reportOnly);
export async function reportOnlyRefused(reportOnly) {
  const dir = await Deno.makeTempDir();
  try {
    await Deno.copyFile(schema, `${dir}/schema.cue`);
    await Deno.writeTextFile(`${dir}/app.cue`, `package scenarios\n#Gestures: {}\npageErrors: reportOnly: ${JSON.stringify(reportOnly)}\nscenarios: t: {accepts: [], actors: {}, steps: []}\n`);
    const r = await new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["vet", "-c", "."], cwd: dir, stdout: "null", stderr: "piped" }).output();
    return r.success ? null : new TextDecoder().decode(r.stderr).split("\n").find((l) => l.includes("pageErrors")) ?? "refused";
  } finally { await Deno.remove(dir, { recursive: true }); }
}
export const flakeRerun = (entries, reportOnly) => flakeRerunAllowed(entries, reportOnly);

// The runner itself (harness/files/tests/scenarios.ts) on a scratch app and a stand-in server, in a fresh deno and a real Chromium (PRONTO-4724): three scenarios
// that each declare the page error "boom" (expectPageErrors). `failsFirst` fails its second step, before it could throw it; `neverThrows` passes and never throws it;
// `throws` opens /throw, whose script throws it, and passes. What the run says of them is read from its output. One run serves every case.
const declaredRuns = new Map();
// The file names under a folder, at any depth, less the hash a by-hand record's name ends in; none for a folder that is not there.
async function recordsUnder(d) {
  const names = [];
  try { for await (const e of Deno.readDir(d)) names.push(...(e.isDirectory ? await recordsUnder(`${d}/${e.name}`) : [e.name.replace(/\.[0-9a-f]{12}$/, ".")])); } catch { /* none */ }
  return names.sort();
}
// `flagd`, when given, makes the server answer /ofrep/ as a flag server does (PRONTO-1932): "empty" has no flag at all (FLAG_NOT_FOUND for each),
// "loaded" has `f` on and not `s`, a server-only flag the door's client selector never serves. The run is then a gate run of a git scratch app with its
// own HOME, so what it records green and the verdict it writes (SCENARIOS_VERDICT) are read back: `verdict` its text or null, `records` its by-hand records.
export function declaredRunOutput(ids = ["failsFirst", "neverThrows", "throws", "skips", "throwStep", "skippedThrow"], env = {}, appCue = "", flagd = null) {
  const key = ids.join() + JSON.stringify(env) + appCue + (flagd ?? "");
  if (declaredRuns.has(key)) return declaredRuns.get(key);
  const run = (async () => {
    const dir = await Deno.makeTempDir();
    const pages = {
      "/busy": "<script>setTimeout(() => { const t = Date.now(); while (Date.now() - t < 7000); }, 150)</script>",
      "/loop": "<script>setTimeout(() => { for (;;); }, 150)</script>",
      // As SES does: the page hides its own rejections and errors from pageerror, so only the runner's listener can count them.
      "/reject": `<script>addEventListener("unhandledrejection", (e) => e.preventDefault())</script><button id=go onclick="(async () => { throw new Error('boom') })()">go</button>`,
      "/throw": '<script>setTimeout(() => { throw new Error("boom") }, 20)</script>',
      // The errors hatch's answer for a detail flag it could not read (PRONTO-2196).
      "/detailfailed": '<script>document.documentElement.dataset.errorDetail = "failed"</script>',
      "/throw2": '<script>setTimeout(() => { throw new Error("bang") }, 20)</script>',
    };
    const server = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, (r) => {
      // What an http step's `expect` reads (jsonTypes): a boolean `value` beside a nested one, and a text that is no JSON.
      if (new URL(r.url).pathname === "/answer") return Response.json({ value: false, nested: { other: 1 } });
      if (new URL(r.url).pathname === "/notjson") return new Response("value: false", { headers: { "content-type": "text/plain" } });
      const asked = new URL(r.url).pathname.match(/^\/ofrep\/v1\/evaluate\/flags\/(.+)$/)?.[1];
      if (flagd && asked) return asked === "f" && flagd === "loaded" ? Response.json({ key: asked, value: true, reason: "STATIC" }) : Response.json({ key: asked, errorCode: "FLAG_NOT_FOUND" }, { status: 404 });
      return page(r);
    });
    // Another origin (a port of its own) answering as /answer does: an http step asked for its whole address has an answer that is never quoted.
    const other = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, () => Response.json({ value: false, nested: { other: 1 } }));
    function page(r) { return new Response(
      `<!doctype html><html data-errors><title>x</title><p id=a>x${pages[new URL(r.url).pathname] ?? ""}`, { headers: { "content-type": "text/html" } }); }
    try {
      await Deno.mkdir(`${dir}/app/tests`, { recursive: true });
      const src = new URL("../../harness/files/tests/", import.meta.url).pathname;
      await new Deno.Command("cp", { args: ["-R", `${src}.`, `${dir}/app/tests`] }).output();
      const actor = '{name: "Ana", expectPageErrors: ["boom"]}';
      const defs = {
        failsFirst: `{accepts: ["accept-a"], actors: ana: ${actor}, steps: [{by: "ana", open: "/"}, {by: "ana", see: "#nothing", timeout: 1}]}`,
        neverThrows: `{accepts: ["accept-b"], actors: ana: ${actor}, steps: [{by: "ana", open: "/"}, {by: "ana", see: "#a", timeout: 5}]}`,
        throws: `{accepts: ["accept-c"], actors: ana: ${actor}, steps: [{by: "ana", open: "/throw"}, {by: "ana", see: "#a", timeout: 5}]}`,
        // Its step for the throw is skipped here: nothing is required of it.
        skips: `{accepts: ["accept-d"], actors: ana: ${actor}, steps: [{by: "ana", open: "/"}, {by: "ana", see: "#a", timeout: 5, on: "production"}]}`,
        // A `throw` step provokes it and runs; another throw step is skipped, so nothing is required of it.
        throwStep: `{accepts: ["accept-f"], actors: ana: ${actor}, steps: [{by: "ana", open: "/"}, {by: "ana", throw: "boom"}]}`,
        skippedThrow: `{accepts: ["accept-i"], actors: ana: ${actor}, steps: [{by: "ana", open: "/"}, {by: "ana", throw: "boom", on: "production"}]}`,
        // A throw step that waits for the detail decision, on a page whose detail flag could not be read: it fails at once, naming it.
        detailFailed: `{accepts: ["accept-s"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/detailfailed"}, {by: "ana", throw: "boom", detail: true}]}`,
        // The last step clicks a button whose async handler rejects: the report comes in a later task than the click's answer.
        rejectUndeclared: `{accepts: ["accept-j"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/reject"}, {by: "ana", click: "#go"}]}`,
        // The click rejects, and the next step leaves the page by `open` or `reload`.
        openUndeclared: `{accepts: ["accept-m"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/reject"}, {by: "ana", click: "#go"}, {by: "ana", open: "/"}]}`,
        openDeclared: `{accepts: ["accept-n"], actors: ana: ${actor}, steps: [{by: "ana", open: "/reject"}, {by: "ana", click: "#go"}, {by: "ana", open: "/"}]}`,
        reloadUndeclared: `{accepts: ["accept-o"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/reject"}, {by: "ana", click: "#go"}, {by: "ana", reload: true}]}`,
        reloadDeclared: `{accepts: ["accept-p"], actors: ana: ${actor}, steps: [{by: "ana", open: "/reject"}, {by: "ana", click: "#go"}, {by: "ana", reload: true}]}`,
        rejectDeclared: `{accepts: ["accept-k"], actors: ana: ${actor}, steps: [{by: "ana", open: "/reject"}, {by: "ana", click: "#go"}]}`,
        // Ana declares an error and is never used: she never gets a page, and her declared error never comes (Bob opens one).
        noPage: `{accepts: ["accept-l"], actors: {ana: ${actor}, bob: {name: "Bob"}}, steps: [{by: "bob", open: "/"}, {by: "bob", see: "#a", timeout: 5}]}`,
        // No declaration: the page throws "boom" (listed in an app's reportOnly) or "bang" (not listed).
        listedThrow: `{accepts: ["accept-q"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/throw"}, {by: "ana", see: "#a", timeout: 5}]}`,
        unlistedThrow: `{accepts: ["accept-r"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/throw2"}, {by: "ana", see: "#a", timeout: 5}]}`,
        // A page busy for 7 s, or looping for ever, when the last step ends.
        busyEnd: `{accepts: ["accept-g"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/busy"}, {by: "ana", pause: 0.5}]}`,
        // Behind the flag `f`; and for the app as it is with the server-only flag `s` off (`unless`: a flag the client selector never serves answers FLAG_NOT_FOUND).
        gated: `{accepts: ["accept-t"], flags: ["f"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/"}, {by: "ana", see: "#a", timeout: 5, flag: "f"}]}`,
        unlessOnly: `{accepts: ["accept-u"], flags: ["s"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/"}, {by: "ana", see: "#a", timeout: 5, unless: "s"}]}`,
        // An http step's `expect.jsonTypes` on an answer {value: false, nested: {other: 1}}: held, wanting the wrong type, the value held by `json` but the type wrong, and a text that is no JSON.
        typesHeld: `{accepts: ["accept-v"], actors: ana: {name: "Ana"}, steps: [{http: {path: "/answer", anon: true, expect: {json: {value: false}, jsonTypes: {value: "boolean", nested: "object"}}}}]}`,
        typesWrong: `{accepts: ["accept-w"], actors: ana: {name: "Ana"}, steps: [{http: {path: "/answer", anon: true, expect: {jsonTypes: {value: "string"}}}}]}`,
        typesJsonHolds: `{accepts: ["accept-x"], actors: ana: {name: "Ana"}, steps: [{http: {path: "/answer", anon: true, expect: {json: {value: false}, jsonTypes: {value: "number"}}}}]}`,
        typesMissing: `{accepts: ["accept-y"], actors: ana: {name: "Ana"}, steps: [{http: {path: "/answer", anon: true, expect: {jsonTypes: {other: "number"}}}}]}`,
        typesNotJson: `{accepts: ["accept-z"], actors: ana: {name: "Ana"}, steps: [{http: {path: "/notjson", anon: true, expect: {jsonTypes: {value: "boolean"}}}}]}`,
        typesAway: `{accepts: ["accept-aa"], actors: ana: {name: "Ana"}, steps: [{http: {path: "http://127.0.0.1:${other.addr.port}/answer", anon: true, expect: {jsonTypes: {value: "string"}}}}]}`,
        loopEnd: `{accepts: ["accept-h"], actors: ana: {name: "Ana"}, steps: [{by: "ana", open: "/loop"}, {by: "ana", pause: 0.5}]}`,
      };
      await Deno.writeTextFile(`${dir}/app/tests/scenarios/app.cue`, `package scenarios\n#Gestures: {}\nflakes: file: ["true"]\n${appCue}${ids.map((id) => `scenarios: ${id}: ${defs[id]}\n`).join("")}`);
      // Its own environment, so the caller's ONLY, APP_URL, SCENARIOS_VERDICT and the like cannot steer it; a hang fails the case within the timeout, never the suite.
      if (flagd) {
        const git = async (...a) => { const o = await new Deno.Command("git", { args: ["-c", "user.email=t@t", "-c", "user.name=t", ...a], cwd: `${dir}/app`, stdout: "null", stderr: "null" }).output(); if (!o.success) throw new Error(`git ${a[0]} failed`); };
        await git("init", "-q"); await git("add", "-A"); await git("commit", "-qm", "x");
        await Deno.mkdir(`${dir}/home`);
        env = Object.fromEntries(Object.entries(env).map(([k, v]) => [k, v.replace("$DIR", dir)]));
        // A HOME of its own would hide the machine's deno cache and playwright's browsers: both are pointed at where they are.
        const real = Deno.env.get("HOME") ?? "";
        const info = await new Deno.Command(Deno.execPath(), { args: ["info", "--json"], stdout: "piped", stderr: "null" }).output();
        env = { DENO_DIR: JSON.parse(new TextDecoder().decode(info.stdout)).denoDir, PLAYWRIGHT_BROWSERS_PATH: Deno.env.get("PLAYWRIGHT_BROWSERS_PATH") ?? [`${real}/Library/Caches/ms-playwright`, `${real}/.cache/ms-playwright`].find((d) => { try { return Deno.statSync(d).isDirectory; } catch { return false; } }) ?? "0", ...env };
      }
      const clean = { PATH: Deno.env.get("PATH") ?? "", HOME: Deno.env.get("HOME") ?? "", CUE: Deno.env.get("CUE") ?? "cue", FLAKES_FILE: "0", ...(Deno.env.get("TMPDIR") ? { TMPDIR: Deno.env.get("TMPDIR") } : {}), ...(Deno.env.get("CI") ? { CHANNEL: "chrome" } : {}), ...env };
      const signal = AbortSignal.timeout(170_000);
      let r;
      try { r = await new Deno.Command(Deno.execPath(), { args: ["run", "--no-config", "-A", "--preload", new URL("./nolookup.js", import.meta.url).pathname, "tests/scenarios.ts", `http://127.0.0.1:${server.addr.port}`], cwd: `${dir}/app`, clearEnv: true, env: clean, stdout: "piped", stderr: "piped", signal }).output(); }
      catch { r = { code: -1, stdout: new Uint8Array(), stderr: new Uint8Array() }; }
      // On abort Deno returns the killed child's status (143), it does not throw.
      const timedOut = signal.aborted;
      const out = new TextDecoder().decode(r.stdout) + new TextDecoder().decode(r.stderr);
      return {
        exit: r.code,
        missing: out.split("\n").filter((l) => l.includes("did not occur")).sort(),
        rerunAlone: out.includes("failsFirst fails alone too"),
        looped: out.includes("main thread was in"),
        detailFailed: out.includes("the detail flag could not be read"),
        timedOut,
        summary: out.split("\n").find((l) => /^scenarios: \d+ passed/.test(l)) ?? "",
        reported: out.includes("page errors (report only, not failing):\n") ? out.split("page errors (report only, not failing):\n")[1].split("\npage errors:")[0].trim().split("\n").filter((l) => /^[A-Za-z]+\//.test(l)) : [],
        errors: out.includes("page errors:") ? out.split("page errors:")[1].trim().split("\n").filter((l) => /^[A-Za-z]+\//.test(l)) : [],
        out: out.slice(-4000),
        flagsLine: out.split("\n").find((l) => l.includes("the flag server has none of")) ?? "",
        verdict: flagd ? await Deno.readTextFile(`${dir}/verdict.json`).then((t) => JSON.parse(t), () => null) : null,
        records: flagd ? await recordsUnder(`${dir}/home/.cache/pronto/scenarios`) : [],
      };
    } finally { await server.shutdown(); await other.shutdown(); await Deno.remove(dir, { recursive: true }).catch(() => {}); }
  })();
  declaredRuns.set(key, run);
  return run;
}

// What an http step does with an answer that redirects (scenarios/redirect.ts): "answer", or the method it asks again with ("GET", else "same") and where.
import { follow } from "../../harness/files/tests/scenarios/redirect.ts";
export function redirect(status, method, location) {
  const r = follow(status, method, location, new URL("http://door.test/a/b"));
  return r.answer ? "answer" : `${r.get ? "GET" : "same"} ${r.next.href}`;
}
// What a second attempt of a scenario (a throttled wedge run again) sees of the declared errors the first provoked (scenarios/pageerrors.ts AttemptErrors, one per Run).
import { AttemptErrors } from "../../harness/files/tests/scenarios/pageerrors.ts";
export function secondAttemptMissing(declared, provokedFirst, provokedSecond) {
  const first = new AttemptErrors(), second = new AttemptErrors();
  for (const m of provokedFirst) first.provoke("ana", m);
  for (const m of provokedSecond) second.provoke("ana", m);
  const actors = [{ key: "ana", declared: declared.map((message) => ({ message, required: true })) }], state = { passed: true, unknown: false };
  return { first: first.missing("s1", actors, state).map((e) => e.line), second: second.missing("s1", actors, state).map((e) => e.line) };
}
// When an attempt is held to its declared errors: `state` is {passed, unknown} (every step passed, a page went silent or crashed); `required` is whether the step that throws it ran.
export const missingWhen = (declared, state, required = true) => new AttemptErrors().missing("s1", [{ key: "ana", declared: declared.map((message) => ({ message, required })) }], { passed: true, unknown: false, ...state }).map((e) => e.line);
// Whether a declared message is required, given the scenario's steps (as data) and the paths of those that did not run, each a list of keys from the steps (pageerrors.ts declaredRequired).
import { declaredRequired } from "../../harness/files/tests/scenarios/pageerrors.ts";
export function requiredOf(template, steps, skip = [], actor) {
  const skipped = new Set(skip.map((path) => path.reduce((o, k) => o[k], steps)));
  return declaredRequired(template, steps, skipped, actor);
}

// A click whose handler throws from a timer that another timer started, flushed at once after the click, `times` times on one page (no SES: the lead's probe): how many of
// the throws the flush had not yet counted when it answered (scenarios/pageerrors.ts flush).
export async function nestedTimerMisses(times = 30) {
  const server = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, () => new Response("<!doctype html><button id=go>x</button>", { headers: { "content-type": "text/html" } }));
  const { chromium } = await import("npm:playwright@1.65.1");
  const browser = await chromium.launch(Deno.env.get("CI") ? { channel: "chrome" } : {});
  try {
    const url = `http://127.0.0.1:${server.addr.port}/`;
    const page = await browser.newPage();
    let got = 0;
    const watch = await watchPageErrors(page, () => { got++; }, url.slice(0, -1));
    await page.goto(url);
    await page.evaluate(`document.querySelector("#go").onclick = () => setTimeout(() => setTimeout(() => { throw new Error("nested") }, 0), 0)`);
    let missed = 0;
    for (let i = 0; i < times; i++) {
      got = 0;
      await page.click("#go");
      await watch.flush(5000);
      if (!got) { missed++; await page.waitForTimeout(30); }
    }
    return { missed };
  } finally { await browser.close(); await server.shutdown(); }
}

// A click whose handler fetches and then navigates (`location.href`) to /nav, which the server answers after `delay` ms (and, with `then2`, which navigates again to
// /end, answered after `delay2` ms), `throttle` times slower when it is more than 1; then the flush, then `goto` (or `reload`): how many of `times` fresh pages the
// next navigation failed on, and the last error (scenarios/pageerrors.ts flush: a turn the page's own navigation rejects).
export async function flushThenNavigate({ delay = 50, delay2 = 0, chain = false, throttle = 1, times = 5, then = "goto" } = {}) {
  const server = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, async (r) => {
    const path = new URL(r.url).pathname;
    if (path === "/nav") await new Promise((res) => setTimeout(res, delay));
    if (path === "/end") await new Promise((res) => setTimeout(res, delay2));
    const body = path === "/" ? "<button id=go onclick=\"(async () => { await fetch('/x'); location.href = '/nav' })()\">x</button>"
      : chain && path === "/nav" ? "<script>location.href = '/end'</script>" : "<p>" + path;
    return new Response("<!doctype html>" + body, { headers: { "content-type": "text/html" } });
  });
  const { chromium } = await import("npm:playwright@1.65.1");
  const browser = await chromium.launch(Deno.env.get("CI") ? { channel: "chrome" } : {});
  try {
    const url = `http://127.0.0.1:${server.addr.port}/`;
    let failures = 0, last = null;
    for (let i = 0; i < times; i++) {
      const page = await browser.newPage();
      const watch = await watchPageErrors(page, () => {}, url.slice(0, -1));
      await page.goto(url);
      if (throttle > 1) await (await page.context().newCDPSession(page)).send("Emulation.setCPUThrottlingRate", { rate: throttle });
      await page.click("#go");
      await watch.flush(5000);
      try { await (then === "reload" ? page.reload() : page.goto(url + "next")); } catch (e) { failures++; last = String(e.message).split("\n")[0]; }
      await page.close().catch(() => {});
    }
    return { failures, last };
  } finally { await browser.close(); await server.shutdown(); }
}

// What the flush answers when the page is closed, has crashed, or the browser is gone. `closed`, `crashed` and `disconnected` happen before the flush starts. For `closedDuring`
// and `crashedDuring` the page has requested /nav, which the server HOLDS (no timer) until the flush has returned; the flush starts after that request, and then the page goes away.
// `at` gives the times in ms from the start: the trigger (close or crash call), the page's crash event (crashedDuring), the flush's answer; `pendingAtTrigger` is whether the flush
// had not answered yet when the page went away (the flush waited), and `quick` whether it answered within 1 s of the page going away (for the other kinds, of its start).
export async function flushOfGone(kind) {
  const { chromium } = await import("npm:playwright@1.65.1");
  const browser = await chromium.launch(Deno.env.get("CI") ? { channel: "chrome" } : {});
  let release = () => {};
  const hold = new Promise((r) => { release = r; });
  const server = Deno.serve({ port: 0, hostname: "127.0.0.1", onListen() {} }, async (r) => {
    if (new URL(r.url).pathname === "/nav") await hold;
    return new Response("<!doctype html><button id=go onclick=\"(async () => { await fetch('/x'); location.href = '/nav' })()\">x</button>", { headers: { "content-type": "text/html" } });
  });
  try {
    const url = `http://127.0.0.1:${server.addr.port}/`;
    const page = await browser.newPage();
    const watch = await watchPageErrors(page, () => {}, url.slice(0, -1));
    await page.goto(url);
    const start = Date.now(), at = {};
    // The crash event is awaited after the flush has answered: an answer that comes just before the event reaches this listener is an answer at once.
    const crashEvent = new Promise((r) => page.once("crash", () => { at.crashEvent = Date.now() - start; r(); }));
    // noWaitAfter: the click starts a navigation the server holds, which Playwright would otherwise wait for (30 s) when the navigation is already scheduled as the click returns.
    // The flush starts once /nav has been requested, so it starts while the page navigates.
    if (kind.endsWith("During")) await Promise.all([page.waitForRequest("**/nav"), page.click("#go", { noWaitAfter: true })]);
    if (kind === "closed") await page.close();
    if (kind === "crashed") { const crashed = new Promise((r) => page.once("crash", r)); page.goto("chrome://crash").catch(() => {}); await crashed; }
    if (kind === "disconnected") await browser.close();
    const flushStart = Date.now() - start;
    let answered = false;
    const flushing = watch.flush(20_000).then((a) => { answered = true; at.answer = Date.now() - start; return a; });
    if (kind === "closedDuring") { await new Promise((r) => setTimeout(r, 200)); at.trigger = Date.now() - start; at.pendingAtTrigger = !answered; await page.close(); }
    if (kind === "crashedDuring") { await new Promise((r) => setTimeout(r, 200)); at.trigger = Date.now() - start; at.pendingAtTrigger = !answered; page.goto("chrome://crash").catch(() => {}); }
    const answer = await flushing;
    // quick: for the During kinds, an answer before the trigger is not quick; the crash event is waited for (5 s at most, timer cleared) so the answer can be measured from it.
    let quick;
    if (kind === "crashedDuring") { let t; await Promise.race([crashEvent, new Promise((r) => { t = setTimeout(r, 5000); })]); clearTimeout(t); quick = answer === "answered" && at.crashEvent !== undefined && at.answer >= at.trigger && at.answer - at.crashEvent < 1000; }
    else if (kind === "closedDuring") quick = at.answer >= at.trigger && at.answer - at.trigger < 1000;
    else quick = at.answer - flushStart < 1000;
    return { answer, at, quick };
  } finally { release(); await browser.close().catch(() => {}); await server.shutdown(); }
}

// What an http step's `expect.jsonTypes` finds wrong in an answer (scenarios/answer.ts): the misses, each saying what was wanted and what came back. `json` is the parsed answer, or the text "\u0000none" for an answer that is no JSON.
import { typeMisses } from "../../harness/files/tests/scenarios/answer.ts";
export const jsonTypeMisses = (json, want) => typeMisses(json === "\u0000none" ? undefined : json?.$parse !== undefined ? JSON.parse(json.$parse) : json, want);
