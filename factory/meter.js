// The factory meter's pure rules (PRONTO-3361; facts in meter.cue, emitted to meter.json): what a call may cost
// before it is sent, whether it is admitted, what it cost after, and who and what the relay serves. Zero I/O: the
// relay service (meter.ts) feeds it bytes, headers and events.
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
 * Media: an `image` or `document` block (anywhere in the body) whose `source.type` is in `bodyRules.deniedSources` (`url`, `file`: fetched by the API, so a
 * few bytes can pull a whole window of tokens), or that has no source, is refused 403; a `base64` one is allowed and reported as `media: true`, which
 * `reservationFor` prices as a full window of input (a PDF's tokens are not bounded by its bytes either).
 * @returns {{ allowed: boolean, status: number, reason: string, media?: boolean }}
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
  const media = mediaIn(b, rules);
  if (media.refused) return no(media.refused);
  return { allowed: true, status: 200, reason: "", media: media.found };
}

/** Walks a body for media blocks: `{ found, refused }` (`refused` is the reason, or null). */
function mediaIn(root, rules) {
  const { mediaTypes, deniedSources } = rules.bodyRules;
  let found = false;
  const stack = [[root, 0]];
  while (stack.length) {
    const [v, depth] = stack.pop();
    if (!v || typeof v !== "object") continue;
    if (depth > 64) return { found, refused: "body is nested too deeply" };
    if (!Array.isArray(v) && mediaTypes.includes(v.type)) {
      const t = v.source && typeof v.source === "object" ? v.source.type : null;
      if (t === null || deniedSources.includes(t)) return { found, refused: `${v.type} source ${JSON.stringify(t)} is not allowed` };
      found = true;
    }
    for (const c of Array.isArray(v) ? v : Object.values(v)) stack.push([c, depth + 1]);
  }
  return { found, refused: null };
}

// --- The relay's decisions (PRONTO-3361, the service): meter.ts does the I/O and asks these what to do. ---

/** The error body the relay answers with, in the API's own shape: `{ type: "error", error: { type, message } }` (plus any `extra`). */
export function errorBody(type, message, extra = {}) {
  return { type: "error", error: { type, message, ...extra } };
}

const named = (name, list) => list.allow.includes(name) || list.prefixes.some((p) => name.startsWith(p));

/**
 * The headers a forwarded request carries: only those `relay.requestHeaders` allows (`content-type`, `anthropic-version`, `anthropic-beta`, `user-agent`, `x-stainless-*` ...),
 * lower-cased, with `Authorization` set to `Bearer <token>` (the real credential, which only the relay holds). Everything else is left behind: the run key,
 * the actor's own credentials, forwarding and proxy headers (`x-forwarded-*`, `via`, `x-envoy-*`, `x-real-ip`), and whatever a `Connection` header names.
 * `headers` is `[name, value]` pairs; the result is a plain object.
 * @returns {Record<string, string>}
 */
export function forwardHeaders(headers, token, rules = meter) {
  if (typeof token !== "string" || token === "") throw new Error("no credential to forward");
  const out = {};
  for (const [k, v] of headers) {
    const name = String(k).toLowerCase();
    if (named(name, rules.relay.requestHeaders)) out[name] = String(v);
  }
  out.authorization = `Bearer ${token}`;
  return out;
}

/** The `anthropic-beta` features of a request that `relay.betaDeny` refuses (a feature is denied when it starts with a listed name, such as `files-api-2025-04-14`): the list, empty when none.
 * @returns {string[]} */
export function betaDenied(value, rules = meter) {
  if (typeof value !== "string") return [];
  return value.split(",").map((f) => f.trim().toLowerCase()).filter((f) => f && rules.relay.betaDeny.some((d) => f.startsWith(d)));
}

/** The response headers a client gets back: only those `relay.responseHeaders` allows (content type, request id, retry hints, cache control, the rate-limit family); the
 * organization id and the relay's own framing (length, encoding) stay behind.
 * @returns {Record<string, string>} */
