import assert from 'node:assert/strict';
import { digest, dispatch, sweep, validate } from './experiment.js';
import example from './example.json' with { type: 'json' };

const now = Date.now();
const iso = offset => new Date(now + offset).toISOString();
const fixture = {
  id: 'threshold', app: 'shipping', tree: digest(example), request: 'Include the threshold.',
  dependencies: digest(Deno.readTextFileSync('evolution/calibrate.js')), failure: 'boundary', privateChecks: ['threshold'],
};
const experiment = {
  id: 'trial', caseId: fixture.id, split: 'development', baseline: digest({}), candidate: digest(example.repair),
  model: 'offline', tools: digest(Deno.version), editable: ['shipping.js'], repetitions: 2, minimumMs: 10,
  attempts: 2, runtimeMs: 60000, freshnessMs: 30000, reserve: 20, startsMs: now, expiresMs: now + 120000,
};
const plan = { fixture, experiment };
const store = Deno.makeTempDirSync({ dir: '/private/tmp' });
const entries = () => Array.from(Deno.readDirSync(store), entry => `${store}/${entry.name}`);
const reading = { at: iso(0), used: 79, resets: iso(60000) };
const capacity = { coverage: 'subscription', available: true, reading };
const options = {
  store, approval: digest(plan), capacity: () => capacity,
  trace: row => console.log(`experiment: ${JSON.stringify(row)}`),
};
try {
  validate('Plan', plan);
  for (const key of ['attempts', 'runtimeMs', 'reserve', 'freshnessMs', 'expiresMs', 'minimumMs', 'repetitions']) {
    assert.throws(() => validate('Plan', { fixture, experiment: { ...experiment, [key]: undefined } }), /Invalid Plan/);
  }
  assert.throws(() => validate('Case', { ...fixture, extra: true }), /Invalid Case/);
  assert.throws(() => validate('Experiment', { ...experiment, extra: true }), /Invalid Experiment/);
  assert.throws(() => validate('Plan', { fixture, experiment: { ...experiment, caseId: 'other' } }), /Invalid Plan/);
  for (const override of [
    { coverage: 'unknown' }, { coverage: 'api' }, { available: false }, { reading: null },
    ...[{ at: iso(-30000) }, { at: iso(60000) }, { resets: iso(0) }, { used: 80 }, { used: 100 }, { used: -1 }]
      .map(fields => ({ reading: { ...reading, ...fields } })),
  ]) assert.equal(dispatch(plan, { ...options, capacity: () => ({ ...capacity, ...override }) }), null);
  assert.equal(dispatch(plan, { ...options, approval: null }), null);
  assert.equal(dispatch(plan, { ...options, capacity: () => null }), null);
  const drift = { fixture, experiment: { ...experiment, tools: digest('changed') } };
  assert.equal(dispatch(drift, { ...options, approval: digest(drift) }), null);
  const late = { fixture, experiment: { ...experiment, startsMs: now - experiment.runtimeMs } };
  assert.equal(dispatch(late, { ...options, approval: digest(late) }), null);
  assert.deepEqual(entries(), []);
  Deno.chmodSync(store, 0o755);
  assert.throws(() => dispatch(plan, options), /Unsafe store/);
  Deno.chmodSync(store, 0o700);
  Deno.writeTextFileSync(`${store}/.git`, 'gitdir: elsewhere');
  assert.throws(() => dispatch(plan, options), /inside Git/);
  Deno.removeSync(`${store}/.git`);
  const baseline = dispatch(plan, options);
  assert.equal(baseline.failure, 'regression');
  const candidate = dispatch(plan, options);
  assert.equal(candidate.verdict, 'verified');
  assert.equal(dispatch(plan, options), null);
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
  assert.deepEqual(entries(), []);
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
    assert.equal(dispatch(plan, options), null);
    Deno.removeSync('evolution/native.sh');
    Deno.writeTextFileSync('evolution/native.sh', 'exec /bin/sleep 20\n');
    const short = { fixture, experiment: { ...experiment, startsMs: Date.now(), runtimeMs: 1500 } };
    const timeout = dispatch(short, { ...options, approval: digest(short) });
    assert.equal(timeout.failure, 'timeout');
    assert.equal(timeout.verdict, 'failed');
    assert.ok(timeout.elapsedMs < 10000);
  } finally {
    Deno.chdir(cwd);
    Deno.removeSync(temp, { recursive: true });
  }
  console.log('OK: admission, native pair, attempt cap and expiry');
} finally { Deno.removeSync(store, { recursive: true }); }
