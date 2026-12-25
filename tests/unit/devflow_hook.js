// The board hook's pull request step (devflow/hook.ts `tell`) on a fake board and a fake clock: `reads` are what the board answers
// to each read of the issue in turn (the last answer repeats), so a case says "fails twice, then works" or "keeps failing". The
// clock only moves when the hook waits, and `breaker` (ms after the start) is what the shared breaker file holds. Only what the hook
// says, its exit, the waits it made and what it wrote come back.
import { tell } from '../../devflow/hook.ts';

const ANSWERS = {
  ok: null,
  down: Object.assign(new Error('plane GET /workspaces/acme/issues/ACME-7/: 503 bad gateway\nmore'), { status: 503 }),
  breaker: new Error('plane unavailable until 20:17 BRT (GET /workspaces/acme/issues/ACME-7/)'),
  missing: Object.assign(new Error('plane GET /workspaces/acme/issues/ACME-7/: 404 {"detail":"not found"}'), { status: 404 }),
};

/** `tell` for ACME-7 in Review, whose pull request #5 merged (`event` "merged" unless the spec says), with `reads` answered in turn
 * ("ok", "down" (a 503), "breaker" (refused: the breaker is open), "missing" (a 404)), the later calls failing as `later` says
 * ("missing": the link read answers 404), `breaker` the offset of `down-until` and `warn` the hook's --warn. */
export async function run({ reads = ['ok'], later = null, breaker = null, warn = false, event = 'merged' } = {}) {
  let t = 1_000_000;
  const start = t;
  const log = [];
  const waits = [];
  const wrote = [];
  let asked = 0;
  const board = {
    states: () => Promise.resolve([{ id: 'review', name: 'Review' }, { id: 'merged', name: 'Merged' }, { id: 'implementing', name: 'Implementing' }]),
    modulesByIssue: () => Promise.resolve(new Map()),
    issue: () => {
      const a = ANSWERS[reads[Math.min(asked++, reads.length - 1)]];
      return a ? Promise.reject(a) : Promise.resolve({ id: 'i7', sequence_id: 7, name: 'x', state: 'review', description_html: '<p>x</p>' });
    },
    links: () => (later === 'missing' ? Promise.reject(ANSWERS.missing) : Promise.resolve([])),
    link: (_p, _id, url) => (wrote.push(`link ${url}`), Promise.resolve({})),
    moveIssue: (_p, _id, state) => (wrote.push(`move ${state}`), Promise.resolve({})),
    comment: (_p, _id, html) => (wrote.push(`comment ${html}`), Promise.resolve({})),
  };
  const flow = { roles: { review: 'Review', merged: 'Merged', implementing: 'Implementing' }, infra: [], design: [] };
  const clock = {
    now: () => t,
    sleep: (ms) => (waits.push(ms), (t += ms), Promise.resolve()),
    until: () => Promise.resolve(breaker === null ? null : start + breaker),
    say: (l) => log.push(l),
  };
  const pr = { number: 5, title: 'ACME-7: x', html_url: 'https://github.com/acme/app/pull/5' };
  const r = await tell({ board, project: 'p' }, 'ACME-7', pr, event, event, flow, warn, clock);
  return { say: r.say, code: r.code, waits, reads: asked, wrote, log };
}
