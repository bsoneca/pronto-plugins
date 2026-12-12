// pronto-factory's cost ledger (factory/README.md): every Claude request in Claude Code's transcripts as one row in a SQLite database
// outside the repository, and the reports on it. What a row is and costs, and which issue it belongs to, is ledger.js.
//   ledger.ts ledger import [--since <date>] [--projects <dir>] [--db <file>]
//   ledger.ts ledger report --from <date> --to <date> [--by day|model|agent|issue|rule] [--json] [--prs [--repo <owner/name>]... [--refresh]] [--db <file>]
import { DatabaseSync } from "node:sqlite";
import { createHash } from "node:crypto";
import { basename, dirname, join } from "node:path";
import { attemptActive, attemptMove, attemptStale, meter as meterRules } from "./meter.js";
import { dayOf, fallbackHopsOf, keysIn, ledgerRow, perMergedPr, promptOf, reflogBranchAt, rowsOf, splitSpendByToolKeys, summarise, summariseCompute, toolCallKeysOf } from "./ledger.js";

const HOME = Deno.env.get("HOME") ?? "";
const DEFAULT_PROJECTS = join(HOME, ".claude", "projects");
const DEFAULT_DB = join(Deno.env.get("XDG_CACHE_HOME") ?? join(HOME, ".cache"), "pronto", "factory", "ledger.sqlite");

// --- Reading transcripts ---

/** The longest line read, in characters: a longer one is skipped, not held in memory. */
export const MAX_LINE = 64 * 1024 * 1024;

/** The lines of a file, one at a time, however long up to `max`: a transcript line may hold a whole tool result. A longer line is skipped
 * (its rest is read and dropped) and `onSkip` is called for it. */
