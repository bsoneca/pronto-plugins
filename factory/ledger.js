// The factory's cost ledger, pure (no I/O): transcript records to request rows, a row's list value, the
// issue it belongs to or the named reason it has none, and the summaries. ledger.ts reads the transcripts
// and keeps the rows in SQLite; what a row is and costs is decided here, and tested as CUE cases
// (tests/unit/factory_ledger.cue).

import pricesJson from "./prices.json" with { type: "json" };

/** The dated list prices (factory/prices.cue, emitted to prices.json): model to its entries, oldest first. */
export const prices = pricesJson;

const SAO_PAULO = new Intl.DateTimeFormat("en-CA", { timeZone: "America/Sao_Paulo", year: "numeric", month: "2-digit", day: "2-digit" });

/** The day, `YYYY-MM-DD` in America/Sao_Paulo, of an instant (ISO text or ms); null when it is none. */
export function dayOf(ts) {
  if (ts === null || ts === undefined || ts === "") return null;
  const d = new Date(ts);
  return Number.isNaN(d.getTime()) ? null : SAO_PAULO.format(d);
}

const n = (v) => (Number.isFinite(v) && v > 0 ? v : 0);

// One usage block (a message's own, or one iteration's) as a row's tokens. Cache writes are split in 5-minute
// and 1-hour from `cache_creation`; what that leaves of `cache_creation_input_tokens` (all of it, when
// `cache_creation` is absent) is 5-minute.
export function tokensOf(id, model, u, base) {
  const cc = n(u.cache_creation_input_tokens);
  const c1 = Math.min(cc, n(u.cache_creation?.ephemeral_1h_input_tokens));
  const c5 = cc - c1;
  return { id, model: model ?? null, ...base, input: n(u.input_tokens), output: n(u.output_tokens), cacheRead: n(u.cache_read_input_tokens), cache5m: c5, cache1h: c1 };
}

const BILLED_ZERO_OUTPUT_REFUSALS = new Set(["bio", "frontier_llm", "reasoning_extraction"]);

/** Extracts `{ model, category }` hops from `fallback` content blocks in an assistant record. */
export function fallbackHopsOf(rec) {
  if (rec?.type !== "assistant" || !Array.isArray(rec.message?.content)) return [];
  const hops = [];
  for (const b of rec.message.content) {
    if (b?.type === "fallback") {
      hops.push({ model: b.from?.model ?? null, category: b.trigger?.category ?? null });
    }
  }
  return hops;
}

/** The rows one transcript record holds: none unless it is an assistant record with a message id and usage.
 * `extraHops` carries `fallback` blocks seen in earlier streamed records of the same message id; see `usageRows`. */
export function rowsOf(rec, extraHops = []) {
  if (rec?.type !== "assistant") return [];
  const m = rec.message;
  const u = m?.usage;
  if (typeof m?.id !== "string" || !m.id || !u || typeof u !== "object") return [];
  const base = { session: rec.sessionId ?? null, ts: rec.timestamp ?? null, branch: rec.gitBranch ?? null, cwd: rec.cwd ?? null };
  return usageRows(m.id, m.model, u, base, [...(Array.isArray(extraHops) ? extraHops : []), ...fallbackHopsOf(rec)]);
}

/** The rows one API `usage` block (message `id`, served by `model`) bills, the one parser the ledger and the meter share.
 * `hops` are the `fallback` content blocks of the message (`fallbackHopsOf`).
 * `usage.iterations`:
 *  - When no `fallback_message` ran, `message` iterations are already covered by top-level `usage` and are not added again.
 *  - When a `fallback_message` ran, top-level `usage` covers only the serving fallback attempt (priced on `fallback_message.model ?? model`),
 *    and each declined `message` attempt that produced output (or matches a `fallback` content block whose `trigger.category` is billed)
 *    becomes its own row.
 *  - Other iteration types (`advisor_message` on `it.model`, `compaction` inheriting `model` when `it.model` is omitted) become their own rows. */
export function usageRows(id, model, u, base, hops = []) {
  const iters = Array.isArray(u.iterations) ? u.iterations : [];
  const fallback = iters.find((it) => it && it.type === "fallback_message");
  const rows = [tokensOf(id, fallback?.model ?? model, u, base)];
  const remainingHops = [...hops];
  iters.forEach((it, i) => {
    if (!it || typeof it.type !== "string" || it.type === "fallback_message") return;
    if (it.type === "message") {
      if (!fallback) return;
      const itModel = it.model ?? model;
      let category = null;
      const hi = remainingHops.findIndex((h) => !h.model || h.model === itModel);
      if (hi >= 0) {
        category = remainingHops[hi].category;
        remainingHops.splice(hi, 1);
      }
      const billed = n(it.output_tokens) > 0 || BILLED_ZERO_OUTPUT_REFUSALS.has(category);
      if (billed) rows.push(tokensOf(`${id}#declined${i}`, itModel, it, base));
      return;
    }
    rows.push(tokensOf(`${id}#${it.type}${i}`, it.model ?? model, it, base));
  });
  return rows;
}

