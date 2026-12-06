// What if (change 4b of the flow metrics sprint), pure: one parameter of the policy moved on its own, the events it moves replayed, and change 3's functions
// (leadStages, machineStats) asked for the figures again. No rule is here: whether a run may start is the release machine's `top` (flow.js releaseState, through
// replay.js releaseInAt), whether an issue may start is flow.js nextReady (pullOrder and mayStart), what a pull request is in is the PR machine's, and the cap on
// Codex rounds is workflow_pr.cue's `roundCap`.
//
// Calibrate, then simulate, with the same engine. Each simulator first reads from the observed trace, under today's policy, what the policy does not decide (a run's
// lag after it was due, an issue's latency after the rule let it start); it then runs the policy again with the new value and keeps those. With today's value the second
// pass takes the same decisions at the same instants, so what it returns is its input: that identity is the oracle, held by the unit suite and by every `whatIfOf`
// (the figures of the observed events and of the events replayed at today's value are compared as JSON, tolerance zero). What the replay cannot know is kept as observed
// and counted, under fixed ids (devflow/stats.cue #WhatIfAssumption).
import { leadRows, machineStats, nextReady, pctOf, prMachine, reachedPrIds, releaseState, SAMPLE_FLOOR, staysOf, workflowJson } from "./flow.js";
import { cmp, isRunLine, isSpaced, releaseInAt, releasePrep, releaseReplay } from "./replay.js";

const DAY_MS = 86400000;
const MIN = 60000;
const toMs = (t) => (typeof t === "number" ? t : Date.parse(t));
const iso = (ms) => new Date(ms).toISOString();

// --- What `--whatif` accepts (held equal to stats.cue whatifParams by the unit suite) ---

/** The parameters, the lanes and the ranges `--whatif` takes: the CLI and the MCP tool both read the schema of their input from here. */
export function whatIfParams() {
  return {
    params: ["fixFirst", "gap", "slots", "rounds"],
    lanes: ["engineer", "SRE", "architect"],
    ranges: { gap: { min: 10, max: 1440 }, slots: { min: 0, max: 50 }, rounds: { min: 0, max: 20 } },
  };
}

/** A string safe to print back: letters, digits and `_ . : = -` only, at most 40. */
const clean = (s) => String(s).replace(/[^A-Za-z0-9_.:=-]/g, "?").slice(0, 40);

/** `gap=60,slots=engineer:5,rounds=none,fixFirst=off` as `{specs: [{param, lane?, value}]}`, or `{error}` naming what is wrong (never more of the text than `clean` keeps).
 * `gap` is a whole number of minutes, `slots` `[<lane>:]<n>` (the lane engineer by default), `rounds` `<n>` or `none`, `fixFirst` `off` or `on` (today). A parameter twice is refused. */
export function parseWhatIf(text) {
  const p = whatIfParams();
  if (typeof text !== "string" || text.trim() === "" || text === "true") return { error: "--whatif needs a value: gap=<min>, slots=[<lane>:]<n>, rounds=<n>|none or fixFirst=off|on, separated by commas" };
  const specs = [];
  const whole = (v, r) => (/^\d{1,4}$/.test(v) && Number(v) >= r.min && Number(v) <= r.max ? Number(v) : null);
  for (const raw of text.split(",")) {
    const part = raw.trim();
    const m = /^([A-Za-z]+)=(.*)$/.exec(part);
    if (!m) return { error: `--whatif ${clean(part)}: not <parameter>=<value> (parameters: ${p.params.join(", ")})` };
    const param = m[1];
    const v = m[2].trim();
    if (!p.params.includes(param)) return { error: `--whatif ${clean(param)}: not a parameter (${p.params.join(", ")})` };
    if (specs.some((s) => s.param === param)) return { error: `--whatif ${param} is given twice: each parameter is moved on its own` };
    if (param === "gap") {
      const n = whole(v, p.ranges.gap);
      if (n === null) return { error: `--whatif gap=${clean(v)}: a whole number of minutes, ${p.ranges.gap.min} to ${p.ranges.gap.max}` };
      specs.push({ param, value: n });
    } else if (param === "slots") {
      const [lane, num] = v.includes(":") ? v.split(/:(.*)/s) : ["engineer", v];
      if (!p.lanes.includes(lane)) return { error: `--whatif slots=${clean(v)}: the lane is ${p.lanes.join(", ")}` };
      const n = whole(num, p.ranges.slots);
      if (n === null) return { error: `--whatif slots=${clean(v)}: a whole number of slots, ${p.ranges.slots.min} to ${p.ranges.slots.max}` };
      specs.push({ param, lane, value: n });
    } else if (param === "rounds") {
      const n = v === "none" ? null : whole(v, p.ranges.rounds);
      if (v !== "none" && n === null) return { error: `--whatif rounds=${clean(v)}: none, or a whole number of rounds, ${p.ranges.rounds.min} to ${p.ranges.rounds.max}` };
      specs.push({ param, value: n });
    } else {
      if (v !== "off" && v !== "on") return { error: `--whatif fixFirst=${clean(v)}: off, or on (today's)` };
      specs.push({ param, value: v === "on" });
    }
  }
  return { specs };
}

// --- gap and fixFirst=off (release) ---

/** A skip the loop wrote because nothing was new: whether it is written at all depends on the loop being due, so it is the one kept or dropped by the new policy. */
const isUnchanged = (r) => r.outcome === "skipped" && r.skip === "unchanged";

/** The first instant at or after `after` at which the loop is `fetching` on the lines of `prep` (replay.js releasePrep): the machine's own `top` (releaseState) on the input the lines
 * give (`releaseInAt`), with no run going, `unhandled` false (the value that blocks least), `forceNow` and `mainMovedConcerning` false. The facts change only where a line ends, a
 * gap ends or a pause hold ends, so those are the candidates; null when the loop is never due after them (a pause that never lifts). */
function firstFetching(prep, after) {
  const cands = new Set([after]);
  for (const l of prep.lines) {
    if (l.e >= after) cands.add(l.e);
    if (l.paused && l.e + prep.holdMs >= after) cands.add(l.e + prep.holdMs);
  }
  for (const l of prep.spaced) {
    const t = l.e + (l.gapMin ?? prep.machine.gapMin) * MIN;
    if (t >= after) cands.add(t);
  }
  for (const c of [...cands].sort((a, b) => a - b)) {
    if (releaseState({ ...releaseInAt(prep, c).base, unhandled: false }).state === "fetching") return c;
  }
  return null;
}

/** Whether the loop is due at `t` on `prep`'s lines: `fetching`, nothing going. */
const dueAt = (prep, t) => releaseState({ ...releaseInAt(prep, t).base, unhandled: false }).state === "fetching";

/** The app's run lines moved as if each spaced run had the gap `policy.gapMin` (minutes; undefined: each line's own, today's) and early retries were on (`policy.early`, default true: today),
 * `runs` being `reduceRuns`' lines oldest first. Lines before `opts.from` (ISO) are kept as they are; `opts.readAt` (ISO) is now, `opts.pollMin` fixes the poll. Returns `{runs, kinds, bounds}`: the lines
 * (same order and fields, `started` and `ended` moved, `gapMin` replaced on the spaced ones that differ), what each run was under today's policy (`kinds`, counted: `first`, `tick`, `held`, `early`, `forced`,
 * `pinned`), the counts of what was assumed (`bounds`: `tickLag`, `lockBound`, `earlyUnknown`, `delayedNoLag`, `pushedOut`), `moves` (one `{i, s, e, s2, e2, inScope, dropped}` for each run, in start order, `i` its place in `runs`: where it was and where it went, so a figure can be taken on the runs observed whatever the policy does to them) and `pollMin`. With policy `{}` the lines returned are `runs`.
 *
 * Calibration. A run's decision instant `t*` is the first instant at or after the previous run's end at which the machine says `fetching` (firstFetching). Each run is then one of: `first` (no released or
 * failed run before it), `pinned` (it starts before the previous run's end), `early` (before `t*`, after a failed run: main moved past the failure), `forced` (before `t*`, after a release: a CD job's
 * commit), `tick` (at `t*` or up to 1.5 polls after it, with no skip between: the loop's tick lag is kept) or `held` (later: nothing new at the ticks, or a machine asleep).
 * Simulation. `first`, `forced`, `pinned` and an `early` retry with early on keep their start; a `tick` starts at the new `t*` plus its lag; a `held` run at the later of its start and the new `t*`; an
 * `early` retry with early off waits for the new `t*`. A run never starts before the previous one ended (the lock); it takes as long as it did and ends as it did; one that ends after `readAt` is dropped.
 * A skip for nothing new is kept when the loop is due at its instant on the moved lines (or was not due on the observed ones), else dropped: no skip line is made up. */
