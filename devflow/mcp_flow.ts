// The flow's read-only MCP server (change 4c of the flow metrics sprint): `now`, `why`, `stats` and `whatif`, the verbs of `board.ts` that only read, offered to Claude Code over stdio as
// tools (mcp.ts stays the Plane proxy, a second entry of the repository's .mcp.json). It reimplements nothing: the figures are flowread.ts `flowReadsOf` (the one read `flow` makes, with its
// caps), flowsnap.ts `snapshotOf`, whatif.js `whatIfsOf` and `parseWhatIf`, and now.ts's `nowData`, `whyPrData` and `prStateOf`; the credentials are the CLI's (gh's own login, and the board's
// token from PLANE_TOKEN or Secret Manager through spec.ts `tokenOf`). A client says what to read and nothing more: no path, no command, no free text goes past a check below.
//   mcp_flow.ts <repo>
//
// What the server promises, each held by a case (tests/unit/devflow_mcp.cue):
//   - it writes nothing: no board write (the tools are handed the board's read methods alone), no gh call but a read, no file of its own (its cache is in memory). The reads it makes through `flow`'s code do fill
//     what they fill for the CLI: the pull request event cache `flow` keeps, and, for every Plane read, the `call-N` token files and the `down-until` breaker under ~/.cache/pronto/devflow/plane-calls (plane.ts);
//   - every input is checked before anything is read: `repo` is one of the flow's prs.repos, `days` a whole number of 1 to 90, a pull request `owner/repo#n` of those repos, an issue key `^[A-Z]+-\d+$`
//     of the flow's project, a what-if goes through `parseWhatIf` and its refusal is the answer;
//   - what a result or an error says passes `safe()` and `redact()`: no token, no home directory, no path, and an error is its class name (and Plane's status code, never its body);
//   - the reads are those of `flow`, with its caps, kept for `CACHE_MS` for each (repo, days) and shared while in flight, so concurrent calls make one read; the board's activity reads are kept for the server's life in
//     one in-memory cache, by issue and `updated_at` (a changed issue is read again, an unchanged one never), so a read that Plane's 429 stopped goes on from what it had;
//   - what a stranger can write (a check's or a label's name on a pull request from a fork) reaches a client as `other` unless it is a check of the flow's prs.checks or a label the flow knows.
import { type Board } from "./board/board.ts";
import { cmd } from "../intents/shell.ts";
import { issueReplay } from "./replay.js";
import { ageOf, stuckOf } from "./flow.js";
import { type FlowReadCtx, type FlowReadOpts, flowReadsOf } from "./flowread.ts";
import { type FlowReads, snapshotOf } from "./flowsnap.ts";
import { ghOr, lastCommitIn, nowData, nowPrs, prRefs, prStateOf, safe, verdictLine, whyPrData } from "./now.ts";
import { prHistory } from "./events.ts";
import { prFacts } from "./prs.ts";
import { contextOf, gateOf, idleNow, pace, type Pace, type ReadCache, waits } from "./queue.ts";
import { adapterOf, type DevFlow, devflowOf, tokenOf } from "./spec.ts";
import { parseWhatIf, whatIfParams, whatIfsOf } from "./whatif.js";

/** How long a read is kept for the next call. */
export const CACHE_MS = 5 * 60000;
/** The cache holds this many reads at most (each is a whole window's events). */
const MAX_SLOTS = 8;
/** The GraphQL points one server may spend in an hour: `flow` caps a run at 1000, and each new (repo, days) key is a run. */
export const POINT_BUDGET = 3000;
/** What a read in flight counts for until it says what it spent. */
const RESERVE = 1000;
const HOUR = 3600000;
/** A read that finds GitHub with fewer points left than this shuts the server's reads for the hour. */
const FEW_LEFT = 500;
/** The longest window a client may ask for. */
export const MAX_DAYS = 90;
/** `why` shows this many of a history's newest events, and says how many older ones it cut. */
export const MAX_HISTORY = 50;
/** `now` keeps a claim it read (`holder:`) this long: a claim comment does not change an issue's `updated_at`, so that answer must not outlive it for ever. It is the settle time of queue.ts, and long enough
 * for a read cut short by a 429 to go on: at one read every 1.3 s, 10 minutes are some 460 reads. The Ready and Review times (`ready:`, `entered:`) are kept for the server's life: a state move changes `updated_at`. */
