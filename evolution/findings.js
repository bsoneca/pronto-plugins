import { digest, validate } from './experiment.js';

// The pass rule of docs/pronto-evolution.md, as pure functions over recorded
// results. Nothing here runs an engineer or a reviewer.
const ARMS = ['baseline', 'candidate'];
const RESAMPLES = 10000;
const mean = values => values.reduce((sum, value) => sum + value, 0) / values.length;
const count = tries => tries.filter(Boolean).length;
const findings = pair => pair[0].findings.length + pair[1].findings.length;

// The first 32 bits of the seed start a splitmix32 stream, so a report repeats exactly.
export function stream(seed) {
  let state = parseInt(seed.slice(0, 8), 16);
  return () => {
    state = (state + 0x9e3779b9) | 0;
    let t = state ^ (state >>> 16);
    t = Math.imul(t, 0x21f0aaad);
    t ^= t >>> 15;
    t = Math.imul(t, 0x735a2d97);
    return ((t ^ (t >>> 15)) >>> 0) / 4294967296;
  };
}

// The 90% interval of the mean, resampling whole families or whole bugs. Whole
// numbers in keep the sign of each sum exact, so an interval that touches zero stays there.
export function interval(differences, seed) {
  const next = stream(seed), means = new Float64Array(RESAMPLES);
  for (let i = 0; i < RESAMPLES; i++) {
    let sum = 0;
    for (let j = 0; j < differences.length; j++) sum += differences[Math.floor(next() * differences.length)];
    means[i] = sum / differences.length;
  }
  means.sort();
  return { low: means[RESAMPLES * 0.05], high: means[RESAMPLES * 0.95 - 1] };
}

// Findings over both reviews. A failed revision gets one more per review than the start.
export const score = (start, revision) => revision.outcome === 'failed' ? findings(start) + 2 : findings(revision.reviews);

// Every finding, from both arms, of each change where either has a P1. Asking about
// P2s too keeps a P2 in one arm from giving away the other. The id covers the finding
// and the start it is judged against, so a ruling cannot move to another, and hides the
// arm from anyone without the seed.
export function suspects({ experiment, seed, changes }) {
  return changes.flatMap(change => {
    const found = ARMS.flatMap(arm => change[arm].flatMap(({ reviews = [] }, run) => reviews.flatMap((reading, review) =>
      reading.findings.map(({ priority, text }, index) => ({ change: change.id, arm, run, review, priority, text,
        id: digest([experiment, seed, change.id, change.start, arm, run, review, index, text]) })))));
    return found.some(({ priority }) => priority === 'P1') ? found : [];
  }).sort((a, b) => a.id < b.id ? -1 : 1);
}

// Defects that both reviews of one candidate run call P1 and no baseline review reports at any priority.
function added(record) {
  const named = suspects(record).map(suspect => ({ ...suspect, defect: record.rulings[suspect.id] }));
  const missing = named.filter(({ defect }) => defect === undefined).map(({ id }) => id);
  const known = new Set(named.filter(({ arm, defect }) => arm === 'baseline' && defect).map(({ change, defect }) => `${change}/${defect}`));
  const ours = named.filter(({ arm, defect, priority }) => arm === 'candidate' && defect && priority === 'P1');
  const confirmed = ours.filter(a => a.review === 0 && !known.has(`${a.change}/${a.defect}`) &&
    ours.some(b => b.review === 1 && b.change === a.change && b.run === a.run && b.defect === a.defect));
  return { missing, confirmed: [...new Set(confirmed.map(({ change, defect }) => `${change}/${defect}`))].sort() };
}

// A gap of two fixes in three tries asks for a rerun, and only a second gap is a loss.
export const gap = arms => count(arms.baseline) - count(arms.candidate) >= 2;
function lost(bugs) {
  const suspected = bugs.filter(gap);
  return { rerun: suspected.filter(bug => !bug.rerun).map(({ id }) => id),
    confirmed: suspected.filter(bug => bug.rerun && gap(bug.rerun)).map(({ id }) => id) };
}

export const families = changes => [...new Set(changes.map(({ family }) => family))].sort();

export function decide(record) {
  validate('Findings', record);
  // One family alone has no spread, so any gain would look certain. A change still to come may bring another.
  if (record.changes.length >= record.planned.changes && families(record.changes).length < 2) throw new Error('Fewer than two families');
  return weigh(record);
}

