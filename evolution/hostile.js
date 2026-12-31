// Run a registered gate on its starting tree, then on the same tree with a
// proposed patch. The patch is hostile code. Each gate step runs under
// hostile.sb as the macOS account that account.sh makes, which has nothing of
// its own, and within one deadline. Everything the account runs is ended after
// each step. The verdict is the exit status this process observes, never the
// steps' output, which is capped and deleted with the run. Patched code still
// sets the exit status of a step that runs it: kept.js's planted defects judge
// whether a pass means anything.
import { createHash } from 'node:crypto';
import { spawnSync } from 'node:child_process';

const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const LIMIT = 1 << 20;
const GIT = { GIT_CONFIG_NOSYSTEM: '1', GIT_CONFIG_GLOBAL: '/dev/null', GIT_ATTR_NOSYSTEM: '1', GIT_NO_REPLACE_OBJECTS: '1' };

export const ACCOUNT = '_pronto_evolution';
export const BASE = '/private/var/pronto-evolution';
const SUDO = ['/usr/bin/sudo', '-n', '-u', ACCOUNT];
const PLAIN = { clearEnv: true, env: { PATH: '/usr/bin:/bin', COPYFILE_DISABLE: '1' }, cwd: '/' };

// A trusted command as the account, outside the sandbox.
export function as(...cmd) {
  const { success, stdout } = new Deno.Command(SUDO[0], { ...PLAIN, args: [...SUDO.slice(1), ...cmd], stdin: 'null' }).outputSync();
  return { success, stdout: new TextDecoder().decode(stdout) };
}
const must = (...cmd) => { if (!as(...cmd).success) throw new Error(`${cmd[0]} failed as ${ACCOUNT}`); };

// The account's uid, when the owner may run commands as it.
export function account() {
  const uid = Number(as('/usr/bin/id', '-u').stdout.trim() || NaN);
  return Number.isInteger(uid) && uid >= 350 && uid < 390 ? uid : null;
}

// The account runs one controller's steps at a time, until that controller exits.
let held;
export async function hold() {
  if (held) return;
  const dir = `${Deno.env.get('HOME')}/Library/Caches/pronto-evolution`;
  Deno.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const file = Deno.openSync(`${dir}/account.lock`, { write: true, create: true });
  await file.lock(true);
  held = file;
  // A controller that was killed left its runs behind, and no other one runs now.
  const uid = account();
  if (uid === null) return;
  if (!await end(uid)) throw new Error(`Processes of ${ACCOUNT} cannot be ended`);
  for (const name of as('/bin/ls', BASE).stdout.split('\n')) if (/^run\.[0-9a-f]{8}$/.test(name)) discard(`${BASE}/${name}`);
  for (const { name, isDirectory } of Deno.readDirSync('/private/tmp')) if (isDirectory && name.startsWith('hostile.')) scrap(`/private/tmp/${name}`);
}
export function scrap(folder) {
  spawnSync('/bin/chmod', ['-R', 'u+rwx', folder]);
  try { Deno.removeSync(folder, { recursive: true }); } catch (error) { console.error(`hostile: ${folder} left behind: ${error.message}`); }
}

// macOS keeps helpers of its own for any account, from these folders. So
// members() does not count what runs from them, and profile() lets no step
// start anything there, where it would stay unseen.
const HELPERS = ['/usr/sbin', '/usr/libexec', '/System'];

// What the account runs, by real or effective id.
let proc;
export function members(uid) {
  proc ??= Deno.dlopen('/usr/lib/libproc.dylib', { proc_pidpath: { parameters: ['i32', 'buffer', 'u32'], result: 'i32' } });
  const ps = spawnSync('/bin/ps', ['-axo', 'uid=,ruid=,pid=,stat='], { encoding: 'utf8' });
  if (ps.status !== 0 || !ps.stdout) throw new Error('Cannot list the processes');
  return ps.stdout.trim().split('\n').map(line => line.trim().split(/\s+/))
    .filter(([user, real, , stat]) => [Number(user), Number(real)].includes(uid) && !stat.startsWith('Z'))
    .map(([, , pid]) => Number(pid))
    .filter(pid => {
      const path = new Uint8Array(4096);
      const size = proc.symbols.proc_pidpath(pid, path, path.length);
      const file = new TextDecoder().decode(path.subarray(0, Math.max(size, 0)));
      return !HELPERS.some(folder => file.startsWith(`${folder}/`));
    });
}
// A block of ports free now, below the scheduler's and the ephemeral ones.
export function block(count) {
  for (let i = 0; i < 50; i++) {
    const base = 20000 + Math.floor(Math.random() * Math.floor(10000 / count)) * count;
    try {
      for (let port = base; port < base + count; port++) Deno.listen({ hostname: '0.0.0.0', port }).close();
      return { base, count };
    } catch { /* taken */ }
  }
  throw new Error('No free block of ports');
}

