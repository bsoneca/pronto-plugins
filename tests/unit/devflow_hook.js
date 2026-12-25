// The board hook's pull request step (devflow/hook.ts) on fakes: `run` is `tell` on a fake board and clock, `connectRun` the board's first read,
// `planeTell` and `githubTell` `tell` over the real Plane and GitHub adapters on a fake fetch, `finishRun` the deadline and the order of the two
// steps, `prState` what status reads of a pull request from gh's answer. `reads` are what the board answers to each read of the issue in turn (the
// last answer repeats), so a case says "fails twice, then works" or "keeps failing". The clock only moves when the hook waits, and `breaker` (ms
// after the start) is what the shared breaker file holds. Only what the hook says, its exit, the waits it made and what it wrote come back.
import { boardOf } from '../../devflow/spec.ts';
import { annotated, connect, DEADLINE_MS, finish, isMissing, realClock, tell, TRY_FOR_MS } from '../../devflow/hook.ts';
import { prStateOf } from '../../devflow/now.ts';
import { Plane } from '../../devflow/plane.ts';
import { GitHubProjects } from '../../devflow/github-projects.ts';

const ANSWERS = {
  ok: null,
  down: Object.assign(new Error('plane GET /workspaces/acme/issues/ACME-7/: 503 bad gateway\nmore'), { status: 503 }),
  weird: Object.assign(new Error('plane GET /x: 503 50% done\rnext'), { status: 503 }),
  breaker: new Error('plane unavailable until 20:17 BRT (GET /workspaces/acme/issues/ACME-7/)'),
  missing: new Error('plane GET /workspaces/acme/issues/ACME-7/: 404 {"error":"The requested resource does not exist."}'),
  // Plane's 404 after its retry budget was spent: still the same answer.
  missingBudget: new Error('plane GET /workspaces/acme/issues/ACME-7/: 404 {"detail":"Not found."} (retry budget of 6 spent)'),
  // Not the issue's own read, or not Plane's words, or no answer at all.
  wrongPath: new Error('plane GET /workspaces/acme/projects/: 404 {"error":"The requested resource does not exist."}'),
  // Plane's words, but not a 404.
  words503: new Error('plane GET /workspaces/acme/issues/ACME-7/: 503 {"error":"The requested resource does not exist."}'),
  pageNotFound: new Error('plane GET /workspaces/acme/issues/ACME-7/: 404 {"error":"Page not found."}'),
  timeout: new Error('plane GET /workspaces/acme/issues/ACME-7/: timeout TimeoutError: signal timed out'),
  // A 404 that is not Plane's: a proxy's page.
  proxy404: new Error('plane GET /workspaces/acme/issues/ACME-7/: 404 <html>Not Found</html>'),
};

const PR = { number: 5, title: 'ACME-7: x', html_url: 'https://github.com/acme/app/pull/5' };
const BOARD = { board: { project: { identifier: 'ACME' }, workspace: 'acme' } };
const FLOW = { roles: { review: 'Review', merged: 'Merged', implementing: 'Implementing', live: 'Live', done: 'Done' }, infra: [], design: [] };
const STATES = [{ id: 'review', name: 'Review' }, { id: 'merged', name: 'Merged' }, { id: 'implementing', name: 'Implementing' }, { id: 'live', name: 'Live' }, { id: 'done', name: 'Done' }];

/** A fake clock that moves only when the hook waits: `breaker` the offset of `down-until`, `open` the urls of pull requests that are open. */
function clockOf({ breaker = null, open = [], unreadable = [] } = {}) {
  let t = 1_000_000;
  const start = t;
  const waits = [];
  const log = [];
  const calls = { open: 0 };
  return {
    waits,
    log,
    calls,
    clock: {
      now: () => t,
      sleep: (ms) => (waits.push(ms), (t += ms), Promise.resolve()),
      until: () => Promise.resolve(breaker === null ? null : start + breaker),
      say: (l) => log.push(l),
      open: (url) => (calls.open++, unreadable.includes(url) ? Promise.reject(new Error('gh: HTTP 404: Not Found')) : Promise.resolve(open.includes(url))),
    },
  };
}

