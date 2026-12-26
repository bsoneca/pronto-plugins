export function median(times) {
  times.sort((a, b) => a - b);
  const mid = Math.floor(times.length / 2);
  return times.length % 2 ? times[mid] : (times[mid - 1] + times[mid]) / 2;
}

// The controller supplies the planned defects, even when both attempts are missing.
export function compare(defects, baseline, candidate, minimumMs) {
  const gained = [], lost = [], incomplete = [], rejected = [], retained = [];
  const complete = (run) => typeof run?.independent === 'boolean' &&
    (run.verdict === 'verified' ? run.independent : ['failed', 'rejected'].includes(run.verdict));
  for (const id of defects) {
    const before = baseline[id], after = candidate[id];
    if (after?.verdict === 'rejected') rejected.push(id);
    if (!complete(before) || before.verdict === 'rejected' || !complete(after)) {
      incomplete.push(id);
      continue;
    }
    if (before.verdict === 'verified') {
      if (after.verdict === 'verified') retained.push(id);
      else lost.push(id);
    } else if (after.verdict === 'verified') gained.push(id);
  }

  const result = { gained, lost, incomplete, rejected, retained, verdict: 'inconclusive' };
  if (incomplete.length) return result;
  if (lost.length || rejected.length) return { ...result, verdict: 'keep' };
  if (gained.length) return { ...result, verdict: 'review' };
  if (!retained.length || !Number.isFinite(minimumMs) || minimumMs <= 0) return result;

  const times = (runs) => retained.map((id) => runs[id].elapsedMs);
  const before = times(baseline), after = times(candidate);
  if (![...before, ...after].every((ms) => Number.isFinite(ms) && ms >= 0)) return result;
  const savedMs = median(before) - median(after);
  const verdict = savedMs >= minimumMs ? 'review' : savedMs <= -minimumMs ? 'keep' : 'inconclusive';
  return { ...result, savedMs, verdict };
}
