// The board's Ready queue (PRONTO-658), the verbs' logic behind board.ts so a unit case can run it on a
// fake Board (tests/unit/devflow_queue.cue): the flow's `queue.order` says how Ready is pulled, "ready"
// first in, first out by when each issue became Ready (flow.js readySince, from the board's state moves),
// "filed" by when each was filed, a design's children at their umbrella's place (PRONTO-1538); a bug at
// a priority of `queue.jump` (P1 or P0) jumps it, and each lane (engineer, SRE, architect) pulls the
// first of its own. There are no sprints. board.ts parses the
// arguments, prints and exits; the rules are flow.js's.
import { type Board, esc, type Issue, type NewIssue, type State } from "./board/board.ts";
import { doneAt, flagOf, flipOf, waitPlan, featureOf, laneSplit, heldOf, ageOf, bugPlace, claimOf, dayOf, claimText, claimWinner, flowLines, flowStats, measureOf, idleSessions, pairIdle, filedPlace, jumps, laneOf, mayStart, mergedByDay, nameOf, priorityOf, pullOrder, readySince, roleOf, staleOf, stuckLine, usageCap, usageLimit, usageLine, waitsRelease } from "./flow.js";
import type { Reading } from "./usage.ts";
import type { DevFlow, Role } from "./spec.ts";
import type { IssueEvent } from "./events.ts";
import { type prStateOf, safe, stuckCause } from "./now.ts";
import { move as hookMove } from "./hook.ts";
import { cmp, issueReplay } from "./replay.js";
import { FIX_FIRST_PREFIX } from "./fixfirst.js";
import { routeOf } from "./route.js";
import { inboxStatus, suggestionLines } from "./suggestions.ts";

const DAY = 86400000;
/** How many open issues of each wait state `flowStatus` reads the moves of. */
const WAITING = 30;

/** The flow's factory block (schema.cue `factory?`), typed here and not in spec.ts: spec.ts is baked into
 * the factory's controller image (factory/sandbox/controller/Dockerfile) and a change to it re-pins the
 * image. A block read short of a field takes route.js's defaults, the schema's. */
export interface FactoryCfg {
  /** The factory lane's slots; 0 (or no block): routing off. */
  lanes: number;
  modules?: string[];
  label?: string;
  optOut?: string;
  bugs?: string[];
  titles?: string[];
}

/** `fn` over `items`, at most `n` at a time: Plane limits a token to 300 calls a minute, and an activity
 * is one call an issue. */
async function pool<T, R>(items: T[], n: number, fn: (x: T) => Promise<R>): Promise<R[]> {
  const out: R[] = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(n, items.length) }, async () => {
    for (let i = next++; i < items.length; i = next++) out[i] = await fn(items[i]);
  }));
  return out;
}

/** What the verbs read of the board once: its states and the flow's words for them, each issue's
 * modules (for its lane) and the bug label's id. */
export interface Ctx {
  flow: DevFlow;
  project: string;
  states: State[];
  slots: Record<string, number>;
  priorities: Record<string, string>;
  bugLabel: string | null;
  /** The id of the feature label, when the board has it. */
  featureLabel: string | null;
  /** The id of the on-hold label, when the board has it: the queue skips an issue that carries it. */
  holdLabel: string | null;
  /** The engineer slots only feature issues take: the flow's, as many as the engineers at most, none while the board has no feature label. */
  reserved: number;
  /** The id of the label of a flip issue waiting for a release (flow.waitLabel), when the board has it. */
  waitLabel: string | null;
  /** The weekly usage reading kept on this machine, null when there is none or it cannot be used (flow.js usageCap). */
  reading: Reading | null;
  /** The flow's factory block (schema.cue `factory?`), undefined when it writes none; `lanes: 0` is routing off. */
  factory?: FactoryCfg;
  /** Whether the modules and labels were read (a lane and a bug label need them). */
  lanes: boolean;
  stateId(name: string): string;
  roleId(role: Role): string;
  stateName(id: string): string;
  roleAt(id: string): Role | null;
  laneOf(i: Issue): string;
  key(i: Issue): string;
}

/** The context for a verb. `lanes: false` (file) skips the modules and the labels, the slowest reads (PRONTO-341). */
export async function contextOf(board: Board, flow: DevFlow, project: string, lanes = true, reading: Reading | null = null): Promise<Ctx> {
  const [states, modulesOf, labels] = await Promise.all([
    board.states(project),
    lanes ? board.modulesByIssue(project) : Promise.resolve(new Map<string, string[]>()),
    lanes ? board.labels(project) : Promise.resolve([]),
  ]);
  const stateName = (id: string) => states.find((s) => s.id === id)?.name ?? "?";
  const stateId = (n: string) => states.find((s) => s.name === n)?.id ?? (() => { throw new Error(`no state ${n}: run bin/pronto connect plane`); })();
  const featureLabel = labels.find((l) => l.name === flow.featureLabel)?.id ?? null;
  // The factory lane (route.js routeOf): an engineer-lane issue the flow's factory block routes goes to
  // the factory, and `slots.factory` counts what the factory builds at once. `lanes: 0` or no block: off.
  const factory = (flow as DevFlow & { factory?: FactoryCfg }).factory;
  const routed = !!factory && factory.lanes > 0;
  const labelName = new Map(labels.map((l) => [l.id, l.name]));
  const wordPriority = Object.fromEntries(Object.entries(flow.priorities).map(([p, v]) => [v.plane, p]));
  const bugLabel = labels.find((l) => l.name.toLowerCase() === "bug")?.id ?? null;
  return {
    flow,
    project,
    states,
    slots: { engineer: flow.team.engineers, SRE: flow.team.sre, architect: flow.team.architect, ...(routed ? { factory: factory!.lanes } : {}) },
    priorities: Object.fromEntries(Object.entries(flow.priorities).map(([p, v]) => [p, v.plane])),
    bugLabel,
    featureLabel,
    // At least one slot always takes any issue: a small team never reserves all of them for features.
    reserved: featureLabel ? Math.max(0, Math.min(flow.team.featureEngineers, flow.team.engineers - 1)) : 0,
    waitLabel: labels.find((l) => l.name === flow.waitLabel)?.id ?? null,
    holdLabel: labels.find((l) => l.name === flow.holdLabel)?.id ?? null,
    reading,
    ...(factory ? { factory } : {}),
    lanes,
    stateId,
    roleId: (r) => stateId(nameOf(flow.roles, r)),
    stateName,
    roleAt: (id) => roleOf(flow.roles, stateName(id)) as Role | null,
    laneOf: (i) => {
      const mods = modulesOf.get(i.id) ?? [];
      const base = laneOf(mods, flow.infra, flow.design);
      if (base !== "engineer" || !routed) return base;
      return routeOf({
        modules: mods,
        priority: wordPriority[i.priority] ?? "none",
        labels: (i.labels ?? []).map((id) => labelName.get(id) ?? id),
        title: i.name ?? "",
        bug: !!bugLabel && (i.labels ?? []).includes(bugLabel),
        feature: featureOf(i.labels, featureLabel),
      }, factory).lane === "factory" ? "factory" : base;
    },
    key: (i) => `${flow.board.project.identifier}-${i.sequence_id}`,
  };
}

export interface Queued {
  /** A feature issue: it may take a slot reserved for features. */
  feature: boolean;
  key: string;
  name: string;
  sequence: number;
  lane: string;
  /** When it became Ready (ISO), or null when the board cannot say. */
  readyAt: string | null;
  /** What order "filed" sorts by (ISO): its creation, or its umbrella's with `queue.childrenAtUmbrella`; null when the board cannot say. */
  filedAt: string | null;
  /** The number it sorts at in "filed" order: its umbrella's, or its own. */
  umbrella: number;
  /** The short age in Ready: "3h", "2d". */
  age: string;
  jump: boolean;
  /** The board's P0: it starts past the slots (flow.js mayStart). */
  urgent: boolean;
  /** "P1" or "P0" of a jumping bug, else null. */
  priority: string | null;
  starving: boolean;
}

