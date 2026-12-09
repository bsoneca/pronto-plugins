// The replay of a pull request's history, pure (no I/O): a timeline reduced by devflow/events.ts (pushes with their check
// runs, labels, auto-merge, draft, base, merge and close events, and each comment reduced to its marker lines) is
// read back at every instant something changed, as the `gh pr view` JSON `prFactsOf` takes, and one event
// (events.cue #PrEvent) is emitted each time the PR machine's state changes. Every state and fact decision is
// flow.js's (`prFactsOf`, `prState`): nothing of those rules is here. What the timeline cannot say for an instant
// is left out of `facts` and, when it decides the state, listed in `unknown`; it is never guessed.
import { createHash } from "node:crypto";
import { ALWAYS_UNKNOWN, CODEX_REVIEW_RE, CODEX_STATE_RE, HELD_RE, OPUS_RE, P2_ITEM_RE, P2_LOC_RE, P2_REPLY_RE, prFactsOf, prMachine, prState, releaseState, workflowJson } from "./flow.js";
import { ASK_KINDS, OWNER_ASK_RE, OWNER_YES_RE, ownLines } from "./notify.js";
import eventsData from "./events.json" with { type: "json" };

const h8 = (s) => createHash("sha256").update(String(s)).digest("hex").slice(0, 8);
/** `file:line` with the file as the first 8 hex digits of its sha256: a path says nothing a replay needs, and equal paths stay equal. */
const hashLoc = (loc) => {
  const i = loc.lastIndexOf(":");
  return `${h8(loc.slice(0, i))}${loc.slice(i)}`;
};
const NAME = /^[A-Za-z0-9-]{1,32}$/;
/** A locale-independent order. */
export const cmp = (a, b) => (a < b ? -1 : a > b ? 1 : 0);
/** A reviewer name as it is kept: itself when short and plain, else a placeholder from its hash, so what it filed still counts. */
const nameOf = (n) => (NAME.test(n) ? n : `reviewer-${h8(n)}`);

/** The lines of a comment's `body` that `prFactsOf` reads, in canonical form, and nothing else: the Codex review and round
 * markers, a P2 finding with its `file:line` hashed (a Codex review's only), a reply that files a P2, the automerge held
 * marker, the Opus review marker, and the owner-ask and owner-yes markers with the owner's quoted words replaced by
 * `> (recorded)`. Prose, titles and quotes are dropped, so a timeline holds no comment text. Who wrote it is not read
 * here: `prFactsOf` decides whose marker counts. */
export function marksOf(body) {
  const text = String(body ?? "");
  const lines = text.split("\n");
  const marks = [];
  const reviews = [...text.matchAll(CODEX_REVIEW_RE)].map((m) => nameOf(m[1]));
  for (const n of reviews) marks.push(`<!-- codex-review: ${n} -->`);
  for (const m of text.matchAll(CODEX_STATE_RE)) marks.push(`<!-- codex-state: round=${m[1]} -->`);
  if (reviews.length) {
    for (const l of lines) {
      if (!P2_ITEM_RE.test(l)) continue;
      const loc = P2_LOC_RE.exec(l)?.[1];
      marks.push(loc ? `- P2 \`${hashLoc(loc)}\`` : "- P2");
    }
  }
  for (const l of lines) {
    const m = P2_REPLY_RE.exec(l);
    // The key is no fact: a key that is not an issue key's shape is kept as a placeholder, so the reply still counts.
    if (m && NAME.test(m[2])) marks.push(`p2: ${/^[A-Z]{2,10}-\d+$/.test(m[1]) ? m[1] : "KEY-0"} ${m[2]}: ${hashLoc(m[3])}`);
  }
  for (const m of text.matchAll(HELD_RE)) marks.push(`<!-- automerge: ${m[1]}-${m[2]} -->`);
  // A value that is not a short word is kept as `other`, never dropped: a dropped fail would let an older pass win.
  const word = (v) => (/^[a-z/]{1,8}$/.test(v) ? v : "other");
  for (const m of text.matchAll(OPUS_RE)) marks.push(`<!-- opus-review: ${m[1]} code=${word(m[2])} security=${word(m[3])} -->`);
  for (const { line, quote } of ownLines(text)) {
    // Only the kinds the owner may be asked survive, as ownerAsksOf reads them: a marker of another kind settles nothing.
    const kind = (OWNER_ASK_RE.exec(line) ?? OWNER_YES_RE.exec(line))?.[1]?.toLowerCase();
    if (!ASK_KINDS.includes(kind)) continue;
    if (OWNER_ASK_RE.test(line)) marks.push(line);
    else marks.push(line, ...(quote ? ["> (recorded)"] : []));
  }
  return marks;
}

