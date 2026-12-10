// The factory meter's pure rules (PRONTO-3361; facts in meter.cue, emitted to meter.json): what a call may cost
// before it is sent, whether it is admitted, what it cost after, and who and what the relay serves. Zero I/O: the
// relay service (a later change) feeds it bytes, headers and events.
import meterJson from "./meter.json" with { type: "json" };
import { prices as pricesJson, promptTokens } from "./ledger.js";

export const meter = meterJson;

const MICRO = 1e6;
const toMicro = (usd) => Math.round(usd * MICRO);

/** The price entry for `model`: the one in force on `day` (YYYY-MM-DD), else the newest; null when the model has none. */
function entryFor(model, prices, day) {
  const es = Object.hasOwn(prices, model) ? prices[model] : null;
  if (!es?.length) return null;
  if (!day) return es[es.length - 1];
  let found = null;
  for (const e of es) if (e.from <= day) found = e;
  return found;
}

/** The rates a request of `prompt` input tokens pays: the entry's, or its `over` tier past `above`. */
function ratesFor(entry, prompt) {
  return entry.over && prompt > entry.over.above ? entry.over : entry;
}

/**
 * The most a request can cost, in dollars, reserved before it is sent: the input bound, `min(bodyBytes, the model's
 * context window)` tokens (a token is at least a byte of body), priced at the dearer cache-write rate (5 minute or 1 hour),
 * plus `maxTokens` at the output price. A model with a long-prompt tier pays that tier's rates when the bound crosses it.
 * Throws for a model the meter has no window or price for, and for a request with no positive integer `maxTokens` or
 * no non-negative `bodyBytes`: the relay refuses those, it never guesses.
 * `req` is `{ bodyBytes, maxTokens }`; `day` (optional) picks the price in force on it, else the newest.
 */
export function worstCaseUsd(req, model, prices = pricesJson, day = null, meterRules = meter) {
  const window = Object.hasOwn(meterRules.contextTokens, model) ? meterRules.contextTokens[model] : null;
  const entry = entryFor(model, prices, day);
  if (window === null || !entry) throw new Error(`no window or price for model ${model}`);
  if (!Number.isInteger(req?.maxTokens) || req.maxTokens <= 0) throw new Error("max_tokens must be a positive integer");
  if (!Number.isFinite(req?.bodyBytes) || req.bodyBytes < 0) throw new Error("bodyBytes must be a non-negative number");
  const input = Math.min(Math.ceil(req.bodyBytes), window);
  const r = ratesFor(entry, input);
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

const count = (n) => (Number.isFinite(n) && n >= 0 ? n : 0);

/** The usage of an API `usage` object as `{ input, output, cacheRead, cache5m, cache1h }`; cache writes split by the
 * `cache_creation` breakdown when present, else all counted as 5 minute writes. Null when it is not an object. */
function usageOf(u) {
  if (!u || typeof u !== "object" || Array.isArray(u)) return null;
  const cc = u.cache_creation && typeof u.cache_creation === "object" ? u.cache_creation : null;
  const total = count(u.cache_creation_input_tokens);
  const cache1h = cc ? count(cc.ephemeral_1h_input_tokens) : 0;
  const cache5m = cc ? count(cc.ephemeral_5m_input_tokens) : total;
  return { input: count(u.input_tokens), output: count(u.output_tokens), cacheRead: count(u.cache_read_input_tokens), cache5m, cache1h };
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
  return b && typeof b === "object" ? usageOf(b.usage) : null;
}

/**
 * The usage a streamed response reports, from its events (parsed `data` objects or their JSON text, in order): the
 * `message_start` usage (input and cache tokens, a first output count), then `message_delta`'s CUMULATIVE `output_tokens`
 * (the last one wins; it is not added up). Null when the stream never reported both: no `message_start` or no
 * `message_delta` means it was cut or failed, and the caller settles it at the worst case.
 */
export function usageFromSse(events) {
  let usage = null;
  let finished = false;
  for (const raw of events ?? []) {
    const e = parse(raw);
    if (e?.type === "message_start") {
      usage = usageOf(e.message?.usage);
    } else if (e?.type === "message_delta" && usage) {
      const d = e.usage;
      if (d && Number.isFinite(d.output_tokens)) {
        usage.output = count(d.output_tokens);
        finished = true;
      }
    }
  }
  return usage && finished ? usage : null;
}

/** A usage's price in dollars at `model`'s list rates (cache reads, 5 minute and 1 hour writes apart); null when the model has no price. */
function priceUsage(usage, model, prices, day) {
  const entry = entryFor(model, prices, day);
  if (!entry) return null;
  const r = ratesFor(entry, promptTokens(usage));
  return (usage.input * r.input + usage.output * r.output + usage.cacheRead * r.cacheRead + usage.cache5m * r.cacheWrite5m + usage.cache1h * r.cacheWrite1h) / MICRO;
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
 * How the relay treats a request: `{ allowed, route, status? }`. The URL pathname (the query string, such as `?beta=true`,
 * is ignored) must be exactly one of `meter.paths.forward` (`route: "forward"`: metered and sent to the model API, any method)
 * or one of `meter.paths.local` with that entry's method (`route: "local"`, `status`: answered by the relay itself, never
 * forwarded, never charged; Claude Code's `HEAD /api/hello`). Anything else is `{ allowed: false, route: null }` (403).
 */
export function pathAllowed(path, method = "POST", rules = meter) {
  const no = { allowed: false, route: null };
  if (typeof path !== "string") return no;
  const q = path.indexOf("?");
  const name = q < 0 ? path : path.slice(0, q);
  if (rules.paths.forward.includes(name)) return { allowed: true, route: "forward" };
  const l = rules.paths.local.find((e) => e.path === name && e.method === String(method).toUpperCase());
  return l ? { allowed: true, route: "local", status: l.status } : no;
}