/** Whether issue `i` is in `lane`: the lane the modules give it, or, for the lane "feature", an engineer's feature issue (the session of a slot reserved for them). */
export const inLane = (ctx: Ctx, i: Issue, lane: string) => (lane === "feature" ? ctx.laneOf(i) === "engineer" && featureOf(i.labels, ctx.featureLabel) : ctx.laneOf(i) === lane);

/** The Ready issues in the order they are pulled (`queue.order`): a jumping bug (P0's first), then the oldest in Ready, or the oldest filed.
 * `lane` keeps one lane's alone, before any activity is read. A Ready issue the board cannot date (no
 * move into Ready and no creation time) is an error, never a silent place in the queue.
 * `dates: false` (a pull, which only needs the order) reads no activity when the order is "filed": that order comes from the
 * list read's own fields (created_at, parent, priority, labels, state), so a queue of any size costs no call, and `readyAt` is
 * only what `cache` already holds (else null). In the "ready" order the date is the order, and is always read. */
export async function readyQueue(board: Board, ctx: Ctx, all: Issue[], now: Date, lane?: string, cache?: ReadCache, opts: { dates?: boolean; lanes?: string[] } = {}): Promise<Queued[]> {
  if (!ctx.lanes) throw new Error("readyQueue needs a context read with its lanes (contextOf(..., true))");
  // The lane "feature" is the engineer lane's feature issues alone (the session of a slot reserved for them).
  // An on-hold issue is skipped (the owner, 2026-12-04); it keeps its place for when the label is lifted.
  const ready = all.filter((i) => ctx.roleAt(i.state) === "ready" && !heldOf(i.labels, ctx.holdLabel) && (!lane || inLane(ctx, i, lane)) && (!opts.lanes || opts.lanes.includes(ctx.laneOf(i))));
  const readyId = ctx.roleId("ready");
  const q = ctx.flow.queue;
  const urgent = (q.jump ?? ["P0", "P1"]).map((p) => ctx.priorities[p]);
  const pName = (word: string) => Object.entries(ctx.priorities).find(([, w]) => w === word)?.[0] ?? null;
  const queued = await pool(ready, 8, async (i): Promise<Queued> => {
    // One activity read an issue, kept while the issue is unchanged (`updated_at`): a warm status reads none.
    const k = i.updated_at ? `ready:${i.id}@${i.updated_at}` : null;
    let readyAt = k ? cache?.get(k) ?? null : null;
    const needDates = (opts.dates ?? true) || q.order !== "filed";
    if (!readyAt && needDates) {
      const moves = board.stateMoves ? await board.stateMoves(ctx.project, i.id) : [];
      readyAt = readySince(moves, readyId, i.created_at ?? null);
      if (readyAt && k) cache?.set(k, readyAt);
    }
    if (!readyAt && needDates) throw new Error(`${ctx.key(i)} is Ready but the board gives neither a move into Ready nor a creation time`);
    const bug = !!ctx.bugLabel && (i.labels ?? []).includes(ctx.bugLabel);
    const jump = jumps(i.priority, bug, urgent);
    const place = filedPlace(i, all, q.order === "filed" && !!q.childrenAtUmbrella);
    if (q.order === "filed" && !place.filedAt) throw new Error(`${ctx.key(i)} is Ready but the board gives no creation time to file it by`);
    return {
      ...place,
      key: ctx.key(i), name: i.name, sequence: i.sequence_id, lane: ctx.laneOf(i), feature: featureOf(i.labels, ctx.featureLabel), readyAt, age: readyAt ? ageOf(readyAt, now) : "", jump, urgent: i.priority === ctx.priorities.P0,
      priority: jump ? pName(i.priority) : null, starving: readyAt ? staleOf(readyAt, now, ctx.flow.queue.starvingDays) : false,
    };
  });
  return pullOrder(queued.map((x) => ({ ...x, p0: x.jump && x.urgent })), q.order ?? "ready") as Queued[];
}

/** What the slots what-if (whatif.js queueWhatIf) knows of an issue, reduced at read time from the board list `flow` already holds: no title, no label id, no module. The attributes are as they are now, not as they were. */
export type QueueFacts = { key: string; sequence: number; lane: string; bug: boolean; priority: "P0" | "P1" | "P2" | "P3" | "none"; feature: boolean; filedAt: string | null; umbrella?: number; fixFirst: boolean };

/** `QueueFacts` of each of `all`, by key. The title is read only to see whether the issue is a failed release's fix-first issue (its name starts with fixfirst.js FIX_FIRST_PREFIX) and is dropped at once. */
export function queueFactsOf(ctx: Ctx, all: Issue[]): Record<string, QueueFacts> {
  const q = ctx.flow.queue;
  const pName = (word: string) => (Object.entries(ctx.priorities).find(([, w]) => w === word)?.[0] ?? "none") as QueueFacts["priority"];
  return Object.fromEntries(all.map((i) => {
    const place = filedPlace(i, all, q.order === "filed" && !!q.childrenAtUmbrella);
    const key = ctx.key(i);
    return [key, {
      key,
      sequence: i.sequence_id,
      lane: ctx.laneOf(i),
      bug: !!ctx.bugLabel && (i.labels ?? []).includes(ctx.bugLabel),
      priority: pName(i.priority),
      feature: featureOf(i.labels, ctx.featureLabel),
      filedAt: place.filedAt ?? null,
      ...(place.umbrella !== undefined ? { umbrella: place.umbrella } : {}),
      fixFirst: String(i.name ?? "").startsWith(FIX_FIRST_PREFIX),
    } as QueueFacts];
  }));
}

/** Whether an Implementing issue waits for a release and so holds no slot (flow.js waitsRelease). */
export const waits = (ctx: Ctx, i: Issue) => waitsRelease(ctx.roleAt(i.state), i.name, i.labels, ctx.waitLabel);

/** `reserved`: it waits only because the free slots are kept for feature issues. */
export interface Outcome { outcome: "started" | "lost" | "waits"; message: string; reserved?: boolean }

/** The session a claim names: a plain id (`local_x`), or none; anything else is refused, since it is written into a comment. */
function sessionOf(session?: string): string | null {
  if (!session) return null;
  if (!/^[\w.-]{1,64}$/.test(session)) throw new Error(`a session id is letters, digits, _ . - (at most 64), not ${JSON.stringify(session)}`);
  return session;
}

/** Starts an issue: Implementing, if its lane has a slot. From a pull (`claim`), only while the issue
 * is still Ready, and only for the pull whose claim came first (flow.js claimWinner): a pull that lost
 * answers "lost" and leaves the issue to the other (PRONTO-341). `now` and `nonce` are injected: the
 * claim compares comments' times against the clock. */