/** `tell` for ACME-7 in Review (`state`), whose pull request #5 has `event` ("merged" unless the spec says), with `reads` answered in turn
 * ("ok", "down" (a 503), "weird" (a 503 whose text holds a % and a CR), "breaker" (refused: the breaker is open), "missing" (Plane's 404), "proxy404"),
 * the later calls failing as `later` says ("missing": the link read answers a Plane 404), `breaker` the offset of `down-until`, `warn` the hook's
 * --warn, `moveLost` that the first move is made and its answer lost (a timeout), `commentFails` how many comments fail first, `links` the
 * issue's links, `open` those of them that are open pull requests and `unreadable` those gh cannot read, `commentLost` that the first comment is stored and its answer lost, `commentFailsAlways` that every comment fails, `closedAt` the event's closed_at and `moves` the issue's state moves (`{to, at}`), `failMove` that the first move fails without
 * being made and `then` what changes before the next try (`{state}` set by someone, `{link}` another pull request opened). */
export async function run({ reads = ['ok'], later = null, breaker = null, warn = false, event = 'merged', state = 'review', moveLost = false, commentFails = 0, links = [], open = [], unreadable = [], failMove = false, then = null, commentLost = false, commentFailsAlways = false, closedAt = null, moves = [] } = {}) {
  const opened = [...open];
  const { clock, waits, log, calls } = clockOf({ breaker, open: opened, unreadable });
  const wrote = [];
  let asked = 0;
  let at = state;
  let lost = moveLost;
  let failing1 = failMove;
  const extra = [];
  let failing = commentFails;
  const comments = [];
  let lostComment = commentLost;
  const board = {
    states: () => Promise.resolve(STATES),
    modulesByIssue: () => Promise.resolve(new Map()),
    issue: () => {
      const a = ANSWERS[reads[Math.min(asked++, reads.length - 1)]];
      return a ? Promise.reject(a) : Promise.resolve({ id: 'i7', sequence_id: 7, name: 'x', state: at, description_html: '<p>x</p>' });
    },
    links: () => (later === 'missing' ? Promise.reject(ANSWERS.missing) : Promise.resolve([...links, ...extra, ...wrote.filter((w) => w.startsWith('link ')).map((w) => w.slice(5))].map((url) => ({ url })))),
    link: (_p, _id, url) => (wrote.push(`link ${url}`), Promise.resolve({})),
    moveIssue: (_p, _id, to) => {
      if (failing1) {
        // The move is not made, and before the next try the world changes: the issue is moved by someone (`then.state`) or another pull request opens (`then.link`).
        failing1 = false;
        wrote.push(`move? ${to}`);
        if (then?.state) at = then.state;
        if (then?.link) (extra.push(then.link), opened.push(then.link));
        return Promise.reject(Object.assign(new Error('plane PATCH /issues/i7/: 503 bad gateway'), { status: 503 }));
      }
      wrote.push(`move ${to}`);
      at = to;
      if (lost) {
        lost = false;
        return Promise.reject(Object.assign(new Error('plane PATCH /issues/i7/: timeout'), { status: 'timeout' }));
      }
      return Promise.resolve({});
    },
    comments: () => Promise.resolve(comments.map((html) => ({ html, at: '2026-11-17T10:00:00Z' }))),
    stateMoves: () => Promise.resolve(moves),
    comment: (_p, _id, html) => {
      if (commentFailsAlways) return Promise.reject(Object.assign(new Error('plane POST comments: 503 bad gateway'), { status: 503 }));
      if (lostComment) {
        // Stored, and the answer lost: the board holds the comment though the call failed.
        lostComment = false;
        comments.push(html);
        wrote.push(`comment ${html}`);
        return Promise.reject(Object.assign(new Error('plane POST comments: 504 gateway timeout'), { status: 504 }));
      }
      if (failing > 0) {
        failing--;
        return Promise.reject(Object.assign(new Error('plane POST comments: 503 bad gateway'), { status: 503 }));
      }
      wrote.push(`comment ${html}`);
      comments.push(html);
      return Promise.resolve({});
    },
  };
  const r = await tell({ board, project: 'p' }, 'ACME-7', closedAt ? { ...PR, closed_at: closedAt } : PR, event, event, FLOW, warn, clock);
  return { say: r.say, code: r.code, waits, reads: asked, wrote, log, opens: calls.open };
}

/** `connect` (the board's first read, the projects) for ACME-7: `reads` answered in turn ("ok", "down" (a 503), "breaker" (refused), "noproject" (the
 * board answered and has no such project)), `noToken` (boardOf answers null), `warn` the hook's --warn, `breaker` the offset of `down-until`. */
