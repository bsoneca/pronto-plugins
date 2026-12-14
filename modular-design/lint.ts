// The lint of an app's modules (modules/modules.cue), run in `test`: `deno run --allow-read --allow-run --allow-env modules/lint.ts`
// from the app's folder. It fails when
//   - a module imports another module's CUE (only the schema is imported; any other module is read through its export),
//   - two modules own overlapping paths (`owns`: dotted paths of the app's data, where a segment may be `*`, `a|b` or
//     a range `1-9`, and a path owns everything under it),
//   - `needs` has a cycle, names a module that is not listed, or a folder under modules/ is not listed,
//   - a module's `reads` (or app.reads) names a module that is not listed, or a module reads itself,
//   - and, once modules.cue has an `app` (the suites no module owns) or a module names `tests`, the unit suites of
//     tests/unit/suites.cue: each in exactly one chunk, and each run by a check of the app's `test`,
//   - and, once modules.cue has an `app`, each evaluated scenario (tests/scenarios/*.cue, schema.cue included) that
//     names no `module: "<chunk>"`, a listed module's name or `app`; a file holding no scenario is no problem.
// Written by pronto-modular-design (modular-design/lint.ts in pronto-plugins): regenerated, do not edit.

type Module = { needs: string[]; reads?: string[]; owns: string[]; tests?: string[] };

const cue = Deno.env.get("CUE") ?? "cue";
const out = await new Deno.Command(cue, { args: ["export", "./modules", "--out", "json"], stdout: "piped", stderr: "piped" }).output();
if (!out.success) {
  console.error(`modules/modules.cue: ${new TextDecoder().decode(out.stderr)}`);
  Deno.exit(1);
}
const doc = JSON.parse(new TextDecoder().decode(out.stdout));
const modules: Record<string, Module> = doc.modules;
const app: { tests?: string[]; reads?: string[]; shared?: string[] } | null = doc.app ?? null;
const names = Object.keys(modules);
const problems: string[] = [];
const cueRun = async (args: string[]) => {
  const r = await new Deno.Command(cue, { args, stdout: "piped", stderr: "piped" }).output();
  const text = new TextDecoder();
  return { ok: r.success, out: text.decode(r.stdout), err: text.decode(r.stderr).trim() };
};

// The module path of the app (cue.mod/module.cue), without its major version.
const mod = (await Deno.readTextFile("cue.mod/module.cue")).match(/^module:\s*"([^"@]+)/m)?.[1];
if (!mod) problems.push("cue.mod/module.cue names no module");

// Folders under modules/ that hold CUE are modules, and are listed.
for await (const e of Deno.readDir("modules")) {
  if (e.isDirectory && !names.includes(e.name) && e.name !== "deps") problems.push(`modules/${e.name} is not listed in modules/modules.cue`);
}

// A module imports only the schema as CUE.
for (const name of names) {
  const dir = `modules/${name}`;
  let files: string[] = [];
  try {
    files = [...Deno.readDirSync(dir)].filter((f) => f.isFile && f.name.endsWith(".cue")).map((f) => `${dir}/${f.name}`);
  } catch {
    if (name !== "schema") problems.push(`${dir} does not exist`);
  }
  for (const f of files) {
    const text = await Deno.readTextFile(f);
    for (const m of text.matchAll(/"([^"\n]+)"/g)) {
      const path = m[1];
      const other = mod && path.startsWith(`${mod}/modules/`) ? path.slice(`${mod}/modules/`.length).split(/[:/]/)[0] : null;
      if (other && other !== "schema" && other !== name) problems.push(`${f} imports the CUE of module ${other}: read its export (deps/${other}.json) instead`);
    }
  }
}

// `needs` names listed modules and has no cycle.
for (const name of names) {
  for (const d of modules[name].needs) if (!names.includes(d)) problems.push(`${name} needs ${d}, which is not listed`);
}

// `reads` names listed modules, and no module reads itself.
for (const name of names) {
  for (const d of modules[name].reads ?? []) {
    if (d === name) problems.push(`${name} reads itself`);
    else if (!names.includes(d)) problems.push(`${name} reads ${d}, which is not listed`);
  }
}
for (const d of app?.reads ?? []) if (!names.includes(d)) problems.push(`app reads ${d}, which is not listed`);

// Once there is an `app`, every scenario names the chunk it belongs to: `module: "<chunk>"`, a listed module's name
// or `app`. The scenarios are read as they evaluate: a file that holds none is no problem, and one module's field is
// not tied to the file it was written in (CUE unifies the folder).
if (app !== null) {
  let files: string[] = [];
  try {
    files = [...Deno.readDirSync("tests/scenarios")].filter((f) => f.isFile && f.name.endsWith(".cue")).map((f) => `tests/scenarios/${f.name}`).sort();
  } catch { /* no tests/scenarios */ }
  if (files.length) {
    const evaluated = await cueRun(["export", ...files, "--out", "json", "-e", "scenarios"]);
    if (evaluated.ok) {
      const parsed: unknown = JSON.parse(evaluated.out);
      if (parsed === null || typeof parsed !== "object") {
        problems.push(`tests/scenarios: scenarios is ${parsed === null ? "null" : typeof parsed}, not an object of scenarios`);
      } else {
        for (const [id, s] of Object.entries(parsed as Record<string, { module?: string } | null>)) {
          const chunk = s?.module;
          if (chunk === undefined) problems.push(`scenario ${id} names no module: add module: "<chunk>" (a module's name, or app)`);
          else if (chunk !== "app" && !names.includes(chunk)) problems.push(`scenario ${id} names module ${chunk}, which modules.cue does not list (a module's name, or app)`);
        }
      }
    } else if (!/(^|\n)reference "scenarios" not found:\s*\n\s*--expression:/.test(evaluated.err)) {
      // Only a folder with no `scenarios` field at all is nothing to check (cue's error on a line of its own: the cue
      // budget wrapper may write lines before it); any other error (a reference inside a
      // scenario that is not found included) is a problem.
      problems.push(`tests/scenarios: ${evaluated.err}`);
    }
  }
}

