// The unit cases (tests/unit/*.cue, their schema says the steps) run as Deno tests: one test a
// case, its steps in order on one value. Run by the `test` verb (program.cue), a suite at a time:
//   deno test --allow-read --allow-env --allow-run tests/unit.ts -- <suite>
// A suite whose inputs are as at its last green run is reported cached and not run (select.js,
// docs/test-selection.md); `-- <suite> --all` or UNIT_ALL=1 runs it anyway.
// UNIT_SUITES picks the suites a run covers: unset or empty, every suite runs as before; a list of
// space or comma separated suite names runs only those, and any other suite prints a
// `<suite>: not this chunk (UNIT_SUITES)` line and exits 0; a name tests/unit/suites.cue does not
// list fails the run.
// A suite the app gives jobs (suites.cue) runs its cases over that many processes at once, each
// every n-th case ("-- <suite> <k>/<n>" runs the k-th share alone).
// Every app shares this file and tests/unit/{select.js,shadow.js,shadow.json,schema.cue}.
// An app owns tests/unit/registry.js and tests/unit/suites.cue.
import { called, casesKey, chunk, cueEnv, holds, imports, key, lockArgs, needed, reach, sha, slotOf, treeSkips } from "./unit/select.js";
import { dirname, relative, resolve } from "node:path";
import { tmpdir } from "node:os";

// Every cue call below, and every child process, runs the cue this repo pins (.mise.toml), never a
// bare `cue` on PATH: a devflow case under Homebrew's cue 0.18 grew without bound and
// nearly took the machine down. CI and callers that set CUE keep control; unset, resolve the pin
// (mise's install, else `mise which cue` reporting that version), through the machine's memory
// budget wrapper when it exists. Self-contained: every app's copy of this file is the same.
if (!Deno.env.get("CUE")) {
  const home = Deno.env.get("HOME") ?? "";
  const appRoot = decodeURIComponent(new URL("../", import.meta.url).pathname);
  const pin = /cue-lang\/cue['"]\s*=\s*(?:\{[^}]*?version\s*=\s*)?['"]([^'"]+)/.exec(Deno.readTextFileSync(appRoot + ".mise.toml"))?.[1];
  if (!pin) throw new Error("no cue-lang/cue pin in .mise.toml: set CUE");
  const runs = (bin: string) => { try { return ((Deno.statSync(bin).mode ?? 0) & 0o111) !== 0; } catch { return false; } };
  const text = (args: string[], cmd: string, cwd?: string) => {
    try { const o = new Deno.Command(cmd, { args, cwd, stdout: "piped", stderr: "null" }).outputSync(); return o.success ? new TextDecoder().decode(o.stdout).trim() : ""; } catch { return ""; }
  };
  const data = Deno.env.get("MISE_DATA_DIR") ?? `${Deno.env.get("XDG_DATA_HOME") ?? `${home}/.local/share`}/mise`;
  let real = `${data}/installs/github-cue-lang-cue/${pin}/cue`;
  if (!runs(real)) {
    real = text(["which", "cue"], "mise", appRoot);
    if (!real || /\bv?(\d+\.\d+\.\d+\S*)/.exec(text(["version"], real))?.[1] !== pin) {
      throw new Error(`cue ${pin} (the .mise.toml pin) is not installed: run \`mise install\` or set CUE`);
    }
  }
  const wrapper = `${home}/.local/share/pronto/cue-budget/cue`;
  if (runs(wrapper)) {
    Deno.env.set("CUE", wrapper);
    Deno.env.set("CUE_BUDGET_REAL", real);
  } else Deno.env.set("CUE", real);
}

const shadowDir = Deno.env.get("UNIT_SHADOW_DIR");
const forced = Deno.args.includes("--all") || !!Deno.env.get("UNIT_ALL") || !!Deno.env.get("SCENARIOS_ALL") || Deno.env.get("STACK_PRIORITY") === "release";
const all = forced || !!shadowDir;
const [suite, share] = Deno.args.filter((a) => a !== "--all");
if (!suite) throw new Error("name the suite (tests/unit/suites.cue)");
// UNIT_SUITES: a suite outside the named chunk says so and exits green, before anything runs.
if (!Deno.env.get("UNIT_OBSERVED_TO")) {
  const unitSuites = Deno.env.get("UNIT_SUITES") ?? "";
  let listed = "";
  if (unitSuites.trim() !== "-" && unitSuites.split(/[\s,]+/).filter(Boolean).length) {
    // The read is conditional on a real name list: "-" (no suite) and an empty value (all) need no suites.cue.
    listed = Deno.readTextFileSync(new URL("./unit/suites.cue", import.meta.url));
  }
  const verdict = chunk(unitSuites, suite, listed);
  if (verdict === "other") {
    await Deno.stdout.write(new TextEncoder().encode(`${suite}: not this chunk (UNIT_SUITES)\n`));
    Deno.exit(0);
  }
}
const dir = new URL("./unit/", import.meta.url).pathname;
// A unit test is a case here, never code: a *.test.* file beside them fails every suite.
const coded = [...Deno.readDirSync(new URL(".", import.meta.url))].filter((f) => /\.test\.[jt]s$/.test(f.name)).map((f) => f.name);
if (coded.length) throw new Error(`write these as cases in tests/unit/*.cue: ${coded.join(", ")}`);
const files = [...Deno.readDirSync(dir)].filter((f) => f.name.endsWith(".cue")).map((f) => dir + f.name).sort();
const app = decodeURIComponent(new URL("../", import.meta.url).pathname);
const rel = (p: string) => relative(app, p) || ".";
// Deno's own calls, kept before the child watches them (below), for the runner's own hashing.
const fs = { readFileSync: Deno.readFileSync.bind(Deno), statSync: Deno.statSync.bind(Deno), readDirSync: Deno.readDirSync.bind(Deno), env: Deno.env.get.bind(Deno.env) };
const hashOf = (p: string) => { try { return sha(fs.readFileSync(p)); } catch { return "absent"; } };
// Every file under `p` but dependencies, history, scratch and pronto's development output
// (.pronto/development, by its path from the app: rewritten on every test run), unsorted; past 20000 files it stops
// at 20001. The `tree` record line and the cases' cache key walk the same way. `links` (the cache key's walk) also takes a
// symlink to a file, and throws at a symlink to a directory (no key, no cache).
function filesUnder(p: string, links = false): string[] {
  const found: string[] = [];
  const walk = (d: string) => {
    for (const e of fs.readDirSync(d)) {
      if (treeSkips(e.name, rel(`${d}/${e.name}`))) continue;
      if (found.length > 20000) return;
      if (e.isDirectory) walk(`${d}/${e.name}`);
      else if (links && e.isSymlink && kindOfDir(`${d}/${e.name}`)) throw new Error(`symlinked directory ${d}/${e.name}`);
      else if (e.isFile || (links && e.isSymlink && kindOfFile(`${d}/${e.name}`))) found.push(`${d}/${e.name}`);
    }
  };
  walk(p);
  return found;
}
const kindOfFile = (p: string) => { try { return fs.statSync(p).isFile; } catch { return false; } };
const kindOfDir = (p: string) => { try { return fs.statSync(p).isDirectory; } catch { return false; } };
// The cue binary the run uses, by its contents: CUE_BUDGET_REAL if set, else CUE, a bare name found through PATH, symlinks resolved.
// null when it cannot be found: the cases' cache is then off.
function cueHash(): string | null {
  try {
    const name = Deno.env.get("CUE_BUDGET_REAL") || Deno.env.get("CUE") || "cue";
    const at = name.includes("/") ? [name] : (Deno.env.get("PATH") ?? "").split(":").filter(Boolean).map((d) => `${d}/${name}`);
    for (const c of at) {
      try { if (!fs.statSync(c).isFile) continue; return sha(fs.readFileSync(Deno.realPathSync(c))); } catch { /* next */ }
    }
  } catch { /* none */ }
  return null;
}
// The parent evaluates the cases once, vet and export side by side, and hands them to its child
// (and to each share's child) in a scratch file: the child runs this file's top level again and
// must not evaluate the CUE a second time (UNIT_CASES_FROM).
// Whoever sets UNIT_CASES_FROM (ci does, once for all its suites) must run `cue vet -c` over the same files first:
// with it set, this file reads the export as it is and vets nothing.
const casesFrom = Deno.env.get("UNIT_CASES_FROM");
let exportedText: string;
if (casesFrom) exportedText = Deno.readTextFileSync(casesFrom);
else {
  // The export is cached by the app's contents (PRONTO-3884): every file of the app (the cases import spec and modules
  // packages and embed JSON), the case files, the cue in use and this runner, hashed by content, never by size or time.
  // A hit skips vet and export; a failed vet or export is never kept, nor an export of a tree that changed while it ran.
  const keyNow = (): string | null => {
    try {
      const found = filesUnder(app, true);
      if (found.length > 20000) return null;
      return casesKey(found.map((f): [string, string] => [relative(app, f), hashOf(f)]).sort((a, b) => a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0), {
        files: files.map(rel), cue: cueHash(), env: cueEnv(Deno.env.toObject()),
        unit: hashOf(app + "tests/unit.ts"), select: hashOf(app + "tests/unit/select.js"),
      });
    } catch { return null; }
  };
  // A forced run neither reads nor maintains the shared export cache.
  const caseKey = all ? null : keyNow();
  const cacheDir = `${app}.task/unit/_cases`;
  let cached = caseKey ? `${cacheDir}/${caseKey}.json` : null;
  let hit: string | null = null;
  if (cached) {
    try {
      if (!Deno.lstatSync(cacheDir).isDirectory || !Deno.lstatSync(cached).isFile) cached = null;
    } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
  }
  if (cached) {
    try { hit = Deno.readTextFileSync(cached); JSON.parse(hit); } catch { hit = null; }
    // A hit refreshes the file's time, so pruning keeps the most recently used.
    if (hit !== null) { try { const now = new Date(); Deno.utimeSync(cached, now, now); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) console.warn(`case cache: could not refresh ${cached}: ${e}`); } }
  }
  if (hit !== null) exportedText = hit;
  else {
    const cue = (args: string[]) => new Deno.Command(Deno.env.get("CUE") ?? "cue", { args, stdout: "piped", stderr: "piped" }).output();
    const [out, exported] = await Promise.all([
      cue(["vet", "-c", ...files]),
      cue(["export", ...files, "-e", "{c: cases, j: jobs}", "--out", "json"]),
    ]);
    if (!out.success) throw new Error("the cases do not meet their schema:\n" + new TextDecoder().decode(out.stderr));
    if (!exported.success) throw new Error(new TextDecoder().decode(exported.stderr));
    exportedText = new TextDecoder().decode(exported.stdout);
    if (cached && keyNow() === caseKey) await persist(cached, exportedText, false, 16);
  }
}
const { c: cases, j: jobs }: { c: Record<string, { suite: string; steps: Step[] }>; j: Record<string, number> } = JSON.parse(exportedText);
// This process's share of the suite, the k-th of n: every case of it when no share is named.
const [k, n] = share ? share.split("/").map(Number) : [0, 1];
const mine = Object.entries(cases).filter(([, c]) => c.suite === suite).filter((_, i) => i % n === k);
// A suite with no cases ran nothing, and nothing run is not green: a misspelt suite fails here.
if (!Object.values(cases).some((c) => c.suite === suite)) throw new Error(`no cases ran: the suite "${suite}" has none in tests/unit/*.cue`);

