// Five release guards, the same file in every app (copied unchanged from apps/brawl-chess, as
// tests/unit.ts is): `deno run --allow-read --allow-run [--allow-env] tests/lint.ts generated|image|schema|run|tests`, run in
// the app's folder by the checks program.cue declares. They are test checks, not lint ones:
// lint is skipped when the tree is the one it last passed (bayt's fingerprint of the tree's
// files), and generate returns a hand-edited tree to exactly that, while `image` also reads
// infra/gcp beside the tree. `test` is stamped too (its .bayt/Taskfile.test.yaml skips when the files on disk are as at its last green
// run, which says nothing of git's index), so .say.cue's `test` rule runs `generated` once more beside it, unstamped.
//
// generated: a file `generate` writes must be what the repository holds. The gate runs generate
// before lint, so a hand edit to a generated file (a pin in .mise.toml, a line in .bayt/) is
// already overwritten in the working tree; what is left to see is that the overwrite differs
// from what is staged or committed. So after generate, a generated file that differs from the
// index (or is new and untracked) is a stale or hand-edited one. Fix the source (program.cue,
// cue.mod, ...), run generate, and `git add` the result.
//
// A pronto_derive*.cue or .pronto-derive*/ staged or tracked is a leftover of a generate that was killed while it derived
// (PRONTO-4643), and fails here too: it joins the app's package and can switch the spec off.
//
// The shared copies, in `generated` too: a file every app copies unchanged from apps/brawl-chess
// (.github/ci-shared: tests/slot.ts, tests/unit.ts, ...) must be byte for byte the same in every
// app. ci checks one app, brawl-chess, when only those change (.github/ci-changed.sh), and this
// is what makes that enough: its check names every app whose copy differs.
//
// schema: the two ways a release breaks the live database that no scenario sees (AGENTS.md; once
// only in brawl-chess, PRONTO-173). The replayed SQL of services/database/migrations (.pronto/database/migrations and each raw migration's source from pronto 1.34): Postgres cannot
// change a function's row type in place, so a function that returns rows is dropped before it is
// created again (#619). And the pgroll migrations of .bayt/Dockerfile.migrate: migrate.sh refuses
// one that sorts (plain byte order) before the last one the live database applied (#624). The live
// one is the release record's (~/.cache/pronto/releases/<release>.jsonl, where this Mac released
// the app); main's last is checked too, which the live one never passes. And a pgroll migration the live
// release applied is byte for byte what that release held: pgroll skips a name it has applied, so an edit
// reaches a fresh database and never the live one (PRONTO-2395: a billing migration edited after it was
// applied left production without a table). A change goes in a new migration. Lints, not a SQL parser.
//
// image: a file a check driver reads when it runs must be in the image that runs it. The image
// is what .bayt/Dockerfile.<target> copies (its COPY globs, its parent images', less the
// excludes); the driver is the script in the target's compose command, plus, for the cloud
// rehearsal's driver (release.cue `rehearsal`), the scripts of the checks it replaces and the
// job's own. Reads are followed statically: relative imports, and any string literal that names
// a file or folder of the app (resolved from the reading file, or from the app's folder).
//
// A service image (a stage with an ENTRYPOINT or CMD that starts a script) is checked the same way from its own scripts: see "service images" below.
//
// tests: tests are data (AGENTS.md): a unit test is a case in tests/unit/*.cue, an acceptance a scenario in
// tests/scenarios/*.cue. A git-tracked *.test.ts or *.test.js in the app is a hand-written test, and fails,
// except under a node_modules or vendor folder (code that is not the app's).
//
// run: one argument of a Dockerfile instruction must stay under what Linux passes to a process (one
// argv string is at most 131,071 B, MAX_ARG_STRLEN counting the NUL), and a shell-form RUN is one string: pronto emits a
// served image as one `install -D` per file, all joined into a single RUN, so a page that grows by a
// few dozen files breaks the build of the release only (PRONTO-867). The guard measures the largest
// argument of every RUN, CMD, ENTRYPOINT and HEALTHCHECK in the app's Dockerfiles (continuation lines
// joined; a heredoc's body counts where a RUN hands it to `sh -c`, not where it is a file) and fails over a ceiling: 65,536 B
// (half the limit, room for growth between gates), or the number the app's check passes after `run`.
const app = Deno.cwd();
const decoder = new TextDecoder();

const run = async (cmd: string, args: string[]): Promise<string | null> => {
  try {
    const out = await new Deno.Command(cmd, { args, cwd: app, stdout: "piped", stderr: "null" }).output();
    return out.success ? decoder.decode(out.stdout) : null;
  } catch {
    return null;
  }
};
const text = async (path: string): Promise<string | null> => {
  try {
    return await Deno.readTextFile(`${app}/${path}`);
  } catch {
    return null;
  }
};
const exists = async (path: string): Promise<"file" | "dir" | null> => {
  try {
    const s = await Deno.stat(`${app}/${path}`);
    return s.isDirectory ? "dir" : "file";
  } catch {
    return null;
  }
};
// Scratch state a run makes (tests/scenarios/select.ts's `apart`), never source.
const scratch = new Set([".git", "node_modules", ".task", "dist", ".certs", ".omc", ".claude", ".probe", ".DS_Store"]);
const walk = async(dir: string): Promise<string[]> => {
  const out: string[] = [];
  for await (const e of Deno.readDir(`${app}/${dir}`)) {
    if (scratch.has(e.name)) continue;
    const p = dir ? `${dir}/${e.name}` : e.name;
    if (e.isDirectory) out.push(...await walk(p));
    else out.push(p);
  }
  return out;
};

// ---- layout -------------------------------------------------------------------------------

// Upstream pronto's writer put the build graph in bayt.json and the database's SQL in services/database/migrations until
// 1.32, and writes them under .pronto/ (bayt/project.json with bayt/targets/*.json, database/migrations) from 1.34, where
// .pronto/manifest.json lists every file it wrote. This file is the same in every app, so it reads both: an app is on the new
// layout when that manifest lists a file under a moved folder. (common/layout.ts of pronto-plugins says the same to the plugins'
// own readers; this copy is the harness's, since a shared test file imports nothing an app may not hold.)
const MOVED = [".pronto/bayt/", ".pronto/shell/", ".pronto/docker/", ".pronto/database/"];
export const movedLayout = (manifest: string | null): boolean => {
  if (manifest === null) return false;
  const written = (JSON.parse(manifest).written ?? []) as string[];
  return written.some((f) => MOVED.some((p) => f.startsWith(p)));
};
const onNewLayout = async (): Promise<boolean> => movedLayout(await text(".pronto/manifest.json"));

// The build graph: its name, and its targets by name.
const baytGraph = async (): Promise<{ name?: string; targets: Record<string, unknown> }> => {
  if (!await onNewLayout()) {
    const old = JSON.parse(await text("bayt.json") ?? "{}");
    return { name: old.name, targets: old.targets ?? {} };
  }
  const project = JSON.parse(await text(".pronto/bayt/project.json") ?? "{}");
  const targets: Record<string, unknown> = {};
  if (await exists(".pronto/bayt/targets") === "dir") {
    for (const e of [...Deno.readDirSync(`${app}/.pronto/bayt/targets`)].filter((e) => e.isFile && e.name.endsWith(".json")).sort((a, b) => byteOrder(a.name, b.name))) {
      targets[e.name.slice(0, -".json".length)] = JSON.parse(await text(`.pronto/bayt/targets/${e.name}`) ?? "{}");
    }
  }
  return { name: project.name, targets };
};

