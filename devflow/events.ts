// The PR event log (change 2a of the flow metrics sprint): each pull request's history is read from GitHub once (one GraphQL
// query a page: its commits with their check runs, labels, auto-merge, draft, base, merge and close events and its comments with
// their edit history), reduced at once to a timeline that keeps ids, times and the marker lines of comments and nothing a
// person wrote (no body, no title), and replayed by replay.js through the PR machine into events (events.cue). The reads are
// cached as the timeline, by pull request number and `updatedAt` (a merged pull request's timeline is final), so a pull request is read again
// only when it changed. The timeline is kept without what depends on the flow's rules (its check names, `leadMerges`) and replayed under the
// caller's own on every run, so a change of rules, or a checkout of other rules, reads nothing again. Reads only; nothing is written to GitHub.
import { createHash } from "node:crypto";
import { keysOf, prMachine } from "./flow.js";
import { cmp, marksOf, prReplay, releaseReplay } from "./replay.js";
import eventsData from "./events.json" with { type: "json" };
import { brt, ghOr, safe } from "./now.ts";
import type { DevFlow } from "./spec.ts";

type Gh = (args: string[]) => Promise<{ ok: boolean; out: string; err: string }>;

export type Run = { name: string; startedAt: string; completedAt: string | null; conclusion: string };
export type TimelineItem =
  /** `dropped`: the query's page of suites or runs for this commit was full, so some runs were not read. `retry`: a follow-up read failed or the points were too few (it may work another time), not a page cap (it never will). */
  | { at: string; kind: "push"; sha: string; runs: Run[]; statuses?: string[]; dropped?: true; retry?: true }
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

/** An issue event (events.cue #IssueEvent): the issue's key, its role before and after, and `create` or `move`; the lane as read now. */
export type IssueEvent = {
  machine: "issue";
  id: string;
  at: string;
  from: string | null;
  to: string;
  facts?: { lane?: string };
  src: { kind: string; ref?: string };
};
/** A release event (events.cue #ReleaseEvent): the app, its loop's state before and after, the run's commit, the machine's facts and, on a run's `end`, its outcome, cause, steps and gap. */
export type ReleaseEvent = {
  machine: "release";
  id: string;
  at: string;
  from: string | null;
  to: string;
  head?: string;
  guard?: number;
  facts: Record<string, unknown>;
  unknown?: string[];
  src: { kind: string; ref?: string };
};
/** What `eventLines` reads of an event of any machine. */
export type AnyEvent = { id: string; at: string; from: string | null; to: string; unknown?: string[]; src: { kind: string; ref?: string } };