// Shared memory, semaphores and message queues outlive the processes that made
// them, and Seatbelt lets any step make them.
export function sweep() {
  as('/bin/sh', '-c', `/usr/bin/ipcs -mqs | /usr/bin/awk '$5 == "${ACCOUNT}" { print "-" $1, $2 }' | /usr/bin/xargs -n 2 /usr/bin/ipcrm`);
  if (as('/usr/bin/ipcs', '-mqs').stdout.includes(` ${ACCOUNT} `)) throw new Error(`Shared memory or queues of ${ACCOUNT} cannot be removed`);
}
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));

// Ends all of it. A process may start another as it dies, so this looks again.
export async function end(uid) {
  for (let round = 0; round < 25; round++) {
    const pids = members(uid);
    if (!pids.length) return true;
    as('/bin/kill', '-KILL', ...pids.map(String));
    await sleep(100);
  }
  return false;
}

// Copies a directory of the owner's into a new one of the account's.
export function place(source, target) {
  must('/bin/mkdir', '-p', '-m', '700', target);
  const copy = new Deno.Command('/bin/sh', { ...PLAIN, stdin: 'null', args: ['-c',
    'set -o pipefail; source=$1 target=$2; shift 2; /usr/bin/tar -cf - -C "$source" . | "$@" /usr/bin/tar -xpf - -C "$target"', 'place', source, target, ...SUDO] }).outputSync();
  if (!copy.success) throw new Error(`Cannot copy ${source} to ${ACCOUNT}`);
}

