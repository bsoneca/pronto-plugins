import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { trial } from './calibrate.js';
import { compare, median } from './compare.js';
import { digest, privateEntry, privateStore, validate } from './experiment.js';
import example from './example.json' with { type: 'json' };

// Trusted synthetic defects. A real audit needs approved cases and live
// admission first (docs/pronto-evolution.md). Nothing here reaches a model.
// The audit answers stay in this module. The optimizer's worker never imports
// it; skill.js, the controller's own module, does and serves only the
// development defects. Owners balance: one defect is fixed by the first path and one by
// the second, so no blind order can win.
const check = (cents, free) => ({ cents, free });
export const DEFECTS = {
  shipping: { family: 'shipping', paths: ['generate.cue', 'policy.cue'], owner: 'policy.cue',
    parent: example.parent, repair: example.repair, checks: example.checks },
  discount: { family: 'discount', paths: ['generate.cue', 'rates.cue'], owner: 'rates.cue',
    parent: { minimum: 2001, test: check(2000, true) }, repair: { minimum: 2000 },
    checks: [check(1999, false), check(2000, true), check(2001, true)] },
  refund: { family: 'refund', paths: ['limits.cue', 'refund.cue'], owner: 'limits.cue',
    parent: { minimum: 301, test: check(300, true) }, repair: { minimum: 300 },
    checks: [check(299, false), check(300, true), check(301, true)] },
  // Development only. The skill trial tunes on these and never audits them.
  tax: { family: 'tax', paths: ['generate.cue', 'tax.cue'], owner: 'tax.cue',
    parent: { minimum: 501, test: check(500, true) }, repair: { minimum: 500 },
    checks: [check(499, false), check(500, true), check(501, true)] },
  rounding: { family: 'rounding', paths: ['round.cue', 'step.cue'], owner: 'round.cue',
    parent: { minimum: 101, test: check(100, true) }, repair: { minimum: 100 },
    checks: [check(99, false), check(100, true), check(101, true)] },
  fee: { family: 'fee', paths: ['generate.cue', 'fee.cue'], owner: 'fee.cue',
    parent: { minimum: 801, test: check(800, true) }, repair: { minimum: 800 },
    checks: [check(799, false), check(800, true), check(801, true)] },
  cap: { family: 'cap', paths: ['cap.cue', 'steps.cue'], owner: 'cap.cue',
    parent: { minimum: 701, test: check(700, true) }, repair: { minimum: 700 },
    checks: [check(699, false), check(700, true), check(701, true)] },
};

export const sha = bytes => createHash('sha256').update(bytes).digest('hex');
const HERE = fileURLToPath(new URL('.', import.meta.url));
const ID = /^[a-z][a-z0-9-]{0,63}$/;
// Where the pinned files are read. Tests point it at a copy.
export const sources = { dir: HERE };
const PINNED = ['rank-worker.js', 'native.sh', 'native.sb', 'rank.js', 'compare.js', 'calibrate.js', 'audit.js',
  'experiment.js', 'records.cue'];
// A skill trial also pins the module that turns an instruction into a decision.
const pinnedNames = skill => skill ? [...PINNED, 'skill.js'] : PINNED;

// The rankings the controller approves today, as ranking.py does. A generated
// ranking is not admitted: that first needs a guard against hard-coded answers
// and at least 10 repetitions, since a ranking right with chance p passes n
// repetitions with chance p^n.
const SEED = Deno.readFileSync(`${HERE}rank.js`);
const SEED_TEXT = new TextDecoder().decode(SEED);
export const approve = exprs => exprs.map(expr => SEED_TEXT.replace('return paths;', `return ${expr};`));
export const APPROVED = approve(['paths', 'paths.reverse()', 'paths.slice(1)', '[...paths, "other.js"]',
  'paths.map(() => paths[0])']);

// Development and audit share no defect and no family, so a sibling or backport
// of a development case cannot reappear in the audit.
export function separate(development, audit) {
  const known = [...development, ...audit].every(id => Object.hasOwn(DEFECTS, id));
  if (!known || !development.length || !audit.length) throw new Error('Unknown or empty defect set');
  const families = ids => new Set(ids.map(id => DEFECTS[id].family));
  const dev = families(development);
  if (new Set(development).size !== development.length || new Set(audit).size !== audit.length ||
      [...families(audit)].some(family => dev.has(family)) || audit.some(id => development.includes(id))) {
    throw new Error('Development and audit defects overlap');
  }
}

