// The renderers of the workflow (devflow/workflow*.cue, exported to workflow.json): the section of
// bsoneca/pronto's AGENTS.md (`workflowMd`), the check that every quoted source is still in its file
// (`quotesOf`, `quotesMissing`), and the flow dashboard (`flowHtml`). All pure: files and times come in
// as arguments, and nothing here holds a rule of the flow.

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
  return entries.map(([name, s]) => {
    const next = s.next ?? (s.steps ? s.steps.map((x) => (x.actor ? `${x.name} (${x.actor})` : x.name)) : []);
    const mine = s.actor && s.actor !== "none" ? ` Default actor: ${s.actor}.` : "";
    return `- **${name}**: ${next.length ? `${stop(s.says)} Next: ${next.join(" | ")}.${mine}` : s.says}${cite(s.src)}`;
  });
}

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

const laneMd = (w) => ["### Lane (one session's turn)", ...statesMd(w.lane.states), "", ...never(w.lane.forbid)];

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
    `Owner ask: marker \`${a.marker}\` · settled by \`${a.settle}\` · kinds: ${[...a.kinds].sort().join(", ")} · never asked: ${a.never.join(", ")}`,
    ...rules("Rules:", a.rules),
  ];
}

const alertsMd = (w) => [
  "### Alerts and errors",
  "Incident (Cloud Monitoring):",
  ...statesMd(w.alerts.incident.states),
  "",
  ...never(w.alerts.incident.forbid),
  "Fingerprint (production error logs):",
  ...statesMd(w.alerts.fingerprint.states),
  "",
  ...never(w.alerts.fingerprint.forbid),
];

const wrap = (lines) => lines.join("\n").replace(/\n{3,}/g, "\n\n").replace(/\n\n(<!-- devflow:workflow end -->)/, "\n$1") + "\n";
const GENERATED = "<!-- Generated from pronto-plugins devflow/workflow*.cue by `pronto-devflow workflow --md`. Not edited by hand. -->";
const names = (states) => (Array.isArray(states) ? states.map((s) => s.name) : Object.keys(states)).join(", ");

/** What satisfies a check: its text before the first colon, parentheticals out, at most 14 words, the first comma cutting it sooner. */
export function clauseOf(says) {
  const head = says.replace(/\s*\([^()]*\)/g, "").split(": ")[0].split(", ")[0];
  const words = head.split(/\s+/);
  return words.length > 14 ? words.slice(0, 14).join(" ") : head;
}

/** A rule cut to its clause: parentheticals out, and the explanation after its first colon out unless that holds a
 * prohibition word (never, no, not, nor), which stays. */
export function ruleClause(says, keep = /\b(never|no|not|nor)\b/i) {
  const [head, ...tail] = says.replace(/\s*\([^()]*\)/g, "").split(": ");
  const text = tail.length && !keep.test(tail.join(": ")) ? head : [head, ...tail].join(": ");
  // A trailing ", so ..." or ", and ..." explanation goes too, unless it holds a `keep` word.
  const m = text.match(/^(.*?)(, (?:so|and|which|since|because) .*)$/);
  return m && !keep.test(m[2]) ? m[1] : text;
}

/** Whether a rule forbids, requires or limits something (a prohibition word): the rules without one are the first
 * to stay `--full`-only when the compact block would pass its word budget. */
export const binds = (r) => /\b(never|no|not|nor|only|must|unless|gates|one (?:issue|release))\b/i.test(r.says);

/** One machine of the compact section: its heading and, when it has them, a `States:` line, `lines` of its own,
 * `rules` (each rule's text alone) and `never` (each prohibition's text alone). Never a source quote. */
