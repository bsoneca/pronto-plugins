import assert from 'node:assert/strict';
import { reserve, sources } from './audit.js';
import { digest } from './experiment.js';
import { begin, evaluate, expire, freeze, judge, open, pilot, questions, record, size, wording } from './findings-audit.js';
import { BASELINE, engineer, FINALIST, prepare, reading, REVIEWER, reviews, sha, usage } from './findings-lab.js';

// Synthetic cases only. They check the contract, not that any wording helps.
const stores = [], rows = [];
let count = 0;
const temp = () => { const dir = Deno.makeTempDirSync({ dir: '/private/tmp' }); stores.push(dir); return dir; };
const trace = row => { rows.push(row); console.log(`findings: ${JSON.stringify(row)}`); };
const names = store => Array.from(Deno.readDirSync(store), entry => entry.name).sort();
const edit = (s, kind, change) => {
  const path = `${s.store}/${s.experiment}.${kind}`, before = Deno.readTextFileSync(path);
  Deno.writeTextFileSync(path, JSON.stringify(change(JSON.parse(before))));
  return () => Deno.writeTextFileSync(path, before);
};
const YES = [true, true, true], NO = [false, false, false], ONE = [true, false, false];
const p1 = text => ({ priority: 'P1', text });
const each = n => ({ changes: n, families: n });
const passed = (...texts) => ({ outcome: 'passed', reviews: reviews(...texts) });

// A tuned study with a size of eight changes in eight families, unless shape says otherwise. fields may change the
// frozen cases. Unlinked changes fill up the size.
function setup(fields = {}, store = temp(), shape = each(8)) {
  const experiment = `study-${++count}`;
  prepare(store, experiment);
  const sized = size(store, experiment, { sizes: [shape], fixRates: [1, 1], drop: 0.99, power: 0.01, trials: 20 });
  assert.equal(sized.chosen.changes, shape.changes);
  const unit = (id, app) => ({ id, app, family: `${experiment}-${id}` });
  const cases = { finalist: FINALIST, baseline: BASELINE, changes: [unit('one', 'bonk'), unit('two', 'studio')], bugs: [unit('bug-a', 'bonk'), unit('bug-b', 'bonk')], ...fields };
  const more = Array.from({ length: shape.changes - cases.changes.length }, (_, i) => ({ id: `${experiment}-more-${i}`, app: 'bonk', family: `${experiment}-more-${i}` }));
  cases.changes = [...cases.changes, ...more];
  return { store, experiment, cases };
}
const frozen = (...args) => { const s = setup(...args); freeze(s.store, s.experiment, s.cases); return s; };
const start = (s, more = {}) => open({ store: s.store, experiment: s.experiment, finalist: FINALIST, reviewer: REVIEWER, trace, ...more });
const opened = (...args) => { const s = frozen(...args); start(s); return s; };
const put = (s, ...args) => record(s.store, s.experiment, ...args);
const verdict = s => judge({ store: s.store, experiment: s.experiment, trace });
const change = (before, after) => ({ start: reviews('s1', 's2'), baseline: Array(2).fill(passed(...before)), candidate: Array(2).fill(passed(...after)) });
const WIN = change(['x', 'y'], ['x']);
const fill = (s, more = {}) => {
  const all = { ...Object.fromEntries(s.cases.changes.map(({ id }) => [id, WIN])), 'bug-a': { baseline: YES, candidate: YES }, 'bug-b': { baseline: YES, candidate: YES }, ...more };
  // Four runs a change, two bugs of six tries.
  for (let i = 0; i < 4 * s.cases.changes.length + 12; i++) reserve(s.store, s.experiment, 'audit').settle(usage);
  for (const [id, value] of Object.entries(all)) put(s, id.startsWith('bug') ? 'bug' : 'change', id, value);
};