// The output must keep the supplied paths, each exactly once.
export function permutation(paths, ranked) {
  return Array.isArray(ranked) && ranked.every(path => typeof path === 'string') &&
    JSON.stringify([...ranked].sort()) === JSON.stringify([...paths].sort());
}

// Alternate which arm runs first, per defect and repetition.
export function schedule(ids, repetitions) {
  const order = [];
  for (let repetition = 1; repetition <= repetitions; repetition++) {
    ids.forEach((defect, i) => {
      for (const arm of (i + repetition) % 2 ? ['baseline', 'candidate'] : ['candidate', 'baseline']) {
        order.push({ defect, arm, repetition });
      }
    });
  }
  return order;
}

// Read once. Every attempt stages from these bytes, and the pin covers the code
// that decides, the tools and every defect.
export const readFiles = skill => Object.fromEntries(pinnedNames(skill).map(name => [name, Deno.readFileSync(`${sources.dir}${name}`)]));
export function version(command) {
  const out = new Deno.Command(command, { args: ['version'], stdout: 'piped', stderr: 'null' }).outputSync();
  return new TextDecoder().decode(out.stdout);
}
const pin = (record, files) => digest({
  defects: [...record.development, ...record.audit].map(id => DEFECTS[id]),
  files: pinnedNames(record.lookup).map(name => sha(files[name])), deno: Deno.version, cue: version('cue'),
});

const goodUsage = ({ tokens, elapsedMs }) => [tokens, elapsedMs].every(n => Number.isSafeInteger(n) && n >= 0);
export const exists = path => {
  try { Deno.lstatSync(path); return true; }
  catch (error) { if (error instanceof Deno.errors.NotFound) return false; throw error; }
};
export const spentFamily = (store, family) => join(store, `${family}.spent`);
export const developedFamily = (store, family) => join(store, `${family}.developed`);
// A case that judges finalists by its own tests, in any number of studies, and never tunes one.
export const bugFamily = (store, family) => join(store, `${family}.bug`);
const ENTRY = /^([a-z][a-z0-9-]{0,63})\.(development|audit)\.\d+(?:\.([a-z][a-z0-9-]*))?\.attempt$/;

// Every attempt takes a reservation first. A crash leaves it counted, with
// unknown usage. A development reservation names its defect and marks the
// defect's family, which no audit may then use. A case outside DEFECTS brings its family.
export function reserve(store, experiment, phase, defect, family = Object.hasOwn(DEFECTS, defect ?? '') ? DEFECTS[defect].family : undefined) {
  privateStore(store);
  if (!ID.test(experiment) || !['development', 'audit'].includes(phase) ||
      [defect, family].some(name => (phase === 'development') !== (typeof name === 'string' && ID.test(name)))) throw new Error('Invalid reservation');
  if (Object.hasOwn(DEFECTS, defect ?? '') && family !== DEFECTS[defect].family) throw new Error('Invalid reservation');
  // A findings study takes audit reservations only once its audit is open.
  if (phase === 'audit' && exists(join(store, `${experiment}.study`)) && !exists(join(store, `${experiment}.opened`))) throw new Error('Audit is not open');
  if (phase === 'development') {
    if (exists(join(store, `${experiment}.frozen`))) throw new Error('Ranking already frozen');
    if (exists(bugFamily(store, family))) throw new Error('Not a development case');
    try { Deno.writeTextFileSync(developedFamily(store, family), '', { createNew: true, mode: 0o600 }); }
    catch (error) { if (!(error instanceof Deno.errors.AlreadyExists)) throw error; }
  }
  const prefix = `${experiment}.${phase}.`;
  const count = Array.from(Deno.readDirSync(store)).filter(entry => entry.name.startsWith(prefix)).length;
  const name = `${prefix}${count}${defect ? `.${defect}` : ''}.attempt`;
  const file = Deno.openSync(join(store, name), { createNew: true, write: true, mode: 0o600 });
  return { settle(usage) {
    try {
      if (!goodUsage(usage)) throw new Error('Invalid usage');
      const bytes = new TextEncoder().encode(JSON.stringify({ tokens: usage.tokens, elapsedMs: usage.elapsedMs }));
      if (file.writeSync(bytes) !== bytes.length) throw new Error('Incomplete usage');
    } finally { file.close(); }
  } };
}

