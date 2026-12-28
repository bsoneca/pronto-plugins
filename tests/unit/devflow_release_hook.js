// The release hook (devflow/hook.ts tellReleased) over the real Plane adapter on a fake Plane: `fetch` answers the few addresses the hook
// uses from a small made-up board in memory, `gh` is a script on PATH that knows each pull request's merge commit, and the checkout is a
// temporary git repository. What comes back is what the hook wrote, what it said, and the board it left.
import { tellReleased } from '../../devflow/hook.ts';
import { gated, gateOf } from '../../devflow/released.ts';
import { Plane } from '../../devflow/plane.ts';

const STATES = ['Backlog', 'Refine', 'Ready', 'Implementing', 'Review', 'Merged', 'Live', 'Done', 'Cancelled'];
const FLOW = {
  roles: Object.fromEntries(STATES.map((s) => [s.toLowerCase(), s])),
  infra: ['infra'],
  design: ['design'],
  waitLabel: 'waits-release',
  flagsHeld: [],
  board: { host: 'plane.test', workspace: 'acme', project: { identifier: 'ACME' } },
};
const pr = (n) => `https://github.com/acme/app/pull/${n}`;

/** Pull requests 1 to 9 are in the release, 10 to 19 merged after it, any other is not merged. */
const SEED = [
  { n: 1, state: 'Merged', prs: [1] },
  { n: 2, state: 'Merged', prs: [2], flag: 'new_door' },
  { n: 3, state: 'Merged', prs: [10] },
  { n: 4, state: 'Merged', prs: [4], modules: ['shop', 'infra'] },
  { n: 5, state: 'Live', prs: [5] },
  { n: 6, state: 'Live', prs: [6], flag: 'old_door' },
  { n: 7, state: 'Implementing', prs: [7], name: 'Flip lamp on in shop', labels: ['waits-release'] },
  // In the release's pull requests, and not the app's: in no module, or in another app's.
  { n: 8, state: 'Merged', prs: [8], modules: [] },
  { n: 9, state: 'Merged', prs: [9], modules: ['other'] },
  { n: 10, state: 'Done', name: 'Flip bell on in shop', completed: '2026-01-01T00:00:00Z' },
  { n: 11, state: 'Merged', prs: [1], modules: ['shop', 'plugins'] },
  { n: 12, state: 'Merged', prs: [1], modules: ['shop', 'design'] },
  { n: 13, state: 'Implementing', prs: [11], name: 'Flip wick on in shop', labels: ['waits-release'] },
  { n: 14, state: 'Merged', prs: [10, 1] },
];

