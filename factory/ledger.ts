// pronto-factory's cost ledger (factory/README.md): every Claude request in Claude Code's transcripts as one row in a SQLite database
// outside the repository, and the reports on it. What a row is and costs, and which issue it belongs to, is ledger.js.
//   ledger.ts ledger import [--since <date>] [--projects <dir>] [--db <file>]
//   ledger.ts ledger report --from <date> --to <date> [--by day|model|agent|issue|rule] [--json] [--prs [--repo <owner/name>]... [--refresh]] [--db <file>]
import { DatabaseSync } from "node:sqlite";
import { createHash } from "node:crypto";
import { basename, dirname, join } from "node:path";
import { dayOf, ledgerRow, keysIn, perMergedPr, promptOf, rowsOf, summarise } from "./ledger.js";

const HOME = Deno.env.get("HOME") ?? "";
const DEFAULT_PROJECTS = join(HOME, ".claude", "projects");
const DEFAULT_DB = join(Deno.env.get("XDG_CACHE_HOME") ?? join(HOME, ".cache"), "pronto", "factory", "ledger.sqlite");

// --- Reading transcripts ---

/** The lines of a file, one at a time, however long: a transcript line may hold a whole tool result. */
export async function* linesOf(path: string): AsyncGenerator<string> {
  const file = await Deno.open(path, { read: true });
  let rest = "";
  for await (const chunk of file.readable.pipeThrough(new TextDecoderStream())) {
    let from = 0;
    for (let at = chunk.indexOf("\n", from); at >= 0; at = chunk.indexOf("\n", from)) {
      yield rest + chunk.slice(from, at);
      rest = "";
      from = at + 1;
    }
    rest += chunk.slice(from);
  }
  if (rest) yield rest;
}

/** Every `*.jsonl` under a folder, subagents' included. */
export async function* walk(dir: string): AsyncGenerator<string> {
  const names: Deno.DirEntry[] = [];
  try {
    for await (const e of Deno.readDir(dir)) names.push(e);
  } catch {
    return;
  }
  names.sort((a, b) => (a.name < b.name ? -1 : 1));
  for (const e of names) {
    const p = join(dir, e.name);
    if (e.isDirectory) yield* walk(p);
    else if (e.isFile && e.name.endsWith(".jsonl")) yield p;
  }
}

/** The agent a transcript is of: `main` for a session's own, else the `agentType` of the `.meta.json` beside an `agent-*.jsonl`, else `agent`. */
export function agentOf(path: string): string {
  const name = basename(path);
  if (!name.startsWith("agent-")) return "main";
  try {
    const meta = JSON.parse(Deno.readTextFileSync(join(dirname(path), name.replace(/\.jsonl$/, ".meta.json"))));
    return typeof meta.agentType === "string" && meta.agentType ? meta.agentType : "agent";
  } catch {
    return "agent";
  }
}

/** A transcript's ledger rows: one per message id (the last record of it), each with its price and issue or reason. Streams the file. */
export async function scan(path: string, home: string, since: string | null = null) {
  const found = new Map<string, ReturnType<typeof rowsOf>[number]>();
  let promptKeys: string[] | null = null;
  for await (const line of linesOf(path)) {
    const isUser = promptKeys === null && line.includes('"type":"user"');
    if (!isUser && !(line.includes('"type":"assistant"') && line.includes('"usage"'))) continue;
    let rec;
    try {
      rec = JSON.parse(line);
    } catch {
      continue;
    }
    if (isUser) {
      const text = promptOf(rec);
      if (text !== null) promptKeys = keysIn(text);
      continue;
    }
    for (const r of rowsOf(rec)) found.set(r.id, r);
  }
  const ctx = { agent: agentOf(path), file: path, home, promptKeys: promptKeys ?? [] };
  const rows = [...found.values()].map((r) => ledgerRow(r, ctx));
  return since ? rows.filter((r) => r.day !== null && r.day >= since) : rows;
}

// --- The database ---

