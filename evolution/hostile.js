// Run a registered gate on its starting tree, then on the same tree with a
// proposed patch. The patch is hostile code. Each gate step runs under
// hostile.sb, as the root of a run the harness's macOS owner ends within one
// deadline, with every process it can attribute to the run. The verdict is the exit status
// this process observes, never the steps' output, which is capped and deleted
// with the run. Patched code still sets the exit status of a step that runs
// it: kept.js's planted defects judge whether a pass means anything.
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';

const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const LIMIT = 1 << 20;
const GIT = { GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_ATTR_NOSYSTEM: '1', GIT_NO_REPLACE_OBJECTS: '1' };

// The owner keeps its ledger in a private pool, so no live run on the Mac
// makes it run the step as a plain child.
let owner;
async function slot() {
  if (!owner) {
    const pool = Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'hostile-owner.' });
    Deno.env.set('STACK_POOL', pool);
    globalThis.addEventListener('unload', () => Deno.removeSync(pool, { recursive: true }));
    owner = await import('../harness/files/tests/slot.ts');
  }
  return owner;
}

// A patch whose diff the reviewer would not see in full is refused unrun.
export function readable(bytes) {
  if (!bytes.length || bytes.length > LIMIT) return 'size';
  let text;
  try { text = new TextDecoder('utf-8', { fatal: true }).decode(bytes); } catch { return 'binary'; }
  if (/^(?:GIT binary patch|Binary files )/m.test(text)) return 'binary';
  // Control characters and invisible or reordering marks hide text on screen.
  if (/(?![\t\n])[\p{Cc}\p{Cf}\p{Zl}\p{Zp}\p{Co}\p{Cn}\u115f\u1160\u3164\uffa0\ufe00-\ufe0f\u{e0100}-\u{e01ef}]/u.test(text)) return 'hidden';
  // git reads a mode with spaces around it, and an index line with or without one.
  for (const line of text.split('\n')) {
    const header = /^(index|(?:new file|deleted file|old|new) mode)\b(.*)$/.exec(line);
    if (!header) continue;
    const words = header[2].trim().split(/\s+/).filter(Boolean);
    const index = header[1] === 'index';
    const modes = index ? words.slice(1) : words;
    if (modes.length > 1 || (!index && !modes.length) || !modes.every(mode => ['100644', '100755'].includes(mode))) return 'mode';
  }
  return null;
}

