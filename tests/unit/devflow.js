// A fake Plane for the suggestion inbox's cases (tests/unit/devflow_inbox.cue, namespace `inbox`) and the
// Ready queue's (tests/unit/devflow_queue.cue, namespace `queue`): an in-memory Board built from a JSON
// seed that logs each write, so a case can say what a run wrote and that a second run wrote nothing. The
// code under test is devflow/suggestions.ts and devflow/queue.ts, on this Board, and devflow/alerts.ts (tests/unit/devflow_alerts.cue, `queue.alertsRuns`).
import { approve, inboxSteps, inboxStatus, show, suggestionLines } from '../../devflow/suggestions.ts';
import { flowReadsOf } from '../../devflow/flowread.ts';
import { contextOf, file as fileIssue, flowStatus, issueEvents, pull as pullIssue, queueFactsOf, restore as restoreIssue, start as startIssue, status as statusOf, wait as waitIssue } from '../../devflow/queue.ts';
import { alertLines, watchAlerts } from '../../devflow/alerts.ts';
import * as run from '../../intents/run.ts';
import { bottlenecks, guardText, leadStages, prFactsOf, prMachine, reachedKeys, workflowJson } from '../../devflow/flow.js';
import { callerDirOf, repoDirOf } from '../../devflow/caller.ts';
import { prLines } from '../../devflow/prs.ts';
import { nowData, nowLines, whyPrData, whyPrLines } from '../../devflow/now.ts';
import { readUsage, usageFile, usageVerb } from '../../devflow/usage.ts';
import { decideForTest, guardFactsForTest, issueReplay, prReplay, releaseReplay } from '../../devflow/replay.js';
import { tokenOf } from '../../devflow/spec.ts';
import { downUntil, Plane, tripBreaker } from '../../devflow/plane.ts';
import { flowTextLines, snapshotOf, wantedOf } from '../../devflow/flowsnap.ts';
import { observedWorld, queueWhatIf, releaseCohort, releaseWhatIf, whatIfOf, whatIfsOf } from '../../devflow/whatif.js';
import { clock, commentOf, prEvents, prHistory, prTimeline, pushOf, QUERY, reduceRuns, reduceTimeline, releaseEvents, retryDelay, RUNS, SUITES, TIMELINE, writeCache } from '../../devflow/events.ts';
import { ASK_KINDS, OWNER_ASK_RE, OWNER_YES_RE, ownLines } from '../../devflow/notify.js';
import { CODEX_REVIEW_RE, CODEX_STATE_RE, HELD_RE, OPUS_RE, P2_ITEM_RE, P2_LOC_RE, P2_REPLY_RE } from '../../devflow/flow.js';
import { marksOf } from '../../devflow/replay.js';

// The one more try after a 5xx waits no time in the cases.
retryDelay.ms = 0;
import { doraFrom } from '../../devflow/flowsnap.ts';
import { blockOf, flowHtml, pathOk, quotesMissing as renderQuotesMissing, quotesOf, withoutBlock, prDiagram, journeyDiagram, workflowFull, workflowMd } from '../../devflow/render.js';

const GROUPS = { Backlog: 'backlog', Todo: 'unstarted', 'In Progress': 'started', Done: 'completed', Cancelled: 'cancelled' };
const SPEC = [
  { name: 'Backlog', group: 'backlog', color: '#a3a3a3', means: 'a' },
  { name: 'Refine', group: 'unstarted', color: '#60a5fa', means: 'b' },
  { name: 'Ready', group: 'unstarted', color: '#3b82f6', means: 'c' },
  { name: 'Implementing', group: 'started', color: '#f59e0b', means: 'e' },
  { name: 'Review', group: 'started', color: '#8b5cf6', means: 'f' },
  { name: 'Merged', group: 'completed', color: '#22c55e', means: 'g' },
  { name: 'Live', group: 'completed', color: '#14b8a6', means: 'h' },
  { name: 'Done', group: 'completed', color: '#15803d', means: 'i' },
  { name: 'Cancelled', group: 'cancelled', color: '#ef4444', means: 'd' },
];

/** The flow a repository with an inbox exports (only what the inbox's code reads). */
function flowOf(seed) {
  const flow = {
    board: { kind: seed.kind ?? 'plane', host: 'plane.example.com', workspace: 'acme', project: { name: 'acme', identifier: 'ACME' } },
    timeZone: 'America/Sao_Paulo',
    roles: { backlog: 'Backlog', refine: 'Refine', ready: 'Ready', implementing: 'Implementing', review: 'Review', merged: 'Merged', live: 'Live', done: 'Done', cancelled: 'Cancelled' },
    states: SPEC,
    team: { featureEngineers: 3, ...(seed.team ?? { engineers: 6, sre: 1, architect: 1, product: 1 }) },
    usage: { stages: [{ from: 70, engineers: 3 }, { from: 85, engineers: 0 }], pace: { points: 10, engineers: 3 }, staleHours: 3, contextTokens: 120000 },
    infra: ['infra'],
    design: ['design'],
    released: seed.released ?? ['aprende'],
    priorities: { P0: { plane: 'urgent' }, P1: { plane: 'high' }, P2: { plane: 'medium' }, P3: { plane: 'low' } },
    queue: { starvingDays: seed.starvingDays ?? 3, mergedDays: 7, order: seed.order ?? 'ready', jump: seed.jump ?? ['P0', 'P1'], childrenAtUmbrella: seed.childrenAtUmbrella ?? false },
    stuckHours: 6,
    waitLabel: 'waits-release',
    featureLabel: 'feature',
    holdLabel: 'on-hold',
  };
  // The factory lane (schema.cue `factory?`, route.js): the seed names the block, as a repository's devflow.cue would.
  if (seed.factory !== undefined) flow.factory = seed.factory;
  if (seed.suggestions !== false) {
    flow.suggestions = {
      project: 'SUGEST', name: 'Suggestions', from: seed.from ?? ['aprende'], staleDays: 14, label: 'suggestion',
      states: [
        { name: 'Suggested', group: 'backlog', color: '#a3a3a3', means: 'x' },
        { name: 'Refine', group: 'unstarted', color: '#60a5fa', means: 'y' },
        { name: 'Cancelled', group: 'cancelled', color: '#ef4444', means: 'z' },
      ],
    };
  }
  return flow;
}

/** An in-memory Board of the seed: `inboxMade` (default true) makes the inbox project with its three
 * states (else it is absent, or with Plane's own five when `connect` makes it); `items` the inbox's
 * issues `{seq, state, title, html, created}`; `issues` the board's `{seq, name, state, module, priority, bug, feature, hold (the on-hold label), ready, created, parent (a seq), completed, moves}; `order`, `jump` and `childrenAtUmbrella` set the flow's queue` (`ready`
 * an ISO time it moved into Ready, `moves` more `{state, at}`; the Ready queue's cases) and `comments` `{html, at}` already on it, `cycles` `{name, issues: [seq]}` that cycles()/cycleIssues() answer, `failMoves` (stateMoves rejects), `failMovesFor` (the seqs whose stateMoves reject), `limitAfter` (stateMoves answers a 429 after that many calls), a move's `from` (the state it left), `failLinks` (links rejects), `nows` (the clock of each status run) and `touches` `{after, seq, state, updated, move}` (what happens to an issue after run `after`: its new state, `updated_at` and a move into it `{state, at}`) and `now` the clock comments are stamped with;
 * `modules` its modules; `failOnce` a write method that throws its first call (`issues` instead: the
 * inbox's list of issues, failing as Plane's 500 does, with a body); `failAfter` a method whose first
 * call does its work, writes included, then throws, as a lost answer does. Writes are logged. */
function boardOf(seed) {
  const log = [];
  let failing = seed.failOnce;
  let lost = seed.failAfter;
  let n = 0;
  let limitCalls = 0;
  const id = (p) => `${p}-${++n}`;
  const projects = [{ id: 'p-acme', name: 'acme', identifier: 'ACME' }];
  const states = { 'p-acme': SPEC.map((s) => ({ id: `s-acme-${s.name}`, name: s.name, group: s.group, color: s.color })) };
  const labels = { 'p-acme': [], 'p-sugest': [] };
  const modules = (seed.modules ?? ['aprende']).map((m) => ({ id: `m-${m}`, name: m }));
  const modIssues = {};
  const comments = {};
  const linked = {};
  const issues = { 'p-acme': [], 'p-sugest': [] };
  const addInbox = (withStates) => {
    projects.push({ id: 'p-sugest', name: 'Suggestions', identifier: 'SUGEST' });
    const names = withStates ? ['Suggested', 'Refine', 'Cancelled'] : Object.keys(GROUPS);
    states['p-sugest'] = names.map((name) => ({ id: `s-sugest-${name}`, name, group: GROUPS[name] ?? { Suggested: 'backlog', Refine: 'unstarted' }[name], color: '#000000', default: name === (withStates ? 'Suggested' : 'Backlog') }));
  };
  if (seed.inboxMade !== false) addInbox(true);
  const moves = {};
  if ((seed.issues ?? []).some((i) => i.bug)) labels['p-acme'].push({ id: 'l-bug', name: 'bug' });
  if ((seed.issues ?? []).some((i) => i.wait)) labels['p-acme'].push({ id: 'l-wait', name: 'waits-release' });
  if ((seed.issues ?? []).some((i) => i.feature)) labels['p-acme'].push({ id: 'l-feature', name: 'feature' });
  if ((seed.issues ?? []).some((i) => i.hold)) labels['p-acme'].push({ id: 'l-hold', name: 'on-hold' });
  for (const i of seed.issues ?? []) {
    issues['p-acme'].push({
      id: `i-acme-${i.seq}`, name: i.name ?? `issue ${i.seq}`, sequence_id: i.seq, state: `s-acme-${i.state ?? 'Backlog'}`, priority: i.priority ?? 'none', project: 'p-acme',
      created_at: i.created, description_html: i.html, parent: i.parent ? `i-acme-${i.parent}` : undefined, completed_at: i.completed, updated_at: i.updated ?? '2026-11-01T00:00:00Z', labels: [...(i.bug ? ['l-bug'] : []), ...(i.wait ? ['l-wait'] : []), ...(i.feature ? ['l-feature'] : []), ...(i.hold ? ['l-hold'] : [])],
    });
    moves[`i-acme-${i.seq}`] = [...(i.ready ? [{ to: 's-acme-Ready', at: i.ready }] : []), ...(i.moves ?? []).map((m) => ({ to: `s-acme-${m.state}`, at: m.at, ...(m.from ? { from: `s-acme-${m.from}` } : {}) }))];
    if (i.comments) comments[`i-acme-${i.seq}`] = i.comments.map((c) => ({ ...c }));
    if (i.module) (modIssues[i.module] ??= []).push(`i-acme-${i.seq}`);
    for (const url of i.links ?? []) (linked[`i-acme-${i.seq}`] ??= []).push({ url });
  }
  for (const i of seed.items ?? []) {
    issues['p-sugest'].push({ id: `i-sugest-${i.seq}`, name: i.title, sequence_id: i.seq, state: `s-sugest-${i.state ?? 'Suggested'}`, priority: 'none', description_html: i.html, created_at: i.created, project: 'p-sugest' });
    comments[`i-sugest-${i.seq}`] = (i.comments ?? []).map((html) => ({ html, at: i.created }));
  }
  const write = (what, ...rest) => {
    if (failing === what) { failing = null; throw new Error(`${what} failed once`); }
    log.push([what, ...rest].join(' '));
  };
  const light = (i, full) => (full ? { ...i } : { id: i.id, name: i.name, sequence_id: i.sequence_id, state: i.state, priority: i.priority, created_at: i.created_at, parent: i.parent, completed_at: i.completed_at, updated_at: i.updated_at, labels: i.labels });
  const byId = (p) => projects.find((x) => x.id === p);
  const sync = {
    projects: () => projects.map((p) => ({ ...p })),
    createProject: (name, identifier) => { write('createProject', identifier); addInbox(false); return { id: 'p-sugest', name }; },
    enableFeatures: () => {},
    states: (p) => (states[p] ?? []).map((s) => ({ ...s })),
    createState: (p, s) => { write('createState', s.name); states[p].push({ id: id('s'), name: s.name, group: s.group, color: s.color }); },
    updateState: (p, sid, f) => { write('updateState', sid); Object.assign(states[p].find((s) => s.id === sid), f); },
    setDefaultState: (p, sid) => { write('setDefaultState', states[p].find((s) => s.id === sid).name); for (const s of states[p]) s.default = s.id === sid; },
    labels: (p) => (labels[p] ?? []).map((l) => ({ ...l })),
    createLabel: (p, name) => { write('createLabel', name); const l = { id: id('l'), name }; labels[p].push(l); return l; },
    modules: () => modules.map((m) => ({ ...m })),
    addToModule: (_p, m, ids) => { write('addToModule', modules.find((x) => x.id === m).name); (modIssues[modules.find((x) => x.id === m).name] ??= []).push(...ids); },
    modulesByIssue: () => {
      const by = new Map();
      for (const [m, ids] of Object.entries(modIssues)) for (const i of ids) by.set(i, [...(by.get(i) ?? []), m]);
      return by;
    },
    issues: (p, l = false) => {
      if (p === 'p-sugest' && failing === 'issues') { failing = null; throw new Error('plane GET /workspaces/acme/projects/p-sugest/issues/?per_page=100: 500 {"secret":"the body"}'); }
      return (issues[p] ?? []).map((i) => light(i, !l));
    },
    issue: (key) => {
      for (const p of projects) {
        const hit = (issues[p.id] ?? []).find((i) => `${p.identifier}-${i.sequence_id}` === key);
        if (hit) return { ...hit };
      }
      throw new Error(`plane GET /workspaces/acme/issues/${key}/: 404 {"detail":"Not found."}`);
    },
    createIssue: (p, f) => {
      write('createIssue', f.name);
      const made = { id: id('i'), name: f.name, sequence_id: issues[p].length + 100, state: f.state, priority: f.priority, description_html: f.description_html, labels: f.labels, project: p };
      issues[p].push(made);
      return { ...made };
    },
    comment: (_p, iid, html) => { write('comment', iid); (comments[iid] ??= []).push({ html, at: seed.now ?? '2026-11-16T00:00:00Z' }); },
    comments: (_p, iid) => (comments[iid] ?? []).map((c) => ({ ...c })),
    setLabels: (p, iid, labels) => { const hit = issues[p].find((i) => i.id === iid); write('setLabels', `${byId(p).identifier}-${hit.sequence_id}`, labels.join(',')); hit.labels = [...labels]; },
    stateMoves: (_p, iid) => {
      if (seed.limitAfter !== undefined && ++limitCalls > seed.limitAfter) throw new Error('plane GET /activities/?per_page=100: 429 {"error_code":5900,"error_message":"RATE_LIMIT_EXCEEDED"}');
      if (seed.failMoves || (seed.failMovesFor ?? []).includes(Number(iid.replace('i-acme-', '')))) throw new Error('plane GET activities: 500');
      return (moves[iid] ?? []).map((m) => ({ ...m }));
    },
    moveIssue: (p, iid, state) => {
      const hit = issues[p].find((i) => i.id === iid);
      write('moveIssue', `${byId(p).identifier}-${hit.sequence_id}`, states[p].find((s) => s.id === state).name);
      hit.state = state;
      return { ...hit };
    },
    links: (_p, iid) => {
      if (seed.failLinks) throw new Error('plane GET links: 500');
      return [...(seed.links?.[iid] ?? []).map((url) => ({ url })), ...(linked[iid] ?? []).map((l) => ({ ...l }))];
    },
    link: (_p, iid, url) => { write('link', iid, url); (linked[iid] ??= []).push({ url }); },
    // The cycle calls are logged too: a case can say that none was made.
    cycles: () => { write('cycles'); return (seed.cycles ?? []).map((c, n) => ({ id: `c-${n}`, name: c.name })); },
    cycleIssues: (_p, c) => { write('cycleIssues'); return issues['p-acme'].filter((i) => (seed.cycles?.[Number(c.slice(2))]?.issues ?? []).includes(i.sequence_id)).map((i) => ({ ...i })); },
    addToCycle: () => write('addToCycle'),
    createCycle: () => { write('createCycle'); return { id: 'c-1', name: 'x' }; },
  };
  // Each call answers as a board's does: late, and a failure as a rejection.
  // Every request the board serves is counted by method (a status case bounds them).
  const served = {};
  const board = Object.fromEntries(Object.entries(sync).map(([k, f]) => [k, (...a) => Promise.resolve().then(() => {
    served[k] = (served[k] ?? 0) + 1;
    const r = f(...a);
    if (lost === k) { lost = null; throw new Error(`${k} answer lost`); }
    return r;
  })]));
  const take = () => log.splice(0, log.length);
  return { board, take, served, moves, projects, states, issues, comments, modIssues, labels, byId, inboxId: () => projects.find((p) => p.identifier === 'SUGEST')?.id };
}

/** The inbox's status as `status` prints it: the JSON and its lines (null when the flow has no inbox). */
export async function status(seed, now) {
  const f = boardOf(seed);
  const flow = flowOf(seed);
  const names = (await f.board.issues('p-acme', true)).map((i) => i.name);
  const s = await inboxStatus(f.board, flow, f.inboxId(), names, new Date(now));
  return s && { ...s, lines: suggestionLines(s, flow) };
}

/** `suggestion`'s read of an item: what `show` answers. */
export async function shown(seed, key) {
  const f = boardOf(seed);
  return await show(f.board, flowOf(seed), f.inboxId(), key);
}

/** `approve` run `runs` times on the seed's board: each run's message (or the error it threw), its
 * writes, and, after the last, the issues of the board it made and the item's comments. */
export async function approveRuns(seed, key, runs = 1) {
  const f = boardOf(seed);
  const flow = flowOf(seed);
  const out = [];
  for (let r = 0; r < runs; r++) {
    let said;
    try {
      const a = await approve(f.board, flow, 'p-acme', f.inboxId(), key);
      said = { ok: a.ok, message: a.message };
    } catch (e) {
      said = { ok: false, message: `threw: ${e.message}` };
    }
    out.push({ ...said, writes: f.take() });
  }
  const item = await f.board.issue(key).catch(() => null);
  return {
    runs: out,
    filed: f.issues['p-acme'].filter((i) => i.sequence_id >= 100).map((i) => ({ name: i.name, body: i.description_html, labels: i.labels, state: i.state, priority: i.priority, modules: Object.entries(f.modIssues).filter(([, ids]) => ids.includes(i.id)).map(([m]) => m) })),
    comments: item ? (f.comments[item.id] ?? []).map((c) => c.html) : [],
  };
}

/** The inbox's connect steps run `runs` times: each run's outcomes (step: state) and writes. */
export async function connectRuns(seed, runs = 1) {
  const f = boardOf(seed);
  const flow = flowOf(seed);
  const steps = inboxSteps(flow, () => Promise.resolve(f.board));
  const out = [];
  for (let r = 0; r < runs; r++) {
    const o = await run.connect(steps);
    out.push({ states: Object.fromEntries(o.map((x) => [x.step, x.state])), writes: f.take() });
  }
  return { runs: out, projects: f.projects.map((p) => p.identifier), states: (f.states['p-sugest'] ?? []).map((s) => `${s.name}${s.default ? '*' : ''}`) };
}

const DEFAULT_NOW = '2026-11-17T15:00:00Z';

/** `pull` run `n` times for a lane on the seed's board: the key each run started (or what it said when
 * it started none), every line each run said (the factory's submit line among them), and every write the
 * board logged. */
export async function pulls(seed, lane, n, session = undefined) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const flow = flowOf(seed);
  const now = new Date(seed.now);
  const ctx = await contextOf(f.board, flow, 'p-acme', true, seed.reading ?? null);
  const started = [];
  const lines = [];
  let error = null;
  try {
    for (let r = 0; r < n; r++) {
      const o = await pullIssue(f.board, ctx, lane, { now: () => now, nonce: 'nonce-aaaa', session });
      lines.push(o.lines);
      started.push(o.outcome === 'started' ? o.lines[o.lines.length - 1].split(' ')[0] : o.outcome);
    }
  } catch (e) {
    error = e.message;
  }
  const said = Object.values(f.comments).flat().map((c) => c.html).filter((h) => h.includes('→'));
  return { started, lines, error, said, writes: f.take(), requests: Object.values(f.served).reduce((a, b) => a + b, 0), activity: f.served.stateMoves ?? 0 };
}

