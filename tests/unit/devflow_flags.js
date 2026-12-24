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
/** What the app's launcher sees under the plugin's launcher. */
export async function appEnvUnder(vars) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-flags-env-' });
  const before = Deno.env.toObject();
  try {
    for (const [key, value] of Object.entries(vars)) Deno.env.set(key, value);
    const env = appEnv(dir);
    // The clone's own folder is this run's temp path: written `dir`.
    return { home: env.HOME === before.HOME, ...Object.fromEntries(Object.keys(vars).map(k => [k, (env[k] ?? null) === dir ? 'dir' : env[k] ?? null])) };
  } finally {
    for (const k of Object.keys(vars)) {
      if (before[k] === undefined) Deno.env.delete(k); else Deno.env.set(k, before[k]);
    }
    await Deno.remove(dir, { recursive: true });
  }
}

/** The MISE_TRUSTED_CONFIG_PATHS that the modules build and the cue export of an app in a fresh clone run with, under a caller whose own
 * value is `caller` (none when null). The clone is a temp folder with a .git, the app two folders down, and the clone's root is written
 * `clone`: an app's folder is never the one trusted. */
export async function trustedPaths(caller = null) {
  const clone = await Deno.makeTempDir({ prefix: 'pronto-flags-trust-' });
  const dir = `${clone}/apps/x`;
  await Deno.mkdir(`${clone}/.git`);
  await Deno.mkdir(`${dir}/modules`, { recursive: true });
  await Deno.writeTextFile(`${dir}/modules/build.nu`, '');
  const seen = {};
  const run = (c, _args, _cwd, env) => {
    seen[c.endsWith('/saytw') ? 'build' : 'cue'] = (env?.MISE_TRUSTED_CONFIG_PATHS ?? null)?.replaceAll(clone, 'clone') ?? null;
    return { ok: true, out: '{}', err: '' };
  };
  const before = Deno.env.get('MISE_TRUSTED_CONFIG_PATHS');
  try {
    if (caller === null) Deno.env.delete('MISE_TRUSTED_CONFIG_PATHS'); else Deno.env.set('MISE_TRUSTED_CONFIG_PATHS', caller);
    await exportOf(dir, '.', 'flags', run);
    return seen;
  } finally {
    if (before === undefined) Deno.env.delete('MISE_TRUSTED_CONFIG_PATHS'); else Deno.env.set('MISE_TRUSTED_CONFIG_PATHS', before);
    await Deno.remove(clone, { recursive: true });
  }
}