export const NOW_CACHE_MS = 10 * 60000;
/** The notes a result carries at most; the rest is counted. */
export const MAX_NOTES = 20;
/** The labels of a pull request the flow knows (flow.js `noAutomerge`): any other is a stranger's word. */
const KNOWN_LABELS = ["no-automerge"];
const REPO = /^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/;
const PR_REF = /^([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)#(\d{1,7})$/;
const KEY = /^[A-Z]+-\d{1,7}$/;

type Gh = typeof ghOr;
type Json = unknown;
export type ReadsOf = (c: FlowReadCtx, o: FlowReadOpts) => Promise<FlowReads>;

/** What the server reads on: the flow and its repository's path, the board (null with no token; it throws when the board cannot be reached), gh, the one read `flow` makes, the clock, release-cron's state
 * directory, the token or tokens to keep out of anything said, and the cache's clock and lifetime. */
export type Deps = {
  flow: DevFlow;
  repo: string;
  board: () => Promise<{ board: ReadBoard; project: string } | null>;
  /** Called when the board answers 401 or 403: the kept board is dropped, so the next call signs in again (a rotated token works). */
  forget?: () => void;
  /** How the activity reads of `now` and of the flow's reads are spaced (default queue.ts `pace`). */
  pace?: Pace;
  gh?: Gh;
  readsOf?: ReadsOf;
  now?: () => Date;
  runs?: string;
  secrets?: () => string[];
  cacheMs?: number;
  /** The GraphQL points this server may spend on GitHub in an hour, over every key it reads (default POINT_BUDGET). */
  pointBudget?: number;
  /** The git runner of an issue's last commit (default: git itself). */
  git?: typeof cmd;
};

/** What a tool may call of the board: its reads. A write is not on it, so no tool can make one. */
export type ReadBoard = Pick<Board, "states" | "labels" | "modulesByIssue" | "issues" | "issue" | "comments" | "links" | "stateMoves">;

/** Whether a board error is Plane's 401 or 403 (a token it no longer takes). */
const AUTH = /^(?:plane|github) \w+ \S+: (401|403)\b/;

/** `b`'s read methods alone, each told apart when Plane refuses the token (`onAuth`); `gate`, when given, spaces the reads that cost a call an issue (comments and activity). */
export function readOnly(b: ReadBoard, onAuth?: () => void, gate?: () => Promise<void>): ReadBoard {
  // deno-lint-ignore no-explicit-any
  const watch = <A extends any[], R>(f: (...a: A) => Promise<R>, paced = false) => async (...a: A): Promise<R> => {
    try {
      if (paced) await gate?.();
      return await f(...a);
    } catch (e) {
      if (AUTH.test(String((e as Error)?.message ?? ""))) onAuth?.();
      throw e;
    }
  };
  return {
    states: watch((p: string) => b.states(p)),
    labels: watch((p: string) => b.labels(p)),
    modulesByIssue: watch((p: string) => b.modulesByIssue(p)),
    issues: watch((p: string, light?: boolean) => b.issues(p, light)),
    issue: watch((k: string) => b.issue(k)),
    links: watch((p: string, i: string) => b.links(p, i)),
    comments: watch((p: string, i: string) => b.comments(p, i), true),
    ...(b.stateMoves ? { stateMoves: watch((p: string, i: string) => b.stateMoves!(p, i), true) } : {}),
  };
}

/** A refusal whose message is the server's own words: it is shown as it is. Every other error is shown by its class name. */
export class Refuse extends Error {}
/** The refusal of a read the hour's GraphQL points no longer allow. */
class Spent extends Refuse {}

/** Anything a result says that could be a secret or a place: each of `secrets`, a GitHub or bearer token, and the home directory. (Paths in free lines are `scrubLine`'s.) */
export function redact(s: string, secrets: string[] = []): string {
  let o = s;
  for (const t of secrets) if (t.length >= 4) o = o.split(t).join("<secret>");
  const home = Deno.env.get("HOME");
  if (home && home.length > 1) o = o.split(home).join("~");
  return o
    .replace(/\b(?:gh[pousr]_|github_pat_)[A-Za-z0-9_]{16,}/g, "<secret>")
    .replace(/\b(Bearer|token|Basic)\s+[A-Za-z0-9._~+/=-]{8,}/gi, "$1 <secret>")
    .replace(/\bplane_api_[A-Za-z0-9]+/gi, "<secret>");
}

/** A line a reader wrote (an `unavailable` entry): no control character, no secret, no path, at most 200 characters. */
export function scrubLine(s: unknown, secrets: string[] = []): string {
  return unpath(redact(safe(s), secrets)).slice(0, 200);
}

/** A path (`/a/b`, `~/a`) after a space, a quote, a bracket or `=` is `<path>`: a place on this machine is nobody's to read. */
export const unpath = (s: string) => s.replace(/(^|[\s"'(=])(?:~\/|\/)[\w.@%+~-]+(?:\/[\w.@%+~-]+)*/g, "$1<path>");

/** A thrown error as the client sees it: the class name, and Plane's status code when its message names one; never the message (a path, a body, a token). */
export function errText(e: unknown): string {
  const name = e instanceof Error ? e.name : "Error";
  const code = /^(?:plane|github) \w+ \S+: ([1-5]\d\d)\b/.exec(String((e as Error)?.message ?? ""))?.[1];
  return `${/^[A-Za-z][A-Za-z0-9]{0,40}$/.test(name) ? name : "Error"}${code ? ` (HTTP ${code})` : ""}`;
}

const clean = (s: unknown) => String(s).replace(/[^A-Za-z0-9_.:#/=-]/g, "?").slice(0, 40);

// --- Inputs ---

function onlyKeys(a: Record<string, unknown>, keys: string[]) {
  for (const k of Object.keys(a)) if (!keys.includes(k)) throw new Refuse(`unknown argument ${clean(k)} (the arguments are ${keys.join(", ") || "none"})`);
}

function repoOf(d: Deps, v: unknown): string | null {
  if (v === undefined) return null;
  if (typeof v !== "string" || !REPO.test(v)) throw new Refuse("repo is owner/name");
  if (!d.flow.prs.repos.includes(v)) throw new Refuse(`repo ${clean(v)} is none of the flow's prs.repos (${d.flow.prs.repos.join(", ")})`);
  return v;
}

function daysOf(v: unknown): number {
  if (v === undefined) return 7;
  if (typeof v !== "number" || !Number.isInteger(v) || v < 1 || v > MAX_DAYS) throw new Refuse(`days is a whole number of days, 1 to ${MAX_DAYS}`);
  return v;
}

function argsOf(v: unknown): Record<string, unknown> {
  if (v === undefined || v === null) return {};
  if (typeof v !== "object" || Array.isArray(v)) throw new Refuse("the arguments are an object");
  return v as Record<string, unknown>;
}

/** The what-if a client asked for as the CLI's text, `gap=60,slots=SRE:5`, and parsed by `parseWhatIf`: a refusal is its words. */
function whatIfOfArgs(v: unknown) {
  const p = whatIfParams();
  if (!Array.isArray(v) || v.length < 1 || v.length > p.params.length) throw new Refuse(`changes is a list of 1 to ${p.params.length} changes`);
  const parts = v.map((c) => {
    if (!c || typeof c !== "object" || Array.isArray(c)) throw new Refuse("each change is {param, value} (and lane for slots)");
    const o = c as Record<string, unknown>;
    onlyKeys(o, ["param", "lane", "value"]);
    if (typeof o.param !== "string" || !/^[A-Za-z]{1,20}$/.test(o.param)) throw new Refuse(`param is one of ${p.params.join(", ")}`);
    const val = typeof o.value === "number" ? String(o.value) : o.value;
    if (typeof val !== "string" || !/^(-?\d{1,6}|[A-Za-z]{1,12})$/.test(val)) throw new Refuse("value is a whole number, none, on or off");
    if (o.lane === undefined) return `${o.param}=${val}`;
    if (o.param !== "slots") throw new Refuse("lane is for slots only");
    if (typeof o.lane !== "string" || !/^[A-Za-z]{1,10}$/.test(o.lane)) throw new Refuse(`lane is one of ${p.lanes.join(", ")}`);
    return `slots=${o.lane}:${val}`;
  });
  const parsed = parseWhatIf(parts.join(","));
  if ("error" in parsed) throw new Refuse(`whatif: ${parsed.error}`);
  return parsed.specs as { param: string; lane?: string; value: number | boolean | null }[];
}

// --- The cache of reads ---

type Slot = { at: number | null; p: Promise<FlowReads> };

class Reads {
  slots = new Map<string, Slot>();
  /** What reads spent on GitHub in the last hour, and what the reads in flight may still spend. */
  spent: { at: number; pts: number }[] = [];
  reserved = 0;
  flights = new Map<string, Promise<unknown>>();
  private clock = () => (this.d.now ?? (() => new Date()))().getTime();
  /** What the board's reads answered, for the server's life: one cache for every key, so a window read again (or another window, or a what-if) reads an activity only for an issue that changed since. */
  cache = memoryCache(null, this.clock);
  /** What `now` read (claims, Ready times), kept `NOW_CACHE_MS`. */
  nowCache = memoryCache(NOW_CACHE_MS, this.clock, "holder:");
  /** One gate for every activity and comments read the server makes, whichever tool asks (Plane limits a key to about 60 calls a minute): the next read starts `pace.ms` after the one before. */
  nowGate: () => Promise<void>;
  /** The pace the flow's reads are given: the same gate. */
  pace: Pace;
  /** The newest partial read of each key and when it was made: what is served when the budget is spent. */
  partials = new Map<string, { r: FlowReads; at: number }>();
  constructor(private d: Deps) {
    const base = d.pace ?? pace;
    this.nowGate = gateOf(base);
    this.pace = { ...base, gate: this.nowGate };
  }

  /** One call at a time for a key: the callers that come while it runs get its answer. */
  once<T>(key: string, f: () => Promise<T>): Promise<T> {
    const g = this.flights.get(key);
    if (g) return g as Promise<T>;
    const p = f().finally(() => this.flights.delete(key));
    this.flights.set(key, p);
    return p;
  }

  /** The reads of `flow` for a repository (null: every one of the flow's) and a window, from the cache when one was made less than `cacheMs` ago (a read with the queue serves one without it), else made with
   * `flowReadsOf`'s own caps, and shared by the calls that come while it runs. A failed read is not kept. */
  get(repo: string | null, days: number, queue: boolean): Promise<FlowReads> {
    const keyOf = (q: boolean) => `${repo ?? "*"}|${days}|${q ? "queue" : "plain"}`;
    const now = this.clock();
    const ttl = this.d.cacheMs ?? CACHE_MS;
    for (const [k, s] of this.slots) if (s.at !== null && now - s.at >= ttl) this.slots.delete(k);
    for (const q of queue ? [true] : [true, false]) {
      const hit = this.slots.get(keyOf(q));
      if (hit) return hit.p;
    }
    const mine = keyOf(queue);
    const slot: Slot = { at: null, p: undefined as unknown as Promise<FlowReads> };
    slot.p = this.make(repo, days, queue).then((r) => {
      // A read that Plane stopped (a 429, an outage) is not kept: the next call goes on from what the cache holds.
      if (partial(r)) {
        if (this.slots.get(mine) === slot) this.slots.delete(mine);
        this.partials.delete(mine);
        this.partials.set(mine, { r, at: this.clock() });
        while (this.partials.size > MAX_SLOTS) this.partials.delete(this.partials.keys().next().value!);
      } else {
        slot.at = this.clock();
        this.partials.delete(mine);
      }
      return r;
    }, (e) => {
      if (this.slots.get(mine) === slot) this.slots.delete(mine);
      // With the points spent, a retry would repeat the GitHub half to finish the board's: the earlier partial read is served instead, saying so.
      const was = this.partials.get(mine);
      if (e instanceof Spent && was && this.clock() - was.at < HOUR) return { ...was.r, unavailable: [...was.r.unavailable, "github: this server has spent its GraphQL points of the hour, so the earlier read, cut short by the board, is served as it was"] };
      throw e;
    });
    this.slots.set(mine, slot);
    while (this.slots.size > MAX_SLOTS) this.slots.delete(this.slots.keys().next().value!);
    return slot.p;
  }

  private async make(repo: string | null, days: number, queue: boolean): Promise<FlowReads> {
    const flow = repo ? { ...this.d.flow, prs: { ...this.d.flow.prs, repos: [repo] } } : this.d.flow;
    // One budget for the server, whatever the keys: a read that would pass it is not made (the cache still serves what it has).
    const budget = this.d.pointBudget ?? POINT_BUDGET;
    const t = this.clock();
    this.spent = this.spent.filter((x) => t - x.at < HOUR);
    const used = this.spent.reduce((n, x) => n + x.pts, 0) + this.reserved;
    if (used >= budget) throw new Spent(`github: unavailable (this server has spent its ${budget} GraphQL points of the hour; cached reads still answer, a new window is read when the hour has passed)`);
    let said = 0;
    this.reserved += RESERVE;
    let r: FlowReads | undefined;
    try {
      r = await this.read(flow, days, queue, (n) => (said = n));
    } finally {
      this.reserved -= RESERVE;
      this.spent.push({ at: this.clock(), pts: r || said ? said : RESERVE });
    }
    // GitHub itself says it is nearly out: no more reads this hour.
    const left = r.notes.map((n) => /GraphQL budget: (\d+) points left/.exec(n)?.[1]).filter((x) => x !== undefined).map(Number);
    if (left.some((n) => n < FEW_LEFT)) this.spent.push({ at: this.clock(), pts: budget });
    return r;
  }

  private async read(flow: DevFlow, days: number, queue: boolean, spent: (n: number) => void): Promise<FlowReads> {
    let b: { board: ReadBoard; project: string } | null = null;
    let note: string | null = null;
    try {
      b = await this.d.board();
    } catch (e) {
      note = `board: unavailable (${errText(e)})`;
    }
    // The read says what it has spent as it goes ("... (N GraphQL points spent)"): the last figure is what it cost.
    const progress = (line: string) => {
      const n = /\((\d+) GraphQL points spent\)/.exec(line)?.[1];
      if (n !== undefined) spent(Number(n));
    };
    const r = await (this.d.readsOf ?? flowReadsOf)({ flow, board: (b?.board as Board | undefined) ?? null, project: b?.project ?? "", readCache: () => this.cache }, { days, now: (this.d.now ?? (() => new Date()))(), runs: this.d.runs, queue, progress, pace: this.pace });
    // The board's own refusal, named by its status, replaces the "no token" line the read wrote for a board it was given none of.
    return note ? { ...r, unavailable: [note, ...r.unavailable.filter((u) => !u.startsWith("board: no token"))] } : r;
  }
}

/** Whether a read leaves out what Plane would not give (a failed board, issues not read): it answers, but is not kept for the next call. A board with no token is no failure: that stays as it is. */
const partial = (r: FlowReads) => r.unavailable.some((u) => u.startsWith("board: unavailable")) || (r.queue?.unread ?? 0) > 0;

/** A read cache that keeps its answers in memory and writes nothing: the server touches no file of its own. Keys are queue.ts's, `<kind>:<issue id>@<time>`: the time is the issue's `updated_at` (or completion), so an issue
 * that changed has a key of its own and is read again, and an answer for an older key of the same issue goes (the cache does not grow with every change). `save` drops the issues no longer listed. With `ttlMs`, an answer whose key starts with `ttlKind` (any, by default) and is older than that is not served. */
export function memoryCache(ttlMs: number | null, clock: () => number, ttlKind = ""): ReadCache {
  const kept = new Map<string, { v: string; at: number }>();
  const stem = (k: string) => k.slice(0, k.lastIndexOf("@"));
  const newest = new Map<string, string>();
  return {
    get(k) {
      const e = kept.get(k);
      if (!e) return undefined;
      if (ttlMs !== null && k.startsWith(ttlKind) && clock() - e.at >= ttlMs) {
        kept.delete(k);
        return undefined;
      }
      return e.v;
    },
    set(k, v) {
      const old = newest.get(stem(k));
      if (old !== undefined && old !== k) kept.delete(old);
      newest.set(stem(k), k);
      kept.set(k, { v, at: clock() });
    },
    save(live) {
      for (const k of [...kept.keys()]) {
        if (live.has(k.slice(k.indexOf(":") + 1, k.lastIndexOf("@")))) continue;
        kept.delete(k);
        newest.delete(stem(k));
      }
    },
  };
}

// --- The tools ---

const READ_ONLY = { readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true };

/** The tools, with their input schemas: the what-if's parameters, lanes and ranges are `whatIfParams()`, which a case holds equal to stats.cue's `whatifParams`; the repositories are the flow's. */
export function toolList(flow: DevFlow) {
  const p = whatIfParams();
  const repo = { type: "string", enum: flow.prs.repos, description: "One of the flow's repositories; every one when left out." };
  const days = { type: "integer", minimum: 1, maximum: MAX_DAYS, default: 7, description: "The window in days, against the same number before it." };
  const obj = (properties: Record<string, unknown>, required: string[] = []) => ({ type: "object", additionalProperties: false, properties, required });
  return [
    { name: "now", description: "What blocks merges and whose move it is: the open pull requests of the flow's repositories read through the PR machine, and the idle sessions with the next Ready key. Read only.", inputSchema: obj({ repo }), annotations: READ_ONLY },
    {
      name: "why",
      description: "Why a pull request is held or an issue stuck: a pull request (owner/repo#n, of the flow's repositories) with its facts, state, guard, what holds each step, actor and history; an issue (KEY-n) with its state, which stuck cause applies and its history. Read only.",
      inputSchema: obj({ target: { type: "string", pattern: "^([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+#[0-9]{1,7}|[A-Z]+-[0-9]{1,7})$", description: "owner/repo#n, or an issue key such as PRONTO-12." } }, ["target"]),
      annotations: READ_ONLY,
    },
    {
      name: "stats",
      description: "How the flow ran over the last N days against the N before: the verdict, the bottlenecks (each state of the three machines by its share of the lead time, waits apart from work), the machines' figures, the lead time and the comparison. Read only.",
      inputSchema: obj({ repo, days }),
      annotations: READ_ONLY,
    },
    {
      name: "whatif",
      description: "What one change of policy would have done over the last N days, each change on its own against today's policy: gap (the release loop's gap in minutes), slots (a lane's slots), rounds (a cap on Codex rounds, or none) or fixFirst (off: a failed release's retry waits the gap). Today's policy is replayed first and the values are withheld when it does not give the observed figures. Read only.",
      inputSchema: obj({
        repo,
        days,
        changes: {
          type: "array",
          minItems: 1,
          maxItems: p.params.length,
          items: {
            ...obj({
              param: { type: "string", enum: p.params },
              lane: { type: "string", enum: p.lanes, description: "slots only; engineer when left out." },
              value: { oneOf: [{ type: "integer" }, { type: "string", enum: ["none", "on", "off"] }], description: "gap, slots and rounds: a whole number within `x-ranges` (rounds also none); fixFirst: off or on (today's)." },
            }, ["param", "value"]),
            "x-ranges": p.ranges,
          },
        },
      }, ["changes"]),
      annotations: READ_ONLY,
    },
  ];
}

type Result = { text: string; isError: boolean };

/** A tool's data as the text a result carries, with every secret and the home directory taken out. */
function dataText(d: Deps, data: Json): string {
  const secrets = d.secrets?.() ?? [];
  return redact(JSON.stringify(data, (_k, v) => (typeof v === "string" ? unpath(v) : v)), secrets);
}

/** The notes on what was not read, as a client may see them: at most `MAX_NOTES`, and a last line says how many more there were. */
const noteLines = (d: Deps, xs: unknown[]) => [...lines(d, xs.slice(0, MAX_NOTES)), ...(xs.length > MAX_NOTES ? [`${xs.length - MAX_NOTES} more notes cut`] : [])];

/** The lines a reader named as unavailable, as a client may see them. */
const lines = (d: Deps, xs: unknown[]) => xs.map((x) => scrubLine(x, d.secrets?.() ?? []));

async function nowTool(d: Deps, reads: Reads, a: Record<string, unknown>) {
  onlyKeys(a, ["repo"]);
  const repo = repoOf(d, a.repo);
  return await reads.once(`now|${repo ?? "*"}`, async () => {
    const at = (d.now ?? (() => new Date()))();
    const { prs, unavailable } = await nowPrs(repo ? [repo] : d.flow.prs.repos, d.flow, at, d.gh ?? ghOr);
    let idle: { session: string; key: string; next: string | null }[] | null = null;
    try {
      const b = await d.board();
      if (!b) unavailable.push("no board token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how): idle sessions unknown");
      else idle = (await idleNow(readOnly(b.board, undefined, reads.nowGate) as Board, d.flow, b.project, at, reads.nowCache)).map((s) => ({ session: s.session, key: s.key, next: s.next }));
    } catch (e) {
      unavailable.push(`board: unavailable (${errText(e)}): idle sessions unknown`);
    }
    const data = nowData(prs, idle, lines(d, unavailable), at);
    return { verdict: verdictLine(data), ...data };
  });
}

async function whyTool(d: Deps, a: Record<string, unknown>) {
  onlyKeys(a, ["target"]);
  const t = a.target;
  if (typeof t !== "string") throw new Refuse("target is owner/repo#n or an issue key");
  const gh = d.gh ?? ghOr;
  const at = (d.now ?? (() => new Date()))();
  const pr = PR_REF.exec(t);
  if (pr) {
    const repo = repoOf(d, pr[1])!;
    const n = Number(pr[2]);
    if (n < 1) throw new Refuse("a pull request number starts at 1");
    return await prWhy(d, repo, n, at, gh);
  }
  if (!KEY.test(t)) throw new Refuse("target is owner/repo#n or an issue key like PRONTO-12");
  const id = d.flow.board.project.identifier;
  if (!t.startsWith(`${id}-`)) throw new Refuse(`${clean(t)} is no issue of ${id}`);
  return await issueWhy(d, t, at, gh);
}

/** The name a replayed event keeps of a check or label (replay.js `refOf`). */
const refName = (s: string) => s.replace(/[^A-Za-z0-9 ()_.:#-]/g, "_").slice(0, 64);

/** An event's `src` as a client sees it. The ref of a `check` or a `label` event is a name a pull request from a fork chooses, so it stays only when it is a check of the flow's prs.checks or a label the flow knows, else `other`;
 * a push's ref is 8 hexadecimal digits and a deadline's `greenMin N`, and anything else is `other` too. */
export function srcOf(flow: DevFlow, src: { kind: string; ref?: string }): { kind: string; ref?: string } {
  if (src.ref === undefined) return src;
  const c = flow.prs.checks;
  const known = src.kind === "check" ? [c.ci, c.gate, ...c.codex].map(refName) : src.kind === "label" ? KNOWN_LABELS : null;
  const ok = known ? known.includes(src.ref) : src.kind === "push" ? /^[0-9a-f]{8}$/.test(src.ref) : src.kind === "deadline" && /^greenMin \d{1,5}$/.test(src.ref);
  return { ...src, ref: ok ? src.ref : "other" };
}

/** A history for a client: each event's `src` through `srcOf`, the newest `MAX_HISTORY` events, and how many older ones were cut (`historyCut`, only when some were). */
export function historyFor(flow: DevFlow, events: { src: { kind: string; ref?: string } }[] | null) {
  if (!events) return { history: null };
  const cut = Math.max(0, events.length - MAX_HISTORY);
  return { history: events.slice(cut).map((e) => ({ ...e, src: srcOf(flow, e.src) })), ...(cut ? { historyCut: cut } : {}) };
}

/** A pull request's `why` as `board.ts why --json` gives it: its facts, state, guard, steps, actor and history. */
async function prWhy(d: Deps, repo: string, n: number, at: Date, gh: Gh) {
  const facts = await prFacts(repo, n, d.flow, at, gh);
  let events = null;
  let error: string | null = null;
  try {
    events = await prHistory(repo, n, d.flow, at, gh, { updatedAt: facts.updatedAt, head: facts.headFull });
  } catch (e) {
    error = `history: unavailable (${errText(e)})`;
  }
  const { history, ...cut } = historyFor(d.flow, events);
  return { ...whyPrData(repo, n, facts, history, error), ...cut };
}

/** An issue's `why` as `board.ts why --json` gives it, composed of the same reads: its state and age, the cause `stuckOf` names, its history (`issueReplay`) and `why` of each linked open pull request of the flow's repositories. */
async function issueWhy(d: Deps, k: string, at: Date, gh: Gh) {
  const b = await d.board();
  if (!b) throw new Refuse("board: unavailable (no board token: PLANE_TOKEN, or Secret Manager's)");
  const ctx = await contextOf(b.board as Board, d.flow, b.project);
  const issue = await b.board.issue(k);
  const state = ctx.stateName(issue.state);
  const role = ctx.roleAt(issue.state);
  const read = b.board.stateMoves ? await b.board.stateMoves(b.project, issue.id) : null;
  const replay = read ? issueReplay({ key: k, createdAt: issue.created_at ?? "", state: issue.state, ...(ctx.lanes ? { lane: ctx.laneOf(issue) } : {}), moves: read.map((m) => ({ to: m.to, from: m.from ?? null, at: m.at })) }, (sid: string) => ctx.roleAt(sid)) : null;
  const since = issue.updated_at ?? "";
  const refs = prRefs((await b.board.links(b.project, issue.id)).map((l) => l.url)).filter((r) => d.flow.prs.repos.includes(r.repo));
  const reads = await Promise.all(refs.map(async (ref) => ({ ref, read: await prStateOf(`https://github.com/${ref.repo}/pull/${ref.n}`, gh) })));
  const unread = reads.filter((r) => !r.read.read);
  const open = reads.filter((r) => r.read.read && (r.read as { pr: unknown }).pr);
  const prs = [];
  for (const { ref } of open) {
    try {
      prs.push(await prWhy(d, ref.repo, ref.n, at, gh));
    } catch (e) {
      prs.push({ pr: `${ref.repo}#${ref.n}`, unavailable: errText(e) });
    }
  }
  const holds = ["implementing", "review"].includes(role ?? "") && !waits(ctx, issue);
  let stuck: { why: string } | null = null;
  let cause: string;
  if (!holds) cause = `stuckOf does not apply: ${safe(state)} holds no slot`;
  else if (unread.length) cause = `unknown (PR ${unread.map((r) => `${r.ref.repo}#${r.ref.n}`).join(", ")} unavailable)`;
  else {
    const pr = (open[0]?.read as { pr: { ci: "pass" | "fail" | "pending"; auto: boolean } } | undefined)?.pr ?? null;
    stuck = stuckOf({ key: k, state, since, pr, commit: pr ? null : await lastCommitIn(d.repo, d.flow.board.project.identifier, k, d.git ?? cmd) }, at, d.flow.stuckHours);
    cause = stuck ? stuck.why : "not stuck";
  }
  return { key: k, state, age: ageOf(since, at), since: since || null, stuck: holds && !unread.length ? stuck?.why ?? null : "n/a", cause, ...historyFor(d.flow, replay ? replay.events : null), prs };
}

async function statsTool(d: Deps, reads: Reads, a: Record<string, unknown>) {
  onlyKeys(a, ["repo", "days"]);
  const r = await reads.get(repoOf(d, a.repo), daysOf(a.days), false);
  const s = snapshotOf(r);
  return { verdict: s.verdict, bottlenecks: s.bottlenecks, machines: s.machines, lead: s.lead, compare: s.compare, unavailable: lines(d, s.unavailable), notes: noteLines(d, r.notes) };
}

async function whatifTool(d: Deps, reads: Reads, a: Record<string, unknown>) {
  onlyKeys(a, ["repo", "days", "changes"]);
  const repo = repoOf(d, a.repo);
  const days = daysOf(a.days);
  const specs = whatIfOfArgs(a.changes);
  const r = await reads.get(repo, days, specs.some((s) => s.param === "slots" || s.param === "fixFirst"));
  const made = whatIfsOf(r, specs);
  return { whatif: made.whatif, unavailable: lines(d, [...r.unavailable, ...made.unavailable]), notes: noteLines(d, r.notes) };
}

/** One tool call: its data as text, or why it was refused or failed (a refusal in the server's words, anything else as its class). */
export async function callTool(d: Deps, reads: Reads, name: string, args: unknown): Promise<Result> {
  try {
    const a = argsOf(args);
    switch (name) {
      case "now": return { text: dataText(d, await nowTool(d, reads, a)), isError: false };
      case "why": return { text: dataText(d, await whyTool(d, a)), isError: false };
      case "stats": return { text: dataText(d, await statsTool(d, reads, a)), isError: false };
      case "whatif": return { text: dataText(d, await whatifTool(d, reads, a)), isError: false };
      default: throw new Refuse(`no tool ${clean(name)}`);
    }
  } catch (e) {
    return { text: redact(e instanceof Refuse ? e.message : `${name}: unavailable (${errText(e)})`, d.secrets?.() ?? []), isError: true };
  }
}

// --- The protocol: JSON-RPC over stdio, one message a line ---

const VERSIONS = ["2025-06-18", "2025-03-26", "2024-11-05"];
const err = (id: unknown, code: number, message: string) => ({ jsonrpc: "2.0", id: id ?? null, error: { code, message } });

/** The server for `d`: `handle` answers one message (null for a notification). */
export function server(d0: Deps) {
  // Every tool is handed the board's reads alone, each telling a refused token to `forget`.
  const d: Deps = { ...d0, board: async () => {
    const b = await d0.board();
    return b && { project: b.project, board: readOnly(b.board, d0.forget) };
  } };
  const reads = new Reads(d);
  const tools = toolList(d.flow);
  return {
    reads,
    async handle(msg: unknown): Promise<unknown | null> {
      if (!msg || typeof msg !== "object" || Array.isArray(msg)) return err(null, -32600, "a request is an object");
      const m = msg as { jsonrpc?: unknown; id?: unknown; method?: unknown; params?: unknown };
      if (m.jsonrpc !== "2.0") return err(m.id, -32600, 'a message says jsonrpc "2.0"');
      const isNote = m.id === undefined;
      if (typeof m.method !== "string") return err(m.id, -32600, "no method");
      // A request with no id is a notification and gets no answer; a method that is no notification's is told so.
      if (isNote && !m.method.startsWith("notifications/")) return err(null, -32600, "a request has an id");
      const p = (m.params && typeof m.params === "object" ? m.params : {}) as Record<string, unknown>;
      switch (m.method) {
        case "initialize": {
          const asked = typeof p.protocolVersion === "string" ? p.protocolVersion : "";
          return { jsonrpc: "2.0", id: m.id, result: { protocolVersion: VERSIONS.includes(asked) ? asked : VERSIONS[0], capabilities: { tools: { listChanged: false } }, serverInfo: { name: "devflow-flow", version: "1.0.0" } } };
        }
        case "ping": return isNote ? null : { jsonrpc: "2.0", id: m.id, result: {} };
        case "tools/list": return { jsonrpc: "2.0", id: m.id, result: { tools } };
        case "tools/call": {
          if (typeof p.name !== "string" || !tools.some((t) => t.name === p.name)) return err(m.id, -32602, `no tool ${clean(p.name)}`);
          const r = await callTool(d, reads, p.name, p.arguments);
          return { jsonrpc: "2.0", id: m.id, result: { content: [{ type: "text", text: r.text }], isError: r.isError } };
        }
        default: return isNote ? null : err(m.id, -32601, `no method ${clean(m.method)}`);
      }
    },
  };
}

/** Serves `input` (one JSON-RPC message a line) until it ends: each message is answered as it completes, so calls run side by side and share their reads. A line over 1 MiB is dropped. */
export async function serve(d: Deps, input: ReadableStream<Uint8Array>, write: (line: string) => void) {
  const s = server(d);
  const running = new Set<Promise<void>>();
  const take = (line: string) => {
    if (!line.trim()) return;
    let msg: unknown;
    try {
      msg = JSON.parse(line);
    } catch {
      write(JSON.stringify(err(null, -32700, "not JSON")));
      return;
    }
    const job: Promise<void> = s.handle(msg).then((r) => {
      if (r !== null) write(JSON.stringify(r));
    }, () => write(JSON.stringify(err((msg as { id?: unknown })?.id, -32603, "internal error")))).finally(() => running.delete(job));
    running.add(job);
  };
  let buf = "";
  let skipping = false;
  for await (const chunk of input.pipeThrough(new TextDecoderStream())) {
    buf += chunk;
    let i;
    while ((i = buf.indexOf("\n")) >= 0) {
      const line = buf.slice(0, i);
      buf = buf.slice(i + 1);
      if (skipping) skipping = false;
      else take(line);
    }
    if (buf.length > 1 << 20) {
      buf = "";
      skipping = true;
      write(JSON.stringify(err(null, -32600, "a message is at most 1 MiB")));
    }
  }
  if (!skipping) take(buf);
  await Promise.all(running);
}

/** All of `bytes` to `sink`: a write to a pipe may take only part of them. */
export function writeAll(sink: { writeSync(b: Uint8Array): number }, bytes: Uint8Array) {
  for (let o = 0; o < bytes.length;) o += sink.writeSync(bytes.subarray(o));
}

/** The board of `sign`, made once and kept (`drop` forgets it, for a token Plane no longer takes); an answer of null (no token yet) is kept for `ttlMs` only, so a token put in place later is found without a restart. A failure is not kept. */
export function memoBoard<T>(sign: () => Promise<T | null>, clock: () => number, ttlMs = 60000): (() => Promise<T | null>) & { drop(): void } {
  let kept: { p: Promise<T | null>; at: number | null } | undefined;
  const get = () => {
    if (kept && kept.at !== null && clock() - kept.at >= ttlMs) kept = undefined;
    if (kept) return kept.p;
    const mine: { p: Promise<T | null>; at: number | null } = { p: undefined as unknown as Promise<T | null>, at: null };
    mine.p = sign().then((b) => {
      if (b === null) mine.at = clock();
      return b;
    }, (e) => {
      if (kept === mine) kept = undefined;
      throw e;
    });
    kept = mine;
    return mine.p;
  };
  /** Forgets the board kept: the next call signs in again (the token may have been rotated). */
  get.drop = () => {
    kept = undefined;
  };
  return get;
}

/** The deps of a repository on this machine: the board signed in as the CLI is, once, and the tokens it knows kept out of every result. */
export async function depsOf(repo: string): Promise<Deps | null> {
  const flow = await devflowOf(repo);
  if (!flow) return null;
  const secrets: string[] = [];
  const board = memoBoard<{ board: ReadBoard; project: string }>(async () => {
    const token = await tokenOf(flow);
    if (!token) return null;
    secrets.push(token);
    const b = adapterOf(flow, token);
    const p = (await b.projects()).find((x) => x.identifier === flow.board.project.identifier);
    if (!p) throw new Error("no project");
    return { board: readOnly(b), project: p.id };
  }, () => Date.now());
  return { flow, repo, board, forget: board.drop, secrets: () => [...secrets, ...["PLANE_TOKEN", "GH_TOKEN", "GITHUB_TOKEN"].map((k) => Deno.env.get(k) ?? "").filter(Boolean)] };
}

if (import.meta.main) {
  const repo = Deno.args[0] ? await Deno.realPath(Deno.args[0]) : "";
  const d = repo ? await depsOf(repo) : null;
  if (!d) {
    console.error(`devflow mcp-flow: ${repo || "(no repo)"} has no devflow/devflow.cue`);
    Deno.exit(2);
  }
  const enc = new TextEncoder();
  await serve(d, Deno.stdin.readable, (line) => writeAll(Deno.stdout, enc.encode(`${line}\n`)));
}
