import { scenarioInputs } from '../impact.js';
import { rehearsalPlan } from './select.ts';

// Keep the rehearsal's full-run policy, migration and SQL decisions. Also
// invalidate a served asset that changed without a recognized client diff.
export function scenarioImpact(input) {
  const policy = rehearsalPlan(input);
  const plan = scenarioInputs(input, policy.run);
  for (const id of policy.run) plan.why[id] = [policy.why[id], id];
  return { ...plan, full: policy.full };
}
