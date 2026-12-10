// The factory meter's pure rules (PRONTO-3361; facts in meter.cue, emitted to meter.json): what a call may cost
// before it is sent, whether it is admitted, what it cost after, and who and what the relay serves. Zero I/O: the
// relay service (a later change) feeds it bytes, headers and events.
import meterJson from "./meter.json" with { type: "json" };
import { dayOf, fallbackHopsOf, priceFor, priceTokens, prices as pricesJson, ratesOf, tokensOf, usageRows } from "./ledger.js";

export const meter = meterJson;

const MICRO = 1e6;
const toMicro = (usd) => Math.round(usd * MICRO);

/** The price entry for `model` in force on `day` (YYYY-MM-DD), the ledger's lookup; no `day` means today (the call's own day),
 * so a future-dated entry never prices a call early. Null when the model has none. */
const entryFor = (model, prices, day) => priceFor(model, day ?? dayOf(Date.now()), prices);

/**
 * The most a request can cost, in dollars, reserved before it is sent: the input bound, `min(bodyBytes, the model's
 * context window)` tokens (a token is at least a byte of body), priced at the dearer cache-write rate (5 minute or 1 hour),
 * plus `maxTokens` at the output price. A model with a long-prompt tier pays that tier's rates when the bound crosses it.
 * Throws for a model the meter has no window or price for, and for a request with no positive integer `maxTokens` or
 * no non-negative `bodyBytes`: the relay refuses those, it never guesses.
 * `req` is `{ bodyBytes, maxTokens }`; `day` (optional) picks the price in force on it, else today's.
 */
export function worstCaseUsd(req, model, prices = pricesJson, day = null, meterRules = meter) {
  const window = Object.hasOwn(meterRules.contextTokens, model) ? meterRules.contextTokens[model] : null;
  const entry = entryFor(model, prices, day);
  if (window === null || !entry) throw new Error(`no window or price for model ${model}`);
  if (!Number.isInteger(req?.maxTokens) || req.maxTokens <= 0) throw new Error("max_tokens must be a positive integer");
  if (!Number.isFinite(req?.bodyBytes) || req.bodyBytes < 0) throw new Error("bodyBytes must be a non-negative number");
  const input = Math.min(Math.ceil(req.bodyBytes), window);
  const r = ratesOf(entry, input);
  return (input * Math.max(r.cacheWrite5m, r.cacheWrite1h) + req.maxTokens * r.output) / MICRO;
}

/**
 * Whether a call is admitted. `settled` and `inflight` (dollars already spent, and reserved by calls not yet settled)
 * are each `{ attempt, issue, week }`; `worst` is the call's own reservation; `caps` is `{ attempt, issue, week }`.
 * A scope refuses when `settled + inflight + worst` is MORE than its cap: a call that lands exactly on the cap is
 * admitted, so a cap is the most a scope may spend. Sums are compared in whole micro-dollars, so no float residue
 * decides a boundary. A scope with a missing or non-numeric figure refuses (fail closed). Returns
 * `{ admitted, status, limiting, reason }`: 200 when admitted, 402 and the first scope over (attempt, issue, week) when not.
 */
export function admitCall({ settled, inflight, worst, caps }) {
  for (const scope of meter.scopes) {
    const figures = [settled?.[scope], inflight?.[scope], worst, caps?.[scope]];
    if (!figures.every((n) => typeof n === "number" && Number.isFinite(n) && n >= 0)) {
      return { admitted: false, status: 402, limiting: scope, reason: `${scope}: missing or invalid figure` };
    }
    const total = toMicro(settled[scope]) + toMicro(inflight[scope]) + toMicro(worst);
    if (total > toMicro(caps[scope])) {
      return { admitted: false, status: 402, limiting: scope, reason: `${scope} cap: ${total / MICRO} would pass ${caps[scope]}` };
    }
  }
  return { admitted: true, status: 200, limiting: null, reason: "" };
}

/** The usage of an API `usage` block as `{ input, output, cacheRead, cache5m, cache1h }` (the ledger's `tokensOf`: cache writes
 * are the 1 hour figure, capped at `cache_creation_input_tokens`, and the rest 5 minute), plus its `iterations` when it has
 * any (advisor and compaction calls are billed on top) and the `fallback` blocks of its content as `hops` (a declined attempt is billed by their category). Null when it is not an object. */
function usageOf(u, content = []) {
  if (!u || typeof u !== "object" || Array.isArray(u)) return null;
  const { input, output, cacheRead, cache5m, cache1h } = tokensOf("", null, u, {});
  const usage = { input, output, cacheRead, cache5m, cache1h };
  if (Array.isArray(u.iterations) && u.iterations.length) usage.iterations = u.iterations;
  const hops = fallbackHopsOf({ type: "assistant", message: { content } });
  if (hops.length) usage.hops = hops;
  return usage;
}

const parse = (v) => {
  if (typeof v !== "string") return v;
  try {
    return JSON.parse(v);
  } catch {
    return null;
  }
};

/** The usage a non-streaming response body (text or parsed) reports; null when it has none (an error body, malformed JSON). */
export function usageFromJson(body) {
  const b = parse(body);
  return b && typeof b === "object" ? usageOf(b.usage, Array.isArray(b.content) ? b.content : []) : null;
}

/**
 * The usage a streamed response reports, from its events (parsed `data` objects or their JSON text, in order): the
 * `message_start` usage (input and cache tokens, a first output count), then every figure `message_delta`'s usage carries
 * (CUMULATIVE and final: each overrides the start's, none is added up), read by the same parser as a JSON body. Null when the
 * stream never reported both: no `message_start` or no `message_delta` (with an `output_tokens`) means it was cut or failed,
 * and the caller settles it at the worst case.
 */