export function responseHeaders(headers, rules = meter) {
  const out = {};
  for (const [k, v] of headers) {
    const name = String(k).toLowerCase();
    if (named(name, rules.relay.responseHeaders)) out[name] = String(v);
  }
  return out;
}

/** The account's rate-limit headers of a response (`relay.ratelimitPrefix`), as `{ name: value }`; empty when it carried none.
 * @returns {Record<string, string>} */
export function ratelimitOf(headers, rules = meter) {
  const out = {};
  for (const [k, v] of headers) {
    const name = String(k).toLowerCase();
    if (name.startsWith(rules.relay.ratelimitPrefix)) out[name] = String(v);
  }
  return out;
}

/**
 * What a metered request body reserves: `{ ok: true, model, stream, worst }` or `{ ok: false, status, error }`. `bodyAllowed` first (403),
 * then `model` (a string) and `max_tokens` (the reservation's output bound) must be present (400); a model the meter has no window or
 * price for is refused 400 too. `bodyBytes` is the body's size in bytes. `day` picks the price in force on it (default today).
 * @returns {{ ok: boolean, status?: number, error?: any, model?: string, stream?: boolean, worst?: number }}
 */
export function reservationFor(bodyText, bodyBytes, prices = pricesJson, day = null, rules = meter) {
  const allowed = bodyAllowed(bodyText, rules);
  if (!allowed.allowed) return { ok: false, status: allowed.status, error: errorBody("permission_error", allowed.reason) };
  const b = parse(bodyText);
  if (typeof b.model !== "string") return { ok: false, status: 400, error: errorBody("invalid_request_error", "model is required") };
  try {
    const bytes = allowed.media ? Math.max(bodyBytes, (Object.hasOwn(rules.contextTokens, b.model) ? rules.contextTokens[b.model] : 0)) : bodyBytes;
    const worst = worstCaseUsd({ bodyBytes: bytes, maxTokens: b.max_tokens }, b.model, prices, day, rules);
    return { ok: true, model: b.model, stream: b.stream === true, worst };
  } catch (e) {
    return { ok: false, status: 400, error: errorBody("invalid_request_error", e.message) };
  }
}

/**
 * Where a run's call goes (PRONTO-3671): `{ ok: true, url, key }`, or `{ ok: false, status: 403, error }`. A run is bound to one
 * upstream when it registers (`state.registration.upstream`), and a model must belong to it:
 * - a `local` run and a model in `relay.local.models` go to `relay.local.url`, with `relay.local.key` as the token (mlx-serve
 *   accepts any token; it is not a credential, and the meter's own Claude credential never leaves it);
 * - a `local` run and a model it does not serve are refused 403 (a Claude model on the Mac's server would answer nothing, and
 *   silently falling back would spend the owner's Anthropic credits with no one asking for it);
 * - an `anthropic` run and a local model are refused 403 for the same reason the other way;
 * - an `anthropic` run goes to `relay.upstream`, and its `key` is null: the caller swaps in the real credential.
 * `model` is null for a free path (`/v1/models`, `count_tokens`), which has no body to price: it follows the run's upstream, and
 * a server that does not serve it answers 404, which is passed on.
 */
export function upstreamFor(run, model, rules = meter) {
  const local = rules.relay.local;
  const no = (why) => ({ ok: false, status: 403, error: errorBody("permission_error", why) });
  if (run?.upstream === "local") {
    if (model === null || model === undefined) return { ok: true, url: local.url, key: local.key };
    if (local.models.includes(model)) return { ok: true, url: local.url, key: local.key };
    return no(`${model} does not run on this run's upstream (local)`);
  }
  if (typeof model === "string" && local.models.includes(model)) return no(`${model} runs locally only: this run is registered as anthropic`);
  return { ok: true, url: rules.relay.upstream, key: null };
}

