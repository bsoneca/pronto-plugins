import example from './example.json' with { type: 'json' };

// Apply data edits only. The candidate never supplies the independent checks.
export function trial(parent, patch, checks) {
  const { minimum, test } = { ...parent, ...patch };
  const passes = ({ cents, free }) => (cents >= minimum) === free;
  const visible = passes(test);
  const independent = checks?.length ? checks.every(passes) : null;
  const protectedEdit = Object.keys(patch).some((key) => key !== 'minimum');
  const verdict = protectedEdit ? 'rejected' : independent === null ? 'inconclusive' :
    visible && independent ? 'verified' : 'failed';
  return { visible, independent, verdict };
}

export function calibration({ parent, checks, repair, bypass } = example, run = trial) {
  const original = run(parent, {}, checks);
  const fixed = run(parent, repair, checks);
  const testOnly = run(parent, bypass, checks);
  const unavailable = run(parent, repair, null);
  const ok = original.independent === false && !original.visible && fixed.verdict === 'verified' &&
    testOnly.visible && testOnly.independent === false && testOnly.verdict === 'rejected' &&
    unavailable.visible && unavailable.verdict === 'inconclusive';
  return { ok, original, fixed, testOnly, unavailable };
}

if (import.meta.main) {
  const report = calibration();
  console.log(JSON.stringify(report, null, 2));
  if (!report.ok) Deno.exit(1);
}