/** One row per id, the last of the records that repeat it (a streamed message is written again as it grows). */
export function dedupe(rows) {
  const byId = new Map();
  for (const r of rows) {
    byId.set(r.id, r);
  }
  return [...byId.values()];
}

/** The entry of `table` (default the emitted prices) in force for `model` on `day`: the last whose `from` is not after it; null when none. */
export function priceFor(model, day, table = prices) {
  let found = null;
  for (const e of Object.hasOwn(table, model) ? table[model] : []) if (day && e.from <= day) found = e;
  return found;
}

/** A row's prompt length: every input token of the request, cache reads and writes included (Haiku 5.5's tier counts it so). */
export function promptTokens(row) {
  return row.input + row.cacheRead + row.cache5m + row.cache1h;
}

/** The rates a prompt of `prompt` input tokens pays under `entry`: its own, or its `over` tier past `above`. */
export function ratesOf(entry, prompt) {
  return entry.over && prompt > entry.over.above ? entry.over : entry;
}

/** A token row's list value in dollars at `entry`'s rates (cache reads, 5 minute and 1 hour writes apart). */
export function priceTokens(row, entry) {
  const r = ratesOf(entry, promptTokens(row));
  return (row.input * r.input + row.output * r.output + row.cacheRead * r.cacheRead + row.cache5m * r.cacheWrite5m + row.cache1h * r.cacheWrite1h) / 1e6;
}

/** A row's list value in dollars and the price entry's `from` it was priced by: `{ listValue, priceFrom }`, or
 * `{ listValue: 0, priceFrom: null, unpriced: true }` for a model with no entry on the row's day (`<synthetic>`, local models). */
export function priceRow(row, table = prices) {
  const day = dayOf(row.ts);
  const e = priceFor(row.model, day, table);
  if (!e) return { listValue: 0, priceFrom: null, unpriced: true };
  return { listValue: priceTokens(row, e), priceFrom: e.from };
}

/** Every distinct issue key (`PRONTO-n`, the number without its zeros) the text names as a whole word, in order. */
export function keysIn(text, identifier = "PRONTO") {
  const re = new RegExp(`(?:^|[^A-Za-z0-9])(${identifier})-(\\d+)(?![A-Za-z0-9])`, "gi");
  const out = [];
  for (const m of String(text ?? "").matchAll(re)) {
    const k = `${identifier}-${Number(m[2])}`;
    if (!out.includes(k)) out.push(k);
  }
  return out;
}

/** The text of the first prompt a person (or a parent agent) wrote in a transcript, from its `user` record: the string, or the text
 * blocks; null for a tool result, a meta record or an empty one. */
export function promptOf(rec) {
  if (rec?.type !== "user" || rec.isMeta || rec.message?.role !== "user") return null;
  const c = rec.message.content;
  const text = typeof c === "string" ? c : Array.isArray(c) ? c.filter((b) => b?.type === "text" && typeof b.text === "string").map((b) => b.text).join("\n") : "";
  return text.trim() ? text : null;
}

/** Extracts an issue key from a worktree folder basename (e.g. `pp-3336-ledger`, `pronto-wt-3337`, `wt-2191`, `PRONTO-123`).
 * Returns null for generic folders like `/work/app` or home directories. */
export function cwdKey(cwd, identifier = "PRONTO") {
  const clean = String(cwd ?? "").replace(/\/+$/, "");
  if (!clean) return null;
  const base = clean.slice(clean.lastIndexOf("/") + 1);
  if (!base) return null;
  const direct = keysIn(base, identifier);
  if (direct.length === 1) return direct[0];
  if (direct.length > 1) return null;
  const m = /^(?:pp|pronto-wt|wt|pronto)-(\d+)(?:[-_].*)?$/i.exec(base);
  return m ? `${identifier}-${Number(m[1])}` : null;
}

/** Parses `git reflog --format="%ct%x09%gs"` lines (newest first, as git outputs) to find the branch checked out at `tsMs` (epoch ms).
 * Reverses newest-first input before stable ascending sort so when two checkouts share a second, the later checkout wins.
 * Ignores detached SHAs and `HEAD`; returns null when unknown. */