// --- Selection: the suite's inputs, and its last green run's (.task/unit/<suite>/<slot>.json). ---
// A record is named by the hash of the suite's static inputs (cases, runner, toolchain, modules),
// so trees that differ there never meet in one file, and it is written whole (temp file, rename):
// jobs on other trees may share the folder (ci keeps one per project on the runner machine).
const recordIn = (base: string[]) => `${app}.task/unit/${suite}/${slotOf(base)}.json`;
const registryUrl = new URL("./unit/registry.js", import.meta.url).href;
// A lock the suite is held to (UNIT_LOCK, a path from where the run starts): its graph read, and its cases run, frozen to it,
// and its contents in the record, so a lock that changes runs the suite again. Unset: deno's own lookup, as before.
const lockAt = Deno.env.get("UNIT_LOCK") ? resolve(Deno.env.get("UNIT_LOCK")!) : null;
const locked = lockArgs(lockAt);
// The modules its cases can reach: the registry's imports but those of namespaces never called.
function modules(): string[] | null {
  const info = new Deno.Command(Deno.execPath(), { args: ["info", "--json", ...locked, registryUrl], cwd: app, stdout: "piped", stderr: "null" }).outputSync();
  if (!info.success) return null;
  // deno-lint-ignore no-explicit-any
  const { modules: ms, redirects }: { modules: any[]; redirects: Record<string, string> } = JSON.parse(new TextDecoder().decode(info.stdout));
  const to = (s: string) => redirects[s] ?? s;
  const graph: Record<string, string[]> = {};
  // deno-lint-ignore no-explicit-any
  const byUrl: Record<string, any> = {};
  for (const m of ms) {
    if (shadowDir && (m.error || m.dependencies?.some((d: { code?: { error?: string } }) => d.code?.error))) return null;
    byUrl[m.specifier] = m;
    // deno-lint-ignore no-explicit-any
    graph[m.specifier] = (m.dependencies ?? []).map((d: any) => d.code?.specifier).filter(Boolean).map(to);
  }
  // deno-lint-ignore no-explicit-any
  const deps: any[] = byUrl[registryUrl]?.dependencies ?? [];
  const keep = needed(deps.map((d) => d.specifier), imports(Deno.readTextFileSync(new URL(registryUrl))), called(mine.map(([, c]) => c)));
  const roots = deps.filter((d) => keep.includes(d.specifier) && d.code?.specifier).map((d) => to(d.code.specifier));
  return [registryUrl, ...reach(graph, roots).filter((s) => s !== registryUrl)].map((s) => {
    const m = byUrl[s];
    if (s.startsWith("file:")) return `module ${rel(decodeURIComponent(new URL(s).pathname))} ${hashOf(decodeURIComponent(new URL(s).pathname))}`;
    return m?.local ? `module ${s} ${hashOf(m.local)}` : `module ${s}`;
  });
}
function fixed(): string[] | null {
  const graph = modules();
  if (!graph) return null;
  const perms = ["read", "write", "env", "run", "net", "sys", "ffi"].map((name) => `${name}=${Deno.permissions.querySync({ name } as Deno.PermissionDescriptor).state}`);
  return [
    `suite ${suite}`,
    `cases ${sha(JSON.stringify(mine))}`,
    `jobs ${jobs[suite] ?? 1}`,
    ...["tests/unit.ts", "tests/unit/select.js", "tests/unit/schema.cue", "mise.lock", "deno.json", "deno.jsonc", "deno.lock", "package.json"].map((f) => `file ${f} ${hashOf(app + f)}`),
    ...(lockAt ? [`lock ${rel(lockAt)} ${hashOf(lockAt)}`] : []),
    `deno ${Deno.version.deno}`,
    `args ${JSON.stringify(Deno.args.filter((a) => a !== "--all"))}`,
    `allow ${perms.join(" ")}`,
    `env CUE ${sha(Deno.env.get("CUE") ?? "")}`,
    `env CUE_BUDGET_REAL ${sha(Deno.env.get("CUE_BUDGET_REAL") ?? "")}`,
    ...graph,
  ];
}
// What a run saw, kind by kind, each path or name with its value when first seen: a file's content,
// a directory's names, a path's kind, a variable's value, a tree's files (a directory a command
// was given), a command's line.
type Seen = Record<"read" | "dir" | "stat" | "env" | "tree", Record<string, string>> & { cmd: string[]; open?: string };
const kindOf = (p: string) => { try { const st = fs.statSync(p); return st.isFile ? "file" : st.isDirectory ? "dir" : "other"; } catch { return "absent"; } };
const valueOf: Record<keyof Omit<Seen, "cmd" | "open">, (p: string) => string> = {
  read: (p) => kindOf(p) === "dir" ? "dir" : hashOf(p),
  dir: (p) => { try { return sha([...fs.readDirSync(p)].map((e) => `${e.name}${e.isDirectory ? "/" : ""}`).sort().join("\n")); } catch { return "absent"; } },
  stat: kindOf,
  env: (n) => sha(fs.env(n) ?? ""),
  // Every file under it but dependencies, history, scratch and pronto's development output
  // (.pronto/development, by its path from the app: rewritten on every test run); past 20000 files, never the same.
  tree: (p) => {
    let found: string[];
    try { found = filesUnder(p); } catch { return "absent"; }
    return found.length > 20000 ? `too-many ${Math.random()}` : sha(found.sort().map((f) => `${relative(p, f)} ${hashOf(f)}`).join("\n"));
  },
};
const linesOf = (s: Seen) => [
  ...(["read", "dir", "stat", "env", "tree"] as const).flatMap((k) => Object.entries(s[k]).map(([p, v]) => `${k} ${k === "env" ? p : rel(p)} ${v}`)),
  ...s.cmd.map((c) => `cmd ${c}`),
];
// The same paths and names as they are now.
const linesNow = (s: Seen) => linesOf({
  ...s,
  ...Object.fromEntries((["read", "dir", "stat", "env", "tree"] as const).map((k) => [k, Object.fromEntries(Object.keys(s[k]).map((p) => [p, valueOf[k](p)]))])),
} as Seen);
// The record lives under .task/, which git and bayt's sources leave out. The suites run without
// --allow-write, so it is written by a deno child, which may write (`deno eval`). A file appears
// whole or not at all (written beside, then renamed); `prune` also drops what a week has not touched.
function persist(path: string, content: string | null, prune = false, keep = 0) {
  const to = JSON.stringify(path);
  const code = content === null
    ? `try { Deno.removeSync(${to}); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }`
    : `const d = ${JSON.stringify(dirname(path))}; const data = await new Response(Deno.stdin.readable).text(); Deno.mkdirSync(d, { recursive: true });`
      + (keep ? ` if (!Deno.lstatSync(d).isDirectory) Deno.exit(0);` : "")
      + ` const t = ${to} + "." + crypto.randomUUID() + ".tmp"; Deno.writeTextFileSync(t, data, { createNew: true }); Deno.renameSync(t, ${to});`
      + (prune ? ` for (const e of [...Deno.readDirSync(d)]) { try { if (Date.now() - Deno.statSync(d + "/" + e.name).mtime!.getTime() > 6048e5) Deno.removeSync(d + "/" + e.name); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; } }` : "")
      // `keep`: only the newest n records of the folder stay (the cases' cache).
      + (keep ? ` const all = [];
        if (!Deno.lstatSync(d).isDirectory) Deno.exit(0);
        for (const e of Deno.readDirSync(d)) {
          if (!e.isFile || !/^[a-f0-9]{64}\\.json$/.test(e.name)) continue;
          try { all.push([e.name, Deno.lstatSync(d + "/" + e.name).mtime.getTime()]); }
          catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
        }
        all.sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1));
        for (const [n] of all.slice(${keep})) {
          try { if (Deno.lstatSync(d).isDirectory && Deno.lstatSync(d + "/" + n).isFile) Deno.removeSync(d + "/" + n); }
          catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
        }` : "");
  const child = new Deno.Command(Deno.execPath(), { args: ["eval", code], stdin: "piped", stdout: "null", stderr: "piped" }).spawn();
  const w = child.stdin.getWriter();
  return w.write(new TextEncoder().encode(content ?? "")).then(() => w.close()).then(() => child.output()).then((o) => {
    // A record that cannot be removed or written would mislead the next selection: fail instead.
    if (!o.success) throw new Error(`could not ${content === null ? "remove" : "keep"} ${rel(path)}: ${new TextDecoder().decode(o.stderr)}`);
  });
}

