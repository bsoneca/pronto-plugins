// The PR event log (change 2a of the flow metrics sprint): each pull request's history is read from GitHub once (one GraphQL
// query a page: its commits with their check runs, labels, auto-merge, draft, base, merge and close events and its comments with
// their edit history), reduced at once to a timeline that keeps ids, times and the marker lines of comments and nothing a
// person wrote (no body, no title), and replayed by replay.js through the PR machine into events (events.cue). The reads are
// cached by pull request number and `updatedAt` (a merged pull request's events are final), so a pull request is read again
// only when it changed. Reads only; nothing is written to GitHub.
import { createHash } from "node:crypto";
import { prMachine } from "./flow.js";
import { marksOf, prReplay } from "./replay.js";
import eventsData from "./events.json" with { type: "json" };
import { brt, ghOr, safe } from "./now.ts";
import type { DevFlow } from "./spec.ts";

type Gh = (args: string[]) => Promise<{ ok: boolean; out: string; err: string }>;

export type Run = { name: string; startedAt: string; completedAt: string | null; conclusion: string };
export type TimelineItem =
  | { at: string; kind: "push"; sha: string; runs: Run[]; statuses?: string[] }
  | { at: string; kind: "label" | "unlabel"; name: string }
  | { at: string; kind: "arm" | "disarm" | "ready" | "draft" | "merge" | "close" | "reopen" }
  | { at: string; kind: "base"; from: string; to: string }
  /** One per body version: `at` is when that version was written, `marks` its marker lines (null: its body is unknown). */
  | { at: string; kind: "comment"; id: number; login: string; assoc: string; created: string; marks: string[] | null };
export type PrTimeline = {
  repo: string;
  n: number;
  readAt: string;
  updatedAt: string;
  createdAt: string;
  author: string;
  crossRepo: boolean;
  leadMerges: boolean;
  checks: { ci: string; gate: string; codex: string[] };
  /** The head now, the draft flag, the base, the labels and the auto-merge flag now: what each was at creation is worked back from these. */
  head: string;
  isDraft: boolean;
  base: string;
  labels: string[];
  armed: boolean;
  /** The files of the head now: the first 8 hex digits of each path's sha256, and whether it is under .github/. */
  files: { hashes: string[]; under: { github: boolean }[]; total: number };
  items: TimelineItem[];
};
export type PrEvent = {
  machine: "pr";
  id: string;
  at: string;
  from: string | null;
  to: string;
  guard?: number;
  head: string;
  facts: Record<string, unknown>;
  unknown?: string[];
  src: { kind: string; ref?: string };
};

const COMMIT = `oid committedDate checkSuites(first:20){nodes{createdAt checkRuns(first:50){nodes{name status conclusion startedAt completedAt}}}} status{contexts{context state createdAt}}`;
const QUERY = `query($o:String!,$n:String!,$num:Int!,$after:String){
  rateLimit{cost remaining}
  repository(owner:$o,name:$n){pullRequest(number:$num){
    createdAt updatedAt state isDraft baseRefName headRefOid isCrossRepository changedFiles
    author{login} autoMergeRequest{enabledAt}
    labels(first:50){nodes{name}}
    files(first:100){nodes{path}}
    timelineItems(first:100,after:$after,itemTypes:[PULL_REQUEST_COMMIT,HEAD_REF_FORCE_PUSHED_EVENT,LABELED_EVENT,UNLABELED_EVENT,AUTO_MERGE_ENABLED_EVENT,AUTO_MERGE_DISABLED_EVENT,READY_FOR_REVIEW_EVENT,CONVERT_TO_DRAFT_EVENT,BASE_REF_CHANGED_EVENT,MERGED_EVENT,CLOSED_EVENT,REOPENED_EVENT,ISSUE_COMMENT]){
      pageInfo{hasNextPage endCursor}
      nodes{__typename
        ... on PullRequestCommit{commit{${COMMIT}}}
        ... on HeadRefForcePushedEvent{createdAt afterCommit{${COMMIT}}}
        ... on LabeledEvent{createdAt label{name}}
        ... on UnlabeledEvent{createdAt label{name}}
        ... on AutoMergeEnabledEvent{createdAt}
        ... on AutoMergeDisabledEvent{createdAt}
        ... on ReadyForReviewEvent{createdAt}
        ... on ConvertToDraftEvent{createdAt}
        ... on BaseRefChangedEvent{createdAt previousRefName currentRefName}
        ... on MergedEvent{createdAt}
        ... on ClosedEvent{createdAt}
        ... on ReopenedEvent{createdAt}
        ... on IssueComment{databaseId createdAt lastEditedAt author{login __typename} authorAssociation body userContentEdits(first:20){totalCount nodes{editedAt diff}}}
      }}
  }}
}`;