/** An event's identity: events with the same key are one. */
export const eventKey = (e) => `${e.machine}|${e.id}|${e.at}|${e.to}`;

/** `events` without a repeat of an `eventKey`, the first kept, in the order given. */
export function dedupeEvents(events) {
  const seen = new Set();
  return events.filter((e) => !seen.has(eventKey(e)) && seen.add(eventKey(e)));
}

const ORDER = ["push", "label", "unlabel", "arm", "disarm", "ready", "draft", "base", "comment", "merge", "close", "reopen"];
const idOf = (i) => String(i.id ?? i.sha ?? i.name ?? "");
/** Items in the order that does not depend on how they were given: time, kind, id, then their text. */
const byItem = (a, b) => Date.parse(a.at) - Date.parse(b.at) || ORDER.indexOf(a.kind) - ORDER.indexOf(b.kind) || cmp(idOf(a), idOf(b)) || cmp(JSON.stringify(a), JSON.stringify(b));
const toMs = (at) => (typeof at === "number" ? at : Date.parse(at));
const ZERO = "0001-01-01T00:00:00Z";

/** What a timeline says of the pull request at `at` (ms or ISO): the `gh pr view` JSON `prFactsOf` takes, and `gap`, true when a
 * comment's body at that instant is unknown (its versions were not all read). */
function viewAt(tl, at) {
  const t = toMs(at);
  const all = [...tl.items].sort(byItem);
  const upto = all.filter((i) => Date.parse(i.at) <= t);
  const first = (kinds) => all.find((i) => kinds.includes(i.kind));
  // The values at creation are worked back from the values now, by the first event that changed each.
  let draft = ({ ready: true, draft: false })[first(["ready", "draft"])?.kind] ?? tl.isDraft;
  let armed = ({ disarm: true, arm: false })[first(["arm", "disarm"])?.kind] ?? tl.armed;
  let base = first(["base"])?.from ?? tl.base;
  const labels = new Set(tl.labels);
  for (const name of new Set(all.filter((i) => i.kind === "label" || i.kind === "unlabel").map((i) => i.name))) {
    const f = all.find((i) => (i.kind === "label" || i.kind === "unlabel") && i.name === name);
    f.kind === "unlabel" ? labels.add(name) : labels.delete(name);
  }
  let state = "OPEN";
  let merged = false;
  const versions = new Map();
  for (const i of upto) {
    if (i.kind === "ready") draft = false;
    else if (i.kind === "draft") draft = true;
    else if (i.kind === "arm") armed = true;
    else if (i.kind === "disarm") armed = false;
    else if (i.kind === "label") labels.add(i.name);
    else if (i.kind === "unlabel") labels.delete(i.name);
    else if (i.kind === "base") base = i.to;
    else if (i.kind === "merge") merged = true;
    else if (i.kind === "close") state = "CLOSED";
    else if (i.kind === "reopen") state = "OPEN";
    else if (i.kind === "comment") versions.set(i.id, i);
  }
  const pushes = all.filter((i) => i.kind === "push");
  const head = [...pushes.filter((p) => Date.parse(p.at) <= t)].pop() ?? pushes[0];
  const rollup = (head?.runs ?? []).filter((r) => Date.parse(r.startedAt) <= t).map((r) => {
    const done = r.completedAt && Date.parse(r.completedAt) <= t;
    return done
      ? { name: r.name, status: "COMPLETED", conclusion: r.conclusion ?? "", startedAt: r.startedAt, completedAt: r.completedAt }
      : { name: r.name, status: "IN_PROGRESS", conclusion: "", startedAt: r.startedAt, completedAt: ZERO };
  });
  let gap = false;
  const comments = [];
  for (const v of [...versions.values()].sort((a, b) => Date.parse(a.created) - Date.parse(b.created) || a.id - b.id)) {
    if (v.marks === null) {
      gap = true;
      continue;
    }
    comments.push({ body: v.marks.join("\n"), author: { login: v.login }, authorAssociation: v.assoc, createdAt: v.created, updatedAt: v.at });
  }
  const files = tl.files ?? { hashes: [], under: [], total: 0 };
  return {
    gap,
    head: head?.sha ?? tl.head,
    statuses: head?.statuses ?? [],
    dropped: head?.dropped === true,
    view: {
      state: merged ? "MERGED" : state,
      isDraft: draft,
      mergeable: "UNKNOWN",
      baseRefName: base,
      headRefOid: head?.sha ?? tl.head,
      labels: [...labels].map((name) => ({ name })),
      author: { login: tl.author },
      files: files.hashes.map((h, i) => ({ path: files.under[i]?.github ? `.github/${h}` : h })),
      changedFiles: files.total,
      isCrossRepository: tl.crossRepo,
      statusCheckRollup: rollup,
      autoMergeRequest: armed ? { enabledAt: tl.createdAt } : null,
      comments,
    },
  };
}

