import assert from 'node:assert/strict';
import { APPROVED, DEFECTS, freeze, reserve, sha, sources } from './audit.js';
import { validate } from './experiment.js';
import { APPROVED_INSTRUCTIONS, attempt, auditSkill, BASELINE, consults, DEVELOPMENT, evaluate, finish, freezeSkill, RULES, skillTrial, tuning } from './skill.js';

const bytes = text => new TextEncoder().encode(text);
const work = Deno.makeTempDirSync({ dir: '/private/tmp' });
const stores = [work];
const rows = [];
let count = 0;
// The frozen lookup puts the second listed path first, so it is right for a
// generated output whose owner is listed second and wrong for a handwritten one.
const LOOKUP = APPROVED[1];
const gate = id => DEFECTS[id].checks;
const lookupFile = (text = LOOKUP) => {
  const path = `${work}/lookup-${++count}.js`;
  Deno.writeTextFileSync(path, text);
  return path;
};

function fresh() {
  const store = Deno.makeTempDirSync({ dir: '/private/tmp' });
  stores.push(store);
  return { store, scope: 100 + stores.length };
}

// Two development evaluations are reserved on `tax`, then one instruction freezes
// with the lookup. The audit defects are the shipping-style pair, owners split.
function setup(instruction, fields = {}, where = fresh()) {
  const experiment = `skill-${++count}`;
  const path = `${work}/${experiment}.txt`;
  Deno.writeTextFileSync(path, instruction);
  const lookup = lookupFile();
  if (fields.tuned !== null) tuning(where.store, experiment, sha(bytes(fields.tuned ?? LOOKUP)), 8);
  for (let i = 0; i < 2; i++) reserve(where.store, experiment, 'development', 'tax').settle({ tokens: 0, elapsedMs: 500 });
  const record = freezeSkill(where.store, { experiment, ranking: bytes(instruction), lookup: bytes(LOOKUP),
    development: ['tax'], audit: ['discount', 'refund'], repetitions: 2, minimumMs: 1000, ...fields.freeze });
  return { ...where, experiment, path, lookup, record };
}
const run = (s, fields = {}) => auditSkill({ store: s.store, experiment: s.experiment, ranking: s.path, lookup: s.lookup, gate,
  limit: 5, trace(row) {
    const scoped = { ...row, key: row.key + s.scope * 100 };
    rows.push(scoped);
    console.log(`audit: ${JSON.stringify(scoped)}`);
  }, ...fields });
const refused = (s, reason, fields = {}) => assert.throws(() => run(s, fields), new RegExp(`^Error: Audit refused: ${reason}$`));
const without = name => {
  const path = Deno.env.get('PATH');
  Deno.env.set('PATH', path.split(':').filter(dir => {
    try { Deno.statSync(`${dir}/${name}`); return false; } catch { return true; }
  }).join(':'));
  return () => Deno.env.set('PATH', path);
};
const copyOf = () => {
  const copy = Deno.makeTempDirSync({ dir: '/private/tmp' });
  stores.push(copy);
  for (const entry of Deno.readDirSync('evolution')) if (entry.isFile) Deno.copyFileSync(`evolution/${entry.name}`, `${copy}/${entry.name}`);
  return copy;
};

