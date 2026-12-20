// Edges point from a consumer to its inputs. A verified output
// cuts only the path through that output, never a direct read of its source.
export function impact(before, now, tests, mandatory = []) {
  const reverse = new Map();
  const queue = [];
  const cause = new Map();
  function mark(id, from) {
    if (cause.has(id)) return;
    cause.set(id, from);
    queue.push(id);
  }
  const ids = new Set([...Object.keys(before), ...Object.keys(now), ...tests]);
  const cut = new Set();
  for (const id of ids) {
    const a = Object.hasOwn(before, id) && before[id];
    const b = Object.hasOwn(now, id) && now[id];
    const inputs = new Set([...(a?.inputs ?? []), ...(b?.inputs ?? [])]);
    for (const input of inputs) {
      if (!reverse.has(input)) reverse.set(input, []);
      reverse.get(input).push(id);
      if (!Object.hasOwn(before, input) || !Object.hasOwn(now, input)) mark(input, null);
    }
    if (!a || !b || typeof b.hash !== 'string' || !b.hash || a.hash !== b.hash ||
        a.output !== b.output || JSON.stringify(a.inputs) !== JSON.stringify(b.inputs)) mark(id, null);
    else if (b.output === true) cut.add(id);
  }
  for (const id of mandatory) mark(id, null);
  // A visited set also covers cycles: the first path is a shortest reason.
  for (const input of queue) {
    for (const id of reverse.get(input) ?? []) if (!cut.has(id)) mark(id, input);
  }
  const run = [], skip = [], why = Object.create(null);
  for (const id of tests) {
    if (!cause.has(id)) { skip.push(id); continue; }
    run.push(id);
    const path = [];
    for (let at = id; at != null; at = cause.get(at)) path.push(at);
    why[id] = path.reverse();
  }
  return { run, skip, why };
}

// Local records can come from different runs. Share an asset node only for
// the same baseline, and compare every baseline against today's served bytes.
export function scenarioInputs({ scenarios, records, steps, assetsNow, backendNow, sqlNow }, mandatory = []) {
  const before = Object.create(null), now = Object.create(null);
  const ids = scenarios.map(s => s.id);
  for (const id of ids) {
    const record = records[id];
    if (!record) continue;
    const inputs = [];
    if (sqlNow) {
      for (const [kind, previous, current] of [['backend', record.backend, backendNow], ['SQL', record.sql, sqlNow[id]]]) {
        const key = `${kind} ${JSON.stringify([previous, current])}`;
        inputs.push(key);
        before[key] = { hash: previous };
        now[key] = { hash: current };
      }
    }
    for (const [path, hash] of Object.entries(record.assets ?? {})) {
      const key = `asset ${JSON.stringify([record.commit ?? hash, path])}`;
      inputs.push(key);
      if (before[key] && before[key].hash !== hash) before[key].hash = null;
      else before[key] = { hash };
      now[key] = { hash: assetsNow?.[path] };
    }
    before[id] = { hash: record.steps, inputs };
    now[id] = { hash: steps[id], inputs };
  }
  return impact(before, now, ids, mandatory);
}

// An absent outcome is not a pass. Only a real execution can verify a hit.
export function compare(plan, outcomes) {
  const missed = [], unknown = [], changed = [];
  for (const id of plan.skip) {
    const outcome = Object.hasOwn(outcomes, id) && outcomes[id];
    if (outcome === 'fail') missed.push(id);
    else if (outcome === 'changed') changed.push(id);
    else if (outcome !== 'pass') unknown.push(id);
  }
  return { missed, changed, unknown };
}
