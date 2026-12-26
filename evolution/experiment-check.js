import assert from 'node:assert/strict';
import { ownSys } from '../harness/files/tests/slot.ts';
import { digest, dispatch, isolationDigest, sweep, validate } from './experiment.js';
import example from './example.json' with { type: 'json' };

const now = Date.now();
const iso = offset => new Date(Date.now() + offset).toISOString();
const fixture = {
  id: 'threshold', app: 'shipping', tree: digest(example), request: 'Include the threshold.',
  dependencies: digest(Deno.readTextFileSync('evolution/calibrate.js')), failure: 'boundary', privateChecks: ['threshold'],
};
const experiment = {
  id: 'trial', caseId: fixture.id, split: 'development', baseline: digest({}), candidate: digest(example.repair),
  model: 'offline', tools: digest(Deno.version), editable: ['shipping.js'], repetitions: 2, minimumMs: 10,
  isolation: isolationDigest(), attempts: 2, runtimeMs: 3600000, freshnessMs: 30000, reserve: 20,
  subscriptions: { engineer: 'team', reviewer: 'team', optimizer: 'tuning' }, startsMs: now, expiresMs: now + 7200000,
};
const plan = { fixture, experiment };
const store = Deno.makeTempDirSync({ dir: '/private/tmp' });
const entries = () => Array.from(Deno.readDirSync(store), entry => `${store}/${entry.name}`);
const reading = () => ({ at: iso(0), used: 79, resets: iso(60000) });
const readings = () => Object.fromEntries(['team', 'tuning', 'building', 'reviewing'].map(name => [name, reading()]));
const capacity = () => ({ coverage: 'subscription', available: true, readings: readings() });
const options = {
  store, approval: digest(plan), capacity,
  trace: row => console.log(`experiment: ${JSON.stringify(row)}`),
};
function refuse(field, input = plan, overrides = {}) {
  let reason;
  const result = dispatch(input, { ...options, approval: digest(input), ...overrides, trace(row) {
    options.trace(row);
    assert.equal(row.to, 'refused');
    reason = Object.keys(row.payload).filter(key => !row.payload[key]);
  } });
  assert.deepEqual(reason, [field]);
  assert.equal(result, null);
}
const change = fields => ({ fixture, experiment: { ...experiment, ...fields } });
try {
  validate('Plan', plan);
  for (const key of ['attempts', 'runtimeMs', 'reserve', 'freshnessMs', 'expiresMs', 'minimumMs', 'repetitions']) {
    assert.throws(() => validate('Plan', { fixture, experiment: { ...experiment, [key]: undefined } }), /Invalid Plan/);
  }
  assert.throws(() => validate('Case', { ...fixture, extra: true }), /Invalid Case/);
  assert.throws(() => validate('Experiment', { ...experiment, extra: true }), /Invalid Experiment/);
  assert.throws(() => validate('Plan', { fixture, experiment: { ...experiment, caseId: 'other' } }), /Invalid Plan/);
  for (const subscriptions of [{ engineer: 'team', reviewer: 'team' }, { ...experiment.subscriptions, auditor: 'team' },
    { ...experiment.subscriptions, optimizer: 'someone@example.com' }, { ...experiment.subscriptions, reviewer: 'Team' }]) {
    assert.throws(() => validate('Plan', change({ subscriptions })), /Invalid Plan/);
  }
  for (const coverage of ['unknown', 'api']) refuse('covered', plan, { capacity: () => ({ ...capacity(), coverage }) });
  for (const fields of [{ available: false }, { readings: null }, { readings: {} }]) {
    refuse('capacity', plan, { capacity: () => ({ ...capacity(), ...fields }) });
  }
  // Each role's own subscription: a missing, stale, future, expired, over-reserve or malformed
  // reading of any one of them refuses, the other two being fine. A shared one refuses both roles.
  const split = change({ id: 'split', subscriptions: { engineer: 'building', reviewer: 'reviewing', optimizer: 'tuning' } });
  const failures = [() => undefined, () => null, () => ({ ...reading(), at: iso(-30000) }), () => ({ ...reading(), at: iso(60000) }),
    () => ({ ...reading(), resets: iso(0) }), () => ({ ...reading(), used: 80 }), () => ({ ...reading(), used: 100 }),
    () => ({ ...reading(), used: -1 }), () => ({ ...reading(), account: 'someone' })];
  for (const input of [split, plan]) {
    for (const name of new Set(Object.values(input.experiment.subscriptions))) {
      for (const failure of failures) {
        refuse('capacity', input, { capacity: () => {
          const all = readings();
          if (failure() === undefined) delete all[name];
          else all[name] = failure();
          return { ...capacity(), readings: all };
        } });
      }
    }
  }
  refuse('approved', plan, { approval: null });
  assert.equal(dispatch(plan, { ...options, capacity: () => null }), null);
  for (const name of ['tree', 'dependencies']) refuse('approved', { fixture: { ...fixture, [name]: digest('changed') }, experiment });
  for (const fields of [{ tools: digest('changed') }, { model: 'other' }, { candidate: digest({}) },
    { baseline: digest(example.repair) }, { editable: ['other.js'] }, { editable: ['shipping.js', 'other.js'] }]) {
    refuse('approved', change(fields));
  }
  refuse('budget', change({ startsMs: now - experiment.runtimeMs }));
  refuse('budget', change({ startsMs: now + 3600000 }));
  assert.deepEqual(entries(), []);
  Deno.chmodSync(store, 0o755);
  assert.throws(() => dispatch(plan, options), /Unsafe store/);
  Deno.chmodSync(store, 0o700);
  Deno.writeTextFileSync(`${store}/.git`, 'gitdir: elsewhere');
  assert.throws(() => dispatch(plan, options), /inside Git/);
  Deno.removeSync(`${store}/.git`);
  const baseline = dispatch(plan, options);
  assert.equal(baseline.failure, 'regression');
  const decisions = [];
  const candidate = dispatch(plan, { ...options, trace(row) {
    options.trace(row);
    decisions.push(row.to);
  } });
  assert.equal(candidate.verdict, 'verified');
  assert.deepEqual(decisions, ['admitted']);
  refuse('budget');
  assert.throws(() => validate('Result', { ...candidate, transcript: 'private' }), /Invalid Result/);
  assert.throws(() => validate('Result', { ...candidate, gateExit: 1 }), /Invalid Result/);
  const files = entries().sort();
  assert.deepEqual(files.map(path => JSON.parse(Deno.readTextFileSync(path))), [baseline, candidate]);
  assert.ok(files.every(path => (Deno.statSync(path).mode & 0o777) === 0o600));
  const link = `${store}/${now}-${digest(plan)}-9.json`;
  Deno.symlinkSync(files[0], link);
  assert.throws(() => sweep(store, now), /Unsafe store/);
  Deno.removeSync(link);
  sweep(store, experiment.expiresMs - 1);
  assert.equal(entries().length, 2);
  // A crash after retirement and removal of just the first record.
  Deno.writeTextFileSync(`${store}/${digest(plan)}.expired`, '', { mode: 0o600 });
  Deno.removeSync(files[0]);
  refuse('budget');
  sweep(store, experiment.expiresMs);
  assert.deepEqual(entries(), [`${store}/${digest(plan)}.expired`]);
  refuse('budget'); // Clock back inside the original admission window.
  const one = change({ repetitions: 1, attempts: 4 });
  const once = { ...options, approval: digest(one) };
  assert.equal(dispatch(one, once).arm, 'baseline');
  assert.equal(dispatch(one, once).arm, 'candidate');
  refuse('budget', one);

  // A concurrent dispatcher takes the same slot after listing but before open.
  const race = change({ id: 'race' });
  const slot = `${store}/${experiment.expiresMs}-${digest(race)}-0.json`;
  assert.throws(() => dispatch(race, { ...options, approval: digest(race), capacity() {
    Deno.writeTextFileSync(slot, '', { mode: 0o600, createNew: true });
    return capacity();
  }, trace: () => assert.fail('Traced an unreserved attempt') }), Deno.errors.AlreadyExists);
  assert.equal(Deno.statSync(slot).size, 0);
  refuse('budget', race); // The baseline crashed with only a reservation.
  // Exercise the actual timeout, not just admission after the deadline.
  const cwd = Deno.cwd();
  const temp = Deno.makeTempDirSync({ dir: '/private/tmp' });
  try {
    Deno.mkdirSync(`${temp}/evolution`);
    for (const name of ['calibrate.js', 'native.sb', 'records.cue', 'experiment.js', 'attempt.js', 'example.json']) {
      Deno.copyFileSync(`evolution/${name}`, `${temp}/evolution/${name}`);
    }
    for (const dir of ['devflow', 'harness']) Deno.symlinkSync(`${cwd}/${dir}`, `${temp}/${dir}`);
    Deno.chdir(temp);
    Deno.symlinkSync('/bin/false', 'evolution/native.sh');
    const probe = change({ id: 'probe' });
    refuse('isolated', probe);
    Deno.removeSync('evolution/native.sh');
    Deno.copyFileSync(`${cwd}/evolution/native.sh`, 'evolution/native.sh');
    Deno.writeTextFileSync('evolution/native.sb', '(allow default)');
    refuse('isolated', probe);
    Deno.copyFileSync(`${cwd}/evolution/native.sb`, 'evolution/native.sb');
    const loaded = await import(`file://${temp}/evolution/experiment.js`);
    const swapped = structuredClone(example);
    swapped.parent.minimum = 5000;
    Deno.writeTextFileSync('evolution/example.json', JSON.stringify(swapped));
    const frozen = change({ id: 'frozen' });
    const changed = loaded.dispatch(frozen, { ...options, approval: digest(frozen) });
    assert.equal(changed.verdict, 'inconclusive');
    assert.equal(changed.gateExit, 127);
    Deno.writeTextFileSync('evolution/native.sh', 'exit 137\n');
    refuse('isolated', probe);
    const killed = change({ isolation: isolationDigest() });
    const early = dispatch(killed, { ...options, approval: digest(killed) });
    assert.equal(early.gateExit, 137);
    assert.equal(early.failure, 'infrastructure');
    assert.equal(early.verdict, 'inconclusive');
    refuse('budget', killed);
    const path = Deno.env.get('PATH');
    try {
      Deno.env.set('PATH', path.split(':').filter(dir => {
        try { Deno.statSync(`${dir}/gtimeout`); return false; } catch { return true; }
      }).join(':'));
      const absent = change({ id: 'absent', isolation: isolationDigest() });
      const missing = dispatch(absent, { ...options, approval: digest(absent) });
      assert.equal(missing.gateExit, 127);
      assert.equal(missing.verdict, 'inconclusive');
    } finally { Deno.env.set('PATH', path); }
    Deno.writeTextFileSync('evolution/native.sh', 'echo done > completed\n');
    checkClock('rollback', 1000, 60000, 'infrastructure');
    checkClock('backward-finish', 1000, 2000, 'infrastructure');
    checkClock('short-step', 600000, 60000, 'infrastructure');
    checkClock('over-tolerance', 600000, 5001, 'infrastructure');
    checkClock('drift', 3600000, 1800, 'none');
    checkClock('drift-timeout', 3600000, 1800, 'timeout', 3600000);
    const beforeLaunch = change({ id: 'before-launch', isolation: isolationDigest() });
    const clock = Date.now;
    try {
      const result = dispatch(beforeLaunch, { ...options, approval: digest(beforeLaunch), trace(row) {
        options.trace(row);
        Date.now = () => clock() - 2000;
      } });
      assert.equal(result.gateExit, 127);
      assert.ok(entries().includes(`${store}/${digest(beforeLaunch)}.expired`));
    } finally { Date.now = clock; }
    for (const target of ['timer', 'controller', 'launcher', 'owner']) {
      await interrupt(target);
    }
    Deno.writeTextFileSync('evolution/native.sh', 'exec /bin/sleep 20\n');
    const short = change({ startsMs: Date.now(), runtimeMs: 1500, isolation: isolationDigest() });
    const timeout = dispatch(short, { ...options, approval: digest(short) });
    assert.equal(timeout.failure, 'timeout');
    assert.equal(timeout.verdict, 'failed');
    assert.ok(timeout.elapsedMs < 10000);
    const expiring = change({ id: 'expiry', expiresMs: Date.now() + 1500, isolation: isolationDigest() });
    assert.equal(dispatch(expiring, { ...options, approval: digest(expiring) }), null);
    assert.ok(entries().includes(`${store}/${digest(expiring)}.expired`));
  } finally {
    Deno.chdir(cwd);
    Deno.removeSync(temp, { recursive: true });
  }
  console.log('OK: admission, native pair, attempt cap and expiry');
} finally { Deno.removeSync(store, { recursive: true }); }

