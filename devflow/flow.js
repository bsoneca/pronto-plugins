// The dev flow's rules (devflow/dev-flow.md), pure: which issue a pull request is, where an event
// moves an issue, an issue's flag, the agent cap. The hooks (hook.ts) and the intent (connect.ts)
// do the talking to the board; what they decide is decided here, and tested as CUE cases
// (tests/unit/devflow.cue). The rules reason in roles (backlog, refine, ready, implementing,
// review, merged, live, done, cancelled), never in a repository's names for its states: a caller
// maps a state's name to its role with roleOf and a role back to its name with nameOf, through
// the repository's `roles` (schema.cue).

import prMachineJson from "./workflow_pr.json" with { type: "json" };
import { ownerAsksOf } from "./notify.js";
import workflowJsonData from "./workflow.json" with { type: "json" };

/** The issue a pull request is for: the first `<ID>-<n>` in its title, else its branch (written
 * `<id>-<n>/<slug>`, lower case), as `<ID>-<n>`; null when neither names one. */
export function keyOf(identifier, ...texts) {
  const re = new RegExp(`(?:^|[^A-Za-z0-9])(${identifier})-(\\d+)(?![A-Za-z0-9])`, "i");
  for (const t of texts) {
    const m = re.exec(t ?? "");
    if (m) return `${identifier}-${Number(m[2])}`;
  }
  return null;
}

/** Every issue key a pull request names, in the order they appear in its title, then its branch, each once (`keyOf` is the first). */
export function keysOf(identifier, ...texts) {
  const re = new RegExp(`(?:^|[^A-Za-z0-9])(${identifier})-(\\d+)(?![A-Za-z0-9])`, "gi");
  const out = [];
  for (const t of texts) for (const m of String(t ?? "").matchAll(re)) if (!out.includes(`${identifier}-${Number(m[2])}`)) out.push(`${identifier}-${Number(m[2])}`);
  return out;
}

const order = ["backlog", "refine", "ready", "implementing", "review", "merged", "live", "done"];
const rank = (r) => order.indexOf(r);

/** The role a state plays in the repository's `roles` (role to the state's name), or null when
 * it plays none. */
export function roleOf(roles, name) {
  return Object.keys(roles ?? {}).find((r) => roles[r] === name) ?? null;
}

/** The name the repository gives a role's state. */
export function nameOf(roles, role) {
  const n = roles?.[role];
  if (!n) throw new Error(`no such role: ${role}`);
  return n;
}

/** What `move <repo> <KEY> <State> [--why <text>] [--if-claimed-by <session>]` is asked: the role of the state to set and its name in the repository, or `error`, one line (a usage error: nothing is
 * read or written). `want` is the argument after the key, a state's name or its role; `after` the arguments after it. Only the roles an agent moves an issue to are set (`MOVABLE`); the others are the
 * hooks' (a pull request, a release, a flip), and a word that is neither a state nor a role is no state, so each refusal says what `move` sets, by the repository's names. */
export function moveTarget(roles, want, after = []) {
  const sets = MOVABLE.map((r) => nameOf(roles, r));
  const list = `${sets.slice(0, -1).join(", ")} or ${sets[sets.length - 1]}`;
  if (!want || want.startsWith("--")) return { error: `needs a state after the key: move <repo> <KEY> <State> [--why <text>] (there is no --to); it sets ${list}` };
  const role = want in roles ? want : roleOf(roles, want);
  if (!role) return { error: `no state ${want}; it sets ${list}` };
  if (!MOVABLE.includes(role)) return { error: `${want} is the hooks' to set (a pull request, a release, a flip); an issue cancelled by mistake is put back by restore; it sets ${list}` };
  const only = "after the state only --why <text> and --if-claimed-by <session>";
  for (let i = 0; i < after.length; i++) {
    if (!after[i].startsWith("--")) return { error: `${after[i]} is no flag: ${only}` };
    if (!["--why", "--if-claimed-by"].includes(after[i])) return { error: `${after[i]} is no flag of move: ${only}` };
    if (after[i + 1] !== undefined && !after[i + 1].startsWith("--")) i++;
  }
  return { role, to: nameOf(roles, role) };
}

/** The roles `move` sets, in the order its refusals list them. */
export const MOVABLE = ["backlog", "refine", "ready", "cancelled"];

/** Where an event moves an issue in role `state`, as a role, or null to leave it. `done` is when the issue ends (doneAt):
 * "flip" (its flag is on for everyone), "release" (released) or "merge" (merged); it only matters for
 * `merged` and `released`. An issue never moves back past
 * where it is, but for the two ways back the flow names: a pull request closed unmerged (back to
 * Implementing) and a flip rolled back (back to Live). A cancelled issue is never moved. */
export function moveFor(event, state, done = "flip") {
  if (state === "cancelled" || rank(state) < 0) return null;
  const forward = (to) => (rank(state) < rank(to) ? to : null);
  switch (event) {
    case "opened":
    case "reopened":
    case "ready_for_review":
      return forward("review");
    case "merged":
      return forward(done === "merge" ? "done" : "merged");
    case "closed":
      return state === "review" ? "implementing" : null;
    case "released":
      if (done === "release") return state === "merged" || state === "live" ? "done" : null;
      return state === "merged" ? "live" : null;
    // A flip that reached everyone. An app released outside release-cron never says "released", so
    // Merged goes straight to Done.
    case "flipped":
      return state === "merged" || state === "live" ? "done" : null;
    case "rolledback":
      return state === "done" ? "live" : null;
    default:
      throw new Error(`no such event: ${event}`);
  }
}

/** Whether an issue carries the hold label (`holdId`, the board's id for it, null when the board has none): the queue
 * skips it until the label is lifted (the owner, 2026-12-04). */
export function heldOf(labels, holdId) {
  return !!holdId && (labels ?? []).includes(holdId);
}

/** The flag an issue names, on its own `Flag: <name>` line, in its description (HTML or text);
 * null when it names none. */
export function flagOf(description) {
  const text = String(description ?? "").replace(/<br\s*\/?>/gi, "\n").replace(/<\/(p|div|li|h[1-6])>/gi, "\n").replace(/<[^>]+>/g, "").replace(/&nbsp;/g, " ");
  const m = /^\s*Flag:\s*`?([A-Za-z0-9_.-]+)`?\s*$/m.exec(text);
  return m ? m[1] : null;
}

/** When an issue is Done. With a flag: when the flag is on for everyone ("flip"). Without one: an infra
 * issue or a plugins issue (its modules among `infra` and `plugins`: nothing a player sees, nothing
 * released by release-cron) when it merges ("merge"); any other (a bug fix) when it is released
 * ("release"). */
export function doneAt(flag, modules, infra, plugins = ["plugins"]) {
  if (flag) return "flip";
  const own = [...(infra ?? []), ...plugins];
  return (modules ?? []).some((m) => own.includes(m)) ? "merge" : "release";
}

/** Whose slot an issue takes: an architect's when one of its modules is a design module, an SRE's
 * when one is an infra module, else an engineer's. */
export function laneOf(modules, infra, design = []) {
  if ((modules ?? []).some((m) => design.includes(m))) return "architect";
  return (modules ?? []).some((m) => (infra ?? []).includes(m)) ? "SRE" : "engineer";
}

/** Whether an issue carries the feature label (`labelId`, the board's id for it, null when the board has none). */
export function featureOf(labels, labelId) {
  return !!labelId && (labels ?? []).includes(labelId);
}

/** How many issues a lane may have Implementing under the usage cap (`usageCap`, null: none): the engineer lane's slots
 * at most the cap's engineers; the SRE's and the architect's all of theirs, but none at a cap of 0. */
/** @param {{engineers: number} | null} [cap] */
export function usageLimit(lane, slots, cap = null) {
  if (!cap) return slots;
  return lane === "engineer" ? Math.min(slots, cap.engineers) : cap.engineers === 0 ? 0 : slots;
}

/** What a cap says it allows: `no new work (P0 only)` at 0, else `at most N engineers at once`. */
const capSays = (engineers) => (engineers === 0 ? "no new work (P0 only)" : `at most ${engineers} engineer${engineers === 1 ? "" : "s"} at once`);

/** Whether an issue may start (move to Implementing): its lane has `slots`, the lane's issues already
 * Implementing take one each, and an urgent one (P0, `urgent` in the board's own word) starts
 * regardless. `split`, for the engineer lane, is `{reserved, featureBusy, feature}`: `reserved` of the
 * slots take only feature issues, `featureBusy` of the busy ones are features, and `feature` says whether
 * this issue is one. A feature takes any free slot; another issue only one of the slots left open to it.
 * `cap` is the usage cap (`usageCap`): the lane has `usageLimit` slots, the reserved ones within them, and
 * work already Implementing is never stopped, only not joined. */
/**
 * @param {{reserved: number, featureBusy: number, feature: boolean} | null} [split]
 * @param {{engineers: number, why: string} | null} [cap]
 */
export function mayStart(busy, slots, priority, lane, urgent = "urgent", split = null, cap = null) {
  if (priority === urgent) return { ok: true, why: "P0: starts past the slots" };
  if (slots === 0) return { ok: false, why: `the team has no ${lane}` };
  const limit = usageLimit(lane, slots, cap);
  if (limit < slots && busy >= limit) return { ok: false, capped: true, why: `usage is ${cap.why}: ${capSays(cap.engineers)}; ${busy} of ${slots} ${lane} slots busy` };
  if (busy >= slots) return { ok: false, why: `all ${slots} ${lane} slots are busy` };
  if (split && split.reserved > 0 && !split.feature) {
    const reserved = limit < slots ? Math.min(split.reserved, Math.max(0, limit - 1)) : split.reserved;
    const open = limit - Math.min(reserved, limit);
    if (reserved > 0 && busy - split.featureBusy >= open) return { ok: false, reserved: true, why: `the ${open} ${lane} slots open to any issue are busy; ${limit - open} are kept for feature issues` };
  }
  return { ok: true, why: limit < slots ? `${lane} slot ${busy + 1} of ${limit} (usage cap)` : `${lane} slot ${busy + 1} of ${slots}` };
}

const WEEK_MS = 7 * 24 * 3600 * 1000;

/** `10 Dec 19:00 BRT`: a time as the usage lines say it. */
function usageTime(ms) {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-GB", { timeZone: "America/Sao_Paulo", hourCycle: "h23", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }).formatToParts(new Date(ms)).map((x) => [x.type, x.value]));
  return `${p.day} ${p.month} ${p.hour}:${p.minute} BRT`;
}

/** The weekly usage reading `{used, resets, at}` in a file's text: `{reading}`, or `{error}` when the text is no such reading (a
 * closed shape: the percent used, when the week resets and when it was read, nothing else). */
export function usageParse(text) {
  let r;
  try {
    r = JSON.parse(text);
  } catch {
    return { error: "not JSON" };
  }
  if (!r || typeof r !== "object" || Array.isArray(r) || Object.keys(r).sort().join() !== "at,resets,used") return { error: "not {used, resets, at}" };
  if (typeof r.used !== "number" || !(r.used >= 0 && r.used <= 100)) return { error: "used is not a percent from 0 to 100" };
  if (typeof r.resets !== "string" || !Number.isFinite(Date.parse(r.resets))) return { error: "resets is not a time" };
  if (typeof r.at !== "string" || !Number.isFinite(Date.parse(r.at))) return { error: "at is not a time" };
  return { reading: { used: r.used, resets: new Date(r.resets).toISOString(), at: new Date(r.at).toISOString() } };
}

/** The cap the weekly usage gives the lanes, `{engineers, why}`, or null: no reading, a reading past its reset time (it counts as none),
 * or no limit reached. `reading` is `{used, resets, at}`, `usage` the flow's `usage` (schema.cue): the stage whose `from` the percent has
 * reached, and the pace cap when the percent is `pace.points` or more ahead of the share of the 7-day window elapsed since
 * `resets` less a week; the lowest cap that applies wins. A reading's age never lifts its cap (`usageLine` says it is old). */
export function usageCap(reading, usage, now) {
  if (!reading || !usage) return null;
  const t = new Date(now).getTime();
  const resets = Date.parse(reading.resets);
  if (!(t < resets)) return null;
  const caps = usage.stages.filter((s) => reading.used >= s.from).map((s) => s.engineers);
  const elapsed = Math.min(100, Math.max(0, ((t - (resets - WEEK_MS)) / WEEK_MS) * 100));
  if (reading.used - elapsed >= usage.pace.points) caps.push(usage.pace.engineers);
  if (!caps.length) return null;
  return { engineers: Math.min(...caps), why: `${+reading.used.toFixed(1)}% of the week, resets ${usageTime(resets)}` };
}

/** The line status and now print: `usage: 90% of the week, resets 10 Dec 19:00 BRT: no new work (P0 only)`, `...: no cap` below every
 * limit, and when the reading is older than `usage.staleHours` a request to record a new one. null with no reading or one past its reset. */
export function usageLine(reading, usage, now) {
  if (!reading || !usage) return null;
  const t = new Date(now).getTime();
  if (!(t < Date.parse(reading.resets))) return null;
  const cap = usageCap(reading, usage, now);
  const head = cap ? `${cap.why}: ${capSays(cap.engineers)}` : `${+reading.used.toFixed(1)}% of the week, resets ${usageTime(Date.parse(reading.resets))}: no cap`;
  const age = t - Date.parse(reading.at);
  return `usage: ${head}${age > usage.staleHours * 3600 * 1000 ? ` (read ${Math.floor(age / 3600000)}h ago: record a new one with usage <repo> --used <percent> --resets <time>)` : ""}`;
}

/** P0..P3 as the board's priority, in `priorities` (P to the board's word; Plane's by default). */
/** @type {Record<string, string>} */
const plane = { P0: "urgent", P1: "high", P2: "medium", P3: "low" };
export function priorityOf(p, priorities = plane) {
  const v = priorities[String(p).toUpperCase()];
  if (!v) throw new Error(`a priority is P0, P1, P2 or P3, not ${p}`);
  return v;
}

/** Where a new bug goes by its priority (rule 6), as a role: P0 starts now, P1 is refined at once and
 * jumps the queue once Ready, P2 and P3 wait in the Backlog until the lead refines them. */
export function bugPlace(p, priorities = plane) {
  priorityOf(p, priorities);
  const n = String(p).toUpperCase();
  return n === "P0" ? { role: "implementing" } : n === "P1" ? { role: "refine" } : { role: "backlog" };
}

/** When an issue became Ready (PRONTO-658): the latest of its moves into the Ready state, the stay it
 * is in now (a bounced issue queues again from its last entry), else `fallback` (made in Ready: its
 * creation). `moves` are `{to, at}`, `to` a state's id. */
export function readySince(moves, readyId, fallback) {
  const at = (moves ?? []).filter((m) => m.to === readyId && Number.isFinite(Date.parse(m.at))).map((m) => Date.parse(m.at));
  return at.length ? new Date(Math.max(...at)).toISOString() : fallback ?? null;
}

/** Whether a Ready issue jumps the queue: a bug (its label) at P0 or P1. `urgent` is the board's words
 * for P0 and P1. A P1 feature waits its turn like any other. */
export function jumps(priority, bug, urgent = ["urgent", "high"]) {
  return !!bug && urgent.includes(priority);
}

/** The order a lane pulls its Ready issues, by the flow's `queue.order` (devflow/schema.cue): the jumping bugs first
 * (a P0's before a P1's), then, in order "ready" (PRONTO-658, the default), first in, first out by when each became
 * Ready, or, in order "filed" (PRONTO-1538), by when each was filed (`filedAt`, and `umbrella`, the number of the
 * issue it is a child of, before its own number), then by number. `issues` are `{key, sequence, jump, p0, readyAt,
 * filedAt, umbrella}`; one with no time for the order comes last of its kind. */
export function pullOrder(issues, order = "ready") {
  const at = (i) => (order === "filed" ? i.filedAt : i.readyAt);
  const t = (i) => (Number.isFinite(Date.parse(at(i) ?? "")) ? Date.parse(at(i)) : Infinity);
  const u = (i) => (order === "filed" ? i.umbrella ?? i.sequence : 0);
  return [...issues].sort((a, b) => Number(!!b.jump && !!b.p0) - Number(!!a.jump && !!a.p0) || Number(!!b.jump) - Number(!!a.jump) || (t(a) < t(b) ? -1 : t(a) > t(b) ? 1 : 0) || u(a) - u(b) || a.sequence - b.sequence);
}

/** The split of a lane's slots for `mayStart`: only the engineer lane keeps `reserved` slots for feature issues (`featureBusy` of the busy ones are features, `feature` says whether this issue is one); another lane has none (null). */
export function laneSplit(name, lane, feature) {
  return name === "engineer" ? { reserved: lane.reserved ?? 0, featureBusy: lane.featureBusy ?? 0, feature } : null;
}

