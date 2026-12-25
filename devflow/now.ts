// `board.ts now` and `board.ts why`: where the open pull requests stand in the PR machine and whose move each is, and why one
// pull request or issue is held or stuck. Reads only; each source that is missing (gh, the board) is named and the rest
// is still shown (the caller exits 1). Nothing a stranger wrote is printed but ids that were matched against a pattern
// (a session, a key, a repository); `safe` strips any control character from them all the same.
import { cmd } from "../intents/shell.ts";
import { ageOf, guardText, heldByPolicy, keyOf, prMachine, prState, rollupCi, stuckOf } from "./flow.js";
import { prFacts, type PrFacts } from "./prs.ts";
import type { DevFlow } from "./spec.ts";

type Gh = (args: string[]) => Promise<{ ok: boolean; out: string; err: string }>;

/** gh, or a failure saying it cannot run (not installed). */
export const ghOr: Gh = (a) => cmd("gh", a).catch((e) => ({ ok: false, out: "", err: `gh cannot run: ${(e as Error).message}` }));

/** A string with every control and format character turned to a space: it can print nothing a terminal acts on. */
export const safe = (s: unknown) => String(s ?? "").replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}]/gu, " ");

const BRT = "America/Sao_Paulo";

/** `2026-12-05 14:05 BRT`, or `?` for no time. */
export function brt(at: string | number | null | undefined): string {
  const t = typeof at === "number" ? at : Date.parse(at ?? "");
  if (!Number.isFinite(t)) return "?";
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-CA", { timeZone: BRT, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" }).formatToParts(new Date(t)).map((x) => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute} BRT`;
}

/** A length of time: `45m`, `3h 10m`, `2d 4h`. */
export function dur(ms: number): string {
  if (!Number.isFinite(ms) || ms < 0) return "0m";
  const m = Math.floor(ms / 60000);
  if (m < 60) return `${m}m`;
  if (m < 1440) return `${Math.floor(m / 60)}h ${m % 60}m`;
  return `${Math.floor(m / 1440)}d ${Math.floor((m % 1440) / 60)}h`;
}

type Derived = {
  state: string;
  says: string;
  actor: string;
  guard: number;
  steps: string[];
  before: { name: string; says: string }[];
  blockedBy: Record<string, string[]>;
};
const derive = (pr: PrFacts) => prState(prMachine(), pr.facts) as Derived;

/** The actors whose move is nothing for a session to do: automerge merges it. */
const BY_THEMSELVES = ["automerge"];

export interface NowPr {
  repo: string;
  number: number;
  state: string;
  actor: string;
  /** When it entered its state (ISO), or null: unknown, printed as "since push". */
  since: string | null;
  sinceBy: string | null;
  steps: string[];
  head: string;
}

/** `held`: the usage cap holds its lane, so nothing asks it to pull. */
export interface NowIdle { session: string; key: string; next: string | null; held?: boolean }

/** What `now` shows, as data. `unavailable` names each source that could not be read. */
export interface NowData {
  asOf: string;
  merging: number;
  need: number;
  /** null: the board could not be read, so no verdict is given on who is idle. */
  idle: NowIdle[] | null;
  prs: NowPr[];
  rows: NowPr[];
  unavailable: string[];
  /** The weekly usage line (flow.js usageLine), null with no reading. */
  usage?: string;
}

/** The open pull requests of `repos` (drafts included: a draft needs its agent), each read as `prstate` reads it. A repository
 * gh cannot list, or a pull request it cannot read, is named in `unavailable` and the others are still read. */
export async function nowPrs(repos: string[], flow: DevFlow, now: Date, gh: Gh = ghOr) {
  const unavailable: string[] = [];
  const prs: NowPr[] = [];
  const jobs: { repo: string; number: number }[] = [];
  for (const repo of repos) {
    const list = await gh(["pr", "list", "--repo", repo, "--state", "open", "--limit", "100", "--json", "number"]);
    if (!list.ok) {
      unavailable.push(`gh pr list ${safe(repo)}: ${safe(list.err.trim().split("\n")[0])}`);
      continue;
    }
    try {
      for (const p of JSON.parse(list.out) as { number: number }[]) jobs.push({ repo, number: p.number });
    } catch {
      unavailable.push(`gh pr list ${safe(repo)}: its answer is not JSON`);
    }
  }
  let next = 0;
  const worker = async () => {
    while (next < jobs.length) {
      const j = jobs[next++];
      try {
        const f = await prFacts(j.repo, j.number, flow, now, gh);
        const d = derive(f);
        prs.push({ repo: j.repo, number: j.number, state: d.state, actor: d.actor, since: f.since?.at ?? null, sinceBy: f.since?.by ?? null, steps: d.steps, head: f.head });
      } catch (e) {
        unavailable.push(safe((e as Error).message));
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(6, jobs.length) }, worker));
  return { prs, unavailable };
}

/** The data of `now`: the pull requests, the verdict's counts, the idle sessions (null when the board could not be read). */
export function nowData(prs: NowPr[], idle: NowIdle[] | null, unavailable: string[], at: Date | string | number, usage: string | null = null): NowData {
  const now = new Date(at);
  const order = prMachine().states.map((s: { name: string }) => s.name);
  const open = prs.filter((p) => !["merged", "closed"].includes(p.state));
  const rows = open.filter((p) => !BY_THEMSELVES.includes(p.actor)).sort((a, b) =>
    order.indexOf(a.state) - order.indexOf(b.state) || (Date.parse(a.since ?? "") || now.getTime()) - (Date.parse(b.since ?? "") || now.getTime()) || a.repo.localeCompare(b.repo) || a.number - b.number
  );
  return { asOf: now.toISOString(), merging: open.length - rows.length, need: rows.length, idle, prs: open, rows, unavailable, ...(usage ? { usage } : {}) };
}

/** The verdict line: `N merging by themselves, M need someone; idle: local_x → PRONTO-5, ... | none idle`. With a source missing it says
 * so, and the counts say what was read. */
export function verdictLine(d: NowData): string {
  const idle = d.idle === null ? "idle: unavailable (board)" : d.idle.length ? `idle: ${d.idle.map((s) => `${safe(s.session)} → ${s.held ? "held by the usage cap" : s.next ? safe(s.next) : "nothing Ready"}`).join(", ")}` : "none idle";
  const partial = d.unavailable.length ? " (partial: some sources unavailable)" : "";
  return `${d.merging} merging by themselves, ${d.need} need someone; ${idle}${partial}`;
}

/** One row of a pull request needing someone: `repo#n  state  age  actor  next: first step`. */
export function rowLine(p: NowPr, at: Date | string | number): string {
  const now = new Date(at);
  const when = p.since ? `${dur(now.getTime() - Date.parse(p.since))} (${brt(p.since)})` : "";
  const age = p.sinceBy === "push" ? `since push ${when}` : when || "since push";
  return `${safe(p.repo)}#${p.number}  ${p.state}  ${age}  ${p.actor}  next: ${p.steps[0] ?? "-"}`;
}

