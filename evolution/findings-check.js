import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { decide, interval, suspects } from './findings.js';

// Synthetic records only. They check the pass rule, not that any wording helps.
const sha = text => createHash('sha256').update(text).digest('hex');
const REVIEWER = sha('reviewer'), SEED = sha('seed');
const reading = (...findings) => ({ reviewer: REVIEWER, findings: findings.map(priority => ({ priority, text: sha(priority) })) });
const p2 = n => reading(...Array(n).fill('P2'));
const pair = (a, b = a) => [p2(a), p2(b)];
const passed = (...reviews) => ({ outcome: 'passed', reviews });
const FAILED = { outcome: 'failed' }, GONE = { outcome: 'unavailable' };
const change = (id, before, after, more = {}) => ({ id, app: 'bonk', family: id, start: pair(4),
  baseline: Array(2).fill(passed(...pair(before))), candidate: Array(2).fill(passed(...pair(after))), ...more });
const YES = [true, true, true], NO = [false, false, false], ONE = [true, false, false], TWO = [true, true, false];
const bug = (id, baseline = YES, candidate = YES, rerun) => ({ id, baseline, candidate, ...(rerun && { rerun }) });
const record = (changes, more = {}) => ({ experiment: 'trial', reviewer: REVIEWER, seed: SEED, runs: 2, failureMargin: 0,
  planned: { changes: changes.length, bugs: (more.bugs ?? [0, 0]).length },
  changes, bugs: [bug('one'), bug('two')], rulings: {}, ...more });
const WIN = [change('a', 3, 1), change('b', 3, 2), change('c', 2, 1)];
const verdict = (changes, more) => decide(record(changes, more));
const only = (report, name) => {
  assert.equal(report.verdict, 'keep');
  assert.deepEqual(Object.entries(report.conditions).filter(([, ok]) => !ok).map(([key]) => key), [name]);
};

// Three values have 27 equally likely resamples. The mean of -6, -3 and 0 is -6
// in 1 of them and at most -5 in 4, so the 5% point is -5 and the 95% point -1.
assert.deepEqual(interval([-6, -3, 0], SEED), { low: -5, high: -1 });
assert.deepEqual(interval([-6, -3, 0], sha('other')), { low: -5, high: -1 });
assert.deepEqual(interval([-4, 1], SEED), { low: -4, high: 1 });
// Both ends cut the same share, and the seed picks the resamples.
const many = Array.from({ length: 40 }, (_, i) => i * i), wide = interval(many, SEED);
assert.deepEqual(interval(many.map(value => -value), SEED), { low: -wide.high, high: -wide.low });
assert.notDeepEqual(interval(many, sha('other')), wide);

// Means are per change: -2, -1 and -1, whatever order they arrive in. All three
// resamples are -2 in 1 of 27, so the 5% point is the next mean, -5/3.
const win = verdict(WIN);
assert.equal(win.verdict, 'review');
assert.deepEqual(win.difference, { low: -5 / 3, high: -1 });
assert.deepEqual(verdict(WIN.toReversed()), win);
assert.deepEqual(verdict([WIN[0], WIN[1], { ...WIN[2], app: 'studio' }]).apps,
  { bonk: { changes: 2, baseline: 3, candidate: 1.5 }, studio: { changes: 1, baseline: 2, candidate: 1 } });

// Both reviews count, and so does a P1.
const uneven = [change('a', 3, 1, { baseline: Array(2).fill(passed(p2(1), p2(4))) }), change('b', 3, 1, { candidate: Array(2).fill(passed(p2(1), p2(2))) })];
assert.deepEqual(verdict(uneven).apps.bonk, { changes: 2, baseline: 2.75, candidate: 1.25 });
// Thirds: per review the changes differ by -5/6, -2/6 and 1/6, so the upper end is exactly zero.
const thirds = [[[2, 3, 4], [1, 1, 2]], [[5, 2, 3], [2, 2, 4]], [[0, 1, 2], [3, 0, 1]]].map(([before, after], i) => {
  const halves = totals => totals.map(n => passed(p2(n - Math.floor(n / 2)), p2(Math.floor(n / 2))));
  return change(`c${i}`, 0, 0, { baseline: halves(before), candidate: halves(after) });
});
const edge = verdict(thirds, { runs: 3 });
assert.equal(edge.difference.high, 0);
only(edge, 'fewerFindings');

