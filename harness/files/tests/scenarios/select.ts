// Which scenarios the runner (tests/scenarios.ts) runs: the ones whose inputs are not as at their
// last green run on this machine. The rest are reported cached and not run. Every app's copy of
// this file is the same.
//
// It selects only in the local gate (integrate@local with INTEGRATE_LOCAL_DRIVERS=all, on a
// localhost door): a stack that integrate@local brought up from the tree's files, so the tree on
// disk is what the scenarios saw. A runner pointed by hand at a stack someone started earlier or a
// release's preview runs every scenario; a rehearsal's (SCENARIOS_REUSE=1) runs those with no green record on this exact tree. SCENARIOS_ALL=1 runs every one there too
// (and records the green ones, which the diff below then trusts).
//
// 1. Cached on the exact tree. A scenario's inputs are its own exported steps and the whole app's
// tree: every file git lists (tracked or new, not ignored: what the gate's ledger keys) but the
// scratch (.omc, .claude), the unit cases (tests/unit*) and the other scenarios' files
// (tests/scenarios/*.cue; what a scenario reads from them reaches it through its export). The
// runner's helpers beside them (tests/scenarios/*.ts, such as brawl-chess's early.ts) are inputs of
// every scenario, and so is what the scenarios' CUE holds beside the scenarios (its export less `scenarios`:
// a stand-in's image, PRONTO-184). Beside the tree: this file, the runner, the schema, SLOW, the tool pins of the app
// and of the directories above it, and Deno's version. So the gate's ledger (pronto's
// local-gate-key.nu, which stamps a tree on which every driver passed) keeps its meaning: a cached
// scenario passed on a tree of the same files.
//
// 2. Not touched by the diff. A scenario not cached on the exact tree is still skipped when it has a
// record and the change of the tree against `git merge-base origin/main HEAD` (committed, staged,
// unstaged and new files) touches nothing it exercised. Its record keeps the hash of its steps, the
// environment's (Deno, SLOW, the runner, helpers, schema, pins) and what its green run observed:
// the requests its pages and http steps made, and a hash of the body of each static asset a page
// loaded. A changed file (relative to the app) is
//   - nothing, when it is documentation (*.md, journal/), a unit case, a runner of something else
//     (premium, the rehearsals, slots) or another scenario's CUE (its steps' hash is compared);
//   - everything, when it is the runner, a helper, the schema, SLOW, a pin or a fixture;
//   - a client source, when it is under a directory the app declares (`client`, a list of path globs, `dir/*`
//     prefixes whose effect on a scenario is only through the static assets it loads): the scenarios
//     that loaded such an asset run when the live stack serves it with other bytes than recorded,
//     and one that recorded none runs;
//   - derived, when it is under a prefix the app declares (`derived`: a source whose only effect on a
//     scenario is a generated file that is in the diff too, and judged there: Bonk Chess's hatch-src/src,
//     which `generate` builds into shell/hatches/);
//   - SQL (`*.sql`), judged by what the scenario's requests touched: `/crud/<table>` and `/crud/rpc/<fn>`
//     name a table and a function, and the file matters to the scenario when it mentions one of those or one
//     defined by a file that does, to a fixpoint (a trigger, a function another calls). A scenario that
//     read a shape naming no table or whose file cannot be read runs on any SQL change;
//   - the scenarios' that recorded a request naming it (its path, or its file name);
//   - nothing, when it is outside the app and in a sibling app (`../<other>/…`, one level up: apps/<other>/…
//     from the repository's top; outsideConcerns), which a stack of this app does not serve, like the
//     documentation above (release-cron's `concerns`: files outside the app concern no check);
//   - app CUE (outside tests/), when nothing reads it while the scenarios run (cueReaders): CUE reaches a stack only through the
//     files it generates, which are in the diff and judged above (the page's assets, the database's SQL), unless the stack's
//     process file runs or names `cue` (a check that starts after `launch` and that nothing waits for is no part of the stack: stackProcesses), or the code the gate runs (the runner and its helpers, tests/slot.ts, tests/gate/*.ts) names the file
//     (tests/scenarios.ts reads flags_spec.cue, gate/upgrade-from-released.ts evaluates release.cue), and, for a file the gate evaluates with cue, so do the files of
//     the packages it imports within the app (release.cue imports site/ and node/schema/: cueClosure), by folder, so a deleted file of such a package concerns too. cue.mod/module.cue always concerns.
//     Where that cannot be read, the CUE file is unattributable. The limit: this is evidence, not proof. A process or the gate's code that reads
//     app CUE at run time (a script that calls `cue` or opens a .cue file) must run `cue` in the process file or name the file in the code the gate
//     runs; one that builds the name at run time, or evaluates CUE inside a script the process file only starts, is not seen;
//   - otherwise unattributable, and every scenario runs. So is a file outside the app that is not
//     documentation or in a sibling app (a tool pin, the root's files, pronto/), a scenario with no record,
//     and a git that cannot say.
// 3. Before local reuse, compare the recorded assets, backend and SQL closure with the current
// stack. A clean diff against main can still differ from the last green run on this machine.
//
// A green run is recorded under ~/.cache/pronto/scenarios/<app>/<scenario>, once the run is over and
// the tree is still the one it started from; a scenario that fails loses its record.
import { createHash } from "node:crypto";
import { basename, dirname, join, relative } from "node:path";
import { reachOf, touchedNow } from "../unit/select.js";
import { scenarioInputs } from "../impact.js";