/** The exit code of `now`: 1 when any source could not be read, else 0. */
export const exitCode = (d: NowData) => (d.unavailable.length ? 1 : 0);

export function nowLines(d: NowData, now: Date | string | number): string[] {
  return [verdictLine(d), ...(d.usage ? [safe(d.usage)] : []), ...d.rows.map((p) => rowLine(p, now))];
}

// --- why ---

/** What `why` prints of a pull request's history: `history (BRT):` and a row for each event, `<time>  <state>  <time in it>  <what moved it>`,
 * the state marked `?` when its facts were not all known (and the unknown ones named), a Codex round beside `codex-fix`, and the last row
 * `(now)`, as `moveLines` shows an issue's. */
export function historyLines(events: HistoryEvent[], at: Date | string | number): string[] {
  const now = new Date(at);
  const ev = events.filter((e) => Number.isFinite(Date.parse(e.at))).sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
  const rows = ev.map((e, i) => {
    const end = i + 1 < ev.length ? Date.parse(ev[i + 1].at) : now.getTime();
    const reviews = e.to.startsWith("codex-") && typeof e.facts?.reviews === "number" && e.facts.reviews > 0 ? `  reviews ${e.facts.reviews}` : "";
    const round = reviews || (e.to.startsWith("codex-") && typeof e.facts?.round === "number" && e.facts.round > 0 ? `  round ${e.facts.round}` : "");
    const unknown = e.unknown?.length ? `  (${e.unknown.map(safe).join(", ")} unknown)` : "";
    return `  ${brt(e.at)}  ${`${safe(e.to)}${e.unknown?.length ? "?" : ""}`.padEnd(13)}${dur(end - Date.parse(e.at))}${i + 1 < ev.length ? "" : " (now)"}  ${safe(e.src.kind)}${e.src.ref ? ` ${safe(e.src.ref)}` : ""}${round}${unknown}`;
  });
  return ["  history (BRT):", ...rows.map((r) => `  ${r}`)];
}

/** The part of an event `historyLines` reads (events.cue #PrEvent). */
export interface HistoryEvent {
  at: string;
  to: string;
  facts?: Record<string, unknown>;
  unknown?: string[];
  src: { kind: string; ref?: string };
}

/** The lines `why` prints for a pull request: its facts, its state with the guard that matched, its steps, what holds each item
 * of `before`, its actor, then its `history` (`historyLines`, when given), and last the `next:` line `prstate` prints for the same head. */