/** The pull request as `gh pr view --json ...` and its comments give it, at the instant `at` (ms or ISO) of `timeline`. */
export const prViewAt = (timeline, at) => viewAt(timeline, at).view;

/** The whole-number values a fact of `machine` is tried at: 0 and each `min` any guard of it names. */
function intValues(machine, fact) {
  const out = new Set([0]);
  const scan = (when) => (when ?? []).forEach((g) => g.min?.[fact] !== undefined && out.add(g.min[fact]));
  for (const s of machine.states) {
    scan(s.when);
    s.steps.forEach((st) => scan(st.when));
  }
  machine.before.forEach((b) => scan(b.when));
  return [...out].sort((a, b) => a - b);
}

/** The facts that guard some state of `machine` (the only ones that can change which state it gives), each with the values tried for it. */
function guardDomains(machine) {
  const keys = new Set();
  for (const s of machine.states) for (const g of s.when ?? []) for (const part of [g.eq, g.ne, g.min]) Object.keys(part ?? {}).forEach((k) => keys.add(k));
  return [...keys].sort().map((k) => [k, eventsData.domains[k] ?? intValues(machine, k)]);
}

const memo = new WeakMap();

// The facts no PR instant knows are flow.js's ALWAYS_UNKNOWN (the stats leave them out of an unknown share): `mergeable` is read when `gh` is asked, never replayed.
export { ALWAYS_UNKNOWN };

/** The state `machine` gives `facts` when the facts of `unknown` may be anything. Only the unknown facts that guard a state of the machine
 * can matter; each is searched in full (booleans and enums over every value, whole numbers at 0 and each `min` of a guard), at most a few
 * thousand combinations. All the same state: that is it. Else `state` is the one latest in the machine (the one that blocks least, which is
 * the state with the unknowns at their non-blocking value) and `unknown` lists the facts that alone change the state from some
 * combination of the others. Remembered by the known guard facts and the unknown set. */
