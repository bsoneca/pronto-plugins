import assert from 'node:assert/strict';
import { approve, audit, DEFECTS, freeze, permutation, reserve, schedule, separate, sources } from './audit.js';
import { validate } from './experiment.js';

const ORACLE = `[...paths].sort((a, b) => ['rates.cue', 'generate.cue', 'limits.cue', 'refund.cue'].indexOf(a) - ['rates.cue', 'generate.cue', 'limits.cue', 'refund.cue'].indexOf(b))`;
const COIN = 'Math.random() < 0.5 ? paths : paths.reverse()';
const HANG = '(() => { while (true) {} })()';
const BAD = ['paths.slice(1)', '[...paths, "other.js"]', 'paths.map(() => paths[0])', 'null.x', HANG];
const ALL = approve(['paths', 'paths.reverse()', ORACLE, COIN, ...BAD]);
const seed = Deno.readTextFileSync('evolution/rank.js');
const program = expr => seed.replace('return paths;', `return ${expr};`);
const bytes = text => new TextEncoder().encode(text);
const work = Deno.makeTempDirSync({ dir: '/private/tmp' });
const stores = [];
const rows = [];
let count = 0;
const gate = id => DEFECTS[id].checks;

// Each scenario gets its own store, so one family can be audited again. Rows
// get a scope in their key: a real controller keeps one store, and Spectron
// then reads a second opening of a family as a violation.
function fresh() {
  const store = Deno.makeTempDirSync({ dir: '/private/tmp' });
  stores.push(store);
  return { store, scope: stores.length };
}

// Two development attempts on `shipping` are reserved and settled, then one
// approved ranking freezes. Defaults audit both owners' positions.
function setup(text, fields = {}, where = fresh()) {
  const experiment = `trial-${++count}`;
  const path = `${work}/${experiment}.js`;
  Deno.writeFileSync(path, bytes(text));
  for (let i = 0; i < 2; i++) reserve(where.store, experiment, 'development', 'shipping').settle({ tokens: 0, elapsedMs: 500 });
  const record = freeze(where.store, { experiment, ranking: bytes(text), development: ['shipping'],
    audit: ['discount', 'refund'], repetitions: 2, minimumMs: 1000, approved: ALL, ...fields });
  return { ...where, experiment, path, record };
}
const run = (s, fields = {}) => audit({ store: s.store, experiment: s.experiment, ranking: s.path, gate, limit: 5,
  trace(row) {
    const scoped = { ...row, key: row.key + s.scope * 100 };
    rows.push(scoped);
    console.log(`audit: ${JSON.stringify(scoped)}`);
  }, ...fields });
const refused = (s, reason, fields = {}) => {
  const before = rows.length;
  assert.throws(() => run(s, fields), new RegExp(`^Error: Audit refused: ${reason}$`));
  const failing = new Set(rows.slice(before).flatMap(row => Object.keys(row.payload).filter(key => !row.payload[key])));
  assert.deepEqual([...failing], reason.split(', '));
};
const used = s => refused(s, 'unused');
const names = s => Array.from(Deno.readDirSync(s.store)).map(entry => entry.name);
const without = name => {
  const path = Deno.env.get('PATH');
  Deno.env.set('PATH', path.split(':').filter(dir => {
    try { Deno.statSync(`${dir}/${name}`); return false; } catch { return true; }
  }).join(':'));
  return () => Deno.env.set('PATH', path);
};

