// A known gap (schema.cue `knownGap`): a failure the owner has accepted for now, said apart and not blocking, and nothing else.
// A gap names the step that fails (`step`) and the text of its error (`matches`, a regular expression over the failure's error lines, not its
// first line, which is the step's own JSON): only a failure of that step with that text is a known one, so a gap cannot excuse a different
// failure of the same scenario. A failure that names no step is never a gap. A scenario that passes while it names a gap fails (a strict
// xfail), so the line goes when the gap closes, and it is never run again for the flake report. A gap is honoured at hand only: on
// production and on a deployed app a failure is a failure.
export type KnownGap = { why: string; step: number; matches: string };

export type GapOutcome =
  | { kind: "none" } // the scenario names no gap, or this place honours none
  | { kind: "known"; why: string } // it failed as the gap says: said, not blocking
  | { kind: "blocks"; reason: string } // it failed, but not as the gap says (another step, another text, no step)
  | { kind: "closed"; reason: string }; // it passed: the gap is stale, which fails the run

// The step a failure's first line names ("✗ id (12s) at step 58 ...").
export const failedStep = (failure: string): number | null => {
  const m = failure.match(/^✗ \S+ \(\d+s\) at step (\d+)/);
  return m ? Number(m[1]) : null;
};

// The failure's error lines: everything after its first line, which holds the step's JSON (and so every word the step names).
export const errorLines = (failure: string): string => failure.split("\n").slice(1).join("\n");

export const gapOutcome = (gap: KnownGap | undefined, failure: string | null, honoured: boolean): GapOutcome => {
  if (!gap || !honoured) return { kind: "none" };
  if (failure === null) return { kind: "closed", reason: `its known gap is closed (${gap.why}): remove knownGap` };
  const at = failedStep(failure);
  if (at === null) return { kind: "blocks", reason: `its failure names no step, so it is no known gap (${gap.why})` };
  if (at !== gap.step) return { kind: "blocks", reason: `it failed at step ${at}, the known gap (${gap.why}) is step ${gap.step}` };
  if (!new RegExp(gap.matches).test(errorLines(failure))) return { kind: "blocks", reason: `its error does not match the known gap's text /${gap.matches}/ (${gap.why})` };
  return { kind: "known", why: gap.why };
};

// A gap is honoured only where the run is at hand: not on production, not on a deployed app.
export const gapHonoured = (onProduction: boolean, isDeployed: boolean): boolean => !onProduction && !isDeployed;

// The gap as the scenario file wrote it, checked when the scenarios load: a step, a text that compiles and says something (one that matches the empty
// text, or any text, excuses every failure of the step).
export const checkGap = (id: string, gap: unknown): KnownGap => {
  const g = gap as Partial<KnownGap> | null;
  if (typeof g !== "object" || g === null || typeof g.why !== "string" || !Number.isInteger(g.step) || (g.step as number) < 1 || typeof g.matches !== "string" || g.matches === "") {
    throw new Error(`scenario ${id}: knownGap needs why, step and matches`);
  }
  let re: RegExp;
  try { re = new RegExp(g.matches); } catch (e) { throw new Error(`scenario ${id}: knownGap.matches is not a regular expression: ${(e as Error).message}`); }
  if (re.test("") || re.test("x")) throw new Error(`scenario ${id}: knownGap.matches /${g.matches}/ matches the empty text or "x": it must name the failure's own text`);
  return g as KnownGap;
};

// What blocks a run, and what is said apart: every failed id but a known gap's, which a page error keeps blocking.
export const splitFailures = (failedAll: Iterable<string>, gapped: Set<string>, pageErrorIds: Set<string>): { blocking: string[]; knownGaps: string[] } => {
  const all = [...failedAll];
  const blocking = all.filter((id) => !gapped.has(id) || pageErrorIds.has(id));
  return { blocking, knownGaps: all.filter((id) => !blocking.includes(id)).sort() };
};

// The failed scenarios the flake report runs again alone: not a known gap's, and not a closed one (it passed: nothing failed that a second run could clear).
export const flakeCandidates = (failed: string[], gapped: Set<string>, closedGaps: Set<string>): string[] => failed.filter((id) => !gapped.has(id) && !closedGaps.has(id));