export function reflogBranchAt(reflogLines, tsMs) {
  if (!Number.isFinite(tsMs) || !Array.isArray(reflogLines) || reflogLines.length === 0) return null;
  const moves = [];
  // Reverse so chronological order is preserved when timestamps tie in the same second.
  const ordered = [...reflogLines].reverse();
  for (const line of ordered) {
    const m = /^(?:HEAD@\{(\d+)\}|(\d+))\tcheckout: moving from (\S+) to (\S+)$/.exec(String(line ?? "").trim());
    if (!m) continue;
    moves.push({ atMs: Number(m[1] ?? m[2]) * 1000, from: m[3], to: m[4] });
  }
  if (!moves.length) return null;
  moves.sort((a, b) => a.atMs - b.atMs);
  const isBranch = (s) => Boolean(s) && s !== "HEAD" && !/^[0-9a-f]{40}$/i.test(s);
  let chosen = null;
  for (const mv of moves) {
    if (mv.atMs <= tsMs) chosen = mv.to;
    else {
      if (chosen === null) chosen = mv.from;
      break;
    }
  }
  return isBranch(chosen) ? chosen : null;
}

/** Extracts distinct issue keys referenced in an assistant record's `tool_use` inputs (no raw input text is kept). */
export function toolCallKeysOf(rec, identifier = "PRONTO") {
  if (rec?.type !== "assistant" || !Array.isArray(rec.message?.content)) return [];
  const found = [];
  const visit = (v) => {
    if (typeof v === "string") {
      for (const k of keysIn(v, identifier)) if (!found.includes(k)) found.push(k);
    } else if (Array.isArray(v)) {
      for (const x of v) visit(x);
    } else if (v && typeof v === "object") {
      for (const x of Object.values(v)) visit(x);
    }
  };
  for (const block of rec.message.content) {
    if (block?.type === "tool_use" && block.input) visit(block.input);
  }
  return found;
}

/** Splits a session's list value evenly across the distinct issue keys touched by its tool calls (in whole nano-dollars, exact sum conserved). */
export function splitSpendByToolKeys(totalListValue, toolKeys) {
  const keys = [...new Set((toolKeys ?? []).filter(Boolean))];
  if (!keys.length) return [];
  const totalNano = Math.round(Math.max(0, Number(totalListValue) || 0) * 1e9);
  const base = Math.floor(totalNano / keys.length);
  const rem = totalNano - base * keys.length;
  return keys.map((issue, i) => ({ issue, rule: "tool split", listValue: (base + (i < rem ? 1 : 0)) / 1e9 }));
}

/** The reasons a row has no issue, and the rules that give it one. `unpriced` applies first; the rest apply in this order (`attribute`). */
export const RULES = ["branch", "reflog", "cwd", "prompt", "tool split", "unpriced", "several keys", "home folder", "shared checkout", "no branch", "no key"];

/** Where a row belongs: `{ issue, rule, reason }`, the rule's name always kept, the issue set when a rule placed it
 * and the reason (the rule's name) set otherwise. */
export function attribute(row, ctx = {}) {
  const by = (rule, issue = null) => ({ issue, rule, reason: issue ? null : rule });
  if (ctx.priced === false) return by("unpriced");
  const bk = keysIn(row.branch);
  if (bk.length === 1) return by("branch", bk[0]);
  if (bk.length > 1) return by("several keys");
  const detachedOrMissing = !row.branch || row.branch === "HEAD";
  if (detachedOrMissing && ctx.reflogBranch) {
    const rk = keysIn(ctx.reflogBranch);
    if (rk.length === 1) return by("reflog", rk[0]);
    if (rk.length > 1) return by("several keys");
  }
  const ck = cwdKey(row.cwd);
  if (ck) return by("cwd", ck);
  const pk = ctx.promptKeys ?? [];
  if (pk.length === 1) return by("prompt", pk[0]);
  const tk = [...new Set((ctx.toolKeys ?? []).filter(Boolean))];
  if (tk.length === 1) return by("tool split", tk[0]);
  if (pk.length > 1) return by("several keys");
  if (ctx.home && row.cwd && row.cwd.replace(/\/+$/, "") === ctx.home.replace(/\/+$/, "")) return by("home folder");
  if (row.branch === "main" || row.branch === "master") return by("shared checkout");
  if (detachedOrMissing) return by("no branch");
  return by("no key");
}

/** A row ready to keep: its tokens, day, price, separate cash (metered spend, never summed with listValue) and attribution. */
export function ledgerRow(row, ctx = {}, table = prices) {
  const p = priceRow(row, table);
  const a = attribute(row, { ...ctx, priced: !p.unpriced });
  const cash = Number.isFinite(row.cash) && row.cash > 0 ? row.cash : 0;
  return { ...row, agent: ctx.agent ?? "main", file: ctx.file ?? "", day: dayOf(row.ts), listValue: p.listValue, cash, priceFrom: p.priceFrom, ...a };
}