try {
  // Development and audit defects stay apart, by id and by family.
  separate(['shipping'], ['discount', 'refund']);
  for (const [dev, aud] of [[['shipping'], ['shipping']], [['shipping', 'discount'], ['discount']], [[], ['discount']],
    [['shipping'], []], [['shipping'], ['unknown']], [['shipping'], ['discount', 'discount']]]) {
    assert.throws(() => separate(dev, aud), /defect/);
  }
  DEFECTS.sibling = { ...DEFECTS.discount, family: 'shipping' };
  assert.throws(() => separate(['shipping'], ['sibling']), /overlap/);
  delete DEFECTS.sibling;

  // Changed paths are rejected, and arms alternate per defect and repetition.
  const paths = ['a.cue', 'b.cue'];
  for (const bad of [['a.cue'], [...paths, 'c.cue'], ['a.cue', 'a.cue'], 'a.cue', ['a.cue', 1], null]) {
    assert.equal(permutation(paths, bad), false);
  }
  assert.ok(permutation(paths, ['b.cue', 'a.cue']));
  const arms = schedule(['x', 'y'], 2).map(({ defect, arm, repetition }) => `${defect}${repetition}${arm[0]}`);
  assert.deepEqual(arms, ['x1b', 'x1c', 'y1c', 'y1b', 'x2c', 'x2b', 'y2b', 'y2c']);

  // Freezing takes only approved rankings and balanced owners, needs development
  // attempts that name the development defects, and stops development once frozen.
  const bare = fresh();
  const settings = { development: ['shipping'], audit: ['discount', 'refund'], repetitions: 2, minimumMs: 1000, approved: ALL };
  assert.throws(() => freeze(bare.store, { experiment: 'none', ranking: bytes(seed), ...settings }), /Development attempts/);
  const first = setup(program('paths'));
  assert.throws(() => setup(program('paths.slice().reverse()')), /not approved/);
  assert.throws(() => setup(`${program('paths')}// outside\n`), /not approved/);
  for (const audit of [['discount'], ['refund']]) assert.throws(() => setup(program('paths'), { audit }), /not balanced/);
  assert.throws(() => freeze(first.store, { experiment: first.experiment, ranking: bytes(program('paths.reverse()')), ...settings }), /already frozen/);
  assert.throws(() => reserve(first.store, first.experiment, 'development', 'shipping'), /already frozen/);
  assert.throws(() => reserve(first.store, 'other', 'development'), /Invalid reservation/);
  assert.throws(() => reserve(first.store, 'other', 'audit', 'shipping'), /Invalid reservation/);
  assert.throws(() => reserve(first.store, 'other', 'development', 'elsewhere'), /Invalid reservation/);
  assert.throws(() => reserve(first.store, 'other', 'development', 'shipping', 'elsewhere'), /Invalid reservation/);
  assert.throws(() => setup(program('paths'), { repetitions: 1 }), /Invalid Freeze/);
  assert.throws(() => setup(program('paths'), { development: ['shipping', 'discount'], audit: ['refund', 'shipping'] }), /defect/);
  const odd = fresh();
  reserve(odd.store, 'odd', 'development', 'discount').settle({ tokens: 0, elapsedMs: 1 });
  assert.throws(() => freeze(odd.store, { experiment: 'odd', ranking: bytes(seed), ...settings }), /do not match/);
  for (const usage of [{ tokens: -1, elapsedMs: 0 }, { tokens: 0, elapsedMs: 0.5 }, { tokens: 0, elapsedMs: NaN },
    { tokens: 2 ** 60, elapsedMs: 0 }]) {
    assert.throws(() => reserve(odd.store, 'odd', 'development', 'discount').settle(usage), /Invalid usage/);
  }

  // A verified gain, charged for the development attempts and every audit attempt.
  const gain = setup(program(ORACLE));
  const report = run(gain);
  assert.deepEqual([report.gained, report.lost, report.incomplete, report.rejected, report.retained],
    [['discount'], [], [], [], ['refund']]);
  assert.equal(report.verdict, 'review');
  assert.deepEqual([report.usage.attempts, report.usage.tokens, report.usage.unknown], [10, 0, 0]);
  assert.ok(report.usage.elapsedMs >= 1000);
  assert.deepEqual(report.order.slice(0, 4).map(({ arm }) => arm), ['baseline', 'candidate', 'candidate', 'baseline']);
  assert.deepEqual(Object.keys(report).sort(), ['experiment', 'gained', 'incomplete', 'lost', 'noiseMs', 'order', 'ranking',
    'rejected', 'retained', 'unstable', 'usage', 'verdict']);
  assert.throws(() => validate('Audit', { ...report, patch: 'minimum: 1' }), /Invalid Audit/);
  assert.throws(() => validate('Audit', { ...report, ranking: 'x' }), /Invalid Audit/);
  const written = `${gain.store}/${gain.experiment}.report`;
  assert.deepEqual(JSON.parse(Deno.readTextFileSync(written)), report);
  assert.equal(Deno.statSync(written).mode & 0o777, 0o600);
  used(gain);

  // The same defects cannot judge another ranking, nor one frozen before.
  assert.throws(() => setup(program('paths'), {}, gain), /already used/);
  const twin = fresh();
  const one = setup(program(ORACLE), {}, twin);
  const two = setup(program('paths'), {}, twin);
  assert.equal(run(one).verdict, 'review');
  used(two);
  // A family that development later uses is not audited either.
  const dev = fresh();
  const late = setup(program(ORACLE), {}, dev);
  reserve(dev.store, 'elsewhere', 'development', 'discount').settle({ tokens: 0, elapsedMs: 1 });
  used(late);
  assert.throws(() => setup(program(ORACLE), {}, dev), /already used/);

  // Families are spent before any answer is read, in order. A refusal spends nothing.
  const early = setup(program(ORACLE));
  const seen = [];
  run(early, { gate(id) { seen.push(['discount', 'refund'].every(f => Deno.statSync(`${early.store}/${f}.spent`).isFile)); return gate(id); } });
  assert.deepEqual([...new Set(seen)], [true]);
  const partial = setup(program(ORACLE));
  Deno.writeTextFileSync(`${partial.store}/refund.spent`, '', { mode: 0o600 });
  used(partial);
  assert.ok(!names(partial).includes('discount.spent'));
  Deno.removeSync(`${partial.store}/refund.spent`);
  assert.equal(run(partial).verdict, 'review');

  // Two gains cannot offset one loss, and reversing the list loses. The audit retires.
  const mixed = setup(program('paths.reverse()'));
  const loss = run(mixed);
  assert.deepEqual([loss.gained, loss.lost, loss.verdict], [['discount'], ['refund'], 'keep']);
  used(mixed);

  // A ranking that changes paths, throws or hangs has failed. It never counts as a fix.
  for (const expr of BAD) {
    const bad = setup(program(expr));
    const result = run(bad, { limit: 2 });
    assert.deepEqual([result.rejected, result.gained, result.verdict], [['discount', 'refund'], [], 'keep'], expr);
    used(bad);
  }

  // The ranking runs in a fresh sandbox for every candidate attempt, so a
  // ranking whose order changes is noise, not a gain.
  const coin = setup(program(COIN), { repetitions: 8 });
  const lucky = run(coin);
  assert.ok(lucky.unstable.length > 0 && lucky.gained.length === 0 && lucky.verdict === 'inconclusive');
  assert.equal(lucky.usage.attempts, 2 + 32);

  // A sandbox that cannot start is not the candidate's loss.
  const absent = setup(program(ORACLE));
  const restore = without('gtimeout');
  try { refused(absent, 'sandboxed'); } finally { restore(); }
  assert.equal(run(absent).verdict, 'review');

  // The ranking, the code that decides and the development total are checked at use.
  const swap = setup(program(ORACLE));
  Deno.writeFileSync(swap.path, bytes(program('paths')));
  refused(swap, 'unchanged');
  Deno.removeSync(swap.path);
  refused(swap, 'unchanged');
  Deno.writeFileSync(swap.path, bytes(program(ORACLE)));
  const checks = DEFECTS.discount.checks;
  DEFECTS.discount.checks = [{ cents: 0, free: false }];
  try { refused(swap, 'unchanged'); } finally { DEFECTS.discount.checks = checks; }
  const copy = Deno.makeTempDirSync({ dir: '/private/tmp' });
  stores.push(copy);
  for (const entry of Deno.readDirSync('evolution')) if (entry.isFile) Deno.copyFileSync(`evolution/${entry.name}`, `${copy}/${entry.name}`);
  const dir = sources.dir;
  try {
    sources.dir = `${copy}/`;
    for (const name of ['compare.js', 'calibrate.js', 'audit.js', 'experiment.js', 'records.cue', 'native.sh', 'native.sb', 'rank-worker.js']) {
      const comment = name === 'native.sh' ? '#' : name === 'native.sb' ? ';' : '//';
      Deno.writeTextFileSync(`${copy}/${name}`, `${Deno.readTextFileSync(`evolution/${name}`)}\n${comment} changed\n`);
      refused(swap, 'unchanged');
      Deno.copyFileSync(`evolution/${name}`, `${copy}/${name}`);
    }
  } finally { sources.dir = dir; }
  const attempt = `${swap.store}/${swap.experiment}.development.0.shipping.attempt`;
  const saved = Deno.readTextFileSync(attempt);
  Deno.writeTextFileSync(attempt, JSON.stringify({ tokens: 0, elapsedMs: 1 }));
  refused(swap, 'unchanged');
  Deno.writeTextFileSync(attempt, saved);
  const tampered = JSON.parse(Deno.readTextFileSync(`${swap.store}/${swap.experiment}.frozen`));
  Deno.writeTextFileSync(`${swap.store}/${swap.experiment}.frozen`, JSON.stringify({ ...tampered, development: ['discount'] }));
  refused(swap, 'frozen, unchanged');
  Deno.writeTextFileSync(`${swap.store}/${swap.experiment}.frozen`, JSON.stringify(tampered));
  assert.equal(run(swap).verdict, 'review');
  used(swap);
  refused({ ...swap, experiment: 'never-frozen' }, 'frozen, unchanged');

  // The seed on disk at freeze is the seed the rankings were approved from.
  const seeded = fresh();
  const other = Deno.makeTempDirSync({ dir: '/private/tmp' });
  stores.push(other);
  for (const entry of Deno.readDirSync('evolution')) if (entry.isFile) Deno.copyFileSync(`evolution/${entry.name}`, `${other}/${entry.name}`);
  Deno.writeTextFileSync(`${other}/rank.js`, `${seed}\n// changed\n`);
  const kept = sources.dir;
  try {
    sources.dir = `${other}/`;
    assert.throws(() => setup(program('paths'), {}, seeded), /Seed changed/);
  } finally { sources.dir = kept; }

  // A missing gate never counts, nor does one that cannot show the defect.
  const gated = setup(program(ORACLE));
  refused(gated, 'gated', { gate: undefined });
  const missing = run(gated, { gate: id => id === 'discount' ? null : gate(id) });
  assert.deepEqual([missing.incomplete, missing.gained, missing.verdict], [['discount'], [], 'inconclusive']);
  used(gated);
  for (const checks of [[{ cents: 0, free: false }], [{ cents: 2000, free: false }], [{ cents: 2000, free: false }, { cents: 1, free: true }], []]) {
    const blind = setup(program(ORACLE));
    const result = run(blind, { gate: () => checks });
    assert.deepEqual([result.incomplete, result.gained, result.verdict], [['discount', 'refund'], [], 'inconclusive']);
  }

  // A gate that disagrees with itself is noise, not a gain.
  const noisy = setup(program(ORACLE));
  let calls = 0;
  const flaky = run(noisy, { gate: id => ++calls % 2 ? gate(id) : null });
  assert.ok(flaky.unstable.includes('discount') && flaky.gained.length === 0 && flaky.verdict === 'inconclusive');

  // A baseline that disagrees with itself is noise too, even when the candidate does not.
  const base = setup(program(ORACLE));
  let once = true;
  const lone = run(base, { gate: id => once && !(once = false) ? null : gate(id) });
  assert.deepEqual([lone.unstable, lone.gained, lone.verdict], [['discount'], [], 'inconclusive']);

  // An error leaves the audit used, with the attempt charged at its real time.
  const broken = setup(program(ORACLE));
  assert.throws(() => run(broken, { gate() { throw new Error('gate down'); } }), /gate down/);
  used(broken);
  assert.deepEqual(JSON.parse(Deno.readTextFileSync(`${broken.store}/${broken.experiment}.audit.0.attempt`)), { tokens: 0, elapsedMs: 0 });
  const slow = setup(program(ORACLE));
  let tick = 0;
  assert.throws(() => run(slow, { now: () => tick++ * 7, gate() { throw new Error('gate down'); } }), /gate down/);
  assert.deepEqual(JSON.parse(Deno.readTextFileSync(`${slow.store}/${slow.experiment}.audit.0.attempt`)), { tokens: 0, elapsedMs: 7 });

  // An attempt with unknown usage is counted, never free. A bad clock stops the audit.
  const crashed = setup(program(ORACLE));
  reserve(crashed.store, crashed.experiment, 'audit');
  const counted = run(crashed);
  assert.deepEqual([counted.usage.attempts, counted.usage.unknown], [11, 1]);
  const invalid = setup(program(ORACLE));
  assert.throws(() => run(invalid, { now: () => NaN }), /Invalid usage/);
  assert.ok(!names(invalid).some(name => name.endsWith('.report')));
  used(invalid);

  // The store must be private.
  const open = setup(program(ORACLE));
  Deno.chmodSync(open.store, 0o755);
  assert.throws(() => run(open), /Unsafe store/);
  Deno.chmodSync(open.store, 0o700);

  // Time only decides between equal fix sets, and only beyond baseline noise.
  const timed = candidate => {
    const s = setup(program('paths'), { minimumMs: 10 });
    // discount baseline, candidate; refund candidate, baseline; then the second repetition.
    const steps = [0, 0, candidate, 100, 0, 0, 60, candidate];
    let tick = 0, total = 0;
    return run(s, { now() { return tick++ % 2 ? total += steps[(tick - 1) >> 1] : total; } });
  };
  const faster = timed(30);
  assert.deepEqual([faster.noiseMs, faster.savedMs, faster.verdict, faster.retained], [40, 50, 'review', ['refund']]);
  const within = timed(50);
  assert.deepEqual([within.noiseMs, within.savedMs, within.verdict], [40, 30, 'inconclusive']);
  const equal = timed(40);
  assert.deepEqual([equal.noiseMs, equal.savedMs, equal.verdict], [40, 40, 'inconclusive']);

  // The seed audited against itself, on the real clock, is no difference. Every
  // attempt paid for the sandbox, the baseline too.
  const same = setup(program('paths'), { repetitions: 4 });
  const self = run(same);
  assert.deepEqual([self.retained, self.verdict], [['refund'], 'inconclusive']);
  const paid = names(same).filter(name => name.startsWith(`${same.experiment}.audit.`))
    .map(name => JSON.parse(Deno.readTextFileSync(`${same.store}/${name}`)).elapsedMs);
  assert.equal(paid.length, 16);
  assert.ok(paid.every(ms => ms >= 10), `Attempts paid ${paid}`);
  console.log('OK: frozen ranking, audit report, noise, retirement and missing gates');
} finally {
  for (const store of stores) Deno.removeSync(store, { recursive: true });
  Deno.removeSync(work, { recursive: true });
}