/** The fake Plane. `spec` is a case's (see `run`). */
function planeOf(seed, spec) {
  let clock = Date.parse('2026-11-01T00:00:00Z');
  const tick = () => new Date(clock += 60_000).toISOString();
  const names = ['shop', 'other', 'infra', 'design', 'plugins'];
  const issues = seed.map((i) => ({
    id: `i${i.n}`, sequence_id: i.n, name: i.name ?? `Issue ${i.n}`, state: i.state, labels: i.labels ?? [], completed_at: i.completed ?? null, updated_at: tick(),
    description_html: `<p>text</p>${i.flag ? `<p>Flag: ${i.flag}</p>` : ''}`,
    modules: i.modules ?? ['shop'], links: (i.prs ?? []).map(pr), comments: (i.comments ?? []).map((html) => ({ html, at: tick() })), moves: i.moves ?? [{ to: i.state, at: tick() }],
  }));
  // Comments made since the issue came to its state, as a stopped run leaves one.
  seed.forEach((i, x) => issues[x].comments.push(...(i.late ?? []).map((html) => ({ html, at: tick() }))));
  const board = { issues, writes: [], left: Infinity, most: 0, calls: 0 };
  let flying = 0;
  const row = ({ modules: _m, links: _l, comments: _c, moves: _v, ...i }) => i;
  const answer = (method, url, body) => {
    const path = url.pathname.replace('/api/v1/workspaces/acme/', '');
    const at = path.split('/').filter(Boolean);
    const q = url.searchParams;
    const page = (rows) => {
      const size = Math.min(Number(q.get('per_page')), spec.pages ?? Infinity);
      const from = q.get('cursor') ? Number(q.get('cursor').split(':')[1]) * size : 0;
      return { results: rows.slice(from, from + size), total_results: rows.length, next_page_results: from + size < rows.length, next_cursor: `${size}:${from / size + 1}:0` };
    };
    if (method === 'GET') {
      const bad = spec.fail && path.includes(spec.fail) && (!spec.failPage || q.get('cursor')?.includes(`:${spec.failPage}:`));
      if (bad) return [400, { error: 'no' }];
      if (at[0] === 'issues' && at[1] === 'search') return [200, { issues: issues.filter((i) => i.name.toLowerCase().includes(q.get('search').toLowerCase())).map(({ id, name, sequence_id }) => ({ id, name, sequence_id })) }];
      if (at[0] === 'issues') return [200, row(issues.find((i) => `ACME-${i.sequence_id}` === at[1]))];
      const [, , what, id, sub] = at;
      if (what === 'states') return [200, page(STATES.map((s) => ({ id: s, name: s })))];
      if (what === 'labels') return [200, page([{ id: 'waits-release', name: 'waits-release' }])];
      if (what === 'modules' && !id) return [200, page(names.map((n) => ({ id: n, name: n })))];
      if (what === 'modules') {
        const r = page(issues.filter((i) => i.modules.includes(id)).map(row));
        if (spec.short && id === 'shop' && board.short !== 0) (board.short = (board.short ?? spec.short) - 1, r.total_results++);
        return [200, r];
      }
      const i = issues.find((x) => x.id === id);
      if (sub === 'links') return [200, page(i.links.map((u, x) => ({ id: `l${x}`, url: u })))];
      if (sub === 'comments') return [200, page(i.comments.map((c, x) => ({ id: `c${x}`, comment_html: c.html, created_at: c.at })))];
      if (sub === 'activities') return [200, page(i.moves.map((m, x) => ({ id: `a${x}`, field: 'state', new_identifier: m.to, created_at: m.at })))];
    }
    const [, , what, id, sub] = at;
    const i = issues.find((x) => x.id === id);
    if (what === 'modules') {
      for (const x of body.issues) issues.find((y) => y.id === x).modules.push(id);
      return [201, {}, `module ${body.issues} ${id}`];
    }
    if (method === 'POST' && !id) {
      const made = { id: `i${issues.length + 1}`, sequence_id: issues.length + 1, completed_at: null, updated_at: tick(), modules: [], links: [], comments: [], moves: [], ...body };
      issues.push(made);
      return [201, row(made), `create ${made.name}`];
    }
    if (sub === 'comments') return (i.comments.push({ html: body.comment_html, at: tick() }), [201, {}, `comment ${id} ${body.comment_html}`]);
    if (sub === 'links') return (i.links.push(body.url), [201, {}, `link ${id} ${body.url}`]);
    Object.assign(i, body);
    if (body.state) i.moves.push({ to: body.state, at: tick() });
    return [200, row(i), body.state ? `move ${id} ${body.state}` : `labels ${id} [${body.labels}]`];
  };
  board.fetch = async (address, init) => {
    const url = new URL(address);
    if (url.host !== 'plane.test') return new Response(JSON.stringify({ value: true }), { status: 200 });
    board.calls++;
    board.most = Math.max(board.most, ++flying);
    await new Promise((ok) => setTimeout(ok, 1));
    flying--;
    // Stopped: nothing gets through any more, as when the process is killed.
    if (board.left <= 0) return new Response('{}', { status: 400 });
    const [status, body, wrote] = answer(init.method, url, init.body && JSON.parse(init.body));
    // Someone else's change, made once the hook has read the issue's links: all it decides from is read by then.
    if (spec.change && url.pathname.endsWith(`/issues/i${spec.change.n}/links/`)) Object.assign(issues.find((i) => i.sequence_id === spec.change.n), spec.change.set);
    if (wrote) {
      board.writes.push(wrote);
      // The write that was the last one is made, and its answer is lost.
      if (--board.left <= 0) return new Response('{}', { status: 400 });
    }
    return new Response(JSON.stringify(body), { status });
  };
  return board;
}