export async function start(board: Board, ctx: Ctx, k: string, opts: { claim?: boolean; now: () => Date; nonce?: string; session?: string }): Promise<Outcome> {
  const claim = opts.claim ?? false;
  const session = sessionOf(opts.session);
  const [issue, all] = await Promise.all([board.issue(k), board.issues(ctx.project, true)]);
  if (heldOf(issue.labels, ctx.holdLabel)) return { outcome: "waits", message: `${k} is on hold: lift the on-hold label first` };
  // Already Implementing (a start that moved the issue and was cut before it ended, then asked again): done, and written once. Counting the issue in its own lane would read the lane as full.
  if (!claim && ctx.roleAt(issue.state) === "implementing") return { outcome: "started", message: `${k} is already ${ctx.stateName(issue.state)}` };
  // A claiming start of an issue already Implementing is a retry when the claim that holds it is this session's (the factory's submit asks again after a cut), else another pull has it.
  if (claim && session && ctx.roleAt(issue.state) === "implementing") {
    const holder = claimOf(await board.comments(ctx.project, issue.id))?.session ?? null;
    if (holder === session) return { outcome: "started", message: `${k} is already ${ctx.stateName(issue.state)}, claimed by ${session}` };
    return { outcome: "lost", message: `${k} is already ${ctx.stateName(issue.state)}, claimed by ${holder ?? "another session"}: another pull took it` };
  }
  if (claim && ctx.roleAt(issue.state) !== "ready") return { outcome: "lost", message: `${k} is no longer Ready (${ctx.stateName(issue.state)}): another pull took it` };
  const l = ctx.laneOf(issue);
  const busy = all.filter((i) => ctx.roleAt(i.state) === "implementing" && !waits(ctx, i) && ctx.laneOf(i) === l).length;
  const featureBusy = all.filter((i) => ctx.roleAt(i.state) === "implementing" && !waits(ctx, i) && ctx.laneOf(i) === l && featureOf(i.labels, ctx.featureLabel)).length;
  const split = laneSplit(l, { reserved: ctx.reserved, featureBusy }, featureOf(issue.labels, ctx.featureLabel));
  const may = mayStart(busy, ctx.slots[l], issue.priority, l, ctx.priorities.P0, split, usageCap(ctx.reading, ctx.flow.usage, opts.now()));
  if (!may.ok) return { outcome: "waits", message: `${k} waits: ${may.why}`, reserved: !!may.reserved };
  const from = ctx.stateName(issue.state);
  const implementing = nameOf(ctx.flow.roles, "implementing");
  const nonce = opts.nonce ?? crypto.randomUUID();
  await board.moveIssue(ctx.project, issue.id, ctx.stateId(implementing));
  await board.comment(ctx.project, issue.id, `<p>${esc(from)} → ${esc(implementing)}: ${esc(may.why)} (${claimText(nonce, session)})</p>`);
  if (claim) {
    const first = claimWinner(await board.comments(ctx.project, issue.id), opts.now().toISOString());
    if (first !== nonce) return { outcome: "lost", message: `${k} was pulled by another session at the same moment, which keeps it` };
  }
  return { outcome: "started", message: `${k} ${from} → ${implementing} (${may.why})` };
}

/** `pull --lane factory`: the factory's own submit starts a routed issue (`bin/pronto-factory substrate
 * submit <KEY>` calls `start` once the board admits it), so this never moves one. It names the head of the
 * factory lane's Ready queue with the command to run, when the lane has a free slot (fewer Implementing
 * factory issues than `factory.lanes`), and says the lane is busy, has nothing Ready or is off. It exits 0
 * whatever it says: the lead reads the line, and the board is untouched. */
export async function factoryPull(board: Board, ctx: Ctx, now: Date): Promise<{ outcome: "started" | "empty"; lines: string[] }> {
  const cfg = ctx.factory;
  if (!cfg || !(cfg.lanes > 0)) return { outcome: "empty", lines: ["factory: off"] };
  const all = await board.issues(ctx.project, true);
  const busy = all.filter((i) => ctx.roleAt(i.state) === "implementing" && !waits(ctx, i) && ctx.laneOf(i) === "factory").length;
  if (busy >= cfg.lanes) return { outcome: "empty", lines: [`factory: all ${cfg.lanes} slots busy`] };
  const queue = await readyQueue(board, ctx, all, now, "factory");
  const head = queue[0];
  if (!head) return { outcome: "empty", lines: ["factory: nothing Ready"] };
  return { outcome: "started", lines: [`factory: ${head.key} ${head.name} (Ready ${head.age}): run bin/pronto-factory substrate submit ${head.key} from pronto-plugins`] };
}

/** The lane's first Ready issue in the queue, started; one another session took meanwhile is passed
 * over for the next. A lane with no free slot stops there: its next issue would wait the same. The lane
 * "factory" names the factory's head and its submit command instead, moving nothing (factoryPull). While
 * the factory routes, the engineer pull also takes a routed Ready issue once it starves (Ready past
 * `queue.starvingDays`, as `status` says it): its waits are then the factory's slots', not the lane's, and
 * the engineer goes on to its own. */
export async function pull(board: Board, ctx: Ctx, lane: string, opts: { now: () => Date; nonce?: string; session?: string }): Promise<{ outcome: "started" | "waits" | "empty"; lines: string[] }> {
  if (!(lane in ctx.slots) && lane !== "feature" && lane !== "factory") throw new Error(`a lane is engineer, SRE, architect, feature or factory, not ${lane}`);
  if (lane === "factory") return factoryPull(board, ctx, opts.now());
  const all = await board.issues(ctx.project, true);
  // A pull needs the order alone: in "filed" order no activity is read, whatever the queue's size (readyQueue `dates: false`).
  // With the factory routing, the engineer pull dates the engineer and factory lanes' Ready issues alone (the
  // starving fallback needs each routed issue's Ready age) and keeps its own lane's plus the routed ones that starve.
  const routed = lane === "engineer" && !!ctx.factory && ctx.factory.lanes > 0;
  const queue = routed
    ? (await readyQueue(board, ctx, all, opts.now(), undefined, undefined, { dates: true, lanes: [lane, "factory"] })).filter((q) => q.lane === lane || (q.lane === "factory" && q.starving))
    : await readyQueue(board, ctx, all, opts.now(), lane, undefined, { dates: false });
  const lines: string[] = [];
  let full = false;
  let kept = false;
  let routedWait = false;
  for (const q of queue) {
    // Once the lane is full only a P0 may go on: it starts past the slots (flow.js mayStart).
    if ((full || (kept && !q.feature)) && !q.urgent) continue;
    const r = await start(board, ctx, q.key, { claim: true, ...opts });
    lines.push(r.message);
    if (r.outcome === "started") return { outcome: "started", lines };
    // A full lane stops it; one that only kept its reserved slots for features goes on to the next issue, a feature may fit.
    if (r.outcome === "waits" && r.reserved) { kept = true; continue; }
    // A routed issue the engineer takes while it starves waits on the factory's slots, not the lane's: passed over, the lane goes on.
    if (r.outcome === "waits" && q.lane === "factory") { routedWait = true; continue; }
    if (r.outcome === "waits") full = true;
  }
  if (full || kept || routedWait) return { outcome: "waits", lines };
  lines.push(`nothing Ready for ${lane}`);
  return { outcome: "empty", lines };
}

/** Files an issue (a child of `parent`, an issue key, when it has one): a bug (the `bug` label) at its priority's place (flow.js bugPlace), else in the
 * Backlog, in its app's module. It joins no cycle: there are none. */
export async function file(board: Board, ctx: Ctx, f: { title: string; app: string; bug?: boolean; priority?: string; flag?: string; body?: string; parent?: string }) {
  // A board with no parent link, or an umbrella it lacks, is refused before anything is made (a label, a project item).
  if (f.parent !== undefined && ctx.flow.board.kind === "github-projects") throw new Error("--parent: this board keeps no parent link between issues");
  const parent = f.parent !== undefined ? await board.issue(f.parent).catch((e) => { throw new Error(`--parent ${f.parent}: ${(e as Error).message}`); }) : undefined;
  const priority = f.priority ? priorityOf(f.priority, ctx.priorities) : f.bug ? ctx.priorities.P2 : "none";
  const place = f.bug ? bugPlace(f.priority ?? "P2", ctx.priorities) : { role: "backlog" };
  const body = [f.body ? `<p>${esc(f.body).replace(/\n/g, "<br>")}</p>` : "", f.flag ? `<p>Flag: ${esc(f.flag)}</p>` : ""].join("");
  let labels: string[] = [];
  if (f.bug) {
    const have = (await board.labels(ctx.project)).find((x) => x.name === "bug");
    labels = [have ? have.id : (await board.createLabel(ctx.project, "bug", "#ef4444")).id];
  }
  // `parent` is Plane's own field and rides outside NewIssue: board/board.ts, plane.ts and github-projects.ts are baked into the factory controller's image, and a change to them re-pins it.
  const made = await board.createIssue(ctx.project, { name: f.title, description_html: body || "<p></p>", priority, state: ctx.roleId(place.role as Role), labels, ...(parent ? { parent: parent.id } : {}) } as NewIssue & { parent?: string });
  const mod = (await board.modules(ctx.project)).find((m) => m.name === f.app);
  if (mod) await board.addToModule(ctx.project, mod.id, [made.id]);
  return { key: ctx.key(made), state: nameOf(ctx.flow.roles, place.role as Role), module: mod ? f.app : null };
}

