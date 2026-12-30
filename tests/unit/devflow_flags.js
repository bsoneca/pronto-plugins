// The flags watch reading an app's exports (devflow/flags.ts exportOf): an expression of the app's CUE, exported in a fresh
// clone of it. A modular app writes each module's exports with `modules/build.nu` (gitignored, and read by the app's own CUE),
// so that build runs in the clone before its first cue, and once per clone in the process.
// A call is logged as the command's own name (the cue binary is whatever this machine pins, under an absolute path), then its
// arguments, then the directory it ran in: that directory is written `dir`, a temp path being this run's own and the same for
// every call exportOf makes, while a call made anywhere else would log its own path.
import { appEnv, casesOf, exportOf, watchFlags } from '../../devflow/flags.ts';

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

/** Runs `watchFlags(flow, now, true)` (`--new`) once per round, on stand-ins and a temporary state folder (never the real one):
 * a fake Run for git and cue, and a fake fetch for production's OFREP. A round maps each app to `null` (it cannot be read) or to
 * its flags, each `pending` (default false, live false) or `drift` (default false, live true), or to `{flags, status}`: the app's
 * CUE reads and its flags are known, but its own address answers `status` (502), the outage that is production's. Each app has its
 * own address, and a flag is looked up by app as well as by name. Returns, per round, what it reported
 * as new, `pending:app/flag` and `drift:app/flag`, in order. */
export async function newRounds(rounds) {
  const cache = await Deno.makeTempDir({ prefix: 'pronto-flags-watch-' });
  const keep = { cache: Deno.env.get('XDG_CACHE_HOME'), fetch: globalThis.fetch };
  const repo = 'demo/plugins';
  const clone = `${cache}/pronto-devflow/flags-demo-plugins`;
  const flow = { flagsRepo: repo, flagsHeld: [], board: { workspace: 'demo', project: { identifier: 'DEMO' } } };
  const reported = [];
  try {
    Deno.env.set('XDG_CACHE_HOME', cache);
    await Deno.mkdir(`${clone}/.git`, { recursive: true });
    for (const round of rounds) {
      const apps = Object.keys(round);
      const flagsIn = (app) => (round[app]?.status ? round[app].flags : round[app]);
      const flagsOf = (dir) => Object.fromEntries(Object.keys(flagsIn(dir.split('/').pop())).map((f) => [f, { default: false }]));
      for (const app of apps) {
        await Deno.mkdir(`${clone}/apps/${app}`, { recursive: true });
        await Deno.writeTextFile(`${clone}/apps/${app}/flags_spec.cue`, 'flags: {}\n');
      }
      const run = (c, args, cwd) => {
        if (c === 'git' && args.includes('ls-tree')) return { ok: true, out: apps.map((a) => `apps/${a}/flags_spec.cue`).join('\n'), err: '' };
        if (c === 'git') return { ok: true, out: '', err: '' };
        if (round[cwd.split('/').pop()] === null) return { ok: false, out: '', err: 'cue: the app cannot be evaluated' };
        return { ok: true, out: JSON.stringify({ f: flagsOf(cwd), url: `https://${cwd.split('/').pop()}.example` }), err: '' };
      };
      globalThis.fetch = (url) => {
        const u = new URL(String(url));
        const app = u.hostname.split('.')[0];
        if (round[app]?.status) return Promise.resolve(new Response('', { status: round[app].status }));
        const state = flagsIn(app)?.[u.pathname.split('/').pop()];
        return Promise.resolve(new Response(JSON.stringify({ value: state === 'drift' }), { status: 200 }));
      };
      const w = await watchFlags(flow, new Date('2030-01-15T12:00:00Z'), true, run);
      reported.push([...w.list.map((f) => `pending:${f.app}/${f.flag}`), ...w.drift.map((f) => `drift:${f.app}/${f.flag}`)]);
    }
  } finally {
    globalThis.fetch = keep.fetch;
    if (keep.cache === undefined) Deno.env.delete('XDG_CACHE_HOME'); else Deno.env.set('XDG_CACHE_HOME', keep.cache);
    await Deno.remove(cache, { recursive: true });
  }
  return { reported };
}