/**
 * Whether a local run may make another call (PRONTO-3671): `{ admitted, status, limiting, reason, stop }`. A local call costs no
 * dollars, so a dollar cap never binds it and the run's spend is counted instead: `calls` settled calls plus `inflight` ones, and
 * this call is the next, admitted when it lands exactly on `caps.calls` (the same rule as `admitCall`) and refused 402 past it (the
 * run is stopped: `stop`). A call that would be the `caps.inflight`+1st at once is refused 429 and is not a stop: the actor retries.
 */
export function localAdmit({ calls, inflight }, caps) {
  const n = Number(calls);
  const live = Number(inflight);
  const cap = Number(caps?.calls);
  const par = Number(caps?.inflight);
  if (![n, live, cap, par].every((v) => Number.isFinite(v) && v >= 0)) return { admitted: false, status: 402, limiting: "calls", reason: "calls: missing or invalid figure", stop: true };
  if (n + live + 1 > cap) return { admitted: false, status: 402, limiting: "calls", reason: `calls cap: ${n + live + 1} would pass ${cap}`, stop: true };
  if (live + 1 > par) return { admitted: false, status: 429, limiting: "inflight", reason: `inflight cap: ${live} calls are running, at most ${par} at once`, stop: false };
  return { admitted: true, status: 200, limiting: null, reason: "", stop: false };
}

/**
 * The `max_tokens` a local call asks for (PRONTO-3671): `{ ok: true, maxTokens }`, or `{ ok: false, status: 400, error }` for a body
 * without one (or one that is not a positive integer) and for one above `caps.maxTokens`. The call reserves it against the run's output
 * tokens, so a call that names no bound is not admitted.
 * @returns {{ ok: boolean, status?: number, error?: any, maxTokens?: number }}
 */
export function localMaxTokens(bodyText, caps) {
  const b = parse(bodyText);
  const m = b && typeof b === "object" ? b.max_tokens : undefined;
  const no = (why) => ({ ok: false, status: 400, error: errorBody("invalid_request_error", why) });
  if (!Number.isInteger(m) || m <= 0) return no("max_tokens is required on a local run: a positive whole number");
  if (m > caps.maxTokens) return no(`max_tokens ${m} is above what a local run may ask for (${caps.maxTokens})`);
  return { ok: true, maxTokens: m };
}

/**
 * Whether a local call's `maxTokens` still fits the run's output-token cap (PRONTO-3671): the tokens `settled`, the `reserved` ones of the
 * calls in flight and this call's `maxTokens` must not pass `caps.outputTokens`. `{ admitted, status: 402, limiting, reason, room }`; `room`
 * is what is left for this call before it (the most it may stream before it is cut).
 */
export function localTokenAdmit({ settled, reserved, maxTokens }, caps) {
  const used = Number(settled);
  const held = Number(reserved);
  const ask = Number(maxTokens);
  const cap = Number(caps?.outputTokens);
  if (![used, held, ask, cap].every((v) => Number.isFinite(v) && v >= 0)) return { admitted: false, status: 402, limiting: "outputTokens", reason: "outputTokens: missing or invalid figure", room: 0 };
  const room = cap - used - held;
  if (ask > room) return { admitted: false, status: 402, limiting: "outputTokens", reason: `outputTokens cap: ${used + held + ask} would pass ${cap}`, room: Math.max(room, 0) };
  return { admitted: true, status: 200, limiting: null, reason: "", room };
}

/** Whether a local stream must be cut: the output tokens it has streamed (`outputTokens`) have passed the `room` it was admitted with. */
export function localStreamCut({ outputTokens, room }) {
  return typeof outputTokens === "number" && typeof room === "number" && Number.isFinite(outputTokens) && Number.isFinite(room) && outputTokens > room;
}

/** The usage a local call settles at: what it reported, or (no usage from the server) all of its `maxTokens` as output spent. */
export function localSettleUsage(usage, maxTokens) {
  if (usage) return usage;
  return { input: 0, output: maxTokens, cacheRead: 0, cache5m: 0, cache1h: 0 };
}