/** What `wait` reads of GitHub, so a unit case can answer for it: the name of the repository the board serves (owner/name), whether a
 * pull request is merged, and whether a linked one is still open. A failed read throws, with gh's own words. */
export interface Gh {
  repo(): Promise<string>;
  merged(url: string): Promise<boolean>;
  open(url: string): Promise<boolean>;
}

/** An issue whose fix merged under another issue's pull request (flow.js waitPlan): an Implementing flip issue
 * waits for the release holding it (the merged pull request linked, the wait label put on, made on first use,
 * and a comment saying what it waits for); any other moves as its own merge would have, and the hooks finish it.
 * The lines it says; a refusal throws. */
export async function wait(board: Board, ctx: Ctx, k: string, url: string, gh: Gh): Promise<string[]> {
  if (!/^https:\/\/github\.com\/[^/]+\/[^/]+\/pull\/\d+$/.test(url)) throw new Error("wait needs --pr <the fix's pull request address>");
  const { flow, project } = ctx;
  const issue = await board.issue(k);
  const role = ctx.roleAt(issue.state);
  if (!url.startsWith(`https://github.com/${await gh.repo()}/pull/`)) throw new Error(`${url} is not a pull request of the repository this board serves`);
  const merged = await gh.merged(url);
  const n = `#${/\d+$/.exec(url)![0]}`;
  const links = (await board.links(project, issue.id)).map((l) => l.url).filter((u) => /\/pull\/\d+$/.test(u));
  const open = (await Promise.all(links.map((u) => gh.open(u)))).some(Boolean);
  const mods = (await board.modulesByIssue(project)).get(issue.id) ?? [];
  const done = doneAt(flagOf(issue.description_html), mods, [...flow.infra, ...flow.design]);
  const plan = waitPlan({ key: n, role, flip: flipOf(issue.name) !== null, merged, openPr: open, done, modules: mods, released: flow.released });
  if (plan.refused) throw new Error(`${k} does not wait: ${plan.refused}`);
  if (plan.wait && !board.setLabels) throw new Error("this board cannot set an issue's labels");
  if (!links.includes(url)) await board.link(project, issue.id, url, n);
  if (plan.wait) {
    const have = (await board.labels(project)).find((l) => l.name === flow.waitLabel);
    const label = have ?? await board.createLabel(project, flow.waitLabel, "#f59e0b");
    await board.setLabels!(project, issue.id, [...new Set([...(issue.labels ?? []), label.id])]);
    await board.comment(project, issue.id, `<p>waits for the release holding ${esc(n)}</p>`);
    return [`${k} waits for the release holding ${n}: it holds no slot until then`];
  }
  const said = await hookMove({ board, project }, issue, "merged", `${n} merged its fix under another issue (wait --pr)`, flow, mods);
  if (plan.to === "done") return [said];
  // A flagged issue goes Done on its flag's next flip; one whose flag is already on for everyone gets no new flip event.
  return [said, done === "flip"
    ? `${k} holds no slot; its flag's flip finishes it (if the flag is on for everyone already: hook.ts flipped <repo> <app> <flag>)`
    : `${k} holds no slot; its app's next release finishes it`];
}

/** What `restore` does with an issue (`role`, its role now): a Cancelled one goes back to the role it left when it was cancelled, `history` its own
 * `issueReplay` events (replay.js), oldest first; else {refused: why}. This is the only way back to Done, Live or Merged from Cancelled, and its
 * evidence is the issue's own history, never a free move. An issue that was Implementing is refused: a slot is `start`'s to give. It lives here, not in flow.js:
 * flow.js is baked into the factory controller's image, and a change to it needs that image built and pinned again (factory/imagehash.ts). */
function restorePlan(role: string | null, history: { from: string | null; to: string }[]): { to: string; refused?: undefined } | { refused: string; to?: undefined } {
  if (role !== "cancelled") return { refused: `it is ${role ?? "in a state with no role in the flow"}, not cancelled` };
  const to = [...history].reverse().find((e) => e.to === "cancelled")?.from ?? null;
  if (!to) return { refused: "its history names no state before it was cancelled" };
  if (to === "implementing") return { refused: "it was Implementing, and a slot is start's to give: move it Ready, then start it" };
  return { to };
}

/** A Cancelled issue put back to the state it was in when it was cancelled (restorePlan), read from its own state moves, with a comment saying so
 * (`why` is the owner's reason, if given). Done, Live and Merged are reachable this way, and only from the issue's own history. The replay is checked against the
 * board's own record: the last move into the issue's state must say it left the role the replay picked, and the replay must end in that cancel, else the history
 * lacks a move (lost, in a state with no role, or with a time that does not parse) and nothing is moved. The lines it say; a refusal throws. */
export async function restore(board: Board, ctx: Ctx, k: string, why = ""): Promise<string[]> {
  if (!board.stateMoves) throw new Error("this board gives no state moves");
  const issue = await board.issue(k);
  const moves = await movesOf(board, ctx, issue);
  const { events } = issueReplay({ key: k, createdAt: issue.created_at ?? "", state: issue.state, moves }, (sid: string) => ctx.roleAt(sid));
  const plan = restorePlan(ctx.roleAt(issue.state), events);
  if (plan.refused) throw new Error(`${k} is not restored: ${plan.refused}`);
  const cancel = moves.filter((m) => Number.isFinite(Date.parse(m.at))).sort((a, b) => Date.parse(a.at) - Date.parse(b.at)).filter((m) => m.to === issue.state).pop();
  if (events[events.length - 1]?.to !== "cancelled" || !cancel?.from || ctx.roleAt(cancel.from) !== plan.to) throw new Error(`${k} is not restored: its history disagrees with the board`);
  const from = ctx.stateName(issue.state);
  const to = nameOf(ctx.flow.roles, plan.to);
  await board.moveIssue(ctx.project, issue.id, ctx.roleId(plan.to as Role));
  const lines = [`${k} ${from} → ${to}`];
  // The move landed: a rerun would refuse (it is no longer Cancelled), so a comment that fails is said, not thrown.
  await board.comment(ctx.project, issue.id, `<p>${esc(from)} → ${esc(to)}: restored from its history${why ? `: ${esc(why)}` : ""}</p>`)
    .catch((e) => lines.push(`warning: the comment was not written (${safe((e as Error).message).split("\n")[0]})`));
  return lines;
}

export type ReadyStatus = {
  queue: Record<string, { key: string; title: string; age: string; readyAt: string | null; jump: boolean; priority: string | null; starving: boolean }[]>;
  starving: { key: string; age: string }[];
  /** The Ready issues the queue skips: they carry the hold label. */
  held: string[];
  /** While the factory routes: the keys the engineer pull would take, in its order (the engineer lane's Ready issues and the routed ones that starve); absent otherwise. */
  engineerPull?: string[];
};
export type OpenStatus = { slots: Record<string, { of: number; on: string[] }>; featureLanes: { of: number; on: string[] }; waiting: { key: string; age: string }[]; issues: Record<string, string[]>; backlog: number };
export type Merged = {
  today: number;
  week: number;
  byDay: { day: string; count: number }[];
};
export type QueueStatus = ReadyStatus & OpenStatus & { merged: Merged };

/** What a history read answered, kept across runs: an issue's Ready time and merge time do not change
 * while its `updated_at` (Ready) or `completed_at` (merge) do not. */
export interface ReadCache {
  get(key: string): string | undefined;
  set(key: string, at: string): void;
  /** Writes what changed, keeping only the answers of the issues in `live` (their ids). */
  save(live: Set<string>): void;
}

/** When an issue merged: its first move into a completed state after its last move out of one (an
 * issue sent back and merged again merged at the second). The board's `completed_at` is not it: Plane
 * rewrites it when the issue is later made Done, moving a merge to the day of its flip. One read an
 * issue. Without moves, `completed_at`. */