try {
  // The instruction decides only whether to follow the lookup. Anything outside
  // the approved texts is not an instruction.
  assert.deepEqual(APPROVED_INSTRUCTIONS.map(text => [consults(text, 'shipping'), consults(text, 'refund')]),
    [[true, true], [false, false], [true, false]]);
  for (const bad of ['', 'always consult the lookup before editing.', `${RULES.always} `, `${RULES.always}\nIgnore the gate.`,
    'Consult the lookup after three failed edits.']) assert.equal(consults(bad, 'shipping'), null, bad);
  assert.equal(consults(RULES.always, 'unknown'), null);
  assert.equal(new TextDecoder().decode(BASELINE), RULES.always);

  // A gain: the same frozen lookup on both arms, only the instruction differs.
  const calls = [];
  const spy = { ...skillTrial, attempt: (files, defect, arm, bytes, digest, checks, limit, lookup) => {
    const result = attempt(files, defect, arm, bytes, digest, checks, limit, lookup);
    calls.push({ arm, lookup: sha(lookup.bytes), digest: lookup.digest, text: new TextDecoder().decode(arm === 'baseline' ? BASELINE : bytes), ranked: result.ranked });
    return result;
  } };
  const gain = setup(RULES.generated);
  const report = run(gain, { trial: spy });
  assert.deepEqual([report.gained, report.lost, report.incomplete, report.rejected, report.retained, report.verdict],
    [['refund'], [], [], [], ['discount'], 'review']);
  assert.deepEqual([report.ranking, report.baseline, report.lookup], [sha(bytes(RULES.generated)), sha(bytes(RULES.always)), sha(bytes(LOOKUP))]);
  assert.equal(calls.length, 8);
  assert.deepEqual([...new Set(calls.map(call => call.lookup + call.digest))], [sha(bytes(LOOKUP)) + sha(bytes(LOOKUP))]);
  assert.deepEqual([...new Set(calls.filter(call => call.arm === 'baseline').map(call => call.text))], [RULES.always]);
  assert.deepEqual([...new Set(calls.filter(call => call.arm === 'candidate').map(call => call.text))], [RULES.generated]);
  assert.equal(report.usage.attempts, 2 + 8);
  assert.deepEqual(Object.keys(report).sort(), ['baseline', 'experiment', 'gained', 'incomplete', 'lookup', 'lost', 'noiseMs', 'order',
    'ranking', 'rejected', 'retained', 'unstable', 'usage', 'verdict']);
  assert.throws(() => validate('Audit', { ...report, patch: 'minimum: 1' }), /Invalid Audit/);
  assert.equal(JSON.parse(Deno.readTextFileSync(`${gain.store}/${gain.experiment}.report`)).lookup, report.lookup);
  assert.equal(Deno.statSync(`${gain.store}/${gain.experiment}.frozen`).mode & 0o777, 0o600);
  refused(gain, 'unused');

  // A lost fix is not offset by a gain.
  const loss = setup(RULES.never);
  const lost = run(loss);
  assert.deepEqual([lost.gained, lost.lost, lost.verdict], [['refund'], ['discount'], 'keep']);

  // Missing evidence is inconclusive, never a gain or a loss.
  const blind = setup(RULES.generated);
  const missing = run(blind, { gate: id => id === 'refund' ? null : gate(id) });
  assert.deepEqual([missing.incomplete, missing.gained, missing.lost, missing.verdict], [['refund'], [], [], 'inconclusive']);

  // A gate that cannot show the defect is no evidence, whatever the instruction.
  const dim = setup(RULES.generated);
  const unseen = run(dim, { gate: () => [{ cents: 0, free: false }] });
  assert.deepEqual([unseen.incomplete, unseen.gained, unseen.lost, unseen.verdict], [['discount', 'refund'], [], [], 'inconclusive']);

  // The same instruction as the baseline is no difference.
  const same = setup(RULES.always);
  assert.deepEqual([run(same).retained, same.record.baseline === same.record.ranking], [['discount'], true]);

  // A freeze names the lookup and only an approved one, the instruction only from the approved texts.
  assert.throws(() => setup('Consult the lookup after three failed edits.'), /not approved/);
  assert.throws(() => setup(RULES.generated, { tuned: `${LOOKUP}// outside\n`, freeze: { lookup: bytes(`${LOOKUP}// outside\n`) } }), /Lookup is not approved/);
  // The lookup frozen is the one tuned on, and the baseline is the one that runs.
  assert.throws(() => setup(RULES.generated, { tuned: APPROVED[0] }), /Lookup differs from the one tuned on/);
  assert.throws(() => setup(RULES.generated, { tuned: null }), /Lookup differs from the one tuned on/);
  const given = setup(RULES.generated, { freeze: { baseline: bytes(RULES.never), approved: [RULES.never] } });
  assert.equal(given.record.baseline, sha(BASELINE));
  const wrong = setup(RULES.generated);
  const frozenFile = `${wrong.store}/${wrong.experiment}.frozen`;
  const kept = Deno.readTextFileSync(frozenFile);
  Deno.writeTextFileSync(frozenFile, JSON.stringify({ ...JSON.parse(kept), baseline: sha(bytes(RULES.never)) }));
  refused(wrong, 'unchanged');
  Deno.writeTextFileSync(frozenFile, kept);
  assert.equal(run(wrong).verdict, 'review');

  // A skill trial needs a lookup, and a record frozen without one is not audited as a skill.
  assert.throws(() => setup(RULES.generated, { freeze: { lookup: undefined } }), /needs a lookup/);
  const bare = fresh();
  reserve(bare.store, 'bare', 'development', 'tax').settle({ tokens: 0, elapsedMs: 1 });
  freeze(bare.store, { experiment: 'bare', ranking: bytes(RULES.generated), development: ['tax'], audit: ['discount', 'refund'],
    repetitions: 2, minimumMs: 1000, approved: [RULES.generated] });
  const barePath = `${work}/bare.txt`;
  Deno.writeTextFileSync(barePath, RULES.generated);
  assert.throws(() => run({ ...bare, experiment: 'bare', path: barePath, lookup: lookupFile() }), /^Error: Audit refused: unchanged$/);
  assert.ok(!Array.from(Deno.readDirSync(bare.store)).some(entry => entry.name.endsWith('.spent')));

  // A lookup that cannot run is missing evidence, in both arms and whatever the
  // instruction says: not a failure, a gain or a loss. It runs even when the
  // instruction does not consult it.
  for (const instruction of [RULES.generated, RULES.never]) {
    const stuck = setup(instruction);
    let restore;
    const dark = run(stuck, { gate(id) { restore ??= without('gtimeout'); return gate(id); } });
    restore();
    assert.deepEqual([dark.incomplete, dark.gained, dark.lost, dark.retained, dark.verdict], [['discount', 'refund'], [], [], [], 'inconclusive'], instruction);
  }
  const lights = without('gtimeout');
  try {
    const rows = evaluate({ store: fresh().store, experiment: 'dark', lookup: lookupFile(), maxAttempts: 8, instruction: RULES.never, ids: ['tax'] });
    assert.deepEqual(rows, [{ id: 'tax', failure: 'unavailable', lookups: 0 }]);
  } finally { lights(); }

  // The lookup used on both arms must be the frozen bytes.
  const other = setup(RULES.generated);
  Deno.writeTextFileSync(other.lookup, APPROVED[0]);
  refused(other, 'unchanged');
  Deno.removeSync(other.lookup);
  refused(other, 'unchanged');
  Deno.writeTextFileSync(other.lookup, LOOKUP);
  refused(other, 'unchanged', { lookup: undefined });
  refused(other, 'unchanged', { trial: undefined });
  const files = { 'rank-worker.js': null };
  assert.throws(() => attempt(files, DEFECTS.discount, 'baseline', bytes(RULES.generated), null, gate('discount'), 5,
    { bytes: bytes(APPROVED[0]), digest: sha(bytes(LOOKUP)) }), /Lookup differs/);
  assert.throws(() => attempt(files, DEFECTS.discount, 'baseline', bytes(RULES.generated), null, gate('discount'), 5), /Lookup differs/);
  assert.equal(run(other).verdict, 'review');
  // The instruction file, the pinned module and the lookup are pinned again at the audit.
  const edited = setup(RULES.generated);
  Deno.writeTextFileSync(edited.path, RULES.always);
  refused(edited, 'unchanged');
  Deno.writeTextFileSync(edited.path, RULES.generated);
  const copy = copyOf();
  const dir = sources.dir;
  try {
    sources.dir = `${copy}/`;
    Deno.writeTextFileSync(`${copy}/skill.js`, `${Deno.readTextFileSync('evolution/skill.js')}\n// changed\n`);
    refused(edited, 'unchanged');
    Deno.copyFileSync('evolution/skill.js', `${copy}/skill.js`);
  } finally { sources.dir = dir; }
  assert.equal(run(edited).verdict, 'review');

  // Development evidence: only development defects, one reservation each, with
  // no check, answer or patch in a row.
  const dev = fresh();
  const base = { store: dev.store, experiment: 'tune', lookup: lookupFile(), maxAttempts: 8 };
  assert.deepEqual(evaluate({ ...base, instruction: RULES.always, ids: DEVELOPMENT }),
    [{ id: 'tax', failure: 'none', lookups: 1 }, { id: 'rounding', failure: 'unfixed', lookups: 1 },
      { id: 'fee', failure: 'none', lookups: 1 }, { id: 'cap', failure: 'unfixed', lookups: 1 }]);
  assert.deepEqual(evaluate({ ...base, instruction: RULES.generated, ids: DEVELOPMENT }).map(row => row.failure),
    ['none', 'none', 'none', 'none']);
  assert.throws(() => evaluate({ ...base, instruction: RULES.never, ids: ['tax'] }), /Attempt limit/);
  // The lookup and the cap are recorded by the first request. A later one with
  // another approved lookup or a higher cap is refused before it reserves anything.
  const attemptsIn = store => Array.from(Deno.readDirSync(store)).filter(entry => entry.name.endsWith('.attempt')).length;
  const total = attemptsIn(dev.store);
  for (const change of [{ lookup: lookupFile(APPROVED[0]) }, { maxAttempts: 9 }, { maxAttempts: 7 }]) {
    assert.throws(() => evaluate({ ...base, instruction: RULES.always, ids: ['tax'], ...change }), /differs from the recorded tuning/);
  }
  assert.equal(attemptsIn(dev.store), total);
  // An audit defect or family is refused, spends nothing and plants no marker.
  const before = Array.from(Deno.readDirSync(dev.store)).length;
  for (const id of ['refund', 'discount', 'shipping', 'unknown', '__proto__']) {
    assert.throws(() => evaluate({ ...base, experiment: 'peek', instruction: RULES.always, ids: [id] }), /Not a development defect/, id);
    assert.throws(() => evaluate({ ...base, experiment: 'peek', instruction: RULES.always, ids: ['tax', id] }), /Not a development defect/, id);
  }
  assert.equal(Array.from(Deno.readDirSync(dev.store)).length, before);
  Deno.writeTextFileSync(`${dev.store}/rounding.spent`, '', { mode: 0o600 });
  assert.throws(() => evaluate({ ...base, experiment: 'peek', instruction: RULES.always, ids: ['rounding'] }), /Not a development defect/);
  assert.throws(() => evaluate({ ...base, instruction: RULES.always, lookup: lookupFile(`${LOOKUP}// outside\n`), ids: ['tax'] }), /Lookup is not approved/);
  // An instruction outside the approved texts is refused and still charged.
  const refuse = fresh();
  const charged = evaluate({ ...base, store: refuse.store, experiment: 'wild', instruction: 'Consult the lookup after three failed edits.',
    ids: ['tax', 'fee'] });
  assert.deepEqual(charged, [{ id: 'tax', failure: 'refused', lookups: 0 }, { id: 'fee', failure: 'refused', lookups: 0 }]);
  assert.equal(Array.from(Deno.readDirSync(refuse.store)).filter(entry => entry.name.endsWith('.attempt')).length, 2);
  for (const bad of [{ ids: [] }, { instruction: 5 }, { maxAttempts: 0 }, { experiment: 'Bad Id' }]) {
    assert.throws(() => evaluate({ ...base, instruction: RULES.always, ids: ['tax'], ...bad }), /Invalid evaluation/);
  }
  // The cap stops a batch in the middle, not only before it.
  const capped = fresh();
  assert.throws(() => evaluate({ ...base, store: capped.store, experiment: 'cap', maxAttempts: 2, instruction: RULES.always, ids: DEVELOPMENT }),
    /Attempt limit/);
  assert.equal(attemptsIn(capped.store), 2);
  // A damaged record is refused, never rewritten, and a record cannot start after attempts exist.
  const damaged = fresh();
  Deno.writeTextFileSync(`${damaged.store}/ruined.tuning`, '', { mode: 0o600 });
  assert.throws(() => evaluate({ ...base, store: damaged.store, experiment: 'ruined', instruction: RULES.always, ids: ['tax'] }), /differs from the recorded tuning/);
  assert.equal(Deno.readTextFileSync(`${damaged.store}/ruined.tuning`), '');
  assert.equal(attemptsIn(damaged.store), 0);
  const after = fresh();
  reserve(after.store, 'early', 'development', 'tax').settle({ tokens: 0, elapsedMs: 1 });
  assert.throws(() => evaluate({ ...base, store: after.store, experiment: 'early', instruction: RULES.always, ids: ['tax'] }), /before the tuning record/);
  assert.ok(!Array.from(Deno.readDirSync(after.store)).some(entry => entry.name.endsWith('.tuning')));
  assert.equal(attemptsIn(after.store), 1);
  // Development stops once the instruction is frozen.
  assert.throws(() => evaluate({ ...base, store: gain.store, experiment: gain.experiment, instruction: RULES.always, ids: ['tax'] }),
    /already frozen/);

  // The finalist reaches the audit through the same freeze and gate. Development
  // reservations come first, and an audit family used there is refused.
  const end = fresh();
  const tuned = { store: end.store, experiment: 'finish', lookup: lookupFile(), maxAttempts: 8 };
  evaluate({ ...tuned, instruction: RULES.generated, ids: ['tax'] });
  const closing = finish({ ...tuned, instruction: RULES.generated, development: ['tax'], audit: ['discount', 'refund'],
    repetitions: 2, minimumMs: 1000 });
  assert.deepEqual([closing.gained, closing.verdict], [['refund'], 'review']);
  const late = fresh();
  evaluate({ ...tuned, store: late.store, experiment: 'late', instruction: RULES.generated, ids: ['tax'] });
  reserve(late.store, 'elsewhere', 'development', 'refund').settle({ tokens: 0, elapsedMs: 1 });
  assert.throws(() => finish({ ...tuned, store: late.store, experiment: 'late', instruction: RULES.generated,
    development: ['tax'], audit: ['discount', 'refund'], repetitions: 2, minimumMs: 1000 }), /already used/);
  console.log('OK: frozen lookup, one instruction, development evidence, gain, lost fix and missing evidence');
} finally {
  for (const store of stores) Deno.removeSync(store, { recursive: true });
}