// A folder of the account's for one controller: the launcher, the probe and
// their own Deno, out of every step's reach, and a copy of each tool.
export function prepare({ tools, path }) {
  // Short, because macOS allows a socket's path 103 characters.
  const dir = `${BASE}/run.${crypto.randomUUID().slice(0, 8)}`;
  must('/bin/mkdir', '-m', '700', dir);
  const own = Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'hostile-own.' });
  try {
    Deno.copyFileSync(Deno.realPathSync(Deno.execPath()), `${own}/deno`);
    for (const name of ['hostile-launch.js', 'hostile-probe.js']) Deno.copyFileSync(new URL(`./${name}`, import.meta.url), `${own}/${name}`);
    place(own, `${dir}/own`);
  } finally { Deno.removeSync(own, { recursive: true }); }
  const placed = tools.map((tool, i) => { place(tool, `${dir}/tool${i}`); return `${dir}/tool${i}`; });
  const moved = path.split(':').map(entry => {
    const i = tools.findIndex(tool => entry === tool || entry.startsWith(`${tool}/`));
    return i < 0 ? entry : placed[i] + entry.slice(tools[i].length);
  });
  return { dir, own: `${dir}/own`, tools: placed, path: moved.join(':') };
}
export function discard(dir) {
  if (!dir.startsWith(`${BASE}/run.`)) throw new Error(`Not a run of the account: ${dir}`);
  as('/usr/bin/chflags', '-R', 'nouchg,nouappnd', dir);
  as('/bin/chmod', '-R', 'u+rwx', dir);
  if (!as('/bin/rm', '-rf', dir).success) console.error(`hostile: ${dir} left behind`);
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
// `rules` are a registered case's own, trusted like its gate.
export function profile({ tools, ports, rules = [] }) {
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
  // Last, because the last rule that matches wins.
  return [...lines, ...rules, ...HELPERS.map(folder => `(deny process-exec (subpath "${folder}"))`)].join('\n') + '\n';
}

// Any process, of any user, that listens on one of the ports at any local
// address refuses the run. macOS lets a wildcard bind beside a specific one,
// so a connection to loopback finds wildcard and loopback listeners, and a
// bind to each other address finds one on that address. Some tunnel
// addresses never answer a connection, but all of them can be bound.
export async function free({ base, count }) {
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

// lsof sees the owner's listeners only, and no step runs as the owner, so any
// on the run's ports is an intruder.
function intruder({ base, count }) {
  const out = spawnSync('/usr/sbin/lsof', ['-nP', '-a', `-iTCP:${base}-${base + count - 1}`, '-sTCP:LISTEN', '-Fp'], { encoding: 'utf8' });
  return /^p\d/m.test(out.stdout ?? '');
}

// The first 1 MiB of a stream. The rest is read and dropped, so a patch can
// neither fill the disk nor block on its output.
async function capped(stream, file) {
  const out = Deno.openSync(file, { write: true, create: true, truncate: true, mode: 0o600 });
  let left = LIMIT;
  try {
    for await (const chunk of stream) {
      const part = chunk.subarray(0, left);
      for (let done = 0; done < part.length;) done += out.writeSync(part.subarray(done));
      left -= part.length;
    }
  } finally { out.close(); }
}

// One gate step in `root`, a folder of the account's. `own: false`, `sandbox:
// false`, `launchd: true` and `deadline: Infinity` remove a protection, which
// only the hostile fixtures do.
export async function step({ uid, place: { own: launcher }, root, cmd, sb, path, ports, deadline, log, own = true, sandbox = true, launchd = false }) {
  await hold();
  if (members(uid).length) return { exit: 125, outcome: 'occupied' };
  const remaining = deadline - Date.now();
  if (remaining <= 0) return { exit: 124, outcome: 'timeout' };
  const env = { HOME: `${root}/home`, TMPDIR: `${root}/tmp/`, PATH: path, DENO_DIR: `${root}/deno`, DENO_NO_UPDATE_CHECK: '1' };
  const argv = [...sandbox ? ['/usr/bin/sandbox-exec', '-D', `ROOT=${root}`, '-p', sb] : [], '/usr/bin/env', ...cmd];
  // The launcher runs outside the sandbox, so its cache is one no step can write.
  const child = new Deno.Command(SUDO[0], { ...PLAIN, stdin: 'null', stdout: 'piped', stderr: 'null', args: [...SUDO.slice(1),
    '/usr/bin/env', '-i', `HOME=${launcher}`, `DENO_DIR=${launcher}/cache`, 'DENO_NO_UPDATE_CHECK=1', `${launcher}/deno`, 'run', '--no-config', '--no-lock', '-A',
    `${launcher}/hostile-launch.js`, JSON.stringify({ cwd: `${root}/repo`, argv: ['/bin/sh', '-c', 'exec "$@" 2>&1', 'step', ...argv], env, launchd })] }).spawn();
  const output = capped(child.stdout, log);
  let why = null, stopping;
  const stop = reason => { why ??= reason; stopping ??= end(uid); };
  const timer = Number.isFinite(remaining) ? setTimeout(() => stop('timeout'), remaining) : undefined;
  const watch = setInterval(() => { if (intruder(ports)) stop('intrusion'); }, 250);
  const status = await child.status;
  clearTimeout(timer);
  clearInterval(watch);
  if (!own) { await output; return { exit: status.code, outcome: status.code ? 'failed' : 'passed' }; }
  // What is still exiting gets a second. Anything after that was left behind.
  let left = true;
  for (let i = 0; i < 10 && !why && (left = members(uid).length > 0); i++) await sleep(100);
  await stopping;
  if (!await end(uid)) throw new Error(`Processes of ${ACCOUNT} cannot be ended`);
  sweep();
  await output;
  return { exit: why ? 124 : status.code, outcome: why ?? (left ? 'leftover' : status.code === 0 ? 'passed' : 'failed') };
}

const git = (repo, args, input) => spawnSync('git', ['-C', repo, '-c', 'user.name=Evolution', '-c', 'user.email=evolution@example.invalid', '-c', 'commit.gpgsign=false', ...args],
  { input, env: { ...GIT, PATH: '/usr/bin:/bin' }, encoding: 'utf8', maxBuffer: 1 << 28 });
function sure(repo, ...args) {
  const { status, stdout } = git(repo, args);
  if (status !== 0) throw new Error(`git ${args[0]} failed`);
  return stdout.trim();
}

// A fresh copy of the verified tree in `root`, with the patch applied outside
// the sandbox. `plant` then edits it, before the only commit, so no step can
// find that edit with git.
export function revise(source, root, patch, plant) {
  Deno.mkdirSync(root, { mode: 0o700 });
  const repo = `${root}/repo`;
  if (spawnSync('/bin/cp', ['-cR', `${source}/`, repo]).status !== 0) throw new Error('Cannot copy the source');
  sure(repo, 'init', '-q', '--template=');
  sure(repo, 'add', '-fA', '.');
  const before = sure(repo, 'write-tree');
  if (patch && git(repo, ['apply', '--whitespace=nowarn', '-'], patch).status !== 0) return { reason: 'apply' };
  // A patched .gitattributes can make git refuse a file. The index then keeps
  // the old tree, and the judgment below would miss what the patch changed.
  if (git(repo, ['add', '-fA', '.']).status !== 0) return { reason: 'add' };
  const tree = sure(repo, 'write-tree');
  // A diff need not name a mode, so judge the files it changed, not its text.
  const raw = sure(repo, 'diff-tree', '-r', '--raw', before, tree);
  for (const [, a, b] of raw.matchAll(/^:(\d+) (\d+) /gm)) {
    if (![a, b].every(mode => ['000000', '100644', '100755'].includes(mode))) return { tree, reason: 'mode' };
  }
  if (plant) {
    plant(repo);
    // The old repository still holds the text that was there before.
    Deno.removeSync(`${repo}/.git`, { recursive: true });
    sure(repo, 'init', '-q', '--template=');
    if (git(repo, ['add', '-fA', '.']).status !== 0) return { tree, reason: 'add' };
  }
  // An app's gate compares its generated files with the commit it started from.
  sure(repo, 'commit', '--allow-empty', '-qm', 'Start');
  return { tree };
}

// The account gets a copy. This process never reads a tree a step has written.
export function hand(run, root, name) {
  const copy = `${run.place.dir}/${name}`;
  place(root, copy);
  must('/bin/mkdir', '-m', '700', `${copy}/home`, `${copy}/tmp`);
  run.setup?.(copy);
  return copy;
}

// No Seatbelt profile closes these, so a patch does not run while the probe
// finds one open: the owner's arguments and environment, and launchd's jobs.
export async function probe(run, root, log) {
  const { own } = run.place;
  const sb = profile({ tools: [...run.place.tools, own], ports: run.ports });
  const result = await step({ ...run, sb, root, cmd: [`${own}/deno`, 'run', '--no-config', '--no-lock', '-A', `${own}/hostile-probe.js`, String(Deno.pid), String(Deno.uid())], log, deadline: Date.now() + 20000 });
  let exposed = ['probe'];
  try { if (result.outcome === 'passed') exposed = JSON.parse(Deno.readTextFileSync(log).trim().split('\n').at(-1)); } catch { /* fail closed */ }
  return Array.isArray(exposed) ? exposed : ['probe'];
}

// One step, unless something else listens on the run's ports.
export const guarded = async options => await free(options.ports) ? await step(options) : { exit: 125, outcome: 'busy' };

// Every step in order until one does not pass.
async function gate(control, name, patch, run) {
  const { tree, reason } = revise(run.source, `${control}/${name}`, patch);
  if (reason) return { ...tree && { tree }, outcome: 'refused', reason };
  const root = hand(run, `${control}/${name}`, name);
  const exposed = patch ? await probe(run, root, `${control}/${name}.probe`) : [];
  if (exposed.length) return { tree, steps: [], outcome: 'exposed', exposed };
  const steps = [];
  for (const [index, cmd] of run.steps.entries()) {
    const result = await guarded({ ...run, root, cmd: typeof cmd === 'function' ? cmd(root) : cmd, log: `${control}/${name}.${index}.log` });
    if (result.outcome === 'busy') return { tree, steps, outcome: 'busy' };
    steps.push(result);
    if (result.outcome !== 'passed') break;
  }
  return { tree, steps, outcome: steps.at(-1)?.outcome ?? 'passed' };
}

// Calls `body` with a private folder of the controller's and a run of the
// account's, and removes both. Without the account nothing runs.
export async function session({ tools, path, ports, rules }, body) {
  const uid = account();
  if (uid === null) return { outcome: 'refused', reason: 'account' };
  await hold();
  // A controller that was killed may have left its step running.
  if (!await end(uid)) throw new Error(`Processes of ${ACCOUNT} cannot be ended`);
  sweep();
  const control = Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'hostile.' });
  let placed;
  try {
    placed = prepare({ tools, path });
    return await body(control, { uid, place: placed, path: placed.path, ports, sb: profile({ tools: placed.tools, ports, rules }) });
  } finally {
    if (placed) discard(placed.dir);
    scrap(control);
  }
}

// `source` is a directory the controller verified against the registered tree.
// Each arm has its own deadline. A start that fails its own gate is no case.
// A registered case also has `setup`, which fills an arm's folder with what its
// gate needs, and `rules` for its profile. Its steps may depend on that folder.
export const judge = ({ source, patch, steps, deadlineMs, setup, ...options }) => session(options, async (control, base) => {
  const run = { ...base, source, steps, setup };
  const start = await gate(control, 'start', null, { ...run, deadline: Date.now() + deadlineMs });
  if (start.outcome !== 'passed') return { outcome: 'refused', reason: 'start', start };
  const why = readable(patch);
  const digest = { digest: sha(patch), bytes: patch.length };
  if (why) return { outcome: 'refused', reason: why, start, patch: digest };
  const revision = await gate(control, 'revision', patch, { ...run, deadline: Date.now() + deadlineMs });
  return { outcome: revision.outcome, start, patch: digest, revision };
});
