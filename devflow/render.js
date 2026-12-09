// The renderers of the workflow (devflow/workflow*.cue, exported to workflow.json): the section of
// bsoneca/pronto's AGENTS.md (`workflowMd`), the check that every quoted source is still in its file
// (`quotesOf`, `quotesMissing`), and the flow dashboard (`flowHtml`). All pure: files and times come in
// as arguments, and nothing here holds a rule of the flow.
import { flowVerdict, guardText, plural, timeOf, unreadOf } from "./flow.js";
import { ASSUMPTION_SAYS, COUNT_FIGURES, FIGURE_LABELS, whatIfName } from "./whatif.js";

export const MD_BEGIN = "<!-- devflow:workflow begin -->";
export const MD_END = "<!-- devflow:workflow end -->";

/** Every `{file, quote}` source of the workflow, in the order the workflow holds them (an owner's
 * decision has no file and is not listed). Any object with a `src` is a source's holder, at any depth. */
export function quotesOf(workflow) {
  const out = [];
  const walk = (o) => {
    if (Array.isArray(o)) o.forEach(walk);
    else if (o && typeof o === "object") {
      if (o.src && typeof o.src.file === "string" && typeof o.src.quote === "string") out.push({ file: o.src.file, quote: o.src.quote });
      Object.values(o).forEach(walk);
    }
  };
  walk(workflow);
  return out;
}

/** The sources whose quote their file does not hold word for word. `read(file)` answers the file's text,
 * `undefined` to leave the source unchecked, `null` for a file that cannot be read, or `{why}` for a path that
 * must not be read (then every quote of it is missing, with `why`). The generated block of an AGENTS.md is cut
 * out first: it holds every quote, so it would satisfy the check by itself. `[{file, quote, why?}]`. */
export function quotesMissing(sources, read) {
  const out = [];
  for (const s of sources) {
    const text = read(s.file);
    if (text === undefined) continue;
    if (text === null) out.push({ file: s.file, quote: s.quote, why: "file not found" });
    else if (typeof text === "object") out.push({ file: s.file, quote: s.quote, why: text.why });
    else if (!withoutBlock(text).includes(s.quote)) out.push({ file: s.file, quote: s.quote });
  }
  return out;
}

/** Whether a `file` of a source may be read under a root: a relative path that never leaves it. */
export const pathOk = (file) => file !== "" && !file.startsWith("/") && !file.split("/").includes("..");

// ---- AGENTS.md section ----

const cite = (src) => {
  if (!src) return "";
  if (src.owner) return ` (owner, ${src.owner}: "${src.says}")`;
  // The section sits in bsoneca/pronto's AGENTS.md: its own files are bare, this repository's are named.
  return ` (${src.file.startsWith("pronto:") ? src.file.slice(7) : `pronto-plugins:${src.file}`}: "${src.quote}")`;
};
const stop = (t) => (/[.!?:]$/.test(t) ? t : `${t}.`);
const rule = (r) => `- ${r.says}${cite(r.src)}`;
const rules = (title, list) => (list?.length ? [`${title}`, ...list.map(rule), ""] : []);
/** A `forbid` list without the entries a rule of `ruled` already says. */
const never = (forbid, ...ruled) => rules("Never:", (forbid ?? []).filter((f) => !ruled.flat().some((r) => r.says === f.says)));

/** `states`, an object `{name: {says, next, src}}` or a list `[{name, says, steps, src}]`, as bullets. */
function statesMd(states) {
  const entries = Array.isArray(states) ? states.map((s) => [s.name, s]) : Object.entries(states);
  return entries.flatMap(([name, s]) => {
    const next = s.next ?? (s.steps ? s.steps.map((x) => (x.actor ? `${x.name} (${x.actor})` : x.name)) : []);
    const mine = s.actor && s.actor !== "none" ? ` Default actor: ${s.actor}.` : "";
    return [`- **${name}**: ${next.length ? `${stop(s.says)} Next: ${next.join(" | ")}.${mine}` : s.says}${cite(s.src)}`, ...subStepsMd(s)];
  });
}

/** The ordered steps of a state that is a sub-machine (an object `steps` with `stepExits`, the lane's `implementing`), nested under its bullet. */
function subStepsMd(s) {
  if (!s.steps || Array.isArray(s.steps)) return [];
  const who = (x) => `${x.actor}${x.model ? `, ${x.model}` : ""}`;
  return [
    ...Object.entries(s.steps).flatMap(([n, x], i) => [
      `  ${i + 1}. **${n}** (${who(x)}): ${stop(x.says)} When: ${x.when}. Next: ${x.next.length ? x.next.join(" | ") : "the lane's next key"}.${cite(x.src)}`,
      ...(x.rules ?? []).map((r) => `     - ${r.says}${cite(r.src)}`),
    ]),
    ...(s.stepExits?.length ? [`  Exits from any step: ${s.stepExits.join(" | ")}.`] : []),
  ];
}

/** The compact line of a state's sub-machine: its step names in order, then the exits. */
const stepsLine = (title, s) => (s?.steps ? [`${title}: ${Object.keys(s.steps).join(", ")}; ${(s.stepExits ?? []).join(" or ")} from any.`] : []);

/** The moves of the issue machine grouped as `event: roles -> how it ends: target`. */
function movesMd(issue) {
  const out = [];
  for (const [event, byRole] of Object.entries(issue.moves)) {
    const groups = new Map();
    for (const [role, byDone] of Object.entries(byRole)) {
      const ds = issue.dones.filter((d) => byDone[d]);
      const same = ds.length === issue.dones.length && ds.every((d) => byDone[d] === byDone[ds[0]]);
      const sig = same ? byDone[ds[0]] : ds.map((d) => `${d}: ${byDone[d]}`).join(", ");
      groups.set(sig, [...(groups.get(sig) ?? []), role]);
    }
    out.push(`- \`${event}\`: ${[...groups].map(([sig, roles]) => `${roles.join("/")} -> ${sig}`).join("; ")}`);
  }
  return out;
}

/** The moves that take an issue to a role ranked before its own: `event: from -> to`, derived from the table. */
function waysBack(issue) {
  const rank = Object.fromEntries(issue.roles.map((r, n) => [r, n]));
  const out = [];
  for (const [event, byRole] of Object.entries(issue.moves)) {
    for (const [from, byDone] of Object.entries(byRole)) {
      for (const to of new Set(Object.values(byDone))) if (rank[to] < rank[from]) out.push(`${event}: ${from} -> ${to}`);
    }
  }
  return out;
}

function issueMd(w) {
  const i = w.issue;
  return [
    "### Issue",
    `States, in order: ${i.roles.join(" -> ")}.`,
    `Ways back: ${waysBack(i).join("; ") || "none"}.`,
    "How an issue ends:",
    ...i.dones.map((d) => `- **${d}**: ${i.doneKinds[d].says}${cite(i.doneKinds[d].src)}`),
    "Where each event takes an issue, by state and how it ends:",
    ...movesMd(i),
    "",
    `Time is work in ${w.measure.work.join(", ")}; wait in ${w.measure.wait.join(", ")}.`,
    "",
    ...rules("Rules:", i.rules),
  ];
}