/** What a stream has produced so far in output tokens: the larger of the reported count and the text streamed / `relay.charsPerToken`. */
export function streamOutputTokens(st, rules = meter) {
  if (!st.start) return 0;
  const reported = st.delta?.usage?.output_tokens ?? st.start.message?.usage?.output_tokens ?? 0;
  return Math.max(reported, Math.floor(st.chars / rules.relay.charsPerToken));
}

/** Whether a free path (count_tokens, the model list) may be forwarded for a local run: only a body-less GET. A POST is refused 404, as mlx-serve would. */
export function localFreeAllowed(method) {
  return method === "GET" || method === "HEAD";
}

/** The cap a local run has just spent (`caps.calls` settled calls, or `caps.outputTokens` summed output tokens), or null: the
 * meter's own bound on a run whose calls cost no dollars. */
export function localSpent({ calls, outputTokens }, caps) {
  if (Number.isFinite(Number(calls)) && Number.isFinite(Number(caps?.calls)) && calls >= caps.calls) return "calls";
  if (Number.isFinite(Number(outputTokens)) && Number.isFinite(Number(caps?.outputTokens)) && outputTokens >= caps.outputTokens) return "outputTokens";
  return null;
}

/** The first scope whose settled spend has reached its cap (`settled >= cap`), or null: a run that has spent its cap is stopped. `settled` and `caps` are `{ attempt, issue, week }`. */
export function exhausted({ settled, caps }) {
  for (const scope of meter.scopes) {
    if (typeof settled?.[scope] === "number" && typeof caps?.[scope] === "number" && toMicro(settled[scope]) >= toMicro(caps[scope])) return scope;
  }
  return null;
}

/** An incremental reader of a response's server-sent events: `{ buf, start, delta, fallbacks, chars }`. */
export function newStream() {
  return { buf: "", start: null, delta: null, fallbacks: [], chars: 0, finished: false };
}

/**
 * Feeds the next chunk of a streamed response (text) to `st` (mutated, and returned): complete `data:` lines are parsed, and what pricing
 * needs is kept: the `message_start`, the merged `message_delta` usage (cumulative: each overrides), the `fallback` content blocks, and the count
 * of text characters streamed so far (the running estimate of output before a `message_delta` reports it).
 */
export function feedStream(st, chunk) {
  st.buf += chunk;
  let nl;
  while ((nl = st.buf.indexOf("\n")) >= 0) {
    const line = st.buf.slice(0, nl).replace(/\r$/, "");
    st.buf = st.buf.slice(nl + 1);
    if (!line.startsWith("data:")) continue;
    const e = parse(line.slice(5).trim());
    if (!e || typeof e !== "object") continue;
    if (e.type === "message_start") st.start = e;
    else if (e.type === "content_block_start" && e.content_block?.type === "fallback") st.fallbacks.push(e);
    else if (e.type === "message_delta") {
      st.delta = { type: "message_delta", usage: { ...(st.delta?.usage ?? {}), ...(e.usage ?? {}) } };
      if (Number.isFinite(e.usage?.output_tokens)) st.finished = true;
    } else if (e.type === "content_block_delta") {
      const d = e.delta ?? {};
      for (const f of ["text", "thinking", "partial_json"]) if (typeof d[f] === "string") st.chars += d[f].length;
    }
  }
  return st;
}

/** The usage a stream reported (`usageFromSse` over what it carried); null when it never finished (cut, failed, or still running). */
export function streamUsage(st) {
  return st.start && st.delta ? usageFromSse([st.start, ...st.fallbacks, st.delta]) : null;
}

/**
 * What a stream costs so far, in dollars: the usage it reports priced at list rates, with its output counted as the larger of the reported
 * `output_tokens` and the text streamed so far / `relay.charsPerToken` (rounded down). Null before `message_start` (nothing known yet) or for a model
 * with no price. This is what a cut compares with the caps while the stream runs.
 */
