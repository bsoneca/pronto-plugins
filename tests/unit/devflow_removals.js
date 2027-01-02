// The hook's removal issues (devflow/hook.ts fileRemovals) on a fake board and a fake production: a temporary git repository
// holds the app's flags.json history and its flags_spec.cue address, the board is a few in-memory calls, and `fetch` answers
// production's OFREP. Only the issues it would file, and the lines it says about the flags it leaves out, come back.
import { fileRemovals, runOf } from '../../devflow/hook.ts';

const git = async (dir, ...args) => {
  const r = await new Deno.Command('git', { args: ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@example.com', ...args], stdout: 'null', stderr: 'piped' }).output();
  if (!r.success) throw new Error(new TextDecoder().decode(r.stderr));
};

const flagFile = (names) => JSON.stringify({ flags: Object.fromEntries(names.map((n) => [n, { state: 'ENABLED', variants: { default: true }, defaultVariant: 'default' }])) });

/** Runs fileRemovals for app `shop` whose flags are live_one (on in production), off_one (off), server_one (OFREP 404),
 * held_one (held in flagsHeld) and gone_one (in an older flags.json, not the newest), each with a Done flip issue.
 * `fetch`: "fail" makes every OFREP request throw, "404" answers 404 for every flag, else each flag answers as above. */
export async function run({ fetch = 'ok' } = {}) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-removals-' });
  const realFetch = globalThis.fetch;
  const realLog = console.log;
  const said = [];
  const filed = [];
  try {
    await git(dir, 'init', '-q');
    await Deno.mkdir(`${dir}/apps/shop/flags`, { recursive: true });
    await Deno.writeTextFile(`${dir}/apps/shop/flags_spec.cue`, 'flagsLive: url: "https://shop.example"\n');
    await Deno.writeTextFile(`${dir}/apps/shop/flags/flags.json`, flagFile(['gone_one', 'live_one', 'off_one', 'server_one', 'held_one']));
    await git(dir, 'add', '-A');
    await git(dir, 'commit', '-q', '-m', 'old');
    await Deno.writeTextFile(`${dir}/apps/shop/flags/flags.json`, flagFile(['live_one', 'off_one', 'server_one', 'held_one']));
    await git(dir, 'commit', '-q', '-am', 'gone_one removed');
    const answers = { live_one: true, off_one: false };
    globalThis.fetch = (url) => {
      if (fetch === 'fail') return Promise.reject(new Error('connection refused'));
      const flag = String(url).split('/').pop();
      if (fetch === 'ok' && flag in answers) return Promise.resolve(new Response(JSON.stringify({ key: flag, value: answers[flag] }), { status: 200 }));
      return Promise.resolve(new Response('{}', { status: 404 }));
    };
    console.log = (line) => said.push(String(line));
    const names = ['gone_one', 'live_one', 'off_one', 'server_one', 'held_one'];
    const issues = names.map((n, i) => ({ id: `i${i}`, sequence_id: i + 1, name: `Flip ${n} on in shop`, state: 'done', completed_at: '2026-01-01T00:00:00Z', labels: [] }));
    const board = {
      states: () => Promise.resolve([{ id: 'done', name: 'Done' }, { id: 'backlog', name: 'Backlog' }]),
      modulesByIssue: () => Promise.resolve(new Map(issues.map((i) => [i.id, ['shop']]))),
      issues: () => Promise.resolve(issues),
      modules: () => Promise.resolve([{ id: 'm1', name: 'shop' }]),
      createIssue: (_p, f) => (filed.push(f.name), Promise.resolve({ id: `n${filed.length}`, sequence_id: 100 + filed.length, name: f.name, labels: [], state: f.state })),
      addToModule: () => Promise.resolve({}),
      link: () => Promise.resolve({}),
    };
    const flow = {
      roles: { done: 'Done', backlog: 'Backlog' },
      infra: [],
      design: [],
      flagsHeld: [{ app: 'shop', flag: 'held_one', why: 'waits for the owner' }],
      board: { host: 'plane.example.com', workspace: 'acme', project: { identifier: 'SH' } },
    };
    await fileRemovals(await runOf(dir, 'shop', 'HEAD', { board, project: 'p' }, flow), new Date('2026-12-01T00:00:00Z'));
  } finally {
    globalThis.fetch = realFetch;
    console.log = realLog;
    await Deno.remove(dir, { recursive: true });
  }
  return { filed, said: said.filter((l) => l.includes('removal left out')) };
}
