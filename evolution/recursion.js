import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { separate } from './audit.js';
import { compare } from './compare.js';
import { privateEntry, privateStore, validate } from './experiment.js';

// The gate and the decision for the recursive comparison. Nothing here runs an
// improver, calls a model or reads a subscription, and no comparison has run.
// OpenEvolve does not yet choose which failures GEPA sees.
const ID = /^[a-z][a-z0-9-]{0,63}$/;

// What makes an origin "live": a witness that a real, metered, approved run
// produced the record. Nothing today can write one, because the design's
// admission requirements are not met, so no witness exists and the gate always
// refuses. A record cannot vouch for itself: `origin` is only a claim.
export const liveWitness = () => false;

function read(store, experiment, kind, type) {
  try {
    const path = join(store, `${experiment}.${kind}`);
    privateEntry(path, false);
    const bytes = Deno.readFileSync(path);
    const record = JSON.parse(new TextDecoder().decode(bytes));
    validate(type, record);
    return record.experiment === experiment ? { record, bytes } : null;
  } catch { return null; }
}

// A useful change is a fixed improver's report in the store that earned review: an
// audit of fixes with at least one gain and no loss, or a verdict on review findings,
// whose record allows a review only when every condition of the pass rule holds.
function useful(store, experiment) {
  const found = read(store, experiment, 'useful', 'Useful');
  const report = read(store, experiment, 'report', 'Audit') ?? read(store, experiment, 'report', 'Verdict');
  if (!found || !report || createHash('sha256').update(report.bytes).digest('hex') !== found.record.report) return null;
  const { verdict, conditions, gained, lost, incomplete, rejected } = report.record;
  if (conditions) return verdict === 'review' ? found.record : null;
  return verdict === 'review' && gained.length > 0 && !lost.length && !incomplete.length && !rejected.length ? found.record : null;
}

// Opens only for a useful change of live origin and an approved cap. Each
// refusal names what was missing and spends nothing.
export function gate({ store, experiment, witness = liveWitness }) {
  privateStore(store);
  if (!ID.test(experiment)) throw new Error('Invalid experiment');
  const change = useful(store, experiment);
  const cap = read(store, experiment, 'cap', 'Cap')?.record ?? null;
  const failed = [];
  if (!change) failed.push('useful');
  if (!cap) failed.push('cap');
  if (change && !(change.origin === 'live' && witness(change) === true)) failed.push('live');
  if (failed.length) throw new Error(`Recursion refused: ${failed.join(', ')}`);
  return { change, cap };
}

// Always the real witness: only a check may pass another one, to gate().
export function startEditable({ run, store, experiment }) {
  return run(gate({ store, experiment, witness: liveWitness }));
}

const KEYS = ['attempts', 'tokens', 'elapsedMs'];
const natural = value => KEYS.every(key => Number.isSafeInteger(value?.[key]) && value[key] >= 0);
const total = (...parts) => Object.fromEntries(KEYS.map(key => [key, parts.reduce((sum, part) => sum + part[key], 0)]));
const same = (a, b) => KEYS.every(key => a[key] === b[key]);

// Equal allowed budgets, every inner run and the editable arm's own rewrite
// charged, nothing unknown and nothing over the allowance.
function budget({ fixed, editable }) {
  const arms = [fixed, editable];
  const valid = arm => ['allowed', 'outer', 'inner', 'rewrite', 'charged'].every(name => natural(arm?.[name])) &&
    arm.unknown === 0;
  if (!arms.every(valid)) return 'incomplete';
  if (KEYS.some(key => fixed.rewrite[key])) return 'rewrite';
  if (!same(fixed.allowed, editable.allowed)) return 'unequal';
  if (!arms.every(arm => same(arm.charged, total(arm.outer, arm.inner, arm.rewrite)))) return 'uncharged';
  return arms.every(arm => KEYS.every(key => arm.charged[key] <= arm.allowed[key])) ? null : 'over';
}

// One comparison: the planned audit defects, a run per arm as the audit
// records them, and each arm's accounting.
function judge(name, { development, audit, fixed, editable, minimumMs, noiseMs, budgets }) {
  try { separate(development, audit); } catch { return [`${name}:overlap`]; }
  const fault = budget(budgets ?? {});
  if (fault) return [`${name}:${fault}`];
  // Measured noise comes with every comparison, and a saving within it is no difference.
  if (!Number.isSafeInteger(noiseMs) || noiseMs < 0) return [`${name}:incomplete`];
  const result = compare(audit, fixed ?? {}, editable ?? {}, minimumMs);
  const verdict = result.savedMs !== undefined && Math.abs(result.savedMs) <= noiseMs ? 'inconclusive' : result.verdict;
  return verdict === 'review' ? [] : [`${name}:${verdict}`];
}

// Keep the fixed process unless the editable one wins both comparisons. The
// same-start comparison needs at least two independent runs, all won. A result
// on synthetic inputs checks the contract and is never evidence that recursion helps.
export function decide({ whole, start, synthetic = true }) {
  const reasons = [...judge('whole', whole ?? {})];
  // A defect learned on in one comparison is not audited in the other.
  const ids = (a, b) => [...new Set([...(Array.isArray(a) ? a : []), ...(Array.isArray(b) ? b : [])])];
  try { separate(ids(whole?.development, start?.development), ids(whole?.audit, start?.audit)); } catch { reasons.push('overlap'); }
  // Array.from visits the holes of a sparse array.
  const runs = Array.isArray(start?.runs) ? Array.from(start.runs) : [];
  if (runs.length < 2 || runs.some(run => typeof run?.seed !== 'string' || !ID.test(run.seed)) ||
      new Set(runs.map(run => run.seed)).size !== runs.length) reasons.push('start:runs');
  else runs.forEach((run, i) => reasons.push(...judge(`start${i}`, { ...run, development: start.development, audit: start.audit })));
  return { verdict: reasons.length ? 'keep' : 'review', reasons, synthetic };
}

// A branching archive per arm. A branch descends from its own arm only, and an
// entry holds an id, a parent, a digest and a development score. Audit data has no field.
export function archive() {
  const arms = { fixed: new Map(), editable: new Map() };
  const own = arm => { if (!Object.hasOwn(arms, arm)) throw new Error('Unknown arm'); return arms[arm]; };
  return {
    put(arm, entry) {
      const branches = own(arm);
      const keys = Object.keys(entry ?? {}).sort().join();
      if (keys !== 'development,digest,id,parent' || typeof entry.id !== 'string' || !ID.test(entry.id) ||
          typeof entry.digest !== 'string' || !/^[0-9a-f]{64}$/.test(entry.digest) ||
          !Number.isFinite(entry.development) || branches.has(entry.id) ||
          (entry.parent !== null && !branches.has(entry.parent))) throw new Error('Invalid archive entry');
      branches.set(entry.id, { ...entry });
    },
    get(arm, id) {
      const entry = own(arm).get(id);
      if (!entry) throw new Error('Unknown entry');
      return { ...entry };
    },
  };
}