/** The composition `#Next` of workflow.cue names: the key of the first of `pullOrder(queued, cfg.order)` that `mayStart` lets the lane start, null
 * when none. `queued` are `#Queued` (`{key, sequence, bug, feature, priority: "P0".."P3"|"none", readyAt, filedAt, umbrella?}`), `lane` is
 * `{slots, busy, reserved, featureBusy}`, `cfg` is `{order, jump, name}` (`jump`: the priorities whose bugs jump, default P0 and P1; `name`: the
 * lane's name for the `why`, default "engineer"). Pure: the queue's I/O (queue.ts `pull`) iterates the same two functions. */
export function nextReady(queued, lane, cfg = {}) {
  const jump = cfg.jump ?? ["P0", "P1"];
  const rows = queued.map((q) => {
    const j = !!q.bug && jump.includes(q.priority);
    return { ...q, jump: j, p0: j && q.priority === "P0" };
  });
  const order = pullOrder(rows, cfg.order ?? "ready");
  const name = cfg.name ?? "engineer";
  const cap = lane.cap === undefined || lane.cap === null ? null : { engineers: lane.cap, why: "capped" };
  const first = order.find((q) => mayStart(lane.busy, lane.slots, q.priority, name, "P0", laneSplit(name, lane, !!q.feature), cap).ok);
  return first ? first.key : null;
}

/** Where an issue sorts in "filed" order: when it was filed and the number it sorts at. With `inherit`
 * (`queue.childrenAtUmbrella`), a child takes its umbrella's creation time and number, found by the id
 * its `parent` names among `all` (`{id, sequence_id, created_at, parent}`); one level only, so a cycle
 * of parents ends at once. A parent the board did not list leaves the child at its own. */
export function filedPlace(issue, all, inherit) {
  const up = inherit && issue.parent ? (all ?? []).find((x) => x.id === issue.parent && x.id !== issue.id) : null;
  return up ? { filedAt: up.created_at ?? issue.created_at ?? null, umbrella: up.sequence_id } : { filedAt: issue.created_at ?? null, umbrella: issue.sequence_id };
}

/** What merged and when, by day: `times` are ISO moments an issue merged. `today` and `week` count the
 * moments on the day of `now` and in the `days` before it, `byDay` each day with its count, newest
 * first, days in `timeZone`. */
export function mergedByDay(times, now, timeZone, days = 7) {
  const n = now instanceof Date ? now.getTime() : Date.parse(now);
  const within = (times ?? []).map((t) => Date.parse(t)).filter((t) => Number.isFinite(t) && t <= n && n - t < days * DAY);
  const counts = new Map();
  for (const t of within) {
    const d = dayOf(t, timeZone);
    counts.set(d, (counts.get(d) ?? 0) + 1);
  }
  const byDay = [...counts].sort((a, b) => (a[0] < b[0] ? 1 : -1)).map(([day, count]) => ({ day, count }));
  return { today: counts.get(dayOf(n, timeZone)) ?? 0, week: within.length, byDay };
}