// A family counts once, by its mean: -1.5 for the pair and -1/3 for the three.
const linked = (family, ...pairs) => pairs.map(([before, after], i) => change(`${family}-${i}`, before, after, { family }));
const weighted = verdict([...linked('p', [3, 2], [3, 1]), ...linked('q', [2, 2], [2, 2], [2, 1])]);
assert.deepEqual([weighted.families, weighted.difference], [2, { low: -1.5, high: -1 / 3 }]);
// Six linked wins are one win, so they do not outweigh one loss. Unlinked, they do.
const wins = Array(6).fill([3, 1]), against = change('z', 1, 2);
only(verdict([...linked('p', ...wins), against]), 'fewerFindings');
assert.equal(verdict([...linked('p', ...wins).map(own => ({ ...own, family: own.id })), against]).verdict, 'review');
assert.throws(() => verdict(linked('p', ...wins)), /Fewer than two families/);
// While a planned change is still to come, one family only waits.
assert.deepEqual(verdict(linked('p', ...wins), { planned: { changes: 7, bugs: 2 } }).missing.absent, { changes: 1, bugs: 0 });
// Thirty small wins outvote one family of 18 that loses more than they save: 78 findings a review become 84.
// With 15 in that family the totals tie, which is not fewer. With 14 they are.
const small = Array.from({ length: 30 }, (_, i) => change(`s-${i}`, 2, 1));
for (const [length, ok] of [[18, false], [15, false], [14, true]]) {
  const outvoted = verdict([...small, ...linked('p', ...Array(length).fill([1, 3]))]);
  assert.ok(outvoted.difference.high < 0);
  if (ok) assert.equal(outvoted.verdict, 'review');
  else only(outvoted, 'fewerFindings');
}
// Family means with fifths, sixths and quarters: the upper end is exactly zero, and rounding must not move it.
const touching = [[1, -2], [0, 1, -1, -2, 2, -2], [-3], [-1, -3, -1, -1], [0, 1, 1]].flatMap((differences, i) => differences.map((difference, j) =>
  change(`t${i}-${j}`, 0, 0, { family: `t${i}`, baseline: [passed(p2(3), p2(0))], candidate: [passed(p2(3 + difference), p2(0))] })));
const touch = verdict(touching, { runs: 1, seed: 'b'.repeat(64) });
assert.equal(touch.difference.high, 0);
only(touch, 'fewerFindings');

// No gain, a gain that one change carries, and a loss all keep today's instruction.
only(verdict([change('a', 2, 2), change('b', 1, 1)]), 'fewerFindings');
only(verdict([change('a', 9, 1), change('b', 1, 2), change('c', 1, 2)]), 'fewerFindings');
only(verdict([change('a', 1, 2), change('b', 1, 2)]), 'fewerFindings');

// A failed revision scores the start plus one: (5 + 0) / 2 against 3.
const failing = [change('a', 3, 0, { candidate: [FAILED, passed(...pair(0))] }), change('b', 3, 1)];
const failure = verdict(failing);
assert.equal(failure.apps.bonk.candidate, 1.75);
only(failure, 'noExtraFailures');
assert.equal(verdict(failing, { failureMargin: 1 }).verdict, 'review');
// Failing on a clean start is worse than leaving it clean.
const broken = change('a', 0, 0, { start: pair(0), candidate: [FAILED, FAILED] });
only(verdict([broken, change('b', 0, 0)], { failureMargin: 2 }), 'fewerFindings');

// A P1 counts when both reviews of one run name the same new defect.
const P1 = reading('P1');
const serious = (candidate, baseline = Array(2).fill(passed(...pair(3)))) =>
  [change('a', 3, 1, { baseline, candidate }), change('b', 3, 1), change('c', 3, 1)];
