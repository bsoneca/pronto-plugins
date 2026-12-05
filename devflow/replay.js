// The replay of a pull request's history, pure (no I/O): a timeline reduced by devflow/events.ts (pushes with their check
// runs, labels, auto-merge, draft, base, merge and close events, and each comment reduced to its marker lines) is
// read back at every instant something changed, as the `gh pr view` JSON `prFactsOf` takes, and one event
// (events.cue #PrEvent) is emitted each time the PR machine's state changes. Every state and fact decision is
// flow.js's (`prFactsOf`, `prState`): nothing of those rules is here. What the timeline cannot say for an instant
// is left out of `facts` and, when it decides the state, listed in `unknown`; it is never guessed.
import { createHash } from "node:crypto";
import { CODEX_REVIEW_RE, CODEX_STATE_RE, HELD_RE, OPUS_RE, P2_ITEM_RE, P2_LOC_RE, P2_REPLY_RE, prFactsOf, prMachine, prState } from "./flow.js";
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
  const pushes = [...tl.items].filter((i) => i.kind === "push").sort(byItem);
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
    const unknown = new Set(["conflict"]);
    for (const [fact, from] of [["held", since.held], ["opusCode", since.opus], ["opusSecurity", since.opus], ["ownerYes", since.ownerYes], ["round", since.codexState], ["p2Unfiled", since.p2]]) if (t < from) unknown.add(fact);
    if (r.gap) ["round", "p2Unfiled"].forEach((f) => unknown.add(f));
    if (r.head !== tl.head) unknown.add("ownerOnlyGithub");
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