const state: Record<string, number> = {};
const visit = (n: string, path: string[]) => {
  if (state[n] === 2) return;
  if (state[n] === 1) {
    problems.push(`needs has a cycle: ${[...path.slice(path.indexOf(n)), n].join(" -> ")}`);
    return;
  }
  state[n] = 1;
  for (const d of modules[n]?.needs ?? []) if (names.includes(d)) visit(d, [...path, n]);
  state[n] = 2;
};
for (const n of names) visit(n, []);

// A segment of an `owns` path, as the set of names it stands for (null: any).
const seg = (s: string): Set<string> | null => {
  if (s === "*") return null;
  const out = new Set<string>();
  for (const alt of s.split("|")) {
    const r = alt.match(/^(\d+)-(\d+)$/);
    if (r) for (let i = Number(r[1]); i <= Number(r[2]); i++) out.add(String(i));
    else out.add(alt);
  }
  return out;
};
const meet = (a: string, b: string) => {
  const x = seg(a), y = seg(b);
  return x === null || y === null || [...x].some((v) => y.has(v));
};
// Two paths overlap when, over the length of the shorter, every segment can be the same.
const overlap = (a: string, b: string) => {
  const p = a.split("."), q = b.split(".");
  return p.slice(0, Math.min(p.length, q.length)).every((s, i) => meet(s, q[i]));
};
for (let i = 0; i < names.length; i++) {
  for (let j = i + 1; j < names.length; j++) {
    for (const a of modules[names[i]].owns) {
      for (const b of modules[names[j]].owns) {
        if (overlap(a, b)) problems.push(`${names[i]} owns ${a} and ${names[j]} owns ${b}: two modules never write the same field`);
      }
    }
  }
}

// Every suite in exactly one chunk (the tests of the module whose data it checks, or `app`), run by a check.
const chunked = app !== null || names.some((n) => modules[n].tests !== undefined);
if (chunked) {
  const testing = names.filter((n) => modules[n].tests !== undefined);
  if (names.includes("app")) {
    problems.push("app is the chunk of the suites no module owns (app.tests), not a module's name");
  } else if (!app) {
    problems.push(`${testing.join(", ")} name tests, but modules.cue has no app.tests: the suites are chunked only when app.tests lists the rest`);
  } else {
    const suitesOut = await cueRun(["eval", "tests/unit/suites.cue", "-e", "#Suite"]);
    const suites = [...suitesOut.out.matchAll(/"([^"\n]+)"/g)].map((m) => m[1]);
    if (suites.length === 0) problems.push(`tests/unit/suites.cue: #Suite names no suite${suitesOut.err ? `: ${suitesOut.err}` : ""}`);
    if (suites.length) {
      const chunks: Record<string, string[]> = { app: app.tests ?? [] };
      for (const n of names) if (modules[n].tests) chunks[n] = modules[n].tests!;
      const owners: Record<string, string[]> = {};
      for (const [chunk, list] of Object.entries(chunks)) for (const s of list) (owners[s] ??= []).push(chunk);
      for (const [chunk, list] of Object.entries(chunks)) {
        for (const s of list) if (!suites.includes(s)) problems.push(`${chunk} tests ${s}, which tests/unit/suites.cue does not list`);
      }
      for (const s of suites) {
        const where = owners[s] ?? [];
        if (!where.length) problems.push(`the suite ${s} is in no chunk: list it in the tests of the module whose data it checks, or in app.tests`);
        if (where.length > 1) problems.push(`the suite ${s} is in ${where.length} chunks (${[...where].sort().join(", ")}): a suite runs in exactly one`);
      }
      const checks = await cueRun(["export", ".bayt/checks.yaml", "-e", "say.test.rulemap", "--out", "json"]);
      const run = new Set<string>();
      if (!checks.ok) problems.push(`.bayt/checks.yaml: ${checks.err} (run generate)`);
      else {
        const walk = (v: unknown): void => {
          if (Array.isArray(v)) return v.forEach(walk);
          if (v === null || typeof v !== "object") return;
          for (const [k, x] of Object.entries(v)) {
            if (k !== "cmds" || !Array.isArray(x)) {
              walk(x);
              continue;
            }
            for (const c of x as Record<string, unknown>[]) {
              const d = c && typeof c === "object" ? (c as Record<string, unknown>).do : undefined;
              if (typeof d === "string") for (const m of d.matchAll(/tests\/unit\.ts\s+--\s+([a-z][a-z0-9_]*)(?=[\s"'};]|$)/g)) run.add(m[1]);
            }
          }
        };
        walk(JSON.parse(checks.out));
      }
      for (const s of suites) {
        if (!run.has(s)) problems.push(`the suite ${s} has no test check: no check runs tests/unit.ts -- ${s} (program.cue), so no chunk would run it`);
      }
    }
  }
}

if (problems.length) {
  console.error(problems.map((p) => `modules: ${p}`).join("\n"));
  Deno.exit(1);
}
console.log(`modules: ${names.length} modules, no cross-module import, no overlap, no cycle${chunked ? ", every suite in one chunk and run by a check" : ""}, reads name listed modules${app !== null ? ", scenarios name their module" : ""}`);
