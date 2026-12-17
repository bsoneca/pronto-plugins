import { impact } from '../impact.js';
import { rehearsalPlan } from './select.ts';

// Keep the rehearsal's full-run policy, migration and SQL decisions. Also
// invalidate a served asset that changed without a recognized client diff.
export function scenarioImpact(input) {
  const policy = rehearsalPlan(input);
  const before = Object.create(null), now = Object.create(null);
  const ids = input.scenarios.map(s => s.id);
  for (const id of ids) {
    const record = input.records[id];
    if (!record) continue;
    const inputs = [];
    for (const [path, hash] of Object.entries(record.assets ?? {})) {
      // Historical ledgers need not have the same base, even for a shared URL.
      const key = `asset ${JSON.stringify([record.commit, path])}`;
      inputs.push(key);
      if (before[key] && before[key].hash !== hash) before[key].hash = null;
      else before[key] = { hash };
      now[key] = { hash: input.assetsNow?.[path] };
    }
    before[id] = { hash: record.steps, inputs };
    now[id] = { hash: input.steps[id], inputs };
  }
  const plan = impact(before, now, ids, policy.run);
  for (const id of policy.run) plan.why[id] = [policy.why[id], id];
  return { ...plan, full: policy.full };
}
