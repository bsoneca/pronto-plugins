// The flags watch reading an app's exports (devflow/flags.ts exportOf): an expression of the app's CUE, exported in a fresh
// clone of it. A modular app writes each module's exports with `modules/build.nu` (gitignored, and read by the app's own CUE),
// so that build runs in the clone before its first cue, and once per clone in the process.
// A call is logged as the command's own name (the cue binary is whatever this machine pins, under an absolute path), then its
// arguments, then the directory it ran in: that directory is written `dir`, a temp path being this run's own and the same for
// every call exportOf makes, while a call made anywhere else would log its own path.
import { appEnv, exportOf } from '../../devflow/flags.ts';

/** Exports `flags` from a temporary app under a fake Run, `calls` times over. `modules` writes an empty
 * `modules/build.nu` into it; `fail` is the stderr that build answers with, so the build fails; the cue calls answer
 * `{flags: {daily_notify: {default: false}}, url: null}`. Returns the calls in the order they were made, the value read last,
 * and the text of the error thrown, if any. */
export async function buildRuns({ modules = false, calls = 1, fail = null } = {}) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-flags-export-' });
  const logged = [];
  if (modules) {
    await Deno.mkdir(`${dir}/modules`, { recursive: true });
    await Deno.writeTextFile(`${dir}/modules/build.nu`, '');
  }
  const run = (c, args, cwd) => {
    logged.push(`${c.split('/').pop()} ${args.join(' ')} ${cwd === dir ? 'dir' : cwd}`);
    if (c.endsWith('/saytw')) return fail === null ? { ok: true, out: '', err: '' } : { ok: false, out: '', err: fail };
    return { ok: true, out: '{"flags":{"daily_notify":{"default":false}},"url":null}', err: '' };
  };
  let value = null;
  let error = null;
  try {
    for (let i = 0; i < calls; i++) value = await exportOf(dir, '.', 'flags', run);
  } catch (e) {
    error = e.message;
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
  return { calls: logged, value, error };
}
/** The environment the app's launcher gets when devflow itself runs under a launcher that exported its own SAYT_VERSION
 * (pronto-plugins' saytw does): that variable is dropped, the rest kept. Returns what the app would see. */
export async function appEnvUnder({ sayt = 'v0.44.1' } = {}) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-flags-env-' });
  const before = Deno.env.get('SAYT_VERSION');
  Deno.env.set('SAYT_VERSION', sayt);
  try {
    const env = appEnv(dir);
    return { saytVersion: env.SAYT_VERSION ?? null, home: env.HOME === Deno.env.get('HOME') };
  } finally {
    if (before === undefined) Deno.env.delete('SAYT_VERSION'); else Deno.env.set('SAYT_VERSION', before);
    await Deno.remove(dir, { recursive: true });
  }
}