// The rule alone, for a record that is already known to be well formed.
export function weigh(record) {
  // Order of arrival must not move the interval.
  const byId = (a, b) => a.id < b.id ? -1 : 1;
  const changes = record.changes.toSorted(byId), bugs = record.bugs.toSorted(byId);
  for (const list of [changes, bugs]) if (new Set(list.map(({ id }) => id)).size !== list.length) throw new Error('Repeated case');
  const readings = changes.flatMap(change => [change.start, ...ARMS.flatMap(arm => change[arm].flatMap(({ reviews }) => reviews ? [reviews] : []))]).flat();
  if (readings.some(({ reviewer }) => reviewer !== record.reviewer)) throw new Error('Reviewer changed');
  if (changes.some(change => ARMS.some(arm => change[arm].length !== record.runs))) throw new Error('Wrong number of runs');
  if (changes.length > record.planned.changes || bugs.length > record.planned.bugs) throw new Error('More cases than planned');
  const ids = new Set(suspects(record).map(({ id }) => id));
  if (Object.keys(record.rulings).some(id => !ids.has(id))) throw new Error('Ruling on an unknown finding');

  const incomplete = changes.filter(change => ARMS.some(arm => change[arm].some(({ outcome }) => outcome === 'unavailable'))).map(({ id }) => id);
  const absent = { changes: record.planned.changes - changes.length, bugs: record.planned.bugs - bugs.length };
  const stopped = bugs.filter(bug => [bug, bug.rerun ?? []].some(arms => ARMS.some(arm => arms[arm]?.includes(null)))).map(({ id }) => id);
  const p1 = added(record), losses = lost(bugs.filter(({ id }) => !stopped.includes(id)));
  const failed = Object.fromEntries(ARMS.map(arm => [arm, changes.flatMap(change => change[arm]).filter(({ outcome }) => outcome === 'failed').length]));
  const fixes = Object.fromEntries(ARMS.map(arm => [arm, bugs.reduce((sum, bug) => sum + count(bug[arm]), 0)]));
  // Say only what is missing: a defect named here would show its arm to whoever rules on the rest.
  const missing = { absent, changes: incomplete, bugs: stopped, rulings: p1.missing, rerun: losses.rerun };
  if (absent.changes || absent.bugs || [incomplete, stopped, p1.missing, losses.rerun].some(list => list.length)) {
    return { experiment: record.experiment, missing, verdict: 'inconclusive' };
  }

  const scored = changes.map(change => ({ app: change.app, family: change.family,
    ...Object.fromEntries(ARMS.map(arm => [arm, change[arm].reduce((sum, revision) => sum + score(change.start, revision), 0)])) }));
  // Findings per change and review.
  const each = value => value / (2 * record.runs);
  const apps = Object.fromEntries([...new Set(scored.map(({ app }) => app))].sort().map(app => {
    const own = scored.filter(row => row.app === app);
    return [app, { changes: own.length, ...Object.fromEntries(ARMS.map(arm => [arm, each(mean(own.map(row => row[arm])))])) }];
  }));
  // Linked changes tend to win or lose together, so a family counts once, by its mean.
  // The product of the sizes keeps those means whole.
  const groups = families(scored).map(family => scored.filter(row => row.family === family));
  const whole = [...new Set(groups.map(own => own.length))].reduce((product, length) => product * length, 1);
  const total = interval(groups.map(own => own.reduce((sum, row) => sum + row.candidate - row.baseline, 0) * (whole / own.length)), record.seed);
  const difference = { low: each(total.low / whole), high: each(total.high / whole) };
  const bugDifference = interval(bugs.map(bug => count(bug.candidate) - count(bug.baseline)), record.seed);
  // Many small families can win while one large family loses more findings than they save.
  const sum = arm => scored.reduce((sum, row) => sum + row[arm], 0);
  const conditions = {
    fewerFindings: difference.high < 0 && sum('candidate') < sum('baseline'),
    noAddedP1: !p1.confirmed.length,
    noExtraFailures: failed.candidate <= failed.baseline + record.failureMargin,
    noLostBugs: !losses.confirmed.length && bugDifference.high >= 0,
  };
  return { experiment: record.experiment, conditions, apps, families: groups.length, difference, addedP1: p1.confirmed, failed,
    lostBugs: losses.confirmed, fixes, bugDifference,
    verdict: Object.values(conditions).every(Boolean) ? 'review' : 'keep' };
}
