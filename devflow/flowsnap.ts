// The snapshot `board.ts flow` is made of (devflow/stats.cue #FlowSnapshot): the issue stats of today's `flow`, the metrics of the PR, release and issue machines and the lead time from
// Ready, each for this window and the last, their comparison and the verdict. Built from events only (flow.js, pure) and read by two surfaces, the terminal (`flowTextLines`) and the page
// (render.js flowHtml), so they cannot differ; a snapshot saved with `--json` renders later with no read at all (`pageFromSnapshot`). Titles, branches, paths and comments never get here:
// the events and links hold keys, states and times, and everything printed goes through `safe`.
import { boardUnread, bottlenecks, compareWindows, plural, doraOf, flowLines, flowStats, flowVerdict, leadStages, machineStats, measureOf, reachedKeys, timeOf, unreadOf } from "./flow.js";
import { flowHtml } from "./render.js";
import { whatIfLines } from "./whatif.js";
import { safe } from "./now.ts";
import type { AnyEvent, PrLink, ReleaseRun } from "./events.ts";
import type { QueueFacts } from "./queue.ts";

const DAY = 86400000;

// deno-lint-ignore no-explicit-any
type Json = any;

/** What `flow` read: the issue side of today's verb (`flowStatus`: null when the board could not be read), the PR events of both windows and their links, the release events, the DORA
 * file's figures and what could not be read. `prRead` and `releaseRead` say the machine could be read at all (else it is absent from the snapshot). */
export type FlowReads = {
  now: Date;
  days: number;
  issue: { stats: Json; transitions: Json[]; waiting: Json[]; lines: string[]; issueEvents: AnyEvent[]; open: Record<string, number> } | null;
  stateRoles: Record<string, string>;
  prEvents: AnyEvent[];
  links: Record<string, PrLink>;
  prRead: boolean;
  /** The list of pull requests or its read was partial or failed (the list's limit, the budget, an error): what rests on them is not compared. */
  prPartial: boolean;
  /** Pull requests a `wanted` refused (none names an issue of the window): only the last window's pull request figures are then incomplete. */
  prRefused: boolean;
  releaseEvents: AnyEvent[];
  releaseRead: boolean;
  /** Each app's reduced runs.jsonl lines (no `why`): what a gap or fixFirst what-if moves. Absent in reads made without them. */
  releaseRuns?: Record<string, ReleaseRun[]>;
  /** What a slots or fixFirst what-if needs of the board: `facts` of each issue, `events` of every issue read (not cut at the window), the policy today, and how many issues the read left out. Null unless asked for and read. */
  queue?: { facts: Record<string, QueueFacts>; events: AnyEvent[]; today: { slots: Record<string, number>; reserved: number; order: string; jump: string[] }; unread: number } | null;
  dora: Json | null;
  unavailable: string[];
  /** What the read left out on purpose or for its budget: shown, never an error. */
  notes: string[];
};

/** Which pull requests `flow` reads: every one updated in the last window, and an older one only when it names an issue that reached Merged, Live or Done in either window (`now - 2 * days` to now), as its keys say. */
export function wantedOf(issueEvents: AnyEvent[], now: Date, days: number): (p: { updatedAt: string; link?: { keys: string[] } }) => boolean {
  const keys = new Set(reachedKeys(issueEvents, { from: new Date(now.getTime() - 2 * days * DAY).toISOString(), to: now.toISOString() }));
  return (p) => Date.parse(p.updatedAt) >= now.getTime() - days * DAY || (p.link?.keys ?? []).some((k) => keys.has(k));
}