// The folders whose SQL the replay check reads: the migrations the app's writer emitted, and on the new layout each raw
// migration at its source too (generate no longer copies it into the emitted folder).
const sqlFolders = async (): Promise<string[]> => {
  if (!await onNewLayout()) return ["services/database/migrations"];
  const dirs = [".pronto/database/migrations"];
  const raw = (JSON.parse(await text(".pronto/check-inputs.json") ?? "{}").rawMigrations ?? []) as { src: string }[];
  for (const r of raw) if (!r.src.startsWith(".pronto/database/migrations/")) dirs.push(r.src);
  return dirs;
};

// ---- generated ----------------------------------------------------------------------------

// A generated file announces itself in its first lines, or is one of the few JSON/TOML files
// generate writes without a header.
const headed = /(generated|written) (by|from)\b|do not edit/i;
const fixed = [".mise.toml", "bayt.json"];

// What pronto's derive writes into the app's folder while it runs (pronto_derive*.cue joins the app's own package and can
// set `_deriving: true`, which switches parts of the spec off; .pronto-derive*/ is its observer's folder) and removes in a
// `finally` that a killed generate never reaches (PRONTO-4643: both rode into a commit, #2859). Staged or tracked, they are
// never the app's.
const deriveLeftover = /^(pronto_derive(?:_[^/]*)?\.cue|\.pronto-derive(?:-[^/]*)?)(\/|$)/;
export const deriveLeftovers = (tracked: string[]): string[] =>
  [...new Set(tracked.flatMap((f) => deriveLeftover.exec(f)?.[1] ?? []))].sort()
    .map((f) => `${f}  (a killed generate's derive left it)`);

export async function generated(): Promise<string[]> {
  const inRepo = await run("git", ["rev-parse", "--show-prefix"]);
  if (inRepo === null) return []; // an image has no checkout to compare with
  const tracked = (await run("git", ["ls-files", "-z", "--", "."]) ?? "").split("\0").filter(Boolean);
  const leftovers = deriveLeftovers(tracked);
  const manifest = JSON.parse(await text(".pronto/manifest.json") ?? '{"written":[]}').written as string[];
  const set = new Set<string>([...manifest, ...fixed]);
  for (const f of tracked) {
    if (f.startsWith(".bayt/") || f.startsWith(".pronto/")) set.add(f);
    else {
      const head = (await text(f))?.slice(0, 300);
      if (head && headed.test(head)) set.add(f);
    }
  }
  // History pronto keeps under .pronto/ is not generate's output: lint's inputs write
  // proto-baseline.json, with main's commit only where CI is set. bayt.json names it
  // `pronto-history`, which every target already leaves out of its inputs.
  const targets = (await baytGraph()).targets;
  const history = new Set<string>(Object.values(targets).flatMap((t) =>
    (t as { srcs?: { defaultExclude?: Record<string, { glob?: string } | null> } }).srcs?.defaultExclude?.["pronto-history"]?.glob ?? []
  ));
  const prefix = inRepo.trim();
  const status = (await run("git", ["status", "--porcelain=v1", "-z", "--", "."]) ?? "").split("\0").filter(Boolean);
  const bad: string[] = [...leftovers];
  for (let i = 0; i < status.length; i++) {
    const code = status[i].slice(0, 2);
    let path = status[i].slice(3).slice(prefix.length);
    if (code[0] === "R" || code[0] === "C") i++; // a rename lists its origin next
    const untracked = code === "??";
    const generatedPath = set.has(path) || path.startsWith(".bayt/") || path.startsWith(".pronto/") ||
      (untracked && path.endsWith("/") && [...set].some((s) => s.startsWith(path)));
    if (!generatedPath || history.has(path)) continue;
    if (untracked || code[1] !== " ") bad.push(`${path}  (${untracked ? "new, not added" : "differs from what is staged"})`);
  }
  return bad;
}

// ---- image --------------------------------------------------------------------------------