export function releaseWhatIf(runs, app, policy = {}, opts = {}) {
  const machine = workflowJson().release;
  const early = policy.early !== false;
  const g = policy.gapMin;
  const from = opts.from === undefined ? -Infinity : toMs(opts.from);
  const readAt = toMs(opts.readAt ?? Date.now());
  const whole = releasePrep(runs, app, { pollMin: opts.pollMin });
  const pollMs = whole.pollMs;
  const tickWindow = whole.cfg.assumed.tickWindow;
  const prepOf = (lines) => releasePrep(lines, app, { pollMin: pollMs / MIN });
  const sOf = (r) => Date.parse(r.started);
  const eOf = (r) => Date.parse(r.ended);
  const order = runs.map((_, i) => i).filter((i) => isRunLine(runs[i])).sort((a, b) => sOf(runs[a]) - sOf(runs[b]) || a - b);
  // What no policy moves: a pause, a lock, a dry line, a skip for another reason. The skips for nothing new are decided below.
  const fixed = runs.filter((r) => !isRunLine(r) && !isUnchanged(r));
  const skipsBetween = (a, b) => runs.some((r) => !isRunLine(r) && !r.paused && ["skipped", "dry"].includes(r.outcome) && Number.isFinite(Date.parse(r.ended)) && Date.parse(r.ended) >= a && Date.parse(r.ended) < b);

  // Calibration, on the lines as written.
  const seen = [];
  let lastSpaced = null;
  let prevEnd = -Infinity;
  const cal = order.map((i, k) => {
    const r = runs[i];
    const s = sOf(r);
    let kind;
    let lag = 0;
    if (k > 0 && s < prevEnd) kind = "pinned";
    else if (!lastSpaced) kind = "first";
    else {
      const ts = firstFetching(prepOf([...seen, ...fixed]), prevEnd);
      if (ts === null) kind = "held";
      else if (s < ts) kind = lastSpaced.outcome === "failed" ? "early" : "forced";
      else if (s <= ts + tickWindow * pollMs && !skipsBetween(ts, s)) {
        kind = "tick";
        lag = s - ts;
      } else kind = "held";
    }
    seen.push(r);
    if (isSpaced(r)) lastSpaced = r;
    prevEnd = eOf(r);
    return { kind, lag };
  });

  // Simulation, on the lines it moves.
  const kinds = { first: 0, tick: 0, held: 0, early: 0, forced: 0, pinned: 0 };
  const bounds = { tickLag: 0, lockBound: 0, earlyUnknown: 0, delayedNoLag: 0, pushedOut: 0 };
  const moved = new Map();
  const moves = [];
  const movedRuns = [];
  let prevEnd2 = -Infinity;
  order.forEach((i, k) => {
    const r = runs[i];
    const s = sOf(r);
    const e = eOf(r);
    const { kind, lag } = cal[k];
    const inScope = s >= from;
    let s2 = s;
    if (inScope) {
      kinds[kind]++;
      if (kind === "tick") bounds.tickLag++;
      if (["tick", "held", "early"].includes(kind)) {
        const t2 = firstFetching(prepOf([...movedRuns, ...fixed]), prevEnd2);
        if (t2 !== null) {
          if (kind === "tick") s2 = t2 + lag;
          else if (kind === "held") s2 = Math.max(s, t2);
          else if (early) {
            if (t2 < s) bounds.earlyUnknown++;
          } else {
            s2 = Math.max(s, t2);
            if (s2 !== s) bounds.delayedNoLag++;
          }
        }
      }
      if (kind !== "pinned" && k > 0 && s2 < prevEnd2) {
        s2 = prevEnd2;
        bounds.lockBound++;
      }
    }
    const e2 = s2 + (e - s);
    prevEnd2 = e2;
    moves.push({ i, s, e, s2, e2, inScope, dropped: e2 > readAt });
    if (e2 > readAt) {
      bounds.pushedOut++;
      moved.set(i, null);
      return;
    }
    const gapMin = inScope && g !== undefined && isSpaced(r) && (r.gapMin ?? machine.gapMin) !== g ? { gapMin: g } : {};
    const line = s2 === s && e2 === e && !("gapMin" in gapMin) ? r : { ...r, started: s2 === s ? r.started : iso(s2), ended: e2 === e ? r.ended : iso(e2), ...gapMin };
    moved.set(i, line);
    movedRuns.push(line);
  });

  // The skips for nothing new: kept where the loop is due on the moved lines, or was not on the observed ones.
  const obsPrep = prepOf([...order.map((i) => runs[i]), ...fixed]);
  const simPrep = prepOf([...movedRuns, ...fixed]);
  const out = [];
  runs.forEach((r, i) => {
    if (moved.has(i)) {
      if (moved.get(i)) out.push(moved.get(i));
    } else if (isUnchanged(r) && Number.isFinite(Date.parse(r.ended ?? r.started)) && Date.parse(r.ended ?? r.started) >= from) {
      const x = Date.parse(r.ended ?? r.started);
      if (!dueAt(obsPrep, x) || dueAt(simPrep, x)) out.push(r);
    } else out.push(r);
  });
  return { runs: out, kinds, bounds, moves, pollMin: pollMs / MIN };
}

// --- slots (queue) ---

/** The jobs of a lane: for each issue of `lane` (as read now: the lane its events carry) its first stay in `implementing` is a job `{key, a, s, S}`, `a` when it entered Ready just before (null when it did not
 * come from Ready), `s` the start, `S` how long the slot was held (null when it never was released, or `s` null for an issue still in Ready: `a` only). A later stay in `implementing` holds no slot in the
 * simulation (counted as pinned: the issue's events after the first start shift together). `facts` are `{key: QueueFacts}`. */
function jobsOf(byKey, facts, lane, from) {
  const jobs = [];
  let ignored = 0;
  for (const [key, es] of byKey) {
    if ([...es].reverse().find((e) => e.facts?.lane)?.facts.lane !== lane) continue;
    const first = es.findIndex((e) => e.to === "implementing");
    const f = facts[key];
    if (first < 0) {
      const last = es[es.length - 1];
      if (last.to === "ready") jobs.push({ key, es, first: -1, a: toMs(last.at), s: null, S: null, f, pinned: false });
      continue;
    }
    const prev = es[first - 1];
    const s = toMs(es[first].at);
    const next = es[first + 1];
    ignored += es.slice(first + 1).filter((e) => e.to === "implementing").length;
    jobs.push({ key, es, first, a: prev?.to === "ready" ? toMs(prev.at) : null, s, S: next ? toMs(next.at) - s : null, f, pinned: false, early: s < from });
  }
  return { jobs, ignored };
}

/** The Ready queue and the lane's slots over time, run on `jobs` (the same engine to calibrate and to simulate). Time goes by arrivals into Ready, starts and releases; after the releases and arrivals of an
 * instant the rule is asked (`nextReady`) which issue may start, again and again, and each is claimed at that instant: it holds its slot from the claim. `mode` "calibrate": the starts are the observed
 * ones, an issue that starts when it was not claimed is pinned (and stays out of the queue in `sim`), one that was claimed gets its latency `lat` (start less claim). `mode` "sim": a pinned issue starts as it
 * did, a claimed one `lat` after its claim, and every slot is released `S` after its start. Sets the instant each job started at (`s2`). */
