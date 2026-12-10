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
 * A run registration, validated: `{ ok: true, run: { runId, issue, key, caps } }` or `{ ok: false, status: 400, error }`. The id, the issue and the key must match
 * `state.registration`, each cap (`attempt`, `issue`, `week`) is a positive number no more than `maxCapUsd`.
 * @returns {{ ok: boolean, status?: number, error?: any, run?: { runId: string, issue: string, key: string, caps: { attempt: number, issue: number, week: number } } }}
 */
export function validateRegistration(body, rules = meter) {
  const r = rules.state.registration;
  const no = (m) => ({ ok: false, status: 400, error: errorBody("invalid_request_error", m) });
  if (!body || typeof body !== "object" || Array.isArray(body)) return no("body must be an object");
  if (typeof body.runId !== "string" || !new RegExp(r.runId).test(body.runId)) return no("runId is not valid");
  if (typeof body.issue !== "string" || !new RegExp(r.issue).test(body.issue)) return no("issue is not valid");
  if (typeof body.key !== "string" || !new RegExp(r.key).test(body.key)) return no("key is not valid");
  const caps = {};
  for (const scope of rules.scopes) {
    const c = body.caps?.[scope];
    if (typeof c !== "number" || !Number.isFinite(c) || c <= 0 || c > r.maxCapUsd) return no(`caps.${scope} must be a number above 0 and at most ${r.maxCapUsd}`);
    caps[scope] = c;
  }
  return { ok: true, run: { runId: body.runId, issue: body.issue, key: body.key, caps } };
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

/** The state API route of a request: `{ name, runId? }` for `POST /v1/runs` (register), `GET|DELETE /v1/runs/<id>`, or null.
 * @returns {{ name: string, runId?: string } | null} */
export function stateRoute(method, pathname, rules = meter) {
  const m = String(method).toUpperCase();
  if (pathname === "/v1/runs") return m === "POST" ? { name: "register" } : null;
  const x = /^\/v1\/runs\/([^/]+)$/.exec(pathname);
  if (!x || !new RegExp(rules.state.registration.runId).test(x[1])) return null;
  if (m === "GET") return { name: "status", runId: x[1] };
  if (m === "DELETE") return { name: "remove", runId: x[1] };
  return null;
}
