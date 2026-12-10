// devflow/buzz.ts `tell` on a stub runner and an environment given by the case: what it said, and the buzz calls it made (each
// `{cmd, stdin, env}`: the command line, the content on stdin and the names of every variable of its environment, with the key
// and the relay's values).
import { tell } from '../../devflow/buzz.ts';

/** `tell(flow, event, facts)` with `env` as the environment, `keychain` as the pronto-sops-age item (null: none), `sops` as the
 * private key the secret holds (null: sops fails) and `send` whether buzz succeeds. Nothing is run for real. */
export async function tellRuns(flow, event, facts, opts = {}) {
  const calls = [];
  const said = [];
  const env = opts.env ?? {};
  const run = (c, args, o = {}) => {
    if (c === 'buzz') calls.push({ cmd: [c, ...args], stdin: o.stdin ?? null, env: Object.keys(o.env ?? {}).sort(), key: o.env?.BUZZ_PRIVATE_KEY ?? null, relay: o.env?.BUZZ_RELAY_URL ?? null });
    if (c === 'sh') return Promise.resolve({ ok: true, out: '/usr/bin/sops\n', err: '' });
    if (c === 'security') return Promise.resolve(opts.keychain ? { ok: true, out: `${opts.keychain}\n`, err: '' } : { ok: false, out: '', err: 'not found' });
    if (c === '/usr/bin/sops') {
      sopsEnv.push(Object.keys(o.env ?? {}).sort());
      return Promise.resolve(opts.sops ? { ok: true, out: JSON.stringify({ stringData: { private_key: opts.sops } }), err: '' } : { ok: false, out: '', err: 'no key' });
    }
    return Promise.resolve({ ok: opts.send !== false, out: '', err: '' });
  };
  const sopsEnv = [];
  let threw = false;
  let line = '';
  try {
    line = await tell(flow, event, facts, { run, env: (n) => { if (opts.envThrows) throw new Error('boom'); return env[n]; }, cwd: '/repo', say: (l) => said.push(l) });
  } catch {
    threw = true;
  }
  return { threw, line, said, calls, sopsEnv };
}