function decide(machine, facts, unknown) {
  if (!unknown.length) {
    const s = prState(machine, facts);
    return { state: s.state, guard: s.guard, unknown: [] };
  }
  if (!memo.has(machine)) memo.set(machine, { guards: guardDomains(machine), seen: new Map() });
  const { guards, seen } = memo.get(machine);
  const free = guards.filter(([k]) => unknown.includes(k));
  const key = JSON.stringify([guards.filter(([k]) => !unknown.includes(k)).map(([k]) => facts[k]), free.map(([k]) => k)]);
  if (seen.has(key)) return seen.get(key);
  const names = machine.states.map((s) => s.name);
  const stride = [];
  let total = 1;
  for (const [, vals] of free) {
    stride.push(total);
    total *= vals.length;
  }
  const results = [];
  for (let i = 0; i < total; i++) {
    const assign = Object.fromEntries(free.map(([k, vals], p) => [k, vals[Math.floor(i / stride[p]) % vals.length]]));
    const s = prState(machine, { ...facts, ...assign });
    results.push({ state: s.state, guard: s.guard });
  }
  const states = new Set(results.map((r) => r.state));
  const state = [...states].sort((a, b) => names.indexOf(b) - names.indexOf(a))[0];
  const guards2 = new Set(results.filter((r) => r.state === state).map((r) => r.guard));
  const relevant = [];
  free.forEach(([k, vals], p) => {
    for (let i = 0; i < total; i++) {
      const at = Math.floor(i / stride[p]) % vals.length;
      if (at + 1 < vals.length && results[i].state !== results[i + stride[p]].state) {
        relevant.push(k);
        return;
      }
      for (let v = at + 2; v < vals.length; v++) if (results[i].state !== results[i + (v - at) * stride[p]].state) {
        relevant.push(k);
        return;
      }
    }
  });
  // A guard is recorded only when every combination reaching the state reached it by the same rule.
  const out = Object.freeze({ state, guard: guards2.size === 1 ? [...guards2][0] : undefined, unknown: Object.freeze(states.size === 1 ? [] : relevant.sort()) });
  seen.set(key, out);
  return out;
}

/** `decide` and the machine's guard facts, for the unit tests. */
export const decideForTest = (machine, facts, unknown) => decide(machine, facts, unknown);
export const guardFactsForTest = (machine) => guardDomains(machine).map(([k, v]) => [k, v]);

