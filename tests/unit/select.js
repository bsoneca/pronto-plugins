// Which suites tests/unit.ts may skip: a suite whose inputs hash as they did at its last green
// run is reported cached and not run, as Bazel skips a test whose inputs it has seen pass.
// A suite's inputs are the runner (unit.ts, this file, schema.cue), its own cases as exported, the
// app's lockfiles and Deno, the modules its cases can reach and what the run itself read: the
// files, directories, environment and commands seen through Deno while the suite ran.
// Every app's copy of this file is the same, as unit.ts and schema.cue are (AGENTS.md); its
// cases are brawl-chess's `selection` suite.
import { createHash } from "node:crypto";
import { posix } from "node:path";

export const sha = (data) => createHash("sha256").update(data).digest("hex");

// The namespaces a suite's cases call ("chess.perft" calls chess), through `map` too.
export function called(cases) {
  const names = new Set();
  const visit = (act) => {
    if (!act || typeof act !== "object") return;
    if (typeof act.call === "string") names.add(act.call.split(".")[0]);
    if (act.map) visit(act.map);
  };
  for (const c of cases) for (const step of c.steps) visit(step);
  return [...names].sort();
}

// Each import of the registry's source, with the namespace it becomes when that is plain:
// `import * as chess from 'x'`, `r.gold = await import('x')`, `apps: () => import('x')`. Any
// other import (named, bare, into a variable) has no namespace: its module is always an input.
export function imports(source) {
  const found = [];
  for (const m of source.matchAll(/import\s+([^'"();]*?)\s*from\s*['"]([^'"]+)['"]/g)) {
    const ns = m[1].trim().match(/^\*\s+as\s+([A-Za-z_$][\w$]*)$/);
    found.push({ spec: m[2], ns: ns ? ns[1] : null });
  }
  for (const m of source.matchAll(/(?:^|[;\n])\s*import\s*['"]([^'"]+)['"]/g)) found.push({ spec: m[1], ns: null });
  for (const m of source.matchAll(/import\(\s*['"]([^'"]+)['"]\s*\)/g)) {
    const before = source.slice(source.lastIndexOf("\n", m.index) + 1, m.index);
    const ns = before.match(/(?:\.([A-Za-z_$][\w$]*)\s*=|(?:^|[{,\s])([A-Za-z_$][\w$]*)\s*:)\s*(?:\(\s*\)\s*=>\s*)?(?:await\s+)?$/);
    found.push({ spec: m[1], ns: ns ? (ns[1] ?? ns[2]) : null });
  }
  // A namespace the registry itself reads (`r.match` handed to another module's load) or passes
  // to a call is used whatever the cases call: its module is always an input.
  const used = (ns) => new RegExp(`\\.${ns}\\b(?!\\s*=[^=])|\\(\\s*${ns}\\s*[,)]|,\\s*${ns}\\s*\\)`).test(source);
  return found.map((f) => (f.ns && used(f.ns) ? { ...f, ns: null } : f));
}

// The registry's imports a suite needs: all but those whose every import names a namespace its
// cases never call. A specifier the source does not show plainly is kept.
export function needed(specs, found, calls) {
  const call = new Set(calls);
  return specs.filter((spec) => {
    const of = found.filter((f) => f.spec === spec);
    return of.length === 0 || of.some((f) => f.ns === null || call.has(f.ns));
  });
}

// The modules reachable from the roots in a module graph ({specifier: [specifier, ...]}).
export function reach(graph, roots) {
  const seen = new Set();
  const todo = [...roots];
  while (todo.length) {
    const at = todo.pop();
    if (seen.has(at)) continue;
    seen.add(at);
    for (const next of graph[at] ?? []) todo.push(next);
  }
  return [...seen].sort();
}

// A directory a tree hash leaves out, by its name or its path from the app: dependencies, history and scratch,
// and pronto's own development output (.pronto/development, rewritten on every test run, never an input).
export const treeSkips = (name, fromApp) => [".git", "node_modules", ".task", "dist", ".certs"].includes(name) || fromApp === ".pronto/development";

// The flags a suite's deno runs take for the lock it is held to (UNIT_LOCK, PRONTO-973): none when there is none,
// so deno's own lookup stands; else that lock, frozen, so a module the lock does not name fails the run.
export const lockArgs = (lock) => lock ? [`--lock=${lock}`, "--frozen"] : [];

// One key for a list of input lines, whatever their order.
export const key = (lines) => sha([...new Set(lines)].sort().join("\n"));

// The CUE_* variables of an environment (CUE_EXPERIMENT and the like) as sorted `name=value` pairs, but CUE and CUE_BUDGET_REAL,
// which name the binary and are keyed by its contents.
export const cueEnv = (env) => Object.keys(env ?? {}).filter((n) => n.startsWith("CUE_") && n !== "CUE_BUDGET_REAL").sort().map((n) => `${n}=${env[n]}`);

// The key of the cases' exported evaluation (PRONTO-3884): the app's files by content (`entries`, [path from the app, sha], whatever
// their order) and `extra`: the case files, the sha of the cue binary in use (`cue`; null when it cannot be found: no key, no cache),
// the CUE_* variables (`env`, from cueEnv) and the sha of unit.ts and select.js. Same inputs, same key; one byte of any file, or
// another case list, cue binary or CUE_* value, another.
export const casesKey = (entries, extra) => extra.cue == null ? null : key([
  ...entries.map(([p, h]) => `file ${p} ${h}`),
  ...(extra.files ?? []).map((f) => `case ${f}`),
  `cue ${extra.cue}`, ...(extra.env ?? []).map((e) => `env ${e}`), `unit ${extra.unit ?? ""}`, `select ${extra.select ?? ""}`,
]);

// The name a suite's record goes by: its static inputs, so a record is only ever looked up by
// the trees whose cases, runner, toolchain and modules are these.
export const slotOf = (base) => key(base);

// A record holds for these inputs only when its key is theirs, observed part included: a record
// another tree wrote for other inputs, or a half-written one, never does.
export const holds = (last, now) => !!last && typeof last.key === "string" && key(now) === last.key;

// The rule for UNIT_SUITES (the env naming which suites run): the chunk this suite is in.
export function chunk(env, suite, listed) {
  // "-" means no suite: unset or empty already means all, so a run that selected nothing needs a value of its own.
  if ((env ?? "").trim() === "-") return "other";
  const names = (env ?? "").split(/[\s,]+/).filter(Boolean);
  if (!names.length) return "all";
  const unknown = names.filter((name) => !/^[a-z][a-z0-9_]*$/.test(name) || !listed.includes(`"${name}"`));
  if (unknown.length) throw new Error(`UNIT_SUITES names what tests/unit/suites.cue does not list: ${unknown.join(", ")}`);
  return names.includes(suite) ? "this" : "other";
}

// The modules chunk X's tests may depend on (modules/chunks.json, PRONTO-3760): X, what it needs and reads and the
// schema, sorted. app.reads is read by the app chunk only; a chunk the file does not list still gets X and the schema.
export function reachOf(chunks, X) {
  const m = chunks?.modules?.[X] ?? {};
  return [...new Set([X, ...(m.needs ?? []), ...(m.reads ?? []), ...(X === "app" ? (chunks?.app?.reads ?? []) : []), "schema"])].sort();
}

// What changes everything: a change to one of these app-relative paths ("dir/**": anything under dir) runs every chunk.
const everything = [
  "mise.lock", ".mise.toml", "deno.json", "deno.jsonc", "deno.lock", "package.json", "hatch-src/package.json", "hatch-src/package-lock.json", "cue.mod/**", "saytw",
  "tests/unit.ts", "tests/unit/select.js", "tests/unit/pick.ts", "tests/unit/schema.cue", "tests/unit/suites.cue", "tests/unit/registry.js", "tests/scenarios/schema.cue", "tests/scenarios/select.ts",
  "modules/modules.cue", "modules/modules_plugin.cue", "modules/build.nu", "modules/lint.ts", "modules/schema/**", "spec/schema.js", "program.cue", ".say.cue", ".bayt/**", ".github/**",
];
const isEverything = (f) => everything.some((p) => p.endsWith("/**") ? f.startsWith(p.slice(0, -2)) : f === p);
// JSON with its keys in order, so two parses of one document compare as text.
const plain = (v) => JSON.stringify(v, (_, x) => x && typeof x === "object" && !Array.isArray(x) ? Object.fromEntries(Object.keys(x).sort().map((k) => [k, x[k]])) : x);

// The suites a unit case file names (`suite: "<name>"`), sorted: a file whose suite is not written as a literal says none.
export const suitesIn = (text) => [...new Set([...(text ?? "").matchAll(/\bsuite:\s*"([a-z][a-z0-9_]*)"/g)].map((m) => m[1]))].sort();

// The module a generated or module file belongs to: modules/<m>/** (deps/ too), hatch-src/src/spec/<m>.js, spec/joined/<m>.json.
export const moduleOf = (f) => /^modules\/([^/]+)\//.exec(f)?.[1] ?? /^hatch-src\/src\/spec\/([^/]+)\.js$/.exec(f)?.[1] ?? /^spec\/joined\/([^/]+)\.json$/.exec(f)?.[1] ?? null;

// A record line split: its kind (the word up to the first space) and its path (up to the last space, so a path may hold a space).
const parts = (line) => {
  const sp = line.indexOf(" ");
  const kind = sp === -1 ? line : line.slice(0, sp);
  const rest = sp === -1 ? "" : line.slice(sp + 1);
  const last = rest.lastIndexOf(" ");
  return { kind, p: last === -1 ? rest : rest.slice(0, last) };
};

// Whether a record line of a suite's green run names a changed file `f`: `read` and `module` lines exactly; `stat`,
// `dir` and `tree` lines by prefix on a path boundary (a changed file under the directory, or the path itself).
// Env and cmd lines name no file.
export function lineConcerns(line, f) {
  const { kind, p } = parts(line);
  if (f.startsWith("../") && !p.startsWith("..")) return false;
  if (kind === "read" || kind === "module") return p === f;
  if (kind !== "stat" && kind !== "dir" && kind !== "tree") return false;
  const dir = p.replace(/\/+$/, "");
  return dir === "" || dir === "." || f === dir || f.startsWith(`${dir}/`);
}

// Whether a record line names the changed file f for the ownerless rule (stricter than lineConcerns): a read or module line whose
// path is f exactly, or a tree line whose directory is f or holds it. "" and "." are not a directory a file is named by (a tree of
// the whole app names no file). dir and stat lines name no file.
export function namesFile(line, f) {
  const { kind, p } = parts(line);
  if (kind === "read" || kind === "module") return p === f;
  const d = p.replace(/\/+$/, "");
  return kind === "tree" && d !== "" && d !== "." && (f === d || f.startsWith(`${d}/`));
}

// Paths that are not inputs of a whole run: a change to one selects every chunk neither as an `everything` path nor as
// an ownerless file. A suite that does read one (a probe reading a served Dockerfile) records the read, and the read
// rule above still selects its chunk. Among them: the bundle's hash (its sources are the inputs), pronto's facts, and
// the images' Dockerfiles, since a unit suite runs on the host and never in an image (PRONTO-4419).
export const nonInputs = ["*.md", "tests/scenarios/*.cue", "journal/**", "docs/**", ".gitignore", "hatch-src/.bundle-sha", ".pronto/facts/**", ".bayt/Dockerfile*"];
// "*.md": any .md; otherwise a glob of the app-relative path, "**" any run of characters and "*" any within one segment.
const glob = (p) => new RegExp(`^${p.replace(/[.+?^${}()|[\]\\]/g, "\\$&").replace(/\*\*/g, "\0").replace(/\*/g, "[^/]*").replaceAll("\0", ".*")}$`);
const isNonInput = (f) => nonInputs.some((p) => p === "*.md" ? f.endsWith(".md") : glob(p).test(f));

// What a changed file outside the app (`f` relative to the repository, `prefix` the app's own path in it, "" or "apps/x/") does:
// the tool pins of the app or of a folder above it, and everything under .github/, change every chunk; anything else is ignored.
export function outsideVerdict(files, prefix) {
  const outside = files.filter((f) => !f.startsWith(prefix));
  const pin = (f) => /(^|\/)(mise\.lock|\.mise\.toml|mise\.toml)$/.test(f) && prefix.startsWith(f.slice(0, Math.max(0, f.lastIndexOf("/") + 1)));
  const trigger = outside.find((f) => f.startsWith(".github/") || pin(f));
  return trigger ? { all: `${trigger} is outside the app and changes every chunk`, ignored: outside.length - 1 } : { all: null, ignored: outside.length };
}

// The changed paths outside the app (prefix "" or "apps/x/"), as a record of the app names them ("../x" from inside it), sorted.
export function outsidePaths(all, prefix) {
  return all.filter((f) => !f.startsWith(prefix)).map((f) => posix.relative(prefix === "" ? "." : prefix, f)).sort();
}

// Why a run covers everything whatever the diff says: a push to main (the merge base is HEAD, an empty diff) or a forced run.
export const baseVerdict = ({ mb = null, head = null, force = false }) => force ? "forced" : mb && head && mb === head ? "push to main" : null;

// What pick.ts prints for a touched() answer: every chunk and suite under a reason that holds for all, else the touched ones.
export function pickOutput(now, reason) {
  if (!now) return { suites: "all", ...(reason ? { why: { all: reason } } : {}) };
  const names = Object.keys(now.head.chunks ?? {}).sort();
  if (reason) return { chunks: names, suites: "all", why: { all: reason } };
  const { head, all, chunks, why } = now;
  const out = now.ignored ? { outside: `${now.ignored} changed file(s) outside the app are ignored: none is a tool pin or under .github/` } : {};
  return { chunks, suites: all ? "all" : [...new Set(chunks.flatMap((c) => head.chunks[c]))].sort(), why, ...out };
}

// Which unit chunks a change touches. `base` and `head` are modules/chunks.json as parsed at the merge base and now (null
// where absent), `files` the changed paths relative to the app, `records` each suite's record lines of its green runs
// ("file <path> <hash>", "read <path> <hash>", "dir|tree|stat <path> <hash>"; a suite with none has no record),
// `caseSuites` the suites each changed tests/unit/*.cue names, at head and base. All is true, and every chunk selected,
// whenever the change cannot be judged narrowly: no head or base, an everything-trigger, a change to chunks.json beyond
// its exports, a file of app.shared, a case file naming no suite. Otherwise a chunk is selected for the first reason that
// holds: its own files (a changed case file selects the chunks of every suite it holds), an export in its reach that changed,
// a changed file a record of its suites read, or a suite with no record.
export function touched({ base, head, files, records, caseSuites, outside = [] }) {
  if (!head) return { all: true, chunks: [], why: {} };
  const names = Object.keys(head.chunks ?? {}).sort();
  const everyChunk = (reason) => ({ all: true, chunks: names, why: Object.fromEntries(names.map((c) => [c, reason])) });
  if (!base) return everyChunk("no chunks.json at the merge base");
  const trigger = files.find((f) => isEverything(f) && !isNonInput(f));
  if (trigger) return everyChunk(`${trigger} changes every chunk`);
  const { exports: _b, ...baseRest } = base;
  const { exports: _h, ...headRest } = head;
  if (plain(baseRest) !== plain(headRest)) return everyChunk("modules/chunks.json changed beyond its exports");
  const shared = files.find((f) => (head.app?.shared ?? []).includes(f));
  if (shared) return everyChunk(`${shared} is shared by every chunk`);
  const cases = files.filter((f) => /^tests\/unit\/[^/]+\.cue$/.test(f));
  const named = {};
  for (const f of cases) {
    const found = caseSuites?.[f] ?? [];
    if (!found.length) return everyChunk(`${f} changed and names no suite`);
    named[f] = found;
  }
  const why = {};
  for (const X of names) {
    const suites = head.chunks[X];
    const caseFile = cases.find((f) => named[f].some((s) => suites.includes(s)));
    const own = files.find((f) => moduleOf(f) === X) ?? caseFile;
    if (own) { why[X] = `its own file ${own} changed`; continue; }
    const moved = reachOf(head, X).find((m) => (base.exports ?? {})[m] !== (head.exports ?? {})[m]);
    if (moved) { why[X] = `the export of ${moved} changed`; continue; }
    const other = files.find((f) => { const m = moduleOf(f); return m && !names.includes(m) && reachOf(head, X).includes(m); });
    if (other) { why[X] = `${other} is a file of ${moduleOf(other)}, in its reach`; continue; }
    const read = files.map((f) => [f, suites.find((s) => (records?.[s] ?? []).some((l) => lineConcerns(l, f)))]).find(([, s]) => s);
    if (read) { why[X] = `${read[0]} is read by a green run of suite ${read[1]}`; continue; }
    const bare = suites.find((s) => !(records?.[s] ?? []).length);
    if (bare) why[X] = `suite ${bare} has no record`;
  }
  // An app file a child process imports, which no record names, must select every chunk, or the run stays green over an unrecorded input.
  // A file is owned when moduleOf names a known module or chunk; any other app file is the tree's to judge. modules/chunks.json
  // was judged above: beyond its exports it selected every chunk, and an export that moved selected the chunks it reaches.
  const owned = (m) => m !== null && (Object.hasOwn(head.modules ?? {}, m) || Object.hasOwn(head.chunks ?? {}, m));
  const ownerless = files.find((f) => f !== "modules/chunks.json" && !outside.includes(f) && !owned(moduleOf(f)) && !/^tests\/unit\/[^/]+\.cue$/.test(f) && !isNonInput(f) &&
    !Object.values(head.chunks ?? {}).flat().some((s) => (records?.[s] ?? []).some((l) => namesFile(l, f))));
  if (ownerless) return everyChunk(`${ownerless} changed: no module owns it and no green record names it`);
  // A case file whose suite no chunk holds cannot be judged: run everything.
  const lost = cases.flatMap((f) => named[f]).find((s) => !names.some((X) => head.chunks[X].includes(s)));
  if (lost) return everyChunk(`suite ${lost} is in no chunk`);
  return { all: false, chunks: Object.keys(why).sort(), why };
}

// `touched` for the app at `app` as it stands: modules/chunks.json now and at the merge base with `base`, the files
// changed since (committed; with `worktree`, also staged, unstaged and new ones) and the suites' green records under
// .task/unit (a record counts when it is under 7 days old and saw what it read, as unit.ts keeps it). Null where the
// app has no modules/chunks.json; all where git or the records cannot be read, never a narrower answer.
export function touchedNow(app, { base = "origin/main", worktree = false } = {}) {
  const dir = app.endsWith("/") ? app : `${app}/`;
  const read = (p) => { try { return Deno.readTextFileSync(p); } catch (e) { if (e instanceof Deno.errors.NotFound) return null; throw e; } };
  const text = read(`${dir}modules/chunks.json`);
  if (text === null) return null;
  const head = JSON.parse(text);
  const names = Object.keys(head.chunks ?? {}).sort();
  const safe = (reason) => ({ head, all: true, chunks: names, why: Object.fromEntries(names.map((c) => [c, reason])) });
  const git = (...args) => {
    try {
      const o = new Deno.Command("git", { args, cwd: dir, stdout: "piped", stderr: "null" }).outputSync();
      return o.success ? new TextDecoder().decode(o.stdout) : null;
    } catch { return null; }
  };
  const prefix = git("rev-parse", "--show-prefix")?.trim();
  const mb = git("merge-base", base, "HEAD")?.trim();
  if (prefix === undefined || prefix === null || !mb) return safe("git cannot say what changed since the base");
  // The merge base is HEAD itself: a push to main (or a branch with no commits), whose diff is empty. Run everything.
  const pushed = worktree ? null : baseVerdict({ mb, head: git("rev-parse", "HEAD")?.trim() });
  if (pushed) return safe(pushed);
  const shown = git("show", `${mb}:${prefix}modules/chunks.json`);
  let before = null;
  try { before = shown === null ? null : JSON.parse(shown); } catch { before = null; }
  const listed = worktree
    ? [git("diff", "--name-only", "--no-renames", "-z", mb), git("ls-files", "-o", "--exclude-standard", "--full-name", "-z")]
    : [git("diff", "--name-only", "--no-renames", "-z", `${mb}...HEAD`)];
  if (listed.some((l) => l === null)) return safe("git cannot say what changed since the base");
  const all = [...new Set(listed.flatMap((l) => l.split("\0")).filter(Boolean))];
  const out = outsideVerdict(all, prefix);
  if (out.all) return safe(out.all);
  const files = all.filter((f) => f.startsWith(prefix)).map((f) => f.slice(prefix.length)).sort();
  // The changed files outside the app, by the path a record of the app would name them (../x from inside it).
  const outside = outsidePaths(all, prefix);
  const caseSuites = {};
  for (const f of files.filter((f) => /^tests\/unit\/[^/]+\.cue$/.test(f))) {
    const now = read(`${dir}${f}`);
    const was = git("show", `${mb}:${prefix}${f}`);
    caseSuites[f] = [...new Set([...suitesIn(now), ...suitesIn(was)])].sort();
  }
  const records = {};
  for (const suite of new Set(names.flatMap((c) => head.chunks[c]))) {
    // `.task/unit/_cases` holds the cases' export, never a suite's records.
    if (suite.startsWith("_")) continue;
    let entries = [];
    try { entries = [...Deno.readDirSync(`${dir}.task/unit/${suite}`)]; } catch (e) { if (e instanceof Deno.errors.NotFound) continue; return safe(`.task/unit/${suite} cannot be read`); }
    for (const e of entries) {
      if (!e.name.endsWith(".json")) continue;
      let rec;
      try { rec = JSON.parse(Deno.readTextFileSync(`${dir}.task/unit/${suite}/${e.name}`)); } catch { continue; }
      if (!rec?.observed?.read || !Array.isArray(rec.lines) || !(Date.now() - Date.parse(rec.at) < 6048e5)) continue;
      (records[suite] ??= []).push(...rec.lines);
    }
  }
  // The outside files no record names (lineConcerns) are the ones this run ignores.
  const ignored = outside.filter((f) => !Object.values(records).some((ls) => ls.some((l) => lineConcerns(l, f)))).length;
  return { head, ignored, ...touched({ base: before, head, files: [...files, ...outside], records, caseSuites, outside }) };
}