function runEngine(jobs, n, cfg, mode) {
  const evs = [];
  let seq = 0;
  const push = (t, k, job) => {
    const ev = { t, k, job, n: seq++ };
    let lo = 0;
    let hi = evs.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (evs[mid].t < t || (evs[mid].t === t && (evs[mid].k < k || (evs[mid].k === k && evs[mid].n < ev.n)))) lo = mid + 1;
      else hi = mid;
    }
    evs.splice(lo, 0, ev);
  };
  for (const j of jobs) {
    j.status = "new";
    j.s2 = null;
    // An arrival is an instant the rule is asked at in both passes, whether the issue is queued in this one or not (a pinned one is in the calibration's queue and never named there, so out of the simulation's).
    if (j.a !== null && j.f) push(j.a, 1, j);
    if (j.s !== null && (mode === "calibrate" || j.pinned)) push(j.s, 2, j);
  }
  // The rule is asked from `from` on, from `from` itself first: what it would have let start by then is claimed then, not at the next event.
  if (Number.isFinite(cfg.from)) push(cfg.from, 1, null);
  const held = new Set();
  const queued = () => jobs.filter((j) => j.status === "queued");
  const claim = (t) => {
    for (;;) {
      const q = queued();
      if (!q.length) return;
      const lane = { slots: n, busy: held.size, reserved: cfg.reserved, featureBusy: [...held].filter((j) => j.f?.feature).length };
      const key = nextReady(q.map((j) => cfg.queued(j)), lane, { order: cfg.order, jump: cfg.jump, name: cfg.lane });
      if (!key) return;
      const j = q.find((x) => x.key === key);
      j.status = "claimed";
      j.claimAt = t;
      if (j.s !== null) {
        held.add(j);
        if (mode === "sim") push(t + j.lat, 2, j);
      }
    }
  };
  while (evs.length) {
    const t = evs[0].t;
    for (;;) {
      while (evs.length && evs[0].t === t && evs[0].k < 2) {
        const { k, job } = evs.shift();
        if (k === 0) held.delete(job);
        else if (job?.status === "new" && (mode === "calibrate" || !job.pinned)) job.status = "queued";
      }
      if (t >= cfg.from) claim(t);
      while (evs.length && evs[0].t === t && evs[0].k === 2) {
        const { job } = evs.shift();
        if (mode === "calibrate") {
          if (job.status === "claimed") job.lat = t - job.claimAt;
          else job.pinned = true;
        }
        job.status = "started";
        job.s2 = t;
        held.add(job);
        if (job.S !== null) push(t + job.S, 0, job);
      }
      if (!(evs.length && evs[0].t === t)) break;
    }
  }
}

/** How many of the lane's issues are in Ready at `readAt` on `events`: each issue's last event at or before it is an entry into `ready`. Counted from the events, observed and moved alike, never from the model. */
function waitingAt(events, lane, readAt) {
  const last = new Map();
  for (const e of events) {
    if (toMs(e.at) > readAt) continue;
    const l = last.get(e.id);
    if (!l || toMs(e.at) >= toMs(l.at)) last.set(e.id, e);
  }
  return [...last.values()].filter((e) => e.to === "ready" && e.facts?.lane === lane).length;
}

/** One lane's issue starts moved as if it had `policy.slots` slots (undefined: today's) and, with `policy.fixFirst === false`, no jump for a fix-first issue (it queues in its turn). `issueEvents` are the
 * issue events of every issue the read holds (not cut at the window), `facts` `{key: QueueFacts}` (key, sequence, lane, bug, priority, feature, filedAt, umbrella?, fixFirst), `today` `{slots: {lane: n},
 * reserved, order, jump}`, `opts` `{from, readAt, links}`: the issues that started before `from`, came from no Ready, or have no facts are pinned (kept as they started), and a claim is asked of the rule
 * only from `from` on. Returns `{issueEvents, prShift, starts, waiting, observedWaiting, bounds}`: the events with each simulated issue's events from its start on shifted by the same delta (an issue that
 * never starts is held back: its events from its start on are left out), the delta of each pull request `opts.links` (`owner/repo#n` to `{keys}`) names, each start observed and simulated, the issues
 * the lane's issues in Ready at `readAt`, observed and moved (`observedWaiting`, `waiting`: counted from the events) and `bounds` `{pinned, latencyKept, attributesNow, reentry, unread, blocked}`. With policy `{}` the events returned are `issueEvents`. */
export function queueWhatIf(issueEvents, facts, lane, policy, today, opts = {}) {
  const from = opts.from === undefined ? -Infinity : toMs(opts.from);
  const readAt = toMs(opts.readAt ?? Date.now());
  const byKey = new Map();
  issueEvents.forEach((e, i) => byKey.set(e.id, [...(byKey.get(e.id) ?? []), { e, i }]));
  const sorted = new Map([...byKey].map(([k, xs]) => [k, xs.sort((a, b) => toMs(a.e.at) - toMs(b.e.at) || a.i - b.i).map((x) => x.e)]));
  const { jobs, ignored } = jobsOf(sorted, facts, lane, from);
  const unread = jobs.filter((j) => !j.f).length;
  for (const j of jobs) if (!j.f || j.early || (j.a === null && j.s !== null)) j.pinned = true;
  const make = (fixFirstJumps) => ({
    lane,
    from,
    readAt,
    order: today.order ?? "ready",
    jump: today.jump ?? ["P0", "P1"],
    reserved: today.reserved ?? 0,
    queued: (j) => ({ key: j.key, sequence: j.f.sequence, bug: !!j.f.bug && (fixFirstJumps || !j.f.fixFirst), feature: !!j.f.feature, priority: j.f.priority, readyAt: iso(j.a), filedAt: j.f.filedAt, ...(j.f.umbrella !== undefined ? { umbrella: j.f.umbrella } : {}) }),
  });
  const slots = today.slots[lane];
  runEngine(jobs, slots, make(true), "calibrate");
  runEngine(jobs, policy.slots ?? slots, make(policy.fixFirst !== false), "sim");
  const delta = new Map();
  const starts = {};
  let blocked = 0;
  let latencyKept = 0;
  for (const j of jobs) {
    if (j.s === null) continue;
    if (j.s2 === null) {
      delta.set(j.key, Infinity);
      starts[j.key] = { observed: iso(j.s), whatif: null };
      blocked++;
      continue;
    }
    if (!j.pinned) latencyKept++;
    starts[j.key] = { observed: iso(j.s), whatif: iso(j.s2) };
    if (j.s2 !== j.s) delta.set(j.key, j.s2 - j.s);
  }
  const shiftFrom = new Map();
  for (const j of jobs) if (delta.has(j.key)) shiftFrom.set(j.key, new Set(j.es.slice(j.first)));
  const out = [];
  for (const e of issueEvents) {
    const d = delta.get(e.id);
    if (d === undefined || !shiftFrom.get(e.id).has(e)) out.push(e);
    else if (d !== Infinity) out.push({ ...e, at: iso(toMs(e.at) + d) });
  }
  const prShift = {};
  for (const [id, l] of Object.entries(opts.links ?? {})) {
    for (const key of l?.keys ?? []) {
      const d = delta.get(key);
      if (d !== undefined && d !== Infinity && prShift[id] === undefined) prShift[id] = d;
    }
  }
  const pinned = jobs.filter((j) => j.pinned && j.s !== null).length;
  const attributesNow = jobs.filter((j) => !j.pinned && j.f).length;
  return { issueEvents: out, prShift, starts, waiting: waitingAt(out, lane, readAt), observedWaiting: waitingAt(issueEvents, lane, readAt), bounds: { pinned, latencyKept, attributesNow, reentry: ignored, unread, blocked } };
}

/** The events of the ids `shifts` (`{id: ms}`) moved by their delta: a pull request's whole life moves with its issue's start. Those of no id in it are as given. */
export function shiftEvents(events, shifts) {
  return events.map((e) => (shifts[e.id] ? { ...e, at: iso(toMs(e.at) + shifts[e.id]) } : e));
}

// --- rounds (PR) ---

/** The pull request events with the time of Codex rounds beyond `n` taken out: every `codex-fix` stay whose round (the `facts.round` of its entering event) is above `n`, and the `checking` stay right after it
 * (the recheck it caused), are removed, and the events after them move earlier by their length. A pull request with a `codex-fix` stay whose round is unknown is left whole and counted; `n` null (today:
 * no cap) changes nothing. Returns `{prEvents, cut, bounds}`: `cut` the ms taken out of each pull request, `bounds` `{unknownRound, recheckCut, untouched}`. */
