// The flags watch reading an app's exports (devflow/flags.ts exportOf): an expression of the app's CUE, exported in a fresh
// clone of it. A modular app writes each module's exports with `modules/build.nu` (gitignored, and read by the app's own CUE),
// so that build runs in the clone before its first cue, and once per clone in the process.
// A call is logged as the command's own name (the cue binary is whatever this machine pins, under an absolute path), then its
// arguments, then the directory it ran in: that directory is written `dir`, a temp path being this run's own and the same for
// every call exportOf makes, while a call made anywhere else would log its own path.
import { appEnv, casesOf, exportOf } from '../../devflow/flags.ts';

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

/** What the modules build and the cue export of an app in a fresh clone run with, under a caller whose own MISE_TRUSTED_CONFIG_PATHS is
 * `caller` (none when null): `build` and `cue` are that variable, `buildPinned` and `cuePinned` whether the PATH starts with the app's
 * pinned CUE install. `pinned`: the app's .mise.toml pins a CUE that is installed (under a temporary MISE_DATA_DIR), else it has none.
 * The clone is a temp folder with a .git, the app two folders down, and the clone's root is written `clone`: an app's folder is never
 * the one trusted. */
export async function trustedPaths(caller = null, pinned = false) {
  const clone = await Deno.makeTempDir({ prefix: 'pronto-flags-trust-' });
  const data = await Deno.makeTempDir({ prefix: 'pronto-flags-data-' });
  const dir = `${clone}/apps/x`;
  await Deno.mkdir(`${clone}/.git`);
  await Deno.mkdir(`${dir}/modules`, { recursive: true });
  await Deno.writeTextFile(`${dir}/modules/build.nu`, '');
  if (pinned) {
    await Deno.writeTextFile(`${dir}/.mise.toml`, `[tools]\n"github:cue-lang/cue" = "9.9.9"\n`);
    await Deno.mkdir(`${data}/installs/github-cue-lang-cue/9.9.9`, { recursive: true });
    await Deno.writeTextFile(`${data}/installs/github-cue-lang-cue/9.9.9/cue`, '');
  }
  const seen = {};
  const run = (c, _args, _cwd, env) => {
    const k = c.endsWith('/saytw') ? 'build' : 'cue';
    seen[k] = (env?.MISE_TRUSTED_CONFIG_PATHS ?? null)?.replaceAll(clone, 'clone') ?? null;
    seen[`${k}Pinned`] = (env?.PATH ?? '').startsWith(`${data}/installs/github-cue-lang-cue/9.9.9:`);
    return { ok: true, out: '{}', err: '' };
  };
  const keep = Object.fromEntries(['MISE_TRUSTED_CONFIG_PATHS', 'MISE_DATA_DIR'].map(k => [k, Deno.env.get(k)]));
  try {
    if (caller === null) Deno.env.delete('MISE_TRUSTED_CONFIG_PATHS'); else Deno.env.set('MISE_TRUSTED_CONFIG_PATHS', caller);
    Deno.env.set('MISE_DATA_DIR', data);
    await exportOf(dir, '.', 'flags', run);
    return seen;
  } finally {
    for (const [k, v] of Object.entries(keep)) { if (v === undefined) Deno.env.delete(k); else Deno.env.set(k, v); }
    await Deno.remove(clone, { recursive: true });
    await Deno.remove(data, { recursive: true });
  }
}

/** What the flags watch reads of `names`' cases when `pronto-flags cases <app> --json` answers `out` (exit `ok`): the verdicts it keeps per name, and the
 * command it asked (its own name, then arguments, the app's folder written `dir`). */
export async function casesRead(out, names, ok = true) {
  const dir = await Deno.makeTempDir({ prefix: 'pronto-flags-cases-' });
  const calls = [];
  const run = (c, args) => {
    calls.push(`${c.split('/').pop()} ${args.map((a) => (a === dir ? 'dir' : a)).join(' ')}`);
    return { ok, out, err: ok ? '' : 'cue export: boom' };
  };
  try {
    return { value: await casesOf(dir, names, run), calls };
  } finally {
    await Deno.remove(dir, { recursive: true });
  }
}