export async function* linesOf(path: string, onSkip: () => void = () => {}, max = MAX_LINE): AsyncGenerator<string> {
  const file = await Deno.open(path, { read: true });
  let rest = "";
  let skipping = false;
  for await (const chunk of file.readable.pipeThrough(new TextDecoderStream())) {
    let from = 0;
    for (let at = chunk.indexOf("\n", from); at >= 0; at = chunk.indexOf("\n", from)) {
      if (skipping) {
        skipping = false;
        onSkip();
      } else if (rest.length + at - from > max) onSkip();
      else yield rest + chunk.slice(from, at);
      rest = "";
      from = at + 1;
    }
    if (!skipping) {
      rest += chunk.slice(from);
      if (rest.length > max) {
        rest = "";
        skipping = true;
      }
    }
  }
  if (skipping) onSkip();
  else if (rest) yield rest;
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

/** Reads `git reflog --date=unix --format="%gd%x09%gs"` for `cwd` (cached per import). Returns [] when `cwd` is not a git repo. */
async function readGitReflog(cwd: string, cache: Map<string, string[]>): Promise<string[]> {
  if (!cwd) return [];
  const hit = cache.get(cwd);
  if (hit) return hit;
  let lines: string[] = [];
  try {
    const out = await new Deno.Command("git", {
      args: ["-C", cwd, "-c", "log.showSignature=false", "-c", "safe.bareRepository=explicit", "reflog", "--date=unix", "--format=%gd%x09%gs"],
      stdout: "piped",
      stderr: "null",
    }).output();
    if (out.success) {
      lines = new TextDecoder().decode(out.stdout).split(/\r?\n/).filter(Boolean);
    }
  } catch { /* git unavailable or not a repo */ }
  cache.set(cwd, lines);
  return lines;
}

/** A transcript's ledger rows: one per message id (the last record of it), each with its price, reflog/cwd/tool attribution, and optional multi-issue shares. */
export async function scan(
  path: string,
  home: string,
  since: string | null = null,
  stats: { skipped: number } = { skipped: 0 },
  reflogCache: Map<string, string[]> = new Map(),
) {
  const found = new Map<string, ReturnType<typeof rowsOf>[number]>();
  const hopsById = new Map<string, { model: string | null; category: string | null }[]>();
  let promptKeys: string[] | null = null;
  const toolKeys = new Set<string>();
  for await (const line of linesOf(path, () => stats.skipped++)) {
    const maybeUser = promptKeys === null && line.includes('"type":"user"');
    const maybeFallback = line.includes('"type":"assistant"') && line.includes('"fallback"');
    const maybeTool = line.includes('"type":"assistant"') && line.includes('"tool_use"');
    if (!maybeUser && !maybeFallback && !maybeTool && !(line.includes('"type":"assistant"') && line.includes('"usage"'))) continue;
    let rec;
    try {
      rec = JSON.parse(line);
    } catch {
      continue;
    }
    if (rec?.type === "user") {
      const text = promptKeys === null ? promptOf(rec) : null;
      if (text !== null) promptKeys = keysIn(text);
      continue;
    }
    if (maybeTool) {
      for (const k of toolCallKeysOf(rec)) toolKeys.add(k);
    }
    const mid = typeof rec?.message?.id === "string" ? rec.message.id : null;
    const extraHops = mid ? (hopsById.get(mid) ?? []) : [];
    for (const r of rowsOf(rec, extraHops)) found.set(r.id, r);
    if (mid && maybeFallback) {
      const hops = fallbackHopsOf(rec);
      if (hops.length) hopsById.set(mid, [...extraHops, ...hops]);
    }
  }
  const agent = agentOf(path);
  const tkList = [...toolKeys];
  const rows = [];
  for (const r of found.values()) {
    let reflogBranch: string | null = null;
    const detached = !r.branch || r.branch === "HEAD";
    if (detached && r.cwd && r.ts) {
      const tsMs = Date.parse(r.ts);
      if (Number.isFinite(tsMs)) {
        const lines = await readGitReflog(r.cwd, reflogCache);
        reflogBranch = reflogBranchAt(lines, tsMs);
      }
    }
    const row = ledgerRow(r, { agent, file: path, home, promptKeys: promptKeys ?? [], toolKeys: tkList, reflogBranch });
    let shares: { issue: string; rule: string; listValue: number }[] = [];
    if (!row.issue && row.rule !== "unpriced" && tkList.length >= 2) {
      shares = splitSpendByToolKeys(row.listValue, tkList);
      row.rule = "tool split";
      row.reason = null;
    }
    rows.push({ ...row, shares });
  }
  return since ? rows.filter((r) => r.day === null || r.day >= since) : rows;
}

// --- The database ---

const SCHEMA = `
CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS files (path TEXT PRIMARY KEY, size INTEGER NOT NULL, mtime_ms INTEGER NOT NULL, since TEXT);
CREATE TABLE IF NOT EXISTS requests (
  id TEXT PRIMARY KEY, session TEXT, file TEXT NOT NULL, agent TEXT NOT NULL, ts TEXT, day TEXT, model TEXT,
  input INTEGER NOT NULL, output INTEGER NOT NULL, cache_read INTEGER NOT NULL, cache_5m INTEGER NOT NULL, cache_1h INTEGER NOT NULL,
  list_nano INTEGER NOT NULL, cash_nano INTEGER NOT NULL DEFAULT 0, price_from TEXT, branch TEXT, issue TEXT, rule TEXT NOT NULL, reason TEXT
);
CREATE INDEX IF NOT EXISTS requests_day ON requests (day);
CREATE INDEX IF NOT EXISTS requests_session ON requests (session);
CREATE TABLE IF NOT EXISTS allocations (
  request_id TEXT NOT NULL, issue TEXT NOT NULL, list_nano INTEGER NOT NULL, rule TEXT NOT NULL,
  PRIMARY KEY (request_id, issue)
);
CREATE INDEX IF NOT EXISTS allocations_issue ON allocations (issue);
CREATE TABLE IF NOT EXISTS attempts (
  key TEXT NOT NULL, n INTEGER NOT NULL, kind TEXT NOT NULL,
  started TEXT NOT NULL, ended TEXT,
  cap_usd REAL NOT NULL, claude_cost_usd REAL,
  session TEXT, exit INTEGER, reason TEXT, pr INTEGER, head TEXT, pushed_head TEXT,
  cpu_sec REAL, gib_sec REAL,
  PRIMARY KEY (key, n, kind)
);
CREATE INDEX IF NOT EXISTS attempts_key ON attempts (key);
CREATE TABLE IF NOT EXISTS runs (
  run_id TEXT PRIMARY KEY, issue TEXT NOT NULL, key_hash TEXT NOT NULL UNIQUE,
  cap_attempt REAL NOT NULL, cap_issue REAL NOT NULL, cap_week REAL NOT NULL,
  created TEXT NOT NULL, removed TEXT, stopped INTEGER NOT NULL DEFAULT 0, stop_reason TEXT, stopped_at TEXT
);
CREATE INDEX IF NOT EXISTS runs_issue ON runs (issue);
CREATE TABLE IF NOT EXISTS calls (
  id INTEGER PRIMARY KEY AUTOINCREMENT, run_id TEXT NOT NULL, issue TEXT NOT NULL, ts TEXT NOT NULL, model TEXT, path TEXT,
  status INTEGER, usd_nano INTEGER NOT NULL, source TEXT NOT NULL, error TEXT,
  input INTEGER, output INTEGER, cache_read INTEGER, cache_5m INTEGER, cache_1h INTEGER
);
CREATE INDEX IF NOT EXISTS calls_run ON calls (run_id);
CREATE INDEX IF NOT EXISTS calls_issue ON calls (issue);
CREATE INDEX IF NOT EXISTS calls_ts ON calls (ts);
CREATE TABLE IF NOT EXISTS reservations (
  id INTEGER PRIMARY KEY AUTOINCREMENT, run_id TEXT NOT NULL, issue TEXT NOT NULL, ts TEXT NOT NULL, model TEXT, path TEXT, worst_nano INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS reservations_run ON reservations (run_id);
CREATE INDEX IF NOT EXISTS reservations_issue ON reservations (issue);
`;

/** The database file and the two files WAL mode keeps beside it, readable by the owner alone (they hold branch names and working folders). */
export function lock(path: string) {
  for (const p of [path, path + "-wal", path + "-shm"]) {
    try {
      Deno.chmodSync(p, 0o600);
    } catch { /* not there (yet) */ }
  }
}

export function open(path: string): DatabaseSync {
  Deno.mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
  const db = new DatabaseSync(path);
  db.exec("PRAGMA busy_timeout = 30000");
  db.exec("PRAGMA journal_mode = WAL");
  db.exec(SCHEMA);
  // a database made before `since` was kept per file: its files are read again
  if (!(db.prepare("PRAGMA table_info(files)").all() as { name: string }[]).some((c) => c.name === "since")) {
    db.exec("ALTER TABLE files ADD COLUMN since TEXT");
    db.exec("DELETE FROM files");
  }
  const reqCols = (db.prepare("PRAGMA table_info(requests)").all() as { name: string }[]).map((c) => c.name);
  if (!reqCols.includes("cash_nano")) db.exec("ALTER TABLE requests ADD COLUMN cash_nano INTEGER NOT NULL DEFAULT 0");
  const attCols = (db.prepare("PRAGMA table_info(attempts)").all() as { name: string }[]).map((c) => c.name);
  if (!attCols.includes("cpu_sec")) db.exec("ALTER TABLE attempts ADD COLUMN cpu_sec REAL");
  if (!attCols.includes("gib_sec")) db.exec("ALTER TABLE attempts ADD COLUMN gib_sec REAL");
  if (!attCols.includes("pushed_head")) db.exec("ALTER TABLE attempts ADD COLUMN pushed_head TEXT");
  if (!attCols.includes("claude_started")) db.exec("ALTER TABLE attempts ADD COLUMN claude_started INTEGER");
  // The meter's attempt ledger (PRONTO-3374): the state an attempt is in, the run it belongs to, and its last sign of life. A row with no `state`
  // is an attempt the Mac recorded, whole. One active attempt per issue: a unique partial index, so a second open cannot be written at all.
  for (const [col, type] of [["state", "TEXT"], ["run_id", "TEXT"], ["seen", "TEXT"]]) {
    if (!attCols.includes(col)) db.exec(`ALTER TABLE attempts ADD COLUMN ${col} ${type}`);
  }
  // The run's upstream (PRONTO-3671): which model API the meter relays its calls to. Every run a database held before it was
  // kept went to Anthropic, so the default is that and no row is rewritten.
  const runCols = (db.prepare("PRAGMA table_info(runs)").all() as { name: string }[]).map((c) => c.name);
  if (!runCols.includes("upstream")) db.exec(`ALTER TABLE runs ADD COLUMN upstream TEXT NOT NULL DEFAULT '${meterRules.state.upstreamDefault}'`);
  // The output tokens a local call reserved against the run's `outputTokens` cap while it is in flight (null for a call that reserves dollars only).
  const resCols = (db.prepare("PRAGMA table_info(reservations)").all() as { name: string }[]).map((c) => c.name);
  if (!resCols.includes("max_tokens")) db.exec("ALTER TABLE reservations ADD COLUMN max_tokens INTEGER");
  // The model an implement attempt ran on (PRONTO-3671): code-route counts a local model's failures, so the next run asks which.
  if (!attCols.includes("model")) db.exec("ALTER TABLE attempts ADD COLUMN model TEXT");
  db.exec("DROP INDEX IF EXISTS attempts_one_active");
  db.exec(`CREATE UNIQUE INDEX attempts_one_active ON attempts (key) WHERE state IN (${meterRules.attempts.active.map((s: string) => `'${s}'`).join(", ")})`);
  lock(path);
  return db;
}

export interface AttemptRecord {
  key: string;
  n: number;
  kind: "implement" | "fix" | "review";
  started: string;
  ended: string | null;
  cap_usd: number;
  claude_cost_usd: number | null;
  session: string | null;
  exit: number | null;
  reason: string | null;
  pr: number | null;
  head: string | null;
  pushed_head?: string | null;
  cpu_sec?: number | null;
  gib_sec?: number | null;
  /** 1 once the job's `claude` was about to start, 0 when the attempt failed before that; null when not known (older rows, reviews), which counts as started. */
  claude_started?: number | null;
  /** The model the attempt's `claude` ran on (null when not known: older rows, reviews). */
  model?: string | null;
}

/** Inserts or updates one factory job attempt in the ledger database. */
export function recordAttempt(db: DatabaseSync, a: AttemptRecord) {
  db.prepare(
    `INSERT INTO attempts (key, n, kind, started, ended, cap_usd, claude_cost_usd, session, exit, reason, pr, head, pushed_head, cpu_sec, gib_sec, claude_started, model)
     VALUES (:key, :n, :kind, :started, :ended, :cap_usd, :claude_cost_usd, :session, :exit, :reason, :pr, :head, :pushed_head, :cpu_sec, :gib_sec, :claude_started, :model)
     ON CONFLICT(key, n, kind) DO UPDATE SET
       started = excluded.started, ended = excluded.ended, cap_usd = excluded.cap_usd,
       claude_cost_usd = excluded.claude_cost_usd, session = excluded.session, exit = excluded.exit,
       reason = excluded.reason, pr = excluded.pr, head = excluded.head, pushed_head = excluded.pushed_head,
       cpu_sec = excluded.cpu_sec, gib_sec = excluded.gib_sec, claude_started = excluded.claude_started, model = excluded.model`,
  ).run({
    key: a.key, n: a.n, kind: a.kind, started: a.started, ended: a.ended,
    cap_usd: a.cap_usd, claude_cost_usd: a.claude_cost_usd, session: a.session,
    exit: a.exit, reason: a.reason, pr: a.pr, head: a.head, pushed_head: a.pushed_head ?? null,
    cpu_sec: a.cpu_sec ?? null, gib_sec: a.gib_sec ?? null, claude_started: a.claude_started ?? null, model: a.model ?? null,
  });
}

/** Returns all recorded attempts for `key`, ordered by start time then attempt number. */
export function attemptsForKey(db: DatabaseSync, key: string): AttemptRecord[] {
  return db.prepare(
    `SELECT key, n, kind, started, ended, cap_usd, claude_cost_usd, session, exit, reason, pr, head, pushed_head, cpu_sec, gib_sec, claude_started, model
     FROM attempts WHERE key = ? ORDER BY started, n`,
  ).all(key) as unknown as AttemptRecord[];
}

/** Joins `attempts` with transcript ledger totals per session for issue reporting and 5% cost comparison.
 * Filters by America/Sao_Paulo day (`dayOf(started)`), matching the rest of the ledger. */
export function attemptsSummary(db: DatabaseSync, from: string, to: string) {
  const rows = db.prepare(
    `SELECT a.key, a.n, a.kind, a.started, a.ended, a.cap_usd, a.claude_cost_usd, a.session, a.exit, a.reason, a.pr, a.head, a.cpu_sec, a.gib_sec,
            COALESCE((SELECT SUM(r.list_nano) FROM requests r WHERE r.session = a.session), 0) AS ledger_nano
     FROM attempts a
     ORDER BY a.key, a.n, a.kind`,
  ).all() as Record<string, string | number | null>[];
  return rows.filter((r) => {
    const d = dayOf(r.started as string);
    return d !== null && d >= from && d <= to;
  }).map((r) => {
    const ledgerUsd = Number(r.ledger_nano ?? 0) / 1e9;
    const claudeUsd = r.claude_cost_usd === null ? null : Number(r.claude_cost_usd);
    const denom = claudeUsd !== null ? Math.max(claudeUsd, ledgerUsd) : 0;
    const diffRatio = claudeUsd !== null ? (denom === 0 ? 0 : Math.abs(claudeUsd - ledgerUsd) / denom) : null;
    return {
      key: r.key as string,
      n: Number(r.n),
      kind: r.kind as string,
      started: r.started as string,
      ended: r.ended as string | null,
      capUsd: Number(r.cap_usd),
      claudeCostUsd: claudeUsd,
      ledgerCostUsd: ledgerUsd,
      diffRatio,
      within5Pct: diffRatio !== null ? diffRatio <= 0.05 : null,
      session: r.session as string | null,
      exit: r.exit === null ? null : Number(r.exit),
      reason: r.reason as string | null,
      pr: r.pr === null ? null : Number(r.pr),
      head: r.head as string | null,
      cpuSec: r.cpu_sec === null ? null : Number(r.cpu_sec),
      gibSec: r.gib_sec === null ? null : Number(r.gib_sec),
    };
  });
}

// --- The meter's tables (PRONTO-3361): runs (a run key and its caps), calls (what each call settled at) and reservations (calls in flight).
// Money is kept in whole nano-dollars, so sums never carry float residue; the meter service (meter.ts) is the only writer. ---

const NANO = 1e9;
const nano = (usd: number) => Math.round(usd * NANO);

export interface MeterRun {
  runId: string;
  issue: string;
  /** Which model API the meter relays this run's calls to (PRONTO-3671), bound at registration and never changed after. */
  upstream: string;
  caps: { attempt: number; issue: number; week: number };
  stopped: boolean;
  stopReason: string | null;
  stoppedAt: string | null;
  removed: string | null;
}

interface RunRow {
  run_id: string; issue: string; cap_attempt: number; cap_issue: number; cap_week: number; upstream: string;
  removed: string | null; stopped: number; stop_reason: string | null; stopped_at: string | null;
}

const runOf = (r: RunRow): MeterRun => ({
  runId: r.run_id, issue: r.issue, upstream: r.upstream, caps: { attempt: r.cap_attempt, issue: r.cap_issue, week: r.cap_week },
  stopped: r.stopped === 1, stopReason: r.stop_reason, stoppedAt: r.stopped_at, removed: r.removed,
});

const RUN_COLS = "run_id, issue, cap_attempt, cap_issue, cap_week, upstream, removed, stopped, stop_reason, stopped_at";

/** Registers a run and the hash of its key, bound to the upstream its calls go to. `created` for a new run, `same` when the run exists with the same key hash and
 * upstream, `upstream` when it exists with the same key but another upstream (a run does not change its mind mid-flight), `conflict` when it exists with another
 * key (the key is never replaced) or the key already belongs to another run. */
export function registerRun(
  db: DatabaseSync, run: { runId: string; issue: string; keyHash: string; upstream?: string; caps: { attempt: number; issue: number; week: number } }, now: string,
): "created" | "same" | "upstream" | "conflict" {
  const upstream = run.upstream ?? meterRules.state.upstreamDefault;
  const have = db.prepare("SELECT key_hash, removed, upstream FROM runs WHERE run_id = ?").get(run.runId) as { key_hash: string; removed: string | null; upstream: string } | undefined;
  if (have) {
    if (have.key_hash !== run.keyHash || have.removed !== null) return "conflict";
    return have.upstream === upstream ? "same" : "upstream";
  }
  if (db.prepare("SELECT 1 AS x FROM runs WHERE key_hash = ?").get(run.keyHash)) return "conflict";
  db.prepare("INSERT INTO runs (run_id, issue, key_hash, cap_attempt, cap_issue, cap_week, upstream, created) VALUES (?, ?, ?, ?, ?, ?, ?, ?)")
    .run(run.runId, run.issue, run.keyHash, run.caps.attempt, run.caps.issue, run.caps.week, upstream, now);
  return "created";
}

/** Takes a run's key out of use (its calls stay). False when the run is unknown or already removed. */
export function removeRunKey(db: DatabaseSync, runId: string, now: string): boolean {
  return Number(db.prepare("UPDATE runs SET removed = ? WHERE run_id = ? AND removed IS NULL").run(now, runId).changes) === 1;
}

/** The live run holding a key hash, or null (unknown, or its key removed). */
export function runByKeyHash(db: DatabaseSync, keyHash: string): MeterRun | null {
  const r = db.prepare(`SELECT ${RUN_COLS} FROM runs WHERE key_hash = ? AND removed IS NULL`).get(keyHash) as RunRow | undefined;
  return r ? runOf(r) : null;
}

export function getRun(db: DatabaseSync, runId: string): MeterRun | null {
  const r = db.prepare(`SELECT ${RUN_COLS} FROM runs WHERE run_id = ?`).get(runId) as RunRow | undefined;
  return r ? runOf(r) : null;
}

/** Marks a run stopped (the first reason stays). The controller watches this and deletes the run's actors. */
export function markStopped(db: DatabaseSync, runId: string, reason: string, now: string) {
  db.prepare("UPDATE runs SET stopped = 1, stop_reason = ?, stopped_at = ? WHERE run_id = ? AND stopped = 0").run(reason, now, runId);
}

type Scoped = { attempt: number; issue: number; week: number };

/** A run's settled and in-flight dollars per scope: `attempt` is the run's own, `issue` every run of its issue, `week` every call since `weekFrom` (ISO time). */
export function figures(db: DatabaseSync, run: { runId: string; issue: string }, weekFrom: string, exceptReservation?: number): { settled: Scoped; inflight: Scoped } {
  const one = (sql: string, ...a: (string | number)[]) => Number((db.prepare(sql).get(...a) as { n: number | null }).n ?? 0) / NANO;
  const except = exceptReservation ?? -1;
  return {
    settled: {
      attempt: one("SELECT SUM(usd_nano) AS n FROM calls WHERE run_id = ?", run.runId),
      issue: one("SELECT SUM(usd_nano) AS n FROM calls WHERE issue = ?", run.issue),
      week: one("SELECT SUM(usd_nano) AS n FROM calls WHERE ts >= ?", weekFrom),
    },
    inflight: {
      attempt: one("SELECT SUM(worst_nano) AS n FROM reservations WHERE run_id = ? AND id != ?", run.runId, except),
      issue: one("SELECT SUM(worst_nano) AS n FROM reservations WHERE issue = ? AND id != ?", run.issue, except),
      week: one("SELECT SUM(worst_nano) AS n FROM reservations WHERE ts >= ? AND id != ?", weekFrom, except),
    },
  };
}

/** Holds `worst` dollars for a call in flight; its id. */
export function reserve(db: DatabaseSync, run: { runId: string; issue: string }, worst: number, model: string | null, path: string, now: string, maxTokens: number | null = null): number {
  const r = db.prepare("INSERT INTO reservations (run_id, issue, ts, model, path, worst_nano, max_tokens) VALUES (?, ?, ?, ?, ?, ?, ?)").run(run.runId, run.issue, now, model, path, nano(worst), maxTokens);
  return Number(r.lastInsertRowid);
}

export interface CallRecord {
  usd: number;
  source: "usage" | "worst" | "none";
  status: number | null;
  error?: string | null;
  usage?: { input: number; output: number; cacheRead: number; cache5m: number; cache1h: number } | null;
}

/** Settles a reservation into a call row (one transaction); false when it was already settled. */
export function settleReservation(db: DatabaseSync, id: number, call: CallRecord, now: string): boolean {
  const r = db.prepare("SELECT run_id, issue, model, path FROM reservations WHERE id = ?").get(id) as { run_id: string; issue: string; model: string | null; path: string } | undefined;
  if (!r) return false;
  const u = call.usage;
  db.exec("BEGIN IMMEDIATE");
  try {
    db.prepare(
      `INSERT INTO calls (run_id, issue, ts, model, path, status, usd_nano, source, error, input, output, cache_read, cache_5m, cache_1h)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
    ).run(r.run_id, r.issue, now, r.model, r.path, call.status, nano(call.usd), call.source, call.error ?? null, u?.input ?? null, u?.output ?? null, u?.cacheRead ?? null, u?.cache5m ?? null, u?.cache1h ?? null);
    db.prepare("DELETE FROM reservations WHERE id = ?").run(id);
    db.exec("COMMIT");
  } catch (e) {
    db.exec("ROLLBACK");
    throw e;
  }
  return true;
}

/** Settles every reservation left over from a process that died with calls in flight, at its worst case (it never reported); how many. */
export function settleOrphans(db: DatabaseSync, now: string): number {
  const ids = db.prepare("SELECT id, worst_nano, max_tokens FROM reservations").all() as { id: number; worst_nano: number; max_tokens: number | null }[];
  for (const o of ids) {
    // A local call that reserved output tokens settles them as spent: the run's token cap never gets them back.
    const usage = o.max_tokens === null ? null : { input: 0, output: Number(o.max_tokens), cacheRead: 0, cache5m: 0, cache1h: 0 };
    settleReservation(db, o.id, { usd: Number(o.worst_nano) / NANO, source: "worst", status: null, error: "meter restarted before the call settled", usage }, now);
  }
  return ids.length;
}

/** How many calls a run has settled. */
export function callCount(db: DatabaseSync, runId: string): number {
  return Number((db.prepare("SELECT COUNT(*) AS n FROM calls WHERE run_id = ?").get(runId) as { n: number }).n);
}

/** What a run's settled calls add up to: its call count and its summed output tokens (PRONTO-3671's bound on a run whose
 * calls cost no dollars; a call that reported no usage counts nothing). */
export function runTokens(db: DatabaseSync, runId: string): { calls: number; outputTokens: number } {
  const r = db.prepare("SELECT COUNT(*) AS n, COALESCE(SUM(output), 0) AS out FROM calls WHERE run_id = ?").get(runId) as { n: number; out: number };
  return { calls: Number(r.n), outputTokens: Number(r.out) };
}

/** A run's output tokens: `settled` (summed over its calls) and `reserved` (the `max_tokens` of its calls in flight): what PRONTO-3671's
 * `outputTokens` cap is admitted against, so calls in flight together cannot jointly pass it. `exceptReservation` leaves one call out (the caller's own). */
export function runTokenFigures(db: DatabaseSync, runId: string, exceptReservation = -1): { settled: number; reserved: number } {
  const settled = Number((db.prepare("SELECT COALESCE(SUM(output), 0) AS n FROM calls WHERE run_id = ?").get(runId) as { n: number }).n);
  const reserved = Number((db.prepare("SELECT COALESCE(SUM(max_tokens), 0) AS n FROM reservations WHERE run_id = ? AND id != ?").get(runId, exceptReservation) as { n: number }).n);
  return { settled, reserved };
}

/** How many of a run's calls are settled and how many are still in flight (reserved, unsettled): what PRONTO-3671's call cap is
 * admitted against, so parallel calls cannot jointly pass it. */
export function runCallCounts(db: DatabaseSync, runId: string): { settled: number; inflight: number } {
  const settled = Number((db.prepare("SELECT COUNT(*) AS n FROM calls WHERE run_id = ?").get(runId) as { n: number }).n);
  const inflight = Number((db.prepare("SELECT COUNT(*) AS n FROM reservations WHERE run_id = ?").get(runId) as { n: number }).n);
  return { settled, inflight };
}

/** The account's last recorded rate-limit headers (kept in `meta`), or `{}`. */
export function getRatelimit(db: DatabaseSync): Record<string, string> {
  const r = db.prepare("SELECT v FROM meta WHERE k = 'ratelimit'").get() as { v: string } | undefined;
  return r ? JSON.parse(r.v) : {};
}

export function setRatelimit(db: DatabaseSync, headers: Record<string, string>) {
  if (Object.keys(headers).length === 0) return;
  db.prepare("INSERT INTO meta (k, v) VALUES ('ratelimit', ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(JSON.stringify(headers));
}

/** A session's ledger total at list price, in dollars (0 when none of its requests were imported). */
export function sessionListUsd(db: DatabaseSync, session: string): number {
  const r = db.prepare("SELECT COALESCE(SUM(list_nano), 0) AS n FROM requests WHERE session = ?").get(session) as { n: number };
  return Number(r.n) / 1e9;
}

// A factory attempt's transcripts are copied by the host into `<projects>/factory-<KEY>-<n>/` (an implement or fix attempt) or
// `<projects>/factory-<KEY>-review-<n>-<role>/` (a review pass). Where the host put a file is what ties it to an attempt: the
// `sessionId` inside a transcript is written by the sandboxed agent and proves nothing.
const FACTORY_FOLDER = /\/factory-([A-Za-z]+-\d+)-(review-|fix-)?(\d+)(?:-(?:code|security))?\//;

/** What the factory spent, at list price, from the attempts table and the transcripts the host placed in factory folders.
 * Interactive transcripts (any other folder) are the owner's own work and never count.
 * Each attempt is charged the largest of: its ledger total by folder, its recorded `claude_cost_usd`, and, when it ended
 * abnormally (claude was started, and there is no session or a non-zero exit with no cost: timeout, eviction, OOM, unreadable output), its `cap_usd`.
 * A transcript folder with no attempt row is charged its ledger total.
 * `issueSpent` covers the attempts and folders of `key`; `weekSpent` covers every factory attempt that started, and every
 * orphan folder request dated, within `weekFrom`..`today` (inclusive). */
export function spendForCaps(db: DatabaseSync, key: string, weekFrom: string, today: string): { issueSpent: number; weekSpent: number } {
  const unit = (k: string, kind: string, n: number) => `${k.toUpperCase()}|${kind}|${n}`;
  type Folder = { key: string; all: number; inWindow: number };
  const folders = new Map<string, Folder>();
  const files = db.prepare("SELECT file, day, SUM(list_nano) AS n FROM requests WHERE file LIKE '%/factory-%' GROUP BY file, day").all() as { file: string; day: string | null; n: number }[];
  for (const f of files) {
    const m = FACTORY_FOLDER.exec(f.file);
    if (!m) continue;
    const u = unit(m[1], m[2] === "review-" ? "review" : m[2] === "fix-" ? "fix" : "implement", Number(m[3]));
    const e = folders.get(u) ?? { key: m[1].toUpperCase(), all: 0, inWindow: 0 };
    e.all += Number(f.n);
    if (f.day !== null && f.day >= weekFrom && f.day <= today) e.inWindow += Number(f.n);
    folders.set(u, e);
  }
  const rows = db.prepare("SELECT key, n, kind, started, cap_usd, claude_cost_usd, session, exit, claude_started FROM attempts").all() as {
    key: string; n: number; kind: string; started: string; cap_usd: number; claude_cost_usd: number | null; session: string | null; exit: number | null; claude_started: number | null;
  }[];
  let issue = 0;
  let week = 0;
  const seen = new Set<string>();
  const K = key.toUpperCase();
  for (const a of rows) {
    const u = unit(a.key, a.kind, a.n);
    seen.add(u);
    const abnormal = a.claude_started !== 0 && (a.session === null || (a.exit !== null && a.exit !== 0 && a.claude_cost_usd === null));
    const nano = Math.max(folders.get(u)?.all ?? 0, Math.round((a.claude_cost_usd ?? 0) * 1e9), abnormal ? Math.round(a.cap_usd * 1e9) : 0);
    if (a.key.toUpperCase() === K) issue += nano;
    const day = dayOf(a.started);
    if (day !== null && day >= weekFrom && day <= today) week += nano;
  }
  for (const [u, f] of folders) {
    if (seen.has(u)) continue;
    if (f.key === K) issue += f.all;
    week += f.inWindow;
  }
  return { issueSpent: issue / 1e9, weekSpent: week / 1e9 };
}

/** How many requests have no timestamp: they belong to no day, so no report window holds them. */
export function undated(db: DatabaseSync): number {
  return (db.prepare("SELECT COUNT(*) AS n FROM requests WHERE day IS NULL").get() as { n: number }).n;
}

// What a row is made of: this module's rules, its scanner, and the prices. When any changes, every file is read again.
const logic = () =>
  createHash("sha256")
    .update(Deno.readTextFileSync(new URL("./ledger.js", import.meta.url)))
    .update(Deno.readTextFileSync(new URL("./ledger.ts", import.meta.url)))
    .update(Deno.readTextFileSync(new URL("./prices.json", import.meta.url)))
    .digest("hex");

const UPSERT = `INSERT INTO requests (id, session, file, agent, ts, day, model, input, output, cache_read, cache_5m, cache_1h, list_nano, cash_nano, price_from, branch, issue, rule, reason)
VALUES (:id, :session, :file, :agent, :ts, :day, :model, :input, :output, :cache_read, :cache_5m, :cache_1h, :list_nano, :cash_nano, :price_from, :branch, :issue, :rule, :reason)
ON CONFLICT(id) DO UPDATE SET session = excluded.session, file = excluded.file, agent = excluded.agent, ts = excluded.ts, day = excluded.day, model = excluded.model,
  input = excluded.input, output = excluded.output, cache_read = excluded.cache_read, cache_5m = excluded.cache_5m, cache_1h = excluded.cache_1h,
  list_nano = excluded.list_nano, cash_nano = excluded.cash_nano, price_from = excluded.price_from, branch = excluded.branch, issue = excluded.issue, rule = excluded.rule, reason = excluded.reason
WHERE excluded.output > requests.output OR (excluded.output = requests.output AND excluded.file >= requests.file)`;

type Row = Awaited<ReturnType<typeof scan>>[number];

function keep(db: DatabaseSync, rows: Row[]) {
  const put = db.prepare(UPSERT);
  const delAlloc = db.prepare("DELETE FROM allocations WHERE request_id = ?");
  const putAlloc = db.prepare("INSERT INTO allocations (request_id, issue, list_nano, rule) VALUES (?, ?, ?, ?)");
  for (const r of rows) {
    const res = put.run({
      id: r.id, session: r.session, file: r.file, agent: r.agent, ts: r.ts, day: r.day, model: r.model, input: r.input, output: r.output,
      cache_read: r.cacheRead, cache_5m: r.cache5m, cache_1h: r.cache1h, list_nano: Math.round(r.listValue * 1e9), cash_nano: Math.round((r.cash ?? 0) * 1e9), price_from: r.priceFrom,
      branch: r.branch, issue: r.issue, rule: r.rule, reason: r.reason,
    }) as { changes?: number };
    if ((res?.changes ?? 0) > 0) {
      delAlloc.run(r.id);
      for (const s of r.shares ?? []) {
        putAlloc.run(r.id, s.issue, Math.round(s.listValue * 1e9), s.rule);
      }
    }
  }
}

/** Reads the transcripts under `projects` into the database at `dbPath`: a file whose size and mtime are as at its last import is skipped, and a
 * second import of the same files gives the same rows (the primary key is the message id). `since` (`YYYY-MM-DD`) leaves out files last written
 * before it and requests of earlier days; the `since` a file was read with is kept, and a later import with an earlier or no `since` reads it
 * again. */
export async function importAll(projects: string, dbPath: string, since: string | null, log: (s: string) => void = () => {}) {
  const db = open(dbPath);
  const sha = logic();
  const seen = db.prepare("SELECT v FROM meta WHERE k = 'logic'").get() as { v: string } | undefined;
  if (seen && seen.v !== sha) {
    db.exec("DELETE FROM files");
    log("the ledger's rules or prices changed: every file is read again");
  }
  db.prepare("INSERT INTO meta (k, v) VALUES ('logic', ?) ON CONFLICT(k) DO UPDATE SET v = excluded.v").run(sha);
  const known = db.prepare("SELECT size, mtime_ms, since FROM files WHERE path = ?");
  const mark = db.prepare("INSERT INTO files (path, size, mtime_ms, since) VALUES (?, ?, ?, ?) ON CONFLICT(path) DO UPDATE SET size = excluded.size, mtime_ms = excluded.mtime_ms, since = excluded.since");
  const stats = { files: 0, read: 0, unchanged: 0, old: 0, failed: 0, skippedLines: 0, requests: 0 };
  const reflogCache = new Map<string, string[]>();
  for await (const path of walk(projects)) {
    stats.files++;
    const st = Deno.statSync(path);
    const mtime = st.mtime?.getTime() ?? 0;
    if (since && dayOf(mtime)! < since) {
      stats.old++;
      continue;
    }
    const was = known.get(path) as { size: number; mtime_ms: number; since: string | null } | undefined;
    // read before, unchanged, and with every row this import wants: with no `since`, or one no later than this one's
    if (was && was.size === st.size && was.mtime_ms === mtime && (was.since === null || (since !== null && was.since <= since))) {
      stats.unchanged++;
      continue;
    }
    try {
      const lines = { skipped: 0 };
      const rows = await scan(path, HOME, since, lines, reflogCache);
      db.exec("BEGIN IMMEDIATE");
      keep(db, rows);
      mark.run(path, st.size, mtime, since);
      db.exec("COMMIT");
      stats.read++;
      stats.skippedLines += lines.skipped;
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
  const dateless = undated(db);
  lock(dbPath);
  db.close();
  return { ...stats, totalRequests: total.n, undated: dateless };
}

// --- The report ---

/** The ledger rows of the days `from` to `to` (inclusive), in pages: memory stays flat however many rows there are.
 * Requests split across multiple issues via `allocations` yield one entry per share with exact nano-dollar sum and request count preserved. */
export function* rowsBetween(db: DatabaseSync, from: string, to: string) {
  const page = db.prepare(
    `SELECT rowid AS rid, id, day, agent, model, input, output, cache_read, cache_5m, cache_1h, list_nano, cash_nano, issue, rule, reason
     FROM requests WHERE day >= ? AND day <= ? AND rowid > ? ORDER BY rowid LIMIT 20000`,
  );
  const allocsFor = db.prepare("SELECT issue, list_nano, rule FROM allocations WHERE request_id = ? ORDER BY issue");
  let last = 0;
  for (;;) {
    const rows = page.all(from, to, last) as Record<string, string | number | null>[];
    if (!rows.length) return;
    for (const r of rows) {
      const allocs = allocsFor.all(r.id as string) as { issue: string; list_nano: number; rule: string }[];
      if (allocs.length > 0) {
        for (let i = 0; i < allocs.length; i++) {
          const a = allocs[i];
          yield {
            day: r.day as string, agent: r.agent as string, model: r.model as string,
            input: i === 0 ? (r.input as number) : 0, output: i === 0 ? (r.output as number) : 0,
            cacheRead: i === 0 ? (r.cache_read as number) : 0, cache5m: i === 0 ? (r.cache_5m as number) : 0, cache1h: i === 0 ? (r.cache_1h as number) : 0,
            listValue: Number(a.list_nano) / 1e9, cash: i === 0 ? Number(r.cash_nano ?? 0) / 1e9 : 0,
            issue: a.issue, rule: a.rule, reason: null, requestWeight: i === 0 ? 1 : 0,
          };
        }
      } else {
        yield {
          day: r.day as string, agent: r.agent as string, model: r.model as string, input: r.input as number, output: r.output as number,
          cacheRead: r.cache_read as number, cache5m: r.cache_5m as number, cache1h: r.cache_1h as number,
          listValue: (r.list_nano as number) / 1e9, cash: (Number(r.cash_nano ?? 0)) / 1e9,
          issue: r.issue as string | null, rule: r.rule as string, reason: r.reason as string | null,
        };
      }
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

const PR_LIMIT = 1000;

/** The pull requests merged from `from` to `to` in `repos`, with the issue keys their title or branch name (cached for an hour per question,
 * in a file beside the database at `dbPath`). */
export async function mergedPrs(repos: string[], from: string, to: string, refresh: boolean, dbPath: string = DEFAULT_DB) {
  const cache = join(dirname(dbPath), `prs-${createHash("sha256").update([...repos, from, to].join("|")).digest("hex").slice(0, 16)}.json`);
  try {
    const c = JSON.parse(Deno.readTextFileSync(cache));
    if (!refresh && Date.now() - c.at < 3600_000) return c.prs as { repo: string; number: number; keys: string[]; merged: boolean }[];
  } catch { /* no usable cache */ }
  const lo = new Date(Date.parse(from + "T00:00:00Z") - 86400_000).toISOString().slice(0, 10);
  const hi = new Date(Date.parse(to + "T00:00:00Z") + 86400_000).toISOString().slice(0, 10);
  const prs = [];
  for (const repo of repos) {
    const list = JSON.parse(await gh(["pr", "list", "-R", repo, "--state", "merged", "--search", `merged:${lo}..${hi}`, "--json", "number,title,headRefName,mergedAt", "--limit", String(PR_LIMIT)]));
    if (list.length >= PR_LIMIT) console.error(`gh returned ${PR_LIMIT} pull requests for ${repo}, its limit: some merged in the window may be missing`);
    for (const p of list) {
      const day = dayOf(p.mergedAt);
      if (!day || day < from || day > to) continue;
      prs.push({ repo, number: p.number, keys: [...new Set([...keysIn(p.title), ...keysIn(p.headRefName)])], merged: true });
    }
  }
  Deno.mkdirSync(dirname(cache), { recursive: true, mode: 0o700 });
  Deno.writeTextFileSync(cache, JSON.stringify({ at: Date.now(), prs }), { mode: 0o600 });
  Deno.chmodSync(cache, 0o600);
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
    console.log(`files ${count(s.files)}: read ${count(s.read)}, unchanged ${count(s.unchanged)}, before --since ${count(s.old)}, failed ${count(s.failed)}; lines over 64 MiB skipped ${count(s.skippedLines)}; requests written ${count(s.requests)}; in the ledger ${count(s.totalRequests)}, ${count(s.undated)} undated; ${Math.round((Date.now() - t0) / 1000)} s`);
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
  const dateless = undated(db);
  const allAttempts = attemptsSummary(db, from, to);
  const attempts = by === "issue" ? allAttempts : [];
  const compute = summariseCompute(allAttempts);
  db.close();
  let pr = null;
  if (rest.includes("--prs")) {
    let repos = flags(rest, "--repo");
    if (!repos.length) repos = (Deno.env.get("PRONTO_FACTORY_REPOS") ?? "").split(",").map((s) => s.trim()).filter(Boolean);
    if (!repos.length) repos = [(JSON.parse(await gh(["repo", "view", "--json", "nameWithOwner"])).nameWithOwner as string)];
    const prs = await mergedPrs(repos, from, to, rest.includes("--refresh"), dbPath);
    pr = { repos, ...perMergedPr(sum.total.listValue, sum.byIssue, prs) };
  }
  if (rest.includes("--json")) {
    console.log(JSON.stringify({ from, to, ...sum, undated: dateless, attempts, compute, prs: pr }, null, 2));
    return 0;
  }
  const t = sum.total;
  console.log(`${from} to ${to} (America/Sao_Paulo), by ${by}`);
  console.log(`requests ${count(t.requests)}   list value ${money(t.listValue)}`);
  if (t.cash > 0) console.log(`cash (metered, separate from list value): ${money(t.cash)}`);
  if (compute.cpuSec > 0 || compute.gibSec > 0) console.log(`compute: ${compute.cpuSec.toFixed(1)} CPU-s, ${compute.gibSec.toFixed(1)} GiB-s`);
  console.log(`tokens: input ${count(t.input)}, output ${count(t.output)}, cache read ${count(t.cacheRead)}, cache write 5m ${count(t.cache5m)}, 1h ${count(t.cache1h)}`);
  console.log(`list value with an issue: ${(sum.withIssue * 100).toFixed(1)}%`);
  if (dateless) console.log(`undated: ${count(dateless)} requests have no timestamp and are in no window (unpriced, list value 0)`);
  console.log("");
  for (const g of sum.groups) console.log(`${g.key.padEnd(44)} ${count(g.requests).padStart(10)} requests ${money(g.listValue).padStart(13)}`);
  const issues = by === "issue" ? [] : sum.byIssue.slice(0, 10);
  if (issues.length) {
    console.log("\nper issue (top 10):");
    for (const i of issues) console.log(`${i.issue.padEnd(44)} ${money(i.listValue).padStart(13)}`);
  }
  if (attempts.length) {
    console.log("\nattempts:");
    for (const a of attempts) {
      const c = a.claudeCostUsd === null ? "n/a" : money(a.claudeCostUsd);
      const l = money(a.ledgerCostUsd);
      const drift = a.diffRatio === null ? "" : ` (${(a.diffRatio * 100).toFixed(1)}% diff${a.within5Pct ? "" : " >5%"})`;
      const prTxt = a.pr ? ` PR #${a.pr}` : "";
      console.log(`${a.key} #${a.n} ${a.kind.padEnd(9)} exit=${a.exit ?? "?"} claude=${c} ledger=${l}${drift}${prTxt}`);
    }
  }
  if (pr) {
    console.log(`\ncost per merged PR (${pr.repos.join(", ")}): all ${money(pr.total)} in the window over ${pr.merged} merged` + (pr.perPr === null ? ", no merged PR" : `, ${money(pr.perPr)} each`));
    console.log(`  on merged issues only: ${money(pr.onFinished)} on ${pr.finished} issues` + (pr.perPrFinished === null ? "" : `, ${money(pr.perPrFinished)} per merged PR`));
  }
  return 0;
}

if (import.meta.main) Deno.exit(await main(Deno.args));


// --- The attempt ledger (PRONTO-3374): the meter's attempts, with the run lock. Transitions are meter.js `attemptMove` (facts in meter.cue). ---

export interface AttemptRow {
  key: string; n: number; kind: string; state: string | null; runId: string | null; started: string; ended: string | null; capUsd: number;
  claudeCostUsd: number | null; session: string | null; exit: number | null; reason: string | null; pr: number | null; head: string | null;
  pushedHead: string | null; cpuSec: number | null; gibSec: number | null; claudeStarted: number | null; seen: string | null;
}

const ATTEMPT_COLS = "key, n, kind, state, run_id, started, ended, cap_usd, claude_cost_usd, session, exit, reason, pr, head, pushed_head, cpu_sec, gib_sec, claude_started, seen";

type AttemptSql = Record<string, string | number | null>;
const attemptOf = (r: AttemptSql): AttemptRow => ({
  key: r.key as string, n: Number(r.n), kind: r.kind as string, state: r.state as string | null, runId: r.run_id as string | null, started: r.started as string,
  ended: r.ended as string | null, capUsd: Number(r.cap_usd), claudeCostUsd: r.claude_cost_usd === null ? null : Number(r.claude_cost_usd), session: r.session as string | null,
  exit: r.exit === null ? null : Number(r.exit), reason: r.reason as string | null, pr: r.pr === null ? null : Number(r.pr), head: r.head as string | null,
  pushedHead: r.pushed_head as string | null, cpuSec: r.cpu_sec === null ? null : Number(r.cpu_sec), gibSec: r.gib_sec === null ? null : Number(r.gib_sec),
  claudeStarted: r.claude_started === null ? null : Number(r.claude_started), seen: r.seen as string | null,
});

export function getAttempt(db: DatabaseSync, key: string, n: number): AttemptRow | null {
  const r = db.prepare(`SELECT ${ATTEMPT_COLS} FROM attempts WHERE key = ? AND n = ? ORDER BY kind LIMIT 1`).get(key, n) as AttemptSql | undefined;
  return r ? attemptOf(r) : null;
}

/** Every attempt of an issue, oldest first (the Mac's rows too). */
export function listAttempts(db: DatabaseSync, key: string): AttemptRow[] {
  return (db.prepare(`SELECT ${ATTEMPT_COLS} FROM attempts WHERE key = ? ORDER BY started, n`).all(key) as AttemptSql[]).map(attemptOf);
}

/** Every active attempt of every issue (open, running or publishing), newest first: what the controller asks to tell a live run from a dead one. */
export function listActiveAttempts(db: DatabaseSync): AttemptRow[] {
  const rows = db.prepare(`SELECT ${ATTEMPT_COLS} FROM attempts WHERE state IN (${meterRules.attempts.active.map(() => "?").join(", ")}) ORDER BY started DESC, key`).all(...meterRules.attempts.active) as AttemptSql[];
  return rows.map(attemptOf);
}

/** The issue's active attempt (open, running or publishing), or null. */
export function activeAttempt(db: DatabaseSync, key: string): AttemptRow | null {
  const r = db.prepare(`SELECT ${ATTEMPT_COLS} FROM attempts WHERE key = ? AND state IN (${meterRules.attempts.active.map(() => "?").join(", ")})`).get(key, ...meterRules.attempts.active) as AttemptSql | undefined;
  return r ? attemptOf(r) : null;
}

/**
 * Opens an attempt for an issue: the run lock. `opened` with the new row (state `open`, number one past the issue's highest); `held` with the active attempt
 * when one is there and not stale. An active attempt that has gone `staleAfterS` without a sign of life is ended `failed` (the controller that held it is
 * gone) and the new one opens: `takenOver` carries its number, and the old attempt's run is marked stopped at once, so the relay refuses its calls (402) and a
 * controller that is only slow aborts its live phase. An open for the run that already holds the issue's lock is `same` (a retry after a lost answer), with the
 * existing row. The unique partial index is the last word: a clash it raises is `held` too.
 */
export function openAttempt(
  db: DatabaseSync, a: { issue: string; kind: string; runId: string; capUsd: number }, now: string,
): { result: "opened"; attempt: AttemptRow; takenOver: number | null } | { result: "held"; attempt: AttemptRow } | { result: "same"; attempt: AttemptRow } {
  db.exec("BEGIN IMMEDIATE");
  try {
    let takenOver: number | null = null;
    const held = activeAttempt(db, a.issue);
    if (held) {
      if (held.runId === a.runId) {
        db.exec("ROLLBACK");
        return { result: "same", attempt: held };
      }
      if (!attemptStale(held.seen ?? held.started, now)) {
        db.exec("ROLLBACK");
        return { result: "held", attempt: held };
      }
      db.prepare("UPDATE attempts SET state = 'failed', ended = ?, seen = ?, exit = COALESCE(exit, ?), reason = ? WHERE key = ? AND n = ? AND kind = ?")
        .run(now, now, meterRules.attempts.takeoverExit, `ended by the meter: no sign of life for ${meterRules.attempts.staleAfterS} s (the controller is gone)`, held.key, held.n, held.kind);
      if (held.runId) markStopped(db, held.runId, `attempt ${held.n} lost its lock: no sign of life`, now);
      takenOver = held.n;
    }
    const next = Number((db.prepare("SELECT MAX(n) AS n FROM attempts WHERE key = ?").get(a.issue) as { n: number | null }).n ?? 0) + 1;
    db.prepare("INSERT INTO attempts (key, n, kind, started, ended, cap_usd, state, run_id, seen) VALUES (?, ?, ?, ?, NULL, ?, ?, ?, ?)")
      .run(a.issue, next, a.kind, now, a.capUsd, meterRules.attempts.initial, a.runId, now);
    db.exec("COMMIT");
    return { result: "opened", attempt: getAttempt(db, a.issue, next) as AttemptRow, takenOver };
  } catch (e) {
    try { db.exec("ROLLBACK"); } catch { /* already over */ }
    if (/UNIQUE constraint failed/.test(String((e as Error).message))) {
      const held = activeAttempt(db, a.issue);
      if (held) return { result: "held", attempt: held };
    }
    throw e;
  }
}

/**
 * Moves an attempt to `to` (meter.js `attemptMove`: the table's moves only, a terminal state final), setting the fields the move carries (ledger column names) and, for a
 * terminal state, `ended`. `moved` with the row; `refused` with the move's status and error, `unknown` for no such attempt.
 */
export function moveAttempt(
  db: DatabaseSync, key: string, n: number, to: string, fields: Record<string, string | number | null>, now: string,
): { result: "moved"; attempt: AttemptRow } | { result: "refused"; status: number; error: unknown; attempt: AttemptRow } | { result: "unknown" } {
  const have = getAttempt(db, key, n);
  if (!have || have.state === null) return { result: "unknown" };
  const verdict = attemptMove(have.state, to) as { ok: boolean; status?: number; error?: unknown };
  if (!verdict.ok) return { result: "refused", status: verdict.status ?? 409, error: verdict.error, attempt: have };
  const cols = Object.keys(fields);
  const sets = ["state = ?", "seen = ?", ...(attemptActive(to) ? [] : ["ended = ?"]), ...cols.map((c) => `${c} = ?`)];
  const vals: (string | number | null)[] = [to, now, ...(attemptActive(to) ? [] : [now]), ...cols.map((c) => fields[c])];
  db.prepare(`UPDATE attempts SET ${sets.join(", ")} WHERE key = ? AND n = ? AND kind = ?`).run(...vals, key, n, have.kind);
  return { result: "moved", attempt: getAttempt(db, key, n) as AttemptRow };
}

/** A sign of life from an active attempt's controller; false when it is not active (or unknown). */
export function touchAttempt(db: DatabaseSync, key: string, n: number, now: string): boolean {
  const states = meterRules.attempts.active;
  return Number(db.prepare(`UPDATE attempts SET seen = ? WHERE key = ? AND n = ? AND state IN (${states.map(() => "?").join(", ")})`).run(now, key, n, ...states).changes) === 1;
}

/** A sign of life from the attempt holding a run (a status poll of it), when there is one. */
export function touchRunAttempt(db: DatabaseSync, runId: string, now: string) {
  const states = meterRules.attempts.active;
  db.prepare(`UPDATE attempts SET seen = ? WHERE run_id = ? AND state IN (${states.map(() => "?").join(", ")})`).run(now, runId, ...states);
}

/** The finished attempts that have a run, as `{ runId, ended }`: whose transcript folders the retention sweep decides on. */
export function finishedRuns(db: DatabaseSync): { runId: string; ended: string }[] {
  const states = meterRules.attempts.terminal;
  return (db.prepare(`SELECT run_id, ended FROM attempts WHERE run_id IS NOT NULL AND ended IS NOT NULL AND state IN (${states.map(() => "?").join(", ")})`).all(...states) as { run_id: string; ended: string }[])
    .map((r) => ({ runId: r.run_id, ended: r.ended }));
}