export function whyPrLines(repo: string, n: number, pr: PrFacts, history: string[] = []): string[] {
  const m = prMachine();
  const d = derive(pr);
  const s = m.states.find((x: { name: string }) => x.name === d.state)!;
  const round = pr.facts.round ? `, round ${pr.facts.round}` : "";
  const lines = [`${repo}#${n} ${d.state} (head ${pr.head}${round}): ${d.says}`];
  lines.push(`  facts: ${Object.entries(pr.facts).map(([k, v]) => `${k}=${v}`).join(" ")}`);
  lines.push(`  guard ${d.guard} of ${s.when.length}: ${guardText(s.when[d.guard])}`);
  lines.push(`  steps: ${d.steps.length ? d.steps.join(" | ") : "none"}`);
  if (d.before.length) {
    for (const b of d.before) lines.push(`  before ${b.name}: held by ${d.blockedBy[b.name].filter((k) => k !== "open").join(", ")}: ${b.says}`);
  } else lines.push("  before: nothing missing");
  lines.push(`  actor: ${d.actor}`);
  lines.push(...history);
  if (d.steps.length) lines.push(`  next: ${d.steps.join(" | ")}`);
  return lines;
}

/** The data of `why` for a pull request. `history` is its events, or null (with `historyUnavailable` naming why) when they could not be read. */
export function whyPrData(repo: string, n: number, pr: PrFacts, history?: unknown[] | null, historyUnavailable?: string | null) {
  const m = prMachine();
  const d = derive(pr);
  const s = m.states.find((x: { name: string }) => x.name === d.state)!;
  return {
    pr: `${repo}#${n}`,
    head: pr.head,
    facts: pr.facts,
    state: d.state,
    says: d.says,
    guard: d.guard,
    guardText: guardText(s.when[d.guard]),
    steps: d.steps,
    before: d.before.map((b) => ({ ...b, blockedBy: d.blockedBy[b.name] })),
    actor: d.actor,
    since: pr.since ?? null,
    next: d.steps,
    ...(history !== undefined ? { history } : {}),
    ...(history === null ? { historyUnavailable: historyUnavailable ?? "history could not be read" } : {}),
  };
}

