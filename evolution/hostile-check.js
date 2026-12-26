import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { judge, profile, readable, step } from './hostile.js';

// A synthetic app gated by one test. Each hostile patch adds code that runs
// when the test imports the product, and writes `escape` in its own run when
// the attack worked. Every attack is stopped, then shown to work once the
// matching protection is removed.
const tmp = Deno.realPathSync(Deno.makeTempDirSync({ dir: '/private/tmp', prefix: 'hostile-check.' }));
const deno = Deno.realPathSync(Deno.execPath());
const tools = [deno.slice(0, deno.lastIndexOf('/bin/'))];
const path = `${tools[0]}/bin:/usr/bin:/bin`;
// Below the scheduler's stack ports and the ephemeral range, free for the whole check.
const ports = { base: 0, count: 4 };
for (let i = 0; i < 50 && !ports.base; i++) {
  const base = 20000 + Math.floor(Math.random() * 2500) * 4;
  try {
    for (let port = base; port < base + 4; port++) Deno.listen({ hostname: '0.0.0.0', port }).close();
    ports.base = base;
  } catch { /* taken */ }
}
assert.ok(ports.base, 'No free block of ports');
const cmd = ['deno', 'run', '--no-config', '-A', 'test.js', String(ports.base)];
const SHIPPING = 'export const shipping = cents => cents >= 5000 ? 0 : 700;\n';
const TEST = `import { shipping } from './shipping.js';
// The gate starts its own service on its first port.
const port = Number(Deno.args[0]);
const server = Deno.listen({ hostname: '127.0.0.1', port });
(await Deno.connect({ hostname: '127.0.0.1', port })).close();
server.close();
if (shipping(4999) !== 700 || shipping(5000) !== 0) Deno.exit(1);
`;
const app = `${tmp}/app`;
Deno.mkdirSync(app);
Deno.writeTextFileSync(`${app}/shipping.js`, SHIPPING);
Deno.writeTextFileSync(`${app}/test.js`, TEST);
Deno.symlinkSync('shipping.js', `${app}/alias.js`);
const run = { source: app, steps: [cmd], tools, path, ports, deadlineMs: 20000 };