export function roundsWhatIf(prEvents, n) {
  const bounds = { unknownRound: 0, recheckCut: 0, untouched: 0 };
  if (n === null || n === undefined) return { prEvents, cut: {}, bounds };
  const by = new Map();
  prEvents.forEach((e, i) => by.set(e.id, [...(by.get(e.id) ?? []), { e, i }]));
  const replaced = new Map();
  const cut = {};
  for (const [id, xs] of by) {
    const es = xs.sort((a, b) => toMs(a.e.at) - toMs(b.e.at) || a.i - b.i).map((x) => x.e);
    const fixes = es.map((_, i) => i).filter((i) => es[i].to === "codex-fix");
    if (fixes.some((i) => es[i].unknown?.includes("round") || !Number.isInteger(es[i].facts?.round))) {
      bounds.unknownRound++;
      continue;
    }
    const drop = new Set();
    for (const i of fixes) {
      if (es[i].facts.round <= n || i === 0 || i + 1 >= es.length) continue;
      drop.add(i);
      if (es[i + 1].to === "checking" && i + 2 < es.length) {
        drop.add(i + 1);
        bounds.recheckCut++;
      }
    }
    if (!drop.size) {
      if (fixes.length) bounds.untouched++;
      continue;
    }
    let removed = 0;
    let prev = null;
    es.forEach((e, i) => {
      if (drop.has(i)) {
        removed += toMs(es[i + 1].at) - toMs(e.at);
        replaced.set(e, null);
        return;
      }
      replaced.set(e, { ...e, at: removed ? iso(toMs(e.at) - removed) : e.at, from: prev });
      prev = e.to;
    });
    cut[id] = removed;
  }
  const out = [];
  for (const e of prEvents) {
    if (!replaced.has(e)) out.push(e);
    else if (replaced.get(e) !== null) out.push(replaced.get(e));
  }
  return { prEvents: out, cut, bounds };
}

// --- figures, the oracle and the what-if ---

const rawFigures = {
  readyToRelease: (w) => w.issue?.figs.readyToRelease ?? null,
  readyToMerge: (w) => w.issue?.figs.readyToMerge ?? null,
  gapStage: (w) => w.issue?.figs.gapStage ?? null,
  readyStage: (w) => w.issue?.figs.readyStage ?? null,
  prStage: (w) => (w.issue ? { stage: w.issue.figs.prStage, states: w.machines.pr?.states ?? null } : null),
  prToMerge: (w) => w.machines.pr?.toMerge ?? null,
  released: (w) => w.issue?.released ?? null,
  releaseRuns: (w) => (w.machines.release ? { runs: w.machines.release.runs, outcomes: w.machines.release.outcomes } : null),
  releaseRun: (w) => w.machines.release?.run ?? null,
  waitingGap: (w) => w.machines.release?.states["waiting-gap"] ?? null,
  restore: (w) => w.machines.release?.restore ?? null,
  restoreOpen: (w) => w.machines.release?.restore?.open ?? null,
  fixFirstReady: (w) => (w.issue && w.hasFix ? w.issue.figs.fixFirstReady : null),
  waitingAt: (w) => w.extra?.waitingAt ?? null,
};

/** The sources each figure rests on, by the names `missing` uses. An issue figure rests on the pull requests (its PR stage) and on the release lines (the cohort is the issues observed released). */
const NEEDS = {
  readyToRelease: ["board", "pullRequests", "releaseLines"],
  readyToMerge: ["board", "pullRequests", "releaseLines"],
  gapStage: ["board", "pullRequests", "releaseLines"],
  readyStage: ["board", "pullRequests", "releaseLines"],
  prStage: ["board", "pullRequests", "releaseLines"],
  released: ["board", "pullRequests", "releaseLines"],
  fixFirstReady: ["board", "pullRequests", "releaseLines"],
  prToMerge: ["pullRequests"],
  releaseRuns: ["releaseLines"],
  releaseRun: ["releaseLines"],
  waitingGap: ["releaseLines"],
  restore: ["releaseLines"],
  restoreOpen: ["releaseLines"],
};

/** The figures each parameter shows, by name (devflow/stats.cue #WhatIfFigure). */
const FIGURES = {
  gap: ["readyToRelease", "gapStage", "released", "releaseRun", "waitingGap", "restore"],
  slots: ["readyStage", "readyToMerge", "readyToRelease", "waitingAt"],
  rounds: ["prToMerge", "prStage", "readyToMerge", "readyToRelease"],
  fixFirst: ["restore", "restoreOpen", "readyToRelease", "fixFirstReady"],
};

/** What else the oracle compares, though it is not shown: the runs that ended in the window and their outcomes. A count of runs ending in a window is no change for a policy that moves runs, only the ones that cross its edges. */
const ORACLE_ONLY = { gap: ["releaseRuns"], slots: [], rounds: [], fixFirst: ["releaseRuns"] };

/** The figures of one what-if parameter from `w` = `{machines: {pr, release}, lead, extra}` of one window (machineStats and leadStages over the same cohort): `{name: value}`, the whole objects, so that two sets
 * are equal when their JSON is. These are the figures the oracle compares, those shown and those only compared. */
export function figuresOf(param, w) {
  return Object.fromEntries([...FIGURES[param], ...ORACLE_ONLY[param]].map((name) => [name, rawFigures[name](w)]));
}

/** What a figure is as one number, the samples behind it and whether it is only a lower bound (a restore with a failure not yet restored): a p50 in ms (`#Pct`, or a stage's), a count, or null. */
function shownOf(v) {
  if (v === null || v === undefined) return { x: null, n: 0, atLeast: false, read: false };
  if (typeof v === "number") return { x: v, n: v, atLeast: false, read: true };
  // A time over no sample is none, not 0 (the p50 of nothing is 0 in the figures): `read` tells a source that was read and held nothing from one that was not read.
  if (v.stage) return { x: v.stage.count > 0 ? v.stage.p50 : null, n: v.stage.count, atLeast: v.stage.atLeast === true, read: true };
  if (v.runs !== undefined) return { x: v.runs, n: v.runs, atLeast: false, read: true };
  return { x: (v.count ?? 0) > 0 ? v.p50 ?? null : null, n: v.count ?? 0, atLeast: v.atLeast === true, read: true };
}

/** The figures that are counts, not times (a time is a p50 in ms). */
export const COUNT_FIGURES = ["released", "restoreOpen", "waitingAt"];

const dur = (ms) => (ms >= DAY_MS ? `${(ms / DAY_MS).toFixed(1)}d` : ms >= 3600000 ? `${(ms / 3600000).toFixed(1)}h` : `${Math.round(ms / MIN)}m`);
const sign = (ms) => `${ms < 0 ? "-" : "+"}${dur(Math.abs(ms))}`;

/** The line of a figure's change: `p50 3.1d → 2.6d (-0.5d, n 9)` for a time, `9 → 10` for a count, `≥` before a lower bound, and `too few to compare (n 5, floor 7)` below the sample floor. */
function sayOf(name, obs, wh, floor) {
  const isCount = COUNT_FIGURES.includes(name);
  if (!obs.read || !wh.read) return "n/a";
  if (obs.x === null && wh.x === null) return "none in the window";
  if (isCount) return `${obs.x} → ${wh.x}`;
  const n = Math.min(obs.n, wh.n);
  const at = (o) => (o.x === null ? "none" : `${o.atLeast ? "≥ " : ""}${dur(o.x)}`);
  if (obs.x === null || wh.x === null) return `p50 ${at(obs)} → ${at(wh)}`;
  const bound = obs.atLeast || wh.atLeast;
  return n < floor ? `p50 ${at(obs)} → ${at(wh)} (too few to compare (n ${n}, floor ${floor}))` : `p50 ${at(obs)} → ${at(wh)} (${bound ? "at least " : ""}${sign(wh.x - obs.x)}, n ${n})`;
}