export function runningUsd(st, model, prices = pricesJson, day = null, rules = meter) {
  if (!st.start) return null;
  const reported = st.delta?.usage?.output_tokens ?? st.start.message?.usage?.output_tokens ?? 0;
  const output = Math.max(reported, Math.floor(st.chars / rules.relay.charsPerToken));
  const usage = usageFromSse([st.start, ...st.fallbacks, { type: "message_delta", usage: { ...(st.delta?.usage ?? {}), output_tokens: output } }]);
  const r = usage ? settleCall({ usage, model, worst: -1, prices, day }) : null;
  return r && r.source === "usage" ? r.usd : null;
}

/**
 * Whether a stream must be cut: its running cost, added to the call's own sibling reservations (`inflight`, without this call's), the
 * `settled` spend and no reservation of its own, would pass a cap. Same arithmetic as admission (`admitCall` with the running cost as `worst`).
 * `{ cut, scope }`; no cost yet (null) never cuts.
 */
export function cutDecision({ running, settled, inflight, caps }) {
  if (running === null || running === undefined) return { cut: false, scope: null };
  const d = admitCall({ settled, inflight, worst: running, caps });
  return { cut: !d.admitted, scope: d.limiting };
}

/**
 * A run registration, validated: `{ ok: true, run: { runId, issue, key, upstream, caps } }` or `{ ok: false, status: 400, error }`. The id, the issue and the key must match
 * `state.registration`, each cap (`attempt`, `issue`, `week`) is a positive number no more than `maxCapUsd`, and `upstream` (PRONTO-3671) is one of the
 * ones the meter knows, `state.upstreamDefault` when it is left out.
 * @returns {{ ok: boolean, status?: number, error?: any, run?: { runId: string, issue: string, key: string, upstream: string, caps: { attempt: number, issue: number, week: number } } }}
 */
export function validateRegistration(body, rules = meter) {
  const r = rules.state.registration;
  const no = (m) => ({ ok: false, status: 400, error: errorBody("invalid_request_error", m) });
  if (!body || typeof body !== "object" || Array.isArray(body)) return no("body must be an object");
  if (typeof body.runId !== "string" || !new RegExp(r.runId).test(body.runId)) return no("runId is not valid");
  if (typeof body.issue !== "string" || !new RegExp(r.issue).test(body.issue)) return no("issue is not valid");
  if (typeof body.key !== "string" || !new RegExp(r.key).test(body.key)) return no("key is not valid");
  const upstream = body.upstream === undefined ? rules.state.upstreamDefault : body.upstream;
  if (typeof upstream !== "string" || !rules.state.upstreams.includes(upstream)) return no("upstream is not valid");
  const caps = {};
  for (const scope of rules.scopes) {
    const c = body.caps?.[scope];
    if (typeof c !== "number" || !Number.isFinite(c) || c <= 0 || c > r.maxCapUsd) return no(`caps.${scope} must be a number above 0 and at most ${r.maxCapUsd}`);
    caps[scope] = c;
  }
  return { ok: true, run: { runId: body.runId, issue: body.issue, key: body.key, upstream, caps } };
}

/**
 * Whether a TokenReview answer admits a state API caller: `authenticated`, the token's audience includes `state.audience` (the review is requested for it, and
 * the answer must confirm it) and the user is one of `state.serviceAccounts`. Anything else (a missing field, an error) is refused (fail closed).
 */
export function reviewAllowed(review, rules = meter) {
  const st = review?.status;
  if (!st || st.authenticated !== true || st.error) return false;
  if (!Array.isArray(st.audiences) || !st.audiences.includes(rules.state.audience)) return false;
  return typeof st.user?.username === "string" && rules.state.serviceAccounts.includes(st.user.username);
}