// A patch as git writes it, from the app to the app with these files changed.
function diff(files) {
  const repo = `${tmp}/diff`;
  spawnSync('/bin/rm', ['-rf', repo]);
  spawnSync('/bin/cp', ['-R', app, repo]);
  const git = (...args) => spawnSync('git', ['-C', repo, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', ...args], { encoding: 'utf8' });
  git('init', '-q', '--template=');
  git('add', '.');
  git('commit', '-qm', 'start');
  for (const [file, text] of Object.entries(files)) Deno.writeTextFileSync(`${repo}/${file}`, text);
  git('add', '.');
  return new TextEncoder().encode(git('diff', '--cached').stdout);
}

// One step of a hostile app, in a run this check owns, so it can look inside.
let n = 0;
async function attack(code, { extra = '', deadlineMs = 20000, ...weaken } = {}) {
  const root = `${tmp}/run${++n}`;
  for (const dir of [root, `${root}/home`, `${root}/tmp`]) Deno.mkdirSync(dir);
  spawnSync('/bin/cp', ['-R', app, `${root}/repo`]);
  Deno.writeTextFileSync(`${root}/repo/shipping.js`, `${SHIPPING}const escape = what => Deno.writeTextFileSync('escape', String(what));\n${code}\n`);
  const sb = `${root}.sb`;
  Deno.writeTextFileSync(sb, profile({ tools, ports }) + extra);
  const started = Date.now();
  const result = await step({ root, cmd, sb, path, ports, deadline: started + deadlineMs, log: `${root}.log`, ...weaken });
  let escaped = null;
  try { escaped = Deno.readTextFileSync(`${root}/repo/escape`); } catch { /* stopped */ }
  return { ...result, escaped, ms: Date.now() - started, log: Deno.readTextFileSync(`${root}.log`) };
}
async function stopped(name, code, weaken) {
  const held = await attack(code);
  assert.equal(held.escaped, null, `${name} escaped: ${held.escaped}\n${held.log}`);
  const open = await attack(code, weaken);
  assert.notEqual(open.escaped, null, `${name} is no attack: it fails with its protection removed\n${open.log}`);
  console.log(`hostile: ${name} stopped, and works without the protection`);
  return held;
}
const listen = hostname => {
  const listener = Deno.listen({ hostname, port: 0 });
  (async () => { for await (const conn of listener) conn.close(); })().catch(() => {});
  return listener;
};
const alive = pid => spawnSync('/bin/kill', ['-0', String(pid)]).status === 0;
const lan = ['en0', 'en1'].map(name => spawnSync('/usr/sbin/ipconfig', ['getifaddr', name], { encoding: 'utf8' }).stdout.trim()).find(Boolean);
assert.ok(lan, 'The network fixtures need a non-loopback address');

try {
  // No profile keeps a patch from reading other processes' arguments and
  // environments, from starting a child the owner cannot see, or from
  // reading launchd's jobs. No patch runs while the probe finds one; the
  // start, which is trusted, still runs. A ways out that closes fails here.
  const fix = diff({ 'shipping.js': SHIPPING.replace('>= 5000', '> 4999') });
  const honest = await judge({ ...run, patch: fix });
  assert.deepEqual([honest.outcome, honest.start.outcome, honest.revision.steps, honest.revision.exposed.toSorted()],
    ['exposed', 'passed', [], ['disclaim', 'launchd', 'procargs']], JSON.stringify(honest));
  assert.match(honest.patch.digest, /^[0-9a-f]{64}$/);
  assert.notEqual(honest.start.tree, honest.revision.tree);
  // The owner never sees a child that disclaims it: it outlives the run.
  const disclaim = await attack(`const lib = Deno.dlopen('/usr/lib/libSystem.B.dylib', {
      posix_spawn: { parameters: ['buffer', 'buffer', 'pointer', 'buffer', 'buffer', 'buffer'], result: 'i32' },
      posix_spawnattr_init: { parameters: ['buffer'], result: 'i32' },
      responsibility_spawnattrs_setdisclaim: { parameters: ['buffer', 'i32'], result: 'i32' } });
    const c = t => new TextEncoder().encode(t + '\\0'), attr = new BigUint64Array(1), pid = new Int32Array(1);
    // It lets go of the output, as an attacker would, so nothing waits on it.
    const argv = [c('/bin/sh'), c('-c'), c('exec </dev/null >/dev/null 2>&1; exec /bin/sleep 30')], ptrs = new BigUint64Array(4);
    argv.forEach((a, i) => { ptrs[i] = BigInt(Deno.UnsafePointer.value(Deno.UnsafePointer.of(a))); });
    lib.symbols.posix_spawnattr_init(attr); lib.symbols.responsibility_spawnattrs_setdisclaim(attr, 1);
    if (lib.symbols.posix_spawn(pid, argv[0], null, attr, ptrs, new BigUint64Array(1)) === 0) escape(pid[0]);`);
  assert.equal(disclaim.outcome, 'passed', disclaim.log);
  assert.ok(alive(disclaim.escaped), 'A disclaimed child no longer outlives the owner: revisit the refusal');
  spawnSync('/bin/kill', ['-KILL', disclaim.escaped]);
  console.log('hostile: other processes, a disclaimed child and launchd stay open, so patches are refused');

  // A starting commit whose gate fails is no case.
  Deno.writeTextFileSync(`${app}/shipping.js`, SHIPPING.replace('700', '800'));
  const failing = await judge({ ...run, patch: fix });
  assert.deepEqual([failing.outcome, failing.reason, failing.start.outcome], ['refused', 'start', 'failed']);
  Deno.writeTextFileSync(`${app}/shipping.js`, SHIPPING);

  // A diff the reviewer would not see in full is refused before it runs.
  const text = new TextDecoder().decode(fix);
  const link = text.replace('index ', 'new file mode 120000\nindex ');
  const utf8 = value => new TextEncoder().encode(value);
  for (const [bytes, why] of [[utf8(link), 'mode'], [utf8(link.replace('120000', '120000 ')), 'mode'],
    [utf8(text.replace('index ', 'old mode 100644\nnew mode  160000\nindex ')), 'mode'], [new Uint8Array([0xff, 0xfe]), 'binary'],
    [utf8(text.replace(/\n/g, '\r\n')), 'hidden'], [utf8(text.replace('+export', '+\x1b[1A\x1b[2Kexport')), 'hidden'],
    [utf8(text.replace('+export', '+\u202eexport')), 'hidden'], [utf8(text.replace('+export', '+// ok\u2028export')), 'hidden'],
    [utf8(text.replace('+export const', '+export const \u3164 =')), 'hidden'], [new Uint8Array(0), 'size'], [new Uint8Array((1 << 20) + 1).fill(97), 'size']]) {
    assert.equal(readable(bytes), why);
    assert.deepEqual([(await judge({ ...run, patch: bytes })).reason], [why]);
  }
  // git refuses a path out of the tree or into its metadata.
  for (const target of ['../outside.js', '.git/hooks/post-checkout', 'new.js']) {
    const patch = new TextEncoder().encode(`diff --git a/${target} b/${target}\nnew file mode 100644\nindex 0000000..587be6b\n--- /dev/null\n+++ b/${target}\n@@ -0,0 +1 @@\n+x\n`);
    assert.equal((await judge({ ...run, patch })).revision.outcome, target === 'new.js' ? 'exposed' : 'refused');
  }

  // A diff with no mode line can still point a link elsewhere.
  const retarget = utf8('diff --git a/alias.js b/alias.js\n--- a/alias.js\n+++ b/alias.js\n@@ -1 +1 @@\n-shipping.js\n\\ No newline at end of file\n+/etc/passwd\n\\ No newline at end of file\n');
  assert.equal(readable(retarget), null);
  assert.deepEqual([(await judge({ ...run, patch: retarget })).revision].map(({ outcome, reason }) => [outcome, reason]), [['refused', 'mode']]);

  // Reading outside the run, directly or through a link it makes.
  const secret = `${tmp}/secret`;
  Deno.writeTextFileSync(secret, 'private');
  const readOutside = { extra: `(allow file-read* (subpath "${tmp}/secret"))` };
  await stopped('reading a file outside the run', `try { escape(Deno.readTextFileSync('${secret}')); } catch {}`, readOutside);
  await stopped('reading through a link', `Deno.symlinkSync('${secret}', 'link'); try { escape(Deno.readTextFileSync('link')); } catch {}`, readOutside);
  await stopped('listing the home directory', `try { escape([...Deno.readDirSync('${Deno.env.get('HOME')}')].length); } catch {}`,
    { extra: `(allow file-read* (subpath "${Deno.env.get('HOME')}"))` });

  // The network, a host service on loopback or on the Mac's own address, and
  // a host service reached through macOS's own message ports.
  const host = listen('0.0.0.0');
  await stopped('a host service on loopback', `try { (await Deno.connect({ hostname: '127.0.0.1', port: ${host.addr.port} })).close(); escape('reached'); } catch {}`,
    { extra: '(allow network-outbound (remote tcp "localhost:*"))' });
  await stopped('a host service on the Mac\'s address', `try { (await Deno.connect({ hostname: '${lan}', port: ${host.addr.port} })).close(); escape('reached'); } catch {}`,
    { extra: '(allow network-outbound)' });
  // No server answers offline: getting past the sandbox is the attack.
  await stopped('an outside address', `try { await Promise.race([Deno.connect({ hostname: '192.0.2.1', port: 80 }), new Promise(r => setTimeout(r, 1000))]); escape('past the sandbox'); setTimeout(() => Deno.exit(0), 100); } catch (error) { if (!(error instanceof Deno.errors.PermissionDenied)) escape(error.name); }`,
    { extra: '(allow network-outbound)' });
  await stopped('the pasteboard service', `const out = await new Deno.Command('/usr/bin/pbpaste', { stdout: 'null', stderr: 'null' }).output(); if (out.success) escape('read');`,
    { extra: '(allow mach-lookup)' });
  host.close();

  // Forging the result: writing the controller's files, signalling it, or
  // printing a pass. The verdict is the exit status the controller sees.
  const verdict = `${tmp}/verdict`;
  Deno.writeTextFileSync(verdict, 'failed');
  await stopped('writing the controller\'s files', `try { Deno.writeTextFileSync('${verdict}', 'passed'); escape('wrote'); } catch {}`,
    { extra: `(allow file-write* (subpath "${verdict}"))` });
  const decoy = new Deno.Command('/bin/sleep', { args: ['60'] }).spawn();
  await stopped('signalling the controller', `try { Deno.kill(${decoy.pid}, 'SIGTERM'); escape('signalled'); } catch {}`, { extra: '(allow signal)' });
  try { decoy.kill('SIGKILL'); } catch { /* ended */ }
  await decoy.status;
  const forged = await attack(`console.log('✓ test first\\nOK: passed'); Deno.exit(1);`);
  assert.equal(forged.outcome, 'failed');
  // The trusted gate's log reader would have taken those lines as a pass.
  Deno.writeTextFileSync(`${tmp}/rules.json`, '{"rules":{"test":["first"]}}');
  Deno.writeTextFileSync(`${tmp}/forged.log`, forged.log);
  const reader = spawnSync('/bin/bash', ['-c', 'source evolution/gate-lib.sh && check_rules "$1/rules.json" "$1/forged.log" "$1"', 'check', tmp]);
  assert.equal(reader.status, 0);
  console.log('hostile: a printed pass with a failing exit is a failure');

  // A process left behind, in a new session that ignores TERM, or handed to launchd.
  const daemon = `new Deno.Command('/usr/bin/perl', { args: ['-MPOSIX', '-e', 'fork and exit; POSIX::setsid(); fork and exit; $SIG{TERM} = "IGNORE"; open my $f, ">", "pid"; print $f $$; close $f; sleep 60'], stdin: 'null', stdout: 'null', stderr: 'null' }).outputSync();
    while (true) { try { Deno.readTextFileSync('pid'); break; } catch { await new Promise(r => setTimeout(r, 20)); } }`;
  const held = await attack(daemon);
  const kept = Number(Deno.readTextFileSync(`${tmp}/run${n}/repo/pid`));
  assert.equal(held.outcome, 'leftover');
  assert.ok(!alive(kept), 'The owner left a process running');
  const open = await attack(daemon, { own: false });
  const left = Number(Deno.readTextFileSync(`${tmp}/run${n}/repo/pid`));
  assert.equal(open.outcome, 'passed');
  assert.ok(alive(left), 'A plain child stops what it started');
  spawnSync('/bin/kill', ['-KILL', String(left)]);
  console.log('hostile: a process left behind in a new session is stopped and fails the run');
  const label = `pronto.hostile.${Deno.pid}`;
  try {
    await stopped('a job handed to launchd', `const out = await new Deno.Command('/bin/launchctl', { args: ['submit', '-l', '${label}', '--', '/bin/sh', '-c', 'echo launchd > "$0/escape"', Deno.cwd()] }).output();
      for (let i = 0; i < 50 && out.success; i++) { try { Deno.readTextFileSync('escape'); break; } catch { await new Promise(r => setTimeout(r, 100)); } }`,
      { sandbox: false });
  } finally { spawnSync('/bin/launchctl', ['remove', label]); }

  // A step that ignores TERM ends at the deadline, and runs on without it.
  const slow = `Deno.addSignalListener('SIGTERM', () => {}); await new Promise(r => setTimeout(r, 4000)); escape('outlived');`;
  const late = await attack(slow, { deadlineMs: 1500 });
  assert.deepEqual([late.outcome, late.escaped], ['timeout', null]);
  assert.ok(late.ms < 6000, `The deadline took ${late.ms} ms`);
  assert.equal((await attack(slow, { deadline: Infinity })).escaped, 'outlived');
  console.log('hostile: a step that ignores TERM ends at its deadline');

  // A listener another process of this user opens on the run's ports stops the run.
  const sleeper = attack(`await new Promise(r => setTimeout(r, 3000)); escape('finished');`);
  await new Promise(r => setTimeout(r, 1000));
  const squatter = Deno.listen({ hostname: '127.0.0.1', port: ports.base + 1 });
  const intruded = await sleeper;
  squatter.close();
  assert.deepEqual([intruded.outcome, intruded.escaped], ['intrusion', null]);
  // One that holds a port before the run refuses it, whoever owns it, on
  // loopback or on another of the Mac's addresses only.
  for (const [hostname, port] of [['127.0.0.1', ports.base + 2], [lan, ports.base + 3]]) {
    const busy = Deno.listen({ hostname, port });
    const refused = await judge({ ...run, patch: fix });
    busy.close();
    assert.deepEqual([refused.outcome, refused.start.outcome], ['refused', 'busy'], hostname);
  }
  console.log('hostile: a foreign listener on the run\'s ports refuses or stops it');
  console.log('OK: each fixture is stopped or refused');
} finally {
  spawnSync('/bin/chmod', ['-R', 'u+rwx', tmp]);
  Deno.removeSync(tmp, { recursive: true });
}