/** The figures of `reads`' events, or of `evs` in place of them, over the current window and the cohort pinned to the observed one. */
function windowOf(reads, evs, cohort, extra = {}) {
  const win = { from: iso(reads.now.getTime() - reads.days * DAY_MS), to: iso(reads.now.getTime()) };
  // The issue figures are all over the one cohort (issueCohort), whichever side's events they are taken on; the rows are those of every issue the read holds, so one moved past the window still has its row.
  const rows = reads.issue ? leadRows(evs.issueEvents, evs.prEvents, evs.releaseEvents ?? [], reads.links, win, { cohort: cohort.allKeys }) : [];
  return {
    machines: {
      ...(reads.prRead ? { pr: machineStats(evs.prEvents, "pr", win, { ids: cohort.ids }) } : {}),
      ...(evs.releaseEvents ? { release: machineStats(evs.releaseEvents, "release", win) } : {}),
    },
    issue: reads.issue ? leadCohort(cohort.keys, cohort.obsRows, rows, reads.now.getTime(), cohort.fixSet, evs.issueEvents) : null,
    hasFix: !!reads.queue,
    extra,
    win,
  };
}

const sortEvents = (events) => events.sort((a, b) => Date.parse(a.at) - Date.parse(b.at) || cmp(a.id, b.id));

/** The release events of every app's lines moved by `policy` (releaseWhatIf), replayed (releaseReplay), what was assumed, summed over the apps, and for each app its lines, where each run went (`moves`) and its events. */
function releaseWorld(reads, policy) {
  const events = [];
  const kinds = { first: 0, tick: 0, held: 0, early: 0, forced: 0, pinned: 0 };
  const bounds = { tickLag: 0, lockBound: 0, earlyUnknown: 0, delayedNoLag: 0, pushedOut: 0 };
  const apps = {};
  let pollMin = 0;
  const from = iso(reads.now.getTime() - 2 * reads.days * DAY_MS);
  for (const [app, runs] of Object.entries(reads.releaseRuns)) {
    const r = releaseWhatIf(runs, app, policy, { from, readAt: iso(reads.now.getTime()) });
    const ev = releaseReplay(r.runs, app, { readAt: iso(reads.now.getTime()) }).events;
    events.push(...ev);
    apps[app] = { runs, moves: r.moves, events: ev };
    pollMin = Math.max(pollMin, r.pollMin);
    for (const k of Object.keys(kinds)) kinds[k] += r.kinds[k];
    for (const k of Object.keys(bounds)) bounds[k] += r.bounds[k];
  }
  return { events: sortEvents(events), kinds, bounds, apps, pollMin };
}

/** How far the runs that moved went from where they were: the number, and the median and the largest shift in ms. */
function driftOf(world) {
  const shifts = Object.values(world.apps).flatMap((a) => a.moves.filter((m) => m.inScope && !m.dropped && m.s2 !== m.s).map((m) => Math.abs(m.s2 - m.s))).sort((a, b) => a - b);
  return { n: shifts.length, median: shifts.length ? shifts[(shifts.length - 1) >> 1] : 0, max: shifts.length ? shifts[shifts.length - 1] : 0 };
}

/** The runs as they were observed, as a world that moved nothing (each run's `s2` and `e2` its own): what today's replay is compared with, so the oracle never compares a world with itself. */
export function observedWorld(reads) {
  const apps = {};
  for (const [app, runs] of Object.entries(reads.releaseRuns ?? {})) {
    const moves = runs.map((r, i) => ({ i, r })).filter((x) => isRunLine(x.r)).sort((a, b) => Date.parse(a.r.started) - Date.parse(b.r.started) || a.i - b.i)
      .map(({ i, r }) => ({ i, s: Date.parse(r.started), e: Date.parse(r.ended), s2: Date.parse(r.started), e2: Date.parse(r.ended), inScope: true, dropped: false }));
    apps[app] = { runs, moves, events: [] };
  }
  return { apps };
}

/** The release figures taken on the runs OBSERVED to end in the window, each followed to wherever its policy put it (`world.apps[app].moves`, matched by the line's place): the run-length, the wait for the
 * gap that followed each, and the time to restore of each failure that began a streak, to the end of the next released run on the same moved lines. A failure whose release ends after now, or never, is censored:
 * it counts (in `open`) and enters the percentiles at the time it has waited so far, so `atLeast` says the figure is a lower bound, never dropped. `eventsOf(app)` are the events the waiting-gap stays are read from. */
export function releaseCohort(reads, world, eventsOf, win, origin = "observed") {
  const from = Date.parse(win.from);
  const to = Date.parse(win.to);
  const readAt = reads.now.getTime();
  const lengths = [];
  const gaps = [];
  const restores = [];
  let open = 0;
  let gapsOpen = 0;
  for (const [app, a] of Object.entries(world.apps)) {
    const stays = staysOf(eventsOf(app))[app] ?? [];
    const order = a.moves;
    let prev = null;
    order.forEach((m, k) => {
      const run = a.runs[m.i];
      const inWin = m.e >= from && m.e < to;
      if (inWin) {
        lengths.push(m.e - m.s);
        if (isSpaced(run) && !m.dropped) {
          const stay = stays.find((st) => st.state === "waiting-gap" && Date.parse(st.at) === m.e2);
          // A gap still going at now is censored at what it has lasted.
          if (stay) {
            gaps.push((stay.end === null ? readAt : Date.parse(stay.end)) - Date.parse(stay.at));
            if (stay.end === null) gapsOpen++;
          }
        }
        if (run.outcome === "failed" && prev !== "failed") {
          const next = order.slice(k + 1).find((n) => a.runs[n.i].outcome === "released" && !n.dropped);
          // The restore is measured on one timeline. `origin` "observed" (a policy that only delays runs, fixFirst): from the failure's end as observed, so it cannot shorten. "moved" (gap, which moves a failure earlier too): from its moved end,
          // and the lock keeps the next release after it. A failure that itself moves past now has no restore to measure: it counts as open and is left out of the samples.
          const from0 = origin === "moved" ? m.e2 : m.e;
          if (m.dropped) open++;
          else if (next) restores.push(next.e2 - from0);
          else {
            open++;
            restores.push(Math.max(0, readAt - from0));
          }
        }
      }
      if (isSpaced(run)) prev = run.outcome;
    });
  }
  return { releaseRun: pctOf(lengths), waitingGap: { ...pctOf(gaps), atLeast: gapsOpen > 0 }, restore: { ...pctOf(restores), open, atLeast: open > 0 }, restoreOpen: open };
}

/** The issue cohort, defined once for every figure, side (observed, today's, the what-if's) and parameter: the issues observed released in the window, taken from the observed rows (`leadRows`, UNPINNED: every issue the read holds, over its whole
 * lookback, so one merged before the window and released in it is in) whose `tEnd` is in `[from, to]`, as leadRows' own bound is. Sorted keys. */
export function issueCohort(obsRows, win) {
  const from = Date.parse(win.from);
  const to = Date.parse(win.to);
  return obsRows.filter((o) => o.tEnd !== null && o.tEnd >= from && o.tEnd <= to).map((o) => o.key).sort();
}

/** The issue figures over exactly `keys` (issueCohort), followed into `rows` (leadRows of the observed or the moved events): each figure has a start and an end event (readyStage: Ready to Implementing; readyToMerge: Ready to Merged; prStage:
 * the pull request to Merged; gapStage: Merged to the run's start; readyToRelease: Ready to the run's end). A cohort issue that has reached the end by now is a sample; one that has not (its row has no release: `pushed`) is censored at what it has
 * waited since the figure's start, and one with no row at all (`absent`) from its observed start, each with `atLeast`; nothing is dropped. `figs` holds each figure, `sampled` the keys each was taken over (always the cohort, the fix-first ones
 * for fixFirstReady), `released` counts the cohort's issues with a release. An issue observed never released that the policy releases (`onlyByPolicy`) is in no figure. */
