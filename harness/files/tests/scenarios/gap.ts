// A known gap (schema.cue `knownGap`): a failure the owner has accepted for now, said apart and not blocking, and nothing else.
// Only a failure of the step the gap names (`step`) whose text matches (`matches`, a regular expression over the whole failure) is
// a known one; any other failure of the scenario blocks. A scenario that passes while it names a gap fails (a strict xfail), so
// the gap is removed when it closes. A gap is honoured at hand only: on production and on a deployed app a failure is a failure.
export type KnownGap = { why: string; step?: number; matches?: string };

export type GapOutcome =
  | { kind: "none" } // the scenario names no gap, or this place honours none
  | { kind: "known"; why: string } // it failed as the gap says: said, not blocking
  | { kind: "blocks"; reason: string } // it failed, but not as the gap says (another step, another text)
  | { kind: "closed"; reason: string }; // it passed: the gap is stale, which fails the run

// The step a failure's first line names ("✗ id (12s) at step 58 ...").
export const failedStep = (failure: string): number | null => {
  const m = failure.match(/^✗ \S+ \(\d+s\) at step (\d+)/);
  return m ? Number(m[1]) : null;
};

export const gapOutcome = (gap: KnownGap | undefined, failure: string | null, honoured: boolean): GapOutcome => {
  if (!gap || !honoured) return { kind: "none" };
  if (failure === null) return { kind: "closed", reason: `its known gap is closed (${gap.why}): remove knownGap` };
  const at = failedStep(failure);
  if (gap.step !== undefined && at !== gap.step) return { kind: "blocks", reason: `it failed at step ${at ?? "?"}, the known gap (${gap.why}) is step ${gap.step}` };
  if (gap.matches !== undefined && !new RegExp(gap.matches).test(failure)) return { kind: "blocks", reason: `its failure does not match the known gap's text /${gap.matches}/ (${gap.why})` };
  return { kind: "known", why: gap.why };
};

// A gap is honoured only where the run is at hand: not on production, not on a deployed app.
export const gapHonoured = (onProduction: boolean, isDeployed: boolean): boolean => !onProduction && !isDeployed;

// What blocks a run, and what is said apart: every failed id but a known gap's, which a page error keeps blocking.
export const splitFailures = (failedAll: Iterable<string>, gapped: Set<string>, pageErrorIds: Set<string>): { blocking: string[]; knownGaps: string[] } => {
  const all = [...failedAll];
  const blocking = all.filter((id) => !gapped.has(id) || pageErrorIds.has(id));
  return { blocking, knownGaps: all.filter((id) => !blocking.includes(id)).sort() };
};