const SCHEMA = `
CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS files (path TEXT PRIMARY KEY, size INTEGER NOT NULL, mtime_ms INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS requests (
  id TEXT PRIMARY KEY, session TEXT, file TEXT NOT NULL, agent TEXT NOT NULL, ts TEXT, day TEXT, model TEXT,
  input INTEGER NOT NULL, output INTEGER NOT NULL, cache_read INTEGER NOT NULL, cache_5m INTEGER NOT NULL, cache_1h INTEGER NOT NULL,
  list_nano INTEGER NOT NULL, price_from TEXT, branch TEXT, issue TEXT, rule TEXT NOT NULL, reason TEXT
);
CREATE INDEX IF NOT EXISTS requests_day ON requests (day);
`;

export function open(path: string): DatabaseSync {
  Deno.mkdirSync(dirname(path), { recursive: true });
  const db = new DatabaseSync(path);
  db.exec("PRAGMA journal_mode = WAL");
  db.exec(SCHEMA);
  return db;
}

// What a row is made of: this module's rules and the prices. When either changes, every file is read again.
const logic = () =>
  createHash("sha256")
    .update(Deno.readTextFileSync(new URL("./ledger.js", import.meta.url)))
    .update(Deno.readTextFileSync(new URL("./prices.json", import.meta.url)))
    .digest("hex");

const UPSERT = `INSERT INTO requests (id, session, file, agent, ts, day, model, input, output, cache_read, cache_5m, cache_1h, list_nano, price_from, branch, issue, rule, reason)
VALUES (:id, :session, :file, :agent, :ts, :day, :model, :input, :output, :cache_read, :cache_5m, :cache_1h, :list_nano, :price_from, :branch, :issue, :rule, :reason)
ON CONFLICT(id) DO UPDATE SET session = excluded.session, file = excluded.file, agent = excluded.agent, ts = excluded.ts, day = excluded.day, model = excluded.model,
  input = excluded.input, output = excluded.output, cache_read = excluded.cache_read, cache_5m = excluded.cache_5m, cache_1h = excluded.cache_1h,
  list_nano = excluded.list_nano, price_from = excluded.price_from, branch = excluded.branch, issue = excluded.issue, rule = excluded.rule, reason = excluded.reason
WHERE excluded.output > requests.output OR (excluded.output = requests.output AND excluded.file >= requests.file)`;

type Row = Awaited<ReturnType<typeof scan>>[number];

function keep(db: DatabaseSync, rows: Row[]) {
  const put = db.prepare(UPSERT);
  for (const r of rows) {
    put.run({
      id: r.id, session: r.session, file: r.file, agent: r.agent, ts: r.ts, day: r.day, model: r.model, input: r.input, output: r.output,
      cache_read: r.cacheRead, cache_5m: r.cache5m, cache_1h: r.cache1h, list_nano: Math.round(r.listValue * 1e9), price_from: r.priceFrom,
      branch: r.branch, issue: r.issue, rule: r.rule, reason: r.reason,
    });
  }
}

/** Reads the transcripts under `projects` into the database at `dbPath`: a file whose size and mtime are as at its last import is skipped, and a
 * second import of the same files gives the same rows (the primary key is the message id). `since` (`YYYY-MM-DD`) leaves out files last written
 * before it and requests of earlier days. */