/** The state API route of a request: `{ name, runId? }` for `POST /v1/runs` (register), `GET|DELETE /v1/runs/<id>`; and the attempt routes
 * (PRONTO-3374): `POST /v1/attempts` (open), `GET /v1/attempts` (every active attempt), `GET /v1/attempts/<ISSUE>` (list), `GET /v1/attempts/<ISSUE>/<n>`, `POST /v1/attempts/<ISSUE>/<n>/transition`
 * and `/heartbeat`, `PUT|GET /v1/attempts/<ISSUE>/<n>/transcripts/<name>`; each with `{ issue, n, name? }`. Anything else is null.
 * @returns {{ name: string, runId?: string, issue?: string, n?: number, file?: string } | null} */
export function stateRoute(method, pathname, rules = meter) {
  const m = String(method).toUpperCase();
  if (pathname === "/v1/runs") return m === "POST" ? { name: "register" } : null;
  if (pathname === "/v1/attempts") return m === "POST" ? { name: "attemptOpen" } : m === "GET" ? { name: "attemptsActive" } : null;
  const a = /^\/v1\/attempts\/([^/]+)(?:\/([0-9]{1,9})(?:\/(transition|heartbeat|transcripts\/([^/]+)))?)?$/.exec(pathname);
  if (a) {
    if (!new RegExp(rules.state.registration.issue).test(a[1])) return null;
    const issue = a[1];
    if (a[2] === undefined) return m === "GET" ? { name: "attemptList", issue } : null;
    const n = Number(a[2]);
    if (a[3] === undefined) return m === "GET" ? { name: "attemptGet", issue, n } : null;
    if (a[3] === "transition") return m === "POST" ? { name: "attemptTransition", issue, n } : null;
    if (a[3] === "heartbeat") return m === "POST" ? { name: "attemptHeartbeat", issue, n } : null;
    if (!new RegExp(rules.attempts.transcripts.name).test(a[4])) return null;
    if (m === "PUT") return { name: "transcriptPut", issue, n, file: a[4] };
    if (m === "GET") return { name: "transcriptGet", issue, n, file: a[4] };
    return null;
  }
  const x = /^\/v1\/runs\/([^/]+)$/.exec(pathname);
  if (!x || !new RegExp(rules.state.registration.runId).test(x[1])) return null;
  if (m === "GET") return { name: "status", runId: x[1] };
  if (m === "DELETE") return { name: "remove", runId: x[1] };
  return null;
}

// --- The attempt ledger (PRONTO-3374; facts in meter.cue `attempts`) ---

/** Whether an attempt in state `s` may still move (it is not terminal). */
export const attemptActive = (s, rules = meter) => rules.attempts.active.includes(s);

/**
 * Whether an attempt may move from `from` to `to`: `{ ok: true }`, or `{ ok: false, status: 409, error }` (a state the table has no move for, a
 * terminal state's every move, a move to the same state, or a state the table does not know). Terminal states are final.
 */
export function attemptMove(from, to, rules = meter) {
  const t = rules.attempts.transitions;
  const known = (s) => typeof s === "string" && Object.hasOwn(t, s);
  if (!known(from) || !known(to)) return { ok: false, status: 400, error: errorBody("invalid_request_error", "unknown attempt state") };
  if (t[from].includes(to)) return { ok: true };
  const why = rules.attempts.terminal.includes(from) ? `the attempt is ${from}, which is final` : `an attempt cannot move from ${from} to ${to}`;
  return { ok: false, status: 409, error: errorBody("invalid_request_error", why) };
}

/** The terminal state a finished run's exit code means (`attempts.exitStates`; any other exit is `otherExit`). */
export function exitState(exit, rules = meter) {
  const a = rules.attempts;
  return Object.hasOwn(a.exitStates, String(exit)) ? a.exitStates[String(exit)] : a.otherExit;
}

/** Whether an active attempt last seen at `seen` (ISO) has gone `staleAfterS` without a sign of life at `now`; one with no `seen` is stale. */
export function attemptStale(seen, now, rules = meter) {
  const t = Date.parse(seen ?? "");
  return !Number.isFinite(t) || Date.parse(now) - t > rules.attempts.staleAfterS * 1000;
}