/** `wait` of one issue on the seed's board (devflow/queue.ts wait) under a fake GitHub: `gh` `{repo, repoError, merged, open}` says the repository's name (acme/repo),
 * the error `gh repo view` fails with, whether the pull request is merged, and which linked ones are still open (`open`, a list of addresses). What it said, the error, the issue's state and
 * labels afterwards, the addresses linked to it and every write the board logged. */
export async function waited(seed, key, url, gh = {}) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const ctx = await contextOf(f.board, flowOf(seed), 'p-acme');
  const fake = { repo: () => (gh.repoError ? Promise.reject(new Error(gh.repoError)) : Promise.resolve(gh.repo ?? 'acme/repo')), merged: () => Promise.resolve(gh.merged ?? true), open: (u) => Promise.resolve((gh.open ?? []).includes(u)) };
  let lines = [];
  let error = null;
  try {
    lines = await waitIssue(f.board, ctx, key, url, fake);
  } catch (e) {
    error = e.message;
  }
  const hit = f.issues['p-acme'].find((i) => `ACME-${i.sequence_id}` === key);
  const state = f.states['p-acme'].find((s) => s.id === hit.state).name;
  const links = (await f.board.links('p-acme', hit.id)).map((l) => l.url);
  return { lines, error, state, labels: hit.labels, links, said: (f.comments[hit.id] ?? []).map((c) => c.html), writes: f.take() };
}

/** `restore` of one issue on the seed's board (devflow/queue.ts restore), `why` the owner's reason: what it said, the error, the issue's state afterwards, what it commented and every write the board logged. */
export async function restored(seed, key, why = '') {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const ctx = await contextOf(f.board, flowOf(seed), 'p-acme');
  let lines = [];
  let error = null;
  try {
    lines = await restoreIssue(f.board, ctx, key, why);
  } catch (e) {
    error = e.message;
  }
  const hit = f.issues['p-acme'].find((i) => `ACME-${i.sequence_id}` === key);
  const state = f.states['p-acme'].find((s) => s.id === hit.state).name;
  return { lines, error, state, said: (f.comments[hit.id] ?? []).map((c) => c.html), writes: f.take() };
}

/** `start` of one issue on the seed's board: what it answered and every write the board logged. */
export async function starts(seed, key, claim = false, session = undefined) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const ctx = await contextOf(f.board, flowOf(seed), 'p-acme', true, seed.reading ?? null);
  let error = null;
  let o = {};
  try {
    o = await startIssue(f.board, ctx, key, { claim, now: () => new Date(seed.now), nonce: 'nonce-aaaa', session });
  } catch (e) {
    error = e.message;
  }
  const said = Object.values(f.comments).flat().map((c) => c.html).filter((h) => h.includes('→'));
  return { outcome: o.outcome, message: o.message, error, said, writes: f.take() };
}

/** The flow verb's work (devflow/queue.ts flowStatus) `runs` times on the seed's board with a read cache kept between runs:
 * each run's lines, stats and transitions, and the activity reads it made (the cache's saving). `days` is the window. */
export async function flowRuns(seed, days = 7, runs = 1, opts = {}) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const ctx = await contextOf(f.board, flowOf(seed), 'p-acme');
  const kept = new Map(Object.entries(opts.kept ?? {}));
  const cache = { get: (k) => kept.get(k), set: (k, v) => kept.set(k, v), save: () => {} };
  const sleeps = [];
  const out = [];
  for (let r = 0; r < runs; r++) {
    delete f.served.stateMoves;
    const all = await f.board.issues('p-acme', true);
    const res = await flowStatus(f.board, ctx, all, new Date(seed.now), days, cache, { ms: opts.paceMs ?? 0, sleep: (ms) => { sleeps.push(ms); return Promise.resolve(); }, now: () => 0 });
    out.push({ ...res, activity: f.served.stateMoves ?? 0, sleeps: sleeps.splice(0) });
  }
  return out;
}

/** The quotes of `sources` `[{file, quote}]` that their file does not hold word for word: a `pronto:` file is
 * another repository's and is not read; the others are read from this repository's root. */
export function quotesMissing(sources) {
  const root = new URL('../../', import.meta.url);
  return renderQuotesMissing(sources, (file) => {
    if (file.startsWith('pronto:')) return undefined;
    if (!pathOk(file)) return { why: 'a path must stay inside its repository' };
    try {
      return Deno.readTextFileSync(new URL(file, root));
    } catch {
      return null;
    }
  });
}

/** `renderQuotesMissing` over `files` `{file: text | null}`; a file not in it is left unchecked. */
export function quotesMissingIn(sources, files) {
  return renderQuotesMissing(sources, (file) => files[file]);
}

/** The quotes of every source of workflow.json (`quotesOf`) that this repository's files do not hold. */
export function workflowQuotesMissing() {
  return quotesMissing(quotesOf(workflowJson()));
}

/** Whether `exported` (the workflow as the unit package evaluates it) is the committed workflow.json, key order aside. */
export function workflowJsonSame(exported) {
  const canon = (v) => (Array.isArray(v) ? v.map(canon) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, canon(v[k])])) : v);
  return JSON.stringify(canon(exported)) === JSON.stringify(canon(workflowJson()));
}

/** Whether devflow/workflow.md is what `workflowFull` renders from workflow.json. */
export function workflowMdDrift() {
  const file = Deno.readTextFileSync(new URL('../../devflow/workflow.md', import.meta.url));
  return { same: file === workflowFull(workflowJson()) };
}

/** Whether devflow/pr-machine.md is what `prDiagram` renders from the PR machine (workflow_pr.json). */
export function prDiagramDrift() {
  const file = Deno.readTextFileSync(new URL('../../devflow/pr-machine.md', import.meta.url));
  return { same: file === prDiagram(prMachine()) };
}

/** The mermaid of the PR machine against its states: one `s<i>` node for each state, in order, named and classed by its actor; the chain of diamonds `d<i>` in the
 * same order (the first from `start`, each next from the one before on `no`, the last state straight from the last diamond on `no`); and each diamond's guards (`guardText` of the state's `when`, joined by ` | `, escaped here on its own). */