export async function importAll(projects: string, dbPath: string, since: string | null, log: (s: string) => void = () => {}) {
  const db = open(dbPath);
  const sha = logic();
  const seen = db.prepare("SELECT v FROM meta WHERE k = 'logic'").get() as { v: string } | undefined;
  if (seen && seen.v !== sha) {
    db.exec("DELETE FROM files");
    log("the ledger's rules or prices changed: every file is read again");
  }
  db.prepare("INSERT INTO meta (k, v) VALUES ('logic', ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(sha);
  const known = db.prepare("SELECT size, mtime_ms FROM files WHERE path = ?");
  const mark = db.prepare("INSERT INTO files (path, size, mtime_ms) VALUES (?, ?, ?) ON CONFLICT(path) DO UPDATE SET size = excluded.size, mtime_ms = excluded.mtime_ms");
  const stats = { files: 0, read: 0, unchanged: 0, old: 0, failed: 0, requests: 0 };
  for await (const path of walk(projects)) {
    stats.files++;
    const st = Deno.statSync(path);
    const mtime = st.mtime?.getTime() ?? 0;
    if (since && dayOf(mtime)! < since) {
      stats.old++;
      continue;
    }
    const was = known.get(path) as { size: number; mtime_ms: number } | undefined;
    if (was && was.size === st.size && was.mtime_ms === mtime) {
      stats.unchanged++;
      continue;
    }
    try {
      const rows = await scan(path, HOME, since);
      db.exec("BEGIN");
      keep(db, rows);
      mark.run(path, st.size, mtime);
      db.exec("COMMIT");
      stats.read++;
      stats.requests += rows.length;
    } catch (e) {
      try {
        db.exec("ROLLBACK");
      } catch { /* no transaction was open */ }
      stats.failed++;
      log(`could not read ${path}: ${(e as Error).message}`);
    }
    if (stats.read % 500 === 0 && stats.read) log(`${stats.read} files read`);
  }
  const total = db.prepare("SELECT COUNT(*) AS n FROM requests").get() as { n: number };
  db.close();
  return { ...stats, totalRequests: total.n };
}

// --- The report ---

/** The ledger rows of the days `from` to `to` (inclusive), in pages: memory stays flat however many rows there are. */
export function* rowsBetween(db: DatabaseSync, from: string, to: string) {
  const page = db.prepare(
    `SELECT rowid AS rid, day, agent, model, input, output, cache_read, cache_5m, cache_1h, list_nano, issue, rule, reason
     FROM requests WHERE day >= ? AND day <= ? AND rowid > ? ORDER BY rowid LIMIT 20000`,
  );
  let last = 0;
  for (;;) {
    const rows = page.all(from, to, last) as Record<string, string | number | null>[];
    if (!rows.length) return;
    for (const r of rows) {
      yield {
        day: r.day as string, agent: r.agent as string, model: r.model as string, input: r.input as number, output: r.output as number,
        cacheRead: r.cache_read as number, cache5m: r.cache_5m as number, cache1h: r.cache_1h as number, listValue: (r.list_nano as number) / 1e9,
        issue: r.issue as string | null, rule: r.rule as string, reason: r.reason as string | null,
      };
    }
    last = rows[rows.length - 1].rid as number;
  }
}

const money = (v: number) => "$" + v.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 2 });
const count = (v: number) => v.toLocaleString("en-US");

async function gh(args: string[]): Promise<string> {
  const o = await new Deno.Command("gh", { args, stdout: "piped", stderr: "piped" }).output();
  if (!o.success) throw new Error(`gh ${args.slice(0, 3).join(" ")}: ${new TextDecoder().decode(o.stderr).trim()}`);
  return new TextDecoder().decode(o.stdout);
}

/** The pull requests merged from `from` to `to` in `repos`, with the issue keys their title or branch name (cached for an hour per question). */
export async function mergedPrs(repos: string[], from: string, to: string, refresh: boolean) {
  const cache = join(dirname(DEFAULT_DB), `prs-${createHash("sha256").update([...repos, from, to].join("|")).digest("hex").slice(0, 16)}.json`);
  try {
    const c = JSON.parse(Deno.readTextFileSync(cache));
    if (!refresh && Date.now() - c.at < 3600_000) return c.prs as { repo: string; number: number; keys: string[]; merged: boolean }[];
  } catch { /* no usable cache */ }
  const lo = new Date(Date.parse(from + "T00:00:00Z") - 86400_000).toISOString().slice(0, 10);
  const hi = new Date(Date.parse(to + "T00:00:00Z") + 86400_000).toISOString().slice(0, 10);
  const prs = [];
  for (const repo of repos) {
    const list = JSON.parse(await gh(["pr", "list", "-R", repo, "--state", "merged", "--search", `merged:${lo}..${hi}`, "--json", "number,title,headRefName,mergedAt", "--limit", "1000"]));
    for (const p of list) {
      const day = dayOf(p.mergedAt);
      if (!day || day < from || day > to) continue;
      prs.push({ repo, number: p.number, keys: [...new Set([...keysIn(p.title), ...keysIn(p.headRefName)])], merged: true });
    }
  }
  Deno.mkdirSync(dirname(cache), { recursive: true });
  Deno.writeTextFileSync(cache, JSON.stringify({ at: Date.now(), prs }));
  return prs;
}