// Totals from the reservations. An attempt with no valid usage is counted and
// reported as unknown, never as free.
export function spent(store, experiment, phase) {
  const total = { attempts: 0, tokens: 0, elapsedMs: 0, unknown: 0 };
  const defects = new Set();
  for (const { name } of Deno.readDirSync(store)) {
    const match = ENTRY.exec(name);
    if (!match || match[1] !== experiment || (phase && match[2] !== phase)) continue;
    privateEntry(join(store, name), false);
    if (match[3]) defects.add(match[3]);
    total.attempts++;
    let usage;
    try { usage = JSON.parse(Deno.readTextFileSync(join(store, name))); } catch { usage = null; }
    if (usage && goodUsage(usage)) { total.tokens += usage.tokens; total.elapsedMs += usage.elapsedMs; }
    else total.unknown++;
  }
  return { total, defects };
}

// The controller supplies the approved rankings. A defect needs the first path
// to own it and another the second, so reversing the list cannot win. Development
// reservations must name exactly the development defects, and no audit family
// may have been used by an earlier audit or development.
// With a `lookup` the trial fixes that ranking on both arms and varies only the
// instruction: `ranking` is the finalist instruction, `baseline` the current one.
export function freeze(store, { experiment, ranking, lookup, baseline, development, audit, repetitions, minimumMs, approved }) {
  privateStore(store);
  if (!ID.test(experiment)) throw new Error('Invalid experiment');
  separate(development, audit);
  const first = audit.filter(id => DEFECTS[id].paths[0] === DEFECTS[id].owner).length;
  if (!first || first === audit.length) throw new Error('Audit owners are not balanced');
  if (!approved.includes(new TextDecoder().decode(ranking))) throw new Error('Ranking is not approved');
  if (lookup && (!baseline || !APPROVED.includes(new TextDecoder().decode(lookup)))) throw new Error('Lookup is not approved');
  const { total, defects } = spent(store, experiment, 'development');
  if (!total.attempts || defects.size !== development.length || !development.every(id => defects.has(id))) {
    throw new Error('Development attempts do not match the development defects');
  }
  if (audit.some(id => [spentFamily, developedFamily].some(file => exists(file(store, DEFECTS[id].family))))) {
    throw new Error('Audit defects already used');
  }
  const record = { experiment, ranking: sha(ranking), ...(lookup ? { lookup: sha(lookup), baseline: sha(baseline) } : {}),
    development, audit, repetitions, minimumMs, charged: total };
  // One seed everywhere: the approved rankings, the pin and the baseline.
  const files = readFiles(!!lookup);
  if (sha(files['rank.js']) !== sha(SEED)) throw new Error('Seed changed since load');
  record.pinned = pin(record, files);
  validate('Freeze', record);
  try {
    Deno.writeTextFileSync(join(store, `${experiment}.frozen`), JSON.stringify(record), { createNew: true, mode: 0o600 });
  } catch (error) {
    if (error instanceof Deno.errors.AlreadyExists) throw new Error('A ranking is already frozen');
    throw error;
  }
  return record;
}

function frozen(store, experiment) {
  try {
    const path = join(store, `${experiment}.frozen`);
    privateEntry(path, false);
    const record = JSON.parse(Deno.readTextFileSync(path));
    validate('Freeze', record);
    separate(record.development, record.audit);
    return record.experiment === experiment ? record : null;
  } catch { return null; }
}