const RUN = `name status conclusion startedAt completedAt`;
const COMMIT = `id oid committedDate checkSuites(first:10){pageInfo{hasNextPage endCursor} nodes{id createdAt checkRuns(first:30){pageInfo{hasNextPage endCursor} nodes{${RUN}}}}} status{contexts{context state createdAt}}`;
/** The follow-up reads of one commit's suites, and of one suite's runs, when the main query's page of them was full. */
export const SUITES = `query($id:ID!,$after:String){rateLimit{cost remaining} node(id:$id){... on Commit{checkSuites(first:30,after:$after){pageInfo{hasNextPage endCursor} nodes{id createdAt checkRuns(first:30){pageInfo{hasNextPage endCursor} nodes{${RUN}}}}}}}}`;
export const RUNS = `query($id:ID!,$after:String){rateLimit{cost remaining} node(id:$id){... on CheckSuite{checkRuns(first:50,after:$after){pageInfo{hasNextPage endCursor} nodes{${RUN}}}}}}`;
/** Follow-up pages read for one list of one commit before it is given up on (the commit is then `dropped`). */
const MAX_FOLLOW = 10;
/** Follow-up calls for one whole pull request (all its commits and suites) before the rest are given up on. */
const MAX_PR_FOLLOW = 40;
export const QUERY = `query($o:String!,$n:String!,$num:Int!,$first:Boolean!,$after:String){
  rateLimit{cost remaining}
  repository(owner:$o,name:$n){pullRequest(number:$num){
    createdAt updatedAt state isDraft baseRefName headRefOid isCrossRepository changedFiles
    author{login} autoMergeRequest{enabledAt}
    labels(first:50)@include(if:$first){nodes{name}}
    files(first:100)@include(if:$first){nodes{path}}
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

/** Pages of timeline items read for one pull request before it is given up on. */
const MAX_PAGES = 20;

const h8 = (s: string) => createHash("sha256").update(s).digest("hex").slice(0, 8);
const first = (s: string) => safe(s.trim().split("\n")[0]);

// deno-lint-ignore no-explicit-any
type Node = any;

/** A commit as a push: its check runs and the names of its commit statuses; `at` is when its first check suite was created. */
export function pushOf(c: Node, at?: string) {
  const suites: Node[] = c.checkSuites?.nodes ?? [];
  const runs: Run[] = suites.flatMap((s) => (s.checkRuns?.nodes ?? []).map((r: Node) => {
    const startedAt = r.startedAt ?? s.createdAt;
    return { name: String(r.name), startedAt, completedAt: r.completedAt ?? (r.status === "COMPLETED" ? startedAt : null), conclusion: r.conclusion ?? "" };
  }));
  const times = suites.map((s) => Date.parse(s.createdAt)).filter(Number.isFinite);
  const statuses: string[] = (c.status?.contexts ?? []).map((x: Node) => String(x.context));
  const dropped = c.checkSuites?.pageInfo?.hasNextPage === true || suites.some((x) => x.checkRuns?.pageInfo?.hasNextPage === true);
  const retry = (c.checkSuites?.pageInfo?.hasNextPage === true && c.checkSuites.why === "failed") || suites.some((x) => x.checkRuns?.pageInfo?.hasNextPage === true && x.checkRuns.why === "failed");
  return { suites: suites.length, item: { at: at ?? (times.length ? new Date(Math.min(...times)).toISOString() : c.committedDate), kind: "push" as const, sha: String(c.oid), runs, ...(statuses.length ? { statuses } : {}), ...(dropped ? { dropped: true as const } : {}), ...(retry ? { retry: true as const } : {}) } };
}

/** A comment as its versions: each body version reduced to its marker lines (`marksOf`), the body itself dropped. Edits give each
 * earlier version in full (`diff`); one that was not read, or an original body that is missing, is a version with `marks: null`.
 * A comment none of whose versions holds a marker is dropped: it changes no fact. */
export function commentOf(n: Node): TimelineItem[] {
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
  for (const x of nodes.filter(Boolean)) {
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

/** `remaining`: the lowest points left any answer said (the floors read it). `spent`: the sum of the `cost` of every answer received, which is what a run spent: the fall in `remaining` is also what other sessions spend and what a window of the rate limit
 * lags by. A call that fails with no answer has a cost nobody knows: nothing is added for it. */
type Points = { remaining: number; spent: number };
/** What one pull request's follow-up reads have spent: the calls made and the GraphQL points GitHub last said were left. */
type Budget = { calls: number; pts: Points };

/** The wait before the one more try of a read GitHub answered with a 5xx; a test sets it to 0. */
export const retryDelay = { ms: 1500 };

/** `gh` with `args`, and, when GitHub answers with a 5xx, one more try after `retryDelay.ms`. */
async function ghRetry(gh: Gh, args: string[]) {
  let r = await gh(args);
  if (!r.ok && /HTTP 5\d\d/.test(r.err || r.out)) {
    await new Promise((res) => setTimeout(res, retryDelay.ms));
    r = await gh(args);
  }
  return r;
}

/** The rest of a list of a commit: `conn` (`{pageInfo, nodes}`) gets the nodes of the follow-up pages of `query` for node `id`, up to MAX_FOLLOW of them, and its
 * `hasNextPage` stays true when a page failed or a cap came first: MAX_FOLLOW here, MAX_PR_FOLLOW calls for the whole pull request, or the points left
 * under LOW. It then says why in `why`: "failed" (a page failed, or the points were too few: another read may get it) or "cap" (a page cap: another read gets the same). */
async function pageOn(gh: Gh, query: string, id: unknown, field: string, conn: Node, b: Budget) {
  let after = conn.pageInfo?.endCursor;
  for (let i = 0; i < MAX_FOLLOW && conn.pageInfo?.hasNextPage; i++) {
    if (typeof id !== "string" || !after || b.calls >= MAX_PR_FOLLOW) return void (conn.why = "cap");
    if (b.pts.remaining < LOW) return void (conn.why = "failed");
    b.calls++;
    const r = await ghRetry(gh, ["api", "graphql", "-f", `query=${query}`, "-f", `id=${id}`, "-f", `after=${after}`]).catch(() => null);
    let c: Node;
    try {
      const d = JSON.parse(r?.out ?? "");
      c = d.data?.node?.[field];
      b.pts.remaining = Math.min(b.pts.remaining, d.data?.rateLimit?.remaining ?? Infinity);
      b.pts.spent += costOf(d);
      if (!r?.ok || d.errors?.length || !c) return void (conn.why = "failed");
      (conn.nodes ??= []).push(...(c.nodes ?? []));
    } catch {
      return void (conn.why = "failed");
    }
    conn.pageInfo = c.pageInfo;
    after = c.pageInfo?.endCursor;
  }
  if (conn.pageInfo?.hasNextPage) conn.why = "cap";
}

/** Every suite and run of a commit, paged on from the main query's first page. */
async function fillCommit(gh: Gh, c: Node, b: Budget) {
  if (c?.checkSuites) await pageOn(gh, SUITES, c.id, "checkSuites", c.checkSuites, b);
  for (const suite of c?.checkSuites?.nodes ?? []) if (suite.checkRuns) await pageOn(gh, RUNS, suite.id, "checkRuns", suite.checkRuns, b);
}

/** The points an answer says it cost, 0 when it carries none. */
const costOf = (d: Node) => {
  const c = d?.data?.rateLimit?.cost;
  return Number.isFinite(c) && c > 0 ? c : 0;
};

/** The timeline of pull request `n` of `repo` (owner/name) and the rate limit left after reading it. A gh failure throws, naming the call. */
async function readTimeline(repo: string, n: number, flow: DevFlow, now: Date, gh: Gh, pts: Points = { remaining: Infinity, spent: 0 }) {
  const [o, name] = repo.split("/");
  const nodes: Node[] = [];
  let pr: Node = null;
  let more = false;
  for (let after: string | null = null, page = 0; page < MAX_PAGES; page++) {
    const args = ["api", "graphql", "-f", `query=${QUERY}`, "-f", `o=${o}`, "-f", `n=${name}`, "-F", `num=${n}`, "-F", `first=${page === 0}`, ...(after ? ["-f", `after=${after}`] : [])];
    // GitHub answers a large GraphQL read with a 5xx now and then; one more try before the pull request is unavailable.
    const r = await ghRetry(gh, args);
    // The real gh exits 1 on an answer with `errors` and still prints its whole body: what it cost and what is left count before the answer is judged.
    let d: Node = null;
    try {
      d = JSON.parse(r.out);
    } catch { /* not JSON: judged below */ }
    if (d) {
      pts.spent += costOf(d);
      pts.remaining = Math.min(pts.remaining, d.data?.rateLimit?.remaining ?? Infinity);
    }
    if (!r.ok) throw new Error(`gh api graphql ${repo}#${n}: ${first(r.err || r.out)}`);
    if (!d) throw new Error(`gh api graphql ${repo}#${n}: its answer is not JSON`);
    if (d.errors?.length || !d.data?.repository?.pullRequest) throw new Error(`gh api graphql ${repo}#${n}: ${safe(d.errors?.[0]?.message ?? "no such pull request")}`);
    pr ??= d.data.repository.pullRequest;
    nodes.push(...(d.data.repository.pullRequest.timelineItems.nodes ?? []).filter(Boolean));
    const info = d.data.repository.pullRequest.timelineItems.pageInfo;
    more = info?.hasNextPage === true;
    if (!more) break;
    after = info.endCursor;
  }
  if (more) throw new Error(`gh api graphql ${repo}#${n}: its timeline is over ${MAX_PAGES} pages of 100 items: not read`);
  const budget: Budget = { calls: 0, pts };
  const filled = new Map<string, Node>();
  for (const x of nodes) {
    const c = x.__typename === "PullRequestCommit" ? x.commit : x.__typename === "HeadRefForcePushedEvent" ? x.afterCommit : null;
    if (!c) continue;
    // A commit seen twice is read once: the second sighting takes the first's filled suites.
    if (typeof c.id === "string" && filled.has(c.id)) c.checkSuites = filled.get(c.id);
    else {
      await fillCommit(gh, c, budget);
      if (typeof c.id === "string") filled.set(c.id, c.checkSuites);
    }
  }
  return { timeline: reduceTimeline(repo, n, flow, pr, nodes, now.toISOString()), remaining: pts.remaining };
}