/** The day a moment falls on in `timeZone`, YYYY-MM-DD. */
export function dayOf(at, timeZone) {
  const t = new Intl.DateTimeFormat("en-CA", { timeZone, year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(new Date(at)).reduce((o, p) => ({ ...o, [p.type]: p.value }), {});
  return `${t.year}-${t.month}-${t.day}`;
}

const DAY = 86400000;

/** What a pull request event from GitHub is to the flow: merged is a closed event that merged. */
export function prEvent(action, merged) {
  if (action === "closed") return merged ? "merged" : "closed";
  return ["opened", "reopened", "ready_for_review"].includes(action) ? action : null;
}

/** What to do about a pull request without an issue key: a chore passes, anything else fails
 * the check (rule 3: no work reaches main without an issue), or only warns while `warn`. */
export function missingKey(labels, chore, warn, identifier) {
  if (labels.includes(chore)) return { ok: true, say: `labelled ${chore}: no issue needed` };
  const say = `this pull request names no issue: put its key (${identifier}-123) in the title, or label it ${chore}`;
  return { ok: warn, say: warn ? `warning: ${say}` : say };
}

/** The flags a merge added that are off where the app is released: those of the app's generated
 * flagd file (flags/flags.json) at the merge, `head`, not at its base, whose default variant is false.
 * `base` is null when the file is new. The flags to flip on later (PRONTO-265). */
export function addedFlags(base, head) {
  const before = new Set(Object.keys(base?.flags ?? {}));
  return Object.entries(head?.flags ?? {})
    .filter(([name, f]) => !before.has(name) && f?.variants?.[f.defaultVariant] === false)
    .map(([name]) => name)
    .sort();
}

/** A flag's note in an app's flags_spec.cue (`flags: <flag>: {` or `<flag>: {` inside `flags: {`),
 * its multi-line string dedented to one paragraph; null when the flag or its note is not there. */
export function flagNote(cue, flag) {
  const text = String(cue ?? "");
  const at = new RegExp(`(?:^|[\\s{])${flag.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}:\\s*\\{`, "m").exec(text);
  if (!at) return null;
  const rest = text.slice(at.index + at[0].length);
  const m = /^\s*note:\s*"""\n([\s\S]*?)\n\s*"""/m.exec(rest);
  // The note is the flag's own: no other flag's block opens before it.
  if (!m || /^\s*(?:[A-Za-z0-9_]+:\s*)+\{/m.test(rest.slice(0, m.index))) return null;
  return m[1].split("\n").map((l) => l.trim()).filter(Boolean).join(" ");
}

/** A flip issue's title: what turning the flag on for everyone in the app is called on the board. */
export function flipTitle(flag, app) {
  return `Flip ${flag} on in ${app}`;
}

/** The flag a flip issue's title names ("Flip <flag> on in <app>"), or null for another issue. */
export function flipOf(title) {
  const m = /^Flip `?([A-Za-z0-9_.-]+)`? on in \S/.exec(String(title ?? "").trim());
  return m ? m[1] : null;
}

/** Whether an issue waits for a release (PRONTO-666): an Implementing flip issue with the wait label,
 * `waitId` the label's id on the board (null when the board has none). It holds no slot. */
export function waitsRelease(role, name, labels, waitId) {
  return role === "implementing" && flipOf(name) !== null && !!waitId && (labels ?? []).includes(waitId);
}

/** What `wait --pr` does with an issue whose fix merged under another issue's pull request (`key` its "#n"):
 * an Implementing flip issue waits for the release holding it ({wait: true}, PRONTO-666); any other issue
 * moves as its own merge would have ({to: <role>}, moveFor "merged", PRONTO-1050), so the release and flip
 * hooks finish it; else {refused: why}. `done` is doneAt's answer, `modules` the issue's, `released` the flow's
 * modules release-cron releases (schema.cue `released`): a flagless issue whose release is what finishes it
 * (done "release") must be in one of them. An issue that ends at its merge (infra, design, plugins) or at its
 * flag's flip needs no such module. */
export function waitPlan({ key, role, flip, merged, openPr, done, modules, released }) {
  if (!merged) return { refused: `${key} is not merged` };
  if (openPr) return { refused: "it has an open pull request" };
  if (flip) return role === "implementing" ? { wait: true } : { refused: "only an Implementing flip waits" };
  if (done === "release" && !(modules ?? []).some((m) => (released ?? []).includes(m))) return { refused: "it is in no module release-cron releases, so no release would finish it" };
  const to = moveFor("merged", role, done);
  if (to) return { to };
  return { refused: role === "cancelled" ? "a cancelled issue is never moved" : rank(role) < 0 ? "its state plays no role in the flow" : `it is ${role} already` };
}

/** Whether a waiting issue's fix is released: `prs` are `{merged, held}` of its linked pull requests (held:
 * the released commit holds its merge). True when some merged and every merged one is held. */
export function fixReleased(prs) {
  // A pull request whose state could not be read (gh failed) may be a fix not yet released: wait.
  if ((prs ?? []).some((p) => p.read === false)) return false;
  const merged = (prs ?? []).filter((p) => p.merged);
  return merged.length > 0 && merged.every((p) => p.held);
}

/** An issue's labels without the wait label (`waitId`), every other label kept (bug, on-hold). */
export function unwaited(labels, waitId) {
  return (labels ?? []).filter((l) => l !== waitId);
}

/** The flip issue of an app's flag among `issues` (`{name, modules}`): titled for the flag, in the
 * app's module, whatever its state, so one filed by hand (PRONTO-225..264) is never filed twice;
 * null when there is none. */
export function flipIssueOf(issues, flag, app) {
  return (issues ?? []).find((i) => flipOf(i.name) === flag && (i.modules ?? []).includes(app)) ?? null;
}

/** Where a flip moves the flag's flip issue, as a role: Done from any open state (it waits in the
 * Backlog for the owner's go, not for a pull request); null when it is Done or cancelled already. */
export function flipIssueMove(state) {
  return state === "done" || state === "cancelled" || rank(state) < 0 ? null : "done";
}

/** How long a flag is on for everyone before its removal issue is filed, in days (the owner, 2026-11-11). */
export const REMOVE_AFTER_DAYS = 7;

/** A removal issue's title: the flag and its off-path code leave the app a week after its flip. */
export function removeTitle(flag, app) {
  return `Remove flag ${flag} from ${app}`;
}

/** The flag a removal issue's title names ("Remove flag <flag> from <app>"), or null for another issue. */
export function removeOf(title) {
  const m = /^Remove flag `?([A-Za-z0-9_.-]+)`? from \S/.exec(String(title ?? "").trim());
  return m ? m[1] : null;
}

/** The removal issue of an app's flag among `issues` (`{name, modules}`): titled for the flag, in the
 * app's module, whatever its state (Done and Cancelled too), so it is never filed twice; null when none. */
export function removeIssueOf(issues, flag, app) {
  return (issues ?? []).find((i) => removeOf(i.name) === flag && (i.modules ?? []).includes(app)) ?? null;
}

/** Whether a flag on for everyone since `since` (an ISO time) has been so for `days` by `now`, both
 * injected: a missing or unreadable time is never old enough. */
export function onForDays(since, now, days = REMOVE_AFTER_DAYS) {
  const t = Date.parse(since ?? "");
  const n = now instanceof Date ? now.getTime() : Date.parse(now ?? "");
  return Number.isFinite(t) && Number.isFinite(n) && n - t >= days * 86400000;
}

/** The flags a flip issue's title names: "Flip <flag> on in <app>", or several, as PRONTO-44 was filed by
 * hand ("Flip trial_banner and roman_army on for everyone where Bonk Chess is released"; commas too);
 * empty for another issue. */
export function flipFlagsOf(title) {
  const m = /^Flip (.+?) on (?:in|for) \S/.exec(String(title ?? "").trim());
  if (!m) return [];
  const names = m[1].split(/\s*,\s*(?:and\s+)?|\s+and\s+/).map((n) => n.replace(/^`|`$/g, ""));
  return names.every((n) => /^[A-Za-z0-9_.-]+$/.test(n)) ? names : [];
}

/** Since when each flag on by default in an app's flags.json has been so, from the file's versions along
 * the released history (`versions`: `{at, flags}`, newest first, `flags` the file's parsed JSON): the
 * time of the oldest version of the run of versions, back from the newest, in which it is on. A flag is on
 * when its default variant is the boolean true (billing_grants' object is no flag to remove). When the
 * history runs out still on, its oldest version's time: a lower bound, never too old. `{flag: at}`. */
export function onSince(versions) {
  const on = (file, flag) => {
    const f = file?.flags?.[flag];
    return f?.variants?.[f.defaultVariant] === true;
  };
  const [newest, ...older] = versions ?? [];
  const since = {};
  for (const flag of Object.keys(newest?.flags?.flags ?? {}).filter((f) => on(newest.flags, f))) {
    let at = newest.at;
    for (const v of older) {
      if (!on(v.flags, flag)) break;
      at = v.at;
    }
    since[flag] = at;
  }
  return since;
}

/** The removal issues to file for an app, `[{flag, flip}]` or `[{flag, since}]`, sorted by flag, once per flag,
 * none for a flag with a removal issue among `issues` (any state). A flag goes by its flip issue
 * (`{name, modules, state, doneAt}`, `state` a role, `doneAt` when it went Done: the board's completion time)
 * when one is Done, titled for it alone or with others: due once Done `days` ago by `now`. A flag with no
 * Done flip issue (on by a merge before flip issues, or its flip cancelled) goes by `on`, `{flag: since}` from
 * the released history (onSince): due once on `days`. */
export function removalsDue(issues, app, now, days = REMOVE_AFTER_DAYS, on = {}) {
  const due = new Map();
  const flipped = new Set();
  for (const i of issues ?? []) {
    if (i.state !== "done" || !(i.modules ?? []).includes(app)) continue;
    for (const flag of flipFlagsOf(i.name)) {
      flipped.add(flag);
      if (!onForDays(i.doneAt, now, days) || removeIssueOf(issues, flag, app) || due.has(flag)) continue;
      due.set(flag, { flag, flip: i });
    }
  }
  for (const [flag, since] of Object.entries(on ?? {})) {
    if (flipped.has(flag) || !onForDays(since, now, days) || removeIssueOf(issues, flag, app)) continue;
    due.set(flag, { flag, since });
  }
  return [...due.values()].sort((a, b) => (a.flag < b.flag ? -1 : a.flag > b.flag ? 1 : 0));
}

/** How long a board call waits before try `attempt + 1` (ms): 2 s doubling, at most 30 s. The caller
 * adds jitter, so processes that failed together do not ask again together (PRONTO-1707). */
export function backoff(attempt) {
  return Math.min(2000 * 2 ** attempt, 30_000);
}

/** Whether a board call that failed is asked again, and after how long (ms), or null to give up.
 * `failure` is the HTTP status, or "timeout" / "network" when no answer came. A 429 never ran, so
 * any call is asked again; a GET, PATCH, PUT or DELETE is the same call twice, so a timeout, a lost
 * connection or a 5xx asks again too; a POST that got no answer may have been made (a comment, an
 * issue), so it is not asked twice. `tries` calls in all (PRONTO-341: a call that never answered
 * held a verb for ever). */
export function askAgain(method, failure, attempt, tries = 4) {
  if (attempt + 1 >= tries) return null;
  const wait = backoff(attempt);
  if (failure === 429) return wait;
  const same = ["GET", "HEAD", "PATCH", "PUT", "DELETE"].includes(String(method).toUpperCase());
  if (!same) return null;
  if (failure === "timeout" || failure === "network" || (typeof failure === "number" && failure >= 500)) return wait;
  return null;
}

/** askAgain under a retry budget: `spent` retries already made by this process, `budget` the most it
 * may make in all. Once spent, every failure is final, so a Plane that stays down is reported, not
 * waited on for ever (PRONTO-1707: 35 processes each retrying kept Plane down). */
export function retryVerdict(method, failure, attempt, spent, budget) {
  if (spent >= budget) return null;
  return askAgain(method, failure, attempt);
}

/** Whether a failure says Plane is down, not that this call was wrong: 502, 503, 504 or no answer in time. */
export function tripsBreaker(failure) {
  return failure === 502 || failure === 503 || failure === 504 || failure === "timeout";
}

/** Whether the shared breaker is open: a failure that trips it wrote `untilMs`, and calls before it fail at once. */
export function breakerOpen(untilMs, nowMs) {
  return Number.isFinite(untilMs) && nowMs < untilMs;
}

/** What a claim comment says: `claim <nonce>`, and ` by <session>` when the pull knew its session. */
const CLAIM = /\bclaim ([0-9a-z-]{8,})(?: by ([\w.-]{1,64}))?/i;

/** A pull's claim on an issue, written in the comment that moves it: `claim <nonce>`, and
 * `claim <nonce> by <session>` when a session is given, so the board says who holds each key.
 * @param {string} nonce
 * @param {string | null} [session] */
export function claimText(nonce, session = null) {
  return session ? `claim ${nonce} by ${session}` : `claim ${nonce}`;
}

/** Which of two pulls racing for one issue keeps it (PRONTO-341: two sessions both moved PRONTO-298):
 * each moves the issue and comments its claim, then reads the comments; the claim made first, among
 * those of the last `windowS` seconds, wins, and the other pull leaves the issue to it and takes the
 * next. `comments` are `{html, at}` (an ISO time); null when no claim is there. Equal times go to
 * the smaller nonce, so both pulls agree. */
export function claimWinner(comments, now, windowS = 600) {
  const since = new Date(now).getTime() - windowS * 1000;
  const claims = comments.flatMap((c) => {
    const m = CLAIM.exec(String(c.html ?? ""));
    const at = new Date(c.at).getTime();
    return m && at >= since ? [{ nonce: m[1], at }] : [];
  });
  claims.sort((a, b) => a.at - b.at || (a.nonce < b.nonce ? -1 : a.nonce > b.nonce ? 1 : 0));
  return claims[0]?.nonce ?? null;
}

/** The claim that holds an issue: the one that won, as claimWinner picks a winner. The latest claim comment
 * fixes the moment, and among the claims of the 10 minutes before it the first made keeps the issue (a pull
 * that lost a race wrote a claim too, and is not the holder). `{session, at}` (an ISO time) of that claim, or
 * null when there is none or it names no session (a pull with no session, or an issue started by hand).
 * `comments` are `{html, at}`. */
export function claimOf(comments) {
  const claims = (comments ?? []).flatMap((c) => {
    const m = CLAIM.exec(String(c.html ?? ""));
    const t = Date.parse(c.at);
    return m && Number.isFinite(t) ? [{ nonce: m[1], session: m[2] ?? null, t }] : [];
  });
  if (!claims.length) return null;
  const nonce = claimWinner(comments, new Date(Math.max(...claims.map((c) => c.t))).toISOString());
  const won = claims.find((c) => c.nonce === nonce);
  return won?.session ? { session: won.session, at: new Date(won.t).toISOString() } : null;
}

/** Who holds an issue: the session named by the claim that won (claimOf), or null. */
export function holderOf(comments) {
  return claimOf(comments)?.session ?? null;
}

/** The sessions with nothing to build (the owner, 2026-12-04: never idle engineers). `claims`:
 * `[{key, role, lane, session, at, since}]`, one for each issue whose claim names a session (the Implementing
 * and Review issues and the Merged, Live and Done ones of the last `days`; `role` the issue's role now, `at`
 * when it was claimed, `since` when it entered that role: its move into Review, or its completion; `at` when
 * missing). A session is idle when its latest claim is of an issue in Review, Merged, Live or Done that
 * entered that role in the last `days`, and it holds no Implementing issue (an old claim on an Implementing
 * issue still holds it). A claim days old whose pull request opened just now is idle. `[{session, key, role,
 * lane}]`, by session. */
export function idleSessions(claims, now, days = 2) {
  const by = new Map();
  for (const c of claims) by.set(c.session, [...(by.get(c.session) ?? []), c]);
  const idle = [];
  for (const [session, cs] of by) {
    if (cs.some((c) => c.role === "implementing")) continue;
    const last = cs.reduce((a, b) => (Date.parse(b.at) > Date.parse(a.at) ? b : a));
    if (!["review", "merged", "live", "done"].includes(last.role)) continue;
    if (new Date(now).getTime() - Date.parse(last.since ?? last.at) > days * 86400000) continue;
    idle.push({ session, key: last.key, role: last.role, lane: last.lane });
  }
  return idle.sort((a, b) => (a.session < b.session ? -1 : a.session > b.session ? 1 : 0));
}

/** Each idle session's next key: the head of its lane's queue, the one after it for a second idle session
 * of the lane. `queues`: `{lane: [key, ...]}` in pull order. `[{...idle, next}]`, `next` null when the
 * lane has no more. */
export function pairIdle(idle, queues) {
  const used = {};
  return idle.map((s) => {
    const n = used[s.lane] ?? 0;
    used[s.lane] = n + 1;
    return { ...s, next: queues[s.lane]?.[n] ?? null };
  });
}

/** The roles that are work and those that are waiting (the owner, 2026-12-04: "I also want to measure each
 * stage"): workflow.cue's `workflow.measure`, which tests/unit holds this to. Done is neither. */
export function measureOf() {
  return { work: ["refine", "implementing"], wait: ["backlog", "ready", "review", "merged", "live"] };
}

/** An issue's time in each role, in ms, from its state moves up to `doneAt`: `moves` are `{to, at}`, `to` a
 * state's id, `roleOfState` maps an id to its role (a state of no role is not counted). The stay before the
 * first move is in an unknown state, so it counts from `createdAt` in backlog. A role visited twice adds up;
 * a move before the stay began or after `doneAt` is clamped. `{role: ms}`, only the roles with time; `{}`
 * when `createdAt` or `doneAt` is not a time. */
export function stagesOf(moves, roleOfState, createdAt, doneAt) {
  const start = Date.parse(createdAt);
  const end = Date.parse(doneAt);
  if (!Number.isFinite(start) || !Number.isFinite(end)) return {};
  const ms = (moves ?? []).map((m) => ({ role: roleOfState[m.to] ?? null, t: Date.parse(m.at) })).filter((m) => Number.isFinite(m.t)).sort((a, b) => a.t - b.t);
  const out = {};
  let role = "backlog";
  let since = start;
  for (const m of [...ms, { role: null, t: end }]) {
    const t = Math.min(Math.max(m.t, since), end);
    if (role && t > since) out[role] = (out[role] ?? 0) + t - since;
    since = t;
    role = m.role;
  }
  return out;
}

/** The nearest-rank percentile `p` (0..1) of numbers; 0 for none. */
export const percentile = (xs, p) => (xs.length ? [...xs].sort((a, b) => a - b)[Math.ceil(p * xs.length) - 1] : 0);

/** How the flow ran over the last `days`: the issues that reached Merged, Live or Done in the window. `issues`:
 * `[{key, createdAt, moves}]`. An issue is counted when it first reached Merged, Live or Done (after its last
 * move out of them) within the window. A Done issue's lead time runs from its creation to its Done; one still
 * Merged or Live is not finished, so its time stops where it reached Merged: it is left out of `lead` and has
 * its own figure, `leadToMerged`. `{count, lead: {p50, p85, count} | null, leadToMerged: {p50, p85, count} | null,
 * perDay, efficiency, roles: {role: {p50, p85, share}}, biggestWait: {role, share} | null}`: times in ms, a
 * role's percentiles over the issues that spent time in it, `share` its part of all counted time, `efficiency`
 * the part of it that is work (`measure.work`) and `biggestWait` the wait role holding the most. `efficiency`
 * is null when no time counts. */
export function flowStats(issues, now, days, roleOfState, measure = measureOf()) {
  const to = new Date(now).getTime();
  const from = to - days * DAY_MS;
  const doneish = ["merged", "live", "done"];
  const lastIn = (ms, set) => {
    const out = ms.map((m, n) => (set.includes(m.role) ? -1 : n)).reduce((a, b) => Math.max(a, b), -1);
    return ms.slice(out + 1).find((m) => set.includes(m.role))?.t ?? null;
  };
  const rows = [];
  for (const i of issues) {
    const ms = (i.moves ?? []).map((m) => ({ role: roleOfState[m.to] ?? null, t: Date.parse(m.at) })).filter((m) => Number.isFinite(m.t)).sort((a, b) => a.t - b.t);
    const reached = lastIn(ms, doneish);
    const created = Date.parse(i.createdAt);
    if (reached === null || reached < from || reached > to || !Number.isFinite(created)) continue;
    const finished = ms[ms.length - 1].role === "done";
    const end = finished ? lastIn(ms, ["done"]) : reached;
    rows.push({ finished, lead: Math.max(0, end - created), stays: stagesOf(i.moves, roleOfState, i.createdAt, new Date(end).toISOString()) });
  }
  const total = rows.reduce((a, r) => a + r.lead, 0);
  const sum = (role) => rows.reduce((a, r) => a + (r.stays[role] ?? 0), 0);
  const roles = [...measure.work, ...measure.wait];
  // The roles' shares add up to exactly 1 (FLOW-8): rounded together, by largest remainder.
  const shares = sharesOf(Object.fromEntries(roles.map((role) => [role, sum(role)])));
  const waits = measure.wait.map((role) => ({ role, share: shares[role] })).filter((w) => w.share > 0).sort((a, b) => b.share - a.share);
  const leads = (xs) => (xs.length ? { p50: percentile(xs.map((r) => r.lead), 0.5), p85: percentile(xs.map((r) => r.lead), 0.85), count: xs.length } : null);
  return {
    count: rows.length,
    lead: leads(rows.filter((r) => r.finished)),
    leadToMerged: leads(rows.filter((r) => !r.finished)),
    perDay: Math.round((rows.length / days) * 1000) / 1000,
    // The sum of the work roles' shares, so the page's efficiency and its role table agree to the thousandth.
    efficiency: total ? Math.round(measure.work.reduce((a, r) => a + shares[r], 0) * 1000) / 1000 : null,
    roles: Object.fromEntries(roles.map((role) => {
      const xs = rows.map((r) => r.stays[role] ?? 0).filter((x) => x > 0);
      return [role, { p50: percentile(xs, 0.5), p85: percentile(xs, 0.85), share: shares[role] }];
    })),
    biggestWait: waits[0] ?? null,
  };
}

// ---- Metrics for every machine (change 3): pure functions of events (events.cue shapes), never reading anything. ----

/** The facts no PR instant knows, as the replay says them (replay.js re-exports it): `mergeable` is read when `gh` is asked, so `conflict` is unknown at every event. Stats leave these out of an unknown share. */
export const ALWAYS_UNKNOWN = ["conflict"];

/** The smallest sample at which nearest-rank p85 is not the maximum (ceil(.85 * 7) = 6 < 7): below it a comparison of windows says "too few to compare". */
export const SAMPLE_FLOOR = 7;

// `+ 0` turns a -0 into 0.
const round3 = (x) => Math.round(x * 1000) / 1000 + 0;
const TERMINAL_PR = ["merged", "closed"];

/** Shares of each key's ms in their total, rounded to 0.001 by largest remainder (ties to the key first given) so they add up to exactly 1 (FLOW-8); all 0 when there is no time. */
export function sharesOf(ms) {
  const keys = Object.keys(ms ?? {});
  const v = keys.map((k) => Math.max(0, Math.round(Number(ms[k]) || 0)));
  const total = v.reduce((a, b) => a + b, 0);
  if (!total) return Object.fromEntries(keys.map((k) => [k, 0]));
  const q = v.map((x) => Math.floor((x * 1000) / total));
  const r = v.map((x, i) => x * 1000 - q[i] * total);
  let left = 1000 - q.reduce((a, b) => a + b, 0);
  for (const i of keys.map((_, n) => n).sort((a, b) => r[b] - r[a] || a - b)) {
    if (left <= 0) break;
    q[i]++;
    left--;
  }
  return Object.fromEntries(keys.map((k, i) => [k, q[i] / 1000]));
}

/** The events by id, each id's in time order (ties as given), as a Map. */
function byId(events) {
  const m = new Map();
  (events ?? []).forEach((e, i) => m.set(e.id, [...(m.get(e.id) ?? []), { e, i }]));
  return new Map([...m].map(([id, xs]) => [id, xs.sort((a, b) => Date.parse(a.e.at) - Date.parse(b.e.at) || a.i - b.i).map((x) => x.e)]));
}

/** Each id's stays, from consecutive events: `{id: [{state, at, end, unknown}]}`. `end` is the next event's `at`, else null (the stay goes on). A stay's `unknown` is
 * its entering event's `unknown` less ALWAYS_UNKNOWN. */
export function staysOf(events) {
  return Object.fromEntries([...byId(events)].map(([id, es]) => [id, es.map((e, n) => ({ state: e.to, at: e.at, end: es[n + 1]?.at ?? null, unknown: (e.unknown ?? []).filter((u) => !ALWAYS_UNKNOWN.includes(u)) }))]));
}

export const pctOf = (xs) => ({ p50: percentile(xs, 0.5), p85: percentile(xs, 0.85), count: xs.length });

/** Per-state figures from samples `{state, ms, unk}` (unk: ms of the sample whose entering event was unknown): for each state with time, p50 and p85 over the samples with time in it,
 * its share of all the time (sharesOf), and `unknownShare`, the part of the state's time that is unknown. */
function stateStats(samples) {
  const by = new Map();
  for (const s of samples) {
    if (!(s.ms > 0)) continue;
    const a = by.get(s.state) ?? { xs: [], unk: 0, total: 0 };
    a.xs.push(s.ms);
    a.unk += s.unk;
    a.total += s.ms;
    by.set(s.state, a);
  }
  const names = [...by.keys()].sort();
  const shares = sharesOf(Object.fromEntries(names.map((n) => [n, by.get(n).total])));
  return Object.fromEntries(names.map((n) => [n, { ...pctOf(by.get(n).xs), share: shares[n], unknownShare: round3(by.get(n).unk / by.get(n).total) }]));
}

/** One machine's figures over `win` = `{from, to}` (ISO), `[from, to)`; `opts.open` (issue only) is `{lane: n}` in work now, `opts.ids` (pr only) the ids of the pull requests that are the cohort, as a what-if pins it (the window then bounds nothing for the pull requests). See devflow/stats.cue for the shapes. A pull request is counted when its last event
 * (merged or closed) falls in the window, and its whole life with it; an issue when it last entered Merged, Live or Done in it (flowStats' rule); a release's outcomes and steps by the `end` events in it and its
 * states by the stays that ended in it, each stay one sample. A stay that began with an unknown fact counts as known time in its state and also in its `unknownShare` (conflict, always unknown, is left out). */
export function machineStats(events, machine, win, opts = {}) {
  const from = Date.parse(win.from);
  const to = Date.parse(win.to);
  const days = (to - from) / DAY_MS;
  const inWin = (t) => t >= from && t < to;
  if (machine === "pr") return prStats(events, inWin, days, opts.ids ? new Set(opts.ids) : null);
  if (machine === "release") return releaseStats(events, inWin);
  if (machine === "issue") return issueStats(events, inWin, days, opts);
  throw new Error(`no stats for machine ${machine}`);
}

function prStats(events, inWin, days, ids = null) {
  const all = byId(events);
  const stays = staysOf(events);
  // `ids` (opts.ids, a what-if's pinned cohort) names the pull requests that count whatever their events say now; else those whose last event is in the window.
  const cohort = [...all].filter(([id, es]) => TERMINAL_PR.includes(es[es.length - 1].to) && (ids ? ids.has(id) : inWin(Date.parse(es[es.length - 1].at))));
  const samples = [];
  const fix = [];
  const roundOf = [];
  const toMerge = [];
  let redPrs = 0;
  let unfixed = 0;
  let merged = 0;
  let unknownRounds = 0;
  for (const [id, es] of cohort) {
    const st = stays[id];
    const per = new Map();
    let red = false;
    st.forEach((s, n) => {
      if (s.end === null || TERMINAL_PR.includes(s.state)) return;
      const ms = Date.parse(s.end) - Date.parse(s.at);
      const a = per.get(s.state) ?? { ms: 0, unk: 0 };
      a.ms += ms;
      if (s.unknown.length) a.unk += ms;
      per.set(s.state, a);
      if (s.state === "red") {
        red = true;
        if (st[n + 1]?.state === "closed") unfixed++;
        else fix.push(ms);
      }
    });
    for (const [state, a] of per) samples.push({ state, ...a });
    if (red) redPrs++;
    if (es[es.length - 1].to === "merged") {
      merged++;
      toMerge.push(Date.parse(es[es.length - 1].at) - Date.parse(es[0].at));
      // `reviews` (the heads Codex reviewed) when an event has it: `round` stays at 1 on a pull request that touches .github/.
      const known = es.map((e) => (Number.isInteger(e.facts?.reviews) ? e.facts.reviews : e.facts?.round)).filter(Number.isInteger);
      if (known.length) roundOf.push(Math.max(...known));
      else unknownRounds++;
    }
  }
  const dist = { "0": 0, "1": 0, "2": 0, "3+": 0 };
  for (const r of roundOf) dist[r >= 3 ? "3+" : String(r)]++;
  return {
    count: cohort.length,
    merged,
    closed: cohort.length - merged,
    perDay: days > 0 ? round3(merged / days) : 0,
    toMerge: pctOf(toMerge),
    states: stateStats(samples),
    red: { share: cohort.length ? round3(redPrs / cohort.length) : 0, prs: redPrs, fix: pctOf(fix), unfixed },
    rounds: { ...pctOf(roundOf), max: roundOf.length ? Math.max(...roundOf) : 0, dist, unknown: unknownRounds },
  };
}

function releaseStats(events, inWin) {
  const ends = events.filter((e) => e.src?.kind === "end" && inWin(Date.parse(e.at)));
  const outcomes = { released: 0, failed: 0, stopped: 0 };
  const causes = {};
  const steps = new Map();
  const runs = [];
  for (const e of ends) {
    const f = e.facts ?? {};
    if (f.outcome in outcomes) outcomes[f.outcome]++;
    if (f.outcome === "failed" || f.outcome === "stopped") causes[f.cause || "none"] = (causes[f.cause || "none"] ?? 0) + 1;
    if (Number.isFinite(f.runSec)) runs.push(f.runSec * 1000);
    for (const [name, secs] of Object.entries(f.steps ?? {})) if (Number.isFinite(secs)) steps.set(name, [...(steps.get(name) ?? []), secs * 1000]);
  }
  const samples = [];
  for (const sts of Object.values(staysOf(events))) {
    for (const s of sts) {
      if (s.end === null || !inWin(Date.parse(s.end))) continue;
      const ms = Date.parse(s.end) - Date.parse(s.at);
      samples.push({ state: s.state, ms, unk: s.unknown.length ? ms : 0 });
    }
  }
  const tried = outcomes.released + outcomes.failed;
  const restores = [];
  let open = 0;
  // Time to restore: from a failed run's end to the end of the next released run of its app, counted for the first failure of a streak (the one after a release, or none) that ended in the window; one with no release yet is open.
  for (const rows of byId(events.filter((e) => e.src?.kind === "end" && ["released", "failed"].includes(e.facts?.outcome))).values()) {
    rows.forEach((e, n) => {
      if (e.facts.outcome !== "failed" || rows[n - 1]?.facts.outcome === "failed" || !inWin(Date.parse(e.at))) return;
      const next = rows.slice(n + 1).find((x) => x.facts.outcome === "released");
      if (next) restores.push(Date.parse(next.at) - Date.parse(e.at));
      else open++;
    });
  }
  return {
    runs: ends.length,
    outcomes,
    causes: Object.fromEntries(Object.entries(causes).sort(([a], [b]) => (a < b ? -1 : 1))),
    success: tried ? round3(outcomes.released / tried) : null,
    run: pctOf(runs),
    steps: Object.fromEntries([...steps].sort(([a], [b]) => (a < b ? -1 : 1)).map(([name, xs]) => [name, pctOf(xs)])),
    states: stateStats(samples),
    restore: { ...pctOf(restores), open },
  };
}

function issueStats(events, inWin, days, opts) {
  const lanes = {};
  for (const es of byId(events).values()) {
    const at = reachedOf(es);
    if (at === null || !inWin(at)) continue;
    const lane = [...es].reverse().find((e) => e.facts?.lane)?.facts.lane ?? "none";
    lanes[lane] = (lanes[lane] ?? 0) + 1;
  }
  for (const lane of Object.keys(opts.open ?? {})) lanes[lane] ??= 0;
  return {
    lanes: Object.fromEntries(Object.keys(lanes).sort().map((lane) => [lane, { done: lanes[lane], perDay: days > 0 ? round3(lanes[lane] / days) : 0, wip: opts.open ? opts.open[lane] ?? 0 : null }])),
  };
}

/** When an issue (its events, in time order) last entered Merged, Live or Done and stayed in them (ms), or null when it is not in one now. */
function reachedOf(es) {
  const doneish = ["merged", "live", "done"];
  let i = es.length - 1;
  while (i >= 0 && doneish.includes(es[i].to)) i--;
  return i < es.length - 1 ? Date.parse(es[i + 1].at) : null;
}

/** The ids of the pull requests whose life ended (merged or closed) in `win`: the cohort of `machineStats(events, "pr", win)`, which a what-if pins by `opts.ids`. */
export function reachedPrIds(prEvents, win) {
  const from = Date.parse(win.from);
  const to = Date.parse(win.to);
  return [...byId(prEvents)].filter(([, es]) => {
    const last = es[es.length - 1];
    const t = Date.parse(last.at);
    return TERMINAL_PR.includes(last.to) && t >= from && t < to;
  }).map(([id]) => id);
}

/** The keys of the issues that reached Merged, Live or Done in `win`, for reading only the pull requests that matter to a window. */
export function reachedKeys(issueEvents, win) {
  const from = Date.parse(win.from);
  const to = Date.parse(win.to);
  return [...byId(issueEvents)].filter(([, es]) => {
    const t = reachedOf(es);
    return t !== null && t >= from && t < to;
  }).map(([key]) => key);
}

/** The lead from Ready to release, issue by issue (exported for the bottleneck ranking and the tests): for each issue that reached Merged, Live or Done in `win`, the instants `tReady`, `tImpl`, `tPr`,
 * `tMerge`, `tStart` and `tEnd` (ms; the last two null unless a run released it), made contiguous (each at least the one before), the five stages' ms, the PR states' ms of the `pr` stage (`prStates`), the release states' ms of the gap and of the run (`gapStates`, `runStates`: those of the releasing run's app) and how the issue joined: `released` (a run that ended by `win.to` released it), `notReleased` (it is still waiting: one of its apps has a release event by `win.to`, no run has released it and the board does not have it Live or Done then; its gap runs to `win.to` and its `gapStates` are those of the first such app by name, whatever state it is in, paused included), `noRun` (its apps have no release event by `win.to`, or the board already had it Live or Done: no run to wait for, and no gap), `noRelease` (its pull requests touch no `apps/<x>/`) or `unread` (pull requests name its key but none was read) or `unlinked` (no pull request names its key:
 * its review and merged entries stand for them). `entered` says which of `ready`, `work` and `pr` the issue entered (a Ready entry, an Implementing entry, a pull request or a Review entry): only those are samples of the stage. A pull request is an issue's when `links` (`owner/repo#n` to `{keys, apps}`) names its key, and one opened after the issue reached Merged is a follow-up (`followUps`), not part of the lead. */
export function leadRows(issueEvents, prEvents, releaseEvents, links, win, opts = {}) {
  const from = Date.parse(win.from);
  const to = Date.parse(win.to);
  const issues = byId(issueEvents);
  const prs = byId(prEvents);
  const prStays = staysOf(prEvents);
  const relStays = staysOf(releaseEvents);
  const ends = (releaseEvents ?? [])
    .filter((e) => e.src?.kind === "end" && e.facts?.outcome === "released" && Number.isFinite(e.facts.runSec))
    .map((e) => ({ app: e.id, end: Date.parse(e.at), start: Date.parse(e.at) - e.facts.runSec * 1000 }))
    .sort((a, b) => a.end - b.end);
  // An app can be waited for once its log has an event by `to` (an unread or empty log, or an app release-cron does not run, has none).
  const logged = (app) => (relStays[app] ?? []).some((st) => Date.parse(st.at) <= to);
  // A pull request names an issue by each key in its title or branch: it is linked to all of them.
  const linkedBy = new Map();
  for (const [id, l] of Object.entries(links ?? {})) for (const k of l?.keys ?? []) linkedBy.set(k, [...(linkedBy.get(k) ?? []), id]);
  // `opts.cohort` (issue keys, a what-if's pinned cohort) is the cohort instead of the issues that reached Merged, Live or Done in the window; the window then bounds only what has happened by `to`.
  const pinned = opts.cohort ? new Set(opts.cohort) : null;
  const rows = [];
  for (const [key, es] of issues) {
    if (pinned && !pinned.has(key)) continue;
    const reached = reachedOf(es);
    if (reached === null || (pinned ? reached >= to : reached < from || reached >= to)) continue;
    const entries = (role) => es.filter((e) => e.to === role).map((e) => Date.parse(e.at));
    const all = linkedBy.get(key) ?? [];
    const read = all.filter((id) => prs.has(id));
    // A pull request opened after the issue reached Merged is a follow-up that reuses its key: it is not part of this lead.
    const ids = read.filter((id) => Date.parse(prs.get(id)[0].at) <= reached);
    const followUps = read.length - ids.length;
    const created = ids.map((id) => Date.parse(prs.get(id)[0].at));
    const merged = ids.flatMap((id) => prs.get(id).filter((e) => e.to === "merged").map((e) => Date.parse(e.at)));
    let tMerge = merged.length ? Math.min(Math.max(...merged), reached) : reached;
    // Which stages the issue entered: a stage is a sample only for an issue that entered it (an issue made in Review has no Ready or work, whatever the contiguous instants below make of them).
    const reviewAt = entries("review")[0];
    let tPr = created.length ? Math.min(...created) : reviewAt ?? tMerge;
    // The last Ready before the pull request, and the first Implementing at or after it.
    const ready = entries("ready").filter((t) => t <= Math.max(tPr, tMerge)).pop() ?? null;
    const implAt = entries("implementing").find((t) => ready === null || t >= ready);
    let tImpl = implAt ?? tPr;
    const tReady = ready ?? tImpl;
    tImpl = Math.max(tImpl, tReady);
    tPr = Math.max(tPr, tImpl);
    tMerge = Math.max(tMerge, tPr);
    const apps = [...new Set(ids.flatMap((id) => links[id].apps ?? []))];
    // A multi-app pull request takes the first released run of any of its apps.
    const run = apps.length ? ends.find((r) => apps.includes(r.app) && r.start >= tMerge && r.end <= to) : undefined;
    // What the board had by `to`: an issue already Live or Done has nothing to wait for.
    const stateAt = es.filter((e) => Date.parse(e.at) <= to).pop()?.to ?? null;
    const waitApps = apps.filter(logged).sort();
    const waiting = !run && waitApps.length > 0 && stateAt !== "live" && stateAt !== "done";
    const status = ids.length ? (!apps.length ? "noRelease" : run ? "released" : waiting ? "notReleased" : "noRun") : all.length > read.length ? "unread" : "unlinked";
    const tStart = run ? run.start : null;
    const tEnd = run ? run.end : null;
    const prStates = ids.length ? prSplit(ids, prs, prStays, tPr, tMerge) : {};
    // The release states of the app while the issue waited for its run (the gap: to the run's start, or for an issue still waiting to the window's end) and while the run ran.
    const gapStates = run ? releaseSplit(run.app, relStays, tMerge, tStart) : waiting ? releaseSplit(waitApps[0], relStays, tMerge, to) : {};
    const runStates = run ? releaseSplit(run.app, relStays, tStart, tEnd) : {};
    const entered = { ready: ready !== null, work: implAt !== undefined, pr: created.length > 0 || reviewAt !== undefined };
    rows.push({ key, tReady, tImpl, tPr, tMerge, tStart, tEnd, status, followUps, entered, stages: { ready: tImpl - tReady, work: tPr - tImpl, pr: tMerge - tPr, gap: run ? tStart - tMerge : waiting ? Math.max(0, to - tMerge) : 0, run: run ? tEnd - tStart : 0 }, prStates, gapStates, runStates });
  }
  return rows;
}

/** The time of `[a, b)` split by the state `stayAt(x)` names at each instant: `cuts` are the instants a state may change (the stays' starts and ends), `stayAt(x)` the stay holding `x` or null
 * (time in none is in no state); `{state: {ms, unk}}`, `unk` the ms of the stays entered with an unknown fact. Shared by the PR split and the release split. */
function splitOf(cuts, a, b, stayAt) {
  const set = new Set([a, b]);
  for (const t of cuts) if (t > a && t < b) set.add(t);
  const pts = [...set].sort((x, y) => x - y);
  const out = {};
  for (let n = 0; n + 1 < pts.length; n++) {
    const s = stayAt(pts[n]);
    if (!s) continue;
    const cell = (out[s.state] ??= { ms: 0, unk: 0 });
    cell.ms += pts[n + 1] - pts[n];
    if (s.unknown.length) cell.unk += pts[n + 1] - pts[n];
  }
  return out;
}

const stayCuts = (stays) => stays.flatMap((s) => [Date.parse(s.at), s.end === null ? NaN : Date.parse(s.end)]);
const stayHolding = (stays, x) => stays.find((st) => Date.parse(st.at) <= x && (st.end === null || x < Date.parse(st.end))) ?? null;

/** The time of `[a, b)` in the PR machine's states: at each instant the state of the newest open pull request among `ids`; `{state: {ms, unk}}`. Time with no open pull request is in none. */
function prSplit(ids, prs, prStays, a, b) {
  return splitOf(ids.flatMap((id) => stayCuts(prStays[id])), a, b, (x) => {
    let best = null;
    for (const id of ids) {
      const created = Date.parse(prs.get(id)[0].at);
      const s = stayHolding(prStays[id], x);
      if (!s || TERMINAL_PR.includes(s.state) || (best && created < best.created)) continue;
      best = { created, s };
    }
    return best?.s ?? null;
  });
}

/** The time of `[a, b)` in the release states of `app`'s stays (`staysOf` over the release events): `{state: {ms, unk}}`; time no stay covers is in none. */
function releaseSplit(app, releaseStays, a, b) {
  const stays = releaseStays[app] ?? [];
  return splitOf(stayCuts(stays), a, b, (x) => stayHolding(stays, x));
}

/** The cohort of the lead figures from its observed rows (leadRows): `keys`, every issue that reached Merged, Live or Done in the window, and `ships`, those of them that were released or are waiting for a release (the only ones with a gap, a run and
 * a Ready to release), and `entered` (`{ready, work, pr}`), those that entered each stage (the only samples of it). Sorted. A policy that moves a release does not move the board's Live event, so a what-if takes both from the observed rows, whatever side it computes the figures on. */
export function leadCohortOf(rows) {
  const keysOf = (pick) => rows.filter(pick).map((r) => r.key).sort();
  return { keys: keysOf(() => true), ships: keysOf((r) => r.status === "released" || r.status === "notReleased"), entered: { ready: keysOf((r) => r.entered.ready), work: keysOf((r) => r.entered.work), pr: keysOf((r) => r.entered.pr) } };
}

/** The one lead-time calculation, for the snapshot (`leadStages`) and every side of a what-if (the bottleneck ranking is built from the same rows, not from this function): the figures over `cohort` (leadCohortOf of the observed rows `obsRows`), taken on `rows` (leadRows of the observed
 * events or of a what-if's moved ones; the same rows for the snapshot), `to` the window's end in ms. Each figure is `{p50, p85, count, open}`: `ready`, `work`, `pr` (the stages, a sample for every issue that entered the stage, zero included, none for one that did not),
 * `toMerge` (Ready to merge, every issue), and for the ships `gap` (merge to the run's start), `run` and `toRelease` (Ready to the run's end). A ship that has not reached the end by now (waiting, or a policy moved its release past `to`) is censored at what it
 * has waited since the figure's start, and counted in `open`, so the figure is a lower bound; one with no row at all (`absent`) is censored from its observed start. The run has no sample until a releasing run is known, and no bound either.
 * `fixFirstReady` is the Ready stage of `opts.fixKeys` only; `opts.events` are the issue events of this side, where an issue with no row ends its Ready stage (its first Implementing by now). `sampled` holds the keys each figure was taken over,
 * `released` counts the ships with a release, `pushed` those observed released that this side has not released by now, `absent` the cohort's with no row. */
export function leadFigures(cohort, obsRows, rows, to, opts = {}) {
  const fix = new Set(opts.fixKeys ?? []);
  const ships = new Set(cohort.ships);
  const entered = Object.fromEntries(["ready", "work", "pr"].map((n) => [n, new Set(cohort.entered[n])]));
  const obs = new Map(obsRows.map((o) => [o.key, o]));
  const by = new Map(rows.map((r) => [r.key, r]));
  const ended = (r) => r.tEnd !== null;
  // Where an issue with no row stands: its first entry into Implementing at or after its Ready, on this side's events, if it has happened by now (the Ready stage ends there, not at the merge).
  const implemented = (key) => {
    const o = obs.get(key);
    const at = (opts.events ?? []).filter((e) => e.id === key && e.to === "implementing").map((e) => Date.parse(e.at)).filter((t) => t >= o.tReady && t <= to).sort((a, b) => a - b)[0];
    return at === undefined ? null : at;
  };
  const spec = {
    ready: { start: (x) => x.tReady, value: (r) => r.stages.ready, only: entered.ready, noRowEnd: implemented },
    work: { start: (x) => x.tImpl, value: (r) => r.stages.work, only: entered.work },
    pr: { start: (x) => x.tPr, value: (r) => r.stages.pr, only: entered.pr },
    gap: { start: (x) => x.tMerge, value: (r) => r.stages.gap, only: ships, ended },
    run: { value: (r) => r.stages.run, only: ships, ended, noBound: true },
    toMerge: { start: (x) => x.tReady, value: (r) => r.tMerge - r.tReady },
    toRelease: { start: (x) => x.tReady, value: (r) => r.tEnd - r.tReady, only: ships, ended },
    fixFirstReady: { start: (x) => x.tReady, value: (r) => r.stages.ready, only: new Set([...fix].filter((k) => entered.ready.has(k))), noRowEnd: implemented },
  };
  const figs = {};
  const sampled = {};
  for (const [name, f] of Object.entries(spec)) {
    const over = cohort.keys.filter((k) => !f.only || f.only.has(k));
    const xs = [];
    // The keys the figure was really taken over, appended where each is looked at: never copied from the input.
    const seen = [];
    let censored = 0;
    for (const key of over) {
      const r = by.get(key);
      seen.push(key);
      let x;
      if (r) {
        if (!f.ended || f.ended(r)) x = f.value(r);
      } else if (f.noRowEnd) {
        const t = f.noRowEnd(key);
        if (t !== null) x = t - f.start(obs.get(key));
      }
      if (x === undefined) {
        // No release known yet: a run is no sample and no bound, any other figure is censored at what it has waited.
        if (f.noBound) continue;
        censored++;
        x = Math.max(0, to - f.start(r ?? obs.get(key)));
      }
      xs.push(x);
    }
    figs[name] = { ...pctOf(xs), open: censored };
    sampled[name] = seen;
  }
  const released = cohort.ships.filter((k) => by.get(k) && ended(by.get(k))).length;
  const pushed = cohort.ships.filter((k) => obs.get(k) && ended(obs.get(k)) && by.get(k) && !ended(by.get(k))).length;
  const absent = cohort.keys.filter((k) => !by.has(k)).length;
  return { figs, sampled, released, pushed, absent, keys: [...cohort.keys] };
}

/** The lead from Ready to release, split into its five stages, for the issues that reached Merged, Live or Done in `win` (leadRows); null when none did. The stages, `ready`
 * (Ready wait), `work`, `pr` (PR states), `gap` (the release gap) and `run` (the release run), are contiguous, so they add up to the lead; an issue still waiting for a release is in the gap at its wait so far, up to the window's end,
 * and adds nothing to the run (leadFigures). `toMerge` is Ready to merge for all of them, `toRelease` Ready to the run's end for the released and the wait so far for those waiting; each figure's `open` counts the waiting ones.
 * `prStates` splits the `pr` stage. With `opts.unread` (`{pr, release}`: a source that was not read), the fields that rest on it are null, never 0: what was released (the pull requests and the releases), what has no release app,
 * no linked PR or only unread ones and the follow-ups (the pull requests), and Ready to release. */
export function leadStages(issueEvents, prEvents, releaseEvents, links, win, opts = {}) {
  const rows = leadRows(issueEvents, prEvents, releaseEvents, links, win, opts);
  if (!rows.length) return null;
  const { figs } = leadFigures(leadCohortOf(rows), rows, rows, Date.parse(win.to));
  const count = (status) => rows.filter((r) => r.status === status).length;
  const names = ["ready", "work", "pr", "gap", "run"];
  const totals = Object.fromEntries(names.map((n) => [n, rows.reduce((a, r) => a + r.stages[n], 0)]));
  const shares = sharesOf(totals);
  const prSum = {};
  for (const r of rows) for (const [state, c] of Object.entries(r.prStates)) {
    const a = (prSum[state] ??= { ms: 0, unk: 0 });
    a.ms += c.ms;
    a.unk += c.unk;
  }
  const prShares = sharesOf(Object.fromEntries(Object.keys(prSum).sort().map((k) => [k, prSum[k].ms])));
  const prUnk = Object.values(prSum).reduce((a, c) => a + c.unk, 0);
  const noPr = opts.unread?.pr === true;
  const noRuns = noPr || opts.unread?.release === true;
  const gone = (off, x) => (off ? null : x);
  return {
    count: rows.length,
    released: gone(noRuns, count("released")),
    notReleased: gone(noRuns, count("notReleased")),
    noRelease: gone(noPr, count("noRelease")),
    noRun: gone(noRuns, count("noRun")),
    unlinked: gone(noPr, count("unlinked")),
    unread: gone(noPr, count("unread")),
    followUps: gone(noPr, rows.reduce((a, r) => a + r.followUps, 0)),
    toMerge: figs.toMerge,
    toRelease: gone(noRuns, figs.toRelease),
    // The gap and the run rest on which apps a pull request touches and on the release runs: with either unread they are null, not 0.
    stages: Object.fromEntries(names.map((n) => [n, noRuns && (n === "gap" || n === "run") ? null : { p50: figs[n].p50, p85: figs[n].p85, count: figs[n].count, share: shares[n], unknownShare: n === "pr" && totals.pr ? round3(prUnk / totals.pr) : 0, open: figs[n].open }])),
    prStates: Object.fromEntries(Object.keys(prShares).map((k) => [k, { share: prShares[k], unknownShare: prSum[k].ms ? round3(prSum[k].unk / prSum[k].ms) : 0 }])),
  };
}

/** `1 issue`, `2 issues`. */
export const plural = (n, word) => `${n} ${word}${String(n) === "1" ? "" : "s"}`;

const MACHINE_ORDER = ["issue", "pr", "release"];
const STAGE_ORDER = ["ready", "work", "pr", "gap", "run"];

/** The lead time of the cohort of leadStages split into ranked rows across the three machines, waiting apart from work (null when no issue reached Merged, Live or Done in `win`). A row is
 * `{machine, stage, state, kind, ms, share, items, p50, p85, unknownShare}`: the issue's Ready wait and work, each PR state of the `pr` stage, each release state of the gap and of the run. Whether a row is
 * work or wait is data, never here: `opts.machine.lead.stages` (the stage's kind, `byState` for `pr`) and `opts.pr.measure` (each PR state); a state of neither, and the time of a stage no state covers
 * (an unlinked issue's `pr` stage, a gap no stay of the app covers), is `unknown` in the state `none`. Each stage's rows add up to its ms, and `share` is one sharesOf over every row, so they add up to 1;
 * `wait`, `work` and `unknown` and `byMachine` are the sums of the rows' shares, so each adds up to 1 too (`byMachine.release` is null, not 0, when the pull requests or the releases were not read). An issue still waiting for a release is in the gap at its wait so far, up to the window's end (`open` counts them) and adds nothing to the run. The issue's Ready wait and work count every issue that entered the stage,
 * zeros included (a row's `items` and percentiles), and a row that totals 0 ms is left out. With `opts.unread` (`{pr, release}`) `open` is null: what is waiting is not known. Ranked by ms, then machine, stage and state. */
export function bottlenecks(issueEvents, prEvents, releaseEvents, links, win, opts = {}) {
  const rows = leadRows(issueEvents, prEvents, releaseEvents, links, win, { cohort: opts.cohort });
  if (!rows.length) return null;
  const kinds = (opts.machine ?? workflowJson()).lead.stages;
  const measure = (opts.pr ?? prMachine()).measure;
  const prKind = (state) => (measure.work.includes(state) ? "work" : measure.wait.includes(state) ? "wait" : "unknown");
  const stageKind = (stage) => (kinds[stage] === "work" || kinds[stage] === "wait" ? kinds[stage] : "unknown");
  const cells = new Map();
  const add = (machine, stage, state, kind, ms, unk, zero = false) => {
    // A state never entered is no sample; the issue's own stages are passed by every issue, so their zeros are.
    if (!(ms > 0) && !zero) return;
    const key = `${machine}|${stage}|${state}`;
    const c = cells.get(key) ?? { machine, stage, state, kind, ms: 0, unk: 0, xs: [] };
    c.ms += ms;
    c.unk += unk;
    c.xs.push(ms);
    cells.set(key, c);
  };
  // A stage split into states and the residual no state covers.
  const split = (machine, stage, states, total, kindOf) => {
    let covered = 0;
    for (const [state, c] of Object.entries(states)) {
      add(machine, stage, state, kindOf(state), c.ms, c.unk);
      covered += c.ms;
    }
    add(machine, stage, "none", "unknown", total - covered, 0);
  };
  for (const r of rows) {
    // A stage is a sample (a zero too) only for an issue that entered it.
    add("issue", "ready", "ready", stageKind("ready"), r.stages.ready, 0, r.entered.ready);
    add("issue", "work", "implementing", stageKind("work"), r.stages.work, 0, r.entered.work);
    split("pr", "pr", r.prStates, r.stages.pr, kinds.pr === "byState" ? prKind : () => stageKind("pr"));
    split("release", "gap", r.gapStates, r.stages.gap, () => stageKind("gap"));
    split("release", "run", r.runStates, r.stages.run, () => stageKind("run"));
  }
  const ranked = [...cells.values()].filter((c) => c.ms > 0).sort((a, b) => b.ms - a.ms || MACHINE_ORDER.indexOf(a.machine) - MACHINE_ORDER.indexOf(b.machine) || STAGE_ORDER.indexOf(a.stage) - STAGE_ORDER.indexOf(b.stage) || (a.state < b.state ? -1 : a.state > b.state ? 1 : 0));
  const shares = sharesOf(Object.fromEntries(ranked.map((c, i) => [i, c.ms])));
  const out = ranked.map((c, i) => ({
    machine: c.machine,
    stage: c.stage,
    state: c.state,
    kind: c.kind,
    ms: c.ms,
    share: shares[i],
    items: c.xs.length,
    p50: percentile(c.xs, 0.5),
    p85: percentile(c.xs, 0.85),
    unknownShare: round3(c.unk / c.ms),
  }));
  // Sums of thousandths, so each group adds up to exactly 1.
  const sum = (pick) => out.filter(pick).reduce((a, r) => a + Math.round(r.share * 1000), 0) / 1000;
  return {
    count: rows.length,
    open: opts.unread?.pr === true || opts.unread?.release === true ? null : rows.filter((r) => r.status === "notReleased").length,
    total: out.reduce((a, r) => a + r.ms, 0),
    wait: sum((r) => r.kind === "wait"),
    work: sum((r) => r.kind === "work"),
    unknown: sum((r) => r.kind === "unknown"),
    // The release machine's share rests on the pull requests (which apps) and the releases (their states): unread, it is null, not 0.
    byMachine: Object.fromEntries(MACHINE_ORDER.map((m) => [m, m === "release" && (opts.unread?.pr === true || opts.unread?.release === true) ? null : sum((r) => r.machine === m)])),
    rows: out,
  };
}

/** This window against the last, for four headline metrics: `cur` and `prev` are `{machines: {pr?, release?}, lead, prPartial?}` (`prPartial`: the list of pull requests or its read was partial or failed, so no `machines.pr` may carry the flag) (machineStats and leadStages of each window). A metric whose
 * sample is under `floor` in either window gets no delta (and one resting on pull requests, when either window's read of them was partial, says `partial data: not compared`) and says `too few to compare (5 vs 9, floor 7)` (FLOW-9); else `delta` is `cur - prev` and `say` reads `+0.4d` or `-6 pts`. */
export function compareWindows(cur, prev, floor = SAMPLE_FLOOR) {
  const dur = (delta, a, b) => {
    const big = Math.max(Math.abs(a), Math.abs(b)) >= DAY_MS;
    const x = (big ? delta / DAY_MS : delta / 3600000).toFixed(1);
    return `${Number(x) > 0 ? "+" : ""}${Number(x) === 0 ? "0.0" : x}${big ? "d" : "h"}`;
  };
  const pts = (delta) => {
    const r = Math.round(delta * 100) + 0;
    return `${r > 0 ? "+" : ""}${r} pts`;
  };
  const metrics = [
    ["readyToMerge", (w) => [w.lead?.toMerge?.p50, w.lead?.toMerge?.count ?? 0], dur],
    ["prToMerge", (w) => [w.machines?.pr?.toMerge?.p50, w.machines?.pr?.toMerge?.count ?? 0], dur],
    ["redShare", (w) => [w.machines?.pr?.red?.share, w.machines?.pr?.count ?? 0], (d) => pts(d)],
    ["releaseSuccess", (w) => [w.machines?.release?.success, (w.machines?.release?.outcomes?.released ?? 0) + (w.machines?.release?.outcomes?.failed ?? 0)], (d) => pts(d)],
  ];
  // `prPartial`: the list or the read of pull requests left some out. `machines.pr.partial` is that and, for the last window, the pull requests nobody asked for (so its figures are incomplete).
  // The lead rests on the pull requests only through the list: it is not compared when the list is partial or when issues have PRs that were not read.
  const listPartial = [cur, prev].some((w) => w?.prPartial === true);
  const unread = [cur, prev].some((w) => (w?.lead?.unread ?? 0) > 0);
  const unreadNow = unreadOf(cur);
  const machinePartial = listPartial || [cur, prev].some((w) => w?.machines?.pr?.partial === true);
  return metrics.map(([name, get, say]) => {
    const [c0, nc] = get(cur ?? {});
    const [p0, np] = get(prev ?? {});
    // A figure over no sample is none: the p50 of nothing is 0 in the stats, which is no figure to show or to subtract.
    const c = nc > 0 ? c0 : null;
    const p = np > 0 ? p0 : null;
    // A machine that was not read is not compared, whatever the counts say: not read, never "too few".
    if (name === "readyToMerge" ? unreadNow.board : name === "releaseSuccess" ? unreadNow.release : unreadNow.pr) return { name, cur: null, prev: null, n: [nc, np], delta: null, say: "not read: not compared" };
    const skip = name === "readyToMerge" ? listPartial || unread : name === "releaseSuccess" ? false : machinePartial;
    if (skip) return { name, cur: Number.isFinite(c) ? c : null, prev: Number.isFinite(p) ? p : null, n: [nc, np], delta: null, say: "partial data: not compared" };
    const ok = Number.isFinite(c) && Number.isFinite(p) && nc >= floor && np >= floor;
    return {
      name,
      cur: Number.isFinite(c) ? c : null,
      prev: Number.isFinite(p) ? p : null,
      n: [nc, np],
      delta: ok ? round3(c - p) : null,
      say: ok ? say(c - p, c, p) : `too few to compare (${nc} vs ${np}, floor ${floor})`,
    };
  });
}

/** Which sources a snapshot did not read, in one place for every surface (the verdict, the comparison, the terminal, the page): `snapshotOf` leaves a machine out when its source could not be read, so a machine
 * that is absent from `machines` was not read, and what rests on it is not empty, it is unknown. A lead means the board was read. `prPartial` is a pull request read that left some out (the list's limit, the budget).
 * A snapshot saved before the machines (no `machines`) says nothing is unread. */
export function unreadOf(s) {
  const m = s?.machines && typeof s.machines === "object" && !Array.isArray(s.machines) ? s.machines : null;
  return { board: !!m && !m.issue && !s.lead, pr: !!m && !m.pr, release: !!m && !m.release, prPartial: m?.pr?.partial === true };
}

/** Whether a snapshot's board was not read, so a missing lead is not an empty one. */
export const boardUnread = (s) => unreadOf(s).board;

/** A figure `{p50, p85, count}` over no sample has no value: null, never the 0 the stats keep for it (`key` is `p50` or `p85`). */
export const timeOf = (v, key = "p50") => (v && typeof v === "object" && v.count === 0 ? null : v?.[key]);

/** The one verdict line, from the snapshot alone (`flow` prints it and the page shows it, so they cannot differ; no time of day: the page adds `as of HH:MM BRT` from `at`):
 * `flow 7d: Ready→release p50 3.1d (9 of 12 released) · biggest wait: pr green 18% · vs last 7d: Ready→merge +0.4d` (`largest stage: pr 41%` when the snapshot has no `bottlenecks`). */
export function flowVerdict(s) {
  const n = (x) => (typeof x === "number" && Number.isFinite(x) ? x : null);
  const not = unreadOf(s);
  // With the pull requests or the releases not read, an issue is tied to no release (it is tied through its pull request): "N of M released" is unknown, and so is the Ready to release it would lead with.
  const unread = not.pr ? 0 : n(s.lead?.unread) ?? 0;
  const d = (ms) => (n(ms) === null ? "n/a" : `${(ms / DAY_MS).toFixed(1)}d`);
  const lead = s.lead;
  const parts = [];
  if (!lead || !n(lead.count)) parts.push(boardUnread(s) ? "the board was not read: no lead time" : "nothing reached Merged, Live or Done");
  else {
    // The release form once any issue is released or waiting for a release (`open`): a wait so far is a lower bound, `≥`. A snapshot saved before `open` has only the released.
    const waiting = n(lead.toRelease?.open) ?? 0;
    parts.push((n(lead.released) || waiting) && !not.pr && !not.release ? `Ready→release p50 ${waiting ? "≥ " : ""}${d(lead.toRelease?.p50)} (${n(lead.released) ?? 0} of ${lead.count} released)` : `Ready→merge p50 ${d(lead.toMerge?.p50)} (${lead.count})`);
    if (Array.isArray(s.bottlenecks?.rows)) {
      // Ranked by ms, so the first wait is the biggest.
      const wait = s.bottlenecks.rows.find((r) => r?.kind === "wait" && n(r.share) !== null);
      if (wait && Math.round(wait.share * 100) > 0) parts.push(`biggest wait: ${wait.machine} ${wait.state} ${Math.round(wait.share * 100)}%`);
    } else {
      // A snapshot saved before the bottleneck ranking keeps the old part.
      const stages = Object.entries(lead.stages ?? {}).filter(([, v]) => n(v?.share) !== null);
      const top = stages.reduce((a, b) => (b[1].share > a[1].share ? b : a), ["", { share: 0 }]);
      if (top[1].share > 0) parts.push(`largest stage: ${top[0]} ${Math.round(top[1].share * 100)}%`);
    }
    const vs = (s.compare ?? []).find((c) => c?.name === "readyToMerge");
    if (vs) parts.push(`vs last ${s.window}d: Ready→merge ${vs.say}`);
  }
  const un = Array.isArray(s.unavailable) ? s.unavailable.length : 0;
  // Partial: sources that could not be read, and pull requests that were left out (a budget, a limit) so that issues' lead rests on guesses: `lead.unread` counts those issues, `machines.pr.partial` is the read's own word.
  const why = [
    ...(unread ? [`${unread} ${unread === 1 ? "issue" : "issues"} with pull requests not read`] : []),
    ...(!unread && not.prPartial ? ["pull requests not all read"] : []),
    ...(not.pr ? ["pull requests not read"] : []),
    ...(not.release ? ["releases not read"] : []),
    ...(un ? [`${un} ${un === 1 ? "source" : "sources"} unavailable`] : []),
  ];
  const partial = why.length ? ` (partial: ${why.join(", ")})` : "";
  return `flow ${s.window}d: ${parts.join(" · ")}${partial}`;
}

/** What `flow --dora` keeps of a saved `tools/metrics/dashboard.ts --json-out` file: its `now`, and for each app (a plain name) only its lead time, lead time to production (hours) and deploys a week, and
 * only those that are finite numbers. Its `notes` hold free text and are never read. null when there is no `now` that is a time. */
export function doraOf(dashboard) {
  const at = Date.parse(dashboard?.now ?? "");
  if (!Number.isFinite(at)) return null;
  const apps = {};
  for (const r of Array.isArray(dashboard.rows) ? dashboard.rows : []) {
    if (typeof r?.app !== "string" || !/^[a-z0-9-]+$/.test(r.app)) continue;
    const v = r.values ?? {};
    const out = {};
    for (const [from, to] of [["leadTime", "leadTimeH"], ["leadTimeToProduction", "leadTimeToProductionH"], ["deployFrequency", "deployPerWeek"]]) if (typeof v[from] === "number" && Number.isFinite(v[from])) out[to] = v[from];
    if (Object.keys(out).length) apps[r.app] = out;
  }
  return { at: new Date(at).toISOString(), apps };
}

/** The lines `flow` prints: the summary (`flow 7d: lead p50 2.1d p85 5.0d · throughput 3.4/day · efficiency 31% ·
 * biggest wait: merged (38%)`), then a line for each role (work or wait) with its percentiles and its share of
 * the counted time. The lead is of the issues that are Done; those still Merged or Live have their own figure,
 * `lead to merged p50 .. p85 .. (n not done)`, and an efficiency with no time to measure reads `n/a`.
 * `stats` as flowStats answers. */
export function flowLines(stats, days, measure = measureOf()) {
  const d = (ms) => `${(ms / DAY_MS).toFixed(1)}d`;
  const pct = (x) => `${Math.round(x * 100)}%`;
  if (!stats.count) return [`flow ${days}d: nothing reached Merged, Live or Done`];
  const lead = stats.lead ? `lead p50 ${d(stats.lead.p50)} p85 ${d(stats.lead.p85)}` : "lead n/a (none Done)";
  const merged = stats.leadToMerged ? ` · lead to merged p50 ${d(stats.leadToMerged.p50)} p85 ${d(stats.leadToMerged.p85)} (${stats.leadToMerged.count} not done)` : "";
  const head = `flow ${days}d: ${lead}${merged} · throughput ${stats.perDay}/day · efficiency ${stats.efficiency === null ? "n/a" : pct(stats.efficiency)}${stats.biggestWait ? ` · biggest wait: ${stats.biggestWait.role} (${pct(stats.biggestWait.share)})` : ""}`;
  const kind = (r) => (measure.work.includes(r) ? "work" : "wait");
  return [head, ...Object.entries(stats.roles).map(([r, v]) => `  ${r} (${kind(r)}): p50 ${d(v.p50)} p85 ${d(v.p85)}, ${pct(v.share)} of time`)];
}

/** How long an issue has held its state, as the short age a status line shows: "2d" from a day, else "5h". */
export function ageOf(since, now) {
  const ms = new Date(now).getTime() - Date.parse(since ?? "");
  if (!Number.isFinite(ms) || ms < 0) return "0h";
  return ms >= 86400000 ? `${Math.floor(ms / 86400000)}d` : `${Math.floor(ms / 3600000)}h`;
}

/** Why an issue holding a slot (Implementing or Review) is stuck, or null when it is not (2026-11-14: the
 * board said 5 of 6 slots busy for two days with every session ended). `facts`: `{key, state, since}`
 * (`state` the repository's name, `since` an ISO time the issue last changed), `pr` (its linked open pull
 * request, `{ci: "pass"|"fail"|"pending", auto: boolean}`, or null) and `commit` (the newest commit on a
 * branch naming its key, an ISO time, or null). With no open pull request it is stuck when it changed
 * `hours` ago or more and no commit is that recent; with one, when its ci failed or its auto-merge is not
 * armed. `{key, state, age, why}`. */
export function stuckOf(facts, now, hours = 6) {
  const { key, state, since, pr, commit } = facts;
  const quiet = (at) => !Number.isFinite(Date.parse(at ?? "")) || new Date(now).getTime() - Date.parse(at) >= hours * 3600000;
  const age = ageOf(since, now);
  let why = null;
  if (!pr) {
    if (quiet(since) && quiet(commit)) why = `no PR, ${commit ? `last commit ${ageOf(commit, now)} ago` : "no commits"}`;
  } else if (pr.ci === "fail") why = `PR ci failed`;
  else if (!pr.auto) why = `PR auto-merge not armed`;
  return why ? { key, state, age, why } : null;
}

/** The pull requests nobody is driving (the owner, 2026-11-22: PR 1647 sat two hours red with no session). `prs`:
 * open pull requests as `{repo, number, isDraft, commits: [{committedDate}], comments: [{createdAt}],
 * reviews: [{submittedAt}], checks: [{name, conclusion, completedAt, startedAt?, status?, workflowName?}]}` (gh's
 * `statusCheckRollup`, its `status` and `conclusion` upper case). A draft is never listed. One is forgotten when (a) nothing
 * happened on it in `hours` (a commit, a comment, a review or a check completing), or (b) a check failed and no commit came
 * after the failure. A check is judged by its newest run on the head (PRONTO-4446, 2026-12-21: the no-automerge hold runs of
 * `ci` failed and a later run passed, and #2787 and four more were listed red): the rollup holds every run, so runs are
 * grouped by workflow and name and the one that started last stands for the check (a run not done yet, queued, waiting or going, stands over any that is); a run not done is pending, never red.
 * `[{repo, number, age, why}]`, `age` since its last activity; `why` is `idle 2h`, `red: review (security) 2h, no push since`,
 * or both joined by `; `, then `pending: ci, gate` for the checks whose newest run is still going. A cancelled or skipped
 * check is no failure. */
export function forgottenPrs(prs, now, hours = 1) {
  const t = (at) => Date.parse(at ?? "");
  const at = (list, field) => list.map((x) => t(x[field])).filter(Number.isFinite);
  const late = ["FAILURE", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED"];
  const out = [];
  for (const p of prs) {
    if (p.isDraft) continue;
    const checks = p.checks ?? [];
    const commits = at(p.commits ?? [], "committedDate");
    const last = Math.max(...commits, ...at(p.comments ?? [], "createdAt"), ...at(p.reviews ?? [], "submittedAt"), ...at(checks, "completedAt"));
    const pushed = Math.max(...commits);
    const whys = [];
    const since = Number.isFinite(last) ? new Date(last).toISOString() : null;
    if (!since || new Date(now).getTime() - last >= hours * 3600000) whys.push(`idle ${since ? ageOf(since, now) : "?"}`);
    // A check's newest run: one not done yet (queued, waiting, going) beats any that is, then the one that started last.
    const running = (c) => (c.status ? c.status !== "COMPLETED" : false) || ["", "PENDING", "EXPECTED", undefined, null].includes(c.conclusion);
    const ranAt = (c) => ghTime(c.startedAt) || ghTime(c.completedAt);
    const newest = new Map();
    for (const c of checks) {
      const key = `${c.workflowName ?? ""}\n${c.name}`;
      const was = newest.get(key);
      if (!was || (running(c) !== running(was) ? running(c) : !(ranAt(c) < ranAt(was)))) newest.set(key, c);
    }
    const current = [...newest.values()];
    const red = current.filter((c) => late.includes(c.conclusion) && Number.isFinite(t(c.completedAt)) && !(t(c.completedAt) < pushed));
    if (red.length) {
      const first = red.reduce((a, c) => (t(c.completedAt) < t(a.completedAt) ? c : a));
      whys.push(`red: ${red.map((c) => c.name).join(", ")} ${ageOf(first.completedAt, now)}, no push since`);
    }
    const going = [...new Set(current.filter(running).map((c) => c.name))];
    if (whys.length && going.length) whys.push(`pending: ${going.join(", ")}`);
    if (whys.length) out.push({ repo: p.repo, number: p.number, age: since ? ageOf(since, now) : "?", why: whys.join("; ") });
  }
  return out;
}

/** The line `status` and `prs` print: `forgotten PRs: repo#n (age) why | ...`, or `forgotten PRs: none`. */
export function forgottenLine(list) {
  return `forgotten PRs: ${list.length ? list.map((f) => `${f.repo}#${f.number} (${f.age}) ${f.why}`).join(" | ") : "none"}`;
}

/** The flags merged to main and not on for everyone in production (the owner, 2026-11-22: "A watcher for pending
 * flags"). `apps`: `[{app, flags: {name: {default, note?}}, live: {name: value}, added: {name: ISO time | null},
 * cases: {name: boolean|null}}]` (null: could not be read): each app's flags as main says them, the value OFREP answers for each (absent or null:
 * it answers none, as a flag that is not `client` does), when the commit that added each landed, and whether a
 * scenario or unit case names it. A flag is pending when its `default` is false and it is not live true. `held`:
 * `[{app, flag}]` the owner is holding (devFlow.flagsHeld), never listed. `[{app, flag, age, note, cases}]`,
 * oldest added first (a flag no commit dates last, ties by app, then flag); `age` since it was added (`?` when no commit says), `note` its first line. */
export function pendingFlags(apps, held, now) {
  const out = [];
  for (const a of apps) {
    for (const flag of Object.keys(a.flags).sort()) {
      const f = a.flags[flag];
      if (f.default !== false || a.live[flag] === true) continue;
      if (held.some((h) => h.app === a.app && h.flag === flag)) continue;
      const since = a.added[flag] ?? null;
      out.push({ at: Date.parse(since ?? ""), app: a.app, flag, age: since ? ageOf(since, now) : "?", note: String(f.note ?? "").trim().split("\n")[0].trim(), cases: a.cases[flag] === null ? null : a.cases[flag] === true });
    }
  }
  // Oldest first (the owner, 2026-11-15: flags FIFO); a flag no commit dates comes last; ties by app, then flag.
  const t = (f) => (Number.isFinite(f.at) ? f.at : Infinity);
  const by = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
  return out.sort((a, b) => (t(a) === t(b) ? 0 : t(a) < t(b) ? -1 : 1) || by(a.app, b.app) || by(a.flag, b.flag)).map(({ at: _, ...f }) => f);
}

/** The flags live true while main's spec says `default: false`: flipped, never recorded (`apps` as pendingFlags reads
 * them; held flags too, a hold is no excuse for a record that is wrong). Live keys that are no flag of the spec
 * (pronto-armies' rows) are never read. `[{app, flag}]`. */
export function driftFlags(apps) {
  const out = [];
  for (const a of apps) {
    for (const flag of Object.keys(a.flags).sort()) if (a.flags[flag].default === false && a.live[flag] === true) out.push({ app: a.app, flag });
  }
  return out;
}

/** The pending flags (or, with `kind` "drift", the drifts) a report has not made: those whose `kind:app/flag` is not among `seen`. A flag that was
 * pending and is now drift is a new report. */
export function newPending(list, seen, kind = "pending") {
  return list.filter((f) => !seen.includes(`${kind}:${f.app}/${f.flag}`));
}

/** The lines for apps whose flags could not be read, one each: `pending flags: <app> unavailable (<reason>)`. */
export function unavailableLines(list) {
  return list.map((u) => `pending flags: ${u.app} unavailable (${u.reason})`);
}

/** The line `status` and `flags` print: `pending flags: app/flag (age, cases: yes|no|?) | ...`, or `pending flags: none`
 * (`none new` for a report of the new ones alone, so it never reads as no flag pending), then, when `drift` has any,
 * `; drift: app/flag live=true spec=false | ...`. */
export function pendingLine(list, fresh = false, drift = []) {
  const d = drift.length ? `; drift: ${drift.map((f) => `${f.app}/${f.flag} live=true spec=false`).join(" | ")}` : "";
  return `pending flags: ${list.length ? list.map((f) => `${f.app}/${f.flag} (${f.age}, cases: ${f.cases === null ? "?" : f.cases ? "yes" : "no"})`).join(" | ") : fresh ? "none new" : "none"}${d}`;
}

/** The line status prints for a stuck issue. */
export function stuckLine(s) {
  return `stuck: ${s.key} ${s.state} ${s.age}, ${s.why}`;
}

// --- The suggestion inbox (PRONTO-544). A suggestion's text is a stranger's: it reaches output
// only through excerptOf, and never reaches a PRONTO issue. ---

const NAMED = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " " };

/** A suggestion's description (HTML) as one line of inert text, `{text, cut}`: the input cut to 8000
 * characters first (the tag pattern is quadratic), tags dropped, entities decoded once (so `&amp;lt;`
 * stays text), terminal escapes (an OSC read to 256 characters at most) and control, format,
 * separator, private and surrogate characters turned to spaces, blank fillers, combining marks and
 * variation selectors removed, whitespace collapsed, mentions, addresses and runs of 8 or more digits
 * masked (`[email]`, `[number]`), the first `max` characters kept, links and bare domains defanged,
 * each markdown character (and the curly quotes and `&`) backslash-escaped, and the result capped at
 * twice `max` (400 by default) without splitting an escape. `cut` says any cap took something. */
export function excerptOf(html, max = 200) {
  const raw = String(html ?? "");
  let s = raw.slice(0, 8000).replace(/<[^>]*>/g, " ");
  s = s.replace(/&(#x[0-9a-f]+|#[0-9]+|amp|lt|gt|quot|apos|nbsp);/gi, (_m, e) => {
    if (e[0] !== "#") return NAMED[e.toLowerCase()];
    const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
    return Number.isInteger(n) && n > 0 && n <= 0x10ffff ? String.fromCodePoint(n) : " ";
  });
  // deno-lint-ignore no-control-regex
  s = s.replace(/\x1b\][^\x07\x1b]{0,256}(?:\x07|\x1b\\)?/g, " ").replace(/\x1b\[[0-?]*[ -/]*[@-~]/g, " ");
  s = s.replace(/[\u115f\u1160\u2800\u3164\uffa0\p{Mn}\p{Me}\ufe00-\ufe0f\u{e0100}-\u{e01ef}]/gu, "");
  s = s.replace(/[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Co}\p{Cs}]/gu, " ").replace(/\s+/g, " ").trim();
  s = s.replace(/@/g, "(at)").replace(/\S+\(at\)\S+/g, "[email]").replace(/\d(?:[ .-]?\d){7,}/g, "[number]");
  const chars = [...s];
  let cut = raw.length > 8000 || chars.length > max;
  s = chars.slice(0, max).join("").trimEnd();
  s = s.replace(/:\/\//g, "[:]//").replace(/www\./gi, "www[.]").replace(/(?<=\w)\.(?=\w)/g, "[.]");
  s = s.replace(/[\\"`*_~[\]<>#|\u201c\u201d\uff02&]/g, (c) => `\\${c}`);
  const room = max * 2;
  if (s.length > room) {
    let out = "";
    for (const u of s.match(/\\[\s\S]|[\s\S]/gu) ?? []) {
      if (out.length + u.length > room) break;
      out += u;
    }
    s = out.trimEnd();
    cut = true;
  }
  return { text: s, cut };
}

/** Who filed an inbox item, from its title `<app>: <submitter type>` (the filer's contract,
 * dev-flow.md): `{app, submitter}`, both "unknown" when the title does not match or the app is not
 * one of `from`. The raw title is never returned. */
export function submitterOf(title, from) {
  const m = /^([a-z0-9][a-z0-9-]{0,39}): ([a-z][a-z0-9-]{0,23})$/.exec(String(title ?? ""));
  return m && (from ?? []).includes(m[1]) ? { app: m[1], submitter: m[2] } : { app: "unknown", submitter: "unknown" };
}

/** Whether a suggestion made at `createdAt` is older than `days` days at `now` (both injected):
 * exactly `days` is not, a moment past it is. A missing or unreadable time is never stale. */
export function staleOf(createdAt, now, days = 14) {
  const t = Date.parse(createdAt ?? "");
  const n = now instanceof Date ? now.getTime() : Date.parse(now ?? "");
  return Number.isFinite(t) && Number.isFinite(n) && n - t > days * DAY;
}

/** The title of the issue an approved suggestion is filed as: the filed marker `approve` looks up. */
export function suggestionTitle(app, key) {
  return `${app} suggestion ${key}, approved by the owner`;
}

/** The inbox key and app a filed issue's title names, `{app, key}`, or null for another issue. */
export function suggestionOf(title, project) {
  const m = /^([a-z0-9][a-z0-9-]{0,39}) suggestion ([A-Z]{2,12}-[1-9][0-9]*), approved by the owner$/.exec(String(title ?? ""));
  return m && m[2].startsWith(`${project}-`) ? { app: m[1], key: m[2] } : null;
}

// The alerts watch (PRONTO-2182): Cloud Monitoring's incidents say which alert policy is down, flapping or left open,
// and each of those is a bug in the alert or in what it watches, filed on the board once (devflow/alerts.ts).

const DAY_MS = 24 * 3600000;
const ALERT_CLASSES = ["outage", "flapping", "stale"];
const EVENT_MS = 5 * 60000;

/** The board app an alert policy belongs to: its `app` label, else its `owner` label, each through the flow's `apps`
 * (alerts.apps); null when neither is mapped. */
export function alertApp(labels, apps = {}) {
  for (const k of ["app", "owner"]) {
    const v = labels?.[k];
    if (typeof v === "string" && Object.hasOwn(apps, v)) return apps[v];
  }
  return null;
}

/** What each alert policy is doing, from its incidents: `incidents` are `{policy, display, labels, state, openTime,
 * closeTime}` (the policy's resource name, which holds its project, its display name, its user labels, `OPEN` or
 * `CLOSED`, ISO times), the read of the last 48 hours and what is open now. `rules`: `{flapOpens, flapCloseMin,
 * staleHours, apps, ignore}`. One row a policy, in the order the policies first appear (a policy whose `app` or `owner`
 * label is in `rules.ignore`, default none, has no row): `{policy, display, app, class, opens, openSince}`. The class,
 * first that holds: `stale` (an incident open longer than `staleHours`), `outage` (an incident open now), `flapping`
 * (more than `flapOpens` events in the last 24 hours, or at least 2 incidents that closed within `flapCloseMin` minutes
 * of opening), else `ok`. An outage comes before flapping, so a policy that is down now is never filed as a flapping one
 * (and its flapping issue never hides the outage: an issue is matched by class). Incidents of one policy opened within
 * 5 minutes of each other are one event (several resources failing together). `opens` is the events in the last 24
 * hours; `openSince` the oldest open incident's open time, else the first open in the read, null when none is dated.
 * `app` is the board app (alertApp), null when its labels map to none. */
export function alertClass(incidents, now, rules) {
  const t = (at) => Date.parse(at ?? "");
  const at = new Date(now).getTime();
  const ignored = (labels) => ["app", "owner"].some((k) => (rules.ignore ?? []).includes(labels?.[k]));
  const by = new Map();
  for (const i of incidents) {
    if (ignored(i.labels)) continue;
    if (!by.has(i.policy)) by.set(i.policy, []);
    by.get(i.policy).push(i);
  }
  const rows = [];
  for (const [policy, list] of by) {
    const open = list.filter((i) => i.state === "OPEN");
    const opens = list.map((i) => t(i.openTime)).filter((n) => Number.isFinite(n)).sort((a, b) => a - b);
    const events = opens.filter((n, k) => n >= at - DAY_MS && (k === 0 || n - opens[k - 1] > EVENT_MS)).length;
    const quick = list.filter((i) => Number.isFinite(t(i.closeTime)) && Number.isFinite(t(i.openTime)) && t(i.closeTime) - t(i.openTime) <= rules.flapCloseMin * 60000).length;
    const openAges = open.map((i) => t(i.openTime)).filter((n) => Number.isFinite(n));
    const oldest = openAges.length ? Math.min(...openAges) : null;
    let cls = "ok";
    if (oldest !== null && at - oldest > rules.staleHours * 3600000) cls = "stale";
    else if (open.length) cls = "outage";
    else if (events > rules.flapOpens || quick >= 2) cls = "flapping";
    const since = oldest ?? (opens.length ? opens[0] : null);
    const first = list[0];
    rows.push({ policy, display: first.display, app: alertApp(first.labels, rules.apps), class: cls, opens: events, openSince: since === null ? null : new Date(since).toISOString() });
  }
  return rows;
}

/** The project a policy's resource name (`projects/<p>/alertPolicies/<id>`) is in, null when it names none. */
export const alertProject = (policy) => /^projects\/([^/]+)\//.exec(String(policy))?.[1] ?? null;

/** The title of the issue for an alert: `Alert <class>: <display name> (<project>)`, the project last so that the same
 * display name in two projects is two issues (none when `project` is null). */
/** @param {string} cls @param {string} display @param {string | null} [project] */
export function alertTitle(cls, display, project = null) {
  return `Alert ${cls}: ${display}${project ? ` (${project})` : ""}`;
}

/** The class, policy display name and project an issue title names (alertTitle), null when it is no alert's; the project is null when the title has none. */
export function alertOf(title) {
  const m = new RegExp(`^Alert (${ALERT_CLASSES.join("|")}): (.+?)(?: \\(([a-z][a-z0-9-]*)\\))?$`).exec(String(title ?? ""));
  return m ? { class: m[1], display: m[2], project: m[3] ?? null } : null;
}

/** The issue among `issues` (`{name}`) that is about this row: the same class, display name and project (a title with no project matches any). */
export function alertIssueOf(issues, row) {
  const project = alertProject(row.policy);
  return issues.find((i) => {
    const a = alertOf(i.name);
    return a && a.class === row.class && a.display === row.display && (a.project === null || a.project === project);
  });
}

/** The rows to file: not `ok`, no open board issue already about the policy in that class (alertIssueOf: an issue of
 * another class, say a flapping one, never hides an outage; `issues` are the open ones), and `class:policy` not among
 * `seen` (filed before, whatever became of the issue; a policy's resource name holds its project). */
export function alertFilings(rows, issues, seen = []) {
  return rows.filter((r) => r.class !== "ok" && !alertIssueOf(issues, r) && !seen.includes(`${r.class}:${r.policy}`));
}

/** The source file of an alert policy: the `cue` of the `sources` entry (`{prefix, cue}`) whose prefix its display
 * name starts with, the longest one; null when none does (an entry with prefix "" matches every name). */
export function alertSource(display, sources) {
  let best = null;
  for (const s of sources ?? []) if (String(display).startsWith(s.prefix) && (best === null || s.prefix.length > best.prefix.length)) best = s;
  return best ? best.cue : null;
}

// The PR machine (devflow/workflow_pr.cue, exported to workflow_pr.json): a pull request's state is the first
// state whose guard holds on its facts. No rule is here, only the reading of the machine's data.

/** The whole workflow (devflow/workflow*.cue exported to workflow.json: `cue export ./devflow -e workflow --out json`),
 * which render.js turns into AGENTS.md's section and the quote check reads. */
export function workflowJson() {
  return workflowJsonData;
}

/** The machine as exported from workflow_pr.cue; tests/unit/devflow_workflow.cue holds it equal to the export. */
export function prMachine() {
  return prMachineJson;
}

/** Whether a guard `{eq, ne, min}` (each a map of fact to value) holds on `facts`. */
function guardHolds(g, facts) {
  return Object.entries(g.eq ?? {}).every(([k, v]) => facts[k] === v) &&
    Object.entries(g.ne ?? {}).every(([k, v]) => facts[k] !== v) &&
    Object.entries(g.min ?? {}).every(([k, v]) => facts[k] >= v);
}
const anyHolds = (when, facts) => when === undefined || when.some((g) => guardHolds(g, facts));

/** The facts of `g` that hold it, in the order #Derive of workflow_pr.cue names them: those of `eq`, then `ne`, then `min`. */
const guardFacts = (g) => [...Object.keys(g.eq ?? {}), ...Object.keys(g.ne ?? {}), ...Object.keys(g.min ?? {})];

/** The state of a pull request: `{state, says, src, actor, guard, steps, before, blockedBy}`: the first state of
 * `machine` whose `when` holds on `facts`, `guard` the index of the guard of that `when` that held first, `actor`
 * whose move it is (that of the first of its steps that holds, a step with none taking the state's; no step: the state's), the names of its steps that
 * hold, what a merge still misses (`[{name, says}]`) and, for each of those, `blockedBy[name]`: the facts of its
 * first guard that holds. */
export function prState(machine, facts) {
  const s = machine.states.find((x) => anyHolds(x.when, facts));
  const before = machine.before.filter((b) => anyHolds(b.when, facts));
  const steps = s.steps.filter((st) => anyHolds(st.when, facts));
  return {
    state: s.name,
    says: s.says,
    src: s.src,
    actor: steps[0]?.actor ?? s.actor,
    guard: s.when.findIndex((g) => guardHolds(g, facts)),
    steps: steps.map((st) => st.name),
    before: before.map((b) => ({ name: b.name, says: b.says })),
    blockedBy: Object.fromEntries(before.map((b) => [b.name, guardFacts(b.when.find((g) => guardHolds(g, facts)))])),
  };
}

/** #ReleaseIn (defaults applied as in workflow_release.cue) -> #ReleaseFacts: the flat facts the release machine's top state is decided on.
 * `running`; `phase` the phase of this app's run (release-active's line, only when it is this app's), else ""; `unhandled` the last
 * run's outcome (released or failed) while the loop has not handled it, else ""; `paused`; `due` a run is due (no run yet, a forced
 * run, main moved past a failed commit by a change that concerns it, or the gap elapsed). Derives facts only: the rules are the
 * machine's `top`. */
export function releaseFactsOf(input) {
  const gapMin = input.gapMin ?? workflowJson().release.gapMin;
  const last = input.lastRun ?? null;
  const lastEnd = input.lastEnd ?? null;
  const due = lastEnd === null || input.forceNow === true || (input.mainMovedConcerning === true && last?.outcome === "failed") || input.now >= lastEnd + gapMin * 60000;
  const active = input.active ?? null;
  return {
    running: input.running === true,
    phase: active !== null && active.app === input.app ? active.phase : "",
    unhandled: input.unhandled === true && (last?.outcome === "released" || last?.outcome === "failed") ? last.outcome : "",
    paused: input.paused === true,
    due,
  };
}

/** The facts the release flags and the driver are decided on (#ReleaseFlagFacts): `top` the top state, `noVerdict` the last run's cause is one the
 * bisect never judges (`machine.bisect.noVerdictCauses`), `leaseFresh` the lead's lease was touched strictly less than `machine.driverLeaseMin`
 * minutes ago. Derives facts only: who drives and what is set going are the machine's `drivers` and `flags`. */
export function flagFactsOf(input, top, machine = workflowJson().release) {
  const last = input.lastRun ?? null;
  const touched = input.driverTouched ?? null;
  return {
    top,
    noVerdict: last !== null && machine.bisect.noVerdictCauses.includes(last.cause ?? ""),
    leaseFresh: touched !== null && input.now - touched < machine.driverLeaseMin * 60000,
  };
}

/** `{state, guard, facts, driver, bisects, fixFirst, record}` of the release machine for `input` (#ReleaseIn): the first row of `machine.top`
 * (workflow.json's `release`) whose `when` holds on `releaseFactsOf(input)`, `guard` the index of the guard of that row that held first; `driver`
 * the first row of `machine.drivers` that holds on `flagFactsOf`, and each flag true when some guard of its table in `machine.flags` holds. */
export function releaseState(input, machine = workflowJson().release) {
  const facts = releaseFactsOf({ ...input, gapMin: input.gapMin ?? machine.gapMin });
  const row = machine.top.find((r) => anyHolds(r.when, facts));
  const flagFacts = flagFactsOf(input, row.name, machine);
  const flag = (table) => table.some((g) => guardHolds(g, flagFacts));
  return {
    state: row.name,
    guard: row.when.findIndex((g) => guardHolds(g, facts)),
    facts,
    driver: machine.drivers.find((r) => anyHolds(r.when, flagFacts)).name,
    bisects: flag(machine.flags.bisects),
    fixFirst: flag(machine.flags.fixFirst),
    record: flag(machine.flags.record),
  };
}

/** A guard as a line: `ci=pending, gate!=failure, round>=3`, `{}` (holds on any facts) as `always`. */
export function guardText(g) {
  const parts = [
    ...Object.entries(g?.eq ?? {}).map(([k, v]) => `${k}=${v}`),
    ...Object.entries(g?.ne ?? {}).map(([k, v]) => `${k}!=${v}`),
    ...Object.entries(g?.min ?? {}).map(([k, v]) => `${k}>=${v}`),
  ];
  return parts.length ? parts.join(", ") : "always";
}

/** Whether the automerge sweep holds a pull request by policy, so its native auto-merge is expected unarmed: the no-automerge
 * label, or a `gate-changed` or `fork` marker for its head (first 8 hex digits) in a comment of github-actions[bot] or the
 * repository's owner (`repo` is `owner/name`; a stranger's marker counts for nothing). `view`: `gh pr view --json
 * labels,headRefOid,comments` (a comment is `{body, author: {login}}`). */
export function heldByPolicy(view, repo) {
  if ((view.labels ?? []).some((l) => l.name === "no-automerge")) return true;
  const h8 = String(view.headRefOid ?? "").slice(0, 8);
  const owner = String(repo ?? "").split("/")[0].toLowerCase();
  // gh pr view (GraphQL) names the bot `github-actions`; REST (prs.ts) names it `github-actions[bot]`.
  return h8.length === 8 && (view.comments ?? []).some((c) => [BOT, "github-actions", owner].includes(String(c.author?.login ?? "").toLowerCase()) && heldMarkers(h8).some((m) => String(c.body ?? "").includes(m)));
}

/** A pull request's checks as status reads them (board.ts openPr): `fail` when any check run ended in failure, a timeout, a
 * cancellation, a failed start or an action it needs; else `pending` when any has not completed; else `pass`.
 * `rollup` is gh's `statusCheckRollup`. */
export function rollupCi(rollup) {
  const cs = rollup ?? [];
  if (cs.some((c) => ["FAILURE", "TIMED_OUT", "CANCELLED", "STARTUP_FAILURE", "ACTION_REQUIRED"].includes(c.conclusion ?? ""))) return "fail";
  return cs.some((c) => c.status !== "COMPLETED") ? "pending" : "pass";
}

/** When a pull request entered its current state, as near as the data says: `{at, by}`, `at` an ISO time or null (unknown),
 * `by` what dates it: `marker` (the first held comment of this head), `check` (green: the later of ci's and the gate's
 * pass; red or a Codex fix: the first failed check since the push) or `push` (the head's commit, the state's start at the
 * earliest). A conflict and a label carry no time of their own: unknown. `view` is `gh pr view --json commits,
 * statusCheckRollup`, `comments` the pull request's comments (`{body, author: {login}, createdAt}`), `state` its PR-machine
 * state, `head` the head's 8 hex digits and `names` the flow's `prs.checks` (`{ci, gate}`). */
export function prSince(view, comments, state, head, repo = "", names = {}) {
  const time = (x) => {
    const t = Date.parse(x ?? "");
    return t > Date.UTC(2000, 0, 1) ? t : 0;
  };
  const iso = (t) => new Date(t).toISOString();
  if (state === "conflict" || state === "labelled") return { at: null, by: null };
  const commits = view.commits ?? [];
  const push = time(commits.at(-1)?.committedDate);
  const checks = (view.statusCheckRollup ?? []).map((c) => ({ name: c.name ?? c.context, conclusion: c.conclusion ?? c.state, at: time(c.completedAt) }));
  const after = (t) => (t >= push ? t : 0);
  const owner = String(repo).split("/")[0].toLowerCase();
  const first = (ts) => Math.min(...ts.filter(Boolean));
  if (state === "held") {
    const marks = (comments ?? []).filter((c) => [BOT, owner].includes(String(c.author?.login ?? "").toLowerCase()) && heldMarkers(head).some((m) => String(c.body ?? "").includes(m)));
    const at = first(marks.map((c) => time(c.createdAt)));
    if (Number.isFinite(at)) return { at: iso(at), by: "marker" };
  }
  if (state === "green" || state === "automerge-stuck") {
    const gates = [names.ci ?? "ci", names.gate ?? "gate"];
    const at = Math.max(0, ...gates.map((n) => Math.max(0, ...checks.filter((c) => c.name === n && PASS.includes(c.conclusion)).map((c) => after(c.at)))));
    if (at) return { at: iso(at), by: "check" };
  }
  if (state === "red" || state.startsWith("codex-")) {
    const at = first(checks.filter((c) => c.conclusion && !PASS.includes(c.conclusion) && !["CANCELLED", "STALE"].includes(c.conclusion)).map((c) => after(c.at)));
    if (Number.isFinite(at)) return { at: iso(at), by: "check" };
  }
  return push ? { at: iso(push), by: "push" } : { at: null, by: null };
}

const PASS = ["SUCCESS", "NEUTRAL", "SKIPPED"];
const TRUSTED = ["OWNER", "MEMBER", "COLLABORATOR"];
const BOT = "github-actions[bot]";

/** The comment markers `prFactsOf` reads, as the patterns it uses (replay.js marksOf keeps exactly the lines these match, so what a
 * replay reads of a comment is what this reads of it). A global pattern is for `matchAll`, which copies it. */
export const CODEX_STATE_RE = /<!-- codex-state:[^>]*?round=(\d+)[^>]*-->/g;
/** The head a `codex-state` marker names (`head=<sha>`): one Codex review of that head. */
export const CODEX_HEAD_RE = /<!-- codex-state:[^>]*?\bhead=([0-9a-f]{7,40})\b[^>]*-->/g;
/** The owner's, a member's or a collaborator's record that an Opus pass with pronto's Codex prompts passed a head before the pull request was marked ready. */
export const CODEX_PRE_RE = /<!-- codex-pre: ([0-9a-f]{40}) practices=(\S+) security=(\S+) -->/g;
export const CODEX_REVIEW_RE = /^<!-- codex-review: (\S+) -->/gm;
/** A Codex review's finding line at P2, and the `file:line` it names in backticks. */
export const P2_ITEM_RE = /^\s*(?:[-*]|\d+\.)\s*[*_`[(]*P2\b/;
export const P2_LOC_RE = /`([^`\s]+:\d+)`/;
/** The reply that files a P2: `p2: <KEY> <reviewer>: <file>:<line>`. */
export const P2_REPLY_RE = /^\s*p2: ([A-Z]+-\d+) (\S+): (\S+:\d+)\s*$/i;
export const OPUS_RE = /<!-- opus-review: ([0-9a-f]{40}) code=(\S+) security=(\S+) -->/g;
/** The automerge held marker for a head's first 8 hex digits, in both its spellings. */
export const heldMarkers = (h8) => [`<!-- automerge: gate-changed-${h8} -->`, `<!-- automerge: fork-${h8} -->`];
/** The held marker of any head: its spelling and its 8 hex digits are the captures. */
export const HELD_RE = /<!-- automerge: (gate-changed|fork)-([0-9a-f]{8}) -->/g;

const SCENARIO_FILE_RE = /^apps\/[^/]+\/tests\/scenarios\/[^/]+\.cue$/;
const CASE_FILE_RE = /^(apps\/[^/]+)\/tests\/(?:scenarios|unit)\/[^/]+\.cue$/;
const FLAGS_SPEC_RE = /^(apps\/[^/]+)\/flags_spec\.cue$/;
const FLAG_OPEN_RE = /^\+\s*(?:flags:\s*)?(?:"?([A-Za-z_][\w-]*)"?|\(([^)]+)\)):\s*\{\s*$/;
// The flags a case line names: `flags: [...]` up to its `]`, or `flag: <one token>` up to `,` or `}`, and nothing after (a later
// key of the line is no flag). Each is `{quoted, text}`: a quoted string, or an unquoted identifier or expression (`d.flag`,
// `spec.hatchFlagName.storeList`). `flags: {ads: true}` (a unit case's facts) names none.
const flagsOf = (line) => {
  const list = /\bflags\s*:\s*\[([^\]]*)/.exec(line)?.[1];
  const one = /\bflag\s*:\s*([^,}\s][^,}]*)/.exec(line)?.[1];
  return (list !== undefined ? list.split(",") : one !== undefined ? [one] : []).map((x) => x.trim()).filter(Boolean).map((x) => (/^"[^"]*"$/.test(x) ? { quoted: true, text: x.slice(1, -1) } : { quoted: false, text: x }));
};

/** The flags a diff (REST's pull request files) adds to an app's `flags_spec.cue` that no production scenario of the
 * same app in the diff names: a flag is an added `<name>: {`, `flags: <name>: {` or computed `(<expression>): {` line
 * followed, before the next such line, by an added `default:`. It is covered by an added scenario file
 * (`apps/<app>/tests/scenarios/*.cue`) with an added `production: true` line and a `flags: [...]` or `flag:` value that
 * names it: the name quoted, or for a computed key its expression text. Advisory, so for a named flag it errs towards no
 * finding: any added case line of the app (scenario or unit) naming a flag by an unquoted expression leaves the coverage
 * unknown and it is not reported. `[{app, flag}]`. */
export function flagsWithoutCases(diff) {
  const added = (f) => String(f.patch ?? "").split("\n").filter((l) => l.startsWith("+") && !l.startsWith("+++"));
  const out = [];
  for (const f of diff) {
    const app = FLAGS_SPEC_RE.exec(f.filename)?.[1];
    if (!app || f.status === "removed") continue;
    const lines = added(f);
    lines.forEach((l, i) => {
      const m = FLAG_OPEN_RE.exec(l);
      if (!m) return;
      const rest = lines.slice(i + 1);
      const next = rest.findIndex((x) => FLAG_OPEN_RE.test(x));
      if (!(next < 0 ? rest : rest.slice(0, next)).some((x) => /^\+\s*default:/.test(x))) return;
      const cases = diff.filter((c) => CASE_FILE_RE.exec(c.filename)?.[1] === app && c.status !== "removed").map((c) => ({ file: c.filename, lines: added(c) }));
      const computed = m[2]?.trim();
      if (!computed && cases.some((c) => c.lines.some((x) => flagsOf(x).some((v) => !v.quoted)))) return;
      const covered = cases.some((c) => SCENARIO_FILE_RE.test(c.file) && c.lines.some((x) => /^\+\s*production:\s*true\b/.test(x)) && c.lines.some((x) => flagsOf(x).some((v) => (computed ? !v.quoted && v.text === computed : v.quoted && v.text === m[1]))));
      if (!covered) out.push({ app, flag: computed ?? m[1] });
    });
  }
  return out;
}

/** A time as gh says it: an ISO string in ms, or 0 for none (gh exports an unset time as year 1, and a check that has not started has no start). */
const ghTime = (x) => {
  const t = Date.parse(x ?? "");
  return t > Date.UTC(2000, 0, 1) ? t : 0;
};

/** The facts of a pull request for the PR machine, from `gh pr view --json state,isDraft,mergeable,baseRefName,
 * headRefOid,labels,author,files,changedFiles,isCrossRepository,statusCheckRollup,autoMergeRequest` and its
 * comments (`view.comments`: `[{body, author: {login}, authorAssociation, createdAt, updatedAt}]`, all pages: prs.ts
 * reads them with `gh api --paginate`). `opts`: `repo` (`owner/name`), `now`, `leadMerges` (the repository is one the lead merges `no-automerge` pull requests of), `checks` (`{ci, gate, codex: [security,
 * practices]}`, schema.cue's prs.checks). `{head, headFull, facts}`, `head` the head's first 8 hex digits.
 * A check is read from the newest run of its name: an unfinished run is the newest (gh exports its `completedAt` as
 * year 1, which is no time), else the latest completion. none when absent, pending until it completed, success on
 * SUCCESS, NEUTRAL or SKIPPED (a gate with nothing to run passes), failure otherwise (a cancelled run of ci or gate
 * needs a new one). A Codex review is block only on FAILURE (a P1); cancelled, timed out or unfinished it is none.
 * `redOther`: the newest run of a name other than ci, gate and the Codex reviews failed (cancelled and stale runs are
 * no failure). Who may write what: a `<!-- codex-state: ... round=N -->` or `<!-- codex-review: <name> -->` comment
 * counts only from github-actions[bot] (pronto's codex-review/memory.sh does the same); the automerge held marker
 * `<!-- automerge: gate-changed-<head8> -->` only from github-actions[bot] or the repository's owner (automerge
 * comments with the owner's merge token); an `<!-- opus-review: <head40> code=pass security=pass|n/a -->` and a
 * `p2: PRONTO-n <reviewer>: <file>:<line>` reply only from the owner, a member or a collaborator. `opusCode` and
 * `opusSecurity` read the newest such marker of the pull request, for its head or an earlier one on the owner's own pull request, for its head on any other author's (one Opus review a pull request), so a later fail revokes. `p2Unfiled`: for each
 * Codex reviewer's newest comment, the P2 findings it lists (a line beginning with a list marker and `P2`; one in
 * another shape is not counted, so this errs towards zero) with no reply naming that reviewer and the finding's
 * `file:line`; a finding with no `file:line` is filed by a reply of that reviewer posted after the comment's last
 * update. `ownerOnlyGithub`: the author is the repository's owner, the pull request is not from a fork, and every
 * changed file, all of them (`changedFiles` equals the files read: gh lists at most 100), is under .github/.
 * `reviews`: the distinct `head=` values of the bot's `codex-state` markers, in each comment's current body and in its earlier
 * ones (`comment.edits`, strings: prs.ts reads them from GraphQL `userContentEdits`; none given reads the current bodies alone), and
 * at least `round`: ci keeps `round` at 1 for a pull request that touches .github/. `githubTouched`: a changed file, in `view.files` or the
 * diff, is under .github/. `prereviewed`: a `<!-- codex-pre: <sha40> practices=pass security=pass -->` of the owner, a member or a collaborator
 * for the head, the newest deciding (an older commit's marker is no pass).
 * `greenMin`: minutes since the later of ci's and gate's completion, 0 unless both passed.
 * The step facts (they add a next step to whatever state the pull request is in, none guards a state; read from
 * `view.title`, `view.body` and `view.diff`, the pull request's files as REST gives them `[{filename, status, patch}]`;
 * prs.ts reads them): `keyed` (the title starts with `<opts.key>-<n>:`; true when no `opts.key` is given, or no title is
 * read), `scenarioChanged` (the diff adds or changes an `apps/<app>/tests/scenarios/*.cue`), `scenariosMarked` (a
 * `<!-- scenarios: pass <head40> -->` in a comment of the owner, a member or a collaborator, never the body, which any editor writes), `flagWithoutCases` (the diff adds a flag to an app's `flags_spec.cue` and no added production scenario of that app
 * names it; see flagsWithoutCases; a file whose patch GitHub omits is read as having no change). */
export function prFactsOf(view, opts) {
  const names = opts.checks ?? { ci: "ci", gate: "gate", codex: ["review (security)", "review (practices)"] };
  const now = new Date(opts.now ?? Date.now()).getTime();
  const owner = String(opts.repo ?? "").split("/")[0].toLowerCase();
  const headFull = String(view.headRefOid ?? "");
  const head = headFull.slice(0, 8);
  const time = ghTime;
  const rollup = (view.statusCheckRollup ?? []).map((c) => ({
    name: c.name ?? c.context,
    status: c.status ?? (c.state === "PENDING" || c.state === "EXPECTED" ? "IN_PROGRESS" : "COMPLETED"),
    conclusion: c.conclusion ?? (c.state === "SUCCESS" ? "SUCCESS" : c.state),
    at: time(c.completedAt) || time(c.startedAt),
  }));
  // The newest run of a name: an unfinished one first, then the latest.
  const newest = (a, b) => (b.status !== "COMPLETED") - (a.status !== "COMPLETED") || b.at - a.at;
  const latest = (name) => rollup.filter((c) => c.name === name).sort(newest)[0];
  const verdict = (name) => {
    const c = latest(name);
    if (!c) return "none";
    if (c.status !== "COMPLETED") return "pending";
    return PASS.includes(c.conclusion) ? "success" : "failure";
  };
  const codex = (name) => {
    const c = latest(name);
    if (!c || c.status !== "COMPLETED") return "none";
    return PASS.includes(c.conclusion) ? "pass" : c.conclusion === "FAILURE" ? "block" : "none";
  };
  const known = [names.ci, names.gate, ...names.codex];
  const ci = verdict(names.ci);
  const gate = verdict(names.gate);
  const red = [...new Set(rollup.map((c) => c.name))]
    .filter((n) => !known.includes(n))
    .map(latest)
    .some((c) => c.status === "COMPLETED" && !PASS.includes(c.conclusion) && !["CANCELLED", "STALE"].includes(c.conclusion));

  const comments = (view.comments ?? []).map((c, i) => ({
    body: String(c.body ?? ""),
    login: String(c.author?.login ?? "").toLowerCase(),
    trusted: TRUSTED.includes(c.authorAssociation),
    at: time(c.createdAt),
    updated: time(c.updatedAt) || time(c.createdAt),
    edits: (Array.isArray(c.edits) ? c.edits : []).map((e) => String(e ?? "")),
    i,
  }));
  const byTime = (a, b) => a.at - b.at || a.i - b.i;
  const bots = comments.filter((c) => c.login === BOT).sort(byTime);
  const trusted = comments.filter((c) => c.trusted).sort(byTime);

  const rounds = bots.flatMap((c) => [...c.body.matchAll(CODEX_STATE_RE)].map((m) => Number(m[1])));
  // Reviews: the distinct heads of the bot's codex-state markers, in the bodies a comment had (`edits`: its earlier bodies, from GraphQL `userContentEdits`; absent when they could not be read) and has. `round` is the floor.
  const reviewed = new Set(bots.flatMap((c) => [c.body, ...c.edits].flatMap((b) => [...b.matchAll(CODEX_HEAD_RE)].map((m) => m[1].toLowerCase()))));
  const reviews = Math.max(reviewed.size, ...rounds, 0);
  // Pre-review: the newest trusted codex-pre marker for this head decides (opus-review is per pull request, not per head), so a later block revokes.
  const pre = trusted.flatMap((c) => [...c.body.matchAll(CODEX_PRE_RE)]).filter((m) => m[1] === headFull).at(-1);
  const prereviewed = pre?.[2] === "pass" && pre?.[3] === "pass";
  const held = comments.some((c) => (c.login === BOT || c.login === owner) && heldMarkers(head).some((m) => c.body.includes(m)));
  // One Opus code review per pull request (owner 2026-12-10, "Only my PRs"): on the owner's own pull request the newest trusted marker decides, whatever head it
  // names, so a push, a Codex round or a rebase after the review never asks for another; on any other author's it must name the current head
  // (automerge.sh enforces that for trusted authors). Only the author of the marker matters (`trusted`).
  const ownPr = String(view.author?.login ?? "").toLowerCase() === owner;
  const marks = trusted.flatMap((c) => [...c.body.matchAll(OPUS_RE)]).filter((m) => ownPr || m[1] === headFull);
  const opus = marks.at(-1);

  const replies = trusted.flatMap((c) =>
    c.body.split("\n").map((l) => P2_REPLY_RE.exec(l)).filter(Boolean).map((m) => ({ reviewer: m[2].toLowerCase(), loc: m[3], at: c.at }))
  );
  let p2Unfiled = 0;
  for (const reviewer of new Set(bots.flatMap((c) => [...c.body.matchAll(CODEX_REVIEW_RE)].map((m) => m[1].toLowerCase())))) {
    const mine = bots.filter((c) => new RegExp(`^<!-- codex-review: ${reviewer.replace(/[^a-z0-9-]/g, "")} -->`, "im").test(c.body)).at(-1);
    const items = mine.body.split("\n").filter((l) => P2_ITEM_RE.test(l)).map((l) => P2_LOC_RE.exec(l)?.[1] ?? null);
    const filedBy = replies.filter((r) => r.reviewer === reviewer);
    const unmatched = items.filter((loc) => loc && !filedBy.some((r) => r.loc === loc)).length;
    const after = filedBy.filter((r) => r.at > mine.updated).length;
    p2Unfiled += unmatched + Math.max(0, items.filter((loc) => !loc).length - after);
  }

  // The owner's yes for a held file is a settle marker of a trusted comment for the full head (notify.js): a record of the yes given in chat.
  const ownerYes = /^[0-9a-f]{40}$/i.test(headFull) && ownerAsksOf(trusted, headFull).settled.some((a) => a.kind === "held-file");

  const files = (view.files ?? []).map((f) => f.path);
  const diff = view.diff ?? [];
  const scenarioChanged = diff.some((f) => f.status !== "removed" && SCENARIO_FILE_RE.test(f.filename));
  const scenariosMarked = /^[0-9a-f]{40}$/i.test(headFull) && trusted.some((c) => c.body.includes(`<!-- scenarios: pass ${headFull} -->`));
  const keyed = !opts.key || view.title == null || new RegExp(`^\\s*${opts.key}-\\d+:`).test(String(view.title));
  const doneAt = Math.max(latest(names.ci)?.at ?? 0, latest(names.gate)?.at ?? 0);
  return {
    head,
    headFull,
    facts: {
      merged: view.state === "MERGED",
      open: view.state === "OPEN",
      draft: view.isDraft === true,
      noAutomerge: (view.labels ?? []).some((l) => l.name === "no-automerge"),
      baseMain: view.baseRefName === "main",
      conflict: view.mergeable === "CONFLICTING",
      ci,
      gate,
      codexSecurity: codex(names.codex[0]),
      codexPractices: codex(names.codex[1]),
      round: Math.max(0, ...rounds),
      reviews,
      githubTouched: [...files, ...diff.map((f) => f.filename)].some((p) => String(p ?? "").startsWith(".github/")),
      prereviewed,
      redOther: red,
      held,
      ownerOnlyGithub: String(view.author?.login ?? "").toLowerCase() === owner && view.isCrossRepository === false && files.length > 0 && files.length === view.changedFiles && files.every((p) => p.startsWith(".github/")),
      ownerYes,
      keyed,
      scenarioChanged,
      scenariosMarked,
      flagWithoutCases: flagsWithoutCases(diff).length > 0,
      opusCode: opus?.[2] === "pass",
      opusSecurity: opus?.[3] === "pass" || opus?.[3] === "n/a",
      p2Unfiled,
      armed: view.autoMergeRequest != null,
      leadMerges: opts.leadMerges === true,
      greenMin: ci === "success" && gate === "success" && doneAt ? Math.max(0, Math.floor((now - doneAt) / 60000)) : 0,
    },
  };
}