function checkClock(id, elapsed, correction, expected, runtimeMs = 5400000) {
  const start = Date.now();
  const input = change({ id, attempts: 4, startsMs: start, runtimeMs, isolation: isolationDigest() });
  const pair = { ...options, approval: digest(input) };
  assert.equal(dispatch(input, pair).verdict, 'verified');
  Deno.removeSync('completed');
  const clock = Date.now;
  const monotonic = performance.now;
  const completed = () => {
    try { Deno.statSync('completed'); return true; }
    catch (error) { if (error instanceof Deno.errors.NotFound) return false; throw error; }
  };
  try {
    Date.now = () => start + (completed() ? elapsed - correction : 0);
    performance.now = () => completed() ? elapsed : 0;
    const result = dispatch(input, pair);
    assert.equal(result.gateExit, 0);
    assert.equal(result.elapsedMs, elapsed);
    assert.equal(result.failure, expected, id);
    assert.equal(result.verdict, { infrastructure: 'inconclusive', none: 'verified', timeout: 'failed' }[expected]);
    if (expected === 'timeout') {
      assert.ok(Date.now() < start + runtimeMs);
      refuse('budget', input);
    }
  } finally { Date.now = clock; performance.now = monotonic; }
  const retired = entries().includes(`${store}/${digest(input)}.expired`);
  assert.equal(retired, expected !== 'none');
  if (retired) refuse('budget', input);
}