const h8 = (s: string) => createHash("sha256").update(s).digest("hex").slice(0, 8);
const first = (s: string) => safe(s.trim().split("\n")[0]);

// deno-lint-ignore no-explicit-any
type Node = any;

/** A commit as a push: its check runs and the names of its commit statuses; `at` is when its first check suite was created. */
function pushOf(c: Node, at?: string) {
  const suites: Node[] = c.checkSuites?.nodes ?? [];
  const runs: Run[] = suites.flatMap((s) => (s.checkRuns?.nodes ?? []).map((r: Node) => {
    const startedAt = r.startedAt ?? s.createdAt;
    return { name: String(r.name), startedAt, completedAt: r.completedAt ?? (r.status === "COMPLETED" ? startedAt : null), conclusion: r.conclusion ?? "" };
  }));
  const times = suites.map((s) => Date.parse(s.createdAt)).filter(Number.isFinite);
  const statuses: string[] = (c.status?.contexts ?? []).map((x: Node) => String(x.context));
  return { suites: suites.length, item: { at: at ?? (times.length ? new Date(Math.min(...times)).toISOString() : c.committedDate), kind: "push" as const, sha: String(c.oid), runs, ...(statuses.length ? { statuses } : {}) } };
}

/** A comment as its versions: each body version reduced to its marker lines (`marksOf`), the body itself dropped. Edits give each
 * earlier version in full (`diff`); one that was not read, or an original body that is missing, is a version with `marks: null`.
 * A comment none of whose versions holds a marker is dropped: it changes no fact. */
function commentOf(n: Node): TimelineItem[] {
  const login = String(n.author?.login ?? "");
  const base = { kind: "comment" as const, id: Number(n.databaseId), login: n.author?.__typename === "Bot" && !login.endsWith("[bot]") ? `${login}[bot]` : login, assoc: String(n.authorAssociation ?? ""), created: n.createdAt };
  const edits: Node[] = [...(n.userContentEdits?.nodes ?? [])].sort((a, b) => Date.parse(a.editedAt) - Date.parse(b.editedAt));
  const versions: { at: string; marks: string[] | null }[] = edits.map((e) => ({ at: e.editedAt, marks: typeof e.diff === "string" ? marksOf(e.diff) : null }));
  if (!edits.length) versions.push({ at: n.createdAt, marks: marksOf(n.body) });
  else {
    if (n.userContentEdits.totalCount > edits.length || Date.parse(edits[0].editedAt) > Date.parse(n.createdAt) + 1000) versions.unshift({ at: n.createdAt, marks: null });
    if (n.lastEditedAt && Date.parse(n.lastEditedAt) > Date.parse(edits.at(-1).editedAt)) versions.push({ at: n.lastEditedAt, marks: marksOf(n.body) });
  }
  return versions.some((v) => v.marks === null || v.marks.length) ? versions.map((v) => ({ ...base, at: v.at, marks: v.marks })) : [];
}