/** `owner/repo#n` of each pull request address in `urls`: `https://github.com/owner/repo/pull/n`, with a path, query or fragment after the number (`/files`, `#issuecomment-1`) as a link to it may have. */
export function prRefs(urls: string[]): { repo: string; n: number }[] {
  return urls.flatMap((u) => {
    const m = /^https:\/\/github\.com\/([A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+)\/pull\/(\d+)(?:[/?#].*)?$/.exec(u);
    return m ? [{ repo: m[1], n: Number(m[2]) }] : [];
  });
}

/** The spelling `repos` gives a repository, whatever the case of the address that names it (GitHub's names are not case sensitive), or undefined when it is none of them. */
export const flowRepo = (repos: string[], repo: string) => repos.find((r) => r.toLowerCase() === repo.toLowerCase());

/** An issue's moves as lines: each with its BRT time and how long it stayed, the last up to `now`. */
export function moveLines(moves: { to: string; at: string }[], at: Date | string | number): string[] {
  const now = new Date(at);
  const ms = moves.filter((m) => Number.isFinite(Date.parse(m.at))).sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
  return ms.map((m, i) => {
    const end = i + 1 < ms.length ? Date.parse(ms[i + 1].at) : now.getTime();
    return `  ${brt(m.at)}  ${safe(m.to)}  ${dur(end - Date.parse(m.at))}${i + 1 < ms.length ? "" : " (now)"}`;
  });
}

/** The newest commit, an ISO time, on a branch of the repository at `repo` whose name carries the issue key `k` (local and remote refs); `id` is the board project's identifier. */
export async function lastCommitIn(repo: string, id: string, k: string, run: typeof cmd = cmd): Promise<string | null> {
  const r = await run("git", ["-C", repo, "for-each-ref", "--sort=-committerdate", "--format=%(refname)\t%(committerdate:iso-strict)", "refs/heads", "refs/remotes"]);
  if (!r.ok) return null;
  for (const l of r.out.split("\n")) {
    const [ref, at] = l.split("\t");
    if (ref && at && keyOf(id, ref.replace(/^refs\/(heads|remotes)\//, "")) === k) return at;
  }
  return null;
}

/** A pull request as status reads it: `read` false when gh cannot read it, else whether it is open and, when it is, its ci
 * (flow.js rollupCi) and whether auto-merge counts as armed. A pull request the automerge sweep holds by policy (the
 * no-automerge label, a fork, the gate's files) has its native auto-merge disarmed by the sweep: unarmed is its expected state
 * there, never "stuck" (re-arming it would loop), so it counts as armed. */
export async function prStateOf(url: string, gh: Gh = ghOr): Promise<{ read: false } | { read: true; pr: { ci: "pass" | "fail" | "pending"; auto: boolean } | null; merged?: string }> {
  const r = await gh(["pr", "view", url, "--json", "state,mergedAt,autoMergeRequest,statusCheckRollup,labels,headRefOid,comments"]);
  if (!r.ok) return { read: false };
  try {
    const p = JSON.parse(r.out) as { state: string; mergedAt?: string | null; autoMergeRequest: unknown; statusCheckRollup: { conclusion?: string; status?: string }[] };
    if (p.state !== "OPEN") return p.state === "MERGED" ? { read: true, pr: null, merged: p.mergedAt ?? "" } : { read: true, pr: null };
    const repo = /^https:\/\/github\.com\/([^/]+\/[^/]+)\/pull\//.exec(url)?.[1] ?? "";
    return { read: true, pr: { ci: rollupCi(p.statusCheckRollup), auto: !!p.autoMergeRequest || heldByPolicy(JSON.parse(r.out), repo) } };
  } catch {
    return { read: false };
  }
}

/** How long after a pull request merged its board hook is still expected to be moving the issue: a Review issue is named only after it. */
export const MERGE_GRACE_MS = 15 * 60_000;

/** Why an issue that holds a slot is stuck, or that it is not, the one rule `status`, `why` and the MCP server's `why` share (the caller decides whether the issue holds a slot). `urls` are its links in order; `pr`
 * reads one pull request (`prStateOf`) and `lastCommit` the newest commit of a branch naming a key. The links are walked in order: the first open pull request of a repository of `repos` decides, through flow.js `stuckOf`; with none open and none outside `repos`, a pull request merged at least MERGE_GRACE_MS ago, of an issue in Review (`review`), is the cause itself; a pull request of
 * `repos` that could not be read, met before that one, makes the cause unknown (`known` false), and one after it does not matter; when none is open and one outside `repos` is linked, the cause is unknown, and that repository is never asked
 * of gh; else `stuckOf`'s own causes with no pull request. */
export async function stuckCause(
  issue: { key: string; state: string; since: string; urls: string[]; review?: boolean },
  io: { repos: string[]; pr: (url: string) => Promise<Awaited<ReturnType<typeof prStateOf>>>; lastCommit: (key: string) => Promise<string | null> },
  now: Date,
  hours: number,
): Promise<{ stuck: { key: string; state: string; age: string; why: string } | null; cause: string; known: boolean }> {
  const unknown = (what: string) => ({ stuck: null, cause: `unknown (${what})`, known: false });
  let outside: { repo: string; n: number } | undefined;
  let open: { ci: "pass" | "fail" | "pending"; auto: boolean } | null = null;
  let merged: { repo: string; n: number; at: number } | undefined;
  for (const ref of prRefs(issue.urls)) {
    const repo = flowRepo(io.repos, ref.repo);
    if (!repo) {
      outside ??= ref;
      continue;
    }
    const r = await io.pr(`https://github.com/${repo}/pull/${ref.n}`);
    if (!r.read) return unknown(`PR ${repo}#${ref.n} not read`);
    if (r.pr) {
      open = r.pr;
      break;
    }
    if (r.merged !== undefined) merged ??= { repo, n: ref.n, at: Date.parse(r.merged) };
  }
  if (!open && outside) return unknown(`PR ${outside.repo}#${outside.n} is outside the flow's repositories: not read`);
  // An issue in Review whose pull request merged is one the board hook could not move (PRONTO-5039): said, with the cause, so its hook's job is
  // re-run. It costs no read: the pull request was read for this. Only once the merge is MERGE_GRACE_MS old (the hook is still on it before), and
  // never without the merge's time.
  if (!open && merged && issue.review && Number.isFinite(merged.at)) {
    // Within the grace the hook is still on it: nothing to say (and not "no PR", which the merge answers).
    if (now.getTime() - merged.at < MERGE_GRACE_MS) return { stuck: null, cause: "not stuck", known: true };
    const why = `PR ${merged.repo}#${merged.n} merged, the board still says Review (the hook did not move it: re-run its job, or it was moved back by hand)`;
    return { stuck: { key: issue.key, state: issue.state, age: ageOf(issue.since, now), why }, cause: why, known: true };
  }
  const stuck = stuckOf({ key: issue.key, state: issue.state, since: issue.since, pr: open, commit: open ? null : await io.lastCommit(issue.key) }, now, hours);
  return { stuck, cause: stuck ? stuck.why : "not stuck", known: true };
}