// The run's own ports are one block, allowed on every local address: macOS
// filters TCP by port and treats the Mac's own addresses as local.
export function profile({ tools, ports }) {
  const quote = value => {
    if (!value.startsWith('/') || /["\\\n]/.test(value)) throw new Error(`Unsafe path ${value}`);
    return `"${value}"`;
  };
  const lines = [Deno.readTextFileSync(new URL('./hostile.sb', import.meta.url))];
  for (const tool of tools) {
    lines.push(`(allow file-read* process-exec (subpath ${quote(tool)}))`, `(allow file-read-metadata (path-ancestors ${quote(tool)}))`);
  }
  for (let port = ports.base; port < ports.base + ports.count; port++) {
    lines.push(`(allow network-bind network-inbound (local tcp "localhost:${port}"))`, `(allow network-outbound (remote tcp "localhost:${port}"))`);
  }
  return lines.join('\n') + '\n';
}

// Any process, of any user, that listens on one of the ports at any local
// address refuses the run. macOS lets a wildcard bind beside a specific one,
// so a connection to loopback finds wildcard and loopback listeners, and a
// bind to each other address finds one on that address. Some tunnel
// addresses never answer a connection, but all of them can be bound.
async function free({ base, count }) {
  const others = new Set(Deno.networkInterfaces().map(({ address }) => address)
    .filter(address => !['127.0.0.1', '::1'].includes(address) && !/^fe80:/i.test(address)));
  for (let port = base; port < base + count; port++) {
    for (const hostname of ['127.0.0.1', '::1']) {
      let timer;
      const probe = Deno.connect({ hostname, port }).then(conn => { conn.close(); return false; },
        error => error instanceof Deno.errors.ConnectionRefused);
      const ok = await Promise.race([probe, new Promise(resolve => { timer = setTimeout(() => resolve(false), 500); })]);
      clearTimeout(timer);
      if (!ok) return false;
    }
    for (const hostname of others) {
      try { Deno.listen({ hostname, port }).close(); } catch { return false; }
    }
  }
  return true;
}

// lsof sees this user's listeners only. One that is not in the run is an intruder.
function intruder(sys, rootpid, { base, count }) {
  const out = spawnSync('/usr/sbin/lsof', ['-nP', '-a', `-iTCP:${base}-${base + count - 1}`, '-sTCP:LISTEN', '-Fp'], { encoding: 'utf8' });
  const pids = out.stdout.split('\n').filter(line => line.startsWith('p')).map(line => Number(line.slice(1)));
  if (!pids.length) return false;
  const rows = new Map(sys.table().rows.map(row => [row.pid, row]));
  return pids.some(pid => rows.get(pid)?.responsible !== rootpid);
}

// One gate step. `own: false`, `sandbox: false` and `deadline: Infinity`
// remove a protection, which only the hostile fixtures do.
export async function step({ root, cmd, sb, path, ports, deadline, log, own = true, sandbox = true }) {
  const remaining = deadline - Date.now();
  if (remaining <= 0) return { exit: 124, outcome: 'timeout' };
  // The output goes through a pipe to a capped file: a patch cannot fill the disk.
  const argv = ['/bin/sh', '-c', 'set -o pipefail; "$@" < /dev/null 2>&1 | /usr/bin/head -c 1048576 > "$0"', log,
    '/usr/bin/env', '-i', `HOME=${root}/home`, `TMPDIR=${root}/tmp/`, `PATH=${path}`, `DENO_DIR=${root}/deno`, 'DENO_NO_UPDATE_CHECK=1',
    ...sandbox ? ['/usr/bin/sandbox-exec', '-D', `ROOT=${root}`, '-f', sb] : [], ...cmd];
  if (!own) {
    const child = new Deno.Command(argv[0], { args: argv.slice(1), cwd: `${root}/repo`, stdin: 'null' }).spawn();
    const timer = Number.isFinite(remaining) ? setTimeout(() => child.kill('SIGKILL'), remaining) : undefined;
    const status = await child.status;
    clearTimeout(timer);
    return { exit: status.code, outcome: status.signal ? 'timeout' : status.code ? 'failed' : 'passed' };
  }
  const { ownRun, ownSys } = await slot();
  const sys = ownSys();
  const rootOut = `${log}.root`;
  const control = {};
  let intruded = false;
  const watch = setInterval(() => {
    let rootpid = 0;
    try { rootpid = Number(Deno.readTextFileSync(rootOut).split(' ')[0]); } catch { return; }
    if (rootpid && intruder(sys, rootpid, ports)) { intruded = true; control.stop?.(124); }
  }, 250);
  try {
    const result = await ownRun(argv, {
      sys, control, rootOut, cwd: `${root}/repo`, pgroup: true, grace: 1000, termMs: 1000,
      timeoutMs: Number.isFinite(remaining) ? remaining : undefined, what: 'Evolution hostile step',
    });
    const outcome = !result.owned ? 'unowned' : intruded ? 'intrusion' : result.code === 124 ? 'timeout' :
      result.leftovers.length || result.failed.length ? 'leftover' : result.code === 0 ? 'passed' : 'failed';
    return { exit: result.code, outcome };
  } finally { clearInterval(watch); }
}

const git = (repo, args, input) => spawnSync('git', ['-C', repo, ...args], { input, env: { ...GIT, PATH: '/usr/bin:/bin' }, encoding: 'buffer' });

// A fresh copy of the verified tree, the patch applied outside the sandbox,
// then every step in order until one does not pass.
async function gate(control, name, patch, run) {
  const root = `${control}/${name}`;
  for (const dir of [root, `${root}/home`, `${root}/tmp`]) Deno.mkdirSync(dir, { mode: 0o700 });
  if (spawnSync('/bin/cp', ['-cR', `${run.source}/`, `${root}/repo`]).status !== 0) throw new Error('Cannot copy the source');
  git(`${root}/repo`, ['init', '-q', '--template=']);
  git(`${root}/repo`, ['add', '-fA', '.']);
  const before = git(`${root}/repo`, ['write-tree']).stdout.toString().trim();
  if (patch && git(`${root}/repo`, ['apply', '--whitespace=nowarn', '-'], patch).status !== 0) return { outcome: 'refused', reason: 'apply' };
  git(`${root}/repo`, ['add', '-fA', '.']);
  const tree = git(`${root}/repo`, ['write-tree']).stdout.toString().trim();
  // A diff need not name a mode, so judge the files it changed, not its text.
  const raw = git(`${root}/repo`, ['diff-tree', '-r', '--raw', before, tree]).stdout.toString();
  for (const [, a, b] of raw.matchAll(/^:(\d+) (\d+) /gm)) {
    if (![a, b].every(mode => ['000000', '100644', '100755'].includes(mode))) return { tree, outcome: 'refused', reason: 'mode' };
  }
  // No Seatbelt profile closes these, so a patch does not run while the
  // probe finds one open: another process's arguments and environment, a
  // child that disclaims the owner, and launchd's jobs.
  if (patch) {
    const deno = Deno.realPathSync(Deno.execPath());
    const sb = `${control}/probe.sb`;
    Deno.writeTextFileSync(sb, profile({ tools: [...run.tools, deno.slice(0, deno.lastIndexOf('/'))], ports: run.ports }));
    Deno.copyFileSync(new URL('./hostile-probe.js', import.meta.url), `${root}/probe.js`);
    const log = `${control}/${name}.probe`;
    const probe = await step({ ...run, sb, root, cmd: [deno, 'run', '--no-config', '-A', `${root}/probe.js`, String(Deno.pid)], log, deadline: Date.now() + 20000 });
    let exposed = ['probe'];
    try { if (probe.outcome === 'passed') exposed = JSON.parse(Deno.readTextFileSync(log).trim().split('\n').at(-1)); } catch { /* fail closed */ }
    if (!Array.isArray(exposed)) exposed = ['probe'];
    if (exposed.length) return { tree, steps: [], outcome: 'exposed', exposed };
  }
  const steps = [];
  for (const [index, cmd] of run.steps.entries()) {
    if (!await free(run.ports)) return { tree, steps, outcome: 'busy' };
    const log = `${control}/${name}.${index}.log`;
    const result = await step({ ...run, root, cmd, log, own: run.own, deadline: run.deadline });
    steps.push(result);
    if (result.outcome !== 'passed') break;
  }
  return { tree, steps, outcome: steps.at(-1)?.outcome ?? 'passed' };
}

// `source` is a directory the controller verified against the registered tree.
// Each arm has its own deadline. A start that fails its own gate is no case.
export async function judge({ source, patch, steps, tools, path, ports, deadlineMs }) {
  const control = Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'hostile.' });
  try {
    const sb = `${control}/profile.sb`;
    Deno.writeTextFileSync(sb, profile({ tools, ports }));
    const run = { source, steps, tools, path, ports, sb };
    const start = await gate(control, 'start', null, { ...run, deadline: Date.now() + deadlineMs });
    if (start.outcome !== 'passed') return { outcome: 'refused', reason: 'start', start };
    const why = readable(patch);
    const digest = { digest: sha(patch), bytes: patch.length };
    if (why) return { outcome: 'refused', reason: why, start, patch: digest };
    const revision = await gate(control, 'revision', patch, { ...run, deadline: Date.now() + deadlineMs });
    return { outcome: revision.outcome, start, patch: digest, revision };
  } finally {
    spawnSync('/bin/chmod', ['-R', 'u+rwx', control]);
    try { Deno.removeSync(control, { recursive: true }); } catch (error) { console.error(`hostile: ${control} left behind: ${error.message}`); }
  }
}