type Keyed = { id: string };
type Record_ = { key: string; at: string; steps: string; env: string; declared?: string; served: string[]; assets: Record<string, string>; backend: string; sql: string | null };
export const sha = (b: string | Uint8Array) => createHash("sha256").update(b).digest("hex");
const apart = [".git", "node_modules", ".task", "dist", ".certs", ".omc", ".claude", ".probe", ".DS_Store"];
const apartPrefix = ["tests/unit/", "tests/unit.ts"];
// History pronto keeps under .pronto/ (CI's lint rewrites it in the gate's checkout, so a diff would show it as
// changed): bookkeeping, no input of a scenario (lint.ts, bayt.json's `pronto-history`). A pattern, not a path:
// the scenarios do not read it.
const history = /^\.pronto\/(identity|proto-baseline)\.json$/;
const pins = ["mise.lock", ".mise.toml", "mise.toml"];
// What the diff ignores, beside the scratch: documentation, the unit cases, runners of other checks.
const inert = [/\.md$/, /^journal\//, /^tests\/unit(\/|\.ts$)/, /^tests\/(premium|rehearse|rehearse-cloud|gate-ledger|slot)\.ts$/, /^tests\/scenarios\/(?!schema)[^/]*\.cue$/];
// What every scenario depends on.
const everything = [/^tests\/slow\.ts$/, /^tests\/[^/]*\.ts$/, /^tests\/scenarios\//, /^tests\/fixtures\//, /(^|\/)(mise\.lock|\.?mise\.toml|deno\.jsonc?|deno\.lock|package\.json)$/];
// Audio is left out: a page may stop reading it early, so its body is not the file.
const staticAsset = /\.(js|mjs|css|html|json|wasm|svg|png|jpg|webp|ico|woff2?|glb|gltf)$/;


// Whether a changed file outside the app (`f` relative to it, `../…`) concerns a scenario: null when it
// concerns none, else why it does (fail open). None: documentation outside a sibling app, the repository's
// docs/ and .github/, and any file of a sibling app (its documentation too), `../<other>/<path>` with exactly one `../` and a directory that is not
// hidden (apps/<other>/… from the top), unless `reads` (the app's `outside`, regular expressions as strings)
// matches it: an app that reads its siblings (Studio's builder scans every apps/*) lists them. Anything else
// above the app (a tool pin, the root's files, `pronto/`, `../x` with no directory) concerns every scenario.
export function outsideConcerns(f: string, reads: string[] = []): string | null {
  if (!f.startsWith("../")) return null;
  const why = `${f.replace(/^(\.\.\/)+/, "")} is outside the app`;
  // A sibling app's file, its documentation too: what the app reads of it is the app's to say (Studio's builder reads
  // a sibling's brief.md, or its README.md, for the app card), so `reads` is asked before the documentation rule.
  if (/^\.\.\/[^/.][^/]*\/./.test(f)) return reads.some((r) => new RegExp(r).test(f)) ? why : null;
  if (/\.md$/.test(f) || /^\.\.\/\.\.\/(docs|\.github)\//.test(f) || /^\.\.\/\.\.\/AGENTS\.md$/.test(f)) return null;
  return why;
}

// The changed files that key the exact tree beside the app's own: those outside it that concern a scenario
// (outsideConcerns), `outside <file> <hash>` by content, hashed by `hash`.
export function outsideKeys(files: string[], hash: (f: string) => string, reads: string[] = []): string[] {
  return files.filter((f) => f.startsWith("../") && outsideConcerns(f, reads) !== null).sort().map((f) => `outside ${f} ${hash(f)}`);
}

// The sibling apps' files an app declares it reads (`more.outside`), every one there now, by its content: `declared
// <file> <blob>`, sorted, from `entries` ([path relative to the app, git's blob hash]). outsideKeys sees only the files
// that differ from main, so a sibling's brief.md moved on main left the app's key, and its green, unchanged
// (bsoneca/pronto#1555). Only a sibling app's files (`../<app>/…`), and none without a pattern.
export function declaredKeys(entries: [string, string][], reads: string[] = []): string[] {
  if (!reads.length) return [];
  const res = reads.map((r) => new RegExp(r));
  return entries.filter(([f]) => /^\.\.\/[^/.][^/]*\/./.test(f) && res.some((r) => r.test(f)))
    .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0)).map(([f, h]) => `declared ${f} ${h}`);
}

// Why a scenario whose diff against main concerns it not must run anyway: a sibling file the app reads (`declared`, the
// digest of declaredKeys) is not as it was at its last green run. An app that reads none records and compares nothing; an
// unreadable list (null) runs it.
export function siblingsMoved(recorded: string | undefined, now: string | null): string | null {
  if (now === null) return "the sibling files it reads cannot be listed";
  return (recorded ?? "") === now ? null : "a sibling file it reads changed since its last green run";
}

// The sibling apps' files beside the app (`../*/`) as HEAD holds them, with git's blob hash of each: [path relative to the
// app, blob]. HEAD, not the index: Studio's builder clones HEAD, so a staged sibling edit is not what a run tested, and
// recording its blob would make the commit that follows a cache hit. Null when git cannot say, which runs everything.
export function siblingFiles(root: string): [string, string][] | null {
  const top = git(root, "rev-parse", "--show-toplevel")?.trim();
  if (!top) return null;
  const parent = relative(Deno.realPathSync(top), dirname(Deno.realPathSync(root)));
  // An app at the repository's top has no siblings in it.
  if (parent.startsWith("..")) return [];
  const out = git(top, "ls-tree", "-r", "-z", "HEAD", "--", parent || ".");
  if (out === null) return null;
  const topReal = Deno.realPathSync(top), rootReal = Deno.realPathSync(root);
  return out.split("\0").filter(Boolean).map((l) => {
    const tab = l.indexOf("\t"); // a path may hold a tab itself (-z leaves it unquoted); before it: <mode> <type> <blob>
    return [relative(rootReal, join(topReal, l.slice(tab + 1))), l.slice(0, tab).split(" ")[2]] as [string, string];
  }).filter(([f]) => /^\.\.\/[^/.][^/]*\/./.test(f));
}

// A flag as OFREP answers it (flagd). Off is read from two answers only: a 404 whose JSON body names
// FLAG_NOT_FOUND (the node lacks the flag), and a 2xx whose reason is DISABLED or whose value is false. A
// boolean value is the flag's. Everything else (a 5xx, an HTML 404 from a broken /ofrep, a body that is no
// JSON, any other status) is a door that did not answer, and throws.
export function ofrepFlag(status: number, body: any): boolean {
  const json = body !== null && typeof body === "object";
  if (json && status === 404 && body.errorCode === "FLAG_NOT_FOUND") return false;
  if (json && status >= 200 && status < 300) {
    if (body.reason === "DISABLED") return false;
    if (typeof body.value === "boolean") return body.value;
  }
  throw new Error(`${status} ${JSON.stringify(body)}`);
}

// What a scenario's requests say it touched in the database: the tables and functions its `/crud/…`
// requests name (a table `/crud/<t>`, a function `/crud/rpc/<fn>`, a shape's `?table=`), lowercased; `wild` when it
// read shapes and none named a table.
export function touched(served: string[]): { names: string[]; wild: boolean } {
  const names = new Set<string>();
  let shapeNamed = false, shapeBare = false;
  for (const r of served) {
    const full = r.slice(r.indexOf(" ") + 1), path = full.split("?")[0];
    if (path.startsWith("/electric/")) {
      // A shape names its table on the request that starts it (`?table=public.chess_match_seat`, recorded by the
      // runner); the ones that follow it (`handle=`, `offset=`) name none and continue that shape.
      const t = full.match(/[?&]table=([^&]+)/)?.[1];
      if (t) {
        try { names.add(decodeURIComponent(t).replace(/"/g, "").split(".").pop()!.toLowerCase()); }
        catch { return { names: [], wild: true }; }
        shapeNamed = true;
      } else shapeBare = true;
    }
    const m = path.match(/^\/crud\/(?:rpc\/)?([A-Za-z0-9_]+)/);
    if (m) names.add(m[1].toLowerCase());
  }
  // Shapes read, and none of them said which table: any.
  return { names: [...names].sort(), wild: shapeBare && !shapeNamed };
}
const words = (text: string) => new Set(text.toLowerCase().match(/[a-z_][a-z0-9_]*/g) ?? []);
// The names a SQL file defines (a function, table, view, type, or a table it alters or attaches a
// trigger, policy or index to), schema left off.
const defined = (text: string) => {
  const out = new Set<string>();
  for (const m of text.matchAll(/\b(?:create(?:\s+or\s+replace)?|alter|drop)\s+(?:temp(?:orary)?\s+|unlogged\s+|materialized\s+|recursive\s+)*(?:function|procedure|table|view|type|domain|trigger|policy|index|sequence)\s+(?:if\s+(?:not\s+)?exists\s+)?("?[\w.]+"?)(?:[^;]*?\bon\s+("?[\w.]+"?))?/gi)) {
    for (const n of [m[1], m[2]]) if (n) out.add(n.replace(/"/g, "").split(".").pop()!.toLowerCase());
  }
  return out;
};
// The SQL files (path → text) that matter to a scenario that touched `names`: those mentioning one, and
// then those mentioning a name the hot ones define or mention, until no more join. `wild` makes every file matter.
export function hotSql(files: Record<string, string>, names: string[], wild: boolean): string[] {
  if (wild) return Object.keys(files).sort();
  const hot = new Set<string>(), seen = new Set(names);
  const toks = Object.fromEntries(Object.entries(files).map(([f, t]) => [f, words(t)]));
  const everyDefined = new Set(Object.values(files).flatMap((t) => [...defined(t)]));
  for (let grew = true; grew;) {
    grew = false;
    for (const [f, t] of Object.entries(toks)) {
      if (hot.has(f) || ![...seen].some((n) => t.has(n))) continue;
      hot.add(f); grew = true;
      // What it defines, and what it mentions that some file defines (a trigger's function, a call).
      for (const d of defined(files[f])) seen.add(d);
      for (const w of t) if (everyDefined.has(w)) seen.add(w);
    }
  }
  return [...hot].sort();
}

// The key of what the scenarios' export holds beside `scenarios` (PRONTO-184), its fields in order.
export function sharedKey(exported: Record<string, unknown>): string {
  const { scenarios: _, ...rest } = exported;
  return sha(JSON.stringify(rest, (_k, v) => v && typeof v === "object" && !Array.isArray(v) ? Object.fromEntries(Object.entries(v).sort(([a], [b]) => a < b ? -1 : 1)) : v));
}

// The rules of the diff for one changed file (`f`, relative to the app) against what a scenario recorded it requested (`served`):
// null when no scenario of that record is concerned; {client} when only a client source's bytes decide (a static asset the
// caller judges); a string, why it does concern it (fail open). The one rule `select` (against main) and `rehearsalPlan` (against
// a rehearsal's commit) both ask. `sql` reads the app's SQL files (null: they cannot be listed).
export type Concern = { reads?: string[]; live?: string[]; inert?: string[]; client?: string[]; derived?: string[]; sql: () => Record<string, string> | null; cue?: (f: string) => string | null };
export function fileConcern(f: string, served: string[], c: Concern): null | { client: string } | string {
  if (f.startsWith("../")) return outsideConcerns(f, c.reads);
  if ((c.live ?? []).some((r) => new RegExp(r).test(f))) return `${f} is run by the app while the scenario does`;
  if (inert.some((r) => r.test(f)) || (c.inert ?? []).some((r) => new RegExp(r).test(f))) return null;
  if (everything.some((r) => r.test(f))) return `${f} is the runner's, a helper, a fixture or a pin`;
  if ((c.client ?? []).some((x) => f.startsWith(x.replace(/\*$/, "")))) {
    // Judged by bytes only where the asset is one the runner records (audio is not).
    return staticAsset.test(f) ? { client: f } : `${f} is a client source whose bytes are not judged`;
  }
  if ((c.derived ?? []).some((d) => f.startsWith(d.replace(/\*$/, "")))) return null;
  const paths = served.map((x) => x.slice(x.indexOf(" ") + 1));
  if (f.endsWith(".sql")) {
    const sql = c.sql();
    const t = touched(served);
    if (!sql || !(f in sql)) return `${f} is SQL that cannot be read`;
    const hot = hotSql(sql, t.names, t.wild);
    if (hot.includes(f)) return `${f} mentions what it called in the database (${t.wild ? "a shape of any table" : t.names.filter((n) => words(sql[f]).has(n)).join(", ") || "a name another SQL file it reads defines"})`;
    return null;
  }
  const name = basename(f);
  if (paths.some((p) => p.split("?")[0].replace(/^\//, "") === f || f.endsWith("/" + p.split("?")[0].replace(/^\//, "")) || (name.includes(".") && basename(p.split("?")[0]) === name))) return `${f} is named by a request it made`;
  // App CUE nothing reads while the scenarios run (cueReaders): its effects are the generated files, judged on their own. Without the fact, it is unattributed.
  if (f.endsWith(".cue") && !f.startsWith("tests/") && c.cue) {
    const why = c.cue(f);
    return why === null ? null : `${f} is CUE, and ${why}`;
  }
  return `${f} is attributed to no scenario`;
}

// Who reads an app's CUE while its scenarios run (PRONTO-4449): the answer for one changed CUE file, null when nothing does, else why a scenario may.
// The stack is brought up from the tree on disk after `generate`: the page, the database and the services see the app's CUE through what it generated
// (tracked, held by guard-generated, so in the diff and judged by fileConcern), unless a process of the stack evaluates CUE itself. `compose` is the
// stack's process file (.bayt/process-compose.yaml): it must be there, hold processes and, less its comments, name no `cue` command and no .cue file.
// `sources` are every piece of code the local gate runs (the runner and tests/scenarios/*.ts, tests/slot.ts, tests/gate/*.ts): a .cue file they name
// is read by the run (flags_spec.cue for the production gate; release.cue, which gate/upgrade-from-released.ts evaluates to build the stack).
// cue.mod/module.cue, whose imports every CUE file resolves, always concerns, like the pins. A fact that cannot be read (null) is no evidence, so every CUE file concerns the scenarios.
// What it cannot see (PRONTO-4449): a process whose script evaluates CUE without `cue` in the process file (a nu or deno script that runs cue or
// reads app CUE), and a runner that builds a .cue name at run time. The audit that backs the rule (docs/test-selection.md) is a snapshot: such a
// reader must say so in the process file or in the code the gate runs, or the rule does not know of it.
// The cue calls of one source file (PRONTO-4449), read from the call and not from the word: `cue export ./release.cue`, `["cue", "export", ...]`, `"cue", { args: ["export", ...`,
// `$CUE export`. A comment, an identifier called cue or `which cue` is no call. `names` are the .cue files the file names (a file that runs cue evaluates them all, and
// reads the rest as text), `dirs` the folders it runs cue on (`.`, `./spec`, `./...`: a trailing `/...` is the folder and everything under it), `unresolved` whether a call
// names no .cue file and no folder it can read (`cue export ...files`): then the code cannot say what it evaluates. Such a call is declared by a comment on its line or the three
// above, `cue-reads: tests/scenarios` (what is under tests/ is the runner's, never the app's CUE), `cue-reads: spec ./release.cue` (the folders and files it evaluates).
export function cueCalls(text: string): { runs: boolean; names: Set<string>; dirs: string[]; unresolved: boolean } {
  const lines = text.split("\n");
  const code = lines.map((l) => (/^\s*(#|\/\/|\*|\/\*)/.test(l) ? "" : l)).join("\n");
  const sub = "export|eval|vet|def|cmd|fmt|import|get";
  const calls: { at: number; shell: boolean }[] = [];
  for (const [re, shell] of [
    [new RegExp(`["'\`]cue["'\`]\\s*,\\s*(?:\\{\\s*args\\s*:\\s*)?\\[?\\s*["'\`](?:${sub})["'\`]`, "g"), false],
    [/args\s*:\s*\[\s*["'`](?:export|eval|vet|def|cmd)["'`]/g, false],
    [new RegExp(`(?<![A-Za-z0-9_.])cue\\s+(?:${sub})\\b`, "g"), true],
    [new RegExp(`\\$\\{?CUE\\b[^\\n]{0,40}?\\s(?:${sub})\\b`, "g"), true],
  ] as [RegExp, boolean][]) for (const m of code.matchAll(re)) calls.push({ at: m.index!, shell });
  const out = { runs: calls.length > 0, names: new Set<string>(), dirs: [] as string[], unresolved: false };
  if (!out.runs) return out;
  for (const m of code.matchAll(/[\w.-]*\w\.cue\b/g)) out.names.add(basename(m[0]));
  const valued = new Set(["-e", "--expression", "--out", "-o", "-t", "--tags", "--inject", "-l", "--path", "-p", "--package", "-s", "--schema", "-d", "--merge", "-n", "--name", "-f", "--outfile", "-O"]);
  const subs = new RegExp(`^(?:${sub})$`);
  for (const { at, shell } of calls) {
    const toks: { lit: boolean; v: string }[] = [];
    if (shell) {
      // `cue export ./spec -e out --out json | spec write`: the words after the subcommand, up to a pipe, a quote or the line's end.
      const rest = code.slice(at).replace(new RegExp(`^[\\s\\S]*?\\b(?:${sub})\\b`), "").split(/[|;&)"'`\n]/)[0];
      for (const w of rest.split(/\s+/).filter(Boolean)) toks.push({ lit: true, v: w });
    } else {
      // The call's own arguments: up to the bracket that closes the one it sits in.
      let end = at, depth = 0;
      for (; end < code.length && end < at + 600; end++) {
        const ch = code[end];
        if (ch === "[" || ch === "(" || ch === "{") depth++;
        else if (ch === "]" || ch === ")" || ch === "}") { if (--depth < 0) break; }
      }
      const window = code.slice(at, end);
      for (const m of window.matchAll(/(["'`])((?:\\.|(?!\1).)*)\1|\.\.\.\s*[\w.$]+|(?<=[\s,\[])[^\s"'`,\[\]{}()]+/g)) toks.push(m[1] ? { lit: true, v: m[2] } : { lit: false, v: m[0] });
      for (let i = toks.length - 1; i >= 0; i--) if (toks[i].lit && /\s/.test(toks[i].v)) toks.splice(i, 1, ...toks[i].v.split(/\s+/).filter(Boolean).map((v) => ({ lit: true, v })));
    }
    let resolved = false;
    let i = shell ? 0 : toks.findIndex((t) => t.lit && subs.test(t.v)) + 1;
    for (; i < toks.length; i++) {
      const t = toks[i];
      if (!t.lit) continue;
      if (t.v.startsWith("-")) { if (valued.has(t.v)) i++; continue; }
      if (/\.cue$/.test(t.v)) { resolved = true; continue; }
      if (/^(?:\.\.?|\.\.\.|\.{0,2}\/[\w./-]*|[\w-]+\/[\w./-]*)$/.test(t.v)) { out.dirs.push(t.v.replace(/^\.\//, "").replace(/^\.$/, "")); resolved = true; }
    }
    // A declaration beside the call: what it evaluates, said by whoever wrote it.
    const line = code.slice(0, at).split("\n").length - 1;
    for (let j = Math.max(0, line - 3); j <= line; j++) {
      const d = lines[j]?.match(/cue-reads:\s*([^(]*?)\s*(?:\(.*)?(?:\*\/)?$/)?.[1];
      if (!d) continue;
      resolved = true;
      for (const p of d.split(/[\s,]+/).filter(Boolean)) {
        const q = p.replace(/^\.\//, "");
        if (q === "tests" || q.startsWith("tests/")) continue;
        if (/\.cue$/.test(q)) out.names.add(basename(q)); else out.dirs.push(q === "." ? "" : q);
      }
    }
    if (!resolved) out.unresolved = true;
  }
  return out;
}

// The process file's text less the processes that cannot change what the tests see (PRONTO-4517): a process nothing depends on that depends, through others, on `ready` (bayt's
// `launch`, the process that is healthy once the stack is up) starts after the stack and only uses it: a check (`check-mecha-native` runs cue with `--allow-run=cue`, over the
// stack's DATABASE_URL, but its own scratch database: mecha's native.ts creates one and drops it). A process that does not depend on `ready` stays whether or not anything depends
// on it: `ready` need not list every service, and a service that runs cue is what the rule looks for. Null where the file cannot be placed (an alias or merge key, a flow-style or
// repeated entry, a dependency written in any form but a plain block, a process file without `ready`, or an `own` process it lacks): the whole file is then scanned, as before.
// The rule assumes that a process which starts after `ready` does not write to the stack; it does not check it (check-mecha-native was read: it works in its own scratch database).
// `own` names the caller's own processes (Premium's `check-premium`, the scenarios' `check-online`): the command that runs the tests is part of what they run, so it stays in the scan.
export function stackProcesses(compose: string, own: string[] = [], ready = "launch"): string | null {
  const lines = compose.split("\n");
  const start = lines.findIndex((l) => /^processes:\s*$/.test(l));
  if (start < 0 || /^\s*<<\s*:|:\s+[&*]\w|^\s*-\s+[&*]\w|["']?\bextends\b["']?\s*:|(^|[\s\[{,])&[^\s&,\[\]{}]|^\s*(\?\s+)?"[^"\n]*\\[^"\n]*"\s*:/m.test(compose)) return null;
  let end = lines.findIndex((l, i) => i > start && /^\S/.test(l) && !l.startsWith("#"));
  if (end < 0) end = lines.length;
  const entries: { name: string; lines: string[]; deps: string[] }[] = [];
  for (const l of lines.slice(start + 1, end)) {
    const head = l.match(/^ {2}("[^"]+"|[A-Za-z0-9_.:-]+):\s*$/);
    if (head) { entries.push({ name: head[1].replace(/^"|"$/g, ""), lines: [l], deps: [] }); continue; }
    if (/^\s*(#.*)?$/.test(l)) { entries.at(-1)?.lines.push(l); continue; }
    // A line at indent 4 is a key or a list item; any other is not placed. Known limit: the rest of a quoted string that spans lines can still look like a key at indent 4; bayt writes no such string.
    if (!entries.length || /^ {0,3}\S/.test(l) || (/^ {4}\S/.test(l) && !/^ {4}(- |[A-Za-z_][\w-]*:(\s|$)|["'][\w-]+["']:(\s|$))/.test(l))) return null;
    entries.at(-1)!.lines.push(l);
  }
  const names = new Set(entries.map((e) => e.name));
  if (names.size !== entries.length || !names.has(ready) || own.some((n) => !names.has(n))) return null;
  for (const e of entries) {
    let inDeps = false, underKey = false, fresh = false;
    for (const l of e.lines.slice(1)) {
      if (/^ {4}depends_on:\s*$/.test(l)) { inDeps = true; underKey = false; fresh = true; continue; }
      if (inDeps && !/^\s*(#.*)?$/.test(l)) { if (fresh && /^ {4}- /.test(l)) return null; fresh = false; }
      if (inDeps && /^ {0,4}\S/.test(l) && !/^\s*#/.test(l)) inDeps = false;
      if (!inDeps) { if (/depends_on/.test(l)) return null; continue; }
      // Inside depends_on only a blank line, a comment, a plain `name:` key and its `condition:` are read; any other form could hide a dependency.
      if (/^\s*(#.*)?$/.test(l)) continue;
      const d = l.match(/^ {6}("[^"]+"|[A-Za-z0-9_.:-]+):\s*$/);
      if (d) { e.deps.push(d[1].replace(/^"|"$/g, "")); underKey = true; continue; }
      if (!(underKey && /^ {8}condition:\s*\S+\s*$/.test(l))) return null;
    }
  }
  if (entries.some((e) => e.deps.some((d) => !names.has(d)))) return null;
  const depended = new Set(entries.flatMap((e) => e.deps));
  const byName = new Map(entries.map((e) => [e.name, e]));
  const reaches = (n: string, seen = new Set<string>()): boolean =>
    n === ready || (!seen.has(n) && !!seen.add(n) && (byName.get(n)?.deps ?? []).some((d) => reaches(d, seen)));
  const kept = entries.filter((e) => depended.has(e.name) || own.includes(e.name) || !e.deps.some((d) => reaches(d)));
  return [...lines.slice(0, start + 1), ...kept.flatMap((e) => e.lines), ...lines.slice(end)].join("\n");
}

// `closure` turns what the code evaluates with cue (the .cue files it names beside a cue call, the folders it runs cue on) into the files that stands for (cueClosure): a file
// a reader evaluates stands for the packages it imports. It returns null when that cannot be computed, and then every CUE file concerns the scenarios. A call whose
// arguments the code cannot show (`...files`) and that no `cue-reads:` comment declares fails open the same way. Absent, a named file stands for itself alone.
export function cueReaders(compose: string | null, sources: string[] | null, closure?: (names: Set<string>, dirs: string[]) => Set<string> & { packages?: string[] } | null, own: string[] = []): (f: string) => string | null {
  const code = (t: string) => t.split("\n").filter((l) => !/^\s*(#|\/\/|\*|\/\*)/.test(l)).join("\n");
  let stack: string | null = null;
  if (compose === null || sources === null) stack = "what runs the stack or the scenarios cannot be read, so what reads CUE is unknown";
  else if (!/^processes:/m.test(code(compose))) stack = "the stack's process file holds no processes, so what reads CUE is unknown";
  // cue by its name, by a path (`.../cue export`, `tools/cue-budget/cue`), through $CUE, or a .cue file; matching too much only fails open.
  else if (/(^|[^A-Za-z0-9_])cue([^A-Za-z0-9_-]|$)|\$\{?CUE\b|\.cue\b/.test(code(stackProcesses(compose, own) ?? compose))) stack = "the stack's process file runs cue or names a .cue file";
  // Every .cue name the code names, in a literal, a template (`${dir}/release.cue`) or an argument. A file that runs cue (cueCalls) evaluates the ones it names and the folders
  // it runs cue on, so they stand for the packages they import; a file that only reads a .cue as text (tests/scenarios.ts reads flags_spec.cue) stands for itself alone.
  const named = new Set<string>(), evaluated = new Set<string>(), dirs: string[] = [];
  let unresolved = false;
  for (const t of sources ?? []) {
    for (const m of code(t).matchAll(/[\w.-]*\w\.cue\b/g)) named.add(basename(m[0]));
    const c = cueCalls(t);
    if (!c.runs) continue;
    for (const n of c.names) { named.add(n); evaluated.add(n); }
    dirs.push(...c.dirs);
    if (c.unresolved) unresolved = true;
  }
  if (stack === null && unresolved) stack = "a cue call in the code the gate runs names no file or folder it can read (declare it with `cue-reads:`), so what reads CUE is unknown";
  let stands: (Set<string> & { packages?: string[] }) | null = new Set();
  if (stack === null && closure) stands = closure(evaluated, dirs);
  if (stack === null && stands === null) stack = "the packages the CUE the gate reads imports cannot be listed, so what reads CUE is unknown";
  return (f) => stack ?? (f === "cue.mod/module.cue" || f.endsWith("/cue.mod/module.cue") ? "it names the imports of every CUE file, which the gate evaluates"
    : named.has(basename(f)) ? `the runner or the gate reads ${basename(f)}`
    : stands!.has(f) || holds(stands!.packages ?? [], f) ? `it is imported, through a package, by a CUE file the gate reads` : null);
}

// Whether a file lies in one of the folders: `x` holds the files of x alone, `x/...` those of x and everything under it.
function holds(folders: string[], f: string): boolean {
  const dir = f.includes("/") ? f.slice(0, f.lastIndexOf("/")) : "";
  return folders.some((d) => {
    if (!d.endsWith("...")) return dir === d;
    const base = d.slice(0, -3).replace(/\/$/, "");
    return base === "" || dir === base || dir.startsWith(base + "/");
  });
}

// The files a set of named CUE files stand for (PRONTO-4449): themselves and, to a fixpoint, every file of each package they import from the app's
// own module (`local.dev/app/site` is the folder site/, all its .cue files; an import outside the module is a dependency, which cue.mod/module.cue keys).
// `files` holds every .cue file of the app by its path from the app, with its text; `module` is the module's path (cue.mod/module.cue, without its @v).
// Null where the module is unknown or no file is listed, so the answer is no evidence; a file's own imports it cannot parse still only widen the closure.
// The set also carries `packages`: the folders cue loads whole (the ones it is run on and the imported ones), which hold a file by folder though the file is gone (PRONTO-4517:
// a package's deleted file is not on disk to list, yet the package no longer evaluates as it did). A named file alone adds none: `cue export ./release.cue` loads no sibling.
export type Closure = Set<string> & { packages: string[] };
export function cueClosure(names: Set<string>, files: Record<string, string> | null, module: string | null, folders: string[] = []): Closure | null {
  if (files === null || module === null || !Object.keys(files).length) return null;
  const dirOf = (f: string) => (f.includes("/") ? f.slice(0, f.lastIndexOf("/")) : "");
  const byDir = new Map<string, string[]>();
  for (const f of Object.keys(files)) byDir.set(dirOf(f), [...(byDir.get(dirOf(f)) ?? []), f]);
  const out = Object.assign(new Set<string>(), { packages: [...folders] });
  // A folder cue is run on stands for its .cue files; `x/...` for those of x and everything under it.
  const inFolder = (f: string) => holds(folders, f);
  const queue = Object.keys(files).filter((f) => names.has(basename(f)) || inFolder(f));
  while (queue.length) {
    const f = queue.pop()!;
    if (out.has(f)) continue;
    out.add(f);
    const text = files[f].split("\n").filter((l) => !/^\s*\/\//.test(l)).join("\n");
    // Every import spec, in `import "x"`, `import n "x"` and the `import ( ... )` block: any quoted string that starts with the module's path.
    for (const m of text.matchAll(/import\s*(?:\(([^)]*)\)|([^\n(]*))/g)) {
      for (const q of (m[1] ?? m[2]).matchAll(/"([^"]+)"/g)) {
        const spec = q[1].replace(/:[A-Za-z_][\w]*$/, "");
        if (spec !== module && !spec.startsWith(module + "/")) continue;
        out.packages.push(spec === module ? "" : spec.slice(module.length + 1));
        for (const g of byDir.get(spec === module ? "" : spec.slice(module.length + 1)) ?? []) if (!out.has(g)) queue.push(g);
      }
    }
  }
  return out;
}

// The closure builder for an app at `root` (PRONTO-4449), for cueReaders' third argument: reads the app's .cue files as git lists them (tracked and new, not ignored) and its
// module path, and returns what `cueClosure` makes of them. Null (every CUE file concerns) where git or a file cannot be read. The scenarios' selector and Premium's share it.
export function cueClosureOf(root: string): (names: Set<string>, dirs: string[]) => Closure | null {
  return (names, folders) => {
    const listed = git(root, "ls-files", "-co", "--exclude-standard", "*.cue");
    if (listed === null) return null;
    const files: Record<string, string> = {};
    try { for (const rel of listed.split("\n").filter(Boolean)) if (!rel.split("/").some((n) => apart.includes(n))) files[rel] = Deno.readTextFileSync(join(root, rel)); } catch { return null; }
    const module = (() => { try { return Deno.readTextFileSync(join(root, "cue.mod", "module.cue")).match(/^module:\s*"([^"@]+)/m)?.[1] ?? null; } catch { return null; } })();
    return cueClosure(names, files, module, folders);
  };
}

// What a rehearsal's ledger keeps of a scenario that ran green (PRONTO-3381): ~/.cache/pronto/rehearsals/<app>/scenarios/<id>.json,
// written only when the caller names the folder (SCENARIOS_LEDGER), the commit (SCENARIOS_LEDGER_COMMIT) and the rehearsal
// (SCENARIOS_LEDGER_REHEARSAL, its queued time or id): the rehearse command sets them itself, inside the child, on the LAST slowed pass
// alone, so a record's `env` comes from one pass. A scenario not run keeps its older record; one that failed loses it. `tree` is the key
// of the files it ran on. The caller of rehearsalPlan lists (`greenRehearsals`) only the rehearsals whose verdict was green: a record of
// any other counts as none.
export type LedgerRecord = { commit: string; tree: string; rehearsal: string; env: string; steps: string; served: string[]; assets: Record<string, string> };
export const ledgerPath = (dir: string, id: string) => {
  if (!/^[A-Za-z0-9._-]+$/.test(id) || id.includes("..")) throw new Error(`not a scenario id for the ledger: ${id}`);
  return join(dir, `${id}.json`);
};
// What commit() does with the ledger, as a decision on plain facts: `remove` the failed ids' records (always), `write` the ids that ran green
// (only when nothing below objects), `skipped` why none is written, else null. `head` is git's HEAD of the app (null: unknown), `clean` whether
// the app folder holds no uncommitted or untracked change, `treeSame` whether the tree is the one the run started from.
export function ledgerDecision(i: { commit?: string; rehearsal?: string; head: string | null; clean: boolean; treeSame: boolean; ran: string[]; failed: string[] }): { write: string[]; remove: string[]; skipped: string | null } {
  const remove = [...i.failed];
  const skipped = !i.commit ? "SCENARIOS_LEDGER_COMMIT is not set"
    : !i.rehearsal ? "SCENARIOS_LEDGER_REHEARSAL is not set"
    : i.head !== i.commit ? "HEAD is not SCENARIOS_LEDGER_COMMIT"
    : !i.clean ? "the app folder has uncommitted or untracked changes"
    : !i.treeSame ? "the tree changed during the run"
    : null;
  return { write: skipped ? [] : i.ran.filter((id) => !i.failed.includes(id)), remove, skipped };
}

// A matcher for those entries: a folder (an entry ending in `/`, or with no extension: one is added) matches what is under it at the app's top or under any folder; a file
// entry (it has an extension) matches that file exactly. A leading `^` or `/` is dropped; the rest is literal.
export function migrationMatcher(entries: string[]): (f: string) => boolean {
  const dirs: string[] = [], files: string[] = [];
  for (const e0 of entries) {
    const e = e0.replace(/^[\^/]+/, "");
    if (!e) continue;
    if (e.endsWith("/")) dirs.push(e);
    else if (/\.[^/]+$/.test(e)) files.push(e);
    else dirs.push(`${e}/`);
  }
  return (f) => dirs.some((d) => f.startsWith(d) || f.includes(`/${d}`)) || files.some((x) => f === x || f.endsWith(`/${x}`));
}

// A rehearsal's plan, computed from plain data (no git, no file system): which scenarios a change since each one's last green
// rehearsal can reach, and which must run whatever the change.
//   scenarios  the app's scenarios, with the markers the runner knows: `production`, `slow`, `kill` (a failover or kill scenario);
//   records    each scenario's ledger record (null: none), `steps`/`env`/`tree` what they are now (`tree` optional);
//   changed    per base commit (a record's `commit`), the files changed from it to HEAD, relative to the app (`../…` outside it);
//              null where git cannot say; `ancestor` whether that commit is an ancestor of HEAD;
//   failedBefore, kill   scenario ids that failed in an earlier rehearsal, and the app's names for failover scenarios;
//   inert, derived, client, live, outside, sql, assetsNow   the app's `select` facts, as `select` takes them;
//   lastFull   when a full rehearsal last ran (ISO time, null: never) and how many releases since; fullEvery {hours, releases};
//   forceFull  REHEARSE_FULL.
// Returns `run` and `skip` (ids), `full` (why every scenario runs, else null) and `why` (each id's reason to run, or to skip).
// `derived` is judged as the diff judges it (a generated file in the same change is judged in its turn): it is not "run all".
export type PlanInput = {
  scenarios: { id: string; production?: boolean; slow?: boolean; kill?: boolean }[];
  records: Record<string, LedgerRecord | null | undefined>;
  steps: Record<string, string>;
  env: string;
  tree?: string;
  changed: Record<string, string[] | null>;
  ancestor: Record<string, boolean>;
  failedBefore?: string[];
  kill?: string[];
  inert?: string[]; derived?: string[]; client?: string[]; live?: string[]; outside?: string[];
  sql?: Record<string, string> | null;
  assetsNow?: Record<string, string> | null;
  flagFiles?: string[];
  // Where the app keeps migrations: folders (a trailing `/` is added) and exact files (`flags/flags.sql`), relative to the app; the caller passes migrationDirs(root)
  // (tests/scenarios/migrations.ts: host-only, it reads the app's files, so no driver an image runs imports it). A sibling app's (`../`) are not this app's.
  // Not given: every .sql file and every pgroll .json/.yaml file counts as a migration (a full rehearsal, never none).
  migrations?: string[];
  greenRehearsals: string[];
  lastFull: { at: string | null; releases: number };
  fullEvery?: { hours: number; releases: number };
  forceFull?: boolean;
  now: string | number;
};
export function rehearsalPlan(i: PlanInput): { run: string[]; skip: string[]; full: string | null; why: Record<string, string> } {
  const ids = i.scenarios.map((s) => s.id);
  const everyEvery = i.fullEvery ?? { hours: 24, releases: 6 };
  const isMigration = i.migrations ? migrationMatcher(i.migrations) : (f: string) => /\.sql$/.test(f) || /(^|\/)pgroll\/[^/]+\.(json|ya?ml)$/.test(f);
  const isFlags = (f: string) => i.flagFiles ? i.flagFiles.includes(f) : /(^|\/)flags[^/]*\.(cue|json)$/.test(f);
  const everyRun = (full: string) => ({ run: ids, skip: [] as string[], full, why: Object.fromEntries(ids.map((id) => [id, full])) });
  // A record counts only when its rehearsal is one the caller says was green: any other, or a list not given, is as none.
  const counts = (id: string) => { const r = i.records[id]; return !!r && r.rehearsal !== "" && (i.greenRehearsals ?? []).includes(r.rehearsal); };
  const has = i.scenarios.filter((s) => counts(s.id));
  // 1. Whole-rehearsal reasons.
  if (i.forceFull) return everyRun("REHEARSE_FULL is set");
  const age = i.lastFull.at === null ? Infinity : (new Date(i.now).getTime() - new Date(i.lastFull.at).getTime()) / 3_600_000;
  if (i.lastFull.at !== null && !(age >= 0)) return everyRun("the last full rehearsal is dated in the future");
  if (!(age <= everyEvery.hours)) return everyRun(i.lastFull.at === null ? "no full rehearsal on record" : `the last full rehearsal is older than ${everyEvery.hours} h`);
  if (i.lastFull.releases >= everyEvery.releases) return everyRun(`${i.lastFull.releases} releases since the last full rehearsal (every ${everyEvery.releases})`);
  if (has.some((s) => i.records[s.id]!.env !== i.env)) return everyRun("the runner, schema, SLOW, Deno or shared scenario CUE is not as at a record's rehearsal");
  const files = new Set<string>();
  for (const s of has) { const r = i.records[s.id]!; if (i.ancestor[r.commit] && i.changed[r.commit]) for (const f of i.changed[r.commit]!) files.add(f); }
  for (const f of [...files].sort()) {
    if (!f.startsWith("../") && isMigration(f)) return everyRun(`${f} is a database migration`);
    if (isFlags(f)) return everyRun(`${f} holds the flags`);
    if (f.startsWith("../") && outsideConcerns(f, i.outside) !== null) return everyRun(`${f} is outside the app`);
  }
  // 2. Per scenario.
  const failed = new Set(i.failedBefore ?? []), killNames = new Set(i.kill ?? []);
  const sql = () => i.sql ?? null;
  const run: string[] = [], skip: string[] = [], why: Record<string, string> = {};
  const verdict = (s: PlanInput["scenarios"][number]): string | null => {
    if (failed.has(s.id)) return "it failed in an earlier rehearsal";
    if (s.production) return "it is a production scenario";
    if (s.slow) return "it is a slow scenario";
    if (s.kill || killNames.has(s.id)) return "it kills or fails over a service";
    const r = counts(s.id) ? i.records[s.id]! : null;
    if (!r) return "it has no record of a green rehearsal";
    if (i.steps[s.id] !== r.steps) return "its steps changed";
    if (!i.ancestor[r.commit]) return `its record's commit ${String(r.commit).slice(0, 8)} is not an ancestor of HEAD`;
    const list = i.changed[r.commit];
    if (!list) return "git cannot say what changed since its record";
    if (i.tree !== undefined && r.tree === i.tree) return null;
    const clientFiles: string[] = [];
    for (const f of list) {
      const c = fileConcern(f, r.served ?? [], { reads: i.outside, live: i.live, inert: i.inert, client: i.client, derived: i.derived, sql });
      if (c === null) continue;
      if (typeof c === "string") return c;
      clientFiles.push(c.client);
    }
    if (!clientFiles.length) return null;
    const recorded = Object.entries(r.assets ?? {});
    if (!recorded.length) return `${clientFiles[0]} is a client source and it recorded no asset`;
    if (!i.assetsNow) return `${clientFiles[0]} is a client source whose bytes are not known here`;
    const moved = recorded.find(([p, h]) => i.assetsNow![p] !== h);
    return moved ? `${moved[0]} is not as served at its record` : null;
  };
  for (const s of i.scenarios) {
    const v = verdict(s);
    if (v === null) { skip.push(s.id); why[s.id] = "no file changed since its last green rehearsal concerns it"; }
    else { run.push(s.id); why[s.id] = v; }
  }
  return { run, skip, full: null, why };
}

// ONLY (the scenarios to run, comma-separated), judged against the ids this tree has. With ONLY_ABSENT=pass (`absentPass`) an
// empty entry names nothing (release-cron's bisect runs ONLY=<the ids failing at the head>, and that list may be empty: zero
// scenarios, not an absent one) and an id this tree lacks is said and passed; otherwise one it lacks fails the run.
// `only` is null when ONLY is unset (every scenario); `absent` the ids to report; `fail` whether the run must stop.
export function onlySelection(raw: string | undefined, known: string[], absentPass: boolean): { only: string[] | null; absent: string[]; fail: boolean } {
  if (raw === undefined) return { only: null, absent: [], fail: false };
  const only = raw.split(",").filter((id) => !absentPass || id.trim() !== "");
  const absent = only.filter((id) => !known.includes(id));
  return { only, absent, fail: absent.length > 0 && !absentPass };
}

const fileURLToPath = (u: string) => new URL(u).pathname;
const hashOf = (p: string) => { try { return sha(Deno.readFileSync(p)); } catch { return "absent"; } };
const git = (root: string, ...args: string[]) => {
  const o = new Deno.Command("git", { args: ["-C", root, ...args], stdout: "piped", stderr: "null" }).outputSync();
  return o.success ? new TextDecoder().decode(o.stdout) : null;
};

// The app's files as git lists them (tracked and untracked, not ignored: what the local gate's
// ledger keys, pronto's gcp/local-gate-key.nu), each with its content, as they are now; null where
// git cannot list them, and then nothing is cached.
function treeKey(root: string, observe?: (path: string, digest: string) => void): string | null {
  const listed = new Deno.Command("git", { args: ["-C", root, "ls-files", "-co", "--exclude-standard", "-z"], stdout: "piped", stderr: "null" }).outputSync();
  if (!listed.success) return null;
  const lines: string[] = [];
  for (const rel of new TextDecoder().decode(listed.stdout).split("\0").filter(Boolean).sort()) {
    if (rel.split("/").some((n) => apart.includes(n)) || apartPrefix.some((x) => rel === x || rel.startsWith(x)) || history.test(rel)) continue;
    if (rel.startsWith("tests/scenarios/") && rel.endsWith(".cue")) continue;
    const digest = hashOf(join(root, rel));
    lines.push(`${rel} ${digest}`);
    observe?.(rel, digest);
  }
  // The pins of the directories above the app, up to the repository's top.
  for (let d = dirname(root); ; d = dirname(d)) {
    for (const f of pins) {
      const path = relative(root, join(d, f)), digest = hashOf(join(d, f));
      lines.push(`above ${path} ${digest}`);
      observe?.(path, digest);
    }
    try { Deno.statSync(join(d, ".git")); break; } catch { /* higher */ }
    if (dirname(d) === d) break;
  }
  return sha(lines.join("\n"));
}

// The files that differ from where the branch left main (committed, staged, unstaged, new), as
// paths relative to the app, or `../…` for a file outside it; null where git cannot say.
function changedFiles(root: string): string[] | null {
  const top = git(root, "rev-parse", "--show-toplevel")?.trim();
  if (!top) return null;
  let base: string | null = null;
  for (const ref of [Deno.env.get("SCENARIOS_BASE") ?? "origin/main", "main"]) {
    base = git(root, "merge-base", ref, "HEAD")?.trim() || null;
    if (base) break;
  }
  if (!base) return null;
  const diff = git(root, "diff", "--name-only", "--no-renames", "-z", base);
  const fresh = git(root, "ls-files", "-o", "--exclude-standard", "-z");
  if (diff === null || fresh === null) return null;
  const topReal = Deno.realPathSync(top);
  return [...new Set([...diff.split("\0"), ...fresh.split("\0")].filter(Boolean))]
    .map((f) => relative(root, join(topReal, f)))
    .filter((rel) => !rel.split("/").some((n) => apart.includes(n)) && !history.test(rel));
}

// How select() runs (PRONTO-3381), decided on plain facts: "gate" is the by-hand and rehearsal selection as always (INTEGRATE_LOCAL_DRIVERS=all
// or SCENARIOS_REUSE, on a local door); "ledger" is a release pass on a local door that names a rehearsal ledger (SCENARIOS_LEDGER with its commit and
// rehearsal) and nothing else: it observes what each scenario served and writes the ledger, and selects nothing, skips nothing, and writes none
// of the by-hand per-scenario records; "off" is a no-op. Where both apply, "gate" is the mode and the ledger is written beside it.
export function selectMode(i: { local: boolean; drivers?: string; reuse?: string; ledger?: string; ledgerCommit?: string; ledgerRehearsal?: string }): "off" | "gate" | "ledger" {
  if (!i.local) return "off";
  if (i.drivers === "all" || !!i.reuse) return "gate";
  return i.ledger && i.ledgerCommit && i.ledgerRehearsal ? "ledger" : "off";
}

// The inputs a record is keyed by, for a caller that builds a PlanInput the way the records are keyed (the rehearse command):
//   stepsHash(scenario)           a scenario's steps hash, as records hold it (`steps`);
//   sharedOf(runner)              the key of what the scenarios' CUE holds beside the scenarios (null: it does not export);
//   envHash(runner, shared)       the environment hash (`env`): Deno, SLOW, the shared key, and the runner, this file, the schema and slow.ts;
//   treeKey(root)                 the app's files, by content (below);
//   fullTreeKey(root, env, more)  what a record's `tree` holds: treeKey, `env`, the outside changes and the declared siblings, hashed; null where git cannot say.
export const stepsHash = (s: unknown) => sha(JSON.stringify(s));
export function sharedOf(runner: string): string | null {
  const dir = join(dirname(fileURLToPath(runner)), "scenarios");
  let files: string[];
  try { files = [...Deno.readDirSync(dir)].filter((f) => f.isFile && f.name.endsWith(".cue")).map((f) => join(dir, f.name)).sort(); } catch { return null; }
  // cue-reads: tests/scenarios (the scenarios' own CUE: the runner's, never the app's)
  const o = new Deno.Command(Deno.env.get("CUE") ?? "cue", { args: ["export", ...files, "--out", "json"], stdout: "piped", stderr: "null" }).outputSync();
  if (!o.success) return null;
  return sharedKey(JSON.parse(new TextDecoder().decode(o.stdout)));
}
export function envHash(runner: string, shared: string): string {
  const own = [fileURLToPath(runner), join(dirname(fileURLToPath(runner)), "scenarios", "select.ts"), join(dirname(fileURLToPath(runner)), "scenarios", "schema.cue"), join(dirname(fileURLToPath(runner)), "slow.ts")];
  own.push(join(dirname(fileURLToPath(runner)), "impact.js"));
  return sha([`deno ${Deno.version.deno}`, `slow ${Deno.env.get("SLOW") ?? ""}${Deno.env.get("SLOW_GATE") ? " gate" : ""}`, `shared ${shared}`, ...own.map(hashOf)].join("\n"));
}
export { treeKey };
export function fullTreeKey(root: string, env: string, more: { outside?: string[] } = {}, observe?: (path: string, digest: string) => void): string | null {
  const t = treeKey(root, observe);
  // An app that reads its siblings (`more.outside`) is keyed by every sibling file its patterns name, as HEAD holds it.
  let d: string[] | null = [];
  if (more.outside?.length) { const files = siblingFiles(root); d = files === null ? null : declaredKeys(files, more.outside); }
  const out = outsideKeys(changedFiles(root) ?? [], (f) => hashOf(join(root, f)), more.outside);
  return t && d !== null ? sha([t, env, ...out, ...d].join("\n")) : null;
}

// `runner` is the runner's import.meta.url; `url` the door it runs against; `client`, the path
// prefixes (relative to the app) of sources whose only effect on a scenario is the static assets it
// loads; `more.derived`, the prefixes of sources that only build a generated file (judged in its turn) and
// `more.inert`, regular expressions (as strings) of files no scenario can see (release and deploy files).
// `more.live`, regular expressions of files the app runs while a scenario does, though the shared list above
// calls them inert (Studio's Publish starts a game through tests/slot.ts: PRONTO-291, found by no scenario).
// `more.outside`, regular expressions of sibling apps' files (`../<other>/…`) the app reads, which concern it (Studio's builder).
export function select<S extends Keyed>(runner: string, url: string, scenarios: S[], client: string[] = [], more: { derived?: string[]; inert?: string[]; live?: string[]; outside?: string[] } = {}) {
  // In ledger mode nothing here may fail a release pass: a setup failure (the CUE export, git, a path, a pattern) is said and the no-op is returned.
  let ledgerOnly = false;
  try { ledgerOnly = modeOf(url) === "ledger"; } catch { /* the gate's own code says */ }
  if (!ledgerOnly) return build(runner, url, scenarios, client, more);
  try { return build(runner, url, scenarios, client, more); } catch (e) {
    console.log(`scenarios: the rehearsal ledger is not written: ${e instanceof Error ? e.message : String(e)}`);
    return {
      run: scenarios,
      cached: [] as S[],
      observe: (_id: string, _method: string, _path: string, _body?: string) => {},
      verify: async (_get: (path: string) => Promise<string | null>) => {},
      commit: (_ran: string[], _failed: string[]) => {},
    };
  }
}
// The scenarios whose module a change leaves untouched: those with a module that is a chunk whose reach holds no touched
// chunk. Only a note: such a scenario still runs when the existing rules select it (a module filter never drops one they do).
// Empty in an app without modules/chunks.json, or where all is touched.
function untouchedModules<S extends Keyed>(appDir: string, scenarios: S[]): Map<string, string> {
  const now = touchedNow(appDir, { worktree: true });
  const left = new Map<string, string>();
  if (!now || now.all) return left;
  for (const s of scenarios) {
    const module = (s as { module?: string }).module;
    // A scenario drives the whole running app: app.reads is in its reach too, though reachOf() joins it to the app chunk only.
    const reach = module ? [...reachOf(now.head, module), ...(now.head?.app?.reads ?? [])] : [];
    if (module && now.head.chunks[module] && !reach.some((m: string) => now.chunks.includes(m))) left.set(s.id, module);
  }
  return left;
}
const modeOf = (url: string) => selectMode({ local: ["localhost", "127.0.0.1"].includes(new URL(url).hostname), drivers: Deno.env.get("INTEGRATE_LOCAL_DRIVERS"), reuse: Deno.env.get("SCENARIOS_REUSE"), ledger: Deno.env.get("SCENARIOS_LEDGER"), ledgerCommit: Deno.env.get("SCENARIOS_LEDGER_COMMIT"), ledgerRehearsal: Deno.env.get("SCENARIOS_LEDGER_REHEARSAL") });
function build<S extends Keyed>(runner: string, url: string, scenarios: S[], client: string[], more: { derived?: string[]; inert?: string[]; live?: string[]; outside?: string[] }) {
  const appDir = Deno.realPathSync(new URL("..", runner).pathname);
  const root = Deno.env.get("PRONTO_GATE_DIR") ? Deno.realPathSync(Deno.env.get("PRONTO_GATE_DIR")!) : appDir;
  const local = ["localhost", "127.0.0.1"].includes(new URL(url).hostname);
  // SCENARIOS_REUSE (the rehearsal's, tests/rehearse.ts): the exact-tree records only, no diff: a scenario already
  // green on this very tree, slowed as it is slowed now, is not run again.
  const reuse = !!Deno.env.get("SCENARIOS_REUSE") && local;
  const mode = selectMode({ local, drivers: Deno.env.get("INTEGRATE_LOCAL_DRIVERS"), reuse: Deno.env.get("SCENARIOS_REUSE"), ledger: Deno.env.get("SCENARIOS_LEDGER"), ledgerCommit: Deno.env.get("SCENARIOS_LEDGER_COMMIT"), ledgerRehearsal: Deno.env.get("SCENARIOS_LEDGER_REHEARSAL") });
  const gate = mode !== "off";
  // Ledger mode only observes: every scenario runs (as under SCENARIOS_ALL), nothing is read from or written to the by-hand records.
  const byHand = mode === "gate";
  const all = !!Deno.env.get("SCENARIOS_ALL") || mode === "ledger";
  const none = {
    run: scenarios,
    cached: [] as S[],
    observe: (_id: string, _method: string, _path: string, _body?: string) => {},
    verify: async (_get: (path: string) => Promise<string | null>) => {},
    commit: (_ran: string[], _failed: string[]) => {},
  };
  if (!gate) return none;
  const ledger = join(Deno.env.get("HOME") ?? "/tmp", ".cache", "pronto", "scenarios", basename(root));
  // What the scenarios' CUE holds beside the scenarios (a stand-in's image, a shared constant the stack or the
  // runner reads, not a scenario's steps): the package's export less `scenarios`, an input of every scenario.
  // The scenarios' files are left out of the tree, so without it a stand-in moved from one version to another
  // left every scenario "cached" (an identity broker stand-in 0.2.3 → 0.2.4, PRONTO-184). Null when it does not
  // export, and then nothing is cached.
  const shared = sharedOf(runner);
  if (shared === null) return none;
  const env = () => envHash(runner, shared);
  // What the app's tree does not hold but its stack may serve: the changed files outside it (fullTreeKey), not as cached green (hid two failing scenarios, 2026-11-03).
  // An app that reads its siblings (`more.outside`) is keyed by every sibling file its patterns name, as HEAD holds it.
  const declared = () => {
    if (!more.outside?.length) return [];
    const files = siblingFiles(root);
    return files === null ? null : declaredKeys(files, more.outside);
  };
  // The sibling files the app reads, as they are now, digested: kept in a green run's record and compared by `skippable`,
  // so a sibling that moved on main re-runs the scenario on the diff path too, whose diff against main is then empty.
  const declaredOf = (d: string[] | null) => d === null ? null : d.length ? sha(d.join("\n")) : "";
  // A clean diff against main does not mean the last passing checkout was
  // this main. Capture the backend and SQL inputs during the existing walk.
  const backend: string[][] = [], sqlHashes = new Map<string, string>();
  // Who reads the app's CUE while the scenarios run (cueReaders), read once, when a changed CUE file is judged.
  let readers: ((f: string) => string | null) | undefined;
  const cue = (f: string) => (readers ??= cueReaders(
    (() => { try { return Deno.readTextFileSync(join(root, ".bayt", "process-compose.yaml")); } catch { return null; } })(),
    // Every piece of code the local gate runs: the runner and its helpers, the slot (it prepares the stack: gate/upgrade-from-released.ts
    // evaluates release.cue). The runner must be readable; a helper a folder lacks is not there to read.
    (() => {
      const dir = dirname(fileURLToPath(runner));
      const list = (d: string) => { try { return [...Deno.readDirSync(d)].filter((e) => e.isFile && e.name.endsWith(".ts")).map((e) => join(d, e.name)); } catch { return []; } };
      try {
        const out = [Deno.readTextFileSync(fileURLToPath(runner))];
        for (const p of [join(dir, "slot.ts"), ...list(join(dir, "scenarios")), ...list(join(dir, "gate"))]) { try { out.push(Deno.readTextFileSync(p)); } catch { /* not there */ } }
        return out;
      } catch { return null; }
    })(),
    cueClosureOf(root),
    ["check-online"], // the process that runs this runner (tests/scenarios.ts) in bayt's process file
  ))(f);
  const ctx: Concern = { ...more, client, sql: () => null, cue };
  const before = fullTreeKey(root, env(), more, byHand ? (path, digest) => {
    if (path.endsWith(".sql")) sqlHashes.set(path, digest);
    else if (path.startsWith("../") || typeof fileConcern(path, [], ctx) === "string") backend.push([path, digest]);
  } : undefined);
  if (!before) return none;
  const backendNow = sha(JSON.stringify(backend));
  const stepsOf = (s: S) => stepsHash(s);
  const keyOf = (s: S) => sha(before + JSON.stringify(s));
  // One record per scenario and per runner/toolchain (`env`): a gate of another checkout, ci's, a rehearsal's, each
  // with its own runner file, would overwrite one shared record and make every other's miss ("another runner").
  const recordOf = (id: string) => join(ledger, `${id}.${envNow.slice(0, 12)}`);
  const last = (s: S) => {
    try {
      const r: Record_ = JSON.parse(Deno.readTextFileSync(recordOf(s.id)));
      if (!Array.isArray(r.served) || !r.served.every(v => typeof v === "string")) return null;
      if (!r.assets || typeof r.assets !== "object" || Array.isArray(r.assets)) return null;
      for (const request of r.served) {
        if (!request.startsWith("GET ")) continue;
        const path = request.slice(4).split("?")[0];
        if (staticAsset.test(path) && !path.startsWith("/img/") && !Object.hasOwn(r.assets, path)) return null;
      }
      return r;
    } catch { return null; }
  };
  const observed = new Map<string, { served: Set<string>; assets: Map<string, string> }>();
  const seen = (id: string) => { let o = observed.get(id); if (!o) observed.set(id, o = { served: new Set(), assets: new Map() }); return o; };

  // Keep the old closure's digest: a removed function no longer appears in
  // today's traversal. Opaque endpoints and direct database steps need all SQL.
  let sqlRead: Record<string, string> | null | undefined;
  const sqlFiles = () => {
    if (sqlRead !== undefined) return sqlRead;
    const files: Record<string, string> = Object.create(null);
    for (const path of sqlHashes.keys()) {
      try { files[path] = Deno.readTextFileSync(join(root, path)); } catch { return sqlRead = null; }
    }
    return sqlRead = files;
  };
  const closures = new Map<string, string>();
  const sqlKey = (served: string[]) => {
    const { names, wild } = touched(served);
    const opaque = wild || !names.length || served.some(r => {
      const path = r.slice(r.indexOf(" ") + 1).split("?")[0];
      return !staticAsset.test(path) && !path.startsWith("/crud/") && !path.startsWith("/electric/");
    });
    const key = opaque ? "*" : JSON.stringify(names);
    if (closures.has(key)) return closures.get(key)!;
    const sql = sqlFiles();
    if (!sql) return null;
    let files = hotSql(sql, names, opaque);
    // A computed query can read a table whose name never occurs in the function.
    if (!opaque && files.some(f => /\bexecute\s+(?!function\b|procedure\b)/i.test(sql[f]))) files = Object.keys(sql).sort();
    const hash = sha(JSON.stringify(files.map(f => [f, sqlHashes.get(f)])));
    closures.set(key, hash);
    return hash;
  };
  const cached: S[] = [], run: S[] = [];
  // A scenario runs when its module's reach was touched (PRONTO-3760) or when the existing rules select it: the module
  // never drops a scenario they select, so one of an untouched module is only noted. A release's rehearsal and
  // SCENARIOS_ALL run every one, and so does anything git or the records cannot say.
  const untouched = byHand && !all && !reuse ? untouchedModules(appDir, scenarios) : new Map<string, string>();
  const pending: S[] = [];
  const records: Record<string, Record_> = Object.create(null);
  const diff = all || reuse ? null : changedFiles(root);
  const envNow = env();
  const declaredNow = declaredOf(declared());
  for (const s of scenarios) {
    const l = byHand ? last(s) : null;
    const exact = !all && l?.key === keyOf(s);
    if (reuse && exact) {
      cached.push(s);
      console.log(`- ${s.id}: cached, it was green on these inputs at ${l.at} (SCENARIOS_ALL=1 runs it)`);
      continue;
    }
    const verdict = exact ? true : all || reuse ? "" : !diff ? "git cannot say what changed since main" : !l ? "it has no record of a green run" : skippable(l, s, diff);
    if (verdict === true && l) { pending.push(s); records[s.id] = l; }
    else { run.push(s); if (!all && diff) console.log(`- ${s.id}: runs, ${verdict}${untouched.has(s.id) ? ` (module ${untouched.get(s.id)} untouched, but the existing rules select it)` : ""}`); }
  }

  // true: the asset graph may decide. A string names a mandatory run.
  function skippable(l: Record_, s: S, files: string[]): true | string {
    if (l.env !== envNow) return "its record is of another runner, schema, SLOW, Deno or shared scenario CUE";
    if (l.steps !== stepsOf(s)) return "its steps changed";
    const moved = siblingsMoved(l.declared, declaredNow);
    if (moved) return moved;
    const ctx: Concern = { reads: more.outside, live: more.live, inert: more.inert, client, derived: more.derived, sql: sqlFiles, cue };
    for (const f of files) {
      const c = fileConcern(f, l.served ?? [], ctx);
      if (c === null) continue;
      if (typeof c === "string") return c;
      if (!Object.keys(l.assets ?? {}).length) return `${c.client} is a client source and it recorded no asset`;
    }
    return true;
  }

  return {
    run,
    cached,
    // A page's request, and for a static asset the hash of its body, as the runner saw it.
    observe(id: string, method: string, path: string, body?: string) {
      const o = seen(id);
      o.served.add(`${method} ${path}`);
      if (method === "GET" && body && staticAsset.test(path.split("?")[0])) o.assets.set(path.split("?")[0], body);
    },
    // Only candidates for reuse enter the graph. Even on the same tree the
    // local stack can serve different bytes. Never follow a ledger path off this door.
    async verify(get: (path: string) => Promise<string | null>) {
      if (!pending.length) return;
      const assetsNow: Record<string, string | null> = Object.create(null);
      const steps = Object.fromEntries(pending.map(s => [s.id, stepsOf(s)]));
      for (const record of Object.values(records)) {
        for (const path of Object.keys(record.assets ?? {})) {
          if (Object.hasOwn(assetsNow, path)) continue;
          const asset = URL.parse(path, url);
          assetsNow[path] = asset?.origin === new URL(url).origin && asset.pathname === path && staticAsset.test(path)
            ? await get(path).catch(() => null) : null;
        }
      }
      const sqlNow = Object.fromEntries(pending.map(s => [s.id, sqlKey(records[s.id].served)]));
      const plan = scenarioInputs({ scenarios: pending, records, steps, assetsNow, backendNow, sqlNow });
      for (const s of pending) {
        const why = plan.why[s.id];
        if (why) {
          run.push(s);
          const cause = why[0].startsWith("asset ") ? JSON.parse(why[0].slice(6))[1] : why[0].split(" ")[0];
          console.log(`- ${s.id}: runs, impact graph: ${cause} → ${s.id}`);
        }
        else { cached.push(s); console.log(`- ${s.id}: cached, impact graph verified its inputs (SCENARIOS_ALL=1 runs it)`); }
      }
      pending.length = 0;
    },
    // Records the scenarios that ran green and forgets the ones that failed, but only on the tree the
    // run started from.
    commit(ran: string[], failed: string[]) {
      if (byHand) for (const id of failed) try { Deno.removeSync(recordOf(id)); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; }
      // A rehearsal's ledger (rehearsalPlan): a failed scenario loses its record at once, before any other check; a green one is written only
      // when ledgerDecision allows (the folder, commit and rehearsal named, HEAD that commit, the app folder clean, the tree unchanged).
      // Nothing of the ledger may throw: the runner commits before it writes its verdict, and a full disk or a refused id must not fail a release.
      const soft = (f: () => void) => { try { f(); } catch (e) { console.log(`scenarios: the rehearsal ledger is not written: ${e instanceof Error ? e.message : String(e)}`); } };
      const dir = Deno.env.get("SCENARIOS_LEDGER");
      // By hand the tree is read as ever; in ledger mode a failure to read it is nothing recorded green.
      let treeSame = false;
      const tree = () => fullTreeKey(root, env(), more);
      if (byHand) treeSame = tree() === before; else soft(() => { treeSame = tree() === before; });
      let plan: ReturnType<typeof ledgerDecision> | null = null;
      if (dir) soft(() => {
        plan = ledgerDecision({ commit: Deno.env.get("SCENARIOS_LEDGER_COMMIT"), rehearsal: Deno.env.get("SCENARIOS_LEDGER_REHEARSAL"), head: git(root, "rev-parse", "HEAD")?.trim() ?? null, clean: git(root, "status", "--porcelain", "-uall", "--", ".")?.trim() === "", treeSame, ran, failed });
        for (const id of plan.remove) soft(() => { try { Deno.removeSync(ledgerPath(dir, id)); } catch (e) { if (!(e instanceof Deno.errors.NotFound)) throw e; } });
        if (plan.skipped) console.log(`scenarios: the rehearsal ledger is not written: ${plan.skipped}`);
      });
      if (!treeSame) { console.log("scenarios: the tree changed during the run: no scenario is recorded green"); return; }
      if (byHand) Deno.mkdirSync(ledger, { recursive: true });
      for (const s of byHand ? scenarios.filter((x) => ran.includes(x.id) && !failed.includes(x.id)) : []) {
        const o = seen(s.id);
        const served = [...o.served].sort();
        const rec: Record_ = { key: keyOf(s), at: new Date().toISOString(), steps: stepsOf(s), env: envNow, ...(declaredNow ? { declared: declaredNow } : {}), served, assets: Object.fromEntries([...o.assets].sort()), backend: backendNow, sql: sqlKey(served) };
        const path = recordOf(s.id), tmp = `${path}.${crypto.randomUUID()}.tmp`;
        try {
          Deno.writeTextFileSync(tmp, JSON.stringify(rec), { createNew: true });
          Deno.renameSync(tmp, path);
        } catch (e) { try { Deno.removeSync(tmp); } catch { /* none left */ } throw e; }
      }
      const wrote = plan as ReturnType<typeof ledgerDecision> | null;
      if (dir && wrote && wrote.write.length) soft(() => {
        Deno.mkdirSync(dir, { recursive: true });
        for (const s of scenarios.filter((x) => wrote.write.includes(x.id))) soft(() => {
          const o = seen(s.id);
          const rec: LedgerRecord = { commit: Deno.env.get("SCENARIOS_LEDGER_COMMIT")!, tree: before, rehearsal: Deno.env.get("SCENARIOS_LEDGER_REHEARSAL")!, env: envNow, steps: stepsOf(s), served: [...o.served].sort(), assets: Object.fromEntries([...o.assets].sort()) };
          const path = ledgerPath(dir, s.id);
          try {
            Deno.writeTextFileSync(`${path}.tmp`, JSON.stringify(rec));
            Deno.renameSync(`${path}.tmp`, path);
          } catch (e) { try { Deno.removeSync(`${path}.tmp`); } catch { /* none left */ } throw e; }
        });
      });
    },
  };
}