/** The timeline of pull request `n` of `repo` (owner/name), read now. A gh failure throws, naming the call. */
export async function prTimeline(repo: string, n: number, flow: DevFlow, gh: Gh = ghOr, now: Date = new Date()): Promise<PrTimeline> {
  return (await readTimeline(repo, n, flow, now, gh)).timeline;
}

/** The version of what a kept timeline holds (the name of its file): bumped when a timeline kept before lacks something a replay now needs, which reads every pull request again. */
export const TIMELINE = 1;

/** A timeline as it is kept: what a read gave, and nothing the flow's rules decide (`checks`, `leadMerges`: added at each replay). */
export type KeptTimeline = Omit<PrTimeline, "checks" | "leadMerges">;
export type CacheFile = { prs: Record<string, KeptTimeline> };

/** One file for a repository whatever the letters of its name (GitHub's are not case-sensitive). */
const cacheFile = (repo: string) => `${Deno.env.get("XDG_CACHE_HOME") ?? `${Deno.env.get("HOME") ?? "."}/.cache`}/pronto-devflow/events/timeline-v${TIMELINE}-${encodeURIComponent(repo.toLowerCase())}.json`;

/** What a replay takes of the flow: its check names and whether `repo` lets the lead merge. */
const rulesOf = (repo: string, flow: DevFlow): Pick<PrTimeline, "checks" | "leadMerges"> => ({
  leadMerges: flow.prs.leadMerges.some((r) => r.toLowerCase() === repo.toLowerCase()),
  checks: { ci: flow.prs.checks.ci, gate: flow.prs.checks.gate, codex: [...flow.prs.checks.codex] },
});

const isMerged = (t: KeptTimeline) => t.items.some((i) => i.kind === "merge");

const isTime = (v: unknown) => typeof v === "string" && Number.isFinite(Date.parse(v));
const isText = (v: unknown) => typeof v === "string";
const isBool = (v: unknown) => typeof v === "boolean";
const isNum = (v: unknown) => typeof v === "number" && Number.isFinite(v);
const texts = (v: unknown) => Array.isArray(v) && v.every(isText);
/** How far ahead of the clock a time of the cache may be (the clocks of two machines). */
const SKEW_MS = 5 * 60000;
/** The real clock, which a test sets: a run may last long, and what another run saved meanwhile is dated by a later clock than the run's `now`. */
export const clock = { now: () => new Date() };
// What reduceTimeline can write, no more: a number that was NaN is null (JSON), a check run not ended has `completedAt` null, a comment version not read has `marks` null.
// deno-lint-ignore no-explicit-any
const shapedItem = (i: any) => {
  if (!i || typeof i !== "object" || !isTime(i.at)) return false;
  switch (i.kind) {
    case "push":
      return isText(i.sha) && Array.isArray(i.runs) && i.runs.every((r: Run) => !!r && isText(r.name) && isTime(r.startedAt) && (r.completedAt === null || isTime(r.completedAt)) && isText(r.conclusion)) && (i.statuses === undefined || texts(i.statuses)) && (i.dropped === undefined || i.dropped === true) && (i.retry === undefined || i.retry === true);
    case "label":
    case "unlabel":
      return isText(i.name);
    case "base":
      return isText(i.from) && isText(i.to);
    case "comment":
      return (isNum(i.id) || i.id === null) && isText(i.login) && isText(i.assoc) && isTime(i.created) && (i.marks === null || texts(i.marks));
    case "arm": case "disarm": case "ready": case "draft": case "merge": case "close": case "reopen":
      return true;
    default:
      return false;
  }
};
// deno-lint-ignore no-explicit-any
const shaped = (t: any, ahead: number) =>
  !!t && typeof t === "object" && Number.isInteger(t.n) && isText(t.repo) && isTime(t.readAt) && isTime(t.updatedAt) && isTime(t.createdAt) &&
  Date.parse(t.readAt) <= ahead && Date.parse(t.updatedAt) <= ahead &&
  isText(t.author) && isBool(t.crossRepo) && isBool(t.isDraft) && isBool(t.armed) && isText(t.head) && isText(t.base) && texts(t.labels) &&
  !!t.files && typeof t.files === "object" && texts(t.files.hashes) && Array.isArray(t.files.under) && t.files.under.every((u: { github?: unknown }) => !!u && isBool(u.github)) && (isNum(t.files.total) || t.files.total === null) &&
  Array.isArray(t.items) && t.items.every(shapedItem);

