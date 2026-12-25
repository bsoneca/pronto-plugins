import { join } from 'node:path';
import { APPROVED, audit, DEFECTS, detects, freeze, permutation, rank, readFiles, reserve, sha, spent } from './audit.js';
import { trial } from './calibrate.js';
import { privateEntry, privateStore } from './experiment.js';

// Trusted synthetic trial of one instruction. Nothing here reaches a model, and
// nothing writes an installed skill: the skill exists only as text in memory.
// Only the instruction text differs between arms. The lookup is the frozen
// ranking from the lookup trial, identical on both.
// Proposals and reflections are synthetic: only these texts are admitted, and
// the engineer reads exactly these rules. A real model's wording is not
// measured until live admission (docs/pronto-evolution.md).
export const RULES = {
  always: 'Always consult the lookup before editing.',
  never: 'Never consult the lookup.',
  generated: 'Consult the lookup only when the failing output is generated.',
};
export const APPROVED_INSTRUCTIONS = Object.values(RULES);
export const BASELINE = new TextEncoder().encode(RULES.always);
export const DEVELOPMENT = ['tax', 'rounding', 'fee', 'cap'];
// What the engineer reads in the request. The expected answer is not here.
const SYMPTOM = { shipping: 'generated', discount: 'generated', refund: 'handwritten',
  tax: 'generated', rounding: 'handwritten', fee: 'generated', cap: 'handwritten' };
const ID = /^[a-z][a-z0-9-]{0,63}$/;
const text = bytes => new TextDecoder().decode(bytes);

// The only thing an instruction decides: follow the lookup or not. Null means
// the text is outside the grammar.
export function consults(instruction, family) {
  const symptom = SYMPTOM[family];
  if (!APPROVED_INSTRUCTIONS.includes(instruction) || !symptom) return null;
  return instruction === RULES.always || (instruction === RULES.generated && symptom === 'generated');
}

// Both arms stage the frozen lookup and run it, so both pay its cost. The
// engineer edits the first path of the lookup or of the listing; the
// controller's own gate decides whether that fixes the defect.
export function attempt(files, defect, arm, bytes, _digest, checks, limit, lookup) {
  if (!lookup || sha(lookup.bytes) !== lookup.digest) throw new Error('Lookup differs from the frozen one');
  const consult = consults(arm === 'baseline' ? text(BASELINE) : text(bytes), defect.family);
  let result = { visible: false, independent: null, verdict: 'inconclusive' }, ranked;
  if (consult === null) {
    result = { visible: false, independent: false, verdict: 'rejected' };
    ranked = null;
  } else if (detects(defect, checks)) {
    const out = rank(files, lookup.bytes, lookup.digest, [defect.paths], limit);
    if (permutation(defect.paths, out?.[0])) {
      const edited = consult ? out[0][0] : defect.paths[0];
      ranked = [edited];
      result = trial(defect.parent, edited === defect.owner ? defect.repair : {}, checks);
    }
  }
  return { ...result, ranked, lookups: Number(!!consult), tokens: 0 };
}

export const skillTrial = { attempt, baseline: BASELINE };

// The first evaluation of an experiment records its lookup and attempt cap once.
// Later evaluations must match, so the lookup stays frozen while GEPA tunes, and
// only that lookup can freeze. A request cannot raise the cap.
const tuningFile = (store, experiment) => join(store, `${experiment}.tuning`);
export function tuning(store, experiment, lookup, maxAttempts) {
  const path = tuningFile(store, experiment), record = JSON.stringify({ lookup, maxAttempts });
  try {
    Deno.writeTextFileSync(path, record, { createNew: true, mode: 0o600 });
    // A cap that starts after attempts were spent would not bound them.
    if (spent(store, experiment, 'development').total.attempts) {
      Deno.removeSync(path);
      throw new Error('Development attempts exist before the tuning record');
    }
  } catch (error) {
    if (error.message === 'Development attempts exist before the tuning record') throw error;
    if (!(error instanceof Deno.errors.AlreadyExists)) throw error;
    privateEntry(path, false);
    if (Deno.readTextFileSync(path) !== record) throw new Error('Evaluation differs from the recorded tuning');
  }
}