export function usageFromSse(events) {
  let block = null;
  let finished = false;
  const content = [];
  for (const raw of events ?? []) {
    const e = parse(raw);
    if (e?.type === "message_start") {
      const u = e.message?.usage;
      block = u && typeof u === "object" && !Array.isArray(u) ? { ...u } : null;
    } else if (e?.type === "content_block_start" && e.content_block?.type === "fallback") {
      content.push(e.content_block);
    } else if (e?.type === "message_delta" && block) {
      const d = e.usage;
      if (d && typeof d === "object") {
        for (const [k, v] of Object.entries(d)) if (typeof v === "number" && Number.isFinite(v)) block[k] = v;
        if (d.cache_creation && typeof d.cache_creation === "object") block.cache_creation = { ...block.cache_creation, ...d.cache_creation };
        if (Array.isArray(d.iterations)) block.iterations = d.iterations;
        if (Number.isFinite(d.output_tokens)) finished = true;
      }
    }
  }
  return block && finished ? usageOf(block, content) : null;
}

/** A usage's price in dollars at list rates: the sum over every row it bills (the message itself and each of its iterations, at
 * that row's own model), the ledger's expansion and pricing. Null when any row's model has no price. */
function priceUsage(usage, model, prices, day) {
  const { input, output, cacheRead, cache5m, cache1h, iterations, hops } = usage;
  const block = {
    input_tokens: input,
    output_tokens: output,
    cache_read_input_tokens: cacheRead,
    cache_creation_input_tokens: cache5m + cache1h,
    cache_creation: { ephemeral_1h_input_tokens: cache1h },
    iterations,
  };
  let usd = 0;
  for (const row of usageRows("", model, block, {}, hops ?? [])) {
    const entry = entryFor(row.model, prices, day);
    if (!entry) return null;
    usd += priceTokens(row, entry);
  }
  return usd;
}

/**
 * What a finished call settles at: `{ usd, source }`. Its reported `usage` priced at list rates (`source: "usage"`); a call
 * with no usage (cut stream, error body, malformed) settles at `worst`, the reservation it held (`source: "worst"`). Reported
 * usage is never capped by `worst`: money spent is money spent.
 */
export function settleCall({ usage, model, worst, prices = pricesJson, day = null }) {
  const usd = usage ? priceUsage(usage, model, prices, day) : null;
  return usd === null ? { usd: worst, source: "worst" } : { usd, source: "usage" };
}

/**
 * The run an `Authorization` header names: `Bearer <key>` (any case of the scheme), the key looked up in `runKeys`
 * (own keys only: key to run). `{ ok: true, status: 200, run }`, or `{ ok: false, status: 403 }` for a missing header,
 * another scheme, an empty or unknown key: the relay fails closed.
 */
export function runFromAuth(header, runKeys) {
  const m = typeof header === "string" ? /^bearer +(\S+)$/i.exec(header.trim()) : null;
  const key = m?.[1];
  if (!key || !runKeys || !Object.hasOwn(runKeys, key)) return { ok: false, status: 403 };
  return { ok: true, status: 200, run: runKeys[key] };
}

/**
 * How the relay treats a request: `{ allowed, route, metered?, status? }`. The URL pathname (the query string, such as `?beta=true`,
 * is ignored) must be exactly one of `meter.paths.forward` (`route: "forward"`, sent to the model API, any method; `metered` says
 * whether it is priced and reserved: `/v1/messages` is, `count_tokens` and the model list are free and carry no `max_tokens`)
 * or one of `meter.paths.local` with that entry's method (`route: "local"`, `status`: answered by the relay itself, never
 * forwarded, never charged; Claude Code's `HEAD /api/hello`). Anything else is `{ allowed: false, route: null }` (403).
 */
export function pathAllowed(path, method = "POST", rules = meter) {
  const no = { allowed: false, route: null };
  if (typeof path !== "string") return no;
  const q = path.indexOf("?");
  const name = q < 0 ? path : path.slice(0, q);
  const f = rules.paths.forward.find((e) => e.path === name);
  if (f) return { allowed: true, route: "forward", metered: f.metered };
  const l = rules.paths.local.find((e) => e.path === name && e.method === String(method).toUpperCase());
  return l ? { allowed: true, route: "local", status: l.status } : no;
}

/**
 * Whether a metered request body may be forwarded: `{ allowed, status, reason }`. The reservation (`worstCaseUsd`) bounds only
 * what the body holds, so a body that declares a server-side tool (any `tools[].type` but a missing one, `bodyRules.plainTypes` (`custom`) or a
 * `<name>_<YYYYMMDD>` whose name is a client-executed `bodyRules.clientTools`) or a key in `bodyRules.deniedKeys` (`mcp_servers`) is refused 403: its results
 * are input the body never held, and it may charge per use. A body that is not a JSON object is refused too (fail closed).
 */
export function bodyAllowed(body, rules = meter) {
  const b = parse(body);
  const no = (reason) => ({ allowed: false, status: 403, reason });
  if (!b || typeof b !== "object" || Array.isArray(b)) return no("body is not a JSON object");
  for (const k of rules.bodyRules.deniedKeys) if (Object.hasOwn(b, k)) return no(`${k} is not allowed`);
  if (b.tools !== undefined && !Array.isArray(b.tools)) return no("tools must be a list");
  const re = new RegExp(rules.bodyRules.toolType);
  for (const t of b.tools ?? []) {
    const type = t && typeof t === "object" ? t.type : null;
    if (type === undefined || rules.bodyRules.plainTypes.includes(type)) continue;
    const m = typeof type === "string" ? re.exec(type) : null;
    if (!m || !rules.bodyRules.clientTools.includes(m[1])) return no(`tool type ${JSON.stringify(type)} is not allowed`);
  }
  return { allowed: true, status: 200, reason: "" };
}
