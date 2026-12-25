// `board.ts why` for an issue, on the terminal and in the MCP server (mcp_flow.ts), made once: the same reads, the same cause (now.ts `stuckCause`, the rule `status` uses too) and the same data; only the words
// an error is told in (`say`) and the cleaning of a history (`history`) are each surface's own. Reads only. An issue's pull requests are those of the flow's prs.repos: a link to another repository is said to be
// outside them and never asked of gh.
import type { cmd } from "../intents/shell.ts";
import type { Board } from "./board/board.ts";
import { ageOf } from "./flow.js";
import { prHistory, type PrEvent } from "./events.ts";
import { brt, flowRepo, type ghOr, historyLines, lastCommitIn, prRefs, prStateOf, safe, stuckCause, whyPrData, whyPrLines } from "./now.ts";
import { prFacts } from "./prs.ts";
import { contextOf, waits } from "./queue.ts";
import { issueReplay } from "./replay.js";
import type { DevFlow } from "./spec.ts";

type Gh = typeof ghOr;

/** What a surface decides: gh, the git runner and the path of the repository (the issue's last commit), `say` (an error in the surface's words: `pr` for a pull request that could not be read, `history` for its timeline), and `history`
 * (what a surface makes of a pull request's events before it says them: `{history}`, and any more fields to say beside it). */
export type WhyIo = {
  gh: Gh;
  git?: typeof cmd;
  repo: string;
  say: (e: unknown, what: "pr" | "history") => string;
  history?: (events: PrEvent[] | null) => { history: unknown[] | null } & Record<string, unknown>;
};

/** One pull request's `why`: its data (`whyPrData`), the lines the terminal prints (`whyPrLines`, with its history) and the history's error, or null. A pull request gh cannot read throws. */
export async function whyPr(repo: string, n: number, flow: DevFlow, at: Date, io: Pick<WhyIo, "gh" | "say" | "history">) {
  const facts = await prFacts(repo, n, flow, at, io.gh);
  let events: PrEvent[] | null = null;
  let error: string | null = null;
  try {
    events = await prHistory(repo, n, flow, at, io.gh, { updatedAt: facts.updatedAt, head: facts.headFull });
  } catch (e) {
    error = io.say(e, "history");
  }
  const { history, ...cut } = io.history ? io.history(events) : { history: events };
  return { data: { ...whyPrData(repo, n, facts, history, error), ...cut } as Record<string, unknown>, lines: whyPrLines(repo, n, facts, events ? historyLines(events, at) : ["  history (BRT): unavailable"]), error };
}

/** An issue's `why`: `data` is what `--json` prints (its state and age, when it entered the state, the cause `stuckCause` names, its moves, its history as `issueReplay` says it and the data of each linked pull request of the flow's repositories that is
 * open, or that could not be read or lies outside the flow's repositories: `{pr, unavailable}`), `notes` what the history could not tell, `prs` those pull requests' data and lines, and `failed` whether anything was not read (a flow pull request, a history, or a cause that is unknown; a pull request outside the flow's repositories alone fails nothing but an issue that holds a slot, whose cause it makes unknown). A board error throws. */