export async function connectRun({ reads = ['ok'], noToken = false, warn = false, breaker = null } = {}) {
  const { clock, waits } = clockOf({ breaker });
  let asked = 0;
  const open = () => {
    const a = reads[Math.min(asked++, reads.length - 1)];
    if (noToken) return Promise.resolve(null);
    if (a === 'down') return Promise.reject(Object.assign(new Error('plane GET /workspaces/acme/projects/: 503 bad gateway'), { status: 503 }));
    if (a === 'breaker') return Promise.reject(new Error('plane unavailable until 20:17 BRT (GET /workspaces/acme/projects/)'));
    if (a === 'noprojectother') return Promise.reject(new Error('no project ACME in other: run bin/pronto connect plane'));
    if (a === 'noproject') return Promise.reject(new Error('no project ACME in acme: run bin/pronto connect plane'));
    return Promise.resolve({ board: {}, project: 'p' });
  };
  const r = await connect('ACME-7', BOARD, warn, clock, clock.now() + 150_000, open);
  return { ok: 'b' in r, say: r.say ?? null, code: r.code ?? 0, waits, reads: asked };
}

/** `tell` over the real Plane class whose fetch answers `status` with `body` (`ct` its content type) to every call: what the hook says, its exit, how many
 * requests were made and what `isMissing` says of the error the Plane class throws for it. */