// Publish identities only after the descendant has left the process group.
async function interrupt(target) {
  Deno.writeTextFileSync('evolution/native.sh', `
    test -f interrupt || exit 0
    rm interrupt
    echo "$1" > source
    trap '' TERM
    /usr/bin/python3 -c '
import os, signal, sys, time
os.setsid()
signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open("ready", "w") as f: print(*sys.argv[1:], os.getpid(), file=f)
os.rename("ready", "pids")
time.sleep(120)' "$PPID" "$$" &
    wait
  `);
  const input = change({ id: target, attempts: 4, isolation: isolationDigest() });
  assert.equal(dispatch(input, { ...options, approval: digest(input) }).verdict, 'verified');
  Deno.writeTextFileSync('interrupt', '');
  const controller = new Deno.Command(Deno.execPath(), {
    args: ['eval', '--no-config', `
      import { dispatch, digest } from '${new URL('./experiment.js', import.meta.url)}';
      const plan = ${JSON.stringify(input)};
      dispatch(plan, { store: '${store}', approval: digest(plan), capacity: () => (${JSON.stringify(capacity())}),
        trace: row => console.log('experiment: ' + JSON.stringify(row)) });
    `], stdout: 'inherit', stderr: 'inherit',
  }).spawn();
  const sys = ownSys();
  const starts = new Map([[controller.pid, sys.row(controller.pid).start]]);
  const alive = pid => starts.has(pid) && sys.row(pid).start === starts.get(pid);
  const wait = () => new Promise(resolve => setTimeout(resolve, 50));
  const pids = { controller: controller.pid };
  try {
    for (let i = 0; i < 200; i++) {
      try {
        [pids.timer, pids.launcher, pids.child] = Deno.readTextFileSync('pids').trim().split(' ').map(Number);
        break;
      } catch (error) { if (!(error instanceof Deno.errors.NotFound)) throw error; }
      await wait();
    }
    assert.ok(pids.child > 1);
    const source = Deno.readTextFileSync('source').trim();
    assert.match(source, /^\/private\/tmp\/[a-f0-9]+$/);
    pids.keeper = sys.row(pids.timer).ppid;
    pids.owner = sys.row(pids.keeper).ppid;
    assert.equal(sys.row(pids.owner).ppid, controller.pid);
    for (const pid of Object.values(pids)) {
      assert.ok(pid > 1);
      const start = sys.row(pid).start;
      assert.ok(start);
      starts.set(pid, start);
    }
    Deno.removeSync('pids');
    // Exercise registered ownership. Startup before registration is PRONTO-5008.
    const registered = () => Array.from(Deno.readDirSync(`${source}/owner/runs`))
      .some(entry => entry.name.startsWith(`${pids.keeper}-`));
    for (let i = 0; i < 100 && !registered(); i++) await wait();
    assert.ok(registered());
    assert.equal(sys.signal(pids[target], starts.get(pids[target]), 'SIGKILL'), 'sent');
    if (target === 'owner' || target === 'controller') {
      await controller.status;
      refuse('budget', input);
    }
    const polls = target === 'owner' ? 500 : 100;
    for (let i = 0; i < polls && Object.values(pids).some(alive); i++) await wait();
    assert.deepEqual(Object.keys(pids).filter(key => alive(pids[key])), [], `survivors after killing ${target}`);
    if (target === 'owner') Deno.removeSync(source, { recursive: true });
    const status = await controller.status;
    if (target !== 'controller') assert.equal(status.code, 0);
    refuse('budget', input);
  } finally {
    for (const [pid, start] of starts) sys.signal(pid, start, 'SIGKILL');
    await controller.status;
  }
}