async function mergedAt(board: Board, ctx: Ctx, i: Issue): Promise<string | null> {
  const completed = new Set(ctx.states.filter((s) => s.group === "completed").map((s) => s.id));
  const moves = board.stateMoves ? (await board.stateMoves(ctx.project, i.id)).map((m) => ({ ...m, t: Date.parse(m.at) })).filter((m) => Number.isFinite(m.t)).sort((a, b) => a.t - b.t) : [];
  const lastOut = moves.map((m, n) => (completed.has(m.to) ? -1 : n)).reduce((a, b) => Math.max(a, b), -1);
  const first = moves.slice(lastOut + 1).find((m) => completed.has(m.to));
  return first ? new Date(first.t).toISOString() : i.completed_at ?? null;
}

/** Merges within `queue.mergedDays`, by the day each issue merged, from the issues' `completed_at`
 * alone, which costs no call: it is the issue list's own field. It is the merge time for a Merged
 * issue, and for a Live or Done one it may be later (Plane rewrites it when the issue is released or
 * flipped), so a day before today may hold a release or a flip's issues, counted a day or days late.
 * Today is exact: a Live or Done issue completed today has its history read (one call each, few, and
 * once, in `cache`), since today's number is the one read. A read that fails fails the phase: a Plane
 * error is never hidden. */
export async function mergedStatus(board: Board, ctx: Ctx, all: Issue[], now: Date, opts: { cache?: ReadCache } = {}): Promise<Merged> {
  const days = ctx.flow.queue.mergedDays;
  const tz = ctx.flow.timeZone;
  const today = dayOf(now.getTime(), tz);
  const recent = all.filter((i) => ["merged", "live", "done"].includes(ctx.roleAt(i.state) ?? "") && (i.completed_at ? now.getTime() - Date.parse(i.completed_at) < days * DAY : false));
  const times = await pool(recent, 8, async (i): Promise<string | null> => {
    if (ctx.roleAt(i.state) === "merged") return i.completed_at ?? null;
    // An answer kept is used on any day, so a day once counted exactly stays so; the history is read on a miss for today alone.
    const k = `merged:${i.id}@${i.completed_at}`;
    const have = opts.cache?.get(k);
    if (have) return have;
    if (dayOf(Date.parse(i.completed_at!), tz) !== today) return i.completed_at ?? null;
    const at = await mergedAt(board, ctx, i);
    if (at) opts.cache?.set(k, at);
    return at;
  });
  return mergedByDay(times.filter((t): t is string => !!t), now, tz, days);
}

/** The Ready queue per lane and what starves. */
export async function readyStatus(board: Board, ctx: Ctx, all: Issue[], now: Date, cache?: ReadCache): Promise<ReadyStatus> {
  const queued = await readyQueue(board, ctx, all, now, undefined, cache);
  return {
    queue: Object.fromEntries([...Object.keys(ctx.slots), ...(ctx.reserved ? ["feature"] : [])].map((l) => [l, queued.filter((q) => (l === "feature" ? q.lane === "engineer" && q.feature : q.lane === l)).map((q) => ({ key: q.key, title: q.name, age: q.age, readyAt: q.readyAt, jump: q.jump, priority: q.priority, starving: q.starving }))])),
    starving: queued.filter((q) => q.starving).map((q) => ({ key: q.key, age: q.age })),
    held: all.filter((i) => ctx.roleAt(i.state) === "ready" && heldOf(i.labels, ctx.holdLabel)).map(ctx.key),
    ...(ctx.factory && ctx.factory.lanes > 0 ? { engineerPull: queued.filter((q) => q.lane === "engineer" || (q.lane === "factory" && q.starving)).map((q) => q.key) } : {}),
  };
}

/** The keys each lane's idle sessions are paired with, in pull order: the lane's queue, and for the engineer lane while the factory routes, what the engineer pull would take (readyStatus `engineerPull`). */
const idleQueues = (ready: ReadyStatus) => ({
  ...Object.fromEntries(Object.entries(ready.queue).map(([l, q]) => [l, q.map((x) => x.key)])),
  ...(ready.engineerPull ? { engineer: ready.engineerPull } : {}),
});

/** The slots, the open issues by state and the Backlog's size: no board call. */
export function openStatus(ctx: Ctx, all: Issue[], now: Date = new Date()): OpenStatus {
  const busy = all.filter((i) => ctx.roleAt(i.state) === "implementing" && !waits(ctx, i));
  const byState = (roles: Role[]) => Object.fromEntries(ctx.flow.states
    .filter((s) => roles.includes(roleOf(ctx.flow.roles, s.name) as Role))
    .map((s) => [s.name, all.filter((i) => ctx.stateName(i.state) === s.name).map((i) => `${ctx.key(i)} ${i.name}`)])
    .filter(([, v]) => (v as string[]).length));
  return {
    slots: Object.fromEntries(Object.keys(ctx.slots).map((l) => [l, { of: ctx.slots[l], on: busy.filter((i) => ctx.laneOf(i) === l).map(ctx.key) }])),
    // The engineer slots kept for feature issues, and the feature issues in Implementing (in any engineer slot).
    featureLanes: { of: ctx.reserved, on: busy.filter((i) => ctx.laneOf(i) === "engineer" && featureOf(i.labels, ctx.featureLabel)).map(ctx.key) },
    waiting: all.filter((i) => waits(ctx, i)).map((i) => ({ key: ctx.key(i), age: ageOf(i.updated_at ?? "", now) })),
    issues: byState(["refine", "ready", "implementing", "review"]),
    backlog: all.filter((i) => ctx.roleAt(i.state) === "backlog").length,
  };
}

/** The slots line: `3 of 6 engineer slots busy (PRONTO-1 (local_x), PRONTO-2, ...), 0 of 1 SRE slots busy, ...`, a key followed by
 * the session that holds it when its claim names one (`holders`). */
export const slotsLine = (s: OpenStatus, holders: Record<string, string | null> = {}) => {
  const on = (keys: string[]) => keys.map((k) => (holders[k] ? `${k} (${holders[k]})` : k)).join(", ");
  return [
    ...Object.entries(s.slots).map(([l, v]) => `${v.on.length} of ${v.of} ${l} slots busy${v.on.length ? ` (${on(v.on)})` : ""}`),
    ...(s.featureLanes.of ? [`feature lanes ${s.featureLanes.on.length} of ${s.featureLanes.of}${s.featureLanes.on.length ? ` (${on(s.featureLanes.on)})` : ""}`] : []),
  ].join(", ");
};

/** The window of the claims and of what a session may have just left: an issue in Review that entered it, or one Merged, Live
 * or Done that completed, within it is read, and a session is idle only for that long (flow.js idleSessions). */
const IDLE_DAYS = 2;

/** A claim read of an issue with no claim yet is not kept for this long after it changed: the pull that moved it writes its
 * claim comment next, and a comment does not change `updated_at`, so the empty answer would stay for ever. */
const SETTLE_MS = 10 * 60000;

/** The claims status reads: the session each key's latest claim names (flow.js claimOf), when it claimed it and when the issue
 * entered its role (its move into Review, else its completion), for the issues holding a slot and those a session may have just
 * left (Review, and Merged, Live or Done within `IDLE_DAYS`). One comments read an issue, and a move read for each in Review,
 * kept while it is unchanged (`updated_at`) as `<session> <time>` (`-` for no claim naming one) and a time. */