const queueMd = (w) => ["### Queue", ...rules("Rules:", w.queue.rules)];

const laneMd = (w) => ["### Lane (one session's turn)", ...statesMd(w.lane.states), "", ...rules("Rules:", w.lane.rules), ...never(w.lane.forbid)];

const prMd = (w) => [
  "### Pull request",
  "States, in the order their guards are tried:",
  ...statesMd(w.pr.states),
  "",
  "Reported by `pronto-devflow prstate` before it merges, the agent's duty and no gate automerge enforces:",
  ...w.pr.before.map((b) => `- **${b.name}**: ${b.says}${cite(b.src)}`),
  "",
  ...never(w.pr.forbid),
];

function releaseMd(w) {
  const r = w.release;
  const b = r.bisect;
  return [
    "### Release",
    `gap: ${r.gapMin} min · driver lease: ${r.driverLeaseMin} min`,
    ...statesMd(r.states),
    "",
    `- Driver: ${r.driver.says}${cite(r.driver.src)}`,
    "",
    ...rules("Rules:", r.rules),
    ...never(r.forbid, r.rules),
    "Bisect of a failed release:",
    ...statesMd(b.states),
    "",
    rule(b.toldOnce),
    rule(b.noVerdict),
    "",
    ...never(b.forbid, b.toldOnce, b.noVerdict),
    "Record steps after a release:",
    ...Object.entries(r.record.steps).map(([n, s]) => `- **${n}**: ${stop(s.says)} Ends: ${s.ends.join(" | ")}.${cite(s.src)}`),
    "",
    ...rules("Rules:", r.record.rules),
  ];
}

function notifyMd(w) {
  const n = w.notify;
  const a = n.ownerAsk;
  return [
    "### Notify routes",
    ...Object.entries(n.routes).map(([name, r]) => `- **${name}**: event: ${r.event} · told: ${r.audience} · via: ${r.channel} · once per: ${r.dedup} · closed by: ${r.closedBy}${cite(r.src)}`),
    "",
    ...rules("Rules:", n.rules),
    `Owner ask: marker \`${a.marker}\` · settled by \`${a.settle}\` · kinds: ${[...a.kinds].sort().join(", ")} · never asked: ${a.never.join(", ")}`,
    ...rules("Rules:", a.rules),
  ];
}

const alertsMd = (w) => [
  "### Alerts and errors",
  "Incident (Cloud Monitoring):",
  ...statesMd(w.alerts.incident.states),
  "",
  ...rules("Rules:", w.alerts.incident.rules),
  ...never(w.alerts.incident.forbid),
  "Fingerprint (production error logs):",
  ...statesMd(w.alerts.fingerprint.states),
  "",
  ...never(w.alerts.fingerprint.forbid),
];

const wrap = (lines) => lines.join("\n").replace(/\n{3,}/g, "\n\n").replace(/\n\n(<!-- devflow:workflow end -->)/, "\n$1") + "\n";
const GENERATED = "<!-- Generated from pronto-plugins devflow/workflow*.cue by `pronto-devflow workflow --md`. Not edited by hand. -->";
const names = (states) => (Array.isArray(states) ? states.map((s) => s.name) : Object.keys(states)).join(", ");

/** A rule's wording in the compact block: its `short` when the machine has one, else its text. */
const said = (r) => r.short ?? r.says;

/** One machine of the compact section: its heading and, when it has them, a `States:` line, `lines` of its own,
 * `rules` (each rule's text alone) and `never` (each prohibition's text alone). Never a source quote. */
const machine = (title, { states, lines = [], rules = [], never = [] }) => [
  `### ${title}`,
  ...(states ? [`States: ${names(states)}.`] : []),
  ...lines,
  ...(rules.length ? ["Rules:", ...rules.map((r) => `- ${said(r)}`)] : []),
  ...(never.length ? ["Never:", ...never.map((f) => `- ${said(f)}`)] : []),
  "",
];

/** The compact section of bsoneca/pronto's AGENTS.md: between MD_BEGIN and MD_END, where the rest lives, then
 * each machine's heading, state names, rules and Never lines, without their sources. `workflowFull` has the rest:
 * the issue's moves table, every state's description, steps and actor, the PR's guards and check texts, the
 * notify routes' columns and every source quote. */
export function workflowMd(w) {
  const r = w.release;
  const i = w.issue;
  const a = w.notify.ownerAsk;
  const lines = [
    MD_BEGIN,
    GENERATED,
    "",
    "## The dev flow's rules",
    "",
    "States, rules and prohibitions of each machine; the rest is in `devflow/workflow*.cue` (pronto-plugins):",
    "- `pronto-devflow workflow --full`: every state, step, actor, guard and source.",
    "- `pronto-devflow why <owner/repo>#<n> | <KEY>` (from a repository): an item's state, whose move it is, the next step.",
    "- `pronto-devflow flow <repo>`: the metrics.",
    "",
    ...machine("Issue", { lines: [`States, in order: ${i.roles.join(" -> ")}. Ends: ${i.dones.join(", ")}.`], rules: i.rules }),
    ...machine("Queue", { rules: w.queue.rules }),
    ...machine("Lane (one session's turn)", { states: w.lane.states, lines: stepsLine("Implementing steps", w.lane.states.implementing), rules: w.lane.rules, never: w.lane.forbid }),
    ...machine("Pull request", {
      states: w.pr.states,
      lines: [...w.pr.states.filter((s) => s.short).map((s) => `${s.name}: ${s.short}.`), "Checks before it merges: the agent's duty; automerge enforces none of them (`pronto-devflow prstate <owner/repo>#<n>`):", ...w.pr.before.map((b) => `- ${b.name}: ${said(b)}`)],
      never: w.pr.forbid,
    }),
    ...machine("Release", { states: r.states, lines: [`Driver: ${said(r.driver)}.`], rules: [...r.rules, ...r.record.rules], never: r.forbid }),
    ...machine("Bisect of a failed release", { states: r.bisect.states, rules: [r.bisect.toldOnce, r.bisect.noVerdict], never: r.bisect.forbid }),
    ...machine("Owner asks (notify)", {
      lines: [`Owner ask: marker \`${a.marker}\`, settled by \`${a.settle}\`; kinds: ${[...a.kinds].sort().join(", ")}; never asked: ${a.never.join(", ")}.`],
      rules: [...w.notify.rules, ...a.rules],
    }),
    ...machine("Incident (Cloud Monitoring)", { states: w.alerts.incident.states, rules: w.alerts.incident.rules, never: w.alerts.incident.forbid }),
    ...machine("Fingerprint (production error logs)", { states: w.alerts.fingerprint.states, never: w.alerts.fingerprint.forbid }),
    MD_END,
  ];
  return wrap(lines);
}