/** The snapshot of `reads`. `stats` and `summary` are those of the last `days` days, as `status` keeps them. `opts.whatif` are the what-ifs asked for (whatif.js whatIfsOf), kept in the snapshot as they are. */
export function snapshotOf(r: FlowReads, opts: { whatif?: Json[] } = {}): Json {
  const at = (back: number) => new Date(r.now.getTime() - back * r.days * DAY).toISOString();
  const cur = { from: at(1), to: at(0) };
  const prev = { from: at(2), to: at(1) };
  const issueEvents = r.issue?.issueEvents ?? [];
  const machinesOf = (win: { from: string; to: string }, open?: Record<string, number>, prPartial = r.prPartial) => ({
    ...(r.prRead ? { pr: { ...machineStats(r.prEvents, "pr", win), partial: prPartial } } : {}),
    ...(r.releaseRead ? { release: machineStats(r.releaseEvents, "release", win) } : {}),
    ...(r.issue ? { issue: machineStats(issueEvents, "issue", win, open ? { open } : {}) } : {}),
  });
  const unreadSources = { pr: !r.prRead, release: !r.releaseRead };
  const leadOf = (win: { from: string; to: string }) => (r.issue ? leadStages(issueEvents, r.prEvents, r.releaseEvents, r.links, win, { unread: unreadSources }) : null);
  const machines = machinesOf(cur, r.issue?.open);
  const previous = { machines: machinesOf(prev, undefined, r.prPartial || r.prRefused), lead: leadOf(prev) };
  const lead = leadOf(cur);
  const ranked = r.issue ? bottlenecks(issueEvents, r.prEvents, r.releaseEvents, r.links, cur, { unread: unreadSources }) : null;
  const stats = r.issue?.stats ?? flowStats([], r.now, r.days, {});
  const snap: Json = {
    at: r.now.toISOString(),
    window: r.days,
    summary: r.issue?.lines[0] ?? `flow ${r.days}d: the board could not be read`,
    stats,
    stateRoles: r.stateRoles,
    transitions: r.issue?.transitions ?? [],
    waiting: r.issue?.waiting ?? [],
    machines,
    previous,
    lead,
    bottlenecks: ranked,
    compare: compareWindows({ machines, lead, prPartial: r.prPartial }, { ...previous, prPartial: r.prPartial }),
    unavailable: r.unavailable,
    notes: r.notes,
    ...(r.dora ? { dora: r.dora } : {}),
    ...(opts.whatif ? { whatif: opts.whatif } : {}),
  };
  return { ...snap, verdict: flowVerdict(snap) };
}

const d = (ms: unknown) => {
  const x = typeof ms === "number" && Number.isFinite(ms) ? ms : null;
  return x === null ? "n/a" : x >= DAY ? `${(x / DAY).toFixed(1)}d` : x >= 3600000 ? `${(x / 3600000).toFixed(1)}h` : `${Math.round(x / 60000)}m`;
};
/** A figure's time (`p50` or `p85`) as `d` says it: n/a when it is over no sample. */
const dv = (v: Json, key = "p50") => d(timeOf(v, key));
/** A figure's time as `dv` says it, with `≥ ` before it when issues still waiting for a release are counted at their wait so far (`open`): a lower bound. */
const dw = (v: Json, key = "p50") => `${Number.isInteger(v?.open) && v.open > 0 ? "≥ " : ""}${dv(v, key)}`;
const pc = (x: unknown) => (typeof x === "number" && Number.isFinite(x) ? `${(x * 100).toFixed(1)}%` : "n/a");

