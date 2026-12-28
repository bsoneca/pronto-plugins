import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { archive, decide, gate, liveWitness, startEditable } from './recursion.js';

// Every fixture here is synthetic. They check the gate and the decision rules,
// not that recursion helps.
const stores = [];
const sha = text => createHash('sha256').update(text).digest('hex');
const DIGEST = sha('x');
const REPORT = { experiment: 'trial', ranking: DIGEST, gained: ['refund'], lost: [], incomplete: [], rejected: [], retained: ['discount'],
  unstable: [], verdict: 'review', noiseMs: 0, order: [{ defect: 'discount', arm: 'baseline', repetition: 1 }],
  usage: { attempts: 1, tokens: 0, elapsedMs: 1, unknown: 0 } };
const CAP = { experiment: 'trial', attempts: 20, tokens: 1000, elapsedMs: 100000, approvedBy: 'maintainer' };
const write = (store, kind, value) => Deno.writeTextFileSync(`${store}/trial.${kind}`, typeof value === 'string' ? value : JSON.stringify(value),
  { mode: 0o600 });

// A store with a good useful change, report and cap, then the given changes.
function setup({ report = REPORT, useful = {}, cap = CAP, origin = 'live' } = {}) {
  const store = Deno.makeTempDirSync({ dir: '/private/tmp' });
  stores.push(store);
  const text = typeof report === 'string' ? report : JSON.stringify(report);
  if (report !== null) write(store, 'report', text);
  if (useful !== null) write(store, 'useful', { experiment: 'trial', improver: 'fixed', report: sha(text), origin, ...useful });
  if (cap !== null) write(store, 'cap', cap);
  return store;
}
const open = () => true;
const refused = (store, reason, witness = open) =>
  assert.throws(() => gate({ store, experiment: 'trial', witness }), new RegExp(`^Error: Recursion refused: ${reason}$`));