// Run the ranking in a fresh native sandbox, staged from the bytes read once.
// The digest is checked again on the staged ranking, the one the worker reads.
// Returns the rows, the candidate's own failure (an error, a timeout, a kill or
// garbage output) or null when the sandbox could not start.
export function rank(files, bytes, digest, inputs, limit) {
  const root = Deno.makeTempDirSync({ dir: '/private/tmp' });
  try {
    const src = join(root, 'src'), scratch = join(root, 'scratch'), native = join(root, 'native');
    for (const dir of [src, scratch, native]) Deno.mkdirSync(dir);
    Deno.writeFileSync(join(src, 'rank-worker.js'), files['rank-worker.js']);
    for (const name of ['native.sh', 'native.sb']) Deno.writeFileSync(join(native, name), files[name]);
    Deno.writeFileSync(join(scratch, 'rank.js'), bytes, { mode: 0o400 });
    Deno.writeTextFileSync(join(scratch, 'inputs.json'), JSON.stringify(inputs));
    if (sha(Deno.readFileSync(join(scratch, 'rank.js'))) !== digest) throw new Error('Ranking changed at use');
    let out;
    try {
      out = new Deno.Command('gtimeout', {
        args: ['-s', 'KILL', String(limit), '/bin/sh', join(native, 'native.sh'), src, scratch, 'rank-worker.js'],
        stdin: 'null', stdout: 'piped', stderr: 'null',
      }).outputSync();
    } catch { return null; }
    if (!out.success) return { error: 'candidate' };
    try { return JSON.parse(new TextDecoder().decode(out.stdout)); } catch { return { error: 'candidate' }; }
  } finally { Deno.removeSync(root, { recursive: true }); }
}

// A gate counts only if it fails the parent and passes the known repair.
export const detects = (defect, checks) => Array.isArray(checks) && checks.length > 0 &&
  trial(defect.parent, {}, checks).independent === false && trial(defect.parent, defect.repair, checks).verdict === 'verified';

// The candidate supplies only an order. The controller edits the first path and
// its own gate decides. Both arms run through the sandbox, so both pay its cost
// and the noise includes it. A ranking that errors, hangs or changes the paths
// has failed. A gate that cannot show the defect, or a sandbox that cannot
// start, leaves the pair incomplete.
function attempt(files, defect, arm, bytes, digest, checks, limit) {
  let result = { visible: false, independent: null, verdict: 'inconclusive' }, ranked = null;
  if (detects(defect, checks)) {
    const out = arm === 'baseline' ? rank(files, files['rank.js'], sha(files['rank.js']), [defect.paths], limit)
      : rank(files, bytes, digest, [defect.paths], limit);
    if (out === null) ranked = undefined;
    else ranked = permutation(defect.paths, out?.[0]) ? out[0] : null;
    if (ranked !== undefined) {
      result = ranked === null ? { visible: false, independent: false, verdict: 'rejected' } :
        trial(defect.parent, ranked[0] === defect.owner ? defect.repair : {}, checks);
    }
  }
  return { ...result, ranked, tokens: 0 };
}

const spread = runs => Math.max(...runs) - Math.min(...runs);