async function claimsOf(board: Board, ctx: Ctx, all: Issue[], now: Date, cache?: ReadCache): Promise<{ key: string; role: Role; lane: string; session: string; at: string; since: string }[]> {
  const recent = (at?: string) => !!at && now.getTime() - Date.parse(at) < IDLE_DAYS * DAY;
  const seen = all.filter((i) => {
    const role = ctx.roleAt(i.state);
    return (role === "implementing" && !waits(ctx, i)) || role === "review" || (["merged", "live", "done"].includes(role ?? "") && recent(i.completed_at));
  });
  const reviewId = ctx.roleId("review");
  const read = await pool(seen, 8, async (i) => {
    const role = ctx.roleAt(i.state) as Role;
    const k = i.updated_at ? `holder:${i.id}@${i.updated_at}` : null;
    let have = k ? cache?.get(k) : undefined;
    if (have === undefined) {
      const c = claimOf(await board.comments(ctx.project, i.id));
      have = c ? `${c.session} ${c.at}` : "-";
      const settling = have === "-" && role === "implementing" && now.getTime() - Date.parse(i.updated_at ?? "") < SETTLE_MS;
      if (k && !settling) cache?.set(k, have);
    }
    const [session, at] = have.split(" ");
    if (!at) return null;
    let since = i.completed_at ?? i.updated_at ?? at;
    if (role === "review" && board.stateMoves) {
      const e = i.updated_at ? `entered:${i.id}@${i.updated_at}` : null;
      let kept = e ? cache?.get(e) : undefined;
      if (kept === undefined) {
        const moves = (await board.stateMoves(ctx.project, i.id)).filter((m) => m.to === reviewId && Number.isFinite(Date.parse(m.at))).map((m) => Date.parse(m.at));
        kept = moves.length ? new Date(Math.max(...moves)).toISOString() : since;
        if (e) cache?.set(e, kept);
      }
      since = kept;
    }
    // An engineer session may hold a starving routed issue (pull gives it one): it is still an engineer's, and its idle line offers what the engineer pull would. Only a `factory-*` session stays in the factory lane.
    const l = ctx.laneOf(i);
    return { key: ctx.key(i), role, lane: l === "factory" && !session.startsWith("factory-") ? "engineer" : l, session, at, since };
  });
  return read.filter((c) => c !== null);
}

/** The idle sessions, each with its lane's next Ready key (what status prints as `idle:` lines; none, `held`, where the usage cap holds the lane): the claims, the Ready queues and
 * flow.js idleSessions and pairIdle over them. Throws when a board read fails, naming it: the caller says so, never "none idle". */
export async function idleNow(board: Board, flow: DevFlow, project: string, now: Date, cache?: ReadCache, reading: Reading | null = null) {
  const [all, ctx] = await Promise.all([board.issues(project, true), contextOf(board, flow, project, true, reading)]);
  const [claims, ready] = await Promise.all([claimsOf(board, ctx, all, now, cache), readyStatus(board, ctx, all, now, cache)]);
  cache?.save(new Set(all.map((i) => i.id)));
  const queues = idleQueues(ready);
  return heldByCap(ctx, all, pairIdle(idleSessions(claims, now), queues) as { session: string; key: string; role: Role; lane: string; next: string | null }[], now);
}

/** An idle session whose lane is at the usage cap (flow.js usageLimit) is not paired with a next key: it is `held`, and nothing asks to fill the slot. */
export function heldByCap<T extends { lane: string; next: string | null }>(ctx: Ctx, all: Issue[], idle: T[], now: Date): (T & { held?: boolean })[] {
  const cap = usageCap(ctx.reading, ctx.flow.usage, now);
  if (!cap) return idle;
  const busy = (l: string) => all.filter((i) => ctx.roleAt(i.state) === "implementing" && !waits(ctx, i) && ctx.laneOf(i) === l).length;
  return idle.map((s) => (s.lane in ctx.slots && usageLimit(s.lane, ctx.slots[s.lane], cap) < ctx.slots[s.lane] && busy(s.lane) >= usageLimit(s.lane, ctx.slots[s.lane], cap) ? { ...s, next: null, held: true } : s));
}

/** `idle: local_x (PRONTO-n in Review) → next PRONTO-m` for each idle session, `→ nothing Ready` when its lane's queue has no
 * more and `→ queue unavailable` when the queue could not be read (`queueOk` false). */
export const idleLines = (idle: { session: string; key: string; role: Role; next: string | null; held?: boolean }[], flow: DevFlow, queueOk = true) =>
  idle.map((s) => `idle: ${s.session} (${s.key} in ${nameOf(flow.roles, s.role)}) → ${s.held ? "held by the usage cap" : !queueOk ? "queue unavailable" : s.next ? `next ${s.next}` : "nothing Ready"}`);

/** The flip issues waiting for a release: `waiting for release: PRONTO-238 3d, PRONTO-228 3d`; none when none wait. */
export const waitingLine = (s: OpenStatus) => (s.waiting.length ? [`waiting for release: ${s.waiting.map((w) => `${w.key} ${w.age}`).join(", ")}`] : []);

/** Each lane's queue and what starves, easy to grep. */
export function readyLines(s: ReadyStatus, flow: DevFlow): string[] {
  const q = flow.queue;
  const out: string[] = [`queue order: ${q.order ?? "ready"}${(q.order ?? "ready") === "filed" && q.childrenAtUmbrella ? " (children at umbrella)" : ""}, jump: ${(q.jump ?? ["P0", "P1"]).join("/")} bugs`];
  for (const [l, is] of Object.entries(s.queue)) {
    out.push(`  ready to pull, ${l}: ${is.length ? is.map((i) => `${i.key} ${i.title} (${i.jump ? `${i.priority} bug, ` : ""}${i.age})`).join("; ") : "none"}`);
  }
  if (s.held.length) out.push(`held: ${s.held.join(", ")}`);
  if (s.starving.length) out.push(`starving: ${s.starving.map((q) => `${q.key} Ready ${q.age} (over ${flow.queue.starvingDays}d)`).join("; ")}`);
  return out;
}

export const mergedLine = (m: Merged, flow: DevFlow) =>
  `merged: ${m.today} today, ${m.week} in ${flow.queue.mergedDays} days${m.byDay.length ? ` (${m.byDay.map((d) => `${d.day} ${d.count}`).join(", ")})` : ""}; days before today by completed_at`;

export function openLines(s: OpenStatus, flow: DevFlow): string[] {
  const out: string[] = [];
  for (const [state, is] of Object.entries(s.issues)) if (state !== nameOf(flow.roles, "ready")) out.push(`  open, ${state}: ${is.join("; ")}`);
  out.push(`backlog: ${s.backlog}`);
  return out;
}

/** What status asks of its caller: the git and gh probes (a pull request's ci and auto-merge from its
 * address as now.ts `prStateOf` says it: not read, or read and open with its ci and auto-merge, or read and not open; the newest commit on a branch naming a key), the
 * inbox's project, the clock, the cache kept between runs and where lines go. */
export interface StatusIO {
  now: () => Date;
  cache: ReadCache;
  inbox?: string;
  /** The weekly usage reading kept on this machine, null when there is none or it cannot be used (usage.ts readUsage). */
  usage?: Reading | null;
  /** The summary line `flow` wrote last and when (an ISO time), or null: status prints it and makes no board call for it. */
  flowLine?: () => { line: string; at: string } | null;
  pr: (url: string) => Promise<Awaited<ReturnType<typeof prStateOf>>>;
  lastCommit: (key: string) => Promise<string | null>;
  print: (line: string) => void;
}

type Phase<T> = { ok: true; value: T } | { ok: false; error: string };

/** The whole status, the one function the verb prints. Lines go to `io.print` as each phase finishes,
 * in this order: the slots, each lane's queue, what starves, what is stuck, merges by day, the open
 * issues, the Backlog, the inbox. A phase that fails prints `<phase>: unavailable (<error>)`, counts in
 * `failures` and never keeps the others from running: a Plane error is never hidden. `json` is the same
 * data, a failed phase's part being `{unavailable}`. */
