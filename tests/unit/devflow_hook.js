// The board hook's pull request step (devflow/hook.ts) on fakes: `run` is `tell` on a fake board and clock, `connectRun` the board's first read,
// `planeTell` and `githubTell` `tell` over the real Plane and GitHub adapters on a fake fetch, `finishRun` the deadline and the order of the two
// steps, `prState` what status reads of a pull request from gh's answer. `reads` are what the board answers to each read of the issue in turn (the
// last answer repeats), so a case says "fails twice, then works" or "keeps failing". The clock only moves when the hook waits, and `breaker` (ms
// after the start) is what the shared breaker file holds. Only what the hook says, its exit, the waits it made and what it wrote come back.
import { annotated, connect, finish, isMissing, tell } from '../../devflow/hook.ts';
import { prStateOf } from '../../devflow/now.ts';
import { Plane } from '../../devflow/plane.ts';
import { GitHubProjects } from '../../devflow/github-projects.ts';

const ANSWERS = {
  ok: null,
  down: Object.assign(new Error('plane GET /workspaces/acme/issues/ACME-7/: 503 bad gateway\nmore'), { status: 503 }),
  weird: Object.assign(new Error('plane GET /x: 503 50% done\rnext'), { status: 503 }),
  breaker: new Error('plane unavailable until 20:17 BRT (GET /workspaces/acme/issues/ACME-7/)'),
  missing: Object.assign(new Error('plane GET /workspaces/acme/issues/ACME-7/: 404 {"error":"The requested resource does not exist."}'), { status: 404, missing: true }),
  // A 404 that is not Plane's: a proxy's page.
  proxy404: Object.assign(new Error('plane GET /workspaces/acme/issues/ACME-7/: 404 <html>Not Found</html>'), { status: 404, missing: false }),
};

const PR = { number: 5, title: 'ACME-7: x', html_url: 'https://github.com/acme/app/pull/5' };
const FLOW = { roles: { review: 'Review', merged: 'Merged', implementing: 'Implementing' }, infra: [], design: [] };
const STATES = [{ id: 'review', name: 'Review' }, { id: 'merged', name: 'Merged' }, { id: 'implementing', name: 'Implementing' }];

/** A fake clock that moves only when the hook waits: `breaker` the offset of `down-until`, `open` the urls of pull requests that are open. */
function clockOf({ breaker = null, open = [] } = {}) {
  let t = 1_000_000;
  const start = t;
  const waits = [];
  const log = [];
  return {
    waits,
    log,
    clock: {
      now: () => t,
      sleep: (ms) => (waits.push(ms), (t += ms), Promise.resolve()),
      until: () => Promise.resolve(breaker === null ? null : start + breaker),
      say: (l) => log.push(l),
      open: (url) => Promise.resolve(open.includes(url)),
    },
  };
}

/** `tell` for ACME-7 in Review (`state`), whose pull request #5 has `event` ("merged" unless the spec says), with `reads` answered in turn
 * ("ok", "down" (a 503), "weird" (a 503 whose text holds a % and a CR), "breaker" (refused: the breaker is open), "missing" (Plane's 404), "proxy404"),
 * the later calls failing as `later` says ("missing": the link read answers a Plane 404), `breaker` the offset of `down-until`, `warn` the hook's
 * --warn, `moveLost` that the first move is made and its answer lost (a timeout), `commentFails` how many comments fail first, `links` the
 * issue's links and `open` those of them that are open pull requests. */
export async function run({ reads = ['ok'], later = null, breaker = null, warn = false, event = 'merged', state = 'review', moveLost = false, commentFails = 0, links = [], open = [] } = {}) {
  const { clock, waits, log } = clockOf({ breaker, open });
  const wrote = [];
  let asked = 0;
  let at = state;
  let lost = moveLost;
  let failing = commentFails;
  const board = {
    states: () => Promise.resolve(STATES),
    modulesByIssue: () => Promise.resolve(new Map()),
    issue: () => {
      const a = ANSWERS[reads[Math.min(asked++, reads.length - 1)]];
      return a ? Promise.reject(a) : Promise.resolve({ id: 'i7', sequence_id: 7, name: 'x', state: at, description_html: '<p>x</p>' });
    },
    links: () => (later === 'missing' ? Promise.reject(ANSWERS.missing) : Promise.resolve([...links, ...wrote.filter((w) => w.startsWith('link ')).map((w) => w.slice(5))].map((url) => ({ url })))),
    link: (_p, _id, url) => (wrote.push(`link ${url}`), Promise.resolve({})),
    moveIssue: (_p, _id, to) => {
      wrote.push(`move ${to}`);
      at = to;
      if (lost) {
        lost = false;
        return Promise.reject(Object.assign(new Error('plane PATCH /issues/i7/: timeout'), { status: 'timeout' }));
      }
      return Promise.resolve({});
    },
    comment: (_p, _id, html) => {
      if (failing > 0) {
        failing--;
        return Promise.reject(Object.assign(new Error('plane POST comments: 503 bad gateway'), { status: 503 }));
      }
      wrote.push(`comment ${html}`);
      return Promise.resolve({});
    },
  };
  const r = await tell({ board, project: 'p' }, 'ACME-7', PR, event, event, FLOW, warn, clock);
  return { say: r.say, code: r.code, waits, reads: asked, wrote, log };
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
    if (a === 'noproject') return Promise.reject(Object.assign(new Error('no project ACME in acme: run bin/pronto connect plane'), { missing: true }));
    return Promise.resolve({ board: {}, project: 'p' });
  };
  const r = await connect('ACME-7', {}, warn, clock, clock.now() + 150_000, open);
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
    return { missing: isMissing(error), status: error.status ?? null, one: before, say: r.say.slice(0, 40), code: r.code, waits: waits.length, fetches };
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
