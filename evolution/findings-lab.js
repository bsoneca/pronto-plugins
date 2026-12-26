import { createHash } from 'node:crypto';
import { begin, evaluate, pilot } from './findings-audit.js';
import { reserve } from './audit.js';

// A synthetic study for the checks. The engineer is a closed rule: it stops making a
// mistake when the instruction names it. Nothing here shows that any wording helps.
export const sha = text => createHash('sha256').update(text).digest('hex');
export const REVIEWER = sha('reviewer'), BASELINE = 'Build on a branch and follow AGENTS.md.';
const MISTAKES = { errors: ['swallow', 'loadUnits drops the error'], tests: ['able to fail', 'the case passes on a broken build'] };
export const DEVELOPMENT = { alpha: ['errors', 'tests'], beta: ['errors'], gamma: ['tests'], delta: [] };
export const FINALIST = `${BASELINE} Never swallow an error. Make every test able to fail.`;
export const usage = { tokens: 10, elapsedMs: 5 };

export const reading = (...texts) => ({ reviewer: REVIEWER, findings: texts.map(text => ({ priority: 'P2', text })) });
export const reviews = (...texts) => [reading(...texts), reading(...texts)];
// Two notes stay whatever the instruction says, so a perfect text still scores above zero.
const NOTES = ['a name repeats its type', 'the comment restates the code'];
export function engineer(id, instruction) {
  const left = DEVELOPMENT[id].filter(mistake => !instruction.includes(MISTAKES[mistake][0])).map(mistake => `${MISTAKES[mistake][1]} in ${id}-unit.cue`);
  return { outcome: 'passed', reviews: reviews(...left, ...NOTES), usage };
}

export function prepare(store, experiment, change = {}) {
  const study = { experiment, reviewer: REVIEWER, seed: sha(experiment), baseline: sha(BASELINE), runs: 2, maxAttempts: 40, maxLength: 400,
    expiresMs: Date.now() + 3600000, development: Object.keys(DEVELOPMENT).map(id => ({ id, app: 'bonk', family: `${experiment}-${id}` })), ...change };
  begin(store, study);
  for (const { id, family } of study.development) for (let i = 0; i < 3; i++) reserve(store, experiment, 'development', id, family).settle(usage);
  pilot(store, experiment, { rulings: {}, changes: study.development.map(({ id }) => ({ id, start: reviews(...NOTES, 'the start leaves a gap'),
    runs: Array.from({ length: 3 }, () => { const { outcome, reviews } = engineer(id, BASELINE); return { outcome, reviews }; }) })) });
  return study;
}

// The lab worker's door to the synthetic study, as skill.js is to the lookup's.
if (import.meta.main) {
  const [command] = Deno.args;
  const run = { prepare: ({ store, experiment }) => prepare(store, experiment).development.map(({ id }) => id),
    evaluate: ({ store, experiment, instruction, ids }) => evaluate({ store, experiment, instruction, ids, baseline: BASELINE, run: engineer }) }[command];
  if (!run) { console.error('usage: findings-lab.js prepare|evaluate < request.json'); Deno.exit(2); }
  console.log(JSON.stringify(run(JSON.parse(await new Response(Deno.stdin.readable).text()))));
}