/** The cache, with a timeline that does not have the shape written, is kept under another number than its own, or is dated more than SKEW_MS after the later of `now` (the caller's) and the real clock
 * at this opening of the file dropped (it is read afresh). */
export function readCache(file: string, now: Date = new Date()): CacheFile {
  try {
    const ahead = Math.max(now.getTime(), clock.now().getTime()) + SKEW_MS;
    const c = JSON.parse(Deno.readTextFileSync(file));
    if (c && c.prs && typeof c.prs === "object" && !Array.isArray(c.prs)) {
      for (const [k, v] of Object.entries(c.prs)) if (!shaped(v, ahead) || k !== String((v as KeptTimeline).n)) delete c.prs[k];
      return c;
    }
  } catch { /* no cache yet, or an unreadable one: read afresh */ }
  return { prs: {} };
}

/** How many timelines a repository's file keeps: the last read (a listing returns at most 500). */
const KEEP = 1000;

/** Whether the timeline `d` of the disk is the one to keep over `mine` of the caller: a merged one, else the later `updatedAt`, else the later `readAt`. */
function beats(d: KeptTimeline, mine: KeptTimeline) {
  if (isMerged(d) !== isMerged(mine)) return isMerged(d);
  // Of two merged ones, the one that lacks fewer runs: a retry that failed never replaces another run's complete one.
  if (isMerged(d) && lacking(d) !== lacking(mine)) return lacking(d) < lacking(mine);
  const [du, mu] = [Date.parse(d.updatedAt), Date.parse(mine.updatedAt)];
  return du !== mu ? du > mu : Date.parse(d.readAt) > Date.parse(mine.readAt);
}

/** The cache written whole to a temporary file of its own and renamed, as board.ts readCache does; a cache that cannot be written costs the next run its reads. Another process (or call) may have written
 * the file since `c` was read, so what is on disk now is read again just before the rename and each of its pull requests is kept when `c` has none, or has a worse read of it (see `beats`). Only the `KEEP` last read are written. */
export function writeCache(file: string, c: CacheFile, now: Date = new Date()) {
  const tmp = `${file}.${Deno.pid}.${crypto.randomUUID()}.tmp`;
  try {
    Deno.mkdirSync(file.slice(0, file.lastIndexOf("/")), { recursive: true });
    const disk = readCache(file, now);
    for (const [k, d] of Object.entries(disk.prs)) {
      const mine = c.prs[k];
      if (!mine || beats(d, mine)) c.prs[k] = d;
    }
    c.prs = Object.fromEntries(Object.entries(c.prs).sort(([ka, a], [kb, b]) => Date.parse(b.readAt) - Date.parse(a.readAt) || cmp(ka, kb)).slice(0, KEEP));
    Deno.writeTextFileSync(tmp, JSON.stringify(c));
    Deno.renameSync(tmp, file);
  } catch {
    try {
      Deno.removeSync(tmp);
    } catch { /* none was made */ }
  }
}

/** Whether a timeline was added to or replaced in `cache` since `was` (a copy of its `prs`): only then is the file written. */
const changed = (cache: CacheFile, was: CacheFile["prs"]) => Object.entries(cache.prs).some(([k, v]) => was[k] !== v);

/** Below this many GraphQL points left, no more pull requests are read in this run. */
const LOW = 200;
/** How old the read of an open pull request may be before it is read again: `updatedAt` does not move when a check run ends. */
const FRESH_MS = 15 * 60000;

/** Whether the kept timeline stands for the pull request now: a merged one always; any other when its `updatedAt` is still `updatedAt` (null: not known),
 * it was read in the last 15 minutes, and its head has no run still going (a run that ends moves no `updatedAt`, so the replay would stay `checking`). */
function usable(kept: KeptTimeline | undefined, updatedAt: string | null, now: Date): kept is KeptTimeline {
  if (!kept) return false;
  if (isMerged(kept)) return true;
  if (updatedAt !== null && kept.updatedAt !== updatedAt) return false;
  // A pull request whose last close or reopen is a close, and whose `updatedAt` has not moved, is as it was: nothing runs on it.
  if (updatedAt !== null && ([...kept.items].reverse().find((i) => i.kind === "close" || i.kind === "reopen")?.kind === "close")) return true;
  if (now.getTime() - Date.parse(kept.readAt) > FRESH_MS) return false;
  const head = [...kept.items].reverse().find((i) => i.kind === "push") as Extract<TimelineItem, { kind: "push" }> | undefined;
  return !head?.runs.some((r) => !r.completedAt);
}

/** What a read left out, as lines naming the pull request. */
const notesOf = (repo: string, n: number, tl: KeptTimeline) =>
  tl.items.some((i) => i.kind === "push" && i.dropped) ? [`${safe(repo)}#${n}: a commit's check suites or runs filled the query's page: its ci, gate and Codex checks are unknown for it`] : [];