function flag(args: string[], name: string): string | null {
  const i = args.indexOf(name);
  return i >= 0 && i + 1 < args.length && !args[i + 1].startsWith("--") ? args[i + 1] : null;
}
function flags(args: string[], name: string): string[] {
  return args.flatMap((a, i) => (a === name && i + 1 < args.length ? [args[i + 1]] : []));
}
const isDay = (s: string | null): s is string => !!s && /^\d{4}-\d{2}-\d{2}$/.test(s) && !Number.isNaN(Date.parse(s));

export async function main(args: string[]): Promise<number> {
  const [group, verb, ...rest] = args;
  const dbPath = flag(rest, "--db") ?? DEFAULT_DB;
  if (group !== "ledger" || (verb !== "import" && verb !== "report")) {
    console.error("usage: pronto-factory ledger import [--since <date>]\n       pronto-factory ledger report --from <date> --to <date> [--by day|model|agent|issue|rule] [--json] [--prs [--repo <owner/name>]...]");
    return 2;
  }
  if (verb === "import") {
    const since = flag(rest, "--since");
    if (since !== null && !isDay(since)) {
      console.error("--since takes a date, YYYY-MM-DD");
      return 2;
    }
    const t0 = Date.now();
    const s = await importAll(flag(rest, "--projects") ?? DEFAULT_PROJECTS, dbPath, since, (m) => console.error(m));
    console.log(`files ${count(s.files)}: read ${count(s.read)}, unchanged ${count(s.unchanged)}, before --since ${count(s.old)}, failed ${count(s.failed)}; requests written ${count(s.requests)}; in the ledger ${count(s.totalRequests)}; ${Math.round((Date.now() - t0) / 1000)} s`);
    return s.failed ? 1 : 0;
  }
  const from = flag(rest, "--from");
  const to = flag(rest, "--to");
  const by = flag(rest, "--by") ?? "day";
  if (!isDay(from) || !isDay(to) || from > to) {
    console.error("report needs --from <date> and --to <date> (YYYY-MM-DD, America/Sao_Paulo days, both included)");
    return 2;
  }
  const db = open(dbPath);
  let sum;
  try {
    sum = summarise(rowsBetween(db, from, to), by);
  } catch (e) {
    console.error((e as Error).message);
    return 2;
  }
  db.close();
  let pr = null;
  if (rest.includes("--prs")) {
    let repos = flags(rest, "--repo");
    if (!repos.length) repos = (Deno.env.get("PRONTO_FACTORY_REPOS") ?? "").split(",").map((s) => s.trim()).filter(Boolean);
    if (!repos.length) repos = [(JSON.parse(await gh(["repo", "view", "--json", "nameWithOwner"])).nameWithOwner as string)];
    const prs = await mergedPrs(repos, from, to, rest.includes("--refresh"));
    pr = { repos, ...perMergedPr(sum.byIssue, prs) };
  }
  if (rest.includes("--json")) {
    console.log(JSON.stringify({ from, to, ...sum, prs: pr }, null, 2));
    return 0;
  }
  const t = sum.total;
  console.log(`${from} to ${to} (America/Sao_Paulo), by ${by}`);
  console.log(`requests ${count(t.requests)}   list value ${money(t.listValue)}`);
  console.log(`tokens: input ${count(t.input)}, output ${count(t.output)}, cache read ${count(t.cacheRead)}, cache write 5m ${count(t.cache5m)}, 1h ${count(t.cache1h)}`);
  console.log(`list value with an issue: ${(sum.withIssue * 100).toFixed(1)}%`);
  console.log("");
  for (const g of sum.groups) console.log(`${g.key.padEnd(44)} ${count(g.requests).padStart(10)} requests ${money(g.listValue).padStart(13)}`);
  const issues = by === "issue" ? [] : sum.byIssue.slice(0, 10);
  if (issues.length) {
    console.log("\nper issue (top 10):");
    for (const i of issues) console.log(`${i.issue.padEnd(44)} ${money(i.listValue).padStart(13)}`);
  }
  if (pr) {
    console.log(`\ncost per merged PR (${pr.repos.join(", ")}): ${pr.merged} merged, ${pr.finished} finished issues with spend in the window, ${money(pr.spend)} on them` + (pr.perPr === null ? ", no merged PR" : `, ${money(pr.perPr)} each`));
  }
  return 0;
}

if (import.meta.main) Deno.exit(await main(Deno.args));
