// Which unit chunks and suites a change needs (PRONTO-3760), and the lint that keeps that choice honest. Run from an app's
// folder; an app without modules/chunks.json is not modular and gets every suite.
//   deno run -A tests/unit/pick.ts [--base <ref>]   prints {"chunks", "suites" (a list or "all"), "why"}; base is origin/main
//   deno run -A tests/unit/pick.ts lint [--suggest] exits 1 with a line a violation on stderr; --suggest prints the `reads` that fix them
// The rule is select.js's `touched`; this file only gathers its inputs and checks the declared reach (docs/test-selection.md).
import { baseVerdict, called, imports, moduleOf, needed, pickOutput, reach, reachOf, touchedNow } from "./select.js";
import { loadScenarios } from "../scenarios/load.ts";
import { relative } from "node:path";

const app = Deno.realPathSync(Deno.cwd());
const args = Deno.args;
const arg = (flag: string) => { const i = args.indexOf(flag); return i >= 0 ? args[i + 1] : undefined; };
type Chunks = { chunks: Record<string, string[]>; modules?: Record<string, { needs?: string[]; reads?: string[] }>; app?: { reads?: string[]; shared?: string[] }; sql?: Record<string, string> };

if (args[0] === "lint") Deno.exit(await lint(args.includes("--suggest")));

// A forced run (--all, FORCE=1) says all; a push to main (the merge base is HEAD) is said by touchedNow.
const forced = baseVerdict({ force: args.includes("--all") || !!Deno.env.get("FORCE") });
let now = null;
if (forced) { try { now = { head: JSON.parse(Deno.readTextFileSync("modules/chunks.json")) }; } catch { /* not modular: all */ } }
else now = touchedNow(app, { base: arg("--base") ?? "origin/main" });
console.log(JSON.stringify(pickOutput(now, forced)));

// Both checks of the module reach; returns the exit code.
async function lint(suggest: boolean): Promise<number> {
  let text: string;
  try { text = Deno.readTextFileSync("modules/chunks.json"); } catch (e) { if (e instanceof Deno.errors.NotFound) return 0; throw e; }
  const head: Chunks = JSON.parse(text);
  const names = Object.keys(head.chunks);
  const fixes = new Set<string>();
  const problems: string[] = [];
  const fix = (chunk: string, m: string) => fixes.add(`modules.${chunk}.reads += ${m}`);

  // Check 1: what each suite's cases can reach, as tests/unit.ts keys it, against its chunk's reach.
  const known = new Set([...names, ...Object.keys(head.modules ?? {})]);
  const shared = new Set(head.app?.shared ?? []);
  const regUrl = new URL("tests/unit/registry.js", `file://${app}/`).href;
  const info = new Deno.Command(Deno.execPath(), { args: ["info", "--json", "tests/unit/registry.js"], cwd: app, stdout: "piped", stderr: "piped" }).outputSync();
  if (!info.success) throw new Error(`deno info failed: ${new TextDecoder().decode(info.stderr)}`);
  // deno-lint-ignore no-explicit-any
  const { modules: ms, redirects }: { modules: any[]; redirects: Record<string, string> } = JSON.parse(new TextDecoder().decode(info.stdout));
  const to = (s: string) => redirects[s] ?? s;
  const rel = (u: string) => relative(app, decodeURIComponent(new URL(u).pathname));
  const graph: Record<string, string[]> = {};
  // deno-lint-ignore no-explicit-any
  const byUrl: Record<string, any> = {};
  for (const m of ms) {
    byUrl[m.specifier] = m;
    // A shared file is every chunk's whatever it imports, so the graph stops there.
    // deno-lint-ignore no-explicit-any
    graph[m.specifier] = m.specifier.startsWith("file:") && shared.has(rel(m.specifier)) ? [] : (m.dependencies ?? []).map((d: any) => d.code?.specifier).filter(Boolean).map(to);
  }
  // deno-lint-ignore no-explicit-any
  const deps: any[] = byUrl[regUrl]?.dependencies ?? [];
  const source = Deno.readTextFileSync("tests/unit/registry.js");
  const cue = new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["export", ...[...Deno.readDirSync("tests/unit")].filter((f) => f.name.endsWith(".cue")).map((f) => `tests/unit/${f.name}`).sort(), "-e", "{c: cases}", "--out", "json"], stdout: "piped", stderr: "piped" }).outputSync();
  if (!cue.success) throw new Error(`cue export of the unit cases failed: ${new TextDecoder().decode(cue.stderr)}`);
  const cases: Record<string, { suite: string; steps: unknown[] }> = JSON.parse(new TextDecoder().decode(cue.stdout)).c;
  for (const X of names) {
    const allowed = new Set(reachOf(head, X));
    for (const suite of head.chunks[X]) {
      const mine = Object.values(cases).filter((c) => c.suite === suite);
      const keep = needed(deps.map((d) => d.specifier), imports(source), called(mine));
      const roots = deps.filter((d) => keep.includes(d.specifier) && d.code?.specifier).map((d) => to(d.code.specifier));
      for (const url of reach(graph, roots)) {
        if (!url.startsWith("file:")) continue;
        const file = rel(url);
        if (shared.has(file)) continue;
        const m = moduleOf(file) ?? /^deps\/([^/]+)\.json$/.exec(file)?.[1];
        if (m && known.has(m) && !allowed.has(m)) { problems.push(`suite ${suite} (chunk ${X}) reaches ${file}, module ${m} is not in its reach; add ${m} to modules.${X}.reads`); fix(X, m); }
      }
    }
  }

  // Check 2: each scenario names the chunk it belongs to, and reads no module outside that chunk's reach.
  const spec = await loadScenarios(`${app}/tests/scenarios`);
  // deno-lint-ignore no-explicit-any
  const crud = (v: any, found: string[]) => {
    if (Array.isArray(v)) v.forEach((x) => crud(x, found));
    else if (v && typeof v === "object") {
      if (typeof v.http?.path === "string") { const n = /\/crud\/(?:rpc\/)?([A-Za-z0-9_]+)/.exec(v.http.path)?.[1]; if (n) found.push(n.toLowerCase()); }
      Object.values(v).forEach((x) => crud(x, found));
    }
    return found;
  };
  for (const s of Object.values(spec.scenarios)) {
    const module = (s as { module?: string }).module;
    if (!module || !names.includes(module)) { problems.push(`scenario ${s.id} names no module that is a chunk`); continue; }
    const allowed = new Set(reachOf(head, module));
    for (const n of new Set(crud(s.steps, []))) {
      const m = head.sql?.[n];
      if (m && !allowed.has(m)) { problems.push(`scenario ${s.id} reads ${n}, module ${m} is not in the reach of its module ${module}`); fix(module, m); }
    }
  }

  if (suggest) { for (const f of [...fixes].sort()) console.log(f); return 0; }
  for (const p of problems) console.error(p);
  return problems.length ? 1 : 0;
}