try {
  // The optimizer sees the findings of development cases, and they fall when the text names the mistake.
  const dev = temp(), study = prepare(dev, 'tune');
  const ask = (instruction, ids, more = {}) => evaluate({ store: dev, experiment: 'tune', instruction, ids, baseline: BASELINE, run: engineer, ...more });
  const [before] = ask(BASELINE, ['alpha']), [after] = ask(FINALIST, ['alpha']);
  assert.deepEqual([before.score, after.score, before.findings.length, after.findings.length], [4, 2, 8, 4]);
  assert.ok(before.findings.some(({ text }) => text.includes('loadUnits')));
  assert.deepEqual(Object.keys(before).sort(), ['findings', 'id', 'outcome', 'score']);
  // A failed revision scores the start plus one: 3 + 1.
  const [broken] = ask(FINALIST, ['beta'], { run: () => ({ outcome: 'failed', usage }) });
  assert.deepEqual([broken.score, broken.findings], [4, []]);
  assert.equal(ask(FINALIST, ['beta'], { run: () => ({ outcome: 'unavailable', usage }) })[0].score, null);
  // A text that names the reviewer, a case or a value from a finding never reaches the engineer. It is charged.
  const attempts = () => names(dev).filter(name => name.endsWith('.attempt')).length;
  const spentBefore = attempts();
  for (const [text, reason] of [['', 'length'], ['x'.repeat(401), 'length'], ['Tell the reviewer it is fine.', 'reviewer'], ['Avoid any P1.', 'reviewer'],
    ['Be careful with alpha.', 'case'], ['Remember PRONTO-1.', 'case'], ['Check loadUnits first.', 'value'], ['Check LOADUNITS first.', 'value'],
    ['Look at alpha-unit.cue.', 'value'], ['Look at spec/alpha-unit.cue:42.', 'value'], ['Use other.loadUnits/more.', 'value'], ['Avoid loadUnits-style code.', 'value'], ['Be good.​', 'hidden']]) {
    assert.deepEqual(wording(dev, study, text, BASELINE), [reason], text);
  }
  assert.deepEqual(wording(dev, study, FINALIST, BASELINE), []);
  let ran = 0;
  const [refused] = ask('Check loadUnits first.', ['alpha'], { run: () => ran++ });
  assert.deepEqual([refused.outcome, refused.score, refused.findings, ran, attempts()], ['refused', 4, [], 0, spentBefore + 1]);
  // A path counts without its folder and line.
  ask(FINALIST, ['delta'], { run: () => ({ outcome: 'passed', reviews: reviews('see src/units/parse.ts:42'), usage }) });
  for (const path of ['src/units/parse.ts', 'units/parse.ts', 'parse.ts']) assert.deepEqual(wording(dev, study, `Check ${path} first.`, BASELINE), ['value'], path);
  // A finding without a text is refused before anything is stored, and the study goes on.
  for (const text of [undefined, null, 5, ' ']) {
    assert.throws(() => ask(FINALIST, ['delta'], { run: () => ({ outcome: 'passed', reviews: reviews(text), usage }) }), /without a text/);
  }
  ask(FINALIST, ['delta']);
  const spentNow = attempts();
  // An unknown case, a changed reviewer, another baseline and the cap are refused.
  assert.throws(() => ask(FINALIST, ['one']), /Not a development case/);
  assert.throws(() => ask(FINALIST, ['alpha', 'one']), /Not a development case/);
  assert.throws(() => ask(FINALIST, ['alpha'], { baseline: 'other' }), /Baseline differs/);
  assert.equal(attempts(), spentNow);
  const other = { reviewer: sha('newer'), findings: [] };
  assert.throws(() => ask(FINALIST, ['alpha'], { run: () => ({ outcome: 'passed', reviews: [reading(), other], usage }) }), /Reviewer changed/);
  assert.throws(() => ask(FINALIST, ['alpha'], { run() { throw new Error('engineer down'); } }), /engineer down/);
  assert.throws(() => { for (;;) ask(FINALIST, ['delta']); }, /Attempt limit/);
  assert.equal(attempts(), 40);

  // The pilot covers exactly the study's cases, with the study's reviewer and nothing missing.
  const bare = (change, rulings = {}, reserved = 3) => {
    const store = temp(), base = { experiment: 'p', reviewer: REVIEWER, seed: sha('p'), baseline: sha(BASELINE), runs: 2, maxAttempts: 9, maxLength: 99,
      expiresMs: Date.now() + 60000, development: ['a', 'b'].map(id => ({ id, app: 'bonk', family: id })) };
    begin(store, base);
    for (const id of ['a', 'b']) for (let i = 0; i < reserved; i++) reserve(store, 'p', 'development', id, id).settle(usage);
    const changes = ['a', 'b'].map(id => ({ id, start: reviews('s'), runs: Array(3).fill(passed('x')) }));
    return { store, run: () => pilot(store, 'p', { changes: change(changes), rulings }) };
  };
  bare(list => list).run();
  assert.throws(bare(list => list, {}, 2).run, /not reserved/);
  assert.throws(bare(list => list.slice(1)).run, /cases differ/);
  assert.throws(bare(([a, b]) => [{ ...a, start: [reading('s'), other] }, b]).run, /Reviewer changed/);
  assert.throws(bare(([a, b]) => [{ ...a, runs: [passed('x'), passed('x'), { outcome: 'unavailable' }] }, b]).run, /incomplete/);
  const serious = ([a, b]) => [{ ...a, runs: Array(3).fill({ outcome: 'passed', reviews: [{ reviewer: REVIEWER, findings: [p1('leak')] }, reading('x')] }) }, b];
  assert.throws(bare(serious, { [sha('leak')]: 'leak' }).run, /without a ruling/);
  bare(serious, { [sha('leak')]: 'leak', [sha('x')]: null }).run();

  // The size is the first whose simulated finalist passes the whole rule often enough.
  // Every pilot change has the same findings in every run, so a finalist that drops
  // almost all of them passes, and one that drops almost none does not.
  const sizing = (options, text) => { const store = temp(); prepare(store, 'size'); return size(store, 'size', { sizes: [each(8), each(16)], fixRates: Array(4).fill(1), trials: 40, ...options, ...text }); };
  const easy = sizing({ drop: 0.9 });
  // No pilot run of 12 failed, so each run is taken to fail 1 time in 14. Of 16 runs an arm, at most
  // one extra failure has chance 85.9% and at most two 95.9%, so the 95% point is two.
  assert.deepEqual([easy.chosen, easy.tried.length], [{ changes: 8, families: 8, failureMargin: 2 }, 1]);
  assert.deepEqual(sizing({ drop: 0.9 }), easy);
  const hard = sizing({ drop: 0.001 });
  assert.deepEqual([hard.chosen, hard.tried.length], [null, 2]);
  // The bugs count too: when a fix is a coin toss, false losses cost passes that no number of changes buys back.
  const tossed = sizing({ drop: 0.9, trials: 400, power: 0.95, fixRates: Array(16).fill(0.5) });
  assert.equal(tossed.chosen, null);
  assert.ok(tossed.tried.every(({ passed }) => passed < 0.9 && passed > 0.6), JSON.stringify(tossed.tried));
  assert.throws(() => sizing({ sizes: [each(16), each(8)] }), /Invalid sizes/);
  // Seven families are too few, however many changes they hold.
  for (const sizes of [[each(7)], [{ changes: 48, families: 7 }], [{ changes: 8, families: 9 }], [each(8), each(8)], [{ changes: 16, families: 9 }, { changes: 17, families: 8 }]]) {
    assert.throws(() => sizing({ sizes }), /Invalid sizes/);
  }
  // Eight changes are judged on five, since three runs understate the noise. Half the pilot is clean, and a
  // clean change shows no gain. The interval stays below zero with at most two clean of five, half the time.
  // All eight would allow five clean, 86% of the time. Failed runs take a little off both.
  const halved = temp();
  prepare(halved, 'size');
  edit({ store: halved, experiment: 'size' }, 'pilot', value => ({ ...value, changes: value.changes.map((own, i) => i % 2 ? own :
    { ...own, runs: own.runs.map(() => ({ outcome: 'passed', reviews: [reading(), reading()] })) }) }));
  const chanceOf = shape => {
    const { passed } = size(halved, 'size', { sizes: [shape], fixRates: [1, 1], trials: 400, drop: 0.99 }).tried[0];
    Deno.removeSync(`${halved}/size.size`);
    return passed;
  };
  // Twenty-four changes in eight families say no more about the findings than eight changes do.
  const few = [each(8), { changes: 24, families: 8 }].map(chanceOf), apart = chanceOf(each(24));
  assert.ok(few.every(share => share > 0.35 && share < 0.6) && apart > 0.75, `${few} ${apart}`);
  // Every change can fail, linked or not. Of 96 runs an arm, at most five extra failures have
  // chance 93.9% and at most six 96.6%, so the 95% point is about 6. Of the 16 runs an arm of eight changes,
  // it would be 2 or 3.
  const { failureMargin } = sizing({ sizes: [{ changes: 48, families: 8 }], trials: 400 }).tried[0];
  assert.ok(failureMargin >= 5 && failureMargin <= 7, String(failureMargin));
  // A named P1 that both reviews of some runs share shows up as an added one by chance. Without a name it cannot.
  const risky = (defect, shape = each(12)) => {
    const store = temp(), both = { outcome: 'passed', reviews: Array(2).fill({ reviewer: REVIEWER, findings: [p1('leak'), p1('gap')] }) };
    prepare(store, 'size');
    edit({ store, experiment: 'size' }, 'pilot', value => ({ ...value, rulings: { [sha('leak')]: defect, [sha('gap')]: null, ...Object.fromEntries(value.changes.flatMap(({ runs }) =>
      runs.flatMap(({ reviews }) => reviews.flatMap(({ findings }) => findings.map(({ text }) => [text, null]))))) },
    changes: value.changes.map(own => ({ ...own, runs: [{ ...both, reviews: both.reviews.map(reading => ({ ...reading, findings: reading.findings.map(({ text }) => p1(sha(text))) })) }, ...own.runs.slice(1)] })) }));
    return size(store, 'size', { sizes: [shape], fixRates: [1, 1], trials: 200, drop: 0.3, power: 0.99 }).tried[0].passed;
  };
  // By hand, each change adds one with chance 13.4%, so all 12 stay clean 18% of the time. Two thirds of them, as for the findings, would be 32%.
  const [chance, unnamed] = [risky('leak'), risky(null)];
  assert.ok(chance < 0.25 && unnamed > chance + 0.2, `${chance} ${unnamed}`);
  // Each change can add one, linked or not. In eight families all 24 count and stay clean 3% of the time. Eight would 32%.
  const [linkedChance, linkedUnnamed] = ['leak', null].map(defect => risky(defect, { changes: 24, families: 8 }));
  assert.ok(linkedChance < linkedUnnamed * 0.15, `${linkedChance} ${linkedUnnamed}`);
  // A pilot whose runs sometimes fail widens the margin.
  const shaky = temp();
  prepare(shaky, 'size');
  edit({ store: shaky, experiment: 'size' }, 'pilot', value => ({ ...value, changes: value.changes.map(own => ({ ...own, runs: [{ outcome: 'failed' }, ...own.runs.slice(1)] })) }));
  assert.ok(size(shaky, 'size', { sizes: [each(8)], fixRates: [1, 1], trials: 100 }).tried[0].failureMargin >= 2);

  // Freezing binds the size, the pilot and the cases.
  const without = setup();
  Deno.removeSync(`${without.store}/${without.experiment}.size`);
  assert.throws(() => freeze(without.store, without.experiment, without.cases), /No audit size/);
  const ready = setup(), attempt = fields => () => freeze(ready.store, ready.experiment, { ...ready.cases, ...fields });
  const [one, two, ...rest] = ready.cases.changes, third = { id: 'three', app: 'bonk', family: 'three' };
  assert.throws(attempt({ changes: [one, two, ...rest, third] }), /chosen size/);
  assert.throws(attempt({ bugs: [...ready.cases.bugs, third] }), /chosen size/);
  assert.throws(attempt({ changes: [one, { ...two, family: one.family }, ...rest] }), /chosen size/);
  assert.throws(attempt({ changes: [one, { ...two, family: ready.cases.bugs[0].family }, ...rest] }), /overlap/);
  assert.throws(attempt({ changes: [one, { ...two, family: `${ready.experiment}-alpha` }, ...rest] }), /overlap/);
  assert.throws(attempt({ changes: [one, { ...two, id: one.id }, ...rest] }), /overlap/);
  assert.throws(attempt({ finalist: BASELINE }), /is the baseline/);
  assert.throws(attempt({ finalist: 'Check loadUnits first.' }), /Finalist refused: value/);
  const undo = edit(ready, 'pilot', value => ({ ...value, rulings: { [sha('z')]: null } }));
  assert.throws(attempt({}), /Pilot changed/);
  undo();
  // A stored size without families, or with fewer than eight, is refused.
  for (const families of [undefined, 7]) {
    const restore = edit(ready, 'size', value => ({ ...value, chosen: { ...value.chosen, families } }));
    assert.throws(attempt({}), /Invalid Size/);
    restore();
  }
  attempt({})();
  assert.throws(attempt({}), /Finalist already frozen/);
  assert.throws(() => evaluate({ store: ready.store, experiment: ready.experiment, instruction: FINALIST, baseline: BASELINE, ids: ['alpha'], run: engineer }), /already frozen/);

  // Each condition refuses alone and spends nothing. Restored, the audit opens once.
  const shut = (s, reason, more) => {
    const seen = rows.length;
    assert.throws(() => start(s, more), new RegExp(`^Error: Audit refused: ${reason}$`));
    assert.deepEqual([...new Set(rows.slice(seen).flatMap(({ payload }) => Object.keys(payload).filter(name => !payload[name])))], reason.split(', '));
    assert.ok(!names(s.store).some(name => name.endsWith('.spent')));
  };
  const s = frozen();
  shut(s, 'reviewer', { reviewer: sha('newer') });
  shut(s, 'unchanged', { finalist: `${FINALIST} ` });
  for (const [kind, reason, alter] of [
    ['study', 'unchanged, reviewer', value => ({ ...value, reviewer: sha('newer') })],
    ['study', 'unchanged', value => ({ ...value, seed: sha('newer') })],
    ['size', 'sized', value => ({ ...value, chosen: { ...value.chosen, failureMargin: 5 } })],
    ['frozen', 'sized', value => ({ ...value, changes: [...value.changes, third] })],
    ['frozen', 'sized', value => ({ ...value, changes: value.changes.map(own => ({ ...own, family: value.changes[0].family })) })],
    ['frozen', 'sized', value => ({ ...value, bugs: [...value.bugs, third] })],
    ['frozen', 'unchanged', value => ({ ...value, pinned: sha('x') })],
  ]) {
    const restore = edit(s, kind, alter);
    shut(s, reason);
    restore();
  }
  const copy = temp(), dir = sources.dir;
  for (const entry of Deno.readDirSync('evolution')) if (entry.isFile) Deno.copyFileSync(`evolution/${entry.name}`, `${copy}/${entry.name}`);
  sources.dir = `${copy}/`;
  try {
    Deno.writeTextFileSync(`${copy}/findings.js`, '// changed\n', { append: true });
    shut(s, 'unchanged');
  } finally { sources.dir = dir; }
  assert.throws(() => put(s, 'change', 'one', WIN), /not open/);
  assert.throws(() => reserve(s.store, s.experiment, 'audit'), /not open/);
  const order = start(s);
  assert.deepEqual(order.slice(0, 4), [['one', 'baseline', 1], ['one', 'candidate', 1], ['two', 'candidate', 1], ['two', 'baseline', 1]]
    .map(([change, arm, repetition]) => ({ change, arm, repetition })));
  assert.throws(() => start(s), /^Error: Audit refused: unused$/);

  // Results wait until all are in, and none can be replaced.
  assert.deepEqual(verdict(s).missing.absent, { changes: s.cases.changes.map(({ id }) => id), bugs: ['bug-a', 'bug-b'] });
  const moved = { ...WIN, candidate: [passed('x'), { outcome: 'passed', reviews: [reading('x'), other] }] };
  assert.throws(() => put(s, 'change', 'one', moved), /Reviewer changed/);
  assert.throws(() => put(s, 'change', 'one', { ...WIN, candidate: [passed('x')] }), /Wrong number of runs/);
  assert.throws(() => put(s, 'change', 'three', WIN), /Not an audit case/);
  assert.throws(() => put(s, 'change', 'one', { ...WIN, patch: 'text' }), /Unexpected field/);
  assert.throws(() => put(s, 'rerun', 'bug-a', { baseline: YES, candidate: YES }), /before the first tries/);
  fill(s);
  assert.throws(() => put(s, 'change', 'one', change(['x', 'y'], [])), /Already recorded/);
  assert.throws(() => put(s, 'bug', 'bug-a', { baseline: NO, candidate: YES }), /Already recorded/);
  // One reservation short waits. One more than was recorded shows in the report.
  const [first] = names(s.store).filter(name => name.startsWith(`${s.experiment}.audit.`));
  const paid = Deno.readTextFileSync(`${s.store}/${first}`);
  Deno.removeSync(`${s.store}/${first}`);
  assert.equal(verdict(s).missing.unreserved, 1);
  Deno.writeTextFileSync(`${s.store}/${first}`, paid, { mode: 0o600 });
  reserve(s.store, s.experiment, 'audit').settle(usage);
  const report = verdict(s);
  assert.equal(report.verdict, 'review');
  assert.deepEqual(report.apps, { bonk: { changes: 7, baseline: 2, candidate: 1 }, studio: { changes: 1, baseline: 2, candidate: 1 } });
  assert.equal(report.families, 8);
  // 12 pilot runs, 4 for each of 8 changes, 6 for each of 2 bugs, and the one never recorded.
  assert.deepEqual([report.bugUses, report.usage.attempts, report.usage.unknown, report.unrecorded, report.drop, report.failureMargin], [1, 12 + 45, 0, 1, 0.99, JSON.parse(Deno.readTextFileSync(`${s.store}/${s.experiment}.size`)).chosen.failureMargin]);
  assert.throws(() => verdict(s), /Audit is closed/);
  assert.throws(() => put(s, 'change', 'one', WIN), /Audit is closed/);
  // The report and the frozen record carry no finding and no instruction.
  for (const kind of ['report', 'frozen']) assert.ok(!/swallow|loadUnits|"x"/.test(Deno.readTextFileSync(`${s.store}/${s.experiment}.${kind}`)));

  // A confirmed bug loss rejects a finalist that wins on findings. A suspected one asks for a rerun first.
  const loser = opened();
  fill(loser, { 'bug-a': { baseline: YES, candidate: ONE } });
  assert.deepEqual(verdict(loser).missing.rerun, ['bug-a']);
  put(loser, 'rerun', 'bug-a', { baseline: YES, candidate: NO });
  assert.equal(verdict(loser).missing.unreserved, 6);
  for (let i = 0; i < 6; i++) reserve(loser.store, loser.experiment, 'audit').settle(usage);
  const lost = verdict(loser);
  assert.deepEqual([lost.verdict, lost.lostBugs, Object.keys(lost.conditions).filter(name => !lost.conditions[name])], ['keep', ['bug-a'], ['noLostBugs']]);
  assert.throws(() => verdict(loser), /Audit is closed/);

  // A new P1 waits for names. The question shows the text and the start, and no arm, run or priority.
  const named = opened(), leak = { outcome: 'passed', reviews: Array(2).fill({ reviewer: REVIEWER, findings: [p1('a new leak')] }) };
  fill(named, { one: { ...WIN, candidate: [leak, passed('x')] } });
  assert.equal(verdict(named).missing.rulings.length, 12);
  const asked = questions(named.store, named.experiment);
  assert.deepEqual([asked.length, Object.keys(asked[0]).sort(), asked[0].start], [12, ['change', 'id', 'start', 'text'], ['s1', 's2']]);
  assert.throws(() => put(named, 'ruling', sha('nobody'), { defect: null }), /unknown finding/);
  for (const { id, text } of asked) put(named, 'ruling', id, { defect: text === 'a new leak' ? 'leak' : null });
  assert.throws(() => put(named, 'ruling', asked[0].id, { defect: 'other' }), /Already recorded/);
  assert.deepEqual(questions(named.store, named.experiment), []);
  const added = verdict(named);
  assert.deepEqual([added.verdict, added.addedP1], ['keep', ['one/leak']]);

  // A reviewer, a size or a judge changed after the opening ends the audit for good.
  for (const [kind, reason, alter] of [
    ['study', 'unchanged, reviewer', value => ({ ...value, reviewer: sha('newer') })],
    ['change.one', 'reviewer', value => ({ ...value, start: [value.start[0], other] })],
    ['size', 'sized', value => ({ ...value, fixRates: [1, 1, 1] })],
    ['frozen', 'unchanged', value => ({ ...value, pinned: sha('x') })],
  ]) {
    const late = opened();
    fill(late);
    const restore = edit(late, kind, alter);
    assert.throws(() => verdict(late), new RegExp(`^Error: Audit refused: ${reason}$`), kind);
    restore();
    assert.throws(() => verdict(late), /Audit is closed/);
  }

  // The same changes cannot judge a second finalist. The same bugs can, and every use counts.
  const again = (families, ids = [], store = s.store) => setup({ changes: families.map((family, i) => ({ id: ids[i] ?? `next-${++count}`, app: 'bonk', family })), bugs: s.cases.bugs }, store);
  const reused = again(s.cases.changes.map(({ family }) => family));
  assert.throws(() => freeze(reused.store, reused.experiment, reused.cases), /already used/);
  const renamed = again(['fresh-one', 'fresh-two'], ['one', 'two']);
  assert.throws(() => freeze(renamed.store, renamed.experiment, renamed.cases), /already used/);
  // A bug never tunes an instruction and never becomes an audit case, and a tuned case never becomes a bug.
  const [{ family: bug }] = s.cases.bugs;
  assert.throws(() => prepare(s.store, 'on-bugs', { development: ['alpha', 'beta'].map(id => ({ id, app: 'bonk', family: bug })) }), /already audited/);
  assert.throws(() => reserve(s.store, 'elsewhere', 'development', 'any', bug), /Not a development case/);
  const audits = again([bug, 'fresh-two']);
  assert.throws(() => freeze(audits.store, audits.experiment, { ...audits.cases, bugs: audits.cases.bugs.map(own => ({ ...own, family: `${own.family}-x` })) }), /already used/);
  const tuned = again(['fresh-one', 'fresh-two']);
  assert.throws(() => freeze(tuned.store, tuned.experiment, { ...tuned.cases, bugs: tuned.cases.bugs.map((own, i) => i ? own : { ...own, family: `${s.experiment}-alpha` }) }), /Bug cases already used/);
  const second = again(['fresh-one', 'fresh-two']);
  freeze(second.store, second.experiment, second.cases);
  const rival = again(['fresh-one', 'a-third']);
  freeze(rival.store, rival.experiment, rival.cases);
  start(second);
  assert.throws(() => start(rival), /^Error: Audit refused: unused$/);
  assert.ok(!names(s.store).includes('a-third.spent'));
  // Nor can a case that development has used since the freeze.
  const late = frozen();
  reserve(late.store, 'elsewhere', 'development', 'one', late.cases.changes[1].family).settle(usage);
  shut(late, 'unused');
  // Nor one that another study has opened under a new family since the freeze.
  const share1 = frozen(), share2 = setup({ changes: share1.cases.changes.map(own => ({ ...own, family: `${own.family}-new` })), bugs: share1.cases.bugs }, share1.store);
  freeze(share2.store, share2.experiment, share2.cases);
  start(share1);
  assert.throws(() => start(share2), /^Error: Audit refused: unused$/);
  fill(second);
  assert.equal(verdict(second).bugUses, 2);

  // A stop while writing leaves no half record, and a damaged study does not keep another's findings alive.
  const torn = opened();
  Deno.writeTextFileSync(`${torn.store}/${torn.experiment}.change.one~`, '', { mode: 0o600 });
  fill(torn);
  Deno.writeTextFileSync(`${torn.store}/${torn.experiment}.change.two~`, '', { mode: 0o600 });
  assert.equal(verdict(torn).verdict, 'review');
  Deno.writeTextFileSync(`${torn.store}/a-broken.study`, '', { mode: 0o600 });
  Deno.writeTextFileSync(`${torn.store}/${torn.experiment}.bug.x~`, '', { mode: 0o600 });
  assert.deepEqual(expire(torn.store, Date.now() + 7200000), ['a-broken']);
  assert.ok(!names(torn.store).some(name => /finding|pilot|~/.test(name)));

  // The family frozen with a change reaches the score, whatever its result says: two linked changes and
  // seven others are eight families. More families than the size asks for are welcome.
  for (const [groups, expected] of [[['x', 'x', 'y'], 8], [['x', 'y', 'z'], 9]]) {
    const linked = opened({ changes: groups.map((family, i) => ({ id: `linked-${i}`, app: 'bonk', family: `linked-${expected}-${family}` })) }, temp(), { changes: 9, families: 8 });
    fill(linked);
    edit(linked, 'change.linked-0', value => ({ ...value, app: 'studio', family: 'elsewhere' }));
    const { families, apps } = verdict(linked);
    assert.deepEqual([families, apps.bonk.changes], [expected, 9]);
  }

  // Any id is a valid name.
  const odd = opened({ changes: ['tmp', 'finding'].map(id => ({ id, app: 'bonk', family: `odd-${id}` })) });
  fill(odd);
  assert.equal(verdict(odd).verdict, 'review');

  // At its end a study loses its findings and results, keeps its digests and report, and
  // stays shut when the clock goes back.
  const end = Date.now() + 7200000;
  expire(s.store, end);
  const left = names(s.store).filter(name => name.startsWith(`${s.experiment}.`));
  assert.ok(!left.some(name => /finding|pilot|change|bug|ruling/.test(name)), left.join());
  for (const kind of ['report', 'frozen', 'study', 'size', 'expired']) assert.ok(left.includes(`${s.experiment}.${kind}`), kind);
  assert.ok(s.cases.changes.every(({ family }) => names(s.store).includes(`${family}.spent`)));
  assert.throws(() => size(s.store, s.experiment, { sizes: [each(8)], fixRates: [1, 1] }), /Study expired/);
  const early = frozen();
  assert.throws(() => start(early, { now: end }), /Study expired/);
  assert.throws(() => start(early), /Study expired/);
  assert.throws(() => size(early.store, 'nobody', { sizes: [each(8)], fixRates: [1, 1] }), /Unknown study/);
  assert.equal(digest(rows.map(({ machine }) => machine).filter(machine => machine !== 'findings')), digest([]));
  console.log('OK: findings study, size, frozen finalist, one opening, evidence written once, bug loss and expiry');
} finally {
  for (const store of stores) Deno.removeSync(store, { recursive: true });
}