export async function whyIssue(board: Board, project: string, flow: DevFlow, key: string, at: Date, io: WhyIo) {
  const ctx = await contextOf(board, flow, project);
  const issue = await board.issue(key);
  const state = ctx.stateName(issue.state);
  const role = ctx.roleAt(issue.state);
  const read = board.stateMoves ? await board.stateMoves(project, issue.id) : null;
  const moves = read ? read.map((m) => ({ to: ctx.stateName(m.to), at: m.at })) : null;
  // The history is the same single read, replayed to the flow's roles (replay.js issueReplay).
  const replay = read ? issueReplay({ key, createdAt: issue.created_at ?? "", state: issue.state, ...(ctx.lanes ? { lane: ctx.laneOf(issue) } : {}), moves: read.map((m) => ({ to: m.to, from: m.from ?? null, at: m.at })) }, (sid: string) => ctx.roleAt(sid)) : null;
  const entered = (moves ?? []).filter((m) => m.to === state && Number.isFinite(Date.parse(m.at))).sort((a, b) => Date.parse(b.at) - Date.parse(a.at))[0]?.at ?? null;
  const since = issue.updated_at ?? "";
  const urls = (await board.links(project, issue.id)).map((l) => l.url);
  // Each linked pull request of the flow's repositories is read once, all together; one of another repository is named and not read at all.
  const all = [...new Map(prRefs(urls).map((r) => {
    const repo = flowRepo(flow.prs.repos, r.repo);
    return [`https://github.com/${repo ?? r.repo}/pull/${r.n}`, { repo: repo ?? r.repo, n: r.n, outside: !repo }] as const;
  })).entries()];
  const reads = new Map<string, Awaited<ReturnType<typeof prStateOf>>>(await Promise.all(all.filter(([, r]) => !r.outside).map(async ([url]) => [url, await prStateOf(url, io.gh)] as const)));
  const holds = ["implementing", "review"].includes(role ?? "") && !waits(ctx, issue);
  let cause = `stuckOf does not apply: ${safe(state)} holds no slot`;
  let stuck = "n/a" as string | null;
  let known = true;
  if (holds) {
    const c = await stuckCause({ key, state, since, urls, review: role === "review" }, { repos: flow.prs.repos, pr: (url) => Promise.resolve(reads.get(url) ?? { read: false as const }), lastCommit: (k) => lastCommitIn(io.repo, flow.board.project.identifier, k, io.git) }, at, flow.stuckHours);
    cause = c.cause;
    known = c.known;
    stuck = c.known ? c.stuck?.why ?? null : "n/a";
  }
  const prs: { data: Record<string, unknown>; lines: string[]; error: string | null }[] = [];
  for (const [url, ref] of all) {
    const name = `${ref.repo}#${ref.n}`;
    if (ref.outside) {
      prs.push({ data: { pr: name, unavailable: "outside the flow's repositories" }, lines: [`${name} outside the flow's repositories: not read`], error: null });
      continue;
    }
    const r = reads.get(url)!;
    if (!r.read) prs.push({ data: { pr: name, unavailable: "not read" }, lines: [`${name} unavailable (not read)`], error: "not read" });
    else if (r.pr) {
      try {
        prs.push(await whyPr(ref.repo, ref.n, flow, at, io));
      } catch (e) {
        const error = io.say(e, "pr");
        prs.push({ data: { pr: name, unavailable: error }, lines: [`${name} unavailable (${error})`], error });
      }
    }
  }
  const data = { key, state, age: ageOf(since, at), since: since || null, entered, stuck, cause, moves, history: replay ? replay.events : null, prs: prs.map((p) => p.data) };
  return { data, notes: (replay?.notes ?? []) as string[], prs, linked: all.length > 0, failed: !known || prs.some((p) => p.error) };
}

/** The lines `board.ts why` prints for an issue: its state and age, the cause, its history (BRT), then each pull request's `why`. */
export function whyIssueLines(r: Awaited<ReturnType<typeof whyIssue>>, at: Date | string | number): string[] {
  const d = r.data;
  const out = [`${d.key} ${safe(d.state)}, ${d.age}${d.entered ? ` (entered ${brt(d.entered)})` : ""}`, `  stuck: ${d.cause}`];
  if (d.history) {
    out.push(...historyLines(d.history, at));
    for (const n of r.notes) out.push(`  history: ${safe(n)}`);
  } else out.push("  history (BRT): unavailable (this board gives no state moves)");
  if (!r.prs.length) out.push(r.linked ? "  open pull requests: none open" : "  open pull requests: none linked");
  for (const p of r.prs) for (const l of p.lines) out.push(`  ${l}`);
  return out;
}