export async function planeTell({ status = 404, body = '{"error":"The requested resource does not exist."}', ct = 'application/json', warn = false } = {}) {
  const dir = Deno.makeTempDirSync();
  const keep = { calls: Deno.env.get('PLANE_CALLS_DIR'), fetch: globalThis.fetch };
  Deno.env.set('PLANE_CALLS_DIR', dir);
  let fetches = 0;
  globalThis.fetch = () => (fetches++, Promise.resolve(new Response(body, { status, headers: { 'content-type': ct } })));
  try {
    const plane = new Plane('https://plane.test', 'ws', 'tok');
    const error = await plane.issue('ACME-7').catch((e) => e);
    const before = fetches;
    const { clock, waits } = clockOf();
    const r = await tell({ board: plane, project: 'p' }, 'ACME-7', PR, 'merged', 'closed', FLOW, warn, clock);
    return { missing: isMissing(error), one: before, say: r.say.slice(0, 40), code: r.code, waits: waits.length, fetches };
  } finally {
    globalThis.fetch = keep.fetch;
    keep.calls === undefined ? Deno.env.delete('PLANE_CALLS_DIR') : Deno.env.set('PLANE_CALLS_DIR', keep.calls);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** `tell` over the real GitHub board (devflow/github-projects.ts) whose GraphQL answers what GitHub answers for a number that is no issue
 * (`data.repository.issue` null with a NOT_FOUND error): what the hook says, its exit and the requests made. */
export async function githubTell({ warn = false } = {}) {
  const keep = globalThis.fetch;
  let fetches = 0;
  globalThis.fetch = () => {
    fetches++;
    return Promise.resolve(new Response(JSON.stringify({ data: { repository: { issue: null } }, errors: [{ type: 'NOT_FOUND', path: ['repository', 'issue'], message: 'Could not resolve to an Issue with the number of 7.' }] }), { status: 200 }));
  };
  try {
    const gh = new GitHubProjects('acme', 'app', 'board', 'ACME', 'tok');
    const { clock, waits } = clockOf();
    const r = await tell({ board: { issue: (k) => gh.issue(k) }, project: 'p' }, 'ACME-7', PR, 'merged', 'closed', FLOW, warn, clock);
    return { say: r.say, code: r.code, waits: waits.length, fetches };
  } finally {
    globalThis.fetch = keep;
  }
}

/** `finish` with a board step that `step` says ends as: "ok" (exit 0), "fail" (exit 1) or "hang" (never), and a flip step that is "ok" or "hang",
 * raced against 40 ms: what was said, the exit and how many times the flip step ran. */
export async function finishRun({ step = 'ok', flips = 'ok' } = {}) {
  const said = [];
  let flipped = 0;
  const never = () => new Promise(() => {});
  const code = await finish(
    5,
    'ACME-7',
    () => (step === 'hang' ? never() : Promise.resolve(step === 'fail' ? { say: '::error::ACME-7: down', code: 1 } : { say: '#7 Review → Merged', code: 0 })),
    () => (flipped++, flips === 'hang' ? never() : Promise.resolve()),
    40,
    (l) => said.push(l),
  );
  return { code, said: said.map((l) => l.replace(/in \d+ minutes/, 'in N minutes')), flipped };
}

/** `annotated` of a text. */
export const annotate = (s) => annotated(s);

/** What status reads of a pull request (now.ts `prStateOf`) when gh answers `answer`. */
export async function prState(answer) {
  return await prStateOf('https://github.com/acme/app/pull/1', () => Promise.resolve({ ok: true, out: JSON.stringify({ autoMergeRequest: null, statusCheckRollup: [], labels: [], comments: [], ...answer }), err: '' }));
}

/** `hook.ts pr` run as a process (the way the job runs it) on a merged pull request of PRONTO-1 in Review, a fake Plane answering in the process's own
 * `fetch` (a preload), and a fake `gh` whose `api` call (the flip step's) sleeps `slow` seconds, under a deadline of 10 s that runs from the start of the
 * process, cue's evaluation of devflow.cue included (`cueDelay` seconds slower, as a busy machine is): the exit, whether it ended well before the slow call
 * did, and what it printed. A flip step still pending when the move was told must not keep the process alive. The margins are wide (10 s against a cue 2 s
 * late, 60 s of gh) so the machine's speed does not decide the case; the sleeping gh is ended by its own pid. */
export function processRun({ slow = 60, cueDelay = 0, plane = 'ok', tryMs = null } = {}) {
  const dir = Deno.makeTempDirSync();
  try {
    Deno.mkdirSync(`${dir}/repo/devflow`, { recursive: true });
    Deno.mkdirSync(`${dir}/bin`);
    Deno.copyFileSync(new URL('../../devflow/devflow.cue', import.meta.url), `${dir}/repo/devflow/devflow.cue`);
    // gh says its pid and becomes the sleep, so the case can end exactly it (the hook exits and leaves it behind).
    Deno.writeTextFileSync(`${dir}/bin/gh`, `#!/bin/sh\necho $$ > "${dir}/gh.pid"\nexec sleep ${slow}\n`, { mode: 0o755 });
    const path = Deno.env.get('PATH') ?? '';
    const cue = Deno.env.get('CUE') || path.split(':').map((d) => `${d}/cue`).find((f) => { try { return Deno.statSync(f).isFile; } catch { return false; } }) || 'cue';
    if (cueDelay) Deno.writeTextFileSync(`${dir}/bin/cue`, `#!/bin/sh\nsleep ${cueDelay}\nexec "${cue}" "$@"\n`, { mode: 0o755 });
    Deno.writeTextFileSync(`${dir}/event.json`, JSON.stringify({ action: 'closed', repository: { full_name: 'acme/app' }, pull_request: { number: 5, title: 'PRONTO-1: x', html_url: 'https://github.com/acme/app/pull/5', merged: true, labels: [], head: { ref: 'x' }, base: { sha: 'a' }, merge_commit_sha: 'b' } }));
    Deno.writeTextFileSync(`${dir}/plane.js`, `
const states = ['Backlog', 'Refine', 'Ready', 'Implementing', 'Review', 'Merged', 'Live', 'Done', 'Cancelled'].map((name) => ({ id: 's-' + name, name, group: 'started' }));
const issue = { id: 'i-1', name: 'x', sequence_id: 1, state: 's-Review', priority: 'none', description_html: '<p>x</p>', labels: [] };
const answers = {
  '/workspaces/pronto/projects/': [{ id: 'p1', name: 'pronto', identifier: 'PRONTO' }],
  '/workspaces/pronto/projects/p1/states/': states,
  '/workspaces/pronto/projects/p1/modules/': [],
  '/workspaces/pronto/projects/p1/issues/': [issue],
  '/workspaces/pronto/issues/PRONTO-1/': issue,
  '/workspaces/pronto/projects/p1/issues/i-1/links/': [],
};
globalThis.fetch = (url, init) => {
  if (${JSON.stringify(plane)} === '401') return Promise.resolve(new Response('{"detail":"Invalid API key"}', { status: 401, headers: { 'content-type': 'application/json' } }));
  const a = init?.method && init.method !== 'GET' ? {} : answers[new URL(String(url)).pathname.replace('/api/v1', '')];
  return Promise.resolve(a === undefined ? new Response('{"error":"not faked"}', { status: 404, headers: { 'content-type': 'application/json' } }) : new Response(JSON.stringify(a), { status: 200 }));
};
`);
    const env = { ...Deno.env.toObject(), PLANE_TOKEN: 'test-token', PLANE_CALLS_DIR: `${dir}/calls`, XDG_CACHE_HOME: `${dir}/cache`, PATH: `${dir}/bin:${Deno.env.get('PATH')}`, GITHUB_EVENT_PATH: `${dir}/event.json`, HOOK_DEADLINE_MS: plane === '401' ? '30000' : '10000', ...(tryMs ? { HOOK_TRY_MS: String(tryMs) } : {}), ...(cueDelay ? { CUE: `${dir}/bin/cue` } : {}) };
    const t0 = Date.now();
    const r = new Deno.Command(Deno.execPath(), { args: ['run', '--no-config', '-A', '--preload', `${dir}/plane.js`, new URL('../../devflow/hook.ts', import.meta.url).pathname, 'pr', `${dir}/repo`, '--warn'], env, stdout: 'piped', stderr: 'piped' }).outputSync();
    const ms = Date.now() - t0;
    const out = new TextDecoder().decode(r.stdout).replaceAll(dir, '<dir>');
    return { code: r.code, early: ms < slow * 1000 / 2, lines: out.split('\n').filter(Boolean), last: out.split('\n').filter(Boolean).at(-1) ?? null, err: new TextDecoder().decode(r.stderr).slice(0, 300) };
  } finally {
    try {
      Deno.kill(Number(Deno.readTextFileSync(`${dir}/gh.pid`).trim()), 'SIGTERM');
    } catch { /* gh was never run, or is gone */ }
    Deno.removeSync(dir, { recursive: true });
  }
}

/** The deadline and the retry window a hook has when nothing shortens them (the cases' process runs set HOOK_DEADLINE_MS and HOOK_TRY_MS). */
export const defaults = () => ({ deadline: DEADLINE_MS, tryFor: TRY_FOR_MS });

/** The real clock's `open` (gh through the shell) on a fake `gh` first on PATH that answers `state` ("OPEN", "MERGED"), or fails when it is "fail". */
export async function openCheck(state) {
  const dir = Deno.makeTempDirSync();
  const was = Deno.env.get('PATH');
  try {
    Deno.writeTextFileSync(`${dir}/gh`, state === 'fail' ? '#!/bin/sh\necho "gh: HTTP 404: Not Found" >&2\nexit 1\n' : `#!/bin/sh\necho ${state}\n`, { mode: 0o755 });
    Deno.env.set('PATH', `${dir}:${was}`);
    return await realClock.open('https://github.com/acme/app/pull/9').then((v) => ({ open: v }), (e) => ({ threw: e.message }));
  } finally {
    Deno.env.set('PATH', was);
    Deno.removeSync(dir, { recursive: true });
  }
}

/** `connect` with the real `boardOf` and the real Plane class on the process's own `fetch` (a fake, since the adapter's address is https): the projects
 * it lists (`projects`, a list of identifiers) or the `status` it answers instead, `warn` the hook's --warn. What the hook says, its exit, the waits and
 * how many requests were made. */
export async function connectReal({ projects = ['ACME'], status = 200, warn = false } = {}) {
  const dir = Deno.makeTempDirSync();
  const keep = { calls: Deno.env.get('PLANE_CALLS_DIR'), token: Deno.env.get('PLANE_TOKEN'), fetch: globalThis.fetch };
  Deno.env.set('PLANE_CALLS_DIR', dir);
  Deno.env.set('PLANE_TOKEN', 'tok');
  let fetches = 0;
  globalThis.fetch = () => {
    fetches++;
    return Promise.resolve(status === 200 ? new Response(JSON.stringify({ results: projects.map((identifier, n) => ({ id: `p${n}`, name: identifier, identifier })) }), { status }) : new Response('{"detail":"bad gateway"}', { status }));
  };
  try {
    const { clock, waits } = clockOf();
    const flow = { kind: 'plane', board: { kind: 'plane', host: 'plane.test', workspace: 'acme', project: { identifier: 'ACME', name: 'acme' } }, token: { kind: 'env', name: 'PLANE_TOKEN' } };
    const r = await connect('ACME-7', flow, warn, clock, clock.now() + 150_000, boardOf);
    return { ok: 'b' in r, say: r.say ?? null, code: r.code ?? 0, waits: waits.length, fetches };
  } finally {
    globalThis.fetch = keep.fetch;
    keep.calls === undefined ? Deno.env.delete('PLANE_CALLS_DIR') : Deno.env.set('PLANE_CALLS_DIR', keep.calls);
    keep.token === undefined ? Deno.env.delete('PLANE_TOKEN') : Deno.env.set('PLANE_TOKEN', keep.token);
    Deno.removeSync(dir, { recursive: true });
  }
}