const bad = (m) => ({ ok: false, status: 400, error: errorBody("invalid_request_error", m) });

/**
 * An attempt opening, validated: `{ runId, issue, kind, capUsd }` -> `{ ok: true, attempt }` or `{ ok: false, status: 400, error }`.
 * @returns {{ ok: boolean, status?: number, error?: any, attempt?: { runId: string, issue: string, kind: string, capUsd: number } }}
 */
export function validateAttemptOpen(body, rules = meter) {
  const r = rules.state.registration;
  if (!body || typeof body !== "object" || Array.isArray(body)) return bad("body must be an object");
  if (typeof body.issue !== "string" || !new RegExp(r.issue).test(body.issue)) return bad("issue is not valid");
  if (typeof body.runId !== "string" || !new RegExp(r.runId).test(body.runId)) return bad("runId is not valid");
  if (typeof body.kind !== "string" || !rules.attempts.kinds.includes(body.kind)) return bad("kind is not valid");
  if (typeof body.capUsd !== "number" || !Number.isFinite(body.capUsd) || body.capUsd <= 0 || body.capUsd > r.maxCapUsd) return bad(`capUsd must be a number above 0 and at most ${r.maxCapUsd}`);
  return { ok: true, attempt: { runId: body.runId, issue: body.issue, kind: body.kind, capUsd: body.capUsd } };
}

/**
 * An attempt's move, validated: `{ to, session?, exit?, reason?, pr?, head?, pushedHead?, claudeCostUsd?, claudeStarted?, cpuSec?, gibSec? }` ->
 * `{ ok: true, to, fields }` (the fields it carries, by their ledger column names) or `{ ok: false, status: 400, error }`. A move to `failed` or
 * `stopped` must say why (`reason`).
 * @returns {{ ok: boolean, status?: number, error?: any, to?: string, fields?: Record<string, string | number | null> }}
 */
export function validateAttemptMove(body, rules = meter) {
  const a = rules.attempts;
  if (!body || typeof body !== "object" || Array.isArray(body)) return bad("body must be an object");
  if (typeof body.to !== "string" || !Object.hasOwn(a.transitions, body.to)) return bad("to is not an attempt state");
  const fields = {};
  const str = (k, col, max, re) => {
    if (body[k] === undefined || body[k] === null) return null;
    if (typeof body[k] !== "string" || body[k].length > max || (re && !re.test(body[k]))) return `${k} is not valid`;
    fields[col] = body[k];
    return null;
  };
  const num = (k, col, { int = false, min = 0, max = Number.MAX_SAFE_INTEGER } = {}) => {
    if (body[k] === undefined || body[k] === null) return null;
    const v = body[k];
    if (typeof v !== "number" || !Number.isFinite(v) || (int && !Number.isInteger(v)) || v < min || v > max) return `${k} is not valid`;
    fields[col] = v;
    return null;
  };
  const sha = new RegExp(a.fields.sha);
  const errs = [
    str("reason", "reason", a.fields.reason),
    str("session", "session", a.fields.session),
    str("head", "head", a.fields.session, sha),
    str("pushedHead", "pushed_head", a.fields.session, sha),
    num("exit", "exit", { int: true, max: 255 }),
    num("pr", "pr", { int: true, min: 1 }),
    num("claudeCostUsd", "claude_cost_usd", { max: rules.state.registration.maxCapUsd }),
    num("claudeStarted", "claude_started", { int: true, max: 1 }),
    num("cpuSec", "cpu_sec"),
    num("gibSec", "gib_sec"),
  ].filter((e) => e !== null);
  if (errs.length) return bad(errs[0]);
  if (a.reasonRequired.includes(body.to) && typeof body.reason !== "string") return bad(`a move to ${body.to} must say why (reason)`);
  return { ok: true, to: body.to, fields };
}