/** How many commits of a timeline lack runs for a reason that may not hold the next time (`retry`: a follow-up read failed or the points were few; a page cap is no such reason). */
const lacking = (tl: KeptTimeline) => tl.items.filter((i) => i.kind === "push" && i.retry).length;
/** How long a timeline that lacks runs for a reason that may pass is kept before it is read once more (an open one is read again sooner, by its own rule). */
const RETRY_MS = 86400000;
const retryDue = (kept: KeptTimeline, now: Date) => lacking(kept) > 0 && now.getTime() - Date.parse(kept.readAt) > RETRY_MS;

const keptOf = (tl: PrTimeline): KeptTimeline => {
  const { checks: _checks, leadMerges: _leadMerges, ...kept } = tl;
  return kept;
};

/** The events of a kept timeline as `repo` and `n` ask for them under `flow`, to `now`: the repository and number are the caller's, not the file's. A merged timeline is replayed at least to its merge,
 * which a run that began before it may have read; nothing after a merge changes the events (merged is the first state of the machine and its only guard is that it is). */
function replayOf(kept: KeptTimeline, repo: string, n: number, flow: DevFlow, now: Date) {
  const to = isMerged(kept) ? Math.max(now.getTime(), ...kept.items.filter((i) => i.kind === "merge").map((i) => Date.parse(i.at))) : now.getTime();
  return prReplay({ ...kept, repo, n, ...rulesOf(repo, flow) }, prMachine(), { readAt: new Date(to).toISOString() }) as PrEvent[];
}

/** The events of pull request `n` from the cache or, when it does not stand, from GitHub (and the cache then holds its timeline). `head`, when known,
 * is the head the pull request has now: a timeline read at another head is dropped. A kept timeline is replayed under `flow` to `now` (`replayOf`);
 * a replay that throws throws here, and the timeline stays: it is no reason to read again. A timeline that stands and lacks runs for a reason that may pass is read once more
 * a day later, when `again` (the budget lets it); a read that fails, or lacks as many, leaves the timeline as it was, marked read now. */
async function loadPr(cache: CacheFile, repo: string, n: number, updatedAt: string | null, flow: DevFlow, now: Date, gh: Gh, head?: string, pts?: Points, again = true) {
  let kept: KeptTimeline | undefined = cache.prs[String(n)];
  if (kept && head && (!kept.head || !(kept.head.startsWith(head) || head.startsWith(kept.head)))) kept = undefined;
  if (usable(kept, updatedAt, now)) {
    if (!(again && retryDue(kept, now))) {
      return { events: replayOf(kept, repo, n, flow, now), notes: notesOf(repo, n, kept), remaining: Infinity, cached: true };
    }
    const r = await readTimeline(repo, n, flow, now, gh, pts).catch(() => null);
    const next = r && lacking(keptOf(r.timeline)) < lacking(kept) ? keptOf(r.timeline) : { ...kept, readAt: now.toISOString() };
    cache.prs[String(n)] = next;
    return { events: replayOf(next, repo, n, flow, now), notes: notesOf(repo, n, next), remaining: r?.remaining ?? Infinity, cached: false };
  }
  const r = await readTimeline(repo, n, flow, now, gh, pts);
  const timeline = keptOf(r.timeline);
  cache.prs[String(n)] = timeline;
  return { events: replayOf(timeline, repo, n, flow, now), notes: notesOf(repo, n, timeline), remaining: r.remaining, cached: false };
}

/** The events of one pull request as it stands at `now`, all of its history, through the cache `prEvents` keeps. `live` is what the caller
 * has just read of the pull request (`updatedAt`, `headRefOid`): a cached read of another `updatedAt` or head is not used. */
export async function prHistory(repo: string, n: number, flow: DevFlow, now: Date = new Date(), gh: Gh = ghOr, live: { updatedAt?: string; head?: string } = {}): Promise<PrEvent[]> {
  const file = cacheFile(repo);
  const cache = readCache(file, now);
  const was = { ...cache.prs };
  try {
    return (await loadPr(cache, repo, n, live.updatedAt ?? null, flow, now, gh, live.head)).events;
  } finally {
    if (changed(cache, was)) writeCache(file, cache, now);
  }
}

/** GraphQL points left, the hourly limit and the `cost` of this question, or Infinity (no limit, cost 0) when GitHub does not say. A call that fails with no answer has a cost nobody knows: it adds nothing. */
async function pointsLeft(gh: Gh): Promise<{ remaining: number; limit: number | null; cost: number }> {
  const r = await gh(["api", "graphql", "-f", "query={rateLimit{cost remaining limit}}"]).catch(() => null);
  try {
    const d = JSON.parse(r?.out ?? "");
    const rl = d.data.rateLimit;
    return { remaining: Number.isFinite(rl.remaining) ? rl.remaining : Infinity, limit: Number.isFinite(rl.limit) ? rl.limit : null, cost: costOf(d) };
  } catch {
    return { remaining: Infinity, limit: null, cost: 0 };
  }
}

/** What `gh pr list` says of a pull request that the metrics join on, and nothing else: the issue keys its title or branch names (every one) and the apps (`apps/<x>/`) its files touch. The title, the branch and the paths are read here and dropped. */
export type PrLink = { keys: string[]; apps: string[] };

/** The app under which a path lives (`apps/<x>/...`), or null. */
const appOf = (path: string) => /^apps\/([a-z0-9][a-z0-9-]{0,62})\//.exec(path)?.[1] ?? null;