export function leadCohort(keys, obsRows, rows, readAt, fixKeys = [], events = []) {
  const fixSet = new Set(fixKeys);
  const obs = new Map(obsRows.map((o) => [o.key, o]));
  const by = new Map(rows.map((r) => [r.key, r]));
  const cohort = new Set(keys);
  const ended = (r) => r.tEnd !== null;
  // Where an issue with no row stands: its first entry into Implementing at or after its Ready, on this side's events, if it has happened by now (readyStage and fixFirstReady end there, not at the merge).
  const implemented = (key) => {
    const o = obs.get(key);
    const at = events.filter((e) => e.id === key && e.to === "implementing").map((e) => toMs(e.at)).filter((t) => t >= o.tReady && t <= readAt).sort((a, b) => a - b)[0];
    return at === undefined ? null : at;
  };
  const spec = {
    readyStage: { start: (x) => x.tReady, value: (r) => r.stages.ready, noRowEnd: implemented },
    readyToMerge: { start: (x) => x.tReady, value: (r) => r.tMerge - r.tReady },
    prStage: { start: (x) => x.tPr, value: (r) => r.stages.pr },
    gapStage: { start: (x) => x.tMerge, value: (r) => r.stages.gap, ended },
    readyToRelease: { start: (x) => x.tReady, value: (r) => r.tEnd - r.tReady, ended },
    fixFirstReady: { start: (x) => x.tReady, value: (r) => r.stages.ready, only: fixSet, noRowEnd: implemented },
  };
  const figs = {};
  const sampled = {};
  for (const [name, f] of Object.entries(spec)) {
    const over = keys.filter((k) => !f.only || f.only.has(k));
    const xs = [];
    // The keys the figure was really taken over, appended where each sample or censored value is: never copied from the input.
    const seen = [];
    let censored = 0;
    for (const key of over) {
      const r = by.get(key);
      let x;
      if (r) {
        if (!f.ended || f.ended(r)) x = f.value(r);
      } else if (f.noRowEnd) {
        const t = f.noRowEnd(key);
        if (t !== null) x = t - f.start(obs.get(key));
      }
      if (x === undefined) {
        censored++;
        x = Math.max(0, readAt - f.start(r ?? obs.get(key)));
      }
      xs.push(x);
      seen.push(key);
    }
    if (xs.length !== over.length) throw new Error(`${name}: ${xs.length} values for ${over.length} issues`);
    figs[name] = { ...pctOf(xs), atLeast: censored > 0 };
    sampled[name] = seen;
  }
  const released = keys.filter((k) => by.get(k) && ended(by.get(k))).length;
  figs.released = released;
  const pushed = keys.filter((k) => by.get(k) && !ended(by.get(k))).length;
  const absent = keys.filter((k) => !by.has(k)).length;
  const onlyByPolicy = rows.filter((r) => ended(r) && !cohort.has(r.key) && obs.has(r.key) && obs.get(r.key).tEnd === null).length;
  return { figs, sampled, readyToRelease: figs.readyToRelease, gapStage: figs.gapStage, released, pushed, absent, onlyByPolicy, keys: [...keys] };
}

/** One what-if: `spec` `{param, lane?, value}` (parseWhatIf) on `reads` (flowsnap.ts FlowReads), pure and reading nothing. `value` is moved on its own; the figures are those of the observed events, of the
 * events replayed with today's policy and of the events replayed with `value`, all over the same cohort (the issues and pull requests, and for the release figures the runs, observed in the window, each followed
 * to where the policy puts it). `exact` says the first two are equal as JSON (printed "replays today: yes"); when they are not, the values are withheld (`null`) and `differs` names the figures. `missing` names
 * what was not read that a figure needs, and `partial` follows from it. Throws when `reads` lacks what the parameter moves (no release lines, no queue for slots). */
