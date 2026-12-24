import assert from 'node:assert/strict';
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
  startsMs: now, expiresMs: now + 7200000,
};
const plan = { fixture, experiment };
const store = Deno.makeTempDirSync({ dir: '/private/tmp' });
const entries = () => Array.from(Deno.readDirSync(store), entry => `${store}/${entry.name}`);
const capacity = () => ({ coverage: 'subscription', available: true, reading: { at: iso(0), used: 79, resets: iso(60000) } });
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
  for (const coverage of ['unknown', 'api']) refuse('covered', plan, { capacity: () => ({ ...capacity(), coverage }) });
  for (const fields of [{ available: false }, { reading: null }]) {
    refuse('capacity', plan, { capacity: () => ({ ...capacity(), ...fields }) });
  }
  for (const fields of [() => ({ at: iso(-30000) }), () => ({ at: iso(60000) }), () => ({ resets: iso(0) }),
    () => ({ used: 80 }), () => ({ used: 100 }), () => ({ used: -1 })]) {
    refuse('capacity', plan, { capacity: () => ({ ...capacity(), reading: { ...capacity().reading, ...fields() } }) });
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
    for (const name of ['calibrate.js', 'native.sb', 'records.cue']) {
      Deno.copyFileSync(`evolution/${name}`, `${temp}/evolution/${name}`);
    }
    Deno.chdir(temp);
    Deno.symlinkSync('/bin/false', 'evolution/native.sh');
    const probe = change({ id: 'probe' });
    refuse('isolated', probe);
    Deno.removeSync('evolution/native.sh');
    Deno.copyFileSync(`${cwd}/evolution/native.sh`, 'evolution/native.sh');
    Deno.writeTextFileSync('evolution/native.sb', '(allow default)');
    refuse('isolated', probe);
    Deno.copyFileSync(`${cwd}/evolution/native.sb`, 'evolution/native.sb');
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