/** How much of `repo`'s pull requests a read covered: `listed` (the list itself was read), `read` of `total` listed that were used (cached or read), `limitHit` (the list filled its limit, so older ones are not in it),
 * and `partial` when the list or the read leaves a pull request out that a measure would need (not listed, limit hit, the budget, an error); `refused` counts those a `wanted` skipped (they leave the previous window's pull request figures incomplete, not the current one's); a pull request skipped on purpose (open, in `terminalOnly`) is no gap. */
export type Coverage = { listed: boolean; read: number; total: number; limitHit: boolean; partial: boolean; refused: number };

/** What a `prEvents` run costs, as it goes, for a progress line: GraphQL points spent, pull requests read from GitHub and pull requests served from the cache. */
export type PrCost = { spent: number; reads: number; cached: number };

/** The events of every pull request of `repo` updated in the last `days` days, those that happened in them, oldest first (`opts.full`: every event of the pull requests read, whenever it
 * happened, so a pull request's whole life can be measured), and `links` of each pull request listed (`owner/repo#n`) to its issue keys and apps. A pull request
 * gh cannot read and a repository it cannot list are named in `unavailable`; what the read left out on purpose or for its budget (the list's `limit`, pull requests not read, a check page that filled) is named in
 * `notes`, one line for all the pull requests the budget left, and counted in `coverage`. The others are still read. `opts`: `terminalOnly` (skip open pull requests that are not cached: a measure of
 * finished ones needs none), `maxPoints` (stop new reads once that many GraphQL points are spent, counting every repository's when `cost` is shared, or when under half the hourly limit is left; up to 3 reads in flight can pass it), `wanted` (a pull request it refuses is not read unless cached) and
 * `cost` (kept up to date for a progress line). */
export async function prEvents(
  repo: string,
  days: number,
  flow: DevFlow,
  now: Date,
  gh: Gh = ghOr,
  limit = 500,
  opts: { full?: boolean; terminalOnly?: boolean; maxPoints?: number; wanted?: (p: { number: number; updatedAt: string; link: PrLink }) => boolean; cost?: PrCost } = {},
): Promise<{ events: PrEvent[]; unavailable: string[]; notes: string[]; links: Record<string, PrLink>; listed: boolean; coverage: Coverage }> {
  const unavailable: string[] = [];
  const notes: string[] = [];
  const links: Record<string, PrLink> = {};
  const gap = (listed: boolean): Coverage => ({ listed, read: 0, total: 0, limitHit: false, partial: true, refused: 0 });
  const sinceMs = now.getTime() - days * 86400000;
  const list = await gh(["pr", "list", "--repo", repo, "--state", "all", "--search", `updated:>=${new Date(sinceMs).toISOString().slice(0, 10)}`, "--json", "number,updatedAt,state,title,headRefName,files", "--limit", String(limit)]);
  if (!list.ok) return { events: [], unavailable: [`gh pr list ${safe(repo)}: ${first(list.err)}`], notes, links, listed: false, coverage: gap(false) };
  let prs: { number: number; updatedAt: string; state?: string; title?: string; headRefName?: string; files?: { path?: unknown }[] }[];
  try {
    prs = JSON.parse(list.out);
  } catch {
    return { events: [], unavailable: [`gh pr list ${safe(repo)}: its answer is not JSON`], notes, links, listed: false, coverage: gap(false) };
  }
  // Reduced at once: only the keys and the apps outlive this loop.
  for (const p of prs) {
    const apps = [...new Set((p.files ?? []).map((f) => appOf(String(f.path ?? ""))).filter((a): a is string => a !== null))].sort(cmp);
    links[`${repo}#${p.number}`] = { keys: keysOf(flow.board.project.identifier, p.title, p.headRefName), apps };
    delete p.title;
    delete p.headRefName;
    delete p.files;
  }
  const limitHit = prs.length >= limit;
  if (limitHit) notes.push(`gh pr list ${safe(repo)}: ${prs.length} pull requests, the list's limit: older ones in the window are left out`);
  const file = cacheFile(repo);
  const cache = readCache(file, now);
  const was = { ...cache.prs };
  const events: PrEvent[] = [];
  const pts: Points = { remaining: Infinity, spent: 0 };
  let ceiling: number | null = null;
  // The points this call spent that the shared `cost` has not yet been given (reads in parallel add to `pts.spent` as their answers come, so each point is given once).
  let reported = 0;
  const flush = () => {
    if (opts.cost) opts.cost.spent += pts.spent - reported;
    reported = pts.spent;
  };
  // The rate limit is asked too when a retry is due, so a retry keeps to the same floor as a read.
  if (prs.some((p) => !usable(cache.prs[String(p.number)], p.updatedAt, now) || retryDue(cache.prs[String(p.number)], now))) {
    const left = await pointsLeft(gh);
    pts.remaining = left.remaining;
    pts.spent += left.cost;
    ceiling = left.limit;
    flush();
  }
  // `maxPoints` is the run's: with a shared `cost` the points every repository spent count, else this call's. Up to 3 reads already in flight when it is reached still finish (the pool is 4 wide), so it can be passed by that many pull requests.
  const overBudget = () => {
    const spent = opts.cost ? opts.cost.spent : pts.spent;
    return pts.remaining < LOW || (opts.maxPoints !== undefined && spent >= opts.maxPoints) || (ceiling !== null && pts.remaining < ceiling / 2);
  };
  const account = (github: boolean) => {
    if (!opts.cost) return;
    if (github) opts.cost.reads++;
    else opts.cost.cached++;
    flush();
  };
  let used = 0;
  let budgetSkipped = 0;
  let refused = 0;
  let next = 0;
  const worker = async () => {
    while (next < prs.length) {
      const p = prs[next++];
      try {
        if (!usable(cache.prs[String(p.number)], p.updatedAt, now)) {
          // Skipped on purpose: no gap in what a measure of finished pull requests needs.
          if (opts.terminalOnly && p.state === "OPEN") { used++; continue; }
          if (opts.wanted && !opts.wanted({ number: p.number, updatedAt: p.updatedAt, link: links[`${repo}#${p.number}`] })) {
            refused++;
            continue;
          }
          if (overBudget()) {
            budgetSkipped++;
            continue;
          }
        }
        let github = true;
        let r;
        try {
          r = await loadPr(cache, repo, p.number, p.updatedAt, flow, now, gh, undefined, pts, !overBudget());
          github = !r.cached;
        } finally {
          // A read that failed spent its points too.
          account(github);
        }
        used++;
        events.push(...r.events);
        notes.push(...r.notes);
      } catch (e) {
        unavailable.push(safe((e as Error).message));
      }
    }
  };
  await Promise.all(Array.from({ length: Math.min(4, prs.length) }, worker));
  flush();
  if (changed(cache, was)) writeCache(file, cache, now);
  if (budgetSkipped) notes.push(`${safe(repo)}: ${budgetSkipped} of ${prs.length} PRs not read (GraphQL budget: ${pts.remaining} points left)`);
  const kept = opts.full ? events : events.filter((e) => Date.parse(e.at) >= sinceMs);
  // A pull request a `wanted` refused is not read either, so what rests on all of them is partial.
  if (refused) notes.push(`${safe(repo)}: ${refused} of ${prs.length} PRs not read: none belongs to an issue of the window`);
  const coverage: Coverage = { listed: true, read: used, total: prs.length, limitHit, partial: limitHit || budgetSkipped > 0 || unavailable.length > 0, refused };
  return { events: kept.sort((a, b) => Date.parse(a.at) - Date.parse(b.at) || cmp(a.id, b.id)), unavailable, notes, links, listed: true, coverage };
}