export function freezeSkill(store, options) {
  if (!options.lookup) throw new Error('A skill trial needs a lookup');
  privateStore(store);
  try {
    const path = tuningFile(store, options.experiment);
    privateEntry(path, false);
    if (JSON.parse(Deno.readTextFileSync(path)).lookup !== sha(options.lookup)) throw new Error();
  } catch { throw new Error('Lookup differs from the one tuned on'); }
  return freeze(store, { ...options, baseline: BASELINE, approved: APPROVED_INSTRUCTIONS });
}
export const auditSkill = options => audit({ trial: skillTrial, ...options });

const CATEGORY = { verified: 'none', failed: 'unfixed', rejected: 'refused', inconclusive: 'unavailable' };

// Development evidence for the optimizer. Only development defects, from the
// pool above, are evaluated. An audit defect or family is refused. Every
// evaluation is a reservation, an instruction outside the approved texts is
// refused and still charged, and the attempts have a hard limit. A row holds
// the case id, a failure category and the lookup count. It never holds a
// check, an expected answer or a patch.
export function evaluate({ store, experiment, instruction, ids, lookup, maxAttempts, limit = 5 }) {
  privateStore(store);
  if (!ID.test(experiment) || typeof instruction !== 'string' || !Array.isArray(ids) || !ids.length ||
      !Number.isSafeInteger(maxAttempts) || maxAttempts < 1) throw new Error('Invalid evaluation');
  for (const id of ids) {
    if (!DEVELOPMENT.includes(id)) throw new Error('Not a development defect');
    try { Deno.lstatSync(join(store, `${DEFECTS[id].family}.spent`)); } catch (error) {
      if (error instanceof Deno.errors.NotFound) continue;
      throw error;
    }
    throw new Error('Not a development defect');
  }
  const bytes = Deno.readFileSync(lookup);
  if (!APPROVED.includes(text(bytes))) throw new Error('Lookup is not approved');
  const fixed = { bytes, digest: sha(bytes) };
  tuning(store, experiment, fixed.digest, maxAttempts);
  const files = readFiles(true);
  const rows = [];
  for (const id of ids) {
    if (spent(store, experiment, 'development').total.attempts >= maxAttempts) throw new Error('Attempt limit reached');
    const reservation = reserve(store, experiment, 'development', id);
    const start = performance.now();
    let result;
    try {
      result = attempt(files, DEFECTS[id], 'candidate', new TextEncoder().encode(instruction), null, DEFECTS[id].checks, limit, fixed);
    } finally { reservation.settle({ tokens: 0, elapsedMs: Math.max(0, Math.floor(performance.now() - start)) }); }
    rows.push({ id, failure: CATEGORY[result.verdict], lookups: result.lookups });
  }
  return rows;
}

// The finalist goes through freeze and the audit with the controller's own gate.
export function finish({ store, experiment, instruction, lookup, development, audit: ids, repetitions, minimumMs, trace }) {
  const dir = Deno.makeTempDirSync({ dir: '/private/tmp' });
  try {
    const ranking = join(dir, 'instruction.txt');
    Deno.writeTextFileSync(ranking, instruction);
    freezeSkill(store, { experiment, ranking: Deno.readFileSync(ranking), lookup: Deno.readFileSync(lookup),
      development, audit: ids, repetitions, minimumMs });
    return auditSkill({ store, experiment, ranking, lookup, gate: id => DEFECTS[id].checks, trace });
  } finally { Deno.removeSync(dir, { recursive: true }); }
}

// The lab worker's only door. It reads one request on stdin and prints one answer.
if (import.meta.main) {
  const [command] = Deno.args;
  const run = { evaluate, finish }[command];
  if (!run) { console.error('usage: skill.js evaluate|finish < request.json'); Deno.exit(2); }
  const request = JSON.parse(new TextDecoder().decode(await new Response(Deno.stdin.readable).arrayBuffer()));
  console.log(JSON.stringify(run({ ...request, trace: row => console.error(`audit: ${JSON.stringify(row)}`) })));
}