// Open the frozen audit once and report only counts and ids. Every family is
// checked first, then marked spent in sorted order before any answer is read, so
// a loss, an error or a kill leave the audit used, and a refusal spends nothing.
// A marker written before a concurrent stop stays. Use one store for a
// controller: someone who can write it can delete the markers or copy it.
export function audit({ store, experiment, ranking, lookup, trial, gate, trace = () => {}, now = () => performance.now(), limit = 5 }) {
  privateStore(store);
  if (!ID.test(experiment)) throw new Error('Invalid experiment');
  const record = frozen(store, experiment);
  const files = readFiles(!!record?.lookup);
  const read = path => { try { return Deno.readFileSync(path); } catch { return null; } };
  const bytes = read(ranking);
  // The lookup is read once. Both arms stage these bytes and check them again.
  const fixed = record?.lookup ? (lookup ? read(lookup) : null) : null;
  const probe = rank(files, files['rank.js'], sha(files['rank.js']), [['a.cue', 'b.cue']], limit);
  const base = {
    frozen: !!record,
    unchanged: !!record && !!bytes && sha(bytes) === record.ranking && pin(record, files) === record.pinned &&
      !!trial === !!record.lookup &&
      (!record.lookup || (!!fixed && sha(fixed) === record.lookup && !!trial.baseline && sha(trial.baseline) === record.baseline)) &&
      JSON.stringify(spent(store, experiment, 'development').total) === JSON.stringify(record.charged),
    gated: typeof gate === 'function',
    sandboxed: JSON.stringify(probe) === '[["a.cue","b.cue"]]',
  };
  const ready = Object.values(base).every(Boolean);
  const families = record ? [...new Set(record.audit.map(id => DEFECTS[id].family))].sort() : [null];
  const blocked = family => family !== null &&
    (exists(spentFamily(store, family)) || exists(developedFamily(store, family)));
  const used = new Set(families.filter(blocked));
  const keyOf = family => family === null ? 0 : Object.values(DEFECTS).findIndex(defect => defect.family === family) + 1;
  const row = (family, to, unused) => trace({ machine: 'audit', key: keyOf(family), from: 'empty', to, at: 0,
    event: 'open', payload: { ...base, unused } });
  let open = ready && !used.size;
  if (open) {
    for (const family of families) {
      try {
        Deno.writeTextFileSync(spentFamily(store, family), '', { createNew: true, mode: 0o600 });
        row(family, 'retired', true);
      } catch (error) {
        if (!(error instanceof Deno.errors.AlreadyExists)) throw error;
        used.add(family);
        row(family, 'refused', false);
        open = false;
        break;
      }
    }
  } else if (!ready) {
    for (const family of families) row(family, 'refused', !used.has(family));
  } else {
    for (const family of families.filter(used.has.bind(used))) row(family, 'refused', false);
  }
  if (!open) {
    const failed = new Set(Object.keys(base).filter(key => !base[key]));
    if (used.size) failed.add('unused');
    throw new Error(`Audit refused: ${['frozen', 'unchanged', 'gated', 'sandboxed', 'unused'].filter(key => failed.has(key)).join(', ')}`);
  }

  const ids = record.audit;
  const runs = { baseline: {}, candidate: {} };
  for (const { defect, arm } of schedule(ids, record.repetitions)) {
    const reservation = reserve(store, experiment, 'audit');
    const start = now();
    let result;
    try {
      result = (trial?.attempt ?? attempt)(files, DEFECTS[defect], arm, bytes, record.ranking, gate(defect), limit,
        fixed && { bytes: fixed, digest: record.lookup });
    } catch (error) {
      const elapsedMs = Math.floor(now() - start);
      reservation.settle({ tokens: 0, elapsedMs: Number.isSafeInteger(elapsedMs) && elapsedMs > 0 ? elapsedMs : 0 });
      throw error;
    }
    result.elapsedMs = Math.max(0, Math.floor(now() - start));
    reservation.settle(result);
    (runs[arm][defect] ??= []).push(result);
  }
  const agree = list => list.every(run => run.verdict === list[0].verdict && run.independent === list[0].independent &&
    JSON.stringify(run.ranked) === JSON.stringify(list[0].ranked));
  const unstable = ids.filter(id => !agree(runs.baseline[id]) || !agree(runs.candidate[id]));
  const noiseMs = Math.max(...ids.map(id => spread(runs.baseline[id].map(run => run.elapsedMs))));
  const summary = arm => Object.fromEntries(ids.map(id => unstable.includes(id) ? [id, { verdict: 'inconclusive' }] :
    [id, { ...runs[arm][id][0], elapsedMs: median(runs[arm][id].map(run => run.elapsedMs)) }]));
  const result = compare(ids, summary('baseline'), summary('candidate'), Math.max(record.minimumMs, noiseMs));
  // A saving no larger than the noise is not a difference.
  if (result.savedMs !== undefined && Math.abs(result.savedMs) <= noiseMs) result.verdict = 'inconclusive';
  const report = { experiment, ranking: record.ranking, ...(record.lookup ? { lookup: record.lookup, baseline: record.baseline } : {}),
    ...result, unstable, noiseMs,
    order: schedule(ids, record.repetitions), usage: spent(store, experiment).total };
  validate('Audit', report);
  Deno.writeTextFileSync(join(store, `${experiment}.report`), JSON.stringify(report), { createNew: true, mode: 0o600 });
  return report;
}