const globRe = (g: string): RegExp => {
  let re = "";
  for (let i = 0; i < g.length; i++) {
    const c = g[i];
    if (c === "*" && g[i + 1] === "*") {
      if (g[i + 2] === "/") { re += "(?:.*/)?"; i += 2; } else { re += ".*"; i += 1; }
    } else if (c === "*") re += "[^/]*";
    else if (c === "?") re += "[^/]";
    else if (c === "[") {
      const j = g.indexOf("]", i);
      if (j < 0) re += "\\[";
      else { re += g.slice(i, j + 1); i = j; }
    } else re += c.replace(/[.+^${}()|\\]/g, "\\$&");
  }
  return new RegExp(`^${re}$`);
};
const covers = (globs: string[], path: string): boolean => {
  const parts = path.split("/");
  const prefixes = parts.map((_, i) => parts.slice(0, i + 1).join("/"));
  return globs.some((g) => {
    const re = globRe(g.replace(/^\.\//, "").replace(/\/+$/, ""));
    return prefixes.some((p) => re.test(p));
  });
};

// One entry per COPY: its sources less its own excludes. An image is their union.
type Image = { globs: string[]; excludes: string[] }[];

// What the image of target `name` holds: its own COPYs, and its parents' (FROM and COPY --from).
async function image(project: string, name: string, seen = new Set<string>()): Promise<Image> {
  const out: Image = [];
  if (seen.has(name)) return out;
  seen.add(name);
  const df = await text(`.bayt/Dockerfile.${name}`);
  if (df === null) return out;
  const lines = df.replace(/\\\n/g, " ").split("\n");
  let stage = false;
  const parent = (ref: string) => ref.startsWith(`${project}-`) ? ref.slice(project.length + 1).replace(/_srcs$/, "") : null;
  const into = async (ref: string) => {
    const p = parent(ref);
    if (!p) return;
    const sub = await image(project, p, seen);
    out.push(...sub);
  };
  for (const line of lines) {
    const from = line.match(/^FROM\s+(\S+)\s+AS\s+(\S+)/i);
    if (from) {
      stage = from[2] === name;
      if (stage) await into(from[1]);
      continue;
    }
    if (!stage || !/^COPY\s/.test(line)) continue;
    const words = line.split(/\s+/).slice(1);
    const flags = words.filter((w) => w.startsWith("--"));
    const rest = words.filter((w) => !w.startsWith("--"));
    const src = flags.find((f) => f.startsWith("--from="));
    if (src) { await into(src.slice(7)); continue; }
    out.push({
      globs: rest.slice(0, -1).filter((s) => !s.startsWith("/") && !s.includes("${")),
      excludes: flags.filter((f) => f.startsWith("--exclude=")).map((f) => f.slice(10)),
    });
  }
  return out;
}

// Strings of a source file outside its comments, whether each is an import specifier, and whether it is a path
// resolved from the file itself (`new URL("./x", import.meta.url)`); and the lines of an import() whose argument
// is computed (a variable or a template with ${}), which no static read can follow.
function scan(src: string): { lits: [string, boolean, boolean, boolean][]; computed: number[] } {
  const lits: [string, boolean, boolean, boolean][] = [];
  const computed: number[] = [];
  const line = (at: number) => src.slice(0, at).split("\n").length;
  let i = 0;
  while (i < src.length) {
    const c = src[i];
    if (c === "/" && src[i + 1] === "/") { while (i < src.length && src[i] !== "\n") i++; continue; }
    if (c === "/" && src[i + 1] === "*") { const j = src.indexOf("*/", i + 2); i = j < 0 ? src.length : j + 2; continue; }
    if (c === '"' || c === "'" || c === "`") {
      let j = i + 1, s = "";
      while (j < src.length && src[j] !== c) {
        if (src[j] === "\\") { s += src[j + 1] ?? ""; j += 2; continue; }
        if (c !== "`" && src[j] === "\n") break;
        s += src[j++];
      }
      // A module specifier follows `from` or a bare `import` (a clause), or `import(`; never a property: Array.from("abc"), x.import("y").
      const before = src.slice(Math.max(0, i - 24), i);
      const clause = /(?:^|[^.\w$])(?:from|import)\s*$/.test(before);
      const imported = clause || /(?:^|[^.\w$])import\s*\(\s*$/.test(before);
      if (c === "`" && s.includes("${")) { if (/(?:^|[^.\w$])import\s*\(\s*$/.test(before)) computed.push(line(i)); }
      else lits.push([s, imported, /^\s*,\s*import\.meta\.url\b/.test(src.slice(j + 1, j + 40)), imported && clause && typeOnly(src.slice(Math.max(0, i - 3000), i))]);
      i = j + 1;
      continue;
    }
    if (c === "i" && /^import\s*\(\s*[^\s"'`)]/.test(src.slice(i, i + 40)) && !/[\w$.]/.test(src[i - 1] ?? "")) computed.push(line(i));
    i++;
  }
  return { lits, computed };
}
// `import type ... from` and `export type ... from` are erased before deno runs a file: it runs without the module.
// (`import { type T } from` is not: deno still loads the module, so it counts as an import.) `head` ends where the specifier starts.
const typeOnly = (head: string): boolean => {
  const at = [...head.matchAll(/(?:^|[;\n])\s*(import|export)\b/g)].at(-1);
  return !!at && /^\s*(import|export)\s+type(\s*[{*]|\s+[\w$]+\s+from\b)/.test(head.slice(at.index).replace(/^[;\n]/, ""));
};
const literals = (src: string): [string, boolean][] => scan(src).lits.map(([s, imported]) => [s, imported]);

const norm = (p: string): string | null => {
  const out: string[] = [];
  for (const part of p.split("/")) {
    if (part === "" || part === ".") continue;
    if (part === "..") { if (!out.length) return null; out.pop(); } else out.push(part);
  }
  return out.join("/");
};
const dirOf = (p: string) => p.includes("/") ? p.slice(0, p.lastIndexOf("/")) : "";
const code = /\.(ts|js|mjs|mts|tsx|jsx)$/;
const fileLike = /^[\w@./-]+$/;
// tests/slot.ts is the host tier's (a stack of host processes on a slot): the files it names (".bayt", "cue.mod",
// .bayt/process-compose.yaml) are read there, never in an image. A driver that imports it (load.ts, for `processes`
// and `treeOf`) needs slot.ts itself in the image, not what slot.ts opens. tests/unit/select.js's literals are
// record-line kinds and paths of a checkout, not files a driver opens, so a check that ships select.js needs
// select.js itself in the image, not what it names. The same holds for tests/scenarios/select.ts (PRONTO-4449): it
// hashes the checkout's files and reads its stack's process file (.bayt/process-compose.yaml) on the host, in the local
// gate only, and does nothing in an image.
const hostTier = (f: string) => f === "tests/slot.ts" || f.endsWith("/tests/slot.ts") || f === "tests/unit/select.js" || f.endsWith("/tests/unit/select.js") || f === "tests/scenarios/select.ts" || f.endsWith("/tests/scenarios/select.ts");

// Every file the script reaches, each with the file that read it.
async function reads(entry: string): Promise<Map<string, string>> {
  const found = new Map<string, string>();
  const queue = [entry];
  const visited = new Set<string>();
  while (queue.length) {
    const file = queue.pop()!;
    if (visited.has(file)) continue;
    visited.add(file);
    if (!code.test(file)) continue;
    const src = await text(file);
    if (src === null) continue;
    for (const [lit, imported] of literals(src)) {
      // A host-tier file's imports are followed (the runner crashes at import without them); the paths it merely names are of the host.
      if (hostTier(file) && !imported) continue;
      // A "/path" is a URL the running app serves, not a file the driver opens.
      if (!lit || lit.length > 200 || lit.startsWith("/") || lit.includes("://") || scratch.has(lit.replace(/^(\.\/)?/, "").split("/")[0]) ||!fileLike.test(lit) || !(lit.includes("/") || /\.\w{1,6}$/.test(lit))) continue;
      const relative = lit.startsWith("./") || lit.startsWith("../");
      const tries = relative ? [norm(`${dirOf(file)}/${lit}`)] : [norm(lit), norm(`${dirOf(file)}/${lit}`)];
      for (const t of tries) {
        if (!t) continue;
        const kind = await exists(t);
        if (!kind) continue;
        const files = kind === "dir" ? (await walk(t)).map((f) => f) : [t];
        for (const f of files) {
          if (f === entry) continue;
          if (!found.has(f)) found.set(f, file);
          // What the driver imports it runs, so what that reads counts; a path in a string is
          // only read (a page's flags.js, the scripts a child spawns are named by release.cue,
          // below). A file first seen as a string and imported later is still followed.
          if (imported) queue.push(f);
        }
        break;
      }
    }
  }
  return found;
}

// The shared files (.github/ci-shared) every app holds the same as apps/brawl-chess's: the apps whose
// copy differs, or lacks it where brawl-chess has it. Nothing where this checkout has no brawl-chess
// beside the app or no list.
export async function sharedDiffers(): Promise<string[]> {
  const apps = `${app}/..`;
  const list = await Deno.readTextFile(`${apps}/../.github/ci-shared`).catch(() => "");
  const files = list.split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#"));
  const bad: string[] = [];
  for (const f of files) {
    const canon = await Deno.readFile(`${apps}/brawl-chess/${f}`).catch(() => null);
    if (!canon) continue;
    for await (const e of Deno.readDir(apps)) {
      if (!e.isDirectory) continue;
      const mine = await Deno.readFile(`${apps}/${e.name}/${f}`).catch(() => null);
      if (mine && (mine.length !== canon.length || mine.some((b, i) => b !== canon[i]))) {
        bad.push(`apps/${e.name}/${f} differs from apps/brawl-chess/${f}  (a shared copy: change it in every app at once)`);
      }
    }
  }
  return bad;
}

const scriptsIn = async (command: string): Promise<string[]> => {
  const out: string[] = [];
  for (const w of command.split(/[\s"'`;&|]+/)) {
    if (/\.(ts|js|mjs|nu|sh)$/.test(w) && fileLike.test(w) && await exists(w) === "file") out.push(w);
  }
  return out;
};

export async function missingFromImages(): Promise<string[]> {
  const project: string = (await baytGraph()).name ?? "";
  const targets = new Map<string, string>(); // name -> compose command
  if (await exists(".bayt") === "dir") {
    for (const e of Deno.readDirSync(`${app}/.bayt`)) {
      const m = e.name.match(/^bayt\.(.+)\.json$/);
      if (!m) continue;
      const d = JSON.parse(await text(`.bayt/${e.name}`) ?? "{}");
      const cmd = d.compose?.command;
      if (Array.isArray(cmd)) targets.set(d.name ?? m[1], cmd.join(" "));
    }
  }
  // The cloud rehearsal runs its driver's image with another command: the replaced checks'
  // scripts, run by the job's own script (named in infra/gcp/*.cue beside the job).
  const release = await text("release.cue") ?? "";
  const rehearsal = release.match(/rehearsal:\s*\{([^}]*)\}/)?.[1] ?? "";
  const driver = rehearsal.match(/driver:\s*"([^"]+)"/)?.[1];
  const replaces = [...(rehearsal.match(/replaces:\s*\[([^\]]*)\]/)?.[1] ?? "").matchAll(/"([^"]+)"/g)].map((m) => m[1]);
  const job = rehearsal.match(/job:\s*"([^"]+)"/)?.[1];
  const extra: string[] = [];
  if (driver && targets.has(driver)) {
    for (const r of replaces) if (targets.has(r)) extra.push(...await scriptsIn(targets.get(r)!));
    if (job) {
      try {
        for await (const e of Deno.readDir(`${app}/../../infra/gcp`)) {
          if (!e.name.endsWith(".cue")) continue;
          const infra = await Deno.readTextFile(`${app}/../../infra/gcp/${e.name}`);
          if (!infra.includes(`"${job}"`)) continue;
          for (const l of infra.split("\n")) if (/^\s*args:/.test(l)) extra.push(...await scriptsIn(l));
        }
      } catch { /* no infra beside the app */ }
    }
  }

  const bad: string[] = [];
  for (const [name, command] of targets) {
    const entries = [...await scriptsIn(command), ...(name === driver ? extra : [])];
    if (!entries.length) continue;
    const img = await image(project, name);
    const ignored = (await text(".dockerignore") ?? "").split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#") && !l.startsWith("!"));
    const inImage = (f: string) => !covers(ignored, f) && img.some((c) => covers(c.globs, f) && !covers(c.excludes, f));
    for (const entry of [...new Set(entries)]) {
      if (!inImage(entry)) bad.push(`${name}: ${entry} (its driver script) is not in the image`);
      for (const [f, by] of await reads(entry)) {
        if (!inImage(f)) bad.push(`${name}: ${f} is read by ${by}${by === entry ? "" : ` (run from ${entry})`} but is not in the image`);
      }
    }
  }
  return [...new Set(bad)];
}

// ---- service images -----------------------------------------------------------------------

// A service starts from a script (ENTRYPOINT or CMD of its stage in .bayt/Dockerfile.<target>), and what that script
// imports must be in the image at the place it runs from. That place is where a COPY puts a file (`COPY a/*.ts /app/a/`),
// not the folders the stage's `COPY --parents ... ./` copies into /monorepo for the build's hash: a file held only there
// is not where the entrypoint looks (PRONTO-1832, #1847: a builder importing shell/hatches/interview/project.js crashed
// at its first start). So this models the stage's files by their destination (COPY of a file, a folder, globs, several
// sources, --parents, --exclude, .dockerignore, heredocs, and the parent stages it is FROM or COPY --from), takes every
// script the stage starts or caches (`RUN deno cache|run|check ...`) as a root, follows static imports (relative, absolute,
// through the deno.json the command reads, `export ... from`, import("literal"), new URL("./f", import.meta.url)), and
// names each import whose file the image lacks.
//
// What it cannot read it says, as "limit:" lines on every run, never silently: an image built elsewhere (a library or
// plugin image, the omnishell runtime: files not in the checkout), an image it does not know (a failure: a new unreadable
// image must be taught here), an import() with a computed argument, npm:/jsr:/https: imports (fetched, not copied), a
// generated or heredoc file whose own imports are not read, and an entrypoint that is not a script.

type Opaque = { prefix: string; image: string; why: string; known: boolean };
type Fs = { files: Map<string, string | null>; opaque: Opaque[] };
type Stage = { name: string; from: string; instrs: { op: string; args: string }[] };

const emptyBase = /^(scratch|busybox|alpine|debian|ubuntu|node|denoland\/deno|mcr\.microsoft\.com\/playwright)([:@/-]|$)/;
const builtElsewhere = /^(libraries_|plugins_|ghcr\.io\/bsoneca\/|bonitao\/)/;

async function stagesOf(target: string): Promise<Stage[] | null> {
  const df = await text(`.bayt/Dockerfile.${target}`);
  if (df === null) return null;
  const out: Stage[] = [];
  const lines = df.replace(/\\\n/g, " ").split("\n");
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (!line || line.startsWith("#")) continue;
    const [, op, args] = line.match(/^(\w+)\s*(.*)$/) ?? [];
    if (!op) continue;
    const heredoc = args.match(/<<-?(["']?)(\w+)\1/);
    if (heredoc) { while (i + 1 < lines.length && lines[++i].trim() !== heredoc[2]); }
    if (op.toUpperCase() === "FROM") {
      const m = args.match(/^(?:--\S+\s+)*(\S+)(?:\s+AS\s+(\S+))?/i);
      out.push({ name: m?.[2] ?? "", from: m?.[1] ?? "", instrs: [] });
    } else out.at(-1)?.instrs.push({ op: op.toUpperCase(), args: args.replace(/\$\{?BAYT_DIR\}?/g, "") });
  }
  return out;
}

const here = (wd: string, p: string) => "/" + (norm(p.startsWith("/") ? p : `${wd}/${p}`) ?? "");
const literalPrefix = (g: string) => g.split("/").filter((_, i, a) => !a.slice(0, i + 1).some((s) => /[*?[]/.test(s))).join("/");

// The files a COPY source names: from the checkout, or (an exact path the checkout lacks) generated.
function expand(src: string, tree: string[]): { f: string; rel: string; generated: boolean }[] {
  src = norm(src) ?? src;
  if (src === "") return tree.map((f) => ({ f, rel: f, generated: false }));
  if (!/[*?[]/.test(src)) {
    const dirFiles = tree.filter((f) => f.startsWith(`${src}/`));
    if (dirFiles.length) return dirFiles.map((f) => ({ f, rel: f.slice(src.length + 1), generated: false }));
    return [{ f: src, rel: src.split("/").pop()!, generated: !tree.includes(src) }];
  }
  const re = globRe(src), pre = literalPrefix(src);
  return tree.filter((f) => covers([src], f)).map((f) => {
    if (src.includes("**")) return { f, rel: f.slice(pre.length ? pre.length + 1 : 0), generated: false };
    const parts = f.split("/");
    const at = parts.findIndex((_, i) => re.test(parts.slice(0, i + 1).join("/")));
    const hit = parts.slice(0, at + 1).join("/");
    return { f, rel: hit === f ? parts.at(-1)! : f.slice(hit.length + 1), generated: false };
  });
}

type Ctx = { project: string; tree: string[]; ignore: (f: string) => boolean };

// The files and unreadable parts of target `name`'s own stage, built up from its parent stages and COPYs.
async function stageFs(cx: Ctx, target: string, stageName: string, seen = new Set<string>()): Promise<{ fs: Fs; stage: Stage } | null> {
  const key = `${target}/${stageName}`;
  if (seen.has(key)) return null;
  seen.add(key);
  const stage = (await stagesOf(target))?.find((s) => s.name === stageName);
  if (!stage) return null;
  const fs: Fs = { files: new Map(), opaque: [] };
  const internal = (ref: string) => {
    if (!ref.startsWith(`${cx.project}-`)) return null;
    const st = ref.slice(cx.project.length + 1);
    return { target: st.replace(/(_bayt)?(_srcs|_ctxs|_bayt)?$/, ""), stage: st };
  };
  const parent = internal(stage.from);
  const sub = parent ? await stageFs(cx, parent.target, parent.stage, seen) : null;
  if (sub) { for (const [k, v] of sub.fs.files) fs.files.set(k, v); fs.opaque.push(...sub.fs.opaque); }
  else if (!emptyBase.test(stage.from)) {
    const known = builtElsewhere.test(stage.from) || parent !== null;
    fs.opaque.push({ prefix: "/", image: stage.from, known, why: known ? "built outside this app: its files are not in the checkout" : "an image this check does not know how to read" });
  }
  let wd = "/";
  for (const { op, args } of stage.instrs) {
    if (op === "WORKDIR") { wd = here(wd, args.trim()); continue; }
    if (op !== "COPY" && op !== "ADD") continue;
    const words = args.split(/\s+/).filter(Boolean);
    const flags = words.filter((w) => w.startsWith("--"));
    const rest = words.filter((w) => !w.startsWith("--"));
    const dest = rest.at(-1) ?? "";
    const srcs = rest.slice(0, -1);
    const from = flags.find((f) => f.startsWith("--from="))?.slice(7);
    const parents = flags.includes("--parents");
    const excludes = flags.filter((f) => f.startsWith("--exclude=")).map((f) => f.slice(10));
    const dir = dest.endsWith("/") || srcs.length > 1 || srcs.some((s) => /[*?[]/.test(s));
    const at = here(wd, dest);
    if (srcs.some((s) => s.startsWith("<<"))) { // a heredoc: a file written inline
      fs.files.set(dest.endsWith("/") ? `${at}/${srcs[0].replace(/^<<-?["']?|["']$/g, "")}` : at, null);
      continue;
    }
    if (from !== undefined) {
      const other = internal(from);
      const osub = other ? await stageFs(cx, other.target, other.stage, new Set(seen)) : null;
      if (osub && !osub.fs.opaque.length) {
        for (const s of srcs) for (const [p, v] of osub.fs.files) {
          if (!covers([s.replace(/^\//, "")], p.slice(1))) continue;
          const rel = /[*?[]/.test(s) || s.endsWith("/") || p === s ? p.split("/").pop()! : p.slice(s.length + 1);
          fs.files.set(dir ? `${at}/${rel}` : at, v);
        }
      } else for (const s of srcs) fs.opaque.push({ prefix: here(at, parents ? literalPrefix(s).replace(/^\//, "") : at === "/" ? literalPrefix(s).split("/").pop()! : ""), image: from, known: !osub && builtElsewhere.test(from) || osub !== null, why: osub ? "copied from a stage that is itself built elsewhere" : "built outside this app: its files are not in the checkout" });
      continue;
    }
    for (const s of srcs) {
      const hits = expand(s, cx.tree);
      for (const { f, rel, generated } of hits) {
        if (cx.ignore(f) || excludes.some((e) => covers([e], f))) continue;
        const into = parents ? `${at}/${f}` : dir ? `${at}/${rel}` : at;
        fs.files.set(here("/", into), generated ? `generated:${f}` : f);
      }
    }
  }
  return { fs, stage };
}

type Root = { path: string; config: string | null | "none"; typed: boolean };
const codeWord = /^[\w@./-]+\.(ts|js|mjs|mts|tsx|jsx)$/;

// Every script a stage starts (its own ENTRYPOINT or CMD) or caches (RUN deno cache|run|check|eval), as container paths.
function rootsOf(stage: Stage): { roots: Root[]; startsScript: boolean; startup: string } {
  const roots: Root[] = [];
  let wd = "/", startsScript = false, startup = "";
  for (const { op, args } of stage.instrs) {
    if (op === "WORKDIR") { wd = here(wd, args.trim()); continue; }
    const start = op === "ENTRYPOINT" || op === "CMD";
    if (!start && !(op === "RUN" && /\bdeno\s+(cache|run|check|test|serve|eval|install)\b/.test(args))) continue;
    let words: string[];
    try { words = start && args.trim().startsWith("[") ? (JSON.parse(args) as string[]).flatMap((a) => a.split(/[\s"'`;&|()]+/)) : args.split(/[\s"'`;&|()]+/); } catch { words = args.split(/[\s"'`;&|()]+/); }
    words = words.filter(Boolean);
    if (start) startup = words.join(" ").slice(0, 80);
    const cfgAt = words.findIndex((w) => w === "--config" || w === "--import-map");
    const config = words.includes("--no-config") ? "none" : cfgAt >= 0 ? here(wd, words[cfgAt + 1] ?? "") : words.find((w) => /^--(config|import-map)=/.test(w))?.replace(/^[^=]+=/, "") ?? null;
    const found = words.filter((w) => codeWord.test(w)).map((w) => here(wd, w));
    if (op === "RUN" && /\bdeno\s+eval\b/.test(args)) for (const m of args.matchAll(/\b(?:from|import)\s*\(?\s*["'](\.{0,2}\/[^"']+)["']/g)) found.push(here(wd, m[1]));
    // deno check, cache --check and run --check read the types too: a type-only import is then a file the image needs.
    const typed = /\bdeno\s+check\b/.test(args) || words.some((w) => w === "--check" || w.startsWith("--check="));
    for (const path of found) roots.push({ path, config: config === null ? null : config === "none" ? "none" : here(wd, config), typed });
    if (start && found.length) startsScript = true;
  }
  return { roots, startsScript, startup };
}

export async function serviceImages(): Promise<{ bad: string[]; limits: string[] }> {
  const bad: string[] = [], limits: string[] = [];
  if (await exists(".bayt") !== "dir") return { bad, limits };
  const project: string = (await baytGraph()).name ?? "";
  const tree = await walk("");
  const rules = (await text(".dockerignore") ?? "").split("\n").map((l) => l.trim()).filter((l) => l && !l.startsWith("#"));
  const ignore = (f: string) => rules.reduce((hit, r) => r.startsWith("!") ? (covers([r.slice(1)], f) ? false : hit) : (covers([r], f) ? true : hit), false);
  const cx: Ctx = { project, tree, ignore };
  const targets = [...Deno.readDirSync(`${app}/.bayt`)].map((e) => e.name.match(/^Dockerfile\.(.+)$/)?.[1]).filter((n): n is string => !!n).sort(byteOrder);
  for (const name of targets) {
    const built = await stageFs(cx, name, name);
    if (!built) continue;
    const { fs, stage } = built;
    if (!stage.instrs.some((i) => i.op === "ENTRYPOINT" || i.op === "CMD")) continue; // not a service
    const { roots, startsScript, startup } = rootsOf(stage);
    const base = fs.opaque.find((o) => o.prefix === "/");
    if (!startsScript) {
      limits.push(`limit: ${name}: starts \`${startup}\`, not a script this check reads${base ? ` (image ${base.image}: ${base.why})` : ""}`);
      continue;
    }
    const sourceOf = (c: string) => fs.files.get(c);
    const unreadable = (c: string) => fs.opaque.find((o) => c === o.prefix || o.prefix === "/" || c.startsWith(o.prefix.replace(/\/$/, "") + "/"));
    const seen = new Set<string>();
    const remote = new Set<string>();
    const note = (o: Opaque, c: string, what: string) => {
      if (o.known) limits.push(`limit: ${name}: ${what} ${c} is in image ${o.image} (${o.why}); its imports are not checked`);
      else bad.push(`${name}: ${what} ${c} is in image ${o.image}, ${o.why}: teach tests/lint.ts to read it, or build it from the app's own files`);
    };
    for (const root of roots) {
      const queue: { c: string; by: string | null; byC: string | null; spec: string | null; read?: boolean }[] = [{ c: root.path, by: null, byC: null, spec: null }];
      while (queue.length) {
        const { c, by, byC, spec, read } = queue.pop()!;
        if (seen.has(`${c} ${root.typed}`)) continue;
        seen.add(`${c} ${root.typed}`);
        const src = sourceOf(c);
        if (src === undefined) {
          const o = unreadable(c);
          if (o) { note(o, c, by ? "import" : "entrypoint"); continue; }
          if (read && [...fs.files.keys()].some((k) => k.startsWith(`${c}/`))) continue; // a folder the image holds files of
          const want = by && spec?.startsWith(".") ? norm(`${dirOf(by)}/${spec}`) : null; // the file in the checkout
          const elsewhere = want ? [...fs.files].filter(([, s]) => s === want).map(([k]) => k) : [];
          bad.push(`${name}: ${by ? `${by} ${read ? "reads" : "imports"} ${spec}: ${want ?? c}` : `its entrypoint ${c}`} is not in the image${want ? ` (${c})` : ""}${elsewhere.length ? `; the image holds it only at ${elsewhere.join(", ")}, not where ${byC} runs` : ""}`);
          continue;
        }
        if (src === null || src.startsWith("generated:") || !code.test(c)) {
          if (src === null || src.startsWith("generated:")) limits.push(`limit: ${name}: ${c} is ${src === null ? "written inline" : `generated (${src.slice(10)} is not in the checkout)`}; its imports are not checked`);
          continue;
        }
        const body = await text(src);
        if (body === null) continue;
        const { lits, computed } = scan(body);
        for (const ln of computed) limits.push(`limit: ${name}: ${src}:${ln} imports a computed path; not followed`);
        const cfg = await importMap(fs, c, root.config);
        for (const [lit, imported, rel, types] of lits) {
          if (!imported && !rel) continue;
          if (types && !root.typed) continue;
          if (!imported && !(lit.startsWith("./") || lit.startsWith("../"))) continue;
          let target: string;
          if (/^(npm|jsr|https?|data|file):/.test(lit)) { remote.add(lit.split(":")[0] + ":"); continue; }
          if (lit.startsWith("node:")) continue;
          if (lit.startsWith("./") || lit.startsWith("../")) target = "/" + (norm(`${dirOf(c)}/${lit}`) ?? "");
          else if (lit.startsWith("/")) target = lit;
          else {
            const mapped = cfg === "unreadable" ? "unreadable" : cfg === null ? null : mapBare(cfg, lit);
            if (mapped === "unreadable") { limits.push(`limit: ${name}: ${src} imports bare "${lit}", resolved by a deno.json this check cannot read`); continue; }
            if (mapped === null) { bad.push(`${name}: ${src} imports "${lit}", a bare name no import map in the image resolves (deno fails at start)`); continue; }
            if (/^(npm|jsr|https?):/.test(mapped)) { remote.add(mapped.split(":")[0] + ":"); continue; }
            target = mapped.startsWith("/") ? mapped : "/" + (norm(`${dirOf((cfg as { at: string }).at.slice(1))}/${mapped}`) ?? "");
          }
          queue.push({ c: target, by: src, byC: c, spec: lit, read: !imported });
        }
      }
    }
    if (remote.size) limits.push(`limit: ${name}: ${[...remote].sort().join(", ")} imports are fetched, not copied: not checked`);
  }
  return { bad: [...new Set(bad)], limits: [...new Set(limits)] };
}

// The imports of the deno.json a command reads: named by --config, else the nearest deno.json[c] above the script
// that the image holds, none with --no-config.
async function importMap(fs: Fs, script: string, config: string | null): Promise<{ at: string; imports: Record<string, string> } | "unreadable" | null> {
  let at: string | null = null;
  if (config === "none") return null;
  if (config) at = config;
  else for (let d = dirOf(script.slice(1)); ; d = dirOf(d)) {
    const hit = ["deno.json", "deno.jsonc"].map((n) => `/${d ? d + "/" : ""}${n}`).find((p) => fs.files.has(p));
    if (hit) { at = hit; break; }
    if (!d) break;
  }
  if (!at) return null;
  const src = fs.files.get(at);
  if (!src) return "unreadable";
  try {
    const j = JSON.parse((await text(src))!.replace(/^\s*\/\/.*$/gm, ""));
    return { at, imports: j.imports ?? {} };
  } catch { return "unreadable"; }
}
const mapBare = (m: { imports: Record<string, string> }, lit: string): string | null => {
  if (lit in m.imports) return m.imports[lit];
  const key = Object.keys(m.imports).filter((k) => k.endsWith("/") && lit.startsWith(k)).sort((a, b) => b.length - a.length)[0];
  return key ? m.imports[key] + lit.slice(key.length) : null;
};

// ---- schema --------------------------------------------------------------------------------

const byteOrder = (a: string, b: string) => (a < b ? -1 : a > b ? 1 : 0);

// The sorted migration names of a generated .bayt/Dockerfile.migrate.
export function names(dockerfile: string): string[] {
  return [...new Set([...dockerfile.matchAll(/\/pgroll\/([^\s/]+)\.json/g)].map((m) => m[1]))].sort(byteOrder);
}

// The source file of each pgroll migration a generated .bayt/Dockerfile.migrate copies from the tree, by name.
export function sources(dockerfile: string): Map<string, string> {
  return new Map([...dockerfile.matchAll(/^COPY\s+(?!<<)(\S+)\s+\/pgroll\/([^\s/]+)\.json\s*$/gm)].map((m) => [m[2], m[1]]));
}

// The body of each pgroll migration a Dockerfile.migrate carries inline (COPY <<'TAG' /pgroll/<name>.json ... TAG), by name:
// how a release's image holds them (the live release's, a34150a5).
export function inline(dockerfile: string): Map<string, string> {
  return new Map([...dockerfile.matchAll(/^COPY\s+<<-?['"]?(\w+)['"]?\s+\/pgroll\/([^\s/]+)\.json[ \t]*\n([\s\S]*?)\n\1[ \t]*$/gm)].map((m) => [m[2], m[3]]));
}

// A migration's JSON as data, so a key's order or a space is no edit (a body that is not JSON stays as it is).
const sorted = (v: unknown): unknown =>
  Array.isArray(v) ? v.map(sorted) : v && typeof v === "object" ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, sorted((v as Record<string, unknown>)[k])])) : v;
export const canonical = (body: string): string => {
  try {
    return JSON.stringify(sorted(JSON.parse(body)));
  } catch {
    return body;
  }
};

// The names `released` held that `current` holds with other bytes: an applied migration edited.
export function edited(released: Map<string, string>, current: Map<string, string>): string[] {
  return [...released.keys()].filter((n) => current.has(n) && canonical(current.get(n)!) !== canonical(released.get(n)!)).sort(byteOrder);
}

// The names in `current`, new since `released`, that do not sort after the last of `released`.
export function outOfOrder(released: string[], current: string[]): string[] {
  if (!released.length) return [];
  const last = released.reduce((a, b) => (a > b ? a : b));
  return current.filter((n) => !released.includes(n) && !(n > last)).sort(byteOrder);
}

// The row-returning functions a SQL text creates without an earlier DROP FUNCTION IF EXISTS.
export function undropped(sql: string): string[] {
  const body = sql.replace(/--[^\n]*/g, "");
  const id = '(?:"[^"]+"|[A-Za-z_][\\w$]*)';
  const name = `(${id}(?:\\s*\\.\\s*${id})?)`;
  const norm = (x: string) => x.replace(/"/g, "").replace(/\s+/g, "").toLowerCase();
  const drops = [...body.matchAll(new RegExp(`\\bDROP\\s+FUNCTION\\s+IF\\s+EXISTS\\s+${name}`, "gi"))].map((m) => ({ at: m.index!, name: norm(m[1]) }));
  const out: string[] = [];
  for (const m of body.matchAll(new RegExp(`\\bCREATE\\s+(?:OR\\s+REPLACE\\s+)?FUNCTION\\s+${name}\\s*\\(`, "gi"))) {
    const start = m.index! + m[0].length;
    let depth = 1, i = start;
    while (i < body.length && depth) { depth += body[i] === "(" ? 1 : body[i] === ")" ? -1 : 0; i++; }
    const params = body.slice(start, i - 1);
    const rest = body.slice(i, i + 200);
    const rows = /^\s*RETURNS\s+(?:TABLE\b|SETOF\s+record\b)/i.test(rest) || /(?:^|,)\s*(?:OUT|INOUT)\s/i.test(params);
    const n = norm(m[1]);
    if (rows && !drops.some((d) => d.name === n && d.at < m.index!) && !out.includes(n)) out.push(n);
  }
  return out;
}

// The pgroll names a commit held, or null when git cannot show it.
const namesAt = async (commit: string): Promise<string[] | null> => {
  const prefix = (await run("git", ["rev-parse", "--show-prefix"]))?.trim() ?? "";
  const old = await run("git", ["show", `${commit}:${prefix}.bayt/Dockerfile.migrate`]);
  return old === null ? null : names(old);
};

// The commits the release record says went live, oldest first, or [] where this Mac never released the app.
const liveCommits = async (): Promise<string[]> => {
  const release = (await run(Deno.env.get("CUE") ?? "cue", ["export", "--expression", "GCP.name", "--out", "text", "./release.cue"]))?.trim();
  if (!release) return [];
  let record: string;
  try {
    record = await Deno.readTextFile(`${Deno.env.get("HOME")}/.cache/pronto/releases/${release}.jsonl`);
  } catch {
    return [];
  }
  return record.split("\n").filter((l) => l.trim()).flatMap((l) => { try { return [JSON.parse(l)]; } catch { return []; } })
    .filter((r) => r.outcome === "live" && !r.preview && !r.dirty && /^[0-9a-f]{40}$/.test(r.commit ?? "")).map((r) => r.commit as string);
};

// The body of each pgroll migration a Dockerfile.migrate names, inline or read from the tree (commit null) or from `commit`,
// except the names in `skip` (already read: a `git show` each is spent only on a name not seen yet).
export const migrationBytes = async (dockerfile: string, commit: string | null, skip: ReadonlySet<string> = new Set()): Promise<Map<string, string>> => {
  const prefix = (await run("git", ["rev-parse", "--show-prefix"]))?.trim() ?? "";
  const out = new Map([...inline(dockerfile)].filter(([n]) => !skip.has(n)));
  for (const [n, src] of sources(dockerfile)) {
    if (skip.has(n)) continue;
    const body = commit === null ? await text(src) : await run("git", ["show", `${commit}:${prefix}${src}`]);
    if (body !== null) out.set(n, body);
  }
  return out;
};

export async function schemaProblems(): Promise<string[]> {
  const bad: string[] = [];
  for (const dir of await sqlFolders()) {
    const kind = await exists(dir);
    if (kind === null) continue;
    for (const f of (kind === "dir" ? await walk(dir) : [dir]).filter((f) => f.endsWith(".sql")).sort()) {
      const u = undropped(await text(f) ?? "");
      if (u.length) bad.push(`${f}: ${u.join(", ")} returns rows and is created without a DROP FUNCTION IF EXISTS before it`);
    }
  }
  const migrate = await text(".bayt/Dockerfile.migrate");
  const current = migrate === null ? [] : names(migrate);
  if (current.length) {
    const lives = await liveCommits();
    const live = lives.length ? lives[lives.length - 1] : null;
    const against: [string, string][] = [];
    if (live) against.push([live, `the live release (${live.slice(0, 12)})`]);
    if (await run("git", ["rev-parse", "--verify", "--quiet", "origin/main"]) !== null) against.push(["origin/main", "origin/main"]);
    for (const [commit, what] of against) {
      const released = await namesAt(commit);
      if (released === null) continue;
      for (const n of outOfOrder(released, current)) bad.push(`.bayt/Dockerfile.migrate: ${n} sorts before ${released[released.length - 1]}, the last of ${what} (LC_ALL=C): migrate.sh refuses it`);
    }
    // What each migration was when it was first applied: its body in the oldest live release that carried it (a later
    // release's copy of it was never applied, pgroll skips the name). The tree must hold that.
    const prefix = (await run("git", ["rev-parse", "--show-prefix"]))?.trim() ?? "";
    const applied = new Map<string, string>(), first = new Map<string, string>();
    for (const commit of lives) {
      const old = await run("git", ["show", `${commit}:${prefix}.bayt/Dockerfile.migrate`]);
      if (old === null) continue;
      for (const [n, body] of await migrationBytes(old, commit, new Set(applied.keys()))) { applied.set(n, body); first.set(n, commit); }
    }
    const now = await migrationBytes(migrate!, null);
    for (const n of edited(applied, now)) bad.push(`pgroll/${n}.json: applied by the live release ${first.get(n)!.slice(0, 12)} and held with other bytes since: pgroll skips an applied name, so production never gets the change (put it in a new migration, and the file as it was)`);
  }
  return bad;
}

// ---- run -----------------------------------------------------------------------------------

export const ARG_CEILING = 65536;

export type ArgSize = { file: string; line: number; instruction: string; bytes: number; command: string };

const utf8 = new TextEncoder();
const byteLength = (s: string) => utf8.encode(s).length;
const skippable = (l: string) => /^\s*(#.*)?$/.test(l);

// The largest argument of every RUN, CMD, ENTRYPOINT and HEALTHCHECK CMD of a Dockerfile's text, as
// BuildKit reads it: the `# escape=` directive (default `\`) joins a line to the next, comment lines
// inside a joined instruction are dropped, a shell form is one string, an exec form (a JSON array) is
// as large as its largest element, a heredoc (`<<EOF`) of COPY or ADD is a file, not an argument, and so is a standalone `RUN <<WORD` whose body starts with `#!`
// (BuildKit runs it as a script); any other RUN heredoc goes to `sh -c`, so its command and body count.
// A heredoc's delimiter as BuildKit reads it: any word without whitespace or shell operators, optionally quoted, after `<<` or `<<-`.
const HEREDOC = String.raw`<<(-?)\s*(?:"([^"]+)"|'([^']+)'|([^\s"'<>|&;()]+))`;
export function argSizes(dockerfile: string, file = "Dockerfile"): ArgSize[] {
  const lines = dockerfile.split(/\r?\n/);
  let esc = "\\";
  for (const l of lines) {
    const d = l.match(/^\s*#\s*([A-Za-z]+)\s*=\s*(\S+)\s*$/);
    if (!d) break; // parser directives are only the comments before the first instruction
    if (d[1].toLowerCase() === "escape") esc = d[2];
  }
  const out: ArgSize[] = [];
  for (let i = 0; i < lines.length; i++) {
    if (skippable(lines[i])) continue;
    const start = i + 1;
    let text = lines[i];
    while (text.trimEnd().endsWith(esc) && i + 1 < lines.length) {
      text = text.trimEnd().slice(0, -esc.length);
      i++;
      while (i + 1 < lines.length && skippable(lines[i])) i++;
      if (!skippable(lines[i])) text += lines[i];
    }
    // Heredocs: each `<<WORD` (a word of its own, not `<<<` or a shift) reads its body up to a line that
    // is WORD; with no such line the instruction ends where it did.
    const end = i;
    const heredocs: { word: string; body: string }[] = [];
    for (const h of text.matchAll(new RegExp(String.raw`(?:^|\s)` + HEREDOC, "g"))) {
      const word = h[2] ?? h[3] ?? h[4];
      const body: string[] = [];
      let found = false;
      while (i + 1 < lines.length && !found) {
        i++;
        if ((h[1] ? lines[i].replace(/^\t+/, "") : lines[i]) === word) found = true;
        else body.push(h[1] ? lines[i].replace(/^\t+/, "") : lines[i]);
      }
      if (!found) { i = end; break; }
      heredocs.push({ word, body: body.map((l) => l + "\n").join("") });
    }
    const m = text.match(/^\s*(RUN|CMD|ENTRYPOINT|HEALTHCHECK)\b\s*([\s\S]*)$/i);
    if (!m) continue;
    const instruction = m[1].toUpperCase();
    let rest = m[2].trim();
    if (instruction === "HEALTHCHECK") {
      rest = rest.replace(/^(?:--\S+\s+)*/, "");
      if (!/^CMD\b/i.test(rest)) continue; // NONE has no command
      rest = rest.slice(3).trim();
    } else if (instruction === "RUN") {
      rest = rest.replace(/^(?:--[a-z-]+(?:=\S+)?\s+)*/, "");
    }
    let bytes = byteLength(rest);
    if (instruction === "RUN") {
      const alone = new RegExp(`^${HEREDOC}$`).test(rest);
      if (heredocs.length) {
        // A standalone `RUN <<EOF` is a script file when its body starts with `#!`, else the body is the command; an inline
        // shell command (`RUN cat <<EOF > /f`) is one argument: the command with every body and word, whatever a body starts with.
        if (alone) { if (!heredocs[0].body.startsWith("#!")) bytes = Math.max(bytes, byteLength(heredocs[0].body)); }
        else bytes = Math.max(bytes, byteLength(rest + "\n" + heredocs.map((h) => h.body + h.word).join("\n")));
      }
    }
    if (rest.startsWith("[")) {
      try {
        const arr = JSON.parse(rest);
        if (Array.isArray(arr) && arr.every((x) => typeof x === "string")) bytes = Math.max(0, ...arr.map(byteLength));
      } catch { /* not JSON: a shell form that starts with [ */ }
    }
    out.push({ file, line: start, instruction, bytes, command: rest });
  }
  return out;
}

// The folders (four levels at most) a long instruction's `install -D` destinations sit in, with the bytes
// of the statements installing into each, largest first: where a served image's weight is.
export function heaviest(command: string, top = 3): [string, number][] {
  const by = new Map<string, number>();
  for (const stmt of command.split(/;\s*/)) {
    const d = stmt.match(/install\s+-D\b.*'([^']+)'\s*$/);
    if (!d) continue;
    const dirs = d[1].replace(/^\/served\//, "").split("/").slice(0, -1).slice(0, 4);
    const dir = dirs.length ? dirs.join("/") + "/" : "(root)";
    by.set(dir, (by.get(dir) ?? 0) + byteLength(stmt) + 2);
  }
  return [...by].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1)).slice(0, top);
}

// The ceiling a check passes (`run [bytes]`): digits only, above 0 and under what Linux passes in one string
// (131,072 B, MAX_ARG_STRLEN, which counts the NUL, so at most 131,071 B of command); null for anything else.
export function parseCeiling(arg: string | undefined): number | null {
  if (arg === undefined) return ARG_CEILING;
  if (!/^\d+$/.test(arg)) return null;
  const n = Number(arg);
  return n > 0 && n < 131072 ? n : null;
}

// The app's Dockerfiles: .bayt/Dockerfile.* and any Dockerfile* beside program.cue (a symlink counts).
const dockerfiles = async (root: string): Promise<string[]> => {
  const files: string[] = [];
  for (const dir of ["", ".bayt"]) {
    try {
      for await (const e of Deno.readDir(dir ? `${root}/${dir}` : root)) {
        if ((e.isFile || e.isSymlink) && /^Dockerfile/.test(e.name)) files.push(dir ? `${dir}/${e.name}` : e.name);
      }
    } catch (err) {
      if (!(err instanceof Deno.errors.NotFound)) throw err;
    }
  }
  return files.sort();
};

// Every instruction of the app's Dockerfiles whose largest argument is over `ceiling` bytes, worded for the
// gate (file, line, size, and the folders that weigh most); a Dockerfile that cannot be read is a problem too.
export async function runArgProblems(ceiling = ARG_CEILING, root = app): Promise<string[]> {
  const bad: string[] = [];
  for (const f of await dockerfiles(root)) {
    let df: string;
    try {
      df = await Deno.readTextFile(`${root}/${f}`);
    } catch (err) {
      bad.push(`${f}: cannot be read (${(err as Error).message})`);
      continue;
    }
    for (const a of argSizes(df, f)) {
      if (a.bytes <= ceiling) continue;
      const heavy = heaviest(a.command).map(([d, n]) => `${d} ${n}`);
      bad.push(`${a.file}:${a.line} ${a.instruction} ${a.bytes} B > ceiling ${ceiling} B${heavy.length ? `  (heaviest: ${heavy.join(", ")})` : ""}`);
    }
  }
  return bad;
}

// The tracked files that are hand-written tests: *.test.ts and *.test.js, outside node_modules/ and vendor/.
export const handTests = (files: string[]): string[] =>
  files.filter((f) => /\.test\.(ts|js)$/.test(f) && !f.split("/").some((d) => d === "node_modules" || d === "vendor")).sort();

export async function testsProblems(): Promise<string[]> {
  const tracked = (await run("git", ["ls-files", "-z", "--", "."]) ?? "").split("\0").filter(Boolean);
  return handTests(tracked).map((f) => `${f}: a hand-written test`);
}

if (import.meta.main) {
  const which = Deno.args[0];
  const fix: Record<string, string> = {
    generated: "A generated file differs from what is staged: change its source (program.cue, cue.mod, ...), run ./saytw generate, and `git add` the result. A hand edit to a generated file is overwritten by generate. A pronto_derive*.cue or .pronto-derive*/ is what a killed generate left (it can set \`_deriving: true\` and switch the spec off): \`git rm -r --cached\` it, delete it, run generate again. A shared copy (tests/slot.ts, ...) that differs: copy apps/brawl-chess's over it, in every app.",
    schema: "Put DROP FUNCTION IF EXISTS <name>(<argument types>) before the CREATE of a function that returns rows (its GRANTs after the CREATE stand), and name a new pgroll migration to sort after the last one released (AGENTS.md, #619, #624).",
    run: "One argument of a Dockerfile instruction is over the app's ceiling (Linux takes at most 131,071 B in one argv string, MAX_ARG_STRLEN counting the NUL, and a shell-form RUN is one): split the instruction (for a served image: fewer served files, or pack them), or, with the reason in a comment beside it, raise the number its guard-run check passes (`tests/lint.ts run <bytes>`, default 65536, under 131072).",
    tests: "Tests are data: write the case in tests/unit/*.cue (held to tests/unit/schema.cue, its calls in tests/unit/registry.js) or the scenario in tests/scenarios/*.cue, and delete the *.test.ts / *.test.js file.",
    service: "Add the file to the service image's own copy in program.cue (the `{srcs: [...], dst: \"/app/...\"}` entry for that image), so it lands at the path the message gives, then run ./saytw generate. A file only in the target's `srcs: globs` is copied to /monorepo for the build's hash, not where the entrypoint runs; an image the message says is unreadable needs tests/lint.ts taught to read it.",
    image: "Add the file to the check's srcs in program.cue (build: checks: \"<name>\": srcs: [...]), then run ./saytw generate: the image the rc runs holds only what its Dockerfile copies.",
  };
  let svc: { bad: string[]; limits: string[] } = { bad: [], limits: [] };
  let drv: string[] = [];
  const ceiling = which === "run" ? parseCeiling(Deno.args[1]) : 0;
  const bad = ceiling === null ? null : which === "generated" ? [...await generated(), ...await sharedDiffers()] : which === "image" ? [...(drv = await missingFromImages()), ...(svc = await serviceImages()).bad] : which === "schema" ? await schemaProblems() : which === "run" ? await runArgProblems(ceiling) : which === "tests" ? await testsProblems() : null;
  if (bad === null) { console.error("usage: tests/lint.ts generated|image|schema|run|tests [ceiling: whole bytes, 1 to 131071, default 65536]"); Deno.exit(2); }
  if (bad.length) {
    console.error(`lint ${which}: ${bad.length} problem(s)`);
    for (const b of bad) console.error(`  ${b}`);
    if (which === "generated") {
      // Show what differs, so a round names its cause (mise.lock: setup's `mise install` rewrites the
      // lock in the form mise writes, so a pasted or hand-made entry differs from it).
      for (const b of bad) {
        const path = b.split("  (")[0];
        const stat = await run("git", ["diff", "--stat", "--", path]);
        const diff = await run("git", ["diff", "--unified=1", "--", path]);
        if (stat) console.error(stat.trimEnd());
        if (diff) console.error(diff.split("\n").slice(0, 40).join("\n"));
      }
    }
    for (const l of svc.limits) console.error(l);
    if (which === "image") {
      if (drv.length) console.error(fix.image);
      if (svc.bad.length) console.error(fix.service);
    } else console.error(fix[which]);
    Deno.exit(1);
  }
  console.log(`lint ${which}: ok`);
  for (const l of svc.limits) console.log(l);
}
