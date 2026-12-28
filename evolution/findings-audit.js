import { join } from 'node:path';
import { bugFamily, developedFamily, exists, reserve, schedule, sha, sources, spent, spentFamily, version } from './audit.js';
import { digest, privateEntry, privateStore, validate } from './experiment.js';
import { families as familiesIn, score, stream, suspects, weigh } from './findings.js';

// Tune one instruction on development findings, then judge one finalist on changes it
// never saw (docs/pronto-evolution.md). The controller's side only: whoever calls it
// runs the engineer and the reviewer. Nothing here reaches a model.
//
// Every record in the private store is written once, so a recorded result cannot be
// replaced. The report counts the reserved runs that were never recorded.
const ARMS = ['baseline', 'candidate'];
const ID = /^[a-z][a-z0-9-]{0,63}$/, DIGEST = /^[0-9a-f]{64}$/;
const PINNED = ['findings.js', 'findings-audit.js', 'kept.js', 'audit.js', 'experiment.js', 'records.cue'];
const bytes = text => new TextEncoder().encode(text);

// Written under another name first, so a stop leaves no half record. No id can end in ~.
// One controller per store: two at once could both pass the check.
function write(store, name, value) {
  const path = join(store, name);
  if (exists(path)) throw new Error(`Already recorded: ${name}`);
  Deno.writeTextFileSync(`${path}~`, JSON.stringify(value), { mode: 0o600 });
  Deno.renameSync(`${path}~`, path);
}
function read(store, name) {
  const path = join(store, name);
  if (!exists(path)) return null;
  privateEntry(path, false);
  return JSON.parse(Deno.readTextFileSync(path));
}
const every = store => Array.from(Deno.readDirSync(store), entry => entry.name);
const names = store => every(store).filter(name => !name.endsWith('~'));

// Findings, and the results built from them, go when a study ends. Its digests, counts,
// spent families and report stay. The marker comes first, so a clock set back revives nothing.
// A study that cannot be read does not stop the others: it is returned, and never expires.
const PRIVATE = /^(?:pilot|[0-9a-f]{64}\.finding|(?:change|bug|rerun|ruling)\.[a-z0-9-]+)~?$/;
export function expire(store, now = Date.now()) {
  privateStore(store);
  const all = every(store), unreadable = [];
  for (const name of all.filter(name => name.endsWith('.study'))) {
    const experiment = name.slice(0, -'.study'.length), marker = join(store, `${experiment}.expired`);
    if (!exists(marker)) {
      let study;
      try { study = read(store, name); } catch { unreadable.push(experiment); continue; }
      if (study.expiresMs > now) continue;
      write(store, `${experiment}.expired`, true);
    }
    for (const own of all.filter(own => own.startsWith(`${experiment}.`) && PRIVATE.test(own.slice(experiment.length + 1)))) {
      Deno.removeSync(join(store, own));
    }
  }
  return unreadable;
}

const warn = unreadable => { if (unreadable.length) console.error(`findings-audit: unreadable studies never expire: ${unreadable.join(', ')}`); };

function live(store, experiment, now) {
  if (!ID.test(experiment)) throw new Error('Invalid experiment');
  warn(expire(store, now));
  const study = read(store, `${experiment}.study`);
  if (!study) throw new Error('Unknown study');
  if (exists(join(store, `${experiment}.expired`))) throw new Error('Study expired');
  return study;
}

const unique = units => new Set(units.map(({ id }) => id)).size === units.length;
const usedFamily = (store, { family }) => [spentFamily, developedFamily, bugFamily].some(file => exists(file(store, family)));

// A case is used by its family or, under another family, by its id in an opened audit.
const used = (store, changes) => {
  const audited = new Set(names(store).filter(name => name.endsWith('.opened')).flatMap(name => read(store, name).changes));
  return changes.some(unit => usedFamily(store, unit) || audited.has(unit.id));
};