/** The timeline of a pull request from the pages of the query (`pr` the first page's pull request, `nodes` every page's timeline items). */
// deno-lint-ignore no-explicit-any
export function reduceTimeline(repo: string, n: number, flow: DevFlow, pr: any, nodes: Node[], readAt: string): PrTimeline {
  const items: TimelineItem[] = [];
  const pushes: { suites: number; item: Extract<TimelineItem, { kind: "push" }>; forced: boolean }[] = [];
  const simple: Record<string, TimelineItem["kind"]> = { AutoMergeEnabledEvent: "arm", AutoMergeDisabledEvent: "disarm", ReadyForReviewEvent: "ready", ConvertToDraftEvent: "draft", MergedEvent: "merge", ClosedEvent: "close", ReopenedEvent: "reopen" };
  for (const x of nodes) {
    if (x.__typename === "PullRequestCommit") pushes.push({ ...pushOf(x.commit), forced: false });
    else if (x.__typename === "HeadRefForcePushedEvent" && x.afterCommit) pushes.push({ ...pushOf(x.afterCommit, x.createdAt), forced: true });
    else if (x.__typename === "LabeledEvent") items.push({ at: x.createdAt, kind: "label", name: String(x.label.name) });
    else if (x.__typename === "UnlabeledEvent") items.push({ at: x.createdAt, kind: "unlabel", name: String(x.label.name) });
    else if (x.__typename === "BaseRefChangedEvent") items.push({ at: x.createdAt, kind: "base", from: String(x.previousRefName), to: String(x.currentRefName) });
    else if (x.__typename === "IssueComment") items.push(...commentOf(x));
    else if (simple[x.__typename]) items.push({ at: x.createdAt, kind: simple[x.__typename] } as TimelineItem);
  }
  // A commit that no check suite ran on, followed by another, was pushed with it: only the last is a push of its own. A sha seen twice is one push, the first.
  const seen = new Set<string>();
  for (const [i, p] of pushes.entries()) {
    if (seen.has(p.item.sha) || (!p.suites && !p.forced && i < pushes.length - 1)) continue;
    seen.add(p.item.sha);
    items.push(p.item);
  }
  items.sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
  const paths: string[] = (pr.files?.nodes ?? []).map((f: Node) => String(f.path));
  return {
    repo,
    n,
    readAt,
    updatedAt: pr.updatedAt,
    createdAt: pr.createdAt,
    author: String(pr.author?.login ?? ""),
    crossRepo: pr.isCrossRepository === true,
    leadMerges: flow.prs.leadMerges.some((r) => r.toLowerCase() === repo.toLowerCase()),
    checks: { ci: flow.prs.checks.ci, gate: flow.prs.checks.gate, codex: [...flow.prs.checks.codex] },
    head: String(pr.headRefOid),
    isDraft: pr.isDraft === true,
    base: String(pr.baseRefName),
    labels: (pr.labels?.nodes ?? []).map((l: Node) => String(l.name)),
    armed: pr.autoMergeRequest != null,
    files: { hashes: paths.map(h8), under: paths.map((p) => ({ github: p.startsWith(".github/") })), total: Number(pr.changedFiles ?? paths.length) },
    items,
  };
}

/** The timeline of pull request `n` of `repo` (owner/name) and the rate limit left after reading it. A gh failure throws, naming the call. */
async function readTimeline(repo: string, n: number, flow: DevFlow, now: Date, gh: Gh) {
  const [o, name] = repo.split("/");
  const nodes: Node[] = [];
  let pr: Node = null;
  let remaining = Infinity;
  for (let after: string | null = null, page = 0; page < 20; page++) {
    const args = ["api", "graphql", "-f", `query=${QUERY}`, "-F", `o=${o}`, "-F", `n=${name}`, "-F", `num=${n}`, ...(after ? ["-f", `after=${after}`] : [])];
    const r = await gh(args);
    if (!r.ok) throw new Error(`gh api graphql ${repo}#${n}: ${first(r.err || r.out)}`);
    let d: Node;
    try {
      d = JSON.parse(r.out);
    } catch {
      throw new Error(`gh api graphql ${repo}#${n}: its answer is not JSON`);
    }
    if (d.errors?.length || !d.data?.repository?.pullRequest) throw new Error(`gh api graphql ${repo}#${n}: ${safe(d.errors?.[0]?.message ?? "no such pull request")}`);
    pr ??= d.data.repository.pullRequest;
    remaining = d.data.rateLimit?.remaining ?? remaining;
    nodes.push(...d.data.repository.pullRequest.timelineItems.nodes);
    const info = d.data.repository.pullRequest.timelineItems.pageInfo;
    if (!info?.hasNextPage) break;
    after = info.endCursor;
  }
  return { timeline: reduceTimeline(repo, n, flow, pr, nodes, now.toISOString()), remaining };
}

/** The timeline of pull request `n` of `repo` (owner/name), read now. A gh failure throws, naming the call. */
export async function prTimeline(repo: string, n: number, flow: DevFlow, gh: Gh = ghOr, now: Date = new Date()): Promise<PrTimeline> {
  return (await readTimeline(repo, n, flow, now, gh)).timeline;
}

/** The events of one pull request as it stands at `now` (no cache). */
export async function prHistory(repo: string, n: number, flow: DevFlow, now: Date = new Date(), gh: Gh = ghOr): Promise<PrEvent[]> {
  return prReplay(await prTimeline(repo, n, flow, gh, now), prMachine(), { readAt: now.toISOString() }) as PrEvent[];
}

type CacheEntry = { updatedAt: string; final: boolean; timeline?: PrTimeline; events: PrEvent[] };
type CacheFile = { machine: string; prs: Record<string, CacheEntry> };

const cacheFile = (repo: string) => `${Deno.env.get("XDG_CACHE_HOME") ?? `${Deno.env.get("HOME") ?? "."}/.cache`}/pronto-devflow/events/pr-${repo.replace("/", "-")}.json`;