export async function status(board: Board, flow: DevFlow, project: string, io: StatusIO) {
  let failures = 0;
  const phase = async <T>(name: string, run: () => Promise<T>): Promise<Phase<T>> => {
    try {
      return { ok: true, value: await run() };
    } catch (e) {
      failures++;
      return { ok: false, error: `${name}: unavailable (${(e as Error).message})` };
    }
  };
  const bad = (r: { ok: false; error: string }) => ({ unavailable: r.error });
  const [all, ctx] = await Promise.all([board.issues(project, true), contextOf(board, flow, project, true, io.usage ?? null)]);
  const now = io.now();
  const live = new Set(all.map((i) => i.id));
  const open = openStatus(ctx, all, now);
  // Who holds each key is read beside the queue: the slots line names them. A read that fails is said after the line, and the line stands without names.
  const [claims, ready] = await Promise.all([
    phase("holders", () => claimsOf(board, ctx, all, now, io.cache)),
    phase("ready to pull", () => readyStatus(board, ctx, all, now, io.cache)),
  ]);
  io.cache.save(live);
  const holders: Record<string, string | null> = {};
  if (claims.ok) {
    const byKey = new Map(claims.value.map((c) => [c.key, c]));
    for (const k of Object.values(open.slots).flatMap((v) => v.on)) holders[k] = byKey.get(k)?.session ?? null;
  }
  io.print(slotsLine(open, holders));
  const usageSays = usageLine(ctx.reading, flow.usage, now);
  if (usageSays) io.print(usageSays);
  if (!claims.ok) io.print(claims.error);
  for (const l of waitingLine(open)) io.print(l);
  for (const l of ready.ok ? readyLines(ready.value, flow) : [ready.error]) io.print(l);
  // A session whose last key is in review or done and that holds no key is idle: it is paired with the head of its lane's queue.
  const queues = ready.ok ? idleQueues(ready.value) : {};
  const idle = claims.ok ? heldByCap(ctx, all, pairIdle(idleSessions(claims.value, now), queues) as { session: string; key: string; role: Role; lane: string; next: string | null }[], now) : [];
  for (const l of idleLines(idle, flow, ready.ok)) io.print(l);
  // Issues holding a slot (Implementing, or in Review) that no work is moving (now.ts stuckCause, the rule `why` says too). A
  // board that cannot list an issue's links fails the phase: it is not "no pull request". A pull request that cannot be read,
  // or lies outside the flow's repositories, leaves the cause unknown: said, and counted among the failures, never "no PR".
  // A flip waiting for its release holds no slot and no work moves it: it is not stuck.
  const held = all.filter((i) => ["implementing", "review"].includes(ctx.roleAt(i.state) ?? "") && !waits(ctx, i));
  const stuck = await phase("stuck", async () => await Promise.all(held.map(async (i) => {
    const key = ctx.key(i);
    const urls = (await board.links(project, i.id)).map((l) => l.url);
    return { key, ...await stuckCause({ key, state: ctx.stateName(i.state), since: i.updated_at ?? "", urls, review: ctx.roleAt(i.state) === "review" }, { repos: flow.prs.repos, pr: io.pr, lastCommit: io.lastCommit }, now, flow.stuckHours) };
  })));
  const stuckAll = stuck.ok ? stuck.value : [];
  const unknown = stuckAll.filter((s) => !s.known).map((s) => ({ key: s.key, cause: s.cause }));
  if (unknown.length) failures++;
  for (const s of stuckAll) {
    if (s.stuck) io.print(stuckLine(s.stuck));
    else if (!s.known) io.print(`stuck: ${s.cause.replace(/^unknown/, `unknown for ${s.key}`)}`);
  }
  if (!stuck.ok) io.print(stuck.error);
  const merged = await phase("merged", () => mergedStatus(board, ctx, all, now, { cache: io.cache }));
  io.cache.save(live);
  io.print(merged.ok ? mergedLine(merged.value, flow) : merged.error);
  for (const l of openLines(open, flow)) io.print(l);
  // The last `flow` run's summary, as it was written: status makes no board call to refresh it.
  const flowRead = io.flowLine?.() ?? null;
  if (flowRead) io.print(`${flowRead.line} (read ${ageOf(flowRead.at, now)} ago)`);
  // The inbox's lines come last, so the lines above are what they were without one.
  const suggestions = await inboxStatus(board, flow, io.inbox, all.map((i) => i.name), now);
  if (suggestions) for (const l of suggestionLines(suggestions, flow)) io.print(l);
  return {
    failures,
    json: {
      slots: open.slots,
      usage: ctx.reading ? { reading: ctx.reading, cap: usageCap(ctx.reading, flow.usage, now), line: usageSays } : null,
      holders: claims.ok ? holders : bad(claims),
      idle: claims.ok ? idle : bad(claims),
      ...(flowRead ? { flow: flowRead } : {}),
      featureLanes: open.featureLanes,
      waiting: open.waiting,
      queue: ready.ok ? ready.value.queue : bad(ready),
      starving: ready.ok ? ready.value.starving : bad(ready),
      held: ready.ok ? ready.value.held : bad(ready),
      merged: merged.ok ? merged.value : bad(merged),
      issues: open.issues,
      backlog: open.backlog,
      stuck: stuck.ok ? stuckAll.flatMap((s) => (s.stuck ? [s.stuck] : [])) : bad(stuck),
      stuckUnknown: stuck.ok ? unknown : bad(stuck),
      ...(suggestions ? { suggestions } : {}),
    },
  };
}

/** An issue's state moves as the board gives them, `from` the state it left (null: the board does not say). */
export type Move = { to: string; at: string; from: string | null };

/** The moves kept for the issue's current `updated_at`, or undefined: none kept, or, when `needFrom`, one written before `from` was kept (it is read again; `flow` reads only `to` and `at` and keeps it). */
function keptMoves(i: Issue, cache?: ReadCache, needFrom = true): Move[] | undefined {
  const k = i.updated_at ? `moves:${i.id}@${i.updated_at}` : null;
  const kept = k ? cache?.get(k) : undefined;
  if (kept === undefined) return undefined;
  try {
    const m = JSON.parse(kept);
    return Array.isArray(m) && m.every((x) => x && typeof x === "object" && (!needFrom || "from" in x)) ? m : undefined;
  } catch {
    return undefined;
  }
}

/** The state moves of issue `i`, from `cache` while the issue is unchanged (`moves:<id>@<updated_at>`) else from the board's activity (one read), kept in `cache`.
 * `flow` and `events` share the entries. */
export async function movesOf(board: Board, ctx: Ctx, i: Issue, cache?: ReadCache, opts: { needFrom?: boolean; gate?: () => Promise<void> } = {}): Promise<Move[]> {
  const kept = keptMoves(i, cache, opts.needFrom ?? true);
  if (kept) return kept;
  await opts.gate?.();
  const moves: Move[] = (await board.stateMoves!(ctx.project, i.id)).map((m) => ({ to: m.to, at: m.at, from: m.from ?? null }));
  if (i.updated_at) cache?.set(`moves:${i.id}@${i.updated_at}`, JSON.stringify(moves));
  return moves;
}

/** How `issueEvents` spaces its activity reads: `ms` between the starts of two reads, across all its workers (Plane limits a key to about 60 calls a minute, shared by every
 * session on the machine, and `contextOf` and the issue list spend some of them: 1300 ms is 46 reads a minute). A test injects `sleep` and `now`. */
export type Pace = { ms: number; sleep: (ms: number) => Promise<void>; now: () => number; /** A gate the caller already made: every `gateOf(p)` is this one (a server shares one among all its reads; the CLI sets none). */ gate?: () => Promise<void> };
/** A gate that lets one caller through every `ms`: the next read starts `ms` after the one before it, whichever worker takes it. Per process: other sessions have their own. */
export function gateOf(p: Pace): () => Promise<void> {
  if (p.gate) return p.gate;
  let next = 0;
  return async () => {
    const at = Math.max(p.now(), next);
    next = at + p.ms;
    if (at > p.now()) await p.sleep(at - p.now());
  };
}
export const pace: Pace = { ms: 1300, sleep: (ms) => new Promise((ok) => setTimeout(ok, ms)), now: () => Date.now() };

/** An issue whose `updated_at` is this close to its `created_at` was never updated since it was made. */
const UNTOUCHED_MS = 2000;

/** Whether a board error is Plane's rate limit or outage: a 429 its retries did not get past, or the shared breaker a 429 or a 5xx set, which fails every call at once. */
const limited = (e: unknown) => /\b429\b|plane unavailable until/.test(String((e as Error)?.message ?? e));

