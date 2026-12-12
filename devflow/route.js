// Which lane a small, mechanical issue goes to (the factory lane): pure, and beside flow.js on purpose —
// flow.js, spec.ts, plane.ts, workflow.json and board/board.ts are baked into the factory's controller
// image (factory/sandbox/controller/Dockerfile), and a change to one of them changes the image hash and
// makes `submit` refuse until the image is rebuilt and re-pinned (factory/imagehash.ts). This file is not
// baked, so it can change freely.
//
// `routeOf(issue, cfg)` answers `{lane: "factory" | null, why}`: the factory lane when every arm holds,
// else null with the first arm that fails. `issue` is `{modules (every module of the issue; or `module`, one), priority ("P0".."P3" or "none"), labels
// (the board's label names), title, bug, feature}`; `cfg` is the flow's factory block (schema.cue) or
// undefined, and a block left short of a field takes the schema's default for it.

/** The schema's defaults (devflow/schema.cue `factory`), for a block read short of a field. */
const DEFAULTS = { lanes: 0, modules: [], label: "factory", optOut: "no-factory", bugs: ["P3"], titles: ["^Remove flag ", "^Retire flag ", "^Rename "] };

/** Whether an issue's title matches one of `patterns` (each a RegExp on the trimmed title); a pattern
 * that is not a valid RegExp matches nothing rather than throwing. */
function titleHit(title, patterns) {
  const t = String(title ?? "").trim();
  for (const p of patterns ?? []) {
    try {
      if (new RegExp(p).test(t)) return p;
    } catch { /* no pattern that is not a RegExp routes anything */ }
  }
  return null;
}

/** The lane an issue goes to: the factory's (`"factory"`) when it is small, mechanical and of a chosen
 * module — every arm below holds — else null (the issue keeps its own lane: the engineer's, from
 * flow.js laneOf), with `why` naming the first arm that fails. The arms, in order: the flow has a factory
 * block with slots (`lanes` above 0); the issue's modules are all among `cfg.modules`; it is no feature (a
 * feature keeps the engineer's reserved slots); it carries no `cfg.optOut` label; it is no P0 or P1 (those
 * start past the slots); and it is asked for — it carries the `cfg.label` label, or it is a bug at a
 * `cfg.bugs` priority, or its title matches one of `cfg.titles` (RegExps). */
export function routeOf(issue, cfg) {
  const c = { ...DEFAULTS, ...(cfg ?? {}) };
  if (!cfg) return { lane: null, why: "the flow names no factory lane" };
  if (!(c.lanes > 0)) return { lane: null, why: "factory lanes are 0" };
  // Every module of the issue is one the factory takes (flow.js laneOf looks at every module too): an issue that also touches another module keeps its own lane.
  const mods = issue.modules ?? (issue.module === undefined ? [] : [issue.module]);
  const out = mods.find((m) => !(c.modules ?? []).includes(m));
  if (mods.length === 0 || out !== undefined) return { lane: null, why: `${out ?? "?"} is no factory module` };
  if (issue.feature) return { lane: null, why: "a feature keeps the engineer's reserved slots" };
  if ((issue.labels ?? []).includes(c.optOut)) return { lane: null, why: `it carries ${c.optOut}` };
  if (issue.priority === "P0" || issue.priority === "P1") return { lane: null, why: `${issue.priority} starts past the slots` };
  if ((issue.labels ?? []).includes(c.label)) return { lane: "factory", why: `it carries the ${c.label} label` };
  if (issue.bug && (c.bugs ?? []).includes(issue.priority)) return { lane: "factory", why: `a ${issue.priority} bug` };
  const hit = titleHit(issue.title, c.titles);
  if (hit) return { lane: "factory", why: `its title matches ${hit}` };
  return { lane: null, why: "no label, no bug at a factory priority, no matching title" };
}