/** The lines `flow` prints: the verdict first, today's lines (the summary and each role), then the blocks of the lead time, the pull requests, the releases, the lanes and the comparison, then what could not be read. */
export function flowTextLines(s: Json): string[] {
  // An unread board has no lines of its own: its stats are empty, and "nothing reached Merged" would say the board was read.
  const out: string[] = [safe(flowVerdict(s)), ...(boardUnread(s) ? [] : flowLines(s.stats, s.window).map(safe))];
  const stateLines = (states: Json, bound: string[] = []) => Object.entries(states ?? {}).map(([k, v]: [string, Json]) => `    ${safe(k)}: p50 ${dv(v)} p85 ${dv(v, "p85")}, ${pc(v.share)} of time${v.unknownShare ? `, ${pc(v.unknownShare)} unknown${bound.includes(k) ? " (an upper bound)" : ""}` : ""}`);
  const l = s.lead;
  const un = unreadOf(s);
  if (l) {
    // A source that was not read is said so, never counted as nothing: no "0 released" without the releases, no "no linked PR" without the pull requests.
    const counts = [
      // A snapshot saved before the one lead-time rule has no noRun and no open: it keeps its wording (its waiting issues were left out, not counted).
      ...(un.pr ? ["what was released is not known"] : un.release ? ["releases not read"] : "noRun" in l ? [`${l.released} released, ${l.notReleased} still waiting (counted to the window's end), ${l.noRun} with no release run to wait for`] : [`${l.released} released, ${l.notReleased} not yet`]),
      ...(un.pr ? [] : [`${l.noRelease} with no release app`]),
      un.pr ? "the pull requests were not read" : `${l.unlinked} with no linked PR, ${l.unread} with PRs not read`,
    ].join(", ");
    out.push(`lead from Ready (${plural(l.count, "issue")}: ${counts}${un.pr ? "" : `; ${l.followUps} follow-up PRs left out`}):`);
    out.push(`  Ready to merge p50 ${dw(l.toMerge)} p85 ${dw(l.toMerge, "p85")}; Ready to release ${un.release || un.pr || !l.toRelease ? `n/a (${un.release ? "releases" : "pull requests"} not read)` : `p50 ${dw(l.toRelease)} p85 ${dw(l.toRelease, "p85")} (${l.toRelease.count}${l.toRelease.open > 0 ? `, ${l.toRelease.open} still waiting` : ""})`}`);
    for (const [k, v] of Object.entries(l.stages) as [string, Json][]) {
      // A stage null is a source not read (the gap and the run rest on the pull requests and the releases), never 0.
      if (v === null) out.push(`  ${safe(k)}: n/a (${un.release ? "releases" : "pull requests"} not read)`);
      else out.push(`  ${safe(k)}: p50 ${dw(v)} p85 ${dw(v, "p85")}, ${pc(v.share)} of lead${v.unknownShare ? `, ${pc(v.unknownShare)} unknown` : ""}${v.open > 0 ? ` (${plural(v.count, "issue")}, ${v.open} still waiting, counted to the window's end)` : ""}`);
    }
    for (const [k, v] of Object.entries(l.prStates) as [string, Json][]) out.push(`    pr ${safe(k)}: ${pc(v.share)} of the PR stage${v.unknownShare ? `, ${pc(v.unknownShare)} unknown` : ""}`);
  }
  const b = s.bottlenecks;
  if (b?.rows?.length) {
    out.push(`bottlenecks (share of the lead from Ready, ${plural(b.count, "issue")}; wait ${pc(b.wait)}, work ${pc(b.work)}, unknown ${pc(b.unknown)}):`);
    const rowLine = (kind: string, n: number, v: Json) => `  ${kind.padEnd(7)}${n}. ${`${safe(v.machine)} ${safe(v.state)}`.padEnd(24)} ${pc(v.share).padStart(6)}  p50 ${d(v.p50)} p85 ${d(v.p85)}  (${plural(safe(String(v.items)), "issue")}${v.unknownShare ? `, ${pc(v.unknownShare)} unknown` : ""})`;
    for (const kind of ["wait", "work"]) (b.rows as Json[]).filter((v) => v.kind === kind).slice(0, 5).forEach((v, n) => out.push(rowLine(kind, n + 1, v)));
    (b.rows as Json[]).filter((v) => v.kind === "unknown").slice(0, 5).forEach((v, n) => out.push(rowLine("unknown", n + 1, v)));
  }
  const pr = s.machines?.pr;
  if (pr) {
    out.push(`pull requests (${pr.count} finished: ${pr.merged} merged, ${pr.closed} closed, ${pr.perDay}/day${pr.partial ? "; partial: not all were read, so not compared" : ""}):`);
    out.push(`  to merge p50 ${dv(pr.toMerge)} p85 ${dv(pr.toMerge, "p85")}; went red ${pc(pr.red.share)} (${pr.red.prs}), fixed in p50 ${dv(pr.red.fix)} p85 ${dv(pr.red.fix, "p85")}, ${pr.red.unfixed} closed red`);
    out.push(`  Codex rounds p50 ${pr.rounds.p50} p85 ${pr.rounds.p85} max ${pr.rounds.max}: 0:${pr.rounds.dist["0"]} 1:${pr.rounds.dist["1"]} 2:${pr.rounds.dist["2"]} 3+:${pr.rounds.dist["3+"]}, ${pr.rounds.unknown} unknown`);
    out.push(...stateLines(pr.states));
  }
  if (un.pr) out.push("pull requests: not read");
  const rel = s.machines?.release;
  if (un.release) out.push("releases: not read");
  if (rel) {
    out.push(`releases (${rel.runs} runs: ${rel.outcomes.released} released, ${rel.outcomes.failed} failed, ${rel.outcomes.stopped} stopped):`);
    out.push(`  success ${rel.success === null ? "n/a" : pc(rel.success)}; run p50 ${dv(rel.run)} p85 ${dv(rel.run, "p85")}${Object.keys(rel.causes).length ? `; causes ${Object.entries(rel.causes).map(([k, v]) => `${safe(k)} ${v}`).join(", ")}` : ""}`);
    for (const [k, v] of Object.entries(rel.steps) as [string, Json][]) out.push(`    step ${safe(k)}: p50 ${dv(v)} p85 ${dv(v, "p85")} (${v.count})`);
    out.push(...stateLines(rel.states, ["failed"]));
  }
  const lanes = s.machines?.issue?.lanes;
  if (lanes && Object.keys(lanes).length) out.push(`lanes: ${Object.entries(lanes).map(([k, v]: [string, Json]) => `${safe(k)} ${v.done} done (${v.perDay}/day)${v.wip === null ? "" : `, ${v.wip} in work`}`).join("; ")}`);
  if (s.compare?.length) {
    out.push(`vs last ${s.window}d:`);
    for (const c of s.compare as Json[]) out.push(`  ${safe(c.name)}: ${safe(c.say)}`);
  }
  for (const w of s.whatif ?? []) out.push(...whatIfLines(w).map(safe));
  for (const u of s.unavailable ?? []) out.push(`unavailable: ${safe(u)}`);
  for (const u of s.notes ?? []) out.push(`note: ${safe(u)}`);
  return out;
}

/** The page of a snapshot saved by `--json`: parsed, refused when it has no `at` that is a time or no `stats`, then rendered like any other (render.js escapes every string in it). No read of any kind. */
export function pageFromSnapshot(text: string): string {
  let snap: Json;
  try {
    snap = JSON.parse(text);
  } catch {
    throw new Error("it is not JSON");
  }
  if (!snap || typeof snap !== "object" || Array.isArray(snap) || !Number.isFinite(Date.parse(snap.at)) || typeof snap.at !== "string") throw new Error("it is no flow snapshot (no `at` that is a time)");
  if (!snap.stats || typeof snap.stats !== "object" || Array.isArray(snap.stats) || !Number.isInteger(snap.window)) throw new Error("it is no flow snapshot (no `stats` or `window`)");
  return flowHtml(snap, { now: snap.at, work: new Set(measureOf().work) });
}

/** The page of a snapshot just built. */
export const pageOf = (snap: Json) => flowHtml(snap, { now: snap.at, work: new Set(measureOf().work) });

/** What `--dora <file>` keeps of a dashboard.ts `--json-out` file: its time and, per app, three figures (flow.js doraOf); null with a reason when the file is none. */
export function doraFrom(text: string): { dora: Json | null; why: string } {
  try {
    const dora = doraOf(JSON.parse(text));
    return dora ? { dora, why: "" } : { dora: null, why: "it has no `now` that is a time" };
  } catch {
    return { dora: null, why: "it is not JSON" };
  }
}