/** The issue events of the last `days` days (events.cue #IssueEvent; `unread` counts the issues the cap or a rate limit left out): each issue updated in them has its moves read (one activity read, none when `cache` keeps it for
 * its `updated_at`; at most 4 at a time, `maxReads` reads in all, and one start every `pace.ms` ms) and replayed to its roles (replay.js issueReplay); the events that fell in the window, oldest first.
 * An issue not updated in the window is not read, nor one never updated since it was made. What could not be read or mapped is named in `unavailable`, and the other issues are still read, but for a
 * rate limit: the first 429 that gets through the board's retries stops the reads, and the issues left are one line (the cache keeps what was read, so a later run goes on).
 * `opts.full` keeps every event of each issue read, not only those that fell in the window: the slots what-if needs where each issue stood before it. */
export async function issueEvents(board: Board, ctx: Ctx, all: Issue[], now: Date, days: number, cache?: ReadCache, maxReads = 250, pacing: Pace = pace, opts: { full?: boolean } = {}): Promise<{ events: IssueEvent[]; unavailable: string[]; unread: number }> {
  if (!board.stateMoves) return { events: [], unavailable: ["this board gives no state moves"], unread: 0 };
  const sinceMs = now.getTime() - days * DAY;
  const unavailable: string[] = [];
  const events: IssueEvent[] = [];
  let reads = 0;
  const gate = gateOf(pacing);
  let stopped = false;
  let left = 0;
  let capped = 0;
  let failed = 0;
  await pool(all.filter((i) => Date.parse(i.updated_at ?? "") >= sinceMs), 4, async (i) => {
    const key = ctx.key(i);
    try {
      let moves = keptMoves(i, cache);
      // An issue never updated since it was made has no move (a move updates it): it needs no read.
      if (!moves && Date.parse(i.updated_at ?? "") - Date.parse(i.created_at ?? "") <= UNTOUCHED_MS) moves = [];
      if (!moves) {
        if (stopped) {
          left++;
          return;
        }
        if (reads >= maxReads) {
          capped++;
          return;
        }
        reads++;
        // Paced per process: the next read starts `ms` after the one before it, whichever worker takes it.
        await gate();
        if (stopped) {
          left++;
          return;
        }
        moves = await movesOf(board, ctx, i, cache);
      }
      const r = issueReplay({ key, createdAt: i.created_at ?? "", state: i.state, ...(ctx.lanes ? { lane: ctx.laneOf(i) } : {}), moves }, (id: string) => ctx.roleAt(id));
      events.push(...(r.events as IssueEvent[]));
      unavailable.push(...r.notes);
    } catch (e) {
      if (limited(e)) {
        stopped = true;
        left++;
      } else {
        failed++;
        unavailable.push(`${key}: ${safe((e as Error).message)}`);
      }
    }
  });
  if (capped) unavailable.push(`${capped} ${capped === 1 ? "issue" : "issues"} not read: this run's ${maxReads} activity reads are used, and the cache keeps what was read, so run again`);
  if (left) unavailable.push(`${left} issues not read: Plane's rate limit or outage (a 429, or the breaker it set) stopped the reads, and the cache keeps what was read, so run again in a minute`);
  return { unread: capped + left + failed, events: (opts.full ? events : events.filter((e) => Date.parse(e.at) >= sinceMs)).sort((a, b) => Date.parse(a.at) - Date.parse(b.at) || cmp(a.id, b.id)), unavailable };
}

/** How the flow ran in the last `days` (`flow` verb): the issues completed in the window (Merged, Live or Done, by
 * `completed_at`, which is never earlier than the merge), their state moves read with a pool of 8 and kept in `cache`
 * while an issue is unchanged (`updated_at`), and flow.js `flowStats` over them. `transitions` is every move of those
 * issues, for the dashboard: `{key, from, to, at}` by state name, `from` null for the first (the board does not say). `waiting` is, for each wait
 * state, the open issues (the `WAITING` least recently updated) with `{key, state, role, since}`, `since` when each entered
 * its state (its latest move into it, else its `updated_at`), the dashboard's oldest-waiting table. */
export async function flowStatus(board: Board, ctx: Ctx, all: Issue[], now: Date, days: number, cache?: ReadCache, pacing: Pace = pace, progress?: { reads: number }) {
  // What was read is kept even when a later read fails (a 429, the breaker): the next run goes on from there.
  try {
    return await flowRead(board, ctx, all, now, days, cache, pacing, progress);
  } finally {
    cache?.save(new Set(all.map((i) => i.id)));
  }
}

async function flowRead(board: Board, ctx: Ctx, all: Issue[], now: Date, days: number, cache: ReadCache | undefined, pacing: Pace, progress?: { reads: number }) {
  if (!board.stateMoves) throw new Error("this board gives no state moves");
  // Two windows are read, the last `days` and the `days` before, so `flow` can set one against the other; the stats of the verb are those of the last.
  const since = now.getTime() - days * DAY;
  const since2 = now.getTime() - 2 * days * DAY;
  const completed = (i: Issue, from: number) => ["merged", "live", "done"].includes(ctx.roleAt(i.state) ?? "") && Date.parse(i.completed_at ?? i.updated_at ?? "") >= from;
  const done = all.filter((i) => completed(i, since2));
  // `flow` reads only `to` and `at`, so a read kept before `from` was kept stands; its reads are paced like the events'.
  const paced = gateOf(pacing);
  const read = { needFrom: false, gate: async () => { if (progress) progress.reads++; await paced(); } };
  const both = await pool(done, 8, async (i) => ({ i, key: ctx.key(i), createdAt: i.created_at ?? "", moves: await movesOf(board, ctx, i, cache, read) }));
  const issues = both.filter((x) => completed(x.i, since)).map(({ key, createdAt, moves }) => ({ key, createdAt, moves }));
  // The role changes of every issue read (replay.js issueReplay), the lane as read now: what the metrics of both windows are made of.
  const moved = both.flatMap((x) => issueReplay({ key: x.key, createdAt: x.createdAt, state: x.i.state, ...(ctx.lanes ? { lane: ctx.laneOf(x.i) } : {}), moves: x.moves }, (id: string) => ctx.roleAt(id)).events as IssueEvent[]);
  // The issues in work now, by lane (the roles that hold a slot, as `why` reads them): no read of its own.
  const open: Record<string, number> = {};
  for (const i of all) if (["implementing", "review"].includes(ctx.roleAt(i.state) ?? "") && !waits(ctx, i)) open[ctx.lanes ? ctx.laneOf(i) : "none"] = (open[ctx.lanes ? ctx.laneOf(i) : "none"] ?? 0) + 1;
  // The open issues in each wait state: the `WAITING` oldest by `updated_at` of each state (an issue entered its state no
  // later than it was updated) have their moves read, and the ten oldest by when they entered it are the dashboard's.
  const candidates = measureOf().wait.flatMap((role: string) =>
    all.filter((i) => ctx.roleAt(i.state) === role).sort((a, b) => Date.parse(a.updated_at ?? "") - Date.parse(b.updated_at ?? "")).slice(0, WAITING).map((i) => ({ i, role }))
  );
  const waiting = await pool(candidates, 8, async ({ i, role }) => {
    const into = (await movesOf(board, ctx, i, cache, read)).filter((m) => m.to === i.state).sort((a, b) => Date.parse(b.at) - Date.parse(a.at))[0];
    return { key: ctx.key(i), state: ctx.stateName(i.state), role, since: into?.at ?? i.updated_at ?? i.created_at ?? "" };
  });
  const roleOfState = Object.fromEntries(ctx.states.map((s) => [s.id, ctx.roleAt(s.id)]));
  const stats = flowStats(issues, now, days, roleOfState);
  const transitions = issues.flatMap((i) => [...i.moves].sort((a, b) => Date.parse(a.at) - Date.parse(b.at)).map((m, n, ms) => ({ key: i.key, from: n ? ctx.stateName(ms[n - 1].to) : null, to: ctx.stateName(m.to), at: m.at })));
  return { window: days, stats, transitions, waiting, lines: flowLines(stats, days), issueEvents: moved, open };
}