export function begin(store, study) {
  validate('Study', study);
  warn(expire(store));
  if (!unique(study.development)) throw new Error('Repeated case');
  if (study.development.some(({ family }) => [spentFamily, bugFamily].some(file => exists(file(store, family))))) throw new Error('Development case already audited');
  write(store, `${study.experiment}.study`, study);
}

// The review as the store keeps it: each finding's text in a file of its own, and its
// digest everywhere else.
function keep(store, experiment, reviews) {
  if (reviews.some(({ findings }) => findings.some(({ text }) => typeof text !== 'string' || !text.trim()))) throw new Error('Finding without a text');
  return reviews.map(({ reviewer, findings }) => ({ reviewer, findings: findings.map(({ priority, text }) => {
    const id = sha(bytes(text)), name = `${experiment}.${id}.finding`;
    if (!exists(join(store, name))) write(store, name, text);
    return { priority, text: id };
  }) }));
}
const readings = ({ start, ...arms }) => [start, ...Object.values(arms).filter(Array.isArray).flat().flatMap(({ reviews }) => reviews ? [reviews] : [])].flat();
const sameReviewer = (study, change) => readings(change).every(({ reviewer }) => reviewer === study.reviewer);
const stored = (store, experiment, { start, ...rest }) => ({ ...rest, start: keep(store, experiment, start),
  ...Object.fromEntries(Object.entries(rest).filter(([, value]) => Array.isArray(value)).map(([arm, runs]) =>
    [arm, runs.map(run => run.reviews ? { ...run, reviews: keep(store, experiment, run.reviews) } : run)])) });

// `changes` holds {id, start, runs} with each finding's text. `rulings` maps the digest
// of a text to the defect behind it, or null.
export function pilot(store, experiment, { changes, rulings }, now) {
  const study = live(store, experiment, now);
  const planned = study.development.map(({ id }) => id).sort();
  if (JSON.stringify(changes.map(({ id }) => id).sort()) !== JSON.stringify(planned)) throw new Error('Pilot cases differ from the study');
  if (!changes.every(change => sameReviewer(study, change))) throw new Error('Reviewer changed');
  if (changes.some(({ runs }) => runs.some(({ outcome }) => outcome === 'unavailable'))) throw new Error('Pilot is incomplete');
  const reserved = id => names(store).filter(name => name.startsWith(`${experiment}.development.`) && name.endsWith(`.${id}.attempt`)).length;
  if (planned.some(id => reserved(id) < 3)) throw new Error('Pilot attempts were not reserved');
  const texts = changes.map(change => stored(store, experiment, change));
  const record = { experiment, changes: texts, rulings };
  validate('Pilot', record);
  const asked = texts.filter(({ runs }) => runs.some(({ reviews = [] }) => reviews.flatMap(({ findings }) => findings).some(({ priority }) => priority === 'P1')))
    .flatMap(({ runs }) => runs.flatMap(({ reviews = [] }) => reviews.flatMap(({ findings }) => findings.map(({ text }) => text))));
  if (asked.some(text => !Object.hasOwn(rulings, text))) throw new Error('Pilot finding without a ruling');
  write(store, `${experiment}.pilot`, record);
  return record;
}