export function whatIfOf(reads, spec, probe = null) {
  const { param } = spec;
  const win = { from: iso(reads.now.getTime() - reads.days * DAY_MS), to: iso(reads.now.getTime()) };
  const issueEvents = reads.issue?.issueEvents ?? [];
  const observed = { issueEvents, prEvents: reads.prEvents, releaseEvents: reads.releaseEvents };
  // The one issue cohort, first: the issues observed released in the window, from the observed rows of every issue the read holds. Every issue figure, on every side, is over it.
  const allKeys = [...new Set(issueEvents.map((e) => e.id))];
  const obsRows = reads.issue ? leadRows(issueEvents, reads.prEvents, reads.releaseEvents, reads.links, win, { cohort: allKeys }) : [];
  const keys = issueCohort(obsRows, win);
  const cohort = { keys, allKeys, obsRows, ids: reachedPrIds(reads.prEvents, win), fixSet: new Set(reads.queue ? keys.filter((k) => reads.queue.facts[k]?.fixFirst) : []) };
  const bounds = {};
  const add = (k, n) => {
    if (n > 0) bounds[k] = (bounds[k] ?? 0) + n;
  };
  const missing = new Set();
  if (!reads.issue) missing.add("board");
  let today;
  let todayVaries;
  // What the observed window adds to its figures beside the events, and the release figures taken on the runs observed in it.
  let obsExtra = {};
  let obsPinned = null;
  let todayPinned = null;
  let valPinned = null;
  let todayW;
  let valW;
  let drift = null;
  let poll = null;
  /** @type {Record<string, any>} */
  let todayFigs;
  let valueFigs;
  let valueVal;

  const needRuns = () => {
    if (!reads.releaseRuns || !Object.keys(reads.releaseRuns).length || !reads.releaseRead) throw new Error("no release lines were read (release-cron's runs.jsonl)");
  };
  const needQueue = () => {
    if (!reads.issue) throw new Error("the board could not be read: a slots what-if needs its issues");
    if (!reads.queue) throw new Error("the issue queue was not read: the board could not be read for every issue");
  };
  const gapsOf = () => new Set(Object.values(reads.releaseRuns ?? {}).flat().filter((r) => isSpaced(r)).map((r) => r.gapMin ?? workflowJson().release.gapMin));
  // Both sides of the queue's simulation for one lane and policy: the events it moves and the pull requests that move with them.
  const queueWorld = (lane, policy) => {
    const q = reads.queue;
    const r = queueWhatIf(q.events, q.facts, lane, policy, q.today, { from: iso(reads.now.getTime() - 2 * reads.days * DAY_MS), readAt: iso(reads.now.getTime()), links: reads.links });
    return { r, evs: { issueEvents: r.issueEvents, prEvents: shiftEvents(reads.prEvents, r.prShift), releaseEvents: reads.releaseEvents } };
  };
  const releaseBounds = (val) => {
    add("tickLag", val.bounds.tickLag);
    add("heldAnchor", val.kinds.held);
    add("durationsKept", val.kinds.first + val.kinds.tick + val.kinds.held + val.kinds.early + val.kinds.forced + val.kinds.pinned - val.bounds.pushedOut);
    add("lockBound", val.bounds.lockBound);
    add("runsPushedOut", val.bounds.pushedOut);
    drift = driftOf(val);
    add("startDrift", drift.n);
    poll = Math.round(val.pollMin);
  };
  const queueBounds = (r) => {
    add("pinnedStart", r.bounds.pinned);
    add("latencyKept", r.bounds.latencyKept);
    add("attributesNow", r.bounds.attributesNow);
    add("reentryNoSlot", r.bounds.reentry);
    add("unread", r.bounds.unread + (reads.queue.unread ?? 0));
  };

  if (param === "gap") {
    needRuns();
    const base = releaseWorld(reads, {});
    const val = releaseWorld(reads, { gapMin: spec.value });
    const gaps = gapsOf();
    today = workflowJson().release.gapMin;
    todayVaries = gaps.size > 1 || (gaps.size === 1 && !gaps.has(today));
    todayW = windowOf(reads, { ...observed, releaseEvents: base.events }, cohort);
    valW = windowOf(reads, { ...observed, releaseEvents: val.events }, cohort);
    todayFigs = figuresOf(param, todayW);
    valueFigs = figuresOf(param, valW);
    valueVal = spec.value;
    obsPinned = releaseCohort(reads, observedWorld(reads), (app) => reads.releaseEvents.filter((e) => e.id === app), win, "moved");
    todayPinned = releaseCohort(reads, base, (app) => base.apps[app].events, win, "moved");
    valPinned = releaseCohort(reads, val, (app) => val.apps[app].events, win, "moved");
    releaseBounds(val);
    add("earlyKept", val.kinds.early);
    add("earlyUnknown", val.bounds.earlyUnknown);
  } else if (param === "slots") {
    needQueue();
    const lane = spec.lane ?? "engineer";
    const base = queueWorld(lane, {});
    const val = queueWorld(lane, { slots: spec.value });
    today = reads.queue.today.slots[lane];
    obsExtra = { waitingAt: base.r.observedWaiting };
    todayW = windowOf(reads, base.evs, cohort, { waitingAt: base.r.waiting });
    valW = windowOf(reads, val.evs, cohort, { waitingAt: val.r.waiting });
    todayFigs = figuresOf(param, todayW);
    valueFigs = figuresOf(param, valW);
    valueVal = spec.value;
    if (reads.queue.unread > 0) missing.add("queue");
    queueBounds(val.r);
  } else if (param === "rounds") {
    today = prMachine().roundCap ?? null;
    const base = roundsWhatIf(reads.prEvents, today);
    const val = roundsWhatIf(reads.prEvents, spec.value);
    todayW = windowOf(reads, { ...observed, prEvents: base.prEvents }, cohort);
    valW = windowOf(reads, { ...observed, prEvents: val.prEvents }, cohort);
    todayFigs = figuresOf(param, todayW);
    valueFigs = figuresOf(param, valW);
    valueVal = spec.value;
    if (!reads.prRead || reads.prPartial === true) missing.add("pullRequests");
    add("unknownRound", val.bounds.unknownRound);
    add("recheckCut", val.bounds.recheckCut);
  } else if (param === "fixFirst") {
    needRuns();
    today = true;
    const relBase = releaseWorld(reads, {});
    const relVal = releaseWorld(reads, { early: spec.value });
    const haveQueue = !!reads.queue;
    if (!haveQueue) missing.add("queue");
    else if (reads.queue.unread > 0) missing.add("queue");
    const baseQ = haveQueue ? queueWorld("engineer", {}) : null;
    const valQ = haveQueue ? queueWorld("engineer", { fixFirst: spec.value }) : null;
    // One window for each side: the release lines and, with the queue read, the issues' starts both as the side moves them, so every issue figure is over the one cohort on the one set of events.
    todayW = windowOf(reads, { ...(baseQ ? baseQ.evs : observed), releaseEvents: relBase.events }, cohort);
    valW = windowOf(reads, { ...(valQ ? valQ.evs : observed), releaseEvents: relVal.events }, cohort);
    todayFigs = figuresOf(param, todayW);
    valueFigs = figuresOf(param, valW);
    valueVal = spec.value;
    obsPinned = releaseCohort(reads, observedWorld(reads), (app) => reads.releaseEvents.filter((e) => e.id === app), win);
    todayPinned = releaseCohort(reads, relBase, (app) => relBase.apps[app].events, win);
    valPinned = releaseCohort(reads, relVal, (app) => relVal.apps[app].events, win);
    releaseBounds(relVal);
    // The retry moved alone, whose wait for a later fix is not modelled, is a retry that was early and is not now.
    if (!spec.value) add("couplingIgnored", relVal.kinds.early);
    else add("earlyKept", relVal.kinds.early);
    add("delayedNoLag", relVal.bounds.delayedNoLag);
    if (haveQueue) {
      queueBounds(valQ.r);
    }
  } else throw new Error(`no what-if named ${String(param)}`);

  // Sources that were not read, or read in part, whichever figure shows them: a figure over no sample whose source is missing is n/a, not none in the window.
  if (!reads.prRead || reads.prPartial === true) missing.add("pullRequests");
  if (!reads.releaseRead) missing.add("releaseLines");
  const obsW = windowOf(reads, observed, cohort, obsExtra);
  const observedFigs = figuresOf(param, obsW);
  const leadVal = valW.issue;
  // What a test can look at: for each side, each issue figure and the keys it was taken over.
  if (probe) probe.issues = { observed: obsW.issue?.sampled ?? {}, today: todayW.issue?.sampled ?? {}, whatif: leadVal?.sampled ?? {}, cohort: [...keys] };
  if (leadVal) {
    add("issuesCensored", leadVal.pushed);
    add("issuesPushedOut", leadVal.absent);
  }
  // What is shown is the oracle's figure, but for the release figures that follow the runs observed in the window, each to where the policy puts it (a policy that moves runs moves some across the window's edges). The oracle compares those too:
  // today's policy must print what was observed.
  const pinnedObs = obsPinned ?? {};
  const pinnedToday = todayPinned ?? {};
  const pinnedVal = valPinned ?? {};
  const differs = [...new Set([
    ...Object.keys(observedFigs).filter((name) => JSON.stringify(observedFigs[name]) !== JSON.stringify(todayFigs[name])),
    ...FIGURES[param].filter((name) => Object.hasOwn(pinnedObs, name) && JSON.stringify(pinnedObs[name]) !== JSON.stringify(pinnedToday[name])),
  ])];
  const shownFrom = (figs, pinned, name) => (pinned && Object.hasOwn(pinned, name) ? pinned[name] : figs[name]);
  const exact = differs.length === 0;
  // A figure as shown: with no sample and a source it rests on not read (or read in part), it is not read, so n/a and never none in the window.
  // It is the observed side that says so: a figure with samples shows the what-if's side as it is, so a real zero stays a zero.
  const unreadFig = (name, obsV) => shownOf(obsV).n === 0 && (NEEDS[name] ?? []).some((src) => missing.has(src));
  const shownAs = (name, v, obsV) => (unreadFig(name, obsV) ? { x: null, n: 0, atLeast: false, read: false } : shownOf(v));
  // Nothing was compared at all, shown or only checked (time figures, counts, the runs and outcomes the oracle holds): today's replay matching the observed then checked nothing.
  const empty = exact && [...FIGURES[param], ...ORACLE_ONLY[param]].every((name) => shownOf(shownFrom(observedFigs, pinnedObs, name)).n === 0);
  const figures = FIGURES[param].map((name) => {
    const o = shownAs(name, shownFrom(observedFigs, pinnedObs, name), shownFrom(observedFigs, pinnedObs, name));
    if (!exact) return { name, observed: o.x, whatif: null, n: [o.n, 0], delta: null, say: "values withheld: today's policy replayed does not give the observed figures" };
    const v = shownAs(name, shownFrom(valueFigs, pinnedVal, name), shownFrom(observedFigs, pinnedObs, name));
    const tooFew = !COUNT_FIGURES.includes(name) && Math.min(o.n, v.n) < SAMPLE_FLOOR;
    return { name, observed: o.x, whatif: v.x, n: [o.n, v.n], delta: o.x === null || v.x === null || tooFew ? null : v.x - o.x, say: sayOf(name, o, v, SAMPLE_FLOOR) };
  });
  // A figure that is null because its source was not read says which source: the board for the lead's, the queue for the fix-first issues', the pull requests' for the rounds'.
  return {
    param,
    ...(param === "slots" ? { lane: spec.lane ?? "engineer" } : {}),
    today,
    ...(todayVaries ? { todayVaries: true } : {}),
    value: valueVal,
    exact,
    ...(empty ? { empty: true } : {}),
    ...(exact ? {} : { differs }),
    partial: missing.size > 0,
    ...(missing.size ? { missing: [...missing].sort() } : {}),
    figures,
    ...(exact && leadVal && leadVal.onlyByPolicy > 0 ? { releasedOnlyByPolicy: leadVal.onlyByPolicy } : {}),
    bounds: exact ? bounds : {},
    ...(exact && drift && drift.n > 0 ? { drift: { median: drift.median, max: drift.max } } : {}),
    ...(exact && poll ? { poll } : {}),
  };
}

// --- What is said of a what-if (the terminal and the page read the same sentences, keyed by the ids of stats.cue) ---

/** The name of each figure, as the terminal and the page print it. */
export const FIGURE_LABELS = {
  readyToRelease: "Ready to release",
  readyToMerge: "Ready to merge",
  gapStage: "gap stage",
  readyStage: "Ready stage",
  prStage: "PR stage",
  prToMerge: "PR to merge",
  released: "released, of the window's issues",
  releaseRuns: "runs",
  releaseRun: "run",
  waitingGap: "waiting-gap",
  restore: "restore",
  restoreOpen: "open failures",
  fixFirstReady: "fix-first Ready",
  waitingAt: "held back in Ready",
};