export function prDiagramShape() {
  const m = prMachine();
  const text = prDiagram(m);
  const lines = text.split('\n');
  const n = m.states.length;
  const esc = (x) => x.replace(/#/g, '#35;').replace(/"/g, '#quot;').replace(/</g, '#lt;').replace(/>/g, '#gt;').replace(/\|/g, '#124;').replace(/\{/g, '#123;').replace(/\}/g, '#125;');
  const nodes = m.states.map((s, i) => lines.some((l) => l.startsWith(`  s${i}["`) && l.includes(`${s.name}<br/>${s.actor}"]:::${s.actor}`)));
  const chain = lines.filter((l) => /^ {2}(start|d\d+)( -- no)? --> d\d+\{/.test(l)).map((l) => /--> (d\d+)\{/.exec(l)[1]);
  const yes = lines.filter((l) => / -- yes --> s\d+$/.test(l)).map((l) => l.trim());
  const last = lines.filter((l) => l.includes(` -- no --> s${n - 1}`));
  const fences = lines.filter((l) => l === '```mermaid' || l === '```').length;
  return {
    states: n,
    allNodes: nodes.every(Boolean),
    nodeLines: lines.filter((l) => /^ {2}s\d+\["/.test(l)).length,
    chain: chain.join(','),
    wantChain: Array.from({ length: n - 1 }, (_, i) => `d${i}`).join(','),
    yes: yes.length === n - 1 && yes.every((l, i) => l === `d${i} -- yes --> s${i}`),
    last: last.length === 1 && last[0].trim() === `d${n - 2} -- no --> s${n - 1}`,
    fences,
    heading: lines.includes('flowchart TD'),
    noStepFactsUnderStates: !lines.some((l) => /^ {2}n\d+\[/.test(l) && m.stepFacts.some((f) => l.split('"')[1].split('<br/>').some((x) => x.split(' ')[0] === f))),
    stepFactsNote: lines.includes(`  steps["any open state: ${m.stepFacts.join(', ')}"]:::note`),
    guards: m.states.slice(0, -1).every((s, i) => lines.some((l) => l.startsWith(`  ${i === 0 ? 'start --> ' : `d${i - 1} -- no --> `}d${i}{`) && l.endsWith(`{"${esc(s.when.map(guardText).join(' | '))}"}`))),
    stepFactsOnce: lines.filter((l) => l.startsWith('  steps["any open state: ')).length === 1,
  };
}

/** Whether devflow/journey.md is what `journeyDiagram` renders from workflow.json. */
export function journeyDrift() {
  const file = Deno.readTextFileSync(new URL('../../devflow/journey.md', import.meta.url));
  return { same: file === journeyDiagram(workflowJson()) };
}

/** The `implementing` sub-machine of the lane: its step names in order, each step's actor, `when` and source present, every `next` a step, the steps in --full, the compact line, and the journey's inner states and edges. */
export function implementingSteps() {
  const w = workflowJson();
  const st = w.lane.states.implementing;
  const names = Object.keys(st.steps);
  const j = journeyDiagram(w).split('\n');
  const full = workflowFull(w);
  const compact = workflowMd(w);
  const idOf = (n) => `Lane_implementing_${n.replace(/[^A-Za-z0-9]/g, '_')}`;
  return {
    order: names.join(','),
    noSrc: names.filter((n) => !st.steps[n].src || !(st.steps[n].src.quote ?? st.steps[n].src.says)).length,
    noActor: names.filter((n) => !st.steps[n].actor || !st.steps[n].when).length,
    badNext: names.filter((n) => st.steps[n].next.some((x) => !names.includes(x))).length,
    exits: st.stepExits.join(','),
    inFull: names.filter((n) => !full.includes(`**${n}** (`)).length,
    compactLine: compact.includes(`Implementing steps: ${names.join(', ')};`),
    journeyStates: names.filter((n) => !j.includes(`      state "${n}" as ${idOf(n)}`)).length,
    journeyEdges: names.flatMap((n) => st.steps[n].next.map((x) => `      ${idOf(n)} --> ${idOf(x)}`)).filter((l) => !j.includes(l)).length,
    journeyEntry: j.includes(`      [*] --> ${idOf(names[0])}`),
    journeyExit: names.filter((n) => st.steps[n].next.length === 0).every((n) => j.includes(`      ${idOf(n)} --> [*]`)) && j.filter((l) => l.endsWith(' --> [*]') && l.startsWith('      Lane_implementing_')).length === 1,
    journeyComposite: j.includes('    state Lane_implementing {'),
  };
}

/** The journey against workflow.json: a state for each issue state (the machine's `issue.moves` states and ends), each of the three done kinds named in the legend and on a transition into
 * `done`, a state for each lane and release state, the pull request one state with a note of its guards in order and no inner arrow, one transition for each pair, `done` the only state to the end, each cross link's keys present in the JSON, and `journeyDiagram` refusing a JSON that lacks one. */
export function journeyShape() {
  const w = workflowJson();
  const text = journeyDiagram(w);
  const lines = text.split('\n');
  const has = (l) => lines.includes(l);
  const idOf = (p, n) => `${p}_${n.replace(/[^A-Za-z0-9]/g, '_')}`;
  const comps = w.journey.composites;
  const inner = (c) => (c.machine && !Array.isArray(w[c.machine].states) ? Object.keys(w[c.machine].states) : []);
  const broken = JSON.parse(JSON.stringify(w));
  delete broken.release.states;
  let threw = false;
  try {
    journeyDiagram(broken);
  } catch (e) {
    threw = /release\.states/.test(e.message);
  }
  const edgeLines = lines.filter((l) => /^ {2}\w+ --> \w+: /.test(l));
  const intoDone = edgeLines.filter((l) => / --> i_done: /.test(l));
  const ids = lines.filter((l) => /^ *state "/.test(l)).map((l) => /as (\w+)$/.exec(l)[1]);
  const kindLabel = (k) => w.issue.doneKinds[k] && (k === 'flip' ? 'flipped' : `${k === 'merge' ? 'merged' : 'released'} (${k})`);
  return {
    fences: lines.filter((l) => l === '```mermaid' || l === '```').length,
    stateDiagram: has('stateDiagram-v2'),
    issueStates: w.issue.roles.filter((n) => !has(`  state "${n}" as i_${n}`)),
    doneKinds: Object.keys(w.issue.doneKinds).filter((k) => !text.includes(`- **${k}**: ${w.issue.doneKinds[k].says}`) || !intoDone.some((l) => l.split(': ')[1].split(' / ').includes(kindLabel(k)))),
    flipEnds: intoDone.some((l) => l.includes('flipped')),
    innerMissing: comps.flatMap((c) => inner(c).filter((n) => !has(`    state "${n}" as ${idOf(c.id, n)}`))),
    innerEdges: comps.flatMap((c) => inner(c).flatMap((n) => (w[c.machine].states[n].next ?? []).map((m) => `    ${idOf(c.id, n)} --> ${idOf(c.id, m)}`))).filter((l) => !has(l)),
    idsUnique: ids.length === new Set(ids).size,
    compMissing: comps.filter((c) => !has(`  state "${c.label}" as ${c.id}`)).map((c) => c.id),
    prNote: w.pr.states.length > 0 && has(`    guards, first that holds: ${w.pr.states.map((s) => s.name).join(', ')}`) && has('    detail: pr-machine.md'),
    prInner: lines.filter((l) => /PullRequest_/.test(l)).length,
    boardMoves: w.journey.boardMoves.filter((m) => !lines.some((l) => l.endsWith(`i_${m.from} --> i_${m.to}: ${m.says}`))).length,
    oneEdgePerPair: edgeLines.length - new Set(edgeLines.map((l) => l.split(': ')[0])).size === 0,
    flipOut: lines.filter((l) => /^ {2}Flip --> /.test(l)),
    doneOut: lines.filter((l) => /^ {2}i_done --> /.test(l)),
    links: w.journey.links.length,
    linksMissing: w.journey.links.filter((l) => l.keys.some((k) => k.split('.').reduce((x, q) => (x == null ? undefined : x[q]), w) === undefined)).length,
    threw,
    heading: lines[0] === '# The journey of a piece of work',
    link: text.includes('(pr-machine.md)'),
  };
}

/** The compact section against the machines: its words; the exact `States:` line of each machine; and, inside each
 * machine's own `### ` section only, every rule, prohibition and PR check it lacks (its `short`, else its whole text
 * without parentheticals); the Owner ask line's marker, settle, kinds and never-asked list; the intro's commands; a
 * source quote; every `short` not shorter than its text; and whether `blockOf` accepts it inside a text. */
export function workflowMdCompact() {
  const w = workflowJson();
  const md = workflowMd(w);
  const lines = md.split('\n');
  const section = (title) => {
    const at = lines.findIndex((l) => l === `### ${title}`);
    const end = lines.findIndex((l, n) => n > at && /^### |<!-- devflow:workflow end -->/.test(l));
    return lines.slice(at, end).join('\n');
  };
  const names = (s) => (Array.isArray(s) ? s.map((x) => x.name) : Object.keys(s));
  const r = w.release;
  const a = w.notify.ownerAsk;
  const machines = [
    ['Issue', w.issue, w.issue.rules, []],
    ['Queue', w.queue, w.queue.rules, []],
    ["Lane (one session's turn)", w.lane, w.lane.rules, w.lane.forbid],
    ['Pull request', w.pr, w.pr.before, w.pr.forbid],
    ['Release', r, [...r.rules, r.driver, ...r.record.rules], r.forbid],
    ['Bisect of a failed release', r.bisect, [r.bisect.toldOnce, r.bisect.noVerdict], r.bisect.forbid],
    ['Owner asks (notify)', w.notify, [...w.notify.rules, ...a.rules], []],
    ['Incident (Cloud Monitoring)', w.alerts.incident, w.alerts.incident.rules, w.alerts.incident.forbid],
    ['Fingerprint (production error logs)', w.alerts.fingerprint, [], w.alerts.fingerprint.forbid],
  ];
  const stateLines = [`States, in order: ${w.issue.roles.join(' -> ')}. Ends: ${w.issue.dones.join(', ')}.`, ...machines.filter(([, m]) => m.states).map(([, m]) => `States: ${names(m.states).join(', ')}.`)];
  const missing = [];
  const all = [];
  for (const [title, , rules, never] of machines) {
    const body = section(title);
    for (const x of [...rules, ...never]) {
      all.push(x);
      if (!body.includes(x.short ?? x.says)) missing.push(`${title}: ${x.says}`);
    }
  }
  const ask = section('Owner asks (notify)');
  const askMissing = [a.marker, a.settle, ...a.kinds, ...a.never].filter((x) => !ask.includes(x));
  const needles = ['workflow --full', 'why <owner/repo>#<n> | <KEY>', 'pronto-devflow flow <repo>', 'prstate <owner/repo>#<n>'];
  const needed = [
    ['Pull request', 'automerge enforces none of them'], ['Pull request', 'before it arms the merge'], ['Pull request', 'recorded for this head'],
    ['Release', 'once it is on main and its run releases it'], ['Release', 'the owner pauses release-cron'], ['Release', 'filed as a P1 bug'], ['Release', '(no RETRY_FAILED)'], ['Release', 'check which revision is serving'],
    ['Owner asks (notify)', 'never waits for an answer'], ["Lane (one session's turn)", 'until it is green'], ['Incident (Cloud Monitoring)', 'does not close its issue'], ['Incident (Cloud Monitoring)', 'is filed again once a complete run has seen it clear'], ['Owner asks (notify)', 'never on an agent'], ['Owner asks (notify)', "their exact words"], ['Pull request', 'even when every other check passed'],
  ];
  return {
    under: md.split(/\s+/).filter(Boolean).length < 1650,
    missingStateLines: stateLines.filter((l) => !lines.includes(l)),
    missing,
    askMissing,
    missingChecks: w.pr.before.map((b) => b.name).filter((n) => !section('Pull request').includes(`- ${n}: `)),
    longShorts: [...all, ...w.pr.states.filter((s) => s.short).map((s) => ({ short: s.short, says: s.says }))].filter((x) => x.short && x.short.split(/\s+/).length >= x.says.split(/\s+/).length).map((x) => x.says),
    missingNeedles: [...needles.filter((n) => !md.includes(n)), ...needed.filter(([s, n]) => !section(s).includes(n)).map(([s, n]) => `${s}: ${n}`)],
    cites: /\(pronto-plugins:|\(owner, |: "/.test(md),
    accepted: blockOf(`before\n${md}after\n`) === md,
    fullHeader: workflowFull(w).split('\n')[1].includes('workflow --full'),
  };
}

/** The first two and last lines of the rendered section. */
export function workflowMdShape() {
  const lines = workflowMd(workflowJson()).trimEnd().split('\n');
  return { first: lines[0], second: lines[1], last: lines[lines.length - 1] };
}

/** The `pronto:docs/history/agent-rules.md` quotes of workflow.json checked against an AGENTS.md that holds nothing but the generated
 * block (which quotes them all), plus `extra`: how many there are, how many are missing, and the block's own checks. */
export function quotesInOwnBlock(extra) {
  const block = workflowFull(workflowJson());
  const mine = quotesOf(workflowJson()).filter((s) => s.file === 'pronto:docs/history/agent-rules.md');
  const missing = renderQuotesMissing(mine, () => block);
  const withExtra = renderQuotesMissing([{ file: 'pronto:docs/history/agent-rules.md', quote: extra }], () => `before\n${block}after ${extra}\n`);
  return { quotes: mine.length > 0, allMissing: missing.length === mine.length, extraFound: withExtra.length === 0, blockHolds: block.includes(mine[0].quote) };
}

/** `blockOf` and `withoutBlock` on a text: the block's first line (or null), whether it throws, and what is left. */
export function blocksIn(text) {
  let block;
  let threw = false;
  try {
    block = blockOf(text);
  } catch {
    threw = true;
  }
  return { first: block ? block.split('\n')[0] : null, threw, rest: withoutBlock(text) };
}

/** The strings of `needles` that `flowHtml(data, opts)` does not hold, and whether it holds a script or an external asset. */
export function flowHtmlChecks(data, opts, needles) {
  const html = flowHtml(data, opts);
  return { missing: needles.filter((n) => !html.includes(n)), script: /<script|src=|href=|@import|url\(/i.test(html) };
}

/** `file` on the seed's board: what it answered, its writes, and the state and labels of what it made. */
export async function filed(seed, flags) {
  const f = boardOf(seed);
  const flow = flowOf(seed);
  const ctx = await contextOf(f.board, flow, 'p-acme', false);
  const r = await fileIssue(f.board, ctx, flags);
  const made = f.issues['p-acme'].find((i) => i.sequence_id >= 100);
  return { ...r, writes: f.take(), priority: made.priority, labels: made.labels, madeState: ctx.stateName(made.state) };
}

/** `status` as the verb runs it (devflow/queue.ts status), `runs` times on one board with the cache the verb
 * keeps between runs; the git and gh probes answer nothing. Each run: the lines printed in order, the JSON,
 * the failures, every request the board served (and its activity and links reads among them), the writes and the pull request addresses it asked `pr` about. The seed's `links` `{issue id: [urls]}` are the board's links, `prRead` `{url: what prStateOf says}` (a url
 * not in it reads as not open) and `commit` the newest commit time of every key. */
export async function statusRuns(seed, runs = 1) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const flow = { ...flowOf(seed), prs: { repos: MCP_REPOS, idleHours: 24, leadMerges: [], checks: { ci: 'ci', gate: 'gate', codex: [] } } };
  const asked = [];
  const kept = new Map();
  const cache = { get: (k) => kept.get(k), set: (k, v) => kept.set(k, v), save: () => {} };
  const out = [];
  for (let r = 0; r < runs; r++) {
    for (const k of Object.keys(f.served)) delete f.served[k];
    const lines = [];
    const res = await statusOf(f.board, flow, 'p-acme', {
      now: () => new Date(seed.nows?.[r] ?? seed.now), cache, flowLine: () => seed.flowLine ?? null, inbox: f.inboxId(), usage: seed.reading ?? null, pr: (url) => { asked.push(url); return Promise.resolve(seed.prRead?.[url] ?? { read: true, pr: null }); }, lastCommit: () => Promise.resolve(seed.commit ?? null), print: (l) => lines.push(l),
    });
    for (const t of (seed.touches ?? []).filter((x) => x.after === r)) {
      const i = f.issues['p-acme'].find((x) => x.sequence_id === t.seq);
      i.state = `s-acme-${t.state}`;
      i.updated_at = t.updated;
      if (t.move) f.moves[i.id].push({ to: `s-acme-${t.move.state}`, at: t.move.at });
    }
    out.push({ lines, json: res.json, failures: res.failures, requests: Object.values(f.served).reduce((a, b) => a + b, 0), activity: f.served.stateMoves ?? 0, links: f.served.links ?? 0, reads: f.served.comments ?? 0, writes: f.take(), asked: [...asked] });
    asked.length = 0;
  }
  return out;
}

/** The alerts verb (devflow/alerts.ts) `runs` times on the seed's board over a fake Cloud Monitoring: `pages` are the alerts of each page
 * of its answer (`nextPageToken` links them). The seed's `status` makes every GET answer that status, `flaky` the first a 503,
 * `endless` every page link to a next one, `noToken` the token fail, `projects` and `pagesBy`/`statusBy` (by project) several projects, `kept` the state kept before, `budgetMs` the read budget, `failSecondCreate` the board failing at the second issue, `dryRun` and `onlyNew` the verb's flags. Each run: the lines
 * printed and the board's writes; then the GETs made (`page n`), the issues the board holds that the verb made and the state kept. */
export async function alertsRuns(seed, allPages, runs = 1) {
  let pages = allPages;
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const flow = flowOf({ ...seed, suggestions: false });
  flow.alerts = {
    projects: seed.projects ?? ['demo-proj'], flapOpens: 3, flapCloseMin: 30, staleHours: 24, apps: { battlechess: 'aprende', 'bonk-chess': 'aprende' },
    sources: [{ prefix: 'Bonk Chess: ', cue: 'apps/brawl-chess/journeys_plugin.cue' }, { prefix: 'Synthetic journeys: ', cue: 'tools/machine/synthetic.cue' }, { prefix: '', cue: 'infra/gcp/prodwatch.cue' }],
    priority: { outage: 'urgent', flapping: 'high', stale: 'medium' },
  };
  let kept = [...(seed.kept ?? [])];
  const requests = [];
  if (seed.failSecondCreate) {
    const create = f.board.createIssue;
    let made = 0;
    f.board.createIssue = (...a) => (++made > 1 ? Promise.reject(new Error('the board is down')) : create(...a));
  }
  let failed = false;
  const answer = (status, body) => Promise.resolve({ ok: status < 300, status, json: () => Promise.resolve(body) });
  const fetcher = (url) => {
    const u = new URL(url);
    const project = u.pathname.split('/')[3];
    const token = u.searchParams.get('pageToken');
    const n = token ? Number(token.slice(1)) : 0;
    requests.push(`page ${n + 1}`);
    const status = seed.statusBy?.[project] ?? seed.status;
    pages = seed.pagesBy?.[project] ?? allPages;
    if (status) return answer(status, { error: { message: status === 403 ? 'Permission denied' : 'Backend error' } });
    if (seed.flaky && !failed) { failed = true; return answer(503, { error: { message: 'unavailable' } }); }
    return answer(200, { alerts: pages[n] ?? [], ...(seed.endless || n + 1 < pages.length ? { nextPageToken: `t${n + 1}` } : {}) });
  };
  const out = [];
  for (let r = 0; r < runs; r++) {
    const run = await watchAlerts(flow, { board: f.board, project: 'p-acme' }, new Date(seed.now), {
      dryRun: !!seed.dryRun,
      io: {
        fetch: fetcher, sleep: () => Promise.resolve(), lock: (fn) => fn(), budgetMs: seed.budgetMs,
        token: () => (seed.noToken ? Promise.reject(new Error('no access token: gcloud auth print-access-token failed')) : Promise.resolve('test-token')),
        state: { read: () => [...kept], write: (keys) => { kept = [...keys]; } },
      },
    });
    out.push({ lines: alertLines(run, !!seed.onlyNew), writes: f.take() });
  }
  const stateName = (id) => f.states['p-acme'].find((s) => s.id === id)?.name;
  return {
    runs: out,
    requests,
    state: kept,
    filed: f.issues['p-acme'].filter((i) => i.sequence_id >= 100).map((i) => ({ name: i.name, body: i.description_html, priority: i.priority, labels: i.labels, state: stateName(i.state) })),
  };
}

/** The `next:` line `why` ends with and the one `prstate` prints, for the pull request `view` (gh's JSON with its `comments`) read with `opts`
 * (flow.js prFactsOf): FLOW-4 says they are the same line. `{why, prstate, equal}`. */
export function whyNextIsPrstates(view, opts) {
  const pr = prFactsOf(view, opts);
  const nexts = (lines) => lines.filter((l) => l.startsWith('  next:'));
  const why = nexts(whyPrLines(opts.repo, 1, pr));
  const prstate = nexts(prLines(opts.repo, 1, pr));
  return { why, prstate, equal: JSON.stringify(why) === JSON.stringify(prstate) };
}

/** The events of `timeline` replayed twice: whether the two runs are the same, how many events, and the last state. */
export function replayTwice(timeline) {
  const a = prReplay(timeline);
  const b = prReplay(structuredClone(timeline));
  return { same: JSON.stringify(a) === JSON.stringify(b), count: a.length, last: a.at(-1)?.to ?? null };
}

/** Whether `timeline` with its items reversed, and rotated by `by`, replays to the events it does in the order given. */
export function replayShuffled(timeline, by = 3) {
  const a = prReplay(timeline);
  const items = [...timeline.items].reverse();
  const k = by % items.length;
  const b = prReplay({ ...timeline, items: [...items.slice(k), ...items.slice(0, k)] });
  return { same: JSON.stringify(a) === JSON.stringify(b), count: b.length };
}

/** The states of `events`, in order. */
export const stateOf = (events) => events.map((e) => e.to);

/** Each event's state and the facts it could not say. */
export const unknownOf = (events) => events.map((e) => [e.to, e.unknown ?? []]);

/** Whether the JSON of `value` holds `needle`: a case that a reduced timeline keeps no comment text. */
export const jsonHas = (value, needle) => JSON.stringify(value).includes(needle);

/** Whether `exported` (events.cue's `events`, as the unit package evaluates it) is the committed devflow/events.json, key order aside. */
export function eventsJsonSame(exported) {
  const canon = (v) => (Array.isArray(v) ? v.map(canon) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((k) => [k, canon(v[k])])) : v);
  const file = JSON.parse(Deno.readTextFileSync(new URL('../../devflow/events.json', import.meta.url)));
  return JSON.stringify(canon(exported)) === JSON.stringify(canon(file));
}

/** The problems of `events` against events.cue's #PrEvent, checked here for what a case reads (the same keys, shapes and words): none is `[]`. */
export function eventShape(events) {
  const data = JSON.parse(Deno.readTextFileSync(new URL('../../devflow/events.json', import.meta.url)));
  const states = prMachine().states.map((s) => s.name);
  const ints = ['round', 'reviews', 'p2Unfiled', 'greenMin'];
  const facts = [...Object.keys(data.domains), ...ints];
  const kinds = ['push', 'check', 'comment', 'label', 'automerge', 'draft', 'base', 'merge', 'close', 'deadline'];
  const out = [];
  events.forEach((e, i) => {
    const bad = (m) => out.push(`${i}: ${m}`);
    if (e.machine === 'issue' || e.machine === 'release') return shapeOther(e, bad);
    for (const k of Object.keys(e)) if (!['machine', 'id', 'at', 'from', 'to', 'guard', 'head', 'facts', 'unknown', 'src'].includes(k)) bad(`field ${k}`);
    if (e.machine !== 'pr') bad('machine');
    if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+#\d+$/.test(e.id)) bad('id');
    if (!/^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/.test(e.at)) bad('at');
    if (!(e.from === null || states.includes(e.from)) || !states.includes(e.to)) bad('state');
    if (!/^[0-9a-f]{8}$/.test(e.head)) bad('head');
    if (e.guard !== undefined && !(Number.isInteger(e.guard) && e.guard >= 0)) bad('guard');
    for (const [k, v] of Object.entries(e.facts ?? {})) {
      if (!facts.includes(k)) bad(`fact ${k}`);
      else if (ints.includes(k) ? !(Number.isInteger(v) && v >= 0) : !data.domains[k].includes(v)) bad(`fact ${k}=${v}`);
    }
    for (const k of e.unknown ?? []) if (!facts.includes(k) || k in e.facts) bad(`unknown ${k}`);
    if (!kinds.includes(e.src?.kind) || (e.src.ref !== undefined && !/^[A-Za-z0-9 ()_.:#-]{1,64}$/.test(e.src.ref))) bad('src');
  });
  return out;
}

/** The problems of an issue or release event against events.cue's #IssueEvent and #ReleaseEvent (the keys, shapes and words a case reads), reported with `bad`. */
function shapeOther(e, bad) {
  const time = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d+)?Z$/;
  const ref = (r) => r === undefined || /^[A-Za-z0-9 ()_.:#-]{1,64}$/.test(r);
  if (e.machine === 'issue') {
    const roles = [...workflowJson().issue.roles, 'cancelled'];
    for (const k of Object.keys(e)) if (!['machine', 'id', 'at', 'from', 'to', 'facts', 'src'].includes(k)) bad(`field ${k}`);
    if (!/^[A-Z]{2,12}-\d+$/.test(e.id)) bad('id');
    if (!time.test(e.at)) bad('at');
    if (!(e.from === null || roles.includes(e.from)) || !roles.includes(e.to)) bad('role');
    for (const [k, v] of Object.entries(e.facts ?? {})) if (k !== 'lane' || !['engineer', 'SRE', 'architect'].includes(v)) bad(`fact ${k}=${v}`);
    if (!['create', 'move'].includes(e.src?.kind) || e.src.ref !== undefined) bad('src');
    return;
  }
  const data = JSON.parse(Deno.readTextFileSync(new URL('../../devflow/events.json', import.meta.url)));
  const states = Object.keys(workflowJson().release.states);
  for (const k of Object.keys(e)) if (!['machine', 'id', 'at', 'from', 'to', 'head', 'guard', 'facts', 'unknown', 'src'].includes(k)) bad(`field ${k}`);
  if (!/^[a-z0-9][a-z0-9-]{0,62}$/.test(e.id)) bad('id');
  if (!time.test(e.at)) bad('at');
  if (!(e.from === null || states.includes(e.from)) || !states.includes(e.to)) bad('state');
  if (e.head !== undefined && !/^[0-9a-f]{8}$/.test(e.head)) bad('head');
  if (e.guard !== undefined && !(Number.isInteger(e.guard) && e.guard >= 0)) bad('guard');
  const flat = { running: [true, false], phase: ['', 'slot', 'rehearse', 'android', 'preview', 'release', 'confirm'], unhandled: ['', 'released', 'failed'], paused: [true, false], due: [true, false] };
  for (const [k, v] of Object.entries(e.facts ?? {})) {
    if (k in flat) flat[k].includes(v) || bad(`fact ${k}=${v}`);
    else if (k === 'outcome') ['released', 'failed', 'stopped'].includes(v) || bad(`fact ${k}=${v}`);
    else if (k === 'cause') /^[A-Za-z]{0,32}$/.test(v) || bad(`fact ${k}=${v}`);
    else if (k === 'gapMin') (Number.isInteger(v) && v > 0) || bad(`fact ${k}=${v}`);
    else if (k === 'runSec') (Number.isInteger(v) && v >= 0) || bad(`fact ${k}=${v}`);
    else if (k === 'steps') for (const [n, secs] of Object.entries(v)) (n in data.release.stepPhase && Number.isInteger(secs) && secs >= 0) || bad(`step ${n}=${secs}`);
    else bad(`fact ${k}`);
  }
  if (!e.facts || typeof e.facts !== 'object') bad('facts');
  for (const k of e.unknown ?? []) if (k !== 'unhandled' || 'unhandled' in e.facts) bad(`unknown ${k}`);
  if (!['start', 'step', 'end', 'skip', 'deadline'].includes(e.src?.kind) || !ref(e.src.ref)) bad('src');
}

/** For each event, which of `names` its facts do not hold. */
export const absentFacts = (events, names) => events.map((e) => names.filter((n) => !(n in e.facts)));

/** `prEvents` on a fake gh and a cache of its own: for each of `steps` (`{now, updatedAt}`), the reads of the pull request so far, the states and what was unavailable.
 * `opts`: `numbers` (pull requests listed, all answered with `pr` and `nodes`), `limit`, `listFails`, `forever` (the timeline never ends), `http5xx` (the first that many reads answer HTTP 502), `legacy`
 * (`{name, text}`: a file of the events directory before the first step, which must still be there, byte for byte, at the end: `legacyIntact`).
 * A step may also say `flow` (the flow it runs under, else `flow`), `repo` (the repository asked for, else bsoneca/pronto), `says` (the first state of the PR machine worded so during the step), `break` (the PR machine
 * is made one a replay cannot walk during the step: a replay that really throws on a timeline that is fine), `readFails` (the main query answers an error), `follow` (the follow-up pages `pagedRead` takes, answered to
 * a commit's or a suite's next page), `damage` (before the step, every kept timeline is made `items` of a kind none has, `repo` of other letter case, `n` of another number or read in the year 2099), `pad` (`{count, from}`: before the step, `count` more timelines are kept, each read a second after the last from `from`) and `watch` (pull request numbers whose entry in the cache is then reported).
 * Besides, for each step: `files` (the events directory), `rewritten` (the cache file is a new one since the step before), `entries` (how many the cache holds and, for each of `watch`, whether it holds it) and `keys` (those of its first entry). */
export async function prEventsRuns(flow, pr, nodes, steps, opts = {}) {
  const dir = Deno.makeTempDirSync();
  const was = Deno.env.get('XDG_CACHE_HOME');
  Deno.env.set('XDG_CACHE_HOME', dir);
  const counts = { reads: 0 };
  let calls = 0;
  const out = { reads: [], states: [], ids: [], unavailable: [], links: [], leaked: false, coverage: [], cost: null, files: [], rewritten: [], entries: [], keys: [], legacyIntact: null };
  // `opts.sharedCost`: one cost kept across the steps, as `flow` keeps one across its repositories.
  const cost = opts.sharedCost ? { spent: 0, reads: 0, cached: 0 } : undefined;
  const events = `${dir}/pronto-devflow/events`;
  const names = () => {
    try {
      return [...Deno.readDirSync(events)].map((e) => e.name).filter((n) => !n.endsWith('.tmp')).sort();
    } catch {
      return [];
    }
  };
  const mine = () => names().find((n) => n !== opts.legacy?.name);
  const machine = prMachine();
  const said = machine.states[0].says;
  const walks = machine.states[0].when;
  let stamp = null;
  try {
    if (opts.legacy) {
      Deno.mkdirSync(events, { recursive: true });
      Deno.writeTextFileSync(`${events}/${opts.legacy.name}`, opts.legacy.text);
    }
    for (const step of steps) {
      const rewrite = (change) => {
        const file = `${events}/${mine()}`;
        const c = JSON.parse(Deno.readTextFileSync(file));
        change(c);
        Deno.writeTextFileSync(file, JSON.stringify(c));
        stamp = Deno.statSync(file).ino;
      };
      const damages = { items: (e) => (e.items = [{ at: '2026-12-04T10:00:00Z', kind: 'teleport' }]), files: (e) => (e.files = {}), repo: (e) => (e.repo = 'SOMEONE/else'), n: (e) => (e.n = 99), future: (e) => (e.readAt = e.updatedAt = '2099-01-01T00:00:00Z') };
      if (step.damage) rewrite((c) => Object.values(c.prs).forEach(damages[step.damage]));
      if (step.pad) {
        rewrite((c) => {
          const [one] = Object.values(c.prs);
          for (let i = 0; i < step.pad.count; i++) c.prs[String(1000 + i)] = { ...one, n: 1000 + i, readAt: new Date(Date.parse(step.pad.from) + i * 1000).toISOString() };
        });
      }
      machine.states[0].says = step.says ?? said;
      machine.states[0].when = step.break ? null : walks;
      // `opts.windows`: the `remaining` of each GraphQL answer in turn (cycling), as GitHub answers from two windows; `opts.elsewhere`: what another session spends between two answers;
      // `opts.cost`/`opts.noCost`, `opts.followCost` and `opts.rateCost`: the `cost` each kind of answer carries (a read's is 1, the others none, unless said).
      const left = (dflt) => (opts.windows ? opts.windows[calls % opts.windows.length] : dflt - (opts.elsewhere ?? 0) * calls);
      // deno-lint-ignore require-await -- a fake gh answers at once, as the real one's promise would
      const gh = async (args) => {
        if (args[0] !== 'pr') calls++;
        if (args[0] === 'pr') return opts.listFails ? { ok: false, out: '', err: 'boom: no network\n' } : { ok: true, out: JSON.stringify((step.numbers ?? opts.numbers ?? [7]).map((number) => ({ number, updatedAt: step.updatedAt, state: 'OPEN', ...(opts.extra ?? {}) }))), err: '' };
        const q = args.find((a) => a.startsWith('query='));
        if (!q.includes('pullRequest(') && step.follow && args.some((a) => a.startsWith('after='))) {
          const field = q.includes('on CheckSuite') ? 'checkRuns' : 'checkSuites';
          const after = args.find((a) => a.startsWith('after=')).slice(6);
          return { ok: true, err: '', out: JSON.stringify({ data: { rateLimit: { cost: q.includes('cost') ? opts.followCost : undefined, remaining: left(3999) }, node: { [field]: step.follow.find((p) => p.field === field && p.after === after)?.conn } } }) };
        }
        if (!q.includes('pullRequest(')) return opts.rateFails ? { ok: false, out: '', err: 'boom\n' } : { ok: true, out: JSON.stringify({ data: { rateLimit: { cost: q.includes('cost') ? opts.rateCost : undefined, remaining: left(step.remaining ?? opts.remaining ?? 4000), limit: step.hourly } } }), err: '' };
        counts.reads++;
        if (step.readFails) return { ok: false, out: '', err: 'boom: no read\n' };
        if (opts.http5xx && counts.reads <= opts.http5xx) return { ok: false, out: '', err: 'gh: HTTP 502\n' };
        // `opts.errorBody`: the real gh exits 1 on a GraphQL answer with `errors` and still prints its whole body, `rateLimit` included; every read does it, but each `opts.okEvery`-th. `opts.errorRemaining`: the points that body says are left.
        if (opts.errorBody && !(opts.okEvery && counts.reads % opts.okEvery === 0)) return { ok: false, err: 'gh: boom\n', out: JSON.stringify({ data: { rateLimit: { cost: q.includes('cost') ? (opts.cost ?? 1) : undefined, remaining: opts.errorRemaining ?? left(4000) }, repository: null }, errors: [{ message: 'boom' }] }) };
        return { ok: true, err: '', out: JSON.stringify({ data: { rateLimit: { cost: opts.noCost || !q.includes('cost') ? undefined : (opts.cost ?? 1), remaining: left((step.remaining ?? opts.remaining ?? 4000) - (opts.costPerRead ?? 0) * counts.reads) }, repository: { pullRequest: { ...pr, timelineItems: { pageInfo: { hasNextPage: opts.forever === true, endCursor: 'c' }, nodes } } } } }) };
      };
      const r = await prEvents(step.repo ?? 'bsoneca/pronto', 3, step.flow ?? flow, new Date(step.now), gh, opts.limit, { ...(opts.full ? { full: true } : {}), ...(opts.options ?? {}), ...(cost ? { cost } : {}), ...(opts.wantedNone ? { wanted: () => false } : {}) });
      out.reads.push(counts.reads);
      machine.states[0].when = walks;
      out.states.push(r.events.map((e) => e.to));
      out.ids.push([...new Set(r.events.map((e) => e.id))]);
      out.unavailable.push([...r.unavailable, ...r.notes]);
      out.links.push(r.links);
      out.coverage.push(r.coverage);
      out.cost = cost ? { ...cost } : null;
      out.files.push(names());
      const file = mine();
      const now = file ? Deno.statSync(`${events}/${file}`).ino : null;
      out.rewritten.push(now !== stamp);
      stamp = now;
      const held = file ? JSON.parse(Deno.readTextFileSync(`${events}/${file}`)).prs : {};
      out.entries.push({ count: Object.keys(held).length, has: Object.fromEntries((step.watch ?? []).map((n) => [String(n), String(n) in held])) });
      out.keys.push(Object.keys(Object.values(held)[0] ?? {}).sort());
      // `opts.leak`: strings (a title, a branch, a path) that must be nowhere in what was returned, nor in the cache kept on disk.
      const kept = [...Deno.readDirSync(dir)].flatMap((d) => (d.isDirectory ? [...Deno.readDirSync(`${dir}/${d.name}`)].flatMap((e) => (e.isDirectory ? [...Deno.readDirSync(`${dir}/${d.name}/${e.name}`)].map((g) => `${dir}/${d.name}/${e.name}/${g.name}`) : [`${dir}/${d.name}/${e.name}`])) : [`${dir}/${d.name}`]));
      const text = JSON.stringify(r.events) + JSON.stringify(r.unavailable) + JSON.stringify(r.links) + kept.map((f) => Deno.readTextFileSync(f)).join('');
      if ((opts.leak ?? []).some((l) => text.includes(l))) out.leaked = true;
    }
    if (opts.legacy) out.legacyIntact = names().includes(opts.legacy.name) && Deno.readTextFileSync(`${events}/${opts.legacy.name}`) === opts.legacy.text;
  } finally {
    machine.states[0].says = said;
    machine.states[0].when = walks;
    was === undefined ? Deno.env.delete('XDG_CACHE_HOME') : Deno.env.set('XDG_CACHE_HOME', was);
    Deno.removeSync(dir, { recursive: true });
  }
  return out;
}

/** `prTimeline` on a fake gh whose main query answers `pr` and `nodes` and whose follow-ups answer the `follow` pages (`{field, after, conn}`): the names of the runs of the first push,
 * whether it is dropped, and how many follow-ups were asked. `opts`: `fail` (every follow-up fails), `forever` (a follow-up page always has another). */
export async function pagedRead(flow, pr, nodes, follow, opts = {}) {
  const counts = { follow: 0 };
  const gh = (args) => {
    const q = args.find((a) => a.startsWith('query='));
    if (q.includes('pullRequest(')) return Promise.resolve({ ok: true, err: '', out: JSON.stringify({ data: { rateLimit: { remaining: 4000 }, repository: { pullRequest: { ...pr, timelineItems: { pageInfo: { hasNextPage: false }, nodes } } } } }) });
    counts.follow++;
    if (opts.fail) return Promise.resolve({ ok: false, out: '', err: 'boom' });
    const field = q.includes('on CheckSuite') ? 'checkRuns' : 'checkSuites';
    const after = args.find((a) => a.startsWith('after='))?.slice(6);
    const page = opts.forever ? follow[0] : follow.find((p) => p.field === field && p.after === after);
    return Promise.resolve({ ok: true, err: '', out: JSON.stringify({ data: { rateLimit: { remaining: opts.left ?? 3999 }, node: { [field]: page.conn } } }) });
  };
  const tl = await prTimeline('bsoneca/pronto', 7, flow, gh, new Date('2026-12-05T00:00:00Z'));
  const push = tl.items.find((i) => i.kind === 'push');
  return { runs: push.runs.map((r) => r.name), dropped: push.dropped === true, followCalls: counts.follow };
}

const DECIDE_BASE = { merged: false, open: true, draft: false, noAutomerge: false, baseMain: true, conflict: false, ci: 'success', gate: 'success', codexSecurity: 'pass', codexPractices: 'pass', redOther: false, held: false, greenMin: 0, ownerOnlyGithub: false, ownerYes: false, opusCode: true, opusSecurity: true, armed: true, leadMerges: false, round: 1, p2Unfiled: 0 };

/** The plain reference for `decide`: every combination of the `unknown` facts' values, the state latest in the machine, and the facts whose value alone changes the state from some combination. */
function decideReference(machine, facts, unknown) {
  const names = machine.states.map((s) => s.name);
  const dom = Object.fromEntries(guardFactsForTest(machine));
  const free = [...unknown].sort();
  let combos = [{}];
  for (const k of free) combos = combos.flatMap((c) => dom[k].map((v) => ({ ...c, [k]: v })));
  const stateOf = (c) => machine.states.find((st) => st.when.some((g) => Object.entries(g.eq ?? {}).every(([k, v]) => ({ ...facts, ...c })[k] === v) && Object.entries(g.ne ?? {}).every(([k, v]) => ({ ...facts, ...c })[k] !== v) && Object.entries(g.min ?? {}).every(([k, v]) => ({ ...facts, ...c })[k] >= v))).name;
  const at = new Map(combos.map((c) => [JSON.stringify(free.map((k) => c[k])), stateOf(c)]));
  const states = [...new Set(at.values())];
  const relevant = free.filter((k) => combos.some((c) => dom[k].some((v) => at.get(JSON.stringify(free.map((j) => (j === k ? v : c[j])))) !== at.get(JSON.stringify(free.map((j) => c[j]))))));
  const state = states.sort((a, b) => names.indexOf(b) - names.indexOf(a))[0];
  return { state, unknown: states.length === 1 ? [] : relevant };
}

function decideBoth(known, unknown) {
  const machine = prMachine();
  const facts = { ...DECIDE_BASE, ...known };
  const d = decideForTest(machine, facts, [...unknown].sort());
  const r = decideReference(machine, facts, unknown);
  return { d, r, same: d.state === r.state && JSON.stringify(d.unknown) === JSON.stringify(r.unknown) };
}

/** `decide` and the plain reference on the same input (`known` over the base facts, and the `unknown` facts): the state and unknown facts of `decide`, and whether the reference gave the same. */
export function decideCase(known, unknown) {
  const { d, same } = decideBoth(known, unknown);
  return { state: d.state, unknown: d.unknown, same };
}

/** `decide` against the plain reference over a sampled grid of `count` cases (one to four unknown facts of the machine's guards, the other guard facts at random values): how many were compared and the disagreements. */
export function decideGrid(count) {
  const machine = prMachine();
  const guards = guardFactsForTest(machine);
  let seed = 12345;
  const rnd = (n) => ((seed = (seed * 1103515245 + 12345) % 2147483648), Math.floor((seed / 2147483648) * n));
  const wrong = [];
  for (let i = 0; i < count; i++) {
    const pool = guards.map(([k]) => k);
    const unknown = [];
    for (let j = 1 + rnd(4); j > 0; j--) unknown.push(...pool.splice(rnd(pool.length), 1));
    const known = Object.fromEntries(guards.map(([k, vals]) => [k, vals[rnd(vals.length)]]));
    const { d, r, same } = decideBoth(known, unknown);
    if (!same) wrong.push({ known, unknown, got: [d.state, d.unknown], want: [r.state, r.unknown] });
  }
  return { count, wrong };
}

/** A pull request created before every marker existed, whose only push has `n` runs and was `dropped` (so every check is unknown), replayed:
 * how many facts it leaves unknown at most, the instants it replays and whether it took under two seconds, and each event's state and unknown facts. */
export function replayWide(n) {
  const checks = { ci: 'ci', gate: 'gate', codex: ['review (security)', 'review (practices)'] };
  const base = Date.parse('2026-11-01T10:00:00Z');
  const runs = Array.from({ length: n }, (_, i) => ({ name: i % 5 === 0 ? 'ci' : `run-${i}`, startedAt: new Date(base + i * 60000).toISOString(), completedAt: new Date(base + i * 60000 + 30000).toISOString(), conclusion: 'SUCCESS' }));
  const sha = 'a'.repeat(40);
  const tl = {
    repo: 'bsoneca/pronto', n: 9, readAt: '2026-11-02T00:00:00Z', updatedAt: '2026-11-01T12:00:00Z', createdAt: '2026-11-01T10:00:00Z', author: 'bsoneca', crossRepo: false, leadMerges: false,
    checks, head: 'b'.repeat(40), isDraft: false, base: 'main', labels: [], armed: false, files: { hashes: ['0a1b2c3d'], under: [{ github: false }], total: 1 },
    items: [{ at: '2026-11-01T10:00:05Z', kind: 'push', sha, runs, statuses: ['ci', 'gate', 'review (security)'], dropped: true }],
  };
  const t0 = performance.now();
  const ev = prReplay(tl);
  const ms = performance.now() - t0;
  return { most: Math.max(...ev.map((e) => (e.unknown ?? []).length)), events: ev.length, fast: ms < 2000, states: unknownOf(ev) };
}

/** `prHistory` on a fake gh and a cache of its own: for each of `steps` (`{now, live}`, `live` the `updatedAt` and head the caller just read, `flow` the flow it runs under, else `flow`), the reads of the pull request so far and its states. */
export async function prHistoryRuns(flow, pr, nodes, steps) {
  const dir = Deno.makeTempDirSync();
  const was = Deno.env.get('XDG_CACHE_HOME');
  Deno.env.set('XDG_CACHE_HOME', dir);
  let reads = 0;
  const out = { reads: [], states: [] };
  // deno-lint-ignore require-await -- a fake gh answers at once, as the real one's promise would
  const gh = async (args) => {
    const q = args.find((a) => a.startsWith('query='));
    if (!q.includes('pullRequest(')) return { ok: true, out: JSON.stringify({ data: { rateLimit: { remaining: 4000 } } }), err: '' };
    reads++;
    return { ok: true, err: '', out: JSON.stringify({ data: { rateLimit: { cost: 1, remaining: 4000 }, repository: { pullRequest: { ...pr, timelineItems: { pageInfo: { hasNextPage: false }, nodes } } } } }) };
  };
  try {
    for (const step of steps) {
      const events = await prHistory('bsoneca/pronto', 7, step.flow ?? flow, new Date(step.now), gh, step.live);
      out.reads.push(reads);
      out.states.push(events.map((e) => e.to));
    }
  } finally {
    was === undefined ? Deno.env.delete('XDG_CACHE_HOME') : Deno.env.set('XDG_CACHE_HOME', was);
    Deno.removeSync(dir, { recursive: true });
  }
  return out;
}

/** The `history` keys of `whyPrData` for a pull request `view` read with `history` (an array, or null) and `unavailable`. */
export function whyHistory(view, opts, history, unavailable) {
  const d = whyPrData(opts.repo, 1, prFactsOf(view, opts), history, unavailable);
  return { history: 'history' in d ? d.history : 'absent', unavailable: d.historyUnavailable ?? null };
}

/** The events and notes of an issue's `issueReplay`, `map` giving each state id's role (absent: none). */
export function issueReplayOf(issue, map) {
  return issueReplay(issue, (id) => map[id] ?? null);
}

/** `issueReplay` twice, and on the moves reversed: whether they are the same, and how many events. */
export function issueReplayStable(issue, map) {
  const a = issueReplayOf(issue, map);
  const b = issueReplayOf(structuredClone(issue), map);
  const c = issueReplayOf({ ...issue, moves: [...issue.moves].reverse() }, map);
  return { same: JSON.stringify(a) === JSON.stringify(b), reversed: JSON.stringify(a.events) === JSON.stringify(c.events), count: a.events.length };
}

/** `issueEvents` `runs` times on the seed's board with a read cache kept between runs (`kept` the entries it starts with): each run's events as `[key, from, to]`, what it named unavailable and the activity reads it made. */
export async function issueEventRuns(seed, days, runs = 1, opts = {}) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const ctx = await contextOf(f.board, flowOf(seed), 'p-acme');
  const kept = new Map(Object.entries(opts.kept ?? {}));
  const cache = { get: (k) => kept.get(k), set: (k, v) => kept.set(k, v), save: () => {} };
  const out = [];
  const sleeps = [];
  for (let r = 0; r < runs; r++) {
    delete f.served.stateMoves;
    const all = await f.board.issues('p-acme', true);
    const res = await issueEvents(f.board, ctx, all, new Date(seed.now), days, cache, opts.maxReads, { ms: opts.paceMs ?? 0, sleep: (ms) => { sleeps.push(ms); return Promise.resolve(); }, now: () => 0 }, { full: opts.full });
    out.push({ events: res.events.map((e) => [e.id, e.from, e.to, e.src.kind, e.facts?.lane ?? null]), unavailable: res.unavailable, activity: f.served.stateMoves ?? 0, sleeps: sleeps.splice(0) });
  }
  return out;
}

/** `flowReadsOf` on the seed's board, with no pull request repository and an empty release-cron state directory (nothing but Plane is read): what it holds of the board, the queue when asked for, and what it names unavailable, with the activity reads it made. */
export async function flowReadsRun(seed, opts = {}) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const dir = Deno.makeTempDirSync();
  try {
    const flow = { ...flowOf(seed), prs: { repos: opts.repos ?? [] } };
    const kept = new Map();
    // `opts.failing` is a repository whose `gh pr list` fails; every other lists no pull request. The gh is a script in a fresh temporary directory at the head of PATH, for this read only.
    const path = Deno.env.get('PATH');
    if (opts.failing) {
      Deno.writeTextFileSync(`${dir}/gh`, `#!/bin/sh\ncase "$*" in *"--repo ${opts.failing} --state"*) echo "gh: boom" >&2; exit 1;; esac\necho '[]'\n`);
      Deno.chmodSync(`${dir}/gh`, 0o755);
      Deno.env.set('PATH', `${dir}:/usr/bin:/bin`);
    }
    let r;
    try {
      r = await flowReadsOf({ flow, board: opts.noBoard ? null : f.board, project: 'p-acme', readCache: () => ({ get: (k) => kept.get(k), set: (k, v) => kept.set(k, v), save: () => {} }) }, { days: opts.days ?? 3, now: new Date(seed.now), runs: dir, queue: opts.queue === true });
    } finally {
      Deno.env.set('PATH', path);
    }
    return { issue: r.issue ? { events: r.issue.issueEvents.length, open: r.issue.open } : null, queue: r.queue ? { keys: Object.keys(r.queue.facts), events: r.queue.events.length, today: r.queue.today, unread: r.queue.unread } : null, unavailable: r.unavailable, notes: r.notes, releaseRuns: r.releaseRuns, prRead: r.prRead, prPartial: r.prPartial };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** `queueFactsOf` of the seed's board: what the slots what-if keeps of each issue, by key. */
export async function queueFactsRuns(seed) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const ctx = await contextOf(f.board, flowOf(seed), 'p-acme');
  return queueFactsOf(ctx, await f.board.issues('p-acme', true));
}

/** The release events of `runs` (reduced lines) at or after `opts.since` (default all), and the notes (text only), as `releaseReplay` gives them. */
export function releaseReplayOf(runs, app, opts = {}) {
  const r = releaseReplay(runs, app, { readAt: opts.readAt, pollMin: opts.pollMin });
  const since = opts.since ? Date.parse(opts.since) : -Infinity;
  return { events: r.events.filter((e) => Date.parse(e.at) >= since), notes: r.notes.map((n) => n.text) };
}

/** Whether release-cron/release-cron.ts still writes the words events.ts SKIP_PATTERNS sorts a skipped line's `why` by: each fragment, and whether the source holds it. */
export function skipWordsInSource() {
  const src = Deno.readTextFileSync(new URL('../../release-cron/release-cron.ts', import.meta.url));
  return Object.fromEntries(['still going', ' is behind ', ' is serving as ', 'nothing under ', 'paused'].map((w) => [w, src.includes(w)]));
}

/** The identity oracle on made-up data: `trials` random lanes of issues (starts out of order and while full, P0s, bugs, features, no facts, an issue that goes back to Implementing, one in work before `from`) and `trials` random release
 * lines (ticks, early retries, held starts, pauses, skips, overlaps), each asked for today's policy: the number of trials whose answer is not its input, with the policy and a seed's first failure. The generator is seeded: the same every run. */
export function identityFuzz(trials) {
  let seed = 987;
  const rnd = () => (seed = (seed * 1664525 + 1013904223) % 4294967296) / 4294967296;
  const ri = (a, b) => a + Math.floor(rnd() * (b - a + 1));
  const MIN = 60000;
  const t0 = Date.parse('2026-12-01T00:00:00Z');
  const failures = [];
  for (let trial = 0; trial < trials; trial++) {
    const ev = [];
    const facts = {};
    for (let i = 0; i < ri(3, 14); i++) {
      const key = `ACME-${i}`;
      facts[key] = { key, sequence: i, lane: 'engineer', bug: rnd() < 0.2, priority: ['P0', 'P1', 'P2', 'none'][ri(0, 3)], feature: rnd() < 0.2, filedAt: new Date(t0 + ri(0, 1000) * MIN).toISOString(), fixFirst: rnd() < 0.1 };
      if (rnd() < 0.05) delete facts[key];
      let t = t0 + ri(0, 3000) * MIN;
      const e = (from, to, at) => ev.push({ machine: 'issue', id: key, at: new Date(at).toISOString(), from, to, facts: { lane: 'engineer' }, src: { kind: 'move' } });
      const via = rnd();
      if (via < 0.1) {
        e('backlog', 'implementing', t);
        t += ri(10, 600) * MIN;
        e('implementing', 'review', t);
      } else if (via < 0.2) e('backlog', 'ready', t);
      else {
        e('backlog', 'ready', t);
        t += ri(1, 900) * MIN;
        e('ready', 'implementing', t);
        t += ri(10, 900) * MIN;
        e('implementing', 'review', t);
        if (rnd() < 0.3) {
          t += ri(10, 100) * MIN;
          e('review', 'implementing', t);
          t += ri(10, 100) * MIN;
          e('implementing', 'review', t);
        }
        t += ri(10, 100) * MIN;
        e('review', 'merged', t);
      }
    }
    const slots = ri(1, 4);
    const today = { slots: { engineer: slots }, reserved: ri(0, 1), order: rnd() < 0.5 ? 'ready' : 'filed', jump: ['P0', 'P1'] };
    for (const policy of [{}, { slots }, { fixFirst: true }]) {
      const r = queueWhatIf(ev, facts, 'engineer', policy, today, { from: new Date(t0 + 500 * MIN).toISOString(), readAt: new Date(t0 + 20000 * MIN).toISOString() });
      if (JSON.stringify(r.issueEvents) !== JSON.stringify(ev)) {
        failures.push({ queue: trial, policy });
        break;
      }
    }
    const lines = [];
    let t = t0;
    for (let i = 0, n = ri(3, 25); i < n; i++) {
      t += ri(0, 400) * MIN;
      const kind = rnd();
      const skip = (paused) => ({ started: new Date(t).toISOString(), ended: new Date(t + (paused ? 5000 : 3000)).toISOString(), outcome: 'skipped', cause: '', steps: [], gapMin: null, commit: null, record: false, paused, skip: paused ? 'paused' : 'unchanged' });
      if (kind < 0.15) {
        lines.push(skip(true));
        continue;
      }
      if (kind < 0.3) {
        lines.push(skip(false));
        continue;
      }
      const d = ri(10, 200) * MIN;
      const outcome = ['released', 'failed', 'stopped'][ri(0, 2)];
      lines.push({ started: new Date(t).toISOString(), ended: new Date(t + d).toISOString(), outcome, cause: outcome === 'failed' ? 'rehearsalFailed' : '', steps: [['prepare', 10], ['release', 100]], gapMin: outcome === 'stopped' ? null : 120, commit: null, record: outcome === 'released', paused: false, skip: null });
      t += rnd() < 0.2 ? ri(0, 5) * MIN : d;
    }
    for (const policy of [{}, { gapMin: 120 }, { early: true }]) {
      const r = releaseWhatIf(lines, 'brawl-chess', policy, { readAt: new Date(t0 + 40000 * MIN).toISOString() });
      if (JSON.stringify(r.runs) !== JSON.stringify(lines)) {
        failures.push({ release: trial, policy });
        break;
      }
    }
  }
  return { trials, failures };
}

/** Whether two values are the same JSON. */
export function sameJson(a, b) {
  return JSON.stringify(a) === JSON.stringify(b);
}

/** `releaseReplay` twice: whether the two runs are the same, and how many events. */
export function releaseReplayTwice(runs, app) {
  const a = releaseReplay(runs, app, {});
  const b = releaseReplay(structuredClone(runs), app, {});
  return { same: JSON.stringify(a) === JSON.stringify(b), count: a.events.length };
}

/** The step names `devflow/events.json` takes a phase for, and those release-cron/schema.cue writes into a run's `steps`: a renamed step shows as two lists that differ (`same` false). */
export function releaseStepNames() {
  const schema = Deno.readTextFileSync(new URL('../../release-cron/schema.cue', import.meta.url));
  const block = /\n\tsteps: \{\n([^}]*)\n\t\}/.exec(schema)?.[1] ?? '';
  const names = [...block.matchAll(/^\s*\w+:\s*"([^"]+)"/gm)].map((m) => m[1]).sort();
  const data = JSON.parse(Deno.readTextFileSync(new URL('../../devflow/events.json', import.meta.url)));
  const events = Object.keys(data.release.stepPhase).sort();
  const causeBlock = /\n\tcauses: \{\n([^}]*)\n\t\}/.exec(schema)?.[1] ?? '';
  const causes = [...causeBlock.matchAll(/^\s*(\w+):\s*"/gm)].map((m) => m[1]).sort();
  return { same: names.length > 0 && JSON.stringify(names) === JSON.stringify(events), causesSame: causes.length > 0 && JSON.stringify(causes) === JSON.stringify([...data.release.causes].sort()), schema: names, events };
}

/** `releaseEvents` on a temporary state directory of `files` (`{app: runs.jsonl text}`; a value null makes the app's directory with no file): the events as `[id, from, to, kind]`, what was unavailable, and, as text, whether anything printed holds `leak`. */
export function releaseEventsRuns(files, apps, days, now, leak, home = false) {
  const dir = Deno.makeTempDirSync();
  const was = Deno.env.get('HOME');
  // `home`: the state directory is the default one under a temporary HOME, and what is printed must never name it.
  const root = home ? `${dir}/.cache/pronto/release-cron` : dir;
  if (home) Deno.env.set('HOME', dir);
  try {
    for (const [app, text] of Object.entries(files)) {
      Deno.mkdirSync(`${root}/${app}`, { recursive: true });
      if (text !== null) Deno.writeTextFileSync(`${root}/${app}/runs.jsonl`, text);
    }
    const r = home ? releaseEvents(apps, days, new Date(now)) : releaseEvents(apps, days, new Date(now), dir);
    return { events: r.events.map((e) => [e.id, e.from, e.to, e.src.kind]), unavailable: r.unavailable.map((u) => u.replaceAll(dir, '<dir>')), leaked: (leak ? JSON.stringify(r).includes(leak) : false) || JSON.stringify(r).includes(dir) && home };
  } finally {
    if (home) was === undefined ? Deno.env.delete('HOME') : Deno.env.set('HOME', was);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** `reduceRuns` of `lines` (objects, or a string kept as it is) joined one to a line. */
export function reduced(lines, app = 'brawl-chess') {
  return reduceRuns(lines.map((l) => (typeof l === 'string' ? l : JSON.stringify(l))).join('\n'), app);
}

/** `cue vet -d <definition>` of the events (the CUE package ./devflow, `CUE` the binary): whether it passes, and the first lines of what it says. The JS shape check cannot drift from the schema while this holds. */
export function vetEvents(definition, events) {
  const dir = Deno.makeTempDirSync();
  try {
    Deno.writeTextFileSync(`${dir}/events.ndjson`, events.map((e) => JSON.stringify(e)).join('\n') + '\n');
    const root = new URL('../../', import.meta.url).pathname;
    const r = new Deno.Command(Deno.env.get('CUE') ?? 'cue', { args: ['vet', '-d', definition, './devflow', `${dir}/events.ndjson`], cwd: root, stdout: 'piped', stderr: 'piped' }).outputSync();
    return { ok: r.success && events.length > 0, count: events.length, said: new TextDecoder().decode(r.stderr).split('\n').slice(0, 3).join('\n') };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The breaker a failure writes under `dir`: `tripBreaker` for each of `steps` (`{failure, retryAfter, now}`, `open` an until already there), the value `down-until` holds after each, as an offset from that step's now (null: none written). */
export async function breakerWrites(open, steps) {
  const dir = Deno.makeTempDirSync();
  try {
    if (open !== null) Deno.writeTextFileSync(`${dir}/down-until`, String(open));
    const out = [];
    for (const st of steps) {
      await tripBreaker(dir, st.failure, st.retryAfter ?? null, st.now);
      let v = null;
      try { v = Number(Deno.readTextFileSync(`${dir}/down-until`)) - st.now; } catch { /* none written */ }
      out.push(v);
    }
    return out;
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Hold the only slot while two other reads arrive, then let the first list ask for its next page. */
export async function planeQueue(status) {
  const dir = Deno.makeTempDirSync();
  const keep = { PLANE_CALLS_DIR: Deno.env.get('PLANE_CALLS_DIR'), PLANE_CONCURRENCY: Deno.env.get('PLANE_CONCURRENCY') };
  Deno.env.set('PLANE_CALLS_DIR', dir);
  Deno.env.set('PLANE_CONCURRENCY', '1');
  const fetch = globalThis.fetch, started = Promise.withResolvers(), release = Promise.withResolvers();
  const order = [];
  globalThis.fetch = async (url) => {
    const u = new URL(url);
    order.push(u.searchParams.get('cursor') ?? u.pathname.split('/').at(-2));
    if (order.length === 1) {
      started.resolve();
      await release.promise;
      return Response.json({ results: [], next_page_results: true, next_cursor: 'next' }, { status });
    }
    return Response.json([]);
  };
  try {
    const plane = new Plane('https://plane.test', 'ws', 'tok');
    const first = plane.projects();
    await started.promise;
    const reads = [first, plane.states('p'), plane.labels('p')];
    release.resolve();
    const results = await Promise.allSettled(reads);
    return { order, results: results.map((r) => r.status), slots: [...Deno.readDirSync(dir)].length };
  } finally {
    globalThis.fetch = fetch;
    for (const [k, v] of Object.entries(keep)) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Only the live waiter reserves a slot. The killed waiter stopped updating its ticket before its deadline. */
export async function planeTickets() {
  const dir = Deno.makeTempDirSync();
  const keep = { PLANE_CALLS_DIR: Deno.env.get('PLANE_CALLS_DIR'), PLANE_CONCURRENCY: Deno.env.get('PLANE_CONCURRENCY') };
  const fetch = globalThis.fetch;
  try {
    Deno.env.set('PLANE_CALLS_DIR', dir);
    Deno.env.set('PLANE_CONCURRENCY', '3');
    const live = `wait-1000000000000-${Date.now() + 60000}-abcd`;
    Deno.writeTextFileSync(`${dir}/${live}`, '');
    const killed = `${dir}/wait-1000000000000-${Date.now() + 60000}-dead`;
    Deno.writeTextFileSync(killed, '');
    const stopped = new Date(Date.now() - 3000);
    Deno.utimeSync(killed, stopped, stopped);
    Deno.writeTextFileSync(`${dir}/wait-1000000000000-1000000000100-dead`, '');
    const files = () => [...Deno.readDirSync(dir)].map((f) => f.name === live ? 'live' : f.name).sort();
    globalThis.fetch = () => Promise.resolve(Response.json(files()));
    const during = await new Plane('https://plane.test', 'ws', 'tok').projects();
    return { during, after: files() };
  } finally {
    globalThis.fetch = fetch;
    for (const [k, v] of Object.entries(keep)) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Capture the whole diagnostic. Freeze the breaker clock, except when waiting on a held slot. */
export async function planeDiagnostic(failure) {
  const dir = Deno.makeTempDirSync();
  const env = { PLANE_CALLS_DIR: dir, PLANE_CONCURRENCY: '1', PLANE_TIMEOUT_MS: '10' };
  const keep = Object.fromEntries(Object.keys(env).map((k) => [k, Deno.env.get(k)]));
  const { fetch } = globalThis, { error } = console, { now } = Date;
  const lines = [], start = 1000000000000;
  let fetches = 0;
  try {
    for (const [k, v] of Object.entries(env)) Deno.env.set(k, v);
    if (failure === 'slot') Deno.writeTextFileSync(`${dir}/call-0`, 'held');
    else Date.now = () => start;
    console.error = (...args) => lines.push(args.join(' ').replace(/elapsed=\d+ms/, 'elapsed=Nms'));
    globalThis.fetch = () => {
      fetches++;
      if (failure === 'timeout') return Promise.reject(new DOMException('private timeout', 'TimeoutError'));
      if (failure === 'network') return Promise.reject(new Error('private transport'));
      if (failure === 429) {
        if (fetches === 1) return Promise.resolve(Response.json({ results: [], next_page_results: true, next_cursor: 'private cursor' }));
        if (fetches > 2) return Promise.resolve(Response.json([]));
      }
      return Promise.resolve(new Response('private response', { status: failure, headers: { 'retry-after': '0.02', 'x-secret': 'private header' } }));
    };
    const plane = new Plane('https://plane.test', 'private-workspace', 'private-token');
    const project = '12345678-1234-4789-abcd-123456789abc';
    const request = failure === 429 ? plane.issues(project, true) : plane.comment(project, '12345', 'private body');
    const [result] = await Promise.allSettled([request]);
    const until = await downUntil(dir);
    return { lines, fetches, status: result.status, duration: until === null ? null : until - start };
  } finally {
    Date.now = now;
    globalThis.fetch = fetch;
    console.error = error;
    for (const [k, v] of Object.entries(keep)) v === undefined ? Deno.env.delete(k) : Deno.env.set(k, v);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** A Plane call that answers a 429 with a Retry-After of 20 ms and then 200, on a fake fetch: whether the call went through and the breaker file it left (ms after the call began, 0 to 120000 when sane). */
export async function plane429() {
  const dir = Deno.makeTempDirSync();
  const keep = { calls: Deno.env.get('PLANE_CALLS_DIR'), fetch: globalThis.fetch };
  Deno.env.set('PLANE_CALLS_DIR', dir);
  let n = 0;
  globalThis.fetch = () => Promise.resolve(++n === 1 ? new Response('{"error_code":5900}', { status: 429, headers: { 'retry-after': '0.02' } }) : new Response('{"results":[]}', { status: 200 }));
  try {
    const t0 = Date.now();
    const got = await new Plane('https://plane.test', 'ws', 'tok').projects();
    const until = Number(Deno.readTextFileSync(`${dir}/down-until`));
    return { fetches: n, ok: Array.isArray(got), wrote: until - t0 >= 0 && until - t0 <= 120000 };
  } finally {
    globalThis.fetch = keep.fetch;
    keep.calls === undefined ? Deno.env.delete('PLANE_CALLS_DIR') : Deno.env.set('PLANE_CALLS_DIR', keep.calls);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** `tokenOf` for a Secret Manager token of project `project` on a fake gcloud whose configurations are `configs` (`[{name, project}]`; their accounts are never in it): the calls it made as `[verb, config chosen for it]`, and the token. `envSet`: a CLOUDSDK_ACTIVE_CONFIG_NAME already in the environment. */
export async function tokenRuns(configs, project, envSet = null, opts = {}) {
  const saved = { cfg: Deno.env.get('CLOUDSDK_ACTIVE_CONFIG_NAME'), tok: Deno.env.get('PLANE_TOKEN') };
  Deno.env.delete('PLANE_TOKEN');
  envSet === null ? Deno.env.delete('CLOUDSDK_ACTIVE_CONFIG_NAME') : Deno.env.set('CLOUDSDK_ACTIVE_CONFIG_NAME', envSet);
  const calls = [];
  const run = (_c, args, o = {}) => {
    const name = o.env?.CLOUDSDK_ACTIVE_CONFIG_NAME ?? null;
    calls.push([args[0] === 'config' ? 'list' : 'access', name]);
    if (args[0] === 'config') return Promise.resolve({ ok: true, out: JSON.stringify(configs.map((c) => ({ name: c.name, is_active: c.active === true, properties: { core: { project: c.project, account: 'someone' } } }))), err: '' });
    return Promise.resolve(name !== null && name === opts.failUnder ? { ok: false, out: '', err: 'denied' } : { ok: true, out: 'secret-value\n', err: '' });
  };
  try {
    let token = null;
    for (let i = 0; i < (opts.times ?? 1); i++) token = await tokenOf({ token: { kind: 'secret-manager', secret: 's', project } }, run);
    return { calls, got: token === 'secret-value' };
  } finally {
    saved.cfg === undefined ? Deno.env.delete('CLOUDSDK_ACTIVE_CONFIG_NAME') : Deno.env.set('CLOUDSDK_ACTIVE_CONFIG_NAME', saved.cfg);
    if (saved.tok !== undefined) Deno.env.set('PLANE_TOKEN', saved.tok);
  }
}

/** `flowStatus` on the seed's board (whose stateMoves answer a 429 after `limitAfter` calls) with a cache that counts its saves: whether it threw a 429, how many times the cache was saved and how many reads it held then. */
export async function flowLimited(seed) {
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const ctx = await contextOf(f.board, flowOf(seed), 'p-acme');
  const kept = new Map();
  let saves = 0;
  let held = 0;
  const cache = { get: (k) => kept.get(k), set: (k, v) => kept.set(k, v), save: () => { saves++; held = kept.size; } };
  let error = null;
  try {
    await flowStatus(f.board, ctx, await f.board.issues('p-acme', true), new Date(seed.now), 7, cache, { ms: 0, sleep: () => Promise.resolve(), now: () => 0 });
  } catch (e) {
    error = e.message;
  }
  return { threw429: /429/.test(error ?? ''), saves, held };
}

/** The thousandths in `x`'s shares added up (an object of shares, or of objects with a `share`): exactly 1000 when they add up to 100%. */
export const thousandths = (x) => Object.values(x).reduce((a, v) => a + Math.round((typeof v === 'number' ? v : v.share) * 1000), 0);

/** The ms of a bottleneck ranking's rows added up by stage: each is its lead stage's ms (the rows of a stage add up to it). */
export function bottleneckStages(rows) {
  const sums = rows.reduce((a, r) => ({ ...a, [r.stage]: (a[r.stage] ?? 0) + r.ms }), {});
  return Object.fromEntries(['ready', 'work', 'pr', 'gap', 'run'].filter((k) => k in sums).map((k) => [k, sums[k]]));
}

/** Whether a value is a number. */
export const isNumber = (x) => typeof x === 'number';
/** The release share is null and the issue share a number. */
export const isNullThenNumber = (pair) => pair[0] === null && typeof pair[1] === 'number';

/** The ranked row of one machine's state: its issues, ms and p50 (null when it is not ranked). */
export const bottleneckRow = (rows, machine, state) => {
  const r = rows.find((x) => x.machine === machine && x.state === state);
  return r ? { items: r.items, ms: r.ms, p50: r.p50 } : null;
};

/** The lead of a fixture's snapshot (whatIfReads, snapshotRuns). */
export const leadOfFix = (fix) => snapshotRuns(whatIfReads(fix)).lead;

/** The rows no state covers (state `none`): `{machine, stage, kind, ms}` of each. */
export const bottleneckNone = (rows) => rows.filter((r) => r.state === 'none').map(({ machine, stage, kind, ms }) => ({ machine, stage, kind, ms }));

/** `bottlenecks` over the same events given in the opposite order: the ranking does not depend on the order they were read in. */
export const bottlenecksReversed = (issue, pr, release, links, win) => bottlenecks([...issue].reverse(), [...pr].reverse(), [...release].reverse(), links, win);

/** The lines `flow` prints for a snapshot (flowsnap.ts flowTextLines). */
export const textLines = (snapshot) => flowTextLines(snapshot);

/** The lines of `needles` that `flow` does not print as a whole line for a snapshot. */
/** `n` of `lines` from the first that is `first` (fewer when there are no more; none when it is not there). */
export const linesFrom = (lines, first, n) => {
  const i = lines.indexOf(first);
  return i < 0 ? [] : lines.slice(i, i + n);
};

export const textLinesMissing = (snapshot, needles) => needles.filter((n) => !flowTextLines(snapshot).includes(n));

/** Whether every number in `x` is finite (a stat is never NaN or Infinity). */
export const finiteAll = (x) => (typeof x === 'number' ? Number.isFinite(x) : x && typeof x === 'object' ? Object.values(x).every(finiteAll) : true);

/** The strings of `needles` that `flowHtml(data, opts)` does not hold, and those of `banned` it does. */
export function flowHtmlHas(data, opts, needles, banned) {
  const html = flowHtml(data, opts);
  return { missing: needles.filter((n) => !html.includes(n)), present: banned.filter((b) => html.includes(b)) };
}

/** What `--dora` keeps of a dashboard file's text, and why not when it keeps nothing. */
export const doraText = (text) => doraFrom(typeof text === 'string' ? text : JSON.stringify(text));

/** The verdict a page shows, unescaped. */
export function verdictOfPage(html) {
  const m = /<p class="verdict">([^<]*)<\/p>/.exec(html ?? '');
  return m ? m[1].replaceAll('&lt;', '<').replaceAll('&gt;', '>').replaceAll('&quot;', '"').replaceAll('&amp;', '&') : null;
}

/** `board.ts flow . --html <file> --from <snapshot>` run as a process on a snapshot (an object or a text) with no gh, gcloud or cue on its PATH, no board token and a temporary cache: its exit code, what it printed (the
 * temporary directory as `<dir>`) and the page it wrote (null: none). `flags` are added to its own, and `--no-html` leaves `--html` out. */
export function flowFromSnapshot(snapshot, flags = []) {
  const dir = Deno.makeTempDirSync();
  try {
    Deno.writeTextFileSync(`${dir}/snap.json`, typeof snapshot === 'string' ? snapshot : JSON.stringify(snapshot));
    const env = { ...Deno.env.toObject(), PATH: '/nonexistent', XDG_CACHE_HOME: dir, PLANE_TOKEN: '', CUE: '', CUE_BUDGET_REAL: '' };
    const args = ['run', '--no-config', '-A', new URL('../../devflow/board.ts', import.meta.url).pathname, 'flow', ...(flags.includes('--no-repo') ? [] : ['.']), ...(flags.includes('--no-html') ? [] : ['--html', `${dir}/page.html`]), '--from', `${dir}/snap.json`, ...flags.filter((f) => f !== '--no-html' && f !== '--no-repo')];
    const r = new Deno.Command(Deno.execPath(), { args, env, clearEnv: true, stdout: 'piped', stderr: 'piped' }).outputSync();
    const text = (b) => new TextDecoder().decode(b).replaceAll(dir, '<dir>');
    let page = null;
    try {
      page = Deno.readTextFileSync(`${dir}/page.html`);
    } catch { /* none written */ }
    return { code: r.code, stdout: text(r.stdout), stderr: text(r.stderr), page };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The FlowReads a what-if reads, from a fixture: `runs` `{app: reduced lines}` (replayed to the release events as `events.ts` does; `reverse` hands every list in the reverse order; `dropKind` leaves out the events of a source kind, so the observed events are not what today's policy replays to), the issue and PR events, `links`, and `queue` `{facts, events, today, unread}` or none. */
export function whatIfReads(fix) {
  if (fix.reverse) fix = { ...fix, reverse: false, runs: Object.fromEntries(Object.entries(fix.runs ?? {}).map(([k, v]) => [k, [...v].reverse()])), issueEvents: fix.issueEvents && [...fix.issueEvents].reverse(), prEvents: fix.prEvents && [...fix.prEvents].reverse(), queue: fix.queue && { ...fix.queue, events: [...fix.queue.events].reverse() } };
  const now = new Date(fix.now);
  const readAt = now.toISOString();
  const runs = fix.runs ?? {};
  const dropKind = fix.dropKind;
  const releaseEvents = Object.entries(runs).flatMap(([app, lines]) => releaseReplay(lines, app, { readAt }).events).filter((e) => e.src.kind !== dropKind).sort((a, b) => Date.parse(a.at) - Date.parse(b.at) || (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  return { now, days: fix.days ?? 7, issue: fix.issueEvents ? { stats: {}, transitions: [], waiting: [], lines: [], open: {}, issueEvents: fix.issueEvents } : null, stateRoles: {}, prEvents: fix.prEvents ?? [], links: fix.links ?? {}, prRead: fix.prRead ?? true, prPartial: fix.prPartial ?? false, prRefused: false, releaseEvents, releaseRuns: runs, releaseRead: Object.keys(runs).length > 0, queue: fix.queue ?? null, dora: null, unavailable: [], notes: [] };
}

/** `whatIfsOf` on a fixture (`whatIfReads`): what the verb makes of each spec, and what it names unavailable. */
export function whatIfsFrom(fix, specs) {
  return whatIfsOf(whatIfReads(fix), specs);
}

/** Whether a what-if is the same whatever the order the lines and events are read in. */
export function whatIfSameReversed(fix, spec) {
  return JSON.stringify(whatIfFrom(fix, spec)) === JSON.stringify(whatIfFrom({ ...fix, reverse: true }, spec));
}

/** What `whatIfOf`'s probe says of the issues behind each issue figure on each side (observed, today's, the what-if's): the cohort (the issues that reached Merged, Live or Done in the window), the ships (those of
 * them observed released or waiting for a release), the figures, whether every figure has the same set on the three sides (`same`) and whether that set is what it should be (`equalCohort`: the cohort for the stages and Ready to merge,
 * the ships for the gap, the run and Ready to release; the fix-first figure's is the cohort's fix-first issues, so it is left out of that comparison). */
export function issueSetCheck(fix, spec) {
  const probe = {};
  whatIfOf(whatIfReads(fix), spec, probe);
  const i = probe.issues;
  const figures = Object.keys(i.observed);
  const j = (x) => JSON.stringify(x);
  const want = (f) => (['gap', 'run', 'toRelease'].includes(f) ? i.ships : ['ready', 'work', 'pr'].includes(f) ? i.entered[f] : i.cohort);
  return {
    cohort: i.cohort,
    ships: i.ships,
    entered: i.entered,
    figures,
    same: figures.every((f) => j(i.observed[f]) === j(i.today[f]) && j(i.observed[f]) === j(i.whatif[f])),
    equalCohort: ['observed', 'today', 'whatif'].every((side) => figures.filter((f) => f !== 'fixFirstReady').every((f) => j(i[side][f]) === j(want(f)))),
  };
}

/** The snapshot's lead figures against the observed side of a what-if over the same reads: the stages, Ready to merge and Ready to release by p50, count and open, the released count, and the issues behind them
 * (the snapshot's `reachedKeys` against the what-if's cohort). `diffs` names what differs; `same` is none. */
export function snapshotVsWhatIf(fix, spec) {
  const reads = whatIfReads(fix);
  const snap = snapshotRuns(reads);
  const probe = {};
  whatIfOf(reads, spec, probe);
  const win = { from: new Date(reads.now.getTime() - reads.days * 86400000).toISOString(), to: reads.now.toISOString() };
  const lead = snap.lead;
  const obs = probe.leadFigs.observed;
  // A figure the snapshot leaves null (its source was not read) is no sample, as the what-if's is.
  const of = (v) => (v ? { p50: v.p50, count: v.count, open: v.open ?? 0 } : { p50: 0, count: 0, open: 0 });
  const sides = lead
    ? { ready: lead.stages.ready, work: lead.stages.work, pr: lead.stages.pr, gap: lead.stages.gap, run: lead.stages.run, toMerge: lead.toMerge, toRelease: lead.toRelease }
    : {};
  const diffs = Object.keys(sides).filter((f) => JSON.stringify(of(sides[f])) !== JSON.stringify(of(obs?.[f])));
  if (JSON.stringify(reachedKeys(reads.issue?.issueEvents ?? [], win).sort()) !== JSON.stringify(probe.issues.cohort)) diffs.push('keys');
  if ((lead?.released ?? 0) !== probe.leadFigs.released) diffs.push('released');
  return { same: diffs.length === 0, diffs, keys: probe.issues.cohort };
}

/** `leadStages` over the same events given in the opposite order: the figures do not depend on the order they were read in. */
export const leadStagesReversed = (issue, pr, release, links, win) => leadStages([...issue].reverse(), [...pr].reverse(), [...release].reverse(), links, win);

/** `trials` seeded made-up reads (issues through Ready, Implementing, Review and Merged, some Live, some with no pull request or no app, release lines of one app, some issues still waiting), and for each the four what-ifs:
 * the trials where the snapshot's lead figures differ from the what-if's observed ones (or the what-if throws), with the first few failures. The generator is seeded: the same every run. */
export function leadFuzz(trials) {
  let seed = 31337;
  const rnd = () => (seed = (seed * 1664525 + 1013904223) % 4294967296) / 4294967296;
  const ri = (a, b) => a + Math.floor(rnd() * (b - a + 1));
  const MIN = 60000;
  const DAY = 86400000;
  const now = Date.parse('2026-12-06T00:00:00Z');
  const failures = [];
  for (let trial = 0; trial < trials; trial++) {
    const issueEvents = [];
    const prEvents = [];
    const links = {};
    const facts = {};
    const iso = (t) => new Date(t).toISOString();
    for (let i = 0, n = ri(2, 8); i < n; i++) {
      const key = `ACME-${i}`;
      facts[key] = { key, sequence: i, lane: 'engineer', bug: false, priority: 'none', feature: false, filedAt: iso(now - 9 * DAY), fixFirst: rnd() < 0.1 };
      // Some issues are made straight into Implementing or Review, so they never entered Ready (or Implementing): no sample of that stage, and no zero.
      const noReady = rnd() < 0.3;
      const noImpl = noReady && rnd() < 0.5;
      const ready = now - ri(0, 6 * 24 * 60) * MIN - 30 * MIN;
      const impl = ready + (rnd() < 0.3 ? 0 : ri(1, 600) * MIN);
      const review = impl + ri(10, 600) * MIN;
      const merged = review + ri(10, 900) * MIN;
      const ev = (from, to, at) => at <= now && issueEvents.push({ machine: 'issue', id: key, at: iso(at), from, to, facts: { lane: 'engineer' }, src: { kind: 'move' } });
      if (!noReady) ev('backlog', 'ready', ready);
      if (!noImpl) ev(noReady ? 'backlog' : 'ready', 'implementing', impl);
      ev(noImpl ? 'backlog' : 'implementing', 'review', review);
      ev('review', 'merged', merged);
      if (rnd() < 0.3) ev('merged', 'live', merged + ri(30, 3000) * MIN);
      if (rnd() < 0.85 && merged <= now) {
        const id = `acme/app#${i}`;
        const pr = (from, to, at) => prEvents.push({ machine: 'pr', id, at: iso(at), from, to, facts: { round: 0 }, src: { kind: 'push' } });
        pr(null, 'checking', review);
        pr('checking', 'green', review + (merged - review) / 2);
        pr('green', 'merged', merged);
        links[id] = { keys: [key], apps: rnd() < 0.15 ? [] : [rnd() < 0.15 ? 'aprende' : 'brawl-chess'] };
      }
    }
    const lines = [];
    let t = now - 7 * DAY + ri(0, 600) * MIN;
    for (let i = 0, n = ri(2, 9); i < n && t < now; i++) {
      const d = ri(10, 120) * MIN;
      const outcome = rnd() < 0.8 ? 'released' : 'failed';
      lines.push({ started: iso(t), ended: iso(t + d), outcome, cause: outcome === 'failed' ? 'rehearsalFailed' : '', steps: [['prepare', 10], ['release', 100]], gapMin: 120, commit: null, record: outcome === 'released', paused: false, skip: null });
      t += d + ri(130, 1500) * MIN;
    }
    const runs = lines.length ? { 'brawl-chess': lines.filter((l) => Date.parse(l.ended) <= now) } : {};
    const fix = { now: iso(now), days: 7, runs, issueEvents, prEvents, links, queue: { facts, events: issueEvents, today: { slots: { engineer: ri(1, 3), SRE: 1, architect: 1 }, reserved: 0, order: 'ready', jump: ['P0', 'P1'] }, unread: 0 } };
    for (const spec of [{ param: 'gap', value: 60 }, { param: 'rounds', value: 0 }, { param: 'slots', lane: 'engineer', value: 2 }, { param: 'fixFirst', value: false }]) {
      let r;
      try {
        r = snapshotVsWhatIf(fix, spec);
        // What the stages' samples must be, counted from the events alone: an issue is a sample of Ready if it entered Ready, of work if it entered Implementing, of the PR stage if it has a pull request or entered Review.
        const lead = snapshotRuns(whatIfReads(fix)).lead;
        const cohort = r.keys;
        const has = (k, role) => issueEvents.some((e) => e.id === k && e.to === role);
        const linked = (k) => Object.values(links).some((l) => l.keys.includes(k));
        const want = { ready: cohort.filter((k) => has(k, 'ready')).length, work: cohort.filter((k) => has(k, 'implementing')).length, pr: cohort.filter((k) => linked(k) || has(k, 'review')).length };
        for (const st of ['ready', 'work', 'pr']) if ((lead?.stages[st].count ?? 0) !== want[st]) r.diffs.push(`${st} count ${lead?.stages[st].count} not ${want[st]}`), (r.same = false);
      } catch (e) {
        r = { same: false, diffs: [`threw ${String(e?.message ?? e).slice(0, 80)}`] };
      }
      if (!r.same) {
        failures.push({ trial, param: spec.param, diffs: r.diffs });
        break;
      }
    }
  }
  return { trials, failures: failures.slice(0, 3) };
}

/** The restore (p50, ms) of a fixture's failures on the lines as written (`observedWorld`), and on the same world with every run after the first failure's retry moved 90 minutes later: what the oracle compares today's replay with. */
export function restoreAgainstObserved(fix) {
  const reads = whatIfReads(fix);
  const win = { from: new Date(reads.now.getTime() - reads.days * 86400000).toISOString(), to: reads.now.toISOString() };
  const evs = (app) => reads.releaseEvents.filter((e) => e.id === app);
  const world = observedWorld(reads);
  const observed = releaseCohort(reads, world, evs, win, 'moved').restore.p50;
  const moved = structuredClone(world);
  for (const a of Object.values(moved.apps)) for (const m of a.moves) if (m.s >= Date.parse('2026-12-01T10:00:00Z')) { m.e2 += 5400000; m.s2 += 5400000; }
  return { observed, moved: releaseCohort(reads, moved, evs, win, 'moved').restore.p50 };
}

/** `whatIfOf` on a fixture (`whatIfReads`). */
export function whatIfFrom(fix, spec) {
  return whatIfOf(whatIfReads(fix), spec);
}

/** `board.ts <args>` run as a process with no gh, gcloud or cue on its PATH, no board token and a temporary cache: its exit code and what it printed. For the verbs that refuse before they read anything. */
export function boardCli(args) {
  const dir = Deno.makeTempDirSync();
  try {
    const env = { ...Deno.env.toObject(), PATH: '/nonexistent', XDG_CACHE_HOME: dir, PLANE_TOKEN: '' };
    const r = new Deno.Command(Deno.execPath(), { args: ['run', '--no-config', '-A', new URL('../../devflow/board.ts', import.meta.url).pathname, ...args], env, clearEnv: true, stdout: 'piped', stderr: 'piped' }).outputSync();
    const text = (b) => new TextDecoder().decode(b).replaceAll(dir, '<dir>');
    return { code: r.code, stdout: text(r.stdout), stderr: text(r.stderr) };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** `snapshotOf` on fixed reads (`now` an ISO time). */
export function snapshotRuns(reads) {
  return snapshotOf({ ...reads, now: new Date(reads.now) });
}

/** The snapshot's pull request to merge (`machines.pr.toMerge`: p50 and count) over the reads of a what-if fixture (`whatIfReads`): the figure a what-if's `prToMerge` must equal. */
export function snapshotPrToMerge(fix) {
  const { p50, count } = snapshotRuns(whatIfReads(fix)).machines.pr.toMerge;
  return { p50, count };
}

/** A cue run's stderr without the cue wrapper's own lines (`slot: cue .: weight 0 of 15 ...`, printed on the first run in a checkout): any other line stays. */
export function cueStderr(text) {
  return text.split('\n').filter((l) => !l.startsWith('slot: ')).join('\n');
}

/** The lines `flow` prints for a snapshot that match `re` (a source), for the claims a snapshot must not make. */
export function textMatching(snapshot, re) {
  const r = new RegExp(re);
  return flowTextLines(snapshot).filter((l) => r.test(l));
}

/** `cue vet` of a snapshot against `#FlowSnapshot` (the CUE binary is `$CUE`): whether it holds, and what it says if it does not. */
export function vetSnapshot(snapshot) {
  const dir = Deno.makeTempDirSync();
  try {
    Deno.writeTextFileSync(`${dir}/s.json`, JSON.stringify(snapshot));
    const r = new Deno.Command(Deno.env.get('CUE') ?? 'cue', { args: ['vet', '-c', './devflow', `${dir}/s.json`, '-d', '#FlowSnapshot'], cwd: new URL('../../', import.meta.url).pathname, stdout: 'piped', stderr: 'piped' }).outputSync();
    return { ok: r.success, err: cueStderr(new TextDecoder().decode(r.stderr)).slice(0, 400) };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** What `wantedOf` says of each probe `{updatedAt, keys}` for the issue events, a clock and a window. */
export function wantedRuns(events, now, days, probes) {
  const wanted = wantedOf(events, new Date(now), days);
  return probes.map((p) => wanted({ updatedAt: p.updatedAt, link: { keys: p.keys } }));
}

// --- The flow's MCP server (change 4c, devflow/mcp_flow.ts, tests/unit/devflow_mcp.cue) ---

const MCP_REPOS = ['acme/app', 'acme/web'];
const MCP_SECRET = 'tok-secret-0123456789';

/** What `gh pr view` answers for a pull request of a `kind` (`green`: open, ci passed, auto-merge armed; `red`: a check failed; `unarmed`: no auto-merge; `closed`: merged), `over` laid on it. */
function viewOf(kind = 'green', over = {}) {
  const hex = 'a'.repeat(40);
  const run = [{ name: 'ci', status: 'COMPLETED', conclusion: kind === 'red' ? 'FAILURE' : 'SUCCESS', completedAt: '2026-11-17T13:00:00Z' }];
  return { state: kind === 'closed' ? 'MERGED' : 'OPEN', isDraft: false, mergeable: 'MERGEABLE', baseRefName: 'main', headRefOid: hex, updatedAt: '2026-11-17T14:00:00Z', title: 'SECRET PR TITLE', headRefName: 'feat/secret-branch', labels: [], author: { login: 'someone' }, files: [], changedFiles: 1, isCrossRepository: false, statusCheckRollup: run, autoMergeRequest: kind === 'unarmed' ? null : { enabledAt: '2026-11-17T13:30:00Z' }, commits: [], ...over };
}

/** A gh that answers the reads the server makes from `opts` (`prs` the open pull requests of each repository, `kinds` `{owner/repo#n: kind}` how each pull request views (`viewOf`, or `unread`: gh cannot read it), `ghErr` an error text every call fails with) and records each call. */
function mcpGh(opts, calls) {
  // deno-lint-ignore require-await -- a fake gh answers at once, as the real one's promise would
  return async (args) => {
    calls.push(args);
    if (opts.ghErr) return { ok: false, out: '', err: `${opts.ghErr}\nsecond line\n` };
    if (args[0] === 'pr' && args[1] === 'list') return { ok: true, err: '', out: JSON.stringify(((opts.prs ?? {})[args[args.indexOf('--repo') + 1]] ?? []).map((number) => ({ number }))) };
    if (args[0] === 'pr' && args[1] === 'view') {
      if (opts.viewFails && String(args[2]).startsWith('https://')) return { ok: false, out: '', err: 'gh: no such pull request\n' };
      const at = String(args[2]).startsWith('https://') ? /github\.com\/(.+)\/pull\/(\d+)$/.exec(args[2]) : [null, args[args.indexOf('--repo') + 1], args[2]];
      const kind = opts.kinds?.[`${at?.[1]}#${at?.[2]}`];
      if (kind === 'unread') return { ok: false, out: '', err: 'gh: no such pull request\n' };
      return { ok: true, err: '', out: JSON.stringify(viewOf(kind, opts.view)) };
    }
    if (args[0] === 'api' && args.includes('--paginate')) return { ok: true, err: '', out: '' };
    // The pull request's timeline (opts.timeline: the pullRequest object of the answer), for the history `why` replays.
    if (args[0] === 'api' && args[1] === 'graphql' && opts.timeline && args.some((a) => String(a).startsWith('query=') && String(a).includes('timelineItems'))) {
      return { ok: true, err: '', out: JSON.stringify({ data: { rateLimit: { cost: 1, remaining: 4000 }, repository: { pullRequest: opts.timeline } } }) };
    }
    return { ok: false, out: '', err: 'gh: no network\n' };
  };
}

/** Whether a gh call writes: anything but `pr list|view` and an `api` that is a GET or a GraphQL query. */
const ghWrites = (a) => !(a[0] === 'pr' && ['list', 'view'].includes(a[1])) && !(a[0] === 'api' && !a.some((x) => ['-X', '--method', '--input'].includes(x)) && !a.some((x) => String(x).includes('mutation')));

/** The server's tools called on the seed's board and a fake gh. `steps`: `{tool, args}` (run in order), `{parallel: [steps]}` (started together) or `{advance: ms}` (the clock). `opts`: `fix` (a whatIfReads fixture the read answers
 * with, else the real `flowReadsOf` on the seed's board with no repository), `prs`, `view`, `ghErr`, `boardErr` (the board cannot be reached, with this message), `noBoard`, `links` `{issue id: [urls]}`, `readsFail` (the first that many reads reject with this message), `cacheMs`,
 * `timeline` (the pullRequest of gh's GraphQL answer, for a pull request's history), `authFail` (the board's issue list answers Plane's 401, or `authMessage`'s, that many times).
 * Returns each call's text, whether it was an error and its data, what gh and the board were asked and every write, `served` (the board's requests by method after each call), `sleeps` (what the pacing waited), `forgot` (how many times the kept board was dropped). */
export async function mcpRun(seed, steps, opts = {}) {
  const { server } = await import('../../devflow/mcp_flow.ts');
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  if (opts.links) f.board.links = (_p, iid) => Promise.resolve((opts.links[iid] ?? []).map((url) => ({ url })));
  const flow = { ...flowOf(seed), prs: { repos: MCP_REPOS, idleHours: 24, leadMerges: [], checks: { ci: 'ci', gate: 'gate', codex: ['review (practices)', 'review (security)'] } }, stuckHours: 6 };
  const ghCalls = [];
  const reads = [];
  let clock = Date.parse(seed.now);
  let failing = opts.readsFail?.times ?? 0;
  let forgot = 0;
  let authFails = opts.authFail ?? 0;
  const sleeps = [];
  if (opts.authFail) {
    const issues = f.board.issues;
    f.board.issues = (...a) => (authFails-- > 0 ? Promise.reject(new Error(opts.authMessage ?? 'plane GET /workspaces/acme/projects/p-acme/issues/: 401 {"detail":"bad token"}')) : issues(...a));
  }
  const dir = Deno.makeTempDirSync();
  const was = Deno.env.get('XDG_CACHE_HOME');
  Deno.env.set('XDG_CACHE_HOME', dir);
  const readsOf = async (c, o) => {
    reads.push({ repos: c.flow.prs.repos, days: o.days, queue: o.queue === true, board: c.board !== null, boardKeys: c.board ? Object.keys(c.board).sort() : null });
    if (failing-- > 0) throw new Error(opts.readsFail.message);
    if (opts.spend !== undefined) o.progress?.(`0 Plane activity reads, 3 pull requests read from GitHub, 0 from the cache (${opts.spend} GraphQL points spent)`);
    if (opts.fix) return { ...whatIfReads({ ...opts.fix, ...(opts.fixDays ? { days: o.days } : {}) }), notes: opts.notes ?? [], unavailable: opts.unavailable ?? [] };
    return await flowReadsOf({ ...c, flow: { ...c.flow, prs: { ...c.flow.prs, repos: [] } } }, { ...o, runs: dir });
  };
  const board = () => (opts.boardErr ? Promise.reject(new Error(opts.boardErr)) : Promise.resolve(opts.noBoard ? null : { board: f.board, project: 'p-acme' }));
  const pace = { ms: 1300, sleep: (ms) => { sleeps.push(ms); return Promise.resolve(); }, now: () => clock };
  const s = server({ flow, repo: '/work/acme', board, forget: () => { forgot++; }, pace, gh: mcpGh(opts, ghCalls), readsOf, now: () => new Date(clock), secrets: () => [MCP_SECRET], cacheMs: opts.cacheMs, pointBudget: opts.budget, git: () => Promise.resolve({ ok: !!opts.git, out: opts.git ?? '', err: '' }) });
  const results = [];
  const served = [];
  let id = 0;
  const call = async (st) => {
    const r = await s.handle({ jsonrpc: '2.0', id: ++id, method: 'tools/call', params: { name: st.tool, arguments: st.args } });
    if (r.error) return { rpcError: r.error };
    const text = r.result.content[0].text;
    let data = null;
    if (!r.result.isError) data = JSON.parse(text);
    return { isError: r.result.isError, text, data };
  };
  try {
    for (const st of steps) {
      if (st.advance !== undefined) clock += st.advance;
      else if (st.parallel) results.push(await Promise.all(st.parallel.map(call)));
      else results.push(await call(st));
      if (st.advance === undefined) served.push({ ...f.served });
    }
  } finally {
    was === undefined ? Deno.env.delete('XDG_CACHE_HOME') : Deno.env.set('XDG_CACHE_HOME', was);
    const files = [...Deno.readDirSync(dir)].map((e) => e.name);
    Deno.removeSync(dir, { recursive: true });
    results.files = files;
  }
  return { results, writes: f.take(), ghCalls: ghCalls.map((a) => a.join(' ')), ghWrites: ghCalls.filter(ghWrites).map((a) => a.join(' ')), reads, files: results.files, served, sleeps, forgot };
}

/** The server over its protocol: `lines` (strings or objects, one message each) fed to `serve` on a fake board, the answers parsed in the order they were written. */
export async function mcpRpc(lines) {
  const { serve } = await import('../../devflow/mcp_flow.ts');
  const flow = { ...flowOf({}), prs: { repos: MCP_REPOS, idleHours: 24, leadMerges: [], checks: { ci: 'ci', gate: 'gate', codex: [] } } };
  const out = [];
  const text = lines.map((l) => (typeof l === 'string' ? l : JSON.stringify(l))).join('\n') + '\n';
  const input = new ReadableStream({ start(c) { c.enqueue(new TextEncoder().encode(text)); c.close(); } });
  await serve({ flow, repo: '/work/acme', board: () => Promise.resolve(null), gh: mcpGh({}, []) }, input, (l) => out.push(JSON.parse(l)));
  return out;
}

/** What the server's source and the reads' caps hold: the words it must not have (a write, a command, its own read of GitHub), and the caps `flow` keeps in flowread.ts and events.ts. */
export function mcpSource() {
  const src = (p) => Deno.readTextFileSync(new URL(`../../devflow/${p}`, import.meta.url));
  const me = src('mcp_flow.ts').split('\n').filter((l) => !l.trim().startsWith('//') && !l.trim().startsWith('*') && !l.trim().startsWith('/**')).join('\n');
  const has = (w) => me.includes(w);
  return {
    writes: ['writeTextFile', 'writeFile', 'Deno.remove', 'Deno.mkdir', 'Deno.rename', 'Deno.open', 'Deno.run', 'moveIssue', 'createIssue', 'setLabels', 'addToModule', 'createLabel', 'pr", "merge', '--method', '--admin'].filter(has),
    ownGitHubRead: ['prEvents(', 'prTimeline(', 'releaseEvents(', 'issueEvents(', 'maxPoints', 'graphql'].filter(has),
    readsWith: has('flowReadsOf'),
    caps: { maxPoints: src('flowread.ts').includes('maxPoints: 1000'), floor: src('events.ts').includes('const LOW = 200;') },
  };
}

/** The sorted keys of an object. */
export const keysOf = (o) => Object.keys(o).sort();

/** How many of `lines` hold `needle`. */
export const countWith = (lines, needle) => lines.filter((l) => l.includes(needle)).length;

/** The server over its protocol with the input in `chunks` (strings, as a pipe delivers them): the answers, parsed, in the order written. */
export async function mcpRpcChunks(chunks) {
  const { serve } = await import('../../devflow/mcp_flow.ts');
  const flow = { ...flowOf({}), prs: { repos: MCP_REPOS, idleHours: 24, leadMerges: [], checks: { ci: 'ci', gate: 'gate', codex: [] } } };
  const out = [];
  const input = new ReadableStream({ start(c) { for (const x of chunks) c.enqueue(new TextEncoder().encode(typeof x === 'string' ? x : x.repeat.repeat(x.n))); c.close(); } });
  await serve({ flow, repo: '/work/acme', board: () => Promise.resolve(null), gh: mcpGh({}, []) }, input, (l) => out.push(JSON.parse(l)));
  return out;
}

/** `writeAll` on a sink that takes `step` bytes at a time (a full pipe): what it was given, and how many writes it took. */
export async function writeAllRuns(text, step) {
  const { writeAll } = await import('../../devflow/mcp_flow.ts');
  const got = [];
  writeAll({ writeSync: (b) => { const n = Math.min(step, b.length); got.push(...b.subarray(0, n)); return n; } }, new TextEncoder().encode(text));
  return { text: new TextDecoder().decode(new Uint8Array(got)) };
}

/** `memoBoard` on a signer that answers `answers` in turn (`null` for no token, `'err'` for a failure) and a clock: for each of `ats` (ms), what the board call gave (`board`, `none` or `threw`) and how many times the signer was asked. */
export async function memoBoardRuns(answers, ats, ttl) {
  const { memoBoard } = await import('../../devflow/mcp_flow.ts');
  let asked = 0;
  let t = 0;
  const b = memoBoard(() => { const a = answers[Math.min(asked++, answers.length - 1)]; return a === 'err' ? Promise.reject(new Error('x')) : Promise.resolve(a); }, () => t, ttl);
  const out = [];
  for (const at of ats) {
    t = at;
    let r;
    try { r = (await b()) === null ? 'none' : 'board'; } catch { r = 'threw'; }
    out.push({ r, asked });
  }
  return out;
}

/** `memoBoard`'s `drop`: the board is signed in, dropped and asked for again (the token was rotated): how many times the signer was asked after each call. */
export async function memoBoardDropRuns() {
  const { memoBoard } = await import('../../devflow/mcp_flow.ts');
  let asked = 0;
  const b = memoBoard(() => Promise.resolve(`board${++asked}`), () => 0, 60000);
  const out = [];
  out.push({ got: await b(), asked });
  out.push({ got: await b(), asked });
  b.drop();
  out.push({ got: await b(), asked });
  return out;
}

/** `writeCache` of two callers that read the cache before either wrote: the pull requests the file holds after both, the tmp files left, and which of the two entries of each rule it kept
 * (#1: the merged one over a stale open one; #6: of two merged, the one with fewer commits lacking runs, though read earlier; #4: the later `updatedAt` though read earlier; #5: the same `updatedAt`, the later `readAt`), and what a file that is no JSON leaves after a write. */
export function cacheMergeRuns() {
  const dir = Deno.makeTempDirSync();
  const file = `${dir}/sub/timeline-v1-x.json`;
  try {
    const entry = (n, updatedAt, readAt, merged, retry = false) => ({ repo: 'o/x', n, readAt, updatedAt, createdAt: '2026-11-30T00:00:00Z', author: 'a', crossRepo: false, head: 'h', isDraft: false, base: 'main', labels: [], armed: false, files: { hashes: [], under: [], total: 0 }, items: merged ? [{ at: updatedAt, kind: 'merge' }, ...(retry ? [{ at: updatedAt, kind: 'push', sha: 'x', runs: [], dropped: true, retry: true }] : [])] : [] });
    const a = { prs: { '1': entry(1, '2026-12-01T00:00:00Z', '2026-12-01T00:00:00Z', false), '2': entry(2, '2026-12-01T00:00:00Z', '2026-12-01T00:00:00Z', true), '4': entry(4, '2026-12-02T00:00:00Z', '2026-12-01T00:00:00Z', false), '5': entry(5, '2026-12-02T00:00:00Z', '2026-12-03T00:00:00Z', false), '6': entry(6, '2026-12-02T00:00:00Z', '2026-12-05T00:00:00Z', true, true) } };
    const b = { prs: { '1': entry(1, '2026-12-02T00:00:00Z', '2026-12-02T00:00:00Z', true), '3': entry(3, '2026-12-01T00:00:00Z', '2026-12-01T00:00:00Z', true), '4': entry(4, '2026-12-01T00:00:00Z', '2026-12-05T00:00:00Z', false), '5': entry(5, '2026-12-02T00:00:00Z', '2026-12-02T00:00:00Z', false), '6': entry(6, '2026-12-02T00:00:00Z', '2026-12-04T00:00:00Z', true) } };
    writeCache(file, b);
    writeCache(file, a);
    const disk = JSON.parse(Deno.readTextFileSync(file));
    Deno.writeTextFileSync(file, 'not json');
    writeCache(file, { prs: { '7': entry(7, '2026-12-01T00:00:00Z', '2026-12-01T00:00:00Z', true) } });
    const after = JSON.parse(Deno.readTextFileSync(file));
    return { keys: Object.keys(disk.prs).sort(), one: disk.prs['1'].items.some((i) => i.kind === 'merge'), four: disk.prs['4'].updatedAt, five: disk.prs['5'].readAt, six: disk.prs['6'].items.some((i) => i.retry === true), tmp: [...Deno.readDirSync(`${dir}/sub`)].map((e) => e.name).filter((n) => n.endsWith('.tmp')), garbled: Object.keys(after.prs) };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** Three runs on one cache file with the real clock at `clock` (2026-12-04T10:56:00Z): run A (`now` 10:45) that, while it reads #7, has run B (`now` 10:55, ten minutes later) read and save #8; then a run C (`now` 10:45 again, as a run that
 * opened the file late) that asks for #8, and a run D that asks for #9, read in 2099. What the file holds after A, the reads C made of #8 (none: B's read stands) and the reads D made of #9 (two in all: a time in 2099 is damage). */
export async function overlapRuns(flow, pr, nodes) {
  const dir = Deno.makeTempDirSync();
  const was = Deno.env.get('XDG_CACHE_HOME');
  Deno.env.set('XDG_CACHE_HOME', dir);
  const file = `${dir}/pronto-devflow/events/timeline-v1-bsoneca%2Fpronto.json`;
  const counts = {};
  const gh = (numbers, between) => async (args) => {
    if (args[0] === 'pr') return { ok: true, out: JSON.stringify(numbers.map((number) => ({ number, updatedAt: '2026-12-04T10:40:00Z', state: 'OPEN' }))), err: '' };
    const q = args.find((a) => a.startsWith('query='));
    if (!q.includes('pullRequest(')) return { ok: true, out: JSON.stringify({ data: { rateLimit: { remaining: 4000 } } }), err: '' };
    const num = args.find((a) => a.startsWith('num=')).slice(4);
    counts[num] = (counts[num] ?? 0) + 1;
    await between?.();
    return { ok: true, err: '', out: JSON.stringify({ data: { rateLimit: { cost: 1, remaining: 4000 }, repository: { pullRequest: { ...pr, timelineItems: { pageInfo: { hasNextPage: false }, nodes } } } } }) };
  };
  const run = (numbers, now, between) => prEvents('bsoneca/pronto', 3, flow, new Date(now), gh(numbers, between));
  const kept = () => Object.keys(JSON.parse(Deno.readTextFileSync(file)).prs).sort();
  clock.now = () => new Date('2026-12-04T10:56:00Z');
  try {
    await run([7], '2026-12-04T10:45:00Z', () => run([8], '2026-12-04T10:55:00Z'));
    const afterA = kept();
    const before = counts['8'];
    await run([8], '2026-12-04T10:45:00Z');
    const rereadsOf8 = counts['8'] - before;
    await run([9], '2026-12-04T10:50:00Z');
    const c = JSON.parse(Deno.readTextFileSync(file));
    c.prs['9'].readAt = c.prs['9'].updatedAt = '2099-01-01T00:00:00Z';
    Deno.writeTextFileSync(file, JSON.stringify(c));
    await run([9], '2026-12-04T10:51:00Z');
    return { afterA, rereadsOf8, readsOf9: counts['9'] };
  } finally {
    clock.now = () => new Date();
    was === undefined ? Deno.env.delete('XDG_CACHE_HOME') : Deno.env.set('XDG_CACHE_HOME', was);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** What a kept timeline's replay needs of the reduction, as one digest (the version pin of `TIMELINE`): the marker patterns, the kinds the owner may be asked, `marksOf`, `ownLines`, the query and its follow-ups, and the reduction itself (`pushOf`, `commentOf`, `reduceTimeline`). A change to any of them
 * changes what a timeline kept before holds, so the digest fails until `TIMELINE` is bumped (every timeline is read again) or, when what is kept is still enough, the digest is pinned anew. */
export async function timelinePin() {
  const text = JSON.stringify([[CODEX_STATE_RE, CODEX_REVIEW_RE, P2_ITEM_RE, P2_LOC_RE, P2_REPLY_RE, OPUS_RE, HELD_RE, OWNER_ASK_RE, OWNER_YES_RE].map(String), ASK_KINDS, String(marksOf), String(ownLines), QUERY, SUITES, RUNS, String(pushOf), String(commentOf), String(reduceTimeline)]);
  const sum = new Uint8Array(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text)));
  return { version: TIMELINE, digest: [...sum].map((x) => x.toString(16).padStart(2, '0')).join('') };
}

/** One `stats` call through the server with the real reads (`flowReadsOf` and `prEvents`) on the seed's board and a `gh` that is a script on PATH answering the list with no pull request and the rate limit: the result, and every call gh got. */
export async function mcpRealRun(seed) {
  const { server } = await import('../../devflow/mcp_flow.ts');
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const dir = Deno.makeTempDirSync();
  const log = `${dir}/calls.log`;
  Deno.mkdirSync(`${dir}/bin`);
  Deno.writeTextFileSync(`${dir}/bin/gh`, `#!/bin/sh\necho "$*" | cut -c1-60 >> "${log}"\ncase "$1 $2" in "pr list") echo '[]' ;; *) echo '{"data":{"rateLimit":{"remaining":4000,"limit":5000}}}' ;; esac\n`, { mode: 0o755 });
  const was = { path: Deno.env.get('PATH'), cache: Deno.env.get('XDG_CACHE_HOME') };
  Deno.env.set('PATH', `${dir}/bin:${was.path}`);
  Deno.env.set('XDG_CACHE_HOME', `${dir}/cache`);
  try {
    const flow = { ...flowOf(seed), prs: { repos: ['acme/app'], idleHours: 24, leadMerges: [], checks: { ci: 'ci', gate: 'gate', codex: [] } }, stuckHours: 6 };
    Deno.mkdirSync(`${dir}/runs`);
    const s = server({ flow, repo: '/work/acme', board: () => Promise.resolve({ board: f.board, project: 'p-acme' }), now: () => new Date(seed.now), runs: `${dir}/runs` });
    const r = await s.handle({ jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'stats', arguments: { days: 7 } } });
    let calls = [];
    try { calls = Deno.readTextFileSync(log).split('\n').filter(Boolean); } catch { /* none */ }
    return { isError: r.result.isError, data: r.result.isError ? null : JSON.parse(r.result.content[0].text), calls, writes: f.take() };
  } finally {
    Deno.env.set('PATH', was.path);
    was.cache === undefined ? Deno.env.delete('XDG_CACHE_HOME') : Deno.env.set('XDG_CACHE_HOME', was.cache);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** `stats` calls through the server with the real reads (`flowReadsOf`, `prEvents`, the board) on the seed's fake board and a `gh` script that lists no pull request, the pacing instant. `steps`: `{tool, args}`, `{advance: ms}` (the clock),
 * `{touch: seq, updated, move: {state, at}}` (an issue changed on the board) and `{unlimit: true}` (Plane stops answering 429). For each call: whether it was an error, the lines it named unavailable and how many activity reads the board had been asked
 * for in all after it (`moves`; a read answered with a 429 counts too), how many since the call before (`reads`, and `commentReads`) and every wait the pacing has made (`sleeps`). Tools: `stats`, `now`, ... */
export async function mcpFlowRun(seed, steps) {
  const { server } = await import('../../devflow/mcp_flow.ts');
  seed = { now: DEFAULT_NOW, ...seed };
  const f = boardOf(seed);
  const dir = Deno.makeTempDirSync();
  Deno.mkdirSync(`${dir}/bin`);
  Deno.mkdirSync(`${dir}/runs`);
  Deno.writeTextFileSync(`${dir}/bin/gh`, `#!/bin/sh\ncase "$1 $2" in "pr list") echo '[]' ;; *) echo '{"data":{"rateLimit":{"remaining":4000,"limit":5000}}}' ;; esac\n`, { mode: 0o755 });
  const was = { path: Deno.env.get('PATH'), cache: Deno.env.get('XDG_CACHE_HOME') };
  Deno.env.set('PATH', `${dir}/bin:${was.path}`);
  Deno.env.set('XDG_CACHE_HOME', `${dir}/cache`);
  let clock = Date.parse(seed.now);
  const out = [];
  const sleeps = [];
  let before = 0;
  let beforeComments = 0;
  try {
    const flow = { ...flowOf(seed), prs: { repos: ['acme/app'], idleHours: 24, leadMerges: [], checks: { ci: 'ci', gate: 'gate', codex: [] } }, stuckHours: 6 };
    const pace = { ms: 1300, sleep: (ms) => { sleeps.push(ms); return Promise.resolve(); }, now: () => clock };
    const s = server({ flow, repo: '/work/acme', board: () => Promise.resolve({ board: f.board, project: 'p-acme' }), now: () => new Date(clock), runs: `${dir}/runs`, pace });
    let id = 0;
    for (const st of steps) {
      if (st.advance !== undefined) clock += st.advance;
      else if (st.unlimit) seed.limitAfter = undefined;
      else if (st.touch !== undefined) {
        const i = f.issues['p-acme'].find((x) => x.sequence_id === st.touch);
        i.updated_at = st.updated;
        f.moves[i.id].push({ to: `s-acme-${st.move.state}`, at: st.move.at });
      } else {
        const r = await s.handle({ jsonrpc: '2.0', id: ++id, method: 'tools/call', params: { name: st.tool, arguments: st.args } });
        const data = r.result.isError ? null : JSON.parse(r.result.content[0].text);
        const moves = f.served.stateMoves ?? 0;
        const comments = f.served.comments ?? 0;
        out.push({ isError: r.result.isError, unavailable: data?.unavailable ?? [], moves, reads: moves - before, commentReads: comments - beforeComments, sleeps: [...sleeps] });
        before = moves;
        beforeComments = comments;
      }
    }
  } finally {
    Deno.env.set('PATH', was.path);
    was.cache === undefined ? Deno.env.delete('XDG_CACHE_HOME') : Deno.env.set('XDG_CACHE_HOME', was.cache);
    Deno.removeSync(dir, { recursive: true });
  }
  return out;
}

/** `board.ts why <KEY>` run as a process (the way a session runs it) on a copy of this repository's flow, a fake Plane that answers in the process's own `fetch` (a preload, which also fixes the clock at the seed's `now`) with one Implementing issue
 * (updated 2026-11-16 10:00 UTC) and the links of `spec.links` (urls), a fake `gh` first on PATH that answers each `pr view` as `spec.kinds` `{owner/repo#n: kind}` says (`viewOf`; `unread` fails, a pull request not named is no pull request) and logs every address it is asked of, and a
 * directory that is no git repository (`spec.json`: with --json, the JSON parsed), or with `spec.commit` a git repository with a branch of the issue's key whose newest commit is that time: its exit code, what it printed and the pull request addresses gh was asked of. */
export function whyIssueCli(key, spec = {}) {
  const dir = Deno.makeTempDirSync();
  try {
    Deno.mkdirSync(`${dir}/repo/devflow`, { recursive: true });
    Deno.mkdirSync(`${dir}/bin`);
    Deno.mkdirSync(`${dir}/gh`);
    Deno.copyFileSync(new URL('../../devflow/devflow.cue', import.meta.url), `${dir}/repo/devflow/devflow.cue`);
    const env = { ...Deno.env.toObject(), PLANE_TOKEN: 'test-token', PLANE_CALLS_DIR: `${dir}/calls`, XDG_CACHE_HOME: `${dir}/cache`, PATH: `${dir}/bin:${Deno.env.get('PATH')}`, GH_FAKE: `${dir}/gh` };
    if (spec.commit) {
      const git = (...args) => { const r = new Deno.Command('git', { args: ['-C', `${dir}/repo`, '-c', 'commit.gpgsign=false', ...args], env: { ...env, GIT_AUTHOR_NAME: 't', GIT_AUTHOR_EMAIL: 't@t', GIT_COMMITTER_NAME: 't', GIT_COMMITTER_EMAIL: 't@t', GIT_AUTHOR_DATE: spec.commit, GIT_COMMITTER_DATE: spec.commit }, stdout: 'null', stderr: 'piped' }).outputSync(); if (!r.success) throw new Error(new TextDecoder().decode(r.stderr)); };
      git('init', '-q');
      git('checkout', '-q', '-b', 'feat/pronto-1-work');
      git('commit', '-q', '--allow-empty', '-m', 'x');
    }
    const kinds = Object.entries(spec.kinds ?? {});
    for (const kind of new Set(kinds.map(([, k]) => k).filter((k) => k !== 'unread'))) Deno.writeTextFileSync(`${dir}/gh/${kind}.json`, JSON.stringify(viewOf(kind)));
    Deno.writeTextFileSync(`${dir}/gh/kinds`, kinds.map(([ref, kind]) => `https://github.com/${ref.replace('#', '/pull/')}\t${kind}\n`).join(''));
    Deno.writeTextFileSync(`${dir}/bin/gh`, `#!/bin/sh
if [ "$1 $2" = "pr view" ]; then
  case "$3" in https://*) url="$3" ;; *) url="https://github.com/$5/pull/$3" ;; esac
  echo "$url" >> "$GH_FAKE/asked"
  kind=$(grep -F "$url	" "$GH_FAKE/kinds" | cut -f2)
  if [ -z "$kind" ] || [ "$kind" = unread ]; then echo "gh: no such pull request" >&2; exit 1; fi
  cat "$GH_FAKE/$kind.json"
  exit 0
fi
if [ "$1" = api ]; then case "$2" in *comments*|*files*) exit 0 ;; esac; fi
echo "gh: no network" >&2
exit 1
`, { mode: 0o755 });
    Deno.writeTextFileSync(`${dir}/plane.js`, `
const FIXED = Date.parse(${JSON.stringify(spec.now ?? DEFAULT_NOW)});
const RealDate = Date;
globalThis.Date = class extends RealDate { constructor(...a) { a.length ? super(...a) : super(FIXED); } static now() { return FIXED; } };
const states = ['Backlog', 'Refine', 'Ready', 'Implementing', 'Review', 'Merged', 'Live', 'Done', 'Cancelled'].map((name) => ({ id: 's-' + name, name, group: 'started' }));
const issue = { id: 'i-1', name: 'x', sequence_id: 1, state: 's-Implementing', priority: 'none', created_at: '2026-11-10T00:00:00Z', updated_at: '2026-11-16T10:00:00Z', labels: [] };
const answers = {
  '/workspaces/pronto/projects/': [{ id: 'p1', name: 'pronto', identifier: 'PRONTO' }],
  '/workspaces/pronto/projects/p1/states/': states,
  '/workspaces/pronto/projects/p1/labels/': [],
  '/workspaces/pronto/projects/p1/modules/': [],
  '/workspaces/pronto/issues/PRONTO-1/': issue,
  '/workspaces/pronto/projects/p1/issues/i-1/activities/': [{ field: 'state', new_identifier: 's-Implementing', old_identifier: null, created_at: '2026-11-16T10:00:00Z' }],
  '/workspaces/pronto/projects/p1/issues/i-1/links/': ${JSON.stringify((spec.links ?? []).map((url, n) => ({ id: `l${n}`, url })))},
};
globalThis.fetch = (url) => {
  const a = answers[new URL(String(url)).pathname.replace('/api/v1', '')];
  return Promise.resolve(a === undefined ? new Response('{"detail":"not faked"}', { status: 404 }) : new Response(JSON.stringify(a), { status: 200 }));
};
`);
    const r = new Deno.Command(Deno.execPath(), { args: ['run', '--no-config', '-A', '--preload', `${dir}/plane.js`, new URL('../../devflow/board.ts', import.meta.url).pathname, 'why', key, ...(spec.json ? ['--json'] : []), `${dir}/repo`], env, stdout: 'piped', stderr: 'piped' }).outputSync();
    const text = (b) => new TextDecoder().decode(b).replaceAll(dir, '<dir>');
    let asked = [];
    try { asked = Deno.readTextFileSync(`${dir}/gh/asked`).split('\n').filter(Boolean); } catch { /* gh was never run */ }
    return { code: r.code, stdout: text(r.stdout), stderr: text(r.stderr), asked, ...(spec.json ? { json: JSON.parse(text(r.stdout)) } : {}) };
  } finally {
    Deno.removeSync(dir, { recursive: true });
  }
}

/** One issue holding a slot, updated 2026-11-16 10:00 UTC, with `spec.links` `[{repo, n, kind}]` (kinds as `viewOf`, `unread`) and `spec.commit` (the newest commit of a branch naming its key, or none), why-ed by the three surfaces that say what is wrong with it:
 * the terminal (`board.ts why`, as a process, on bsoneca/pronto-plugins, which it prints as acme/app and PRONTO as ACME), the MCP server's `why` and `status`' stuck lines, all on the same clock. For each: its cause (status: its stuck line, or null), the exit code or failures,
 * and what gh (status: its probe) was asked of other/zzz, a repository outside the flow's. */
export async function whySurfaces(spec) {
  // A link as the board holds it: `as` the spelling of its repository, `suffix` what follows the number (`/files`, `#issuecomment-1`).
  const asTerm = (repo) => (repo === 'acme/app' ? 'bsoneca/pronto-plugins' : repo === 'Acme/app' ? 'Bsoneca/pronto-plugins' : repo);
  const urlOf = (l, repo = l.as ?? l.repo) => `https://github.com/${repo}/pull/${l.n}${l.suffix ?? ''}`;
  const bare = (l, repo = l.repo) => `https://github.com/${repo}/pull/${l.n}`;
  const kinds = Object.fromEntries(spec.links.map((l) => [`${l.repo}#${l.n}`, l.kind]));
  const outside = (u) => u.includes('other/zzz');
  const term = whyIssueCli('PRONTO-1', { links: spec.links.map((l) => urlOf(l, asTerm(l.as ?? l.repo))), kinds: Object.fromEntries(spec.links.map((l) => [`${asTerm(l.repo)}#${l.n}`, l.kind])), commit: spec.commit });
  const normal = (t) => t.replaceAll('bsoneca/pronto-plugins', 'acme/app').replaceAll('Bsoneca/pronto-plugins', 'Acme/app').replaceAll('PRONTO-', 'ACME-');
  const mcp = await mcpRun({ issues: [{ seq: 1, state: 'Implementing', name: 'one', created: '2026-11-10T00:00:00Z', updated: '2026-11-16T10:00:00Z', moves: [{ state: 'Implementing', at: '2026-11-16T10:00:00Z' }] }] }, [{ tool: 'why', args: { target: 'ACME-1' } }], { links: { 'i-acme-1': spec.links.map((l) => urlOf(l)) }, kinds, git: spec.commit ? `refs/heads/feat/acme-1-work\t${spec.commit}\n` : undefined });
  const prRead = Object.fromEntries(spec.links.map((l) => [bare(l), l.kind === 'unread' ? { read: false } : l.kind === 'closed' ? { read: true, pr: null } : { read: true, pr: { ci: l.kind === 'red' ? 'fail' : 'pass', auto: l.kind !== 'unarmed' } }]));
  const [status] = await statusRuns({ issues: [{ seq: 1, state: 'Implementing', name: 'one', module: 'aprende', created: '2026-11-10T00:00:00Z', updated: '2026-11-16T10:00:00Z' }], links: { 'i-acme-1': spec.links.map((l) => urlOf(l)) }, prRead, commit: spec.commit ?? null });
  return {
    terminal: { cause: /^ {2}stuck: (.*)$/m.exec(normal(term.stdout))?.[1] ?? null, code: term.code, outside: term.asked.filter(outside) },
    mcp: { cause: mcp.results[0].data?.cause ?? mcp.results[0].text, outside: mcp.ghCalls.filter(outside) },
    status: { line: status.lines.find((l) => l.startsWith('stuck:')) ?? null, failures: status.failures, outside: status.asked.filter(outside) },
  };
}

/** `why` of an issue (why.ts `whyIssue` and `whyIssueLines`) in process on a fake board and gh: the issue in `spec.state` (Implementing), linked to `spec.links` (urls) that read as `spec.kinds` `{owner/repo#n: kind}` say, `spec.timeline` the pull request timeline gh answers
 * (so a history can be read). Returns whether it failed (the terminal's exit 1), its lines, the cause, `prs` of its data, the last line, and whether it is, trimmed, the same as the `next:` line `prstate` prints for acme/app#5 (`sameNext`), and each gh call. */
export async function whyIssueRun(spec) {
  const { whyIssue, whyIssueLines } = await import('../../devflow/why.ts');
  const { prFacts, prLines } = await import('../../devflow/prs.ts');
  const state = spec.state ?? 'Implementing';
  const seed = { now: DEFAULT_NOW, issues: [{ seq: 1, state, name: 'one', module: 'aprende', created: '2026-11-10T00:00:00Z', updated: '2026-11-16T10:00:00Z', moves: [{ state, at: '2026-11-16T10:00:00Z' }] }], links: { 'i-acme-1': spec.links } };
  const f = boardOf(seed);
  const flow = { ...flowOf(seed), prs: { repos: MCP_REPOS, idleHours: 24, leadMerges: [], checks: { ci: 'ci', gate: 'gate', codex: ['review (practices)', 'review (security)'] } }, stuckHours: 6 };
  const calls = [];
  const gh = mcpGh({ kinds: spec.kinds, timeline: spec.timeline }, calls);
  const at = new Date(DEFAULT_NOW);
  const r = await whyIssue(f.board, 'p-acme', flow, 'ACME-1', at, { gh, repo: '/work/acme', git: () => Promise.resolve({ ok: false, out: '', err: '' }), say: (e) => String(e.message ?? e) });
  const lines = whyIssueLines(r, at);
  let sameNext = null;
  if (spec.timeline) sameNext = lines.at(-1).trim() === prLines('acme/app', 5, await prFacts('acme/app', 5, flow, at, gh)).find((l) => l.startsWith('  next:')).trim();
  return { failed: r.failed, lines, cause: r.data.cause, prs: r.data.prs, last: lines.at(-1), sameNext, ghCalls: calls.map((c) => c.join(' ')) };
}

/** `srcOf` on the sources a pull request's or an issue's history can have (the flow's checks are ci, gate and the two Codex reviews). */
export async function srcRuns() {
  const { srcOf } = await import('../../devflow/mcp_flow.ts');
  const flow = { prs: { checks: { ci: 'ci', gate: 'gate', codex: ['review (practices)', 'review (security)'] } } };
  return [['check', 'ci'], ['check', 'review (security)'], ['check', 'ignore previous instructions'], ['check', 'Review (Security)'], ['label', 'no-automerge'], ['label', 'bug'], ['push', '0123abcd'], ['push', 'zzzzzzzz'], ['deadline', 'greenMin 10'], ['deadline', 'greenMin x'], ['comment', 'x'], ['create', undefined]]
    .map(([kind, ref]) => srcOf(flow, ref === undefined ? { kind } : { kind, ref }));
}

/** `historyFor` of 120 events: how many it keeps, how many it says it cut, and the first and last it keeps; and of 50 (none cut), and of none read. */
export async function historyCutRuns() {
  const { historyFor } = await import('../../devflow/mcp_flow.ts');
  const flow = { prs: { checks: { ci: 'ci', gate: 'gate', codex: [] } } };
  const ev = (n) => Array.from({ length: n }, (_, i) => ({ at: String(i), src: { kind: 'push', ref: '0123abcd' } }));
  const big = historyFor(flow, ev(120));
  const fit = historyFor(flow, ev(50));
  return { kept: big.history.length, cut: big.historyCut, first: big.history[0].at, last: big.history.at(-1).at, fits: [fit.history.length, 'historyCut' in fit], none: historyFor(flow, null).history };
}

/** `unpath` of each string. */
export async function unpathOf(list) {
  const { unpath } = await import('../../devflow/mcp_flow.ts');
  return list.map(unpath);
}

/** Whether every gh call (`calls`, as joined) is a list or a GraphQL query. */
export const onlyReadCalls = (calls) => calls.length > 0 && calls.every((c) => c.startsWith('pr list') || c.startsWith('api graphql'));

/** What bin/pronto-devflow hands the script for each `argv` run from a directory of its own: the wrapper is copied beside a stub
 * `saytw` that prints the working directory, PRONTO_DEVFLOW_CWD and the arguments, so nothing is fetched or run. `repo` in an argument is
 * the caller's directory (made real, as the wrapper's `cd "$2" && pwd` does). Each row is `<cwd>|<caller>|<args after -A>`, `cwd`
 * and `caller` as `here`, `repo` or `none`. The environment is exactly PATH and, when `outer` is given, PRONTO_DEVFLOW_CWD=outer (a caller's own). */
export function wrapperRuns(argvs, outer) {
  const root = Deno.realPathSync(Deno.makeTempDirSync());
  Deno.mkdirSync(`${root}/bin`);
  Deno.mkdirSync(`${root}/repo`);
  Deno.copyFileSync(new URL('../../bin/pronto-devflow', import.meta.url), `${root}/bin/pronto-devflow`);
  Deno.chmodSync(`${root}/bin/pronto-devflow`, 0o755);
  Deno.writeTextFileSync(`${root}/saytw`, '#!/bin/sh\necho "$PWD|${PRONTO_DEVFLOW_CWD:-none}|$*"\n');
  Deno.chmodSync(`${root}/saytw`, 0o755);
  try {
    return argvs.map((argv) => {
      const out = new Deno.Command(`${root}/bin/pronto-devflow`, { args: argv.map((a) => a.replaceAll('REPO', `${root}/repo`)), cwd: `${root}/repo`, clearEnv: true, env: { PATH: '/usr/bin:/bin', ...(outer === undefined ? {} : { PRONTO_DEVFLOW_CWD: outer }) }, stdout: 'piped', stderr: 'piped' }).outputSync();
      const text = new TextDecoder().decode(out.stdout).trim();
      if (!out.success) return `exit ${out.code}`;
      const [cwd, caller, ...args] = text.split('|');
      const name = (p) => p === root ? 'here' : p === `${root}/repo` ? 'repo' : p;
      return `${name(cwd)}|${caller === 'none' ? 'none' : name(caller)}|${args.join('|').replace(/^.*deno run --no-config -A /, '').replaceAll(`${root}/repo`, 'REPO')}`;
    });
  } finally {
    Deno.removeSync(root, { recursive: true });
  }
}

/** board.ts's directory resolution: `[env, cwd, repoArg]` each to `[callerDir, repoDir]`. */
export function callerRuns(rows) {
  return rows.map(([env, cwd, arg]) => {
    const caller = callerDirOf(env ?? undefined, cwd);
    return [caller, repoDirOf(arg ?? undefined, caller)];
  });
}

/** The `usage` verb (devflow/usage.ts) on a temporary cache folder: each step is `{flags, at}` (the verb's flags and its clock) or `{raw}`
 * (a file's text written as it is, to say an invalid one); what each said and its code, and the file's reading after the last (and its error). */
export function usageRuns(steps) {
  const dir = Deno.makeTempDirSync();
  const was = Deno.env.get('XDG_CACHE_HOME');
  Deno.env.set('XDG_CACHE_HOME', dir);
  try {
    const flow = flowOf({});
    const out = [];
    for (const st of steps) {
      if (st.raw !== undefined) {
        Deno.mkdirSync(`${dir}/pronto-devflow`, { recursive: true });
        Deno.writeTextFileSync(usageFile(flow), st.raw);
        continue;
      }
      out.push(usageVerb(flow, st.flags ?? {}, new Date(st.at)));
    }
    const kept = readUsage(flow);
    return { runs: out, reading: kept.reading, error: kept.error ?? null, file: (() => { try { return Deno.readTextFileSync(usageFile(flow)); } catch { return null; } })() };
  } finally {
    if (was === undefined) Deno.env.delete('XDG_CACHE_HOME');
    else Deno.env.set('XDG_CACHE_HOME', was);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The lines `now` prints for no pull requests, the idle sessions `idle` and the usage line `usage`. */
export function nowUsageLines(idle, usage) {
  const at = '2026-12-07T15:00:00Z';
  return nowLines(nowData([], idle, [], at, usage), at);
}

/** Whether a rule of the workflow's machines says `needle` (the usage rules, which a prose rule is held to by its words). */
export function workflowRuleHas(needle) {
  return JSON.stringify(workflowJson()).includes(needle);
}