// A rolling hit alone is a prediction. Only a PR with the successful main
// attempt's own artifact can reuse it. Both stores must independently match.
async function predict(base: string[] | null): Promise<((green: boolean, seen: Seen | null) => void) | "skipped" | undefined> {
  if (!shadowDir || !base || share) return;
  const { claim, observation, replay } = await import("./unit/shadow.js");
  const scope = Deno.env.get("UNIT_SHADOW_SCOPE");
  if (!scope) throw new Error("missing shadow scope");
  const write = Deno.env.get("UNIT_SHADOW_WRITE") === "1";
  const slotFor = (inputs: string[] | null) => {
    const cue = cueHash();
    if (!inputs || !cue) return null;
    return slotOf([...inputs, `scope ${sha(scope)}`, `platform ${Deno.build.target}`, `cue ${cue}`,
      `deno-bin ${hashOf(Deno.execPath())}`, `cue-env ${sha(JSON.stringify(cueEnv(Deno.env.toObject())))}`,
      ...[".mise.toml", "tests/unit/shadow.js", "tests/unit/shadow.json"].map((f) => `file ${f} ${hashOf(app + f)}`)]);
  };
  const slot = slotFor(base);
  if (!slot) return;
  const sources = () => key([...fs.readDirSync(dir)].filter((e) => e.name.endsWith(".cue")).map((e) => `${e.name} ${hashOf(dir + e.name)}`));
  const before = sources();
  const read = (names: object) => replay(app, names, () => filesUnder(app), valueOf);
  const { state, finish } = claim(shadowDir, slot, write, read);
  const baseline = Deno.env.get("UNIT_BASELINE_DIR");
  // The child observes Deno I/O, not Node's filesystem or subprocess APIs.
  // Only content-hashed modules and these runtime-pinned builtins qualify.
  // deno info lists no module a computed import( loads, so such a reached file is opaque too.
  const computed = (path: string) => {
    try {
      return new TextDecoder().decode(fs.readFileSync(path)).split("\n").some((l) => !/^\s*(\/\/|\/?\*)/.test(l) &&
        /(?<![\w.$\\])import\s*\(\s*(?!(['"])[^'"\\\n]*\1\s*[,)])(?!`[^`$\\]*`\s*[,)])/.test(l));
    } catch { return true; }
  };
  const opaque = base.some((line) => line.startsWith("module ") && (!/^module node:(crypto|path)$/.test(line) && !/ [a-f0-9]{64}$/.test(line) ||
    !line.slice(7).includes(":") && computed(resolve(app, line.slice(7, line.lastIndexOf(" "))))));
  if (state === "hit" && baseline && !write && !forced && Deno.env.get("GITHUB_EVENT_NAME") === "pull_request" &&
      !opaque && claim(baseline, slot, false, read).state === "hit") {
    console.log(`${suite}: main prediction=hit actual=skipped result=cached cases=${mine.length}`);
    return "skipped";
  }
  console.log(`${suite}: shadow prediction=${state} mode=${write ? "writer" : "reader"}`);
  return (green: boolean, seen: Seen | null) => {
    const candidate = finish && green && seen ? observation(app, seen) : null;
    const observed = candidate && before === sources() && slotFor(fixed()) === slot ? candidate : null;
    const result = finish ? finish(green, observed) : state;
    console.log(`${suite}: shadow prediction=${state} actual=${green ? "pass" : "fail"} result=${result}`);
  };
}

// The cases run in a child `deno test` of this file, its output this one's: the record is kept
// only when that child exits green, so a case failing after its last step (a leaked timer, an
// uncaught rejection) never leaves a green record. The child says what it saw in `observedTo`.
//
// A run that is over before its cases (a hit, a cached suite) ends by itself: `deno test` hands this module's
// output to its reporter through a pipe, and a Deno.exit right after a write can beat that pipe, so the line
// is lost and the run seems to have said nothing (PRONTO-4372, Deno 2.5.0, about 1 run in 250 under load).
// The module registers no test then, and deno ends the run once its output is out.
const observedTo = Deno.env.get("UNIT_OBSERVED_TO");
const ended = !observedTo && await (async () => {
  const base = fixed();
  const compare = await predict(base).catch(() => { console.warn(`${suite}: shadow unavailable`); });
  if (compare === "skipped") return true;
  // deno-lint-ignore no-explicit-any
  let last: any = null;
  const record = base ? recordIn(base) : null;
  try { last = JSON.parse(Deno.readTextFileSync(record!)); } catch { /* never green here */ }
  if (!last?.observed?.read) last = null;
  if (base && last && !all) {
    const now = [...base, ...linesNow(last.observed)];
    if (holds(last, now)) {
      console.log(`${suite}: cached, its ${mine.length} cases were green on these inputs at ${last.at} (--all or UNIT_ALL=1 runs them)`);
      return true;
    }
    const before = new Set(last.lines ?? []);
    // A line is its kind, then the path or name it is about when it has one, then its value.
    const named = ["module", "file", "read", "dir", "stat", "env", "tree"];
    const changed = [...new Set(now.filter((l) => !before.has(l)).map((l) => { const [kind, what] = l.split(" "); return named.includes(kind) ? `${kind} ${what}` : kind; }))];
    console.log(`${suite}: runs, its inputs changed: ${changed.slice(0, 5).join(", ")}${changed.length > 5 ? `, and ${changed.length - 5} more` : ""}`);
  } else if (base) console.log(`${suite}: runs, ${all ? "every suite asked for" : "no green run kept"}`);
  else console.log(`${suite}: runs, its module graph could not be read (deno info)`);
  // A run forgets the last green one until it is green itself.
  // Its own scratch, in the temp dir: no other job's run shares a name with it.
  const pending = `${resolve(tmpdir())}/unit-${suite}-${crypto.randomUUID()}.pending`;
  if (record) await persist(record, null);
  const casesFile = `${pending}.cases`;
  await persist(casesFile, exportedText);
  const granted = ["read", "write", "env", "run", "net", "sys", "ffi"].filter((name) => Deno.permissions.querySync({ name } as Deno.PermissionDescriptor).state === "granted");
  // One child a share, each saying what it saw in its own file; one share is the whole suite.
  const shares = jobs[suite] ?? 1;
  const pendings = Array.from({ length: shares }, (_, i) => shares > 1 ? `${pending}.${i}` : pending);
  if (shares > 1) await Promise.all(pendings.map((to) => persist(to, null)));
  const start = Date.now();
  // The cases are heavy work, about a core a share (PRONTO-4453): each child runs as a job of tests/slot.ts's, which takes its weight from the
  // machine's budget, or none when a holder above it (the gate, `saytw test`) already holds it. A job and not a call of `claim` here, since
  // `deno test` has no --allow-sys and the claim reads the pool's owner (Deno.uid). A copy with no slot.ts beside it (tools/flags, tools/factory)
  // runs its children as before.
  const slotTs = new URL("./slot.ts", import.meta.url).pathname;
  const slotted = (() => { try { return Deno.statSync(slotTs).isFile; } catch { return false; } })();
  const weight = slotted ? String((await import("./slot.ts")).weights.unit) : "";
  const children = pendings.map((to, i) => {
    const run = ["test", "--no-config", ...locked, ...granted.map((p) => `--allow-${p}`), new URL(import.meta.url).pathname, "--", suite, ...(shares > 1 ? [`${i}/${shares}`] : [])];
    return new Deno.Command(Deno.execPath(), {
      args: slotted ? ["run", "-A", "--no-config", ...locked, slotTs, "--weight", weight, "--what", `unit ${suite}${shares > 1 ? ` ${i}/${shares}` : ""}`, "--", Deno.execPath(), ...run] : run,
      env: { UNIT_OBSERVED_TO: to, UNIT_CASES_FROM: casesFile },
      ...(shares > 1 ? { stdout: "piped", stderr: "piped" } : {}),
    }).spawn();
  });
  const codes: number[] = [];
  for (const child of children) {
    // A child killed by a signal has code 1 or none: success is the verdict.
    if (shares === 1) { const s = await child.status; codes.push(s.success ? 0 : (s.code || 1)); continue; }
    const o = await child.output();
    await Deno.stdout.write(o.stdout);
    await Deno.stderr.write(o.stderr);
    codes.push(o.success ? 0 : (o.code || 1));
  }
  const code = codes.find((c) => c !== 0) ?? 0;
  let observed: Seen | null = null;
  if (code === 0 && base) {
    // Each share's snapshot; when one kept none, the run keeps none.
    const each = pendings.map((to): Seen | null => { try { return JSON.parse(Deno.readTextFileSync(to)); } catch { return null; } });
    const got: Seen | null = each.some((x) => !x) ? null : (each as Seen[]).reduce((a, b) => ({
      read: { ...b.read, ...a.read }, dir: { ...b.dir, ...a.dir }, stat: { ...b.stat, ...a.stat }, env: { ...b.env, ...a.env }, tree: { ...b.tree, ...a.tree },
      cmd: [...new Set([...a.cmd, ...b.cmd])].sort(), open: a.open ?? b.open,
    }));
    if (got?.open) console.log(`${suite}: green, not kept: ${got.open}`);
    else if (got) {
      const lines = [...base, ...linesOf(got)];
      // Two shares may have seen different versions of the same dependency.
      if (compare && (shares === 1 || key(linesOf(got)) === key((each as Seen[]).flatMap(linesOf)))) observed = got;
      await persist(record!, JSON.stringify({ key: key(lines), at: new Date().toISOString(), ms: Date.now() - start, observed: got, lines }, null, 1), true);
    }
  }
  try { if (compare) compare(code === 0, observed); }
  catch { console.warn(`${suite}: shadow comparison unavailable`); }
  await Promise.all([...pendings, casesFile].map((to) => persist(to, null)));
  // A run that spawned its children exits with their code, which deno test takes from nothing else. Its lines
  // were written before the persists above, each a process spawned and awaited, so the reporter has had them.
  Deno.exit(code);
})();

// --- The child: what the run reads, writes and spawns, seen through Deno from here on. ---
const temp = resolve(tmpdir());
const task = resolve(app, ".task");
// Nested runners do not inherit the outer suite's store.
if (shadowDir) for (const name of ["UNIT_SHADOW_DIR", "UNIT_SHADOW_WRITE", "UNIT_SHADOW_SCOPE", "UNIT_BASELINE_DIR"]) Deno.env.delete(name);
const seen: Seen = { read: {}, dir: {}, stat: {}, env: {}, tree: {}, cmd: [] };
const wrote = new Set<string>();
const envSet = new Set<string>();
const pathOf = (p: unknown) => {
  const s = p instanceof URL ? p.href : String(p);
  return s.startsWith("file:") ? decodeURIComponent(new URL(s).pathname) : resolve(Deno.cwd(), s);
};
// Seen before the call, so a read that fails (a file absent) is an input too.
const note = (k: keyof Omit<Seen, "cmd" | "open">, p: string) => { if (!(p in seen[k])) seen[k][p] = valueOf[k](p); };
// deno-lint-ignore no-explicit-any
const D = Deno as any;
// deno-lint-ignore no-explicit-any
const watch = (name: string, before: (args: any[]) => void, after?: (result: any) => void) => {
  const f = D[name].bind(Deno);
  // deno-lint-ignore no-explicit-any
  D[name] = (...args: any[]) => {
    before(args);
    const r = f(...args);
    // deno-lint-ignore no-explicit-any
    if (after && r instanceof Promise) return r.then((v: any) => (after(v), v));
    if (after) after(r);
    return r;
  };
};
for (const n of ["readTextFile", "readTextFileSync", "readFile", "readFileSync"]) watch(n, (a) => note("read", pathOf(a[0])));
for (const n of ["open", "openSync"]) watch(n, (a) => { const o = a[1] ?? {}; if (o.write || o.append || o.create || o.truncate || o.createNew) wrote.add(pathOf(a[0])); else note("read", pathOf(a[0])); });
for (const n of ["readDir", "readDirSync"]) watch(n, (a) => note("dir", pathOf(a[0])));
for (const n of ["stat", "statSync", "lstat", "lstatSync"]) watch(n, (a) => note("stat", pathOf(a[0])));
for (const n of ["writeTextFile", "writeTextFileSync", "writeFile", "writeFileSync", "mkdir", "mkdirSync", "remove", "removeSync", "create", "createSync"]) watch(n, (a) => wrote.add(pathOf(a[0])));
for (const n of ["makeTempDir", "makeTempDirSync", "makeTempFile", "makeTempFileSync"]) watch(n, () => {}, (r) => wrote.add(pathOf(r)));
// A variable the suite sets before it reads it is its own, not an input.
const env = Deno.env as unknown as Record<string, (...a: string[]) => unknown>;
for (const n of ["get", "has"]) { const f = env[n].bind(Deno.env); env[n] = (name: string) => { if (!envSet.has(name)) note("env", name); return f(name); }; }
for (const n of ["set", "delete"]) { const f = env[n].bind(Deno.env); env[n] = (name: string, ...rest: string[]) => { if (!(name in seen.env)) envSet.add(name); return f(name, ...rest); }; }
// A copy reads its source. The destination is the suite's own.
for (const n of ["copyFile", "copyFileSync"]) watch(n, (a) => { note("read", pathOf(a[0])); wrote.add(pathOf(a[1])); });
// These reach files or the whole environment around the observer: a shared result keeps nothing.
if (shadowDir) {
  const unseen = (what: string) => { seen.open ??= `it used ${what}`; };
  const toObject = env.toObject.bind(Deno.env);
  env.toObject = () => (unseen("Deno.env.toObject"), toObject());
  // deno-lint-ignore no-explicit-any
  const proc = (globalThis as any).process;
  if (proc) {
    const procEnv = proc.env, builtin = proc.getBuiltinModule?.bind(proc);
    Object.defineProperty(proc, "env", { get: () => (unseen("process.env"), procEnv), configurable: true });
    if (builtin) proc.getBuiltinModule = (name: string) => (unseen("process.getBuiltinModule"), builtin(name));
  }
  // A worker loads its module at run time and reads in another isolate this observer never patches.
  const WorkerOf = globalThis.Worker;
  globalThis.Worker = class extends WorkerOf {
    constructor(...args: ConstructorParameters<typeof Worker>) { unseen("a Worker"); super(...args); }
  };
}
// Resolving a link depends on where it points.
for (const n of ["readLink", "readLinkSync", "realPath", "realPathSync"]) watch(n, (a) => note("stat", pathOf(a[0])));
const local = (host: string) => ["localhost", "127.0.0.1", "[::1]", "::1", "0.0.0.0"].includes(host);
// What another machine answers is not an input it can hash: the suite keeps no record.
const remote = (what: string) => { seen.open ??= `it reached ${what}`; };
const Command = D.Command;
D.Command = class extends Command {
  // deno-lint-ignore no-explicit-any
  constructor(cmd: string | URL, opts?: any) {
    super(cmd, opts);
    const args = (opts?.args ?? []).map(String);
    const cwd = opts?.cwd ? pathOf(opts.cwd) : Deno.cwd();
    seen.cmd.push(JSON.stringify([String(cmd), args, rel(cwd), Object.keys(opts?.env ?? {}).sort().map((k) => `${k}=${sha(String(opts.env[k]))}`)]));
    // A file named in its arguments is read by it; a directory, every file under it.
    for (const a of args) {
      const p = resolve(cwd, a);
      const k = kindOf(p);
      if (k === "file") note("read", p);
      else if (k === "dir") note("tree", p);
    }
  }
};
const fetchOf = globalThis.fetch;
globalThis.fetch = (input: RequestInfo | URL, init?: RequestInit) => {
  const url = new URL(input instanceof Request ? input.url : String(input));
  if (url.protocol === "file:") note("read", decodeURIComponent(url.pathname));
  else if (!local(url.hostname)) remote(url.host);
  return fetchOf(input, init);
};
for (const n of ["connect", "connectTls"]) watch(n, (a) => { if (a[0]?.hostname && !local(a[0].hostname)) remote(a[0].hostname); });
const WebSocketOf = globalThis.WebSocket;
globalThis.WebSocket = class extends WebSocketOf {
  constructor(url: string | URL, protocols?: ConstructorParameters<typeof WebSocket>[1]) {
    const host = new URL(String(url)).hostname;
    if (!local(host)) remote(host);
    super(url, protocols);
  }
};
// A checkout can itself live under TMPDIR. Its inputs are not scratch. During a
// shadow run even a write by this process must not hide an input it read first.
const ours = (p: string) => {
  if (p === task || p.startsWith(task + "/")) return true;
  if (shadowDir && (p + "/").startsWith(app)) return false;
  return p === temp || p.startsWith(temp + "/") || [...wrote].some((w) => p === w || p.startsWith(w + "/"));
};
// What it saw, less its own scratch; a file that changed while it ran keeps nothing.
function snapshot(): Seen {
  const s: Seen = { read: {}, dir: {}, stat: {}, env: { ...seen.env }, tree: {}, cmd: [...new Set(seen.cmd)].sort(), open: seen.open };
  for (const k of ["read", "dir", "stat", "tree"] as const) {
    for (const [p, v] of Object.entries(seen[k])) {
      if (ours(p)) continue;
      if (valueOf[k](p) !== v) s.open ??= `${rel(p)} changed while it ran`;
      s[k][p] = v;
    }
  }
  return s;
}

type Step = Record<string, unknown>;
// deno-lint-ignore no-explicit-any
const registry: Record<string, any> = ended ? {} : await (await import("./unit/registry.js")).registry(suite);

// deno-lint-ignore no-explicit-any
const fnOf = (name: string): (...a: any[]) => any => {
  const [ns, fn] = name.split(".");
  const f = registry[ns]?.[fn];
  if (typeof f !== "function") throw new Error(`no function ${name}`);
  return f;
};
// A non-finite number would stringify as null: a value holding one equals nothing.
const finiteJson = (v: unknown) => { let bad = false; const j = JSON.stringify(v, (_, x) => { if (typeof x === "number" && !Number.isFinite(x)) bad = true; return x; }); return bad ? null : j; };
const same = (a: unknown, b: unknown) => { const x = finiteJson(a), y = finiteJson(b); return x !== null && y !== null && x === y; };
// What of `got` `want` names (a `holds` check): an object's fields named, a list's elements one by
// one when as many, else `got` whole.
function named(got: unknown, want: unknown): unknown {
  if (Array.isArray(want)) return Array.isArray(got) && got.length === want.length ? got.map((g, i) => named(g, want[i])) : got;
  if (want && typeof want === "object" && got && typeof got === "object" && !Array.isArray(got)) {
    return Object.fromEntries(Object.keys(want).map((k) => [k, named((got as Record<string, unknown>)[k], (want as Record<string, unknown>)[k])]));
  }
  return got;
}
// "$" is the value, "$name" a kept one, anywhere in an argument.
function resolveArg(v: unknown, now: unknown, kept: Map<string, unknown>): unknown {
  if (v === "$") return now;
  if (typeof v === "string" && v.startsWith("$")) {
    const [name, ...path] = v.slice(1).split(".");
    if (kept.has(name)) return path.length ? at(kept.get(name), path.join(".")) : kept.get(name);
  }
  if (Array.isArray(v)) return v.map((x) => resolveArg(x, now, kept));
  if (v && typeof v === "object") return Object.fromEntries(Object.entries(v).map(([k, x]) => [k, resolveArg(x, now, kept)]));
  return v;
}
const at = (v: unknown, path: string | number): unknown =>
  String(path).split(".").reduce((x: any, k) => (x == null ? x : k === "length" ? x.length : x[k]), v);

// --- A `sessions` step (PRONTO-1981): real Postgres sessions that overlap, which the one connection of PGlite cannot do. ---
// Its own throwaway cluster (initdb in a temp folder, a unix socket in it), the SQL of `setup` run on it, then the steps in
// order, each on a named session (a psql process that stays open between steps). The value is data, whatever the steps did:
// {steps: [{as, state, blockedBy, out, errors}], errors: {sqlstate: [sessions]}, read, halted}. A step is "blocked" only when
// pg_blocking_pids names another session of the case (a lock wait alone could be autovacuum). `until` says what the step expects:
// "done" or "blocked", or "settled": every statement sent so far has answered, whatever they waited for (a deadlock's victim is
// Postgres's to choose). A step that sees the other halts the run and fails the case, unless the case says `halts: true`, when
// `halted` says which step, wanted and got. What decides the order is only what the monitor session observes (it is asked again
// after a short pause, so a long statement does not keep a core busy). One deadline (`timeout`) holds setup, steps, monitor and
// read; the error names the phase and the sessions still waiting, with their last wait. Errors are SQLSTATEs, never message text.
// No PG* variable of the caller reaches a process started here: each gets only the variables set below.
type Move = { as: string; sql: string; until: "done" | "blocked" | "settled" };
type SessionsSpec = { setup?: { files?: string[]; sql?: string }; steps: Move[]; read?: string; timeout?: number; halts?: boolean };
const textOf = (b: Uint8Array) => new TextDecoder().decode(b);
const sqlstates = (lines: string[]) => lines.flatMap((l) => /^(?:ERROR|FATAL):\s+([0-9A-Z]{5})$/.exec(l)?.[1] ?? []);
const PGPORT = "54329";
// \i, \ir and the like read a file nobody tracks: refused anywhere in the SQL (a string or comment that holds the text is refused too).
const refuseInclude = (text: string) => { if (/\\(i|ir|include|include_relative)\b/.test(text)) throw new Error("sessions: SQL may not include a file with \\i or \\ir: name it in setup.files, so a change to it is seen"); };
let pgBinDir: Promise<string> | null = null;
let mises: string[] = [];
// The stack's own Postgres binaries, never a PATH one: PGBIN (a bin folder) if set, else the tool the app pins, as `mise which` says
// (.mise.host.toml with MISE_ENV=host on a Mac, else .mise.toml): mise on the PATH, SAYT_MISE_BIN, or the newest mise sayt cached.
// The files that pin it and the binary itself are read, so a changed pin is a changed input of the suite.
function pgBin(): Promise<string> {
  return pgBinDir ??= (async () => {
    const found = await (async () => {
      const named = Deno.env.get("PGBIN");
      if (named) return named;
      // The app folder is trusted for this call (mise refuses an untrusted checkout), and mise's own message is kept for the error.
      const said: string[] = [];
      const text = async (cmd: string, args: string[], env: Record<string, string> = {}) => {
        try {
          const o = await new Deno.Command(cmd, { args, cwd: app, env: { ...env, MISE_TRUSTED_CONFIG_PATHS: app }, stdout: "piped", stderr: "piped" }).output();
          if (!o.success) said.push(textOf(o.stderr).trim().split("\n").slice(-2).join(" "));
          return o.success ? textOf(o.stdout).trim() : "";
        } catch (e) { said.push(String(e)); return ""; }
      };
      const home = Deno.env.get("HOME") ?? "";
      const caches = [Deno.env.get("XDG_CACHE_HOME") ? `${Deno.env.get("XDG_CACHE_HOME")}/sayt` : "", `${home}/Library/Caches/sayt`, `${home}/.cache/sayt`];
      const cached = caches.flatMap((c) => { try { return [...Deno.readDirSync(c)].filter((e) => /^mise-v[0-9.]+$/.test(e.name)).map((e) => `${c}/${e.name}/mise`); } catch { return []; } });
      for (const mise of ["mise", Deno.env.get("SAYT_MISE_BIN") ?? "", ...cached.sort().reverse()].filter(Boolean)) {
        for (const env of [{ MISE_ENV: "host" }, {}] as Record<string, string>[]) {
          const path = await text(mise, ["which", "initdb"], env);
          if (path) return dirname(path);
        }
      }
      mises = said;
      return "";
    })();
    if (!found) throw new Error(`sessions: no Postgres binaries (${[...new Set(mises)].filter(Boolean).join(" | ") || "no mise found"}): set PGBIN, or pin github:theseus-rs/postgresql-binaries in the app's .mise.toml (a Mac's .mise.host.toml, run with MISE_ENV=host) and install it with mise; the docker test image leaves the host profile out`);
    for (const f of [".mise.toml", ".mise.host.toml", "mise.host.lock"]) await Deno.readFile(`${app}${f}`).catch(() => null);
    await Deno.readFile(`${found}/initdb`).catch(() => null);
    return found;
  })();
}
const SUPERVISOR = String.raw`trap '' INT TERM HUP PIPE
d=$(mktemp -d "$T/pgs.XXXXXX") || exit 1
trap '"$B/pg_ctl" -D "$d/data" -m immediate -w stop >/dev/null 2>&1; rm -rf "$d"' EXIT
# A unix socket's path holds about 100 bytes.
[ "$(printf %s "$d" | wc -c)" -le 80 ] || { echo "the temp folder $d is too long for a unix socket: set TMPDIR to a shorter one" >&2; exit 1; }
"$B/initdb" -D "$d/data" -U postgres --auth=trust --locale-provider=icu --icu-locale=und --locale=C -E UTF8 --no-sync --no-instructions >/dev/null || exit 1
"$B/pg_ctl" -D "$d/data" -w -t 60 -l "$d/log" -o "$OPTS -c unix_socket_directories='$d'" start >/dev/null || { cat "$d/log" >&2; exit 1; }
echo "$d"
read -r _`;
// One psql process that stays open: a statement is sent with a marker after it on both streams, and answers when each shows it once.
// A psql that ends, or a marker out of turn, is a failure of the run (`bad`), never an answer.
class Psql {
  private child: Deno.ChildProcess;
  private w: WritableStreamDefaultWriter<Uint8Array>;
  private seq = 0;
  private cur: { id: number; out: string[]; err: string[]; got: boolean[]; finish: (r: { out: string[]; err: string[] }) => void } | null = null;
  private pumps: Promise<void>[];
  private tail: string[] = [];
  private closing = false;
  constructor(bin: string, env: Record<string, string>, private name: string, private nonce: string, private bad: (why: string) => void) {
    this.child = new Deno.Command(`${bin}/psql`, {
      args: ["-X", "-q", "-At", "-v", "VERBOSITY=sqlstate"], clearEnv: true, env: { ...env, PGAPPNAME: name },
      stdin: "piped", stdout: "piped", stderr: "piped",
    }).spawn();
    this.w = this.child.stdin.getWriter();
    this.pumps = [this.pump(this.child.stdout, false), this.pump(this.child.stderr, true)];
    Promise.all(this.pumps).then(() => this.child.status).then((s) => {
      if (!this.closing) this.bad(`the psql of session ${this.name} ended (exit ${s.code}) before it answered: ${this.tail.slice(-3).join(" ")}`);
    });
  }
  private async pump(stream: ReadableStream<Uint8Array>, err: boolean) {
    const dec = new TextDecoder();
    let buf = "";
    for await (const chunk of stream) {
      buf += dec.decode(chunk, { stream: true });
      for (let i = buf.indexOf("\n"); i >= 0; i = buf.indexOf("\n")) { this.line(buf.slice(0, i), err); buf = buf.slice(i + 1); }
    }
  }
  private line(l: string, err: boolean) {
    if (err) this.tail.push(l);
    const m = new RegExp(`^@@${this.nonce}:(\\d+)$`).exec(l);
    const c = this.cur;
    if (m) {
      if (!c || +m[1] !== c.id || c.got[err ? 1 : 0]) return this.bad(`session ${this.name} answered out of turn (marker ${m[1]} on ${err ? "stderr" : "stdout"})`);
      c.got[err ? 1 : 0] = true;
      if (c.got[0] && c.got[1]) { this.cur = null; c.finish({ out: c.out, err: c.err }); }
    } else if (c) (err ? c.err : c.out).push(l);
  }
  send(sql: string): Promise<{ out: string[]; err: string[] }> {
    const id = ++this.seq;
    return new Promise((finish) => {
      const pm = `@@${this.nonce}:${id}:p`;
      // After the statement, psql's buffer must hold only the ";" sent to end it: a statement with an open parenthesis (or a BEGIN ATOMIC
      // with no END) is not ended by it, never runs, and the \\p prints it, so it is a failure of the run, not a "done".
      const checked = (r: { out: string[]; err: string[] }) => {
        const at = r.out.lastIndexOf(pm), tail = at < 0 ? [] : r.out.slice(at + 1);
        if (at < 0 || tail.length !== 1 || tail[0] !== ";") this.bad(`session ${this.name}: the statement was not ended (an open parenthesis or BEGIN ATOMIC without END?) and did not run: ${sql.slice(0, 80)}`);
        finish({ out: r.out.slice(0, Math.max(at, 0)), err: r.err });
      };
      this.cur = { id, out: [], err: [], got: [false, false], finish: checked };
      // The ";" has a line of its own: a statement that ends in a "--" comment is still ended. Twice, so that one left open shows in \\p.
      this.w.write(new TextEncoder().encode(`${sql}\n;\n;\n\\echo ${pm}\n\\p\n\\echo @@${this.nonce}:${id}\n\\warn @@${this.nonce}:${id}\n`)).catch(() => {});
    });
  }
  async close() {
    this.closing = true;
    try { this.child.kill("SIGKILL"); } catch { /* gone */ }
    await this.w.close().catch(() => {});
    await Promise.all(this.pumps);
    await this.child.status;
  }
}
// The sessions of the case that wait for another session of the case, by name: pg_blocking_pids, not a wait event.
const BLOCKED = `SELECT a.application_name || ' ' || string_agg(DISTINCT b.application_name, ',') FROM pg_stat_activity a
  CROSS JOIN LATERAL unnest(pg_blocking_pids(a.pid)) AS p(pid) JOIN pg_stat_activity b ON b.pid = p.pid
  WHERE a.application_name LIKE 's\\_%' AND b.application_name LIKE 's\\_%' GROUP BY a.application_name`;

async function sessions(spec: SessionsSpec) {
  const bin = await pgBin();
  const base = { PATH: Deno.env.get("PATH") ?? "/usr/bin:/bin", LC_ALL: "C" };
  const procs = new Set<Deno.ChildProcess>();
  // Every process of this step starts with no variable of the caller's but PATH: a PGSERVICE, PGHOSTADDR or PGPORT of the
  // caller would send the case's SQL to another database.
  const run = async (cmd: string, args: string[], env: Record<string, string>, input?: string) => {
    const p = new Deno.Command(cmd, { args, clearEnv: true, env, stdin: input === undefined ? "null" : "piped", stdout: "piped", stderr: "piped" }).spawn();
    procs.add(p);
    if (input !== undefined) { const w = p.stdin.getWriter(); await w.write(new TextEncoder().encode(input)).catch(() => {}); await w.close().catch(() => {}); }
    const o = await p.output();
    procs.delete(p);
    return { ok: o.success, raw: textOf(o.stdout), out: textOf(o.stdout).trim(), err: textOf(o.stderr).trim() };
  };
  // initdb refuses to run as root: said plainly, not as its own message after a temp folder was made.
  if ((await run("id", ["-u"], base)).out === "0") throw new Error("sessions: initdb refuses to run as root; run the suite as another user");
  // The cluster lives in a supervisor that outlives nothing: it makes the folder, starts Postgres, says where, and waits for its stdin
  // to close (this process ending in any way, SIGKILL included, closes it too); then it stops the cluster by its own pid file and removes
  // the folder. The suites run without --allow-write, so the folder is made by it, which Deno does not hold to that.
  const opts = `-c listen_addresses= -c port=${PGPORT} -c fsync=off -c synchronous_commit=off -c full_page_writes=off -c shared_buffers=8MB -c max_connections=40 -c deadlock_timeout=50ms`;
  const sup = new Deno.Command("sh", { args: ["-c", SUPERVISOR], clearEnv: true, env: { ...base, B: bin, T: tmpdir(), OPTS: opts }, stdin: "piped", stdout: "piped", stderr: "piped" }).spawn();
  const supErr = new Response(sup.stderr).text();
  const supOut = sup.stdout.getReader();
  let said = "";
  for (let r = await supOut.read(); !r.done; r = await supOut.read()) { said += textOf(r.value); if (said.includes("\n")) break; }
  const dir = said.split("\n")[0];
  const open = new Map<string, Psql>();
  let mon: Psql | null = null;
  // A run's end, whichever it is: its processes killed, then the supervisor's stdin closed.
  const cleanup = async () => {
    for (const p of procs) { try { p.kill("SIGKILL"); } catch { /* gone */ } }
    await Promise.all([...open.values(), ...(mon ? [mon] : [])].map((p) => p.close().catch(() => {})));
    await sup.stdin.close().catch(() => {});
    for (let r = await supOut.read(); !r.done; r = await supOut.read());
    await sup.status;
  };
  let clock: ReturnType<typeof setTimeout> | undefined;
  try {
    if (!dir) throw new Error(`sessions: the cluster did not start: ${await supErr}`);
    const env = { ...base, PGHOST: dir, PGPORT, PGUSER: "postgres", PGDATABASE: "postgres" };
    const limit = spec.timeout ?? 30000;
    const lastWait = new Map<string, string>();
    const unfinished = new Set<string>();
    let phase = "setup";
    // The one deadline, and every other way the run fails (a psql that ends): a promise each wait is raced against.
    let stopWith: (e: Error) => void = () => {};
    const stop = new Promise<never>((_, reject) => { stopWith = reject; });
    stop.catch(() => {});
    const guard = <T>(p: Promise<T>) => Promise.race([p, stop]);
    clock = setTimeout(() => stopWith(new Error(`sessions: ${phase} did not finish within ${limit} ms${unfinished.size ? ` (sessions still waiting: ${[...unfinished].map((n) => `${n}: ${lastWait.get(n) ?? "never seen waiting for another session"}`).join("; ")})` : ""}`)), limit);
    const bad = (why: string) => stopWith(new Error(`sessions: ${why}`));
    // psql's own lines, less only the one newline that ends them: a row that is empty is a row.
    const sql = async (text: string) => {
      refuseInclude(text);
      const r = await guard(run(`${bin}/psql`, ["-X", "-q", "-At", "-v", "ON_ERROR_STOP=1", "-f", "-"], env, text));
      if (!r.ok) throw new Error(`sessions: ${phase}: ${r.err}`);
      return r.raw === "" ? [] : r.raw.replace(/\n$/, "").split("\n");
    };
    // Each file of the app's own (read through Deno, so a change to one is a changed input of the suite), then the SQL.
    for (const f of spec.setup?.files ?? []) await sql(await Deno.readTextFile(`${app}${f}`));
    if (spec.setup?.sql) await sql(spec.setup.sql);
    const nonce = crypto.randomUUID().slice(0, 8);
    const monitor = new Psql(bin, env, "mon", nonce, bad);
    mon = monitor;
    const waiting = new Map<string, Promise<void>>();
    // One question at a time: a poll the target's answer outran is still in flight.
    let inflight: Promise<unknown> = Promise.resolve();
    const blockers = async () => {
      const seen = new Map<string, string[]>();
      const q = inflight.then(() => monitor.send(BLOCKED));
      inflight = q;
      for (const l of (await q).out) {
        const [who, by] = l.split(" ");
        seen.set(who.slice(2), by.split(",").map((n) => n.slice(2)));
        lastWait.set(who.slice(2), `blocked by ${by.split(",").map((n) => n.slice(2)).join(", ")}`);
      }
      return seen;
    };
    // Until the target answers; the first sighting of `name` blocked ends it unless `through`. The pause between two polls only
    // paces them: what ends the wait is what the monitor saw.
    const watch = async (target: Promise<void>, name: string, through: boolean) => {
      const done = target.then(() => "done" as const);
      for (;;) {
        const x = await guard(Promise.race([done, blockers()]));
        if (x === "done") return { state: "done" as const, by: [] as string[] };
        if (!through && x.has(name)) return { state: "blocked" as const, by: x.get(name)!.sort() };
        let t: ReturnType<typeof setTimeout> | undefined;
        await guard(Promise.race([done, new Promise((r) => { t = setTimeout(r, 5); })]));
        clearTimeout(t);
      }
    };
    const everything = () => Promise.all([...waiting.values()]).then(() => {});
    const steps: { as: string; state: string; blockedBy: string[]; out: string[]; errors: string[] }[] = [];
    let halted: { step: number; as: string; wanted: string; got: string } | null = null;
    for (const [i, mv] of spec.steps.entries()) {
      phase = `step ${i + 1} (session ${mv.as})`;
      refuseInclude(mv.sql);
      let s = open.get(mv.as);
      if (!s) open.set(mv.as, s = new Psql(bin, env, `s_${mv.as}`, nonce, bad));
      // A session's earlier statement answers first: a statement waits for the session, never overtakes it.
      if (waiting.has(mv.as)) await watch(waiting.get(mv.as)!, mv.as, true);
      const rec = { as: mv.as, state: "done", blockedBy: [] as string[], out: [] as string[], errors: [] as string[] };
      steps.push(rec);
      unfinished.add(mv.as);
      const p = s.send(mv.sql).then((r) => { rec.out = r.out; rec.errors = sqlstates(r.err); unfinished.delete(mv.as); waiting.delete(mv.as); });
      waiting.set(mv.as, p);
      const seen = await watch(mv.until === "settled" ? everything() : p, mv.as, mv.until === "settled");
      rec.state = seen.state;
      rec.blockedBy = seen.by;
      const wanted = mv.until === "blocked" ? "blocked" : "done";
      if (seen.state !== wanted) { halted = { step: i, as: mv.as, wanted, got: seen.state }; break; }
    }
    if (halted && !spec.halts) {
      throw new Error(`sessions: step ${halted.step + 1} (session ${halted.as}) wanted ${halted.wanted} and got ${halted.got}${steps[halted.step].blockedBy.length ? `, blocked by ${steps[halted.step].blockedBy.join(", ")}` : ""} (a case that expects this says halts: true)`);
    }
    if (spec.halts && !halted) throw new Error("sessions: the case says halts: true and no step halted (the locking it expects is gone, or the case changed)");
    let read: string[] = [];
    if (!halted) {
      phase = "the sessions answering before the read";
      await watch(everything(), "", true);
      phase = "read";
      if (spec.read) read = await sql(spec.read);
    }
    const errors: Record<string, string[]> = {};
    for (const r of steps) for (const e of r.errors) (errors[e] ??= []).push(r.as);
    return { steps, errors, read, halted };
  } finally {
    clearTimeout(clock);
    await cleanup();
  }
}

async function act(step: Step, now: unknown, kept: Map<string, unknown>): Promise<unknown> {
  if ("throws" in step) {
    try { await fnOf(step.call as string)(...(resolveArg(step.args ?? [], now, kept) as unknown[])); } catch (e) {
      if (!new RegExp(step.throws as string).test(String((e as Error).message))) throw new Error(`threw "${(e as Error).message}", expected /${step.throws}/`);
      return now;
    }
    throw new Error(`${step.call} did not throw`);
  }
  if ("sessions" in step) return await sessions(step.sessions as SessionsSpec);
  if ("call" in step) return await fnOf(step.call as string)(...(resolveArg(step.args ?? [], now, kept) as unknown[]));
  if ("get" in step) return at(now, step.get as string);
  if ("pick" in step) return (step.pick as (string | number)[]).map((p) => at(now, p));
  if ("filter" in step) return (now as unknown[]).filter((x) => at(x, step.filter as string));
  if ("map" in step) {
    const outs = [];
    for (const x of now as unknown[]) outs.push(await act(step.map as Step, x, kept));
    return outs;
  }
  if ("keep" in step) { kept.set(step.keep as string, now); return now; }
  if ("use" in step) return kept.get(step.use as string);
  if ("value" in step) return resolveArg(step.value, now, kept);
  return now;
}

let green = 0;
if (!ended) {
  for (const [name, c] of mine) {
    Deno.test(`${suite} > ${name}`, async () => {
      let now: unknown = undefined;
      const kept = new Map<string, unknown>();
      for (const [i, step] of c.steps.entries()) {
        now = await act(step, now, kept);
        const why = `step ${i + 1}${step.why ? ` (${step.why})` : ""}`;
        const want = resolveArg(step.expect, now, kept);
        if ("expect" in step && !same(now, want)) throw new Error(`${why}: expected ${JSON.stringify(want)}, got ${JSON.stringify(now)}`);
        if ("near" in step) {
          const { value, within } = step.near as { value: number; within: number };
          if (typeof now !== "number" || !Number.isFinite(now) || Math.abs(now - value) > (within ?? 0.05)) throw new Error(`${why}: expected ${value} ± ${within}, got ${now}`);
        }
        const held = resolveArg(step.holds, now, kept);
        if ("holds" in step && !same(named(now, held), held)) throw new Error(`${why}: expected ${JSON.stringify(held)} in ${JSON.stringify(now)}`);
        // A missing value is matched as "undefined": a case may assert absence so (`matches: "^undefined$"`).
        if ("matches" in step && !new RegExp(step.matches as string).test(String(now))) throw new Error(`${why}: expected /${step.matches}/, got ${JSON.stringify(now)}`);
      }
      green++;
    });
  }
  // Last, after every case: what the run saw, for the parent to keep if the run ends green.
  Deno.test(`${suite} > its inputs kept when every case is green`, async () => {
    if (green === mine.length) await persist(observedTo!, JSON.stringify(snapshot()));
  });
}