/** What the events depend on besides the pull request: the machine, the marker dates and the flow's check names. A change drops the cache. */
function hashOf(repo: string, flow: DevFlow) {
  const leadMerges = flow.prs.leadMerges.some((r) => r.toLowerCase() === repo.toLowerCase());
  return createHash("sha256").update(JSON.stringify([prMachine(), eventsData, flow.prs.checks, leadMerges])).digest("hex");
}

function readCache(file: string, machine: string): CacheFile {
  try {
    const c = JSON.parse(Deno.readTextFileSync(file));
    if (c && c.machine === machine && c.prs && typeof c.prs === "object" && !Array.isArray(c.prs)) return c;
  } catch { /* no cache yet, an unreadable one, or one of another machine: read afresh */ }
  return { machine, prs: {} };
}

/** The cache written whole to a temporary file and renamed, as board.ts readCache does; a cache that cannot be written costs the next run its reads. */
function writeCache(file: string, c: CacheFile) {
  const tmp = `${file}.${Deno.pid}.tmp`;
  try {
    Deno.mkdirSync(file.slice(0, file.lastIndexOf("/")), { recursive: true });
    Deno.writeTextFileSync(tmp, JSON.stringify(c));
    Deno.renameSync(tmp, file);
  } catch { /* see above */ }
}

/** Below this many GraphQL points left, no more pull requests are read in this run. */
const LOW = 200;

/** The events of every pull request of `repo` updated in the last `days` days, those that happened in them, oldest first. A pull request
 * gh cannot read, or a repository it cannot list, is named in `unavailable`, and the others are still read. */
export async function prEvents(repo: string, days: number, flow: DevFlow, now: Date, gh: Gh = ghOr): Promise<{ events: PrEvent[]; unavailable: string[] }> {
  const unavailable: string[] = [];
  const sinceMs = now.getTime() - days * 86400000;
  const list = await gh(["pr", "list", "--repo", repo, "--state", "all", "--search", `updated:>=${new Date(sinceMs).toISOString().slice(0, 10)}`, "--json", "number,updatedAt,state", "--limit", "500"]);
  if (!list.ok) return { events: [], unavailable: [`gh pr list ${safe(repo)}: ${first(list.err)}`] };
  let prs: { number: number; updatedAt: string }[];
  try {
    prs = JSON.parse(list.out);
  } catch {
    return { events: [], unavailable: [`gh pr list ${safe(repo)}: its answer is not JSON`] };
  }
  const file = cacheFile(repo);
  const cache = readCache(file, hashOf(repo, flow));
  const machine = prMachine();
  const events: PrEvent[] = [];
  let remaining = Infinity;
  let next = 0;
  const worker = async () => {
    while (next < prs.length) {
      const p = prs[next++];
      const kept = cache.prs[String(p.number)];
      try {
        if (kept && (kept.final || (kept.updatedAt === p.updatedAt && kept.timeline))) {
          events.push(...(kept.final ? kept.events : (prReplay(kept.timeline!, machine, { readAt: now.toISOString() }) as PrEvent[])));
        } else if (remaining < LOW) {
          unavailable.push(`${safe(repo)}#${p.number}: not read (GitHub's GraphQL budget is nearly used: ${remaining} points left)`);
        } else {
          const r = await readTimeline(repo, p.number, flow, now, gh);
          remaining = Math.min(remaining, r.remaining);
          const final = r.timeline.items.some((i) => i.kind === "merge");
          const ev = prReplay(r.timeline, machine) as PrEvent[];
          cache.prs[String(p.number)] = { updatedAt: r.timeline.updatedAt, final, ...(final ? {} : { timeline: r.timeline }), events: ev };
          events.push(...ev);
        }
      } catch (e) {
        unavailable.push(safe((e as Error).message));
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(4, prs.length) }, worker));
  writeCache(file, cache);
  const inWindow = events.filter((e) => Date.parse(e.at) >= sinceMs).sort((a, b) => Date.parse(a.at) - Date.parse(b.at) || a.id.localeCompare(b.id));
  return { events: inWindow, unavailable };
}

/** The lines of `board.ts events`: one for each event, oldest first, `<time BRT>  <id>  <from> → <to>[?]  <what moved it>`, a state whose
 * facts were not all known marked `?` with `(<facts> unknown)`. */
export function eventLines(events: PrEvent[]): string[] {
  return events.map((e) => `${brt(e.at)}  ${safe(e.id)}  ${e.from ?? "-"} → ${e.to}${e.unknown ? "?" : ""}  ${e.src.kind}${e.src.ref ? ` ${safe(e.src.ref)}` : ""}${e.unknown ? `  (${e.unknown.map(safe).join(", ")} unknown)` : ""}`);
}
