// The reads behind `board.ts flow`, in one place so that the verb and the MCP server (change 4c) make the same ones: the board's issues and their moves, the pull requests of the flow's
// repositories (GitHub, through the cache `events` keeps), release-cron's runs.jsonl on this machine, and, only when a slots or fixFirst what-if asks for it, the whole issue queue (Plane only,
// inside the cap and the cache of the issue events). Nothing here decides anything: it fills a `FlowReads` that flowsnap.ts (snapshotOf) and whatif.js (whatIfOf) turn into figures, pure.
import type { Board } from "./board/board.ts";
import { contextOf, flowStatus, issueEvents, pace, type Pace, queueFactsOf, type ReadCache } from "./queue.ts";
import { type AnyEvent, type PrCost, prEvents, releaseEvents } from "./events.ts";
import { doraFrom, type FlowReads, wantedOf } from "./flowsnap.ts";
import { safe } from "./now.ts";
import type { DevFlow } from "./spec.ts";

/** What the reads are made on: the flow, the board (null when it has no token), its project and a constructor of the read cache the verbs share. */
export type FlowReadCtx = { flow: DevFlow; board: Board | null; project: string; readCache: () => ReadCache };

/** `days` the window; `now` the clock (default now); `runs` another release-cron state directory; `dora` a saved `dashboard.ts --json-out` file; `queue` also read every issue of two windows for a slots or
 * fixFirst what-if; `progress` is told what the run has cost, every 30 s and at the end; `pace` spaces the activity reads (default queue.ts `pace`: a test injects its own). */
export type FlowReadOpts = { days: number; now?: Date; runs?: string; dora?: string; queue?: boolean; progress?: (line: string) => void; pace?: Pace };

/** Everything `flow` reads, as `FlowReads`. A source that cannot be read is named in `unavailable` and the others are still read (FLOW-10); nothing is printed here but through `opts.progress`. */
export async function flowReadsOf(c: FlowReadCtx, o: FlowReadOpts): Promise<FlowReads> {
  const { flow, board, project } = c;
  const days = o.days;
  const now = o.now ?? new Date();
  const unavailable: string[] = [];
  const notes: string[] = [];
  const reads = { reads: 0 };
  const cost: PrCost = { spent: 0, reads: 0, cached: 0 };
  // What this run costs: GraphQL points spent on pull requests and Plane's activity reads.
  const say = () => o.progress?.(`${reads.reads} Plane activity reads, ${cost.reads} pull requests read from GitHub, ${cost.cached} from the cache (${cost.spent} GraphQL points spent)`);
  const ticker = o.progress ? setInterval(say, 30000) : undefined;
  let issue: FlowReads["issue"] = null;
  let stateRoles: Record<string, string> = {};
  let queue: FlowReads["queue"] = null;
  const prs: AnyEvent[] = [];
  const links: Record<string, { keys: string[]; apps: string[] }> = {};
  // With no repository configured the pull request source is read and empty: nothing failed, nothing is partial. A repository whose list fails makes it unread (below).
  let prRead = true;
  let prPartial = false;
  let prRefused = false;
  let rel: ReturnType<typeof releaseEvents> = { events: [], unavailable: [] };
  let releaseRead = true;
  let dora = null;
  try {
    if (!board) unavailable.push("board: no token: PLANE_TOKEN, or Secret Manager's (bin/pronto connect plane says how)");
    else {
      try {
        const cache = c.readCache();
        const all = await board.issues(project, true);
        const ctx = await contextOf(board, flow, project);
        stateRoles = Object.fromEntries(ctx.states.map((s) => [ctx.stateName(s.id), ctx.roleAt(s.id)]).filter(([, r]) => r));
        try {
          issue = await flowStatus(board, ctx, all, now, days, cache, o.pace, reads);
          // The whole queue, only for a what-if that moves it: every issue updated in the two windows, its events not cut, from the same moves cache and inside the same cap (a rate limit or the cap leaves some out, said in `notes`, and the what-if is partial).
          if (o.queue) {
            const ev = await issueEvents(board, ctx, all, now, 2 * days, cache, 250, o.pace ?? pace, { full: true });
            queue = { facts: queueFactsOf(ctx, all), events: ev.events, unread: ev.unread, today: { slots: { ...ctx.slots, factory: ctx.slots.factory ?? 0 }, reserved: ctx.reserved, order: flow.queue.order ?? "ready", jump: flow.queue.jump ?? ["P0", "P1"] } };
            notes.push(...ev.unavailable);
          }
        } finally {
          cache.save(new Set(all.map((i) => i.id)));
        }
      } catch (e) {
        // Plane's status code and nothing it said: its body can hold anything.
        const code = /^plane \w+ \S+: ([1-5]\d\d)\b/.exec(String((e as Error).message))?.[1];
        unavailable.push(`board: unavailable${code ? ` (HTTP ${code})` : ""}`);
      }
    }
    // The last window and the one before it: both read at once, from the same caches `events` and `why` keep. A pull request that is open and not cached is not read
    // (nothing here measures an open one), an older one is read only when it names an issue that finished in either window (`wantedOf`), and the whole run, every repository together, stops starting reads at 1000 GraphQL points.
    const wanted = issue ? wantedOf(issue.issueEvents, now, days) : undefined;
    for (const r of flow.prs.repos) {
      const got = await prEvents(r, 2 * days, flow, now, undefined, undefined, { full: true, terminalOnly: true, maxPoints: 1000, wanted, cost });
      prs.push(...got.events);
      Object.assign(links, got.links);
      unavailable.push(...got.unavailable);
      notes.push(...got.notes);
      if (!got.listed) prRead = false;
      if (got.coverage.partial) prPartial = true;
      if (got.coverage.refused) prRefused = true;
    }
    rel = releaseEvents(null, 2 * days, now, o.runs, { full: true, runs: true });
    unavailable.push(...rel.unavailable);
    releaseRead = !(rel.events.length === 0 && rel.unavailable.some((u) => u.startsWith("release-cron: cannot read")));
    if (o.dora) {
      try {
        const d = doraFrom(Deno.readTextFileSync(o.dora));
        dora = d.dora;
        if (!dora) unavailable.push(`--dora ${safe(o.dora)}: ${d.why}`);
      } catch (e) {
        unavailable.push(`--dora ${safe(o.dora)}: ${safe((e as Error).name)}`);
      }
    }
    say();
  } finally {
    if (ticker !== undefined) clearInterval(ticker);
  }
  return { now, days, issue, stateRoles, prEvents: prs, links, prRead, prPartial, prRefused, releaseEvents: rel.events, releaseRead, releaseRuns: rel.runs ?? {}, queue, dora, unavailable, notes };
}