const GROUPS = {
  day: (r) => r.day ?? "unknown",
  model: (r) => r.model ?? "unknown",
  agent: (r) => r.agent ?? "main",
  issue: (r) => r.issue ?? `(none: ${r.reason ?? r.rule})`,
  rule: (r) => r.rule,
};

const zero = () => ({ requests: 0, input: 0, output: 0, cacheRead: 0, cache5m: 0, cache1h: 0, listValue: 0, cash: 0 });
function add(t, r) {
  t.requests += r.requestWeight ?? 1;
  t.input += r.input;
  t.output += r.output;
  t.cacheRead += r.cacheRead;
  t.cache5m += r.cache5m;
  t.cache1h += r.cache1h;
  t.listValue += r.listValue;
  t.cash += r.cash;
}

/** The totals of rows (any iterable of ledger rows, so a database cursor streams through it), and the same grouped `by` day, model, agent, issue
 * or rule, groups largest list value first (ties by name). `withIssue` is the share of list value whose row has an issue (0 when there is none),
 * `byIssue` the list value of each issue. List value and metered `cash` are summed separately in whole nano-dollars and never added together. */
export function summarise(rows, by = "day") {
  const key = GROUPS[by];
  if (!key) throw new Error(`cannot group by ${by}: one of ${Object.keys(GROUPS).join(", ")}`);
  const total = zero();
  const groups = new Map();
  const issues = new Map();
  let withIssue = 0;
  for (const r of rows) {
    const nano = Math.round(r.listValue * 1e9);
    const cashNano = Math.round((Number.isFinite(r.cash) && r.cash > 0 ? r.cash : 0) * 1e9);
    const row = { ...r, listValue: nano, cash: cashNano };
    add(total, row);
    const g = groups.get(key(r)) ?? zero();
    add(g, row);
    groups.set(key(r), g);
    if (r.issue) {
      withIssue += nano;
      issues.set(r.issue, (issues.get(r.issue) ?? 0) + nano);
    }
  }
  const dollars = (t) => ({ ...t, listValue: t.listValue / 1e9, cash: t.cash / 1e9 });
  const sorted = (m, f) => [...m].sort((a, b) => b[1] - a[1] || (a[0] < b[0] ? -1 : 1)).map(([k, v]) => f(k, v));
  return {
    by,
    total: dollars(total),
    withIssue: total.listValue ? withIssue / total.listValue : 0,
    groups: [...groups].sort((a, b) => b[1].listValue - a[1].listValue || (a[0] < b[0] ? -1 : 1)).map(([k, t]) => ({ key: k, ...dollars(t) })),
    byIssue: sorted(issues, (k, v) => ({ issue: k, listValue: v / 1e9 })),
  };
}

/** Sums compute quantities (CPU-seconds and GiB-seconds) across attempts; prices them only when explicit `rates` are given. */
export function summariseCompute(attempts, rates = null) {
  let cpuSec = 0;
  let gibSec = 0;
  for (const a of attempts ?? []) {
    if (Number.isFinite(a?.cpuSec) && a.cpuSec > 0) cpuSec += a.cpuSec;
    if (Number.isFinite(a?.gibSec) && a.gibSec > 0) gibSec += a.gibSec;
  }
  const priced = rates && Number.isFinite(rates.cpuPerSec) && Number.isFinite(rates.gibPerSec);
  const computeCost = priced ? cpuSec * rates.cpuPerSec + gibSec * rates.gibPerSec : null;
  return { cpuSec, gibSec, computeCost };
}

/** The cost per merged pull request: every list value in the window (`total`, failed, cancelled and unattributed work included) over the number of
 * merged pull requests in `prs` (`{ number, keys, merged }`). Also the narrower figure: the list value of the issues (`byIssue` is `summarise`'s)
 * that have a merged pull request, over the same count. `{ merged, total, perPr, finished, onFinished, perPrFinished }`; the `per` figures are
 * null when none merged. */
export function perMergedPr(total, byIssue, prs) {
  const merged = prs.filter((p) => p.merged);
  const done = new Set(merged.flatMap((p) => p.keys));
  const finished = byIssue.filter((i) => done.has(i.issue));
  const onFinished = finished.reduce((s, i) => s + Math.round(i.listValue * 1e9), 0) / 1e9;
  const per = (v) => (merged.length ? v / merged.length : null);
  return { merged: merged.length, total, perPr: per(total), finished: finished.length, onFinished, perPrFinished: per(onFinished) };
}