/** The lines of `board.ts events`: one for each event, oldest first, `<time BRT>  <id>  <from> → <to>[?]  <what moved it>`, a state whose
 * facts were not all known marked `?` with `(<facts> unknown)`. */
export function eventLines(events: AnyEvent[]): string[] {
  return events.map((e) => `${brt(e.at)}  ${safe(e.id)}  ${e.from === null ? "-" : safe(e.from)} → ${safe(e.to)}${e.unknown ? "?" : ""}  ${safe(e.src.kind)}${e.src.ref ? ` ${safe(e.src.ref)}` : ""}${e.unknown ? `  (${e.unknown.map(safe).join(", ")} unknown)` : ""}`);
}

/** A line of an app's runs.jsonl, reduced to what the replay reads: times as ISO (UTC), the steps in the order run, the gap, the commit's first 8 hex digits, whether the
 * run made its own record (`notes`) and why a skipped line skipped (`skip`, a fixed name sorted from `why` by SKIP_PATTERNS, null on any other line; `paused` is `skip === "paused"`).
 * Nothing else of the line is kept, `why` above all: it is free text, often a shell line holding local paths. */
export type ReleaseRun = {
  started: string;
  ended: string | null;
  outcome: string;
  cause: string;
  steps: [string, number][];
  gapMin: number | null;
  commit: string | null;
  record: boolean;
  paused: boolean;
  skip: SkipReason | null;
};

/** Why a skipped line skipped: the owner's pause, another run holding the lock, nothing new to release (main is serving, nothing it watches changed, or it is behind the last tried commit), any other reason. */
export type SkipReason = "paused" | "lock" | "unchanged" | "other";

/** How `why` of a skipped line is sorted into a SkipReason, in order, by the words release-cron/release-cron.ts writes (`run <pid> still going`, `main <8 hex> is serving as`, `nothing under <paths> changed since`,
 * `<8 hex> is behind <8 hex>`); a line worded otherwise is "other". Held against quotes of those lines by tests/unit/devflow_events.cue. */
export const SKIP_PATTERNS: [SkipReason, RegExp][] = [
  ["paused", /^paused$/],
  ["lock", /^run \d+ still going$/],
  ["unchanged", /^nothing under /],
  ["unchanged", /^main [0-9a-f]{8} is serving/],
  ["unchanged", /^[0-9a-f]{8} is behind /],
];

/** The reason a skipped line's `why` gives, null for a line that is no skip. */
export function skipOf(outcome: string, why: unknown): SkipReason | null {
  if (outcome !== "skipped") return null;
  const w = typeof why === "string" ? why : "";
  return SKIP_PATTERNS.find(([, re]) => re.test(w))?.[0] ?? "other";
}

const OUTCOMES = ["released", "failed", "skipped", "dry", "bisect", "stopped"];

/** The reduced lines of an app's runs.jsonl `text`, and the lines that could not be (named by app and line number, never by content): not JSON, no outcome the loop names, no start
 * time, an end time that is no time, a step the loop has not, a step time that is not a number, a cause that is no name. */