const machine = (title, { states, lines = [], rules = [], never = [] }) => [
  `### ${title}`,
  ...(states ? [`States: ${names(states)}.`] : []),
  ...lines,
  ...(rules.length ? ["Rules:", ...rules.map((r) => `- ${ruleClause(r.says)}`)] : []),
  ...(never.length ? ["Never:", ...never.map((f) => `- ${ruleClause(f.says)}`)] : []),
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
  // The issue's "is Done when" rules say what each of `dones` is: Ends names them.
  const doneRule = new Set(Object.values(i.doneKinds).map((d) => d.says));
  const lines = [
    MD_BEGIN,
    GENERATED,
    "",
    "## The dev flow's rules",
    "",
    "States, rules and prohibitions of each machine; the rest is in `devflow/workflow*.cue` (pronto-plugins):",
    "- `pronto-devflow workflow --full`: every state, step, actor, guard and source.",
    "- `pronto-devflow why <repo#n | KEY>`: an item's state, whose move it is, the next step.",
    "- `pronto-devflow flow`: the metrics.",
    "",
    ...machine("Issue", { lines: [`States, in order: ${i.roles.join(" -> ")}. Ends: ${i.dones.join(", ")}.`], rules: i.rules.filter((x) => !doneRule.has(x.says) && !/ is Done when /.test(x.says)) }),
    ...machine("Queue", { rules: w.queue.rules.filter(binds) }),
    ...machine("Lane (one session's turn)", { states: w.lane.states, never: w.lane.forbid }),
    ...machine("Pull request", {
      states: w.pr.states,
      lines: [`Checks before it merges (reported by \`pronto-devflow prstate\`): ${w.pr.before.map((b) => `${b.name} (${clauseOf(b.says)})`).join("; ")}.`],
      never: w.pr.forbid,
    }),
    ...machine("Release", { states: r.states, rules: r.rules.filter(binds), never: r.forbid }),
    ...machine("Record steps after a release", { lines: [`Steps: ${Object.keys(r.record.steps).join(", ")}.`], rules: r.record.rules }),
    ...machine("Bisect of a failed release", { states: r.bisect.states, rules: [r.bisect.toldOnce, r.bisect.noVerdict], never: r.bisect.forbid }),
    ...machine("Notify routes", {
      lines: [`Routes: ${Object.keys(w.notify.routes).join(", ")}.`, `Owner ask: marker \`${a.marker}\`, settled by \`${a.settle}\`; kinds: ${[...a.kinds].sort().join(", ")}; never asked: ${a.never.join(", ")}.`],
      rules: a.rules,
    }),
    ...machine("Incident (Cloud Monitoring)", { states: w.alerts.incident.states, never: w.alerts.incident.forbid }),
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

/** The flow dashboard as one self-contained page (no script, no external asset). `data` is what `flow --json`
 * prints, `{window, stats, transitions, waiting}` (`waiting`: the open issues in each wait state, `{key, state, role,
 * since}`); `opts.now` (an ISO time) adds the page's time and each waiting
 * item's age; `opts.roleOf` maps a state's name to its role (default: its name in lower case). */
export function flowHtml(data, opts = {}) {
  const { window: win, stats, transitions = [] } = data;
  const roleOf = (name) => opts.roleOf?.[name] ?? String(name).toLowerCase();
  const work = new Set(["refine", "implementing"]);
  const roleNames = Object.keys(stats.roles ?? {});
  const roleList = [...ORDER.filter((r) => roleNames.includes(r)), ...roleNames.filter((r) => !ORDER.includes(r)).sort()];
  const isWork = (r) => (opts.work ?? work).has(r);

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
  const W = 800;
  const segs = roleList.map((r) => {
    const w = totalP50 ? (stats.roles[r].p50 / totalP50) * W : 0;
    const seg = `<rect class="${isWork(r) ? "work" : "wait"}" x="${x.toFixed(1)}" y="10" width="${w.toFixed(1)}" height="34"><title>${esc(r)}: p50 ${days(stats.roles[r].p50)}</title></rect>`;
    const label = w > 46 ? `<text x="${(x + w / 2).toFixed(1)}" y="31" text-anchor="middle" class="seg">${esc(r)}</text>` : "";
    x += w;
    return seg + label;
  }).join("");
  const bar = `<svg viewBox="0 0 ${W} 54" width="100%" role="img" aria-label="p50 time per role">${segs}</svg>`;
  const rows = roleList.map((r) => `<tr><td>${esc(r)}</td><td>${isWork(r) ? "work" : "wait"}</td><td>${days(stats.roles[r].p50)}</td><td>${days(stats.roles[r].p85)}</td><td>${pct(stats.roles[r].share)}</td></tr>`).join("");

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
    const first = Date.parse(`${brtDay(Math.min(...times))}T00:00:00-03:00`);
    const last = Date.parse(`${brtDay(Math.max(...times))}T00:00:00-03:00`);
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
.key{color:var(--mut);font-size:12px}`;
  const stamp = Number.isFinite(nowMs) ? ` · generated ${brt(opts.now)}` : "";
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Flow, last ${esc(win)} days</title><style>${style}</style></head><body>
<h1>Flow, last ${esc(win)} days</h1>
<p class="sub">${esc(stats.count)} items reached Merged, Live or Done${stamp}. Times in BRT.</p>
<div class="kpis">${kpis}</div>
<h2>Time in each role, p50</h2>
${bar}
<p class="key">Solid: work. Dashed, lighter: wait.</p>
<table><thead><tr><th>role</th><th>kind</th><th>p50</th><th>p85</th><th>share of time</th></tr></thead><tbody>${rows}</tbody></table>
<h2>Completed items by day and state</h2>
<p class="key">Only the items completed in the window: their state at the end of each day. Open work is not counted, so this is not a cumulative flow with WIP.</p>
<div class="cfd">${cfd}</div>
<h2>Oldest in each wait state</h2>
${stuck}
</body></html>
`;
}