const TAGS = ["merge", "close", "draft", "base", "automerge", "label", "comment", "push", "check", "deadline"];
const KIND_TAG = { push: "push", label: "label", unlabel: "label", arm: "automerge", disarm: "automerge", ready: "draft", draft: "draft", base: "base", comment: "comment", merge: "merge", close: "close", reopen: "close" };
const refOf = (s) => String(s).replace(/[^A-Za-z0-9 ()_.:#-]/g, "_").slice(0, 64);

/** The events of a pull request's `timeline`, oldest first: one for each change of its PR-machine state (`machine`, flow.js
 * prMachine) over the instants of the timeline up to `opts.readAt` (default the timeline's own), the first with `from: null`.
 * The instants are those of the items, of each run's start and end, of the pull request's creation and, for each `min.greenMin`
 * of the machine, that many minutes after a ci or gate run ended (so a deadline is crossed without another read). Replaying
 * the same timeline gives the same events, whatever the order of its items. */
export function prReplay(timeline, machine = prMachine(), opts = {}) {
  const tl = timeline;
  const until = toMs(opts.readAt ?? tl.readAt);
  const created = Date.parse(tl.createdAt);
  const since = Object.fromEntries(Object.entries(eventsData.markerSince).map(([k, v]) => [k, Date.parse(v.at)]));
  const waits = [...new Set(machine.states.flatMap((s) => s.when.map((g) => g.min?.greenMin)).filter((v) => v > 0))];
  const instants = new Map();
  const add = (at, tag, ref) => {
    const t = Math.max(toMs(at), created);
    if (!Number.isFinite(t) || t > until) return;
    if (!instants.has(t)) instants.set(t, []);
    instants.get(t).push({ tag, ref });
  };
  add(created, "push", undefined);
  for (const i of tl.items) {
    add(i.at, KIND_TAG[i.kind], i.kind === "push" ? i.sha.slice(0, 8) : i.kind === "label" || i.kind === "unlabel" ? i.name : undefined);
    for (const r of i.runs ?? []) {
      add(r.startedAt, "check", r.name);
      if (r.completedAt) {
        add(r.completedAt, "check", r.name);
        if (r.name === tl.checks.ci || r.name === tl.checks.gate) for (const v of waits) add(Date.parse(r.completedAt) + v * 60000, "deadline", `greenMin ${v}`);
      }
    }
  }
  const out = [];
  let prev = null;
  for (const t of [...instants.keys()].sort((a, b) => a - b)) {
    const r = viewAt(tl, t);
    const unknown = new Set(ALWAYS_UNKNOWN);
    for (const [fact, from] of [["held", since.held], ["opusCode", since.opus], ["opusSecurity", since.opus], ["ownerYes", since.ownerYes], ["round", since.codexState], ["p2Unfiled", since.p2]]) if (t < from) unknown.add(fact);
    if (r.gap) ["round", "p2Unfiled"].forEach((f) => unknown.add(f));
    if (r.head !== tl.head) ["ownerOnlyGithub", "githubTouched"].forEach((f) => unknown.add(f));
    // A file list cut short (fewer listed than changed) with no listed path under .github/ cannot say that none is.
    if (tl.files && tl.files.hashes.length < tl.files.total && !tl.files.under.some((u) => u.github)) unknown.add("githubTouched");
    // The heads Codex reviewed need the comments' edit history, and a codex-pre marker is no line the log keeps: neither is known for any instant.
    ["reviews", "prereviewed"].forEach((f) => unknown.add(f));
    // The step facts read a title, a body and a diff, which the log never keeps: none is known for any instant.
    ["keyed", "scenarioChanged", "scenariosMarked", "flagWithoutCases"].forEach((f) => unknown.add(f));
    // Runs the query did not read: no check of the head is known.
    if (r.dropped) ["ci", "gate", "codexSecurity", "codexPractices", "redOther", "greenMin"].forEach((f) => unknown.add(f));
    // A commit status keeps only its latest state: a check read from one, or a red one, is not known for an earlier instant.
    const named = { ci: tl.checks.ci, gate: tl.checks.gate, codexSecurity: tl.checks.codex[0], codexPractices: tl.checks.codex[1] };
    for (const [fact, name] of Object.entries(named)) if (r.statuses.includes(name)) unknown.add(fact);
    if (unknown.has("ci") || unknown.has("gate")) unknown.add("greenMin");
    const pr = prFactsOf(r.view, { repo: tl.repo, now: new Date(t).toISOString(), checks: tl.checks, leadMerges: tl.leadMerges });
    if (r.statuses.length && !pr.facts.redOther) unknown.add("redOther");
    const d = decide(machine, pr.facts, [...unknown].sort());
    if (d.state === prev) continue;
    const tags = instants.get(t).sort((a, b) => TAGS.indexOf(a.tag) - TAGS.indexOf(b.tag) || cmp(String(a.ref), String(b.ref)));
    // The creation instant has no push of its own to name: it names the head the view read.
    const ref = tags[0].ref ?? (tags[0].tag === "push" ? r.head.slice(0, 8) : undefined);
    const facts = Object.fromEntries(Object.entries(pr.facts).filter(([k]) => !unknown.has(k)));
    out.push({
      machine: "pr",
      id: `${tl.repo}#${tl.n}`,
      at: new Date(t).toISOString(),
      from: prev,
      to: d.state,
      ...(d.guard === undefined ? {} : { guard: d.guard }),
      head: pr.head,
      facts,
      ...(d.unknown.length ? { unknown: [...d.unknown] } : {}),
      src: { kind: tags[0].tag, ...(ref ? { ref: refOf(ref) } : {}) },
    });
    prev = d.state;
  }
  return dedupeEvents(out);
}

const LANES = ["engineer", "SRE", "architect"];

/** The events of an issue (events.cue #IssueEvent), oldest first, and what was left out (`notes`). `issue`: `{key, createdAt, state, lane?, moves}`, `state` the
 * id of its state now, `moves` its state moves `{to, from?, at}` (ids; `from` is the state it left, when the board says), in any order. `roleOf` maps a state's id to
 * the flow's role, or null for a state the flow names none for. One event for each change of role: the creation first (`from: null`, `src.kind: create`, in the
 * role of the first move's `from`, else of `state` when there is no move), then each move (`move`); a move into the role the issue is in gives none, and one into a
 * state with no role is left out, the next move continuing from the last role. A first move that does not say where it came from gives no creation event: the history starts at the
 * first move, `from: null`. Moves of one time keep the order given, so a replay is the same twice. The lane is read now, not at the time of each move. Nothing of a
 * title or a comment is read. */
export function issueReplay(issue, roleOf) {
  const moves = [...issue.moves].filter((m) => Number.isFinite(Date.parse(m.at))).sort((a, b) => Date.parse(a.at) - Date.parse(b.at));
  const notes = [];
  const out = [];
  const roleless = () => {
    const note = `${issue.key}: a move into a state the flow names no role for is left out`;
    if (!notes.includes(note)) notes.push(note);
  };
  const facts = LANES.includes(issue.lane) ? { facts: { lane: issue.lane } } : {};
  const iso = (at) => new Date(Date.parse(at)).toISOString();
  const push = (at, from, to, kind) => out.push({ machine: "issue", id: issue.key, at: iso(at), from, to, ...facts, src: { kind } });
  const first = moves[0];
  const began = moves.length ? first.from ?? null : issue.state;
  let prev = null;
  if (began !== null && Number.isFinite(Date.parse(issue.createdAt))) {
    const role = roleOf(began);
    if (role) {
      push(issue.createdAt, null, role, "create");
      prev = role;
    } else roleless();
  }
  for (const m of moves) {
    const role = roleOf(m.to);
    if (!role) {
      roleless();
      continue;
    }
    if (role === prev) continue;
    push(m.at, prev, role, "move");
    prev = role;
  }
  return { events: dedupeEvents(out), notes };
}

/** Whether a reduced line is a run that began and ended (released, failed or stopped, with both times): what the loop spaces and what a what-if moves. */
export const isRunLine = (r) => ["released", "failed", "stopped"].includes(r.outcome) && Number.isFinite(Date.parse(r.started)) && r.ended !== null && r.ended !== undefined && Number.isFinite(Date.parse(r.ended));
/** Whether a line starts the gap: a run that released or failed. */
export const isSpaced = (r) => r.outcome === "released" || r.outcome === "failed";

const RELEASE_TAGS = ["end", "start", "step", "skip", "deadline"];

/** The last item of `sorted` (ascending by `key`) whose key is at or before `t`, or undefined. */
function lastAtOrBefore(sorted, key, t) {
  let lo = 0;
  let hi = sorted.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (key(sorted[mid]) <= t) lo = mid + 1;
    else hi = mid;
  }
  return sorted[lo - 1];
}

/** The lines of `runs` (events.ts reduceRuns) prepared for a release replay: the runs and skips with an end time (a bisect line and a line with no end are left out, the latter named in
 * `notes`), sorted by end, `spaced` the released and failed ones, and `holdMs` how long a paused line holds (1.5 polls). `opts.pollMin` fixes the poll (minutes). Shared by `releaseReplay` and the
 * what-if (whatif.js), which asks `releaseInAt` for the loop's input at an instant of lines it moved. */
export function releasePrep(runs, app, opts = {}) {
  const cfg = eventsData.release;
  const machine = workflowJson().release;
  const notes = [];
  const lines = [];
  for (const r of runs) {
    if (r.outcome === "bisect") continue;
    const s = Date.parse(r.started);
    const e = r.ended === null || r.ended === undefined ? NaN : Date.parse(r.ended);
    if (!Number.isFinite(s)) continue;
    if (!Number.isFinite(e)) {
      notes.push({ at: new Date(s).toISOString(), text: `${app}: a run line with no end time is left out` });
      continue;
    }
    lines.push({ ...r, s, e: Math.max(e, s), isRun: ["released", "failed", "stopped"].includes(r.outcome) });
  }
  // On a tie in end time a run sorts after a skip, so a skip written in the second a run ended never hides the run.
  lines.sort((a, b) => a.e - b.e || Number(a.isRun) - Number(b.isRun) || a.s - b.s);
  const runLines = lines.filter((l) => l.isRun).sort((a, b) => a.s - b.s);
  const spaced = lines.filter((l) => l.outcome === "released" || l.outcome === "failed");
  // A paused loop writes a line every poll, a second or so more than the poll apart: a paused line holds for 1.5 polls (events.release.assumed.pausedHold),
  // so a pause still on never flickers. The poll is `opts.pollMin`, else events.release.pollMin[app], else the spacing of this app's paused lines
  // (their median, from three pairs within an hour of each other), else events.release.assumed.pausedTickMin.
  const pauses = lines.filter((l) => l.paused).map((l) => l.e);
  const spacing = pauses.slice(1).map((e, i) => e - pauses[i]).filter((d) => d > 0 && d <= 3600000).sort((a, b) => a - b);
  const pollMin = opts.pollMin ?? cfg.pollMin?.[app];
  const pollMs = pollMin !== undefined ? pollMin * 60000 : spacing.length >= 3 ? spacing[spacing.length >> 1] : cfg.assumed.pausedTickMin * 60000;
  const holdMs = pollMs * cfg.assumed.pausedHold;
  return { app, cfg, machine, notes, lines, runLines, spaced, pollMs, holdMs };
}

/** The phase the run `l` is in at `t`. */
const phaseOf = (cfg, l, t) => {
  let acc = l.s;
  let phase = "";
  for (const [name, secs] of l.steps) {
    const ph = cfg.stepPhase[name];
    if (ph !== null && ph !== undefined) phase = ph;
    acc = Math.min(acc + secs * 1000, l.e);
    if (t < acc) return phase;
  }
  return phase;
};

/** `{base, unhandled}` at instant `t` of prepared lines (`releasePrep`): `base` is the #ReleaseIn the lines give for that instant (whether `unhandled` is known is `unhandled`: true, false, or null for unknown, and
 * `base` carries none), the last line's outcome and cause, the last released or failed run's end and gap, a run going and its phase, a pause still held; `forceNow` and `mainMovedConcerning` are `events.release.assumed`. */
export function releaseInAt(prep, t) {
  const { app, cfg, machine, lines, spaced, runLines, holdMs } = prep;
  const last = lastAtOrBefore(lines, (l) => l.e, t);
  const spacedLast = lastAtOrBefore(spaced, (l) => l.e, t);
  const run = lastAtOrBefore(runLines, (l) => l.s, t);
  const running = run !== undefined && t < run.e;
  const phase = running ? phaseOf(cfg, run, t) : "";
  let unhandled = false;
  if (last?.outcome === "failed") unhandled = t === last.e ? true : null;
  else if (last?.outcome === "released") unhandled = last.record ? false : null;
  const base = {
    app,
    now: t,
    running,
    active: running && phase ? { app, phase } : null,
    lastRun: last ? { outcome: last.outcome, cause: last.cause } : null,
    lastEnd: spacedLast ? spacedLast.e : null,
    gapMin: spacedLast ? spacedLast.gapMin ?? machine.gapMin : machine.gapMin,
    // A run start proves the pause was lifted; a paused line holds for 1.5 polls.
    paused: !running && last?.paused === true && t < last.e + holdMs,
    forceNow: cfg.assumed.forceNow,
    mainMovedConcerning: cfg.assumed.mainMovedConcerning,
  };
  return { base, unhandled };
}

/** The events of an app's release loop (events.cue #ReleaseEvent), oldest first, and what was left out (`notes`, each `{at, text}`). `runs` are the reduced
 * lines of its runs.jsonl (events.ts reduceRuns: times as ISO, no free text), oldest first; `opts.readAt` (ISO or ms, default now) is the last instant read.
 * The loop's state at each instant something happened (a run's start, each step's end, its end, the end of the gap after a released or failed one, and a
 * skipped or dry line) is flow.js `releaseState` on the #ReleaseIn the lines give for that instant: no rule is here, and one event is emitted for each change
 * of state, and for each run's end (its outcome, cause, steps and gap are facts of that event: a run that ends in the state it began in is still the end of a run).
 * Bisect lines are the bisect's own machine and a line with no end is left out. A skipped or dry line is one instant, never a run. The phase of a run is that of
 * the step that holds the instant (`events.release.stepPhase`), the last holding after the last recorded step; the whole machine's `release-active` file is not read.
 * `forceNow` and `mainMovedConcerning` are `events.release.assumed` (false). `unhandled` is known at a failed run's end (true), after a released run that made its
 * own record (false) and after any other line (false); after a failed run until the next line, and after a released run with no record, it is unknown: `to` is the state
 * with it at the first of `events.release.unknownDomains.unhandled` (false, the value that blocks least) and `unknown` lists it when the other value gives another state. */
export function releaseReplay(runs, app, opts = {}) {
  const prep = releasePrep(runs, app, opts);
  const { cfg, machine, notes, lines, spaced, holdMs } = prep;
  const until = toMs(opts.readAt ?? Date.now());
  const instants = new Map();
  const add = (t, tag, ref, line) => {
    if (!Number.isFinite(t) || t > until) return;
    if (!instants.has(t)) instants.set(t, []);
    instants.get(t).push({ tag, ref, line });
  };
  for (const l of lines) {
    if (!l.isRun) {
      add(l.e, "skip", l.paused ? "paused" : undefined);
      // A paused loop writes a line every tick: with no later one, the pause is over one tick after this.
      if (l.paused) add(l.e + holdMs, "deadline", `paused hold ${Math.round(holdMs / 60000)}`);
      continue;
    }
    add(l.s, "start", l.commit ?? undefined, l);
    let acc = l.s;
    let phase = "";
    l.steps.forEach(([name, secs], i) => {
      const ph = cfg.stepPhase[name];
      if (ph !== null && ph !== undefined) phase = ph;
      acc = Math.min(acc + secs * 1000, l.e);
      if (i + 1 < l.steps.length) {
        const next = cfg.stepPhase[l.steps[i + 1][0]];
        add(acc, "step", (next ?? phase) || undefined, l);
      }
    });
    add(l.e, "end", l.outcome, l);
    if (l.outcome === "released" || l.outcome === "failed") {
      const gap = l.gapMin ?? machine.gapMin;
      // The gap runs from the newest released or failed line: another that ends before this one's gap does has moved it.
      const newer = spaced[spaced.indexOf(l) + 1];
      if (!newer || newer.e > l.e + gap * 60000) add(l.e + gap * 60000, "deadline", `gapMin ${gap}`);
    }
  }
  const out = [];
  let prev = null;
  for (const t of [...instants.keys()].sort((a, b) => a - b)) {
    const { base, unhandled } = releaseInAt(prep, t);
    const tags = instants.get(t).sort((a, b) => RELEASE_TAGS.indexOf(a.tag) - RELEASE_TAGS.indexOf(b.tag) || cmp(String(a.ref), String(b.ref)));
    const stateOf = (b) => {
      const tried = (unhandled === null ? cfg.unknownDomains.unhandled : [unhandled]).map((u) => releaseState({ ...b, unhandled: u }, machine));
      return { tried, first: tried[0], unknown: tried.some((x) => x.state !== tried[0].state) };
    };
    const emit = (tag, r) => {
      const isEnd = tag.tag === "end";
      if (r.first.state === prev && !isEnd) return;
      // The facts the machine was decided on, but the unhandled one when it is unknown.
      const facts = Object.fromEntries(Object.entries(r.first.facts).filter(([k]) => !(unhandled === null && k === "unhandled")));
      // The run an end, start or step is of is the line the tag names, never the one found by time: a run that starts the second the last ended is another.
      const l = tag.line;
      if (isEnd) Object.assign(facts, { outcome: l.outcome, cause: l.cause, steps: Object.fromEntries(l.steps), runSec: Math.round((l.e - l.s) / 1000), ...(Number.isInteger(l.gapMin) && l.gapMin > 0 ? { gapMin: l.gapMin } : {}) });
      const guards = new Set(r.tried.map((x) => x.guard));
      out.push({
        machine: "release",
        id: app,
        at: new Date(t).toISOString(),
        from: prev,
        to: r.first.state,
        ...(l?.commit ? { head: l.commit } : {}),
        ...(r.unknown || guards.size !== 1 ? {} : { guard: r.first.guard }),
        facts,
        ...(r.unknown ? { unknown: ["unhandled"] } : {}),
        src: { kind: tag.tag, ...(tag.ref ? { ref: refOf(tag.ref) } : {}) },
      });
      prev = r.first.state;
    };
    // A run that starts the second the last one ended gives both events: the end into the state without the new run, then the start.
    const ended = tags.find((x) => x.tag === "end");
    const started = tags.find((x) => x.tag === "start");
    if (ended && started && ended.line !== started.line) {
      emit(ended, stateOf({ ...base, running: false, active: null }));
      emit(started, stateOf(base));
    } else emit(tags[0], stateOf(base));
  }
  return { events: dedupeEvents(out), notes };
}