const rule = (changes, name) => Object.fromEntries(suspects(record(changes)).map(suspect => [suspect.id, name(suspect)]));
const both = serious([passed(P1, P1), passed(...pair(1))]);
const asked = verdict(both);
assert.equal(asked.verdict, 'inconclusive');
// It asks about all 12 baseline P2s, 2 candidate P1s and 2 candidate P2s of that change, and no other change.
assert.equal(asked.missing.rulings.length, 16);
const fresh = ({ arm }) => arm === 'candidate' ? 'leak' : 'other';
const added = verdict(both, { rulings: rule(both, fresh) });
only(added, 'noAddedP1');
assert.equal(added.apps.bonk.candidate, 1);
assert.deepEqual(added.addedP1, ['a/leak']);
for (const [changes, name] of [
  [both, () => null],
  [both, ({ review }) => review ? 'leak' : 'crash'],
  [serious([passed(P1, p2(1)), passed(p2(1), P1)]), () => 'leak'],
  // One baseline review is enough to show the instruction did not cause it, even as a P2.
  [serious([passed(P1, P1), passed(...pair(1))], [passed(P1, p2(3)), passed(...pair(3))]), () => 'leak'],
  [both, () => 'leak'],
  // A P1 in one review and a P2 in the other is not a P1 in both.
  [serious([passed(P1, p2(1)), passed(...pair(1))]), ({ arm }) => arm === 'candidate' ? 'leak' : 'other'],
]) assert.equal(verdict(changes, { rulings: rule(changes, name) }).verdict, 'review');
// null is a ruling, and no defect name collides with it.
const beside = serious([passed(P1, P1), passed(...pair(1))], [passed(P1, p2(3)), passed(...pair(3))]);
only(verdict(beside, { rulings: rule(beside, ({ arm }) => arm === 'baseline' ? null : 'null') }), 'noAddedP1');
// One open ruling in the baseline is enough to wait, and the report names no defect meanwhile.
const partial = rule(beside, () => 'leak');
const open = suspects(record(beside)).find(({ arm, priority }) => arm === 'baseline' && priority === 'P2').id;
delete partial[open];
const waiting = verdict(beside, { rulings: partial });
assert.equal(waiting.verdict, 'inconclusive');
assert.deepEqual(waiting.missing.rulings, [open]);
assert(!JSON.stringify(waiting).includes('leak'));
// A ruling belongs to one finding of one experiment.
const NEW = { reviewer: REVIEWER, findings: [{ priority: 'P1', text: sha('another') }] };
const rerun = serious([passed(NEW, NEW), passed(...pair(1))]);
assert.throws(() => verdict(rerun, { rulings: rule(both, () => null) }), /unknown finding/);
const restarted = both.with(0, { ...both[0], start: pair(5) });
assert.throws(() => verdict(restarted, { rulings: rule(both, () => null) }), /unknown finding/);
assert.throws(() => verdict(both, { experiment: 'second', rulings: rule(both, () => null) }), /unknown finding/);
// The same name on another change is another defect.
const apart = serious([passed(P1, p2(1)), passed(...pair(1))]);
apart[1].candidate = [passed(p2(1), P1), passed(...pair(1))];
assert.equal(verdict(apart, { rulings: rule(apart, fresh) }).verdict, 'review');
const elsewhere = serious([passed(P1, P1), passed(...pair(1))]);
elsewhere[1].baseline = [passed(P1, p2(3)), passed(...pair(3))];
only(verdict(elsewhere, { rulings: rule(elsewhere, suspect => suspect.change === 'a' ? fresh(suspect) : 'leak') }), 'noAddedP1');
// A maintainer is asked about both arms, in an order that does not show the arm.
const mixed = serious([passed(P1, P1), passed(P1, P1)], [passed(P1, P1), passed(P1, P1)]);
const order = suspects(record(mixed));
assert.equal(order.filter(({ arm }) => arm === 'baseline').length, 4);
assert.deepEqual(order.map(({ id }) => id), order.map(({ id }) => id).toSorted());

// Three against one asks for a rerun. Only a second gap of two is a loss.
const bugs = (...list) => ({ bugs: [...list, bug('x'), bug('y'), bug('z')] });
const suspected = verdict(WIN, bugs(bug('one', YES, ONE)));
assert.equal(suspected.verdict, 'inconclusive');
assert.deepEqual(suspected.missing.rerun, ['one']);
const loss = verdict(WIN, bugs(bug('one', YES, ONE, { baseline: TWO, candidate: NO }), bug('two', NO, YES)));
only(loss, 'noLostBugs');
assert.deepEqual(loss.lostBugs, ['one']);
assert.equal(verdict(WIN, bugs(bug('one', YES, ONE, { baseline: YES, candidate: TWO }))).verdict, 'review');
// Totals use the first three tries only: -2, 0 and 0, whose 5% point is -4/3.
const first = verdict(WIN, { bugs: [bug('one', YES, ONE, { baseline: YES, candidate: TWO }), bug('x'), bug('y')] });
assert.deepEqual([first.fixes, first.bugDifference], [{ baseline: 9, candidate: 7 }, { low: -4 / 3, high: 0 }]);
assert.equal(verdict(WIN, bugs(bug('one', YES, TWO))).verdict, 'review');
// One fix fewer on every bug is no single loss, but the total is clearly lower.
const drip = verdict(WIN, { bugs: ['a', 'b', 'c'].map(id => bug(id, YES, TWO)) });
only(drip, 'noLostBugs');
assert.deepEqual([drip.lostBugs, drip.fixes], [[], { baseline: 9, candidate: 6 }]);
// More fixes never count against the candidate.
assert.equal(verdict(WIN, { bugs: ['a', 'b'].map(id => bug(id, NO, YES)) }).verdict, 'review');