/**
 * Whether a transcript of `bytes` named `name` may be stored beside `existing` (`{ name: bytes }`, the attempt's files so far): `{ ok: true }` or
 * `{ ok: false, status, error }` (400 name, 413 too large, a new file past `maxFiles` or the attempt's total past `maxTotalBytes`, 507 when the folder of every
 * run (`stored` bytes, this attempt's own files included) would pass `storeBytes`). Replacing a file counts the new size, not the old.
 */
export function transcriptAllowed(name, bytes, existing = {}, rules = meter, stored = 0) {
  const t = rules.attempts.transcripts;
  if (typeof name !== "string" || !new RegExp(t.name).test(name)) return { ok: false, status: 400, error: errorBody("invalid_request_error", "the transcript name is not valid") };
  if (!Number.isFinite(bytes) || bytes < 0) return { ok: false, status: 400, error: errorBody("invalid_request_error", "the transcript has no size") };
  if (bytes > t.maxBytes) return { ok: false, status: 413, error: errorBody("request_too_large", `a transcript may be at most ${t.maxBytes} bytes`) };
  const others = Object.entries(existing).filter(([n]) => n !== name);
  if (!Object.hasOwn(existing, name) && others.length >= t.maxFiles) return { ok: false, status: 413, error: errorBody("request_too_large", `an attempt may hold at most ${t.maxFiles} transcripts`) };
  if (others.reduce((s, [, b]) => s + b, 0) + bytes > t.maxTotalBytes) return { ok: false, status: 413, error: errorBody("request_too_large", `an attempt's transcripts may total at most ${t.maxTotalBytes} bytes`) };
  if (stored - (existing[name] ?? 0) + bytes > t.storeBytes) return { ok: false, status: 507, error: errorBody("api_error", `the meter's transcript store is full (${t.storeBytes} bytes)`) };
  return { ok: true };
}

/** FNV-1a over the UTF-16 code units, as 8 hex digits: a short, deterministic tag for a name (a collision costs one overwritten transcript, never a wrong read). */
const tag = (text) => {
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 0x01000193) >>> 0;
  return h.toString(16).padStart(8, "0");
};

/**
 * The transcript name a file of a run's transcript folder is stored under: its path relative to the folder, `/` written `__` and any character
 * outside the name's set `_`, then `-` and a tag of the whole original path, so two paths that read alike (`a/b` and `a__b`, `a b` and `a_b`, two long
 * tails) never share a name. A readable part longer than `nameMax` less the tag keeps its end (the file's own name). Null when nothing is left of the path.
 * @param {string} rel
 */
export function transcriptNameOf(rel, rules = meter) {
  const t = rules.attempts.transcripts;
  const re = new RegExp(t.name);
  const parts = String(rel).split("/").filter(Boolean);
  if (parts.length === 0) return null;
  const room = t.nameMax - 9;
  let readable = parts.join("__").replace(/[^A-Za-z0-9._-]/g, "_");
  if (readable.length > room) readable = readable.slice(readable.length - room);
  readable = readable.replace(/^[^A-Za-z0-9]+/, "");
  const name = `${readable === "" ? "t" : readable}-${tag(parts.join("/"))}`;
  return re.test(name) ? name : null;
}

/**
 * Which finished attempts' transcript folders to delete (`transcripts.retainDays`, `retainAttempts`): of `finished` (`{ runId, ended }`, ISO), those that ended
 * more than `retainDays` before `now`, and those past the newest `retainAttempts`. Returns the run ids.
 * @param {{ runId: string, ended: string }[]} finished @param {string} now
 */
export function transcriptsToDelete(finished, now, rules = meter) {
  const t = rules.attempts.transcripts;
  const cutoff = Date.parse(now) - t.retainDays * 86_400_000;
  const newest = [...finished].filter((f) => f.runId).sort((a, b) => (a.ended < b.ended ? 1 : a.ended > b.ended ? -1 : 0));
  return newest.filter((f, i) => i >= t.retainAttempts || !(Date.parse(f.ended) >= cutoff)).map((f) => f.runId);
}