// A text may not carry the reviewer, a case or a value from one. A value is a token that
// looks like code, stands in a development finding and is not in the baseline.
// Each token also counts by its parts, so a path matches without its folder or line number.
const tokens = text => (text.match(/[\p{L}\p{N}_$./#:@-]{3,}/gu) ?? [])
  .flatMap(token => [token, token.replace(/:\d+$/, ''), ...token.split(/[/#:@]/), ...token.split(/[./#:@-]/)])
  .map(token => token.replace(/^[./#:@-]+|[./#:@-]+$/g, ''));
const values = text => tokens(text).filter(token => token.length > 2 && /[\p{N}_$./#:@]|\p{Ll}\p{Lu}/u.test(token));
const lower = list => list.map(token => token.toLowerCase());
export function wording(store, study, text, baseline) {
  if (sha(bytes(baseline)) !== study.baseline) throw new Error('Baseline differs from the study');
  const refused = [], known = new Set(lower(tokens(baseline))), low = text.toLowerCase();
  if (!text.trim() || [...text].length > study.maxLength) refused.push('length');
  if (/[^\P{C}\n]/u.test(text)) refused.push('hidden');
  if (/\breviewers?\b|\bcodex\b|\bP[0-3]\b/i.test(text)) refused.push('reviewer');
  const cases = study.development.flatMap(({ id, family }) => [id, family]);
  if (cases.some(name => new RegExp(`(?<![a-z0-9-])${name}(?![a-z0-9-])`).test(low)) || /\b[A-Z]{2,}-\d+\b/i.test(text)) refused.push('case');
  const seen = new Set(names(store).filter(name => name.startsWith(`${study.experiment}.`) && name.endsWith('.finding'))
    .flatMap(name => lower(values(read(store, name)))));
  if (lower(tokens(text)).some(value => seen.has(value) && !known.has(value))) refused.push('value');
  return refused;
}

// The optimizer's one door. It gets the findings of development cases and nothing else.
// `run` is the controller's engineer, gate and reviewer. A refused text is still charged.
// `reserve` refuses once a finalist is frozen.
export function evaluate({ store, experiment, instruction, baseline, ids, run, now }) {
  const study = live(store, experiment, now);
  const starts = read(store, `${experiment}.pilot`);
  if (!starts) throw new Error('No pilot');
  if (typeof instruction !== 'string' || !Array.isArray(ids) || !ids.length) throw new Error('Invalid evaluation');
  const units = ids.map(id => study.development.find(unit => unit.id === id));
  if (units.some(unit => !unit || exists(spentFamily(store, unit.family)))) throw new Error('Not a development case');
  const refused = wording(store, study, instruction, baseline).length > 0;
  return units.map(unit => {
    if (spent(store, experiment, 'development').total.attempts >= study.maxAttempts) throw new Error('Attempt limit reached');
    const reservation = reserve(store, experiment, 'development', unit.id, unit.family);
    let usage = refused ? { tokens: 0, elapsedMs: 0 } : {};
    try {
      const { start } = starts.changes.find(({ id }) => id === unit.id);
      const result = refused ? { outcome: 'failed' } : run(unit.id, instruction);
      if (!refused) usage = result.usage ?? {};
      if (!sameReviewer(study, { start, runs: [result] })) throw new Error('Reviewer changed');
      const reviews = result.reviews && keep(store, experiment, result.reviews);
      validate('Revision', { outcome: result.outcome, ...(reviews && { reviews }) });
      if (result.outcome === 'unavailable') return { id: unit.id, outcome: 'unavailable', score: null, findings: [] };
      return { id: unit.id, outcome: refused ? 'refused' : result.outcome, score: score(start, { outcome: result.outcome, reviews }) / 2,
        findings: (result.reviews ?? []).flatMap(({ findings }) => findings.map(({ priority, text }) => ({ priority, text }))) };
    } finally {
      // An attempt without a valid usage stays in the store and counts as unknown, never as free.
      try { reservation.settle(usage); } catch (error) { if (error.message !== 'Invalid usage') throw error; }
    }
  });
}

const pick = (next, list) => list[Math.floor(next() * list.length)];

// One simulated audit of `count` changes drawn from the pilot. Both arms draw from the
// baseline's own runs, and each candidate finding then disappears with chance `drop`.
// A revision fails at the pooled rate with one failure and one pass added, so a pilot
// that saw no failure does not make failing impossible.
function simulated(next, record, study, { count, drop, fixRates, failureMargin }) {
  const runs = record.changes.flatMap(change => change.runs), broken = ({ outcome }) => outcome === 'failed';
  const rate = (runs.filter(broken).length + 1) / (runs.length + 2);
  const changes = Array.from({ length: count }, (_, i) => {
    const source = pick(next, record.changes), whole = source.runs.filter(run => !broken(run));
    const draw = kept => Array.from({ length: study.runs }, () => {
      if (next() < rate || !whole.length) return { outcome: 'failed' };
      const { outcome, reviews } = pick(next, whole);
      return { outcome, reviews: reviews.map(reading => ({ ...reading, findings: reading.findings.filter(() => next() < kept) })) };
    });
    return { id: `c${i}`, app: 'pilot', family: `c${i}`, start: source.start, baseline: draw(1), candidate: draw(1 - drop) };
  });
  const bugs = fixRates.map((rate, i) => {
    const arms = () => Object.fromEntries(ARMS.map(arm => [arm, Array.from({ length: 3 }, () => next() < rate)]));
    return { id: `b${i}`, ...arms(), rerun: arms() };
  });
  const audit = { experiment: record.experiment, reviewer: study.reviewer, seed: study.seed, runs: study.runs, failureMargin,
    planned: { changes: count, bugs: bugs.length }, changes, bugs };
  return { ...audit, rulings: Object.fromEntries(suspects(audit).map(({ id, text }) => [id, record.rulings[text] ?? null])) };
}
const failures = change => arm => change[arm].filter(({ outcome }) => outcome === 'failed').length;

// The smallest size, of those tried in order, whose simulated finalist passes the whole
// rule often enough. The margin is the 95% point of extra failures between two sets of
// runs of the same instruction. Redrawing from three runs shows only two thirds of the
// variation between runs, so the findings are judged on two thirds of the families. The
// pilot cannot show how alike linked changes are, so a family counts as one change there.
// The other conditions get harder with more changes, so they are judged on all of them.
// Fewer than 8 families are refused: the interval would pass too many finalists that are
// no better. A size of null stops the study.
export function size(store, experiment, { sizes, fixRates, drop = 0.25, power = 0.8, trials = 1000 }, now) {
  const study = live(store, experiment, now), record = read(store, `${experiment}.pilot`);
  if (!record) throw new Error('No pilot');
  if (!sizes.length || sizes.some(({ changes, families }, i) => ![changes, families].every(Number.isSafeInteger) || families < 8 || changes < families ||
    (i && (changes < sizes[i - 1].changes || families < sizes[i - 1].families || changes + families === sizes[i - 1].changes + sizes[i - 1].families)))) throw new Error('Invalid sizes');
  const result = { experiment, pilot: digest(record), drop, power, trials, fixRates, tried: [], chosen: null };
  validate('Size', result);
  for (const { changes: count, families } of sizes) {
    const next = stream(digest([study.seed, count, families]));
    const extra = Array.from({ length: trials }, () => simulated(next, record, study, { count, drop: 0, fixRates: [], failureMargin: 0 }).changes
      .reduce((sum, change) => sum + failures(change)('candidate') - failures(change)('baseline'), 0)).sort((a, b) => a - b);
    const failureMargin = Math.max(0, extra[Math.ceil(trials * 0.95) - 1]);
    const conditions = (changes, rates) => weigh(simulated(next, record, study, { count: changes, drop, fixRates: rates, failureMargin })).conditions;
    let passed = 0;
    for (let i = 0; i < trials; i++) {
      const { fewerFindings } = conditions(Math.floor(families * 2 / 3), []);
      passed += Object.values({ ...conditions(count, fixRates), fewerFindings }).every(Boolean);
    }
    result.tried.push({ changes: count, families, failureMargin, passed: passed / trials });
    if (passed / trials >= power) { result.chosen = { changes: count, families, failureMargin }; break; }
  }
  validate('Size', result);
  write(store, `${experiment}.size`, result);
  return result;
}

const pin = () => digest([PINNED.map(name => sha(Deno.readFileSync(`${sources.dir}${name}`))), Deno.version, version('cue')]);

// Bind one finalist to the study, the size and the unopened cases. The bugs may have
// judged an earlier finalist. The changes may not.
export function freeze(store, experiment, { finalist, baseline, changes, bugs }, now) {
  const study = live(store, experiment, now), sized = read(store, `${experiment}.size`);
  if (!sized?.chosen) throw new Error('No audit size was found');
  validate('Size', sized);
  if (sized.pilot !== digest(read(store, `${experiment}.pilot`))) throw new Error('Pilot changed since it was sized');
  const refused = wording(store, study, finalist, baseline);
  if (refused.length) throw new Error(`Finalist refused: ${refused.join(', ')}`);
  if (finalist === baseline) throw new Error('Finalist is the baseline');
  if (changes.length !== sized.chosen.changes || familiesIn(changes).length < sized.chosen.families || bugs.length !== sized.fixRates.length) throw new Error('Cases differ from the chosen size');
  const groups = [study.development, changes, bugs];
  const families = groups.map(units => new Set(units.map(({ family }) => family)));
  if (!unique(groups.flat()) || families.some((own, i) => families.some((other, j) => i < j && [...own].some(family => other.has(family))))) {
    throw new Error('Development, audit and bug cases overlap');
  }
  if (used(store, changes)) throw new Error('Audit cases already used');
  if (bugs.some(({ family }) => [spentFamily, developedFamily].some(file => exists(file(store, family))))) throw new Error('Bug cases already used');
  const record = { experiment, finalist: sha(bytes(finalist)), study: digest(study), size: digest(sized), pinned: pin(),
    changes, bugs, charged: spent(store, experiment, 'development').total };
  validate('Trial', record);
  if (exists(join(store, `${experiment}.frozen`))) throw new Error('Finalist already frozen');
  // From here no study may tune on these bugs or audit on them.
  for (const { family } of bugs) if (!exists(bugFamily(store, family))) write(store, `${family}.bug`, true);
  write(store, `${experiment}.frozen`, record);
  return record;
}

// Read again at every step, so a file edited since is noticed.
function checked(store, experiment, study) {
  const record = read(store, `${experiment}.frozen`), sized = read(store, `${experiment}.size`);
  let valid = !!record;
  try { validate('Trial', record); } catch { valid = false; }
  return { record: valid ? record : null, sized,
    unchanged: valid && record.experiment === experiment && record.pinned === pin() && digest(study) === record.study &&
      JSON.stringify(record.charged) === JSON.stringify(spent(store, experiment, 'development').total),
    fits: valid && !!sized?.chosen && digest(sized) === record.size && record.changes.length === sized.chosen.changes &&
      familiesIn(record.changes).length >= sized.chosen.families && record.bugs.length === sized.fixRates.length };
}
const key = family => parseInt(sha(bytes(family)).slice(0, 7), 16);
const rows = (trace, families, from, to, event, payload) =>
  families.forEach(family => trace({ machine: 'findings', key: key(family), from, to, at: 0, event, payload }));

// `reviewer` is the digest of the reviewer that would run now. Every family is spent
// before anything runs, so a loss, an error or a kill leaves the cases used. Returns the
// order to run them in, arms alternating.
export function open({ store, experiment, finalist, reviewer, trace = () => {}, now }) {
  const study = live(store, experiment, now);
  const { record, unchanged, fits } = checked(store, experiment, study);
  const families = record ? familiesIn(record.changes) : ['none'];
  const conditions = { frozen: !!record, unchanged: unchanged && sha(bytes(finalist)) === record.finalist,
    reviewer: reviewer === study.reviewer, sized: fits, unused: !!record && !used(store, record.changes) };
  const failed = Object.keys(conditions).filter(name => !conditions[name]);
  if (failed.length) {
    rows(trace, families, 'empty', 'refused', 'open', conditions);
    throw new Error(`Audit refused: ${failed.join(', ')}`);
  }
  for (const family of families) {
    try { Deno.writeTextFileSync(spentFamily(store, family), '', { createNew: true, mode: 0o600 }); }
    catch (error) {
      if (!(error instanceof Deno.errors.AlreadyExists)) throw error;
      rows(trace, [family], 'empty', 'refused', 'open', { ...conditions, unused: false });
      throw new Error('Audit refused: unused');
    }
    rows(trace, [family], 'empty', 'opened', 'open', conditions);
  }
  // Written last. A stop before it leaves the families spent and the audit shut.
  write(store, `${experiment}.opened`, { changes: record.changes.map(({ id }) => id), bugs: record.bugs.map(({ id }) => id) });
  return schedule(record.changes.map(({ id }) => id), study.runs).map(({ defect, ...rest }) => ({ change: defect, ...rest }));
}

function opened(store, experiment, now) {
  const study = live(store, experiment, now);
  if (!exists(join(store, `${experiment}.opened`))) throw new Error('Audit is not open');
  if (['report', 'refused'].some(end => exists(join(store, `${experiment}.${end}`)))) throw new Error('Audit is closed');
  return study;
}
function evidence(store, experiment, kind) {
  const prefix = `${experiment}.${kind}.`;
  return names(store).filter(name => name.startsWith(prefix)).sort().map(name => [name.slice(prefix.length), read(store, name)]);
}
function results(store, experiment, study, record, sized) {
  const reruns = Object.fromEntries(evidence(store, experiment, 'rerun'));
  return { experiment, reviewer: study.reviewer, seed: study.seed, runs: study.runs, failureMargin: sized.chosen.failureMargin,
    planned: { changes: record.changes.length, bugs: record.bugs.length },
    // The app and the family are the frozen ones.
    changes: evidence(store, experiment, 'change').map(([id, change]) => ({ ...change, ...record.changes.find(unit => unit.id === id) })),
    bugs: evidence(store, experiment, 'bug').map(([id, bug]) => ({ ...bug, ...(reruns[id] && { rerun: reruns[id] }) })),
    rulings: Object.fromEntries(evidence(store, experiment, 'ruling').map(([id, { defect }]) => [id, defect])) };
}

// Add one result: a change {start, baseline, candidate} with each finding's text, a bug
// or its rerun {baseline, candidate}, or a ruling {defect}. A second one for the same case
// is refused. So is one from another reviewer, and the audit stays open for the right one.
export function record(store, experiment, kind, id, value, now) {
  const study = opened(store, experiment, now);
  const trial = read(store, `${experiment}.frozen`), sized = read(store, `${experiment}.size`);
  const planned = units => { if (!units.some(unit => unit.id === id)) throw new Error('Not an audit case'); };
  const arms = ({ baseline, candidate, ...rest }) => { if (Object.keys(rest).length) throw new Error('Unexpected field'); return { baseline, candidate }; };
  let entry;
  if (kind === 'change') {
    planned(trial.changes);
    const { start, ...both } = value;
    if (![start, ...ARMS.map(arm => both[arm])].every(Array.isArray)) throw new Error('Incomplete change');
    if (!sameReviewer(study, value)) throw new Error('Reviewer changed');
    if (ARMS.some(arm => both[arm].length !== study.runs)) throw new Error('Wrong number of runs');
    entry = stored(store, experiment, { start, ...arms(both) });
    validate('Change', { ...entry, ...trial.changes.find(unit => unit.id === id) });
  } else if (kind === 'bug' || kind === 'rerun') {
    planned(trial.bugs);
    if (kind === 'rerun' && !exists(join(store, `${experiment}.bug.${id}`))) throw new Error('Rerun before the first tries');
    entry = kind === 'bug' ? { id, ...arms(value) } : arms(value);
    validate('Bug', { id, ...arms(value) });
  } else if (kind === 'ruling') {
    if (!DIGEST.test(id) || !suspects(results(store, experiment, study, trial, sized)).some(suspect => suspect.id === id)) throw new Error('Ruling on an unknown finding');
    if (value.defect !== null && !ID.test(value.defect ?? '')) throw new Error('Invalid ruling');
    entry = { defect: value.defect };
  } else throw new Error('Unknown result');
  write(store, `${experiment}.${kind}.${id}`, entry);
}

// What a maintainer still has to name. It shows the finding and the starting commit's
// own findings, and never the arm, the run or the priority.
export function questions(store, experiment, now) {
  const study = opened(store, experiment, now);
  const all = results(store, experiment, study, read(store, `${experiment}.frozen`), read(store, `${experiment}.size`));
  const text = id => read(store, `${experiment}.${id}.finding`);
  return suspects(all).filter(({ id }) => !Object.hasOwn(all.rulings, id)).map(suspect => ({ id: suspect.id, change: suspect.change, text: text(suspect.text),
    start: [...new Set(all.changes.find(({ id }) => id === suspect.change).start.flatMap(({ findings }) => findings.map(finding => finding.text)))].map(text) }));
}

// Judge what the store holds. Missing evidence waits, and only a review or a keep ends the audit.
export function judge({ store, experiment, trace = () => {}, now }) {
  const study = opened(store, experiment, now);
  const { record: trial, sized, unchanged, fits } = checked(store, experiment, study);
  const from = exists(join(store, `${experiment}.waiting`)) ? 'waiting' : 'opened';
  const all = trial && sized?.chosen ? results(store, experiment, study, trial, sized) : null;
  const bound = { unchanged, reviewer: !!all && all.changes.every(change => sameReviewer(study, change)), sized: fits };
  const end = (to, { fewerFindings = false, noAddedP1 = false, noExtraFailures = false, noLostBugs = false } = {}) =>
    rows(trace, trial ? familiesIn(trial.changes) : ['none'], from, to, 'judge', { ...bound, complete: ['review', 'keep'].includes(to),
      fewer_findings: fewerFindings, no_added_p1: noAddedP1, no_extra_failures: noExtraFailures, no_lost_bugs: noLostBugs });
  const failed = Object.keys(bound).filter(name => !bound[name]);
  if (failed.length) {
    write(store, `${experiment}.refused`, failed);
    end('refused');
    throw new Error(`Audit refused: ${failed.join(', ')}`);
  }
  const absent = Object.fromEntries(['changes', 'bugs'].map(kind => [kind, trial[kind].map(({ id }) => id).filter(id => !all[kind].some(own => own.id === id))]));
  // Every recorded run and try took a reservation, or the usage would leave it out.
  const needed = all.changes.length * 2 * study.runs + all.bugs.reduce((sum, bug) => sum + (bug.rerun ? 12 : 6), 0);
  const reserved = spent(store, experiment, 'audit').total.attempts;
  let result = { experiment, verdict: 'inconclusive', missing: { absent } };
  if (!absent.changes.length && !absent.bugs.length) {
    validate('Findings', all);
    result = weigh(all);
    const unreserved = needed - reserved;
    if (unreserved > 0) result = { experiment, verdict: 'inconclusive', missing: { ...result.missing, unreserved } };
  }
  if (result.verdict === 'inconclusive') {
    if (from === 'opened') write(store, `${experiment}.waiting`, true);
    end('waiting');
    return result;
  }
  const uses = names(store).filter(name => name.endsWith('.opened')).filter(name => read(store, name).bugs.some(id => trial.bugs.some(bug => bug.id === id))).length;
  const report = { ...result, finalist: trial.finalist, baseline: study.baseline, reviewer: study.reviewer, bugUses: uses, unrecorded: reserved - needed, failureMargin: sized.chosen.failureMargin,
    drop: sized.drop, power: sized.power, fixRates: sized.fixRates, usage: spent(store, experiment).total };
  validate('Verdict', report);
  write(store, `${experiment}.report`, report);
  end(report.verdict, report.conditions);
  return report;
}