// Missing evidence is inconclusive, even beside a confirmed loss.
const gone = [{ ...WIN[0], baseline: [GONE, passed(...pair(3))] }, WIN[1], WIN[2]];
assert.deepEqual(verdict(gone).missing.changes, ['a']);
assert.deepEqual(verdict([{ ...WIN[0], candidate: [passed(...pair(1)), GONE] }, WIN[1]]).missing.changes, ['a']);
assert.deepEqual(verdict(WIN, bugs(bug('one', YES, [true, null, true]))).missing.bugs, ['one']);
assert.deepEqual(verdict(WIN, bugs(bug('one', YES, ONE, { baseline: YES, candidate: [null, true, true] }))).missing.bugs, ['one']);
assert.deepEqual(verdict(WIN, bugs(bug('one', [true, true, null], YES))).missing.bugs, ['one']);
// A try that could not run is no sign of a loss, so it asks for no rerun.
assert.deepEqual(verdict(WIN, bugs(bug('one', YES, [null, null, true]))).missing.rerun, []);
// A case that was dropped is missing too.
for (const [planned, absent] of [[{ changes: 4, bugs: 2 }, { changes: 1, bugs: 0 }], [{ changes: 3, bugs: 3 }, { changes: 0, bugs: 1 }]]) {
  const dropped = verdict(WIN, { planned });
  assert.deepEqual([dropped.verdict, dropped.missing.absent], ['inconclusive', absent]);
}
assert.equal(verdict(gone, bugs(bug('one', YES, NO, { baseline: YES, candidate: NO }))).verdict, 'inconclusive');

// Records that cannot be trusted are refused.
const other = { reviewer: sha('newer'), findings: [] };
for (const [changes, more, reason] of [
  [[{ ...WIN[0], start: [p2(1), other] }, WIN[1]], {}, /Reviewer changed/],
  [[{ ...WIN[0], candidate: [passed(p2(1), other), passed(...pair(1))] }, WIN[1]], {}, /Reviewer changed/],
  [[{ ...WIN[0], candidate: [passed(...pair(1))] }, WIN[1]], {}, /Wrong number of runs/],
  [[{ ...WIN[0], baseline: [passed(...pair(3))] }, WIN[1]], {}, /Wrong number of runs/],
  [WIN, { planned: { changes: 2, bugs: 2 } }, /More cases than planned/],
  [WIN, { planned: { changes: 3, bugs: 1 } }, /More cases than planned/],
  [[WIN[0], WIN[0], WIN[1]], {}, /Repeated case/],
  [WIN, { bugs: [bug('one'), bug('one')] }, /Repeated case/],
  [WIN, { rulings: { [sha('nobody')]: null } }, /unknown finding/],
  [[{ ...WIN[0], candidate: [{ outcome: 'passed' }, passed(...pair(1))] }, WIN[1]], {}, /Invalid Findings/],
  [[{ ...WIN[0], candidate: [{ ...FAILED, reviews: pair(0) }, passed(...pair(1))] }, WIN[1]], {}, /Invalid Findings/],
  [[{ ...WIN[0], start: [p2(1)] }, WIN[1]], {}, /Invalid Findings/],
  [WIN, { bugs: [bug('one', [true, true]), bug('two')] }, /Invalid Findings/],
  [WIN, { patch: 'text' }, /Invalid Findings/],
]) assert.throws(() => verdict(changes, more), reason);

console.log('OK: findings score, intervals, P1 rulings, bug reruns and refusals');