const git = async (dir, ...args) => {
  const r = await new Deno.Command('git', { args: ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@example.com', ...args], stdout: 'piped', stderr: 'piped' }).output();
  if (!r.success) throw new Error(new TextDecoder().decode(r.stderr));
  return new TextDecoder().decode(r.stdout).trim();
};

/** Follows what the hook starts, on `plane` and as child processes, and answers how to wait for its end: a read that fails ends the hook while the
 * others still run, and they use the checkout, `gh` and the slots' folder. */
function followed(plane) {
  const open = new Set();
  const follow = (p) => {
    open.add(p);
    const end = () => open.delete(p);
    p.then(end, end);
    return p;
  };
  const call = plane.call;
  plane.call = (...a) => follow(call.apply(plane, a));
  const Command = Deno.Command;
  Deno.Command = class extends Command {
    spawn() {
      const child = super.spawn();
      const output = child.output.bind(child);
      child.output = () => follow(output());
      return child;
    }
  };
  return async () => {
    // One that ends may start the next, within a turn of the event loop.
    do {
      await Promise.allSettled([...open]);
      await new Promise((ok) => setTimeout(ok, 0));
    } while (open.size);
    Deno.Command = Command;
  };
}

/** Runs `use(hook)` with the checkout, `gh` and the environment made; `hook(board, later)` tells `board` of the release (`later`: of the next one, which
 * holds the same pull requests) and answers what was said. */
async function world(use) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-released-' });
  const keep = { fetch: globalThis.fetch, log: console.log, path: Deno.env.get('PATH'), calls: Deno.env.get('PLANE_CALLS_DIR') };
  try {
    await git(dir, 'init', '-q');
    await Deno.mkdir(`${dir}/apps/shop/flags`, { recursive: true });
    await Deno.mkdir(`${dir}/bin`);
    await Deno.writeTextFile(`${dir}/apps/shop/flags_spec.cue`, 'flagsLive: url: "https://shop.example"\n');
    await Deno.writeTextFile(`${dir}/apps/shop/flags/flags.json`, JSON.stringify({ flags: { bell: { variants: { on: true, off: false }, defaultVariant: 'off' } } }));
    await git(dir, 'add', 'apps');
    await git(dir, 'commit', '-q', '-m', 'released');
    const held = await git(dir, 'rev-parse', 'HEAD');
    await git(dir, 'commit', '-q', '--allow-empty', '-m', 'the next release');
    const next = await git(dir, 'rev-parse', 'HEAD');
    await git(dir, 'commit', '-q', '--allow-empty', '-m', 'after');
    const after = await git(dir, 'rev-parse', 'HEAD');
    await Deno.writeTextFile(`${dir}/bin/gh`, `#!/bin/sh\ncase "$3" in */pull/[1-9]) echo ${held};; */pull/1[0-9]) echo ${after};; *) echo;; esac\n`, { mode: 0o755 });
    Deno.env.set('PATH', `${dir}/bin:${keep.path}`);
    Deno.env.set('PLANE_CALLS_DIR', `${dir}/calls`);
    return await use(async (board, later = false) => {
      const said = [];
      globalThis.fetch = board.fetch;
      console.log = (l) => said.push(String(l));
      const plane = new Plane('https://plane.test', 'acme', 'tok');
      const ended = followed(plane);
      await tellReleased(dir, 'shop', later ? next : held, { board: plane, project: 'p' }, FLOW, new Date('2026-12-01T00:00:00Z')).catch((e) => said.push(`stopped: ${e.message}`));
      await ended();
      console.log = keep.log;
      return said;
    });
  } finally {
    globalThis.fetch = keep.fetch;
    console.log = keep.log;
    Deno.env.set('PATH', keep.path);
    keep.calls === undefined ? Deno.env.delete('PLANE_CALLS_DIR') : Deno.env.set('PLANE_CALLS_DIR', keep.calls);
    await Deno.remove(dir, { recursive: true });
  }
}

const plain = (s) => s.replace(/(released |in shop )[0-9a-f]{8}\b/g, '$1<commit>');

/** One release told to the board of SEED with `add` more issues. `fail` is a part of the addresses that answer an error (`failPage`: only
 * that page), `pages` the most rows a page holds, `short` how many reads of the app's list say one issue more than they answer, `change` `{n, set}`
 * what someone changes on issue n after the hook decided about it. `under120`: the hook made fewer board calls than its gate lets start in a minute, past
 * which a run waits for a real minute to end. */
export function run({ add = [], ...spec } = {}) {
  return world(async (hook) => {
    const board = planeOf([...SEED, ...add], spec);
    const said = await hook(board);
    return { wrote: board.writes.map(plain), said, warned: said.filter((l) => l.includes('WARNING')), most: board.most, under120: board.calls < 120 };
  });
}

/** The release told to a board that stops answering right after its 1st write, then 2nd, and so on to the last, and told again: `writes` the kinds
 * of write stopped after, `unlike` the stops after which the second run (the next release's) left another board than a run nobody stopped, `again` what a third run wrote. */
export function stopped() {
  return world(async (hook) => {
    const end = (b) => JSON.stringify(b.issues.map((i) => [i.name, i.state, i.labels, i.modules, i.links, i.comments.map((c) => plain(c.html))]));
    const whole = planeOf(SEED, {});
    await hook(whole);
    const unlike = [];
    const again = [];
    for (let n = 1; n <= whole.writes.length; n++) {
      const board = planeOf(SEED, {});
      board.left = n;
      await hook(board);
      if (board.writes.length !== n) unlike.push(`${n}: ${board.writes.length} writes`);
      board.left = Infinity;
      await hook(board, true);
      if (end(board) !== end(whole)) unlike.push(`${n} ${plain(board.writes[n - 1])}`);
      const before = board.writes.length;
      await hook(board, true);
      again.push(...board.writes.slice(before));
    }
    return { writes: whole.writes.map((w) => w.split(' ')[0]), unlike, again };
  });
}

/** `calls` calls through one gate of `atOnce` and `perMinute` (the hook's own when a case gives none), as a board's (`gated`) or not (`counted` false), on a clock only the gate's own waits move: the most that ran together, and when each began (s). */
export async function gate({ calls, atOnce, perMinute, counted = true }) {
  let t = 0;
  const g = gateOf(atOnce, perMinute, () => t, (ms) => (t = Math.max(t, t + ms), Promise.resolve()));
  let now = 0;
  let most = 0;
  const began = [];
  const read = async () => {
    began.push(t / 1000);
    most = Math.max(most, ++now);
    await new Promise((ok) => setTimeout(ok, 1));
    now--;
  };
  const board = gated({ read }, g);
  await Promise.all(Array.from({ length: calls }, () => counted ? board.read() : g(read)));
  return { most, began };
}