export function reduceRuns(text: string, app: string): { runs: ReleaseRun[]; invalid: string[]; notes: string[] } {
  const runs: ReleaseRun[] = [];
  const invalid: string[] = [];
  const notes: string[] = [];
  const steps = Object.keys(eventsData.release.stepPhase);
  text.split("\n").forEach((raw, i) => {
    if (!raw.trim()) return;
    const bad = (why: string) => void invalid.push(`${safe(app)} line ${i + 1}: ${why}`);
    // deno-lint-ignore no-explicit-any
    let r: any;
    try {
      r = JSON.parse(raw);
    } catch {
      return bad("not JSON");
    }
    if (!r || typeof r !== "object" || Array.isArray(r)) return bad("not an object");
    if (typeof r.outcome !== "string" || !OUTCOMES.includes(r.outcome)) return bad("no outcome the loop names");
    if (typeof r.started !== "string" || !Number.isFinite(Date.parse(r.started))) return bad("no start time");
    let ended: string | null = null;
    if (r.ended !== undefined && r.ended !== null) {
      if (typeof r.ended !== "string" || !Number.isFinite(Date.parse(r.ended))) return bad("an end time that is no time");
      ended = new Date(Date.parse(r.ended)).toISOString();
    }
    const done: [string, number][] = [];
    if (r.steps !== undefined && r.steps !== null) {
      if (typeof r.steps !== "object" || Array.isArray(r.steps)) return bad("steps that are no object");
      for (const [name, secs] of Object.entries(r.steps)) {
        if (!steps.includes(name)) return bad("a step the loop has not");
        if (typeof secs !== "number" || !Number.isFinite(secs) || secs < 0) return bad("a step time that is not a number");
        done.push([name, Math.round(secs)]);
      }
    }
    if (r.cause !== undefined && r.cause !== null && (typeof r.cause !== "string" || !/^[A-Za-z]{1,32}$/.test(r.cause))) return bad("a cause that is no name");
    // A cause this version does not know is read as none, and said.
    const known = typeof r.cause === "string" && (eventsData.release.causes as string[]).includes(r.cause);
    if (typeof r.cause === "string" && !known) notes.push(`${safe(app)} line ${i + 1}: a cause this version does not know is read as none`);
    runs.push({
      started: new Date(Date.parse(r.started)).toISOString(),
      ended,
      outcome: r.outcome,
      cause: known ? r.cause : "",
      steps: done,
      gapMin: typeof r.gap === "number" && Number.isFinite(r.gap) && r.gap >= 0 ? r.gap : null,
      commit: typeof r.commit === "string" && /^([0-9a-f]{8}|[0-9a-f]{40})$/i.test(r.commit) ? r.commit.slice(0, 8).toLowerCase() : null,
      record: typeof r.notes === "string" && r.notes !== "",
      paused: r.why === "paused",
      skip: skipOf(r.outcome, r.why),
    });
  });
  return { runs, invalid, notes };
}

/** Where release-cron keeps each app's state (release-cron.ts), `<dir>/<app>/runs.jsonl`. */
export const runsDir = () => `${Deno.env.get("HOME") ?? "."}/.cache/pronto/release-cron`;

/** The release events of `apps` (null: every app with a runs.jsonl under `dir`) of the last `days` days, oldest first. Each app's whole file is read, a few ms, and replayed
 * (replay.js releaseReplay), so the state at the start of the window is right; the events that fell in the window are kept (`opts.full`: all of them). Local reads only: no network, no cache. A file
 * that is missing, a line that could not be reduced and a run line left out are named in `unavailable`, and the other apps are still read. */
export function releaseEvents(apps: string[] | null, days: number, now: Date, dir: string = runsDir(), opts: { full?: boolean; runs?: boolean } = {}): { events: ReleaseEvent[]; unavailable: string[]; runs?: Record<string, ReleaseRun[]> } {
  const unavailable: string[] = [];
  const events: ReleaseEvent[] = [];
  const runsOf: Record<string, ReleaseRun[]> = {};
  const sinceMs = now.getTime() - days * 86400000;
  // What is printed of the directory: the default as `~/.cache/...`, never the expanded home; `--runs` as given.
  const shown = dir === runsDir() ? "~/.cache/pronto/release-cron" : dir;
  let names = apps;
  if (names === null) {
    try {
      names = [...Deno.readDirSync(dir)].filter((e) => e.isDirectory).map((e) => e.name).filter((n) => {
        try {
          return Deno.statSync(`${dir}/${n}/runs.jsonl`).isFile;
        } catch {
          return false;
        }
      }).sort(cmp);
    } catch (e) {
      return { events, unavailable: [`release-cron: cannot read ${safe(shown)}: ${safe((e as Error).name)}`] };
    }
  }
  for (const app of names) {
    if (!/^[a-z0-9][a-z0-9-]{0,62}$/.test(app)) {
      unavailable.push(`${safe(app)}: not an app name`);
      continue;
    }
    let text: string;
    try {
      text = Deno.readTextFileSync(`${dir}/${app}/runs.jsonl`);
    } catch (e) {
      unavailable.push(`${app}: cannot read ${safe(shown)}/${app}/runs.jsonl: ${e instanceof Deno.errors.NotFound ? "no such file" : safe((e as Error).name)}`);
      continue;
    }
    const red = reduceRuns(text, app);
    runsOf[app] = red.runs;
    unavailable.push(...red.invalid.map((m) => `${m}: left out`), ...red.notes);
    const r = releaseReplay(red.runs, app, { readAt: now.toISOString() }) as { events: ReleaseEvent[]; notes: { at: string; text: string }[] };
    events.push(...(opts.full ? r.events : r.events.filter((e) => Date.parse(e.at) >= sinceMs)));
    unavailable.push(...r.notes.filter((n) => Date.parse(n.at) >= sinceMs).map((n) => n.text));
  }
  events.sort((a, b) => Date.parse(a.at) - Date.parse(b.at) || cmp(a.id, b.id));
  return opts.runs ? { events, unavailable, runs: runsOf } : { events, unavailable };
}