try {
  // Nothing today can prove a live origin, so a perfect record is still refused.
  const good = setup();
  assert.equal(liveWitness({ origin: 'live' }), false);
  refused(good, 'live', liveWitness);
  let started = 0;
  assert.throws(() => startEditable({ store: good, experiment: 'trial', run: () => started++ }), /Recursion refused: live/);
  assert.equal(started, 0);
  // The gate itself opens with a witness. startEditable takes none, even a true one.
  assert.throws(() => startEditable({ store: good, experiment: 'trial', witness: open, run: () => started++ }), /Recursion refused: live/);
  assert.equal(started, 0);
  assert.deepEqual(gate({ store: good, experiment: 'trial', witness: open }).cap.attempts, 20);

  // Each requirement missing alone, and a synthetic origin.
  refused(setup({ origin: 'synthetic' }), 'live');
  refused(setup({ useful: null }), 'useful');
  refused(setup({ report: null }), 'useful');
  refused(setup({ cap: null }), 'cap');
  refused(setup({ useful: null, cap: null }), 'useful, cap');
  // An origin that is absent or unknown, a wrong improver or experiment.
  for (const useful of [{ origin: undefined }, { origin: 'maybe' }, { origin: '' }, { origin: 'Live' }, { improver: 'editable' },
    { experiment: 'other' }, { report: sha('other') }, { report: 'x' }]) refused(setup({ useful }), 'useful');
  // A damaged record or report.
  for (const useful of ['', '{', 'null', '[]']) {
    const store = setup({ useful: null });
    write(store, 'useful', useful);
    refused(store, 'useful');
  }
  for (const cap of ['', '{', 'null', '[]']) {
    const store = setup({ cap: null });
    write(store, 'cap', cap);
    refused(store, 'cap');
  }
  refused(setup({ report: '{' }), 'useful');
  // The report must show a gain and no loss, incomplete pair or rejection.
  for (const change of [{ verdict: 'keep' }, { verdict: 'inconclusive' }, { gained: [] }, { lost: ['discount'] },
    { incomplete: ['refund'] }, { rejected: ['refund'] }]) refused(setup({ report: { ...REPORT, ...change } }), 'useful');
  // A verdict on review findings counts when it earned review. One failed condition makes the record invalid.
  const arms = { baseline: 1, candidate: 0 }, range = { low: -2, high: -1 };
  const holds = { fewerFindings: true, noAddedP1: true, noExtraFailures: true, noLostBugs: true };
  const findings = { experiment: 'trial', finalist: DIGEST, baseline: DIGEST, reviewer: DIGEST, verdict: 'review', conditions: holds,
    apps: { bonk: { changes: 2, ...arms } }, families: 2, difference: range, addedP1: [], failed: arms, lostBugs: [], fixes: arms, bugDifference: range,
    bugUses: 1, unrecorded: 0, failureMargin: 0, drop: 0.25, power: 0.8, fixRates: [1, 1], usage: REPORT.usage };
  assert.equal(gate({ store: setup({ report: findings }), experiment: 'trial', witness: open }).change.improver, 'fixed');
  refused(setup({ report: findings }), 'live', liveWitness);
  for (const change of [{ verdict: 'keep' }, { verdict: 'keep', conditions: { ...holds, noLostBugs: false } }, { conditions: { ...holds, noLostBugs: false } },
    { verdict: 'inconclusive' }, { conditions: undefined }, { conditions: { ...holds, noLostBugs: undefined } },
    { lostBugs: ['b'] }, { addedP1: ['a/b'] }, { difference: { low: -1, high: 0 } }, { experiment: 'other' }]) refused(setup({ report: { ...findings, ...change } }), 'useful');
  // A cap of zero, negative, not a number, not whole or unsigned.
  for (const change of [{ attempts: 0 }, { tokens: -1 }, { elapsedMs: '5' }, { attempts: NaN }, { tokens: 1.5 }, { elapsedMs: null },
    { attempts: Infinity }, { approvedBy: '' }, { approvedBy: ' \t' }, { experiment: 'other' }, { extra: 1 }]) refused(setup({ cap: { ...CAP, ...change } }), 'cap');
  const unsigned = { ...CAP };
  delete unsigned.approvedBy;
  refused(setup({ cap: unsigned }), 'cap');
  // The store must be private.
  const loose = setup();
  Deno.chmodSync(loose, 0o755);
  assert.throws(() => gate({ store: loose, experiment: 'trial', witness: open }), /Unsafe store/);
  Deno.chmodSync(loose, 0o700);
  assert.throws(() => gate({ store: loose, experiment: 'Bad Id', witness: open }), /Invalid experiment/);

  // The decision keeps the fixed process unless the editable one wins both comparisons.
  const ok = { independent: true, verdict: 'verified', elapsedMs: 10 };
  const bad = { independent: false, verdict: 'failed', elapsedMs: 10 };
  const arm = rewrite => ({ allowed: { attempts: 20, tokens: 1000, elapsedMs: 100000 }, outer: { attempts: 10, tokens: 400, elapsedMs: 4000 },
    inner: { attempts: 5, tokens: 300, elapsedMs: 3000 }, rewrite: { ...rewrite },
    charged: { attempts: 15 + rewrite.attempts, tokens: 700 + rewrite.tokens, elapsedMs: 7000 + rewrite.elapsedMs }, unknown: 0 });
  const none = { attempts: 0, tokens: 0, elapsedMs: 0 };
  const budgets = () => ({ fixed: arm(none), editable: arm({ attempts: 2, tokens: 100, elapsedMs: 500 }) });
  // The editable arm gains refund and keeps discount.
  const win = (seed, change = {}) => ({ seed, fixed: { discount: ok, refund: bad }, editable: { discount: ok, refund: ok }, minimumMs: 100, noiseMs: 0,
    budgets: budgets(), ...change });
  const input = (whole = {}, runs = [win('a'), win('b')]) => ({ whole: { ...win('w'), development: ['tax'], audit: ['discount', 'refund'], ...whole },
    start: { development: ['tax'], audit: ['discount', 'refund'], runs } });
  const won = decide(input());
  assert.deepEqual([won.verdict, won.reasons, won.synthetic], ['review', [], true]);
  // Each winning alone is not enough.
  const loses = { editable: { discount: bad, refund: bad } };
  assert.deepEqual(decide(input(loses)).reasons, ['whole:keep']);
  assert.deepEqual(decide(input({}, [win('a'), win('b', loses)])).reasons, ['start1:keep']);
  assert.deepEqual(decide(input({}, [win('a', loses), win('b', loses)])).reasons, ['start0:keep', 'start1:keep']);
  // A tie, a lost baseline fix a gain cannot offset, and missing or incomplete evidence.
  const tie = { editable: { discount: ok, refund: bad } };
  assert.deepEqual(decide(input(tie)).reasons, ['whole:inconclusive']);
  assert.deepEqual(decide(input({ editable: { discount: bad, refund: ok } })).reasons, ['whole:keep']);
  assert.deepEqual(decide(input({ editable: { discount: ok } })).reasons, ['whole:inconclusive']);
  assert.deepEqual(decide(input({ editable: { discount: ok, refund: { verdict: 'inconclusive' } } })).reasons, ['whole:inconclusive']);
  assert.deepEqual(decide(input({ fixed: { discount: ok } })).reasons, ['whole:inconclusive']);
  assert.deepEqual(decide(input({}, [win('a'), win('b', { editable: { discount: ok } })])).reasons, ['start1:inconclusive']);
  // Unequal budgets, inner or rewrite work left uncharged, unknown usage, an overrun, bad numbers.
  const edit = change => { const b = budgets(); change(b); return { budgets: b }; };
  const cases = {
    unequal: b => { b.editable.allowed.attempts = 21; },
    uncharged: b => { b.editable.charged.attempts -= b.editable.inner.attempts; },
    rewrite: b => { b.fixed.rewrite.tokens = 1; b.fixed.charged.tokens += 1; },
    over: b => { for (const arm of [b.fixed, b.editable]) arm.allowed.elapsedMs = 100; },
    incomplete: b => { b.editable.unknown = 1; },
  };
  for (const [reason, change] of Object.entries(cases)) {
    assert.deepEqual(decide(input(edit(change))).reasons, [`whole:${reason}`], reason);
    assert.deepEqual(decide(input({}, [win('a'), win('b', edit(change))])).reasons, [`start1:${reason}`], reason);
  }
  // The rewrite is charged: free rewriting is uncharged work.
  assert.deepEqual(decide(input(edit(b => { b.editable.charged = { ...b.fixed.charged }; }))).reasons, ['whole:uncharged']);
  for (const value of [-1, NaN, '5', null, 1.5, Infinity]) {
    assert.deepEqual(decide(input(edit(b => { b.editable.inner.tokens = value; }))).reasons, ['whole:incomplete'], String(value));
  }
  assert.deepEqual(decide(input({ budgets: undefined })).reasons, ['whole:incomplete']);
  assert.deepEqual(decide(input({ budgets: { fixed: arm(none) } })).reasons, ['whole:incomplete']);
  // Overlapping development and audit defects are refused.
  assert.deepEqual(decide({ ...input(), whole: { ...input().whole, development: ['discount'] } }).reasons, ['whole:overlap', 'overlap']);
  assert.deepEqual(decide({ ...input(), start: { ...input().start, audit: ['tax', 'refund'] } }).reasons.slice(0, 1), ['overlap']);
  // A defect learned on in one comparison is not audited in the other.
  const apart = { development: ['tax'], audit: ['discount', 'refund'] };
  const other = { development: ['rounding'], audit: ['fee', 'cap'] };
  const runsFor = ids => ['a', 'b'].map(seed => win(seed, { fixed: Object.fromEntries(ids.map((id, i) => [id, i === ids.length - 1 ? bad : ok])),
    editable: Object.fromEntries(ids.map(id => [id, ok])) }));
  const split = (whole, start) => decide({ whole: { ...input().whole, ...whole }, start: { ...start, runs: runsFor(start.audit) } }).reasons;
  assert.deepEqual(split(apart, other), []);
  assert.deepEqual(split({ ...apart }, { development: ['rounding'], audit: ['tax', 'cap'] }), ['overlap']);
  assert.deepEqual(split({ development: ['tax'], audit: ['discount'], fixed: { discount: bad }, editable: { discount: ok } },
    { development: ['discount'], audit: ['refund'] }), ['overlap']);
  assert.deepEqual(split({ development: ['tax'], audit: ['discount'], fixed: { discount: bad }, editable: { discount: ok } },
    { development: ['tax'], audit: ['refund'] }), []);
  assert.deepEqual(split({ development: 'tax' }, other), ['whole:overlap']);
  // The same start needs independent repetitions, all won.
  assert.deepEqual(decide(input({}, [win('a')])).reasons, ['start:runs']);
  assert.deepEqual(decide(input({}, [])).reasons, ['start:runs']);
  assert.deepEqual(decide(input({}, [win('a'), win('a')])).reasons, ['start:runs']);
  // Seeds are strings of the identifier form, never missing or alike once written out.
  for (const seeds of [[undefined, 'a'], [undefined, undefined], [1, '1'], [1, 2], ['a', null], [{ s: 1 }, { s: 1 }], ['A b', 'c'], ['', 'c']]) {
    assert.deepEqual(decide(input({}, seeds.map(seed => win(seed)))).reasons, ['start:runs'], JSON.stringify(seeds));
  }
  assert.deepEqual(decide(input({}, [win('a'), null])).reasons, ['start:runs']);
  assert.deepEqual(decide(input({}, [win('a'), 'b'])).reasons, ['start:runs']);
  assert.deepEqual(decide({ whole: input().whole }).reasons, ['start:runs']);
  assert.deepEqual(decide({ start: input().start }).verdict, 'keep');
  assert.deepEqual(decide({}).verdict, 'keep');
  // Only time can win between equal fix sets, and only beyond the declared minimum.
  const equalSets = (editableMs, minimumMs, noiseMs = 0) => decide(input({ minimumMs, noiseMs, fixed: { discount: ok, refund: ok },
    editable: { discount: { ...ok, elapsedMs: editableMs }, refund: { ...ok, elapsedMs: editableMs } } }, [win('a'), win('b')]));
  assert.deepEqual(equalSets(2, 5).reasons, []);
  assert.deepEqual(equalSets(8, 5).reasons, ['whole:inconclusive']);
  // Measured noise comes with a comparison, and a saving within it is no difference.
  assert.deepEqual(equalSets(9, 1).reasons, []);
  assert.deepEqual(equalSets(9, 1, 1).reasons, ['whole:inconclusive']);
  assert.deepEqual(equalSets(2, 5, 8).reasons, ['whole:inconclusive']);
  assert.deepEqual(equalSets(2, 5, 3).reasons, []);
  // An invalid minimum is never made valid by noise.
  for (const minimumMs of [0, -1, null, '1', undefined, NaN, Infinity]) {
    assert.deepEqual(equalSets(2, minimumMs, 1).reasons, ['whole:inconclusive'], String(minimumMs));
  }
  // A sparse run list skips no hole.
  const sparse = [win('a')];
  sparse.length = 2;
  assert.deepEqual(decide(input({}, sparse)).reasons, ['start:runs']);
  for (const noiseMs of [undefined, -1, NaN, '0', 1.5, null, Infinity]) {
    assert.deepEqual(decide(input({ noiseMs })).reasons, ['whole:incomplete'], String(noiseMs));
    assert.deepEqual(decide(input({}, [win('a'), win('b', { noiseMs })])).reasons, ['start1:incomplete'], String(noiseMs));
  }

  // Archives are isolated per arm and hold no audit data.
  const store = archive();
  const entry = (id, parent = null) => ({ id, parent, digest: sha(id), development: 0.5 });
  store.put('fixed', entry('root'));
  store.put('fixed', entry('child', 'root'));
  store.put('editable', entry('other'));
  assert.equal(store.get('fixed', 'child').parent, 'root');
  assert.throws(() => store.get('editable', 'child'), /Unknown entry/);
  assert.throws(() => store.get('fixed', 'other'), /Unknown entry/);
  assert.throws(() => store.put('editable', entry('x', 'root')), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', entry('root')), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { ...entry('leak'), audit: ['refund'] }), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { ...entry('leak'), report: 'x' }), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { id: 'bare', parent: null, digest: sha('bare') }), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { ...entry('nan'), development: NaN }), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { ...entry('n'), id: 5 }), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { ...entry('n'), digest: 5 }), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { ...entry('n'), digest: { toString: () => sha('n') } }), /Invalid archive entry/);
  assert.throws(() => store.put('fixed', { ...entry('n'), id: { toString: () => 'ok' } }), /Invalid archive entry/);
  assert.throws(() => store.put('both', entry('z')), /Unknown arm/);
  assert.throws(() => store.get('__proto__', 'x'), /Unknown arm/);
  store.get('fixed', 'child').parent = 'changed';
  assert.equal(store.get('fixed', 'child').parent, 'root');
  console.log('OK: recursion gate refuses without a live useful change and an approved cap; the decision keeps the fixed process unless both comparisons are won');
} finally {
  for (const store of stores) Deno.removeSync(store, { recursive: true });
}