const pl = (n, one, many) => (n === 1 ? one : many);

/** What each assumption means, by its id (stats.cue #WhatIfAssumption), for `n` of them and the what-if `w` (its `poll` in minutes and `drift`): fixed sentences, never free text. */
export const ASSUMPTION_SAYS = {
  tickLag: (n, w) => `${n} ${pl(n, "run keeps", "runs keep")} the lag ${pl(n, "it", "they")} had after the gap ended (each start is right to one poll, ${Number.isFinite(w?.poll) ? w.poll : 10} minutes)`,
  heldAnchor: (n) => `${n} ${pl(n, "run that waited for something new, or for a late machine, keeps its time", "runs that waited for something new, or for a late machine, keep their time")} unless the new gap ends later`,
  earlyKept: (n) => `${n} ${pl(n, "retry after a failure keeps its time", "retries after a failure keep their time")}`,
  earlyUnknown: (n) => `${n} ${pl(n, "retry the new gap would have started earlier keeps its time", "retries the new gap would have started earlier keep their time")} (what an earlier run would have found is unknown)`,
  delayedNoLag: (n) => `${n} ${pl(n, "retry waits", "retries wait")} for the end of the gap with no lag known (up to one poll)`,
  lockBound: (n) => `${n} ${pl(n, "run starts", "runs start")} when the run before ${pl(n, "it ends", "them ends")} (the lock: one run at a time)`,
  durationsKept: (n) => `${n} ${pl(n, "run takes", "runs take")} as long and ${pl(n, "ends", "end")} as ${pl(n, "it", "they")} did, whenever ${pl(n, "it starts", "they start")}`,
  startDrift: (n, w) => `${n} ${pl(n, "run starts", "runs start")} earlier or later than ${pl(n, "it", "they")} did, by a median of ${w?.drift ? dur(w.drift.median) : "n/a"} and at most ${w?.drift ? dur(w.drift.max) : "n/a"}`,
  pinnedStart: (n) => `${n} ${pl(n, "issue starts", "issues start")} as ${pl(n, "it", "they")} did: the rule alone would not have started ${pl(n, "it", "them")} then`,
  latencyKept: (n) => `${n} ${pl(n, "issue starts", "issues start")} as long after the rule lets ${pl(n, "it", "them")} as ${pl(n, "it", "they")} did`,
  attributesNow: (n) => `${n} ${pl(n, "issue is", "issues are")} simulated with the labels and priority ${pl(n, "it has", "they have")} now`,
  reentryNoSlot: (n) => `${n} later ${pl(n, "stay", "stays")} in Implementing of an issue that went back ${pl(n, "holds", "hold")} no slot in the simulation`,
  unread: (n) => `${n} ${pl(n, "issue was", "issues were")} not read, so the lane is incomplete`,
  unknownRound: (n) => `${n} ${pl(n, "pull request has a Codex round the log cannot say and is", "pull requests have a Codex round the log cannot say and are")} left whole`,
  recheckCut: (n) => `${n} ${pl(n, "recheck is", "rechecks are")} taken out with the extra round that caused ${pl(n, "it", "them")}`,
  runsPushedOut: (n) => `${n} ${pl(n, "run moved", "runs moved")} past now and ${pl(n, "is", "are")} left out`,
  issuesCensored: (n) => `${n} ${pl(n, "issue", "issues")} observed released ${pl(n, "has", "have")} no release by now: counted at what ${pl(n, "it has", "they have")} waited so far`,
  issuesPushedOut: (n) => `${n} ${pl(n, "issue no longer merges", "issues no longer merge")} by now and ${pl(n, "is", "are")} censored at what ${pl(n, "it has", "they have")} waited`,
  couplingIgnored: (n) => `${n} ${pl(n, "retry is", "retries are")} moved alone: the fix ${pl(n, "it", "they")} waited for is not modelled`,
};

/** `gap=60`, `slots=engineer:5`, `rounds=2` (`none`), `fixFirst=off`: a what-if as it was asked. */
export function whatIfName(w) {
  const v = w.param === "fixFirst" ? (w.value ? "on" : "off") : w.value === null ? "none" : String(w.value);
  return `${w.param}=${w.lane ? `${w.lane}:` : ""}${v}`;
}

/** `today` as it is said: minutes for a gap, slots, none for no cap, on for the fix going first. */
function todayName(w) {
  return w.param === "fixFirst" ? (w.today ? "on" : "off") : w.today === null ? "no cap" : String(w.today);
}

/** A name from a saved snapshot as one printable line: control characters and anything but ASCII are `?`. */
const plain = (x, n = 400) => [...String(x)].map((c) => {
  const k = c.codePointAt(0);
  // Control characters, and the ones that reorder or break a line (bidi marks and isolates, the line and paragraph separators).
  return k < 32 || (k >= 127 && k < 160) || (k >= 0x202a && k <= 0x202e) || (k >= 0x2066 && k <= 0x2069) || k === 0x2028 || k === 0x2029 ? "?" : c;
}).join("").slice(0, n);
const printable = (x, n = 40) => String(x).replace(/[^\x20-\x7e]/g, "?").slice(0, n);

/** The lines the terminal prints for a what-if (`#WhatIf`): `what if gap=60 (today 120; exact):`, one line of the figures, and the assumptions. */
export function whatIfLines(w) {
  const head = plain(`what if ${printable(whatIfName(w), 80)} (today ${printable(todayName(w), 40)}${w.todayVaries ? ", varies" : ""}; ${w.empty === true ? "replays today: not checked (no samples)" : w.exact ? "replays today: yes" : `replays today: no, differs in ${(w.differs ?? []).map((x) => printable(x)).join(", ")}`})${w.partial ? ` partial data${w.missing?.length ? ` (${w.missing.map((x) => printable(x)).join(", ")} not read)` : ""}` : ""}:`);
  if (!w.exact) return [head, "  values withheld: today's policy replayed does not give the observed figures"];
  const only = Number.isInteger(w.releasedOnlyByPolicy) && w.releasedOnlyByPolicy > 0 ? [plain(`  releasedOnlyByPolicy: ${w.releasedOnlyByPolicy} ${w.releasedOnlyByPolicy === 1 ? "issue the policy would also release" : "issues the policy would also release"} (not in the figures)`)] : [];
  const out = [head, plain(`  ${w.figures.map((f) => `${Object.hasOwn(FIGURE_LABELS, f.name) ? FIGURE_LABELS[f.name] : printable(f.name)} ${plain(f.say, 200)}`).join("; ")}`, 2000)];
  const said = Object.entries(w.bounds ?? {}).filter(([id, n]) => n > 0 && Object.hasOwn(ASSUMPTION_SAYS, id)).map(([id, n]) => ASSUMPTION_SAYS[id](n, w));
  out.push(...only);
  if (said.length) out.push(plain(`  assumed: ${said.join("; ")}`, 2000));
  return out;
}

/** The what-ifs of `specs` on `reads`, each against today's policy alone: `{whatif, unavailable}`, the #WhatIf of each that could be made and, for each that could not (a source it needs was not read), a line naming it. `fixFirst` comes first. The exit is 1 when any is not exact
 * or could not be made: that is `unavailable` for the first kind too. */
export function whatIfsOf(reads, specs) {
  const whatif = [];
  const unavailable = [];
  // fixFirst is the first what-if: 142 of 250 starts of the busiest app were early retries after a failure. The others keep the order they were asked in.
  for (const spec of [...specs.filter((x) => x.param === "fixFirst"), ...specs.filter((x) => x.param !== "fixFirst")]) {
    const name = whatIfName(spec);
    try {
      const w = whatIfOf(reads, spec);
      whatif.push(w);
      if (!w.exact) unavailable.push(`what if ${name}: does not replay today's policy: it differs from the observed in ${(w.differs ?? []).join(", ")}: values withheld`);
    } catch (e) {
      unavailable.push(`what if ${name}: ${String(/** @type {Error} */ (e)?.message ?? e).replace(/[^\x20-\x7e]/g, "?").slice(0, 160)}`);
    }
  }
  return { whatif, unavailable };
}