const GENERATED_FULL = "<!-- Generated from pronto-plugins devflow/workflow*.cue by `pronto-devflow workflow --full`: the whole text, every state, step, actor, guard and source. Not edited by hand. -->";

/** The whole section, every machine's states, steps, actors and rules, each citing its source (`--full`; devflow/workflow.md). */
export function workflowFull(w) {
  const lines = [
    MD_BEGIN,
    GENERATED_FULL,
    "",
    "## The dev flow's rules",
    "",
    ...issueMd(w),
    "",
    ...queueMd(w),
    ...laneMd(w),
    ...prMd(w),
    ...releaseMd(w),
    ...notifyMd(w),
    ...alertsMd(w),
    MD_END,
  ];
  return wrap(lines);
}

const GENERATED_DIAGRAM = "<!-- Generated from pronto-plugins devflow/workflow_pr.json by `pronto-devflow workflow --diagram` (deno run -A devflow/workflow_cli.ts --diagram > devflow/pr-machine.md). Not edited by hand. -->";
/** A label for a quoted mermaid node: `#` first, then each character mermaid reads as syntax, as its entity code, a newline as a space. */
const mm = (t) => String(t).replace(/#/g, "#35;").replace(/&/g, "#38;").replace(/`/g, "#96;").replace(/\s*\n\s*/g, " ").replace(/"/g, "#quot;").replace(/</g, "#lt;").replace(/>/g, "#gt;").replace(/\|/g, "#124;").replace(/\{/g, "#123;").replace(/\}/g, "#125;");

/** The PR machine as a mermaid flowchart (devflow/pr-machine.md; `--diagram`), from its JSON alone: a state is the first whose guard holds, so the
 * decision chain `facts of the head -> one diamond per state, in order -> yes: the state, no: the next diamond`, the last state reached directly;
 * each state a node of its name and actor, classed by actor, with a note node of its steps (the step facts' steps, `stepFacts` of the machine, once, in a note of their own),
 * and a block of the `before` duties. Node ids: `s<i>` state, `d<i>` its diamond, `n<i>` its note. */
export function prDiagram(m) {
  const states = m.states;
  const actors = [...new Set(states.map((s) => s.actor))];
  const L = ["```mermaid", "flowchart TD", '  start(["facts of the head"])'];
  states.forEach((s, i) => {
    const last = i === states.length - 1;
    const from = i === 0 ? "start" : `d${i - 1}`;
    if (!last) {
      L.push(`  ${from}${i === 0 ? "" : " -- no -->"}${i === 0 ? " --> " : " "}d${i}{"${mm(s.when.map(guardText).join(" | "))}"}`);
      L.push(`  d${i} -- yes --> s${i}`);
    } else L.push(`  ${from} -- no --> s${i}`);
    L.push(`  s${i}["${mm(s.name)}<br/>${mm(s.actor)}"]:::${s.actor}`);
    const steps = (s.steps ?? []).filter((x) => !m.stepFacts.includes(x.name)).map((x) => (x.actor ? `${x.name} (${x.actor})` : x.name));
    if (steps.length) {
      L.push(`  n${i}["${steps.map(mm).join("<br/>")}"]:::note`);
      L.push(`  s${i} -.- n${i}`);
    }
  });
  L.push(`  steps["any open state: ${mm(m.stepFacts.join(", "))}"]:::note`);
  L.push(`  before["before merge, report only:<br/>${m.before.map((b) => mm(b.name)).join("<br/>")}"]:::note`);
  const colour = { agent: "#dbeafe,#1d4ed8", lead: "#ede9fe,#6d28d9", owner: "#fee2e2,#b91c1c", automerge: "#dcfce7,#15803d", none: "#f3f4f6,#6b7280" };
  for (const a of actors) {
    const [fill, stroke] = (colour[a] ?? colour.none).split(",");
    L.push(`  classDef ${a} fill:${fill},stroke:${stroke},color:#111`);
  }
  L.push("  classDef note fill:#fff,stroke:#9ca3af,color:#374151,font-size:12px", "```");
  return wrap(["# The PR machine", "", GENERATED_DIAGRAM, "", "A pull request is in the first state, top to bottom, whose guard holds on the facts read for its head; each node is coloured by the state's default actor (a step's own actor, in brackets, takes over when it holds).", "", ...L]);
}

const GENERATED_JOURNEY = "<!-- Generated from pronto-plugins devflow/workflow.json by `pronto-devflow workflow --journey` (deno run -A devflow/workflow_cli.ts --journey > devflow/journey.md). Not edited by hand. -->";
const at = (o, path) => path.split(".").reduce((x, k) => (x == null ? undefined : x[k]), o);

/** The whole path of a piece of work as a mermaid state diagram (devflow/journey.md; `--journey`), from workflow.json alone: the issue's states (`issue.roles`); the board's moves up to a pull request
 * (`journey.boardMoves`); one transition for each (from, to) pair of `issue.moves`, labelled by its events (an event that differs by done kind carries the kinds), the states that agree on everything
 * being one composite `Working`; each of `journey.composites` as a composite state (its machine's states and `next`) or, for a list of guarded states, one state noting them in order, entered and
 * left by `journey.links` (the CUE says which keys each relies on, and this throws when one is gone). Ids: `i_<state>` issue, `<composite id>_<state>` inside a composite. */
export function journeyDiagram(w) {
  for (const l of w.journey.links) for (const k of l.keys) if (at(w, k) === undefined) throw new Error(`journey: ${k} (used by the link ${l.from} -> ${l.to}) is not in workflow.json`);
  const id = (p, n) => `${p}_${String(n).replace(/[^A-Za-z0-9]/g, "_")}`;
  const { moves, doneKinds, roles } = w.issue;
  const kinds = w.issue.dones;
  const out = (st) => Object.fromEntries(Object.entries(moves).filter(([, f]) => f[st]).map(([e, f]) => [e, f[st]]));
  const sig = (st) => JSON.stringify(out(st));
  const group = [];
  for (const st of roles) {
    if (!Object.keys(out(st)).length || (group.length && sig(st) !== sig(group[0]))) break;
    group.push(st);
  }
  const node = (st) => id("i", st);
  const comps = w.journey.composites;
  const end = (n) => (comps.some((c) => c.id === n) ? n : node(n));
  const board = w.journey.boardMoves;
  const inGroup = (m) => group.includes(m.from) && group.includes(m.to);
  const L = ["```mermaid", "stateDiagram-v2", "  direction TB", ...roles.map((x) => `  state "${mm(x)}" as ${node(x)}`), `  [*] --> ${node(roles[0])}`];
  L.push("  state Working {", ...board.filter(inGroup).map((m) => `    ${node(m.from)} --> ${node(m.to)}: ${mm(m.says)}`), "  }");
  for (const m of board.filter((m) => !inGroup(m))) L.push(`  ${group.includes(m.from) ? "Working" : node(m.from)} --> ${node(m.to)}: ${mm(m.says)}`);
  const edges = new Map();
  for (const st of roles) {
    if (group.includes(st) && st !== group[0]) continue;
    for (const [ev, byKind] of Object.entries(out(st))) {
      const to = {};
      for (const [k, t] of Object.entries(byKind)) (to[t] ??= []).push(k);
      for (const [t, ks] of Object.entries(to)) {
        const key = `${st}\u0000${t}`;
        if (!edges.has(key)) edges.set(key, { from: st, to: t, evs: [] });
        edges.get(key).evs.push(kinds.every((k) => ks.includes(k)) ? ev : `${ev} (${kinds.filter((k) => ks.includes(k)).join(", ")})`);
      }
    }
  }
  const back = (e) => roles.indexOf(e.to) < roles.indexOf(e.from);
  const arrow = (e) => `${group.includes(e.from) ? "Working" : node(e.from)} --> ${node(e.to)}: ${mm(e.evs.join(" / "))}`;
  for (const e of edges.values()) if (!back(e)) L.push(`  ${arrow(e)}`);
  for (const c of comps) {
    const m = c.machine ? w[c.machine].states : undefined;
    L.push(`  state "${mm(c.label)}" as ${c.id}`);
    if (Array.isArray(m)) L.push(`  note right of ${c.id}`, `    guards, first that holds: ${m.map((s) => mm(s.name)).join(", ")}`, ...(c.detail ? [`    detail: ${mm(c.detail)}`] : []), "  end note");
    else if (m) {
      const names = Object.keys(m);
      // a state that is itself a sub-machine (`steps`) is a composite inside: its steps in order, entered at the first and left by the state's own `next`
      const sub = (n) => (m[n].steps && !Array.isArray(m[n].steps) ? Object.keys(m[n].steps) : []);
      L.push(
        `  state ${c.id} {`,
        ...names.map((n) => `    state "${mm(n)}" as ${id(c.id, n)}`),
        ...names.flatMap((n) => (m[n].next ?? []).map((x) => `    ${id(c.id, n)} --> ${id(c.id, x)}`)),
        ...names.flatMap((n) => (sub(n).length ? [`    state ${id(c.id, n)} {`, `      [*] --> ${id(id(c.id, n), sub(n)[0])}`, ...sub(n).map((k) => `      state "${mm(k)}" as ${id(id(c.id, n), k)}`), ...sub(n).flatMap((k) => m[n].steps[k].next.map((x) => `      ${id(id(c.id, n), k)} --> ${id(id(c.id, n), x)}`)), `      ${id(id(c.id, n), sub(n).at(-1))} --> [*]`, "    }"] : [])),
        "  }",
      );
    }
  }
  for (const l of w.journey.links) L.push(`  ${end(l.from)} --> ${end(l.to)}: ${mm(l.says)}`);
  // a move back up the spine (closed, rolledback) closes a cycle, which the layout answers by putting `done` above `live`: closed stays a transition, a move out of `done` is its note
  for (const e of edges.values()) {
    if (!back(e)) continue;
    if (e.from === "done") L.push(`  note right of ${node(e.from)}`, `    ${mm(e.evs.join(" / "))}: back to ${mm(e.to)}`, "  end note");
    else L.push(`  ${arrow(e)}`);
  }
  L.push(`  ${node("done")} --> [*]`, "```");
  const legend = Object.entries(doneKinds).map(([k, d]) => `- **${k}**: ${d.says}`);
  return wrap(["# The journey of a piece of work", "", GENERATED_JOURNEY, "", "From an issue's creation to production, drawn as one state machine. The issue's own states run top to bottom; the lane, the pull request, the release and the flag flip are states it enters and leaves; an issue ends in one of three ways, each a transition into `done`. Every state, transition and label comes from `workflow.json` (the CUE export of `workflow*.cue`); only the layout is code. The pull request machine is in detail in [pr-machine.md](pr-machine.md).", "", "How an issue ends (`issue.doneKinds`):", ...legend, "", ...L]);
}

/** The `[begin, end]` line numbers of each generated block of `lines`: a marker counts only as a whole line. */
function pairsOf(lines) {
  const pairs = [];
  let open = -1;
  lines.forEach((l, n) => {
    if (l.trimEnd() === MD_BEGIN) {
      if (open >= 0) throw new Error("a begin marker inside a block");
      open = n;
    } else if (l.trimEnd() === MD_END) {
      if (open < 0) throw new Error("an end marker with no begin");
      pairs.push([open, n]);
      open = -1;
    }
  });
  if (open >= 0) throw new Error("a begin marker with no end");
  return pairs;
}

/** The generated block of an AGENTS.md text (markers included), or null with no markers. Throws for more than
 * one pair or an unpaired marker. */
export function blockOf(text) {
  const lines = text.split("\n");
  const pairs = pairsOf(lines);
  if (pairs.length > 1) throw new Error(`${pairs.length} generated blocks, one expected`);
  return pairs.length ? lines.slice(pairs[0][0], pairs[0][1] + 1).join("\n") + "\n" : null;
}

/** `text` without its generated block(s). */
export function withoutBlock(text) {
  const lines = text.split("\n");
  let pairs;
  try {
    pairs = pairsOf(lines);
  } catch {
    // Unpaired markers: everything from the first begin marker to the last end marker (or the end) is the block.
    const a = lines.findIndex((l) => l.trimEnd() === MD_BEGIN);
    if (a < 0) return text;
    const z = lines.findLastIndex((l) => l.trimEnd() === MD_END);
    return lines.filter((_, n) => n < a || (z > a && n > z)).join("\n");
  }
  return lines.filter((_, n) => !pairs.some(([a, b]) => n >= a && n <= b)).join("\n");
}

// ---- Flow dashboard ----

const DAY = 86400000;
const ORDER = ["backlog", "refine", "ready", "implementing", "review", "merged", "live", "done"];
const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
const days = (ms) => `${(ms / DAY).toFixed(1)}d`;
const pct = (x) => `${Math.round(x * 100)}%`;
// Brasília has no daylight saving time (since 2019): UTC-3 all year.
const brtDate = (ms) => new Date(ms - 3 * 3600000).toISOString();
const brtDay = (ms) => brtDate(ms).slice(0, 10);
const brt = (at) => {
  const ms = Date.parse(at);
  return Number.isFinite(ms) ? `${brtDay(ms)} ${brtDate(ms).slice(11, 16)} BRT` : "?";
};

/** The flow dashboard as one self-contained page (no script, no external asset). `data` is what `flow --json` prints (devflow/stats.cue #FlowSnapshot): `{at, window, stats, transitions,
 * waiting}` (`waiting`: the open issues in each wait state, `{key, state, role, since}`) and, from change 3, `machines`, `lead`, `previous`, `compare`, `unavailable` and `dora`. It may be a
 * file saved earlier, so every string and number in it is untrusted: strings are escaped, numbers shown only when finite. The verdict is recomputed with flow.js `flowVerdict(data)`, so
 * the page's is the verb's. `opts.now` (an ISO time) is the page's time when `data.at` is none, and the age of each waiting item;
 * `opts.roleOf` maps a state's name to its role (default: its name in lower case). */
export function flowHtml(data, opts = {}) {
  const { window: win, stats, transitions = [] } = data;
  const roleOf = (name) => opts.roleOf?.[name] ?? (typeof data.stateRoles?.[name] === "string" ? data.stateRoles[name] : null) ?? String(name).toLowerCase();
  const work = new Set(["refine", "implementing"]);
  const roleNames = Object.keys(stats.roles ?? {});
  const roleList = [...ORDER.filter((r) => roleNames.includes(r)), ...roleNames.filter((r) => !ORDER.includes(r)).sort()];
  const isWork = (r) => (opts.work ?? work).has(r);
  const num = (x) => (typeof x === "number" && Number.isFinite(x) ? x : null);
  const dur = (ms) => {
    const x = num(ms);
    if (x === null) return "n/a";
    return x >= DAY ? days(x) : x >= 3600000 ? `${(x / 3600000).toFixed(1)}h` : `${Math.round(x / 60000)}m`;
  };
  // Shares to a tenth of a percent: they are kept to 0.001 and add up to exactly 1, so these add up to 100.0%.
  // A figure `{p50, p85, count}` over no sample is n/a, never 0m.
  const durV = (v, key = "p50") => dur(timeOf(v, key));
  // With issues still waiting for a release counted at their wait so far (`open`), a time is a lower bound: `≥` before it.
  const durB = (v, key = "p50") => `${num(v?.open) > 0 ? "≥ " : ""}${durV(v, key)}`;
  const sh = (x) => (num(x) === null ? "n/a" : `${(x * 100).toFixed(1)}%`);
  const cnt = (x) => (num(x) === null ? "n/a" : String(Math.round(x)));
  const td = (...cells) => `<tr>${cells.map((c) => `<td>${esc(c)}</td>`).join("")}</tr>`;
  const th = (...cells) => `<thead><tr>${cells.map((c) => `<th>${esc(c)}</th>`).join("")}</tr></thead>`;
  const entries = (o) => (o && typeof o === "object" && !Array.isArray(o) ? Object.entries(o) : []);

  const W = 800;
  const kpi = (label, value) => `<div class="kpi"><div class="v">${esc(value)}</div><div class="l">${esc(label)}</div></div>`;
  const kpis = [
    kpi("lead p50 / p85", stats.lead ? `${days(stats.lead.p50)} / ${days(stats.lead.p85)}` : "n/a"),
    kpi("lead to merged p50 / p85", stats.leadToMerged ? `${days(stats.leadToMerged.p50)} / ${days(stats.leadToMerged.p85)}` : "n/a"),
    kpi("throughput", `${stats.perDay}/day`),
    kpi("flow efficiency", stats.efficiency === null || stats.efficiency === undefined ? "n/a" : pct(stats.efficiency)),
    kpi("biggest wait", stats.biggestWait ? `${stats.biggestWait.role} ${pct(stats.biggestWait.share)}` : "none"),
  ].join("");

  // Stacked bar of each role's p50, in flow order; wait roles are dashed and lighter.
  const totalP50 = roleList.reduce((a, r) => a + stats.roles[r].p50, 0);
  let x = 0;
  const segs = roleList.map((r) => {
    const w = totalP50 ? (stats.roles[r].p50 / totalP50) * W : 0;
    const seg = `<rect class="${isWork(r) ? "work" : "wait"}" x="${x.toFixed(1)}" y="10" width="${w.toFixed(1)}" height="34"><title>${esc(r)}: p50 ${days(stats.roles[r].p50)}</title></rect>`;
    const label = w > 46 ? `<text x="${(x + w / 2).toFixed(1)}" y="31" text-anchor="middle" class="seg">${esc(r)}</text>` : "";
    x += w;
    return seg + label;
  }).join("");
  const bar = `<svg viewBox="0 0 ${W} 54" width="100%" role="img" aria-label="p50 time per role">${segs}</svg>`;
  const rows = roleList.map((r) => `<tr><td>${esc(r)}</td><td>${isWork(r) ? "work" : "wait"}</td><td>${days(stats.roles[r].p50)}</td><td>${days(stats.roles[r].p85)}</td><td>${sh(stats.roles[r].share)}</td></tr>`).join("");

  // Where each item is, from its transitions: the state of its last one.
  const byKey = new Map();
  for (const t of [...transitions].sort((a, b) => Date.parse(a.at) - Date.parse(b.at))) byKey.set(t.key, [...(byKey.get(t.key) ?? []), t]);
  const times = transitions.map((t) => Date.parse(t.at)).filter(Number.isFinite);
  const stateNames = [];
  for (const t of transitions) if (!stateNames.includes(t.to)) stateNames.push(t.to);
  const rank = (n) => (ORDER.includes(roleOf(n)) ? ORDER.indexOf(roleOf(n)) : ORDER.length);
  stateNames.sort((a, b) => rank(a) - rank(b) || a.localeCompare(b));
  let cfd = "<p>No completed item in the window.</p>";
  if (times.length) {
    const last = Date.parse(`${brtDay(Math.max(...times))}T00:00:00-03:00`);
    // At most the last 60 days are drawn, so a stray time never makes the loop long.
    const first = Math.max(Date.parse(`${brtDay(Math.min(...times))}T00:00:00-03:00`), last - 60 * DAY);
    const dayList = [];
    for (let d = first; d <= last; d += DAY) dayList.push(d);
    const body = dayList.slice(-60).map((d) => {
      const end = d + DAY;
      const counts = Object.fromEntries(stateNames.map((n) => [n, 0]));
      for (const ts of byKey.values()) {
        const at = ts.filter((t) => Date.parse(t.at) < end).pop();
        if (at) counts[at.to]++;
      }
      return `<tr><td>${brtDay(d)}</td>${stateNames.map((n) => `<td>${counts[n]}</td>`).join("")}</tr>`;
    }).join("");
    cfd = `<table><thead><tr><th>day (BRT, end of day)</th>${stateNames.map((n) => `<th>${esc(n)}</th>`).join("")}</tr></thead><tbody>${body}</tbody></table>`;
  }

  // The ten oldest in each wait state: the open issues `flow` read, by when they entered it.
  const nowMs = opts.now ? Date.parse(opts.now) : NaN;
  const waitRoles = roleList.filter((r) => !isWork(r) && r !== "done");
  const waiting = data.waiting ?? [];
  const stuck = waitRoles.map((r) => {
    const items = waiting.filter((x) => x.role === r).sort((a, b) => Date.parse(a.since) - Date.parse(b.since)).slice(0, 10);
    if (!items.length) return "";
    const li = items.map((x) => `<tr><td>${esc(x.key)}</td><td>${brt(x.since)}</td><td>${Number.isFinite(nowMs) ? days(Math.max(0, nowMs - Date.parse(x.since))) : ""}</td></tr>`).join("");
    return `<h3>${esc(r)}</h3><table><thead><tr><th>item</th><th>since</th><th>age</th></tr></thead><tbody>${li}</tbody></table>`;
  }).join("") || "<p>No open issue waits in a wait state.</p>";


  // ---- Change 3: the verdict, the lead time from Ready, this window against the last, and each machine. ----
  const asOf = (() => {
    const t = Date.parse(data.at ?? "");
    const ms = Number.isFinite(t) ? t : Date.parse(opts.now ?? "");
    return Number.isFinite(ms) ? `as of ${brt(new Date(ms).toISOString()).slice(11)}` : "";
  })();
  const un = unreadOf(data);
  const verdict = flowVerdict({ window: win, ...data, lead: data.lead ?? null, compare: Array.isArray(data.compare) ? data.compare : [], unavailable: Array.isArray(data.unavailable) ? data.unavailable : [] });
  const unavailable = Array.isArray(data.unavailable) ? data.unavailable : [];
  const banner = unavailable.length ? `<div class="banner"><p>Partial: ${unavailable.length} ${unavailable.length === 1 ? "source" : "sources"} could not be read, so what follows leaves them out.</p><ul>${unavailable.map((u) => `<li>${esc(u)}</li>`).join("")}</ul></div>` : "";
  const noteList = Array.isArray(data.notes) && data.notes.length ? `<div class="box"><p class="key">Notes on what was read (not errors):</p><ul>${data.notes.map((u) => `<li>${esc(u)}</li>`).join("")}</ul></div>` : "";
  const head = `<p class="verdict">${esc(verdict)}</p>${asOf ? `<p class="asof">${esc(asOf)}</p>` : ""}${banner}${noteList}`;

  const stateTable = (states, bound = []) => {
    const rs = entries(states).map(([name, v]) => td(name, durV(v), durV(v, "p85"), sh(v?.share), num(v?.unknownShare) ? `${sh(v.unknownShare)}${bound.includes(name) ? ", an upper bound" : ""}` : "0.0%")).join("");
    return rs ? `<table>${th("state", "p50", "p85", "share of time", "unknown")}<tbody>${rs}</tbody></table>` : "<p>No time to show.</p>";
  };
  // A bar of the parts of a whole: `parts` are `[name, share, dashed]`, in order.
  const bar5 = (parts, label) => {
    let bx = 0;
    const total = parts.reduce((a, p) => a + (num(p[1]) ?? 0), 0);
    const segs = parts.map(([name, share, wait], i) => {
      const w = total && num(share) ? (share / total) * W : 0;
      const seg = `<rect class="${wait ? "wait" : "work"}" x="${bx.toFixed(1)}" y="10" width="${w.toFixed(1)}" height="30" opacity="${(wait ? 1 : 1 - 0.12 * (i % 4)).toFixed(2)}"><title>${esc(name)}: ${sh(share)}</title></rect>`;
      const text = w > 54 ? `<text x="${(bx + w / 2).toFixed(1)}" y="29" text-anchor="middle" class="seg">${esc(name)}</text>` : "";
      bx += w;
      return seg + text;
    }).join("");
    return `<svg viewBox="0 0 ${W} 50" width="100%" role="img" aria-label="${esc(label)}">${segs}</svg>`;
  };

  const lead = data.lead && typeof data.lead === "object" ? data.lead : null;
  const STAGES = [["ready", "Ready wait", true], ["work", "work", false], ["pr", "PR states", false], ["gap", "release gap", true], ["run", "release run", false]];
  let leadSection = un.board ? "<p>The board was not read, so there is no lead time.</p>" : "<p>No issue reached Merged, Live or Done in the window.</p>";
  if (lead) {
    const stages = lead.stages ?? {};
    // A stage that is null (the gap and the run, with the pull requests or the releases not read) says which source, never 0.
    const unreadWhich = `${un.release ? "releases" : "pull requests"} not read`;
    const rowsL = STAGES.map(([id, name, wait]) => (stages[id] === null ? td(`${id} (${name}, ${wait ? "wait" : "work"})`, `n/a (${unreadWhich})`, "n/a", "n/a", "n/a") : td(`${id} (${name}, ${wait ? "wait" : "work"})`, durB(stages[id]), durB(stages[id], "p85"), sh(stages[id]?.share), sh(stages[id]?.unknownShare)))).join("");
    const prParts = entries(lead.prStates).map(([name, v]) => [name, v?.share, false]);
    const prRows = entries(lead.prStates).map(([name, v]) => td(name, sh(v?.share), sh(v?.unknownShare))).join("");
    const dora = data.dora && typeof data.dora === "object" ? data.dora : null;
    const doraRows = dora ? entries(dora.apps).map(([app, v]) => td(app, num(v?.leadTimeH) === null ? "n/a" : `${v.leadTimeH.toFixed(1)}h`, num(v?.leadTimeToProductionH) === null ? "n/a" : `${v.leadTimeToProductionH.toFixed(1)}h`, num(v?.deployPerWeek) === null ? "n/a" : `${v.deployPerWeek.toFixed(1)}/week`)).join("") : "";
    const doraAt = dora ? brt(dora.at) : "";
    const doraBox = dora ? `<div class="box"><h3>pronto DORA (tools/metrics/dashboard.ts), as of ${esc(doraAt.slice(11))}: first commit → merge, merge → served</h3><p class="key">Read beside ours, never mixed into them: the DORA lead time starts at the first commit, ours at Ready.</p>${doraRows ? `<table>${th("app", "first commit → merge", "merge → served", "deploys")}<tbody>${doraRows}</tbody></table>` : "<p>No figure for any app.</p>"}</div>` : "";
    leadSection = `${bar5(STAGES.map(([id, , wait]) => [id, stages[id]?.share, wait]), "share of the lead time in each stage")}
<p class="key">Solid: work. Dashed, lighter: wait. Ready to merge p50 ${durB(lead.toMerge)} p85 ${durB(lead.toMerge, "p85")} (${cnt(lead.toMerge?.count)}); Ready to release ${un.release || un.pr || !lead.toRelease ? `n/a (${un.release ? "releases" : "pull requests"} were not read)` : `p50 ${durB(lead.toRelease)} p85 ${durB(lead.toRelease, "p85")} (${cnt(lead.toRelease?.count)}${num(lead.toRelease?.open) > 0 ? `, ${cnt(lead.toRelease.open)} still waiting` : ""})`}.</p>
<table>${th("stage", "p50", "p85", "share of lead", "unknown")}<tbody>${rowsL}</tbody></table>
<h3>The PR stage, by state</h3>
${prParts.length ? `${bar5(prParts, "share of the PR stage in each state")}<table>${th("state", "share of the PR stage", "unknown")}<tbody>${prRows}</tbody></table>` : "<p>No PR time.</p>"}
<p class="key">${plural(cnt(lead.count), "issue")}: ${un.release || un.pr ? `${un.release ? "the releases were not read" : "the pull requests were not read"}, so what was released is not known` : "noRun" in lead ? `${cnt(lead.released)} released, ${cnt(lead.notReleased)} still waiting for a release (counted at its wait so far, marked ≥), ${cnt(lead.noRun)} with no release run to wait for` : `${cnt(lead.released)} released, ${cnt(lead.notReleased)} not yet released`}${un.pr ? `${un.release ? "; the pull requests were not read either, so none" : ", and none"} is counted as linked, unlinked or a follow-up (review and merged entries stand for them)` : `, ${cnt(lead.noRelease)} with no release app, ${cnt(lead.unlinked)} with no linked pull request (their review and merged entries stand for it), ${cnt(lead.unread)} whose linked pull requests were not read (the same), and ${cnt(lead.followUps)} follow-up pull requests, opened after their issue merged, left out`}.</p>
${doraBox}`;
  }

  // The bottleneck ranking (flow.js bottlenecks): every figure is a number printed through sh/dur/cnt, every name through esc.
  const bn = data.bottlenecks && typeof data.bottlenecks === "object" ? data.bottlenecks : null;
  const bnRows = Array.isArray(bn?.rows) ? bn.rows.filter((r) => r && typeof r === "object") : [];
  let bottleneckSection = "<p>No bottleneck ranking in this snapshot.</p>";
  if (bn && bnRows.length) {
    const rowsOf = (kind) => bnRows.filter((r) => r.kind === kind).map((r, n) => td(String(n + 1), r.machine, r.stage, r.state, sh(r.share), dur(r.p50), dur(r.p85), cnt(r.items), sh(r.unknownShare))).join("");
    const table = (title, kind) => {
      const rs = rowsOf(kind);
      return rs ? `<h3>${esc(title)}</h3><table>${th("rank", "machine", "stage", "state", "share of lead", "p50", "p85", "issues", "unknown")}<tbody>${rs}</tbody></table>` : `<h3>${esc(title)}</h3><p>None.</p>`;
    };
    bottleneckSection = `${bar5([["wait", bn.wait, true], ["work", bn.work, false], ["unknown", bn.unknown, false]], "share of the lead time waiting, working and unknown")}
${bar5(["issue", "pr", "release"].map((m) => [m, bn.byMachine?.[m], false]), "share of the lead time in each machine")}
<p class="key">${plural(cnt(bn.count), "issue")} from Ready: waiting ${sh(bn.wait)}, working ${sh(bn.work)}, unknown ${sh(bn.unknown)}. By machine: issue ${sh(bn.byMachine?.issue)}, pull request ${sh(bn.byMachine?.pr)}, release ${sh(bn.byMachine?.release)}. Whether a row is wait or work is data in workflow_pr.cue and workflow.cue, never decided here.</p>
${table("Waits", "wait")}${table("Work", "work")}${bnRows.some((r) => r.kind === "unknown") ? table("Unknown", "unknown") : ""}
<p class="key">${bn.open === null ? `Time waiting for a release is not known: the ${un.release ? "releases" : "pull requests"} were not read.` : num(bn.open) === null ? "Time not yet released is not counted: an unreleased issue adds nothing to the release gap and run." : `An issue still waiting for a release counts at its wait so far, up to the end of the window: ${cnt(bn.open)} waiting.`} Unknown is time no state covers (a pull request not read, no open pull request, a gap no release stay covers).</p>`;
  }

  // What if (whatif.js): one box for each what-if, each against today's policy alone. Every figure is a number through dur/cnt, every name through esc, and the sentences are fixed ones keyed by id.
  const wi = (Array.isArray(data.whatif) ? data.whatif : []).filter((w) => w && typeof w === "object" && Array.isArray(w.figures));
  const whatIfSection = wi.map((w) => {
    const said = (id) => (Object.hasOwn(FIGURE_LABELS, id) ? FIGURE_LABELS[id] : String(id));
    const differs = (Array.isArray(w.differs) ? w.differs : []).map(said).join(", ");
    const badge = w.empty === true ? "replays today: not checked (no samples)" : w.exact === true ? "replays today: yes: today's policy replayed gives the observed figures" : `replays today: no, values withheld (${differs || "the figures that differ are not named"})`;
    const shown = (name, x, n) => (num(x) === null || (!COUNT_FIGURES.includes(name) && n === 0) ? "n/a" : COUNT_FIGURES.includes(name) ? cnt(x) : dur(x));
    const rows = w.figures.filter((f) => f && typeof f === "object").map((f) => td(said(f.name), shown(f.name, f.observed, f.n?.[0]), w.exact === true ? shown(f.name, f.whatif, f.n?.[1]) : "withheld", w.exact === true ? String(f.say ?? "") : "")).join("");
    const bounds = entries(w.bounds).filter(([id, n]) => Object.hasOwn(ASSUMPTION_SAYS, id) && num(n) !== null && n > 0).map(([id, n]) => `<li>${esc(ASSUMPTION_SAYS[id](n, w))}</li>`).join("");
    return `<div class="box"><h3>${esc(`what if ${whatIfName(w)}`)} (today ${esc(w.today === null ? "no cap" : String(w.today))}${w.todayVaries === true ? ", varies" : ""})</h3><p class="banner">${esc(badge)}${w.partial === true ? ` · partial data${Array.isArray(w.missing) && w.missing.length ? ` (${w.missing.map((x) => esc(x)).join(", ")} not read)` : ""}` : ""}</p>
<table>${th("figure", "observed", "what if", "change")}<tbody>${rows}</tbody></table>${Number.isInteger(w.releasedOnlyByPolicy) && w.releasedOnlyByPolicy > 0 ? `<p class="key">${esc(`releasedOnlyByPolicy: ${w.releasedOnlyByPolicy} ${w.releasedOnlyByPolicy === 1 ? "issue the policy would also release" : "issues the policy would also release"} (not in the figures)`)}</p>` : ""}${bounds ? `<p class="key">Assumed, and counted:</p><ul class="key">${bounds}</ul>` : ""}</div>`;
  }).join("");

  const compare = (Array.isArray(data.compare) ? data.compare : []).filter((c) => c && typeof c === "object");
  const NAMES = { readyToMerge: "Ready to merge, p50", prToMerge: "PR creation to merge, p50", redShare: "pull requests that went red", releaseSuccess: "release success" };
  const isShare = (n) => n === "redShare" || n === "releaseSuccess";
  const compareRows = compare.map((c) => td(NAMES[c.name] ?? String(c.name), c.n?.[0] === 0 ? "n/a" : isShare(c.name) ? sh(c.cur) : dur(c.cur), c.n?.[1] === 0 ? "n/a" : isShare(c.name) ? sh(c.prev) : dur(c.prev), `${cnt(c.n?.[0])} vs ${cnt(c.n?.[1])}`, String(c.say ?? ""))).join("");
  const compareSection = compareRows ? `<table>${th("metric", "this window", "last window", "n", "change")}<tbody>${compareRows}</tbody></table>` : "<p>No comparison.</p>";

  const pr = data.machines?.pr;
  let prSection = un.pr ? "<p>Pull requests were not read.</p>" : "<p>No pull request finished in the window.</p>";
  if (pr) {
    const dist = entries(pr.rounds?.dist).map(([k, v]) => td(k, cnt(v))).join("");
    prSection = `<div class="kpis">${kpi("merged per day", `${cnt(pr.merged)} merged, ${num(pr.perDay) === null ? "n/a" : pr.perDay}/day`)}${kpi("to merge p50 / p85", `${durV(pr.toMerge)} / ${durV(pr.toMerge, "p85")}`)}${kpi("went red", `${sh(pr.red?.share)} (${cnt(pr.red?.prs)} of ${cnt(pr.count)})`)}${kpi("red fixed p50 / p85", `${durV(pr.red?.fix)} / ${durV(pr.red?.fix, "p85")}`)}${kpi("Codex rounds p50 / p85 / max", `${cnt(pr.rounds?.p50)} / ${cnt(pr.rounds?.p85)} / ${cnt(pr.rounds?.max)}`)}</div>
<p class="key">${pr.partial === true ? "Not every pull request was read, so these figures are not compared with the last window. " : ""}${cnt(pr.closed)} closed unmerged; ${cnt(pr.red?.unfixed)} red stays ended by a close; ${cnt(pr.rounds?.unknown)} merged with no round known.</p>
<h3>Codex rounds of the merged</h3><table>${th("rounds", "pull requests")}<tbody>${dist}</tbody></table>
<h3>Time in each state</h3>${stateTable(pr.states)}
<p class="key">conflict is never recorded: checking and green time may include conflict.</p>`;
  }

  const rel = data.machines?.release;
  let relSection = un.release ? "<p>Releases were not read.</p>" : "<p>No release ran in the window.</p>";
  if (rel) {
    const causes = entries(rel.causes).map(([k, v]) => td(k, cnt(v))).join("");
    const steps = entries(rel.steps).map(([k, v]) => td(k, durV(v), durV(v, "p85"), cnt(v?.count))).join("");
    relSection = `<div class="kpis">${kpi("runs", cnt(rel.runs))}${kpi("released / failed / stopped", `${cnt(rel.outcomes?.released)} / ${cnt(rel.outcomes?.failed)} / ${cnt(rel.outcomes?.stopped)}`)}${kpi("success", rel.success === null || rel.success === undefined ? "n/a" : sh(rel.success))}${kpi("run p50 / p85", `${durV(rel.run)} / ${durV(rel.run, "p85")}`)}</div>
<h3>Failed or stopped, by cause</h3>${causes ? `<table>${th("cause", "runs")}<tbody>${causes}</tbody></table>` : "<p>None.</p>"}
<h3>Time in each step</h3>${steps ? `<table>${th("step", "p50", "p85", "n")}<tbody>${steps}</tbody></table>` : "<p>No step time.</p>"}
<h3>Time in each state</h3>${stateTable(rel.states, ["failed"])}
<p class="key">Each stay is one sample. A failed stay lasts until the loop handles the run, which the log does not say: where it is unknown, its time is an upper bound.</p>`;
  }

  const issue = data.machines?.issue;
  const laneRows = entries(issue?.lanes).map(([lane, v]) => td(lane, cnt(v?.done), num(v?.perDay) === null ? "n/a" : String(v.perDay), v?.wip === null || v?.wip === undefined ? "n/a" : cnt(v.wip))).join("");
  const laneSection = un.board ? "<p>The board was not read.</p>" : laneRows ? `<table>${th("lane", "done in the window", "per day", "in work now")}<tbody>${laneRows}</tbody></table>` : "<p>No lane figures.</p>";

  const style = `:root{--bg:#fff;--fg:#1d2330;--mut:#5b6475;--line:#d7dbe3;--work:#2f6fdb;--wait:#9db8ea;--card:#f4f6fa}
@media (prefers-color-scheme:dark){:root{--bg:#14171f;--fg:#e6e9f0;--mut:#9aa3b5;--line:#2c3342;--work:#6ea0ff;--wait:#3a5a96;--card:#1c212c}}
body{margin:0;padding:16px;background:var(--bg);color:var(--fg);font:15px/1.45 system-ui,sans-serif;max-width:960px}
h1{font-size:20px;margin:0 0 4px}h2{font-size:17px;margin:28px 0 8px}h3{font-size:14px;margin:16px 0 4px;text-transform:capitalize}
.sub{color:var(--mut);margin:0 0 16px}.kpis{display:flex;flex-wrap:wrap;gap:10px}
.kpi{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:10px 14px;min-width:130px}
.kpi .v{font-size:20px;font-weight:600}.kpi .l{color:var(--mut);font-size:12px}
table{border-collapse:collapse;width:100%;font-size:13px}th,td{border-bottom:1px solid var(--line);padding:4px 8px;text-align:left}
.cfd{overflow-x:auto}
rect.work{fill:var(--work)}rect.wait{fill:var(--wait);stroke:var(--work);stroke-dasharray:4 3}
text.seg{fill:var(--fg);font:12px system-ui,sans-serif}
.key{color:var(--mut);font-size:12px}
.verdict{font-size:17px;font-weight:600;margin:0 0 4px}.asof{color:var(--mut);margin:0 0 12px}
.banner{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:6px 14px;margin:8px 0}.box{background:var(--card);border:1px solid var(--line);border-radius:8px;padding:6px 14px;margin:12px 0}`;
  const stamp = Number.isFinite(nowMs) ? ` · generated ${brt(opts.now)}` : "";
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Flow, last ${esc(win)} days</title><style>${style}</style></head><body>
<h1>Flow, last ${esc(win)} days</h1>
${head}
<h2>Lead time from Ready</h2>
${leadSection}
<h2>Bottlenecks</h2>
${bottleneckSection}
<h2>This window against the last</h2>
${compareSection}
${whatIfSection ? `<h2>What if</h2>\n<p class="key">Each change of policy on its own, against today's: the events it moves replayed through the same machines and the figures computed again. A model, exact only at today's policy.</p>\n${whatIfSection}` : ""}
<h2>Pull requests</h2>
${prSection}
<h2>Releases</h2>
${relSection}
<h2>Lanes</h2>
${laneSection}
${un.board ? `<h2>Time in each role</h2>
<p>The board was not read, so there are no role times, completed items, waiting issues or lanes${stamp}. Times in BRT.</p>
` : `<h2>Time in each role</h2>
<p class="sub">${esc(stats.count)} items reached Merged, Live or Done${stamp}. Times in BRT.</p>
<div class="kpis">${kpis}</div>
<h3>p50 of each role</h3>
${bar}
<p class="key">Solid: work. Dashed, lighter: wait.</p>
<table><thead><tr><th>role</th><th>kind</th><th>p50</th><th>p85</th><th>share of time</th></tr></thead><tbody>${rows}</tbody></table>
<h2>Completed items by day and state</h2>
<p class="key">Only the items completed in the window: their state at the end of each day. Open work is not counted, so this is not a cumulative flow with WIP.</p>
<div class="cfd">${cfd}</div>
<h2>Oldest in each wait state</h2>
${stuck}
`}</body></html>
`;
}
