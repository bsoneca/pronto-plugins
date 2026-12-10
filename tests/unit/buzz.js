// devflow/buzz.ts `tell` on a stub runner and an environment given by the case: what it said, and the commands it ran
// (each `[command, ...args]`, with the content it was given on stdin and whether the key and the relay were in its environment).
import { tell } from '../../devflow/buzz.ts';

/** `tell(flow, event, facts)` with `env` as the environment, `keychain` as the pronto-sops-age item (null: none), `sops` as what
 * sops decrypts (null: it fails) and `send` whether buzz succeeds. It is never run for real. */
export async function tellRuns(flow, event, facts, opts = {}) {
  const calls = [];
  const said = [];
  const env = opts.env ?? {};
  const run = (c, args, o = {}) => {
    calls.push({ cmd: [c, ...args], stdin: o.stdin ?? null, key: o.env?.BUZZ_PRIVATE_KEY ?? null, relay: o.env?.BUZZ_RELAY_URL ?? null });
    if (c === 'security') return Promise.resolve(opts.keychain ? { ok: true, out: `${opts.keychain}\n`, err: '' } : { ok: false, out: '', err: 'not found' });
    if (c === 'sops') return Promise.resolve(opts.sops ? { ok: true, out: `${opts.sops}\n`, err: '' } : { ok: false, out: '', err: 'no key' });
    return Promise.resolve({ ok: opts.send !== false, out: '', err: '' });
  };
  let threw = false;
  let line = '';
  try {
    line = await tell(flow, event, facts, { run, env: (n) => env[n], cwd: '/repo', say: (l) => said.push(l) });
  } catch {
    threw = true;
  }
  return { threw, line, said, calls: calls.map((c) => ({ ...c, cmd: c.cmd })).filter((c) => c.cmd[0] === 'buzz') };
}
